import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/scanner_service.dart';
import '../../state/preferences_provider.dart';
import '../shared/ui_feedback.dart';

/// Camera QR scanner (on Android/iOS) + paste/manual fallback (Windows/tests)
/// for pairing with another InventoryOS device over Wi-Fi LAN.
class PairDeviceSheet extends ConsumerStatefulWidget {
  const PairDeviceSheet({
    super.key,
    required this.onPairPayload,
    this.forceManualOnly = false,
  });

  final Future<void> Function(String qrPayload) onPairPayload;
  final bool forceManualOnly;

  @override
  ConsumerState<PairDeviceSheet> createState() => _PairDeviceSheetState();
}

class _PairDeviceSheetState extends ConsumerState<PairDeviceSheet> {
  bool _submitting = false;
  String? _error;

  Future<void> _handleScan(ScanPayload payload) async {
    if (_submitting) return;
    final uri = payload.rawCode.trim();
    if (uri.isEmpty) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.onPairPayload(uri);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = formatErrorMessage(e);
        });
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final scheme = Theme.of(context).colorScheme;

    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: 20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    s.pairDeviceQr,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 12),
            PlatformScannerView(
              key: const Key('pair_device_scanner_view'),
              onCodeScanned: _handleScan,
              manualHint: s.pairPayloadHint,
              resolveLabel: s.pairConnectCta,
              desktopNotice: s.desktopScannerNote,
              forceManualOnly: widget.forceManualOnly,
            ),
            if (_submitting) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Container(
                key: const Key('pair_device_error'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _error!,
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
