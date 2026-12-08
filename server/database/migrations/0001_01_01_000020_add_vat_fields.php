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
        Schema::table('shops', function (Blueprint $table) {
            $table->boolean('vat_enabled')->default(true)->after('block_sale_when_material_short');
        });

        Schema::table('products', function (Blueprint $table) {
            $table->boolean('has_vat')->default(false)->after('ask_price');
            $table->string('vat_mode', 20)->default('before_vat')->after('has_vat');
            $table->bigInteger('vat_cents')->default(0)->after('vat_mode');
        });

        Schema::table('movements', function (Blueprint $table) {
            $table->bigInteger('vat_cents')->default(0)->after('unit_price_cents');
        });
    }

    /**
     * Reverse the migrations.
     */
    public function down(): void
    {
        Schema::table('movements', function (Blueprint $table) {
            $table->dropColumn('vat_cents');
        });

        Schema::table('products', function (Blueprint $table) {
            $table->dropColumn(['has_vat', 'vat_mode', 'vat_cents']);
        });

        Schema::table('shops', function (Blueprint $table) {
            $table->dropColumn('vat_enabled');
        });
    }
};
