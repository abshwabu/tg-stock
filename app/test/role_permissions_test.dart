import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/database/app_database.dart';
import 'package:app/repositories/ledger_repository.dart';
import 'package:app/services/api_client.dart';
import 'package:app/services/auth_storage.dart';
import 'package:app/services/sync_engine.dart';
import 'package:app/services/user_access_service.dart';
import 'package:app/ui/screens/history_screen.dart';
import 'package:app/ui/screens/home_screen.dart';
import 'package:app/ui/screens/reports_screen.dart';
import 'package:app/ui/screens/settings_screen.dart';
import 'package:app/ui/theme.dart';

void main() {
  group('UserPermissions', () {
    test('salesperson preset restricts access to sales, history, and own reports', () {
      const perms = UserPermissions(
        userId: 'user-cashier',
        userName: 'Abebe',
        role: 'salesperson',
        permissions: {
          'products.view',
          'sale.create',
          'reports.own_sales',
          'undo.own',
        },
        isRestricted: true,
      );

      expect(perms.isOwner, isFalse);
      expect(perms.canSell, isTrue);
      expect(perms.canViewHistory, isTrue);
      expect(perms.canViewReports, isTrue);
      expect(perms.ownSalesOnly, isTrue);
      expect(perms.canViewAllReports, isFalse);
      expect(perms.canAccessProductsScreen, isFalse);
      expect(perms.canStockIn, isFalse);
      expect(perms.canAdjustStock, isFalse);
      expect(perms.canTransfer, isFalse);
      expect(perms.canViewDube, isFalse);
      expect(perms.canManageCashFlow, isFalse);
      expect(perms.canViewProfit, isFalse);
      expect(perms.canViewCost, isFalse);
    });

    test('warehouse_keeper preset allows stock in, products view, transfers, history only', () {
      const perms = UserPermissions(
        userId: 'user-wh',
        role: 'warehouse_keeper',
        permissions: {
          'products.view',
          'stock.in',
          'transfer.create',
          'transfer.receive',
          'undo.own',
        },
        isRestricted: true,
      );

      expect(perms.canStockIn, isTrue);
      expect(perms.canAccessProductsScreen, isTrue);
      expect(perms.canTransfer, isTrue);
      expect(perms.canViewHistory, isTrue);
      expect(perms.canCreateProducts, isFalse);
      expect(perms.canSell, isFalse);
      expect(perms.canViewReports, isFalse);
      expect(perms.canManageCashFlow, isFalse);
    });
  });

  group('Role & Permission UI Enforcement', () {
    late AppDatabase db;
    late LedgerRepository repo;
    late InMemoryAuthStorage authStorage;
    late SyncEngine syncEngine;
    late UserAccessService accessService;

    setUp(() async {
      db = AppDatabase.inMemory();
      repo = LedgerRepository(db);
      await repo.setLanguage('en');
      authStorage = InMemoryAuthStorage();
      await authStorage.setOnlineEnabled(true);
      await authStorage.saveDeviceToken('staff-token');
      accessService = UserAccessService(db: db);
      syncEngine = SyncEngine(
        db: db,
        api: ApiClient(),
        storage: authStorage,
        userAccessService: accessService,
      );
      await Future.delayed(const Duration(milliseconds: 50));
    });

    tearDown(() async {
      syncEngine.stopPeriodicSync();
      accessService.dispose();
      await db.close();
    });

    testWidgets('HomeScreen for salesperson shows ONLY sales, history, reports, and settings', (tester) async {
      await accessService.savePermissions(
        userId: 'user-cashier',
        userName: 'Cashier One',
        role: 'salesperson',
        permissions: {'products.view', 'sale.create', 'reports.own_sales', 'undo.own'},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: HomeScreen(
            db: db,
            repository: repo,
            apiClient: ApiClient(),
            authStorage: authStorage,
            syncEngine: syncEngine,
            userAccessService: accessService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Visible for cashier/salesperson
      expect(find.byKey(const Key('home_role_banner')), findsOneWidget);
      expect(find.textContaining('Cashier One'), findsOneWidget);
      expect(find.text('My Sales Today'), findsOneWidget);
      expect(find.text('🛒 New Sale'), findsOneWidget);
      expect(find.text('⚡ Instant Sale'), findsOneWidget);
      expect(find.text('📜 History & Undo'), findsOneWidget);
      expect(find.byTooltip('Reports'), findsOneWidget);
      expect(find.byTooltip('Settings'), findsOneWidget);

      // Hidden for cashier/salesperson
      expect(find.text('➕ Stock In'), findsNothing);
      expect(find.text('📦 Products'), findsNothing);
      expect(find.text('🔧 Adjust'), findsNothing);
      expect(find.text('🚚 Stock Transfer'), findsNothing);
      expect(find.text('💸 Income & Expense'), findsNothing);
      expect(find.text('Low Stock'), findsNothing);
      expect(find.text('Outstanding Dube'), findsNothing);
      expect(find.text('Cash in Drawer'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('HomeScreen for warehouse_keeper hides sales and reports', (tester) async {
      await accessService.savePermissions(
        userId: 'user-wh',
        userName: 'Keeper',
        role: 'warehouse_keeper',
        permissions: {'products.view', 'stock.in', 'transfer.create', 'transfer.receive', 'undo.own'},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: HomeScreen(
            db: db,
            repository: repo,
            apiClient: ApiClient(),
            authStorage: authStorage,
            syncEngine: syncEngine,
            userAccessService: accessService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('➕ Stock In'), findsOneWidget);
      expect(find.text('📦 Products'), findsOneWidget);
      expect(find.text('📜 History & Undo'), findsOneWidget);
      expect(find.text('Low Stock'), findsOneWidget);

      expect(find.text('🛒 New Sale'), findsNothing);
      expect(find.text('⚡ Instant Sale'), findsNothing);
      expect(find.byTooltip('Reports'), findsNothing);
      expect(find.text('💸 Income & Expense'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('SettingsScreen for salesperson only shows limited personal/device settings', (tester) async {
      await accessService.savePermissions(
        userId: 'user-cashier',
        userName: 'Cashier One',
        role: 'salesperson',
        permissions: {'products.view', 'sale.create', 'reports.own_sales', 'undo.own'},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: SettingsScreen(
            apiClient: ApiClient(),
            authStorage: authStorage,
            syncEngine: syncEngine,
            repository: repo,
            db: db,
            userAccessService: accessService,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();

      // Allowed limited sections
      expect(find.byKey(const Key('staff_account_card')), findsOneWidget);
      expect(find.text('Language & Display'), findsOneWidget);

      // Scroll down to verify Security and About are visible, while owner-only sections are hidden
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(find.text('Security'), findsOneWidget);
      expect(find.text('About'), findsOneWidget);

      // Owner-only sections MUST NOT exist
      expect(find.text('1. Shop Info'), findsNothing);
      expect(find.text('3. Payments & Dube'), findsNothing);
      expect(find.text('4. Alerts'), findsNothing);
      expect(find.text('5. Backup & Data'), findsNothing);
      expect(find.text('6. Online & Team'), findsNothing);
      expect(find.text('Delete Online Shop on Server'), findsNothing);
      expect(find.text('App License & Activation'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('ReportsScreen & HistoryScreen for salesperson show ONLY own sales and hide profit/stock valuation', (tester) async {
      await accessService.savePermissions(
        userId: 'user-cashier',
        userName: 'Cashier One',
        role: 'salesperson',
        permissions: {'products.view', 'sale.create', 'reports.own_sales', 'undo.own'},
      );

      final prod = await repo.createProduct(
        name: 'Coffee',
        sellPriceCents: 30000,
        costPriceCents: 15000,
        openingStockMilli: 20000,
      );

      // Sale #1 recorded by Cashier One (300.00 ETB)
      final cashierSale = await repo.recordSaleWithPayment(
        items: [SaleLineItem(product: prod, qtyMilli: 1000, unitPriceCents: 30000)],
        paymentMethod: 'cash',
        paidAmountCents: 30000,
      );

      // Sale #2 recorded by another user (owner: 1,000.00 ETB)
      final ownerSale = await repo.recordSaleWithPayment(
        items: [SaleLineItem(product: prod, qtyMilli: 2000, unitPriceCents: 50000)],
        paymentMethod: 'cash',
        paidAmountCents: 100000,
      );
      await db.setRecordOwner('sale', ownerSale.id, 'user-owner');
      final ownerMovs = await (db.select(db.movements)
            ..where((m) => m.saleId.equals(ownerSale.id)))
          .get();
      for (final m in ownerMovs) {
        await db.setRecordOwner('movement', m.id, 'user-owner');
      }
      final ownerPays = await (db.select(db.payments)
            ..where((p) => p.saleId.equals(ownerSale.id)))
          .get();
      for (final p in ownerPays) {
        await db.setRecordOwner('payment', p.id, 'user-owner');
      }
      expect(cashierSale.id, isNot(ownerSale.id));

      // 1. Check ReportsScreen: ONLY 300.00 ETB (cashier's sale), NO See Profit, NO Estimated Profit
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: ReportsScreen(
            repository: repo,
            userAccessService: accessService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('My Sales Report'), findsOneWidget);
      expect(find.text('300.00 ETB'), findsWidgets);
      expect(find.text('1,000.00 ETB'), findsNothing);
      expect(find.text('1,300.00 ETB'), findsNothing);
      expect(find.text('See Profit'), findsNothing);
      expect(find.text('Estimated Profit'), findsNothing);

      // 2. Check HistoryScreen: ONLY cashier's 300.00 ETB sale, NO Clear History, NO Verify SMS
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: HistoryScreen(
            repository: repo,
            userAccessService: accessService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('300.00 ETB'), findsOneWidget);
      expect(find.text('1,000.00 ETB'), findsNothing);
      expect(find.byTooltip('Clear History'), findsNothing);
      expect(find.byTooltip('Verify Payments via SMS'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
