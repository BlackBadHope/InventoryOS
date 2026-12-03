import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:inventory_core/inventory_core.dart';
import 'package:inventory_enterprise/inventory_enterprise.dart';

import '../platform/native_hardware_bridge.dart';
import 'inventory_controller.dart';

@immutable
class PosCartItem {
  const PosCartItem({
    required this.itemId,
    required this.nodeId,
    required this.label,
    required this.sku,
    required this.quantity,
    required this.unitPriceMinor,
    this.discount,
    this.taxBps,
  });

  final String itemId;
  final String nodeId;
  final String label;
  final String sku;
  final double quantity;
  final int unitPriceMinor;
  final PosDiscount? discount;
  final int? taxBps;

  PosCartLineRequest toLineRequest() => PosCartLineRequest(
        itemId: itemId,
        nodeId: nodeId,
        quantity: quantity,
        unitPriceMinor: unitPriceMinor,
        discount: discount,
        taxBps: taxBps,
        label: label,
      );

  PosCartItem copyWith({
    double? quantity,
    int? unitPriceMinor,
    PosDiscount? discount,
    bool clearDiscount = false,
    int? taxBps,
  }) {
    return PosCartItem(
      itemId: itemId,
      nodeId: nodeId,
      label: label,
      sku: sku,
      quantity: quantity ?? this.quantity,
      unitPriceMinor: unitPriceMinor ?? this.unitPriceMinor,
      discount: clearDiscount ? null : (discount ?? this.discount),
      taxBps: taxBps ?? this.taxBps,
    );
  }
}

@immutable
class PosEnterpriseState {
  const PosEnterpriseState({
    this.cart = const <PosCartItem>[],
    this.orderDiscount,
    this.activeOverride,
    this.policy = const PosCommercePolicy(),
    this.computedTotals,
    this.enforcePerimeter = false,
    required this.accessPolicy,
    required this.deviceContext,
    this.lastAccessDecision,
    this.prroOnline = true,
    this.pendingPrroQueueCount = 0,
    this.lastCheckout,
    this.lastRefund,
    this.lastZReport,
    this.lastPrintedBytes,
    this.lastPrintKind,
    this.lastAuditBundle,
    this.lastAuditVerification,
    this.lastErpCsv,
    this.lastErpPreview,
    this.lastErpApplyResult,
    this.bondedPrinters = const <BondedBluetoothPrinter>[],
    this.selectedBluetoothPrinter,
    this.lastHardwareStatus,
    this.isBusy = false,
    this.lastError,
  });

  final List<PosCartItem> cart;
  final PosDiscount? orderDiscount;
  final SupervisorOverrideToken? activeOverride;
  final PosCommercePolicy policy;
  final PosTotalsBreakdown? computedTotals;

  final bool enforcePerimeter;
  final ContextAccessPolicy accessPolicy;
  final DeviceContextSnapshot deviceContext;
  final AccessPolicyDecision? lastAccessDecision;

  final bool prroOnline;
  final int pendingPrroQueueCount;

  final PosCheckoutResult? lastCheckout;
  final PosRefundResult? lastRefund;
  final ShiftZReport? lastZReport;
  final int? lastPrintedBytes;
  final String? lastPrintKind;

  final AuditExportBundle? lastAuditBundle;
  final AuditVerificationResult? lastAuditVerification;
  final String? lastErpCsv;
  final ErpImportPreview? lastErpPreview;
  final ErpImportApplyResult? lastErpApplyResult;

  final List<BondedBluetoothPrinter> bondedPrinters;
  final BondedBluetoothPrinter? selectedBluetoothPrinter;
  final String? lastHardwareStatus;

  final bool isBusy;
  final String? lastError;

  bool hasValidOverrideFor({
    required String activeCashierId,
    required DateTime nowUtc,
  }) {
    final ov = activeOverride;
    if (ov == null) return false;
    if (ov.cashierId != activeCashierId) return false;
    final expiresAt = DateTime.tryParse(ov.expiresAt)?.toUtc();
    if (expiresAt == null || !expiresAt.isAfter(nowUtc.toUtc())) {
      return false;
    }
    final totals = computedTotals;
    if (totals != null &&
        ov.maxApprovedDiscountBps < totals.effectiveDiscountBps) {
      return false;
    }
    return true;
  }

  bool needsSupervisorOverrideFor({
    required String activeCashierId,
    required DateTime nowUtc,
  }) {
    final totals = computedTotals;
    if (totals == null) return false;
    if (totals.effectiveDiscountBps <= policy.maxCashierDiscountBps) {
      return false;
    }
    return !hasValidOverrideFor(
      activeCashierId: activeCashierId,
      nowUtc: nowUtc,
    );
  }

  PosEnterpriseState copyWith({
    List<PosCartItem>? cart,
    PosDiscount? orderDiscount,
    bool clearOrderDiscount = false,
    SupervisorOverrideToken? activeOverride,
    bool clearActiveOverride = false,
    PosCommercePolicy? policy,
    PosTotalsBreakdown? computedTotals,
    bool clearComputedTotals = false,
    bool? enforcePerimeter,
    ContextAccessPolicy? accessPolicy,
    DeviceContextSnapshot? deviceContext,
    AccessPolicyDecision? lastAccessDecision,
    bool? prroOnline,
    int? pendingPrroQueueCount,
    PosCheckoutResult? lastCheckout,
    PosRefundResult? lastRefund,
    ShiftZReport? lastZReport,
    int? lastPrintedBytes,
    String? lastPrintKind,
    AuditExportBundle? lastAuditBundle,
    AuditVerificationResult? lastAuditVerification,
    bool clearAuditVerification = false,
    String? lastErpCsv,
    ErpImportPreview? lastErpPreview,
    bool clearErpPreview = false,
    ErpImportApplyResult? lastErpApplyResult,
    List<BondedBluetoothPrinter>? bondedPrinters,
    BondedBluetoothPrinter? selectedBluetoothPrinter,
    bool clearSelectedBluetoothPrinter = false,
    String? lastHardwareStatus,
    bool clearHardwareStatus = false,
    bool? isBusy,
    String? lastError,
    bool clearError = false,
  }) {
    return PosEnterpriseState(
      cart: cart ?? this.cart,
      orderDiscount: clearOrderDiscount ? null : (orderDiscount ?? this.orderDiscount),
      activeOverride:
          clearActiveOverride ? null : (activeOverride ?? this.activeOverride),
      policy: policy ?? this.policy,
      computedTotals:
          clearComputedTotals ? null : (computedTotals ?? this.computedTotals),
      enforcePerimeter: enforcePerimeter ?? this.enforcePerimeter,
      accessPolicy: accessPolicy ?? this.accessPolicy,
      deviceContext: deviceContext ?? this.deviceContext,
      lastAccessDecision: lastAccessDecision ?? this.lastAccessDecision,
      prroOnline: prroOnline ?? this.prroOnline,
      pendingPrroQueueCount:
          pendingPrroQueueCount ?? this.pendingPrroQueueCount,
      lastCheckout: lastCheckout ?? this.lastCheckout,
      lastRefund: lastRefund ?? this.lastRefund,
      lastZReport: lastZReport ?? this.lastZReport,
      lastPrintedBytes: lastPrintedBytes ?? this.lastPrintedBytes,
      lastPrintKind: lastPrintKind ?? this.lastPrintKind,
      lastAuditBundle: lastAuditBundle ?? this.lastAuditBundle,
      lastAuditVerification: clearAuditVerification
          ? null
          : (lastAuditVerification ?? this.lastAuditVerification),
      lastErpCsv: lastErpCsv ?? this.lastErpCsv,
      lastErpPreview:
          clearErpPreview ? null : (lastErpPreview ?? this.lastErpPreview),
      lastErpApplyResult: lastErpApplyResult ?? this.lastErpApplyResult,
      bondedPrinters: bondedPrinters ?? this.bondedPrinters,
      selectedBluetoothPrinter: clearSelectedBluetoothPrinter
          ? null
          : (selectedBluetoothPrinter ?? this.selectedBluetoothPrinter),
      lastHardwareStatus: clearHardwareStatus
          ? null
          : (lastHardwareStatus ?? this.lastHardwareStatus),
      isBusy: isBusy ?? this.isBusy,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

final class _DualBluetoothPrinterPort implements BluetoothPrinterPort {
  _DualBluetoothPrinterPort({
    required InMemoryBluetoothPrinterPort previewPort,
    required NativeBluetoothThermalPrinterTransport nativeTransport,
  })  : _previewPort = previewPort,
        _nativeTransport = nativeTransport;

  final InMemoryBluetoothPrinterPort _previewPort;
  final NativeBluetoothThermalPrinterTransport _nativeTransport;

  @override
  bool get isConnected => _nativeTransport.selectedPrinter != null
      ? _nativeTransport.isConnected
      : _previewPort.isConnected;

  @override
  Future<void> writeBytes(Uint8List data) async {
    if (_previewPort.isConnected) {
      await _previewPort.writeBytes(data);
    }
    if (_nativeTransport.selectedPrinter != null) {
      await _nativeTransport.writeBytes(data);
    } else if (!_previewPort.isConnected) {
      throw const DomainError(
        'PRINTER_DISCONNECTED',
        'Bluetooth thermal printer is not connected',
      );
    }
  }
}

final posControllerProvider =
    NotifierProvider<PosController, PosEnterpriseState>(PosController.new);

class PosController extends Notifier<PosEnterpriseState> {
  static const double defaultStoreLat = 50.4501;
  static const double defaultStoreLon = 30.5234;
  static const String defaultStoreSsid = 'InventoryOS-Store-WiFi';

  late final ReferenceSoftPosAdapter _softPosAdapter = ReferenceSoftPosAdapter();
  late final LocalCashDrawerAdapter _cashAdapter = LocalCashDrawerAdapter();
  late final InMemoryBluetoothPrinterPort _printerPort =
      InMemoryBluetoothPrinterPort(isConnected: true);

  NativeBluetoothThermalPrinterTransport? _nativePrinterTransport;
  BluetoothThermalPrinterAdapter? _printerAdapterInstance;

  ReferenceQrPaymentAdapter? _qrAdapter;
  PrroFiscalAdapter? _prroAdapter;
  AccessPolicyEvaluator? _accessEvaluator;
  ContextAccessPolicy? _evaluatorPolicy;
  int _reqSeq = 0;

  NativeHardwareBridge get hardwareBridge =>
      ref.read(nativeHardwareBridgeProvider);

  NativeBluetoothThermalPrinterTransport get nativePrinterTransport =>
      _nativePrinterTransport ??= NativeBluetoothThermalPrinterTransport(
        bridge: hardwareBridge,
        selectedPrinter: state.selectedBluetoothPrinter,
      );

  BluetoothThermalPrinterAdapter get _printerAdapter =>
      _printerAdapterInstance ??= BluetoothThermalPrinterAdapter(
        port: _DualBluetoothPrinterPort(
          previewPort: _printerPort,
          nativeTransport: nativePrinterTransport,
        ),
        storeName: 'InventoryOS Store',
        paperWidth: ThermalPaperWidth.mm58,
      );

  InMemoryBluetoothPrinterPort get printerPort => _printerPort;
  ReferenceSoftPosAdapter get softPosAdapter => _softPosAdapter;
  LocalCashDrawerAdapter get cashAdapter => _cashAdapter;

  @override
  PosEnterpriseState build() {
    final defaultZone = GeofenceZone(
      id: 'store-kyiv-hq',
      name: 'Main Store Perimeter',
      lat: defaultStoreLat,
      lon: defaultStoreLon,
      radiusMeters: 150.0,
      maxAccuracyMeters: 50.0,
    );
    final defaultPolicy = ContextAccessPolicy(
      allowedSsids: const <String>[defaultStoreSsid],
      gracePeriodSeconds: 120,
      geofenceZone: defaultZone,
      exemptRoles: const <String>['Owner', 'Admin'],
    );
    final invCtrl = ref.read(inventoryControllerProvider.notifier);
    final now = invCtrl.isReady ? invCtrl.clock.nowUtc() : DateTime.now().toUtc();
    final deviceId = invCtrl.isReady ? invCtrl.deviceId : 'local-mobile-pos';

    final initialContext = DeviceContextSnapshot(
      deviceId: deviceId,
      wifiSsid: defaultStoreSsid,
      gpsLat: defaultStoreLat,
      gpsLon: defaultStoreLon,
      gpsAccuracyMeters: 12.0,
      observedAt: now,
    );

    return PosEnterpriseState(
      accessPolicy: defaultPolicy,
      deviceContext: initialContext,
    );
  }

  InventoryController get _inv => ref.read(inventoryControllerProvider.notifier);

  ReferenceQrPaymentAdapter get qrAdapter {
    _qrAdapter ??= ReferenceQrPaymentAdapter(
      clock: _inv.clock,
      autoConfirmPaid: true,
    );
    return _qrAdapter!;
  }

  PrroFiscalAdapter get prroAdapter {
    _prroAdapter ??= PrroFiscalAdapter(
      clock: _inv.clock,
      signer: _inv.signer,
      isOnline: state.prroOnline,
    );
    _prroAdapter!.isOnline = state.prroOnline;
    return _prroAdapter!;
  }

  AccessPolicyEvaluator get accessEvaluator {
    if (_accessEvaluator == null || !identical(_evaluatorPolicy, state.accessPolicy)) {
      _evaluatorPolicy = state.accessPolicy;
      _accessEvaluator = AccessPolicyEvaluator(
        policy: state.accessPolicy,
        clock: _inv.clock,
      );
    }
    return _accessEvaluator!;
  }

  PosCommerceService _buildService({PosCommercePolicy? policyOverride}) {
    return PosCommerceService(
      engine: _inv.engine,
      policy: policyOverride ?? state.policy,
      softPosAdapter: _softPosAdapter,
      qrPaymentAdapter: qrAdapter,
      cashAdapter: _cashAdapter,
      prroAdapter: prroAdapter,
      printerAdapter: _printerAdapter,
      accessEvaluator: state.enforcePerimeter ? accessEvaluator : null,
      overrideVerifier: _inv.signer,
    );
  }

  void _guardNotBusy(String operation) {
    if (state.isBusy) {
      throw DomainError(
        'POS_BUSY',
        'Another POS operation is already in progress ($operation)',
      );
    }
  }

  bool get needsSupervisorOverride => _inv.isReady
      ? state.needsSupervisorOverrideFor(
          activeCashierId: _inv.activeActorId,
          nowUtc: _inv.clock.nowUtc(),
        )
      : false;

  bool get hasValidActiveOverride => _inv.isReady
      ? state.hasValidOverrideFor(
          activeCashierId: _inv.activeActorId,
          nowUtc: _inv.clock.nowUtc(),
        )
      : false;

  RequestContext _ctx() {
    _reqSeq++;
    return RequestContext(
      actorId: _inv.activeActorId,
      deviceId: _inv.deviceId,
      idempotencyKey:
          'pos-${_inv.deviceId}-${_inv.clock.nowUtc().microsecondsSinceEpoch}-$_reqSeq',
    );
  }

  DeviceContextSnapshot _freshDeviceContext() {
    final cur = state.deviceContext;
    return DeviceContextSnapshot(
      deviceId: _inv.deviceId,
      wifiSsid: cur.wifiSsid,
      gpsLat: cur.gpsLat,
      gpsLon: cur.gpsLon,
      gpsAccuracyMeters: cur.gpsAccuracyMeters,
      observedAt: cur.observedAt,
    );
  }

  PosTotalsBreakdown? _recalculateTotals(
    List<PosCartItem> cart,
    PosDiscount? orderDiscount, {
    PosCommercePolicy? policyOverride,
  }) {
    if (cart.isEmpty || !_inv.isReady) return null;
    final service = _buildService(policyOverride: policyOverride);
    return service.calculateTotals(
      lines: cart.map((c) => c.toLineRequest()).toList(growable: false),
      orderDiscount: orderDiscount,
    );
  }

  // -------------------------------------------------------------------------
  // Policy & Cart Operations
  // -------------------------------------------------------------------------

  void setCommercePolicy(PosCommercePolicy policy) {
    final totals = _recalculateTotals(
      state.cart,
      state.orderDiscount,
      policyOverride: policy,
    );
    state = state.copyWith(
      policy: policy,
      computedTotals: totals,
      clearComputedTotals: totals == null,
      clearError: true,
    );
  }

  void addToCart({
    required String itemId,
    required String nodeId,
    required String label,
    required String sku,
    required int unitPriceMinor,
    double quantity = 1,
    int? taxBps,
  }) {
    final next = List<PosCartItem>.from(state.cart);
    final idx = next.indexWhere((c) => c.itemId == itemId && c.nodeId == nodeId);
    if (idx >= 0) {
      final existing = next[idx];
      next[idx] = existing.copyWith(quantity: existing.quantity + quantity);
    } else {
      next.add(PosCartItem(
        itemId: itemId,
        nodeId: nodeId,
        label: label,
        sku: sku,
        quantity: quantity,
        unitPriceMinor: unitPriceMinor,
        taxBps: taxBps,
      ));
    }
    final totals = _recalculateTotals(next, state.orderDiscount);
    state = state.copyWith(
      cart: List<PosCartItem>.unmodifiable(next),
      computedTotals: totals,
      clearComputedTotals: totals == null,
      clearError: true,
    );
  }

  void updateCartQty(int index, double delta) {
    if (index < 0 || index >= state.cart.length) return;
    final next = List<PosCartItem>.from(state.cart);
    final updatedQty = next[index].quantity + delta;
    if (updatedQty <= 0) {
      next.removeAt(index);
    } else {
      next[index] = next[index].copyWith(quantity: updatedQty);
    }
    final totals = _recalculateTotals(next, state.orderDiscount);
    state = state.copyWith(
      cart: List<PosCartItem>.unmodifiable(next),
      computedTotals: totals,
      clearComputedTotals: totals == null,
      clearActiveOverride: next.isEmpty,
      clearOrderDiscount: next.isEmpty,
      clearError: true,
    );
  }

  void removeCartItem(int index) {
    if (index < 0 || index >= state.cart.length) return;
    final next = List<PosCartItem>.from(state.cart)..removeAt(index);
    final totals = _recalculateTotals(next, state.orderDiscount);
    state = state.copyWith(
      cart: List<PosCartItem>.unmodifiable(next),
      computedTotals: totals,
      clearComputedTotals: totals == null,
      clearActiveOverride: next.isEmpty,
      clearOrderDiscount: next.isEmpty,
      clearError: true,
    );
  }

  void setLineDiscount(int index, PosDiscount? discount) {
    if (index < 0 || index >= state.cart.length) return;
    final next = List<PosCartItem>.from(state.cart);
    next[index] = next[index].copyWith(
      discount: discount,
      clearDiscount: discount == null,
    );
    final totals = _recalculateTotals(next, state.orderDiscount);
    state = state.copyWith(
      cart: List<PosCartItem>.unmodifiable(next),
      computedTotals: totals,
      clearComputedTotals: totals == null,
      clearActiveOverride: true,
      clearError: true,
    );
  }

  void setOrderDiscount(PosDiscount? discount) {
    final totals = _recalculateTotals(state.cart, discount);
    state = state.copyWith(
      orderDiscount: discount,
      clearOrderDiscount: discount == null,
      computedTotals: totals,
      clearComputedTotals: totals == null,
      clearActiveOverride: true,
      clearError: true,
    );
  }

  void clearCart() {
    state = state.copyWith(
      cart: const <PosCartItem>[],
      clearOrderDiscount: true,
      clearActiveOverride: true,
      clearComputedTotals: true,
      clearError: true,
    );
  }

  // -------------------------------------------------------------------------
  // Supervisor Override
  // -------------------------------------------------------------------------

  List<User> eligibleSupervisors() {
    if (!_inv.isReady) return const <User>[];
    final st = _inv.engine.state;
    final cashierId = _inv.activeActorId;
    return st.users.values
        .where((u) =>
            u.status == UserStatus.active &&
            u.id != cashierId &&
            st.effectivePermissionsFor(u.id).contains(Permissions.posDiscountOverride))
        .toList(growable: false);
  }

  Future<SupervisorOverrideToken> issueAndAttachSupervisorOverride({
    required String supervisorId,
    required int maxApprovedDiscountBps,
    required String reason,
    Duration ttl = const Duration(minutes: 15),
  }) async {
    final now = _inv.clock.nowUtc();
    final token = await SupervisorOverrideToken.issue(
      overrideId: 'ovr-${now.microsecondsSinceEpoch}-${++_reqSeq}',
      supervisorId: supervisorId,
      cashierId: _inv.activeActorId,
      maxApprovedDiscountBps: maxApprovedDiscountBps,
      reason: reason,
      issuedAt: now,
      expiresAt: now.add(ttl),
      signer: _inv.signer,
    );
    // Validate through real PosCommerceService before attaching.
    await _buildService().verifySupervisorOverride(
      token: token,
      cashierId: _inv.activeActorId,
      requiredDiscountBps: maxApprovedDiscountBps,
    );
    state = state.copyWith(activeOverride: token, clearError: true);
    return token;
  }

  void clearOverride() {
    state = state.copyWith(clearActiveOverride: true);
  }

  // -------------------------------------------------------------------------
  // Shift Open / Close + Z-Report
  // -------------------------------------------------------------------------

  Future<PosShift> openShift({
    required String warehouseNodeId,
    required int openingCashMinor,
    String currency = 'UAH',
  }) async {
    _guardNotBusy('openShift');
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final shift = await _inv.runSerializedMutation(() async {
        final created = await _buildService().openShift(
          ctx: _ctx(),
          warehouseNodeId: warehouseNodeId,
          openingCashMinor: openingCashMinor,
          currency: currency,
          deviceContext: state.enforcePerimeter ? _freshDeviceContext() : null,
        );
        await _inv.refresh();
        return created;
      });
      state = state.copyWith(isBusy: false);
      return shift;
    } catch (e) {
      state = state.copyWith(isBusy: false, lastError: e.toString());
      rethrow;
    }
  }

  Future<ShiftZReport> closeShift({
    required String shiftId,
    required int countedCashMinor,
  }) async {
    _guardNotBusy('closeShift');
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final report = await _inv.runSerializedMutation(() async {
        final closed = await _buildService().closeShiftAndBuildZReport(
          ctx: _ctx(),
          shiftId: shiftId,
          countedCashMinor: countedCashMinor,
          deviceContext: state.enforcePerimeter ? _freshDeviceContext() : null,
        );
        await _inv.refresh();
        return closed;
      });
      state = state.copyWith(
        isBusy: false,
        lastZReport: report,
        cart: const <PosCartItem>[],
        clearOrderDiscount: true,
        clearActiveOverride: true,
        clearComputedTotals: true,
      );
      return report;
    } catch (e) {
      state = state.copyWith(isBusy: false, lastError: e.toString());
      rethrow;
    }
  }

  Future<ShiftZReport> previewShiftZReport(String shiftId) {
    return _buildService().buildShiftZReport(ctx: _ctx(), shiftId: shiftId);
  }

  // -------------------------------------------------------------------------
  // 2-Tap Checkout, Split Tender, PRRO e-Receipt & Thermal Printing
  // -------------------------------------------------------------------------

  Future<PosCheckoutResult> checkout({
    required String shiftId,
    required List<PosTenderInput> tenders,
    String? customerRef,
    bool issueFiscalReceipt = true,
    bool printReceipt = false,
  }) async {
    _guardNotBusy('checkout');
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final result = await _inv.runSerializedMutation(() async {
        final service = _buildService();
        final completed = await service.checkout(
          ctx: _ctx(),
          shiftId: shiftId,
          lines: state.cart.map((c) => c.toLineRequest()).toList(growable: false),
          tenders: tenders,
          orderDiscount: state.orderDiscount,
          supervisorOverride: state.activeOverride,
          customerRef: customerRef,
          issueFiscalReceipt: issueFiscalReceipt,
          printReceipt: printReceipt,
          deviceContext: state.enforcePerimeter ? _freshDeviceContext() : null,
        );
        await _inv.refresh();
        return completed;
      });
      state = state.copyWith(
        isBusy: false,
        cart: const <PosCartItem>[],
        clearOrderDiscount: true,
        clearActiveOverride: true,
        clearComputedTotals: true,
        lastCheckout: result,
        lastAccessDecision: result.accessDecision ?? state.lastAccessDecision,
        pendingPrroQueueCount: prroAdapter.pendingOfflineQueue.length,
        lastPrintedBytes: result.escPosBytes?.length,
        lastPrintKind: result.printed ? 'ESC/POS' : state.lastPrintKind,
      );
      return result;
    } catch (e) {
      state = state.copyWith(isBusy: false, lastError: e.toString());
      rethrow;
    }
  }

  void setPrroOnline(bool online) {
    prroAdapter.isOnline = online;
    state = state.copyWith(
      prroOnline: online,
      pendingPrroQueueCount: prroAdapter.pendingOfflineQueue.length,
    );
  }

  Future<int> syncOfflinePrroQueue() async {
    final synced = await prroAdapter.syncOfflineQueue();
    state = state.copyWith(
      pendingPrroQueueCount: prroAdapter.pendingOfflineQueue.length,
    );
    return synced;
  }

  Future<Uint8List> printReceiptForCheckout(PosCheckoutResult checkoutResult) async {
    final fiscalNum = checkoutResult.prroReceipt?.fiscalNumber ??
        checkoutResult.fiscalReceipt?.fiscalNumber ??
        'NO-FISCAL';
    final qrData = checkoutResult.prroReceipt?.taxQrUri ??
        checkoutResult.fiscalReceipt?.qrPayload ??
        checkoutResult.sale.id;
    final res = await _printerAdapter.printPosReceipt(
      sale: checkoutResult.sale,
      fiscalNumber: fiscalNum,
      qrPayload: qrData,
      discountMinor: checkoutResult.totals.totalDiscountMinor,
      changeDueMinor: checkoutResult.cashChangeDueMinor,
      tenders: checkoutResult.tenders,
    );
    if (!res.printed) {
      throw DomainError('PRINTER_FAILED', res.errorMessage ?? 'Print failed');
    }
    final bytes = _printerPort.writtenJobs.last;
    final selected = state.selectedBluetoothPrinter;
    state = state.copyWith(
      lastPrintedBytes: bytes.length,
      lastPrintKind: 'ESC/POS',
      lastHardwareStatus: selected != null
          ? 'Printed ${bytes.length} B ESC/POS to ${selected.name}'
          : 'Buffered ${bytes.length} B ESC/POS (Virtual Preview)',
    );
    return bytes;
  }

  Future<Uint8List> printShelfLabel({
    required String title,
    required String sku,
    required String qrData,
    String? priceText,
    String? locationCode,
    LabelLanguage language = LabelLanguage.zpl,
  }) async {
    final bytes = await _printerAdapter.printShelfLabel(
      title: title,
      sku: sku,
      qrData: qrData,
      priceText: priceText,
      locationCode: locationCode,
      language: language,
    );
    final selected = state.selectedBluetoothPrinter;
    state = state.copyWith(
      lastPrintedBytes: bytes.length,
      lastPrintKind: language.name.toUpperCase(),
      lastHardwareStatus: selected != null
          ? 'Printed ${bytes.length} B ${language.name.toUpperCase()} to ${selected.name}'
          : 'Buffered ${bytes.length} B ${language.name.toUpperCase()} (Virtual Preview)',
    );
    return bytes;
  }

  // -------------------------------------------------------------------------
  // Native Hardware Bridge: Bonded Bluetooth Printers & Live Telemetry
  // -------------------------------------------------------------------------

  Future<BondedPrintersResult> refreshBondedPrinters() async {
    final res = await nativePrinterTransport.refreshBondedPrinters();
    final nextSelected = res.ok
        ? nativePrinterTransport.selectedPrinter
        : state.selectedBluetoothPrinter;
    final String status;
    if (res.ok) {
      status = res.printers.isEmpty
          ? 'No bonded Bluetooth printers paired on device'
          : 'Found ${res.printers.length} bonded Bluetooth printer(s)';
    } else if (res.permissionDenied) {
      status = 'Bluetooth permission denied (${res.errorCode})';
    } else {
      status = res.errorMessage ??
          'Bluetooth printers unavailable (${res.errorCode ?? 'UNAVAILABLE'})';
    }
    state = state.copyWith(
      bondedPrinters: res.ok ? res.printers : state.bondedPrinters,
      selectedBluetoothPrinter: nextSelected,
      clearSelectedBluetoothPrinter: nextSelected == null,
      lastHardwareStatus: status,
    );
    return res;
  }

  void selectBluetoothPrinter(BondedBluetoothPrinter? printer) {
    nativePrinterTransport.selectPrinter(printer);
    state = state.copyWith(
      selectedBluetoothPrinter: printer,
      clearSelectedBluetoothPrinter: printer == null,
      lastHardwareStatus: printer == null
          ? 'Printer target: Virtual Preview Buffer'
          : 'Printer target: ${printer.name} (${printer.address})',
      clearError: true,
    );
  }

  Future<LivePerimeterTelemetry> readLiveDeviceTelemetry({
    bool requestFreshGps = true,
  }) async {
    final deviceId = _inv.isReady ? _inv.deviceId : state.deviceContext.deviceId;
    final fallbackNow =
        _inv.isReady ? _inv.clock.nowUtc() : DateTime.now().toUtc();
    final telemetry = await hardwareBridge.readLivePerimeterTelemetry(
      deviceId: deviceId,
      requestFreshGps: requestFreshGps,
      fallbackNow: fallbackNow,
    );

    if (telemetry.hasAnyLiveSignal) {
      updateDeviceContext(
        wifiSsid: telemetry.hasLiveWifi ? telemetry.wifi.ssid : null,
        gpsLat: telemetry.hasLiveGps ? telemetry.gps.latitude : null,
        gpsLon: telemetry.hasLiveGps ? telemetry.gps.longitude : null,
        gpsAccuracyMeters:
            telemetry.hasLiveGps ? telemetry.gps.accuracyMeters : null,
        observedAt: telemetry.snapshot.observedAt,
      );
      final parts = <String>[];
      if (telemetry.hasLiveWifi) {
        parts.add('Wi-Fi "${telemetry.wifi.ssid}"');
      } else {
        parts.add('Wi-Fi n/a (${telemetry.wifi.errorCode ?? 'UNAVAILABLE'})');
      }
      if (telemetry.hasLiveGps) {
        final acc = telemetry.gps.accuracyMeters;
        final accText = acc != null ? ' ±${acc.toStringAsFixed(0)}m' : '';
        parts.add(
          'GPS ${telemetry.gps.latitude!.toStringAsFixed(4)}, '
          '${telemetry.gps.longitude!.toStringAsFixed(4)}$accText',
        );
      } else {
        parts.add('GPS n/a (${telemetry.gps.errorCode ?? 'UNAVAILABLE'})');
      }
      state = state.copyWith(
        lastHardwareStatus: 'Live telemetry: ${parts.join(' · ')}',
      );
    } else {
      final wifiErr = telemetry.wifi.errorCode ?? 'UNAVAILABLE';
      final gpsErr = telemetry.gps.errorCode ?? 'UNAVAILABLE';
      final String status;
      if (wifiErr == 'BRIDGE_UNAVAILABLE' && gpsErr == 'BRIDGE_UNAVAILABLE') {
        status =
            'Live Wi-Fi/GPS unavailable on this platform — using manual perimeter context';
      } else if (wifiErr == 'PERMISSION_DENIED' ||
          gpsErr == 'PERMISSION_DENIED') {
        status =
            'Location/Wi-Fi permission denied — grant permission or use manual perimeter inputs';
      } else {
        status = 'No live sensor fix (Wi-Fi: $wifiErr, GPS: $gpsErr)';
      }
      state = state.copyWith(lastHardwareStatus: status);
    }
    return telemetry;
  }

  // -------------------------------------------------------------------------
  // Returns / Partial Refunds with Stock Disposition
  // -------------------------------------------------------------------------

  Future<PosRefundResult> processRefund({
    required String saleId,
    required String shiftId,
    required List<RefundLineRequest> lines,
    required String reason,
    SupervisorOverrideToken? supervisorOverride,
  }) async {
    _guardNotBusy('processRefund');
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final result = await _inv.runSerializedMutation(() async {
        final refunded = await _buildService().processRefund(
          ctx: _ctx(),
          saleId: saleId,
          shiftId: shiftId,
          lines: lines,
          reason: reason,
          supervisorOverride: supervisorOverride,
          deviceContext: state.enforcePerimeter ? _freshDeviceContext() : null,
        );
        await _inv.refresh();
        return refunded;
      });
      state = state.copyWith(
        isBusy: false,
        lastRefund: result,
        pendingPrroQueueCount: prroAdapter.pendingOfflineQueue.length,
      );
      return result;
    } catch (e) {
      state = state.copyWith(isBusy: false, lastError: e.toString());
      rethrow;
    }
  }

  // -------------------------------------------------------------------------
  // Enterprise Contextual Access Perimeter (Wi-Fi SSID + GPS Geofence)
  // -------------------------------------------------------------------------

  AccessPolicyDecision evaluateCurrentPerimeter() {
    final decision = accessEvaluator.evaluate(
      snapshot: _freshDeviceContext(),
      actorId: _inv.activeActorId,
      engine: _inv.engine,
    );
    state = state.copyWith(lastAccessDecision: decision);
    return decision;
  }

  AccessPolicyDecision updatePerimeterPolicy({
    required bool enforce,
    required Iterable<String> allowedSsids,
    required int gracePeriodSeconds,
    required GeofenceZone zone,
    Iterable<String>? exemptRoles,
  }) {
    final nextPolicy = ContextAccessPolicy(
      allowedSsids: allowedSsids,
      gracePeriodSeconds: gracePeriodSeconds,
      geofenceZone: zone,
      exemptRoles: exemptRoles ?? state.accessPolicy.exemptRoles,
    );
    state = state.copyWith(
      enforcePerimeter: enforce,
      accessPolicy: nextPolicy,
      clearError: true,
    );
    return evaluateCurrentPerimeter();
  }

  AccessPolicyDecision updateDeviceContext({
    String? wifiSsid,
    bool clearWifiSsid = false,
    double? gpsLat,
    double? gpsLon,
    double? gpsAccuracyMeters,
    DateTime? observedAt,
  }) {
    final cur = state.deviceContext;
    final nextCtx = DeviceContextSnapshot(
      deviceId: _inv.isReady ? _inv.deviceId : cur.deviceId,
      wifiSsid: clearWifiSsid ? null : (wifiSsid ?? cur.wifiSsid),
      gpsLat: gpsLat ?? cur.gpsLat,
      gpsLon: gpsLon ?? cur.gpsLon,
      gpsAccuracyMeters: gpsAccuracyMeters ?? cur.gpsAccuracyMeters,
      observedAt: observedAt ?? (_inv.isReady ? _inv.clock.nowUtc() : DateTime.now().toUtc()),
    );
    state = state.copyWith(deviceContext: nextCtx, clearError: true);
    return evaluateCurrentPerimeter();
  }

  AccessPolicyDecision simulateInsideStore() {
    final zone = state.accessPolicy.geofenceZones.isNotEmpty
        ? state.accessPolicy.geofenceZones.first
        : GeofenceZone(
            lat: defaultStoreLat,
            lon: defaultStoreLon,
            radiusMeters: 150,
          );
    final ssid = state.accessPolicy.allowedSsids.isNotEmpty
        ? state.accessPolicy.allowedSsids.first
        : defaultStoreSsid;
    return updateDeviceContext(
      wifiSsid: ssid,
      gpsLat: zone.lat,
      gpsLon: zone.lon,
      gpsAccuracyMeters: 10.0,
    );
  }

  AccessPolicyDecision simulateOutsidePerimeter() {
    final zone = state.accessPolicy.geofenceZones.isNotEmpty
        ? state.accessPolicy.geofenceZones.first
        : GeofenceZone(
            lat: defaultStoreLat,
            lon: defaultStoreLon,
            radiusMeters: 150,
          );
    // Clear Wi-Fi grace cache & shift GPS ~1.5 km away so perimeter triggers immediately.
    accessEvaluator.clearDeviceWifiCache(_inv.deviceId);
    return updateDeviceContext(
      wifiSsid: 'Public-Cafe-Guest',
      gpsLat: zone.lat + 0.015,
      gpsLon: zone.lon + 0.015,
      gpsAccuracyMeters: 12.0,
    );
  }

  // -------------------------------------------------------------------------
  // Enterprise Tamper-Evident Audit Export & Verify
  // -------------------------------------------------------------------------

  Future<AuditExportBundle> exportAudit({
    AuditExportFormat format = AuditExportFormat.jsonl,
  }) async {
    final bundle = await EnterpriseAuditExporter.exportAudit(
      engine: _inv.engine,
      ctx: _ctx(),
      format: format,
      manifestSigner: _inv.signer,
    );
    state = state.copyWith(
      lastAuditBundle: bundle,
      clearAuditVerification: true,
      clearError: true,
    );
    return bundle;
  }

  Future<AuditVerificationResult> verifyAuditBundle([AuditExportBundle? bundle]) async {
    final target = bundle ?? state.lastAuditBundle;
    if (target == null) {
      throw const DomainError('NO_AUDIT_BUNDLE', 'Export an audit bundle first');
    }
    final result = await EnterpriseAuditExporter.verifyAuditExport(
      bundle: target,
      manifestVerifier: _inv.signer,
      eventEnvelopeVerifier: _inv.signer,
    );
    state = state.copyWith(lastAuditVerification: result, clearError: true);
    return result;
  }

  // -------------------------------------------------------------------------
  // Enterprise ERP CSV Connector (Export / Preview / Import)
  // -------------------------------------------------------------------------

  String exportErpCsv() {
    final csv = ErpCsvConnector.exportCatalogAndStockCsv(
      engine: _inv.engine,
      ctx: _ctx(),
    );
    state = state.copyWith(lastErpCsv: csv, clearError: true);
    return csv;
  }

  ErpImportPreview previewErpCsv(String csvContent) {
    final preview = ErpCsvConnector.previewCsvImport(
      engine: _inv.engine,
      ctx: _ctx(),
      csvContent: csvContent,
    );
    state = state.copyWith(lastErpPreview: preview, clearError: true);
    return preview;
  }

  Future<ErpImportApplyResult> applyErpCsv(String csvContent) async {
    _guardNotBusy('applyErpCsv');
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      final result = await _inv.runSerializedMutation(() async {
        final applied = await ErpCsvConnector.applyCsvImport(
          engine: _inv.engine,
          ctx: _ctx(),
          csvContent: csvContent,
        );
        await _inv.refresh();
        return applied;
      });
      state = state.copyWith(
        isBusy: false,
        lastErpPreview: result.preview,
        lastErpApplyResult: result,
      );
      return result;
    } catch (e) {
      state = state.copyWith(isBusy: false, lastError: e.toString());
      rethrow;
    }
  }
}
