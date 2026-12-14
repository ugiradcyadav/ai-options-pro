import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../engine/mtf_sr_zones_engine.dart';
import '../../engine/option_vwap_ema_engine.dart';
import '../../engine/pre_spike_institutional_engine.dart';
import '../../engine/trendline_engine.dart';
import '../../engine/williams_fractal_engine.dart';
import '../theme/quant_theme.dart';

typedef LiveChartFeedSnapshot = ({
  List<SessionOptionBar> bars1m,
  double liveLtp,
  double? liveExchangeAtp,
  double? kronosTargetLine,
});

class HorizontalSrLevels {
  final List<double> supports;
  final List<double> resistances;

  const HorizontalSrLevels({
    required this.supports,
    required this.resistances,
  });

  static const empty = HorizontalSrLevels(supports: [], resistances: []);
}

class OptionPremiumChartMath {
  OptionPremiumChartMath._();

  static HorizontalSrLevels detectHorizontalSR(
    List<SessionOptionBar> bars, {
    int pivotWindow = 2,
    int maxPerSide = 2,
  }) {
    final wf = WilliamsFractalEngine.detect(
      bars,
      leftBars: pivotWindow,
      rightBars: pivotWindow,
      maxLevelsPerSide: maxPerSide,
    );
    return HorizontalSrLevels(
      supports: wf.supportLevels,
      resistances: wf.resistanceLevels,
    );
  }

  static String formatIstTime(int epochMs) {
    if (epochMs <= 0) return '--:--';
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    final hh = ist.hour.toString().padLeft(2, '0');
    final mm = ist.minute.toString().padLeft(2, '0');
    return '$hh:$mm IST';
  }

  static String formatCompactVol(int v) {
    if (v >= 1000000) return '${(v / 1000000.0).toStringAsFixed(1)}M';
    if (v >= 1000) return '${(v / 1000.0).toStringAsFixed(1)}k';
    return '$v';
  }

  static String _istDayOf(int epochMs) {
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    return '${ist.year}-${ist.month}-${ist.day}';
  }

  /// Computes daily-reset Session VWAP + continuous 6 EMA / 9 EMA so multi-day charts
  /// always show true intraday Session VWAP from 09:15 IST of each session.
  static ({List<double> vwap, List<double> ema6, List<double> ema9}) computeDailySessionOverlays({
    required List<SessionOptionBar> bars,
    double? liveLtp,
    double? liveExchangeAtp,
  }) {
    if (bars.isEmpty) {
      return (vwap: const <double>[], ema6: const <double>[], ema9: const <double>[]);
    }
    double cumPv = 0.0;
    double cumVol = 0.0;
    String curDay = '';
    double ema6 = bars.first.close;
    double ema9 = bars.first.close;
    const double k6 = 2.0 / (6.0 + 1.0);
    const double k9 = 2.0 / (9.0 + 1.0);

    final vwapSeries = <double>[];
    final ema6Series = <double>[];
    final ema9Series = <double>[];

    for (int i = 0; i < bars.length; i++) {
      final b = bars[i];
      final dKey = _istDayOf(b.minuteBucketMs);
      if (dKey != curDay) {
        curDay = dKey;
        cumPv = 0.0;
        cumVol = 0.0;
      }
      final closePrice = (i == bars.length - 1 && liveLtp != null && liveLtp > 0)
          ? liveLtp
          : b.close;
      final vol = math.max(1, b.barVolume).toDouble();
      final tp = (math.max(b.high, closePrice) +
              math.min(b.low, closePrice) +
              closePrice) /
          3.0;
      cumPv += tp * vol;
      cumVol += vol;
      final calcVwap = cumVol > 0 ? (cumPv / cumVol) : closePrice;
      final vwapAtBar =
          (i == bars.length - 1 && liveExchangeAtp != null && liveExchangeAtp > 0)
              ? liveExchangeAtp
              : (b.exchangeAtp != null && b.exchangeAtp! > 0
                  ? b.exchangeAtp!
                  : calcVwap);

      if (i == 0) {
        ema6 = closePrice;
        ema9 = closePrice;
      } else {
        ema6 = (closePrice - ema6) * k6 + ema6;
        ema9 = (closePrice - ema9) * k9 + ema9;
      }
      vwapSeries.add(vwapAtBar);
      ema6Series.add(ema6);
      ema9Series.add(ema9);
    }
    return (vwap: vwapSeries, ema6: ema6Series, ema9: ema9Series);
  }
}

/// TradingView-grade native 60fps Candlestick Chart (Options & Index Spot):
/// - Timeframes: 1m | 3m | 5m (plus 15m for Index Spot)
/// - Auto Multi-Timeframe S/R Zones (ATR-scaled boxes, weighted clustering, touch count & RES/SUP Flips)
/// - Williams Fractals Swing High/Low (25L/2R default -> WF25 | WF12 | WF5)
/// - Daily-Reset Session VWAP + 6 EMA + 9 EMA + Pivot Trendlines + Volume histogram
/// - PDH / PDL / PWH / PWL / SL / TP / Institutional Footprint / Kronos Projection overlays
/// - Interactive Crosshair OHLCV HUD + Nearest MTF S/R HUD + Pinch-Zoom + Drag-Pan + Fullscreen Expand
class OptionPremiumChart extends StatefulWidget {
  final String symbolTitle;
  final List<SessionOptionBar> bars1m;
  final double liveLtp;
  final double? liveExchangeAtp;
  final double? slLine;
  final double? tpLine;
  final double? pdhLine;
  final double? pdlLine;
  final double? pwhLine;
  final double? pwlLine;
  final double? kronosTargetLine;
  final InstitutionalFootprintEvent? topFootprint;
  final List<int> availableTimeframes;
  final bool isIndexSpot;
  final double chartHeight;
  final bool isFullscreen;
  final LiveChartFeedSnapshot Function()? liveFeedBuilder;

  const OptionPremiumChart({
    super.key,
    required this.symbolTitle,
    required this.bars1m,
    required this.liveLtp,
    this.liveExchangeAtp,
    this.slLine,
    this.tpLine,
    this.pdhLine,
    this.pdlLine,
    this.pwhLine,
    this.pwlLine,
    this.kronosTargetLine,
    this.topFootprint,
    this.availableTimeframes = const [1, 3, 5],
    this.isIndexSpot = false,
    this.chartHeight = 220,
    this.isFullscreen = false,
    this.liveFeedBuilder,
  });

  @override
  State<OptionPremiumChart> createState() => _OptionPremiumChartState();
}

class _OptionPremiumChartState extends State<OptionPremiumChart> {
  int _tfMinutes = 1;
  int _wfLeftBars = 25;
  int _visibleCount = 48;
  int _rightOffset = 0;
  int _touchedIdx = -1;
  bool _showMtfZones = true;
  bool _showVwap = true;
  bool _showEma = true;
  bool _showSr = true;
  bool _showTradeLines = true;

  double _scaleBaseCount = 48;
  double _dragAccumPx = 0.0;
  Timer? _liveTimer;
  double _lastTickLtp = 0.0;
  int _lastTickBarCount = 0;
  int _lastTickBucketMs = 0;

  @override
  void initState() {
    super.initState();
    _startLiveTickerIfNeeded();
  }

  @override
  void didUpdateWidget(covariant OptionPremiumChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.liveFeedBuilder == null && widget.liveFeedBuilder != null) {
      _startLiveTickerIfNeeded();
    } else if (oldWidget.liveFeedBuilder != null && widget.liveFeedBuilder == null) {
      _liveTimer?.cancel();
      _liveTimer = null;
    }
  }

  void _startLiveTickerIfNeeded() {
    if (widget.liveFeedBuilder == null) return;
    _liveTimer?.cancel();
    _liveTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted || widget.liveFeedBuilder == null) return;
      final snap = widget.liveFeedBuilder!();
      final lastBucket = snap.bars1m.isNotEmpty ? snap.bars1m.last.minuteBucketMs : 0;
      if ((snap.liveLtp - _lastTickLtp).abs() > 1e-4 ||
          snap.bars1m.length != _lastTickBarCount ||
          lastBucket != _lastTickBucketMs) {
        _lastTickLtp = snap.liveLtp;
        _lastTickBarCount = snap.bars1m.length;
        _lastTickBucketMs = lastBucket;
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _liveTimer?.cancel();
    super.dispose();
  }

  void _cycleWilliamsFractal() {
    setState(() {
      if (_wfLeftBars == 25) {
        _wfLeftBars = 12;
      } else if (_wfLeftBars == 12) {
        _wfLeftBars = 5;
      } else {
        _wfLeftBars = 25;
      }
    });
  }

  void _openFullscreen() {
    showDialog<void>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => Dialog.fullscreen(
        backgroundColor: QuantTheme.bgMain,
        child: _FullscreenChartDialog(
          symbolTitle: widget.symbolTitle,
          bars1m: widget.bars1m,
          liveLtp: widget.liveLtp,
          liveExchangeAtp: widget.liveExchangeAtp,
          slLine: widget.slLine,
          tpLine: widget.tpLine,
          pdhLine: widget.pdhLine,
          pdlLine: widget.pdlLine,
          pwhLine: widget.pwhLine,
          pwlLine: widget.pwlLine,
          kronosTargetLine: widget.kronosTargetLine,
          topFootprint: widget.topFootprint,
          availableTimeframes: widget.availableTimeframes,
          isIndexSpot: widget.isIndexSpot,
          liveFeedBuilder: widget.liveFeedBuilder,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final liveSnap = widget.liveFeedBuilder?.call();
    final effBars1m = liveSnap != null && liveSnap.bars1m.isNotEmpty
        ? liveSnap.bars1m
        : widget.bars1m;
    final effLiveLtp = (liveSnap != null && liveSnap.liveLtp > 0)
        ? liveSnap.liveLtp
        : widget.liveLtp;
    final effAtp = liveSnap?.liveExchangeAtp ?? widget.liveExchangeAtp;
    final effKronosTarget = liveSnap?.kronosTargetLine ?? widget.kronosTargetLine;

    final aggBars = OptionVwapEmaEngine.aggregateBars(
      effBars1m,
      _tfMinutes,
    );

    if (aggBars.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
        decoration: BoxDecoration(
          color: QuantTheme.bgMain,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: QuantTheme.border),
        ),
        child: Column(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(height: 8),
            Text(
              'Loading 1m candles for ${widget.symbolTitle}...',
              textAlign: TextAlign.center,
              style: QuantTheme.mono(size: 10, color: QuantTheme.textSecondary),
            ),
          ],
        ),
      );
    }

    final overlays = OptionPremiumChartMath.computeDailySessionOverlays(
      bars: aggBars,
      liveLtp: effLiveLtp > 0 ? effLiveLtp : aggBars.last.close,
      liveExchangeAtp: effAtp,
    );
    final fullWf = WilliamsFractalEngine.detect(
      aggBars,
      leftBars: _wfLeftBars,
      rightBars: 2,
      maxLevelsPerSide: 2,
    );
    final mtfSr = _showMtfZones
        ? MtfSrZonesEngine.analyze(
            bars1m: effBars1m,
            chartTfMinutes: _tfMinutes,
            isIndexSpot: widget.isIndexSpot,
          )
        : MtfSrAnalysis.empty;

    final total = aggBars.length;
    final minVis = math.min(12, total);
    final maxVis = math.max(minVis, math.min(140, total));
    final clampedVis = _visibleCount.clamp(minVis, maxVis).toInt();
    final maxOff = math.max(0, total - clampedVis);
    final clampedOff = _rightOffset.clamp(0, maxOff).toInt();
    final endIdx = total - clampedOff;
    final startIdx = math.max(0, endIdx - clampedVis);

    final visBars = aggBars.sublist(startIdx, endIdx);
    final visVwap = overlays.vwap.sublist(startIdx, endIdx);
    final visEma6 = overlays.ema6.sublist(startIdx, endIdx);
    final visEma9 = overlays.ema9.sublist(startIdx, endIdx);

    final visHighPts = fullWf.swingHighs
        .where((p) => p.barIndex >= startIdx && p.barIndex < endIdx)
        .map((p) => WilliamsFractalPoint(
              barIndex: p.barIndex - startIdx,
              timestampMs: p.timestampMs,
              price: p.price,
              isHigh: true,
            ))
        .toList();
    final visLowPts = fullWf.swingLows
        .where((p) => p.barIndex >= startIdx && p.barIndex < endIdx)
        .map((p) => WilliamsFractalPoint(
              barIndex: p.barIndex - startIdx,
              timestampMs: p.timestampMs,
              price: p.price,
              isHigh: false,
            ))
        .toList();

    final enrichedForSr = visBars
        .map((b) => OneMinEnrichedBar(
              timestampMs: b.minuteBucketMs,
              contractId: '',
              indexName: '',
              expiry: '',
              strike: 0,
              optionType: 'OPT',
              strikeOffset: 0,
              underlyingSpot: 0.0,
              open: b.open,
              high: b.high,
              low: b.low,
              close: b.close,
              intervalVolume: b.barVolume,
              absoluteOi: 0,
              delta: 0.0,
              gamma: 0.0,
              theta: 0.0,
              vega: 0.0,
            ))
        .toList();
    final trendSr = TrendlineEngine.detect(enrichedForSr, pivotWindow: 2);

    final selIdx = (_touchedIdx >= 0 && _touchedIdx < visBars.length)
        ? _touchedIdx
        : (visBars.length - 1);
    final selBar = visBars[selIdx];
    final selVwap = visVwap[selIdx];
    final selEma6 = visEma6[selIdx];
    final selEma9 = visEma9[selIdx];
    final isBullSel = selBar.close >= selBar.open;

    final lastSwH = fullWf.lastSwingHigh?.price;
    final lastSwL = fullWf.lastSwingLow?.price;

    String fmtPx(double p) =>
        p >= 1000 ? p.toStringAsFixed(1) : p.toStringAsFixed(2);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: QuantTheme.bgMain,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: QuantTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Row 1: Timeframe switcher + MTF Zones + WF25 + VWAP + 6/9E + S/R + LVLS + Fit + Expand
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final tf in widget.availableTimeframes) ...[
                  _tfPill(tf),
                  const SizedBox(width: 4),
                ],
                const SizedBox(width: 2),
                _toggleChip('MTF', _showMtfZones, QuantTheme.accent,
                    () => setState(() => _showMtfZones = !_showMtfZones)),
                const SizedBox(width: 4),
                _toggleChip('WF$_wfLeftBars', _showSr, QuantTheme.accentCyan,
                    _cycleWilliamsFractal),
                const SizedBox(width: 4),
                _toggleChip('VWAP', _showVwap, QuantTheme.accentViolet,
                    () => setState(() => _showVwap = !_showVwap)),
                const SizedBox(width: 4),
                _toggleChip('6/9E', _showEma, QuantTheme.accentCyan,
                    () => setState(() => _showEma = !_showEma)),
                const SizedBox(width: 4),
                _toggleChip('S/R', _showSr, QuantTheme.positive,
                    () => setState(() => _showSr = !_showSr)),
                const SizedBox(width: 4),
                _toggleChip('LVLS', _showTradeLines, QuantTheme.negative,
                    () => setState(() => _showTradeLines = !_showTradeLines)),
                if (_rightOffset > 0 || _touchedIdx >= 0) ...[
                  const SizedBox(width: 4),
                  _actionIcon(Icons.center_focus_strong, 'Fit', () {
                    setState(() {
                      _rightOffset = 0;
                      _touchedIdx = -1;
                      _visibleCount = 48;
                    });
                  }),
                ],
                if (!widget.isFullscreen) ...[
                  const SizedBox(width: 4),
                  _actionIcon(Icons.open_in_full_rounded, 'Expand', _openFullscreen),
                ],
              ],
            ),
          ),
          const SizedBox(height: 5),
          // Row 2: OHLCV + VWAP/6E/9E + Nearest MTF S/R Zones HUD
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
            decoration: BoxDecoration(
              color: QuantTheme.bgPanel,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: QuantTheme.border.withOpacity(0.8)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '${OptionPremiumChartMath.formatIstTime(selBar.minuteBucketMs)} (${_tfMinutes}m)',
                      style: QuantTheme.mono(
                          size: 9.2,
                          color: QuantTheme.textSecondary,
                          weight: FontWeight.w800),
                    ),
                    Text(
                      'O ${selBar.open.toStringAsFixed(1)}  H ${selBar.high.toStringAsFixed(1)}  L ${selBar.low.toStringAsFixed(1)}  C ${selBar.close.toStringAsFixed(1)}',
                      style: QuantTheme.mono(
                        size: 9.2,
                        color: isBullSel
                            ? QuantTheme.positive
                            : QuantTheme.negative,
                        weight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  'V ${OptionPremiumChartMath.formatCompactVol(selBar.barVolume)} • VWAP ${selVwap.toStringAsFixed(1)} • 6E ${selEma6.toStringAsFixed(1)} / 9E ${selEma9.toStringAsFixed(1)}',
                  style: QuantTheme.mono(
                      size: 9.0, color: QuantTheme.accentViolet),
                ),
                if (_showMtfZones && mtfSr.totalActive > 0) ...[
                  const SizedBox(height: 2),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'MTF (${mtfSr.activeTfTags.join("+")}): '
                          'R ${mtfSr.nearestResistance != null ? "${fmtPx(mtfSr.nearestResistance!)} (${mtfSr.nearestResistanceDistPct != null && mtfSr.nearestResistanceDistPct! >= 0 ? "+" : ""}${mtfSr.nearestResistanceDistPct?.toStringAsFixed(2) ?? ""}%)" : "--"}  •  '
                          'S ${mtfSr.nearestSupport != null ? "${fmtPx(mtfSr.nearestSupport!)} (${mtfSr.nearestSupportDistPct?.toStringAsFixed(2) ?? ""}%)" : "--"}',
                          overflow: TextOverflow.ellipsis,
                          style: QuantTheme.mono(
                            size: 8.8,
                            color: QuantTheme.accent,
                            weight: FontWeight.w800,
                          ),
                        ),
                      ),
                      if (mtfSr.activeAlertBadge.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(left: 4),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(
                            color: (mtfSr.alertBullBreakout || mtfSr.alertSupportTest
                                    ? QuantTheme.positive
                                    : QuantTheme.negative)
                                .withOpacity(0.16),
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            mtfSr.activeAlertBadge,
                            style: QuantTheme.mono(
                              size: 7.5,
                              color: mtfSr.alertBullBreakout || mtfSr.alertSupportTest
                                  ? QuantTheme.positive
                                  : QuantTheme.negative,
                              weight: FontWeight.w800,
                            ),
                          ),
                        ),
                    ],
                  ),
                ] else if (lastSwH != null || lastSwL != null) ...[
                  const SizedBox(height: 1.5),
                  Text(
                    'WF${fullWf.effectiveLeftBars}L Swings: High ${lastSwH != null ? lastSwH.toStringAsFixed(1) : "--"}  •  Low ${lastSwL != null ? lastSwL.toStringAsFixed(1) : "--"}',
                    style: QuantTheme.mono(
                        size: 9.0,
                        color: QuantTheme.accentCyan,
                        weight: FontWeight.w800),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 5),
          // Row 3: Interactive 60fps Canvas
          LayoutBuilder(
            builder: (ctx, box) {
              final chartW = box.maxWidth;
              final plotW = math.max(80.0, chartW - 52.0);

              void updateCrosshair(double localX) {
                if (visBars.isEmpty) return;
                final frac = (localX / plotW).clamp(0.0, 0.999).toDouble();
                final idx = (frac * visBars.length)
                    .floor()
                    .clamp(0, visBars.length - 1)
                    .toInt();
                if (_touchedIdx != idx) {
                  setState(() => _touchedIdx = idx);
                }
              }

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => updateCrosshair(d.localPosition.dx),
                onLongPressStart: (d) => updateCrosshair(d.localPosition.dx),
                onLongPressMoveUpdate: (d) => updateCrosshair(d.localPosition.dx),
                onDoubleTap: () => setState(() {
                  _touchedIdx = -1;
                  _rightOffset = 0;
                  _visibleCount = 48;
                }),
                onScaleStart: (details) {
                  _scaleBaseCount = _visibleCount.toDouble();
                  _dragAccumPx = 0.0;
                },
                onScaleUpdate: (details) {
                  if (details.pointerCount >= 2) {
                    final nextCount = (_scaleBaseCount / details.scale)
                        .round()
                        .clamp(12, math.max(12, math.min(140, total)))
                        .toInt();
                    if (nextCount != _visibleCount) {
                      setState(() => _visibleCount = nextCount);
                    }
                  } else if (_touchedIdx >= 0) {
                    updateCrosshair(details.localFocalPoint.dx);
                  } else {
                    _dragAccumPx += details.focalPointDelta.dx;
                    final pxPerBar = math.max(4.0, plotW / visBars.length);
                    final deltaBars = (_dragAccumPx / pxPerBar).truncate();
                    if (deltaBars != 0) {
                      _dragAccumPx -= deltaBars * pxPerBar;
                      final nextOff =
                          (_rightOffset + deltaBars).clamp(0, maxOff).toInt();
                      if (nextOff != _rightOffset) {
                        setState(() => _rightOffset = nextOff);
                      }
                    }
                  }
                },
                child: Container(
                  width: chartW,
                  height: widget.chartHeight,
                  decoration: BoxDecoration(
                    color: QuantTheme.bgPanel,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: QuantTheme.border),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: CustomPaint(
                      size: Size(chartW, widget.chartHeight),
                      painter: _OptionPremiumChartPainter(
                        bars: visBars,
                        startBarGlobalIdx: startIdx,
                        vwap: visVwap,
                        ema6: visEma6,
                        ema9: visEma9,
                        trendSr: trendSr,
                        mtfSr: mtfSr,
                        wfHighPts: visHighPts,
                        wfLowPts: visLowPts,
                        wfResLevels: fullWf.resistanceLevels,
                        wfSupLevels: fullWf.supportLevels,
                        wfLabel: 'W${fullWf.effectiveLeftBars}',
                        liveLtp: effLiveLtp > 0 ? effLiveLtp : visBars.last.close,
                        slLine: _showTradeLines ? widget.slLine : null,
                        tpLine: _showTradeLines ? widget.tpLine : null,
                        pdhLine: _showTradeLines ? widget.pdhLine : null,
                        pdlLine: _showTradeLines ? widget.pdlLine : null,
                        pwhLine: _showTradeLines ? widget.pwhLine : null,
                        pwlLine: _showTradeLines ? widget.pwlLine : null,
                        kronosTargetLine:
                            _showTradeLines ? effKronosTarget : null,
                        footprint: widget.topFootprint,
                        showMtfZones: _showMtfZones,
                        showVwap: _showVwap,
                        showEma: _showEma,
                        showSr: _showSr,
                        touchedIdx: _touchedIdx,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 3),
          Text(
            _touchedIdx >= 0
                ? 'Crosshair locked • Drag to inspect OHLC • Double-tap to unlock & pan'
                : 'MTF S/R Zones (${mtfSr.supportZones.length}S/${mtfSr.resistanceZones.length}R) + WF$_wfLeftBars • Pinch zoom • Drag pan',
            style: QuantTheme.mono(size: 8.0, color: QuantTheme.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _tfPill(int mins) {
    final active = _tfMinutes == mins;
    return GestureDetector(
      onTap: () => setState(() {
        _tfMinutes = mins;
        _rightOffset = 0;
        _touchedIdx = -1;
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
        decoration: BoxDecoration(
          color: active ? QuantTheme.headerNavy : QuantTheme.bgPanel,
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
            color: active ? QuantTheme.headerNavy : QuantTheme.border,
          ),
        ),
        child: Text(
          '${mins}m',
          style: QuantTheme.mono(
            size: 9,
            color: active ? Colors.white : QuantTheme.textPrimary,
            weight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  Widget _toggleChip(String label, bool active, Color col, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3.5),
        decoration: BoxDecoration(
          color: active ? col.withOpacity(0.14) : QuantTheme.bgPanel,
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
            color: active ? col.withOpacity(0.75) : QuantTheme.border,
          ),
        ),
        child: Text(
          label,
          style: QuantTheme.mono(
            size: 8.5,
            color: active ? col : QuantTheme.textSecondary,
            weight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  Widget _actionIcon(IconData icon, String tooltip, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Tooltip(
        message: tooltip,
        child: Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: QuantTheme.bgPanel,
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: QuantTheme.border),
          ),
          child: Icon(icon, size: 13, color: QuantTheme.headerNavy),
        ),
      ),
    );
  }
}

class _FullscreenChartDialog extends StatefulWidget {
  final String symbolTitle;
  final List<SessionOptionBar> bars1m;
  final double liveLtp;
  final double? liveExchangeAtp;
  final double? slLine;
  final double? tpLine;
  final double? pdhLine;
  final double? pdlLine;
  final double? pwhLine;
  final double? pwlLine;
  final double? kronosTargetLine;
  final InstitutionalFootprintEvent? topFootprint;
  final List<int> availableTimeframes;
  final bool isIndexSpot;
  final LiveChartFeedSnapshot Function()? liveFeedBuilder;

  const _FullscreenChartDialog({
    required this.symbolTitle,
    required this.bars1m,
    required this.liveLtp,
    this.liveExchangeAtp,
    this.slLine,
    this.tpLine,
    this.pdhLine,
    this.pdlLine,
    this.pwhLine,
    this.pwlLine,
    this.kronosTargetLine,
    this.topFootprint,
    this.availableTimeframes = const [1, 3, 5],
    this.isIndexSpot = false,
    this.liveFeedBuilder,
  });

  @override
  State<_FullscreenChartDialog> createState() => _FullscreenChartDialogState();
}

class _FullscreenChartDialogState extends State<_FullscreenChartDialog> {
  Timer? _timer;
  double _prevLtp = 0.0;
  int _flashDir = 0; // +1 up, -1 down, 0 flat

  @override
  void initState() {
    super.initState();
    _prevLtp = widget.liveLtp;
    if (widget.liveFeedBuilder != null) {
      _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (!mounted) return;
        final snap = widget.liveFeedBuilder!();
        if (snap.liveLtp > 0 && (snap.liveLtp - _prevLtp).abs() > 1e-4) {
          _flashDir = snap.liveLtp > _prevLtp ? 1 : -1;
          _prevLtp = snap.liveLtp;
        }
        setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenH = MediaQuery.of(context).size.height;
    final snap = widget.liveFeedBuilder?.call();
    final curBars = (snap != null && snap.bars1m.isNotEmpty) ? snap.bars1m : widget.bars1m;
    final curLtp = (snap != null && snap.liveLtp > 0) ? snap.liveLtp : widget.liveLtp;
    final curAtp = snap?.liveExchangeAtp ?? widget.liveExchangeAtp;
    final curKronos = snap?.kronosTargetLine ?? widget.kronosTargetLine;
    final ltpCol = _flashDir > 0
        ? const Color(0xFF4ADE80)
        : (_flashDir < 0 ? const Color(0xFFF87171) : Colors.white);

    return Scaffold(
      backgroundColor: QuantTheme.bgMain,
      appBar: AppBar(
        backgroundColor: QuantTheme.headerNavy,
        foregroundColor: Colors.white,
        title: Row(
          children: [
            Expanded(
              child: Text(
                '${widget.symbolTitle} • ${curLtp.toStringAsFixed(2)}',
                overflow: TextOverflow.ellipsis,
                style: QuantTheme.heading(size: 14, color: ltpCol),
              ),
            ),
            if (widget.liveFeedBuilder != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF16A34A).withOpacity(0.25),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: const Color(0xFF4ADE80), width: 0.7),
                ),
                child: Text(
                  'LIVE',
                  style: QuantTheme.mono(
                    size: 8.5,
                    color: const Color(0xFF4ADE80),
                    weight: FontWeight.w800,
                  ),
                ),
              ),
          ],
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(10),
        child: OptionPremiumChart(
          symbolTitle: widget.symbolTitle,
          bars1m: curBars,
          liveLtp: curLtp,
          liveExchangeAtp: curAtp,
          slLine: widget.slLine,
          tpLine: widget.tpLine,
          pdhLine: widget.pdhLine,
          pdlLine: widget.pdlLine,
          pwhLine: widget.pwhLine,
          pwlLine: widget.pwlLine,
          kronosTargetLine: curKronos,
          topFootprint: widget.topFootprint,
          availableTimeframes: widget.availableTimeframes,
          isIndexSpot: widget.isIndexSpot,
          chartHeight: math.max(320.0, screenH - 255.0),
          isFullscreen: true,
          liveFeedBuilder: widget.liveFeedBuilder,
        ),
      ),
    );
  }
}

class _OptionPremiumChartPainter extends CustomPainter {
  final List<SessionOptionBar> bars;
  final int startBarGlobalIdx;
  final List<double> vwap;
  final List<double> ema6;
  final List<double> ema9;
  final TrendlineAnalysis trendSr;
  final MtfSrAnalysis mtfSr;
  final List<WilliamsFractalPoint> wfHighPts;
  final List<WilliamsFractalPoint> wfLowPts;
  final List<double> wfResLevels;
  final List<double> wfSupLevels;
  final String wfLabel;
  final double liveLtp;
  final double? slLine;
  final double? tpLine;
  final double? pdhLine;
  final double? pdlLine;
  final double? pwhLine;
  final double? pwlLine;
  final double? kronosTargetLine;
  final InstitutionalFootprintEvent? footprint;
  final bool showMtfZones;
  final bool showVwap;
  final bool showEma;
  final bool showSr;
  final int touchedIdx;

  const _OptionPremiumChartPainter({
    required this.bars,
    required this.startBarGlobalIdx,
    required this.vwap,
    required this.ema6,
    required this.ema9,
    required this.trendSr,
    required this.mtfSr,
    required this.wfHighPts,
    required this.wfLowPts,
    required this.wfResLevels,
    required this.wfSupLevels,
    required this.wfLabel,
    required this.liveLtp,
    required this.slLine,
    required this.tpLine,
    required this.pdhLine,
    required this.pdlLine,
    required this.pwhLine,
    required this.pwlLine,
    required this.kronosTargetLine,
    required this.footprint,
    required this.showMtfZones,
    required this.showVwap,
    required this.showEma,
    required this.showSr,
    required this.touchedIdx,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty) return;

    const double rightAxisW = 52.0;
    const double bottomAxisH = 16.0;
    const double topPad = 10.0;
    final double plotW = math.max(40.0, size.width - rightAxisW);
    final double usableH = math.max(40.0, size.height - bottomAxisH - topPad);
    final double pricePaneH = usableH * 0.78;
    final double volTop = topPad + pricePaneH + 4.0;
    final double volPaneH = math.max(12.0, usableH - pricePaneH - 4.0);

    double minP = bars.first.low;
    double maxP = bars.first.high;
    int maxVol = 1;
    for (int i = 0; i < bars.length; i++) {
      final b = bars[i];
      if (b.low < minP) minP = b.low;
      if (b.high > maxP) maxP = b.high;
      if (b.barVolume > maxVol) maxVol = b.barVolume;
      if (showVwap && i < vwap.length && vwap[i] > 0) {
        if (vwap[i] < minP) minP = vwap[i];
        if (vwap[i] > maxP) maxP = vwap[i];
      }
      if (showEma && i < ema6.length && ema6[i] > 0) {
        if (ema6[i] < minP) minP = ema6[i];
        if (ema6[i] > maxP) maxP = ema6[i];
      }
      if (showEma && i < ema9.length && ema9[i] > 0) {
        if (ema9[i] < minP) minP = ema9[i];
        if (ema9[i] > maxP) maxP = ema9[i];
      }
    }
    if (liveLtp > 0) {
      if (liveLtp < minP) minP = liveLtp;
      if (liveLtp > maxP) maxP = liveLtp;
    }
    final pad = math.max(0.8, (maxP - minP) * 0.11);
    minP = math.max(0.05, minP - pad);
    maxP += pad;
    final spanP = math.max(0.5, maxP - minP);

    double yOf(double price) =>
        topPad + ((maxP - price) / spanP) * pricePaneH;

    final barStep = plotW / bars.length;
    final bodyW = (barStep * 0.64).clamp(2.0, 12.0).toDouble();
    double xOf(int i) => (i + 0.5) * barStep;

    // 1. Grid + Right Y-Axis
    final gridPaint = Paint()
      ..color = QuantTheme.border.withOpacity(0.55)
      ..strokeWidth = 0.6;
    for (int g = 0; g <= 4; g++) {
      final py = topPad + (pricePaneH * g / 4.0);
      canvas.drawLine(Offset(0, py), Offset(plotW, py), gridPaint);
      final pVal = maxP - (spanP * g / 4.0);
      _drawText(
        canvas,
        pVal >= 1000 ? pVal.toStringAsFixed(0) : pVal.toStringAsFixed(1),
        Offset(plotW + 4, py - 5),
        QuantTheme.textSecondary,
        8.0,
      );
    }
    canvas.drawLine(
      Offset(plotW, 0),
      Offset(plotW, size.height - bottomAxisH),
      gridPaint,
    );
    canvas.drawLine(
      Offset(0, volTop - 2),
      Offset(plotW, volTop - 2),
      gridPaint,
    );

    // 2. Auto Multi-Timeframe S/R Zones (Shaded ATR Boxes + Border + TF/Touch/Flip Labels)
    if (showMtfZones) {
      final allZones = <MtfSrZone>[
        ...mtfSr.supportZones,
        ...mtfSr.resistanceZones,
      ];
      for (final z in allZones) {
        if (z.bot > maxP || z.top < minP) continue;
        final topY = yOf(z.top).clamp(topPad, topPad + pricePaneH).toDouble();
        final botY = yOf(z.bot).clamp(topPad, topPad + pricePaneH).toDouble();
        final boxH = math.max(3.0, botY - topY);

        final localOrigin = (z.originBarIdx - startBarGlobalIdx).clamp(0, bars.length - 1).toInt();
        final leftX = z.originBarIdx <= startBarGlobalIdx ? 0.0 : xOf(localOrigin);
        final rect = Rect.fromLTRB(leftX, topY, plotW, topY + boxH);

        final baseCol = z.isResistance
            ? const Color(0xFFF23645)
            : const Color(0xFF089981);

        canvas.drawRect(rect, Paint()..color = baseCol.withOpacity(0.16));
        canvas.drawRect(
          rect,
          Paint()
            ..color = baseCol.withOpacity(0.75)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.9,
        );

        // Right-aligned Pineify zone tag inside/next to zone
        final lblText = z.displayTag;
        final tp = TextPainter(
          text: TextSpan(
            text: lblText,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 7.3,
              color: Colors.white,
              fontWeight: FontWeight.w800,
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout(maxWidth: plotW * 0.6);

        final tagW = tp.width + 6.0;
        final tagH = 11.5;
        final tagX = math.max(2.0, plotW - tagW - 2.0);
        final tagY = (topY + (boxH - tagH) * 0.5)
            .clamp(topPad, topPad + pricePaneH - tagH)
            .toDouble();
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(tagX, tagY, tagW, tagH),
            const Radius.circular(2.5),
          ),
          Paint()..color = baseCol.withOpacity(0.84),
        );
        tp.paint(canvas, Offset(tagX + 3.0, tagY + 1.2));
      }
    }

    // 3. Williams Fractal Horizontal Swing S/R Levels + Diagonal Pivot Trendlines
    if (showSr) {
      for (final sup in wfSupLevels) {
        if (sup >= minP && sup <= maxP) {
          final sy = yOf(sup);
          _drawDashedHLine(
            canvas,
            sy,
            plotW,
            QuantTheme.positive.withOpacity(0.70),
            dash: 5,
            gap: 4,
            width: 1.05,
          );
          _drawRightTag(
            canvas,
            plotW,
            sy,
            '${wfLabel}L',
            QuantTheme.positive.withOpacity(0.90),
          );
          _drawText(
            canvas,
            '${wfLabel} LOW ${sup.toStringAsFixed(1)}',
            Offset(4, math.min(topPad + pricePaneH - 10, sy + 2)),
            QuantTheme.positive,
            7.4,
            weight: FontWeight.w800,
          );
        }
      }
      for (final res in wfResLevels) {
        if (res >= minP && res <= maxP) {
          final ry = yOf(res);
          _drawDashedHLine(
            canvas,
            ry,
            plotW,
            QuantTheme.negative.withOpacity(0.70),
            dash: 5,
            gap: 4,
            width: 1.05,
          );
          _drawRightTag(
            canvas,
            plotW,
            ry,
            '${wfLabel}H',
            QuantTheme.negative.withOpacity(0.90),
          );
          _drawText(
            canvas,
            '${wfLabel} HIGH ${res.toStringAsFixed(1)}',
            Offset(4, math.max(topPad, ry - 10)),
            QuantTheme.negative,
            7.4,
            weight: FontWeight.w800,
          );
        }
      }
      if (trendSr.supportLine != null) {
        final s = trendSr.supportLine!;
        final p1 = Offset(xOf(s.startIdx), yOf(s.startPrice).clamp(topPad, topPad + pricePaneH).toDouble());
        final p2 = Offset(xOf(s.endIdx), yOf(s.endPrice).clamp(topPad, topPad + pricePaneH).toDouble());
        canvas.drawLine(
          p1,
          p2,
          Paint()
            ..color = QuantTheme.positive.withOpacity(0.50)
            ..strokeWidth = 1.0,
        );
      }
      if (trendSr.resistanceLine != null) {
        final r = trendSr.resistanceLine!;
        final p1 = Offset(xOf(r.startIdx), yOf(r.startPrice).clamp(topPad, topPad + pricePaneH).toDouble());
        final p2 = Offset(xOf(r.endIdx), yOf(r.endPrice).clamp(topPad, topPad + pricePaneH).toDouble());
        canvas.drawLine(
          p1,
          p2,
          Paint()
            ..color = QuantTheme.negative.withOpacity(0.50)
            ..strokeWidth = 1.0,
        );
      }
    }

    // 4. PDH / PDL / PWH / PWL / Kronos Target / Institutional Footprint / SL / TP Lines
    if (pdhLine != null && pdhLine! >= minP && pdhLine! <= maxP) {
      final y = yOf(pdhLine!);
      _drawDashedHLine(
        canvas,
        y,
        plotW,
        QuantTheme.accent,
        dash: 4,
        gap: 4,
        width: 1.0,
      );
      _drawRightTag(canvas, plotW, y, 'PDH', QuantTheme.accent);
    }
    if (pdlLine != null && pdlLine! >= minP && pdlLine! <= maxP) {
      final y = yOf(pdlLine!);
      _drawDashedHLine(
        canvas,
        y,
        plotW,
        QuantTheme.accent,
        dash: 4,
        gap: 4,
        width: 1.0,
      );
      _drawRightTag(canvas, plotW, y, 'PDL', QuantTheme.accent);
    }
    if (pwhLine != null && pwhLine! >= minP && pwhLine! <= maxP) {
      final y = yOf(pwhLine!);
      _drawDashedHLine(canvas, y, plotW, const Color(0xFFFF9800), dash: 2, gap: 3, width: 1.0);
      _drawRightTag(canvas, plotW, y, 'PWH', const Color(0xFFFF9800));
    }
    if (pwlLine != null && pwlLine! >= minP && pwlLine! <= maxP) {
      final y = yOf(pwlLine!);
      _drawDashedHLine(canvas, y, plotW, const Color(0xFFFF9800), dash: 2, gap: 3, width: 1.0);
      _drawRightTag(canvas, plotW, y, 'PWL', const Color(0xFFFF9800));
    }
    if (kronosTargetLine != null &&
        kronosTargetLine! >= minP &&
        kronosTargetLine! <= maxP) {
      final y = yOf(kronosTargetLine!);
      _drawDashedHLine(canvas, y, plotW, const Color(0xFF7C3AED), dash: 3, gap: 3, width: 1.1);
      _drawRightTag(canvas, plotW, y, 'KRN', const Color(0xFF7C3AED));
    }
    if (footprint != null &&
        footprint!.priceLevel >= minP &&
        footprint!.priceLevel <= maxP) {
      final isBull = footprint!.type == InstitutionalFootprintType.instLong ||
          footprint!.type == InstitutionalFootprintType.shortCovering;
      final fc = isBull ? QuantTheme.positive : QuantTheme.negative;
      final fy = yOf(footprint!.priceLevel);
      _drawDashedHLine(canvas, fy, plotW, fc, dash: 3, gap: 3, width: 1.1);
      _drawText(
        canvas,
        footprint!.priceTag,
        Offset(4, math.max(topPad, fy - 11)),
        fc,
        8.0,
        weight: FontWeight.w800,
      );
    }
    if (slLine != null && slLine! > 0 && slLine! >= minP && slLine! <= maxP) {
      final sy = yOf(slLine!);
      _drawDashedHLine(canvas, sy, plotW, QuantTheme.negative, dash: 6, gap: 3, width: 1.2);
      _drawRightTag(canvas, plotW, sy, 'SL ${slLine!.toStringAsFixed(0)}', QuantTheme.negative);
    }
    if (tpLine != null && tpLine! > 0 && tpLine! >= minP && tpLine! <= maxP) {
      final ty = yOf(tpLine!);
      _drawDashedHLine(canvas, ty, plotW, QuantTheme.positive, dash: 6, gap: 3, width: 1.2);
      _drawRightTag(canvas, plotW, ty, 'TP ${tpLine!.toStringAsFixed(0)}', QuantTheme.positive);
    }

    // 5. Volume Histogram + Candlesticks
    final bullPaint = Paint()..color = QuantTheme.positive;
    final bearPaint = Paint()..color = QuantTheme.negative;

    for (int i = 0; i < bars.length; i++) {
      final b = bars[i];
      final cx = xOf(i);
      final isBull = b.close >= b.open;
      final paint = isBull ? bullPaint : bearPaint;

      final vh = (b.barVolume / maxVol) * volPaneH;
      canvas.drawRect(
        Rect.fromLTWH(
          cx - bodyW * 0.45,
          volTop + volPaneH - vh,
          bodyW * 0.90,
          math.max(1.0, vh),
        ),
        Paint()..color = (isBull ? QuantTheme.positive : QuantTheme.negative).withOpacity(0.32),
      );

      canvas.drawLine(
        Offset(cx, yOf(b.high)),
        Offset(cx, yOf(b.low)),
        Paint()
          ..color = isBull ? QuantTheme.positive : QuantTheme.negative
          ..strokeWidth = 1.1,
      );

      final topY = yOf(math.max(b.open, b.close));
      final botY = yOf(math.min(b.open, b.close));
      final bh = math.max(1.4, botY - topY);
      canvas.drawRect(
        Rect.fromLTWH(cx - bodyW * 0.5, topY, bodyW, bh),
        paint,
      );
    }

    // 6. Williams Fractal ▲ / ▼ Pivot Triangles
    if (showSr) {
      final highTriPaint = Paint()..color = QuantTheme.negative;
      for (final p in wfHighPts) {
        final cx = xOf(p.barIndex);
        final py = math.max(topPad + 5, yOf(p.price) - 4);
        final path = Path()
          ..moveTo(cx, py)
          ..lineTo(cx - 3.5, py - 5.5)
          ..lineTo(cx + 3.5, py - 5.5)
          ..close();
        canvas.drawPath(path, highTriPaint);
      }
      final lowTriPaint = Paint()..color = QuantTheme.positive;
      for (final p in wfLowPts) {
        final cx = xOf(p.barIndex);
        final py = math.min(topPad + pricePaneH - 5, yOf(p.price) + 4);
        final path = Path()
          ..moveTo(cx, py)
          ..lineTo(cx - 3.5, py + 5.5)
          ..lineTo(cx + 3.5, py + 5.5)
          ..close();
        canvas.drawPath(path, lowTriPaint);
      }
    }

    // 7. Daily-Reset Session VWAP + 6 EMA + 9 EMA
    if (showVwap) {
      _drawLineSeries(canvas, vwap, xOf, yOf, QuantTheme.accentViolet, 1.7);
    }
    if (showEma) {
      _drawLineSeries(canvas, ema6, xOf, yOf, QuantTheme.accentCyan, 1.35);
      _drawLineSeries(canvas, ema9, xOf, yOf, QuantTheme.warning, 1.35);
    }

    // 8. Live LTP horizontal dotted marker + right-axis pill
    if (liveLtp >= minP && liveLtp <= maxP) {
      final ly = yOf(liveLtp);
      _drawDashedHLine(
        canvas,
        ly,
        plotW,
        QuantTheme.headerNavy.withOpacity(0.55),
        dash: 2,
        gap: 3,
        width: 1.0,
      );
      _drawRightTag(
        canvas,
        plotW,
        ly,
        liveLtp >= 1000 ? liveLtp.toStringAsFixed(0) : liveLtp.toStringAsFixed(1),
        QuantTheme.headerNavy,
      );
    }

    // 9. Bottom IST Time Axis Labels
    final labelIdxs = <int>{0, bars.length ~/ 2, bars.length - 1}.toList()..sort();
    for (final li in labelIdxs) {
      final tStr = OptionPremiumChartMath.formatIstTime(bars[li].minuteBucketMs)
          .replaceAll(' IST', '');
      final lx = (xOf(li) - 14).clamp(2.0, math.max(2.0, plotW - 32.0)).toDouble();
      _drawText(
        canvas,
        tStr,
        Offset(lx, size.height - bottomAxisH + 3),
        QuantTheme.textSecondary,
        8.0,
      );
    }

    // 10. Interactive Crosshair
    if (touchedIdx >= 0 && touchedIdx < bars.length) {
      final cx = xOf(touchedIdx);
      final cy = yOf(bars[touchedIdx].close);
      final crossPaint = Paint()
        ..color = QuantTheme.headerNavy.withOpacity(0.65)
        ..strokeWidth = 0.9;
      canvas.drawLine(Offset(cx, topPad), Offset(cx, size.height - bottomAxisH), crossPaint);
      canvas.drawLine(Offset(0, cy), Offset(plotW, cy), crossPaint);
      canvas.drawCircle(Offset(cx, cy), 3.2, Paint()..color = QuantTheme.headerNavy);
      final cVal = bars[touchedIdx].close;
      _drawRightTag(
        canvas,
        plotW,
        cy,
        cVal >= 1000 ? cVal.toStringAsFixed(0) : cVal.toStringAsFixed(1),
        QuantTheme.textSecondary,
      );
    }
  }

  void _drawLineSeries(
    Canvas canvas,
    List<double> series,
    double Function(int) xOf,
    double Function(double) yOf,
    Color color,
    double width,
  ) {
    if (series.length < 2) return;
    final path = Path();
    bool started = false;
    for (int i = 0; i < series.length; i++) {
      final v = series[i];
      if (v <= 0) continue;
      final pt = Offset(xOf(i), yOf(v));
      if (!started) {
        path.moveTo(pt.dx, pt.dy);
        started = true;
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    if (started) {
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = width
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  void _drawDashedHLine(
    Canvas canvas,
    double y,
    double maxX,
    Color color, {
    double dash = 5,
    double gap = 3,
    double width = 1.0,
  }) {
    final p = Paint()
      ..color = color
      ..strokeWidth = width;
    double x = 0.0;
    while (x < maxX) {
      final nx = math.min(maxX, x + dash);
      canvas.drawLine(Offset(x, y), Offset(nx, y), p);
      x += dash + gap;
    }
  }

  void _drawRightTag(
    Canvas canvas,
    double plotW,
    double y,
    String text,
    Color bg,
  ) {
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(plotW + 1, y - 7, 50, 14),
      const Radius.circular(3),
    );
    canvas.drawRRect(rect, Paint()..color = bg);
    _drawText(canvas, text, Offset(plotW + 3.5, y - 5), Colors.white, 7.5,
        weight: FontWeight.w800);
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset offset,
    Color color,
    double size, {
    FontWeight weight = FontWeight.w600,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: size,
          color: color,
          fontWeight: weight,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: 160);
    tp.paint(canvas, offset);
  }

  @override
  bool shouldRepaint(covariant _OptionPremiumChartPainter oldDelegate) => true;
}
