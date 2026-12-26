import '../database/payment_verification_models.dart';

/// Offline parser for Ethiopian bank and mobile wallet incoming credit SMS messages.
///
/// Strictly matches **incoming** credits (money received into the shop's account)
/// and ignores outgoing transfers, debits, ATM withdrawals, OTPs, cashback promos,
/// and marketing messages.
class BankSmsParser {
  BankSmsParser._();

  /// Normalizes a transaction reference for case-insensitive lookup.
  static String normalizeReference(String raw) {
    return raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  }

  /// Maps known Ethiopian bank/wallet SMS sender IDs to catalog provider keys.
  static String? detectProviderKey(String address, String body) {
    final addr = address.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
    final bodyLower = body.toLowerCase();

    if (addr == 'cbe' || addr.contains('combank')) return 'bank.cbe';
    if (addr == 'cbebirr' || addr.contains('cbebirr')) return 'wallet.cbebirr';
    if (addr == '127' || addr.contains('telebirr')) return 'wallet.telebirr';
    if (addr == 'mpesa' || addr == 'm-pesa' || addr.contains('mpesa')) {
      return 'wallet.mpesa';
    }
    if (addr == 'boa' || addr.contains('abyssinia') || addr == 'apollo') {
      return 'bank.abyssinia';
    }
    if (addr.contains('dashen') || addr == 'dbsuperapp') return 'bank.dashen';
    if (addr.contains('awashbirr')) return 'wallet.awashbirr';
    if (addr.contains('awash')) return 'bank.awash';
    if (addr.contains('wegagen')) return 'bank.wegagen';
    if (addr.contains('hibret') || addr.contains('unitedbank')) {
      return 'bank.hibret';
    }
    if (addr.contains('nib')) return 'bank.nib';
    if (addr.contains('coop')) return 'bank.coop';
    if (addr.contains('oromia')) return 'bank.oromia';
    if (addr.contains('lion')) return 'bank.lion';
    if (addr.contains('zemen')) return 'bank.zemen';
    if (addr.contains('bunna')) return 'bank.bunna';
    if (addr.contains('berhan')) return 'bank.berhan';
    if (addr.contains('abay')) return 'bank.abay';
    if (addr.contains('enat')) return 'bank.enat';
    if (addr.contains('amhara')) return 'bank.amhara';
    if (addr.contains('ahadu')) return 'bank.ahadu';
    if (addr.contains('siinqee') || addr.contains('sinqe')) return 'bank.siinqee';
    if (addr.contains('tsehay')) return 'bank.tsehay';
    if (addr == 'gbe' || addr.contains('globalbank')) return 'bank.global';
    if (addr.contains('gadaa')) return 'bank.gadaa';
    if (addr.contains('hijra')) return 'bank.hijra';
    if (addr.contains('zamzam')) return 'bank.zamzam';
    if (addr.contains('addisbank')) return 'bank.addis';
    if (addr.contains('debub')) return 'bank.debub';
    if (addr.contains('shabelle')) return 'bank.shabelle';
    if (addr.contains('hellocash')) return 'wallet.hellocash';
    if (addr.contains('amole')) return 'wallet.amole';
    if (addr.contains('kacha')) return 'wallet.kacha';

    // Secondary detection from official receipt domains inside body
    if (bodyLower.contains('cbe.com.et')) return 'bank.cbe';
    if (bodyLower.contains('ethiotelecom.et/receipt')) return 'wallet.telebirr';
    if (bodyLower.contains('bankofabyssinia.com')) return 'bank.abyssinia';
    if (bodyLower.contains('dashenbanksc.com')) return 'bank.dashen';

    return null;
  }

  /// Returns true if the sender appears to be a known bank or mobile wallet.
  static bool isBankSender(String address, String body) {
    return detectProviderKey(address, body) != null;
  }

  /// Parses an incoming SMS into a [BankSmsRecord] if and only if it represents
  /// an incoming bank/wallet **credit** with a parseable amount and reference.
  /// Returns `null` for non-bank SMS, debits, outgoing transfers, OTPs, and promos.
  static BankSmsRecord? parse(SmsMessageData sms) {
    final body = sms.body.trim();
    if (body.isEmpty) return null;

    final providerKey = detectProviderKey(sms.address, body);
    if (providerKey == null) return null;

    // 1. Reject outgoing transfers, debits, withdrawals, OTPs, vouchers, and promos
    if (_isExcludedNonCredit(body)) return null;

    // 2. Require a clear incoming credit indicator
    if (!_hasCreditIndicator(body)) return null;

    // 3. Extract transaction reference(s)
    final refs = _extractReferences(body, providerKey);
    if (refs.primary == null || refs.primary!.isEmpty) return null;

    final primaryNorm = normalizeReference(refs.primary!);
    if (primaryNorm.length < 5) return null;

    final altNorm = refs.alternate != null && refs.alternate!.isNotEmpty
        ? normalizeReference(refs.alternate!)
        : null;

    // 4. Extract credited ETB amount in cents
    final amountCents = _extractCreditedAmountCents(body);
    if (amountCents == null || amountCents <= 0) return null;

    // 5. Extract transaction timestamp (falls back to SMS arrival timestamp)
    final txDateMs = _extractDateMs(body) ?? sms.dateMs;
    final smsDateMs = sms.dateMs > 0 ? sms.dateMs : txDateMs;

    final id = _deterministicId(
      providerKey: providerKey,
      refNorm: primaryNorm,
      amountCents: amountCents,
      smsDateMs: smsDateMs,
    );

    return BankSmsRecord(
      id: id,
      sender: sms.address.trim(),
      providerKey: providerKey,
      reference: refs.primary!.trim(),
      referenceNormalized: primaryNorm,
      altReferenceNormalized:
          (altNorm != null && altNorm.isNotEmpty && altNorm != primaryNorm)
              ? altNorm
              : null,
      amountCents: amountCents,
      txDateMs: txDateMs,
      smsDateMs: smsDateMs,
      createdAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
    );
  }

  static bool _isExcludedNonCredit(String body) {
    final lower = body.toLowerCase();
    // Outgoing / debit / OTP / voucher / cashback promo keywords
    const excludedEn = [
      'successfully transferred',
      'you have transferred',
      'was debited',
      'has been debited',
      'is debited',
      'debit transaction',
      'you have withdrawn',
      'cash out voucher',
      'your otp',
      'one time password',
      'verification code',
      'beep call',
    ];
    for (final kw in excludedEn) {
      if (lower.contains(kw)) return true;
    }

    // Amharic outgoing / payment / cashback promo keywords
    const excludedAm = [
      'ልከዋል',
      'ከፍለዋል',
      'ተመላሽ ገንዘብ',
      'ወጪ ሆኗል',
      'ተቀንሷል',
    ];
    for (final kw in excludedAm) {
      if (body.contains(kw)) return true;
    }

    return false;
  }

  static bool _hasCreditIndicator(String body) {
    final lower = body.toLowerCase();
    const creditEn = [
      'you have received',
      'has been credited',
      'was credited',
      'is credited',
      'credited with',
      'credited by',
      'account credited',
      'deposited',
      'received etb',
      'received br',
    ];
    for (final kw in creditEn) {
      if (lower.contains(kw)) return true;
    }

    const creditAm = [
      'ተቀብለዋል',
      'ገቢ ተደርጓል',
      'ገቢ ሆኗል',
    ];
    for (final kw in creditAm) {
      if (body.contains(kw)) return true;
    }

    return false;
  }

  static ({String? primary, String? alternate}) _extractReferences(
    String body,
    String providerKey,
  ) {
    // 1. CBE BranchReceipt / Apps URL: BranchReceipt/FT26343TM70G&... or id=FT...
    final cbeBranchMatch = RegExp(
      r'BranchReceipt/([A-Za-z0-9]+)',
      caseSensitive: false,
    ).firstMatch(body);
    if (cbeBranchMatch != null) {
      return (primary: cbeBranchMatch.group(1), alternate: null);
    }

    // 2. Bank of Abyssinia receipt URL: ?trx=FT26285SJZRX97785
    final boaTrxMatch = RegExp(
      r'[?&]trx=([A-Za-z0-9]+)',
      caseSensitive: false,
    ).firstMatch(body);
    if (boaTrxMatch != null) {
      final full = boaTrxMatch.group(1)!;
      String? alt;
      // BOA slip URL appends 5-digit account suffix onto 12-char FT reference
      if (full.toUpperCase().startsWith('FT') && full.length > 12) {
        alt = full.substring(0, 12);
      }
      return (primary: full, alternate: alt);
    }

    // 3. Telebirr Amharic: የሂሳብ እንቅስቃሴ ቁጥርዎ DLO83NFT4O
    final telebirrAmMatch = RegExp(
      r'የሂሳብ\s+እንቅስቃሴ\s+ቁጥርዎ\s*[:፡]?\s*([A-Za-z0-9]+)',
    ).firstMatch(body);
    if (telebirrAmMatch != null) {
      return (primary: telebirrAmMatch.group(1), alternate: null);
    }

    // 4. M-Pesa Amharic: የገንዘብ ዝውውር መለያ ቁጥር ULJ43N2S4Y
    final mpesaAmMatch = RegExp(
      r'የገንዘብ\s+ዝውውር\s+መለያ\s+ቁጥር\s*[:፡]?\s*([A-Za-z0-9]+)',
    ).firstMatch(body);
    if (mpesaAmMatch != null) {
      return (primary: mpesaAmMatch.group(1), alternate: null);
    }

    // 5. CBE Birr / generic Txn ID: Txn ID DLP8206CIN2
    final txnIdMatch = RegExp(
      r'Txn\s*ID\s*[:#]?\s*([A-Za-z0-9-]+)',
      caseSensitive: false,
    ).firstMatch(body);
    if (txnIdMatch != null) {
      return (primary: txnIdMatch.group(1), alternate: null);
    }

    // 6. Explicit transaction reference / number / ref no
    final explicitRefMatch = RegExp(
      r'(?:transaction\s+(?:reference|number|no\.?|id)|ref(?:erence)?\s*(?:no\.?|number|id)?)\s*(?:is|:|#)?\s*([A-Za-z0-9-]{6,})',
      caseSensitive: false,
    ).firstMatch(body);
    if (explicitRefMatch != null) {
      return (primary: explicitRefMatch.group(1), alternate: null);
    }

    // 7. Receipt URL path: /receipt/<REF>
    final receiptPathMatch = RegExp(
      r'/receipt/([A-Za-z0-9_-]{6,})',
      caseSensitive: false,
    ).firstMatch(body);
    if (receiptPathMatch != null) {
      return (primary: receiptPathMatch.group(1), alternate: null);
    }

    // 8. CBE mobile receipt URL: mbreciept.cbe.com.et/v2-hfHCxONniuA8GNp9bNoR
    final cbeMobileMatch = RegExp(
      r'cbe\.com\.et/(v2-([A-Za-z0-9_-]{8,}))',
      caseSensitive: false,
    ).firstMatch(body);
    if (cbeMobileMatch != null) {
      return (
        primary: cbeMobileMatch.group(1),
        alternate: cbeMobileMatch.group(2),
      );
    }

    // 9. M-Pesa English leading code: "ULJ43N2S4Y Confirmed. You have received..."
    final mpesaEnMatch = RegExp(
      r'^([A-Z0-9]{8,14})\s+Confirmed\b',
      caseSensitive: false,
    ).firstMatch(body);
    if (mpesaEnMatch != null) {
      return (primary: mpesaEnMatch.group(1), alternate: null);
    }

    // 10. Standalone T24 FT reference token (e.g., FT26343TM70G)
    final ftMatch = RegExp(r'\b(FT[0-9]{5}[A-Z0-9]{4,})\b').firstMatch(body);
    if (ftMatch != null) {
      final full = ftMatch.group(1)!;
      final alt = full.length > 12 ? full.substring(0, 12) : null;
      return (primary: full, alternate: alt);
    }

    return (primary: null, alternate: null);
  }

  /// Extracts the credited ETB amount in cents (avoiding current/available balance).
  static int? _extractCreditedAmountCents(String body) {
    // Strip the balance clause so we never accidentally grab the account balance
    final beforeBalance = body.split(
      RegExp(
        r'(?:Your\s+(?:current\s+)?balance|Available\s+Balance|አሁን\s+ያለዎት|የእርስዎ\s+አሁን\s+ያለው)',
        caseSensitive: false,
      ),
    ).first;

    // Reject foreign-currency-only credits (e.g. "credited with USD 100.00")
    if (RegExp(r'\b(?:USD|EUR|GBP)\s+[0-9]', caseSensitive: false)
            .hasMatch(beforeBalance) &&
        !RegExp(r'(?:ETB|Birr|Br\.?|ብር)', caseSensitive: false)
            .hasMatch(beforeBalance)) {
      return null;
    }

    // Match "ETB 1,050.00" / "Br 500.00" / "Birr 500"
    final prefixCurrency = RegExp(
      r'\b(?:ETB|Birr|Br\.?)\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)',
      caseSensitive: false,
    ).firstMatch(beforeBalance);
    if (prefixCurrency != null) {
      return _parseAmountToCents(prefixCurrency.group(1)!);
    }

    // Match "2,000.00Br." / "50.00 ብር" / "500.00 ETB" / "500.00 Birr"
    final suffixCurrency = RegExp(
      r'([0-9][0-9,]*(?:\.[0-9]{1,2})?)\s*(?:ETB|Birr|Br\.?|ብር)',
      caseSensitive: false,
    ).firstMatch(beforeBalance);
    if (suffixCurrency != null) {
      return _parseAmountToCents(suffixCurrency.group(1)!);
    }

    return null;
  }

  static int? _parseAmountToCents(String raw) {
    final cleaned = raw.replaceAll(',', '').trim();
    final val = double.tryParse(cleaned);
    if (val == null || val <= 0) return null;
    return (val * 100).round();
  }

  static int? _extractDateMs(String body) {
    // 1. ISO date: 2026-12-24 (optional time)
    final isoMatch = RegExp(
      r'\b(\d{4})-(\d{2})-(\d{2})(?:[\sT]+(?:at\s+)?(\d{1,2}):(\d{2})(?::(\d{2}))?)?',
    ).firstMatch(body);
    if (isoMatch != null) {
      final year = int.parse(isoMatch.group(1)!);
      final month = int.parse(isoMatch.group(2)!);
      final day = int.parse(isoMatch.group(3)!);
      final hour = int.tryParse(isoMatch.group(4) ?? '12') ?? 12;
      final minute = int.tryParse(isoMatch.group(5) ?? '0') ?? 0;
      final second = int.tryParse(isoMatch.group(6) ?? '0') ?? 0;
      if (_isValidYmd(year, month, day)) {
        return DateTime(year, month, day, hour, minute, second)
            .millisecondsSinceEpoch;
      }
    }

    // 2. dd/MM/yyyy or dd/MM/yy (optional time with optional AM/PM)
    final dmyMatch = RegExp(
      r'\b(\d{1,2})/(\d{1,2})/(\d{2,4})(?:\s+(?:at\s+|በ\s+)?(\d{1,2}):(\d{2})(?::(\d{2}))?(?:\s*(AM|PM))?)?',
      caseSensitive: false,
    ).firstMatch(body);
    if (dmyMatch != null) {
      final day = int.parse(dmyMatch.group(1)!);
      final month = int.parse(dmyMatch.group(2)!);
      var year = int.parse(dmyMatch.group(3)!);
      if (year < 100) year += 2000;
      var hour = int.tryParse(dmyMatch.group(4) ?? '12') ?? 12;
      final minute = int.tryParse(dmyMatch.group(5) ?? '0') ?? 0;
      final second = int.tryParse(dmyMatch.group(6) ?? '0') ?? 0;
      final ampm = dmyMatch.group(7)?.toUpperCase();
      if (ampm == 'PM' && hour < 12) hour += 12;
      if (ampm == 'AM' && hour == 12) hour = 0;

      if (_isValidYmd(year, month, day)) {
        return DateTime(year, month, day, hour, minute, second)
            .millisecondsSinceEpoch;
      }
    }

    return null;
  }

  static bool _isValidYmd(int year, int month, int day) {
    return year >= 2020 &&
        year <= 2100 &&
        month >= 1 &&
        month <= 12 &&
        day >= 1 &&
        day <= 31;
  }

  static String _deterministicId({
    required String providerKey,
    required String refNorm,
    required int amountCents,
    required int smsDateMs,
  }) {
    // Bucket timestamp to the minute so re-reading inbox vs real-time broadcast
    // produces the exact same id and deduplicates cleanly.
    final minuteBucket = smsDateMs ~/ 60000;
    return '${providerKey}_${refNorm}_${amountCents}_$minuteBucket';
  }
}
