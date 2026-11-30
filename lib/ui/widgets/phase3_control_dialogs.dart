import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import '../../core/models.dart';
import '../../data/market_data_engine.dart';
import '../../data/option_chain_recorder.dart';
import '../../engine/statutory_cost_service.dart';
import '../theme/quant_theme.dart';

class Phase3ControlDialogs {
  Phase3ControlDialogs._();

  static Future<void> openChainRecorderSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => const _ChainRecorderSheet(),
    );
  }

  static Future<void> openStatutoryCostsSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => const _StatutoryCostsSheet(),
    );
  }
}

class _ChainRecorderSheet extends StatefulWidget {
  const _ChainRecorderSheet();

  @override
  State<_ChainRecorderSheet> createState() => _ChainRecorderSheetState();
}

class _ChainRecorderSheetState extends State<_ChainRecorderSheet> {
  ChainRecorderStats? _stats;
  List<String> _dates = const [];
  String _feedback = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await OptionChainRecorder.instance.getStats();
    final d = await OptionChainRecorder.instance.listRecordedDates();
    if (!mounted) return;
    setState(() {
      _stats = s;
      _dates = d;
    });
  }

  Future<void> _captureNow() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _feedback = 'Capturing ATM ±8 NIFTY 50 & SENSEX snapshot...';
    });
    final eng = MarketDataEngine.instance;
    final saved = await OptionChainRecorder.instance.captureSnapshotNow(
      ignoreMarketHours: true,
      fallbackActiveChains: eng.optionChainRows,
      fallbackExpiries: eng.selectedExpiry,
      fallbackSpots: eng.spotPrices,
    );
    await _load();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _feedback = saved > 0
          ? 'Saved $saved option contracts to SQLite + daily JSONL.'
          : OptionChainRecorder.instance.lastStatusNote;
    });
  }

  Future<void> _verifyReplay() async {
    if (_busy || _dates.isEmpty) return;
    setState(() {
      _busy = true;
      _feedback = 'Replaying ${_dates.first}...';
    });
    final latestDate = _dates.first;
    final niftyFrames = await OptionChainRecorder.instance.loadReplayFrames(
      index: UnderlyingIndex.nifty50,
      istDate: latestDate,
    );
    final sensexFrames = await OptionChainRecorder.instance.loadReplayFrames(
      index: UnderlyingIndex.sensex,
      istDate: latestDate,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _feedback =
          'Replay OK ($latestDate): NIFTY=${niftyFrames.length} frames, SENSEX=${sensexFrames.length} frames.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = _stats;
    final lastTs = (s != null && s.lastCaptureMs > 0)
        ? DateFormat('dd MMM HH:mm:ss')
            .format(DateTime.fromMillisecondsSinceEpoch(s.lastCaptureMs))
        : 'Not yet captured';
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Option Chain Recorder (T9)',
                      style: QuantTheme.heading(size: 14)),
                  QuantBadge(
                    text: 'ALL 4 INDICES',
                    color: QuantTheme.headerNavy,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Full displayed chain + ATM ±8 × 3 exp across ALL 4 indices + 1m per-strike ML premium/Greek deltas (hard cap ${OptionChainRecorder.maxTokensPerConnection}/1000 tokens). Saves to SQLite + daily JSONL.',
                style: QuantTheme.label(size: 10.5),
              ),
              const Divider(color: QuantTheme.border, height: 18),
              if (s != null) ...[
                _row('Recorded Trading Days', '${s.recordedDays} days'),
                _row('Total Contract Snapshots', '${s.totalSnapshots} rows'),
                _row('ML Candle Deltas (1m)', '${s.candleDeltaCount} candles'),
                _row('Subscribed WS Tokens',
                    '${s.subscribedTokens} / ${OptionChainRecorder.maxTokensPerConnection}'),
                _row('Last Snapshot', lastTs),
                const SizedBox(height: 10),
                Text('Snapshot Interval (Market Hours 09:15–15:30 IST)',
                    style: QuantTheme.label(size: 10.5, weight: FontWeight.w700)),
                const SizedBox(height: 6),
                Row(
                  children: [1, 2, 5].map((m) {
                    final active = s.intervalMinutes == m;
                    return Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: OutlinedButton(
                          onPressed: () async {
                            await OptionChainRecorder.instance
                                .setIntervalMinutes(m);
                            await _load();
                          },
                          style: OutlinedButton.styleFrom(
                            backgroundColor: active
                                ? QuantTheme.headerNavy
                                : QuantTheme.bgMain,
                            foregroundColor: active
                                ? Colors.white
                                : QuantTheme.textPrimary,
                            side: const BorderSide(color: QuantTheme.border),
                          ),
                          child: Text('${m}m'),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _busy ? null : _captureNow,
                        icon: const Icon(Icons.fiber_manual_record, size: 15),
                        label: const Text('Capture Now'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: QuantTheme.headerNavy,
                          foregroundColor: Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed:
                            (_busy || _dates.isEmpty) ? null : _verifyReplay,
                        icon: const Icon(Icons.play_circle_outline, size: 16),
                        label: const Text('Verify Replay'),
                      ),
                    ),
                  ],
                ),
                if (_feedback.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    _feedback,
                    style: QuantTheme.mono(
                        size: 10.5, color: QuantTheme.positive),
                  ),
                ],
                if (_dates.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text('Recorded Dates: ${_dates.take(7).join(", ")}',
                      style: QuantTheme.mono(size: 10)),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(k, style: QuantTheme.label(size: 11)),
          Text(v,
              style: QuantTheme.mono(
                  size: 11,
                  color: QuantTheme.textPrimary,
                  weight: FontWeight.w700)),
        ],
      ),
    );
  }
}

class _StatutoryCostsSheet extends StatefulWidget {
  const _StatutoryCostsSheet();

  @override
  State<_StatutoryCostsSheet> createState() => _StatutoryCostsSheetState();
}

class _StatutoryCostsSheetState extends State<_StatutoryCostsSheet> {
  late final TextEditingController _effDateCtrl;
  late final TextEditingController _verDateCtrl;
  late final TextEditingController _brokCtrl;
  late final TextEditingController _sttCtrl;
  late final TextEditingController _nseTxnCtrl;
  late final TextEditingController _bseTxnCtrl;
  late final TextEditingController _sebiCtrl;
  late final TextEditingController _stampCtrl;
  late final TextEditingController _gstCtrl;
  String _msg = '';

  @override
  void initState() {
    super.initState();
    final c = StatutoryCostService.instance.current;
    _effDateCtrl = TextEditingController(text: c.effectiveDate);
    _verDateCtrl = TextEditingController(text: c.lastVerifiedDate);
    _brokCtrl = TextEditingController(text: c.brokeragePerOrderInr.toString());
    _sttCtrl = TextEditingController(text: c.sttSellOptionRate.toString());
    _nseTxnCtrl = TextEditingController(text: c.nseExchangeTxnRate.toString());
    _bseTxnCtrl = TextEditingController(text: c.bseExchangeTxnRate.toString());
    _sebiCtrl = TextEditingController(text: c.sebiTurnoverRate.toString());
    _stampCtrl = TextEditingController(text: c.stampDutyBuyRate.toString());
    _gstCtrl = TextEditingController(text: c.gstRate.toString());
  }

  @override
  void dispose() {
    _effDateCtrl.dispose();
    _verDateCtrl.dispose();
    _brokCtrl.dispose();
    _sttCtrl.dispose();
    _nseTxnCtrl.dispose();
    _bseTxnCtrl.dispose();
    _sebiCtrl.dispose();
    _stampCtrl.dispose();
    _gstCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final cur = StatutoryCostService.instance.current;
    final next = cur.copyWith(
      effectiveDate: _effDateCtrl.text.trim().isNotEmpty
          ? _effDateCtrl.text.trim()
          : cur.effectiveDate,
      lastVerifiedDate: _verDateCtrl.text.trim().isNotEmpty
          ? _verDateCtrl.text.trim()
          : cur.lastVerifiedDate,
      brokeragePerOrderInr:
          double.tryParse(_brokCtrl.text.trim()) ?? cur.brokeragePerOrderInr,
      sttSellOptionRate:
          double.tryParse(_sttCtrl.text.trim()) ?? cur.sttSellOptionRate,
      nseExchangeTxnRate:
          double.tryParse(_nseTxnCtrl.text.trim()) ?? cur.nseExchangeTxnRate,
      bseExchangeTxnRate:
          double.tryParse(_bseTxnCtrl.text.trim()) ?? cur.bseExchangeTxnRate,
      sebiTurnoverRate:
          double.tryParse(_sebiCtrl.text.trim()) ?? cur.sebiTurnoverRate,
      stampDutyBuyRate:
          double.tryParse(_stampCtrl.text.trim()) ?? cur.stampDutyBuyRate,
      gstRate: double.tryParse(_gstCtrl.text.trim()) ?? cur.gstRate,
      isLocalOverride: true,
    );
    await StatutoryCostService.instance.saveOverride(next);
    if (!mounted) return;
    setState(() => _msg = 'Saved local JSON override (active immediately).');
  }

  Future<void> _reset() async {
    await StatutoryCostService.instance.resetToBundledDefault();
    final c = StatutoryCostService.instance.current;
    if (!mounted) return;
    setState(() {
      _effDateCtrl.text = c.effectiveDate;
      _verDateCtrl.text = c.lastVerifiedDate;
      _brokCtrl.text = c.brokeragePerOrderInr.toString();
      _sttCtrl.text = c.sttSellOptionRate.toString();
      _nseTxnCtrl.text = c.nseExchangeTxnRate.toString();
      _bseTxnCtrl.text = c.bseExchangeTxnRate.toString();
      _sebiCtrl.text = c.sebiTurnoverRate.toString();
      _stampCtrl.text = c.stampDutyBuyRate.toString();
      _gstCtrl.text = c.gstRate.toString();
      _msg = 'Reset to bundled assets/config/statutory_costs.json.';
    });
  }

  Widget _field(String label, TextEditingController ctrl) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: ctrl,
        style: QuantTheme.mono(size: 11.5),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: QuantTheme.label(size: 10.5),
          isDense: true,
          filled: true,
          fillColor: QuantTheme.bgMain,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: QuantTheme.border),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cur = StatutoryCostService.instance.current;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Statutory Costs Config (T12)',
                      style: QuantTheme.heading(size: 14)),
                  QuantBadge(
                    text: cur.isLocalOverride ? 'OVERRIDE' : 'BUNDLED JSON',
                    color: cur.isLocalOverride
                        ? QuantTheme.warning
                        : QuantTheme.positive,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Update rates directly against your broker contract note without rebuilding the app.',
                style: QuantTheme.label(size: 10.5),
              ),
              const Divider(color: QuantTheme.border, height: 16),
              _field('Effective Date (YYYY-MM-DD)', _effDateCtrl),
              _field('Last Verified Date (YYYY-MM-DD)', _verDateCtrl),
              _field('Brokerage / Order (INR)', _brokCtrl),
              _field('STT Sell Option Rate (decimal, e.g. 0.0015)', _sttCtrl),
              _field('NSE Exchange Txn Rate (decimal)', _nseTxnCtrl),
              _field('BSE Exchange Txn Rate (decimal)', _bseTxnCtrl),
              _field('SEBI Turnover Rate (decimal)', _sebiCtrl),
              _field('Stamp Duty Buy Rate (decimal)', _stampCtrl),
              _field('GST Rate (decimal, e.g. 0.18)', _gstCtrl),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _save,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: QuantTheme.headerNavy,
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('Save Override'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _reset,
                      child: const Text('Reset Bundled'),
                    ),
                  ),
                ],
              ),
              if (_msg.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(_msg,
                    style: QuantTheme.mono(
                        size: 10.5, color: QuantTheme.positive)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
