import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../data/forever_db.dart';
import '../../engine/pattern_scorecard_engine.dart';
import '../theme/quant_theme.dart';

class PatternScorecardSheet {
  PatternScorecardSheet._();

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
      builder: (_) => _PatternScorecardBody(initialIndex: index),
    );
  }
}

class _PatternScorecardBody extends StatefulWidget {
  final UnderlyingIndex initialIndex;
  const _PatternScorecardBody({required this.initialIndex});

  @override
  State<_PatternScorecardBody> createState() => _PatternScorecardBodyState();
}

class _PatternScorecardBodyState extends State<_PatternScorecardBody> {
  late UnderlyingIndex _index;
  String _sourceFilter = 'ALL'; // ALL | SPOT_ANOMALY | PRE_SPIKE | INST_FOOTPRINT
  bool _loading = true;
  bool _scanning = false;
  PatternScorecardSummary _summary = PatternScorecardSummary.empty;
  List<DbRow> _rows = const [];

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final rows = await ForeverDatabase.instance.loadPatternForwardEvents(
      indexName: _index.label,
      sourceType: _sourceFilter == 'ALL' ? null : _sourceFilter,
      limit: 400,
    );
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _summary = PatternScorecardEngine.summarizeRows(rows);
      _loading = false;
    });
  }

  Future<void> _scanHistoryNow() async {
    setState(() => _scanning = true);
    await PatternScorecardEngine.instance.scanAndScoreHistoricalSpotHistory(_index);
    await _load();
    if (mounted) setState(() => _scanning = false);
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
    final maxH = MediaQuery.of(context).size.height * 0.88;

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
                        Text('Pattern Forward-Return Scorecard',
                            style: QuantTheme.heading(size: 14)),
                        Text(
                          'Logged: ${_summary.totalEvents} • 5m Scored: ${_summary.scored5mTotal} (${_summary.overallHitRate5mPct.toStringAsFixed(1)}%) • 15m: ${_summary.scored15mTotal} (${_summary.overallHitRate15mPct.toStringAsFixed(1)}%)',
                          style: QuantTheme.mono(
                              size: 8.6, color: QuantTheme.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _scanning ? null : _scanHistoryNow,
                    icon: Icon(
                      _scanning ? Icons.hourglass_top_rounded : Icons.analytics_outlined,
                      size: 14,
                    ),
                    label: Text(
                      _scanning ? 'SCORING' : 'SCAN HISTORY',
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
              // Source filter
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: const [
                    ('ALL', 'All Patterns'),
                    ('SPOT_ANOMALY', 'Spot Anomalies'),
                    ('PRE_SPIKE', 'Pre-Spike'),
                    ('INST_FOOTPRINT', 'Inst Footprints'),
                  ].map((f) {
                    final sel = _sourceFilter == f.$1;
                    return Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: ChoiceChip(
                        label: Text(f.$2,
                            style: QuantTheme.mono(
                                size: 8.6,
                                color: sel ? Colors.white : QuantTheme.textPrimary,
                                weight: FontWeight.w800)),
                        selected: sel,
                        selectedColor: QuantTheme.headerNavy,
                        onSelected: (_) {
                          setState(() => _sourceFilter = f.$1);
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
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'No scored pattern events yet for ${_index.label}.',
                                  style: QuantTheme.label(size: 11),
                                ),
                                const SizedBox(height: 8),
                                OutlinedButton.icon(
                                  onPressed: _scanning ? null : _scanHistoryNow,
                                  icon: const Icon(Icons.analytics_outlined, size: 15),
                                  label: Text(
                                    'Evaluate Stored 1m Spot History Now',
                                    style: QuantTheme.mono(
                                        size: 9.5,
                                        color: QuantTheme.headerNavy,
                                        weight: FontWeight.w800),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : ListView(
                            children: [
                              // Section 1: Per-Pattern Edge vs Baseline Breakdown
                              Text(
                                'PER-PATTERN EDGE vs BASELINE (NET OF COSTS)',
                                style: QuantTheme.mono(
                                  size: 8.5,
                                  color: QuantTheme.textSecondary,
                                  weight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 5),
                              ..._summary.categories.map(_categoryTile),
                              const Divider(color: QuantTheme.border, height: 18),
                              // Section 2: Recent Logged Events Ledger
                              Text(
                                'RECENT LOGGED EVENTS (GEOMETRY • 5m • 15m)',
                                style: QuantTheme.mono(
                                  size: 8.5,
                                  color: QuantTheme.textSecondary,
                                  weight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 5),
                              ..._rows.take(40).map(_eventTile),
                            ],
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _categoryTile(PatternCategoryStats c) {
    final col = c.verdictLabel == 'PROVEN EDGE'
        ? QuantTheme.positive
        : (c.verdictLabel == 'NEGATIVE EDGE'
            ? QuantTheme.negative
            : QuantTheme.warning);
    return Container(
      margin: const EdgeInsets.only(bottom: 5),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: QuantTheme.bgMain,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: col.withOpacity(0.40)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  '${c.patternName} (N=${c.totalLogged})',
                  style: QuantTheme.mono(
                    size: 9.2,
                    color: QuantTheme.headerNavy,
                    weight: FontWeight.w800,
                  ),
                ),
              ),
              QuantBadge(text: c.verdictLabel, color: col),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            '5m (${c.scored5m}): Hit ${c.hitRate5mPct.toStringAsFixed(1)}% • Net ${c.avgNet5mPct >= 0 ? "+" : ""}${c.avgNet5mPct.toStringAsFixed(2)}% • vs Base ${c.edgeVsBaseline5mPct >= 0 ? "+" : ""}${c.edgeVsBaseline5mPct.toStringAsFixed(2)}%',
            style: QuantTheme.mono(
              size: 8.4,
              color: c.avgNet5mPct >= 0 ? QuantTheme.positive : QuantTheme.negative,
              weight: FontWeight.w700,
            ),
          ),
          Text(
            '15m (${c.scored15m}): Hit ${c.hitRate15mPct.toStringAsFixed(1)}% • Net ${c.avgNet15mPct >= 0 ? "+" : ""}${c.avgNet15mPct.toStringAsFixed(2)}% • vs Base ${c.edgeVsBaseline15mPct >= 0 ? "+" : ""}${c.edgeVsBaseline15mPct.toStringAsFixed(2)}%',
            style: QuantTheme.mono(size: 8.3, color: QuantTheme.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _eventTile(DbRow r) {
    final ts = (r['event_ts_ms'] as num?)?.toInt() ?? 0;
    final pat = (r['pattern_name'] ?? '').toString();
    final strike = (r['strike'] as num?)?.toInt() ?? 0;
    final opt = (r['option_type'] ?? 'SPOT').toString();
    final entry = (r['entry_price'] as num?)?.toDouble() ?? 0.0;
    final bShare = ((r['body_share'] as num?)?.toDouble() ?? 0.0) * 100.0;
    final uShare = ((r['upper_wick_share'] as num?)?.toDouble() ?? 0.0) * 100.0;
    final lShare = ((r['lower_wick_share'] as num?)?.toDouble() ?? 0.0) * 100.0;
    final net5 = (r['fwd_5m_net_pct'] as num?)?.toDouble();
    final net15 = (r['fwd_15m_net_pct'] as num?)?.toDouble();
    final h5 = (r['fwd_5m_hit'] as num?)?.toInt();

    final col = h5 == null
        ? QuantTheme.warning
        : (h5 == 1 ? QuantTheme.positive : QuantTheme.negative);
    final tag = h5 == null ? 'PENDING' : (h5 == 1 ? '5m HIT' : '5m MISS');
    final instLabel = strike > 0 ? '$strike$opt' : 'SPOT';

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: QuantTheme.bgMain,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: col.withOpacity(0.32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${_fmtIst(ts)} IST • $instLabel • $pat',
                style: QuantTheme.mono(
                    size: 8.5,
                    color: QuantTheme.textPrimary,
                    weight: FontWeight.w800),
              ),
              Text(
                tag,
                style: QuantTheme.mono(
                    size: 8.2, color: col, weight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            'Entry ${entry.toStringAsFixed(1)} • 5m Net: ${net5 != null ? "${net5 >= 0 ? "+" : ""}${net5.toStringAsFixed(2)}%" : "..."} • 15m Net: ${net15 != null ? "${net15 >= 0 ? "+" : ""}${net15.toStringAsFixed(2)}%" : "..."}${bShare > 0 || uShare > 0 || lShare > 0 ? " • B${bShare.toStringAsFixed(0)}/U${uShare.toStringAsFixed(0)}/L${lShare.toStringAsFixed(0)}" : ""}',
            style: QuantTheme.mono(size: 8.2, color: QuantTheme.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// Compact summary card for Backtest / Quant Lab screen with 1-tap open Scorecard & Scan History.
class PatternScorecardSummaryCard extends StatelessWidget {
  final UnderlyingIndex index;
  const PatternScorecardSummaryCard({super.key, required this.index});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: PatternScorecardEngine.instance.versionNotifier,
      builder: (context, _, __) {
        final s = PatternScorecardEngine.instance.cachedAllSummary;
        final col = s.avgNet5mPct > 0
            ? QuantTheme.positive
            : (s.scored5mTotal > 0 ? QuantTheme.negative : QuantTheme.headerNavy);

        return QuantPanel(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Anomaly & Pre-Spike Forward Scorecard',
                      style: QuantTheme.heading(size: 12),
                    ),
                  ),
                  TextButton(
                    onPressed: () => PatternScorecardSheet.show(context, index: index),
                    child: Text(
                      'OPEN LEDGER →',
                      style: QuantTheme.mono(
                        size: 9.0,
                        color: QuantTheme.headerNavy,
                        weight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              Text(
                s.totalEvents > 0
                    ? 'Logged ${s.totalEvents} events • 5m Hit ${s.overallHitRate5mPct.toStringAsFixed(1)}% (Net ${s.avgNet5mPct >= 0 ? "+" : ""}${s.avgNet5mPct.toStringAsFixed(2)}% | vs Base ${s.avgEdgeVsBaseline5mPct >= 0 ? "+" : ""}${s.avgEdgeVsBaseline5mPct.toStringAsFixed(2)}%)'
                    : 'Logs every Spot Anomaly, Pre-Spike & Inst Footprint in SQLite and scores real 5m/15m forward returns vs baseline.',
                style: QuantTheme.mono(size: 8.8, color: col, weight: FontWeight.w700),
              ),
              if (s.totalEvents > 0) ...[
                const SizedBox(height: 3),
                Text(
                  'Top Pattern: ${s.bestPatternLabel}',
                  style: QuantTheme.mono(size: 8.5, color: QuantTheme.textSecondary),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
