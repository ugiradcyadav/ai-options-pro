import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/angel_smartapi_engine.dart';
import '../data/expiry_historical_backfill_engine.dart';
import '../data/forever_db.dart';
import '../data/market_data_engine.dart';
import 'option_vwap_ema_engine.dart';

typedef KronosJson = Map<String, dynamic>;

enum KronosMiniBias {
  bullish,
  bearish,
  neutral;

  String get label {
    switch (this) {
      case KronosMiniBias.bullish:
        return 'BULLISH_BIAS';
      case KronosMiniBias.bearish:
        return 'BEARISH_BIAS';
      case KronosMiniBias.neutral:
        return 'NEUTRAL';
    }
  }

  String get shortLabel {
    switch (this) {
      case KronosMiniBias.bullish:
        return 'BULLISH';
      case KronosMiniBias.bearish:
        return 'BEARISH';
      case KronosMiniBias.neutral:
        return 'NEUTRAL';
    }
  }
}

class KronosNativeForecast {
  final int timestampMs;
  final int candleTsMs;
  final String timeframe; // '1m' | '5m'
  final double refClose;
  final double predOpen;
  final double predHigh;
  final double predLow;
  final double predClose;
  final double expectedMovePct;
  final String precision;

  const KronosNativeForecast({
    required this.timestampMs,
    this.candleTsMs = 0,
    this.timeframe = '1m',
    required this.refClose,
    required this.predOpen,
    required this.predHigh,
    required this.predLow,
    required this.predClose,
    required this.expectedMovePct,
    required this.precision,
  });
}

class KronosMiniVerdict {
  final UnderlyingIndex index;
  final int timestampMs;
  final int closedCandleTsMs;
  final String timeframe; // '1m' | '5m'
  final KronosMiniBias bias;
  final double confidencePct;
  final double rawConfidencePct;
  final double regimeTrustWeight;
  final double trendScore;
  final double volExpansionScore;
  final double flowAlignmentScore;
  final bool vwapEmaAligned;
  final bool nativeOnnxActive;
  final String modelBadge;
  final String regimeTag;
  final String summaryLine;
  final List<String> diagnostics;
  final KronosNativeForecast? nativeForecast;

  const KronosMiniVerdict({
    required this.index,
    required this.timestampMs,
    this.closedCandleTsMs = 0,
    this.timeframe = '1m',
    required this.bias,
    required this.confidencePct,
    this.rawConfidencePct = 50.0,
    this.regimeTrustWeight = 1.0,
    required this.trendScore,
    required this.volExpansionScore,
    required this.flowAlignmentScore,
    required this.vwapEmaAligned,
    required this.nativeOnnxActive,
    required this.modelBadge,
    required this.regimeTag,
    required this.summaryLine,
    required this.diagnostics,
    this.nativeForecast,
  });

  KronosJson toJson() => {
        'index': index.label,
        'timestamp_ms': timestampMs,
        'closed_candle_ts_ms': closedCandleTsMs,
        'timeframe': timeframe,
        'bias': bias.label,
        'confidence_pct': confidencePct,
        'raw_confidence_pct': rawConfidencePct,
        'regime_trust_weight': regimeTrustWeight,
        'trend_score': trendScore,
        'vol_expansion_score': volExpansionScore,
        'flow_alignment_score': flowAlignmentScore,
        'vwap_ema_aligned': vwapEmaAligned,
        'native_onnx_active': nativeOnnxActive,
        'model_badge': modelBadge,
        'regime_tag': regimeTag,
      };
}

class KronosCalibrationParams {
  final double plattA;
  final double plattB;
  final Map<String, double> regimeTrustWeights;
  final int totalScored;
  final int scored1m;
  final int scored5m;
  final double hitRate1mPct;
  final double hitRate5mPct;
  final int directionalScored1m;
  final int directionalScored5m;
  final int neutralScoredCount;
  final double directionalHitRate1mPct;
  final double directionalHitRate5mPct;
  final double avgBrierScore;
  final double avgAbsErrorPts;
  final int lastRecalibratedMs;

  const KronosCalibrationParams({
    this.plattA = 1.0,
    this.plattB = 0.0,
    this.regimeTrustWeights = const {},
    this.totalScored = 0,
    this.scored1m = 0,
    this.scored5m = 0,
    this.hitRate1mPct = 0.0,
    this.hitRate5mPct = 0.0,
    this.directionalScored1m = 0,
    this.directionalScored5m = 0,
    this.neutralScoredCount = 0,
    this.directionalHitRate1mPct = 0.0,
    this.directionalHitRate5mPct = 0.0,
    this.avgBrierScore = 0.25,
    this.avgAbsErrorPts = 0.0,
    this.lastRecalibratedMs = 0,
  });

  double trustForRegime(String regimeTag) =>
      (regimeTrustWeights[regimeTag] ?? 1.0).clamp(0.60, 1.25).toDouble();

  Map<String, dynamic> toJson() => {
        'plattA': plattA,
        'plattB': plattB,
        'regimeTrustWeights': regimeTrustWeights,
        'totalScored': totalScored,
        'scored1m': scored1m,
        'scored5m': scored5m,
        'hitRate1mPct': hitRate1mPct,
        'hitRate5mPct': hitRate5mPct,
        'directionalScored1m': directionalScored1m,
        'directionalScored5m': directionalScored5m,
        'neutralScoredCount': neutralScoredCount,
        'directionalHitRate1mPct': directionalHitRate1mPct,
        'directionalHitRate5mPct': directionalHitRate5mPct,
        'avgBrierScore': avgBrierScore,
        'avgAbsErrorPts': avgAbsErrorPts,
        'lastRecalibratedMs': lastRecalibratedMs,
      };

  factory KronosCalibrationParams.fromJson(Map<String, dynamic> m) {
    final rawReg = m['regimeTrustWeights'];
    final regMap = <String, double>{};
    if (rawReg is Map) {
      rawReg.forEach((k, v) {
        final d = (v as num?)?.toDouble();
        if (d != null && d > 0) regMap[k.toString()] = d.clamp(0.60, 1.25).toDouble();
      });
    }
    return KronosCalibrationParams(
      plattA: ((m['plattA'] as num?)?.toDouble() ?? 1.0).clamp(0.35, 3.0).toDouble(),
      plattB: ((m['plattB'] as num?)?.toDouble() ?? 0.0).clamp(-2.0, 2.0).toDouble(),
      regimeTrustWeights: regMap,
      totalScored: (m['totalScored'] as num?)?.toInt() ?? 0,
      scored1m: (m['scored1m'] as num?)?.toInt() ?? 0,
      scored5m: (m['scored5m'] as num?)?.toInt() ?? 0,
      hitRate1mPct: (m['hitRate1mPct'] as num?)?.toDouble() ?? 0.0,
      hitRate5mPct: (m['hitRate5mPct'] as num?)?.toDouble() ?? 0.0,
      directionalScored1m: (m['directionalScored1m'] as num?)?.toInt() ?? 0,
      directionalScored5m: (m['directionalScored5m'] as num?)?.toInt() ?? 0,
      neutralScoredCount: (m['neutralScoredCount'] as num?)?.toInt() ?? 0,
      directionalHitRate1mPct: (m['directionalHitRate1mPct'] as num?)?.toDouble() ?? 0.0,
      directionalHitRate5mPct: (m['directionalHitRate5mPct'] as num?)?.toDouble() ?? 0.0,
      avgBrierScore: (m['avgBrierScore'] as num?)?.toDouble() ?? 0.25,
      avgAbsErrorPts: (m['avgAbsErrorPts'] as num?)?.toDouble() ?? 0.0,
      lastRecalibratedMs: (m['lastRecalibratedMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class KronosScoredRecord {
  final String predId;
  final String indexName;
  final String timeframe;
  final int candleTsMs;
  final double refClose;
  final String predDirection;
  final double predClose;
  final double rawConfidence;
  final double calibratedConfidence;
  final String regimeTag;
  final double actualClose;
  final String actualDirection;
  final bool hit;
  final double absErrorPts;
  final double brierScore;

  const KronosScoredRecord({
    required this.predId,
    required this.indexName,
    required this.timeframe,
    required this.candleTsMs,
    required this.refClose,
    required this.predDirection,
    required this.predClose,
    required this.rawConfidence,
    required this.calibratedConfidence,
    required this.regimeTag,
    required this.actualClose,
    required this.actualDirection,
    required this.hit,
    required this.absErrorPts,
    required this.brierScore,
  });
}

/// Real bundled NeoQuasar/Kronos-mini (4.1M params, FP32 ONNX) + FP64 microstructure fusion.
/// STRICT CANDLE-CLOSE DISCIPLINE:
/// - Predicts strictly on closed 1m and closed 5m spot candles (never repaints on intra-minute live ticks).
/// - Saves every 1m & 5m prediction to SQLite (`kronos_predictions`), auto-scores on next candle close,
///   and recalibrates Platt confidence + Per-Regime Trust Weights from empirical hit-rates.
class KronosMiniEngine {
  static final KronosMiniEngine instance = KronosMiniEngine._();
  KronosMiniEngine._();

  static const MethodChannel _channel =
      MethodChannel('com.sadhuai.trading/kronos_mini');
  static const String _kCalibStateKey = 'kronos_recalibration_v1';

  final Map<String, KronosMiniVerdict> _closedVerdictByKey = {}; // '${idx.name}|1m' or '|5m'
  final Map<String, int> _lastEvaluatedCandleTs = {};
  final Map<String, KronosNativeForecast> _nativeCacheByKey = {};
  final Set<String> _inferringKeys = {};
  final Set<String> _scoringInFlight = {};

  KronosCalibrationParams calibration = const KronosCalibrationParams();
  final ValueNotifier<int> statsNotifier = ValueNotifier<int>(0);

  bool _checkedNativeBundle = false;
  bool _calibLoaded = false;
  bool isNativeBundlePresent = false;
  String bundledMetaSummary = 'NeoQuasar/Kronos-mini (FP32 ONNX • 1m+5m Close)';
  int _scoredSinceLastRecal = 0;

  KronosMiniVerdict? latestFor(UnderlyingIndex index, {String timeframe = '1m'}) =>
      _closedVerdictByKey['${index.name}|$timeframe'];

  @visibleForTesting
  void resetForTest() {
    _closedVerdictByKey.clear();
    _lastEvaluatedCandleTs.clear();
    _nativeCacheByKey.clear();
    _inferringKeys.clear();
    _scoringInFlight.clear();
    calibration = const KronosCalibrationParams();
    _scoredSinceLastRecal = 0;
    statsNotifier.value++;
  }

  Future<void> loadCalibrationFromDb() async {
    if (_calibLoaded) return;
    _calibLoaded = true;
    try {
      final raw = await ForeverDatabase.instance.loadMlCalibrationState(_kCalibStateKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          calibration = KronosCalibrationParams.fromJson(decoded);
          statsNotifier.value++;
        }
      }
    } catch (_err, _st) {
      AppErrorLogger.record('kronos_mini_engine', _err, _st);
    }
  }

  Future<void> probeNativeBundle() async {
    if (_checkedNativeBundle) return;
    _checkedNativeBundle = true;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('info');
      if (res != null && res['bundled'] == true) {
        isNativeBundlePresent = true;
        final prec = (res['precision'] ?? 'FP32').toString();
        bundledMetaSummary = 'NeoQuasar/Kronos-mini 4.1M ($prec ONNX • 1m+5m Close)';
      }
    } catch (_err, _st) {
      AppErrorLogger.record('kronos_mini_engine', _err, _st);
    }
  }

  /// Aggregates closed 1-minute spot bars into strictly CLOSED 5-minute spot bars.
  static List<OneMinEnrichedBar> aggregateClosed5mBars(
    List<OneMinEnrichedBar> closed1mBars,
  ) {
    final sorted = closed1mBars
        .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
        .toList()
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    if (sorted.isEmpty) return const [];

    final byBucket = <int, List<OneMinEnrichedBar>>{};
    for (final b in sorted) {
      final bucket = (b.timestampMs ~/ 300000) * 300000;
      byBucket.putIfAbsent(bucket, () => <OneMinEnrichedBar>[]).add(b);
    }
    final keys = byBucket.keys.toList()..sort();
    final latest1mTs = sorted.last.timestampMs;
    final out = <OneMinEnrichedBar>[];

    for (final k in keys) {
      final grp = byBucket[k]!;
      // A 5m candle is CLOSED when we have a later bucket OR minute 4 of this bucket is present
      final isClosed = (k + 300000) <= latest1mTs ||
          grp.length >= 5 ||
          ((grp.last.timestampMs - k) >= 240000);
      if (!isClosed || grp.length < 3) continue;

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
        timestampMs: k, // Canonical 5m bucket open timestamp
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

  /// Applies Platt calibration + Per-Regime Trust multiplier to raw Kronos confidence (50..96%).
  static double applyCalibration({
    required double rawConfidencePct,
    required String regimeTag,
    required KronosCalibrationParams params,
  }) {
    final pRaw = (rawConfidencePct / 100.0).clamp(0.50, 0.96).toDouble();
    final logit = math.log(pRaw / math.max(1e-6, 1.0 - pRaw));
    final scaledLogit = params.plattA * logit + params.plattB;
    final pCal = 1.0 / (1.0 + math.exp(-scaledLogit.clamp(-6.0, 6.0)));
    final trust = params.trustForRegime(regimeTag);
    final adjusted = 0.50 + ((pCal - 0.50) * trust);
    return double.parse((adjusted * 100.0).clamp(45.0, 96.0).toStringAsFixed(1));
  }

  /// Pure recalibration solver (unit-tested): fits Platt scaling & Per-Regime Trust Weights
  /// from real scored 1m/5m Kronos predictions.
  static KronosCalibrationParams fitCalibrationFromScored(
    List<KronosScoredRecord> scored, {
    int? nowMs,
  }) {
    if (scored.isEmpty) return const KronosCalibrationParams();

    int n1m = 0, hits1m = 0, n5m = 0, hits5m = 0;
    int dir1m = 0, dirHits1m = 0, dir5m = 0, dirHits5m = 0, neutralCnt = 0;
    double brierSum = 0.0;
    double errSum = 0.0;
    final regHits = <String, int>{};
    final regTotals = <String, int>{};
    final directionalOnly = <KronosScoredRecord>[];

    for (final s in scored) {
      brierSum += s.brierScore;
      errSum += s.absErrorPts;
      final isDir = s.predDirection == 'BULLISH_BIAS' ||
          s.predDirection == 'BEARISH_BIAS';
      if (isDir) {
        directionalOnly.add(s);
      } else {
        neutralCnt++;
      }
      if (s.timeframe == '5m') {
        n5m++;
        if (s.hit) hits5m++;
        if (isDir) {
          dir5m++;
          if (s.hit) dirHits5m++;
        }
      } else {
        n1m++;
        if (s.hit) hits1m++;
        if (isDir) {
          dir1m++;
          if (s.hit) dirHits1m++;
        }
      }
      // Regime trust weights learn strictly from directional calls when available (no NEUTRAL inflation)
      if (isDir) {
        regTotals[s.regimeTag] = (regTotals[s.regimeTag] ?? 0) + 1;
        if (s.hit) regHits[s.regimeTag] = (regHits[s.regimeTag] ?? 0) + 1;
      }
    }

    // Fit 1D logistic (Platt) calibration strictly on directional calls (no flat NEUTRAL bias)
    final plattSet = directionalOnly.length >= 8 ? directionalOnly : scored;
    double a = 1.0;
    double b = 0.0;
    if (plattSet.length >= 8) {
      const double lr = 0.08;
      for (int iter = 0; iter < 40; iter++) {
        double gradA = 0.0;
        double gradB = 0.0;
        for (final s in plattSet) {
          final pRaw = (s.rawConfidence / 100.0).clamp(0.50, 0.96).toDouble();
          final x = math.log(pRaw / math.max(1e-6, 1.0 - pRaw));
          final y = s.hit ? 1.0 : 0.0;
          final pred = 1.0 / (1.0 + math.exp(-(a * x + b).clamp(-6.0, 6.0)));
          final diff = pred - y;
          gradA += diff * x;
          gradB += diff;
        }
        a = (a - lr * (gradA / plattSet.length + 0.02 * (a - 1.0))).clamp(0.35, 2.5).toDouble();
        b = (b - lr * (gradB / plattSet.length + 0.02 * b)).clamp(-1.5, 1.5).toDouble();
      }
    }

    // Empirical Bayes per-regime trust weight (shrinks toward 1.0 when regime sample count is small)
    final regWeights = <String, double>{};
    regTotals.forEach((reg, cnt) {
      final hits = regHits[reg] ?? 0;
      final empiricalRate = (hits + 3.0) / (cnt + 6.0); // Beta(3,3) prior centered at 0.50
      final weight = (0.60 + ((empiricalRate - 0.35) / 0.45) * 0.65).clamp(0.60, 1.25).toDouble();
      regWeights[reg] = double.parse(weight.toStringAsFixed(3));
    });

    return KronosCalibrationParams(
      plattA: double.parse(a.toStringAsFixed(4)),
      plattB: double.parse(b.toStringAsFixed(4)),
      regimeTrustWeights: regWeights,
      totalScored: scored.length,
      scored1m: n1m,
      scored5m: n5m,
      hitRate1mPct: n1m > 0 ? double.parse(((hits1m / n1m) * 100.0).toStringAsFixed(1)) : 0.0,
      hitRate5mPct: n5m > 0 ? double.parse(((hits5m / n5m) * 100.0).toStringAsFixed(1)) : 0.0,
      directionalScored1m: dir1m,
      directionalScored5m: dir5m,
      neutralScoredCount: neutralCnt,
      directionalHitRate1mPct: dir1m > 0 ? double.parse(((dirHits1m / dir1m) * 100.0).toStringAsFixed(1)) : 0.0,
      directionalHitRate5mPct: dir5m > 0 ? double.parse(((dirHits5m / dir5m) * 100.0).toStringAsFixed(1)) : 0.0,
      avgBrierScore: double.parse((brierSum / scored.length).toStringAsFixed(4)),
      avgAbsErrorPts: double.parse((errSum / scored.length).toStringAsFixed(2)),
      lastRecalibratedMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// Pure scorer for a single matured prediction against the next closed candle's actual close.
  static KronosScoredRecord scorePrediction({
    required String predId,
    required String indexName,
    required String timeframe,
    required int candleTsMs,
    required double refClose,
    required String predDirection,
    required double predClose,
    required double rawConfidence,
    required double calibratedConfidence,
    required String regimeTag,
    required double actualClose,
  }) {
    final diff = actualClose - refClose;
    final actualDir = diff > 0.05
        ? 'BULLISH_BIAS'
        : (diff < -0.05 ? 'BEARISH_BIAS' : 'NEUTRAL');
    final bool hit = predDirection == 'NEUTRAL'
        ? diff.abs() <= math.max(1.5, refClose * 0.0005)
        : (predDirection == actualDir);
    final prob = (calibratedConfidence / 100.0).clamp(0.05, 0.99).toDouble();
    final y = hit ? 1.0 : 0.0;
    final brier = (prob - y) * (prob - y);
    final absErr = (predClose - actualClose).abs();

    return KronosScoredRecord(
      predId: predId,
      indexName: indexName,
      timeframe: timeframe,
      candleTsMs: candleTsMs,
      refClose: refClose,
      predDirection: predDirection,
      predClose: predClose,
      rawConfidence: rawConfidence,
      calibratedConfidence: calibratedConfidence,
      regimeTag: regimeTag,
      actualClose: actualClose,
      actualDirection: actualDir,
      hit: hit,
      absErrorPts: double.parse(absErr.toStringAsFixed(2)),
      brierScore: double.parse(brier.toStringAsFixed(4)),
    );
  }

  void _triggerNativeOnClosedCandle({
    required UnderlyingIndex index,
    required String timeframe,
    required List<OneMinEnrichedBar> closedBars,
  }) {
    if (closedBars.length < 16) return;
    final lastTs = closedBars.last.timestampMs;
    final cacheKey = '${index.name}|$timeframe';
    final existing = _nativeCacheByKey[cacheKey];
    // Strictly ONCE per closed candle timestamp (never re-run on live ticks!)
    if ((existing != null && existing.candleTsMs == lastTs) ||
        _inferringKeys.contains(cacheKey)) {
      return;
    }
    _inferringKeys.add(cacheKey);

    unawaited(() async {
      try {
        await probeNativeBundle();
        const int fixedSeqLen = 64;
        final rawWindow = closedBars.length > fixedSeqLen
            ? closedBars.sublist(closedBars.length - fixedSeqLen)
            : closedBars;
        final window = <OneMinEnrichedBar>[
          for (int p = rawWindow.length; p < fixedSeqLen; p++) rawWindow.first,
          ...rawWindow,
        ];
        final ohlcvFlat = <double>[];
        final stampsFlat = <int>[];
        for (final b in window) {
          final vol = b.intervalVolume.toDouble();
          final amt = b.close * vol;
          ohlcvFlat.addAll([b.open, b.high, b.low, b.close, vol, amt]);
          final ist = DateTime.fromMillisecondsSinceEpoch(b.timestampMs, isUtc: true)
              .add(const Duration(hours: 5, minutes: 30));
          stampsFlat.addAll([
            ist.minute,
            ist.hour,
            ist.weekday - 1,
            ist.day,
            ist.month,
          ]);
        }

        final pred = await _channel.invokeMapMethod<String, dynamic>('predict', {
          'ohlcv': ohlcvFlat,
          'stamps': stampsFlat,
          'seqLen': window.length,
        });
        if (pred != null) {
          isNativeBundlePresent = true;
          final refClose = window.last.close;
          final pClose = (pred['close'] as num?)?.toDouble() ?? refClose;
          final pOpen = (pred['open'] as num?)?.toDouble() ?? refClose;
          final pHigh = (pred['high'] as num?)?.toDouble() ?? pClose;
          final pLow = (pred['low'] as num?)?.toDouble() ?? pClose;
          final movePct = refClose > 0
              ? ((pClose - refClose) / refClose) * 100.0
              : 0.0;
          _nativeCacheByKey[cacheKey] = KronosNativeForecast(
            timestampMs: DateTime.now().millisecondsSinceEpoch,
            candleTsMs: lastTs,
            timeframe: timeframe,
            refClose: refClose,
            predOpen: pOpen,
            predHigh: pHigh,
            predLow: pLow,
            predClose: pClose,
            expectedMovePct: double.parse(movePct.toStringAsFixed(4)),
            precision: (pred['precision'] ?? 'FP32').toString(),
          );
          statsNotifier.value++;
        }
      } catch (_err, _st) {
        AppErrorLogger.record('kronos_mini_engine', _err, _st);
      } finally {
        _inferringKeys.remove(cacheKey);
      }
    }());
  }

  /// Main closed-candle lifecycle entry point called by AppState whenever DB spot bars update:
  /// 1) Scores matured 1m & 5m predictions against newly closed candles
  /// 2) Generates & persists strictly 1 prediction per new closed 1m & 5m candle
  /// 3) Auto-recalibrates Platt + Regime Trust Weights every 10 newly scored predictions
  Future<void> processClosedSpotBars({
    required UnderlyingIndex index,
    required List<OneMinEnrichedBar> recentSpotBars,
    required List<StrikeRowSnapshot> chainRows,
  }) async {
    await loadCalibrationFromDb();
    final bars1m = recentSpotBars
        .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
        .toList()
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    if (bars1m.length < 4) return;

    await _processTimeframeClosedBars(
      index: index,
      timeframe: '1m',
      bars: bars1m,
      chainRows: chainRows,
    );

    final bars5m = aggregateClosed5mBars(bars1m);
    if (bars5m.length >= 4) {
      await _processTimeframeClosedBars(
        index: index,
        timeframe: '5m',
        bars: bars5m,
        chainRows: chainRows,
      );
    }
  }

  Future<void> _processTimeframeClosedBars({
    required UnderlyingIndex index,
    required String timeframe,
    required List<OneMinEnrichedBar> bars,
    required List<StrikeRowSnapshot> chainRows,
  }) async {
    final key = '${index.name}|$timeframe';
    final latestBar = bars.last;
    final lastTs = latestBar.timestampMs;

    // 1. Score any pending predictions whose target next candle has now closed
    if (!_scoringInFlight.contains(key)) {
      _scoringInFlight.add(key);
      try {
        final pending = await ForeverDatabase.instance.loadPendingKronosPredictions(
          indexName: index.label,
          timeframe: timeframe,
        );
        final byTs = <int, OneMinEnrichedBar>{
          for (final b in bars) b.timestampMs: b,
        };
        final stepMs = timeframe == '5m' ? 300000 : 60000;
        int newlyScored = 0;

        for (final row in pending) {
          final predCandleTs = (row['candle_ts_ms'] as num?)?.toInt() ?? 0;
          final targetTs = predCandleTs + stepMs;
          // Find exact next closed candle or earliest closed candle after predCandleTs
          OneMinEnrichedBar? actualBar = byTs[targetTs];
          if (actualBar == null) {
            for (final b in bars) {
              if (b.timestampMs > predCandleTs && b.timestampMs <= targetTs + stepMs) {
                actualBar = b;
                break;
              }
            }
          }
          if (actualBar == null) continue;

          final scored = scorePrediction(
            predId: (row['pred_id'] ?? '').toString(),
            indexName: index.label,
            timeframe: timeframe,
            candleTsMs: predCandleTs,
            refClose: (row['ref_close'] as num?)?.toDouble() ?? actualBar.open,
            predDirection: (row['pred_direction'] ?? 'NEUTRAL').toString(),
            predClose: (row['pred_close'] as num?)?.toDouble() ?? actualBar.close,
            rawConfidence: (row['raw_confidence'] as num?)?.toDouble() ?? 50.0,
            calibratedConfidence:
                (row['calibrated_confidence'] as num?)?.toDouble() ?? 50.0,
            regimeTag: (row['regime_tag'] ?? 'BALANCED_FLOW').toString(),
            actualClose: actualBar.close,
          );
          await ForeverDatabase.instance.markKronosPredictionScored(
            predId: scored.predId,
            actualClose: scored.actualClose,
            actualDirection: scored.actualDirection,
            hit: scored.hit,
            absErrorPts: scored.absErrorPts,
            brierScore: scored.brierScore,
            scoredAtMs: DateTime.now().millisecondsSinceEpoch,
          );
          newlyScored++;
        }

        if (newlyScored > 0) {
          _scoredSinceLastRecal += newlyScored;
          if (_scoredSinceLastRecal >= 10 || calibration.totalScored == 0) {
            _scoredSinceLastRecal = 0;
            await recalibrateFromLedger();
          } else {
            statsNotifier.value++;
          }
        }
      } catch (_err, _st) {
        AppErrorLogger.record('kronos_mini_engine', _err, _st);
      } finally {
        _scoringInFlight.remove(key);
      }
    }

    // 2. Only emit a NEW prediction when a NEW closed candle timestamp arrives (no intra-candle tick repaint!)
    if (_lastEvaluatedCandleTs[key] == lastTs) return;
    _lastEvaluatedCandleTs[key] = lastTs;

    final verdict = _computeClosedCandleVerdict(
      index: index,
      timeframe: timeframe,
      closedBars: bars,
      chainRows: chainRows,
      optionVwapEma: null,
      evaluatingCall: null,
      nowMs: lastTs,
    );
    _closedVerdictByKey[key] = verdict;
    statsNotifier.value++;

    // Persist closed-candle prediction to SQLite ledger
    final predClose = verdict.nativeForecast?.predClose ??
        (latestBar.close *
            (1.0 +
                (verdict.bias == KronosMiniBias.bullish
                    ? 0.0008
                    : (verdict.bias == KronosMiniBias.bearish ? -0.0008 : 0.0))));
    final predId = '${index.dhanSymbol}_${timeframe}_$lastTs';
    await ForeverDatabase.instance.upsertKronosPrediction({
      'pred_id': predId,
      'index_name': index.label,
      'timeframe': timeframe,
      'candle_ts_ms': lastTs,
      'ref_close': latestBar.close,
      'pred_direction': verdict.bias.label,
      'pred_close': double.parse(predClose.toStringAsFixed(2)),
      'raw_confidence': verdict.rawConfidencePct,
      'calibrated_confidence': verdict.confidencePct,
      'regime_tag': verdict.regimeTag,
      'native_onnx': verdict.nativeOnnxActive ? 1 : 0,
    });
  }

  /// Recalibrates Platt scaling & Per-Regime Trust Weights from all scored SQLite predictions.
  Future<KronosCalibrationParams> recalibrateFromLedger() async {
    try {
      final rows = await ForeverDatabase.instance.loadRecentScoredKronosPredictions(
        limit: 400,
      );
      final scored = rows
          .map((r) => KronosScoredRecord(
                predId: (r['pred_id'] ?? '').toString(),
                indexName: (r['index_name'] ?? '').toString(),
                timeframe: (r['timeframe'] ?? '1m').toString(),
                candleTsMs: (r['candle_ts_ms'] as num?)?.toInt() ?? 0,
                refClose: (r['ref_close'] as num?)?.toDouble() ?? 0.0,
                predDirection: (r['pred_direction'] ?? 'NEUTRAL').toString(),
                predClose: (r['pred_close'] as num?)?.toDouble() ?? 0.0,
                rawConfidence: (r['raw_confidence'] as num?)?.toDouble() ?? 50.0,
                calibratedConfidence:
                    (r['calibrated_confidence'] as num?)?.toDouble() ?? 50.0,
                regimeTag: (r['regime_tag'] ?? 'BALANCED_FLOW').toString(),
                actualClose: (r['actual_close'] as num?)?.toDouble() ?? 0.0,
                actualDirection: (r['actual_direction'] ?? 'NEUTRAL').toString(),
                hit: ((r['hit'] as num?)?.toInt() ?? 0) == 1,
                absErrorPts: (r['abs_error_pts'] as num?)?.toDouble() ?? 0.0,
                brierScore: (r['brier_score'] as num?)?.toDouble() ?? 0.25,
              ))
          .toList();
      if (scored.isEmpty) return calibration;

      calibration = fitCalibrationFromScored(scored);
      await ForeverDatabase.instance.saveMlCalibrationState(
        stateKey: _kCalibStateKey,
        payloadJson: jsonEncode(calibration.toJson()),
        updatedAtMs: calibration.lastRecalibratedMs,
      );
      statsNotifier.value++;
      return calibration;
    } catch (_err, _st) {
      AppErrorLogger.record('kronos_mini_engine', _err, _st);
      return calibration;
    }
  }

  /// Synchronous closed-candle verdict accessor (used by MtfStrategyEngine, QuickTradePopup & tests).
  /// Strictly uses the CLOSED spot bar close (never uses intra-minute live spot ticks for decision).
  KronosMiniVerdict evaluate({
    required UnderlyingIndex index,
    required double spot,
    required List<OneMinEnrichedBar> recentSpotBars,
    required List<StrikeRowSnapshot> chainRows,
    OptionVwapEmaSnapshot? optionVwapEma,
    bool? evaluatingCall,
    int? nowMs,
    String timeframe = '1m',
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final spots1m = recentSpotBars
        .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
        .toList()
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    final bars = timeframe == '5m' ? aggregateClosed5mBars(spots1m) : spots1m;

    final verdict = _computeClosedCandleVerdict(
      index: index,
      timeframe: timeframe,
      closedBars: bars,
      chainRows: chainRows,
      optionVwapEma: optionVwapEma,
      evaluatingCall: evaluatingCall,
      nowMs: ts,
    );
    _closedVerdictByKey['${index.name}|$timeframe'] = verdict;
    return verdict;
  }

  KronosMiniVerdict _computeClosedCandleVerdict({
    required UnderlyingIndex index,
    required String timeframe,
    required List<OneMinEnrichedBar> closedBars,
    required List<StrikeRowSnapshot> chainRows,
    OptionVwapEmaSnapshot? optionVwapEma,
    bool? evaluatingCall,
    required int nowMs,
  }) {
    final closedTs = closedBars.isNotEmpty ? closedBars.last.timestampMs : 0;
    final cacheKey = '${index.name}|$timeframe';

    _triggerNativeOnClosedCandle(
      index: index,
      timeframe: timeframe,
      closedBars: closedBars,
    );
    final cachedNative = _nativeCacheByKey[cacheKey];
    final hasFreshNative =
        cachedNative != null && cachedNative.candleTsMs == closedTs && closedTs > 0;

    // 1. Strict CLOSED-CANDLE FP64 EMA(5) vs EMA(13) trend score (uses closedBars.last.close, NOT live tick!)
    double trendScore = 0.0;
    double volExpansionScore = 0.5;
    if (closedBars.length >= 4) {
      double ema5 = closedBars.first.close;
      double ema13 = closedBars.first.close;
      const double k5 = 2.0 / (5.0 + 1.0);
      const double k13 = 2.0 / (13.0 + 1.0);
      for (int i = 1; i < closedBars.length; i++) {
        final c = closedBars[i].close;
        ema5 = (c - ema5) * k5 + ema5;
        ema13 = (c - ema13) * k13 + ema13;
      }
      final refClose = closedBars.last.close;
      final spreadBps = ((ema5 - ema13) / math.max(1.0, refClose)) * 10000.0;
      final prevClose = closedBars[math.max(0, closedBars.length - 4)].close;
      final momBps =
          ((refClose - prevClose) / math.max(1.0, prevClose)) * 10000.0;
      trendScore =
          ((spreadBps * 0.65 + momBps * 0.35) / 18.0).clamp(-1.0, 1.0).toDouble();

      final startRecent = math.max(0, closedBars.length - 3);
      double recentRange = 0.0;
      for (int i = startRecent; i < closedBars.length; i++) {
        recentRange += math.max(0.0, closedBars[i].high - closedBars[i].low);
      }
      recentRange /= (closedBars.length - startRecent);

      final baseStart = math.max(0, closedBars.length - 13);
      final baseEnd = math.max(baseStart + 1, startRecent);
      double baseRange = 0.0;
      for (int i = baseStart; i < baseEnd; i++) {
        baseRange += math.max(0.0, closedBars[i].high - closedBars[i].low);
      }
      baseRange /= math.max(1, baseEnd - baseStart);
      if (baseRange > 0) {
        final ratio = recentRange / baseRange;
        volExpansionScore = ((ratio - 0.5) / 1.5).clamp(0.0, 1.0).toDouble();
      }
    }

    // 2. Blend real bundled Kronos-mini FP32 ONNX closed-candle forecast when active
    double nativeScore = 0.0;
    if (hasFreshNative) {
      nativeScore = (cachedNative.expectedMovePct / 0.12).clamp(-1.0, 1.0).toDouble();
    }

    // 3. Option-chain microstructure confluence
    double flowScore = 0.0;
    double pcr = 1.0;
    if (chainRows.isNotEmpty) {
      int ceOi = 0;
      int peOi = 0;
      int netOiFlow = 0;
      double imbSum = 0.0;
      int imbCnt = 0;

      for (final r in chainRows) {
        ceOi += r.ceOi;
        peOi += r.peOi;
        if (r.offset.abs() <= 3) {
          final ceChg = r.ceOiChange15m ?? r.ceOiChange5m ?? 0;
          final peChg = r.peOiChange15m ?? r.peOiChange5m ?? 0;
          netOiFlow += (peChg - ceChg);
          if (r.ceImbalance != null && r.peImbalance != null) {
            imbSum += (r.ceImbalance! - r.peImbalance!);
            imbCnt++;
          }
        }
      }
      if (ceOi > 0 && peOi > 0) {
        pcr = peOi / ceOi.toDouble();
      }
      final pcrNorm = ((pcr - 1.0) / 0.35).clamp(-1.0, 1.0).toDouble();
      final oiDenom = math.max(1000.0, (ceOi + peOi) * 0.02);
      final oiNorm = (netOiFlow / oiDenom).clamp(-1.0, 1.0).toDouble();
      final imbNorm = imbCnt > 0 ? (imbSum / imbCnt).clamp(-1.0, 1.0).toDouble() : 0.0;
      flowScore =
          (pcrNorm * 0.35 + oiNorm * 0.45 + imbNorm * 0.20).clamp(-1.0, 1.0).toDouble();
    }

    final combined = hasFreshNative
        ? (nativeScore * 0.45) + (trendScore * 0.30) + (flowScore * 0.25)
        : (trendScore * 0.55) + (flowScore * 0.45);
    final expansionBoost = 0.75 + (volExpansionScore * 0.35);
    final rawStrength = (combined.abs() * expansionBoost).clamp(0.0, 1.0).toDouble();
    final rawConfidencePct = double.parse(
        (50.0 + rawStrength * 46.0).clamp(50.0, 96.0).toStringAsFixed(1));

    final KronosMiniBias bias;
    if (combined >= 0.16 && volExpansionScore >= 0.25) {
      bias = KronosMiniBias.bullish;
    } else if (combined <= -0.16 && volExpansionScore >= 0.25) {
      bias = KronosMiniBias.bearish;
    } else {
      bias = KronosMiniBias.neutral;
    }

    final String regimeTag;
    if (volExpansionScore >= 0.60 && bias == KronosMiniBias.bullish) {
      regimeTag = 'EXPANSION_UP';
    } else if (volExpansionScore >= 0.60 && bias == KronosMiniBias.bearish) {
      regimeTag = 'EXPANSION_DOWN';
    } else if (volExpansionScore < 0.30) {
      regimeTag = 'COMPRESSION';
    } else {
      regimeTag = 'BALANCED_FLOW';
    }

    final double regimeTrust = calibration.trustForRegime(regimeTag);
    final double calibratedConfidencePct = calibration.totalScored >= 8
        ? applyCalibration(
            rawConfidencePct: rawConfidencePct,
            regimeTag: regimeTag,
            params: calibration,
          )
        : rawConfidencePct;

    bool vwapAligned = true;
    String guardNote = 'VWAP/EMA guardrail active';
    if (optionVwapEma != null && optionVwapEma.hasData) {
      vwapAligned = optionVwapEma.isValidEntry;
      if (!vwapAligned) {
        guardNote = 'GUARDRAIL: Below VWAP/EMA (Kronos cannot override)';
      } else if (evaluatingCall != null) {
        final dirMatches =
            (evaluatingCall && bias == KronosMiniBias.bullish) ||
                (!evaluatingCall && bias == KronosMiniBias.bearish);
        guardNote = dirMatches
            ? 'ALIGNED with ${evaluatingCall ? "BUY CE" : "BUY PE"} + Session VWAP'
            : 'CAUTION: Kronos ${bias.shortLabel} vs ${evaluatingCall ? "CE" : "PE"}';
      }
    }

    final badge = hasFreshNative
        ? 'KRONOS $timeframe CLOSE (FP32 ONNX)'
        : (isNativeBundlePresent
            ? 'KRONOS $timeframe CLOSE (WARM ${closedBars.length}/16)'
            : 'KRONOS $timeframe CLOSE (FP64)');

    final nativeStr = hasFreshNative
        ? ' • ONNX Δ ${cachedNative.expectedMovePct >= 0 ? "+" : ""}${cachedNative.expectedMovePct.toStringAsFixed(2)}%'
        : '';
    final calStr = calibration.totalScored >= 8
        ? ' • Trust ${regimeTrust.toStringAsFixed(2)}x'
        : '';

    final summary =
        '[$badge] ${bias.shortLabel} (${calibratedConfidencePct.toStringAsFixed(0)}%)$calStr • $regimeTag$nativeStr | $guardNote';

    return KronosMiniVerdict(
      index: index,
      timestampMs: nowMs,
      closedCandleTsMs: closedTs,
      timeframe: timeframe,
      bias: bias,
      confidencePct: calibratedConfidencePct,
      rawConfidencePct: rawConfidencePct,
      regimeTrustWeight: regimeTrust,
      trendScore: double.parse(trendScore.toStringAsFixed(4)),
      volExpansionScore: double.parse(volExpansionScore.toStringAsFixed(4)),
      flowAlignmentScore: double.parse(flowScore.toStringAsFixed(4)),
      vwapEmaAligned: vwapAligned,
      nativeOnnxActive: hasFreshNative,
      modelBadge: badge,
      regimeTag: regimeTag,
      summaryLine: summary,
      nativeForecast: cachedNative,
      diagnostics: [
        'Engine: $badge (Candle-Close Locked)',
        'Bias: ${bias.label} (Cal ${calibratedConfidencePct.toStringAsFixed(1)}% / Raw ${rawConfidencePct.toStringAsFixed(1)}%) • Trust ${regimeTrust.toStringAsFixed(2)}x',
        if (hasFreshNative)
          'Next-$timeframe Projection: Close ${cachedNative.predClose.toStringAsFixed(1)} (${cachedNative.expectedMovePct >= 0 ? "+" : ""}${cachedNative.expectedMovePct.toStringAsFixed(3)}%)',
        'Spot EMA5/13 Trend: ${(trendScore * 100).toStringAsFixed(1)}% • Chain Flow: ${(flowScore * 100).toStringAsFixed(1)}% • PCR ${pcr.toStringAsFixed(2)}',
        guardNote,
      ],
    );
  }

  final Map<UnderlyingIndex, int> _lastGapCatchupMs = {};
  bool _hydratedFromDb = false;

  static UnderlyingIndex? _indexFromLabel(String label) {
    final clean = label.trim().toUpperCase();
    for (final u in UnderlyingIndex.values) {
      if (u.label.toUpperCase() == clean) return u;
    }
    return null;
  }

  static KronosMiniBias _biasFromLabel(String raw) {
    final u = raw.trim().toUpperCase();
    if (u.contains('BULL')) return KronosMiniBias.bullish;
    if (u.contains('BEAR')) return KronosMiniBias.bearish;
    return KronosMiniBias.neutral;
  }

  /// Pure helper (unit-tested): reconstructs a KronosMiniVerdict from a persisted SQLite row.
  static KronosMiniVerdict? buildVerdictFromDbRow(Map<String, dynamic> row) {
    final idx = _indexFromLabel((row['index_name'] ?? '').toString());
    if (idx == null) return null;
    final tf = (row['timeframe'] ?? '1m').toString();
    final ts = (row['candle_ts_ms'] as num?)?.toInt() ?? 0;
    final refClose = (row['ref_close'] as num?)?.toDouble() ?? 0.0;
    final predClose = (row['pred_close'] as num?)?.toDouble() ?? refClose;
    final bias = _biasFromLabel((row['pred_direction'] ?? 'NEUTRAL').toString());
    final rawConf = (row['raw_confidence'] as num?)?.toDouble() ?? 50.0;
    final calConf = (row['calibrated_confidence'] as num?)?.toDouble() ?? rawConf;
    final regime = (row['regime_tag'] ?? 'BALANCED_FLOW').toString();
    final nativeOnnx = ((row['native_onnx'] as num?)?.toInt() ?? 0) == 1;
    final movePct = refClose > 0 ? ((predClose - refClose) / refClose) * 100.0 : 0.0;
    final badge = nativeOnnx
        ? 'KRONOS $tf CLOSE (FP32 ONNX • CACHED)'
        : 'KRONOS $tf CLOSE (FP64 • CACHED)';

    return KronosMiniVerdict(
      index: idx,
      timestampMs: ts,
      closedCandleTsMs: ts,
      timeframe: tf,
      bias: bias,
      confidencePct: calConf,
      rawConfidencePct: rawConf,
      regimeTrustWeight: 1.0,
      trendScore: 0.0,
      volExpansionScore: 0.5,
      flowAlignmentScore: 0.0,
      vwapEmaAligned: true,
      nativeOnnxActive: nativeOnnx,
      modelBadge: badge,
      regimeTag: regime,
      summaryLine:
          '[$badge] ${bias.shortLabel} (${calConf.toStringAsFixed(0)}%) • $regime (Restored from SQLite)',
      nativeForecast: predClose > 0
          ? KronosNativeForecast(
              timestampMs: ts,
              candleTsMs: ts,
              timeframe: tf,
              refClose: refClose,
              predOpen: refClose,
              predHigh: math.max(refClose, predClose),
              predLow: math.min(refClose, predClose),
              predClose: predClose,
              expectedMovePct: double.parse(movePct.toStringAsFixed(4)),
              precision: nativeOnnx ? 'FP32' : 'FP64',
            )
          : null,
      diagnostics: [
        'Restored instantly from permanent SQLite ledger ($tf close)',
        'Ref Close: ${refClose.toStringAsFixed(1)} -> Pred: ${predClose.toStringAsFixed(1)}',
      ],
    );
  }

  /// Instant zero-wait startup hydration: restores calibration + latest 1m/5m verdicts from SQLite
  /// and pre-warms ONNX session immediately before live broker ticks even arrive.
  Future<void> hydrateFromDbOnStartup() async {
    await loadCalibrationFromDb();
    unawaited(probeNativeBundle());
    if (_hydratedFromDb) return;
    _hydratedFromDb = true;
    try {
      final rows = await ForeverDatabase.instance.loadLatestKronosPredictionsAllIndices();
      int restored = 0;
      for (final row in rows) {
        final v = buildVerdictFromDbRow(row);
        if (v == null) continue;
        final key = '${v.index.name}|${v.timeframe}';
        _closedVerdictByKey[key] = v;
        if (v.closedCandleTsMs > 0) {
          _lastEvaluatedCandleTs[key] = v.closedCandleTsMs;
        }
        restored++;
      }
      if (restored > 0) {
        statsNotifier.value++;
      }
    } catch (_err, _st) {
      AppErrorLogger.record('kronos_mini_engine', _err, _st);
    }
  }

  /// 1-call lightweight Spot gap catch-up on app reopen / index switch:
  /// Fetches only missing 1m index spot candles from Angel One (last 2 trading days),
  /// saves to SQLite, and immediately updates Kronos 1m & 5m closed-candle verdicts.
  Future<int> catchUpSpotGapAndRefresh(
    UnderlyingIndex index, {
    bool force = false,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final prevMs = _lastGapCatchupMs[index] ?? 0;
    if (!force && (nowMs - prevMs) < 45000) return 0;
    _lastGapCatchupMs[index] = nowMs;

    int newlyInserted = 0;
    try {
      var spotBars = await ForeverDatabase.instance.getRecentBars(
        indexName: index.label,
        optionType: 'SPOT',
        limit: 260,
      );
      final spotContractId = 'SPOT_${index.dhanSymbol}';
      final win = ExpiryHistoricalBackfillEngine.buildIstDateWindow(
        tradingDaysBack: 2,
      );
      final reqFromMs = ExpiryHistoricalBackfillEngine.parseIstQueryTimeToMs(win.fromIst);
      final reqToMs = ExpiryHistoricalBackfillEngine.parseIstQueryTimeToMs(win.toIst);
      final wms = await ForeverDatabase.instance.getBatchContractWatermarks([spotContractId]);
      final wm = wms[spotContractId];
      final incWins = ExpiryHistoricalBackfillEngine.computeIncrementalFetchWindows(
        reqFromMs: reqFromMs,
        reqToMs: reqToMs,
        storedMinTsMs: wm?.minTsMs,
        storedMaxTsMs: wm?.maxTsMs,
        storedCount: wm?.count ?? 0,
        upToDateToleranceMs: force ? 60000 : 120000,
      );

      if (AngelSmartApiEngine.instance.hasValidJwt && incWins.isNotEmpty) {
        final activeExp =
            MarketDataEngine.instance.selectedExpiry[index] ?? '';
        for (final iw in incWins) {
          final rawSpot =
              await AngelSmartApiEngine.instance.fetchHistoricalCandlesRange1m(
            exchange: index.spotExchange,
            symbolToken: ExpiryHistoricalBackfillEngine.spotTokenForIndex(index),
            fromDateIst: iw.fromIst,
            toDateIst: iw.toIst,
          );
          final parsed =
              ExpiryHistoricalBackfillEngine.parseAngelCandleRows(rawSpot).where((s) {
            final bMs = (s.timestampMs ~/ 60000) * 60000;
            if (wm != null && wm.count > 0 && bMs >= wm.minTsMs && bMs <= wm.maxTsMs) {
              return false;
            }
            return true;
          }).toList();
          if (parsed.isNotEmpty) {
            final toSave = parsed.map((s) {
              final bMs = (s.timestampMs ~/ 60000) * 60000;
              return OneMinEnrichedBar(
                timestampMs: bMs,
                contractId: spotContractId,
                indexName: index.label,
                expiry: activeExp,
                strike: 0,
                optionType: 'SPOT',
                strikeOffset: 0,
                underlyingSpot: s.close,
                open: s.open,
                high: s.high,
                low: s.low,
                close: s.close,
                intervalVolume: s.volume,
                absoluteOi: 0,
                delta: 1.0,
                gamma: 0.0,
                theta: 0.0,
                vega: 0.0,
              );
            }).toList();
            newlyInserted += await ForeverDatabase.instance
                .insertHistoricalBarsIfMissing(toSave);
          }
        }
        if (newlyInserted > 0) {
          spotBars = await ForeverDatabase.instance.getRecentBars(
            indexName: index.label,
            optionType: 'SPOT',
            limit: 260,
          );
        }
      }

      if (spotBars.length >= 4) {
        await processClosedSpotBars(
          index: index,
          recentSpotBars: spotBars,
          chainRows: MarketDataEngine.instance.optionChainRows[index] ?? const [],
        );
      }
    } catch (_err, _st) {
      AppErrorLogger.record('kronos_mini_engine', _err, _st);
    }
    return newlyInserted;
  }
}
