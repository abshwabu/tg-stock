<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Context\CurrentShopContext;
use App\Models\Device;
use App\Models\Product;
use App\Models\Shop;
use App\Models\User;
use App\Scopes\ShopScope;
use App\Services\LedgerService;
use App\Services\Telegram\BotStateService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Config;
use Illuminate\Support\Facades\Http;
use Illuminate\Support\Str;
use Tests\TestCase;

class ProductVariantTest extends TestCase
{
    use RefreshDatabase;

    protected string $secretToken = 'secret-test-token-xyz123';
    protected Shop $shop;
    protected User $owner;
    protected Device $device;
    protected string $plainToken;
    protected LedgerService $ledger;
    protected BotStateService $botState;

    protected function setUp(): void
    {
        parent::setUp();

        Config::set('services.telegram.bot_token', '123456:ABC-DEF1234ghIkl-zyx57W2v1u123ew11');
        Config::set('services.telegram.webhook_secret', $this->secretToken);

        Http::fake([
            'https://api.telegram.org/bot*/sendMessage' => Http::response(['ok' => true, 'result' => ['message_id' => 101]], 200),
            'https://api.telegram.org/bot*/editMessageText' => Http::response(['ok' => true, 'result' => ['message_id' => 101]], 200),
            'https://api.telegram.org/bot*/answerCallbackQuery' => Http::response(['ok' => true, 'result' => true], 200),
        ]);

        $this->ledger = app(LedgerService::class);
        $this->botState = app(BotStateService::class);

        $this->shop = Shop::create([
            'id' => (string) Str::uuid7(),
            'name' => 'Variant Shop',
            'currency' => 'ETB',
            'language' => 'en',
            'low_stock_default_milli' => 5000,
            'allow_negative_stock' => false,
        ]);

        CurrentShopContext::runWith($this->shop, function (): void {
            $this->owner = User::withoutGlobalScope(ShopScope::class)->create([
                'id' => (string) Str::uuid7(),
                'telegram_id' => 222001,
                'name' => 'Owner',
                'language' => 'en',
                'shop_id' => $this->shop->id,
                'role' => 'owner',
                'is_active' => true,
            ]);
        });

        $this->plainToken = 'test-device-token-' . Str::random(24);
        $this->device = Device::create([
            'id' => (string) Str::uuid7(),
            'shop_id' => $this->shop->id,
            'user_id' => $this->owner->id,
            'name' => 'Test Phone',
            'token_hash' => hash('sha256', $this->plainToken),
            'is_active' => true,
        ]);
    }

    public function test_bot_creates_multiple_variants_comma_separated_and_pipe_overrides(): void
    {
        $chatId = 222001;

        // 1. Start variants creation via prod:add:variants_start
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 801,
                'callback_query' => [
                    'id' => 'cq_var_start',
                    'message' => ['chat' => ['id' => $chatId], 'message_id' => 10],
                    'data' => 'prod:add:variants_start',
                ],
            ])->assertStatus(200);

        // 2. Base product name
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 802,
                'message' => ['chat' => ['id' => $chatId], 'text' => 'Cotton T-Shirt'],
            ])->assertStatus(200);

        // 3. Base sell price (skips opening_stock directly to unit in variants_mode)
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 803,
                'message' => ['chat' => ['id' => $chatId], 'text' => '500'],
            ])->assertStatus(200);

        $state = $this->botState->get($chatId);
        $this->assertSame('unit', $state->step);

        // 4. Unit selection
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 804,
                'callback_query' => [
                    'id' => 'cq_var_unit',
                    'message' => ['chat' => ['id' => $chatId], 'message_id' => 11],
                    'data' => 'prod:add:unit:pcs',
                ],
            ])->assertStatus(200);

        // 5. Cost price
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 805,
                'message' => ['chat' => ['id' => $chatId], 'text' => '300'],
            ])->assertStatus(200);

        $state = $this->botState->get($chatId);
        $this->assertSame('variants', $state->step);

        // 6. Enter comma-separated variants (inherit base price 500 ETB, 0 stock)
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 806,
                'message' => ['chat' => ['id' => $chatId], 'text' => 'S, M'],
            ])->assertStatus(200);

        $state = $this->botState->get($chatId);
        $this->assertSame('variants_preview', $state->step);
        $this->assertCount(2, $state->data['variants']);

        // 7. Tap Add More and add a variant with custom price, stock, and SKU
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 807,
                'callback_query' => [
                    'id' => 'cq_var_more',
                    'message' => ['chat' => ['id' => $chatId], 'message_id' => 12],
                    'data' => 'prod:add:variants_more',
                ],
            ])->assertStatus(200);

        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 808,
                'message' => ['chat' => ['id' => $chatId], 'text' => 'XL | 650 | 12 | TSHIRT-XL'],
            ])->assertStatus(200);

        $state = $this->botState->get($chatId);
        $this->assertCount(3, $state->data['variants']);

        // 8. Confirm creation
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 809,
                'callback_query' => [
                    'id' => 'cq_var_confirm',
                    'message' => ['chat' => ['id' => $chatId], 'message_id' => 13],
                    'data' => 'prod:add:variants_confirm',
                ],
            ])->assertStatus(200);

        $this->assertNull($this->botState->get($chatId));

        $created = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $this->shop->id)
            ->where('name', 'Cotton T-Shirt')
            ->orderBy('variant')
            ->get();

        $this->assertCount(3, $created);
        $groupIds = $created->pluck('variant_group_id')->unique()->values()->all();
        $this->assertCount(1, $groupIds);
        $this->assertNotNull($groupIds[0]);

        $xl = $created->firstWhere('variant', 'XL');
        $this->assertNotNull($xl);
        $this->assertSame('Cotton T-Shirt (XL)', $xl->displayName());
        $this->assertSame(65000, $xl->sell_price_cents);
        $this->assertSame(30000, $xl->cost_price_cents);
        $this->assertSame('TSHIRT-XL', $xl->sku);
        $this->assertSame(12000, $this->ledger->stockOf($xl));

        $s = $created->firstWhere('variant', 'S');
        $this->assertNotNull($s);
        $this->assertSame(50000, $s->sell_price_cents);
        $this->assertSame(0, $this->ledger->stockOf($s));
    }

    public function test_sync_push_and_pull_preserves_variant_fields(): void
    {
        $prodId = (string) Str::uuid7();
        $groupId = (string) Str::uuid7();
        $nowMs = (int) (microtime(true) * 1000);

        $this->withToken($this->plainToken)
            ->postJson('/api/v1/sync', [
                'cursor' => 0,
                'changes' => [
                    [
                        'id' => $prodId,
                        'entity' => 'product',
                        'op' => 'upsert',
                        'client_ts' => $nowMs,
                        'data' => [
                            'id' => $prodId,
                            'name' => 'Cooking Oil',
                            'variant' => '5L Jerrycan',
                            'variant_group_id' => $groupId,
                            'unit' => 'pcs',
                            'sell_price_cents' => 85000,
                            'cost_price_cents' => 70000,
                            'is_active' => true,
                            'updated_at' => $nowMs,
                        ],
                    ],
                ],
            ])
            ->assertStatus(200)
            ->assertJsonPath('accepted.0', $prodId);

        $prod = Product::withoutGlobalScope(ShopScope::class)->find($prodId);
        $this->assertNotNull($prod);
        $this->assertSame('5L Jerrycan', $prod->variant);
        $this->assertSame($groupId, $prod->variant_group_id);

        // Pull from a second device and verify variant fields are present
        $token2 = 'test-device-token-2-' . Str::random(24);
        Device::create([
            'id' => (string) Str::uuid7(),
            'shop_id' => $this->shop->id,
            'user_id' => $this->owner->id,
            'name' => 'Second Phone',
            'token_hash' => hash('sha256', $token2),
            'is_active' => true,
        ]);

        $pullRes = $this->withToken($token2)
            ->postJson('/api/v1/sync', [
                'cursor' => 0,
                'changes' => [],
            ])
            ->assertStatus(200);

        $pulled = collect($pullRes->json('changes'))->firstWhere('id', $prodId);
        $this->assertNotNull($pulled);
        $this->assertSame('5L Jerrycan', $pulled['data']['variant']);
        $this->assertSame($groupId, $pulled['data']['variant_group_id']);
    }
}
