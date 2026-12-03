import 'dart:typed_data';

import 'package:inventory_core/inventory_core.dart';

import '../access/context_access_policy.dart';
import 'adapters.dart';
import 'pos_models.dart';

/// Full Mobile POS & Commerce Engine built strictly over authoritative [InventoryEngine]
/// (every stock, sale, payment, shift, and refund mutation goes through the append-only Event Log — ZERO shadow DBs).
final class PosCommerceService {
  final InventoryEngine engine;
  final PosCommercePolicy policy;
  final SoftPosTapToPayAdapter softPosAdapter;
  final QrPaymentAdapter qrPaymentAdapter;
  final CashPaymentAdapter cashAdapter;
  final PrroFiscalPort prroAdapter;
  final BluetoothThermalPrinterAdapter? printerAdapter;
  final AccessPolicyEvaluator? accessEvaluator;
  final EnvelopeSigner overrideVerifier;

  PosCommerceService({
    required this.engine,
    this.policy = const PosCommercePolicy(),
    SoftPosTapToPayAdapter? softPosAdapter,
    QrPaymentAdapter? qrPaymentAdapter,
    CashPaymentAdapter? cashAdapter,
    PrroFiscalPort? prroAdapter,
    this.printerAdapter,
    this.accessEvaluator,
    EnvelopeSigner? overrideVerifier,
  })  : softPosAdapter = softPosAdapter ?? ReferenceSoftPosAdapter(),
        qrPaymentAdapter = qrPaymentAdapter ?? ReferenceQrPaymentAdapter(clock: engine.clock),
        cashAdapter = cashAdapter ?? LocalCashDrawerAdapter(),
        prroAdapter = prroAdapter ?? PrroFiscalAdapter(clock: engine.clock, signer: engine.signer),
        overrideVerifier = overrideVerifier ?? engine.signer;

  /// Pure deterministic calculation of line discounts, proportional order discount,
  /// VAT/tax in basis points, and effective overall discount in basis points.
  PosTotalsBreakdown calculateTotals({
    required List<PosCartLineRequest> lines,
    PosDiscount? orderDiscount,
  }) {
    assertDomain(lines.isNotEmpty, 'EMPTY_SALE', 'Checkout requires at least one cart line');

    final lineGross = <int>[];
    final lineDiscounts = <int>[];
    final postLineSubtotal = <int>[];
    var totalGross = 0;
    var totalLineDiscount = 0;

    for (final req in lines) {
      final gross = (req.unitPriceMinor * req.quantity).round();
      final lDisc = req.discount?.computeMinor(gross) ?? 0;
      lineGross.add(gross);
      lineDiscounts.add(lDisc);
      postLineSubtotal.add(gross - lDisc);
      totalGross += gross;
      totalLineDiscount += lDisc;
    }

    final afterLineDiscounts = totalGross - totalLineDiscount;
    final totalOrderDiscount = orderDiscount?.computeMinor(afterLineDiscounts) ?? 0;

    // Distribute order discount proportionally across lines (last line absorbs rounding remainder).
    final allocatedOrderDiscounts = List<int>.filled(lines.length, 0);
    if (totalOrderDiscount > 0 && afterLineDiscounts > 0) {
      var remaining = totalOrderDiscount;
      for (var i = 0; i < lines.length; i++) {
        if (i == lines.length - 1) {
          allocatedOrderDiscounts[i] = remaining.clamp(0, postLineSubtotal[i]);
        } else {
          final share = ((totalOrderDiscount * postLineSubtotal[i]) / afterLineDiscounts)
              .floor()
              .clamp(0, postLineSubtotal[i]);
          allocatedOrderDiscounts[i] = share;
          remaining -= share;
        }
      }
    }

    final calculated = <PosCalculatedLine>[];
    var totalTaxable = 0;
    var totalTax = 0;
    var totalNet = 0;
    var actualOrderDiscSum = 0;

    for (var i = 0; i < lines.length; i++) {
      final req = lines[i];
      final oDisc = allocatedOrderDiscounts[i];
      actualOrderDiscSum += oDisc;
      final taxable = (postLineSubtotal[i] - oDisc).clamp(0, lineGross[i]);
      final taxBps = req.taxBps ?? policy.defaultTaxBps;
      final taxMinor = ((taxable * taxBps) / 10000).round();
      final netLine = taxable + taxMinor;
      calculated.add(PosCalculatedLine(
        request: req,
        grossMinor: lineGross[i],
        lineDiscountMinor: lineDiscounts[i],
        allocatedOrderDiscountMinor: oDisc,
        taxableMinor: taxable,
        taxBps: taxBps,
        taxMinor: taxMinor,
        netLineTotalMinor: netLine,
      ));
      totalTaxable += taxable;
      totalTax += taxMinor;
      totalNet += netLine;
    }

    final totalDiscount = totalLineDiscount + actualOrderDiscSum;
    final effectiveDiscountBps = totalGross > 0 ? ((totalDiscount * 10000) / totalGross).round() : 0;

    return PosTotalsBreakdown(
      lines: calculated,
      grossMinor: totalGross,
      lineDiscountMinor: totalLineDiscount,
      orderDiscountMinor: actualOrderDiscSum,
      totalDiscountMinor: totalDiscount,
      effectiveDiscountBps: effectiveDiscountBps,
      taxableMinor: totalTaxable,
      taxMinor: totalTax,
      netTotalMinor: totalNet,
    );
  }

  /// Verifies a [SupervisorOverrideToken]:
  /// - Rejects self-approval (`supervisorId == cashierId`)
  /// - Rejects unknown, suspended, or unauthorized supervisors (must hold `pos:discount_override`)
  /// - Rejects expired or forged signatures
  /// - Rejects tokens whose approved bps ceiling is below [requiredDiscountBps]
  Future<void> verifySupervisorOverride({
    required SupervisorOverrideToken token,
    required String cashierId,
    required int requiredDiscountBps,
  }) async {
    assertDomain(
      token.cashierId == cashierId,
      'SUPERVISOR_OVERRIDE_MISMATCH',
      'Supervisor override token was issued for cashier "${token.cashierId}", not "$cashierId"',
    );
    assertDomain(
      token.supervisorId != cashierId,
      'SUPERVISOR_SELF_APPROVAL_DENIED',
      'Cashier "$cashierId" cannot self-approve a supervisor override',
    );

    final supervisor = engine.state.users[token.supervisorId];
    assertDomain(
      supervisor != null,
      'SUPERVISOR_NOT_FOUND',
      'Supervisor actor "${token.supervisorId}" does not exist',
    );
    assertDomain(
      supervisor!.status == UserStatus.active,
      'SUPERVISOR_SUSPENDED',
      'Supervisor actor "${token.supervisorId}" is not active',
    );

    final perms = engine.state.effectivePermissionsFor(token.supervisorId);
    assertDomain(
      perms.contains(Permissions.posDiscountOverride),
      'SUPERVISOR_OVERRIDE_FORBIDDEN',
      'Actor "${token.supervisorId}" lacks "${Permissions.posDiscountOverride}" permission',
    );

    final now = engine.clock.nowUtc();
    final issuedAt = DateTime.parse(token.issuedAt).toUtc();
    final expiresAt = DateTime.parse(token.expiresAt).toUtc();
    assertDomain(
      expiresAt.isAfter(issuedAt),
      'INVALID_OVERRIDE',
      'Supervisor override expiresAt must be after issuedAt',
    );
    assertDomain(
      !issuedAt.isAfter(now.add(const Duration(seconds: 60))),
      'SUPERVISOR_OVERRIDE_NOT_YET_VALID',
      'Supervisor override token "${token.overrideId}" issuedAt is in the future',
    );
    assertDomain(
      !now.isAfter(expiresAt),
      'SUPERVISOR_OVERRIDE_EXPIRED',
      'Supervisor override token "${token.overrideId}" has expired',
    );

    assertDomain(
      token.maxApprovedDiscountBps >= requiredDiscountBps,
      'SUPERVISOR_OVERRIDE_INSUFFICIENT',
      'Approved discount (${token.maxApprovedDiscountBps} bps) is below required ($requiredDiscountBps bps)',
    );

    final sigValid = await overrideVerifier.verify(token.signingMessage(), token.signature);
    assertDomain(
      sigValid,
      'SUPERVISOR_OVERRIDE_INVALID_SIGNATURE',
      'Supervisor override token signature verification failed',
    );

    // Enforce single-use overrideId reconstructed from the authoritative Event Log (survives SQLite restarts!)
    final allEvents = await engine.eventStore.readAll();
    for (final env in allEvents) {
      if (env.eventType != DomainEventType.saleCompleted &&
          env.eventType != DomainEventType.refundProcessed) {
        continue;
      }
      final meta = env.payload['metadata'] as Map<Object?, Object?>?;
      final ovr = meta?['supervisorOverride'] as Map<Object?, Object?>?;
      if (ovr?['overrideId'] == token.overrideId) {
        throw DomainError(
          'SUPERVISOR_OVERRIDE_ALREADY_USED',
          'Supervisor override token "${token.overrideId}" has already been consumed',
        );
      }
    }
  }

  /// Opens a POS shift (enforcing contextual access policy if configured) and initializes cash drawer float.
  Future<PosShift> openShift({
    required RequestContext ctx,
    required String warehouseNodeId,
    required int openingCashMinor,
    String currency = 'UAH',
    DeviceContextSnapshot? deviceContext,
  }) async {
    _enforceContextIfConfigured(ctx, deviceContext);
    final shift = await engine.openShift(
      ctx: ctx,
      warehouseNodeId: warehouseNodeId,
      openingCashMinor: openingCashMinor,
      currency: currency,
    );
    cashAdapter.setOpeningFloat(openingCashMinor);
    return shift;
  }

  /// Executes a complete POS checkout:
  /// - Enforces contextual Wi-Fi/GPS access control
  /// - Calculates line/order discounts + VAT/tax
  /// - Enforces cashier discount ceiling + cryptographic supervisor override
  /// - Validates and atomically settles 1..N split/mixed tenders (with compensating rollback on mid-split decline!)
  /// - Commits atomic stock consumption + fiscal ПРРО receipt (online or offline queue) in [InventoryEngine]
  /// - Optionally prints ESC/POS receipt via [BluetoothThermalPrinterAdapter]
  Future<PosCheckoutResult> checkout({
    required RequestContext ctx,
    required String shiftId,
    required List<PosCartLineRequest> lines,
    required List<PosTenderInput> tenders,
    PosDiscount? orderDiscount,
    SupervisorOverrideToken? supervisorOverride,
    String? customerRef,
    bool issueFiscalReceipt = true,
    bool printReceipt = false,
    DeviceContextSnapshot? deviceContext,
  }) async {
    final accessDecision = _enforceContextIfConfigured(ctx, deviceContext);
    engine.authorize(ctx, Permissions.posSell);

    final shift = engine.state.posShifts[shiftId];
    assertDomain(shift != null, 'SHIFT_NOT_FOUND', 'Unknown shift: $shiftId');
    assertDomain(shift!.status == PosShiftStatus.open, 'SHIFT_NOT_OPEN', 'Shift "$shiftId" is closed');

    // 1. Totals, discounts & VAT calculation
    final totals = calculateTotals(lines: lines, orderDiscount: orderDiscount);

    // 2. Cashier discount limit & Supervisor override enforcement
    final cashierId = ctx.actorId ?? 'bootstrap';
    SupervisorOverrideToken? appliedOverride;
    if (totals.effectiveDiscountBps > policy.maxCashierDiscountBps) {
      if (supervisorOverride == null) {
        throw DomainError(
          'DISCOUNT_LIMIT_EXCEEDED',
          'Effective discount (${totals.effectiveDiscountBps} bps) exceeds cashier limit '
              '(${policy.maxCashierDiscountBps} bps); supervisor override required',
        );
      }
      await verifySupervisorOverride(
        token: supervisorOverride,
        cashierId: cashierId,
        requiredDiscountBps: totals.effectiveDiscountBps,
      );
      appliedOverride = supervisorOverride;
    } else if (supervisorOverride != null) {
      // If caller explicitly attached an override token even within limit, still verify it strictly.
      await verifySupervisorOverride(
        token: supervisorOverride,
        cashierId: cashierId,
        requiredDiscountBps: totals.effectiveDiscountBps,
      );
      appliedOverride = supervisorOverride;
    }

    // 3. Validate split/mixed tenders BEFORE charging or mutating stock
    assertDomain(tenders.isNotEmpty, 'INSUFFICIENT_PAYMENT', 'At least one payment tender is required');
    var nonCashTotal = 0;
    var cashTenderedTotal = 0;
    for (final t in tenders) {
      if (t.method == PosTenderMethod.cash) {
        cashTenderedTotal += t.amountMinor;
      } else {
        nonCashTotal += t.amountMinor;
      }
    }
    assertDomain(
      nonCashTotal <= totals.netTotalMinor,
      'NON_CASH_OVERPAYMENT',
      'Non-cash tenders ($nonCashTotal) exceed net sale total (${totals.netTotalMinor})',
    );
    final totalTendered = nonCashTotal + cashTenderedTotal;
    assertDomain(
      totalTendered >= totals.netTotalMinor,
      'INSUFFICIENT_PAYMENT',
      'Total tenders ($totalTendered) is less than net sale total (${totals.netTotalMinor})',
    );
    final cashDueMinor = (totals.netTotalMinor - nonCashTotal).clamp(0, totals.netTotalMinor);
    final cashChangeDueMinor = cashTenderedTotal > cashDueMinor ? cashTenderedTotal - cashDueMinor : 0;

    // 4. Pre-validate stock availability before charging any external payment provider
    _preValidateStockAvailability(lines);

    // 5. Create draft sale and append exact priced lines to authoritative Event Log
    final draftSale = await engine.createSale(
      ctx: ctx,
      shiftId: shiftId,
      customerRef: customerRef,
    );

    final capturedTenders = <PosCapturedTender>[];
    var cashAcceptedThisCheckout = 0;

    try {
      for (final calc in totals.lines) {
        // Ensure lineTotalMinor recorded by InventoryEngine matches calc.netLineTotalMinor exactly!
        var exactUnitPrice = calc.effectivePreTaxUnitPriceMinor;
        while (exactUnitPrice > 0 && (exactUnitPrice * calc.request.quantity).round() > calc.netLineTotalMinor) {
          exactUnitPrice--;
        }
        final adjustedTaxMinor = calc.netLineTotalMinor - (exactUnitPrice * calc.request.quantity).round();
        assertDomain(
          adjustedTaxMinor >= 0,
          'INVALID_LINE_TOTAL',
          'Calculated tax rounding underflow for item ${calc.request.itemId}',
        );
        await engine.addSaleItem(
          ctx: ctx,
          saleId: draftSale.id,
          itemId: calc.request.itemId,
          nodeId: calc.request.nodeId,
          quantity: calc.request.quantity,
          unitPriceMinor: exactUnitPrice,
          taxMinor: adjustedTaxMinor,
          reservationId: calc.request.reservationId,
        );
      }

      // 6. Execute external adapters & capture every tender atomically with compensating rollback on failure
      var remainingCashToApply = cashDueMinor;

      for (final tender in tenders) {
        switch (tender.method) {
          case PosTenderMethod.softposNfc:
            final res = await softPosAdapter.chargeTap(
              saleId: draftSale.id,
              amountMinor: tender.amountMinor,
              currency: shift.currency,
              idempotencyKey: ctx.idempotencyKey,
              cardTokenHint: tender.reference,
            );
            if (!res.approved) {
              throw DomainError(
                res.errorCode ?? 'SOFTPOS_DECLINED',
                res.failureReason ?? 'SoftPOS NFC charge declined',
              );
            }
            final intent = await engine.authorizeAndCapturePayment(
              ctx: ctx,
              saleId: draftSale.id,
              method: tender.method.toCorePaymentMethod(),
              amountMinor: tender.amountMinor,
            );
            capturedTenders.add(PosCapturedTender(
              method: tender.method,
              tenderedMinor: tender.amountMinor,
              appliedMinor: tender.amountMinor,
              paymentId: intent.id,
              providerRef: res.providerRef,
              cardLast4: res.last4,
              cardScheme: res.cardScheme,
              authCode: res.authCode,
            ));

          case PosTenderMethod.qrInstant:
          case PosTenderMethod.paymentLink:
            final qrPayload = await qrPaymentAdapter.generateQrPayment(
              saleId: draftSale.id,
              amountMinor: tender.amountMinor,
              currency: shift.currency,
              method: tender.method,
            );
            final status = await qrPaymentAdapter.checkPaymentStatus(paymentRef: qrPayload.paymentRef);
            if (status.state != QrPaymentState.paid) {
              throw DomainError(
                'QR_PAYMENT_NOT_PAID',
                status.failureReason ?? 'Instant QR/Link payment was not confirmed',
              );
            }
            final intent = await engine.authorizeAndCapturePayment(
              ctx: ctx,
              saleId: draftSale.id,
              method: tender.method.toCorePaymentMethod(),
              amountMinor: tender.amountMinor,
            );
            capturedTenders.add(PosCapturedTender(
              method: tender.method,
              tenderedMinor: tender.amountMinor,
              appliedMinor: tender.amountMinor,
              paymentId: intent.id,
              providerRef: status.providerRef,
              qrUri: qrPayload.qrUri,
            ));

          case PosTenderMethod.cash:
            final applied = remainingCashToApply.clamp(0, tender.amountMinor);
            remainingCashToApply -= applied;
            final cashSettlement = cashAdapter.acceptCash(
              saleId: draftSale.id,
              dueMinor: applied,
              tenderedMinor: tender.amountMinor,
            );
            cashAcceptedThisCheckout += applied;
            // Record exact net cash retained in drawer so PosShift.expectedCashMinor is exact!
            String paymentId = 'cash-zero';
            if (applied > 0) {
              final intent = await engine.authorizeAndCapturePayment(
                ctx: ctx,
                saleId: draftSale.id,
                method: PaymentMethod.cash,
                amountMinor: applied,
              );
              paymentId = intent.id;
            }
            capturedTenders.add(PosCapturedTender(
              method: PosTenderMethod.cash,
              tenderedMinor: tender.amountMinor,
              appliedMinor: applied,
              paymentId: paymentId,
              providerRef: cashSettlement.providerRef,
            ));
        }
      }

      // 7. Fiscalize via Ukrainian ПРРО (online or offline blackout queue)
      PrroFiscalReceipt? prroReceipt;
      if (issueFiscalReceipt) {
        final currentDraft = engine.state.posSales[draftSale.id]!;
        prroReceipt = await prroAdapter.fiscalizeSale(
          saleId: draftSale.id,
          totalMinor: totals.netTotalMinor,
          taxMinor: totals.taxMinor,
          currency: shift.currency,
          lines: currentDraft.lines.map((l) => l.toJson()).toList(growable: false),
          paymentMethods: capturedTenders.map((t) => t.method.wireName).toList(growable: false),
        );
      }

      // 8. Complete sale atomically in InventoryEngine (consumes stock, fulfills reservations, persists immutable metadata)
      final saleMetadata = <String, Object?>{
        'grossMinor': totals.grossMinor,
        'lineDiscountMinor': totals.lineDiscountMinor,
        'orderDiscountMinor': totals.orderDiscountMinor,
        'totalDiscountMinor': totals.totalDiscountMinor,
        'effectiveDiscountBps': totals.effectiveDiscountBps,
        'taxMinor': totals.taxMinor,
        'netTotalMinor': totals.netTotalMinor,
        'cashTenderedMinor': cashTenderedTotal,
        'cashChangeDueMinor': cashChangeDueMinor,
        'tenders': capturedTenders.map((t) => t.toJson()).toList(growable: false),
        if (appliedOverride != null) 'supervisorOverride': appliedOverride.toJson(),
        if (prroReceipt != null) 'prroReceipt': prroReceipt.toJson(),
        if (accessDecision != null) 'accessAudit': accessDecision.auditMetadata,
      };

      final completion = await engine.completeSale(
        ctx: ctx,
        saleId: draftSale.id,
        issueFiscalReceipt: issueFiscalReceipt,
        printReceipt: false,
        metadata: saleMetadata,
      );

      // 9. Optional ESC/POS receipt encoding & Bluetooth print
      var printed = false;
      Uint8List? escPosBytes;
      if (printReceipt && printerAdapter != null) {
        final fiscalNo = prroReceipt?.fiscalNumber ?? completion.fiscalReceipt?.fiscalNumber ?? draftSale.id;
        final qr = prroReceipt?.taxQrUri ?? completion.fiscalReceipt?.qrPayload ?? draftSale.id;
        escPosBytes = EscPosReceiptEncoder.encodeReceipt(
          storeName: printerAdapter!.storeName,
          sale: completion.sale,
          fiscalNumber: fiscalNo,
          qrPayload: qr,
          paperWidth: printerAdapter!.paperWidth,
          discountMinor: totals.totalDiscountMinor,
          changeDueMinor: cashChangeDueMinor,
          tenders: capturedTenders,
        );
        final res = await printerAdapter!.printPosReceipt(
          sale: completion.sale,
          fiscalNumber: fiscalNo,
          qrPayload: qr,
          discountMinor: totals.totalDiscountMinor,
          changeDueMinor: cashChangeDueMinor,
          tenders: capturedTenders,
        );
        printed = res.printed;
      }

      return PosCheckoutResult(
        sale: completion.sale,
        totals: totals,
        tenders: capturedTenders,
        cashTenderedMinor: cashTenderedTotal,
        cashChangeDueMinor: cashChangeDueMinor,
        fiscalReceipt: completion.fiscalReceipt,
        prroReceipt: prroReceipt,
        printed: printed,
        escPosBytes: escPosBytes,
        accessDecision: accessDecision,
        appliedOverride: appliedOverride,
      );
    } catch (_) {
      // Compensating cleanup: reverse any already-captured split tenders before aborting
      for (final t in capturedTenders.reversed) {
        switch (t.method) {
          case PosTenderMethod.softposNfc:
            await softPosAdapter.refundTap(
              providerRef: t.providerRef,
              amountMinor: t.appliedMinor,
              currency: shift.currency,
              reason: 'Split-payment checkout rollback',
            );
          case PosTenderMethod.qrInstant:
          case PosTenderMethod.paymentLink:
            await qrPaymentAdapter.refundQrPayment(
              providerRef: t.providerRef,
              amountMinor: t.appliedMinor,
              currency: shift.currency,
              reason: 'Split-payment checkout rollback',
            );
          case PosTenderMethod.cash:
            break;
        }
      }
      if (cashAcceptedThisCheckout > 0) {
        cashAdapter.payoutRefund(
          refundId: 'rollback-${draftSale.id}',
          amountMinor: cashAcceptedThisCheckout,
        );
      }
      final current = engine.state.posSales[draftSale.id];
      if (current != null && current.status == SaleStatus.draft) {
        final perms = ctx.actorId == null ? const <String>[] : engine.state.effectivePermissionsFor(ctx.actorId!);
        if (perms.contains(Permissions.posVoid) || engine.securityMode == SecurityMode.bootstrap) {
          await engine.voidSale(ctx: ctx, saleId: draftSale.id, reason: 'Aborted checkout rollback');
        }
      }
      rethrow;
    }
  }

  /// Partial or full refund workflow with:
  /// - Authoritative cumulative refunded-qty tracking per line reconstructed from Event Log (blocks double-refund -> `REFUND_QTY_EXCEEDED`!)
  /// - Explicit disposition (`restockToShelf`, `damagedDefect`, `writeOffScrap`)
  /// - Optional/policy-enforced supervisor override
  /// - Ukrainian ПРРО return fiscal receipt (`prro_return_receipt`)
  Future<PosRefundResult> processRefund({
    required RequestContext ctx,
    required String saleId,
    required String shiftId,
    required List<RefundLineRequest> lines,
    required String reason,
    int? explicitAmountMinor,
    SupervisorOverrideToken? supervisorOverride,
    DeviceContextSnapshot? deviceContext,
  }) async {
    final accessDecision = _enforceContextIfConfigured(ctx, deviceContext);
    engine.authorize(ctx, Permissions.posRefund);

    assertDomain(lines.isNotEmpty, 'EMPTY_REFUND', 'At least one refund line is required');
    final sale = engine.state.posSales[saleId];
    assertDomain(sale != null, 'SALE_NOT_FOUND', 'Unknown sale: $saleId');
    assertDomain(sale!.status == SaleStatus.completed, 'SALE_NOT_COMPLETED', 'Only completed sales can be refunded');
    final shift = engine.state.posShifts[shiftId];
    assertDomain(shift != null, 'SHIFT_NOT_FOUND', 'Unknown shift: $shiftId');
    assertDomain(shift!.status == PosShiftStatus.open, 'SHIFT_NOT_OPEN', 'Shift "$shiftId" must be open to process refund');

    final remainingRefundable = sale.totalMinor - sale.refundedMinor;
    assertDomain(
      remainingRefundable > 0,
      'REFUND_EXCEEDS_SALE_TOTAL',
      'Sale "$saleId" has no remaining refundable balance',
    );

    final cashierId = ctx.actorId ?? 'bootstrap';
    SupervisorOverrideToken? appliedOverride;
    if (policy.requireSupervisorForRefund) {
      assertDomain(
        supervisorOverride != null,
        'SUPERVISOR_OVERRIDE_REQUIRED',
        'Supervisor override is required for refunds by policy',
      );
      await verifySupervisorOverride(
        token: supervisorOverride!,
        cashierId: cashierId,
        requiredDiscountBps: 0,
      );
      appliedOverride = supervisorOverride;
    } else if (supervisorOverride != null) {
      await verifySupervisorOverride(
        token: supervisorOverride,
        cashierId: cashierId,
        requiredDiscountBps: 0,
      );
      appliedOverride = supervisorOverride;
    }

    // Reconstruct cumulative refunded quantities per line directly from authoritative Event Log!
    final allEvents = await engine.eventStore.readAll();
    final alreadyRefundedByLine = _computeCumulativeRefundedQtyByLine(allEvents, saleId);

    final lineMap = <String, SaleLineItem>{for (final l in sale.lines) l.lineId: l};
    final requestedByLine = <String, double>{};
    final restockByLineAndNode = <String, Map<String, double>>{};
    final outcomes = <RefundLineOutcome>[];
    var computedRefundAmount = 0;

    for (final req in lines) {
      final saleLine = lineMap[req.lineId];
      assertDomain(saleLine != null, 'LINE_NOT_FOUND', 'Line "${req.lineId}" does not belong to sale "$saleId"');

      final prevQty = (alreadyRefundedByLine[req.lineId] ?? 0.0) + (requestedByLine[req.lineId] ?? 0.0);
      final nextCumulative = prevQty + req.quantity;
      assertDomain(
        nextCumulative <= saleLine!.quantity + 1e-9,
        'REFUND_QTY_EXCEEDED',
        'Refund quantity for line "${req.lineId}" ($nextCumulative) exceeds originally sold quantity (${saleLine.quantity})',
      );
      requestedByLine[req.lineId] = (requestedByLine[req.lineId] ?? 0.0) + req.quantity;

      final lineAmount = ((saleLine.lineTotalMinor * req.quantity) / saleLine.quantity).round();
      computedRefundAmount += lineAmount;

      String? targetRestockNode;
      if (req.disposition == RefundDisposition.restockToShelf) {
        targetRestockNode = req.restockNodeId ?? saleLine.nodeId;
      } else if (req.disposition == RefundDisposition.damagedDefect && req.restockNodeId != null) {
        // Explicit quarantine node specified for defective unit -> route to quarantine, NOT sellable shelf.
        targetRestockNode = req.restockNodeId;
      }

      if (targetRestockNode != null) {
        final nodeObj = engine.state.nodes[targetRestockNode];
        assertDomain(
          nodeObj != null && !nodeObj.deleted,
          'NODE_NOT_FOUND',
          'Active restock/quarantine node "$targetRestockNode" not found',
        );
        final byNode = restockByLineAndNode.putIfAbsent(req.lineId, () => <String, double>{});
        byNode[targetRestockNode] = (byNode[targetRestockNode] ?? 0.0) + req.quantity;
      }

      outcomes.add(RefundLineOutcome(
        lineId: req.lineId,
        itemId: saleLine.itemId,
        refundedQuantity: req.quantity,
        cumulativeRefundedQuantity: nextCumulative,
        disposition: req.disposition,
        amountMinor: lineAmount,
        restockedNodeId: targetRestockNode,
      ));
    }

    final refundAmount = explicitAmountMinor ?? computedRefundAmount.clamp(1, remainingRefundable);
    assertPositiveMinor(refundAmount, 'refundAmountMinor');
    assertDomain(
      refundAmount <= remainingRefundable,
      'REFUND_EXCEEDS_SALE_TOTAL',
      'Refund amount ($refundAmount) exceeds remaining refundable sale total ($remainingRefundable)',
    );

    // Find original fiscal number if any (only fiscalize AFTER all shift, node, qty & amount validations pass!)
    final origReceipt = sale.fiscalReceiptId == null ? null : engine.state.posReceipts[sale.fiscalReceiptId!];
    final prroReturn = await prroAdapter.fiscalizeReturn(
      refundId: 'pending-ref-$saleId',
      saleId: saleId,
      originalFiscalNumber: origReceipt?.fiscalNumber,
      amountMinor: refundAmount,
      currency: sale.currency,
      reason: reason,
    );

    final refundMetadata = <String, Object?>{
      'lineOutcomes': outcomes.map((o) => o.toJson()).toList(growable: false),
      'prroReturnReceipt': prroReturn.toJson(),
      if (appliedOverride != null) 'supervisorOverride': appliedOverride.toJson(),
      if (accessDecision != null) 'accessAudit': accessDecision.auditMetadata,
    };

    final refundRecord = await engine.processRefund(
      ctx: ctx,
      saleId: saleId,
      shiftId: shiftId,
      amountMinor: refundAmount,
      reason: reason,
      restockItems: restockByLineAndNode.isNotEmpty,
      restockByLineAndNode: restockByLineAndNode.isEmpty ? null : restockByLineAndNode,
      metadata: refundMetadata,
    );

    // Update local cash drawer if sale included cash
    final hadCash = sale.paymentIds.any((pid) => engine.state.posPayments[pid]?.method == PaymentMethod.cash);
    if (hadCash) {
      cashAdapter.payoutRefund(refundId: refundRecord.id, amountMinor: refundAmount);
    }

    final finalPrroReturn = PrroReturnReceipt(
      refundId: refundRecord.id,
      saleId: saleId,
      originalFiscalNumber: origReceipt?.fiscalNumber,
      fiscalNumber: prroReturn.fiscalNumber,
      fiscalSignature: prroReturn.fiscalSignature,
      taxQrUri: prroReturn.taxQrUri,
      eReceiptPayload: prroReturn.eReceiptPayload,
      amountMinor: prroReturn.amountMinor,
      currency: prroReturn.currency,
      offlineMode: prroReturn.offlineMode,
      queuedOffline: prroReturn.queuedOffline,
      issuedAt: prroReturn.issuedAt,
    );

    return PosRefundResult(
      refundRecord: refundRecord,
      lineOutcomes: outcomes,
      prroReturnReceipt: finalPrroReturn,
      appliedOverride: appliedOverride,
      accessDecision: accessDecision,
    );
  }

  /// Atomically closes a POS shift and builds an immutable [ShiftZReport] reconciled from the Event Log.
  Future<ShiftZReport> closeShiftAndBuildZReport({
    required RequestContext ctx,
    required String shiftId,
    required int countedCashMinor,
    DeviceContextSnapshot? deviceContext,
  }) async {
    _enforceContextIfConfigured(ctx, deviceContext);
    await engine.closeShift(
      ctx: ctx,
      shiftId: shiftId,
      closingCashMinor: countedCashMinor,
    );
    return buildShiftZReport(ctx: ctx, shiftId: shiftId);
  }

  /// Builds a deterministic [ShiftZReport] directly from the authoritative Event Log & projection.
  Future<ShiftZReport> buildShiftZReport({
    required RequestContext ctx,
    required String shiftId,
  }) async {
    engine.authorize(ctx, Permissions.posRead);
    final shift = engine.state.posShifts[shiftId];
    assertDomain(shift != null, 'SHIFT_NOT_FOUND', 'Unknown shift: $shiftId');

    final allEvents = await engine.eventStore.readAll();
    var salesCount = 0;
    var refundsCount = 0;
    var grossSalesMinor = 0;
    var discountsTotalMinor = 0;
    var taxTotalMinor = 0;
    var netSalesMinor = 0;
    var refundsTotalMinor = 0;
    final totalsByTender = <String, int>{};
    String? closeEventId;

    final shiftSaleIds = <String>{};
    for (final env in allEvents) {
      if (env.eventType == DomainEventType.saleCompleted && env.payload['shiftId'] == shiftId) {
        salesCount++;
        final saleId = env.payload['saleId'] as String? ?? env.aggregateId;
        shiftSaleIds.add(saleId);
        final total = env.payload['totalMinor'] as int? ?? 0;
        final tax = env.payload['taxMinor'] as int? ?? 0;
        final meta = env.payload['metadata'] as Map<Object?, Object?>?;
        final gross = (meta?['grossMinor'] as int?) ?? (total - tax);
        final disc = (meta?['totalDiscountMinor'] as int?) ?? 0;

        grossSalesMinor += gross;
        discountsTotalMinor += disc;
        taxTotalMinor += tax;
        netSalesMinor += total;

        final tendersMeta = meta?['tenders'] as List<Object?>?;
        if (tendersMeta != null && tendersMeta.isNotEmpty) {
          for (final item in tendersMeta) {
            if (item is Map<Object?, Object?>) {
              final method = item['method'] as String? ?? 'unknown';
              final applied = item['appliedMinor'] as int? ?? 0;
              totalsByTender[method] = (totalsByTender[method] ?? 0) + applied;
            }
          }
        } else {
          final payIds = (env.payload['paymentIds'] as List<Object?>? ?? const <Object?>[]).cast<String>();
          for (final pid in payIds) {
            final pay = engine.state.posPayments[pid];
            if (pay != null) {
              final key = pay.method == PaymentMethod.nfcTapToPay ? 'softpos_nfc' : pay.method.wireName;
              totalsByTender[key] = (totalsByTender[key] ?? 0) + pay.amountMinor;
            }
          }
        }
      } else if (env.eventType == DomainEventType.refundProcessed && env.payload['shiftId'] == shiftId) {
        refundsCount++;
        refundsTotalMinor += env.payload['amountMinor'] as int? ?? 0;
      } else if (env.eventType == DomainEventType.shiftClosed && env.aggregateId == shiftId) {
        closeEventId = env.eventId;
      }
    }

    final reportHash = CanonicalJson.sha256Hex(<String, Object?>{
      'shiftId': shift!.id,
      'status': shift.status.name,
      'openingFloatMinor': shift.openingCashMinor,
      'salesCount': salesCount,
      'refundsCount': refundsCount,
      'grossSalesMinor': grossSalesMinor,
      'discountsTotalMinor': discountsTotalMinor,
      'taxTotalMinor': taxTotalMinor,
      'netSalesMinor': netSalesMinor,
      'totalsByTender': totalsByTender,
      'refundsTotalMinor': refundsTotalMinor,
      'expectedCashMinor': shift.expectedCashMinor,
      'countedCashMinor': shift.closingCashMinor,
      'cashVarianceMinor': shift.discrepancyMinor,
      'immutableCloseEventId': closeEventId,
    });

    return ShiftZReport(
      shiftId: shift.id,
      deviceId: shift.deviceId,
      warehouseNodeId: shift.warehouseNodeId,
      currency: shift.currency,
      status: shift.status,
      openedBy: shift.openedBy,
      openedAt: shift.openedAt,
      closedBy: shift.closedBy,
      closedAt: shift.closedAt,
      openingFloatMinor: shift.openingCashMinor,
      salesCount: salesCount,
      refundsCount: refundsCount,
      grossSalesMinor: grossSalesMinor,
      discountsTotalMinor: discountsTotalMinor,
      taxTotalMinor: taxTotalMinor,
      netSalesMinor: netSalesMinor,
      totalsByTender: totalsByTender,
      refundsTotalMinor: refundsTotalMinor,
      cashRefundsMinor: shift.cashRefundsMinor,
      expectedCashMinor: shift.expectedCashMinor,
      countedCashMinor: shift.closingCashMinor,
      cashVarianceMinor: shift.discrepancyMinor,
      immutableCloseEventId: closeEventId,
      reportHash: reportHash,
    );
  }

  AccessPolicyDecision? _enforceContextIfConfigured(
    RequestContext ctx,
    DeviceContextSnapshot? deviceContext,
  ) {
    final evaluator = accessEvaluator;
    if (evaluator == null) return null;
    assertDomain(
      deviceContext != null,
      AccessPolicyErrorCodes.wifiSsidDenied,
      'DeviceContextSnapshot is required when contextual access policy is enabled',
    );
    return evaluator.enforce(
      snapshot: deviceContext!,
      actorId: ctx.actorId,
      engine: engine,
    );
  }

  void _preValidateStockAvailability(List<PosCartLineRequest> lines) {
    final plannedQtyByKey = <String, double>{};
    final plannedReservationIds = <String>{};
    for (final line in lines) {
      final item = engine.state.items[line.itemId];
      assertDomain(
        item != null && !item.deleted && item.status == ItemStatus.active,
        'ITEM_NOT_FOUND',
        'Active item "${line.itemId}" not found',
      );
      final atNode = engine.state
          .activePlacementsForItem(line.itemId)
          .where((p) => p.nodeId == line.nodeId)
          .toList(growable: false);
      assertDomain(
        atNode.length == 1,
        'INSUFFICIENT_STOCK',
        'No active placement for item "${line.itemId}" at node "${line.nodeId}"',
      );
      final pl = atNode.first;
      final key = '${line.itemId}::${line.nodeId}';
      if (line.reservationId != null) {
        assertDomain(
          plannedReservationIds.add(line.reservationId!),
          'DUPLICATE_RESERVATION_IN_SALE',
          'Duplicate reservation "${line.reservationId}" in checkout',
        );
        final res = engine.state.reservations[line.reservationId!];
        assertDomain(
          res != null && res.status == ReservationStatus.active,
          'RESERVATION_NOT_ACTIVE',
          'Reservation "${line.reservationId}" is not active',
        );
      } else {
        final reserved = engine.state.activeReservedQuantity(line.itemId, line.nodeId);
        final nextPlanned = (plannedQtyByKey[key] ?? 0.0) + line.quantity;
        final avail = pl.quantity - reserved;
        assertDomain(
          nextPlanned <= avail + 1e-9,
          'INSUFFICIENT_STOCK',
          'Insufficient available stock for "${line.itemId}" at "${line.nodeId}" (requested $nextPlanned, available $avail)',
        );
        plannedQtyByKey[key] = nextPlanned;
      }
    }
  }

  Map<String, double> _computeCumulativeRefundedQtyByLine(
    List<EventEnvelope> events,
    String saleId,
  ) {
    final map = <String, double>{};
    for (final env in events) {
      if (env.eventType != DomainEventType.refundProcessed) continue;
      if (env.payload['saleId'] != saleId) continue;
      final meta = env.payload['metadata'] as Map<Object?, Object?>?;
      final outcomes = meta?['lineOutcomes'] as List<Object?>?;
      if (outcomes == null) continue;
      for (final raw in outcomes) {
        if (raw is Map<Object?, Object?>) {
          final lid = raw['lineId'] as String?;
          final qty = (raw['refundedQuantity'] as num?)?.toDouble();
          if (lid != null && qty != null && qty > 0) {
            map[lid] = (map[lid] ?? 0.0) + qty;
          }
        }
      }
    }
    return map;
  }
}
