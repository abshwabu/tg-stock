import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'database/app_database.dart';
import 'l10n/app_localizations.dart';
import 'repositories/ledger_repository.dart';
import 'services/api_client.dart';
import 'services/app_update_service.dart';
import 'services/auth_storage.dart';
import 'services/error_logger.dart';
import 'services/licensing/clock_service.dart';
import 'services/licensing/install_id_service.dart';
import 'services/licensing/license_gate.dart';
import 'services/licensing/license_storage.dart';
import 'services/notification_service.dart';
import 'services/payment_verification_service.dart';
import 'services/sync_engine.dart';
import 'services/user_access_service.dart';
import 'ui/screens/first_run_screen.dart';
import 'ui/screens/home_screen.dart';
import 'ui/theme.dart';
import 'utils/l10n_helper.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Global Error Handler without exposing raw stack traces to users
  FlutterError.onError = (details) {
    ErrorLogger.instance.log(details.exception, details.stack, context: 'FlutterError');
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    ErrorLogger.instance.log(error, stack, context: 'PlatformDispatcher');
    return true;
  };

  final db = AppDatabase();
  final licenseStorage = SecureLicenseStorage();
  final clockService = ClockService(storage: licenseStorage, db: db);
  final installIdService = InstallIdService(storage: licenseStorage);
  final licenseGate = LicenseGate(
    storage: licenseStorage,
    clockService: clockService,
    installIdService: installIdService,
    db: db,
  );
  final repository = LedgerRepository(
    db,
    licenseGate: licenseGate,
    clockService: clockService,
  );
  final authStorage = SecureAuthStorage();
  final apiClient = ApiClient();
  final updateService = AppUpdateService(
    authStorage: authStorage,
    repository: repository,
  );
  final userAccessService = UserAccessService(db: db);
  UserAccessService.instance = userAccessService;
  userAccessService.load();

  final syncEngine = SyncEngine(
    db: db,
    api: apiClient,
    storage: authStorage,
    updateService: updateService,
    licenseGate: licenseGate,
    clockService: clockService,
    licenseStorage: licenseStorage,
    userAccessService: userAccessService,
  );

  // App-level local notifications coordinator (low stock, license, dube, backup, updates, payments)
  final notificationService = NotificationService(repository: repository);
  NotificationService.instance = notificationService;

  // Offline local SMS payment verification service.
  // When this phone is the owner's phone and pulls employee payments via sync,
  // it automatically checks them against local bank SMS and pushes ONLY the
  // Verified/Unverified status result back via sync + Telegram bot.
  final paymentVerificationService = PaymentVerificationService(
    db: db,
    authStorage: authStorage,
    onOutboxQueued: () => syncEngine.notifyLocalMutation(),
    onPaymentsVerified: (count) => notificationService.notifyPaymentVerified(newlyVerified: count),
  );
  PaymentVerificationService.instance = paymentVerificationService;
  syncEngine.onPaymentsPulled = () async {
    if (await paymentVerificationService.isEnabled() &&
        await paymentVerificationService.hasPermission()) {
      await paymentVerificationService.scanInboxAndVerify(fullRescan: false);
    }
  };
  paymentVerificationService.initIfEnabled();

  runApp(InventoryApp(
    db: db,
    repository: repository,
    apiClient: apiClient,
    authStorage: authStorage,
    syncEngine: syncEngine,
    updateService: updateService,
    licenseGate: licenseGate,
    clockService: clockService,
    installIdService: installIdService,
    notificationService: notificationService,
  ));
}

class InventoryApp extends StatefulWidget {
  final AppDatabase db;
  final LedgerRepository repository;
  final ApiClient apiClient;
  final AuthStorage authStorage;
  final SyncEngine syncEngine;
  final AppUpdateService? updateService;
  final LicenseGate? licenseGate;
  final ClockService? clockService;
  final InstallIdService? installIdService;
  final NotificationService? notificationService;

  const InventoryApp({
    super.key,
    required this.db,
    required this.repository,
    required this.apiClient,
    required this.authStorage,
    required this.syncEngine,
    this.updateService,
    this.licenseGate,
    this.clockService,
    this.installIdService,
    this.notificationService,
  });

  static InventoryAppState? of(BuildContext context) {
    return context.findAncestorStateOfType<InventoryAppState>();
  }

  @override
  State<InventoryApp> createState() => InventoryAppState();
}

class InventoryAppState extends State<InventoryApp> {
  bool _isLoading = true;
  bool _firstRunCompleted = true;
  bool _isLocked = false;
  String _localeStr = 'am';
  ThemeMode _themeMode = ThemeMode.system;
  String? _savedPin;

  final _pinInputController = TextEditingController();
  String? _pinError;

  void setThemeMode(ThemeMode mode) {
    setState(() {
      _themeMode = mode;
    });
  }

  void setLocale(String lang) {
    setState(() {
      _localeStr = lang;
    });
  }

  @override
  void initState() {
    super.initState();
    _checkAppEntry();
  }

  Future<void> _checkAppEntry() async {
    final firstRun = await widget.repository.isFirstRunCompleted();
    final lockEnabled = await widget.repository.isAppLockEnabled();
    final pin = await widget.repository.getAppLockPin();
    final lang = await widget.repository.getLanguage();
    final themeStr = await widget.repository.getThemeMode();

    if (widget.clockService != null) {
      await widget.clockService!.init();
    }

    final notifService = widget.notificationService ?? NotificationService.instance;
    if (notifService != null) {
      await notifService.init();
      await notifService.ensurePermissionRequestedOnce();
    }

    if (widget.licenseGate != null) {
      final res = await widget.licenseGate!.reevaluate();
      if (notifService != null) {
        await notifService.checkAndNotifyLicense(res);
      }
    }

    final themeMode = switch (themeStr) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };

    if (mounted) {
      setState(() {
        _firstRunCompleted = firstRun;
        _isLocked = lockEnabled && (pin != null && pin.isNotEmpty);
        _savedPin = pin;
        _localeStr = lang;
        _themeMode = themeMode;
        _isLoading = false;
      });
    }
  }

  void _verifyPin() {
    if (_pinInputController.text == _savedPin) {
      setState(() {
        _isLocked = false;
      });
    } else {
      setState(() {
        _pinError = appL10nByCode(
          _localeStr,
          en: 'Incorrect PIN! Try again',
          am: 'የተሳሳተ ኮድ! እንደገና ይሞክሩ',
          om: 'Koodii dogoggoraa! Irra deebiʼii yaali',
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: _themeMode,
        home: const Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }

    Widget rootWidget;

    if (!_firstRunCompleted) {
      rootWidget = FirstRunScreen(
        repository: widget.repository,
        licenseGate: widget.licenseGate,
        installIdService: widget.installIdService,
        onComplete: () async {
          await _checkAppEntry();
        },
      );
    } else if (_isLocked) {
      rootWidget = Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.lock_rounded, size: 64, color: Color(0xFF0F766E)),
                const SizedBox(height: 16),
                Text(
                  appL10nByCode(
                    _localeStr,
                    en: 'App Locked',
                    am: 'መተግበሪያው ተቆልፏል',
                    om: 'Appichi Cufameera',
                  ),
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  appL10nByCode(
                    _localeStr,
                    en: 'Please enter your 4-digit PIN',
                    am: 'እባክዎ ባለ 4-አሃዝ ኮድዎን ያስገቡ',
                    om: 'Maaloo koodii lakkoofsa 4 galchaa',
                  ),
                  style: const TextStyle(color: Colors.grey),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: 200,
                  child: TextField(
                    controller: _pinInputController,
                    keyboardType: TextInputType.number,
                    obscureText: true,
                    maxLength: 4,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 24, letterSpacing: 8),
                    decoration: InputDecoration(
                      errorText: _pinError,
                      border: const OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _verifyPin(),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _verifyPin,
                  child: Text(
                    appL10nByCode(
                      _localeStr,
                      en: 'Unlock',
                      am: 'ክፈት',
                      om: 'Bani',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      rootWidget = HomeScreen(
        db: widget.db,
        repository: widget.repository,
        apiClient: widget.apiClient,
        authStorage: widget.authStorage,
        syncEngine: widget.syncEngine,
        updateService: widget.updateService,
        licenseGate: widget.licenseGate,
        clockService: widget.clockService,
        installIdService: widget.installIdService,
        notificationService: widget.notificationService,
      );
    }

    final title = appL10nByCode(
      _localeStr,
      en: 'Inventory',
      am: 'ዕቃ ዝርዝር',
      om: 'Qabiinsa Meeshaa',
    );
    return MaterialApp(
      title: title,
      debugShowCheckedModeBanner: false,
      locale: Locale(_localeStr),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        FallbackMaterialLocalizationsDelegate(),
        FallbackCupertinoLocalizationsDelegate(),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: _themeMode,
      home: rootWidget,
    );
  }
}
