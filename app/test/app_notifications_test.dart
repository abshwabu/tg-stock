import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

import 'package:app/database/app_database.dart';
import 'package:app/repositories/ledger_repository.dart';
import 'package:app/services/api_client.dart';
import 'package:app/services/app_update_service.dart';
import 'package:app/services/auth_storage.dart';
import 'package:app/services/backup_service.dart';
import 'package:app/services/licensing/license_models.dart';
import 'package:app/services/notification_service.dart';
import 'package:app/services/sync_engine.dart';
import 'package:app/ui/screens/home_screen.dart';

class _DispatchedNotif {
  final int id;
  final String title;
  final String body;
  final String channelId;
  final bool isUrgent;

  _DispatchedNotif({
    required this.id,
    required this.title,
    required this.body,
    required this.channelId,
    required this.isUrgent,
  });
}

class _MemoryAuthStorage implements AuthStorage {
  final Map<String, String> _map = {};

  @override
  Future<void> clearAll() async => _map.clear();

  @override
  Future<void> clearDeviceToken() async => _map.remove('token');

  @override
  Future<String> getDeviceName() async => _map['device_name'] ?? 'Test POS';

  @override
  Future<String?> getDeviceToken() async => _map['token'];

  @override
  Future<String> getServerUrl() async => _map['url'] ?? 'https://stock.yenesuq.com';

  @override
  Future<String?> getShopName() async => _map['shop'];

  @override
  Future<bool> isOnlineEnabled() async => _map['online'] == 'true';

  @override
  Future<void> saveDeviceToken(String token) async => _map['token'] = token;

  @override
  Future<void> setDeviceName(String name) async => _map['device_name'] = name;

  @override
  Future<void> setOnlineEnabled(bool enabled) async => _map['online'] = enabled ? 'true' : 'false';

  @override
  Future<void> setServerUrl(String url) async => _map['url'] = url;

  @override
  Future<void> setShopName(String? name) async {
    if (name == null) {
      _map.remove('shop');
    } else {
      _map['shop'] = name;
    }
  }
}

void main() {
  late AppDatabase db;
  late LedgerRepository repo;
  late List<_DispatchedNotif> sent;
  late NotificationService service;

  setUp(() async {
    db = AppDatabase.inMemory();
    repo = LedgerRepository(db);
    await repo.setLanguage('en');
    sent = [];
    service = NotificationService(
      repository: repo,
      dispatcherOverride: ({
        required int id,
        required String title,
        required String body,
        required String channelId,
        required String channelName,
        String? channelDescription,
        bool isUrgent = false,
      }) async {
        sent.add(_DispatchedNotif(
          id: id,
          title: title,
          body: body,
          channelId: channelId,
          isUrgent: isUrgent,
        ));
      },
    );
  });

  tearDown(() async {
    NotificationService.instance = null;
    await db.close();
  });

  test('notifyLowStock falls back to default threshold and flags out-of-stock as urgent', () async {
    await repo.setDefaultLowStockThresholdMilli(5000); // 5 pcs default
    final prod = await repo.createProduct(
      name: 'Sugar',
      sellPriceCents: 10000,
      openingStockMilli: 6000,
      unit: 'kg',
      lowStockAtMilli: null, // uses shop default (5 kg)
    );

    // Above threshold -> no notification
    await service.notifyLowStock(product: prod, currentStockMilli: 6000);
    expect(sent, isEmpty);

    // At/below default threshold -> Low Stock notification
    await service.notifyLowStock(product: prod, currentStockMilli: 4000);
    expect(sent.length, 1);
    expect(sent.first.channelId, NotificationService.lowStockChannelId);
    expect(sent.first.title, contains('Low Stock Alert: Sugar'));
    expect(sent.first.isUrgent, isFalse);

    // Out of stock -> Urgent Out of Stock notification
    await service.notifyLowStock(product: prod, currentStockMilli: 0);
    expect(sent.length, 2);
    expect(sent.last.title, contains('Out of Stock: Sugar'));
    expect(sent.last.isUrgent, isTrue);

    // Disabled toggle suppresses notifications
    await repo.setLowStockNotificationsEnabled(false);
    await service.notifyLowStock(product: prod, currentStockMilli: 0);
    expect(sent.length, 2);
  });

  test('checkAndNotifyLowStockSummary deduplicates per day and re-notifies when count worsens', () async {
    await repo.setDefaultLowStockThresholdMilli(5000);
    await repo.createProduct(
      name: 'Tea',
      sellPriceCents: 5000,
      openingStockMilli: 2000,
      unit: 'pcs',
    );

    await service.checkAndNotifyLowStockSummary();
    expect(sent.length, 1);
    expect(sent.first.title, contains('1 Low Stock Items'));
    expect(sent.first.body, contains('Tea'));

    // Same day, same counts -> deduplicated
    await service.checkAndNotifyLowStockSummary();
    expect(sent.length, 1);

    // Second product is out of stock -> count changed, fires immediately with urgent flag
    await repo.createProduct(
      name: 'Milk',
      sellPriceCents: 8000,
      openingStockMilli: 0,
      unit: 'pcs',
    );
    await service.checkAndNotifyLowStockSummary();
    expect(sent.length, 2);
    expect(sent.last.title, contains('2 Low Stock Items (1 Out of Stock)'));
    expect(sent.last.isUrgent, isTrue);
  });

  test('checkAndNotifyLicense notifies expiring, grace, expired, and clock suspect without spam', () async {
    const expiringRes = LicenseVerificationResult(
      state: LicenseState.expiring,
      isValid: true,
      isClockSuspect: false,
      effectiveToday: 100,
      daysLeft: 3,
    );
    await service.checkAndNotifyLicense(expiringRes);
    expect(sent.length, 1);
    expect(sent.first.id, NotificationService.notifIdLicense3Days);
    expect(sent.first.title, contains('License Expiring Soon'));
    expect(sent.first.body, contains('3 days'));

    // Same state same day -> deduplicated
    await service.checkAndNotifyLicense(expiringRes);
    expect(sent.length, 1);

    // Worsens to grace -> fires urgently
    const graceRes = LicenseVerificationResult(
      state: LicenseState.grace,
      isValid: false,
      isClockSuspect: false,
      effectiveToday: 105,
      daysLeft: 2,
    );
    await service.checkAndNotifyLicense(graceRes);
    expect(sent.length, 2);
    expect(sent.last.title, contains('License Grace Period'));
    expect(sent.last.isUrgent, isTrue);

    // Worsens to expired -> fires urgently
    const expiredRes = LicenseVerificationResult(
      state: LicenseState.expired,
      isValid: false,
      isClockSuspect: false,
      effectiveToday: 110,
      daysLeft: 0,
    );
    await service.checkAndNotifyLicense(expiredRes);
    expect(sent.length, 3);
    expect(sent.last.title, contains('License Expired'));
    expect(sent.last.isUrgent, isTrue);

    // Clock suspect warning
    const clockRes = LicenseVerificationResult(
      state: LicenseState.active,
      isValid: true,
      isClockSuspect: true,
      effectiveToday: 100,
    );
    await service.checkAndNotifyLicense(clockRes);
    expect(sent.length, 4);
    expect(sent.last.id, NotificationService.notifIdLicenseClock);
    expect(sent.last.title, contains('Device Clock Warning'));
  });

  test('important alerts: dube due, backup overdue, app update, payment verified, and test notification', () async {
    // 1. Dube due today
    final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final customer = await repo.upsertCustomer(name: 'Abebe', phone: '0911000001');
    await repo.recordDirectDube(
      customerId: customer.id,
      totalCents: 25000,
      dueDate: todayStr,
    );

    await service.checkAndNotifyDubeDueToday();
    expect(sent.any((n) => n.channelId == NotificationService.dubeReminderChannelId), isTrue);

    // 2. Backup overdue (no backup yet, reminder days = 7)
    final backupSvc = BackupService(db: db, repository: repo);
    await service.checkAndNotifyBackupOverdue(backupSvc);
    expect(sent.any((n) => n.id == NotificationService.notifIdBackupOverdue), isTrue);

    // 3. App update available
    const updateInfo = AppUpdateInfo(
      latest: '1.2.0',
      latestCode: 2050,
      minSupported: '1.1.0',
      minSupportedCode: 2020,
      downloadUrl: 'https://example.com/app.apk',
      notesEn: 'Bug fixes',
      notesAm: 'ማሻሻያ',
      isUpdateAvailable: true,
      isSyncBlocked: true,
    );
    await service.checkAndNotifyAppUpdate(updateInfo);
    final updNotif = sent.firstWhere((n) => n.id == NotificationService.notifIdAppUpdate);
    expect(updNotif.isUrgent, isTrue);
    expect(updNotif.title, contains('1.2.0'));

    // 4. Payment verified offline
    await service.notifyPaymentVerified(newlyVerified: 2);
    final payNotif = sent.firstWhere((n) => n.id == NotificationService.notifIdPaymentVerified);
    expect(payNotif.body, contains('2 bank/wallet payments'));

    // 5. Test notification
    final ok = await service.sendTestNotification();
    expect(ok, isTrue);
    expect(sent.any((n) => n.id == NotificationService.notifIdTest), isTrue);
  });

  testWidgets('HomeScreen bell button shows active alerts count and opens notifications sheet', (tester) async {
    await repo.setDefaultLowStockThresholdMilli(5000);
    await repo.createProduct(
      name: 'Coffee',
      sellPriceCents: 30000,
      openingStockMilli: 1000,
      unit: 'kg',
    );

    final auth = _MemoryAuthStorage();
    final api = ApiClient();
    final sync = SyncEngine(db: db, api: api, storage: auth);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        home: HomeScreen(
          db: db,
          repository: repo,
          apiClient: api,
          authStorage: auth,
          syncEngine: sync,
          notificationService: service,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bellBtn = find.byKey(const Key('home_notifications_btn'));
    expect(bellBtn, findsOneWidget);

    await tester.tap(bellBtn);
    await tester.pumpAndSettle();

    expect(find.textContaining('Notifications ('), findsOneWidget);
    expect(find.textContaining('Low Stock'), findsWidgets);
    expect(find.text('Backup Overdue'), findsOneWidget);

    // Mark Low Stock as read -> disappears while Backup Overdue remains
    await tester.tap(find.byKey(const Key('alert_read_low_stock')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('alert_read_low_stock')), findsNothing);
    expect(find.text('Backup Overdue'), findsOneWidget);

    // Tap Clear all -> clears remaining alerts and shows All caught up
    await tester.tap(find.byKey(const Key('alerts_clear_all_btn')));
    await tester.pumpAndSettle();
    expect(find.text('Backup Overdue'), findsNothing);
    expect(find.text('All caught up! No active alerts.'), findsOneWidget);

    // Unmount HomeScreen cleanly so Drift StreamBuilders flush their zero-duration close timers
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  test('markAlertRead hides recurring alerts for today and repeats them next day; optional updates stay dismissed per version', () async {
    var fakeNow = DateTime(2026, 12, 28, 10, 0);
    final dailySent = <_DispatchedNotif>[];
    final clockService = NotificationService(
      repository: repo,
      nowProvider: () => fakeNow,
      dispatcherOverride: ({
        required int id,
        required String title,
        required String body,
        required String channelId,
        required String channelName,
        String? channelDescription,
        bool isUrgent = false,
      }) async {
        dailySent.add(_DispatchedNotif(
          id: id,
          title: title,
          body: body,
          channelId: channelId,
          isUrgent: isUrgent,
        ));
      },
    );

    await repo.setDefaultLowStockThresholdMilli(5000);
    await repo.createProduct(
      name: 'Rice',
      sellPriceCents: 15000,
      openingStockMilli: 1000,
      unit: 'kg',
    );
    const optionalUpdate = AppUpdateInfo(
      latest: '1.2.0',
      latestCode: 2050,
      minSupported: '1.0.0',
      minSupportedCode: 1,
      downloadUrl: 'https://example.com/app.apk',
      notesEn: 'Minor improvements',
      notesAm: 'ማሻሻያ',
      isUpdateAvailable: true,
      isSyncBlocked: false,
    );

    // Day 1: both alerts visible and OS notification fires
    await clockService.checkAndNotifyLowStockSummary();
    expect(dailySent.length, 1);

    final day1Alerts = await clockService.collectActiveAlerts(updateInfo: optionalUpdate);
    expect(day1Alerts.any((a) => a.id == 'low_stock' && a.repeatDaily), isTrue);
    expect(day1Alerts.any((a) => a.id == 'app_update' && !a.repeatDaily), isTrue);

    // Clear all alerts on Day 1
    await clockService.clearAllAlerts(day1Alerts);

    // Still Day 1: both stay hidden
    final day1AfterClear = await clockService.collectActiveAlerts(updateInfo: optionalUpdate);
    expect(day1AfterClear, isEmpty);

    // Advance to Day 2: recurring low_stock reappears & re-notifies daily; optional 1.2.0 update stays cleared
    fakeNow = DateTime(2026, 12, 29, 9, 0);

    final day2Alerts = await clockService.collectActiveAlerts(updateInfo: optionalUpdate);
    expect(day2Alerts.any((a) => a.id == 'low_stock'), isTrue);
    expect(day2Alerts.any((a) => a.id == 'app_update'), isFalse);

    await clockService.checkAndNotifyLowStockSummary();
    expect(dailySent.length, 2);

    // Optional update reappears only if a newer version (1.3.0) is released
    const newerUpdate = AppUpdateInfo(
      latest: '1.3.0',
      latestCode: 2060,
      minSupported: '1.0.0',
      minSupportedCode: 1,
      downloadUrl: 'https://example.com/app.apk',
      notesEn: 'New version',
      notesAm: 'አዲስ ስሪት',
      isUpdateAvailable: true,
      isSyncBlocked: false,
    );
    final day2WithNewerUpdate = await clockService.collectActiveAlerts(updateInfo: newerUpdate);
    expect(day2WithNewerUpdate.any((a) => a.id == 'app_update'), isTrue);
  });
}
