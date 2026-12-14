import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../data/forever_db.dart';
import '../../data/instrument_master_service.dart';
import '../../data/market_data_engine.dart';
import '../../engine/unusual_option_flow_engine.dart';
import '../theme/quant_theme.dart';
import 'quick_trade_popup.dart';

class UnusualFlowTapeSheet {
  UnusualFlowTapeSheet._();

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
      builder: (_) => _UnusualFlowTapeBody(initialIndex: index),
    );
  }

  static void openPrintInQuickTrade(
    BuildContext context, {
    required UnderlyingIndex index,
    required UnusualFlowPrint p,
  }) {
    final isCall = p.optionType.toUpperCase() == 'CE';
    final mde = MarketDataEngine.instance;
    final rows = mde.optionChainRows[index] ?? const [];
    StrikeRowSnapshot? existing;
    for (final r in rows) {
      if (r.strike == p.strike) {
        existing = r;
        break;
      }
    }
    final resolvedExp =
        p.expiry.isNotEmpty ? p.expiry : (mde.selectedExpiry[index] ?? '');
    final lot = existing?.lotSize ??
        InstrumentMasterService.instance.getLotSizeForIndex(index) ??
        75;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final row = existing ??
        StrikeRowSnapshot(
          strike: p.strike,
          offset: 0,
          ceSecurityId: isCall ? p.contractId : '',
          peSecurityId: isCall ? '' : p.contractId,
          ceTradingSymbol: isCall ? '${index.dhanSymbol}${p.strike}CE' : '',
          peTradingSymbol: isCall ? '' : '${index.dhanSymbol}${p.strike}PE',
          lotSize: lot,
          ceLtp: isCall ? p.ltp : 0.0,
          peLtp: isCall ? 0.0 : p.ltp,
          ceOi: 0,
          peOi: 0,
          ceVolume: 0,
          peVolume: 0,
          ceDelta: isCall ? (p.deltaVal != 0 ? p.deltaVal : 0.50) : 0.0,
          peDelta: isCall ? 0.0 : (p.deltaVal != 0 ? p.deltaVal : -0.50),
          ceGamma: 0.0,
          peGamma: 0.0,
          ceTheta: 0.0,
          peTheta: 0.0,
          ceVega: 0.0,
          peVega: 0.0,
          source: 'FLOW_TAPE',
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

  static String formatIstHms(int epochMs) {
    if (epochMs <= 0) return '--:--:--';
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    final hh = ist.hour.toString().padLeft(2, '0');
    final mm = ist.minute.toString().padLeft(2, '0');
    final ss = ist.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }
}

class _UnusualFlowTapeBody extends StatefulWidget {
  final UnderlyingIndex initialIndex;
  const _UnusualFlowTapeBody({required this.initialIndex});

  @override
  State<_UnusualFlowTapeBody> createState() => _UnusualFlowTapeBodyState();
}

class _UnusualFlowTapeBodyState extends State<_UnusualFlowTapeBody> {
  late UnderlyingIndex _index;
  String _filter = 'ALL'; // ALL | BULLISH | BEARISH | SWEEP | NEW_OI | MEGA
  bool _loading = true;
  List<UnusualFlowPrint> _prints = const [];

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final dbRows = await ForeverDatabase.instance.loadUnusualFlowHistory(
      indexName: _index.label,
      biasFilter: (_filter == 'BULLISH' || _filter == 'BEARISH') ? _filter : null,
      sweepsOnly: _filter == 'SWEEP',
      minPremiumInr: _filter == 'MEGA' ? 2500000.0 : 0.0,
      limit: 200,
    );
    var parsed = dbRows.map(UnusualFlowPrint.fromDbRow).toList();
    if (_filter == 'NEW_OI') {
      parsed = parsed
          .where((p) =>
              p.positionIntent == 'NEW_LONG' || p.positionIntent == 'NEW_SHORT')
          .toList();
    }
    if (!mounted) return;
    setState(() {
      _prints = parsed;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.of(context).size.height * 0.88;
    final summary = UnusualOptionFlowEngine.summarizePrints(_prints);

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('India Option Flow Tape (OPRA-Style)',
                            style: QuantTheme.heading(size: 14)),
                        Text(
                          'Live @ASK/@BID • ₹ Premium Burst • Intraday +OI/-OI Confirmation',
                          style: QuantTheme.mono(
                              size: 8.4, color: QuantTheme.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.refresh_rounded, size: 19),
                    onPressed: _load,
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // Bullish vs Bearish Institutional ₹ Flow Meter
              _FlowMeterBar(summary: summary),
              const SizedBox(height: 6),
              // Index switcher
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: UnderlyingIndex.values.map((u) {
                    final sel = u == _index;
                    return Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: ChoiceChip(
                        label: Text(u.dhanSymbol,
                            style: QuantTheme.mono(
                                size: 8.8,
                                color: sel ? Colors.white : QuantTheme.textPrimary,
                                weight: FontWeight.w800)),
                        selected: sel,
                        selectedColor: QuantTheme.headerNavy,
                        onSelected: (_) {
                          setState(() => _index = u);
                          _load();
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 4),
              // Filter chips
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: const [
                    ('ALL', 'All Flow'),
                    ('BULLISH', 'Bullish'),
                    ('BEARISH', 'Bearish'),
                    ('SWEEP', '🔥 Sweeps'),
                    ('NEW_OI', 'New +OI'),
                    ('MEGA', '₹25L+ Mega'),
                  ].map((f) {
                    final sel = _filter == f.$1;
                    return Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: ChoiceChip(
                        label: Text(f.$2,
                            style: QuantTheme.mono(
                                size: 8.5,
                                color: sel ? Colors.white : QuantTheme.textPrimary,
                                weight: FontWeight.w800)),
                        selected: sel,
                        selectedColor: QuantTheme.headerNavy,
                        onSelected: (_) {
                          setState(() => _filter = f.$1);
                          _load();
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                    : _prints.isEmpty
                        ? Center(
                            child: Text(
                              'Watching live Snap-Quote ticks for ₹10L+ unusual bursts & repeat sweeps on ${_index.label}...',
                              textAlign: TextAlign.center,
                              style: QuantTheme.label(size: 10.5),
                            ),
                          )
                        : ListView.separated(
                            itemCount: _prints.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 5),
                            itemBuilder: (_, i) => _FlowPrintRow(
                              index: _index,
                              printItem: _prints[i],
                            ),
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FlowMeterBar extends StatelessWidget {
  final FlowMeterSummary summary;
  const _FlowMeterBar({required this.summary});

  @override
  Widget build(BuildContext context) {
    final bullFrac = (summary.bullSharePct / 100.0).clamp(0.05, 0.95).toDouble();
    final col = summary.biasLabel == 'BULLISH FLOW'
        ? QuantTheme.positive
        : (summary.biasLabel == 'BEARISH FLOW'
            ? QuantTheme.negative
            : QuantTheme.headerNavy);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: QuantTheme.bgMain,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: col.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'BULL ${UnusualOptionFlowEngine.formatInrCompact(summary.bullishPremiumInr)} (${summary.bullSharePct.toStringAsFixed(0)}%)',
                style: QuantTheme.mono(
                    size: 8.6,
                    color: QuantTheme.positive,
                    weight: FontWeight.w800),
              ),
              Text(
                'BEAR ${UnusualOptionFlowEngine.formatInrCompact(summary.bearishPremiumInr)} (${(100 - summary.bullSharePct).toStringAsFixed(0)}%)',
                style: QuantTheme.mono(
                    size: 8.6,
                    color: QuantTheme.negative,
                    weight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              height: 6,
              child: Row(
                children: [
                  Expanded(
                    flex: (bullFrac * 100).round().clamp(5, 95).toInt(),
                    child: Container(color: QuantTheme.positive),
                  ),
                  Expanded(
                    flex: ((1.0 - bullFrac) * 100).round().clamp(5, 95).toInt(),
                    child: Container(color: QuantTheme.negative),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Prints: ${summary.totalPrints} • 🔥 Sweeps: ${summary.sweepCount} • Mega: ${summary.megaWhaleCount} • New +OI: ${summary.newPositionSharePct.toStringAsFixed(0)}%',
            style: QuantTheme.mono(size: 8.0, color: QuantTheme.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _FlowPrintRow extends StatelessWidget {
  final UnderlyingIndex index;
  final UnusualFlowPrint printItem;
  const _FlowPrintRow({required this.index, required this.printItem});

  @override
  Widget build(BuildContext context) {
    final p = printItem;
    final col = p.isBullish
        ? QuantTheme.positive
        : (p.isBearish ? QuantTheme.negative : QuantTheme.headerNavy);
    final aggCol = p.aggressorSide == 'AT_ASK'
        ? QuantTheme.positive
        : (p.aggressorSide == 'AT_BID'
            ? QuantTheme.negative
            : QuantTheme.textSecondary);

    return GestureDetector(
      onTap: () => UnusualFlowTapeSheet.openPrintInQuickTrade(
        context,
        index: index,
        p: p,
      ),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: col.withOpacity(0.06),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: p.isSweepBurst ? col.withOpacity(0.75) : col.withOpacity(0.32),
            width: p.isSweepBurst ? 1.15 : 0.8,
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
                    '${p.isSweepBurst ? "🔥 " : (p.isMegaWhale ? "🐳 " : "• ")}${p.strike} ${p.optionType} @ ₹${p.ltp.toStringAsFixed(1)}  ${p.aggressorBadge}',
                    style: QuantTheme.mono(
                      size: 9.1,
                      color: col,
                      weight: FontWeight.w800,
                    ),
                  ),
                ),
                Text(
                  '${UnusualOptionFlowEngine.formatInrCompact(p.premiumValueInr)} • ${UnusualFlowTapeSheet.formatIstHms(p.timestampMs)}',
                  style: QuantTheme.mono(
                    size: 8.3,
                    color: QuantTheme.headerNavy,
                    weight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2.5),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${p.intentBadge} (${p.oiDelta >= 0 ? "+" : ""}${p.oiDelta} OI) • ${p.lotsTraded.toStringAsFixed(0)}L (${p.volBurstRatio.toStringAsFixed(1)}x)',
                  style: QuantTheme.mono(
                    size: 8.0,
                    color: aggCol,
                    weight: FontWeight.w700,
                  ),
                ),
                Text(
                  p.directionalBias,
                  style: QuantTheme.mono(
                    size: 7.9,
                    color: col,
                    weight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact live OPRA-Style Whale Flow Tape Card for Signals Screen.
class UnusualFlowCard extends StatelessWidget {
  final UnderlyingIndex index;
  const UnusualFlowCard({super.key, required this.index});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: UnusualOptionFlowEngine.instance.versionNotifier,
      builder: (context, _, __) {
        final prints = UnusualOptionFlowEngine.instance
            .printsForIndex(index.label, limit: 3);
        final summary =
            UnusualOptionFlowEngine.instance.summaryForIndex(index.label);
        final badgeCol = summary.biasLabel == 'BULLISH FLOW'
            ? QuantTheme.positive
            : (summary.biasLabel == 'BEARISH FLOW'
                ? QuantTheme.negative
                : QuantTheme.headerNavy);

        return QuantPanel(
          padding: const EdgeInsets.all(11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      '${index.label} Unusual Option Flow Tape',
                      style: QuantTheme.heading(size: 11.3),
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      QuantBadge(text: summary.biasLabel, color: badgeCol),
                      const SizedBox(width: 5),
                      GestureDetector(
                        onTap: () =>
                            UnusualFlowTapeSheet.show(context, index: index),
                        child: Text(
                          'FULL TAPE →',
                          style: QuantTheme.mono(
                            size: 8.4,
                            color: QuantTheme.headerNavy,
                            weight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (prints.isEmpty)
                Text(
                  'Scanning live Angel Snap-Quote ticks for ₹10L+ unusual bursts (@ASK/@BID + Live +OI/-OI confirmation)...',
                  style: QuantTheme.label(size: 9.8),
                )
              else ...[
                _FlowMeterBar(summary: summary),
                const SizedBox(height: 6),
                ...prints.map((p) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _FlowPrintRow(index: index, printItem: p),
                    )),
              ],
            ],
          ),
        );
      },
    );
  }
}
