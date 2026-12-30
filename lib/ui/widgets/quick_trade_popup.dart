import '../../engine/manual_live_execution_guard.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../data/forever_db.dart';
import '../../data/market_data_engine.dart';
import '../../engine/kronos_mini_engine.dart';
import '../../engine/pre_spike_institutional_engine.dart';
import '../../engine/live_trade_bracket_manager.dart';
import '../../engine/microstructure_vol_engine.dart';
import '../../engine/option_candle_geometry_engine.dart';
import '../../engine/sadhu_ml_engine.dart';
import '../../engine/mtf_sr_zones_engine.dart';
import '../../engine/option_vwap_ema_engine.dart';
import '../../engine/risk_engine.dart';
import '../theme/quant_theme.dart';
import 'option_premium_chart.dart';
import 'trail_lock_dialog.dart';

class QuickTradePopup {
  QuickTradePopup._();

  static Future<void> show({
    required BuildContext context,
    required UnderlyingIndex index,
    required String expiryIso,
    required StrikeRowSnapshot row,
    required bool isCall,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _QuickTradeSheet(
        index: index,
        expiryIso: expiryIso,
        initialRow: row,
        isCall: isCall,
      ),
    );
  }
}

class _QuickTradeSheet extends StatefulWidget {
  final UnderlyingIndex index;
  final String expiryIso;
  final StrikeRowSnapshot initialRow;
  final bool isCall;

  const _QuickTradeSheet({
    required this.index,
    required this.expiryIso,
    required this.initialRow,
    required this.isCall,
  });

  @override
  State<_QuickTradeSheet> createState() => _QuickTradeSheetState();
}

class _QuickTradeSheetState extends State<_QuickTradeSheet> {
  Timer? _refreshTimer;
  List<OneMinEnrichedBar> _spotBars = const [];
  List<SessionOptionBar> _dbFallbackOptBars = const [];

  String _mode = 'PAPER'; // 'PAPER' | 'LIVE'
  String _side = 'BUY'; // 'BUY' | 'SELL'
  String _orderType = 'MARKET'; // 'MARKET' | 'LIMIT'
  int _lots = 1;
  bool _enableSl = true;
  bool _enableTp = true;
  bool _enableTrail = true;
  bool _breakEvenLock = true;
  bool _submitting = false;
  String _statusMsg = '';
  bool _statusIsError = false;

  late final TextEditingController _limitCtrl;
  late final TextEditingController _slCtrl;
  late final TextEditingController _tpCtrl;
  late final TextEditingController _trailPtsCtrl;

  String get _token => widget.isCall
      ? widget.initialRow.ceSecurityId
      : widget.initialRow.peSecurityId;

  String get _symbol {
    final raw = widget.isCall
        ? widget.initialRow.ceTradingSymbol
        : widget.initialRow.peTradingSymbol;
    if (raw.isNotEmpty) return raw;
    return '${widget.index.dhanSymbol} ${widget.initialRow.strike} ${widget.isCall ? "CE" : "PE"}';
  }

  StrikeRowSnapshot get _liveRow {
    final rows =
        MarketDataEngine.instance.optionChainRows[widget.index] ?? const [];
    for (final r in rows) {
      if (r.strike == widget.initialRow.strike) return r;
    }
    return widget.initialRow;
  }

  double get _liveLtp => widget.isCall ? _liveRow.ceLtp : _liveRow.peLtp;

  @override
  void initState() {
    super.initState();
    final ltp = _liveLtp > 0 ? _liveLtp : 10.0;
    _limitCtrl = TextEditingController(
        text: LiveTradeBracketManager.snapToTick(ltp).toStringAsFixed(2));
    _slCtrl = TextEditingController(
        text: LiveTradeBracketManager.snapToTick(ltp * 0.85).toStringAsFixed(2));
    _tpCtrl = TextEditingController(
        text: LiveTradeBracketManager.snapToTick(ltp * 1.25).toStringAsFixed(2));
    final defaultTrailAdd = ltp < 30.0 ? (ltp * 0.40).clamp(4.0, 15.0).toDouble() : 15.0;
    _trailPtsCtrl = TextEditingController(
        text: LiveTradeBracketManager.snapToTick(ltp + defaultTrailAdd)
            .toStringAsFixed(2));

    final exch = widget.index == UnderlyingIndex.sensex ? 'BFO' : 'NFO';
    unawaited(OptionVwapEmaEngine.instance.hydrateSessionCandles(
      exchange: exch,
      symbolToken: _token,
    ));
    unawaited(KronosMiniEngine.instance.probeNativeBundle());
    unawaited(_loadSpotBarsForKronos());
    unawaited(_loadDbFallbackOptionBars());

    _refreshTimer = Timer.periodic(const Duration(milliseconds: 450), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Future<void> _loadSpotBarsForKronos() async {
    final bars = await ForeverDatabase.instance
        .getRecentBars(indexName: widget.index.label, limit: 128);
    if (mounted) setState(() => _spotBars = bars);
  }

  Future<void> _loadDbFallbackOptionBars() async {
    if (_token.isEmpty) return;
    final bars = await ForeverDatabase.instance.getRecentBars(
      indexName: widget.index.label,
      contractId: _token,
      limit: 600,
    );
    if (!mounted || bars.isEmpty) return;
    bars.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    final conv = bars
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
    if (mounted) setState(() => _dbFallbackOptBars = conv);
  }

  void dispose() {
    _refreshTimer?.cancel();
    _limitCtrl.dispose();
    _slCtrl.dispose();
    _tpCtrl.dispose();
    _trailPtsCtrl.dispose();
    super.dispose();
  }

  void _syncDefaultsForSide(String nextSide) {
    final ltp = _liveLtp > 0 ? _liveLtp : 10.0;
    setState(() {
      _side = nextSide;
      if (nextSide == 'BUY') {
        _slCtrl.text =
            LiveTradeBracketManager.snapToTick(ltp * 0.85).toStringAsFixed(2);
        _tpCtrl.text =
            LiveTradeBracketManager.snapToTick(ltp * 1.25).toStringAsFixed(2);
      } else {
        _slCtrl.text =
            LiveTradeBracketManager.snapToTick(ltp * 1.15).toStringAsFixed(2);
        _tpCtrl.text =
            LiveTradeBracketManager.snapToTick(ltp * 0.75).toStringAsFixed(2);
      }
    });
  }

  Future<void> _punchOrder() async {
    if (_submitting) return;
    final ltp = _liveLtp;
    final qty = _lots * _liveRow.lotSize;
    final slVal =
        _enableSl ? (double.tryParse(_slCtrl.text.trim()) ?? 0.0) : 0.0;
    final tpVal =
        _enableTp ? (double.tryParse(_tpCtrl.text.trim()) ?? 0.0) : 0.0;
    final trailVal =
        _enableTrail ? (double.tryParse(_trailPtsCtrl.text.trim()) ?? 0.0) : 0.0;
    final limVal = double.tryParse(_limitCtrl.text.trim()) ?? ltp;
    final deltaVal = widget.isCall ? _liveRow.ceDelta : _liveRow.peDelta;

    if (_mode == 'LIVE') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: QuantTheme.bgPanel,
          title: Text('Confirm LIVE Angel One Order',
              style: QuantTheme.heading(size: 14, color: QuantTheme.negative)),
          content: Text(
            '$_side $_lots lot(s) ($qty qty) of $_symbol @ ${_orderType == "LIMIT" ? "₹${limVal.toStringAsFixed(2)}" : "MARKET (~₹${ltp.toStringAsFixed(2)})"}.\n'
            'Physical Server SL: ${slVal > 0 ? "₹${slVal.toStringAsFixed(2)}" : "OFF"}\n'
            'Target Profit: ${tpVal > 0 ? "₹${tpVal.toStringAsFixed(2)}" : "OFF"}\n'
            'Trailing SL Step: ${trailVal > 0 ? "₹${trailVal.toStringAsFixed(1)}" : "OFF"}\n\n'
            'This will execute on your logged-in Angel One account.',
            style: QuantTheme.label(size: 11.5, color: QuantTheme.textPrimary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: QuantTheme.negative,
                foregroundColor: Colors.white,
              ),
              child: const Text('CONFIRM LIVE ORDER'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() {
      _submitting = true;
      _statusMsg = _mode == 'LIVE'
          ? 'Sending order to Angel One SmartAPI...'
          : 'Executing paper bracket order...';
      _statusIsError = false;
    });

    String? _manualConfToken;
    if ((_mode) == 'LIVE') {
      if (!ManualLiveExecutionGuard.instance.isLiveExecutionEnabled) {
        return;
      }
      final _auth = ManualLiveExecutionGuard.instance.issueUserConfirmationToken(
        contractId: _token,
        tradingSymbol: _symbol,
        side: _side,
        quantity: ((_lots) * (_liveRow.lotSize)),
        price: ltp,
      );
      _manualConfToken = _auth.tokenId;
    }
    final res = await LiveTradeBracketManager.instance.punchTrade(
      index: widget.index,
      expiry: widget.expiryIso,
      strike: _liveRow.strike,
      isCall: widget.isCall,
      side: _side,
      mode: _mode,
      symbolToken: _token,
      tradingSymbol: _symbol,
      lots: _lots,
      lotSize: _liveRow.lotSize,
      orderType: _orderType,
      ltp: ltp,
      limitPrice: limVal,
      stopLossPrice: slVal,
      targetPrice: tpVal,
      trailingStepPts: 0.0,
      breakEvenEnabled: _breakEvenLock,
      beTriggerPts: ltp < 30.0 ? (ltp * 0.25).clamp(3.0, 10.0).toDouble() : 10.0,
      trailActivationPrice: _enableTrail && trailVal > 0 ? trailVal : null,
      profitLockPct: 90.0,
      trailingLockArmed: _enableTrail,
      tp1Price: _lots >= 2 && tpVal > 0
          ? LiveTradeBracketManager.snapToTick(ltp + ((tpVal - ltp) * 0.55))
          : 0.0,
      tp1ExitPct: 50.0,
      deltaAtEntry: deltaVal,
      liveSpreadPts: (((widget.isCall ? _liveRow.ceAsk : _liveRow.peAsk) ?? 0.0) -
              ((widget.isCall ? _liveRow.ceBid : _liveRow.peBid) ?? 0.0))
          .clamp(0.0, 50.0)
          .toDouble(),
    
      manualConfirmationToken: _manualConfToken,
    );

    if (!mounted) return;
    setState(() {
      _submitting = false;
      _statusMsg = res.message;
      _statusIsError = !res.success;
    });
  }

  @override
  Widget build(BuildContext context) {
    final mde = MarketDataEngine.instance;
    final r = _liveRow;
    final ltp = _liveLtp;
    final delta = widget.isCall ? r.ceDelta : r.peDelta;
    final iv = widget.isCall ? r.ceIv : r.peIv;
    final theta = widget.isCall ? r.ceTheta : r.peTheta;
    final bid = widget.isCall ? r.ceBid : r.peBid;
    final ask = widget.isCall ? r.ceAsk : r.peAsk;

    double spreadPct = 0.0;
    if (bid != null && ask != null && bid > 0 && ask >= bid) {
      final mid = 0.5 * (bid + ask);
      if (mid > 0) spreadPct = ((ask - bid) / mid) * 100.0;
    }

    final vwap = OptionVwapEmaEngine.instance.evaluate(_token, ltp: ltp);
    final kronos = KronosMiniEngine.instance.evaluate(
      index: widget.index,
      spot: mde.spotPrices[widget.index] ?? 0.0,
      recentSpotBars: _spotBars,
      chainRows: mde.optionChainRows[widget.index] ?? const [],
      optionVwapEma: vwap,
      evaluatingCall: widget.isCall,
    );

    // Compute T12 cost-adjusted breakeven & suggested Entry / SL / TP zones for this selected premium
    final exchSeg = widget.index == UnderlyingIndex.sensex ? 'BFO' : 'NFO';
    double breakeven = ltp;
    if (ltp > 0 && r.lotSize > 0) {
      final costs = RiskEngine.computeRoundTripCostsAndSlippage(
        entryPremium: ltp,
        exitPremium: ltp,
        quantity: r.lotSize,
        spreadPct: spreadPct > 0 ? spreadPct : 0.25,
        exchangeSegment: exchSeg,
      );
      breakeven = ltp + (costs.totalStatutoryChargesInr / r.lotSize);
    }

    final anchorVwap =
        vwap.hasData && vwap.sessionVwap > 0 ? vwap.sessionVwap : ltp;
    final sugEntryLow = LiveTradeBracketManager.snapToTick(
        math.min(ltp, math.max(ltp * 0.97, anchorVwap)));
    final sugEntryHigh = LiveTradeBracketManager.snapToTick(ltp * 1.01);
    final sugSl = LiveTradeBracketManager.snapToTick(
        math.max(0.50, math.min(ltp * 0.85, anchorVwap * 0.94)));
    final sugTp = LiveTradeBracketManager.snapToTick(ltp * 1.25);

    final qty = _lots * r.lotSize;
    final estCost = ltp * qty;
    final activeForToken = LiveTradeBracketManager.instance.activeBrackets
        .where((b) => b.symbolToken == _token)
        .toList();

    final vwapColor = vwap.hasData
        ? (vwap.isValidEntry ? QuantTheme.positive : QuantTheme.negative)
        : QuantTheme.warning;
    final kronosColor = kronos.bias == KronosMiniBias.bullish
        ? QuantTheme.positive
        : (kronos.bias == KronosMiniBias.bearish
            ? QuantTheme.negative
            : QuantTheme.accent);

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 14,
          bottom: MediaQuery.of(context).viewInsets.bottom + 14,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top header: Contract + Live LTP + Last 1m Close Delta
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${widget.index.label} ${r.strike} ${widget.isCall ? "CE" : "PE"}',
                          style: QuantTheme.heading(size: 15),
                        ),
                        Text(
                          '$_symbol • Exp ${widget.expiryIso} • Lot ${r.lotSize}',
                          style: QuantTheme.mono(
                              size: 9.5, color: QuantTheme.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '₹${ltp.toStringAsFixed(2)}',
                        style: QuantTheme.mono(
                          size: 16,
                          color: QuantTheme.textPrimary,
                          weight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        '1m Δ ${delta >= 0 ? "+" : ""}${delta.toStringAsFixed(2)}${iv != null ? " • IV ${iv.toStringAsFixed(1)}%" : ""}',
                        style: QuantTheme.mono(
                          size: 9.5,
                          color: QuantTheme.accent,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // SELECTED PREMIUM ANALYSIS CARD (FP64 VWAP/EMA + Bundled Kronos-Mini + Zones)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: QuantTheme.bgMain,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: vwapColor.withOpacity(0.50)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'SELECTED PREMIUM ANALYSIS (FP64)',
                          style: QuantTheme.mono(
                            size: 9.5,
                            color: QuantTheme.textSecondary,
                            weight: FontWeight.w800,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: vwapColor.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            vwap.crossoverLabel,
                            style: QuantTheme.mono(
                              size: 8.5,
                              color: vwapColor,
                              weight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        _statPill(
                          'SESSION VWAP',
                          vwap.hasData
                              ? '₹${vwap.sessionVwap.toStringAsFixed(2)}'
                              : 'Syncing...',
                          vwap.isAboveVwap
                              ? QuantTheme.positive
                              : QuantTheme.negative,
                        ),
                        const SizedBox(width: 6),
                        _statPill(
                          '6 EMA',
                          vwap.hasData
                              ? '₹${vwap.ema6.toStringAsFixed(2)}'
                              : '--',
                          vwap.isEma6AboveVwap
                              ? QuantTheme.positive
                              : QuantTheme.textSecondary,
                        ),
                        const SizedBox(width: 6),
                        _statPill(
                          '9 EMA',
                          vwap.hasData
                              ? '₹${vwap.ema9.toStringAsFixed(2)}'
                              : '--',
                          vwap.isEma9AboveVwap
                              ? QuantTheme.positive
                              : QuantTheme.textSecondary,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        _statPill(
                          'ENTRY ZONE',
                          '₹${sugEntryLow.toStringAsFixed(1)}-${sugEntryHigh.toStringAsFixed(1)}',
                          QuantTheme.textPrimary,
                        ),
                        const SizedBox(width: 6),
                        _statPill(
                          'SL / TP ZONE',
                          '₹${sugSl.toStringAsFixed(1)} / ₹${sugTp.toStringAsFixed(1)}',
                          QuantTheme.positive,
                        ),
                        const SizedBox(width: 6),
                        _statPill(
                          'BREAKEVEN',
                          '₹${breakeven.toStringAsFixed(2)}',
                          QuantTheme.accent,
                        ),
                      ],
                    ),
                    const SizedBox(height: 7),
                    // Bundled Kronos-Mini 4.1M FP32 ONNX Confluence Strip
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        color: kronosColor.withOpacity(0.10),
                        borderRadius: BorderRadius.circular(6),
                        border:
                            Border.all(color: kronosColor.withOpacity(0.35)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Builder(builder: (_) {
                            final fp = PreSpikeInstitutionalEngine.instance
                                .footprintsForContract(_token);
                            if (fp.isEmpty) return const SizedBox.shrink();
                            final top = fp.first;
                            final isBull = top.type == InstitutionalFootprintType.instLong ||
                                top.type == InstitutionalFootprintType.shortCovering;
                            final c = isBull ? QuantTheme.positive : QuantTheme.negative;
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 3),
                              child: Text(
                                '${top.priceTag} (${top.oiDelta >= 0 ? "+" : ""}${top.oiDelta} OI • Vol ${top.volRatio.toStringAsFixed(1)}x)',
                                style: QuantTheme.mono(
                                  size: 9,
                                  color: c,
                                  weight: FontWeight.w800,
                                ),
                              ),
                            );
                          }),
                          Text(
                            '${kronos.modelBadge}: ${kronos.bias.shortLabel} (${kronos.confidencePct.toStringAsFixed(0)}%) • ${kronos.regimeTag}',
                            style: QuantTheme.mono(
                              size: 9,
                              color: kronosColor,
                              weight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Spread ${spreadPct.toStringAsFixed(2)}% • Θ ₹${theta.toStringAsFixed(1)}/d • ${bid != null && ask != null ? "Bid ${bid.toStringAsFixed(1)} | Ask ${ask.toStringAsFixed(1)}" : "Session 09:15 IST"}',
                            style: QuantTheme.mono(
                              size: 8.5,
                              color: QuantTheme.textSecondary,
                            ),
                          ),
                          Builder(builder: (_) {
                            final volDay = widget.isCall ? r.ceVolume : r.peVolume;
                            final optIv = widget.isCall ? r.ceIv : r.peIv;
                            final ms = MicrostructureVolEngine.instance
                                .evaluateContractMicrostructure(
                              token: _token,
                              ltp: ltp,
                              currentSpreadPct: spreadPct,
                              orderQty: r.lotSize,
                              lotSize: r.lotSize,
                              dailyVolume: volDay,
                              annualizedIvPct: optIv,
                            );
                            if (ms.maxSafeLots <= 0) return const SizedBox.shrink();
                            final mCol = ms.isWideSpreadAlert
                                ? QuantTheme.negative
                                : (ms.statusLabel == 'THIN IMPACT'
                                    ? QuantTheme.warning
                                    : QuantTheme.positive);
                            return Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                '${ms.statusLabel} • Sqrt Impact ₹${ms.impactPtsPerLot.toStringAsFixed(2)} (${ms.impactPctPerLot.toStringAsFixed(2)}%) • Safe ≤${ms.maxSafeLots}L',
                                style: QuantTheme.mono(
                                  size: 8.3,
                                  color: mCol,
                                  weight: FontWeight.w800,
                                ),
                              ),
                            );
                          }),
                          Builder(builder: (_) {
                            final optBars = OptionVwapEmaEngine.instance
                                .getSessionBars(_token, liveLtp: ltp);
                            final geom = OptionCandleGeometryEngine.analyzeSessionBars(optBars);
                            if (geom.signalLabel == 'WARMING GEOM') {
                              return const SizedBox.shrink();
                            }
                            String mlTxt = '';
                            if (SadhuMlEngine.instance.isTrained && optBars.length >= 4) {
                              final p3 = optBars[optBars.length - 4].close;
                              final oRet = p3 > 0 ? (ltp - p3) / p3 : 0.0;
                              final optIv = (widget.isCall ? r.ceIv : r.peIv) ?? 15.0;
                              final dAbs = (widget.isCall ? r.ceDelta : r.peDelta).abs();
                              final pred = SadhuMlEngine.instance.predict([
                                oRet,
                                0.0,
                                (widget.isCall ? r.ceImbalance : r.peImbalance) ?? 0.0,
                                0.0,
                                optIv / 100.0,
                                dAbs,
                                spreadPct / 100.0,
                                geom.bodyShare,
                                geom.upperWickShare,
                                geom.lowerWickShare,
                                geom.seq3BuyerScore,
                              ]);
                              mlTxt = ' • ML +6% Prob ${(pred.calibratedProb * 100).toStringAsFixed(0)}%';
                            }
                            final gCol = geom.seq3BuyerScore >= 0.15
                                ? QuantTheme.positive
                                : (geom.seq3BuyerScore <= -0.15
                                    ? QuantTheme.negative
                                    : QuantTheme.headerNavy);
                            return Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                'OPT GEOM: ${geom.signalLabel} (${geom.compactTag}) • 5m Bias ${geom.expected5mBiasPct >= 0 ? "+" : ""}${geom.expected5mBiasPct.toStringAsFixed(1)}%$mlTxt',
                                style: QuantTheme.mono(
                                  size: 8.2,
                                  color: gCol,
                                  weight: FontWeight.w800,
                                ),
                              ),
                            );
                          }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Builder(builder: (_) {
                final liveSessBars = OptionVwapEmaEngine.instance.getSessionBars(
                  _token,
                  liveLtp: ltp,
                );
                final chartBars = MtfSrZonesEngine.mergeHistoryAndLiveBars(
                  _dbFallbackOptBars,
                  liveSessBars,
                );
                final fpList = PreSpikeInstitutionalEngine.instance
                    .footprintsForContract(_token);
                final slLineVal = _enableSl
                    ? double.tryParse(_slCtrl.text.trim())
                    : null;
                final tpLineVal = _enableTp
                    ? double.tryParse(_tpCtrl.text.trim())
                    : null;
                LiveChartFeedSnapshot buildLiveOptFeed() {
                  final liveRows =
                      MarketDataEngine.instance.optionChainRows[widget.index] ?? const [];
                  double freshLtp = ltp;
                  for (final lr in liveRows) {
                    if (_token.isNotEmpty && (widget.isCall ? lr.ceSecurityId : lr.peSecurityId) == _token) {
                      final p = widget.isCall ? lr.ceLtp : lr.peLtp;
                      if (p > 0) freshLtp = p;
                      break;
                    }
                  }
                  final freshSess = OptionVwapEmaEngine.instance.getSessionBars(
                    _token,
                    liveLtp: freshLtp,
                  );
                  final freshMerged = MtfSrZonesEngine.mergeHistoryAndLiveBars(
                    _dbFallbackOptBars,
                    freshSess,
                  );
                  return (
                    bars1m: freshMerged,
                    liveLtp: freshLtp,
                    liveExchangeAtp: null,
                    kronosTargetLine: null,
                  );
                }
                return OptionPremiumChart(
                  liveFeedBuilder: buildLiveOptFeed,
                  symbolTitle: '${widget.index.dhanSymbol} ${r.strike} ${widget.isCall ? "CE" : "PE"}',
                  bars1m: chartBars,
                  liveLtp: ltp,
                  liveExchangeAtp: OptionVwapEmaEngine.instance
                      .getLiveExchangeAtp(_token),
                  slLine: slLineVal,
                  tpLine: tpLineVal,
                  topFootprint: fpList.isNotEmpty ? fpList.first : null,
                  chartHeight: 215,
                );
              }),
              const SizedBox(height: 10),
              // Mode (PAPER / LIVE ANGEL) & Side (BUY / SELL)
              Row(
                children: [
                  Expanded(
                    child: _segPair(
                      leftLabel: 'PAPER',
                      rightLabel: 'LIVE ANGEL',
                      value: _mode,
                      leftVal: 'PAPER',
                      rightVal: 'LIVE',
                      rightActiveColor: QuantTheme.negative,
                      onChanged: (v) => setState(() => _mode = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _segPair(
                      leftLabel: 'BUY',
                      rightLabel: 'SELL',
                      value: _side,
                      leftVal: 'BUY',
                      rightVal: 'SELL',
                      leftActiveColor: QuantTheme.positive,
                      rightActiveColor: QuantTheme.negative,
                      onChanged: _syncDefaultsForSide,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // Lots & Order Type
              Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 6),
                      decoration: BoxDecoration(
                        color: QuantTheme.bgMain,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: QuantTheme.border),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            onPressed: _lots > 1
                                ? () => setState(() => _lots--)
                                : null,
                            icon: const Icon(Icons.remove_circle_outline,
                                size: 20),
                          ),
                          Column(
                            children: [
                              Text('$_lots Lot ($qty qty)',
                                  style: QuantTheme.mono(
                                      size: 11, weight: FontWeight.w800)),
                              Text('~₹${estCost.toStringAsFixed(0)}',
                                  style: QuantTheme.mono(
                                      size: 9,
                                      color: QuantTheme.textSecondary)),
                            ],
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            onPressed: () => setState(() => _lots++),
                            icon: const Icon(Icons.add_circle_outline, size: 20),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _segPair(
                      leftLabel: 'MARKET',
                      rightLabel: 'LIMIT',
                      value: _orderType,
                      leftVal: 'MARKET',
                      rightVal: 'LIMIT',
                      onChanged: (v) => setState(() => _orderType = v),
                    ),
                  ),
                ],
              ),
              if (_orderType == 'LIMIT') ...[
                const SizedBox(height: 8),
                _numField('Limit Price (₹)', _limitCtrl),
              ],
              const SizedBox(height: 10),
              // SL + TP + Trailing SL controls
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Checkbox(
                              visualDensity: VisualDensity.compact,
                              value: _enableSl,
                              onChanged: (v) =>
                                  setState(() => _enableSl = v ?? false),
                            ),
                            Text('Server SL (₹)',
                                style: QuantTheme.label(
                                    size: 10.5, weight: FontWeight.w700)),
                          ],
                        ),
                        if (_enableSl) _numField('SL Trigger', _slCtrl),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Checkbox(
                              visualDensity: VisualDensity.compact,
                              value: _enableTp,
                              onChanged: (v) =>
                                  setState(() => _enableTp = v ?? false),
                            ),
                            Text('Target TP (₹)',
                                style: QuantTheme.label(
                                    size: 10.5, weight: FontWeight.w700)),
                          ],
                        ),
                        if (_enableTp) _numField('TP Price', _tpCtrl),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Checkbox(
                    visualDensity: VisualDensity.compact,
                    value: _enableTrail,
                    onChanged: (v) =>
                        setState(() => _enableTrail = v ?? false),
                  ),
                  Text('90% Trail',
                      style: QuantTheme.label(
                          size: 10.5, weight: FontWeight.w700)),
                  const SizedBox(width: 8),
                  if (_enableTrail)
                    Expanded(
                      child: _numField('Trail Activate @ ₹', _trailPtsCtrl),
                    ),
                  if (_enableTrail) ...[
                    const SizedBox(width: 6),
                    FilterChip(
                      label:
                          Text('BE +₹2+Chg', style: QuantTheme.mono(size: 9.5)),
                      selected: _breakEvenLock,
                      onSelected: (v) => setState(() => _breakEvenLock = v),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton.icon(
                  onPressed: _submitting ? null : _punchOrder,
                  icon: Icon(
                    _mode == 'LIVE'
                        ? Icons.bolt_rounded
                        : Icons.science_outlined,
                    size: 18,
                  ),
                  label: Text(
                    _submitting
                        ? 'Executing...'
                        : 'PUNCH $_mode $_side ($qty qty)',
                    style: QuantTheme.heading(size: 12.5, color: Colors.white),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _mode == 'LIVE'
                        ? (_side == 'BUY'
                            ? QuantTheme.positive
                            : QuantTheme.negative)
                        : QuantTheme.headerNavy,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              if (_statusMsg.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  _statusMsg,
                  style: QuantTheme.mono(
                    size: 10.5,
                    color: _statusIsError
                        ? QuantTheme.negative
                        : QuantTheme.positive,
                  ),
                ),
              ],
              if (activeForToken.isNotEmpty) ...[
                const Divider(color: QuantTheme.border, height: 18),
                Text('ACTIVE BRACKETS ON THIS STRIKE',
                    style: QuantTheme.mono(
                        size: 9.5,
                        color: QuantTheme.textSecondary,
                        weight: FontWeight.w800)),
                const SizedBox(height: 6),
                ...activeForToken.map((b) => Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: QuantTheme.bgMain,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: QuantTheme.border),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${b.mode} ${b.side} ${b.quantity} @ ₹${b.entryPrice.toStringAsFixed(2)} | P&L ${b.unrealizedPnlInr >= 0 ? "+" : ""}₹${b.unrealizedPnlInr.toStringAsFixed(0)}',
                                  style: QuantTheme.mono(
                                    size: 10,
                                    color: b.unrealizedPnlInr >= 0
                                        ? QuantTheme.positive
                                        : QuantTheme.negative,
                                    weight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  'SL ₹${b.currentSl.toStringAsFixed(2)} • TP ₹${b.targetPrice.toStringAsFixed(2)} • ${b.statusNote}',
                                  style: QuantTheme.mono(
                                      size: 9,
                                      color: QuantTheme.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: () async {
                              final msg = await TrailLockConfigSheet.show(
                                context,
                                bracket: b,
                              );
                              if (msg != null && mounted) {
                                setState(() {
                                  _statusMsg = msg;
                                  _statusIsError = false;
                                });
                              }
                            },
                            child: Text('TRAIL',
                                style: QuantTheme.mono(
                                    size: 9.5,
                                    color: QuantTheme.headerNavy,
                                    weight: FontWeight.w800)),
                          ),
                          TextButton(
                            onPressed: () async {
                              await LiveTradeBracketManager.instance
                                  .closeBracketManually(b.id);
                              if (mounted) setState(() {});
                            },
                            child: Text('EXIT',
                                style: QuantTheme.mono(
                                    size: 10,
                                    color: QuantTheme.negative,
                                    weight: FontWeight.w800)),
                          ),
                        ],
                      ),
                    )),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _statPill(String k, String v, Color col) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        decoration: BoxDecoration(
          color: QuantTheme.bgPanel,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: QuantTheme.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(k,
                style: QuantTheme.mono(
                    size: 8.5, color: QuantTheme.textSecondary)),
            Text(v,
                style: QuantTheme.mono(
                    size: 10, color: col, weight: FontWeight.w800)),
          ],
        ),
      ),
    );
  }

  Widget _numField(String label, TextEditingController ctrl) {
    return TextField(
      controller: ctrl,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      style: QuantTheme.mono(size: 11.5),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: QuantTheme.label(size: 10),
        isDense: true,
        filled: true,
        fillColor: QuantTheme.bgMain,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: QuantTheme.border),
        ),
      ),
    );
  }

  Widget _segPair({
    required String leftLabel,
    required String rightLabel,
    required String value,
    required String leftVal,
    required String rightVal,
    Color leftActiveColor = QuantTheme.headerNavy,
    Color rightActiveColor = QuantTheme.headerNavy,
    required ValueChanged<String> onChanged,
  }) {
    final leftOn = value == leftVal;
    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: () => onChanged(leftVal),
            child: Container(
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: leftOn ? leftActiveColor : QuantTheme.bgMain,
                borderRadius:
                    const BorderRadius.horizontal(left: Radius.circular(8)),
                border: Border.all(color: QuantTheme.border),
              ),
              child: Text(
                leftLabel,
                style: QuantTheme.mono(
                  size: 10,
                  color: leftOn ? Colors.white : QuantTheme.textPrimary,
                  weight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: InkWell(
            onTap: () => onChanged(rightVal),
            child: Container(
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: !leftOn ? rightActiveColor : QuantTheme.bgMain,
                borderRadius:
                    const BorderRadius.horizontal(right: Radius.circular(8)),
                border: Border.all(color: QuantTheme.border),
              ),
              child: Text(
                rightLabel,
                style: QuantTheme.mono(
                  size: 10,
                  color: !leftOn ? Colors.white : QuantTheme.textPrimary,
                  weight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
