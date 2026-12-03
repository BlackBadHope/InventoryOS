import 'package:meta/meta.dart';

import '../application/inventory_engine.dart';
import '../application/ports.dart';
import '../domain/entities/item.dart';
import '../domain/entities/item_type.dart';
import '../domain/entities/object_code.dart';
import '../domain/entities/storage_node.dart';
import '../domain/entities/task.dart';
import '../domain/errors.dart';
import '../domain/permissions.dart';

enum SmartisLanguage { uk, en, ru, unknown }

enum SmartisDraftStatus {
  ready('ready'),
  needsClarification('needs_clarification'),
  invalid('invalid'),
  unsupported('unsupported');

  final String wireName;
  const SmartisDraftStatus(this.wireName);

  static SmartisDraftStatus parse(String raw) => SmartisDraftStatus.values.firstWhere(
        (v) => v.wireName == raw || v.name == raw,
        orElse: () => throw DomainError('INVALID_DRAFT_STATUS', 'Unknown draft status: $raw'),
      );
}

enum SmartisIntent {
  createNode('create_node', Permissions.inventoryWrite),
  createItemType('create_item_type', Permissions.inventoryWrite),
  createItem('create_item', Permissions.inventoryWrite),
  placeItem('place_item', Permissions.inventoryWrite),
  moveItem('move_item', Permissions.inventoryWrite),
  receiveItem('receive_item', Permissions.inventoryWrite),
  consumeItem('consume_item', Permissions.inventoryWrite),
  countItem('count_item', Permissions.inventoryWrite),
  reserveItem('reserve_item', Permissions.inventoryWrite),
  releaseReservation('release_reservation', Permissions.inventoryWrite),
  fulfillReservation('fulfill_reservation', Permissions.inventoryWrite),
  assignCode('assign_code', Permissions.codesManage),
  revokeCode('revoke_code', Permissions.codesManage),
  createTask('create_task', Permissions.tasksManage),
  softDeleteEntity('soft_delete_entity', Permissions.trashManage),
  unsupported('unsupported', Permissions.inventoryRead);

  final String wireName;
  final String requiredPermission;
  const SmartisIntent(this.wireName, this.requiredPermission);

  static SmartisIntent parse(String raw) => SmartisIntent.values.firstWhere(
        (v) => v.wireName == raw || v.name == raw,
        orElse: () => throw DomainError('INVALID_SMARTIS_INTENT', 'Unknown intent: $raw'),
      );
}

@immutable
final class SmartisCommandDraft {
  final SmartisDraftStatus status;
  final SmartisIntent intent;
  final SmartisLanguage language;
  final String input;
  final String explanation;
  final List<String> candidates;
  final Map<String, Object?>? command;

  SmartisCommandDraft({
    required this.status,
    required this.intent,
    required this.language,
    required this.input,
    required this.explanation,
    List<String> candidates = const <String>[],
    Map<String, Object?>? command,
  })  : candidates = List<String>.unmodifiable(candidates),
        command = command == null ? null : Map<String, Object?>.unmodifiable(command);

  Map<String, Object?> toJson() => <String, Object?>{
        'status': status.wireName,
        'intent': intent.wireName,
        'language': language.name,
        'input': input,
        'explanation': explanation,
        'candidates': candidates,
        'command': command,
      };

  static SmartisCommandDraft fromJson(Map<String, Object?> json) => SmartisCommandDraft(
        status: SmartisDraftStatus.parse(json['status'] as String),
        intent: SmartisIntent.parse(json['intent'] as String),
        language: SmartisLanguage.values.firstWhere((l) => l.name == (json['language'] as String)),
        input: json['input'] as String,
        explanation: json['explanation'] as String,
        candidates: (json['candidates'] as List<Object?>? ?? const <Object?>[]).cast<String>(),
        command: (json['command'] as Map<Object?, Object?>?)?.cast<String, Object?>(),
      );
}

@immutable
final class SmartisExecutionResult {
  final bool executed;
  final SmartisIntent intent;
  final String explanation;
  final Map<String, Object?>? output;

  SmartisExecutionResult({
    required this.executed,
    required this.intent,
    required this.explanation,
    Map<String, Object?>? output,
  }) : output = output == null ? null : Map<String, Object?>.unmodifiable(output);

  Map<String, Object?> toJson() => <String, Object?>{
        'status': executed ? 'executed' : 'rejected',
        'intent': intent.wireName,
        'explanation': explanation,
        'output': output,
      };
}

final class DeterministicSmartisInterpreter {
  static const Map<String, NodeKind> _nodeKindAliases = <String, NodeKind>{
    'warehouse': NodeKind.warehouse,
    'склад': NodeKind.warehouse,
    'room': NodeKind.room,
    'комнату': NodeKind.room,
    'кімнату': NodeKind.room,
    'zone': NodeKind.zone,
    'зону': NodeKind.zone,
    'rack': NodeKind.rack,
    'стеллаж': NodeKind.rack,
    'стелаж': NodeKind.rack,
    'shelf': NodeKind.shelf,
    'полку': NodeKind.shelf,
    'полицю': NodeKind.shelf,
    'bin': NodeKind.bin,
    'ячейку': NodeKind.bin,
    'комірку': NodeKind.bin,
    'box': NodeKind.box,
    'коробку': NodeKind.box,
    'container': NodeKind.container,
    'контейнер': NodeKind.container,
    'device': NodeKind.device,
    'устройство': NodeKind.device,
    'пристрій': NodeKind.device,
  };

  SmartisCommandDraft draft(String input, InventoryAutomationContext context) {
    final trimmed = input.trim();

    for (final (lang, rx) in <(SmartisLanguage, RegExp)>[
      (SmartisLanguage.en, RegExp(r'^move\s+(\d+(?:\.\d+)?)\s+(.+?)\s+from\s+(.+?)\s+to\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.ru, RegExp(r'^(?:перемести|перенеси)\s+(\d+(?:\.\d+)?)\s+(.+?)\s+из\s+(.+?)\s+(?:в|на)\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.uk, RegExp(r'^(?:перемісти|перенеси)\s+(\d+(?:\.\d+)?)\s+(.+?)\s+з\s+(.+?)\s+(?:до|в|на)\s+(.+?)$', caseSensitive: false)),
    ]) {
      final m = rx.firstMatch(trimmed);
      if (m != null) {
        return _draftMove(
          input: input,
          lang: lang,
          quantity: double.parse(m.group(1)!),
          itemText: m.group(2)!.trim(),
          sourceNodeText: m.group(3)!.trim(),
          targetNodeText: m.group(4)!.trim(),
          context: context,
        );
      }
    }

    for (final (lang, rx) in <(SmartisLanguage, RegExp)>[
      (SmartisLanguage.en, RegExp(r'^move\s+(.+?)\s+to\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.ru, RegExp(r'^(?:перемести|перенеси)\s+(.+?)\s+(?:в|на)\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.uk, RegExp(r'^(?:перемісти|перенеси)\s+(.+?)\s+(?:до|в|на)\s+(.+?)$', caseSensitive: false)),
    ]) {
      final m = rx.firstMatch(trimmed);
      if (m != null) {
        return _draftMove(input: input, lang: lang, itemText: m.group(1)!.trim(), targetNodeText: m.group(2)!.trim(), context: context);
      }
    }

    for (final (lang, rx) in <(SmartisLanguage, RegExp)>[
      (SmartisLanguage.en, RegExp(r'^place\s+(.+?)\s+(?:in|on|to)\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.ru, RegExp(r'^(?:положи|размести)\s+(.+?)\s+(?:в|на)\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.uk, RegExp(r'^(?:поклади|розмісти)\s+(.+?)\s+(?:до|в|на)\s+(.+?)$', caseSensitive: false)),
    ]) {
      final m = rx.firstMatch(trimmed);
      if (m != null) return _draftPlace(input, lang, m.group(1)!.trim(), m.group(2)!.trim(), context);
    }

    for (final (lang, rx) in <(SmartisLanguage, RegExp)>[
      (SmartisLanguage.en, RegExp(r'^receive\s+(\d+(?:\.\d+)?)\s+(.+?)\s+(?:in|to|at)\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.ru, RegExp(r'^(?:прими|оприходуй)\s+(\d+(?:\.\d+)?)\s+(.+?)\s+(?:в|на)\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.uk, RegExp(r'^(?:прийми|оприбуткуй)\s+(\d+(?:\.\d+)?)\s+(.+?)\s+(?:до|в|на)\s+(.+?)$', caseSensitive: false)),
    ]) {
      final m = rx.firstMatch(trimmed);
      if (m != null) return _draftReceive(input, lang, double.parse(m.group(1)!), m.group(2)!.trim(), m.group(3)!.trim(), context);
    }

    for (final (lang, rx) in <(SmartisLanguage, RegExp)>[
      (SmartisLanguage.en, RegExp(r'^consume\s+(\d+(?:\.\d+)?)\s+(.+?)(?:\s+from\s+(.+?))?$', caseSensitive: false)),
      (SmartisLanguage.ru, RegExp(r'^спиши\s+(\d+(?:\.\d+)?)\s+(.+?)(?:\s+из\s+(.+?))?$', caseSensitive: false)),
      (SmartisLanguage.uk, RegExp(r'^спиши\s+(\d+(?:\.\d+)?)\s+(.+?)(?:\s+з\s+(.+?))?$', caseSensitive: false)),
    ]) {
      final m = rx.firstMatch(trimmed);
      if (m != null) return _draftConsume(input, lang, double.parse(m.group(1)!), m.group(2)!.trim(), m.group(3)?.trim(), context);
    }

    for (final (lang, rx) in <(SmartisLanguage, RegExp)>[
      (SmartisLanguage.en, RegExp(r'^count\s+(\d+(?:\.\d+)?)\s+(.+?)\s+(?:in|at)\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.ru, RegExp(r'^пересчитай\s+(\d+(?:\.\d+)?)\s+(.+?)\s+(?:в|на)\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.uk, RegExp(r'^перерахуй\s+(\d+(?:\.\d+)?)\s+(.+?)\s+(?:у|в|на)\s+(.+?)$', caseSensitive: false)),
    ]) {
      final m = rx.firstMatch(trimmed);
      if (m != null) return _draftCount(input, lang, double.parse(m.group(1)!), m.group(2)!.trim(), m.group(3)!.trim(), context);
    }

    for (final (lang, rx) in <(SmartisLanguage, RegExp)>[
      (SmartisLanguage.en, RegExp(r'^reserve\s+(\d+(?:\.\d+)?)\s+(.+?)\s+for\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.ru, RegExp(r'^зарезервируй\s+(\d+(?:\.\d+)?)\s+(.+?)\s+для\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.uk, RegExp(r'^зарезервуй\s+(\d+(?:\.\d+)?)\s+(.+?)\s+для\s+(.+?)$', caseSensitive: false)),
    ]) {
      final m = rx.firstMatch(trimmed);
      if (m != null) return _draftReserve(input, lang, double.parse(m.group(1)!), m.group(2)!.trim(), m.group(3)!.trim(), context);
    }

    for (final (lang, rx) in <(SmartisLanguage, RegExp)>[
      (SmartisLanguage.en, RegExp(r'^create\s+item\s+(.+?)\s+of\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.ru, RegExp(r'^создай\s+(?:предмет|вещь)\s+(.+?)\s+типа\s+(.+?)$', caseSensitive: false)),
      (SmartisLanguage.uk, RegExp(r'^створи\s+(?:предмет|річ)\s+(.+?)\s+типу\s+(.+?)$', caseSensitive: false)),
    ]) {
      final m = rx.firstMatch(trimmed);
      if (m != null) return _draftCreateItem(input, lang, m.group(1)!.trim(), m.group(2)!.trim(), context);
    }

    for (final (lang, rx) in <(SmartisLanguage, RegExp)>[
      (SmartisLanguage.en, RegExp(r'^create\s+(\S+)\s+(.+?)(?:\s+(?:in|under|inside)\s+(.+?))?$', caseSensitive: false)),
      (SmartisLanguage.ru, RegExp(r'^создай\s+(\S+)\s+(.+?)(?:\s+(?:в|на|под)\s+(.+?))?$', caseSensitive: false)),
      (SmartisLanguage.uk, RegExp(r'^створи\s+(\S+)\s+(.+?)(?:\s+(?:до|в|на|під)\s+(.+?))?$', caseSensitive: false)),
    ]) {
      final m = rx.firstMatch(trimmed);
      if (m != null) return _draftCreateNode(input, lang, m.group(1)!.trim(), m.group(2)!.trim(), m.group(3)?.trim(), context);
    }

    final acm = RegExp(r'^(?:assign\s+code|привяжи\s+код|прив.яжи\s+код)\s+(\S+)\s+(?:to|к|до)\s+(.+?)$', caseSensitive: false).firstMatch(trimmed);
    if (acm != null) return _draftAssignCode(input, SmartisLanguage.en, acm.group(1)!.trim(), acm.group(2)!.trim(), context);

    final dm = RegExp(r'^(?:delete|удали|видали)\s+(.+?)\s+(?:reason|причина)\s+(.+?)$', caseSensitive: false).firstMatch(trimmed);
    if (dm != null) return _draftSoftDelete(input, SmartisLanguage.en, dm.group(1)!.trim(), dm.group(2)!.trim(), context);

    return SmartisCommandDraft(
      status: SmartisDraftStatus.unsupported,
      intent: SmartisIntent.unsupported,
      language: SmartisLanguage.unknown,
      input: input,
      explanation: 'Unsupported command phrasing; no state mutated.',
    );
  }
  void revalidateDraftForExecution(SmartisCommandDraft draft, InventoryEngine engine, RequestContext ctx) {
    assertDomain(draft.status == SmartisDraftStatus.ready, 'SMARTIS_DRAFT_NOT_EXECUTABLE', 'Draft status is ${draft.status.wireName}');
    assertDomain(draft.command != null, 'SMARTIS_DRAFT_MALFORMED', 'Ready draft missing command payload');
    engine.authorize(ctx, draft.intent.requiredPermission, allowBootstrap: false);

    final cmd = draft.command!;
    switch (draft.intent) {
      case SmartisIntent.moveItem:
        final itemId = cmd['itemId'] as String?;
        final toNodeId = cmd['toNodeId'] as String?;
        assertDomain(itemId != null && toNodeId != null, 'SMARTIS_DRAFT_MALFORMED', 'move_item requires itemId and toNodeId');
        assertDomain(engine.state.items.containsKey(itemId), 'ITEM_NOT_FOUND', 'Target item missing during revalidation');
        assertDomain(engine.state.nodes.containsKey(toNodeId), 'NODE_NOT_FOUND', 'Destination node missing during revalidation');
        assertDomain(engine.state.activePlacementsForItem(itemId!).isNotEmpty, 'ITEM_NOT_PLACED', 'Item no longer has an active placement');
      case SmartisIntent.placeItem:
        final itemId = cmd['itemId'] as String?;
        final nodeId = cmd['nodeId'] as String?;
        assertDomain(itemId != null && nodeId != null, 'SMARTIS_DRAFT_MALFORMED', 'place_item requires itemId and nodeId');
        assertDomain(engine.state.items.containsKey(itemId), 'ITEM_NOT_FOUND', 'Item missing');
        assertDomain(engine.state.nodes.containsKey(nodeId), 'NODE_NOT_FOUND', 'Node missing');
        assertDomain(engine.state.activePlacementsForItem(itemId!).isEmpty, 'ITEM_ALREADY_PLACED', 'Item is already placed');
      case SmartisIntent.createNode:
        assertDomain(cmd['name'] is String && cmd['kind'] is String, 'SMARTIS_DRAFT_MALFORMED', 'create_node requires name & kind');
      case SmartisIntent.createItem:
        assertDomain(engine.state.itemTypes.containsKey(cmd['typeId']), 'ITEM_TYPE_NOT_FOUND', 'ItemType missing');
      default:
        break;
    }
  }

  Future<SmartisExecutionResult> execute({
    required SmartisCommandDraft draft,
    required InventoryEngine engine,
    required RequestContext ctx,
  }) async {
    if (draft.status != SmartisDraftStatus.ready || draft.command == null) {
      return SmartisExecutionResult(executed: false, intent: draft.intent, explanation: 'Draft is not executable: ${draft.explanation}');
    }
    revalidateDraftForExecution(draft, engine, ctx);
    final cmd = draft.command!;
    switch (draft.intent) {
      case SmartisIntent.createNode:
        final n = await engine.createNode(ctx: ctx, name: cmd['name'] as String, kind: NodeKind.parse(cmd['kind'] as String), parentId: cmd['parentId'] as String?);
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'nodeId': n.id});
      case SmartisIntent.createItemType:
        final it = await engine.createItemType(ctx: ctx, sku: cmd['sku'] as String, name: cmd['name'] as String, trackingMode: TrackingMode.parse(cmd['trackingMode'] as String? ?? 'instance'));
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'itemTypeId': it.id});
      case SmartisIntent.createItem:
        final item = await engine.createItem(ctx: ctx, typeId: cmd['typeId'] as String, quantity: (cmd['quantity'] as num? ?? 1).toDouble(), label: cmd['label'] as String?);
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'itemId': item.id});
      case SmartisIntent.placeItem:
        final pl = await engine.placeItem(ctx: ctx, itemId: cmd['itemId'] as String, nodeId: cmd['nodeId'] as String, quantity: (cmd['quantity'] as num?)?.toDouble());
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'placementId': pl.id, 'itemId': pl.itemId, 'nodeId': pl.nodeId});
      case SmartisIntent.moveItem:
        final pl = await engine.moveItem(ctx: ctx, itemId: cmd['itemId'] as String, fromNodeId: cmd['fromNodeId'] as String?, toNodeId: cmd['toNodeId'] as String, quantity: (cmd['quantity'] as num?)?.toDouble());
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'placementId': pl.id, 'itemId': pl.itemId, 'nodeId': pl.nodeId});
      case SmartisIntent.receiveItem:
        final res = await engine.receiveItem(ctx: ctx, itemId: cmd['itemId'] as String, nodeId: cmd['nodeId'] as String, quantity: (cmd['quantity'] as num).toDouble());
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'itemId': res.item.id, 'placementId': res.placement.id});
      case SmartisIntent.consumeItem:
        final res = await engine.consumeItem(ctx: ctx, itemId: cmd['itemId'] as String, fromNodeId: cmd['fromNodeId'] as String?, quantity: (cmd['quantity'] as num).toDouble());
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'consumedQuantity': res.consumedQuantity});
      case SmartisIntent.countItem:
        final res = await engine.countItem(ctx: ctx, itemId: cmd['itemId'] as String, nodeId: cmd['nodeId'] as String, countedQuantity: (cmd['quantity'] as num).toDouble(), applyAdjustment: cmd['applyAdjustment'] as bool? ?? false);
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'delta': res.delta, 'taskId': res.discrepancyTask?.id});
      case SmartisIntent.reserveItem:
        final res = await engine.reserveItem(ctx: ctx, itemId: cmd['itemId'] as String, fromNodeId: cmd['fromNodeId'] as String?, quantity: (cmd['quantity'] as num).toDouble(), reason: cmd['reason'] as String);
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'reservationId': res.reservation.id});
      case SmartisIntent.releaseReservation:
        final res = await engine.releaseReservation(ctx: ctx, reservationId: cmd['reservationId'] as String, reason: cmd['reason'] as String);
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'reservationId': res.reservation.id});
      case SmartisIntent.fulfillReservation:
        final res = await engine.fulfillReservation(ctx: ctx, reservationId: cmd['reservationId'] as String, reason: cmd['reason'] as String);
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'reservationId': res.reservation.id});
      case SmartisIntent.assignCode:
        final c = await engine.assignCode(ctx: ctx, value: cmd['value'] as String, kind: ObjectCodeKind.parse(cmd['kind'] as String? ?? 'qr'), target: ObjectCodeTarget.fromJson((cmd['target'] as Map<Object?, Object?>).cast<String, Object?>()));
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'codeId': c.id});
      case SmartisIntent.revokeCode:
        final c = await engine.revokeCode(ctx: ctx, codeId: cmd['codeId'] as String, reason: cmd['reason'] as String);
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'codeId': c.id});
      case SmartisIntent.createTask:
        final t = await engine.createTask(ctx: ctx, kind: TaskKind.parse(cmd['kind'] as String? ?? 'manual_review'), severity: TaskSeverity.parse(cmd['severity'] as String? ?? 'warning'), title: cmd['title'] as String, description: cmd['description'] as String);
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'taskId': t.id});
      case SmartisIntent.softDeleteEntity:
        final tr = await engine.softDeleteEntity(ctx: ctx, entityType: cmd['entityType'] as String, entityId: cmd['entityId'] as String, reason: cmd['reason'] as String);
        return SmartisExecutionResult(executed: true, intent: draft.intent, explanation: draft.explanation, output: <String, Object?>{'trashId': tr.id});
      case SmartisIntent.unsupported:
        return SmartisExecutionResult(executed: false, intent: draft.intent, explanation: draft.explanation);
    }
  }

  SmartisCommandDraft _draftCreateNode(String input, SmartisLanguage lang, String kindText, String nodeName, String? parentText, InventoryAutomationContext ctx) {
    final kind = _nodeKindAliases[kindText.toLowerCase()];
    if (kind == null) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.createNode, language: lang, input: input, explanation: 'Unknown node kind "$kindText"');
    String? parentId;
    if (parentText != null) {
      final matches = _matchNodes(parentText, ctx.nodes);
      if (matches.isEmpty) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.createNode, language: lang, input: input, explanation: 'Parent node "$parentText" not found');
      if (matches.length > 1) return SmartisCommandDraft(status: SmartisDraftStatus.needsClarification, intent: SmartisIntent.createNode, language: lang, input: input, explanation: 'Multiple parent nodes match "$parentText"', candidates: matches.map((n) => n.name).toList());
      parentId = matches.first.id;
    }
    return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.createNode, language: lang, input: input, explanation: 'Create ${kind.name} "$nodeName"', command: <String, Object?>{'name': nodeName, 'kind': kind.name, 'parentId': parentId});
  }

  SmartisCommandDraft _draftCreateItem(String input, SmartisLanguage lang, String label, String typeText, InventoryAutomationContext ctx) {
    final matches = _matchItemTypes(typeText, ctx.itemTypes);
    if (matches.isEmpty) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.createItem, language: lang, input: input, explanation: 'Item type "$typeText" not found');
    if (matches.length > 1) return SmartisCommandDraft(status: SmartisDraftStatus.needsClarification, intent: SmartisIntent.createItem, language: lang, input: input, explanation: 'Ambiguous item type "$typeText"', candidates: matches.map((t) => t.name).toList());
    return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.createItem, language: lang, input: input, explanation: 'Create item "$label" of type ${matches.first.name}', command: <String, Object?>{'typeId': matches.first.id, 'label': label, 'quantity': 1});
  }

  SmartisCommandDraft _draftPlace(String input, SmartisLanguage lang, String itemText, String nodeText, InventoryAutomationContext ctx) {
    final items = _matchItems(itemText, ctx);
    if (items.isEmpty) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.placeItem, language: lang, input: input, explanation: 'Item "$itemText" not found');
    if (items.length > 1) return SmartisCommandDraft(status: SmartisDraftStatus.needsClarification, intent: SmartisIntent.placeItem, language: lang, input: input, explanation: 'Ambiguous item "$itemText"', candidates: items.map((i) => i.label ?? i.id).toList());
    final item = items.first;
    if (ctx.placements.any((p) => p.itemId == item.id && p.isActive)) {
      return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.placeItem, language: lang, input: input, explanation: 'Item "${item.label ?? item.id}" is already placed; use move instead');
    }
    final nodes = _matchNodes(nodeText, ctx.nodes);
    if (nodes.isEmpty) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.placeItem, language: lang, input: input, explanation: 'Node "$nodeText" not found');
    if (nodes.length > 1) return SmartisCommandDraft(status: SmartisDraftStatus.needsClarification, intent: SmartisIntent.placeItem, language: lang, input: input, explanation: 'Ambiguous node "$nodeText"', candidates: nodes.map((n) => n.name).toList());
    return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.placeItem, language: lang, input: input, explanation: 'Place "${item.label ?? item.id}" into "${nodes.first.name}"', command: <String, Object?>{'itemId': item.id, 'nodeId': nodes.first.id});
  }

  SmartisCommandDraft _draftMove({required String input, required SmartisLanguage lang, required String itemText, String? sourceNodeText, required String targetNodeText, double? quantity, required InventoryAutomationContext context}) {
    final items = _matchItems(itemText, context);
    if (items.isEmpty) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.moveItem, language: lang, input: input, explanation: 'Item "$itemText" not found');
    if (items.length > 1) return SmartisCommandDraft(status: SmartisDraftStatus.needsClarification, intent: SmartisIntent.moveItem, language: lang, input: input, explanation: 'Ambiguous item "$itemText"', candidates: items.map((i) => i.label ?? i.id).toList());
    String? fromNodeId;
    if (sourceNodeText != null) {
      final src = _matchNodes(sourceNodeText, context.nodes);
      if (src.isEmpty) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.moveItem, language: lang, input: input, explanation: 'Source node "$sourceNodeText" not found');
      if (src.length > 1) return SmartisCommandDraft(status: SmartisDraftStatus.needsClarification, intent: SmartisIntent.moveItem, language: lang, input: input, explanation: 'Ambiguous source node', candidates: src.map((n) => n.name).toList());
      fromNodeId = src.first.id;
    }
    final dest = _matchNodes(targetNodeText, context.nodes);
    if (dest.isEmpty) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.moveItem, language: lang, input: input, explanation: 'Target node "$targetNodeText" not found');
    if (dest.length > 1) return SmartisCommandDraft(status: SmartisDraftStatus.needsClarification, intent: SmartisIntent.moveItem, language: lang, input: input, explanation: 'Ambiguous target node', candidates: dest.map((n) => n.name).toList());
    return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.moveItem, language: lang, input: input, explanation: 'Move "${items.first.label ?? items.first.id}" to "${dest.first.name}"', command: <String, Object?>{'itemId': items.first.id, 'fromNodeId': fromNodeId, 'toNodeId': dest.first.id, 'quantity': quantity});
  }

  SmartisCommandDraft _draftReceive(String input, SmartisLanguage lang, double qty, String itemText, String nodeText, InventoryAutomationContext ctx) {
    final items = _matchItems(itemText, ctx);
    final nodes = _matchNodes(nodeText, ctx.nodes);
    if (items.length != 1 || nodes.length != 1) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.receiveItem, language: lang, input: input, explanation: 'Could not resolve item/node');
    return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.receiveItem, language: lang, input: input, explanation: 'Receive $qty into "${nodes.first.name}"', command: <String, Object?>{'itemId': items.first.id, 'nodeId': nodes.first.id, 'quantity': qty});
  }

  SmartisCommandDraft _draftConsume(String input, SmartisLanguage lang, double qty, String itemText, String? nodeText, InventoryAutomationContext ctx) {
    final items = _matchItems(itemText, ctx);
    if (items.length != 1) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.consumeItem, language: lang, input: input, explanation: 'Could not resolve item');
    String? fromId;
    if (nodeText != null) {
      final nodes = _matchNodes(nodeText, ctx.nodes);
      if (nodes.length != 1) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.consumeItem, language: lang, input: input, explanation: 'Could not resolve node');
      fromId = nodes.first.id;
    }
    return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.consumeItem, language: lang, input: input, explanation: 'Consume $qty', command: <String, Object?>{'itemId': items.first.id, 'fromNodeId': fromId, 'quantity': qty});
  }

  SmartisCommandDraft _draftCount(String input, SmartisLanguage lang, double qty, String itemText, String nodeText, InventoryAutomationContext ctx) {
    final items = _matchItems(itemText, ctx);
    final nodes = _matchNodes(nodeText, ctx.nodes);
    if (items.length != 1 || nodes.length != 1) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.countItem, language: lang, input: input, explanation: 'Could not resolve item/node');
    return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.countItem, language: lang, input: input, explanation: 'Count $qty at "${nodes.first.name}"', command: <String, Object?>{'itemId': items.first.id, 'nodeId': nodes.first.id, 'quantity': qty, 'applyAdjustment': false});
  }

  SmartisCommandDraft _draftReserve(String input, SmartisLanguage lang, double qty, String itemText, String reason, InventoryAutomationContext ctx) {
    final items = _matchItems(itemText, ctx);
    if (items.length != 1) return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.reserveItem, language: lang, input: input, explanation: 'Could not resolve item');
    return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.reserveItem, language: lang, input: input, explanation: 'Reserve $qty for $reason', command: <String, Object?>{'itemId': items.first.id, 'quantity': qty, 'reason': reason});
  }

  SmartisCommandDraft _draftAssignCode(String input, SmartisLanguage lang, String codeVal, String targetText, InventoryAutomationContext ctx) {
    final items = _matchItems(targetText, ctx);
    if (items.length == 1) return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.assignCode, language: lang, input: input, explanation: 'Assign code $codeVal', command: <String, Object?>{'value': codeVal, 'kind': 'qr', 'target': <String, Object?>{'kind': 'item', 'id': items.first.id}});
    final nodes = _matchNodes(targetText, ctx.nodes);
    if (nodes.length == 1) return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.assignCode, language: lang, input: input, explanation: 'Assign code $codeVal', command: <String, Object?>{'value': codeVal, 'kind': 'qr', 'target': <String, Object?>{'kind': 'node', 'id': nodes.first.id}});
    return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.assignCode, language: lang, input: input, explanation: 'Target not found');
  }

  SmartisCommandDraft _draftSoftDelete(String input, SmartisLanguage lang, String targetText, String reason, InventoryAutomationContext ctx) {
    final items = _matchItems(targetText, ctx);
    if (items.length == 1) return SmartisCommandDraft(status: SmartisDraftStatus.ready, intent: SmartisIntent.softDeleteEntity, language: lang, input: input, explanation: 'Soft-delete item', command: <String, Object?>{'entityType': 'item', 'entityId': items.first.id, 'reason': reason});
    return SmartisCommandDraft(status: SmartisDraftStatus.invalid, intent: SmartisIntent.softDeleteEntity, language: lang, input: input, explanation: 'Target not found');
  }

  List<StorageNode> _matchNodes(String query, List<StorageNode> nodes) {
    final q = query.trim().toLowerCase();
    final exact = nodes.where((n) => n.name.toLowerCase() == q || n.id.toLowerCase() == q).toList();
    return exact.isNotEmpty ? exact : nodes.where((n) => n.name.toLowerCase().contains(q)).toList();
  }

  List<ItemType> _matchItemTypes(String query, List<ItemType> types) {
    final q = query.trim().toLowerCase();
    final exact = types.where((t) => t.name.toLowerCase() == q || t.sku.toLowerCase() == q || t.id.toLowerCase() == q).toList();
    return exact.isNotEmpty ? exact : types.where((t) => t.name.toLowerCase().contains(q) || t.sku.toLowerCase().contains(q)).toList();
  }

  List<Item> _matchItems(String query, InventoryAutomationContext ctx) {
    final q = query.trim().toLowerCase();
    final typeById = <String, ItemType>{for (final t in ctx.itemTypes) t.id: t};
    final exact = ctx.items.where((i) => (i.label?.toLowerCase() == q) || i.id.toLowerCase() == q || (typeById[i.typeId]?.name.toLowerCase() == q) || (typeById[i.typeId]?.sku.toLowerCase() == q)).toList();
    return exact.isNotEmpty ? exact : ctx.items.where((i) => (i.label?.toLowerCase().contains(q) ?? false) || (typeById[i.typeId]?.name.toLowerCase().contains(q) ?? false)).toList();
  }
}
