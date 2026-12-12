import 'package:flutter/material.dart';
import '../../engine/quant_edge_analytics_engine.dart';
import '../theme/quant_theme.dart';

class TailRiskOverfitCard extends StatefulWidget {
  final List<dynamic> tradeLogs;
  final double startingCapitalInr;

  const TailRiskOverfitCard({
    super.key,
    required this.tradeLogs,
    required this.startingCapitalInr,
  });

  @override
  State<TailRiskOverfitCard> createState() => _TailRiskOverfitCardState();
}

class _TailRiskOverfitCardState extends State<TailRiskOverfitCard> {
  int _trialsTested = 10;

  @override
  Widget build(BuildContext context) {
    final rep = QuantEdgeAnalyticsEngine.computeTailRiskAndOverfitting(
      tradeLogs: widget.tradeLogs,
      startingCapitalInr: widget.startingCapitalInr,
      trialsTested: _trialsTested,
    );

    final verdictCol = rep.verdictLabel == 'ROBUST EDGE'
        ? QuantTheme.positive
        : (rep.verdictLabel == 'OVERFIT RISK'
            ? QuantTheme.negative
            : QuantTheme.warning);

    return QuantPanel(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Tail Risk (ES95/CVaR) & Overfitting Guard',
                  style: QuantTheme.heading(size: 12),
                ),
              ),
              QuantBadge(text: rep.verdictLabel, color: verdictCol),
            ],
          ),
          const SizedBox(height: 6),
          if (!rep.hasSufficientTrades)
            Text(
              'Need >= 5 OOS backtest trades to compute 95% Expected Shortfall (ES95) & Deflated Sharpe Ratio (have ${rep.tradeCount}).',
              style: QuantTheme.label(size: 10),
            )
          else ...[
            // Trials selector (N strategies/settings tested)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Text('Trials Tested (N): ',
                      style: QuantTheme.mono(
                          size: 8.8,
                          color: QuantTheme.textSecondary,
                          weight: FontWeight.w700)),
                  for (final n in const [1, 5, 10, 25, 50]) ...[
                    GestureDetector(
                      onTap: () => setState(() => _trialsTested = n),
                      child: Container(
                        margin: const EdgeInsets.only(right: 5),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: _trialsTested == n
                              ? QuantTheme.headerNavy
                              : QuantTheme.bgMain,
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(
                            color: _trialsTested == n
                                ? QuantTheme.headerNavy
                                : QuantTheme.border,
                          ),
                        ),
                        child: Text(
                          'N=$n',
                          style: QuantTheme.mono(
                            size: 8.6,
                            color: _trialsTested == n
                                ? Colors.white
                                : QuantTheme.textPrimary,
                            weight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(color: QuantTheme.border, height: 14),
            Row(
              children: [
                _cell(
                  '95% VaR',
                  '₹${rep.var95Inr.toStringAsFixed(0)} (${rep.var95Pct.toStringAsFixed(1)}%)',
                  QuantTheme.warning,
                ),
                const SizedBox(width: 6),
                _cell(
                  'ES95 (CVaR)',
                  '₹${rep.expectedShortfall95Inr.toStringAsFixed(0)} (${rep.expectedShortfall95Pct.toStringAsFixed(1)}%)',
                  QuantTheme.negative,
                ),
                const SizedBox(width: 6),
                _cell(
                  'ES / VaR TAIL',
                  '${rep.tailSeverityRatio.toStringAsFixed(2)}x',
                  rep.tailSeverityRatio > 1.35
                      ? QuantTheme.negative
                      : QuantTheme.headerNavy,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                _cell(
                  'OBS SHARPE',
                  rep.observedAnnualSharpe.toStringAsFixed(2),
                  rep.observedAnnualSharpe > rep.expectedMaxLuckSharpe
                      ? QuantTheme.positive
                      : QuantTheme.negative,
                ),
                const SizedBox(width: 6),
                _cell(
                  'E[max SR] LUCK',
                  rep.expectedMaxLuckSharpe.toStringAsFixed(2),
                  QuantTheme.textSecondary,
                ),
                const SizedBox(width: 6),
                _cell(
                  'DEFLATED SR',
                  '${rep.deflatedSharpeProbPct.toStringAsFixed(1)}%',
                  verdictCol,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Worst Trade: -₹${rep.worstTradeLossInr.toStringAsFixed(0)} • Skew ${rep.returnSkewness.toStringAsFixed(2)} • Excess Kurt ${rep.returnExcessKurtosis.toStringAsFixed(2)} • ${rep.tradeCount} trades',
              style: QuantTheme.mono(size: 8.6, color: QuantTheme.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  Widget _cell(String label, String val, Color col) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
        decoration: BoxDecoration(
          color: QuantTheme.bgMain,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: QuantTheme.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: QuantTheme.mono(size: 7.8, color: QuantTheme.textSecondary),
            ),
            const SizedBox(height: 2),
            Text(
              val,
              style: QuantTheme.mono(
                size: 9.0,
                color: col,
                weight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
