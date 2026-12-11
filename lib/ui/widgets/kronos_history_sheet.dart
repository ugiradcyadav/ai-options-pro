import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../data/forever_db.dart';
import '../../engine/kronos_mini_engine.dart';
import '../theme/quant_theme.dart';

class KronosHistorySheet {
  KronosHistorySheet._();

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
      builder: (_) => _KronosHistoryBody(initialIndex: index),
    );
  }
}

class _KronosHistoryBody extends StatefulWidget {
  final UnderlyingIndex initialIndex;
  const _KronosHistoryBody({required this.initialIndex});

  @override
  State<_KronosHistoryBody> createState() => _KronosHistoryBodyState();
}

class _KronosHistoryBodyState extends State<_KronosHistoryBody> {
  late UnderlyingIndex _index;
  String _filter = 'ALL'; // ALL | 1m | 5m | DIR | HIT | MISS
  bool _loading = true;
  bool _recalibrating = false;
  Map<String, int> _counts = const {'total': 0, 'scored': 0, 'pending': 0, 'directional': 0};
  List<DbRow> _rows = const [];

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final counts = await ForeverDatabase.instance.getKronosLedgerCounts(
      indexName: _index.label,
    );
    final rows = await ForeverDatabase.instance.loadKronosPredictionHistory(
      indexName: _index.label,
      timeframe: (_filter == '1m' || _filter == '5m') ? _filter : null,
      directionalOnly: _filter == 'DIR',
      hitOnly: _filter == 'HIT' ? true : (_filter == 'MISS' ? false : null),
      limit: 150,
    );
    if (!mounted) return;
    setState(() {
      _counts = counts;
      _rows = rows;
      _loading = false;
    });
  }

  Future<void> _recalibrate() async {
    setState(() => _recalibrating = true);
    await KronosMiniEngine.instance.catchUpSpotGapAndRefresh(_index, force: true);
    await KronosMiniEngine.instance.recalibrateFromLedger();
    await _load();
    if (mounted) setState(() => _recalibrating = false);
  }

  String _fmtIst(int epochMs) {
    if (epochMs <= 0) return '--';
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    const mons = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final dd = ist.day.toString().padLeft(2, '0');
    final hh = ist.hour.toString().padLeft(2, '0');
    final mm = ist.minute.toString().padLeft(2, '0');
    return '$dd ${mons[ist.month - 1]} $hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final cal = KronosMiniEngine.instance.calibration;
    final maxH = MediaQuery.of(context).size.height * 0.86;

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
                        Text('Kronos 1m/5m Prediction History',
                            style: QuantTheme.heading(size: 14.5)),
                        Text(
                          'All-Time Stored: ${_counts['total']} (Scored: ${_counts['scored']} | Dir: ${_counts['directional']} | Pend: ${_counts['pending']})',
                          style: QuantTheme.mono(
                              size: 8.8, color: QuantTheme.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _recalibrating ? null : _recalibrate,
                    icon: Icon(
                      _recalibrating
                          ? Icons.hourglass_top_rounded
                          : Icons.tune_rounded,
                      size: 14,
                    ),
                    label: Text(
                      _recalibrating ? 'RUNNING' : 'RECALIBRATE',
                      style: QuantTheme.mono(
                          size: 9,
                          color: QuantTheme.headerNavy,
                          weight: FontWeight.w800),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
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
                                size: 9,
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
              const SizedBox(height: 6),
              // Calibration summary box
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: QuantTheme.bgMain,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: QuantTheme.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Rolling 400 Calibration • Dir Hit 1m: ${cal.directionalScored1m > 0 ? "${cal.directionalHitRate1mPct.toStringAsFixed(1)}%" : "N/A"} (${cal.directionalScored1m}) | 5m: ${cal.directionalScored5m > 0 ? "${cal.directionalHitRate5mPct.toStringAsFixed(1)}%" : "N/A"} (${cal.directionalScored5m})',
                      style: QuantTheme.mono(
                          size: 8.8,
                          color: QuantTheme.headerNavy,
                          weight: FontWeight.w800),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Brier: ${cal.avgBrierScore.toStringAsFixed(4)} • Avg Err: ±${cal.avgAbsErrorPts.toStringAsFixed(1)} pts • Platt A/B: ${cal.plattA.toStringAsFixed(2)} / ${cal.plattB.toStringAsFixed(2)}',
                      style: QuantTheme.mono(
                          size: 8.5, color: QuantTheme.textSecondary),
                    ),
                    if (cal.regimeTrustWeights.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        'Regime Trust: ${cal.regimeTrustWeights.entries.map((e) => "${e.key}:${e.value.toStringAsFixed(2)}x").join("  ")}',
                        style: QuantTheme.mono(
                            size: 8.2, color: QuantTheme.textSecondary),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 6),
              // Filter chips
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: const [
                    ('ALL', 'All'),
                    ('1m', '1m'),
                    ('5m', '5m'),
                    ('DIR', 'Directional'),
                    ('HIT', 'Hits'),
                    ('MISS', 'Misses'),
                  ].map((f) {
                    final sel = _filter == f.$1;
                    return Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: ChoiceChip(
                        label: Text(f.$2,
                            style: QuantTheme.mono(
                                size: 8.8,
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
                    : _rows.isEmpty
                        ? Center(
                            child: Text(
                              'No Kronos predictions matching filter "$_filter" for ${_index.label}.',
                              style: QuantTheme.label(size: 11),
                            ),
                          )
                        : ListView.separated(
                            itemCount: _rows.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 5),
                            itemBuilder: (_, i) {
                              final r = _rows[i];
                              final ts = (r['candle_ts_ms'] as num?)?.toInt() ?? 0;
                              final tf = (r['timeframe'] ?? '1m').toString();
                              final dir = (r['pred_direction'] ?? 'NEUTRAL').toString();
                              final refC = (r['ref_close'] as num?)?.toDouble() ?? 0.0;
                              final predC = (r['pred_close'] as num?)?.toDouble() ?? 0.0;
                              final actC = (r['actual_close'] as num?)?.toDouble();
                              final calConf = (r['calibrated_confidence'] as num?)?.toDouble() ?? 50.0;
                              final reg = (r['regime_tag'] ?? '').toString();
                              final errPts = (r['abs_error_pts'] as num?)?.toDouble();
                              final onnx = ((r['native_onnx'] as num?)?.toInt() ?? 0) == 1;
                              final scored = r['scored_at_ms'] != null;
                              final hit = ((r['hit'] as num?)?.toInt() ?? 0) == 1;

                              final dirShort = dir.contains('BULL')
                                  ? 'BULLISH'
                                  : (dir.contains('BEAR') ? 'BEARISH' : 'NEUTRAL');
                              final dirCol = dirShort == 'BULLISH'
                                  ? QuantTheme.positive
                                  : (dirShort == 'BEARISH'
                                      ? QuantTheme.negative
                                      : QuantTheme.warning);
                              final statusText = !scored
                                  ? 'PENDING'
                                  : (hit ? 'HIT' : 'MISS');
                              final statusCol = !scored
                                  ? QuantTheme.warning
                                  : (hit ? QuantTheme.positive : QuantTheme.negative);

                              return Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 9, vertical: 7),
                                decoration: BoxDecoration(
                                  color: QuantTheme.bgMain,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: statusCol.withOpacity(0.35)),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          '${_fmtIst(ts)} IST • $tf • ${onnx ? "ONNX" : "FP64"}',
                                          style: QuantTheme.mono(
                                              size: 8.6,
                                              color: QuantTheme.textSecondary,
                                              weight: FontWeight.w700),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 6, vertical: 1.5),
                                          decoration: BoxDecoration(
                                            color: statusCol.withOpacity(0.14),
                                            borderRadius: BorderRadius.circular(4),
                                          ),
                                          child: Text(
                                            statusText,
                                            style: QuantTheme.mono(
                                                size: 8.4,
                                                color: statusCol,
                                                weight: FontWeight.w800),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          '$dirShort (${calConf.toStringAsFixed(0)}%) • $reg',
                                          style: QuantTheme.mono(
                                              size: 9.2,
                                              color: dirCol,
                                              weight: FontWeight.w800),
                                        ),
                                        if (errPts != null)
                                          Text(
                                            'Err ±${errPts.toStringAsFixed(1)} pts',
                                            style: QuantTheme.mono(
                                                size: 8.6,
                                                color: QuantTheme.textPrimary),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Ref ${refC.toStringAsFixed(1)} → Pred ${predC.toStringAsFixed(1)}${actC != null ? " → Act ${actC.toStringAsFixed(1)}" : " (awaiting next $tf close)"}',
                                      style: QuantTheme.mono(
                                          size: 8.6,
                                          color: QuantTheme.textSecondary),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
