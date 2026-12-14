import '../engine/manual_live_execution_guard.dart';
import 'package:ai_options_pro/core/app_error_logger.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/models.dart';
import '../data/constituent_flow_engine.dart';
import '../data/angel_smartapi_engine.dart';
import '../data/market_data_engine.dart';
import '../data/flow_data_engine.dart';
import '../data/forever_db.dart';
import '../data/macro_data_engine.dart';
import '../data/news_wire_engine.dart';
import '../data/participant_oi_engine.dart';
import '../data/instrument_master_service.dart';
import '../engine/ai_recalibration_engine.dart';
import '../engine/backtest_engine.dart';
import '../engine/execution_engine.dart';
import '../engine/exit_manager.dart';
import '../engine/journal_coach_engine.dart';
import '../engine/kronos_mini_engine.dart';
import '../engine/monthly_institutional_tracker.dart';
import '../engine/microstructure_vol_engine.dart';
import '../engine/auto_quant_lifecycle_engine.dart';
import '../engine/option_candle_geometry_engine.dart';
import '../engine/pattern_scorecard_engine.dart';
import '../engine/unusual_option_flow_engine.dart';
import '../engine/quant_edge_analytics_engine.dart';
import '../engine/minor_intel_engine.dart';
import '../engine/mtf_strategy_engine.dart';
import '../engine/regime_engine.dart';
import '../engine/behavioral_guardrails_engine.dart';
import '../engine/buyer_edge_filters_engine.dart';
import '../engine/signal_sound_alert_engine.dart';
import '../engine/spot_candle_anomaly_engine.dart';
import '../engine/sadhu_ml_engine.dart';
import '../engine/strategy_settings.dart';

class AppState extends ChangeNotifier {
  TradingMode tradingMode = TradingMode.paper;
  UnderlyingIndex selectedIndex = UnderlyingIndex.nifty50;
  RiskConfig riskConfig = const RiskConfig();

  List<TradeOrder> orders = [];
  List<PositionRecord> openPositions = [];
  List<Map<String, dynamic>> auditLogs = [];

  AiSignal? currentSignal;
  BacktestReport? latestBacktest;
  double todayNetRealizedPnlIst = 0.0;
  bool isBusy = false;
  Timer? _supervisorTimer;
  Timer? _intelTimer;

  // T3: Granular UI state slices (diff-only notifications)
  final ValueNotifier<int> quotesVersion = ValueNotifier<int>(0);
  final ValueNotifier<int> chainVersion = ValueNotifier<int>(0);
  final ValueNotifier<int> signalsVersion = ValueNotifier<int>(0);
  final ValueNotifier<int> positionsVersion = ValueNotifier<int>(0);
  final ValueNotifier<int> settingsVersion = ValueNotifier<int>(0);
  final ValueNotifier<int> intelVersion = ValueNotifier<int>(0);
  final ValueNotifier<TypedFeedHealthState> feedHealthNotifier =
      ValueNotifier<TypedFeedHealthState>(TypedFeedHealthState.initial);
  final ValueNotifier<String> feedDeadAlertNotifier = ValueNotifier<String>('');
  String _lastLoggedFeedDeadReason = '';

  String _lastQuotesFp = '';
  String _lastChainFp = '';
  String _lastSignalsFp = '';
  String _lastPositionsFp = '';
  String _lastSettingsFp = '';
  String _lastIntelFp = '';
  bool _runtimePaused = false;
  bool _disposed = false;
  int _lastSignalEvalMs = 0;

  // C4 & C5 Concurrency Locks
  bool _evalExitLock = false;
  bool _isExecutingOrder = false;

  // Per-index real measured regime & Minor intraday intelligence
  final Map<UnderlyingIndex, MeasuredRegimeSnapshot> measuredRegimes = {};
  final Map<UnderlyingIndex, SpotCandleAnomalyReport> spotAnomalies = {};
  final Map<UnderlyingIndex, BuyerEdgeSnapshot> buyerEdgeMap = {};
  final Map<UnderlyingIndex, List<double>> dailyIvHistoryMap = {};
  final Map<UnderlyingIndex, int> _lastIvPersistMs = {};
  final Map<UnderlyingIndex, IndexContributionSummary> contributions = {};
  final Map<UnderlyingIndex, StraddleGammaSnapshot?> straddleGammas = {};
  final Map<UnderlyingIndex, IntradayLevelsSnapshot> orbLevelsMap = {};
  final Map<UnderlyingIndex, List<double>> straddleSeriesMap = {};
  SadhuMlTrainingReport sadhuMlReport = SadhuMlTrainingReport.untrained;

  bool get isLiveMode =>
      tradingMode == TradingMode.live && ExecutionEngine.liveTradingUnlocked;
  AiSignal? get activeSignal => currentSignal;
  BacktestReport? get lastBacktestReport => latestBacktest;
  DataHealthStatus get dataHealth => MarketDataEngine.instance.dataHealth;

  BuyerEdgeSnapshot get activeBuyerEdge =>
      buyerEdgeMap[selectedIndex] ??
      BuyerEdgeSnapshot.collecting(selectedIndex.label);

  SpotCandleAnomalyReport get activeSpotAnomaly =>
      spotAnomalies[selectedIndex] ??
      SpotCandleAnomalyReport.normal(selectedIndex.label);

  MeasuredRegimeSnapshot get activeRegime =>
      measuredRegimes[selectedIndex] ??
      MeasuredRegimeSnapshot.collecting(selectedIndex.label, 0);

  FuturesBasisSnapshot? get activeFuturesBasis =>
      MinorIntelEngine.instance.getFuturesBasis(selectedIndex);

  IndexContributionSummary get activeContribution =>
      contributions[selectedIndex] ?? IndexContributionSummary.empty;

  StraddleGammaSnapshot? get activeStraddleGamma =>
      straddleGammas[selectedIndex];

  IntradayLevelsSnapshot get activeOrbLevels =>
      orbLevelsMap[selectedIndex] ?? IntradayLevelsSnapshot.collecting;

  MacroSnapshot get macroSnapshot => MacroDataEngine.instance.current;
  ParticipantOiSnapshot get participantOi =>
      ParticipantOiEngine.instance.current;
  List<MarketNewsItem> get newsItems =>
      NewsWireEngine.instance.items;
  int get newsLastFetchedMs => NewsWireEngine.instance.lastFetchedMs;
  String get newsErrorNote => NewsWireEngine.instance.lastError;

  JournalCoachSummary get journalSummary =>
      JournalCoachEngine.analyze(openPositions);

  double get todayRealizedLossInr =>
      todayNetRealizedPnlIst < 0 ? todayNetRealizedPnlIst.abs() : 0.0;

  double get openPositionsRiskInr {
    double risk = 0.0;
    for (final p in openPositions) {
      if (!p.isOpen) continue;
      risk += (p.avgEntryPrice - p.stopLossPrice).abs() * p.quantity;
    }
    return risk;
  }

  /// H4: Block fresh entries from 15:10 IST onward (5m buffer before 15:15 forced exit)
  static bool isAtOrPastEntryCutoffIst({DateTime? nowUtc}) {
    final ist = (nowUtc ?? DateTime.now().toUtc())
        .add(const Duration(hours: 5, minutes: 30));
    final mins = ist.hour * 60 + ist.minute;
    return mins >= (15 * 60 + 10);
  }

  Future<void> initialize() async {
    await initAppState();
  }

  Future<void> initAppState() async {
    try {
      riskConfig = await ForeverDatabase.instance.loadPersistedRiskConfig();
      await _reloadSavedRecords();
      await AiRecalibrationEngine.instance.initialize();
      final loadedMl = await SadhuMlEngine.instance.loadModelFromDisk();
    await BehavioralGuardrailsEngine.instance.loadConfig();
    await SignalSoundAlertEngine.instance.loadConfig();
    await KronosMiniEngine.instance.hydrateFromDbOnStartup();
    unawaited(PatternScorecardEngine.instance.refreshCachedSummary());
    await AutoQuantLifecycleEngine.instance.onAppStartup();
    await UnusualOptionFlowEngine.instance.hydrateFromDbOnStartup();
    await ManualLiveExecutionGuard.instance.hydrateFromDb();
    unawaited(KronosMiniEngine.instance.catchUpSpotGapAndRefresh(selectedIndex));
      if (loadedMl) {
        sadhuMlReport = SadhuMlEngine.instance.lastReport;
      }
    } catch (_err, _st) { AppErrorLogger.record('app_state', _err, _st); 
      riskConfig = const RiskConfig();
    }

    MarketDataEngine.instance.activeStreamingIndex = selectedIndex;
    MarketDataEngine.instance.onDataUpdated = () {
      _onMarketTick();
    };

    unawaited(MarketDataEngine.instance.initializeAndStart());
    unawaited(refreshAllIntelligenceLayers(force: true));

    _supervisorTimer?.cancel();
    _supervisorTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _onMarketTick();
    });

    _intelTimer?.cancel();
    _intelTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      unawaited(refreshAllIntelligenceLayers());
    });

    notifyListeners();
  }

  Future<void> refreshAllIntelligenceLayers({bool force = false}) async {
    final engine = MarketDataEngine.instance;
    final needMaster = !InstrumentMasterService.instance.isLoaded ||
        (engine.availableExpiries[selectedIndex]?.isEmpty ?? true);
    if (needMaster) {
      final ok = await InstrumentMasterService.instance.loadOrRefreshMaster();
      if (ok) {
        for (final idx in UnderlyingIndex.values) {
          final exps = InstrumentMasterService.instance.getExpiriesForIndex(idx);
          engine.availableExpiries[idx] = exps;
          if (exps.isNotEmpty && (engine.selectedExpiry[idx] ?? '').isEmpty) {
            engine.selectedExpiry[idx] = exps.first;
          }
        }
        unawaited(engine.fetchOptionChainSnapshot(selectedIndex));
      }
    }
    await Future.wait([
      MacroDataEngine.instance.refresh(force: force),
      NewsWireEngine.instance.refresh(force: force),
      ParticipantOiEngine.instance.refreshLatest(force: force),
      FlowDataEngine.instance.refreshSectoralFlow(),
      ConstituentFlowEngine.instance.refreshForIndex(selectedIndex, force: force),
    ]);
    notifyListeners();
  }

  Future<void> refreshMacroNow() async {
    await MacroDataEngine.instance.refresh(force: true);
    notifyListeners();
  }

  Future<void> refreshParticipantOiNow() async {
    await ParticipantOiEngine.instance.refreshLatest(force: true);
    notifyListeners();
  }

  Future<void> refreshNewsNow() async {
    await NewsWireEngine.instance.refresh(force: true);
    notifyListeners();
  }

  void _onMarketTick() {
    if (_runtimePaused || _disposed) return;
    _updateOpenPositionsLtp();
    final changed = _syncSlices();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final hasOpenPos = openPositions.any((p) => p.isOpen);
    final engineLive =
        MarketDataEngine.instance.dataHealth != DataHealthStatus.disconnected;
    if (AngelSmartApiEngine.instance.isConfigured &&
        AngelSmartApiEngine.instance.needsProactiveRenewal()) {
      unawaited(AngelSmartApiEngine.instance.checkAndRenewSessionIfNeeded());
    }
    if (changed || hasOpenPos || (engineLive && nowMs - _lastSignalEvalMs >= 5000)) {
      _lastSignalEvalMs = nowMs;
      unawaited(_runExitManagerAndSignalEval());
    }
  }

  /// C4 Fix: Strict single-flight lock prevents overlapping timer/tick exit races
  Future<void> _runExitManagerAndSignalEval() async {
    if (_evalExitLock) return;
    _evalExitLock = true;
    try {
      final engine = MarketDataEngine.instance;
      final quoteMap = <String, StrikeRowSnapshot>{};
      for (final idx in UnderlyingIndex.values) {
        for (final r in (engine.optionChainRows[idx] ?? const [])) {
          if (r.ceSecurityId.isNotEmpty) quoteMap[r.ceSecurityId] = r;
          if (r.peSecurityId.isNotEmpty) quoteMap[r.peSecurityId] = r;
        }
      }

      final activeOpens = openPositions.where((p) => p.isOpen).toList();
      if (activeOpens.isNotEmpty) {
        final exits = await ExitManager.instance.evaluateAndExecuteExits(
          openPositions: activeOpens,
          quoteBySecurityId: quoteMap,
        );
        if (exits.isNotEmpty) {
          await _reloadSavedRecords();
        }
      }

      await _evaluateCurrentIndexSignal();
      final changed = _syncSlices();
      if (changed && !_disposed) super.notifyListeners();
    } finally {
      _evalExitLock = false;
    }
  }

  Future<void> _reloadSavedRecords() async {
    try {
      orders = await ForeverDatabase.instance.getRecentOrders();
      openPositions = await ForeverDatabase.instance.getAllPositions();
      auditLogs = await ForeverDatabase.instance.getAuditLogs();
      todayNetRealizedPnlIst =
          await ForeverDatabase.instance.computeTodayNetRealizedPnlIst();
    } catch (_err, _st) { AppErrorLogger.record('app_state', _err, _st); }
  }

  void setSelectedUnderlying(UnderlyingIndex index) {
    selectedIndex = index;
    MarketDataEngine.instance.switchActiveIndex(index);
    unawaited(ConstituentFlowEngine.instance.refreshForIndex(index));
    final sp = MarketDataEngine.instance.spotPrices[index] ?? 0.0;
    if (sp > 0) {
      unawaited(MinorIntelEngine.instance.refreshFuturesBasis(index, sp));
    }
    unawaited(_evaluateCurrentIndexSignal());
    notifyListeners();
  }

  bool toggleTradingMode(bool enableLive) {
    if (enableLive && !ExecutionEngine.liveTradingUnlocked) {
      tradingMode = TradingMode.paper;
      notifyListeners();
      return false;
    }
    tradingMode = enableLive ? TradingMode.live : TradingMode.paper;
    ForeverDatabase.instance.logAuditEvent(
      category: 'MODE_CHANGE',
      message: 'Sadhu AI trading mode set to ${tradingMode.label}',
    );
    notifyListeners();
    return true;
  }

  void updateRiskConfig(RiskConfig nextConfig) {
    riskConfig = nextConfig;
    ForeverDatabase.instance.savePersistedRiskConfig(nextConfig);
    unawaited(_evaluateCurrentIndexSignal());
    notifyListeners();
  }

  Future<void> activateKillSwitch({bool flattenAll = false}) async {
    updateRiskConfig(riskConfig.copyWith(killSwitchActive: true));
    await ForeverDatabase.instance.logAuditEvent(
      category: 'KILL_SWITCH',
      message: 'Sadhu AI Kill switch ACTIVATED (flattenAll=$flattenAll)',
    );
    if (flattenAll) {
      for (final p in openPositions.where((e) => e.isOpen).toList()) {
        await closePosition(p.positionId, reason: 'KILL_SWITCH_FLATTEN');
      }
    }
  }

  Future<void> _evaluateCurrentIndexSignal() async {
    final engine = MarketDataEngine.instance;
    final rows = engine.optionChainRows[selectedIndex] ?? const [];
    final exp = engine.selectedExpiry[selectedIndex] ?? '';
    final spot = engine.spotPrices[selectedIndex] ?? 0.0;
    final spotBars = await ForeverDatabase.instance.getRecentBars(
      indexName: selectedIndex.label,
      optionType: 'SPOT',
      limit: 60,
    );

    // Step 9: Refresh Monthly Expiry Institutional Position Tracker (Chain + Futures + NSE Cycle)
    unawaited(MonthlyInstitutionalTrackerEngine.instance.refreshForIndex(
      index: selectedIndex,
      spot: spot,
    ));

    // Step 8+12: Dedicated pure-SPOT 250-bar feed + throttled gap catch-up for Kronos 1m & 5m
    final _pureSpotBars = await ForeverDatabase.instance.getRecentBars(
      indexName: selectedIndex.label,
      optionType: 'SPOT',
      limit: 250,
    );
    unawaited(KronosMiniEngine.instance.processClosedSpotBars(
      index: selectedIndex,
      recentSpotBars: _pureSpotBars.isNotEmpty ? _pureSpotBars : spotBars,
      chainRows: rows,
    ));
    unawaited(KronosMiniEngine.instance.catchUpSpotGapAndRefresh(selectedIndex));
    // Step 15: Live Quant Edge (Put-Call Parity, OTM IV Skew, Gamma vs Theta RV/IV)
    QuantEdgeAnalyticsEngine.instance.evaluateAndStore(
      index: selectedIndex,
      spot: spot,
      expiryIso: MarketDataEngine.instance.selectedExpiry[selectedIndex] ?? '',
      chainRows: rows,
      spotBars: _pureSpotBars.isNotEmpty ? _pureSpotBars : spotBars,
    );
    // Step 16: Live Microstructure & Vol Surface (Kyle Lambda, GARCH, Local VIX, Term Structure, OU, Pair Z)
    MicrostructureVolEngine.instance.evaluateAndStore(
      index: selectedIndex,
      spot: spot,
      weeklyExpiryIso: MarketDataEngine.instance.selectedExpiry[selectedIndex] ?? '',
      chainRows: rows,
      spotBars: _pureSpotBars.isNotEmpty ? _pureSpotBars : spotBars,
    );
    // Step 17: Log & score Spot Candle Anomalies, Pre-Spike Ignitions & Inst Footprints (5m/15m vs Baseline)
    unawaited(PatternScorecardEngine.instance.processLiveAndScore(
      index: selectedIndex,
      spotBars: _pureSpotBars.isNotEmpty ? _pureSpotBars : spotBars,
    ));
    // Step 18: Autonomous Expiry Purge, Smart Auto-Fetch, Pre-Spike SQLite Sync & All-Engine Self-Recalibration
    unawaited(AutoQuantLifecycleEngine.instance.onLiveMarketTick(
      index: selectedIndex,
      spot: spot,
      expiryIso: MarketDataEngine.instance.selectedExpiry[selectedIndex] ?? '',
      trainSadhuMlCallback: trainSadhuMlFromRealBars,
    ));
    // Step 19: India OPRA-Style Live Unusual Option Flow Tape (@ASK/@BID + ₹ Burst + Live OI + Sweeps)
    UnusualOptionFlowEngine.instance.processChainSnapshot(
      index: selectedIndex,
      spot: spot,
      expiryIso: MarketDataEngine.instance.selectedExpiry[selectedIndex] ?? '',
      chainRows: rows,
      bidGetter: (r, isCall) => isCall ? r.ceBid : r.peBid,
      askGetter: (r, isCall) => isCall ? r.ceAsk : r.peAsk,
    );


    // Detect unusual last closed spot candle (Absorption / Exhaustion / Liquidity Sweep)
    spotAnomalies[selectedIndex] = SpotCandleAnomalyEngine.analyze(
      indexLabel: selectedIndex.label,
      spotBars: spotBars,
    );

    // Real per-index measured market regime
    measuredRegimes[selectedIndex] = RegimeEngine.evaluate(
      indexLabel: selectedIndex.label,
      spotBars: spotBars,
      liveSpot: spot > 0 ? spot : null,
      indiaVix: FlowDataEngine.instance.indiaVix,
    );

    // Layer 1 (Minor) Real-Time Drivers: Futures Basis, Heavyweight Points, 0-DTE Straddle/Gamma & ORB
    if (spot > 0) {
      unawaited(
          MinorIntelEngine.instance.refreshFuturesBasis(selectedIndex, spot));
    }
    final constSnap =
        ConstituentFlowEngine.instance.getSnapshot(selectedIndex);
    contributions[selectedIndex] = MinorIntelEngine.computeHeavyweightPoints(
      index: selectedIndex,
      spot: spot,
      constituents: constSnap,
    );
    final _sg = MinorIntelEngine.instance.evaluateStraddleAndGamma(
      index: selectedIndex,
      expiryIso: exp,
      spot: spot,
      rows: rows,
    );
    straddleGammas[selectedIndex] = _sg;
    if (_sg != null && _sg.atmStraddlePrice > 0) {
      final _hist = straddleSeriesMap.putIfAbsent(selectedIndex, () => []);
      if (_hist.isEmpty || (_hist.last - _sg.atmStraddlePrice).abs() > 0.25) {
        _hist.add(_sg.atmStraddlePrice);
        if (_hist.length > 60) _hist.removeAt(0);
      }
    }
    final breadthUpPct = (constSnap != null && constSnap.items.isNotEmpty)
        ? (constSnap.inflows.length / constSnap.items.length) * 100.0
        : null;
    orbLevelsMap[selectedIndex] = MinorIntelEngine.evaluateOrbAndLevels(
      spotBars: spotBars,
      liveSpot: spot,
      breadthUpPct: breadthUpPct,
    );

    // Step 5: Persist daily ATM IV (throttled every 5m) & evaluate IVP/MaxPain/Short-Covering
    final ivHist = await ForeverDatabase.instance.loadRecentDailyIvHistory(
      indexName: selectedIndex.label,
      limitDays: 90,
    );
    dailyIvHistoryMap[selectedIndex] = ivHist;
    final nowEvalMs = DateTime.now().millisecondsSinceEpoch;
    double spotMomForEdge = 0.0;
    if (spotBars.length >= 2 && spotBars.first.close > 0 && spot > 0) {
      spotMomForEdge = (spot - spotBars.first.close) / spotBars.first.close;
    }
    final edgeSnap = BuyerEdgeFiltersEngine.evaluateAll(
      indexLabel: selectedIndex.label,
      expiryIso: exp,
      spot: spot,
      chainRows: rows,
      signedSpotMom: spotMomForEdge,
      historicalDailyIvs: ivHist,
      lookbackMinutes: StrategySettingsEngine.instance.current.lookbackMinutes,
      nowMs: nowEvalMs,
    );
    buyerEdgeMap[selectedIndex] = edgeSnap;
    final prevPersist = _lastIvPersistMs[selectedIndex] ?? 0;
    if (edgeSnap.ivReport.currentAtmIvPct > 0 &&
        (nowEvalMs - prevPersist) >= 300000) {
      _lastIvPersistMs[selectedIndex] = nowEvalMs;
      unawaited(ForeverDatabase.instance.upsertDailyIvSnapshot(
        indexName: selectedIndex.label,
        istDate: BehavioralGuardrailsEngine.istDayKey(nowEvalMs),
        atmIvPct: edgeSnap.ivReport.currentAtmIvPct,
        indiaVix: FlowDataEngine.instance.indiaVix ?? 0.0,
        updatedAtMs: nowEvalMs,
      ));
    }

    currentSignal = MtfStrategyEngine.evaluateEntry(
      index: selectedIndex,
      expiry: exp,
      spot: spot,
      dataHealth: engine.dataHealth,
      chainRows: rows,
      recentSpotBars: spotBars,
      availableCapital: engine.availableTradingCapital,
      riskConfig: riskConfig,
      openPositionsCount: openPositions.where((p) => p.isOpen).length,
      todayNetRealizedPnlIst: todayNetRealizedPnlIst,
      openPositionsRiskInr: openPositionsRiskInr,
      spotQuoteTimestampMs: engine.latestSpotQuoteTimestampMs(selectedIndex),
      optionQuoteTimestampMs: engine.latestOptionQuoteTimestampMs(selectedIndex),
      availableExpiries: engine.availableExpiries[selectedIndex] ?? const [],
      enforceBehavioralGuardrails: true,
      enforceBuyerEdgeFilters: true,
      historicalDailyIvs: ivHist,
    );

    // Step 7: Fire Silent-Bypass Custom MP3 Alerts (anti-spam deduplicated)
    if (currentSignal != null) {
      unawaited(SignalSoundAlertEngine.instance.triggerForSignal(currentSignal!));
    }
    final _anom = spotAnomalies[selectedIndex];
    if (_anom != null && _anom.isUnusual) {
      unawaited(SignalSoundAlertEngine.instance.triggerForSpotAnomaly(_anom));
    }
  }

  void _updateOpenPositionsLtp() {
    final engine = MarketDataEngine.instance;
    for (int i = 0; i < openPositions.length; i++) {
      final p = openPositions[i];
      if (!p.isOpen) continue;
      for (final idx in UnderlyingIndex.values) {
        if (idx.label != p.indexName) continue;
        for (final r in (engine.optionChainRows[idx] ?? const [])) {
          if (r.ceSecurityId == p.securityId ||
              r.peSecurityId == p.securityId) {
            final liveLtp =
                p.optionType.toUpperCase() == 'CE' ? r.ceLtp : r.peLtp;
            if (liveLtp > 0 && liveLtp != p.currentLtp) {
              openPositions[i] = p.copyWith(currentLtp: liveLtp);
            }
          }
        }
      }
    }
  }

  Future<ExecutionResult?> executeActiveSignal() async {
    if (_isExecutingOrder) return null;
    if (isAtOrPastEntryCutoffIst()) {
      await ForeverDatabase.instance.logAuditEvent(
        category: 'ENTRY_CUTOFF_BLOCKED',
        message:
            'Blocked entry after 15:10 IST cut-off (before 15:15 forced square-off).',
      );
      return null;
    }

    _isExecutingOrder = true;
    try {
      await _reloadSavedRecords();
      await _evaluateCurrentIndexSignal();

      final sig = currentSignal;
      if (sig == null || !sig.riskWithinLimits || !sig.strategyPassed) {
        notifyListeners();
        return null;
      }

      double? bid;
      double? ask;
      int? askQty;
      int quoteAgeMs = 999999;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final rows = MarketDataEngine.instance.optionChainRows[sig.index] ?? const [];
      for (final r in rows) {
        if (r.ceSecurityId == sig.securityId) {
          bid = r.ceBid;
          ask = r.ceAsk;
          askQty = r.ceAskQty;
          quoteAgeMs = (nowMs - r.receivedAtMs).abs();
          break;
        } else if (r.peSecurityId == sig.securityId) {
          bid = r.peBid;
          ask = r.peAsk;
          askQty = r.peAskQty;
          quoteAgeMs = (nowMs - r.receivedAtMs).abs();
          break;
        }
      }

      if (quoteAgeMs > MarketDataEngine.staleQuoteThresholdMs) {
        await ForeverDatabase.instance.logAuditEvent(
          category: 'STALE_CONTRACT_BLOCKED',
          message:
              'Blocked ${sig.tradingSymbol}: contract quote age ${quoteAgeMs}ms > 5000ms.',
        );
        return null;
      }

      final minuteBucket = nowMs ~/ 60000;
      final detCorrId =
          'SADHU_${sig.securityId}_${sig.strike}_${sig.action.name}_$minuteBucket';

      final res = await ExecutionEngine.instance.executeEntry(
        signal: sig,
        mode: tradingMode,
        bestBid: bid,
        bestAsk: ask,
        topBookAskQty: askQty,
        correlationIdOverride: detCorrId,
      );
      await _reloadSavedRecords();
      notifyListeners();
      return res;
    } finally {
      _isExecutingOrder = false;
    }
  }

  Future<void> closePosition(String positionId,
      {String reason = 'MANUAL_SQUARE_OFF'}) async {
    final idx = openPositions.indexWhere((p) => p.positionId == positionId);
    if (idx == -1) return;
    final p = openPositions[idx];
    if (!p.isOpen) return;

    double? bid;
    double? ask;
    double liveLtp = p.currentLtp > 0 ? p.currentLtp : p.avgEntryPrice;
    for (final u in UnderlyingIndex.values) {
      if (u.label != p.indexName) continue;
      for (final r in (MarketDataEngine.instance.optionChainRows[u] ?? const [])) {
        if (r.ceSecurityId == p.securityId) {
          liveLtp = r.ceLtp > 0 ? r.ceLtp : liveLtp;
          bid = r.ceBid;
          ask = r.ceAsk;
          break;
        } else if (r.peSecurityId == p.securityId) {
          liveLtp = r.peLtp > 0 ? r.peLtp : liveLtp;
          bid = r.peBid;
          ask = r.peAsk;
          break;
        }
      }
    }

    await ExecutionEngine.instance.executeExit(
      position: p,
      currentLtp: liveLtp,
      bestBid: bid,
      bestAsk: ask,
      exitReason: reason,
    );
    await _reloadSavedRecords();
    notifyListeners();
  }

  Future<SadhuMlTrainingReport> trainSadhuMlFromRealBars() async {
    final raw = await ForeverDatabase.instance.getRecentBars(
      indexName: selectedIndex.label,
      limit: 25000,
    );
    final byContract = <String, List<OneMinEnrichedBar>>{};
    for (final b in raw) {
      if (b.optionType.toUpperCase() == 'SPOT') continue;
      byContract.putIfAbsent(b.contractId, () => []).add(b);
    }

    final samples = <({int ts, List<double> feat, int label})>[];
    const horizon = 5;

    for (final list in byContract.values) {
      list.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
      if (list.length < 10) continue;

      for (int i = 3; i + horizon < list.length; i += horizon) {
        final cur = list[i];
        final prev = list[i - 3];
        if (cur.close <= 0 ||
            prev.close <= 0 ||
            prev.underlyingSpot <= 0) {
          continue;
        }

        final optRet = (cur.close - prev.close) / prev.close;
        final spotRet =
            (cur.underlyingSpot - prev.underlyingSpot) / prev.underlyingSpot;
        final obi = cur.orderBookImbalance ?? 0.0;
        final oiChgRatio =
            (cur.oiChange15m ?? 0) / math.max(1, cur.absoluteOi).toDouble();
        final ivNorm = (cur.iv ?? 15.0) / 100.0;
        final absDelta = cur.delta.abs();
        final spreadNorm = (cur.spreadPct ?? 0.30) / 100.0;

        final targetPx = cur.close * 1.06;
        final stopPx = cur.close * 0.96;
        int label = 0;
        for (int k = 1; k <= horizon; k++) {
          final fut = list[i + k];
          if (fut.low <= stopPx) {
            label = 0;
            break;
          }
          if (fut.high >= targetPx) {
            label = 1;
            break;
          }
        }

        final optGeom = OptionCandleGeometryEngine.analyzeEnrichedAt(list, i);
        samples.add((
          ts: cur.timestampMs,
          feat: [
            optRet,
            spotRet,
            obi,
            oiChgRatio,
            ivNorm,
            absDelta,
            spreadNorm,
            optGeom.bodyShare,
            optGeom.upperWickShare,
            optGeom.lowerWickShare,
            optGeom.seq3BuyerScore,
          ],
          label: label,
        ));
      }
    }

    // Strict chronological ordering across all contracts before purged train/cal/OOS split
    samples.sort((a, b) => a.ts.compareTo(b.ts));
    final features = samples.map((s) => s.feat).toList();
    final labels = samples.map((s) => s.label).toList();

    sadhuMlReport = SadhuMlEngine.instance.trainOnRealDataset(
      features: features,
      labels: labels,
    );
    if (sadhuMlReport.trained) {
      await SadhuMlEngine.instance.saveModelToDisk();
      await AutoQuantLifecycleEngine.instance.runPostMlOptionCleanup(selectedIndex);
    }
    notifyListeners();
    return sadhuMlReport;
  }

  Future<void> runBacktestForSelectedIndex() async {
    latestBacktest = await BacktestEngine.runBacktest(
      index: selectedIndex,
      riskConfig: riskConfig,
      availableCapital: MarketDataEngine.instance.availableTradingCapital,
    );
    notifyListeners();
  }

  TypedFeedHealthState _buildFeedHealthState() {
    final engine = MarketDataEngine.instance;
    final angelErr = AngelSmartApiEngine.instance.lastError.trim();
    final ageSec = engine.lastSyncTimestampMs > 0 ? engine.dataDelaySec.round() : 0;
    if (engine.dataHealth == DataHealthStatus.live) {
      if (!engine.isIndexQuoteFresh(selectedIndex)) {
        final staleAge = engine.maxQuoteAgeSec(selectedIndex);
        return TypedFeedHealthState(
          level: FeedHealthLevel.delayed,
          ageSec: staleAge,
          reason: 'STALE DATA (${staleAge}s) — signals blocked',
        );
      }
      return TypedFeedHealthState(
        level: FeedHealthLevel.live,
        ageSec: 0,
        reason: engine.connectionStatusText,
      );
    }
    if (engine.dataHealth == DataHealthStatus.delayed) {
      return TypedFeedHealthState(
        level: FeedHealthLevel.delayed,
        ageSec: ageSec,
        reason: angelErr.isNotEmpty ? angelErr : engine.connectionStatusText,
      );
    }
    return TypedFeedHealthState(
      level: FeedHealthLevel.failed,
      ageSec: ageSec,
      reason: angelErr.isNotEmpty ? angelErr : engine.connectionStatusText,
      lastErrorSource: AppErrorLogger.lastErrorNotifier.value?.source ?? '',
    );
  }

  bool _syncSlices({bool forceSettings = false}) {
    if (_disposed) return false;
    final engine = MarketDataEngine.instance;
    bool anyChanged = false;

    // 1. Typed feed health chip (only notifies DataHealthChip when changed)
    final nextHealth = _buildFeedHealthState();
    if (feedHealthNotifier.value != nextHealth) {
      feedHealthNotifier.value = nextHealth;
    }

    final angel = AngelSmartApiEngine.instance;
    final deadMsg = angel.feedDeadAlertActive
        ? (angel.feedDeadReason.isNotEmpty
            ? angel.feedDeadReason
            : 'FEED DEAD: Angel SmartAPI renewal failed')
        : '';
    if (feedDeadAlertNotifier.value != deadMsg) {
      feedDeadAlertNotifier.value = deadMsg;
      if (deadMsg.isNotEmpty && deadMsg != _lastLoggedFeedDeadReason) {
        _lastLoggedFeedDeadReason = deadMsg;
        unawaited(ForeverDatabase.instance.logAuditEvent(
          category: 'FEED_DEAD',
          message: deadMsg,
        ));
      }
    }

    // 2. Quotes slice
    final qBuf = StringBuffer()
      ..write(selectedIndex.index)
      ..write('|')
      ..write(engine.dataHealth.index)
      ..write('|')
      ..write(engine.connectionStatusText)
      ..write('|')
      ..write((engine.availableTradingCapital ?? 0.0).toStringAsFixed(1));
    for (final u in UnderlyingIndex.values) {
      qBuf
        ..write('|')
        ..write((engine.spotPrices[u] ?? 0.0).toStringAsFixed(2))
        ..write(':')
        ..write((engine.spotChangePct[u] ?? 0.0).toStringAsFixed(2))
        ..write(':')
        ..write(engine.selectedExpiry[u] ?? '');
    }
    final qFp = qBuf.toString();
    final qChanged = qFp != _lastQuotesFp;
    if (qChanged) {
      _lastQuotesFp = qFp;
      quotesVersion.value++;
      anyChanged = true;
    }

    // 3. Option Chain slice (active index)
    final rows = engine.optionChainRows[selectedIndex] ?? const [];
    double ceSum = 0;
    double peSum = 0;
    int oiSum = 0;
    for (final r in rows) {
      ceSum += r.ceLtp;
      peSum += r.peLtp;
      oiSum += r.ceOi + r.peOi + r.ceBidQty + r.peAskQty;
    }
    final cFp = '${selectedIndex.index}|${engine.selectedExpiry[selectedIndex] ?? ""}|${rows.length}|${ceSum.toStringAsFixed(2)}|${peSum.toStringAsFixed(2)}|$oiSum';
    final cChanged = cFp != _lastChainFp;
    if (cChanged) {
      _lastChainFp = cFp;
      chainVersion.value++;
      anyChanged = true;
    }

    // 4. Signals & Regime slice
    final sig = currentSignal;
    final reg = activeRegime;
    final sFp = '${selectedIndex.index}|${sig?.action.index ?? -1}|${sig?.strike ?? 0}|${(sig?.entryPremium ?? 0).toStringAsFixed(2)}|${(sig?.confidencePct ?? 0).toStringAsFixed(1)}|${sig?.riskNote ?? ""}|${reg.regimeLabel}|${reg.bullProb.toStringAsFixed(2)}|${reg.bearProb.toStringAsFixed(2)}';
    if (sFp != _lastSignalsFp) {
      _lastSignalsFp = sFp;
      signalsVersion.value++;
      anyChanged = true;
    }

    // 5. Positions & Orders slice
    final openCount = openPositions.where((p) => p.isOpen).length;
    final pFp = '${orders.length}|${openPositions.length}|$openCount|${todayNetRealizedPnlIst.toStringAsFixed(2)}|${auditLogs.length}';
    if (pFp != _lastPositionsFp || (openCount > 0 && (qChanged || cChanged))) {
      _lastPositionsFp = pFp;
      positionsVersion.value++;
      anyChanged = true;
    }

    // 6. Intelligence layers slice (Macro, FII/DII, News, Minor Pulse)
    final iFp = '${macroSnapshot.fetchedAtMs}|${participantOi.tradingDateLabel}|${newsLastFetchedMs}|${newsItems.length}|${activeFuturesBasis?.futuresLtp.toStringAsFixed(1) ?? ""}|${activeStraddleGamma?.atmStraddlePrice.toStringAsFixed(1) ?? ""}|${activeOrbLevels.stateLabel}';
    if (iFp != _lastIntelFp) {
      _lastIntelFp = iFp;
      intelVersion.value++;
      anyChanged = true;
    }

    // 7. Settings / Models / Backtest slice
    final setFp = '${tradingMode.index}|${selectedIndex.index}|$isBusy|${identityHashCode(riskConfig)}|${sadhuMlReport.trained}|${identityHashCode(latestBacktest)}|${auditLogs.length}';
    if (forceSettings || setFp != _lastSettingsFp) {
      _lastSettingsFp = setFp;
      settingsVersion.value++;
      anyChanged = true;
    }

    return anyChanged;
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    _syncSlices(forceSettings: true);
    super.notifyListeners();
  }

  Future<void> retryBrokerSessionNow() async {
    final ok = await AngelSmartApiEngine.instance.ensureSession(forceLogin: true);
    if (ok) {
      await MarketDataEngine.instance.reconnectAngelWebSocketAfterRenewal();
    }
    _syncSlices(forceSettings: true);
  }

  void pauseRuntime() {
    _runtimePaused = true;
    _supervisorTimer?.cancel();
    _supervisorTimer = null;
    _intelTimer?.cancel();
    _intelTimer = null;
  }

  void resumeRuntime() {
    if (AngelSmartApiEngine.instance.isConfigured) {
      unawaited(AngelSmartApiEngine.instance.checkAndRenewSessionIfNeeded());
    }
    if (_disposed) return;
    _runtimePaused = false;
    _supervisorTimer?.cancel();
    _supervisorTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _onMarketTick();
    });
    _intelTimer?.cancel();
    _intelTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      unawaited(refreshAllIntelligenceLayers());
    });
    _syncSlices();
  }

  @override
  void dispose() {
    _disposed = true;
    pauseRuntime();
    MarketDataEngine.instance.onDataUpdated = null;
    quotesVersion.dispose();
    chainVersion.dispose();
    signalsVersion.dispose();
    positionsVersion.dispose();
    settingsVersion.dispose();
    intelVersion.dispose();
    feedHealthNotifier.dispose();
    feedDeadAlertNotifier.dispose();
    super.dispose();
  }
}
