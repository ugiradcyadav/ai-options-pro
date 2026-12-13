import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../data/forever_db.dart';
import '../../engine/auto_quant_lifecycle_engine.dart';
import '../theme/quant_theme.dart';

class PreSpikeHistorySheet {
  PreSpikeHistorySheet._();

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
      builder: (_) => _PreSpikeHistoryBody(initialIndex: index),
    );
  }
}

class _PreSpikeHistoryBody extends StatefulWidget {
  final UnderlyingIndex initialIndex;
  const _PreSpikeHistoryBody({required this.initialIndex});

  @override
  State<_PreSpikeHistoryBody> createState() => _PreSpikeHistoryBodyState();
}

class _PreSpikeHistoryBodyState extends State<_PreSpikeHistoryBody> {
  late UnderlyingIndex _index;
  String _filter = 'ALL'; // ALL | PRE_SPIKE | INST_LONG | SHORT_COVERING | INST_SHORT | LONG_UNWINDING
  bool _loading = true;
  bool _recalibrating = false;
  Map<String, int> _counts = const {'total': 0, 'spikes': 0, 'footprints': 0};
  List<PersistedRadarEvent> _events = const [];

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final counts = await ForeverDatabase.instance.getPreSpikeRadarCounts(
      indexName: _index.label,
    );
    final rows = await ForeverDatabase.instance.loadPreSpikeRadarHistory(
      indexName: _index.label,
      eventType: _filter == 'ALL' ? null : _filter,
      limit: 180,
    );
    if (!mounted) return;
    setState(() {
      _counts = counts;
      _events = rows.map(PersistedRadarEvent.fromDbRow).toList();
      _loading = false;
    });
  }

  Future<void> _recalibrateNow() async {
    setState(() => _recalibrating = true);
    await AutoQuantLifecycleEngine.instance.recalibratePreSpikeFromScorecard();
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
    final cal = AutoQuantLifecycleEngine.instance.preSpikeCal;
    final st = AutoQuantLifecycleEngine.instance.status;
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
                        Text('Pre-Spike & Inst Radar History',
                            style: QuantTheme.heading(size: 14)),
                        Text(
                          'Stored: ${_counts['total']} (Spikes: ${_counts['spikes']} | Inst Prints: ${_counts['footprints']})',
                          style: QuantTheme.mono(
                              size: 8.6, color: QuantTheme.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _recalibrating ? null : _recalibrateNow,
                    icon: Icon(
                      _recalibrating ? Icons.hourglass_top_rounded : Icons.auto_fix_high_rounded,
                      size: 14,
                    ),
                    label: Text(
                      _recalibrating ? 'TUNING' : 'AUTO-CAL',
                      style: QuantTheme.mono(
                        size: 8.8,
                        color: QuantTheme.headerNavy,
                        weight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // Self-calibration parameters card
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: QuantTheme.bgMain,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: QuantTheme.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Self-Calibrated Ignition Gate: ≥${cal.minIgnitionThreshold.toStringAsFixed(0)}% • 5m Win ${cal.winRate5mPct.toStringAsFixed(1)}% (Net ${cal.avgNet5mPct >= 0 ? "+" : ""}${cal.avgNet5mPct.toStringAsFixed(2)}%, N=${cal.scoredCount})',
                      style: QuantTheme.mono(
                          size: 8.5,
                          color: QuantTheme.headerNavy,
                          weight: FontWeight.w800),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Weights: Vol ${(cal.wVolRatio * 100).toStringAsFixed(0)}% • ΔIV ${(cal.wDeltaIv * 100).toStringAsFixed(0)}% • OptGeom ${(cal.wCandleGeom * 100).toStringAsFixed(0)}% • Kyle λ ${(cal.wKyleLambda * 100).toStringAsFixed(0)}%',
                      style: QuantTheme.mono(
                          size: 8.2, color: QuantTheme.textSecondary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Auto Lifecycle: ${st.lastAutoSyncNote}',
                      style: QuantTheme.mono(
                          size: 8.1, color: QuantTheme.positive, weight: FontWeight.w700),
                    ),
                  ],
                ),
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
              // Event type filter
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: const [
                    ('ALL', 'All'),
                    ('PRE_SPIKE', 'Pre-Spike'),
                    ('INST_LONG', 'Inst Long'),
                    ('SHORT_COVERING', 'Short Cover'),
                    ('INST_SHORT', 'Inst Short'),
                    ('LONG_UNWINDING', 'Long Unwind'),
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
                    : _events.isEmpty
                        ? Center(
                            child: Text(
                              'No stored radar alerts yet for ${_index.label} ($_filter).',
                              style: QuantTheme.label(size: 11),
                            ),
                          )
                        : ListView.separated(
                            itemCount: _events.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 5),
                            itemBuilder: (_, i) {
                              final e = _events[i];
                              final col = e.isBullish
                                  ? QuantTheme.positive
                                  : QuantTheme.negative;
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 9, vertical: 7),
                                decoration: BoxDecoration(
                                  color: QuantTheme.bgMain,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: col.withOpacity(0.38)),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          '${_fmtIst(e.minuteBucketMs)} IST • ${e.strike} ${e.optionType} @ ₹${e.priceLevel.toStringAsFixed(1)}',
                                          style: QuantTheme.mono(
                                              size: 8.8,
                                              color: col,
                                              weight: FontWeight.w800),
                                        ),
                                        QuantBadge(
                                          text: e.isPreSpike
                                              ? 'IGN ${e.ignitionScore.toStringAsFixed(0)}%'
                                              : e.eventType.replaceAll('_', ' '),
                                          color: col,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      e.isPreSpike
                                          ? 'Vol ${e.volRatio.toStringAsFixed(1)}x • ΔIV ${e.deltaIv >= 0 ? "+" : ""}${e.deltaIv.toStringAsFixed(1)}%${e.geometryNote.isNotEmpty ? " • ${e.geometryNote}" : ""}'
                                          : '${e.tagLabel} • ${e.oiDelta >= 0 ? "+" : ""}${e.oiDelta} OI • Vol ${e.volRatio.toStringAsFixed(1)}x',
                                      style: QuantTheme.mono(
                                          size: 8.2,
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
