import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../database/app_database.dart';
import '../../repositories/ledger_repository.dart';
import '../../services/backup_service.dart';
import '../../services/payment_verification_service.dart';
import '../../services/user_access_service.dart';
import '../../utils/money_formatter.dart';
import '../../utils/quantity_formatter.dart';
import '../theme.dart';
import '../widgets/empty_state_widget.dart';
import 'receipt_screen.dart';
import 'sale_screen.dart';

class HistoryScreen extends StatefulWidget {
  final LedgerRepository repository;
  final VoidCallback? onMutation;
  final BackupService? backupService;
  final PaymentVerificationService? paymentVerificationService;
  final UserAccessService? userAccessService;

  const HistoryScreen({
    super.key,
    required this.repository,
    this.onMutation,
    this.backupService,
    this.paymentVerificationService,
    this.userAccessService,
  });

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  late final BackupService _backupService;
  late final UserAccessService _accessService;
  bool _ownsAccessService = false;
  UserPermissions _perms = UserPermissions.ownerDefault;
  PaymentVerificationService? _verificationService;
  bool _ownsVerificationService = false;
  String _selectedFilter = 'all';
  Timer? _countdownTimer;
  List<SaleWithDetails> _salesList = [];
  Map<String, PaymentVerificationRecord> _verifications = {};
  bool _isLoadingSales = true;
  bool _isVerifyingSms = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _backupService = widget.backupService ??
        BackupService(db: widget.repository.db, repository: widget.repository);
    if (widget.userAccessService != null) {
      _accessService = widget.userAccessService!;
    } else if (UserAccessService.instance != null) {
      _accessService = UserAccessService.instance!;
    } else {
      _accessService = UserAccessService(db: widget.repository.db);
      _ownsAccessService = true;
    }
    _perms = _accessService.current;
    if (_perms.ownSalesOnly && !_perms.canStockIn && !_perms.canAdjustStock && !_perms.canTransfer) {
      _selectedFilter = 'sale';
    }
    if (widget.paymentVerificationService != null) {
      _verificationService = widget.paymentVerificationService;
    } else if (PaymentVerificationService.instance != null) {
      _verificationService = PaymentVerificationService.instance;
    } else {
      _verificationService = PaymentVerificationService(db: widget.repository.db);
      _ownsVerificationService = true;
    }
    _verificationService?.revisionNotifier.addListener(_onVerificationUpdated);
    _countdownTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) setState(() {});
    });
    _loadSales();
  }

  void _onVerificationUpdated() {
    if (mounted) {
      _loadSales();
    }
  }

  @override
  void dispose() {
    _verificationService?.revisionNotifier.removeListener(_onVerificationUpdated);
    if (_ownsVerificationService) {
      _verificationService?.dispose();
    }
    if (_ownsAccessService) {
      _accessService.dispose();
    }
    _tabController.dispose();
    _countdownTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadSales() async {
    final perms = await _accessService.load();
    final list = await widget.repository.listSalesWithDetails(
      ownUserId: perms.ownSalesFilterUserId,
    );
    final verifs = await widget.repository.db.getAllPaymentVerifications();
    if (mounted) {
      setState(() {
        _perms = perms;
        if (perms.ownSalesOnly && !perms.canStockIn && !perms.canAdjustStock && !perms.canTransfer) {
          _selectedFilter = 'sale';
        }
        _salesList = list;
        _verifications = verifs;
        _isLoadingSales = false;
      });
    }
  }

  Future<void> _runManualSmsVerification() async {
    if (_isVerifyingSms) return;
    final svc = _verificationService;
    if (svc == null) return;
    final isAm = Localizations.localeOf(context).languageCode == 'am';

    var hasPerm = await svc.hasPermission();
    if (!hasPerm && mounted) {
      final ask = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(isAm ? 'የኤስኤምኤስ ፍቃድ ያስፈልጋል' : 'SMS Permission Required'),
          content: Text(
            isAm
                ? 'የባንክ እና ዋሌት ክፍያዎችን በግብይት መለያ ቁጥር፣ መጠን እና ቀን በራስ-ሰር ለማረጋገጥ የኤስኤምኤስ ፍቃድ ያስፈልጋል።\n\nሁሉም የኤስኤምኤስ ንባብ እና ማረጋገጫ በስልክዎ ላይ ብቻ (ኦፍላይን) ይከናወናል፤ ምንም ኤስኤምኤስ ወደ ሰርቨር አይላክም።'
                : 'To automatically verify Bank & Wallet payments by reference number, amount, and date, please allow SMS access.\n\nAll SMS parsing and checking happens 100% offline on this phone. Raw SMS messages are never sent to any server.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(isAm ? 'ይቅር' : 'Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(isAm ? 'ፍቃድ ስጥ' : 'Allow SMS'),
            ),
          ],
        ),
      );
      if (ask != true) return;
      hasPerm = await svc.enableWithPermission();
      if (!hasPerm) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                isAm ? 'የኤስኤምኤስ ፍቃድ አልተሰጠም።' : 'SMS permission was not granted.',
              ),
            ),
          );
        }
        return;
      }
    }

    if (mounted) setState(() => _isVerifyingSms = true);
    try {
      final res = await svc.scanInboxAndVerify(fullRescan: false);
      await _loadSales();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: res.newlyVerified > 0 ? Colors.green : null,
            content: Text(
              res.newlyVerified > 0
                  ? (isAm
                      ? '✅ ${res.newlyVerified} ክፍያ(ዎች) በኤስኤምኤስ ተረጋግጠዋል!'
                      : '✅ Verified ${res.newlyVerified} payment(s) from bank SMS!')
                  : (isAm
                      ? 'የባንክ ኤስኤምኤስ ተፈትሿል (${res.stillUnverified} ያልተረጋገጡ)'
                      : 'SMS checked (${res.stillUnverified} unverified remaining)'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isVerifyingSms = false);
    }
  }

  void _openReceipt(SaleWithDetails details) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (ctx) => ReceiptScreen(
          repository: widget.repository,
          saleDetails: details,
        ),
      ),
    );
  }

  Future<void> _openReceiptForMovement(MovementWithProduct item) async {
    final saleId = item.movement.saleId;
    if (saleId != null) {
      var match = _salesList.where((s) => s.sale.id == saleId).firstOrNull;
      if (match == null) {
        final fresh = await widget.repository.listSalesWithDetails();
        match = fresh.where((s) => s.sale.id == saleId).firstOrNull;
      }
      if (match != null && mounted) {
        _openReceipt(match);
        return;
      }
    }
    if (!mounted) return;
    final lineTotal = ((item.movement.qtyMilli.abs() * item.movement.unitPriceCents) + 500) ~/ 1000;
    final fallbackDetails = SaleWithDetails(
      sale: Sale(
        id: item.movement.saleId ?? item.movement.id,
        locationId: item.movement.locationId,
        totalCents: lineTotal,
        createdAtMs: item.movement.createdAtMs,
        updatedAtMs: item.movement.createdAtMs,
        legacy: true,
      ),
      items: [item],
      payments: const [],
      remainingBalanceCents: 0,
      statusBadge: 'Paid',
      primaryMethod: 'Cash',
    );
    _openReceipt(fallbackDetails);
  }

  Future<void> _undoSale(SaleWithDetails saleWithDetails) async {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final s = saleWithDetails.sale;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isAm ? 'ሽያጭ ሰርዝ?' : 'Undo Sale?'),
        content: Text(
          isAm
              ? 'የ${MoneyFormatter.formatCents(s.totalCents)} ሽያጭ መሰረዝ እርግጠኛ ነዎት?\n\n'
                  'ይህ እርምጃ፡\n'
                  '• ሽያጩን ይሰርዛል\n'
                  '• ዕቃውን ወደ ክምችት ይመልሳል\n'
                  '• የተመዘገበ ክፍያን ያወራርዳል'
              : 'Are you sure you want to undo this sale of ${MoneyFormatter.formatCents(s.totalCents)}?\n\n'
                  'This will:\n'
                  '• Void the sale\n'
                  '• Restore stock to inventory\n'
                  '• Reverse recorded payments',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(isAm ? 'ይቅር' : 'Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.deepOrange),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(isAm ? 'ሽያጭ ሰርዝ' : 'Confirm Undo'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    try {
      await widget.repository.undoSale(s.id);
      widget.onMutation?.call();
      await _loadSales();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.green,
            content: Text(isAm ? '↩️ ሽያጩ ተሰርዞ ዕቃው ወደ ክምችት ተመልሷል!' : '↩️ Sale voided and stock restored successfully!'),
          ),
        );
      }
    } on UndoExpiredException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: Colors.red, content: Text('❌ $e')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: Colors.red, content: Text(isAm ? 'ስረዛ አልተሳካም: $e' : 'Undo failed: $e')),
        );
      }
    }
  }

  Future<void> _undoLastMovement() async {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isAm ? 'የመጨረሻውን ግብይት መልስ?' : 'Undo Last Transaction?'),
        content: Text(
          isAm
              ? 'ይህ የመጨረሻውን እርምጃ የሚሽር አፀፋዊ እንቅስቃሴ ይመዘግባል።\n\nእርምጃዎችን መመለስ የሚቻለው ከተፈጸሙ በ10 ደቂቃ ውስጥ ብቻ ነው።'
              : 'This will record a compensating movement to reverse your last action.\n\nActions can only be undone within 10 minutes of creation.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(isAm ? 'ይቅር' : 'Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.deepOrange),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(isAm ? 'መልስ' : 'Confirm Undo'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    try {
      final compensating = await widget.repository.undoLastAction();
      widget.onMutation?.call();
      await _loadSales();

      final qtyStr = (compensating.qtyMilli > 0 ? '+' : '') +
          QuantityFormatter.formatDisplay(compensating.qtyMilli);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.green,
            content: Text(
              isAm
                  ? '↩️ እርምጃው ተመልሷል! የተመዘገበ ማካካሻ: $qtyStr'
                  : '↩️ Action undone! Recorded compensating movement: $qtyStr',
            ),
          ),
        );
      }
    } on UndoExpiredException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: Colors.red, content: Text('❌ $e')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: Colors.red, content: Text(isAm ? 'መመለስ አልተሳካም: $e' : 'Undo failed: $e')),
        );
      }
    }
  }

  Future<void> _confirmClearHistory() async {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    bool isBackingUp = false;
    bool backupCreated = false;
    String? backupError;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            title: Text(isAm ? '⚠️ ሁሉንም ታሪክ ማጽዳት?' : '⚠️ Clear All History?'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isAm
                      ? 'ይህ እርምጃ ሁሉንም የሽያጭ፣ የክፍያ እና የእንቅስቃሴ ታሪክ እስከመጨረሻው ይሰርዛል (የዕቃዎችን ክምችት ወደ 0 ይመልሳል)። ይህን መመለስ አይቻልም።\n\nከመሰረዝዎ በፊት እባክዎ ባካፕ (ኮፒ) ይፍጠሩ!'
                      : 'This will permanently delete all sales, payments, and movement history (and reset product stock levels to 0). This cannot be undone.\n\nPlease create a backup before deleting so you can restore your data later if needed.',
                ),
                if (backupCreated) ...[
                  const SizedBox(height: 12),
                  Text(
                    isAm ? '✅ ባካፕ ተፈጥሯል!' : '✅ Backup created!',
                    style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold),
                  ),
                ],
                if (backupError != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    isAm ? '❌ ባካፕ አልተሳካም: $backupError' : '❌ Backup failed: $backupError',
                    style: const TextStyle(color: Colors.red, fontSize: 12),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: isBackingUp ? null : () => Navigator.of(ctx).pop(false),
                child: Text(isAm ? 'ይቅር' : 'Cancel'),
              ),
              OutlinedButton.icon(
                onPressed: isBackingUp
                    ? null
                    : () async {
                        setDialogState(() {
                          isBackingUp = true;
                          backupError = null;
                        });
                        try {
                          final file = await _backupService.createBackupFile();
                          await _backupService.shareBackup(file);
                          if (ctx.mounted) {
                            setDialogState(() {
                              backupCreated = true;
                              isBackingUp = false;
                            });
                          }
                        } catch (e) {
                          if (ctx.mounted) {
                            setDialogState(() {
                              backupError = e.toString();
                              isBackingUp = false;
                            });
                          }
                        }
                      },
                icon: isBackingUp
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.backup_outlined, size: 16),
                label: Text(isAm ? 'ባካፕ አዘጋጅ' : 'Create Backup'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.red),
                onPressed: isBackingUp ? null : () => Navigator.of(ctx).pop(true),
                child: Text(isAm ? 'ሁሉንም አጽዳ' : 'Clear History'),
              ),
            ],
          );
        },
      ),
    );

    if (confirm != true || !mounted) return;

    try {
      await widget.repository.clearHistory();
      widget.onMutation?.call();
      await _loadSales();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.green,
            content: Text(isAm ? '🗑️ ሁሉም ታሪክ ተጽድቷል' : '🗑️ All history cleared'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.red,
            content: Text(isAm ? 'ታሪክ ማጽዳት አልተሳካም: $e' : 'Failed to clear history: $e'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    return Scaffold(
      appBar: AppBar(
        title: Text(isAm ? 'ታሪክ እና መዝገብ' : 'History & Ledger'),
        actions: [
          if (_perms.isOwner)
            IconButton(
              icon: _isVerifyingSms
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.verified_outlined),
              tooltip: isAm ? 'ክፍያዎችን በኤስኤምኤስ አረጋግጥ' : 'Verify Payments via SMS',
              onPressed: _isVerifyingSms ? null : _runManualSmsVerification,
            ),
          if (_perms.isOwner)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: isAm ? 'ታሪክ አጽዳ' : 'Clear History',
              onPressed: _confirmClearHistory,
            ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: [
            Tab(icon: const Icon(Icons.point_of_sale), text: isAm ? 'ሽያጮች' : 'Sales'),
            Tab(icon: const Icon(Icons.swap_vert), text: isAm ? 'እንቅስቃሴ' : 'Movements'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildSalesTab(),
          _buildMovementsTab(),
        ],
      ),
    );
  }

  Widget _buildSalesTab() {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    if (_isLoadingSales) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_salesList.isEmpty) {
      return Center(
        child: Text(
          isAm ? 'ምንም ሽያጭ የለም' : 'No sales recorded yet',
          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () async {
        final svc = _verificationService;
        if (svc != null && await svc.isEnabled() && await svc.hasPermission()) {
          await svc.scanInboxAndVerify(fullRescan: false);
        }
        await _loadSales();
      },
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        itemCount: _salesList.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, index) {
          final s = _salesList[index];
          final sale = s.sale;
          final dateStr = DateFormat('MMM d, HH:mm').format(
            DateTime.fromMillisecondsSinceEpoch(sale.createdAtMs).toLocal(),
          );

          final isDark = Theme.of(context).brightness == Brightness.dark;
          final SemanticColors statusTokens;
          switch (s.statusBadge) {
            case 'Paid':
              statusTokens = AppColors.successTokens(isDark);
              break;
            case 'Partial':
              statusTokens = AppColors.warningTokens(isDark);
              break;
            case 'Dube':
              statusTokens = isDark
                  ? const SemanticColors(
                      bg: Color(0xFF7C2D12),
                      fg: Color(0xFFFB923C),
                      border: Color(0xFFC2410C),
                    )
                  : SemanticColors(
                      bg: Colors.deepOrange.shade100,
                      fg: Colors.deepOrange.shade900,
                      border: Colors.deepOrange.shade300,
                    );
              break;
            default: // Voided
              statusTokens = AppColors.neutralTokens(isDark);
              break;
          }

          return Card(
            elevation: 1,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _openReceipt(s),
              child: Padding(
                padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        MoneyFormatter.formatCents(sale.totalCents),
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                      ),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: statusTokens.bg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: statusTokens.border, width: 0.8),
                            ),
                            child: Text(
                              s.statusBadge,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: statusTokens.fg,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: isDark ? Theme.of(context).colorScheme.surfaceContainerHighest : Colors.blueGrey.shade50,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              s.primaryMethod.toUpperCase(),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: isDark ? Theme.of(context).colorScheme.onSurfaceVariant : Colors.blueGrey.shade800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ...() {
                    final digitalPayments = s.payments
                        .where((p) => (p.method == 'bank' || p.method == 'wallet') && p.amountCents > 0)
                        .toList();
                    if (digitalPayments.isEmpty) return const <Widget>[];
                    final allVerified = digitalPayments.every(
                      (p) => _verifications[p.id]?.isVerified == true,
                    );
                    final refs = digitalPayments
                        .map((p) => p.reference?.trim() ?? '')
                        .where((r) => r.isNotEmpty)
                        .toList();
                    final verifTokens = allVerified
                        ? AppColors.successTokens(isDark)
                        : AppColors.warningTokens(isDark);
                    return <Widget>[
                      Row(
                        children: [
                          Container(
                            key: Key('payment_verification_badge_${sale.id}'),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: verifTokens.bg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: verifTokens.border, width: 0.8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  allVerified ? Icons.verified_rounded : Icons.gpp_maybe_outlined,
                                  size: 13,
                                  color: verifTokens.fg,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  allVerified
                                      ? (isAm ? 'የተረጋገጠ ክፍያ' : 'Verified Payment')
                                      : (isAm ? 'ያልተረጋገጠ' : 'Unverified'),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: verifTokens.fg,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (refs.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Ref: ${refs.join(', ')}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 6),
                    ];
                  }(),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '$dateStr • ${s.customer?.name ?? (isAm ? "ያልታወቀ" : "Anonymous")}',
                        style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                      if (s.canUndo && _perms.canUndoOwn)
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.red,
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () => _undoSale(s),
                          icon: const Icon(Icons.undo, size: 16),
                          label: Text(isAm ? 'ሰርዝ' : 'Undo', style: const TextStyle(fontWeight: FontWeight.bold)),
                        ),
                    ],
                  ),
                ],
              ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildMovementsTab() {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    return Column(
      children: [
        // Filter Row
        if (_perms.isOwner || _perms.canStockIn || _perms.canAdjustStock || _perms.canTransfer)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                _buildFilterChip('all', isAm ? 'ሁሉም' : 'All'),
                const SizedBox(width: 6),
                _buildFilterChip('sale', isAm ? 'ሽያጭ' : 'Sales'),
                const SizedBox(width: 6),
                _buildFilterChip('in', isAm ? 'ገቢ' : 'Intake'),
                const SizedBox(width: 6),
                _buildFilterChip('adjust', isAm ? 'እርማት' : 'Adjust'),
              ],
            ),
          ),
        const Divider(height: 1),

        // Movements stream list
        Expanded(
          child: StreamBuilder<List<MovementWithProduct>>(
            stream: widget.repository.watchMovements(
              type: _selectedFilter,
              ownUserId: _perms.ownSalesFilterUserId,
            ),
            builder: (context, snapshot) {
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }

              final list = snapshot.data!;
              if (list.isEmpty) {
                return EmptyStateWidget(
                  icon: Icons.receipt_long_outlined,
                  title: isAm ? 'ምንም እንቅስቃሴ አልተመዘገበም' : 'No Transactions Yet',
                  description: isAm
                      ? 'ሽያጭ ሲያካሂዱ ወይም ዕቃ ሲያስገቡ የግብይት ደረሰኞች እና ዝርዝሮች እዚህ በግልጽ ይቀመጣሉ።'
                      : 'Recorded sales, stock intakes, and adjustments will appear here with full undo support.',
                  primaryButtonLabel: isAm ? 'አዲስ ሽያጭ ጀምር' : 'Record Sale',
                  primaryButtonIcon: Icons.point_of_sale_rounded,
                  onPrimaryPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (ctx) => SaleScreen(
                          repository: widget.repository,
                          onMutation: widget.onMutation,
                        ),
                      ),
                    );
                  },
                );
              }

              final mostRecent = list.first;
              final canUndoMostRecent = mostRecent.canUndo && _perms.canUndoOwn;

              return Column(
                children: [
                  if (canUndoMostRecent) ...[
                    Builder(builder: (ctx) {
                      final isDark = Theme.of(ctx).brightness == Brightness.dark;
                      final tokens = AppColors.warningTokens(isDark);
                      return Container(
                        margin: const EdgeInsets.all(12),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        decoration: BoxDecoration(
                          color: tokens.bg,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: tokens.border),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.history_toggle_off, color: tokens.fg),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Builder(builder: (c) {
                                    final typeLabel = switch (mostRecent.movement.type) {
                                      'sale' => isAm ? 'ሽያጭ' : 'Sale',
                                      'intake' => isAm ? 'ገቢ' : 'Intake',
                                      'adjust' => isAm ? 'እርማት' : 'Adjust',
                                      _ => mostRecent.movement.type,
                                    };
                                    return Text(
                                      isAm
                                          ? 'የመጨረሻ እርምጃ: ${mostRecent.product?.name ?? "ዕቃ"} ($typeLabel)'
                                          : 'Last action: ${mostRecent.product?.name ?? "Item"} ($typeLabel)',
                                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: tokens.fg),
                                    );
                                  }),
                                  Text(
                                    isAm
                                        ? 'በ10 ደቂቃ ውስጥ በ1-ጠቅታ መመለስ ይቻላል'
                                        : 'Eligible for 1-tap undo within 10 minutes',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Theme.of(ctx).colorScheme.onSurface,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                backgroundColor: isDark ? const Color(0xFF78350F) : Colors.amber.shade200,
                                foregroundColor: tokens.fg,
                              ),
                              onPressed: _undoLastMovement,
                              icon: const Icon(Icons.undo, size: 16),
                              label: Text(isAm ? 'መልስ' : 'Undo', style: const TextStyle(fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      itemCount: list.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 4),
                      itemBuilder: (context, index) {
                        final isDark = Theme.of(context).brightness == Brightness.dark;
                        final item = list[index];
                        final m = item.movement;
                        final p = item.product;

                        final isPositive = m.qtyMilli > 0;
                        final qtyStr = (isPositive ? '+' : '') +
                            QuantityFormatter.formatDisplay(m.qtyMilli);

                        IconData iconData;
                        Color iconColor;
                        Color qtyColor;

                        switch (m.type) {
                          case 'sale':
                            iconData = Icons.shopping_cart;
                            iconColor = Colors.deepOrange;
                            qtyColor = isDark ? const Color(0xFFFB923C) : Colors.deepOrange.shade800;
                            break;
                          case 'in':
                            iconData = Icons.add_box;
                            iconColor = Colors.green;
                            qtyColor = isDark ? const Color(0xFF4ADE80) : Colors.green.shade800;
                            break;
                          default:
                            iconData = Icons.tune;
                            iconColor = Colors.blue;
                            qtyColor = isPositive
                                ? (isDark ? const Color(0xFF4ADE80) : Colors.green.shade800)
                                : (isDark ? const Color(0xFFF87171) : Colors.red.shade800);
                            break;
                        }

                        final dateStr = DateFormat('MMM d, HH:mm').format(
                          DateTime.fromMillisecondsSinceEpoch(m.createdAtMs).toLocal(),
                        );

                        return Card(
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: m.type == 'sale' ? () => _openReceiptForMovement(item) : null,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              child: Row(
                                children: [
                                  CircleAvatar(
                                    radius: 18,
                                    backgroundColor: iconColor.withValues(alpha: 0.15),
                                    child: Icon(iconData, size: 18, color: iconColor),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          p?.displayName ?? 'Deleted Product',
                                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                                        ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '$dateStr${m.note != null ? " • ${m.note}" : ""}',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      '$qtyStr ${p?.unit ?? ""}',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 15,
                                        color: qtyColor,
                                      ),
                                    ),
                                    if (m.unitPriceCents > 0) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        MoneyFormatter.formatCents(
                                          ((m.qtyMilli.abs() * m.unitPriceCents) / 1000).round(),
                                        ),
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildFilterChip(String type, String label) {
    final isSelected = _selectedFilter == type;
    return Expanded(
      child: FilterChip(
        selected: isSelected,
        label: Text(label, style: TextStyle(fontSize: 11, fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
        onSelected: (_) => setState(() => _selectedFilter = type),
      ),
    );
  }
}
