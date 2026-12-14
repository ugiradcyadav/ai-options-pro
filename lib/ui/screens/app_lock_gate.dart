import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/app_error_logger.dart';
import '../theme/quant_theme.dart';

/// Optional Biometric / Device-PIN App Lock controlled from More -> Settings (default OFF).
class AppLockGate extends StatefulWidget {
  final Widget child;

  const AppLockGate({
    super.key,
    required this.child,
  });

  static const String _kPrefKey = 'sadhu_biometric_lock_enabled_v1';
  static final ValueNotifier<bool> enabledNotifier = ValueNotifier<bool>(false);

  static bool get isEnabled => enabledNotifier.value;

  static Future<void> loadPreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabledNotifier.value = prefs.getBool(_kPrefKey) ?? false;
    } catch (_err, _st) {
      AppErrorLogger.record('app_lock_gate', _err, _st);
    }
  }

  static Future<void> setEnabled(bool value) async {
    enabledNotifier.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kPrefKey, value);
    } catch (_err, _st) {
      AppErrorLogger.record('app_lock_gate', _err, _st);
    }
  }

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  final LocalAuthentication _auth = LocalAuthentication();

  bool _unlocked = false;
  bool _hasUnlockedOnce = false;
  bool _authInProgress = false;
  bool _deviceLockMissing = false;
  String _statusMessage = 'Authenticate with Fingerprint, Face, or Device PIN.';
  int _lastUnlockMs = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppLockGate.enabledNotifier.addListener(_onToggleChanged);
    if (!AppLockGate.isEnabled) {
      _unlocked = true;
      _hasUnlockedOnce = true;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (AppLockGate.isEnabled) unawaited(_authenticate());
      });
    }
  }

  void _onToggleChanged() {
    if (!mounted) return;
    if (!AppLockGate.isEnabled) {
      setState(() {
        _unlocked = true;
        _hasUnlockedOnce = true;
      });
    } else {
      setState(() {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!AppLockGate.isEnabled) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (!_authInProgress && _unlocked && mounted) {
        setState(() {
          _unlocked = false;
          _statusMessage = 'Locked on background. Authenticate to resume.';
        });
      }
    } else if (state == AppLifecycleState.resumed) {
      final elapsedMs = DateTime.now().millisecondsSinceEpoch - _lastUnlockMs;
      if (!_unlocked && !_authInProgress && elapsedMs > 2000) {
        unawaited(_authenticate());
      }
    }
  }

  @override
  void dispose() {
    AppLockGate.enabledNotifier.removeListener(_onToggleChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _authenticate() async {
    if (!AppLockGate.isEnabled || _authInProgress || !mounted) return;
    setState(() {
      _authInProgress = true;
      _deviceLockMissing = false;
      _statusMessage = 'Verifying identity...';
    });

    try {
      final isSupported = await _auth.isDeviceSupported();
      final canBio = await _auth.canCheckBiometrics;

      if (!isSupported && !canBio) {
        if (!mounted) return;
        setState(() {
          _deviceLockMissing = true;
          _unlocked = false;
          _statusMessage =
              'Device lock required. Enable Fingerprint or Screen PIN in Android Settings, then tap Retry.';
        });
        return;
      }

      final didAuthenticate = await _auth.authenticate(
        localizedReason: 'Authenticate to unlock Sadhu AI Terminal',
        options: const AuthenticationOptions(
          stickyAuth: true,
          biometricOnly: false,
          useErrorDialogs: true,
        ),
      );

      if (!mounted) return;
      if (didAuthenticate) {
        _lastUnlockMs = DateTime.now().millisecondsSinceEpoch;
        setState(() {
          _unlocked = true;
          _hasUnlockedOnce = true;
          _statusMessage = '';
        });
      } else {
        setState(() {
          _unlocked = false;
          _statusMessage = 'Authentication cancelled. Tap Unlock to try again.';
        });
      }
    } on PlatformException catch (e, st) {
      AppErrorLogger.record('app_lock_gate', e, st);
      if (!mounted) return;
      setState(() {
        _unlocked = false;
        _statusMessage =
            'Security check failed (${e.code}). Tap Unlock to retry.';
      });
    } catch (e, st) {
      AppErrorLogger.record('app_lock_gate', e, st);
      if (!mounted) return;
      setState(() {
        _unlocked = false;
        _statusMessage = 'Could not verify lock state. Tap Unlock to retry.';
      });
    } finally {
      if (mounted) {
        setState(() => _authInProgress = false);
      } else {
        _authInProgress = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!AppLockGate.isEnabled) {
      return widget.child;
    }
    if (!_hasUnlockedOnce) {
      return _buildLockShield();
    }

    return Stack(
      children: [
        AbsorbPointer(
          absorbing: !_unlocked,
          child: ExcludeSemantics(
            excluding: !_unlocked,
            child: widget.child,
          ),
        ),
        if (!_unlocked) Positioned.fill(child: _buildLockShield()),
      ],
    );
  }

  Widget _buildLockShield() {
    return Scaffold(
      backgroundColor: QuantTheme.commandNavy,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxWidth: 360),
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: QuantTheme.bgPanel,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: QuantTheme.border),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: QuantTheme.headerNavy.withOpacity(0.10),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      _deviceLockMissing
                          ? Icons.gpp_maybe_outlined
                          : Icons.fingerprint_rounded,
                      size: 34,
                      color: _deviceLockMissing
                          ? QuantTheme.negative
                          : QuantTheme.headerNavy,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Sadhu AI Locked',
                    style: QuantTheme.heading(size: 18),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _statusMessage,
                    textAlign: TextAlign.center,
                    style: QuantTheme.label(
                      size: 11.5,
                      color: _deviceLockMissing
                          ? QuantTheme.negative
                          : QuantTheme.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: ElevatedButton.icon(
                      onPressed: _authInProgress ? null : _authenticate,
                      icon: const Icon(Icons.lock_open_rounded, size: 18),
                      label: Text(
                        _authInProgress
                            ? 'Waiting for Biometrics...'
                            : (_deviceLockMissing
                                ? 'Retry Security Check'
                                : 'Unlock with Biometrics / PIN'),
                        style: QuantTheme.heading(
                          size: 12.5,
                          color: Colors.white,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: QuantTheme.headerNavy,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
