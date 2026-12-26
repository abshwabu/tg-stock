<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Models\Location;
use App\Models\Payment;
use App\Models\Product;
use App\Models\Sale;
use App\Models\User;
use App\Scopes\ShopScope;
use App\Services\PairingService;
use App\Services\PermissionService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Http;
use Illuminate\Support\Str;
use Tests\TestCase;

class PaymentVerificationRelayTest extends TestCase
{
    use RefreshDatabase;

    protected function setUp(): void
    {
        parent::setUp();
        Http::fake(['*' => Http::response(['ok' => true], 200)]);
    }

    public function test_owner_relays_verification_status_to_employee_and_telegram_bot(): void
    {
        $pairing = app(PairingService::class);
        $permissions = app(PermissionService::class);

        // Setup Owner + Employee devices
        $pairOwner = $pairing->startPairing('Test Shop', 'Owner Phone');
        $confirmOwner = $pairing->confirmPairing($pairOwner['code'], 10001, 'Shop Owner');
        $ownerToken = $pairing->getPairingStatus($pairOwner['code'])['device_token'];
        $shop = $confirmOwner['shop'];

        $pairStaff = $pairing->startPairing(null, 'Employee Phone');
        $confirmStaff = $pairing->confirmPairing($pairStaff['code'], 10001, 'Shop Owner');
        $staffToken = $pairing->getPairingStatus($pairStaff['code'])['device_token'];

        $staffUser = User::withoutGlobalScope(ShopScope::class)->create([
            'id' => (string) Str::uuid7(),
            'telegram_id' => 10002,
            'name' => 'Cashier One',
            'language' => 'en',
            'shop_id' => $shop->id,
            'role' => 'salesperson',
            'is_active' => true,
        ]);
        $staffDevice = $confirmStaff['device'];
        $staffDevice->user_id = $staffUser->id;
        $staffDevice->save();

        $location = Location::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $shop->id)
            ->firstOrFail();

        $permissions->updatePermissions(
            $staffUser,
            ['payment.collect' => 'allow', 'sale.create' => 'allow'],
            [$location->id],
            'salesperson',
            $confirmOwner['device']->user
        );

        $shop->allow_negative_stock = true;
        $shop->save();

        $product = Product::withoutGlobalScope(ShopScope::class)->create([
            'id' => (string) Str::uuid7(),
            'shop_id' => $shop->id,
            'name' => 'Coffee',
            'unit' => 'pcs',
            'kind' => 'stockable',
            'sell_price_cents' => 50000,
            'cost_price_cents' => 30000,
            'updated_at_ms' => now()->getTimestampMs(),
            'server_seq' => 1,
        ]);

        // 1. Employee records a sale + movement + Telebirr payment with reference
        $saleId = (string) Str::uuid7();
        $movementId = (string) Str::uuid7();
        $paymentId = (string) Str::uuid7();
        $nowMs = now()->getTimestampMs();

        $staffPush = $this->withHeader('Authorization', "Bearer {$staffToken}")
            ->postJson('/v1/sync', [
                'cursor' => 0,
                'changes' => [
                    [
                        'id' => $saleId,
                        'entity' => 'sale',
                        'op' => 'upsert',
                        'client_ts' => $nowMs,
                        'data' => [
                            'id' => $saleId,
                            'location_id' => $location->id,
                            'total_cents' => 50000,
                            'created_at' => $nowMs,
                        ],
                    ],
                    [
                        'id' => $movementId,
                        'entity' => 'movement',
                        'op' => 'upsert',
                        'client_ts' => $nowMs,
                        'data' => [
                            'id' => $movementId,
                            'product_id' => $product->id,
                            'sale_id' => $saleId,
                            'location_id' => $location->id,
                            'type' => 'sale',
                            'qty' => '-1.000',
                            'unit_price_cents' => 50000,
                            'created_at' => $nowMs,
                        ],
                    ],
                    [
                        'id' => $paymentId,
                        'entity' => 'payment',
                        'op' => 'upsert',
                        'client_ts' => $nowMs,
                        'data' => [
                            'id' => $paymentId,
                            'sale_id' => $saleId,
                            'location_id' => $location->id,
                            'method' => 'wallet',
                            'provider_key' => 'wallet.telebirr',
                            'amount_cents' => 50000,
                            'reference' => 'DLO83NFT4O',
                            'received_at' => $nowMs,
                        ],
                    ],
                ],
            ]);

        $staffPush->assertOk();
        $this->assertEmpty($staffPush->json('rejected'), json_encode($staffPush->json('rejected')));
        $this->assertContains($paymentId, $staffPush->json('accepted'));
        $staffCursor = (int) $staffPush->json('cursor');

        // 2. Employee cannot self-verify
        $forged = $this->withHeader('Authorization', "Bearer {$staffToken}")
            ->postJson('/v1/sync', [
                'cursor' => $staffCursor,
                'changes' => [
                    [
                        'id' => $paymentId,
                        'entity' => 'payment_verification',
                        'op' => 'upsert',
                        'client_ts' => $nowMs,
                        'data' => [
                            'id' => $paymentId,
                            'verification_status' => 'verified',
                            'verified_at_ms' => $nowMs,
                        ],
                    ],
                ],
            ]);
        $forged->assertOk();
        $this->assertNotEmpty($forged->json('rejected'));
        $this->assertStringContainsString('forbidden_permission', $forged->json('rejected.0.reason'));

        // 3. Server rejects any extra SMS body field
        $extraField = $this->withHeader('Authorization', "Bearer {$ownerToken}")
            ->postJson('/v1/sync', [
                'cursor' => 0,
                'changes' => [
                    [
                        'id' => $paymentId,
                        'entity' => 'payment_verification',
                        'op' => 'upsert',
                        'client_ts' => $nowMs,
                        'data' => [
                            'id' => $paymentId,
                            'verification_status' => 'verified',
                            'sms_body' => 'must never be sent',
                        ],
                    ],
                ],
            ]);
        $extraField->assertOk();
        $this->assertStringContainsString('Unknown field(s)', $extraField->json('rejected.0.reason'));

        // 4. Owner pushes status-only verification result determined locally on owner's phone
        $ownerPush = $this->withHeader('Authorization', "Bearer {$ownerToken}")
            ->postJson('/v1/sync', [
                'cursor' => 0,
                'changes' => [
                    [
                        'id' => $paymentId,
                        'entity' => 'payment_verification',
                        'op' => 'upsert',
                        'client_ts' => $nowMs,
                        'data' => [
                            'id' => $paymentId,
                            'verification_status' => 'verified',
                            'verified_at_ms' => $nowMs,
                        ],
                    ],
                ],
            ]);
        $ownerPush->assertOk();
        $this->assertContains($paymentId, $ownerPush->json('accepted'));

        $payment = Payment::withoutGlobalScope(ShopScope::class)->find($paymentId);
        $this->assertSame('verified', $payment?->verification_status);

        // 5. Telegram bot sent ONLY the status message to employee chat 10002
        Http::assertSent(function ($request) {
            return str_contains($request->url(), '/sendMessage')
                && (int) $request['chat_id'] === 10002
                && str_contains((string) $request['text'], 'Payment Verified')
                && str_contains((string) $request['text'], 'DLO83NFT4O');
        });

        // 6. Employee phone pulls the status-only verification update via /v1/sync
        $staffPull = $this->withHeader('Authorization', "Bearer {$staffToken}")
            ->postJson('/v1/sync', [
                'cursor' => $staffCursor,
                'changes' => [],
            ]);
        $staffPull->assertOk();
        $changes = collect($staffPull->json('changes'));
        $verifChange = $changes->firstWhere('entity', 'payment_verification');
        $this->assertNotNull($verifChange);
        $this->assertSame($paymentId, $verifChange['id']);
        $this->assertSame('verified', $verifChange['data']['verification_status']);
    }
}
