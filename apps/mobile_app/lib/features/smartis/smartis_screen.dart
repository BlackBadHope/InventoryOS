import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/l10n/app_locale.dart';
import '../../app/l10n/app_strings.dart';
import '../../core/smartis/smartis_host_client.dart';
import '../../state/inventory_controller.dart';
import '../../state/preferences_provider.dart';
import '../../state/smartis_controller.dart';
import '../shared/ui_feedback.dart';
import '../sync/pair_device_sheet.dart';

/// Standalone full-screen route for SMARTIS Assistant & Signals Inbox
/// (accessible from any UI mode via AppShell's AppBar action with unread badge).
class SmartisScreen extends ConsumerWidget {
  const SmartisScreen({
    super.key,
    this.initialTabIndex = 0,
  });

  final int initialTabIndex;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final invAsync = ref.watch(inventoryControllerProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(strings.smartisTitle),
      ),
      body: invAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('$err')),
        data: (snapshot) => SmartisWorkbenchView(
          snapshot: snapshot,
          initialTabIndex: initialTabIndex,
        ),
      ),
    );
  }
}

/// Embeddable SMARTIS Assistant + Signals Inbox workbench.
/// Contains ZERO business logic — all interpretation, proposal signing,
/// confirmation, and advisor signal persistence live in [SmartisController].
class SmartisWorkbenchView extends ConsumerStatefulWidget {
  const SmartisWorkbenchView({
    super.key,
    required this.snapshot,
    this.initialTabIndex = 0,
  });

  final InventorySnapshot snapshot;
  final int initialTabIndex;

  @override
  ConsumerState<SmartisWorkbenchView> createState() =>
      _SmartisWorkbenchViewState();
}

class _SmartisWorkbenchViewState extends ConsumerState<SmartisWorkbenchView> {
  late int _sectionIndex;
  String _signalFilter = 'active';
  final TextEditingController _commandController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _sectionIndex = widget.initialTabIndex.clamp(0, 1);
  }

  @override
  void dispose() {
    _commandController.dispose();
    super.dispose();
  }

  Future<void> _submitCommand([String? overrideText]) async {
    final text = (overrideText ?? _commandController.text).trim();
    if (text.isEmpty) return;
    if (overrideText != null) {
      _commandController.text = overrideText;
    }
    final lang = ref.read(languageProvider).name;
    try {
      await ref
          .read(smartisControllerProvider.notifier)
          .interpretCommand(text, languageHint: lang);
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _captureOcrIntoDraft() async {
    final strings = ref.read(stringsProvider);
    try {
      final ocr = ref.read(ocrCaptureServiceProvider);
      final result = await ocr.captureAndRecognize();
      if (!mounted || result == null) return;
      if (result.recognizedText.isNotEmpty) {
        _commandController.text = result.recognizedText;
        showFeedbackSnack(context, strings.smartisOcrPrefilledSnack);
      } else if (result.usedDesktopFallback) {
        showFeedbackSnack(context, strings.smartisOcrDesktopFallbackSnack);
      }
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _openPairHostSheet() async {
    final paired = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => PairDeviceSheet(
        onPairPayload: (qr) => ref
            .read(smartisControllerProvider.notifier)
            .pairHostByQrPayload(qr),
      ),
    );
    if (paired == true && mounted) {
      final strings = ref.read(stringsProvider);
      showFeedbackSnack(context, strings.pairSuccess);
    }
  }

  Future<void> _confirmProposal(SmartisProposalView proposal) async {
    final strings = ref.read(stringsProvider);
    try {
      await ref
          .read(smartisControllerProvider.notifier)
          .confirmProposal(proposal);
      if (mounted) {
        _commandController.clear();
        showFeedbackSnack(context, strings.smartisProposalConfirmedSnack);
      }
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _rejectProposal(SmartisProposalView proposal) async {
    final strings = ref.read(stringsProvider);
    try {
      await ref
          .read(smartisControllerProvider.notifier)
          .rejectProposal(proposal);
      if (mounted) {
        showFeedbackSnack(context, strings.smartisProposalRejectedSnack);
      }
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _runAdvisor() async {
    final strings = ref.read(stringsProvider);
    try {
      await ref.read(smartisControllerProvider.notifier).runAdvisor();
      if (mounted) {
        showFeedbackSnack(context, strings.smartisAdvisorDoneSnack);
      }
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _resolveSignal(SmartisSignalView signal) async {
    final strings = ref.read(stringsProvider);
    try {
      await ref.read(smartisControllerProvider.notifier).resolveSignal(signal);
      if (mounted) {
        showFeedbackSnack(context, strings.smartisSignalResolvedSnack);
      }
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _dismissSignal(SmartisSignalView signal) async {
    final strings = ref.read(stringsProvider);
    try {
      await ref.read(smartisControllerProvider.notifier).dismissSignal(signal);
      if (mounted) {
        showFeedbackSnack(context, strings.smartisSignalDismissedSnack);
      }
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _acceptSignalProposal(SmartisSignalView signal) async {
    try {
      final proposal = await ref
          .read(smartisControllerProvider.notifier)
          .createProposalFromSignal(signal);
      if (mounted && proposal != null) {
        setState(() => _sectionIndex = 0);
      }
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  List<String> _buildQuickChips(AppLanguage lang) {
    final firstNode = widget.snapshot.nodes
        .where((n) => !n.deleted)
        .map((n) => n.name)
        .firstOrNull;
    final firstRow = widget.snapshot.currentInventory.firstOrNull;
    final itemLabel = firstRow != null
        ? (firstRow.item.label?.trim().isNotEmpty == true
            ? firstRow.item.label!
            : firstRow.itemType.name)
        : null;
    final nodeName = firstRow?.node.name ?? firstNode;

    return switch (lang) {
      AppLanguage.uk => [
          if (itemLabel != null && nodeName != null)
            'прийми 5 $itemLabel в $nodeName',
          if (itemLabel != null && nodeName != null)
            'спиши 1 $itemLabel з $nodeName',
          'створи полицю Полиця B1',
        ],
      AppLanguage.en => [
          if (itemLabel != null && nodeName != null)
            'receive 5 $itemLabel in $nodeName',
          if (itemLabel != null && nodeName != null)
            'consume 1 $itemLabel from $nodeName',
          'create shelf Shelf B1',
        ],
      AppLanguage.ru => [
          if (itemLabel != null && nodeName != null)
            'прими 5 $itemLabel в $nodeName',
          if (itemLabel != null && nodeName != null)
            'спиши 1 $itemLabel из $nodeName',
          'создай полку Полка B1',
        ],
    };
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(stringsProvider);
    final language = ref.watch(languageProvider);
    final smartisAsync = ref.watch(smartisControllerProvider);

    return smartisAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(formatErrorMessage(err), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => ref.invalidate(smartisControllerProvider),
                child: Text(strings.refresh),
              ),
            ],
          ),
        ),
      ),
      data: (uiState) {
        return Column(
          children: [
            _StatusHeaderCard(
              uiState: uiState,
              strings: strings,
              onPairHost: _openPairHostSheet,
              onRefreshHost: () => ref
                  .read(smartisControllerProvider.notifier)
                  .refreshHostConnection(),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: SegmentedButton<int>(
                key: const Key('smartis_section_switcher'),
                segments: [
                  ButtonSegment<int>(
                    value: 0,
                    icon: const Icon(Icons.auto_awesome_rounded),
                    label: Text(strings.smartisAssistantTab),
                  ),
                  ButtonSegment<int>(
                    value: 1,
                    icon: Badge(
                      isLabelVisible: uiState.activeSignalCount > 0,
                      label: Text('${uiState.activeSignalCount}'),
                      child: const Icon(Icons.notifications_active_outlined),
                    ),
                    label: Text(strings.smartisSignalsTab),
                  ),
                ],
                selected: {_sectionIndex},
                onSelectionChanged: (selection) {
                  setState(() => _sectionIndex = selection.first);
                },
              ),
            ),
            if (uiState.isBusy) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: _sectionIndex == 0
                  ? _buildAssistantTab(context, strings, language, uiState)
                  : _buildSignalsTab(context, strings, uiState),
            ),
          ],
        );
      },
    );
  }

  Widget _buildAssistantTab(
    BuildContext context,
    AppStrings strings,
    AppLanguage language,
    SmartisUiState uiState,
  ) {
    final chips = _buildQuickChips(language);
    final activeProposal = uiState.activeProposal;
    final history = uiState.proposals
        .where((p) => p.id != activeProposal?.id)
        .take(8)
        .toList(growable: false);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        // Command bar + Photo/OCR button
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const Key('smartis_command_input'),
                  controller: _commandController,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _submitCommand(),
                  decoration: InputDecoration(
                    hintText: strings.smartisCommandHint,
                    prefixIcon: const Icon(Icons.psychology_alt_rounded),
                    suffixIcon: IconButton(
                      key: const Key('smartis_ocr_button'),
                      tooltip: strings.smartisOcrButton,
                      icon: const Icon(Icons.document_scanner_outlined),
                      onPressed: uiState.isBusy ? null : _captureOcrIntoDraft,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('smartis_ocr_chip_button'),
                      onPressed: uiState.isBusy ? null : _captureOcrIntoDraft,
                      icon: const Icon(Icons.photo_camera_outlined, size: 18),
                      label: Text(strings.smartisOcrButton),
                    ),
                    FilledButton.icon(
                      key: const Key('smartis_interpret_button'),
                      onPressed: uiState.isBusy ? null : () => _submitCommand(),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: Text(strings.smartisInterpretCta),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          strings.smartisQuickCommandsTitle,
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (var i = 0; i < chips.length; i++)
              ActionChip(
                key: Key('smartis_quick_chip_$i'),
                avatar: const Icon(Icons.bolt_rounded, size: 16),
                label: Text(
                  chips[i],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onPressed: uiState.isBusy ? null : () => _submitCommand(chips[i]),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (activeProposal != null)
          _ProposalPreviewCard(
            proposal: activeProposal,
            strings: strings,
            isBusy: uiState.isBusy,
            onConfirm: () => _confirmProposal(activeProposal),
            onReject: () => _rejectProposal(activeProposal),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  Icon(
                    Icons.verified_user_outlined,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(strings.smartisNoProposalsYet)),
                ],
              ),
            ),
          ),
        if (history.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(
            strings.smartisRecentProposalsTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          for (final item in history)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(_statusIcon(item.status)),
                title: Text(strings.smartisIntentName(item.intent)),
                subtitle: Text(
                  item.previewSummary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Chip(
                  label: Text(
                    strings.smartisProposalStatusName(item.status),
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildSignalsTab(
    BuildContext context,
    AppStrings strings,
    SmartisUiState uiState,
  ) {
    final filtered = uiState.signals
        .where((s) => s.status == _signalFilter)
        .toList(growable: false);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilterChip(
                    key: const Key('smartis_signal_filter_active'),
                    label: Text(strings.smartisFilterActive),
                    selected: _signalFilter == 'active',
                    onSelected: (_) => setState(() => _signalFilter = 'active'),
                  ),
                  FilterChip(
                    key: const Key('smartis_signal_filter_resolved'),
                    label: Text(strings.filterResolved),
                    selected: _signalFilter == 'resolved',
                    onSelected: (_) =>
                        setState(() => _signalFilter = 'resolved'),
                  ),
                  FilterChip(
                    key: const Key('smartis_signal_filter_dismissed'),
                    label: Text(strings.filterDismissed),
                    selected: _signalFilter == 'dismissed',
                    onSelected: (_) =>
                        setState(() => _signalFilter = 'dismissed'),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              key: const Key('smartis_run_advisor_button'),
              onPressed: uiState.isBusy ? null : _runAdvisor,
              icon: const Icon(Icons.radar_rounded, size: 18),
              label: Text(strings.smartisRunAdvisorCta),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (filtered.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Icon(
                    Icons.check_circle_outline_rounded,
                    size: 40,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    strings.smartisSignalsEmpty,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          )
        else
          for (final sig in filtered)
            _SignalCard(
              signal: sig,
              strings: strings,
              isBusy: uiState.isBusy,
              onResolve: () => _resolveSignal(sig),
              onDismiss: () => _dismissSignal(sig),
              onAcceptProposal: sig.isActionable
                  ? () => _acceptSignalProposal(sig)
                  : null,
            ),
      ],
    );
  }

  static IconData _statusIcon(String status) {
    return switch (status) {
      'executed' => Icons.check_circle_rounded,
      'rejected' => Icons.cancel_outlined,
      'failed' => Icons.error_outline_rounded,
      'expired' => Icons.timer_off_outlined,
      _ => Icons.pending_actions_rounded,
    };
  }
}

class _StatusHeaderCard extends StatelessWidget {
  const _StatusHeaderCard({
    required this.uiState,
    required this.strings,
    required this.onPairHost,
    required this.onRefreshHost,
  });

  final SmartisUiState uiState;
  final AppStrings strings;
  final VoidCallback onPairHost;
  final VoidCallback onRefreshHost;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isHostAi = uiState.mode == SmartisConnectionMode.hostAi;
    final isHostDet = uiState.mode == SmartisConnectionMode.hostDeterministic;

    final pillLabel = isHostAi
        ? strings.smartisModeHostAi
        : (isHostDet
            ? strings.smartisModeHostDeterministic
            : strings.smartisModeOffline);

    final pillBg = isHostAi
        ? scheme.primaryContainer
        : (isHostDet
            ? scheme.secondaryContainer
            : scheme.surfaceContainerHighest);
    final pillFg = isHostAi
        ? scheme.onPrimaryContainer
        : (isHostDet
            ? scheme.onSecondaryContainer
            : scheme.onSurfaceVariant);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        key: const Key('smartis_status_pill'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: pillBg,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: pillFg.withValues(alpha: 0.2),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isHostAi
                                  ? Icons.auto_awesome_rounded
                                  : (isHostDet
                                      ? Icons.dns_rounded
                                      : Icons.offline_bolt_rounded),
                              size: 15,
                              color: pillFg,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                pillLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .labelMedium
                                    ?.copyWith(
                                      color: pillFg,
                                      fontWeight: FontWeight.w700,
                                    ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (uiState.hostName != null)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: Text(
                            uiState.hostName!,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        key: const Key('smartis_refresh_host_button'),
                        tooltip: strings.smartisReconnectHostCta,
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.refresh_rounded, size: 20),
                        onPressed: uiState.isBusy ? null : onRefreshHost,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: FilledButton.tonalIcon(
                          key: const Key('smartis_pair_host_button'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 38),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                          ),
                          onPressed: uiState.isBusy ? null : onPairHost,
                          icon: const Icon(
                            Icons.qr_code_scanner_rounded,
                            size: 16,
                          ),
                          label: Text(
                            strings.smartisPairHostCta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                uiState.failedOpenFromHost
                    ? strings.smartisFailOpenBanner
                    : (uiState.isConnectedToHost
                        ? strings.smartisHostConnectedHint
                        : strings.smartisOfflineHint),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: uiState.failedOpenFromHost
                          ? scheme.error
                          : scheme.onSurfaceVariant,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProposalPreviewCard extends StatelessWidget {
  const _ProposalPreviewCard({
    required this.proposal,
    required this.strings,
    required this.isBusy,
    required this.onConfirm,
    required this.onReject,
  });

  final SmartisProposalView proposal;
  final AppStrings strings;
  final bool isBusy;
  final VoidCallback onConfirm;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canConfirm = proposal.isPending && !isBusy;
    final canReject =
        proposal.status == 'proposed' && proposal.id.isNotEmpty && !isBusy;

    final accent = proposal.isHighRisk ? scheme.error : scheme.primary;
    final badgeBg =
        proposal.isHighRisk ? scheme.errorContainer : scheme.primaryContainer;
    final badgeFg = proposal.isHighRisk
        ? scheme.onErrorContainer
        : scheme.onPrimaryContainer;

    return Card(
      key: const Key('smartis_proposal_preview_card'),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: accent.withValues(alpha: 0.75),
          width: 1.4,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: badgeBg,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    proposal.isHighRisk
                        ? Icons.warning_amber_rounded
                        : Icons.fact_check_outlined,
                    size: 18,
                    color: badgeFg,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    strings.smartisProposalPreviewTitle,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: proposal.isFromLlm
                        ? scheme.primaryContainer
                        : scheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: proposal.isFromLlm
                          ? scheme.primary.withValues(alpha: 0.25)
                          : scheme.outlineVariant,
                    ),
                  ),
                  child: Text(
                    proposal.isFromLlm
                        ? strings.smartisSourceLlm
                        : strings.smartisSourceOffline,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: proposal.isFromLlm
                              ? scheme.onPrimaryContainer
                              : scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Chip(
                  visualDensity: VisualDensity.compact,
                  avatar: Icon(Icons.category_outlined,
                      size: 15, color: scheme.primary),
                  label: Text(strings.smartisIntentName(proposal.intent)),
                ),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    strings.smartisProposalStatusName(proposal.status),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainer,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.smartisSummaryLabel,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    proposal.previewSummary,
                    key: const Key('smartis_proposal_summary_text'),
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                  ),
                ],
              ),
            ),
            if (proposal.draftStatus != 'ready') ...[
              const SizedBox(height: 8),
              Text(
                strings.smartisDraftNeedsClarification,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.error),
              ),
              if (proposal.candidates.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  proposal.candidates.join(', '),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
            if (proposal.isHighRisk) ...[
              const SizedBox(height: 10),
              Container(
                key: const Key('smartis_high_risk_warning'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(Icons.shield_outlined, color: scheme.onErrorContainer),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        strings.smartisHighRiskWarning,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onErrorContainer,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (proposal.isPending) ...[
              const SizedBox(height: 10),
              Text(
                strings.smartisNoMutationYetNotice,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w500,
                    ),
              ),
            ],
            if (proposal.expiresAt.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(
                    Icons.schedule_rounded,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${strings.smartisExpiresLabel}: ${_formatShortIso(proposal.expiresAt)}',
                    key: const Key('smartis_proposal_expiry_text'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ],
            if (proposal.status == 'proposed' && proposal.id.isNotEmpty) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('smartis_reject_proposal_button'),
                      onPressed: canReject ? onReject : null,
                      icon: const Icon(Icons.close_rounded, size: 18),
                      label: Text(strings.smartisRejectCta),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('smartis_confirm_proposal_button'),
                      onPressed: canConfirm ? onConfirm : null,
                      icon: const Icon(Icons.check_rounded, size: 18),
                      label: Text(strings.smartisConfirmCta),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  static String _formatShortIso(String iso) {
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} $hh:$mm';
  }
}

class _SignalCard extends StatelessWidget {
  const _SignalCard({
    required this.signal,
    required this.strings,
    required this.isBusy,
    required this.onResolve,
    required this.onDismiss,
    this.onAcceptProposal,
  });

  final SmartisSignalView signal;
  final AppStrings strings;
  final bool isBusy;
  final VoidCallback onResolve;
  final VoidCallback onDismiss;
  final VoidCallback? onAcceptProposal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isCritical = signal.severity == 'critical';
    final isWarning = signal.severity == 'warning';
    final accent = isCritical
        ? scheme.error
        : (isWarning ? scheme.tertiary : scheme.primary);

    return Card(
      key: Key('smartis_signal_card_${signal.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    isCritical
                        ? Icons.error_rounded
                        : (isWarning
                            ? Icons.warning_amber_rounded
                            : Icons.info_outline_rounded),
                    color: accent,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    strings.smartisSignalKindName(signal.kind),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(
                    strings.smartisSeverityName(signal.severity),
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: accent,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              signal.reason,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            ),
            if (signal.isActive) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (onAcceptProposal != null)
                    FilledButton.tonalIcon(
                      key: Key('smartis_signal_accept_${signal.id}'),
                      onPressed: isBusy ? null : onAcceptProposal,
                      icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                      label: Text(strings.smartisAcceptSignalProposalCta),
                    ),
                  FilledButton.icon(
                    key: Key('smartis_signal_resolve_${signal.id}'),
                    onPressed: isBusy ? null : onResolve,
                    icon: const Icon(Icons.check_rounded, size: 16),
                    label: Text(strings.smartisResolveSignalCta),
                  ),
                  OutlinedButton.icon(
                    key: Key('smartis_signal_dismiss_${signal.id}'),
                    onPressed: isBusy ? null : onDismiss,
                    icon: const Icon(Icons.close_rounded, size: 16),
                    label: Text(strings.smartisDismissSignalCta),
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
