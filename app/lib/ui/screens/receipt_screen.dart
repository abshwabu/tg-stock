import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import '../../database/app_database.dart';
import '../../repositories/ledger_repository.dart';
import '../../services/receipt_service.dart';
import '../../utils/money_formatter.dart';
import '../../utils/quantity_formatter.dart';

class ReceiptScreen extends StatefulWidget {
  final LedgerRepository repository;
  final SaleWithDetails saleDetails;
  final ReceiptService? receiptService;

  const ReceiptScreen({
    super.key,
    required this.repository,
    required this.saleDetails,
    this.receiptService,
  });

  @override
  State<ReceiptScreen> createState() => _ReceiptScreenState();
}

class _ReceiptScreenState extends State<ReceiptScreen> {
  late final ReceiptService _receiptService;
  String _shopName = 'Inventory Shop';
  bool _isSavingPdf = false;
  bool _isPrinting = false;

  @override
  void initState() {
    super.initState();
    _receiptService = widget.receiptService ?? ReceiptService();
    _loadShopName();
  }

  Future<void> _loadShopName() async {
    final name = await widget.repository.getShopName();
    if (mounted) {
      setState(() => _shopName = name);
    }
  }

  Future<void> _saveAsPdf() async {
    if (_isSavingPdf) return;
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    setState(() => _isSavingPdf = true);
    try {
      final file = await _receiptService.saveReceiptPdf(
        shopName: _shopName,
        details: widget.saleDetails,
        isAmharic: isAm,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.green.shade700,
            content: Text(
              isAm ? 'PDF ተቀምጧል: ${p.basename(file.path)}' : 'Saved PDF: ${p.basename(file.path)}',
            ),
          ),
        );
      }
      await _receiptService.shareReceiptPdf(file);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.red.shade700,
            content: Text(isAm ? 'PDF ማስቀመጥ አልተሳካም: $e' : 'Failed to save PDF: $e'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingPdf = false);
    }
  }

  Future<void> _printThermal() async {
    if (_isPrinting) return;
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    setState(() => _isPrinting = true);
    try {
      await _receiptService.printThermalReceipt(
        shopName: _shopName,
        details: widget.saleDetails,
        isAmharic: isAm,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.red.shade700,
            content: Text(isAm ? 'ማተም አልተሳካም: $e' : 'Print failed: $e'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isPrinting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final details = widget.saleDetails;
    final sale = details.sale;
    final totals = ReceiptService.computeTotals(details);
    final createdAt = DateTime.fromMillisecondsSinceEpoch(sale.createdAtMs).toLocal();
    final dateStr = DateFormat('yyyy-MM-dd HH:mm').format(createdAt);
    final receiptNo = sale.id.length >= 8 ? sale.id.substring(0, 8).toUpperCase() : sale.id.toUpperCase();

    return Scaffold(
      appBar: AppBar(
        title: Text(isAm ? 'ደረሰኝ' : 'Receipt'),
      ),
      body: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Card(
                    elevation: isDark ? 0 : 2,
                    color: isDark ? Theme.of(context).colorScheme.surfaceContainerLow : Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: Theme.of(context).colorScheme.outlineVariant,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            _shopName,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.3,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            isAm ? 'የሽያጭ ደረሰኝ' : 'SALES RECEIPT',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 1.2,
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 14),
                          const _DashedDivider(),
                          const SizedBox(height: 10),
                          _ReceiptInfoRow(
                            label: isAm ? 'ደረሰኝ ቁጥር' : 'Receipt #',
                            value: receiptNo,
                            isBoldValue: true,
                          ),
                          _ReceiptInfoRow(
                            label: isAm ? 'ቀን' : 'Date',
                            value: dateStr,
                          ),
                          if (details.customer != null)
                            _ReceiptInfoRow(
                              label: isAm ? 'ደንበኛ' : 'Customer',
                              value: details.customer!.name,
                            ),
                          _ReceiptInfoRow(
                            label: isAm ? 'ክፍያ' : 'Payment',
                            value: '${details.primaryMethod} (${details.statusBadge})',
                          ),
                          const SizedBox(height: 10),
                          const _DashedDivider(),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  isAm ? 'የተሸጡ ዕቃዎች' : 'ITEMS',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              Text(
                                isAm ? 'ድምር' : 'AMOUNT',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (details.items.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                isAm ? 'የዕቃ ዝርዝር የለም' : 'No line items recorded',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            )
                          else
                            ...details.items.map((item) {
                              final name = item.product?.displayName ?? 'Item';
                              final qty = QuantityFormatter.formatDisplay(item.movement.qtyMilli.abs());
                              final unit = item.product?.unit ?? 'pcs';
                              final unitPrice = MoneyFormatter.formatCents(item.movement.unitPriceCents);
                              final lineTotalCents =
                                  ((item.movement.qtyMilli.abs() * item.movement.unitPriceCents) + 500) ~/ 1000;
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            name,
                                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            '$qty $unit × $unitPrice',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Text(
                                      MoneyFormatter.formatCents(lineTotalCents),
                                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                ),
                              );
                            }),
                          const SizedBox(height: 4),
                          const _DashedDivider(),
                          const SizedBox(height: 10),
                          _ReceiptInfoRow(
                            label: isAm ? 'ንዑስ ድምር' : 'Subtotal',
                            value: MoneyFormatter.formatCents(totals.subtotalCents),
                          ),
                          _ReceiptInfoRow(
                            label: isAm ? 'ታክስ / ቫት (15%)' : 'Tax / VAT (15%)',
                            value: MoneyFormatter.formatCents(totals.taxCents),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                isAm ? 'ጠቅላላ ድምር' : 'TOTAL',
                                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                              ),
                              Text(
                                MoneyFormatter.formatCents(totals.totalCents),
                                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                          if (totals.paidCents > 0) ...[
                            const SizedBox(height: 6),
                            _ReceiptInfoRow(
                              label: isAm ? 'የተከፈለ' : 'Paid',
                              value: MoneyFormatter.formatCents(totals.paidCents),
                            ),
                          ],
                          if (totals.balanceDueCents > 0)
                            _ReceiptInfoRow(
                              label: isAm ? 'ቀሪ ሂሳብ' : 'Balance Due',
                              value: MoneyFormatter.formatCents(totals.balanceDueCents),
                              isBoldValue: true,
                            ),
                          const SizedBox(height: 14),
                          const _DashedDivider(),
                          const SizedBox(height: 12),
                          Text(
                            isAm ? 'ስለ ግብይትዎ እናመሰግናለን!' : 'Thank you for your business!',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                border: Border(
                  top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _isSavingPdf ? null : _saveAsPdf,
                      icon: _isSavingPdf
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.picture_as_pdf_outlined),
                      label: Text(isAm ? 'PDF አስቀምጥ' : 'Save PDF'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _isPrinting ? null : _printThermal,
                      icon: _isPrinting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.print_outlined),
                      label: Text(isAm ? 'አትም (Thermal)' : 'Print Receipt'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReceiptInfoRow extends StatelessWidget {
  final String label;
  final String value;
  final bool isBoldValue;

  const _ReceiptInfoRow({
    required this.label,
    required this.value,
    this.isBoldValue = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: isBoldValue ? FontWeight.bold : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _DashedDivider extends StatelessWidget {
  const _DashedDivider();

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.outlineVariant;
    return LayoutBuilder(
      builder: (ctx, constraints) {
        const dashWidth = 5.0;
        const dashSpace = 4.0;
        final dashCount = (constraints.maxWidth / (dashWidth + dashSpace)).floor();
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: List.generate(dashCount, (_) {
            return SizedBox(
              width: dashWidth,
              height: 1,
              child: DecoratedBox(decoration: BoxDecoration(color: color)),
            );
          }),
        );
      },
    );
  }
}
