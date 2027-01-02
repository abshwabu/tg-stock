import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/database/app_database.dart';
import 'package:app/repositories/ledger_repository.dart';
import 'package:app/services/product_image_service.dart';
import 'package:app/ui/screens/sale_screen.dart';

void main() {
  late AppDatabase db;
  late LedgerRepository repo;
  late Directory tempImgDir;

  setUp(() {
    tempImgDir = Directory.systemTemp.createTempSync('tgstock_sale_flow_test_');
    ProductImageService.baseDirOverride = tempImgDir;
    db = AppDatabase.inMemory();
    repo = LedgerRepository(db);
  });

  tearDown(() async {
    await db.close();
    ProductImageService.baseDirOverride = null;
    if (tempImgDir.existsSync()) {
      tempImgDir.deleteSync(recursive: true);
    }
  });

  Widget buildTestWidget({VoidCallback? onMutation, Locale locale = const Locale('en')}) {
    return MaterialApp(
      locale: locale,
      home: SaleScreen(
        repository: repo,
        onMutation: onMutation,
      ),
    );
  }

  testWidgets('Sale flow: select product from on-screen product list, add to cart, and finish sale', (WidgetTester tester) async {
    // 1. Setup product with initial stock
    final product = await repo.createProduct(
      name: 'Berbere (በርበሬ)',
      sellPriceCents: 25000, // 250.00 ETB
      openingStockMilli: 10000, // 10.0 kg
      unit: 'kg',
    );

    // 2. Pump widget
    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    // Verify products are listed on screen and initial total is zero
    expect(find.widgetWithText(ListTile, 'Berbere (በርበሬ)'), findsOneWidget);
    expect(find.text('Finish Sale'), findsOneWidget);
    expect(find.text('0.00 ETB'), findsOneWidget);

    // 3. Tap the product in the on-screen list
    await tester.tap(find.widgetWithText(ListTile, 'Berbere (በርበሬ)'));
    await tester.pumpAndSettle();

    // 4. In the quantity sheet, choose quantity +2
    expect(find.text('+2'), findsOneWidget);
    await tester.tap(find.text('+2'));
    await tester.pumpAndSettle();

    // Tap Add to Cart
    expect(find.textContaining('Add to Cart'), findsOneWidget);
    await tester.tap(find.textContaining('Add to Cart'));
    await tester.pumpAndSettle();

    // 5. Verify item appears in the cart indicator & bottom bar total
    expect(find.textContaining('🛒 2 kg'), findsOneWidget);
    expect(find.text('500.00 ETB'), findsOneWidget); // grand total

    // Open Cart sheet via View Cart
    expect(find.textContaining('View Cart'), findsOneWidget);
    await tester.tap(find.textContaining('View Cart'));
    await tester.pumpAndSettle();

    // Inside Cart sheet: verify line items and totals
    expect(find.textContaining('2 kg × 250.00 ETB'), findsOneWidget);
    expect(find.text('500.00 ETB'), findsWidgets);

    // Close Cart sheet by tapping Close Cart icon
    expect(find.byTooltip('Close Cart'), findsOneWidget);
    await tester.tap(find.byTooltip('Close Cart'));
    await tester.pumpAndSettle();

    // 6. Finish Sale opens Payment step (Cash preselected, 1-tap finish)
    await tester.tap(find.text('Finish Sale'));
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Finish Sale (500.00 ETB)'));
    await tester.pumpAndSettle();

    // Verify success SnackBar
    expect(find.textContaining('Sale completed! Total: 500.00 ETB'), findsOneWidget);

    // Verify cart total is reset to 0
    expect(find.text('0.00 ETB'), findsOneWidget);

    // 7. Verify ledger & stock in the database
    final remainingStock = await repo.stockOf(product.id);
    expect(remainingStock, 8000); // 10000 - 2000 = 8000 (8.0 kg)
  });

  testWidgets('Sale screen: products listed by alphabet first, then by popularity via dropdown', (WidgetTester tester) async {
    // 1. Create 3 products: Banana, Apple, Carrot with initial stock
    final pBanana = await repo.createProduct(name: 'Banana (ሙዝ)', sellPriceCents: 5000, openingStockMilli: 100000);
    await repo.createProduct(name: 'Apple (አፕል)', sellPriceCents: 10000, openingStockMilli: 100000);
    final pCarrot = await repo.createProduct(name: 'Carrot (ካሮት)', sellPriceCents: 3000, openingStockMilli: 100000);

    // Record sales: Banana 5 sales, Carrot 1 sale, Apple 0 sales
    for (int i = 0; i < 5; i++) {
      await repo.recordSale(items: [SaleLineItem(product: pBanana, qtyMilli: 1000, unitPriceCents: 5000)]);
    }
    await repo.recordSale(items: [SaleLineItem(product: pCarrot, qtyMilli: 1000, unitPriceCents: 3000)]);

    // 2. Open SaleScreen
    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    // 3. By default (Alphabet sort): Apple -> Banana -> Carrot
    final tilesAlphabet = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
    final namesAlphabet = tilesAlphabet
        .map((t) => ((t.title as Row).children.whereType<Expanded>().first.child as Text).data!)
        .toList();
    expect(namesAlphabet, ['Apple (አፕል)', 'Banana (ሙዝ)', 'Carrot (ካሮት)']);

    // 4. Switch to Popularity sort via Dropdown
    expect(find.byType(DropdownButton<ProductSortMode>), findsOneWidget);
    await tester.tap(find.byType(DropdownButton<ProductSortMode>));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Popularity').last);
    await tester.pumpAndSettle();

    // 5. In Popularity sort: Banana (5 sold) -> Carrot (1 sold) -> Apple (0 sold)
    final tilesPop = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
    final namesPop = tilesPop
        .map((t) => ((t.title as Row).children.whereType<Expanded>().first.child as Text).data!)
        .toList();
    expect(namesPop, ['Banana (ሙዝ)', 'Carrot (ካሮት)', 'Apple (አፕል)']);

    // Verify popularity badges show sales count
    expect(find.text('5 sold'), findsOneWidget);
    expect(find.text('1 sold'), findsOneWidget);
  });

  testWidgets('Sale flow: blocks sale when stock is insufficient and negative stock disabled', (WidgetTester tester) async {
    await repo.setAllowNegativeStock(false);

    // Product with only 1.0 unit available
    final product = await repo.createProduct(
      name: 'Cooking Oil (ዘይት)',
      sellPriceCents: 90000,
      openingStockMilli: 1000, // 1.0 L
      unit: 'L',
    );

    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    // Select product from on-screen list
    expect(find.widgetWithText(ListTile, 'Cooking Oil (ዘይት)'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'Cooking Oil (ዘይት)'));
    await tester.pumpAndSettle();

    // Select +5 units
    await tester.tap(find.text('+5'));
    await tester.pumpAndSettle();

    // Add to cart
    await tester.tap(find.textContaining('Add to Cart'));
    await tester.pumpAndSettle();

    // Try to finish sale
    await tester.tap(find.text('Finish Sale'));
    await tester.pumpAndSettle();

    // Dialog must appear alerting insufficient stock
    expect(find.text('⚠️ Insufficient Stock'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('Cooking Oil (ዘይት)'),
      ),
      findsOneWidget,
    );

    // Dismiss dialog
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    // Stock must remain intact
    final stock = await repo.stockOf(product.id);
    expect(stock, 1000);
  });

  testWidgets('Sale flow: Clear button empties cart', (WidgetTester tester) async {
    await repo.createProduct(
      name: 'Salt (ጨው)',
      sellPriceCents: 2000,
      openingStockMilli: 10000,
    );

    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    // Select product from on-screen list
    expect(find.widgetWithText(ListTile, 'Salt (ጨው)'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'Salt (ጨው)'));
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Add to Cart'));
    await tester.pumpAndSettle();

    expect(find.text('20.00 ETB'), findsOneWidget);

    // Tap Clear in AppBar
    expect(find.text('Clear'), findsOneWidget);
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();

    // Cart is empty again
    expect(find.text('0.00 ETB'), findsOneWidget);
    expect(find.text('Clear'), findsNothing);
  });

  testWidgets('Finish Sale sheet displays products with price x qty, subtotal before VAT, VAT, and total', (WidgetTester tester) async {
    // VAT item: 100.00 ETB before VAT + 15.00 ETB VAT = 115.00 ETB
    await repo.createProduct(
      name: 'Coffee',
      variant: '500g',
      sellPriceCents: 11500,
      hasVat: true,
      vatMode: 'before_vat',
      vatCents: 1500,
      openingStockMilli: 10000,
      unit: 'pcs',
    );
    // Non-VAT item: 50.00 ETB
    await repo.createProduct(
      name: 'Water',
      sellPriceCents: 5000,
      hasVat: false,
      openingStockMilli: 10000,
      unit: 'pcs',
    );

    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    // Add 2x Coffee (500g)
    await tester.tap(find.widgetWithText(ListTile, 'Coffee (500g)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('+2'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Add to Cart'));
    await tester.pumpAndSettle();

    // Add 1x Water
    await tester.tap(find.widgetWithText(ListTile, 'Water'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Add to Cart'));
    await tester.pumpAndSettle();

    // Tap Finish Sale
    await tester.tap(find.text('Finish Sale'));
    await tester.pumpAndSettle();

    final summary = find.byKey(const Key('finish_sale_order_summary'));
    expect(summary, findsOneWidget);

    // Products with price x qty and line totals
    expect(find.descendant(of: summary, matching: find.text('Coffee (500g)')), findsOneWidget);
    expect(find.descendant(of: summary, matching: find.text('115.00 ETB × 2 pcs')), findsOneWidget);
    expect(find.descendant(of: summary, matching: find.text('230.00 ETB')), findsOneWidget);

    expect(find.descendant(of: summary, matching: find.text('Water')), findsOneWidget);
    expect(find.descendant(of: summary, matching: find.text('50.00 ETB × 1 pcs')), findsOneWidget);
    expect(find.descendant(of: summary, matching: find.text('50.00 ETB')), findsOneWidget);

    // Subtotal before VAT: 200.00 + 50.00 = 250.00 ETB
    expect(find.descendant(of: summary, matching: find.text('Subtotal (before VAT)')), findsOneWidget);
    expect(find.descendant(of: summary, matching: find.text('250.00 ETB')), findsOneWidget);

    // VAT (15%): 30.00 ETB
    expect(find.descendant(of: summary, matching: find.text('VAT (15%)')), findsOneWidget);
    expect(find.descendant(of: summary, matching: find.text('30.00 ETB')), findsOneWidget);

    // Total: 280.00 ETB
    expect(find.descendant(of: summary, matching: find.text('Total')), findsOneWidget);
    expect(find.descendant(of: summary, matching: find.text('280.00 ETB')), findsOneWidget);
  });

  testWidgets('SaleScreen barcode camera button opens quantity sheet for matched SKU and handles unknown barcode', (WidgetTester tester) async {
    await repo.createProduct(
      name: 'Tea Pack',
      sku: '8901234567890',
      sellPriceCents: 12000,
      openingStockMilli: 10000,
      unit: 'pcs',
    );

    final scanQueue = <String?>['8901234567890', 'UNKNOWN-999'];
    var scanIdx = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: SaleScreen(
          repository: repo,
          barcodeScanner: (_) async => scanIdx < scanQueue.length ? scanQueue[scanIdx++] : null,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scanBtn = find.byKey(const Key('sale_barcode_scan_btn'));
    expect(scanBtn, findsOneWidget);

    // 1st scan: opens quantity & price bottom sheet (just like pressing +)
    await tester.tap(scanBtn);
    await tester.pumpAndSettle();
    expect(find.text('+2'), findsOneWidget);
    await tester.tap(find.text('+2'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Add to Cart'));
    await tester.pumpAndSettle();

    expect(find.textContaining('🛒 2 pcs'), findsOneWidget);
    expect(find.text('240.00 ETB'), findsOneWidget);

    // 2nd scan: unknown barcode displays feedback SnackBar
    await tester.tap(scanBtn);
    await tester.pumpAndSettle();
    expect(find.text('No product found for barcode "UNKNOWN-999"'), findsOneWidget);
  });

  testWidgets('SaleScreen defaults to list view, switches to grid view with image/placeholder, and remembers choice', (WidgetTester tester) async {
    final pWithImage = await repo.createProduct(
      name: 'Espresso Beans',
      sellPriceCents: 45000,
      openingStockMilli: 5000,
      unit: 'kg',
    );
    final pWithoutImage = await repo.createProduct(
      name: 'Sugar',
      sellPriceCents: 12000,
      openingStockMilli: 20000,
      unit: 'kg',
    );

    // Save a valid 1x1 PNG synchronously at the product image path (avoids async file I/O in FakeAsync)
    const validPngBytes = <int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
      0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
      0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
      0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
      0x42, 0x60, 0x82,
    ];
    final imgDir = Directory('${tempImgDir.path}/product_images')..createSync(recursive: true);
    File('${imgDir.path}/${pWithImage.id}.jpg').writeAsBytesSync(validPngBytes);

    // 1. Default view is List View
    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sale_products_list')), findsOneWidget);
    expect(find.byKey(const Key('sale_products_grid')), findsNothing);
    expect(await repo.getSaleViewMode(), 'list');

    // 2. Switch to Grid View
    await tester.tap(find.byKey(const Key('sale_view_grid_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sale_products_grid')), findsOneWidget);
    expect(find.byKey(const Key('sale_products_list')), findsNothing);
    expect(await repo.getSaleViewMode(), 'grid');

    // Product with image renders Image.file; product without image renders placeholder
    expect(find.byKey(Key('sale_grid_image_${pWithImage.id}')), findsOneWidget);
    expect(find.byKey(Key('sale_grid_placeholder_${pWithImage.id}')), findsNothing);
    expect(find.byKey(Key('sale_grid_placeholder_${pWithoutImage.id}')), findsOneWidget);
    expect(find.byKey(Key('sale_grid_image_${pWithoutImage.id}')), findsNothing);

    // Tapping a grid card opens quantity sheet and adds to cart
    await tester.tap(find.byKey(Key('sale_grid_card_${pWithImage.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Add to Cart'));
    await tester.pumpAndSettle();
    expect(find.text('450.00 ETB'), findsWidgets);
    expect(find.textContaining('🛒 1'), findsOneWidget);

    // 3. Re-mount a fresh SaleScreen -> remembers Grid View
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sale_products_grid')), findsOneWidget);
    expect(find.byKey(const Key('sale_products_list')), findsNothing);

    // 4. Switch back to List View and re-mount -> remembers List View
    await tester.tap(find.byKey(const Key('sale_view_list_btn')));
    await tester.pumpAndSettle();
    expect(await repo.getSaleViewMode(), 'list');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sale_products_list')), findsOneWidget);
    expect(find.byKey(const Key('sale_products_grid')), findsNothing);
  });

  testWidgets('Cart sheet allows incrementing, decrementing, and entering custom quantity without removing', (WidgetTester tester) async {
    await repo.createProduct(
      name: 'Flour',
      sellPriceCents: 10000, // 100.00 ETB
      openingStockMilli: 50000,
      unit: 'kg',
    );

    await tester.pumpWidget(buildTestWidget());
    await tester.pumpAndSettle();

    // Add 2 kg to cart
    await tester.tap(find.widgetWithText(ListTile, 'Flour'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('+2'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Add to Cart'));
    await tester.pumpAndSettle();

    // Open cart sheet
    await tester.tap(find.textContaining('View Cart'));
    await tester.pumpAndSettle();
    expect(find.text('2 kg × 100.00 ETB'), findsOneWidget);
    expect(find.text('200.00 ETB'), findsWidgets);

    // Increment by 1 -> 3 kg (300.00 ETB)
    await tester.tap(find.byKey(const Key('cart_inc_0')));
    await tester.pumpAndSettle();
    expect(find.text('3 kg × 100.00 ETB'), findsOneWidget);
    expect(find.text('300.00 ETB'), findsWidgets);

    // Decrement by 1 -> 2 kg (200.00 ETB)
    await tester.tap(find.byKey(const Key('cart_dec_0')));
    await tester.pumpAndSettle();
    expect(find.text('2 kg × 100.00 ETB'), findsOneWidget);
    expect(find.text('200.00 ETB'), findsWidgets);

    // Tap quantity pill to set custom decimal quantity 4.5 kg -> 450.00 ETB
    await tester.tap(find.byKey(const Key('cart_qty_0')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('cart_edit_qty_field')), '4.5');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cart_edit_save_btn')));
    await tester.pumpAndSettle();

    expect(find.text('4.5 kg × 100.00 ETB'), findsOneWidget);
    expect(find.text('450.00 ETB'), findsWidgets);

    // Close cart and verify underlying SaleScreen total & badge updated
    await tester.tap(find.byTooltip('Close Cart'));
    await tester.pumpAndSettle();
    expect(find.text('450.00 ETB'), findsOneWidget);
    expect(find.textContaining('🛒 4.5 kg'), findsOneWidget);

    // Re-open cart, set qty to 1, then decrement to 0 -> removes item & closes cart
    await tester.tap(find.textContaining('View Cart'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cart_qty_0')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('cart_edit_qty_field')), '1');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cart_edit_save_btn')));
    await tester.pumpAndSettle();
    expect(find.text('1 kg × 100.00 ETB'), findsOneWidget);

    await tester.tap(find.byKey(const Key('cart_dec_0')));
    await tester.pumpAndSettle();
    expect(find.text('0.00 ETB'), findsOneWidget);
  });
}
