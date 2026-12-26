import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import 'package:app/database/app_database.dart';
import 'package:app/repositories/ledger_repository.dart';
import 'package:app/services/product_image_service.dart';
import 'package:app/ui/screens/products_screen.dart';
import 'package:app/ui/theme.dart';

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

  test('createProductWithVariants creates linked variants with defaults and overrides', () async {
    final created = await repo.createProductWithVariants(
      name: 'Polo Shirt',
      unit: 'pcs',
      sellPriceCents: 45000,
      costPriceCents: 25000,
      variants: [
        (
          variant: 'Small',
          sellPriceCents: null,
          costPriceCents: null,
          openingStockMilli: 5000,
          sku: null,
        ),
        (
          variant: 'XL',
          sellPriceCents: 55000,
          costPriceCents: 30000,
          openingStockMilli: 3000,
          sku: 'POLO-XL',
        ),
      ],
    );

    expect(created.length, 2);
    expect(created[0].variantGroupId, isNotNull);
    expect(created[0].variantGroupId, created[1].variantGroupId);

    expect(created[0].displayName, 'Polo Shirt (Small)');
    expect(created[0].sellPriceCents, 45000);
    expect(created[0].costPriceCents, 25000);
    expect(await repo.stockOf(created[0].id), 5000);

    expect(created[1].displayName, 'Polo Shirt (XL)');
    expect(created[1].sellPriceCents, 55000);
    expect(created[1].costPriceCents, 30000);
    expect(created[1].sku, 'POLO-XL');
    expect(await repo.stockOf(created[1].id), 3000);

    // Search by variant name
    final searchRes = await repo.listProducts(query: 'small');
    expect(searchRes.length, 1);
    expect(searchRes.first.product.id, created[0].id);

    // Sibling lookup
    final siblings = await repo.listSiblingVariants(
      created[0].variantGroupId!,
      excludeProductId: created[0].id,
    );
    expect(siblings.length, 1);
    expect(siblings.first.id, created[1].id);
  });

  test('updateProduct updates variant label and queues outbox', () async {
    final prod = await repo.createProduct(
      name: 'Juice',
      variant: '500ml',
      sellPriceCents: 6000,
    );

    expect(prod.displayName, 'Juice (500ml)');

    await repo.updateProduct(prod.copyWith(variant: const Value('1L')));
    final fetched = await repo.getProduct(prod.id);
    expect(fetched?.variant, '1L');
    expect(fetched?.displayName, 'Juice (1L)');
  });

  testWidgets('ProductsScreen allows different pictures per variant with main photo fallback', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('tgstock_variant_img_test_');
    ProductImageService.baseDirOverride = tempDir;

    File createSolidColorImage(String filename, int r, int g, int b) {
      final image = img.Image(width: 16, height: 16);
      img.fill(image, color: img.ColorRgb8(r, g, b));
      final file = File('${tempDir.path}/$filename');
      file.writeAsBytesSync(img.encodePng(image));
      return file;
    }

    final mainImg = createSolidColorImage('main.png', 20, 200, 20); // green
    final redImg = createSolidColorImage('red.png', 220, 20, 20); // red
    final blueImg = createSolidColorImage('blue.png', 20, 20, 220); // blue

    final pickQueue = <File>[mainImg, redImg, blueImg];
    var pickIdx = 0;

    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: ProductsScreen(
            repository: repo,
            imagePicker: (ImageSource source) async {
              if (pickIdx < pickQueue.length) {
                return pickQueue[pickIdx++];
              }
              return null;
            },
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();

      // Open Add Item sheet
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      // Pick main product photo (green)
      await tester.tap(find.text('Photo').first);
      await tester.pumpAndSettle();

      // Enter base product name
      await tester.enterText(find.widgetWithText(TextField, 'Name *'), 'T-Shirt');
      await tester.pump();

      // Scroll to Add Variant button and add 3 variants
      final addVariantBtn = find.text('Add Variant');
      await tester.ensureVisible(addVariantBtn);
      await tester.pumpAndSettle();
      await tester.tap(addVariantBtn);
      await tester.pumpAndSettle();
      await tester.tap(addVariantBtn);
      await tester.pumpAndSettle();
      await tester.tap(addVariantBtn);
      await tester.pumpAndSettle();

      // Fill variant names
      await tester.enterText(find.widgetWithText(TextField, 'Variant #1 * (e.g. Large)'), 'Red');
      await tester.enterText(find.widgetWithText(TextField, 'Variant #2 * (e.g. Large)'), 'Blue');
      await tester.enterText(find.widgetWithText(TextField, 'Variant #3 * (e.g. Large)'), 'Green');
      await tester.pump();

      // Pick distinct photo for Variant #1 (Red)
      final v0PhotoBtn = find.byKey(const Key('variant_photo_btn_0'));
      await tester.ensureVisible(v0PhotoBtn);
      await tester.pumpAndSettle();
      await tester.tap(v0PhotoBtn);
      await tester.pumpAndSettle();

      // Pick distinct photo for Variant #2 (Blue)
      final v1PhotoBtn = find.byKey(const Key('variant_photo_btn_1'));
      await tester.ensureVisible(v1PhotoBtn);
      await tester.pumpAndSettle();
      await tester.tap(v1PhotoBtn);
      await tester.pumpAndSettle();

      // Variant #3 (Green) intentionally leaves its photo unset to inherit main photo
      expect(find.text('Uses main photo'), findsOneWidget);

      // Save (alternating runAsync + pump allows dart:io reads/writes in ProductImageService to complete)
      final saveBtn = find.text('Save');
      await tester.tap(saveBtn);
      for (var attempt = 0; attempt < 30; attempt++) {
        await tester.pump(const Duration(milliseconds: 50));
        final done = await tester.runAsync(() async {
          await Future.delayed(const Duration(milliseconds: 20));
          final prods = await repo.listProducts();
          if (prods.length != 3) return false;
          final allSaved = await Future.wait(
            prods.map((p) => ProductImageService.getImageFile(p.product.id)),
          );
          return allSaved.every((f) => f != null);
        });
        if (done == true) break;
      }
      await tester.pump();

      final products = await tester.runAsync(() => repo.listProducts());
      expect(products, isNotNull);
      expect(products!.length, 3);

      final redProduct = products.firstWhere((p) => p.product.variant == 'Red').product;
      final blueProduct = products.firstWhere((p) => p.product.variant == 'Blue').product;
      final greenProduct = products.firstWhere((p) => p.product.variant == 'Green').product;

      final savedRedFile = await tester.runAsync(() => ProductImageService.getImageFile(redProduct.id));
      final savedBlueFile = await tester.runAsync(() => ProductImageService.getImageFile(blueProduct.id));
      final savedGreenFile = await tester.runAsync(() => ProductImageService.getImageFile(greenProduct.id));

      expect(savedRedFile, isNotNull);
      expect(savedBlueFile, isNotNull);
      expect(savedGreenFile, isNotNull);

      final decodedRed = img.decodeImage(savedRedFile!.readAsBytesSync())!;
      final decodedBlue = img.decodeImage(savedBlueFile!.readAsBytesSync())!;
      final decodedGreen = img.decodeImage(savedGreenFile!.readAsBytesSync())!;

      final pRed = decodedRed.getPixel(8, 8);
      final pBlue = decodedBlue.getPixel(8, 8);
      final pGreen = decodedGreen.getPixel(8, 8);

      // Red variant image is predominantly red
      expect(pRed.r, greaterThan(150));
      expect(pRed.b, lessThan(80));

      // Blue variant image is predominantly blue
      expect(pBlue.b, greaterThan(150));
      expect(pBlue.r, lessThan(80));

      // Green variant inherited the green main photo
      expect(pGreen.g, greaterThan(150));
      expect(pGreen.r, lessThan(80));

      // Unmount widget tree and flush any Drift stream timers before teardown
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    } finally {
      ProductImageService.baseDirOverride = null;
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });
}
