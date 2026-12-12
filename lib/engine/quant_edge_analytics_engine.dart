import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/models.dart';

class PutCallParitySnapshot {
  final int atmStrike;
  final double spot;
  final double syntheticFutures;
  final double syntheticBasisPts;
  final double parityGapPts;
  final double crossStrikeDispersionPts;
  final int strikesChecked;
  final bool isQuoteSanityAlert;
  final String statusLabel; // 'PARITY OK' | 'QUOTE SANITY ALERT' | 'NO DATA'

  const PutCallParitySnapshot({
    required this.atmStrike,
    required this.spot,
    required this.syntheticFutures,
    required this.syntheticBasisPts,
    required this.parityGapPts,
    required this.crossStrikeDispersionPts,
    required this.strikesChecked,
    required this.isQuoteSanityAlert,
    required this.statusLabel,
  });

  static const empty = PutCallParitySnapshot(
    atmStrike: 0,
    spot: 0.0,
    syntheticFutures: 0.0,
    syntheticBasisPts: 0.0,
    parityGapPts: 0.0,
    crossStrikeDispersionPts: 0.0,
    strikesChecked: 0,
    isQuoteSanityAlert: false,
    statusLabel: 'NO DATA',
  );
}

class IvSmileSkewSnapshot {
  final double atmIvPct;
  final double otmPutIvPct;
  final double otmCallIvPct;
  final double skewPts; // otmPutIv - otmCallIv
  final double smileConvexityPts; // 0.5*(put+call) - atm
  final String regimeLabel; // 'PUT SKEW (CRASH HEDGE)' | 'CALL SQUEEZE' | 'BALANCED SMILE' | 'NO DATA'

  const IvSmileSkewSnapshot({
    required this.atmIvPct,
    required this.otmPutIvPct,
    required this.otmCallIvPct,
    required this.skewPts,
    required this.smileConvexityPts,
    required this.regimeLabel,
  });

  static const empty = IvSmileSkewSnapshot(
    atmIvPct: 0.0,
    otmPutIvPct: 0.0,
    otmCallIvPct: 0.0,
    skewPts: 0.0,
    smileConvexityPts: 0.0,
    regimeLabel: 'NO DATA',
  );
}

class GammaThetaSnapshot {
  final double realizedVolPct; // annualized sigma_r (%)
  final double impliedVolPct; // ATM sigma_i (%)
  final double rvIvRatio; // sigma_r / sigma_i
  final double dailyBreakevenMovePts; // sqrt(2*|Theta|/Gamma) or S*IV/sqrt(252)
  final double expectedDailyEdgePerUnit; // 0.5*Gamma*S^2*(rv^2 - iv^2)/252
  final int spotReturnsUsed;
  final String regimeLabel; // 'GAMMA EDGE +' | 'NEUTRAL CARRY' | 'THETA BLEED' | 'WARMING UP'

  const GammaThetaSnapshot({
    required this.realizedVolPct,
    required this.impliedVolPct,
    required this.rvIvRatio,
    required this.dailyBreakevenMovePts,
    required this.expectedDailyEdgePerUnit,
    required this.spotReturnsUsed,
    required this.regimeLabel,
  });

  static const empty = GammaThetaSnapshot(
    realizedVolPct: 0.0,
    impliedVolPct: 0.0,
    rvIvRatio: 0.0,
    dailyBreakevenMovePts: 0.0,
    expectedDailyEdgePerUnit: 0.0,
    spotReturnsUsed: 0,
    regimeLabel: 'WARMING UP',
  );
}

class LiveQuantEdgeSnapshot {
  final String indexLabel;
  final PutCallParitySnapshot parity;
  final IvSmileSkewSnapshot smile;
  final GammaThetaSnapshot gammaTheta;
  final int updatedAtMs;

  const LiveQuantEdgeSnapshot({
    required this.indexLabel,
    required this.parity,
    required this.smile,
    required this.gammaTheta,
    required this.updatedAtMs,
  });

  bool get hasAnyData =>
      parity.strikesChecked > 0 ||
      smile.atmIvPct > 0 ||
      gammaTheta.spotReturnsUsed > 0;

  static LiveQuantEdgeSnapshot empty(String indexLabel) => LiveQuantEdgeSnapshot(
        indexLabel: indexLabel,
        parity: PutCallParitySnapshot.empty,
        smile: IvSmileSkewSnapshot.empty,
        gammaTheta: GammaThetaSnapshot.empty,
        updatedAtMs: 0,
      );
}

class TailRiskOverfitReport {
  final int tradeCount;
  final int trialsTested;
  final double var95Inr;
  final double var95Pct;
  final double expectedShortfall95Inr; // ES_95 / CVaR
  final double expectedShortfall95Pct;
  final double tailSeverityRatio; // ES95 / VaR95
  final double worstTradeLossInr;
  final double observedAnnualSharpe;
  final double expectedMaxLuckSharpe; // E[max SR] = sqrt(2 ln N / T)
  final double deflatedSharpeProbPct; // DSR % (0..100)
  final double returnSkewness;
  final double returnExcessKurtosis;
  final String verdictLabel; // 'ROBUST EDGE' | 'BORDERLINE' | 'OVERFIT RISK' | 'NEED >= 5 TRADES'

  const TailRiskOverfitReport({
    required this.tradeCount,
    required this.trialsTested,
    required this.var95Inr,
    required this.var95Pct,
    required this.expectedShortfall95Inr,
    required this.expectedShortfall95Pct,
    required this.tailSeverityRatio,
    required this.worstTradeLossInr,
    required this.observedAnnualSharpe,
    required this.expectedMaxLuckSharpe,
    required this.deflatedSharpeProbPct,
    required this.returnSkewness,
    required this.returnExcessKurtosis,
    required this.verdictLabel,
  });

  bool get hasSufficientTrades => tradeCount >= 5;

  static const empty = TailRiskOverfitReport(
    tradeCount: 0,
    trialsTested: 10,
    var95Inr: 0.0,
    var95Pct: 0.0,
    expectedShortfall95Inr: 0.0,
    expectedShortfall95Pct: 0.0,
    tailSeverityRatio: 1.0,
    worstTradeLossInr: 0.0,
    observedAnnualSharpe: 0.0,
    expectedMaxLuckSharpe: 0.0,
    deflatedSharpeProbPct: 0.0,
    returnSkewness: 0.0,
    returnExcessKurtosis: 0.0,
    verdictLabel: 'NEED >= 5 TRADES',
  );
}

/// Institutional Quant Analytics Engine:
/// Implements the 5 highest-edge quantitative modules for Indian Index Options Buying:
/// 1. Put-Call Parity & Cross-Strike Quote Sanity (#04)
/// 2. OTM IV Skew & Smile Convexity (#05)
/// 3. Gamma vs Theta Realized-vs-Implied Edge (#07)
/// 4. 95% VaR vs Expected Shortfall / CVaR (#11)
/// 5. Backtest Overfitting Guard — E[max SR] & Deflated Sharpe Ratio (#12)
class QuantEdgeAnalyticsEngine {
  static final QuantEdgeAnalyticsEngine instance = QuantEdgeAnalyticsEngine._();
  QuantEdgeAnalyticsEngine._();

  static const double indiaRiskFreeRate = 0.065; // 6.5% RBI T-Bill proxy

  final Map<UnderlyingIndex, LiveQuantEdgeSnapshot> _latestByIndex = {};
  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);

  LiveQuantEdgeSnapshot latestFor(UnderlyingIndex index) =>
      _latestByIndex[index] ?? LiveQuantEdgeSnapshot.empty(index.label);

  /// Updates live Put-Call Parity, IV Smile/Skew & Gamma-vs-Theta for [index] and notifies UI.
  LiveQuantEdgeSnapshot evaluateAndStore({
    required UnderlyingIndex index,
    required double spot,
    required String expiryIso,
    required List<StrikeRowSnapshot> chainRows,
    required List<OneMinEnrichedBar> spotBars,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final snap = computeLiveQuantEdge(
      indexLabel: index.label,
      spot: spot,
      expiryIso: expiryIso,
      chainRows: chainRows,
      spotBars: spotBars,
      nowMs: ts,
    );
    _latestByIndex[index] = snap;
    versionNotifier.value++;
    return snap;
  }

  /// Pure computation of Live Quant Edge (unit-tested).
  static LiveQuantEdgeSnapshot computeLiveQuantEdge({
    required String indexLabel,
    required double spot,
    required String expiryIso,
    required List<StrikeRowSnapshot> chainRows,
    required List<OneMinEnrichedBar> spotBars,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final tYears = _timeToExpiryYears(expiryIso, ts);

    final parity = computePutCallParity(
      spot: spot,
      timeToExpiryYears: tYears,
      chainRows: chainRows,
    );
    final smile = computeIvSmileAndSkew(chainRows: chainRows);
    final gammaTheta = computeGammaVsTheta(
      spot: spot,
      atmIvPct: smile.atmIvPct,
      chainRows: chainRows,
      spotBars: spotBars,
    );

    return LiveQuantEdgeSnapshot(
      indexLabel: indexLabel,
      parity: parity,
      smile: smile,
      gammaTheta: gammaTheta,
      updatedAtMs: ts,
    );
  }

  static double _timeToExpiryYears(String expiryIso, int nowMs) {
    final clean = expiryIso.trim();
    if (clean.length < 10) return 3.0 / 365.0;
    final parsed = DateTime.tryParse('${clean.substring(0, 10)}T10:00:00Z'); // 15:30 IST
    if (parsed == null) return 3.0 / 365.0;
    final diffMs = parsed.millisecondsSinceEpoch - nowMs;
    final days = math.max(0.04, diffMs / 86400000.0); // min ~1 hr
    return days / 365.0;
  }

  /// #04 Put-Call Parity: C - P = S - K * exp(-rT)
  /// Checks both theoretical parity gap AND model-free cross-strike synthetic futures dispersion.
  static PutCallParitySnapshot computePutCallParity({
    required double spot,
    required double timeToExpiryYears,
    required List<StrikeRowSnapshot> chainRows,
    double riskFreeRate = indiaRiskFreeRate,
  }) {
    if (spot <= 0 || chainRows.isEmpty) return PutCallParitySnapshot.empty;

    final nearRows = chainRows
        .where((r) => r.offset.abs() <= 2 && r.ceLtp > 0.5 && r.peLtp > 0.5)
        .toList()
      ..sort((a, b) => a.offset.abs().compareTo(b.offset.abs()));
    if (nearRows.isEmpty) return PutCallParitySnapshot.empty;

    final disc = math.exp(-riskFreeRate * timeToExpiryYears);
    final invDisc = math.exp(riskFreeRate * timeToExpiryYears);

    final synFuts = <double>[];
    for (final r in nearRows) {
      synFuts.add(r.strike + (r.ceLtp - r.peLtp) * invDisc);
    }

    final atm = nearRows.first;
    final obsSpread = atm.ceLtp - atm.peLtp;
    final theoSpread = spot - (atm.strike * disc);
    final gapPts = obsSpread - theoSpread;
    final atmSynFut = synFuts.first;
    final basisPts = atmSynFut - spot;

    double dispersion = 0.0;
    if (synFuts.length >= 2) {
      final minF = synFuts.reduce(math.min);
      final maxF = synFuts.reduce(math.max);
      dispersion = maxF - minF;
    }

    final dispLimit = math.max(8.0, spot * 0.0006);
    final gapLimit = math.max(45.0, spot * 0.0035);
    final isAlert = dispersion > dispLimit || gapPts.abs() > gapLimit;

    return PutCallParitySnapshot(
      atmStrike: atm.strike,
      spot: double.parse(spot.toStringAsFixed(2)),
      syntheticFutures: double.parse(atmSynFut.toStringAsFixed(2)),
      syntheticBasisPts: double.parse(basisPts.toStringAsFixed(2)),
      parityGapPts: double.parse(gapPts.toStringAsFixed(2)),
      crossStrikeDispersionPts: double.parse(dispersion.toStringAsFixed(2)),
      strikesChecked: nearRows.length,
      isQuoteSanityAlert: isAlert,
      statusLabel: isAlert ? 'QUOTE SANITY ALERT' : 'PARITY OK',
    );
  }

  /// #05 Implied Volatility Smile & OTM Skew (OTM Put IV vs OTM Call IV + Butterfly Convexity).
  static IvSmileSkewSnapshot computeIvSmileAndSkew({
    required List<StrikeRowSnapshot> chainRows,
  }) {
    if (chainRows.isEmpty) return IvSmileSkewSnapshot.empty;

    bool validIv(double? v) => v != null && v > 1.0 && v < 150.0;

    final atmIvs = <double>[];
    final otmPutIvs = <double>[];
    final otmCallIvs = <double>[];

    for (final r in chainRows) {
      if (r.offset == 0) {
        if (validIv(r.ceIv)) atmIvs.add(r.ceIv!);
        if (validIv(r.peIv)) atmIvs.add(r.peIv!);
      } else if (r.offset >= -3 && r.offset <= -1) {
        if (validIv(r.peIv)) otmPutIvs.add(r.peIv!);
      } else if (r.offset >= 1 && r.offset <= 3) {
        if (validIv(r.ceIv)) otmCallIvs.add(r.ceIv!);
      }
    }

    if (atmIvs.isEmpty) {
      final sorted = List<StrikeRowSnapshot>.from(chainRows)
        ..sort((a, b) => a.offset.abs().compareTo(b.offset.abs()));
      for (final r in sorted.take(2)) {
        if (validIv(r.ceIv)) atmIvs.add(r.ceIv!);
        if (validIv(r.peIv)) atmIvs.add(r.peIv!);
      }
    }
    if (atmIvs.isEmpty) return IvSmileSkewSnapshot.empty;

    double mean(List<double> xs) =>
        xs.isEmpty ? 0.0 : xs.reduce((a, b) => a + b) / xs.length;

    final atmIv = mean(atmIvs);
    final putIv = otmPutIvs.isNotEmpty ? mean(otmPutIvs) : atmIv;
    final callIv = otmCallIvs.isNotEmpty ? mean(otmCallIvs) : atmIv;
    final skew = putIv - callIv;
    final convexity = (0.5 * (putIv + callIv)) - atmIv;

    final String regime;
    if (skew >= 2.0) {
      regime = 'PUT SKEW (CRASH HEDGE)';
    } else if (skew <= -1.5) {
      regime = 'CALL SQUEEZE';
    } else {
      regime = 'BALANCED SMILE';
    }

    return IvSmileSkewSnapshot(
      atmIvPct: double.parse(atmIv.toStringAsFixed(2)),
      otmPutIvPct: double.parse(putIv.toStringAsFixed(2)),
      otmCallIvPct: double.parse(callIv.toStringAsFixed(2)),
      skewPts: double.parse(skew.toStringAsFixed(2)),
      smileConvexityPts: double.parse(convexity.toStringAsFixed(2)),
      regimeLabel: regime,
    );
  }

  /// #07 Gamma vs Theta: Compares intraday annualized Realized Vol (sigma_r) against ATM IV (sigma_i)
  /// and computes daily breakeven spot move sqrt(2*|Theta|/Gamma) & daily Gamma-Theta carry edge.
  static GammaThetaSnapshot computeGammaVsTheta({
    required double spot,
    required double atmIvPct,
    required List<StrikeRowSnapshot> chainRows,
    required List<OneMinEnrichedBar> spotBars,
  }) {
    final spots = spotBars
        .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
        .toList()
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

    if (spots.length < 8 || spot <= 0) {
      return GammaThetaSnapshot.empty;
    }

    final window = spots.length > 120 ? spots.sublist(spots.length - 120) : spots;

    // 1-minute intraday log returns (skip overnight/session gaps > 3 min)
    final ret1m = <double>[];
    for (int i = 1; i < window.length; i++) {
      final dtMs = window[i].timestampMs - window[i - 1].timestampMs;
      if (dtMs <= 0 || dtMs > 180000) continue;
      ret1m.add(math.log(window[i].close / window[i - 1].close));
    }

    // 5-minute intraday log returns to dampen 1m bid-ask bounce
    final ret5m = <double>[];
    for (int i = 5; i < window.length; i += 5) {
      final dtMs = window[i].timestampMs - window[i - 5].timestampMs;
      if (dtMs <= 0 || dtMs > 600000) continue;
      ret5m.add(math.log(window[i].close / window[i - 5].close));
    }

    if (ret1m.length < 5) return GammaThetaSnapshot.empty;

    double stdev(List<double> xs) {
      if (xs.length < 2) return 0.0;
      final m = xs.reduce((a, b) => a + b) / xs.length;
      double sumSq = 0.0;
      for (final x in xs) {
        final d = x - m;
        sumSq += d * d;
      }
      return math.sqrt(sumSq / (xs.length - 1));
    }

    // NSE/BSE equity derivatives session = 375 mins/day * 252 trading days = 94,500 mins/yr
    final rv1m = stdev(ret1m) * math.sqrt(94500.0) * 100.0;
    final rv5m = ret5m.length >= 5 ? (stdev(ret5m) * math.sqrt(18900.0) * 100.0) : rv1m;
    final rvPct = ret5m.length >= 5 ? (0.45 * rv1m + 0.55 * rv5m) : rv1m;

    // Extract ATM Gamma & Theta
    double atmGamma = 0.0;
    double atmThetaAbs = 0.0;
    if (chainRows.isNotEmpty) {
      final sorted = List<StrikeRowSnapshot>.from(chainRows)
        ..sort((a, b) => a.offset.abs().compareTo(b.offset.abs()));
      final atm = sorted.first;
      final gList = <double>[
        if (atm.ceGamma > 0) atm.ceGamma,
        if (atm.peGamma > 0) atm.peGamma,
      ];
      final tList = <double>[
        if (atm.ceTheta != 0) atm.ceTheta.abs(),
        if (atm.peTheta != 0) atm.peTheta.abs(),
      ];
      if (gList.isNotEmpty) {
        atmGamma = gList.reduce((a, b) => a + b) / gList.length;
      }
      if (tList.isNotEmpty) {
        atmThetaAbs = tList.reduce((a, b) => a + b) / tList.length;
      }
    }

    final ivEff = atmIvPct > 0.5 ? atmIvPct : 14.0;
    final ratio = rvPct / ivEff;

    final double beMovePts;
    if (atmGamma > 1e-7 && atmThetaAbs > 0.01) {
      beMovePts = math.sqrt((2.0 * atmThetaAbs) / atmGamma);
    } else {
      beMovePts = spot * (ivEff / 100.0) / math.sqrt(252.0);
    }

    // Pi_day ~= 0.5 * Gamma * S^2 * (sigma_r^2 - sigma_i^2) * (1/252)
    final sigR = rvPct / 100.0;
    final sigI = ivEff / 100.0;
    final edgeDay = atmGamma > 1e-7
        ? (0.5 * atmGamma * spot * spot * (sigR * sigR - sigI * sigI) / 252.0)
        : 0.0;

    final String regime;
    if (ratio >= 1.10) {
      regime = 'GAMMA EDGE +';
    } else if (ratio >= 0.85) {
      regime = 'NEUTRAL CARRY';
    } else {
      regime = 'THETA BLEED';
    }

    return GammaThetaSnapshot(
      realizedVolPct: double.parse(rvPct.toStringAsFixed(2)),
      impliedVolPct: double.parse(ivEff.toStringAsFixed(2)),
      rvIvRatio: double.parse(ratio.toStringAsFixed(2)),
      dailyBreakevenMovePts: double.parse(beMovePts.toStringAsFixed(1)),
      expectedDailyEdgePerUnit: double.parse(edgeDay.toStringAsFixed(2)),
      spotReturnsUsed: ret1m.length,
      regimeLabel: regime,
    );
  }

  /// Standard normal CDF Phi(z) (Abramowitz & Stegun 7.1.26, max error < 1.5e-7).
  static double normalCdf(double z) {
    final sign = z < 0 ? -1.0 : 1.0;
    final x = z.abs() / math.sqrt(2.0);
    const a1 = 0.254829592;
    const a2 = -0.284496736;
    const a3 = 1.421413741;
    const a4 = -1.453152027;
    const a5 = 1.061405429;
    const p = 0.3275911;
    final t = 1.0 / (1.0 + p * x);
    final y = 1.0 -
        (((((a5 * t + a4) * t) + a3) * t + a2) * t + a1) *
            t *
            math.exp(-x * x);
    return 0.5 * (1.0 + sign * y);
  }

  /// #11 VaR vs Expected Shortfall (ES_95 / CVaR) & #12 Backtest Overfitting Guard
  /// (Bailey & Lopez de Prado E[max SR] = sqrt(2 ln N / T) + Deflated Sharpe Ratio).
  static TailRiskOverfitReport computeTailRiskAndOverfitting({
    required List<dynamic> tradeLogs,
    required double startingCapitalInr,
    int trialsTested = 10,
  }) {
    final safeTrials = trialsTested.clamp(1, 1000).toInt();
    final safeCap = startingCapitalInr > 0 ? startingCapitalInr : 50000.0;

    final pnls = <double>[];
    for (final item in tradeLogs) {
      if (item is Map) {
        final v = (item['netPnl'] as num?)?.toDouble();
        if (v != null && v.isFinite) pnls.add(v);
      } else if (item is num) {
        pnls.add(item.toDouble());
      }
    }

    if (pnls.length < 5) {
      return TailRiskOverfitReport(
        tradeCount: pnls.length,
        trialsTested: safeTrials,
        var95Inr: 0.0,
        var95Pct: 0.0,
        expectedShortfall95Inr: 0.0,
        expectedShortfall95Pct: 0.0,
        tailSeverityRatio: 1.0,
        worstTradeLossInr: 0.0,
        observedAnnualSharpe: 0.0,
        expectedMaxLuckSharpe: 0.0,
        deflatedSharpeProbPct: 0.0,
        returnSkewness: 0.0,
        returnExcessKurtosis: 0.0,
        verdictLabel: 'NEED >= 5 TRADES',
      );
    }

    final n = pnls.length;
    // 1. Historical 95% VaR & 95% Expected Shortfall (ES_95 = E[L | L >= VaR_95])
    final losses = pnls.map((p) => -p).toList()..sort(); // ascending; worst loss at end
    final varIdx = ((0.95 * n).ceil() - 1).clamp(0, n - 1).toInt();
    final rawVarThreshold = losses[varIdx];
    final tailLosses = losses.where((l) => l >= rawVarThreshold).toList();
    final var95Inr = math.max(0.0, rawVarThreshold);
    final es95Inr = tailLosses.isNotEmpty
        ? math.max(0.0, tailLosses.reduce((a, b) => a + b) / tailLosses.length)
        : var95Inr;
    final worstLossInr = math.max(0.0, losses.last);
    final tailRatio = var95Inr > 1e-6 ? (es95Inr / var95Inr) : 1.0;

    // 2. Per-trade Return Moments (Mean, Stdev, Skewness, Excess Kurtosis)
    final rets = pnls.map((p) => p / safeCap).toList();
    final meanR = rets.reduce((a, b) => a + b) / n;
    double m2 = 0.0, m3 = 0.0, m4 = 0.0;
    for (final r in rets) {
      final d = r - meanR;
      final d2 = d * d;
      m2 += d2;
      m3 += d2 * d;
      m4 += d2 * d2;
    }
    final variance = m2 / math.max(1, n - 1);
    final sd = math.sqrt(math.max(1e-12, variance));
    final popVar = math.max(1e-12, m2 / n);
    final popSd = math.sqrt(popVar);
    final skew = ((m3 / n) / math.pow(popSd, 3)).clamp(-6.0, 6.0).toDouble();
    final excessKurt =
        (((m4 / n) / (popVar * popVar)) - 3.0).clamp(-2.0, 20.0).toDouble();

    // 3. Deflated Sharpe Ratio & Expected Max Luck Sharpe E[max SR] = sqrt(2 ln N / T)
    final srTrade = meanR / sd;
    const double tradesPerYear = 252.0;
    final srAnnual = srTrade * math.sqrt(tradesPerYear);
    final tYears = n / tradesPerYear;

    final srStarTrade =
        safeTrials > 1 ? math.sqrt((2.0 * math.log(safeTrials)) / n) : 0.0;
    final srStarAnnual =
        safeTrials > 1 ? math.sqrt((2.0 * math.log(safeTrials)) / tYears) : 0.0;

    final denomInner = math.max(
      0.05,
      1.0 - (skew * srTrade) + (((excessKurt + 2.0) / 4.0) * srTrade * srTrade),
    );
    final zDsr = ((srTrade - srStarTrade) * math.sqrt(n - 1)) / math.sqrt(denomInner);
    final dsrProbPct = (normalCdf(zDsr) * 100.0).clamp(0.0, 100.0).toDouble();

    final String verdict;
    if (dsrProbPct >= 80.0 && srAnnual > srStarAnnual) {
      verdict = 'ROBUST EDGE';
    } else if (dsrProbPct >= 50.0) {
      verdict = 'BORDERLINE';
    } else {
      verdict = 'OVERFIT RISK';
    }

    return TailRiskOverfitReport(
      tradeCount: n,
      trialsTested: safeTrials,
      var95Inr: double.parse(var95Inr.toStringAsFixed(1)),
      var95Pct: double.parse(((var95Inr / safeCap) * 100.0).toStringAsFixed(2)),
      expectedShortfall95Inr: double.parse(es95Inr.toStringAsFixed(1)),
      expectedShortfall95Pct:
          double.parse(((es95Inr / safeCap) * 100.0).toStringAsFixed(2)),
      tailSeverityRatio: double.parse(tailRatio.toStringAsFixed(2)),
      worstTradeLossInr: double.parse(worstLossInr.toStringAsFixed(1)),
      observedAnnualSharpe: double.parse(srAnnual.toStringAsFixed(2)),
      expectedMaxLuckSharpe: double.parse(srStarAnnual.toStringAsFixed(2)),
      deflatedSharpeProbPct: double.parse(dsrProbPct.toStringAsFixed(1)),
      returnSkewness: double.parse(skew.toStringAsFixed(2)),
      returnExcessKurtosis: double.parse(excessKurt.toStringAsFixed(2)),
      verdictLabel: verdict,
    );
  }
}
