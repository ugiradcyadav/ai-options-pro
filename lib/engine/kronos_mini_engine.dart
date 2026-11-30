import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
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
  final double refClose;
  final double predOpen;
  final double predHigh;
  final double predLow;
  final double predClose;
  final double expectedMovePct;
  final String precision;

  const KronosNativeForecast({
    required this.timestampMs,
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
  final KronosMiniBias bias;
  final double confidencePct;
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
    required this.bias,
    required this.confidencePct,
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
        'bias': bias.label,
        'confidence_pct': confidencePct,
        'trend_score': trendScore,
        'vol_expansion_score': volExpansionScore,
        'flow_alignment_score': flowAlignmentScore,
        'vwap_ema_aligned': vwapEmaAligned,
        'native_onnx_active': nativeOnnxActive,
        'model_badge': modelBadge,
        'regime_tag': regimeTag,
      };
}

/// Real bundled NeoQuasar/Kronos-mini (4.1M params + Kronos-Tokenizer-2k, FP32 ONNX) + FP64 microstructure fusion.
/// Acts strictly as confluence/context — never overrides hard Session VWAP + 6/9 EMA or Risk gates.
class KronosMiniEngine {
  static final KronosMiniEngine instance = KronosMiniEngine._();
  KronosMiniEngine._();

  static const MethodChannel _channel =
      MethodChannel('com.sadhuai.trading/kronos_mini');

  final Map<UnderlyingIndex, KronosMiniVerdict> _latestByIndex = {};
  final Map<UnderlyingIndex, KronosNativeForecast> _nativeCacheByIndex = {};
  final Map<UnderlyingIndex, int> _lastNativeInferMs = {};
  final Set<UnderlyingIndex> _inferring = {};

  bool _checkedNativeBundle = false;
  bool isNativeBundlePresent = false;
  String bundledMetaSummary = 'NeoQuasar/Kronos-mini (FP32 ONNX)';

  KronosMiniVerdict? latestFor(UnderlyingIndex index) => _latestByIndex[index];

  Future<void> probeNativeBundle() async {
    if (_checkedNativeBundle) return;
    _checkedNativeBundle = true;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('info');
      if (res != null && res['bundled'] == true) {
        isNativeBundlePresent = true;
        final prec = (res['precision'] ?? 'FP32').toString();
        bundledMetaSummary = 'NeoQuasar/Kronos-mini 4.1M ($prec ONNX)';
      }
    } catch (_err, _st) {
      AppErrorLogger.record('kronos_mini_engine', _err, _st);
    }
  }

  void _triggerAsyncNativeInference({
    required UnderlyingIndex index,
    required List<OneMinEnrichedBar> spots,
    required int nowMs,
  }) {
    if (spots.length < 16) return;
    final lastMs = _lastNativeInferMs[index] ?? 0;
    if ((nowMs - lastMs) < 15000 || _inferring.contains(index)) return;
    _lastNativeInferMs[index] = nowMs;
    _inferring.add(index);

    unawaited(() async {
      try {
        await probeNativeBundle();
        const int fixedSeqLen = 64;
        final rawWindow = spots.length > fixedSeqLen
            ? spots.sublist(spots.length - fixedSeqLen)
            : spots;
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
          _nativeCacheByIndex[index] = KronosNativeForecast(
            timestampMs: DateTime.now().millisecondsSinceEpoch,
            refClose: refClose,
            predOpen: pOpen,
            predHigh: pHigh,
            predLow: pLow,
            predClose: pClose,
            expectedMovePct: double.parse(movePct.toStringAsFixed(4)),
            precision: (pred['precision'] ?? 'FP32').toString(),
          );
        }
      } catch (_err, _st) {
        AppErrorLogger.record('kronos_mini_engine', _err, _st);
      } finally {
        _inferring.remove(index);
      }
    }());
  }

  KronosMiniVerdict evaluate({
    required UnderlyingIndex index,
    required double spot,
    required List<OneMinEnrichedBar> recentSpotBars,
    required List<StrikeRowSnapshot> chainRows,
    OptionVwapEmaSnapshot? optionVwapEma,
    bool? evaluatingCall,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;

    final spots = recentSpotBars
        .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
        .toList()
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

    _triggerAsyncNativeInference(index: index, spots: spots, nowMs: ts);
    final cachedNative = _nativeCacheByIndex[index];
    final hasFreshNative =
        cachedNative != null && (ts - cachedNative.timestampMs) <= 120000;

    // 1. Fast FP64 EMA(5) vs EMA(13) directional trend score
    double trendScore = 0.0;
    double volExpansionScore = 0.5;
    if (spots.length >= 4) {
      double ema5 = spots.first.close;
      double ema13 = spots.first.close;
      const double k5 = 2.0 / (5.0 + 1.0);
      const double k13 = 2.0 / (13.0 + 1.0);
      for (int i = 1; i < spots.length; i++) {
        final c = spots[i].close;
        ema5 = (c - ema5) * k5 + ema5;
        ema13 = (c - ema13) * k13 + ema13;
      }
      final refSpot = spot > 0 ? spot : spots.last.close;
      final spreadBps = ((ema5 - ema13) / math.max(1.0, refSpot)) * 10000.0;
      final prevClose = spots[math.max(0, spots.length - 4)].close;
      final momBps =
          ((refSpot - prevClose) / math.max(1.0, prevClose)) * 10000.0;
      trendScore =
          ((spreadBps * 0.65 + momBps * 0.35) / 18.0).clamp(-1.0, 1.0);

      final startRecent = math.max(0, spots.length - 3);
      double recentRange = 0.0;
      for (int i = startRecent; i < spots.length; i++) {
        recentRange += math.max(0.0, spots[i].high - spots[i].low);
      }
      recentRange /= (spots.length - startRecent);

      final baseStart = math.max(0, spots.length - 13);
      final baseEnd = math.max(baseStart + 1, startRecent);
      double baseRange = 0.0;
      for (int i = baseStart; i < baseEnd; i++) {
        baseRange += math.max(0.0, spots[i].high - spots[i].low);
      }
      baseRange /= math.max(1, baseEnd - baseStart);
      if (baseRange > 0) {
        final ratio = recentRange / baseRange;
        volExpansionScore = ((ratio - 0.5) / 1.5).clamp(0.0, 1.0);
      }
    }

    // 2. Blend real bundled Kronos-mini FP32 ONNX forecast when active
    double nativeScore = 0.0;
    if (hasFreshNative) {
      nativeScore = (cachedNative.expectedMovePct / 0.12).clamp(-1.0, 1.0);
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
      final pcrNorm = ((pcr - 1.0) / 0.35).clamp(-1.0, 1.0);
      final oiDenom = math.max(1000.0, (ceOi + peOi) * 0.02);
      final oiNorm = (netOiFlow / oiDenom).clamp(-1.0, 1.0);
      final imbNorm = imbCnt > 0 ? (imbSum / imbCnt).clamp(-1.0, 1.0) : 0.0;
      flowScore =
          (pcrNorm * 0.35 + oiNorm * 0.45 + imbNorm * 0.20).clamp(-1.0, 1.0);
    }

    final combined = hasFreshNative
        ? (nativeScore * 0.45) + (trendScore * 0.30) + (flowScore * 0.25)
        : (trendScore * 0.55) + (flowScore * 0.45);
    final expansionBoost = 0.75 + (volExpansionScore * 0.35);
    final rawStrength = (combined.abs() * expansionBoost).clamp(0.0, 1.0);
    final confidencePct = double.parse(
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
        ? 'KRONOS-MINI 4.1M (FP32 ONNX)'
        : (isNativeBundlePresent
            ? 'KRONOS-MINI FP32 (WARMING ${spots.length}/16m)'
            : 'KRONOS-MINI FP64');

    final nativeStr = hasFreshNative
        ? ' • ONNX Δ ${cachedNative.expectedMovePct >= 0 ? "+" : ""}${cachedNative.expectedMovePct.toStringAsFixed(2)}%'
        : '';

    final summary =
        '[$badge] ${bias.shortLabel} (${confidencePct.toStringAsFixed(0)}%) • $regimeTag$nativeStr | $guardNote';

    final verdict = KronosMiniVerdict(
      index: index,
      timestampMs: ts,
      bias: bias,
      confidencePct: confidencePct,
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
        'Engine: $badge',
        'Bias: ${bias.label} (${confidencePct.toStringAsFixed(1)}%) • Regime: $regimeTag',
        if (hasFreshNative)
          'Kronos-Mini Next-1m Projection: Close ${cachedNative.predClose.toStringAsFixed(1)} (${cachedNative.expectedMovePct >= 0 ? "+" : ""}${cachedNative.expectedMovePct.toStringAsFixed(3)}%)',
        'Spot EMA5/13 Trend: ${(trendScore * 100).toStringAsFixed(1)}% • Chain Flow: ${(flowScore * 100).toStringAsFixed(1)}% • PCR ${pcr.toStringAsFixed(2)}',
        guardNote,
      ],
    );

    _latestByIndex[index] = verdict;
    return verdict;
  }
}
