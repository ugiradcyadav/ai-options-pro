import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../engine/microstructure_vol_engine.dart';
import '../../engine/quant_edge_analytics_engine.dart';
import '../theme/quant_theme.dart';

class QuantEdgeCard extends StatelessWidget {
  final UnderlyingIndex index;
  const QuantEdgeCard({super.key, required this.index});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: QuantEdgeAnalyticsEngine.instance.versionNotifier,
      builder: (context, _, __) {
        return ValueListenableBuilder<int>(
          valueListenable: MicrostructureVolEngine.instance.versionNotifier,
          builder: (context, _, __) {
            final snap = QuantEdgeAnalyticsEngine.instance.latestFor(index);
            final micro = MicrostructureVolEngine.instance.latestFor(index);

            final gt = snap.gammaTheta;
            final sm = snap.smile;
            final pc = snap.parity;
            final kl = micro.kylesLambda;
            final garch = micro.garch;
            final vix = micro.localVix;
            final ts = micro.termStructure;
            final ou = micro.ouRegime;
            final pair = micro.niftyBnfPair;

            final gtColor = gt.regimeLabel == 'GAMMA EDGE +'
                ? QuantTheme.positive
                : (gt.regimeLabel == 'THETA BLEED'
                    ? QuantTheme.negative
                    : QuantTheme.warning);
            final pcColor = pc.isQuoteSanityAlert
                ? QuantTheme.negative
                : (pc.strikesChecked > 0
                    ? QuantTheme.positive
                    : QuantTheme.textSecondary);
            final skewColor = sm.regimeLabel.contains('PUT')
                ? QuantTheme.negative
                : (sm.regimeLabel.contains('CALL')
                    ? QuantTheme.positive
                    : QuantTheme.headerNavy);
            final garchCol = garch.regimeLabel == 'VOL EXPANDING +'
                ? QuantTheme.positive
                : (garch.regimeLabel == 'IV OVERPRICED'
                    ? QuantTheme.negative
                    : QuantTheme.headerNavy);
            final termCol = ts.regimeLabel.contains('BACKWARD')
                ? QuantTheme.negative
                : (ts.regimeLabel == 'CONTANGO'
                    ? QuantTheme.positive
                    : QuantTheme.textSecondary);
            final klCol = kl.regimeLabel.contains('↑')
                ? QuantTheme.positive
                : (kl.regimeLabel.contains('↓') || kl.regimeLabel.contains('THIN')
                    ? QuantTheme.negative
                    : QuantTheme.headerNavy);
            final ouCol = ou.regimeLabel == 'TREND PERSISTENT'
                ? QuantTheme.positive
                : (ou.regimeLabel.contains('CHOP')
                    ? QuantTheme.warning
                    : QuantTheme.headerNavy);

            return QuantPanel(
              padding: const EdgeInsets.all(11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          '${index.label} Quant Edge • Vol Surface & Microstructure',
                          style: QuantTheme.heading(size: 11.3),
                        ),
                      ),
                      QuantBadge(text: gt.regimeLabel, color: gtColor),
                    ],
                  ),
                  const SizedBox(height: 7),
                  // Row 1 (Step 15): Gamma vs Theta + IV Smile & Skew
                  Row(
                    children: [
                      _pillarBox(
                        title: 'GAMMA vs THETA',
                        headline: gt.spotReturnsUsed > 0
                            ? 'RV ${gt.realizedVolPct.toStringAsFixed(1)}% / IV ${gt.impliedVolPct.toStringAsFixed(1)}%'
                            : 'Warming spot RV...',
                        sub: gt.spotReturnsUsed > 0
                            ? 'RV/IV ${gt.rvIvRatio.toStringAsFixed(2)}x • BE ±${gt.dailyBreakevenMovePts.toStringAsFixed(0)} pts'
                            : 'Need >= 8 closed 1m bars',
                        color: gtColor,
                      ),
                      const SizedBox(width: 6),
                      _pillarBox(
                        title: 'IV SMILE & SKEW',
                        headline: sm.atmIvPct > 0
                            ? 'Skew ${sm.skewPts >= 0 ? "+" : ""}${sm.skewPts.toStringAsFixed(1)}v'
                            : 'No chain IV',
                        sub: sm.atmIvPct > 0
                            ? 'P ${sm.otmPutIvPct.toStringAsFixed(1)}% | C ${sm.otmCallIvPct.toStringAsFixed(1)}% • Fly ${sm.smileConvexityPts >= 0 ? "+" : ""}${sm.smileConvexityPts.toStringAsFixed(1)}'
                            : 'Waiting option chain...',
                        color: skewColor,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  // Row 2 (Step 16): GARCH(1,1) Forecast + Local VIX (Variance Swap)
                  Row(
                    children: [
                      _pillarBox(
                        title: 'GARCH(1,1) FORECAST',
                        headline: garch.returnsUsed > 0
                            ? '${garch.forecastVolPct.toStringAsFixed(1)}% (${garch.edgeRatio.toStringAsFixed(2)}x IV)'
                            : 'Warming GARCH...',
                        sub: garch.regimeLabel,
                        color: garchCol,
                      ),
                      const SizedBox(width: 6),
                      _pillarBox(
                        title: 'LOCAL VIX (1/K²)',
                        headline: vix.strikesUsed >= 3
                            ? '${vix.fairVolPct.toStringAsFixed(1)}% (${vix.skewLiftPts >= 0 ? "+" : ""}${vix.skewLiftPts.toStringAsFixed(1)}v)'
                            : 'Waiting chain...',
                        sub: vix.strikesUsed >= 3
                            ? '${vix.strikesUsed} strikes • ${vix.statusLabel}'
                            : 'Model-free variance swap',
                        color: QuantTheme.headerNavy,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  // Row 3 (Step 16): Kyle's Lambda + Term Structure + OU Half-Life / Pair Z
                  Row(
                    children: [
                      _pillarBox(
                        title: 'KYLE LAMBDA FLOW',
                        headline: kl.regimeLabel,
                        sub: kl.baselineLambda > 0
                            ? 'λ ${kl.lambdaRatio.toStringAsFixed(2)}x • Flow ${(kl.signedFlowBias * 100).toStringAsFixed(0)}%'
                            : 'Warming flow impact...',
                        color: klCol,
                      ),
                      const SizedBox(width: 6),
                      _pillarBox(
                        title: 'TERM (WK vs MTH)',
                        headline: ts.monthlyAtmIvPct > 0
                            ? '${ts.slopePts >= 0 ? "+" : ""}${ts.slopePts.toStringAsFixed(1)}v (${ts.regimeLabel.split(" ").first})'
                            : ts.regimeLabel,
                        sub: ts.monthlyAtmIvPct > 0
                            ? 'Wk ${ts.weeklyAtmIvPct.toStringAsFixed(1)}% | Mth ${ts.monthlyAtmIvPct.toStringAsFixed(1)}%'
                            : 'Syncing monthly chain...',
                        color: termCol,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  // Row 4: OU Half-Life (Chop vs Trend) + NIFTY/BNF Divergence Z-Score
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: QuantTheme.bgMain,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: ouCol.withOpacity(0.35)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            ou.halfLifeMinutes > 0
                                ? 'OU Half-Life: ${ou.halfLifeMinutes >= 90 ? "∞" : "${ou.halfLifeMinutes.toStringAsFixed(0)}m"} (${ou.regimeLabel}) • VWAP Z ${ou.spotVsVwapZ >= 0 ? "+" : ""}${ou.spotVsVwapZ.toStringAsFixed(1)}'
                                : 'OU Half-Life: Warming Spot-vs-VWAP...',
                            style: QuantTheme.mono(
                              size: 8.2,
                              color: ouCol,
                              weight: FontWeight.w800,
                            ),
                          ),
                        ),
                        if (pair.barsAligned >= 15) ...[
                          const SizedBox(width: 6),
                          Text(
                            'NF/BNF Z ${pair.zScore >= 0 ? "+" : ""}${pair.zScore.toStringAsFixed(1)}',
                            style: QuantTheme.mono(
                              size: 8.2,
                              color: pair.zScore.abs() >= 1.5
                                  ? QuantTheme.warning
                                  : QuantTheme.textSecondary,
                              weight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  // Row 5 (Step 15): Put-Call Parity Quote Sanity Strip
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: pcColor.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: pcColor.withOpacity(0.40)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            pc.strikesChecked > 0
                                ? 'Put-Call Parity (${pc.atmStrike}): SynFut ${pc.syntheticFutures.toStringAsFixed(1)} (Basis ${pc.syntheticBasisPts >= 0 ? "+" : ""}${pc.syntheticBasisPts.toStringAsFixed(1)}) • Disp ${pc.crossStrikeDispersionPts.toStringAsFixed(1)} pts'
                                : 'Put-Call Parity: Waiting live ATM CE/PE quotes...',
                            style: QuantTheme.mono(
                              size: 8.5,
                              color: QuantTheme.textPrimary,
                              weight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          pc.statusLabel,
                          style: QuantTheme.mono(
                            size: 8.4,
                            color: pcColor,
                            weight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _pillarBox({
    required String title,
    required String headline,
    required String sub,
    required Color color,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: QuantTheme.bgMain,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withOpacity(0.38)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: QuantTheme.mono(
                size: 7.9,
                color: QuantTheme.textSecondary,
                weight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              headline,
              style: QuantTheme.mono(
                size: 9.0,
                color: color,
                weight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 1.5),
            Text(
              sub,
              style: QuantTheme.mono(
                size: 7.9,
                color: QuantTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
