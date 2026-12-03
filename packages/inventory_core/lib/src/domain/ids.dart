import 'primitives.dart';

/// Strongly-typed zero-cost ID helpers (validation on construction).
String asNodeId(String value) => normalizeId(value, 'NodeId');
String asCodeId(String value) => normalizeId(value, 'CodeId');
String asItemTypeId(String value) => normalizeId(value, 'ItemTypeId');
String asItemId(String value) => normalizeId(value, 'ItemId');
String asPlacementId(String value) => normalizeId(value, 'PlacementId');
String asMovementEventId(String value) => normalizeId(value, 'MovementEventId');
String asRelationId(String value) => normalizeId(value, 'RelationId');
String asRuleId(String value) => normalizeId(value, 'RuleId');
String asReservationId(String value) => normalizeId(value, 'ReservationId');
String asTaskId(String value) => normalizeId(value, 'TaskId');
String asRoleId(String value) => normalizeId(value, 'RoleId');
String asUserId(String value) => normalizeId(value, 'UserId');
String asTagId(String value) => normalizeId(value, 'TagId');
String asSavedViewId(String value) => normalizeId(value, 'SavedViewId');
String asDeviceId(String value) => normalizeId(value, 'DeviceId');
String asShiftId(String value) => normalizeId(value, 'ShiftId');
String asSaleId(String value) => normalizeId(value, 'SaleId');
String asPaymentId(String value) => normalizeId(value, 'PaymentId');
String asReceiptId(String value) => normalizeId(value, 'ReceiptId');
String asRefundId(String value) => normalizeId(value, 'RefundId');
