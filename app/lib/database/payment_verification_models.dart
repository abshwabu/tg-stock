/// Raw SMS message read from Android inbox or received in real time.
class SmsMessageData {
  final String? id;
  final String address;
  final int dateMs;
  final String body;

  const SmsMessageData({
    this.id,
    required this.address,
    required this.dateMs,
    required this.body,
  });

  factory SmsMessageData.fromMap(Map<dynamic, dynamic> map) {
    return SmsMessageData(
      id: map['id']?.toString(),
      address: (map['address'] ?? '').toString(),
      dateMs: map['dateMs'] is int
          ? map['dateMs'] as int
          : int.tryParse(map['dateMs']?.toString() ?? '0') ?? 0,
      body: (map['body'] ?? '').toString(),
    );
  }
}

/// Parsed incoming bank/wallet credit SMS stored strictly locally on the device.
/// Never synced to the server.
class BankSmsRecord {
  final String id;
  final String sender;
  final String? providerKey;
  final String reference;
  final String referenceNormalized;
  final String? altReferenceNormalized;
  final int amountCents;
  final int txDateMs;
  final int smsDateMs;
  final int createdAtMs;

  const BankSmsRecord({
    required this.id,
    required this.sender,
    this.providerKey,
    required this.reference,
    required this.referenceNormalized,
    this.altReferenceNormalized,
    required this.amountCents,
    required this.txDateMs,
    required this.smsDateMs,
    required this.createdAtMs,
  });

  factory BankSmsRecord.fromRow(Map<String, dynamic> row) {
    return BankSmsRecord(
      id: row['id'] as String,
      sender: row['sender'] as String,
      providerKey: row['provider_key'] as String?,
      reference: row['reference'] as String,
      referenceNormalized: row['reference_normalized'] as String,
      altReferenceNormalized: row['alt_reference_normalized'] as String?,
      amountCents: (row['amount_cents'] as num).toInt(),
      txDateMs: (row['tx_date_ms'] as num).toInt(),
      smsDateMs: (row['sms_date_ms'] as num).toInt(),
      createdAtMs: (row['created_at_ms'] as num).toInt(),
    );
  }
}

/// Verification result for a single bank or wallet payment.
class PaymentVerificationRecord {
  static const String statusVerified = 'verified';
  static const String statusUnverified = 'unverified';

  final String paymentId;
  final String status; // 'verified' or 'unverified'
  final int? verifiedAtMs;
  final String source; // 'local_sms' or 'owner_relay'
  final String? matchedSmsId;
  final String? matchedSender;
  final int updatedAtMs;

  const PaymentVerificationRecord({
    required this.paymentId,
    required this.status,
    this.verifiedAtMs,
    required this.source,
    this.matchedSmsId,
    this.matchedSender,
    required this.updatedAtMs,
  });

  bool get isVerified => status == statusVerified;

  factory PaymentVerificationRecord.fromRow(Map<String, dynamic> row) {
    return PaymentVerificationRecord(
      paymentId: row['payment_id'] as String,
      status: row['status'] as String,
      verifiedAtMs: (row['verified_at_ms'] as num?)?.toInt(),
      source: (row['source'] as String?) ?? 'local_sms',
      matchedSmsId: row['matched_sms_id'] as String?,
      matchedSender: row['matched_sender'] as String?,
      updatedAtMs: (row['updated_at_ms'] as num).toInt(),
    );
  }
}
