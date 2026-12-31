import 'manual_live_execution_guard.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/angel_smartapi_engine.dart';
import '../data/angel_ws_streamer.dart';
import '../data/forever_db.dart';
import 'behavioral_guardrails_engine.dart';
import 'broker_execution_safety.dart';
import 'kronos_mini_engine.dart';
import 'ml_calibration_store.dart';
import 'option_vwap_ema_engine.dart';
import 'risk_engine.dart';

class ManagedBracketTrade {
  final String id;
  final String mode; // 'LIVE' | 'PAPER'
  final String indexName;
  final String expiry;
  final int strike;
  final String optionType; // 'CE' | 'PE'
  final String side; // 'BUY' | 'SELL'
  final String exchange; // 'NFO' | 'BFO'
  final String symbolToken;
  final String tradingSymbol;
  final int quantity;
  int remainingQuantity;
  final int lotSize;
  final double entryPrice;
  double currentSl;
  double targetPrice;
  double trailingStepPts; // Legacy fallback when profitLockPct == 0
  bool breakEvenEnabled;
  double beTriggerPts; // Default +10 pts in favor (customizable per trade)
  double trailActivationPrice; // Default Entry + 15 pts for BUY (customizable for low-premium expiry!)
  double profitLockPct; // Default 90.0 => locks 90% floating profit, 10% breathing space
  bool trailingLockArmed;
  bool beLocked;
  // Partial Profit Booking (TP1 Scale-Out)
  double tp1Price;
  double tp1ExitPct; // e.g. 50.0% to 70.0%
  bool tp1Booked;
  double realizedPartialPnlInr;
  // Broker Order Tracking
  String entryOrderId;
  final List<String> entryOrderIds;
  String slOrderId;
  final List<String> slOrderIds;
  final Map<String, int> slOrderQtyById;
  double highestLtp;
  double lowestLtp;
  double lastLtp;
  double lastSpreadPts;
  double lastSpreadPct;
  bool spreadAlertActive;
  int lastSlModifyMs;
  bool isClosed;
  String statusNote;

  ManagedBracketTrade({
    required this.id,
    required this.mode,
    required this.indexName,
    required this.expiry,
    required this.strike,
    required this.optionType,
    required this.side,
    required this.exchange,
    required this.symbolToken,
    required this.tradingSymbol,
    required this.quantity,
    int? remainingQuantity,
    required this.lotSize,
    required this.entryPrice,
    required this.currentSl,
    required this.targetPrice,
    required this.trailingStepPts,
    required this.breakEvenEnabled,
    this.beTriggerPts = 10.0,
    double? trailActivationPrice,
    this.profitLockPct = 90.0,
    this.trailingLockArmed = true,
    this.beLocked = false,
    this.tp1Price = 0.0,
    this.tp1ExitPct = 50.0,
    this.tp1Booked = false,
    this.realizedPartialPnlInr = 0.0,
    required this.entryOrderId,
    List<String>? entryOrderIds,
    required this.slOrderId,
    List<String>? slOrderIds,
    Map<String, int>? slOrderQtyById,
    required this.lastLtp,
    this.lastSpreadPts = 0.0,
    this.lastSpreadPct = 0.0,
    this.spreadAlertActive = false,
    this.lastSlModifyMs = 0,
    this.isClosed = false,
    this.statusNote = 'ACTIVE',
  })  : remainingQuantity = remainingQuantity ?? quantity,
        trailActivationPrice = trailActivationPrice ??
            (side == 'BUY'
                ? BrokerExecutionSafety.snapToTick(entryPrice + 15.0)
                : BrokerExecutionSafety.snapToTick(math.max(0.05, entryPrice - 15.0))),
        entryOrderIds = entryOrderIds != null
            ? List<String>.from(entryOrderIds)
            : (entryOrderId.isNotEmpty ? [entryOrderId] : <String>[]),
        slOrderIds = slOrderIds != null
            ? List<String>.from(slOrderIds)
            : (slOrderId.isNotEmpty ? [slOrderId] : <String>[]),
        slOrderQtyById = slOrderQtyById != null
            ? Map<String, int>.from(slOrderQtyById)
            : (slOrderId.isNotEmpty
                ? {slOrderId: (remainingQuantity ?? quantity)}
                : <String, int>{}),
        highestLtp = lastLtp > 0 ? lastLtp : entryPrice,
        lowestLtp = lastLtp > 0 ? lastLtp : entryPrice;

  double get unrealizedPnlInr {
    final diff = side == 'BUY' ? (lastLtp - entryPrice) : (entryPrice - lastLtp);
    return (diff * remainingQuantity) + realizedPartialPnlInr;
  }

  double get beActivationPrice => side == 'BUY'
      ? BrokerExecutionSafety.snapToTick(entryPrice + beTriggerPts)
      : BrokerExecutionSafety.snapToTick(math.max(0.05, entryPrice - beTriggerPts));

  double get computedBeLockPrice => LiveTradeBracketManager.computeChargesAwareBreakEvenPrice(
        side: side,
        entryPrice: entryPrice,
        quantity: remainingQuantity > 0 ? remainingQuantity : quantity,
        exchangeSegment: exchange,
      );
}

class QuickPunchResult {
  final bool success;
  final String message;
  final ManagedBracketTrade? bracket;

  const QuickPunchResult({
    required this.success,
    required this.message,
    this.bracket,
  });
}

/// Manages Quick Trade Popup execution (Angel One LIVE or PAPER) with:
/// - Charges-aware Breakeven Lock (ALWAYS >= Entry + ₹2.00 AND covers Buy+Sell statutory charges)
/// - 90% Floating-Profit Trailing Lock (10% breathing space — customizable activation price per trade)
/// - Partial Profit Booking (TP1 Scale-Out + Auto BE Lock + Broker SL Qty Auto-Reduce)
/// - Freeze-quantity auto-slicing, Dynamic SL Buffer, Spread-Spike Guard & 10s Broker Reconciler
class LiveTradeBracketManager {
  static final LiveTradeBracketManager instance = LiveTradeBracketManager._();
  LiveTradeBracketManager._();

  static const double defaultBeTriggerPts = 10.0;
  static const double defaultTrailTriggerPts = 15.0;
  static const double defaultProfitLockPct = 90.0; // 10% breathing space
  static const double minBeExtraRupees = 2.0;

  final List<ManagedBracketTrade> _brackets = [];
  final Set<String> _exitingIds = {};
  final Set<String> _scalingIds = {};
  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);
  Timer? _brokerSyncTimer;
  bool _syncInFlight = false;

  List<ManagedBracketTrade> get activeBrackets =>
      List.unmodifiable(_brackets.where((b) => !b.isClosed));

  @visibleForTesting
  void registerBracketForTest(ManagedBracketTrade b) {
    if (b.mode == 'LIVE') {
      ManualLiveExecutionGuard.instance.registerAuthorizedLiveBracket(
        bracketId: b.id,
        symbolToken: b.symbolToken,
        maxQty: b.quantity,
      );
    }
    _brackets.insert(0, b);
    versionNotifier.value++;
  }

  @visibleForTesting
  void clearBracketsForTest() {
    _brackets.clear();
    _exitingIds.clear();
    _scalingIds.clear();
    _brokerSyncTimer?.cancel();
    _brokerSyncTimer = null;
    versionNotifier.value++;
  }

  static double snapToTick(double price, {double tickSize = 0.05}) =>
      BrokerExecutionSafety.snapToTick(price, tickSize: tickSize);

  /// Computes Breakeven Lock price that ALWAYS recovers round-trip Buy+Sell statutory charges
  /// AND sits at least ₹2.00 in favor of buying price (never below Entry + ₹2.00 for BUY).
  static double computeChargesAwareBreakEvenPrice({
    required String side,
    required double entryPrice,
    required int quantity,
    String exchangeSegment = 'NFO',
    double minExtraPts = minBeExtraRupees,
    double tickSize = 0.05,
  }) {
    final safeQty = math.max(1, quantity);
    final costs = RiskEngine.computeRoundTripCostsAndSlippage(
      entryPremium: entryPrice,
      exitPremium: entryPrice + minExtraPts,
      quantity: safeQty,
      spreadPct: 0.0,
      exchangeSegment: exchangeSegment,
    );
    final chargesPerUnit = costs.totalStatutoryChargesInr / safeQty;
    final requiredOffset = math.max(minExtraPts, chargesPerUnit + tickSize);
    if (side == 'BUY') {
      return snapToTick(entryPrice + requiredOffset, tickSize: tickSize);
    }
    return snapToTick(math.max(tickSize, entryPrice - requiredOffset), tickSize: tickSize);
  }

  /// Calculates lot-aligned TP1 partial exit quantity (always leaves at least 1 lot runner).
  static int computePartialExitQty({
    required int remainingQty,
    required int lotSize,
    required double exitPct,
  }) {
    if (lotSize <= 0 || remainingQty < lotSize * 2 || exitPct <= 0) return 0;
    final totalLots = remainingQty ~/ lotSize;
    final rawExitLots = (totalLots * (exitPct.clamp(10.0, 90.0) / 100.0)).round();
    final exitLots = rawExitLots.clamp(1, totalLots - 1);
    return exitLots * lotSize;
  }

  /// Pure Trailing SL & BE Lock calculator (supports BOTH 90% floating-profit lock and legacy step pts).
  static double computeTrailedStopLoss({
    required String side,
    required double entryPrice,
    required double currentSl,
    required double bestLtp,
    required double trailingStepPts,
    required bool breakEvenEnabled,
    double profitLockPct = 0.0, // Set 90.0 for 90% lock (10% breathing space)
    double beTriggerPts = defaultBeTriggerPts,
    double? trailActivationPrice,
    int quantity = 75,
    String exchangeSegment = 'NFO',
    double tickSize = 0.05,
  }) {
    // 1. Percentage-based Profit Lock mode (90% lock / 10% breathing space + Charges+₹2 BE Lock)
    if (profitLockPct > 0) {
      final lockFrac = (profitLockPct / 100.0).clamp(0.50, 0.98).toDouble();
      final beLockPrice = computeChargesAwareBreakEvenPrice(
        side: side,
        entryPrice: entryPrice,
        quantity: quantity,
        exchangeSegment: exchangeSegment,
        tickSize: tickSize,
      );
      if (side == 'BUY') {
        double nextSl = currentSl;
        final gain = bestLtp - entryPrice;
        final beAct = entryPrice + math.max(0.0, beTriggerPts);
        final trailAct = (trailActivationPrice != null && trailActivationPrice > 0)
            ? trailActivationPrice
            : (entryPrice + defaultTrailTriggerPts);
        if (breakEvenEnabled && bestLtp >= beAct) {
          nextSl = math.max(nextSl, beLockPrice);
        }
        if (bestLtp >= trailAct && gain > 0) {
          final pctLockSl = entryPrice + (gain * lockFrac);
          nextSl = math.max(nextSl, math.max(beLockPrice, pctLockSl));
        }
        return snapToTick(nextSl, tickSize: tickSize);
      } else {
        double nextSl = currentSl;
        final gain = entryPrice - bestLtp;
        final beAct = math.max(tickSize, entryPrice - math.max(0.0, beTriggerPts));
        final trailAct = (trailActivationPrice != null && trailActivationPrice > 0)
            ? trailActivationPrice
            : math.max(tickSize, entryPrice - defaultTrailTriggerPts);
        if (breakEvenEnabled && bestLtp <= beAct) {
          nextSl = nextSl > 0 ? math.min(nextSl, beLockPrice) : beLockPrice;
        }
        if (bestLtp <= trailAct && gain > 0) {
          final pctLockSl = math.max(tickSize, entryPrice - (gain * lockFrac));
          final targetLock = math.min(beLockPrice, pctLockSl);
          nextSl = nextSl > 0 ? math.min(nextSl, targetLock) : targetLock;
        }
        return snapToTick(nextSl, tickSize: tickSize);
      }
    }

    // 2. Legacy fixed-step trailing mode (backward-compatible for unit tests)
    if (side == 'BUY') {
      double nextSl = currentSl;
      if (breakEvenEnabled &&
          trailingStepPts > 0 &&
          bestLtp >= entryPrice + trailingStepPts) {
        nextSl = math.max(nextSl, entryPrice + tickSize);
      }
      if (trailingStepPts > 0 && bestLtp > entryPrice) {
        final candidate = bestLtp - trailingStepPts;
        if (candidate > nextSl) nextSl = candidate;
      }
      return snapToTick(nextSl, tickSize: tickSize);
    } else {
      double nextSl = currentSl;
      if (breakEvenEnabled &&
          trailingStepPts > 0 &&
          bestLtp <= entryPrice - trailingStepPts) {
        nextSl = nextSl > 0
            ? math.min(nextSl, entryPrice - tickSize)
            : (entryPrice - tickSize);
      }
      if (trailingStepPts > 0 && bestLtp < entryPrice) {
        final candidate = bestLtp + trailingStepPts;
        if (nextSl <= 0 || candidate < nextSl) nextSl = candidate;
      }
      return snapToTick(nextSl, tickSize: tickSize);
    }
  }

  /// Arms or updates custom BE Lock, 90% Trailing Lock & Partial TP1 on an already-running position!
  Future<String> armCustomTrailAndBeLock({
    required String bracketId,
    required bool breakEvenEnabled,
    required double beTriggerPts,
    required bool trailingLockArmed,
    required double trailActivationPrice,
    double profitLockPct = defaultProfitLockPct,
    double? tp1Price,
    double? tp1ExitPct,
  }) async {
    ManagedBracketTrade? b;
    for (final item in _brackets) {
      if (item.id == bracketId && !item.isClosed) {
        b = item;
        break;
      }
    }
    if (b == null) return 'Active position not found.';

    b.breakEvenEnabled = breakEvenEnabled;
    b.beTriggerPts = math.max(0.0, beTriggerPts);
    b.trailingLockArmed = trailingLockArmed;
    b.trailActivationPrice = snapToTick(trailActivationPrice);
    b.profitLockPct = profitLockPct.clamp(50.0, 98.0).toDouble();
    if (tp1Price != null) b.tp1Price = tp1Price > 0 ? snapToTick(tp1Price) : 0.0;
    if (tp1ExitPct != null) b.tp1ExitPct = tp1ExitPct.clamp(10.0, 90.0).toDouble();

    // Immediately evaluate against current best LTP so if already in profit, SL locks right away!
    final best = b.side == 'BUY'
        ? math.max(b.highestLtp, b.lastLtp)
        : math.min(b.lowestLtp, b.lastLtp);
    final nextSl = computeTrailedStopLoss(
      side: b.side,
      entryPrice: b.entryPrice,
      currentSl: b.currentSl,
      bestLtp: best,
      trailingStepPts: b.trailingStepPts,
      breakEvenEnabled: b.breakEvenEnabled,
      profitLockPct: b.trailingLockArmed ? b.profitLockPct : 0.0,
      beTriggerPts: b.beTriggerPts,
      trailActivationPrice: b.trailActivationPrice,
      quantity: b.remainingQuantity,
      exchangeSegment: b.exchange,
    );

    final improved = b.side == 'BUY'
        ? (nextSl >= b.currentSl + 0.05)
        : (b.currentSl <= 0 || nextSl <= b.currentSl - 0.05);

    if (improved) {
      b.currentSl = nextSl;
      b.lastSlModifyMs = DateTime.now().millisecondsSinceEpoch;
      final bePx = b.computedBeLockPrice;
      if ((b.side == 'BUY' && nextSl >= bePx) || (b.side == 'SELL' && nextSl <= bePx)) {
        b.beLocked = true;
      }
      b.statusNote =
          '${b.profitLockPct.toStringAsFixed(0)}% LOCK ACTIVE → SL ₹${nextSl.toStringAsFixed(2)}';
      if (b.mode == 'LIVE' && b.slOrderIds.isNotEmpty) {
        await _modifyBrokerSlSlices(b, nextSl);
      }
    } else {
      b.statusNote =
          'ARMED: BE @ +${b.beTriggerPts.toStringAsFixed(1)} • ${b.profitLockPct.toStringAsFixed(0)}% Trail @ ₹${b.trailActivationPrice.toStringAsFixed(2)}';
    }
    versionNotifier.value++;
    return b.statusNote;
  }

  Future<void> _modifyBrokerSlSlices(ManagedBracketTrade b, double nextSl) async {
    final recentRange = (b.highestLtp - b.lowestLtp) * 0.25;
    final slLimit = BrokerExecutionSafety.computeDynamicSlLimitPrice(
      side: b.side,
      triggerPrice: nextSl,
      liveSpreadPts: b.lastSpreadPts,
      recentRangePts: recentRange,
    );
    for (final sid in b.slOrderIds) {
      final sQty = b.slOrderQtyById[sid] ?? b.remainingQuantity;
      if (sQty <= 0) continue;
      await AngelSmartApiEngine.instance.modifyBrokerOrder(
        orderId: sid,
        tradingSymbol: b.tradingSymbol,
        symbolToken: b.symbolToken,
        exchange: b.exchange,
        quantity: sQty,
        price: slLimit,
        triggerPrice: nextSl,
      
          authorizedBracketId: b.id,
        );
    }
  }

  /// Replaces/reduces Angel One open SL order(s) strictly to [newQty] after TP1 partial scale-out.
  Future<void> _syncBrokerSlQtyAfterPartial(
    ManagedBracketTrade b,
    int newQty,
    double nextSl,
  ) async {
    if (b.mode != 'LIVE' || newQty <= 0 || nextSl <= 0) return;
    final slLimit = BrokerExecutionSafety.computeDynamicSlLimitPrice(
      side: b.side,
      triggerPrice: nextSl,
      liveSpreadPts: b.lastSpreadPts,
    );
    final newSlices = BrokerExecutionSafety.sliceQuantityByFreezeLimit(
      totalQty: newQty,
      lotSize: b.lotSize,
      indexName: b.indexName,
    );
    if (b.slOrderIds.length == 1 && newSlices.length == 1) {
      final sid = b.slOrderIds.first;
      final res = await AngelSmartApiEngine.instance.modifyBrokerOrder(
        orderId: sid,
        tradingSymbol: b.tradingSymbol,
        symbolToken: b.symbolToken,
        exchange: b.exchange,
        quantity: newSlices.first,
        price: slLimit,
        triggerPrice: nextSl,
      
          authorizedBracketId: b.id,
        );
      if (res['ok'] == true) {
        b.slOrderQtyById[sid] = newSlices.first;
        return;
      }
    }
    // Multi-slice or modify failed: cancel old SL orders & re-place exact remaining qty slices
    for (final sid in b.slOrderIds.toList()) {
      await AngelSmartApiEngine.instance
          .cancelBrokerOrder(orderId: sid, variety: 'STOPLOSS', authorizedBracketId: b.id);
    }
    b.slOrderIds.clear();
    b.slOrderQtyById.clear();
    final exitSide = b.side == 'BUY' ? 'SELL' : 'BUY';
    for (final sq in newSlices) {
      final slResp = await AngelSmartApiEngine.instance.placeBrokerOrder(
        tradingSymbol: b.tradingSymbol,
        symbolToken: b.symbolToken,
        exchange: b.exchange,
        transactionType: exitSide,
        quantity: sq,
        orderType: 'STOPLOSS_LIMIT',
        variety: 'STOPLOSS',
        productType: 'INTRADAY',
        price: slLimit,
        triggerPrice: nextSl,
      
          purpose: BrokerOrderPurpose.protectiveSl,
          authorizedBracketId: b.id,
        );
      if (slResp['ok'] == true) {
        final sid = (slResp['orderId'] ?? '').toString();
        if (sid.isNotEmpty) {
          b.slOrderIds.add(sid);
          b.slOrderQtyById[sid] = sq;
        }
      }
    }
    b.slOrderId = b.slOrderIds.isNotEmpty ? b.slOrderIds.first : '';
  }

  /// Executes Partial Profit Booking (TP1 Scale-Out), moves SL to Charges+₹2 BE, and reduces broker SL qty.
  Future<bool> executePartialTp1(
    ManagedBracketTrade b,
    double exitPrice, {
    bool persistToDb = true,
  }) async {
    if (b.isClosed || b.tp1Booked || _scalingIds.contains(b.id)) return false;
    final exitQty = computePartialExitQty(
      remainingQty: b.remainingQuantity,
      lotSize: b.lotSize,
      exitPct: b.tp1ExitPct,
    );
    if (exitQty <= 0) {
      b.tp1Booked = true;
      return false;
    }

    _scalingIds.add(b.id);
    try {
      final exitSide = b.side == 'BUY' ? 'SELL' : 'BUY';
      final runnerQty = b.remainingQuantity - exitQty;

      // 1. Place partial profit exit slice(s) on LIVE broker
      if (b.mode == 'LIVE') {
        final exitSlices = BrokerExecutionSafety.sliceQuantityByFreezeLimit(
          totalQty: exitQty,
          lotSize: b.lotSize,
          indexName: b.indexName,
        );
        for (final eq in exitSlices) {
          await AngelSmartApiEngine.instance.placeBrokerOrder(
            tradingSymbol: b.tradingSymbol,
            symbolToken: b.symbolToken,
            exchange: b.exchange,
            transactionType: exitSide,
            quantity: eq,
            orderType: 'MARKET',
            variety: 'NORMAL',
            productType: 'INTRADAY',
          
          purpose: BrokerOrderPurpose.partialTpExit,
          authorizedBracketId: b.id,
        );
        }
      }

      // 2. Update remaining qty & lock Charges+₹2 Breakeven SL for the runner
      b.tp1Booked = true;
      b.remainingQuantity = runnerQty;
      final partialPnl = (b.side == 'BUY'
              ? (exitPrice - b.entryPrice)
              : (b.entryPrice - exitPrice)) *
          exitQty;
      b.realizedPartialPnlInr += partialPnl;

      final bePx = computeChargesAwareBreakEvenPrice(
        side: b.side,
        entryPrice: b.entryPrice,
        quantity: runnerQty,
        exchangeSegment: b.exchange,
      );
      if (b.side == 'BUY') {
        b.currentSl = math.max(b.currentSl, bePx);
      } else {
        b.currentSl = b.currentSl > 0 ? math.min(b.currentSl, bePx) : bePx;
      }
      b.beLocked = true;
      b.lastSlModifyMs = DateTime.now().millisecondsSinceEpoch;
      b.statusNote =
          'TP1 BOOKED ($exitQty qty @ ₹${exitPrice.toStringAsFixed(2)}) • Runner $runnerQty SL→BE ₹${b.currentSl.toStringAsFixed(2)}';

      // 3. Reduce broker SL order qty to runnerQty so extra sell order never creates naked short
      if (b.mode == 'LIVE') {
        await _syncBrokerSlQtyAfterPartial(b, runnerQty, b.currentSl);
      }

      versionNotifier.value++;

      if (persistToDb) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        await ForeverDatabase.instance.saveOrder(TradeOrder(
          orderId: 'TP1_${b.id}_$nowMs',
          clientCorrelationId: 'TP1_${b.id}',
          timestampMs: nowMs,
          securityId: b.symbolToken,
          tradingSymbol: b.tradingSymbol,
          indexName: b.indexName,
          expiry: b.expiry,
          strike: b.strike,
          optionType: b.optionType,
          side: exitSide,
          quantity: exitQty,
          filledQty: exitQty,
          price: exitPrice,
          limitPrice: exitPrice,
          status: 'FILLED',
          mode: b.mode,
          reason: b.statusNote,
          legacyUnverified: false,
        ));
      }
      return true;
    } catch (_err, _st) {
      AppErrorLogger.record('live_trade_bracket_manager', _err, _st);
      return false;
    } finally {
      _scalingIds.remove(b.id);
    }
  }

  void _ensureBrokerSyncTimer() {
    final hasLive = _brackets.any((b) => !b.isClosed && b.mode == 'LIVE');
    if (!hasLive) {
      _brokerSyncTimer?.cancel();
      _brokerSyncTimer = null;
      return;
    }
    _brokerSyncTimer ??= Timer.periodic(
      const Duration(seconds: 10),
      (_) => unawaited(syncWithBrokerNow()),
    );
  }

  /// Syncs active LIVE brackets against real Angel One OrderBook & Net Positions.
  Future<int> syncWithBrokerNow() async {
    if (_syncInFlight) return 0;
    final hasLive = _brackets.any((b) => !b.isClosed && b.mode == 'LIVE');
    if (!hasLive) {
      _ensureBrokerSyncTimer();
      return 0;
    }
    _syncInFlight = true;
    try {
      final positions = await AngelSmartApiEngine.instance.fetchBrokerPositions();
      final orders = await AngelSmartApiEngine.instance.fetchBrokerOrderBook();
      if (positions == null || orders == null) return 0;
      return await reconcileWithBrokerSnapshot(
        positions: positions,
        orders: orders,
        cancelOrphanSlOnBroker: true,
        persistToDb: true,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('live_trade_bracket_manager', _err, _st);
      return 0;
    } finally {
      _syncInFlight = false;
      _ensureBrokerSyncTimer();
    }
  }

  /// Pure/testable broker reconciliation: prevents duplicate exits & syncs external SL edits/fills.
  Future<int> reconcileWithBrokerSnapshot({
    required List<Map<String, dynamic>> positions,
    required List<Map<String, dynamic>> orders,
    bool cancelOrphanSlOnBroker = true,
    bool persistToDb = true,
  }) async {
    int actions = 0;
    for (final b in _brackets.toList()) {
      if (b.isClosed || b.mode != 'LIVE' || _exitingIds.contains(b.id)) continue;

      bool entryStillPending = false;
      for (final eid in b.entryOrderIds) {
        final eo = BrokerExecutionSafety.findOrderById(orders, eid);
        final st = (eo?['status'] ?? eo?['orderstatus'] ?? '').toString().toLowerCase();
        if (st.contains('open') || st.contains('pending')) {
          entryStillPending = true;
          break;
        }
      }
      if (entryStillPending) continue;

      double slFillPrice = 0.0;
      bool slFilled = false;
      for (final sid in b.slOrderIds) {
        final so = BrokerExecutionSafety.findOrderById(orders, sid);
        if (so == null) continue;
        final st = (so['status'] ?? so['orderstatus'] ?? '').toString().toLowerCase();
        if (st == 'complete' || st == 'filled') {
          slFilled = true;
          slFillPrice =
              double.tryParse((so['averageprice'] ?? so['price'] ?? '0').toString()) ?? 0.0;
          break;
        }
      }
      if (slFilled) {
        final px = slFillPrice > 0 ? slFillPrice : (b.currentSl > 0 ? b.currentSl : b.lastLtp);
        await _closeBracket(
          b,
          px,
          'BROKER SL FILLED @ ₹${px.toStringAsFixed(2)}',
          outcomeStatus: 'SL_HIT',
          skipBrokerExitOrder: true,
          cancelRemainingSl: cancelOrphanSlOnBroker,
          persistToDb: persistToDb,
        );
        actions++;
        continue;
      }

      final netQty = BrokerExecutionSafety.extractBrokerNetQty(positions, b.symbolToken);
      final expectedSign = b.side == 'BUY' ? 1 : -1;
      final alignedQty = netQty * expectedSign;
      if (alignedQty <= 0) {
        await _closeBracket(
          b,
          b.lastLtp > 0 ? b.lastLtp : b.entryPrice,
          'EXTERNAL BROKER EXIT SYNCED',
          outcomeStatus: 'EXTERNAL_EXIT',
          skipBrokerExitOrder: true,
          cancelRemainingSl: cancelOrphanSlOnBroker,
          persistToDb: persistToDb,
        );
        actions++;
        continue;
      }

      for (final sid in b.slOrderIds) {
        final so = BrokerExecutionSafety.findOrderById(orders, sid);
        if (so == null) continue;
        final st = (so['status'] ?? so['orderstatus'] ?? '').toString().toLowerCase();
        if (st.contains('trigger') || st.contains('open')) {
          final trig = double.tryParse((so['triggerprice'] ?? '0').toString()) ?? 0.0;
          if (trig > 0 && (trig - b.currentSl).abs() >= 0.05) {
            b.currentSl = snapToTick(trig);
            b.statusNote = 'SL SYNCED FROM BROKER ₹${b.currentSl.toStringAsFixed(2)}';
            actions++;
          }
        }
      }

      if (alignedQty < b.remainingQuantity) {
        b.remainingQuantity = alignedQty;
        b.statusNote = 'QTY SYNCED: $alignedQty (EXTERNAL PARTIAL)';
        if (cancelOrphanSlOnBroker && b.currentSl > 0) {
          unawaited(_syncBrokerSlQtyAfterPartial(b, alignedQty, b.currentSl));
        }
        actions++;
      }
    }
    if (actions > 0) versionNotifier.value++;
    return actions;
  }

  Future<QuickPunchResult> punchTrade({
    required UnderlyingIndex index,
    required String expiry,
    required int strike,
    required bool isCall,
    required String side, // 'BUY' | 'SELL'
    required String mode, // 'LIVE' | 'PAPER'
    required String symbolToken,
    required String tradingSymbol,
    required int lots,
    required int lotSize,
    required String orderType, // 'MARKET' | 'LIMIT'
    required double ltp,
    required double limitPrice,
    required double stopLossPrice,
    required double targetPrice,
    required double trailingStepPts,
    required bool breakEvenEnabled,
    double beTriggerPts = defaultBeTriggerPts,
    double? trailActivationPrice,
    double profitLockPct = defaultProfitLockPct,
    bool trailingLockArmed = true,
    double tp1Price = 0.0,
    double tp1ExitPct = 50.0,
    double? deltaAtEntry,
    double liveSpreadPts = 0.0,
    bool bypassGuardrails = false,
      String? manualConfirmationToken,
  }) async {
    if (symbolToken.isEmpty || lots <= 0 || lotSize <= 0 || ltp <= 0) {
      return const QuickPunchResult(
        success: false,
        message: 'Invalid contract, quantity, or live quote.',
      );
    }

    if (!bypassGuardrails) {
      final guard = BehavioralGuardrailsEngine.instance.evaluateEntryGate(
        symbolToken: symbolToken,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        isFreshBreakout: true,
        spotMomentumAbsPct: 0.10,
        applyLunchFilter: false,
      );
      if (!guard.allowed) {
        return QuickPunchResult(
          success: false,
          message: guard.blockedReason,
        );
      }
    }

    final qty = lots * lotSize;
    final optType = isCall ? 'CE' : 'PE';
    final exchange = index == UnderlyingIndex.sensex ? 'BFO' : 'NFO';
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final sym = tradingSymbol.isNotEmpty
        ? tradingSymbol
        : '${index.dhanSymbol}$strike$optType';
    final execPrice = orderType == 'LIMIT' && limitPrice > 0
        ? snapToTick(limitPrice)
        : snapToTick(ltp);
    final slSnapped = stopLossPrice > 0 ? snapToTick(stopLossPrice) : 0.0;
    final tpSnapped = targetPrice > 0 ? snapToTick(targetPrice) : 0.0;
    final tp1Snapped = tp1Price > 0 ? snapToTick(tp1Price) : 0.0;
    final resolvedTrailAct = (trailActivationPrice != null && trailActivationPrice > 0)
        ? snapToTick(trailActivationPrice)
        : (side == 'BUY'
            ? snapToTick(execPrice + defaultTrailTriggerPts)
            : snapToTick(math.max(0.05, execPrice - defaultTrailTriggerPts)));

    String entryOrderId = 'PAPER_$nowMs';
    final entryOrderIds = <String>[];
    String slOrderId = '';
    final slOrderIds = <String>[];
    final slOrderQtyById = <String, int>{};
    int executedQty = qty;
    String statusNote = mode == 'LIVE' ? 'LIVE ACTIVE' : 'PAPER ACTIVE';

    final String _liveAuthBracketId = 'BRK_${nowMs}_$symbolToken';
    if (mode == 'LIVE') {
      final _preCheck = ManualLiveExecutionGuard.instance.peekEntryToken(
        manualTokenId: manualConfirmationToken,
        symbolToken: symbolToken,
        side: side,
        totalQuantity: qty,
      );
      if (!_preCheck.allowed) {
        return QuickPunchResult(
          success: false,
          message: _preCheck.reason,
        );
      }
      final entrySlices = BrokerExecutionSafety.sliceQuantityByFreezeLimit(
        totalQty: qty,
        lotSize: lotSize,
        indexName: index.label,
      );
      int filledTotal = 0;
      String? rejectMsg;
      for (final sliceQty in entrySlices) {
        final entryResp = await AngelSmartApiEngine.instance.placeBrokerOrder(
          tradingSymbol: sym,
          symbolToken: symbolToken,
          exchange: exchange,
          transactionType: side,
          quantity: sliceQty,
          orderType: orderType,
          variety: 'NORMAL',
          productType: 'INTRADAY',
          price: orderType == 'LIMIT' ? execPrice : 0.0,
        
          purpose: BrokerOrderPurpose.newEntry,
          manualConfirmationToken: manualConfirmationToken,
        );
        if (entryResp['ok'] != true) {
          rejectMsg = (entryResp['message'] ?? 'Angel order rejected').toString();
          break;
        }
        final oid =
            (entryResp['orderId'] ?? 'ANGEL_${nowMs}_${entryOrderIds.length}').toString();
        entryOrderIds.add(oid);
        filledTotal += sliceQty;
      }
      if (filledTotal <= 0) {
        return QuickPunchResult(
          success: false,
          message: rejectMsg ?? 'Angel order rejected',
        );
      }
      executedQty = filledTotal;
      entryOrderId = entryOrderIds.first;
      ManualLiveExecutionGuard.instance.registerAuthorizedLiveBracket(
        bracketId: _liveAuthBracketId,
        symbolToken: symbolToken,
        maxQty: executedQty,
      );
      ManualLiveExecutionGuard.instance.recordManualOrderOutcome(
        isLive: true,
        success: true,
        symbol: sym,
        side: side,
        quantity: executedQty,
        price: execPrice,
        orderId: entryOrderId,
        note: 'Manual live entry filled (Bracket $_liveAuthBracketId)',
      );

      if (slSnapped > 0) {
        final exitSide = side == 'BUY' ? 'SELL' : 'BUY';
        final slLimit = BrokerExecutionSafety.computeDynamicSlLimitPrice(
          side: side,
          triggerPrice: slSnapped,
          liveSpreadPts: liveSpreadPts,
        );
        final slSlices = BrokerExecutionSafety.sliceQuantityByFreezeLimit(
          totalQty: executedQty,
          lotSize: lotSize,
          indexName: index.label,
        );
        for (final slQty in slSlices) {
          final slResp = await AngelSmartApiEngine.instance.placeBrokerOrder(
            tradingSymbol: sym,
            symbolToken: symbolToken,
            exchange: exchange,
            transactionType: exitSide,
            quantity: slQty,
            orderType: 'STOPLOSS_LIMIT',
            variety: 'STOPLOSS',
            productType: 'INTRADAY',
            price: slLimit,
            triggerPrice: slSnapped,
          
          purpose: BrokerOrderPurpose.protectiveSl,
          authorizedBracketId: _liveAuthBracketId,
        );
          if (slResp['ok'] == true) {
            final sid = (slResp['orderId'] ?? '').toString();
            if (sid.isNotEmpty) {
              slOrderIds.add(sid);
              slOrderQtyById[sid] = slQty;
            }
          }
        }
        if (slOrderIds.isNotEmpty) {
          slOrderId = slOrderIds.first;
          final sliceTag = slOrderIds.length > 1 ? ' (${slOrderIds.length} slices)' : '';
          statusNote = 'LIVE + SERVER SL #$slOrderId$sliceTag';
        } else {
          statusNote = 'LIVE (SL placement warning)';
        }
      }
      if (rejectMsg != null) {
        statusNote = '$statusNote • Partial Slice ($executedQty/$qty)';
      }
    }

    final bracket = ManagedBracketTrade(
      id: _liveAuthBracketId,
      mode: mode,
      indexName: index.label,
      expiry: expiry,
      strike: strike,
      optionType: optType,
      side: side,
      exchange: exchange,
      symbolToken: symbolToken,
      tradingSymbol: sym,
      quantity: executedQty,
      remainingQuantity: executedQty,
      lotSize: lotSize,
      entryPrice: execPrice,
      currentSl: slSnapped,
      targetPrice: tpSnapped,
      trailingStepPts: trailingStepPts,
      breakEvenEnabled: breakEvenEnabled,
      beTriggerPts: beTriggerPts,
      trailActivationPrice: resolvedTrailAct,
      profitLockPct: profitLockPct,
      trailingLockArmed: trailingLockArmed,
      tp1Price: tp1Snapped,
      tp1ExitPct: tp1ExitPct,
      entryOrderId: entryOrderId,
      entryOrderIds: entryOrderIds.isEmpty ? [entryOrderId] : entryOrderIds,
      slOrderId: slOrderId,
      slOrderIds: slOrderIds,
      slOrderQtyById: slOrderQtyById,
      lastLtp: ltp,
      lastSpreadPts: liveSpreadPts,
      statusNote: statusNote,
    );

    _brackets.insert(0, bracket);
    BehavioralGuardrailsEngine.instance.recordTradeOpened(nowMs: nowMs);
    versionNotifier.value++;
    _ensureBrokerSyncTimer();

    try {
      await ForeverDatabase.instance.saveOrder(TradeOrder(
        orderId: entryOrderId,
        clientCorrelationId: bracket.id,
        timestampMs: nowMs,
        securityId: symbolToken,
        tradingSymbol: sym,
        indexName: index.label,
        expiry: expiry,
        strike: strike,
        optionType: optType,
        side: side,
        quantity: executedQty,
        filledQty: executedQty,
        price: execPrice,
        limitPrice: execPrice,
        status: 'FILLED',
        mode: mode,
        reason:
            'QuickPunch $mode | BE:+${beTriggerPts.toStringAsFixed(0)} Trail@${resolvedTrailAct.toStringAsFixed(1)} (${profitLockPct.toStringAsFixed(0)}% Lock)',
        legacyUnverified: false,
      ));

      final vwapSnap = OptionVwapEmaEngine.instance
          .evaluate(symbolToken, ltp: execPrice, nowMs: nowMs);
      final kronos = KronosMiniEngine.instance.latestFor(index);
      await MlCalibrationStore.instance.recordEvaluationEntry(
        evalId: bracket.id,
        timestampMs: nowMs,
        indexName: index.label,
        expiry: expiry,
        strike: strike,
        optionType: optType,
        symbolToken: symbolToken,
        mode: mode,
        side: side,
        quantity: executedQty,
        entryPrice: execPrice,
        vwapAtEntry: vwapSnap.hasData ? vwapSnap.sessionVwap : null,
        ema6AtEntry: vwapSnap.hasData ? vwapSnap.ema6 : null,
        ema9AtEntry: vwapSnap.hasData ? vwapSnap.ema9 : null,
        deltaAtEntry: deltaAtEntry,
        kronosBias: kronos?.bias.label,
        kronosConfidence: kronos?.confidencePct,
        slPrice: slSnapped > 0 ? slSnapped : null,
        tpPrice: tpSnapped > 0 ? tpSnapped : null,
        trailingStep: profitLockPct,
        notes: statusNote,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('live_trade_bracket_manager', _err, _st);
    }

    return QuickPunchResult(
      success: true,
      message: mode == 'LIVE'
          ? 'LIVE Punched (#$entryOrderId) • BE @ +${beTriggerPts.toStringAsFixed(0)} • ${profitLockPct.toStringAsFixed(0)}% Trail @ ₹${resolvedTrailAct.toStringAsFixed(1)}'
          : 'PAPER Filled @ ₹${execPrice.toStringAsFixed(2)} • BE(+${beTriggerPts.toStringAsFixed(0)}) & ${profitLockPct.toStringAsFixed(0)}% Trail Armed',
      bracket: bracket,
    );
  }

  /// Called on every live WS tick: Spread-Spike Guard, TP1 Partial Scale-Out, Final TP, SL & 90% Trail Lock.
  void onLiveTick(LiveWsTick tick) {
    if (_brackets.isEmpty || tick.ltp <= 0) return;
    final nowMs = tick.receivedAtMs;
    bool changed = false;

    final spread = BrokerExecutionSafety.evaluateSpreadSpike(
      bestBid: tick.bestBid,
      bestAsk: tick.bestAsk,
      ltp: tick.ltp,
    );

    for (final b in _brackets) {
      if (b.isClosed || b.symbolToken != tick.token) continue;
      b.lastLtp = tick.ltp;
      if (tick.ltp > b.highestLtp) b.highestLtp = tick.ltp;
      if (tick.ltp < b.lowestLtp) b.lowestLtp = tick.ltp;
      if (spread.spreadPts > 0) {
        b.lastSpreadPts = spread.spreadPts;
        b.lastSpreadPct = spread.spreadPct;
        b.spreadAlertActive = spread.isWarning || spread.isCritical;
        if (spread.isCritical && !b.statusNote.contains('SPREAD')) {
          b.statusNote = '[${spread.label}] ${b.statusNote}';
        }
      }
      changed = true;

      // 1. Partial Profit Booking (TP1 Scale-Out) if multi-lot & armed
      if (b.tp1Price > 0 && !b.tp1Booked && b.remainingQuantity >= b.lotSize * 2) {
        final tp1Hit = b.side == 'BUY'
            ? tick.ltp >= b.tp1Price
            : tick.ltp <= b.tp1Price;
        if (tp1Hit) {
          unawaited(executePartialTp1(b, tick.ltp));
        }
      }

      // 2. Final Target Profit (TP) Check
      final tpHit = b.targetPrice > 0 &&
          (b.side == 'BUY'
              ? tick.ltp >= b.targetPrice
              : tick.ltp <= b.targetPrice);
      if (tpHit) {
        unawaited(_closeBracket(
          b,
          tick.ltp,
          'TARGET HIT @ ₹${tick.ltp.toStringAsFixed(2)}',
          outcomeStatus: 'TP_HIT',
        ));
        continue;
      }

      // 3. Stop-Loss Check (for PAPER mode or LIVE without broker SL ID)
      final slHit = b.currentSl > 0 &&
          (b.side == 'BUY'
              ? tick.ltp <= b.currentSl
              : tick.ltp >= b.currentSl);
      if (slHit) {
        if (b.mode == 'PAPER' || b.slOrderIds.isEmpty) {
          unawaited(_closeBracket(
            b,
            tick.ltp,
            'SL HIT @ ₹${tick.ltp.toStringAsFixed(2)}',
            outcomeStatus: 'SL_HIT',
          ));
          continue;
        }
      }

      // 4. Charges+₹2 BE Lock & 90% Floating-Profit Trailing Lock (10% breathing space)
      if ((b.breakEvenEnabled || b.trailingLockArmed) &&
          (nowMs - b.lastSlModifyMs) >= 1200) {
        final best = b.side == 'BUY' ? b.highestLtp : b.lowestLtp;
        final nextSl = computeTrailedStopLoss(
          side: b.side,
          entryPrice: b.entryPrice,
          currentSl: b.currentSl,
          bestLtp: best,
          trailingStepPts: b.trailingStepPts,
          breakEvenEnabled: b.breakEvenEnabled,
          profitLockPct: b.trailingLockArmed ? b.profitLockPct : 0.0,
          beTriggerPts: b.beTriggerPts,
          trailActivationPrice: b.trailActivationPrice,
          quantity: b.remainingQuantity,
          exchangeSegment: b.exchange,
        );
        final improved = b.side == 'BUY'
            ? (nextSl >= b.currentSl + 0.25)
            : (b.currentSl <= 0 || nextSl <= b.currentSl - 0.25);
        if (improved) {
          b.currentSl = nextSl;
          b.lastSlModifyMs = nowMs;
          final bePx = b.computedBeLockPrice;
          final isTrailingNow = b.trailingLockArmed &&
              (b.side == 'BUY'
                  ? best >= b.trailActivationPrice
                  : best <= b.trailActivationPrice);
          if ((b.side == 'BUY' && nextSl >= bePx) || (b.side == 'SELL' && nextSl <= bePx)) {
            b.beLocked = true;
          }
          b.statusNote = isTrailingNow
              ? '${b.profitLockPct.toStringAsFixed(0)}% TRAIL LOCK → SL ₹${nextSl.toStringAsFixed(2)}'
              : 'BE LOCK (+₹2+Chg) → SL ₹${nextSl.toStringAsFixed(2)}';
          if (b.mode == 'LIVE' && b.slOrderIds.isNotEmpty) {
            unawaited(_modifyBrokerSlSlices(b, nextSl));
          }
        }
      }
    }

    if (changed) versionNotifier.value++;
  }

  Future<void> closeBracketManually(String bracketId) async {
    for (final b in _brackets) {
      if (b.id == bracketId && !b.isClosed) {
        await _closeBracket(b, b.lastLtp, 'MANUAL EXIT',
            outcomeStatus: 'MANUAL_EXIT');
        break;
      }
    }
  }

  Future<void> _closeBracket(
    ManagedBracketTrade b,
    double exitPrice,
    String reason, {
    String outcomeStatus = 'MANUAL_EXIT',
    bool skipBrokerExitOrder = false,
    bool cancelRemainingSl = true,
    bool persistToDb = true,
  }) async {
    if (b.isClosed || _exitingIds.contains(b.id)) return;
    _exitingIds.add(b.id);
    try {
      final exitSide = b.side == 'BUY' ? 'SELL' : 'BUY';
      if (b.mode == 'LIVE') {
        if (cancelRemainingSl) {
          for (final sid in b.slOrderIds) {
            if (sid.isEmpty) continue;
            await AngelSmartApiEngine.instance
                .cancelBrokerOrder(orderId: sid, variety: 'STOPLOSS', authorizedBracketId: b.id);
          }
        }
        if (!skipBrokerExitOrder && b.remainingQuantity > 0) {
          final exitSlices = BrokerExecutionSafety.sliceQuantityByFreezeLimit(
            totalQty: b.remainingQuantity,
            lotSize: b.lotSize,
            indexName: b.indexName,
          );
          for (final exQty in exitSlices) {
            await AngelSmartApiEngine.instance.placeBrokerOrder(
              tradingSymbol: b.tradingSymbol,
              symbolToken: b.symbolToken,
              exchange: b.exchange,
              transactionType: exitSide,
              quantity: exQty,
              orderType: 'MARKET',
              variety: 'NORMAL',
              productType: 'INTRADAY',
            
          purpose: BrokerOrderPurpose.fullBracketExit,
          authorizedBracketId: b.id,
        );
          }
        }
      }
      b.isClosed = true;
    ManualLiveExecutionGuard.instance.revokeAuthorizedLiveBracket(b.id);
      b.statusNote = reason;
      final _closedPnl = ((b.side == 'BUY' ? (exitPrice - b.entryPrice) : (b.entryPrice - exitPrice)) * b.remainingQuantity) + b.realizedPartialPnlInr;
      BehavioralGuardrailsEngine.instance.recordTradeClosed(
        symbolToken: b.symbolToken,
        netPnlInr: _closedPnl,
        outcomeStatus: outcomeStatus,
      );
      versionNotifier.value++;
      _ensureBrokerSyncTimer();

      if (!persistToDb) return;

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final finalLegPnl = (b.side == 'BUY'
              ? (exitPrice - b.entryPrice)
              : (b.entryPrice - exitPrice)) *
          b.remainingQuantity;
      final totalPnl = finalLegPnl + b.realizedPartialPnlInr;

      await ForeverDatabase.instance.saveOrder(TradeOrder(
        orderId: 'EXIT_${b.id}_$nowMs',
        clientCorrelationId: 'EXIT_${b.id}',
        timestampMs: nowMs,
        securityId: b.symbolToken,
        tradingSymbol: b.tradingSymbol,
        indexName: b.indexName,
        expiry: b.expiry,
        strike: b.strike,
        optionType: b.optionType,
        side: exitSide,
        quantity: b.remainingQuantity,
        filledQty: b.remainingQuantity,
        price: exitPrice,
        limitPrice: exitPrice,
        status: 'FILLED',
        mode: b.mode,
        reason: reason,
        legacyUnverified: false,
      ));

      await MlCalibrationStore.instance.recordEvaluationExit(
        evalId: b.id,
        exitPrice: exitPrice,
        pnlInr: double.parse(totalPnl.toStringAsFixed(2)),
        outcomeStatus: outcomeStatus,
        closedAtMs: nowMs,
        notes: reason,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('live_trade_bracket_manager', _err, _st);
    } finally {
      _exitingIds.remove(b.id);
    }
  }
}
