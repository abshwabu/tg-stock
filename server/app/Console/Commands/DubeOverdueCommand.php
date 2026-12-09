<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Services\DailySummaryService;
use Illuminate\Console\Command;

class DubeOverdueCommand extends Command
{
    protected $signature = 'bot:dube-overdue {--force : Send even if a reminder was already sent within the last 7 days}';
    protected $description = 'Send Telegram bot notifications for shops with overdue Dubes';

    public function handle(DailySummaryService $summaryService): int
    {
        $sent = $summaryService->sendOverdueNotificationsNow((bool) $this->option('force'));
        $this->info("Overdue Dube notifications sent for {$sent} shop(s).");
        return self::SUCCESS;
    }
}
