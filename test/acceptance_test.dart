import 'package:ai_options_pro/data/forever_db.dart';
import 'package:ai_options_pro/data/market_data_engine.dart';
import 'package:ai_options_pro/core/app_error_logger.dart';
import 'package:ai_options_pro/engine/reopen_gap_catchup_engine.dart';
import 'package:flutter/material.dart';
import 'package:ai_options_pro/ui/theme/quant_theme.dart';
import 'package:ai_options_pro/ui/widgets/neon_terminal_widgets.dart';
import 'package:ai_options_pro/engine/manual_live_execution_guard.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_options_pro/core/models.dart';
import 'package:ai_options_pro/core/totp_auth.dart';
import 'package:ai_options_pro/data/angel_smartapi_engine.dart';
import 'package:ai_options_pro/data/angel_ws_streamer.dart';
import 'package:ai_options_pro/data/constituent_flow_engine.dart';
import 'package:ai_options_pro/data/news_wire_engine.dart';
import 'package:ai_options_pro/data/participant_oi_engine.dart';
import 'package:ai_options_pro/data/instrument_master_service.dart';
import 'package:ai_options_pro/data/option_chain_recorder.dart';
import 'package:ai_options_pro/engine/buyer_strike_expiry_engine.dart';
import 'package:ai_options_pro/engine/live_trade_bracket_manager.dart';
import 'package:ai_options_pro/engine/option_vwap_ema_engine.dart';
import 'package:ai_options_pro/engine/kronos_mini_engine.dart';
import 'package:ai_options_pro/engine/ml_calibration_store.dart';
import 'package:ai_options_pro/engine/vault_backup_service.dart';
import 'package:ai_options_pro/engine/broker_execution_safety.dart';
import 'package:ai_options_pro/engine/spot_candle_anomaly_engine.dart';
import 'package:ai_options_pro/engine/behavioral_guardrails_engine.dart';
import 'package:ai_options_pro/engine/buyer_edge_filters_engine.dart';
import 'package:ai_options_pro/data/expiry_historical_backfill_engine.dart';
import 'package:ai_options_pro/engine/signal_sound_alert_engine.dart';
import 'package:ai_options_pro/engine/pre_spike_institutional_engine.dart';
import 'package:ai_options_pro/engine/monthly_institutional_tracker.dart';
import 'dart:math' as math;
import 'package:ai_options_pro/engine/mtf_sr_zones_engine.dart';
import 'package:ai_options_pro/engine/microstructure_vol_engine.dart';
import 'package:ai_options_pro/engine/auto_quant_lifecycle_engine.dart';
import 'package:ai_options_pro/engine/spot_candle_sanitizer.dart';
import 'package:ai_options_pro/engine/unusual_option_flow_engine.dart';
import 'package:ai_options_pro/engine/option_candle_geometry_engine.dart';
import 'package:ai_options_pro/engine/pattern_scorecard_engine.dart';
import 'package:ai_options_pro/engine/quant_edge_analytics_engine.dart';
import 'package:ai_options_pro/engine/williams_fractal_engine.dart';
import 'package:ai_options_pro/ui/widgets/index_spot_chart_sheet.dart';
import 'package:ai_options_pro/ui/widgets/option_premium_chart.dart';
import 'package:ai_options_pro/ui/widgets/pre_spike_institutional_card.dart';
import 'package:ai_options_pro/engine/risk_engine.dart';
import 'package:ai_options_pro/engine/statutory_cost_service.dart';
import 'package:ai_options_pro/engine/backtest_engine.dart';
import 'package:ai_options_pro/engine/execution_engine.dart';
import 'package:ai_options_pro/engine/exit_manager.dart';
import 'package:ai_options_pro/engine/iv_grid_engine.dart';
import 'package:ai_options_pro/engine/journal_coach_engine.dart';
import 'package:ai_options_pro/engine/ledger_reconciler.dart';
import 'package:ai_options_pro/engine/math_greeks.dart';
import 'package:ai_options_pro/engine/microstructure_engine.dart';
import 'package:ai_options_pro/engine/minor_intel_engine.dart';
import 'package:ai_options_pro/engine/monte_carlo_engine.dart';
import 'package:ai_options_pro/engine/mtf_strategy_engine.dart';
import 'package:ai_options_pro/engine/quantstats_engine.dart';
import 'package:ai_options_pro/engine/regime_engine.dart';
import 'package:ai_options_pro/engine/sadhu_ml_engine.dart';
import 'package:ai_options_pro/engine/trendline_engine.dart';
import 'package:ai_options_pro/state/app_state.dart';

String _makeTestJwt(int expEpochSec) {
  final h = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
  final p = base64Url.encode(utf8.encode('{"exp":$expEpochSec}'));
  return '$h.$p.sig';
}

void main() {
  test('Phase1_C1_C2_C3: Per-contract 2-option backtest is isolated & reproducible', () {
    final baseMs = DateTime.utc(2026, 11, 20, 4, 30).millisecondsSinceEpoch;
    final bars = <OneMinEnrichedBar>[];

    for (int i = 0; i < 10; i++) {
      final ts = baseMs + i * 60000;
      final spot = 24000.0 + i * 25.0;
      bars.add(OneMinEnrichedBar(
        timestampMs: ts,
        contractId: 'SPOT_NIFTY',
        indexName: 'NIFTY 50',
        expiry: '2026-11-26',
        strike: 0,
        optionType: 'SPOT',
        strikeOffset: 0,
        underlyingSpot: spot,
        open: spot - 5,
        high: spot + 8,
        low: spot - 8,
        close: spot,
        intervalVolume: 0,
        absoluteOi: 0,
        delta: 1.0,
        gamma: 0,
        theta: 0,
        vega: 0,
      ));

      final cePx = 100.0 + i * 6.0;
      bars.add(OneMinEnrichedBar(
        timestampMs: ts,
        contractId: 'CE_24000',
        indexName: 'NIFTY 50',
        expiry: '2026-11-26',
        strike: 24000,
        optionType: 'CE',
        strikeOffset: 0,
        underlyingSpot: spot,
        open: cePx,
        high: cePx + 18.0,
        low: cePx - 1.0,
        close: cePx + 5.0,
        intervalVolume: 50000,
        absoluteOi: 100000,
        oiChange15m: -50000,
        iv: 15.0,
        delta: 0.52,
        gamma: 0.001,
        theta: -12.0,
        vega: 9.0,
        spreadPct: 0.20,
      ));

      final pePx = (80.0 - i * 7.0).clamp(5.0, 200.0).toDouble();
      bars.add(OneMinEnrichedBar(
        timestampMs: ts,
        contractId: 'PE_24000',
        indexName: 'NIFTY 50',
        expiry: '2026-11-26',
        strike: 24000,
        optionType: 'PE',
        strikeOffset: 0,
        underlyingSpot: spot,
        open: pePx,
        high: pePx + 1.0,
        low: pePx - 4.0,
        close: pePx,
        intervalVolume: 50000,
        absoluteOi: 160000,
        oiChange15m: 90000,
        iv: 15.0,
        delta: -0.48,
        gamma: 0.001,
        theta: -12.0,
        vega: 9.0,
        spreadPct: 0.20,
      ));
    }

    final r1 = BacktestEngine.runRealisticBacktest(
      index: UnderlyingIndex.nifty50,
      bars: bars,
      riskConfig: const RiskConfig(),
      startingCapital: 500000.0,
      lotSize: 65,
      outOfSampleOnly: false,
    );
    final r2 = BacktestEngine.runRealisticBacktest(
      index: UnderlyingIndex.nifty50,
      bars: bars,
      riskConfig: const RiskConfig(),
      startingCapital: 500000.0,
      lotSize: 65,
      outOfSampleOnly: false,
    );

    expect(r1.totalTrades, greaterThan(0));
    expect(r1.totalTrades, r2.totalTrades);
    expect(r1.netPnl, closeTo(r2.netPnl, 1e-6));
    for (final raw in r1.tradeLogs) {
      final m = raw as Map;
      expect(m['contractId'], 'CE_24000');
      expect((m['entry'] as num).toDouble(), greaterThanOrEqualTo(100.0));
    }
  });

  test('Phase1_Regime_Cutoff_JWT: Measured Regime moves, 15:10 cutoff & JWT expiry', () {
    final baseMs = DateTime.utc(2026, 11, 20, 4, 0).millisecondsSinceEpoch;
    List<OneMinEnrichedBar> makeTrend(double step) => List.generate(20, (i) {
          final p = 24000.0 + i * step;
          return OneMinEnrichedBar(
            timestampMs: baseMs + i * 60000,
            contractId: 'SPOT_NIFTY',
            indexName: 'NIFTY 50',
            expiry: '2026-11-26',
            strike: 0,
            optionType: 'SPOT',
            strikeOffset: 0,
            underlyingSpot: p,
            open: p - step * 0.4,
            high: p + step.abs() * 0.6,
            low: p - step.abs() * 0.6,
            close: p,
            intervalVolume: 0,
            absoluteOi: 0,
            delta: 1,
            gamma: 0,
            theta: 0,
            vega: 0,
          );
        });

    final bull = RegimeEngine.evaluate(
        indexLabel: 'NIFTY 50', spotBars: makeTrend(18.0));
    final bear = RegimeEngine.evaluate(
        indexLabel: 'NIFTY 50', spotBars: makeTrend(-18.0));
    expect(bull.hasSufficientData, isTrue);
    expect(bull.bullProb, greaterThan(bull.bearProb));
    expect(bear.bearProb, greaterThan(bear.bullProb));

    expect(
      AppState.isAtOrPastEntryCutoffIst(
          nowUtc: DateTime.utc(2026, 11, 20, 9, 41)),
      isTrue,
    );
    expect(
      AppState.isAtOrPastEntryCutoffIst(
          nowUtc: DateTime.utc(2026, 11, 20, 5, 0)),
      isFalse,
    );

    final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    expect(AngelSmartApiEngine.isJwtValid(_makeTestJwt(nowSec + 3600)), isTrue);
    expect(AngelSmartApiEngine.isJwtValid(_makeTestJwt(nowSec - 120)), isFalse);
  });

  test('Phase1_SadhuML_MonteCarlo_Journal: ML training, 10k MC & Streak Coach', () {
    final x = List.generate(60, (i) {
      final pos = i % 2 == 0;
      return [pos ? 0.08 : -0.08, pos ? 0.02 : -0.02, pos ? 0.4 : -0.4];
    });
    final y = List.generate(60, (i) => i % 2 == 0 ? 1 : 0);

    final rep = SadhuMlEngine.instance.trainOnRealDataset(features: x, labels: y);
    expect(rep.trained, isTrue);
    expect(rep.stumpCount, greaterThan(0));
    expect(rep.oosAccuracyPct, greaterThan(70.0));
    final predPos = SadhuMlEngine.instance.predict([0.09, 0.02, 0.4]);
    final predNeg = SadhuMlEngine.instance.predict([-0.09, -0.02, -0.4]);
    expect(predPos.calibratedProb, greaterThan(predNeg.calibratedProb));

    final mc1 = MonteCarloEngine.runSync(
      tradePnls: [1200, -400, 950, 800, -350, 1400, -250, 1100],
      startingCapitalInr: 50000,
      simulations: 2000,
      seed: 42,
    );
    final mc2 = MonteCarloEngine.runSync(
      tradePnls: [1200, -400, 950, 800, -350, 1400, -250, 1100],
      startingCapitalInr: 50000,
      simulations: 2000,
      seed: 42,
    );
    expect(mc1.p95MaxDdPct, greaterThanOrEqualTo(mc1.p50MaxDdPct));
    expect(mc1.p50EndingEquityInr, closeTo(mc2.p50EndingEquityInr, 1e-6));
    expect(mc1.ddHistogramBuckets.length, 10);

    final coach = JournalCoachEngine.analyze([
      PositionRecord(
        positionId: 'P1',
        securityId: '55001',
        tradingSymbol: 'NIFTY_24000_CE',
        indexName: 'NIFTY 50',
        expiry: '2026-11-26',
        strike: 24000,
        optionType: 'CE',
        quantity: 65,
        avgEntryPrice: 100,
        currentLtp: 115,
        stopLossPrice: 80,
        targetPrice: 120,
        openedAtMs: DateTime.utc(2026, 11, 19, 5, 0).millisecondsSinceEpoch,
        closedAtMs: DateTime.utc(2026, 11, 19, 5, 10).millisecondsSinceEpoch,
        status: 'CLOSED',
        mode: 'PAPER',
        realizedPnl: 900.0,
      ),
      PositionRecord(
        positionId: 'P2',
        securityId: '55001',
        tradingSymbol: 'NIFTY_24000_CE',
        indexName: 'NIFTY 50',
        expiry: '2026-11-26',
        strike: 24000,
        optionType: 'CE',
        quantity: 65,
        avgEntryPrice: 100,
        currentLtp: 110,
        stopLossPrice: 80,
        targetPrice: 120,
        openedAtMs: DateTime.utc(2026, 11, 20, 5, 0).millisecondsSinceEpoch,
        closedAtMs: DateTime.utc(2026, 11, 20, 5, 10).millisecondsSinceEpoch,
        status: 'CLOSED',
        mode: 'PAPER',
        realizedPnl: 600.0,
      ),
    ]);
    expect(coach.greenDays, 2);
    expect(coach.currentStreakDays, 2);
  });

  test('Phase2_IntelLayers: FUTIDX + NSE Participant OI + RSS News + Minor Pulse', () {
    // 1. FUTIDX resolution
    final master = InstrumentMasterService.instance;
    master.loadFromAngelJsonList([
      {
        'token': '99001',
        'symbol': 'NIFTY26NOV26FUT',
        'name': 'NIFTY',
        'expiry': '26NOV2026',
        'strike': '0',
        'lotsize': '65',
        'instrumenttype': 'FUTIDX',
        'exch_seg': 'NFO',
      },
      {
        'token': '99002',
        'symbol': 'NIFTY26NOV2624000CE',
        'name': 'NIFTY',
        'expiry': '26NOV2026',
        'strike': '2400000',
        'lotsize': '65',
        'instrumenttype': 'OPTIDX',
        'exch_seg': 'NFO',
      },
    ], referenceNowUtc: DateTime.utc(2026, 11, 25, 6, 0));
    final fut = master.getNearestFutureForIndex(UnderlyingIndex.nifty50);
    expect(fut?.securityId, '99001');
    expect(fut?.tradingSymbol, 'NIFTY26NOV26FUT');

    // 2. Official NSE Participant OI CSV parsing
    const sampleCsv = 'Participant Wise Open Interest\n'
        'Client Type,Future Index Long,Future Index Short,Future Stock Long,Future Stock Short,Option Index Call Long,Option Index Put Long,Option Index Call Short,Option Index Put Short\n'
        'Client,250000,180000,1000,1000,500000,400000,450000,380000\n'
        'DII,80000,40000,1000,1000,10000,20000,5000,10000\n'
        'FII,120000,180000,1000,1000,200000,300000,260000,220000\n'
        'Pro,60000,110000,1000,1000,150000,140000,145000,250000\n';
    final oiSnap = ParticipantOiEngine.parseNseCsv(sampleCsv, '25-Nov-2026');
    expect(oiSnap, isNotNull);
    expect(oiSnap!.fii?.netIndexFutures, -60000);
    expect(oiSnap.fii?.futLongRatioPct, closeTo(40.0, 0.1));
    expect(oiSnap.dii?.netIndexFutures, 40000);

    // 3. Official RSS News parsing & high-impact tagging
    const sampleRss = '<rss><channel>'
        '<item><title>RBI MPC announces Repo Rate policy update</title>'
        '<link>https://rbi.org.in/pr1</link>'
        '<pubDate>Thu, 26 Nov 2026 04:00:00 GMT</pubDate></item>'
        '<item><title>HDFC Bank quarterly disclosure</title>'
        '<link>https://nseindia.com/a1</link>'
        '<pubDate>Thu, 26 Nov 2026 04:15:00 GMT</pubDate></item>'
        '</channel></rss>';
    final rbiNews = NewsWireEngine.parseRssXml(sampleRss, 'RBI');
    expect(rbiNews.length, 2);
    expect(rbiNews.first.isHighImpact, isTrue);
    expect(rbiNews.first.impactTag, 'POLICY');
    final nseNews = NewsWireEngine.parseRssXml(sampleRss, 'NSE');
    expect(nseNews[1].isHighImpact, isTrue);
    expect(nseNews[1].impactTag, 'HEAVYWEIGHT');

    // 4. Heavyweight narrow-rally trap math
    ConstituentFlowItem mkStock(String sym, double chg) => ConstituentFlowItem(
          symbol: sym,
          ltp: 1000,
          open: 1000,
          high: 1020,
          low: 990,
          changePct: chg,
          volume: 100000,
          turnoverCr: 10.0,
          rangePressure: chg >= 0 ? 0.8 : 0.2,
        );
    final constSnap = IndexConstituentFlowSnapshot(
      index: UnderlyingIndex.nifty50,
      items: [
        mkStock('HDFCBANK', 2.5),
        mkStock('RELIANCE', 2.0),
        mkStock('ICICIBANK', 2.0),
        mkStock('ITC', -0.2),
        mkStock('WIPRO', -0.2),
        mkStock('TECHM', -0.2),
        mkStock('CIPLA', -0.2),
        mkStock('ONGC', -0.2),
        mkStock('NTPC', -0.2),
        mkStock('BEL', -0.2),
      ],
      fetchedAtMs: 1764000000000,
    );
    final contrib = MinorIntelEngine.computeHeavyweightPoints(
      index: UnderlyingIndex.nifty50,
      spot: 24000.0,
      constituents: constSnap,
    );
    expect(contrib.isNarrowTrap, isTrue);
    expect(contrib.topDrivers.first.symbol, 'HDFCBANK');

    // 5. 0-DTE Straddle & Gamma Blast Zone + ORB Trap
    final straddle = MinorIntelEngine.instance.evaluateStraddleAndGamma(
      index: UnderlyingIndex.nifty50,
      expiryIso: '2026-11-26',
      spot: 24000.0,
      nowUtc: DateTime.utc(2026, 11, 26, 5, 0),
      rows: const [
        StrikeRowSnapshot(
          strike: 24000,
          offset: 0,
          ceSecurityId: 'C1',
          peSecurityId: 'P1',
          ceTradingSymbol: 'NIFTY_24000_CE',
          peTradingSymbol: 'NIFTY_24000_PE',
          lotSize: 65,
          ceLtp: 120.0,
          peLtp: 110.0,
          ceOi: 50000,
          peOi: 60000,
          ceVolume: 10000,
          peVolume: 10000,
          ceDelta: 0.5,
          peDelta: -0.5,
          ceGamma: 0.002,
          peGamma: 0.002,
          ceTheta: -20.0,
          peTheta: -20.0,
          ceVega: 5.0,
          peVega: 5.0,
          source: 'TEST',
          exchangeTimestampMs: 1764000000000,
          receivedAtMs: 1764000000000,
        ),
      ],
    );
    expect(straddle, isNotNull);
    expect(straddle!.atmStraddlePrice, closeTo(230.0, 1e-6));
    expect(straddle.isZeroDte, isTrue);
    expect(straddle.gammaBlastAlert, isTrue);

    final orbBaseMs = DateTime.utc(2026, 11, 26, 3, 45).millisecondsSinceEpoch; // 09:15 IST
    final orbBars = List.generate(
      5,
      (i) => OneMinEnrichedBar(
        timestampMs: orbBaseMs + i * 60000,
        contractId: 'SPOT_NIFTY',
        indexName: 'NIFTY 50',
        expiry: '2026-11-26',
        strike: 0,
        optionType: 'SPOT',
        strikeOffset: 0,
        underlyingSpot: 24050.0,
        open: 24040.0,
        high: 24100.0,
        low: 24000.0,
        close: 24050.0,
        intervalVolume: 0,
        absoluteOi: 0,
        delta: 1,
        gamma: 0,
        theta: 0,
        vega: 0,
      ),
    );
    final orb = MinorIntelEngine.evaluateOrbAndLevels(
      spotBars: orbBars,
      liveSpot: 24150.0,
      breadthUpPct: 35.0,
    );
    expect(orb.stateLabel, 'ABOVE ORB');
    expect(orb.divergenceTrap, isTrue);
  });

  test('Core_Infra: Sensex BFO + NSE Constituents + WS v2 + Black-76 + QuantStats', () {
    final master = InstrumentMasterService.instance;
    final loaded = master.loadFromAngelJsonList([
      {
        'token': '88001',
        'symbol': 'SENSEX27NOV2680000CE',
        'name': 'SENSEX',
        'expiry': '27NOV2026',
        'strike': '8000000.000000',
        'lotsize': '20',
        'instrumenttype': 'OPTIDX',
        'exch_seg': 'BFO',
      },
      {
        'token': '1333',
        'symbol': 'HDFCBANK-EQ',
        'name': 'HDFCBANK',
        'expiry': '',
        'strike': '0',
        'lotsize': '1',
        'instrumenttype': '',
        'exch_seg': 'NSE',
      },
    ], referenceNowUtc: DateTime.utc(2026, 11, 19, 6, 0));
    expect(loaded, 1);
    expect(master.getNseEquityToken('HDFCBANK'), '1333');
    expect(
      master.resolveOptionContract(
        index: UnderlyingIndex.sensex,
        expiryIso: '2026-11-27',
        strike: 80000,
        optionType: OptionType.ce,
      )?.lotSize,
      20,
    );

    final buf = Uint8List(347);
    final bd = ByteData.sublistView(buf);
    buf[0] = 3;
    buf[1] = 4;
    final tokBytes = '88001'.codeUnits;
    for (int i = 0; i < tokBytes.length; i++) {
      buf[2 + i] = tokBytes[i];
    }
    bd.setInt64(35, 1764000000000, Endian.little);
    bd.setInt64(43, 24550, Endian.little);
    bd.setUint16(147, 1, Endian.little);
    bd.setInt64(149, 500, Endian.little);
    bd.setInt64(157, 24500, Endian.little);
    bd.setUint16(167, 0, Endian.little);
    bd.setInt64(169, 150, Endian.little);
    bd.setInt64(177, 24600, Endian.little);

    final tick = AngelWsStreamer.parseBinaryPacket(buf);
    expect(tick?.ltp, closeTo(245.50, 0.001));
    expect(MicrostructureEngine.instance.ingestTick(tick!).weightedObi,
        greaterThan(0.4));

    const f = 24050.0, k = 24000.0, t = 5.0 / 365.0, sigma = 0.16;
    final cPrice = MathGreeksEngine.black76Price(
        forward: f, strike: k, timeYears: t, sigma: sigma, isCall: true);
    final solved = MathGreeksEngine.solveBlack76IvDetailed(
      forward: f,
      strike: k,
      timeYears: t,
      marketMidPrice: cPrice,
      isCall: true,
    );
    expect(((solved['iv'] as double) - sigma).abs(), lessThan(1e-6));
    expect(TotpAuthManager.generateTotpCode('JBSWY3DPEHPK3PXP').length, 6);
    expect(
      ExitManager.isAtOrPastForcedSquareOffIst(
          nowUtc: DateTime.utc(2026, 11, 19, 9, 45)),
      isTrue,
    );
    expect(
      ExecutionEngine.computeVolumeCappedFillQty(
        requestedQty: 130,
        lotSize: 65,
        topBookQty: 600,
      ),
      65,
    );
    expect(
      LedgerReconciler.reconcileSnapshots(
        startingCapitalInr: 50000.0,
        orders: const [],
        positions: const [],
        liveLtpBySecurityId: const {},
        isFeedLive: false,
      ).isReconciled,
      isTrue,
    );
    expect(IvGridEngine.buildNoExtrapolationGrid(const []).cells, isEmpty);
    expect(
      QuantStatsEngine.computeFromTradeLogs(
        tradeLogs: [
          {'netPnl': 1200.0, 'exitTimeMs': 1764000000000},
          {'netPnl': -400.0, 'exitTimeMs': 1764003600000},
          {'netPnl': 1600.0, 'exitTimeMs': 1764007200000},
        ],
        startingCapitalInr: 50000.0,
      ).sharpeRatio,
      greaterThan(0),
    );
    expect(TrendlineEngine.detect(const []).breakoutState, 'NO DATA');
    expect(
      MtfStrategyEngine.evaluateEntry(
        index: UnderlyingIndex.nifty50,
        expiry: '2026-11-24',
        spot: 24000.0,
        dataHealth: DataHealthStatus.disconnected,
        chainRows: const [],
        recentSpotBars: const [],
        availableCapital: 50000.0,
        riskConfig: const RiskConfig(),
        openPositionsCount: 0,
        todayNetRealizedPnlIst: 0.0,
        openPositionsRiskInr: 0.0,
      ).action,
      SignalAction.noTrade,
    );
  });

  group('Phase 3 (T9-T12) Data Foundation', () {
    test('T10: Angel scrip master tick_size parses paise and rupee values cleanly', () {
      expect(InstrumentMasterService.parseAngelTickSize('5.000000'), closeTo(0.05, 0.0001));
      expect(InstrumentMasterService.parseAngelTickSize('0.05'), closeTo(0.05, 0.0001));
    });

    test('T12: Config-driven statutory costs update calculations without code change', () {
      final prev = StatutoryCostService.instance.current;
      try {
        StatutoryCostService.instance.scheduleNotifier.value =
            StatutoryCostSchedule.fromJson({
          'schemaVersion': 1,
          'effectiveDate': '2026-12-01',
          'lastVerifiedDate': '2026-11-29',
          'brokeragePerOrderInr': 10.0,
          'sttSellOptionRate': 0.0020,
          'nseExchangeTxnRate': 0.0003503,
          'bseExchangeTxnRate': 0.000325,
          'sebiTurnoverRate': 0.000001,
          'stampDutyBuyRate': 0.00003,
          'gstRate': 0.18,
        }, isLocalOverride: true);
        final c = RiskEngine.computeRoundTripCostsAndSlippage(
          entryPremium: 100.0,
          exitPremium: 120.0,
          quantity: 75,
        );
        expect(c.brokerageInr, closeTo(20.0, 0.01));
        expect(c.sttInr, closeTo(120.0 * 75 * 0.0020, 0.01));
        expect(IndianOptionCostConfig.effectiveDate, '2026-12-01');
      } finally {
        StatutoryCostService.instance.scheduleNotifier.value = prev;
      }
    });

    test('T11: Fresh-quote guard blocks stale spot and option chain with STALE DATA label', () {
      final nowMs = DateTime.utc(2026, 11, 27, 5, 0).millisecondsSinceEpoch;
      final row = StrikeRowSnapshot(
        strike: 24500,
        offset: 0,
        ceSecurityId: '1001',
        peSecurityId: '1002',
        lotSize: 75,
        ceLtp: 140.0,
        peLtp: 135.0,
        ceOi: 12000,
        peOi: 14000,
        ceVolume: 8000,
        peVolume: 7500,
        ceDelta: 0.5,
        peDelta: -0.5,
        ceGamma: 0.001,
        peGamma: 0.001,
        ceTheta: -12.0,
        peTheta: -12.0,
        ceVega: 8.0,
        peVega: 8.0,
        ceBid: 139.8,
        ceAsk: 140.2,
        peBid: 134.8,
        peAsk: 135.2,
        ceBidQty: 500,
        ceAskQty: 450,
        peBidQty: 480,
        peAskQty: 460,
        source: 'ANGEL_WS',
        exchangeTimestampMs: nowMs - 1000,
        receivedAtMs: nowMs - 1000,
      );
      final staleSpot = MtfStrategyEngine.evaluateEntry(
        index: UnderlyingIndex.nifty50,
        expiry: '2026-12-03',
        spot: 24510.0,
        dataHealth: DataHealthStatus.live,
        chainRows: [row],
        recentSpotBars: const [],
        availableCapital: 100000,
        riskConfig: const RiskConfig(),
        openPositionsCount: 0,
        todayNetRealizedPnlIst: 0,
        openPositionsRiskInr: 0,
        timestampMsOverride: nowMs,
        spotQuoteTimestampMs: nowMs - 9000,
        optionQuoteTimestampMs: nowMs - 1000,
      );
      expect(staleSpot.action, SignalAction.noTrade);
      expect(staleSpot.riskNote, contains('STALE DATA'));

      final staleChain = MtfStrategyEngine.evaluateEntry(
        index: UnderlyingIndex.nifty50,
        expiry: '2026-12-03',
        spot: 24510.0,
        dataHealth: DataHealthStatus.live,
        chainRows: [row],
        recentSpotBars: const [],
        availableCapital: 100000,
        riskConfig: const RiskConfig(),
        openPositionsCount: 0,
        todayNetRealizedPnlIst: 0,
        openPositionsRiskInr: 0,
        timestampMsOverride: nowMs,
        spotQuoteTimestampMs: nowMs - 1000,
        optionQuoteTimestampMs: nowMs - 8000,
      );
      expect(staleChain.action, SignalAction.noTrade);
      expect(staleChain.riskNote, contains('STALE DATA'));
    });

    test('T9: Chain recorder enforces <1000 WS token cap and replays JSONL frames cleanly', () {
      expect(OptionChainRecorder.maxTokensPerConnection, lessThan(1000));
      const rec = RecordedChainRow(
        timestampMs: 1764220200000,
        istDate: '2026-11-27',
        indexName: 'NIFTY 50',
        expiry: '2026-12-03',
        strike: 24500,
        optionType: 'CE',
        contractId: '99901',
        lotSize: 75,
        bid: 139.5,
        ask: 140.0,
        lastPrice: 139.8,
        oiLots: 15000,
        volume: 42000,
        iv: 14.2,
        spot: 24505.0,
        futures: 24540.0,
        quoteTimestampMs: 1764220199500,
        source: 'WS_RECORDER',
      );
      final line = OptionChainRecorder.encodeRecordJsonl(rec);
      final decoded = OptionChainRecorder.decodeRecordJsonl(line);
      expect(decoded, isNotNull);
      final frames = OptionChainRecorder.buildReplayFramesFromRows([decoded!]);
      expect(frames.length, 1);
      expect(frames.first.rows.first.strike, 24500);
      expect(frames.first.rows.first.ceLtp, closeTo(139.8, 0.01));
      expect(frames.first.futures, closeTo(24540.0, 0.01));
    });
  });

  group('Phase 4: All-4-Index Delta Recorder & Buyer Strike/Expiry', () {
    test('All 4 indices stay active and on-device Greeks compute valid CE/PE deltas', () {
      expect(OptionChainRecorder.scopedIndices.length, 4);
      final nowMs = DateTime.utc(2026, 11, 27, 5, 0).millisecondsSinceEpoch;
      final ceG = OptionChainRecorder.computeOptionGreeks(
        spot: 25600,
        strike: 25600,
        optionPrice: 145.0,
        expiryIso: '2026-12-01',
        isCall: true,
        nowMs: nowMs,
      );
      final peG = OptionChainRecorder.computeOptionGreeks(
        spot: 25600,
        strike: 25600,
        optionPrice: 140.0,
        expiryIso: '2026-12-01',
        isCall: false,
        nowMs: nowMs,
      );
      expect(ceG, isNotNull);
      expect(peG, isNotNull);
      expect(ceG!.delta, inInclusiveRange(0.35, 0.70));
      expect(peG!.delta, inInclusiveRange(-0.70, -0.35));
    });

    test('BuyerStrikeExpiryEngine selects tighter-spread strike and builds WHY + Breakeven', () {
      final nowMs = DateTime.utc(2026, 11, 27, 5, 0).millisecondsSinceEpoch;
      final wideRow = StrikeRowSnapshot(
        strike: 25550,
        offset: -1,
        ceSecurityId: '2001',
        peSecurityId: '2002',
        lotSize: 75,
        ceLtp: 185.0,
        peLtp: 110.0,
        ceOi: 5000,
        peOi: 5000,
        ceVolume: 1200,
        peVolume: 1200,
        ceIv: 15.0,
        peIv: 15.0,
        ceDelta: 0.62,
        peDelta: -0.38,
        ceGamma: 0.001,
        peGamma: 0.001,
        ceTheta: -10.0,
        peTheta: -10.0,
        ceVega: 8.0,
        peVega: 8.0,
        ceBid: 182.0,
        ceAsk: 188.0,
        peBid: 109.5,
        peAsk: 110.5,
        ceBidQty: 100,
        ceAskQty: 100,
        peBidQty: 100,
        peAskQty: 100,
        source: 'ANGEL_WS',
        exchangeTimestampMs: nowMs,
        receivedAtMs: nowMs,
      );
      final tightAtm = StrikeRowSnapshot(
        strike: 25600,
        offset: 0,
        ceSecurityId: '2003',
        peSecurityId: '2004',
        lotSize: 75,
        ceLtp: 145.0,
        peLtp: 140.0,
        ceOi: 80000,
        peOi: 80000,
        ceVolume: 50000,
        peVolume: 50000,
        ceIv: 14.5,
        peIv: 14.5,
        ceDelta: 0.52,
        peDelta: -0.48,
        ceGamma: 0.001,
        peGamma: 0.001,
        ceTheta: -11.0,
        peTheta: -11.0,
        ceVega: 8.5,
        peVega: 8.5,
        ceBid: 144.9,
        ceAsk: 145.1,
        peBid: 139.9,
        peAsk: 140.1,
        ceBidQty: 900,
        ceAskQty: 900,
        peBidQty: 900,
        peAskQty: 900,
        source: 'ANGEL_WS',
        exchangeTimestampMs: nowMs,
        receivedAtMs: nowMs,
      );
      final picked = BuyerStrikeExpiryEngine.selectBestBuyerStrike(
        index: UnderlyingIndex.nifty50,
        expiryIso: '2026-12-01',
        isCall: true,
        chainRows: [wideRow, tightAtm],
        nowMs: nowMs,
      );
      expect(picked, isNotNull);
      expect(picked!.row.strike, 25600);
      expect(picked.breakevenPremium, greaterThan(145.0));
      expect(picked.whySelected.any((s) => s.contains('[WHY STRIKE]')), isTrue);
    });

    test('BuyerStrikeExpiryEngine flags 0-DTE afternoon roll after 13:30 IST', () {
      // 2026-12-01 14:00 IST == 2026-12-01 08:30 UTC
      final aftMs = DateTime.utc(2026, 12, 1, 8, 30).millisecondsSinceEpoch;
      final assess = BuyerStrikeExpiryEngine.evaluateExpiry(
        activeExpiryIso: '2026-12-01',
        availableExpiries: const ['2026-12-01', '2026-12-08'],
        nowMs: aftMs,
      );
      expect(assess.shouldRollToNext, isTrue);
      expect(assess.recommendedExpiryIso, '2026-12-08');
    });
  });

  group('Session VWAP + 6/9 EMA & Trailing SL', () {
    test('Detects fresh 6/9 EMA cross above Session VWAP and blocks when below VWAP', () {
      final baseMs = DateTime.utc(2026, 11, 30, 3, 45).millisecondsSinceEpoch;
      final closes = [100.0, 99.0, 98.0, 97.5, 97.0, 97.2, 98.0, 99.0, 102.5];
      final bars = <SessionOptionBar>[];
      for (int i = 0; i < closes.length; i++) {
        bars.add(SessionOptionBar(
          minuteBucketMs: baseMs + i * 60000,
          open: closes[i],
          high: closes[i] + 0.5,
          low: closes[i] - 0.5,
          close: closes[i],
          barVolume: 1000,
        ));
      }
      final crossSnap = OptionVwapEmaEngine.computeFromSessionBars(
        bars: bars,
        liveLtp: 103.0,
      );
      expect(crossSnap.hasData, isTrue);
      expect(crossSnap.isAboveVwap, isTrue);
      expect(crossSnap.isValidEntry, isTrue);
      expect(crossSnap.isFreshCrossover, isTrue);

      final belowSnap = OptionVwapEmaEngine.computeFromSessionBars(
        bars: bars,
        liveLtp: 92.0,
      );
      expect(belowSnap.isAboveVwap, isFalse);
      expect(belowSnap.isValidEntry, isFalse);
    });

    test('Trailing SL ratchets upward cleanly with tick snapping and BE lock', () {
      final sl = LiveTradeBracketManager.computeTrailedStopLoss(
        side: 'BUY',
        entryPrice: 100.0,
        currentSl: 85.0,
        bestLtp: 120.0,
        trailingStepPts: 10.0,
        breakEvenEnabled: true,
      );
      expect(sl, closeTo(110.0, 0.01));
    });
  });

  group('Step 3: Kronos-Mini & Permanent FP64 Calibration', () {
    test('KronosMiniEngine detects bullish expansion and enforces VWAP/EMA guardrail', () {
      final baseMs = DateTime.utc(2026, 11, 30, 4, 0).millisecondsSinceEpoch;
      final spotBars = <OneMinEnrichedBar>[];
      for (int i = 0; i < 12; i++) {
        final p = 25500.0 + (i * 12.0);
        spotBars.add(OneMinEnrichedBar(
          timestampMs: baseMs + i * 60000,
          contractId: 'SPOT_NIFTY',
          indexName: 'NIFTY 50',
          expiry: '2026-12-01',
          strike: 0,
          optionType: 'SPOT',
          strikeOffset: 0,
          underlyingSpot: p,
          open: p - 3.0,
          high: p + 8.0,
          low: p - 4.0,
          close: p,
          intervalVolume: 1000,
          absoluteOi: 0,
          delta: 1.0,
          gamma: 0.0,
          theta: 0.0,
          vega: 0.0,
        ));
      }
      const belowVwap = OptionVwapEmaSnapshot(
        hasData: true,
        ltp: 95.0,
        sessionVwap: 105.0,
        ema6: 98.0,
        ema9: 99.0,
        isAboveVwap: false,
        isEma6AboveVwap: false,
        isEma9AboveVwap: false,
        isFreshCrossover: false,
        isValidEntry: false,
        candleCount: 15,
        crossoverLabel: 'BLOCKED: BELOW VWAP',
        summaryLine: '[FAIL] Below VWAP',
      );
      final v = KronosMiniEngine.instance.evaluate(
        index: UnderlyingIndex.nifty50,
        spot: 25640.0,
        recentSpotBars: spotBars,
        chainRows: const [],
        optionVwapEma: belowVwap,
        evaluatingCall: true,
        nowMs: baseMs + 12 * 60000,
      );
      expect(v.bias, KronosMiniBias.bullish);
      expect(v.vwapEmaAligned, isFalse);
      expect(v.summaryLine.contains('GUARDRAIL'), isTrue);
    });

    test('PersistedCalibrationSnapshot preserves full FP64 precision & monotonic OOS N', () {
      final snap = PersistedCalibrationSnapshot(
        modelVersion: 'RuleLogistic-FP64',
        lastWatermarkMs: 1796025600000,
        cumulativeBarsProcessed: 1850,
        cumulativeOosN: 142,
        closedEvalTrades: 28,
        oosWinRatePct: 61.2676056,
        oosCiLower: 53.25,
        oosCiUpper: 69.28,
        brierScore: 0.2148372,
        weights: const {'wHtfOiFlow': 0.4215789, 'wMicroMomentum': 0.3189451},
        savedAtMs: 1796025660000,
      );
      final roundTrip = PersistedCalibrationSnapshot.fromJson(snap.toJson());
      expect(roundTrip, isNotNull);
      expect(roundTrip!.cumulativeOosN, 142);
      expect(roundTrip.brierScore, closeTo(0.2148372, 1e-7));
      expect(roundTrip.weights['wHtfOiFlow'], closeTo(0.4215789, 1e-7));
    });
  });

  test('VaultBackupService gzip round-trip preserves FP64 DB & ML payload', () {
    final payload = <String, dynamic>{
      'schema': VaultBackupService.schemaVersion,
      'exported_at_ms': 1796800000000,
      'db_tables': {
        'one_min_bars': [
          {'timestamp_ms': 1796800000000, 'close': 142.8512345, 'delta': 0.5123456},
        ],
      },
      'sadhu_ml_model_json': '{"plattA":1.0456789,"stumps":[]}',
    };
    final gz = VaultBackupService.encodeVaultPayload(payload);
    expect(gz.length, greaterThan(10));
    final decoded = VaultBackupService.decodeVaultPayload(gz);
    expect(decoded['schema'], VaultBackupService.schemaVersion);
    final bars = (decoded['db_tables'] as Map)['one_min_bars'] as List;
    expect((bars.first as Map)['close'], closeTo(142.8512345, 1e-7));
    expect((bars.first as Map)['delta'], closeTo(0.5123456, 1e-7));
  });

  group('Step 2: Live Execution Safety (Freeze-Slice, Dynamic SL, Spread Guard, Broker Sync)', () {
    test('Freeze-quantity auto-slicer chunks multi-lot NIFTY/BANKNIFTY/SENSEX orders accurately', () {
      expect(
        BrokerExecutionSafety.sliceQuantityByFreezeLimit(totalQty: 2400, lotSize: 75, indexName: 'NIFTY 50'),
        equals([1800, 600]),
      );
      expect(
        BrokerExecutionSafety.sliceQuantityByFreezeLimit(totalQty: 900, lotSize: 30, indexName: 'BANK NIFTY'),
        equals([600, 300]),
      );
      expect(
        BrokerExecutionSafety.sliceQuantityByFreezeLimit(totalQty: 1400, lotSize: 20, indexName: 'SENSEX'),
        equals([1000, 400]),
      );
    });

    test('Dynamic SL trigger-to-limit buffer widens smoothly on live bid-ask spread spikes', () {
      final calm = BrokerExecutionSafety.computeDynamicSlLimitPrice(
        side: 'BUY',
        triggerPrice: 100.0,
        liveSpreadPts: 0.20,
      );
      final volatile = BrokerExecutionSafety.computeDynamicSlLimitPrice(
        side: 'BUY',
        triggerPrice: 100.0,
        liveSpreadPts: 3.0,
      );
      expect(calm, lessThan(100.0));
      expect(volatile, lessThan(calm));
      expect(volatile, greaterThanOrEqualTo(94.0));

      final sp = BrokerExecutionSafety.evaluateSpreadSpike(bestBid: 98.0, bestAsk: 102.0, ltp: 100.0);
      expect(sp.isCritical, isTrue);
      expect(sp.spreadPct, closeTo(4.0, 0.05));
    });

    test('Broker reconciler closes LIVE bracket on external exit & syncs manual SL edit without duplicate exit', () async {
      final mgr = LiveTradeBracketManager.instance;
      mgr.clearBracketsForTest();
      final b = ManagedBracketTrade(
        id: 'BRK_SYNC_1',
        mode: 'LIVE',
        indexName: 'NIFTY 50',
        expiry: '2026-12-10',
        strike: 25500,
        optionType: 'CE',
        side: 'BUY',
        exchange: 'NFO',
        symbolToken: '99123',
        tradingSymbol: 'NIFTY10DEC25500CE',
        quantity: 75,
        lotSize: 75,
        entryPrice: 120.0,
        currentSl: 100.0,
        targetPrice: 150.0,
        trailingStepPts: 10.0,
        breakEvenEnabled: true,
        entryOrderId: 'ORD_E1',
        slOrderId: 'ORD_SL1',
        lastLtp: 125.0,
      );
      mgr.registerBracketForTest(b);

      await mgr.reconcileWithBrokerSnapshot(
        positions: [{'symboltoken': '99123', 'netqty': '75'}],
        orders: [
          {'orderid': 'ORD_E1', 'status': 'complete'},
          {'orderid': 'ORD_SL1', 'status': 'trigger pending', 'triggerprice': '112.50'},
        ],
        cancelOrphanSlOnBroker: false,
        persistToDb: false,
      );
      expect(b.isClosed, isFalse);
      expect(b.currentSl, closeTo(112.50, 0.01));

      await mgr.reconcileWithBrokerSnapshot(
        positions: [{'symboltoken': '99123', 'netqty': '0'}],
        orders: [
          {'orderid': 'ORD_E1', 'status': 'complete'},
          {'orderid': 'ORD_SL1', 'status': 'cancelled'},
        ],
        cancelOrphanSlOnBroker: false,
        persistToDb: false,
      );
      expect(b.isClosed, isTrue);
      expect(b.statusNote, contains('EXTERNAL BROKER EXIT'));
      mgr.clearBracketsForTest();
    });
  });

  group('Step 3: 90% Trail Lock, Charges+2 BE, Partial TP1 & Spot Candle Anomalies', () {
    test('BE Lock always sits >= Entry + ₹2.00 AND recovers Buy+Sell statutory charges', () {
      final beLow = LiveTradeBracketManager.computeChargesAwareBreakEvenPrice(
        side: 'BUY',
        entryPrice: 100.0,
        quantity: 75,
        exchangeSegment: 'NFO',
      );
      expect(beLow, greaterThanOrEqualTo(102.0));

      // Small qty where ₹40+GST brokerage/unit exceeds ₹2/unit must sit above charges!
      final beSmallQty = LiveTradeBracketManager.computeChargesAwareBreakEvenPrice(
        side: 'BUY',
        entryPrice: 100.0,
        quantity: 10,
        exchangeSegment: 'NFO',
      );
      expect(beSmallQty, greaterThan(104.5));
    });

    test('BE activates at +10 pts, 90% Trailing Lock activates at +15 pts with 10% breathing space', () {
      // +10 pts move => BE Lock activates (>= Entry + ₹2 + charges)
      final slAt10 = LiveTradeBracketManager.computeTrailedStopLoss(
        side: 'BUY',
        entryPrice: 100.0,
        currentSl: 85.0,
        bestLtp: 110.0,
        trailingStepPts: 0.0,
        breakEvenEnabled: true,
        profitLockPct: 90.0,
        beTriggerPts: 10.0,
        trailActivationPrice: 115.0,
        quantity: 75,
      );
      expect(slAt10, closeTo(102.0, 0.25));

      // +20 pts spike (above 115 activation) => locks 90% of 20 pts = 118.00 (10% breathing space = 2 pts)
      final slAt20 = LiveTradeBracketManager.computeTrailedStopLoss(
        side: 'BUY',
        entryPrice: 100.0,
        currentSl: slAt10,
        bestLtp: 120.0,
        trailingStepPts: 0.0,
        breakEvenEnabled: true,
        profitLockPct: 90.0,
        beTriggerPts: 10.0,
        trailActivationPrice: 115.0,
        quantity: 75,
      );
      expect(slAt20, closeTo(118.0, 0.05));

      // Low-premium expiry option (Entry ₹12, custom Trail @ ₹18, spike to ₹22 => +10 pts -> 90% = ₹21.00)
      final slExpiry = LiveTradeBracketManager.computeTrailedStopLoss(
        side: 'BUY',
        entryPrice: 12.0,
        currentSl: 8.0,
        bestLtp: 22.0,
        trailingStepPts: 0.0,
        breakEvenEnabled: true,
        profitLockPct: 90.0,
        beTriggerPts: 4.0,
        trailActivationPrice: 18.0,
        quantity: 75,
      );
      expect(slExpiry, closeTo(21.0, 0.05));
    });

    test('Partial TP1 scale-out books lot-aligned partial qty and moves runner SL to BE', () async {
      final mgr = LiveTradeBracketManager.instance;
      mgr.clearBracketsForTest();
      final b = ManagedBracketTrade(
        id: 'BRK_TP1_TEST',
        mode: 'PAPER',
        indexName: 'NIFTY 50',
        expiry: '2026-12-10',
        strike: 25500,
        optionType: 'CE',
        side: 'BUY',
        exchange: 'NFO',
        symbolToken: '55111',
        tradingSymbol: 'NIFTY10DEC25500CE',
        quantity: 150, // 2 lots
        lotSize: 75,
        entryPrice: 100.0,
        currentSl: 85.0,
        targetPrice: 130.0,
        trailingStepPts: 0.0,
        breakEvenEnabled: true,
        tp1Price: 114.0,
        tp1ExitPct: 50.0,
        entryOrderId: 'P1',
        slOrderId: '',
        lastLtp: 115.0,
      );
      mgr.registerBracketForTest(b);
      final ok = await mgr.executePartialTp1(b, 115.0, persistToDb: false);
      expect(ok, isTrue);
      expect(b.tp1Booked, isTrue);
      expect(b.remainingQuantity, equals(75));
      expect(b.currentSl, greaterThanOrEqualTo(102.0));
      expect(b.realizedPartialPnlInr, closeTo(1125.0, 0.01));
      mgr.clearBracketsForTest();
    });

    test('SpotCandleAnomalyEngine detects Bullish Absorption & Buying Exhaustion in NIFTY last candle', () {
      final baseMs = DateTime.utc(2026, 12, 9, 4, 0).millisecondsSinceEpoch;
      OneMinEnrichedBar mkBar(int i, double o, double h, double l, double c, int vol) =>
          OneMinEnrichedBar(
            timestampMs: baseMs + i * 60000,
            contractId: 'SPOT_NIFTY',
            indexName: 'NIFTY 50',
            expiry: '',
            strike: 0,
            optionType: 'SPOT',
            strikeOffset: 0,
            underlyingSpot: c,
            open: o,
            high: h,
            low: l,
            close: c,
            intervalVolume: vol,
            absoluteOi: 0,
            delta: 1.0,
            gamma: 0.0,
            theta: 0.0,
            vega: 0.0,
          );

      // 1a) Bullish Liquidity Sweep (pierces prior 8-bar swing low 25497 down to 25483 & reclaims)
      final sweepBars = <OneMinEnrichedBar>[
        for (int i = 0; i < 8; i++) mkBar(i, 25500, 25505, 25497, 25502, 1000),
        mkBar(8, 25500, 25503, 25483, 25501, 2200),
      ];
      final sweepRep = SpotCandleAnomalyEngine.analyze(indexLabel: 'NIFTY 50', spotBars: sweepBars);
      expect(sweepRep.isUnusual, isTrue);
      expect(sweepRep.type, equals(SpotAnomalyType.bullishLiquiditySweep));

      // 1b) Pure Bullish Absorption (long lower wick inside prior swing range, no swing sweep)
      final absBars = <OneMinEnrichedBar>[
        mkBar(0, 25495, 25505, 25475, 25500, 1000),
        for (int i = 1; i < 8; i++) mkBar(i, 25500, 25505, 25497, 25502, 1000),
        mkBar(8, 25500, 25503, 25483, 25501, 2200),
      ];
      final absRep = SpotCandleAnomalyEngine.analyze(indexLabel: 'NIFTY 50', spotBars: absBars);
      expect(absRep.isUnusual, isTrue);
      expect(absRep.type, equals(SpotAnomalyType.bullishAbsorption));

      // 2) Buying Exhaustion (climax wide range after 3 green bars + upper wick rejection)
      final exhBars = <OneMinEnrichedBar>[
        for (int i = 0; i < 6; i++) mkBar(i, 25500, 25505, 25498, 25501, 1000),
        mkBar(6, 25501, 25510, 25500, 25509, 1100),
        mkBar(7, 25509, 25518, 25508, 25517, 1200),
        mkBar(8, 25517, 25525, 25516, 25524, 1300),
        mkBar(9, 25524, 25555, 25523, 25536, 2500),
      ];
      final exhRep = SpotCandleAnomalyEngine.analyze(indexLabel: 'NIFTY 50', spotBars: exhBars);
      expect(exhRep.isUnusual, isTrue);
      expect(exhRep.type, equals(SpotAnomalyType.buyingExhaustion));
    });
  });

  group('Step 4: Active Behavioral Guardrails (Loss Cooldown, Daily Cap, Strike Lock, Lunch Chop)', () {
    test('Consecutive loss-streak locks trading for configured cooldown window and unlocks afterward', () {
      final g = BehavioralGuardrailsEngine.instance;
      g.resetForTest(
        customConfig: const BehavioralGuardrailsConfig(
          enabled: true,
          maxTradesPerDay: 5,
          maxConsecutiveLosses: 2,
          lossCooldownMinutes: 20,
          sameStrikeCooldownMinutes: 15,
          lunchChopFilterEnabled: false,
        ),
      );
      // 10:00 IST (04:30 UTC)
      final t0 = DateTime.utc(2026, 12, 9, 4, 30).millisecondsSinceEpoch;
      g.recordTradeClosed(symbolToken: '1001', netPnlInr: -500, outcomeStatus: 'SL_HIT', nowMs: t0);
      expect(g.evaluateEntryGate(symbolToken: '1002', nowMs: t0 + 60000).allowed, isTrue);

      // 2nd consecutive loss triggers 20m cooldown across all tokens
      g.recordTradeClosed(symbolToken: '1002', netPnlInr: -600, outcomeStatus: 'SL_HIT', nowMs: t0 + 120000);
      final blocked = g.evaluateEntryGate(symbolToken: '1003', nowMs: t0 + 180000);
      expect(blocked.allowed, isFalse);
      expect(blocked.blockedReason, contains('GUARDRAIL COOLDOWN'));

      // After 21 minutes cooldown expires
      final after = g.evaluateEntryGate(symbolToken: '1003', nowMs: t0 + 120000 + (21 * 60000));
      expect(after.allowed, isTrue);
      g.resetForTest();
    });

    test('Same-strike SL lock blocks immediate re-entry on stopped strike while allowing other strikes', () {
      final g = BehavioralGuardrailsEngine.instance;
      g.resetForTest(
        customConfig: const BehavioralGuardrailsConfig(
          enabled: true,
          maxTradesPerDay: 5,
          maxConsecutiveLosses: 3,
          sameStrikeCooldownMinutes: 15,
          lunchChopFilterEnabled: false,
        ),
      );
      final t0 = DateTime.utc(2026, 12, 9, 4, 45).millisecondsSinceEpoch;
      g.recordTradeClosed(symbolToken: 'STRIKE_A', netPnlInr: -400, outcomeStatus: 'SL_HIT', nowMs: t0);

      final sameStrike = g.evaluateEntryGate(symbolToken: 'STRIKE_A', nowMs: t0 + 5 * 60000);
      expect(sameStrike.allowed, isFalse);
      expect(sameStrike.blockedReason, contains('STRIKE LOCK'));

      final otherStrike = g.evaluateEntryGate(symbolToken: 'STRIKE_B', nowMs: t0 + 5 * 60000);
      expect(otherStrike.allowed, isTrue);
      g.resetForTest();
    });

    test('Daily trade cap & 11:30-13:15 IST lunch-chop filter enforce buyer discipline', () {
      final g = BehavioralGuardrailsEngine.instance;
      g.resetForTest(
        customConfig: const BehavioralGuardrailsConfig(
          enabled: true,
          maxTradesPerDay: 3,
          lunchChopFilterEnabled: true,
        ),
      );
      // 12:15 IST = 06:45 UTC (inside 11:30-13:15 IST lunch chop window)
      final lunchMs = DateTime.utc(2026, 12, 9, 6, 45).millisecondsSinceEpoch;
      final weakLunch = g.evaluateEntryGate(
        symbolToken: 'TOK1',
        nowMs: lunchMs,
        isFreshBreakout: false,
        spotMomentumAbsPct: 0.02,
      );
      expect(weakLunch.allowed, isFalse);
      expect(weakLunch.blockedReason, contains('LUNCH CHOP'));

      // Strong fresh breakout passes lunch filter
      final strongLunch = g.evaluateEntryGate(
        symbolToken: 'TOK1',
        nowMs: lunchMs,
        isFreshBreakout: true,
        spotMomentumAbsPct: 0.09,
      );
      expect(strongLunch.allowed, isTrue);

      // 3 trades opened => 4th blocked by Daily Cap
      final morningMs = DateTime.utc(2026, 12, 9, 4, 15).millisecondsSinceEpoch;
      g.recordTradeOpened(nowMs: morningMs);
      g.recordTradeOpened(nowMs: morningMs + 60000);
      g.recordTradeOpened(nowMs: morningMs + 120000);
      final capBlocked = g.evaluateEntryGate(symbolToken: 'TOK2', nowMs: morningMs + 180000);
      expect(capBlocked.allowed, isFalse);
      expect(capBlocked.blockedReason, contains('DAILY CAP'));
      g.resetForTest();
    });
  });

  group('Step 5: Buyer Edge Filters (IVP/IVR Crush Shield, Max Pain Pin Veto, Short-Covering)', () {
    test('IV Percentile & IV Rank trigger IV-Crush Shield when IVP >= 80% over stored history', () {
      final hist = <double>[11.0, 12.0, 12.5, 13.0, 13.5, 14.0, 14.5, 15.0, 16.0, 18.0, 20.0, 22.0];
      final highRep = BuyerEdgeFiltersEngine.evaluateIvPercentile(
        currentAtmIvPct: 21.0,
        historicalDailyIvs: hist,
        atmVega: 12.0,
        atmDeltaAbs: 0.50,
      );
      expect(highRep.ivPercentile, isNotNull);
      expect(highRep.ivPercentile!, greaterThanOrEqualTo(80.0));
      expect(highRep.ivCrushRiskBlocked, isTrue);

      final cheapRep = BuyerEdgeFiltersEngine.evaluateIvPercentile(
        currentAtmIvPct: 12.2,
        historicalDailyIvs: hist,
        atmVega: 10.0,
        atmDeltaAbs: 0.52,
      );
      expect(cheapRep.ivCrushRiskBlocked, isFalse);
      expect(cheapRep.badge, contains('CHEAP IV'));
    });

    test('Max Pain pinning veto blocks 0-DTE pinned chop while Writer Short-Covering boosts breakout', () {
      final nowMs = DateTime.utc(2026, 12, 10, 6, 30).millisecondsSinceEpoch;
      StrikeRowSnapshot mkRow(int strike, int off, int ceOi, int peOi, int ceChg, int peChg) =>
          StrikeRowSnapshot(
            strike: strike,
            offset: off,
            ceSecurityId: 'C$strike',
            peSecurityId: 'P$strike',
            lotSize: 75,
            ceLtp: 60.0,
            peLtp: 58.0,
            ceOi: ceOi,
            peOi: peOi,
            ceOiChange15m: ceChg,
            peOiChange15m: peChg,
            ceVolume: 5000,
            peVolume: 5000,
            ceIv: 14.0,
            peIv: 14.2,
            ceDelta: 0.50,
            peDelta: -0.50,
            ceGamma: 0.002,
            peGamma: 0.002,
            ceTheta: -18.0,
            peTheta: -18.0,
            ceVega: 5.0,
            peVega: 5.0,
            source: 'TEST',
            exchangeTimestampMs: nowMs,
            receivedAtMs: nowMs,
          );

      final pinnedChain = [
        mkRow(25400, -2, 100000, 300000, 1000, 1000),
        mkRow(25450, -1, 150000, 350000, 1000, 1000),
        mkRow(25500, 0, 500000, 500000, 2000, 2000),
        mkRow(25550, 1, 350000, 150000, 1000, 1000),
        mkRow(25600, 2, 300000, 100000, 1000, 1000),
      ];
      final pinRep = BuyerEdgeFiltersEngine.evaluateMaxPainPinning(
        chainRows: pinnedChain,
        spot: 25505.0,
        expiryIso: '2026-12-10',
        signedSpotMom: 0.0001,
        nowMs: nowMs,
      );
      expect(pinRep.maxPainStrike, equals(25500));
      expect(pinRep.isPinnedTrap, isTrue);

      final coverChain = [
        mkRow(25450, -1, 120000, 250000, -25000, 15000),
        mkRow(25500, 0, 200000, 300000, -45000, 20000),
        mkRow(25550, 1, 180000, 150000, -20000, 5000),
      ];
      final scRep = BuyerEdgeFiltersEngine.evaluateWriterShortCovering(
        chainRows: coverChain,
        signedSpotMom: 0.0009,
        lookbackMinutes: 15,
      );
      expect(scRep.isCeCovering, isTrue);
      expect(scRep.confidenceBoostPct, greaterThanOrEqualTo(8.0));
    });
  });

  group('Step 6: Current Expiry Historical Backfill (1m OHLCV + Greeks Reconstruction)', () {
    test('Parses Angel One 1m historical candles and reconstructs BS IV/Greeks + premium deltas', () {
      final rawCandles = <List<dynamic>>[
        ['2026-12-09T09:15:00+05:30', 120.0, 126.5, 118.0, 125.0, 4500],
        ['2026-12-09T09:16:00+05:30', 125.0, 132.0, 124.0, 130.5, 6200],
      ];
      final parsed = ExpiryHistoricalBackfillEngine.parseAngelCandleRows(rawCandles);
      expect(parsed.length, equals(2));
      expect(parsed.first.close, closeTo(125.0, 0.01));

      final b0 = (parsed[0].timestampMs ~/ 60000) * 60000;
      final b1 = (parsed[1].timestampMs ~/ 60000) * 60000;
      const contract = ResolvedContract(
        securityId: '77001',
        tradingSymbol: 'NIFTY10DEC25500CE',
        index: UnderlyingIndex.nifty50,
        expiryIso: '2026-12-10',
        strike: 25500,
        optionType: OptionType.ce,
        lotSize: 75,
        exchangeSegment: 'NFO',
      );

      final enriched = ExpiryHistoricalBackfillEngine.buildEnrichedOptionSeries(
        contract: contract,
        optionCandles: parsed,
        spotCloseByMinuteMs: {b0: 25510.0, b1: 25535.0},
        fallbackSpot: 25500.0,
      );
      expect(enriched.bars.length, equals(2));
      expect(enriched.deltas.length, equals(2));
      expect(enriched.bars[1].delta, greaterThan(0.35));
      expect(enriched.bars[1].delta, lessThan(0.85));
      expect(enriched.deltas[1]['premium_delta'], closeTo(5.5, 0.01));
    });

    test('Builds valid IST weekday backfill window skipping weekends', () {
      // Monday 2026-12-07 10:30 IST = 05:00 UTC; 3 trading days back -> Thursday 2026-12-03
      final monUtc = DateTime.utc(2026, 12, 7, 5, 0);
      final win = ExpiryHistoricalBackfillEngine.buildIstDateWindow(
        tradingDaysBack: 3,
        nowUtcOverride: monUtc,
      );
      expect(win.fromIst, equals('2026-12-03 09:15'));
      expect(win.toIst, equals('2026-12-07 10:30'));
    });
  });

  group('Step 7: Silent-Bypass Custom MP3 Signal Sound Alerts', () {
    test('Config JSON round-trip preserves 4 custom MP3 slots, silent bypass & 4-8s clip clamp', () {
      final base = const SignalSoundAlertsConfig(
        masterEnabled: true,
        bypassSilentMode: true,
        vibrateOnAlert: true,
        maxClipDurationSec: 8,
      ).withUpdatedSlot(
        AlertSoundSlot.buyCe,
        const SoundSlotConfig(
          enabled: true,
          customFilePath: '/data/sadhu_alert_sounds/slot_buy_ce.mp3',
          customFileName: 'ce_rocket.mp3',
          durationMs: 5400,
        ),
      );
      final restored = SignalSoundAlertsConfig.fromJson(base.toJson());
      expect(restored.bypassSilentMode, isTrue);
      expect(restored.maxClipDurationSec, equals(8));
      expect(restored.slotConfig(AlertSoundSlot.buyCe).customFileName, equals('ce_rocket.mp3'));
      expect(restored.slotConfig(AlertSoundSlot.buyCe).hasCustomFile, isTrue);

      final clamped = restored.copyWith(maxClipDurationSec: 25);
      expect(clamped.maxClipDurationSec, equals(8));
      final clampedLow = restored.copyWith(maxClipDurationSec: 1);
      expect(clampedLow.maxClipDurationSec, equals(4));
    });

    test('Anti-spam deduplication suppresses repeated ticks & allows new events or expired cooldown', () {
      final eng = SignalSoundAlertEngine.instance;
      eng.resetForTest();
      final t0 = DateTime.utc(2026, 12, 9, 4, 30).millisecondsSinceEpoch;

      expect(
        eng.shouldFireAlert(slot: AlertSoundSlot.buyCe, eventSignature: 'NIFTY|25500|CE', nowMs: t0),
        isTrue,
      );
      eng.recordFiredForTest(AlertSoundSlot.buyCe, 'NIFTY|25500|CE', t0);

      // Same event within 90s cooldown => suppressed
      expect(
        eng.shouldFireAlert(slot: AlertSoundSlot.buyCe, eventSignature: 'NIFTY|25500|CE', nowMs: t0 + 30000),
        isFalse,
      );
      // Different strike after 12s => allowed
      expect(
        eng.shouldFireAlert(slot: AlertSoundSlot.buyCe, eventSignature: 'NIFTY|25550|CE', nowMs: t0 + 12000),
        isTrue,
      );
      // Same strike after 95s cooldown expires => allowed
      expect(
        eng.shouldFireAlert(slot: AlertSoundSlot.buyCe, eventSignature: 'NIFTY|25500|CE', nowMs: t0 + 95000),
        isTrue,
      );
      eng.resetForTest();
    });
  });

  group('Step 8: Kronos 1m/5m Candle-Close Scoring + Pre-Spike + Institutional Footprints', () {
    test('Kronos aggregates closed 5m bars, scores predictions & recalibrates Platt + Regime Trust', () {
      final baseMs = DateTime.utc(2026, 12, 9, 4, 0).millisecondsSinceEpoch;
      final bars1m = <OneMinEnrichedBar>[];
      for (int i = 0; i < 15; i++) {
        final p = 25500.0 + i * 3.0;
        bars1m.add(OneMinEnrichedBar(
          timestampMs: baseMs + i * 60000,
          contractId: 'SPOT_NIFTY',
          indexName: 'NIFTY 50',
          expiry: '2026-12-10',
          strike: 0,
          optionType: 'SPOT',
          strikeOffset: 0,
          underlyingSpot: p,
          open: p - 1.0,
          high: p + 2.0,
          low: p - 2.0,
          close: p,
          intervalVolume: 1200,
          absoluteOi: 0,
          delta: 1.0,
          gamma: 0.0,
          theta: 0.0,
          vega: 0.0,
        ));
      }
      final bars5m = KronosMiniEngine.aggregateClosed5mBars(bars1m);
      expect(bars5m.length, equals(3));

      // Score synthetic 1m + 5m predictions (high accuracy in EXPANSION_UP, poor in COMPRESSION)
      final scored = <KronosScoredRecord>[];
      for (int i = 0; i < 12; i++) {
        scored.add(KronosMiniEngine.scorePrediction(
          predId: 'P_UP_$i',
          indexName: 'NIFTY 50',
          timeframe: i.isEven ? '1m' : '5m',
          candleTsMs: baseMs + i * 60000,
          refClose: 25500.0,
          predDirection: 'BULLISH_BIAS',
          predClose: 25512.0,
          rawConfidence: 78.0,
          calibratedConfidence: 78.0,
          regimeTag: 'EXPANSION_UP',
          actualClose: i < 10 ? 25515.0 : 25492.0, // 10/12 hits
        ));
      }
      for (int i = 0; i < 10; i++) {
        scored.add(KronosMiniEngine.scorePrediction(
          predId: 'P_CHOP_$i',
          indexName: 'NIFTY 50',
          timeframe: '1m',
          candleTsMs: baseMs + (20 + i) * 60000,
          refClose: 25500.0,
          predDirection: 'BULLISH_BIAS',
          predClose: 25508.0,
          rawConfidence: 72.0,
          calibratedConfidence: 72.0,
          regimeTag: 'COMPRESSION',
          actualClose: i < 2 ? 25505.0 : 25490.0, // 2/10 hits
        ));
      }
      final cal = KronosMiniEngine.fitCalibrationFromScored(scored);
      expect(cal.totalScored, equals(22));
      expect(cal.scored5m, equals(6));
      expect(
        cal.trustForRegime('EXPANSION_UP'),
        greaterThan(cal.trustForRegime('COMPRESSION')),
      );
    });

    test('Hybrid Spike Detector & Pre-Spike Ignition Score identify fast option bursts cleanly', () {
      // 1m Flash Spike (+18 pts, 2.8x range, 2.4x vol)
      final flash = PreSpikeInstitutionalEngine.detectPremiumSpike(
        openPrem: 110.0,
        closePrem: 128.0,
        rangeRatio: 2.8,
        volRatio: 2.4,
      );
      expect(flash.is1mFlashSpike, isTrue);
      expect(flash.isSpike, isTrue);

      // Low-premium expiry 1m Flash Spike (+15% & +6 pts on ₹40 option)
      final expFlash = PreSpikeInstitutionalEngine.detectPremiumSpike(
        openPrem: 40.0,
        closePrem: 46.0,
        rangeRatio: 2.5,
        volRatio: 1.9,
      );
      expect(expFlash.is1mFlashSpike, isTrue);

      // Pre-Spike Ignition fingerprint (tight above VWAP, EMA6>EMA9, Vol 2.3x, ΔIV +0.9%, buyer imbalance)
      final ignition = PreSpikeInstitutionalEngine.computePreSpikeIgnitionScore(
        ema6: 105.0,
        ema9: 103.8,
        sessionVwap: 102.5,
        closePrem: 105.2,
        closesAboveVwap: 3,
        volRatio: 2.3,
        deltaIv: 0.9,
        bidAskImbalance: 0.32,
        rangeRatio: 1.3,
      );
      expect(ignition, greaterThanOrEqualTo(80.0));
    });

    test('InstitutionalFootprintEngine labels INST LONG & INST SHORT exact price points', () {
      final ts = DateTime.utc(2026, 12, 9, 5, 10).millisecondsSinceEpoch;
      final bullCandle = OptionCandleDeltaRecord(
        minuteBucketMs: ts,
        istDate: '2026-12-09',
        indexName: 'NIFTY 50',
        expiry: '2026-12-10',
        strike: 25500,
        optionType: 'CE',
        contractId: '77100',
        lotSize: 75,
        openPrem: 130.0,
        highPrem: 141.0,
        lowPrem: 129.0,
        closePrem: 140.0,
        premiumDelta: 10.0,
        premiumDeltaPct: 7.69,
        greekDelta: 0.54,
        gamma: 0.002,
        theta: -12.0,
        vega: 6.5,
        iv: 14.5,
        oiLots: 250000,
        oiDelta: 42000,
        volume: 120000,
        volumeDelta: 35000,
        bidAskImbalance: 0.35,
        spotClose: 25520.0,
        futuresClose: 25560.0,
        source: 'TEST',
      );
      final longPrint = PreSpikeInstitutionalEngine.detectInstitutionalFootprint(
        candle: bullCandle,
        volRatio: 2.8,
      );
      expect(longPrint, isNotNull);
      expect(longPrint!.type, equals(InstitutionalFootprintType.instLong));
      expect(longPrint.priceTag, contains('INST LONG @ ₹'));

      final bearCandle = OptionCandleDeltaRecord(
        minuteBucketMs: ts + 60000,
        istDate: '2026-12-09',
        indexName: 'NIFTY 50',
        expiry: '2026-12-10',
        strike: 25500,
        optionType: 'CE',
        contractId: '77100',
        lotSize: 75,
        openPrem: 140.0,
        highPrem: 142.0,
        lowPrem: 131.0,
        closePrem: 132.0,
        premiumDelta: -8.0,
        premiumDeltaPct: -5.71,
        greekDelta: 0.48,
        gamma: 0.002,
        theta: -12.0,
        vega: 6.5,
        iv: 14.1,
        oiLots: 300000,
        oiDelta: 50000,
        volume: 160000,
        volumeDelta: 40000,
        bidAskImbalance: -0.40,
        spotClose: 25495.0,
        futuresClose: 25530.0,
        source: 'TEST',
      );
      final shortPrint = PreSpikeInstitutionalEngine.detectInstitutionalFootprint(
        candle: bearCandle,
        volRatio: 3.1,
      );
      expect(shortPrint, isNotNull);
      expect(shortPrint!.type, equals(InstitutionalFootprintType.instShort));
      expect(shortPrint.priceTag, contains('INST SHORT @ ₹'));
    });
  });

  group('Step 9: Monthly Expiry Institutional Tracker (Chain + Futures + NSE Cycle)', () {
    test('Resolves Current Monthly Expiry cleanly across weekly and next-month calendars', () {
      expect(
        MonthlyInstitutionalTrackerEngine.resolveCurrentMonthlyExpiry([
          '2026-12-10',
          '2026-12-17',
          '2026-12-24',
          '2026-12-31',
          '2027-01-28',
        ]),
        equals('2026-12-31'),
      );
      expect(
        MonthlyInstitutionalTrackerEngine.resolveCurrentMonthlyExpiry([
          '2027-01-07',
          '2027-01-28',
          '2027-02-25',
        ]),
        equals('2027-01-28'),
      );
    });

    test('Classifies Monthly Strike CE/PE Long vs Short Add-On, Continue & Reduce accurately', () {
      // Heavy PE OI jump (+35k) while PE premium drops => PE SHORT ADD-ON (Institutional Support Floor = Bullish)
      final peShort = MonthlyInstitutionalTrackerEngine.classifyMonthlyStrike(
        strike: 25500,
        optionType: 'PE',
        currentOiLots: 435000,
        baselineOiLots: 400000,
        currentLtp: 185.0,
        baselineLtp: 210.0,
      );
      expect(peShort.positioningTag, equals('PE SHORT ADD-ON'));
      expect(peShort.directionalBias, equals('BULLISH'));

      // Heavy CE OI drop (-40k) while CE premium jumps => CE COVERING (REDUCE) (Bullish)
      final ceCover = MonthlyInstitutionalTrackerEngine.classifyMonthlyStrike(
        strike: 25600,
        optionType: 'CE',
        currentOiLots: 310000,
        baselineOiLots: 350000,
        currentLtp: 245.0,
        baselineLtp: 215.0,
      );
      expect(ceCover.positioningTag, equals('CE COVERING (REDUCE)'));
      expect(ceCover.directionalBias, equals('BULLISH'));

      // Heavy CE OI jump (+50k) while CE premium rises => CE LONG ADD-ON (Bullish)
      final ceLong = MonthlyInstitutionalTrackerEngine.classifyMonthlyStrike(
        strike: 25500,
        optionType: 'CE',
        currentOiLots: 300000,
        baselineOiLots: 250000,
        currentLtp: 260.0,
        baselineLtp: 230.0,
      );
      expect(ceLong.positioningTag, equals('CE LONG ADD-ON'));
      expect(ceLong.directionalBias, equals('BULLISH'));
    });

    test('Computes exact multi-day NSE Participant FII Call/Put Long/Short cycle shifts & verdict', () {
      final hist = <Map<String, dynamic>>[
        {
          'ist_date': '2026-12-01',
          'participant': 'FII',
          'fut_index_long': 100000,
          'fut_index_short': 120000,
          'opt_call_long': 350000,
          'opt_call_short': 320000,
          'opt_put_long': 300000,
          'opt_put_short': 500000,
        },
        {
          'ist_date': '2026-12-08',
          'participant': 'FII',
          'fut_index_long': 125000,
          'fut_index_short': 110000,
          'opt_call_long': 374000,
          'opt_call_short': 300000,
          'opt_put_long': 290000,
          'opt_put_short': 533000,
        },
        {
          'ist_date': '2026-12-09',
          'participant': 'FII',
          'fut_index_long': 142000,
          'fut_index_short': 102000,
          'opt_call_long': 412000,
          'opt_call_short': 276000,
          'opt_put_long': 280000,
          'opt_put_short': 585000,
        },
      ];

      final shift = MonthlyInstitutionalTrackerEngine.computeParticipantCycleShift(
        participantKey: 'FII',
        historyRowsOldestFirst: hist,
      );
      expect(shift, isNotNull);
      expect(shift!.trackedDays, equals(3));
      expect(shift.delta1dCallLong, equals(38000));
      expect(shift.delta1dPutShort, equals(52000));
      expect(shift.delta1dCallShort, equals(-24000));
      expect(shift.deltaCycleCallLong, equals(62000));
      expect(shift.postureLabel, equals('ADDING BULLISH'));
    });
  });

  group('Step 10: Precision Fixes (Kronos Directional-Only, Balanced Sadhu ML, VWAP+EMA Backtest)', () {
    test('Kronos separates Directional-Only Hit-Rate from NEUTRAL predictions (zero inflation)', () {
      final baseMs = DateTime.utc(2026, 12, 10, 4, 0).millisecondsSinceEpoch;
      final scored = <KronosScoredRecord>[
        // 10 flat NEUTRAL hits that used to inflate overall accuracy to ~90%
        for (int i = 0; i < 10; i++)
          KronosMiniEngine.scorePrediction(
            predId: 'N_$i',
            indexName: 'NIFTY 50',
            timeframe: '1m',
            candleTsMs: baseMs + i * 60000,
            refClose: 25500.0,
            predDirection: 'NEUTRAL',
            predClose: 25500.0,
            rawConfidence: 52.0,
            calibratedConfidence: 52.0,
            regimeTag: 'COMPRESSION',
            actualClose: 25501.0,
          ),
        // 4 real directional calls: 3 hits, 1 miss => exact 75.0% directional hit-rate
        for (int i = 0; i < 4; i++)
          KronosMiniEngine.scorePrediction(
            predId: 'D_$i',
            indexName: 'NIFTY 50',
            timeframe: '1m',
            candleTsMs: baseMs + (20 + i) * 60000,
            refClose: 25500.0,
            predDirection: 'BULLISH_BIAS',
            predClose: 25510.0,
            rawConfidence: 76.0,
            calibratedConfidence: 76.0,
            regimeTag: 'EXPANSION_UP',
            actualClose: i < 3 ? 25512.0 : 25488.0,
          ),
      ];
      final cal = KronosMiniEngine.fitCalibrationFromScored(scored);
      expect(cal.neutralScoredCount, equals(10));
      expect(cal.directionalScored1m, equals(4));
      expect(cal.directionalHitRate1mPct, closeTo(75.0, 0.1));
      expect(cal.directionalHitRate1mPct, lessThan(cal.hitRate1mPct));
    });

    test('SadhuMlEngine uses class-balanced weights & reports true Balanced Accuracy on imbalanced data', () {
      final feats = <List<double>>[];
      final labels = <int>[];
      // 90% negative, 10% positive (where positive correlates strongly with feature[0] > 0.08)
      for (int i = 0; i < 100; i++) {
        final isPos = (i % 10 == 0);
        feats.add([
          isPos ? 0.14 : -0.02,
          isPos ? 0.005 : -0.001,
          isPos ? 0.30 : -0.05,
          0.0,
          0.15,
          0.52,
          0.003,
        ]);
        labels.add(isPos ? 1 : 0);
      }
      final rep = SadhuMlEngine.instance.trainOnRealDataset(
        features: feats,
        labels: labels,
      );
      expect(rep.trained, isTrue);
      expect(rep.positiveRatePct, closeTo(10.0, 0.5));
      expect(rep.oosBalancedAccPct, greaterThan(60.0));
    });

    test('VWAP+EMA Price-Action Backtest Mode executes realistic trades on OI=0 backfilled bars', () {
      final baseMs = DateTime.utc(2026, 12, 9, 3, 50).millisecondsSinceEpoch; // 09:20 IST
      final bars = <OneMinEnrichedBar>[];
      for (int i = 0; i < 45; i++) {
        final ts = baseMs + i * 60000;
        final spot = 25500.0 + i * 3.0;
        bars.add(OneMinEnrichedBar(
          timestampMs: ts,
          contractId: 'SPOT_NIFTY',
          indexName: 'NIFTY 50',
          expiry: '2026-12-10',
          strike: 0,
          optionType: 'SPOT',
          strikeOffset: 0,
          underlyingSpot: spot,
          open: spot - 1.5,
          high: spot + 2.5,
          low: spot - 2.0,
          close: spot,
          intervalVolume: 1500,
          absoluteOi: 0,
          delta: 1.0,
          gamma: 0.0,
          theta: 0.0,
          vega: 0.0,
        ));
        // Backfilled CE bar with absoluteOi == 0 & oiChange15m == null (Angel historical API format!)
        final cePx = i < 10 ? (100.0 - i * 0.4) : (96.0 + (i - 10) * 2.2);
        bars.add(OneMinEnrichedBar(
          timestampMs: ts,
          contractId: 'CE_25500',
          indexName: 'NIFTY 50',
          expiry: '2026-12-10',
          strike: 25500,
          optionType: 'CE',
          strikeOffset: 0,
          underlyingSpot: spot,
          open: cePx - 0.8,
          high: cePx + 1.5,
          low: cePx - 1.2,
          close: cePx,
          intervalVolume: 2200,
          absoluteOi: 0,
          iv: 14.5,
          delta: 0.52,
          gamma: 0.002,
          theta: -12.0,
          vega: 6.0,
        ));
        final pePx = i < 10 ? (100.0 + i * 0.3) : (103.0 - (i - 10) * 1.4).clamp(12.0, 200.0).toDouble();
        bars.add(OneMinEnrichedBar(
          timestampMs: ts,
          contractId: 'PE_25500',
          indexName: 'NIFTY 50',
          expiry: '2026-12-10',
          strike: 25500,
          optionType: 'PE',
          strikeOffset: 0,
          underlyingSpot: spot,
          open: pePx + 0.5,
          high: pePx + 1.0,
          low: pePx - 1.0,
          close: pePx,
          intervalVolume: 1800,
          absoluteOi: 0,
          iv: 14.8,
          delta: -0.48,
          gamma: 0.002,
          theta: -12.0,
          vega: 6.0,
        ));
      }

      // 1) Strict OI mode returns 0 trades because backfilled bars have OI=0
      final strictRep = BacktestEngine.runRealisticBacktest(
        index: UnderlyingIndex.nifty50,
        bars: bars,
        riskConfig: const RiskConfig(),
        startingCapital: 100000.0,
        lotSize: 75,
        outOfSampleOnly: false,
        priceActionVwapMode: false,
      );
      expect(strictRep.totalTrades, equals(0));

      // 2) VWAP+EMA Backfill mode executes real trades with full T12 charges on the same OI=0 history!
      final paRep = BacktestEngine.runRealisticBacktest(
        index: UnderlyingIndex.nifty50,
        bars: bars,
        riskConfig: const RiskConfig(),
        startingCapital: 100000.0,
        lotSize: 75,
        outOfSampleOnly: false,
        priceActionVwapMode: true,
      );
      expect(paRep.totalTrades, greaterThan(0));
      expect(paRep.totalCharges, greaterThan(0.0));
    });
  });

  group('Step 11: TradingView Option Premium Chart (1m/3m/5m, VWAP/6E/9E, Auto S/R) & Radar Timestamps', () {
    test('OptionVwapEmaEngine aggregates 1m bars into 3m/5m & matches computeOverlaySeries with VWAP/EMA snapshot', () {
      final baseMs = DateTime.utc(2026, 12, 10, 3, 45).millisecondsSinceEpoch; // 09:15 IST
      final bars1m = <SessionOptionBar>[];
      for (int i = 0; i < 15; i++) {
        final p = 100.0 + i * 1.5;
        bars1m.add(SessionOptionBar(
          minuteBucketMs: baseMs + i * 60000,
          open: p - 0.5,
          high: p + 1.2,
          low: p - 1.0,
          close: p,
          barVolume: 1000 + i * 100,
        ));
      }
      final bars3m = OptionVwapEmaEngine.aggregateBars(bars1m, 3);
      final bars5m = OptionVwapEmaEngine.aggregateBars(bars1m, 5);
      expect(bars3m.length, equals(5));
      expect(bars5m.length, equals(3));
      expect(bars5m.first.open, closeTo(bars1m.first.open, 0.001));
      expect(bars5m.first.close, closeTo(bars1m[4].close, 0.001));

      final snap = OptionVwapEmaEngine.computeFromSessionBars(
        bars: bars1m,
        liveLtp: 122.5,
      );
      final series = OptionVwapEmaEngine.computeOverlaySeries(
        bars: bars1m,
        liveLtp: 122.5,
      );
      expect(series.vwap.length, equals(15));
      expect(series.vwap.last, closeTo(snap.sessionVwap, 0.01));
      expect(series.ema6.last, closeTo(snap.ema6, 0.01));
      expect(series.ema9.last, closeTo(snap.ema9, 0.01));
    });

    test('OptionPremiumChartMath detects horizontal Swing Support & Resistance levels cleanly', () {
      final baseMs = DateTime.utc(2026, 12, 10, 4, 0).millisecondsSinceEpoch;
      final prices = [100.0, 104.0, 112.0, 105.0, 98.0, 94.0, 99.0, 108.0, 115.0, 107.0, 96.0, 103.0];
      final bars = <SessionOptionBar>[
        for (int i = 0; i < prices.length; i++)
          SessionOptionBar(
            minuteBucketMs: baseMs + i * 60000,
            open: prices[i] - 0.5,
            high: prices[i] + 1.5,
            low: prices[i] - 1.5,
            close: prices[i],
            barVolume: 1500,
          ),
      ];
      final sr = OptionPremiumChartMath.detectHorizontalSR(bars);
      expect(sr.resistances, isNotEmpty);
      expect(sr.supports, isNotEmpty);
      expect(sr.resistances.first, greaterThanOrEqualTo(110.0));
      expect(sr.supports.first, lessThanOrEqualTo(98.0));
    });

    test('PreSpikeInstitutionalCard formats IST time, live freshness age & flags stale >= 15m', () {
      final tEvent = DateTime.utc(2026, 12, 10, 7, 1).millisecondsSinceEpoch; // 12:31 IST
      final fresh = PreSpikeInstitutionalCard.formatIstTimeAndAge(tEvent, tEvent + 2 * 60000);
      expect(fresh.istTime, equals('12:31 IST'));
      expect(fresh.ageText, equals('2m ago'));
      expect(fresh.isStale, isFalse);

      final stale = PreSpikeInstitutionalCard.formatIstTimeAndAge(tEvent, tEvent + 18 * 60000);
      expect(stale.istTime, equals('12:31 IST'));
      expect(stale.ageText, equals('18m ago'));
      expect(stale.isStale, isTrue);
    });
  });

  group('Step 12: Williams Fractals (25L/2R), Kronos Instant Hydration & Index Spot Chart Math', () {
    test('WilliamsFractalEngine detects exact 25-left Swing High & Swing Low with 2-bar confirmation', () {
      final baseMs = DateTime.utc(2026, 12, 11, 3, 45).millisecondsSinceEpoch;
      final bars = <SessionOptionBar>[];
      // Build 60 bars: steady rise to major Swing High at index 28 (25800), drop to major Swing Low at index 55 (25520)
      for (int i = 0; i < 60; i++) {
        double p;
        if (i <= 28) {
          p = 25600.0 + (i * 7.0); // peaks at 25796 at i=28
        } else if (i <= 55) {
          p = 25796.0 - ((i - 28) * 10.0); // bottoms at 25526 at i=55
        } else {
          p = 25526.0 + ((i - 55) * 8.0); // confirms swing low with 4 bars to right
        }
        bars.add(SessionOptionBar(
          minuteBucketMs: baseMs + i * 60000,
          open: p - 1.0,
          high: p + 3.0,
          low: p - 3.0,
          close: p,
          barVolume: 2000,
        ));
      }

      final wf = WilliamsFractalEngine.detect(bars, leftBars: 25, rightBars: 2);
      expect(wf.effectiveLeftBars, equals(25));
      expect(wf.lastSwingHigh, isNotNull);
      expect(wf.lastSwingHigh!.barIndex, equals(28));
      expect(wf.lastSwingLow, isNotNull);
      expect(wf.lastSwingLow!.barIndex, equals(55));
      expect(wf.resistanceLevels.first, closeTo(25799.0, 0.5));
      expect(wf.supportLevels.first, closeTo(25523.0, 0.5));
    });

    test('IndexSpotChartMath computes Previous Day High (PDH) & Low (PDL) accurately across IST dates', () {
      final day1Base = DateTime.utc(2026, 12, 10, 4, 0).millisecondsSinceEpoch; // 10 Dec IST
      final day2Base = DateTime.utc(2026, 12, 11, 4, 0).millisecondsSinceEpoch; // 11 Dec IST
      final bars = <SessionOptionBar>[
        SessionOptionBar(minuteBucketMs: day1Base, open: 25600, high: 25740, low: 25580, close: 25700, barVolume: 1000),
        SessionOptionBar(minuteBucketMs: day1Base + 60000, open: 25700, high: 25785, low: 25540, close: 25690, barVolume: 1000),
        SessionOptionBar(minuteBucketMs: day2Base, open: 25680, high: 25710, low: 25650, close: 25695, barVolume: 1000),
        SessionOptionBar(minuteBucketMs: day2Base + 60000, open: 25695, high: 25720, low: 25660, close: 25705, barVolume: 1000),
        SessionOptionBar(minuteBucketMs: day2Base + 120000, open: 25705, high: 25730, low: 25670, close: 25715, barVolume: 1000),
      ];
      final pd = IndexSpotChartMath.computePreviousDayHighLow(bars);
      expect(pd.pdh, closeTo(25785.0, 0.01));
      expect(pd.pdl, closeTo(25540.0, 0.01));
    });

    test('KronosMiniEngine restores persisted 1m & 5m verdicts from SQLite rows on instant reopen', () {
      final ts = DateTime.utc(2026, 12, 11, 5, 30).millisecondsSinceEpoch;
      final restored = KronosMiniEngine.buildVerdictFromDbRow({
        'index_name': 'NIFTY 50',
        'timeframe': '5m',
        'candle_ts_ms': ts,
        'ref_close': 25680.0,
        'pred_direction': 'BULLISH_BIAS',
        'pred_close': 25702.5,
        'raw_confidence': 74.0,
        'calibrated_confidence': 69.5,
        'regime_tag': 'EXPANSION_UP',
        'native_onnx': 1,
      });
      expect(restored, isNotNull);
      expect(restored!.index, equals(UnderlyingIndex.nifty50));
      expect(restored.timeframe, equals('5m'));
      expect(restored.bias, equals(KronosMiniBias.bullish));
      expect(restored.confidencePct, closeTo(69.5, 0.1));
      expect(restored.nativeForecast?.predClose, closeTo(25702.5, 0.1));
    });
  });

  group('Step 13: Smart Incremental Candle Fetcher (Watermark Delta, Zero Re-Fetch)', () {
    test('Skips already up-to-date contracts with 0 fetch windows & fetches ONLY new tail delta after 1 hour', () {
      final fromMs = ExpiryHistoricalBackfillEngine.parseIstQueryTimeToMs('2026-12-07 09:15');
      final storedMax1225 = ExpiryHistoricalBackfillEngine.parseIstQueryTimeToMs('2026-12-11 12:25');
      final now1226 = ExpiryHistoricalBackfillEngine.parseIstQueryTimeToMs('2026-12-11 12:26');
      final now1325 = ExpiryHistoricalBackfillEngine.parseIstQueryTimeToMs('2026-12-11 13:25');

      // 1) Already stored up to 12:25 & requested up to 12:26 (1m diff < 2m tolerance) => 0 API calls!
      final noneNeeded = ExpiryHistoricalBackfillEngine.computeIncrementalFetchWindows(
        reqFromMs: fromMs,
        reqToMs: now1226,
        storedMinTsMs: fromMs,
        storedMaxTsMs: storedMax1225,
        storedCount: 1500,
      );
      expect(noneNeeded, isEmpty);

      // 2) 1 hour later (13:25 IST) => fetches ONLY 12:26 -> 13:25 (never re-fetches 5 days!)
      final tailOnly = ExpiryHistoricalBackfillEngine.computeIncrementalFetchWindows(
        reqFromMs: fromMs,
        reqToMs: now1325,
        storedMinTsMs: fromMs,
        storedMaxTsMs: storedMax1225,
        storedCount: 1500,
      );
      expect(tailOnly.length, equals(1));
      expect(tailOnly.first.kind, equals('NEW_DELTA'));
      expect(tailOnly.first.fromIst, equals('2026-12-11 12:26'));
      expect(tailOnly.first.toIst, equals('2026-12-11 13:25'));

      // 3) User previously had Today only, now asks for 5d => fetches ONLY older gap + new delta (skips middle!)
      final todayOpen = ExpiryHistoricalBackfillEngine.parseIstQueryTimeToMs('2026-12-11 09:15');
      final bothGaps = ExpiryHistoricalBackfillEngine.computeIncrementalFetchWindows(
        reqFromMs: fromMs,
        reqToMs: now1325,
        storedMinTsMs: todayOpen,
        storedMaxTsMs: storedMax1225,
        storedCount: 190,
      );
      expect(bothGaps.length, equals(2));
      expect(bothGaps[0].kind, equals('OLDER_GAP'));
      expect(bothGaps[0].fromIst, equals('2026-12-07 09:15'));
      expect(bothGaps[0].toIst, equals('2026-12-11 09:14'));
      expect(bothGaps[1].kind, equals('NEW_DELTA'));
      expect(bothGaps[1].fromIst, equals('2026-12-11 12:26'));
      expect(bothGaps[1].toIst, equals('2026-12-11 13:25'));
    });

    test('formatIstQueryTime & parseIstQueryTimeToMs round-trip exact IST minute timestamps', () {
      const s = '2026-12-11 13:25';
      final ms = ExpiryHistoricalBackfillEngine.parseIstQueryTimeToMs(s);
      expect(ms, greaterThan(0));
      expect(ExpiryHistoricalBackfillEngine.formatIstQueryTime(ms), equals(s));
    });
  });

  group('Step 14: Auto Multi-Timeframe S/R Zones (Pineify 1:1 Port — ATR Zones, Clustering & Flips)', () {
    test('Detects non-repainting MTF S/R zones, merges close pivots, tracks touches & flips polarity on breakout', () {
      final baseMs = DateTime.utc(2026, 12, 11, 3, 45).millisecondsSinceEpoch; // 09:15 IST
      final bars = <SessionOptionBar>[];

      // Build 120 realistic 1m bars oscillating between Support ~100 and Resistance ~120,
      // then breaking out strongly above 120 to ~132 to trigger a Resistance -> SUP Flip!
      for (int i = 0; i < 120; i++) {
        double p;
        if (i < 95) {
          // 3 swings between 100 and 120 (period ~30 bars => creates 1m & 5m pivots)
          final wave = math.sin((i / 30.0) * 2.0 * math.pi);
          p = 110.0 + wave * 10.0;
        } else {
          // Clean breakout above 120 resistance zone
          p = 120.0 + (i - 94) * 0.6;
        }
        bars.add(SessionOptionBar(
          minuteBucketMs: baseMs + i * 60000,
          open: p - 0.3,
          high: p + 0.9,
          low: p - 0.9,
          close: p,
          barVolume: 1800,
        ));
      }

      final analysis = MtfSrZonesEngine.analyze(
        bars1m: bars,
        chartTfMinutes: 1,
        isIndexSpot: false,
      );
      expect(analysis.latestAtr, greaterThan(0.5));
      expect(analysis.activeTfTags, containsAll(['1m', '5m']));
      // After breaking above 120, the former ~120 resistance flips into a Support zone!
      expect(analysis.supportZones, isNotEmpty);
      expect(analysis.supportZones.length, lessThanOrEqualTo(3));
      expect(analysis.resistanceZones.length, lessThanOrEqualTo(3));
      expect(analysis.supportZones.any((z) => z.flipped), isTrue);
      expect(analysis.nearestSupport, isNotNull);
    });

    test('mergeHistoryAndLiveBars combines multi-day SQLite history with live session bars (live wins)', () {
      final t0 = DateTime.utc(2026, 12, 10, 4, 0).millisecondsSinceEpoch;
      final t1 = DateTime.utc(2026, 12, 11, 4, 0).millisecondsSinceEpoch;
      final db = [
        SessionOptionBar(minuteBucketMs: t0, open: 100, high: 105, low: 98, close: 103, barVolume: 500),
        SessionOptionBar(minuteBucketMs: t1, open: 110, high: 112, low: 109, close: 111, barVolume: 600),
      ];
      final live = [
        SessionOptionBar(minuteBucketMs: t1, open: 110, high: 115, low: 109, close: 114.5, barVolume: 950),
        SessionOptionBar(minuteBucketMs: t1 + 60000, open: 114.5, high: 118, low: 114, close: 117, barVolume: 1200),
      ];
      final merged = MtfSrZonesEngine.mergeHistoryAndLiveBars(db, live);
      expect(merged.length, equals(3));
      expect(merged[0].minuteBucketMs, equals(t0));
      expect(merged[1].close, closeTo(114.5, 0.01)); // live overwrote matching timestamp
      expect(merged[2].close, closeTo(117.0, 0.01));
    });
  });

  group('Step 15: 5 Essential Quant Upgrades (Parity, IV Skew, Gamma/Theta, ES95 & Deflated Sharpe)', () {
    test('Put-Call Parity detects clean pricing & flags cross-strike stale-quote parity violations', () {
      final tYears = 5.0 / 365.0;
      final disc = math.exp(-0.065 * tYears);
      const spot = 25500.0;

      // Clean parity chain across ATM-1, ATM, ATM+1
      final cleanRows = [
        StrikeRowSnapshot(
          strike: 25450,
          offset: -1,
          ceSecurityId: '1',
          peSecurityId: '2',
          ceTradingSymbol: 'CE',
          peTradingSymbol: 'PE',
          lotSize: 75,
          ceLtp: 185.0,
          peLtp: 185.0 - (spot - 25450 * disc),
          ceOi: 1000,
          peOi: 1000,
          ceVolume: 100,
          peVolume: 100,
          ceIv: 14.2,
          peIv: 16.5,
          ceDelta: 0.55,
          peDelta: -0.45,
          ceGamma: 0.0012,
          peGamma: 0.0012,
          ceTheta: -14.0,
          peTheta: -14.0,
          ceVega: 7.0,
          peVega: 7.0,
          source: 'TEST',
          exchangeTimestampMs: 0,
          receivedAtMs: 0,
        ),
        StrikeRowSnapshot(
          strike: 25500,
          offset: 0,
          ceSecurityId: '3',
          peSecurityId: '4',
          ceTradingSymbol: 'CE',
          peTradingSymbol: 'PE',
          lotSize: 75,
          ceLtp: 155.0,
          peLtp: 155.0 - (spot - 25500 * disc),
          ceOi: 1000,
          peOi: 1000,
          ceVolume: 100,
          peVolume: 100,
          ceIv: 13.8,
          peIv: 14.0,
          ceDelta: 0.50,
          peDelta: -0.50,
          ceGamma: 0.0014,
          peGamma: 0.0014,
          ceTheta: -15.0,
          peTheta: -15.0,
          ceVega: 7.5,
          peVega: 7.5,
          source: 'TEST',
          exchangeTimestampMs: 0,
          receivedAtMs: 0,
        ),
        StrikeRowSnapshot(
          strike: 25550,
          offset: 1,
          ceSecurityId: '5',
          peSecurityId: '6',
          ceTradingSymbol: 'CE',
          peTradingSymbol: 'PE',
          lotSize: 75,
          ceLtp: 130.0,
          peLtp: 130.0 - (spot - 25550 * disc),
          ceOi: 1000,
          peOi: 1000,
          ceVolume: 100,
          peVolume: 100,
          ceIv: 12.8,
          peIv: 13.5,
          ceDelta: 0.44,
          peDelta: -0.56,
          ceGamma: 0.0012,
          peGamma: 0.0012,
          ceTheta: -14.0,
          peTheta: -14.0,
          ceVega: 7.0,
          peVega: 7.0,
          source: 'TEST',
          exchangeTimestampMs: 0,
          receivedAtMs: 0,
        ),
      ];

      final ok = QuantEdgeAnalyticsEngine.computePutCallParity(
        spot: spot,
        timeToExpiryYears: tYears,
        chainRows: cleanRows,
      );
      expect(ok.isQuoteSanityAlert, isFalse);
      expect(ok.statusLabel, equals('PARITY OK'));
      expect(ok.crossStrikeDispersionPts, lessThan(1.0));

      // IV Smile & Skew check (OTM Put IV 16.5% vs OTM Call IV 12.8% => +3.7v PUT SKEW)
      final smile = QuantEdgeAnalyticsEngine.computeIvSmileAndSkew(chainRows: cleanRows);
      expect(smile.skewPts, greaterThan(2.0));
      expect(smile.regimeLabel, equals('PUT SKEW (CRASH HEDGE)'));

      // Corrupt 25550 CE quote by +30 pts => model-free cross-strike dispersion triggers QUOTE SANITY ALERT!
      final brokenRows = [
        cleanRows[0],
        cleanRows[1],
        StrikeRowSnapshot(
          strike: 25550,
          offset: 1,
          ceSecurityId: '5',
          peSecurityId: '6',
          ceTradingSymbol: 'CE',
          peTradingSymbol: 'PE',
          lotSize: 75,
          ceLtp: 160.0, // +30 pt bad tick!
          peLtp: cleanRows[2].peLtp,
          ceOi: 1000,
          peOi: 1000,
          ceVolume: 100,
          peVolume: 100,
          ceDelta: 0.44,
          peDelta: -0.56,
          ceGamma: 0.0012,
          peGamma: 0.0012,
          ceTheta: -14.0,
          peTheta: -14.0,
          ceVega: 7.0,
          peVega: 7.0,
          source: 'TEST',
          exchangeTimestampMs: 0,
          receivedAtMs: 0,
        ),
      ];
      final bad = QuantEdgeAnalyticsEngine.computePutCallParity(
        spot: spot,
        timeToExpiryYears: tYears,
        chainRows: brokenRows,
      );
      expect(bad.isQuoteSanityAlert, isTrue);
      expect(bad.statusLabel, equals('QUOTE SANITY ALERT'));
    });

    test('Gamma vs Theta distinguishes high Realized Vol (GAMMA EDGE +) vs sluggish chop (THETA BLEED)', () {
      final baseMs = DateTime.utc(2026, 12, 11, 4, 0).millisecondsSinceEpoch;
      final highVolBars = <OneMinEnrichedBar>[];
      final lowVolBars = <OneMinEnrichedBar>[];
      double pHi = 25500.0;
      double pLo = 25500.0;
      for (int i = 0; i < 40; i++) {
        pHi += (i.isEven ? 24.0 : -18.0); // sharp realized moves (~28-35% RV)
        pLo += (i.isEven ? 2.0 : -1.8);   // dead chop (~3-4% RV)
        highVolBars.add(OneMinEnrichedBar(
          timestampMs: baseMs + i * 60000,
          contractId: 'SPOT_NIFTY',
          indexName: 'NIFTY 50',
          expiry: '2026-12-15',
          strike: 0,
          optionType: 'SPOT',
          strikeOffset: 0,
          underlyingSpot: pHi,
          open: pHi,
          high: pHi + 5,
          low: pHi - 5,
          close: pHi,
          intervalVolume: 1000,
          absoluteOi: 0,
          delta: 1.0,
          gamma: 0.0,
          theta: 0.0,
          vega: 0.0,
        ));
        lowVolBars.add(OneMinEnrichedBar(
          timestampMs: baseMs + i * 60000,
          contractId: 'SPOT_NIFTY',
          indexName: 'NIFTY 50',
          expiry: '2026-12-15',
          strike: 0,
          optionType: 'SPOT',
          strikeOffset: 0,
          underlyingSpot: pLo,
          open: pLo,
          high: pLo + 1,
          low: pLo - 1,
          close: pLo,
          intervalVolume: 1000,
          absoluteOi: 0,
          delta: 1.0,
          gamma: 0.0,
          theta: 0.0,
          vega: 0.0,
        ));
      }

      final gammaEdge = QuantEdgeAnalyticsEngine.computeGammaVsTheta(
        spot: pHi,
        atmIvPct: 14.0,
        chainRows: const [],
        spotBars: highVolBars,
      );
      expect(gammaEdge.regimeLabel, equals('GAMMA EDGE +'));
      expect(gammaEdge.rvIvRatio, greaterThan(1.10));

      final thetaBleed = QuantEdgeAnalyticsEngine.computeGammaVsTheta(
        spot: pLo,
        atmIvPct: 16.0,
        chainRows: const [],
        spotBars: lowVolBars,
      );
      expect(thetaBleed.regimeLabel, equals('THETA BLEED'));
      expect(thetaBleed.rvIvRatio, lessThan(0.85));
    });

    test('VaR vs Expected Shortfall (ES95 >= VaR95) & Deflated Sharpe catches Overfit vs Robust strategies', () {
      // 1) Fat-tailed losing/noisy strategy tested across N=50 trials => ES95 > VaR95 and OVERFIT RISK
      final noisyLogs = <Map<String, dynamic>>[
        for (int i = 0; i < 18; i++) {'netPnl': i.isEven ? 600.0 : -550.0},
        {'netPnl': -2500.0},
        {'netPnl': -7500.0}, // fat tail beyond 95% VaR!
      ];
      final badRep = QuantEdgeAnalyticsEngine.computeTailRiskAndOverfitting(
        tradeLogs: noisyLogs,
        startingCapitalInr: 100000.0,
        trialsTested: 50,
      );
      expect(badRep.expectedShortfall95Inr, greaterThanOrEqualTo(badRep.var95Inr));
      expect(badRep.verdictLabel, equals('OVERFIT RISK'));

      // 2) Strong consistent edge across 40 trades even after N=10 trials haircut => ROBUST EDGE
      final strongLogs = <Map<String, dynamic>>[
        for (int i = 0; i < 40; i++) {'netPnl': (i % 4 == 0) ? -450.0 : 1200.0},
      ];
      final goodRep = QuantEdgeAnalyticsEngine.computeTailRiskAndOverfitting(
        tradeLogs: strongLogs,
        startingCapitalInr: 100000.0,
        trialsTested: 10,
      );
      expect(goodRep.observedAnnualSharpe, greaterThan(goodRep.expectedMaxLuckSharpe));
      expect(goodRep.deflatedSharpeProbPct, greaterThanOrEqualTo(80.0));
      expect(goodRep.verdictLabel, equals('ROBUST EDGE'));
    });
  });

  group('Step 16: Microstructure & Vol Surface (Kyle Lambda, Glosten-Milgrom, Sqrt Law, Roll, Term, GARCH, Local VIX, OU & Pair Z)', () {
    test('Kyle Lambda detects sudden informed institutional impact jump', () {
      final baseMs = DateTime.utc(2026, 12, 11, 4, 0).millisecondsSinceEpoch;
      final optBars = <SessionOptionBar>[];
      // 20 calm baseline bars: ~0.4% move on 5000 vol
      for (int i = 0; i < 20; i++) {
        optBars.add(SessionOptionBar(
          minuteBucketMs: baseMs + i * 60000,
          open: 100.0,
          high: 100.6,
          low: 99.6,
          close: i.isEven ? 100.4 : 99.6,
          barVolume: 5000,
        ));
      }
      // 5 informed breakout bars: +3.5% move on thin 1500 vol -> high lambda & positive signed flow!
      for (int i = 20; i < 25; i++) {
        optBars.add(SessionOptionBar(
          minuteBucketMs: baseMs + i * 60000,
          open: 100.0,
          high: 104.0,
          low: 99.8,
          close: 103.5,
          barVolume: 1500,
        ));
      }
      final kl = MicrostructureVolEngine.computeKylesLambda(
        optionBars: optBars,
        spotBars: const [],
      );
      expect(kl.lambdaRatio, greaterThan(2.0));
      expect(kl.regimeLabel, equals('INFORMED FLOW ↑'));
    });

    test('Glosten-Milgrom flags wide spreads & Square-Root Law computes pre-trade impact + safe lot capacity', () {
      final clean = MicrostructureVolEngine.computePreTradeMicrostructure(
        ltp: 140.0,
        currentSpreadPct: 0.22,
        medianSpreadPct: 0.20,
        orderQty: 75,
        lotSize: 75,
        dailyVolume: 500000,
      );
      expect(clean.isWideSpreadAlert, isFalse);
      expect(clean.statusLabel, equals('CLEAN LIQUIDITY'));
      expect(clean.maxSafeLots, greaterThan(5));

      final wide = MicrostructureVolEngine.computePreTradeMicrostructure(
        ltp: 140.0,
        currentSpreadPct: 1.15,
        medianSpreadPct: 0.25,
        orderQty: 750,
        lotSize: 75,
        dailyVolume: 20000,
      );
      expect(wide.isWideSpreadAlert, isTrue);
      expect(wide.statusLabel, equals('WIDE SPREAD (GM RISK)'));
      expect(wide.impactPctPerLot, greaterThan(clean.impactPctPerLot));
    });

    test('Roll Model estimates effective spread from bid-ask bouncing close prices', () {
      // Exact +/- 0.50 bounce around 100.0 => true spread = 1.00 pt = 1.00%
      final bouncing = <double>[
        for (int i = 0; i < 64; i++) 100.0 + 0.5 * const [1, 1, 1, -1, 1, -1, -1, -1][i % 8],
      ];
      final rollPct = MicrostructureVolEngine.computeRollEffectiveSpreadPct(bouncing);
      expect(rollPct, isNotNull);
      expect(rollPct!, closeTo(1.0, 0.15));
    });

    test('Term Structure, GARCH(1,1), Model-Free Local VIX, OU Half-Life & NIFTY/BNF Pair Z-Score compute accurately', () {
      // 1) Term Structure Contango vs Backwardation
      final back = MicrostructureVolEngine.classifyTermStructure(
        weeklyAtmIvPct: 18.5,
        monthlyAtmIvPct: 14.2,
      );
      expect(back.regimeLabel, equals('BACKWARDATION (CRUSH RISK)'));
      final cont = MicrostructureVolEngine.classifyTermStructure(
        weeklyAtmIvPct: 12.0,
        monthlyAtmIvPct: 14.5,
      );
      expect(cont.regimeLabel, equals('CONTANGO'));

      // 2) GARCH(1,1) + OU Half-Life + NIFTY/BNF Pair Z-Score
      final baseMs = DateTime.utc(2026, 12, 11, 4, 0).millisecondsSinceEpoch;
      final niftyBars = <OneMinEnrichedBar>[];
      final bnfBars = <OneMinEnrichedBar>[];
      double nf = 25500.0;
      double bnf = 53000.0;
      for (int i = 0; i < 40; i++) {
        // Mean-reverting oscillation around 25500 for OU test, then NIFTY spikes at end for Pair Z!
        nf = 25500.0 + (i >= 36 ? 90.0 : (i.isEven ? 12.0 : -12.0));
        bnf = 53000.0 + (i.isEven ? 20.0 : -20.0);
        niftyBars.add(OneMinEnrichedBar(
          timestampMs: baseMs + i * 60000,
          contractId: 'SPOT_NIFTY',
          indexName: 'NIFTY 50',
          expiry: '2026-12-15',
          strike: 0,
          optionType: 'SPOT',
          strikeOffset: 0,
          underlyingSpot: nf,
          open: nf,
          high: nf + 4,
          low: nf - 4,
          close: nf,
          intervalVolume: 1200,
          absoluteOi: 0,
          delta: 1.0,
          gamma: 0.0,
          theta: 0.0,
          vega: 0.0,
        ));
        bnfBars.add(OneMinEnrichedBar(
          timestampMs: baseMs + i * 60000,
          contractId: 'SPOT_BANKNIFTY',
          indexName: 'BANK NIFTY',
          expiry: '2026-12-15',
          strike: 0,
          optionType: 'SPOT',
          strikeOffset: 0,
          underlyingSpot: bnf,
          open: bnf,
          high: bnf + 8,
          low: bnf - 8,
          close: bnf,
          intervalVolume: 1200,
          absoluteOi: 0,
          delta: 1.0,
          gamma: 0.0,
          theta: 0.0,
          vega: 0.0,
        ));
      }

      final garch = MicrostructureVolEngine.computeGarch11Forecast(
        spotBars: niftyBars,
        atmIvPct: 14.0,
      );
      expect(garch.forecastVolPct, greaterThan(5.0));
      expect(garch.returnsUsed, greaterThan(20));

      final ou = MicrostructureVolEngine.computeOuHalfLifeFromSpot(
        spotBars: niftyBars.sublist(0, 35),
      );
      expect(ou.halfLifeMinutes, greaterThan(0.0));
      expect(ou.halfLifeMinutes, lessThan(15.0));

      final pair = MicrostructureVolEngine.computeNiftyBnfZScore(
        niftySpotBars: niftyBars,
        bankNiftySpotBars: bnfBars,
      );
      expect(pair.barsAligned, equals(40));
      expect(pair.zScore, greaterThan(1.5));
      expect(pair.regimeLabel, equals('NIFTY LEAD (+Z)'));

      // 3) Model-Free Local VIX (Variance Swap 1/K^2 replication across OTM strikes)
      final chain = <StrikeRowSnapshot>[
        for (int off = -3; off <= 3; off++)
          StrikeRowSnapshot(
            strike: 25500 + off * 50,
            offset: off,
            ceSecurityId: 'C$off',
            peSecurityId: 'P$off',
            ceTradingSymbol: 'CE',
            peTradingSymbol: 'PE',
            lotSize: 75,
            ceLtp: math.max(12.0, 145.0 - off * 28.0 + off * off * 3.5),
            peLtp: math.max(12.0, 145.0 + off * 28.0 + off * off * 4.2),
            ceOi: 10000,
            peOi: 10000,
            ceVolume: 2000,
            peVolume: 2000,
            ceIv: 14.0,
            peIv: 14.5,
            ceDelta: 0.5,
            peDelta: -0.5,
            ceGamma: 0.001,
            peGamma: 0.001,
            ceTheta: -12.0,
            peTheta: -12.0,
            ceVega: 7.0,
            peVega: 7.0,
            source: 'TEST',
            exchangeTimestampMs: 0,
            receivedAtMs: 0,
          ),
      ];
      final vix = MicrostructureVolEngine.computeModelFreeFairVol(
        spot: 25500.0,
        timeToExpiryYears: 5.0 / 365.0,
        chainRows: chain,
        atmIvPct: 14.0,
      );
      expect(vix.strikesUsed, greaterThanOrEqualTo(5));
      expect(vix.fairVolPct, greaterThan(5.0));
    });
  });

  group('Step 17: Anomaly & Pre-Spike Forward-Return Scorecard (Geometry + Net-of-Cost Edge vs Baseline)', () {
    test('Normalizes OHLC candle geometry shares to 1.0 & classifies Liquidity Sweep / Absorption cleanly', () {
      final g = PatternScorecardEngine.computeCandleGeometry(
        open: 25600.0,
        high: 25640.0,
        low: 25590.0,
        close: 25605.0,
      );
      // Range = 50, Body = 5 (0.10), UpperWick = 35 (0.70), LowerWick = 10 (0.20)
      expect(g.bodyShare, closeTo(0.10, 0.005));
      expect(g.upperWickShare, closeTo(0.70, 0.005));
      expect(g.lowerWickShare, closeTo(0.20, 0.005));
      expect(g.bodyShare + g.upperWickShare + g.lowerWickShare, closeTo(1.0, 0.01));

      final baseMs = DateTime.utc(2026, 12, 11, 4, 0).millisecondsSinceEpoch;
      final bars = <OneMinEnrichedBar>[];
      // 16 calm bars around 25600 (range ~10 pts)
      for (int i = 0; i < 16; i++) {
        bars.add(OneMinEnrichedBar(
          timestampMs: baseMs + i * 60000,
          contractId: 'SPOT_NIFTY',
          indexName: 'NIFTY 50',
          expiry: '2026-12-15',
          strike: 0,
          optionType: 'SPOT',
          strikeOffset: 0,
          underlyingSpot: 25600.0,
          open: 25598.0,
          high: 25605.0,
          low: 25595.0,
          close: 25601.0,
          intervalVolume: 1000,
          absoluteOi: 0,
          delta: 1.0,
          gamma: 0.0,
          theta: 0.0,
          vega: 0.0,
        ));
      }
      // Bar 16: spikes above 12-bar high (25605) to 25635, closes back below at 25602 -> LIQUIDITY_SWEEP_UP (-1)!
      bars.add(OneMinEnrichedBar(
        timestampMs: baseMs + 16 * 60000,
        contractId: 'SPOT_NIFTY',
        indexName: 'NIFTY 50',
        expiry: '2026-12-15',
        strike: 0,
        optionType: 'SPOT',
        strikeOffset: 0,
        underlyingSpot: 25602.0,
        open: 25601.0,
        high: 25635.0,
        low: 25599.0,
        close: 25602.0,
        intervalVolume: 2500,
        absoluteOi: 0,
        delta: 1.0,
        gamma: 0.0,
        theta: 0.0,
        vega: 0.0,
      ));

      final det = PatternScorecardEngine.classifySpotBarAt(
        sortedSpotBars: bars,
        idx: 16,
      );
      expect(det, isNotNull);
      expect(det!.patternName, equals('LIQUIDITY_SWEEP_UP'));
      expect(det.expectedDir, equals(-1));
    });

    test('Scores 5m/15m net-of-cost returns vs baseline & separates PROVEN EDGE from NEGATIVE EDGE', () {
      // Option Pre-Spike forward scoring deducts 0.65% friction
      final optWin = PatternScorecardEngine.scoreForwardHorizon(
        entryPrice: 100.0,
        forwardPrice: 108.0,
        expectedDir: 1,
        isOptionPremium: true,
      );
      expect(optWin.rawPct, closeTo(8.0, 0.01));
      expect(optWin.netPct, closeTo(7.35, 0.02));
      expect(optWin.hit, equals(1));

      final optTiny = PatternScorecardEngine.scoreForwardHorizon(
        entryPrice: 100.0,
        forwardPrice: 100.4, // +0.40% raw < 0.65% friction => net negative => MISS (0)!
        expectedDir: 1,
        isOptionPremium: true,
      );
      expect(optTiny.netPct, lessThan(0.0));
      expect(optTiny.hit, equals(0));

      // Aggregate 10 strong Pre-Spike CE rows vs 10 losing Exhaustion rows
      final rows = <Map<String, dynamic>>[
        for (int i = 0; i < 10; i++)
          {
            'source_type': 'PRE_SPIKE',
            'pattern_name': 'PRE_SPIKE_CE',
            'fwd_5m_hit': i < 7 ? 1 : 0,
            'fwd_5m_ret_pct': i < 7 ? 6.5 : -2.0,
            'fwd_5m_net_pct': i < 7 ? 5.85 : -2.65,
            'fwd_5m_baseline_pct': 0.2,
            'fwd_15m_hit': i < 7 ? 1 : 0,
            'fwd_15m_ret_pct': i < 7 ? 9.0 : -3.0,
            'fwd_15m_net_pct': i < 7 ? 8.35 : -3.65,
            'fwd_15m_baseline_pct': 0.3,
          },
        for (int i = 0; i < 10; i++)
          {
            'source_type': 'SPOT_ANOMALY',
            'pattern_name': 'BULLISH_EXHAUSTION',
            'fwd_5m_hit': i < 3 ? 1 : 0,
            'fwd_5m_ret_pct': i < 3 ? 0.12 : -0.18,
            'fwd_5m_net_pct': i < 3 ? 0.09 : -0.21,
            'fwd_5m_baseline_pct': 0.02,
            'fwd_15m_hit': i < 3 ? 1 : 0,
            'fwd_15m_ret_pct': i < 3 ? 0.15 : -0.25,
            'fwd_15m_net_pct': i < 3 ? 0.12 : -0.28,
            'fwd_15m_baseline_pct': 0.03,
          },
      ];
      final summary = PatternScorecardEngine.summarizeRows(rows);
      expect(summary.totalEvents, equals(20));
      final preSpike = summary.categories.firstWhere((c) => c.patternName == 'PRE_SPIKE_CE');
      final exhaust = summary.categories.firstWhere((c) => c.patternName == 'BULLISH_EXHAUSTION');
      expect(preSpike.verdictLabel, equals('PROVEN EDGE'));
      expect(preSpike.edgeVsBaseline5mPct, greaterThan(3.0));
      expect(exhaust.verdictLabel, equals('NEGATIVE EDGE'));
    });
  });

  group('Step 18: Auto Expiry Lifecycle, Self-Recalibrating Pre-Spike, Simple Kronos & Option Candle Geometry', () {
    test('OptionCandleGeometryEngine extracts normalized geometry + 3-bar buyer rejection & squeeze signals', () {
      final baseMs = DateTime.utc(2026, 12, 14, 4, 0).millisecondsSinceEpoch;
      final bars = <SessionOptionBar>[
        SessionOptionBar(minuteBucketMs: baseMs, open: 105, high: 107, low: 102, close: 103, barVolume: 1000),
        SessionOptionBar(minuteBucketMs: baseMs + 60000, open: 103, high: 105, low: 100, close: 101, barVolume: 1100),
        SessionOptionBar(minuteBucketMs: baseMs + 120000, open: 101, high: 103, low: 98, close: 100, barVolume: 1200),
        // Strong lower-wick buyer rejection hammer on option premium (Low 92, Open 100, Close 102, High 103)
        SessionOptionBar(minuteBucketMs: baseMs + 180000, open: 100, high: 103, low: 92, close: 102, barVolume: 2400),
      ];
      final geom = OptionCandleGeometryEngine.analyzeSessionBars(bars);
      expect(geom.bodyShare + geom.upperWickShare + geom.lowerWickShare, closeTo(1.0, 0.02));
      expect(geom.lowerWickShare, greaterThan(0.60));
      expect(geom.signalLabel, equals('BUYER REJECTION ↑'));
      expect(geom.expected5mBiasPct, greaterThan(0.0));
    });

    test('AutoQuantLifecycleEngine checks expired expiry cutoffs, self-calibrates Pre-Spike gate & formats simple Kronos targets', () {
      // 1. Expiry purge cutoff check
      expect(AutoQuantLifecycleEngine.isExpiryExpired('2026-12-10', '2026-12-14'), isTrue);
      expect(AutoQuantLifecycleEngine.isExpiryExpired('2026-12-15', '2026-12-14'), isFalse);
      expect(AutoQuantLifecycleEngine.isExpiryExpired('2026-12-14', '2026-12-14'), isFalse);

      // 2. Pre-Spike self-calibration tightens threshold when net return is negative & relaxes on strong edge
      const baseCal = PreSpikeCalibrationParams(minIgnitionThreshold: 70.0);
      final badRows = <Map<String, dynamic>>[
        for (int i = 0; i < 10; i++)
          {'fwd_5m_hit': i < 3 ? 1 : 0, 'fwd_5m_net_pct': i < 3 ? 1.5 : -2.5},
      ];
      final tightened = AutoQuantLifecycleEngine.computePreSpikeCalibration(
        current: baseCal,
        preSpikeScorecardRows: badRows,
      );
      expect(tightened.minIgnitionThreshold, greaterThan(baseCal.minIgnitionThreshold));

      final goodRows = <Map<String, dynamic>>[
        for (int i = 0; i < 10; i++)
          {'fwd_5m_hit': i < 7 ? 1 : 0, 'fwd_5m_net_pct': i < 7 ? 5.0 : -1.5},
      ];
      final relaxed = AutoQuantLifecycleEngine.computePreSpikeCalibration(
        current: baseCal,
        preSpikeScorecardRows: goodRows,
      );
      expect(relaxed.minIgnitionThreshold, lessThan(baseCal.minIgnitionThreshold));
      expect(relaxed.winRate5mPct, closeTo(70.0, 0.1));

      // 3. Simple Kronos display formatting (Last Close -> Next Est Target)
      final v = KronosMiniEngine.buildVerdictFromDbRow({
        'index_name': 'NIFTY 50',
        'timeframe': '1m',
        'candle_ts_ms': DateTime.utc(2026, 12, 14, 5, 0).millisecondsSinceEpoch,
        'ref_close': 25681.4,
        'pred_direction': 'BULLISH_BIAS',
        'pred_close': 25694.0,
        'raw_confidence': 72.0,
        'calibrated_confidence': 68.0,
        'regime_tag': 'EXPANSION_UP',
        'native_onnx': 1,
      });
      final simple = AutoQuantLifecycleEngine.formatSimpleKronosView(v);
      expect(simple.closeLine, contains('25681.4'));
      expect(simple.targetLine, contains('25694.0'));
      expect(simple.targetLine, contains('+12.6'));
      expect(simple.biasLine, contains('BULLISH'));
    });
  });

  group('Step 19: India OPRA-Style Unusual Option Flow Tape (@ASK/@BID, ₹ Burst, Live OI Intent & Sweeps)', () {
    test('Classifies @ASK/@BID aggressor & India-exclusive Live OI Intent + Directional Bias matrix', () {
      expect(
        UnusualOptionFlowEngine.classifyAggressorSide(
          ltp: 120.0,
          prevLtp: 119.5,
          bid: 119.4,
          ask: 120.0,
        ),
        equals('AT_ASK'),
      );
      expect(
        UnusualOptionFlowEngine.classifyAggressorSide(
          ltp: 119.4,
          prevLtp: 119.8,
          bid: 119.4,
          ask: 120.0,
        ),
        equals('AT_BID'),
      );

      // Call bought @ ASK with +OI => NEW_LONG (BULLISH)
      final ceNewLong = UnusualOptionFlowEngine.classifyIntentAndBias(
        aggressorSide: 'AT_ASK',
        oiDelta: 1500,
        isCall: true,
      );
      expect(ceNewLong.intent, equals('NEW_LONG'));
      expect(ceNewLong.directionalBias, equals('BULLISH'));

      // Put written @ BID with +OI => NEW_SHORT (BULLISH!)
      final peWrite = UnusualOptionFlowEngine.classifyIntentAndBias(
        aggressorSide: 'AT_BID',
        oiDelta: 2000,
        isCall: false,
      );
      expect(peWrite.intent, equals('NEW_SHORT'));
      expect(peWrite.directionalBias, equals('BULLISH'));

      // Call bought @ ASK with -OI => SHORT_COVER (BULLISH)
      final ceCover = UnusualOptionFlowEngine.classifyIntentAndBias(
        aggressorSide: 'AT_ASK',
        oiDelta: -1200,
        isCall: true,
      );
      expect(ceCover.intent, equals('SHORT_COVER'));
      expect(ceCover.directionalBias, equals('BULLISH'));
    });

    test('Detects ₹10L+ whale bursts, ignores initial warmup tick, flags 30s repeat SWEEP & updates Net Flow Meter', () {
      final eng = UnusualOptionFlowEngine.instance;
      final t0 = DateTime.utc(2026, 12, 14, 4, 15).millisecondsSinceEpoch;

      StrikeRowSnapshot makeRow(int vol, int oi, double ltp, double obi) => StrikeRowSnapshot(
            strike: 25900,
            offset: 0,
            ceSecurityId: 'UOF_TEST_CE_25900',
            peSecurityId: 'UOF_TEST_PE_25900',
            ceTradingSymbol: 'NIFTY25900CE',
            peTradingSymbol: 'NIFTY25900PE',
            lotSize: 75,
            ceLtp: ltp,
            peLtp: 110.0,
            ceOi: oi,
            peOi: 50000,
            ceVolume: vol,
            peVolume: 10000,
            ceImbalance: obi,
            peImbalance: 0.0,
            ceDelta: 0.52,
            peDelta: -0.48,
            ceGamma: 0.001,
            peGamma: 0.001,
            ceTheta: -14.0,
            peTheta: -14.0,
            ceVega: 7.0,
            peVega: 7.0,
            source: 'TEST',
            exchangeTimestampMs: t0,
            receivedAtMs: t0,
          );

      // Tick 0: Warmup cumulative volume -> 0 prints emitted
      final w0 = eng.processChainSnapshot(
        index: UnderlyingIndex.nifty50,
        spot: 25920.0,
        expiryIso: '2026-12-15',
        chainRows: [makeRow(50000, 100000, 120.0, 0.1)],
        nowMs: t0,
        persistToDb: false,
      );
      expect(w0, isEmpty);

      // Tick 1 (+6s): Big ₹18L burst (+15,000 qty @ ₹122.0) @ ASK + +3000 OI => NEW_LONG BULLISH!
      final w1 = eng.processChainSnapshot(
        index: UnderlyingIndex.nifty50,
        spot: 25925.0,
        expiryIso: '2026-12-15',
        chainRows: [makeRow(65000, 103000, 122.0, 0.35)],
        nowMs: t0 + 6000,
        persistToDb: false,
      );
      expect(w1.length, equals(1));
      expect(w1.first.aggressorSide, equals('AT_ASK'));
      expect(w1.first.positionIntent, equals('NEW_LONG'));
      expect(w1.first.directionalBias, equals('BULLISH'));
      expect(w1.first.isSweepBurst, isFalse);
      expect(w1.first.premiumValueInr, closeTo(1830000.0, 100.0));

      // Tick 2 (+14s): Repeat ₹31L MEGA burst (+25,000 qty @ ₹125.0) within 30s => SWEEP + MEGA!
      final w2 = eng.processChainSnapshot(
        index: UnderlyingIndex.nifty50,
        spot: 25935.0,
        expiryIso: '2026-12-15',
        chainRows: [makeRow(90000, 107000, 125.0, 0.42)],
        nowMs: t0 + 14000,
        persistToDb: false,
      );
      expect(w2.length, equals(1));
      expect(w2.first.isSweepBurst, isTrue);
      expect(w2.first.isMegaWhale, isTrue);

      final summary = UnusualOptionFlowEngine.summarizePrints([...w1, ...w2]);
      expect(summary.sweepCount, equals(1));
      expect(summary.megaWhaleCount, equals(1));
      expect(summary.biasLabel, equals('BULLISH FLOW'));
      expect(UnusualOptionFlowEngine.formatInrCompact(2450000.0), equals('₹24.5L'));
    });
  });

  group('Step 20: Spot Mixed-Tick Corruption Sanitizer & Real-Time Live Forming Candle Tracker', () {
    test('Detects and repairs flat-ceiling (26003.3) & flat-floor (25879.5) corrupted NIFTY 1m spot candles', () {
      final baseMs = DateTime.utc(2026, 12, 14, 3, 59).millisecondsSinceEpoch; // 09:29 IST
      final corrupted = <SessionOptionBar>[];
      // Build 30 bars mimicking the exact screenshot bug: real spot ~25940, mixed with stale 26003.3 ceiling!
      for (int i = 0; i < 30; i++) {
        final realPx = 25940.0 + (i % 5) * 2.0;
        final isStaleOpen = i.isEven;
        corrupted.add(SessionOptionBar(
          minuteBucketMs: baseMs + i * 60000,
          open: isStaleOpen ? 26003.3 : realPx,
          high: 26003.3, // stuck flat ceiling!
          low: realPx - 3.0,
          close: isStaleOpen ? realPx : 26003.3,
          barVolume: 1,
        ));
      }

      final res = SpotCandleSanitizer.sanitizeAndDeduplicateSpotBars(corrupted);
      expect(res.corruptionDetected, isTrue);
      expect(res.corruptedBarCount, greaterThanOrEqualTo(20));
      expect(res.cleanBars.length, equals(30));
      // Every repaired bar should now have a clean realistic 1m range (< 25 pts instead of 65+ pts!)
      for (final b in res.cleanBars) {
        expect(b.high - b.low, lessThan(25.0));
      }
    });

    test('Live forming candle tracker persists intrabar H/L, rolls over at new minute & rejects single-tick stale spike', () {
      final t0 = DateTime.utc(2026, 12, 14, 4, 45).millisecondsSinceEpoch; // 10:15:00 IST
      final base = [
        SessionOptionBar(minuteBucketMs: t0, open: 25940, high: 25944, low: 25938, close: 25942, barVolume: 100),
      ];

      // Tick 1 at 10:16:05 -> rolls over to brand new 10:16 forming candle!
      final r1 = SpotCandleSanitizer.mergeLiveFormingTick(
        baseBars: base,
        livePrice: 25946.0,
        nowMs: t0 + 65000,
      );
      expect(r1.bars.length, equals(2));
      expect(r1.bars.last.open, closeTo(25942.0, 0.01));
      expect(r1.bars.last.high, closeTo(25946.0, 0.01));
      expect(r1.bars.last.close, closeTo(25946.0, 0.01));

      // Tick 2 at 10:16:15 -> retraces to 25943.5, High 25946.0 MUST persist!
      final r2 = SpotCandleSanitizer.mergeLiveFormingTick(
        baseBars: base,
        livePrice: 25943.5,
        nowMs: t0 + 75000,
        currentState: r1.nextState,
      );
      expect(r2.bars.last.high, closeTo(25946.0, 0.01));
      expect(r2.bars.last.close, closeTo(25943.5, 0.01));

      // Tick 3 at 10:16:20 -> sudden stale spike down to 25800 (-0.55% in 1 tick) => REJECTED!
      final r3 = SpotCandleSanitizer.mergeLiveFormingTick(
        baseBars: base,
        livePrice: 25800.0,
        nowMs: t0 + 80000,
        currentState: r2.nextState,
      );
      expect(r3.rejectedGlitch, isTrue);
      expect(r3.bars.last.low, greaterThan(25930.0));
    });
  });

  group('Step 21: Manual-Only Live Execution Guard (Blocks Auto-Punch, Requires Fresh User Confirmation)', () {
    test('Defaults to Live Manual Mode and blocks all automated bot/signal order attempts', () {
      final guard = ManualLiveExecutionGuard.instance;
      guard.setLiveExecutionEnabled(true);
      expect(guard.isLiveExecutionEnabled, isTrue);
      expect(guard.manualOnlyMode, isTrue);

      for (final origin in [
        OrderTriggerOrigin.autoSignal,
        OrderTriggerOrigin.mlBot,
        OrderTriggerOrigin.kronosAuto,
        OrderTriggerOrigin.preSpikeAuto,
        OrderTriggerOrigin.backgroundLoop,
      ]) {
        final res = guard.evaluateOrderPermission(
          origin: origin,
          contractId: '45001',
          tradingSymbol: 'NIFTY26D1525900CE',
          side: 'BUY',
          quantity: 75,
          price: 120.0,
        );
        expect(res.allowed, isFalse);
        expect(res.reason, contains('BLOCKED'));
      }
    });

    test('Authorizes manual user tap ONLY with fresh (<15s) single-use confirmation token', () {
      final guard = ManualLiveExecutionGuard.instance;
      guard.setLiveExecutionEnabled(true);
      final t0 = DateTime.utc(2026, 12, 14, 5, 0).millisecondsSinceEpoch;

      // Without token -> rejected
      final noTok = guard.evaluateOrderPermission(
        origin: OrderTriggerOrigin.userManualTap,
        contractId: '45001',
        tradingSymbol: 'NIFTY26D1525900CE',
        side: 'BUY',
        quantity: 75,
        price: 120.0,
        nowMs: t0,
      );
      expect(noTok.allowed, isFalse);

      // Issue confirmation token from manual dialog
      final tok = guard.issueUserConfirmationToken(
        contractId: '45001',
        tradingSymbol: 'NIFTY26D1525900CE',
        side: 'BUY',
        quantity: 75,
        price: 120.0,
        nowMs: t0,
      );

      // Valid within 15s -> allowed!
      final ok = guard.evaluateOrderPermission(
        origin: OrderTriggerOrigin.userManualTap,
        contractId: '45001',
        tradingSymbol: 'NIFTY26D1525900CE',
        side: 'BUY',
        quantity: 75,
        price: 120.0,
        manualTokenId: tok.tokenId,
        nowMs: t0 + 4000,
      );
      expect(ok.allowed, isTrue);

      // Replay of same single-use token -> rejected!
      final replay = guard.evaluateOrderPermission(
        origin: OrderTriggerOrigin.userManualTap,
        contractId: '45001',
        tradingSymbol: 'NIFTY26D1525900CE',
        side: 'BUY',
        quantity: 75,
        price: 120.0,
        manualTokenId: tok.tokenId,
        nowMs: t0 + 5000,
      );
      expect(replay.allowed, isFalse);
    });
  });

  group('Step 22: Neon Institutional Dark Terminal UI Palette & Vector Backdrops', () {
    test('QuantTheme maintains crisp dark-terminal background & high-contrast neon palette', () {
      // Dark midnight background with bright high-contrast foreground text
      expect(QuantTheme.bgMain.computeLuminance(), lessThan(0.05));
      expect(QuantTheme.textPrimary.computeLuminance(), greaterThan(0.75));
      expect(QuantTheme.positive.computeLuminance(), greaterThan(0.25));
      expect(QuantTheme.negative.computeLuminance(), greaterThan(0.15));
    });

    test('NeonTerminal custom painters & widgets instantiate cleanly without external assets', () {
      const card = NeonGlowCard(
        glowColor: Color(0xFF10F07A),
        backdropPainter: NeonBullHeroBackdropPainter(),
        child: SizedBox(width: 100, height: 60),
      );
      const pill = NeonPillButton(text: 'NO TRADE', color: Color(0xFF10F07A));
      const spark = NeonMiniSparklinePainter(color: Color(0xFF10F07A), isPositive: true);
      const candles = NeonCandleBackdropPainter();
      const bars = NeonBarsBackdropPainter();
      const target = NeonTargetBackdropPainter();
      expect(card.borderRadius, equals(14));
      expect(pill.text, equals('NO TRADE'));
      expect(spark.isPositive, isTrue);
      expect(candles, isNotNull);
      expect(bars, isNotNull);
      expect(target, isNotNull);
    });
  });

  group('Step 23: Reopen Time-Gap Auto-Catchup Engine (Pause/Resume & Cold Restart)', () {
    test('Detects >=2m resume/reopen/DB gap during IST market hours and skips tiny <2m ticks', () {
      // Wednesday 11:30 IST = 06:00 UTC
      final nowMs = DateTime.utc(2026, 12, 16, 6, 0).millisecondsSinceEpoch;

      // 1. User minimized app for 15 minutes (11:15 -> 11:30 IST) -> MUST auto-fetch!
      final resume15m = ReopenGapCatchUpEngine.evaluateReopenGap(
        nowMs: nowMs,
        lastStoredSpotBarMs: nowMs - 15 * 60000,
        pausedAtMs: nowMs - 15 * 60000,
        lastActiveMs: nowMs - 15 * 60000,
      );
      expect(resume15m.shouldFetch, isTrue);
      expect(resume15m.gapMinutes, equals(15));

      // 2. Cold restart after 40m app kill -> MUST auto-fetch!
      final cold40m = ReopenGapCatchUpEngine.evaluateReopenGap(
        nowMs: nowMs,
        lastStoredSpotBarMs: nowMs - 40 * 60000,
        lastActiveMs: nowMs - 40 * 60000,
      );
      expect(cold40m.shouldFetch, isTrue);
      expect(cold40m.gapMinutes, equals(40));

      // 3. Up-to-date (< 2m ago) -> no redundant fetch!
      final fresh = ReopenGapCatchUpEngine.evaluateReopenGap(
        nowMs: nowMs,
        lastStoredSpotBarMs: nowMs - 45000,
        pausedAtMs: nowMs - 30000,
        lastActiveMs: nowMs - 30000,
      );
      expect(fresh.shouldFetch, isFalse);

      // 4. Post-close reopen at 16:15 IST when last bar was 14:45 IST -> clamps to 15:30 IST (45m gap)!
      final postCloseMs = DateTime.utc(2026, 12, 16, 10, 45).millisecondsSinceEpoch; // 16:15 IST
      final bar1445Ms = DateTime.utc(2026, 12, 16, 9, 15).millisecondsSinceEpoch; // 14:45 IST
      final postCloseGap = ReopenGapCatchUpEngine.evaluateReopenGap(
        nowMs: postCloseMs,
        lastStoredSpotBarMs: bar1445Ms,
        lastActiveMs: bar1445Ms,
      );
      expect(postCloseGap.shouldFetch, isTrue);
      expect(postCloseGap.gapMinutes, equals(45));

      // 5. Weekend (Sunday) with recent Friday data (<24h) -> skip redundant fetch
      final satMorningMs = DateTime.utc(2026, 12, 19, 4, 0).millisecondsSinceEpoch; // Sat 09:30 IST
      final friCloseMs = DateTime.utc(2026, 12, 18, 10, 0).millisecondsSinceEpoch; // Fri 15:30 IST (18h ago)
      final weekendSkip = ReopenGapCatchUpEngine.evaluateReopenGap(
        nowMs: satMorningMs,
        lastStoredSpotBarMs: friCloseMs,
      );
      expect(weekendSkip.shouldFetch, isFalse);
    });
  });

  group('Pass 1 Hardening: Zero-Bypass Manual Broker Gateway (placeBrokerOrder/modify/cancel)', () {
    test('Direct AngelSmartApiEngine.placeBrokerOrder without manual token is HARD-BLOCKED before network', () async {
      final guard = ManualLiveExecutionGuard.instance;
      guard.clearForTest();
      guard.setLiveExecutionEnabled(true);
      expect(guard.manualOnlyMode, isTrue);

      final res = await AngelSmartApiEngine.instance.placeBrokerOrder(
        tradingSymbol: 'NIFTY26D3125900CE',
        symbolToken: '45001',
        exchange: 'NFO',
        transactionType: 'BUY',
        quantity: 75,
      );
      expect(res['ok'], isFalse);
      expect((res['message'] ?? '').toString(), contains('BLOCKED_AUTO_PUNCH'));

      // Unregistered protective SL / bracket exit also blocked
      final fakeSl = await AngelSmartApiEngine.instance.placeBrokerOrder(
        tradingSymbol: 'NIFTY26D3125900CE',
        symbolToken: '45001',
        exchange: 'NFO',
        transactionType: 'SELL',
        quantity: 75,
        orderType: 'STOPLOSS_LIMIT',
        variety: 'STOPLOSS',
        purpose: BrokerOrderPurpose.protectiveSl,
        authorizedBracketId: 'UNREGISTERED_BRK',
      );
      expect(fakeSl['ok'], isFalse);
      expect((fakeSl['message'] ?? '').toString(), contains('BLOCKED_AUTO_PUNCH'));

      // Unregistered cancelBrokerOrder is also blocked
      final fakeCancel = await AngelSmartApiEngine.instance.cancelBrokerOrder(
        orderId: 'ORD999',
        authorizedBracketId: 'UNREGISTERED_BRK',
      );
      expect(fakeCancel, isFalse);
    });

    test('Freeze-limit slicing consumes exact confirmed quantity and rejects excess or replay', () {
      final guard = ManualLiveExecutionGuard.instance;
      guard.clearForTest();
      guard.setLiveExecutionEnabled(true);
      final t0 = DateTime.utc(2026, 12, 30, 5, 0).millisecondsSinceEpoch;

      final tok = guard.issueUserConfirmationToken(
        contractId: '45001',
        tradingSymbol: 'NIFTY26D3125900CE',
        side: 'BUY',
        quantity: 1800,
        price: 110.0,
        nowMs: t0,
      );

      // Slice 1: 900 -> allowed (900 remaining)
      final s1 = guard.consumeEntrySliceToken(
        manualTokenId: tok.tokenId,
        symbolToken: '45001',
        side: 'BUY',
        sliceQuantity: 900,
        nowMs: t0 + 1000,
      );
      expect(s1.allowed, isTrue);

      // Slice 2: 900 -> allowed (0 remaining, token auto-destroyed)
      final s2 = guard.consumeEntrySliceToken(
        manualTokenId: tok.tokenId,
        symbolToken: '45001',
        side: 'BUY',
        sliceQuantity: 900,
        nowMs: t0 + 1500,
      );
      expect(s2.allowed, isTrue);

      // Extra slice 3 -> BLOCKED!
      final s3 = guard.consumeEntrySliceToken(
        manualTokenId: tok.tokenId,
        symbolToken: '45001',
        side: 'BUY',
        sliceQuantity: 75,
        nowMs: t0 + 2000,
      );
      expect(s3.allowed, isFalse);

      // Authorized bracket lifecycle grants allow SL/exit <= maxQty and block > maxQty
      guard.registerAuthorizedLiveBracket(
        bracketId: 'BRK_MANUAL_1',
        symbolToken: '45001',
        maxQty: 1800,
        nowMs: t0 + 2000,
      );
      final okSl = guard.authorizeBrokerLifecycleAction(
        purpose: BrokerOrderPurpose.protectiveSl,
        authorizedBracketId: 'BRK_MANUAL_1',
        symbolToken: '45001',
        quantity: 900,
        nowMs: t0 + 3000,
      );
      expect(okSl.allowed, isTrue);

      final overQty = guard.authorizeBrokerLifecycleAction(
        purpose: BrokerOrderPurpose.fullBracketExit,
        authorizedBracketId: 'BRK_MANUAL_1',
        symbolToken: '45001',
        quantity: 1875,
        nowMs: t0 + 3000,
      );
      expect(overQty.allowed, isFalse);

      guard.revokeAuthorizedLiveBracket('BRK_MANUAL_1');
      final afterRevoke = guard.authorizeBrokerLifecycleAction(
        purpose: BrokerOrderPurpose.cancelSl,
        authorizedBracketId: 'BRK_MANUAL_1',
        symbolToken: '45001',
        quantity: 0,
        orderId: 'SL1',
        nowMs: t0 + 4000,
      );
      expect(afterRevoke.allowed, isFalse);
    });
  });

  group('Pass 2 Hardening: True Volume Delta, Intrabar Wicks, Per-Index Health, ML OOS Floor & Durable Error Logs', () {
    test('computeIntervalVolumeDelta computes per-minute delta and ignores cumulative startup/rollover spikes', () {
      // First tick ever seen (no baseline) -> 0 (not 50M cumulative day volume!)
      expect(
        MarketDataEngine.computeIntervalVolumeDelta(
          previousCumulativeVol: null,
          currentCumulativeVol: 50000000,
        ),
        equals(0),
      );

      // Normal monotonic increase -> exact delta
      expect(
        MarketDataEngine.computeIntervalVolumeDelta(
          previousCumulativeVol: 50000000,
          currentCumulativeVol: 50001250,
        ),
        equals(1250),
      );

      // Duplicate / flat tick -> 0
      expect(
        MarketDataEngine.computeIntervalVolumeDelta(
          previousCumulativeVol: 50001250,
          currentCumulativeVol: 50001250,
        ),
        equals(0),
      );

      // Out-of-order / day-rollover drop -> 0 (never negative or bogus huge jump)
      expect(
        MarketDataEngine.computeIntervalVolumeDelta(
          previousCumulativeVol: 50001250,
          currentCumulativeVol: 350,
        ),
        equals(0),
      );
    });

    test('evaluateIndexFeedHealth isolates individual stale index even when global WS is connected', () {
      final now = DateTime.utc(2026, 12, 31, 6, 0).millisecondsSinceEpoch;

      // Healthy live index (2s old)
      final live = MarketDataEngine.evaluateIndexFeedHealth(
        nowMs: now,
        spotTsMs: now - 2000,
        optionTsMs: now - 3000,
        globalConnected: true,
      );
      expect(live.level, equals(FeedHealthLevel.live));

      // Stale spot (18s old) while globalConnected == true -> DELAYED!
      final delayed = MarketDataEngine.evaluateIndexFeedHealth(
        nowMs: now,
        spotTsMs: now - 18000,
        optionTsMs: now - 4000,
        globalConnected: true,
      );
      expect(delayed.level, equals(FeedHealthLevel.delayed));

      // Dead index (65s old) while globalConnected == true -> FAILED!
      final failed = MarketDataEngine.evaluateIndexFeedHealth(
        nowMs: now,
        spotTsMs: now - 65000,
        optionTsMs: now - 70000,
        globalConnected: true,
      );
      expect(failed.level, equals(FeedHealthLevel.failed));
    });

    test('SadhuMlEngine rejects NaN/Inf inputs, tiny OOS sets (<10), and flags low-N OOS reliability', () {
      // 1. Tiny 42-row dataset -> rejected due to minTotalSamples / minOosSamples floor
      final tinyX = List.generate(42, (i) => [i.toDouble(), (i % 2).toDouble()]);
      final tinyY = List.generate(42, (i) => i % 2);
      final tinyRep = SadhuMlEngine.instance.trainOnRealDataset(
        features: tinyX,
        labels: tinyY,
      );
      expect(tinyRep.trained, isFalse);

      // 2. Corrupted NaN/Inf rows are scrubbed and rejected if too few clean samples remain
      final badX = List.generate(60, (i) => [i < 25 ? double.nan : i.toDouble(), 1.0]);
      final badY = List.generate(60, (i) => i % 2);
      final badRep = SadhuMlEngine.instance.trainOnRealDataset(
        features: badX,
        labels: badY,
      );
      expect(badRep.trained, isFalse);

      // 3. Clean 60-sample dataset trains with >=10 OOS samples (never 2!) and marks low-N confidence
      final x60 = List.generate(60, (i) => [i % 2 == 0 ? 2.5 : -2.5, i % 2 == 0 ? 1.8 : -1.8]);
      final y60 = List.generate(60, (i) => i % 2 == 0 ? 1 : 0);
      final rep60 = SadhuMlEngine.instance.trainOnRealDataset(
        features: x60,
        labels: y60,
      );
      expect(rep60.trained, isTrue);
      expect(rep60.oosSamples, greaterThanOrEqualTo(SadhuMlEngine.minOosSamples));
      expect(rep60.isOosStatisticallyReliable, isFalse);

      // 4. Non-finite inference feature fails safely without NaN probability
      final pred = SadhuMlEngine.instance.predict([double.nan, double.infinity]);
      expect(pred.calibratedProb.isFinite, isTrue);
    });

    test('AppErrorLogger persists records via sink and hydrates cleanly across restarts', () async {
      final persistedStore = <Map<String, dynamic>>[];
      AppErrorLogger.clear();
      AppErrorLogger.attachPersistenceSink((entries) async {
        persistedStore
          ..clear()
          ..addAll(entries.map((e) => e.toJson()));
      });

      AppErrorLogger.record('pass2_test', StateError('Simulated restart crash'));
      await AppErrorLogger.flushPersistedErrorsNow();
      expect(persistedStore.length, greaterThanOrEqualTo(1));
      expect(persistedStore.first['source'], equals('pass2_test'));

      // Simulate cold app restart
      AppErrorLogger.clear();
      expect(AppErrorLogger.recentErrors, isEmpty);

      AppErrorLogger.hydratePersistedEntries(
        persistedStore.map(TypedErrorRecord.fromJson).toList(),
      );
      expect(AppErrorLogger.recentErrors.length, equals(1));
      expect(AppErrorLogger.recentErrors.first.source, equals('pass2_test'));
    });
  });

  group('Pass 3 Hardening: O(log N) Causal Backtest Slicing, Vault Coverage & Honest Feed Bootstrap', () {
    test('BacktestEngine.sliceCausalBars matches linear filter strictly without future leakage', () {
      final baseMs = DateTime.utc(2026, 12, 31, 4, 0).millisecondsSinceEpoch;
      final bars = List.generate(
        200,
        (i) => OneMinEnrichedBar(
          timestampMs: baseMs + i * 60000,
          contractId: 'SPOT_NIFTY',
          indexName: 'NIFTY 50',
          expiry: '2026-12-31',
          strike: 0,
          optionType: 'SPOT',
          strikeOffset: 0,
          underlyingSpot: 25900.0 + i,
          open: 25900.0 + i,
          high: 25905.0 + i,
          low: 25895.0 + i,
          close: 25902.0 + i,
          intervalVolume: 0,
          absoluteOi: 0,
          delta: 1.0,
          gamma: 0.0,
          theta: 0.0,
          vega: 0.0,
        ),
      );

      final cutoffTs = baseMs + 99 * 60000;
      final fast = BacktestEngine.sliceCausalBars(bars, cutoffTs);
      final slow = bars.where((b) => b.timestampMs <= cutoffTs).toList();
      expect(fast.length, equals(100));
      expect(fast.length, equals(slow.length));
      expect(fast.last.timestampMs, equals(cutoffTs));
      expect(fast.any((b) => b.timestampMs > cutoffTs), isFalse);

      // Before first bar -> empty
      expect(BacktestEngine.sliceCausalBars(bars, baseMs - 60000), isEmpty);
      // After last bar -> all bars
      expect(BacktestEngine.sliceCausalBars(bars, baseMs + 999 * 60000).length, equals(200));
    });

    test('ForeverDatabase Vault table lists cover core tables with zero overlap & index SQL is defined', () {
      final appendSet = ForeverDatabase.vaultAppendOnlyTables.toSet();
      final keyedSet = ForeverDatabase.vaultKeyedStateTables.toSet();
      expect(appendSet.intersection(keyedSet), isEmpty);
      expect(appendSet.contains('one_min_bars'), isTrue);
      expect(keyedSet.contains('ml_calibration_state'), isTrue);
      expect(ForeverDatabase.pass3IndexStatements.length, greaterThanOrEqualTo(3));
      for (final sql in ForeverDatabase.pass3IndexStatements) {
        expect(sql.toUpperCase(), contains('CREATE INDEX IF NOT EXISTS'));
        expect(sql, contains('one_min_bars'));
      }
    });

    test('MarketDataEngine bootstrap readiness flags default false until bootstrap finishes', () {
      final mde = MarketDataEngine.instance;
      expect(mde.isFeedFullyReady, isFalse);
      expect(mde.feedHealthFor(UnderlyingIndex.nifty50).level, isNot(equals(FeedHealthLevel.live)));
    });
  });
}
