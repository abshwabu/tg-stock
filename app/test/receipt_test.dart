import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/database/app_database.dart';
import 'package:app/repositories/ledger_repository.dart';
import 'package:app/services/receipt_service.dart';
import 'package:app/ui/screens/history_screen.dart';
import 'package:app/ui/screens/receipt_screen.dart';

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

  test('generateUniqueFilename includes date, time, and milliseconds', () {
    final f1 = ReceiptService.generateUniqueFilename(now: DateTime(2026, 12, 9, 7, 30, 15, 42));
    final f2 = ReceiptService.generateUniqueFilename(now: DateTime(2026, 12, 9, 7, 30, 15, 43));

    expect(f1, 'receipt_20261209_073015_042.pdf');
    expect(f2, 'receipt_20261209_073015_043.pdf');
    expect(f1, isNot(equals(f2)));
  });

  test('saveReceiptPdf generates valid PDF with subtotal, tax, and total', () async {
    await repo.setShopName('Addis Market');
    final prod = await repo.createProduct(
      name: 'Coffee Beans',
      variant: '1kg',
      sellPriceCents: 11500, // 100 + 15 VAT
      hasVat: true,
      vatMode: 'before_vat',
      vatCents: 1500,
      openingStockMilli: 10000,
    );

    await repo.recordSaleWithPayment(
      items: [
        SaleLineItem(product: prod, qtyMilli: 2000, unitPriceCents: 11500),
      ],
      paymentMethod: 'cash',
      paidAmountCents: 23000,
    );

    final sales = await repo.listSalesWithDetails();
    expect(sales.length, 1);

    final totals = ReceiptService.computeTotals(sales.first);
    expect(totals.totalCents, 23000);
    expect(totals.taxCents, 3000);
    expect(totals.subtotalCents, 20000);
    expect(totals.paidCents, 23000);

    final tempDir = await Directory.systemTemp.createTemp('receipt_test_');
    try {
      final service = ReceiptService();
      final file = await service.saveReceiptPdf(
        shopName: 'Addis Market',
        details: sales.first,
        directory: tempDir,
      );
      expect(await file.exists(), isTrue);
      expect(file.path, contains('receipt_'));
      expect(file.path, endsWith('.pdf'));

      final bytes = await file.readAsBytes();
      expect(bytes.length, greaterThan(100));
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    } finally {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets('Tapping a history sale opens ReceiptScreen with shop name, items, subtotal, tax, total', (tester) async {
    await repo.setShopName('Merkato Store');
    final prod = await repo.createProduct(
      name: 'Sugar',
      sellPriceCents: 11500,
      hasVat: true,
      vatMode: 'before_vat',
      vatCents: 1500,
      openingStockMilli: 5000,
    );

    await repo.recordSaleWithPayment(
      items: [
        SaleLineItem(product: prod, qtyMilli: 1000, unitPriceCents: 11500),
      ],
      paymentMethod: 'cash',
      paidAmountCents: 11500,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: HistoryScreen(repository: repo),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('115.00 ETB'), findsOneWidget);

    await tester.tap(find.text('115.00 ETB'));
    await tester.pumpAndSettle();

    expect(find.byType(ReceiptScreen), findsOneWidget);
    expect(find.text('Merkato Store'), findsOneWidget);
    expect(find.text('Sugar'), findsOneWidget);
    expect(find.text('Subtotal'), findsOneWidget);
    expect(find.text('100.00 ETB'), findsOneWidget);
    expect(find.text('Tax / VAT (15%)'), findsOneWidget);
    expect(find.text('15.00 ETB'), findsOneWidget);
    expect(find.text('TOTAL'), findsOneWidget);
    expect(find.text('Save PDF'), findsOneWidget);
    expect(find.text('Print Receipt'), findsOneWidget);
  });
}
