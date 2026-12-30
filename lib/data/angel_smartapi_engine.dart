import '../engine/manual_live_execution_guard.dart';
import 'package:ai_options_pro/core/app_error_logger.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../core/http_safe_client.dart';
import '../core/models.dart';
import '../core/totp_auth.dart';
import '../engine/math_greeks.dart';
import 'forever_db.dart';
import 'instrument_master_service.dart';
import 'strike_selector.dart';

class AngelSmartApiEngine {
  static final AngelSmartApiEngine instance = AngelSmartApiEngine._();
  AngelSmartApiEngine._();

  static const FlutterSecureStorage _secure = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static const _kBrokerChoice = 'selected_broker_v1';
  static const _kSpApiKey = 'sp_angel_api_key_v1';
  static const _kSpClientCode = 'sp_angel_client_code_v1';
  static const _kSpOptInTotp = 'sp_angel_optin_totp_v1';

  static const _kAngelApiKey = 'sec_angel_api_key';
  static const _kAngelClientCode = 'sec_angel_client_code';
  static const _kAngelPin = 'sec_angel_pin';
  static const _kAngelTotpKey = 'sec_angel_totp_key';
  static const _kAngelOptInTotp = 'sec_angel_optin_totp';
  static const _kAngelJwtToken = 'sec_angel_jwt_token';
  static const _kAngelRefreshToken = 'sec_angel_refresh_token';
  static const _kAngelSessionIstDate = 'sec_angel_session_ist_date';
  static const _kAngelFeedToken = 'sec_angel_feed_token';

  String apiKey = '';
  String clientCode = '';
  String _pin = '';
  String _totpKey = '';
  bool optInTotpSaved = false;
  String jwtToken = '';
  String feedToken = '';
  String refreshToken = '';
  String _lastSessionIstDate = '';
  bool feedDeadAlertActive = false;
  String feedDeadReason = '';
  int _lastAutoRenewAttemptMs = 0;
  bool _isRenewingSession = false;
  void Function()? onSessionRenewed;
  String lastError = '';

  String _resolvedLocalIp = '';
  String _resolvedPublicIp = '';
  static const String _androidOsMac = '02:00:00:00:00:00';

  // Strict global 1 req / 1.15s queue for Angel One /market/v1/quote/ (prevents 403/429)
  Future<void> _quoteQueueTail = Future<void>.value();
  int _lastQuoteEndMs = 0;
  static const int _minQuoteGapMs = 1150;

  final Map<UnderlyingIndex, double> _lastSpotByIndex = {};
  final Map<String, int> _lastDbPersistMsByIndex = {};
  final Map<String, Map<String, int?>> _cachedOiDeltas = {};

  String get savedPin => _pin;
  String get savedTotpKey => _totpKey;

  Future<T> _runSerializedQuote<T>(
      Future<T> Function() action) {
    final completer = Completer<T>();
    _quoteQueueTail = _quoteQueueTail.then((_) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final waitMs = _minQuoteGapMs - (now - _lastQuoteEndMs);
      if (waitMs > 0) {
        await Future.delayed(Duration(milliseconds: waitMs));
      }
      try {
        final res = await action();
        _lastQuoteEndMs = DateTime.now().millisecondsSinceEpoch;
        if (!completer.isCompleted) completer.complete(res);
      } catch (e, st) {
        _lastQuoteEndMs = DateTime.now().millisecondsSinceEpoch;
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<String> _safeSecureRead(String key) async {
    try {
      return (await _secure.read(key: key)) ?? '';
    } catch (_err, _st) { AppErrorLogger.record('angel_smartapi_engine', _err, _st); 
      return '';
    }
  }

  Future<void> _safeSecureWrite(String key, String value) async {
    try {
      if (value.isEmpty) {
        await _secure.delete(key: key);
      } else {
        await _secure.write(key: key, value: value);
      }
    } catch (_err, _st) { AppErrorLogger.record('angel_smartapi_engine', _err, _st); }
  }

  Future<void> _safeSecureDelete(String key) async {
    try {
      await _secure.delete(key: key);
    } catch (_err, _st) {
      AppErrorLogger.record('angel_smartapi_engine', _err, _st);
    }
  }

  Future<void> _scrubLegacyPlaintextPrefs(SharedPreferences prefs) async {
    if (prefs.containsKey(_kSpApiKey)) await prefs.remove(_kSpApiKey);
    if (prefs.containsKey(_kSpClientCode)) await prefs.remove(_kSpClientCode);
    if (prefs.containsKey(_kSpOptInTotp)) await prefs.remove(_kSpOptInTotp);
  }



  static DateTime? parseJwtExpiryUtc(String token) {
    final clean = token.trim();
    if (clean.isEmpty) return null;
    try {
      final parts = clean.split('.');
      if (parts.length != 3) return null;
      final normalized = base64Url.normalize(parts[1]);
      final jsonStr = utf8.decode(base64Url.decode(normalized));
      final map = jsonDecode(jsonStr);
      if (map is Map && map['exp'] is num) {
        final expSec = (map['exp'] as num).toInt();
        return DateTime.fromMillisecondsSinceEpoch(expSec * 1000, isUtc: true);
      }
    } catch (_err, _st) { AppErrorLogger.record('angel_smartapi_engine', _err, _st); }
    return null;
  }

  static bool isJwtValid(String token, {DateTime? nowUtc}) {
    final clean = token.trim();
    if (clean.isEmpty) return false;
    final exp = parseJwtExpiryUtc(clean);
    if (exp == null) return true;
    final now = nowUtc ?? DateTime.now().toUtc();
    return now.isBefore(exp.subtract(const Duration(seconds: 60)));
  }

  bool get hasValidJwt => isJwtValid(jwtToken);

  Future<void> loadSavedConfig() async {
    final prefs = await SharedPreferences.getInstance();
    var secApi = await _safeSecureRead(_kAngelApiKey);
    var secClient = await _safeSecureRead(_kAngelClientCode);

    final legacyApi = prefs.getString(_kSpApiKey) ?? '';
    final legacyClient = prefs.getString(_kSpClientCode) ?? '';
    if (secApi.isEmpty && legacyApi.isNotEmpty) {
      secApi = legacyApi;
      await _safeSecureWrite(_kAngelApiKey, secApi);
    }
    if (secClient.isEmpty && legacyClient.isNotEmpty) {
      secClient = legacyClient;
      await _safeSecureWrite(_kAngelClientCode, secClient);
    }
    await _scrubLegacyPlaintextPrefs(prefs);

    apiKey = secApi;
    clientCode = secClient;
    _pin = await _safeSecureRead(_kAngelPin);
    _totpKey = await _safeSecureRead(_kAngelTotpKey);
    final secOptIn = await _safeSecureRead(_kAngelOptInTotp);
    optInTotpSaved = _totpKey.isNotEmpty || secOptIn == 'true';
    jwtToken = await _safeSecureRead(_kAngelJwtToken);
    refreshToken = await _safeSecureRead(_kAngelRefreshToken);
    _lastSessionIstDate = await _safeSecureRead(_kAngelSessionIstDate);
    feedToken = await _safeSecureRead(_kAngelFeedToken);
  }

  Future<void> wipeAllCredentials() async {
    await _safeSecureDelete(_kAngelApiKey);
    await _safeSecureDelete(_kAngelClientCode);
    await _safeSecureDelete(_kAngelPin);
    await _safeSecureDelete(_kAngelTotpKey);
    await _safeSecureDelete(_kAngelOptInTotp);
    await _safeSecureDelete(_kAngelJwtToken);
    await _safeSecureDelete(_kAngelRefreshToken);
    await _safeSecureDelete(_kAngelSessionIstDate);
    await _safeSecureDelete(_kAngelFeedToken);
    try {
      final prefs = await SharedPreferences.getInstance();
      await _scrubLegacyPlaintextPrefs(prefs);
    } catch (_err, _st) {
      AppErrorLogger.record('angel_smartapi_engine', _err, _st);
    }
    await TotpAuthManager.clearAllCredentials();
    apiKey = '';
    clientCode = '';
    _pin = '';
    _totpKey = '';
    optInTotpSaved = false;
    jwtToken = '';
    feedToken = '';
    refreshToken = '';
    _lastSessionIstDate = '';
    feedDeadAlertActive = false;
    feedDeadReason = '';
    lastError = '';
  }

  static Future<String> getSelectedBroker() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kBrokerChoice) ?? 'ANGEL';
  }

  static Future<void> setSelectedBroker(String broker) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBrokerChoice, broker);
  }

  bool get isConfigured =>
      apiKey.trim().isNotEmpty &&
      clientCode.trim().isNotEmpty &&
      (hasValidJwt || (_pin.isNotEmpty && _totpKey.isNotEmpty) || _pin.isNotEmpty);

  Future<void> _ensureRealNetworkInfo() async {
    if (_resolvedLocalIp.isEmpty || _resolvedLocalIp == '127.0.0.1') {
      try {
        final ifaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
          includeLoopback: false,
        );
        for (final iface in ifaces) {
          for (final addr in iface.addresses) {
            if (!addr.isLoopback && addr.address.isNotEmpty) {
              _resolvedLocalIp = addr.address;
              break;
            }
          }
          if (_resolvedLocalIp.isNotEmpty) break;
        }
      } catch (_err, _st) { AppErrorLogger.record('angel_smartapi_engine', _err, _st); }
      if (_resolvedLocalIp.isEmpty) _resolvedLocalIp = '192.168.1.1';
    }

    if (_resolvedPublicIp.isEmpty || _resolvedPublicIp == '127.0.0.1') {
      final ipRegex = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');
      for (final url in [
        'https://api4.ipify.org',
        'https://checkip.amazonaws.com',
        'https://ifconfig.me/ip',
      ]) {
        try {
          final resp = await http
              .get(Uri.parse(url))
              .timeout(const Duration(seconds: 4));
          if (resp.statusCode == 200) {
            final ip = resp.body.trim();
            if (ipRegex.hasMatch(ip)) {
              _resolvedPublicIp = ip;
              break;
            }
          }
        } catch (_err, _st) { AppErrorLogger.record('angel_smartapi_engine', _err, _st); }
      }
      if (_resolvedPublicIp.isEmpty) _resolvedPublicIp = _resolvedLocalIp;
    }
  }

  Map<String, String> _buildHeaders({bool includeAuth = true}) {
    final localIp =
        _resolvedLocalIp.isNotEmpty ? _resolvedLocalIp : '192.168.1.1';
    final publicIp =
        _resolvedPublicIp.isNotEmpty ? _resolvedPublicIp : localIp;
    final h = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'User-Agent':
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36',
      'X-UserType': 'USER',
      'X-SourceID': 'WEB',
      'X-ClientLocalIP': localIp,
      'X-ClientPublicIP': publicIp,
      'X-MACAddress': _androidOsMac,
      'X-PrivateKey': apiKey.trim(),
    };
    if (includeAuth && jwtToken.isNotEmpty) {
      h['Authorization'] = 'Bearer $jwtToken';
    }
    return h;
  }

  String _extractSafeBrokerError(http.Response resp) {
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map) {
        final code = (decoded['errorcode'] ??
                decoded['errorCode'] ??
                decoded['code'] ??
                '')
            .toString()
            .trim();
        final msg = (decoded['message'] ?? decoded['error'] ?? '')
            .toString()
            .trim();
        if (code.isNotEmpty || msg.isNotEmpty) {
          return '[Angel ${code.isNotEmpty ? code : "HTTP ${resp.statusCode}"}] $msg';
        }
      }
    } catch (_err, _st) { AppErrorLogger.record('angel_smartapi_engine', _err, _st); }
    return '[Angel HTTP ${resp.statusCode}] Quote/Auth rejected.';
  }

  Future<bool> loginAndSave({
    required String newApiKey,
    required String newClientCode,
    required String newPin,
    String newTotpSecret = '',
    String oneTimeOtp = '',
    bool optInStoreTotp = false,
    bool rememberPin = false,
  }) async {
    apiKey = newApiKey.trim();
    clientCode = newClientCode.trim().toUpperCase();
    final trimmedPin = newPin.trim();
    final cleanTotpKey =
        newTotpSecret.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z2-7]'), '');

    final prefs = await SharedPreferences.getInstance();
    await _scrubLegacyPlaintextPrefs(prefs);

    await _safeSecureWrite(_kAngelApiKey, apiKey);
    await _safeSecureWrite(_kAngelClientCode, clientCode);

    if (rememberPin && trimmedPin.isNotEmpty) {
      _pin = trimmedPin;
      await _safeSecureWrite(_kAngelPin, _pin);
    } else {
      _pin = '';
      await _safeSecureDelete(_kAngelPin);
    }

    if (optInStoreTotp && cleanTotpKey.isNotEmpty) {
      _totpKey = cleanTotpKey;
      optInTotpSaved = true;
      await _safeSecureWrite(_kAngelTotpKey, _totpKey);
      await _safeSecureWrite(_kAngelOptInTotp, 'true');
    } else {
      _totpKey = '';
      optInTotpSaved = false;
      await _safeSecureDelete(_kAngelTotpKey);
      await _safeSecureDelete(_kAngelOptInTotp);
    }

    await setSelectedBroker('ANGEL');
    final otpToUse = oneTimeOtp.trim().isNotEmpty
        ? oneTimeOtp.trim()
        : (cleanTotpKey.isNotEmpty
            ? TotpAuthManager.generateTotpCode(cleanTotpKey)
            : '');
    return ensureSession(
      forceLogin: true,
      ephemeralPin: trimmedPin,
      ephemeralOtp: otpToUse,
    );
  }

  static String istDateKey([DateTime? nowUtc]) {
    final ist = (nowUtc ?? DateTime.now().toUtc())
        .add(const Duration(hours: 5, minutes: 30));
    final mm = ist.month.toString().padLeft(2, '0');
    final dd = ist.day.toString().padLeft(2, '0');
    return '${ist.year}-$mm-$dd';
  }

  DateTime? get jwtExpiryUtc => parseJwtExpiryUtc(jwtToken);

  bool needsProactiveRenewal({DateTime? nowUtc}) {
    if (jwtToken.isEmpty) return true;
    final now = nowUtc ?? DateTime.now().toUtc();
    final exp = parseJwtExpiryUtc(jwtToken);
    if (exp != null &&
        !now.isBefore(exp.subtract(const Duration(minutes: 15)))) {
      return true;
    }
    // Angel sessions end daily: force fresh morning session from 08:30 IST (before 09:15)
    final ist = now.add(const Duration(hours: 5, minutes: 30));
    final mins = ist.hour * 60 + ist.minute;
    final todayKey = istDateKey(now);
    if (mins >= (8 * 60 + 30) && _lastSessionIstDate != todayKey) {
      return true;
    }
    return false;
  }

  Future<bool> refreshSessionWithRefreshToken() async {
    if (apiKey.isEmpty || refreshToken.isEmpty) return false;
    try {
      final resp = await SafeBrokerHttp.post(
        Uri.parse('https://apiconnect.angelone.in/rest/auth/angelbroking/jwt/v1/generateTokens'),
        headers: _buildHeaders(includeAuth: true),
        body: jsonEncode({'refreshToken': refreshToken}),
        timeout: const Duration(seconds: 10),
      );
      if (resp.statusCode == 200) {
        final body = jsonDecode(resp.body);
        if (body is Map && body['status'] == true && body['data'] != null) {
          final data = body['data'];
          final nextJwt = (data['jwtToken'] ?? '').toString();
          if (nextJwt.isNotEmpty) {
            jwtToken = nextJwt;
            final nextRefresh = (data['refreshToken'] ?? '').toString();
            if (nextRefresh.isNotEmpty) refreshToken = nextRefresh;
            final nextFeed = (data['feedToken'] ?? '').toString();
            if (nextFeed.isNotEmpty) feedToken = nextFeed;
            _lastSessionIstDate = istDateKey();
            await _safeSecureWrite(_kAngelJwtToken, jwtToken);
            await _safeSecureWrite(_kAngelRefreshToken, refreshToken);
            await _safeSecureWrite(_kAngelFeedToken, feedToken);
            await _safeSecureWrite(_kAngelSessionIstDate, _lastSessionIstDate);
            lastError = '';
            feedDeadAlertActive = false;
            feedDeadReason = '';
            return true;
          }
        }
      }
      lastError = _extractSafeBrokerError(resp);
      return false;
    } catch (_err, _st) {
      AppErrorLogger.record('angel_token_refresh', _err, _st);
      return false;
    }
  }

  Future<bool> checkAndRenewSessionIfNeeded() async {
    if (!isConfigured || _isRenewingSession) return false;
    if (!needsProactiveRenewal()) return false;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _lastAutoRenewAttemptMs < 60000) return false;
    _lastAutoRenewAttemptMs = nowMs;
    _isRenewingSession = true;
    try {
      final prevJwt = jwtToken;
      final ok = await ensureSession(forceLogin: false);
      if (ok && jwtToken.isNotEmpty && jwtToken != prevJwt) {
        onSessionRenewed?.call();
      }
      return ok;
    } finally {
      _isRenewingSession = false;
    }
  }

  Future<bool> ensureSession({
    bool forceLogin = false,
    String ephemeralPin = '',
    String ephemeralOtp = '',
  }) async {
    await loadSavedConfig();
    await _ensureRealNetworkInfo();

    final validNow = jwtToken.isNotEmpty && isJwtValid(jwtToken);
    if (!forceLogin && validNow && !needsProactiveRenewal()) {
      feedDeadAlertActive = false;
      feedDeadReason = '';
      return true;
    }

    // Step 1: Try refreshToken renewal before falling back to full TOTP login
    final explicitManualOtp = ephemeralOtp.isNotEmpty;
    if (!explicitManualOtp && refreshToken.isNotEmpty) {
      final refreshed = await refreshSessionWithRefreshToken();
      if (refreshed) return true;
    }

    // Step 2: Full TOTP + PIN login fallback
    final usePin = ephemeralPin.isNotEmpty ? ephemeralPin : _pin;
    final useOtp = ephemeralOtp.isNotEmpty
        ? ephemeralOtp
        : (_totpKey.isNotEmpty
            ? TotpAuthManager.generateTotpCode(_totpKey)
            : '');

    if (apiKey.isEmpty ||
        clientCode.isEmpty ||
        usePin.isEmpty ||
        useOtp.isEmpty) {
      if (!forceLogin && validNow) {
        // Current JWT is still valid today; avoid breaking an active manual-OTP session
        _lastSessionIstDate = istDateKey();
        await _safeSecureWrite(_kAngelSessionIstDate, _lastSessionIstDate);
        return true;
      }
      lastError = 'FEED DEAD: Session expired — configure PIN + Auto-TOTP or re-login.';
      feedDeadAlertActive = true;
      feedDeadReason = lastError;
      AppErrorLogger.record('angel_auth_renewal', lastError);
      return false;
    }

    try {
      final resp = await SafeBrokerHttp.post(
        Uri.parse('https://apiconnect.angelone.in/rest/auth/angelbroking/user/v1/loginByPassword'),
        headers: _buildHeaders(includeAuth: false),
        body: jsonEncode({
          'clientcode': clientCode,
          'password': usePin,
          'totp': useOtp,
          'state': 'live',
        }),
        timeout: const Duration(seconds: 10),
      );

      if (resp.statusCode == 200) {
        final body = jsonDecode(resp.body);
        if (body is Map && body['status'] == true && body['data'] != null) {
          final data = body['data'];
          jwtToken = (data['jwtToken'] ?? '').toString();
          refreshToken = (data['refreshToken'] ?? '').toString();
          feedToken = (data['feedToken'] ?? '').toString();
          _lastSessionIstDate = istDateKey();
          await _safeSecureWrite(_kAngelJwtToken, jwtToken);
          await _safeSecureWrite(_kAngelRefreshToken, refreshToken);
          await _safeSecureWrite(_kAngelFeedToken, feedToken);
          await _safeSecureWrite(_kAngelSessionIstDate, _lastSessionIstDate);
          lastError = '';
          feedDeadAlertActive = false;
          feedDeadReason = '';
          return true;
        }
      }
      lastError = _extractSafeBrokerError(resp);
      feedDeadAlertActive = true;
      feedDeadReason = lastError;
      AppErrorLogger.record('angel_auth_renewal', lastError);
      return false;
    } catch (_err, _st) {
      AppErrorLogger.record('angel_smartapi_engine', _err, _st);
      lastError = 'FEED DEAD: Network timeout renewing Angel One session.';
      feedDeadAlertActive = true;
      feedDeadReason = lastError;
      return false;
    }
  }

  /// Serialized multi-exchange quote fetcher (strictly <= 50 tokens total per call, 1.15s rate limit)
  Future<List<Map<String, dynamic>>> fetchMultiExchangeQuotes(
    Map<String, List<String>> exchangeTokens,
  ) async {
    final cleaned = <String, List<String>>{};
    int totalCount = 0;
    exchangeTokens.forEach((exch, toks) {
      final list = toks.where((t) => t.trim().isNotEmpty).toSet().toList();
      if (list.isNotEmpty) {
        cleaned[exch] = list;
        totalCount += list.length;
      }
    });
    if (totalCount == 0) return const [];

    await _ensureRealNetworkInfo();
    if (!hasValidJwt) {
      final ok = await ensureSession();
      if (!ok) return const [];
    }

    return _runSerializedQuote(() async {
      for (int attempt = 0; attempt < 2; attempt++) {
        try {
          final resp = await SafeBrokerHttp.post(
            Uri.parse(
                'https://apiconnect.angelone.in/rest/secure/angelbroking/market/v1/quote/'),
            headers: _buildHeaders(),
            body: jsonEncode({
              'mode': 'FULL',
              'exchangeTokens': cleaned,
            }),
            timeout: const Duration(seconds: 10),
          );

          if (resp.statusCode == 200) {
            final body = jsonDecode(resp.body);
            if (body is Map && body['status'] == true) {
              final fetched = body['data']?['fetched'] as List? ?? [];
              lastError = '';
              return fetched
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList();
            }
            final errCode = (body is Map
                    ? (body['errorcode'] ?? body['errorCode'] ?? '')
                    : '')
                .toString()
                .toUpperCase();
            lastError = _extractSafeBrokerError(resp);
            if ((errCode == 'AB1010' || errCode == 'AG8001') && attempt == 0) {
              final relogged = await ensureSession(forceLogin: true);
              if (relogged) continue;
            }
            if (attempt == 0) {
              await Future.delayed(const Duration(milliseconds: 1400));
              continue;
            }
            return const <Map<String, dynamic>>[];
          }

          lastError = _extractSafeBrokerError(resp);
          if ((resp.statusCode == 403 || resp.statusCode == 429) &&
              attempt == 0) {
            await Future.delayed(const Duration(milliseconds: 1500));
            continue;
          }
          return const <Map<String, dynamic>>[];
        } catch (e) {
          lastError = 'Angel quote error: $e';
          if (attempt == 0) {
            await Future.delayed(const Duration(milliseconds: 1200));
            continue;
          }
          return const <Map<String, dynamic>>[];
        }
      }
      return const <Map<String, dynamic>>[];
    });
  }

  /// Serialized single-exchange batch quote fetcher (chunks of 50 tokens)
  Future<List<Map<String, dynamic>>> fetchBatchMarketQuotes({
    required String exchange,
    required List<String> tokens,
  }) async {
    if (tokens.isEmpty) return const [];
    final results = <Map<String, dynamic>>[];
    for (int start = 0; start < tokens.length; start += 30) {
      final end = (start + 30 > tokens.length) ? tokens.length : start + 30;
      final chunk = tokens.sublist(start, end);
      final batch = await fetchMultiExchangeQuotes({exchange: chunk});
      results.addAll(batch);
    }
    return results;
  }

  Future<double?> fetchRmsCapital() async {
    if (!hasValidJwt) return null;
    await _ensureRealNetworkInfo();
    try {
      final resp = await SafeBrokerHttp.get(
        Uri.parse(
            'https://apiconnect.angelone.in/rest/secure/angelbroking/user/v1/getRMS'),
        headers: _buildHeaders(),
        timeout: const Duration(seconds: 6),
      );
      if (resp.statusCode == 200) {
        final body = jsonDecode(resp.body);
        if (body is Map && body['status'] == true && body['data'] != null) {
          final net =
              body['data']['net'] ?? body['data']['availablecash'] ?? '0';
          return double.tryParse(net.toString());
        }
      }
    } catch (_err, _st) { AppErrorLogger.record('angel_smartapi_engine', _err, _st); }
    return null;
  }

  static String spotTokenForIndex(UnderlyingIndex index) {
    switch (index) {
      case UnderlyingIndex.nifty50:
        return '99926000';
      case UnderlyingIndex.bankNifty:
        return '99926009';
      case UnderlyingIndex.finNifty:
        return '99926037';
      case UnderlyingIndex.sensex:
        return '99919000';
    }
  }

  static int normalizeAngelOiToLots(int rawOiQty, int lotSize) {
    if (rawOiQty <= 0 || lotSize <= 0) return 0;
    return (rawOiQty / lotSize).round();
  }

  Future<Map<String, dynamic>?> fetchLiveSpotAndChain({
    required UnderlyingIndex index,
    required String expiryIso,
  }) async {
    await _ensureRealNetworkInfo();
    if (!hasValidJwt) {
      final ok = await ensureSession();
      if (!ok) return null;
    }

    final master = InstrumentMasterService.instance;
    if (!master.isLoaded) {
      final loaded = await master.loadOrRefreshMaster();
      if (!loaded) {
        lastError = 'Instrument master unavailable: ${master.lastLoadError}';
        return null;
      }
    }

    final idxToken = spotTokenForIndex(index);
    final spotExch = index.spotExchange;
    final foExch = index.foExchange;
    double spot = _lastSpotByIndex[index] ?? 0.0;
    double changePct = 0.0;
    final exchangeTsMs = DateTime.now().millisecondsSinceEpoch;

    // First-ever poll for this index: resolve spot once so ATM strike band can be built
    if (spot <= 0) {
      final spotFetched =
          await fetchBatchMarketQuotes(exchange: spotExch, tokens: [idxToken]);
      if (spotFetched.isNotEmpty) {
        final item = spotFetched.first;
        spot = ((item['ltp'] ?? 0) as num).toDouble();
        changePct = ((item['percentChange'] ?? 0) as num).toDouble();
        if (spot > 0) _lastSpotByIndex[index] = spot;
      } else {
        if (lastError.isEmpty) {
          lastError = 'Spot quote unavailable for ${index.label}.';
        }
        return null;
      }
    }
    if (spot <= 0) return null;

    // ATM ± 10 strikes = 21 strikes x 2 = 42 option tokens + 1 spot = 43 tokens in ONE single call!
    final band =
        StrikeSelectionEngine.getMonitoringStrikeBand(index, spot, radius: 6);
    final atm = StrikeSelectionEngine.computeAtmStrike(index, spot);
    final step = index.strikeStep;
    final tYears =
        StrikeSelectionEngine.computeFractionalYearsToExpiryIst(expiryIso);

    final List<String> foTokens = [];
    final Map<int, ResolvedContract> ceContracts = {};
    final Map<int, ResolvedContract> peContracts = {};

    for (final strike in band) {
      final ceC = master.resolveOptionContract(
        index: index,
        expiryIso: expiryIso,
        strike: strike,
        optionType: OptionType.ce,
      );
      final peC = master.resolveOptionContract(
        index: index,
        expiryIso: expiryIso,
        strike: strike,
        optionType: OptionType.pe,
      );
      if (ceC != null) {
        foTokens.add(ceC.securityId);
        ceContracts[strike] = ceC;
      }
      if (peC != null) {
        foTokens.add(peC.securityId);
        peContracts[strike] = peC;
      }
    }

    if (foTokens.isEmpty) {
      lastError =
          'No contracts resolved in master for ${index.dhanSymbol} $expiryIso ($foExch).';
      return null;
    }

    // Single-exchange FO quote fetch (26 tokens in 1 fast serialized request)
    final combinedFetched = await fetchBatchMarketQuotes(exchange: foExch, tokens: foTokens);
    final Map<String, Map> quoteByToken = {};
    for (final f in combinedFetched) {
      final tok = (f['symbolToken'] ?? '').toString();
      if (tok.isNotEmpty) quoteByToken[tok] = f;
    }

    final liveSpotMap = quoteByToken[idxToken];
    if (liveSpotMap != null) {
      final s = ((liveSpotMap['ltp'] ?? 0) as num).toDouble();
      if (s > 0) {
        spot = s;
        _lastSpotByIndex[index] = s;
      }
      changePct = ((liveSpotMap['percentChange'] ?? changePct) as num).toDouble();
    }

    if (quoteByToken.isEmpty) return null;

    final receivedAtMs = DateTime.now().millisecondsSinceEpoch;
    final db = ForeverDatabase.instance;
    final shouldPersistDb =
        receivedAtMs - (_lastDbPersistMsByIndex[index.label] ?? 0) >= 30000;
    if (shouldPersistDb) {
      _lastDbPersistMsByIndex[index.label] = receivedAtMs;
    }

    double? parityForward;
    final atmCeC = ceContracts[atm];
    final atmPeC = peContracts[atm];
    if (atmCeC != null && atmPeC != null) {
      final ceQ = quoteByToken[atmCeC.securityId];
      final peQ = quoteByToken[atmPeC.securityId];
      if (ceQ != null && peQ != null) {
        final cLtp = ((ceQ['ltp'] ?? 0) as num).toDouble();
        final pLtp = ((peQ['ltp'] ?? 0) as num).toDouble();
        if (cLtp > 0 && pLtp > 0 && tYears > 0) {
          parityForward = MathGreeksEngine.deriveForwardFromParity(
            spot: spot,
            atmStrike: atm.toDouble(),
            atmCallMid: cLtp,
            atmPutMid: pLtp,
            timeYears: tYears,
          );
        }
      }
    }

    final rows = <StrikeRowSnapshot>[];
    for (final strike in band) {
      final ceC = ceContracts[strike];
      final peC = peContracts[strike];
      if (ceC == null || peC == null) continue;

      final ceQ = quoteByToken[ceC.securityId];
      final peQ = quoteByToken[peC.securityId];
      if (ceQ == null || peQ == null) continue;

      final ceLtp = ((ceQ['ltp'] ?? 0) as num).toDouble();
      final peLtp = ((peQ['ltp'] ?? 0) as num).toDouble();
      if (ceLtp <= 0 && peLtp <= 0) continue;

      final lotSize = ceC.lotSize;
      final ceOiLots = normalizeAngelOiToLots(
          ((ceQ['opnInterest'] ?? 0) as num).toInt(), lotSize);
      final peOiLots = normalizeAngelOiToLots(
          ((peQ['opnInterest'] ?? 0) as num).toInt(), lotSize);
      final ceVol = ((ceQ['tradeVolume'] ?? 0) as num).toInt();
      final peVol = ((peQ['tradeVolume'] ?? 0) as num).toInt();

      final ceDepthInfo = _extractRealDepth(ceQ['depth'] as Map?);
      final peDepthInfo = _extractRealDepth(peQ['depth'] as Map?);

      int? ceChg5, peChg5, ceChg15, peChg15, ceChg60, peChg60;
      if (shouldPersistDb || !_cachedOiDeltas.containsKey(ceC.securityId)) {
        await db.insertChainSnapshot(
          contractId: ceC.securityId,
          indexName: index.label,
          expiry: expiryIso,
          strike: strike,
          optionType: 'CE',
          timestampMs: receivedAtMs,
          ltp: ceLtp,
          bid: ceDepthInfo['bid'] as double?,
          ask: ceDepthInfo['ask'] as double?,
          volume: ceVol,
          oiLots: ceOiLots,
          source: 'ANGEL_SMARTAPI',
        );
        await db.insertChainSnapshot(
          contractId: peC.securityId,
          indexName: index.label,
          expiry: expiryIso,
          strike: strike,
          optionType: 'PE',
          timestampMs: receivedAtMs,
          ltp: peLtp,
          bid: peDepthInfo['bid'] as double?,
          ask: peDepthInfo['ask'] as double?,
          volume: peVol,
          oiLots: peOiLots,
          source: 'ANGEL_SMARTAPI',
        );

        ceChg5 = await db.computeRealOiChange(
            contractId: ceC.securityId,
            currentOiLots: ceOiLots,
            nowMs: receivedAtMs,
            minutesAgo: 5);
        peChg5 = await db.computeRealOiChange(
            contractId: peC.securityId,
            currentOiLots: peOiLots,
            nowMs: receivedAtMs,
            minutesAgo: 5);
        ceChg15 = await db.computeRealOiChange(
            contractId: ceC.securityId,
            currentOiLots: ceOiLots,
            nowMs: receivedAtMs,
            minutesAgo: 15);
        peChg15 = await db.computeRealOiChange(
            contractId: peC.securityId,
            currentOiLots: peOiLots,
            nowMs: receivedAtMs,
            minutesAgo: 15);
        ceChg60 = await db.computeRealOiChange(
            contractId: ceC.securityId,
            currentOiLots: ceOiLots,
            nowMs: receivedAtMs,
            minutesAgo: 60);
        peChg60 = await db.computeRealOiChange(
            contractId: peC.securityId,
            currentOiLots: peOiLots,
            nowMs: receivedAtMs,
            minutesAgo: 60);

        _cachedOiDeltas[ceC.securityId] = {
          '5': ceChg5,
          '15': ceChg15,
          '60': ceChg60,
        };
        _cachedOiDeltas[peC.securityId] = {
          '5': peChg5,
          '15': peChg15,
          '60': peChg60,
        };
      } else {
        final cMap = _cachedOiDeltas[ceC.securityId];
        final pMap = _cachedOiDeltas[peC.securityId];
        ceChg5 = cMap?['5'];
        ceChg15 = cMap?['15'];
        ceChg60 = cMap?['60'];
        peChg5 = pMap?['5'];
        peChg15 = pMap?['15'];
        peChg60 = pMap?['60'];
      }

      final dteDays = tYears * 365.0;
      final ceG = MathGreeksEngine.computeIvAndGreeks(
        spot: spot,
        strike: strike.toDouble(),
        optionLtp: ceLtp,
        daysToExpiry: dteDays,
        isCall: true,
        bidPrice: ceDepthInfo['bid'] as double?,
        askPrice: ceDepthInfo['ask'] as double?,
        forwardPriceOverride: parityForward,
      );
      final peG = MathGreeksEngine.computeIvAndGreeks(
        spot: spot,
        strike: strike.toDouble(),
        optionLtp: peLtp,
        daysToExpiry: dteDays,
        isCall: false,
        bidPrice: peDepthInfo['bid'] as double?,
        askPrice: peDepthInfo['ask'] as double?,
        forwardPriceOverride: parityForward,
      );

      final ceBidQty = ceDepthInfo['bidQty'] as int;
      final ceAskQty = ceDepthInfo['askQty'] as int;
      final peBidQty = peDepthInfo['bidQty'] as int;
      final peAskQty = peDepthInfo['askQty'] as int;

      final offset = (strike - atm) ~/ step;
      rows.add(
        StrikeRowSnapshot(
          strike: strike,
          offset: offset,
          ceSecurityId: ceC.securityId,
          peSecurityId: peC.securityId,
          ceTradingSymbol: ceC.tradingSymbol,
          peTradingSymbol: peC.tradingSymbol,
          lotSize: lotSize,
          ceLtp: ceLtp,
          peLtp: peLtp,
          ceOi: ceOiLots,
          peOi: peOiLots,
          ceOiChange5m: ceChg5,
          peOiChange5m: peChg5,
          ceOiChange15m: ceChg15,
          peOiChange15m: peChg15,
          ceOiChange60m: ceChg60,
          peOiChange60m: peChg60,
          ceVolume: ceVol,
          peVolume: peVol,
          ceIv: ceG.rawSolvedIv != null ? ceG.ivPct : null,
          peIv: peG.rawSolvedIv != null ? peG.ivPct : null,
          ceDelta: ceG.delta,
          peDelta: peG.delta,
          ceGamma: ceG.gamma,
          peGamma: peG.gamma,
          ceTheta: ceG.theta,
          peTheta: peG.theta,
          ceVega: ceG.vega,
          peVega: peG.vega,
          ceBid: ceDepthInfo['bid'] as double?,
          ceAsk: ceDepthInfo['ask'] as double?,
          peBid: peDepthInfo['bid'] as double?,
          peAsk: peDepthInfo['ask'] as double?,
          ceBidQty: ceBidQty,
          ceAskQty: ceAskQty,
          peBidQty: peBidQty,
          peAskQty: peAskQty,
          ceImbalance: (ceBidQty + ceAskQty) > 0
              ? MathGreeksEngine.calculateOrderBookImbalance(
                  totalBidQty: ceBidQty.toDouble(),
                  totalAskQty: ceAskQty.toDouble(),
                )
              : null,
          peImbalance: (peBidQty + peAskQty) > 0
              ? MathGreeksEngine.calculateOrderBookImbalance(
                  totalBidQty: peBidQty.toDouble(),
                  totalAskQty: peAskQty.toDouble(),
                )
              : null,
          source: 'ANGEL_SMARTAPI',
          exchangeTimestampMs: exchangeTsMs,
          receivedAtMs: receivedAtMs,
        ),
      );
    }

    return {
      'spot': spot,
      'changePct': changePct,
      'rows': rows,
      'receivedAtMs': receivedAtMs,
      'source': 'ANGEL_SMARTAPI',
    };
  }

  static Map<String, dynamic> _extractRealDepth(Map? depth) {
    if (depth == null) {
      return {'bid': null, 'ask': null, 'bidQty': 0, 'askQty': 0};
    }
    final buyList = depth['buy'] as List? ?? const [];
    final sellList = depth['sell'] as List? ?? const [];

    double? bestBid;
    int totalBidQty = 0;
    if (buyList.isNotEmpty && buyList.first is Map) {
      final p = ((buyList.first['price'] ?? 0) as num).toDouble();
      if (p > 0) bestBid = p;
      for (final e in buyList) {
        if (e is Map) totalBidQty += ((e['quantity'] ?? 0) as num).toInt();
      }
    }

    double? bestAsk;
    int totalAskQty = 0;
    if (sellList.isNotEmpty && sellList.first is Map) {
      final p = ((sellList.first['price'] ?? 0) as num).toDouble();
      if (p > 0) bestAsk = p;
      for (final e in sellList) {
        if (e is Map) totalAskQty += ((e['quantity'] ?? 0) as num).toInt();
      }
    }

    return {
      'bid': bestBid,
      'ask': bestAsk,
      'bidQty': totalBidQty,
      'askQty': totalAskQty,
    };
  }

  Map<String, String> _brokerJsonHeaders() => {
        'Authorization': 'Bearer $jwtToken',
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'X-UserType': 'USER',
        'X-SourceID': 'WEB',
        'X-ClientLocalIP': _resolvedLocalIp.isNotEmpty ? _resolvedLocalIp : '127.0.0.1',
        'X-ClientPublicIP': _resolvedPublicIp.isNotEmpty ? _resolvedPublicIp : '106.193.147.98',
        'X-MACAddress': 'fe80::216e:6507:bddb:64ed',
        'X-PrivateKey': apiKey,
      };

  int _lastHistCallMs = 0;

  /// Fetches 1-minute historical candles over [fromDateIst]..[toDateIst] ('YYYY-MM-DD HH:MM')
  /// with 420ms rate-limit pacing (safe under Angel One 3 req/sec historical quota).
  Future<List<List<dynamic>>> fetchHistoricalCandlesRange1m({
    required String exchange,
    required String symbolToken,
    required String fromDateIst,
    required String toDateIst,
  }) async {
    if (symbolToken.isEmpty || fromDateIst.isEmpty || toDateIst.isEmpty) {
      return const [];
    }
    final ok = await ensureSession();
    if (!ok || jwtToken.isEmpty) return const [];

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final waitMs = 420 - (nowMs - _lastHistCallMs);
    if (waitMs > 0) {
      await Future.delayed(Duration(milliseconds: waitMs));
    }
    _lastHistCallMs = DateTime.now().millisecondsSinceEpoch;

    try {
      final resp = await http
          .post(
            Uri.parse('https://apiconnect.angelone.in/rest/secure/angelbroking/historical/v1/getCandleData'),
            headers: _brokerJsonHeaders(),
            body: jsonEncode({
              'exchange': exchange,
              'symboltoken': symbolToken,
              'interval': 'ONE_MINUTE',
              'fromdate': fromDateIst,
              'todate': toDateIst,
            }),
          )
          .timeout(const Duration(seconds: 12));
      _lastHistCallMs = DateTime.now().millisecondsSinceEpoch;
      if (resp.statusCode != 200) return const [];
      final decoded = jsonDecode(resp.body);
      if (decoded is Map && decoded['status'] == true && decoded['data'] is List) {
        return (decoded['data'] as List).whereType<List<dynamic>>().toList();
      }
    } catch (_err, _st) {
      AppErrorLogger.record('angel_smartapi_engine', _err, _st);
    }
    return const [];
  }

  /// Fetches today 09:15 IST -> now 1-minute candles for any option contract to compute Session VWAP + 6/9 EMA.
  Future<List<List<dynamic>>> fetchIntradayOptionCandles1m({
    required String exchange,
    required String symbolToken,
  }) async {
    if (symbolToken.isEmpty) return const [];
    final ok = await ensureSession();
    if (!ok || jwtToken.isEmpty) return const [];
    try {
      final istNow = DateTime.now().toUtc().add(const Duration(hours: 5, minutes: 30));
      String two(int n) => n.toString().padLeft(2, '0');
      final dateStr = '${istNow.year}-${two(istNow.month)}-${two(istNow.day)}';
      final fromDate = '$dateStr 09:15';
      final toDate = '$dateStr ${two(istNow.hour)}:${two(istNow.minute)}';
      final resp = await http
          .post(
            Uri.parse('https://apiconnect.angelone.in/rest/secure/angelbroking/historical/v1/getCandleData'),
            headers: _brokerJsonHeaders(),
            body: jsonEncode({
              'exchange': exchange,
              'symboltoken': symbolToken,
              'interval': 'ONE_MINUTE',
              'fromdate': fromDate,
              'todate': toDate,
            }),
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return const [];
      final decoded = jsonDecode(resp.body);
      if (decoded is Map && decoded['status'] == true && decoded['data'] is List) {
        return (decoded['data'] as List).whereType<List<dynamic>>().toList();
      }
    } catch (_err, _st) {
      AppErrorLogger.record('angel_smartapi_engine', _err, _st);
    }
    return const [];
  }

  /// Places a live order on logged-in Angel One account (MARKET, LIMIT, or physical STOPLOSS_LIMIT).
  Future<Map<String, dynamic>> placeBrokerOrder({
    required String tradingSymbol,
    required String symbolToken,
    required String exchange,
    required String transactionType,
    required int quantity,
    String orderType = 'MARKET',
    String variety = 'NORMAL',
    String productType = 'INTRADAY',
    double price = 0.0,
    double triggerPrice = 0.0,
      BrokerOrderPurpose purpose = BrokerOrderPurpose.newEntry,
    String? manualConfirmationToken,
    String? authorizedBracketId,
  }) async {
    final _execGate = purpose == BrokerOrderPurpose.newEntry
        ? ManualLiveExecutionGuard.instance.consumeEntrySliceToken(
            manualTokenId: manualConfirmationToken,
            symbolToken: symbolToken,
            side: transactionType,
            sliceQuantity: quantity,
          )
        : ManualLiveExecutionGuard.instance.authorizeBrokerLifecycleAction(
            purpose: purpose,
            authorizedBracketId: authorizedBracketId,
            symbolToken: symbolToken,
            quantity: quantity,
          );
    if (!_execGate.allowed) {
      return {'ok': false, 'message': _execGate.reason};
    }
    final ok = await ensureSession();
    if (!ok || jwtToken.isEmpty) {
      return {'ok': false, 'message': 'Angel One session inactive. Login in Broker Setup.'};
    }
    try {
      final payload = {
        'variety': variety,
        'tradingsymbol': tradingSymbol,
        'symboltoken': symbolToken,
        'transactiontype': transactionType,
        'exchange': exchange,
        'ordertype': orderType,
        'producttype': productType,
        'duration': 'DAY',
        'price': price > 0 ? price.toStringAsFixed(2) : '0',
        'squareoff': '0',
        'stoploss': '0',
        'triggerprice': triggerPrice > 0 ? triggerPrice.toStringAsFixed(2) : '0',
        'quantity': quantity.toString(),
      };
      final resp = await http
          .post(
            Uri.parse('https://apiconnect.angelone.in/rest/secure/angelbroking/order/v1/placeOrder'),
            headers: _brokerJsonHeaders(),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));
      final decoded = jsonDecode(resp.body);
      if (resp.statusCode == 200 && decoded is Map && decoded['status'] == true) {
        final data = decoded['data'];
        final orderId = (data is Map ? (data['orderid'] ?? '') : '').toString();
        return {'ok': true, 'orderId': orderId, 'message': 'Order placed: $orderId'};
      }
      final msg = (decoded is Map ? (decoded['message'] ?? decoded['errorcode']) : null)?.toString() ?? 'HTTP ${resp.statusCode}';
      return {'ok': false, 'message': 'Angel Rejected: $msg'};
    } catch (_err, _st) {
      AppErrorLogger.record('angel_smartapi_engine', _err, _st);
      return {'ok': false, 'message': 'Order request failed: $_err'};
    }
  }

  /// Modifies an open physical Stop-Loss order on Angel One (used by Auto Trailing SL).
  Future<Map<String, dynamic>> modifyBrokerOrder({
    required String orderId,
    required String tradingSymbol,
    required String symbolToken,
    required String exchange,
    required int quantity,
    required double price,
    required double triggerPrice,
    String variety = 'STOPLOSS',
    String orderType = 'STOPLOSS_LIMIT',
    String productType = 'INTRADAY',
      String? authorizedBracketId,
  }) async {
    final _modGate = ManualLiveExecutionGuard.instance.authorizeBrokerLifecycleAction(
      purpose: BrokerOrderPurpose.modifySl,
      authorizedBracketId: authorizedBracketId,
      symbolToken: symbolToken,
      quantity: quantity,
      orderId: orderId,
    );
    if (!_modGate.allowed) {
      return {'ok': false, 'message': _modGate.reason};
    }
    if (orderId.isEmpty) return {'ok': false, 'message': 'Missing orderId'};
    final ok = await ensureSession();
    if (!ok || jwtToken.isEmpty) return {'ok': false, 'message': 'Session inactive'};
    try {
      final resp = await http
          .post(
            Uri.parse('https://apiconnect.angelone.in/rest/secure/angelbroking/order/v1/modifyOrder'),
            headers: _brokerJsonHeaders(),
            body: jsonEncode({
              'variety': variety,
              'orderid': orderId,
              'ordertype': orderType,
              'producttype': productType,
              'duration': 'DAY',
              'price': price.toStringAsFixed(2),
              'triggerprice': triggerPrice.toStringAsFixed(2),
              'quantity': quantity.toString(),
              'tradingsymbol': tradingSymbol,
              'symboltoken': symbolToken,
              'exchange': exchange,
            }),
          )
          .timeout(const Duration(seconds: 8));
      final decoded = jsonDecode(resp.body);
      if (resp.statusCode == 200 && decoded is Map && decoded['status'] == true) {
        return {'ok': true, 'orderId': orderId, 'message': 'SL trailed to ₹${triggerPrice.toStringAsFixed(2)}'};
      }
      return {'ok': false, 'message': 'Modify failed (HTTP ${resp.statusCode})'};
    } catch (_err, _st) {
      AppErrorLogger.record('angel_smartapi_engine', _err, _st);
      return {'ok': false, 'message': 'Modify error: $_err'};
    }
  }

  /// Cancels an open order on Angel One (used for OCO cleanup when TP hits before SL).
  Future<bool> cancelBrokerOrder({
    required String orderId,
    String variety = 'STOPLOSS',
      String? authorizedBracketId,
  }) async {
    final _cancelGate = ManualLiveExecutionGuard.instance.authorizeBrokerLifecycleAction(
      purpose: BrokerOrderPurpose.cancelSl,
      authorizedBracketId: authorizedBracketId,
      symbolToken: '',
      quantity: 0,
      orderId: orderId,
    );
    if (!_cancelGate.allowed) {
      return false;
    }
    if (orderId.isEmpty) return false;
    final ok = await ensureSession();
    if (!ok || jwtToken.isEmpty) return false;
    try {
      final resp = await http
          .post(
            Uri.parse('https://apiconnect.angelone.in/rest/secure/angelbroking/order/v1/cancelOrder'),
            headers: _brokerJsonHeaders(),
            body: jsonEncode({'variety': variety, 'orderid': orderId}),
          )
          .timeout(const Duration(seconds: 8));
      final decoded = jsonDecode(resp.body);
      return resp.statusCode == 200 && decoded is Map && decoded['status'] == true;
    } catch (_err, _st) {
      AppErrorLogger.record('angel_smartapi_engine', _err, _st);
      return false;
    }
  }

  /// Fetches live Angel One order book for bracket reconciliation (null on auth/network failure).
  Future<List<Map<String, dynamic>>?> fetchBrokerOrderBook() async {
    final ok = await ensureSession();
    if (!ok || jwtToken.isEmpty) return null;
    try {
      final resp = await http
          .get(
            Uri.parse('https://apiconnect.angelone.in/rest/secure/angelbroking/order/v1/getOrderBook'),
            headers: _brokerJsonHeaders(),
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return null;
      final decoded = jsonDecode(resp.body);
      if (decoded is Map && decoded['status'] == true) {
        final raw = decoded['data'];
        if (raw is List) {
          return raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        return const [];
      }
    } catch (_err, _st) {
      AppErrorLogger.record('angel_smartapi_engine', _err, _st);
    }
    return null;
  }

  /// Fetches live Angel One net positions for external-exit & qty reconciliation (null on error).
  Future<List<Map<String, dynamic>>?> fetchBrokerPositions() async {
    final ok = await ensureSession();
    if (!ok || jwtToken.isEmpty) return null;
    try {
      final resp = await http
          .get(
            Uri.parse('https://apiconnect.angelone.in/rest/secure/angelbroking/order/v1/getPosition'),
            headers: _brokerJsonHeaders(),
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return null;
      final decoded = jsonDecode(resp.body);
      if (decoded is Map && decoded['status'] == true) {
        final raw = decoded['data'];
        if (raw is List) {
          return raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        return const [];
      }
    } catch (_err, _st) {
      AppErrorLogger.record('angel_smartapi_engine', _err, _st);
    }
    return null;
  }
}
