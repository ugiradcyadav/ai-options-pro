import 'package:flutter/material.dart';
import '../../core/models.dart';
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
        final snap = QuantEdgeAnalyticsEngine.instance.latestFor(index);
        final gt = snap.gammaTheta;
        final sm = snap.smile;
        final pc = snap.parity;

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
                      '${index.label} Quant Edge • Gamma/Theta • IV Skew • Parity',
                      style: QuantTheme.heading(size: 11.3),
                    ),
                  ),
                  QuantBadge(text: gt.regimeLabel, color: gtColor),
                ],
              ),
              const SizedBox(height: 7),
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
                size: 8.0,
                color: QuantTheme.textSecondary,
                weight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              headline,
              style: QuantTheme.mono(
                size: 9.2,
                color: color,
                weight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 1.5),
            Text(
              sub,
              style: QuantTheme.mono(
                size: 8.0,
                color: QuantTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
