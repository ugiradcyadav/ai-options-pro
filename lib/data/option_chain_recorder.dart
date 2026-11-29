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
    required this.spot,
    required this.futures,
    required this.quoteTimestampMs,
    required this.source,
  });

  Map<String, dynamic> toDbMap() => {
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

  static RecordedChainRow fromMap(Map<String, dynamic> m) {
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
  final int subscribedTokens;
  final int intervalMinutes;
  final int lastCaptureMs;
  final String exportDir;
  final String statusNote;

  const ChainRecorderStats({
    required this.recordedDays,
    required this.totalSnapshots,
    required this.subscribedTokens,
    required this.intervalMinutes,
    required this.lastCaptureMs,
    required this.exportDir,
    required this.statusNote,
  });
}

/// T9: WebSocket-backed ATM +/- 8 x 3 expiries option chain recorder for NIFTY 50 & SENSEX.
class OptionChainRecorder {
  static final OptionChainRecorder instance = OptionChainRecorder._();
  OptionChainRecorder._();

  static const List<UnderlyingIndex> scopedIndices = [
    UnderlyingIndex.nifty50,
    UnderlyingIndex.sensex,
  ];

  static const int halfWindowStrikes = 8;
  static const int maxExpiriesPerIndex = 3;
  static const int maxTokensPerConnection = 950; // Strict margin under Angel 1,000-token cap
  static const String _kIntervalPrefsKey = 'sadhu_chain_recorder_interval_min_v1';

  final Map<String, ResolvedContract> _trackedOptionsByToken = {};
  final Map<String, ResolvedFutureContract> _trackedFuturesByToken = {};
  final Map<UnderlyingIndex, String> _futureTokenByIndex = {};
  final Map<String, LiveWsTick> _latestTicksByToken = {};
  final Map<UnderlyingIndex, double> _latestSpots = {};
  final Map<UnderlyingIndex, int> _latestSpotTsMs = {};

  final ValueNotifier<int> lastCaptureMsNotifier = ValueNotifier<int>(0);

  Timer? _snapshotTimer;
  bool _isPaused = false;
  bool _isCapturing = false;
  int intervalMinutes = 1; // 1..5 min
  int lastSubscribedTokenCount = 0;
  String lastStatusNote = 'Idle';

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
  }

  void pause() {
    _isPaused = true;
    _snapshotTimer?.cancel();
    _snapshotTimer = null;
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

  /// Builds NIFTY 50 & SENSEX ATM +/- 8 x 3 expiries + near-month futures subscription map under 1,000-token cap.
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

    int budgetRemaining =
        (maxTokensPerConnection - reservedTokens).clamp(0, maxTokensPerConnection);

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
      final expiries =
          master.getExpiriesForIndex(idx).take(maxExpiriesPerIndex).toList();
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

    _trackedOptionsByToken
      ..clear()
      ..addAll(nextOptions);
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
    if (!scopedIndices.contains(index) || spot <= 0) return;
    _latestSpots[index] = spot;
    _latestSpotTsMs[index] = timestampMs;
  }

  void ingestTick(LiveWsTick tick) {
    if (tick.token.isEmpty || tick.ltp <= 0) return;
    _latestTicksByToken[tick.token] = tick;

    final niftySpotTok =
        AngelSmartApiEngine.spotTokenForIndex(UnderlyingIndex.nifty50);
    final sensexSpotTok =
        AngelSmartApiEngine.spotTokenForIndex(UnderlyingIndex.sensex);
    if (tick.token == niftySpotTok) {
      _latestSpots[UnderlyingIndex.nifty50] = tick.ltp;
      _latestSpotTsMs[UnderlyingIndex.nifty50] = tick.receivedAtMs;
    } else if (tick.token == sensexSpotTok) {
      _latestSpots[UnderlyingIndex.sensex] = tick.ltp;
      _latestSpotTsMs[UnderlyingIndex.sensex] = tick.receivedAtMs;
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
      final captured = <RecordedChainRow>[];
      final seenKeys = <String>{};

      // 1. Primary path: All live WebSocket-tracked ATM +/- 8 x 3 expiries contracts (NIFTY 50 & SENSEX)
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
        final iv = _estimateImpliedVol(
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
          iv: iv,
          spot: spot,
          futures: futPrice,
          quoteTimestampMs: tick.receivedAtMs,
          source: 'WS_RECORDER',
        ));
      }

      // 2. Supplement with active chain rows if WS ticks haven't arrived for a strike yet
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
            if (r.offset.abs() > halfWindowStrikes) continue;
            final ceKey = '${idx.label}|$exp|${r.strike}|CE';
            if (!seenKeys.contains(ceKey) && r.ceLtp > 0) {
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
                iv: r.ceIv,
                spot: spot,
                futures: futPrice,
                quoteTimestampMs: r.receivedAtMs,
                source: r.source,
              ));
            }
            final peKey = '${idx.label}|$exp|${r.strike}|PE';
            if (!seenKeys.contains(peKey) && r.peLtp > 0) {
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
                iv: r.peIv,
                spot: spot,
                futures: futPrice,
                quoteTimestampMs: r.receivedAtMs,
                source: r.source,
              ));
            }
          }
        }
      }

      if (captured.isEmpty) {
        lastStatusNote = 'No live NIFTY 50 / SENSEX quotes available yet.';
        return 0;
      }

      final inserted = await ForeverDatabase.instance.insertRecordedChainSnapshots(
        captured.map((e) => e.toDbMap()).toList(),
      );
      await _appendDailyJsonl(istDate, captured);

      lastCaptureMsNotifier.value = nowMs;
      lastStatusNote =
          'Saved $inserted contracts ($istDate) across NIFTY 50 & SENSEX.';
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

  static String encodeRecordJsonl(RecordedChainRow row) =>
      jsonEncode(row.toDbMap());

  static RecordedChainRow? decodeRecordJsonl(String line) {
    final clean = line.trim();
    if (clean.isEmpty) return null;
    try {
      final map = jsonDecode(clean);
      if (map is Map<String, dynamic>) {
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
    String dirPath = '';
    try {
      dirPath = (await _exportDirectory()).path;
    } catch (_err, _st) {
      AppErrorLogger.record('option_chain_recorder', _err, _st);
    }
    return ChainRecorderStats(
      recordedDays: dates.length,
      totalSnapshots: total,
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

  /// T9 Replay Loader: reconstruct chronological RecordedChainFrames from SQLite for backtesting/replay.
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

  /// T9 Replay Loader (Daily File): reconstruct chronological frames directly from daily JSONL export.
  Future<List<RecordedChainFrame>> loadReplayFramesFromJsonl(
    String filePath, {
    required UnderlyingIndex index,
    String? expiryIso,
  }) async {
    try {
      final f = File(filePath);
      if (!await f.exists()) return const [];
      final lines = await f.readAsLines();
      final parsed = <RecordedChainRow>[];
      for (final line in lines) {
        final rec = decodeRecordJsonl(line);
        if (rec == null) continue;
        if (rec.indexName != index.label) continue;
        if (expiryIso != null && expiryIso.isNotEmpty && rec.expiry != expiryIso) {
          continue;
        }
        parsed.add(rec);
      }
      return buildReplayFramesFromRows(parsed);
    } catch (_err, _st) {
      AppErrorLogger.record('option_chain_recorder', _err, _st);
      return const [];
    }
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
          ceIv: ce?.iv,
          peIv: pe?.iv,
          ceDelta: 0.0,
          peDelta: 0.0,
          ceGamma: 0.0,
          peGamma: 0.0,
          ceTheta: 0.0,
          peTheta: 0.0,
          ceVega: 0.0,
          peVega: 0.0,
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

  /// Self-contained Black-Scholes IV solver (bisection) for multi-expiry recorded snapshots.
  static double? _estimateImpliedVol({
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
    final expiryUtc = DateTime.utc(y, m, d, 10, 0); // 15:30 IST = 10:00 UTC
    final diffSec =
        (expiryUtc.millisecondsSinceEpoch - nowMs) / 1000.0;
    final t = math.max(diffSec, 1800.0) / (365.0 * 86400.0);
    const r = 0.065;

    final intrinsic = isCall
        ? math.max(0.0, spot - strike)
        : math.max(0.0, strike - spot);
    if (optionPrice <= intrinsic + 0.01) return null;

    double low = 0.01;
    double high = 3.5;
    for (int i = 0; i < 28; i++) {
      final mid = (low + high) * 0.5;
      final price = _bsPrice(spot, strike, t, r, mid, isCall);
      if (price > optionPrice) {
        high = mid;
      } else {
        low = mid;
      }
    }
    final ivPct = ((low + high) * 0.5) * 100.0;
    if (ivPct.isNaN || ivPct.isInfinite || ivPct < 1.0 || ivPct > 300.0) {
      return null;
    }
    return double.parse(ivPct.toStringAsFixed(2));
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
}
