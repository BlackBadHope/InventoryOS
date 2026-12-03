import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_core/inventory_core.dart';

import '../../state/inventory_controller.dart';
import '../../state/preferences_provider.dart';
import '../shared/metric_card.dart';
import '../shared/ui_feedback.dart';

class ManagerTasksTab extends ConsumerStatefulWidget {
  const ManagerTasksTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  ConsumerState<ManagerTasksTab> createState() => _ManagerTasksTabState();
}

class _ManagerTasksTabState extends ConsumerState<ManagerTasksTab> {
  TaskStatus _filter = TaskStatus.open;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final tasks = widget.snapshot.tasks
        .where((t) => t.status == _filter)
        .toList(growable: false);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SegmentedButton<TaskStatus>(
          segments: const [
            ButtonSegment(value: TaskStatus.open, label: Text('Open')),
            ButtonSegment(value: TaskStatus.resolved, label: Text('Resolved')),
            ButtonSegment(value: TaskStatus.dismissed, label: Text('Dismissed')),
          ],
          selected: {_filter},
          onSelectionChanged: (sel) => setState(() => _filter = sel.first),
        ),
        const SizedBox(height: 14),
        if (tasks.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text(s.emptyState)),
            ),
          )
        else
          for (final task in tasks)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _TaskCard(task: task),
            ),
      ],
    );
  }
}

class _TaskCard extends ConsumerWidget {
  const _TaskCard({required this.task});

  final Task task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final deltaRaw = task.metadata['delta'];
    final delta = deltaRaw is num ? deltaRaw.toDouble() : 0.0;
    final canResolveOverage = task.status == TaskStatus.open &&
        task.kind == TaskKind.countDiscrepancy &&
        delta > 0 &&
        task.relatedItemId != null &&
        task.relatedNodeId != null;

    return Card(
      key: Key('task_card_${task.id}'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Chip(label: Text(task.kind.wireName)),
                const SizedBox(width: 8),
                Chip(label: Text(task.severity.name.toUpperCase())),
                const Spacer(),
                Text(task.status.name),
              ],
            ),
            const SizedBox(height: 8),
            Text(task.title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(task.description),
            if (task.resolution != null) ...[
              const SizedBox(height: 4),
              Text('Resolution: ${task.resolution}'),
            ],
            if (task.status == TaskStatus.open) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (canResolveOverage)
                    FilledButton.icon(
                      key: Key('task_receive_overage_${task.id}'),
                      onPressed: () async {
                        try {
                          await ref
                              .read(inventoryControllerProvider.notifier)
                              .receiveNewOrExistingStock(
                                existingItemId: task.relatedItemId,
                                nodeId: task.relatedNodeId!,
                                quantity: delta,
                                reason: 'Overage reconciled from count task',
                                resolveTaskId: task.id,
                                resolution:
                                    'Received overage +${formatQty(delta)}',
                              );
                          if (context.mounted) {
                            showFeedbackSnack(
                              context,
                              '${s.opReceive}: +${formatQty(delta)}',
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            showFeedbackSnack(context, formatErrorMessage(e),
                                isError: true);
                          }
                        }
                      },
                      icon: const Icon(Icons.call_received_rounded),
                      label: Text('${s.opReceive} +${formatQty(delta)}'),
                    ),
                  FilledButton.tonal(
                    key: Key('task_resolve_${task.id}'),
                    onPressed: () async {
                      try {
                        await ref
                            .read(inventoryControllerProvider.notifier)
                            .resolveTask(
                              taskId: task.id,
                              resolution: 'Resolved by manager',
                            );
                        if (context.mounted) {
                          showFeedbackSnack(context, 'Resolved: ${task.id}');
                        }
                      } catch (e) {
                        if (context.mounted) {
                          showFeedbackSnack(context, formatErrorMessage(e),
                              isError: true);
                        }
                      }
                    },
                    child: Text(s.apply),
                  ),
                  OutlinedButton(
                    key: Key('task_dismiss_${task.id}'),
                    onPressed: () async {
                      try {
                        await ref
                            .read(inventoryControllerProvider.notifier)
                            .dismissTask(
                              taskId: task.id,
                              reason: 'Dismissed by manager',
                            );
                        if (context.mounted) {
                          showFeedbackSnack(context, 'Dismissed: ${task.id}');
                        }
                      } catch (e) {
                        if (context.mounted) {
                          showFeedbackSnack(context, formatErrorMessage(e),
                              isError: true);
                        }
                      }
                    },
                    child: Text(s.cancel),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class ManagerAuditTab extends ConsumerStatefulWidget {
  const ManagerAuditTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  ConsumerState<ManagerAuditTab> createState() => _ManagerAuditTabState();
}

class _ManagerAuditTabState extends ConsumerState<ManagerAuditTab> {
  String? _selectedActorId;
  Future<List<ActorAuditEntry>>? _auditFuture;

  void _load(String actorId) {
    _selectedActorId = actorId;
    _auditFuture =
        ref.read(inventoryControllerProvider.notifier).getActorAuditTrail(actorId);
  }

  @override
  void initState() {
    super.initState();
    _load(widget.snapshot.activeActorId);
  }

  @override
  void didUpdateWidget(covariant ManagerAuditTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.snapshot.revision != widget.snapshot.revision) {
      _load(_selectedActorId ?? widget.snapshot.activeActorId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final users = widget.snapshot.users;
    final actorId = _selectedActorId ?? widget.snapshot.activeActorId;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        DropdownButtonFormField<String>(
          key: const Key('audit_actor_dropdown'),
          initialValue: users.any((u) => u.id == actorId)
              ? actorId
              : (users.isNotEmpty ? users.first.id : null),
          decoration: InputDecoration(labelText: s.actorLabel),
          items: [
            for (final u in users)
              DropdownMenuItem(
                value: u.id,
                child: Text('${u.displayName} (${u.id})'),
              ),
          ],
          onChanged: (v) {
            if (v != null) setState(() => _load(v));
          },
        ),
        const SizedBox(height: 14),
        FutureBuilder<List<ActorAuditEntry>>(
          future: _auditFuture,
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(formatErrorMessage(snap.error!)),
                ),
              );
            }
            final entries = (snap.data ?? const <ActorAuditEntry>[]).reversed.toList();
            if (entries.isEmpty) {
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Center(child: Text(s.emptyState)),
                ),
              );
            }
            return Column(
              children: [
                for (final e in entries.take(50))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Card(
                      child: ListTile(
                        leading: CircleAvatar(
                          radius: 16,
                          child: Text('#${e.revision}',
                              style: const TextStyle(fontSize: 11)),
                        ),
                        title: Text(e.eventType),
                        subtitle: Text(
                          '${e.aggregateType}:${e.aggregateId} · ${e.deviceId} · ${e.occurredAt}',
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class ManagerIntegrityTab extends ConsumerWidget {
  const ManagerIntegrityTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final report = snapshot.integrityReport;
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          key: const Key('integrity_status_card'),
          color: report.isValid
              ? Colors.green.withValues(alpha: 0.12)
              : scheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      report.isValid
                          ? Icons.verified_user_rounded
                          : Icons.gpp_bad_rounded,
                      color: report.isValid ? Colors.green.shade800 : scheme.error,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        report.isValid ? s.integrityValid : s.integrityFailed,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text('Revision: ${report.latestRevision}'),
                Text('Head Hash: ${report.headHash}'),
                Text('Receipts: ${report.receiptCount}'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: MetricCard(
                label: s.eventsCountLabel,
                value: '${report.eventCount}',
                icon: Icons.receipt_rounded,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: MetricCard(
                label: s.tasksCountLabel,
                value: '${report.issues.length}',
                icon: Icons.shield_rounded,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FilledButton.icon(
              key: const Key('run_integrity_check_button'),
              onPressed: () async {
                try {
                  final fresh = await ref
                      .read(inventoryControllerProvider.notifier)
                      .runIntegrityCheck();
                  if (context.mounted) {
                    showFeedbackSnack(
                      context,
                      fresh.isValid ? s.integrityValid : s.integrityFailed,
                      isError: !fresh.isValid,
                    );
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              icon: const Icon(Icons.verified_rounded),
              label: Text(s.runIntegrityCheck),
            ),
            OutlinedButton.icon(
              key: const Key('create_checkpoint_button'),
              onPressed: () async {
                try {
                  final snap = await ref
                      .read(inventoryControllerProvider.notifier)
                      .createSignedCheckpoint();
                  if (context.mounted) {
                    showFeedbackSnack(
                      context,
                      'Signed checkpoint @ rev ${snap.revision}',
                    );
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              icon: const Icon(Icons.bookmark_added_rounded),
              label: const Text('Signed Checkpoint'),
            ),
          ],
        ),
        if (report.issues.isNotEmpty) ...[
          const SizedBox(height: 16),
          for (final issue in report.issues)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: ListTile(
                  leading: Icon(Icons.warning_amber_rounded, color: scheme.error),
                  title: Text('${issue.code} (${issue.severity.name})'),
                  subtitle: Text(issue.message),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class ManagerBackupTab extends ConsumerStatefulWidget {
  const ManagerBackupTab({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  ConsumerState<ManagerBackupTab> createState() => _ManagerBackupTabState();
}

class _ManagerBackupTabState extends ConsumerState<ManagerBackupTab> {
  final TextEditingController _jsonController = TextEditingController();
  String? _lastExportPath;
  String? _lastStatus;

  @override
  void dispose() {
    _jsonController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FilledButton.icon(
              key: const Key('backup_export_button'),
              onPressed: () async {
                try {
                  final res = await ref
                      .read(inventoryControllerProvider.notifier)
                      .exportBackup();
                  if (!mounted) return;
                  setState(() {
                    _jsonController.text = res.json;
                    _lastExportPath = res.file?.path;
                    _lastStatus = 'Exported rev ${widget.snapshot.revision}';
                  });
                  if (context.mounted) {
                    showFeedbackSnack(context, s.exportJsonBackup);
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              icon: const Icon(Icons.download_rounded),
              label: Text(s.exportJsonBackup),
            ),
            OutlinedButton.icon(
              key: const Key('backup_restore_button'),
              onPressed: () async {
                final payload = _jsonController.text.trim();
                if (payload.isEmpty) return;
                try {
                  final res = await ref
                      .read(inventoryControllerProvider.notifier)
                      .restoreBackup(payload);
                  if (!mounted) return;
                  setState(() {
                    _lastStatus =
                        'Restored ${res.restoredEvents} events (rev ${res.latestRevision})';
                  });
                  if (context.mounted) {
                    showFeedbackSnack(context, _lastStatus!);
                  }
                } catch (e) {
                  if (context.mounted) {
                    showFeedbackSnack(context, formatErrorMessage(e), isError: true);
                  }
                }
              },
              icon: const Icon(Icons.upload_rounded),
              label: Text(s.importJsonBackup),
            ),
          ],
        ),
        if (_lastStatus != null || _lastExportPath != null) ...[
          const SizedBox(height: 10),
          Card(
            key: const Key('backup_status_card'),
            child: ListTile(
              leading: const Icon(Icons.backup_rounded),
              title: Text(_lastStatus ?? ''),
              subtitle:
                  _lastExportPath != null ? Text(_lastExportPath!) : null,
            ),
          ),
        ],
        const SizedBox(height: 12),
        TextField(
          key: const Key('backup_json_input'),
          controller: _jsonController,
          maxLines: 14,
          decoration: InputDecoration(
            labelText: s.backupPayloadLabel,
            alignLabelWithHint: true,
          ),
        ),
      ],
    );
  }
}
