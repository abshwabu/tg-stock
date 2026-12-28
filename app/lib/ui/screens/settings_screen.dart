import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../database/app_database.dart';
import '../../main.dart';
import '../../repositories/ledger_repository.dart';
import '../../services/api_client.dart';
import '../../services/auth_storage.dart';
import '../../services/backup_service.dart';
import '../../services/export_service.dart';
import '../../services/integrity_checker.dart';
import '../../services/licensing/install_id_service.dart';
import '../../services/licensing/license_gate.dart';
import '../../services/notification_service.dart';
import '../../services/payment_verification_service.dart';
import '../../services/sync_engine.dart';
import '../../services/user_access_service.dart';
import '../../utils/quantity_formatter.dart';
import '../widgets/warehouse_setup_sheet.dart';
import 'error_log_screen.dart';
import 'license_screen.dart';
import 'pairing_screen.dart';

class SettingsScreen extends StatefulWidget {
  final ApiClient apiClient;
  final AuthStorage authStorage;
  final SyncEngine syncEngine;
  final LedgerRepository repository;
  final AppDatabase db;
  final BackupService? backupService;
  final LocalAuthentication? localAuth;
  final LicenseGate? licenseGate;
  final InstallIdService? installIdService;
  final UserAccessService? userAccessService;

  const SettingsScreen({
    super.key,
    required this.apiClient,
    required this.authStorage,
    required this.syncEngine,
    required this.repository,
    required this.db,
    this.backupService,
    this.localAuth,
    this.licenseGate,
    this.installIdService,
    this.userAccessService,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final BackupService _backupService;
  late final ExportService _exportService;
  late final NotificationService _notificationService;
  late final UserAccessService _accessService;
  bool _ownsAccessService = false;
  UserPermissions _perms = UserPermissions.ownerDefault;

  bool _isLoading = false;

  // Cloud state
  bool _isOnline = false;
  String? _deviceName;
  String? _shopName;
  String _serverUrl = '';

  // Local preferences
  String _language = 'am';
  bool _langOmEnabled = false;
  bool _langAmEnabled = true;
  String _themeMode = 'system';

  String _t({required String en, required String am, required String om}) {
    if (_language == 'om') return om;
    if (_language == 'am') return am;
    return en;
  }
  String _currency = 'ETB';
  bool _useEthiopianCalendar = true;
  String _numberFormat = 'standard';
  int _defaultLowStockMilli = 5000;
  bool _allowNegativeStock = false;
  bool _blockSaleWhenMaterialShort = false;
  bool _vatEnabled = true;

  // Backup state
  int _backupReminderDays = 7;
  int? _lastBackupMs;

  // Notification state
  bool _notificationsEnabled = true;
  bool _lowStockNotifications = true;
  bool _importantNotifications = true;
  bool _dailySummaryEnabled = false;
  String _dailySummaryTime = '20:00';
  bool _dubeReminderEnabled = true;
  String _dubeReminderTime = '09:00';

  // Payment Methods & Dube
  List<String> _paymentMethodsEnabled = ['cash', 'bank', 'wallet', 'dube'];
  int _dubeDefaultDays = 14;
  bool _requireReference = false;
  bool _smsVerificationEnabled = false;
  bool _smsPermissionGranted = false;
  int _indexedBankSmsCount = 0;
  bool _isScanningSms = false;

  // Locations state
  bool _locationsEnabled = false;
  bool _transferRequiresReceipt = false;
  Location? _activeLocation;
  List<Location> _locations = [];

  // Security state
  bool _appLockEnabled = false;
  bool _canUseBiometrics = false;

  // Backup files
  List<File> _localBackups = [];

  @override
  void initState() {
    super.initState();
    _backupService = widget.backupService ?? BackupService(db: widget.db, repository: widget.repository);
    _exportService = ExportService(repository: widget.repository);
    _notificationService = NotificationService.instance ?? NotificationService(repository: widget.repository);
    if (widget.userAccessService != null) {
      _accessService = widget.userAccessService!;
    } else if (UserAccessService.instance != null) {
      _accessService = UserAccessService.instance!;
    } else {
      _accessService = UserAccessService(db: widget.db);
      _ownsAccessService = true;
    }
    _perms = _accessService.current;
    _loadAllSettings();
  }

  @override
  void dispose() {
    if (_ownsAccessService) {
      _accessService.dispose();
    }
    super.dispose();
  }

  Future<void> _loadAllSettings() async {
    setState(() => _isLoading = true);
    final perms = await _accessService.load();

    // Online info
    final online = await widget.authStorage.isOnlineEnabled();
    final device = await widget.authStorage.getDeviceName();
    final shop = await widget.repository.getShopName();
    final url = await widget.authStorage.getServerUrl();

    // Preferences
    final lang = await widget.repository.getLanguage();
    final langOm = await widget.repository.isOromoEnabled();
    final langAm = await widget.repository.isAmharicEnabled();
    final themeMode = await widget.repository.getThemeMode();
    final curr = await widget.repository.getCurrencyLabel();
    final ethCal = await widget.repository.getUseEthiopianCalendar();
    final numFmt = await widget.repository.getNumberFormat();
    final lowStock = await widget.repository.getDefaultLowStockThresholdMilli();
    final allowNeg = await widget.repository.getAllowNegativeStock();
    final blockMatShort = await widget.repository.getBlockSaleWhenMaterialShort();

    // Backups (owner only)
    List<File> backups = [];
    if (perms.isOwner) {
      try {
        backups = await _backupService.listAllBackups().timeout(
          const Duration(milliseconds: 300),
          onTimeout: () => [],
        );
      } catch (_) {}
    }
    final reminderDays = await widget.repository.getBackupReminderDays();
    final lastBackup = await widget.repository.getLastBackupMs();
    final notifs = await widget.repository.isNotificationsEnabled();
    final lowNotifs = await widget.repository.isLowStockNotificationsEnabled();
    final importantNotifs = await widget.repository.isImportantNotificationsEnabled();
    final dailySummary = await widget.repository.isDailySummaryNotificationEnabled();
    final dailyTime = await widget.repository.getDailySummaryTime();
    final dubeReminderEnabled = await widget.repository.isDubeReminderEnabled();

    // Security
    final lockEnabled = await widget.repository.isAppLockEnabled();
    final auth = widget.localAuth ?? LocalAuthentication();
    bool bioSupported = false;
    try {
      bioSupported = await auth.canCheckBiometrics.timeout(
        const Duration(milliseconds: 100),
        onTimeout: () => false,
      );
    } catch (_) {}

    // Locations
    final locEnabled = await widget.repository.getLocationsEnabled();
    final reqReceipt = await widget.repository.getTransferRequiresReceipt();
    final activeLoc = await widget.repository.getActiveLocation();
    final allLocs = await widget.repository.listLocations();

    // Payments & Dube
    final payMethods = await widget.repository.getPaymentMethodsEnabled();
    final dubeDays = await widget.repository.getDubeDefaultDays();
    final reqRef = await widget.repository.getRequirePaymentReference();
    final dubeTime = await widget.repository.getDubeReminderTime();
    final vatEnabled = await widget.repository.getVatEnabled();

    bool smsEnabled = false;
    bool smsPerm = false;
    int smsCount = 0;
    if (perms.isOwner) {
      final payVerifSvc = PaymentVerificationService.instance ??
          PaymentVerificationService(db: widget.db, authStorage: widget.authStorage);
      smsEnabled = await payVerifSvc.isEnabled();
      smsPerm = await payVerifSvc.hasPermission();
      smsCount = await widget.db.countBankSmsRecords();
    }

    if (mounted) {
      setState(() {
        _perms = perms;
        _isOnline = online;
        _deviceName = device;
        _shopName = shop;
        _serverUrl = url;
        _language = lang;
        _langOmEnabled = langOm;
        _langAmEnabled = langAm;
        _themeMode = themeMode;
        _currency = curr;
        _useEthiopianCalendar = ethCal;
        _numberFormat = numFmt;
        _defaultLowStockMilli = lowStock;
        _allowNegativeStock = allowNeg;
        _blockSaleWhenMaterialShort = blockMatShort;
        _vatEnabled = vatEnabled;
        _backupReminderDays = reminderDays;
        _lastBackupMs = lastBackup;
        _notificationsEnabled = notifs;
        _lowStockNotifications = lowNotifs;
        _importantNotifications = importantNotifs;
        _dailySummaryEnabled = dailySummary;
        _dailySummaryTime = dailyTime;
        _dubeReminderEnabled = dubeReminderEnabled;
        _paymentMethodsEnabled = payMethods;
        _dubeDefaultDays = dubeDays;
        _requireReference = reqRef;
        _smsVerificationEnabled = smsEnabled;
        _smsPermissionGranted = smsPerm;
        _indexedBankSmsCount = smsCount;
        _dubeReminderTime = dubeTime;
        _locationsEnabled = locEnabled;
        _transferRequiresReceipt = reqReceipt;
        _activeLocation = activeLoc;
        _locations = allLocs;
        _appLockEnabled = lockEnabled;
        _canUseBiometrics = bioSupported;
        _localBackups = backups;
        _isLoading = false;
      });
    }
  }

  Future<void> _runDataCheck() async {
    final report = await IntegrityChecker(widget.db).run();
    if (!mounted) return;
    final isAm = _language == 'am';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(children: [
          Icon(report.isClean ? Icons.verified_outlined : Icons.warning_amber_rounded,
              color: report.isClean ? Colors.green : Colors.orange),
          const SizedBox(width: 8),
          Text(isAm ? 'የውሂብ ምርመራ' : 'Data check'),
        ]),
        content: SingleChildScrollView(child: SelectableText(report.text)),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: report.text));
              if (ctx.mounted) Navigator.of(ctx).pop();
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Data check copied.')));
            },
            child: Text(isAm ? 'ሪፖርት ቅዳ' : 'Copy report'),
          ),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('OK')),
        ],
      ),
    );
  }

  // --- Shop & Regional Dialogs ---

  Future<void> _toggleNotifications(bool val) async {
    final isAm = _language == 'am';
    if (val) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.notifications_active_outlined, size: 40, color: Color(0xFF0F766E)),
          title: Text(isAm ? 'ማሳወቂያዎችን ያብሩ' : 'Enable Shop Alerts'),
          content: Text(
            isAm
                ? 'ዕቃዎች ሲያልቁ እና የደንበኞች የዱቤ መክፈያ ቀን ሲደርስ መተግበሪያው በስልክዎ ላይ ጠቃሚ ማሳሰቢያዎችን እንዲልክልዎ ይፈቅዳሉ?'
                : 'Inventory will send you local alerts when items run low on stock and when customer credit (Dube) payments become due.',
            style: const TextStyle(height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(isAm ? 'አሁን አይደለም' : 'Not Now'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(isAm ? 'ፈቅጃለሁ' : 'Enable'),
            ),
          ],
        ),
      );

      if (proceed != true) return;
      await _notificationService.requestPermission();
    }

    await widget.repository.setNotificationsEnabled(val);
    await _loadAllSettings();
  }

  Future<void> _openLegalUrl(String url, String title) async {
    final uri = Uri.parse(url);
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else {
        _showFallbackLegalDialog(title, url);
      }
    } catch (_) {
      _showFallbackLegalDialog(title, url);
    }
  }

  void _showFallbackLegalDialog(String title, String url) {
    final isAm = _language == 'am';
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(
          isAm
              ? 'ይህን ገጽ በአሳሽዎ ውስጥ መክፈት ይችላሉ፡\n$url\n\nዕቃ ዝርዝር የተጠቃሚዎችን የግል ዳታ አይሰበስብም፤ ሁሉም ዳታ በስልክዎ ላይ ይቀመጣል።'
              : 'You can visit this page in your browser:\n$url\n\nInventory operates strictly offline-first and does not sell or distribute personal data.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  void _shareApp() {
    final isAm = _language == 'am';
    SharePlus.instance.share(
      ShareParams(
        text: isAm
            ? 'ዕቃ ዝርዝር - ለኢትዮጵያ ሱቆች የተዘጋጀ ፈጣን የሽያጭ እና የዕቃ መቆጣጠሪያ መተግበሪያ! https://stock.yenesuq.com'
            : 'Inventory - Offline-first inventory & POS app for Ethiopian retail shops! https://stock.yenesuq.com',
        subject: 'Inventory App for Ethiopian Retailers',
      ),
    );
  }

  Future<void> _editShopName() async {
    final isAm = _language == 'am';
    final ctrl = TextEditingController(text: _shopName);
    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isAm ? 'የሱቅ ስም' : 'Shop Name'),
        content: TextField(
          controller: ctrl,
          decoration: InputDecoration(labelText: isAm ? 'የሱቅ ስም' : 'Shop Name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(isAm ? 'ይቅር' : 'Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text(isAm ? 'አስቀምጥ' : 'Save'),
          ),
        ],
      ),
    );

    if (newName != null && newName.isNotEmpty) {
      await widget.repository.setShopName(newName);
      await _loadAllSettings();
    }
  }

  Future<void> _editCurrency() async {
    final isAm = _language == 'am';
    final ctrl = TextEditingController(text: _currency);
    final newCurr = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isAm ? 'የገንዘብ ምልክት' : 'Currency Label'),
        content: TextField(
          controller: ctrl,
          decoration: InputDecoration(
            labelText: isAm ? 'የገንዘብ ምልክት (ምሳሌ፡ ETB, ብር, USD)' : 'Currency Label (e.g. ETB, Birr, USD)',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(isAm ? 'ይቅር' : 'Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text(isAm ? 'አስቀምጥ' : 'Save'),
          ),
        ],
      ),
    );

    if (newCurr != null && newCurr.isNotEmpty) {
      await widget.repository.setCurrencyLabel(newCurr);
      await _loadAllSettings();
    }
  }

  Future<void> _editDefaultLowStock() async {
    final isAm = _language == 'am';
    final ctrl = TextEditingController(text: QuantityFormatter.formatDisplay(_defaultLowStockMilli));
    final newLimit = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isAm ? 'ነባሪ ዝቅተኛ ስቶክ' : 'Default Low Stock Threshold'),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: isAm ? 'ዝቅተኛ መጠን' : 'Quantity threshold'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (newLimit != null && newLimit.isNotEmpty) {
      final milli = QuantityFormatter.parseQty(newLimit);
      if (milli > 0) {
        await widget.repository.setDefaultLowStockThresholdMilli(milli);
        await _loadAllSettings();
      }
    }
  }

  // --- Warehouse & Locations ---

  Future<void> _pickActiveDeviceLocation() async {
    final isAm = _language == 'am';
    final selected = await showModalBottomSheet<Location>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  isAm ? 'የመሳሪያው የስራ ቦታ' : 'Active Device Location',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ),
              const Divider(height: 1),
              ..._locations.map((loc) {
                final isSelected = loc.id == _activeLocation?.id;
                return ListTile(
                  leading: Icon(
                    loc.kind == 'warehouse' ? Icons.warehouse_rounded : Icons.storefront_rounded,
                    color: isSelected ? const Color(0xFF0F766E) : Theme.of(ctx).colorScheme.onSurfaceVariant,
                  ),
                  title: Text(loc.name, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
                  trailing: isSelected ? const Icon(Icons.check, color: Color(0xFF0F766E)) : null,
                  onTap: () => Navigator.of(ctx).pop(loc),
                );
              }),
            ],
          ),
        );
      },
    );

    if (selected != null) {
      await widget.repository.setActiveLocationId(selected.id);
      await _loadAllSettings();
    }
  }

  Future<void> _disableWarehouseAndStore() async {
    final isAm = _language == 'am';
    final check = await widget.repository.canDisableLocations();
    if (!check.canDisable) {
      if (mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(isAm ? '⚠️ መጋዘን እና ሱቅን ማጥፋት አይቻልም' : '⚠️ Cannot Turn Off Warehouse & Store'),
            content: Text(
              check.reason ??
                  (isAm
                      ? 'ስቶክ በተለያዩ ቦታዎች ይገኛል። መጋዘን እና ሱቅን ከማጥፋትዎ በፊት ሁሉም ስቶክ ወደ አንድ ቦታ መዛወር አለበት።'
                      : 'Stock exists in multiple locations. All stock must be transferred into one location before turning off warehouse & store.'),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(isAm ? 'እሺ' : 'OK'),
              ),
            ],
          ),
        );
      }
      return;
    }

    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isAm ? 'መጋዘን እና ሱቅ ይጠፋ?' : 'Turn Off Warehouse & Store?'),
        content: Text(
          isAm
              ? 'ይህ እርምጃ ስቶክን ወደ አንድ ቦታ ያጠቃልላል እና የመጋዘን ገጾችን ይደብቃል።\n\nእርግጠኛ ነዎት?'
              : 'This will consolidate inventory into a single place and hide warehouse features.\n\nAre you sure you want to proceed?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(isAm ? 'ይቅር' : 'Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(isAm ? 'አጥፋ' : 'Turn Off'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await widget.repository.disableWarehouseAndStore();
      await _loadAllSettings();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Warehouse & Store turned off.')),
        );
      }
    }
  }

  // --- Notifications Configuration ---

  Future<void> _pickDailySummaryTime() async {
    final parts = _dailySummaryTime.split(':');
    final initialTime = TimeOfDay(
      hour: int.tryParse(parts[0]) ?? 20,
      minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0,
    );

    final picked = await showTimePicker(
      context: context,
      initialTime: initialTime,
    );

    if (picked != null) {
      final formatted = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
      await widget.repository.setDailySummaryTime(formatted);
      if (_dailySummaryEnabled) {
        await _notificationService.scheduleDailySummary(enabled: true, timeStr: formatted);
      }
      await _loadAllSettings();
    }
  }

  // --- Security & PIN Lock ---

  Future<void> _toggleAppLock(bool enable) async {
    if (enable) {
      final pinCtrl = TextEditingController();
      final pin = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Set 4-Digit Security PIN'),
          content: TextField(
            controller: pinCtrl,
            keyboardType: TextInputType.number,
            maxLength: 4,
            obscureText: true,
            decoration: const InputDecoration(
              hintText: '4-digit PIN',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (pinCtrl.text.trim().length == 4) {
                  Navigator.of(ctx).pop(pinCtrl.text.trim());
                }
              },
              child: const Text('Enable PIN'),
            ),
          ],
        ),
      );

      if (pin != null) {
        await widget.repository.setAppLockPin(pin);
        await widget.repository.setAppLockEnabled(true);
        await _loadAllSettings();
      }
    } else {
      await widget.repository.setAppLockEnabled(false);
      await _loadAllSettings();
    }
  }

  Future<void> _changePin() async {
    final pinCtrl = TextEditingController();
    final isAm = _language == 'am';
    final pin = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isAm ? 'አዲስ ባለ 4 አሃዝ ፒን ያስገቡ' : 'Change 4-Digit Security PIN'),
        content: TextField(
          controller: pinCtrl,
          keyboardType: TextInputType.number,
          maxLength: 4,
          obscureText: true,
          decoration: InputDecoration(
            hintText: isAm ? 'ባለ 4 አሃዝ ፒን' : '4-digit PIN',
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(isAm ? 'ይቅር' : 'Cancel')),
          FilledButton(
            onPressed: () {
              if (pinCtrl.text.trim().length == 4) {
                Navigator.of(ctx).pop(pinCtrl.text.trim());
              }
            },
            child: Text(isAm ? 'ቀይር' : 'Change PIN'),
          ),
        ],
      ),
    );

    if (pin != null) {
      await widget.repository.setAppLockPin(pin);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(isAm ? 'የደህንነት ፒን ተቀይሯል' : 'Security PIN changed successfully')),
        );
      }
    }
  }

  Future<void> _pickBackupReminderDays() async {
    final isAm = _language == 'am';
    final days = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(isAm ? 'የባካፕ ማሳሰቢያ ድግግሞሽ' : 'Backup Reminder Frequency'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(3),
            child: Text(isAm ? 'በየ 3 ቀኑ' : 'Every 3 days'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(7),
            child: Text(isAm ? 'በየሳምንቱ' : 'Weekly (7 days)'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(14),
            child: Text(isAm ? 'በየ 14 ቀኑ' : 'Every 14 days'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(30),
            child: Text(isAm ? 'በየወሩ' : 'Monthly (30 days)'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(0),
            child: Text(isAm ? 'ፈጽሞ አታስታውሰኝ' : 'Never (Off)'),
          ),
        ],
      ),
    );

    if (days != null) {
      await widget.repository.setBackupReminderDays(days);
      await _loadAllSettings();
    }
  }

  Future<void> _pickNumberFormat() async {
    final isAm = _language == 'am';
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(isAm ? 'የቁጥሮች አቀራረብ' : 'Number Format'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop('standard'),
            child: const Text('Standard (1,234.50)'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop('space'),
            child: const Text('Space separator (1 234.50)'),
          ),
        ],
      ),
    );

    if (choice != null) {
      await widget.repository.setNumberFormat(choice);
      await _loadAllSettings();
    }
  }

  void _showSupportDialog() {
    final isAm = _language == 'am';
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.support_agent_rounded, size: 40, color: Color(0xFF0F766E)),
        title: Text(isAm ? 'እርዳታ እና ድጋፍ' : 'Support & Help'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isAm
                  ? 'ጥያቄ ወይም እርዳታ ሲያስፈልግዎት በሚከተሉት አድራሻዎች ያግኙን፡'
                  : 'For questions, feedback, or support, reach out to our team:',
              style: const TextStyle(fontSize: 14),
            ),
            const SizedBox(height: 16),
            const ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.email_outlined, color: Color(0xFF0F766E)),
              title: Text('support@yenesuq.com'),
              subtitle: Text('Email Support'),
            ),
            const ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.send_rounded, color: Colors.blue),
              title: Text('@yenesuq_support'),
              subtitle: Text('Telegram Support Channel'),
            ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  // --- CSV Exports ---

  Future<void> _exportProductsCsv() async {
    setState(() => _isLoading = true);
    try {
      final file = await _exportService.exportProductsCsv();
      await _exportService.shareFile(file, subject: 'Products Catalog Export');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _exportSalesCsv() async {
    setState(() => _isLoading = true);
    try {
      final file = await _exportService.exportSalesCsv();
      await _exportService.shareFile(file, subject: 'Sales Ledger Export');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _exportMovementsCsv() async {
    setState(() => _isLoading = true);
    try {
      final file = await _exportService.exportMovementsCsv();
      await _exportService.shareFile(file, subject: 'Movements History Export');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // --- Database Backup & Restore ---

  Future<void> _createAndShareBackup() async {
    setState(() => _isLoading = true);
    try {
      final file = await _backupService.createBackupFile();
      await _backupService.shareBackup(file);
      await _loadAllSettings();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Backup failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _promptRestoreBackup(File file) async {
    final valid = await _backupService.validateBackupFile(file);
    if (!valid) {
      if (mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('❌ Invalid Backup File'),
            content: const Text(
              'The selected file is not a valid SQLite database or does not contain required Inventory tables. Restoration aborted.',
            ),
            actions: [
              FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('OK')),
            ],
          ),
        );
      }
      return;
    }

    if (!mounted) return;

    final isAm = _language == 'am';
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isAm ? '⚠️ ዳታቤዙ በባካፑ ይተካ?' : '⚠️ OVERWRITE DATABASE?'),
        content: Text(
          isAm
              ? 'ይህን ባካፕ (${p.basename(file.path)}) መመለስ አሁን ያለውን የዕቃዎች ዝርዝር፣ ሽያጮች እና እንቅስቃሴዎች በባካፑ ዳታ ይተካል።\n\nይህ ድርጊት ወደ ኋላ አይመለስም። መቀጠል ይፈልጋሉ?'
              : 'Restoring this backup (${p.basename(file.path)}) will replace your current local catalog, sales, and movement records with the data from this backup.\n\nThis cannot be undone. Are you sure you wish to continue?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(isAm ? 'ይቅር' : 'Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade900),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(isAm ? 'አዎ፣ በባካፑ ተካ' : 'Yes, Overwrite & Restore'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      setState(() => _isLoading = true);
      try {
        await _backupService.restoreBackup(file, skipValidation: true);
        await _loadAllSettings();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: Colors.green,
              content: Text(
                isAm
                    ? 'ዳታቤዙ በተሳካ ሁኔታ ተመልሷል!'
                    : 'Database successfully restored!',
              ),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(isAm ? 'ባካፕ መመለስ አልተሳካም: $e' : 'Restore failed: $e')),
          );
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    }
  }

  // --- Cloud & Sync Actions (Preserved) ---

  Future<void> _goOfflineAgain() async {
    final isAm = _language == 'am';
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isAm ? 'ወደ ኦፍላይን ይመለስ?' : 'Go Offline Again?'),
        content: Text(
          isAm
              ? 'የደመና (ክላውድ) ማመሳሰል ይቆማል። ሁሉም ዕቃዎችዎ፣ ስቶክ እና ሽያጮች በዚህ ስልክ ላይ ሳይነኩ በሰላም ይቀመጣሉ።'
              : 'Cloud sync will stop. All your products, stock counts, and sales remain completely safe on this phone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(isAm ? 'ይቅር' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(isAm ? 'ኦፍላይን ሁን' : 'Go Offline')),
        ],
      ),
    );

    if (confirm == true) {
      widget.syncEngine.stopPeriodicSync();
      await widget.authStorage.setOnlineEnabled(false);
      widget.syncEngine.stateNotifier.value = widget.syncEngine.state.copyWith(
        status: SyncStatus.offline,
      );
      await _loadAllSettings();
    }
  }

  Future<void> _deleteOnlineData() async {
    final step1 = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('⚠️ Delete Online Data?'),
        content: const Text(
          'This will permanently delete your online shop data on the server, including Telegram bot connection.\n\nLocal data on this phone is NOT affected.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );

    if (step1 != true || !mounted) return;

    setState(() => _isLoading = true);
    try {
      final token = await widget.authStorage.getDeviceToken();
      final serverUrl = await widget.authStorage.getServerUrl();

      if (token != null) {
        await widget.apiClient.deleteShopOnline(serverUrl: serverUrl, deviceToken: token);
      }

      widget.syncEngine.stopPeriodicSync();
      await widget.authStorage.clearDeviceToken();
      await widget.authStorage.setOnlineEnabled(false);
      widget.syncEngine.stateNotifier.value = widget.syncEngine.state.copyWith(status: SyncStatus.offline);

      await _loadAllSettings();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Delete failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAm = _language == 'am';

    return Scaffold(
      appBar: AppBar(
        title: Text(isAm ? 'ቅንብሮች' : 'Settings'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // Staff / Cashier limited account card
                if (!_perms.isOwner) ...[
                  _buildSectionHeader(_t(en: 'Account & Role', am: 'መለያ እና ሚና', om: 'Herrega fi Gahee')),
                  Card(
                    key: const Key('staff_account_card'),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.badge_outlined, color: Color(0xFF0F766E), size: 28),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _perms.userName?.isNotEmpty == true
                                          ? _perms.userName!
                                          : _perms.roleLabel(langCode: _language),
                                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                                    ),
                                    Text(
                                      '${_perms.roleLabel(langCode: _language)}${_shopName != null ? ' • $_shopName' : ''}',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            isAm
                                ? 'የሱቅ ቅንብሮች በባለቤቱ ብቻ ይቀየራሉ። እዚህ የግል ስልክዎን ቋንቋ፣ ገጽታ እና የመቆለፊያ ቅንብር መቀየር ይችላሉ።'
                                : 'Shop settings are managed by the owner. You can customize language, display, and app lock for this device.',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (_isOnline) ...[
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                              onPressed: () async {
                                try {
                                  await widget.syncEngine.syncUserProfile();
                                  await widget.syncEngine.syncNow();
                                  await _loadAllSettings();
                                  if (mounted) {
                                    ScaffoldMessenger.of(this.context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          isAm ? 'ፍቃዶች እና ዳታ ተዘምነዋል' : 'Permissions and sync refreshed',
                                        ),
                                      ),
                                    );
                                  }
                                } catch (e) {
                                  if (mounted) {
                                    ScaffoldMessenger.of(this.context).showSnackBar(
                                      SnackBar(content: Text(e.toString())),
                                    );
                                  }
                                }
                              },
                              icon: const Icon(Icons.sync_rounded),
                              label: Text(
                                isAm ? 'ፍቃዶችን አድስ እና አመሳስል' : 'Refresh Permissions & Sync',
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                ],

                // ==========================================
                // 1. SHOP (Owner only)
                // ==========================================
                if (_perms.isOwner) ...[
                _buildSectionHeader(_t(en: '1. Shop Info', am: '1. የሱቅ መረጃ', om: '1. Odeeffannoo Suuqii')),
                Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.storefront_outlined),
                        title: Text(isAm ? 'የሱቅ ስም' : 'Shop Name'),
                        subtitle: Text(_shopName ?? (isAm ? 'የኔ ሱቅ' : 'Inventory')),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _editShopName,
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.monetization_on_outlined),
                        title: Text(isAm ? 'የገንዘብ ምልክት' : 'Currency Label'),
                        subtitle: Text(_currency),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _editCurrency,
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.remove_circle_outline),
                        title: Text(isAm ? 'ከዜሮ በታች ሽያጭ ፍቀድ' : 'Allow Negative Stock'),
                        subtitle: Text(
                          isAm
                              ? 'ስቶክ ባዶ ቢሆንም ሽያጭ እንዲመዘገብ ይፈቅዳል'
                              : 'Permit sales even if inventory drops below zero',
                        ),
                        value: _allowNegativeStock,
                        onChanged: (val) async {
                          await widget.repository.setAllowNegativeStock(val);
                          await _loadAllSettings();
                        },
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.inventory_2_outlined),
                        title: Text(isAm ? 'ጥሬ ዕቃ ሲያጥር ሽያጭ ከልክል' : 'Block sale when materials short'),
                        subtitle: Text(
                          isAm
                              ? 'የተመረተ ዕቃ ጥሬ ዕቃ ከሌለው እንዳይሸጥ ያግዳል'
                              : 'Prevent selling consumables if raw material stock is insufficient',
                        ),
                        value: _blockSaleWhenMaterialShort,
                        onChanged: (val) async {
                          await widget.repository.setBlockSaleWhenMaterialShort(val);
                          await _loadAllSettings();
                        },
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.percent_rounded),
                        title: Text(
                          _t(
                            en: 'Enable VAT (15%)',
                            am: 'ቫት (15%) ተጠቀም',
                            om: 'VAT (15%) Fayyadami',
                          ),
                        ),
                        subtitle: Text(
                          _t(
                            en: 'Show Has VAT option when creating products and track VAT separately in reports',
                            am: 'ዕቃ ሲመዘገብ የቫት አማራጭ ያሳያል እና ቫትን ለብቻው ይመዘግባል',
                            om: 'Yeroo meeshaa galchitan filannoo VAT agarsiisa',
                          ),
                        ),
                        value: _vatEnabled,
                        onChanged: (val) async {
                          await widget.repository.setVatEnabled(val);
                          await _loadAllSettings();
                        },
                      ),
                      const Divider(height: 1),
                      if (!_locationsEnabled) ...[
                        ListTile(
                          leading: const Icon(Icons.warehouse_outlined, color: Color(0xFF0F766E)),
                          title: Text(isAm ? 'መጋዘን እና ሱቅ ተጠቀም' : 'Use Warehouse & Store'),
                          subtitle: Text(
                            isAm
                                ? 'ስቶክን በሱቅ እና በመጋዘን መካከል መክፈል እና ማዛወር'
                                : 'Separate stock between store front and warehouse, with transfers',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => showWarehouseSetupSheet(
                            context,
                            repository: widget.repository,
                            onComplete: _loadAllSettings,
                          ),
                        ),
                      ] else ...[
                        ListTile(
                          leading: const Icon(Icons.storefront_outlined, color: Color(0xFF0F766E)),
                          title: Text(isAm ? 'የዚህ ስልክ ነባሪ የስራ ቦታ' : 'Active Device Location'),
                          subtitle: Text(_activeLocation?.name ?? (isAm ? 'ሱቅ' : 'Store')),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _pickActiveDeviceLocation,
                        ),
                        const Divider(height: 1),
                        SwitchListTile(
                          secondary: const Icon(Icons.receipt_long_outlined),
                          title: Text(isAm ? 'የዝውውር ደረሰኝ ማረጋገጫ' : 'Transfers Require Receipt'),
                          subtitle: Text(
                            isAm
                                ? 'ላኪው ሲልክ ተቀባዩ ቆጥሮ ካላረጋገጠ ስቶክ አይዛወርም'
                                : 'Sender dispatches; receiver must verify and confirm received quantity',
                          ),
                          value: _transferRequiresReceipt,
                          onChanged: (val) async {
                            await widget.repository.setTransferRequiresReceipt(val);
                            await _loadAllSettings();
                          },
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.power_settings_new_rounded, color: Colors.red),
                          title: Text(
                            isAm ? 'መጋዘን እና ሱቅ አጥፋ' : 'Turn off Warehouse & Store',
                            style: const TextStyle(color: Colors.red),
                          ),
                          subtitle: Text(
                            isAm
                                ? 'የሚፈቀደው ሁሉም ስቶክ ወደ አንድ ቦታ ሲጠቃለል ብቻ ነው'
                                : 'Allowed only if all stock sits in a single location',
                          ),
                          onTap: _disableWarehouseAndStore,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                ],

                // ==========================================
                // 2. LANGUAGE & DISPLAY
                // ==========================================
                _buildSectionHeader(
                  _perms.isOwner
                      ? _t(en: '2. Language & Display', am: '2. ቋንቋ እና ገጽታ', om: "2. Afaan fi Mul'ata")
                      : _t(en: 'Language & Display', am: 'ቋንቋ እና ገጽታ', om: "Afaan fi Mul'ata"),
                ),
                Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.language_outlined),
                        title: Text(_t(en: 'Active Language', am: 'የመተግበሪያ ቋንቋ', om: 'Afaan Hojiirra Jiru')),
                        subtitle: Text(
                          _language == 'om'
                              ? 'Afaan Oromoo'
                              : (_language == 'am' ? 'አማርኛ' : 'English'),
                        ),
                        trailing: SegmentedButton<String>(
                          segments: [
                            if (_langAmEnabled)
                              const ButtonSegment(value: 'am', label: Text('አማ')),
                            if (_langOmEnabled)
                              const ButtonSegment(value: 'om', label: Text('ORO')),
                            const ButtonSegment(value: 'en', label: Text('EN')),
                          ],
                          selected: {_language},
                          onSelectionChanged: (set) async {
                            final val = set.first;
                            await widget.repository.setLanguage(val);
                            if (context.mounted) {
                              InventoryApp.of(context)?.setLocale(val);
                            }
                            await _loadAllSettings();
                          },
                        ),
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.translate_rounded),
                        title: Text(_t(en: 'Enable Afaan Oromoo', am: 'አፋን ኦሮሞን አብራ', om: 'Afaan Oromoo Eeyyami')),
                        subtitle: Text(_t(
                          en: 'Add Afaan Oromoo to available languages',
                          am: 'አፋን ኦሮሞን ወደ አማራጭ ቋንቋዎች ዝርዝር ያክሉ',
                          om: 'Afaan Oromoo filannoowwan afaanii keessatti dabalii',
                        )),
                        value: _langOmEnabled,
                        onChanged: (val) async {
                          await widget.repository.setOromoEnabled(val);
                          if (!val && _language == 'om') {
                            final nextLang = _langAmEnabled ? 'am' : 'en';
                            await widget.repository.setLanguage(nextLang);
                            if (context.mounted) {
                              InventoryApp.of(context)?.setLocale(nextLang);
                            }
                          }
                          await _loadAllSettings();
                        },
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.g_translate_outlined),
                        title: Text(_t(en: 'Enable Amharic', am: 'አማርኛን አብራ', om: 'Afaan Amaaraa Eeyyami')),
                        subtitle: Text(_t(
                          en: 'Include Amharic in available languages',
                          am: 'አማርኛን ወደ አማራጭ ቋንቋዎች ዝርዝር ያክሉ',
                          om: 'Afaan Amaaraa filannoowwan afaanii keessatti dabalii',
                        )),
                        value: _langAmEnabled,
                        onChanged: (val) async {
                          await widget.repository.setAmharicEnabled(val);
                          if (!val && _language == 'am') {
                            final nextLang = _langOmEnabled ? 'om' : 'en';
                            await widget.repository.setLanguage(nextLang);
                            if (context.mounted) {
                              InventoryApp.of(context)?.setLocale(nextLang);
                            }
                          }
                          await _loadAllSettings();
                        },
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.palette_outlined),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _t(en: 'Appearance', am: 'የመተግበሪያ ገጽታ', om: 'Bifa Appichaa'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        _themeMode == 'light'
                                            ? _t(en: 'Light', am: 'ብርሃን', om: 'Ifa')
                                            : _themeMode == 'dark'
                                                ? _t(en: 'Dark', am: 'ጨለማ', om: 'Dukkana')
                                                : _t(en: 'System', am: 'የስልክ ስርዓት', om: 'Sirna Bilbilaa'),
                                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: SegmentedButton<String>(
                                segments: [
                                  ButtonSegment(value: 'system', icon: const Icon(Icons.brightness_auto, size: 16), label: Text(_t(en: 'Auto', am: 'ስርዓት', om: 'Ofumaan'))),
                                  ButtonSegment(value: 'light', icon: const Icon(Icons.light_mode, size: 16), label: Text(_t(en: 'Light', am: 'ብርሃን', om: 'Ifa'))),
                                  ButtonSegment(value: 'dark', icon: const Icon(Icons.dark_mode, size: 16), label: Text(_t(en: 'Dark', am: 'ጨለማ', om: 'Dukkana'))),
                                ],
                                selected: {_themeMode},
                                onSelectionChanged: (set) async {
                                  final val = set.first;
                                  await widget.repository.setThemeMode(val);
                                  final tm = switch (val) {
                                    'light' => ThemeMode.light,
                                    'dark' => ThemeMode.dark,
                                    _ => ThemeMode.system,
                                  };
                                  if (context.mounted) {
                                    InventoryApp.of(context)?.setThemeMode(tm);
                                  }
                                  await _loadAllSettings();
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.calendar_month_outlined),
                        title: Text(isAm ? 'የኢትዮጵያ ዘመን አቆጣጠር' : 'Ethiopian Calendar'),
                        subtitle: Text(
                          isAm
                              ? 'ቀኖችን በኢትዮጵያ ዘመን አቆጣጠር (ዓ.ም) አሳይ'
                              : 'Show dates using Ethiopian calendar',
                        ),
                        value: _useEthiopianCalendar,
                        onChanged: (val) async {
                          await widget.repository.setUseEthiopianCalendar(val);
                          await _loadAllSettings();
                        },
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.pin_outlined),
                        title: Text(isAm ? 'የቁጥሮች አቀራረብ' : 'Number Format'),
                        subtitle: Text(_numberFormat == 'space' ? '1 234.50' : 'Standard (1,234.50)'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _pickNumberFormat,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // ==========================================
                // 3. PAYMENTS (Owner only)
                // ==========================================
                if (_perms.isOwner) ...[
                _buildSectionHeader(_t(en: '3. Payments & Dube', am: '3. ክፍያዎች እና ዱቤ', om: '3. Kaffaltiiwwan fi Liqii')),
                Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.payment_outlined),
                        title: Text(isAm ? 'የተፈቀዱ የክፍያ ዘዴዎች' : 'Enabled Payment Methods'),
                        subtitle: Text(_paymentMethodsEnabled.map((m) => m.toUpperCase()).join(', ')),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _showPaymentMethodsDialog,
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.calendar_today_outlined),
                        title: Text(isAm ? 'ነባሪ የዱቤ መክፈያ ቀናት' : 'Default Dube Days'),
                        subtitle: Text('$_dubeDefaultDays ${isAm ? 'ቀናት' : 'days'}'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _pickDubeDefaultDays,
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.tag_outlined),
                        title: Text(isAm ? 'የግብይት መለያ ቁጥር ግዴታ አድርግ' : 'Require Payment Reference'),
                        subtitle: Text(
                          isAm
                              ? 'ለባንክ እና ዋሌት ክፍያዎች የደረሰኝ/ትራንዛክሽን ቁጥር መጠየቅ'
                              : 'Require transaction reference for Bank and Wallet payments',
                        ),
                        value: _requireReference,
                        onChanged: (val) async {
                          await widget.repository.setRequirePaymentReference(val);
                          await _loadAllSettings();
                        },
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.verified_outlined),
                        title: Text(
                          isAm
                              ? 'የባንክ ኤስኤምኤስ ክፍያ ማረጋገጫ (ኦፍላይን)'
                              : 'SMS Payment Verification (Offline)',
                        ),
                        subtitle: Text(
                          isAm
                              ? 'የባንክ/ዋሌት ኤስኤምኤስ በስልክዎ ላይ በራስ-ሰር አንብቦ መለያ ቁጥር፣ መጠን እና ቀን ያረጋግጣል። ውጤቱ ብቻ ለሠራተኛ ስልክ ይላካል።'
                              : 'Parses bank & wallet SMS offline on this phone by ref, amount & date. Sends only Verified/Unverified status to employee devices.',
                        ),
                        value: _smsVerificationEnabled,
                        onChanged: (val) async {
                          final svc = PaymentVerificationService.instance ??
                              PaymentVerificationService(
                                db: widget.db,
                                authStorage: widget.authStorage,
                                onOutboxQueued: () => widget.syncEngine.notifyLocalMutation(),
                              );
                          if (val) {
                            final granted = await svc.enableWithPermission();
                            if (!granted && mounted) {
                              ScaffoldMessenger.of(this.context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    isAm
                                        ? 'የኤስኤምኤስ ፍቃድ አልተሰጠም።'
                                        : 'SMS permission was not granted.',
                                  ),
                                ),
                              );
                            }
                          } else {
                            await svc.setEnabled(false);
                          }
                          await _loadAllSettings();
                        },
                      ),
                      if (_smsVerificationEnabled) ...[
                        const Divider(height: 1),
                        ListTile(
                          leading: Icon(
                            _smsPermissionGranted ? Icons.mark_email_read_outlined : Icons.warning_amber_rounded,
                            color: _smsPermissionGranted ? Colors.green : Colors.orange,
                          ),
                          title: Text(
                            isAm ? 'ኤስኤምኤስ አሁን ፈትሽ' : 'Scan & Verify SMS Now',
                          ),
                          subtitle: Text(
                            _smsPermissionGranted
                                ? (isAm
                                    ? 'የተመዘገቡ የባንክ ኤስኤምኤሶች: $_indexedBankSmsCount (በስልክ ላይ ብቻ)'
                                    : 'Indexed bank SMS: $_indexedBankSmsCount (stored locally only)')
                                : (isAm
                                    ? 'የኤስኤምኤስ ፍቃድ አልተሰጠም — ለመፍቀድ ይጫኑ'
                                    : 'SMS permission missing — tap to grant'),
                          ),
                          trailing: _isScanningSms
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.refresh),
                          onTap: _isScanningSms
                              ? null
                              : () async {
                                  setState(() => _isScanningSms = true);
                                  try {
                                    final svc = PaymentVerificationService.instance ??
                                        PaymentVerificationService(
                                          db: widget.db,
                                          authStorage: widget.authStorage,
                                          onOutboxQueued: () => widget.syncEngine.notifyLocalMutation(),
                                        );
                                    if (!await svc.hasPermission()) {
                                      await svc.enableWithPermission();
                                    } else {
                                      final res = await svc.scanInboxAndVerify(fullRescan: true);
                                      if (mounted) {
                                        ScaffoldMessenger.of(this.context).showSnackBar(
                                          SnackBar(
                                            backgroundColor: res.newlyVerified > 0 ? Colors.green : null,
                                            content: Text(
                                              isAm
                                                  ? 'የተፈተሹ ኤስኤምኤስ: ${res.smsParsed} • የተረጋገጡ: ${res.newlyVerified}'
                                                  : 'Parsed ${res.smsParsed} bank SMS • Verified ${res.newlyVerified} payment(s)',
                                            ),
                                          ),
                                        );
                                      }
                                    }
                                    await _loadAllSettings();
                                  } finally {
                                    if (mounted) setState(() => _isScanningSms = false);
                                  }
                                },
                        ),
                      ],
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.star_outline),
                        title: Text(isAm ? 'ተመራጭ ባንኮች እና ዋሌቶች' : 'Favorite Banks & Wallets'),
                        subtitle: Text(
                          isAm
                              ? 'በሽያጭ ወቅት በፍጥነት እንዲገኙ የተመረጡ አቅራቢዎች'
                              : 'Configure star favorites for quick selection during checkout',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _manageFavoriteProviders,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // ==========================================
                // 4. ALERTS
                // ==========================================
                _buildSectionHeader(_t(en: '4. Alerts', am: '4. ማሳሰቢያዎች', om: '4. Akeekkachiisa')),
                Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: Column(
                    children: [
                      SwitchListTile(
                        secondary: const Icon(Icons.notifications_active_outlined),
                        title: Text(isAm ? 'ማሳወቂያዎችን ፍቀድ' : 'Enable Alerts'),
                        subtitle: Text(
                          isAm
                              ? 'በስልክዎ ላይ የሚመጡ የአካባቢ ማሳሰቢያዎች'
                              : 'Local push alerts for low stock and due credit',
                        ),
                        value: _notificationsEnabled,
                        onChanged: _toggleNotifications,
                      ),
                      if (_notificationsEnabled) ...[
                        const Divider(height: 1),
                        SwitchListTile(
                          secondary: const Icon(Icons.warning_amber_rounded, color: Colors.amber),
                          title: Text(isAm ? 'የዝቅተኛ ስቶክ ማንቂያ' : 'Low Stock Alerts'),
                          subtitle: Text(
                            isAm
                                ? 'ዕቃ ሲያልቅ ወዲያውኑ ማሳሰቢያ ይላካል'
                                : 'Notify when a sale reduces stock below threshold',
                          ),
                          value: _lowStockNotifications,
                          onChanged: (val) async {
                            await widget.repository.setLowStockNotificationsEnabled(val);
                            await _loadAllSettings();
                          },
                        ),
                        const Divider(height: 1),
                        SwitchListTile(
                          secondary: const Icon(Icons.verified_user_outlined, color: Color(0xFF0F766E)),
                          title: Text(
                            _t(
                              en: 'License & Important Alerts',
                              am: 'የፈቃድ እና አስፈላጊ ማሳሰቢያዎች',
                              om: 'Beeksisa Hayyamaa fi Barbaachisaa',
                            ),
                          ),
                          subtitle: Text(
                            _t(
                              en: 'License expiry, backup reminders, updates & verified payments',
                              am: 'የፈቃድ ጊዜ፣ ባካፕ፣ ማሻሻያ እና የተረጋገጡ ክፍያዎች',
                              om: 'Yeroo dhumaa hayyamaa, koppii, haaromsaa fi kaffaltii',
                            ),
                          ),
                          value: _importantNotifications,
                          onChanged: (val) async {
                            await widget.repository.setImportantNotificationsEnabled(val);
                            await _loadAllSettings();
                          },
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.low_priority_outlined),
                          title: Text(isAm ? 'ነባሪ ዝቅተኛ ስቶክ መጠን' : 'Default Low Stock Threshold'),
                          subtitle: Text('${QuantityFormatter.formatDisplay(_defaultLowStockMilli)} units'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _editDefaultLowStock,
                        ),
                        const Divider(height: 1),
                        SwitchListTile(
                          secondary: const Icon(Icons.summarize_outlined),
                          title: Text(isAm ? 'የዕለት ሽያጭ ማጠቃለያ' : 'Daily Sales Summary'),
                          subtitle: Text(
                            isAm
                                ? 'በየቀኑ በ $_dailySummaryTime የሽያጭ ማጠቃለያ ማሳወቅ'
                                : 'Scheduled daily at $_dailySummaryTime',
                          ),
                          value: _dailySummaryEnabled,
                          onChanged: (val) async {
                            await widget.repository.setDailySummaryNotificationEnabled(val);
                            await _notificationService.scheduleDailySummary(
                              enabled: val,
                              timeStr: _dailySummaryTime,
                            );
                            await _loadAllSettings();
                          },
                        ),
                        if (_dailySummaryEnabled) ...[
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(Icons.schedule),
                            title: Text(isAm ? 'የማጠቃለያው ሰዓት' : 'Daily Summary Time'),
                            subtitle: Text(_dailySummaryTime),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: _pickDailySummaryTime,
                          ),
                        ],
                        const Divider(height: 1),
                        SwitchListTile(
                          secondary: const Icon(Icons.alarm, color: Colors.deepOrange),
                          title: Text(isAm ? 'የደረሰ ዱቤ ማሳሰቢያ' : 'Dube Due Reminders'),
                          subtitle: Text(
                            isAm
                                ? 'በ $_dubeReminderTime ዛሬ የሚከፈሉ ዱቤዎችን ማስታወስ'
                                : 'Offline reminder at $_dubeReminderTime for customer credit due today',
                          ),
                          value: _dubeReminderEnabled,
                          onChanged: (val) async {
                            setState(() => _dubeReminderEnabled = val);
                            await widget.repository.setDubeReminderEnabled(val);
                            await _notificationService.scheduleDubeDueReminder(
                              enabled: val,
                              timeStr: _dubeReminderTime,
                            );
                          },
                        ),
                        if (_dubeReminderEnabled) ...[
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(Icons.schedule),
                            title: Text(isAm ? 'የዱቤ ማሳሰቢያ ሰዓት' : 'Dube Reminder Time'),
                            subtitle: Text(_dubeReminderTime),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: _pickDubeReminderTime,
                          ),
                        ],
                        const Divider(height: 1),
                        ListTile(
                          key: const Key('settings_test_notif_btn'),
                          leading: const Icon(Icons.notifications_active_rounded, color: Color(0xFF0F766E)),
                          title: Text(
                            _t(
                              en: 'Send Test Notification',
                              am: 'የሙከራ ማሳወቂያ ላክ',
                              om: 'Beeksisa Yaalii Ergi',
                            ),
                          ),
                          subtitle: Text(
                            _t(
                              en: 'Verify that local alerts appear on this phone',
                              am: 'ማሳወቂያዎች በዚህ ስልክ ላይ እንደሚታዩ ያረጋግጡ',
                              om: 'Beeksisni bilbila kana irratti mul\'achuu mirkaneessi',
                            ),
                          ),
                          trailing: const Icon(Icons.send_rounded, size: 18),
                          onTap: () async {
                            final messenger = ScaffoldMessenger.of(context);
                            final sent = await _notificationService.sendTestNotification();
                            if (!mounted) return;
                            messenger.showSnackBar(
                              SnackBar(
                                content: Text(
                                  sent
                                      ? _t(
                                          en: 'Test notification sent! Check your status bar.',
                                          am: 'የሙከራ ማሳወቂያ ተልኳል! የስልክዎን የማሳወቂያ አሞሌ ይመልከቱ።',
                                          om: 'Beeksisni yaalii ergameera!',
                                        )
                                      : _t(
                                          en: 'Could not send notification. Check Android notification permission.',
                                          am: 'ማሳወቂያ መላክ አልተቻለም። የስልክ ማሳወቂያ ፈቃድን ይፈትሹ።',
                                          om: 'Beeksisa erguun hin danda\'amne.',
                                        ),
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // ==========================================
                // 5. BACKUP & DATA
                // ==========================================
                _buildSectionHeader(_t(en: '5. Backup & Data', am: '5. ባካፕ እና ዳታ', om: '5. Koppii fi Daataa')),
                Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Educational nudge banner
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF59E0B).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.4)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Icon(Icons.info_outline, color: Color(0xFFB45309), size: 20),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  isAm
                                      ? 'ስልክዎ ቢጠፋ ወይም ቢበላሽ ዳታዎ እንዳይጠፋ በየጊዜው ኮፒ በማንሳት ወደ ቴሌግራም ወይም ደመና ያስቀምጡ።'
                                      : 'A lost phone means lost data unless backed up. Keep a copy in Telegram Saved Messages or Google Drive.',
                                  style: const TextStyle(fontSize: 12, height: 1.4, color: Color(0xFF92400E)),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),

                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.history_toggle_off, color: Color(0xFF0F766E)),
                          title: Text(isAm ? 'የመጨረሻው ባካፕ ቀን' : 'Last Backup Date'),
                          subtitle: Text(
                            _lastBackupMs == null
                                ? (isAm ? 'እስካሁን አልተወሰደም' : 'Never backed up')
                                : DateFormat('MMM d, yyyy HH:mm').format(DateTime.fromMillisecondsSinceEpoch(_lastBackupMs!)),
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: _lastBackupMs == null
                                  ? (Theme.of(context).brightness == Brightness.dark
                                      ? const Color(0xFFF87171)
                                      : Colors.red.shade700)
                                  : Theme.of(context).colorScheme.onSurface,
                            ),
                          ),
                        ),
                        const Divider(height: 1),

                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.timer_outlined),
                          title: Text(isAm ? 'የባካፕ ማሳሰቢያ ድግግሞሽ' : 'Backup Reminder Frequency'),
                          subtitle: Text(
                            _backupReminderDays == 0
                                ? (isAm ? 'ጠፍቷል' : 'Never (Off)')
                                : (isAm ? 'በየ $_backupReminderDays ቀኑ' : 'Every $_backupReminderDays days'),
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _pickBackupReminderDays,
                        ),
                        const SizedBox(height: 16),

                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF0F766E),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          onPressed: _createAndShareBackup,
                          icon: const Icon(Icons.share_outlined),
                          label: Text(
                            isAm ? 'ባካፕ አዘጋጅተህ አጋራ' : 'Create & Share Database Backup',
                          ),
                        ),

                        if (_localBackups.isNotEmpty) ...[
                          const SizedBox(height: 20),
                          const Divider(),
                          const SizedBox(height: 8),
                          Text(
                            isAm ? 'የቀደሙ ባካፖች:' : 'Local Backups & Snapshots:',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                          const SizedBox(height: 8),
                          ListView.separated(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: _localBackups.length,
                            separatorBuilder: (_, __) => const Divider(height: 10),
                            itemBuilder: (ctx, index) {
                              final f = _localBackups[index];
                              final name = p.basename(f.path);
                              final modified = f.lastModifiedSync();
                              final fDate = DateFormat('MMM d, yyyy HH:mm').format(modified);

                              return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                  name.startsWith('snapshot_') ? Icons.auto_mode : Icons.save_outlined,
                                  color: Colors.blueGrey,
                                ),
                                title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                subtitle: Text(fDate),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.share, size: 18),
                                      tooltip: 'Share Backup',
                                      onPressed: () => _backupService.shareBackup(f),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.restore, size: 18, color: Colors.red),
                                      tooltip: 'Restore Backup',
                                      onPressed: () => _promptRestoreBackup(f),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ],

                        const SizedBox(height: 16),
                        const Divider(),
                        const SizedBox(height: 8),
                        Text(
                          isAm ? 'ዳታ ወደ CSV ላክ:' : 'Export Data (CSV):',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                        const SizedBox(height: 8),

                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.inventory_2_outlined, color: Color(0xFF0F766E)),
                          title: Text(isAm ? 'የዕቃዎች ዝርዝር (CSV)' : 'Export Products Catalog CSV'),
                          subtitle: Text(isAm ? 'ስቶክ፣ ዋጋ እና መደብ የያዘ' : 'Includes stock levels, costs, and selling prices'),
                          trailing: const Icon(Icons.download_rounded),
                          onTap: _exportProductsCsv,
                        ),
                        const Divider(height: 1),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.point_of_sale, color: Colors.green),
                          title: Text(isAm ? 'የሽያጭ መዝገብ (CSV)' : 'Export Sales Ledger CSV'),
                          subtitle: Text(isAm ? 'ደንበኞች፣ የገንዘብ መጠን እና ቀን' : 'Customer transactions with quantities and revenue'),
                          trailing: const Icon(Icons.download_rounded),
                          onTap: _exportSalesCsv,
                        ),
                        const Divider(height: 1),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.history, color: Colors.blue),
                          title: Text(isAm ? 'ሙሉ እንቅስቃሴዎች (CSV)' : 'Export All Movements CSV'),
                          subtitle: Text(isAm ? 'ሽያጭ፣ ግዢ፣ ማስተካከያ እና ዝውውር' : 'Full audit ledger (sales, intake, adjustments)'),
                          trailing: const Icon(Icons.download_rounded),
                          onTap: _exportMovementsCsv,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // ==========================================
                // 6. ONLINE & TEAM
                // ==========================================
                _buildSectionHeader(_t(en: '6. Online & Team', am: '6. ኦንላይን እና ቡድን', om: '6. Toora fi Garee')),
                Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              _isOnline ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
                              color: _isOnline ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant,
                              size: 28,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _isOnline ? (isAm ? 'ኦንላይን ግንኙነት ይሰራል' : 'Online Sync Active') : (isAm ? 'ኦፍላይን ሁነታ' : 'Offline Mode'),
                                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                                  ),
                                  Text(
                                    _isOnline
                                        ? 'Device: $_deviceName${_shopName != null ? ' • Shop: $_shopName' : ''}'
                                        : (isAm ? 'ያለ ኢንተርኔት በስልክዎ ላይ ብቻ ይሰራል' : 'Working locally without internet connection'),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  if (_serverUrl.isNotEmpty)
                                    Text(
                                      'Server: $_serverUrl',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        if (!_isOnline) ...[
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF0F766E),
                              minimumSize: const Size.fromHeight(46),
                            ),
                            onPressed: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (ctx) => PairingScreen(
                                    apiClient: widget.apiClient,
                                    authStorage: widget.authStorage,
                                    syncEngine: widget.syncEngine,
                                  ),
                                ),
                              );
                              await _loadAllSettings();
                            },
                            icon: const Icon(Icons.link_rounded),
                            label: Text(_t(en: 'Connect Telegram & Go Online', am: 'ቴሌግራም አገናኝ እና ኦንላይን ሁን', om: 'Telegram Walitti Qabsiisi')),
                          ),
                        ] else ...[
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                            onPressed: _goOfflineAgain,
                            icon: const Icon(Icons.cloud_off),
                            label: Text(isAm ? 'ወደ ኦፍላይን ተመለስ' : 'Go Offline Again (Keep local data)'),
                          ),
                          const SizedBox(height: 10),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.red.shade800,
                              minimumSize: const Size.fromHeight(46),
                            ),
                            onPressed: _deleteOnlineData,
                            icon: const Icon(Icons.delete_forever),
                            label: Text(isAm ? 'የኦንላይን ሱቅ ከሰርቨር ሰርዝ' : 'Delete Online Shop on Server'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                ],

                // ==========================================
                // 7. SECURITY
                // ==========================================
                _buildSectionHeader(
                  _perms.isOwner
                      ? _t(en: '7. Security', am: '7. ደህንነት', om: '7. Nageenya')
                      : _t(en: 'Security', am: 'ደህንነት', om: 'Nageenya'),
                ),
                Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: Column(
                    children: [
                      SwitchListTile(
                        secondary: const Icon(Icons.lock_outline),
                        title: Text(_t(en: 'App Lock', am: 'የመተግበሪያ መቆለፊያ', om: 'Cufaa Appichaa')),
                        subtitle: Text(
                          _appLockEnabled
                              ? (_canUseBiometrics
                                  ? _t(en: 'Secured with PIN & Biometrics', am: 'በፒን እና የጣት አሻራ የተጠበቀ', om: 'PIN fi Asxaa Qubaan kan cufame')
                                  : _t(en: 'Secured with 4-Digit PIN', am: 'በ 4-አሃዝ ፒን የተጠበቀ', om: 'Koodii PIN lakkoofsa 4n kan cufame'))
                              : _t(en: 'No lock configured', am: 'መቆለፊያ አልተመረጠም', om: 'Cufaan hin qophoofne'),
                        ),
                        value: _appLockEnabled,
                        onChanged: (val) => _toggleAppLock(val),
                      ),
                      if (_appLockEnabled) ...[
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.password_rounded),
                          title: Text(_t(en: 'Change Security PIN', am: 'የደህንነት ፒን ቀይር', om: 'Koodii PIN Nageenyaa Jijjiiri')),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _changePin,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // ==========================================
                // 8. ABOUT
                // ==========================================
                _buildSectionHeader(
                  _perms.isOwner
                      ? _t(en: '8. About', am: '8. ስለ መተግበሪያው', om: "8. Waa'ee Appichaa")
                      : _t(en: 'About', am: 'ስለ መተግበሪያው', om: "Waa'ee Appichaa"),
                ),
                Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: Column(
                    children: [
                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0F766E).withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.inventory_2, color: Color(0xFF0F766E), size: 24),
                        ),
                        title: Text(isAm ? 'ዕቃ ዝርዝር' : 'Inventory'),
                        subtitle: const Text('Version 1.0.0 (Build 1) • Offline-First'),
                      ),
                      if (_perms.isOwner) ...[
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.verified_user_outlined, color: Color(0xFF0F766E)),
                          title: Text(isAm ? 'የመተግበሪያ ፈቃድ' : 'App License & Activation'),
                          subtitle: Text(
                            isAm
                                ? 'የፈቃድ ሁኔታ፣ የመሳሪያ ኮድ እና ማግበሪያ'
                                : 'License status, device code, and activation',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () {
                            if (widget.licenseGate != null && widget.installIdService != null) {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (ctx) => LicenseScreen(
                                    licenseGate: widget.licenseGate!,
                                    installIdService: widget.installIdService!,
                                    repository: widget.repository,
                                    syncEngine: widget.syncEngine,
                                  ),
                                ),
                              );
                            }
                          },
                        ),
                      ],
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.bug_report_outlined, color: Colors.blueGrey),
                        title: Text(isAm ? 'ስህተቶች እና መረጃ' : 'Diagnostics & Error Log'),
                        subtitle: Text(
                          isAm
                              ? 'የቅርብ 50 ስህተቶችን ይመልከቱ ወይም ሪፖርት ያጋሩ'
                              : 'View recent errors ring buffer and share support report',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(builder: (ctx) => const ErrorLogScreen()),
                          );
                        },
                      ),
                      if (_perms.isOwner) ...[
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.fact_check_outlined, color: Color(0xFF0F766E)),
                          title: Text(isAm ? 'የውሂብ ምርመራ' : 'Data check'),
                          subtitle: Text(isAm ? 'የስቶክ፣ ክፍያ እና የመረጃ ግንኙነት ምርመራ' : 'Check stock, payments, references, and outbox integrity'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _runDataCheck,
                        ),
                      ],
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.article_outlined),
                        title: Text(isAm ? 'የክፍት ምንጭ ፈቃዶች' : 'Open Source Licenses'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          showLicensePage(
                            context: context,
                            applicationName: isAm ? 'ዕቃ ዝርዝር' : 'Inventory',
                            applicationVersion: '1.0.0+1',
                            applicationLegalese: 'MIT License • Designed for Ethiopian Retailers',
                          );
                        },
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.privacy_tip_outlined),
                        title: Text(isAm ? 'የግላዊነት መመሪያ' : 'Privacy Policy'),
                        trailing: const Icon(Icons.open_in_new, size: 18),
                        onTap: () => _openLegalUrl('https://stock.yenesuq.com/privacy', isAm ? 'የግላዊነት መመሪያ' : 'Privacy Policy'),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.gavel_outlined),
                        title: Text(isAm ? 'የአጠቃቀም ደንቦች' : 'Terms of Service'),
                        trailing: const Icon(Icons.open_in_new, size: 18),
                        onTap: () => _openLegalUrl('https://stock.yenesuq.com/terms', isAm ? 'የአጠቃቀም ደንቦች' : 'Terms of Service'),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.support_agent_outlined, color: Color(0xFF0F766E)),
                        title: Text(isAm ? 'እርዳታ እና ድጋፍ' : 'Support & Help'),
                        subtitle: const Text('support@yenesuq.com • @yenesuq_support'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _showSupportDialog,
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.share_outlined, color: Color(0xFF0F766E)),
                        title: Text(isAm ? 'መተግበሪያውን አጋራ' : 'Share the App'),
                        subtitle: Text(
                          isAm
                              ? 'መተግበሪያውን ለሌሎች የሱቅ ባለቤቶች ያጋሩ'
                              : 'Recommend Inventory to fellow shop owners',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _shareApp,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 32),
              ],
            ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        title,
        style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Theme.of(context).colorScheme.primary),
      ),
    );
  }

  Future<void> _showPaymentMethodsDialog() async {
    final isAm = _language == 'am';
    final available = ['cash', 'bank', 'wallet', 'dube'];
    final selected = List<String>.from(_paymentMethodsEnabled);

    final updated = await showDialog<List<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          return AlertDialog(
            title: Text(isAm ? 'የክፍያ ዘዴዎች' : 'Payment Methods'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: available.map((m) {
                final isChecked = selected.contains(m);
                final label = switch (m) {
                  'cash' => isAm ? '💵 ጥሬ ገንዘብ' : '💵 Cash',
                  'bank' => isAm ? '🏦 ባንክ' : '🏦 Bank',
                  'wallet' => isAm ? '📱 ዋሌት' : '📱 Wallet',
                  'dube' => isAm ? '📝 ዱቤ' : '📝 Dube',
                  _ => m,
                };
                return CheckboxListTile(
                  title: Text(label),
                  value: isChecked,
                  onChanged: (val) {
                    if (val == true) {
                      selected.add(m);
                    } else if (selected.length > 1) {
                      selected.remove(m);
                    }
                    setDlgState(() {});
                  },
                );
              }).toList(),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(isAm ? 'ይቅር' : 'Cancel')),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(selected),
                child: Text(isAm ? 'አስቀምጥ' : 'Save'),
              ),
            ],
          );
        },
      ),
    );

    if (updated != null) {
      await widget.repository.setPaymentMethodsEnabled(updated);
      await _loadAllSettings();
    }
  }

  Future<void> _pickDubeDefaultDays() async {
    final isAm = _language == 'am';
    final ctrl = TextEditingController(text: _dubeDefaultDays.toString());
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isAm ? 'ነባሪ የዱቤ ቀናት' : 'Default Dube Days'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: isAm ? 'ቀናት' : 'Days',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                ActionChip(label: Text('7 ${isAm ? "ቀን" : "Days"}'), onPressed: () => Navigator.of(ctx).pop(7)),
                ActionChip(label: Text('14 ${isAm ? "ቀን" : "Days"}'), onPressed: () => Navigator.of(ctx).pop(14)),
                ActionChip(label: Text('30 ${isAm ? "ቀን" : "Days"}'), onPressed: () => Navigator.of(ctx).pop(30)),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(isAm ? 'ይቅር' : 'Cancel')),
          FilledButton(
            onPressed: () {
              final d = int.tryParse(ctrl.text);
              if (d != null && d > 0) Navigator.of(ctx).pop(d);
            },
            child: Text(isAm ? 'አስቀምጥ' : 'Save'),
          ),
        ],
      ),
    );

    if (picked != null) {
      await widget.repository.setDubeDefaultDays(picked);
      await _loadAllSettings();
    }
  }

  Future<void> _manageFavoriteProviders() async {
    final isAm = _language == 'am';
    final allBanks = await widget.repository.listPaymentProviders(kind: 'bank');
    final allWallets = await widget.repository.listPaymentProviders(kind: 'wallet');

    if (!mounted) return;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          return Container(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  isAm ? 'ተመራጭ ባንኮች እና ዋሌቶች' : 'Favorite Providers',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
                const SizedBox(height: 6),
                Text(
                  isAm
                      ? 'በሽያጭ ወቅት በፍጥነት እንዲገኙ ተደጋጋሚ ባንኮችን እና የሞባይል ዋሌቶችን ኮከብ ያድርጉ።'
                      : 'Star your frequent banks and mobile wallets for quick access at checkout.',
                  style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant),
                ),
                const Divider(height: 16),
                Expanded(
                  child: ListView(
                    children: [
                      Text(
                        isAm ? 'ባንኮች' : 'Banks',
                        style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.teal),
                      ),
                      ...allBanks.map((b) => CheckboxListTile(
                        dense: true,
                        secondary: Icon(b.favorite ? Icons.star : Icons.star_border, color: b.favorite ? Colors.amber : Theme.of(ctx).colorScheme.onSurfaceVariant),
                        title: Text(b.name ?? b.providerKey),
                        value: b.favorite,
                        onChanged: (val) async {
                          await widget.repository.setPaymentProviderFavorite(b.providerKey, val ?? false);
                          final updated = await widget.repository.listPaymentProviders(kind: 'bank');
                          setSheetState(() {
                            allBanks.clear();
                            allBanks.addAll(updated);
                          });
                        },
                      )),
                      const SizedBox(height: 12),
                      Text(
                        isAm ? 'ዋሌቶች' : 'Wallets',
                        style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.teal),
                      ),
                      ...allWallets.map((w) => CheckboxListTile(
                        dense: true,
                        secondary: Icon(w.favorite ? Icons.star : Icons.star_border, color: w.favorite ? Colors.amber : Theme.of(ctx).colorScheme.onSurfaceVariant),
                        title: Text(w.name ?? w.providerKey),
                        value: w.favorite,
                        onChanged: (val) async {
                          await widget.repository.setPaymentProviderFavorite(w.providerKey, val ?? false);
                          final updated = await widget.repository.listPaymentProviders(kind: 'wallet');
                          setSheetState(() {
                            allWallets.clear();
                            allWallets.addAll(updated);
                          });
                        },
                      )),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _pickDubeReminderTime() async {
    final parts = _dubeReminderTime.split(':');
    final initial = TimeOfDay(
      hour: int.tryParse(parts.first) ?? 9,
      minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0,
    );

    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked != null) {
      final formatted = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
      await widget.repository.setDubeReminderTime(formatted);
      await _notificationService.scheduleDubeDueReminder(enabled: _dubeReminderEnabled, timeStr: formatted);
      await _loadAllSettings();
    }
  }
}
