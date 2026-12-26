<?php

declare(strict_types=1);

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        if (!Schema::hasTable('payments')) {
            return;
        }

        Schema::table('payments', function (Blueprint $table): void {
            if (!Schema::hasColumn('payments', 'verification_status')) {
                $table->string('verification_status', 20)->nullable()->after('reference');
            }
            if (!Schema::hasColumn('payments', 'verified_at_ms')) {
                $table->bigInteger('verified_at_ms')->nullable()->after('verification_status');
            }
        });
    }

    public function down(): void
    {
        if (!Schema::hasTable('payments')) {
            return;
        }

        Schema::table('payments', function (Blueprint $table): void {
            if (Schema::hasColumn('payments', 'verified_at_ms')) {
                $table->dropColumn('verified_at_ms');
            }
            if (Schema::hasColumn('payments', 'verification_status')) {
                $table->dropColumn('verification_status');
            }
        });
    }
};
