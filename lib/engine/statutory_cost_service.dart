import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../core/app_error_logger.dart';

class StatutoryCostSchedule {
  final int schemaVersion;
  final String effectiveDate;
  final String lastVerifiedDate;
  final String sourceNote;
  final double brokeragePerOrderInr;
  final double sttSellOptionRate;
  final double nseExchangeTxnRate;
  final double bseExchangeTxnRate;
  final double sebiTurnoverRate;
  final double stampDutyBuyRate;
  final double gstRate;
  final double maxPermittedSpreadPct;
  final bool isLocalOverride;

  const StatutoryCostSchedule({
    required this.schemaVersion,
    required this.effectiveDate,
    required this.lastVerifiedDate,
    required this.sourceNote,
    required this.brokeragePerOrderInr,
    required this.sttSellOptionRate,
    required this.nseExchangeTxnRate,
    required this.bseExchangeTxnRate,
    required this.sebiTurnoverRate,
    required this.stampDutyBuyRate,
    required this.gstRate,
    required this.maxPermittedSpreadPct,
    this.isLocalOverride = false,
  });

  static const StatutoryCostSchedule bundledFallback = StatutoryCostSchedule(
    schemaVersion: 1,
    effectiveDate: '2026-04-01',
    lastVerifiedDate: '2026-11-29',
    sourceNote:
        'Indian NFO/BFO Index Options statutory charges (verify against Angel One contract note)',
    brokeragePerOrderInr: 20.0,
    sttSellOptionRate: 0.0015,
    nseExchangeTxnRate: 0.0003503,
    bseExchangeTxnRate: 0.000325,
    sebiTurnoverRate: 0.000001,
    stampDutyBuyRate: 0.00003,
    gstRate: 0.18,
    maxPermittedSpreadPct: 0.80,
    isLocalOverride: false,
  );

  StatutoryCostSchedule copyWith({
    int? schemaVersion,
    String? effectiveDate,
    String? lastVerifiedDate,
    String? sourceNote,
    double? brokeragePerOrderInr,
    double? sttSellOptionRate,
    double? nseExchangeTxnRate,
    double? bseExchangeTxnRate,
    double? sebiTurnoverRate,
    double? stampDutyBuyRate,
    double? gstRate,
    double? maxPermittedSpreadPct,
    bool? isLocalOverride,
  }) {
    return StatutoryCostSchedule(
      schemaVersion: schemaVersion ?? this.schemaVersion,
      effectiveDate: effectiveDate ?? this.effectiveDate,
      lastVerifiedDate: lastVerifiedDate ?? this.lastVerifiedDate,
      sourceNote: sourceNote ?? this.sourceNote,
      brokeragePerOrderInr: brokeragePerOrderInr ?? this.brokeragePerOrderInr,
      sttSellOptionRate: sttSellOptionRate ?? this.sttSellOptionRate,
      nseExchangeTxnRate: nseExchangeTxnRate ?? this.nseExchangeTxnRate,
      bseExchangeTxnRate: bseExchangeTxnRate ?? this.bseExchangeTxnRate,
      sebiTurnoverRate: sebiTurnoverRate ?? this.sebiTurnoverRate,
      stampDutyBuyRate: stampDutyBuyRate ?? this.stampDutyBuyRate,
      gstRate: gstRate ?? this.gstRate,
      maxPermittedSpreadPct:
          maxPermittedSpreadPct ?? this.maxPermittedSpreadPct,
      isLocalOverride: isLocalOverride ?? this.isLocalOverride,
    );
  }

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'effectiveDate': effectiveDate,
        'lastVerifiedDate': lastVerifiedDate,
        'sourceNote': sourceNote,
        'brokeragePerOrderInr': brokeragePerOrderInr,
        'sttSellOptionRate': sttSellOptionRate,
        'nseExchangeTxnRate': nseExchangeTxnRate,
        'bseExchangeTxnRate': bseExchangeTxnRate,
        'sebiTurnoverRate': sebiTurnoverRate,
        'stampDutyBuyRate': stampDutyBuyRate,
        'gstRate': gstRate,
        'maxPermittedSpreadPct': maxPermittedSpreadPct,
      };

  static double _readDouble(Map<String, dynamic> m, String key, double def) {
    final v = m[key];
    if (v is num) return v.toDouble();
    return double.tryParse((v ?? '').toString()) ?? def;
  }

  factory StatutoryCostSchedule.fromJson(
    Map<String, dynamic> map, {
    bool isLocalOverride = false,
  }) {
    const d = bundledFallback;
    return StatutoryCostSchedule(
      schemaVersion: (map['schemaVersion'] is num)
          ? (map['schemaVersion'] as num).toInt()
          : d.schemaVersion,
      effectiveDate:
          (map['effectiveDate'] ?? d.effectiveDate).toString().trim(),
      lastVerifiedDate:
          (map['lastVerifiedDate'] ?? d.lastVerifiedDate).toString().trim(),
      sourceNote: (map['sourceNote'] ?? d.sourceNote).toString().trim(),
      brokeragePerOrderInr: _readDouble(
          map, 'brokeragePerOrderInr', d.brokeragePerOrderInr),
      sttSellOptionRate:
          _readDouble(map, 'sttSellOptionRate', d.sttSellOptionRate),
      nseExchangeTxnRate:
          _readDouble(map, 'nseExchangeTxnRate', d.nseExchangeTxnRate),
      bseExchangeTxnRate:
          _readDouble(map, 'bseExchangeTxnRate', d.bseExchangeTxnRate),
      sebiTurnoverRate:
          _readDouble(map, 'sebiTurnoverRate', d.sebiTurnoverRate),
      stampDutyBuyRate:
          _readDouble(map, 'stampDutyBuyRate', d.stampDutyBuyRate),
      gstRate: _readDouble(map, 'gstRate', d.gstRate),
      maxPermittedSpreadPct:
          _readDouble(map, 'maxPermittedSpreadPct', d.maxPermittedSpreadPct),
      isLocalOverride: isLocalOverride,
    );
  }
}

/// T12: Loads versioned statutory charges from JSON config + local override without code changes.
class StatutoryCostService {
  static final StatutoryCostService instance = StatutoryCostService._();
  StatutoryCostService._();

  static const String bundledAssetPath = 'assets/config/statutory_costs.json';
  static const String overrideFileName = 'sadhu_statutory_costs_override.json';

  final ValueNotifier<StatutoryCostSchedule> scheduleNotifier =
      ValueNotifier<StatutoryCostSchedule>(
          StatutoryCostSchedule.bundledFallback);

  StatutoryCostSchedule get current => scheduleNotifier.value;

  Future<File> _overrideFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File(p.join(dir.path, overrideFileName));
  }

  Future<String> getOverrideFilePath() async {
    final f = await _overrideFile();
    return f.path;
  }

  Future<void> load() async {
    // 1. Prefer user-updated local JSON override if present
    try {
      final f = await _overrideFile();
      if (await f.exists()) {
        final raw = await f.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          scheduleNotifier.value = StatutoryCostSchedule.fromJson(
            decoded,
            isLocalOverride: true,
          );
          return;
        }
      }
    } catch (_err, _st) {
      AppErrorLogger.record('statutory_cost_service', _err, _st);
    }

    // 2. Load bundled versioned config JSON
    try {
      final raw = await rootBundle.loadString(bundledAssetPath);
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        scheduleNotifier.value = StatutoryCostSchedule.fromJson(
          decoded,
          isLocalOverride: false,
        );
        return;
      }
    } catch (_err, _st) {
      AppErrorLogger.record('statutory_cost_service', _err, _st);
    }

    scheduleNotifier.value = StatutoryCostSchedule.bundledFallback;
  }

  /// Apply an updated cost schedule directly from JSON or UI fields without code changes.
  Future<void> saveOverride(StatutoryCostSchedule next) async {
    final updated = next.copyWith(isLocalOverride: true);
    final f = await _overrideFile();
    await f.writeAsString(
      const JsonEncoder.withIndent('  ').convert(updated.toJson()),
    );
    scheduleNotifier.value = updated;
  }

  Future<bool> importOverrideJson(String rawJson) async {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return false;
      final parsed = StatutoryCostSchedule.fromJson(
        decoded,
        isLocalOverride: true,
      );
      await saveOverride(parsed);
      return true;
    } catch (_err, _st) {
      AppErrorLogger.record('statutory_cost_service', _err, _st);
      return false;
    }
  }

  Future<void> resetToBundledDefault() async {
    try {
      final f = await _overrideFile();
      if (await f.exists()) await f.delete();
    } catch (_err, _st) {
      AppErrorLogger.record('statutory_cost_service', _err, _st);
    }
    await load();
  }
}
