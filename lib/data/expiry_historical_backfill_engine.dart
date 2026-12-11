import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../engine/ai_recalibration_engine.dart';
import 'angel_smartapi_engine.dart';
import 'forever_db.dart';
import 'instrument_master_service.dart';
import 'option_chain_recorder.dart';
import 'strike_selector.dart';

class BackfillProgressSnapshot {
  final bool isRunning;
  final int completedContracts;
  final int totalContracts;
  final int skippedContracts;
  final int spotBarsSaved;
  final int optionBarsSaved;
  final int deltaCandlesSaved;
  final String currentLabel;
  final String summaryMessage;
  final bool hasError;

  const BackfillProgressSnapshot({
    required this.isRunning,
    required this.completedContracts,
    required this.totalContracts,
    this.skippedContracts = 0,
    required this.spotBarsSaved,
    required this.optionBarsSaved,
    required this.deltaCandlesSaved,
    required this.currentLabel,
    required this.summaryMessage,
    this.hasError = false,
  });

  double get fraction =>
      totalContracts > 0 ? (completedContracts / totalContracts).clamp(0.0, 1.0).toDouble() : 0.0;

  static const idle = BackfillProgressSnapshot(
    isRunning: false,
    completedContracts: 0,
    totalContracts: 0,
    skippedContracts: 0,
    spotBarsSaved: 0,
    optionBarsSaved: 0,
    deltaCandlesSaved: 0,
    currentLabel: '',
    summaryMessage:
        'Smart Incremental Mode: Automatically skips stored ranges and fetches ONLY missing/new 1m candles.',
  );
}

class ParsedHistoricalCandle {
  final int timestampMs;
  final double open;
  final double high;
  final double low;
  final double close;
  final int volume;

  const ParsedHistoricalCandle({
    required this.timestampMs,
    required this.open,
    required this.high,
    required this.low,
    required this.close,
    required this.volume,
  });
}

class IncrementalFetchWindow {
  final int fromMs;
  final int toMs;
  final String fromIst;
  final String toIst;
  final String kind; // 'FULL' | 'NEW_DELTA' | 'OLDER_GAP'

  const IncrementalFetchWindow({
    required this.fromMs,
    required this.toMs,
    required this.fromIst,
    required this.toIst,
    required this.kind,
  });

  String get shortLabel {
    final fShort = fromIst.length >= 16 ? fromIst.substring(5, 16) : fromIst;
    final tShort = toIst.length >= 16 ? toIst.substring(11, 16) : toIst;
    return '$fShort -> $tShort';
  }
}

/// Smart Incremental Historical 1m Backfill Engine:
/// - Queries SQLite watermarks (`min_ts`, `max_ts`) before making ANY Angel One API call
/// - NEVER re-fetches already stored candles (skips up-to-date contracts with 0 API calls)
/// - Fetches ONLY new candles strictly after `max_ts + 1m` (and older missing days only if lookback expanded)
/// - Reconstructs Black-Scholes IV & Greeks using stored + newly fetched Spot alignment
class ExpiryHistoricalBackfillEngine {
  static final ExpiryHistoricalBackfillEngine instance =
      ExpiryHistoricalBackfillEngine._();
  ExpiryHistoricalBackfillEngine._();

  static const String _kHeadFloorStateKey = 'backfill_head_floors_v1';

  final ValueNotifier<BackfillProgressSnapshot> progressNotifier =
      ValueNotifier<BackfillProgressSnapshot>(BackfillProgressSnapshot.idle);

  bool _cancelRequested = false;

  void cancelActiveBackfill() {
    _cancelRequested = true;
  }

  static String spotTokenForIndex(UnderlyingIndex index) {
    switch (index) {
      case UnderlyingIndex.nifty50:
        return '99926000';
      case UnderlyingIndex.bankNifty:
        return '99926009';
      case UnderlyingIndex.finNifty:
        return '99926037';
      case UnderlyingIndex.sensex:
        return '99919000';
    }
  }

  /// Formats UTC epoch ms into Angel One IST query format `'YYYY-MM-DD HH:MM'`.
  static String formatIstQueryTime(int epochUtcMs) {
    final ist = DateTime.fromMillisecondsSinceEpoch(epochUtcMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    String two(int n) => n.toString().padLeft(2, '0');
    return '${ist.year}-${two(ist.month)}-${two(ist.day)} ${two(ist.hour)}:${two(ist.minute)}';
  }

  /// Parses Angel One IST query `'YYYY-MM-DD HH:MM'` into exact UTC epoch ms.
  static int parseIstQueryTimeToMs(String istQuery) {
    final clean = istQuery.trim();
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})\s+(\d{2}):(\d{2})').firstMatch(clean);
    if (m == null) return 0;
    final y = int.parse(m.group(1)!);
    final mo = int.parse(m.group(2)!);
    final d = int.parse(m.group(3)!);
    final hh = int.parse(m.group(4)!);
    final mm = int.parse(m.group(5)!);
    final istAsUtc = DateTime.utc(y, mo, d, hh, mm);
    return istAsUtc.subtract(const Duration(hours: 5, minutes: 30)).millisecondsSinceEpoch;
  }

  /// Builds IST [fromDateIst, toDateIst] strings spanning [tradingDaysBack] weekday sessions.
  static ({String fromIst, String toIst}) buildIstDateWindow({
    required int tradingDaysBack,
    DateTime? nowUtcOverride,
  }) {
    final nowIst = (nowUtcOverride ?? DateTime.now().toUtc())
        .add(const Duration(hours: 5, minutes: 30));
    String two(int n) => n.toString().padLeft(2, '0');

    var endDay = DateTime.utc(nowIst.year, nowIst.month, nowIst.day);
    final bool isWeekend =
        endDay.weekday == DateTime.saturday || endDay.weekday == DateTime.sunday;
    while (endDay.weekday == DateTime.saturday || endDay.weekday == DateTime.sunday) {
      endDay = endDay.subtract(const Duration(days: 1));
    }

    var cursor = endDay;
    int counted = 1;
    final targetDays = tradingDaysBack.clamp(1, 15).toInt();
    while (counted < targetDays) {
      cursor = cursor.subtract(const Duration(days: 1));
      if (cursor.weekday != DateTime.saturday && cursor.weekday != DateTime.sunday) {
        counted++;
      }
    }

    final fromStr =
        '${cursor.year}-${two(cursor.month)}-${two(cursor.day)} 09:15';
    final bool beforeOpenOrWeekend =
        isWeekend || nowIst.hour < 9 || (nowIst.hour == 9 && nowIst.minute < 16);
    final endHour = beforeOpenOrWeekend ? 15 : math.min(15, nowIst.hour);
    final endMin = beforeOpenOrWeekend
        ? 30
        : ((nowIst.hour >= 15 && nowIst.minute > 30) ? 30 : nowIst.minute);
    final toStr =
        '${endDay.year}-${two(endDay.month)}-${two(endDay.day)} ${two(endHour)}:${two(endMin)}';
    return (fromIst: fromStr, toIst: toStr);
  }

  /// Pure Smart Incremental Window Planner (unit-tested):
  /// Given requested [reqFromMs, reqToMs] and SQLite's stored [storedMinTsMs, storedMaxTsMs, storedCount]
  /// (plus optional cached [fetchedHeadFloorMs] so holidays/newly-listed strikes aren't re-queried),
  /// returns ONLY the missing time ranges to fetch — returns empty list when already up-to-date!
  static List<IncrementalFetchWindow> computeIncrementalFetchWindows({
    required int reqFromMs,
    required int reqToMs,
    required int? storedMinTsMs,
    required int? storedMaxTsMs,
    required int storedCount,
    int? fetchedHeadFloorMs,
    int upToDateToleranceMs = 120000, // 2m tolerance for current forming candle
    int headToleranceMs = 600000, // 10m tolerance for open alignment
  }) {
    if (reqFromMs <= 0 || reqToMs <= reqFromMs) return const [];

    if (storedCount <= 0 ||
        storedMinTsMs == null ||
        storedMaxTsMs == null ||
        storedMinTsMs <= 0 ||
        storedMaxTsMs <= 0) {
      return [
        IncrementalFetchWindow(
          fromMs: reqFromMs,
          toMs: reqToMs,
          fromIst: formatIstQueryTime(reqFromMs),
          toIst: formatIstQueryTime(reqToMs),
          kind: 'FULL',
        ),
      ];
    }

    final windows = <IncrementalFetchWindow>[];

    // 1. Check if older head history is missing (e.g. user previously fetched 1d and now wants 5d)
    final effectiveFloor = (fetchedHeadFloorMs != null &&
            fetchedHeadFloorMs > 0 &&
            fetchedHeadFloorMs < storedMinTsMs)
        ? fetchedHeadFloorMs
        : storedMinTsMs;
    if ((effectiveFloor - reqFromMs) >= headToleranceMs) {
      final headEndMs = storedMinTsMs - 60000;
      if (headEndMs > reqFromMs) {
        windows.add(IncrementalFetchWindow(
          fromMs: reqFromMs,
          toMs: headEndMs,
          fromIst: formatIstQueryTime(reqFromMs),
          toIst: formatIstQueryTime(headEndMs),
          kind: 'OLDER_GAP',
        ));
      }
    }

    // 2. Check if newer tail candles exist strictly AFTER storedMaxTsMs (e.g. 1 hour since last fetch)
    if ((reqToMs - storedMaxTsMs) >= upToDateToleranceMs) {
      final tailStartMs = storedMaxTsMs + 60000;
      if (reqToMs >= tailStartMs) {
        windows.add(IncrementalFetchWindow(
          fromMs: tailStartMs,
          toMs: reqToMs,
          fromIst: formatIstQueryTime(tailStartMs),
          toIst: formatIstQueryTime(reqToMs),
          kind: 'NEW_DELTA',
        ));
      }
    }

    return windows;
  }

  /// Parses raw Angel One getCandleData rows `[timestampIso, open, high, low, close, volume]`.
  static List<ParsedHistoricalCandle> parseAngelCandleRows(
    List<List<dynamic>> rawRows,
  ) {
    final out = <ParsedHistoricalCandle>[];
    for (final row in rawRows) {
      if (row.length < 5) continue;
      final dt = DateTime.tryParse(row[0].toString().trim());
      if (dt == null) continue;
      final o = (row[1] as num?)?.toDouble() ?? double.tryParse(row[1].toString()) ?? 0.0;
      final h = (row[2] as num?)?.toDouble() ?? double.tryParse(row[2].toString()) ?? 0.0;
      final l = (row[3] as num?)?.toDouble() ?? double.tryParse(row[3].toString()) ?? 0.0;
      final c = (row[4] as num?)?.toDouble() ?? double.tryParse(row[4].toString()) ?? 0.0;
      final v = row.length >= 6
          ? ((row[5] as num?)?.toInt() ?? int.tryParse(row[5].toString()) ?? 0)
          : 0;
      if (o <= 0 || h <= 0 || l <= 0 || c <= 0 || h < l) continue;
      out.add(ParsedHistoricalCandle(
        timestampMs: dt.toUtc().millisecondsSinceEpoch,
        open: o,
        high: h,
        low: l,
        close: c,
        volume: math.max(0, v),
      ));
    }
    out.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    return out;
  }

  /// Pure transformer: converts parsed option 1m candles + aligned spot closes into
  /// SQLite `one_min_bars` + `option_candle_deltas` with reconstructed Black-Scholes Greeks.
  static ({List<OneMinEnrichedBar> bars, List<DbRow> deltas}) buildEnrichedOptionSeries({
    required ResolvedContract contract,
    required List<ParsedHistoricalCandle> optionCandles,
    required Map<int, double> spotCloseByMinuteMs,
    required double fallbackSpot,
  }) {
    final bars = <OneMinEnrichedBar>[];
    final deltas = <DbRow>[];
    if (optionCandles.isEmpty) return (bars: bars, deltas: deltas);

    final isCall = contract.optionType == OptionType.ce;
    final optStr = isCall ? 'CE' : 'PE';
    final step = contract.index.strikeStep;
    double prevClose = optionCandles.first.open;

    for (final c in optionCandles) {
      final bucketMs = (c.timestampMs ~/ 60000) * 60000;
      final spot = spotCloseByMinuteMs[bucketMs] ?? fallbackSpot;
      if (spot <= 0) continue;

      final atm = StrikeSelectionEngine.computeAtmStrike(contract.index, spot);
      final strikeOffset = step > 0 ? ((contract.strike - atm) ~/ step) : 0;

      final greeks = OptionChainRecorder.computeOptionGreeks(
        spot: spot,
        strike: contract.strike.toDouble(),
        optionPrice: c.close,
        expiryIso: contract.expiryIso,
        isCall: isCall,
        nowMs: bucketMs,
      );

      final deltaVal = greeks?.delta ?? (isCall ? 0.50 : -0.50);
      final gammaVal = greeks?.gamma ?? 0.0;
      final thetaVal = greeks?.theta ?? 0.0;
      final vegaVal = greeks?.vega ?? 0.0;

      bars.add(OneMinEnrichedBar(
        timestampMs: bucketMs,
        contractId: contract.securityId,
        indexName: contract.index.label,
        expiry: contract.expiryIso,
        strike: contract.strike,
        optionType: optStr,
        strikeOffset: strikeOffset,
        underlyingSpot: spot,
        open: c.open,
        high: c.high,
        low: c.low,
        close: c.close,
        intervalVolume: c.volume,
        absoluteOi: 0,
        iv: greeks?.iv,
        delta: deltaVal,
        gamma: gammaVal,
        theta: thetaVal,
        vega: vegaVal,
      ));

      final premDelta = c.close - prevClose;
      final premDeltaPct = prevClose > 0 ? (premDelta / prevClose) * 100.0 : 0.0;
      prevClose = c.close;

      deltas.add({
        'minute_bucket_ms': bucketMs,
        'ist_date': OptionChainRecorder.formatIstDate(bucketMs),
        'index_name': contract.index.label,
        'expiry': contract.expiryIso,
        'strike': contract.strike,
        'option_type': optStr,
        'contract_id': contract.securityId,
        'lot_size': contract.lotSize,
        'open_prem': c.open,
        'high_prem': c.high,
        'low_prem': c.low,
        'close_prem': c.close,
        'premium_delta': premDelta,
        'premium_delta_pct': premDeltaPct,
        'greek_delta': deltaVal,
        'gamma': gammaVal,
        'theta': thetaVal,
        'vega': vegaVal,
        'iv': greeks?.iv,
        'oi_lots': 0,
        'oi_delta': 0,
        'volume': c.volume,
        'volume_delta': c.volume,
        'bid_ask_imbalance': null,
        'spot_close': spot,
        'futures_close': null,
        'source': 'ANGEL_HIST_BACKFILL_1M',
      });
    }

    return (bars: bars, deltas: deltas);
  }

  Future<Map<String, int>> _loadHeadFloorCache() async {
    try {
      final raw = await ForeverDatabase.instance.loadMlCalibrationState(_kHeadFloorStateKey);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final out = <String, int>{};
        decoded.forEach((k, v) {
          final iv = (v as num?)?.toInt();
          if (iv != null && iv > 0) out[k.toString()] = iv;
        });
        return out;
      }
    } catch (_err, _st) {
      AppErrorLogger.record('expiry_historical_backfill', _err, _st);
    }
    return {};
  }

  Future<void> _saveHeadFloorCache(Map<String, int> cache) async {
    try {
      // Keep cache bounded to most recent 400 contracts
      final trimmed = Map<String, int>.from(cache);
      if (trimmed.length > 400) {
        final keys = trimmed.keys.toList();
        for (final k in keys.take(trimmed.length - 400)) {
          trimmed.remove(k);
        }
      }
      await ForeverDatabase.instance.saveMlCalibrationState(
        stateKey: _kHeadFloorStateKey,
        payloadJson: jsonEncode(trimmed),
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('expiry_historical_backfill', _err, _st);
    }
  }

  /// Runs SMART INCREMENTAL backfill for [index], [expiryIso] & chosen strikes:
  /// Checks SQLite watermarks first so already-stored data is NEVER re-downloaded.
  Future<BackfillProgressSnapshot> runCurrentExpiryBackfill({
    required UnderlyingIndex index,
    required String expiryIso,
    required double spot,
    int halfWindowStrikes = 5,
    List<int>? customStrikes,
    int tradingDaysBack = 5,
  }) async {
    if (progressNotifier.value.isRunning) {
      return progressNotifier.value;
    }
    _cancelRequested = false;

    final master = InstrumentMasterService.instance;
    if (!master.isLoaded) {
      progressNotifier.value = const BackfillProgressSnapshot(
        isRunning: true,
        completedContracts: 0,
        totalContracts: 0,
        skippedContracts: 0,
        spotBarsSaved: 0,
        optionBarsSaved: 0,
        deltaCandlesSaved: 0,
        currentLabel: 'Loading Angel Scrip Master...',
        summaryMessage: 'Loading contract tokens...',
      );
      await master.loadOrRefreshMaster();
    }

    final contracts = <ResolvedContract>[];
    if (customStrikes != null && customStrikes.isNotEmpty) {
      for (final st in customStrikes) {
        final ce = master.resolveOptionContract(
          index: index,
          expiryIso: expiryIso,
          strike: st,
          optionType: OptionType.ce,
        );
        final pe = master.resolveOptionContract(
          index: index,
          expiryIso: expiryIso,
          strike: st,
          optionType: OptionType.pe,
        );
        if (ce != null) contracts.add(ce);
        if (pe != null) contracts.add(pe);
      }
    } else if (spot > 0) {
      contracts.addAll(master.getWindowContracts(
        index: index,
        expiryIso: expiryIso,
        spot: spot,
        halfWindowStrikes: halfWindowStrikes,
      ));
    }

    if (contracts.isEmpty) {
      final err = BackfillProgressSnapshot(
        isRunning: false,
        completedContracts: 0,
        totalContracts: 0,
        skippedContracts: 0,
        spotBarsSaved: 0,
        optionBarsSaved: 0,
        deltaCandlesSaved: 0,
        currentLabel: '',
        summaryMessage:
            'No option contracts resolved for ${index.label} $expiryIso (check spot price & Angel login).',
        hasError: true,
      );
      progressNotifier.value = err;
      return err;
    }

    final win = buildIstDateWindow(tradingDaysBack: tradingDaysBack);
    final reqFromMs = parseIstQueryTimeToMs(win.fromIst);
    final reqToMs = parseIstQueryTimeToMs(win.toIst);
    final spotContractId = 'SPOT_${index.dhanSymbol}';
    final total = contracts.length;
    int done = 0;
    int skipped = 0;
    int spotSaved = 0;
    int optBarsSaved = 0;
    int deltaSaved = 0;

    progressNotifier.value = BackfillProgressSnapshot(
      isRunning: true,
      completedContracts: 0,
      totalContracts: total,
      skippedContracts: 0,
      spotBarsSaved: 0,
      optionBarsSaved: 0,
      deltaCandlesSaved: 0,
      currentLabel: 'Checking SQLite watermarks for $total contracts...',
      summaryMessage: 'Scanning already-stored candles so nothing is re-fetched...',
    );

    try {
      // 0. Single batch SQLite watermark audit for Spot + all selected contracts
      final allIds = <String>[spotContractId, ...contracts.map((c) => c.securityId)];
      final watermarks = await ForeverDatabase.instance.getBatchContractWatermarks(allIds);
      final headFloors = await _loadHeadFloorCache();
      bool headFloorsDirty = false;

      // 1. Smart Incremental Index Spot 1m fetch (ONLY missing gap / new delta!)
      final spotWm = watermarks[spotContractId];
      final spotWindows = computeIncrementalFetchWindows(
        reqFromMs: reqFromMs,
        reqToMs: reqToMs,
        storedMinTsMs: spotWm?.minTsMs,
        storedMaxTsMs: spotWm?.maxTsMs,
        storedCount: spotWm?.count ?? 0,
        fetchedHeadFloorMs: headFloors[spotContractId],
      );

      final spotByMinute = await ForeverDatabase.instance.loadSpotClosesInRange(
        indexName: index.label,
        fromMs: reqFromMs - 3600000,
        toMs: reqToMs + 3600000,
      );

      if (spotWindows.isNotEmpty) {
        final spotToken = spotTokenForIndex(index);
        for (final sw in spotWindows) {
          if (_cancelRequested) break;
          progressNotifier.value = BackfillProgressSnapshot(
            isRunning: true,
            completedContracts: 0,
            totalContracts: total,
            skippedContracts: 0,
            spotBarsSaved: spotSaved,
            optionBarsSaved: 0,
            deltaCandlesSaved: 0,
            currentLabel: 'Spot ${sw.kind}: ${index.label} (${sw.shortLabel})...',
            summaryMessage: 'Fetching ONLY missing ${index.label} Spot candles...',
          );
          final rawSpot = await AngelSmartApiEngine.instance.fetchHistoricalCandlesRange1m(
            exchange: index.spotExchange,
            symbolToken: spotToken,
            fromDateIst: sw.fromIst,
            toDateIst: sw.toIst,
          );
          final parsedSpot = parseAngelCandleRows(rawSpot);
          final spotBars = <OneMinEnrichedBar>[];
          for (final s in parsedSpot) {
            final bMs = (s.timestampMs ~/ 60000) * 60000;
            spotByMinute[bMs] = s.close;
            if (spotWm != null &&
                spotWm.count > 0 &&
                bMs >= spotWm.minTsMs &&
                bMs <= spotWm.maxTsMs) {
              continue;
            }
            spotBars.add(OneMinEnrichedBar(
              timestampMs: bMs,
              contractId: spotContractId,
              indexName: index.label,
              expiry: expiryIso,
              strike: 0,
              optionType: 'SPOT',
              strikeOffset: 0,
              underlyingSpot: s.close,
              open: s.open,
              high: s.high,
              low: s.low,
              close: s.close,
              intervalVolume: s.volume,
              absoluteOi: 0,
              delta: 1.0,
              gamma: 0.0,
              theta: 0.0,
              vega: 0.0,
            ));
          }
          if (spotBars.isNotEmpty) {
            spotSaved += await ForeverDatabase.instance.insertHistoricalBarsIfMissing(spotBars);
          }
        }
        final prevFloor = headFloors[spotContractId];
        if (prevFloor == null || reqFromMs < prevFloor) {
          headFloors[spotContractId] = reqFromMs;
          headFloorsDirty = true;
        }
      }

      // 2. Smart Incremental Fetch per chosen CE/PE contract (skip up-to-date, fetch ONLY new delta!)
      for (final c in contracts) {
        if (_cancelRequested) break;
        final wm = watermarks[c.securityId];
        final fetchWins = computeIncrementalFetchWindows(
          reqFromMs: reqFromMs,
          reqToMs: reqToMs,
          storedMinTsMs: wm?.minTsMs,
          storedMaxTsMs: wm?.maxTsMs,
          storedCount: wm?.count ?? 0,
          fetchedHeadFloorMs: headFloors[c.securityId],
        );

        if (fetchWins.isEmpty) {
          skipped++;
          done++;
          progressNotifier.value = BackfillProgressSnapshot(
            isRunning: true,
            completedContracts: done,
            totalContracts: total,
            skippedContracts: skipped,
            spotBarsSaved: spotSaved,
            optionBarsSaved: optBarsSaved,
            deltaCandlesSaved: deltaSaved,
            currentLabel: 'Up-to-date: ${c.tradingSymbol} (skipped $done/$total)',
            summaryMessage: 'Smart Delta: Skipped $skipped already up-to-date...',
          );
          continue;
        }

        for (final fw in fetchWins) {
          if (_cancelRequested) break;
          progressNotifier.value = BackfillProgressSnapshot(
            isRunning: true,
            completedContracts: done,
            totalContracts: total,
            skippedContracts: skipped,
            spotBarsSaved: spotSaved,
            optionBarsSaved: optBarsSaved,
            deltaCandlesSaved: deltaSaved,
            currentLabel:
                '${fw.kind} ${c.tradingSymbol} (${fw.shortLabel}) [${done + 1}/$total]',
            summaryMessage:
                'Fetching ONLY missing candles • Skipped $skipped up-to-date...',
          );

          final rawOpt = await AngelSmartApiEngine.instance.fetchHistoricalCandlesRange1m(
            exchange: c.exchangeSegment,
            symbolToken: c.securityId,
            fromDateIst: fw.fromIst,
            toDateIst: fw.toIst,
          );
          final parsedOpt = parseAngelCandleRows(rawOpt).where((bar) {
            final bMs = (bar.timestampMs ~/ 60000) * 60000;
            if (wm != null && wm.count > 0 && bMs >= wm.minTsMs && bMs <= wm.maxTsMs) {
              return false; // Never re-insert already stored timestamp range
            }
            return true;
          }).toList();

          if (parsedOpt.isNotEmpty) {
            final series = buildEnrichedOptionSeries(
              contract: c,
              optionCandles: parsedOpt,
              spotCloseByMinuteMs: spotByMinute,
              fallbackSpot: spot,
            );
            if (series.bars.isNotEmpty) {
              optBarsSaved += await ForeverDatabase.instance
                  .insertHistoricalBarsIfMissing(series.bars);
            }
            if (series.deltas.isNotEmpty) {
              deltaSaved += await ForeverDatabase.instance
                  .insertOptionCandleDeltasIfMissing(series.deltas);
            }
          }
        }

        final prevFloor = headFloors[c.securityId];
        if (prevFloor == null || reqFromMs < prevFloor) {
          headFloors[c.securityId] = reqFromMs;
          headFloorsDirty = true;
        }
        done++;
      }

      if (headFloorsDirty) {
        await _saveHeadFloorCache(headFloors);
      }

      if (optBarsSaved > 0 || spotSaved > 0) {
        unawaited(AiRecalibrationEngine.instance.recalibrateFromForeverDb());
      }

      final fetchedCnt = math.max(0, done - skipped);
      final finalSnap = BackfillProgressSnapshot(
        isRunning: false,
        completedContracts: done,
        totalContracts: total,
        skippedContracts: skipped,
        spotBarsSaved: spotSaved,
        optionBarsSaved: optBarsSaved,
        deltaCandlesSaved: deltaSaved,
        currentLabel: _cancelRequested ? 'Cancelled by user' : 'Smart Sync Complete',
        summaryMessage:
            '${_cancelRequested ? "Stopped" : "Smart Delta Complete"} ($expiryIso): Skipped $skipped up-to-date • Delta fetched $fetchedCnt/$total contracts (+$spotSaved spot, +$optBarsSaved opt bars, +$deltaSaved Greek deltas).',
      );
      progressNotifier.value = finalSnap;
      return finalSnap;
    } catch (e, st) {
      AppErrorLogger.record('expiry_historical_backfill', e, st);
      final errSnap = BackfillProgressSnapshot(
        isRunning: false,
        completedContracts: done,
        totalContracts: total,
        skippedContracts: skipped,
        spotBarsSaved: spotSaved,
        optionBarsSaved: optBarsSaved,
        deltaCandlesSaved: deltaSaved,
        currentLabel: 'Error',
        summaryMessage: 'Backfill error: $e',
        hasError: true,
      );
      progressNotifier.value = errSnap;
      return errSnap;
    }
  }
}
