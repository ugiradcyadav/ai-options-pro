import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../engine/option_vwap_ema_engine.dart';
import '../../engine/pre_spike_institutional_engine.dart';
import '../../engine/trendline_engine.dart';
import '../theme/quant_theme.dart';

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

  /// Detects key horizontal Swing Support & Resistance price zones from visible option bars.
  static HorizontalSrLevels detectHorizontalSR(
    List<SessionOptionBar> bars, {
    int pivotWindow = 2,
    int maxPerSide = 2,
  }) {
    if (bars.length < (pivotWindow * 2 + 3)) return HorizontalSrLevels.empty;
    final refPrice = bars.last.close;
    if (refPrice <= 0) return HorizontalSrLevels.empty;

    final rawRes = <double>[];
    final rawSup = <double>[];

    for (int i = pivotWindow; i < bars.length - pivotWindow; i++) {
      bool isHigh = true;
      bool isLow = true;
      for (int k = 1; k <= pivotWindow; k++) {
        if (bars[i].high < bars[i - k].high || bars[i].high < bars[i + k].high) {
          isHigh = false;
        }
        if (bars[i].low > bars[i - k].low || bars[i].low > bars[i + k].low) {
          isLow = false;
        }
      }
      if (isHigh && bars[i].high > 0) rawRes.add(bars[i].high);
      if (isLow && bars[i].low > 0) rawSup.add(bars[i].low);
    }

    List<double> clusterLevels(List<double> levels, {required bool aboveRef}) {
      final filtered = levels
          .where((p) => aboveRef ? p >= refPrice * 0.995 : p <= refPrice * 1.005)
          .toList();
      if (filtered.isEmpty) return const [];
      // Sort closest to current price first
      filtered.sort((a, b) => (a - refPrice).abs().compareTo((b - refPrice).abs()));
      final merged = <double>[];
      final tol = math.max(0.60, refPrice * 0.008);
      for (final lvl in filtered) {
        final tooClose = merged.any((m) => (m - lvl).abs() <= tol);
        if (!tooClose) {
          merged.add(double.parse(lvl.toStringAsFixed(2)));
          if (merged.length >= maxPerSide) break;
        }
      }
      return merged;
    }

    return HorizontalSrLevels(
      supports: clusterLevels(rawSup, aboveRef: false),
      resistances: clusterLevels(rawRes, aboveRef: true),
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
}

/// TradingView-grade native 60fps Option Premium Candlestick Chart:
/// - 1m | 3m | 5m timeframe selector (live aggregated from today's 09:15 IST 1m session candles)
/// - Exact Session VWAP + 6 EMA + 9 EMA lines (100% synced with Selected Premium Analysis card)
/// - Auto S/R (Swing Horizontal Support/Resistance + Pivot Trendlines)
/// - SL / TP / Institutional Footprint price overlays + Volume histogram
/// - Interactive Crosshair OHLCV HUD + Pinch-Zoom + Drag-Pan + Fullscreen Expand
class OptionPremiumChart extends StatefulWidget {
  final String symbolTitle;
  final List<SessionOptionBar> bars1m;
  final double liveLtp;
  final double? liveExchangeAtp;
  final double? slLine;
  final double? tpLine;
  final InstitutionalFootprintEvent? topFootprint;
  final double chartHeight;
  final bool isFullscreen;

  const OptionPremiumChart({
    super.key,
    required this.symbolTitle,
    required this.bars1m,
    required this.liveLtp,
    this.liveExchangeAtp,
    this.slLine,
    this.tpLine,
    this.topFootprint,
    this.chartHeight = 220,
    this.isFullscreen = false,
  });

  @override
  State<OptionPremiumChart> createState() => _OptionPremiumChartState();
}

class _OptionPremiumChartState extends State<OptionPremiumChart> {
  int _tfMinutes = 1; // 1 | 3 | 5
  int _visibleCount = 40;
  int _rightOffset = 0; // 0 = latest candle anchored at right
  int _touchedIdx = -1;
  bool _showVwap = true;
  bool _showEma = true;
  bool _showSr = true;
  bool _showTradeLines = true;

  double _scaleBaseCount = 40;
  double _dragAccumPx = 0.0;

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
          topFootprint: widget.topFootprint,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final aggBars = OptionVwapEmaEngine.aggregateBars(
      widget.bars1m,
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
              'Loading today 09:15 IST 1m candles for ${widget.symbolTitle}...',
              textAlign: TextAlign.center,
              style: QuantTheme.mono(size: 10, color: QuantTheme.textSecondary),
            ),
          ],
        ),
      );
    }

    // Compute exact Session VWAP + 6 EMA + 9 EMA across the full session before slicing viewport
    final overlays = OptionVwapEmaEngine.computeOverlaySeries(
      bars: aggBars,
      liveLtp: widget.liveLtp > 0 ? widget.liveLtp : aggBars.last.close,
      liveExchangeAtp: widget.liveExchangeAtp,
    );

    final total = aggBars.length;
    final minVis = math.min(12, total);
    final maxVis = math.max(minVis, math.min(120, total));
    final clampedVis = _visibleCount.clamp(minVis, maxVis).toInt();
    final maxOff = math.max(0, total - clampedVis);
    final clampedOff = _rightOffset.clamp(0, maxOff).toInt();
    final endIdx = total - clampedOff;
    final startIdx = math.max(0, endIdx - clampedVis);

    final visBars = aggBars.sublist(startIdx, endIdx);
    final visVwap = overlays.vwap.sublist(startIdx, endIdx);
    final visEma6 = overlays.ema6.sublist(startIdx, endIdx);
    final visEma9 = overlays.ema9.sublist(startIdx, endIdx);

    // TrendlineEngine (diagonal S/R) + Horizontal Swing S/R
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
    final horizSr = OptionPremiumChartMath.detectHorizontalSR(visBars);

    final selIdx = (_touchedIdx >= 0 && _touchedIdx < visBars.length)
        ? _touchedIdx
        : (visBars.length - 1);
    final selBar = visBars[selIdx];
    final selVwap = visVwap[selIdx];
    final selEma6 = visEma6[selIdx];
    final selEma9 = visEma9[selIdx];
    final isBullSel = selBar.close >= selBar.open;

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
          // Row 1: Timeframe switcher (1m | 3m | 5m) + Overlay chips + Fit + Expand
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final tf in const [1, 3, 5]) ...[
                  _tfPill(tf),
                  const SizedBox(width: 4),
                ],
                const SizedBox(width: 4),
                _toggleChip('VWAP', _showVwap, const Color(0xFF9333EA),
                    () => setState(() => _showVwap = !_showVwap)),
                const SizedBox(width: 4),
                _toggleChip('6/9E', _showEma, const Color(0xFF0284C7),
                    () => setState(() => _showEma = !_showEma)),
                const SizedBox(width: 4),
                _toggleChip('S/R', _showSr, QuantTheme.positive,
                    () => setState(() => _showSr = !_showSr)),
                const SizedBox(width: 4),
                _toggleChip('SL/TP', _showTradeLines, QuantTheme.negative,
                    () => setState(() => _showTradeLines = !_showTradeLines)),
                if (_rightOffset > 0 || _touchedIdx >= 0) ...[
                  const SizedBox(width: 4),
                  _actionIcon(Icons.center_focus_strong, 'Fit', () {
                    setState(() {
                      _rightOffset = 0;
                      _touchedIdx = -1;
                      _visibleCount = 40;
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
          // Row 2: TradingView-style Per-Candle OHLCV + VWAP / 6E / 9E HUD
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
                          size: 8.8,
                          color: QuantTheme.headerNavy,
                          weight: FontWeight.w800),
                    ),
                    Text(
                      'O ${selBar.open.toStringAsFixed(1)}  H ${selBar.high.toStringAsFixed(1)}  L ${selBar.low.toStringAsFixed(1)}  C ${selBar.close.toStringAsFixed(1)}',
                      style: QuantTheme.mono(
                        size: 8.8,
                        color: isBullSel
                            ? QuantTheme.positive
                            : QuantTheme.negative,
                        weight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'V ${OptionPremiumChartMath.formatCompactVol(selBar.barVolume)} • VWAP ${selVwap.toStringAsFixed(1)}',
                      style: QuantTheme.mono(
                          size: 8.4, color: const Color(0xFF9333EA)),
                    ),
                    Text(
                      '6E ${selEma6.toStringAsFixed(1)}  •  9E ${selEma9.toStringAsFixed(1)}',
                      style: QuantTheme.mono(
                          size: 8.4, color: const Color(0xFF0284C7)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 5),
          // Row 3: Interactive 60fps Canvas (Tap/LongPress Crosshair + Pinch Zoom + Drag Pan)
          LayoutBuilder(
            builder: (ctx, box) {
              final chartW = box.maxWidth;
              final plotW = math.max(80.0, chartW - 50.0);

              void updateCrosshair(double localX) {
                if (visBars.isEmpty) return;
                final frac = (localX / plotW).clamp(0.0, 0.999).toDouble();
                final idx = (frac * visBars.length).floor().clamp(0, visBars.length - 1).toInt();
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
                  _visibleCount = 40;
                }),
                onScaleStart: (details) {
                  _scaleBaseCount = _visibleCount.toDouble();
                  _dragAccumPx = 0.0;
                },
                onScaleUpdate: (details) {
                  if (details.pointerCount >= 2) {
                    final nextCount = (_scaleBaseCount / details.scale)
                        .round()
                        .clamp(12, math.max(12, math.min(120, total)))
                        .toInt();
                    if (nextCount != _visibleCount) {
                      setState(() => _visibleCount = nextCount);
                    }
                  } else if (_touchedIdx >= 0) {
                    // When crosshair is active, single-finger drag scrubs candles smoothly
                    updateCrosshair(details.localFocalPoint.dx);
                  } else {
                    // Single-finger drag pans historical bars left/right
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
                        vwap: visVwap,
                        ema6: visEma6,
                        ema9: visEma9,
                        trendSr: trendSr,
                        horizSr: horizSr,
                        liveLtp: widget.liveLtp > 0 ? widget.liveLtp : visBars.last.close,
                        slLine: _showTradeLines ? widget.slLine : null,
                        tpLine: _showTradeLines ? widget.tpLine : null,
                        footprint: widget.topFootprint,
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
                : 'Tap candle for OHLC crosshair • Pinch to zoom • Drag to pan${widget.isFullscreen ? "" : " • Tap ⤢ for Fullscreen"}',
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

class _FullscreenChartDialog extends StatelessWidget {
  final String symbolTitle;
  final List<SessionOptionBar> bars1m;
  final double liveLtp;
  final double? liveExchangeAtp;
  final double? slLine;
  final double? tpLine;
  final InstitutionalFootprintEvent? topFootprint;

  const _FullscreenChartDialog({
    required this.symbolTitle,
    required this.bars1m,
    required this.liveLtp,
    this.liveExchangeAtp,
    this.slLine,
    this.tpLine,
    this.topFootprint,
  });

  @override
  Widget build(BuildContext context) {
    final screenH = MediaQuery.of(context).size.height;
    return Scaffold(
      backgroundColor: QuantTheme.bgMain,
      appBar: AppBar(
        backgroundColor: QuantTheme.headerNavy,
        foregroundColor: Colors.white,
        title: Text(
          '$symbolTitle • ₹${liveLtp.toStringAsFixed(2)}',
          style: QuantTheme.heading(size: 14, color: Colors.white),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(10),
        child: OptionPremiumChart(
          symbolTitle: symbolTitle,
          bars1m: bars1m,
          liveLtp: liveLtp,
          liveExchangeAtp: liveExchangeAtp,
          slLine: slLine,
          tpLine: tpLine,
          topFootprint: topFootprint,
          chartHeight: math.max(320.0, screenH - 220.0),
          isFullscreen: true,
        ),
      ),
    );
  }
}

class _OptionPremiumChartPainter extends CustomPainter {
  final List<SessionOptionBar> bars;
  final List<double> vwap;
  final List<double> ema6;
  final List<double> ema9;
  final TrendlineAnalysis trendSr;
  final HorizontalSrLevels horizSr;
  final double liveLtp;
  final double? slLine;
  final double? tpLine;
  final InstitutionalFootprintEvent? footprint;
  final bool showVwap;
  final bool showEma;
  final bool showSr;
  final int touchedIdx;

  const _OptionPremiumChartPainter({
    required this.bars,
    required this.vwap,
    required this.ema6,
    required this.ema9,
    required this.trendSr,
    required this.horizSr,
    required this.liveLtp,
    required this.slLine,
    required this.tpLine,
    required this.footprint,
    required this.showVwap,
    required this.showEma,
    required this.showSr,
    required this.touchedIdx,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty) return;

    const double rightAxisW = 50.0;
    const double bottomAxisH = 16.0;
    const double topPad = 8.0;
    final double plotW = math.max(40.0, size.width - rightAxisW);
    final double usableH = math.max(40.0, size.height - bottomAxisH - topPad);
    final double pricePaneH = usableH * 0.78;
    final double volTop = topPad + pricePaneH + 4.0;
    final double volPaneH = math.max(12.0, usableH - pricePaneH - 4.0);

    // 1. Price bounds (include visible bars, VWAP, EMA6/9, and nearby S/R)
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
    final pad = math.max(0.8, (maxP - minP) * 0.10);
    minP = math.max(0.05, minP - pad);
    maxP += pad;
    final spanP = math.max(0.5, maxP - minP);

    double yOf(double price) =>
        topPad + ((maxP - price) / spanP) * pricePaneH;

    final barStep = plotW / bars.length;
    final bodyW = (barStep * 0.64).clamp(2.0, 12.0).toDouble();
    double xOf(int i) => (i + 0.5) * barStep;

    // 2. Subtle TradingView grid + Right Y-Axis price labels
    final gridPaint = Paint()
      ..color = QuantTheme.border.withOpacity(0.55)
      ..strokeWidth = 0.6;
    for (int g = 0; g <= 4; g++) {
      final py = topPad + (pricePaneH * g / 4.0);
      canvas.drawLine(Offset(0, py), Offset(plotW, py), gridPaint);
      final pVal = maxP - (spanP * g / 4.0);
      _drawText(
        canvas,
        pVal.toStringAsFixed(1),
        Offset(plotW + 4, py - 5),
        QuantTheme.textSecondary,
        8.2,
      );
    }
    // Right axis divider & volume separator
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

    // 3. Horizontal Swing S/R lines + Diagonal Pivot Trendlines
    if (showSr) {
      for (final sup in horizSr.supports) {
        if (sup >= minP && sup <= maxP) {
          _drawDashedHLine(
            canvas,
            yOf(sup),
            plotW,
            QuantTheme.positive.withOpacity(0.60),
            dash: 5,
            gap: 4,
            width: 1.0,
          );
          _drawRightTag(canvas, plotW, yOf(sup), 'S ${sup.toStringAsFixed(0)}',
              QuantTheme.positive.withOpacity(0.85));
        }
      }
      for (final res in horizSr.resistances) {
        if (res >= minP && res <= maxP) {
          _drawDashedHLine(
            canvas,
            yOf(res),
            plotW,
            QuantTheme.negative.withOpacity(0.60),
            dash: 5,
            gap: 4,
            width: 1.0,
          );
          _drawRightTag(canvas, plotW, yOf(res), 'R ${res.toStringAsFixed(0)}',
              QuantTheme.negative.withOpacity(0.85));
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
            ..color = QuantTheme.positive.withOpacity(0.80)
            ..strokeWidth = 1.3,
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
            ..color = QuantTheme.negative.withOpacity(0.80)
            ..strokeWidth = 1.3,
        );
      }
    }

    // 4. Institutional Footprint Level & Editable SL / TP Lines
    if (footprint != null &&
        footprint!.priceLevel >= minP &&
        footprint!.priceLevel <= maxP) {
      final isBull = footprint!.type == InstitutionalFootprintType.instLong ||
          footprint!.type == InstitutionalFootprintType.shortCovering;
      final fc = isBull ? const Color(0xFF0D9488) : const Color(0xFFDC2626);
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
      _drawRightTag(canvas, plotW, sy, 'SL ${slLine!.toStringAsFixed(1)}', QuantTheme.negative);
    }
    if (tpLine != null && tpLine! > 0 && tpLine! >= minP && tpLine! <= maxP) {
      final ty = yOf(tpLine!);
      _drawDashedHLine(canvas, ty, plotW, QuantTheme.positive, dash: 6, gap: 3, width: 1.2);
      _drawRightTag(canvas, plotW, ty, 'TP ${tpLine!.toStringAsFixed(1)}', QuantTheme.positive);
    }

    // 5. Volume Histogram + Candlesticks
    final bullPaint = Paint()..color = QuantTheme.positive;
    final bearPaint = Paint()..color = QuantTheme.negative;

    for (int i = 0; i < bars.length; i++) {
      final b = bars[i];
      final cx = xOf(i);
      final isBull = b.close >= b.open;
      final paint = isBull ? bullPaint : bearPaint;

      // Volume bar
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

      // Wick
      canvas.drawLine(
        Offset(cx, yOf(b.high)),
        Offset(cx, yOf(b.low)),
        Paint()
          ..color = isBull ? QuantTheme.positive : QuantTheme.negative
          ..strokeWidth = 1.1,
      );

      // Body
      final topY = yOf(math.max(b.open, b.close));
      final botY = yOf(math.min(b.open, b.close));
      final bh = math.max(1.4, botY - topY);
      canvas.drawRect(
        Rect.fromLTWH(cx - bodyW * 0.5, topY, bodyW, bh),
        paint,
      );
    }

    // 6. Session VWAP + 6 EMA + 9 EMA smooth paths
    if (showVwap) {
      _drawLineSeries(canvas, vwap, xOf, yOf, const Color(0xFF9333EA), 1.7);
    }
    if (showEma) {
      _drawLineSeries(canvas, ema6, xOf, yOf, const Color(0xFF0284C7), 1.35);
      _drawLineSeries(canvas, ema9, xOf, yOf, const Color(0xFFD97706), 1.35);
    }

    // 7. Live LTP horizontal dotted marker + right-axis LTP pill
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
        liveLtp.toStringAsFixed(1),
        QuantTheme.headerNavy,
      );
    }

    // 8. Bottom Time Axis Labels (3 evenly spaced IST timestamps)
    final labelIdxs = <int>{
      0,
      bars.length ~/ 2,
      bars.length - 1,
    }.toList()
      ..sort();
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

    // 9. Interactive Crosshair (Vertical + Horizontal snapped to touched candle close)
    if (touchedIdx >= 0 && touchedIdx < bars.length) {
      final cx = xOf(touchedIdx);
      final cy = yOf(bars[touchedIdx].close);
      final crossPaint = Paint()
        ..color = QuantTheme.headerNavy.withOpacity(0.65)
        ..strokeWidth = 0.9;
      canvas.drawLine(Offset(cx, topPad), Offset(cx, size.height - bottomAxisH), crossPaint);
      canvas.drawLine(Offset(0, cy), Offset(plotW, cy), crossPaint);
      canvas.drawCircle(
        Offset(cx, cy),
        3.2,
        Paint()..color = QuantTheme.headerNavy,
      );
      _drawRightTag(
        canvas,
        plotW,
        cy,
        bars[touchedIdx].close.toStringAsFixed(1),
        const Color(0xFF334155),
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
      Rect.fromLTWH(plotW + 1, y - 7, 48, 14),
      const Radius.circular(3),
    );
    canvas.drawRRect(rect, Paint()..color = bg);
    _drawText(canvas, text, Offset(plotW + 3.5, y - 5), Colors.white, 7.6,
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
