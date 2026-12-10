import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../engine/kronos_mini_engine.dart';
import '../../engine/pre_spike_institutional_engine.dart';
import '../theme/quant_theme.dart';

class PreSpikeInstitutionalCard extends StatelessWidget {
  final UnderlyingIndex index;
  const PreSpikeInstitutionalCard({super.key, required this.index});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: KronosMiniEngine.instance.statsNotifier,
      builder: (context, _, __) {
        return ValueListenableBuilder<int>(
          valueListenable: PreSpikeInstitutionalEngine.instance.versionNotifier,
          builder: (context, _, __) {
            final k1m = KronosMiniEngine.instance.latestFor(index, timeframe: '1m');
            final k5m = KronosMiniEngine.instance.latestFor(index, timeframe: '5m');
            final cal = KronosMiniEngine.instance.calibration;
            final spikes = PreSpikeInstitutionalEngine.instance
                .preSpikesForIndex(index.label)
                .take(3)
                .toList();
            final prints = PreSpikeInstitutionalEngine.instance
                .footprintsForIndex(index.label)
                .take(4)
                .toList();

            return Container(
              width: double.infinity,
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: QuantTheme.bgPanel,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: spikes.isNotEmpty
                      ? QuantTheme.positive.withOpacity(0.65)
                      : QuantTheme.border,
                  width: spikes.isNotEmpty ? 1.2 : 0.8,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          '${index.label} Kronos (1m/5m Close) • Pre-Spike & Inst Labels',
                          style: QuantTheme.heading(size: 11.5),
                        ),
                      ),
                      QuantBadge(
                        text: (cal.directionalScored1m + cal.directionalScored5m) > 0
                            ? 'DIR 1m ${cal.directionalScored1m > 0 ? "${cal.directionalHitRate1mPct.toStringAsFixed(0)}%" : "--"} | 5m ${cal.directionalScored5m > 0 ? "${cal.directionalHitRate5mPct.toStringAsFixed(0)}%" : "--"}'
                            : 'DIR SCORING (${cal.totalScored})',
                        color: QuantTheme.headerNavy,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      _verdictPill('KRONOS 1m CLOSE', k1m),
                      const SizedBox(width: 6),
                      _verdictPill('KRONOS 5m CLOSE', k5m),
                    ],
                  ),
                  if (cal.totalScored > 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Scored: ${cal.totalScored} (1m:${cal.scored1m} / 5m:${cal.scored5m}) • Brier ${cal.avgBrierScore.toStringAsFixed(3)} • Err ±${cal.avgAbsErrorPts.toStringAsFixed(1)} pts',
                      style: QuantTheme.mono(
                          size: 9, color: QuantTheme.textSecondary),
                    ),
                  ],
                  const Divider(color: QuantTheme.border, height: 14),
                  Text('PRE-SPIKE IGNITION RADAR (EMA/VWAP/IV/VOL)',
                      style: QuantTheme.mono(
                          size: 9,
                          color: QuantTheme.textSecondary,
                          weight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  if (spikes.isEmpty)
                    Text(
                      'Scanning closed 1m option candles for pre-spike squeeze & IV buildup...',
                      style: QuantTheme.label(size: 10),
                    )
                  else
                    ...spikes.map((s) => Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            '⚡ ${s.summary}',
                            style: QuantTheme.mono(
                              size: 9.5,
                              color: QuantTheme.positive,
                              weight: FontWeight.w800,
                            ),
                          ),
                        )),
                  const SizedBox(height: 6),
                  Text('INSTITUTIONAL ENTRY PRICE-POINT LABELS',
                      style: QuantTheme.mono(
                          size: 9,
                          color: QuantTheme.textSecondary,
                          weight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  if (prints.isEmpty)
                    Text(
                      'Watching live 1m OI + Volume (≥2.2x) for INST LONG / INST SHORT price points...',
                      style: QuantTheme.label(size: 10),
                    )
                  else
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: prints.map((f) {
                        final isBull = f.type == InstitutionalFootprintType.instLong ||
                            f.type == InstitutionalFootprintType.shortCovering;
                        final col = isBull ? QuantTheme.positive : QuantTheme.negative;
                        return Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 4),
                          decoration: BoxDecoration(
                            color: col.withOpacity(0.10),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: col.withOpacity(0.45)),
                          ),
                          child: Text(
                            '${f.strike}${f.optionType} ${f.priceTag} (${f.oiDelta >= 0 ? "+" : ""}${f.oiDelta} OI)',
                            style: QuantTheme.mono(
                              size: 9,
                              color: col,
                              weight: FontWeight.w800,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _verdictPill(String title, KronosMiniVerdict? v) {
    final Color col = v == null
        ? QuantTheme.textSecondary
        : (v.bias == KronosMiniBias.bullish
            ? QuantTheme.positive
            : (v.bias == KronosMiniBias.bearish
                ? QuantTheme.negative
                : QuantTheme.warning));
    final txt = v == null
        ? 'Waiting close...'
        : '${v.bias.shortLabel} ${v.confidencePct.toStringAsFixed(0)}% (${v.regimeTag})';
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: QuantTheme.bgMain,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: col.withOpacity(0.4)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: QuantTheme.mono(
                    size: 8.5,
                    color: QuantTheme.textSecondary,
                    weight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(txt,
                style: QuantTheme.mono(
                    size: 9.5, color: col, weight: FontWeight.w800)),
          ],
        ),
      ),
    );
  }
}
