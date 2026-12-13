import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../data/instrument_master_service.dart';
import '../../data/market_data_engine.dart';
import '../../engine/kronos_mini_engine.dart';
import '../../engine/pre_spike_institutional_engine.dart';
import '../theme/quant_theme.dart';
import 'kronos_history_sheet.dart';
import 'pattern_scorecard_sheet.dart';
import 'quick_trade_popup.dart';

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
            final nowMs = DateTime.now().millisecondsSinceEpoch;
            final k1m = KronosMiniEngine.instance.latestFor(index, timeframe: '1m');
            final k5m = KronosMiniEngine.instance.latestFor(index, timeframe: '5m');
            final cal = KronosMiniEngine.instance.calibration;
            final spikes = PreSpikeInstitutionalEngine.instance
                .preSpikesForIndex(index.label)
                .take(4)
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
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GestureDetector(
                            onTap: () => PatternScorecardSheet.show(context, index: index),
                            child: Container(
                              margin: const EdgeInsets.only(right: 4),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 3),
                              decoration: BoxDecoration(
                                color: QuantTheme.positive,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                'SCORE',
                                style: QuantTheme.mono(
                                  size: 8.2,
                                  color: Colors.white,
                                  weight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                          GestureDetector(
                            onTap: () => KronosHistorySheet.show(context, index: index),
                            child: Container(
                              margin: const EdgeInsets.only(right: 5),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 3),
                              decoration: BoxDecoration(
                                color: QuantTheme.headerNavy,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                'HISTORY',
                                style: QuantTheme.mono(
                                  size: 8.2,
                                  color: Colors.white,
                                  weight: FontWeight.w800,
                                ),
                              ),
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
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('PRE-SPIKE IGNITION RADAR (TAP FOR 1m CHART)',
                          style: QuantTheme.mono(
                              size: 8.8,
                              color: QuantTheme.textSecondary,
                              weight: FontWeight.w800)),
                    ],
                  ),
                  const SizedBox(height: 5),
                  if (spikes.isEmpty)
                    Text(
                      'Scanning closed 1m option candles for pre-spike squeeze & IV buildup...',
                      style: QuantTheme.label(size: 10),
                    )
                  else
                    ...spikes.map((s) {
                      final tInfo = formatIstTimeAndAge(s.minuteBucketMs, nowMs);
                      final isCall = s.optionType.toUpperCase() == 'CE';
                      final liveNow = _resolveLiveLtp(s.strike, isCall);
                      final followDelta =
                          liveNow != null ? (liveNow - s.closePrem) : null;
                      final followStr = followDelta != null
                          ? ' → ₹${liveNow!.toStringAsFixed(1)} (${followDelta >= 0 ? "+" : ""}${followDelta.toStringAsFixed(1)})'
                          : '';
                      final followCol = followDelta == null
                          ? QuantTheme.positive
                          : (followDelta >= 0
                              ? QuantTheme.positive
                              : QuantTheme.negative);

                      return Opacity(
                        opacity: tInfo.isStale ? 0.52 : 1.0,
                        child: GestureDetector(
                          onTap: () => _openStrikePopup(
                            context,
                            strike: s.strike,
                            optionType: s.optionType,
                            expiry: s.expiry,
                            contractId: s.contractId,
                            refPrice: liveNow ?? s.closePrem,
                          ),
                          child: Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(bottom: 5),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 6),
                            decoration: BoxDecoration(
                              color: QuantTheme.positive.withOpacity(0.07),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: (tInfo.isStale
                                        ? QuantTheme.border
                                        : QuantTheme.positive.withOpacity(0.45)),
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
                                        '⚡ ${s.strike} ${s.optionType} @ ₹${s.closePrem.toStringAsFixed(1)}$followStr',
                                        style: QuantTheme.mono(
                                          size: 9.5,
                                          color: followCol,
                                          weight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 5, vertical: 1.5),
                                      decoration: BoxDecoration(
                                        color: QuantTheme.headerNavy
                                            .withOpacity(0.10),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        '${tInfo.istTime} • ${tInfo.ageText}',
                                        style: QuantTheme.mono(
                                          size: 8.2,
                                          color: QuantTheme.headerNavy,
                                          weight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Ignition ${s.ignitionScore.toStringAsFixed(0)}% • Vol ${s.volRatio.toStringAsFixed(1)}x • ΔIV ${s.deltaIv >= 0 ? "+" : ""}${s.deltaIv.toStringAsFixed(1)}% • Tap to open Chart',
                                  style: QuantTheme.mono(
                                      size: 8.4,
                                      color: QuantTheme.textSecondary),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }),
                  const SizedBox(height: 6),
                  Text('INSTITUTIONAL ENTRY PRICE-POINT LABELS (TAP FOR CHART)',
                      style: QuantTheme.mono(
                          size: 8.8,
                          color: QuantTheme.textSecondary,
                          weight: FontWeight.w800)),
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
                        final isBull =
                            f.type == InstitutionalFootprintType.instLong ||
                                f.type ==
                                    InstitutionalFootprintType.shortCovering;
                        final col =
                            isBull ? QuantTheme.positive : QuantTheme.negative;
                        return Opacity(
                          opacity: tInfo.isStale ? 0.52 : 1.0,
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
                                  horizontal: 7, vertical: 4),
                              decoration: BoxDecoration(
                                color: col.withOpacity(0.10),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: col.withOpacity(0.45)),
                              ),
                              child: Text(
                                '${tInfo.istTime.replaceAll(" IST", "")} (${tInfo.ageText}) • ${f.strike}${f.optionType} ${f.priceTag} (${f.oiDelta >= 0 ? "+" : ""}${f.oiDelta} OI)',
                                style: QuantTheme.mono(
                                  size: 8.8,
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
