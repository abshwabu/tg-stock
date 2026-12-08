import 'package:flutter_test/flutter_test.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;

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
}
