import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/database/app_database.dart';
import 'package:app/repositories/ledger_repository.dart';
import 'package:app/services/auth_storage.dart';
import 'package:app/services/bank_sms_parser.dart';
import 'package:app/services/payment_verification_service.dart';
import 'package:app/services/sms_platform_channel.dart';
import 'package:app/ui/screens/history_screen.dart';
import 'package:app/ui/theme.dart';

class _FakeSmsSource implements SmsPlatformSource {
  bool granted = true;
  final List<SmsMessageData> inbox;
  final StreamController<SmsMessageData> _controller =
      StreamController<SmsMessageData>.broadcast();

  _FakeSmsSource({List<SmsMessageData>? inbox}) : inbox = inbox ?? [];

  void emitIncoming(SmsMessageData sms) {
    inbox.insert(0, sms);
    _controller.add(sms);
  }

  @override
  Future<bool> hasPermission() async => granted;

  @override
  Future<bool> requestPermission() async {
    granted = true;
    return true;
  }

  @override
  Future<List<SmsMessageData>> readInboxMessages({
    int sinceMs = 0,
    int limit = 500,
  }) async {
    return inbox.where((m) => m.dateMs >= sinceMs).take(limit).toList();
  }

  @override
  Stream<SmsMessageData> get incomingSmsStream => _controller.stream;

  Future<void> close() => _controller.close();
}

void main() {
  group('BankSmsParser', () {
    final sampleTs = DateTime(2026, 12, 24, 17, 40).millisecondsSinceEpoch;

    test('parses CBE mobile incoming credit SMS', () {
      final parsed = BankSmsParser.parse(SmsMessageData(
        address: 'CBE',
        dateMs: sampleTs,
        body:
            'Dear Shop Owner You have received ETB 1,050.00 from account 1********3478 (Customer Name) to your account 1********0989. Your current balance is ETB 29,003.12. Thanks for Banking with CBE. https://mbreciept.cbe.com.et/v2-abc123XYZ789000',
      ));

      expect(parsed, isNotNull);
      expect(parsed!.providerKey, 'bank.cbe');
      expect(parsed.amountCents, 105000);
      expect(parsed.referenceNormalized, 'V2ABC123XYZ789000');
      expect(parsed.altReferenceNormalized, 'ABC123XYZ789000');
    });

    test('parses CBE branch incoming credit SMS with FT reference', () {
      final parsed = BankSmsParser.parse(SmsMessageData(
        address: 'CBE',
        dateMs: sampleTs,
        body:
            'Dear Shop Owner your Account 1********0989 has been credited by ACME TRADING with ETB 26456.00. Your Current Balance is ETB 42281.12. Thank you for Banking with CBE! for Reciept https://apps.cbe.com.et:100/BranchReceipt/FT26343TM70G&08280989',
      ));

      expect(parsed, isNotNull);
      expect(parsed!.providerKey, 'bank.cbe');
      expect(parsed.amountCents, 2645600);
      expect(parsed.referenceNormalized, 'FT26343TM70G');
    });

    test('parses Telebirr Amharic incoming credit SMS', () {
      final parsed = BankSmsParser.parse(SmsMessageData(
        address: '127',
        dateMs: sampleTs,
        body:
            'ውድ ShopOwner\nከ Sample Customer(2519****1234) 50.00 ብር በ 24/12/2026 17:39:04 ተቀብለዋል፡፡ የሂሳብ እንቅስቃሴ ቁጥርዎ DLO83NFT4O ነዉ፡፡ አሁን ያለዎት ቀሪ ሂሳብ  276.07 ብር ነዉ፡፡\nበቴሌብር ስለተገለገሉ እናመሰግናለን',
      ));

      expect(parsed, isNotNull);
      expect(parsed!.providerKey, 'wallet.telebirr');
      expect(parsed.amountCents, 5000);
      expect(parsed.referenceNormalized, 'DLO83NFT4O');
      final dt = DateTime.fromMillisecondsSinceEpoch(parsed.txDateMs);
      expect(dt.year, 2026);
      expect(dt.month, 12);
      expect(dt.day, 24);
    });

    test('parses CBE Birr incoming credit SMS', () {
      final parsed = BankSmsParser.parse(SmsMessageData(
        address: 'CBEBirr',
        dateMs: sampleTs,
        body:
            'Dear owner, your CBE Birr account has been credited with 2,000.00Br.\nfrom Sample Sender on 25/12/26 08:58,Txn ID DLP8206CIN2. Your balance is 3,053.61Br. Thank you!',
      ));

      expect(parsed, isNotNull);
      expect(parsed!.providerKey, 'wallet.cbebirr');
      expect(parsed.amountCents, 200000);
      expect(parsed.referenceNormalized, 'DLP8206CIN2');
      final dt = DateTime.fromMillisecondsSinceEpoch(parsed.txDateMs);
      expect(dt.year, 2026);
      expect(dt.month, 12);
      expect(dt.day, 25);
    });

    test('parses M-Pesa Amharic credit SMS and ignores cashback promos', () {
      final credit = BankSmsParser.parse(SmsMessageData(
        address: 'MPESA',
        dateMs: sampleTs,
        body:
            'ውድ Owner፣ 5,000.00 ብር ከ Sample Sender በ 19/12/26 በ 6:35 PM ላይ ተቀብለዋል። የገንዘብ ዝውውር መለያ ቁጥር ULJ43N2S4Y ነው። የእርስዎ አሁን ያለው የM-PESA ቀሪ ሒሳብ 5,005.15 ብር ነው።',
      ));

      expect(credit, isNotNull);
      expect(credit!.providerKey, 'wallet.mpesa');
      expect(credit.amountCents, 500000);
      expect(credit.referenceNormalized, 'ULJ43N2S4Y');

      final cashback = BankSmsParser.parse(SmsMessageData(
        address: 'MPESA',
        dateMs: sampleTs,
        body: 'እንኳን ደስ አለዎት፣ በM-PESA በኩል ስለከፈሉ 0.90 ብር ተመላሽ ገንዘብ ተቀብለዋል።',
      ));
      expect(cashback, isNull);
    });

    test('parses Bank of Abyssinia credit SMS with full and 12-char FT prefix ref', () {
      final parsed = BankSmsParser.parse(SmsMessageData(
        address: 'BOA',
        dateMs: sampleTs,
        body:
            'Dear Owner, your account 7*****27 was credited with ETB 135,000.00 by Sample Buyer. Available Balance: ETB 135,073.62.\nReceipt: https://cs.bankofabyssinia.com/slip/?trx=FT26285SJZRX97785\nFeedback: https://cs.bankofabyssinia.com/cs/?trx=CFT26285SJZRX',
      ));

      expect(parsed, isNotNull);
      expect(parsed!.providerKey, 'bank.abyssinia');
      expect(parsed.amountCents, 13500000);
      expect(parsed.referenceNormalized, 'FT26285SJZRX97785');
      expect(parsed.altReferenceNormalized, 'FT26285SJZRX');
    });

    test('ignores outgoing transfers, debits, withdrawals, OTPs, and non-bank SMS', () {
      expect(
        BankSmsParser.parse(SmsMessageData(
          address: 'CBE',
          dateMs: sampleTs,
          body:
              'Dear Owner You have successfully transferred ETB 200.00 from account 1********0989 to account 1********6221. Your current balance is ETB 19,182.12.',
        )),
        isNull,
      );

      expect(
        BankSmsParser.parse(SmsMessageData(
          address: '127',
          dateMs: sampleTs,
          body:
              'ውድ Owner\nወደ Receiver(2519****1234) 20.00 ብር በ 26/12/2026 08:39:05 ልከዋል። የሂሳብ እንቅስቃሴ ቁጥርዎ DLQ166A4PZ ነዉ።',
        )),
        isNull,
      );

      expect(
        BankSmsParser.parse(SmsMessageData(
          address: 'BOA',
          dateMs: sampleTs,
          body:
              'Dear Owner, your account 7*****27 was debited with ETB 3.01. Available Balance: ETB 897.60. Receipt: https://cs.bankofabyssinia.com/slip/?trx=FT26339GJ73771427',
        )),
        isNull,
      );

      expect(
        BankSmsParser.parse(SmsMessageData(
          address: 'CBE',
          dateMs: sampleTs,
          body: 'Your OTP for ATM cash withdrawal of 2,000.00 is: 43380.',
        )),
        isNull,
      );

      expect(
        BankSmsParser.parse(SmsMessageData(
          address: '+251911000000',
          dateMs: sampleTs,
          body: 'You have received ETB 500.00 Txn ID FAKE123456',
        )),
        isNull,
      );
    });
  });

  group('PaymentVerificationService', () {
    late AppDatabase db;
    late LedgerRepository repo;
    late _FakeSmsSource fakeSms;
    late InMemoryAuthStorage authStorage;
    late PaymentVerificationService service;

    setUp(() async {
      db = AppDatabase.inMemory();
      repo = LedgerRepository(db);
      fakeSms = _FakeSmsSource();
      authStorage = InMemoryAuthStorage();
      await authStorage.setOnlineEnabled(true);
      await authStorage.saveDeviceToken('owner-token');

      service = PaymentVerificationService(
        db: db,
        smsSource: fakeSms,
        authStorage: authStorage,
      );
      await service.setEnabled(true);
    });

    tearDown(() async {
      await service.dispose();
      await fakeSms.close();
      await db.close();
    });

    Future<Payment> recordDigitalSale({
      required String method,
      required String providerKey,
      required int amountCents,
      required String reference,
      required int receivedAtMs,
    }) async {
      final prod = await repo.createProduct(
        name: 'Item',
        sellPriceCents: amountCents,
        openingStockMilli: 10000,
      );
      final sale = await repo.recordSaleWithPayment(
        items: [SaleLineItem(product: prod, qtyMilli: 1000, unitPriceCents: amountCents)],
        paymentMethod: method,
        providerKey: providerKey,
        paidAmountCents: amountCents,
        reference: reference,
      );
      // Adjust received_at_ms for deterministic date testing
      await db.customStatement(
        'UPDATE payments SET received_at_ms = ? WHERE sale_id = ?;',
        [receivedAtMs, sale.id],
      );
      final payments = await (db.select(db.payments)
            ..where((p) => p.saleId.equals(sale.id)))
          .get();
      return payments.first;
    }

    test('verifies matching ref + amount + date (same day & ±1 day) and queues status-only outbox', () async {
      final txDate = DateTime(2026, 12, 24, 17, 39);
      fakeSms.inbox.add(SmsMessageData(
        id: '1',
        address: '127',
        dateMs: txDate.millisecondsSinceEpoch,
        body:
            'ውድ Owner\nከ Buyer(2519****1111) 500.00 ብር በ 24/12/2026 17:39:04 ተቀብለዋል፡፡ የሂሳብ እንቅስቃሴ ቁጥርዎ DLO83NFT4O ነዉ፡፡ አሁን ያለዎት ቀሪ ሂሳብ 1,500.00 ብር ነዉ፡፡',
      ));

      // Recorded next day (within ±1 day tolerance) with lowercase/spaces ref
      final nextDayMs = DateTime(2026, 12, 25, 9, 0).millisecondsSinceEpoch;
      final payment = await recordDigitalSale(
        method: 'wallet',
        providerKey: 'wallet.telebirr',
        amountCents: 50000,
        reference: ' dlo83nft4o ',
        receivedAtMs: nextDayMs,
      );

      final res = await service.scanInboxAndVerify(fullRescan: true);
      expect(res.newlyVerified, 1);

      final verif = await db.getPaymentVerification(payment.id);
      expect(verif, isNotNull);
      expect(verif!.isVerified, isTrue);

      // Outbox entry contains ONLY status metadata — never SMS body or bank balance
      final outboxRows = await (db.select(db.outboxEntries)
            ..where((o) => o.entity.equals('payment_verification')))
          .get();
      expect(outboxRows.length, 1);
      final payload = jsonDecode(outboxRows.first.payloadJson) as Map<String, dynamic>;
      expect(payload.keys.toSet(), {'id', 'verification_status', 'verified_at_ms'});
      expect(payload['id'], payment.id);
      expect(payload['verification_status'], 'verified');
    });

    test('marks payment unverified when amount or date (>1 day) does not match', () async {
      final txDate = DateTime(2026, 12, 20, 10, 0);
      fakeSms.inbox.add(SmsMessageData(
        id: '2',
        address: 'CBEBirr',
        dateMs: txDate.millisecondsSinceEpoch,
        body:
            'Dear owner, your CBE Birr account has been credited with 2,000.00Br. from Buyer on 20/12/26 10:00,Txn ID DLP8206CIN2. Your balance is 3,000.00Br.',
      ));

      // Wrong amount (1,500 instead of 2,000)
      final wrongAmountPayment = await recordDigitalSale(
        method: 'wallet',
        providerKey: 'wallet.cbebirr',
        amountCents: 150000,
        reference: 'DLP8206CIN2',
        receivedAtMs: txDate.millisecondsSinceEpoch,
      );

      // Wrong date (3 days later)
      final wrongDatePayment = await recordDigitalSale(
        method: 'wallet',
        providerKey: 'wallet.cbebirr',
        amountCents: 200000,
        reference: 'DLP8206CIN2',
        receivedAtMs: DateTime(2026, 12, 23, 10, 0).millisecondsSinceEpoch,
      );

      await service.scanInboxAndVerify(fullRescan: true);

      expect((await db.getPaymentVerification(wrongAmountPayment.id))?.isVerified, isFalse);
      expect((await db.getPaymentVerification(wrongDatePayment.id))?.isVerified, isFalse);
    });

    test('prevents reusing the same bank SMS reference for two different payments', () async {
      final txDate = DateTime(2026, 12, 24, 12, 0);
      fakeSms.inbox.add(SmsMessageData(
        id: '3',
        address: 'BOA',
        dateMs: txDate.millisecondsSinceEpoch,
        body:
            'Dear Owner, your account 7*****27 was credited with ETB 1,000.00 by Buyer. Available Balance: ETB 5,000.00. Receipt: https://cs.bankofabyssinia.com/slip/?trx=FT26285SJZRX97785',
      ));

      final p1 = await recordDigitalSale(
        method: 'bank',
        providerKey: 'bank.abyssinia',
        amountCents: 100000,
        reference: 'FT26285SJZRX',
        receivedAtMs: txDate.millisecondsSinceEpoch,
      );
      final p2 = await recordDigitalSale(
        method: 'bank',
        providerKey: 'bank.abyssinia',
        amountCents: 100000,
        reference: 'FT26285SJZRX',
        receivedAtMs: txDate.millisecondsSinceEpoch + 1000,
      );

      await service.scanInboxAndVerify(fullRescan: true);

      final v1 = await db.getPaymentVerification(p1.id);
      final v2 = await db.getPaymentVerification(p2.id);
      // Exactly one payment can claim that SMS; the replay stays unverified
      expect([v1?.isVerified == true, v2?.isVerified == true].where((b) => b).length, 1);
    });

    test('real-time incoming SMS automatically flips unverified payment to verified', () async {
      final now = DateTime.now();
      final payment = await recordDigitalSale(
        method: 'wallet',
        providerKey: 'wallet.telebirr',
        amountCents: 75000,
        reference: 'DLZ999LIVE',
        receivedAtMs: now.millisecondsSinceEpoch,
      );

      await service.verifyPayment(payment);
      expect((await db.getPaymentVerification(payment.id))?.isVerified, isFalse);

      // Start real-time listener and emit arriving SMS
      await service.startListening();
      final dd = now.day.toString().padLeft(2, '0');
      final mm = now.month.toString().padLeft(2, '0');
      fakeSms.emitIncoming(SmsMessageData(
        address: '127',
        dateMs: now.millisecondsSinceEpoch,
        body:
            'ውድ Owner\nከ Buyer(2519****0000) 750.00 ብር በ $dd/$mm/${now.year} 10:00:00 ተቀብለዋል፡፡ የሂሳብ እንቅስቃሴ ቁጥርዎ DLZ999LIVE ነዉ፡፡ አሁን ያለዎት ቀሪ ሂሳብ 1,750.00 ብር ነዉ፡፡',
      ));

      // Allow async stream handler to process
      await Future.delayed(const Duration(milliseconds: 100));

      final updated = await db.getPaymentVerification(payment.id);
      expect(updated?.isVerified, isTrue);
    });
  });

  testWidgets('HistoryScreen shows Verified Payment and Unverified badges for digital sales', (tester) async {
    final db = AppDatabase.inMemory();
    final repo = LedgerRepository(db);
    final fakeSms = _FakeSmsSource();
    final svc = PaymentVerificationService(db: db, smsSource: fakeSms);

    try {
      final prod = await repo.createProduct(
        name: 'Coffee',
        sellPriceCents: 25000,
        openingStockMilli: 10000,
      );

      final verifiedSale = await repo.recordSaleWithPayment(
        items: [SaleLineItem(product: prod, qtyMilli: 1000, unitPriceCents: 25000)],
        paymentMethod: 'bank',
        providerKey: 'bank.cbe',
        paidAmountCents: 25000,
        reference: 'FT26343TM70G',
      );
      final verifiedPayment = (await (db.select(db.payments)
                ..where((p) => p.saleId.equals(verifiedSale.id)))
              .get())
          .first;
      await db.upsertPaymentVerification(PaymentVerificationRecord(
        paymentId: verifiedPayment.id,
        status: PaymentVerificationRecord.statusVerified,
        verifiedAtMs: DateTime.now().millisecondsSinceEpoch,
        source: 'local_sms',
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      ));

      final unverifiedSale = await repo.recordSaleWithPayment(
        items: [SaleLineItem(product: prod, qtyMilli: 1000, unitPriceCents: 25000)],
        paymentMethod: 'wallet',
        providerKey: 'wallet.telebirr',
        paidAmountCents: 25000,
        reference: 'UNMATCHED99',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: HistoryScreen(
            repository: repo,
            paymentVerificationService: svc,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final verifiedBadge = find.byKey(Key('payment_verification_badge_${verifiedSale.id}'));
      final unverifiedBadge = find.byKey(Key('payment_verification_badge_${unverifiedSale.id}'));

      expect(verifiedBadge, findsOneWidget);
      expect(find.descendant(of: verifiedBadge, matching: find.text('Verified Payment')), findsOneWidget);

      expect(unverifiedBadge, findsOneWidget);
      expect(find.descendant(of: unverifiedBadge, matching: find.text('Unverified')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    } finally {
      await svc.dispose();
      await fakeSms.close();
      await db.close();
    }
  });
}
