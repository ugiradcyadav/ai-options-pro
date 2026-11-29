import 'package:ai_options_pro/core/app_error_logger.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import '../core/models.dart';
import 'constituent_flow_engine.dart';

class ResolvedContract {
  final String securityId;
  final String tradingSymbol;
  final UnderlyingIndex index;
  final String expiryIso; // YYYY-MM-DD
  final int strike;
  final OptionType optionType;
  final int lotSize;
  final double tickSize;
  final String exchangeSegment; // 'NFO' or 'BFO'

  const ResolvedContract({
    required this.securityId,
    required this.tradingSymbol,
    required this.index,
    required this.expiryIso,
    required this.strike,
    required this.optionType,
    required this.lotSize,
    this.tickSize = 0.05,
    required this.exchangeSegment,
  });

  String get contractKey =>
      '${index.dhanSymbol}|$expiryIso|$strike|${optionType == OptionType.ce ? "CE" : "PE"}';
}

class ResolvedFutureContract {
  final String securityId;
  final String tradingSymbol;
  final UnderlyingIndex index;
  final String expiryIso;
  final int lotSize;
  final double tickSize;
  final String exchangeSegment; // 'NFO' or 'BFO'

  const ResolvedFutureContract({
    required this.securityId,
    required this.tradingSymbol,
    required this.index,
    required this.expiryIso,
    required this.lotSize,
    this.tickSize = 0.05,
    required this.exchangeSegment,
  });
}

class InstrumentMasterService {
  static final InstrumentMasterService instance = InstrumentMasterService._();
  InstrumentMasterService._();

  static const String angelMasterUrl =
      'https://margincalculator.angelbroking.com/OpenAPI_File/files/OpenAPIScripMaster.json';

  final Map<String, ResolvedContract> _contractsByKey = {};
  final Map<String, String> _nseEquityTokens = {};
  final Map<UnderlyingIndex, List<ResolvedFutureContract>>
      _futuresByIndex = {
    for (final u in UnderlyingIndex.values) u: <ResolvedFutureContract>[],
  };
  final Map<UnderlyingIndex, List<String>> _expiriesByIndex = {
    for (final u in UnderlyingIndex.values) u: <String>[],
  };
  final Map<UnderlyingIndex, int> _lotSizeByIndex = {};
  final Map<UnderlyingIndex, double> _tickSizeByIndex = {};

  bool isLoaded = false;
  bool _loadingInFlight = false;
  String masterVersion = 'UNLOADED';
  String lastLoadError = '';

  static const Set<String> _allowedSymbols = {
    'NIFTY',
    'BANKNIFTY',
    'FINNIFTY',
    'SENSEX',
  };

  static const Map<String, int> _monthMap = {
    'JAN': 1, 'FEB': 2, 'MAR': 3, 'APR': 4, 'MAY': 5, 'JUN': 6,
    'JUL': 7, 'AUG': 8, 'SEP': 9, 'OCT': 10, 'NOV': 11, 'DEC': 12,
  };

  static String? parseAngelExpiryToIso(String raw) {
    final s = raw.trim().toUpperCase();
    final reg = RegExp(r'^(\d{1,2})([A-Z]{3})(\d{2,4})$');
    final m = reg.firstMatch(s);
    if (m == null) return null;
    final dd = int.tryParse(m.group(1) ?? '');
    final mon = _monthMap[m.group(2) ?? ''];
    var yy = int.tryParse(m.group(3) ?? '');
    if (dd == null || mon == null || yy == null) return null;
    if (yy < 100) yy += 2000;
    return '${yy.toString().padLeft(4, "0")}-${mon.toString().padLeft(2, "0")}-${dd.toString().padLeft(2, "0")}';
  }

  static UnderlyingIndex? matchExactIndex(String rawName) {
    final clean = rawName.trim().toUpperCase();
    if (!_allowedSymbols.contains(clean)) return null;
    if (clean == 'NIFTY') return UnderlyingIndex.nifty50;
    if (clean == 'BANKNIFTY') return UnderlyingIndex.bankNifty;
    if (clean == 'FINNIFTY') return UnderlyingIndex.finNifty;
    if (clean == 'SENSEX') return UnderlyingIndex.sensex;
    return null;
  }

  String? getNseEquityToken(String symbol) =>
      _nseEquityTokens[symbol.trim().toUpperCase()];

  int get loadedEquityCount => _nseEquityTokens.length;

  ResolvedFutureContract? getNearestFutureForIndex(UnderlyingIndex index) {
    final list = _futuresByIndex[index];
    if (list == null || list.isEmpty) return null;
    return list.first;
  }

  static String _filterMasterJsonInIsolate(
    String rawBody,
    Set<String> trackedEq,
  ) {
    final decoded = jsonDecode(rawBody);
    if (decoded is! List) return '';
    final filtered = <Map<String, dynamic>>[];
    for (final item in decoded) {
      if (item is Map) {
        final exch = (item['exch_seg'] ?? '').toString().toUpperCase();
        final inst = (item['instrumenttype'] ?? '').toString().toUpperCase();
        final name = (item['name'] ?? '').toString().toUpperCase();
        final sym = (item['symbol'] ?? '').toString().toUpperCase();

        final isTargetFo = (exch == 'NFO' || exch == 'BFO') &&
            (inst == 'OPTIDX' || inst == 'FUTIDX') &&
            _allowedSymbols.contains(name);
        final isTargetEq = exch == 'NSE' &&
            sym.endsWith('-EQ') &&
            (trackedEq.contains(name) ||
                trackedEq.contains(sym.substring(0, sym.length - 3)));

        if (isTargetFo || isTargetEq) {
          filtered.add(Map<String, dynamic>.from(item));
        }
      }
    }
    return jsonEncode(filtered);
  }

  Future<File?> _findLatestCachedMasterFile(Directory dir) async {
    try {
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) =>
              basename(f.path).startsWith('angel_sadhu_master_') &&
              f.path.endsWith('.json'))
          .toList();
      if (files.isEmpty) return null;
      files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      return files.first;
    } catch (_err, _st) { AppErrorLogger.record('instrument_master_service', _err, _st); 
      return null;
    }
  }

  Future<bool> loadOrRefreshMaster({bool forceDownload = false}) async {
    if (_loadingInFlight) return isLoaded;
    _loadingInFlight = true;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final todayStr = DateFormat('yyyyMMdd').format(
          DateTime.now().toUtc().add(const Duration(hours: 5, minutes: 30)));
      final cacheFile =
          File(join(dir.path, 'angel_sadhu_master_v4_$todayStr.json'));
      final trackedEq = ConstituentFlowEngine.allTrackedEquitySymbols;

      String jsonBody = '';
      if (!forceDownload &&
          await cacheFile.exists() &&
          await cacheFile.length() > 1024) {
        jsonBody = await cacheFile.readAsString();
      } else {
        try {
          final resp = await http.get(
            Uri.parse(angelMasterUrl),
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0.0.0 Mobile Safari/537.36',
              'Accept': 'application/json',
            },
          ).timeout(const Duration(seconds: 90));

          if (resp.statusCode == 200 && resp.body.length > 10000) {
            final rawBody = resp.body;
            jsonBody = await Isolate.run(
              () => _filterMasterJsonInIsolate(rawBody, trackedEq),
            );
            if (jsonBody.length > 1024) {
              final tmp = File('${cacheFile.path}.tmp');
              await tmp.writeAsString(jsonBody);
              await tmp.rename(cacheFile.path);
            }
          } else {
            lastLoadError = 'Instrument master HTTP ${resp.statusCode}';
          }
        } catch (e) {
          lastLoadError = 'Master download error: $e';
        }
      }

      // Fallback to most recent cached master file if today's download timed out
      if (jsonBody.length <= 1024) {
        final fallback = await _findLatestCachedMasterFile(dir);
        if (fallback != null && await fallback.length() > 1024) {
          jsonBody = await fallback.readAsString();
        }
      }

      if (jsonBody.isEmpty) {
        if (lastLoadError.isEmpty) {
          lastLoadError = 'Empty instrument master payload';
        }
        return false;
      }

      final count = loadFromAngelJsonList(jsonDecode(jsonBody) as List);
      final futCount = _futuresByIndex.values.fold<int>(
          0, (sum, list) => sum + list.length);
      masterVersion =
          'ANGEL-v4-$todayStr ($count opt, $futCount fut, ${_nseEquityTokens.length} eq)';
      isLoaded = count > 0;
      lastLoadError =
          isLoaded ? '' : 'No index option contracts found in master';
      return isLoaded;
    } catch (e) {
      lastLoadError = 'Master load error: $e';
      return false;
    } finally {
      _loadingInFlight = false;
    }
  }

  int loadFromAngelJsonList(List records, {DateTime? referenceNowUtc}) {
    _contractsByKey.clear();
    _nseEquityTokens.clear();
    for (final idx in UnderlyingIndex.values) {
      _expiriesByIndex[idx] = [];
      _futuresByIndex[idx] = [];
    }
    _lotSizeByIndex.clear();
    _tickSizeByIndex.clear();

    final nowIst = (referenceNowUtc ?? DateTime.now().toUtc())
        .add(const Duration(hours: 5, minutes: 30));
    final todayIso = DateFormat('yyyy-MM-dd').format(nowIst);
    final trackedEq = ConstituentFlowEngine.allTrackedEquitySymbols;

    final expirySets = <UnderlyingIndex, Set<String>>{
      for (final u in UnderlyingIndex.values) u: <String>{},
    };

    int loaded = 0;
    for (final raw in records) {
      if (raw is! Map) continue;
      final exch = (raw['exch_seg'] ?? '').toString().toUpperCase();
      final inst = (raw['instrumenttype'] ?? '').toString().toUpperCase();
      final token = (raw['token'] ?? '').toString().trim();
      final symbol = (raw['symbol'] ?? '').toString().trim().toUpperCase();
      final name = (raw['name'] ?? '').toString().trim().toUpperCase();

      if (exch == 'NSE' && symbol.endsWith('-EQ') && token.isNotEmpty) {
        final baseSym = symbol.substring(0, symbol.length - 3);
        if (trackedEq.contains(baseSym)) _nseEquityTokens[baseSym] = token;
        if (trackedEq.contains(name)) _nseEquityTokens[name] = token;
        continue;
      }

      if (exch != 'NFO' && exch != 'BFO') continue;
      final idx = matchExactIndex(name);
      if (idx == null) continue;
      if (idx == UnderlyingIndex.sensex && exch != 'BFO') continue;
      if (idx != UnderlyingIndex.sensex && exch != 'NFO') continue;

      final expIso = parseAngelExpiryToIso((raw['expiry'] ?? '').toString());
      final lotSize = int.tryParse((raw['lotsize'] ?? '0').toString()) ?? 0;
      final tickSize = parseAngelTickSize(raw['tick_size']);
      if (token.isEmpty || expIso == null || lotSize <= 0) continue;
      if (expIso.compareTo(todayIso) < 0) continue;

      if (inst == 'FUTIDX') {
        _futuresByIndex[idx]!.add(ResolvedFutureContract(
          securityId: token,
          tradingSymbol: symbol,
          index: idx,
          expiryIso: expIso,
          lotSize: lotSize,
          tickSize: tickSize,
          exchangeSegment: exch,
        ));
        continue;
      }

      if (inst != 'OPTIDX') continue;

      final strikeRaw =
          double.tryParse((raw['strike'] ?? '0').toString()) ?? 0.0;
      final strike = strikeRaw > 100000
          ? (strikeRaw / 100.0).round()
          : strikeRaw.round();
      if (strike <= 0) continue;

      OptionType? optType;
      if (symbol.endsWith('CE')) {
        optType = OptionType.ce;
      } else if (symbol.endsWith('PE')) {
        optType = OptionType.pe;
      }
      if (optType == null) continue;

      final contract = ResolvedContract(
        securityId: token,
        tradingSymbol: symbol,
        index: idx,
        expiryIso: expIso,
        strike: strike,
        optionType: optType,
        lotSize: lotSize,
          tickSize: tickSize,
        exchangeSegment: exch,
      );
      _contractsByKey[contract.contractKey] = contract;
      expirySets[idx]!.add(expIso);
      _lotSizeByIndex[idx] = lotSize;
      _tickSizeByIndex[idx] = tickSize;
      loaded++;
    }

    for (final idx in UnderlyingIndex.values) {
      final sorted = expirySets[idx]!.toList()..sort();
      _expiriesByIndex[idx] = sorted;
      _futuresByIndex[idx]!
          .sort((a, b) => a.expiryIso.compareTo(b.expiryIso));
    }
    isLoaded = loaded > 0;
    return loaded;
  }

  List<String> getExpiriesForIndex(UnderlyingIndex index) {
    return List<String>.unmodifiable(
        _expiriesByIndex[index] ?? const []);
  }

  int? getLotSizeForIndex(UnderlyingIndex index) => _lotSizeByIndex[index];

  static double parseAngelTickSize(dynamic rawTick) {
    final v = double.tryParse((rawTick ?? '').toString().trim()) ?? 0.0;
    if (v <= 0) return 0.05;
    // Angel OpenAPIScripMaster stores tick_size in paise (e.g. 5.000000 => Rs 0.05)
    return v >= 1.0 ? (v / 100.0) : v;
  }

  double getTickSizeForIndex(UnderlyingIndex index) => _tickSizeByIndex[index] ?? 0.05;

  ResolvedFutureContract? getNearestFutureForIndex(UnderlyingIndex index) {
    final list = _futuresByIndex[index];
    if (list == null || list.isEmpty) return null;
    return list.first;
  }

  List<int> getAvailableStrikesForExpiry(UnderlyingIndex index, String expiryIso) {
    final strikes = <int>{};
    for (final c in _contractsByKey.values) {
      if (c.index == index && c.expiryIso == expiryIso) {
        strikes.add(c.strike);
      }
    }
    final list = strikes.toList()..sort();
    return list;
  }

  /// T9/T10: Resolve ATM +/- halfWindowStrikes CE+PE contracts strictly from Angel master calendar
  List<ResolvedContract> getWindowContracts({
    required UnderlyingIndex index,
    required String expiryIso,
    required double spot,
    int halfWindowStrikes = 8,
  }) {
    final strikes = getAvailableStrikesForExpiry(index, expiryIso);
    if (strikes.isEmpty || spot <= 0) return const [];
    int bestIdx = 0;
    double bestDist = (strikes.first - spot).abs();
    for (int i = 1; i < strikes.length; i++) {
      final d = (strikes[i] - spot).abs();
      if (d < bestDist) {
        bestDist = d;
        bestIdx = i;
      }
    }
    final start = (bestIdx - halfWindowStrikes).clamp(0, strikes.length - 1);
    final end = (bestIdx + halfWindowStrikes).clamp(0, strikes.length - 1);
    final out = <ResolvedContract>[];
    for (int i = start; i <= end; i++) {
      final st = strikes[i];
      final ce = resolveOptionContract(index: index, expiryIso: expiryIso, strike: st, optionType: OptionType.ce);
      final pe = resolveOptionContract(index: index, expiryIso: expiryIso, strike: st, optionType: OptionType.pe);
      if (ce != null) out.add(ce);
      if (pe != null) out.add(pe);
    }
    return out;
  }

  ResolvedContract? resolveOptionContract({
    required UnderlyingIndex index,
    required String expiryIso,
    required int strike,
    required OptionType optionType,
  }) {
    final key =
        '${index.dhanSymbol}|$expiryIso|$strike|${optionType == OptionType.ce ? "CE" : "PE"}';
    return _contractsByKey[key];
  }
}
