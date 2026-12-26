<?php

declare(strict_types=1);

namespace App\Jobs;

use App\Models\Payment;
use App\Models\User;
use App\Scopes\ShopScope;
use App\Services\Telegram\TelegramClient;
use Illuminate\Bus\Queueable;
use Illuminate\Contracts\Queue\ShouldQueue;
use Illuminate\Foundation\Bus\Dispatchable;
use Illuminate\Queue\InteractsWithQueue;
use Illuminate\Queue\SerializesModels;
use Illuminate\Support\Facades\Log;

/**
 * Relays ONLY the local verification status (verified / unverified) determined on
 * the owner's phone to the employee who recorded the payment via Telegram Bot.
 *
 * No SMS data is ever received or verified on the server.
 */
class SendPaymentVerificationStatusJob implements ShouldQueue
{
    use Dispatchable, InteractsWithQueue, Queueable, SerializesModels;

    public int $tries = 2;
    public int $backoff = 5;

    public function __construct(
        public string $shopId,
        public string $paymentId,
        public string $status,
        public ?string $ownerUserId = null
    ) {}

    public function handle(TelegramClient $telegram): void
    {
        /** @var Payment|null $payment */
        $payment = Payment::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $this->shopId)
            ->where('id', $this->paymentId)
            ->first();

        if ($payment === null || empty($payment->user_id)) {
            return;
        }

        // Only notify if the payment was recorded by another user (employee)
        if ($this->ownerUserId !== null && (string) $payment->user_id === (string) $this->ownerUserId) {
            return;
        }

        /** @var User|null $employee */
        $employee = User::withoutGlobalScope(ShopScope::class)
            ->where('shop_id', $this->shopId)
            ->where('id', $payment->user_id)
            ->where('is_active', true)
            ->whereNotNull('telegram_id')
            ->first();

        if ($employee === null || empty($employee->telegram_id)) {
            return;
        }

        $locale = $employee->language ?? 'am';
        $amountStr = number_format(((int) $payment->amount_cents) / 100, 2) . ' ETB';
        $ref = e((string) ($payment->reference ?: '—'));
        $isVerified = $this->status === 'verified';

        if ($locale === 'en') {
            $text = $isVerified
                ? "✅ <b>Payment Verified</b>\nAmount: <b>{$amountStr}</b>\nRef: <code>{$ref}</code>\n<i>Verified on owner's phone.</i>"
                : "⚠️ <b>Payment Unverified</b>\nAmount: <b>{$amountStr}</b>\nRef: <code>{$ref}</code>\n<i>No matching bank SMS found on owner's phone yet.</i>";
        } else {
            $text = $isVerified
                ? "✅ <b>ክፍያው ተረጋግጧል (Verified Payment)</b>\nመጠን: <b>{$amountStr}</b>\nየግብይት ቁጥር: <code>{$ref}</code>\n<i>በባለቤቱ ስልክ ተረጋግጧል።</i>"
                : "⚠️ <b>ክፍያው አልተረጋገጠም (Unverified)</b>\nመጠን: <b>{$amountStr}</b>\nየግብይት ቁጥር: <code>{$ref}</code>\n<i>በባለቤቱ ስልክ ተዛማጅ የባንክ ኤስኤምኤስ አልተገኘም።</i>";
        }

        try {
            $telegram->sendMessage((int) $employee->telegram_id, $text);
        } catch (\Throwable $e) {
            Log::warning("Failed to relay payment verification status to telegram_id [{$employee->telegram_id}]: " . $e->getMessage());
        }
    }
}
