import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/forever_db.dart';
import '../data/instrument_master_service.dart';
import '../data/option_chain_recorder.dart';
import '../data/participant_oi_engine.dart';

class MonthlyStrikePositionPoint {
  final int strike;
  final String optionType; // 'CE' | 'PE'
  final int currentOiLots;
  final int oiChangeLots; // vs previous session close or today open
  final double currentLtp;
  final double priceChangePts;
  final String positioningTag; // 'CE SHORT ADD-ON' | 'PE SHORT ADD-ON' | 'CE LONG ADD-ON' | 'PE LONG ADD-ON' | 'REDUCING / COVERING' | 'CONTINUING'
  final String directionalBias; // 'BULLISH' | 'BEARISH' | 'NEUTRAL'

  const MonthlyStrikePositionPoint({
    required this.strike,
    required this.optionType,
    required this.currentOiLots,
    required this.oiChangeLots,
    required this.currentLtp,
    required this.priceChangePts,
    required this.positioningTag,
    required this.directionalBias,
  });
}

class ParticipantCycleShift {
  final String participant; // 'FII' | 'Pro' | 'DII' | 'Client'
  final int latestFutLong;
  final int latestFutShort;
  final int latestCallLong;
  final int latestCallShort;
  final int latestPutLong;
  final int latestPutShort;
  final int delta1dNetFut;
  final int delta1dCallLong;
  final int delta1dCallShort;
  final int delta1dPutLong;
  final int delta1dPutShort;
  final int deltaCycleNetFut;
  final int deltaCycleCallLong;
  final int deltaCycleCallShort;
  final int deltaCyclePutLong;
  final int deltaCyclePutShort;
  final int trackedDays;
  final String postureLabel; // 'ADDING BULLISH' | 'CONTINUING BULLISH' | 'ADDING BEARISH' | 'REDUCING / UNWINDING' | 'MIXED / HEDGED'

  const ParticipantCycleShift({
    required this.participant,
    required this.latestFutLong,
    required this.latestFutShort,
    required this.latestCallLong,
    required this.latestCallShort,
    required this.latestPutLong,
    required this.latestPutShort,
    required this.delta1dNetFut,
    required this.delta1dCallLong,
    required this.delta1dCallShort,
    required this.delta1dPutLong,
    required this.delta1dPutShort,
    required this.deltaCycleNetFut,
    required this.deltaCycleCallLong,
    required this.deltaCycleCallShort,
    required this.deltaCyclePutLong,
    required this.deltaCyclePutShort,
    required this.trackedDays,
    required this.postureLabel,
  });

  int get netFut => latestFutLong - latestFutShort;
  int get netCalls => latestCallLong - latestCallShort;
  int get netPuts => latestPutLong - latestPutShort;
  double get futLongRatioPct {
    final tot = latestFutLong + latestFutShort;
    return tot > 0 ? (latestFutLong / tot) * 100.0 : 50.0;
  }
}

class MonthlyInstitutionalSnapshot {
  final String indexLabel;
  final String monthlyExpiryIso;
  final double spotPrice;
  final double? monthlyFuturesPrice;
  final double? futuresBasisPts;
  final int totalMonthlyCeOi;
  final int totalMonthlyPeOi;
  final int netMonthlyCeOiDelta;
  final int netMonthlyPeOiDelta;
  final double monthlyPcr;
  final String chainActionVerdict; // 'CONTINUING BULLISH' | 'ADDING BULLISH' | 'ADDING BEARISH' | 'REDUCING / UNWINDING' | 'NEUTRAL / COLLECTING'
  final String combinedHeadline;
  final List<MonthlyStrikePositionPoint> topActiveStrikes;
  final ParticipantCycleShift? fiiShift;
  final ParticipantCycleShift? proShift;
  final int nseCycleDaysStored;
  final String latestNseDate;
  final int updatedAtMs;

  const MonthlyInstitutionalSnapshot({
    required this.indexLabel,
    required this.monthlyExpiryIso,
    required this.spotPrice,
    required this.monthlyFuturesPrice,
    required this.futuresBasisPts,
    required this.totalMonthlyCeOi,
    required this.totalMonthlyPeOi,
    required this.netMonthlyCeOiDelta,
    required this.netMonthlyPeOiDelta,
    required this.monthlyPcr,
    required this.chainActionVerdict,
    required this.combinedHeadline,
    required this.topActiveStrikes,
    required this.fiiShift,
    required this.proShift,
    required this.nseCycleDaysStored,
    required this.latestNseDate,
    required this.updatedAtMs,
  });

  bool get hasMonthlyChainData => totalMonthlyCeOi > 0 || totalMonthlyPeOi > 0;
  bool get hasParticipantHistory => fiiShift != null || proShift != null;

  static MonthlyInstitutionalSnapshot collecting(String indexLabel) =>
      MonthlyInstitutionalSnapshot(
        indexLabel: indexLabel,
        monthlyExpiryIso: '',
        spotPrice: 0.0,
        monthlyFuturesPrice: null,
        futuresBasisPts: null,
        totalMonthlyCeOi: 0,
        totalMonthlyPeOi: 0,
        netMonthlyCeOiDelta: 0,
        netMonthlyPeOiDelta: 0,
        monthlyPcr: 0.0,
        chainActionVerdict: 'COLLECTING',
        combinedHeadline: 'Waiting for Monthly Expiry chain & NSE FII/Pro cycle data...',
        topActiveStrikes: const [],
        fiiShift: null,
        proShift: null,
        nseCycleDaysStored: 0,
        latestNseDate: '',
        updatedAtMs: 0,
      );
}

/// Tracks Institutional Positioning specifically in the CURRENT MONTHLY EXPIRY & Monthly Futures
/// combined with multi-day Official NSE Participant-Wise OI (FII & Pro exact contracts).
class MonthlyInstitutionalTrackerEngine {
  static final MonthlyInstitutionalTrackerEngine instance =
      MonthlyInstitutionalTrackerEngine._();
  MonthlyInstitutionalTrackerEngine._();

  final Map<UnderlyingIndex, MonthlyInstitutionalSnapshot> _latestByIndex = {};
  final Map<UnderlyingIndex, int> _lastRefreshMs = {};
  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);
  bool _syncingCycle = false;

  bool get isSyncingCycle => _syncingCycle;

  MonthlyInstitutionalSnapshot latestFor(UnderlyingIndex index) =>
      _latestByIndex[index] ??
      MonthlyInstitutionalSnapshot.collecting(index.label);

  static String formatCompactContracts(int n) {
    final abs = n.abs();
    final sign = n < 0 ? '-' : '';
    if (abs >= 100000) return '$sign${(abs / 100000.0).toStringAsFixed(2)}L';
    if (abs >= 1000) return '$sign${(abs / 1000.0).toStringAsFixed(1)}k';
    return '$n';
  }

  static String formatSignedCompact(int n) {
    final prefix = n > 0 ? '+' : '';
    return '$prefix${formatCompactContracts(n)}';
  }

  /// Resolves the Current Monthly Expiry ISO date (last expiry of the earliest active month).
  /// Example: ['2026-12-10', '2026-12-17', '2026-12-24', '2026-12-31', '2027-01-28'] -> '2026-12-31'.
  static String? resolveCurrentMonthlyExpiry(List<String> sortedExpiriesIso) {
    final valid = sortedExpiriesIso
        .map((e) => e.trim())
        .where((e) => e.length >= 10)
        .toList()
      ..sort();
    if (valid.isEmpty) return null;

    final firstYearMonth = valid.first.substring(0, 7); // YYYY-MM
    String monthly = valid.first;
    for (final exp in valid) {
      if (exp.startsWith(firstYearMonth)) {
        monthly = exp; // Latest expiry in the active month = Monthly Expiry
      } else {
        break;
      }
    }
    return monthly;
  }

  /// Pure strike-level institutional positioning classifier (Price Δ × OI Δ on Monthly Expiry).
  static MonthlyStrikePositionPoint classifyMonthlyStrike({
    required int strike,
    required String optionType, // 'CE' | 'PE'
    required int currentOiLots,
    required int baselineOiLots,
    required double currentLtp,
    required double baselineLtp,
  }) {
    final oiDelta = currentOiLots - baselineOiLots;
    final pxDelta = currentLtp - baselineLtp;
    final oiPct = baselineOiLots > 0 ? (oiDelta / baselineOiLots) * 100.0 : 0.0;
    final isCe = optionType.toUpperCase() == 'CE';

    String tag = 'CONTINUING';
    String bias = 'NEUTRAL';

    if (oiDelta > 0 && oiPct >= 2.5) {
      if (pxDelta >= 0.25) {
        tag = isCe ? 'CE LONG ADD-ON' : 'PE LONG ADD-ON';
        bias = isCe ? 'BULLISH' : 'BEARISH';
      } else {
        tag = isCe ? 'CE SHORT ADD-ON' : 'PE SHORT ADD-ON';
        bias = isCe ? 'BEARISH' : 'BULLISH';
      }
    } else if (oiDelta < 0 && oiPct <= -2.5) {
      if (pxDelta >= 0.25) {
        tag = isCe ? 'CE COVERING (REDUCE)' : 'PE COVERING (REDUCE)';
        bias = isCe ? 'BULLISH' : 'BEARISH';
      } else {
        tag = isCe ? 'CE LONG EXIT (REDUCE)' : 'PE LONG EXIT (REDUCE)';
        bias = isCe ? 'BEARISH' : 'BULLISH';
      }
    } else {
      // Holding / Continuing existing monthly OI
      tag = isCe ? 'CE CONTINUING' : 'PE CONTINUING';
      bias = 'NEUTRAL';
    }

    return MonthlyStrikePositionPoint(
      strike: strike,
      optionType: isCe ? 'CE' : 'PE',
      currentOiLots: currentOiLots,
      oiChangeLots: oiDelta,
      currentLtp: currentLtp,
      priceChangePts: double.parse(pxDelta.toStringAsFixed(2)),
      positioningTag: tag,
      directionalBias: bias,
    );
  }

  /// Pure evaluator for multi-day Official NSE Participant-Wise OI (exact FII / Pro contracts).
  static ParticipantCycleShift? computeParticipantCycleShift({
    required String participantKey, // 'FII' | 'PRO'
    required List<DbRow> historyRowsOldestFirst,
  }) {
    final upperKey = participantKey.toUpperCase();
    final rows = historyRowsOldestFirst
        .where((r) => (r['participant'] ?? '').toString().toUpperCase() == upperKey)
        .toList();
    if (rows.isEmpty) return null;

    int toI(DbRow r, String k) => (r[k] as num?)?.toInt() ?? 0;

    final first = rows.first;
    final latest = rows.last;
    final prev = rows.length >= 2 ? rows[rows.length - 2] : latest;

    final lFutL = toI(latest, 'fut_index_long');
    final lFutS = toI(latest, 'fut_index_short');
    final lCallL = toI(latest, 'opt_call_long');
    final lCallS = toI(latest, 'opt_call_short');
    final lPutL = toI(latest, 'opt_put_long');
    final lPutS = toI(latest, 'opt_put_short');

    final pNetFut = toI(prev, 'fut_index_long') - toI(prev, 'fut_index_short');
    final fNetFut = toI(first, 'fut_index_long') - toI(first, 'fut_index_short');
    final lNetFut = lFutL - lFutS;

    final d1Fut = lNetFut - pNetFut;
    final d1CL = lCallL - toI(prev, 'opt_call_long');
    final d1CS = lCallS - toI(prev, 'opt_call_short');
    final d1PL = lPutL - toI(prev, 'opt_put_long');
    final d1PS = lPutS - toI(prev, 'opt_put_short');

    final dCycFut = lNetFut - fNetFut;
    final dCycCL = lCallL - toI(first, 'opt_call_long');
    final dCycCS = lCallS - toI(first, 'opt_call_short');
    final dCycPL = lPutL - toI(first, 'opt_put_long');
    final dCycPS = lPutS - toI(first, 'opt_put_short');

    // Net Bullish Pressure = Call Longs + Put Shorts + Net Futures - Call Shorts - Put Longs
    final bullAdd1d = (d1CL + d1PS + d1Fut) - (d1CS + d1PL);
    final bullAddCycle = (dCycCL + dCycPS + dCycFut) - (dCycCS + dCycPL);
    final totalAbsDelta1d =
        d1CL.abs() + d1CS.abs() + d1PL.abs() + d1PS.abs() + d1Fut.abs();

    String posture = 'CONTINUING / HOLDING';
    if (rows.length == 1) {
      final netOptBull = (lCallL + lPutS) - (lCallS + lPutL);
      posture = (lNetFut > 0 && netOptBull > 0)
          ? 'BULLISH POSITIONED'
          : ((lNetFut < 0 && netOptBull < 0)
              ? 'BEARISH POSITIONED'
              : 'MIXED / HEDGED');
    } else if (bullAdd1d > 15000 && bullAddCycle >= 0) {
      posture = 'ADDING BULLISH';
    } else if (bullAdd1d < -15000 && bullAddCycle <= 0) {
      posture = 'ADDING BEARISH';
    } else if (bullAdd1d > 15000 && bullAddCycle < 0) {
      posture = 'REDUCING SHORTS (COVERING)';
    } else if (bullAdd1d < -15000 && bullAddCycle > 0) {
      posture = 'REDUCING LONGS (BOOKING)';
    } else if (totalAbsDelta1d < 20000) {
      final netBias = (lCallL + lPutS + lNetFut) - (lCallS + lPutL);
      posture = netBias >= 0 ? 'CONTINUING BULLISH' : 'CONTINUING BEARISH';
    } else {
      posture = 'MIXED / HEDGED';
    }

    return ParticipantCycleShift(
      participant: upperKey == 'PRO' ? 'Pro' : upperKey,
      latestFutLong: lFutL,
      latestFutShort: lFutS,
      latestCallLong: lCallL,
      latestCallShort: lCallS,
      latestPutLong: lPutL,
      latestPutShort: lPutS,
      delta1dNetFut: d1Fut,
      delta1dCallLong: d1CL,
      delta1dCallShort: d1CS,
      delta1dPutLong: d1PL,
      delta1dPutShort: d1PS,
      deltaCycleNetFut: dCycFut,
      deltaCycleCallLong: dCycCL,
      deltaCycleCallShort: dCycCS,
      deltaCyclePutLong: dCycPL,
      deltaCyclePutShort: dCycPS,
      trackedDays: rows.length,
      postureLabel: posture,
    );
  }

  /// Evaluates live Monthly Expiry chain + Monthly Futures + SQLite multi-day NSE Participant OI.
  Future<MonthlyInstitutionalSnapshot> refreshForIndex({
    required UnderlyingIndex index,
    required double spot,
    bool force = false,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final prevMs = _lastRefreshMs[index] ?? 0;
    if (!force && (nowMs - prevMs) < 15000 && _latestByIndex.containsKey(index)) {
      return _latestByIndex[index]!;
    }
    _lastRefreshMs[index] = nowMs;

    try {
      final master = InstrumentMasterService.instance;
      final expiries = master.getExpiriesForIndex(index);
      final monthlyExp = resolveCurrentMonthlyExpiry(expiries) ?? '';
      final istDate = OptionChainRecorder.formatIstDate(nowMs);

      // 1. Pull live Monthly Expiry strikes & Monthly Futures from OptionChainRecorder
      final liveMonthlyPoints = monthlyExp.isNotEmpty
          ? OptionChainRecorder.instance.getLiveMonthlyChainPoints(
              index: index,
              monthlyExpiryIso: monthlyExp,
            )
          : const <DbRow>[];
      final futPrice = OptionChainRecorder.instance.latestFuturePriceFor(index);
      final futBasis = (futPrice != null && futPrice > 0 && spot > 0)
          ? double.parse((futPrice - spot).toStringAsFixed(2))
          : null;

      // Save live monthly checkpoints into SQLite ledger
      if (liveMonthlyPoints.isNotEmpty && monthlyExp.isNotEmpty) {
        final toPersist = <DbRow>[];
        for (final pt in liveMonthlyPoints) {
          final st = (pt['strike'] as num?)?.toInt() ?? 0;
          final ot = (pt['option_type'] ?? '').toString();
          final oi = (pt['oi_lots'] as num?)?.toInt() ?? 0;
          final ltp = (pt['ltp'] as num?)?.toDouble() ?? 0.0;
          if (st <= 0 || ot.isEmpty) continue;
          toPersist.add({
            'row_key': '${istDate}|${index.label}|$monthlyExp|$st|$ot',
            'ist_date': istDate,
            'index_name': index.label,
            'monthly_expiry': monthlyExp,
            'strike': st,
            'option_type': ot,
            'open_oi_lots': oi,
            'latest_oi_lots': oi,
            'open_ltp': ltp,
            'latest_ltp': ltp,
            'spot_price': spot,
            'futures_price': futPrice ?? 0.0,
            'updated_at_ms': nowMs,
          });
        }
        if (toPersist.isNotEmpty) {
          await ForeverDatabase.instance.upsertMonthlyExpiryOiSnapshots(toPersist);
        }
      }

      // 2. Compare latest Monthly Expiry strike OI vs prior day close (or today's open)
      final historyRows = monthlyExp.isNotEmpty
          ? await ForeverDatabase.instance.loadMonthlyExpiryOiHistory(
              indexName: index.label,
              monthlyExpiry: monthlyExp,
            )
          : const <DbRow>[];

      final byStrikeSide = <String, List<DbRow>>{};
      for (final r in historyRows) {
        final k = '${r['strike']}|${r['option_type']}';
        byStrikeSide.putIfAbsent(k, () => <DbRow>[]).add(r);
      }

      int totCeOi = 0, totPeOi = 0, netCeDelta = 0, netPeDelta = 0;
      int bullStrikeScore = 0, bearStrikeScore = 0, reduceCount = 0, addCount = 0;
      final points = <MonthlyStrikePositionPoint>[];

      for (final list in byStrikeSide.values) {
        if (list.isEmpty) continue;
        final latest = list.last;
        final prevDay = list.length >= 2 ? list[list.length - 2] : null;
        final st = (latest['strike'] as num?)?.toInt() ?? 0;
        final ot = (latest['option_type'] ?? 'CE').toString().toUpperCase();
        final curOi = (latest['latest_oi_lots'] as num?)?.toInt() ?? 0;
        final baseOi = prevDay != null
            ? ((prevDay['latest_oi_lots'] as num?)?.toInt() ?? curOi)
            : ((latest['open_oi_lots'] as num?)?.toInt() ?? curOi);
        final curLtp = (latest['latest_ltp'] as num?)?.toDouble() ?? 0.0;
        final baseLtp = prevDay != null
            ? ((prevDay['latest_ltp'] as num?)?.toDouble() ?? curLtp)
            : ((latest['open_ltp'] as num?)?.toDouble() ?? curLtp);

        final p = classifyMonthlyStrike(
          strike: st,
          optionType: ot,
          currentOiLots: curOi,
          baselineOiLots: baseOi,
          currentLtp: curLtp,
          baselineLtp: baseLtp,
        );
        points.add(p);

        if (ot == 'CE') {
          totCeOi += curOi;
          netCeDelta += p.oiChangeLots;
        } else {
          totPeOi += curOi;
          netPeDelta += p.oiChangeLots;
        }
        if (p.directionalBias == 'BULLISH') bullStrikeScore += p.oiChangeLots.abs() + 1;
        if (p.directionalBias == 'BEARISH') bearStrikeScore += p.oiChangeLots.abs() + 1;
        if (p.positioningTag.contains('ADD-ON')) addCount++;
        if (p.positioningTag.contains('REDUCE')) reduceCount++;
      }

      points.sort((a, b) {
        final dCmp = b.oiChangeLots.abs().compareTo(a.oiChangeLots.abs());
        if (dCmp != 0) return dCmp;
        return b.currentOiLots.compareTo(a.currentOiLots);
      });
      final topStrikes = points.take(4).toList();
      final monthlyPcr = totCeOi > 0 ? (totPeOi / totCeOi.toDouble()) : 0.0;

      String chainVerdict = 'COLLECTING';
      if (totCeOi > 0 || totPeOi > 0) {
        if (reduceCount > addCount && reduceCount >= 2) {
          chainVerdict = 'REDUCING / UNWINDING';
        } else if (bullStrikeScore > (bearStrikeScore * 1.25) && addCount > 0) {
          chainVerdict = 'ADDING BULLISH';
        } else if (bearStrikeScore > (bullStrikeScore * 1.25) && addCount > 0) {
          chainVerdict = 'ADDING BEARISH';
        } else if (monthlyPcr >= 1.05) {
          chainVerdict = 'CONTINUING BULLISH';
        } else if (monthlyPcr > 0 && monthlyPcr <= 0.90) {
          chainVerdict = 'CONTINUING BEARISH';
        } else {
          chainVerdict = 'CONTINUING / BALANCED';
        }
      }

      // 3. Load multi-day Official NSE Participant-Wise OI (FII & Pro exact contracts)
      final partRows = await ForeverDatabase.instance.loadParticipantOiHistory(
        maxDays: 22,
      );
      final fiiShift = computeParticipantCycleShift(
        participantKey: 'FII',
        historyRowsOldestFirst: partRows,
      );
      final proShift = computeParticipantCycleShift(
        participantKey: 'PRO',
        historyRowsOldestFirst: partRows,
      );
      final uniqueDates = partRows
          .map((r) => (r['ist_date'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toSet();
      final latestNseDate = partRows.isNotEmpty
          ? (partRows.last['trading_date_label'] ?? partRows.last['ist_date'] ?? '').toString()
          : '';

      final headlineParts = <String>[];
      if (monthlyExp.isNotEmpty) {
        headlineParts.add('Monthly $monthlyExp: $chainVerdict');
      }
      if (fiiShift != null) {
        headlineParts.add('FII ${fiiShift.postureLabel}');
      }
      if (proShift != null) {
        headlineParts.add('Pro ${proShift.postureLabel}');
      }
      final headline = headlineParts.isEmpty
          ? 'Waiting for Monthly Expiry chain & NSE FII/Pro cycle data...'
          : headlineParts.join(' • ');

      final snap = MonthlyInstitutionalSnapshot(
        indexLabel: index.label,
        monthlyExpiryIso: monthlyExp,
        spotPrice: spot,
        monthlyFuturesPrice: futPrice,
        futuresBasisPts: futBasis,
        totalMonthlyCeOi: totCeOi,
        totalMonthlyPeOi: totPeOi,
        netMonthlyCeOiDelta: netCeDelta,
        netMonthlyPeOiDelta: netPeDelta,
        monthlyPcr: double.parse(monthlyPcr.toStringAsFixed(2)),
        chainActionVerdict: chainVerdict,
        combinedHeadline: headline,
        topActiveStrikes: topStrikes,
        fiiShift: fiiShift,
        proShift: proShift,
        nseCycleDaysStored: uniqueDates.length,
        latestNseDate: latestNseDate,
        updatedAtMs: nowMs,
      );

      _latestByIndex[index] = snap;
      versionNotifier.value++;
      return snap;
    } catch (_err, _st) {
      AppErrorLogger.record('monthly_institutional_tracker', _err, _st);
      return latestFor(index);
    }
  }

  /// Syncs missing NSE Official Participant-Wise OI EOD CSVs across the current monthly cycle (~18 trading days).
  Future<int> syncMonthlyParticipantCycle({
    required UnderlyingIndex activeIndex,
    required double activeSpot,
    int maxTradingDays = 18,
  }) async {
    if (_syncingCycle) return 0;
    _syncingCycle = true;
    versionNotifier.value++;
    try {
      final saved = await ParticipantOiEngine.instance
          .backfillMonthlyCycleHistory(maxTradingDays: maxTradingDays);
      await refreshForIndex(index: activeIndex, spot: activeSpot, force: true);
      return saved;
    } catch (_err, _st) {
      AppErrorLogger.record('monthly_institutional_tracker', _err, _st);
      return 0;
    } finally {
      _syncingCycle = false;
      versionNotifier.value++;
    }
  }
}
