import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../database/app_database.dart';

/// Immutable snapshot of the current device user's role and effective permissions.
///
/// Standalone / unpaired devices default to full owner access so offline shops
/// continue working without restrictions.
class UserPermissions {
  final String? userId;
  final String? userName;
  final String role; // 'owner', 'salesperson', 'warehouse_keeper', 'staff', 'custom'
  final Set<String> permissions;
  final Set<String> locationIds;
  final int permVersion;
  final bool isRestricted;

  const UserPermissions({
    this.userId,
    this.userName,
    required this.role,
    required this.permissions,
    this.locationIds = const {},
    this.permVersion = 1,
    required this.isRestricted,
  });

  /// Full unrestricted owner access (default for unpaired / offline single-device shops).
  static const UserPermissions ownerDefault = UserPermissions(
    role: 'owner',
    permissions: {},
    isRestricted: false,
  );

  bool get isOwner => !isRestricted || role == 'owner';

  bool can(String permission) => isOwner || permissions.contains(permission);

  // --- Screen & Feature Access Helpers ---

  bool get canSell => can('sale.create');

  bool get canStockIn => can('stock.in');

  bool get canAdjustStock => can('stock.adjust');

  bool get canTransfer => can('transfer.create') || can('transfer.receive');

  bool get canViewDube =>
      can('dube.view') || can('sale.dube') || can('customers.manage');

  bool get canSellDube => can('sale.dube');

  bool get canManageCashFlow =>
      can('cash_flow.view') || can('cash_flow.create');

  bool get canViewReports => can('reports.view') || can('reports.own_sales');

  bool get canViewAllReports => can('reports.view');

  /// True when the user can only see their own sales (not shop-wide reports).
  bool get ownSalesOnly => !isOwner && !can('reports.view');

  bool get canViewCost => can('cost.view');

  bool get canViewProfit => isOwner || (can('reports.view') && can('cost.view'));

  bool get canExport => can('export');

  bool get canUndoOwn => isOwner || can('undo.own');

  bool get canManageLocations => isOwner || can('locations.manage');

  /// Access to Products catalog management screen (not merely `products.view`,
  /// which cashiers/salespeople receive solely to load items on the Sale screen).
  bool get canAccessProductsScreen =>
      isOwner ||
      can('products.create') ||
      can('products.edit') ||
      can('products.delete') ||
      can('price.edit') ||
      can('stock.in') ||
      can('stock.adjust');

  bool get canCreateProducts => can('products.create');
  bool get canEditProducts => can('products.edit') || can('price.edit');
  bool get canDeleteProducts => can('products.delete');

  bool get canViewHistory =>
      isOwner ||
      canSell ||
      canStockIn ||
      canAdjustStock ||
      canTransfer ||
      canUndoOwn ||
      canViewReports;

  /// Identifier used to filter locally recorded & synced sales owned by this user.
  String? get ownSalesFilterUserId => ownSalesOnly ? (userId ?? 'local') : null;

  String roleLabel({required String langCode}) {
    final normalized = role.toLowerCase();
    if (langCode == 'am') {
      return switch (normalized) {
        'owner' => 'ባለቤት',
        'salesperson' => 'ሻጭ / ካሸር',
        'warehouse_keeper' => 'መጋዘን ጠባቂ',
        'staff' => 'ሠራተኛ',
        _ => 'ሠራተኛ (ልዩ ፍቃድ)',
      };
    }
    if (langCode == 'om') {
      return switch (normalized) {
        'owner' => 'Abbaa Qabeenyaa',
        'salesperson' => 'Gurguraa / Kaashiyerii',
        'warehouse_keeper' => 'Eegduu Kuusaa',
        'staff' => 'Hojjetaa',
        _ => 'Hojjetaa (Hayyama Addaa)',
      };
    }
    return switch (normalized) {
      'owner' => 'Owner',
      'salesperson' => 'Salesperson / Cashier',
      'warehouse_keeper' => 'Warehouse Keeper',
      'staff' => 'Staff',
      _ => 'Staff (Custom)',
    };
  }
}

/// Manages local persistence and reactive updates of the active device user's
/// role and permissions synced from `GET /v1/me`.
class UserAccessService {
  static UserAccessService? instance;

  static const String keyUserId = 'user_id';
  static const String keyUserName = 'user_name';
  static const String keyUserRole = 'user_role';
  static const String keyUserPermissions = 'user_permissions';
  static const String keyUserLocations = 'user_location_ids';
  static const String keyPermVersion = 'user_perm_version';

  final AppDatabase db;
  final ValueNotifier<UserPermissions> notifier =
      ValueNotifier<UserPermissions>(UserPermissions.ownerDefault);

  UserAccessService({required this.db});

  UserPermissions get current => notifier.value;

  Future<UserPermissions> load() async {
    final rows = await (db.select(db.appSettings)
          ..where((s) => s.key.isIn([
                keyUserId,
                keyUserName,
                keyUserRole,
                keyUserPermissions,
                keyUserLocations,
                keyPermVersion,
              ])))
        .get();

    final map = <String, String>{for (final r in rows) r.key: r.value};
    final role = map[keyUserRole]?.trim() ?? '';

    if (role.isEmpty || role == 'owner') {
      final perms = UserPermissions(
        userId: map[keyUserId],
        userName: map[keyUserName],
        role: role.isEmpty ? 'owner' : role,
        permissions: _decodeStringSet(map[keyUserPermissions]),
        locationIds: _decodeStringSet(map[keyUserLocations]),
        permVersion: int.tryParse(map[keyPermVersion] ?? '1') ?? 1,
        isRestricted: false,
      );
      notifier.value = perms;
      return perms;
    }

    final perms = UserPermissions(
      userId: map[keyUserId],
      userName: map[keyUserName],
      role: role,
      permissions: _decodeStringSet(map[keyUserPermissions]),
      locationIds: _decodeStringSet(map[keyUserLocations]),
      permVersion: int.tryParse(map[keyPermVersion] ?? '1') ?? 1,
      isRestricted: true,
    );
    notifier.value = perms;
    return perms;
  }

  /// Persists the `/v1/me` response locally and notifies all listeners.
  Future<UserPermissions> saveFromMeResponse(Map<String, dynamic> meData) async {
    final userObj = meData['user'] as Map<String, dynamic>?;
    final userId = (userObj?['id'] ?? meData['user_id'])?.toString();
    final userName = (userObj?['name'] ?? meData['name'])?.toString();
    final role = (userObj?['role'] ?? meData['role'])?.toString().trim() ?? 'owner';
    final permVersion = meData['perm_version'] is int
        ? meData['perm_version'] as int
        : int.tryParse(
              (meData['perm_version'] ?? userObj?['perm_version'])?.toString() ?? '1',
            ) ??
            1;

    final permsList = (meData['permissions'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList() ??
        const <String>[];
    final locList = (meData['location_ids'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList() ??
        const <String>[];

    await savePermissions(
      userId: userId,
      userName: userName,
      role: role,
      permissions: permsList.toSet(),
      locationIds: locList.toSet(),
      permVersion: permVersion,
    );
    return current;
  }

  Future<UserPermissions> savePermissions({
    String? userId,
    String? userName,
    required String role,
    required Set<String> permissions,
    Set<String> locationIds = const {},
    int permVersion = 1,
  }) async {
    Future<void> setKey(String k, String v) async {
      await db.customStatement(
        'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?);',
        [k, v],
      );
    }

    if (userId != null && userId.isNotEmpty) {
      await setKey(keyUserId, userId);
    }
    if (userName != null && userName.isNotEmpty) {
      await setKey(keyUserName, userName);
    }
    await setKey(keyUserRole, role);
    await setKey(keyUserPermissions, jsonEncode(permissions.toList()));
    await setKey(keyUserLocations, jsonEncode(locationIds.toList()));
    await setKey(keyPermVersion, permVersion.toString());

    final next = UserPermissions(
      userId: userId,
      userName: userName,
      role: role,
      permissions: permissions,
      locationIds: locationIds,
      permVersion: permVersion,
      isRestricted: role != 'owner',
    );
    notifier.value = next;
    return next;
  }

  /// Resets cached role/permissions back to standalone owner (e.g. when going offline / unpairing).
  Future<void> resetToStandaloneOwner() async {
    for (final k in [
      keyUserId,
      keyUserName,
      keyUserRole,
      keyUserPermissions,
      keyUserLocations,
      keyPermVersion,
    ]) {
      await db.customStatement('DELETE FROM app_settings WHERE key = ?;', [k]);
    }
    notifier.value = UserPermissions.ownerDefault;
  }

  static Set<String> _decodeStringSet(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).toSet();
      }
    } catch (_) {}
    return const {};
  }

  void dispose() {
    notifier.dispose();
  }
}
