import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../database/app_database.dart';
import '../../repositories/ledger_repository.dart';
import '../../services/demo_data_service.dart';
import '../../services/export_service.dart';
import '../../services/user_access_service.dart';
import '../../utils/money_formatter.dart';
import '../../utils/quantity_formatter.dart';
import '../theme.dart';
import '../widgets/empty_state_widget.dart';
import 'income_expense_screen.dart';
import 'profit_screen.dart';

enum ReportRange {
  today,
  yesterday,
  week,
  month,
  custom,
}

class ReportsScreen extends StatefulWidget {
  final LedgerRepository repository;
  final UserAccessService? userAccessService;

  const ReportsScreen({
    super.key,
    required this.repository,
    this.userAccessService,
  });

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  ReportRange _selectedRange = ReportRange.today;
  DateTimeRange? _customDateRange;
  bool _isLoading = true;

  bool _locationsEnabled = false;
  List<Location> _locations = [];
  String? _selectedLocationId; // null = all locations
  List<StockByLocationReportData>? _stockByLocationReport;
  List<InTransitTransfer> _inTransitTransfers = [];
  List<TransferDiscrepancy> _discrepancies = [];

  SalesReportData? _salesReport;
  StockReportData? _stockReport;
  Map<String, SalesByKindData> _salesByKind = {};
  List<MaterialUsedReportItem> _materialsUsed = [];

  Map<String, int> _receivedByMethod = {};
  Map<String, int> _receivedByProvider = {};
  int _cashInDrawer = 0;
  Map<String, int> _revenueVsReceivedVsNewDube = {};
  int _outstandingDubeTotal = 0;
  int _overdueDubeCount = 0;
  CashFlowSummary _cashFlow = CashFlowSummary.empty;

  late final ExportService _exportService;
  late final UserAccessService _accessService;
  bool _ownsAccessService = false;
  UserPermissions _perms = UserPermissions.ownerDefault;

  @override
  void initState() {
    super.initState();
    _exportService = ExportService(repository: widget.repository);
    if (widget.userAccessService != null) {
      _accessService = widget.userAccessService!;
    } else if (UserAccessService.instance != null) {
      _accessService = UserAccessService.instance!;
    } else {
      _accessService = UserAccessService(db: widget.repository.db);
      _ownsAccessService = true;
    }
    _perms = _accessService.current;
    _loadReport();
  }

  @override
  void dispose() {
    if (_ownsAccessService) {
      _accessService.dispose();
    }
    super.dispose();
  }

  (int, int) _calculateTimeWindow() {
    final now = DateTime.now();
    switch (_selectedRange) {
      case ReportRange.today:
        final start = DateTime(now.year, now.month, now.day);
        final end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);
        return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);

      case ReportRange.yesterday:
        final yest = now.subtract(const Duration(days: 1));
        final start = DateTime(yest.year, yest.month, yest.day);
        final end = DateTime(yest.year, yest.month, yest.day, 23, 59, 59, 999);
        return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);

      case ReportRange.week:
        final start = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 6));
        final end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);
        return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);

      case ReportRange.month:
        final start = DateTime(now.year, now.month, 1);
        final end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);
        return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);

      case ReportRange.custom:
        if (_customDateRange != null) {
          final start = DateTime(_customDateRange!.start.year, _customDateRange!.start.month, _customDateRange!.start.day);
          final end = DateTime(_customDateRange!.end.year, _customDateRange!.end.month, _customDateRange!.end.day, 23, 59, 59, 999);
          return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);
        }
        final start = DateTime(now.year, now.month, now.day);
        final end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);
        return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);
    }
  }

  Future<void> _loadReport() async {
    setState(() => _isLoading = true);
    final perms = await _accessService.load();
    _perms = perms;
    final ownUserId = perms.ownSalesFilterUserId;
    final (fromMs, toMs) = _calculateTimeWindow();

    final locEnabled = await widget.repository.getLocationsEnabled();
    List<Location> locs = [];
    List<StockByLocationReportData>? stockByLoc;
    List<InTransitTransfer> inTransit = [];
    List<TransferDiscrepancy> disc = [];

    if (locEnabled && perms.canViewAllReports) {
      locs = await widget.repository.listLocations();
      stockByLoc = await widget.repository.getStockByLocationReport();
      inTransit = await widget.repository.getInTransitTransfers();
      disc = await widget.repository.getDiscrepancies();
    }

    final sales = await widget.repository.getSalesReport(
      fromMs: fromMs,
      toMs: toMs,
      locationId: _selectedLocationId,
      ownUserId: ownUserId,
    );
    final stock = perms.canViewAllReports
        ? await widget.repository.getStockReport(
            locationId: _selectedLocationId,
          )
        : null;
    final salesByKind = await widget.repository.getSalesByKind(
      fromMs: fromMs,
      toMs: toMs,
      locationId: _selectedLocationId,
      ownUserId: ownUserId,
    );
    final matUsed = perms.canViewAllReports
        ? await widget.repository.getMaterialsUsed(
            fromMs: fromMs,
            toMs: toMs,
            locationId: _selectedLocationId,
          )
        : <MaterialUsedReportItem>[];

    final recMethod = await widget.repository.getReceivedTodayByMethod(
      ownUserId: ownUserId,
    );
    final recProvider = await widget.repository.getReceivedTodayByProvider(
      ownUserId: ownUserId,
    );
    final cashDrawer = await widget.repository.getCashExpectedInDrawer(
      ownUserId: ownUserId,
    );
    final revVsRec = perms.canViewAllReports
        ? await widget.repository.getRevenueVsReceivedVsNewDubeToday()
        : <String, int>{};
    final outDube = perms.canViewDube
        ? await widget.repository.getOutstandingDubeTotal()
        : 0;
    final overdueCount = perms.canViewDube
        ? await widget.repository.getOverdueCount()
        : 0;
    final cashFlow = perms.canManageCashFlow
        ? await widget.repository.getCashFlowSummary(startMs: fromMs, endMs: toMs)
        : CashFlowSummary.empty;

    if (mounted) {
      setState(() {
        _locationsEnabled = locEnabled;
        _locations = locs;
        _stockByLocationReport = stockByLoc;
        _inTransitTransfers = inTransit;
        _discrepancies = disc;
        _salesReport = sales;
        _stockReport = stock;
        _salesByKind = salesByKind;
        _materialsUsed = matUsed;
        _receivedByMethod = recMethod;
        _receivedByProvider = recProvider;
        _cashInDrawer = cashDrawer;
        _revenueVsReceivedVsNewDube = revVsRec;
        _outstandingDubeTotal = outDube;
        _overdueDubeCount = overdueCount;
        _cashFlow = cashFlow;
        _isLoading = false;
      });
    }
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 2),
      initialDateRange: _customDateRange ?? DateTimeRange(
        start: now.subtract(const Duration(days: 7)),
        end: now,
      ),
    );

    if (picked != null) {
      setState(() {
        _customDateRange = picked;
        _selectedRange = ReportRange.custom;
      });
      await _loadReport();
    }
  }

  String _getRangeLabel(bool isAm) {
    switch (_selectedRange) {
      case ReportRange.today:
        return isAm ? 'ዛሬ' : 'Today';
      case ReportRange.yesterday:
        return isAm ? 'ትላንት' : 'Yesterday';
      case ReportRange.week:
        return isAm ? 'ያለፉት 7 ቀናት' : 'Past 7 Days';
      case ReportRange.month:
        return isAm ? 'በዚህ ወር' : 'This Month';
      case ReportRange.custom:
        if (_customDateRange != null) {
          final f = DateFormat('MMM d');
          return '${f.format(_customDateRange!.start)} – ${f.format(_customDateRange!.end)}';
        }
        return isAm ? 'ምረጥ' : 'Custom';
    }
  }

  Future<void> _exportSalesReport() async {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final (fromMs, toMs) = _calculateTimeWindow();
    final file = await _exportService.exportSalesCsv(
      fromMs: fromMs,
      toMs: toMs,
      locationId: _selectedLocationId,
    );
    await _exportService.shareFile(
      file,
      subject: isAm
          ? 'የሽያጭ ሪፖርት (${_getRangeLabel(isAm)})'
          : 'Sales Report (${_getRangeLabel(isAm)})',
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (!_perms.canViewReports) {
      return Scaffold(
        appBar: AppBar(
          title: Text(isAm ? 'ሪፖርቶች እና ትንታኔ' : 'Reports & Analytics'),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_outline, size: 52, color: Theme.of(context).colorScheme.onSurfaceVariant),
                const SizedBox(height: 12),
                Text(
                  isAm ? 'የሪፖርት መዳረሻ የለዎትም' : 'Reports Access Restricted',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                Text(
                  isAm
                      ? 'የሱቁ ባለቤት የሪፖርት ፍቃድ ሲሰጥዎ እዚህ መመልከት ይችላሉ።'
                      : 'Ask the shop owner to enable report permissions for your account.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _perms.ownSalesOnly
              ? (isAm ? 'የእኔ የሽያጭ ሪፖርት' : 'My Sales Report')
              : (isAm ? 'ሪፖርቶች እና ትንታኔ' : 'Reports & Analytics'),
        ),
        actions: [
          if (_perms.canExport)
            IconButton(
              icon: const Icon(Icons.share_outlined),
              tooltip: isAm ? 'የሽያጭ CSV አውርድ' : 'Export Sales CSV',
              onPressed: _salesReport == null ? null : _exportSalesReport,
            ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadReport,
          ),
        ],
      ),
      body: Column(
        children: [
          // Range Filter Bar
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                _filterChip(isAm ? 'ዛሬ' : 'Today', ReportRange.today),
                const SizedBox(width: 6),
                _filterChip(isAm ? 'ትላንት' : 'Yesterday', ReportRange.yesterday),
                const SizedBox(width: 6),
                _filterChip(isAm ? 'ሳምንት' : 'Week', ReportRange.week),
                const SizedBox(width: 6),
                _filterChip(isAm ? 'ወር' : 'Month', ReportRange.month),
                const SizedBox(width: 6),
                ActionChip(
                  avatar: const Icon(Icons.calendar_month, size: 16),
                  label: Text(_selectedRange == ReportRange.custom && _customDateRange != null
                      ? _getRangeLabel(isAm)
                      : (isAm ? 'ምረጥ' : 'Custom')),
                  backgroundColor: _selectedRange == ReportRange.custom ? const Color(0xFF0F766E).withValues(alpha: 0.15) : null,
                  onPressed: _pickCustomRange,
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          if (_locationsEnabled && _perms.canViewAllReports) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  const Icon(Icons.location_on_outlined, size: 18, color: Color(0xFF0F766E)),
                  const SizedBox(width: 8),
                  Text(isAm ? 'ቦታ:' : 'Location:', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButton<String?>(
                      isExpanded: true,
                      value: _selectedLocationId,
                      underline: const SizedBox(),
                      items: [
                        DropdownMenuItem<String?>(
                          value: null,
                          child: Text(isAm ? 'ሁሉም ቦታዎች' : 'All Locations', style: const TextStyle(fontSize: 13)),
                        ),
                        ..._locations.map((l) => DropdownMenuItem<String?>(
                          value: l.id,
                          child: Text(l.name, style: const TextStyle(fontSize: 13)),
                        )),
                      ],
                      onChanged: (val) {
                        setState(() => _selectedLocationId = val);
                        _loadReport();
                      },
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
          ],

          if (_perms.canViewProfit)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF0F766E),
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(46),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (ctx) => ProfitScreen(
                        repository: widget.repository,
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.trending_up_rounded, size: 20),
                label: Text(
                  Localizations.localeOf(context).languageCode == 'om'
                      ? "Bu'aa Ilaali"
                      : (isAm ? 'ትርፍ እይ' : 'See Profit'),
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
            ),

          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : ((_salesReport?.salesCount ?? 0) == 0 && (!_perms.canViewAllReports || (_stockReport?.totalProductsCount ?? 0) == 0))
                    ? EmptyStateWidget(
                        icon: Icons.insights_outlined,
                        title: isAm ? 'ሪፖርት የሚሰራ ዳታ የለም' : 'No Report Data',
                        description: _perms.ownSalesOnly
                            ? (isAm
                                ? 'በዚህ ጊዜ ውስጥ በእርስዎ የተመዘገበ ሽያጭ የለም።'
                                : 'No sales recorded by you in this time period.')
                            : (isAm
                                ? 'ሽያጭ በማካሄድ ወይም ዕቃዎችን በማስገባት የእለት፣ የሳምንት እና የወር የንግድ ሪፖርቶችዎን እዚህ ይመልከቱ።'
                                : 'Start selling or adding products to view business performance reports.'),
                        primaryButtonLabel: isAm ? 'ወደ ኋላ ተመለስ' : 'Go Back',
                        primaryButtonIcon: Icons.arrow_back,
                        onPrimaryPressed: () => Navigator.of(context).pop(),
                        secondaryButtonLabel: _perms.isOwner ? (isAm ? 'የሙከራ ዕቃዎች ጫን' : 'Load Demo Data') : null,
                        secondaryButtonIcon: _perms.isOwner ? Icons.auto_awesome : null,
                        onSecondaryPressed: _perms.isOwner
                            ? () async {
                                final demoService = DemoDataService(repository: widget.repository);
                                await demoService.loadDemoProducts();
                                await _loadReport();
                              }
                            : null,
                      )
                    : RefreshIndicator(
                    onRefresh: _loadReport,
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        // Range indicator banner
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: isDark ? Theme.of(context).colorScheme.surfaceContainerHighest : Colors.grey.shade100,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.analytics_outlined, size: 18, color: Color(0xFF0F766E)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _perms.ownSalesOnly
                                      ? (isAm ? 'የእኔ ሽያጭ ሪፖርት: ${_getRangeLabel(isAm)}' : 'My Sales Only: ${_getRangeLabel(isAm)}')
                                      : (isAm ? 'ሪፖርት: ${_getRangeLabel(isAm)}' : 'Viewing: ${_getRangeLabel(isAm)}'),
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),

                        // Section 1: Sales Performance KPI Cards
                        _buildSalesKpiCards(),
                        const SizedBox(height: 18),

                        // Section 1.5: Payments & Cash Drawer & Dube (full report only)
                        if (_perms.canViewAllReports) ...[
                          _buildPaymentsAndDubeSection(),
                          const SizedBox(height: 18),
                        ],

                        // Section 1.6: Sales by Type
                        _buildSalesByTypeSection(),
                        const SizedBox(height: 18),

                        // Section 1.7: Materials Used (full report only)
                        if (_perms.canViewAllReports) ...[
                          _buildMaterialsUsedSection(),
                          const SizedBox(height: 18),
                        ],

                        // Section 2: Top Products by Revenue
                        _buildTopProductsSection(
                          title: isAm ? '🏆 በገቢ ቀዳሚ ዕቃዎች' : '🏆 Top Products by Revenue',
                          items: _salesReport?.topByRevenue ?? [],
                          isRevenue: true,
                        ),
                        const SizedBox(height: 16),

                        // Section 3: Top Products by Quantity
                        _buildTopProductsSection(
                          title: isAm ? '📦 በብዛት ቀዳሚ ዕቃዎች' : '📦 Top Products by Quantity',
                          items: _salesReport?.topByQuantity ?? [],
                          isRevenue: false,
                        ),
                        const SizedBox(height: 18),

                        // Section 4: Stock Valuation Report (full report only)
                        if (_perms.canViewAllReports) ...[
                          _buildStockValuationCard(),
                          const SizedBox(height: 18),
                        ],

                        if (_locationsEnabled && _perms.canViewAllReports) ...[
                          // Section 5: Stock by Location
                          _buildStockByLocationCard(),
                          const SizedBox(height: 18),

                          // Section 6: In-Transit Transfers
                          _buildInTransitCard(),
                          const SizedBox(height: 18),

                          // Section 7: Discrepancies
                          _buildDiscrepanciesCard(),
                          const SizedBox(height: 18),
                        ],
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(String label, ReportRange range) {
    final isSelected = _selectedRange == range;
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      onSelected: (selected) {
        if (selected) {
          setState(() => _selectedRange = range);
          _loadReport();
        }
      },
    );
  }

  Widget _buildSalesKpiCards() {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final report = _salesReport;
    final revCents = report?.totalRevenueCents ?? 0;
    final count = report?.salesCount ?? 0;
    final profitCents = report?.estimatedProfitCents;

    return Column(
      children: [
        Row(
          children: [
            // Revenue Card
            Expanded(
              child: Builder(builder: (ctx) {
                final isDark = Theme.of(ctx).brightness == Brightness.dark;
                final tokens = AppColors.successTokens(isDark);
                return Card(
                  elevation: isDark ? 0 : 1,
                  color: tokens.bg,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: isDark ? tokens.border : AppColors.outlineLight, width: 0.8),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isAm ? 'ጠቅላላ ገቢ' : 'Total Revenue',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: tokens.fg),
                        ),
                        const SizedBox(height: 6),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            MoneyFormatter.formatCents(revCents),
                            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: tokens.fg),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isAm ? '$count የተሸጡ ዕቃዎች' : '$count items sold',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: isDark ? tokens.fg.withValues(alpha: 0.85) : Colors.green.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ),
            // Estimated Profit Card (only if user has cost.view permission)
            if (_perms.canViewCost) ...[
              const SizedBox(width: 10),
              Expanded(
                child: Builder(builder: (ctx) {
                  final isDark = Theme.of(ctx).brightness == Brightness.dark;
                  final tokens = profitCents != null ? AppColors.infoTokens(isDark) : AppColors.neutralTokens(isDark);
                  return Card(
                    elevation: isDark ? 0 : 1,
                    color: tokens.bg,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: isDark ? tokens.border : AppColors.outlineLight, width: 0.8),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isAm ? 'የተገመተ ትርፍ' : 'Estimated Profit',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: tokens.fg,
                            ),
                          ),
                          const SizedBox(height: 6),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              profitCents != null ? MoneyFormatter.formatCents(profitCents) : 'N/A',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: tokens.fg,
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            profitCents != null
                                ? (isAm ? '${report?.itemsWithCostCount ?? 0} መግዣ ያላቸው' : '${report?.itemsWithCostCount ?? 0} items with cost')
                                : (isAm ? 'ለማየት የመግዣ ዋጋ ያስገቡ' : 'Set cost price to see'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: isDark ? tokens.fg.withValues(alpha: 0.85) : (profitCents != null ? Colors.blue.shade700 : Colors.grey.shade600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ),
            ],
          ],
        ),
        if ((report?.totalVatCents ?? 0) > 0) ...[
          const SizedBox(height: 10),
          Builder(builder: (ctx) {
            final isDark = Theme.of(ctx).brightness == Brightness.dark;
            final vatCents = report!.totalVatCents;
            final netRevCents = revCents - vatCents;
            return Card(
              elevation: isDark ? 0 : 1,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: Theme.of(ctx).colorScheme.outlineVariant, width: 0.8),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isAm ? 'የተሰበሰበ ቫት (15%)' : 'VAT Collected (15%)',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          MoneyFormatter.formatCents(vatCents),
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          isAm ? 'የሽያጭ ገቢ (ከቫት በፊት)' : 'Net Sales (Before VAT)',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          MoneyFormatter.formatCents(netRevCents),
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
        if (profitCents != null) ...[
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              isAm
                  ? '* ትርፉ አሁን ባለው የጥሬ ዕቃዎች መግዣ ዋጋ ላይ የተመሠረተ ነው።'
                  : '* Profit based on current raw material costs, not a historical cost snapshot.',
              style: TextStyle(
                fontSize: 10.5,
                fontStyle: FontStyle.italic,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSalesByTypeSection() {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final stockRev = _salesByKind['stockable']?.totalRevenueCents ?? 0;
    final servRev = _salesByKind['service']?.totalRevenueCents ?? 0;
    final consRev = _salesByKind['consumable']?.totalRevenueCents ?? 0;
    final stockCount = _salesByKind['stockable']?.salesCount ?? 0;
    final servCount = _salesByKind['service']?.salesCount ?? 0;
    final consCount = _salesByKind['consumable']?.salesCount ?? 0;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.category_outlined, color: Color(0xFF0F766E), size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isAm ? 'ሽያጭ በዓይነት' : 'Sales by Type',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF064E3B).withValues(alpha: 0.35) : Colors.green.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: isDark ? Border.all(color: const Color(0xFF047857)) : null,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('📦 Products', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            MoneyFormatter.formatCents(stockRev),
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                              color: isDark ? const Color(0xFF4ADE80) : Colors.green.shade900,
                            ),
                          ),
                        ),
                        Text(
                          '$stockCount sold',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF1E3A8A).withValues(alpha: 0.35) : Colors.blue.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: isDark ? Border.all(color: const Color(0xFF1D4ED8)) : null,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('🛠 Services', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            MoneyFormatter.formatCents(servRev),
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                              color: isDark ? const Color(0xFF60A5FA) : Colors.blue.shade900,
                            ),
                          ),
                        ),
                        Text(
                          '$servCount sold',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF581C87).withValues(alpha: 0.35) : Colors.purple.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: isDark ? Border.all(color: const Color(0xFF7E22CE)) : null,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('🧪 Consumables', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            MoneyFormatter.formatCents(consRev),
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                              color: isDark ? const Color(0xFFC084FC) : Colors.purple.shade900,
                            ),
                          ),
                        ),
                        Text(
                          '$consCount sold',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMaterialsUsedSection() {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.inventory_2_outlined, color: Color(0xFF0F766E), size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isAm ? 'ጥቅም ላይ የዋሉ ጥሬ ዕቃዎች' : 'Materials Used',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_materialsUsed.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  isAm
                      ? 'በዚህ ወቅት ጥቅም ላይ የዋለ ጥሬ ዕቃ የለም'
                      : 'No raw materials consumed in this period',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 13,
                  ),
                ),
              )
            else
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _materialsUsed.length,
                separatorBuilder: (_, __) => const Divider(height: 12),
                itemBuilder: (context, idx) {
                  final mat = _materialsUsed[idx];
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          mat.productName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${QuantityFormatter.formatDisplay(mat.totalConsumedMilli)} ${mat.unit}',
                        style: TextStyle(
                          fontSize: 13,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Text(
                        MoneyFormatter.formatCents(mat.totalCostCents),
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPaymentsAndDubeSection() {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final cashRec = _receivedByMethod['cash'] ?? 0;
    final bankRec = _receivedByMethod['bank'] ?? 0;
    final walletRec = _receivedByMethod['wallet'] ?? 0;

    final rev = _revenueVsReceivedVsNewDube['revenue_cents'] ?? 0;
    final received = _revenueVsReceivedVsNewDube['money_received_cents'] ?? 0;
    final newDube = _revenueVsReceivedVsNewDube['new_dube_cents'] ?? 0;

    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.payments_outlined, color: Color(0xFF0F766E), size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isAm ? 'ክፍያዎች እና ካዝና' : 'Payments & Cash Drawer',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Cash Drawer & Outstanding Dube
            Builder(builder: (ctx) {
              final isDark = Theme.of(ctx).brightness == Brightness.dark;
              final cashTokens = AppColors.infoTokens(isDark);
              final dubeTokens = AppColors.warningTokens(isDark);
              return Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: cashTokens.bg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: cashTokens.border, width: 0.8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Cash in Drawer (Net)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: cashTokens.fg),
                          ),
                          const SizedBox(height: 4),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              MoneyFormatter.formatCents(_cashInDrawer),
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: cashTokens.fg),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: dubeTokens.bg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: dubeTokens.border, width: 0.8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Outstanding Dube',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: dubeTokens.fg),
                          ),
                          const SizedBox(height: 4),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              MoneyFormatter.formatCents(_outstandingDubeTotal),
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: dubeTokens.fg),
                            ),
                          ),
                          if (_overdueDubeCount > 0)
                            Text(
                              '$_overdueDubeCount overdue',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                color: isDark ? const Color(0xFFF87171) : Colors.red,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            }),
            const SizedBox(height: 14),

            // Methods Breakdown
            Text(
              Localizations.localeOf(context).languageCode == 'om'
                  ? 'Kaffaltii Har\'aa Malleeniin:'
                  : (isAm ? 'የዛሬ ገቢ በክፍያ ዘዴ፦' : 'Received Today by Method:'),
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  Localizations.localeOf(context).languageCode == 'om'
                      ? '💵 Qarshii Callaa: ${MoneyFormatter.formatCents(cashRec)}'
                      : (isAm ? '💵 ጥሬ ገንዘብ: ${MoneyFormatter.formatCents(cashRec)}' : '💵 Cash: ${MoneyFormatter.formatCents(cashRec)}'),
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                ),
                Text(
                  Localizations.localeOf(context).languageCode == 'om'
                      ? '🏦 Baankii: ${MoneyFormatter.formatCents(bankRec)}'
                      : (isAm ? '🏦 ባንክ: ${MoneyFormatter.formatCents(bankRec)}' : '🏦 Bank: ${MoneyFormatter.formatCents(bankRec)}'),
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                ),
                Text(
                  Localizations.localeOf(context).languageCode == 'om'
                      ? '📱 Waaleettii: ${MoneyFormatter.formatCents(walletRec)}'
                      : (isAm ? '📱 ዋሌት: ${MoneyFormatter.formatCents(walletRec)}' : '📱 Wallet: ${MoneyFormatter.formatCents(walletRec)}'),
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                ),
              ],
            ),

            if (_receivedByProvider.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                Localizations.localeOf(context).languageCode == 'om'
                    ? 'Baankii fi Waaleettiin:'
                    : (isAm ? 'በባንክ እና ዋሌት አቅራቢ፦' : 'By Bank and Wallet Provider:'),
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: _receivedByProvider.entries.map((e) {
                  return Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('${e.key}: ${MoneyFormatter.formatCents(e.value)}', style: const TextStyle(fontSize: 11)),
                  );
                }).toList(),
              ),
            ],

            const Divider(height: 20),

            // Comparison: Revenue vs Received vs New Dube
            const Text('Today: Revenue vs Received vs New Dube:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            const SizedBox(height: 8),
            Builder(builder: (ctx) {
              final isDark = Theme.of(ctx).brightness == Brightness.dark;
              return Row(
                children: [
                  _buildSummaryCol('Sales Revenue', rev, Theme.of(ctx).colorScheme.onSurface),
                  const SizedBox(width: 6),
                  _buildSummaryCol('Money Received', received, isDark ? const Color(0xFF4ADE80) : Colors.green.shade800),
                  const SizedBox(width: 6),
                  _buildSummaryCol('New Dube', newDube, isDark ? const Color(0xFFFB923C) : Colors.deepOrange.shade800),
                ],
              );
            }),

            const Divider(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  '💸 Extra Incomes & Expenses:',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  icon: const Icon(Icons.open_in_new, size: 14),
                  label: const Text('Manage', style: TextStyle(fontSize: 12)),
                  onPressed: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (ctx) => IncomeExpenseScreen(repository: widget.repository),
                      ),
                    );
                    _loadReport();
                  },
                ),
              ],
            ),
            const SizedBox(height: 4),
            Builder(builder: (ctx) {
              final isDark = Theme.of(ctx).brightness == Brightness.dark;
              final netColor = _cashFlow.netCents >= 0
                  ? (isDark ? const Color(0xFF4ADE80) : Colors.green.shade800)
                  : (isDark ? const Color(0xFFF87171) : Colors.red.shade800);
              return Row(
                children: [
                  _buildSummaryCol('Extra Income', _cashFlow.totalIncomeCents, isDark ? const Color(0xFF4ADE80) : Colors.green.shade800),
                  const SizedBox(width: 6),
                  _buildSummaryCol('Extra Expenses', _cashFlow.totalExpenseCents, isDark ? const Color(0xFFF87171) : Colors.red.shade800),
                  const SizedBox(width: 6),
                  _buildSummaryCol('Net Extra', _cashFlow.netCents, netColor),
                ],
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryCol(String label, int cents, Color color) {
    return Expanded(
      child: Column(
        children: [
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              MoneyFormatter.formatCents(cents),
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: color),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopProductsSection({
    required String title,
    required List<TopProductItem> items,
    required bool isRevenue,
  }) {
    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 12),
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text('No sales recorded in this period.', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13)),
              )
            else
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: items.length,
                separatorBuilder: (_, __) => const Divider(height: 10),
                itemBuilder: (context, index) {
                  final item = items[index];
                  final rank = index + 1;
                  final qtyFormatted = QuantityFormatter.formatDisplay(item.totalQtyMilli);
                  final revFormatted = MoneyFormatter.formatCents(item.totalRevenueCents);

                  final isDark = Theme.of(context).brightness == Brightness.dark;
                  final Color rankBg;
                  final Color rankFg;
                  if (rank == 1) {
                    rankBg = isDark ? const Color(0xFF78350F) : Colors.amber.shade200;
                    rankFg = isDark ? const Color(0xFFFBBF24) : Colors.brown.shade900;
                  } else if (rank == 2) {
                    rankBg = isDark ? const Color(0xFF334155) : Colors.grey.shade300;
                    rankFg = isDark ? const Color(0xFFF1F5F9) : Colors.grey.shade900;
                  } else {
                    rankBg = Theme.of(context).colorScheme.primary.withValues(alpha: 0.15);
                    rankFg = Theme.of(context).colorScheme.primary;
                  }

                  return Row(
                    children: [
                      CircleAvatar(
                        radius: 12,
                        backgroundColor: rankBg,
                        child: Text(
                          '$rank',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: rankFg),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          item.productName,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            isRevenue ? revFormatted : '$qtyFormatted ${item.unit}',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                          ),
                          Text(
                            isRevenue ? '$qtyFormatted ${item.unit}' : revFormatted,
                            style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStockValuationCard() {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final stock = _stockReport;
    final totalCost = stock?.totalValueCostCents ?? 0;
    final totalSell = stock?.totalValueSellCents ?? 0;
    final lowCount = stock?.lowStockCount ?? 0;
    final outCount = stock?.outOfStockCount ?? 0;
    final totalCount = stock?.totalProductsCount ?? 0;

    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.inventory_2_outlined, size: 20, color: Color(0xFF0F766E)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isAm ? 'የስቶክ ዋጋ' : 'Inventory Stock Valuation',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Values
            Builder(builder: (ctx) {
              final isDark = Theme.of(ctx).brightness == Brightness.dark;
              return Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: isDark ? Theme.of(ctx).colorScheme.surfaceContainerHighest : Colors.grey.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Theme.of(ctx).colorScheme.outline),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isAm ? 'ጠቅላላ ዋጋ (በመግዣ)' : 'Total Value (Cost)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: Theme.of(ctx).colorScheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 4),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              MoneyFormatter.formatCents(totalCost),
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: isDark ? Colors.deepOrange.withValues(alpha: 0.2) : Colors.deepOrange.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: isDark ? Colors.deepOrange.shade700 : Colors.deepOrange.shade100),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isAm ? 'ጠቅላላ ዋጋ (በመሸጫ)' : 'Total Value (Retail)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: isDark ? const Color(0xFFFB923C) : Colors.deepOrange.shade900,
                            ),
                          ),
                          const SizedBox(height: 4),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              MoneyFormatter.formatCents(totalSell),
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                                color: isDark ? const Color(0xFFFB923C) : Colors.deepOrange.shade900,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            }),
            const SizedBox(height: 12),

            // Breakdown
            Builder(builder: (ctx) {
              final isDark = Theme.of(ctx).brightness == Brightness.dark;
              return Wrap(
                spacing: 12,
                runSpacing: 6,
                children: [
                  Text(
                    isAm ? 'ጠቅላላ ዕቃዎች: $totalCount' : 'Total Products: $totalCount',
                    style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant),
                  ),
                  if (lowCount > 0)
                    Text(
                      isAm ? '⚠️ $lowCount ያለቀባቸው' : '⚠️ $lowCount low stock',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: isDark ? const Color(0xFFFBBF24) : Colors.amber.shade900,
                      ),
                    ),
                  if (outCount > 0)
                    Text(
                      isAm ? '🔴 $outCount ያለቁ' : '🔴 $outCount out of stock',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: isDark ? const Color(0xFFF87171) : Colors.red,
                      ),
                    ),
                ],
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget _buildStockByLocationCard() {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final report = _stockByLocationReport ?? [];

    // Aggregate stock by location
    final locTotals = <String, ({String kind, int unitsMilli})>{};
    for (final item in report) {
      for (final loc in item.locations) {
        final existing = locTotals[loc.locationName];
        locTotals[loc.locationName] = (
          kind: loc.locationKind,
          unitsMilli: (existing?.unitsMilli ?? 0) + loc.stockMilli,
        );
      }
    }

    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.warehouse_rounded, size: 20, color: Color(0xFF0F766E)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isAm ? 'የስቶክ ክፍፍል በቦታ' : 'Stock by Location',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (locTotals.isEmpty)
              Text(
                isAm ? 'ምንም የስቶክ መረጃ የለም።' : 'No location stock data available.',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
              )
            else
              ...locTotals.entries.map((e) {
                final isWarehouse = e.value.kind == 'warehouse';
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Icon(
                        isWarehouse ? Icons.warehouse_outlined : Icons.storefront_outlined,
                        color: const Color(0xFF0F766E),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          e.key,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        isAm
                            ? '${QuantityFormatter.formatDisplay(e.value.unitsMilli)} ፍሬ'
                            : '${QuantityFormatter.formatDisplay(e.value.unitsMilli)} units',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Color(0xFF0F766E)),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildInTransitCard() {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final warningTokens = AppColors.warningTokens(isDark);
    final inTransit = _inTransitTransfers;

    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.local_shipping_outlined, size: 20, color: Color(0xFF0F766E)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isAm ? 'በመንገድ ላይ ያሉ ዝውውሮች' : 'In Transit',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
                if (inTransit.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: warningTokens.bg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: warningTokens.border),
                    ),
                    child: Text(
                      '${inTransit.length}',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: warningTokens.fg),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            if (inTransit.isEmpty)
              Text(
                isAm
                    ? 'ምንም በመንገድ ላይ ያለ ዝውውር የለም'
                    : 'No shipments currently in transit',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
              )
            else
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: inTransit.length,
                separatorBuilder: (_, __) => const Divider(height: 12),
                itemBuilder: (context, index) {
                  final t = inTransit[index];
                  final timeStr = DateFormat('MMM d, HH:mm').format(
                    DateTime.fromMillisecondsSinceEpoch(t.sentAtMs),
                  );

                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.productName,
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                            ),
                            Text(
                              '${t.fromLocationName} ➔ ${t.toLocationName} • $timeStr',
                              style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${QuantityFormatter.formatDisplay(t.qtyMilli)} ${t.unit}',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: Color(0xFF0F766E)),
                      ),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDiscrepanciesCard() {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final disc = _discrepancies;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Card(
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 20,
                  color: disc.isNotEmpty
                      ? (isDark ? const Color(0xFFFBBF24) : Colors.amber.shade900)
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isAm ? 'የዝውውር ልዩነቶች' : 'Transfer Discrepancies',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
                if (disc.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF78350F) : Colors.amber.shade100,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '${disc.length}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: isDark ? const Color(0xFFFBBF24) : Colors.amber.shade900,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            if (disc.isEmpty)
              Text(
                isAm
                    ? 'ምንም የዝውውር ልዩነት አልተመዘገበም'
                    : 'No discrepancies reported',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
              )
            else
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: disc.length,
                separatorBuilder: (_, __) => const Divider(height: 12),
                itemBuilder: (context, index) {
                  final d = disc[index];
                  final diff = d.diffMilli;
                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              d.productName,
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                            ),
                            Text(
                              'Sent: ${QuantityFormatter.formatDisplay(d.sentQtyMilli)} • Recv: ${QuantityFormatter.formatDisplay(d.receivedQtyMilli)}',
                              style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.onSurfaceVariant),
                            ),
                            if (d.reason != null && d.reason!.isNotEmpty)
                              Text(
                                'Reason: ${d.reason}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontStyle: FontStyle.italic,
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${diff > 0 ? "+" : ""}${QuantityFormatter.formatDisplay(diff)} ${d.unit}',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          color: diff < 0
                              ? (isDark ? const Color(0xFFF87171) : Colors.red.shade800)
                              : (isDark ? const Color(0xFFFB923C) : Colors.orange.shade800),
                        ),
                      ),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
