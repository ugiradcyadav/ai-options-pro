import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/forever_db.dart';
import '../data/instrument_master_service.dart';
import '../data/option_chain_recorder.dart';
import 'monthly_institutional_tracker.dart';
import 'option_vwap_ema_engine.dart';
import 'quant_edge_analytics_engine.dart';

class KylesLambdaSnapshot {
  final double currentLambda; // bps price impact per 1k volume
  final double baselineLambda;
  final double lambdaRatio; // current / baseline
  final double signedFlowBias; // -1..+1
  final String regimeLabel; // 'INFORMED FLOW ↑' | 'INFORMED FLOW ↓' | 'NORMAL DEPTH' | 'WARMING UP'

  const KylesLambdaSnapshot({
    required this.currentLambda,
    required this.baselineLambda,
    required this.lambdaRatio,
    required this.signedFlowBias,
    required this.regimeLabel,
  });

  static const empty = KylesLambdaSnapshot(
    currentLambda: 0.0,
    baselineLambda: 0.0,
    lambdaRatio: 1.0,
    signedFlowBias: 0.0,
    regimeLabel: 'WARMING UP',
  );
}

class PreTradeMicrostructureReport {
  final double currentSpreadPct;
  final double medianSpreadPct;
  final double adverseSelectionRatio; // Glosten-Milgrom spread / median
  final bool isWideSpreadAlert;
  final double impactPtsPerLot; // Square-Root Law I(Q) in INR premium pts
  final double impactPctPerLot;
  final int maxSafeLots; // Max lots keeping impact <= 0.35%
  final String statusLabel; // 'CLEAN LIQUIDITY' | 'WIDE SPREAD (GM RISK)' | 'THIN IMPACT'

  const PreTradeMicrostructureReport({
    required this.currentSpreadPct,
    required this.medianSpreadPct,
    required this.adverseSelectionRatio,
    required this.isWideSpreadAlert,
    required this.impactPtsPerLot,
    required this.impactPctPerLot,
    required this.maxSafeLots,
    required this.statusLabel,
  });

  static const empty = PreTradeMicrostructureReport(
    currentSpreadPct: 0.0,
    medianSpreadPct: 0.0,
    adverseSelectionRatio: 1.0,
    isWideSpreadAlert: false,
    impactPtsPerLot: 0.0,
    impactPctPerLot: 0.0,
    maxSafeLots: 0,
    statusLabel: 'NO DATA',
  );
}

class TermStructureSnapshot {
  final double weeklyAtmIvPct;
  final double monthlyAtmIvPct;
  final double slopePts; // monthlyIv - weeklyIv (>0 Contango, <0 Backwardation)
  final String weeklyExpiry;
  final String monthlyExpiry;
  final String regimeLabel; // 'CONTANGO' | 'FLAT TERM' | 'BACKWARDATION (CRUSH RISK)' | 'NO MONTHLY DATA'

  const TermStructureSnapshot({
    required this.weeklyAtmIvPct,
    required this.monthlyAtmIvPct,
    required this.slopePts,
    required this.weeklyExpiry,
    required this.monthlyExpiry,
    required this.regimeLabel,
  });

  static const empty = TermStructureSnapshot(
    weeklyAtmIvPct: 0.0,
    monthlyAtmIvPct: 0.0,
    slopePts: 0.0,
    weeklyExpiry: '',
    monthlyExpiry: '',
    regimeLabel: 'NO MONTHLY DATA',
  );
}

class GarchForecastSnapshot {
  final double forecastVolPct; // GARCH(1,1) annualized vol %
  final double impliedVolPct;
  final double edgeRatio; // forecast / implied
  final int returnsUsed;
  final String regimeLabel; // 'VOL EXPANDING +' | 'VOL FAIR' | 'IV OVERPRICED' | 'WARMING UP'

  const GarchForecastSnapshot({
    required this.forecastVolPct,
    required this.impliedVolPct,
    required this.edgeRatio,
    required this.returnsUsed,
    required this.regimeLabel,
  });

  static const empty = GarchForecastSnapshot(
    forecastVolPct: 0.0,
    impliedVolPct: 0.0,
    edgeRatio: 1.0,
    returnsUsed: 0,
    regimeLabel: 'WARMING UP',
  );
}

class LocalVixVarianceSnapshot {
  final double fairVolPct; // sqrt(K_var) * 100
  final double atmIvPct;
  final double skewLiftPts; // fairVolPct - atmIvPct
  final int strikesUsed;
  final String statusLabel;

  const LocalVixVarianceSnapshot({
    required this.fairVolPct,
    required this.atmIvPct,
    required this.skewLiftPts,
    required this.strikesUsed,
    required this.statusLabel,
  });

  static const empty = LocalVixVarianceSnapshot(
    fairVolPct: 0.0,
    atmIvPct: 0.0,
    skewLiftPts: 0.0,
    strikesUsed: 0,
    statusLabel: 'NO DATA',
  );
}

class OuRegimeSnapshot {
  final double phi; // AR(1) persistence
  final double halfLifeMinutes; // ln(2) / (-ln(phi))
  final double spotVsVwapZ;
  final String regimeLabel; // 'CHOP / MEAN-REVERT' | 'BALANCED' | 'TREND PERSISTENT' | 'WARMING UP'

  const OuRegimeSnapshot({
    required this.phi,
    required this.halfLifeMinutes,
    required this.spotVsVwapZ,
    required this.regimeLabel,
  });

  static const empty = OuRegimeSnapshot(
    phi: 0.0,
    halfLifeMinutes: 0.0,
    spotVsVwapZ: 0.0,
    regimeLabel: 'WARMING UP',
  );
}

class IndexPairZScoreSnapshot {
  final double zScore; // NIFTY vs BANKNIFTY log-spread z-score
  final double hedgeBeta;
  final int barsAligned;
  final String regimeLabel; // 'NIFTY LEAD (+Z)' | 'BNF LEAD (-Z)' | 'SYNCED' | 'WARMING UP'

  const IndexPairZScoreSnapshot({
    required this.zScore,
    required this.hedgeBeta,
    required this.barsAligned,
    required this.regimeLabel,
  });

  static const empty = IndexPairZScoreSnapshot(
    zScore: 0.0,
    hedgeBeta: 1.0,
    barsAligned: 0,
    regimeLabel: 'WARMING UP',
  );
}

class MicrostructureVolSnapshot {
  final String indexLabel;
  final KylesLambdaSnapshot kylesLambda;
  final TermStructureSnapshot termStructure;
  final GarchForecastSnapshot garch;
  final LocalVixVarianceSnapshot localVix;
  final OuRegimeSnapshot ouRegime;
  final IndexPairZScoreSnapshot niftyBnfPair;
  final double rollEffectiveSpreadPct;
  final int updatedAtMs;

  const MicrostructureVolSnapshot({
    required this.indexLabel,
    required this.kylesLambda,
    required this.termStructure,
    required this.garch,
    required this.localVix,
    required this.ouRegime,
    required this.niftyBnfPair,
    required this.rollEffectiveSpreadPct,
    required this.updatedAtMs,
  });

  static MicrostructureVolSnapshot empty(String indexLabel) =>
      MicrostructureVolSnapshot(
        indexLabel: indexLabel,
        kylesLambda: KylesLambdaSnapshot.empty,
        termStructure: TermStructureSnapshot.empty,
        garch: GarchForecastSnapshot.empty,
        localVix: LocalVixVarianceSnapshot.empty,
        ouRegime: OuRegimeSnapshot.empty,
        niftyBnfPair: IndexPairZScoreSnapshot.empty,
        rollEffectiveSpreadPct: 0.0,
        updatedAtMs: 0,
      );
}

/// Institutional Microstructure & Volatility Analytics Engine (Step 16):
/// - Kyle's Lambda (informed flow price impact)
/// - Glosten-Milgrom spread widening + Square-Root Law pre-trade capacity
/// - Roll Model effective spread estimator for backfilled 1m history
/// - Weekly vs Monthly IV Term Structure Carry
/// - Variance-Targeted GARCH(1,1) Volatility Forecast
/// - Model-Free Fair Vol / Local VIX (Variance Swap 1/K^2 replication)
/// - Ornstein-Uhlenbeck Half-Life (Spot-vs-VWAP chop vs trend) + NIFTY/BANKNIFTY Z-Score
class MicrostructureVolEngine {
  static final MicrostructureVolEngine instance = MicrostructureVolEngine._();
  MicrostructureVolEngine._();

  final Map<UnderlyingIndex, MicrostructureVolSnapshot> _latestByIndex = {};
  final Map<String, List<double>> _spreadHistoryByToken = {};
  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);
  IndexPairZScoreSnapshot _cachedPairZ = IndexPairZScoreSnapshot.empty;
  int _lastPairFetchMs = 0;

  MicrostructureVolSnapshot latestFor(UnderlyingIndex index) =>
      _latestByIndex[index] ?? MicrostructureVolSnapshot.empty(index.label);

  /// Updates all live microstructure & volatility models for [index].
  void evaluateAndStore({
    required UnderlyingIndex index,
    required double spot,
    required String weeklyExpiryIso,
    required List<StrikeRowSnapshot> chainRows,
    required List<OneMinEnrichedBar> spotBars,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final smile = QuantEdgeAnalyticsEngine.computeIvSmileAndSkew(
      chainRows: chainRows,
    );
    final atmIv = smile.atmIvPct;

    // Resolve ATM option bars if available for Kyle's Lambda & Roll spread; else fall back to spot bars
    List<SessionOptionBar> optSessionBars = const [];
    if (chainRows.isNotEmpty) {
      final sorted = List<StrikeRowSnapshot>.from(chainRows)
        ..sort((a, b) => a.offset.abs().compareTo(b.offset.abs()));
      final atm = sorted.first;
      final ceBars = OptionVwapEmaEngine.instance
          .getSessionBars(atm.ceSecurityId, nowMs: ts);
      final peBars = OptionVwapEmaEngine.instance
          .getSessionBars(atm.peSecurityId, nowMs: ts);
      optSessionBars = ceBars.length >= peBars.length ? ceBars : peBars;
    }

    final lambda = computeKylesLambda(
      optionBars: optSessionBars,
      spotBars: spotBars,
    );
    final garch = computeGarch11Forecast(
      spotBars: spotBars,
      atmIvPct: atmIv,
    );
    final tYears = _timeToExpiryYears(weeklyExpiryIso, ts);
    final localVix = computeModelFreeFairVol(
      spot: spot,
      timeToExpiryYears: tYears,
      chainRows: chainRows,
      atmIvPct: atmIv,
    );
    final term = _computeLiveTermStructure(
      index: index,
      spot: spot,
      weeklyExpiryIso: weeklyExpiryIso,
      weeklyAtmIvPct: atmIv,
      nowMs: ts,
    );
    final ou = computeOuHalfLifeFromSpot(spotBars: spotBars);
    final rollCloses = optSessionBars.length >= 8
        ? optSessionBars.map((b) => b.close).toList()
        : spotBars
            .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
            .map((b) => b.close)
            .toList();
    final rollSp = computeRollEffectiveSpreadPct(rollCloses) ?? 0.0;

    // Trigger throttled async NIFTY vs BANKNIFTY pair Z-score refresh from SQLite
    if ((ts - _lastPairFetchMs) >= 30000) {
      _lastPairFetchMs = ts;
      unawaited(_refreshNiftyBnfPairZScore());
    }

    _latestByIndex[index] = MicrostructureVolSnapshot(
      indexLabel: index.label,
      kylesLambda: lambda,
      termStructure: term,
      garch: garch,
      localVix: localVix,
      ouRegime: ou,
      niftyBnfPair: _cachedPairZ,
      rollEffectiveSpreadPct: rollSp,
      updatedAtMs: ts,
    );
    versionNotifier.value++;
  }

  Future<void> _refreshNiftyBnfPairZScore() async {
    try {
      final nBars = await ForeverDatabase.instance.getRecentBars(
        indexName: UnderlyingIndex.nifty50.label,
        optionType: 'SPOT',
        limit: 90,
      );
      final bBars = await ForeverDatabase.instance.getRecentBars(
        indexName: UnderlyingIndex.bankNifty.label,
        optionType: 'SPOT',
        limit: 90,
      );
      if (nBars.length >= 15 && bBars.length >= 15) {
        _cachedPairZ = computeNiftyBnfZScore(
          niftySpotBars: nBars,
          bankNiftySpotBars: bBars,
        );
        versionNotifier.value++;
      }
    } catch (_err, _st) {
      AppErrorLogger.record('microstructure_vol_engine', _err, _st);
    }
  }

  static double _timeToExpiryYears(String expiryIso, int nowMs) {
    final clean = expiryIso.trim();
    if (clean.length < 10) return 3.0 / 365.0;
    final parsed = DateTime.tryParse('${clean.substring(0, 10)}T10:00:00Z');
    if (parsed == null) return 3.0 / 365.0;
    final days = math.max(0.04, (parsed.millisecondsSinceEpoch - nowMs) / 86400000.0);
    return days / 365.0;
  }

  /// #1 Kyle's Lambda (Delta p = lambda * signedFlow):
  /// Detects informed institutional flow punching through thin liquidity.
  static KylesLambdaSnapshot computeKylesLambda({
    required List<SessionOptionBar> optionBars,
    required List<OneMinEnrichedBar> spotBars,
  }) {
    final series = <({double o, double c, int v})>[];
    if (optionBars.length >= 12) {
      for (final b in optionBars) {
        if (b.open > 0 && b.close > 0 && b.barVolume > 0) {
          series.add((o: b.open, c: b.close, v: b.barVolume));
        }
      }
    } else {
      final spots = spotBars
          .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
          .toList()
        ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
      for (final b in spots) {
        if (b.open > 0 && b.close > 0) {
          series.add((o: b.open, c: b.close, v: math.max(100, b.intervalVolume)));
        }
      }
    }

    if (series.length < 12) return KylesLambdaSnapshot.empty;
    final win = series.length > 40 ? series.sublist(series.length - 40) : series;

    // Compute per-bar impact lambda_i = |ret_bps| / (vol / 1000)
    final lambdas = <double>[];
    double recentSignedVol = 0.0;
    double recentTotalVol = 0.0;

    for (int i = 0; i < win.length; i++) {
      final b = win[i];
      final retBps = ((b.c - b.o) / b.o) * 10000.0;
      final volK = math.max(0.1, b.v / 1000.0);
      lambdas.add(retBps.abs() / volK);
      if (i >= win.length - 5) {
        final sgn = b.c > b.o ? 1.0 : (b.c < b.o ? -1.0 : 0.0);
        recentSignedVol += sgn * b.v;
        recentTotalVol += b.v;
      }
    }

    final recentSlice = lambdas.sublist(lambdas.length - 5);
    final baseSlice = lambdas.sublist(0, lambdas.length - 5);
    final curLam = recentSlice.reduce((a, b) => a + b) / recentSlice.length;
    final sortedBase = List<double>.from(baseSlice)..sort();
    final baseLam = math.max(1e-4, sortedBase[sortedBase.length ~/ 2]);
    final ratio = curLam / baseLam;
    final flowBias = recentTotalVol > 0 ? (recentSignedVol / recentTotalVol) : 0.0;

    final String label;
    if (ratio >= 1.80 && flowBias >= 0.25) {
      label = 'INFORMED FLOW ↑';
    } else if (ratio >= 1.80 && flowBias <= -0.25) {
      label = 'INFORMED FLOW ↓';
    } else if (ratio >= 1.80) {
      label = 'THIN LIQUIDITY';
    } else {
      label = 'NORMAL DEPTH';
    }

    return KylesLambdaSnapshot(
      currentLambda: double.parse(curLam.toStringAsFixed(3)),
      baselineLambda: double.parse(baseLam.toStringAsFixed(3)),
      lambdaRatio: double.parse(ratio.toStringAsFixed(2)),
      signedFlowBias: double.parse(flowBias.toStringAsFixed(2)),
      regimeLabel: label,
    );
  }

  /// #2 Glosten-Milgrom Spread Expansion + Square-Root Law Pre-Trade Impact:
  /// Tracks rolling spread history per option contract and computes I(Q) = Y * sigma * sqrt(Q/V).
  PreTradeMicrostructureReport evaluateContractMicrostructure({
    required String token,
    required double ltp,
    required double currentSpreadPct,
    required int orderQty,
    required int lotSize,
    required int dailyVolume,
    double? annualizedIvPct,
  }) {
    if (ltp <= 0 || lotSize <= 0) return PreTradeMicrostructureReport.empty;

    double medianSp = currentSpreadPct > 0 ? currentSpreadPct : 0.25;
    if (token.isNotEmpty && currentSpreadPct > 0) {
      final hist = _spreadHistoryByToken.putIfAbsent(token, () => <double>[]);
      hist.add(currentSpreadPct);
      if (hist.length > 60) hist.removeAt(0);
      final sorted = List<double>.from(hist)..sort();
      medianSp = math.max(0.05, sorted[sorted.length ~/ 2]);
    }

    return computePreTradeMicrostructure(
      ltp: ltp,
      currentSpreadPct: currentSpreadPct,
      medianSpreadPct: medianSp,
      orderQty: orderQty,
      lotSize: lotSize,
      dailyVolume: dailyVolume,
      annualizedIvPct: annualizedIvPct ?? 16.0,
    );
  }

  /// Pure Glosten-Milgrom + Square-Root Law calculator (unit-tested).
  static PreTradeMicrostructureReport computePreTradeMicrostructure({
    required double ltp,
    required double currentSpreadPct,
    required double medianSpreadPct,
    required int orderQty,
    required int lotSize,
    required int dailyVolume,
    double annualizedIvPct = 16.0,
    double impactConstantY = 0.65,
  }) {
    if (ltp <= 0 || lotSize <= 0) return PreTradeMicrostructureReport.empty;

    final safeMed = math.max(0.05, medianSpreadPct);
    final gmRatio = currentSpreadPct > 0 ? (currentSpreadPct / safeMed) : 1.0;
    final wideAlert = (gmRatio >= 1.75 && currentSpreadPct >= 0.45) ||
        currentSpreadPct >= 0.90;

    // Daily option volatility proxy (~3.5x underlying daily sigma for ATM options)
    final dailyOptSigma =
        math.max(0.03, ((annualizedIvPct / 100.0) / math.sqrt(252.0)) * 3.5);
    final effDailyVol = math.max(lotSize * 20, dailyVolume).toDouble();
    final safeQty = math.max(lotSize, orderQty).toDouble();

    // Square-Root Law: I(Q) = Y * sigma_daily * sqrt(Q / V_daily)
    final impactFrac =
        (impactConstantY * dailyOptSigma * math.sqrt(safeQty / effDailyVol))
            .clamp(0.0, 0.25)
            .toDouble();
    final impactPct = impactFrac * 100.0;
    final impactPts = ltp * impactFrac;

    // Solve max Q where I(Q) <= 0.35% (0.0035): Q_max = V * (0.0035 / (Y * sigma))^2
    final denom = math.max(1e-5, impactConstantY * dailyOptSigma);
    final qMax = effDailyVol * math.pow(0.0035 / denom, 2);
    final maxLots = (qMax / lotSize).floor().clamp(1, 500).toInt();

    final String status;
    if (wideAlert) {
      status = 'WIDE SPREAD (GM RISK)';
    } else if (impactPct > 0.35) {
      status = 'THIN IMPACT';
    } else {
      status = 'CLEAN LIQUIDITY';
    }

    return PreTradeMicrostructureReport(
      currentSpreadPct: double.parse(currentSpreadPct.toStringAsFixed(2)),
      medianSpreadPct: double.parse(safeMed.toStringAsFixed(2)),
      adverseSelectionRatio: double.parse(gmRatio.toStringAsFixed(2)),
      isWideSpreadAlert: wideAlert,
      impactPtsPerLot: double.parse(impactPts.toStringAsFixed(2)),
      impactPctPerLot: double.parse(impactPct.toStringAsFixed(2)),
      maxSafeLots: maxLots,
      statusLabel: status,
    );
  }

  /// #3 Roll Model Effective Spread (s = 2 * sqrt(-Cov(dp_t, dp_{t-1}))):
  /// Estimates bid-ask spread % directly from candle closes when bid/ask history is absent.
  static double? computeRollEffectiveSpreadPct(List<double> closes) {
    if (closes.length < 6) return null;
    final dps = <double>[];
    for (int i = 1; i < closes.length; i++) {
      if (closes[i] > 0 && closes[i - 1] > 0) {
        dps.add(closes[i] - closes[i - 1]);
      }
    }
    if (dps.length < 4) return null;

    final n = dps.length - 1;
    double mean1 = 0.0, mean2 = 0.0;
    for (int i = 0; i < n; i++) {
      mean1 += dps[i];
      mean2 += dps[i + 1];
    }
    mean1 /= n;
    mean2 /= n;

    double cov = 0.0;
    for (int i = 0; i < n; i++) {
      cov += (dps[i] - mean1) * (dps[i + 1] - mean2);
    }
    cov /= math.max(1, n - 1);
    if (cov >= 0) return null; // Positive serial correlation (trending) -> fallback

    final spreadPts = 2.0 * math.sqrt(-cov);
    final refPx = closes.last;
    if (refPx <= 0) return null;
    return double.parse(
        ((spreadPts / refPx) * 100.0).clamp(0.08, 2.50).toDouble().toStringAsFixed(3));
  }

  /// BacktestEngine helper: uses recorded spread if present, else Roll Model on recent closes, else 0.25%.
  static double estimateBacktestSpreadPct({
    required double? recordedSpreadPct,
    required List<OneMinEnrichedBar> ownTimeline,
    required int fillIdx,
  }) {
    if (recordedSpreadPct != null && recordedSpreadPct > 0) {
      return recordedSpreadPct;
    }
    final start = math.max(0, fillIdx - 20);
    if (fillIdx - start >= 6) {
      final closes = <double>[
        for (int i = start; i <= fillIdx && i < ownTimeline.length; i++)
          ownTimeline[i].close,
      ];
      final roll = computeRollEffectiveSpreadPct(closes);
      if (roll != null && roll > 0) return roll;
    }
    return 0.25;
  }

  /// #4 Term Structure Carry (Weekly vs Current Monthly ATM IV).
  TermStructureSnapshot _computeLiveTermStructure({
    required UnderlyingIndex index,
    required double spot,
    required String weeklyExpiryIso,
    required double weeklyAtmIvPct,
    required int nowMs,
  }) {
    if (spot <= 0 || weeklyAtmIvPct <= 0) return TermStructureSnapshot.empty;
    final allExps = InstrumentMasterService.instance.getExpiriesForIndex(index);
    final monthlyExp =
        MonthlyInstitutionalTrackerEngine.resolveCurrentMonthlyExpiry(allExps) ?? '';
    if (monthlyExp.isEmpty || monthlyExp == weeklyExpiryIso) {
      return TermStructureSnapshot(
        weeklyAtmIvPct: weeklyAtmIvPct,
        monthlyAtmIvPct: weeklyAtmIvPct,
        slopePts: 0.0,
        weeklyExpiry: weeklyExpiryIso,
        monthlyExpiry: monthlyExp,
        regimeLabel: 'MONTHLY EXPIRY ACTIVE',
      );
    }

    final mPoints = OptionChainRecorder.instance.getLiveMonthlyChainPoints(
      index: index,
      monthlyExpiryIso: monthlyExp,
    );
    if (mPoints.isEmpty) {
      return TermStructureSnapshot(
        weeklyAtmIvPct: weeklyAtmIvPct,
        monthlyAtmIvPct: 0.0,
        slopePts: 0.0,
        weeklyExpiry: weeklyExpiryIso,
        monthlyExpiry: monthlyExp,
        regimeLabel: 'NO MONTHLY DATA',
      );
    }

    // Find monthly points closest to spot & compute Black-Scholes IV
    mPoints.sort((a, b) {
      final sa = (a['strike'] as num?)?.toDouble() ?? 0.0;
      final sb = (b['strike'] as num?)?.toDouble() ?? 0.0;
      return (sa - spot).abs().compareTo((sb - spot).abs());
    });
    final ivs = <double>[];
    for (final pt in mPoints.take(4)) {
      final st = (pt['strike'] as num?)?.toDouble() ?? 0.0;
      final ltp = (pt['ltp'] as num?)?.toDouble() ?? 0.0;
      final isCall = (pt['option_type'] ?? '').toString().toUpperCase() == 'CE';
      if (st <= 0 || ltp <= 0.5) continue;
      final g = OptionChainRecorder.computeOptionGreeks(
        spot: spot,
        strike: st,
        optionPrice: ltp,
        expiryIso: monthlyExp,
        isCall: isCall,
        nowMs: nowMs,
      );
      final ivVal = g?.iv; if (ivVal != null && ivVal > 1.0 && ivVal < 150.0) ivs.add(ivVal);
    }
    if (ivs.isEmpty) return TermStructureSnapshot.empty;

    final monthlyIv = ivs.reduce((a, b) => a + b) / ivs.length;
    return classifyTermStructure(
      weeklyAtmIvPct: weeklyAtmIvPct,
      monthlyAtmIvPct: monthlyIv,
      weeklyExpiry: weeklyExpiryIso,
      monthlyExpiry: monthlyExp,
    );
  }

  /// Pure Term Structure classifier (unit-tested).
  static TermStructureSnapshot classifyTermStructure({
    required double weeklyAtmIvPct,
    required double monthlyAtmIvPct,
    String weeklyExpiry = '',
    String monthlyExpiry = '',
  }) {
    if (weeklyAtmIvPct <= 0 || monthlyAtmIvPct <= 0) {
      return TermStructureSnapshot.empty;
    }
    final slope = monthlyAtmIvPct - weeklyAtmIvPct;
    final String label;
    if (slope <= -1.2) {
      label = 'BACKWARDATION (CRUSH RISK)';
    } else if (slope >= 0.8) {
      label = 'CONTANGO';
    } else {
      label = 'FLAT TERM';
    }
    return TermStructureSnapshot(
      weeklyAtmIvPct: double.parse(weeklyAtmIvPct.toStringAsFixed(2)),
      monthlyAtmIvPct: double.parse(monthlyAtmIvPct.toStringAsFixed(2)),
      slopePts: double.parse(slope.toStringAsFixed(2)),
      weeklyExpiry: weeklyExpiry,
      monthlyExpiry: monthlyExpiry,
      regimeLabel: label,
    );
  }

  /// #5 Variance-Targeted GARCH(1,1) Forward Volatility Forecast:
  /// sigma_t^2 = omega + alpha * r_{t-1}^2 + beta * sigma_{t-1}^2
  static GarchForecastSnapshot computeGarch11Forecast({
    required List<OneMinEnrichedBar> spotBars,
    required double atmIvPct,
    double alpha = 0.09,
    double beta = 0.87,
  }) {
    final spots = spotBars
        .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
        .toList()
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    if (spots.length < 15) return GarchForecastSnapshot.empty;

    final win = spots.length > 180 ? spots.sublist(spots.length - 180) : spots;
    final rets = <double>[];
    for (int i = 1; i < win.length; i++) {
      final dt = win[i].timestampMs - win[i - 1].timestampMs;
      if (dt <= 0 || dt > 180000) continue;
      rets.add(math.log(win[i].close / win[i - 1].close));
    }
    if (rets.length < 12) return GarchForecastSnapshot.empty;

    final meanR = rets.reduce((a, b) => a + b) / rets.length;
    double longRunVar = 0.0;
    for (final r in rets) {
      final d = r - meanR;
      longRunVar += d * d;
    }
    longRunVar = math.max(1e-11, longRunVar / (rets.length - 1));

    final a = alpha.clamp(0.02, 0.25).toDouble();
    final b = beta.clamp(0.60, 0.95).toDouble();
    final persist = math.min(0.985, a + b);
    final omega = (1.0 - persist) * longRunVar;

    double h = longRunVar;
    for (final r in rets) {
      final eps = r - meanR;
      h = omega + (a * eps * eps) + (b * h);
    }
    // 1-step + 15-min multi-step blended forward variance
    final hNext = omega + persist * h;
    final forecastAnnualPct = math.sqrt(hNext * 94500.0) * 100.0;

    final ivEff = atmIvPct > 0.5 ? atmIvPct : 14.0;
    final ratio = forecastAnnualPct / ivEff;

    final String label;
    if (ratio >= 1.12) {
      label = 'VOL EXPANDING +';
    } else if (ratio <= 0.85) {
      label = 'IV OVERPRICED';
    } else {
      label = 'VOL FAIR';
    }

    return GarchForecastSnapshot(
      forecastVolPct: double.parse(forecastAnnualPct.toStringAsFixed(2)),
      impliedVolPct: double.parse(ivEff.toStringAsFixed(2)),
      edgeRatio: double.parse(ratio.toStringAsFixed(2)),
      returnsUsed: rets.length,
      regimeLabel: label,
    );
  }

  /// #6 Model-Free Fair Vol / Local VIX (Variance Swap Static Replication):
  /// K_var = (2 * exp(rT) / T) * sum( (dK_i / K_i^2) * Q(K_i) ) - (1/T)*(F/K0 - 1)^2
  static LocalVixVarianceSnapshot computeModelFreeFairVol({
    required double spot,
    required double timeToExpiryYears,
    required List<StrikeRowSnapshot> chainRows,
    required double atmIvPct,
    double riskFreeRate = QuantEdgeAnalyticsEngine.indiaRiskFreeRate,
  }) {
    if (spot <= 0 || timeToExpiryYears <= 0 || chainRows.length < 3) {
      return LocalVixVarianceSnapshot.empty;
    }

    final sorted = List<StrikeRowSnapshot>.from(chainRows)
      ..sort((a, b) => a.strike.compareTo(b.strike));

    // Estimate forward F from ATM Put-Call Parity when available, else F = S * exp(rT)
    final erT = math.exp(riskFreeRate * timeToExpiryYears);
    double forward = spot * erT;
    StrikeRowSnapshot? atmRow;
    double bestAbsDiff = 1e18;
    for (final r in sorted) {
      final d = (r.strike - spot).abs();
      if (d < bestAbsDiff && r.ceLtp > 0.5 && r.peLtp > 0.5) {
        bestAbsDiff = d;
        atmRow = r;
      }
    }
    if (atmRow != null) {
      forward = atmRow.strike + (atmRow.ceLtp - atmRow.peLtp) * erT;
    }

    // K0 = highest strike <= forward
    double k0 = sorted.first.strike.toDouble();
    for (final r in sorted) {
      if (r.strike <= forward) k0 = r.strike.toDouble();
    }

    double sumContrib = 0.0;
    int used = 0;
    for (int i = 0; i < sorted.length; i++) {
      final r = sorted[i];
      final k = r.strike.toDouble();
      if (k <= 0) continue;

      final double dk;
      if (i == 0) {
        dk = (sorted[1].strike - sorted[0].strike).abs().toDouble();
      } else if (i == sorted.length - 1) {
        dk = (sorted[i].strike - sorted[i - 1].strike).abs().toDouble();
      } else {
        dk = (sorted[i + 1].strike - sorted[i - 1].strike).abs() * 0.5;
      }
      if (dk <= 0) continue;

      double q = 0.0;
      if (k < k0) {
        q = r.peLtp;
      } else if (k > k0) {
        q = r.ceLtp;
      } else {
        q = (r.ceLtp > 0 && r.peLtp > 0)
            ? 0.5 * (r.ceLtp + r.peLtp)
            : math.max(r.ceLtp, r.peLtp);
      }
      if (q <= 0.10) continue;

      sumContrib += (dk / (k * k)) * q;
      used++;
    }

    if (used < 3) return LocalVixVarianceSnapshot.empty;

    final rawVar = ((2.0 * erT / timeToExpiryYears) * sumContrib) -
        ((1.0 / timeToExpiryYears) * math.pow((forward / k0) - 1.0, 2));
    if (rawVar <= 1e-6 || !rawVar.isFinite) {
      return LocalVixVarianceSnapshot.empty;
    }

    final fairVolPct = (math.sqrt(rawVar) * 100.0).clamp(1.0, 150.0).toDouble();
    final lift = atmIvPct > 0 ? (fairVolPct - atmIvPct) : 0.0;

    return LocalVixVarianceSnapshot(
      fairVolPct: double.parse(fairVolPct.toStringAsFixed(2)),
      atmIvPct: double.parse(atmIvPct.toStringAsFixed(2)),
      skewLiftPts: double.parse(lift.toStringAsFixed(2)),
      strikesUsed: used,
      statusLabel: lift >= 1.0 ? 'SKEW LIFT +' : 'FAIR VOL OK',
    );
  }

  /// #7 Bonus: Ornstein-Uhlenbeck Half-Life on Spot-vs-Session-VWAP residuals:
  /// Fits AR(1) phi -> theta = -ln(phi) -> half-life = ln(2) / theta (in minutes).
  static OuRegimeSnapshot computeOuHalfLifeFromSpot({
    required List<OneMinEnrichedBar> spotBars,
  }) {
    final spots = spotBars
        .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
        .toList()
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    if (spots.length < 18) return OuRegimeSnapshot.empty;

    // Take latest session bars (up to 90 minutes)
    final win = spots.length > 90 ? spots.sublist(spots.length - 90) : spots;

    // Build running session VWAP and residual spread s_t = close_t - vwap_t
    double cumPv = 0.0;
    double cumVol = 0.0;
    final spread = <double>[];
    for (final b in win) {
      final v = math.max(1, b.intervalVolume).toDouble();
      final tp = (b.high + b.low + b.close) / 3.0;
      cumPv += tp * v;
      cumVol += v;
      final vwap = cumPv / cumVol;
      spread.add(b.close - vwap);
    }

    // AR(1) OLS slope phi: s_t = c + phi * s_{t-1}
    final n = spread.length - 1;
    double mx = 0.0, my = 0.0;
    for (int i = 0; i < n; i++) {
      mx += spread[i];
      my += spread[i + 1];
    }
    mx /= n;
    my /= n;

    double num = 0.0, den = 0.0;
    for (int i = 0; i < n; i++) {
      final dx = spread[i] - mx;
      num += dx * (spread[i + 1] - my);
      den += dx * dx;
    }
    if (den <= 1e-9) return OuRegimeSnapshot.empty;

    final phi = (num / den).clamp(0.05, 1.05).toDouble();
    final sd = math.sqrt(math.max(1e-9, den / math.max(1, n - 1)));
    final zNow = ((spread.last - mx) / sd).clamp(-5.0, 5.0).toDouble();

    final double halfLife;
    final String label;
    if (phi >= 0.985) {
      halfLife = 99.0; // Non-mean-reverting / persistent trend!
      label = 'TREND PERSISTENT';
    } else {
      final theta = -math.log(phi);
      halfLife = (math.log(2.0) / math.max(1e-4, theta)).clamp(0.5, 99.0).toDouble();
      if (halfLife <= 12.0) {
        label = 'CHOP / MEAN-REVERT';
      } else if (halfLife >= 25.0) {
        label = 'TREND PERSISTENT';
      } else {
        label = 'BALANCED';
      }
    }

    return OuRegimeSnapshot(
      phi: double.parse(phi.toStringAsFixed(3)),
      halfLifeMinutes: double.parse(halfLife.toStringAsFixed(1)),
      spotVsVwapZ: double.parse(zNow.toStringAsFixed(2)),
      regimeLabel: label,
    );
  }

  /// #8 Bonus: NIFTY 50 vs BANK NIFTY Intraday Log-Spread Z-Score (OLS hedge ratio beta).
  static IndexPairZScoreSnapshot computeNiftyBnfZScore({
    required List<OneMinEnrichedBar> niftySpotBars,
    required List<OneMinEnrichedBar> bankNiftySpotBars,
  }) {
    final nMap = <int, double>{};
    for (final b in niftySpotBars) {
      if (b.close > 0) nMap[(b.timestampMs ~/ 60000) * 60000] = math.log(b.close);
    }
    final bMap = <int, double>{};
    for (final b in bankNiftySpotBars) {
      if (b.close > 0) bMap[(b.timestampMs ~/ 60000) * 60000] = math.log(b.close);
    }

    final commonTs = nMap.keys.where((k) => bMap.containsKey(k)).toList()..sort();
    if (commonTs.length < 15) return IndexPairZScoreSnapshot.empty;

    final xs = [for (final t in commonTs) bMap[t]!]; // BANKNIFTY log price
    final ys = [for (final t in commonTs) nMap[t]!]; // NIFTY log price
    final n = xs.length;
    final mx = xs.reduce((a, b) => a + b) / n;
    final my = ys.reduce((a, b) => a + b) / n;

    double cov = 0.0, varX = 0.0;
    for (int i = 0; i < n; i++) {
      final dx = xs[i] - mx;
      cov += dx * (ys[i] - my);
      varX += dx * dx;
    }
    final beta = varX > 1e-12 ? (cov / varX).clamp(0.2, 3.0).toDouble() : 1.0;
    final alpha = my - beta * mx;

    final resids = [for (int i = 0; i < n; i++) ys[i] - (alpha + beta * xs[i])];
    final mR = resids.reduce((a, b) => a + b) / n;
    double varR = 0.0;
    for (final r in resids) {
      final d = r - mR;
      varR += d * d;
    }
    final sdR = math.sqrt(math.max(1e-12, varR / math.max(1, n - 1)));
    final z = ((resids.last - mR) / sdR).clamp(-5.0, 5.0).toDouble();

    final String label;
    if (z >= 1.5) {
      label = 'NIFTY LEAD (+Z)';
    } else if (z <= -1.5) {
      label = 'BNF LEAD (-Z)';
    } else {
      label = 'SYNCED';
    }

    return IndexPairZScoreSnapshot(
      zScore: double.parse(z.toStringAsFixed(2)),
      hedgeBeta: double.parse(beta.toStringAsFixed(2)),
      barsAligned: n,
      regimeLabel: label,
    );
  }
}
