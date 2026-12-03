import 'package:flutter/material.dart';
import 'package:inventory_core/inventory_core.dart';

String formatErrorMessage(Object error) {
  if (error is DomainError) {
    return '${error.code}: ${error.message}';
  }
  return error.toString();
}

void showFeedbackSnack(
  BuildContext context,
  String message, {
  bool isError = false,
}) {
  if (!context.mounted) return;
  final scheme = Theme.of(context).colorScheme;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? scheme.error : null,
        behavior: SnackBarBehavior.floating,
      ),
    );
}

String formatQty(double qty) {
  if ((qty - qty.roundToDouble()).abs() < 1e-9) {
    return qty.round().toString();
  }
  return qty.toStringAsFixed(2);
}
