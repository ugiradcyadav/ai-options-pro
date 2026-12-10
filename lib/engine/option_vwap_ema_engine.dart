import 'dart:math' as math;
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/angel_smartapi_engine.dart';
import '../data/angel_ws_streamer.dart';

class SessionOptionBar {
  final int minuteBucketMs;
  double open;
  double high;
  double low;
  double close;
  int barVolume;
  double? exchangeAtp;

  SessionOptionBar({
    required this.minuteBucketMs,
    required this.open,
    required this.high,
    required this.low,
    required this.close,
    required this.barVolume,
    this.exchangeAtp,
  });

  double get typicalPrice => (high + low + close) / 3.0;
}

class OptionVwapEmaSnapshot {
  final bool hasData;
  final double ltp;
  final double sessionVwap;
  final double ema6;
  final double ema9;
  final bool isAboveVwap;
  final bool isEma6AboveVwap;
  final bool isEma9AboveVwap;
  final bool isFreshCrossover;
  final bool isValidEntry;
  final int candleCount;
  final String crossoverLabel;
  final String summaryLine;

  const OptionVwapEmaSnapshot({
    required this.hasData,
    required this.ltp,
    required this.sessionVwap,
    required this.ema6,
    required this.ema9,
    required this.isAboveVwap,
    required this.isEma6AboveVwap,
    required this.isEma9AboveVwap,
    required this.isFreshCrossover,
    required this.isValidEntry,
    required this.candleCount,
    required this.crossoverLabel,
    required this.summaryLine,
  });

  static const OptionVwapEmaSnapshot empty = OptionVwapEmaSnapshot(
    hasData: false,
    ltp: 0,
    sessionVwap: 0,
    ema6: 0,
    ema9: 0,
    isAboveVwap: false,
    isEma6AboveVwap: false,
    isEma9AboveVwap: false,
    isFreshCrossover: false,
    isValidEntry: false,
    candleCount: 0,
    crossoverLabel: 'SYNCING SESSION',
    summaryLine: '[VWAP / EMA] Syncing 09:15 IST session candles...',
  );
}

class _TokenSessionState {
  String istDate;
  final Map<int, SessionOptionBar> barsByBucket = {};
  double? liveExchangeAtp;
  double lastLtp = 0.0;
  int lastCumulativeVolume = 0;
  int lastHydrateMs = 0;

  _TokenSessionState(this.istDate);
}

/// Session-range (09:15 IST -> now) Option Premium VWAP + 6 EMA + 9 EMA engine.
class OptionVwapEmaEngine {
  static final OptionVwapEmaEngine instance = OptionVwapEmaEngine._();
  OptionVwapEmaEngine._();

  final Map<String, _TokenSessionState> _byToken = {};
  Map<String, _TokenSessionState>? _savedLiveByToken;

  /// Isolates in-memory VWAP/EMA state during Backtest replay so live ticks are untouched.
  void beginReplayIsolation() {
    _savedLiveByToken ??= Map<String, _TokenSessionState>.from(_byToken);
    _byToken.clear();
  }

  /// Restores live session VWAP/EMA state after Backtest replay completes.
  void endReplayIsolation() {
    if (_savedLiveByToken != null) {
      _byToken
        ..clear()
        ..addAll(_savedLiveByToken!);
      _savedLiveByToken = null;
    }
  }

  /// Feeds a recorded 1-minute historical bar into Session VWAP + 6/9 EMA (used by BacktestEngine).
  void ingestHistoricalBar(String token, OneMinEnrichedBar bar) {
    if (token.isEmpty || bar.close <= 0) return;
    final st = _stateFor(token, bar.timestampMs);
    final bucketMs = (bar.timestampMs ~/ 60000) * 60000;
    st.lastLtp = bar.close;
    st.barsByBucket[bucketMs] = SessionOptionBar(
      minuteBucketMs: bucketMs,
      open: bar.open > 0 ? bar.open : bar.close,
      high: bar.high > 0 ? bar.high : bar.close,
      low: bar.low > 0 ? bar.low : bar.close,
      close: bar.close,
      barVolume: math.max(1, bar.intervalVolume),
    );
  }
  final Set<String> _hydratingTokens = {};

  static String _istDateOf(int epochMs) {
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    return '${ist.year}-${ist.month.toString().padLeft(2, '0')}-${ist.day.toString().padLeft(2, '0')}';
  }

  _TokenSessionState _stateFor(String token, int nowMs) {
    final today = _istDateOf(nowMs);
    final existing = _byToken[token];
    if (existing == null || existing.istDate != today) {
      final fresh = _TokenSessionState(today);
      _byToken[token] = fresh;
      return fresh;
    }
    return existing;
  }

  /// Ultra-light O(1) live tick ingestion (zero blocking / zero heavy math).
  void ingestTick(LiveWsTick tick) {
    if (tick.token.isEmpty || tick.ltp <= 0) return;
    final st = _stateFor(tick.token, tick.receivedAtMs);
    st.lastLtp = tick.ltp;
    if (tick.avgTradedPrice != null && tick.avgTradedPrice! > 0) {
      st.liveExchangeAtp = tick.avgTradedPrice;
    }

    final bucketMs = (tick.receivedAtMs ~/ 60000) * 60000;
    int volDelta = 0;
    if (tick.volume != null && tick.volume! > 0) {
      if (st.lastCumulativeVolume > 0 && tick.volume! >= st.lastCumulativeVolume) {
        volDelta = tick.volume! - st.lastCumulativeVolume;
      }
      st.lastCumulativeVolume = tick.volume!;
    }

    final bar = st.barsByBucket[bucketMs];
    if (bar == null) {
      st.barsByBucket[bucketMs] = SessionOptionBar(
        minuteBucketMs: bucketMs,
        open: tick.ltp,
        high: tick.ltp,
        low: tick.ltp,
        close: tick.ltp,
        barVolume: math.max(1, volDelta),
        exchangeAtp: st.liveExchangeAtp,
      );
    } else {
      if (tick.ltp > bar.high) bar.high = tick.ltp;
      if (tick.ltp < bar.low) bar.low = tick.ltp;
      bar.close = tick.ltp;
      bar.barVolume += volDelta;
      if (st.liveExchangeAtp != null) bar.exchangeAtp = st.liveExchangeAtp;
    }
  }

  /// Hydrates today's full session (09:15 IST -> now) 1m candles from Angel One Historical API.
  Future<void> hydrateSessionCandles({
    required String exchange,
    required String symbolToken,
    bool force = false,
  }) async {
    if (symbolToken.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final st = _stateFor(symbolToken, nowMs);
    if (!force &&
        st.barsByBucket.length >= 12 &&
        (nowMs - st.lastHydrateMs) < 90000) {
      return;
    }
    if (_hydratingTokens.contains(symbolToken)) return;
    _hydratingTokens.add(symbolToken);
    try {
      final rawCandles = await AngelSmartApiEngine.instance
          .fetchIntradayOptionCandles1m(
        exchange: exchange,
        symbolToken: symbolToken,
      );
      if (rawCandles.isEmpty) return;
      final s = _stateFor(symbolToken, nowMs);
      for (final row in rawCandles) {
        if (row.length < 6) continue;
        final ts = DateTime.tryParse(row[0].toString());
        if (ts == null) continue;
        final bucketMs = (ts.millisecondsSinceEpoch ~/ 60000) * 60000;
        final o = (row[1] as num?)?.toDouble() ?? 0.0;
        final h = (row[2] as num?)?.toDouble() ?? 0.0;
        final l = (row[3] as num?)?.toDouble() ?? 0.0;
        final c = (row[4] as num?)?.toDouble() ?? 0.0;
        final v = (row[5] as num?)?.toInt() ?? 0;
        if (c <= 0) continue;
        s.barsByBucket[bucketMs] = SessionOptionBar(
          minuteBucketMs: bucketMs,
          open: o > 0 ? o : c,
          high: h > 0 ? h : c,
          low: l > 0 ? l : c,
          close: c,
          barVolume: math.max(1, v),
        );
      }
      s.lastHydrateMs = nowMs;
    } catch (_err, _st) {
      AppErrorLogger.record('option_vwap_ema_engine', _err, _st);
    } finally {
      _hydratingTokens.remove(symbolToken);
    }
  }

  /// Seed candles directly (also used for deterministic unit tests).
  void seedSessionBarsForTest({
    required String token,
    required List<SessionOptionBar> bars,
    double? exchangeAtp,
  }) {
    if (bars.isEmpty) return;
    final st = _stateFor(token, bars.last.minuteBucketMs);
    st.barsByBucket.clear();
    for (final b in bars) {
      st.barsByBucket[b.minuteBucketMs] = b;
    }
    st.liveExchangeAtp = exchangeAtp;
    st.lastLtp = bars.last.close;
  }

  double? getLiveVwap(String token, {int? nowMs}) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final st = _byToken[token];
    if (st == null || st.istDate != _istDateOf(ts)) return null;
    if (st.liveExchangeAtp != null && st.liveExchangeAtp! > 0) {
      return st.liveExchangeAtp;
    }
    if (st.barsByBucket.isEmpty) return null;
    final snap = evaluate(token, ltp: st.lastLtp, nowMs: ts);
    return snap.hasData ? snap.sessionVwap : null;
  }

  OptionVwapEmaSnapshot evaluate(
    String token, {
    required double ltp,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final st = _byToken[token];
    if (st == null || st.istDate != _istDateOf(ts)) {
      return OptionVwapEmaSnapshot.empty;
    }
    final livePrice = ltp > 0 ? ltp : st.lastLtp;
    if (livePrice <= 0) return OptionVwapEmaSnapshot.empty;

    final sorted = st.barsByBucket.values.toList()
      ..sort((a, b) => a.minuteBucketMs.compareTo(b.minuteBucketMs));

    if (sorted.isEmpty) {
      if (st.liveExchangeAtp != null && st.liveExchangeAtp! > 0) {
        final v = st.liveExchangeAtp!;
        final above = livePrice > v;
        return OptionVwapEmaSnapshot(
          hasData: true,
          ltp: livePrice,
          sessionVwap: v,
          ema6: livePrice,
          ema9: livePrice,
          isAboveVwap: above,
          isEma6AboveVwap: above,
          isEma9AboveVwap: above,
          isFreshCrossover: false,
          isValidEntry: above,
          candleCount: 1,
          crossoverLabel: above ? 'ABOVE VWAP (SYNCING EMA)' : 'BELOW VWAP',
          summaryLine:
              '[${above ? "PASS" : "FAIL"}] VWAP ₹${v.toStringAsFixed(2)} • LTP ₹${livePrice.toStringAsFixed(2)} (Syncing 6/9 EMA candles)',
        );
      }
      return OptionVwapEmaSnapshot.empty;
    }

    return computeFromSessionBars(
      bars: sorted,
      liveLtp: livePrice,
      liveExchangeAtp: st.liveExchangeAtp,
    );
  }

  /// Pure session VWAP + 6 EMA + 9 EMA computation from chronological 1m session bars (09:15 IST -> now).
  static OptionVwapEmaSnapshot computeFromSessionBars({
    required List<SessionOptionBar> bars,
    required double liveLtp,
    double? liveExchangeAtp,
  }) {
    if (bars.isEmpty || liveLtp <= 0) return OptionVwapEmaSnapshot.empty;

    double cumPv = 0.0;
    double cumVol = 0.0;
    double ema6 = bars.first.close;
    double ema9 = bars.first.close;
    const double k6 = 2.0 / (6.0 + 1.0);
    const double k9 = 2.0 / (9.0 + 1.0);

    final vwapSeries = <double>[];
    final ema6Series = <double>[];
    final ema9Series = <double>[];

    for (int i = 0; i < bars.length; i++) {
      final b = bars[i];
      final closePrice = (i == bars.length - 1) ? liveLtp : b.close;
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

    final curVwap = vwapSeries.last;
    final curEma6 = ema6Series.last;
    final curEma9 = ema9Series.last;
    final isAboveVwap = liveLtp > curVwap;
    final isEma6Above = curEma6 > curVwap;
    final isEma9Above = curEma9 > curVwap;

    // Fresh crossover: 6 EMA or 9 EMA crossed above Session VWAP on current or immediately preceding bar
    bool freshCross6 = false;
    bool freshCross9 = false;
    if (vwapSeries.length >= 2) {
      final startCheck = math.max(1, vwapSeries.length - 2);
      for (int i = startCheck; i < vwapSeries.length; i++) {
        if (ema6Series[i - 1] <= vwapSeries[i - 1] &&
            ema6Series[i] > vwapSeries[i]) {
          freshCross6 = true;
        }
        if (ema9Series[i - 1] <= vwapSeries[i - 1] &&
            ema9Series[i] > vwapSeries[i]) {
          freshCross9 = true;
        }
      }
    }

    final isFreshCrossover = isAboveVwap && (freshCross6 || freshCross9);
    final isValidEntry = isAboveVwap && (isEma6Above || isEma9Above);

    final String label;
    if (isFreshCrossover) {
      final which = (freshCross6 && freshCross9)
          ? '6 & 9 EMA'
          : (freshCross6 ? '6 EMA' : '9 EMA');
      label = 'FRESH $which × VWAP CROSS';
    } else if (isValidEntry) {
      label = 'VALID: ABOVE VWAP + EMA';
    } else if (!isAboveVwap) {
      label = 'BLOCKED: BELOW VWAP';
    } else {
      label = 'WAIT: 6/9 EMA BELOW VWAP';
    }

    final tag = isValidEntry ? 'PASS' : 'FAIL';
    final summary =
        '[$tag] $label • LTP ₹${liveLtp.toStringAsFixed(2)} | VWAP ₹${curVwap.toStringAsFixed(2)} | 6EMA ₹${curEma6.toStringAsFixed(2)} | 9EMA ₹${curEma9.toStringAsFixed(2)}';

    return OptionVwapEmaSnapshot(
      hasData: true,
      ltp: liveLtp,
      sessionVwap: curVwap,
      ema6: curEma6,
      ema9: curEma9,
      isAboveVwap: isAboveVwap,
      isEma6AboveVwap: isEma6Above,
      isEma9AboveVwap: isEma9Above,
      isFreshCrossover: isFreshCrossover,
      isValidEntry: isValidEntry,
      candleCount: bars.length,
      crossoverLabel: label,
      summaryLine: summary,
    );
  }

  /// Returns chronological 09:15 IST -> now 1m session bars for [token], updating the live forming bar with [liveLtp].
  List<SessionOptionBar> getSessionBars(
    String token, {
    int? nowMs,
    double? liveLtp,
  }) {
    if (token.isEmpty) return const [];
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final st = _byToken[token];
    if (st == null || st.istDate != _istDateOf(ts) || st.barsByBucket.isEmpty) {
      return const [];
    }
    final sorted = st.barsByBucket.values.toList()
      ..sort((a, b) => a.minuteBucketMs.compareTo(b.minuteBucketMs));
    final copy = sorted
        .map((b) => SessionOptionBar(
              minuteBucketMs: b.minuteBucketMs,
              open: b.open,
              high: b.high,
              low: b.low,
              close: b.close,
              barVolume: b.barVolume,
              exchangeAtp: b.exchangeAtp,
            ))
        .toList();
    if (liveLtp != null && liveLtp > 0 && copy.isNotEmpty) {
      final last = copy.last;
      if (liveLtp > last.high) last.high = liveLtp;
      if (liveLtp < last.low) last.low = liveLtp;
      last.close = liveLtp;
    }
    return copy;
  }

  double? getLiveExchangeAtp(String token, {int? nowMs}) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final st = _byToken[token];
    if (st == null || st.istDate != _istDateOf(ts)) return null;
    return st.liveExchangeAtp;
  }

  /// Aggregates 1-minute option session bars into 1m, 3m, or 5m candles cleanly.
  static List<SessionOptionBar> aggregateBars(
    List<SessionOptionBar> bars1m,
    int timeframeMinutes,
  ) {
    if (bars1m.isEmpty) return const [];
    final tf = timeframeMinutes.clamp(1, 15).toInt();
    if (tf == 1) return bars1m;

    final stepMs = tf * 60000;
    final byBucket = <int, List<SessionOptionBar>>{};
    for (final b in bars1m) {
      final bucket = (b.minuteBucketMs ~/ stepMs) * stepMs;
      byBucket.putIfAbsent(bucket, () => <SessionOptionBar>[]).add(b);
    }
    final keys = byBucket.keys.toList()..sort();
    final out = <SessionOptionBar>[];
    for (final k in keys) {
      final grp = byBucket[k]!;
      double hi = grp.first.high;
      double lo = grp.first.low;
      int vol = 0;
      for (final g in grp) {
        if (g.high > hi) hi = g.high;
        if (g.low < lo) lo = g.low;
        vol += g.barVolume;
      }
      out.add(SessionOptionBar(
        minuteBucketMs: k,
        open: grp.first.open,
        high: hi,
        low: lo,
        close: grp.last.close,
        barVolume: math.max(1, vol),
        exchangeAtp: grp.last.exchangeAtp,
      ));
    }
    return out;
  }

  /// Computes per-bar Session VWAP, 6 EMA & 9 EMA series matching computeFromSessionBars 100%.
  static ({List<double> vwap, List<double> ema6, List<double> ema9}) computeOverlaySeries({
    required List<SessionOptionBar> bars,
    double? liveLtp,
    double? liveExchangeAtp,
  }) {
    if (bars.isEmpty) {
      return (vwap: const <double>[], ema6: const <double>[], ema9: const <double>[]);
    }
    double cumPv = 0.0;
    double cumVol = 0.0;
    double ema6 = bars.first.close;
    double ema9 = bars.first.close;
    const double k6 = 2.0 / (6.0 + 1.0);
    const double k9 = 2.0 / (9.0 + 1.0);

    final vwapSeries = <double>[];
    final ema6Series = <double>[];
    final ema9Series = <double>[];

    for (int i = 0; i < bars.length; i++) {
      final b = bars[i];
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
