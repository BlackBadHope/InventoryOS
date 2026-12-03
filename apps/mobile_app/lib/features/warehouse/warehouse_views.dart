import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_core/inventory_core.dart';

import '../../app/l10n/app_strings.dart';
import '../../core/platform/ocr_service.dart';
import '../../core/platform/scanner_service.dart';
import '../../state/inventory_controller.dart';
import '../../state/preferences_provider.dart';
import '../shared/qr_code_sheet.dart';
import '../shared/ui_feedback.dart';

class WarehouseHierarchyTab extends ConsumerStatefulWidget {
  const WarehouseHierarchyTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  ConsumerState<WarehouseHierarchyTab> createState() =>
      _WarehouseHierarchyTabState();
}

class _WarehouseHierarchyTabState extends ConsumerState<WarehouseHierarchyTab> {
  String? _currentNodeId;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final snap = widget.snapshot;

    if (_currentNodeId != null &&
        (!snap.nodeById.containsKey(_currentNodeId) ||
            snap.nodeById[_currentNodeId]!.deleted)) {
      _currentNodeId = null;
    }

    final breadcrumbs = snap.breadcrumbFor(_currentNodeId);
    final children = snap.childNodesOf(_currentNodeId);
    final placementsHere = _currentNodeId == null
        ? const <CurrentInventoryRow>[]
        : snap.currentInventory
            .where((r) => r.node.id == _currentNodeId)
            .toList(growable: false);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  ActionChip(
                    key: const Key('breadcrumb_root'),
                    avatar: const Icon(Icons.warehouse_rounded, size: 16),
                    label: Text(s.rootNodes),
                    onPressed: () => setState(() => _currentNodeId = null),
                  ),
                  for (final node in breadcrumbs) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 4),
                      child: Icon(Icons.chevron_right_rounded, size: 18),
                    ),
                    ActionChip(
                      key: Key('breadcrumb_${node.id}'),
                      label: Text(node.name),
                      onPressed: () => setState(() => _currentNodeId = node.id),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Text(
              _currentNodeId == null ? s.rootNodes : s.childNodes,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Spacer(),
            FilledButton.icon(
              key: const Key('add_node_button'),
              onPressed: () => _showCreateNodeDialog(context, s),
              icon: const Icon(Icons.add_rounded),
              label: Text(s.addNode),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (children.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(s.emptyState),
            ),
          )
        else
          for (final node in children)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _NodeTile(
                snapshot: snap,
                node: node,
                onOpen: () => setState(() => _currentNodeId = node.id),
              ),
            ),
        if (_currentNodeId != null) ...[
          const SizedBox(height: 16),
          Text(s.placementsHere, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          if (placementsHere.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Text(s.emptyState),
              ),
            )
          else
            for (final row in placementsHere)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Card(
                  child: ListTile(
                    leading: const Icon(Icons.inventory_2_rounded),
                    title: Text(snap.displayNameForItem(row.item)),
                    subtitle: Text(
                      '${row.itemType.sku} · ${s.availableQty}: ${formatQty(row.availableQuantity)} · ${s.reservedQty}: ${formatQty(row.reservedQuantity)}',
                    ),
                    trailing: Text(
                      '${formatQty(row.placement.quantity)} ${s.localizeUnit(row.itemType.unit)}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ),
              ),
        ],
      ],
    );
  }

  Future<void> _showCreateNodeDialog(BuildContext context, AppStrings s) async {
    final nameCtrl = TextEditingController();
    final codeCtrl = TextEditingController();
    NodeKind kind = _currentNodeId == null ? NodeKind.warehouse : NodeKind.shelf;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.addNode),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: const Key('create_node_name_input'),
                  controller: nameCtrl,
                  decoration: InputDecoration(labelText: s.nodeNameLabel),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<NodeKind>(
                  key: const Key('create_node_kind_dropdown'),
                  initialValue: kind,
                  decoration: InputDecoration(labelText: s.nodeKindLabel),
                  items: [
                    for (final k in NodeKind.values)
                      DropdownMenuItem(
                        value: k,
                        child: Text(s.nodeKindName(k.name)),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => kind = v);
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('create_node_code_input'),
                  controller: codeCtrl,
                  decoration: InputDecoration(labelText: s.nodeCodeLabel),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(s.cancel),
            ),
            FilledButton(
              key: const Key('create_node_confirm'),
              onPressed: () async {
                final name = nameCtrl.text.trim();
                if (name.isEmpty) return;
                Navigator.of(ctx).pop();
                try {
                  await ref.read(inventoryControllerProvider.notifier).createNode(
                        name: name,
                        kind: kind,
                        parentId: _currentNodeId,
                        assignCodeValue: codeCtrl.text.trim().isEmpty
                            ? null
                            : codeCtrl.text.trim(),
                      );
                  if (context.mounted) {
                    showFeedbackSnack(context, '${s.create}: $name');
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              child: Text(s.create),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    codeCtrl.dispose();
  }
}

class _NodeTile extends ConsumerWidget {
  const _NodeTile({
    required this.snapshot,
    required this.node,
    required this.onOpen,
  });

  final InventorySnapshot snapshot;
  final StorageNode node;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final codes = snapshot.activeCodesFor(ObjectCodeTargetKind.node, node.id);
    final childCount = snapshot.childNodesOf(node.id).length;

    return Card(
      key: Key('node_card_${node.id}'),
      child: ListTile(
        leading: const Icon(Icons.folder_copy_rounded),
        title: Text(node.name),
        subtitle: Text(
          '${s.nodeKindName(node.kind.name)} · $childCount ${s.childNodes.toLowerCase()}${codes.isNotEmpty ? ' · QR: ${codes.first.value}' : ''}',
        ),
        onTap: onOpen,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (codes.isNotEmpty)
              IconButton(
                tooltip: codes.first.value,
                icon: const Icon(Icons.qr_code_rounded),
                onPressed: () {
                  final activeCode = codes.first;
                  showModalBottomSheet<void>(
                    context: context,
                    builder: (_) => QrCodeSheet(
                      codeValue: activeCode.value,
                      title: node.name,
                      subtitle: s.nodeKindName(node.kind.name),
                      closeLabel: s.close,
                      revokeLabel: s.revokeCode,
                      onRevoke: () async {
                        Navigator.of(context).pop();
                        try {
                          await ref
                              .read(inventoryControllerProvider.notifier)
                              .revokeCode(
                                codeId: activeCode.id,
                                reason: 'Revoked from Hierarchy',
                              );
                          if (context.mounted) {
                            showFeedbackSnack(context, s.revokeCode);
                          }
                        } catch (e) {
                          if (context.mounted) {
                            showFeedbackSnack(context, formatErrorMessage(e),
                                isError: true);
                          }
                        }
                      },
                    ),
                  );
                },
              ),
            IconButton(
              tooltip: s.moveToTrash,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () async {
                try {
                  await ref
                      .read(inventoryControllerProvider.notifier)
                      .softDeleteEntity(
                        entityType: 'node',
                        entityId: node.id,
                        reason: 'Node moved to trash',
                      );
                  if (context.mounted) {
                    showFeedbackSnack(context, '${s.moveToTrash}: ${node.name}');
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
            ),
            const Icon(Icons.chevron_right_rounded),
          ],
        ),
      ),
    );
  }
}

class WarehouseScannerTab extends ConsumerStatefulWidget {
  const WarehouseScannerTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  ConsumerState<WarehouseScannerTab> createState() => _WarehouseScannerTabState();
}

class _WarehouseScannerTabState extends ConsumerState<WarehouseScannerTab> {
  CodeResolution? _lastResolution;
  String? _lastScannedRaw;
  String? _scanError;
  String? _ocrText;

  Future<void> _handleScan(ScanPayload payload) async {
    setState(() {
      _lastScannedRaw = payload.rawCode;
      _scanError = null;
      _lastResolution = null;
    });
    try {
      final res = await ref
          .read(inventoryControllerProvider.notifier)
          .resolveCode(payload.rawCode);
      if (mounted) {
        setState(() => _lastResolution = res);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _scanError = formatErrorMessage(e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final snap = widget.snapshot;
    final activeCodes = snap.codes
        .where((c) => c.status == ObjectCodeStatus.active)
        .toList(growable: false);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(s.scanCta, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 10),
                PlatformScannerView(
                  onCodeScanned: _handleScan,
                  manualHint: s.manualScanHint,
                  resolveLabel: s.resolveCode,
                  desktopNotice: s.desktopScannerNote,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('scanner_assign_code_button'),
                        onPressed: () => _showAssignCodeDialog(
                          context,
                          s,
                          snap,
                          initialCode: _lastScannedRaw,
                        ),
                        icon: const Icon(Icons.qr_code_2_rounded),
                        label: Text(s.assignCode),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('scanner_ocr_button'),
                        onPressed: () async {
                          final res = await OcrCaptureService().captureAndRecognize();
                          if (res == null || !context.mounted) return;
                          if (res.usedDesktopFallback) {
                            showFeedbackSnack(context, s.ocrDesktopFallback);
                          }
                          setState(() => _ocrText = res.recognizedText.isNotEmpty
                              ? res.recognizedText
                              : (res.imagePath ?? ''));
                        },
                        icon: const Icon(Icons.document_scanner_rounded),
                        label: Text(s.ocrCapture),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (_ocrText != null && _ocrText!.isNotEmpty) ...[
          const SizedBox(height: 10),
          Card(
            child: ListTile(
              leading: const Icon(Icons.text_snippet_rounded),
              title: Text(s.ocrCapture),
              subtitle: Text(_ocrText!),
            ),
          ),
        ],
        if (_lastResolution != null) ...[
          const SizedBox(height: 12),
          Card(
            key: const Key('scan_result_card'),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.check_circle_rounded, color: Colors.green),
                      const SizedBox(width: 8),
                      Text(s.scanMatched,
                          style: Theme.of(context).textTheme.titleMedium),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text('Code: ${_lastResolution!.code.value} (${_lastResolution!.code.kind.name})'),
                  if (_lastResolution!.node != null)
                    Text(
                      'Node: ${_lastResolution!.node!.name} (${s.nodeKindName(_lastResolution!.node!.kind.name)})',
                    ),
                  if (_lastResolution!.item != null)
                    Text(
                      'Item: ${snap.displayNameForItem(_lastResolution!.item!)} (qty ${formatQty(_lastResolution!.item!.quantity)})',
                    ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        key: const Key('scan_result_show_qr'),
                        onPressed: () {
                          final code = _lastResolution!.code;
                          showModalBottomSheet<void>(
                            context: context,
                            builder: (_) => QrCodeSheet(
                              codeValue: code.value,
                              title: _lastResolution!.node?.name ??
                                  (_lastResolution!.item != null
                                      ? snap.displayNameForItem(_lastResolution!.item!)
                                      : code.target.id),
                              subtitle: '${code.target.kind.name}: ${code.target.id}',
                              closeLabel: s.close,
                              revokeLabel: s.revokeCode,
                              onRevoke: () async {
                                Navigator.of(context).pop();
                                await _revokeCode(context, s, code.id);
                              },
                            ),
                          );
                        },
                        icon: const Icon(Icons.qr_code_rounded),
                        label: const Text('QR'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonalIcon(
                        key: const Key('scan_result_revoke_button'),
                        onPressed: () =>
                            _revokeCode(context, s, _lastResolution!.code.id),
                        icon: const Icon(Icons.link_off_rounded),
                        label: Text(s.revokeCode),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
        if (_scanError != null) ...[
          const SizedBox(height: 12),
          Card(
            key: const Key('scan_error_card'),
            child: ListTile(
              leading: Icon(Icons.help_outline_rounded,
                  color: Theme.of(context).colorScheme.error),
              title: Text(s.scanNotFound),
              subtitle: Text(_scanError!),
              trailing: FilledButton.tonal(
                onPressed: () => _showAssignCodeDialog(
                  context,
                  s,
                  snap,
                  initialCode: _lastScannedRaw,
                ),
                child: Text(s.assignCode),
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        Text('${s.assignCode} (${activeCodes.length})',
            style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        for (final code in activeCodes)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Card(
              child: ListTile(
                leading: const Icon(Icons.qr_code_rounded),
                title: Text(code.value),
                subtitle: Text('${code.target.kind.name} · ${code.target.id}'),
                trailing: IconButton(
                  key: Key('revoke_code_${code.value}'),
                  tooltip: s.revokeCode,
                  icon: const Icon(Icons.link_off_rounded),
                  onPressed: () => _revokeCode(context, s, code.id),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _revokeCode(
    BuildContext context,
    AppStrings s,
    String codeId,
  ) async {
    try {
      await ref.read(inventoryControllerProvider.notifier).revokeCode(
            codeId: codeId,
            reason: 'Revoked by operator',
          );
      if (mounted) {
        setState(() => _lastResolution = null);
      }
      if (context.mounted) {
        showFeedbackSnack(context, s.revokeCode);
      }
    } catch (e) {
      if (context.mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _showAssignCodeDialog(
    BuildContext context,
    AppStrings s,
    InventorySnapshot snap, {
    String? initialCode,
  }) async {
    final activeNodes = snap.nodes.where((n) => !n.deleted).toList();
    final activeItems = snap.items.where((i) => !i.deleted).toList();
    if (activeNodes.isEmpty && activeItems.isEmpty) {
      showFeedbackSnack(context, s.emptyState, isError: true);
      return;
    }

    final codeCtrl = TextEditingController(text: initialCode ?? '');
    ObjectCodeTargetKind targetKind = activeItems.isNotEmpty
        ? ObjectCodeTargetKind.item
        : ObjectCodeTargetKind.node;
    String targetId = targetKind == ObjectCodeTargetKind.item
        ? activeItems.first.id
        : activeNodes.first.id;
    ObjectCodeKind codeKind = ObjectCodeKind.qr;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final targetOptions = targetKind == ObjectCodeTargetKind.item
              ? [
                  for (final i in activeItems)
                    DropdownMenuItem(
                      value: i.id,
                      child: Text(snap.displayNameForItem(i)),
                    ),
                ]
              : [
                  for (final n in activeNodes)
                    DropdownMenuItem(value: n.id, child: Text(n.name)),
                ];
          return AlertDialog(
            title: Text(s.assignCode),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    key: const Key('assign_code_value_input'),
                    controller: codeCtrl,
                    decoration: InputDecoration(labelText: s.manualScanHint),
                  ),
                  const SizedBox(height: 10),
                  SegmentedButton<ObjectCodeTargetKind>(
                    segments: [
                      if (activeItems.isNotEmpty)
                        ButtonSegment(
                          value: ObjectCodeTargetKind.item,
                          label: Text(s.itemLabel),
                        ),
                      if (activeNodes.isNotEmpty)
                        ButtonSegment(
                          value: ObjectCodeTargetKind.node,
                          label: Text(s.targetNodeLabel),
                        ),
                    ],
                    selected: {targetKind},
                    onSelectionChanged: (sel) {
                      setDialogState(() {
                        targetKind = sel.first;
                        targetId = targetKind == ObjectCodeTargetKind.item
                            ? activeItems.first.id
                            : activeNodes.first.id;
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    key: const Key('assign_code_target_dropdown'),
                    initialValue: targetId,
                    items: targetOptions,
                    onChanged: (v) {
                      if (v != null) setDialogState(() => targetId = v);
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<ObjectCodeKind>(
                    initialValue: codeKind,
                    items: [
                      for (final k in ObjectCodeKind.values)
                        DropdownMenuItem(value: k, child: Text(k.name.toUpperCase())),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => codeKind = v);
                    },
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(s.cancel),
              ),
              FilledButton(
                key: const Key('assign_code_confirm'),
                onPressed: () async {
                  final val = codeCtrl.text.trim();
                  if (val.isEmpty) return;
                  Navigator.of(ctx).pop();
                  try {
                    await ref.read(inventoryControllerProvider.notifier).assignCode(
                          value: val,
                          kind: codeKind,
                          target: ObjectCodeTarget(kind: targetKind, id: targetId),
                        );
                    if (context.mounted) {
                      showFeedbackSnack(context, '${s.assignCode}: $val');
                    }
                  } catch (e) {
                    if (context.mounted) {
                      showFeedbackSnack(context, formatErrorMessage(e),
                          isError: true);
                    }
                  }
                },
                child: Text(s.save),
              ),
            ],
          );
        },
      ),
    );
    codeCtrl.dispose();
  }
}

class WarehouseOperationsTab extends ConsumerWidget {
  const WarehouseOperationsTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);

    final ops = [
      (
        key: const Key('op_btn_receive'),
        label: s.opReceive,
        icon: Icons.call_received_rounded,
        onTap: () => _showReceiveSheet(context, ref, s, snapshot),
      ),
      (
        key: const Key('op_btn_place'),
        label: s.opPlace,
        icon: Icons.input_rounded,
        onTap: () => _showPlaceOpSheet(context, ref, s, snapshot),
      ),
      (
        key: const Key('op_btn_move'),
        label: s.opMove,
        icon: Icons.drive_file_move_rounded,
        onTap: () => _showMoveSplitSheet(context, ref, s, snapshot, isSplit: false),
      ),
      (
        key: const Key('op_btn_split'),
        label: s.opSplit,
        icon: Icons.call_split_rounded,
        onTap: () => _showMoveSplitSheet(context, ref, s, snapshot, isSplit: true),
      ),
      (
        key: const Key('op_btn_reserve'),
        label: s.opReserve,
        icon: Icons.lock_clock_rounded,
        onTap: () => _showReserveSheet(context, ref, s, snapshot),
      ),
      (
        key: const Key('op_btn_release'),
        label: s.opRelease,
        icon: Icons.lock_open_rounded,
        onTap: () => _showReservationActionSheet(
          context,
          ref,
          s,
          snapshot,
          fulfill: false,
        ),
      ),
      (
        key: const Key('op_btn_fulfill'),
        label: s.opFulfill,
        icon: Icons.local_shipping_rounded,
        onTap: () => _showReservationActionSheet(
          context,
          ref,
          s,
          snapshot,
          fulfill: true,
        ),
      ),
      (
        key: const Key('op_btn_consume'),
        label: s.opConsume,
        icon: Icons.remove_circle_outline_rounded,
        onTap: () => _showConsumeSheet(context, ref, s, snapshot),
      ),
      (
        key: const Key('op_btn_count'),
        label: s.opCount,
        icon: Icons.fact_check_rounded,
        onTap: () => _showCountSheet(context, ref, s, snapshot),
      ),
    ];

    return GridView.count(
      padding: const EdgeInsets.all(16),
      crossAxisCount: MediaQuery.sizeOf(context).width >= 720 ? 3 : 2,
      crossAxisSpacing: 12,
      mainAxisSpacing: 12,
      childAspectRatio: 1.55,
      children: [
        for (final op in ops)
          Card(
            child: InkWell(
              key: op.key,
              borderRadius: BorderRadius.circular(14),
              onTap: op.onTap,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(op.icon,
                        size: 30, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(height: 8),
                    Text(
                      op.label,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _showReceiveSheet(
    BuildContext context,
    WidgetRef ref,
    AppStrings s,
    InventorySnapshot snap,
  ) async {
    final nodes = snap.nodes.where((n) => !n.deleted).toList();
    if (nodes.isEmpty) {
      showFeedbackSnack(context, s.emptyState, isError: true);
      return;
    }
    final activeItems = snap.items.where((i) => !i.deleted).toList();
    final currency = ref.read(currencyProvider);
    bool createNew = activeItems.isEmpty;
    String? selectedItemId = activeItems.isNotEmpty ? activeItems.first.id : null;
    String selectedNodeId = nodes.first.id;
    final nameCtrl = TextEditingController();
    final skuCtrl = TextEditingController();
    final qtyCtrl = TextEditingController(text: '10');
    final priceCtrl = TextEditingController(text: '100');
    final noteCtrl = TextEditingController(text: 'Goods received');

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.opReceive),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (activeItems.isNotEmpty)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.create),
                    value: createNew,
                    onChanged: (v) => setDialogState(() => createNew = v),
                  ),
                if (createNew) ...[
                  TextField(
                    key: const Key('receive_name_input'),
                    controller: nameCtrl,
                    decoration: InputDecoration(labelText: s.itemLabel),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('receive_sku_input'),
                    controller: skuCtrl,
                    decoration: InputDecoration(labelText: s.skuLabel),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('receive_price_input'),
                    controller: priceCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: '${s.unitPriceLabel} (${currency.code})',
                    ),
                  ),
                ] else
                  DropdownButtonFormField<String>(
                    key: const Key('receive_existing_item_dropdown'),
                    initialValue: selectedItemId,
                    decoration: InputDecoration(labelText: s.itemLabel),
                    items: [
                      for (final i in activeItems)
                        DropdownMenuItem(
                          value: i.id,
                          child: Text(snap.displayNameForItem(i)),
                        ),
                    ],
                    onChanged: (v) => setDialogState(() => selectedItemId = v),
                  ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  key: const Key('receive_node_dropdown'),
                  initialValue: selectedNodeId,
                  decoration: InputDecoration(labelText: s.targetNodeLabel),
                  items: [
                    for (final n in nodes)
                      DropdownMenuItem(value: n.id, child: Text(n.name)),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => selectedNodeId = v);
                  },
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('receive_qty_input'),
                  controller: qtyCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: s.quantityLabel),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: noteCtrl,
                  decoration: InputDecoration(labelText: s.noteLabel),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(s.cancel),
            ),
            FilledButton(
              key: const Key('receive_confirm_button'),
              onPressed: () async {
                final qty = double.tryParse(qtyCtrl.text.trim());
                if (qty == null || qty <= 0) return;
                final priceMajor = double.tryParse(priceCtrl.text.trim());
                final priceMinor =
                    priceMajor != null ? (priceMajor * 100).round() : null;
                Navigator.of(ctx).pop();
                try {
                  await ref
                      .read(inventoryControllerProvider.notifier)
                      .receiveNewOrExistingStock(
                        existingItemId: createNew ? null : selectedItemId,
                        name: createNew ? nameCtrl.text.trim() : null,
                        sku: createNew ? skuCtrl.text.trim() : null,
                        nodeId: selectedNodeId,
                        quantity: qty,
                        defaultPriceMinor: createNew ? priceMinor : null,
                        currency: currency.code,
                        reason: noteCtrl.text.trim(),
                      );
                  if (context.mounted) {
                    showFeedbackSnack(context, '${s.opReceive}: +${formatQty(qty)}');
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              child: Text(s.apply),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    skuCtrl.dispose();
    qtyCtrl.dispose();
    priceCtrl.dispose();
    noteCtrl.dispose();
  }

  Future<void> _showPlaceOpSheet(
    BuildContext context,
    WidgetRef ref,
    AppStrings s,
    InventorySnapshot snap,
  ) async {
    final bucket = snap.bucketItems;
    final nodes = snap.nodes.where((n) => !n.deleted).toList();
    if (bucket.isEmpty || nodes.isEmpty) {
      showFeedbackSnack(context, s.emptyState, isError: true);
      return;
    }
    String itemId = bucket.first.id;
    String nodeId = nodes.first.id;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.opPlace),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: itemId,
                decoration: InputDecoration(labelText: s.itemLabel),
                items: [
                  for (final i in bucket)
                    DropdownMenuItem(
                        value: i.id, child: Text(snap.displayNameForItem(i))),
                ],
                onChanged: (v) {
                  if (v != null) setDialogState(() => itemId = v);
                },
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: nodeId,
                decoration: InputDecoration(labelText: s.targetNodeLabel),
                items: [
                  for (final n in nodes)
                    DropdownMenuItem(value: n.id, child: Text(n.name)),
                ],
                onChanged: (v) {
                  if (v != null) setDialogState(() => nodeId = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                Navigator.of(ctx).pop();
                try {
                  await ref.read(inventoryControllerProvider.notifier).placeItem(
                        itemId: itemId,
                        nodeId: nodeId,
                        reason: 'Placed via Warehouse Operations',
                      );
                  if (context.mounted) showFeedbackSnack(context, s.opPlace);
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              child: Text(s.apply),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showMoveSplitSheet(
    BuildContext context,
    WidgetRef ref,
    AppStrings s,
    InventorySnapshot snap, {
    required bool isSplit,
  }) async {
    final rows = snap.currentInventory;
    final nodes = snap.nodes.where((n) => !n.deleted).toList();
    if (rows.isEmpty || nodes.length < 2) {
      showFeedbackSnack(context, s.emptyState, isError: true);
      return;
    }
    CurrentInventoryRow selectedRow = rows.first;
    String toNodeId =
        nodes.firstWhere((n) => n.id != selectedRow.node.id, orElse: () => nodes.first).id;
    final qtyCtrl = TextEditingController(
      text: isSplit
          ? formatQty((selectedRow.availableQuantity / 2).clamp(1, selectedRow.availableQuantity))
          : formatQty(selectedRow.availableQuantity),
    );

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(isSplit ? s.opSplit : s.opMove),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                key: const Key('move_source_dropdown'),
                initialValue: selectedRow.placement.id,
                decoration: InputDecoration(labelText: s.sourceNodeLabel),
                items: [
                  for (final r in rows)
                    DropdownMenuItem(
                      value: r.placement.id,
                      child: Text(
                        '${snap.displayNameForItem(r.item)} @ ${r.node.name} (${formatQty(r.availableQuantity)})',
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  final found = rows.firstWhere((r) => r.placement.id == v);
                  setDialogState(() {
                    selectedRow = found;
                    if (toNodeId == found.node.id) {
                      toNodeId = nodes
                          .firstWhere((n) => n.id != found.node.id,
                              orElse: () => nodes.first)
                          .id;
                    }
                    qtyCtrl.text = isSplit
                        ? formatQty((found.availableQuantity / 2)
                            .clamp(1, found.availableQuantity))
                        : formatQty(found.availableQuantity);
                  });
                },
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                key: const Key('move_target_dropdown'),
                initialValue: toNodeId,
                decoration: InputDecoration(labelText: s.targetNodeLabel),
                items: [
                  for (final n in nodes)
                    if (n.id != selectedRow.node.id)
                      DropdownMenuItem(value: n.id, child: Text(n.name)),
                ],
                onChanged: (v) {
                  if (v != null) setDialogState(() => toNodeId = v);
                },
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('move_qty_input'),
                controller: qtyCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: s.quantityLabel),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              key: const Key('move_confirm_button'),
              onPressed: () async {
                final qty = double.tryParse(qtyCtrl.text.trim());
                if (qty == null || qty <= 0) return;
                Navigator.of(ctx).pop();
                try {
                  await ref
                      .read(inventoryControllerProvider.notifier)
                      .moveOrSplitItem(
                        itemId: selectedRow.item.id,
                        fromNodeId: selectedRow.node.id,
                        toNodeId: toNodeId,
                        quantity: qty,
                        reason: isSplit ? 'Split placement' : 'Move placement',
                      );
                  if (context.mounted) {
                    showFeedbackSnack(context, isSplit ? s.opSplit : s.opMove);
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              child: Text(s.apply),
            ),
          ],
        ),
      ),
    );
    qtyCtrl.dispose();
  }

  Future<void> _showReserveSheet(
    BuildContext context,
    WidgetRef ref,
    AppStrings s,
    InventorySnapshot snap,
  ) async {
    final rows =
        snap.currentInventory.where((r) => r.availableQuantity > 0).toList();
    if (rows.isEmpty) {
      showFeedbackSnack(context, s.emptyState, isError: true);
      return;
    }
    CurrentInventoryRow selectedRow = rows.first;
    final qtyCtrl = TextEditingController(text: '1');
    final reasonCtrl = TextEditingController(text: 'Order reservation');

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.opReserve),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: selectedRow.placement.id,
                items: [
                  for (final r in rows)
                    DropdownMenuItem(
                      value: r.placement.id,
                      child: Text(
                        '${snap.displayNameForItem(r.item)} @ ${r.node.name} (${formatQty(r.availableQuantity)})',
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setDialogState(
                    () => selectedRow = rows.firstWhere((r) => r.placement.id == v),
                  );
                },
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('reserve_qty_input'),
                controller: qtyCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: s.quantityLabel),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: reasonCtrl,
                decoration: InputDecoration(labelText: s.noteLabel),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              key: const Key('reserve_confirm_button'),
              onPressed: () async {
                final qty = double.tryParse(qtyCtrl.text.trim());
                if (qty == null || qty <= 0) return;
                Navigator.of(ctx).pop();
                try {
                  await ref.read(inventoryControllerProvider.notifier).reserveItem(
                        itemId: selectedRow.item.id,
                        fromNodeId: selectedRow.node.id,
                        quantity: qty,
                        reason: reasonCtrl.text.trim(),
                      );
                  if (context.mounted) showFeedbackSnack(context, s.opReserve);
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              child: Text(s.apply),
            ),
          ],
        ),
      ),
    );
    qtyCtrl.dispose();
    reasonCtrl.dispose();
  }

  Future<void> _showReservationActionSheet(
    BuildContext context,
    WidgetRef ref,
    AppStrings s,
    InventorySnapshot snap, {
    required bool fulfill,
  }) async {
    final active = snap.reservations
        .where((r) => r.status == ReservationStatus.active)
        .toList();
    if (active.isEmpty) {
      showFeedbackSnack(context, s.emptyState, isError: true);
      return;
    }
    String resId = active.first.id;
    final reasonCtrl = TextEditingController(
      text: fulfill ? 'Fulfilled for dispatch' : 'Released by operator',
    );

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(fulfill ? s.opFulfill : s.opRelease),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: resId,
                decoration: InputDecoration(labelText: s.reservationLabel),
                items: [
                  for (final r in active)
                    DropdownMenuItem(
                      value: r.id,
                      child: Text(
                        '${snap.itemById[r.itemId]?.label ?? r.itemId} · qty ${formatQty(r.quantity)}',
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) setDialogState(() => resId = v);
                },
              ),
              const SizedBox(height: 8),
              TextField(
                controller: reasonCtrl,
                decoration: InputDecoration(labelText: s.noteLabel),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              key: Key(fulfill ? 'fulfill_confirm_button' : 'release_confirm_button'),
              onPressed: () async {
                Navigator.of(ctx).pop();
                try {
                  if (fulfill) {
                    await ref
                        .read(inventoryControllerProvider.notifier)
                        .fulfillReservation(
                          reservationId: resId,
                          reason: reasonCtrl.text.trim(),
                        );
                  } else {
                    await ref
                        .read(inventoryControllerProvider.notifier)
                        .releaseReservation(
                          reservationId: resId,
                          reason: reasonCtrl.text.trim(),
                        );
                  }
                  if (context.mounted) {
                    showFeedbackSnack(context, fulfill ? s.opFulfill : s.opRelease);
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              child: Text(s.apply),
            ),
          ],
        ),
      ),
    );
    reasonCtrl.dispose();
  }

  Future<void> _showConsumeSheet(
    BuildContext context,
    WidgetRef ref,
    AppStrings s,
    InventorySnapshot snap,
  ) async {
    final rows =
        snap.currentInventory.where((r) => r.availableQuantity > 0).toList();
    if (rows.isEmpty) {
      showFeedbackSnack(context, s.emptyState, isError: true);
      return;
    }
    CurrentInventoryRow selectedRow = rows.first;
    final qtyCtrl = TextEditingController(text: '1');
    final reasonCtrl = TextEditingController(text: 'Consumed in operations');

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.opConsume),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: selectedRow.placement.id,
                items: [
                  for (final r in rows)
                    DropdownMenuItem(
                      value: r.placement.id,
                      child: Text(
                        '${snap.displayNameForItem(r.item)} @ ${r.node.name} (${formatQty(r.availableQuantity)})',
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setDialogState(
                    () => selectedRow = rows.firstWhere((r) => r.placement.id == v),
                  );
                },
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('consume_qty_input'),
                controller: qtyCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: s.quantityLabel),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: reasonCtrl,
                decoration: InputDecoration(labelText: s.noteLabel),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              key: const Key('consume_confirm_button'),
              onPressed: () async {
                final qty = double.tryParse(qtyCtrl.text.trim());
                if (qty == null || qty <= 0) return;
                Navigator.of(ctx).pop();
                try {
                  await ref.read(inventoryControllerProvider.notifier).consumeItem(
                        itemId: selectedRow.item.id,
                        fromNodeId: selectedRow.node.id,
                        quantity: qty,
                        reason: reasonCtrl.text.trim(),
                      );
                  if (context.mounted) showFeedbackSnack(context, s.opConsume);
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              child: Text(s.apply),
            ),
          ],
        ),
      ),
    );
    qtyCtrl.dispose();
    reasonCtrl.dispose();
  }

  Future<void> _showCountSheet(
    BuildContext context,
    WidgetRef ref,
    AppStrings s,
    InventorySnapshot snap,
  ) async {
    final rows = snap.currentInventory;
    if (rows.isEmpty) {
      showFeedbackSnack(context, s.emptyState, isError: true);
      return;
    }
    CurrentInventoryRow selectedRow = rows.first;
    final countedCtrl = TextEditingController(
      text: formatQty(selectedRow.placement.quantity),
    );
    final reasonCtrl = TextEditingController(text: 'Cycle count');

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.opCount),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: selectedRow.placement.id,
                items: [
                  for (final r in rows)
                    DropdownMenuItem(
                      value: r.placement.id,
                      child: Text(
                        '${snap.displayNameForItem(r.item)} @ ${r.node.name} (${s.expectedLabel}: ${formatQty(r.placement.quantity)})',
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  final found = rows.firstWhere((r) => r.placement.id == v);
                  setDialogState(() {
                    selectedRow = found;
                    countedCtrl.text = formatQty(found.placement.quantity);
                  });
                },
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('count_qty_input'),
                controller: countedCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: s.countedLabel),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: reasonCtrl,
                decoration: InputDecoration(labelText: s.noteLabel),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              key: const Key('count_confirm_button'),
              onPressed: () async {
                final counted = double.tryParse(countedCtrl.text.trim());
                if (counted == null || counted < 0) return;
                Navigator.of(ctx).pop();
                try {
                  final res = await ref
                      .read(inventoryControllerProvider.notifier)
                      .countItem(
                        itemId: selectedRow.item.id,
                        nodeId: selectedRow.node.id,
                        countedQuantity: counted,
                        reason: reasonCtrl.text.trim(),
                      );
                  if (context.mounted) {
                    showFeedbackSnack(
                      context,
                      '${s.opCount}: delta ${formatQty(res.delta)}${res.discrepancyTask != null ? ' -> Task created' : ''}',
                    );
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              child: Text(s.apply),
            ),
          ],
        ),
      ),
    );
    countedCtrl.dispose();
    reasonCtrl.dispose();
  }
}

class WarehouseStockTab extends ConsumerWidget {
  const WarehouseStockTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final currency = ref.watch(currencyProvider);
    final rows = snapshot.currentInventory;
    final activeRes = snapshot.reservations
        .where((r) => r.status == ReservationStatus.active)
        .toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('${s.navStock} (${rows.length})',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (rows.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(s.emptyState),
            ),
          )
        else
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: ListTile(
                  leading: const Icon(Icons.inventory_2_rounded),
                  title: Text(snapshot.displayNameForItem(row.item)),
                  subtitle: Text(
                    '${row.path.map((n) => n.name).join(' / ')} · ${s.availableQty}: ${formatQty(row.availableQuantity)} · ${s.reservedQty}: ${formatQty(row.reservedQuantity)}',
                  ),
                  trailing: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '${formatQty(row.placement.quantity)} ${s.localizeUnit(row.itemType.unit)}',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      if (row.itemType.defaultPriceMinor != null)
                        Text(
                          currency.formatMinor(row.itemType.defaultPriceMinor!),
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                    ],
                  ),
                ),
              ),
            ),
        const SizedBox(height: 16),
        Text('${s.reservationLabel} (${activeRes.length})',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (activeRes.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(s.emptyState),
            ),
          )
        else
          for (final res in activeRes)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: ListTile(
                  leading: const Icon(Icons.lock_clock_rounded),
                  title: Text(
                    '${snapshot.itemById[res.itemId]?.label ?? res.itemId} · ${formatQty(res.quantity)}',
                  ),
                  subtitle: Text(
                    '${snapshot.nodeById[res.nodeId]?.name ?? res.nodeId} · ${res.reason}',
                  ),
                  trailing: Wrap(
                    spacing: 6,
                    children: [
                      OutlinedButton(
                        onPressed: () async {
                          try {
                            await ref
                                .read(inventoryControllerProvider.notifier)
                                .releaseReservation(
                                  reservationId: res.id,
                                  reason: 'Released from Stock tab',
                                );
                            if (context.mounted) {
                              showFeedbackSnack(context, s.opRelease);
                            }
                          } catch (e) {
                            if (context.mounted) {
                              showFeedbackSnack(context, formatErrorMessage(e),
                                  isError: true);
                            }
                          }
                        },
                        child: Text(s.opRelease),
                      ),
                      FilledButton.tonal(
                        onPressed: () async {
                          try {
                            await ref
                                .read(inventoryControllerProvider.notifier)
                                .fulfillReservation(
                                  reservationId: res.id,
                                  reason: 'Fulfilled from Stock tab',
                                );
                            if (context.mounted) {
                              showFeedbackSnack(context, s.opFulfill);
                            }
                          } catch (e) {
                            if (context.mounted) {
                              showFeedbackSnack(context, formatErrorMessage(e),
                                  isError: true);
                            }
                          }
                        },
                        child: Text(s.opFulfill),
                      ),
                    ],
                  ),
                ),
              ),
            ),
      ],
    );
  }
}
