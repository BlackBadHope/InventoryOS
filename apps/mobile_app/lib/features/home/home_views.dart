import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_core/inventory_core.dart';

import '../../app/l10n/app_strings.dart';
import '../../core/platform/ocr_service.dart';
import '../../state/inventory_controller.dart';
import '../../state/preferences_provider.dart';
import '../shared/metric_card.dart';
import '../shared/quick_capture_bar.dart';
import '../shared/ui_feedback.dart';

class HomeOverviewTab extends ConsumerWidget {
  const HomeOverviewTab({
    super.key,
    required this.snapshot,
    required this.onJumpTab,
  });

  final InventorySnapshot snapshot;
  final ValueChanged<int> onJumpTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final currency = ref.watch(currencyProvider);
    final activeItems = snapshot.items.where((i) => !i.deleted).toList();
    final activeNodes = snapshot.nodes.where((n) => !n.deleted).toList();
    final bucket = snapshot.bucketItems;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        QuickCaptureBar(
          hintText: s.quickCaptureHint,
          actionLabel: s.addToBucket,
          ocrTooltip: s.ocrCapture,
          onCapture: (title) async {
            try {
              await ref.read(inventoryControllerProvider.notifier).quickCaptureToBucket(
                    title: title,
                    currency: currency.code,
                  );
              if (context.mounted) {
                showFeedbackSnack(context, '${s.addToBucket}: $title');
              }
            } catch (e) {
              if (context.mounted) {
                showFeedbackSnack(context, formatErrorMessage(e), isError: true);
              }
            }
          },
          onOcrTap: () async {
            final res = await OcrCaptureService().captureAndRecognize();
            if (res == null) return null;
            if (res.usedDesktopFallback && context.mounted) {
              showFeedbackSnack(context, s.ocrDesktopFallback);
            }
            return res.recognizedText;
          },
        ),
        const SizedBox(height: 16),
        GridView.count(
          crossAxisCount: MediaQuery.sizeOf(context).width >= 720 ? 4 : 2,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: 1.55,
          children: [
            MetricCard(
              key: const Key('metric_items_card'),
              label: s.itemsCountLabel,
              value: '${activeItems.length}',
              icon: Icons.inventory_2_rounded,
              onTap: () => onJumpTab(2),
            ),
            MetricCard(
              key: const Key('metric_nodes_card'),
              label: s.nodesCountLabel,
              value: '${activeNodes.length}',
              icon: Icons.account_tree_rounded,
              onTap: () => onJumpTab(2),
            ),
            MetricCard(
              key: const Key('metric_bucket_card'),
              label: s.bucketCountLabel,
              value: '${bucket.length}',
              icon: Icons.inbox_rounded,
              onTap: () => onJumpTab(1),
            ),
            MetricCard(
              key: const Key('metric_tasks_card'),
              label: s.tasksCountLabel,
              value: '${snapshot.openTasks.length}',
              icon: Icons.task_alt_rounded,
              onTap: () => onJumpTab(3),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Text(s.navBucket, style: Theme.of(context).textTheme.titleMedium),
            const Spacer(),
            TextButton(
              onPressed: () => onJumpTab(1),
              child: Text('${s.navBucket} (${bucket.length})'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (bucket.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(s.bucketSubtitle),
            ),
          )
        else
          for (final item in bucket.take(4))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _BucketItemCard(snapshot: snapshot, item: item),
            ),
        const SizedBox(height: 16),
        Text(s.navStock, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (snapshot.currentInventory.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(s.emptyState),
            ),
          )
        else
          for (final row in snapshot.currentInventory.take(6))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: ListTile(
                  leading: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .primaryContainer
                          .withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Icons.inventory_2_rounded,
                      size: 20,
                      color: Theme.of(context).colorScheme.onPrimaryContainer,
                    ),
                  ),
                  title: Text(
                    snapshot.displayNameForItem(row.item),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  subtitle: Text(
                    row.path.map((n) => n.name).join(' / '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  trailing: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surfaceContainer,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${formatQty(row.placement.quantity)} ${s.localizeUnit(row.itemType.unit)}',
                          style: Theme.of(context)
                              .textTheme
                              .labelMedium
                              ?.copyWith(
                                fontWeight: FontWeight.w700,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                        ),
                      ),
                      if (row.itemType.defaultPriceMinor != null) ...[
                        const SizedBox(height: 3),
                        Text(
                          currency.formatMinor(row.itemType.defaultPriceMinor!),
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
      ],
    );
  }
}

class HomeBucketTab extends ConsumerWidget {
  const HomeBucketTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final currency = ref.watch(currencyProvider);
    final bucket = snapshot.bucketItems;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        QuickCaptureBar(
          hintText: s.quickCaptureHint,
          actionLabel: s.addToBucket,
          onCapture: (title) async {
            try {
              await ref.read(inventoryControllerProvider.notifier).quickCaptureToBucket(
                    title: title,
                    currency: currency.code,
                  );
            } catch (e) {
              if (context.mounted) {
                showFeedbackSnack(context, formatErrorMessage(e), isError: true);
              }
            }
          },
        ),
        const SizedBox(height: 12),
        Text(
          s.bucketSubtitle,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
        const SizedBox(height: 12),
        if (bucket.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text(s.emptyState)),
            ),
          )
        else
          for (final item in bucket)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _BucketItemCard(snapshot: snapshot, item: item),
            ),
      ],
    );
  }
}

class _BucketItemCard extends ConsumerWidget {
  const _BucketItemCard({required this.snapshot, required this.item});

  final InventorySnapshot snapshot;
  final Item item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final type = snapshot.itemTypeById[item.typeId];
    final title = snapshot.displayNameForItem(item);

    return Card(
      key: Key('bucket_item_${item.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            const Icon(Icons.inbox_rounded),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleSmall),
                  Text(
                    '${type?.sku ?? item.typeId} · ${formatQty(item.quantity)}${type != null && type.unit.trim().isNotEmpty ? ' ${s.localizeUnit(type.unit)}' : ''}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            IconButton(
              key: Key('bucket_trash_${item.id}'),
              tooltip: s.moveToTrash,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () => _showTrashDialog(context, ref, s, 'item', item.id, title),
            ),
            const SizedBox(width: 4),
            FilledButton.tonal(
              key: Key('bucket_place_${item.id}'),
              onPressed: () => _showPlaceDialog(context, ref, s, snapshot, item),
              child: Text(s.opPlace),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _showPlaceDialog(
  BuildContext context,
  WidgetRef ref,
  AppStrings s,
  InventorySnapshot snapshot,
  Item item,
) async {
  final activeNodes = snapshot.nodes.where((n) => !n.deleted).toList();
  if (activeNodes.isEmpty) {
    final created = await _showQuickCreateNodeDialog(context, ref, s);
    if (created == null || !context.mounted) return;
    try {
      await ref.read(inventoryControllerProvider.notifier).placeItem(
            itemId: item.id,
            nodeId: created.id,
            reason: '1-tap place from Bucket',
          );
      if (context.mounted) {
        showFeedbackSnack(context, '${s.opPlace}: ${created.name}');
      }
    } catch (e) {
      if (context.mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
    return;
  }

  String selectedNodeId = activeNodes.first.id;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text(s.placeIntoHierarchy),
        content: DropdownButtonFormField<String>(
          key: const Key('place_node_dropdown'),
          initialValue: selectedNodeId,
          decoration: InputDecoration(labelText: s.targetNodeLabel),
          items: [
            for (final n in activeNodes)
              DropdownMenuItem(
                value: n.id,
                child: Text('${n.name} (${s.nodeKindName(n.kind.name)})'),
              ),
          ],
          onChanged: (v) {
            if (v != null) setState(() => selectedNodeId = v);
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(s.cancel),
          ),
          FilledButton(
            key: const Key('place_confirm_button'),
            onPressed: () async {
              Navigator.of(ctx).pop();
              try {
                await ref.read(inventoryControllerProvider.notifier).placeItem(
                      itemId: item.id,
                      nodeId: selectedNodeId,
                      reason: 'Placed from Bucket',
                    );
                if (context.mounted) {
                  showFeedbackSnack(context, s.opPlace);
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
}

Future<StorageNode?> _showQuickCreateNodeDialog(
  BuildContext context,
  WidgetRef ref,
  AppStrings s,
) async {
  final nameCtrl = TextEditingController();
  NodeKind kind = NodeKind.warehouse;
  StorageNode? result;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text(s.addNode),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: InputDecoration(labelText: s.nodeNameLabel),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<NodeKind>(
              initialValue: kind,
              decoration: InputDecoration(labelText: s.nodeKindLabel),
              items: [
                for (final k in NodeKind.values)
                  DropdownMenuItem(value: k, child: Text(s.nodeKindName(k.name))),
              ],
              onChanged: (v) {
                if (v != null) setState(() => kind = v);
              },
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
          FilledButton(
            onPressed: () async {
              if (nameCtrl.text.trim().isEmpty) return;
              result = await ref.read(inventoryControllerProvider.notifier).createNode(
                    name: nameCtrl.text.trim(),
                    kind: kind,
                  );
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: Text(s.create),
          ),
        ],
      ),
    ),
  );
  nameCtrl.dispose();
  return result;
}

Future<void> _showTrashDialog(
  BuildContext context,
  WidgetRef ref,
  AppStrings s,
  String entityType,
  String entityId,
  String label,
) async {
  final reasonCtrl = TextEditingController(text: 'Removed by operator');
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('${s.moveToTrash}: $label'),
      content: TextField(
        key: const Key('trash_reason_input'),
        controller: reasonCtrl,
        decoration: InputDecoration(labelText: s.trashReasonLabel),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
        FilledButton(
          key: const Key('trash_confirm_button'),
          onPressed: () async {
            final reason = reasonCtrl.text.trim();
            if (reason.isEmpty) return;
            Navigator.of(ctx).pop();
            try {
              await ref.read(inventoryControllerProvider.notifier).softDeleteEntity(
                    entityType: entityType,
                    entityId: entityId,
                    reason: reason,
                  );
              if (context.mounted) {
                showFeedbackSnack(context, '${s.moveToTrash}: $label');
              }
            } catch (e) {
              if (context.mounted) {
                showFeedbackSnack(context, formatErrorMessage(e), isError: true);
              }
            }
          },
          child: Text(s.delete),
        ),
      ],
    ),
  );
  reasonCtrl.dispose();
}

class HomeSearchTab extends ConsumerStatefulWidget {
  const HomeSearchTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  ConsumerState<HomeSearchTab> createState() => _HomeSearchTabState();
}

class _HomeSearchTabState extends ConsumerState<HomeSearchTab> {
  final TextEditingController _queryController = TextEditingController();
  String _query = '';
  String? _selectedTagId;

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final currency = ref.watch(currencyProvider);
    final snap = widget.snapshot;
    final q = _query.trim().toLowerCase();

    bool matchesTag(String entityType, String entityId) {
      if (_selectedTagId == null) return true;
      return snap.hasTag(entityId, _selectedTagId!, entityType: entityType);
    }

    final matchingItems = snap.items.where((item) {
      if (item.deleted) return false;
      if (!matchesTag('item', item.id)) return false;
      if (q.isEmpty) return true;
      final type = snap.itemTypeById[item.typeId];
      final codes = snap.activeCodesFor(ObjectCodeTargetKind.item, item.id);
      return item.id.toLowerCase().contains(q) ||
          (item.label?.toLowerCase().contains(q) ?? false) ||
          (type?.name.toLowerCase().contains(q) ?? false) ||
          (type?.sku.toLowerCase().contains(q) ?? false) ||
          codes.any((c) => c.value.toLowerCase().contains(q));
    }).toList();

    final matchingNodes = snap.nodes.where((node) {
      if (node.deleted) return false;
      if (!matchesTag('node', node.id)) return false;
      if (q.isEmpty) return true;
      final codes = snap.activeCodesFor(ObjectCodeTargetKind.node, node.id);
      return node.name.toLowerCase().contains(q) ||
          node.kind.name.toLowerCase().contains(q) ||
          codes.any((c) => c.value.toLowerCase().contains(q));
    }).toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          key: const Key('global_search_input'),
          controller: _queryController,
          onChanged: (v) => setState(() => _query = v),
          decoration: InputDecoration(
            hintText: s.searchHint,
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _query.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.clear_rounded),
                    onPressed: () {
                      _queryController.clear();
                      setState(() => _query = '');
                    },
                  )
                : null,
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Text(s.tagsTitle, style: Theme.of(context).textTheme.labelLarge),
            const Spacer(),
            TextButton.icon(
              key: const Key('add_tag_button'),
              onPressed: () => _showAddTagDialog(context, s),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(s.addTag),
            ),
          ],
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final tag in snap.tags)
              FilterChip(
                key: Key('tag_chip_${tag.name}'),
                label: Text('#${tag.name}'),
                selected: _selectedTagId == tag.id,
                onSelected: (sel) => setState(() => _selectedTagId = sel ? tag.id : null),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Text(s.savedViewsTitle, style: Theme.of(context).textTheme.labelLarge),
            const Spacer(),
            TextButton.icon(
              key: const Key('save_view_button'),
              onPressed: () => _showSaveViewDialog(context, s),
              icon: const Icon(Icons.bookmark_add_rounded, size: 18),
              label: Text(s.saveCurrentView),
            ),
          ],
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final view in snap.savedViews)
              ActionChip(
                key: Key('saved_view_${view.name}'),
                avatar: const Icon(Icons.bookmark_rounded, size: 16),
                label: Text(view.name),
                onPressed: () {
                  final savedQ = (view.query['q'] as String?) ?? '';
                  final savedTag = view.query['tagId'] as String?;
                  _queryController.text = savedQ;
                  setState(() {
                    _query = savedQ;
                    _selectedTagId = savedTag;
                  });
                },
              ),
          ],
        ),
        const SizedBox(height: 16),
        Text('${s.itemsCountLabel} (${matchingItems.length})',
            style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        for (final item in matchingItems)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Card(
              child: ListTile(
                leading: const Icon(Icons.inventory_2_outlined),
                title: Text(snap.displayNameForItem(item)),
                subtitle: Wrap(
                  spacing: 6,
                  children: [
                    Text(snap.itemTypeById[item.typeId]?.sku ?? item.typeId),
                    for (final tag in snap.tagsForEntity(item.id, entityType: 'item'))
                      Text('#${tag.name}',
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.primary)),
                  ],
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (snap.itemTypeById[item.typeId]?.defaultPriceMinor != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Text(
                          currency.formatMinor(
                              snap.itemTypeById[item.typeId]!.defaultPriceMinor!),
                        ),
                      ),
                    if (snap.tags.isNotEmpty)
                      IconButton(
                        key: Key('tag_item_${item.id}'),
                        icon: const Icon(Icons.label_outline_rounded),
                        onPressed: () =>
                            _showAssignTagDialog(context, s, snap, 'item', item.id),
                      ),
                  ],
                ),
              ),
            ),
          ),
        const SizedBox(height: 12),
        Text('${s.nodesCountLabel} (${matchingNodes.length})',
            style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        for (final node in matchingNodes)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Card(
              child: ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(node.name),
                subtitle: Text(s.nodeKindName(node.kind.name)),
                trailing: snap.tags.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.label_outline_rounded),
                        onPressed: () =>
                            _showAssignTagDialog(context, s, snap, 'node', node.id),
                      )
                    : null,
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _showAddTagDialog(BuildContext context, AppStrings s) async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.addTag),
        content: TextField(
          key: const Key('new_tag_input'),
          controller: ctrl,
          decoration: InputDecoration(labelText: s.tagsTitle),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
          FilledButton(
            key: const Key('new_tag_confirm'),
            onPressed: () async {
              if (ctrl.text.trim().isEmpty) return;
              Navigator.of(ctx).pop();
              try {
                await ref
                    .read(inventoryControllerProvider.notifier)
                    .createTag(ctrl.text.trim());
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
    );
    ctrl.dispose();
  }

  Future<void> _showSaveViewDialog(BuildContext context, AppStrings s) async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.saveCurrentView),
        content: TextField(
          key: const Key('new_saved_view_input'),
          controller: ctrl,
          decoration: InputDecoration(labelText: s.savedViewsTitle),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
          FilledButton(
            key: const Key('new_saved_view_confirm'),
            onPressed: () async {
              if (ctrl.text.trim().isEmpty) return;
              Navigator.of(ctx).pop();
              try {
                await ref.read(inventoryControllerProvider.notifier).createSavedView(
                  name: ctrl.text.trim(),
                  query: {
                    'q': _query.trim(),
                    if (_selectedTagId != null) 'tagId': _selectedTagId,
                  },
                );
              } catch (e) {
                if (context.mounted) {
                  showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                }
              }
            },
            child: Text(s.save),
          ),
        ],
      ),
    );
    ctrl.dispose();
  }

  Future<void> _showAssignTagDialog(
    BuildContext context,
    AppStrings s,
    InventorySnapshot snap,
    String entityType,
    String entityId,
  ) async {
    String selected = snap.tags.first.id;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.tagsTitle),
          content: DropdownButtonFormField<String>(
            initialValue: selected,
            items: [
              for (final t in snap.tags)
                DropdownMenuItem(value: t.id, child: Text('#${t.name}')),
            ],
            onChanged: (v) {
              if (v != null) setDialogState(() => selected = v);
            },
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(s.cancel)),
            FilledButton(
              onPressed: () async {
                Navigator.of(ctx).pop();
                try {
                  await ref.read(inventoryControllerProvider.notifier).tagEntity(
                        entityType: entityType,
                        entityId: entityId,
                        tagId: selected,
                      );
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
}

class HomeTrashTab extends ConsumerWidget {
  const HomeTrashTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final entries = snapshot.activeTrash;

    if (entries.isEmpty) {
      return Center(child: Text(s.emptyState));
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: entries.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, idx) {
        final entry = entries[idx];
        return Card(
          key: Key('trash_entry_${entry.id}'),
          child: ListTile(
            leading: const Icon(Icons.restore_from_trash_rounded),
            title: Text('${entry.entityType}: ${entry.entityId}'),
            subtitle: Text('${entry.reason} · ${entry.deletedAt}'),
            trailing: FilledButton.tonal(
              key: Key('trash_restore_${entry.id}'),
              onPressed: () async {
                try {
                  await ref.read(inventoryControllerProvider.notifier).restoreEntity(
                        trashId: entry.id,
                        reason: '1-tap restore from Trash',
                      );
                  if (context.mounted) {
                    showFeedbackSnack(context, s.restore);
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              child: Text(s.restore),
            ),
          ),
        );
      },
    );
  }
}
