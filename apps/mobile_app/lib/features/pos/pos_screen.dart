import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_enterprise/inventory_enterprise.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app/l10n/app_locale.dart';
import '../../app/l10n/app_strings.dart';
import '../../state/inventory_controller.dart';
import '../../state/pos_controller.dart';
import '../../state/preferences_provider.dart';
import '../shared/ui_feedback.dart';

enum _PaymentUiOption { softPos, qr, cash, split }

class PosScreen extends ConsumerStatefulWidget {
  const PosScreen({super.key, required this.snapshot});

  final InventorySnapshot snapshot;

  @override
  ConsumerState<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends ConsumerState<PosScreen> {
  final TextEditingController _scanController = TextEditingController();

  @override
  void dispose() {
    _scanController.dispose();
    super.dispose();
  }

  Future<void> _scanToCart(
    BuildContext context,
    AppStrings s,
    InventorySnapshot snap,
  ) async {
    final raw = _scanController.text.trim();
    if (raw.isEmpty) return;
    _scanController.clear();
    try {
      final resolved = await ref
          .read(inventoryControllerProvider.notifier)
          .resolveCode(raw);
      if (resolved.item == null) {
        if (context.mounted) {
          showFeedbackSnack(context, s.scanNotFound, isError: true);
        }
        return;
      }
      final row = snap.currentInventory.cast<CurrentInventoryRow?>().firstWhere(
            (r) =>
                r != null &&
                r.item.id == resolved.item!.id &&
                r.availableQuantity >= 1,
            orElse: () => null,
          );
      if (row == null) {
        if (context.mounted) {
          showFeedbackSnack(
            context,
            'No available stock for scanned item',
            isError: true,
          );
        }
        return;
      }
      if (!context.mounted) return;
      _addRowToCart(context, snap, row);
    } catch (e) {
      if (context.mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  void _addRowToCart(
    BuildContext context,
    InventorySnapshot snap,
    CurrentInventoryRow row,
  ) {
    final unitPrice = row.itemType.defaultPriceMinor ?? 10000;
    final label = snap.displayNameForItem(row.item);
    ref.read(posControllerProvider.notifier).addToCart(
          itemId: row.item.id,
          nodeId: row.node.id,
          label: label,
          sku: row.itemType.sku,
          unitPriceMinor: unitPrice,
          quantity: 1,
        );
    showFeedbackSnack(context, '+1 $label');
  }

  Future<void> _showOpenShiftDialog(
    BuildContext context,
    AppStrings s,
    AppCurrency currency,
    InventorySnapshot snap,
  ) async {
    final warehouses = snap.nodes.where((n) => !n.deleted).toList();
    if (warehouses.isEmpty) {
      showFeedbackSnack(context, s.emptyState, isError: true);
      return;
    }
    var selectedNodeId = warehouses.first.id;
    final floatCtrl = TextEditingController(text: '1000.00');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Text(s.openShift),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                key: const Key('pos_open_shift_node_dropdown'),
                initialValue: selectedNodeId,
                decoration: InputDecoration(
                  labelText: s.posSelectStoreNode,
                  border: const OutlineInputBorder(),
                ),
                items: [
                  for (final n in warehouses)
                    DropdownMenuItem(value: n.id, child: Text(n.name)),
                ],
                onChanged: (v) {
                  if (v != null) setModalState(() => selectedNodeId = v);
                },
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('pos_open_shift_float_input'),
                controller: floatCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: '${s.posShiftOpeningCash} (${currency.code})',
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(s.cancel),
            ),
            FilledButton(
              key: const Key('pos_open_shift_confirm_btn'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(s.openShift),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !context.mounted) return;
    final parsedMajor =
        double.tryParse(floatCtrl.text.trim().replaceAll(',', '.')) ?? 0.0;
    final openingMinor = (parsedMajor * 100).round().clamp(0, 1000000000);
    try {
      await ref.read(posControllerProvider.notifier).openShift(
            warehouseNodeId: selectedNodeId,
            openingCashMinor: openingMinor,
            currency: currency.code,
          );
      if (context.mounted) {
        showFeedbackSnack(context, s.shiftOpen);
      }
    } catch (e) {
      if (context.mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _showCloseShiftSheet(
    BuildContext context,
    AppStrings s,
    AppCurrency currency,
    PosShift shift,
  ) async {
    final posCtrl = ref.read(posControllerProvider.notifier);
    ShiftZReport? preview;
    try {
      preview = await posCtrl.previewShiftZReport(shift.id);
    } catch (e) {
      if (context.mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
      return;
    }
    if (!context.mounted) return;

    final countedCtrl = TextEditingController(
      text: (preview.expectedCashMinor / 100.0).toStringAsFixed(2),
    );
    ShiftZReport? closedReport;
    var submitting = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final report = closedReport ?? preview!;
          return Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              16,
              16,
              MediaQuery.viewInsetsOf(ctx).bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.summarize_outlined),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          closedReport != null
                              ? s.posZReportTitle
                              : s.closeShift,
                          style: Theme.of(ctx).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const Divider(),
                  _kvRow(s.posShiftSalesCount, '${report.salesCount}'),
                  _kvRow(s.posShiftRefundsCount, '${report.refundsCount}'),
                  _kvRow(
                    s.posShiftGrossTotal,
                    currency.formatMinor(report.grossSalesMinor,
                        alreadyInCurrency: true),
                  ),
                  _kvRow(
                    s.posDiscount,
                    currency.formatMinor(report.discountsTotalMinor,
                        alreadyInCurrency: true),
                  ),
                  _kvRow(
                    s.posTaxVat,
                    currency.formatMinor(report.taxTotalMinor,
                        alreadyInCurrency: true),
                  ),
                  _kvRow(
                    s.posShiftNetTotal,
                    currency.formatMinor(report.netSalesMinor,
                        alreadyInCurrency: true),
                    bold: true,
                  ),
                  _kvRow(
                    s.posShiftExpectedCash,
                    currency.formatMinor(report.expectedCashMinor,
                        alreadyInCurrency: true),
                  ),
                  if (report.totalsByTender.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final e in report.totalsByTender.entries)
                          Chip(
                            label: Text(
                              '${e.key}: ${currency.formatMinor(e.value, alreadyInCurrency: true)}',
                            ),
                          ),
                      ],
                    ),
                  ],
                  if (closedReport == null) ...[
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('pos_close_shift_counted_input'),
                      controller: countedCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        labelText:
                            '${s.posShiftClosingCash} (${currency.code})',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      key: const Key('pos_close_shift_confirm_btn'),
                      onPressed: submitting
                          ? null
                          : () async {
                              setSheetState(() => submitting = true);
                              final major = double.tryParse(
                                    countedCtrl.text.trim().replaceAll(',', '.'),
                                  ) ??
                                  0.0;
                              final countedMinor =
                                  (major * 100).round().clamp(0, 1000000000);
                              try {
                                final z = await posCtrl.closeShift(
                                  shiftId: shift.id,
                                  countedCashMinor: countedMinor,
                                );
                                if (ctx.mounted) {
                                  setSheetState(() => closedReport = z);
                                }
                              } catch (e) {
                                if (ctx.mounted) {
                                  showFeedbackSnack(ctx, formatErrorMessage(e),
                                      isError: true);
                                }
                              } finally {
                                if (ctx.mounted) {
                                  setSheetState(() => submitting = false);
                                }
                              }
                            },
                      icon: const Icon(Icons.lock_clock_outlined),
                      label: Text(s.closeShift),
                    ),
                  ] else ...[
                    const SizedBox(height: 8),
                    _kvRow(
                      s.posShiftClosingCash,
                      currency.formatMinor(closedReport!.countedCashMinor ?? 0,
                          alreadyInCurrency: true),
                    ),
                    _kvRow(
                      s.posShiftVariance,
                      currency.formatMinor(closedReport!.cashVarianceMinor ?? 0,
                          alreadyInCurrency: true),
                      bold: true,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Z-Hash: ${closedReport!.reportHash.substring(0, 20)}...',
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: Text(s.close),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showSupervisorOverrideDialog(
    BuildContext context,
    AppStrings s,
    int requiredDiscountBps,
  ) async {
    final posCtrl = ref.read(posControllerProvider.notifier);
    final supervisors = posCtrl.eligibleSupervisors();
    if (supervisors.isEmpty) {
      showFeedbackSnack(
        context,
        'No other active supervisor with pos:discount_override available (switch cashier actor in Settings)',
        isError: true,
      );
      return;
    }

    var selectedSupId = supervisors.first.id;
    final reasonCtrl = TextEditingController(text: 'VIP customer discount');

    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.posSupervisorOverrideTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(s.posSupervisorOverrideHint),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: const Key('pos_override_supervisor_dropdown'),
                initialValue: selectedSupId,
                decoration: InputDecoration(
                  labelText: s.posSupervisorLabel,
                  border: const OutlineInputBorder(),
                ),
                items: [
                  for (final u in supervisors)
                    DropdownMenuItem(
                      value: u.id,
                      child: Text('${u.displayName} (${u.id})'),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) setDialogState(() => selectedSupId = v);
                },
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('pos_override_reason_input'),
                controller: reasonCtrl,
                decoration: InputDecoration(
                  labelText: s.posOverrideReasonLabel,
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(s.cancel),
            ),
            FilledButton(
              key: const Key('pos_override_approve_btn'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(s.posOverrideApproveCta),
            ),
          ],
        ),
      ),
    );

    if (approved != true || !context.mounted) return;
    try {
      await posCtrl.issueAndAttachSupervisorOverride(
        supervisorId: selectedSupId,
        maxApprovedDiscountBps: requiredDiscountBps.clamp(100, 10000),
        reason: reasonCtrl.text.trim().isEmpty
            ? 'Manager approval'
            : reasonCtrl.text.trim(),
      );
      if (context.mounted) {
        showFeedbackSnack(context, s.posOverrideApprovedBadge);
      }
    } catch (e) {
      if (context.mounted) {
        showFeedbackSnack(context, formatErrorMessage(e), isError: true);
      }
    }
  }

  Future<void> _show2TapPaymentSheet(
    BuildContext context,
    AppStrings s,
    AppCurrency currency,
    PosShift shift,
    PosTotalsBreakdown totals,
  ) async {
    final posCtrl = ref.read(posControllerProvider.notifier);
    var selected = _PaymentUiOption.softPos;
    var splitSecondMethod = PosTenderMethod.softposNfc;
    final cashCtrl = TextEditingController(
      text: (totals.netTotalMinor / 100.0).toStringAsFixed(2),
    );
    final splitCashCtrl = TextEditingController(
      text: ((totals.netTotalMinor / 2.0) / 100.0).toStringAsFixed(2),
    );

    PosCheckoutResult? checkoutResult;
    var submitting = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final cashMinor = ((double.tryParse(
                          cashCtrl.text.trim().replaceAll(',', '.')) ??
                      0.0) *
                  100)
              .round();
          final changeDue =
              cashMinor > totals.netTotalMinor ? cashMinor - totals.netTotalMinor : 0;

          final splitCashMinor = ((double.tryParse(
                          splitCashCtrl.text.trim().replaceAll(',', '.')) ??
                      0.0) *
                  100)
              .round()
              .clamp(0, totals.netTotalMinor);
          final splitSecondMinor =
              (totals.netTotalMinor - splitCashMinor).clamp(0, totals.netTotalMinor);

          return Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              16,
              16,
              MediaQuery.viewInsetsOf(ctx).bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.contactless_outlined),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          s.posPaymentSheetTitle,
                          style: Theme.of(ctx).textTheme.titleLarge,
                        ),
                      ),
                      Text(
                        currency.formatMinor(totals.netTotalMinor,
                            alreadyInCurrency: true),
                        style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        key: const Key('pos_pay_method_softpos'),
                        avatar: const Icon(Icons.nfc_rounded, size: 18),
                        label: Text(s.posMethodSoftPos),
                        selected: selected == _PaymentUiOption.softPos,
                        onSelected: (_) =>
                            setSheetState(() => selected = _PaymentUiOption.softPos),
                      ),
                      ChoiceChip(
                        key: const Key('pos_pay_method_qr'),
                        avatar: const Icon(Icons.qr_code_2_rounded, size: 18),
                        label: Text(s.posMethodQr),
                        selected: selected == _PaymentUiOption.qr,
                        onSelected: (_) =>
                            setSheetState(() => selected = _PaymentUiOption.qr),
                      ),
                      ChoiceChip(
                        key: const Key('pos_pay_method_cash'),
                        avatar: const Icon(Icons.payments_outlined, size: 18),
                        label: Text(s.posMethodCash),
                        selected: selected == _PaymentUiOption.cash,
                        onSelected: (_) =>
                            setSheetState(() => selected = _PaymentUiOption.cash),
                      ),
                      ChoiceChip(
                        key: const Key('pos_pay_method_split'),
                        avatar: const Icon(Icons.call_split_rounded, size: 18),
                        label: Text(s.posMethodSplit),
                        selected: selected == _PaymentUiOption.split,
                        onSelected: (_) =>
                            setSheetState(() => selected = _PaymentUiOption.split),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (selected == _PaymentUiOption.cash) ...[
                    TextField(
                      key: const Key('pos_cash_tendered_input'),
                      controller: cashCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setSheetState(() {}),
                      decoration: InputDecoration(
                        labelText: '${s.posCashTendered} (${currency.code})',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    _kvRow(
                      s.posCashChange,
                      currency.formatMinor(changeDue, alreadyInCurrency: true),
                      bold: true,
                    ),
                  ],
                  if (selected == _PaymentUiOption.split) ...[
                    TextField(
                      key: const Key('pos_split_cash_input'),
                      controller: splitCashCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setSheetState(() {}),
                      decoration: InputDecoration(
                        labelText: '${s.posSplitFirstLeg} (${currency.code})',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<PosTenderMethod>(
                      segments: [
                        ButtonSegment(
                          value: PosTenderMethod.softposNfc,
                          label: Text(s.posMethodSoftPos),
                        ),
                        ButtonSegment(
                          value: PosTenderMethod.qrInstant,
                          label: Text(s.posMethodQr),
                        ),
                      ],
                      selected: {splitSecondMethod},
                      onSelectionChanged: (sel) =>
                          setSheetState(() => splitSecondMethod = sel.first),
                    ),
                    const SizedBox(height: 8),
                    _kvRow(
                      s.posSplitRemaining,
                      currency.formatMinor(splitSecondMinor,
                          alreadyInCurrency: true),
                      bold: true,
                    ),
                  ],
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    key: const Key('pos_confirm_payment_btn'),
                    onPressed: submitting
                        ? null
                        : () async {
                            final tenders = <PosTenderInput>[];
                            switch (selected) {
                              case _PaymentUiOption.softPos:
                                tenders.add(PosTenderInput(
                                  method: PosTenderMethod.softposNfc,
                                  amountMinor: totals.netTotalMinor,
                                ));
                              case _PaymentUiOption.qr:
                                tenders.add(PosTenderInput(
                                  method: PosTenderMethod.qrInstant,
                                  amountMinor: totals.netTotalMinor,
                                ));
                              case _PaymentUiOption.cash:
                                if (cashMinor < totals.netTotalMinor) {
                                  showFeedbackSnack(ctx, s.posPaymentUnderpaid,
                                      isError: true);
                                  return;
                                }
                                tenders.add(PosTenderInput(
                                  method: PosTenderMethod.cash,
                                  amountMinor: cashMinor,
                                ));
                              case _PaymentUiOption.split:
                                if (splitCashMinor > 0) {
                                  tenders.add(PosTenderInput(
                                    method: PosTenderMethod.cash,
                                    amountMinor: splitCashMinor,
                                  ));
                                }
                                if (splitSecondMinor > 0) {
                                  tenders.add(PosTenderInput(
                                    method: splitSecondMethod,
                                    amountMinor: splitSecondMinor,
                                  ));
                                }
                            }

                            setSheetState(() => submitting = true);
                            try {
                              checkoutResult = await posCtrl.checkout(
                                shiftId: shift.id,
                                tenders: tenders,
                                issueFiscalReceipt: true,
                              );
                              if (ctx.mounted) Navigator.of(ctx).pop();
                            } catch (e) {
                              if (ctx.mounted) {
                                showFeedbackSnack(ctx, formatErrorMessage(e),
                                    isError: true);
                              }
                            } finally {
                              if (ctx.mounted) {
                                setSheetState(() => submitting = false);
                              }
                            }
                          },
                    icon: const Icon(Icons.check_circle_outline_rounded),
                    label: Text(s.posConfirmPaymentCta),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (checkoutResult != null && context.mounted) {
      await _showEReceiptSheet(context, s, currency, checkoutResult!);
    }
  }

  Future<void> _showBluetoothPrinterSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _BluetoothPrinterSheet(),
    );
  }

  Future<void> _showEReceiptSheet(
    BuildContext context,
    AppStrings s,
    AppCurrency currency,
    PosCheckoutResult result,
  ) async {
    final posCtrl = ref.read(posControllerProvider.notifier);
    final prro = result.prroReceipt;
    final qrPayload = prro?.taxQrUri ?? result.fiscalReceipt?.qrPayload ?? result.sale.id;
    final fiscalNum =
        prro?.fiscalNumber ?? result.fiscalReceipt?.fiscalNumber ?? 'N/A';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.receipt_long_rounded),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      s.posEReceiptTitle,
                      style: Theme.of(ctx).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  Chip(
                    key: const Key('pos_ereceipt_mode_chip'),
                    avatar: Icon(
                      (prro?.queuedOffline ?? false)
                          ? Icons.cloud_off_rounded
                          : Icons.cloud_done_rounded,
                      size: 16,
                    ),
                    label: Text(
                      (prro?.queuedOffline ?? false)
                          ? s.posFiscalOfflineQueued
                          : s.posFiscalOnline,
                    ),
                  ),
                  Chip(label: Text('${s.posFiscalNumber}: $fiscalNum')),
                  Consumer(
                    builder: (innerCtx, innerRef, _) {
                      final selectedPrinter = innerRef.watch(
                        posControllerProvider
                            .select((st) => st.selectedBluetoothPrinter),
                      );
                      return ActionChip(
                        key: const Key('pos_ereceipt_printer_chip'),
                        avatar: Icon(
                          selectedPrinter != null
                              ? Icons.bluetooth_connected_rounded
                              : Icons.print_outlined,
                          size: 16,
                        ),
                        label: Text(
                          selectedPrinter != null
                              ? 'Printer: ${selectedPrinter.name}'
                              : 'Printer: Virtual Preview',
                        ),
                        onPressed: () => _showBluetoothPrinterSheet(innerCtx),
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: QrImageView(
                    key: const Key('pos_ereceipt_qr'),
                    data: qrPayload,
                    version: QrVersions.auto,
                    size: 160,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _kvRow(
                s.posGrandTotal,
                currency.formatMinor(result.totals.netTotalMinor,
                    alreadyInCurrency: true),
                bold: true,
              ),
              if (result.cashChangeDueMinor > 0)
                _kvRow(
                  s.posCashChange,
                  currency.formatMinor(result.cashChangeDueMinor,
                      alreadyInCurrency: true),
                ),
              for (final t in result.tenders)
                _kvRow(
                  t.method.wireName,
                  currency.formatMinor(t.appliedMinor, alreadyInCurrency: true),
                ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const Key('pos_print_receipt_btn'),
                    onPressed: () async {
                      try {
                        final bytes =
                            await posCtrl.printReceiptForCheckout(result);
                        if (ctx.mounted) {
                          showFeedbackSnack(ctx, s.posPrintSuccess(bytes.length));
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          showFeedbackSnack(ctx, formatErrorMessage(e),
                              isError: true);
                        }
                      }
                    },
                    icon: const Icon(Icons.print_outlined),
                    label: Text(s.posPrintReceiptCta),
                  ),
                  OutlinedButton.icon(
                    key: const Key('pos_print_label_btn'),
                    onPressed: () async {
                      final firstLine = result.sale.lines.firstOrNull;
                      try {
                        final bytes = await posCtrl.printShelfLabel(
                          title: firstLine?.itemId ?? 'POS Item',
                          sku: firstLine?.itemId ?? 'SKU-POS',
                          qrData: qrPayload,
                          priceText: currency.formatMinor(
                            firstLine?.unitPriceMinor ?? result.totals.netTotalMinor,
                            alreadyInCurrency: true,
                          ),
                          locationCode: firstLine?.nodeId,
                          language: LabelLanguage.zpl,
                        );
                        if (ctx.mounted) {
                          showFeedbackSnack(ctx, s.posPrintSuccess(bytes.length));
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          showFeedbackSnack(ctx, formatErrorMessage(e),
                              isError: true);
                        }
                      }
                    },
                    icon: const Icon(Icons.label_outline_rounded),
                    label: Text(s.posPrintLabelCta),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showRefundSheet(
    BuildContext context,
    AppStrings s,
    AppCurrency currency,
    SaleOrder sale,
    PosShift shift,
  ) async {
    final posCtrl = ref.read(posControllerProvider.notifier);
    final qtyByLine = <String, double>{
      for (final l in sale.lines) l.lineId: l.quantity,
    };
    final dispByLine = <String, RefundDisposition>{
      for (final l in sale.lines) l.lineId: RefundDisposition.restockToShelf,
    };
    final reasonCtrl = TextEditingController(text: 'Customer return');
    PosRefundResult? refundResult;
    var submitting = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            MediaQuery.viewInsetsOf(ctx).bottom + 20,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${s.posRefundSheetTitle} · ${sale.id}',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: 10),
                for (final line in sale.lines) ...[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${line.itemId} · max ${formatQty(line.quantity)}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Text(s.posRefundQty),
                              const Spacer(),
                              IconButton(
                                icon: const Icon(Icons.remove_circle_outline),
                                onPressed: () {
                                  final cur = qtyByLine[line.lineId] ?? 0;
                                  if (cur > 0) {
                                    setSheetState(() => qtyByLine[line.lineId] =
                                        (cur - 1).clamp(0, line.quantity));
                                  }
                                },
                              ),
                              Text(formatQty(qtyByLine[line.lineId] ?? 0)),
                              IconButton(
                                icon: const Icon(Icons.add_circle_outline),
                                onPressed: () {
                                  final cur = qtyByLine[line.lineId] ?? 0;
                                  if (cur < line.quantity) {
                                    setSheetState(() => qtyByLine[line.lineId] =
                                        (cur + 1).clamp(0, line.quantity));
                                  }
                                },
                              ),
                            ],
                          ),
                          SegmentedButton<RefundDisposition>(
                            segments: [
                              ButtonSegment(
                                value: RefundDisposition.restockToShelf,
                                label: Text(s.posDispositionRestock),
                              ),
                              ButtonSegment(
                                value: RefundDisposition.damagedDefect,
                                label: Text(s.posDispositionDefect),
                              ),
                              ButtonSegment(
                                value: RefundDisposition.writeOffScrap,
                                label: Text(s.posDispositionWriteOff),
                              ),
                            ],
                            selected: {
                              dispByLine[line.lineId] ??
                                  RefundDisposition.restockToShelf
                            },
                            onSelectionChanged: (sel) => setSheetState(
                              () => dispByLine[line.lineId] = sel.first,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  key: const Key('pos_refund_reason_input'),
                  controller: reasonCtrl,
                  decoration: InputDecoration(
                    labelText: s.posRefundReason,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  key: const Key('pos_refund_confirm_btn'),
                  onPressed: submitting
                      ? null
                      : () async {
                          final reqs = <RefundLineRequest>[];
                          for (final line in sale.lines) {
                            final q = qtyByLine[line.lineId] ?? 0;
                            if (q > 0) {
                              reqs.add(RefundLineRequest(
                                lineId: line.lineId,
                                quantity: q,
                                disposition: dispByLine[line.lineId] ??
                                    RefundDisposition.restockToShelf,
                              ));
                            }
                          }
                          if (reqs.isEmpty) {
                            showFeedbackSnack(
                                ctx, 'Select at least 1 item to refund',
                                isError: true);
                            return;
                          }
                          setSheetState(() => submitting = true);
                          try {
                            refundResult = await posCtrl.processRefund(
                              saleId: sale.id,
                              shiftId: shift.id,
                              lines: reqs,
                              reason: reasonCtrl.text.trim().isEmpty
                                  ? 'Customer return'
                                  : reasonCtrl.text.trim(),
                            );
                            if (ctx.mounted) Navigator.of(ctx).pop();
                          } catch (e) {
                            if (ctx.mounted) {
                              showFeedbackSnack(ctx, formatErrorMessage(e),
                                  isError: true);
                            }
                          } finally {
                            if (ctx.mounted) {
                              setSheetState(() => submitting = false);
                            }
                          }
                        },
                  icon: const Icon(Icons.assignment_return_outlined),
                  label: Text(s.posRefundConfirmCta),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (refundResult != null && context.mounted) {
      final ret = refundResult!.prroReturnReceipt;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(s.posReturnReceiptTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${s.posFiscalNumber}: ${ret.fiscalNumber}'),
              const SizedBox(height: 8),
              Text(
                currency.formatMinor(ret.amountMinor, alreadyInCurrency: true),
                style: Theme.of(ctx).textTheme.titleLarge,
              ),
              const SizedBox(height: 10),
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(8),
                child: QrImageView(
                  data: ret.taxQrUri,
                  version: QrVersions.auto,
                  size: 130,
                ),
              ),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(s.close),
            ),
          ],
        ),
      );
    }
  }

  Widget _kvRow(String label, String value, {bool bold = false}) {
    final style = TextStyle(
      fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(child: Text(label, style: style)),
          const SizedBox(width: 12),
          Text(value, style: style),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final currency = ref.watch(currencyProvider);
    final posState = ref.watch(posControllerProvider);
    final posCtrl = ref.read(posControllerProvider.notifier);
    final snap = widget.snapshot;
    final openShift = snap.openShift;
    final scheme = Theme.of(context).colorScheme;
    final totals = posState.computedTotals;
    final availableRows =
        snap.currentInventory.where((r) => r.availableQuantity >= 1).toList();
    final completedSales = snap.sales
        .where((sale) => sale.status == SaleStatus.completed)
        .toList()
        .reversed
        .take(8)
        .toList();

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // 1. Shift Bar & PRRO Status
        Card(
          key: const Key('pos_shift_bar'),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: openShift != null
                            ? scheme.primaryContainer
                            : scheme.errorContainer,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        openShift != null
                            ? Icons.point_of_sale_rounded
                            : Icons.lock_outline_rounded,
                        size: 20,
                        color: openShift != null
                            ? scheme.onPrimaryContainer
                            : scheme.onErrorContainer,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: openShift != null
                                      ? scheme.primary
                                      : scheme.error,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  openShift != null
                                      ? s.shiftOpen
                                      : s.shiftClosed,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                              ),
                            ],
                          ),
                          if (openShift != null)
                            Text(
                              '${s.posShiftOpeningCash}: ${currency.formatMinor(openShift.openingCashMinor, alreadyInCurrency: true)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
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
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilterChip(
                      key: const Key('pos_prro_online_toggle'),
                      avatar: Icon(
                        posState.prroOnline
                            ? Icons.cloud_done_outlined
                            : Icons.cloud_off_outlined,
                        size: 16,
                      ),
                      label: Text(posState.prroOnline ? 'ПРРО Online' : 'ПРРО Offline'),
                      selected: posState.prroOnline,
                      onSelected: (v) => posCtrl.setPrroOnline(v),
                    ),
                    ActionChip(
                      key: const Key('pos_bt_printer_chip'),
                      avatar: Icon(
                        posState.selectedBluetoothPrinter != null
                            ? Icons.bluetooth_connected_rounded
                            : Icons.print_outlined,
                        size: 16,
                      ),
                      label: Text(
                        posState.selectedBluetoothPrinter != null
                            ? 'BT: ${posState.selectedBluetoothPrinter!.name}'
                            : 'BT Printer: Virtual',
                      ),
                      onPressed: () => _showBluetoothPrinterSheet(context),
                    ),
                    if (posState.pendingPrroQueueCount > 0)
                      ActionChip(
                        key: const Key('pos_flush_prro_queue_btn'),
                        avatar: const Icon(Icons.sync_rounded, size: 16),
                        label: Text(
                          '${s.posPendingFiscalQueue(posState.pendingPrroQueueCount)} · ${s.posFlushFiscalQueueCta}',
                        ),
                        onPressed: () async {
                          try {
                            final synced = await posCtrl.syncOfflinePrroQueue();
                            if (context.mounted) {
                              showFeedbackSnack(context, 'PRRO synced: $synced');
                            }
                          } catch (e) {
                            if (context.mounted) {
                              showFeedbackSnack(context, formatErrorMessage(e),
                                  isError: true);
                            }
                          }
                        },
                      ),
                    if (openShift == null)
                      FilledButton.icon(
                        key: const Key('pos_open_shift_btn'),
                        onPressed: () =>
                            _showOpenShiftDialog(context, s, currency, snap),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text(s.openShift),
                      )
                    else
                      OutlinedButton.icon(
                        key: const Key('pos_close_shift_btn'),
                        onPressed: () =>
                            _showCloseShiftSheet(context, s, currency, openShift),
                        icon: const Icon(Icons.summarize_outlined),
                        label: Text(s.closeShift),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),

        // 2. Perimeter status strip (when enabled in Enterprise Panel)
        if (posState.enforcePerimeter && posState.lastAccessDecision != null) ...[
          const SizedBox(height: 8),
          Material(
            color: posState.lastAccessDecision!.allowed
                ? Colors.green.withValues(alpha: 0.14)
                : scheme.errorContainer,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    posState.lastAccessDecision!.allowed
                        ? Icons.verified_user_outlined
                        : Icons.gpp_bad_outlined,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      posState.lastAccessDecision!.allowed
                          ? s.enterprisePerimeterAllowed
                          : '${s.enterprisePerimeterBlocked} (${posState.lastAccessDecision!.errorCode})',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],

        const SizedBox(height: 10),

        // 3. Rapid Scan-to-Cart + Quick Catalog
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('pos_scan_input'),
                        controller: _scanController,
                        onSubmitted: (_) => _scanToCart(context, s, snap),
                        decoration: InputDecoration(
                          prefixIcon: const Icon(Icons.qr_code_scanner_rounded),
                          hintText: s.manualScanHint,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const Key('pos_scan_submit_btn'),
                      onPressed: () => _scanToCart(context, s, snap),
                      child: Text(s.scanToCart),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  s.posCatalogQuickAdd,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 6),
                if (availableRows.isEmpty)
                  Text(s.emptyState, style: Theme.of(context).textTheme.bodySmall)
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final row in availableRows.take(16))
                        Material(
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerLow,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: Theme.of(context)
                                  .colorScheme
                                  .outlineVariant,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            key: Key('pos_quick_add_${row.item.id}'),
                            onTap: () => _addRowToCart(context, snap, row),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minWidth: 164),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.add_shopping_cart_rounded,
                                      size: 16,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary,
                                    ),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Text.rich(
                                        TextSpan(
                                          children: [
                                            TextSpan(
                                              text: snap
                                                  .displayNameForItem(row.item),
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .labelLarge
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w600,
                                                    height: 1.25,
                                                  ),
                                            ),
                                            const TextSpan(
                                              text: ' · ',
                                              style: TextStyle(
                                                fontSize: 0.1,
                                                color: Colors.transparent,
                                              ),
                                            ),
                                            const TextSpan(text: '\n'),
                                            TextSpan(
                                              text:
                                                  '${currency.formatMinor(row.itemType.defaultPriceMinor ?? 10000, alreadyInCurrency: true)} · ${formatQty(row.availableQuantity)} ${s.localizeUnit(row.itemType.unit)}',
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .labelMedium
                                                  ?.copyWith(
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                                    fontWeight: FontWeight.w600,
                                                    fontFeatures: const [
                                                      FontFeature
                                                          .tabularFigures(),
                                                    ],
                                                    height: 1.35,
                                                  ),
                                            ),
                                          ],
                                        ),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 10),

        // 4. Active Cart, Discounts, Supervisor Override & 2-Tap Pay CTA
        Card(
          key: const Key('pos_cart_card'),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.posCartTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    if (posState.cart.isNotEmpty)
                      TextButton(
                        onPressed: posCtrl.clearCart,
                        child: Text(s.posClearCart),
                      ),
                  ],
                ),
                if (posState.cart.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      s.emptyState,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  )
                else ...[
                  for (var i = 0; i < posState.cart.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 2),
                      title: Text(
                        posState.cart[i].label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      subtitle: Text(
                        '${posState.cart[i].sku} · '
                        '${currency.formatMinor(posState.cart[i].unitPriceMinor, alreadyInCurrency: true)}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ActionChip(
                            key: Key('pos_cart_line_disc_$i'),
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              posState.cart[i].discount == null
                                  ? '0%'
                                  : '-${(posState.cart[i].discount!.value / 100).round()}%',
                              style: const TextStyle(
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                            onPressed: () {
                              final cur = posState.cart[i].discount?.value ?? 0;
                              final nextBps = cur == 0
                                  ? 500
                                  : (cur == 500 ? 1500 : 0);
                              posCtrl.setLineDiscount(
                                i,
                                nextBps == 0
                                    ? null
                                    : PosDiscount.percentBps(
                                        nextBps,
                                        reason: 'Line ${nextBps ~/ 100}% discount',
                                      ),
                              );
                            },
                          ),
                          IconButton(
                            key: Key('pos_cart_dec_$i'),
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.remove_circle_outline,
                                size: 20),
                            onPressed: () => posCtrl.updateCartQty(i, -1),
                          ),
                          Container(
                            constraints: const BoxConstraints(minWidth: 26),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              formatQty(posState.cart[i].quantity),
                              style: Theme.of(context)
                                  .textTheme
                                  .labelMedium
                                  ?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                            ),
                          ),
                          IconButton(
                            key: Key('pos_cart_inc_$i'),
                            visualDensity: VisualDensity.compact,
                            icon:
                                const Icon(Icons.add_circle_outline, size: 20),
                            onPressed: () => posCtrl.updateCartQty(i, 1),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const Divider(height: 16),
                  Text(
                    '${s.posDiscountPercent} (${s.posCashierLimitHint(posState.policy.maxCashierDiscountBps ~/ 100)})',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final pct in const [0, 5, 10, 15, 25])
                        ChoiceChip(
                          key: Key('pos_discount_pct_$pct'),
                          visualDensity: VisualDensity.compact,
                          label: Text('$pct%'),
                          selected: (posState.orderDiscount?.kind ==
                                      DiscountKind.percentBps &&
                                  posState.orderDiscount?.value == pct * 100) ||
                              (pct == 0 && posState.orderDiscount == null),
                          onSelected: (_) => posCtrl.setOrderDiscount(
                            pct == 0
                                ? null
                                : PosDiscount.percentBps(pct * 100,
                                    reason: 'POS $pct% discount'),
                          ),
                        ),
                    ],
                  ),
                  if (totals != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainer,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      child: Column(
                        children: [
                          _kvRow(
                            s.posSubtotal,
                            currency.formatMinor(totals.grossMinor,
                                alreadyInCurrency: true),
                          ),
                          if (totals.totalDiscountMinor > 0)
                            _kvRow(
                              '${s.posDiscount} (${(totals.effectiveDiscountBps / 100).toStringAsFixed(1)}%)',
                              '-${currency.formatMinor(totals.totalDiscountMinor, alreadyInCurrency: true)}',
                            ),
                          _kvRow(
                            s.posTaxVat,
                            currency.formatMinor(totals.taxMinor,
                                alreadyInCurrency: true),
                          ),
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 6),
                            child: Divider(height: 1),
                          ),
                          _kvRow(
                            s.posGrandTotal,
                            currency.formatMinor(totals.netTotalMinor,
                                alreadyInCurrency: true),
                            bold: true,
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (posCtrl.needsSupervisorOverride && totals != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            s.posDiscountLimitExceeded,
                            style: TextStyle(
                              color: scheme.onErrorContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          FilledButton.tonalIcon(
                            key: const Key('pos_supervisor_override_btn'),
                            onPressed: () => _showSupervisorOverrideDialog(
                              context,
                              s,
                              totals.effectiveDiscountBps,
                            ),
                            icon: const Icon(Icons.verified_user_outlined),
                            label: Text(s.posSupervisorOverrideTitle),
                          ),
                        ],
                      ),
                    ),
                  ] else if (posCtrl.hasValidActiveOverride &&
                      posState.activeOverride != null) ...[
                    const SizedBox(height: 8),
                    Chip(
                      key: const Key('pos_override_approved_chip'),
                      avatar: const Icon(Icons.verified_rounded, size: 16),
                      label: Text(
                        '${s.posOverrideApprovedBadge}: ${posState.activeOverride!.supervisorId}',
                      ),
                      onDeleted: posCtrl.clearOverride,
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    key: const Key('pos_pay_now_cta'),
                    onPressed: (openShift == null || totals == null || posState.isBusy)
                        ? null
                        : () {
                            if (posCtrl.needsSupervisorOverride) {
                              _showSupervisorOverrideDialog(
                                context,
                                s,
                                totals.effectiveDiscountBps,
                              );
                              return;
                            }
                            _show2TapPaymentSheet(
                              context,
                              s,
                              currency,
                              openShift,
                              totals,
                            );
                          },
                    icon: const Icon(Icons.payments_rounded),
                    label: Text(
                      totals == null
                          ? s.posPayNowCta
                          : '${s.posPayNowCta} · ${currency.formatMinor(totals.netTotalMinor, alreadyInCurrency: true)}',
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),

        // 5. Completed Sales History + Returns / Refunds + Last e-Receipt
        if (completedSales.isNotEmpty) ...[
          const SizedBox(height: 10),
          Card(
            key: const Key('pos_sales_history_card'),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        s.posSalesHistoryTitle,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const Spacer(),
                      if (posState.lastCheckout != null)
                        TextButton.icon(
                          key: const Key('pos_view_last_receipt_btn'),
                          onPressed: () => _showEReceiptSheet(
                            context,
                            s,
                            currency,
                            posState.lastCheckout!,
                          ),
                          icon: const Icon(Icons.receipt_outlined, size: 18),
                          label: Text(s.posEReceiptTitle),
                        ),
                    ],
                  ),
                  for (final sale in completedSales)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${sale.id} · ${currency.formatMinor(sale.totalMinor, alreadyInCurrency: true)}',
                      ),
                      subtitle: Text(
                        '${sale.lines.length} lines · ${sale.completedAt ?? sale.createdAt}',
                      ),
                      trailing: openShift != null
                          ? OutlinedButton(
                              key: Key('pos_refund_btn_${sale.id}'),
                              onPressed: () => _showRefundSheet(
                                context,
                                s,
                                currency,
                                sale,
                                openShift,
                              ),
                              child: Text(s.posRefundCta),
                            )
                          : null,
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _BluetoothPrinterSheet extends ConsumerStatefulWidget {
  const _BluetoothPrinterSheet();

  @override
  ConsumerState<_BluetoothPrinterSheet> createState() =>
      _BluetoothPrinterSheetState();
}

class _BluetoothPrinterSheetState
    extends ConsumerState<_BluetoothPrinterSheet> {
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _refresh();
      }
    });
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await ref.read(posControllerProvider.notifier).refreshBondedPrinters();
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final posState = ref.watch(posControllerProvider);
    final posCtrl = ref.read(posControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final selected = posState.selectedBluetoothPrinter;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.bluetooth_rounded, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Bonded Bluetooth Printers',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              OutlinedButton.icon(
                key: const Key('pos_bt_printer_refresh_btn'),
                onPressed: _refreshing ? null : _refresh,
                icon: _refreshing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Refresh'),
              ),
              const SizedBox(width: 4),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          if (posState.lastHardwareStatus != null) ...[
            const SizedBox(height: 6),
            Text(
              posState.lastHardwareStatus!,
              key: const Key('pos_bt_printer_status_text'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            ),
          ],
          const SizedBox(height: 10),
          ListTile(
            key: const Key('pos_bt_printer_virtual_option'),
            dense: true,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(
                color: selected == null
                    ? scheme.primary
                    : scheme.outlineVariant,
              ),
            ),
            leading: Icon(
              Icons.receipt_long_outlined,
              color: selected == null ? scheme.primary : null,
            ),
            title: const Text('Virtual Preview Buffer'),
            subtitle: const Text('Local ESC/POS & ZPL preview (no BT required)'),
            trailing: selected == null
                ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                : null,
            onTap: () {
              posCtrl.selectBluetoothPrinter(null);
              Navigator.of(context).pop();
              showFeedbackSnack(context, 'Printer target: Virtual Preview Buffer');
            },
          ),
          const SizedBox(height: 8),
          if (posState.bondedPrinters.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No paired Bluetooth thermal printers detected. Pair a printer in OS Bluetooth settings and tap Refresh.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: posState.bondedPrinters.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (ctx, i) {
                  final printer = posState.bondedPrinters[i];
                  final isSelected = selected?.address == printer.address;
                  return ListTile(
                    key: Key('pos_bt_printer_item_${printer.address}'),
                    dense: true,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(
                        color: isSelected
                            ? scheme.primary
                            : scheme.outlineVariant,
                      ),
                    ),
                    leading: Icon(
                      Icons.print_rounded,
                      color: isSelected ? scheme.primary : null,
                    ),
                    title: Text(printer.name),
                    subtitle: Text('${printer.address} · ${printer.type}'),
                    trailing: isSelected
                        ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                        : null,
                    onTap: () {
                      posCtrl.selectBluetoothPrinter(printer);
                      Navigator.of(context).pop();
                      showFeedbackSnack(
                        context,
                        'Selected printer: ${printer.name}',
                      );
                    },
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
