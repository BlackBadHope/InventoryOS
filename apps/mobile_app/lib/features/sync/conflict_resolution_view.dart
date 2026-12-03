import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_core/inventory_core.dart';

import '../../app/l10n/app_strings.dart';
import '../../state/inventory_controller.dart';
import '../../state/preferences_provider.dart';
import '../shared/ui_feedback.dart';

/// Human-readable Conflict Resolution queue for `sync_conflict` tasks.
/// Accessible from both the top Sync Status Banner and Manager mode.
class ConflictResolutionView extends ConsumerStatefulWidget {
  const ConflictResolutionView({
    super.key,
    required this.snapshot,
  });

  final InventorySnapshot snapshot;

  @override
  ConsumerState<ConflictResolutionView> createState() =>
      _ConflictResolutionViewState();
}

class _ConflictResolutionViewState
    extends ConsumerState<ConflictResolutionView> {
  TaskStatus _filter = TaskStatus.open;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final scheme = Theme.of(context).colorScheme;
    final conflicts = widget.snapshot.syncConflictTasks
        .where((t) => t.status == _filter)
        .toList(growable: false);

    return ListView(
      key: const Key('conflict_resolution_list'),
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: scheme.surfaceContainerLow,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Icon(
                  widget.snapshot.openSyncConflicts.isEmpty
                      ? Icons.verified_rounded
                      : Icons.warning_amber_rounded,
                  size: 28,
                  color: widget.snapshot.openSyncConflicts.isEmpty
                      ? scheme.primary
                      : scheme.error,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.conflictsTitle,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        s.conflictsSubtitle,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        SegmentedButton<TaskStatus>(
          key: const Key('conflict_status_filter'),
          segments: [
            ButtonSegment(value: TaskStatus.open, label: Text(s.filterOpen)),
            ButtonSegment(
                value: TaskStatus.resolved, label: Text(s.filterResolved)),
            ButtonSegment(
                value: TaskStatus.dismissed, label: Text(s.filterDismissed)),
          ],
          selected: {_filter},
          onSelectionChanged: (sel) => setState(() => _filter = sel.first),
        ),
        const SizedBox(height: 14),
        if (conflicts.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_circle_outline_rounded,
                      size: 36, color: scheme.primary),
                  const SizedBox(height: 8),
                  Text(
                    s.noConflictsEmpty,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          )
        else
          for (final task in conflicts)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _SyncConflictCard(
                task: task,
                snapshot: widget.snapshot,
                strings: s,
              ),
            ),
      ],
    );
  }
}

/// Standalone Material 3 page wrapper when opened from the Sync Status Banner.
class ConflictResolutionScreen extends ConsumerWidget {
  const ConflictResolutionScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final asyncSnap = ref.watch(inventoryControllerProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(s.conflictsTitle),
      ),
      body: asyncSnap.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text(formatErrorMessage(err))),
        data: (snapshot) => ConflictResolutionView(snapshot: snapshot),
      ),
    );
  }
}

class _SyncConflictCard extends ConsumerStatefulWidget {
  const _SyncConflictCard({
    required this.task,
    required this.snapshot,
    required this.strings,
  });

  final Task task;
  final InventorySnapshot snapshot;
  final AppStrings strings;

  @override
  ConsumerState<_SyncConflictCard> createState() => _SyncConflictCardState();
}

class _SyncConflictCardState extends ConsumerState<_SyncConflictCard> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final snap = widget.snapshot;
    final s = widget.strings;
    final scheme = Theme.of(context).colorScheme;

    final item = task.relatedItemId != null
        ? snap.itemById[task.relatedItemId!]
        : null;
    final itemName = item != null
        ? snap.displayNameForItem(item)
        : (task.relatedItemId ?? '—');

    final node = task.relatedNodeId != null
        ? snap.nodeById[task.relatedNodeId!]
        : null;
    final nodeName = node?.name ?? (task.relatedNodeId ?? '—');

    final originDevice =
        (task.metadata['originDeviceId'] ?? task.metadata['deviceId'])
            ?.toString();
    final actorId =
        (task.metadata['reportingActorId'] ?? task.metadata['actorId'])
            ?.toString();
    String? actorDisplay;
    if (actorId != null) {
      for (final u in snap.users) {
        if (u.id == actorId) {
          actorDisplay = u.displayName;
          break;
        }
      }
      actorDisplay ??= actorId;
    }

    return Card(
      key: Key('conflict_card_${task.id}'),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: task.status == TaskStatus.open
              ? scheme.error.withValues(alpha: 0.45)
              : scheme.outlineVariant,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  task.status == TaskStatus.open
                      ? Icons.sync_problem_rounded
                      : Icons.check_circle_rounded,
                  color: task.status == TaskStatus.open
                      ? scheme.error
                      : scheme.primary,
                  size: 22,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    task.title,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (task.relatedItemId != null)
              _InfoRow(label: s.conflictItemLabel, value: itemName),
            if (task.relatedNodeId != null)
              _InfoRow(label: s.conflictNodeLabel, value: nodeName),
            if (originDevice != null && originDevice.isNotEmpty)
              _InfoRow(label: s.conflictDeviceLabel, value: originDevice),
            if (actorDisplay != null && actorDisplay.isNotEmpty)
              _InfoRow(label: s.conflictActorLabel, value: actorDisplay),
            _InfoRow(label: s.conflictReasonLabel, value: task.description),
            if (task.resolution != null && task.resolution!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                task.resolution!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ],
            if (task.status == TaskStatus.open) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: Key('conflict_resolve_${task.id}'),
                    onPressed: _busy ? null : _resolve,
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: Text(s.conflictResolveAction),
                  ),
                  OutlinedButton.icon(
                    key: Key('conflict_dismiss_${task.id}'),
                    onPressed: _busy ? null : _dismiss,
                    icon: const Icon(Icons.close_rounded, size: 18),
                    label: Text(s.conflictDismissAction),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _resolve() async {
    setState(() => _busy = true);
    try {
      await ref.read(inventoryControllerProvider.notifier).resolveTask(
            taskId: widget.task.id,
            resolution: widget.strings.conflictResolvedSnack,
          );
      if (mounted) {
        showFeedbackSnack(context, widget.strings.conflictResolvedSnack);
      }
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _dismiss() async {
    setState(() => _busy = true);
    try {
      await ref.read(inventoryControllerProvider.notifier).dismissTask(
            taskId: widget.task.id,
            reason: widget.strings.conflictDismissedSnack,
          );
      if (mounted) {
        showFeedbackSnack(context, widget.strings.conflictDismissedSnack);
      }
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 132,
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}
