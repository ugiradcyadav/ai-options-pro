import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../engine/risk_engine.dart';
import '../theme/quant_theme.dart';

/// Phase 4: Crystal-clear BUY CE / BUY PE / WAIT banner + WHY Enter / WHY Blocked checklist.
class WhyTradeDecisionCard extends StatelessWidget {
  final AiSignal signal;
  final List<StrikeRowSnapshot> chainRows;

  const WhyTradeDecisionCard({
    super.key,
    required this.signal,
    this.chainRows = const [],
  });

  StrikeRowSnapshot? _findStrikeRow() {
    if (chainRows.isEmpty) return null;
    if (signal.strike > 0) {
      for (final r in chainRows) {
        if (r.strike == signal.strike) return r;
      }
    }
    for (final r in chainRows) {
      if (r.offset == 0) return r;
    }
    return chainRows.first;
  }

  Color _tagColor(String line) {
    if (line.startsWith('[PASS]') ||
        line.startsWith('[WHY DIRECTION]') ||
        line.startsWith('[WHY STRIKE]') ||
        line.startsWith('[BREAKEVEN]')) {
      return QuantTheme.positive;
    }
    if (line.startsWith('[FAIL]') || line.startsWith('[BLOCKED')) {
      return QuantTheme.negative;
    }
    if (line.startsWith('[KRONOS')) return QuantTheme.accent;
    if (line.startsWith('[WHY EXPIRY]') || line.startsWith('[WHY REGIME]')) {
      return QuantTheme.accent;
    }
    return QuantTheme.warning;
  }

  IconData _tagIcon(String line) {
    if (line.startsWith('[PASS]') ||
        line.startsWith('[WHY DIRECTION]') ||
        line.startsWith('[WHY STRIKE]')) {
      return Icons.check_circle_outline;
    }
    if (line.startsWith('[FAIL]') || line.startsWith('[BLOCKED')) {
      return Icons.cancel_outlined;
    }
    if (line.startsWith('[KRONOS')) return Icons.memory_rounded;
    if (line.startsWith('[BREAKEVEN]')) {
      return Icons.calculate_outlined;
    }
    return Icons.info_outline;
  }

  @override
  Widget build(BuildContext context) {
    final isCall = signal.action == SignalAction.buyCe;
    final isPut = signal.action == SignalAction.buyPe;
    final actionable = (isCall || isPut) &&
        signal.strategyPassed &&
        signal.riskWithinLimits &&
        signal.entryPremium > 0;

    final Color bannerColor;
    final String bannerTitle;
    final IconData bannerIcon;
    if (actionable && isCall) {
      bannerColor = QuantTheme.positive;
      bannerTitle = 'ENTER PAPER: BUY ${signal.strike} CE';
      bannerIcon = Icons.trending_up_rounded;
    } else if (actionable && isPut) {
      bannerColor = QuantTheme.negative;
      bannerTitle = 'ENTER PAPER: BUY ${signal.strike} PE';
      bannerIcon = Icons.trending_down_rounded;
    } else {
      bannerColor = QuantTheme.warning;
      bannerTitle = 'WAIT • DO NOT ENTER';
      bannerIcon = Icons.pause_circle_outline_rounded;
    }

    final row = _findStrikeRow();
    final strikeDelta = row != null
        ? (isPut ? row.peDelta : row.ceDelta)
        : 0.0;

    double? breakeven;
    if (actionable && signal.lotSize > 0) {
      final exchSeg =
          signal.index == UnderlyingIndex.sensex ? 'BFO' : 'NFO';
      final costs = RiskEngine.computeRoundTripCostsAndSlippage(
        entryPremium: signal.entryPremium,
        exitPremium: signal.entryPremium,
        quantity: signal.lotSize,
        exchangeSegment: exchSeg,
      );
      breakeven =
          signal.entryPremium + (costs.totalStatutoryChargesInr / signal.lotSize);
    }

    final reasons = signal.reasons.isNotEmpty
        ? signal.reasons
        : <String>['[BLOCKED / WAIT] ${signal.riskNote}'];

    return QuantPanel(
      borderColor: bannerColor.withOpacity(0.55),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: bannerColor.withOpacity(0.14),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: bannerColor.withOpacity(0.45)),
            ),
            child: Row(
              children: [
                Icon(bannerIcon, size: 19, color: bannerColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        bannerTitle,
                        style: QuantTheme.heading(
                          size: 13,
                          color: bannerColor,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        actionable
                            ? '${signal.index.label} • Exp ${signal.expiry} • Δ ${strikeDelta.toStringAsFixed(2)}'
                            : signal.riskNote,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: QuantTheme.mono(
                          size: 10,
                          color: QuantTheme.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (actionable) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _miniMetric(
                    'ENTRY',
                    '₹${signal.entryPremium.toStringAsFixed(2)}',
                    QuantTheme.textPrimary,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _miniMetric(
                    'BREAKEVEN',
                    breakeven != null
                        ? '₹${breakeven.toStringAsFixed(2)}'
                        : '--',
                    QuantTheme.accent,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _miniMetric(
                    'SL / TGT',
                    '${signal.stopLossPremium.toStringAsFixed(0)} / ${signal.targetPremium.toStringAsFixed(0)}',
                    QuantTheme.positive,
                  ),
                ),
              ],
            ),
          ],
          const Divider(color: QuantTheme.border, height: 16),
          Text(
            actionable
                ? 'WHY ENTER THIS TRADE'
                : 'WHY BLOCKED / WAITING',
            style: QuantTheme.mono(
              size: 10,
              color: QuantTheme.textSecondary,
              weight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          ...reasons.map((line) {
            final col = _tagColor(line);
            return Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1.5),
                    child: Icon(_tagIcon(line), size: 13.5, color: col),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      line,
                      style: QuantTheme.label(
                        size: 11,
                        color: QuantTheme.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _miniMetric(String label, String value, Color col) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: QuantTheme.bgMain,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: QuantTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: QuantTheme.mono(size: 8.5, color: QuantTheme.textSecondary)),
          const SizedBox(height: 2),
          Text(
            value,
            style: QuantTheme.mono(
              size: 11,
              color: col,
              weight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}
