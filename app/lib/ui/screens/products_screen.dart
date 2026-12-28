import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../database/app_database.dart';
import '../../repositories/ledger_repository.dart';
import '../../services/demo_data_service.dart';
import '../../services/product_image_service.dart';
import '../../services/user_access_service.dart';
import '../../utils/money_formatter.dart';
import '../../utils/quantity_formatter.dart';
import '../theme.dart';
import '../widgets/empty_state_widget.dart';
import 'adjust_screen.dart';
import 'stock_in_screen.dart';
import 'transfer_screen.dart';

class ProductsScreen extends StatefulWidget {
  final LedgerRepository repository;
  final VoidCallback? onMutation;
  final bool initialFilterLowStock;
  final Future<File?> Function(ImageSource source)? imagePicker;
  final UserAccessService? userAccessService;

  const ProductsScreen({
    super.key,
    required this.repository,
    this.onMutation,
    this.initialFilterLowStock = false,
    this.imagePicker,
    this.userAccessService,
  });

  @override
  State<ProductsScreen> createState() => _ProductsScreenState();
}

class _ProductsScreenState extends State<ProductsScreen> {
  late final DemoDataService _demoService;
  late final UserAccessService _accessService;
  bool _ownsAccessService = false;
  UserPermissions _perms = UserPermissions.ownerDefault;
  final _searchController = TextEditingController();
  String _searchQuery = '';
  String _selectedKindFilter = 'all';
  bool _filterLowStockOnly = false;
  bool _isDemoLoaded = false;
  Timer? _searchDebounceTimer;

  @override
  void initState() {
    super.initState();
    _filterLowStockOnly = widget.initialFilterLowStock;
    _demoService = DemoDataService(repository: widget.repository);
    if (widget.userAccessService != null) {
      _accessService = widget.userAccessService!;
    } else if (UserAccessService.instance != null) {
      _accessService = UserAccessService.instance!;
    } else {
      _accessService = UserAccessService(db: widget.repository.db);
      _ownsAccessService = true;
    }
    _perms = _accessService.current;
    _accessService.load().then((p) {
      if (mounted) setState(() => _perms = p);
    });
    _checkDemoStatus();
  }

  Future<void> _checkDemoStatus() async {
    final loaded = await _demoService.isDemoProductsLoaded();
    if (mounted) setState(() => _isDemoLoaded = loaded);
  }

  Future<void> _loadDemoProducts() async {
    final isAm = mounted ? Localizations.localeOf(context).languageCode == 'am' : false;
    await _demoService.loadDemoProducts();
    await _checkDemoStatus();
    widget.onMutation?.call();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(isAm ? 'የሙከራ ዕቃዎች ተጭነዋል' : 'Demo products loaded!')),
      );
    }
  }

  Future<void> _removeDemoProducts() async {
    final isAm = mounted ? Localizations.localeOf(context).languageCode == 'am' : false;
    await _demoService.removeDemoProducts();
    await _checkDemoStatus();
    widget.onMutation?.call();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(isAm ? 'የሙከራ ዕቃዎች ተሰርዘዋል' : 'Demo products removed.')),
      );
    }
  }

  void _onSearchChanged(String val) {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(const Duration(milliseconds: 250), () {
      if (mounted) {
        setState(() => _searchQuery = val.trim());
      }
    });
  }

  @override
  void dispose() {
    if (_ownsAccessService) {
      _accessService.dispose();
    }
    _searchDebounceTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<File?> _pickProductImage(ImageSource source) async {
    if (widget.imagePicker != null) {
      return widget.imagePicker!(source);
    }
    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: source,
      maxWidth: 800,
      maxHeight: 800,
      imageQuality: 80,
    );
    return picked != null ? File(picked.path) : null;
  }

  Future<({Product materialProduct, int qtyMilli})?> _showAddMaterialDialog(
    BuildContext parentCtx,
    String? excludeProductId,
  ) async {
    final isAm = Localizations.localeOf(parentCtx).languageCode == 'am';
    final stockables = await widget.repository.listProducts(kindFilter: 'stockable');
    final available = stockables
        .map((pws) => pws.product)
        .where((p) => p.id != excludeProductId)
        .toList();

    if (!mounted || !parentCtx.mounted) return null;

    if (available.isEmpty) {
      ScaffoldMessenger.of(parentCtx).showSnackBar(
        SnackBar(content: Text(isAm ? 'እንደ ጥሬ ዕቃ የሚሆን ምንም ስቶክ ያለው ዕቃ የለም።' : 'No stockable products available to use as raw materials.')),
      );
      return null;
    }

    Product selectedProduct = available.first;
    final qtyCtrl = TextEditingController(text: '1');

    return showDialog<({Product materialProduct, int qtyMilli})>(
      context: parentCtx,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final dlgIsAm = Localizations.localeOf(ctx).languageCode == 'am';
          return AlertDialog(
            title: Text(dlgIsAm ? 'ጥሬ ዕቃ ጨምር' : 'Add Raw Material'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  dlgIsAm ? 'ጥሬ ዕቃ ይምረጡ:' : 'Select Material:',
                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<Product>(
                  initialValue: selectedProduct,
                  isExpanded: true,
                  items: available.map((p) {
                    return DropdownMenuItem(
                      value: p,
                      child: Text('${p.name} (${p.unit}) - ${dlgIsAm ? "መግዣ" : "Cost"}: ${MoneyFormatter.formatCents(p.costPriceCents)}'),
                    );
                  }).toList(),
                  onChanged: (p) {
                    if (p != null) {
                      setDialogState(() => selectedProduct = p);
                    }
                  },
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: qtyCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: dlgIsAm
                        ? 'ለአንድ ሽያጭ የሚያስፈልግ መጠን (${selectedProduct.unit}) *'
                        : 'Qty per 1 unit sold (${selectedProduct.unit}) *',
                    hintText: 'e.g. 0.02',
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(null),
                child: Text(dlgIsAm ? 'ሰርዝ' : 'Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  final qtyMilli = QuantityFormatter.parseQty(qtyCtrl.text);
                  if (qtyMilli <= 0) return;
                  Navigator.of(ctx).pop((materialProduct: selectedProduct, qtyMilli: qtyMilli));
                },
                child: Text(dlgIsAm ? 'ጨምር' : 'Add'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showAddOrEditProductDialog({Product? existing}) async {
    final isEdit = existing != null;
    final vatEnabled = await widget.repository.getVatEnabled();
    String selectedKind = existing?.kind ?? 'stockable';
    bool askPrice = existing?.askPrice ?? false;
    bool hasVat = existing?.hasVat ?? false;
    String vatMode = existing?.vatMode ?? 'before_vat';

    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final variantCtrl = TextEditingController(text: existing?.variant ?? '');
    final skuCtrl = TextEditingController(text: existing?.sku ?? '');
    final unitCtrl = TextEditingController(
      text: existing?.unit ?? (selectedKind == 'service' ? 'service' : 'pcs'),
    );
    final initialDisplayPriceCents = existing != null
        ? ((existing.hasVat && existing.vatMode == 'before_vat')
            ? (existing.sellPriceCents - existing.vatCents)
            : existing.sellPriceCents)
        : 0;
    final sellPriceCtrl = TextEditingController(
      text: existing != null ? (initialDisplayPriceCents / 100).toStringAsFixed(2) : '',
    );
    final costPriceCtrl = TextEditingController(
      text: existing != null ? (existing.costPriceCents / 100).toStringAsFixed(2) : '',
    );
    final lowStockCtrl = TextEditingController(
      text: existing?.lowStockAtMilli != null
          ? QuantityFormatter.formatDisplay(existing!.lowStockAtMilli!)
          : '5',
    );
    final openingStockCtrl = TextEditingController(text: '0');
    final List<_VariantDraft> variantDrafts = [];

    // Optional local-only product image (never synced to server)
    File? selectedImageFile = isEdit ? await ProductImageService.getImageFile(existing.id) : null;
    bool imageRemoved = false;
    bool imageChanged = false;

    // Load existing materials if consumable
    List<({Product materialProduct, int qtyMilli})> materials = [];
    if (isEdit && selectedKind == 'consumable') {
      final existingMats = await widget.repository.getProductMaterials(existing.id);
      for (final em in existingMats) {
        final p = await widget.repository.getProduct(em.materialProductId);
        if (p != null) {
          materials.add((materialProduct: p, qtyMilli: em.qtyMilli));
        }
      }
    }

    // Load active product names to detect duplicates
    final activeProducts = await widget.repository.listProducts();
    final existingNamesMap = <String, String>{};
    for (final pw in activeProducts) {
      if (existing != null && pw.product.id == existing.id) continue;
      if (pw.product.sku == 'INSTANT_SALE') continue;
      existingNamesMap[pw.product.name.trim().toLowerCase()] = pw.product.name;
    }

    if (!mounted) return;

    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final title = isEdit ? (isAm ? 'ዕቃ አሻሽል' : 'Edit Item') : (isAm ? 'አዲስ ዕቃ መዝግብ' : 'Add Item');

    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final dlgIsAm = Localizations.localeOf(ctx).languageCode == 'am';
          final isProduct = selectedKind == 'stockable';
          final isService = selectedKind == 'service';
          final isConsumable = selectedKind == 'consumable';

          final enteredName = nameCtrl.text.trim().toLowerCase();
          final duplicateExistingName = enteredName.isNotEmpty ? existingNamesMap[enteredName] : null;
          final isDuplicateName = duplicateExistingName != null;

          // Calculate estimated material cost and margin for consumable
          int estimatedMatCostCents = 0;
          for (final m in materials) {
            estimatedMatCostCents += ((m.qtyMilli * m.materialProduct.costPriceCents) + 500) ~/ 1000;
          }
          final enteredSellPriceCents = MoneyFormatter.parseCents(sellPriceCtrl.text);
          final calculatedVatCents = hasVat
              ? (vatMode == 'before_vat'
                  ? VatCalculator.vatFromBeforePrice(enteredSellPriceCents)
                  : VatCalculator.vatFromInclusivePrice(enteredSellPriceCents))
              : 0;
          final sellPriceCents = hasVat && vatMode == 'before_vat'
              ? enteredSellPriceCents + calculatedVatCents
              : enteredSellPriceCents;
          final netSellPriceCents = hasVat
              ? sellPriceCents - calculatedVatCents
              : sellPriceCents;
          final costPriceCents = MoneyFormatter.parseCents(costPriceCtrl.text);
          final effectiveCostCents = isConsumable ? estimatedMatCostCents : costPriceCents;
          final isSellingLessThanCost = effectiveCostCents > 0 && sellPriceCents > 0 && sellPriceCents < effectiveCostCents;

          final marginCents = sellPriceCents - estimatedMatCostCents;
          final marginPct = sellPriceCents > 0
              ? ((marginCents * 100.0) / sellPriceCents).toStringAsFixed(1)
              : '0.0';

          final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
          final maxHeight = MediaQuery.of(ctx).size.height * 0.92;

          return Padding(
            padding: EdgeInsets.only(bottom: bottomInset),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 10),
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Theme.of(ctx).colorScheme.outlineVariant,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 12, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.of(ctx).pop(false),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                    // Optional local-only product image picker
                    Row(
                      children: [
                        Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: Theme.of(ctx).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Theme.of(ctx).colorScheme.outlineVariant,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: selectedImageFile != null
                              ? Image.file(
                                  selectedImageFile!,
                                  fit: BoxFit.cover,
                                )
                              : Icon(
                                  Icons.image_outlined,
                                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                                ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () async {
                                  final picked = await _pickProductImage(ImageSource.gallery);
                                  if (picked != null) {
                                    setDialogState(() {
                                      selectedImageFile = picked;
                                      imageRemoved = false;
                                      imageChanged = true;
                                    });
                                  }
                                },
                                icon: const Icon(Icons.photo_library_outlined, size: 16),
                                label: Text(dlgIsAm ? 'ፎቶ' : 'Photo'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () async {
                                  final picked = await _pickProductImage(ImageSource.camera);
                                  if (picked != null) {
                                    setDialogState(() {
                                      selectedImageFile = picked;
                                      imageRemoved = false;
                                      imageChanged = true;
                                    });
                                  }
                                },
                                icon: const Icon(Icons.camera_alt_outlined, size: 16),
                                label: Text(dlgIsAm ? 'ካሜራ' : 'Camera'),
                              ),
                              if (selectedImageFile != null)
                                TextButton.icon(
                                  onPressed: () {
                                    setDialogState(() {
                                      selectedImageFile = null;
                                      imageRemoved = true;
                                      imageChanged = false;
                                    });
                                  },
                                  icon: Icon(Icons.delete_outline, size: 16, color: Colors.red.shade700),
                                  label: Text(
                                    dlgIsAm ? 'አስወግድ' : 'Remove',
                                    style: TextStyle(color: Colors.red.shade700),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      dlgIsAm ? 'ምን ዓይነት ዕቃ ነው የሚመዘግቡት?' : 'What are you adding?',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(
                          value: 'stockable',
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(dlgIsAm ? '📦 ዕቃ' : '📦 Product', maxLines: 1),
                          ),
                        ),
                        ButtonSegment(
                          value: 'service',
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(dlgIsAm ? '🛠 አገልግሎት' : '🛠 Service', maxLines: 1),
                          ),
                        ),
                        ButtonSegment(
                          value: 'consumable',
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(dlgIsAm ? '🧪 የተዘጋጀ' : '🧪 Consumable', maxLines: 1),
                          ),
                        ),
                      ],
                      selected: {selectedKind},
                      onSelectionChanged: (newSelection) async {
                        final newKind = newSelection.first;
                        if (isEdit && newKind != existing.kind) {
                          try {
                            await widget.repository.validateProductKindChange(existing, newKind);
                          } catch (e) {
                            if (ctx.mounted) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                SnackBar(
                                  backgroundColor: Colors.red,
                                  content: Text(e.toString().replaceAll('StateError: ', '')),
                                ),
                              );
                            }
                            return;
                          }
                        }

                        setDialogState(() {
                          selectedKind = newKind;
                          if (selectedKind == 'service' && unitCtrl.text == 'pcs') {
                            unitCtrl.text = 'service';
                          } else if (selectedKind != 'service' && unitCtrl.text == 'service') {
                            unitCtrl.text = 'pcs';
                          }
                        });
                      },
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: nameCtrl,
                      autofocus: !isEdit,
                      decoration: InputDecoration(
                        labelText: dlgIsAm ? 'ስም *' : 'Name *',
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    if (isEdit) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: variantCtrl,
                        decoration: InputDecoration(
                          labelText: dlgIsAm ? 'ልዩነት / ዓይነት (አማራጭ)' : 'Variant (Optional, e.g. Large, Red)',
                        ),
                      ),
                    ],
                    if (isDuplicateName) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: Theme.of(context).brightness == Brightness.dark
                              ? const Color(0xFF78350F).withValues(alpha: 0.35)
                              : Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: Theme.of(context).brightness == Brightness.dark
                                ? const Color(0xFFF59E0B)
                                : Colors.amber.shade700,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: Theme.of(context).brightness == Brightness.dark
                                  ? const Color(0xFFF59E0B)
                                  : Colors.amber.shade900,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                dlgIsAm
                                    ? 'ማስጠንቀቂያ፡ "$duplicateExistingName" የሚል ዕቃ አስቀድሞ አለ! የተደገመ ስም ነው።'
                                    : 'Warning: "$duplicateExistingName" already exists! This name is duplicated.',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(context).brightness == Brightness.dark
                                      ? const Color(0xFFFDE68A)
                                      : const Color(0xFF78350F),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (isProduct && (isEdit || variantDrafts.isEmpty)) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: skuCtrl,
                        decoration: InputDecoration(
                          labelText: Localizations.localeOf(context).languageCode == 'om'
                              ? 'Baarkoodii (Filannoo)'
                              : (dlgIsAm ? 'ባርኮድ (አስፈላጊ አይደለም)' : 'Barcode (Optional)'),
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: sellPriceCtrl,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: InputDecoration(
                              labelText: dlgIsAm ? 'መሸጫ ዋጋ (ብር) *' : 'Sell Price ETB *',
                            ),
                            onChanged: (_) => setDialogState(() {}),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: unitCtrl,
                            decoration: InputDecoration(
                              labelText: dlgIsAm ? 'መለኪያ *' : 'Unit *',
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (vatEnabled || (isEdit && existing.hasVat)) ...[
                      const SizedBox(height: 6),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(
                          dlgIsAm ? 'ቫት (15%) አለው' : 'Has VAT (15%)',
                          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                        value: hasVat,
                        onChanged: (val) => setDialogState(() => hasVat = val),
                      ),
                      if (hasVat) ...[
                        SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(
                              value: 'before_vat',
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  dlgIsAm ? 'ከቫት በፊት (+15%)' : 'Before VAT (+15%)',
                                  maxLines: 1,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                            ButtonSegment(
                              value: 'with_vat',
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  dlgIsAm ? 'ከቫት ጋር (15%)' : 'With VAT (incl.)',
                                  maxLines: 1,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          ],
                          selected: {vatMode},
                          onSelectionChanged: (sel) {
                            setDialogState(() => vatMode = sel.first);
                          },
                        ),
                        if (enteredSellPriceCents > 0) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: Theme.of(context).colorScheme.outlineVariant,
                              ),
                            ),
                            child: Column(
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      dlgIsAm ? 'ዋጋ (ከቫት በፊት):' : 'Price before VAT:',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    Text(
                                      MoneyFormatter.formatCents(netSellPriceCents),
                                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      dlgIsAm ? 'ቫት (15%):' : 'VAT (15%):',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    Text(
                                      MoneyFormatter.formatCents(calculatedVatCents),
                                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                ),
                                const Divider(height: 8),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      dlgIsAm ? 'ጠቅላላ መሸጫ (ከቫት ጋር):' : 'Total Sell Price:',
                                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                                    ),
                                    Text(
                                      MoneyFormatter.formatCents(sellPriceCents),
                                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ],
                    if (isProduct || isService) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: costPriceCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: isService
                              ? (dlgIsAm ? 'የወጪ ዋጋ (አስፈላጊ አይደለም)' : 'Cost Price ETB (Optional)')
                              : (dlgIsAm ? 'መግዣ ዋጋ (ብር)' : 'Cost Price ETB'),
                        ),
                        onChanged: (_) => setDialogState(() {}),
                      ),
                    ],
                    if (isSellingLessThanCost) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: Theme.of(context).brightness == Brightness.dark
                              ? const Color(0xFF78350F).withValues(alpha: 0.35)
                              : Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: Theme.of(context).brightness == Brightness.dark
                                ? const Color(0xFFF59E0B)
                                : Colors.amber.shade700,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: Theme.of(context).brightness == Brightness.dark
                                  ? const Color(0xFFF59E0B)
                                  : Colors.amber.shade900,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                dlgIsAm
                                    ? 'ማስጠንቀቂያ፡ የመሸጫ ዋጋ (${MoneyFormatter.formatCents(sellPriceCents)}) ከመግዣ ዋጋ (${MoneyFormatter.formatCents(effectiveCostCents)}) ያነሰ ነው!'
                                    : 'Warning: Selling price (${MoneyFormatter.formatCents(sellPriceCents)}) is less than cost price (${MoneyFormatter.formatCents(effectiveCostCents)})!',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(context).brightness == Brightness.dark
                                      ? const Color(0xFFFDE68A)
                                      : const Color(0xFF78350F),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (isService) ...[
                      const SizedBox(height: 10),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          dlgIsAm ? 'በሽያጭ ወቅት ዋጋ ጠይቅ' : 'Ask price at every sale',
                          style: const TextStyle(fontSize: 13.5),
                        ),
                        subtitle: Text(
                          dlgIsAm ? 'ወደ ቅርጫት ሲጨመር ዋጋ ይጠይቃል' : 'Prompt for price when adding to cart',
                          style: const TextStyle(fontSize: 11),
                        ),
                        value: askPrice,
                        onChanged: (val) => setDialogState(() => askPrice = val),
                      ),
                    ],
                    if (isProduct) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: lowStockCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: dlgIsAm ? 'ዝቅተኛ የስቶክ ገደብ' : 'Low Stock Alert Limit',
                        ),
                      ),
                      if (!isEdit && variantDrafts.isEmpty) ...[
                        const SizedBox(height: 10),
                        TextField(
                          controller: openingStockCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(
                            labelText: dlgIsAm ? 'የመጀመሪያ ስቶክ' : 'Opening Stock',
                          ),
                        ),
                      ],
                    ],
                    if (!isEdit) ...[
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            dlgIsAm ? 'ልዩነቶች (Variants)' : 'Variants (Optional)',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                          TextButton.icon(
                            icon: const Icon(Icons.add, size: 16),
                            label: Text(dlgIsAm ? 'ልዩነት ጨምር' : 'Add Variant'),
                            onPressed: () {
                              setDialogState(() {
                                variantDrafts.add(_VariantDraft());
                              });
                            },
                          ),
                        ],
                      ),
                      if (variantDrafts.isEmpty)
                        Text(
                          dlgIsAm
                              ? 'ለምሳሌ፡ S, M, L ወይም ቀይ, ሰማያዊ — እያንዳንዱ እንደ ራሱ ዕቃ ይመዘገባል። ለእያንዳንዱ ልዩነት የተለየ ፎቶ ማስገባት ይችላሉ።'
                              : 'e.g. S, M, L or 500ml, 1L — each becomes its own item using the base price, unit & photo unless overridden.',
                          style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ...variantDrafts.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final v = entry.value;
                        return Container(
                          margin: const EdgeInsets.only(top: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: Theme.of(context).colorScheme.outlineVariant,
                            ),
                          ),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: v.variantCtrl,
                                      decoration: InputDecoration(
                                        isDense: true,
                                        labelText: dlgIsAm
                                            ? 'የልዩነት ስም #${idx + 1} *'
                                            : 'Variant #${idx + 1} * (e.g. Large)',
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline, color: Colors.red, size: 20),
                                    onPressed: () {
                                      setDialogState(() {
                                        final removed = variantDrafts.removeAt(idx);
                                        removed.dispose();
                                      });
                                    },
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: v.sellPriceCtrl,
                                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                      decoration: InputDecoration(
                                        isDense: true,
                                        labelText: dlgIsAm ? 'መሸጫ (አማራጭ)' : 'Sell Price (opt.)',
                                        hintText: sellPriceCtrl.text.isNotEmpty ? sellPriceCtrl.text : '0.00',
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: TextField(
                                      controller: v.costPriceCtrl,
                                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                      decoration: InputDecoration(
                                        isDense: true,
                                        labelText: dlgIsAm ? 'መግዣ (አማራጭ)' : 'Cost Price (opt.)',
                                        hintText: costPriceCtrl.text.isNotEmpty ? costPriceCtrl.text : '0.00',
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  if (isProduct) ...[
                                    Expanded(
                                      child: TextField(
                                        controller: v.openingStockCtrl,
                                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                        decoration: InputDecoration(
                                          isDense: true,
                                          labelText: dlgIsAm ? 'መጀመሪያ ስቶክ' : 'Stock (opt.)',
                                          hintText: '0',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                  Expanded(
                                    child: TextField(
                                      controller: v.skuCtrl,
                                      decoration: InputDecoration(
                                        isDense: true,
                                        labelText: dlgIsAm ? 'ባርኮድ (አማራጭ)' : 'SKU (opt.)',
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Container(
                                    width: 48,
                                    height: 48,
                                    decoration: BoxDecoration(
                                      color: Theme.of(ctx).colorScheme.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: Theme.of(ctx).colorScheme.outlineVariant,
                                      ),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: v.imageFile != null
                                        ? Image.file(
                                            v.imageFile!,
                                            fit: BoxFit.cover,
                                          )
                                        : selectedImageFile != null
                                            ? Opacity(
                                                opacity: 0.45,
                                                child: Image.file(
                                                  selectedImageFile!,
                                                  fit: BoxFit.cover,
                                                ),
                                              )
                                            : Icon(
                                                Icons.image_outlined,
                                                size: 22,
                                                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                                              ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 4,
                                          children: [
                                            OutlinedButton.icon(
                                              key: Key('variant_photo_btn_$idx'),
                                              style: OutlinedButton.styleFrom(
                                                visualDensity: VisualDensity.compact,
                                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                              ),
                                              onPressed: () async {
                                                final picked = await _pickProductImage(ImageSource.gallery);
                                                if (picked != null) {
                                                  setDialogState(() {
                                                    v.imageFile = picked;
                                                  });
                                                }
                                              },
                                              icon: const Icon(Icons.photo_library_outlined, size: 15),
                                              label: Text(
                                                dlgIsAm ? 'ፎቶ' : 'Photo',
                                                style: const TextStyle(fontSize: 12),
                                              ),
                                            ),
                                            OutlinedButton.icon(
                                              key: Key('variant_camera_btn_$idx'),
                                              style: OutlinedButton.styleFrom(
                                                visualDensity: VisualDensity.compact,
                                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                              ),
                                              onPressed: () async {
                                                final picked = await _pickProductImage(ImageSource.camera);
                                                if (picked != null) {
                                                  setDialogState(() {
                                                    v.imageFile = picked;
                                                  });
                                                }
                                              },
                                              icon: const Icon(Icons.camera_alt_outlined, size: 15),
                                              label: Text(
                                                dlgIsAm ? 'ካሜራ' : 'Camera',
                                                style: const TextStyle(fontSize: 12),
                                              ),
                                            ),
                                            if (v.imageFile != null)
                                              TextButton.icon(
                                                key: Key('variant_remove_photo_btn_$idx'),
                                                style: TextButton.styleFrom(
                                                  visualDensity: VisualDensity.compact,
                                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                                ),
                                                onPressed: () {
                                                  setDialogState(() {
                                                    v.imageFile = null;
                                                  });
                                                },
                                                icon: Icon(Icons.delete_outline, size: 15, color: Colors.red.shade700),
                                                label: Text(
                                                  dlgIsAm ? 'አስወግድ' : 'Remove',
                                                  style: TextStyle(fontSize: 12, color: Colors.red.shade700),
                                                ),
                                              ),
                                          ],
                                        ),
                                        if (v.imageFile == null && selectedImageFile != null)
                                          Padding(
                                            padding: const EdgeInsets.only(top: 2),
                                            child: Text(
                                              dlgIsAm ? 'ዋናውን ፎቶ ይጠቀማል' : 'Uses main photo',
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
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
                      }),
                    ],
                    if (isConsumable) ...[
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            dlgIsAm ? 'ጥሬ ዕቃዎች:' : 'Materials used:',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                          TextButton.icon(
                            icon: const Icon(Icons.add, size: 16),
                            label: Text(dlgIsAm ? 'ጥሬ ዕቃ ጨምር' : 'Add Material'),
                            onPressed: () async {
                              final picked = await _showAddMaterialDialog(ctx, existing?.id);
                              if (picked != null) {
                                setDialogState(() {
                                  // replace or add
                                  materials.removeWhere((m) => m.materialProduct.id == picked.materialProduct.id);
                                  materials.add(picked);
                                });
                              }
                            },
                          ),
                        ],
                      ),
                      if (materials.isEmpty)
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            dlgIsAm ? 'ምንም ጥሬ ዕቃ አልተመረጠም።' : 'No raw materials selected. (Optional recipe)',
                            style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                          ),
                        )
                      else ...[
                        ...materials.map((m) {
                          final costCents = ((m.qtyMilli * m.materialProduct.costPriceCents) + 500) ~/ 1000;
                          final isDark = Theme.of(context).brightness == Brightness.dark;
                          return Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: isDark ? const Color(0xFF581C87).withValues(alpha: 0.35) : Colors.purple.shade50,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: isDark ? const Color(0xFF7E22CE) : Colors.purple.shade200),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        m.materialProduct.name,
                                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                      ),
                                      Text(
                                        '${QuantityFormatter.formatDisplay(m.qtyMilli)} ${m.materialProduct.unit} '
                                        '(${MoneyFormatter.formatCents(costCents)})',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.close, size: 18, color: Colors.red),
                                  onPressed: () {
                                    setDialogState(() {
                                      materials.removeWhere((item) => item.materialProduct.id == m.materialProduct.id);
                                    });
                                  },
                                ),
                              ],
                            ),
                          );
                        }),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    dlgIsAm ? 'ግምታዊ የጥሬ ዕቃ ዋጋ:' : 'Est. Material Cost:',
                                    style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                                  ),
                                  Text(
                                    MoneyFormatter.formatCents(estimatedMatCostCents),
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                  ),
                                ],
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    Localizations.localeOf(context).languageCode == 'om'
                                        ? "Bu'aa tokkoon tokkoo:"
                                        : (dlgIsAm ? 'የአንዱ ትርፍ:' : 'Margin per unit:'),
                                    style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                                  ),
                                  Text(
                                    '${MoneyFormatter.formatCents(marginCents)} ($marginPct%)',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                      color: marginCents >= 0
                                          ? (Theme.of(context).brightness == Brightness.dark ? const Color(0xFF4ADE80) : Colors.green.shade800)
                                          : Colors.red,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: Text(dlgIsAm ? 'ሰርዝ' : 'Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                onPressed: () async {
                  if (nameCtrl.text.trim().isEmpty) return;

                  if (isDuplicateName) {
                    final proceed = await showDialog<bool>(
                      context: ctx,
                      builder: (warnCtx) => AlertDialog(
                        title: Row(
                          children: [
                            const Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 26),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                dlgIsAm ? 'የተደገመ ስም ማስጠንቀቂያ' : 'Duplicate Name Warning',
                              ),
                            ),
                          ],
                        ),
                        content: Text(
                          dlgIsAm
                              ? '"$duplicateExistingName" በሚል ስም የተመዘገበ ዕቃ አስቀድሞ አለ። የተደገመ ስም ያለው ዕቃ መመዝገብ እርግጠኛ ነዎት?'
                              : 'A product named "$duplicateExistingName" already exists. Are you sure you want to proceed with this duplicate name?',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(warnCtx).pop(false),
                            child: Text(dlgIsAm ? 'ተመለስ' : 'Go Back'),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.amber.shade800,
                            ),
                            onPressed: () => Navigator.of(warnCtx).pop(true),
                            child: Text(dlgIsAm ? 'ቀጥል' : 'Proceed Anyway'),
                          ),
                        ],
                      ),
                    );
                    if (proceed != true) return;
                  }

                  if (isSellingLessThanCost) {
                    final proceed = await showDialog<bool>(
                      context: ctx,
                      builder: (warnCtx) => AlertDialog(
                        title: Row(
                          children: [
                            const Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 26),
                            const SizedBox(width: 8),
                            Text(dlgIsAm ? 'የዋጋ ማስጠንቀቂያ' : 'Price Warning'),
                          ],
                        ),
                        content: Text(
                          dlgIsAm
                              ? 'የመሸጫ ዋጋው (${MoneyFormatter.formatCents(sellPriceCents)}) ከመግዣ ዋጋው (${MoneyFormatter.formatCents(effectiveCostCents)}) ያነሰ ነው። ዕቃው በኪሳራ ይሸጣል።\n\nእርግጠኛ ነዎት መመዝገብ ይፈልጋሉ?'
                              : 'Selling price (${MoneyFormatter.formatCents(sellPriceCents)}) is less than cost price (${MoneyFormatter.formatCents(effectiveCostCents)}). This item will be sold at a loss.\n\nAre you sure you want to proceed?',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(warnCtx).pop(false),
                            child: Text(dlgIsAm ? 'ተመለስ' : 'Go Back'),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.amber.shade800,
                            ),
                            onPressed: () => Navigator.of(warnCtx).pop(true),
                            child: Text(dlgIsAm ? 'ቀጥል' : 'Proceed Anyway'),
                          ),
                        ],
                      ),
                    );
                    if (proceed != true) return;
                  }
                  Navigator.of(ctx).pop(true);
                },
                child: Text(isEdit ? (dlgIsAm ? 'አሻሽል' : 'Update') : (dlgIsAm ? 'መዝግብ' : 'Save')),
                    ),
                  ),
                ],
              ),
            ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (result == true) {
      final name = nameCtrl.text.trim();
      final sku = skuCtrl.text.trim().isNotEmpty ? skuCtrl.text.trim() : null;
      final unit = unitCtrl.text.trim().isNotEmpty ? unitCtrl.text.trim() : 'pcs';
      final enteredSellPriceCents = MoneyFormatter.parseCents(sellPriceCtrl.text);
      final finalVatCents = hasVat
          ? (vatMode == 'before_vat'
              ? VatCalculator.vatFromBeforePrice(enteredSellPriceCents)
              : VatCalculator.vatFromInclusivePrice(enteredSellPriceCents))
          : 0;
      final sellPriceCents = hasVat && vatMode == 'before_vat'
          ? enteredSellPriceCents + finalVatCents
          : enteredSellPriceCents;
      final costPriceCents = MoneyFormatter.parseCents(costPriceCtrl.text);
      final lowStockMilli = QuantityFormatter.parseQty(lowStockCtrl.text);

      final materialPayload = selectedKind == 'consumable'
          ? materials.map((m) => {
              'product_id': m.materialProduct.id,
              'qty_milli': m.qtyMilli,
            }).toList()
          : null;

      try {
        if (isEdit) {
          final cleanVariant = variantCtrl.text.trim();
          final updated = existing.copyWith(
            name: name,
            variant: Value(cleanVariant.isNotEmpty ? cleanVariant : null),
            sku: sku != null ? Value(sku) : const Value.absent(),
            unit: unit,
            sellPriceCents: sellPriceCents,
            costPriceCents: costPriceCents,
            lowStockAtMilli: Value(selectedKind == 'stockable' && lowStockMilli > 0 ? lowStockMilli : null),
            kind: selectedKind,
            askPrice: selectedKind == 'service' ? askPrice : false,
            hasVat: hasVat,
            vatMode: vatMode,
            vatCents: finalVatCents,
          );
          await widget.repository.updateProduct(updated, materials: materialPayload);
          if (imageRemoved) {
            final existingFile = await ProductImageService.getImageFile(existing.id);
            await ProductImageService.deleteImage(existing.id);
            if (existingFile != null) {
              await FileImage(existingFile).evict();
            }
          } else if (imageChanged && selectedImageFile != null) {
            final saved = await ProductImageService.saveImage(existing.id, selectedImageFile!);
            await FileImage(saved).evict();
          }
        } else {
          final validVariants = variantDrafts
              .where((v) => v.variantCtrl.text.trim().isNotEmpty)
              .toList();
          if (validVariants.isNotEmpty) {
            final createdVariants = await widget.repository.createProductWithVariants(
              name: name,
              unit: unit,
              kind: selectedKind,
              sellPriceCents: sellPriceCents,
              costPriceCents: costPriceCents,
              lowStockAtMilli: selectedKind == 'stockable' && lowStockMilli > 0 ? lowStockMilli : null,
              askPrice: selectedKind == 'service' ? askPrice : false,
              hasVat: hasVat,
              vatMode: vatMode,
              vatCents: finalVatCents,
              materials: materialPayload,
              variants: validVariants.map((v) {
                final vSellText = v.sellPriceCtrl.text.trim();
                final vCostText = v.costPriceCtrl.text.trim();
                final vStockText = v.openingStockCtrl.text.trim();
                final vSkuText = v.skuCtrl.text.trim();
                return (
                  variant: v.variantCtrl.text.trim(),
                  sellPriceCents: vSellText.isNotEmpty ? MoneyFormatter.parseCents(vSellText) : null,
                  costPriceCents: vCostText.isNotEmpty ? MoneyFormatter.parseCents(vCostText) : null,
                  openingStockMilli: vStockText.isNotEmpty ? QuantityFormatter.parseQty(vStockText) : null,
                  sku: vSkuText.isNotEmpty ? vSkuText : null,
                );
              }).toList(),
            );
            for (var i = 0; i < createdVariants.length && i < validVariants.length; i++) {
              final variantImage = validVariants[i].imageFile ?? selectedImageFile;
              if (variantImage != null) {
                final saved = await ProductImageService.saveImage(createdVariants[i].id, variantImage);
                await FileImage(saved).evict();
              }
            }
          } else {
            final openingMilli = QuantityFormatter.parseQty(openingStockCtrl.text);
            final created = await widget.repository.createProduct(
              name: name,
              sku: sku,
              unit: unit,
              sellPriceCents: sellPriceCents,
              costPriceCents: costPriceCents,
              lowStockAtMilli: selectedKind == 'stockable' && lowStockMilli > 0 ? lowStockMilli : null,
              openingStockMilli: selectedKind == 'stockable' && openingMilli > 0 ? openingMilli : null,
              kind: selectedKind,
              askPrice: selectedKind == 'service' ? askPrice : false,
              hasVat: hasVat,
              vatMode: vatMode,
              vatCents: finalVatCents,
              materials: materialPayload,
            );
            if (imageChanged && selectedImageFile != null) {
              final saved = await ProductImageService.saveImage(created.id, selectedImageFile!);
              await FileImage(saved).evict();
            }
          }
        }

        widget.onMutation?.call();
        setState(() {});
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: Colors.red.shade700,
              content: Text(e.toString()),
            ),
          );
        }
      }
    }

    for (final v in variantDrafts) {
      v.dispose();
    }
    variantCtrl.dispose();
  }

  Future<void> _confirmDeleteProduct(Product product) async {
    final isUsed = await widget.repository.isUsedAsMaterial(product.id);
    if (isUsed) {
      if (mounted) {
        showDialog(
          context: context,
          builder: (ctx) {
            final dlgIsAm = Localizations.localeOf(ctx).languageCode == 'am';
            return AlertDialog(
              title: Text(dlgIsAm ? 'መሰረዝ አይቻልም' : 'Cannot Delete'),
              content: Text(
                dlgIsAm
                    ? 'ይህን ዕቃ መሰረዝ አይቻልም፡ በሌሎች አዘገጃጀቶች ውስጥ እንደ ጥሬ ዕቃ ተመዝግቧል።\n\nከመሰረዝዎ በፊት ከአዘገጃጀቶቹ ላይ ያስወግዱት።'
                    : 'Cannot delete "${product.name}" because it is used as a raw material in one or more recipes.\n\n'
                        'Remove it from recipes before deleting.',
              ),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('OK'),
                ),
              ],
            );
          },
        );
      }
      return;
    }

    if (!mounted) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final dlgIsAm = Localizations.localeOf(ctx).languageCode == 'am';
        return AlertDialog(
          title: Text(dlgIsAm ? 'ዕቃ ሰርዝ' : 'Delete Product'),
          content: Text(
            dlgIsAm
                ? '"${product.name}"ን ከዕቃዎች ዝርዝር መሰረዝ እንደሚፈልጉ እርግጠኛ ነዎት?'
                : 'Are you sure you want to remove "${product.name}" from your catalog?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(dlgIsAm ? 'ተመለስ' : 'Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(dlgIsAm ? 'ሰርዝ' : 'Delete'),
            ),
          ],
        );
      },
    );

    if (confirm == true) {
      await widget.repository.deleteProduct(product.id);
      widget.onMutation?.call();
      setState(() {});
    }
  }

  void _showProductOptions(ProductWithStock item) {
    final p = item.product;
    final isStockable = item.isStockable;
    final stockFormatted = QuantityFormatter.formatDisplay(item.stockMilli);

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        final sheetIsAm = Localizations.localeOf(ctx).languageCode == 'am';
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  FutureBuilder<File?>(
                    future: ProductImageService.getImageFile(p.id),
                    builder: (context, snap) {
                      final imgFile = snap.data;
                      if (imgFile == null) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.file(
                            imgFile,
                            width: 48,
                            height: 48,
                            fit: BoxFit.cover,
                          ),
                        ),
                      );
                    },
                  ),
                  Expanded(
                    child: Text(
                      p.displayName,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  Text(
                    '${MoneyFormatter.formatCents(p.sellPriceCents)} / ${p.unit}',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                  ),
                ],
              ),
              if (p.hasVat && p.vatCents > 0) ...[
                const SizedBox(height: 4),
                Text(
                  sheetIsAm
                      ? 'ቫት (15%): ${MoneyFormatter.formatCents(p.vatCents)} (ከቫት በፊት: ${MoneyFormatter.formatCents(p.sellPriceCents - p.vatCents)})'
                      : 'VAT (15%): ${MoneyFormatter.formatCents(p.vatCents)} (Before VAT: ${MoneyFormatter.formatCents(p.sellPriceCents - p.vatCents)})',
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
                ),
              ],
              const SizedBox(height: 6),
              if (isStockable)
                Text(
                  _perms.canViewCost
                      ? (sheetIsAm
                          ? 'ስቶክ: $stockFormatted ${p.unit} • መግዣ: ${MoneyFormatter.formatCents(p.costPriceCents)}'
                          : 'Stock: $stockFormatted ${p.unit} • Cost: ${MoneyFormatter.formatCents(p.costPriceCents)}')
                      : (sheetIsAm
                          ? 'ስቶክ: $stockFormatted ${p.unit}'
                          : 'Stock: $stockFormatted ${p.unit}'),
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
                )
              else if (item.isService)
                Text(
                  sheetIsAm ? '🛠 አገልግሎት • ስቶክ አይቆጠርም' : '🛠 Service • No stock tracking',
                  style: TextStyle(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF60A5FA)
                        : Colors.blue.shade700,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                )
              else
                Text(
                  sheetIsAm ? '🧪 የተዘጋጀ • ስቶክ የሚቆጠረው በጥሬ ዕቃ ነው' : '🧪 Consumable • Stock tracked via raw materials',
                  style: TextStyle(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFFC084FC)
                        : Colors.purple.shade700,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              if (isStockable && item.stockByLocation.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    ...item.stockByLocation.entries.map((e) {
                      final locName = item.locationNames[e.key] ?? e.key;
                      return Chip(
                        label: Text('$locName: ${QuantityFormatter.formatDisplay(e.value)} ${p.unit}'),
                        visualDensity: VisualDensity.compact,
                      );
                    }),
                    if (item.inTransitMilli > 0)
                      Chip(
                        avatar: const Icon(Icons.local_shipping, size: 16, color: Colors.amber),
                        label: Text(
                          sheetIsAm
                              ? 'በዝውውር ላይ: ${QuantityFormatter.formatDisplay(item.inTransitMilli)} ${p.unit}'
                              : 'In transit: ${QuantityFormatter.formatDisplay(item.inTransitMilli)} ${p.unit}',
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
              ],
              const Divider(height: 20),
              if (isStockable && (_perms.canStockIn || _perms.canAdjustStock || _perms.canTransfer)) ...[
                if (_perms.canStockIn)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.add_shopping_cart, color: Colors.green),
                    title: Text(sheetIsAm ? 'ገቢ መዝግብ' : 'Stock In'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (c) => StockInScreen(
                            repository: widget.repository,
                            onMutation: widget.onMutation,
                          ),
                        ),
                      );
                    },
                  ),
                if (_perms.canAdjustStock)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.tune, color: Colors.orange),
                    title: Text(sheetIsAm ? 'ስቶክ ማስተካከል' : 'Adjust Stock'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (c) => AdjustScreen(
                            repository: widget.repository,
                            onMutation: widget.onMutation,
                          ),
                        ),
                      );
                    },
                  ),
                if (_perms.canTransfer)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.swap_horiz, color: Colors.teal),
                    title: Text(sheetIsAm ? 'ዕቃ ማስተላለፍ' : 'Transfer'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (c) => TransferScreen(
                            repository: widget.repository,
                            onMutation: widget.onMutation,
                          ),
                        ),
                      );
                    },
                  ),
                if (_perms.canEditProducts || _perms.canDeleteProducts)
                  const Divider(height: 12),
              ],
              if (_perms.canEditProducts)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.edit_outlined, color: Colors.blue),
                  title: Text(sheetIsAm ? 'መረጃ አሻሽል' : 'Edit Details'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _showAddOrEditProductDialog(existing: p);
                  },
                ),
              if (_perms.canDeleteProducts)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.delete_outline, color: Colors.red),
                  title: Text(sheetIsAm ? 'ዕቃ ሰርዝ' : 'Delete Product'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _confirmDeleteProduct(p);
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isAm = Localizations.localeOf(context).languageCode == 'am';
    final warningTokens = AppColors.warningTokens(isDark);
    return Scaffold(
      appBar: AppBar(
        title: Text(isAm ? 'የዕቃዎች ዝርዝር' : 'Products'),
      ),
      body: Column(
        children: [
          // Search Bar
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: isAm ? 'ዕቃዎችን ይፈልጉ (ለምሳሌ ስኳር፣ ጤፍ)...' : 'Search products (e.g. Sugar, Teff)...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                      )
                    : null,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 12),
              ),
              onChanged: _onSearchChanged,
            ),
          ),

          // Demo Data Banner
          if (_isDemoLoaded)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: warningTokens.bg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: warningTokens.border),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 20, color: warningTokens.fg),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isAm ? 'የሙከራ ዕቃዎች እየታዩ ነው' : 'Demo products active',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: warningTokens.fg),
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: isDark ? const Color(0xFFF87171) : Colors.red.shade900,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: _removeDemoProducts,
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: Text(isAm ? 'ሰርዝ' : 'Remove'),
                  ),
                ],
              ),
            ),

          // Filter Chips
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                ChoiceChip(
                  label: Text(isAm ? 'ሁሉም' : 'All'),
                  selected: !_filterLowStockOnly && _selectedKindFilter == 'all',
                  onSelected: (sel) {
                    setState(() {
                      _filterLowStockOnly = false;
                      _selectedKindFilter = 'all';
                    });
                  },
                ),
                const SizedBox(width: 8),
                FilterChip(
                  avatar: Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: _filterLowStockOnly
                        ? (isDark ? Colors.red.shade200 : Colors.red.shade900)
                        : (isDark ? Colors.orange.shade300 : Colors.orange.shade800),
                  ),
                  label: Text(isAm ? 'ያነሱ ዕቃዎች' : 'Low Stock'),
                  selected: _filterLowStockOnly,
                  selectedColor: isDark ? const Color(0xFF7F1D1D) : Colors.red.shade100,
                  checkmarkColor: isDark ? Colors.red.shade200 : Colors.red.shade900,
                  labelStyle: TextStyle(
                    fontWeight: _filterLowStockOnly ? FontWeight.bold : FontWeight.normal,
                    color: _filterLowStockOnly
                        ? (isDark ? Colors.red.shade200 : Colors.red.shade900)
                        : null,
                  ),
                  onSelected: (sel) => setState(() => _filterLowStockOnly = sel),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(isAm ? '📦 ዕቃዎች' : '📦 Products'),
                  selected: _selectedKindFilter == 'stockable',
                  onSelected: (sel) => setState(() => _selectedKindFilter = 'stockable'),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(isAm ? '🛠 አገልግሎቶች' : '🛠 Services'),
                  selected: _selectedKindFilter == 'service',
                  onSelected: (sel) => setState(() => _selectedKindFilter = 'service'),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(isAm ? '🧪 የተዘጋጁ' : '🧪 Consumables'),
                  selected: _selectedKindFilter == 'consumable',
                  onSelected: (sel) => setState(() => _selectedKindFilter = 'consumable'),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(isAm ? '🌾 ጥሬ ዕቃዎች' : '🌾 Materials'),
                  selected: _selectedKindFilter == 'material',
                  onSelected: (sel) => setState(() => _selectedKindFilter = 'material'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),

          Expanded(
            child: StreamBuilder<List<ProductWithStock>>(
              stream: widget.repository.watchProducts(
                query: _searchQuery,
                kindFilter: _selectedKindFilter,
              ),
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                final allProducts = snapshot.data!;
                final products = _filterLowStockOnly
                    ? allProducts.where((p) => p.isLow).toList()
                    : allProducts;

                if (products.isEmpty) {
                  if (_searchQuery.isNotEmpty) {
                    return Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.search_off_rounded, size: 48, color: Theme.of(context).colorScheme.outlineVariant),
                          const SizedBox(height: 12),
                          Text(
                            isAm ? 'ከ"$_searchQuery" ጋር የሚዛመድ ዕቃ የለም' : 'No matching products for "$_searchQuery"',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton(
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _searchQuery = '');
                            },
                            child: Text(isAm ? 'ፍለጋውን አጽዳ' : 'Clear Search'),
                          ),
                        ],
                      ),
                    );
                  }

                  if (_filterLowStockOnly) {
                    return EmptyStateWidget(
                      icon: Icons.check_circle_outline,
                      title: isAm ? 'ዝቅተኛ ክምችት ላይ ያለ ዕቃ የለም' : 'No low level stocks',
                      description: isAm
                          ? 'ሁሉም ዕቃዎች በቂ ክምችት አላቸው።'
                          : 'All products currently have sufficient stock levels.',
                      primaryButtonLabel: isAm ? 'ሁሉንም ዕቃዎች አሳይ' : 'Show All Products',
                      primaryButtonIcon: Icons.inventory_2_outlined,
                      onPrimaryPressed: () => setState(() => _filterLowStockOnly = false),
                    );
                  }

                  return EmptyStateWidget(
                    icon: Icons.inventory_2_outlined,
                    title: isAm ? 'ምንም ዕቃዎች አልተመዘገቡም' : 'No Products Yet',
                    description: isAm
                        ? 'የመጀመሪያዎን ዕቃ መዝግበው ሽያጭ ይጀምሩ ወይም ለሙከራ ዝግጁ የሆኑ የኢትዮጵያ ሱቅ ዕቃዎችን ይጫኑ።'
                        : 'Add your first item or load realistic sample products to try out the app immediately.',
                    primaryButtonLabel: isAm ? 'አዲስ ዕቃ መዝግብ' : 'Add Product',
                    primaryButtonIcon: Icons.add_circle_outline,
                    onPrimaryPressed: () => _showAddOrEditProductDialog(),
                    secondaryButtonLabel: isAm ? 'የሙከራ ዕቃዎችን ጫን' : 'Load Demo Items',
                    secondaryButtonIcon: Icons.auto_awesome,
                    onSecondaryPressed: _loadDemoProducts,
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  itemCount: products.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final item = products[index];
                    final p = item.product;
                    final stock = item.stockMilli;

                    final isDark = Theme.of(context).brightness == Brightness.dark;
                    SemanticColors badgeTokens;
                    String badgeText;
                    String subtitleText;

                    if (item.isService) {
                      badgeTokens = AppColors.infoTokens(isDark);
                      badgeText = '🛠 Service';
                      subtitleText = 'Price: ${p.askPrice ? 'Ask Price' : MoneyFormatter.formatCents(p.sellPriceCents)} • Service';
                    } else if (item.isConsumable) {
                      badgeTokens = isDark
                          ? const SemanticColors(
                              bg: Color(0xFF581C87),
                              fg: Color(0xFFC084FC),
                              border: Color(0xFF7E22CE),
                            )
                          : SemanticColors(
                              bg: Colors.purple.shade50,
                              fg: Colors.purple.shade900,
                              border: Colors.purple.shade200,
                            );
                      badgeText = '🧪 Consumable';
                      subtitleText = 'Price: ${MoneyFormatter.formatCents(p.sellPriceCents)} • Consumable';
                    } else {
                      subtitleText = 'Price: ${MoneyFormatter.formatCents(p.sellPriceCents)} • Stock: ${QuantityFormatter.formatDisplay(stock)} ${p.unit}';
                      if (item.isNegative) {
                        badgeTokens = AppColors.warningTokens(isDark);
                        badgeText = '⚠️ Negative (${QuantityFormatter.formatDisplay(stock)})';
                      } else if (item.isLow) {
                        badgeTokens = AppColors.dangerTokens(isDark);
                        badgeText = '🔴 Low (${QuantityFormatter.formatDisplay(stock)})';
                      } else {
                        badgeTokens = AppColors.successTokens(isDark);
                        badgeText = '🟢 In Stock';
                      }
                    }

                    return Card(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => _showProductOptions(item),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      p.displayName,
                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      subtitleText,
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                    if (item.isStockable && item.stockByLocation.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        children: [
                                          ...item.stockByLocation.entries.map((e) {
                                            final locName = item.locationNames[e.key] ?? e.key;
                                            return Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: isDark
                                                    ? Theme.of(context).colorScheme.surfaceContainerHighest
                                                    : Colors.grey.shade100,
                                                borderRadius: BorderRadius.circular(4),
                                                border: Border.all(
                                                  color: Theme.of(context).colorScheme.outline,
                                                  width: 0.8,
                                                ),
                                              ),
                                              child: Text(
                                                '$locName: ${QuantityFormatter.formatDisplay(e.value)}',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            );
                                          }),
                                          if (item.inTransitMilli > 0)
                                            Builder(builder: (ctx) {
                                              final transitTokens = AppColors.warningTokens(isDark);
                                              return Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: transitTokens.bg,
                                                  borderRadius: BorderRadius.circular(4),
                                                  border: Border.all(color: transitTokens.border, width: 0.8),
                                                ),
                                                child: Text(
                                                  '🚚 In transit: ${QuantityFormatter.formatDisplay(item.inTransitMilli)}',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: transitTokens.fg,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              );
                                            }),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: badgeTokens.bg,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: badgeTokens.border, width: 0.8),
                                ),
                                child: Text(
                                  badgeText,
                                  style: TextStyle(
                                    color: badgeTokens.fg,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
      floatingActionButton: _perms.canCreateProducts
          ? FloatingActionButton.extended(
              onPressed: () => _showAddOrEditProductDialog(),
              icon: const Icon(Icons.add),
              label: Text(isAm ? 'አዲስ ዕቃ መዝግብ' : 'Add Product'),
            )
          : null,
    );
  }
}

class _VariantDraft {
  final TextEditingController variantCtrl = TextEditingController();
  final TextEditingController sellPriceCtrl = TextEditingController();
  final TextEditingController costPriceCtrl = TextEditingController();
  final TextEditingController openingStockCtrl = TextEditingController();
  final TextEditingController skuCtrl = TextEditingController();
  File? imageFile;

  void dispose() {
    variantCtrl.dispose();
    sellPriceCtrl.dispose();
    costPriceCtrl.dispose();
    openingStockCtrl.dispose();
    skuCtrl.dispose();
  }
}
