import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../core/app_error_logger.dart';
import '../data/forever_db.dart';

typedef CalibJson = Map<String, dynamic>;

class PersistedCalibrationSnapshot {
  final String schemaVersion;
  final String modelVersion;
  final int lastWatermarkMs;
  final int cumulativeBarsProcessed;
  final int cumulativeOosN;
  final int closedEvalTrades;
  final double oosWinRatePct;
  final double oosCiLower;
  final double oosCiUpper;
  final double brierScore;
  final Map<String, double> weights;
  final int savedAtMs;

  const PersistedCalibrationSnapshot({
    this.schemaVersion = 'CALIBRATION_FP64_V1',
    required this.modelVersion,
    required this.lastWatermarkMs,
    required this.cumulativeBarsProcessed,
    required this.cumulativeOosN,
    required this.closedEvalTrades,
    required this.oosWinRatePct,
    required this.oosCiLower,
    required this.oosCiUpper,
    required this.brierScore,
    required this.weights,
    required this.savedAtMs,
  });

  CalibJson toJson() => {
        'schema_version': schemaVersion,
        'model_version': modelVersion,
        'last_watermark_ms': lastWatermarkMs,
        'cumulative_bars_processed': cumulativeBarsProcessed,
        'cumulative_oos_n': cumulativeOosN,
        'closed_eval_trades': closedEvalTrades,
        'oos_win_rate_pct': oosWinRatePct,
        'oos_ci_lower': oosCiLower,
        'oos_ci_upper': oosCiUpper,
        'brier_score': brierScore,
        'weights': weights,
        'saved_at_ms': savedAtMs,
      };

  static PersistedCalibrationSnapshot? fromJson(CalibJson m) {
    try {
      final rawW = m['weights'];
      final parsedWeights = <String, double>{};
      if (rawW is Map) {
        rawW.forEach((k, v) {
          if (v is num) parsedWeights[k.toString()] = v.toDouble();
        });
      }
      return PersistedCalibrationSnapshot(
        schemaVersion:
            (m['schema_version'] ?? 'CALIBRATION_FP64_V1').toString(),
        modelVersion: (m['model_version'] ?? '').toString(),
        lastWatermarkMs: (m['last_watermark_ms'] as num?)?.toInt() ?? 0,
        cumulativeBarsProcessed:
            (m['cumulative_bars_processed'] as num?)?.toInt() ?? 0,
        cumulativeOosN: (m['cumulative_oos_n'] as num?)?.toInt() ?? 0,
        closedEvalTrades: (m['closed_eval_trades'] as num?)?.toInt() ?? 0,
        oosWinRatePct: (m['oos_win_rate_pct'] as num?)?.toDouble() ?? 50.0,
        oosCiLower: (m['oos_ci_lower'] as num?)?.toDouble() ?? 0.0,
        oosCiUpper: (m['oos_ci_upper'] as num?)?.toDouble() ?? 100.0,
        brierScore: (m['brier_score'] as num?)?.toDouble() ?? 0.25,
        weights: parsedWeights,
        savedAtMs: (m['saved_at_ms'] as num?)?.toInt() ?? 0,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('ml_calibration_store', _err, _st);
      return null;
    }
  }
}

/// Permanent append-only phone storage for Evaluation History (Entry/SL/TP/Outcome) & FP64 ML Calibration State.
class MlCalibrationStore {
  static final MlCalibrationStore instance = MlCalibrationStore._();
  MlCalibrationStore._();

  static const String _kMainStateKey = 'sadhu_ml_calibration_v1';

  PersistedCalibrationSnapshot? lastLoadedSnapshot;

  static String formatIstDate(int epochMs) {
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    final mm = ist.month.toString().padLeft(2, '0');
    final dd = ist.day.toString().padLeft(2, '0');
    return '${ist.year}-$mm-$dd';
  }

  Future<Directory?> _permanentDir() async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory(p.join(docs.path, 'sadhu_ml_permanent'));
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } catch (_err, _st) {
      AppErrorLogger.record('ml_calibration_store', _err, _st);
      return null;
    }
  }

  Future<void> saveCalibration(PersistedCalibrationSnapshot snap) async {
    lastLoadedSnapshot = snap;
    final payload = jsonEncode(snap.toJson());
    await ForeverDatabase.instance.saveMlCalibrationState(
      stateKey: _kMainStateKey,
      payloadJson: payload,
      updatedAtMs: snap.savedAtMs,
    );
    try {
      final dir = await _permanentDir();
      if (dir != null) {
        final file = File(p.join(dir.path, 'calibration_state.json'));
        await file.writeAsString(payload, flush: true);
      }
    } catch (_err, _st) {
      AppErrorLogger.record('ml_calibration_store', _err, _st);
    }
  }

  Future<PersistedCalibrationSnapshot?> loadCalibration() async {
    try {
      final dbRaw =
          await ForeverDatabase.instance.loadMlCalibrationState(_kMainStateKey);
      if (dbRaw != null && dbRaw.isNotEmpty) {
        final decoded = jsonDecode(dbRaw);
        if (decoded is CalibJson) {
          final parsed = PersistedCalibrationSnapshot.fromJson(decoded);
          if (parsed != null) {
            lastLoadedSnapshot = parsed;
            return parsed;
          }
        }
      }

      final dir = await _permanentDir();
      if (dir != null) {
        final file = File(p.join(dir.path, 'calibration_state.json'));
        if (await file.exists()) {
          final txt = await file.readAsString();
          final decoded = jsonDecode(txt);
          if (decoded is CalibJson) {
            final parsed = PersistedCalibrationSnapshot.fromJson(decoded);
            if (parsed != null) {
              lastLoadedSnapshot = parsed;
              return parsed;
            }
          }
        }
      }
    } catch (_err, _st) {
      AppErrorLogger.record('ml_calibration_store', _err, _st);
    }
    return lastLoadedSnapshot;
  }

  Future<void> recordEvaluationEntry({
    required String evalId,
    required int timestampMs,
    required String indexName,
    required String expiry,
    required int strike,
    required String optionType,
    required String symbolToken,
    required String mode,
    required String side,
    required int quantity,
    required double entryPrice,
    double? vwapAtEntry,
    double? ema6AtEntry,
    double? ema9AtEntry,
    double? deltaAtEntry,
    String? kronosBias,
    double? kronosConfidence,
    double? slPrice,
    double? tpPrice,
    double? trailingStep,
    String? notes,
  }) async {
    final row = <String, dynamic>{
      'eval_id': evalId,
      'timestamp_ms': timestampMs,
      'ist_date': formatIstDate(timestampMs),
      'index_name': indexName,
      'expiry': expiry,
      'strike': strike,
      'option_type': optionType,
      'symbol_token': symbolToken,
      'mode': mode,
      'side': side,
      'quantity': quantity,
      'entry_price': entryPrice,
      'vwap_at_entry': vwapAtEntry,
      'ema6_at_entry': ema6AtEntry,
      'ema9_at_entry': ema9AtEntry,
      'delta_at_entry': deltaAtEntry,
      'kronos_bias': kronosBias,
      'kronos_confidence': kronosConfidence,
      'sl_price': slPrice,
      'tp_price': tpPrice,
      'trailing_step': trailingStep,
      'exit_price': null,
      'pnl_inr': null,
      'outcome_status': 'OPEN',
      'closed_at_ms': null,
      'notes': notes,
    };
    await ForeverDatabase.instance.upsertEvaluationHistory(row);
    await _appendLedgerJsonl({'event': 'ENTRY', ...row});
  }

  Future<void> recordEvaluationExit({
    required String evalId,
    required double exitPrice,
    required double pnlInr,
    required String outcomeStatus,
    required int closedAtMs,
    String? notes,
  }) async {
    await ForeverDatabase.instance.updateEvaluationOutcome(
      evalId: evalId,
      exitPrice: exitPrice,
      pnlInr: pnlInr,
      outcomeStatus: outcomeStatus,
      closedAtMs: closedAtMs,
      notes: notes,
    );
    await _appendLedgerJsonl({
      'event': 'EXIT',
      'eval_id': evalId,
      'exit_price': exitPrice,
      'pnl_inr': pnlInr,
      'outcome_status': outcomeStatus,
      'closed_at_ms': closedAtMs,
      'notes': notes,
    });
  }

  Future<void> _appendLedgerJsonl(CalibJson event) async {
    try {
      final dir = await _permanentDir();
      if (dir == null) return;
      final file = File(p.join(dir.path, 'evaluation_ledger.jsonl'));
      await file.writeAsString('${jsonEncode(event)}\n', mode: FileMode.append);
    } catch (_err, _st) {
      AppErrorLogger.record('ml_calibration_store', _err, _st);
    }
  }

  Future<CalibJson> getPermanentStorageSummary() async {
    final totalEval =
        await ForeverDatabase.instance.getEvaluationHistoryCount();
    final closedEval = await ForeverDatabase.instance
        .getEvaluationHistoryCount(closedOnly: true);
    final candleDeltas =
        await ForeverDatabase.instance.getOptionCandleDeltaCount();
    final dir = await _permanentDir();
    return {
      'total_evaluations': totalEval,
      'closed_evaluations': closedEval,
      'candle_deltas': candleDeltas,
      'calibration_saved_ms': lastLoadedSnapshot?.savedAtMs ?? 0,
      'permanent_dir': dir?.path ?? '',
    };
  }
}
