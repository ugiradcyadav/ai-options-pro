import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import 'spot_candle_anomaly_engine.dart';

enum AlertSoundSlot {
  buyCe('buy_ce', 'BUY CE Signal', 'Triggers on confirmed bullish Call entry signal', 90),
  buyPe('buy_pe', 'BUY PE Signal', 'Triggers on confirmed bearish Put entry signal', 90),
  preSpike('pre_spike', 'Pre-Spike Ignition', 'Triggers when premium matches pre-spike buildup fingerprint', 45),
  spotAnomaly('spot_anomaly', 'Spot Candle Anomaly', 'Triggers on Absorption, Exhaustion or Liquidity Sweep', 60);

  final String key;
  final String title;
  final String subtitle;
  final int defaultCooldownSec;

  const AlertSoundSlot(this.key, this.title, this.subtitle, this.defaultCooldownSec);

  static AlertSoundSlot? fromKey(String raw) {
    for (final s in AlertSoundSlot.values) {
      if (s.key == raw) return s;
    }
    return null;
  }
}

class SoundSlotConfig {
  final bool enabled;
  final String customFilePath;
  final String customFileName;
  final int durationMs;

  const SoundSlotConfig({
    this.enabled = true,
    this.customFilePath = '',
    this.customFileName = '',
    this.durationMs = 0,
  });

  bool get hasCustomFile => customFilePath.trim().isNotEmpty;

  SoundSlotConfig copyWith({
    bool? enabled,
    String? customFilePath,
    String? customFileName,
    int? durationMs,
  }) =>
      SoundSlotConfig(
        enabled: enabled ?? this.enabled,
        customFilePath: customFilePath ?? this.customFilePath,
        customFileName: customFileName ?? this.customFileName,
        durationMs: durationMs ?? this.durationMs,
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'customFilePath': customFilePath,
        'customFileName': customFileName,
        'durationMs': durationMs,
      };

  factory SoundSlotConfig.fromJson(Map<String, dynamic> m) => SoundSlotConfig(
        enabled: (m['enabled'] as bool?) ?? true,
        customFilePath: (m['customFilePath'] ?? '').toString(),
        customFileName: (m['customFileName'] ?? '').toString(),
        durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
      );
}

class SignalSoundAlertsConfig {
  final bool masterEnabled;
  final bool bypassSilentMode;
  final bool vibrateOnAlert;
  final int maxClipDurationSec; // 4 to 8 seconds max
  final Map<AlertSoundSlot, SoundSlotConfig> slots;

  const SignalSoundAlertsConfig({
    this.masterEnabled = true,
    this.bypassSilentMode = true,
    this.vibrateOnAlert = true,
    this.maxClipDurationSec = 8,
    this.slots = const {
      AlertSoundSlot.buyCe: SoundSlotConfig(),
      AlertSoundSlot.buyPe: SoundSlotConfig(),
      AlertSoundSlot.preSpike: SoundSlotConfig(),
      AlertSoundSlot.spotAnomaly: SoundSlotConfig(),
    },
  });

  SoundSlotConfig slotConfig(AlertSoundSlot slot) =>
      slots[slot] ?? const SoundSlotConfig();

  SignalSoundAlertsConfig copyWith({
    bool? masterEnabled,
    bool? bypassSilentMode,
    bool? vibrateOnAlert,
    int? maxClipDurationSec,
    Map<AlertSoundSlot, SoundSlotConfig>? slots,
  }) =>
      SignalSoundAlertsConfig(
        masterEnabled: masterEnabled ?? this.masterEnabled,
        bypassSilentMode: bypassSilentMode ?? this.bypassSilentMode,
        vibrateOnAlert: vibrateOnAlert ?? this.vibrateOnAlert,
        maxClipDurationSec:
            (maxClipDurationSec ?? this.maxClipDurationSec).clamp(4, 8).toInt(),
        slots: slots ?? this.slots,
      );

  SignalSoundAlertsConfig withUpdatedSlot(
    AlertSoundSlot slot,
    SoundSlotConfig nextSlot,
  ) {
    final map = Map<AlertSoundSlot, SoundSlotConfig>.from(slots);
    map[slot] = nextSlot;
    return copyWith(slots: map);
  }

  Map<String, dynamic> toJson() => {
        'masterEnabled': masterEnabled,
        'bypassSilentMode': bypassSilentMode,
        'vibrateOnAlert': vibrateOnAlert,
        'maxClipDurationSec': maxClipDurationSec,
        'slots': {
          for (final s in AlertSoundSlot.values) s.key: slotConfig(s).toJson(),
        },
      };

  factory SignalSoundAlertsConfig.fromJson(Map<String, dynamic> m) {
    final rawSlots = m['slots'];
    final map = <AlertSoundSlot, SoundSlotConfig>{};
    for (final s in AlertSoundSlot.values) {
      if (rawSlots is Map && rawSlots[s.key] is Map) {
        map[s] = SoundSlotConfig.fromJson(
          Map<String, dynamic>.from(rawSlots[s.key] as Map),
        );
      } else {
        map[s] = const SoundSlotConfig();
      }
    }
    return SignalSoundAlertsConfig(
      masterEnabled: (m['masterEnabled'] as bool?) ?? true,
      bypassSilentMode: (m['bypassSilentMode'] as bool?) ?? true,
      vibrateOnAlert: (m['vibrateOnAlert'] as bool?) ?? true,
      maxClipDurationSec:
          ((m['maxClipDurationSec'] as num?)?.toInt() ?? 8).clamp(4, 8).toInt(),
      slots: map,
    );
  }
}

class SoundPickResult {
  final bool success;
  final bool cancelled;
  final String message;

  const SoundPickResult({
    required this.success,
    this.cancelled = false,
    required this.message,
  });
}

/// Manages 4 custom MP3 signal alerts (BUY CE, BUY PE, Pre-Spike, Spot Anomaly)
/// with Android USAGE_ALARM silent-mode bypass, 4-8s auto-cutoff & anti-spam dedupe.
class SignalSoundAlertEngine {
  static final SignalSoundAlertEngine instance = SignalSoundAlertEngine._();
  SignalSoundAlertEngine._();

  static const String _kPrefsKey = 'sadhu_signal_sound_alerts_v1';
  static const MethodChannel _channel =
      MethodChannel('com.sadhuai.trading/alert_sound');

  SignalSoundAlertsConfig config = const SignalSoundAlertsConfig();
  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);

  final Map<AlertSoundSlot, String> _lastEventSignature = {};
  final Map<AlertSoundSlot, int> _lastFiredAtMs = {};
  bool _loaded = false;

  @visibleForTesting
  void resetForTest({SignalSoundAlertsConfig? customConfig}) {
    config = customConfig ?? const SignalSoundAlertsConfig();
    _lastEventSignature.clear();
    _lastFiredAtMs.clear();
    _loaded = true;
    versionNotifier.value++;
  }

  @visibleForTesting
  void recordFiredForTest(AlertSoundSlot slot, String sig, int nowMs) {
    _markFired(slot, sig, nowMs);
  }

  Future<void> loadConfig() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kPrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          config = SignalSoundAlertsConfig.fromJson(decoded);
          versionNotifier.value++;
        }
      }
    } catch (_err, _st) {
      AppErrorLogger.record('signal_sound_alert_engine', _err, _st);
    }
  }

  Future<void> updateConfig(SignalSoundAlertsConfig next) async {
    config = next;
    versionNotifier.value++;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPrefsKey, jsonEncode(next.toJson()));
    } catch (_err, _st) {
      AppErrorLogger.record('signal_sound_alert_engine', _err, _st);
    }
  }

  /// Pure anti-spam gate (unit-tested): prevents live tick loops from repeating the same alert.
  bool shouldFireAlert({
    required AlertSoundSlot slot,
    required String eventSignature,
    required int nowMs,
    int? cooldownSecOverride,
  }) {
    if (!config.masterEnabled) return false;
    final slotCfg = config.slotConfig(slot);
    if (!slotCfg.enabled) return false;

    final prevSig = _lastEventSignature[slot];
    final prevMs = _lastFiredAtMs[slot] ?? 0;
    final coolMs = (cooldownSecOverride ?? slot.defaultCooldownSec) * 1000;

    if (prevSig == eventSignature && (nowMs - prevMs) < coolMs) {
      return false;
    }
    if (prevMs > 0 && (nowMs - prevMs) < 10000) {
      return false;
    }
    return true;
  }

  void _markFired(AlertSoundSlot slot, String sig, int nowMs) {
    _lastEventSignature[slot] = sig;
    _lastFiredAtMs[slot] = nowMs;
  }

  Future<bool> _invokeNativePlay(AlertSoundSlot slot) async {
    final slotCfg = config.slotConfig(slot);
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('play', {
        'slot': slot.key,
        'filePath': slotCfg.hasCustomFile ? slotCfg.customFilePath : null,
        'bypassSilent': config.bypassSilentMode,
        'vibrate': config.vibrateOnAlert,
        'maxDurationMs': config.maxClipDurationSec * 1000,
      });
      return res != null && res['ok'] == true;
    } catch (_err, _st) {
      AppErrorLogger.record('signal_sound_alert_engine', _err, _st);
      return false;
    }
  }

  Future<void> stopPlaying() async {
    try {
      await _channel.invokeMethod<bool>('stop');
    } catch (_err, _st) {
      AppErrorLogger.record('signal_sound_alert_engine', _err, _st);
    }
  }

  Future<bool> testSlot(AlertSoundSlot slot) async {
    return _invokeNativePlay(slot);
  }

  /// Picks a custom .mp3 audio file via Android SAF and stores it permanently for [slot].
  Future<SoundPickResult> pickCustomSoundForSlot(AlertSoundSlot slot) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'pickAudioFile',
        {'slot': slot.key},
      );
      if (res == null || res['cancelled'] == true) {
        return const SoundPickResult(
          success: false,
          cancelled: true,
          message: 'Selection cancelled.',
        );
      }
      if (res['ok'] != true) {
        return SoundPickResult(
          success: false,
          message: (res['error'] ?? 'Could not load audio file.').toString(),
        );
      }
      final path = (res['path'] ?? '').toString();
      final name = (res['name'] ?? '${slot.key}.mp3').toString();
      final durMs = (res['durationMs'] as num?)?.toInt() ?? 0;

      final nextSlot = config.slotConfig(slot).copyWith(
            enabled: true,
            customFilePath: path,
            customFileName: name,
            durationMs: durMs,
          );
      await updateConfig(config.withUpdatedSlot(slot, nextSlot));

      final durSec = durMs > 0 ? (durMs / 1000.0).toStringAsFixed(1) : '?';
      final trimNote = durMs > (config.maxClipDurationSec * 1000)
          ? ' (auto-cuts at ${config.maxClipDurationSec}s)'
          : '';
      return SoundPickResult(
        success: true,
        message: 'Saved "$name" (${durSec}s)$trimNote for ${slot.title}.',
      );
    } catch (e, st) {
      AppErrorLogger.record('signal_sound_alert_engine', e, st);
      return SoundPickResult(success: false, message: 'Audio pick failed: $e');
    }
  }

  Future<void> resetSlotToDefault(AlertSoundSlot slot) async {
    final prevPath = config.slotConfig(slot).customFilePath;
    if (prevPath.isNotEmpty) {
      try {
        await _channel.invokeMethod<bool>('deleteSlotFile', {'filePath': prevPath});
      } catch (_err, _st) {
        AppErrorLogger.record('signal_sound_alert_engine', _err, _st);
      }
    }
    await updateConfig(
      config.withUpdatedSlot(
        slot,
        config.slotConfig(slot).copyWith(
              customFilePath: '',
              customFileName: '',
              durationMs: 0,
            ),
      ),
    );
  }

  /// Triggers BUY CE or BUY PE custom alarm when a confirmed trade signal arrives.
  Future<bool> triggerForSignal(AiSignal signal, {int? nowMsOverride}) async {
    if (!signal.strategyPassed || !signal.riskWithinLimits) return false;
    AlertSoundSlot? slot;
    if (signal.action == SignalAction.buyCe) {
      slot = AlertSoundSlot.buyCe;
    } else if (signal.action == SignalAction.buyPe) {
      slot = AlertSoundSlot.buyPe;
    }
    if (slot == null) return false;

    final nowMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
    final sig = '${signal.index.label}|${signal.expiry}|${signal.strike}|${signal.action.name}';
    if (!shouldFireAlert(slot: slot, eventSignature: sig, nowMs: nowMs)) {
      return false;
    }
    _markFired(slot, sig, nowMs);
    return _invokeNativePlay(slot);
  }

  /// Triggers Spot Candle Anomaly alarm once per unusual closed candle.
  Future<bool> triggerForSpotAnomaly(
    SpotCandleAnomalyReport report, {
    int? nowMsOverride,
  }) async {
    if (!report.isUnusual || report.candleTimestampMs <= 0) return false;
    final nowMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
    final sig =
        '${report.indexLabel}|${report.timeframe}|${report.type.name}|${report.candleTimestampMs}';
    if (!shouldFireAlert(
      slot: AlertSoundSlot.spotAnomaly,
      eventSignature: sig,
      nowMs: nowMs,
    )) {
      return false;
    }
    _markFired(AlertSoundSlot.spotAnomaly, sig, nowMs);
    return _invokeNativePlay(AlertSoundSlot.spotAnomaly);
  }

  /// Triggers Pre-Spike Ignition alarm once per contract/minute burst.
  Future<bool> triggerForPreSpike({
    required String indexLabel,
    required int strike,
    required String optionType,
    required int candleTimestampMs,
    int? nowMsOverride,
  }) async {
    final nowMs = nowMsOverride ?? DateTime.now().millisecondsSinceEpoch;
    final sig = '$indexLabel|$strike|$optionType|$candleTimestampMs';
    if (!shouldFireAlert(
      slot: AlertSoundSlot.preSpike,
      eventSignature: sig,
      nowMs: nowMs,
    )) {
      return false;
    }
    _markFired(AlertSoundSlot.preSpike, sig, nowMs);
    return _invokeNativePlay(AlertSoundSlot.preSpike);
  }
}
