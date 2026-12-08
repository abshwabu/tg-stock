<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Context\CurrentShopContext;
use App\Models\Device;
use App\Models\Movement;
use App\Models\Product;
use App\Models\Shop;
use App\Models\User;
use App\Scopes\ShopScope;
use App\Services\SalesService;
use App\Services\Telegram\BotStateService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Config;
use Illuminate\Support\Facades\Http;
use Illuminate\Support\Str;
use Tests\TestCase;

class ProductVatTest extends TestCase
{
    use RefreshDatabase;

    protected string $secretToken = 'secret-test-token-xyz123';
    protected Shop $shop;
    protected User $owner;
    protected Device $device;
    protected string $plainToken;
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

        $this->botState = app(BotStateService::class);

        $this->shop = Shop::create([
            'id' => (string) Str::uuid7(),
            'name' => 'VAT Shop',
            'currency' => 'ETB',
            'language' => 'en',
            'vat_enabled' => true,
            'low_stock_default_milli' => 5000,
            'allow_negative_stock' => true,
        ]);

        CurrentShopContext::runWith($this->shop, function (): void {
            $this->owner = User::withoutGlobalScope(ShopScope::class)->create([
                'id' => (string) Str::uuid7(),
                'telegram_id' => 333001,
                'name' => 'Owner',
                'language' => 'en',
                'shop_id' => $this->shop->id,
                'role' => 'owner',
                'is_active' => true,
            ]);
        });

        $this->plainToken = 'test-vat-token-' . Str::random(24);
        $this->device = Device::create([
            'id' => (string) Str::uuid7(),
            'shop_id' => $this->shop->id,
            'user_id' => $this->owner->id,
            'name' => 'Test Phone',
            'token_hash' => hash('sha256', $this->plainToken),
            'is_active' => true,
        ]);
    }

    public function test_vat_math_helpers(): void
    {
        $this->assertSame(1500, Product::calculateVatFromBeforePrice(10000));
        $this->assertSame(1500, Product::calculateVatFromInclusivePrice(11500));
        $this->assertSame(0, Product::calculateVatFromBeforePrice(0));
        $this->assertSame(0, Product::calculateVatFromInclusivePrice(0));
    }

    public function test_bot_creates_product_with_before_vat_and_toggles_vat_setting(): void
    {
        $chatId = 333001;

        // 1. Start add product
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 901,
                'callback_query' => [
                    'id' => 'cq_vat_1',
                    'message' => ['chat' => ['id' => $chatId], 'message_id' => 10],
                    'data' => 'prod:add:start',
                ],
            ])->assertStatus(200);

        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 902,
                'message' => ['chat' => ['id' => $chatId], 'text' => 'Printer Paper'],
            ])->assertStatus(200);

        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 903,
                'message' => ['chat' => ['id' => $chatId], 'text' => '200'],
            ])->assertStatus(200);

        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 904,
                'callback_query' => [
                    'id' => 'cq_vat_2',
                    'message' => ['chat' => ['id' => $chatId], 'message_id' => 11],
                    'data' => 'prod:add:skip_opening',
                ],
            ])->assertStatus(200);

        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 905,
                'callback_query' => [
                    'id' => 'cq_vat_3',
                    'message' => ['chat' => ['id' => $chatId], 'message_id' => 12],
                    'data' => 'prod:add:unit:pack',
                ],
            ])->assertStatus(200);

        // Apply +15% VAT (Before VAT -> 200 + 30 = 230 ETB)
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 906,
                'callback_query' => [
                    'id' => 'cq_vat_4',
                    'message' => ['chat' => ['id' => $chatId], 'message_id' => 13],
                    'data' => 'prod:add:vat:before_vat',
                ],
            ])->assertStatus(200);

        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 907,
                'callback_query' => [
                    'id' => 'cq_vat_5',
                    'message' => ['chat' => ['id' => $chatId], 'message_id' => 14],
                    'data' => 'prod:add:skip_cost',
                ],
            ])->assertStatus(200);

        $prod = Product::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $this->shop->id)
            ->where('name', 'Printer Paper')
            ->first();

        $this->assertNotNull($prod);
        $this->assertTrue($prod->has_vat);
        $this->assertSame('before_vat', $prod->vat_mode);
        $this->assertSame(3000, $prod->vat_cents);
        $this->assertSame(23000, $prod->sell_price_cents);

        // Toggle VAT off via settings callback
        $this->withHeader('X-Telegram-Bot-Api-Secret-Token', $this->secretToken)
            ->postJson('/api/telegram/webhook', [
                'update_id' => 908,
                'callback_query' => [
                    'id' => 'cq_vat_toggle',
                    'message' => ['chat' => ['id' => $chatId], 'message_id' => 15],
                    'data' => 'settings:toggle:vat',
                ],
            ])->assertStatus(200);

        $this->shop->refresh();
        $this->assertFalse($this->shop->vat_enabled);
    }

    public function test_sync_and_sale_preserve_vat_cents(): void
    {
        $prodId = (string) Str::uuid7();
        $movId = (string) Str::uuid7();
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
                            'name' => 'Laptop Charger',
                            'unit' => 'pcs',
                            'sell_price_cents' => 115000,
                            'cost_price_cents' => 80000,
                            'has_vat' => true,
                            'vat_mode' => 'with_vat',
                            'vat_cents' => 15000,
                            'is_active' => true,
                            'updated_at' => $nowMs,
                        ],
                    ],
                    [
                        'id' => $movId,
                        'entity' => 'movement',
                        'op' => 'upsert',
                        'client_ts' => $nowMs + 1,
                        'data' => [
                            'id' => $movId,
                            'product_id' => $prodId,
                            'type' => 'sale',
                            'qty' => '-2.000',
                            'unit_price_cents' => 115000,
                            'vat_cents' => 30000,
                            'created_at' => $nowMs + 1,
                        ],
                    ],
                ],
            ])
            ->assertStatus(200)
            ->assertJsonPath('accepted.0', $prodId)
            ->assertJsonPath('accepted.1', $movId);

        $prod = Product::withoutGlobalScope(ShopScope::class)->find($prodId);
        $this->assertTrue($prod->has_vat);
        $this->assertSame('with_vat', $prod->vat_mode);
        $this->assertSame(15000, $prod->vat_cents);

        $mov = Movement::withoutGlobalScope(ShopScope::class)->find($movId);
        $this->assertSame(30000, $mov->vat_cents);
    }
}
