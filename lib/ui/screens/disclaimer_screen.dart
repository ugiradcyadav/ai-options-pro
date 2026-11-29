import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/quant_theme.dart';

class DisclaimerGateScreen extends StatefulWidget {
  final VoidCallback onAccepted;

  const DisclaimerGateScreen({
    super.key,
    required this.onAccepted,
  });

  static const String prefsKey = 'sadhu_disclaimer_accepted_v1';

  static Future<bool> isAccepted() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(prefsKey) ?? false;
  }

  static Future<void> markAccepted() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefsKey, true);
  }

  @override
  State<DisclaimerGateScreen> createState() => _DisclaimerGateScreenState();
}

class _DisclaimerGateScreenState extends State<DisclaimerGateScreen> {
  bool _acknowledged = false;
  bool _saving = false;

  Future<void> _accept() async {
    if (!_acknowledged || _saving) return;
    setState(() => _saving = true);
    await DisclaimerGateScreen.markAccepted();
    if (!mounted) return;
    widget.onAccepted();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: QuantTheme.bgMain,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 12),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: QuantTheme.headerNavy,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'SADHU AI • MANDATORY NOTICE',
                  style: QuantTheme.mono(
                    size: 10.5,
                    color: Colors.white,
                    weight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Paper Trading Only — Not Investment Advice',
                style: QuantTheme.heading(size: 19),
              ),
              const SizedBox(height: 14),
              Expanded(
                child: SingleChildScrollView(
                  child: QuantPanel(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _bullet(
                          '1. Paper-Only Simulation:',
                          'This application operates strictly in PAPER mode. Live broker order execution is hard-disabled and no real-money orders can be placed.',
                        ),
                        const SizedBox(height: 10),
                        _bullet(
                          '2. Not Investment Advice:',
                          'All signals, probabilities, Greeks, regime indicators, and backtests are personal research analytics — not SEBI-registered investment or trading advice.',
                        ),
                        const SizedBox(height: 10),
                        _bullet(
                          '3. Options Buying Risk:',
                          'Options trading (including NIFTY 50 and SENSEX contracts) carries a high risk of total capital loss. Historical or simulated paper results do not guarantee future performance.',
                        ),
                        const SizedBox(height: 10),
                        _bullet(
                          '4. Market Data Accuracy:',
                          'Broker APIs, WebSockets, and third-party feeds can lag, disconnect, or return incomplete data. Always verify prices independently before any real-world decision.',
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              CheckboxListTile(
                value: _acknowledged,
                onChanged: (v) => setState(() => _acknowledged = v ?? false),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                activeColor: QuantTheme.headerNavy,
                title: Text(
                  'I understand Sadhu AI is PAPER ONLY, not investment advice, and does not execute live orders.',
                  style: QuantTheme.label(
                    size: 11.5,
                    color: QuantTheme.textPrimary,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton(
                  onPressed: (_acknowledged && !_saving) ? _accept : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: QuantTheme.headerNavy,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: QuantTheme.border,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: Text(
                    _saving
                        ? 'Saving...'
                        : 'Accept & Enter Paper Mode',
                    style: QuantTheme.heading(
                      size: 13,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bullet(String title, String body) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: QuantTheme.heading(size: 12)),
        const SizedBox(height: 3),
        Text(body, style: QuantTheme.label(size: 11)),
      ],
    );
  }
}
