import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:intl/intl.dart';

import '../database/app_database.dart';
import '../repositories/ledger_repository.dart';
import '../utils/money_formatter.dart';
import '../utils/quantity_formatter.dart';
import 'app_update_service.dart';
import 'backup_service.dart';
import 'licensing/license_gate.dart';
import 'licensing/license_models.dart';
import 'user_access_service.dart';

enum AppAlertSeverity { critical, warning, info }

enum AppAlertKind {
  license,
  lowStock,
  dube,
  backup,
  appUpdate,
  unverifiedPayments,
}

class AppAlertItem {
  final String id;
  final String signature;
  final bool repeatDaily;
  final AppAlertKind kind;
  final AppAlertSeverity severity;
  final String title;
  final String subtitle;

  const AppAlertItem({
    required this.id,
    required this.signature,
    required this.repeatDaily,
    required this.kind,
    required this.severity,
    required this.title,
    required this.subtitle,
  });
}

typedef LocalNotificationDispatcher = Future<void> Function({
  required int id,
  required String title,
  required String body,
  required String channelId,
  required String channelName,
  String? channelDescription,
  bool isUrgent,
});

class NotificationService {
  /// Global app-level instance initialized in `main.dart`.
  static NotificationService? instance;

  final FlutterLocalNotificationsPlugin _plugin;
  final LedgerRepository repository;
  final LocalNotificationDispatcher? _dispatcherOverride;
  final DateTime Function() _nowProvider;

  bool _initialized = false;

  NotificationService({
    FlutterLocalNotificationsPlugin? plugin,
    required this.repository,
    LocalNotificationDispatcher? dispatcherOverride,
    DateTime Function()? nowProvider,
  })  : _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
        _dispatcherOverride = dispatcherOverride,
        _nowProvider = nowProvider ?? DateTime.now;

  static const String lowStockChannelId = 'low_stock_channel';
  static const String licenseChannelId = 'license_alerts_channel';
  static const String dubeReminderChannelId = 'dube_reminder_channel';
  static const String importantChannelId = 'important_alerts_channel';
  static const String dailySummaryChannelId = 'daily_summary_channel';

  static const int notifIdLicenseExpired = 7000;
  static const int notifIdLicense1Day = 7001;
  static const int notifIdLicense3Days = 7003;
  static const int notifIdLicense7Days = 7007;
  static const int notifIdLicenseClock = 7010;
  static const int notifIdLowStockSummary = 99990;
  static const int notifIdBackupOverdue = 99992;
  static const int notifIdAppUpdate = 99993;
  static const int notifIdPaymentVerified = 99994;
  static const int notifIdTest = 99995;
  static const int notifIdDubeReminder = 99997;
  static const int notifIdDailySummaryNow = 99998;
  static const int notifIdDailySummaryScheduled = 99999;

  bool get isInitialized => _initialized;

  /// Initializes the local notification plugin and registers Android channels.
  Future<void> init() async {
    if (_initialized) return;
    if (_dispatcherOverride != null) {
      _initialized = true;
      return;
    }

    try {
      const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
      const darwinSettings = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      const settings = InitializationSettings(
        android: androidSettings,
        iOS: darwinSettings,
        macOS: darwinSettings,
      );

      await _plugin.initialize(settings: settings);

      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin != null) {
        await androidPlugin.createNotificationChannel(
          const AndroidNotificationChannel(
            lowStockChannelId,
            'Low Stock Alerts',
            description: 'Alerts when inventory levels drop to or below threshold',
            importance: Importance.high,
          ),
        );
        await androidPlugin.createNotificationChannel(
          const AndroidNotificationChannel(
            licenseChannelId,
            'License Alerts',
            description: 'Alerts for license expiration, grace period, and renewal',
            importance: Importance.max,
          ),
        );
        await androidPlugin.createNotificationChannel(
          const AndroidNotificationChannel(
            dubeReminderChannelId,
            'Dube Reminders',
            description: 'Reminders for customer credit (dube) due today or overdue',
            importance: Importance.high,
          ),
        );
        await androidPlugin.createNotificationChannel(
          const AndroidNotificationChannel(
            importantChannelId,
            'Important Shop Alerts',
            description: 'Backup reminders, app updates, and verified payment alerts',
            importance: Importance.high,
          ),
        );
        await androidPlugin.createNotificationChannel(
          const AndroidNotificationChannel(
            dailySummaryChannelId,
            'Daily Summary',
            description: 'Daily reminder to review sales and inventory',
            importance: Importance.defaultImportance,
          ),
        );
      }

      _initialized = true;
    } catch (_) {
      // Gracefully handles test runners or unsupported headless environments.
    }
  }

  /// Requests notification permissions on Android 13+.
  Future<bool?> requestPermission() async {
    try {
      await init();
      return await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
    } catch (_) {
      return null;
    }
  }

  /// Checks whether Android notifications are currently enabled at the OS level.
  Future<bool?> areOsNotificationsEnabled() async {
    try {
      await init();
      return await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.areNotificationsEnabled();
    } catch (_) {
      return null;
    }
  }

  /// Prompts for Android 13+ notification permission once when alerts are enabled.
  Future<void> ensurePermissionRequestedOnce() async {
    try {
      await init();
      final masterEnabled = await repository.isNotificationsEnabled();
      if (!masterEnabled) return;

      final alreadyEnabled = await areOsNotificationsEnabled();
      if (alreadyEnabled == true) return;

      final prompted = await repository.getSetting('notif_permission_prompted', defaultValue: 'false');
      if (prompted == 'true') return;

      await repository.setSetting('notif_permission_prompted', 'true');
      await requestPermission();
    } catch (_) {}
  }

  Future<void> _dispatch({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    String? channelDescription,
    bool isUrgent = false,
  }) async {
    await init();

    if (_dispatcherOverride != null) {
      await _dispatcherOverride(
        id: id,
        title: title,
        body: body,
        channelId: channelId,
        channelName: channelName,
        channelDescription: channelDescription,
        isUrgent: isUrgent,
      );
      return;
    }

    final androidDetails = AndroidNotificationDetails(
      channelId,
      channelName,
      channelDescription: channelDescription,
      importance: isUrgent ? Importance.max : Importance.high,
      priority: isUrgent ? Priority.max : Priority.high,
      icon: '@mipmap/ic_launcher',
      styleInformation: BigTextStyleInformation(body),
    );
    final details = NotificationDetails(
      android: androidDetails,
      iOS: const DarwinNotificationDetails(),
    );

    await _plugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: details,
    );
  }

  String _todayKey() => DateFormat('yyyy-MM-dd').format(_nowProvider());

  Future<bool> _shouldNotifyToday(String key, String signature) async {
    final expected = '${_todayKey()}|$signature';
    final existing = await repository.getSetting('notif_dedup_$key');
    return existing != expected;
  }

  Future<void> _markNotifiedToday(String key, String signature) async {
    await repository.setSetting('notif_dedup_$key', '${_todayKey()}|$signature');
  }

  Future<bool> _isAlertDismissed(AppAlertItem alert) async {
    final stored = await repository.getSetting('notif_dismissed_${alert.id}');
    if (stored == null || stored.isEmpty) return false;
    final expected = alert.repeatDaily
        ? '${_todayKey()}|${alert.signature}'
        : 'permanent|${alert.signature}';
    return stored == expected;
  }

  /// Marks a single in-app alert as read/cleared.
  /// Daily-repeating alerts stay cleared for the rest of today (unless their
  /// underlying state changes) and reappear automatically tomorrow.
  /// Non-repeating alerts stay cleared until their signature changes.
  Future<void> markAlertRead(AppAlertItem alert) async {
    final value = alert.repeatDaily
        ? '${_todayKey()}|${alert.signature}'
        : 'permanent|${alert.signature}';
    await repository.setSetting('notif_dismissed_${alert.id}', value);
    await _cancelTrayNotificationsForKind(alert.kind);
  }

  /// Marks all provided alerts as read/cleared and clears their OS tray notifications.
  Future<void> clearAllAlerts(Iterable<AppAlertItem> alerts) async {
    for (final alert in alerts) {
      await markAlertRead(alert);
    }
  }

  Future<void> _cancelTrayNotificationsForKind(AppAlertKind kind) async {
    if (_dispatcherOverride != null) return;
    try {
      await init();
      switch (kind) {
        case AppAlertKind.license:
          await _plugin.cancel(id: notifIdLicenseExpired);
          await _plugin.cancel(id: notifIdLicense1Day);
          await _plugin.cancel(id: notifIdLicense3Days);
          await _plugin.cancel(id: notifIdLicense7Days);
          await _plugin.cancel(id: notifIdLicenseClock);
          break;
        case AppAlertKind.lowStock:
          await _plugin.cancel(id: notifIdLowStockSummary);
          break;
        case AppAlertKind.dube:
          await _plugin.cancel(id: notifIdDubeReminder);
          break;
        case AppAlertKind.backup:
          await _plugin.cancel(id: notifIdBackupOverdue);
          break;
        case AppAlertKind.appUpdate:
          await _plugin.cancel(id: notifIdAppUpdate);
          break;
        case AppAlertKind.unverifiedPayments:
          await _plugin.cancel(id: notifIdPaymentVerified);
          break;
      }
    } catch (_) {}
  }

  /// Triggers an immediate low-stock / out-of-stock notification when a sale or
  /// adjustment causes stock to drop to or below threshold.
  Future<void> notifyLowStock({
    required Product product,
    required int currentStockMilli,
    String? locationName,
  }) async {
    try {
      final masterEnabled = await repository.isNotificationsEnabled();
      final lowStockEnabled = await repository.isLowStockNotificationsEnabled();
      if (!masterEnabled || !lowStockEnabled) return;

      if (product.kind != 'stockable') return;

      final threshold = product.lowStockAtMilli ?? await repository.getDefaultLowStockThresholdMilli();
      if (currentStockMilli > threshold) return;

      final isOutOfStock = currentStockMilli <= 0;
      final availableDisplay = QuantityFormatter.formatDisplay(currentStockMilli);
      final thresholdDisplay = QuantityFormatter.formatDisplay(threshold);
      final id = 10000 + ((product.id.hashCode & 0x7FFFFFFF) % 50000);
      final lang = await repository.getLanguage();

      final channelName = lang == 'om'
          ? 'Beeksisa Kuusaa Hir\'ate'
          : (lang == 'am' ? 'የአነስተኛ ክምችት ማስጠንቀቂያ' : 'Low Stock Alerts');

      final locSuffix = (locationName != null && locationName.isNotEmpty) ? ' ($locationName)' : '';
      final notifTitle = isOutOfStock
          ? (lang == 'om'
              ? '🚨 Kuusaan Dhumate: ${product.displayName}$locSuffix'
              : (lang == 'am'
                  ? '🚨 ዕቃው አልቋል: ${product.displayName}$locSuffix'
                  : '🚨 Out of Stock: ${product.displayName}$locSuffix'))
          : (lang == 'om'
              ? '⚠️ Beeksisa Kuusaa Hir\'ate: ${product.displayName}$locSuffix'
              : (lang == 'am'
                  ? '⚠️ የአነስተኛ ክምችት ማስጠንቀቂያ: ${product.displayName}$locSuffix'
                  : '⚠️ Low Stock Alert: ${product.displayName}$locSuffix'));

      final notifBody = isOutOfStock
          ? (lang == 'om'
              ? '${product.displayName} kuusaa keessatti dhumateera ($availableDisplay ${product.unit}). Dafaa dabalaa.'
              : (lang == 'am'
                  ? '${product.displayName} በስቶክ ውስጥ አልቋል ($availableDisplay ${product.unit})። እባክዎ አዲስ ስቶክ ያስገቡ።'
                  : '${product.displayName} is out of stock ($availableDisplay ${product.unit}). Please restock.'))
          : (lang == 'om'
              ? 'Kuusaan gahaa miti: $availableDisplay ${product.unit} qofatu hafe (Daangaa: $thresholdDisplay ${product.unit}).'
              : (lang == 'am'
                  ? 'በቂ ክምችት የለም: $availableDisplay ${product.unit} ብቻ ቀርቷል (ዝቅተኛ መጠን: $thresholdDisplay ${product.unit})'
                  : 'Only $availableDisplay ${product.unit} remaining$locSuffix (Threshold: $thresholdDisplay ${product.unit}).'));

      await _dispatch(
        id: id,
        title: notifTitle,
        body: notifBody,
        channelId: lowStockChannelId,
        channelName: channelName,
        channelDescription: 'Alerts when inventory levels drop to or below threshold',
        isUrgent: isOutOfStock,
      );
    } catch (_) {}
  }

  /// App-level daily summary check for any existing low-stock or out-of-stock products.
  Future<void> checkAndNotifyLowStockSummary({String? locationId}) async {
    try {
      final masterEnabled = await repository.isNotificationsEnabled();
      final lowStockEnabled = await repository.isLowStockNotificationsEnabled();
      if (!masterEnabled || !lowStockEnabled) return;

      final lowItems = await repository.listLowStockProducts(locationId: locationId);
      if (lowItems.isEmpty) return;

      final outCount = lowItems.where((e) => e.stockMilli <= 0).length;
      final sig = '${lowItems.length}:$outCount';
      if (!await _shouldNotifyToday('low_stock_summary', sig)) return;

      final lang = await repository.getLanguage();
      final sampleNames = lowItems.take(3).map((e) => e.product.displayName).join(', ');
      final moreCount = lowItems.length > 3 ? lowItems.length - 3 : 0;
      final sampleSuffix = moreCount > 0 ? ' +$moreCount' : '';

      final channelName = lang == 'om'
          ? 'Beeksisa Kuusaa Hir\'ate'
          : (lang == 'am' ? 'የአነስተኛ ክምችት ማስጠንቀቂያ' : 'Low Stock Alerts');

      final title = outCount > 0
          ? (lang == 'om'
              ? '🚨 Meeshaalee ${lowItems.length} hir\'atan ($outCount dhumatan)'
              : (lang == 'am'
                  ? '🚨 ${lowItems.length} ዕቃዎች ስቶክ አንሷቸዋል ($outCount አልቀዋል)'
                  : '🚨 ${lowItems.length} Low Stock Items ($outCount Out of Stock)'))
          : (lang == 'om'
              ? '⚠️ Meeshaalee ${lowItems.length} kuusaa hir\'ate'
              : (lang == 'am'
                  ? '⚠️ ${lowItems.length} ዕቃዎች ዝቅተኛ ስቶክ ላይ ናቸው'
                  : '⚠️ ${lowItems.length} Low Stock Items'));

      final body = lang == 'om'
          ? 'Dafaa haaromsaa: $sampleNames$sampleSuffix'
          : (lang == 'am'
              ? 'ስቶክ መጨመር የሚያስፈልጋቸው: $sampleNames$sampleSuffix'
              : 'Needs restocking: $sampleNames$sampleSuffix');

      await _dispatch(
        id: notifIdLowStockSummary,
        title: title,
        body: body,
        channelId: lowStockChannelId,
        channelName: channelName,
        channelDescription: 'Alerts when inventory levels drop to or below threshold',
        isUrgent: outCount > 0,
      );
      await _markNotifiedToday('low_stock_summary', sig);
    } catch (_) {}
  }

  /// App-level local notification for license expiration, grace period, expiry, or clock tamper.
  Future<void> checkAndNotifyLicense(LicenseVerificationResult result) async {
    try {
      final masterEnabled = await repository.isNotificationsEnabled();
      final importantEnabled = await repository.isImportantNotificationsEnabled();
      if (!masterEnabled || !importantEnabled) return;

      final lang = await repository.getLanguage();
      final channelName = lang == 'om'
          ? 'Beeksisa Hayyamaa'
          : (lang == 'am' ? 'የፈቃድ ማሳሰቢያዎች' : 'License Alerts');

      if (result.state == LicenseState.expired) {
        const sig = 'expired';
        if (!await _shouldNotifyToday('license', sig)) return;

        final title = lang == 'om'
            ? '🚨 Hayyamni Dhumateera'
            : (lang == 'am' ? '🚨 የፈቃድ ጊዜ አልቋል' : '🚨 License Expired');
        final body = lang == 'om'
            ? 'Hayyamni appichaa dhumateera. Gurgurtaa haaraa galchuuf maaloo hayyama keessan haaromsaa.'
            : (lang == 'am'
                ? 'የመተግበሪያ ፈቃድዎ ጊዜ አልቋል። አዳዲስ ሽያጮችን ለመመዝገብ እባክዎ ፈቃድዎን ያድሱ።'
                : 'Your license has expired. Terminal is in Read-Only mode. Please renew your license.');

        await _dispatch(
          id: notifIdLicenseExpired,
          title: title,
          body: body,
          channelId: licenseChannelId,
          channelName: channelName,
          channelDescription: 'Alerts for license expiry and renewal notifications',
          isUrgent: true,
        );
        await _markNotifiedToday('license', sig);
        return;
      }

      if (result.state == LicenseState.grace) {
        final daysLeft = result.daysLeft ?? 0;
        final sig = 'grace:$daysLeft';
        if (!await _shouldNotifyToday('license', sig)) return;

        final title = lang == 'om'
            ? '⚠️ Yeroo Dhifamaa Hayyamaa'
            : (lang == 'am' ? '⚠️ የፈቃድ ችሮታ ጊዜ' : '⚠️ License Grace Period');
        final body = lang == 'om'
            ? 'Hayyamni dhumateera! Yeroo dhifamaa keessa jirtu (guyyoota $daysLeft hafe). Akka hin citneef dafaa haaromsaa.'
            : (lang == 'am'
                ? 'ፈቃድዎ አልቋል! በችሮታ ጊዜ ውስጥ ነዎት ($daysLeft ቀናት ቀርተዋል)። እንዳይቋረጥ ፈጥነው ያድሱ።'
                : 'License expired! Operating in grace period ($daysLeft days remaining). Please renew promptly.');

        await _dispatch(
          id: notifIdLicenseExpired,
          title: title,
          body: body,
          channelId: licenseChannelId,
          channelName: channelName,
          channelDescription: 'Alerts for license expiry and renewal notifications',
          isUrgent: true,
        );
        await _markNotifiedToday('license', sig);
        return;
      }

      if (result.state == LicenseState.expiring && result.daysLeft != null) {
        final days = result.daysLeft!;
        final sig = 'expiring:$days';
        if (!await _shouldNotifyToday('license', sig)) return;

        int notifId = notifIdLicense7Days;
        if (days <= 1) {
          notifId = notifIdLicense1Day;
        } else if (days <= 3) {
          notifId = notifIdLicense3Days;
        }

        final title = lang == 'om'
            ? '⏳ Yaadachiisa Haaromsa Hayyamaa'
            : (lang == 'am' ? '⏳ የፈቃድ ማደሻ ማሳሰቢያ' : '⏳ License Expiring Soon');
        final body = lang == 'om'
            ? 'Hayyamni keessan guyyoota $days keessatti dhuma. Akka hin citneef ammumma haaromsaa.'
            : (lang == 'am'
                ? 'ፈቃድዎ በ$days ቀናት ውስጥ ያበቃል። እንዳይቋረጥ አሁኑኑ ያድሱ።'
                : 'Your license expires in $days ${days == 1 ? 'day' : 'days'}. Renew soon to avoid interruption.');

        await _dispatch(
          id: notifId,
          title: title,
          body: body,
          channelId: licenseChannelId,
          channelName: channelName,
          channelDescription: 'Alerts for license expiry and renewal notifications',
          isUrgent: days <= 1,
        );
        await _markNotifiedToday('license', sig);
        return;
      }

      if (result.isClockSuspect) {
        const sig = 'clock_suspect';
        if (!await _shouldNotifyToday('license_clock', sig)) return;

        final title = lang == 'om'
            ? '🕒 Akeekkachiisa Sa\'aatii Bilbilaa'
            : (lang == 'am' ? '🕒 የስልክ ሰዓት ማስጠንቀቂያ' : '🕒 Device Clock Warning');
        final body = lang == 'om'
            ? 'Guyyaan ykn sa\'aatiin bilbilaa sirrii miti. Maaloo sa\'aatii sirreessaa ykn toora irra mirkaneessaa.'
            : (lang == 'am'
                ? 'የስልክዎ ቀን/ሰዓት ትክክል አይመስልም። እባክዎ የስልክዎን ሰዓት ያስተካክሉ።'
                : 'Device date/time looks incorrect. Please fix your phone clock to keep your license valid.');

        await _dispatch(
          id: notifIdLicenseClock,
          title: title,
          body: body,
          channelId: licenseChannelId,
          channelName: channelName,
          channelDescription: 'Alerts for license expiry and renewal notifications',
          isUrgent: true,
        );
        await _markNotifiedToday('license_clock', sig);
      }
    } catch (_) {}
  }

  /// App-level local notification when local shop backup is overdue.
  Future<void> checkAndNotifyBackupOverdue(BackupService backupService) async {
    try {
      final masterEnabled = await repository.isNotificationsEnabled();
      final importantEnabled = await repository.isImportantNotificationsEnabled();
      if (!masterEnabled || !importantEnabled) return;

      final overdue = await backupService.isBackupOverdue();
      if (!overdue) return;

      final lastBackupMs = await repository.getLastBackupMs();
      final daysAgo = lastBackupMs == null
          ? -1
          : _nowProvider().difference(DateTime.fromMillisecondsSinceEpoch(lastBackupMs)).inDays;
      final sig = 'overdue:$daysAgo';
      if (!await _shouldNotifyToday('backup_overdue', sig)) return;

      final lang = await repository.getLanguage();
      final channelName = lang == 'om'
          ? 'Beeksisa Barbaachisaa'
          : (lang == 'am' ? 'አስፈላጊ ማሳሰቢያዎች' : 'Important Shop Alerts');

      final title = lang == 'om'
          ? '💾 Yaadachiisa Koppii (Backup)'
          : (lang == 'am' ? '💾 የባካፕ ማስታወሻ' : '💾 Backup Reminder');
      final body = lastBackupMs == null
          ? (lang == 'om'
              ? 'Daataa suuqii keessanii koppii hin uumne. Daataa keessan eeguuf Settings keessatti backup uumaa.'
              : (lang == 'am'
                  ? 'እስካሁን የሱቅዎን ዳታ ባካፕ አልወሰዱም። ዳታዎን ለመጠበቅ በቅንብሮች ውስጥ ባካፕ ይፍጠሩ።'
                  : 'No shop backup has been created yet. Back up your data in Settings to stay safe.'))
          : (lang == 'om'
              ? 'Koppiin suuqii keessanii guyyoota $daysAgo dura uumame. Har\'a koppii haaraa uumaa.'
              : (lang == 'am'
                  ? 'የመጨረሻ ባካፕ ከ$daysAgo ቀናት በፊት ነው የተወሰደው። ዳታዎን ለመጠበቅ ዛሬ ባካፕ ይፍጠሩ።'
                  : 'Your last backup was $daysAgo days ago. Create a fresh backup in Settings.'));

      await _dispatch(
        id: notifIdBackupOverdue,
        title: title,
        body: body,
        channelId: importantChannelId,
        channelName: channelName,
        channelDescription: 'Backup reminders, app updates, and verified payment alerts',
        isUrgent: false,
      );
      await _markNotifiedToday('backup_overdue', sig);
    } catch (_) {}
  }

  /// App-level local notification when an app update is available.
  Future<void> checkAndNotifyAppUpdate(AppUpdateInfo? updateInfo) async {
    try {
      if (updateInfo == null || !updateInfo.isUpdateAvailable) return;
      final masterEnabled = await repository.isNotificationsEnabled();
      final importantEnabled = await repository.isImportantNotificationsEnabled();
      if (!masterEnabled || !importantEnabled) return;

      if (updateInfo.isSyncBlocked) {
        final sig = '${updateInfo.latest}:required';
        if (!await _shouldNotifyToday('app_update', sig)) return;
      } else {
        final dismissed = await repository.getSetting('notif_dismissed_app_update');
        if (dismissed == 'permanent|${updateInfo.latest}:optional') return;
        final sig = '${updateInfo.latest}:optional';
        if (!await _shouldNotifyToday('app_update', sig)) return;
      }

      final sig = '${updateInfo.latest}:${updateInfo.isSyncBlocked ? 'required' : 'optional'}';

      final lang = await repository.getLanguage();
      final channelName = lang == 'om'
          ? 'Beeksisa Barbaachisaa'
          : (lang == 'am' ? 'አስፈላጊ ማሳሰቢያዎች' : 'Important Shop Alerts');

      final title = updateInfo.isSyncBlocked
          ? (lang == 'om'
              ? '🚨 Haaromsa Appii Dirqamaa (v${updateInfo.latest})'
              : (lang == 'am'
                  ? '🚨 አስፈላጊ የመተግበሪያ ማሻሻያ (v${updateInfo.latest})'
                  : '🚨 Update Required (v${updateInfo.latest})'))
          : (lang == 'om'
              ? '⬆️ Haaromsi Haaraan Jira (v${updateInfo.latest})'
              : (lang == 'am'
                  ? '⬆️ አዲስ ማሻሻያ ይገኛል (v${updateInfo.latest})'
                  : '⬆️ App Update Available (v${updateInfo.latest})'));

      final body = updateInfo.isSyncBlocked
          ? (lang == 'om'
              ? 'Sync itti fufuuf gara v${updateInfo.latest} haaromsaa.'
              : (lang == 'am'
                  ? 'ሲንክ ለመቀጠል እባክዎ መተግበሪያውን ወደ v${updateInfo.latest} ያሻሽሉ።'
                  : 'Update to v${updateInfo.latest} to keep syncing with the server.'))
          : (lang == 'om'
              ? 'Fooyya\'iinsa haaraa argachuuf gara v${updateInfo.latest} haaromsaa.'
              : (lang == 'am'
                  ? 'አዲስ ባህሪያትን ለማግኘት ወደ v${updateInfo.latest} ያሻሽሉ።'
                  : 'Version ${updateInfo.latest} is ready with new improvements.'));

      await _dispatch(
        id: notifIdAppUpdate,
        title: title,
        body: body,
        channelId: importantChannelId,
        channelName: channelName,
        channelDescription: 'Backup reminders, app updates, and verified payment alerts',
        isUrgent: updateInfo.isSyncBlocked,
      );
      await _markNotifiedToday('app_update', sig);
    } catch (_) {}
  }

  /// Immediate local notification when offline SMS matching verifies bank/wallet payment(s).
  Future<void> notifyPaymentVerified({required int newlyVerified}) async {
    try {
      if (newlyVerified <= 0) return;
      final masterEnabled = await repository.isNotificationsEnabled();
      final importantEnabled = await repository.isImportantNotificationsEnabled();
      if (!masterEnabled || !importantEnabled) return;

      final lang = await repository.getLanguage();
      final channelName = lang == 'om'
          ? 'Beeksisa Barbaachisaa'
          : (lang == 'am' ? 'አስፈላጊ ማሳሰቢያዎች' : 'Important Shop Alerts');

      final title = lang == 'om'
          ? '✅ Kaffaltiin Mirkanaa\'eera'
          : (lang == 'am' ? '✅ ክፍያ ተረጋግጧል' : '✅ Payment Verified');
      final body = newlyVerified == 1
          ? (lang == 'om'
              ? 'Kaffaltiin baankii 1 ergaa SMS waliin wal-simee mirkanaa\'eera.'
              : (lang == 'am'
                  ? '1 የባንክ/ዋሌት ክፍያ በSMS ተረጋግጧል።'
                  : '1 bank/wallet payment was verified offline via SMS.'))
          : (lang == 'om'
              ? 'Kaffaltiiwwan baankii $newlyVerified ergaa SMS waliin wal-simanii mirkanaa\'aniiru.'
              : (lang == 'am'
                  ? '$newlyVerified የባንክ/ዋሌት ክፍያዎች በSMS ተረጋግጠዋል።'
                  : '$newlyVerified bank/wallet payments were verified offline via SMS.'));

      await _dispatch(
        id: notifIdPaymentVerified,
        title: title,
        body: body,
        channelId: importantChannelId,
        channelName: channelName,
        channelDescription: 'Backup reminders, app updates, and verified payment alerts',
        isUrgent: false,
      );
    } catch (_) {}
  }

  /// Sends an immediate test notification so the user can confirm OS alerts work.
  Future<bool> sendTestNotification() async {
    try {
      await init();
      final osEnabled = await areOsNotificationsEnabled();
      if (osEnabled == false) {
        await requestPermission();
      }
      final lang = await repository.getLanguage();
      final channelName = lang == 'om'
          ? 'Beeksisa Barbaachisaa'
          : (lang == 'am' ? 'አስፈላጊ ማሳሰቢያዎች' : 'Important Shop Alerts');
      final title = lang == 'om'
          ? '🔔 Beeksisni Hojjechaa Jira'
          : (lang == 'am' ? '🔔 ማሳወቂያዎች በትክክል ይሰራሉ' : '🔔 Notifications Are Active');
      final body = lang == 'om'
          ? 'Kuusaa hir\'ate, yeroo dhumaa hayyamaa fi yaadachiisa barbaachisaa asitti argattu.'
          : (lang == 'am'
              ? 'የአነስተኛ ስቶክ፣ የፈቃድ ጊዜ እና ሌሎች አስፈላጊ ማሳሰቢያዎችን እዚህ ያገኛሉ።'
              : 'You will receive low stock, license expiration, and important shop alerts here.');

      await _dispatch(
        id: notifIdTest,
        title: title,
        body: body,
        channelId: importantChannelId,
        channelName: channelName,
        channelDescription: 'Backup reminders, app updates, and verified payment alerts',
        isUrgent: false,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Runs all app-level local notification checks (deduplicated per day/state).
  Future<void> runAppLevelChecks({
    LicenseGate? licenseGate,
    BackupService? backupService,
    AppUpdateInfo? updateInfo,
    UserPermissions? perms,
  }) async {
    try {
      await init();
      final masterEnabled = await repository.isNotificationsEnabled();
      if (!masterEnabled) return;

      final effectivePerms = perms ?? UserPermissions.ownerDefault;

      // 1. License expiration / grace / expired / clock suspect
      if (licenseGate != null) {
        await checkAndNotifyLicense(licenseGate.currentResult);
      }

      // 2. Low stock & out-of-stock summary
      if (effectivePerms.canAccessProductsScreen || effectivePerms.can('products.view')) {
        final locEnabled = await repository.getLocationsEnabled();
        final activeLoc = locEnabled ? await repository.getActiveLocation() : null;
        await checkAndNotifyLowStockSummary(locationId: activeLoc?.id);
      }

      // 3. Dube (credit) due today & overdue
      if (effectivePerms.canViewDube) {
        await checkAndNotifyDubeDueToday();
      }

      // 4. Backup overdue (owner / export permission only)
      if (backupService != null && (effectivePerms.isOwner || effectivePerms.canExport)) {
        await checkAndNotifyBackupOverdue(backupService);
      }

      // 5. App update available
      if (updateInfo != null) {
        await checkAndNotifyAppUpdate(updateInfo);
      }

      // 6. Keep scheduled daily reminders synchronized
      if (await repository.isDailySummaryNotificationEnabled()) {
        final timeStr = await repository.getDailySummaryTime();
        await scheduleDailySummary(enabled: true, timeStr: timeStr);
      }
      if (effectivePerms.canViewDube && await repository.isDubeReminderEnabled()) {
        final dubeTime = await repository.getDubeReminderTime();
        await scheduleDubeDueReminder(enabled: true, timeStr: dubeTime);
      }
    } catch (_) {}
  }

  /// Collects all currently active important alerts for the in-app Notifications Center.
  Future<List<AppAlertItem>> collectActiveAlerts({
    LicenseGate? licenseGate,
    BackupService? backupService,
    AppUpdateInfo? updateInfo,
    UserPermissions? perms,
  }) async {
    final alerts = <AppAlertItem>[];
    final lang = await repository.getLanguage();
    final effectivePerms = perms ?? UserPermissions.ownerDefault;

    String t({required String en, required String am, required String om}) {
      if (lang == 'om') return om;
      if (lang == 'am') return am;
      return en;
    }

    // 1. License alerts (repeat daily until renewed)
    if (licenseGate != null) {
      final res = licenseGate.currentResult;
      if (res.state == LicenseState.expired) {
        alerts.add(AppAlertItem(
          id: 'license',
          signature: 'expired',
          repeatDaily: true,
          kind: AppAlertKind.license,
          severity: AppAlertSeverity.critical,
          title: t(en: 'License Expired', am: 'የፈቃድ ጊዜ አልቋል', om: 'Hayyamni Dhumateera'),
          subtitle: t(
            en: 'App is in read-only mode. Tap to renew.',
            am: 'መተግበሪያው በንባብ ብቻ ሁነታ ላይ ነው። ለማደስ ይጫኑ።',
            om: 'Haala dubbisuu qofa irra jira. Haaromsuuf tuqi.',
          ),
        ));
      } else if (res.state == LicenseState.grace) {
        final d = res.daysLeft ?? 0;
        alerts.add(AppAlertItem(
          id: 'license',
          signature: 'grace:$d',
          repeatDaily: true,
          kind: AppAlertKind.license,
          severity: AppAlertSeverity.critical,
          title: t(en: 'License Grace Period', am: 'የፈቃድ ችሮታ ጊዜ', om: 'Yeroo Dhifamaa Hayyamaa'),
          subtitle: t(
            en: '$d ${d == 1 ? 'day' : 'days'} remaining before read-only mode.',
            am: 'ወደ ንባብ ብቻ ከመግባቱ በፊት $d ቀናት ቀርተዋል።',
            om: 'Guyyoota $d qofatu hafe. Dafaa haaromsaa.',
          ),
        ));
      } else if (res.state == LicenseState.expiring && res.daysLeft != null) {
        final d = res.daysLeft!;
        alerts.add(AppAlertItem(
          id: 'license',
          signature: 'expiring:$d',
          repeatDaily: true,
          kind: AppAlertKind.license,
          severity: d <= 3 ? AppAlertSeverity.critical : AppAlertSeverity.warning,
          title: t(en: 'License Expiring Soon', am: 'ፈቃድዎ ሊያልቅ ነው', om: 'Hayyamni Dhumuuf Jira'),
          subtitle: t(
            en: 'Expires in $d ${d == 1 ? 'day' : 'days'}. Tap to renew.',
            am: 'በ$d ቀናት ውስጥ ያበቃል። ለማደስ ይጫኑ።',
            om: 'Guyyoota $d keessatti dhuma. Haaromsuuf tuqi.',
          ),
        ));
      } else if (res.isClockSuspect) {
        alerts.add(AppAlertItem(
          id: 'license_clock',
          signature: 'clock_suspect',
          repeatDaily: true,
          kind: AppAlertKind.license,
          severity: AppAlertSeverity.warning,
          title: t(en: 'Device Clock Warning', am: 'የስልክ ሰዓት ማስጠንቀቂያ', om: 'Akeekkachiisa Sa\'aatii'),
          subtitle: t(
            en: 'Device date/time seems incorrect. Check settings.',
            am: 'የስልክዎ ቀን/ሰዓት ትክክል አይመስልም።',
            om: 'Guyyaan ykn sa\'aatiin bilbilaa sirrii miti.',
          ),
        ));
      }
    }

    // 2. Low stock & out of stock (repeat daily until restocked)
    if (effectivePerms.canAccessProductsScreen || effectivePerms.can('products.view')) {
      final locEnabled = await repository.getLocationsEnabled();
      final activeLoc = locEnabled ? await repository.getActiveLocation() : null;
      final lowItems = await repository.listLowStockProducts(locationId: activeLoc?.id);
      if (lowItems.isNotEmpty) {
        final outCount = lowItems.where((e) => e.stockMilli <= 0).length;
        final preview = lowItems.take(3).map((e) => e.product.displayName).join(', ');
        final more = lowItems.length > 3 ? ' +${lowItems.length - 3}' : '';
        alerts.add(AppAlertItem(
          id: 'low_stock',
          signature: '${lowItems.length}:$outCount',
          repeatDaily: true,
          kind: AppAlertKind.lowStock,
          severity: outCount > 0 ? AppAlertSeverity.critical : AppAlertSeverity.warning,
          title: outCount > 0
              ? t(
                  en: '${lowItems.length} Low Stock ($outCount Out of Stock)',
                  am: '${lowItems.length} ዝቅተኛ ስቶክ ($outCount አልቀዋል)',
                  om: 'Kuusaa Hir\'ate ${lowItems.length} ($outCount Dhumatan)',
                )
              : t(
                  en: '${lowItems.length} Low Stock Items',
                  am: '${lowItems.length} ዝቅተኛ ስቶክ ያላቸው ዕቃዎች',
                  om: 'Meeshaalee Kuusaa Hir\'ate ${lowItems.length}',
                ),
          subtitle: '$preview$more',
        ));
      }
    }

    // 3. Dube due today / overdue (repeat daily until paid)
    if (effectivePerms.canViewDube) {
      final dubeCounts = await _countDubeDueAndOverdue();
      if (dubeCounts.dueToday > 0 || dubeCounts.overdue > 0) {
        alerts.add(AppAlertItem(
          id: 'dube',
          signature: '${dubeCounts.dueToday}:${dubeCounts.overdue}',
          repeatDaily: true,
          kind: AppAlertKind.dube,
          severity: dubeCounts.overdue > 0 ? AppAlertSeverity.critical : AppAlertSeverity.warning,
          title: t(en: 'Dube Payments Due', am: 'የደረሱ የዱቤ ክፍያዎች', om: 'Kaffaltii Liqii Gahe'),
          subtitle: t(
            en: dubeCounts.dueToday > 0
                ? '${dubeCounts.dueToday} due today${dubeCounts.overdue > 0 ? ', ${dubeCounts.overdue} overdue' : ''}'
                : '${dubeCounts.overdue} customers overdue',
            am: dubeCounts.dueToday > 0
                ? '${dubeCounts.dueToday} ዛሬ የሚከፈል${dubeCounts.overdue > 0 ? '፣ ${dubeCounts.overdue} ያለፈበት' : ''}'
                : '${dubeCounts.overdue} ደንበኞች ክፍያቸው አልፏል',
            om: dubeCounts.dueToday > 0
                ? '${dubeCounts.dueToday} har\'a kaffalamu${dubeCounts.overdue > 0 ? ', ${dubeCounts.overdue} yeroon darbe' : ''}'
                : 'Maamiloota ${dubeCounts.overdue} yeroon kaffaltii darbe',
          ),
        ));
      }
    }

    // 4. Backup overdue (repeat daily until backed up)
    if (backupService != null && (effectivePerms.isOwner || effectivePerms.canExport)) {
      if (await backupService.isBackupOverdue()) {
        final lastMs = await repository.getLastBackupMs();
        final days = lastMs == null
            ? null
            : _nowProvider().difference(DateTime.fromMillisecondsSinceEpoch(lastMs)).inDays;
        alerts.add(AppAlertItem(
          id: 'backup',
          signature: 'overdue:${days ?? -1}',
          repeatDaily: true,
          kind: AppAlertKind.backup,
          severity: AppAlertSeverity.warning,
          title: t(en: 'Backup Overdue', am: 'ባካፕ ያስፈልጋል', om: 'Koppiin Barbaachisa'),
          subtitle: days == null
              ? t(
                  en: 'No backup created yet. Tap to open Settings.',
                  am: 'እስካሁን ባካፕ አልተወሰደም። ቅንብሮችን ይክፈቱ።',
                  om: 'Koppiin hin uumamne. Qindaa\'ina bani.',
                )
              : t(
                  en: 'Last backup was $days days ago.',
                  am: 'የመጨረሻ ባካፕ ከ$days ቀናት በፊት ነው።',
                  om: 'Koppiin dhumaa guyyoota $days dura ture.',
                ),
        ));
      }
    }

    // 5. App update available (required repeats daily; optional dismisses for this version)
    if (updateInfo != null && updateInfo.isUpdateAvailable) {
      alerts.add(AppAlertItem(
        id: 'app_update',
        signature: '${updateInfo.latest}:${updateInfo.isSyncBlocked ? 'required' : 'optional'}',
        repeatDaily: updateInfo.isSyncBlocked,
        kind: AppAlertKind.appUpdate,
        severity: updateInfo.isSyncBlocked ? AppAlertSeverity.critical : AppAlertSeverity.info,
        title: updateInfo.isSyncBlocked
            ? t(
                en: 'Required Update (v${updateInfo.latest})',
                am: 'አስፈላጊ ማሻሻያ (v${updateInfo.latest})',
                om: 'Haaromsa Dirqamaa (v${updateInfo.latest})',
              )
            : t(
                en: 'Update Available (v${updateInfo.latest})',
                am: 'አዲስ ማሻሻያ (v${updateInfo.latest})',
                om: 'Haaromsi Jira (v${updateInfo.latest})',
              ),
        subtitle: t(
          en: 'A newer version of the app is available.',
          am: 'አዲስ የመተግበሪያ ስሪት ይገኛል።',
          om: 'Gosa appii haaraan argameera.',
        ),
      ));
    }

    // 6. Unverified digital payments (repeat daily while unverified payments remain)
    try {
      final unverified = await repository.db.listUnverifiedDigitalPayments();
      if (unverified.isNotEmpty) {
        alerts.add(AppAlertItem(
          id: 'unverified_payments',
          signature: 'count:${unverified.length}',
          repeatDaily: true,
          kind: AppAlertKind.unverifiedPayments,
          severity: AppAlertSeverity.info,
          title: t(
            en: '${unverified.length} Unverified Digital ${unverified.length == 1 ? 'Payment' : 'Payments'}',
            am: '${unverified.length} ያልተረጋገጡ የባንክ/ዋሌት ክፍያዎች',
            om: 'Kaffaltii Hin Mirkanoofne ${unverified.length}',
          ),
          subtitle: t(
            en: 'Tap to review payments in History.',
            am: 'በታሪክ ገጽ ላይ ለማየት ይጫኑ።',
            om: 'Seenaa keessatti ilaaluuf tuqi.',
          ),
        ));
      }
    } catch (_) {}

    // Filter out alerts already marked as read/cleared (daily ones reappear next day or on state change)
    final visibleAlerts = <AppAlertItem>[];
    for (final alert in alerts) {
      if (!await _isAlertDismissed(alert)) {
        visibleAlerts.add(alert);
      }
    }

    return visibleAlerts;
  }

  /// Configures or cancels the daily sales summary reminder locally.
  Future<void> scheduleDailySummary({
    required bool enabled,
    String? timeStr,
  }) async {
    try {
      await init();
      if (_dispatcherOverride != null) return;

      await _plugin.cancel(id: notifIdDailySummaryScheduled);
      if (!enabled) return;

      final masterEnabled = await repository.isNotificationsEnabled();
      if (!masterEnabled) return;

      final lang = await repository.getLanguage();

      final channelName = lang == 'om'
          ? 'Cuunfaa Guyyaa'
          : (lang == 'am' ? 'የቀን ማጠቃለያ' : 'Daily Summary');

      final androidDetails = AndroidNotificationDetails(
        dailySummaryChannelId,
        channelName,
        channelDescription: 'Daily evening reminder to review sales and inventory',
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
        icon: '@mipmap/ic_launcher',
      );
      final details = NotificationDetails(
        android: androidDetails,
        iOS: const DarwinNotificationDetails(),
      );

      final notifTitle = lang == 'om'
          ? '📊 Cuunfaa Gurgurtaa Guyyaa'
          : (lang == 'am' ? '📊 የቀን ሽያጭ ማጠቃለያ' : '📊 Daily Sales Summary');
      final notifBody = lang == 'om'
          ? 'Galii guyyaa fi haala meeshaalee dhumatan Qabiinsa Meeshaa keessatti ilaalaa.'
          : (lang == 'am'
              ? 'የሱቅዎን የቀን ገቢ እና የአነስተኛ ዕቃዎችን ሁኔታ በኢንቬንቶሪ ይመልከቱ።'
              : 'Review your shop\'s daily performance and low stock items in Inventory.');

      await _plugin.periodicallyShow(
        id: notifIdDailySummaryScheduled,
        title: notifTitle,
        body: notifBody,
        repeatInterval: RepeatInterval.daily,
        notificationDetails: details,
        androidScheduleMode: AndroidScheduleMode.inexact,
      );
    } catch (_) {}
  }

  /// Manually dispatches today's sales summary notification on demand.
  Future<void> showDailySummaryNow() async {
    try {
      final totalCents = await repository.todaySalesTotalCents();
      final lowCount = await repository.lowStockCount();
      final formattedTotal = MoneyFormatter.formatCents(totalCents);
      final lang = await repository.getLanguage();

      final channelName = lang == 'om'
          ? 'Cuunfaa Guyyaa'
          : (lang == 'am' ? 'የቀን ማጠቃለያ' : 'Daily Summary');

      final notifTitle = lang == 'om'
          ? '📊 Cuunfaa Har\'aa'
          : (lang == 'am' ? '📊 የዛሬ ማጠቃለያ' : '📊 Today\'s Summary');
      final notifBody = lang == 'om'
          ? 'Gurgurtaa waliigalaa: $formattedTotal. Meeshaalee dhumatan: $lowCount.'
          : (lang == 'am'
              ? 'ጠቅላላ ሽያጭ: $formattedTotal። ያለቀባቸው ዕቃዎች: $lowCount።'
              : 'Total sales: $formattedTotal. Low stock items: $lowCount.');

      await _dispatch(
        id: notifIdDailySummaryNow,
        title: notifTitle,
        body: notifBody,
        channelId: dailySummaryChannelId,
        channelName: channelName,
        isUrgent: false,
      );
    } catch (_) {}
  }

  Future<({int dueToday, int overdue})> _countDubeDueAndOverdue() async {
    final today = DateFormat('yyyy-MM-dd').format(_nowProvider());
    final customers = await repository.listCustomers();
    int dueTodayCount = 0;
    int overdueCount = 0;

    for (final c in customers) {
      final openSales = await repository.openSales(c.id, asOfDate: today);
      bool hasDueToday = false;
      bool hasOverdue = false;

      for (final item in openSales) {
        final d = item.dueDate;
        if (d != null) {
          if (d == today) {
            hasDueToday = true;
          } else if (d.compareTo(today) < 0) {
            hasOverdue = true;
          }
        }
      }
      if (hasDueToday) dueTodayCount++;
      if (hasOverdue) overdueCount++;
    }
    return (dueToday: dueTodayCount, overdue: overdueCount);
  }

  /// Checks for customers with dube due today or overdue, and dispatches a notification if any exist.
  Future<void> checkAndNotifyDubeDueToday() async {
    try {
      final masterEnabled = await repository.isNotificationsEnabled();
      final dubeEnabled = await repository.isDubeReminderEnabled();
      if (!masterEnabled || !dubeEnabled) return;

      final counts = await _countDubeDueAndOverdue();
      final dueTodayCount = counts.dueToday;
      final overdueCount = counts.overdue;

      if (dueTodayCount == 0 && overdueCount == 0) return;

      final sig = '$dueTodayCount:$overdueCount';
      if (!await _shouldNotifyToday('dube_due', sig)) return;

      final lang = await repository.getLanguage();

      final channelName = lang == 'om'
          ? 'Yaadachiisa Liqii'
          : (lang == 'am' ? 'የዱቤ ማስታወሻ' : 'Dube Reminders');

      final msg = lang == 'om'
          ? (dueTodayCount > 0
              ? 'Maamiloota $dueTodayCount har\'a liqii kaffaluu qaban jiru${overdueCount > 0 ? " ($overdueCount yeroon darbe)" : ""}.'
              : 'Maamiloota $overdueCount liqiin isaanii yeroon darbe jira.')
          : (lang == 'am'
              ? (dueTodayCount > 0
                  ? '$dueTodayCount ደንበኞች ዛሬ የሚከፍሉት ዱቤ አለ${overdueCount > 0 ? " ($overdueCount ያለፈባቸው)" : ""}።'
                  : '$overdueCount ደንበኞች ክፍያቸው ያለፈበት ዱቤ አለ።')
              : (dueTodayCount > 0
                  ? '$dueTodayCount customers have dube due today${overdueCount > 0 ? " ($overdueCount overdue)" : ""}.'
                  : '$overdueCount customers have overdue dube.'));

      final notifTitle = lang == 'om'
          ? '⏰ Yaadachiisa Liqii'
          : (lang == 'am' ? '⏰ የዱቤ ማስታወሻ' : '⏰ Dube Due Reminder');

      await _dispatch(
        id: notifIdDubeReminder,
        title: notifTitle,
        body: msg,
        channelId: dubeReminderChannelId,
        channelName: channelName,
        channelDescription: 'Reminders for dube payments due today or overdue',
        isUrgent: overdueCount > 0,
      );
      await _markNotifiedToday('dube_due', sig);
    } catch (_) {}
  }

  /// Configures or cancels the daily dube due notification schedule.
  Future<void> scheduleDubeDueReminder({
    required bool enabled,
    String? timeStr,
  }) async {
    try {
      await init();
      if (_dispatcherOverride != null) return;

      await _plugin.cancel(id: notifIdDubeReminder);
      if (!enabled) return;

      final masterEnabled = await repository.isNotificationsEnabled();
      if (!masterEnabled) return;

      final lang = await repository.getLanguage();

      final channelName = lang == 'om'
          ? 'Yaadachiisa Liqii'
          : (lang == 'am' ? 'የዱቤ ማስታወሻ' : 'Dube Reminders');

      final androidDetails = AndroidNotificationDetails(
        dubeReminderChannelId,
        channelName,
        channelDescription: 'Daily reminder for customer dube due today',
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
        icon: '@mipmap/ic_launcher',
      );
      final details = NotificationDetails(
        android: androidDetails,
        iOS: const DarwinNotificationDetails(),
      );

      final notifTitle = lang == 'om'
          ? '⏰ Yaadachiisa Liqii'
          : (lang == 'am' ? '⏰ የዱቤ ማስታወሻ' : '⏰ Dube Reminders');
      final notifBody = lang == 'om'
          ? 'Maamiloota har\'a kaffalan ykn yeroon kaffaltii darbe ilaalaa.'
          : (lang == 'am'
              ? 'ዛሬ የሚከፍሉ ወይም ክፍያቸው ያለፈባቸውን የዱቤ ደንበኞች ይመልከቱ።'
              : 'Check customers with dube due today or overdue.');

      await _plugin.periodicallyShow(
        id: notifIdDubeReminder,
        title: notifTitle,
        body: notifBody,
        repeatInterval: RepeatInterval.daily,
        notificationDetails: details,
        androidScheduleMode: AndroidScheduleMode.inexact,
      );
    } catch (_) {}
  }
}
