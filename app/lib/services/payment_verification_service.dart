import 'dart:async';

import 'package:flutter/foundation.dart';

import '../database/app_database.dart';
import 'auth_storage.dart';
import 'bank_sms_parser.dart';
import 'sms_platform_channel.dart';

class VerificationScanResult {
  final int smsParsed;
  final int newlyVerified;
  final int stillUnverified;
  final bool permissionGranted;

  const VerificationScanResult({
    required this.smsParsed,
    required this.newlyVerified,
    required this.stillUnverified,
    required this.permissionGranted,
  });
}

/// 100% offline local SMS payment verification service.
///
/// - Parses incoming and inbox bank/wallet SMS strictly on-device into `bank_sms_records`.
/// - Verifies digital (`bank` / `wallet`) payments by matching:
///   1) Reference number (normalized, plus BOA/CBE FT prefix support)
///   2) Exact amount in cents
///   3) Date within ±1 calendar day (same day or adjacent day)
/// - Prevents one bank SMS from verifying two different payments.
/// - When paired as the shop owner, queues ONLY the verification status result
///   (`verified` / `unverified`) so the server/bot relays the status to employee
///   devices without ever receiving SMS content or doing verification on the server.
class PaymentVerificationService {
  static PaymentVerificationService? instance;

  static const String settingEnabledKey = 'sms_verification_enabled';
  static const String settingLastScanMsKey = 'sms_verification_last_scan_ms';
  static const String settingUserRoleKey = 'user_role';

  static const int defaultLookbackDays = 30;
  static const int dateToleranceDays = 1; // Same calendar day or ±1 day

  final AppDatabase db;
  final SmsPlatformSource smsSource;
  final AuthStorage? authStorage;
  final VoidCallback? onStatusUpdated;
  final VoidCallback? onOutboxQueued;
  Future<void> Function(int newlyVerified)? onPaymentsVerified;
  final ValueNotifier<int> revisionNotifier = ValueNotifier<int>(0);

  StreamSubscription<SmsMessageData>? _incomingSub;
  bool _isScanning = false;

  PaymentVerificationService({
    required this.db,
    SmsPlatformSource? smsSource,
    this.authStorage,
    this.onStatusUpdated,
    this.onOutboxQueued,
    this.onPaymentsVerified,
  }) : smsSource = smsSource ?? MethodChannelSmsPlatformSource();

  Future<bool> isEnabled() async {
    final row = await (db.select(db.appSettings)
          ..where((s) => s.key.equals(settingEnabledKey)))
        .getSingleOrNull();
    return row?.value == 'true';
  }

  Future<void> setEnabled(bool enabled) async {
    await db.customStatement(
      'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?);',
      [settingEnabledKey, enabled ? 'true' : 'false'],
    );
    if (enabled) {
      await startListening();
    } else {
      await stopListening();
    }
  }

  Future<String?> getCachedUserRole() async {
    final row = await (db.select(db.appSettings)
          ..where((s) => s.key.equals(settingUserRoleKey)))
        .getSingleOrNull();
    return row?.value;
  }

  /// True when this device is allowed to publish verification statuses to other
  /// devices (shop owner when online, or standalone offline device).
  Future<bool> _canPublishRelayStatus() async {
    if (authStorage == null) return false;
    final online = await authStorage!.isOnlineEnabled();
    final token = await authStorage!.getDeviceToken();
    if (!online || token == null || token.isEmpty) return false;
    final role = await getCachedUserRole();
    // If role is explicitly known and is NOT owner/admin, do not push owner verdicts.
    if (role != null && role.isNotEmpty && role != 'owner' && role != 'admin') {
      return false;
    }
    return true;
  }

  Future<bool> hasPermission() => smsSource.hasPermission();

  /// Requests SMS permission, enables auto-verification if granted, starts the
  /// real-time incoming SMS listener, and runs an immediate inbox scan + verify.
  Future<bool> enableWithPermission() async {
    final granted = await smsSource.requestPermission();
    if (!granted) return false;
    await setEnabled(true);
    await scanInboxAndVerify(fullRescan: false);
    return true;
  }

  /// Starts real-time listening for incoming SMS messages.
  /// Every new SMS is parsed immediately and checked against unverified payments.
  Future<void> startListening() async {
    if (_incomingSub != null) return;
    final enabled = await isEnabled();
    if (!enabled) return;
    final granted = await smsSource.hasPermission();
    if (!granted) return;

    _incomingSub = smsSource.incomingSmsStream.listen(
      (sms) {
        unawaited(handleIncomingSms(sms));
      },
      onError: (_) {},
    );
  }

  Future<void> stopListening() async {
    await _incomingSub?.cancel();
    _incomingSub = null;
  }

  /// Initializes the service on app startup if enabled and permitted.
  Future<void> initIfEnabled() async {
    final enabled = await isEnabled();
    if (!enabled) return;
    final granted = await smsSource.hasPermission();
    if (!granted) return;
    await startListening();
    await scanInboxAndVerify(fullRescan: false);
  }

  /// Processes a single newly arrived SMS in real time:
  /// parses -> saves to local `bank_sms_records` -> verifies unverified payments.
  Future<int> handleIncomingSms(SmsMessageData sms) async {
    final parsed = BankSmsParser.parse(sms);
    if (parsed == null) return 0;

    await db.insertBankSmsRecord(parsed);
    await _updateLastScanMs(parsed.smsDateMs);

    final res = await verifyAllUnverified(
      scanNewSms: false,
      publishUnverifiedForNew: false,
    );
    if (res.newlyVerified > 0) {
      await onPaymentsVerified?.call(res.newlyVerified);
    }
    return res.newlyVerified;
  }

  /// Incrementally scans Android SMS inbox for new bank credit messages and
  /// checks all unverified bank/wallet payments offline.
  Future<VerificationScanResult> scanInboxAndVerify({
    bool fullRescan = false,
    bool publishUnverified = true,
  }) async {
    if (_isScanning) {
      return const VerificationScanResult(
        smsParsed: 0,
        newlyVerified: 0,
        stillUnverified: 0,
        permissionGranted: true,
      );
    }
    _isScanning = true;
    try {
      final granted = await smsSource.hasPermission();
      if (!granted) {
        return const VerificationScanResult(
          smsParsed: 0,
          newlyVerified: 0,
          stillUnverified: 0,
          permissionGranted: false,
        );
      }

      int sinceMs = 0;
      if (fullRescan) {
        sinceMs = DateTime.now()
            .subtract(const Duration(days: defaultLookbackDays))
            .millisecondsSinceEpoch;
      } else {
        final lastScanMs = await _getLastScanMs();
        if (lastScanMs != null && lastScanMs > 0) {
          // Small 5-minute overlap prevents missing out-of-order SMS timestamps
          sinceMs = lastScanMs - const Duration(minutes: 5).inMilliseconds;
        } else {
          sinceMs = DateTime.now()
              .subtract(const Duration(days: defaultLookbackDays))
              .millisecondsSinceEpoch;
        }
      }

      final messages = await smsSource.readInboxMessages(
        sinceMs: sinceMs > 0 ? sinceMs : 0,
        limit: 500,
      );

      int parsedCount = 0;
      int maxSeenMs = 0;
      for (final msg in messages) {
        if (msg.dateMs > maxSeenMs) maxSeenMs = msg.dateMs;
        final record = BankSmsParser.parse(msg);
        if (record != null) {
          await db.insertBankSmsRecord(record);
          parsedCount++;
        }
      }

      if (maxSeenMs > 0) {
        await _updateLastScanMs(maxSeenMs);
      } else {
        await _updateLastScanMs(DateTime.now().millisecondsSinceEpoch);
      }

      final check = await verifyAllUnverified(
        scanNewSms: false,
        publishUnverifiedForNew: publishUnverified,
      );
      if (check.newlyVerified > 0) {
        await onPaymentsVerified?.call(check.newlyVerified);
      }

      return VerificationScanResult(
        smsParsed: parsedCount,
        newlyVerified: check.newlyVerified,
        stillUnverified: check.stillUnverified,
        permissionGranted: true,
      );
    } finally {
      _isScanning = false;
    }
  }

  /// Checks a single payment locally against cached `bank_sms_records`.
  /// Returns the resulting [PaymentVerificationRecord], or `null` for cash/reversals.
  Future<PaymentVerificationRecord?> verifyPayment(
    Payment payment, {
    bool publishResult = true,
  }) async {
    if (payment.method == 'cash' || payment.amountCents <= 0) {
      return null;
    }

    final existing = await db.getPaymentVerification(payment.id);
    if (existing != null && existing.isVerified) {
      return existing;
    }

    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final refRaw = payment.reference?.trim() ?? '';
    final refNorm = BankSmsParser.normalizeReference(refRaw);

    BankSmsRecord? matchedSms;
    if (refNorm.length >= 5) {
      final candidates = await db.findMatchingBankSmsRecords(
        refNorm: refNorm,
        amountCents: payment.amountCents,
      );
      for (final candidate in candidates) {
        if (!_isWithinDateTolerance(candidate.txDateMs, payment.receivedAtMs)) {
          continue;
        }
        final claimed = await db.isSmsAlreadyClaimedByAnotherPayment(
          candidate.id,
          payment.id,
        );
        if (claimed) continue;
        matchedSms = candidate;
        break;
      }
    }

    final canRelay = publishResult && await _canPublishRelayStatus();

    if (matchedSms != null) {
      final rec = PaymentVerificationRecord(
        paymentId: payment.id,
        status: PaymentVerificationRecord.statusVerified,
        verifiedAtMs: nowMs,
        source: 'local_sms',
        matchedSmsId: matchedSms.id,
        matchedSender: matchedSms.sender,
        updatedAtMs: nowMs,
      );
      await db.upsertPaymentVerification(rec, queueStatusOutbox: canRelay);
      if (canRelay) onOutboxQueued?.call();
      revisionNotifier.value++;
      onStatusUpdated?.call();
      return rec;
    }

    // Not matched -> mark as unverified (only queue outbox if not already recorded as unverified)
    final shouldQueueUnverified = canRelay && existing == null;
    final rec = PaymentVerificationRecord(
      paymentId: payment.id,
      status: PaymentVerificationRecord.statusUnverified,
      verifiedAtMs: null,
      source: 'local_sms',
      matchedSmsId: null,
      matchedSender: null,
      updatedAtMs: nowMs,
    );
    await db.upsertPaymentVerification(
      rec,
      queueStatusOutbox: shouldQueueUnverified,
    );
    if (shouldQueueUnverified) onOutboxQueued?.call();
    if (existing == null) {
      revisionNotifier.value++;
      onStatusUpdated?.call();
    }
    return rec;
  }

  /// Verifies all unverified bank/wallet payments in the local database.
  Future<({int newlyVerified, int stillUnverified})> verifyAllUnverified({
    bool scanNewSms = true,
    bool publishUnverifiedForNew = true,
  }) async {
    if (scanNewSms) {
      final res = await scanInboxAndVerify(
        fullRescan: false,
        publishUnverified: publishUnverifiedForNew,
      );
      return (
        newlyVerified: res.newlyVerified,
        stillUnverified: res.stillUnverified,
      );
    }

    final pending = await db.listUnverifiedDigitalPayments();
    int newlyVerified = 0;
    int stillUnverified = 0;
    bool queuedAny = false;

    for (final p in pending) {
      final before = await db.getPaymentVerification(p.id);
      final after = await verifyPayment(
        p,
        publishResult: publishUnverifiedForNew || before == null,
      );
      if (after == null) continue;
      if (after.isVerified) {
        if (before == null || !before.isVerified) {
          newlyVerified++;
          queuedAny = true;
        }
      } else {
        stillUnverified++;
      }
    }

    if (queuedAny) {
      revisionNotifier.value++;
      onStatusUpdated?.call();
      onOutboxQueued?.call();
    }

    return (newlyVerified: newlyVerified, stillUnverified: stillUnverified);
  }

  /// Checks whether two timestamps fall on the same local calendar day or within ±1 day.
  static bool _isWithinDateTolerance(int smsDateMs, int paymentDateMs) {
    final smsLocal = DateTime.fromMillisecondsSinceEpoch(smsDateMs).toLocal();
    final payLocal = DateTime.fromMillisecondsSinceEpoch(paymentDateMs).toLocal();
    final smsDay = DateTime(smsLocal.year, smsLocal.month, smsLocal.day);
    final payDay = DateTime(payLocal.year, payLocal.month, payLocal.day);
    return smsDay.difference(payDay).inDays.abs() <= dateToleranceDays;
  }

  Future<int?> _getLastScanMs() async {
    final row = await (db.select(db.appSettings)
          ..where((s) => s.key.equals(settingLastScanMsKey)))
        .getSingleOrNull();
    return int.tryParse(row?.value ?? '');
  }

  Future<void> _updateLastScanMs(int ms) async {
    final current = await _getLastScanMs() ?? 0;
    if (ms <= current) return;
    await db.customStatement(
      'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?);',
      [settingLastScanMsKey, ms.toString()],
    );
  }

  Future<void> dispose() async {
    await stopListening();
    revisionNotifier.dispose();
  }
}
