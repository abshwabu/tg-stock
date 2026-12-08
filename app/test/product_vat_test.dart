import 'package:flutter_test/flutter_test.dart';

import 'package:app/database/app_database.dart';
import 'package:app/repositories/ledger_repository.dart';

void main() {
  late AppDatabase db;
  late LedgerRepository repo;

  setUp(() {
    db = AppDatabase.inMemory();
    repo = LedgerRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('VatCalculator computes 15% VAT for before_vat and with_vat modes', () {
    expect(VatCalculator.vatFromBeforePrice(10000), 1500);
    expect(VatCalculator.vatFromInclusivePrice(11500), 1500);
    expect(VatCalculator.vatFromBeforePrice(0), 0);
    expect(VatCalculator.vatFromInclusivePrice(0), 0);
  });

  test('VAT setting can be toggled off and on', () async {
    expect(await repo.getVatEnabled(), isTrue);
    await repo.setVatEnabled(false);
    expect(await repo.getVatEnabled(), isFalse);
    await repo.setVatEnabled(true);
    expect(await repo.getVatEnabled(), isTrue);
  });

  test('Sales record and report VAT separately', () async {
    final beforeVatProd = await repo.createProduct(
      name: 'Keyboard',
      sellPriceCents: 11500, // 100 + 15% VAT
      hasVat: true,
      vatMode: 'before_vat',
      vatCents: 1500,
      openingStockMilli: 10000,
    );

    final withVatProd = await repo.createProduct(
      name: 'Mouse',
      sellPriceCents: 23000, // 200 + 30 VAT inclusive
      hasVat: true,
      vatMode: 'with_vat',
      vatCents: 3000,
      openingStockMilli: 10000,
    );

    await repo.recordSale(
      items: [
        SaleLineItem(product: beforeVatProd, qtyMilli: 2000, unitPriceCents: 11500), // 3000 VAT
        SaleLineItem(product: withVatProd, qtyMilli: 1000, unitPriceCents: 23000), // 3000 VAT
      ],
    );

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final report = await repo.getSalesReport(
      fromMs: now - 60000,
      toMs: now + 60000,
    );

    expect(report.totalRevenueCents, 46000);
    expect(report.totalVatCents, 6000);
  });
}
