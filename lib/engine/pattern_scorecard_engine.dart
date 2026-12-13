import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/forever_db.dart';
import 'microstructure_vol_engine.dart';
import 'pre_spike_institutional_engine.dart';
import 'quant_edge_analytics_engine.dart';

class CandleGeometryVector {
  final double bodyShare; // |C - O| / (H - L)
  final double upperWickShare; // (H - max(O,C)) / (H - L)
  final double lowerWickShare; // (min(O,C) - L) / (H - L)
  final double rangePts;
  final bool isBullishBody;

  const CandleGeometryVector({
    required this.bodyShare,
    required this.upperWickShare,
    required this.lowerWickShare,
    required this.rangePts,
    required this.isBullishBody,
  });
}

class DetectedSpotPatternEvent {
  final String patternName;
  final int expectedDir; // +1 bullish, -1 bearish
  final String timeframe;
  final int eventTsMs;
  final double entryPrice;
  final CandleGeometryVector geometry;
  final double rangeMultiple;

  const DetectedSpotPatternEvent({
    required this.patternName,
    required this.expectedDir,
    required this.timeframe,
    required this.eventTsMs,
    required this.entryPrice,
    required this.geometry,
    required this.rangeMultiple,
  });
}

class PatternCategoryStats {
  final String sourceType; // 'SPOT_ANOMALY' | 'PRE_SPIKE' | 'INST_FOOTPRINT'
  final String patternName;
  final int totalLogged;
  final int scored5m;
  final double hitRate5mPct;
  final double avgRaw5mPct;
  final double avgNet5mPct;
  final double edgeVsBaseline5mPct;
  final int scored15m;
  final double hitRate15mPct;
  final double avgNet15mPct;
  final double edgeVsBaseline15mPct;
  final String verdictLabel; // 'PROVEN EDGE' | 'MIXED / NOISE' | 'NEGATIVE EDGE' | 'WARMING (<8)'

  const PatternCategoryStats({
    required this.sourceType,
    required this.patternName,
    required this.totalLogged,
    required this.scored5m,
    required this.hitRate5mPct,
    required this.avgRaw5mPct,
    required this.avgNet5mPct,
    required this.edgeVsBaseline5mPct,
    required this.scored15m,
    required this.hitRate15mPct,
    required this.avgNet15mPct,
    required this.edgeVsBaseline15mPct,
    required this.verdictLabel,
  });
}

class PatternScorecardSummary {
  final int totalEvents;
  final int scored5mTotal;
  final int scored15mTotal;
  final double overallHitRate5mPct;
  final double overallHitRate15mPct;
  final double avgNet5mPct;
  final double avgEdgeVsBaseline5mPct;
  final List<PatternCategoryStats> categories;
  final String bestPatternLabel;

  const PatternScorecardSummary({
    required this.totalEvents,
    required this.scored5mTotal,
    required this.scored15mTotal,
    required this.overallHitRate5mPct,
    required this.overallHitRate15mPct,
    required this.avgNet5mPct,
    required this.avgEdgeVsBaseline5mPct,
    required this.categories,
    required this.bestPatternLabel,
  });

  static const empty = PatternScorecardSummary(
    totalEvents: 0,
    scored5mTotal: 0,
    scored15mTotal: 0,
    overallHitRate5mPct: 0.0,
    overallHitRate15mPct: 0.0,
    avgNet5mPct: 0.0,
    avgEdgeVsBaseline5mPct: 0.0,
    categories: [],
    bestPatternLabel: 'Collecting forward returns...',
  );
}

/// Strict No-Lookahead Anomaly, Pre-Spike & Institutional Forward-Return Scorecard Engine (Step 17):
/// - Normalizes every candle into [Body Share, Upper Wick Share, Lower Wick Share] geometry
/// - Persists detected Spot Anomalies, Pre-Spike Ignitions & Institutional Footprints to SQLite
/// - Evaluates strict 5m & 15m forward returns vs unconditional session baseline AFTER transaction costs
/// - Separates genuinely profitable patterns ('PROVEN EDGE') from noisy patterns ('NEGATIVE EDGE')
class PatternScorecardEngine {
  static final PatternScorecardEngine instance = PatternScorecardEngine._();
  PatternScorecardEngine._();

  // Conservative round-trip friction assumptions:
  // - Spot-based directional options equivalent (approx delta-scaled spread+charges) = 0.03% spot move
  // - Option premium round-trip (Roll spread + brokerage + STT + GST) = 0.65% of premium
  static const double spotFrictionCostPct = 0.03;
  static const double optionFrictionCostPct = 0.65;

  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);
  final Map<UnderlyingIndex, int> _lastRunMsByIndex = {};
  PatternScorecardSummary cachedAllSummary = PatternScorecardSummary.empty;
  bool _busy = false;

  bool get isBusy => _busy;

  /// Normalizes OHLC into [bodyShare, upperWickShare, lowerWickShare] summing to 1.0.
  static CandleGeometryVector computeCandleGeometry({
    required double open,
    required double high,
    required double low,
    required double close,
  }) {
    final range = math.max(0.0, high - low);
    if (range <= 1e-6) {
      return const CandleGeometryVector(
        bodyShare: 0.0,
        upperWickShare: 0.0,
        lowerWickShare: 0.0,
        rangePts: 0.0,
        isBullishBody: true,
      );
    }
    final topBody = math.max(open, close);
    final botBody = math.min(open, close);
    final body = ((close - open).abs() / range).clamp(0.0, 1.0).toDouble();
    final uw = ((high - topBody) / range).clamp(0.0, 1.0).toDouble();
    final lw = ((botBody - low) / range).clamp(0.0, 1.0).toDouble();
    return CandleGeometryVector(
      bodyShare: double.parse(body.toStringAsFixed(3)),
      upperWickShare: double.parse(uw.toStringAsFixed(3)),
      lowerWickShare: double.parse(lw.toStringAsFixed(3)),
      rangePts: double.parse(range.toStringAsFixed(2)),
      isBullishBody: close >= open,
    );
  }

  /// Pure non-repainting Spot Candle Geometry Anomaly Detector (runs identically on live & historical bars).
  static DetectedSpotPatternEvent? classifySpotBarAt({
    required List<OneMinEnrichedBar> sortedSpotBars,
    required int idx,
    String timeframe = '1m',
  }) {
    if (idx < 15 || idx >= sortedSpotBars.length) return null;
    final b = sortedSpotBars[idx];
    if (b.open <= 0 || b.close <= 0 || b.high <= b.low) return null;

    double avgRange = 0.0;
    double prevHigh12 = -1e18;
    double prevLow12 = 1e18;
    for (int k = idx - 15; k < idx; k++) {
      final pb = sortedSpotBars[k];
      avgRange += math.max(0.05, pb.high - pb.low);
      if (k >= idx - 12) {
        if (pb.high > prevHigh12) prevHigh12 = pb.high;
        if (pb.low < prevLow12) prevLow12 = pb.low;
      }
    }
    avgRange /= 15.0;
    if (avgRange <= 1e-4) return null;

    final geom = computeCandleGeometry(
      open: b.open,
      high: b.high,
      low: b.low,
      close: b.close,
    );
    final rangeMult = geom.rangePts / avgRange;
    if (rangeMult < 1.25) return null; // Ignore quiet micro-noise candles

    final prev5Ret = sortedSpotBars[idx - 5].close > 0
        ? (b.open - sortedSpotBars[idx - 5].close) / sortedSpotBars[idx - 5].close
        : 0.0;

    // 1. Liquidity Sweep / Failed Breakout above 12-bar high (upper wick rejection)
    if (b.high > prevHigh12 && b.close < prevHigh12 && geom.upperWickShare >= 0.45) {
      return DetectedSpotPatternEvent(
        patternName: geom.upperWickShare >= 0.58 ? 'LIQUIDITY_SWEEP_UP' : 'FAILED_BREAKOUT',
        expectedDir: -1,
        timeframe: timeframe,
        eventTsMs: b.timestampMs,
        entryPrice: b.close,
        geometry: geom,
        rangeMultiple: double.parse(rangeMult.toStringAsFixed(2)),
      );
    }

    // 2. Liquidity Sweep / Failed Breakdown below 12-bar low (lower wick rejection)
    if (b.low < prevLow12 && b.close > prevLow12 && geom.lowerWickShare >= 0.45) {
      return DetectedSpotPatternEvent(
        patternName: geom.lowerWickShare >= 0.58 ? 'LIQUIDITY_SWEEP_DN' : 'FAILED_BREAKDOWN',
        expectedDir: 1,
        timeframe: timeframe,
        eventTsMs: b.timestampMs,
        entryPrice: b.close,
        geometry: geom,
        rangeMultiple: double.parse(rangeMult.toStringAsFixed(2)),
      );
    }

    // 3. Heavy Upper-Wick Bearish Absorption (>= 55% upper wick)
    if (geom.upperWickShare >= 0.55 && geom.bodyShare <= 0.38) {
      return DetectedSpotPatternEvent(
        patternName: prev5Ret > 0.0008 ? 'BEARISH_ABSORPTION' : 'BEARISH_REJECTION',
        expectedDir: -1,
        timeframe: timeframe,
        eventTsMs: b.timestampMs,
        entryPrice: b.close,
        geometry: geom,
        rangeMultiple: double.parse(rangeMult.toStringAsFixed(2)),
      );
    }

    // 4. Heavy Lower-Wick Bullish Absorption / Rejection (>= 55% lower wick)
    if (geom.lowerWickShare >= 0.55 && geom.bodyShare <= 0.38) {
      return DetectedSpotPatternEvent(
        patternName: prev5Ret < -0.0008 ? 'BULLISH_ABSORPTION' : 'BULLISH_REJECTION',
        expectedDir: 1,
        timeframe: timeframe,
        eventTsMs: b.timestampMs,
        entryPrice: b.close,
        geometry: geom,
        rangeMultiple: double.parse(rangeMult.toStringAsFixed(2)),
      );
    }

    // 5. Climax / Momentum Exhaustion (huge >= 2.2x range bar after extended trend)
    if (rangeMult >= 2.20 && geom.bodyShare >= 0.65) {
      if (geom.isBullishBody && prev5Ret > 0.0018) {
        return DetectedSpotPatternEvent(
          patternName: 'BULLISH_EXHAUSTION',
          expectedDir: -1, // Reversal watch
          timeframe: timeframe,
          eventTsMs: b.timestampMs,
          entryPrice: b.close,
          geometry: geom,
          rangeMultiple: double.parse(rangeMult.toStringAsFixed(2)),
        );
      }
      if (!geom.isBullishBody && prev5Ret < -0.0018) {
        return DetectedSpotPatternEvent(
          patternName: 'BEARISH_EXHAUSTION',
          expectedDir: 1, // Reversal watch
          timeframe: timeframe,
          eventTsMs: b.timestampMs,
          entryPrice: b.close,
          geometry: geom,
          rangeMultiple: double.parse(rangeMult.toStringAsFixed(2)),
        );
      }
    }

    return null;
  }

  /// Computes unconditional baseline mean directional forward return % over [bars] for horizon [horizonBars].
  static double computeUnconditionalBaselinePct({
    required List<OneMinEnrichedBar> sortedBars,
    required int horizonBars,
    required int expectedDir,
  }) {
    if (sortedBars.length <= horizonBars + 2 || expectedDir == 0) return 0.0;
    double sum = 0.0;
    int cnt = 0;
    for (int i = 0; i + horizonBars < sortedBars.length; i++) {
      final a = sortedBars[i];
      final b = sortedBars[i + horizonBars];
      if (a.close <= 0 || b.close <= 0) continue;
      // Ignore overnight session jumps
      if ((b.timestampMs - a.timestampMs) > (horizonBars * 60000 + 300000)) continue;
      final rawPct = ((b.close - a.close) / a.close) * 100.0;
      sum += expectedDir * rawPct;
      cnt++;
    }
    return cnt > 0 ? double.parse((sum / cnt).toStringAsFixed(4)) : 0.0;
  }

  /// Pure scorer for a single forward horizon (unit-tested).
  static ({double rawPct, double netPct, int hit}) scoreForwardHorizon({
    required double entryPrice,
    required double forwardPrice,
    required int expectedDir,
    required bool isOptionPremium,
  }) {
    if (entryPrice <= 0 || forwardPrice <= 0) {
      return (rawPct: 0.0, netPct: 0.0, hit: 0);
    }
    final signedDir = isOptionPremium ? (expectedDir == -1 ? -1 : 1) : (expectedDir == 0 ? 1 : expectedDir);
    final raw = signedDir * ((forwardPrice - entryPrice) / entryPrice) * 100.0;
    final cost = isOptionPremium ? optionFrictionCostPct : spotFrictionCostPct;
    final net = raw - cost;
    return (
      rawPct: double.parse(raw.toStringAsFixed(3)),
      netPct: double.parse(net.toStringAsFixed(3)),
      hit: net > 0.0 ? 1 : 0,
    );
  }

  /// Pure aggregator building per-pattern forward-return statistics & honest edge verdicts.
  static PatternScorecardSummary summarizeRows(List<DbRow> rows) {
    if (rows.isEmpty) return PatternScorecardSummary.empty;

    final grouped = <String, List<DbRow>>{};
    int tot5 = 0, hits5 = 0, tot15 = 0, hits15 = 0;
    double sumNet5 = 0.0, sumEdge5 = 0.0;

    for (final r in rows) {
      final src = (r['source_type'] ?? 'SPOT_ANOMALY').toString();
      final pat = (r['pattern_name'] ?? 'UNKNOWN').toString();
      grouped.putIfAbsent('$src|$pat', () => <DbRow>[]).add(r);

      if (r['fwd_5m_hit'] != null) {
        tot5++;
        if (((r['fwd_5m_hit'] as num?)?.toInt() ?? 0) == 1) hits5++;
        final net5 = (r['fwd_5m_net_pct'] as num?)?.toDouble() ?? 0.0;
        final raw5 = (r['fwd_5m_ret_pct'] as num?)?.toDouble() ?? 0.0;
        final base5 = (r['fwd_5m_baseline_pct'] as num?)?.toDouble() ?? 0.0;
        sumNet5 += net5;
        sumEdge5 += (raw5 - base5);
      }
      if (r['fwd_15m_hit'] != null) {
        tot15++;
        if (((r['fwd_15m_hit'] as num?)?.toInt() ?? 0) == 1) hits15++;
      }
    }

    final cats = <PatternCategoryStats>[];
    for (final entry in grouped.entries) {
      final list = entry.value;
      final parts = entry.key.split('|');
      final src = parts.first;
      final pat = parts.length > 1 ? parts[1] : parts.first;

      int s5 = 0, h5 = 0, s15 = 0, h15 = 0;
      double r5Sum = 0.0, n5Sum = 0.0, e5Sum = 0.0;
      double n15Sum = 0.0, e15Sum = 0.0;

      for (final r in list) {
        if (r['fwd_5m_hit'] != null) {
          s5++;
          if (((r['fwd_5m_hit'] as num?)?.toInt() ?? 0) == 1) h5++;
          final raw = (r['fwd_5m_ret_pct'] as num?)?.toDouble() ?? 0.0;
          final net = (r['fwd_5m_net_pct'] as num?)?.toDouble() ?? 0.0;
          final base = (r['fwd_5m_baseline_pct'] as num?)?.toDouble() ?? 0.0;
          r5Sum += raw;
          n5Sum += net;
          e5Sum += (raw - base);
        }
        if (r['fwd_15m_hit'] != null) {
          s15++;
          if (((r['fwd_15m_hit'] as num?)?.toInt() ?? 0) == 1) h15++;
          final raw15 = (r['fwd_15m_ret_pct'] as num?)?.toDouble() ?? 0.0;
          final net15 = (r['fwd_15m_net_pct'] as num?)?.toDouble() ?? 0.0;
          final base15 = (r['fwd_15m_baseline_pct'] as num?)?.toDouble() ?? 0.0;
          n15Sum += net15;
          e15Sum += (raw15 - base15);
        }
      }

      final hr5 = s5 > 0 ? (h5 / s5) * 100.0 : 0.0;
      final avgRaw5 = s5 > 0 ? (r5Sum / s5) : 0.0;
      final avgNet5 = s5 > 0 ? (n5Sum / s5) : 0.0;
      final avgEdge5 = s5 > 0 ? (e5Sum / s5) : 0.0;
      final hr15 = s15 > 0 ? (h15 / s15) * 100.0 : 0.0;
      final avgNet15 = s15 > 0 ? (n15Sum / s15) : 0.0;
      final avgEdge15 = s15 > 0 ? (e15Sum / s15) : 0.0;

      final String verdict;
      if (s5 < 8) {
        verdict = 'WARMING (<8)';
      } else if (avgNet5 > 0.0 && avgEdge5 > 0.0 && hr5 >= 52.0) {
        verdict = 'PROVEN EDGE';
      } else if (avgNet5 < -0.02 || hr5 < 42.0) {
        verdict = 'NEGATIVE EDGE';
      } else {
        verdict = 'MIXED / NOISE';
      }

      cats.add(PatternCategoryStats(
        sourceType: src,
        patternName: pat,
        totalLogged: list.length,
        scored5m: s5,
        hitRate5mPct: double.parse(hr5.toStringAsFixed(1)),
        avgRaw5mPct: double.parse(avgRaw5.toStringAsFixed(3)),
        avgNet5mPct: double.parse(avgNet5.toStringAsFixed(3)),
        edgeVsBaseline5mPct: double.parse(avgEdge5.toStringAsFixed(3)),
        scored15m: s15,
        hitRate15mPct: double.parse(hr15.toStringAsFixed(1)),
        avgNet15mPct: double.parse(avgNet15.toStringAsFixed(3)),
        edgeVsBaseline15mPct: double.parse(avgEdge15.toStringAsFixed(3)),
        verdictLabel: verdict,
      ));
    }

    cats.sort((a, b) {
      final vCmp = b.avgNet5mPct.compareTo(a.avgNet5mPct);
      if (vCmp != 0) return vCmp;
      return b.scored5m.compareTo(a.scored5m);
    });

    final best = cats.where((c) => c.scored5m >= 3).isNotEmpty
        ? cats.firstWhere((c) => c.scored5m >= 3)
        : cats.first;

    return PatternScorecardSummary(
      totalEvents: rows.length,
      scored5mTotal: tot5,
      scored15mTotal: tot15,
      overallHitRate5mPct: tot5 > 0 ? double.parse(((hits5 / tot5) * 100.0).toStringAsFixed(1)) : 0.0,
      overallHitRate15mPct: tot15 > 0 ? double.parse(((hits15 / tot15) * 100.0).toStringAsFixed(1)) : 0.0,
      avgNet5mPct: tot5 > 0 ? double.parse((sumNet5 / tot5).toStringAsFixed(3)) : 0.0,
      avgEdgeVsBaseline5mPct: tot5 > 0 ? double.parse((sumEdge5 / tot5).toStringAsFixed(3)) : 0.0,
      categories: cats,
      bestPatternLabel:
          '${best.patternName} (5m ${best.hitRate5mPct.toStringAsFixed(0)}% | Net ${best.avgNet5mPct >= 0 ? "+" : ""}${best.avgNet5mPct.toStringAsFixed(2)}%)',
    );
  }

  /// Live sync hook (throttled per index every 25s):
  /// 1) Logs newly closed Spot Candle Geometry Anomalies, Pre-Spike Ignitions & Institutional Footprints
  /// 2) Scores all pending 5m & 15m forward outcomes from SQLite without lookahead
  Future<void> processLiveAndScore({
    required UnderlyingIndex index,
    required List<OneMinEnrichedBar> spotBars,
    bool force = false,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final prev = _lastRunMsByIndex[index] ?? 0;
    if (!force && (nowMs - prev) < 25000) return;
    _lastRunMsByIndex[index] = nowMs;

    try {
      final micro = MicrostructureVolEngine.instance.latestFor(index);
      final quant = QuantEdgeAnalyticsEngine.instance.latestFor(index);
      final ctxNote =
          'λ${micro.kylesLambda.lambdaRatio.toStringAsFixed(1)}x • RV/IV ${quant.gammaTheta.rvIvRatio.toStringAsFixed(2)} • OU ${micro.ouRegime.halfLifeMinutes.toStringAsFixed(0)}m';

      final toInsert = <DbRow>[];

      // A. Check latest closed Spot 1m bars for normalized candle geometry anomalies
      final sortedSpot = spotBars
          .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
          .toList()
        ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

      if (sortedSpot.length >= 17) {
        final startCheck = math.max(15, sortedSpot.length - 4);
        for (int i = startCheck; i < sortedSpot.length - 1; i++) {
          final det = classifySpotBarAt(
            sortedSpotBars: sortedSpot,
            idx: i,
            timeframe: '1m',
          );
          if (det == null) continue;
          toInsert.add({
            'event_key': 'ANOM|${index.label}|1m|${det.eventTsMs}',
            'source_type': 'SPOT_ANOMALY',
            'pattern_name': det.patternName,
            'expected_dir': det.expectedDir,
            'index_name': index.label,
            'contract_id': 'SPOT_${index.dhanSymbol}',
            'strike': 0,
            'option_type': 'SPOT',
            'timeframe': '1m',
            'event_ts_ms': det.eventTsMs,
            'entry_price': det.entryPrice,
            'body_share': det.geometry.bodyShare,
            'upper_wick_share': det.geometry.upperWickShare,
            'lower_wick_share': det.geometry.lowerWickShare,
            'context_score': det.rangeMultiple,
            'context_note': ctxNote,
          });
        }
      }

      // B. Log active Pre-Spike Ignition alerts
      final spikes = PreSpikeInstitutionalEngine.instance
          .preSpikesForIndex(index.label)
          .take(8)
          .toList();
      for (final s in spikes) {
        if (s.closePrem <= 0 || s.minuteBucketMs <= 0) continue;
        final isCe = s.optionType.toUpperCase() == 'CE';
        toInsert.add({
          'event_key': 'PRESPIKE|${s.contractId}|${s.minuteBucketMs}',
          'source_type': 'PRE_SPIKE',
          'pattern_name': isCe ? 'PRE_SPIKE_CE' : 'PRE_SPIKE_PE',
          'expected_dir': 1, // Option buyer long premium
          'index_name': index.label,
          'contract_id': s.contractId,
          'strike': s.strike,
          'option_type': isCe ? 'CE' : 'PE',
          'timeframe': '1m',
          'event_ts_ms': s.minuteBucketMs,
          'entry_price': s.closePrem,
          'body_share': 0.0,
          'upper_wick_share': 0.0,
          'lower_wick_share': 0.0,
          'context_score': s.ignitionScore,
          'context_note': 'Vol ${s.volRatio.toStringAsFixed(1)}x • ΔIV ${s.deltaIv >= 0 ? "+" : ""}${s.deltaIv.toStringAsFixed(1)}% • $ctxNote',
        });
      }

      // C. Log active Institutional Price-Point Footprints
      final prints = PreSpikeInstitutionalEngine.instance
          .footprintsForIndex(index.label)
          .take(8)
          .toList();
      for (final f in prints) {
        if (f.priceLevel <= 0 || f.minuteBucketMs <= 0) continue;
        final isBullPrem = f.type == InstitutionalFootprintType.instLong ||
            f.type == InstitutionalFootprintType.shortCovering;
        final pName = f.type == InstitutionalFootprintType.instLong
            ? 'INST_LONG'
            : (f.type == InstitutionalFootprintType.shortCovering
                ? 'SHORT_COVERING'
                : (f.type == InstitutionalFootprintType.instShort
                    ? 'INST_SHORT'
                    : 'LONG_UNWINDING'));
        toInsert.add({
          'event_key': 'INST|${f.contractId}|${f.minuteBucketMs}|$pName',
          'source_type': 'INST_FOOTPRINT',
          'pattern_name': pName,
          'expected_dir': isBullPrem ? 1 : -1,
          'index_name': index.label,
          'contract_id': f.contractId,
          'strike': f.strike,
          'option_type': f.optionType,
          'timeframe': '1m',
          'event_ts_ms': f.minuteBucketMs,
          'entry_price': f.priceLevel,
          'body_share': 0.0,
          'upper_wick_share': 0.0,
          'lower_wick_share': 0.0,
          'context_score': f.volRatio,
          'context_note': '${f.oiDelta >= 0 ? "+" : ""}${f.oiDelta} OI • $ctxNote',
        });
      }

      if (toInsert.isNotEmpty) {
        await ForeverDatabase.instance.insertPatternForwardEventsIfMissing(toInsert);
      }

      // D. Score all matured pending 5m & 15m events against real closed bars in SQLite
      await _scorePendingEvents(index: index, recentSpotBars: sortedSpot);
      await refreshCachedSummary();
    } catch (_err, _st) {
      AppErrorLogger.record('pattern_scorecard_engine', _err, _st);
    }
  }

  /// Scans stored historical SPOT 1m bars in SQLite to populate & score past spot candle anomalies immediately.
  Future<int> scanAndScoreHistoricalSpotHistory(UnderlyingIndex index) async {
    if (_busy) return 0;
    _busy = true;
    versionNotifier.value++;
    int inserted = 0;
    try {
      final raw = await ForeverDatabase.instance.getRecentBars(
        indexName: index.label,
        optionType: 'SPOT',
        limit: 1500,
      );
      final sortedSpot = raw
          .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
          .toList()
        ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

      if (sortedSpot.length >= 35) {
        final base5Bull = computeUnconditionalBaselinePct(
            sortedBars: sortedSpot, horizonBars: 5, expectedDir: 1);
        final base5Bear = computeUnconditionalBaselinePct(
            sortedBars: sortedSpot, horizonBars: 5, expectedDir: -1);
        final base15Bull = computeUnconditionalBaselinePct(
            sortedBars: sortedSpot, horizonBars: 15, expectedDir: 1);
        final base15Bear = computeUnconditionalBaselinePct(
            sortedBars: sortedSpot, horizonBars: 15, expectedDir: -1);

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final batch = <DbRow>[];
        for (int i = 15; i < sortedSpot.length - 1; i++) {
          final det = classifySpotBarAt(
            sortedSpotBars: sortedSpot,
            idx: i,
            timeframe: '1m',
          );
          if (det == null) continue;

          double? p5, raw5, net5, b5;
          int? h5;
          if (i + 5 < sortedSpot.length &&
              (sortedSpot[i + 5].timestampMs - det.eventTsMs) <= 600000) {
            p5 = sortedSpot[i + 5].close;
            final sc5 = scoreForwardHorizon(
              entryPrice: det.entryPrice,
              forwardPrice: p5,
              expectedDir: det.expectedDir,
              isOptionPremium: false,
            );
            raw5 = sc5.rawPct;
            net5 = sc5.netPct;
            h5 = sc5.hit;
            b5 = det.expectedDir >= 0 ? base5Bull : base5Bear;
          }

          double? p15, raw15, net15, b15;
          int? h15;
          if (i + 15 < sortedSpot.length &&
              (sortedSpot[i + 15].timestampMs - det.eventTsMs) <= 1200000) {
            p15 = sortedSpot[i + 15].close;
            final sc15 = scoreForwardHorizon(
              entryPrice: det.entryPrice,
              forwardPrice: p15,
              expectedDir: det.expectedDir,
              isOptionPremium: false,
            );
            raw15 = sc15.rawPct;
            net15 = sc15.netPct;
            h15 = sc15.hit;
            b15 = det.expectedDir >= 0 ? base15Bull : base15Bear;
          }

          batch.add({
            'event_key': 'ANOM|${index.label}|1m|${det.eventTsMs}',
            'source_type': 'SPOT_ANOMALY',
            'pattern_name': det.patternName,
            'expected_dir': det.expectedDir,
            'index_name': index.label,
            'contract_id': 'SPOT_${index.dhanSymbol}',
            'strike': 0,
            'option_type': 'SPOT',
            'timeframe': '1m',
            'event_ts_ms': det.eventTsMs,
            'entry_price': det.entryPrice,
            'body_share': det.geometry.bodyShare,
            'upper_wick_share': det.geometry.upperWickShare,
            'lower_wick_share': det.geometry.lowerWickShare,
            'context_score': det.rangeMultiple,
            'context_note': 'History Scan (${det.rangeMultiple}x avg range)',
            'fwd_5m_price': p5,
            'fwd_5m_ret_pct': raw5,
            'fwd_5m_net_pct': net5,
            'fwd_5m_baseline_pct': b5,
            'fwd_5m_hit': h5,
            'fwd_15m_price': p15,
            'fwd_15m_ret_pct': raw15,
            'fwd_15m_net_pct': net15,
            'fwd_15m_baseline_pct': b15,
            'fwd_15m_hit': h15,
            'scored_at_ms': (h5 != null || h15 != null) ? nowMs : null,
          });
        }
        if (batch.isNotEmpty) {
          inserted = await ForeverDatabase.instance
              .insertPatternForwardEventsIfMissing(batch);
        }
        await _scorePendingEvents(index: index, recentSpotBars: sortedSpot);
      }
      await refreshCachedSummary();
    } catch (_err, _st) {
      AppErrorLogger.record('pattern_scorecard_engine', _err, _st);
    } finally {
      _busy = false;
      versionNotifier.value++;
    }
    return inserted;
  }

  Future<void> _scorePendingEvents({
    required UnderlyingIndex index,
    required List<OneMinEnrichedBar> recentSpotBars,
  }) async {
    final pending = await ForeverDatabase.instance.loadPendingPatternForwardEvents(
      indexName: index.label,
      limit: 120,
    );
    if (pending.isEmpty) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final base5Bull = computeUnconditionalBaselinePct(
        sortedBars: recentSpotBars, horizonBars: 5, expectedDir: 1);
    final base5Bear = computeUnconditionalBaselinePct(
        sortedBars: recentSpotBars, horizonBars: 5, expectedDir: -1);
    final base15Bull = computeUnconditionalBaselinePct(
        sortedBars: recentSpotBars, horizonBars: 15, expectedDir: 1);
    final base15Bear = computeUnconditionalBaselinePct(
        sortedBars: recentSpotBars, horizonBars: 15, expectedDir: -1);

    for (final row in pending) {
      final key = (row['event_key'] ?? '').toString();
      final contractId = (row['contract_id'] ?? '').toString();
      final src = (row['source_type'] ?? 'SPOT_ANOMALY').toString();
      final isOpt = src != 'SPOT_ANOMALY';
      final evTs = (row['event_ts_ms'] as num?)?.toInt() ?? 0;
      final entryPx = (row['entry_price'] as num?)?.toDouble() ?? 0.0;
      final dir = (row['expected_dir'] as num?)?.toInt() ?? 1;
      if (key.isEmpty || evTs <= 0 || entryPx <= 0) continue;

      double? p5, raw5, net5, b5;
      int? h5;
      if (row['fwd_5m_hit'] == null && nowMs >= evTs + 5 * 60000) {
        final close5 = await ForeverDatabase.instance.findForwardBarClose(
          contractId: contractId,
          targetTsMs: evTs + 5 * 60000,
        );
        if (close5 != null) {
          final sc = scoreForwardHorizon(
            entryPrice: entryPx,
            forwardPrice: close5,
            expectedDir: dir,
            isOptionPremium: isOpt,
          );
          p5 = close5;
          raw5 = sc.rawPct;
          net5 = sc.netPct;
          h5 = sc.hit;
          b5 = isOpt ? 0.0 : (dir >= 0 ? base5Bull : base5Bear);
        }
      }

      double? p15, raw15, net15, b15;
      int? h15;
      if (row['fwd_15m_hit'] == null && nowMs >= evTs + 15 * 60000) {
        final close15 = await ForeverDatabase.instance.findForwardBarClose(
          contractId: contractId,
          targetTsMs: evTs + 15 * 60000,
        );
        if (close15 != null) {
          final sc = scoreForwardHorizon(
            entryPrice: entryPx,
            forwardPrice: close15,
            expectedDir: dir,
            isOptionPremium: isOpt,
          );
          p15 = close15;
          raw15 = sc.rawPct;
          net15 = sc.netPct;
          h15 = sc.hit;
          b15 = isOpt ? 0.0 : (dir >= 0 ? base15Bull : base15Bear);
        }
      }

      if (h5 != null || h15 != null) {
        await ForeverDatabase.instance.updatePatternForwardScore(
          eventKey: key,
          fwd5mPrice: p5,
          fwd5mRetPct: raw5,
          fwd5mNetPct: net5,
          fwd5mBaselinePct: b5,
          fwd5mHit: h5,
          fwd15mPrice: p15,
          fwd15mRetPct: raw15,
          fwd15mNetPct: net15,
          fwd15mBaselinePct: b15,
          fwd15mHit: h15,
          scoredAtMs: nowMs,
        );
      }
    }
  }

  Future<PatternScorecardSummary> refreshCachedSummary() async {
    final rows = await ForeverDatabase.instance.loadPatternForwardEvents(limit: 600);
    cachedAllSummary = summarizeRows(rows);
    versionNotifier.value++;
    return cachedAllSummary;
  }
}
