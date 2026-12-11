import 'dart:math' as math;
import 'option_vwap_ema_engine.dart';

class WilliamsFractalPoint {
  final int barIndex;
  final int timestampMs;
  final double price;
  final bool isHigh;

  const WilliamsFractalPoint({
    required this.barIndex,
    required this.timestampMs,
    required this.price,
    required this.isHigh,
  });
}

class WilliamsFractalResult {
  final int requestedLeftBars;
  final int effectiveLeftBars;
  final int rightBars;
  final List<WilliamsFractalPoint> swingHighs;
  final List<WilliamsFractalPoint> swingLows;
  final List<double> resistanceLevels;
  final List<double> supportLevels;

  const WilliamsFractalResult({
    required this.requestedLeftBars,
    required this.effectiveLeftBars,
    required this.rightBars,
    required this.swingHighs,
    required this.swingLows,
    required this.resistanceLevels,
    required this.supportLevels,
  });

  WilliamsFractalPoint? get lastSwingHigh =>
      swingHighs.isNotEmpty ? swingHighs.last : null;

  WilliamsFractalPoint? get lastSwingLow =>
      swingLows.isNotEmpty ? swingLows.last : null;

  static const empty = WilliamsFractalResult(
    requestedLeftBars: 25,
    effectiveLeftBars: 0,
    rightBars: 2,
    swingHighs: [],
    swingLows: [],
    resistanceLevels: [],
    supportLevels: [],
  );
}

/// Asymmetric Williams Fractal Swing High / Swing Low Detector:
/// Default: [leftBars] = 25 (scans 25 candles to the left to identify true major swings)
///          [rightBars] = 2 (confirms pivot quickly in live trading without 25-bar lag).
class WilliamsFractalEngine {
  WilliamsFractalEngine._();

  static WilliamsFractalResult detect(
    List<SessionOptionBar> bars, {
    int leftBars = 25,
    int rightBars = 2,
    int maxLevelsPerSide = 2,
  }) {
    final reqLeft = leftBars.clamp(2, 60).toInt();
    final rBars = rightBars.clamp(1, 5).toInt();
    if (bars.length < rBars + 3) {
      return WilliamsFractalResult(
        requestedLeftBars: reqLeft,
        effectiveLeftBars: 0,
        rightBars: rBars,
        swingHighs: const [],
        swingLows: const [],
        resistanceLevels: const [],
        supportLevels: const [],
      );
    }

    // Early morning graceful adaptation when fewer than reqLeft+rBars+1 bars exist
    final effLeft = math.max(2, math.min(reqLeft, bars.length - rBars - 1));
    final highs = <WilliamsFractalPoint>[];
    final lows = <WilliamsFractalPoint>[];

    for (int i = effLeft; i <= bars.length - 1 - rBars; i++) {
      final curH = bars[i].high;
      final curL = bars[i].low;
      if (curH <= 0 || curL <= 0) continue;

      bool isSwingHigh = true;
      bool strictlyAboveSomeLeft = false;
      for (int k = 1; k <= effLeft; k++) {
        final lh = bars[i - k].high;
        if (curH < lh) {
          isSwingHigh = false;
          break;
        }
        if (curH > lh) strictlyAboveSomeLeft = true;
      }
      if (isSwingHigh && strictlyAboveSomeLeft) {
        for (int r = 1; r <= rBars; r++) {
          if (curH <= bars[i + r].high) {
            isSwingHigh = false;
            break;
          }
        }
      } else {
        isSwingHigh = false;
      }

      bool isSwingLow = true;
      bool strictlyBelowSomeLeft = false;
      for (int k = 1; k <= effLeft; k++) {
        final ll = bars[i - k].low;
        if (curL > ll) {
          isSwingLow = false;
          break;
        }
        if (curL < ll) strictlyBelowSomeLeft = true;
      }
      if (isSwingLow && strictlyBelowSomeLeft) {
        for (int r = 1; r <= rBars; r++) {
          if (curL >= bars[i + r].low) {
            isSwingLow = false;
            break;
          }
        }
      } else {
        isSwingLow = false;
      }

      if (isSwingHigh) {
        highs.add(WilliamsFractalPoint(
          barIndex: i,
          timestampMs: bars[i].minuteBucketMs,
          price: double.parse(curH.toStringAsFixed(2)),
          isHigh: true,
        ));
      }
      if (isSwingLow) {
        lows.add(WilliamsFractalPoint(
          barIndex: i,
          timestampMs: bars[i].minuteBucketMs,
          price: double.parse(curL.toStringAsFixed(2)),
          isHigh: false,
        ));
      }
    }

    // Extract most recent distinct Swing Highs (Resistance) & Swing Lows (Support)
    final refPrice = bars.last.close > 0 ? bars.last.close : 1.0;
    final tol = math.max(0.50, refPrice * 0.004);

    List<double> pickRecentLevels(List<WilliamsFractalPoint> pts) {
      final out = <double>[];
      for (int i = pts.length - 1; i >= 0; i--) {
        final p = pts[i].price;
        if (!out.any((e) => (e - p).abs() <= tol)) {
          out.add(p);
          if (out.length >= maxLevelsPerSide) break;
        }
      }
      return out;
    }

    return WilliamsFractalResult(
      requestedLeftBars: reqLeft,
      effectiveLeftBars: effLeft,
      rightBars: rBars,
      swingHighs: highs,
      swingLows: lows,
      resistanceLevels: pickRecentLevels(highs),
      supportLevels: pickRecentLevels(lows),
    );
  }
}
