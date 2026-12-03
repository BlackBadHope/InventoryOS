import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

class QrCodeSheet extends StatelessWidget {
  const QrCodeSheet({
    super.key,
    required this.codeValue,
    required this.title,
    required this.subtitle,
    required this.closeLabel,
    this.onRevoke,
    this.revokeLabel,
  });

  final String codeValue;
  final String title;
  final String subtitle;
  final String closeLabel;
  final VoidCallback? onRevoke;
  final String? revokeLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: QrImageView(
                data: codeValue,
                size: 180,
                backgroundColor: Colors.white,
              ),
            ),
            const SizedBox(height: 12),
            SelectableText(
              codeValue,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                if (onRevoke != null && revokeLabel != null) ...[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: onRevoke,
                      icon: const Icon(Icons.link_off_rounded),
                      label: Text(revokeLabel!),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(closeLabel),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}