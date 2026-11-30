import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/angel_smartapi_engine.dart';
import '../data/angel_ws_streamer.dart';
import '../data/forever_db.dart';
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
  final int lotSize;
  final double entryPrice;
  double currentSl;
  final double targetPrice;
  final double trailingStepPts;
  final bool breakEvenEnabled;
  String entryOrderId;
  String slOrderId;
  double highestLtp;
  double lowestLtp;
  double lastLtp;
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
    required this.lotSize,
    required this.entryPrice,
    required this.currentSl,
    required this.targetPrice,
    required this.trailingStepPts,
    required this.breakEvenEnabled,
    required this.entryOrderId,
    required this.slOrderId,
    required this.lastLtp,
    this.lastSlModifyMs = 0,
    this.isClosed = false,
    this.statusNote = 'ACTIVE',
  })  : highestLtp = lastLtp > 0 ? lastLtp : entryPrice,
        lowestLtp = lastLtp > 0 ? lastLtp : entryPrice;

  double get unrealizedPnlInr {
    final diff = side == 'BUY' ? (lastLtp - entryPrice) : (entryPrice - lastLtp);
    return diff * quantity;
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

/// Manages Quick Trade Popup execution (Angel One LIVE or PAPER) with physical SL, TP, Auto Trailing SL,
/// and permanent on-device evaluation_history logging.
class LiveTradeBracketManager {
  static final LiveTradeBracketManager instance = LiveTradeBracketManager._();
  LiveTradeBracketManager._();

  final List<ManagedBracketTrade> _brackets = [];
  final Set<String> _exitingIds = {};
  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);

  List<ManagedBracketTrade> get activeBrackets =>
      List.unmodifiable(_brackets.where((b) => !b.isClosed));

  static double snapToTick(double price, {double tickSize = 0.05}) {
    if (price <= 0) return tickSize;
    final snapped = (price / tickSize).round() * tickSize;
    return double.parse(math.max(tickSize, snapped).toStringAsFixed(2));
  }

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
    String slOrderId = '';
    String statusNote = mode == 'LIVE' ? 'LIVE ACTIVE' : 'PAPER ACTIVE';

    if (mode == 'LIVE') {
      final entryResp = await AngelSmartApiEngine.instance.placeBrokerOrder(
        tradingSymbol: sym,
        symbolToken: symbolToken,
        exchange: exchange,
        transactionType: side,
        quantity: qty,
        orderType: orderType,
        variety: 'NORMAL',
        productType: 'INTRADAY',
        price: orderType == 'LIMIT' ? execPrice : 0.0,
      );
      if (entryResp['ok'] != true) {
        return QuickPunchResult(
          success: false,
          message: (entryResp['message'] ?? 'Angel order rejected').toString(),
        );
      }
      entryOrderId = (entryResp['orderId'] ?? 'ANGEL_$nowMs').toString();

      // Immediately place physical server-side STOPLOSS_LIMIT order on Angel One
      if (slSnapped > 0) {
        final exitSide = side == 'BUY' ? 'SELL' : 'BUY';
        final slLimit = side == 'BUY'
            ? snapToTick(math.max(0.05, slSnapped - math.max(0.50, slSnapped * 0.01)))
            : snapToTick(slSnapped + math.max(0.50, slSnapped * 0.01));
        final slResp = await AngelSmartApiEngine.instance.placeBrokerOrder(
          tradingSymbol: sym,
          symbolToken: symbolToken,
          exchange: exchange,
          transactionType: exitSide,
          quantity: qty,
          orderType: 'STOPLOSS_LIMIT',
          variety: 'STOPLOSS',
          productType: 'INTRADAY',
          price: slLimit,
          triggerPrice: slSnapped,
        );
        if (slResp['ok'] == true) {
          slOrderId = (slResp['orderId'] ?? '').toString();
          statusNote = 'LIVE + SERVER SL #$slOrderId';
        } else {
          statusNote = 'LIVE (SL placement warning: ${slResp['message']})';
        }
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
      quantity: qty,
      lotSize: lotSize,
      entryPrice: execPrice,
      currentSl: slSnapped,
      targetPrice: tpSnapped,
      trailingStepPts: trailingStepPts,
      breakEvenEnabled: breakEvenEnabled,
      entryOrderId: entryOrderId,
      slOrderId: slOrderId,
      lastLtp: ltp,
      statusNote: statusNote,
    );

    _brackets.insert(0, bracket);
    versionNotifier.value++;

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
        quantity: qty,
        filledQty: qty,
        price: execPrice,
        limitPrice: execPrice,
        status: 'FILLED',
        mode: mode,
        reason:
            'QuickPunch $mode $orderType | SL:${slSnapped > 0 ? slSnapped.toStringAsFixed(2) : "OFF"} TP:${tpSnapped > 0 ? tpSnapped.toStringAsFixed(2) : "OFF"} Trail:${trailingStepPts > 0 ? trailingStepPts.toStringAsFixed(1) : "OFF"}',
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
        quantity: qty,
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
          ? 'LIVE Order Punched (#$entryOrderId)${slOrderId.isNotEmpty ? " • Physical SL #$slOrderId" : ""}'
          : 'PAPER Order Filled @ ₹${execPrice.toStringAsFixed(2)} (SL/TP/Trail armed)',
      bracket: bracket,
    );
  }

  /// Called on every live WS tick (even in background Foreground Service) to enforce TP & Auto Trailing SL.
  void onLiveTick(LiveWsTick tick) {
    if (_brackets.isEmpty || tick.ltp <= 0) return;
    final nowMs = tick.receivedAtMs;
    bool changed = false;

    for (final b in _brackets) {
      if (b.isClosed || b.symbolToken != tick.token) continue;
      b.lastLtp = tick.ltp;
      if (tick.ltp > b.highestLtp) b.highestLtp = tick.ltp;
      if (tick.ltp < b.lowestLtp) b.lowestLtp = tick.ltp;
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
        if (b.mode == 'PAPER' || b.slOrderId.isEmpty) {
          unawaited(_closeBracket(
            b,
            tick.ltp,
            'SL HIT @ ₹${tick.ltp.toStringAsFixed(2)}',
            outcomeStatus: 'SL_HIT',
          ));
          continue;
        }
      }

      // 3. Auto Trailing SL (throttled to min 1.5s between broker modifyOrder calls)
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
          if (b.mode == 'LIVE' && b.slOrderId.isNotEmpty) {
            final slLimit = b.side == 'BUY'
                ? snapToTick(math.max(0.05, nextSl - math.max(0.50, nextSl * 0.01)))
                : snapToTick(nextSl + math.max(0.50, nextSl * 0.01));
            unawaited(AngelSmartApiEngine.instance.modifyBrokerOrder(
              orderId: b.slOrderId,
              tradingSymbol: b.tradingSymbol,
              symbolToken: b.symbolToken,
              exchange: b.exchange,
              quantity: b.quantity,
              price: slLimit,
              triggerPrice: nextSl,
            ));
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
  }) async {
    if (b.isClosed || _exitingIds.contains(b.id)) return;
    _exitingIds.add(b.id);
    try {
      final exitSide = b.side == 'BUY' ? 'SELL' : 'BUY';
      if (b.mode == 'LIVE') {
        if (b.slOrderId.isNotEmpty) {
          await AngelSmartApiEngine.instance
              .cancelBrokerOrder(orderId: b.slOrderId, variety: 'STOPLOSS');
        }
        await AngelSmartApiEngine.instance.placeBrokerOrder(
          tradingSymbol: b.tradingSymbol,
          symbolToken: b.symbolToken,
          exchange: b.exchange,
          transactionType: exitSide,
          quantity: b.quantity,
          orderType: 'MARKET',
          variety: 'NORMAL',
          productType: 'INTRADAY',
        );
      }
      b.isClosed = true;
      b.statusNote = reason;
      versionNotifier.value++;

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final pnl = (b.side == 'BUY'
              ? (exitPrice - b.entryPrice)
              : (b.entryPrice - exitPrice)) *
          b.quantity;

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
        quantity: b.quantity,
        filledQty: b.quantity,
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
