import 'package:flutter/material.dart';

class QuickCaptureBar extends StatefulWidget {
  const QuickCaptureBar({
    super.key,
    required this.hintText,
    required this.actionLabel,
    required this.onCapture,
    this.onOcrTap,
    this.ocrTooltip,
  });

  final String hintText;
  final String actionLabel;
  final Future<void> Function(String title) onCapture;
  final Future<String?> Function()? onOcrTap;
  final String? ocrTooltip;

  @override
  State<QuickCaptureBar> createState() => _QuickCaptureBarState();
}

class _QuickCaptureBarState extends State<QuickCaptureBar> {
  final TextEditingController _controller = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.onCapture(text);
      _controller.clear();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _triggerOcr() async {
    if (widget.onOcrTap == null || _busy) return;
    final extracted = await widget.onOcrTap!();
    if (extracted != null && extracted.trim().isNotEmpty && mounted) {
      _controller.text = extracted.trim();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                key: const Key('quick_capture_input'),
                controller: _controller,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  hintText: widget.hintText,
                  isDense: true,
                  prefixIcon: Icon(
                    Icons.bolt_rounded,
                    size: 20,
                    color: scheme.primary,
                  ),
                ),
              ),
            ),
            if (widget.onOcrTap != null) ...[
              const SizedBox(width: 6),
              IconButton.filledTonal(
                key: const Key('quick_capture_ocr_button'),
                tooltip: widget.ocrTooltip,
                style: IconButton.styleFrom(
                  minimumSize: const Size(44, 44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: _busy ? null : _triggerOcr,
                icon: const Icon(Icons.document_scanner_rounded, size: 20),
              ),
            ],
            const SizedBox(width: 6),
            FilledButton.icon(
              key: const Key('quick_capture_submit'),
              onPressed: _busy ? null : _submit,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
              icon: _busy
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.onPrimary,
                      ),
                    )
                  : const Icon(Icons.add_rounded, size: 18),
              label: Text(widget.actionLabel),
            ),
          ],
        ),
      ),
    );
  }
}