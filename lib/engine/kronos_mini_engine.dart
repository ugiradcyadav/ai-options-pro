import 'dart:math' as math;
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

class KronosMiniVerdict {
  final UnderlyingIndex index;
  final int timestampMs;
  final KronosMiniBias bias;
  final double confidencePct;
  final double trendScore;
  final double volExpansionScore;
  final double flowAlignmentScore;
  final bool vwapEmaAligned;
  final String regimeTag;
  final String summaryLine;
  final List<String> diagnostics;

  const KronosMiniVerdict({
    required this.index,
    required this.timestampMs,
    required this.bias,
    required this.confidencePct,
    required this.trendScore,
    required this.volExpansionScore,
    required this.flowAlignmentScore,
    required this.vwapEmaAligned,
    required this.regimeTag,
    required this.summaryLine,
    required this.diagnostics,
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
        'regime_tag': regimeTag,
      };
}

/// Lightweight on-device Kronos Mini directional & volatility-expansion engine (FP64/double precision).
/// Acts strictly as confluence/context — never overrides hard Session VWAP + 6/9 EMA or Risk gates.
class KronosMiniEngine {
  static final KronosMiniEngine instance = KronosMiniEngine._();
  KronosMiniEngine._();

  final Map<UnderlyingIndex, KronosMiniVerdict> _latestByIndex = {};

  KronosMiniVerdict? latestFor(UnderlyingIndex index) => _latestByIndex[index];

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

    // 1. Extract chronological real 1m SPOT bars
    final spots = recentSpotBars
        .where((b) => b.optionType.toUpperCase() == 'SPOT' && b.close > 0)
        .toList()
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

    // 2. Fast EMA(5) vs EMA(13) directional trend score in [-1, 1]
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
      final momBps = ((refSpot - prevClose) / math.max(1.0, prevClose)) * 10000.0;
      trendScore = ((spreadBps * 0.65 + momBps * 0.35) / 18.0).clamp(-1.0, 1.0);

      // 3. Volatility expansion ratio (recent 3 bars range vs baseline 10 bars range)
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

    // 4. Option-chain microstructure confluence (ATM +/- 3 order book imbalance + OI flow + PCR)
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
      flowScore = (pcrNorm * 0.35 + oiNorm * 0.45 + imbNorm * 0.20).clamp(-1.0, 1.0);
    }

    // 5. Combined FP64 directional projection
    final combined = (trendScore * 0.55) + (flowScore * 0.45);
    final expansionBoost = 0.75 + (volExpansionScore * 0.35);
    final rawStrength = (combined.abs() * expansionBoost).clamp(0.0, 1.0);
    final confidencePct = double.parse((50.0 + rawStrength * 46.0).clamp(50.0, 96.0).toStringAsFixed(1));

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

    // 6. Hard VWAP + 6/9 EMA guardrail check
    bool vwapAligned = true;
    String guardNote = 'VWAP/EMA guardrail active';
    if (optionVwapEma != null && optionVwapEma.hasData) {
      vwapAligned = optionVwapEma.isValidEntry;
      if (!vwapAligned) {
        guardNote = 'GUARDRAIL: Premium below VWAP/EMA (Kronos cannot override)';
      } else if (evaluatingCall != null) {
        final dirMatches = (evaluatingCall && bias == KronosMiniBias.bullish) ||
            (!evaluatingCall && bias == KronosMiniBias.bearish);
        guardNote = dirMatches
            ? 'ALIGNED with ${evaluatingCall ? "BUY CE" : "BUY PE"} + Session VWAP'
            : 'CAUTION: Kronos ${bias.shortLabel} vs ${evaluatingCall ? "CE" : "PE"}';
      }
    }

    final summary =
        '[KRONOS MINI] ${bias.shortLabel} (${confidencePct.toStringAsFixed(0)}%) • $regimeTag • Trend ${(trendScore * 100).toStringAsFixed(0)} | Flow ${(flowScore * 100).toStringAsFixed(0)} | $guardNote';

    final verdict = KronosMiniVerdict(
      index: index,
      timestampMs: ts,
      bias: bias,
      confidencePct: confidencePct,
      trendScore: double.parse(trendScore.toStringAsFixed(4)),
      volExpansionScore: double.parse(volExpansionScore.toStringAsFixed(4)),
      flowAlignmentScore: double.parse(flowScore.toStringAsFixed(4)),
      vwapEmaAligned: vwapAligned,
      regimeTag: regimeTag,
      summaryLine: summary,
      diagnostics: [
        'Bias: ${bias.label} (${confidencePct.toStringAsFixed(1)}%) • Regime: $regimeTag',
        'Spot EMA5/13 Trend: ${(trendScore * 100).toStringAsFixed(1)}% • Vol Expansion: ${(volExpansionScore * 100).toStringAsFixed(0)}%',
        'Chain Microstructure Flow: ${(flowScore * 100).toStringAsFixed(1)}% • PCR ${pcr.toStringAsFixed(2)}',
        guardNote,
      ],
    );

    _latestByIndex[index] = verdict;
    return verdict;
  }
}
