import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_sync/inventory_sync.dart';

import '../../app/l10n/app_strings.dart';
import '../../state/inventory_controller.dart';
import '../../state/preferences_provider.dart';
import '../../state/sync_controller.dart';

/// Calm, zero-jargon local-first Sync Status Banner displayed across the app shell.
/// Never shows raw URLs, ports, or internal revisions in the primary header.
class SyncStatusBanner extends ConsumerWidget {
  const SyncStatusBanner({
    super.key,
    required this.snapshot,
    required this.onOpenSyncScreen,
    required this.onOpenConflicts,
  });

  final InventorySnapshot snapshot;
  final VoidCallback onOpenSyncScreen;
  final VoidCallback onOpenConflicts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final syncAsync = ref.watch(syncControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final openConflicts = snapshot.openSyncConflicts.length;

    final syncState = syncAsync.valueOrNull;
    final status = syncState?.statusSnapshot;

    final bool hasConflicts = openConflicts > 0;
    final bool isSyncing = syncState?.isSyncing ?? false;
    final bool hasWifi = syncState?.hasWifiActive ?? false;
    final bool hasBle = syncState?.hasBleActive ?? false;
    final bool upgraded = status?.upgradedFromBleToWifi ?? false;
    final int peerCount = syncState?.nearbyDeviceCount ?? 0;
    final bool isConnected = peerCount > 0 || hasWifi || hasBle;
    final bool isSynced = isConnected &&
        (status?.state == SyncConnectionState.synced ||
            status?.lastSyncedAt != null);

    final Color containerColor = hasConflicts
        ? scheme.errorContainer
        : (isSyncing || isSynced || hasWifi || hasBle)
            ? scheme.primaryContainer.withValues(alpha: 0.42)
            : scheme.surfaceContainerLow;

    final Color fgColor = hasConflicts
        ? scheme.onErrorContainer
        : (hasWifi || hasBle || isSynced)
            ? scheme.onPrimaryContainer
            : scheme.onSurfaceVariant;

    final IconData leadingIcon = hasConflicts
        ? Icons.sync_problem_rounded
        : isSyncing
            ? Icons.sync_rounded
            : (hasWifi && hasBle)
                ? Icons.hub_rounded
                : hasWifi
                    ? Icons.wifi_rounded
                    : hasBle
                        ? Icons.bluetooth_connected_rounded
                        : Icons.cloud_off_rounded;

    final String primaryLabel = _buildPrimaryLabel(
      s: s,
      openConflicts: openConflicts,
      isSyncing: isSyncing,
      status: status,
      peerCount: peerCount,
      hasWifi: hasWifi,
      hasBle: hasBle,
    );

    final String? transportBadge = _buildTransportBadge(
      s: s,
      hasWifi: hasWifi,
      hasBle: hasBle,
      upgraded: upgraded,
    );

    return Material(
      key: const Key('sync_status_banner'),
      color: containerColor,
      shape: Border(
        bottom: BorderSide(color: scheme.outlineVariant, width: 1),
      ),
      child: InkWell(
        onTap: hasConflicts ? onOpenConflicts : onOpenSyncScreen,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: fgColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Icon(leadingIcon, size: 15, color: fgColor),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      primaryLabel,
                      key: const Key('sync_status_banner_label'),
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: fgColor,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                    ),
                    if (transportBadge != null)
                      Container(
                        key: const Key('sync_status_transport_badge'),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: scheme.surface.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: scheme.outlineVariant,
                            width: 1,
                          ),
                        ),
                        child: Text(
                          transportBadge,
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                color: scheme.onSurface,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                  ],
                ),
              ),
              if (hasConflicts)
                TextButton(
                  key: const Key('sync_banner_review_conflicts'),
                  onPressed: onOpenConflicts,
                  style: TextButton.styleFrom(
                    foregroundColor: fgColor,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Text(s.syncOpenConflicts),
                ),
              TextButton.icon(
                key: const Key('sync_banner_open_devices'),
                onPressed: onOpenSyncScreen,
                style: TextButton.styleFrom(
                  foregroundColor: fgColor,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                icon: const Icon(Icons.devices_rounded, size: 15),
                label: Text(s.syncOpenDevices),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _buildPrimaryLabel({
    required AppStrings s,
    required int openConflicts,
    required bool isSyncing,
    required SyncStatusSnapshot? status,
    required int peerCount,
    required bool hasWifi,
    required bool hasBle,
  }) {
    if (openConflicts > 0) {
      return s.syncConflictAttention(openConflicts);
    }
    if (isSyncing) {
      return s.syncStatusSyncing;
    }
    final bool isConnected = peerCount > 0 || hasWifi || hasBle;
    if (!isConnected) {
      return s.syncStatusOffline;
    }
    if (status?.state == SyncConnectionState.synced || status?.lastSyncedAt != null) {
      return s.syncSyncedWithPeers(peerCount);
    }
    if (hasWifi) {
      return peerCount > 0
          ? '${s.syncTransportWifi} · ${s.syncDevicesNearbyCount(peerCount)}'
          : s.syncStatusWifiLan;
    }
    if (hasBle) {
      return peerCount > 0
          ? '${s.syncTransportBle} · ${s.syncDevicesNearbyCount(peerCount)}'
          : s.syncStatusBleNearby;
    }
    return s.syncStatusOffline;
  }

  String? _buildTransportBadge({
    required AppStrings s,
    required bool hasWifi,
    required bool hasBle,
    required bool upgraded,
  }) {
    if (!hasWifi && !hasBle) return null;
    if (upgraded) return s.syncUpgradedToWifi;
    if (hasWifi && hasBle) return s.syncTransportWifiAndBle;
    if (hasWifi) return s.syncTransportWifi;
    if (hasBle) return s.syncTransportBle;
    return null;
  }
}
