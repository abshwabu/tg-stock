<?php

declare(strict_types=1);

namespace App\Models;

use App\Models\Concerns\BelongsToShop;
use Illuminate\Database\Eloquent\Factories\HasFactory;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\HasMany;
use Illuminate\Support\Str;

class Product extends Model
{
    use HasFactory, BelongsToShop;

    protected $table = 'products';
    public $incrementing = false;
    protected $keyType = 'string';

    protected $fillable = [
        'id',
        'shop_id',
        'name',
        'variant',
        'variant_group_id',
        'sku',
        'unit',
        'kind',
        'cost_price_cents',
        'sell_price_cents',
        'ask_price',
        'has_vat',
        'vat_mode',
        'vat_cents',
        'materials',
        'low_stock_at_milli',
        'is_active',
        'kind_changed_at_ms',
        'updated_at_ms',
        'deleted_at_ms',
        'low_stock_alerted_at_ms',
    ];

    protected $casts = [
        'kind' => 'string',
        'cost_price_cents' => 'integer',
        'sell_price_cents' => 'integer',
        'ask_price' => 'boolean',
        'has_vat' => 'boolean',
        'vat_mode' => 'string',
        'vat_cents' => 'integer',
        'materials' => 'array',
        'low_stock_at_milli' => 'integer',
        'is_active' => 'boolean',
        'kind_changed_at_ms' => 'integer',
        'updated_at_ms' => 'integer',
        'deleted_at_ms' => 'integer',
        'low_stock_alerted_at_ms' => 'integer',
    ];

    public function isStockable(): bool
    {
        return ($this->kind ?? 'stockable') === 'stockable';
    }

    public function isService(): bool
    {
        return ($this->kind ?? 'stockable') === 'service';
    }

    public function isConsumable(): bool
    {
        return ($this->kind ?? 'stockable') === 'consumable';
    }

    /**
     * Return product name with variant suffix when present (e.g. "T-Shirt (Large)").
     */
    public function displayName(): string
    {
        $variant = trim((string) ($this->variant ?? ''));
        return $variant !== '' ? "{$this->name} ({$variant})" : (string) $this->name;
    }

    /**
     * Calculate 15% VAT cents when price is entered before VAT.
     */
    public static function calculateVatFromBeforePrice(int $beforeVatCents): int
    {
        if ($beforeVatCents <= 0) {
            return 0;
        }
        return (int) round(($beforeVatCents * 15) / 100, 0, PHP_ROUND_HALF_UP);
    }

    /**
     * Extract 15% VAT cents when price is entered inclusive of VAT.
     */
    public static function calculateVatFromInclusivePrice(int $withVatCents): int
    {
        if ($withVatCents <= 0) {
            return 0;
        }
        return (int) round(($withVatCents * 15) / 115, 0, PHP_ROUND_HALF_UP);
    }

    protected static function booted(): void
    {
        static::creating(function (Product $product): void {
            if (empty($product->id)) {
                $product->id = (string) Str::uuid7();
            }
            if (empty($product->updated_at_ms)) {
                $product->updated_at_ms = (int) (microtime(true) * 1000);
            }
        });
    }

    public function movements(): HasMany
    {
        return $this->hasMany(Movement::class, 'product_id');
    }
}
