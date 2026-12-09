import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/angel_smartapi_engine.dart';
import '../data/angel_ws_streamer.dart';
import '../data/forever_db.dart';
import 'broker_execution_safety.dart';
import 'kronos_mini_engine.dart';
import 'ml_calibration_store.dart';
import 'option_vwap_ema_engine.dart';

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
  final double targetPrice;
  final double trailingStepPts;
  final bool breakEvenEnabled;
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
    return diff * remainingQuantity;
  }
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
/// - Freeze-quantity auto-slicing for entry, physical SL & exit orders
/// - Dynamic SL trigger-to-limit buffer & live spread-spike guard
/// - Auto 10s Broker OrderBook + Net-Position sync reconciliation
/// - Permanent on-device evaluation_history logging
class LiveTradeBracketManager {
  static final LiveTradeBracketManager instance = LiveTradeBracketManager._();
  LiveTradeBracketManager._();

  final List<ManagedBracketTrade> _brackets = [];
  final Set<String> _exitingIds = {};
  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);
  Timer? _brokerSyncTimer;
  bool _syncInFlight = false;

  List<ManagedBracketTrade> get activeBrackets =>
      List.unmodifiable(_brackets.where((b) => !b.isClosed));

  @visibleForTesting
  void registerBracketForTest(ManagedBracketTrade b) {
    _brackets.insert(0, b);
    versionNotifier.value++;
  }

  @visibleForTesting
  void clearBracketsForTest() {
    _brackets.clear();
    _exitingIds.clear();
    _brokerSyncTimer?.cancel();
    _brokerSyncTimer = null;
    versionNotifier.value++;
  }

  static double snapToTick(double price, {double tickSize = 0.05}) =>
      BrokerExecutionSafety.snapToTick(price, tickSize: tickSize);

  /// Pure Trailing SL calculator (also tested in unit tests).
  static double computeTrailedStopLoss({
    required String side,
    required double entryPrice,
    required double currentSl,
    required double bestLtp,
    required double trailingStepPts,
    required bool breakEvenEnabled,
    double tickSize = 0.05,
  }) {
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

      // 1. Check if any physical SL slice filled on Angel One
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

      // 2. Check actual broker net position for external manual exit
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

      // 3. Sync external manual SL trigger modification on Angel One app/web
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

      // 4. Sync external partial qty reduction so SL never exceeds remaining broker position
      if (alignedQty < b.remainingQuantity) {
        b.remainingQuantity = alignedQty;
        b.statusNote = 'QTY SYNCED: $alignedQty (EXTERNAL PARTIAL)';
        if (cancelOrphanSlOnBroker && b.slOrderIds.length == 1 && b.currentSl > 0) {
          final sid = b.slOrderIds.first;
          b.slOrderQtyById[sid] = alignedQty;
          final slLimit = BrokerExecutionSafety.computeDynamicSlLimitPrice(
            side: b.side,
            triggerPrice: b.currentSl,
            liveSpreadPts: b.lastSpreadPts,
          );
          unawaited(AngelSmartApiEngine.instance.modifyBrokerOrder(
            orderId: sid,
            tradingSymbol: b.tradingSymbol,
            symbolToken: b.symbolToken,
            exchange: b.exchange,
            quantity: alignedQty,
            price: slLimit,
            triggerPrice: b.currentSl,
          ));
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
    double? deltaAtEntry,
    double liveSpreadPts = 0.0,
  }) async {
    if (symbolToken.isEmpty || lots <= 0 || lotSize <= 0 || ltp <= 0) {
      return const QuickPunchResult(
        success: false,
        message: 'Invalid contract, quantity, or live quote.',
      );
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

    String entryOrderId = 'PAPER_$nowMs';
    final entryOrderIds = <String>[];
    String slOrderId = '';
    final slOrderIds = <String>[];
    final slOrderQtyById = <String, int>{};
    int executedQty = qty;
    String statusNote = mode == 'LIVE' ? 'LIVE ACTIVE' : 'PAPER ACTIVE';

    if (mode == 'LIVE') {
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

      // Immediately place physical server-side STOPLOSS_LIMIT slice(s) with dynamic spread-aware buffer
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
      id: 'BRK_$nowMs',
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
            'QuickPunch $mode $orderType | Slices:${bracket.entryOrderIds.length} SL:${slSnapped > 0 ? slSnapped.toStringAsFixed(2) : "OFF"} TP:${tpSnapped > 0 ? tpSnapped.toStringAsFixed(2) : "OFF"}',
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
        trailingStep: trailingStepPts > 0 ? trailingStepPts : null,
        notes: statusNote,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('live_trade_bracket_manager', _err, _st);
    }

    return QuickPunchResult(
      success: true,
      message: mode == 'LIVE'
          ? 'LIVE Punched (#$entryOrderId • ${bracket.entryOrderIds.length} slice)${slOrderId.isNotEmpty ? " • Physical SL #$slOrderId" : ""}'
          : 'PAPER Filled @ ₹${execPrice.toStringAsFixed(2)} (SL/TP/Trail armed)',
      bracket: bracket,
    );
  }

  /// Called on every live WS tick to enforce Spread-Spike Guard, TP & Dynamic Auto Trailing SL.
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

      // 1. Target Profit (TP) Check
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

      // 2. Stop-Loss Check (for PAPER mode or LIVE without broker SL ID)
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

      // 3. Auto Trailing SL (spread-aware dynamic SL limit gap across all SL slices)
      if (b.trailingStepPts > 0 && (nowMs - b.lastSlModifyMs) >= 1500) {
        final best = b.side == 'BUY' ? b.highestLtp : b.lowestLtp;
        final nextSl = computeTrailedStopLoss(
          side: b.side,
          entryPrice: b.entryPrice,
          currentSl: b.currentSl,
          bestLtp: best,
          trailingStepPts: b.trailingStepPts,
          breakEvenEnabled: b.breakEvenEnabled,
        );
        final improved = b.side == 'BUY'
            ? (nextSl >= b.currentSl + 0.50)
            : (b.currentSl <= 0 || nextSl <= b.currentSl - 0.50);
        if (improved) {
          b.currentSl = nextSl;
          b.lastSlModifyMs = nowMs;
          b.statusNote = 'SL TRAILED → ₹${nextSl.toStringAsFixed(2)}';
          if (b.mode == 'LIVE' && b.slOrderIds.isNotEmpty) {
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
              unawaited(AngelSmartApiEngine.instance.modifyBrokerOrder(
                orderId: sid,
                tradingSymbol: b.tradingSymbol,
                symbolToken: b.symbolToken,
                exchange: b.exchange,
                quantity: sQty,
                price: slLimit,
                triggerPrice: nextSl,
              ));
            }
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
                .cancelBrokerOrder(orderId: sid, variety: 'STOPLOSS');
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
            );
          }
        }
      }
      b.isClosed = true;
      b.statusNote = reason;
      versionNotifier.value++;
      _ensureBrokerSyncTimer();

      if (!persistToDb) return;

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final pnl = (b.side == 'BUY'
              ? (exitPrice - b.entryPrice)
              : (b.entryPrice - exitPrice)) *
          b.remainingQuantity;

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
        pnlInr: double.parse(pnl.toStringAsFixed(2)),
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
