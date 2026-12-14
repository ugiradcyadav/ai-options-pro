import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/forever_db.dart';

class UnusualFlowPrint {
  final String flowKey;
  final String indexName;
  final String expiry;
  final int strike;
  final String optionType; // 'CE' | 'PE'
  final String contractId;
  final int timestampMs;
  final double ltp;
  final double? bid;
  final double? ask;
  final int volDelta;
  final double lotsTraded;
  final double premiumValueInr;
  final double volBurstRatio;
  final int oiDelta;
  final String aggressorSide; // 'AT_ASK' | 'AT_BID' | 'MID'
  final String positionIntent; // 'NEW_LONG' | 'SHORT_COVER' | 'NEW_SHORT' | 'LONG_UNWIND' | 'MIXED'
  final String directionalBias; // 'BULLISH' | 'BEARISH' | 'NEUTRAL'
  final bool isSweepBurst;
  final double spotPrice;
  final double ivPct;
  final double deltaVal;

  const UnusualFlowPrint({
    required this.flowKey,
    required this.indexName,
    required this.expiry,
    required this.strike,
    required this.optionType,
    required this.contractId,
    required this.timestampMs,
    required this.ltp,
    this.bid,
    this.ask,
    required this.volDelta,
    required this.lotsTraded,
    required this.premiumValueInr,
    required this.volBurstRatio,
    required this.oiDelta,
    required this.aggressorSide,
    required this.positionIntent,
    required this.directionalBias,
    required this.isSweepBurst,
    required this.spotPrice,
    required this.ivPct,
    required this.deltaVal,
  });

  bool get isMegaWhale => premiumValueInr >= 2500000.0; // >= ₹25L
  bool get isBullish => directionalBias == 'BULLISH';
  bool get isBearish => directionalBias == 'BEARISH';

  String get aggressorBadge {
    if (aggressorSide == 'AT_ASK') return '@ ASK';
    if (aggressorSide == 'AT_BID') return '@ BID';
    return '@ MID';
  }

  String get intentBadge {
    switch (positionIntent) {
      case 'NEW_LONG':
        return 'NEW LONG (+OI)';
      case 'SHORT_COVER':
        return 'SHORT COVER (-OI)';
      case 'NEW_SHORT':
        return 'NEW SHORT (+OI)';
      case 'LONG_UNWIND':
        return 'LONG UNWIND (-OI)';
      default:
        return 'ACTIVE FLOW';
    }
  }

  DbRow toDbRow() => {
        'flow_key': flowKey,
        'index_name': indexName,
        'expiry': expiry,
        'strike': strike,
        'option_type': optionType,
        'contract_id': contractId,
        'timestamp_ms': timestampMs,
        'ltp': ltp,
        'bid': bid,
        'ask': ask,
        'vol_delta': volDelta,
        'lots_traded': lotsTraded,
        'premium_value_inr': premiumValueInr,
        'vol_burst_ratio': volBurstRatio,
        'oi_delta': oiDelta,
        'aggressor_side': aggressorSide,
        'position_intent': positionIntent,
        'directional_bias': directionalBias,
        'is_sweep_burst': isSweepBurst ? 1 : 0,
        'spot_price': spotPrice,
        'iv_pct': ivPct,
        'delta_val': deltaVal,
      };

  factory UnusualFlowPrint.fromDbRow(DbRow r) => UnusualFlowPrint(
        flowKey: (r['flow_key'] ?? '').toString(),
        indexName: (r['index_name'] ?? '').toString(),
        expiry: (r['expiry'] ?? '').toString(),
        strike: (r['strike'] as num?)?.toInt() ?? 0,
        optionType: (r['option_type'] ?? 'CE').toString(),
        contractId: (r['contract_id'] ?? '').toString(),
        timestampMs: (r['timestamp_ms'] as num?)?.toInt() ?? 0,
        ltp: (r['ltp'] as num?)?.toDouble() ?? 0.0,
        bid: (r['bid'] as num?)?.toDouble(),
        ask: (r['ask'] as num?)?.toDouble(),
        volDelta: (r['vol_delta'] as num?)?.toInt() ?? 0,
        lotsTraded: (r['lots_traded'] as num?)?.toDouble() ?? 0.0,
        premiumValueInr: (r['premium_value_inr'] as num?)?.toDouble() ?? 0.0,
        volBurstRatio: (r['vol_burst_ratio'] as num?)?.toDouble() ?? 1.0,
        oiDelta: (r['oi_delta'] as num?)?.toInt() ?? 0,
        aggressorSide: (r['aggressor_side'] ?? 'MID').toString(),
        positionIntent: (r['position_intent'] ?? 'MIXED').toString(),
        directionalBias: (r['directional_bias'] ?? 'NEUTRAL').toString(),
        isSweepBurst: ((r['is_sweep_burst'] as num?)?.toInt() ?? 0) == 1,
        spotPrice: (r['spot_price'] as num?)?.toDouble() ?? 0.0,
        ivPct: (r['iv_pct'] as num?)?.toDouble() ?? 0.0,
        deltaVal: (r['delta_val'] as num?)?.toDouble() ?? 0.0,
      );
}

class FlowMeterSummary {
  final int totalPrints;
  final int sweepCount;
  final int megaWhaleCount;
  final double bullishPremiumInr;
  final double bearishPremiumInr;
  final double callPremiumInr;
  final double putPremiumInr;
  final double newPositionSharePct; // % of prints confirmed as NEW_LONG / NEW_SHORT (+OI)
  final String biasLabel; // 'BULLISH FLOW' | 'BEARISH FLOW' | 'BALANCED FLOW' | 'SCANNING TAPE'

  const FlowMeterSummary({
    required this.totalPrints,
    required this.sweepCount,
    required this.megaWhaleCount,
    required this.bullishPremiumInr,
    required this.bearishPremiumInr,
    required this.callPremiumInr,
    required this.putPremiumInr,
    required this.newPositionSharePct,
    required this.biasLabel,
  });

  double get totalDirectionalInr => bullishPremiumInr + bearishPremiumInr;
  double get bullSharePct => totalDirectionalInr > 0
      ? ((bullishPremiumInr / totalDirectionalInr) * 100.0).clamp(0.0, 100.0).toDouble()
      : 50.0;
  double get netFlowInr => bullishPremiumInr - bearishPremiumInr;

  static const empty = FlowMeterSummary(
    totalPrints: 0,
    sweepCount: 0,
    megaWhaleCount: 0,
    bullishPremiumInr: 0.0,
    bearishPremiumInr: 0.0,
    callPremiumInr: 0.0,
    putPremiumInr: 0.0,
    newPositionSharePct: 0.0,
    biasLabel: 'SCANNING TAPE',
  );
}

class _ContractFlowTrack {
  int prevVol = 0;
  int prevOi = 0;
  double prevLtp = 0.0;
  int lastTsMs = 0;
  final List<int> burstVolHistory = [];
  final List<({int tsMs, int oi})> oiWindow60s = [];
  final List<({int tsMs, String side})> recentUnusualHits = [];
}

/// India OPRA-Style Live Unusual Option Flow Tape Engine (Step 19):
/// - Processes live Angel One Snap-Quote / Option Chain snapshots across ATM ± N strikes
/// - Tags aggressor urgency (`@ ASK` / `@ BID` / `@ MID`) using live Bid/Ask or Lee-Ready + Depth Imbalance
/// - Combines burst premium value (`Vol Δ × LTP`) with India's Live Intraday OI Δ to separate
///   NEW POSITION (`+OI`: NEW LONG / NEW SHORT) from EXIT (`-OI`: SHORT COVER / LONG UNWIND)
/// - Detects repeat-hit institutional `SWEEP` bursts within 30 seconds
/// - Persists permanently to SQLite v12 (`unusual_option_flow`) with zero-warmup startup hydration
class UnusualOptionFlowEngine {
  static final UnusualOptionFlowEngine instance = UnusualOptionFlowEngine._();
  UnusualOptionFlowEngine._();

  static const double defaultMinWhalePremiumInr = 1000000.0; // ₹10L default burst threshold
  static const double megaWhalePremiumInr = 2500000.0; // ₹25L mega whale auto-trigger

  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);
  final Map<String, _ContractFlowTrack> _trackByToken = {};
  final Map<String, List<UnusualFlowPrint>> _printsByIndex = {};
  bool _hydrated = false;

  /// Formats Indian Rupee premium value cleanly: e.g. ₹1.42Cr, ₹24.5L, ₹85k.
  static String formatInrCompact(double inr) {
    final absV = inr.abs();
    final sign = inr < 0 ? '-' : '';
    if (absV >= 10000000.0) {
      return '$sign₹${(absV / 10000000.0).toStringAsFixed(2)}Cr';
    }
    if (absV >= 100000.0) {
      return '$sign₹${(absV / 100000.0).toStringAsFixed(1)}L';
    }
    if (absV >= 1000.0) {
      return '$sign₹${(absV / 1000.0).toStringAsFixed(0)}k';
    }
    return '$sign₹${absV.toStringAsFixed(0)}';
  }

  /// Pure Aggressor Classifier (`AT_ASK` | `AT_BID` | `MID`) — unit-tested.
  static String classifyAggressorSide({
    required double ltp,
    required double prevLtp,
    double? bid,
    double? ask,
    double? orderBookImbalance,
  }) {
    if (ltp <= 0) return 'MID';
    // 1. Exact Bid/Ask quote comparison (OPRA standard)
    if (ask != null && ask > 0 && ltp >= ask - 0.05) {
      return 'AT_ASK';
    }
    if (bid != null && bid > 0 && ltp <= bid + 0.05) {
      return 'AT_BID';
    }
    if (bid != null && ask != null && bid > 0 && ask > bid) {
      final mid = (bid + ask) * 0.5;
      if (ltp > mid) return 'AT_ASK';
      if (ltp < mid) return 'AT_BID';
    }
    // 2. Lee-Ready tick rule + 5-level Order-Book Imbalance fallback
    final tickUp = prevLtp > 0 && ltp > prevLtp + 0.02;
    final tickDn = prevLtp > 0 && ltp < prevLtp - 0.02;
    final obi = orderBookImbalance ?? 0.0;

    if (tickUp && obi >= -0.05) return 'AT_ASK';
    if (tickDn && obi <= 0.05) return 'AT_BID';
    if (obi >= 0.18) return 'AT_ASK';
    if (obi <= -0.18) return 'AT_BID';
    if (tickUp) return 'AT_ASK';
    if (tickDn) return 'AT_BID';
    return 'MID';
  }

  /// Pure India-Exclusive Position Intent + Net Directional Bias Matrix — unit-tested.
  /// Combines Aggressor (`AT_ASK`/`AT_BID`) + Live Intraday OI Δ + Option Type (`CE`/`PE`).
  static ({String intent, String directionalBias}) classifyIntentAndBias({
    required String aggressorSide,
    required int oiDelta,
    required bool isCall,
  }) {
    if (aggressorSide == 'AT_ASK') {
      final bias = isCall ? 'BULLISH' : 'BEARISH';
      if (oiDelta > 0) return (intent: 'NEW_LONG', directionalBias: bias);
      if (oiDelta < 0) return (intent: 'SHORT_COVER', directionalBias: bias);
      return (intent: 'MIXED', directionalBias: bias);
    }
    if (aggressorSide == 'AT_BID') {
      // Selling CE at Bid = Bearish (Call writing / unwind); Selling PE at Bid = Bullish (Put writing / unwind)
      final bias = isCall ? 'BEARISH' : 'BULLISH';
      if (oiDelta > 0) return (intent: 'NEW_SHORT', directionalBias: bias);
      if (oiDelta < 0) return (intent: 'LONG_UNWIND', directionalBias: bias);
      return (intent: 'MIXED', directionalBias: bias);
    }
    return (intent: 'MIXED', directionalBias: 'NEUTRAL');
  }

  /// Aggregates a list of UnusualFlowPrints into the live Bullish vs Bearish ₹ Flow Meter.
  static FlowMeterSummary summarizePrints(List<UnusualFlowPrint> prints) {
    if (prints.isEmpty) return FlowMeterSummary.empty;
    double bullInr = 0.0;
    double bearInr = 0.0;
    double ceInr = 0.0;
    double peInr = 0.0;
    int sweeps = 0;
    int megas = 0;
    int newPosCnt = 0;

    for (final p in prints) {
      if (p.isBullish) bullInr += p.premiumValueInr;
      if (p.isBearish) bearInr += p.premiumValueInr;
      if (p.optionType.toUpperCase() == 'CE') {
        ceInr += p.premiumValueInr;
      } else {
        peInr += p.premiumValueInr;
      }
      if (p.isSweepBurst) sweeps++;
      if (p.isMegaWhale) megas++;
      if (p.positionIntent == 'NEW_LONG' || p.positionIntent == 'NEW_SHORT') {
        newPosCnt++;
      }
    }

    final totDir = bullInr + bearInr;
    final bullPct = totDir > 0 ? (bullInr / totDir) * 100.0 : 50.0;
    final String label;
    if (totDir <= 0) {
      label = 'BALANCED FLOW';
    } else if (bullPct >= 58.0) {
      label = 'BULLISH FLOW';
    } else if (bullPct <= 42.0) {
      label = 'BEARISH FLOW';
    } else {
      label = 'BALANCED FLOW';
    }

    return FlowMeterSummary(
      totalPrints: prints.length,
      sweepCount: sweeps,
      megaWhaleCount: megas,
      bullishPremiumInr: double.parse(bullInr.toStringAsFixed(0)),
      bearishPremiumInr: double.parse(bearInr.toStringAsFixed(0)),
      callPremiumInr: double.parse(ceInr.toStringAsFixed(0)),
      putPremiumInr: double.parse(peInr.toStringAsFixed(0)),
      newPositionSharePct:
          double.parse(((newPosCnt / prints.length) * 100.0).toStringAsFixed(1)),
      biasLabel: label,
    );
  }

  /// Zero-warmup startup hydration: loads recent stored unusual prints from SQLite immediately.
  Future<void> hydrateFromDbOnStartup() async {
    if (_hydrated) return;
    _hydrated = true;
    try {
      final rows = await ForeverDatabase.instance.loadUnusualFlowHistory(limit: 240);
      _printsByIndex.clear();
      for (final r in rows) {
        final p = UnusualFlowPrint.fromDbRow(r);
        if (p.indexName.isEmpty) continue;
        _printsByIndex.putIfAbsent(p.indexName, () => []).add(p);
      }
      if (rows.isNotEmpty) {
        versionNotifier.value++;
      }
    } catch (_err, _st) {
      AppErrorLogger.record('unusual_option_flow_engine', _err, _st);
    }
  }

  List<UnusualFlowPrint> printsForIndex(String indexLabel, {int limit = 40}) {
    final list = _printsByIndex[indexLabel] ?? const [];
    return list.take(limit).toList();
  }

  FlowMeterSummary summaryForIndex(String indexLabel) =>
      summarizePrints(_printsByIndex[indexLabel] ?? const []);

  /// Live sync hook called on every live Option Chain refresh (~750ms):
  /// Evaluates both CE and PE legs of all rows for Whale Burst + Aggressor + Live OI Intent + Sweep detection.
  List<UnusualFlowPrint> processChainSnapshot({
    required UnderlyingIndex index,
    required double spot,
    required String expiryIso,
    required List<StrikeRowSnapshot> chainRows,
    double? Function(StrikeRowSnapshot row, bool isCall)? bidGetter,
    double? Function(StrikeRowSnapshot row, bool isCall)? askGetter,
    double minWhalePremiumInr = defaultMinWhalePremiumInr,
    int? nowMs,
    bool persistToDb = true,
  }) {
    if (chainRows.isEmpty) return const [];
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final newlyDetected = <UnusualFlowPrint>[];

    for (final r in chainRows) {
      for (final isCall in const [true, false]) {
        final token = isCall ? r.ceSecurityId : r.peSecurityId;
        final ltp = isCall ? r.ceLtp : r.peLtp;
        final cumVol = isCall ? r.ceVolume : r.peVolume;
        final curOi = isCall ? r.ceOi : r.peOi;
        final obi = isCall ? r.ceImbalance : r.peImbalance;
        final ivVal = (isCall ? r.ceIv : r.peIv) ?? 0.0;
        final deltaVal = isCall ? r.ceDelta : r.peDelta;
        if (token.isEmpty || ltp <= 0.5 || cumVol <= 0) continue;

        final tr = _trackByToken.putIfAbsent(token, () => _ContractFlowTrack());
        final prevVol = tr.prevVol;
        final prevOi = tr.prevOi;
        final prevLtp = tr.prevLtp;

        // Maintain 60-second rolling OI window (NSE/BSE OI updates slightly slower than volume ticks)
        tr.oiWindow60s.add((tsMs: ts, oi: curOi));
        while (tr.oiWindow60s.isNotEmpty && (ts - tr.oiWindow60s.first.tsMs) > 60000) {
          tr.oiWindow60s.removeAt(0);
        }

        // First observation for this contract warms baseline (never treat cumulative daily volume as 1 burst!)
        if (prevVol <= 0 || cumVol < prevVol) {
          tr.prevVol = cumVol;
          tr.prevOi = curOi;
          tr.prevLtp = ltp;
          tr.lastTsMs = ts;
          continue;
        }

        final volDelta = cumVol - prevVol;
        tr.prevVol = cumVol;
        tr.prevOi = curOi;
        tr.prevLtp = ltp;
        tr.lastTsMs = ts;

        if (volDelta <= 0) continue;

        // Compute baseline median burst volume before pushing current observation
        double burstRatio = 1.0;
        if (tr.burstVolHistory.length >= 4) {
          final sorted = List<int>.from(tr.burstVolHistory)..sort();
          final med = math.max(1, sorted[sorted.length ~/ 2]).toDouble();
          burstRatio = volDelta / med;
        } else {
          burstRatio = 2.5; // Allow large early-session whale prints once warmed by 1 tick
        }
        tr.burstVolHistory.add(volDelta);
        if (tr.burstVolHistory.length > 25) tr.burstVolHistory.removeAt(0);

        final premInr = volDelta * ltp;
        final isUnusual = premInr >= megaWhalePremiumInr ||
            (premInr >= minWhalePremiumInr && burstRatio >= 2.2);
        if (!isUnusual) continue;

        final bid = bidGetter?.call(r, isCall);
        final ask = askGetter?.call(r, isCall);
        final side = classifyAggressorSide(
          ltp: ltp,
          prevLtp: prevLtp,
          bid: bid,
          ask: ask,
          orderBookImbalance: obi,
        );

        // Use immediate OI delta if non-zero, otherwise 60-second rolling OI delta
        final immOiDelta = curOi - prevOi;
        final winOiDelta =
            tr.oiWindow60s.isNotEmpty ? (curOi - tr.oiWindow60s.first.oi) : 0;
        final effOiDelta = immOiDelta != 0 ? immOiDelta : winOiDelta;

        final cls = classifyIntentAndBias(
          aggressorSide: side,
          oiDelta: effOiDelta,
          isCall: isCall,
        );

        // Sweep Burst Detection: >= 2 unusual hits on same contract & side within 30s
        tr.recentUnusualHits.removeWhere((h) => (ts - h.tsMs) > 30000);
        final sameSidePrior =
            tr.recentUnusualHits.where((h) => h.side == side).length;
        tr.recentUnusualHits.add((tsMs: ts, side: side));
        final isSweep = sameSidePrior >= 1;

        final lotSz = math.max(1, r.lotSize);
        final bucket5s = ts ~/ 5000;
        final fKey = 'UOF|$token|$bucket5s|$side';

        final printObj = UnusualFlowPrint(
          flowKey: fKey,
          indexName: index.label,
          expiry: expiryIso,
          strike: r.strike,
          optionType: isCall ? 'CE' : 'PE',
          contractId: token,
          timestampMs: ts,
          ltp: double.parse(ltp.toStringAsFixed(2)),
          bid: bid,
          ask: ask,
          volDelta: volDelta,
          lotsTraded: double.parse((volDelta / lotSz).toStringAsFixed(1)),
          premiumValueInr: double.parse(premInr.toStringAsFixed(0)),
          volBurstRatio: double.parse(burstRatio.toStringAsFixed(2)),
          oiDelta: effOiDelta,
          aggressorSide: side,
          positionIntent: cls.intent,
          directionalBias: cls.directionalBias,
          isSweepBurst: isSweep,
          spotPrice: spot,
          ivPct: double.parse(ivVal.toStringAsFixed(2)),
          deltaVal: double.parse(deltaVal.toStringAsFixed(3)),
        );

        newlyDetected.add(printObj);
      }
    }

    if (newlyDetected.isNotEmpty) {
      final list = _printsByIndex.putIfAbsent(index.label, () => <UnusualFlowPrint>[]);
      for (final p in newlyDetected) {
        list.removeWhere((e) => e.flowKey == p.flowKey);
        list.insert(0, p);
      }
      if (list.length > 150) {
        list.removeRange(150, list.length);
      }
      versionNotifier.value++;
      if (persistToDb) {
        unawaited(ForeverDatabase.instance.insertUnusualFlowIfMissing(
          newlyDetected.map((e) => e.toDbRow()).toList(),
        ));
      }
    }

    return newlyDetected;
  }
}
