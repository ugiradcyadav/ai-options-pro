import 'package:flutter/material.dart';
import '../../engine/behavioral_guardrails_engine.dart';
import '../theme/quant_theme.dart';

class BehavioralGuardrailsSheet {
  BehavioralGuardrailsSheet._();

  static Future<void> show(BuildContext context) async {
    await BehavioralGuardrailsEngine.instance.loadConfig();
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => const _GuardrailsSheetBody(),
    );
  }
}

class _GuardrailsSheetBody extends StatefulWidget {
  const _GuardrailsSheetBody();
  @override
  State<_GuardrailsSheetBody> createState() => _GuardrailsSheetBodyState();
}

class _GuardrailsSheetBodyState extends State<_GuardrailsSheetBody> {
  late bool _enabled;
  late bool _lunchFilter;
  late final TextEditingController _maxTradesCtrl;
  late final TextEditingController _maxLossCtrl;
  late final TextEditingController _lossCoolCtrl;
  late final TextEditingController _strikeCoolCtrl;

  @override
  void initState() {
    super.initState();
    final c = BehavioralGuardrailsEngine.instance.config;
    _enabled = c.enabled;
    _lunchFilter = c.lunchChopFilterEnabled;
    _maxTradesCtrl = TextEditingController(text: '${c.maxTradesPerDay}');
    _maxLossCtrl = TextEditingController(text: '${c.maxConsecutiveLosses}');
    _lossCoolCtrl = TextEditingController(text: '${c.lossCooldownMinutes}');
    _strikeCoolCtrl = TextEditingController(text: '${c.sameStrikeCooldownMinutes}');
  }

  @override
  void dispose() {
    _maxTradesCtrl.dispose();
    _maxLossCtrl.dispose();
    _lossCoolCtrl.dispose();
    _strikeCoolCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final next = BehavioralGuardrailsConfig(
      enabled: _enabled,
      maxTradesPerDay: (int.tryParse(_maxTradesCtrl.text.trim()) ?? 5).clamp(1, 30),
      maxConsecutiveLosses:
          (int.tryParse(_maxLossCtrl.text.trim()) ?? 2).clamp(1, 10),
      lossCooldownMinutes:
          (int.tryParse(_lossCoolCtrl.text.trim()) ?? 20).clamp(1, 180),
      sameStrikeCooldownMinutes:
          (int.tryParse(_strikeCoolCtrl.text.trim()) ?? 15).clamp(0, 120),
      lunchChopFilterEnabled: _lunchFilter,
    );
    await BehavioralGuardrailsEngine.instance.updateConfig(next);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final g = BehavioralGuardrailsEngine.instance;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final remSec = g.lossCooldownUntilMs > nowMs
        ? ((g.lossCooldownUntilMs - nowMs) / 1000.0).ceil()
        : 0;
    final inLunch = BehavioralGuardrailsEngine.isLunchChopWindowIst(nowMs);

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
            16, 14, 16, MediaQuery.of(context).viewInsets.bottom + 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Behavioral Guardrails (Discipline)',
                      style: QuantTheme.heading(size: 15)),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: (remSec > 0 ? QuantTheme.negative : QuantTheme.positive)
                      .withOpacity(0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: (remSec > 0 ? QuantTheme.negative : QuantTheme.positive)
                        .withOpacity(0.45),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'TODAY: ${g.tradesToday}/${g.config.maxTradesPerDay} Trades • Loss Streak: ${g.consecutiveLosses}/${g.config.maxConsecutiveLosses} • Lunch Window: ${inLunch ? "ACTIVE" : "OFF"}',
                      style: QuantTheme.mono(
                          size: 9.5,
                          color: QuantTheme.textPrimary,
                          weight: FontWeight.w800),
                    ),
                    if (remSec > 0) ...[
                      const SizedBox(height: 4),
                      Text(
                        'COOLDOWN LOCKED: ${(remSec / 60.0).ceil()}m remaining (${remSec}s)',
                        style: QuantTheme.mono(
                            size: 9.5,
                            color: QuantTheme.negative,
                            weight: FontWeight.w800),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('Enable Active Guardrails',
                    style: QuantTheme.heading(size: 12.5)),
                subtitle: Text(
                    'Enforces loss cooldown, daily trade cap & strike re-entry lock on live signals & quick trade.',
                    style: QuantTheme.label(size: 10)),
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v),
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('11:30–13:15 IST Lunch-Chop Filter',
                    style: QuantTheme.heading(size: 12.5)),
                subtitle: Text(
                    'Midday theta-decay zone: blocks weak entries unless high-conviction fresh breakout.',
                    style: QuantTheme.label(size: 10)),
                value: _lunchFilter,
                onChanged: (v) => setState(() => _lunchFilter = v),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(child: _numBox('Max Trades / Day', _maxTradesCtrl)),
                  const SizedBox(width: 8),
                  Expanded(child: _numBox('Loss Streak Limit', _maxLossCtrl)),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: _numBox('Loss Cooldown (min)', _lossCoolCtrl)),
                  const SizedBox(width: 8),
                  Expanded(
                      child: _numBox('Same-Strike SL Lock (m)', _strikeCoolCtrl)),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  if (remSec > 0 || g.consecutiveLosses > 0)
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () {
                          g.clearActiveCooldowns();
                          setState(() {});
                        },
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(color: QuantTheme.warning),
                        ),
                        child: Text('UNLOCK NOW',
                            style: QuantTheme.mono(
                                size: 10,
                                color: QuantTheme.warning,
                                weight: FontWeight.w800)),
                      ),
                    ),
                  if (remSec > 0 || g.consecutiveLosses > 0)
                    const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: SizedBox(
                      height: 44,
                      child: ElevatedButton(
                        onPressed: _save,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: QuantTheme.headerNavy,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)),
                        ),
                        child: Text('SAVE GUARDRAILS',
                            style: QuantTheme.heading(
                                size: 12, color: Colors.white)),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _numBox(String label, TextEditingController ctrl) => TextField(
        controller: ctrl,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          filled: true,
          fillColor: QuantTheme.bgMain,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
        ),
      );
}
