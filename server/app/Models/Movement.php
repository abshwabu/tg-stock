<?php

declare(strict_types=1);

namespace App\Models;

use App\Models\Concerns\BelongsToShop;
use Illuminate\Database\Eloquent\Factories\HasFactory;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;
use Illuminate\Support\Str;

class Movement extends Model
{
    use HasFactory, BelongsToShop;

    protected $table = 'movements';
    public $incrementing = false;
    protected $keyType = 'string';

    protected $fillable = [
        'id',
        'shop_id',
        'product_id',
        'sale_id',
        'location_id',
        'transfer_id',
        'user_id',
        'device_id',
        'type',
        'tracks_stock',
        'source_movement_id',
        'qty_milli',
        'unit_price_cents',
        'vat_cents',
        'note',
        'created_at_ms',
        'server_seq',
    ];

    protected $casts = [
        'tracks_stock' => 'boolean',
        'source_movement_id' => 'string',
        'qty_milli' => 'integer',
        'unit_price_cents' => 'integer',
        'vat_cents' => 'integer',
        'created_at_ms' => 'integer',
        'server_seq' => 'integer',
    ];

    protected static function booted(): void
    {
        static::creating(function (Movement $movement): void {
            if (empty($movement->id)) {
                $movement->id = (string) Str::uuid7();
            }
            if (empty($movement->created_at_ms)) {
                $movement->created_at_ms = (int) (microtime(true) * 1000);
            }
        });
    }

    public function product(): BelongsTo
    {
        return $this->belongsTo(Product::class, 'product_id');
    }

    public function location(): BelongsTo
    {
        return $this->belongsTo(Location::class, 'location_id');
    }

    public function user(): BelongsTo
    {
        return $this->belongsTo(User::class, 'user_id');
    }

    public function device(): BelongsTo
    {
        return $this->belongsTo(Device::class, 'device_id');
    }

    public function sale(): BelongsTo
    {
        return $this->belongsTo(Sale::class, 'sale_id');
    }

    public function sourceMovement(): BelongsTo
    {
        return $this->belongsTo(Movement::class, 'source_movement_id');
    }

    /**
     * Scope to only include active sales movements (excluding voided sales and compensated lines).
     */
    public function scopeActiveSales($query)
    {
        $typeCol = $this->qualifyColumn('type');
        $saleIdCol = $this->qualifyColumn('sale_id');
        $idCol = $this->qualifyColumn('id');

        return $query->where($typeCol, 'sale')
            ->where(function ($q) use ($saleIdCol) {
                $q->whereNull($saleIdCol)
                    ->orWhereNotIn($saleIdCol, function ($sub) {
                        $sub->select('id')
                            ->from('sales')
                            ->whereNotNull('voided_at_ms');
                    });
            })
            ->whereNotIn($idCol, function ($sub) {
                $sub->select('source_movement_id')
                    ->from('movements')
                    ->whereNotNull('source_movement_id')
                    ->where('type', 'adjust');
            });
    }
}
