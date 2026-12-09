import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../core/app_error_logger.dart';
import '../data/forever_db.dart';
import 'ai_recalibration_engine.dart';
import 'ml_calibration_store.dart';
import 'sadhu_ml_engine.dart';

typedef VaultJson = Map<String, dynamic>;

class VaultActionResult {
  final bool success;
  final bool cancelled;
  final String message;
  final String? location;
  final Map<String, int> counts;

  const VaultActionResult({
    required this.success,
    this.cancelled = false,
    required this.message,
    this.location,
    this.counts = const {},
  });
}

/// Handles one-tap compressed FP64 Full Vault export (to Downloads/SadhuAI_Backup)
/// and safe conflict-free SQLite + ML model merge on restore.
class VaultBackupService {
  static final VaultBackupService instance = VaultBackupService._();
  VaultBackupService._();

  static const String schemaVersion = 'SADHU_VAULT_FP64_V1';
  static const MethodChannel _channel =
      MethodChannel('com.sadhuai.trading/vault_io');

  /// Pure gzip encoder (tested in unit tests for FP64 fidelity).
  static List<int> encodeVaultPayload(VaultJson payload) {
    final rawBytes = utf8.encode(jsonEncode(payload));
    return gzip.encode(rawBytes);
  }

  /// Pure decoder supporting both gzipped `.sadhuvault.gz` and plain JSON/JSONL backups.
  static VaultJson decodeVaultPayload(List<int> bytes) {
    if (bytes.isEmpty) {
      throw const FormatException('Empty backup file');
    }
    final bool isGzip =
        bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B;
    final text = utf8.decode(isGzip ? gzip.decode(bytes) : bytes).trim();

    if (text.startsWith('{')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
      } catch (_err, _st) {
        AppErrorLogger.record('vault_backup_service', _err, _st);
      }
    }

    // Fallback: parse append-only JSONL evaluation ledger
    final evalRows = <Map<String, dynamic>>[];
    for (final line in text.split('\n')) {
      final t = line.trim();
      if (t.isEmpty) continue;
      final obj = jsonDecode(t);
      if (obj is Map<String, dynamic> && obj['eval_id'] != null) {
        evalRows.add(obj);
      }
    }
    if (evalRows.isNotEmpty) {
      return {
        'schema': 'SADHU_JSONL_FALLBACK',
        'db_tables': {'evaluation_history': evalRows},
      };
    }
    throw const FormatException('Unrecognized Sadhu AI Vault format');
  }

  Future<bool> isDatabaseEmpty() async {
    final counts = await ForeverDatabase.instance.getVaultQuickCounts();
    return (counts['one_min_bars'] ?? 0) == 0 &&
        (counts['option_candle_deltas'] ?? 0) == 0 &&
        (counts['evaluation_history'] ?? 0) == 0;
  }

  Future<VaultActionResult> exportFullVault() async {
    try {
      final now = DateTime.now();
      final dbTables = await ForeverDatabase.instance.exportAllTablesForVault();
      final docs = await getApplicationDocumentsDirectory();

      String? mlModelJson;
      final mlFile = File(p.join(docs.path, 'sadhu_ml_model_v1.json'));
      if (await mlFile.exists()) {
        mlModelJson = await mlFile.readAsString();
      }

      String? calibJson;
      String? ledgerJsonl;
      final permDir = Directory(p.join(docs.path, 'sadhu_ml_permanent'));
      if (!await permDir.exists()) {
        await permDir.create(recursive: true);
      }
      final calibFile = File(p.join(permDir.path, 'calibration_state.json'));
      if (await calibFile.exists()) {
        calibJson = await calibFile.readAsString();
      }
      final ledgerFile = File(p.join(permDir.path, 'evaluation_ledger.jsonl'));
      if (await ledgerFile.exists()) {
        ledgerJsonl = await ledgerFile.readAsString();
      }

      final payload = <String, dynamic>{
        'schema': schemaVersion,
        'exported_at_ms': now.millisecondsSinceEpoch,
        'db_tables': dbTables,
        if (mlModelJson != null) 'sadhu_ml_model_json': mlModelJson,
        if (calibJson != null) 'ml_calibration_json': calibJson,
        if (ledgerJsonl != null) 'evaluation_ledger_jsonl': ledgerJsonl,
      };

      final gzBytes = encodeVaultPayload(payload);
      final tsTag =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      final fileName = 'sadhu_vault_$tsTag.sadhuvault.gz';

      final localMirror = File(p.join(permDir.path, 'latest_vault.sadhuvault.gz'));
      await localMirror.writeAsBytes(gzBytes, flush: true);

      String savedLocation = localMirror.path;
      try {
        final nativeRes = await _channel.invokeMapMethod<String, dynamic>(
          'saveToDownloads',
          {
            'srcPath': localMirror.path,
            'fileName': fileName,
          },
        );
        if (nativeRes != null && nativeRes['ok'] == true) {
          savedLocation = (nativeRes['location'] ?? savedLocation).toString();
        }
      } catch (_err, _st) {
        AppErrorLogger.record('vault_backup_service', _err, _st);
      }

      final counts = <String, int>{};
      dbTables.forEach((k, v) => counts[k] = v.length);
      final bars = counts['one_min_bars'] ?? 0;
      final deltas = counts['option_candle_deltas'] ?? 0;
      final evals = counts['evaluation_history'] ?? 0;
      final kb = (gzBytes.length / 1024.0).toStringAsFixed(1);

      return VaultActionResult(
        success: true,
        location: savedLocation,
        counts: counts,
        message:
            'Exported $kb KB ($bars bars, $deltas deltas, $evals evals${mlModelJson != null ? ", ML model" : ""}) -> $savedLocation',
      );
    } catch (e, st) {
      AppErrorLogger.record('vault_backup_service', e, st);
      return VaultActionResult(
        success: false,
        message: 'Export failed: $e',
      );
    }
  }

  Future<VaultActionResult> pickAndRestoreVault() async {
    try {
      final pickRes =
          await _channel.invokeMapMethod<String, dynamic>('pickVaultFile');
      if (pickRes == null || pickRes['cancelled'] == true) {
        return const VaultActionResult(
          success: false,
          cancelled: true,
          message: 'Restore cancelled.',
        );
      }
      if (pickRes['ok'] != true) {
        return VaultActionResult(
          success: false,
          message: (pickRes['error'] ?? 'Could not open selected file').toString(),
        );
      }
      final filePath = (pickRes['path'] ?? '').toString();
      final displayName = (pickRes['name'] ?? 'backup').toString();
      return await importAndMergeVaultFile(
        File(filePath),
        displayName: displayName,
      );
    } catch (e, st) {
      AppErrorLogger.record('vault_backup_service', e, st);
      return VaultActionResult(
        success: false,
        message: 'Restore failed: $e',
      );
    }
  }

  Future<VaultActionResult> importAndMergeVaultFile(
    File file, {
    String displayName = 'backup',
  }) async {
    try {
      if (!await file.exists()) {
        return const VaultActionResult(
          success: false,
          message: 'Selected backup file not found.',
        );
      }
      final bytes = await file.readAsBytes();
      final payload = decodeVaultPayload(bytes);

      final mergedCounts = <String, int>{};
      final rawTables = payload['db_tables'];
      if (rawTables is Map<String, dynamic>) {
        final res = await ForeverDatabase.instance.mergeTablesFromVault(rawTables);
        mergedCounts.addAll(res);
      }

      final docs = await getApplicationDocumentsDirectory();
      final permDir = Directory(p.join(docs.path, 'sadhu_ml_permanent'));
      if (!await permDir.exists()) {
        await permDir.create(recursive: true);
      }

      bool mlRestored = false;
      final mlStr = payload['sadhu_ml_model_json'];
      if (mlStr is String && mlStr.trim().isNotEmpty) {
        final mlFile = File(p.join(docs.path, 'sadhu_ml_model_v1.json'));
        await mlFile.writeAsString(mlStr, flush: true);
        mlRestored = await SadhuMlEngine.instance.loadModelFromDisk();
      }

      final calibStr = payload['ml_calibration_json'];
      if (calibStr is String && calibStr.trim().isNotEmpty) {
        final calibFile = File(p.join(permDir.path, 'calibration_state.json'));
        await calibFile.writeAsString(calibStr, flush: true);
        await MlCalibrationStore.instance.loadCalibration();
      }

      final ledgerStr = payload['evaluation_ledger_jsonl'];
      if (ledgerStr is String && ledgerStr.trim().isNotEmpty) {
        final ledgerFile = File(p.join(permDir.path, 'evaluation_ledger.jsonl'));
        final existingLines = await ledgerFile.exists()
            ? (await ledgerFile.readAsLines())
                .map((l) => l.trim())
                .where((l) => l.isNotEmpty)
                .toSet()
            : <String>{};
        final buf = StringBuffer();
        for (final line in ledgerStr.split('\n')) {
          final t = line.trim();
          if (t.isNotEmpty && !existingLines.contains(t)) {
            buf.writeln(t);
            existingLines.add(t);
          }
        }
        if (buf.isNotEmpty) {
          await ledgerFile.writeAsString(buf.toString(), mode: FileMode.append);
        }
      }

      await AiRecalibrationEngine.instance.recalibrateFromForeverDb();

      final totalMerged =
          mergedCounts.values.fold<int>(0, (prev, el) => prev + el);
      final bars = mergedCounts['one_min_bars'] ?? 0;
      final deltas = mergedCounts['option_candle_deltas'] ?? 0;
      final evals = mergedCounts['evaluation_history'] ?? 0;

      return VaultActionResult(
        success: true,
        location: displayName,
        counts: mergedCounts,
        message:
            'Merged "$displayName": +$bars bars, +$deltas deltas, +$evals evals ($totalMerged rows)${mlRestored ? " • ML Model Restored" : ""}',
      );
    } catch (e, st) {
      AppErrorLogger.record('vault_backup_service', e, st);
      return VaultActionResult(
        success: false,
        message: 'Invalid or corrupt backup file: $e',
      );
    }
  }
}
