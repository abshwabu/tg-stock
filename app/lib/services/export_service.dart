import 'dart:convert';
import 'dart:io';

import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../repositories/ledger_repository.dart';
import '../utils/quantity_formatter.dart';

class ExportService {
  final LedgerRepository repository;
  final Directory? outputDir;

  ExportService({required this.repository, this.outputDir});

  /// Escapes CSV values to handle commas, newlines, and quotes safely.
  String _escape(dynamic value) {
    if (value == null) return '';
    final str = value.toString();
    if (str.contains(',') || str.contains('"') || str.contains('\n') || str.contains('\r')) {
      return '"${str.replaceAll('"', '""')}"';
    }
    return str;
  }

  Future<Directory> _getTargetDirectory() async {
    return outputDir ?? await getTemporaryDirectory();
  }

  /// Exports product catalog with current stock and prices (UTF-8 with BOM).
  Future<File> exportProductsCsv({String? locationId}) async {
    final products = await repository.listProducts(includeDeleted: false, locationId: locationId);
    final loc = locationId != null ? await repository.getLocation(locationId) : null;
    final locLabel = loc?.name ?? 'All Locations';
    final buffer = StringBuffer();

    // Write UTF-8 BOM so Excel and spreadsheet viewers recognize Amharic script
    buffer.write('\uFEFF');
    buffer.writeln('Product ID,Name,SKU,Kind,Unit,Cost Price (ETB),Sell Price (ETB),Low Stock Limit,Current Stock,Location,Status');

    for (final p in products) {
      final stockDisplay = p.isStockable ? QuantityFormatter.formatDisplay(p.stockMilli) : 'N/A';
      final costStr = (p.product.costPriceCents / 100).toStringAsFixed(2);
      final sellStr = (p.product.sellPriceCents / 100).toStringAsFixed(2);
      final lowStr = p.isStockable && p.product.lowStockAtMilli != null
          ? QuantityFormatter.formatDisplay(p.product.lowStockAtMilli!)
          : '';
      final status = !p.isStockable ? p.product.kind : (p.isLow ? 'Low Stock' : (p.isNegative ? 'Negative' : 'In Stock'));

      buffer.writeln([
        _escape(p.product.id),
        _escape(p.product.name),
        _escape(p.product.sku ?? ''),
        _escape(p.product.kind),
        _escape(p.product.unit),
        _escape(costStr),
        _escape(sellStr),
        _escape(lowStr),
        _escape(stockDisplay),
        _escape(locLabel),
        _escape(status),
      ].join(','));
    }

    final targetDir = await _getTargetDirectory();
    final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final file = File(p.join(targetDir.path, 'products_export_$timestamp.csv'));
    await file.writeAsString(buffer.toString(), encoding: utf8);
    return file;
  }

  /// Exports sales transactions in the given time frame (UTF-8 with BOM).
  Future<File> exportSalesCsv({int? fromMs, int? toMs, String? locationId}) async {
    final sales = await repository.getSalesMovementsWithProduct(fromMs: fromMs, toMs: toMs, locationId: locationId);
    final buffer = StringBuffer();

    // UTF-8 BOM
    buffer.write('\uFEFF');
    buffer.writeln('Date,Time,Sale Movement ID,Product Name,SKU,Kind,Quantity,Unit,Unit Price (ETB),Tracks Stock,Total (ETB),Location,Note');

    for (final s in sales) {
      final dt = DateTime.fromMillisecondsSinceEpoch(s.movement.createdAtMs).toLocal();
      final dateStr = DateFormat('yyyy-MM-dd').format(dt);
      final timeStr = DateFormat('HH:mm:ss').format(dt);
      final absQty = s.movement.qtyMilli.abs();
      final qtyDisplay = QuantityFormatter.formatDisplay(absQty);
      final unitPriceStr = (s.movement.unitPriceCents / 100).toStringAsFixed(2);
      final totalStr = ((absQty * s.movement.unitPriceCents) / 100000).toStringAsFixed(2);
      final locName = s.location?.name ?? (s.movement.locationId ?? '');
      final kind = s.product?.kind ?? 'stockable';
      final tracksStock = s.movement.tracksStock ? 'true' : 'false';

      buffer.writeln([
        _escape(dateStr),
        _escape(timeStr),
        _escape(s.movement.id),
        _escape(s.product?.name ?? 'Unknown Product'),
        _escape(s.product?.sku ?? ''),
        _escape(kind),
        _escape(qtyDisplay),
        _escape(s.product?.unit ?? 'pcs'),
        _escape(unitPriceStr),
        _escape(tracksStock),
        _escape(totalStr),
        _escape(locName),
        _escape(s.movement.note ?? ''),
      ].join(','));
    }

    final targetDir = await _getTargetDirectory();
    final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final file = File(p.join(targetDir.path, 'sales_export_$timestamp.csv'));
    await file.writeAsString(buffer.toString(), encoding: utf8);
    return file;
  }

  /// Exports all inventory movements (in, sale, adjust, transfer_out, transfer_in, consume) with signed quantities (UTF-8 with BOM).
  Future<File> exportMovementsCsv({int? fromMs, int? toMs, String? locationId}) async {
    final movements = await repository.getMovementsWithProduct(fromMs: fromMs, toMs: toMs, locationId: locationId);
    final buffer = StringBuffer();

    // UTF-8 BOM
    buffer.write('\uFEFF');
    buffer.writeln('Date,Time,Movement ID,Product Name,Type,Tracks Stock,Signed Quantity,Unit,Unit Price (ETB),Location,Transfer ID,Source Movement ID,Note');

    for (final m in movements) {
      final dt = DateTime.fromMillisecondsSinceEpoch(m.movement.createdAtMs).toLocal();
      final dateStr = DateFormat('yyyy-MM-dd').format(dt);
      final timeStr = DateFormat('HH:mm:ss').format(dt);
      final qtyDisplay = QuantityFormatter.toWireQty(m.movement.qtyMilli);
      final unitPriceStr = (m.movement.unitPriceCents / 100).toStringAsFixed(2);
      final locName = m.location?.name ?? (m.movement.locationId ?? '');
      final tracksStock = m.movement.tracksStock ? 'true' : 'false';

      buffer.writeln([
        _escape(dateStr),
        _escape(timeStr),
        _escape(m.movement.id),
        _escape(m.product?.name ?? 'Unknown Product'),
        _escape(m.movement.type),
        _escape(tracksStock),
        _escape(qtyDisplay),
        _escape(m.product?.unit ?? 'pcs'),
        _escape(unitPriceStr),
        _escape(locName),
        _escape(m.movement.transferId ?? ''),
        _escape(m.movement.sourceMovementId ?? ''),
        _escape(m.movement.note ?? ''),
      ].join(','));
    }

    final targetDir = await _getTargetDirectory();
    final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final file = File(p.join(targetDir.path, 'movements_export_$timestamp.csv'));
    await file.writeAsString(buffer.toString(), encoding: utf8);
    return file;
  }

  /// Exports a detailed Profit & Loss CSV report including inventory costs (COGS),
  /// consumed materials, other incomes, and other expenses (UTF-8 with BOM).
  Future<File> exportProfitCsv({
    required ProfitReportData report,
    required String periodLabel,
    String? locationId,
  }) async {
    final loc = locationId != null ? await repository.getLocation(locationId) : null;
    final locLabel = loc?.name ?? 'All Locations';
    final buffer = StringBuffer();

    String fmtCents(int cents) => (cents / 100).toStringAsFixed(2);

    // UTF-8 BOM for Excel compatibility with Amharic/Oromo text
    buffer.write('\uFEFF');

    // Summary section
    buffer.writeln('PROFIT & LOSS SUMMARY');
    buffer.writeln('Period,${_escape(periodLabel)}');
    buffer.writeln('Location,${_escape(locLabel)}');
    buffer.writeln('Metric,Amount (ETB)');
    buffer.writeln('Sales Revenue,${fmtCents(report.totalSalesRevenueCents)}');
    buffer.writeln('Inventory Cost / COGS,${fmtCents(report.totalInventoryCostCents)}');
    if (report.totalConsumedMaterialCostCents > 0) {
      buffer.writeln('  (includes Consumed Materials),${fmtCents(report.totalConsumedMaterialCostCents)}');
    }
    buffer.writeln('Gross Profit (Sales - COGS),${fmtCents(report.grossProfitCents)}');
    buffer.writeln('Other Income,${fmtCents(report.totalOtherIncomeCents)}');
    buffer.writeln('Other Expenses,${fmtCents(report.totalOtherExpenseCents)}');
    buffer.writeln('Net Profit,${fmtCents(report.netProfitCents)}');
    if (report.totalSalesVatCents > 0) {
      buffer.writeln('Sales VAT (Info),${fmtCents(report.totalSalesVatCents)}');
    }
    buffer.writeln();

    // Detailed Sales & Inventory Costs
    buffer.writeln('SALES & INVENTORY COSTS DETAIL');
    buffer.writeln('Date,Time,Movement ID,Product Name,SKU,Kind,Quantity,Unit,Unit Price (ETB),Revenue (ETB),Unit Cost (ETB),Total Cost (ETB),Line Profit (ETB),Location,Note');
    for (final s in report.saleLines) {
      final dt = DateTime.fromMillisecondsSinceEpoch(s.createdAtMs).toLocal();
      buffer.writeln([
        _escape(DateFormat('yyyy-MM-dd').format(dt)),
        _escape(DateFormat('HH:mm:ss').format(dt)),
        _escape(s.movementId),
        _escape(s.productName),
        _escape(s.sku ?? ''),
        _escape(s.kind),
        _escape(QuantityFormatter.formatDisplay(s.qtyMilli)),
        _escape(s.unit),
        _escape(fmtCents(s.unitPriceCents)),
        _escape(fmtCents(s.revenueCents)),
        _escape(fmtCents(s.unitCostCents)),
        _escape(fmtCents(s.totalCostCents)),
        _escape(fmtCents(s.profitCents)),
        _escape(s.locationName ?? ''),
        _escape(s.note ?? ''),
      ].join(','));
    }
    buffer.writeln();

    // Detailed Consumed Materials (if any)
    if (report.materialLines.isNotEmpty) {
      buffer.writeln('CONSUMED MATERIALS COST DETAIL');
      buffer.writeln('Date,Time,Movement ID,Material Name,Quantity,Unit,Unit Cost (ETB),Total Cost (ETB),Location,Note');
      for (final m in report.materialLines) {
        final dt = DateTime.fromMillisecondsSinceEpoch(m.createdAtMs).toLocal();
        buffer.writeln([
          _escape(DateFormat('yyyy-MM-dd').format(dt)),
          _escape(DateFormat('HH:mm:ss').format(dt)),
          _escape(m.movementId),
          _escape(m.productName),
          _escape(QuantityFormatter.formatDisplay(m.qtyMilli)),
          _escape(m.unit),
          _escape(fmtCents(m.unitCostCents)),
          _escape(fmtCents(m.totalCostCents)),
          _escape(m.locationName ?? ''),
          _escape(m.note ?? ''),
        ].join(','));
      }
      buffer.writeln();
    }

    // Other Income Detail
    buffer.writeln('OTHER INCOME DETAIL');
    buffer.writeln('Date,Time,Entry ID,Category,Payment Method,Amount (ETB),Note');
    for (final e in report.incomeEntries) {
      final dt = DateTime.fromMillisecondsSinceEpoch(e.createdAtMs).toLocal();
      buffer.writeln([
        _escape(DateFormat('yyyy-MM-dd').format(dt)),
        _escape(DateFormat('HH:mm:ss').format(dt)),
        _escape(e.id),
        _escape(e.category),
        _escape(e.paymentMethod),
        _escape(fmtCents(e.amountCents)),
        _escape(e.note ?? ''),
      ].join(','));
    }
    buffer.writeln();

    // Other Expenses Detail
    buffer.writeln('OTHER EXPENSES DETAIL');
    buffer.writeln('Date,Time,Entry ID,Category,Payment Method,Amount (ETB),Note');
    for (final e in report.expenseEntries) {
      final dt = DateTime.fromMillisecondsSinceEpoch(e.createdAtMs).toLocal();
      buffer.writeln([
        _escape(DateFormat('yyyy-MM-dd').format(dt)),
        _escape(DateFormat('HH:mm:ss').format(dt)),
        _escape(e.id),
        _escape(e.category),
        _escape(e.paymentMethod),
        _escape(fmtCents(e.amountCents)),
        _escape(e.note ?? ''),
      ].join(','));
    }

    final targetDir = await _getTargetDirectory();
    final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final file = File(p.join(targetDir.path, 'profit_report_$timestamp.csv'));
    await file.writeAsString(buffer.toString(), encoding: utf8);
    return file;
  }

  /// Opens the system share sheet with the exported file.
  Future<void> shareFile(File file, {String subject = 'Inventory CSV Export'}) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: subject,
      ),
    );
  }
}
