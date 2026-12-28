import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../database/app_database.dart';
import '../utils/quantity_formatter.dart';
import 'api_client.dart';
import 'app_update_service.dart';
import 'auth_storage.dart';
import 'licensing/clock_service.dart';
import 'licensing/license_gate.dart';
import 'licensing/license_models.dart';
import 'licensing/license_storage.dart';
import 'payment_verification_service.dart';
import 'user_access_service.dart';

enum SyncStatus {
  offline,
  syncing,
  idle, // Up to date
  error,
  unauthorized, // 401: Token revoked, re-pairing needed
}

class SyncEngineState {
  final SyncStatus status;
  final DateTime? lastSyncedAt;
  final int pendingCount;
  final String? errorMessage;
  final String? progressText;
  final bool hasNegativeStock;

  const SyncEngineState({
    required this.status,
    this.lastSyncedAt,
    this.pendingCount = 0,
    this.errorMessage,
    this.progressText,
    this.hasNegativeStock = false,
  });

  SyncEngineState copyWith({
    SyncStatus? status,
    DateTime? lastSyncedAt,
    int? pendingCount,
    String? errorMessage,
    String? progressText,
    bool? hasNegativeStock,
  }) {
    return SyncEngineState(
      status: status ?? this.status,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      pendingCount: pendingCount ?? this.pendingCount,
      errorMessage: errorMessage ?? this.errorMessage,
      progressText: progressText ?? this.progressText,
      hasNegativeStock: hasNegativeStock ?? this.hasNegativeStock,
    );
  }
}

class SyncEngine {
  final AppDatabase db;
  final ApiClient api;
  final AuthStorage storage;
  final AppUpdateService? updateService;
  final LicenseGate? licenseGate;
  final ClockService? clockService;
  final LicenseStorage? licenseStorage;
  final UserAccessService? userAccessService;
  Future<void> Function()? onPaymentsPulled;

  final ValueNotifier<SyncEngineState> stateNotifier;

  Timer? _debounceTimer;
  Timer? _periodicTimer;
  bool _isSyncing = false;
  int _consecutiveFailures = 0;
  DateTime? _backoffUntil;

  static const int maxBatchSize = 100;
  static const int serverPageSize = 300;

  SyncEngine({
    required this.db,
    required this.api,
    required this.storage,
    this.updateService,
    this.licenseGate,
    this.clockService,
    this.licenseStorage,
    this.userAccessService,
    this.onPaymentsPulled,
  }) : stateNotifier = ValueNotifier(
         const SyncEngineState(status: SyncStatus.offline),
       ) {
    _init();
  }

  SyncEngineState get state => stateNotifier.value;

  Future<void> _init() async {
    final isOnline = await storage.isOnlineEnabled();
    final token = await storage.getDeviceToken();
    final lastSynced = await db.getLastSyncedAt();
    final pending = await db.countPendingOutbox();
    final negStock = await db.hasNegativeStock();

    stateNotifier.value = SyncEngineState(
      status: (isOnline && token != null)
          ? SyncStatus.idle
          : SyncStatus.offline,
      lastSyncedAt: lastSynced,
      pendingCount: pending,
      hasNegativeStock: negStock,
    );

    if (isOnline && token != null) {
      await db.requeueFailedOutbox();
      await _prepareHistoricalSyncRepair();
      startPeriodicSync();
    }
  }

  /// Repairs history created before sale headers were uploaded during pairing.
  /// This runs once per install so existing paired users do not need to pair again.
  Future<void> _prepareHistoricalSyncRepair() async {
    const repairKey = 'historical_sync_repair_v2';
    if (await db.getMeta(repairKey) == '1') return;
    if (!await db.needsHistoricalSyncRepair()) return;

    await db.requeueFailedOutbox();
    await db.seedOutboxFromHistory();
    await db.setMeta(repairKey, '1');
  }

  void startPeriodicSync() {
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      triggerSync(reason: 'periodic');
    });
  }

  void stopPeriodicSync() {
    _periodicTimer?.cancel();
    _periodicTimer = null;
  }

  /// Debounced sync trigger invoked after local database mutations.
  void notifyLocalMutation() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(seconds: 2), () {
      triggerSync(reason: 'local_mutation');
    });
    _updatePendingAndStockState();
  }

  /// App lifecycle trigger (on app resume).
  void onAppResume() {
    triggerSync(reason: 'app_resume');
  }

  /// Manual "Sync now" button trigger.
  Future<void> syncNow() async {
    _backoffUntil = null; // Clear backoff for manual user request
    await db.requeueFailedOutbox();
    await triggerSync(reason: 'manual_user');
  }

  /// Core sync execution loop with full idempotency, batching, and error handling.
  Future<void> triggerSync({
    String reason = 'unknown',
    void Function(int current, int total)? onProgress,
  }) async {
    if (_isSyncing) return;

    final isOnline = await storage.isOnlineEnabled();
    final token = await storage.getDeviceToken();
    if (!isOnline || token == null) {
      stateNotifier.value = state.copyWith(status: SyncStatus.offline);
      return;
    }

    // Check exponential backoff timer
    if (_backoffUntil != null && DateTime.now().isBefore(_backoffUntil!)) {
      return;
    }

    // Check if an app update is required that blocks online sync
    if (updateService != null) {
      final updateInfo = await updateService!.checkForUpdate();
      if (updateInfo != null && updateInfo.isSyncBlocked) {
        stateNotifier.value = state.copyWith(
          status: SyncStatus.error,
          errorMessage:
              'Online sync paused: Update required (min v${updateInfo.minSupported}). Local inventory and sales remain fully functional offline.',
          progressText: null,
        );
        return;
      }
    }

    _isSyncing = true;
    stateNotifier.value = state.copyWith(
      status: SyncStatus.syncing,
      errorMessage: null,
      progressText: 'Syncing with server...',
    );

    try {
      final serverUrl = await storage.getServerUrl();
      bool hasMoreServerChanges = true;
      bool hasMoreLocalChanges = true;
      bool pulledDigitalPayments = false;
      int? latestPermVersion;
      final serverRejections = <String>[];
      final initialPending = await db.countPendingOutbox();

      while (hasMoreServerChanges || hasMoreLocalChanges) {
        // 1. Fetch next batch of uncommitted outbox changes (up to 100)
        final outboxBatch = await db.getPendingOutboxBatch(limit: maxBatchSize);
        hasMoreLocalChanges = outboxBatch.length >= maxBatchSize;

        final wireChanges = <Map<String, dynamic>>[];
        final outboxIdMap = <String, String>{}; // entityId -> outboxId

        for (final item in outboxBatch) {
          final data = jsonDecode(item.payloadJson) as Map<String, dynamic>;
          // Keep outbox payloads backward-compatible with older server schemas
          if (item.entity == 'movement' && (data['vat_cents'] == 0 || data['vat_cents'] == null)) {
            data.remove('vat_cents');
          }
          if (item.entity == 'product') {
            if (data['variant'] == null) data.remove('variant');
            if (data['variant_group_id'] == null) data.remove('variant_group_id');
            if (data['has_vat'] != true) {
              data.remove('has_vat');
              data.remove('vat_mode');
              data.remove('vat_cents');
            }
          }
          // Ensure legacy or offline bank/wallet payments provide a valid provider_key
          if (item.entity == 'payment') {
            final method = data['method'] as String?;
            final pKey = data['provider_key'] as String?;
            if (pKey == null || pKey.isEmpty) {
              if (method == 'bank') {
                data['provider_key'] = 'bank.cbe';
              } else if (method == 'wallet') {
                data['provider_key'] = 'wallet.telebirr';
              }
            }
          }
          wireChanges.add({
            'id': item.entityId,
            'entity': item.entity,
            'op': item.op,
            'data': data,
            'client_ts': item.clientTs,
          });
          outboxIdMap[item.entityId] = item.id;
        }

        // 2. Fetch current high-water mark cursor
        final currentCursor = await db.getServerCursor();

        // 3. Dispatch POST /v1/sync
        final response = await api.sync(
          serverUrl: serverUrl,
          deviceToken: token,
          cursor: currentCursor,
          changes: wireChanges,
        );

        if (response.permVersion != null) {
          latestPermVersion = response.permVersion;
        }
        if (response.serverTime != null) {
          try {
            final st = DateTime.parse(response.serverTime!);
            await clockService?.calibrateFromServerTime(st);
          } catch (_) {}
        }

        for (final rejection in response.rejected) {
          final reason = rejection['reason'] ?? 'Rejected by server';
          if (reason.contains('license_expired')) {
            stateNotifier.value = state.copyWith(
              status: SyncStatus.error,
              errorMessage:
                  'Online sync paused: Shop license has expired. Ask owner to renew. Local records remain fully preserved.',
              progressText: null,
            );
            _isSyncing = false;
            return;
          }
          if (reason.contains('seat_limit')) {
            stateNotifier.value = state.copyWith(
              status: SyncStatus.error,
              errorMessage:
                  'Online sync paused: Active cashier terminal limit reached. Free a seat via the Telegram bot.',
              progressText: null,
            );
            _isSyncing = false;
            return;
          }
          // Stale conflicts and tie-breaker losses mean the server record is newer/winner.
          // Also ignore legacy server unknown-entity rejections for payment_verification.
          if (!reason.contains('stale_conflict') &&
              !reason.contains('tie_breaker_lost') &&
              !reason.contains('Unknown entity') &&
              !reason.contains('Unsupported entity')) {
            serverRejections.add('${rejection['id']}: $reason');
          }
        }

        // 4. Ingest accepted / rejected in a single local transaction
        await db.transaction(() async {
          // A. Mark accepted outbox entries
          final acceptedOutboxIds = <String>[];
          for (final entityId in response.accepted) {
            final outboxId = outboxIdMap[entityId];
            if (outboxId != null) {
              acceptedOutboxIds.add(outboxId);
            }
          }

          // B. Record rejected entries; treat stale_conflict & tie_breaker_lost as resolved under LWW
          final rejectedOutboxList = <Map<String, String>>[];
          for (final r in response.rejected) {
            final entityId = r['id'];
            final reason = r['reason'] ?? 'Rejected';
            final outboxId = outboxIdMap[entityId];
            if (outboxId != null) {
              if (reason.contains('stale_conflict') ||
                  reason.contains('tie_breaker_lost') ||
                  reason.contains('Unknown entity') ||
                  reason.contains('Unsupported entity')) {
                // LWW resolution or legacy server entity skip: clear from outbox.
                acceptedOutboxIds.add(outboxId);
              } else {
                rejectedOutboxList.add({'id': outboxId, 'reason': reason});
              }
            }
          }
          await db.markOutboxAccepted(acceptedOutboxIds);
          await db.markOutboxRejected(rejectedOutboxList);

          // C. Apply incoming server changes from other devices/bot
          for (final change in response.changes) {
            if (change['entity'] == 'payment') {
              final data = change['data'] as Map<String, dynamic>?;
              final method = data?['method']?.toString();
              if (method == 'bank' || method == 'wallet') {
                pulledDigitalPayments = true;
              }
            }
            await _applyIncomingChange(change);
          }

          // D. Store updated cursor and last sync timestamp
          await db.setServerCursor(response.cursor);
          await db.setLastSyncedAt(DateTime.now());
        });

        // Check if server has more pages (page size 300)
        hasMoreServerChanges = response.changes.length >= serverPageSize;

        final pendingCount = await db.countPendingOutbox();
        final negStock = await db.hasNegativeStock();

        if (initialPending > 0) {
          final completed = (initialPending - pendingCount).clamp(0, initialPending);
          onProgress?.call(completed, initialPending);
          stateNotifier.value = state.copyWith(
            pendingCount: pendingCount,
            hasNegativeStock: negStock,
            lastSyncedAt: DateTime.now(),
            progressText: 'Syncing: $completed of $initialPending records...',
          );
        } else {
          stateNotifier.value = state.copyWith(
            pendingCount: pendingCount,
            hasNegativeStock: negStock,
            lastSyncedAt: DateTime.now(),
          );
        }
      }

      // Sync successful: reset backoff
      _consecutiveFailures = 0;
      _backoffUntil = null;

      final finalPending = await db.countPendingOutbox();
      final finalNegStock = await db.hasNegativeStock();

      if (serverRejections.isNotEmpty) {
        final preview = serverRejections.take(3).join('; ');
        stateNotifier.value = state.copyWith(
          status: SyncStatus.error,
          pendingCount: finalPending,
          hasNegativeStock: finalNegStock,
          errorMessage:
              'Server rejected ${serverRejections.length} change(s): $preview',
          progressText: null,
        );
        return;
      }

      stateNotifier.value = state.copyWith(
        status: SyncStatus.idle,
        pendingCount: finalPending,
        hasNegativeStock: finalNegStock,
        progressText: null,
      );

      if (pulledDigitalPayments && onPaymentsPulled != null) {
        unawaited(onPaymentsPulled!());
      }

      // Refresh user role & permissions from /v1/me if not yet loaded or perm_version changed
      final accessSvc = userAccessService ?? UserAccessService.instance;
      if (accessSvc != null) {
        final needsProfile = accessSvc.current.userId == null ||
            (latestPermVersion != null && latestPermVersion != accessSvc.current.permVersion);
        if (needsProfile) {
          try {
            await syncUserProfile();
          } catch (_) {}
        }
      }

      // Fetch latest shop license from server if paired
      if (licenseGate != null) {
        try {
          await syncLicense();
        } catch (_) {}
      }
    } on UnauthorizedException {
      // 401: Token revoked or invalid
      _consecutiveFailures = 0;
      _backoffUntil = null;
      stopPeriodicSync();
      stateNotifier.value = state.copyWith(
        status: SyncStatus.unauthorized,
        errorMessage:
            'Device token revoked or unauthorized. Please re-pair your device.',
        progressText: null,
      );
    } on RateLimitedException catch (e) {
      _backoffUntil = DateTime.now().add(
        Duration(seconds: e.retryAfterSeconds),
      );
      stateNotifier.value = state.copyWith(
        status: SyncStatus.error,
        errorMessage: 'Rate limited. Pausing for ${e.retryAfterSeconds}s.',
        progressText: null,
      );
    } catch (e) {
      _applyExponentialBackoff();
      stateNotifier.value = state.copyWith(
        status: SyncStatus.error,
        errorMessage: 'Sync failed: $e',
        progressText: null,
      );
    } finally {
      _isSyncing = false;
      await _updatePendingAndStockState();
    }
  }

  /// Explicitly fetches `/v1/me` and updates local role/permissions cache.
  Future<UserPermissions?> syncUserProfile() async {
    final enabled = await storage.isOnlineEnabled();
    final token = await storage.getDeviceToken();
    final serverUrl = await storage.getServerUrl();
    if (!enabled || token == null || serverUrl.isEmpty) {
      return null;
    }

    final meData = await api.getMe(serverUrl: serverUrl, deviceToken: token);
    final userObj = meData['user'] as Map<String, dynamic>?;
    final meShopId = (userObj?['shop_id'] ?? meData['shop_id'])?.toString();
    if (meShopId != null && meShopId.isNotEmpty) {
      await licenseStorage?.savePairedShopUuid(meShopId);
    }

    final accessSvc = userAccessService ?? UserAccessService.instance;
    if (accessSvc != null) {
      return accessSvc.saveFromMeResponse(meData);
    }

    final meRole = (userObj?['role'] ?? meData['role'])?.toString();
    if (meRole != null && meRole.isNotEmpty) {
      await db.customStatement(
        'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?);',
        ['user_role', meRole],
      );
    }
    return null;
  }

  /// Explicitly sync license from server and return the verification result.
  Future<LicenseVerificationResult?> syncLicense() async {
    final enabled = await storage.isOnlineEnabled();
    final token = await storage.getDeviceToken();
    final serverUrl = await storage.getServerUrl();

    if (!enabled || token == null || serverUrl.isEmpty) {
      throw StateError('Device is not paired or online mode is disabled');
    }

    // 1. Fetch shop UUID from /v1/me if not already cached
    var shopUuid = await licenseStorage?.getPairedShopUuid();
    if (shopUuid == null || shopUuid.isEmpty) {
      try {
        final meData = await api.getMe(serverUrl: serverUrl, deviceToken: token);
        final userObj = meData['user'] as Map<String, dynamic>?;
        final meShopId = (userObj?['shop_id'] ?? meData['shop_id'])?.toString();
        final accessSvc = userAccessService ?? UserAccessService.instance;
        if (accessSvc != null) {
          await accessSvc.saveFromMeResponse(meData);
        } else {
          final meRole = (userObj?['role'] ?? meData['role'])?.toString();
          if (meRole != null && meRole.isNotEmpty) {
            await db.customStatement(
              'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?);',
              ['user_role', meRole],
            );
          }
        }
        if (meShopId != null && meShopId.isNotEmpty) {
          shopUuid = meShopId;
          await licenseStorage?.savePairedShopUuid(meShopId);
        }
      } catch (_) {}
    }

    // 2. Fetch license from /v1/license
    Map<String, dynamic> licData;
    try {
      licData = await api.getLicense(serverUrl: serverUrl, deviceToken: token);
    } on ApiException catch (e) {
      if (e.statusCode == 404) {
        throw ApiException(
          'Server /v1/license endpoint not found (404). Please ensure the latest server package is deployed or activate your token manually below.',
          404,
        );
      }
      rethrow;
    }
    final tokenStr = licData['token'] as String?;
    final returnedShopUuid = (licData['shop_uuid'] ?? licData['shop_id'])?.toString();
    if (returnedShopUuid != null && returnedShopUuid.isNotEmpty) {
      shopUuid = returnedShopUuid;
      await licenseStorage?.savePairedShopUuid(shopUuid);
    }

    final serverTime = licData['server_time'] as String?;
    if (serverTime != null) {
      final st = DateTime.tryParse(serverTime);
      if (st != null) await clockService?.calibrateFromServerTime(st);
    }

    if (tokenStr == null || tokenStr.trim().isEmpty) {
      await licenseGate?.reevaluate();
      return null;
    }

    final result = await licenseGate!.activateToken(tokenStr, shopUuid: shopUuid);
    return result;
  }

  /// First sync flow: seeds all existing offline history into the outbox
  /// and runs sync with interactive progress tracking.
  Future<void> runInitialHistorySync({
    void Function(int current, int total)? onProgress,
  }) async {
    // Pairing is also the explicit recovery path after an online database reset.
    // Replay all local entities, including entries previously marked synced.
    await db.requeueAllOutboxForFullResync();
    await db.setServerCursor(0);
    stateNotifier.value = state.copyWith(
      status: SyncStatus.syncing,
      progressText: 'Preparing offline data for cloud sync...',
    );

    // 1. Retry any records left failed by an earlier attempt, then seed
    // existing offline products and movements into the outbox.
    await db.requeueFailedOutbox();
    await db.seedOutboxFromHistory();
    final total = await db.countPendingOutbox();

    onProgress?.call(0, total);

    stateNotifier.value = state.copyWith(
      pendingCount: total,
      progressText: 'Uploading history: 0 of $total records...',
    );

    // 2. Run sync loop until outbox is empty
    await triggerSync(
      reason: 'initial_history_sync',
      onProgress: onProgress,
    );

    final remaining = await db.countPendingOutbox();
    onProgress?.call(total - remaining, total);

    if (state.status == SyncStatus.error || state.status == SyncStatus.unauthorized) {
      throw ApiException(state.errorMessage ?? 'Initial history sync failed.');
    }

    if (remaining > 0) {
      throw ApiException(
        'Initial sync could not complete: $remaining record(s) remaining.',
      );
    }

    stateNotifier.value = state.copyWith(
      status: SyncStatus.idle,
      pendingCount: remaining,
      progressText: null,
    );
  }

  /// Applies a single incoming change from the server.
  /// Movements: insert or ignore (append-only ledger).
  /// Products: Last-Write-Wins (LWW) by updated_at.
  @visibleForTesting
  Future<void> applyIncomingChangeForTesting(Map<String, dynamic> change) => _applyIncomingChange(change);

  Future<void> _applyIncomingChange(Map<String, dynamic> change) async {
    final entity = change['entity'] as String?;
    final op = change['op'] as String? ?? 'upsert';
    final data = change['data'] as Map<String, dynamic>?;

    if (data == null) return;

    if (entity == 'movement') {
      final movId = (data['id'] ?? change['id']) as String;
      final prodId = data['product_id'] as String;
      final type = data['type'] as String? ?? 'in';
      final qtyStr = data['qty']?.toString() ?? '0.000';
      final qtyMilli = QuantityFormatter.parseQty(qtyStr);
      final unitPrice = data['unit_price_cents'] is int
          ? data['unit_price_cents'] as int
          : int.tryParse(data['unit_price_cents']?.toString() ?? '0') ?? 0;
      final note = data['note'] as String?;
      final createdAt = data['created_at'] is int
          ? data['created_at'] as int
          : int.tryParse(data['created_at']?.toString() ?? '0') ??
                DateTime.now().millisecondsSinceEpoch;
      final locId = data['location_id'] as String?;
      final transferId = data['transfer_id'] as String?;
      final saleId = data['sale_id'] as String?;
      final sourceMovementId = data['source_movement_id']?.toString();
      final tracksStock = data['tracks_stock'] == null
          ? true
          : (data['tracks_stock'] == true ||
                data['tracks_stock'] == 1 ||
                data['tracks_stock'] == '1');
      final movVatCents = data['vat_cents'] is int
          ? data['vat_cents'] as int
          : int.tryParse(data['vat_cents']?.toString() ?? '0') ?? 0;

      final movement = Movement(
        id: movId,
        productId: prodId,
        type: type,
        qtyMilli: qtyMilli,
        unitPriceCents: unitPrice,
        vatCents: movVatCents,
        tracksStock: tracksStock,
        note: note,
        createdAtMs: createdAt,
        locationId: locId,
        transferId: transferId,
        saleId: saleId,
        sourceMovementId: sourceMovementId,
      );

      // Deduplicate compensating adjustments for voided sales
      if (type == 'adjust' && saleId != null) {
        final existingAdjust = await (db.select(db.movements)
              ..where((m) =>
                  m.saleId.equals(saleId) &
                  m.productId.equals(prodId) &
                  m.type.equals('adjust')))
            .get();
        if (existingAdjust.isNotEmpty) {
          return;
        }
      }

      // Append-only: insert or ignore duplicate IDs
      await db
          .into(db.movements)
          .insert(movement, mode: InsertMode.insertOrIgnore);
      final movUserId = data['user_id']?.toString();
      if (movUserId != null && movUserId.isNotEmpty) {
        await db.setRecordOwner('movement', movId, movUserId);
      }
      return;
    }

    if (entity == 'sale') {
      final saleId = (data['id'] ?? change['id']) as String;
      final totalCents = data['total_cents'] is int
          ? data['total_cents'] as int
          : int.tryParse(data['total_cents']?.toString() ?? '0') ?? 0;
      final createdAt = data['created_at'] is int
          ? data['created_at'] as int
          : int.tryParse(data['created_at']?.toString() ?? '0') ??
                DateTime.now().millisecondsSinceEpoch;
      final voidedAt = data['voided_at'] is int
          ? data['voided_at'] as int
          : (data['voided_at'] != null
                ? int.tryParse(data['voided_at'].toString())
                : null);
      final dueDate = data['due_date']?.toString();
      final customerId = data['customer_id']?.toString();
      final locId = data['location_id']?.toString();
      final note = data['note']?.toString();

      final existing = await (db.select(
        db.sales,
      )..where((s) => s.id.equals(saleId))).getSingleOrNull();
      final sale = Sale(
        id: saleId,
        locationId: locId,
        customerId: customerId,
        totalCents: totalCents,
        dueDate: dueDate,
        note: note,
        legacy:
            data['legacy'] == true ||
            data['legacy'] == 1 ||
            data['legacy'] == '1' ||
            (existing?.legacy ?? false),
        voidedAtMs: voidedAt,
        createdAtMs: existing?.createdAtMs ?? createdAt,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );

      await db.into(db.sales).insert(sale, mode: InsertMode.insertOrReplace);
      final saleUserId = data['user_id']?.toString();
      if (saleUserId != null && saleUserId.isNotEmpty) {
        await db.setRecordOwner('sale', saleId, saleUserId);
      }
      return;
    }

    if (entity == 'payment') {
      final payId = (data['id'] ?? change['id']) as String;
      final saleId = data['sale_id']?.toString();
      final customerId = data['customer_id']?.toString();
      final locId = data['location_id']?.toString();
      final method = data['method']?.toString() ?? 'cash';
      final providerKey = data['provider_key']?.toString();
      final amountCents = data['amount_cents'] is int
          ? data['amount_cents'] as int
          : int.tryParse(data['amount_cents']?.toString() ?? '0') ?? 0;
      final reference = data['reference']?.toString();
      final receivedAt = data['received_at'] is int
          ? data['received_at'] as int
          : int.tryParse(data['received_at']?.toString() ?? '0') ??
                DateTime.now().millisecondsSinceEpoch;

      final payment = Payment(
        id: payId,
        saleId: saleId,
        customerId: customerId,
        locationId: locId,
        method: method,
        providerKey: providerKey,
        amountCents: amountCents,
        reference: reference,
        receivedAtMs: receivedAt,
        createdAtMs: receivedAt,
      );

      // Deduplicate reversal payments for voided sales
      if (amountCents < 0 && saleId != null) {
        final existingReversal = await (db.select(db.payments)
              ..where((p) =>
                  p.saleId.equals(saleId) &
                  p.amountCents.equals(amountCents)))
            .get();
        if (existingReversal.isNotEmpty) {
          return;
        }
      }

      await db
          .into(db.payments)
          .insert(payment, mode: InsertMode.insertOrIgnore);
      final payUserId = data['user_id']?.toString();
      if (payUserId != null && payUserId.isNotEmpty) {
        await db.setRecordOwner('payment', payId, payUserId);
      }

      final vStatus = data['verification_status']?.toString();
      if (vStatus == PaymentVerificationRecord.statusVerified ||
          vStatus == PaymentVerificationRecord.statusUnverified) {
        final vAtMs = data['verified_at_ms'] is int
            ? data['verified_at_ms'] as int
            : int.tryParse(data['verified_at_ms']?.toString() ?? '');
        await db.upsertPaymentVerification(
          PaymentVerificationRecord(
            paymentId: payId,
            status: vStatus!,
            verifiedAtMs: vAtMs,
            source: 'owner_relay',
            updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          ),
          queueStatusOutbox: false,
        );
        PaymentVerificationService.instance?.revisionNotifier.value++;
      }
      return;
    }

    if (entity == 'payment_verification') {
      final payId = (data['id'] ?? change['id']) as String;
      final vStatus = data['verification_status']?.toString();
      if (vStatus == PaymentVerificationRecord.statusVerified ||
          vStatus == PaymentVerificationRecord.statusUnverified) {
        final vAtMs = data['verified_at_ms'] is int
            ? data['verified_at_ms'] as int
            : int.tryParse(data['verified_at_ms']?.toString() ?? '');
        await db.upsertPaymentVerification(
          PaymentVerificationRecord(
            paymentId: payId,
            status: vStatus!,
            verifiedAtMs: vAtMs,
            source: 'owner_relay',
            updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          ),
          queueStatusOutbox: false,
        );
        PaymentVerificationService.instance?.revisionNotifier.value++;
      }
      return;
    }

    if (entity == 'customer') {
      final custId = (data['id'] ?? change['id']) as String;
      final incomingUpdatedAt = data['updated_at'] is int
          ? data['updated_at'] as int
          : int.tryParse(data['updated_at']?.toString() ?? '0') ?? 0;

      final existing = await (db.select(
        db.customers,
      )..where((c) => c.id.equals(custId))).getSingleOrNull();
      if (existing != null && existing.updatedAtMs > incomingUpdatedAt) {
        return;
      }

      final isDelete = op == 'delete' || data['deleted_at'] != null;
      final name = data['name']?.toString() ?? (existing?.name ?? 'Customer');
      final phone = data['phone']?.toString();
      final note = data['note']?.toString() ?? existing?.note;

      final customer = Customer(
        id: custId,
        name: name,
        phone: phone,
        note: note,
        createdAtMs: existing?.createdAtMs ?? incomingUpdatedAt,
        updatedAtMs: incomingUpdatedAt,
        deletedAtMs: isDelete ? incomingUpdatedAt : null,
      );

      await db
          .into(db.customers)
          .insert(customer, mode: InsertMode.insertOrReplace);
      return;
    }

    if (entity == 'payment_provider') {
      final providerKey = (data['provider_key'] ?? change['id']) as String;
      final incomingUpdatedAt = data['updated_at'] is int
          ? data['updated_at'] as int
          : int.tryParse(data['updated_at']?.toString() ?? '0') ?? 0;

      final existing = await (db.select(
        db.paymentProviders,
      )..where((p) => p.providerKey.equals(providerKey))).getSingleOrNull();
      if (existing != null && existing.updatedAtMs > incomingUpdatedAt) {
        return;
      }

      final kind = data['kind']?.toString() ?? (existing?.kind ?? 'bank');
      final name = data['name']?.toString() ?? existing?.name;
      final enabled = data['enabled'] == true || data['enabled'] == 1;
      final favorite = data['favorite'] == true || data['favorite'] == 1;

      final provider = PaymentProvider(
        providerKey: providerKey,
        kind: kind,
        name: name,
        enabled: enabled,
        favorite: favorite,
        updatedAtMs: incomingUpdatedAt,
      );

      await db
          .into(db.paymentProviders)
          .insert(provider, mode: InsertMode.insertOrReplace);
      return;
    }

    if (entity == 'location') {
      final locId = (data['id'] ?? change['id']) as String;
      final incomingUpdatedAt = data['updated_at'] is int
          ? data['updated_at'] as int
          : int.tryParse(data['updated_at']?.toString() ?? '0') ?? 0;

      final existing = await (db.select(
        db.locations,
      )..where((l) => l.id.equals(locId))).getSingleOrNull();

      if (existing != null && existing.updatedAtMs > incomingUpdatedAt) {
        return;
      }

      final isDelete = op == 'delete';
      final name = data['name']?.toString() ?? (existing?.name ?? 'Location');
      final kind = data['kind']?.toString() ?? (existing?.kind ?? 'store');
      final isDefault = data['is_default'] == true || data['is_default'] == 1;
      final isActive = isDelete
          ? false
          : (data['is_active'] == true || data['is_active'] == 1);

      final location = Location(
        id: locId,
        name: name,
        kind: kind,
        isDefault: isDefault,
        isActive: isActive,
        updatedAtMs: incomingUpdatedAt,
      );

      await db
          .into(db.locations)
          .insert(location, mode: InsertMode.insertOrReplace);

      // If the server sent a default location, reconcile any locally-seeded default location
      // so movements created offline before pairing don't stay split across two "Main" UUIDs.
      if (isDefault && isActive) {
        final otherDefaults = await (db.select(db.locations)
              ..where((l) => l.isDefault.equals(true) & l.id.equals(locId).not()))
            .get();
        for (final oldLoc in otherDefaults) {
          await db.customStatement(
            'UPDATE movements SET location_id = ? WHERE location_id = ?;',
            [locId, oldLoc.id],
          );
          await db.customStatement(
            'UPDATE sales SET location_id = ? WHERE location_id = ?;',
            [locId, oldLoc.id],
          );
          await db.customStatement(
            "UPDATE app_settings SET value = ? WHERE key = 'device_location_id' AND value = ?;",
            [locId, oldLoc.id],
          );
          await (db.delete(db.locations)..where((l) => l.id.equals(oldLoc.id))).go();
        }
      }
      return;
    }

    if (entity == 'product') {
      final prodId = (data['id'] ?? change['id']) as String;
      final incomingUpdatedAt = data['updated_at'] is int
          ? data['updated_at'] as int
          : int.tryParse(data['updated_at']?.toString() ?? '0') ?? 0;

      final existing = await (db.select(
        db.products,
      )..where((p) => p.id.equals(prodId))).getSingleOrNull();

      // Last-Write-Wins: only overwrite if incoming updated_at is newer or equal
      if (existing != null && existing.updatedAtMs > incomingUpdatedAt) {
        // Local is strictly newer: retain local version
        return;
      }

      final isDelete = op == 'delete' || data['deleted_at'] != null;
      final name = data['name']?.toString() ?? (existing?.name ?? 'Product');
      final variantRaw = data.containsKey('variant')
          ? data['variant']?.toString()
          : existing?.variant;
      final variant = (variantRaw != null && variantRaw.trim().isNotEmpty)
          ? variantRaw.trim()
          : null;
      final variantGroupIdRaw = data.containsKey('variant_group_id')
          ? data['variant_group_id']?.toString()
          : existing?.variantGroupId;
      final variantGroupId =
          (variantGroupIdRaw != null && variantGroupIdRaw.trim().isNotEmpty)
              ? variantGroupIdRaw.trim()
              : null;
      final sku = data['sku']?.toString();
      final unit = data['unit']?.toString() ?? 'pcs';
      final kind = data['kind']?.toString() ?? (existing?.kind ?? 'stockable');
      final askPrice =
          data['ask_price'] == true ||
          data['ask_price'] == 1 ||
          data['ask_price'] == '1';
      final hasVat =
          data['has_vat'] == true ||
          data['has_vat'] == 1 ||
          data['has_vat'] == '1';
      final vatModeRaw = data['vat_mode']?.toString();
      final vatMode = (vatModeRaw == 'with_vat' || vatModeRaw == 'before_vat')
          ? vatModeRaw!
          : (existing?.vatMode ?? 'before_vat');
      final prodVatCents = data['vat_cents'] is int
          ? data['vat_cents'] as int
          : int.tryParse(data['vat_cents']?.toString() ?? '0') ?? 0;
      final kindChangedAt = data['kind_changed_at'] is int
          ? data['kind_changed_at'] as int
          : (data['kind_changed_at'] != null
                ? int.tryParse(data['kind_changed_at'].toString())
                : null);

      final costPrice = data['cost_price_cents'] is int
          ? data['cost_price_cents'] as int
          : int.tryParse(data['cost_price_cents']?.toString() ?? '0') ?? 0;
      final sellPrice = data['sell_price_cents'] is int
          ? data['sell_price_cents'] as int
          : int.tryParse(data['sell_price_cents']?.toString() ?? '0') ?? 0;
      final lowStockStr = data['low_stock_at']?.toString();
      final lowStockMilli = lowStockStr != null
          ? QuantityFormatter.parseQty(lowStockStr)
          : null;
      final isActive = isDelete
          ? false
          : (data['is_active'] == true || data['is_active'] == 1);

      final product = Product(
        id: prodId,
        name: name,
        variant: variant,
        variantGroupId: variantGroupId,
        sku: sku,
        unit: unit,
        kind: kind,
        costPriceCents: costPrice,
        sellPriceCents: sellPrice,
        askPrice: askPrice,
        hasVat: hasVat,
        vatMode: vatMode,
        vatCents: hasVat ? prodVatCents : 0,
        kindChangedAtMs: kindChangedAt ?? existing?.kindChangedAtMs,
        lowStockAtMilli: lowStockMilli,
        isActive: isActive,
        updatedAtMs: incomingUpdatedAt,
        deletedAtMs: isDelete ? incomingUpdatedAt : null,
      );

      await db
          .into(db.products)
          .insert(product, mode: InsertMode.insertOrReplace);

      // Ingest materials if provided
      if (data['materials'] is List) {
        await (db.delete(
          db.productMaterials,
        )..where((pm) => pm.productId.equals(prodId))).go();
        for (final item in (data['materials'] as List)) {
          if (item is Map) {
            final matId = (item['product_id'] ?? item['id'])?.toString();
            final qtyStr = item['qty']?.toString() ?? '0.000';
            final qtyMilli = QuantityFormatter.parseQty(qtyStr);
            if (matId != null && matId.isNotEmpty) {
              await db
                  .into(db.productMaterials)
                  .insert(
                    ProductMaterialsCompanion.insert(
                      productId: prodId,
                      materialProductId: matId,
                      qtyMilli: qtyMilli,
                    ),
                    mode: InsertMode.insertOrReplace,
                  );
            }
          }
        }
      }
    }

    if (entity == 'cash_flow') {
      final cfId = (data['id'] ?? change['id']) as String;
      if (op == 'delete' || data['deleted_at_ms'] != null) {
        await db.deleteCashFlowEntry(cfId, recordOutbox: false);
        return;
      }
      final type = data['type'] as String? ?? 'expense';
      final amountCents = data['amount_cents'] is int
          ? data['amount_cents'] as int
          : int.tryParse(data['amount_cents']?.toString() ?? '0') ?? 0;
      final category = data['category'] as String? ?? 'General';
      final paymentMethod = data['payment_method'] as String? ?? 'cash';
      final note = data['note'] as String?;
      final createdAt = data['created_at_ms'] is int
          ? data['created_at_ms'] as int
          : (data['created_at'] is int
              ? data['created_at'] as int
              : DateTime.now().millisecondsSinceEpoch);

      final entry = CashFlowEntry(
        id: cfId,
        type: type,
        amountCents: amountCents,
        category: category,
        paymentMethod: paymentMethod,
        note: note,
        createdAtMs: createdAt,
      );
      await db.insertCashFlowEntry(entry);
      return;
    }
  }

  /// Calculates exponential backoff with random jitter.
  void _applyExponentialBackoff() {
    _consecutiveFailures++;
    final baseSeconds = min(60, pow(2, min(_consecutiveFailures, 6)).toInt());
    // Jitter: ±25%
    final randomJitter = (Random().nextDouble() * 0.5) - 0.25;
    final delaySeconds = max(2, (baseSeconds * (1 + randomJitter)).round());

    _backoffUntil = DateTime.now().add(Duration(seconds: delaySeconds));
  }

  Future<void> _updatePendingAndStockState() async {
    final pending = await db.countPendingOutbox();
    final negStock = await db.hasNegativeStock();
    stateNotifier.value = state.copyWith(
      pendingCount: pending,
      hasNegativeStock: negStock,
    );
  }

  void dispose() {
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
  }
}
