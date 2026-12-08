<?php

declare(strict_types=1);

namespace App\Services\Telegram\Handlers;

use App\Models\Change;
use App\Models\Location;
use App\Models\Movement;
use App\Models\Product;
use App\Models\Shop;
use App\Models\User;
use App\Scopes\ShopScope;
use App\Services\ActivityLogger;
use App\Services\LedgerService;
use App\Services\PermissionService;
use App\Services\Telegram\BotStateService;
use App\Services\Telegram\TelegramClient;
use App\Services\Telegram\TelegramUi;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;

class ProductHandler
{
    public const PER_PAGE = 5;

    public function __construct(
        protected TelegramClient $telegram,
        protected BotStateService $botState,
        protected LedgerService $ledger,
        protected PermissionService $permissionService
    ) {}

    /**
     * Display paginated list of products for the shop.
     */
    public function handleList(int|string $chatId, ?User $user, int $page = 1): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        if ($user === null || empty($user->shop_id)) {
            $this->telegram->sendMessage($chatId, __('unknown_command'));
            return;
        }

        $shopId = (string) $user->shop_id;
        $shop = Shop::find($shopId);

        $total = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $shopId)
            ->whereNull('deleted_at_ms')
            ->count();

        if ($total === 0) {
            $buttons = [];
            if ($this->permissionService->can($user, 'products.create')) {
                $buttons[] = [
                    ['text' => __('btn_add_product'), 'callback_data' => 'prod:add:start'],
                    ['text' => __('btn_add_variants'), 'callback_data' => 'prod:add:variants_start'],
                ];
            }
            $this->telegram->sendMessage(
                $chatId,
                __('products_empty'),
                ['reply_markup' => TelegramUi::inlineKeyboard($buttons)]
            );
            return;
        }

        $totalPages = (int) ceil($total / self::PER_PAGE);
        $page = max(1, min($page, $totalPages));
        $offset = ($page - 1) * self::PER_PAGE;

        $products = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $shopId)
            ->whereNull('deleted_at_ms')
            ->orderBy('name', 'asc')
            ->skip($offset)
            ->take(self::PER_PAGE)
            ->get();

        $rows = [];
        $lowThreshold = $shop?->low_stock_default_milli ?? 5000;

        foreach ($products as $prod) {
            $stockMilli = $this->ledger->stockOf($prod);
            if ($stockMilli !== null) {
                $stockQty = LedgerService::formatQty($stockMilli);
                $lowMark = $stockMilli <= ($prod->low_stock_at_milli ?? $lowThreshold) ? '🔴 ' : '🟢 ';
            } else {
                $stockQty = $prod->isService() ? ($locale === 'en' ? 'Service' : 'አገልግሎት') : ($locale === 'en' ? 'Consumable' : 'የሚዘጋጅ');
                $lowMark = '✨ ';
            }
            $priceEtb = number_format($prod->sell_price_cents / 100, 2);

            $rows[] = [
                [
                    'text' => "{$lowMark}{$prod->displayName()} — {$stockQty} {$prod->unit} ({$priceEtb} ETB)",
                    'callback_data' => "prod:view:{$prod->id}",
                ],
            ];
        }

        // Action row: Add Product, Add Variants, and Low Stock filter
        $actionRow = [];
        if ($this->permissionService->can($user, 'products.create')) {
            $actionRow[] = ['text' => __('btn_add_product'), 'callback_data' => 'prod:add:start'];
            $actionRow[] = ['text' => __('btn_add_variants'), 'callback_data' => 'prod:add:variants_start'];
        }
        $actionRow[] = ['text' => '⚠️ ' . ($locale === 'en' ? 'Low Stock' : 'ያነሱ ዕቃዎች'), 'callback_data' => 'prod:lowstock:1'];
        $rows[] = $actionRow;

        // Pagination row
        if ($totalPages > 1) {
            $pagRow = [];
            if ($page > 1) {
                $prev = $page - 1;
                $pagRow[] = ['text' => '◀️ ' . ($locale === 'en' ? 'Prev' : 'ወደኋላ'), 'callback_data' => "prod:page:{$prev}"];
            }
            $pagRow[] = ['text' => "{$page} / {$totalPages}", 'callback_data' => 'noop:none:0'];
            if ($page < $totalPages) {
                $next = $page + 1;
                $pagRow[] = ['text' => ($locale === 'en' ? 'Next' : 'ወደፊት') . ' ▶️', 'callback_data' => "prod:page:{$next}"];
            }
            $rows[] = $pagRow;
        }

        $text = __('products_title', ['total' => $total]);
        $this->telegram->sendMessage($chatId, $text, [
            'reply_markup' => TelegramUi::inlineKeyboard($rows),
        ]);
    }

    /**
     * Display a detailed Product Card with per-location stock and in-transit tracking.
     */
    public function handleView(string $callbackId, int|string $chatId, int $messageId, string $productId, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        $shopId = (string) $user?->shop_id;
        /** @var Product|null $product */
        $product = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $shopId)
            ->where('id', $productId)
            ->whereNull('deleted_at_ms')
            ->first();

        if ($product === null) {
            $this->telegram->answerCallbackQuery($callbackId, 'Product not found', showAlert: true);
            return;
        }

        $this->telegram->answerCallbackQuery($callbackId);

        $shop = Shop::find($shopId);
        $totalStockMilli = $this->ledger->stockOf($product);
        if ($totalStockMilli !== null) {
            $totalStockFormatted = LedgerService::formatQty($totalStockMilli);
            $threshold = $product->low_stock_at_milli ?? $shop?->low_stock_default_milli ?? 5000;
            $isLow = $totalStockMilli <= $threshold;
            $badge = $isLow ? __('stock_badge_low') : __('stock_badge_ok');
        } else {
            $totalStockFormatted = $product->isService() ? ($locale === 'en' ? 'Service (No Stock)' : 'አገልግሎት') : ($locale === 'en' ? 'Consumable' : 'የሚዘጋጅ');
            $badge = '✨ ' . ($locale === 'en' ? 'Non-Stockable' : 'ስቶክ የሌለው');
        }

        // Cost price visibility check
        $canSeeCost = $this->permissionService->can($user, 'cost.view');
        $costPriceStr = $canSeeCost ? number_format($product->cost_price_cents / 100, 2) . ' ETB' : '—';
        $sellPriceStr = number_format($product->sell_price_cents / 100, 2) . ' ETB';

        // 1. Per-location stock (only locations the user is allowed to see)
        $allowedLocIds = $this->permissionService->getLocationIds($user);
        $locationsQuery = Location::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $shopId)
            ->where('is_active', true)
            ->whereNull('deleted_at_ms');
        if (!empty($allowedLocIds)) {
            $locationsQuery->whereIn('id', $allowedLocIds);
        }
        $allowedLocations = $locationsQuery->orderBy('is_default', 'desc')->orderBy('name', 'asc')->get();

        $locStockLines = [];
        foreach ($allowedLocations as $al) {
            $alStock = $this->ledger->stockOf($product, $al, $shopId);
            $alFormatted = LedgerService::formatQty($alStock);
            $kindIcon = $al->kind === 'warehouse' ? '🏭' : '🏬';
            $locStockLines[] = "• {$kindIcon} {$al->name}: <b>{$alFormatted} {$product->unit}</b>";
        }
        $locStockText = implode("\n", $locStockLines);

        // 2. In-transit tracking
        $inTransitMilli = (int) Movement::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $shopId)
            ->where('product_id', $product->id)
            ->where('type', 'transfer_out')
            ->whereNotNull('transfer_id')
            ->whereNotExists(function ($query): void {
                $query->select(DB::raw(1))
                    ->from('movements as in_m')
                    ->whereColumn('in_m.transfer_id', 'movements.transfer_id')
                    ->where('in_m.type', 'transfer_in');
            })
            ->sum(DB::raw('ABS(qty_milli)'));

        $transitText = '';
        if ($inTransitMilli > 0) {
            $transitFormatted = LedgerService::formatQty($inTransitMilli);
            $transitText = "\n🚚 " . ($locale === 'en' ? "In transit: <b>{$transitFormatted} {$product->unit}</b>" : "በመንገድ ላይ: <b>{$transitFormatted} {$product->unit}</b>");
        }

        $thresholdLineEn = $totalStockMilli !== null
            ? "• Low Stock Limit: <b>" . LedgerService::formatQty($threshold) . " {$product->unit}</b>\n"
            : "";
        $thresholdLineAm = $totalStockMilli !== null
            ? "• ዝቅተኛ ገደብ: <b>" . LedgerService::formatQty($threshold) . " {$product->unit}</b>\n"
            : "";

        $variantLineEn = !empty($product->variant)
            ? "• Variant: <b>" . htmlspecialchars($product->variant, ENT_QUOTES) . "</b>\n"
            : "";
        $variantLineAm = !empty($product->variant)
            ? "• ልዩነት: <b>" . htmlspecialchars($product->variant, ENT_QUOTES) . "</b>\n"
            : "";

        $vatLineEn = ($product->has_vat && $product->vat_cents > 0)
            ? "• VAT (15%): <b>" . number_format($product->vat_cents / 100, 2) . " ETB</b> (Before VAT: " . number_format(($product->sell_price_cents - $product->vat_cents) / 100, 2) . " ETB)\n"
            : "";
        $vatLineAm = ($product->has_vat && $product->vat_cents > 0)
            ? "• ቫት (15%): <b>" . number_format($product->vat_cents / 100, 2) . " ETB</b> (ከቫት በፊት: " . number_format(($product->sell_price_cents - $product->vat_cents) / 100, 2) . " ETB)\n"
            : "";

        $siblingText = '';
        if (!empty($product->variant_group_id)) {
            $siblings = Product::withoutGlobalScope(ShopScope::class)
                ->where('shop_id', $shopId)
                ->where('variant_group_id', $product->variant_group_id)
                ->where('id', '!=', $product->id)
                ->whereNull('deleted_at_ms')
                ->orderBy('variant', 'asc')
                ->pluck('variant')
                ->filter()
                ->values()
                ->all();
            if (!empty($siblings)) {
                $siblingList = implode(', ', array_map(fn ($v) => htmlspecialchars((string) $v, ENT_QUOTES), $siblings));
                $siblingText = "\n🎨 " . ($locale === 'en' ? "Other Variants: <b>{$siblingList}</b>" : "ሌሎች ልዩነቶች: <b>{$siblingList}</b>");
            }
        }

        $displayName = htmlspecialchars($product->displayName(), ENT_QUOTES);
        if ($locale === 'en') {
            $cardText = "📦 <b>Product Card: {$displayName}</b> {$badge}\n"
                . $variantLineEn
                . "• Selling Price: <b>{$sellPriceStr}</b>\n"
                . $vatLineEn
                . "• Cost Price: <b>{$costPriceStr}</b>\n"
                . "• Total Stock: <b>{$totalStockFormatted} {$product->unit}</b>\n"
                . $thresholdLineEn
                . "• SKU: <code>" . ($product->sku ?? '—') . "</code>\n\n"
                . "📍 <b>Stock by Location:</b>\n"
                . ($locStockText ?: "• (No locations configured)")
                . $transitText
                . $siblingText;
        } else {
            $cardText = "📦 <b>የዕቃ ካርድ: {$displayName}</b> {$badge}\n"
                . $variantLineAm
                . "• የመሸጫ ዋጋ: <b>{$sellPriceStr}</b>\n"
                . $vatLineAm
                . "• የግዢ ዋጋ: <b>{$costPriceStr}</b>\n"
                . "• ጠቅላላ ስቶክ: <b>{$totalStockFormatted} {$product->unit}</b>\n"
                . $thresholdLineAm
                . "• ባርኮድ/SKU: <code>" . ($product->sku ?? '—') . "</code>\n\n"
                . "📍 <b>ስቶክ በቦታ:</b>\n"
                . ($locStockText ?: "• (የተመዘገበ ቦታ የለም)")
                . $transitText
                . $siblingText;
        }

        // 3. Permission-gated buttons
        $canStockIn = $this->permissionService->can($user, 'stock.in');
        $canSale = $this->permissionService->can($user, 'sale.create');
        $canTransfer = $this->permissionService->can($user, 'transfer.create') && ($allowedLocations->count() > 1);
        $canPriceEdit = $this->permissionService->can($user, 'price.edit');
        $canAdjust = $this->permissionService->can($user, 'stock.adjust');
        $canDelete = $this->permissionService->can($user, 'products.delete');

        $buttons = [];
        $row1 = [];
        if ($canStockIn) {
            $row1[] = ['text' => __('btn_stock_in'), 'callback_data' => "stockin:start:{$product->id}"];
        }
        if ($canSale) {
            $row1[] = ['text' => __('btn_sale'), 'callback_data' => "sale:pick:{$product->id}"];
        }
        if (!empty($row1)) {
            $buttons[] = $row1;
        }

        $row2 = [];
        if ($canTransfer) {
            $row2[] = ['text' => '🚚 ' . ($locale === 'en' ? 'Transfer' : 'አስተላልፍ'), 'callback_data' => "trans:prod:{$product->id}"];
        }
        if ($canAdjust) {
            $row2[] = ['text' => __('btn_adjust'), 'callback_data' => "adj:start:{$product->id}"];
        }
        if (!empty($row2)) {
            $buttons[] = $row2;
        }

        $row3 = [];
        if ($canPriceEdit) {
            $row3[] = ['text' => '✏️ ' . ($locale === 'en' ? 'Edit Price' : 'ዋጋ ቀይር'), 'callback_data' => "prod:price:{$product->id}"];
        }
        if ($canDelete) {
            $row3[] = ['text' => __('btn_delete'), 'callback_data' => "prod:del:{$product->id}"];
        }
        if (!empty($row3)) {
            $buttons[] = $row3;
        }

        $buttons[] = [
            ['text' => '◀️ ' . ($locale === 'en' ? 'Back to List' : 'ወደ ዝርዝር ተመለስ'), 'callback_data' => 'prod:page:1'],
        ];

        $this->telegram->editMessageText($chatId, $messageId, $cardText, [
            'reply_markup' => TelegramUi::inlineKeyboard($buttons),
        ]);
    }

    /**
     * Search products by plain text query (name or sku).
     */
    public function handleSearch(int|string $chatId, string $query, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        $shopId = (string) $user?->shop_id;
        $trimmed = trim($query);

        $matches = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $shopId)
            ->whereNull('deleted_at_ms')
            ->where(function ($q) use ($trimmed): void {
                $q->where('name', 'LIKE', "%{$trimmed}%")
                    ->orWhere('variant', 'LIKE', "%{$trimmed}%")
                    ->orWhere('sku', 'LIKE', "%{$trimmed}%");
            })
            ->take(8)
            ->get();

        if ($matches->isEmpty()) {
            $buttons = [];
            if ($this->permissionService->can($user, 'products.create')) {
                $buttons[] = [
                    ['text' => __('btn_add_product'), 'callback_data' => 'prod:add:start'],
                ];
            }
            $this->telegram->sendMessage(
                $chatId,
                __('search_no_results', ['query' => htmlspecialchars($trimmed, ENT_QUOTES)]),
                ['reply_markup' => TelegramUi::inlineKeyboard($buttons)]
            );
            return;
        }

        $rows = [];
        foreach ($matches as $prod) {
            $stockMilli = $this->ledger->stockOf($prod);
            $stockQty = $stockMilli !== null
                ? LedgerService::formatQty($stockMilli)
                : ($prod->isService() ? ($locale === 'en' ? 'Service' : 'አገልግሎት') : ($locale === 'en' ? 'Consumable' : 'የሚዘጋጅ'));
            $priceEtb = number_format($prod->sell_price_cents / 100, 2);

            $rows[] = [
                [
                    'text' => "{$prod->displayName()} — {$stockQty} {$prod->unit} ({$priceEtb} ETB)",
                    'callback_data' => "prod:view:{$prod->id}",
                ],
            ];
        }

        $text = "🔍 <b>" . ($locale === 'en' ? 'Search Results for' : 'የፍለጋ ውጤቶች ለ') . " \"{$trimmed}\":</b>";
        $this->telegram->sendMessage($chatId, $text, [
            'reply_markup' => TelegramUi::inlineKeyboard($rows),
        ]);
    }

    /**
     * Initiate Add Product step-by-step flow.
     */
    public function startAddProduct(int|string $chatId, ?User $user, ?string $prefilledName = null, bool $variantsMode = false): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        if (!$this->permissionService->can($user, 'products.create')) {
            $this->telegram->sendMessage($chatId, __('permission_denied'));
            return;
        }

        if (!empty($prefilledName)) {
            $this->botState->start($chatId, 'add_product', 'sell_price', [
                'name' => trim($prefilledName),
                'language' => $locale,
                'variants_mode' => $variantsMode,
            ]);
            $this->telegram->sendMessage($chatId, __('add_product_sell_price'), [
                'reply_markup' => TelegramUi::cancelKeyboard($locale),
            ]);
            return;
        }

        $this->botState->start($chatId, 'add_product', 'name', [
            'language' => $locale,
            'variants_mode' => $variantsMode,
        ]);

        $this->telegram->sendMessage($chatId, __('add_product_name'), [
            'reply_markup' => TelegramUi::cancelKeyboard($locale),
        ]);
    }

    /**
     * Handle input during Add Product conversation flow.
     */
    public function handleAddProductStep(int|string $chatId, string $step, string $text, array $data, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        if ($step === 'name') {
            $name = trim($text);
            if (mb_strlen($name) < 2) {
                $this->telegram->sendMessage($chatId, __('add_product_name'), [
                    'reply_markup' => TelegramUi::cancelKeyboard($locale),
                ]);
                return;
            }

            $this->botState->next($chatId, 'sell_price', ['name' => $name]);
            $this->telegram->sendMessage($chatId, __('add_product_sell_price'), [
                'reply_markup' => TelegramUi::cancelKeyboard($locale),
            ]);
            return;
        }

        if ($step === 'sell_price') {
            $price = TelegramUi::parseNumber($text);
            if ($price === null || $price < 0) {
                $this->telegram->sendMessage($chatId, __('invalid_number'), [
                    'reply_markup' => TelegramUi::cancelKeyboard($locale),
                ]);
                return;
            }

            $priceCents = (int) round($price * 100);
            if (!empty($data['variants_mode'])) {
                $this->botState->next($chatId, 'unit', [
                    'sell_price_cents' => $priceCents,
                    'opening_stock_milli' => 0,
                ]);
                $this->promptUnitSelection($chatId, $locale);
                return;
            }

            $this->botState->next($chatId, 'opening_stock', ['sell_price_cents' => $priceCents]);

            $skipBtn = TelegramUi::inlineKeyboard([
                [
                    ['text' => __('btn_skip'), 'callback_data' => 'prod:add:skip_opening'],
                    ['text' => __('btn_add_variants'), 'callback_data' => 'prod:add:variants_enable'],
                ],
            ]);

            $this->telegram->sendMessage($chatId, __('add_product_opening_stock'), [
                'reply_markup' => $skipBtn,
            ]);
            return;
        }

        if ($step === 'opening_stock') {
            $qty = TelegramUi::parseNumber($text);
            if ($qty === null || $qty < 0) {
                $this->telegram->sendMessage($chatId, __('invalid_number'));
                return;
            }

            $qtyMilli = LedgerService::parseQty((string) $qty);
            $this->botState->next($chatId, 'unit', ['opening_stock_milli' => $qtyMilli]);
            $this->promptUnitSelection($chatId, $locale);
            return;
        }

        if ($step === 'cost_price' || $step === 'warn_price') {
            $cost = TelegramUi::parseNumber($text);
            if ($cost === null || $cost < 0) {
                $this->telegram->sendMessage($chatId, __('invalid_number'), [
                    'reply_markup' => TelegramUi::cancelKeyboard($locale),
                ]);
                return;
            }

            $costCents = (int) round($cost * 100);
            $sellPriceCents = (int) ($data['sell_price_cents'] ?? 0);

            if ($costCents > 0 && $sellPriceCents > 0 && $sellPriceCents < $costCents) {
                $data['pending_cost_cents'] = $costCents;
                $this->botState->set($chatId, 'add_product', 'warn_price', $data);

                $sellFmt = number_format($sellPriceCents / 100, 2);
                $costFmt = number_format($costCents / 100, 2);
                $lossFmt = number_format(($costCents - $sellPriceCents) / 100, 2);

                $msg = __('warn_selling_less_than_cost', [
                    'sell' => $sellFmt,
                    'cost' => $costFmt,
                    'loss' => $lossFmt,
                ]);

                $keyboard = TelegramUi::inlineKeyboard([
                    [
                        ['text' => __('btn_confirm_loss'), 'callback_data' => 'prod:add:confirm_loss'],
                        ['text' => __('btn_reenter_cost'), 'callback_data' => 'prod:add:retry_cost'],
                    ],
                    [
                        ['text' => __('btn_cancel'), 'callback_data' => 'prod:add:cancel'],
                    ],
                ]);

                $this->telegram->sendMessage($chatId, $msg, [
                    'reply_markup' => $keyboard,
                ]);
                return;
            }

            if (!empty($data['variants_mode'])) {
                $this->promptVariantsInput($chatId, $costCents, $data, $user);
                return;
            }

            $this->finalizeProductCreation($chatId, $costCents, $data, $user);
            return;
        }

        if ($step === 'variants') {
            $parsed = $this->parseVariantEntries($text);
            if (empty($parsed)) {
                $this->promptVariantsInput($chatId, (int) ($data['cost_price_cents'] ?? 0), $data, $user);
                return;
            }

            $variants = array_merge($data['variants'] ?? [], $parsed);
            $data['variants'] = $variants;
            $this->botState->set($chatId, 'add_product', 'variants_preview', $data);
            $this->sendVariantsPreview($chatId, $data, $locale);
        }
    }

    /**
     * Show Unit selection inline buttons.
     */
    public function promptUnitSelection(int|string $chatId, string $locale): void
    {
        $keyboard = TelegramUi::inlineKeyboard([
            [
                ['text' => 'pcs (ፍሬ)', 'callback_data' => 'prod:add:unit:pcs'],
                ['text' => 'kg (ኪሎ)', 'callback_data' => 'prod:add:unit:kg'],
                ['text' => 'liter (ሊትር)', 'callback_data' => 'prod:add:unit:liter'],
            ],
            [
                ['text' => 'pack (ፓኬት)', 'callback_data' => 'prod:add:unit:pack'],
                ['text' => 'box (ካርቶን)', 'callback_data' => 'prod:add:unit:box'],
                ['text' => 'bag (ጆንያ)', 'callback_data' => 'prod:add:unit:bag'],
            ],
        ]);

        $this->telegram->sendMessage($chatId, __('add_product_unit'), [
            'reply_markup' => $keyboard,
        ]);
    }

    /**
     * Prompt for cost price (with optional VAT toggle buttons if shop has VAT enabled).
     */
    public function promptCostPrice(int|string $chatId, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        $shop = $user?->shop_id ? Shop::find($user->shop_id) : null;
        $vatEnabled = $shop ? (bool) ($shop->vat_enabled ?? true) : true;
        $state = $this->botState->get($chatId);
        $hasVat = (bool) ($state?->data['has_vat'] ?? false);

        $rows = [
            [['text' => __('btn_skip'), 'callback_data' => 'prod:add:skip_cost']],
        ];

        if ($vatEnabled && !$hasVat) {
            $rows[] = [
                [
                    'text' => $locale === 'en' ? '🧾 +15% VAT (Before VAT)' : '🧾 +15% ቫት ጨምር (ከቫት በፊት)',
                    'callback_data' => 'prod:add:vat:before_vat',
                ],
                [
                    'text' => $locale === 'en' ? '🧾 Incl. 15% VAT (With VAT)' : '🧾 15% ቫት አውጣ (ከቫት ጋር)',
                    'callback_data' => 'prod:add:vat:with_vat',
                ],
            ];
        }

        $this->telegram->sendMessage($chatId, __('add_product_cost_price'), [
            'reply_markup' => TelegramUi::inlineKeyboard($rows),
        ]);
    }

    /**
     * Finalize product creation and log to changes table.
     */
    public function finalizeProductCreation(int|string $chatId, int $costCents, array $data, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        $shopId = (string) $user->shop_id;
        $nowMs = (int) (microtime(true) * 1000);
        $productId = (string) Str::uuid7();

        $product = Product::withoutGlobalScope(ShopScope::class)->create([
            'id' => $productId,
            'shop_id' => $shopId,
            'name' => $data['name'],
            'unit' => $data['unit'] ?? 'pcs',
            'sell_price_cents' => (int) ($data['sell_price_cents'] ?? 0),
            'cost_price_cents' => $costCents,
            'has_vat' => (bool) ($data['has_vat'] ?? false),
            'vat_mode' => $data['vat_mode'] ?? 'before_vat',
            'vat_cents' => (bool) ($data['has_vat'] ?? false) ? (int) ($data['vat_cents'] ?? 0) : 0,
            'is_active' => true,
            'updated_at_ms' => $nowMs,
        ]);

        // Stamp change for mobile sync
        Change::withoutGlobalScope(ShopScope::class)->create([
            'shop_id' => $shopId,
            'device_id' => null,
            'entity' => 'product',
            'entity_id' => $product->id,
        ]);

        \App\Services\ActivityLogger::log(
            $shopId,
            $user->id,
            'product.create',
            "Created product {$product->name} (Unit: {$product->unit}, Sell: " . number_format($product->sell_price_cents / 100, 2) . " ETB)"
        );

        // Record opening stock if > 0
        $openingStockMilli = (int) ($data['opening_stock_milli'] ?? 0);
        if ($openingStockMilli > 0) {
            $movement = new Movement([
                'id' => (string) Str::uuid7(),
                'shop_id' => $shopId,
                'product_id' => $product->id,
                'user_id' => $user->id,
                'device_id' => null,
                'type' => 'in',
                'qty_milli' => $openingStockMilli,
                'unit_price_cents' => $costCents,
                'note' => 'Opening Stock',
                'created_at_ms' => $nowMs,
            ]);
            $this->ledger->record($movement);
        }

        $this->botState->clear($chatId);

        $this->telegram->sendMessage(
            $chatId,
            __('add_product_success', ['name' => $product->name]),
            ['reply_markup' => TelegramUi::mainMenuKeyboard($locale)]
        );

        $this->handleList($chatId, $user, 1);
    }

    /**
     * Prompt user to enter variant names (and optional price/stock/sku overrides).
     */
    public function promptVariantsInput(int|string $chatId, int $costCents, array $data, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        $data['cost_price_cents'] = $costCents;
        $this->botState->set($chatId, 'add_product', 'variants', $data);

        $basePrice = number_format(((int) ($data['sell_price_cents'] ?? 0)) / 100, 2);
        $unit = $data['unit'] ?? 'pcs';

        if ($locale === 'en') {
            $msg = "🎨 <b>Add Variants for {$data['name']}</b>\n"
                . "Base Price: <b>{$basePrice} ETB / {$unit}</b>\n\n"
                . "Send variant names separated by commas (e.g. <code>S, M, L</code>)\n"
                . "Or one per line with optional price, stock, SKU:\n"
                . "<code>Large | 300 | 10 | SKU-L</code>";
        } else {
            $msg = "🎨 <b>ለ {$data['name']} ልዩነቶች (Variants) ያስገቡ</b>\n"
                . "መደበኛ ዋጋ: <b>{$basePrice} ብር / {$unit}</b>\n\n"
                . "የልዩነት ስሞችን በኮማ ለይተው ይላኩ (ለምሳሌ <code>S, M, L</code>)\n"
                . "ወይም በየመስመሩ ከአማራጭ ዋጋ፣ ስቶክ እና ባርኮድ ጋር:\n"
                . "<code>Large | 300 | 10 | SKU-L</code>";
        }

        $this->telegram->sendMessage($chatId, $msg, [
            'reply_markup' => TelegramUi::cancelKeyboard($locale),
        ]);
    }

    /**
     * Parse comma-separated or pipe-delimited variant entries.
     *
     * @return array<int, array{variant: string, sell_price_cents: ?int, opening_stock_milli: int, sku: ?string}>
     */
    public function parseVariantEntries(string $input): array
    {
        $trimmed = trim($input);
        if ($trimmed === '') {
            return [];
        }

        $entries = [];
        if (str_contains($trimmed, '|') || str_contains($trimmed, "\n")) {
            $lines = preg_split('/\r\n|\r|\n/', $trimmed) ?: [];
            foreach ($lines as $line) {
                $line = trim($line);
                if ($line === '') {
                    continue;
                }
                $parts = array_map('trim', explode('|', $line));
                $variantName = $parts[0] ?? '';
                if ($variantName === '') {
                    continue;
                }

                $sellOverride = null;
                if (isset($parts[1]) && $parts[1] !== '') {
                    $num = TelegramUi::parseNumber($parts[1]);
                    if ($num !== null && $num >= 0) {
                        $sellOverride = (int) round($num * 100);
                    }
                }

                $stockMilli = 0;
                if (isset($parts[2]) && $parts[2] !== '') {
                    $qty = TelegramUi::parseNumber($parts[2]);
                    if ($qty !== null && $qty >= 0) {
                        $stockMilli = LedgerService::parseQty((string) $qty);
                    }
                }

                $sku = (isset($parts[3]) && $parts[3] !== '') ? $parts[3] : null;

                $entries[] = [
                    'variant' => $variantName,
                    'sell_price_cents' => $sellOverride,
                    'opening_stock_milli' => $stockMilli,
                    'sku' => $sku,
                ];
            }
            return $entries;
        }

        // Comma-separated (including Amharic comma '፣')
        $normalized = str_replace('፣', ',', $trimmed);
        $parts = array_map('trim', explode(',', $normalized));
        foreach ($parts as $part) {
            if ($part === '') {
                continue;
            }
            $entries[] = [
                'variant' => $part,
                'sell_price_cents' => null,
                'opening_stock_milli' => 0,
                'sku' => null,
            ];
        }

        return $entries;
    }

    /**
     * Show preview of pending variants and confirm/add-more buttons.
     */
    public function sendVariantsPreview(int|string $chatId, array $data, string $locale): void
    {
        $variants = $data['variants'] ?? [];
        $baseSellCents = (int) ($data['sell_price_cents'] ?? 0);
        $unit = $data['unit'] ?? 'pcs';
        $count = count($variants);

        $lines = [];
        foreach ($variants as $v) {
            $vName = htmlspecialchars((string) $v['variant'], ENT_QUOTES);
            $priceCents = $v['sell_price_cents'] ?? $baseSellCents;
            $priceStr = number_format($priceCents / 100, 2) . ' ETB';
            $stockStr = $v['opening_stock_milli'] > 0
                ? ' • ' . LedgerService::formatQty((int) $v['opening_stock_milli']) . " {$unit}"
                : '';
            $skuStr = !empty($v['sku']) ? ' • SKU: ' . htmlspecialchars((string) $v['sku'], ENT_QUOTES) : '';
            $lines[] = "• <b>{$vName}</b> — {$priceStr}{$stockStr}{$skuStr}";
        }

        $header = $locale === 'en'
            ? "🎨 <b>{$data['name']} — {$count} Variant(s) Ready:</b>\n\n"
            : "🎨 <b>{$data['name']} — {$count} ልዩነት(ቶች) ዝግጁ ናቸው:</b>\n\n";

        $keyboard = TelegramUi::inlineKeyboard([
            [
                ['text' => $locale === 'en' ? '➕ Add More' : '➕ ሌላ ጨምር', 'callback_data' => 'prod:add:variants_more'],
                ['text' => $locale === 'en' ? "✅ Create {$count}" : "✅ {$count} መዝግብ", 'callback_data' => 'prod:add:variants_confirm'],
            ],
            [
                ['text' => __('btn_cancel'), 'callback_data' => 'prod:add:cancel'],
            ],
        ]);

        $this->telegram->sendMessage($chatId, $header . implode("\n", $lines), [
            'reply_markup' => $keyboard,
        ]);
    }

    /**
     * Persist all pending variants sharing a variant_group_id and record opening stock.
     */
    public function finalizeVariantsCreation(int|string $chatId, array $data, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        $shopId = (string) $user->shop_id;
        $nowMs = (int) (microtime(true) * 1000);
        $groupId = (string) Str::uuid7();
        $baseSellCents = (int) ($data['sell_price_cents'] ?? 0);
        $costCents = (int) ($data['cost_price_cents'] ?? 0);
        $unit = $data['unit'] ?? 'pcs';
        $variants = $data['variants'] ?? [];

        if (empty($variants)) {
            $this->botState->clear($chatId);
            $this->telegram->sendMessage($chatId, __('action_cancelled'), [
                'reply_markup' => TelegramUi::mainMenuKeyboard($locale),
            ]);
            return;
        }

        $hasVat = (bool) ($data['has_vat'] ?? false);
        $vatMode = $data['vat_mode'] ?? 'before_vat';
        $baseVatCents = $hasVat ? (int) ($data['vat_cents'] ?? 0) : 0;

        $createdCount = 0;
        foreach ($variants as $idx => $v) {
            $productId = (string) Str::uuid7();
            $sellCents = $baseSellCents;
            $vatCents = $baseVatCents;
            if ($v['sell_price_cents'] !== null) {
                $entered = (int) $v['sell_price_cents'];
                if ($hasVat) {
                    if ($vatMode === 'before_vat') {
                        $vatCents = Product::calculateVatFromBeforePrice($entered);
                        $sellCents = $entered + $vatCents;
                    } else {
                        $sellCents = $entered;
                        $vatCents = Product::calculateVatFromInclusivePrice($entered);
                    }
                } else {
                    $sellCents = $entered;
                    $vatCents = 0;
                }
            }
            $product = Product::withoutGlobalScope(ShopScope::class)->create([
                'id' => $productId,
                'shop_id' => $shopId,
                'name' => $data['name'],
                'variant' => $v['variant'],
                'variant_group_id' => $groupId,
                'sku' => $v['sku'] ?? null,
                'unit' => $unit,
                'sell_price_cents' => $sellCents,
                'cost_price_cents' => $costCents,
                'has_vat' => $hasVat,
                'vat_mode' => $vatMode,
                'vat_cents' => $vatCents,
                'is_active' => true,
                'updated_at_ms' => $nowMs + $idx,
            ]);

            Change::withoutGlobalScope(ShopScope::class)->create([
                'shop_id' => $shopId,
                'device_id' => null,
                'entity' => 'product',
                'entity_id' => $product->id,
            ]);

            $openingMilli = (int) ($v['opening_stock_milli'] ?? 0);
            if ($openingMilli > 0) {
                $movement = new Movement([
                    'id' => (string) Str::uuid7(),
                    'shop_id' => $shopId,
                    'product_id' => $product->id,
                    'user_id' => $user->id,
                    'device_id' => null,
                    'type' => 'in',
                    'qty_milli' => $openingMilli,
                    'unit_price_cents' => $costCents,
                    'note' => 'Opening Stock',
                    'created_at_ms' => $nowMs + $idx,
                ]);
                $this->ledger->record($movement);
            }

            $createdCount++;
        }

        \App\Services\ActivityLogger::log(
            $shopId,
            $user->id,
            'product.create',
            "Created {$createdCount} variants of {$data['name']} (Unit: {$unit})"
        );

        $this->botState->clear($chatId);

        $successMsg = $locale === 'en'
            ? "✅ Created <b>{$createdCount}</b> variants of <b>{$data['name']}</b>!"
            : "✅ <b>{$createdCount}</b> የ<b>{$data['name']}</b> ልዩነቶች በተሳካ ሁኔታ ተመዝግበዋል!";

        $this->telegram->sendMessage($chatId, $successMsg, [
            'reply_markup' => TelegramUi::mainMenuKeyboard($locale),
        ]);

        $this->handleList($chatId, $user, 1);
    }

    /**
     * Offer Quick-Add prompt when user types e.g. "Sugar 120 50".
     */
    public function offerQuickAdd(int|string $chatId, string $name, float $sellPrice, float $stock, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        $stateKey = substr(md5("{$name}_{$sellPrice}_{$stock}"), 0, 8);
        $this->botState->start($chatId, 'quick_add', 'confirm', [
            'key' => $stateKey,
            'name' => $name,
            'sell_price' => $sellPrice,
            'stock' => $stock,
        ]);

        $text = __('quick_add_offer', [
            'name' => htmlspecialchars($name, ENT_QUOTES),
            'sell_price' => number_format($sellPrice, 2),
            'stock' => $stock,
        ]);

        $buttons = TelegramUi::inlineKeyboard([
            [
                ['text' => __('btn_quick_create', ['name' => $name]), 'callback_data' => "qadd:create:{$stateKey}"],
                ['text' => __('btn_just_search'), 'callback_data' => "qadd:search:{$stateKey}"],
            ],
        ]);

        $this->telegram->sendMessage($chatId, $text, [
            'reply_markup' => $buttons,
        ]);
    }

    /**
     * Confirm Quick-Add creation in one tap.
     */
    public function executeQuickAdd(string $callbackId, int|string $chatId, int $messageId, ?User $user): void
    {
        $state = $this->botState->get($chatId);
        if ($state === null || $state->flow !== 'quick_add') {
            $this->telegram->answerCallbackQuery($callbackId, 'Expired', showAlert: true);
            return;
        }

        if (!$this->permissionService->can($user, 'products.create')) {
            $this->telegram->answerCallbackQuery($callbackId, __('permission_denied'), showAlert: true);
            return;
        }

        $this->telegram->answerCallbackQuery($callbackId);

        $data = $state->data;
        $name = (string) $data['name'];
        $sellPriceCents = (int) round(((float) $data['sell_price']) * 100);
        $openingMilli = LedgerService::parseQty((string) $data['stock']);

        $productData = [
            'name' => $name,
            'sell_price_cents' => $sellPriceCents,
            'opening_stock_milli' => $openingMilli,
            'unit' => 'pcs',
        ];

        $this->finalizeProductCreation($chatId, 0, $productData, $user);
    }

    /**
     * Initiate Delete Product confirmation prompt.
     */
    public function handleDelete(string $callbackId, int|string $chatId, int $messageId, string $productId, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        if (!$this->permissionService->can($user, 'products.delete')) {
            $this->telegram->answerCallbackQuery($callbackId, __('permission_denied'), showAlert: true);
            return;
        }

        $product = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $user->shop_id)
            ->where('id', $productId)
            ->first();

        if ($product === null) {
            $this->telegram->answerCallbackQuery($callbackId, 'Product not found');
            return;
        }

        $this->telegram->answerCallbackQuery($callbackId);

        $prompt = __('delete_confirm', ['product' => $product->name]);
        $buttons = TelegramUi::inlineKeyboard([
            [
                ['text' => __('btn_confirm_delete'), 'callback_data' => "prod:confirm_del:{$product->id}"],
                ['text' => __('btn_skip'), 'callback_data' => "prod:view:{$product->id}"],
            ],
        ]);

        $this->telegram->editMessageText($chatId, $messageId, $prompt, [
            'reply_markup' => TelegramUi::inlineKeyboard($buttons),
        ]);
    }

    /**
     * Soft-delete product.
     */
    public function confirmDelete(string $callbackId, int|string $chatId, int $messageId, string $productId, ?User $user): void
    {
        if (!$this->permissionService->can($user, 'products.delete')) {
            $this->telegram->answerCallbackQuery($callbackId, __('permission_denied'), showAlert: true);
            return;
        }

        $product = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $user->shop_id)
            ->where('id', $productId)
            ->first();

        if ($product === null) {
            $this->telegram->answerCallbackQuery($callbackId, 'Product not found');
            return;
        }

        $nowMs = (int) (microtime(true) * 1000);
        $product->deleted_at_ms = $nowMs;
        $product->is_active = false;
        $product->updated_at_ms = $nowMs;
        $product->save();

        Change::withoutGlobalScope(ShopScope::class)->create([
            'shop_id' => $user->shop_id,
            'device_id' => null,
            'entity' => 'product',
            'entity_id' => $product->id,
        ]);

        \App\Services\ActivityLogger::log(
            (string) $user->shop_id,
            $user->id,
            'product.delete',
            "Soft-deleted product {$product->name}"
        );

        $this->telegram->answerCallbackQuery($callbackId, __('delete_success', ['product' => $product->name]));
        $this->telegram->editMessageText($chatId, $messageId, __('delete_success', ['product' => $product->name]));
    }

    /**
     * Start Edit Price flow.
     */
    public function startEditPrice(string $callbackId, int|string $chatId, int $messageId, string $productId, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        if (!$this->permissionService->can($user, 'price.edit')) {
            $this->telegram->answerCallbackQuery($callbackId, __('permission_denied'), showAlert: true);
            return;
        }

        $product = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $user->shop_id)
            ->where('id', $productId)
            ->first();

        if ($product === null) {
            $this->telegram->answerCallbackQuery($callbackId, 'Product not found');
            return;
        }

        $this->telegram->answerCallbackQuery($callbackId);

        $this->botState->start($chatId, 'edit_price', 'await_price', [
            'product_id' => $product->id,
            'product_name' => $product->name,
            'old_price_cents' => $product->sell_price_cents,
        ]);

        $currentPrice = number_format($product->sell_price_cents / 100, 2);
        $prompt = $locale === 'en'
            ? "✏️ Enter new selling price in ETB for <b>{$product->name}</b> (Current: {$currentPrice} ETB):"
            : "✏️ ለ <b>{$product->name}</b> አዲሱን መሸጫ ዋጋ በብር ያስገቡ (የአሁኑ: {$currentPrice} ብር):";

        $this->telegram->sendMessage($chatId, $prompt, [
            'reply_markup' => TelegramUi::cancelKeyboard($locale),
        ]);
    }

    /**
     * Finalize price update from user input.
     */
    public function handleNewPriceInput(int|string $chatId, float $newPrice, array $data, ?User $user): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        if (!$this->permissionService->can($user, 'price.edit')) {
            $this->botState->clear($chatId);
            $this->telegram->sendMessage($chatId, __('permission_denied'));
            return;
        }

        $productId = (string) $data['product_id'];
        $product = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $user->shop_id)
            ->where('id', $productId)
            ->first();

        if ($product === null) {
            $this->botState->clear($chatId);
            $this->telegram->sendMessage($chatId, 'Product not found.');
            return;
        }

        $oldPriceCents = (int) $data['old_price_cents'];
        $newPriceCents = (int) round($newPrice * 100);

        $nowMs = (int) (microtime(true) * 1000);
        $product->sell_price_cents = $newPriceCents;
        $product->updated_at_ms = $nowMs;
        $product->save();

        Change::withoutGlobalScope(ShopScope::class)->create([
            'shop_id' => $user->shop_id,
            'device_id' => null,
            'entity' => 'product',
            'entity_id' => $product->id,
        ]);

        $oldFormatted = number_format($oldPriceCents / 100, 2);
        $newFormatted = number_format($newPriceCents / 100, 2);

        ActivityLogger::log(
            (string) $user->shop_id,
            $user->id,
            'price.change',
            "Changed {$product->name} sell price from {$oldFormatted} to {$newFormatted} ETB"
        );

        $this->botState->clear($chatId);

        $msg = $locale === 'en'
            ? "✅ Price updated for <b>{$product->name}</b>: <b>{$newFormatted} ETB</b>"
            : "✅ ለ <b>{$product->name}</b> አዲስ ዋጋ ተመዝግቧል: <b>{$newFormatted} ብር</b>";

        if ($product->cost_price_cents > 0 && $newPriceCents < $product->cost_price_cents) {
            $costFormatted = number_format($product->cost_price_cents / 100, 2);
            $msg .= $locale === 'en'
                ? "\n\n⚠️ <i>Warning: Selling price ({$newFormatted} ETB) is lower than cost price ({$costFormatted} ETB).</i>"
                : "\n\n⚠️ <i>ማስጠንቀቂያ፡ አዲሱ የመሸጫ ዋጋ ({$newFormatted} ብር) ከመግዣ ዋጋው ({$costFormatted} ብር) ያነሰ ነው።</i>";
        }

        $this->telegram->sendMessage($chatId, $msg, [
            'reply_markup' => TelegramUi::mainMenuKeyboard($locale),
        ]);
    }

    /**
     * Display paginated list of low stock or out-of-stock products.
     */
    public function handleLowStock(int|string $chatId, ?User $user, int $page = 1, ?int $messageId = null): void
    {
        $locale = $user?->language ?? 'am';
        app()->setLocale($locale);

        if ($user === null || empty($user->shop_id)) {
            $this->telegram->sendMessage($chatId, __('unknown_command'));
            return;
        }

        $shopId = (string) $user->shop_id;
        $shop = Shop::find($shopId);
        $defaultThreshold = $shop?->low_stock_default_milli ?? 5000;

        $products = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $shopId)
            ->whereNull('deleted_at_ms')
            ->where(function ($q): void {
                $q->whereNull('kind')->orWhere('kind', 'stockable');
            })
            ->orderBy('name', 'asc')
            ->get();

        $lowItems = [];
        foreach ($products as $prod) {
            $stockMilli = $this->ledger->stockOf($prod, null, $shopId) ?? 0;
            $threshold = $prod->low_stock_at_milli ?? $defaultThreshold;
            if ($stockMilli <= $threshold) {
                $lowItems[] = [
                    'product' => $prod,
                    'stockMilli' => $stockMilli,
                    'threshold' => $threshold,
                ];
            }
        }

        if (empty($lowItems)) {
            $emptyText = $locale === 'en'
                ? "✅ <b>No low level stocks!</b>\n\nAll items in your shop have sufficient inventory above their minimum thresholds."
                : "✅ <b>ዝቅተኛ ክምችት የለም!</b>\n\nበሱቅዎ ውስጥ ያሉ ሁሉም ዕቃዎች ከዝቅተኛው ገደብ በላይ በቂ ክምችት አላቸው።";

            $buttons = [
                [['text' => $locale === 'en' ? '📦 All Products' : '📦 ሁሉም ዕቃዎች', 'callback_data' => 'prod:page:1']],
            ];

            if ($messageId !== null) {
                $this->telegram->editMessageText($chatId, $messageId, $emptyText, [
                    'reply_markup' => TelegramUi::inlineKeyboard($buttons),
                ]);
            } else {
                $this->telegram->sendMessage($chatId, $emptyText, [
                    'reply_markup' => TelegramUi::inlineKeyboard($buttons),
                ]);
            }
            return;
        }

        $totalLow = count($lowItems);
        $totalPages = (int) ceil($totalLow / self::PER_PAGE);
        $page = max(1, min($page, $totalPages));
        $offset = ($page - 1) * self::PER_PAGE;
        $pageItems = array_slice($lowItems, $offset, self::PER_PAGE);

        $rows = [];
        foreach ($pageItems as $item) {
            /** @var Product $p */
            $p = $item['product'];
            $stockQty = LedgerService::formatQty($item['stockMilli']);
            $limitQty = LedgerService::formatQty($item['threshold']);
            $outMark = $item['stockMilli'] <= 0 ? '🚨 ' : '⚠️ ';
            $priceEtb = number_format($p->sell_price_cents / 100, 2);

            $rows[] = [
                [
                    'text' => "{$outMark}{$p->name} — {$stockQty} / {$limitQty} {$p->unit} ({$priceEtb} ETB)",
                    'callback_data' => "prod:view:{$p->id}",
                ],
            ];
        }

        // Pagination row
        if ($totalPages > 1) {
            $pagRow = [];
            if ($page > 1) {
                $prev = $page - 1;
                $pagRow[] = ['text' => '◀️ ' . ($locale === 'en' ? 'Prev' : 'ወደኋላ'), 'callback_data' => "prod:lowstock:{$prev}"];
            }
            $pagRow[] = ['text' => "{$page} / {$totalPages}", 'callback_data' => 'noop:none:0'];
            if ($page < $totalPages) {
                $next = $page + 1;
                $pagRow[] = ['text' => ($locale === 'en' ? 'Next' : 'ወደፊት') . ' ▶️', 'callback_data' => "prod:lowstock:{$next}"];
            }
            $rows[] = $pagRow;
        }

        $rows[] = [
            ['text' => $locale === 'en' ? '📦 All Products' : '📦 ሁሉም ዕቃዎች', 'callback_data' => 'prod:page:1'],
        ];

        $headerText = $locale === 'en'
            ? "⚠️ <b>Low Stock Products ({$totalLow})</b>\nThe following items have reached or fallen below their minimum threshold:"
            : "⚠️ <b>ዝቅተኛ ክምችት ላይ ያሉ ዕቃዎች ({$totalLow})</b>\nየሚከተሉት ዕቃዎች አነስተኛ የክምችት ገደብ ላይ ደርሰዋል ወይም አልቀዋል፦";

        if ($messageId !== null) {
            $this->telegram->editMessageText($chatId, $messageId, $headerText, [
                'reply_markup' => TelegramUi::inlineKeyboard($rows),
            ]);
        } else {
            $this->telegram->sendMessage($chatId, $headerText, [
                'reply_markup' => TelegramUi::inlineKeyboard($rows),
            ]);
        }
    }
}
