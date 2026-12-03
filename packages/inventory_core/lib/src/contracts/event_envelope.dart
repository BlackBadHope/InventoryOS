import 'package:meta/meta.dart';

import '../domain/errors.dart';
import 'crypto.dart';
import 'hlc.dart';

enum DomainEventType {
  roleCreated('role_created'),
  userCreated('user_created'),
  userRoleAssigned('user_role_assigned'),
  userSuspended('user_suspended'),
  userActivated('user_activated'),
  nodeCreated('node_created'),
  itemTypeCreated('item_type_created'),
  itemCreated('item_created'),
  itemPlaced('item_placed'),
  itemMoved('item_moved'),
  itemReceived('item_received'),
  itemConsumed('item_consumed'),
  itemCounted('item_counted'),
  itemAdjusted('item_adjusted'),
  itemLost('item_lost'),
  itemReserved('item_reserved'),
  reservationReleased('reservation_released'),
  reservationFulfilled('reservation_fulfilled'),
  codeAssigned('code_assigned'),
  codeRevoked('code_revoked'),
  codeScanned('code_scanned'),
  relationCreated('relation_created'),
  ruleCreated('rule_created'),
  taskCreated('task_created'),
  taskResolved('task_resolved'),
  taskDismissed('task_dismissed'),
  tagCreated('tag_created'),
  entityTagged('entity_tagged'),
  savedViewCreated('saved_view_created'),
  entitySoftDeleted('entity_soft_deleted'),
  entityRestored('entity_restored'),
  deviceRegistered('device_registered'),
  deviceRevoked('device_revoked'),
  deviceTelemetryRecorded('device_telemetry_recorded'),
  smartisProposalCreated('smartis_proposal_created'),
  smartisProposalApproved('smartis_proposal_approved'),
  smartisProposalRejected('smartis_proposal_rejected'),
  smartisProposalExecuted('smartis_proposal_executed'),
  smartisProposalFailed('smartis_proposal_failed'),
  smartisSignalCreated('smartis_signal_created'),
  smartisSignalDismissed('smartis_signal_dismissed'),
  smartisSignalResolved('smartis_signal_resolved'),
  shiftOpened('shift_opened'),
  shiftClosed('shift_closed'),
  saleCreated('sale_created'),
  saleItemAdded('sale_item_added'),
  saleItemRemoved('sale_item_removed'),
  saleCompleted('sale_completed'),
  saleVoided('sale_voided'),
  paymentAuthorized('payment_authorized'),
  paymentCaptured('payment_captured'),
  paymentFailed('payment_failed'),
  fiscalReceiptIssued('fiscal_receipt_issued'),
  refundProcessed('refund_processed');

  final String wireName;
  const DomainEventType(this.wireName);

  static DomainEventType parse(String wire) {
    for (final value in values) {
      if (value.wireName == wire) return value;
    }
    throw DomainError('UNKNOWN_EVENT_TYPE', 'Unknown DomainEventType: $wire');
  }
}

enum AggregateType {
  role('role'),
  user('user'),
  node('node'),
  itemType('item_type'),
  item('item'),
  placement('placement'),
  reservation('reservation'),
  code('code'),
  relation('relation'),
  rule('rule'),
  task('task'),
  tag('tag'),
  savedView('saved_view'),
  trash('trash'),
  device('device'),
  smartisProposal('smartis_proposal'),
  smartisSignal('smartis_signal'),
  posShift('pos_shift'),
  posSale('pos_sale'),
  posPayment('pos_payment'),
  posReceipt('pos_receipt'),
  posRefund('pos_refund'),
  audit('audit');

  final String wireName;
  const AggregateType(this.wireName);

  static AggregateType parse(String wire) {
    for (final value in values) {
      if (value.wireName == wire) return value;
    }
    throw DomainError('UNKNOWN_AGGREGATE_TYPE', 'Unknown AggregateType: $wire');
  }
}

@immutable
final class EventEnvelope {
  static const String currentSchemaVersion = '1.0.0';

  final String schemaVersion;
  final int revision;
  final String eventId;
  final DomainEventType eventType;
  final AggregateType aggregateType;
  final String aggregateId;
  final Hlc hlc;
  final String occurredAt;
  final String originDeviceId;
  final String? actorId;
  final bool bootstrapMode;
  final String? causalTransactionId;
  final int baseRevision;
  final int entityVersion;
  final String idempotencyKey;
  final String prevHash;
  final String eventHash;
  final EnvelopeSignature signature;
  final Map<String, Object?> payload;

  EventEnvelope({
    this.schemaVersion = currentSchemaVersion,
    required this.revision,
    required this.eventId,
    required this.eventType,
    required this.aggregateType,
    required this.aggregateId,
    required this.hlc,
    required this.occurredAt,
    required this.originDeviceId,
    required this.actorId,
    this.bootstrapMode = false,
    this.causalTransactionId,
    required this.baseRevision,
    required this.entityVersion,
    required this.idempotencyKey,
    required this.prevHash,
    required this.eventHash,
    required this.signature,
    required Map<String, Object?> payload,
  }) : payload = Map<String, Object?>.unmodifiable(payload);

  Map<String, Object?> hashBodyJson() => <String, Object?>{
        'schemaVersion': schemaVersion,
        'revision': revision,
        'eventId': eventId,
        'eventType': eventType.wireName,
        'aggregateType': aggregateType.wireName,
        'aggregateId': aggregateId,
        'hlc': hlc.toJson(),
        'occurredAt': occurredAt,
        'originDeviceId': originDeviceId,
        'actorId': actorId,
        'bootstrapMode': bootstrapMode,
        'causalTransactionId': causalTransactionId,
        'baseRevision': baseRevision,
        'entityVersion': entityVersion,
        'idempotencyKey': idempotencyKey,
        'prevHash': prevHash,
        'payload': payload,
      };

  static Future<EventEnvelope> seal({
    required int revision,
    required String eventId,
    required DomainEventType eventType,
    required AggregateType aggregateType,
    required String aggregateId,
    required Hlc hlc,
    required String occurredAt,
    required String originDeviceId,
    required String? actorId,
    bool bootstrapMode = false,
    String? causalTransactionId,
    required int baseRevision,
    required int entityVersion,
    required String idempotencyKey,
    required String prevHash,
    required Map<String, Object?> payload,
    required EnvelopeSigner signer,
  }) async {
    assertDomain(revision >= 1, 'INVALID_REVISION', 'Event revision must be >= 1');
    assertDomain(entityVersion >= 1, 'INVALID_ENTITY_VERSION', 'entityVersion must be >= 1');
    assertDomain(baseRevision >= 0, 'INVALID_BASE_REVISION', 'baseRevision must be >= 0');
    final body = <String, Object?>{
      'schemaVersion': currentSchemaVersion,
      'revision': revision,
      'eventId': eventId,
      'eventType': eventType.wireName,
      'aggregateType': aggregateType.wireName,
      'aggregateId': aggregateId,
      'hlc': hlc.toJson(),
      'occurredAt': occurredAt,
      'originDeviceId': originDeviceId,
      'actorId': actorId,
      'bootstrapMode': bootstrapMode,
      'causalTransactionId': causalTransactionId,
      'baseRevision': baseRevision,
      'entityVersion': entityVersion,
      'idempotencyKey': idempotencyKey,
      'prevHash': prevHash,
      'payload': payload,
    };
    final computedHash = CanonicalJson.sha256Hex(body);
    final signature = await signer.sign(computedHash);
    return EventEnvelope(
      revision: revision,
      eventId: eventId,
      eventType: eventType,
      aggregateType: aggregateType,
      aggregateId: aggregateId,
      hlc: hlc,
      occurredAt: occurredAt,
      originDeviceId: originDeviceId,
      actorId: actorId,
      bootstrapMode: bootstrapMode,
      causalTransactionId: causalTransactionId,
      baseRevision: baseRevision,
      entityVersion: entityVersion,
      idempotencyKey: idempotencyKey,
      prevHash: prevHash,
      eventHash: computedHash,
      signature: signature,
      payload: payload,
    );
  }

  Future<bool> verifyIntegrity(EnvelopeSigner verifier) async {
    final recomputed = CanonicalJson.sha256Hex(hashBodyJson());
    if (recomputed != eventHash) return false;
    return verifier.verify(eventHash, signature);
  }

  Map<String, Object?> toJson() => <String, Object?>{
        ...hashBodyJson(),
        'eventHash': eventHash,
        'signature': signature.toJson(),
      };

  static EventEnvelope fromJson(Map<String, Object?> json) {
    final sigMap = json['signature'];
    final hlcMap = json['hlc'];
    final payloadMap = json['payload'];
    assertDomain(
      sigMap is Map<String, Object?> && hlcMap is Map<String, Object?> && payloadMap is Map<String, Object?>,
      'INVALID_ENVELOPE',
      'Malformed EventEnvelope JSON',
    );
    return EventEnvelope(
      schemaVersion: json['schemaVersion'] as String? ?? currentSchemaVersion,
      revision: json['revision'] as int,
      eventId: json['eventId'] as String,
      eventType: DomainEventType.parse(json['eventType'] as String),
      aggregateType: AggregateType.parse(json['aggregateType'] as String),
      aggregateId: json['aggregateId'] as String,
      hlc: Hlc.fromJson(hlcMap as Map<String, Object?>),
      occurredAt: json['occurredAt'] as String,
      originDeviceId: json['originDeviceId'] as String,
      actorId: json['actorId'] as String?,
      bootstrapMode: json['bootstrapMode'] as bool? ?? false,
      causalTransactionId: json['causalTransactionId'] as String?,
      baseRevision: json['baseRevision'] as int,
      entityVersion: json['entityVersion'] as int,
      idempotencyKey: json['idempotencyKey'] as String,
      prevHash: json['prevHash'] as String,
      eventHash: json['eventHash'] as String,
      signature: EnvelopeSignature.fromJson(sigMap as Map<String, Object?>),
      payload: payloadMap as Map<String, Object?>,
    );
  }
}
