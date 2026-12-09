import 'package:flutter/material.dart';
import '../../engine/buyer_edge_filters_engine.dart';
import '../theme/quant_theme.dart';

class BuyerEdgeCard extends StatelessWidget {
  final BuyerEdgeSnapshot edge;
  const BuyerEdgeCard({super.key, required this.edge});

  @override
  Widget build(BuildContext context) {
    final iv = edge.ivReport;
    final mp = edge.maxPainReport;
    final sc = edge.shortCoveringReport;

    final Color borderCol = edge.vetoNewEntries
        ? QuantTheme.negative
        : (sc.isActive ? QuantTheme.positive : QuantTheme.border);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: QuantTheme.bgPanel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: borderCol.withOpacity(edge.vetoNewEntries || sc.isActive ? 0.65 : 1.0),
          width: edge.vetoNewEntries || sc.isActive ? 1.2 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                edge.vetoNewEntries
                    ? Icons.shield_outlined
                    : (sc.isActive ? Icons.bolt_rounded : Icons.insights_outlined),
                size: 16,
                color: edge.vetoNewEntries
                    ? QuantTheme.negative
                    : (sc.isActive ? QuantTheme.positive : QuantTheme.headerNavy),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${edge.indexLabel} Buyer Edge: IVP / Max Pain / Short-Covering',
                  style: QuantTheme.heading(size: 11.5),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: (iv.ivCrushRiskBlocked
                          ? QuantTheme.negative
                          : QuantTheme.headerNavy)
                      .withOpacity(0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  iv.badge,
                  style: QuantTheme.mono(
                    size: 8.5,
                    color: iv.ivCrushRiskBlocked
                        ? QuantTheme.negative
                        : QuantTheme.headerNavy,
                    weight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(iv.note, style: QuantTheme.mono(size: 9.5, color: QuantTheme.textPrimary)),
          const SizedBox(height: 3),
          Text(
            mp.note,
            style: QuantTheme.mono(
              size: 9.5,
              color: mp.isPinnedTrap ? QuantTheme.negative : QuantTheme.textSecondary,
              weight: mp.isPinnedTrap ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            sc.summary,
            style: QuantTheme.mono(
              size: 9.5,
              color: sc.isCeCovering
                  ? QuantTheme.positive
                  : (sc.isPeCovering ? QuantTheme.negative : QuantTheme.textSecondary),
              weight: sc.isActive ? FontWeight.w800 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
