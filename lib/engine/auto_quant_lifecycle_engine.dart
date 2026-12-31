import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/angel_smartapi_engine.dart';
import '../data/expiry_historical_backfill_engine.dart';
import '../data/forever_db.dart';
import 'ai_recalibration_engine.dart';
import 'kronos_mini_engine.dart';
import 'option_candle_geometry_engine.dart';
import 'option_vwap_ema_engine.dart';
import 'pattern_scorecard_engine.dart';
import 'pre_spike_institutional_engine.dart';
import 'reopen_gap_catchup_engine.dart';
import 'sadhu_ml_engine.dart';

class PreSpikeCalibrationParams {
  final double minIgnitionThreshold; // Self-tuned 62..84
  final double wVolRatio;
  final double wDeltaIv;
  final double wCandleGeom;
  final double wKyleLambda;
  final int scoredCount;
  final double winRate5mPct;
  final double avgNet5mPct;
  final int updatedAtMs;

  const PreSpikeCalibrationParams({
    this.minIgnitionThreshold = 70.0,
    this.wVolRatio = 0.34,
    this.wDeltaIv = 0.28,
    this.wCandleGeom = 0.22,
    this.wKyleLambda = 0.16,
    this.scoredCount = 0,
    this.winRate5mPct = 0.0,
    this.avgNet5mPct = 0.0,
    this.updatedAtMs = 0,
  });

  Map<String, dynamic> toJson() => {
        'minIgnitionThreshold': minIgnitionThreshold,
        'wVolRatio': wVolRatio,
        'wDeltaIv': wDeltaIv,
        'wCandleGeom': wCandleGeom,
        'wKyleLambda': wKyleLambda,
        'scoredCount': scoredCount,
        'winRate5mPct': winRate5mPct,
        'avgNet5mPct': avgNet5mPct,
        'updatedAtMs': updatedAtMs,
      };

  factory PreSpikeCalibrationParams.fromJson(Map<String, dynamic> m) =>
      PreSpikeCalibrationParams(
        minIgnitionThreshold:
            ((m['minIgnitionThreshold'] ?? 70.0) as num).toDouble(),
        wVolRatio: ((m['wVolRatio'] ?? 0.34) as num).toDouble(),
        wDeltaIv: ((m['wDeltaIv'] ?? 0.28) as num).toDouble(),
        wCandleGeom: ((m['wCandleGeom'] ?? 0.22) as num).toDouble(),
        wKyleLambda: ((m['wKyleLambda'] ?? 0.16) as num).toDouble(),
        scoredCount: ((m['scoredCount'] ?? 0) as num).toInt(),
        winRate5mPct: ((m['winRate5mPct'] ?? 0.0) as num).toDouble(),
        avgNet5mPct: ((m['avgNet5mPct'] ?? 0.0) as num).toDouble(),
        updatedAtMs: ((m['updatedAtMs'] ?? 0) as num).toInt(),
      );
}

class PersistedRadarEvent {
  final String eventKey;
  final String eventType; // 'PRE_SPIKE' | 'INST_LONG' | 'SHORT_COVERING' | 'INST_SHORT' | 'LONG_UNWINDING'
  final String indexName;
  final String expiry;
  final int strike;
  final String optionType;
  final String contractId;
  final int minuteBucketMs;
  final double priceLevel;
  final double ignitionScore;
  final double volRatio;
  final double deltaIv;
  final int oiDelta;
  final String tagLabel;
  final String geometryNote;

  const PersistedRadarEvent({
    required this.eventKey,
    required this.eventType,
    required this.indexName,
    required this.expiry,
    required this.strike,
    required this.optionType,
    required this.contractId,
    required this.minuteBucketMs,
    required this.priceLevel,
    required this.ignitionScore,
    required this.volRatio,
    required this.deltaIv,
    required this.oiDelta,
    required this.tagLabel,
    required this.geometryNote,
  });

  bool get isPreSpike => eventType == 'PRE_SPIKE';
  bool get isBullish =>
      eventType == 'PRE_SPIKE' ||
      eventType == 'INST_LONG' ||
      eventType == 'SHORT_COVERING';

  factory PersistedRadarEvent.fromDbRow(DbRow r) => PersistedRadarEvent(
        eventKey: (r['event_key'] ?? '').toString(),
        eventType: (r['event_type'] ?? 'PRE_SPIKE').toString(),
        indexName: (r['index_name'] ?? '').toString(),
        expiry: (r['expiry'] ?? '').toString(),
        strike: (r['strike'] as num?)?.toInt() ?? 0,
        optionType: (r['option_type'] ?? 'CE').toString(),
        contractId: (r['contract_id'] ?? '').toString(),
        minuteBucketMs: (r['minute_bucket_ms'] as num?)?.toInt() ?? 0,
        priceLevel: (r['price_level'] as num?)?.toDouble() ?? 0.0,
        ignitionScore: (r['ignition_score'] as num?)?.toDouble() ?? 0.0,
        volRatio: (r['vol_ratio'] as num?)?.toDouble() ?? 0.0,
        deltaIv: (r['delta_iv'] as num?)?.toDouble() ?? 0.0,
        oiDelta: (r['oi_delta'] as num?)?.toInt() ?? 0,
        tagLabel: (r['tag_label'] ?? '').toString(),
        geometryNote: (r['geometry_note'] ?? '').toString(),
      );
}

class AutoLifecycleStatus {
  final String lastExpiryPurgeDate;
  final int expiredBarsPurged;
  final int postMlBarsPruned;
  final String lastAutoSyncNote;
  final int lastAutoRecalMs;
  final bool autoFetchRunning;

  const AutoLifecycleStatus({
    this.lastExpiryPurgeDate = '',
    this.expiredBarsPurged = 0,
    this.postMlBarsPruned = 0,
    this.lastAutoSyncNote = 'Idle',
    this.lastAutoRecalMs = 0,
    this.autoFetchRunning = false,
  });
}

/// Autonomous Quant Lifecycle & Self-Recalibration Orchestrator (Step 18):
/// 1. Morning / Startup Auto-Purge of EXPIRED expiry raw option history
/// 2. Automatic Smart Incremental Fetch of current expiry 1m candles on app open
/// 3. Autonomous self-recalibration across ALL engines (Kronos, Pre-Spike, AI Recal, Sadhu ML)
/// 4. Post-ML Auto-Cleanup of older trained raw option bars (keeps today's live session & all SPOT bars)
/// 5. Zero-Warmup SQLite Hydration & Persistent History for Pre-Spike Ignition & Inst Footprints
class AutoQuantLifecycleEngine {
  static final AutoQuantLifecycleEngine instance = AutoQuantLifecycleEngine._();
  AutoQuantLifecycleEngine._();

  static const String _kPreSpikeCalKey = 'pre_spike_self_cal_v1';

  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);
  PreSpikeCalibrationParams preSpikeCal = const PreSpikeCalibrationParams();
  AutoLifecycleStatus status = const AutoLifecycleStatus();
  bool autoCleanupAfterMlTrain = true;

  final Map<String, List<PersistedRadarEvent>> _cachedSpikesByIndex = {};
  final Map<String, List<PersistedRadarEvent>> _cachedPrintsByIndex = {};
  final Map<String, int> _lastAutoFetchMsByKey = {};
  int _lastGlobalRecalMs = 0;
  int _lastAutoMlTrainMs = 0;
  String _lastPurgedIstDate = '';
  bool _startupDone = false;
  bool _autoFetchBusy = false;
  bool _autoRecalBusy = false;

  static String todayIstDate({DateTime? nowUtcOverride}) {
    final ist = (nowUtcOverride ?? DateTime.now().toUtc())
        .add(const Duration(hours: 5, minutes: 30));
    return '${ist.year}-${ist.month.toString().padLeft(2, '0')}-${ist.day.toString().padLeft(2, '0')}';
  }

  /// Pure helper (unit-tested): checks if an ISO expiry date (`YYYY-MM-DD`) is strictly expired before today IST.
  static bool isExpiryExpired(String expiryIso, String todayIst) {
    final e = expiryIso.trim();
    final t = todayIst.trim();
    if (e.length < 10 || t.length < 10) return false;
    return e.substring(0, 10).compareTo(t.substring(0, 10)) < 0;
  }

  /// Pure self-calibration rule (unit-tested): adapts Pre-Spike ignition threshold & feature weights
  /// strictly from scored 5m forward outcomes in SQLite (`pattern_forward_scorecard`).
  static PreSpikeCalibrationParams computePreSpikeCalibration({
    required PreSpikeCalibrationParams current,
    required List<DbRow> preSpikeScorecardRows,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    int scored = 0;
    int hits = 0;
    double netSum = 0.0;
    for (final r in preSpikeScorecardRows) {
      if (r['fwd_5m_hit'] == null) continue;
      scored++;
      if (((r['fwd_5m_hit'] as num?)?.toInt() ?? 0) == 1) hits++;
      netSum += (r['fwd_5m_net_pct'] as num?)?.toDouble() ?? 0.0;
    }
    if (scored < 5) {
      return PreSpikeCalibrationParams(
        minIgnitionThreshold: current.minIgnitionThreshold,
        wVolRatio: current.wVolRatio,
        wDeltaIv: current.wDeltaIv,
        wCandleGeom: current.wCandleGeom,
        wKyleLambda: current.wKyleLambda,
        scoredCount: scored,
        winRate5mPct: scored > 0 ? double.parse(((hits / scored) * 100.0).toStringAsFixed(1)) : 0.0,
        avgNet5mPct: scored > 0 ? double.parse((netSum / scored).toStringAsFixed(2)) : 0.0,
        updatedAtMs: ts,
      );
    }

    final wr = (hits / scored) * 100.0;
    final avgNet = netSum / scored;
    double nextThr = current.minIgnitionThreshold;
    double wVol = current.wVolRatio;
    double wIv = current.wDeltaIv;
    double wGeom = current.wCandleGeom;
    double wLam = current.wKyleLambda;

    // Tighten selectivity when false positives hurt net return; relax slightly when edge is strong
    if (avgNet < 0.0 || wr < 45.0) {
      nextThr = (nextThr + 3.0).clamp(62.0, 84.0).toDouble();
      wGeom = (wGeom + 0.03).clamp(0.15, 0.35).toDouble();
      wLam = (wLam + 0.02).clamp(0.10, 0.30).toDouble();
    } else if (avgNet >= 1.5 && wr >= 60.0) {
      nextThr = (nextThr - 1.5).clamp(62.0, 84.0).toDouble();
      wVol = (wVol + 0.02).clamp(0.20, 0.45).toDouble();
    }

    final wSum = wVol + wIv + wGeom + wLam;
    return PreSpikeCalibrationParams(
      minIgnitionThreshold: double.parse(nextThr.toStringAsFixed(1)),
      wVolRatio: double.parse((wVol / wSum).toStringAsFixed(3)),
      wDeltaIv: double.parse((wIv / wSum).toStringAsFixed(3)),
      wCandleGeom: double.parse((wGeom / wSum).toStringAsFixed(3)),
      wKyleLambda: double.parse((wLam / wSum).toStringAsFixed(3)),
      scoredCount: scored,
      winRate5mPct: double.parse(wr.toStringAsFixed(1)),
      avgNet5mPct: double.parse(avgNet.toStringAsFixed(2)),
      updatedAtMs: ts,
    );
  }

  /// Pure simple human-readable Kronos display formatter (unit-tested):
  /// e.g. Last: 25681.4 -> Next: 25694.0 (+12.6 pts) | BULLISH 68%
  static ({String closeLine, String targetLine, String biasLine})
      formatSimpleKronosView(KronosMiniVerdict? v, {double? fallbackSpot}) {
    if (v == null) {
      return (
        closeLine: fallbackSpot != null && fallbackSpot > 0
            ? 'Last Close: ${fallbackSpot.toStringAsFixed(1)}'
            : 'Syncing last close...',
        targetLine: 'Next Est: Waiting candle...',
        biasLine: 'SYNCING',
      );
    }
    final ref = (v.nativeForecast?.refClose ?? 0.0) > 0
        ? v.nativeForecast!.refClose
        : (fallbackSpot ?? 0.0);
    final pred = (v.nativeForecast?.predClose ?? 0.0) > 0
        ? v.nativeForecast!.predClose
        : ref;
    final diff = pred - ref;
    final sign = diff >= 0 ? '+' : '';
    final dirWord = v.bias == KronosMiniBias.bullish
        ? 'BULLISH'
        : (v.bias == KronosMiniBias.bearish ? 'BEARISH' : 'SIDEWAYS');
    return (
      closeLine: 'Last Close: ${ref.toStringAsFixed(1)}',
      targetLine:
          'Next Est: ${pred.toStringAsFixed(1)} ($sign${diff.toStringAsFixed(1)})',
      biasLine: '$dirWord • ${v.confidencePct.toStringAsFixed(0)}%',
    );
  }

  /// Startup zero-warmup hydration + automatic expired-expiry data purge.
  Future<void> onAppStartup() async {
    // Pass 2 Hardening: Hydrate persisted error logs & attach durable SQLite sink
    try {
      final rawErrs = await ForeverDatabase.instance
          .loadMlCalibrationState('app_error_log_v1');
      if (rawErrs != null && rawErrs.isNotEmpty) {
        final decoded = jsonDecode(rawErrs);
        if (decoded is List) {
          final loaded = <TypedErrorRecord>[];
          for (final item in decoded) {
            if (item is Map) {
              loaded.add(
                  TypedErrorRecord.fromJson(Map<String, dynamic>.from(item)));
            }
          }
          AppErrorLogger.hydratePersistedEntries(loaded);
        }
      }
    } catch (_err, _st) {
      AppErrorLogger.record('error_log_hydrate', _err, _st);
    }
    AppErrorLogger.attachPersistenceSink((entries) async {
      await ForeverDatabase.instance.saveMlCalibrationState(
        stateKey: 'app_error_log_v1',
        payloadJson: jsonEncode(entries.map((e) => e.toJson()).toList()),
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    });
    if (_startupDone) return;
    _startupDone = true;
    try {
      // 1. Load saved Pre-Spike self-calibration weights
      final rawCal =
          await ForeverDatabase.instance.loadMlCalibrationState(_kPreSpikeCalKey);
      if (rawCal != null && rawCal.isNotEmpty) {
        final decoded = jsonDecode(rawCal);
        if (decoded is Map) {
          preSpikeCal = PreSpikeCalibrationParams.fromJson(
              Map<String, dynamic>.from(decoded));
        }
      }

      // 2. Instantly hydrate persisted Pre-Spike Ignitions & Institutional Footprints from SQLite
      await _reloadCachedRadarFromDb();

      // 3. Auto-purge expired expiry option bars on morning open
      await _purgeExpiredIfNeeded();

      // 4. Step 23: Attach AppLifecycleState resume observer & cold-reopen gap detector
      await ReopenGapCatchUpEngine.instance.initializeOnStartup(
        onSyncDone: (spotAdded, optAdded, gapMins) async {
          status = AutoLifecycleStatus(
            lastExpiryPurgeDate: status.lastExpiryPurgeDate,
            expiredBarsPurged: status.expiredBarsPurged,
            postMlBarsPruned: status.postMlBarsPruned,
            lastAutoSyncNote: (spotAdded + optAdded) > 0
                ? 'Reopen ${gapMins}m gap synced (+$spotAdded spot, +$optAdded opt)'
                : 'Reopen ${gapMins}m gap checked (up-to-date)',
            lastAutoRecalMs: status.lastAutoRecalMs,
            autoFetchRunning: false,
          );
          versionNotifier.value++;
        },
      );

      versionNotifier.value++;
    } catch (_err, _st) {
      AppErrorLogger.record('auto_quant_lifecycle', _err, _st);
    }
  }

  Future<void> _reloadCachedRadarFromDb() async {
    final rows = await ForeverDatabase.instance.loadPreSpikeRadarHistory(limit: 160);
    _cachedSpikesByIndex.clear();
    _cachedPrintsByIndex.clear();
    for (final r in rows) {
      final ev = PersistedRadarEvent.fromDbRow(r);
      if (ev.isPreSpike) {
        _cachedSpikesByIndex.putIfAbsent(ev.indexName, () => []).add(ev);
      } else {
        _cachedPrintsByIndex.putIfAbsent(ev.indexName, () => []).add(ev);
      }
    }
  }

  Future<void> _purgeExpiredIfNeeded() async {
    final today = todayIstDate();
    if (_lastPurgedIstDate == today) return;
    _lastPurgedIstDate = today;
    final res = await ForeverDatabase.instance.purgeExpiredOptionsData(today);
    status = AutoLifecycleStatus(
      lastExpiryPurgeDate: today,
      expiredBarsPurged: res.barsDeleted + res.deltasDeleted,
      postMlBarsPruned: status.postMlBarsPruned,
      lastAutoSyncNote: (res.barsDeleted + res.deltasDeleted) > 0
          ? 'Purged ${res.barsDeleted} expired option bars ($today)'
          : 'Expired data clean ($today)',
      lastAutoRecalMs: status.lastAutoRecalMs,
      autoFetchRunning: status.autoFetchRunning,
    );
    versionNotifier.value++;
  }

  /// Persists any newly detected live Pre-Spike / Institutional Footprint events to SQLite
  /// and refreshes the zero-warmup RAM cache.
  Future<void> persistLiveRadarEvents(UnderlyingIndex index) async {
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final toSave = <DbRow>[];

      final liveSpikes =
          PreSpikeInstitutionalEngine.instance.preSpikesForIndex(index.label);
      for (final s in liveSpikes) {
        if (s.closePrem <= 0 || s.minuteBucketMs <= 0) continue;
        final optBars = OptionVwapEmaEngine.instance
            .getSessionBars(s.contractId, nowMs: nowMs);
        final geom = OptionCandleGeometryEngine.analyzeSessionBars(optBars);
        final key = 'PS|${s.contractId}|${s.minuteBucketMs}';
        toSave.add({
          'event_key': key,
          'event_type': 'PRE_SPIKE',
          'index_name': index.label,
          'expiry': s.expiry,
          'strike': s.strike,
          'option_type': s.optionType,
          'contract_id': s.contractId,
          'minute_bucket_ms': s.minuteBucketMs,
          'price_level': s.closePrem,
          'ignition_score': s.ignitionScore,
          'vol_ratio': s.volRatio,
          'delta_iv': s.deltaIv,
          'oi_delta': 0,
          'tag_label': 'PRE-SPIKE ${s.ignitionScore.toStringAsFixed(0)}%',
          'geometry_note': geom.signalLabel == 'WARMING GEOM'
              ? ''
              : '${geom.signalLabel} (${geom.compactTag})',
          'created_at_ms': nowMs,
        });
      }

      final livePrints =
          PreSpikeInstitutionalEngine.instance.footprintsForIndex(index.label);
      for (final f in livePrints) {
        if (f.priceLevel <= 0 || f.minuteBucketMs <= 0) continue;
        final eType = f.type == InstitutionalFootprintType.instLong
            ? 'INST_LONG'
            : (f.type == InstitutionalFootprintType.shortCovering
                ? 'SHORT_COVERING'
                : (f.type == InstitutionalFootprintType.instShort
                    ? 'INST_SHORT'
                    : 'LONG_UNWINDING'));
        final key = 'IF|${f.contractId}|${f.minuteBucketMs}|$eType';
        toSave.add({
          'event_key': key,
          'event_type': eType,
          'index_name': index.label,
          'expiry': f.expiry,
          'strike': f.strike,
          'option_type': f.optionType,
          'contract_id': f.contractId,
          'minute_bucket_ms': f.minuteBucketMs,
          'price_level': f.priceLevel,
          'ignition_score': 0.0,
          'vol_ratio': f.volRatio,
          'delta_iv': 0.0,
          'oi_delta': f.oiDelta,
          'tag_label': f.priceTag,
          'geometry_note': '',
          'created_at_ms': nowMs,
        });
      }

      if (toSave.isNotEmpty) {
        final ins = await ForeverDatabase.instance
            .insertPreSpikeRadarLogsIfMissing(toSave);
        if (ins > 0) {
          await _reloadCachedRadarFromDb();
          versionNotifier.value++;
        }
      }
    } catch (_err, _st) {
      AppErrorLogger.record('auto_quant_lifecycle', _err, _st);
    }
  }

  /// Returns merged live + SQLite-hydrated Pre-Spike events (zero warm-up delay on restart!).
  List<PersistedRadarEvent> mergedSpikesForIndex(String indexLabel, {int limit = 4}) {
    final map = <String, PersistedRadarEvent>{};
    for (final c in (_cachedSpikesByIndex[indexLabel] ?? const [])) {
      map['${c.contractId}|${c.minuteBucketMs}'] = c;
    }
    for (final s in PreSpikeInstitutionalEngine.instance.preSpikesForIndex(indexLabel)) {
      map['${s.contractId}|${s.minuteBucketMs}'] = PersistedRadarEvent(
        eventKey: 'PS|${s.contractId}|${s.minuteBucketMs}',
        eventType: 'PRE_SPIKE',
        indexName: indexLabel,
        expiry: s.expiry,
        strike: s.strike,
        optionType: s.optionType,
        contractId: s.contractId,
        minuteBucketMs: s.minuteBucketMs,
        priceLevel: s.closePrem,
        ignitionScore: s.ignitionScore,
        volRatio: s.volRatio,
        deltaIv: s.deltaIv,
        oiDelta: 0,
        tagLabel: 'PRE-SPIKE ${s.ignitionScore.toStringAsFixed(0)}%',
        geometryNote: '',
      );
    }
    final list = map.values.toList()
      ..sort((a, b) => b.minuteBucketMs.compareTo(a.minuteBucketMs));
    return list.take(limit).toList();
  }

  /// Returns merged live + SQLite-hydrated Institutional Footprints (zero warm-up delay!).
  List<PersistedRadarEvent> mergedFootprintsForIndex(String indexLabel, {int limit = 4}) {
    final map = <String, PersistedRadarEvent>{};
    for (final c in (_cachedPrintsByIndex[indexLabel] ?? const [])) {
      map['${c.contractId}|${c.minuteBucketMs}|${c.eventType}'] = c;
    }
    for (final f in PreSpikeInstitutionalEngine.instance.footprintsForIndex(indexLabel)) {
      final eType = f.type == InstitutionalFootprintType.instLong
          ? 'INST_LONG'
          : (f.type == InstitutionalFootprintType.shortCovering
              ? 'SHORT_COVERING'
              : (f.type == InstitutionalFootprintType.instShort
                  ? 'INST_SHORT'
                  : 'LONG_UNWINDING'));
      map['${f.contractId}|${f.minuteBucketMs}|$eType'] = PersistedRadarEvent(
        eventKey: 'IF|${f.contractId}|${f.minuteBucketMs}|$eType',
        eventType: eType,
        indexName: indexLabel,
        expiry: f.expiry,
        strike: f.strike,
        optionType: f.optionType,
        contractId: f.contractId,
        minuteBucketMs: f.minuteBucketMs,
        priceLevel: f.priceLevel,
        ignitionScore: 0.0,
        volRatio: f.volRatio,
        deltaIv: 0.0,
        oiDelta: f.oiDelta,
        tagLabel: f.priceTag,
        geometryNote: '',
      );
    }
    final list = map.values.toList()
      ..sort((a, b) => b.minuteBucketMs.compareTo(a.minuteBucketMs));
    return list.take(limit).toList();
  }

  /// Self-recalibrates Pre-Spike ignition threshold & feature weights from SQLite scorecard.
  Future<PreSpikeCalibrationParams> recalibratePreSpikeFromScorecard() async {
    try {
      final rows = await ForeverDatabase.instance.loadPatternForwardEvents(
        sourceType: 'PRE_SPIKE',
        limit: 300,
      );
      preSpikeCal = computePreSpikeCalibration(
        current: preSpikeCal,
        preSpikeScorecardRows: rows,
      );
      await ForeverDatabase.instance.saveMlCalibrationState(
        stateKey: _kPreSpikeCalKey,
        payloadJson: jsonEncode(preSpikeCal.toJson()),
        updatedAtMs: preSpikeCal.updatedAtMs,
      );
      versionNotifier.value++;
    } catch (_err, _st) {
      AppErrorLogger.record('auto_quant_lifecycle', _err, _st);
    }
    return preSpikeCal;
  }

  /// Runs autonomous recalibration across ALL ML & calibration engines (no manual button needed!).
  Future<void> runAllAutonomousRecalibrations({
    required UnderlyingIndex index,
    required Future<SadhuMlTrainingReport> Function() trainSadhuMlCallback,
    bool forceTrainMl = false,
  }) async {
    if (_autoRecalBusy) return;
    _autoRecalBusy = true;
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      _lastGlobalRecalMs = nowMs;

      await KronosMiniEngine.instance.recalibrateFromLedger();
      await recalibratePreSpikeFromScorecard();
      await AiRecalibrationEngine.instance.recalibrateFromForeverDb();

      // Auto-retrain Sadhu ML (every 3 hours or right after fresh backfill) + auto-cleanup old option history
      if (forceTrainMl || (nowMs - _lastAutoMlTrainMs) >= 3 * 3600000) {
        _lastAutoMlTrainMs = nowMs;
        await trainSadhuMlCallback();
      }

      status = AutoLifecycleStatus(
        lastExpiryPurgeDate: status.lastExpiryPurgeDate,
        expiredBarsPurged: status.expiredBarsPurged,
        postMlBarsPruned: status.postMlBarsPruned,
        lastAutoSyncNote: 'Auto-recalibrated Kronos, Pre-Spike & ML',
        lastAutoRecalMs: nowMs,
        autoFetchRunning: _autoFetchBusy,
      );
      versionNotifier.value++;
    } catch (_err, _st) {
      AppErrorLogger.record('auto_quant_lifecycle', _err, _st);
    } finally {
      _autoRecalBusy = false;
    }
  }

  /// Called on post-ML save to automatically clean up older trained option raw bars while keeping today live.
  Future<int> runPostMlOptionCleanup(UnderlyingIndex index) async {
    if (!autoCleanupAfterMlTrain) return 0;
    final res = await ForeverDatabase.instance.pruneTrainedOptionHistoryKeepToday(
      indexName: index.label,
      todayIstDate: todayIstDate(),
    );
    final total = res.barsDeleted + res.deltasDeleted;
    if (total > 0) {
      status = AutoLifecycleStatus(
        lastExpiryPurgeDate: status.lastExpiryPurgeDate,
        expiredBarsPurged: status.expiredBarsPurged,
        postMlBarsPruned: status.postMlBarsPruned + total,
        lastAutoSyncNote: 'Post-ML cleaned $total old option rows (today kept)',
        lastAutoRecalMs: status.lastAutoRecalMs,
        autoFetchRunning: _autoFetchBusy,
      );
      versionNotifier.value++;
    }
    return total;
  }

  /// Live market sync hook called from AppState:
  /// - Persists Pre-Spike / Inst events to SQLite
  /// - Auto-purges expired expiries when date rolls over
  /// - Auto-fetches current expiry missing 1m candles (Smart Incremental Watermark — 0 duplicates!)
  /// - Auto-recalibrates ALL ML/calibration engines every 15m
  Future<void> onLiveMarketTick({
    required UnderlyingIndex index,
    required double spot,
    required String expiryIso,
    required Future<SadhuMlTrainingReport> Function() trainSadhuMlCallback,
  }) async {
    await persistLiveRadarEvents(index);
    await _purgeExpiredIfNeeded();

    // Step 23: Immediately auto-fill any missed reopen / resume / Doze time gap (>=2m)
    unawaited(ReopenGapCatchUpEngine.instance.onLiveTick(
      index: index,
      spot: spot,
      expiryIso: expiryIso,
    ));

    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // 1. Auto-Fetch current expiry 1m candles automatically in background (throttled every 45m per index+expiry)
    final fetchKey = '${index.label}|$expiryIso';
    final lastFetch = _lastAutoFetchMsByKey[fetchKey] ?? 0;
    if (!_autoFetchBusy &&
        AngelSmartApiEngine.instance.hasValidJwt &&
        spot > 0 &&
        expiryIso.isNotEmpty &&
        !ExpiryHistoricalBackfillEngine.instance.progressNotifier.value.isRunning &&
        (nowMs - lastFetch) >= 45 * 60000) {
      _lastAutoFetchMsByKey[fetchKey] = nowMs;
      unawaited(_runBackgroundAutoExpirySync(
        index: index,
        expiryIso: expiryIso,
        spot: spot,
        trainSadhuMlCallback: trainSadhuMlCallback,
      ));
    }

    // 2. Autonomous periodic self-recalibration across ALL engines every 15 minutes
    if (!_autoRecalBusy && (nowMs - _lastGlobalRecalMs) >= 15 * 60000) {
      unawaited(runAllAutonomousRecalibrations(
        index: index,
        trainSadhuMlCallback: trainSadhuMlCallback,
      ));
    }
  }

  Future<void> _runBackgroundAutoExpirySync({
    required UnderlyingIndex index,
    required String expiryIso,
    required double spot,
    required Future<SadhuMlTrainingReport> Function() trainSadhuMlCallback,
  }) async {
    _autoFetchBusy = true;
    status = AutoLifecycleStatus(
      lastExpiryPurgeDate: status.lastExpiryPurgeDate,
      expiredBarsPurged: status.expiredBarsPurged,
      postMlBarsPruned: status.postMlBarsPruned,
      lastAutoSyncNote: 'Auto-syncing ${index.dhanSymbol} ($expiryIso)...',
      lastAutoRecalMs: status.lastAutoRecalMs,
      autoFetchRunning: true,
    );
    versionNotifier.value++;

    try {
      final rep = await ExpiryHistoricalBackfillEngine.instance.runCurrentExpiryBackfill(
        index: index,
        expiryIso: expiryIso,
        spot: spot,
        halfWindowStrikes: 5,
        tradingDaysBack: 3,
      );
      final added = rep.spotBarsSaved + rep.optionBarsSaved;
      status = AutoLifecycleStatus(
        lastExpiryPurgeDate: status.lastExpiryPurgeDate,
        expiredBarsPurged: status.expiredBarsPurged,
        postMlBarsPruned: status.postMlBarsPruned,
        lastAutoSyncNote: added > 0
            ? 'Auto-synced +${rep.spotBarsSaved} spot, +${rep.optionBarsSaved} opt ($expiryIso)'
            : '${index.dhanSymbol} ($expiryIso) already up-to-date',
        lastAutoRecalMs: status.lastAutoRecalMs,
        autoFetchRunning: false,
      );
      versionNotifier.value++;

      // Right after new expiry data lands, automatically retrain ML & recalibrate all models!
      if (rep.optionBarsSaved >= 40) {
        await runAllAutonomousRecalibrations(
          index: index,
          trainSadhuMlCallback: trainSadhuMlCallback,
          forceTrainMl: true,
        );
      }
    } catch (_err, _st) {
      AppErrorLogger.record('auto_quant_lifecycle', _err, _st);
    } finally {
      _autoFetchBusy = false;
      versionNotifier.value++;
    }
  }
}
