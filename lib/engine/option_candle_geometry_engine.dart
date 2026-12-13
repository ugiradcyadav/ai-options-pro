import 'dart:math' as math;
import '../core/models.dart';
import 'option_vwap_ema_engine.dart';
import 'pattern_scorecard_engine.dart';

class OptionGeometrySnapshot {
  final double bodyShare;
  final double upperWickShare;
  final double lowerWickShare;
  final double seq3BuyerScore; // -1.0 (heavy seller rejection) .. +1.0 (strong buyer absorption/engulf)
  final double compressionRatio; // curRange / avg5Range
  final double expected5mBiasPct;
  final String signalLabel; // 'BUYER REJECTION ↑' | 'SQUEEZE COIL ⚡' | 'MOMENTUM EXPANSION ↑' | 'SUPPLY REJECTION ↓' | 'NEUTRAL GEOM'
  final String compactTag;

  const OptionGeometrySnapshot({
    required this.bodyShare,
    required this.upperWickShare,
    required this.lowerWickShare,
    required this.seq3BuyerScore,
    required this.compressionRatio,
    required this.expected5mBiasPct,
    required this.signalLabel,
    required this.compactTag,
  });

  static const empty = OptionGeometrySnapshot(
    bodyShare: 0.0,
    upperWickShare: 0.0,
    lowerWickShare: 0.0,
    seq3BuyerScore: 0.0,
    compressionRatio: 1.0,
    expected5mBiasPct: 0.0,
    signalLabel: 'WARMING GEOM',
    compactTag: 'B--/U--/L--',
  );
}

/// Option Premium Candle Geometry & 3-Candle Sequence Engine (Hunid Capital methodology):
/// - Converts option premium OHLC into normalized [Body, UpperWick, LowerWick] geometry
/// - Extracts 3-candle sequence context (engulfing, buyer lower-wick absorption, seller upper-wick supply, squeeze coil)
/// - Feeds directly into Sadhu ML 11-feature training/inference & QuickTradePopup option pricing analysis.
class OptionCandleGeometryEngine {
  OptionCandleGeometryEngine._();

  static OptionGeometrySnapshot analyzeSessionBars(List<SessionOptionBar> bars) {
    if (bars.length < 4) return OptionGeometrySnapshot.empty;
    final last = bars.last;
    final prev1 = bars[bars.length - 2];
    final prev2 = bars[bars.length - 3];
    final prev3 = bars[bars.length - 4];

    double avgRange5 = 0.0;
    final start = math.max(0, bars.length - 6);
    int cnt = 0;
    for (int i = start; i < bars.length - 1; i++) {
      avgRange5 += math.max(0.05, bars[i].high - bars[i].low);
      cnt++;
    }
    avgRange5 = cnt > 0 ? (avgRange5 / cnt) : 1.0;

    return _computeFromWindow(
      curO: last.open,
      curH: last.high,
      curL: last.low,
      curC: last.close,
      p1O: prev1.open,
      p1H: prev1.high,
      p1L: prev1.low,
      p1C: prev1.close,
      p2C: prev2.close,
      p3C: prev3.close,
      avgRange5: avgRange5,
    );
  }

  /// Extracts exact option candle geometry features at index [i] during Sadhu ML training.
  static OptionGeometrySnapshot analyzeEnrichedAt(
    List<OneMinEnrichedBar> bars,
    int i,
  ) {
    if (i < 3 || i >= bars.length) return OptionGeometrySnapshot.empty;
    final cur = bars[i];
    final prev1 = bars[i - 1];
    final prev2 = bars[i - 2];
    final prev3 = bars[i - 3];

    double avgRange5 = 0.0;
    final start = math.max(0, i - 5);
    int cnt = 0;
    for (int k = start; k < i; k++) {
      avgRange5 += math.max(0.05, bars[k].high - bars[k].low);
      cnt++;
    }
    avgRange5 = cnt > 0 ? (avgRange5 / cnt) : 1.0;

    return _computeFromWindow(
      curO: cur.open,
      curH: cur.high,
      curL: cur.low,
      curC: cur.close,
      p1O: prev1.open,
      p1H: prev1.high,
      p1L: prev1.low,
      p1C: prev1.close,
      p2C: prev2.close,
      p3C: prev3.close,
      avgRange5: avgRange5,
    );
  }

  static OptionGeometrySnapshot _computeFromWindow({
    required double curO,
    required double curH,
    required double curL,
    required double curC,
    required double p1O,
    required double p1H,
    required double p1L,
    required double p1C,
    required double p2C,
    required double p3C,
    required double avgRange5,
  }) {
    if (curO <= 0 || curC <= 0 || curH < curL) {
      return OptionGeometrySnapshot.empty;
    }
    final g0 = PatternScorecardEngine.computeCandleGeometry(
      open: curO,
      high: curH,
      low: curL,
      close: curC,
    );
    final g1 = PatternScorecardEngine.computeCandleGeometry(
      open: p1O,
      high: p1H,
      low: p1L,
      close: p1C,
    );

    final compRatio = avgRange5 > 1e-4 ? (g0.rangePts / avgRange5) : 1.0;
    final ret3 = p3C > 0 ? ((curC - p3C) / p3C) : 0.0;

    // 3-bar sequence buyer score:
    // + lower wick demand + bullish close + bullish engulfing (curC > p1H & curC > curO)
    // - upper wick supply absorption - bearish close
    double score = 0.0;
    score += (g0.lowerWickShare - g0.upperWickShare) * 0.65;
    score += (g1.lowerWickShare - g1.upperWickShare) * 0.25;
    score += (g0.isBullishBody ? g0.bodyShare : -g0.bodyShare) * 0.45;
    if (g0.isBullishBody && curC > p1H && curO <= p1C) {
      score += 0.30; // Bullish option engulfing
    } else if (!g0.isBullishBody && curC < p1L && curO >= p1C) {
      score -= 0.30; // Bearish option engulfing
    }
    if (ret3 > 0.015 && curC > p2C) score += 0.15;
    if (ret3 < -0.015 && curC < p2C) score -= 0.15;
    score = score.clamp(-1.0, 1.0).toDouble();

    final String label;
    if (g0.lowerWickShare >= 0.50 && g0.bodyShare <= 0.45) {
      label = 'BUYER REJECTION ↑';
    } else if (g0.upperWickShare >= 0.52 && g0.bodyShare <= 0.45) {
      label = 'SUPPLY REJECTION ↓';
    } else if (compRatio <= 0.68 && score >= 0.05) {
      label = 'SQUEEZE COIL ⚡';
    } else if (score >= 0.35 && g0.isBullishBody && g0.bodyShare >= 0.50) {
      label = 'MOMENTUM EXPANSION ↑';
    } else if (score <= -0.35 && !g0.isBullishBody) {
      label = 'SELL PRESSURE ↓';
    } else {
      label = 'NEUTRAL GEOM';
    }

    // Geometry-implied directional 5m premium drift hint (%)
    final biasPct = (score * 4.5).clamp(-6.0, 6.0).toDouble();
    final bPct = (g0.bodyShare * 100).round();
    final uPct = (g0.upperWickShare * 100).round();
    final lPct = (g0.lowerWickShare * 100).round();

    return OptionGeometrySnapshot(
      bodyShare: g0.bodyShare,
      upperWickShare: g0.upperWickShare,
      lowerWickShare: g0.lowerWickShare,
      seq3BuyerScore: double.parse(score.toStringAsFixed(3)),
      compressionRatio: double.parse(compRatio.toStringAsFixed(2)),
      expected5mBiasPct: double.parse(biasPct.toStringAsFixed(1)),
      signalLabel: label,
      compactTag: 'B$bPct/U$uPct/L$lPct',
    );
  }
}
