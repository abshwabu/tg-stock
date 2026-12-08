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
        Schema::table('products', function (Blueprint $table) {
            $table->string('variant', 120)->nullable()->after('name');
            $table->uuid('variant_group_id')->nullable()->after('variant');

            $table->index(['shop_id', 'variant_group_id']);
        });
    }

    /**
     * Reverse the migrations.
     */
    public function down(): void
    {
        Schema::table('products', function (Blueprint $table) {
            $table->dropIndex(['shop_id', 'variant_group_id']);
            $table->dropColumn(['variant', 'variant_group_id']);
        });
    }
};
