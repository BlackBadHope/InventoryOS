import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/enterprise/enterprise_panel.dart';
import '../../features/home/home_views.dart';
import '../../features/manager/manager_views.dart';
import '../../features/pos/pos_screen.dart';
import '../../features/shared/settings_sheet.dart';
import '../../features/smartis/smartis_screen.dart';
import '../../features/sync/conflict_resolution_view.dart';
import '../../features/sync/sync_screen.dart';
import '../../features/sync/sync_status_banner.dart';
import '../../features/warehouse/warehouse_views.dart';
import '../../state/inventory_controller.dart';
import '../../state/preferences_provider.dart';
import '../../state/smartis_controller.dart';
import '../l10n/app_strings.dart';
import 'ui_mode.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  final Map<UiMode, int> _tabByMode = {
    UiMode.home: 0,
    UiMode.warehouse: 0,
    UiMode.pos: 0,
    UiMode.manager: 0,
  };

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(uiModeProvider);
    final strings = ref.watch(stringsProvider);
    final asyncSnap = ref.watch(inventoryControllerProvider);
    final tabIndex = _tabByMode[mode] ?? 0;

    return asyncSnap.when(
      loading: () => Scaffold(
        appBar: AppBar(title: Text(strings.appTitle)),
        body: const Center(child: CircularProgressIndicator()),
      ),
      error: (err, st) => Scaffold(
        appBar: AppBar(title: Text(strings.appTitle)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline_rounded,
                    size: 48, color: Theme.of(context).colorScheme.error),
                const SizedBox(height: 12),
                Text('$err', textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => ref.invalidate(inventoryControllerProvider),
                  child: Text(strings.refresh),
                ),
              ],
            ),
          ),
        ),
      ),
      data: (snapshot) {
        final smartisAsync = ref.watch(smartisControllerProvider);
        final unreadSignals = smartisAsync.valueOrNull?.activeSignalCount ?? 0;

        final destinations = _destinationsFor(mode, strings, unreadSignals);
        final safeIndex = tabIndex.clamp(0, destinations.length - 1);

        final body = _buildModeBody(mode, safeIndex, snapshot);
        final useRail = MediaQuery.sizeOf(context).width >= 900 && destinations.length > 1;
        final openConflicts = snapshot.openSyncConflicts.length;

        void openSmartisScreen() {
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const SmartisScreen()),
          );
        }

        void openSyncScreen() {
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const SyncScreen()),
          );
        }

        void openConflictsScreen() {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const ConflictResolutionScreen(),
            ),
          );
        }

        final mainContent = Column(
          children: [
            SyncStatusBanner(
              snapshot: snapshot,
              onOpenSyncScreen: openSyncScreen,
              onOpenConflicts: openConflictsScreen,
            ),
            Expanded(child: body),
          ],
        );

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 14,
            title: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    mode.icon,
                    size: 17,
                    color: Theme.of(context).colorScheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        strings.appTitle,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.2,
                              height: 1.1,
                            ),
                      ),
                      Text(
                        strings.modeName(mode),
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: Theme.of(context).colorScheme.primary,
                              height: 1.2,
                            ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                key: const Key('open_smartis_button'),
                tooltip: strings.smartisTitle,
                visualDensity: VisualDensity.compact,
                icon: Badge(
                  key: const Key('smartis_unread_signals_badge'),
                  isLabelVisible: unreadSignals > 0,
                  label: Text('$unreadSignals'),
                  child: const Icon(Icons.auto_awesome_rounded, size: 21),
                ),
                onPressed: openSmartisScreen,
              ),
              IconButton(
                key: const Key('open_sync_button'),
                tooltip: strings.syncTitle,
                visualDensity: VisualDensity.compact,
                icon: Badge(
                  isLabelVisible: openConflicts > 0,
                  label: Text('$openConflicts'),
                  child: const Icon(Icons.sync_rounded, size: 21),
                ),
                onPressed: openSyncScreen,
              ),
              PopupMenuButton<UiMode>(
                key: const Key('mode_switcher_button'),
                tooltip: strings.uiModeLabel,
                icon: const Icon(Icons.grid_view_rounded, size: 21),
                onSelected: (m) => ref.read(uiModeProvider.notifier).setMode(m),
                itemBuilder: (_) => [
                  for (final m in UiMode.values)
                    PopupMenuItem(
                      key: Key('mode_menu_${m.id}'),
                      value: m,
                      child: Row(
                        children: [
                          Icon(
                            m.icon,
                            size: 18,
                            color: m == mode
                                ? Theme.of(context).colorScheme.primary
                                : null,
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              strings.modeName(m),
                              overflow: TextOverflow.ellipsis,
                              style: m == mode
                                  ? TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color:
                                          Theme.of(context).colorScheme.primary,
                                    )
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              IconButton(
                key: const Key('open_settings_button'),
                tooltip: strings.settings,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.tune_rounded, size: 21),
                onPressed: () {
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => SettingsSheet(
                      actorOptions: [
                        for (final u in snapshot.users)
                          (id: u.id, label: '${u.displayName} (${u.id})'),
                      ],
                      activeActorId: snapshot.activeActorId,
                      onActorChanged: (actorId) => ref
                          .read(inventoryControllerProvider.notifier)
                          .setActiveActor(actorId),
                    ),
                  );
                },
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: useRail
              ? Row(
                  children: [
                    NavigationRail(
                      selectedIndex: safeIndex,
                      labelType: NavigationRailLabelType.all,
                      onDestinationSelected: (idx) =>
                          setState(() => _tabByMode[mode] = idx),
                      destinations: [
                        for (final d in destinations)
                          NavigationRailDestination(
                            icon: d.icon,
                            selectedIcon: d.selectedIcon,
                            label: Text(d.label),
                          ),
                      ],
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: mainContent),
                  ],
                )
              : mainContent,
          bottomNavigationBar: !useRail && destinations.length > 1
              ? NavigationBar(
                  key: Key('nav_bar_${mode.id}'),
                  selectedIndex: safeIndex,
                  onDestinationSelected: (idx) =>
                      setState(() => _tabByMode[mode] = idx),
                  destinations: destinations,
                )
              : null,
        );
      },
    );
  }

  List<NavigationDestination> _destinationsFor(
    UiMode mode,
    AppStrings s,
    int unreadSignals,
  ) {
    Widget smartisIcon(bool selected) => Badge(
          isLabelVisible: unreadSignals > 0,
          label: Text('$unreadSignals'),
          child: Icon(
            selected ? Icons.auto_awesome_rounded : Icons.auto_awesome_outlined,
          ),
        );

    return switch (mode) {
      UiMode.home => [
          NavigationDestination(
            key: const Key('nav_home_overview'),
            icon: const Icon(Icons.dashboard_outlined),
            selectedIcon: const Icon(Icons.dashboard_rounded),
            label: s.navOverview,
          ),
          NavigationDestination(
            key: const Key('nav_home_bucket'),
            icon: const Icon(Icons.inbox_outlined),
            selectedIcon: const Icon(Icons.inbox_rounded),
            label: s.navBucket,
          ),
          NavigationDestination(
            key: const Key('nav_home_search'),
            icon: const Icon(Icons.search_outlined),
            selectedIcon: const Icon(Icons.search_rounded),
            label: s.navSearch,
          ),
          NavigationDestination(
            key: const Key('nav_home_trash'),
            icon: const Icon(Icons.delete_outline_rounded),
            selectedIcon: const Icon(Icons.delete_rounded),
            label: s.navTrash,
          ),
          NavigationDestination(
            key: const Key('nav_home_smartis'),
            icon: smartisIcon(false),
            selectedIcon: smartisIcon(true),
            label: s.navSmartis,
          ),
        ],
      UiMode.warehouse => [
          NavigationDestination(
            key: const Key('nav_wh_hierarchy'),
            icon: const Icon(Icons.account_tree_outlined),
            selectedIcon: const Icon(Icons.account_tree_rounded),
            label: s.navHierarchy,
          ),
          NavigationDestination(
            key: const Key('nav_wh_scan'),
            icon: const Icon(Icons.qr_code_scanner_outlined),
            selectedIcon: const Icon(Icons.qr_code_scanner_rounded),
            label: s.navScan,
          ),
          NavigationDestination(
            key: const Key('nav_wh_ops'),
            icon: const Icon(Icons.swap_horiz_outlined),
            selectedIcon: const Icon(Icons.swap_horiz_rounded),
            label: s.navOperations,
          ),
          NavigationDestination(
            key: const Key('nav_wh_stock'),
            icon: const Icon(Icons.inventory_2_outlined),
            selectedIcon: const Icon(Icons.inventory_2_rounded),
            label: s.navStock,
          ),
          NavigationDestination(
            key: const Key('nav_wh_smartis'),
            icon: smartisIcon(false),
            selectedIcon: smartisIcon(true),
            label: s.navSmartis,
          ),
        ],
      UiMode.pos => [
          NavigationDestination(
            key: const Key('nav_pos_terminal'),
            icon: const Icon(Icons.point_of_sale_outlined),
            selectedIcon: const Icon(Icons.point_of_sale_rounded),
            label: s.navPos,
          ),
        ],
      UiMode.manager => [
          NavigationDestination(
            key: const Key('nav_mgr_tasks'),
            icon: const Icon(Icons.task_outlined),
            selectedIcon: const Icon(Icons.task_rounded),
            label: s.navTasks,
          ),
          NavigationDestination(
            key: const Key('nav_mgr_audit'),
            icon: const Icon(Icons.history_outlined),
            selectedIcon: const Icon(Icons.history_rounded),
            label: s.navAudit,
          ),
          NavigationDestination(
            key: const Key('nav_mgr_integrity'),
            icon: const Icon(Icons.verified_user_outlined),
            selectedIcon: const Icon(Icons.verified_user_rounded),
            label: s.navIntegrity,
          ),
          NavigationDestination(
            key: const Key('nav_mgr_backup'),
            icon: const Icon(Icons.backup_outlined),
            selectedIcon: const Icon(Icons.backup_rounded),
            label: s.navBackup,
          ),
          NavigationDestination(
            key: const Key('nav_mgr_conflicts'),
            icon: const Icon(Icons.sync_problem_outlined),
            selectedIcon: const Icon(Icons.sync_problem_rounded),
            label: s.navConflicts,
          ),
          NavigationDestination(
            key: const Key('nav_mgr_enterprise'),
            icon: const Icon(Icons.admin_panel_settings_outlined),
            selectedIcon: const Icon(Icons.admin_panel_settings_rounded),
            label: s.navEnterprise,
          ),
        ],
    };
  }

  Widget _buildModeBody(UiMode mode, int index, InventorySnapshot snapshot) {
    return switch (mode) {
      UiMode.home => switch (index) {
          0 => HomeOverviewTab(
              snapshot: snapshot,
              onJumpTab: (t) => setState(() => _tabByMode[UiMode.home] = t),
            ),
          1 => HomeBucketTab(snapshot: snapshot),
          2 => HomeSearchTab(snapshot: snapshot),
          3 => HomeTrashTab(snapshot: snapshot),
          _ => SmartisWorkbenchView(snapshot: snapshot),
        },
      UiMode.warehouse => switch (index) {
          0 => WarehouseHierarchyTab(snapshot: snapshot),
          1 => WarehouseScannerTab(snapshot: snapshot),
          2 => WarehouseOperationsTab(snapshot: snapshot),
          3 => WarehouseStockTab(snapshot: snapshot),
          _ => SmartisWorkbenchView(snapshot: snapshot),
        },
      UiMode.pos => PosScreen(snapshot: snapshot),
      UiMode.manager => switch (index) {
          0 => ManagerTasksTab(snapshot: snapshot),
          1 => ManagerAuditTab(snapshot: snapshot),
          2 => ManagerIntegrityTab(snapshot: snapshot),
          3 => ManagerBackupTab(snapshot: snapshot),
          4 => ConflictResolutionView(snapshot: snapshot),
          _ => EnterprisePanel(snapshot: snapshot),
        },
    };
  }
}
