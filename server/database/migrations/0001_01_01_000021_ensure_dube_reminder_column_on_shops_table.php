<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    /**
     * Run the migrations.
     */
    public function up(): void
    {
        if (!Schema::hasColumn('shops', 'dube_reminder_last_sent_date')) {
            Schema::table('shops', function (Blueprint $table) {
                $table->string('dube_reminder_last_sent_date', 10)
                    ->nullable()
                    ->after('daily_summary_last_sent_date');
            });
        }
    }

    /**
     * Reverse the migrations.
     */
    public function down(): void
    {
        if (Schema::hasColumn('shops', 'dube_reminder_last_sent_date')) {
            Schema::table('shops', function (Blueprint $table) {
                $table->dropColumn('dube_reminder_last_sent_date');
            });
        }
    }
};
