import 'dart:async';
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
    spotBarsSaved: 0,
    optionBarsSaved: 0,
    deltaCandlesSaved: 0,
    currentLabel: '',
    summaryMessage: 'Select index, current expiry, strike band & lookback days to backfill 1m data.',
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

/// Downloads historical 1-minute candles for the chosen Index, Current Expiry & Strikes
/// from Angel One SmartAPI, aligns each option candle with real Index Spot 1m close,
/// reconstructs Black-Scholes IV & Greeks (Delta/Gamma/Theta/Vega), and safely merges
/// into SQLite without overwriting live-recorded OI bars.
class ExpiryHistoricalBackfillEngine {
  static final ExpiryHistoricalBackfillEngine instance =
      ExpiryHistoricalBackfillEngine._();
  ExpiryHistoricalBackfillEngine._();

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

  /// Builds IST [fromDateIst, toDateIst] strings spanning [tradingDaysBack] weekday sessions.
  static ({String fromIst, String toIst}) buildIstDateWindow({
    required int tradingDaysBack,
    DateTime? nowUtcOverride,
  }) {
    final nowIst = (nowUtcOverride ?? DateTime.now().toUtc())
        .add(const Duration(hours: 5, minutes: 30));
    String two(int n) => n.toString().padLeft(2, '0');

    var cursor = DateTime.utc(nowIst.year, nowIst.month, nowIst.day);
    // If weekend, roll back to Friday
    while (cursor.weekday == DateTime.saturday || cursor.weekday == DateTime.sunday) {
      cursor = cursor.subtract(const Duration(days: 1));
    }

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
    final endHour = (nowIst.hour < 9 || (nowIst.hour == 9 && nowIst.minute < 16))
        ? 15
        : math.min(15, nowIst.hour);
    final endMin = (nowIst.hour >= 15 && nowIst.minute > 30)
        ? 30
        : ((nowIst.hour < 9 || (nowIst.hour == 9 && nowIst.minute < 16)) ? 30 : nowIst.minute);
    final toStr =
        '${nowIst.year}-${two(nowIst.month)}-${two(nowIst.day)} ${two(endHour)}:${two(endMin)}';
    return (fromIst: fromStr, toIst: toStr);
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
        iv: greeks?.ivPct,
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
        'iv': greeks?.ivPct,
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

  /// Runs interactive backfill for [index], [expiryIso], and either [customStrikes] or [halfWindowStrikes] around [spot].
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
        spotBarsSaved: 0,
        optionBarsSaved: 0,
        deltaCandlesSaved: 0,
        currentLabel: 'Loading Angel Scrip Master...',
        summaryMessage: 'Loading contract tokens...',
      );
      await master.loadOrRefreshMaster();
    }

    // Resolve target contracts (CE + PE for each chosen strike)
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
    final total = contracts.length;
    int done = 0;
    int spotSaved = 0;
    int optBarsSaved = 0;
    int deltaSaved = 0;

    progressNotifier.value = BackfillProgressSnapshot(
      isRunning: true,
      completedContracts: 0,
      totalContracts: total,
      spotBarsSaved: 0,
      optionBarsSaved: 0,
      deltaCandlesSaved: 0,
      currentLabel: 'Fetching ${index.label} Spot 1m (${win.fromIst} -> ${win.toIst})...',
      summaryMessage: 'Downloading index spot history...',
    );

    try {
      // 1. Fetch Index Spot 1m candles first so every option candle has exact spot alignment
      final spotToken = spotTokenForIndex(index);
      final rawSpot = await AngelSmartApiEngine.instance.fetchHistoricalCandlesRange1m(
        exchange: index.spotExchange,
        symbolToken: spotToken,
        fromDateIst: win.fromIst,
        toDateIst: win.toIst,
      );
      final parsedSpot = parseAngelCandleRows(rawSpot);
      final spotByMinute = <int, double>{};
      final spotBars = <OneMinEnrichedBar>[];
      for (final s in parsedSpot) {
        final bMs = (s.timestampMs ~/ 60000) * 60000;
        spotByMinute[bMs] = s.close;
        spotBars.add(OneMinEnrichedBar(
          timestampMs: bMs,
          contractId: 'SPOT_${index.dhanSymbol}',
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
        spotSaved = await ForeverDatabase.instance.insertHistoricalBarsIfMissing(spotBars);
      }

      // 2. Fetch each chosen CE/PE contract & reconstruct BS Greeks
      for (final c in contracts) {
        if (_cancelRequested) break;
        progressNotifier.value = BackfillProgressSnapshot(
          isRunning: true,
          completedContracts: done,
          totalContracts: total,
          spotBarsSaved: spotSaved,
          optionBarsSaved: optBarsSaved,
          deltaCandlesSaved: deltaSaved,
          currentLabel: 'Fetching ${c.tradingSymbol} (${done + 1}/$total)...',
          summaryMessage: 'Backfilling $expiryIso strikes...',
        );

        final rawOpt = await AngelSmartApiEngine.instance.fetchHistoricalCandlesRange1m(
          exchange: c.exchangeSegment,
          symbolToken: c.securityId,
          fromDateIst: win.fromIst,
          toDateIst: win.toIst,
        );
        final parsedOpt = parseAngelCandleRows(rawOpt);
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
        done++;
      }

      if (optBarsSaved > 0 || spotSaved > 0) {
        unawaited(AiRecalibrationEngine.instance.recalibrateFromForeverDb());
      }

      final finalSnap = BackfillProgressSnapshot(
        isRunning: false,
        completedContracts: done,
        totalContracts: total,
        spotBarsSaved: spotSaved,
        optionBarsSaved: optBarsSaved,
        deltaCandlesSaved: deltaSaved,
        currentLabel: _cancelRequested ? 'Cancelled by user' : 'Completed',
        summaryMessage:
            '${_cancelRequested ? "Stopped" : "Backfill Complete"} ($expiryIso): +$spotSaved spot bars, +$optBarsSaved option bars, +$deltaSaved Greek delta candles across $done/$total contracts.',
      );
      progressNotifier.value = finalSnap;
      return finalSnap;
    } catch (e, st) {
      AppErrorLogger.record('expiry_historical_backfill', e, st);
      final errSnap = BackfillProgressSnapshot(
        isRunning: false,
        completedContracts: done,
        totalContracts: total,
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
