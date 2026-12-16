import 'dart:async';
import 'dart:convert';
import 'package:flutter/widgets.dart';
import '../core/app_error_logger.dart';
import '../core/models.dart';
import '../data/angel_smartapi_engine.dart';
import '../data/expiry_historical_backfill_engine.dart';
import '../data/forever_db.dart';
import '../data/market_data_engine.dart';
import 'kronos_mini_engine.dart';
import 'pattern_scorecard_engine.dart';

class ReopenGapCheckResult {
  final bool shouldFetch;
  final int gapMinutes;
  final String reason;

  const ReopenGapCheckResult({
    required this.shouldFetch,
    required this.gapMinutes,
    required this.reason,
  });
}

class ReopenGapStatus {
  final bool isCatchingUp;
  final int lastGapMinutes;
  final int lastSyncAtMs;
  final String message;

  const ReopenGapStatus({
    this.isCatchingUp = false,
    this.lastGapMinutes = 0,
    this.lastSyncAtMs = 0,
    this.message = 'Idle',
  });
}

/// Automatic Reopen Time-Gap Catch-Up Engine (Step 23):
/// Solves the exact gap problem whenever the user minimizes, locks screen, switches apps,
/// or fully closes & reopens Sadhu AI during/after market hours:
/// 1. Listens directly to Flutter `AppLifecycleState` (`paused` / `resumed`) via `WidgetsBindingObserver`
/// 2. Persists `lastActiveMs` to SQLite so even full cold restarts detect exact missed minutes
/// 3. Checks actual `max(timestamp_ms)` of stored SPOT bars vs current IST market clock
/// 4. Handles the cold-start JWT race: queues pending gap catch-up until Angel One JWT + Spot are ready
/// 5. Bypasses the 45-minute routine throttle and immediately fetches ONLY the missed Spot + ATM Option gap
class ReopenGapCatchUpEngine with WidgetsBindingObserver {
  static final ReopenGapCatchUpEngine instance = ReopenGapCatchUpEngine._();
  ReopenGapCatchUpEngine._();

  static const String _kLastActiveStateKey = 'reopen_gap_last_active_v1';

  final ValueNotifier<ReopenGapStatus> statusNotifier =
      ValueNotifier<ReopenGapStatus>(const ReopenGapStatus());

  bool _observerAttached = false;
  bool _pendingGapCatchUp = true; // Always check for missed gap on fresh cold start
  bool _busy = false;
  int _pausedAtMs = 0;
  int _lastActiveMs = 0;
  int _lastGapSyncCompletedMs = 0;
  int _lastPersistedActiveMs = 0;

  UnderlyingIndex _activeIndex = UnderlyingIndex.nifty50;
  double _lastSpot = 0.0;
  String _lastExpiryIso = '';
  Future<void> Function(int spotAdded, int optAdded, int gapMins)? _onSyncDoneCallback;

  /// Pure IST market-window & gap detector (unit-tested):
  /// - Detects missed time gaps (>= minGapMinutes) from pause/resume, cold reopen, or DB bar lag
  /// - Avoids unnecessary fetches on weekends or pre-open before 09:16 IST when already synced
  static ReopenGapCheckResult evaluateReopenGap({
    required int nowMs,
    int? lastStoredSpotBarMs,
    int? pausedAtMs,
    int? lastActiveMs,
    int minGapMinutes = 2,
  }) {
    final nowIst = DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));

    // Determine effective market clock ceiling (clamped to 15:30 IST if post-close on a weekday)
    final isWeekday = nowIst.weekday >= DateTime.monday && nowIst.weekday <= DateTime.friday;
    final minsOfDay = nowIst.hour * 60 + nowIst.minute;
    final marketOpenMin = 9 * 60 + 15; // 09:15 IST
    final marketCloseMin = 15 * 60 + 30; // 15:30 IST

    // Compute reference ceiling timestamp in UTC ms
    int effectiveEndMs = nowMs;
    if (isWeekday && minsOfDay > marketCloseMin) {
      final closeIstUtc = DateTime.utc(nowIst.year, nowIst.month, nowIst.day, 15, 30)
          .subtract(const Duration(hours: 5, minutes: 30));
      effectiveEndMs = closeIstUtc.millisecondsSinceEpoch;
    }

    // 1. Check pause/background resume gap first
    int pauseGapMins = 0;
    if (pausedAtMs != null && pausedAtMs > 0 && effectiveEndMs > pausedAtMs) {
      pauseGapMins = ((effectiveEndMs - pausedAtMs) / 60000.0).floor();
    }

    // 2. Check cold-reopen gap from persisted lastActiveMs
    int reopenGapMins = 0;
    if (lastActiveMs != null && lastActiveMs > 0 && effectiveEndMs > lastActiveMs) {
      reopenGapMins = ((effectiveEndMs - lastActiveMs) / 60000.0).floor();
    }

    // 3. Check actual SQLite last SPOT bar lag vs effectiveEndMs
    int dbBarGapMins = 0;
    if (lastStoredSpotBarMs != null && lastStoredSpotBarMs > 0 && effectiveEndMs > lastStoredSpotBarMs) {
      dbBarGapMins = ((effectiveEndMs - lastStoredSpotBarMs) / 60000.0).floor();
    } else if (lastStoredSpotBarMs == null || lastStoredSpotBarMs <= 0) {
      // No spot bars at all yet -> definitely fetch!
      return const ReopenGapCheckResult(
        shouldFetch: true,
        gapMinutes: 60,
        reason: 'NO_LOCAL_BARS',
      );
    }

    // On weekends or before 09:16 IST on a weekday, only fetch if DB is missing previous session data (> 24h)
    if (!isWeekday || minsOfDay < marketOpenMin + 1) {
      if (dbBarGapMins >= 24 * 60) {
        return ReopenGapCheckResult(
          shouldFetch: true,
          gapMinutes: dbBarGapMins,
          reason: 'STALE_PREOPEN_DB',
        );
      }
      return ReopenGapCheckResult(
        shouldFetch: false,
        gapMinutes: 0,
        reason: 'OUTSIDE_SESSION_UP_TO_DATE',
      );
    }

    final maxGap = [pauseGapMins, reopenGapMins, dbBarGapMins]
        .reduce((a, b) => a > b ? a : b);

    if (maxGap >= minGapMinutes) {
      final src = dbBarGapMins >= maxGap
          ? 'DB_BAR_GAP'
          : (pauseGapMins >= reopenGapMins ? 'RESUME_GAP' : 'COLD_REOPEN_GAP');
      return ReopenGapCheckResult(
        shouldFetch: true,
        gapMinutes: maxGap,
        reason: src,
      );
    }

    return ReopenGapCheckResult(
      shouldFetch: false,
      gapMinutes: maxGap,
      reason: 'UP_TO_DATE',
    );
  }

  /// Attaches Flutter lifecycle observer & hydrates persisted last-active timestamp on app startup.
  Future<void> initializeOnStartup({
    Future<void> Function(int spotAdded, int optAdded, int gapMins)? onSyncDone,
  }) async {
    _onSyncDoneCallback = onSyncDone;
    _pendingGapCatchUp = true;

    if (!_observerAttached) {
      try {
        WidgetsBinding.instance.addObserver(this);
        _observerAttached = true;
      } catch (_err, _st) {
        // Safe in headless unit tests where WidgetsBinding isn't initialized
        AppErrorLogger.record('reopen_gap_engine', _err, _st);
      }
    }

    try {
      final raw = await ForeverDatabase.instance
          .loadMlCalibrationState(_kLastActiveStateKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _lastActiveMs = ((decoded['lastActiveMs'] ?? 0) as num).toInt();
        }
      }
    } catch (_err, _st) {
      AppErrorLogger.record('reopen_gap_engine', _err, _st);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _pausedAtMs = nowMs;
      _lastActiveMs = nowMs;
      unawaited(_persistLastActive(nowMs));
    } else if (state == AppLifecycleState.resumed) {
      _pendingGapCatchUp = true;
      unawaited(checkAndFillGapIfNeeded(
        index: _activeIndex,
        spot: _lastSpot > 0
            ? _lastSpot
            : (MarketDataEngine.instance.spotPrices[_activeIndex] ?? 0.0),
        expiryIso: _lastExpiryIso.isNotEmpty
            ? _lastExpiryIso
            : (MarketDataEngine.instance.selectedExpiry[_activeIndex] ?? ''),
        forceFromResume: true,
      ));
    }
  }

  Future<void> _persistLastActive(int nowMs) async {
    _lastPersistedActiveMs = nowMs;
    try {
      await ForeverDatabase.instance.saveMlCalibrationState(
        stateKey: _kLastActiveStateKey,
        payloadJson: jsonEncode({'lastActiveMs': nowMs}),
        updatedAtMs: nowMs,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('reopen_gap_engine', _err, _st);
    }
  }

  /// Called on every live market tick from `AutoQuantLifecycleEngine.onLiveMarketTick`:
  /// - Detects sudden inter-tick time jumps (> 90s, e.g. Android Doze / network drop)
  /// - Fires pending cold-start / resume catch-up the instant Angel One JWT + Spot are available
  Future<void> onLiveTick({
    required UnderlyingIndex index,
    required double spot,
    required String expiryIso,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _activeIndex = index;
    if (spot > 0) _lastSpot = spot;
    if (expiryIso.isNotEmpty) _lastExpiryIso = expiryIso;

    // Detect silent Android Doze / network-sleep gap (> 90 seconds between live ticks)
    if (_lastActiveMs > 0 && (nowMs - _lastActiveMs) >= 90000) {
      _pausedAtMs = _lastActiveMs;
      _pendingGapCatchUp = true;
    }

    if (_pendingGapCatchUp) {
      await checkAndFillGapIfNeeded(
        index: index,
        spot: _lastSpot,
        expiryIso: _lastExpiryIso,
        forceFromResume: false,
      );
    }

    _lastActiveMs = nowMs;
    // Persist heartbeat every 30s so even sudden OS app kills record exact last-seen time
    if ((nowMs - _lastPersistedActiveMs) >= 30000) {
      unawaited(_persistLastActive(nowMs));
    }
  }

  /// Inspects actual SQLite gap + pause/reopen gap and automatically fetches ONLY the missed tail
  /// for both Spot and ATM±5 current-expiry Option contracts.
  Future<bool> checkAndFillGapIfNeeded({
    required UnderlyingIndex index,
    required double spot,
    required String expiryIso,
    bool forceFromResume = false,
  }) async {
    if (_busy) return false;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // Anti-spam cooldown: wait at least 45s after a completed gap sync unless huge gap
    if (!forceFromResume && (nowMs - _lastGapSyncCompletedMs) < 45000) {
      return false;
    }

    // Wait until Angel One JWT is authenticated (keeps _pendingGapCatchUp = true for next tick!)
    if (!AngelSmartApiEngine.instance.hasValidJwt) {
      return false;
    }

    // Check latest stored SPOT bar timestamp for this index
    int? lastBarMs;
    try {
      final recent = await ForeverDatabase.instance.getRecentBars(
        indexName: index.label,
        optionType: 'SPOT',
        limit: 1,
      );
      if (recent.isNotEmpty) {
        lastBarMs = recent.first.timestampMs;
      }
    } catch (_err, _st) {
      AppErrorLogger.record('reopen_gap_engine', _err, _st);
    }

    final check = evaluateReopenGap(
      nowMs: nowMs,
      lastStoredSpotBarMs: lastBarMs,
      pausedAtMs: _pausedAtMs > 0 ? _pausedAtMs : null,
      lastActiveMs: _lastActiveMs > 0 ? _lastActiveMs : null,
      minGapMinutes: 2,
    );

    if (!check.shouldFetch) {
      _pendingGapCatchUp = false;
      _pausedAtMs = 0;
      return false;
    }

    // Do not overlap with an already-running manual backfill
    if (ExpiryHistoricalBackfillEngine.instance.progressNotifier.value.isRunning) {
      return false;
    }

    _busy = true;
    _pendingGapCatchUp = false;
    statusNotifier.value = ReopenGapStatus(
      isCatchingUp: true,
      lastGapMinutes: check.gapMinutes,
      lastSyncAtMs: nowMs,
      message: 'Auto-filling ${check.gapMinutes}m gap (${index.dhanSymbol})...',
    );

    int spotAdded = 0;
    int optAdded = 0;
    try {
      // 1. Force-fetch missed Spot gap for active index & refresh Kronos 1m/5m immediately
      spotAdded += await KronosMiniEngine.instance
          .catchUpSpotGapAndRefresh(index, force: true);

      // 2. Smart Incremental Watermark fetch for current expiry ATM ± 5 options (ONLY missed minutes!)
      final effSpot = spot > 0
          ? spot
          : (MarketDataEngine.instance.spotPrices[index] ?? 0.0);
      final effExpiry = expiryIso.isNotEmpty
          ? expiryIso
          : (MarketDataEngine.instance.selectedExpiry[index] ?? '');

      if (effSpot > 0 && effExpiry.isNotEmpty) {
        final daysBack = check.gapMinutes > 360 ? 2 : 1;
        final rep = await ExpiryHistoricalBackfillEngine.instance
            .runCurrentExpiryBackfill(
          index: index,
          expiryIso: effExpiry,
          spot: effSpot,
          halfWindowStrikes: 5,
          tradingDaysBack: daysBack,
        );
        spotAdded += rep.spotBarsSaved;
        optAdded += rep.optionBarsSaved;
      }

      // 3. Quietly catch up Spot gaps on the other 3 indices so switching charts has zero gap
      for (final other in UnderlyingIndex.values) {
        if (other == index) continue;
        try {
          await KronosMiniEngine.instance
              .catchUpSpotGapAndRefresh(other, force: true);
        } catch (_err, _st) {
          AppErrorLogger.record('reopen_gap_engine', _err, _st);
        }
      }

      // 4. Refresh forward scorecard & notify UI
      await PatternScorecardEngine.instance.refreshCachedSummary();

      final doneMs = DateTime.now().millisecondsSinceEpoch;
      _lastGapSyncCompletedMs = doneMs;
      _pausedAtMs = 0;
      _lastActiveMs = doneMs;
      unawaited(_persistLastActive(doneMs));

      final msg = (spotAdded + optAdded) > 0
          ? 'Reopen gap (${check.gapMinutes}m) filled: +$spotAdded spot, +$optAdded opt'
          : 'Reopen gap (${check.gapMinutes}m) checked — already synced';

      statusNotifier.value = ReopenGapStatus(
        isCatchingUp: false,
        lastGapMinutes: check.gapMinutes,
        lastSyncAtMs: doneMs,
        message: msg,
      );

      if (_onSyncDoneCallback != null) {
        await _onSyncDoneCallback!(spotAdded, optAdded, check.gapMinutes);
      }
      return true;
    } catch (_err, _st) {
      AppErrorLogger.record('reopen_gap_engine', _err, _st);
      statusNotifier.value = ReopenGapStatus(
        isCatchingUp: false,
        lastGapMinutes: check.gapMinutes,
        lastSyncAtMs: DateTime.now().millisecondsSinceEpoch,
        message: 'Gap sync retry queued',
      );
      _pendingGapCatchUp = true; // Retry automatically on next tick
      return false;
    } finally {
      _busy = false;
    }
  }
}
