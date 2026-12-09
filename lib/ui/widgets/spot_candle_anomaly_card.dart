import 'package:flutter/material.dart';
import '../../engine/spot_candle_anomaly_engine.dart';
import '../theme/quant_theme.dart';

/// Displays last closed spot candle unusual activity (Absorption, Exhaustion, Liquidity Sweep, Doji).
class SpotCandleAnomalyCard extends StatelessWidget {
  final SpotCandleAnomalyReport report;
  const SpotCandleAnomalyCard({super.key, required this.report});

  @override
  Widget build(BuildContext context) {
    final bool unusual = report.isUnusual;
    final Color accent = !unusual
        ? QuantTheme.textSecondary
        : (report.bias == 'BULLISH'
            ? QuantTheme.positive
            : (report.bias == 'BEARISH'
                ? QuantTheme.negative
                : QuantTheme.warning));

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: unusual ? accent.withOpacity(0.10) : QuantTheme.bgPanel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: unusual ? accent.withOpacity(0.55) : QuantTheme.border,
          width: unusual ? 1.2 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                unusual ? Icons.warning_amber_rounded : Icons.candlestick_chart_outlined,
                size: 17,
                color: accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  report.headline,
                  style: QuantTheme.heading(size: 11.5, color: QuantTheme.textPrimary),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: accent.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  report.type.label,
                  style: QuantTheme.mono(size: 8.5, color: accent, weight: FontWeight.w800),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            report.detail,
            style: QuantTheme.label(size: 10.5, color: QuantTheme.textPrimary),
          ),
          if (report.candleRangePts > 0) ...[
            const SizedBox(height: 5),
            Text(
              'Closed ${report.candleTimeIst} • Range ${report.candleRangePts.toStringAsFixed(1)} pts (${report.rangeMultiple.toStringAsFixed(1)}x) • Upper Wick ${report.upperWickPct.toStringAsFixed(0)}% • Lower Wick ${report.lowerWickPct.toStringAsFixed(0)}%',
              style: QuantTheme.mono(size: 9, color: QuantTheme.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}
