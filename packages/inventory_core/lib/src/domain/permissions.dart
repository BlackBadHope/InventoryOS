import 'errors.dart';

/// Granular read and write permissions covering all InventoryOS surfaces
/// (closes Supervisor Finding #10 and #11).
abstract final class Permissions {
  // Granular Read Permissions
  static const String inventoryRead = 'inventory:read';
  static const String usersRead = 'users:read';
  static const String rolesRead = 'roles:read';
  static const String codesRead = 'codes:read';
  static const String codesScan = 'codes:scan';
  static const String tasksRead = 'tasks:read';
  static const String proposalsRead = 'proposals:read';
  static const String signalsRead = 'signals:read';
  static const String syncRead = 'sync:read';
  static const String auditRead = 'audit:read';
  static const String posRead = 'pos:read';

  // Write / Action Permissions
  static const String inventoryWrite = 'inventory:write';
  static const String codesManage = 'codes:manage';
  static const String tasksManage = 'tasks:manage';
  static const String rulesManage = 'rules:manage';
  static const String usersManage = 'users:manage';
  static const String proposalsPropose = 'proposals:propose';
  static const String proposalsApprove = 'proposals:approve';
  static const String proposalsExecute = 'proposals:execute';
  static const String syncPush = 'sync:push';
  static const String devicesManage = 'devices:manage';
  static const String trashManage = 'trash:manage';
  static const String posShift = 'pos:shift';
  static const String posSell = 'pos:sell';
  static const String posRefund = 'pos:refund';
  static const String posVoid = 'pos:void';
  static const String posDiscountOverride = 'pos:discount_override';

  static const List<String> all = <String>[
    inventoryRead,
    usersRead,
    rolesRead,
    codesRead,
    codesScan,
    tasksRead,
    proposalsRead,
    signalsRead,
    syncRead,
    auditRead,
    posRead,
    inventoryWrite,
    codesManage,
    tasksManage,
    rulesManage,
    usersManage,
    proposalsPropose,
    proposalsApprove,
    proposalsExecute,
    syncPush,
    devicesManage,
    trashManage,
    posShift,
    posSell,
    posRefund,
    posVoid,
    posDiscountOverride,
  ];

  static final Set<String> _set = Set<String>.unmodifiable(all);

  static String parse(String value) {
    final normalized = value.trim();
    assertDomain(_set.contains(normalized), 'INVALID_PERMISSION', 'Invalid permission: $value');
    return normalized;
  }

  static List<String> normalize(Iterable<String> values) {
    final unique = <String>{};
    for (final v in values) {
      unique.add(parse(v));
    }
    final list = unique.toList()..sort();
    return List<String>.unmodifiable(list);
  }
}
