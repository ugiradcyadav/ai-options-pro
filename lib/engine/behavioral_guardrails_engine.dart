import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/app_error_logger.dart';

class BehavioralGuardrailsConfig {
  final bool enabled;
  final int maxTradesPerDay;
  final int maxConsecutiveLosses;
  final int lossCooldownMinutes;
  final int sameStrikeCooldownMinutes;
  final bool lunchChopFilterEnabled;

  const BehavioralGuardrailsConfig({
    this.enabled = true,
    this.maxTradesPerDay = 5,
    this.maxConsecutiveLosses = 2,
    this.lossCooldownMinutes = 20,
    this.sameStrikeCooldownMinutes = 15,
    this.lunchChopFilterEnabled = true,
  });

  BehavioralGuardrailsConfig copyWith({
    bool? enabled,
    int? maxTradesPerDay,
    int? maxConsecutiveLosses,
    int? lossCooldownMinutes,
    int? sameStrikeCooldownMinutes,
    bool? lunchChopFilterEnabled,
  }) =>
      BehavioralGuardrailsConfig(
        enabled: enabled ?? this.enabled,
        maxTradesPerDay: maxTradesPerDay ?? this.maxTradesPerDay,
        maxConsecutiveLosses: maxConsecutiveLosses ?? this.maxConsecutiveLosses,
        lossCooldownMinutes: lossCooldownMinutes ?? this.lossCooldownMinutes,
        sameStrikeCooldownMinutes:
            sameStrikeCooldownMinutes ?? this.sameStrikeCooldownMinutes,
        lunchChopFilterEnabled:
            lunchChopFilterEnabled ?? this.lunchChopFilterEnabled,
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'maxTradesPerDay': maxTradesPerDay,
        'maxConsecutiveLosses': maxConsecutiveLosses,
        'lossCooldownMinutes': lossCooldownMinutes,
        'sameStrikeCooldownMinutes': sameStrikeCooldownMinutes,
        'lunchChopFilterEnabled': lunchChopFilterEnabled,
      };

  factory BehavioralGuardrailsConfig.fromJson(Map<String, dynamic> m) =>
      BehavioralGuardrailsConfig(
        enabled: (m['enabled'] as bool?) ?? true,
        maxTradesPerDay: ((m['maxTradesPerDay'] as num?)?.toInt() ?? 5).clamp(1, 30),
        maxConsecutiveLosses:
            ((m['maxConsecutiveLosses'] as num?)?.toInt() ?? 2).clamp(1, 10),
        lossCooldownMinutes:
            ((m['lossCooldownMinutes'] as num?)?.toInt() ?? 20).clamp(1, 180),
        sameStrikeCooldownMinutes:
            ((m['sameStrikeCooldownMinutes'] as num?)?.toInt() ?? 15).clamp(0, 120),
        lunchChopFilterEnabled: (m['lunchChopFilterEnabled'] as bool?) ?? true,
      );
}

class GuardrailDecision {
  final bool allowed;
  final String blockedReason;
  final int tradesToday;
  final int consecutiveLosses;
  final int cooldownRemainingSec;
  final bool inLunchChopWindow;

  const GuardrailDecision({
    required this.allowed,
    required this.blockedReason,
    required this.tradesToday,
    required this.consecutiveLosses,
    required this.cooldownRemainingSec,
    required this.inLunchChopWindow,
  });
}

/// Active Option-Buyer Behavioral Guardrails:
/// 1) Consecutive Loss-Streak Cooldown (prevents revenge trading)
/// 2) Hard Daily Trade Cap (prevents overtrading on choppy days)
/// 3) Same-Strike SL Re-Entry Cooldown (prevents re-entering a stopped-out strike immediately)
/// 4) 11:30-13:15 IST Midday Lunch-Chop Filter (requires strong fresh breakout conviction)
class BehavioralGuardrailsEngine {
  static final BehavioralGuardrailsEngine instance =
      BehavioralGuardrailsEngine._();
  BehavioralGuardrailsEngine._();

  static const String _kConfigKey = 'sadhu_behavioral_guardrails_v1';

  BehavioralGuardrailsConfig config = const BehavioralGuardrailsConfig();
  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);

  String _activeIstDay = '';
  int _tradesToday = 0;
  int _consecutiveLosses = 0;
  int _lossCooldownUntilMs = 0;
  final Map<String, int> _strikeSlCooldownUntilMs = {};

  int get tradesToday => _tradesToday;
  int get consecutiveLosses => _consecutiveLosses;
  int get lossCooldownUntilMs => _lossCooldownUntilMs;

  static String istDayKey(int epochMs) {
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    return '${ist.year}-${ist.month.toString().padLeft(2, '0')}-${ist.day.toString().padLeft(2, '0')}';
  }

  /// Returns true during 11:30 IST - 13:15 IST low-volume midday theta-decay chop window.
  static bool isLunchChopWindowIst(int epochMs) {
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    final mins = ist.hour * 60 + ist.minute;
    return mins >= (11 * 60 + 30) && mins < (13 * 60 + 15);
  }

  void _rolloverIfNewDay(int nowMs) {
    final day = istDayKey(nowMs);
    if (_activeIstDay != day) {
      _activeIstDay = day;
      _tradesToday = 0;
      _consecutiveLosses = 0;
      _lossCooldownUntilMs = 0;
      _strikeSlCooldownUntilMs.clear();
    }
  }

  Future<void> loadConfig() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kConfigKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          config = BehavioralGuardrailsConfig.fromJson(decoded);
          versionNotifier.value++;
        }
      }
    } catch (_err, _st) {
      AppErrorLogger.record('behavioral_guardrails', _err, _st);
    }
  }

  Future<void> updateConfig(BehavioralGuardrailsConfig next) async {
    config = next;
    versionNotifier.value++;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kConfigKey, jsonEncode(next.toJson()));
    } catch (_err, _st) {
      AppErrorLogger.record('behavioral_guardrails', _err, _st);
    }
  }

  /// Manual override to clear active cooldowns if trader intentionally unlocks.
  void clearActiveCooldowns() {
    _consecutiveLosses = 0;
    _lossCooldownUntilMs = 0;
    _strikeSlCooldownUntilMs.clear();
    versionNotifier.value++;
  }

  @visibleForTesting
  void resetForTest({BehavioralGuardrailsConfig? customConfig}) {
    config = customConfig ?? const BehavioralGuardrailsConfig();
    _activeIstDay = '';
    _tradesToday = 0;
    _consecutiveLosses = 0;
    _lossCooldownUntilMs = 0;
    _strikeSlCooldownUntilMs.clear();
    versionNotifier.value++;
  }

  /// Called whenever a trade is opened (counts toward daily trade cap).
  void recordTradeOpened({int? nowMs}) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    _rolloverIfNewDay(ts);
    _tradesToday++;
    versionNotifier.value++;
  }

  /// Called whenever a trade closes to update consecutive-loss streak & same-strike SL lock.
  void recordTradeClosed({
    required String symbolToken,
    required double netPnlInr,
    required String outcomeStatus,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    _rolloverIfNewDay(ts);

    final isSl = outcomeStatus.toUpperCase().contains('SL');
    final isLoss = netPnlInr < 0 || isSl;

    if (isLoss) {
      _consecutiveLosses++;
      if (config.enabled && _consecutiveLosses >= config.maxConsecutiveLosses) {
        _lossCooldownUntilMs = math.max(
          _lossCooldownUntilMs,
          ts + (config.lossCooldownMinutes * 60000),
        );
      }
      if (config.enabled &&
          isSl &&
          symbolToken.isNotEmpty &&
          config.sameStrikeCooldownMinutes > 0) {
        _strikeSlCooldownUntilMs[symbolToken] =
            ts + (config.sameStrikeCooldownMinutes * 60000);
      }
    } else if (netPnlInr > 0) {
      _consecutiveLosses = 0;
    }
    versionNotifier.value++;
  }

  /// Evaluates all 4 behavioral guardrails before generating a live signal or punching a trade.
  GuardrailDecision evaluateEntryGate({
    required String symbolToken,
    required int nowMs,
    bool isFreshBreakout = false,
    double spotMomentumAbsPct = 0.0,
    bool applyLunchFilter = true,
  }) {
    _rolloverIfNewDay(nowMs);
    final inLunch = isLunchChopWindowIst(nowMs);
    final remCooldownSec = _lossCooldownUntilMs > nowMs
        ? ((_lossCooldownUntilMs - nowMs) / 1000.0).ceil()
        : 0;

    if (!config.enabled) {
      return GuardrailDecision(
        allowed: true,
        blockedReason: '',
        tradesToday: _tradesToday,
        consecutiveLosses: _consecutiveLosses,
        cooldownRemainingSec: 0,
        inLunchChopWindow: inLunch,
      );
    }

    // 1. Consecutive Loss-Streak Cooldown
    if (remCooldownSec > 0) {
      final remMin = (remCooldownSec / 60.0).ceil();
      return GuardrailDecision(
        allowed: false,
        blockedReason:
            'GUARDRAIL COOLDOWN: $_consecutiveLosses consecutive losses — trading locked for ${remMin}m (${remCooldownSec}s left).',
        tradesToday: _tradesToday,
        consecutiveLosses: _consecutiveLosses,
        cooldownRemainingSec: remCooldownSec,
        inLunchChopWindow: inLunch,
      );
    }

    // 2. Hard Daily Trade Cap
    if (_tradesToday >= config.maxTradesPerDay) {
      return GuardrailDecision(
        allowed: false,
        blockedReason:
            'GUARDRAIL DAILY CAP: $_tradesToday/${config.maxTradesPerDay} trades reached today — overtrading blocked.',
        tradesToday: _tradesToday,
        consecutiveLosses: _consecutiveLosses,
        cooldownRemainingSec: 0,
        inLunchChopWindow: inLunch,
      );
    }

    // 3. Same-Strike SL Re-Entry Lock
    if (symbolToken.isNotEmpty) {
      final strikeUntil = _strikeSlCooldownUntilMs[symbolToken] ?? 0;
      if (strikeUntil > nowMs) {
        final remSec = ((strikeUntil - nowMs) / 1000.0).ceil();
        final remMin = (remSec / 60.0).ceil();
        return GuardrailDecision(
          allowed: false,
          blockedReason:
              'GUARDRAIL STRIKE LOCK: Same strike hit SL recently — re-entry blocked for ${remMin}m.',
          tradesToday: _tradesToday,
          consecutiveLosses: _consecutiveLosses,
          cooldownRemainingSec: remSec,
          inLunchChopWindow: inLunch,
        );
      }
    }

    // 4. 11:30-13:15 IST Midday Lunch-Chop Filter (requires high-conviction fresh breakout)
    if (applyLunchFilter && config.lunchChopFilterEnabled && inLunch) {
      final highConvictionBreakout =
          isFreshBreakout && spotMomentumAbsPct >= 0.06;
      if (!highConvictionBreakout) {
        return GuardrailDecision(
          allowed: false,
          blockedReason:
              'GUARDRAIL LUNCH CHOP (11:30-13:15 IST): Midday theta-decay zone — only high-conviction fresh breakout (>=0.06% mom) allowed.',
          tradesToday: _tradesToday,
          consecutiveLosses: _consecutiveLosses,
          cooldownRemainingSec: 0,
          inLunchChopWindow: true,
        );
      }
    }

    return GuardrailDecision(
      allowed: true,
      blockedReason: '',
      tradesToday: _tradesToday,
      consecutiveLosses: _consecutiveLosses,
      cooldownRemainingSec: 0,
      inLunchChopWindow: inLunch,
    );
  }
}
