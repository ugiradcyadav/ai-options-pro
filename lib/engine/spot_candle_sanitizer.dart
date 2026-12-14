import 'dart:math' as math;
import 'option_vwap_ema_engine.dart';

class SanitizedSpotSeries {
  final List<SessionOptionBar> cleanBars;
  final bool corruptionDetected;
  final int corruptedBarCount;

  const SanitizedSpotSeries({
    required this.cleanBars,
    required this.corruptionDetected,
    required this.corruptedBarCount,
  });
}

class LiveFormingCandleState {
  int minuteBucketMs;
  double open;
  double high;
  double low;
  double close;
  int volume;
  double? pendingOutlierPrice;
  int pendingOutlierCount;

  LiveFormingCandleState({
    required this.minuteBucketMs,
    required this.open,
    required this.high,
    required this.low,
    required this.close,
    this.volume = 1,
    this.pendingOutlierPrice,
    this.pendingOutlierCount = 0,
  });

  SessionOptionBar toBar() => SessionOptionBar(
        minuteBucketMs: minuteBucketMs,
        open: open,
        high: high,
        low: low,
        close: close,
        barVolume: math.max(1, volume),
      );
}

/// Spot Candle Sanitizer & Real-Time Forming Candle Tracker (Step 20):
/// 1. Deduplicates multiple SPOT rows per 1m bucket (prefers cleaner exchange bars over V=0 spikes)
/// 2. Detects flat-ceiling / flat-floor mixed-tick corruption (stale REST quote mixed with live WS)
/// 3. Immediately clamps corrupted spikes visually while triggering background exchange repair
/// 4. Maintains persistent live forming 1m candle with automatic :00 minute rollover & glitch rejection
class SpotCandleSanitizer {
  SpotCandleSanitizer._();

  static double _median(List<double> xs) {
    if (xs.isEmpty) return 0.0;
    final s = List<double>.from(xs)..sort();
    final mid = s.length ~/ 2;
    return s.length.isOdd ? s[mid] : (s[mid - 1] + s[mid]) * 0.5;
  }

  /// Pure sanitizer & corruption detector for Spot 1m candles (unit-tested).
  static SanitizedSpotSeries sanitizeAndDeduplicateSpotBars(
    List<SessionOptionBar> rawBars,
  ) {
    if (rawBars.isEmpty) {
      return const SanitizedSpotSeries(
        cleanBars: [],
        corruptionDetected: false,
        corruptedBarCount: 0,
      );
    }

    // 1. Deduplicate by 1-minute bucket (prefer genuine exchange volume or tighter realistic range)
    final byMin = <int, SessionOptionBar>{};
    for (final b in rawBars) {
      if (b.close <= 0) continue;
      final k = (b.minuteBucketMs ~/ 60000) * 60000;
      final normalized = SessionOptionBar(
        minuteBucketMs: k,
        open: b.open > 0 ? b.open : b.close,
        high: math.max(b.high > 0 ? b.high : b.close, math.max(b.open > 0 ? b.open : b.close, b.close)),
        low: math.min(b.low > 0 ? b.low : b.close, math.min(b.open > 0 ? b.open : b.close, b.close)),
        close: b.close,
        barVolume: math.max(1, b.barVolume),
        exchangeAtp: b.exchangeAtp,
      );
      final prev = byMin[k];
      if (prev == null) {
        byMin[k] = normalized;
      } else {
        final prevRange = prev.high - prev.low;
        final curRange = normalized.high - normalized.low;
        final curBetterVol = normalized.barVolume > 1 && prev.barVolume <= 1;
        final prevBetterVol = prev.barVolume > 1 && normalized.barVolume <= 1;
        if (curBetterVol || (!prevBetterVol && curRange > 0 && curRange < prevRange)) {
          byMin[k] = normalized;
        }
      }
    }

    final keys = byMin.keys.toList()..sort();
    final dedup = [for (final k in keys) byMin[k]!];
    if (dedup.length < 8) {
      return SanitizedSpotSeries(
        cleanBars: dedup,
        corruptionDetected: false,
        corruptedBarCount: 0,
      );
    }

    // 2. Detect repeated flat ceiling / flat floor spikes (exact signature of stale quote mixed with WS)
    final recentStart = math.max(0, dedup.length - 80);
    final recentSlice = dedup.sublist(recentStart);
    final highBuckets = <int, int>{};
    final lowBuckets = <int, int>{};
    final ranges = <double>[];

    for (final b in recentSlice) {
      ranges.add(math.max(0.1, b.high - b.low));
      // Quantize to 1.0 pt buckets to catch flat ceilings/floors like 26003.3 or 25879.5
      final hk = b.high.round();
      final lk = b.low.round();
      highBuckets[hk] = (highBuckets[hk] ?? 0) + 1;
      lowBuckets[lk] = (lowBuckets[lk] ?? 0) + 1;
    }

    // Compute baseline median 1m range using lower 60% of ranges (so corruption doesn't inflate median)
    final sortedRanges = List<double>.from(ranges)..sort();
    final baseCount = math.max(3, (sortedRanges.length * 0.6).round());
    final typicalRange = math.max(
      dedup.last.close * 0.00035, // ~9 pts on NIFTY
      math.min(_median(sortedRanges.sublist(0, baseCount)), dedup.last.close * 0.0010),
    );

    final suspectHighKeys = <int>{};
    highBuckets.forEach((k, cnt) {
      if (cnt >= 4) suspectHighKeys.add(k);
    });
    final suspectLowKeys = <int>{};
    lowBuckets.forEach((k, cnt) {
      if (cnt >= 4) suspectLowKeys.add(k);
    });

    int badCount = 0;
    final clean = <SessionOptionBar>[];

    for (int i = 0; i < dedup.length; i++) {
      final b = dedup[i];
      final r = b.high - b.low;
      final hk = b.high.round();
      final lk = b.low.round();

      // Local anchor price from neighboring non-suspect endpoints
      final neighPrices = <double>[];
      final loI = math.max(0, i - 4);
      final hiI = math.min(dedup.length - 1, i + 4);
      for (int j = loI; j <= hiI; j++) {
        final nb = dedup[j];
        if (!suspectHighKeys.contains(nb.close.round()) &&
            !suspectLowKeys.contains(nb.close.round())) {
          neighPrices.add(nb.close);
        }
        if (!suspectHighKeys.contains(nb.open.round()) &&
            !suspectLowKeys.contains(nb.open.round())) {
          neighPrices.add(nb.open);
        }
      }
      final anchor = neighPrices.isNotEmpty
          ? _median(neighPrices)
          : (clean.isNotEmpty ? clean.last.close : b.close);

      final hitsFlatCeiling = suspectHighKeys.contains(hk) &&
          (b.high - anchor) > math.max(typicalRange * 1.8, anchor * 0.0014);
      final hitsFlatFloor = suspectLowKeys.contains(lk) &&
          (anchor - b.low) > math.max(typicalRange * 1.8, anchor * 0.0014);
      final absurdRangeNoVol = b.barVolume <= 1 &&
          r > math.max(typicalRange * 4.5, anchor * 0.0032);

      if (hitsFlatCeiling || hitsFlatFloor || absurdRangeNoVol) {
        badCount++;
        // Repair this bar visually around anchor while preserving genuine non-suspect side
        double o = b.open;
        double c = b.close;
        double h = b.high;
        double l = b.low;

        final maxDev = math.max(typicalRange * 1.6, anchor * 0.0012);
        if ((o - anchor).abs() > maxDev ||
            (hitsFlatCeiling && o.round() == hk) ||
            (hitsFlatFloor && o.round() == lk)) {
          o = clean.isNotEmpty ? clean.last.close : anchor;
        }
        if ((c - anchor).abs() > maxDev ||
            (hitsFlatCeiling && c.round() == hk) ||
            (hitsFlatFloor && c.round() == lk)) {
          c = anchor;
        }
        if ((h - math.max(o, c)) > maxDev || hitsFlatCeiling) {
          h = math.max(o, c) + math.min(typicalRange * 0.35, anchor * 0.00025);
        }
        if ((math.min(o, c) - l) > maxDev || hitsFlatFloor) {
          l = math.min(o, c) - math.min(typicalRange * 0.35, anchor * 0.00025);
        }
        h = math.max(h, math.max(o, c));
        l = math.min(l, math.min(o, c));

        clean.add(SessionOptionBar(
          minuteBucketMs: b.minuteBucketMs,
          open: double.parse(o.toStringAsFixed(2)),
          high: double.parse(h.toStringAsFixed(2)),
          low: double.parse(l.toStringAsFixed(2)),
          close: double.parse(c.toStringAsFixed(2)),
          barVolume: b.barVolume,
          exchangeAtp: b.exchangeAtp,
        ));
      } else {
        clean.add(b);
      }
    }

    return SanitizedSpotSeries(
      cleanBars: clean,
      corruptionDetected: badCount >= 3,
      corruptedBarCount: badCount,
    );
  }

  /// Pure real-time forming candle updater (unit-tested):
  /// - Rejects single-tick stale outlier jumps (> 0.45% instant jump unless confirmed twice)
  /// - Rolls over cleanly into a new 1m candle at every `:00` minute boundary
  /// - Preserves intrabar High & Low across live ticks
  static ({List<SessionOptionBar> bars, LiveFormingCandleState? nextState, bool rejectedGlitch})
      mergeLiveFormingTick({
    required List<SessionOptionBar> baseBars,
    required double livePrice,
    required int nowMs,
    LiveFormingCandleState? currentState,
  }) {
    final out = baseBars
        .map((b) => SessionOptionBar(
              minuteBucketMs: b.minuteBucketMs,
              open: b.open,
              high: b.high,
              low: b.low,
              close: b.close,
              barVolume: b.barVolume,
              exchangeAtp: b.exchangeAtp,
            ))
        .toList();

    if (livePrice <= 0) {
      return (bars: out, nextState: currentState, rejectedGlitch: false);
    }

    final nowBucket = (nowMs ~/ 60000) * 60000;
    final refPrice = currentState?.close ?? (out.isNotEmpty ? out.last.close : livePrice);

    // Single-tick outlier glitch filter (stops stale REST/WS ping-pong spikes!)
    final jumpPct = refPrice > 0 ? ((livePrice - refPrice).abs() / refPrice) : 0.0;
    if (jumpPct > 0.0045 && currentState != null) {
      final samePending = currentState.pendingOutlierPrice != null &&
          ((livePrice - currentState.pendingOutlierPrice!).abs() / livePrice) < 0.0015;
      if (!samePending || currentState.pendingOutlierCount < 1) {
        currentState.pendingOutlierPrice = livePrice;
        currentState.pendingOutlierCount = samePending ? (currentState.pendingOutlierCount + 1) : 1;
        // Return existing bars without corrupting them with the glitch tick
        _overlayFormingIntoList(out, currentState);
        return (bars: out, nextState: currentState, rejectedGlitch: true);
      }
      // Confirmed on consecutive ticks -> accept genuine flash move
      currentState.pendingOutlierPrice = null;
      currentState.pendingOutlierCount = 0;
    } else if (currentState != null) {
      currentState.pendingOutlierPrice = null;
      currentState.pendingOutlierCount = 0;
    }

    LiveFormingCandleState next;
    if (currentState == null || nowBucket > currentState.minuteBucketMs) {
      // Check if baseBars already has this minute bucket
      if (out.isNotEmpty && out.last.minuteBucketMs == nowBucket) {
        final b = out.last;
        next = LiveFormingCandleState(
          minuteBucketMs: nowBucket,
          open: b.open,
          high: math.max(b.high, livePrice),
          low: math.min(b.low, livePrice),
          close: livePrice,
          volume: b.barVolume,
        );
      } else {
        final openPx = currentState?.close ?? (out.isNotEmpty ? out.last.close : livePrice);
        next = LiveFormingCandleState(
          minuteBucketMs: nowBucket,
          open: openPx,
          high: math.max(openPx, livePrice),
          low: math.min(openPx, livePrice),
          close: livePrice,
          volume: 1,
        );
      }
    } else {
      // Same minute -> persist intrabar High/Low & update Close
      next = LiveFormingCandleState(
        minuteBucketMs: currentState.minuteBucketMs,
        open: currentState.open,
        high: math.max(currentState.high, livePrice),
        low: math.min(currentState.low, livePrice),
        close: livePrice,
        volume: currentState.volume,
      );
    }

    _overlayFormingIntoList(out, next);
    return (bars: out, nextState: next, rejectedGlitch: false);
  }

  static void _overlayFormingIntoList(
    List<SessionOptionBar> list,
    LiveFormingCandleState st,
  ) {
    if (list.isEmpty) {
      list.add(st.toBar());
      return;
    }
    if (list.last.minuteBucketMs == st.minuteBucketMs) {
      final last = list.last;
      last.high = math.max(last.high, st.high);
      last.low = math.min(last.low, st.low);
      last.close = st.close;
    } else if (st.minuteBucketMs > list.last.minuteBucketMs) {
      list.add(st.toBar());
    }
  }
}
