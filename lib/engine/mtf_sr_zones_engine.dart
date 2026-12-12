import 'dart:math' as math;
import 'option_vwap_ema_engine.dart';

class MtfSrZone {
  double top;
  double bot;
  int touches;
  bool isResistance;
  bool flipped;
  String tfTag;
  int originBarIdx;
  int lastTouchBarIdx;

  MtfSrZone({
    required this.top,
    required this.bot,
    required this.touches,
    required this.isResistance,
    required this.flipped,
    required this.tfTag,
    required this.originBarIdx,
    required this.lastTouchBarIdx,
  });

  double get mid => (top + bot) * 0.5;

  String get roleLabel => isResistance
      ? (flipped ? 'RES Flip' : 'RES')
      : (flipped ? 'SUP Flip' : 'SUP');

  String get displayTag => '$roleLabel · $tfTag (${touches}x)';
}

class MtfSrAnalysis {
  final List<MtfSrZone> supportZones;
  final List<MtfSrZone> resistanceZones;
  final double? nearestResistance;
  final double? nearestSupport;
  final double? nearestResistanceDistPct;
  final double? nearestSupportDistPct;
  final bool alertSupportTest;
  final bool alertResistanceTest;
  final bool alertBullBreakout;
  final bool alertBearBreakdown;
  final List<String> activeTfTags;
  final double latestAtr;

  const MtfSrAnalysis({
    required this.supportZones,
    required this.resistanceZones,
    required this.nearestResistance,
    required this.nearestSupport,
    required this.nearestResistanceDistPct,
    required this.nearestSupportDistPct,
    required this.alertSupportTest,
    required this.alertResistanceTest,
    required this.alertBullBreakout,
    required this.alertBearBreakdown,
    required this.activeTfTags,
    required this.latestAtr,
  });

  int get totalActive => supportZones.length + resistanceZones.length;

  String get activeAlertBadge {
    if (alertBullBreakout) return 'SUP FLIP ↑';
    if (alertBearBreakdown) return 'RES FLIP ↓';
    if (alertResistanceTest) return 'RES TEST';
    if (alertSupportTest) return 'SUP TEST';
    return '';
  }

  static const empty = MtfSrAnalysis(
    supportZones: [],
    resistanceZones: [],
    nearestResistance: null,
    nearestSupport: null,
    nearestResistanceDistPct: null,
    nearestSupportDistPct: null,
    alertSupportTest: false,
    alertResistanceTest: false,
    alertBullBreakout: false,
    alertBearBreakdown: false,
    activeTfTags: [],
    latestAtr: 0.0,
  );
}

class _HtfPivotEvent {
  final int closedAtMs;
  final double? pivotHigh;
  final double? pivotLow;
  final double atr;
  final String tfTag;

  const _HtfPivotEvent({
    required this.closedAtMs,
    required this.pivotHigh,
    required this.pivotLow,
    required this.atr,
    required this.tfTag,
  });
}

/// Non-Repainting Auto Multi-Timeframe Support & Resistance Zones Engine
/// (1:1 Port of Pine Script v6 "Auto Multi-Timeframe S/R Zones [Pineify]" adapted for Indian Options & Spot):
/// - ATR(14)-scaled zones (`zoneWidthAtr = 0.25`, `mergeDistAtr = 1.5`)
/// - Weighted-average clustering + touch tracking + S/R polarity role flips (`RES Flip` / `SUP Flip`)
/// - Strict non-repainting HTF ingestion (reads HTF pivot `[1]` only after HTF candle closes)
/// - Balanced per-side visual selection (up to 3 Support + 3 Resistance spaced by `1.1x ATR`)
class MtfSrZonesEngine {
  MtfSrZonesEngine._();

  static String formatTfTag(int minutes) {
    if (minutes == 60) return '1H';
    if (minutes == 120) return '2H';
    if (minutes == 240) return '4H';
    if (minutes >= 1440) return '1D';
    return '${minutes}m';
  }

  /// Safely merges multi-day SQLite historical 1m bars with today's live session 1m bars
  /// (live bars win on matching minute timestamps, sorted chronologically).
  static List<SessionOptionBar> mergeHistoryAndLiveBars(
    List<SessionOptionBar> dbBars,
    List<SessionOptionBar> liveBars,
  ) {
    if (dbBars.isEmpty) return liveBars;
    if (liveBars.isEmpty) return dbBars;
    final byTs = <int, SessionOptionBar>{};
    for (final b in dbBars) {
      if (b.close <= 0) continue;
      final k = (b.minuteBucketMs ~/ 60000) * 60000;
      byTs[k] = SessionOptionBar(
        minuteBucketMs: k,
        open: b.open > 0 ? b.open : b.close,
        high: b.high > 0 ? b.high : b.close,
        low: b.low > 0 ? b.low : b.close,
        close: b.close,
        barVolume: math.max(1, b.barVolume),
        exchangeAtp: b.exchangeAtp,
      );
    }
    for (final b in liveBars) {
      if (b.close <= 0) continue;
      final k = (b.minuteBucketMs ~/ 60000) * 60000;
      byTs[k] = SessionOptionBar(
        minuteBucketMs: k,
        open: b.open > 0 ? b.open : b.close,
        high: b.high > 0 ? b.high : b.close,
        low: b.low > 0 ? b.low : b.close,
        close: b.close,
        barVolume: math.max(1, b.barVolume),
        exchangeAtp: b.exchangeAtp,
      );
    }
    final keys = byTs.keys.toList()..sort();
    return [for (final k in keys) byTs[k]!];
  }

  /// Wilder RMA ATR(atrLen) series (matches Pine Script `ta.atr(atrLen)`).
  static List<double> computeAtrSeries(
    List<SessionOptionBar> bars, {
    int atrLen = 14,
  }) {
    if (bars.isEmpty) return const [];
    final n = bars.length;
    final tr = List<double>.filled(n, 0.0);
    for (int i = 0; i < n; i++) {
      final hi = bars[i].high;
      final lo = bars[i].low;
      if (i == 0) {
        tr[i] = math.max(0.0, hi - lo);
      } else {
        final pc = bars[i - 1].close;
        tr[i] = math.max(
          hi - lo,
          math.max((hi - pc).abs(), (lo - pc).abs()),
        );
      }
    }
    final atr = List<double>.filled(n, 0.0);
    final len = math.max(2, atrLen);
    double sum = 0.0;
    for (int i = 0; i < n; i++) {
      if (i < len) {
        sum += tr[i];
        atr[i] = sum / (i + 1);
      } else {
        atr[i] = ((atr[i - 1] * (len - 1)) + tr[i]) / len;
      }
    }
    return atr;
  }

  /// Computes symmetric pivot highs & lows confirmed at bar `i` (pivot occurred at `i - rightBars`).
  static ({List<double?> pivotHighs, List<double?> pivotLows}) computePivots(
    List<SessionOptionBar> bars, {
    required int leftBars,
    required int rightBars,
  }) {
    final n = bars.length;
    final ph = List<double?>.filled(n, null);
    final pl = List<double?>.filled(n, null);
    if (n < leftBars + rightBars + 1) {
      return (pivotHighs: ph, pivotLows: pl);
    }
    for (int i = leftBars + rightBars; i < n; i++) {
      final pIdx = i - rightBars;
      final candH = bars[pIdx].high;
      final candL = bars[pIdx].low;
      if (candH <= 0 || candL <= 0) continue;

      bool isPh = true;
      for (int k = 1; k <= leftBars; k++) {
        if (bars[pIdx - k].high >= candH) {
          isPh = false;
          break;
        }
      }
      if (isPh) {
        for (int k = 1; k <= rightBars; k++) {
          if (bars[pIdx + k].high > candH) {
            isPh = false;
            break;
          }
        }
      }
      if (isPh) ph[i] = candH;

      bool isPl = true;
      for (int k = 1; k <= leftBars; k++) {
        if (bars[pIdx - k].low <= candL) {
          isPl = false;
          break;
        }
      }
      if (isPl) {
        for (int k = 1; k <= rightBars; k++) {
          if (bars[pIdx + k].low < candL) {
            isPl = false;
            break;
          }
        }
      }
      if (isPl) pl[i] = candL;
    }
    return (pivotHighs: ph, pivotLows: pl);
  }

  /// Resolves smart non-repainting HTF timeframes tailored to Option Premiums vs Index Spot.
  static List<int> resolveHigherTimeframes({
    required int chartTfMinutes,
    required int total1mBars,
    required bool isIndexSpot,
  }) {
    final candidates = isIndexSpot
        ? <int>[15, 60, if (total1mBars >= 1200) 240]
        : <int>[5, 15, if (total1mBars >= 200) 60];
    return candidates.where((tf) => tf > chartTfMinutes).toList();
  }

  /// Main non-repainting MTF S/R Zones analyzer for both Option Premiums and Index Spot.
  static MtfSrAnalysis analyze({
    required List<SessionOptionBar> bars1m,
    required int chartTfMinutes,
    required bool isIndexSpot,
    int? leftBarsOverride,
    int? rightBarsOverride,
    int atrLen = 14,
    double zoneWidthAtr = 0.25,
    double mergeDistAtr = 1.5,
    int maxZonesPerSide = 3,
    int minTouches = 1,
    bool flipPolarity = true,
  }) {
    if (bars1m.length < 12) return MtfSrAnalysis.empty;

    final chartBars = OptionVwapEmaEngine.aggregateBars(bars1m, chartTfMinutes);
    if (chartBars.length < 10) return MtfSrAnalysis.empty;

    // Smart adaptive pivot lengths matching Indian session bar counts
    final int basePivot = isIndexSpot
        ? (chartBars.length >= 60 ? 8 : (chartBars.length >= 25 ? 5 : 3))
        : (chartBars.length >= 160 ? 8 : (chartBars.length >= 30 ? 5 : 3));
    final int lBars = (leftBarsOverride ?? basePivot).clamp(2, 50).toInt();
    final int rBars = (rightBarsOverride ?? basePivot).clamp(2, 50).toInt();

    final chartAtr = computeAtrSeries(chartBars, atrLen: atrLen);
    final chartPiv = computePivots(chartBars, leftBars: lBars, rightBars: rBars);
    final chartTag = formatTfTag(chartTfMinutes);

    // Pre-compute non-repainting HTF pivot events (ingested strictly AFTER HTF candle close!)
    final htfMinutesList = resolveHigherTimeframes(
      chartTfMinutes: chartTfMinutes,
      total1mBars: bars1m.length,
      isIndexSpot: isIndexSpot,
    );
    final htfEvents = <_HtfPivotEvent>[];
    final activeTags = <String>[chartTag];

    for (final htfMins in htfMinutesList) {
      final htfBars = OptionVwapEmaEngine.aggregateBars(bars1m, htfMins);
      final int htfPivLen = htfBars.length >= 40
          ? math.min(8, lBars)
          : (htfBars.length >= 14 ? 4 : 3);
      if (htfBars.length < (htfPivLen * 2 + 3)) continue;

      final htfAtr = computeAtrSeries(htfBars, atrLen: atrLen);
      final htfPiv = computePivots(
        htfBars,
        leftBars: htfPivLen,
        rightBars: htfPivLen,
      );
      final tag = formatTfTag(htfMins);
      activeTags.add(tag);

      // Non-repainting `[1]` shift: pivot confirmed on HTF bar `j` becomes visible ONLY when HTF bar `j+1` opens!
      for (int j = 0; j < htfBars.length - 1; j++) {
        final ph = htfPiv.pivotHighs[j];
        final pl = htfPiv.pivotLows[j];
        if (ph == null && pl == null) continue;
        final aVal = htfAtr[j];
        if (aVal <= 0) continue;
        htfEvents.add(_HtfPivotEvent(
          closedAtMs: htfBars[j + 1].minuteBucketMs,
          pivotHigh: ph,
          pivotLow: pl,
          atr: aVal,
          tfTag: tag,
        ));
      }
    }
    htfEvents.sort((a, b) => a.closedAtMs.compareTo(b.closedAtMs));

    final zones = <MtfSrZone>[];
    final int cap = maxZonesPerSide * 8;

    void upsertZone(
      double level,
      double aVal,
      bool isRes,
      String tfTag,
      int originIdx,
      int curBarIdx,
    ) {
      if (level <= 0 || aVal <= 0) return;
      final halfW = aVal * zoneWidthAtr;
      final mergeTol = aVal * mergeDistAtr;
      bool merged = false;

      for (final z in zones) {
        final mid = z.mid;
        if ((level - mid).abs() <= mergeTol) {
          final newMid = (mid * z.touches + level) / (z.touches + 1);
          z.top = newMid + halfW;
          z.bot = newMid - halfW;
          z.touches += 1;
          z.lastTouchBarIdx = curBarIdx;
          if (!z.tfTag.split('+').contains(tfTag)) {
            z.tfTag = '${z.tfTag}+$tfTag';
          }
          merged = true;
          break;
        }
      }

      if (!merged) {
        zones.add(MtfSrZone(
          top: level + halfW,
          bot: level - halfW,
          touches: 1,
          isResistance: isRes,
          flipped: false,
          tfTag: tfTag,
          originBarIdx: math.max(0, originIdx),
          lastTouchBarIdx: curBarIdx,
        ));
        while (zones.length > cap) {
          zones.removeAt(0);
        }
      }
    }

    // Chronological bar-by-bar simulation (exact match to Pine Script execution loop)
    int evCursor = 0;
    bool alertSupTest = false;
    bool alertResTest = false;
    bool alertBullFlip = false;
    bool alertBearFlip = false;

    for (int i = 0; i < chartBars.length; i++) {
      final bar = chartBars[i];
      final aVal = chartAtr[i];

      // 1. Ingest chart TF pivots
      if (chartPiv.pivotHighs[i] != null) {
        upsertZone(chartPiv.pivotHighs[i]!, aVal, true, chartTag, i - rBars, i);
      }
      if (chartPiv.pivotLows[i] != null) {
        upsertZone(chartPiv.pivotLows[i]!, aVal, false, chartTag, i - rBars, i);
      }

      // 2. Ingest non-repainting closed HTF pivots whose close time <= current chart bar time
      while (evCursor < htfEvents.length &&
          htfEvents[evCursor].closedAtMs <= bar.minuteBucketMs) {
        final ev = htfEvents[evCursor];
        if (ev.pivotHigh != null) {
          upsertZone(ev.pivotHigh!, ev.atr, true, ev.tfTag, i, i);
        }
        if (ev.pivotLow != null) {
          upsertZone(ev.pivotLow!, ev.atr, false, ev.tfTag, i, i);
        }
        evCursor++;
      }

      // 3. Live Touch Tracking & Polarity Role Flips
      final isLastBar = (i == chartBars.length - 1);
      final prevClose = i > 0 ? chartBars[i - 1].close : bar.open;
      if (isLastBar) {
        alertSupTest = false;
        alertResTest = false;
        alertBullFlip = false;
        alertBearFlip = false;
      }

      for (final z in zones) {
        final touched = bar.high >= z.bot && bar.low <= z.top;
        if (touched && i > z.lastTouchBarIdx + rBars) {
          z.touches += 1;
          z.lastTouchBarIdx = i;
          if (isLastBar) {
            if (z.isResistance) {
              alertResTest = true;
            } else {
              alertSupTest = true;
            }
          }
        }
        if (flipPolarity) {
          if (z.isResistance && bar.close > z.top && prevClose <= z.top) {
            z.isResistance = false;
            z.flipped = true;
            if (isLastBar) alertBullFlip = true;
          } else if (!z.isResistance && bar.close < z.bot && prevClose >= z.bot) {
            z.isResistance = true;
            z.flipped = true;
            if (isLastBar) alertBearFlip = true;
          }
        }
      }
    }

    // 4. Balanced Per-Side Selection & Visual Spacing Hygiene (on last bar)
    final lastClose = chartBars.last.close;
    final lastAtr = chartAtr.last;
    final minVisualGap = lastAtr > 0 ? lastAtr * 1.1 : lastClose * 0.003;

    List<MtfSrZone> selectSide(bool wantRes) {
      final cands = zones.where((z) {
        final sideOk = wantRes
            ? (z.isResistance && z.top >= lastClose)
            : (!z.isResistance && z.bot <= lastClose);
        return sideOk && z.touches >= minTouches;
      }).toList();
      cands.sort((a, b) => (a.mid - lastClose).abs().compareTo((b.mid - lastClose).abs()));

      final chosen = <MtfSrZone>[];
      for (final z in cands) {
        if (chosen.length >= maxZonesPerSide) break;
        final tooClose = chosen.any((c) => (z.mid - c.mid).abs() < minVisualGap);
        if (!tooClose) {
          chosen.add(z);
        }
      }
      return chosen;
    }

    final resZones = selectSide(true);
    final supZones = selectSide(false);

    double? nearestRes;
    for (final z in resZones) {
      if (nearestRes == null || z.bot < nearestRes) nearestRes = z.bot;
    }
    double? nearestSup;
    for (final z in supZones) {
      if (nearestSup == null || z.top > nearestSup) nearestSup = z.top;
    }

    final resDistPct = (nearestRes != null && lastClose > 0)
        ? double.parse((((nearestRes - lastClose) / lastClose) * 100.0).toStringAsFixed(2))
        : null;
    final supDistPct = (nearestSup != null && lastClose > 0)
        ? double.parse((((nearestSup - lastClose) / lastClose) * 100.0).toStringAsFixed(2))
        : null;

    return MtfSrAnalysis(
      supportZones: supZones,
      resistanceZones: resZones,
      nearestResistance: nearestRes,
      nearestSupport: nearestSup,
      nearestResistanceDistPct: resDistPct,
      nearestSupportDistPct: supDistPct,
      alertSupportTest: alertSupTest,
      alertResistanceTest: alertResTest,
      alertBullBreakout: alertBullFlip,
      alertBearBreakdown: alertBearFlip,
      activeTfTags: activeTags,
      latestAtr: double.parse(lastAtr.toStringAsFixed(3)),
    );
  }
}
