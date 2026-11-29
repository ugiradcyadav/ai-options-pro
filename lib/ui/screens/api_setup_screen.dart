import 'package:flutter/material.dart';
import '../../data/angel_smartapi_engine.dart';
import '../../data/market_data_engine.dart';
import '../theme/quant_theme.dart';

class ApiSetupScreen extends StatefulWidget {
  final VoidCallback onConnectedSuccess;

  const ApiSetupScreen({
    super.key,
    required this.onConnectedSuccess,
  });

  @override
  State<ApiSetupScreen> createState() => _ApiSetupScreenState();
}

class _ApiSetupScreenState extends State<ApiSetupScreen> {
  bool _isBusy = false;
  String _statusMessage = '';
  bool _statusIsError = false;

  final _angelApiKeyCtrl = TextEditingController();
  final _angelClientCodeCtrl = TextEditingController();
  final _angelPinCtrl = TextEditingController();
  final _angelOtpCtrl = TextEditingController();
  final _angelTotpSeedCtrl = TextEditingController();

  // T7: rememberPin strictly defaults to OFF
  bool _angelRememberPin = false;
  bool _angelOptInTotp = false;

  @override
  void initState() {
    super.initState();
    _loadEncryptedFields();
  }

  Future<void> _loadEncryptedFields() async {
    await AngelSmartApiEngine.instance.loadSavedConfig();
    if (!mounted) return;
    final angel = AngelSmartApiEngine.instance;
    setState(() {
      _angelApiKeyCtrl.text = angel.apiKey;
      _angelClientCodeCtrl.text = angel.clientCode;
      _angelPinCtrl.text = angel.savedPin;
      _angelRememberPin = angel.savedPin.isNotEmpty;
      _angelTotpSeedCtrl.text = angel.savedTotpKey;
      _angelOptInTotp = angel.optInTotpSaved;
    });
  }

  Future<void> _connectAngelOne() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _statusMessage = 'Authenticating Angel One SmartAPI...';
      _statusIsError = false;
    });

    final ok = await AngelSmartApiEngine.instance.loginAndSave(
      newApiKey: _angelApiKeyCtrl.text,
      newClientCode: _angelClientCodeCtrl.text,
      newPin: _angelPinCtrl.text,
      newTotpSecret: _angelOptInTotp ? _angelTotpSeedCtrl.text : '',
      oneTimeOtp: _angelOtpCtrl.text,
      optInStoreTotp: _angelOptInTotp,
      rememberPin: _angelRememberPin,
    );

    if (ok) {
      await MarketDataEngine.instance.initializeAndStart();
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        _statusMessage = 'Angel One connected (encrypted storage only).';
        _statusIsError = false;
      });
      widget.onConnectedSuccess();
      if (mounted) Navigator.of(context).pop();
    } else {
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        _statusMessage = AngelSmartApiEngine.instance.lastError.isNotEmpty
            ? AngelSmartApiEngine.instance.lastError
            : 'Angel One authentication failed.';
        _statusIsError = true;
      });
    }
  }

  Future<void> _confirmAndWipeCredentials() async {
    if (_isBusy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: QuantTheme.bgPanel,
        title: Text('Wipe All Credentials?', style: QuantTheme.heading(size: 15)),
        content: Text(
          'This will permanently delete your encrypted Angel One API key, client code, PIN, TOTP secret, JWT/refresh tokens, and disconnect the live feed.',
          style: QuantTheme.label(size: 11.5, color: QuantTheme.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: QuantTheme.negative,
              foregroundColor: Colors.white,
            ),
            child: const Text('Wipe Everything'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _isBusy = true;
      _statusMessage = 'Wiping encrypted credentials...';
      _statusIsError = false;
    });

    MarketDataEngine.instance.disposeEngine();
    await AngelSmartApiEngine.instance.wipeAllCredentials();
    MarketDataEngine.instance.isConnected = false;
    MarketDataEngine.instance.activeDataSource = 'NONE';
    MarketDataEngine.instance.connectionStatusText =
        'NO DATA - Credentials wiped';

    if (!mounted) return;
    setState(() {
      _angelApiKeyCtrl.clear();
      _angelClientCodeCtrl.clear();
      _angelPinCtrl.clear();
      _angelOtpCtrl.clear();
      _angelTotpSeedCtrl.clear();
      _angelRememberPin = false;
      _angelOptInTotp = false;
      _isBusy = false;
      _statusMessage = 'All broker credentials wiped from encrypted storage.';
      _statusIsError = false;
    });
    widget.onConnectedSuccess();
  }

  @override
  void dispose() {
    _angelApiKeyCtrl.dispose();
    _angelClientCodeCtrl.dispose();
    _angelPinCtrl.dispose();
    _angelOtpCtrl.dispose();
    _angelTotpSeedCtrl.dispose();
    super.dispose();
  }

  InputDecoration _inputDec(String label, String hint) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: QuantTheme.label(size: 11.5),
      hintStyle: QuantTheme.label(size: 11, color: QuantTheme.textSecondary),
      filled: true,
      fillColor: QuantTheme.bgMain,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: QuantTheme.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: QuantTheme.border),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: QuantTheme.bgMain,
      appBar: AppBar(
        title: const Text('Angel SmartAPI Setup (Encrypted)'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            QuantPanel(
              padding: const EdgeInsets.all(12),
              backgroundColor: QuantTheme.bgElevated,
              borderColor: QuantTheme.positive.withOpacity(0.45),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.verified_user_outlined,
                      size: 18, color: QuantTheme.positive),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Encrypted Storage Only (T7): API Key, Client Code, tokens, and optional PIN/TOTP are stored strictly in Android EncryptedSharedPreferences. Device backups are disabled (allowBackup=false).',
                      style: QuantTheme.label(
                        size: 10.5,
                        color: QuantTheme.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            QuantPanel(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Angel One SmartAPI Credentials',
                      style: QuantTheme.heading(size: 13.5)),
                  const SizedBox(height: 4),
                  Text(
                    'Single broker lifecycle (Legacy Dhan parked). Market data only — live orders are disabled.',
                    style: QuantTheme.label(size: 10),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _angelApiKeyCtrl,
                    decoration: _inputDec('SmartAPI Key', 'Enter Angel API key'),
                    style: QuantTheme.mono(size: 12),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _angelClientCodeCtrl,
                    textCapitalization: TextCapitalization.characters,
                    decoration: _inputDec('Client Code', 'e.g. A123456'),
                    style: QuantTheme.mono(size: 12),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _angelPinCtrl,
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    decoration: _inputDec('4-Digit Trading PIN', '****'),
                    style: QuantTheme.mono(size: 12),
                  ),
                  const SizedBox(height: 6),
                  CheckboxListTile(
                    value: _angelRememberPin,
                    onChanged: (v) =>
                        setState(() => _angelRememberPin = v ?? false),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: QuantTheme.headerNavy,
                    title: Text(
                      'Remember PIN in encrypted storage (default: OFF)',
                      style: QuantTheme.label(
                        size: 11,
                        color: QuantTheme.textPrimary,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  CheckboxListTile(
                    value: _angelOptInTotp,
                    onChanged: (v) =>
                        setState(() => _angelOptInTotp = v ?? false),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: QuantTheme.headerNavy,
                    title: Text(
                      'Save TOTP Secret for automatic pre-09:15 IST login',
                      style: QuantTheme.label(
                        size: 11,
                        color: QuantTheme.textPrimary,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (_angelOptInTotp)
                    TextField(
                      controller: _angelTotpSeedCtrl,
                      obscureText: true,
                      decoration: _inputDec(
                          'Base32 TOTP Secret', 'Paste Angel TOTP secret key'),
                      style: QuantTheme.mono(size: 12),
                    )
                  else
                    TextField(
                      controller: _angelOtpCtrl,
                      keyboardType: TextInputType.number,
                      decoration: _inputDec(
                          '6-Digit Live Authenticator OTP', '123456'),
                      style: QuantTheme.mono(size: 12),
                    ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: ElevatedButton(
                      onPressed: _isBusy ? null : _connectAngelOne,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: QuantTheme.headerNavy,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: Text(
                        _isBusy
                            ? 'Connecting...'
                            : 'Connect Angel One SmartAPI',
                        style: QuantTheme.heading(
                            size: 12.5, color: Colors.white),
                      ),
                    ),
                  ),
                  if (_statusMessage.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      _statusMessage,
                      style: QuantTheme.mono(
                        size: 10.5,
                        color: _statusIsError
                            ? QuantTheme.negative
                            : QuantTheme.positive,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            QuantPanel(
              padding: const EdgeInsets.all(14),
              borderColor: QuantTheme.negative.withOpacity(0.45),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Credential Hygiene',
                      style: QuantTheme.heading(
                          size: 12.5, color: QuantTheme.negative)),
                  const SizedBox(height: 4),
                  Text(
                    'Erase all saved Angel One & legacy broker secrets from Android encrypted storage and disconnect active streams immediately.',
                    style: QuantTheme.label(size: 10.5),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    height: 42,
                    child: OutlinedButton.icon(
                      onPressed: _isBusy ? null : _confirmAndWipeCredentials,
                      icon: const Icon(Icons.delete_forever_outlined,
                          size: 18, color: QuantTheme.negative),
                      label: Text(
                        'Wipe Credentials',
                        style: QuantTheme.heading(
                            size: 12, color: QuantTheme.negative),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: QuantTheme.negative),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
