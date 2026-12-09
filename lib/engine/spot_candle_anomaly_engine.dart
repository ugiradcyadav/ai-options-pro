import 'dart:math' as math;
import '../core/models.dart';

enum SpotAnomalyType {
  none('NORMAL'),
  bullishAbsorption('BULLISH ABSORPTION'),
  bearishAbsorption('BEARISH ABSORPTION'),
  buyingExhaustion('BUYING EXHAUSTION'),
  sellingExhaustion('SELLING EXHAUSTION'),
  bullishLiquiditySweep('BULLISH LIQUIDITY SWEEP'),
  bearishLiquiditySweep('BEARISH LIQUIDITY SWEEP'),
  indecisionDoji('HIGH-RANGE DOJI');

  final String label;
  const SpotAnomalyType(this.label);
}

class SpotCandleAnomalyReport {
  final String indexLabel;
  final String timeframe; // '1m' | '5m'
  final SpotAnomalyType type;
  final String bias; // 'BULLISH' | 'BEARISH' | 'NEUTRAL'
  final String headline;
  final String detail;
  final String candleTimeIst;
  final double candleRangePts;
  final double avgRangePts;
  final double rangeMultiple;
  final double upperWickPct;
  final double lowerWickPct;
  final double bodyPct;
  final double volumeMultiple;
  final double closePrice;
  final int candleTimestampMs;

  const SpotCandleAnomalyReport({
    required this.indexLabel,
    required this.timeframe,
    required this.type,
    required this.bias,
    required this.headline,
    required this.detail,
    required this.candleTimeIst,
    required this.candleRangePts,
    required this.avgRangePts,
    required this.rangeMultiple,
    required this.upperWickPct,
    required this.lowerWickPct,
    required this.bodyPct,
    required this.volumeMultiple,
    required this.closePrice,
    required this.candleTimestampMs,
  });

  bool get isUnusual => type != SpotAnomalyType.none;

  static SpotCandleAnomalyReport normal(String indexLabel, {String note = 'Waiting for closed spot candles...'}) =>
      SpotCandleAnomalyReport(
        indexLabel: indexLabel,
        timeframe: '1m',
        type: SpotAnomalyType.none,
        bias: 'NEUTRAL',
        headline: '$indexLabel Last Candle: Normal',
        detail: note,
        candleTimeIst: '--:--',
        candleRangePts: 0.0,
        avgRangePts: 0.0,
        rangeMultiple: 0.0,
        upperWickPct: 0.0,
        lowerWickPct: 0.0,
        bodyPct: 0.0,
        volumeMultiple: 0.0,
        closePrice: 0.0,
        candleTimestampMs: 0,
      );
}

/// Inspects the last CLOSED index spot candle (1m & aggregated 5m) for unusual
/// institutional footprints: Absorption, Buying/Selling Exhaustion, Liquidity Sweeps & Climax Dojis.
class SpotCandleAnomalyEngine {
  SpotCandleAnomalyEngine._();

  static String _formatIstHhMm(int epochMs) {
    if (epochMs <= 0) return '--:--';
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    return '${ist.hour.toString().padLeft(2, '0')}:${ist.minute.toString().padLeft(2, '0')} IST';
  }

  static SpotCandleAnomalyReport analyze({
    required String indexLabel,
    required List<OneMinEnrichedBar> spotBars,
  }) {
    final valid = spotBars
        .where((b) => b.close > 0 && b.high >= b.low && b.open > 0)
        .toList()
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

    if (valid.length < 6) {
      return SpotCandleAnomalyReport.normal(
        indexLabel,
        note: 'Collecting closed $indexLabel spot candles (${valid.length}/6)...',
      );
    }

    final r1m = _analyzeSeries(indexLabel: indexLabel, bars: valid, timeframe: '1m');
    if (r1m.isUnusual) return r1m;

    // Also inspect last closed 5m bucket if sufficient 1m history exists
    final bars5m = _aggregate5m(valid);
    if (bars5m.length >= 5) {
      final r5m = _analyzeSeries(indexLabel: indexLabel, bars: bars5m, timeframe: '5m');
      if (r5m.isUnusual) return r5m;
    }

    return r1m;
  }

  static List<OneMinEnrichedBar> _aggregate5m(List<OneMinEnrichedBar> bars1m) {
    final byBucket = <int, List<OneMinEnrichedBar>>{};
    for (final b in bars1m) {
      final bucket = (b.timestampMs ~/ 300000) * 300000;
      byBucket.putIfAbsent(bucket, () => <OneMinEnrichedBar>[]).add(b);
    }
    final keys = byBucket.keys.toList()..sort();
    final out = <OneMinEnrichedBar>[];
    for (final k in keys) {
      final grp = byBucket[k]!;
      if (grp.length < 3) continue;
      double hi = grp.first.high;
      double lo = grp.first.low;
      int vol = 0;
      for (final g in grp) {
        if (g.high > hi) hi = g.high;
        if (g.low < lo) lo = g.low;
        vol += g.intervalVolume;
      }
      final first = grp.first;
      final last = grp.last;
      out.add(OneMinEnrichedBar(
        timestampMs: last.timestampMs,
        contractId: last.contractId,
        indexName: last.indexName,
        expiry: last.expiry,
        strike: 0,
        optionType: 'SPOT',
        strikeOffset: 0,
        underlyingSpot: last.close,
        open: first.open,
        high: hi,
        low: lo,
        close: last.close,
        intervalVolume: vol,
        absoluteOi: 0,
        delta: 1.0,
        gamma: 0.0,
        theta: 0.0,
        vega: 0.0,
      ));
    }
    return out;
  }

  static SpotCandleAnomalyReport _analyzeSeries({
    required String indexLabel,
    required List<OneMinEnrichedBar> bars,
    required String timeframe,
  }) {
    final last = bars.last;
    final history = bars.sublist(math.max(0, bars.length - 16), bars.length - 1);
    final range = math.max(0.05, last.high - last.low);

    double sumRange = 0.0;
    double sumVol = 0.0;
    int volCount = 0;
    for (final h in history) {
      sumRange += math.max(0.05, h.high - h.low);
      if (h.intervalVolume > 0) {
        sumVol += h.intervalVolume.toDouble();
        volCount++;
      }
    }
    final avgRange = math.max(0.25, sumRange / history.length);
    final rangeMult = range / avgRange;
    final avgVol = volCount > 0 ? (sumVol / volCount) : 0.0;
    final volMult = (avgVol > 0 && last.intervalVolume > 0)
        ? (last.intervalVolume / avgVol)
        : 1.0;

    final body = (last.close - last.open).abs();
    final upperWick = math.max(0.0, last.high - math.max(last.open, last.close));
    final lowerWick = math.max(0.0, math.min(last.open, last.close) - last.low);

    final bodyPct = (body / range) * 100.0;
    final upperWickPct = (upperWick / range) * 100.0;
    final lowerWickPct = (lowerWick / range) * 100.0;
    final closePos = (last.close - last.low) / range; // 0 = low, 1 = high
    final timeStr = _formatIstHhMm(last.timestampMs);

    // Recent 8-bar swing high/low excluding last bar (for Liquidity Sweep / Stop Hunt)
    final swingWindow = bars.sublist(math.max(0, bars.length - 9), bars.length - 1);
    double priorSwingHigh = swingWindow.first.high;
    double priorSwingLow = swingWindow.first.low;
    for (final s in swingWindow) {
      if (s.high > priorSwingHigh) priorSwingHigh = s.high;
      if (s.low < priorSwingLow) priorSwingLow = s.low;
    }

    // Prior directional streak count (to identify Buying/Selling Exhaustion)
    int priorGreen = 0;
    int priorRed = 0;
    for (int i = bars.length - 2; i >= math.max(0, bars.length - 5); i--) {
      if (bars[i].close > bars[i].open) {
        if (priorRed > 0) break;
        priorGreen++;
      } else if (bars[i].close < bars[i].open) {
        if (priorGreen > 0) break;
        priorRed++;
      } else {
        break;
      }
    }

    final volTag = (avgVol > 0 && volMult >= 1.45)
        ? ' • Vol ${volMult.toStringAsFixed(1)}x avg'
        : '';

    // 1. Bullish Liquidity Sweep (pierced swing low, snapped back above with long lower wick)
    if (last.low < priorSwingLow &&
        last.close > priorSwingLow &&
        lowerWickPct >= 45.0 &&
        rangeMult >= 1.15) {
      return SpotCandleAnomalyReport(
        indexLabel: indexLabel,
        timeframe: timeframe,
        type: SpotAnomalyType.bullishLiquiditySweep,
        bias: 'BULLISH',
        headline: '$indexLabel ($timeframe) Last Candle: Bullish Liquidity Sweep',
        detail:
            'Swept below swing low ${priorSwingLow.toStringAsFixed(1)} (low ${last.low.toStringAsFixed(1)}) & reclaimed close ${last.close.toStringAsFixed(1)} — ${lowerWickPct.toStringAsFixed(0)}% lower wick (${rangeMult.toStringAsFixed(1)}x range$volTag).',
        candleTimeIst: timeStr,
        candleRangePts: range,
        avgRangePts: avgRange,
        rangeMultiple: rangeMult,
        upperWickPct: upperWickPct,
        lowerWickPct: lowerWickPct,
        bodyPct: bodyPct,
        volumeMultiple: volMult,
        closePrice: last.close,
        candleTimestampMs: last.timestampMs,
      );
    }

    // 2. Bearish Liquidity Sweep (pierced swing high, rejected back below with long upper wick)
    if (last.high > priorSwingHigh &&
        last.close < priorSwingHigh &&
        upperWickPct >= 45.0 &&
        rangeMult >= 1.15) {
      return SpotCandleAnomalyReport(
        indexLabel: indexLabel,
        timeframe: timeframe,
        type: SpotAnomalyType.bearishLiquiditySweep,
        bias: 'BEARISH',
        headline: '$indexLabel ($timeframe) Last Candle: Bearish Liquidity Sweep',
        detail:
            'Swept above swing high ${priorSwingHigh.toStringAsFixed(1)} (high ${last.high.toStringAsFixed(1)}) & rejected to ${last.close.toStringAsFixed(1)} — ${upperWickPct.toStringAsFixed(0)}% upper wick (${rangeMult.toStringAsFixed(1)}x range$volTag).',
        candleTimeIst: timeStr,
        candleRangePts: range,
        avgRangePts: avgRange,
        rangeMultiple: rangeMult,
        upperWickPct: upperWickPct,
        lowerWickPct: lowerWickPct,
        bodyPct: bodyPct,
        volumeMultiple: volMult,
        closePrice: last.close,
        candleTimestampMs: last.timestampMs,
      );
    }

    // 3. Bullish Absorption (sellers aggressively absorbed near low, strong recovery)
    if (lowerWickPct >= 55.0 && closePos >= 0.62 && rangeMult >= 1.15) {
      return SpotCandleAnomalyReport(
        indexLabel: indexLabel,
        timeframe: timeframe,
        type: SpotAnomalyType.bullishAbsorption,
        bias: 'BULLISH',
        headline: '$indexLabel ($timeframe) Last Candle: Bullish Absorption',
        detail:
            'Sellers absorbed near ${last.low.toStringAsFixed(1)} — ${lowerWickPct.toStringAsFixed(0)}% lower wick, range ${range.toStringAsFixed(1)} pts (${rangeMult.toStringAsFixed(1)}x avg$volTag). Watch CE momentum.',
        candleTimeIst: timeStr,
        candleRangePts: range,
        avgRangePts: avgRange,
        rangeMultiple: rangeMult,
        upperWickPct: upperWickPct,
        lowerWickPct: lowerWickPct,
        bodyPct: bodyPct,
        volumeMultiple: volMult,
        closePrice: last.close,
        candleTimestampMs: last.timestampMs,
      );
    }

    // 4. Bearish Absorption / Supply Rejection (buyers absorbed near high)
    if (upperWickPct >= 55.0 && closePos <= 0.38 && rangeMult >= 1.15) {
      return SpotCandleAnomalyReport(
        indexLabel: indexLabel,
        timeframe: timeframe,
        type: SpotAnomalyType.bearishAbsorption,
        bias: 'BEARISH',
        headline: '$indexLabel ($timeframe) Last Candle: Bearish Absorption',
        detail:
            'Heavy supply absorbed buyers near ${last.high.toStringAsFixed(1)} — ${upperWickPct.toStringAsFixed(0)}% upper wick, range ${range.toStringAsFixed(1)} pts (${rangeMult.toStringAsFixed(1)}x avg$volTag). Watch PE / tighten CE SL.',
        candleTimeIst: timeStr,
        candleRangePts: range,
        avgRangePts: avgRange,
        rangeMultiple: rangeMult,
        upperWickPct: upperWickPct,
        lowerWickPct: lowerWickPct,
        bodyPct: bodyPct,
        volumeMultiple: volMult,
        closePrice: last.close,
        candleTimestampMs: last.timestampMs,
      );
    }

    // 5. Buying Exhaustion / Climax Top (extended rally + climax range + upper stall)
    if (priorGreen >= 2 &&
        rangeMult >= 1.75 &&
        (upperWickPct >= 28.0 || (volMult >= 1.65 && closePos < 0.72))) {
      return SpotCandleAnomalyReport(
        indexLabel: indexLabel,
        timeframe: timeframe,
        type: SpotAnomalyType.buyingExhaustion,
        bias: 'BEARISH',
        headline: '$indexLabel ($timeframe) Last Candle: Buying Exhaustion',
        detail:
            'Climax ${rangeMult.toStringAsFixed(1)}x range (${range.toStringAsFixed(1)} pts) after $priorGreen green bars with ${upperWickPct.toStringAsFixed(0)}% upper rejection$volTag. Avoid chasing CE — arm 90% Trail Lock.',
        candleTimeIst: timeStr,
        candleRangePts: range,
        avgRangePts: avgRange,
        rangeMultiple: rangeMult,
        upperWickPct: upperWickPct,
        lowerWickPct: lowerWickPct,
        bodyPct: bodyPct,
        volumeMultiple: volMult,
        closePrice: last.close,
        candleTimestampMs: last.timestampMs,
      );
    }

    // 6. Selling Exhaustion / Climax Bottom (extended selloff + climax range + lower rejection)
    if (priorRed >= 2 &&
        rangeMult >= 1.75 &&
        (lowerWickPct >= 28.0 || (volMult >= 1.65 && closePos > 0.28))) {
      return SpotCandleAnomalyReport(
        indexLabel: indexLabel,
        timeframe: timeframe,
        type: SpotAnomalyType.sellingExhaustion,
        bias: 'BULLISH',
        headline: '$indexLabel ($timeframe) Last Candle: Selling Exhaustion',
        detail:
            'Climax ${rangeMult.toStringAsFixed(1)}x drop (${range.toStringAsFixed(1)} pts) after $priorRed red bars with ${lowerWickPct.toStringAsFixed(0)}% lower bounce$volTag. Avoid chasing PE — tighten PE SL.',
        candleTimeIst: timeStr,
        candleRangePts: range,
        avgRangePts: avgRange,
        rangeMultiple: rangeMult,
        upperWickPct: upperWickPct,
        lowerWickPct: lowerWickPct,
        bodyPct: bodyPct,
        volumeMultiple: volMult,
        closePrice: last.close,
        candleTimestampMs: last.timestampMs,
      );
    }

    // 7. High-Range Tug-of-War Doji (indecision/churn with big range)
    if (bodyPct <= 15.0 && rangeMult >= 1.35 && upperWickPct >= 30.0 && lowerWickPct >= 30.0) {
      return SpotCandleAnomalyReport(
        indexLabel: indexLabel,
        timeframe: timeframe,
        type: SpotAnomalyType.indecisionDoji,
        bias: 'NEUTRAL',
        headline: '$indexLabel ($timeframe) Last Candle: High-Range Indecision Doji',
        detail:
            'Tiny ${bodyPct.toStringAsFixed(0)}% body inside ${range.toStringAsFixed(1)} pt range (${rangeMult.toStringAsFixed(1)}x avg$volTag) — two-way battle near ${last.close.toStringAsFixed(1)}.',
        candleTimeIst: timeStr,
        candleRangePts: range,
        avgRangePts: avgRange,
        rangeMultiple: rangeMult,
        upperWickPct: upperWickPct,
        lowerWickPct: lowerWickPct,
        bodyPct: bodyPct,
        volumeMultiple: volMult,
        closePrice: last.close,
        candleTimestampMs: last.timestampMs,
      );
    }

    return SpotCandleAnomalyReport(
      indexLabel: indexLabel,
      timeframe: timeframe,
      type: SpotAnomalyType.none,
      bias: 'NEUTRAL',
      headline: '$indexLabel ($timeframe) Last Candle ($timeStr): Normal',
      detail:
          'Range ${range.toStringAsFixed(1)} pts (${rangeMult.toStringAsFixed(1)}x avg) • Body ${bodyPct.toStringAsFixed(0)}% • Close ${last.close.toStringAsFixed(1)} — no absorption/exhaustion anomaly.',
      candleTimeIst: timeStr,
      candleRangePts: range,
      avgRangePts: avgRange,
      rangeMultiple: rangeMult,
      upperWickPct: upperWickPct,
      lowerWickPct: lowerWickPct,
      bodyPct: bodyPct,
      volumeMultiple: volMult,
      closePrice: last.close,
      candleTimestampMs: last.timestampMs,
    );
  }
}
