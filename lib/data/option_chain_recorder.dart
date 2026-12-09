import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import 'angel_smartapi_engine.dart';
import 'angel_ws_streamer.dart';
import 'forever_db.dart';
import 'instrument_master_service.dart';
import '../engine/monthly_institutional_tracker.dart';
import '../engine/pre_spike_institutional_engine.dart';

typedef RecorderJson = Map<String, dynamic>;

class OptionGreeksSnapshot {
  final double? iv;
  final double delta;
  final double gamma;
  final double theta;
  final double vega;

  const OptionGreeksSnapshot({
    required this.iv,
    required this.delta,
    required this.gamma,
    required this.theta,
    required this.vega,
  });
}

class OptionCandleDeltaRecord {
  final int minuteBucketMs;
  final String istDate;
  final String indexName;
  final String expiry;
  final int strike;
  final String optionType; // 'CE' | 'PE'
  final String contractId;
  final int lotSize;
  final double openPrem;
  final double highPrem;
  final double lowPrem;
  final double closePrem;
  final double premiumDelta;
  final double premiumDeltaPct;
  final double? greekDelta;
  final double? gamma;
  final double? theta;
  final double? vega;
  final double? iv;
  final int oiLots;
  final int oiDelta;
  final int volume;
  final int volumeDelta;
  final double? bidAskImbalance;
  final double spotClose;
  final double? futuresClose;
  final String source;

  const OptionCandleDeltaRecord({
    required this.minuteBucketMs,
    required this.istDate,
    required this.indexName,
    required this.expiry,
    required this.strike,
    required this.optionType,
    required this.contractId,
    required this.lotSize,
    required this.openPrem,
    required this.highPrem,
    required this.lowPrem,
    required this.closePrem,
    required this.premiumDelta,
    required this.premiumDeltaPct,
    required this.greekDelta,
    required this.gamma,
    required this.theta,
    required this.vega,
    required this.iv,
    required this.oiLots,
    required this.oiDelta,
    required this.volume,
    required this.volumeDelta,
    required this.bidAskImbalance,
    required this.spotClose,
    required this.futuresClose,
    required this.source,
  });

  RecorderJson toDbMap() => {
        'minute_bucket_ms': minuteBucketMs,
        'ist_date': istDate,
        'index_name': indexName,
        'expiry': expiry,
        'strike': strike,
        'option_type': optionType,
        'contract_id': contractId,
        'lot_size': lotSize,
        'open_prem': openPrem,
        'high_prem': highPrem,
        'low_prem': lowPrem,
        'close_prem': closePrem,
        'premium_delta': premiumDelta,
        'premium_delta_pct': premiumDeltaPct,
        'greek_delta': greekDelta,
        'gamma': gamma,
        'theta': theta,
        'vega': vega,
        'iv': iv,
        'oi_lots': oiLots,
        'oi_delta': oiDelta,
        'volume': volume,
        'volume_delta': volumeDelta,
        'bid_ask_imbalance': bidAskImbalance,
        'spot_close': spotClose,
        'futures_close': futuresClose,
        'source': source,
      };
}

class _LiveStrikeCandleState {
  final int minuteBucketMs;
  final ResolvedContract contract;
  double openPrem;
  double highPrem;
  double lowPrem;
  double closePrem;
  final int startOiLots;
  int lastOiLots;
  final int startVolume;
  int lastVolume;
  double? lastImbalance;
  double spotClose;
  double? futuresClose;

  _LiveStrikeCandleState({
    required this.minuteBucketMs,
    required this.contract,
    required double firstPrem,
    required int firstOiLots,
    required int firstVolume,
    required this.lastImbalance,
    required this.spotClose,
    required this.futuresClose,
  })  : openPrem = firstPrem,
        highPrem = firstPrem,
        lowPrem = firstPrem,
        closePrem = firstPrem,
        startOiLots = firstOiLots,
        lastOiLots = firstOiLots,
        startVolume = firstVolume,
        lastVolume = firstVolume;

  void update({
    required double prem,
    required int oiLots,
    required int volume,
    required double? imbalance,
    required double spot,
    required double? futures,
  }) {
    if (prem > highPrem) highPrem = prem;
    if (prem < lowPrem) lowPrem = prem;
    closePrem = prem;
    if (oiLots > 0) lastOiLots = oiLots;
    if (volume > 0) lastVolume = volume;
    if (imbalance != null) lastImbalance = imbalance;
    if (spot > 0) spotClose = spot;
    if (futures != null && futures > 0) futuresClose = futures;
  }

  OptionCandleDeltaRecord finalize() {
    final pDelta = closePrem - openPrem;
    final pDeltaPct = openPrem > 0 ? (pDelta / openPrem) * 100.0 : 0.0;
    final greeks = OptionChainRecorder.computeOptionGreeks(
      spot: spotClose,
      strike: contract.strike.toDouble(),
      optionPrice: closePrem,
      expiryIso: contract.expiryIso,
      isCall: contract.optionType == OptionType.ce,
      nowMs: minuteBucketMs + 60000,
    );
    return OptionCandleDeltaRecord(
      minuteBucketMs: minuteBucketMs,
      istDate: OptionChainRecorder.formatIstDate(minuteBucketMs),
      indexName: contract.index.label,
      expiry: contract.expiryIso,
      strike: contract.strike,
      optionType: contract.optionType == OptionType.ce ? 'CE' : 'PE',
      contractId: contract.securityId,
      lotSize: contract.lotSize,
      openPrem: double.parse(openPrem.toStringAsFixed(2)),
      highPrem: double.parse(highPrem.toStringAsFixed(2)),
      lowPrem: double.parse(lowPrem.toStringAsFixed(2)),
      closePrem: double.parse(closePrem.toStringAsFixed(2)),
      premiumDelta: double.parse(pDelta.toStringAsFixed(2)),
      premiumDeltaPct: double.parse(pDeltaPct.toStringAsFixed(3)),
      greekDelta: greeks?.delta,
      gamma: greeks?.gamma,
      theta: greeks?.theta,
      vega: greeks?.vega,
      iv: greeks?.iv,
      oiLots: lastOiLots,
      oiDelta: lastOiLots - startOiLots,
      volume: lastVolume,
      volumeDelta: math.max(0, lastVolume - startVolume),
      bidAskImbalance: lastImbalance,
      spotClose: spotClose,
      futuresClose: futuresClose,
      source: 'WS_CANDLE_DELTA',
    );
  }
}

class RecordedChainRow {
  final int timestampMs;
  final String istDate;
  final String indexName;
  final String expiry;
  final int strike;
  final String optionType; // 'CE' | 'PE'
  final String contractId;
  final int lotSize;
  final double? bid;
  final double? ask;
  final double lastPrice;
  final int oiLots;
  final int volume;
  final double? iv;
  final double? delta;
  final double spot;
  final double? futures;
  final int quoteTimestampMs;
  final String source;

  const RecordedChainRow({
    required this.timestampMs,
    required this.istDate,
    required this.indexName,
    required this.expiry,
    required this.strike,
    required this.optionType,
    required this.contractId,
    required this.lotSize,
    required this.bid,
    required this.ask,
    required this.lastPrice,
    required this.oiLots,
    required this.volume,
    required this.iv,
    this.delta,
    required this.spot,
    required this.futures,
    required this.quoteTimestampMs,
    required this.source,
  });

  RecorderJson toDbMap() => {
        'timestamp_ms': timestampMs,
        'ist_date': istDate,
        'index_name': indexName,
        'expiry': expiry,
        'strike': strike,
        'option_type': optionType,
        'contract_id': contractId,
        'lot_size': lotSize,
        'bid': bid,
        'ask': ask,
        'last_price': lastPrice,
        'oi_lots': oiLots,
        'volume': volume,
        'iv': iv,
        'spot': spot,
        'futures': futures,
        'quote_timestamp_ms': quoteTimestampMs,
        'source': source,
      };

  RecorderJson toJsonlMap() => {
        ...toDbMap(),
        'delta': delta,
      };

  static RecordedChainRow fromMap(RecorderJson m) {
    double? toD(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v');
    int toI(dynamic v) => v is num ? v.toInt() : (int.tryParse('$v') ?? 0);
    return RecordedChainRow(
      timestampMs: toI(m['timestamp_ms']),
      istDate: (m['ist_date'] ?? '').toString(),
      indexName: (m['index_name'] ?? '').toString(),
      expiry: (m['expiry'] ?? '').toString(),
      strike: toI(m['strike']),
      optionType: (m['option_type'] ?? 'CE').toString().toUpperCase(),
      contractId: (m['contract_id'] ?? '').toString(),
      lotSize: toI(m['lot_size']),
      bid: m['bid'] == null ? null : toD(m['bid']),
      ask: m['ask'] == null ? null : toD(m['ask']),
      lastPrice: toD(m['last_price']) ?? 0.0,
      oiLots: toI(m['oi_lots']),
      volume: toI(m['volume']),
      iv: m['iv'] == null ? null : toD(m['iv']),
      delta: m['delta'] == null ? null : toD(m['delta']),
      spot: toD(m['spot']) ?? 0.0,
      futures: m['futures'] == null ? null : toD(m['futures']),
      quoteTimestampMs: toI(m['quote_timestamp_ms']),
      source: (m['source'] ?? 'WS_RECORDER').toString(),
    );
  }
}

class RecordedChainFrame {
  final int timestampMs;
  final String istDate;
  final String indexName;
  final String expiry;
  final double spot;
  final double? futures;
  final List<StrikeRowSnapshot> rows;

  const RecordedChainFrame({
    required this.timestampMs,
    required this.istDate,
    required this.indexName,
    required this.expiry,
    required this.spot,
    required this.futures,
    required this.rows,
  });
}

class ChainRecorderStats {
  final int recordedDays;
  final int totalSnapshots;
  final int candleDeltaCount;
  final int subscribedTokens;
  final int intervalMinutes;
  final int lastCaptureMs;
  final String exportDir;
  final String statusNote;

  const ChainRecorderStats({
    required this.recordedDays,
    required this.totalSnapshots,
    required this.candleDeltaCount,
    required this.subscribedTokens,
    required this.intervalMinutes,
    required this.lastCaptureMs,
    required this.exportDir,
    required this.statusNote,
  });
}

/// Full-chain WebSocket recorder + per-candle Premium/Greek Delta store for ALL 4 indices (ML-ready).
class OptionChainRecorder {
  static final OptionChainRecorder instance = OptionChainRecorder._();
  OptionChainRecorder._();

  /// Keep ALL 4 indices intact: NIFTY 50, BANK NIFTY, FINNIFTY, SENSEX
  static List<UnderlyingIndex> get scopedIndices => UnderlyingIndex.values;

  static const int halfWindowStrikes = 8;
  static const int maxExpiriesPerIndex = 3;
  static const int maxTokensPerConnection = 950;
  static const String _kIntervalPrefsKey =
      'sadhu_chain_recorder_interval_min_v1';

  final Map<String, ResolvedContract> _trackedOptionsByToken = {};
  final Map<String, ResolvedFutureContract> _trackedFuturesByToken = {};
  final Map<UnderlyingIndex, String> _futureTokenByIndex = {};
  final Map<String, LiveWsTick> _latestTicksByToken = {};
  final Map<UnderlyingIndex, double> _latestSpots = {};
  final Map<UnderlyingIndex, int> _latestSpotTsMs = {};
  final Map<String, _LiveStrikeCandleState> _activeCandlesByToken = {};
  final List<OptionCandleDeltaRecord> _pendingCompletedCandles = [];

  final ValueNotifier<int> lastCaptureMsNotifier = ValueNotifier<int>(0);

  Timer? _snapshotTimer;
  Timer? _candleFlushTimer;
  bool _isPaused = false;
  bool _isCapturing = false;
  bool _isFlushingCandles = false;
  int intervalMinutes = 1;
  int lastSubscribedTokenCount = 0;
  String lastStatusNote = 'Idle (All 4 indices ready)';

  Future<void> initializeAndStart() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getInt(_kIntervalPrefsKey) ?? 1;
      intervalMinutes = saved.clamp(1, 5);
    } catch (_err, _st) {
      AppErrorLogger.record('option_chain_recorder', _err, _st);
    }
    _isPaused = false;
    _restartTimer();
  }

  Future<void> setIntervalMinutes(int minutes) async {
    intervalMinutes = minutes.clamp(1, 5);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kIntervalPrefsKey, intervalMinutes);
    } catch (_err, _st) {
      AppErrorLogger.record('option_chain_recorder', _err, _st);
    }
    if (!_isPaused) _restartTimer();
  }

  void _restartTimer() {
    _snapshotTimer?.cancel();
    _snapshotTimer = Timer.periodic(
      Duration(minutes: intervalMinutes),
      (_) => unawaited(captureSnapshotNow(ignoreMarketHours: false)),
    );
    _candleFlushTimer?.cancel();
    _candleFlushTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => unawaited(flushCompletedCandles()),
    );
  }

  void pause() {
    _isPaused = true;
    _snapshotTimer?.cancel();
    _snapshotTimer = null;
    _candleFlushTimer?.cancel();
    _candleFlushTimer = null;
  }

  void resume() {
    if (!_isPaused) return;
    _isPaused = false;
    _restartTimer();
  }

  void disposeRecorder() {
    _isPaused = true;
    _snapshotTimer?.cancel();
    _snapshotTimer = null;
    _candleFlushTimer?.cancel();
    _candleFlushTimer = null;
  }

  static String formatIstDate(int epochMs) {
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    final mm = ist.month.toString().padLeft(2, '0');
    final dd = ist.day.toString().padLeft(2, '0');
    return '${ist.year}-$mm-$dd';
  }

  static bool isMarketHoursIst([int? epochMs]) {
    final ms = epochMs ?? DateTime.now().millisecondsSinceEpoch;
    final ist = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    if (ist.weekday == DateTime.saturday || ist.weekday == DateTime.sunday) {
      return false;
    }
    final mins = ist.hour * 60 + ist.minute;
    return mins >= (9 * 60 + 15) && mins <= (15 * 60 + 30);
  }

  /// Registers every strike displayed on the active chain so ALL visible strikes record 1m candle deltas.
  void registerDisplayedContracts({
    required UnderlyingIndex index,
    required String expiryIso,
    required List<StrikeRowSnapshot> rows,
  }) {
    if (expiryIso.isEmpty || rows.isEmpty) return;
    final master = InstrumentMasterService.instance;
    for (final r in rows) {
      if (r.ceSecurityId.isNotEmpty) {
        final c = master.resolveOptionContract(
              index: index,
              expiryIso: expiryIso,
              strike: r.strike,
              optionType: OptionType.ce,
            ) ??
            ResolvedContract(
              securityId: r.ceSecurityId,
              tradingSymbol: r.ceTradingSymbol,
              index: index,
              expiryIso: expiryIso,
              strike: r.strike,
              optionType: OptionType.ce,
              lotSize: r.lotSize,
              exchangeSegment:
                  index == UnderlyingIndex.sensex ? 'BFO' : 'NFO',
            );
        _trackedOptionsByToken[r.ceSecurityId] = c;
      }
      if (r.peSecurityId.isNotEmpty) {
        final p = master.resolveOptionContract(
              index: index,
              expiryIso: expiryIso,
              strike: r.strike,
              optionType: OptionType.pe,
            ) ??
            ResolvedContract(
              securityId: r.peSecurityId,
              tradingSymbol: r.peTradingSymbol,
              index: index,
              expiryIso: expiryIso,
              strike: r.strike,
              optionType: OptionType.pe,
              lotSize: r.lotSize,
              exchangeSegment:
                  index == UnderlyingIndex.sensex ? 'BFO' : 'NFO',
            );
        _trackedOptionsByToken[r.peSecurityId] = p;
      }
    }
  }

  /// Builds ALL 4 indices ATM +/- 8 x 3 expiries + near-month futures subscription map under 1,000-token cap.
  Map<int, List<String>> buildSubscriptionTokensByExchange({
    required Map<UnderlyingIndex, double> spotPrices,
    int reservedTokens = 10,
  }) {
    final master = InstrumentMasterService.instance;
    if (!master.isLoaded) return const {};

    final nextOptions = <String, ResolvedContract>{};
    final nextFutures = <String, ResolvedFutureContract>{};
    final nextFutByIdx = <UnderlyingIndex, String>{};
    final byExch = <int, List<String>>{
      AngelWsStreamer.exchNseFo: <String>[],
      AngelWsStreamer.exchBseFo: <String>[],
    };

    int budgetRemaining = (maxTokensPerConnection - reservedTokens)
        .clamp(0, maxTokensPerConnection);

    for (final idx in scopedIndices) {
      final spot = spotPrices[idx] ?? _latestSpots[idx] ?? 0.0;
      if (spot > 0) _latestSpots[idx] = spot;
      final exchType = idx == UnderlyingIndex.sensex
          ? AngelWsStreamer.exchBseFo
          : AngelWsStreamer.exchNseFo;

      final fut = master.getNearestFutureForIndex(idx);
      if (fut != null && budgetRemaining > 0) {
        nextFutures[fut.securityId] = fut;
        nextFutByIdx[idx] = fut.securityId;
        byExch[exchType]!.add(fut.securityId);
        budgetRemaining--;
      }

      if (spot <= 0) continue;
      final allExps = master.getExpiriesForIndex(idx);
      final expiries = allExps.take(maxExpiriesPerIndex).toList();
      final monthlyExp =
          MonthlyInstitutionalTrackerEngine.resolveCurrentMonthlyExpiry(allExps);
      if (monthlyExp != null && !expiries.contains(monthlyExp)) {
        if (expiries.length >= maxExpiriesPerIndex) {
          expiries[expiries.length - 1] = monthlyExp;
        } else {
          expiries.add(monthlyExp);
        }
      }
      for (final exp in expiries) {
        final contracts = master.getWindowContracts(
          index: idx,
          expiryIso: exp,
          spot: spot,
          halfWindowStrikes: halfWindowStrikes,
        );
        for (final c in contracts) {
          if (budgetRemaining <= 0) break;
          if (!nextOptions.containsKey(c.securityId)) {
            nextOptions[c.securityId] = c;
            byExch[exchType]!.add(c.securityId);
            budgetRemaining--;
          }
        }
      }
    }

    _trackedOptionsByToken.addAll(nextOptions);
    _trackedFuturesByToken
      ..clear()
      ..addAll(nextFutures);
    _futureTokenByIndex
      ..clear()
      ..addAll(nextFutByIdx);

    lastSubscribedTokenCount = nextOptions.length + nextFutures.length;
    return byExch;
  }

  void updateSpotPrice(UnderlyingIndex index, double spot, int timestampMs) {
    if (spot <= 0) return;
    _latestSpots[index] = spot;
    _latestSpotTsMs[index] = timestampMs;
  }

  void ingestTick(LiveWsTick tick) {
    if (tick.token.isEmpty || tick.ltp <= 0) return;
    _latestTicksByToken[tick.token] = tick;

    for (final idx in scopedIndices) {
      if (tick.token == AngelSmartApiEngine.spotTokenForIndex(idx)) {
        _latestSpots[idx] = tick.ltp;
        _latestSpotTsMs[idx] = tick.receivedAtMs;
        return;
      }
    }

    // Aggregate per-strike 1-minute candle (OHLC + premium delta + Greek delta + OI/volume delta)
    final contract = _trackedOptionsByToken[tick.token];
    if (contract == null) return;
    final spot = _latestSpots[contract.index] ?? 0.0;
    if (spot <= 0) return;

    final bucketMs = (tick.receivedAtMs ~/ 60000) * 60000;
    final oiLots = tick.openInterestRaw != null
        ? AngelSmartApiEngine.normalizeAngelOiToLots(
            tick.openInterestRaw!, contract.lotSize)
        : 0;
    final vol = tick.volume ?? 0;
    final totDepth = tick.best5BidQty + tick.best5AskQty;
    final imb = totDepth > 0
        ? (tick.best5BidQty - tick.best5AskQty) / totDepth.toDouble()
        : null;
    final futTok = _futureTokenByIndex[contract.index];
    final futPrice =
        futTok != null ? _latestTicksByToken[futTok]?.ltp : null;

    final existing = _activeCandlesByToken[tick.token];
    if (existing != null && existing.minuteBucketMs != bucketMs) {
      _pendingCompletedCandles.add(existing.finalize());
      _activeCandlesByToken[tick.token] = _LiveStrikeCandleState(
        minuteBucketMs: bucketMs,
        contract: contract,
        firstPrem: tick.ltp,
        firstOiLots: oiLots,
        firstVolume: vol,
        lastImbalance: imb,
        spotClose: spot,
        futuresClose: futPrice,
      );
    } else if (existing == null) {
      _activeCandlesByToken[tick.token] = _LiveStrikeCandleState(
        minuteBucketMs: bucketMs,
        contract: contract,
        firstPrem: tick.ltp,
        firstOiLots: oiLots,
        firstVolume: vol,
        lastImbalance: imb,
        spotClose: spot,
        futuresClose: futPrice,
      );
    } else {
      existing.update(
        prem: tick.ltp,
        oiLots: oiLots,
        volume: vol,
        imbalance: imb,
        spot: spot,
        futures: futPrice,
      );
    }
  }

  /// Flushes closed 1-minute strike delta candles to SQLite + daily JSONL for ML training.
  Future<int> flushCompletedCandles({bool includeOpenCandles = false}) async {
    if (_isFlushingCandles) return 0;
    final nowBucketMs = (DateTime.now().millisecondsSinceEpoch ~/ 60000) * 60000;

    final toFlush = <OptionCandleDeltaRecord>[];
    if (_pendingCompletedCandles.isNotEmpty) {
      toFlush.addAll(_pendingCompletedCandles);
      _pendingCompletedCandles.clear();
    }

    final expiredKeys = <String>[];
    _activeCandlesByToken.forEach((tok, state) {
      if (includeOpenCandles || state.minuteBucketMs < nowBucketMs) {
        toFlush.add(state.finalize());
        if (!includeOpenCandles) expiredKeys.add(tok);
      }
    });
    for (final k in expiredKeys) {
      _activeCandlesByToken.remove(k);
    }

    if (toFlush.isEmpty) return 0;
    _isFlushingCandles = true;
    try {
      final inserted = await ForeverDatabase.instance.insertOptionCandleDeltas(
        toFlush.map((e) => e.toDbMap()).toList(),
      );
      await _appendDailyCandleJsonl(toFlush);
      unawaited(PreSpikeInstitutionalEngine.instance.ingestClosedOptionCandles(toFlush));
      return inserted;
    } catch (_err, _st) {
      AppErrorLogger.record('option_chain_recorder', _err, _st);
      return 0;
    } finally {
      _isFlushingCandles = false;
    }
  }

  Future<int> captureSnapshotNow({
    bool ignoreMarketHours = true,
    Map<UnderlyingIndex, List<StrikeRowSnapshot>>? fallbackActiveChains,
    Map<UnderlyingIndex, String>? fallbackExpiries,
    Map<UnderlyingIndex, double>? fallbackSpots,
  }) async {
    if (_isCapturing) return 0;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!ignoreMarketHours && !isMarketHoursIst(nowMs)) {
      return 0;
    }

    _isCapturing = true;
    try {
      final istDate = formatIstDate(nowMs);
      final minuteBucketMs = (nowMs ~/ 60000) * 60000;
      final captured = <RecordedChainRow>[];
      final fallbackCandles = <OptionCandleDeltaRecord>[];
      final seenKeys = <String>{};

      // 1. Capture all live WebSocket-tracked contracts across ALL 4 indices
      for (final c in _trackedOptionsByToken.values) {
        final tick = _latestTicksByToken[c.securityId];
        if (tick == null || tick.ltp <= 0) continue;
        final spot =
            _latestSpots[c.index] ?? fallbackSpots?[c.index] ?? 0.0;
        if (spot <= 0) continue;

        final futTok = _futureTokenByIndex[c.index];
        final futPrice =
            futTok != null ? _latestTicksByToken[futTok]?.ltp : null;
        final oiLots = tick.openInterestRaw != null
            ? AngelSmartApiEngine.normalizeAngelOiToLots(
                tick.openInterestRaw!, c.lotSize)
            : 0;
        final optTypeStr = c.optionType == OptionType.ce ? 'CE' : 'PE';
        final greeks = computeOptionGreeks(
          spot: spot,
          strike: c.strike.toDouble(),
          optionPrice: tick.ltp,
          expiryIso: c.expiryIso,
          isCall: c.optionType == OptionType.ce,
          nowMs: nowMs,
        );
        final key = '${c.index.label}|${c.expiryIso}|${c.strike}|$optTypeStr';
        seenKeys.add(key);

        captured.add(RecordedChainRow(
          timestampMs: nowMs,
          istDate: istDate,
          indexName: c.index.label,
          expiry: c.expiryIso,
          strike: c.strike,
          optionType: optTypeStr,
          contractId: c.securityId,
          lotSize: c.lotSize,
          bid: tick.bestBid,
          ask: tick.bestAsk,
          lastPrice: tick.ltp,
          oiLots: oiLots,
          volume: tick.volume ?? 0,
          iv: greeks?.iv,
          delta: greeks?.delta,
          spot: spot,
          futures: futPrice,
          quoteTimestampMs: tick.receivedAtMs,
          source: 'WS_RECORDER',
        ));
      }

      // 2. Capture ALL displayed strikes on active option chains across all 4 indices
      if (fallbackActiveChains != null) {
        for (final idx in scopedIndices) {
          final rows = fallbackActiveChains[idx] ?? const [];
          final exp = fallbackExpiries?[idx] ?? '';
          final spot = _latestSpots[idx] ?? fallbackSpots?[idx] ?? 0.0;
          if (rows.isEmpty || exp.isEmpty || spot <= 0) continue;
          final futTok = _futureTokenByIndex[idx];
          final futPrice =
              futTok != null ? _latestTicksByToken[futTok]?.ltp : null;

          for (final r in rows) {
            final ceKey = '${idx.label}|$exp|${r.strike}|CE';
            if (!seenKeys.contains(ceKey) && r.ceLtp > 0) {
              seenKeys.add(ceKey);
              final g = computeOptionGreeks(
                spot: spot,
                strike: r.strike.toDouble(),
                optionPrice: r.ceLtp,
                expiryIso: exp,
                isCall: true,
                nowMs: nowMs,
              );
              final deltaVal = r.ceDelta != 0 ? r.ceDelta : g?.delta;
              captured.add(RecordedChainRow(
                timestampMs: nowMs,
                istDate: istDate,
                indexName: idx.label,
                expiry: exp,
                strike: r.strike,
                optionType: 'CE',
                contractId: r.ceSecurityId,
                lotSize: r.lotSize,
                bid: r.ceBid,
                ask: r.ceAsk,
                lastPrice: r.ceLtp,
                oiLots: r.ceOi,
                volume: r.ceVolume,
                iv: r.ceIv ?? g?.iv,
                delta: deltaVal,
                spot: spot,
                futures: futPrice,
                quoteTimestampMs: r.receivedAtMs,
                source: r.source,
              ));
              fallbackCandles.add(OptionCandleDeltaRecord(
                minuteBucketMs: minuteBucketMs,
                istDate: istDate,
                indexName: idx.label,
                expiry: exp,
                strike: r.strike,
                optionType: 'CE',
                contractId: r.ceSecurityId,
                lotSize: r.lotSize,
                openPrem: r.ceLtp,
                highPrem: r.ceLtp,
                lowPrem: r.ceLtp,
                closePrem: r.ceLtp,
                premiumDelta: 0.0,
                premiumDeltaPct: 0.0,
                greekDelta: deltaVal,
                gamma: r.ceGamma != 0 ? r.ceGamma : g?.gamma,
                theta: r.ceTheta != 0 ? r.ceTheta : g?.theta,
                vega: r.ceVega != 0 ? r.ceVega : g?.vega,
                iv: r.ceIv ?? g?.iv,
                oiLots: r.ceOi,
                oiDelta: r.ceOiChange5m ?? 0,
                volume: r.ceVolume,
                volumeDelta: 0,
                bidAskImbalance: r.ceImbalance,
                spotClose: spot,
                futuresClose: futPrice,
                source: 'CHAIN_SNAPSHOT',
              ));
            }

            final peKey = '${idx.label}|$exp|${r.strike}|PE';
            if (!seenKeys.contains(peKey) && r.peLtp > 0) {
              seenKeys.add(peKey);
              final g = computeOptionGreeks(
                spot: spot,
                strike: r.strike.toDouble(),
                optionPrice: r.peLtp,
                expiryIso: exp,
                isCall: false,
                nowMs: nowMs,
              );
              final deltaVal = r.peDelta != 0 ? r.peDelta : g?.delta;
              captured.add(RecordedChainRow(
                timestampMs: nowMs,
                istDate: istDate,
                indexName: idx.label,
                expiry: exp,
                strike: r.strike,
                optionType: 'PE',
                contractId: r.peSecurityId,
                lotSize: r.lotSize,
                bid: r.peBid,
                ask: r.peAsk,
                lastPrice: r.peLtp,
                oiLots: r.peOi,
                volume: r.peVolume,
                iv: r.peIv ?? g?.iv,
                delta: deltaVal,
                spot: spot,
                futures: futPrice,
                quoteTimestampMs: r.receivedAtMs,
                source: r.source,
              ));
              fallbackCandles.add(OptionCandleDeltaRecord(
                minuteBucketMs: minuteBucketMs,
                istDate: istDate,
                indexName: idx.label,
                expiry: exp,
                strike: r.strike,
                optionType: 'PE',
                contractId: r.peSecurityId,
                lotSize: r.lotSize,
                openPrem: r.peLtp,
                highPrem: r.peLtp,
                lowPrem: r.peLtp,
                closePrem: r.peLtp,
                premiumDelta: 0.0,
                premiumDeltaPct: 0.0,
                greekDelta: deltaVal,
                gamma: r.peGamma != 0 ? r.peGamma : g?.gamma,
                theta: r.peTheta != 0 ? r.peTheta : g?.theta,
                vega: r.peVega != 0 ? r.peVega : g?.vega,
                iv: r.peIv ?? g?.iv,
                oiLots: r.peOi,
                oiDelta: r.peOiChange5m ?? 0,
                volume: r.peVolume,
                volumeDelta: 0,
                bidAskImbalance: r.peImbalance,
                spotClose: spot,
                futuresClose: futPrice,
                source: 'CHAIN_SNAPSHOT',
              ));
            }
          }
        }
      }

      final flushedWsCandles =
          await flushCompletedCandles(includeOpenCandles: ignoreMarketHours);
      if (fallbackCandles.isNotEmpty) {
        await ForeverDatabase.instance
            .insertOptionCandleDeltas(fallbackCandles.map((e) => e.toDbMap()).toList());
        await _appendDailyCandleJsonl(fallbackCandles);
      }

      if (captured.isEmpty) {
        lastStatusNote = 'No live quotes available across indices yet.';
        return 0;
      }

      final inserted = await ForeverDatabase.instance.insertRecordedChainSnapshots(
        captured.map((e) => e.toDbMap()).toList(),
      );
      await _appendDailyJsonl(istDate, captured);

      lastCaptureMsNotifier.value = nowMs;
      lastStatusNote =
          'Saved $inserted contracts + ${flushedWsCandles + fallbackCandles.length} ML delta candles ($istDate).';
      return inserted;
    } catch (_err, _st) {
      AppErrorLogger.record('option_chain_recorder', _err, _st);
      lastStatusNote = 'Snapshot error logged.';
      return 0;
    } finally {
      _isCapturing = false;
    }
  }

  Future<Directory> _exportDirectory() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'sadhu_recorded_chains'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<void> _appendDailyJsonl(
      String istDate, List<RecordedChainRow> rows) async {
    try {
      final dir = await _exportDirectory();
      final file = File(p.join(dir.path, 'chain_$istDate.jsonl'));
      final buf = StringBuffer();
      for (final r in rows) {
        buf.writeln(encodeRecordJsonl(r));
      }
      await file.writeAsString(buf.toString(), mode: FileMode.append);
    } catch (_err, _st) {
      AppErrorLogger.record('option_chain_recorder', _err, _st);
    }
  }

  Future<void> _appendDailyCandleJsonl(
      List<OptionCandleDeltaRecord> candles) async {
    if (candles.isEmpty) return;
    try {
      final dir = await _exportDirectory();
      final byDate = <String, StringBuffer>{};
      for (final c in candles) {
        byDate
            .putIfAbsent(c.istDate, () => StringBuffer())
            .writeln(jsonEncode(c.toDbMap()));
      }
      for (final entry in byDate.entries) {
        final file = File(p.join(dir.path, 'candles_${entry.key}.jsonl'));
        await file.writeAsString(entry.value.toString(), mode: FileMode.append);
      }
    } catch (_err, _st) {
      AppErrorLogger.record('option_chain_recorder', _err, _st);
    }
  }

  static String encodeRecordJsonl(RecordedChainRow row) =>
      jsonEncode(row.toJsonlMap());

  static RecordedChainRow? decodeRecordJsonl(String line) {
    final clean = line.trim();
    if (clean.isEmpty) return null;
    try {
      final map = jsonDecode(clean);
      if (map is RecorderJson) {
        return RecordedChainRow.fromMap(map);
      }
    } catch (_err, _st) {
      AppErrorLogger.record('option_chain_recorder', _err, _st);
    }
    return null;
  }

  Future<ChainRecorderStats> getStats() async {
    final dates = await ForeverDatabase.instance.getRecordedChainDates();
    final total = await ForeverDatabase.instance.getRecordedChainSnapshotCount();
    final candleDeltas =
        await ForeverDatabase.instance.getOptionCandleDeltaCount();
    String dirPath = '';
    try {
      dirPath = (await _exportDirectory()).path;
    } catch (_err, _st) {
      AppErrorLogger.record('option_chain_recorder', _err, _st);
    }
    return ChainRecorderStats(
      recordedDays: dates.length,
      totalSnapshots: total,
      candleDeltaCount: candleDeltas,
      subscribedTokens: lastSubscribedTokenCount,
      intervalMinutes: intervalMinutes,
      lastCaptureMs: lastCaptureMsNotifier.value,
      exportDir: dirPath,
      statusNote: lastStatusNote,
    );
  }

  Future<List<String>> listRecordedDates({UnderlyingIndex? index}) async {
    return ForeverDatabase.instance
        .getRecordedChainDates(indexName: index?.label);
  }

  Future<List<RecordedChainFrame>> loadReplayFrames({
    required UnderlyingIndex index,
    required String istDate,
    String? expiryIso,
  }) async {
    final rawRows = await ForeverDatabase.instance.loadRecordedChainRows(
      indexName: index.label,
      istDate: istDate,
      expiry: expiryIso,
    );
    final parsed = rawRows.map(RecordedChainRow.fromMap).toList();
    return buildReplayFramesFromRows(parsed);
  }

  static List<RecordedChainFrame> buildReplayFramesFromRows(
      List<RecordedChainRow> rows) {
    if (rows.isEmpty) return const [];
    final grouped = <String, List<RecordedChainRow>>{};
    for (final r in rows) {
      final key = '${r.timestampMs}|${r.indexName}|${r.expiry}';
      grouped.putIfAbsent(key, () => <RecordedChainRow>[]).add(r);
    }

    final frames = <RecordedChainFrame>[];
    grouped.forEach((_, list) {
      list.sort((a, b) => a.strike.compareTo(b.strike));
      final first = list.first;
      final byStrike = <int, Map<String, RecordedChainRow>>{};
      for (final item in list) {
        byStrike.putIfAbsent(item.strike, () => {})[item.optionType] = item;
      }

      final sortedStrikes = byStrike.keys.toList()..sort();
      int atmStrike = sortedStrikes.first;
      double bestDist = (atmStrike - first.spot).abs();
      for (final st in sortedStrikes) {
        final d = (st - first.spot).abs();
        if (d < bestDist) {
          bestDist = d;
          atmStrike = st;
        }
      }
      final atmIdx = sortedStrikes.indexOf(atmStrike);

      final snapshots = <StrikeRowSnapshot>[];
      for (int i = 0; i < sortedStrikes.length; i++) {
        final st = sortedStrikes[i];
        final ce = byStrike[st]!['CE'];
        final pe = byStrike[st]!['PE'];
        final lot = ce?.lotSize ?? pe?.lotSize ?? 0;
        final ts = math.max(
          ce?.quoteTimestampMs ?? first.timestampMs,
          pe?.quoteTimestampMs ?? first.timestampMs,
        );
        final ceG = (ce != null && ce.lastPrice > 0)
            ? computeOptionGreeks(
                spot: first.spot,
                strike: st.toDouble(),
                optionPrice: ce.lastPrice,
                expiryIso: first.expiry,
                isCall: true,
                nowMs: first.timestampMs,
              )
            : null;
        final peG = (pe != null && pe.lastPrice > 0)
            ? computeOptionGreeks(
                spot: first.spot,
                strike: st.toDouble(),
                optionPrice: pe.lastPrice,
                expiryIso: first.expiry,
                isCall: false,
                nowMs: first.timestampMs,
              )
            : null;
        snapshots.add(StrikeRowSnapshot(
          strike: st,
          offset: i - atmIdx,
          ceSecurityId: ce?.contractId ?? '',
          peSecurityId: pe?.contractId ?? '',
          lotSize: lot,
          ceLtp: ce?.lastPrice ?? 0.0,
          peLtp: pe?.lastPrice ?? 0.0,
          ceOi: ce?.oiLots ?? 0,
          peOi: pe?.oiLots ?? 0,
          ceVolume: ce?.volume ?? 0,
          peVolume: pe?.volume ?? 0,
          ceIv: ce?.iv ?? ceG?.iv,
          peIv: pe?.iv ?? peG?.iv,
          ceDelta: ce?.delta ?? ceG?.delta ?? 0.0,
          peDelta: pe?.delta ?? peG?.delta ?? 0.0,
          ceGamma: ceG?.gamma ?? 0.0,
          peGamma: peG?.gamma ?? 0.0,
          ceTheta: ceG?.theta ?? 0.0,
          peTheta: peG?.theta ?? 0.0,
          ceVega: ceG?.vega ?? 0.0,
          peVega: peG?.vega ?? 0.0,
          ceBid: ce?.bid,
          ceAsk: ce?.ask,
          peBid: pe?.bid,
          peAsk: pe?.ask,
          ceBidQty: 0,
          ceAskQty: 0,
          peBidQty: 0,
          peAskQty: 0,
          source: 'REPLAY',
          exchangeTimestampMs: ts,
          receivedAtMs: ts,
        ));
      }

      frames.add(RecordedChainFrame(
        timestampMs: first.timestampMs,
        istDate: first.istDate,
        indexName: first.indexName,
        expiry: first.expiry,
        spot: first.spot,
        futures: first.futures,
        rows: snapshots,
      ));
    });

    frames.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    return frames;
  }

  /// Fast on-device Black-Scholes IV + Greeks (Delta, Gamma, Theta, Vega) for every displayed/recorded strike.
  static OptionGreeksSnapshot? computeOptionGreeks({
    required double spot,
    required double strike,
    required double optionPrice,
    required String expiryIso,
    required bool isCall,
    required int nowMs,
  }) {
    if (spot <= 0 || strike <= 0 || optionPrice <= 0.05) return null;
    final parts = expiryIso.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    final expiryUtc = DateTime.utc(y, m, d, 10, 0); // 15:30 IST
    final diffSec = (expiryUtc.millisecondsSinceEpoch - nowMs) / 1000.0;
    final t = math.max(diffSec, 1800.0) / (365.0 * 86400.0);
    const r = 0.066;

    final intrinsic = isCall
        ? math.max(0.0, spot - strike)
        : math.max(0.0, strike - spot);
    double sigma = 0.18;
    double? ivPct;
    if (optionPrice > intrinsic + 0.01) {
      double low = 0.01;
      double high = 3.5;
      for (int i = 0; i < 24; i++) {
        final mid = (low + high) * 0.5;
        final price = _bsPrice(spot, strike, t, r, mid, isCall);
        if (price > optionPrice) {
          high = mid;
        } else {
          low = mid;
        }
      }
      sigma = (low + high) * 0.5;
      final candidateIv = sigma * 100.0;
      if (!candidateIv.isNaN &&
          !candidateIv.isInfinite &&
          candidateIv >= 1.0 &&
          candidateIv <= 300.0) {
        ivPct = double.parse(candidateIv.toStringAsFixed(2));
      }
    }

    final sqrtT = math.sqrt(t);
    final d1 = (math.log(spot / strike) + (r + 0.5 * sigma * sigma) * t) /
        (sigma * sqrtT);
    final d2 = d1 - sigma * sqrtT;
    final nd1 = _normPdf(d1);
    final deltaRaw = isCall ? _normCdf(d1) : (_normCdf(d1) - 1.0);
    final gammaRaw = nd1 / (spot * sigma * sqrtT);
    final vegaRaw = (spot * nd1 * sqrtT) / 100.0;
    final disc = math.exp(-r * t);
    final thetaAnnual = isCall
        ? (-(spot * nd1 * sigma) / (2.0 * sqrtT) -
            r * strike * disc * _normCdf(d2))
        : (-(spot * nd1 * sigma) / (2.0 * sqrtT) +
            r * strike * disc * _normCdf(-d2));
    final thetaPerDay = thetaAnnual / 365.0;

    return OptionGreeksSnapshot(
      iv: ivPct,
      delta: double.parse(deltaRaw.clamp(-1.0, 1.0).toStringAsFixed(3)),
      gamma: double.parse(gammaRaw.toStringAsFixed(6)),
      theta: double.parse(thetaPerDay.toStringAsFixed(2)),
      vega: double.parse(vegaRaw.toStringAsFixed(2)),
    );
  }

  static double _bsPrice(
      double s, double k, double t, double r, double sigma, bool isCall) {
    final sqrtT = math.sqrt(t);
    final d1 = (math.log(s / k) + (r + 0.5 * sigma * sigma) * t) /
        (sigma * sqrtT);
    final d2 = d1 - sigma * sqrtT;
    final disc = math.exp(-r * t);
    if (isCall) {
      return s * _normCdf(d1) - k * disc * _normCdf(d2);
    }
    return k * disc * _normCdf(-d2) - s * _normCdf(-d1);
  }

  static double _normPdf(double x) =>
      math.exp(-0.5 * x * x) / math.sqrt(2.0 * math.pi);

  static double _normCdf(double x) {
    final sign = x < 0 ? -1.0 : 1.0;
    final ax = x.abs() / math.sqrt2;
    const p = 0.3275911;
    const a1 = 0.254829592;
    const a2 = -0.284496736;
    const a3 = 1.421413741;
    const a4 = -1.453152027;
    const a5 = 1.061405429;
    final t = 1.0 / (1.0 + p * ax);
    final erf = 1.0 -
        (((((a5 * t + a4) * t) + a3) * t + a2) * t + a1) *
            t *
            math.exp(-ax * ax);
    return 0.5 * (1.0 + sign * erf);
  }

  /// Returns latest live WebSocket Futures LTP for [index] if subscribed.
  double? latestFuturePriceFor(UnderlyingIndex index) {
    final futTok = _futureTokenByIndex[index];
    if (futTok == null || futTok.isEmpty) return null;
    final ltp = _latestTicksByToken[futTok]?.ltp;
    return (ltp != null && ltp > 0) ? ltp : null;
  }

  /// Returns live tracked Monthly Expiry option strike points (OI lots + LTP) for [index].
  List<RecorderJson> getLiveMonthlyChainPoints({
    required UnderlyingIndex index,
    required String monthlyExpiryIso,
  }) {
    if (monthlyExpiryIso.isEmpty) return const [];
    final out = <RecorderJson>[];
    for (final c in _trackedOptionsByToken.values) {
      if (c.index != index || c.expiryIso != monthlyExpiryIso) continue;
      final tick = _latestTicksByToken[c.securityId];
      if (tick == null || tick.ltp <= 0) continue;
      final oiLots = tick.openInterestRaw != null
          ? AngelSmartApiEngine.normalizeAngelOiToLots(
              tick.openInterestRaw!, c.lotSize)
          : 0;
      out.add({
        'strike': c.strike,
        'option_type': c.optionType == OptionType.ce ? 'CE' : 'PE',
        'oi_lots': oiLots,
        'ltp': tick.ltp,
      });
    }
    return out;
  }
}
