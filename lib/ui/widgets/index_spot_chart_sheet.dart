import '../../core/app_error_logger.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../data/angel_smartapi_engine.dart';
import '../../data/expiry_historical_backfill_engine.dart';
import '../../data/forever_db.dart';
import '../../data/market_data_engine.dart';
import '../../engine/auto_quant_lifecycle_engine.dart';
import '../../engine/kronos_mini_engine.dart';
import '../../engine/option_vwap_ema_engine.dart';
import '../../engine/spot_candle_sanitizer.dart';
import '../theme/quant_theme.dart';
import 'option_premium_chart.dart';

class IndexSpotChartMath {
  IndexSpotChartMath._();

  static String _istDayKey(int epochMs) {
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    return '${ist.year}-${ist.month.toString().padLeft(2, '0')}-${ist.day.toString().padLeft(2, '0')}';
  }

  /// Computes Previous Trading Day High (PDH) & Low (PDL) from chronological multi-day spot bars.
  static ({double? pdh, double? pdl, String? prevDayLabel}) computePreviousDayHighLow(
    List<SessionOptionBar> spotBars,
  ) {
    if (spotBars.length < 5) {
      return (pdh: null, pdl: null, prevDayLabel: null);
    }
    final latestDay = _istDayKey(spotBars.last.minuteBucketMs);
    String? prevDay;
    for (int i = spotBars.length - 1; i >= 0; i--) {
      final d = _istDayKey(spotBars[i].minuteBucketMs);
      if (d != latestDay) {
        prevDay = d;
        break;
      }
    }
    if (prevDay == null) {
      return (pdh: null, pdl: null, prevDayLabel: null);
    }
    double? hi;
    double? lo;
    for (final b in spotBars) {
      if (_istDayKey(b.minuteBucketMs) != prevDay) continue;
      if (b.high > 0 && (hi == null || b.high > hi)) hi = b.high;
      if (b.low > 0 && (lo == null || b.low < lo)) lo = b.low;
    }
    return (pdh: hi, pdl: lo, prevDayLabel: prevDay);
  }

  /// Computes Previous ISO Week High (PWH) & Low (PWL) when multi-week spot bars are stored.
  static ({double? pwh, double? pwl}) computePreviousWeekHighLow(
    List<SessionOptionBar> spotBars,
  ) {
    if (spotBars.length < 20) return (pwh: null, pwl: null);
    int weekKeyOf(int epochMs) {
      final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
          .add(const Duration(hours: 5, minutes: 30));
      final mon = DateTime.utc(ist.year, ist.month, ist.day)
          .subtract(Duration(days: ist.weekday - 1));
      return mon.millisecondsSinceEpoch;
    }

    final curWeek = weekKeyOf(spotBars.last.minuteBucketMs);
    int? prevWeek;
    for (int i = spotBars.length - 1; i >= 0; i--) {
      final wk = weekKeyOf(spotBars[i].minuteBucketMs);
      if (wk != curWeek) {
        prevWeek = wk;
        break;
      }
    }
    if (prevWeek == null) return (pwh: null, pwl: null);
    double? hi;
    double? lo;
    for (final b in spotBars) {
      if (weekKeyOf(b.minuteBucketMs) != prevWeek) continue;
      if (b.high > 0 && (hi == null || b.high > hi)) hi = b.high;
      if (b.low > 0 && (lo == null || b.low < lo)) lo = b.low;
    }
    return (pwh: hi, pwl: lo);
  }
}

class IndexSpotChartSheet {
  IndexSpotChartSheet._();

  static Future<void> show(
    BuildContext context, {
    required UnderlyingIndex index,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _IndexSpotChartBody(initialIndex: index),
    );
  }
}

class _IndexSpotChartBody extends StatefulWidget {
  final UnderlyingIndex initialIndex;
  const _IndexSpotChartBody({required this.initialIndex});

  @override
  State<_IndexSpotChartBody> createState() => _IndexSpotChartBodyState();
}

class _IndexSpotChartBodyState extends State<_IndexSpotChartBody> {
  late UnderlyingIndex _index;
  List<SessionOptionBar> _spotBars = const [];
  LiveFormingCandleState? _formingState;
  bool _syncing = false;
  bool _repairedFlag = false;
  int _tickCounter = 0;
  Timer? _liveRefreshTimer;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _loadAndCatchUp(forceRepair: false);
    // 500ms real-time tick refresh for smooth live price & forming candle updates
    _liveRefreshTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      _tickCounter++;
      // Every 15 seconds (30 ticks), silently refresh DB bars to pick up newly closed exchange candles
      if (_tickCounter % 30 == 0 && !_syncing) {
        unawaited(_loadFromDb());
      } else {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _liveRefreshTimer?.cancel();
    super.dispose();
  }

  Future<bool> _loadFromDb() async {
    final raw = await ForeverDatabase.instance.getRecentBars(
      indexName: _index.label,
      optionType: 'SPOT',
      limit: 1500,
    );
    raw.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    final conv = raw
        .where((b) => b.close > 0)
        .map((b) => SessionOptionBar(
              minuteBucketMs: b.timestampMs,
              open: b.open > 0 ? b.open : b.close,
              high: b.high > 0 ? b.high : b.close,
              low: b.low > 0 ? b.low : b.close,
              close: b.close,
              barVolume: math.max(1, b.intervalVolume),
            ))
        .toList();

    final sanitized = SpotCandleSanitizer.sanitizeAndDeduplicateSpotBars(conv);
    if (mounted) {
      setState(() {
        _spotBars = sanitized.cleanBars;
      });
    }
    return sanitized.corruptionDetected;
  }

  /// Replaces today's/recent SPOT bars in SQLite directly from Angel One exchange `getCandleData`
  /// so mixed-tick corrupted live bars (flat ceiling/floor spikes) are permanently healed.
  Future<int> _repairSpotFromExchange(UnderlyingIndex idx) async {
    if (!AngelSmartApiEngine.instance.hasValidJwt) return 0;
    try {
      final win = ExpiryHistoricalBackfillEngine.buildIstDateWindow(
        tradingDaysBack: 2,
      );
      final rawSpot =
          await AngelSmartApiEngine.instance.fetchHistoricalCandlesRange1m(
        exchange: idx.spotExchange,
        symbolToken: ExpiryHistoricalBackfillEngine.spotTokenForIndex(idx),
        fromDateIst: win.fromIst,
        toDateIst: win.toIst,
      );
      final parsed = ExpiryHistoricalBackfillEngine.parseAngelCandleRows(rawSpot);
      if (parsed.isEmpty) return 0;
      final activeExp = MarketDataEngine.instance.selectedExpiry[idx] ?? '';
      final spotId = 'SPOT_${idx.dhanSymbol}';
      final toUpsert = parsed.map((s) {
        final bMs = (s.timestampMs ~/ 60000) * 60000;
        return OneMinEnrichedBar(
          timestampMs: bMs,
          contractId: spotId,
          indexName: idx.label,
          expiry: activeExp,
          strike: 0,
          optionType: 'SPOT',
          strikeOffset: 0,
          underlyingSpot: s.close,
          open: s.open,
          high: s.high,
          low: s.low,
          close: s.close,
          intervalVolume: s.volume,
          absoluteOi: 0,
          delta: 1.0,
          gamma: 0.0,
          theta: 0.0,
          vega: 0.0,
        );
      }).toList();
      final count = await ForeverDatabase.instance.upsertExchangeSpotBars(toUpsert);
      if (count > 0 && mounted) {
        setState(() {
          _formingState = null;
          _repairedFlag = true;
        });
      }
      return count;
    } catch (_err, _st) {
      AppErrorLogger.record('index_spot_chart', _err, _st);
      return 0;
    }
  }

  Future<void> _loadAndCatchUp({required bool forceRepair}) async {
    final corrupted = await _loadFromDb();
    if (!mounted) return;
    setState(() => _syncing = true);
    if (forceRepair || corrupted) {
      await _repairSpotFromExchange(_index);
    } else {
      await KronosMiniEngine.instance
          .catchUpSpotGapAndRefresh(_index, force: false);
    }
    await _loadFromDb();
    if (mounted) setState(() => _syncing = false);
  }

  LiveChartFeedSnapshot _buildLiveFeed() {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final liveSpot = MarketDataEngine.instance.spotPrices[_index] ??
        (_spotBars.isNotEmpty ? _spotBars.last.close : 0.0);

    final merged = SpotCandleSanitizer.mergeLiveFormingTick(
      baseBars: _spotBars,
      livePrice: liveSpot,
      nowMs: nowMs,
      currentState: _formingState,
    );
    _formingState = merged.nextState;

    final k1m = KronosMiniEngine.instance.latestFor(_index, timeframe: '1m');
    final k5m = KronosMiniEngine.instance.latestFor(_index, timeframe: '5m');
    final kronosTarget =
        k5m?.nativeForecast?.predClose ?? k1m?.nativeForecast?.predClose;

    return (
      bars1m: merged.bars,
      liveLtp: merged.nextState?.close ?? liveSpot,
      liveExchangeAtp: null,
      kronosTargetLine: kronosTarget,
    );
  }

  @override
  Widget build(BuildContext context) {
    final feed = _buildLiveFeed();
    final liveBars = feed.bars1m;
    final liveSpot = feed.liveLtp;

    final pd = IndexSpotChartMath.computePreviousDayHighLow(liveBars);
    final pw = IndexSpotChartMath.computePreviousWeekHighLow(liveBars);
    final k1m = KronosMiniEngine.instance.latestFor(_index, timeframe: '1m');
    final k5m = KronosMiniEngine.instance.latestFor(_index, timeframe: '5m');

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_index.label} Spot • ${liveSpot > 0 ? liveSpot.toStringAsFixed(2) : "SYNCING"}',
                          style: QuantTheme.heading(size: 14.5),
                        ),
                        Text(
                          '${liveBars.length} clean 1m bars • LIVE 500ms${_repairedFlag ? " • EXCH REPAIRED" : ""}${pd.pdh != null ? " • PDH ${pd.pdh!.toStringAsFixed(0)} / PDL ${pd.pdl!.toStringAsFixed(0)}" : ""}',
                          style: QuantTheme.mono(
                              size: 8.5, color: QuantTheme.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Repair & sync exchange 1m spot candles',
                    icon: _syncing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync_rounded, size: 19),
                    onPressed: _syncing
                        ? null
                        : () => _loadAndCatchUp(forceRepair: true),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // 4-Index instant switcher
              Row(
                children: UnderlyingIndex.values.map((u) {
                  final sel = u == _index;
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: ChoiceChip(
                        label: Text(u.dhanSymbol,
                            style: QuantTheme.mono(
                                size: 9,
                                color: sel ? Colors.white : QuantTheme.textPrimary,
                                weight: FontWeight.w800)),
                        selected: sel,
                        selectedColor: QuantTheme.headerNavy,
                        onSelected: (_) {
                          setState(() {
                            _index = u;
                            _formingState = null;
                            _repairedFlag = false;
                          });
                          _loadAndCatchUp(forceRepair: false);
                        },
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 6),
              if (k1m != null || k5m != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      _kChip('1m CLOSE', k1m),
                      const SizedBox(width: 6),
                      _kChip('5m CLOSE', k5m),
                    ],
                  ),
                ),
              OptionPremiumChart(
                symbolTitle: '${_index.label} SPOT',
                bars1m: liveBars,
                liveLtp: liveSpot,
                pdhLine: pd.pdh,
                pdlLine: pd.pdl,
                pwhLine: pw.pwh,
                pwlLine: pw.pwl,
                kronosTargetLine: feed.kronosTargetLine,
                availableTimeframes: const [1, 3, 5, 15],
                isIndexSpot: true,
                chartHeight: 295,
                liveFeedBuilder: _buildLiveFeed,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _kChip(String label, KronosMiniVerdict? v) {
    final col = v == null
        ? QuantTheme.textSecondary
        : (v.bias == KronosMiniBias.bullish
            ? QuantTheme.positive
            : (v.bias == KronosMiniBias.bearish
                ? QuantTheme.negative
                : QuantTheme.warning));
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: QuantTheme.bgMain,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: col.withOpacity(0.4)),
        ),
        child: Text(
          v == null
              ? '$label: Syncing...'
              : (() {
                  final f = AutoQuantLifecycleEngine.formatSimpleKronosView(v);
                  return '$label: ${f.closeLine.replaceAll("Last Close: ", "")} → ${f.targetLine.replaceAll("Next Est: ", "")}';
                })(),
          style: QuantTheme.mono(size: 8.5, color: col, weight: FontWeight.w800),
        ),
      ),
    );
  }
}
