import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_enterprise/inventory_enterprise.dart';

import '../../app/l10n/app_strings.dart';
import '../../state/inventory_controller.dart';
import '../../state/pos_controller.dart';
import '../../state/preferences_provider.dart';
import '../shared/ui_feedback.dart';

class EnterprisePanel extends ConsumerStatefulWidget {
  const EnterprisePanel({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  ConsumerState<EnterprisePanel> createState() => _EnterprisePanelState();
}

class _EnterprisePanelState extends ConsumerState<EnterprisePanel> {
  late final TextEditingController _allowedSsidsCtrl;
  late final TextEditingController _graceMinutesCtrl;
  late final TextEditingController _radiusMetersCtrl;
  late final TextEditingController _currentSsidCtrl;
  late final TextEditingController _currentCoordsCtrl;
  late final TextEditingController _erpCsvCtrl;

  bool _enforcePerimeter = false;
  bool _exemptOwnerAdmin = true;
  bool _readingTelemetry = false;
  AuditExportFormat _auditFormat = AuditExportFormat.jsonl;

  @override
  void initState() {
    super.initState();
    final posState = ref.read(posControllerProvider);
    final zone = posState.accessPolicy.geofenceZones.isNotEmpty
        ? posState.accessPolicy.geofenceZones.first
        : GeofenceZone(
            lat: PosController.defaultStoreLat,
            lon: PosController.defaultStoreLon,
            radiusMeters: 150,
          );
    _enforcePerimeter = posState.enforcePerimeter;
    _exemptOwnerAdmin = posState.accessPolicy.exemptRoles.isNotEmpty;
    _allowedSsidsCtrl =
        TextEditingController(text: posState.accessPolicy.allowedSsids.join(', '));
    _graceMinutesCtrl = TextEditingController(
      text: (posState.accessPolicy.gracePeriodSeconds / 60).round().toString(),
    );
    _radiusMetersCtrl =
        TextEditingController(text: zone.radiusMeters.toStringAsFixed(0));
    _currentSsidCtrl =
        TextEditingController(text: posState.deviceContext.wifiSsid ?? '');
    _currentCoordsCtrl = TextEditingController(
      text:
          '${(posState.deviceContext.gpsLat ?? zone.lat).toStringAsFixed(4)}, '
          '${(posState.deviceContext.gpsLon ?? zone.lon).toStringAsFixed(4)}',
    );
    _erpCsvCtrl = TextEditingController(text: posState.lastErpCsv ?? '');
  }

  @override
  void dispose() {
    _allowedSsidsCtrl.dispose();
    _graceMinutesCtrl.dispose();
    _radiusMetersCtrl.dispose();
    _currentSsidCtrl.dispose();
    _currentCoordsCtrl.dispose();
    _erpCsvCtrl.dispose();
    super.dispose();
  }

  void _syncTelemetryInputsFromState() {
    final ctx = ref.read(posControllerProvider).deviceContext;
    _currentSsidCtrl.text = ctx.wifiSsid ?? '';
    if (ctx.gpsLat != null && ctx.gpsLon != null) {
      _currentCoordsCtrl.text =
          '${ctx.gpsLat!.toStringAsFixed(4)}, ${ctx.gpsLon!.toStringAsFixed(4)}';
    }
  }

  Future<void> _readLiveTelemetry(BuildContext context, AppStrings s) async {
    if (_readingTelemetry) return;
    setState(() => _readingTelemetry = true);
    try {
      final ctrl = ref.read(posControllerProvider.notifier);
      final telemetry = await ctrl.readLiveDeviceTelemetry();
      if (!mounted) return;
      if (telemetry.hasAnyLiveSignal) {
        _syncTelemetryInputsFromState();
      }
      final status = ref.read(posControllerProvider).lastHardwareStatus ??
          (telemetry.hasAnyLiveSignal
              ? s.enterprisePerimeterAllowed
              : 'Live Wi-Fi/GPS unavailable — using manual perimeter context');
      final isPermissionErr =
          telemetry.wifi.errorCode == 'PERMISSION_DENIED' ||
              telemetry.gps.errorCode == 'PERMISSION_DENIED';
      if (context.mounted) {
        showFeedbackSnack(
          context,
          status,
          isError: !telemetry.hasAnyLiveSignal && isPermissionErr,
        );
      }
    } catch (e) {
      if (context.mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    } finally {
      if (mounted) {
        setState(() => _readingTelemetry = false);
      }
    }
  }

  void _savePerimeter(BuildContext context, AppStrings s) {
    try {
      final ssids = _allowedSsidsCtrl.text
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
      final graceMin = int.tryParse(_graceMinutesCtrl.text.trim()) ?? 2;
      final radius = double.tryParse(_radiusMetersCtrl.text.trim()) ?? 150.0;
      final coords = _currentCoordsCtrl.text.split(',');
      final curLat = coords.isNotEmpty
          ? double.tryParse(coords[0].trim()) ?? PosController.defaultStoreLat
          : PosController.defaultStoreLat;
      final curLon = coords.length > 1
          ? double.tryParse(coords[1].trim()) ?? PosController.defaultStoreLon
          : PosController.defaultStoreLon;

      final ctrl = ref.read(posControllerProvider.notifier);
      final existingZone =
          ref.read(posControllerProvider).accessPolicy.geofenceZones.firstOrNull;
      final zone = GeofenceZone(
        id: existingZone?.id ?? 'store-kyiv-hq',
        name: existingZone?.name ?? 'Main Store Perimeter',
        lat: existingZone?.lat ?? PosController.defaultStoreLat,
        lon: existingZone?.lon ?? PosController.defaultStoreLon,
        radiusMeters: radius > 0 ? radius : 150.0,
        maxAccuracyMeters: existingZone?.maxAccuracyMeters ?? 50.0,
      );

      ctrl.updateDeviceContext(
        wifiSsid: _currentSsidCtrl.text.trim(),
        clearWifiSsid: _currentSsidCtrl.text.trim().isEmpty,
        gpsLat: curLat,
        gpsLon: curLon,
        gpsAccuracyMeters: 12.0,
      );
      final decision = ctrl.updatePerimeterPolicy(
        enforce: _enforcePerimeter,
        allowedSsids: ssids,
        gracePeriodSeconds: (graceMin < 0 ? 0 : graceMin) * 60,
        zone: zone,
        exemptRoles: _exemptOwnerAdmin
            ? const <String>['Owner', 'Admin']
            : const <String>[],
      );
      showFeedbackSnack(
        context,
        decision.allowed
            ? s.enterprisePerimeterAllowed
            : '${s.enterprisePerimeterBlocked} (${decision.errorCode ?? 'DENIED'})',
        isError: !decision.allowed,
      );
    } catch (e) {
      showFeedbackSnack(context, formatErrorMessage(e), isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final posState = ref.watch(posControllerProvider);
    final ctrl = ref.read(posControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final decision = posState.lastAccessDecision;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // 1. Contextual Access Perimeter (Wi-Fi SSID + GPS Geofence)
        Card(
          key: const Key('enterprise_perimeter_card'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.shield_outlined, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        s.enterprisePerimeterTitle,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    if (decision != null)
                      Chip(
                        key: const Key('enterprise_perimeter_status_chip'),
                        backgroundColor: decision.allowed
                            ? Colors.green.withValues(alpha: 0.16)
                            : scheme.errorContainer,
                        label: Text(
                          decision.allowed
                              ? s.enterprisePerimeterAllowed
                              : s.enterprisePerimeterBlocked,
                          style: TextStyle(
                            color: decision.allowed
                                ? Colors.green.shade800
                                : scheme.onErrorContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
                if (decision != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    '${decision.errorCode ?? 'OK'}: ${decision.reason}'
                    '${decision.distanceMeters != null ? ' (${decision.distanceMeters!.toStringAsFixed(1)}m)' : ''}'
                    '${decision.exempted ? ' [Exempt: ${decision.exemptRole}]' : ''}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 12),
                SwitchListTile(
                  key: const Key('enterprise_enforce_perimeter_switch'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.enterpriseEnforcePerimeterLabel),
                  value: _enforcePerimeter,
                  onChanged: (v) => setState(() => _enforcePerimeter = v),
                ),
                SwitchListTile(
                  key: const Key('enterprise_exempt_owner_switch'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Exempt Owner / Admin roles'),
                  value: _exemptOwnerAdmin,
                  onChanged: (v) => setState(() => _exemptOwnerAdmin = v),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('enterprise_allowed_ssids_input'),
                  controller: _allowedSsidsCtrl,
                  decoration: InputDecoration(
                    labelText: s.enterpriseAllowedSsidsLabel,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('enterprise_grace_minutes_input'),
                        controller: _graceMinutesCtrl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: s.enterpriseGraceMinutesLabel,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        key: const Key('enterprise_geofence_radius_input'),
                        controller: _radiusMetersCtrl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: s.enterpriseGeofenceRadiusLabel,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('enterprise_current_ssid_input'),
                        controller: _currentSsidCtrl,
                        decoration: InputDecoration(
                          labelText: s.enterpriseWifiSsidLabel,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        key: const Key('enterprise_current_coords_input'),
                        controller: _currentCoordsCtrl,
                        decoration: InputDecoration(
                          labelText: s.enterpriseGpsCoordsLabel,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const Key('enterprise_save_perimeter_btn'),
                      onPressed: () => _savePerimeter(context, s),
                      icon: const Icon(Icons.save_outlined),
                      label: Text(s.enterpriseSavePerimeterCta),
                    ),
                    OutlinedButton.icon(
                      key: const Key('enterprise_simulate_inside_btn'),
                      onPressed: () {
                        final dec = ctrl.simulateInsideStore();
                        _syncTelemetryInputsFromState();
                        showFeedbackSnack(
                          context,
                          dec.allowed
                              ? s.enterprisePerimeterAllowed
                              : dec.reason,
                          isError: !dec.allowed,
                        );
                      },
                      icon: const Icon(Icons.storefront_outlined),
                      label: Text(s.enterpriseSimulateInsideCta),
                    ),
                    OutlinedButton.icon(
                      key: const Key('enterprise_simulate_outside_btn'),
                      onPressed: () {
                        final dec = ctrl.simulateOutsidePerimeter();
                        _syncTelemetryInputsFromState();
                        showFeedbackSnack(
                          context,
                          dec.allowed
                              ? '${s.enterprisePerimeterAllowed} (${dec.reason})'
                              : '${s.enterprisePerimeterBlocked}: ${dec.errorCode}',
                          isError: !dec.allowed,
                        );
                      },
                      icon: const Icon(Icons.location_off_outlined),
                      label: Text(s.enterpriseSimulateOutsideCta),
                    ),
                    OutlinedButton.icon(
                      key: const Key('enterprise_read_live_telemetry_btn'),
                      onPressed: _readingTelemetry
                          ? null
                          : () => _readLiveTelemetry(context, s),
                      icon: _readingTelemetry
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.my_location_outlined),
                      label: const Text(
                        'Read Live Device Telemetry (Wi-Fi / GPS)',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  posState.lastHardwareStatus ??
                      'Manual/simulated perimeter context · tap Read Live Device Telemetry on Android/iOS',
                  key: const Key('enterprise_live_telemetry_status'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // 2. Tamper-Evident Audit Export & Verify
        Card(
          key: const Key('enterprise_audit_export_card'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.verified_user_outlined, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        s.enterpriseAuditExportTitle,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    SegmentedButton<AuditExportFormat>(
                      segments: const [
                        ButtonSegment(
                          value: AuditExportFormat.jsonl,
                          label: Text('JSONL'),
                        ),
                        ButtonSegment(
                          value: AuditExportFormat.csv,
                          label: Text('CSV'),
                        ),
                      ],
                      selected: {_auditFormat},
                      onSelectionChanged: (sel) =>
                          setState(() => _auditFormat = sel.first),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const Key('enterprise_audit_export_btn'),
                      onPressed: () async {
                        try {
                          final bundle =
                              await ctrl.exportAudit(format: _auditFormat);
                          if (context.mounted) {
                            showFeedbackSnack(
                              context,
                              'Exported ${bundle.manifest.eventCount} events (${bundle.manifest.format.name.toUpperCase()})',
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            showFeedbackSnack(context, formatErrorMessage(e),
                                isError: true);
                          }
                        }
                      },
                      icon: const Icon(Icons.download_outlined),
                      label: Text(s.enterpriseAuditExportCta),
                    ),
                    OutlinedButton.icon(
                      key: const Key('enterprise_audit_verify_btn'),
                      onPressed: posState.lastAuditBundle == null
                          ? null
                          : () async {
                              try {
                                final res = await ctrl.verifyAuditBundle();
                                if (context.mounted) {
                                  showFeedbackSnack(
                                    context,
                                    res.isValid
                                        ? s.enterpriseAuditVerifiedOk
                                        : s.enterpriseAuditTampered,
                                    isError: !res.isValid,
                                  );
                                }
                              } catch (e) {
                                if (context.mounted) {
                                  showFeedbackSnack(
                                      context, formatErrorMessage(e),
                                      isError: true);
                                }
                              }
                            },
                      icon: const Icon(Icons.fact_check_outlined),
                      label: Text(s.enterpriseAuditVerifyCta),
                    ),
                  ],
                ),
                if (posState.lastAuditBundle != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Events: ${posState.lastAuditBundle!.manifest.eventCount} · '
                    'Rev ${posState.lastAuditBundle!.manifest.firstRevision}..${posState.lastAuditBundle!.manifest.lastRevision} · '
                    'SHA-256: ${posState.lastAuditBundle!.manifest.contentSha256.substring(0, 16)}...',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (posState.lastAuditVerification != null) ...[
                  const SizedBox(height: 8),
                  Chip(
                    key: const Key('enterprise_audit_verify_badge'),
                    backgroundColor: posState.lastAuditVerification!.isValid
                        ? Colors.green.withValues(alpha: 0.16)
                        : scheme.errorContainer,
                    label: Text(
                      posState.lastAuditVerification!.isValid
                          ? s.enterpriseAuditVerifiedOk
                          : s.enterpriseAuditTampered,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // 3. ERP CSV Connector (Export / Preview / Import)
        Card(
          key: const Key('enterprise_erp_csv_card'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.table_view_outlined, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        s.enterpriseErpCsvTitle,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('enterprise_erp_csv_input'),
                  controller: _erpCsvCtrl,
                  maxLines: 6,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: InputDecoration(
                    hintText: s.enterpriseErpCsvPlaceholder,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('enterprise_erp_export_btn'),
                      onPressed: () {
                        try {
                          final csv = ctrl.exportErpCsv();
                          _erpCsvCtrl.text = csv;
                          showFeedbackSnack(
                            context,
                            'CSV exported (${csv.split('\n').length} lines)',
                          );
                        } catch (e) {
                          showFeedbackSnack(context, formatErrorMessage(e),
                              isError: true);
                        }
                      },
                      icon: const Icon(Icons.upload_file_outlined),
                      label: Text(s.enterpriseErpExportCta),
                    ),
                    OutlinedButton.icon(
                      key: const Key('enterprise_erp_preview_btn'),
                      onPressed: () {
                        try {
                          final preview = ctrl.previewErpCsv(_erpCsvCtrl.text);
                          showFeedbackSnack(
                            context,
                            preview.isValid
                                ? 'Preview OK: ${preview.rows.length} rows'
                                : 'Preview errors: ${preview.errors.join('; ')}',
                            isError: !preview.isValid,
                          );
                        } catch (e) {
                          showFeedbackSnack(context, formatErrorMessage(e),
                              isError: true);
                        }
                      },
                      icon: const Icon(Icons.preview_outlined),
                      label: const Text('Preview CSV'),
                    ),
                    FilledButton.icon(
                      key: const Key('enterprise_erp_import_btn'),
                      onPressed: () async {
                        try {
                          final applied =
                              await ctrl.applyErpCsv(_erpCsvCtrl.text);
                          if (context.mounted) {
                            showFeedbackSnack(
                              context,
                              s.enterpriseErpImportSuccess(
                                  applied.totalRowsApplied),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            showFeedbackSnack(context, formatErrorMessage(e),
                                isError: true);
                          }
                        }
                      },
                      icon: const Icon(Icons.download_done_outlined),
                      label: Text(s.enterpriseErpImportCta),
                    ),
                  ],
                ),
                if (posState.lastErpPreview != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Preview: ${posState.lastErpPreview!.rows.length} rows · '
                    'Valid: ${posState.lastErpPreview!.isValid} · '
                    'Errors: ${posState.lastErpPreview!.errors.length}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (posState.lastErpApplyResult != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Applied: ${posState.lastErpApplyResult!.totalRowsApplied} rows '
                    '(+${posState.lastErpApplyResult!.itemTypesCreated} types, '
                    '+${posState.lastErpApplyResult!.itemsCreated} items, '
                    '+${posState.lastErpApplyResult!.itemsReceived} stock ops)',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
