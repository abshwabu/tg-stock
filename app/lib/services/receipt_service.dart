import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../database/app_database.dart';
import '../repositories/ledger_repository.dart';
import '../utils/money_formatter.dart';
import '../utils/quantity_formatter.dart';

class ReceiptTotals {
  final int subtotalCents;
  final int taxCents;
  final int totalCents;
  final int paidCents;
  final int balanceDueCents;

  const ReceiptTotals({
    required this.subtotalCents,
    required this.taxCents,
    required this.totalCents,
    required this.paidCents,
    required this.balanceDueCents,
  });
}

class ReceiptService {
  static ReceiptTotals computeTotals(SaleWithDetails details) {
    int itemsTotal = 0;
    int taxCents = 0;
    for (final item in details.items) {
      final qty = item.movement.qtyMilli.abs();
      final lineTotal = ((qty * item.movement.unitPriceCents) + 500) ~/ 1000;
      itemsTotal += lineTotal;
      taxCents += item.movement.vatCents;
    }

    final totalCents = details.sale.totalCents > 0 ? details.sale.totalCents : itemsTotal;
    final subtotalCents = (totalCents - taxCents).clamp(0, totalCents);
    final paidCents = details.payments.fold<int>(0, (sum, pay) => sum + pay.amountCents);
    final balanceDueCents = details.remainingBalanceCents > 0 ? details.remainingBalanceCents : 0;

    return ReceiptTotals(
      subtotalCents: subtotalCents,
      taxCents: taxCents,
      totalCents: totalCents,
      paidCents: paidCents,
      balanceDueCents: balanceDueCents,
    );
  }

  /// Generates a unique PDF filename containing date, time, and milliseconds.
  static String generateUniqueFilename({DateTime? now}) {
    final dt = (now ?? DateTime.now()).toLocal();
    final datePart = DateFormat('yyyyMMdd_HHmmss').format(dt);
    final msPart = dt.millisecond.toString().padLeft(3, '0');
    return 'receipt_${datePart}_$msPart.pdf';
  }

  Future<({pw.Font regular, pw.Font bold, List<pw.Font> fallback})> _loadFonts() async {
    try {
      final regData = await rootBundle.load('assets/fonts/NotoSans-Regular.ttf');
      final boldData = await rootBundle.load('assets/fonts/NotoSans-Bold.ttf');
      final ethRegData = await rootBundle.load('assets/fonts/NotoSansEthiopic-Regular.ttf');
      final ethBoldData = await rootBundle.load('assets/fonts/NotoSansEthiopic-Bold.ttf');
      return (
        regular: pw.Font.ttf(regData),
        bold: pw.Font.ttf(boldData),
        fallback: [pw.Font.ttf(ethRegData), pw.Font.ttf(ethBoldData)],
      );
    } catch (_) {
      return (
        regular: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
        fallback: const <pw.Font>[],
      );
    }
  }

  Future<Uint8List> buildReceiptPdfBytes({
    required String shopName,
    required SaleWithDetails details,
    bool isAmharic = false,
    PdfPageFormat pageFormat = PdfPageFormat.roll80,
  }) async {
    final fonts = await _loadFonts();
    final totals = computeTotals(details);
    final sale = details.sale;
    final createdAt = DateTime.fromMillisecondsSinceEpoch(sale.createdAtMs).toLocal();
    final dateStr = DateFormat('yyyy-MM-dd HH:mm').format(createdAt);
    final receiptNo = sale.id.length >= 8 ? sale.id.substring(0, 8).toUpperCase() : sale.id.toUpperCase();

    final regularStyle = pw.TextStyle(
      font: fonts.regular,
      fontFallback: fonts.fallback,
      fontSize: 9,
    );
    final boldStyle = pw.TextStyle(
      font: fonts.bold,
      fontFallback: fonts.fallback,
      fontSize: 9,
    );
    final headerStyle = pw.TextStyle(
      font: fonts.bold,
      fontFallback: fonts.fallback,
      fontSize: 13,
    );

    final doc = pw.Document();
    doc.addPage(
      pw.Page(
        pageFormat: pageFormat,
        margin: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        build: (context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              pw.Center(
                child: pw.Text(
                  shopName.isNotEmpty ? shopName : 'Inventory Shop',
                  style: headerStyle,
                  textAlign: pw.TextAlign.center,
                ),
              ),
              pw.SizedBox(height: 2),
              pw.Center(
                child: pw.Text(
                  isAmharic ? 'የሽያጭ ደረሰኝ' : 'SALES RECEIPT',
                  style: boldStyle.copyWith(fontSize: 10),
                ),
              ),
              pw.SizedBox(height: 6),
              pw.Divider(borderStyle: pw.BorderStyle.dashed, thickness: 0.6),
              _pdfMetaRow(isAmharic ? 'ደረሰኝ ቁጥር:' : 'Receipt #:', receiptNo, regularStyle, boldStyle),
              _pdfMetaRow(isAmharic ? 'ቀን:' : 'Date:', dateStr, regularStyle, regularStyle),
              if (details.customer != null)
                _pdfMetaRow(isAmharic ? 'ደንበኛ:' : 'Customer:', details.customer!.name, regularStyle, regularStyle),
              _pdfMetaRow(isAmharic ? 'ክፍያ:' : 'Payment:', '${details.primaryMethod} (${details.statusBadge})', regularStyle, regularStyle),
              pw.Divider(borderStyle: pw.BorderStyle.dashed, thickness: 0.6),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Expanded(child: pw.Text(isAmharic ? 'ዕቃ' : 'Item', style: boldStyle)),
                  pw.Text(isAmharic ? 'ድምር' : 'Amount', style: boldStyle),
                ],
              ),
              pw.SizedBox(height: 4),
              ...details.items.map((item) {
                final name = item.product?.displayName ?? 'Item';
                final qty = QuantityFormatter.formatDisplay(item.movement.qtyMilli.abs());
                final unit = item.product?.unit ?? 'pcs';
                final unitPrice = MoneyFormatter.formatCents(item.movement.unitPriceCents);
                final lineTotalCents =
                    ((item.movement.qtyMilli.abs() * item.movement.unitPriceCents) + 500) ~/ 1000;
                final lineTotal = MoneyFormatter.formatCents(lineTotalCents);
                return pw.Padding(
                  padding: const pw.EdgeInsets.only(bottom: 4),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Expanded(child: pw.Text(name, style: regularStyle)),
                          pw.Text(lineTotal, style: regularStyle),
                        ],
                      ),
                      pw.Text(
                        '  $qty $unit × $unitPrice',
                        style: regularStyle.copyWith(fontSize: 8, color: PdfColors.grey700),
                      ),
                    ],
                  ),
                );
              }),
              pw.Divider(borderStyle: pw.BorderStyle.dashed, thickness: 0.6),
              _pdfMetaRow(
                isAmharic ? 'ንዑስ ድምር:' : 'Subtotal:',
                MoneyFormatter.formatCents(totals.subtotalCents),
                regularStyle,
                regularStyle,
              ),
              _pdfMetaRow(
                isAmharic ? 'ታክስ / ቫት (15%):' : 'Tax / VAT (15%):',
                MoneyFormatter.formatCents(totals.taxCents),
                regularStyle,
                regularStyle,
              ),
              pw.SizedBox(height: 2),
              _pdfMetaRow(
                isAmharic ? 'ጠቅላላ ድምር:' : 'TOTAL:',
                MoneyFormatter.formatCents(totals.totalCents),
                boldStyle.copyWith(fontSize: 11),
                boldStyle.copyWith(fontSize: 11),
              ),
              if (totals.paidCents > 0)
                _pdfMetaRow(
                  isAmharic ? 'የተከፈለ:' : 'Paid:',
                  MoneyFormatter.formatCents(totals.paidCents),
                  regularStyle,
                  regularStyle,
                ),
              if (totals.balanceDueCents > 0)
                _pdfMetaRow(
                  isAmharic ? 'ቀሪ ሂሳብ:' : 'Balance Due:',
                  MoneyFormatter.formatCents(totals.balanceDueCents),
                  boldStyle,
                  boldStyle,
                ),
              pw.SizedBox(height: 8),
              pw.Divider(borderStyle: pw.BorderStyle.dashed, thickness: 0.6),
              pw.Center(
                child: pw.Text(
                  isAmharic ? 'ስለ ግብይትዎ እናመሰግናለን!' : 'Thank you for your business!',
                  style: regularStyle.copyWith(fontSize: 8.5),
                ),
              ),
            ],
          );
        },
      ),
    );

    return doc.save();
  }

  pw.Widget _pdfMetaRow(String label, String value, pw.TextStyle labelStyle, pw.TextStyle valueStyle) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(label, style: labelStyle),
          pw.Text(value, style: valueStyle),
        ],
      ),
    );
  }

  /// Saves the receipt PDF with a unique date+time filename and returns the File.
  Future<File> saveReceiptPdf({
    required String shopName,
    required SaleWithDetails details,
    bool isAmharic = false,
    Directory? directory,
  }) async {
    final dir = directory ?? await getApplicationDocumentsDirectory();
    final filename = generateUniqueFilename();
    final file = File(p.join(dir.path, filename));
    final bytes = await buildReceiptPdfBytes(
      shopName: shopName,
      details: details,
      isAmharic: isAmharic,
      pageFormat: PdfPageFormat.roll80,
    );
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<void> shareReceiptPdf(File file) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: p.basename(file.path),
      ),
    );
  }

  Future<void> printThermalReceipt({
    required String shopName,
    required SaleWithDetails details,
    bool isAmharic = false,
  }) async {
    final filename = generateUniqueFilename();
    await Printing.layoutPdf(
      name: filename,
      format: PdfPageFormat.roll80,
      onLayout: (format) => buildReceiptPdfBytes(
        shopName: shopName,
        details: details,
        isAmharic: isAmharic,
        pageFormat: format,
      ),
    );
  }
}
