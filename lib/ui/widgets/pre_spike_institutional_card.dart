import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../data/instrument_master_service.dart';
import '../../data/market_data_engine.dart';
import '../../engine/auto_quant_lifecycle_engine.dart';
import '../../engine/kronos_mini_engine.dart';
import '../../engine/pre_spike_institutional_engine.dart';
import '../theme/quant_theme.dart';
import 'kronos_history_sheet.dart';
import 'neon_terminal_widgets.dart';
import 'pattern_scorecard_sheet.dart';
import 'pre_spike_history_sheet.dart';
import 'quick_trade_popup.dart';
import 'unusual_flow_tape_sheet.dart';

class PreSpikeInstitutionalCard extends StatelessWidget {
  final UnderlyingIndex index;
  const PreSpikeInstitutionalCard({super.key, required this.index});

  /// Pure timestamp + freshness formatter (unit-tested): e.g. '12:31 IST • 2m ago' + stale flag (>=15m).
  static ({String istTime, String ageText, bool isStale}) formatIstTimeAndAge(
    int eventMs,
    int nowMs,
  ) {
    if (eventMs <= 0) {
      return (istTime: '--:-- IST', ageText: '', isStale: false);
    }
    final ist = DateTime.fromMillisecondsSinceEpoch(eventMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    final hh = ist.hour.toString().padLeft(2, '0');
    final mm = ist.minute.toString().padLeft(2, '0');
    final diffSec = ((nowMs - eventMs) / 1000.0).floor();
    final String age;
    bool stale = false;
    if (diffSec < 60) {
      age = 'just now';
    } else if (diffSec < 3600) {
      final mins = diffSec ~/ 60;
      age = '${mins}m ago';
      stale = mins >= 15;
    } else {
      final hrs = diffSec ~/ 3600;
      final remMin = (diffSec % 3600) ~/ 60;
      age = '${hrs}h ${remMin}m ago';
      stale = true;
    }
    return (istTime: '$hh:$mm IST', ageText: age, isStale: stale);
  }

  StrikeRowSnapshot? _findChainRow(int strike) {
    final rows = MarketDataEngine.instance.optionChainRows[index] ?? const [];
    for (final r in rows) {
      if (r.strike == strike) return r;
    }
    return null;
  }

  double? _resolveLiveLtp(int strike, bool isCall) {
    final r = _findChainRow(strike);
    if (r == null) return null;
    final p = isCall ? r.ceLtp : r.peLtp;
    return p > 0 ? p : null;
  }

  void _openStrikePopup(
    BuildContext context, {
    required int strike,
    required String optionType,
    required String expiry,
    required String contractId,
    required double refPrice,
  }) {
    final isCall = optionType.toUpperCase() == 'CE';
    final mde = MarketDataEngine.instance;
    final resolvedExp =
        expiry.isNotEmpty ? expiry : (mde.selectedExpiry[index] ?? '');
    final existing = _findChainRow(strike);
    final lot = existing?.lotSize ??
        InstrumentMasterService.instance.getLotSizeForIndex(index) ??
        75;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final row = existing ??
        StrikeRowSnapshot(
          strike: strike,
          offset: 0,
          ceSecurityId: isCall ? contractId : '',
          peSecurityId: isCall ? '' : contractId,
          ceTradingSymbol: isCall ? '${index.dhanSymbol}$strike$optionType' : '',
          peTradingSymbol: isCall ? '' : '${index.dhanSymbol}$strike$optionType',
          lotSize: lot,
          ceLtp: isCall ? refPrice : 0.0,
          peLtp: isCall ? 0.0 : refPrice,
          ceOi: 0,
          peOi: 0,
          ceVolume: 0,
          peVolume: 0,
          ceDelta: isCall ? 0.50 : 0.0,
          peDelta: isCall ? 0.0 : -0.50,
          ceGamma: 0.0,
          peGamma: 0.0,
          ceTheta: 0.0,
          peTheta: 0.0,
          ceVega: 0.0,
          peVega: 0.0,
          source: 'RADAR_TAP',
          exchangeTimestampMs: nowMs,
          receivedAtMs: nowMs,
        );

    QuickTradePopup.show(
      context: context,
      index: index,
      expiryIso: resolvedExp,
      row: row,
      isCall: isCall,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: KronosMiniEngine.instance.statsNotifier,
      builder: (context, _, __) {
        return ValueListenableBuilder<int>(
          valueListenable: PreSpikeInstitutionalEngine.instance.versionNotifier,
          builder: (context, _, __) {
            return ValueListenableBuilder<int>(
              valueListenable: AutoQuantLifecycleEngine.instance.versionNotifier,
              builder: (context, _, __) {
                final nowMs = DateTime.now().millisecondsSinceEpoch;
                final liveSpot = MarketDataEngine.instance.spotPrices[index] ?? 0.0;
                final k1m =
                    KronosMiniEngine.instance.latestFor(index, timeframe: '1m');
                final k5m =
                    KronosMiniEngine.instance.latestFor(index, timeframe: '5m');
                final cal = KronosMiniEngine.instance.calibration;
                final psCal = AutoQuantLifecycleEngine.instance.preSpikeCal;
                final lifeSt = AutoQuantLifecycleEngine.instance.status;

                final spikes = AutoQuantLifecycleEngine.instance
                    .mergedSpikesForIndex(index.label, limit: 4);
                final prints = AutoQuantLifecycleEngine.instance
                    .mergedFootprintsForIndex(index.label, limit: 4);

                return NeonGlowCard(
                  glowColor: spikes.isNotEmpty
                      ? const Color(0xFF10F07A)
                      : const Color(0xFF8B5CF6),
                  secondaryGlowColor: const Color(0xFF2563EB),
                  padding: const EdgeInsets.all(12),
                  backdropPainter: const NeonTargetBackdropPainter(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header Row + Glowing Neon Action Pills (FLOW | SCORE | RADAR | HISTORY)
                      Row(
                        children: [
                          Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: const LinearGradient(
                                colors: [Color(0xFFC084FC), Color(0xFF6366F1)],
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: const Color(0xFFA855F7).withOpacity(0.55),
                                  blurRadius: 8,
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.bolt_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              '${index.label} Kronos Target & Pre-Spike',
                              overflow: TextOverflow.ellipsis,
                              style: QuantTheme.heading(size: 11.8),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        children: [
                          NeonPillButton(
                            text: 'FLOW',
                            color: const Color(0xFFA855F7),
                            onTap: () => UnusualFlowTapeSheet.show(context,
                                index: index),
                          ),
                          NeonPillButton(
                            text: 'SCORE',
                            color: const Color(0xFF10F07A),
                            onTap: () => PatternScorecardSheet.show(context,
                                index: index),
                          ),
                          NeonPillButton(
                            text: 'RADAR',
                            color: const Color(0xFF38BDF8),
                            onTap: () => PreSpikeHistorySheet.show(context,
                                index: index),
                          ),
                          NeonPillButton(
                            text: 'HISTORY',
                            color: const Color(0xFF3B82F6),
                            onTap: () => KronosHistorySheet.show(context,
                                index: index),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      // Glowing Amber/Emerald/Crimson 1m & 5m Spot Estimate Cards
                      Row(
                        children: [
                          _simpleKronosBox('1m Spot Estimate', k1m, liveSpot),
                          const SizedBox(width: 7),
                          _simpleKronosBox('5m Spot Estimate', k5m, liveSpot),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        'Kronos Dir Hit: 1m ${cal.directionalScored1m > 0 ? "${cal.directionalHitRate1mPct.toStringAsFixed(0)}%" : "--"} | 5m ${cal.directionalScored5m > 0 ? "${cal.directionalHitRate5mPct.toStringAsFixed(0)}%" : "--"} • Avg Err ±${cal.avgAbsErrorPts.toStringAsFixed(1)} pts • Auto-Cal ON',
                        style: QuantTheme.mono(
                            size: 8.4, color: QuantTheme.textSecondary),
                      ),
                      if (lifeSt.lastAutoSyncNote != 'Idle') ...[
                        const SizedBox(height: 2),
                        Text(
                          'Auto Lifecycle: ${lifeSt.lastAutoSyncNote}',
                          style: QuantTheme.mono(
                              size: 8.0,
                              color: QuantTheme.positive,
                              weight: FontWeight.w700),
                        ),
                      ],
                      Divider(
                        color: Colors.white.withOpacity(0.10),
                        height: 14,
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              'PRE-SPIKE IGNITION RADAR (GATE ≥${psCal.minIgnitionThreshold.toStringAsFixed(0)}%)',
                              style: QuantTheme.mono(
                                  size: 8.5,
                                  color: const Color(0xFF93C5FD),
                                  weight: FontWeight.w800),
                            ),
                          ),
                          GestureDetector(
                            onTap: () => PreSpikeHistorySheet.show(context,
                                index: index),
                            child: Text(
                              'VIEW LOG →',
                              style: QuantTheme.mono(
                                  size: 8.4,
                                  color: const Color(0xFF38BDF8),
                                  weight: FontWeight.w800),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      if (spikes.isEmpty)
                        Text(
                          'No Pre-Spike ignitions logged yet for ${index.label}. Auto-scanning closed 1m candles...',
                          style: QuantTheme.label(size: 10),
                        )
                      else
                        ...spikes.map((s) {
                          final tInfo =
                              formatIstTimeAndAge(s.minuteBucketMs, nowMs);
                          final isCall = s.optionType.toUpperCase() == 'CE';
                          final liveNow = _resolveLiveLtp(s.strike, isCall);
                          final followDelta = liveNow != null
                              ? (liveNow - s.priceLevel)
                              : null;
                          final followStr = followDelta != null
                              ? ' → ₹${liveNow!.toStringAsFixed(1)} (${followDelta >= 0 ? "+" : ""}${followDelta.toStringAsFixed(1)})'
                              : '';
                          final followCol = followDelta == null
                              ? QuantTheme.positive
                              : (followDelta >= 0
                                  ? QuantTheme.positive
                                  : QuantTheme.negative);

                          return Opacity(
                            opacity: tInfo.isStale ? 0.62 : 1.0,
                            child: GestureDetector(
                              onTap: () => _openStrikePopup(
                                context,
                                strike: s.strike,
                                optionType: s.optionType,
                                expiry: s.expiry,
                                contractId: s.contractId,
                                refPrice: liveNow ?? s.priceLevel,
                              ),
                              child: Container(
                                width: double.infinity,
                                margin: const EdgeInsets.only(bottom: 5),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 9, vertical: 7),
                                decoration: BoxDecoration(
                                  color: followCol.withOpacity(0.11),
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(
                                    color: tInfo.isStale
                                        ? Colors.white.withOpacity(0.14)
                                        : followCol.withOpacity(0.55),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Expanded(
                                          child: Text(
                                            '⚡ ${s.strike} ${s.optionType} @ ₹${s.priceLevel.toStringAsFixed(1)}$followStr',
                                            style: QuantTheme.mono(
                                              size: 9.4,
                                              color: followCol,
                                              weight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF1E3A8A)
                                                .withOpacity(0.55),
                                            borderRadius:
                                                BorderRadius.circular(5),
                                          ),
                                          child: Text(
                                            '${tInfo.istTime} • ${tInfo.ageText}',
                                            style: QuantTheme.mono(
                                              size: 8.0,
                                              color: const Color(0xFFBAE6FD),
                                              weight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Ignition ${s.ignitionScore.toStringAsFixed(0)}% • Vol ${s.volRatio.toStringAsFixed(1)}x • ΔIV ${s.deltaIv >= 0 ? "+" : ""}${s.deltaIv.toStringAsFixed(1)}%${s.geometryNote.isNotEmpty ? " • ${s.geometryNote}" : ""}',
                                      style: QuantTheme.mono(
                                          size: 8.2,
                                          color: QuantTheme.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        }),
                      const SizedBox(height: 6),
                      Text(
                        'INSTITUTIONAL ENTRY PRICE-POINT LABELS (TAP FOR CHART)',
                        style: QuantTheme.mono(
                            size: 8.5,
                            color: const Color(0xFF93C5FD),
                            weight: FontWeight.w800),
                      ),
                      const SizedBox(height: 5),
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
                            final tInfo =
                                formatIstTimeAndAge(f.minuteBucketMs, nowMs);
                            final col = f.isBullish
                                ? QuantTheme.positive
                                : QuantTheme.negative;
                            return Opacity(
                              opacity: tInfo.isStale ? 0.62 : 1.0,
                              child: GestureDetector(
                                onTap: () => _openStrikePopup(
                                  context,
                                  strike: f.strike,
                                  optionType: f.optionType,
                                  expiry: f.expiry,
                                  contractId: f.contractId,
                                  refPrice: f.priceLevel,
                                ),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 4.5),
                                  decoration: BoxDecoration(
                                    color: col.withOpacity(0.13),
                                    borderRadius: BorderRadius.circular(7),
                                    border: Border.all(
                                        color: col.withOpacity(0.55)),
                                  ),
                                  child: Text(
                                    '${tInfo.istTime.replaceAll(" IST", "")} (${tInfo.ageText}) • ${f.strike}${f.optionType} ${f.tagLabel} (${f.oiDelta >= 0 ? "+" : ""}${f.oiDelta} OI)',
                                    style: QuantTheme.mono(
                                      size: 8.5,
                                      color: col,
                                      weight: FontWeight.w800,
                                    ),
                                  ),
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
      },
    );
  }

  Widget _simpleKronosBox(String title, KronosMiniVerdict? v, double liveSpot) {
    final fmt = AutoQuantLifecycleEngine.formatSimpleKronosView(
      v,
      fallbackSpot: liveSpot,
    );
    final Color rimCol = v == null
        ? const Color(0xFF475569)
        : (v.bias == KronosMiniBias.bullish
            ? const Color(0xFF10F07A)
            : (v.bias == KronosMiniBias.bearish
                ? const Color(0xFFFF4567)
                : const Color(0xFFF59E0B)));

    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              const Color(0xFF131D3B).withOpacity(0.92),
              Color.lerp(const Color(0xFF0B132B), rimCol, 0.14)!,
            ],
          ),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: rimCol.withOpacity(0.65), width: 1.0),
          boxShadow: [
            BoxShadow(
              color: rimCol.withOpacity(0.14),
              blurRadius: 8,
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: QuantTheme.mono(
                      size: 8.1,
                      color: const Color(0xFFCBD5E1),
                      weight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  fmt.biasLine,
                  style: QuantTheme.mono(
                    size: 7.9,
                    color: rimCol,
                    weight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3.5),
            Text(
              fmt.closeLine,
              style: QuantTheme.mono(
                size: 8.8,
                color: Colors.white,
                weight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 1.5),
            Text(
              fmt.targetLine,
              style: QuantTheme.mono(
                size: 9.0,
                color: rimCol == const Color(0xFFF59E0B)
                    ? const Color(0xFF10F07A)
                    : rimCol,
                weight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
