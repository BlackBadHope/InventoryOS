import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_sync/inventory_sync.dart';

import '../../app/l10n/app_strings.dart';
import '../../state/inventory_controller.dart';
import '../../state/preferences_provider.dart';
import '../../state/sync_controller.dart';
import '../shared/ui_feedback.dart';
import 'conflict_resolution_view.dart';
import 'pair_device_sheet.dart';
import 'pairing_qr_sheet.dart';

/// Local-First Sync & Devices screen wired directly to real `LanSyncServer`,
/// `WifiLanTransport`, `BleMeshTransport`, `SyncTransportOrchestrator`,
/// `PairedPeerRegistry`, and `E2eeSpaceCipher`.
class SyncScreen extends ConsumerWidget {
  const SyncScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final invAsync = ref.watch(inventoryControllerProvider);
    final syncAsync = ref.watch(syncControllerProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(s.syncTitle),
        actions: [
          IconButton(
            key: const Key('sync_scan_nearby_button'),
            tooltip: s.scanNearby,
            icon: const Icon(Icons.radar_rounded),
            onPressed: () =>
                ref.read(syncControllerProvider.notifier).scanNearbyPeers(),
          ),
        ],
      ),
      body: syncAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(formatErrorMessage(err), textAlign: TextAlign.center),
          ),
        ),
        data: (syncState) {
          final snapshot = invAsync.valueOrNull;
          return _SyncScreenBody(
            syncState: syncState,
            snapshot: snapshot,
            strings: s,
          );
        },
      ),
    );
  }
}

class _SyncScreenBody extends ConsumerWidget {
  const _SyncScreenBody({
    required this.syncState,
    required this.snapshot,
    required this.strings,
  });

  final SyncUiState syncState;
  final InventorySnapshot? snapshot;
  final AppStrings strings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = strings;
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(syncControllerProvider.notifier);
    final openConflicts = snapshot?.openSyncConflicts.length ?? 0;
    final activeNodes = snapshot?.nodes.where((n) => !n.deleted).toList() ?? [];

    return ListView(
      key: const Key('sync_screen_list'),
      padding: const EdgeInsets.all(16),
      children: [
        // 1. Overview & Conflict attention card (if any)
        if (openConflicts > 0) ...[
          Card(
            key: const Key('sync_screen_conflict_card'),
            color: scheme.errorContainer,
            child: ListTile(
              leading: Icon(Icons.sync_problem_rounded,
                  color: scheme.onErrorContainer),
              title: Text(
                s.syncConflictAttention(openConflicts),
                style: TextStyle(
                  color: scheme.onErrorContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
              trailing: FilledButton(
                key: const Key('sync_screen_open_conflicts_btn'),
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const ConflictResolutionScreen(),
                    ),
                  );
                },
                child: Text(s.syncOpenConflicts),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],

        // 2. Local Sync Host + 1-Tap QR Pairing Card
        Card(
          key: const Key('local_host_card'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: syncState.isHostRunning
                            ? scheme.primaryContainer
                            : scheme.surfaceContainer,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        syncState.isHostRunning
                            ? Icons.wifi_tethering_rounded
                            : Icons.wifi_tethering_off_rounded,
                        size: 20,
                        color: syncState.isHostRunning
                            ? scheme.onPrimaryContainer
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.localHostSection,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: syncState.isHostRunning
                                      ? scheme.primary
                                      : scheme.outline,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  syncState.isHostRunning
                                      ? s.localHostRunning
                                      : s.localHostStopped,
                                  key: const Key('local_host_status_text'),
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                        color: syncState.isHostRunning
                                            ? scheme.primary
                                            : scheme.onSurfaceVariant,
                                        fontWeight: FontWeight.w600,
                                      ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      key: const Key('local_host_toggle'),
                      value: syncState.isHostRunning,
                      onChanged: (enable) async {
                        try {
                          if (enable) {
                            await notifier.startLocalHost();
                          } else {
                            await notifier.stopLocalHost();
                          }
                        } catch (e) {
                          if (context.mounted) {
                            showFeedbackSnack(
                              context,
                              formatErrorMessage(e),
                              isError: true,
                            );
                          }
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  s.syncSubtitle,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
                if (syncState.statusSnapshot.upgradedFromBleToWifi) ...[
                  const SizedBox(height: 10),
                  Chip(
                    key: const Key('sync_ble_upgraded_chip'),
                    avatar: Icon(Icons.upgrade_rounded,
                        size: 18, color: scheme.primary),
                    label: Text(s.syncUpgradedToWifi),
                  ),
                ] else if (syncState.hasBleActive && !syncState.hasWifiActive) ...[
                  const SizedBox(height: 10),
                  Chip(
                    key: const Key('sync_ble_fallback_chip'),
                    avatar: Icon(Icons.bluetooth_connected_rounded,
                        size: 18, color: scheme.primary),
                    label: Text(s.syncBleFallbackActive),
                  ),
                ],
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      key: const Key('show_pairing_qr_button'),
                      onPressed: () => _openShowPairingQr(context, ref),
                      icon: const Icon(Icons.qr_code_2_rounded),
                      label: Text(s.showPairingQr),
                    ),
                    FilledButton.tonalIcon(
                      key: const Key('pair_device_qr_button'),
                      onPressed: () => _openPairDeviceSheet(context, ref),
                      icon: const Icon(Icons.qr_code_scanner_rounded),
                      label: Text(s.pairDeviceQr),
                    ),
                    if (syncState.activePairedCount > 0)
                      OutlinedButton.icon(
                        key: const Key('sync_all_peers_button'),
                        onPressed: syncState.isSyncing
                            ? null
                            : () async {
                                try {
                                  await notifier.syncAllPeers();
                                  if (context.mounted) {
                                    showFeedbackSnack(context, s.syncCompleted);
                                  }
                                } catch (e) {
                                  if (context.mounted) {
                                    showFeedbackSnack(
                                      context,
                                      formatErrorMessage(e),
                                      isError: true,
                                    );
                                  }
                                }
                              },
                        icon: const Icon(Icons.sync_rounded),
                        label: Text(s.syncAllNow),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // 3. Paired Devices Section
        Text(
          s.pairedDevicesSection,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        if (syncState.pairedPeers.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                s.noPairedDevices,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
            ),
          )
        else
          for (final peer in syncState.pairedPeers)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _PairedPeerCard(peer: peer, strings: s),
            ),

        const SizedBox(height: 16),

        // 4. Nearby Unpaired Devices Section
        Text(
          s.nearbyDevicesSection,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        if (syncState.nearbyPeers.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                s.noNearbyDevices,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
            ),
          )
        else
          for (final nearby in syncState.nearbyPeers)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _NearbyPeerCard(peer: nearby, strings: s),
            ),

        const SizedBox(height: 16),

        // 5. Private Spaces (E2EE AES-256-GCM) Section
        Text(
          s.e2eeSectionTitle,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(
          s.e2eeSectionSubtitle,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
        ),
        const SizedBox(height: 8),
        if (activeNodes.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(s.emptyState),
            ),
          )
        else
          Card(
            key: const Key('e2ee_spaces_card'),
            child: Column(
              children: [
                for (var i = 0; i < activeNodes.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  SwitchListTile(
                    key: Key('e2ee_toggle_${activeNodes[i].id}'),
                    secondary: Icon(
                      syncState.e2eeSpaceIds.contains(activeNodes[i].id)
                          ? Icons.lock_rounded
                          : Icons.lock_open_rounded,
                      color: syncState.e2eeSpaceIds.contains(activeNodes[i].id)
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    title: Text(activeNodes[i].name),
                    subtitle: Text(
                      syncState.e2eeSpaceIds.contains(activeNodes[i].id)
                          ? s.e2eeBadge
                          : s.nodeKindName(activeNodes[i].kind.name),
                    ),
                    value: syncState.e2eeSpaceIds.contains(activeNodes[i].id),
                    onChanged: (enabled) async {
                      await notifier.toggleSpaceE2ee(
                          activeNodes[i].id, enabled);
                    },
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _openShowPairingQr(BuildContext context, WidgetRef ref) async {
    final notifier = ref.read(syncControllerProvider.notifier);
    try {
      final offer = await notifier.createPairingOffer();
      if (!context.mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => PairingQrSheet(
          initialQrUri: offer.encodeUri(),
          initialExpiresAt: offer.expiresAt,
          onRegenerate: () async {
            final fresh = await notifier.createPairingOffer();
            return (qrUri: fresh.encodeUri(), expiresAt: fresh.expiresAt);
          },
        ),
      );
      await notifier.refreshStatus();
    } catch (e) {
      if (context.mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _openPairDeviceSheet(BuildContext context, WidgetRef ref) async {
    final notifier = ref.read(syncControllerProvider.notifier);
    final s = ref.read(stringsProvider);
    final paired = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => PairDeviceSheet(
        onPairPayload: (uri) async {
          await notifier.pairWithQrUri(uri);
        },
      ),
    );
    if (paired == true && context.mounted) {
      showFeedbackSnack(context, s.pairSuccess);
    }
  }
}

class _PairedPeerCard extends ConsumerWidget {
  const _PairedPeerCard({
    required this.peer,
    required this.strings,
  });

  final PairedPeerUiEntry peer;
  final AppStrings strings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = strings;
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(syncControllerProvider.notifier);
    final isSyncing = ref.watch(syncControllerProvider).valueOrNull?.isSyncing ?? false;

    final transportLabel = (peer.hasWifiLan && peer.hasBle)
        ? s.syncTransportWifiAndBle
        : peer.hasWifiLan
            ? s.syncTransportWifiShort
            : s.syncTransportBleShort;

    final transportIcon = (peer.hasWifiLan && peer.hasBle)
        ? Icons.hub_rounded
        : peer.hasWifiLan
            ? Icons.wifi_rounded
            : Icons.bluetooth_rounded;

    return Card(
      key: Key('paired_peer_card_${peer.deviceId}'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: peer.isRevoked
                        ? scheme.errorContainer
                        : scheme.primaryContainer.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    peer.isRevoked ? Icons.block_rounded : Icons.devices_rounded,
                    size: 18,
                    color: peer.isRevoked
                        ? scheme.onErrorContainer
                        : scheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        peer.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        peer.lastSyncedAt != null
                            ? '${s.lastSyncedLabel}: ${_formatTime(peer.lastSyncedAt!)}'
                            : s.neverSyncedLabel,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                      ),
                    ],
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
                  key: Key('peer_transport_badge_${peer.deviceId}'),
                  avatar: Icon(transportIcon, size: 15, color: scheme.primary),
                  label: Text(transportLabel),
                  visualDensity: VisualDensity.compact,
                ),
                if (peer.isE2eeProtected)
                  Chip(
                    key: Key('peer_e2ee_badge_${peer.deviceId}'),
                    avatar: Icon(Icons.lock_rounded,
                        size: 15, color: scheme.primary),
                    label: Text(s.e2eeBadge),
                    visualDensity: VisualDensity.compact,
                  ),
                if (peer.upgradedFromBleToWifi)
                  Chip(
                    key: Key('peer_upgraded_badge_${peer.deviceId}'),
                    avatar: Icon(Icons.upgrade_rounded,
                        size: 15, color: scheme.primary),
                    label: Text(s.syncUpgradedToWifi),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            if (!peer.isRevoked) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (peer.canSyncOutbound)
                    FilledButton.tonalIcon(
                      key: Key('peer_sync_now_${peer.deviceId}'),
                      onPressed: isSyncing
                          ? null
                          : () async {
                              try {
                                await notifier.syncWithPeer(peer.deviceId);
                                if (context.mounted) {
                                  showFeedbackSnack(context, s.syncCompleted);
                                }
                              } catch (e) {
                                if (context.mounted) {
                                  showFeedbackSnack(
                                    context,
                                    formatErrorMessage(e),
                                    isError: true,
                                  );
                                }
                              }
                            },
                      icon: const Icon(Icons.sync_rounded, size: 18),
                      label: Text(s.syncNow),
                    ),
                  OutlinedButton.icon(
                    key: Key('peer_revoke_${peer.deviceId}'),
                    onPressed: () async {
                      await notifier.revokeDevice(peer.deviceId);
                      if (context.mounted) {
                        showFeedbackSnack(context, s.deviceRevoked);
                      }
                    },
                    icon: Icon(Icons.link_off_rounded,
                        size: 18, color: scheme.error),
                    label: Text(
                      s.revokeDevice,
                      style: TextStyle(color: scheme.error),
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

  static String _formatTime(DateTime dt) {
    final local = dt.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final ss = local.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }
}

class _NearbyPeerCard extends StatelessWidget {
  const _NearbyPeerCard({
    required this.peer,
    required this.strings,
  });

  final OrchestratedPeer peer;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final s = strings;
    final transportLabel = (peer.hasWifiLan && peer.hasBle)
        ? s.syncTransportWifiAndBle
        : peer.hasWifiLan
            ? s.syncTransportWifiShort
            : s.syncTransportBleShort;

    return Card(
      key: Key('nearby_peer_card_${peer.deviceId}'),
      child: ListTile(
        leading: Icon(
          peer.hasWifiLan ? Icons.wifi_rounded : Icons.bluetooth_rounded,
        ),
        title: Text(peer.displayName ?? peer.deviceId),
        trailing: Chip(
          label: Text(transportLabel),
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }
}
