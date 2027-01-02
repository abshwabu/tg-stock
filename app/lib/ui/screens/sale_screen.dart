import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../database/app_database.dart';
import '../../repositories/ledger_repository.dart';
import '../../services/notification_service.dart';
import '../../services/product_image_service.dart';
import '../../utils/money_formatter.dart';
import '../../utils/quantity_formatter.dart';
import '../theme.dart';
import '../widgets/location_selector_chip.dart';
import '../widgets/payment_step_sheet.dart';
import 'barcode_scanner_screen.dart';

enum ProductSortMode {
  alphabet,
  popularity,
}

enum SaleViewMode {
  list,
  grid,
}

class SaleScreen extends StatefulWidget {
  final LedgerRepository repository;
  final VoidCallback? onMutation;
  final Future<String?> Function(BuildContext context)? barcodeScanner;

  const SaleScreen({
    super.key,
    required this.repository,
    this.onMutation,
    this.barcodeScanner,
  });

  @override
  State<SaleScreen> createState() => _SaleScreenState();
}

class _SaleScreenState extends State<SaleScreen> {
  final List<SaleLineItem> _cart = [];
  List<ProductWithStock> _products = [];
  Map<String, ProductPopularity> _popularityMap = {};
  Map<String, File> _productImages = {};
  Location? _activeLocation;
  bool _isLoading = false;
  bool _isLoadingProducts = true;
  String _searchQuery = '';
  ProductSortMode _sortMode = ProductSortMode.alphabet;
  SaleViewMode _viewMode = SaleViewMode.list;
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounceTimer;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String val) {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted) {
        setState(() => _searchQuery = val.trim());
      }
    });
  }

  Future<void> _loadData() async {
    final savedViewMode = await widget.repository.getSaleViewMode();
    final locEnabled = await widget.repository.getLocationsEnabled();
    final activeLoc = locEnabled ? await widget.repository.getActiveLocation() : null;
    final prods = await widget.repository.listProducts(locationId: activeLoc?.id);
    final popMap = await widget.repository.getProductPopularityMap(locationId: activeLoc?.id);
    final images = await ProductImageService.getImageFiles(prods.map((e) => e.product.id));
    if (mounted) {
      setState(() {
        _viewMode = savedViewMode == 'grid' ? SaleViewMode.grid : SaleViewMode.list;
        _activeLocation = activeLoc;
        _products = prods;
        _popularityMap = popMap;
        _productImages = images;
        _isLoadingProducts = false;
      });
    }
  }

  Future<void> _setViewMode(SaleViewMode mode) async {
    if (_viewMode == mode) return;
    setState(() => _viewMode = mode);
    await widget.repository.setSaleViewMode(mode == SaleViewMode.grid ? 'grid' : 'list');
  }

  int get _cartTotalCents {
    return _cart.fold<int>(0, (sum, item) => sum + item.totalCents);
  }

  int _qtyInCart(String productId) {
    return _cart
        .where((item) => item.product.id == productId)
        .fold<int>(0, (sum, item) => sum + item.qtyMilli);
  }

  List<ProductWithStock> get _filteredAndSortedProducts {
    final q = _searchQuery.toLowerCase();
    final list = _products.where((item) {
      if (q.isEmpty) return true;
      final nameMatches = item.product.name.toLowerCase().contains(q);
      final variantMatches = item.product.variant?.toLowerCase().contains(q) ?? false;
      final skuMatches = item.product.sku?.toLowerCase().contains(q) ?? false;
      return nameMatches || variantMatches || skuMatches;
    }).toList();

    list.sort((a, b) {
      if (_sortMode == ProductSortMode.alphabet) {
        final nameCmp = a.product.displayName.toLowerCase().compareTo(b.product.displayName.toLowerCase());
        if (nameCmp != 0) return nameCmp;
        final popA = _popularityMap[a.product.id] ?? const ProductPopularity();
        final popB = _popularityMap[b.product.id] ?? const ProductPopularity();
        return popB.compareTo(popA);
      } else {
        final popA = _popularityMap[a.product.id] ?? const ProductPopularity();
        final popB = _popularityMap[b.product.id] ?? const ProductPopularity();
        final popCmp = popB.compareTo(popA);
        if (popCmp != 0) return popCmp;
        return a.product.displayName.toLowerCase().compareTo(b.product.displayName.toLowerCase());
      }
    });

    return list;
  }

  Future<void> _scanBarcode() async {
    final Future<String?> scanFuture = widget.barcodeScanner != null
        ? widget.barcodeScanner!(context)
        : Navigator.of(context).push<String>(
            MaterialPageRoute(
              builder: (_) => const BarcodeScannerScreen(),
            ),
          );
    final scanned = await scanFuture;

    if (!mounted || scanned == null || scanned.trim().isEmpty) return;

    final code = scanned.trim();
    final normalized = code.toLowerCase();
    final isAm = Localizations.localeOf(context).languageCode == 'am';

    // Exact SKU match first
    final exactMatches = _products
        .where((item) => item.product.sku?.trim().toLowerCase() == normalized)
        .toList();

    if (exactMatches.length == 1) {
      final product = exactMatches.first.product;
      HapticFeedback.lightImpact();
      await _promptQuantityAndPrice(product);
      return;
    }

    if (exactMatches.length > 1) {
      _searchController.text = code;
      setState(() => _searchQuery = code);
      return;
    }

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          backgroundColor: Colors.orange.shade800,
          content: Text(
            isAm
                ? 'ለባርኮድ "$code" የተመዘገበ ዕቃ አልተገኘም'
                : 'No product found for barcode "$code"',
          ),
        ),
      );
  }

  Future<void> _promptQuantityAndPrice(Product product) async {
    final isService = product.kind == 'service';
    final isConsumable = product.kind == 'consumable';
    final currentStock = isService ? 0 : await widget.repository.stockOf(product.id, locationId: _activeLocation?.id);
    final File? productImage = await ProductImageService.getImageFile(product.id);
    int qtyMilli = 1000; // default 1 unit
    int priceCents = product.sellPriceCents;

    // Load recipe materials if consumable
    final List<({Product materialProduct, int stockMilli, int requiredPerUnitMilli})> recipeMaterials = [];
    if (isConsumable) {
      final mats = await widget.repository.getProductMaterials(product.id);
      for (final m in mats) {
        final p = await widget.repository.getProduct(m.materialProductId);
        if (p != null) {
          final s = await widget.repository.stockOf(p.id, locationId: _activeLocation?.id);
          recipeMaterials.add((materialProduct: p, stockMilli: s, requiredPerUnitMilli: m.qtyMilli));
        }
      }
    }

    final priceCtrl = TextEditingController(
      text: (product.askPrice && priceCents == 0) ? '' : (priceCents / 100).toStringAsFixed(2),
    );
    final customQtyCtrl = TextEditingController(text: '1');

    if (!mounted) return;

    final added = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final isDark = Theme.of(ctx).brightness == Brightness.dark;
          final isAm = Localizations.localeOf(ctx).languageCode == 'am';
          final warningTokens = AppColors.warningTokens(isDark);
          final stockWarning = !isService && !isConsumable && (currentStock < qtyMilli);

          final materialShortages = <String>[];
          if (isConsumable) {
            for (final rm in recipeMaterials) {
              final needed = ((rm.requiredPerUnitMilli * qtyMilli) + 500) ~/ 1000;
              if (rm.stockMilli < needed) {
                materialShortages.add(
                  isAm
                      ? '${rm.materialProduct.name}፡ የሚያስፈልገው ${QuantityFormatter.formatDisplay(needed)} ${rm.materialProduct.unit}፣ ያለው ${QuantityFormatter.formatDisplay(rm.stockMilli)}'
                      : '${rm.materialProduct.name}: needs ${QuantityFormatter.formatDisplay(needed)} ${rm.materialProduct.unit}, '
                          'only ${QuantityFormatter.formatDisplay(rm.stockMilli)} available',
                );
              }
            }
          }

          return Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 20,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (productImage != null) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.file(
                      productImage,
                      height: 160,
                      width: double.infinity,
                      fit: BoxFit.cover,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        product.displayName,
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                    ),
                    if (isService)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xFF1E3A8A).withValues(alpha: 0.35) : Colors.blue.shade50,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: isDark ? const Color(0xFF1D4ED8) : Colors.blue.shade200),
                        ),
                        child: Text(
                          isAm ? '🛠 አገልግሎት' : '🛠 Service',
                          style: TextStyle(
                            color: isDark ? const Color(0xFF93C5FD) : Colors.blue.shade900,
                            fontWeight: FontWeight.bold,
                            fontSize: 11,
                          ),
                        ),
                      )
                    else if (isConsumable)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xFF581C87).withValues(alpha: 0.35) : Colors.purple.shade50,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: isDark ? const Color(0xFF7E22CE) : Colors.purple.shade200),
                        ),
                        child: Text(
                          isAm ? '🧪 የተዘጋጀ' : '🧪 Consumable',
                          style: TextStyle(
                            color: isDark ? const Color(0xFFC084FC) : Colors.purple.shade900,
                            fontWeight: FontWeight.bold,
                            fontSize: 11,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                if (isService)
                  Text(
                    isAm ? 'አገልግሎት • ስቶክ አይቆጠርም' : 'Service • No stock tracking',
                    style: TextStyle(
                      fontSize: 13,
                      color: isDark ? const Color(0xFF60A5FA) : Colors.blue.shade700,
                      fontWeight: FontWeight.w500,
                    ),
                  )
                else if (isConsumable)
                  Text(
                    isAm
                        ? 'የተዘጋጀ • ${recipeMaterials.isEmpty ? 'ምንም ጥሬ ዕቃ የለም' : '${recipeMaterials.length} ጥሬ ዕቃ(ዎች)'}'
                        : 'Consumable • ${recipeMaterials.isEmpty ? 'No raw materials' : '${recipeMaterials.length} raw material(s)'}',
                    style: TextStyle(
                      fontSize: 13,
                      color: isDark ? const Color(0xFFC084FC) : Colors.purple.shade700,
                      fontWeight: FontWeight.w500,
                    ),
                  )
                else
                  Text(
                    isAm
                        ? 'ያለ ስቶክ: ${QuantityFormatter.formatDisplay(currentStock)} ${product.unit}'
                        : 'Available Stock: ${QuantityFormatter.formatDisplay(currentStock)} ${product.unit}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: currentStock <= 0
                          ? (isDark ? const Color(0xFFF87171) : Colors.red)
                          : (isDark ? const Color(0xFF4ADE80) : Colors.green.shade800),
                    ),
                  ),
                if (stockWarning) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: warningTokens.bg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: warningTokens.border),
                    ),
                    child: Text(
                      isAm ? '⚠️ ማስጠንቀቂያ፡ ከተገኘው ስቶክ በላይ እየተጠየቀ ነው' : '⚠️ Warning: Requesting more than available stock',
                      style: TextStyle(fontSize: 12, color: warningTokens.fg, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
                if (materialShortages.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: warningTokens.bg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: warningTokens.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isAm ? '⚠️ የጥሬ ዕቃ እጥረት ማስጠንቀቂያ:' : '⚠️ Material Shortage Warning:',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: warningTokens.fg),
                        ),
                        const SizedBox(height: 2),
                        ...materialShortages.map((s) => Text(
                          '• $s',
                          style: TextStyle(fontSize: 11, color: warningTokens.fg),
                        )),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Text(isAm ? 'ፈጣን መጠን:' : 'Quick Quantity:', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 8),
                Row(
                  children: [1, 2, 5, 10].map((n) {
                    final isSelected = qtyMilli == n * 1000;
                    final isDark = Theme.of(ctx).brightness == Brightness.dark;
                    return Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            backgroundColor: isSelected
                                ? (isDark ? Colors.deepOrange.withValues(alpha: 0.25) : Colors.deepOrange.shade50)
                                : null,
                            side: BorderSide(
                              color: isSelected ? Colors.deepOrange : Theme.of(ctx).colorScheme.outline,
                              width: isSelected ? 2 : 1,
                            ),
                          ),
                          onPressed: () {
                            setSheetState(() {
                              qtyMilli = n * 1000;
                              customQtyCtrl.text = n.toString();
                            });
                          },
                          child: Text(
                            '+$n',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: isSelected ? Colors.deepOrange : Theme.of(ctx).colorScheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      flex: 1,
                      child: TextField(
                        controller: customQtyCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: isAm ? 'የተለየ መጠን (${product.unit})' : 'Custom Qty (${product.unit})',
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (val) {
                          setSheetState(() {
                            qtyMilli = QuantityFormatter.parseQty(val);
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 1,
                      child: TextField(
                        controller: priceCtrl,
                        autofocus: product.askPrice,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: product.askPrice
                              ? (isAm ? 'የአንዱ ዋጋ * (ጠይቅ)' : 'Unit Price * (Ask)')
                              : (isAm ? 'የአንዱ ዋጋ (ብር)' : 'Unit Price (ETB)'),
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (val) {
                          setSheetState(() {
                            priceCents = MoneyFormatter.parseCents(val);
                          });
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.deepOrange,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: () {
                    if (qtyMilli <= 0) return;
                    Navigator.of(ctx).pop(true);
                  },
                  icon: const Icon(Icons.add_shopping_cart),
                  label: Text(
                    isAm
                        ? 'ወደ ቅርጫት ጨምር (${MoneyFormatter.formatCents((qtyMilli * priceCents) ~/ 1000)})'
                        : 'Add to Cart (${MoneyFormatter.formatCents((qtyMilli * priceCents) ~/ 1000)})',
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );

    if (added == true) {
      HapticFeedback.lightImpact();
      setState(() {
        _cart.add(SaleLineItem(
          product: product,
          qtyMilli: qtyMilli,
          unitPriceCents: priceCents,
        ));
      });
    }
  }

  Future<void> _finishSale() async {
    if (_cart.isEmpty || _isLoading) return;

    final isReadOnly = widget.repository.licenseGate?.isReadOnly ?? false;
    if (isReadOnly) {
      final isAm = Localizations.localeOf(context).languageCode == 'am';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.red,
          content: Text(
            isAm
                ? 'የፈቃድ ጊዜ አልቋል! መተግበሪያው በንባብ ብቻ ሁነታ ላይ ስለሆነ ሽያጭ መመዝገብ አይቻልም።'
                : 'License expired! Terminal is operating in Read-Only mode.',
          ),
        ),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final targetLocId = _activeLocation?.id;
      final allowNegative = await widget.repository.getAllowNegativeStock();

      if (!allowNegative) {
        for (final item in _cart) {
          if (item.product.kind == 'stockable') {
            final currentStock = await widget.repository.stockOf(item.product.id, locationId: targetLocId);
            if (currentStock < item.qtyMilli) {
              HapticFeedback.vibrate();
              if (mounted) {
                showDialog(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('⚠️ Insufficient Stock'),
                    content: Text(
                      'Cannot complete sale because "${item.product.name}" has only '
                      '${QuantityFormatter.formatDisplay(currentStock)} available in stock.\n\n'
                      'To allow selling into negative stock, enable "Allow Negative Stock" in Settings.',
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
              return;
            }
          }
        }
      }

      final blockMaterialShort = await widget.repository.getBlockSaleWhenMaterialShort();
      if (blockMaterialShort) {
        for (final item in _cart) {
          if (item.product.kind == 'consumable') {
            final materials = await widget.repository.getProductMaterials(item.product.id);
            for (final mat in materials) {
              final matProd = await widget.repository.getProduct(mat.materialProductId);
              final matStock = await widget.repository.stockOf(mat.materialProductId, locationId: targetLocId);
              final neededMilli = ((mat.qtyMilli * item.qtyMilli) + 500) ~/ 1000;
              if (matStock < neededMilli) {
                HapticFeedback.vibrate();
                if (mounted) {
                  final isAm = Localizations.localeOf(context).languageCode == 'am';
                  showDialog(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: Text(isAm ? '⚠️ የጥሬ ዕቃ እጥረት' : '⚠️ Material Shortage'),
                      content: Text(
                        isAm
                            ? 'ጥሬ ዕቃ "${matProd?.name ?? mat.materialProductId}" ለ"${item.product.name}" ስላነሰ (የሚያስፈልገው ${QuantityFormatter.formatDisplay(neededMilli)}፣ ያለው ${QuantityFormatter.formatDisplay(matStock)}) ሽያጩን ማጠናቀቅ አይቻልም።\n\nጥሬ ዕቃ ቢያጥርም ለመሸጥ በቅንብሮች ውስጥ "ጥሬ ዕቃ ሲያጥር ሽያጭ ከልክል" የሚለውን ያጥፉ።'
                            : 'Cannot complete sale because raw material "${matProd?.name ?? mat.materialProductId}" '
                                'for "${item.product.name}" is short (needs ${QuantityFormatter.formatDisplay(neededMilli)}, '
                                'only ${QuantityFormatter.formatDisplay(matStock)} available).\n\n'
                                'To allow selling when materials are short, disable "Block sale when raw materials are short" in Settings.',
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
                return;
              }
            }
          }
        }
      }

      final itemsToNotify = List<SaleLineItem>.from(_cart);
      final totalCents = _cartTotalCents;

      if (!mounted) return;
      setState(() => _isLoading = false);

      await showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (ctx) => PaymentStepSheet(
          repository: widget.repository,
          totalCents: totalCents,
          items: itemsToNotify,
          locationId: _activeLocation?.id,
          onComplete: () async {
            HapticFeedback.lightImpact();
            final notifService = NotificationService.instance ?? NotificationService(repository: widget.repository);
            for (final item in itemsToNotify) {
              if (item.product.kind == 'stockable') {
                final currentStock = await widget.repository.stockOf(
                  item.product.id,
                  locationId: _activeLocation?.id,
                );
                await notifService.notifyLowStock(
                  product: item.product,
                  currentStockMilli: currentStock,
                  locationName: _activeLocation?.name,
                );
              } else if (item.product.kind == 'consumable') {
                final materials = await widget.repository.getProductMaterials(item.product.id);
                for (final mat in materials) {
                  final matProd = await widget.repository.getProduct(mat.materialProductId);
                  if (matProd != null) {
                    final matStock = await widget.repository.stockOf(
                      mat.materialProductId,
                      locationId: _activeLocation?.id,
                    );
                    await notifService.notifyLowStock(
                      product: matProd,
                      currentStockMilli: matStock,
                      locationName: _activeLocation?.name,
                    );
                  }
                }
              }
            }

            widget.onMutation?.call();

            if (mounted) {
              final totalFormatted = MoneyFormatter.formatCents(totalCents);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  backgroundColor: Colors.green,
                  content: Text('🎉 Sale completed! Total: $totalFormatted'),
                ),
              );
              setState(() {
                _cart.clear();
              });
              await _loadData();
            }
          },
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<SaleLineItem?> _promptEditCartItem(SaleLineItem existing) async {
    final product = existing.product;
    final isService = product.kind == 'service';
    final currentStock = isService ? 0 : await widget.repository.stockOf(product.id, locationId: _activeLocation?.id);

    if (!mounted) return null;

    return showModalBottomSheet<SaleLineItem>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _EditCartItemSheet(
        existing: existing,
        currentStockMilli: currentStock,
      ),
    );
  }

  Future<void> _showCartSheet() async {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    if (_cart.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(isAm ? 'ቅርጫቱ ባዶ ነው' : 'Cart is empty')),
      );
      return;
    }

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final sheetIsAm = Localizations.localeOf(ctx).languageCode == 'am';
          final colorScheme = Theme.of(ctx).colorScheme;
          return DraggableScrollableSheet(
            initialChildSize: 0.65,
            minChildSize: 0.35,
            maxChildSize: 0.9,
            expand: false,
            builder: (ctx, scrollCtrl) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Column(
                  children: [
                    Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: colorScheme.outline,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Icon(Icons.shopping_cart, color: Colors.deepOrange),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            sheetIsAm ? 'የሽያጭ ቅርጫት (${_cart.length})' : 'Shopping Cart (${_cart.length})',
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            setState(() => _cart.clear());
                            Navigator.of(ctx).pop();
                          },
                          child: Text(sheetIsAm ? 'ሁሉንም አጽዳ' : 'Clear All', style: const TextStyle(color: Colors.red)),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          tooltip: sheetIsAm ? 'ቅርጫት ዝጋ' : 'Close Cart',
                          onPressed: () => Navigator.of(ctx).pop(),
                        ),
                      ],
                    ),
                    const Divider(height: 16),
                    Expanded(
                      child: _cart.isEmpty
                          ? Center(
                              child: Text(
                                sheetIsAm ? 'ቅርጫቱ ባዶ ነው' : 'Cart is empty',
                                style: TextStyle(color: colorScheme.onSurfaceVariant),
                              ),
                            )
                          : ListView.separated(
                              controller: scrollCtrl,
                              itemCount: _cart.length,
                              separatorBuilder: (_, __) => const Divider(height: 14),
                              itemBuilder: (ctx, index) {
                                final item = _cart[index];
                                final qtyDisplay = QuantityFormatter.formatDisplay(item.qtyMilli);

                                void adjustByOne(int deltaMilli) {
                                  HapticFeedback.selectionClick();
                                  final nextQty = item.qtyMilli + deltaMilli;
                                  if (nextQty <= 0) {
                                    setState(() => _cart.removeAt(index));
                                    setSheetState(() {});
                                    if (_cart.isEmpty) {
                                      Navigator.of(ctx).pop();
                                    }
                                  } else {
                                    setState(() {
                                      _cart[index] = SaleLineItem(
                                        product: item.product,
                                        qtyMilli: nextQty,
                                        unitPriceCents: item.unitPriceCents,
                                      );
                                    });
                                    setSheetState(() {});
                                  }
                                }

                                Future<void> editExact() async {
                                  final updated = await _promptEditCartItem(item);
                                  if (updated != null && mounted) {
                                    setState(() => _cart[index] = updated);
                                    setSheetState(() {});
                                  }
                                }

                                return Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 4),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: InkWell(
                                              onTap: editExact,
                                              borderRadius: BorderRadius.circular(6),
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    item.product.displayName,
                                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    '$qtyDisplay ${item.product.unit} × ${MoneyFormatter.formatCents(item.unitPriceCents)}',
                                                    style: TextStyle(
                                                      fontSize: 12.5,
                                                      color: colorScheme.onSurfaceVariant,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            MoneyFormatter.formatCents(item.totalCents),
                                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                          ),
                                          IconButton(
                                            key: Key('cart_remove_$index'),
                                            icon: const Icon(Icons.close, size: 18, color: Colors.red),
                                            tooltip: sheetIsAm ? 'አስወግድ' : 'Remove',
                                            visualDensity: VisualDensity.compact,
                                            onPressed: () {
                                              setState(() => _cart.removeAt(index));
                                              setSheetState(() {});
                                              if (_cart.isEmpty) {
                                                Navigator.of(ctx).pop();
                                              }
                                            },
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Row(
                                        children: [
                                          Container(
                                            height: 36,
                                            decoration: BoxDecoration(
                                              borderRadius: BorderRadius.circular(8),
                                              border: Border.all(
                                                color: colorScheme.outline.withValues(alpha: 0.7),
                                              ),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                InkWell(
                                                  key: Key('cart_dec_$index'),
                                                  borderRadius: const BorderRadius.horizontal(left: Radius.circular(7)),
                                                  onTap: () => adjustByOne(-1000),
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                    child: Icon(
                                                      item.qtyMilli <= 1000 ? Icons.delete_outline : Icons.remove,
                                                      size: 18,
                                                      color: item.qtyMilli <= 1000 ? Colors.red : colorScheme.onSurface,
                                                    ),
                                                  ),
                                                ),
                                                Container(
                                                  width: 1,
                                                  height: 22,
                                                  color: colorScheme.outline.withValues(alpha: 0.4),
                                                ),
                                                InkWell(
                                                  key: Key('cart_qty_$index'),
                                                  onTap: editExact,
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                                    child: Row(
                                                      mainAxisSize: MainAxisSize.min,
                                                      children: [
                                                        Text(
                                                          '$qtyDisplay ${item.product.unit}',
                                                          style: const TextStyle(
                                                            fontWeight: FontWeight.bold,
                                                            fontSize: 13.5,
                                                          ),
                                                        ),
                                                        const SizedBox(width: 4),
                                                        Icon(
                                                          Icons.edit_outlined,
                                                          size: 13,
                                                          color: colorScheme.onSurfaceVariant,
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                Container(
                                                  width: 1,
                                                  height: 22,
                                                  color: colorScheme.outline.withValues(alpha: 0.4),
                                                ),
                                                InkWell(
                                                  key: Key('cart_inc_$index'),
                                                  borderRadius: const BorderRadius.horizontal(right: Radius.circular(7)),
                                                  onTap: () => adjustByOne(1000),
                                                  child: const Padding(
                                                    padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                    child: Icon(
                                                      Icons.add,
                                                      size: 18,
                                                      color: Colors.deepOrange,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                    ),
                    const Divider(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              sheetIsAm ? 'ጠቅላላ ድምር:' : 'Total:',
                              style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant),
                            ),
                            Text(
                              MoneyFormatter.formatCents(_cartTotalCents),
                              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.deepOrange,
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          onPressed: _cart.isEmpty
                              ? null
                              : () {
                                  Navigator.of(ctx).pop();
                                  _finishSale();
                                },
                          icon: const Icon(Icons.check_circle_outline),
                          label: Text(sheetIsAm ? 'ሽጥ' : 'Finish Sale', style: const TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildProductTile(ProductWithStock item) {
    final p = item.product;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final inCartMilli = _qtyInCart(p.id);

    String subtitle = isAm
        ? '${MoneyFormatter.formatCents(p.sellPriceCents)} • ስቶክ: ${QuantityFormatter.formatDisplay(item.stockMilli)} ${p.unit}'
        : '${MoneyFormatter.formatCents(p.sellPriceCents)} • Stock: ${QuantityFormatter.formatDisplay(item.stockMilli)} ${p.unit}';
    if (item.isService) {
      subtitle = isAm
          ? '${MoneyFormatter.formatCents(p.sellPriceCents)} • 🛠 አገልግሎት${p.askPrice ? ' (ዋጋ ጠይቅ)' : ''}'
          : '${MoneyFormatter.formatCents(p.sellPriceCents)} • 🛠 Service${p.askPrice ? ' (Ask Price)' : ''}';
    } else if (item.isConsumable) {
      subtitle = isAm
          ? '${MoneyFormatter.formatCents(p.sellPriceCents)} • 🧪 የተዘጋጀ'
          : '${MoneyFormatter.formatCents(p.sellPriceCents)} • 🧪 Consumable';
    }

    final popularity = _popularityMap[p.id]?.saleCount ?? 0;

    return ListTile(
      title: Row(
        children: [
          Expanded(
            child: Text(
              p.displayName,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          if (_sortMode == ProductSortMode.popularity && popularity > 0)
            Container(
              margin: const EdgeInsets.only(left: 6),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: isDark ? Colors.amber.withValues(alpha: 0.2) : Colors.amber.shade50,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.local_fire_department, size: 12, color: Colors.amber),
                  const SizedBox(width: 2),
                  Text(
                    isAm ? '$popularity የተሸጠ' : '$popularity sold',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: isDark ? Colors.amber.shade200 : Colors.amber.shade900,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          color: item.isNegative
              ? (isDark ? const Color(0xFFF87171) : Colors.red)
              : (item.isLow ? (isDark ? Colors.amber.shade300 : Colors.orange.shade800) : null),
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (inCartMilli > 0)
            Container(
              margin: const EdgeInsets.only(right: 6),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF7C2D12).withValues(alpha: 0.5) : Colors.deepOrange.shade50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.deepOrange.withValues(alpha: 0.5)),
              ),
              child: Text(
                '🛒 ${QuantityFormatter.formatDisplay(inCartMilli)} ${p.unit}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Colors.deepOrange,
                ),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.add_circle_outline, color: Colors.deepOrange),
            tooltip: isAm ? 'ወደ ቅርጫት ጨምር' : 'Add to Cart',
            onPressed: () => _promptQuantityAndPrice(p),
          ),
        ],
      ),
      onTap: () => _promptQuantityAndPrice(p),
    );
  }

  Widget _buildGridImagePlaceholder(ProductWithStock item, bool isDark) {
    final colorScheme = Theme.of(context).colorScheme;
    final IconData icon;
    final Color accent;
    if (item.isService) {
      icon = Icons.build_outlined;
      accent = isDark ? const Color(0xFF60A5FA) : Colors.blue.shade600;
    } else if (item.isConsumable) {
      icon = Icons.science_outlined;
      accent = isDark ? const Color(0xFFC084FC) : Colors.purple.shade600;
    } else {
      icon = Icons.inventory_2_outlined;
      accent = colorScheme.onSurfaceVariant.withValues(alpha: 0.7);
    }

    return Container(
      key: Key('sale_grid_placeholder_${item.product.id}'),
      width: double.infinity,
      height: double.infinity,
      color: colorScheme.surfaceContainerHighest.withValues(alpha: isDark ? 0.65 : 0.85),
      child: Center(
        child: Icon(
          icon,
          size: 38,
          color: accent,
        ),
      ),
    );
  }

  Widget _buildProductGridCard(ProductWithStock item) {
    final p = item.product;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final colorScheme = Theme.of(context).colorScheme;
    final inCartMilli = _qtyInCart(p.id);
    final popularity = _popularityMap[p.id]?.saleCount ?? 0;
    final imageFile = _productImages[p.id];

    String stockLabel;
    Color? stockColor;
    if (item.isService) {
      stockLabel = isAm
          ? '🛠 አገልግሎት${p.askPrice ? ' (ዋጋ ጠይቅ)' : ''}'
          : '🛠 Service${p.askPrice ? ' (Ask)' : ''}';
      stockColor = isDark ? const Color(0xFF60A5FA) : Colors.blue.shade700;
    } else if (item.isConsumable) {
      stockLabel = isAm ? '🧪 የተዘጋጀ' : '🧪 Consumable';
      stockColor = isDark ? const Color(0xFFC084FC) : Colors.purple.shade700;
    } else {
      stockLabel = isAm
          ? 'ስቶክ: ${QuantityFormatter.formatDisplay(item.stockMilli)} ${p.unit}'
          : 'Stock: ${QuantityFormatter.formatDisplay(item.stockMilli)} ${p.unit}';
      if (item.isNegative) {
        stockColor = isDark ? const Color(0xFFF87171) : Colors.red;
      } else if (item.isLow) {
        stockColor = isDark ? Colors.amber.shade300 : Colors.orange.shade800;
      } else {
        stockColor = colorScheme.onSurfaceVariant;
      }
    }

    return Card(
      key: Key('sale_grid_card_${p.id}'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      elevation: 0.5,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: inCartMilli > 0
              ? Colors.deepOrange
              : colorScheme.outline.withValues(alpha: 0.65),
          width: inCartMilli > 0 ? 1.6 : 0.9,
        ),
      ),
      child: InkWell(
        onTap: () => _promptQuantityAndPrice(p),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (imageFile != null)
                    Image.file(
                      imageFile,
                      key: Key('sale_grid_image_${p.id}'),
                      fit: BoxFit.cover,
                      width: double.infinity,
                      height: double.infinity,
                      errorBuilder: (_, __, ___) => _buildGridImagePlaceholder(item, isDark),
                    )
                  else
                    _buildGridImagePlaceholder(item, isDark),
                  if (_sortMode == ProductSortMode.popularity && popularity > 0)
                    Positioned(
                      top: 6,
                      left: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.black.withValues(alpha: 0.72)
                              : Colors.amber.shade50.withValues(alpha: 0.94),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.amber.withValues(alpha: 0.7)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.local_fire_department, size: 11, color: Colors.amber),
                            const SizedBox(width: 2),
                            Text(
                              isAm ? '$popularity የተሸጠ' : '$popularity sold',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: isDark ? Colors.amber.shade200 : Colors.amber.shade900,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (inCartMilli > 0)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.deepOrange,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '🛒 ${QuantityFormatter.formatDisplay(inCartMilli)}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    p.displayName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13.5,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          MoneyFormatter.formatCents(p.sellPriceCents),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13.5,
                            color: Colors.deepOrange,
                          ),
                        ),
                      ),
                      const Icon(
                        Icons.add_circle_outline,
                        size: 18,
                        color: Colors.deepOrange,
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    stockLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: stockColor,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildViewModeToggle(bool isAm) {
    final colorScheme = Theme.of(context).colorScheme;
    final isList = _viewMode == SaleViewMode.list;

    return Container(
      height: 36,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: colorScheme.outline.withValues(alpha: 0.6),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: isAm ? 'ዝርዝር እይታ' : 'List view',
            child: InkWell(
              key: const Key('sale_view_list_btn'),
              borderRadius: const BorderRadius.horizontal(left: Radius.circular(7)),
              onTap: () => _setViewMode(SaleViewMode.list),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9),
                height: double.infinity,
                decoration: BoxDecoration(
                  color: isList ? colorScheme.primaryContainer : Colors.transparent,
                  borderRadius: const BorderRadius.horizontal(left: Radius.circular(7)),
                ),
                child: Icon(
                  Icons.view_list_rounded,
                  size: 19,
                  color: isList ? colorScheme.primary : colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Container(
            width: 1,
            height: 20,
            color: colorScheme.outline.withValues(alpha: 0.4),
          ),
          Tooltip(
            message: isAm ? 'ፍርግርግ እይታ' : 'Grid view',
            child: InkWell(
              key: const Key('sale_view_grid_btn'),
              borderRadius: const BorderRadius.horizontal(right: Radius.circular(7)),
              onTap: () => _setViewMode(SaleViewMode.grid),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9),
                height: double.infinity,
                decoration: BoxDecoration(
                  color: !isList ? colorScheme.primaryContainer : Colors.transparent,
                  borderRadius: const BorderRadius.horizontal(right: Radius.circular(7)),
                ),
                child: Icon(
                  Icons.grid_view_rounded,
                  size: 18,
                  color: !isList ? colorScheme.primary : colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final products = _filteredAndSortedProducts;

    return Scaffold(
      appBar: AppBar(
        title: Text(isAm ? 'ሽያጭ' : 'Sale'),
        actions: [
          LocationSelectorChip(
            repository: widget.repository,
            onLocationChanged: (loc) {
              setState(() => _activeLocation = loc);
              _loadData();
            },
          ),
          IconButton(
            key: const Key('sale_barcode_scan_btn'),
            icon: const Icon(Icons.camera_alt_outlined),
            tooltip: isAm ? 'ባርኮድ ስካን' : 'Scan Barcode',
            onPressed: _scanBarcode,
          ),
          IconButton(
            icon: Badge.count(
              count: _cart.length,
              isLabelVisible: _cart.isNotEmpty,
              child: const Icon(Icons.shopping_cart),
            ),
            tooltip: isAm ? 'ቅርጫት' : 'View Cart',
            onPressed: _cart.isEmpty ? null : _showCartSheet,
          ),
          if (_cart.isNotEmpty)
            TextButton(
              onPressed: () => setState(() => _cart.clear()),
              child: Text(isAm ? 'አጽዳ' : 'Clear', style: const TextStyle(color: Colors.red)),
            ),
        ],
      ),
      body: Column(
        children: [
          // Search Field
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: isAm ? 'ዕቃ ፈልግ...' : 'Search products...',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                      )
                    : null,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onChanged: _onSearchChanged,
            ),
          ),

          // Header row with Product count, View Mode Toggle, and Sort Dropdown
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    isAm ? 'ዕቃዎች (${products.length})' : 'Products (${products.length})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildViewModeToggle(isAm),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                      height: 36,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.6),
                        ),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<ProductSortMode>(
                          value: _sortMode,
                          icon: const Icon(Icons.arrow_drop_down, size: 20),
                          isDense: true,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                          items: [
                            DropdownMenuItem(
                              value: ProductSortMode.alphabet,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.sort_by_alpha, size: 15),
                                  const SizedBox(width: 6),
                                  Text(isAm ? 'በፊደል' : 'Alphabet'),
                                ],
                              ),
                            ),
                            DropdownMenuItem(
                              value: ProductSortMode.popularity,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.local_fire_department, size: 15, color: Colors.amber),
                                  const SizedBox(width: 6),
                                  Text(isAm ? 'በተወዳጅነት' : 'Popularity'),
                                ],
                              ),
                            ),
                          ],
                          onChanged: (mode) {
                            if (mode != null) {
                              setState(() => _sortMode = mode);
                            }
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 8),

          // Products List or Grid occupying the main body space
          Expanded(
            child: _isLoadingProducts
                ? const Center(child: CircularProgressIndicator())
                : products.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.inventory_2_outlined, size: 64, color: Theme.of(context).colorScheme.outlineVariant),
                            const SizedBox(height: 12),
                            Text(
                              _searchQuery.isEmpty
                                  ? (isAm ? 'ምንም ዕቃ የለም' : 'No products available')
                                  : (isAm ? 'ከ"$_searchQuery" ጋር የሚዛመድ ዕቃ የለም' : 'No products matching "$_searchQuery"'),
                              style: TextStyle(fontSize: 15, color: Theme.of(context).colorScheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      )
                    : _viewMode == SaleViewMode.grid
                        ? LayoutBuilder(
                            builder: (context, constraints) {
                              final crossAxisCount = constraints.maxWidth >= 600 ? 3 : 2;
                              return GridView.builder(
                                key: const Key('sale_products_grid'),
                                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: crossAxisCount,
                                  crossAxisSpacing: 10,
                                  mainAxisSpacing: 10,
                                  childAspectRatio: 0.74,
                                ),
                                itemCount: products.length,
                                itemBuilder: (context, index) {
                                  return _buildProductGridCard(products[index]);
                                },
                              );
                            },
                          )
                        : ListView.separated(
                            key: const Key('sale_products_list'),
                            itemCount: products.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (context, index) {
                              return _buildProductTile(products[index]);
                            },
                          ),
          ),

          // Bottom Finish Sale Bar
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outline, width: 0.8)),
              boxShadow: Theme.of(context).brightness == Brightness.dark
                  ? null
                  : [
                      BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 10, offset: const Offset(0, -2)),
                    ],
            ),
            child: SafeArea(
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isAm ? 'ጠቅላላ ድምር:' : 'Total:',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                        Text(
                          MoneyFormatter.formatCents(_cartTotalCents),
                          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                        ),
                        if (_cart.isNotEmpty)
                          InkWell(
                            onTap: _showCartSheet,
                            child: Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.shopping_cart_outlined, size: 14, color: Colors.deepOrange),
                                  const SizedBox(width: 4),
                                  Text(
                                    isAm
                                        ? '${_cart.length} ${_cart.length == 1 ? 'ዕቃ' : 'ዕቃዎች'} • ቅርጫት እይ'
                                        : '${_cart.length} ${_cart.length == 1 ? 'item' : 'items'} • View Cart',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.deepOrange,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.deepOrange,
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: (_cart.isEmpty || _isLoading) ? null : _finishSale,
                    icon: _isLoading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                          )
                        : const Icon(Icons.check_circle_outline),
                    label: Text(isAm ? 'ሽጥ' : 'Finish Sale', style: const TextStyle(fontWeight: FontWeight.bold)),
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

class _EditCartItemSheet extends StatefulWidget {
  final SaleLineItem existing;
  final int currentStockMilli;

  const _EditCartItemSheet({
    required this.existing,
    required this.currentStockMilli,
  });

  @override
  State<_EditCartItemSheet> createState() => _EditCartItemSheetState();
}

class _EditCartItemSheetState extends State<_EditCartItemSheet> {
  late int _qtyMilli;
  late int _priceCents;
  late final TextEditingController _qtyCtrl;
  late final TextEditingController _priceCtrl;

  @override
  void initState() {
    super.initState();
    _qtyMilli = widget.existing.qtyMilli;
    _priceCents = widget.existing.unitPriceCents;
    _qtyCtrl = TextEditingController(text: QuantityFormatter.formatDisplay(_qtyMilli));
    _priceCtrl = TextEditingController(text: (_priceCents / 100).toStringAsFixed(2));
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _priceCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final product = widget.existing.product;
    final isService = product.kind == 'service';
    final isConsumable = product.kind == 'consumable';
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final warningTokens = AppColors.warningTokens(isDark);
    final stockWarning = !isService && !isConsumable && (widget.currentStockMilli < _qtyMilli);

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            product.displayName,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          if (!isService && !isConsumable)
            Text(
              isAm
                  ? 'ያለ ስቶክ: ${QuantityFormatter.formatDisplay(widget.currentStockMilli)} ${product.unit}'
                  : 'Available Stock: ${QuantityFormatter.formatDisplay(widget.currentStockMilli)} ${product.unit}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: widget.currentStockMilli <= 0
                    ? (isDark ? const Color(0xFFF87171) : Colors.red)
                    : (isDark ? const Color(0xFF4ADE80) : Colors.green.shade800),
              ),
            ),
          if (stockWarning) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: warningTokens.bg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: warningTokens.border),
              ),
              child: Text(
                isAm ? '⚠️ ማስጠንቀቂያ፡ ከተገኘው ስቶክ በላይ እየተጠየቀ ነው' : '⚠️ Warning: Requesting more than available stock',
                style: TextStyle(fontSize: 12, color: warningTokens.fg, fontWeight: FontWeight.w600),
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [1, 2, 5, 10].map((n) {
              final isSelected = _qtyMilli == n * 1000;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: isSelected
                          ? (isDark ? Colors.deepOrange.withValues(alpha: 0.25) : Colors.deepOrange.shade50)
                          : null,
                      side: BorderSide(
                        color: isSelected ? Colors.deepOrange : Theme.of(context).colorScheme.outline,
                        width: isSelected ? 2 : 1,
                      ),
                    ),
                    onPressed: () {
                      setState(() {
                        _qtyMilli = n * 1000;
                        _qtyCtrl.text = n.toString();
                      });
                    },
                    child: Text(
                      '$n',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: isSelected ? Colors.deepOrange : Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('cart_edit_qty_field'),
                  controller: _qtyCtrl,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: isAm ? 'መጠን (${product.unit})' : 'Quantity (${product.unit})',
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (val) {
                    setState(() {
                      _qtyMilli = QuantityFormatter.parseQty(val);
                    });
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  key: const Key('cart_edit_price_field'),
                  controller: _priceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: isAm ? 'የአንዱ ዋጋ (ብር)' : 'Unit Price (ETB)',
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (val) {
                    setState(() {
                      _priceCents = MoneyFormatter.parseCents(val);
                    });
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          FilledButton.icon(
            key: const Key('cart_edit_save_btn'),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.deepOrange,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: _qtyMilli <= 0
                ? null
                : () => Navigator.of(context).pop(
                      SaleLineItem(
                        product: product,
                        qtyMilli: _qtyMilli,
                        unitPriceCents: _priceCents,
                      ),
                    ),
            icon: const Icon(Icons.check_rounded),
            label: Text(
              isAm
                  ? 'መጠን አዘምን (${MoneyFormatter.formatCents((_qtyMilli * _priceCents) ~/ 1000)})'
                  : 'Update (${MoneyFormatter.formatCents((_qtyMilli * _priceCents) ~/ 1000)})',
            ),
          ),
        ],
      ),
    );
  }
}
