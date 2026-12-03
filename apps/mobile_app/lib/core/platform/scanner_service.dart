import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

enum ScanInputSource { camera, manual, simulated }

class ScanPayload {
  const ScanPayload({
    required this.rawCode,
    required this.format,
    required this.source,
    required this.capturedAt,
  });

  final String rawCode;
  final String format;
  final ScanInputSource source;
  final DateTime capturedAt;
}

class ScannerPlatformSupport {
  static bool get supportsLiveCamera {
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isIOS;
  }
}

/// Reusable scanner viewport: uses real [MobileScanner] on Android/iOS,
/// and provides a clean manual/USB-wedge/simulated input on desktop & tests.
class PlatformScannerView extends StatefulWidget {
  const PlatformScannerView({
    super.key,
    required this.onCodeScanned,
    required this.manualHint,
    required this.resolveLabel,
    required this.desktopNotice,
    this.forceManualOnly = false,
  });

  final ValueChanged<ScanPayload> onCodeScanned;
  final String manualHint;
  final String resolveLabel;
  final String desktopNotice;
  final bool forceManualOnly;

  @override
  State<PlatformScannerView> createState() => _PlatformScannerViewState();
}

class _PlatformScannerViewState extends State<PlatformScannerView> {
  final TextEditingController _manualController = TextEditingController();
  MobileScannerController? _cameraController;
  DateTime? _lastCameraEmit;

  bool get _useCamera =>
      !widget.forceManualOnly && ScannerPlatformSupport.supportsLiveCamera;

  @override
  void initState() {
    super.initState();
    if (_useCamera) {
      _cameraController = MobileScannerController(
        detectionSpeed: DetectionSpeed.normal,
      );
    }
  }

  @override
  void dispose() {
    _manualController.dispose();
    _cameraController?.dispose();
    super.dispose();
  }

  void _submitManual({ScanInputSource source = ScanInputSource.manual}) {
    final code = _manualController.text.trim();
    if (code.isEmpty) return;
    widget.onCodeScanned(
      ScanPayload(
        rawCode: code,
        format: 'manual',
        source: source,
        capturedAt: DateTime.now().toUtc(),
      ),
    );
  }

  void _handleDetection(BarcodeCapture capture) {
    final now = DateTime.now().toUtc();
    if (_lastCameraEmit != null &&
        now.difference(_lastCameraEmit!).inMilliseconds < 900) {
      return;
    }
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue?.trim();
      if (raw != null && raw.isNotEmpty) {
        _lastCameraEmit = now;
        widget.onCodeScanned(
          ScanPayload(
            rawCode: raw,
            format: barcode.format.name,
            source: ScanInputSource.camera,
            capturedAt: now,
          ),
        );
        break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_useCamera && _cameraController != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: SizedBox(
              height: 220,
              child: MobileScanner(
                controller: _cameraController,
                onDetect: _handleDetection,
              ),
            ),
          )
        else
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Row(
              children: [
                Icon(Icons.qr_code_scanner_rounded, size: 32, color: scheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    widget.desktopNotice,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const Key('scanner_manual_input'),
                controller: _manualController,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _submitManual(),
                decoration: InputDecoration(
                  hintText: widget.manualHint,
                  prefixIcon: const Icon(Icons.barcode_reader),
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              key: const Key('scanner_resolve_button'),
              onPressed: _submitManual,
              icon: const Icon(Icons.search_rounded),
              label: Text(widget.resolveLabel),
            ),
          ],
        ),
      ],
    );
  }
}