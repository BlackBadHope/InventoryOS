import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../state/preferences_provider.dart';
import '../shared/ui_feedback.dart';

/// Displays a real signed `inventoryos://pair?...` QR code with a live
/// expiry countdown timer and 1-tap regenerate / copy controls.
class PairingQrSheet extends ConsumerStatefulWidget {
  const PairingQrSheet({
    super.key,
    required this.initialQrUri,
    required this.initialExpiresAt,
    required this.onRegenerate,
  });

  final String initialQrUri;
  final DateTime initialExpiresAt;
  final Future<({String qrUri, DateTime expiresAt})> Function() onRegenerate;

  @override
  ConsumerState<PairingQrSheet> createState() => _PairingQrSheetState();
}

class _PairingQrSheetState extends ConsumerState<PairingQrSheet> {
  late String _qrUri;
  late DateTime _expiresAt;
  Timer? _ticker;
  int _remainingSeconds = 0;
  bool _regenerating = false;

  @override
  void initState() {
    super.initState();
    _qrUri = widget.initialQrUri;
    _expiresAt = widget.initialExpiresAt;
    _recomputeRemaining();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(_recomputeRemaining);
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _recomputeRemaining() {
    final diff = _expiresAt.toUtc().difference(DateTime.now().toUtc()).inSeconds;
    _remainingSeconds = diff > 0 ? diff : 0;
  }

  Future<void> _handleRegenerate() async {
    setState(() => _regenerating = true);
    try {
      final next = await widget.onRegenerate();
      if (!mounted) return;
      setState(() {
        _qrUri = next.qrUri;
        _expiresAt = next.expiresAt;
        _recomputeRemaining();
      });
    } catch (e) {
      if (mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    } finally {
      if (mounted) setState(() => _regenerating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final scheme = Theme.of(context).colorScheme;
    final isExpired = _remainingSeconds <= 0;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              s.pairingQrTitle,
              style: Theme.of(context).textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              s.pairingQrSubtitle,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            Container(
              key: const Key('pairing_qr_widget'),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: isExpired ? scheme.error : scheme.outlineVariant,
                  width: isExpired ? 2 : 1,
                ),
              ),
              child: Opacity(
                opacity: isExpired ? 0.25 : 1.0,
                child: QrImageView(
                  data: _qrUri,
                  size: 210,
                  backgroundColor: Colors.white,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Chip(
              key: const Key('pairing_qr_countdown'),
              avatar: Icon(
                isExpired ? Icons.timer_off_rounded : Icons.timer_rounded,
                size: 18,
                color: isExpired ? scheme.error : scheme.primary,
              ),
              label: Text(
                isExpired
                    ? s.pairingExpired
                    : s.pairingExpiresIn(_remainingSeconds),
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton.icon(
                  key: const Key('pairing_qr_copy_button'),
                  onPressed: isExpired
                      ? null
                      : () async {
                          await Clipboard.setData(ClipboardData(text: _qrUri));
                          if (context.mounted) {
                            showFeedbackSnack(context, s.qrCopied);
                          }
                        },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: Text(s.copyQrCode),
                ),
                FilledButton.tonalIcon(
                  key: const Key('pairing_qr_regenerate_button'),
                  onPressed: _regenerating ? null : _handleRegenerate,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(s.regenerateQr),
                ),
                FilledButton(
                  key: const Key('pairing_qr_close_button'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(s.close),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
