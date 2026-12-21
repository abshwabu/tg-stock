import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../database/app_database.dart';
import '../../database/cash_flow_entry.dart';
import '../../repositories/ledger_repository.dart';
import '../../services/export_service.dart';
import '../../utils/money_formatter.dart';
import '../../utils/quantity_formatter.dart';
import '../theme.dart';

enum ProfitTimeFilter {
  today,
  yesterday,
  day,
  week,
  range,
}

class ProfitScreen extends StatefulWidget {
  final LedgerRepository repository;

  const ProfitScreen({super.key, required this.repository});

  @override
  State<ProfitScreen> createState() => _ProfitScreenState();
}

class _ProfitScreenState extends State<ProfitScreen> {
  ProfitTimeFilter _selectedFilter = ProfitTimeFilter.today;
  DateTime? _selectedDay;
  DateTimeRange? _selectedRange;

  bool _isLoading = true;
  bool _isExporting = false;
  bool _locationsEnabled = false;
  List<Location> _locations = [];
  String? _selectedLocationId;

  ProfitReportData? _report;
  late final ExportService _exportService;

  @override
  void initState() {
    super.initState();
    _exportService = ExportService(repository: widget.repository);
    _loadProfit();
  }

  String _t({required String en, required String am, required String om}) {
    final code = Localizations.localeOf(context).languageCode;
    if (code == 'om') return om;
    if (code == 'am') return am;
    return en;
  }

  (int, int) _calculateTimeWindow() {
    final now = DateTime.now();
    switch (_selectedFilter) {
      case ProfitTimeFilter.today:
        final start = DateTime(now.year, now.month, now.day);
        final end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);
        return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);

      case ProfitTimeFilter.yesterday:
        final yest = now.subtract(const Duration(days: 1));
        final start = DateTime(yest.year, yest.month, yest.day);
        final end = DateTime(yest.year, yest.month, yest.day, 23, 59, 59, 999);
        return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);

      case ProfitTimeFilter.day:
        final d = _selectedDay ?? now;
        final start = DateTime(d.year, d.month, d.day);
        final end = DateTime(d.year, d.month, d.day, 23, 59, 59, 999);
        return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);

      case ProfitTimeFilter.week:
        final start = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 6));
        final end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);
        return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);

      case ProfitTimeFilter.range:
        if (_selectedRange != null) {
          final start = DateTime(
            _selectedRange!.start.year,
            _selectedRange!.start.month,
            _selectedRange!.start.day,
          );
          final end = DateTime(
            _selectedRange!.end.year,
            _selectedRange!.end.month,
            _selectedRange!.end.day,
            23,
            59,
            59,
            999,
          );
          return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);
        }
        final start = DateTime(now.year, now.month, now.day);
        final end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);
        return (start.toUtc().millisecondsSinceEpoch, end.toUtc().millisecondsSinceEpoch);
    }
  }

  String _getPeriodLabel() {
    switch (_selectedFilter) {
      case ProfitTimeFilter.today:
        return _t(en: 'Today', am: 'ዛሬ', om: "Har'a");
      case ProfitTimeFilter.yesterday:
        return _t(en: 'Yesterday', am: 'ትላንት', om: 'Kaleessa');
      case ProfitTimeFilter.day:
        if (_selectedDay != null) {
          return DateFormat('MMM d, yyyy').format(_selectedDay!);
        }
        return _t(en: 'Day', am: 'ቀን', om: 'Guyyaa');
      case ProfitTimeFilter.week:
        return _t(en: 'Past 7 Days', am: 'ያለፉት 7 ቀናት', om: 'Guyyoota 7 Darban');
      case ProfitTimeFilter.range:
        if (_selectedRange != null) {
          final f = DateFormat('MMM d, yyyy');
          return '${f.format(_selectedRange!.start)} - ${f.format(_selectedRange!.end)}';
        }
        return _t(en: 'Date Range', am: 'የቀን ገደብ', om: 'Daangaa Guyyaa');
    }
  }

  Future<void> _loadProfit() async {
    setState(() => _isLoading = true);
    final (fromMs, toMs) = _calculateTimeWindow();

    final locEnabled = await widget.repository.getLocationsEnabled();
    List<Location> locs = [];
    if (locEnabled) {
      locs = await widget.repository.listLocations();
    }

    final report = await widget.repository.getProfitReport(
      fromMs: fromMs,
      toMs: toMs,
      locationId: _selectedLocationId,
    );

    if (mounted) {
      setState(() {
        _locationsEnabled = locEnabled;
        _locations = locs;
        _report = report;
        _isLoading = false;
      });
    }
  }

  Future<void> _pickSingleDay() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDay ?? now,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 2),
    );
    if (picked != null) {
      setState(() {
        _selectedDay = picked;
        _selectedFilter = ProfitTimeFilter.day;
      });
      await _loadProfit();
    }
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 2),
      initialDateRange: _selectedRange ??
          DateTimeRange(
            start: now.subtract(const Duration(days: 6)),
            end: now,
          ),
    );
    if (picked != null) {
      setState(() {
        _selectedRange = picked;
        _selectedFilter = ProfitTimeFilter.range;
      });
      await _loadProfit();
    }
  }

  Future<void> _exportReport() async {
    final report = _report;
    if (report == null || _isExporting) return;

    setState(() => _isExporting = true);
    try {
      final periodLabel = _getPeriodLabel();
      final file = await _exportService.exportProfitCsv(
        report: report,
        periodLabel: periodLabel,
        locationId: _selectedLocationId,
      );
      if (!mounted) return;
      await _exportService.shareFile(
        file,
        subject: _t(
          en: 'Profit Report ($periodLabel)',
          am: 'የትርፍ ሪፖርት ($periodLabel)',
          om: 'Gabaasa Bu\'aa ($periodLabel)',
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Export failed: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final report = _report;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _t(en: 'Profit & Loss', am: 'ትርፍ እና ኪሳራ', om: 'Bu\'aa fi Kasaaraa'),
        ),
        actions: [
          IconButton(
            icon: _isExporting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download_rounded),
            tooltip: _t(
              en: 'Export Detailed CSV',
              am: 'ዝርዝር CSV አውርድ',
              om: 'CSV Bal\'aa Baasi',
            ),
            onPressed: (report == null || _isExporting) ? null : _exportReport,
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadProfit,
          ),
        ],
      ),
      body: Column(
        children: [
          // Time Filter Bar
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                _filterChip(
                  _t(en: 'Today', am: 'ዛሬ', om: "Har'a"),
                  ProfitTimeFilter.today,
                ),
                const SizedBox(width: 6),
                _filterChip(
                  _t(en: 'Yesterday', am: 'ትላንት', om: 'Kaleessa'),
                  ProfitTimeFilter.yesterday,
                ),
                const SizedBox(width: 6),
                ActionChip(
                  avatar: const Icon(Icons.today_rounded, size: 16),
                  label: Text(
                    _selectedFilter == ProfitTimeFilter.day && _selectedDay != null
                        ? DateFormat('MMM d').format(_selectedDay!)
                        : _t(en: 'Day', am: 'ቀን', om: 'Guyyaa'),
                  ),
                  backgroundColor: _selectedFilter == ProfitTimeFilter.day
                      ? const Color(0xFF0F766E).withValues(alpha: 0.15)
                      : null,
                  onPressed: _pickSingleDay,
                ),
                const SizedBox(width: 6),
                _filterChip(
                  _t(en: 'Week', am: 'ሳምንት', om: 'Torban'),
                  ProfitTimeFilter.week,
                ),
                const SizedBox(width: 6),
                ActionChip(
                  avatar: const Icon(Icons.date_range_rounded, size: 16),
                  label: Text(
                    _selectedFilter == ProfitTimeFilter.range && _selectedRange != null
                        ? '${DateFormat('MMM d').format(_selectedRange!.start)} – ${DateFormat('MMM d').format(_selectedRange!.end)}'
                        : _t(en: 'Range', am: 'የቀን ገደብ', om: 'Daangaa'),
                  ),
                  backgroundColor: _selectedFilter == ProfitTimeFilter.range
                      ? const Color(0xFF0F766E).withValues(alpha: 0.15)
                      : null,
                  onPressed: _pickDateRange,
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          if (_locationsEnabled) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  const Icon(Icons.location_on_outlined, size: 18, color: Color(0xFF0F766E)),
                  const SizedBox(width: 8),
                  Text(
                    _t(en: 'Location:', am: 'ቦታ:', om: 'Iddoo:'),
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButton<String?>(
                      isExpanded: true,
                      value: _selectedLocationId,
                      underline: const SizedBox(),
                      items: [
                        DropdownMenuItem<String?>(
                          value: null,
                          child: Text(
                            _t(en: 'All Locations', am: 'ሁሉም ቦታዎች', om: 'Iddoo Hunda'),
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                        ..._locations.map(
                          (l) => DropdownMenuItem<String?>(
                            value: l.id,
                            child: Text(l.name, style: const TextStyle(fontSize: 13)),
                          ),
                        ),
                      ],
                      onChanged: (val) {
                        setState(() => _selectedLocationId = val);
                        _loadProfit();
                      },
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
          ],

          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : report == null
                    ? const SizedBox.shrink()
                    : RefreshIndicator(
                        onRefresh: _loadProfit,
                        child: ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            // Period Banner
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Theme.of(context).colorScheme.surfaceContainerHighest
                                    : Colors.grey.shade100,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.calendar_today_rounded,
                                      size: 16, color: Color(0xFF0F766E)),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _t(
                                        en: 'Period: ${_getPeriodLabel()}',
                                        am: 'ጊዜ: ${_getPeriodLabel()}',
                                        om: 'Yeroo: ${_getPeriodLabel()}',
                                      ),
                                      style: const TextStyle(
                                          fontWeight: FontWeight.bold, fontSize: 13),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 14),

                            // Net Profit Summary Card
                            _buildSummaryCard(report, isDark),
                            const SizedBox(height: 12),

                            // Export Detailed CSV button
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size.fromHeight(46),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              onPressed: _isExporting ? null : _exportReport,
                              icon: const Icon(Icons.file_download_outlined, size: 20),
                              label: Text(
                                _t(
                                  en: 'Export Detailed Profit Report (CSV)',
                                  am: 'ዝርዝር የትርፍ ሪፖርት አውርድ (CSV)',
                                  om: 'Gabaasa Bu\'aa Bal\'aa Baasi (CSV)',
                                ),
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ),
                            const SizedBox(height: 20),

                            // Sales & Inventory Costs Section
                            _buildSalesSection(report.saleLines, isDark),
                            const SizedBox(height: 16),

                            // Consumed Materials Section (if any)
                            if (report.materialLines.isNotEmpty) ...[
                              _buildMaterialsSection(report.materialLines, isDark),
                              const SizedBox(height: 16),
                            ],

                            // Other Income Section
                            _buildCashFlowSection(
                              title: _t(
                                en: 'Other Income',
                                am: 'ሌሎች ገቢዎች',
                                om: 'Galiiwwan Biroo',
                              ),
                              entries: report.incomeEntries,
                              isIncome: true,
                              isDark: isDark,
                            ),
                            const SizedBox(height: 16),

                            // Other Expenses Section
                            _buildCashFlowSection(
                              title: _t(
                                en: 'Other Expenses',
                                am: 'ሌሎች ወጪዎች',
                                om: 'Baasiiwwan Biroo',
                              ),
                              entries: report.expenseEntries,
                              isIncome: false,
                              isDark: isDark,
                            ),
                            const SizedBox(height: 24),
                          ],
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(String label, ProfitTimeFilter filter) {
    final isSelected = _selectedFilter == filter;
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      selectedColor: const Color(0xFF0F766E).withValues(alpha: 0.2),
      onSelected: (selected) {
        if (selected) {
          setState(() => _selectedFilter = filter);
          _loadProfit();
        }
      },
    );
  }

  Widget _buildSummaryCard(ProfitReportData report, bool isDark) {
    final isProfit = report.netProfitCents >= 0;
    final tokens = isProfit ? AppColors.successTokens(isDark) : AppColors.dangerTokens(isDark);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isProfit ? Icons.trending_up_rounded : Icons.trending_down_rounded,
                color: tokens.fg,
                size: 22,
              ),
              const SizedBox(width: 8),
              Text(
                _t(en: 'NET PROFIT', am: 'የተጣራ ትርፍ', om: 'BU\'AA QULQULLUU'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.6,
                  color: tokens.fg,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            MoneyFormatter.formatCents(report.netProfitCents),
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.bold,
              color: tokens.fg,
            ),
          ),
          const SizedBox(height: 14),
          const Divider(height: 1),
          const SizedBox(height: 12),
          _summaryRow(
            label: _t(en: 'Sales Revenue', am: 'የሽያጭ ገቢ', om: 'Galii Gurgurtaa'),
            amountCents: report.totalSalesRevenueCents,
            prefix: '+',
            isDark: isDark,
          ),
          const SizedBox(height: 6),
          _summaryRow(
            label: _t(
              en: 'Inventory Cost (COGS)',
              am: 'የዕቃ ወጪ (COGS)',
              om: 'Gatii Meeshaa (COGS)',
            ),
            amountCents: report.totalInventoryCostCents,
            prefix: '-',
            isDark: isDark,
            valueColor: isDark ? const Color(0xFFFCA5A5) : Colors.red.shade700,
          ),
          if (report.totalConsumedMaterialCostCents > 0) ...[
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 2),
              child: Text(
                _t(
                  en: 'Includes ${MoneyFormatter.formatCents(report.totalConsumedMaterialCostCents)} consumed materials',
                  am: '${MoneyFormatter.formatCents(report.totalConsumedMaterialCostCents)} ጥቅም ላይ የዋሉ ጥሬ ዕቃዎችን ያካትታል',
                  om: 'Meeshaalee itti fayyadaman ${MoneyFormatter.formatCents(report.totalConsumedMaterialCostCents)} dabalata',
                ),
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
          const SizedBox(height: 6),
          const Divider(height: 1),
          const SizedBox(height: 6),
          _summaryRow(
            label: _t(en: 'Gross Profit', am: 'አጠቃላይ ትርፍ', om: 'Bu\'aa Waliigalaa'),
            amountCents: report.grossProfitCents,
            isBold: true,
            isDark: isDark,
          ),
          const SizedBox(height: 8),
          _summaryRow(
            label: _t(en: 'Other Income', am: 'ሌሎች ገቢዎች', om: 'Galiiwwan Biroo'),
            amountCents: report.totalOtherIncomeCents,
            prefix: '+',
            isDark: isDark,
            valueColor: isDark ? const Color(0xFF6EE7B7) : Colors.green.shade700,
          ),
          const SizedBox(height: 6),
          _summaryRow(
            label: _t(en: 'Other Expenses', am: 'ሌሎች ወጪዎች', om: 'Baasiiwwan Biroo'),
            amountCents: report.totalOtherExpenseCents,
            prefix: '-',
            isDark: isDark,
            valueColor: isDark ? const Color(0xFFFCA5A5) : Colors.red.shade700,
          ),
        ],
      ),
    );
  }

  Widget _summaryRow({
    required String label,
    required int amountCents,
    String prefix = '',
    bool isBold = false,
    Color? valueColor,
    required bool isDark,
  }) {
    final defaultColor = isDark ? Colors.white : Colors.black87;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: isBold ? FontWeight.bold : FontWeight.w500,
            color: defaultColor,
          ),
        ),
        Text(
          '$prefix${MoneyFormatter.formatCents(amountCents)}',
          style: TextStyle(
            fontSize: 13,
            fontWeight: isBold ? FontWeight.bold : FontWeight.w600,
            color: valueColor ?? defaultColor,
          ),
        ),
      ],
    );
  }

  Widget _buildSalesSection(List<ProfitSaleLine> lines, bool isDark) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Theme.of(context).dividerColor),
      ),
      child: ExpansionTile(
        initiallyExpanded: lines.isNotEmpty && lines.length <= 10,
        leading: const Icon(Icons.point_of_sale_rounded, color: Color(0xFF0F766E)),
        title: Text(
          _t(
            en: 'Sales & Inventory Costs (${lines.length})',
            am: 'ሽያጭ እና የዕቃ ወጪ (${lines.length})',
            om: 'Gurgurtaa fi Gatii Meeshaa (${lines.length})',
          ),
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
        ),
        children: lines.isEmpty
            ? [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    _t(
                      en: 'No sales in this period.',
                      am: 'በዚህ ጊዜ ውስጥ ሽያጭ የለም።',
                      om: 'Yeroo kana keessa gurgurtaan hin jiru.',
                    ),
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              ]
            : lines.map((s) {
                final dt = DateTime.fromMillisecondsSinceEpoch(s.createdAtMs).toLocal();
                final qty = QuantityFormatter.formatDisplay(s.qtyMilli);
                final profitColor = s.profitCents >= 0
                    ? (isDark ? const Color(0xFF6EE7B7) : Colors.green.shade700)
                    : (isDark ? const Color(0xFFFCA5A5) : Colors.red.shade700);
                return ListTile(
                  dense: true,
                  title: Text(
                    s.productName,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  subtitle: Text(
                    '${DateFormat('MMM d, HH:mm').format(dt)} • $qty ${s.unit} • '
                    '${_t(en: 'Cost', am: 'ወጪ', om: 'Gatii')}: ${MoneyFormatter.formatCents(s.totalCostCents)}',
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        MoneyFormatter.formatCents(s.revenueCents),
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                      Text(
                        '${s.profitCents >= 0 ? '+' : ''}${MoneyFormatter.formatCents(s.profitCents)}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: profitColor,
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
      ),
    );
  }

  Widget _buildMaterialsSection(List<ProfitMaterialLine> lines, bool isDark) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Theme.of(context).dividerColor),
      ),
      child: ExpansionTile(
        leading: const Icon(Icons.layers_outlined, color: Colors.orange),
        title: Text(
          _t(
            en: 'Consumed Materials (${lines.length})',
            am: 'ጥቅም ላይ የዋሉ ጥሬ ዕቃዎች (${lines.length})',
            om: 'Meeshaalee Itti Fayyadaman (${lines.length})',
          ),
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
        ),
        children: lines.map((m) {
          final dt = DateTime.fromMillisecondsSinceEpoch(m.createdAtMs).toLocal();
          final qty = QuantityFormatter.formatDisplay(m.qtyMilli);
          return ListTile(
            dense: true,
            title: Text(
              m.productName,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
            subtitle: Text(
              '${DateFormat('MMM d, HH:mm').format(dt)} • $qty ${m.unit}',
              style: const TextStyle(fontSize: 11),
            ),
            trailing: Text(
              '-${MoneyFormatter.formatCents(m.totalCostCents)}',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 12,
                color: isDark ? const Color(0xFFFCA5A5) : Colors.red.shade700,
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildCashFlowSection({
    required String title,
    required List<CashFlowEntry> entries,
    required bool isIncome,
    required bool isDark,
  }) {
    final accent = isIncome
        ? (isDark ? const Color(0xFF6EE7B7) : Colors.green.shade700)
        : (isDark ? const Color(0xFFFCA5A5) : Colors.red.shade700);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Theme.of(context).dividerColor),
      ),
      child: ExpansionTile(
        initiallyExpanded: entries.isNotEmpty && entries.length <= 10,
        leading: Icon(
          isIncome ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded,
          color: accent,
        ),
        title: Text(
          '$title (${entries.length})',
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
        ),
        children: entries.isEmpty
            ? [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    _t(
                      en: 'No entries in this period.',
                      am: 'በዚህ ጊዜ ውስጥ ምንም ምዝገባ የለም።',
                      om: 'Yeroo kana keessa galmeen hin jiru.',
                    ),
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              ]
            : entries.map((e) {
                final dt = DateTime.fromMillisecondsSinceEpoch(e.createdAtMs).toLocal();
                return ListTile(
                  dense: true,
                  title: Text(
                    e.category,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  subtitle: Text(
                    '${DateFormat('MMM d, HH:mm').format(dt)} • ${e.paymentMethod}'
                    '${(e.note != null && e.note!.isNotEmpty) ? ' • ${e.note}' : ''}',
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: Text(
                    '${isIncome ? '+' : '-'}${MoneyFormatter.formatCents(e.amountCents)}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                      color: accent,
                    ),
                  ),
                );
              }).toList(),
      ),
    );
  }
}
