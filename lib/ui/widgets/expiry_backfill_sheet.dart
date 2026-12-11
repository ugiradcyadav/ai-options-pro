import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../data/expiry_historical_backfill_engine.dart';
import '../../data/instrument_master_service.dart';
import '../../data/market_data_engine.dart';
import '../../data/strike_selector.dart';
import '../theme/quant_theme.dart';

class ExpiryBackfillSheet {
  ExpiryBackfillSheet._();

  static Future<void> show(
    BuildContext context, {
    UnderlyingIndex? initialIndex,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _ExpiryBackfillSheetBody(
        initialIndex: initialIndex ?? UnderlyingIndex.nifty50,
      ),
    );
  }
}

class _ExpiryBackfillSheetBody extends StatefulWidget {
  final UnderlyingIndex initialIndex;
  const _ExpiryBackfillSheetBody({required this.initialIndex});

  @override
  State<_ExpiryBackfillSheetBody> createState() => _ExpiryBackfillSheetBodyState();
}

class _ExpiryBackfillSheetBodyState extends State<_ExpiryBackfillSheetBody> {
  late UnderlyingIndex _index;
  String _selectedExpiry = '';
  int _halfWindow = 5; // ATM ± 5 = 11 strikes (22 CE+PE)
  int _daysBack = 5;
  bool _useCustomStrikes = false;
  final Set<int> _chosenStrikes = {};

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _syncExpiryAndDefaultStrikes();
  }

  void _syncExpiryAndDefaultStrikes() {
    final mde = MarketDataEngine.instance;
    final master = InstrumentMasterService.instance;
    final expiries = master.getExpiriesForIndex(_index);
    final active = mde.selectedExpiry[_index] ?? '';
    if (active.isNotEmpty && expiries.contains(active)) {
      _selectedExpiry = active;
    } else if (expiries.isNotEmpty) {
      _selectedExpiry = expiries.first;
    } else {
      _selectedExpiry = active;
    }
    final spot = mde.spotPrices[_index] ?? 0.0;
    _chosenStrikes.clear();
    if (spot > 0) {
      _chosenStrikes.addAll(
        StrikeSelectionEngine.getMonitoringStrikeBand(_index, spot, radius: 3),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final mde = MarketDataEngine.instance;
    final master = InstrumentMasterService.instance;
    final spot = mde.spotPrices[_index] ?? 0.0;
    final expiries = master.getExpiriesForIndex(_index);
    final availableStrikes = (_selectedExpiry.isNotEmpty)
        ? master.getAvailableStrikesForExpiry(_index, _selectedExpiry)
        : const <int>[];
    final nearStrikes = spot > 0
        ? availableStrikes
            .where((s) => (s - spot).abs() <= (_index.strikeStep * 12))
            .toList()
        : availableStrikes.take(25).toList();

    return ValueListenableBuilder<BackfillProgressSnapshot>(
      valueListenable: ExpiryHistoricalBackfillEngine.instance.progressNotifier,
      builder: (context, prog, _) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Current Expiry Historical Backfill (1m)',
                          style: QuantTheme.heading(size: 14.5)),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  Text(
                    'SMART INCREMENTAL SYNC: Checks stored SQLite watermarks per strike, skips already-stored candles (0 duplicate calls), and fetches ONLY new/missing 1m bars + BS Greeks.',
                    style: QuantTheme.label(size: 10.5),
                  ),
                  const SizedBox(height: 10),
                  // 1. Index Selector
                  Text('1. Select Index',
                      style: QuantTheme.mono(
                          size: 9.5,
                          color: QuantTheme.textSecondary,
                          weight: FontWeight.w800)),
                  const SizedBox(height: 5),
                  Row(
                    children: UnderlyingIndex.values.map((idx) {
                      final sel = _index == idx;
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: ChoiceChip(
                            label: Text(idx.dhanSymbol,
                                style: QuantTheme.mono(
                                    size: 9.5,
                                    color: sel
                                        ? Colors.white
                                        : QuantTheme.textPrimary,
                                    weight: FontWeight.w800)),
                            selected: sel,
                            selectedColor: QuantTheme.headerNavy,
                            onSelected: prog.isRunning
                                ? null
                                : (_) => setState(() {
                                      _index = idx;
                                      _syncExpiryAndDefaultStrikes();
                                    }),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 10),
                  // 2. Expiry Selector (Current Expiry selected by default)
                  Text('2. Select Expiry (Current Expiry Default)',
                      style: QuantTheme.mono(
                          size: 9.5,
                          color: QuantTheme.textSecondary,
                          weight: FontWeight.w800)),
                  const SizedBox(height: 5),
                  if (expiries.isEmpty)
                    Text(
                      'Scrip master not loaded yet — tap Backfill to auto-load.',
                      style: QuantTheme.label(size: 10.5, color: QuantTheme.warning),
                    )
                  else
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: expiries.take(4).map((exp) {
                        final sel = _selectedExpiry == exp;
                        return ChoiceChip(
                          label: Text(exp,
                              style: QuantTheme.mono(
                                  size: 10,
                                  color: sel
                                      ? Colors.white
                                      : QuantTheme.textPrimary,
                                  weight: FontWeight.w700)),
                          selected: sel,
                          selectedColor: QuantTheme.headerNavy,
                          onSelected: prog.isRunning
                              ? null
                              : (_) => setState(() {
                                    _selectedExpiry = exp;
                                  }),
                        );
                      }).toList(),
                    ),
                  const SizedBox(height: 10),
                  // 3. Strike Selection Mode (ATM ± N Band OR Custom Chosen Strikes)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('3. Strikes Selection',
                          style: QuantTheme.mono(
                              size: 9.5,
                              color: QuantTheme.textSecondary,
                              weight: FontWeight.w800)),
                      Row(
                        children: [
                          ChoiceChip(
                            label: Text('ATM Band',
                                style: QuantTheme.mono(size: 9)),
                            selected: !_useCustomStrikes,
                            onSelected: prog.isRunning
                                ? null
                                : (_) =>
                                    setState(() => _useCustomStrikes = false),
                          ),
                          const SizedBox(width: 6),
                          ChoiceChip(
                            label: Text('Custom Strikes',
                                style: QuantTheme.mono(size: 9)),
                            selected: _useCustomStrikes,
                            onSelected: prog.isRunning
                                ? null
                                : (_) =>
                                    setState(() => _useCustomStrikes = true),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  if (!_useCustomStrikes)
                    Row(
                      children: [3, 5, 8, 10].map((r) {
                        final sel = _halfWindow == r;
                        return Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: ChoiceChip(
                              label: Text('ATM ±$r',
                                  style: QuantTheme.mono(
                                      size: 9.5,
                                      color: sel
                                          ? Colors.white
                                          : QuantTheme.textPrimary)),
                              selected: sel,
                              selectedColor: QuantTheme.headerNavy,
                              onSelected: prog.isRunning
                                  ? null
                                  : (_) => setState(() => _halfWindow = r),
                            ),
                          ),
                        );
                      }).toList(),
                    )
                  else
                    Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: nearStrikes.map((st) {
                        final picked = _chosenStrikes.contains(st);
                        return FilterChip(
                          label: Text('$st', style: QuantTheme.mono(size: 9.5)),
                          selected: picked,
                          onSelected: prog.isRunning
                              ? null
                              : (v) => setState(() {
                                    if (v) {
                                      _chosenStrikes.add(st);
                                    } else {
                                      _chosenStrikes.remove(st);
                                    }
                                  }),
                        );
                      }).toList(),
                    ),
                  const SizedBox(height: 10),
                  // 4. Lookback Trading Days
                  Text('4. Lookback Trading Days',
                      style: QuantTheme.mono(
                          size: 9.5,
                          color: QuantTheme.textSecondary,
                          weight: FontWeight.w800)),
                  const SizedBox(height: 5),
                  Row(
                    children: [1, 3, 5, 7].map((d) {
                      final sel = _daysBack == d;
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: ChoiceChip(
                            label: Text(d == 1 ? 'Today' : '${d}d',
                                style: QuantTheme.mono(
                                    size: 9.5,
                                    color: sel
                                        ? Colors.white
                                        : QuantTheme.textPrimary)),
                            selected: sel,
                            selectedColor: QuantTheme.headerNavy,
                            onSelected: prog.isRunning
                                ? null
                                : (_) => setState(() => _daysBack = d),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 12),
                  if (prog.isRunning) ...[
                    LinearProgressIndicator(
                      value: prog.totalContracts > 0 ? prog.fraction : null,
                      backgroundColor: QuantTheme.bgMain,
                      color: QuantTheme.headerNavy,
                    ),
                    const SizedBox(height: 6),
                    Text(prog.currentLabel,
                        style: QuantTheme.mono(
                            size: 10, color: QuantTheme.headerNavy)),
                    const SizedBox(height: 8),
                  ],
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: (prog.hasError
                              ? QuantTheme.negative
                              : QuantTheme.positive)
                          .withOpacity(0.10),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      prog.summaryMessage,
                      style: QuantTheme.mono(
                        size: 10,
                        color: prog.hasError
                            ? QuantTheme.negative
                            : QuantTheme.textPrimary,
                        weight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      if (prog.isRunning)
                        Expanded(
                          child: OutlinedButton(
                            onPressed: ExpiryHistoricalBackfillEngine
                                .instance.cancelActiveBackfill,
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: QuantTheme.negative),
                            ),
                            child: Text('STOP',
                                style: QuantTheme.mono(
                                    size: 11,
                                    color: QuantTheme.negative,
                                    weight: FontWeight.w800)),
                          ),
                        ),
                      if (prog.isRunning) const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: SizedBox(
                          height: 46,
                          child: ElevatedButton.icon(
                            onPressed: prog.isRunning
                                ? null
                                : () {
                                    ExpiryHistoricalBackfillEngine.instance
                                        .runCurrentExpiryBackfill(
                                      index: _index,
                                      expiryIso: _selectedExpiry,
                                      spot: spot,
                                      halfWindowStrikes: _halfWindow,
                                      customStrikes: _useCustomStrikes
                                          ? (_chosenStrikes.toList()..sort())
                                          : null,
                                      tradingDaysBack: _daysBack,
                                    );
                                  },
                            icon: const Icon(Icons.history_toggle_off_rounded,
                                size: 19),
                            label: Text(
                              prog.isRunning
                                  ? 'Downloading 1m History...'
                                  : 'SMART SYNC MISSING 1M CANDLES',
                              style: QuantTheme.heading(
                                  size: 12, color: Colors.white),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: QuantTheme.headerNavy,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
