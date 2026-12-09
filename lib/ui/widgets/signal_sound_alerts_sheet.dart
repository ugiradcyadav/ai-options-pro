import 'package:flutter/material.dart';
import '../../engine/signal_sound_alert_engine.dart';
import '../theme/quant_theme.dart';

class SignalSoundAlertsSheet {
  SignalSoundAlertsSheet._();

  static Future<void> show(BuildContext context) async {
    await SignalSoundAlertEngine.instance.loadConfig();
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => const _SignalSoundAlertsBody(),
    );
  }
}

class _SignalSoundAlertsBody extends StatefulWidget {
  const _SignalSoundAlertsBody();

  @override
  State<_SignalSoundAlertsBody> createState() => _SignalSoundAlertsBodyState();
}

class _SignalSoundAlertsBodyState extends State<_SignalSoundAlertsBody> {
  String _statusMsg = '';
  bool _statusErr = false;

  Future<void> _pick(AlertSoundSlot slot) async {
    final res = await SignalSoundAlertEngine.instance.pickCustomSoundForSlot(slot);
    if (!mounted) return;
    setState(() {
      _statusMsg = res.message;
      _statusErr = !res.success && !res.cancelled;
    });
  }

  Future<void> _test(AlertSoundSlot slot) async {
    final ok = await SignalSoundAlertEngine.instance.testSlot(slot);
    if (!mounted) return;
    setState(() {
      _statusMsg = ok
          ? 'Playing ${slot.title} (${SignalSoundAlertEngine.instance.config.bypassSilentMode ? "Alarm Stream — Silent Bypass ON" : "Notification Stream"})...'
          : 'Unable to play alert sound on this device.';
      _statusErr = !ok;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: SignalSoundAlertEngine.instance.versionNotifier,
      builder: (context, _, __) {
        final eng = SignalSoundAlertEngine.instance;
        final cfg = eng.config;

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Signal Sound Alerts (Custom MP3)',
                          style: QuantTheme.heading(size: 15)),
                      Row(
                        children: [
                          TextButton(
                            onPressed: () async {
                              await eng.stopPlaying();
                              if (mounted) {
                                setState(() {
                                  _statusMsg = 'Playback stopped.';
                                  _statusErr = false;
                                });
                              }
                            },
                            child: Text('STOP',
                                style: QuantTheme.mono(
                                    size: 10,
                                    color: QuantTheme.negative,
                                    weight: FontWeight.w800)),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, size: 20),
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                        ],
                      ),
                    ],
                  ),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: (cfg.bypassSilentMode
                              ? QuantTheme.positive
                              : QuantTheme.warning)
                          .withOpacity(0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: (cfg.bypassSilentMode
                                ? QuantTheme.positive
                                : QuantTheme.warning)
                            .withOpacity(0.45),
                      ),
                    ),
                    child: Text(
                      cfg.bypassSilentMode
                          ? 'SILENT-MODE BYPASS ACTIVE: Uses Android Alarm Audio Stream so trade alerts ring even when phone is on Silent/Vibrate (auto-cuts at ${cfg.maxClipDurationSec}s).'
                          : 'Normal Notification Audio: Alerts will follow your phone silent/vibrate mode.',
                      style: QuantTheme.label(
                          size: 10.5, color: QuantTheme.textPrimary),
                    ),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('Enable Signal Sound Alerts',
                        style: QuantTheme.heading(size: 12.5)),
                    value: cfg.masterEnabled,
                    onChanged: (v) =>
                        eng.updateConfig(cfg.copyWith(masterEnabled: v)),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('Ring Even on Silent / Vibrate (Alarm Stream)',
                        style: QuantTheme.heading(size: 12.5)),
                    value: cfg.bypassSilentMode,
                    onChanged: (v) =>
                        eng.updateConfig(cfg.copyWith(bypassSilentMode: v)),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('Vibrate with Alert',
                        style: QuantTheme.heading(size: 12.5)),
                    value: cfg.vibrateOnAlert,
                    onChanged: (v) =>
                        eng.updateConfig(cfg.copyWith(vibrateOnAlert: v)),
                  ),
                  Row(
                    children: [
                      Text('Max Clip Length: ',
                          style: QuantTheme.label(
                              size: 11, weight: FontWeight.w700)),
                      ...[4, 6, 8].map((sec) => Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text('${sec}s',
                                  style: QuantTheme.mono(size: 10)),
                              selected: cfg.maxClipDurationSec == sec,
                              onSelected: (_) => eng.updateConfig(
                                  cfg.copyWith(maxClipDurationSec: sec)),
                            ),
                          )),
                    ],
                  ),
                  const Divider(height: 16),
                  Text('4 CUSTOM MP3 ALERT SLOTS (4–8s CLIPS RECOMMENDED)',
                      style: QuantTheme.mono(
                          size: 9.5,
                          color: QuantTheme.textSecondary,
                          weight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  ...AlertSoundSlot.values.map((slot) {
                    final sc = cfg.slotConfig(slot);
                    final durTxt = sc.durationMs > 0
                        ? ' • ${(sc.durationMs / 1000.0).toStringAsFixed(1)}s'
                        : '';
                    final clipLabel = sc.hasCustomFile
                        ? '${sc.customFileName}$durTxt'
                        : 'Built-in Alarm Tone (No custom MP3 selected)';
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: QuantTheme.bgMain,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: QuantTheme.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(slot.title,
                                        style: QuantTheme.heading(size: 12)),
                                    Text(slot.subtitle,
                                        style: QuantTheme.label(size: 9.5)),
                                  ],
                                ),
                              ),
                              Switch(
                                value: sc.enabled,
                                onChanged: (v) => eng.updateConfig(
                                  cfg.withUpdatedSlot(
                                      slot, sc.copyWith(enabled: v)),
                                ),
                              ),
                            ],
                          ),
                          Text(
                            clipLabel,
                            style: QuantTheme.mono(
                              size: 9.5,
                              color: sc.hasCustomFile
                                  ? QuantTheme.positive
                                  : QuantTheme.textSecondary,
                              weight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              OutlinedButton.icon(
                                onPressed: () => _pick(slot),
                                icon: const Icon(Icons.audio_file_outlined,
                                    size: 14),
                                label: Text('PICK MP3',
                                    style: QuantTheme.mono(
                                        size: 9.5,
                                        color: QuantTheme.headerNavy,
                                        weight: FontWeight.w800)),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  side:
                                      BorderSide(color: QuantTheme.headerNavy),
                                ),
                              ),
                              const SizedBox(width: 6),
                              OutlinedButton.icon(
                                onPressed: () => _test(slot),
                                icon: const Icon(Icons.volume_up_rounded,
                                    size: 14),
                                label: Text('TEST',
                                    style: QuantTheme.mono(
                                        size: 9.5,
                                        color: QuantTheme.positive,
                                        weight: FontWeight.w800)),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  side: BorderSide(color: QuantTheme.positive),
                                ),
                              ),
                              if (sc.hasCustomFile) ...[
                                const SizedBox(width: 6),
                                TextButton(
                                  onPressed: () async {
                                    await eng.resetSlotToDefault(slot);
                                    if (mounted) {
                                      setState(() {
                                        _statusMsg =
                                            'Reset ${slot.title} to default alarm tone.';
                                        _statusErr = false;
                                      });
                                    }
                                  },
                                  child: Text('RESET',
                                      style: QuantTheme.mono(
                                          size: 9.5,
                                          color: QuantTheme.negative,
                                          weight: FontWeight.w800)),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    );
                  }),
                  if (_statusMsg.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: (_statusErr
                                ? QuantTheme.negative
                                : QuantTheme.positive)
                            .withOpacity(0.10),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _statusMsg,
                        style: QuantTheme.mono(
                          size: 10,
                          color: _statusErr
                              ? QuantTheme.negative
                              : QuantTheme.positive,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
