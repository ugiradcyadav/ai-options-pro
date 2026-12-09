import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../data/forever_db.dart';
import '../data/option_chain_recorder.dart';
import 'option_vwap_ema_engine.dart';
import 'signal_sound_alert_engine.dart';

enum InstitutionalFootprintType {
  none('NONE'),
  instLong('INST LONG'),
  instShort('INST SHORT'),
  shortCovering('SHORT COVERING'),
  longUnwinding('LONG UNWINDING');

  final String label;
  const InstitutionalFootprintType(this.label);
}

class InstitutionalFootprintEvent {
  final String footprintId;
  final int minuteBucketMs;
  final String istDate;
  final String indexName;
  final String expiry;
  final int strike;
  final String optionType;
  final String contractId;
  final InstitutionalFootprintType type;
  final double priceLevel;
  final int oiDelta;
  final double volRatio;
  final double bidAskImbalance;
  final double strengthScore; // 0..100
  final String summary;

  const InstitutionalFootprintEvent({
    required this.footprintId,
    required this.minuteBucketMs,
    required this.istDate,
    required this.indexName,
    required this.expiry,
    required this.strike,
    required this.optionType,
    required this.contractId,
    required this.type,
    required this.priceLevel,
    required this.oiDelta,
    required this.volRatio,
    required this.bidAskImbalance,
    required this.strengthScore,
    required this.summary,
  });

  String get priceTag => '${type.label} @ ₹${priceLevel.toStringAsFixed(1)}';

  Map<String, dynamic> toDbMap() => {
        'footprint_id': footprintId,
        'minute_bucket_ms': minuteBucketMs,
        'ist_date': istDate,
        'index_name': indexName,
        'expiry': expiry,
        'strike': strike,
        'option_type': optionType,
        'contract_id': contractId,
        'label': type.label,
        'price_level': double.parse(priceLevel.toStringAsFixed(2)),
        'oi_delta': oiDelta,
        'vol_ratio': double.parse(volRatio.toStringAsFixed(2)),
        'bid_ask_imbalance': double.parse(bidAskImbalance.toStringAsFixed(3)),
        'strength_score': double.parse(strengthScore.toStringAsFixed(1)),
        'summary': summary,
      };
}

class PreSpikeAlertSnapshot {
  final int minuteBucketMs;
  final String indexName;
  final String expiry;
  final int strike;
  final String optionType;
  final String contractId;
  final double closePrem;
  final double ignitionScore; // 0..100
  final double emaGapPct;
  final double vwapDistPct;
  final double volRatio;
  final double deltaIv;
  final double bidAskImbalance;
  final String summary;

  const PreSpikeAlertSnapshot({
    required this.minuteBucketMs,
    required this.indexName,
    required this.expiry,
    required this.strike,
    required this.optionType,
    required this.contractId,
    required this.closePrem,
    required this.ignitionScore,
    required this.emaGapPct,
    required this.vwapDistPct,
    required this.volRatio,
    required this.deltaIv,
    required this.bidAskImbalance,
    required this.summary,
  });
}

class _ContractRollingHistory {
  final List<OptionCandleDeltaRecord> candles = [];
  int consecutiveClosesAboveVwap = 0;
  double? lastIv;
}

class PreSpikeDetectionOutcome {
  final bool is1mFlashSpike;
  final bool is3mBurstSpike;
  final double spikePts;
  final double spikePct;

  const PreSpikeDetectionOutcome({
    required this.is1mFlashSpike,
    required this.is3mBurstSpike,
    required this.spikePts,
    required this.spikePct,
  });

  bool get isSpike => is1mFlashSpike || is3mBurstSpike;
}

/// Records closed 1m option premium behaviour (EMA/VWAP/Vol/IV/Imbalance),
/// detects Pre-Spike Ignition setups, labels preceding candles post-hoc when real spikes hit,
/// and labels Institutional Long/Short/Covering price points on option premiums.
class PreSpikeInstitutionalEngine {
  static final PreSpikeInstitutionalEngine instance =
      PreSpikeInstitutionalEngine._();
  PreSpikeInstitutionalEngine._();

  static const double ignitionAlertThreshold = 75.0;

  final Map<String, _ContractRollingHistory> _historyByContract = {};
  final List<PreSpikeAlertSnapshot> _recentPreSpikes = [];
  final List<InstitutionalFootprintEvent> _recentFootprints = [];
  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);

  int totalFeaturesRecorded = 0;
  int totalLabeledPreSpikes = 0;

  List<PreSpikeAlertSnapshot> preSpikesForIndex(String indexName) =>
      List.unmodifiable(_recentPreSpikes.where((e) => e.indexName == indexName));

  List<InstitutionalFootprintEvent> footprintsForIndex(String indexName) =>
      List.unmodifiable(_recentFootprints.where((e) => e.indexName == indexName));

  List<InstitutionalFootprintEvent> footprintsForContract(String contractId) =>
      List.unmodifiable(_recentFootprints.where((e) => e.contractId == contractId));

  @visibleForTesting
  void resetForTest() {
    _historyByContract.clear();
    _recentPreSpikes.clear();
    _recentFootprints.clear();
    totalFeaturesRecorded = 0;
    totalLabeledPreSpikes = 0;
    versionNotifier.value++;
  }

  /// Hybrid Spike Rule (unit-tested):
  /// - 1m Flash Spike: >= +15 pts OR (>= +12% AND >= +5 pts) with rangeRatio >= 2.2x and volRatio >= 1.5x
  /// - 3m Burst: >= +20 pts OR (>= +16% AND >= +6 pts) over 3 candles
  static PreSpikeDetectionOutcome detectPremiumSpike({
    required double openPrem,
    required double closePrem,
    required double rangeRatio,
    required double volRatio,
    double? close3mAgo,
  }) {
    final move1mPts = closePrem - openPrem;
    final move1mPct = openPrem > 0 ? (move1mPts / openPrem) * 100.0 : 0.0;
    final bool flash1m = (move1mPts >= 15.0 || (move1mPct >= 12.0 && move1mPts >= 5.0)) &&
        rangeRatio >= 2.2 &&
        volRatio >= 1.5;

    double move3mPts = 0.0;
    double move3mPct = 0.0;
    bool burst3m = false;
    if (close3mAgo != null && close3mAgo > 0) {
      move3mPts = closePrem - close3mAgo;
      move3mPct = (move3mPts / close3mAgo) * 100.0;
      burst3m = move3mPts >= 20.0 || (move3mPct >= 16.0 && move3mPts >= 6.0);
    }

    return PreSpikeDetectionOutcome(
      is1mFlashSpike: flash1m,
      is3mBurstSpike: burst3m,
      spikePts: double.parse(math.max(move1mPts, move3mPts).toStringAsFixed(2)),
      spikePct: double.parse(math.max(move1mPct, move3mPct).toStringAsFixed(2)),
    );
  }

  /// Pure Pre-Spike Ignition Score (0..100) from EMA6/9 squeeze/curl, VWAP alignment,
  /// Volume expansion, IV expansion before breakout, and Bid-Ask buyer pressure.
  static double computePreSpikeIgnitionScore({
    required double ema6,
    required double ema9,
    required double sessionVwap,
    required double closePrem,
    required int closesAboveVwap,
    required double volRatio,
    required double deltaIv,
    required double bidAskImbalance,
    required double rangeRatio,
  }) {
    if (closePrem <= 0) return 0.0;
    double score = 0.0;

    // 1. Price holding & coiling above Session VWAP (max 25 pts)
    if (sessionVwap > 0 && closePrem >= sessionVwap) {
      final vwapDistPct = ((closePrem - sessionVwap) / sessionVwap) * 100.0;
      if (vwapDistPct <= 4.5) {
        score += 18.0; // Tight above VWAP (not already overextended)
      } else {
        score += 8.0;
      }
      if (closesAboveVwap >= 2) score += 7.0;
    }

    // 2. EMA6 curling/pressing above EMA9 in tight squeeze (max 22 pts)
    if (ema6 > 0 && ema9 > 0 && ema6 >= ema9) {
      final gapPct = ((ema6 - ema9) / ema9) * 100.0;
      score += (gapPct <= 2.2) ? 22.0 : 14.0;
    }

    // 3. Volume surge building up (max 22 pts)
    if (volRatio >= 2.2) {
      score += 22.0;
    } else if (volRatio >= 1.6) {
      score += 16.0;
    } else if (volRatio >= 1.25) {
      score += 8.0;
    }

    // 4. IV expansion before spot breakout (max 16 pts)
    if (deltaIv >= 0.8) {
      score += 16.0;
    } else if (deltaIv >= 0.3) {
      score += 11.0;
    } else if (deltaIv > 0.0) {
      score += 4.0;
    }

    // 5. Order-book buyer imbalance & coiled range (max 15 pts)
    if (bidAskImbalance >= 0.25) {
      score += 11.0;
    } else if (bidAskImbalance >= 0.10) {
      score += 6.0;
    }
    if (rangeRatio >= 0.9 && rangeRatio <= 1.9) {
      score += 4.0; // Controlled expansion before vertical spike
    }

    return double.parse(score.clamp(0.0, 100.0).toStringAsFixed(1));
  }

  /// Pure Institutional Entry Price-Point Detector on a closed 1m option candle (unit-tested).
  static InstitutionalFootprintEvent? detectInstitutionalFootprint({
    required OptionCandleDeltaRecord candle,
    required double volRatio,
  }) {
    final priceDelta = candle.closePrem - candle.openPrem;
    final priceDeltaPct =
        candle.openPrem > 0 ? (priceDelta / candle.openPrem) * 100.0 : 0.0;
    final oiDelta = candle.oiDelta;
    final imb = candle.bidAskImbalance ?? 0.0;
    final typicalPx = (candle.highPrem + candle.lowPrem + candle.closePrem) / 3.0;

    InstitutionalFootprintType type = InstitutionalFootprintType.none;
    double priceLevel = typicalPx;
    double strength = 0.0;

    // 1. Institutional Long Buildup: Price up + OI up + heavy volume >= 2.2x avg
    if (priceDelta > 0 && priceDeltaPct >= 1.5 && oiDelta > 0 && volRatio >= 2.2) {
      type = InstitutionalFootprintType.instLong;
      priceLevel = (candle.lowPrem + typicalPx) * 0.5; // Buyer absorption support floor
      strength = (55.0 + math.min(25.0, (volRatio - 2.0) * 12.0) + math.max(0.0, imb * 20.0))
          .clamp(50.0, 98.0)
          .toDouble();
    }
    // 2. Institutional Short Buildup: Price down + OI up + heavy volume >= 2.2x avg
    else if (priceDelta < 0 && priceDeltaPct <= -1.5 && oiDelta > 0 && volRatio >= 2.2) {
      type = InstitutionalFootprintType.instShort;
      priceLevel = (candle.highPrem + typicalPx) * 0.5; // Writer supply ceiling
      strength = (55.0 + math.min(25.0, (volRatio - 2.0) * 12.0) + math.max(0.0, (-imb) * 20.0))
          .clamp(50.0, 98.0)
          .toDouble();
    }
    // 3. Short Covering: Price sharp up + OI unwinding + volume >= 1.8x avg
    else if (priceDelta > 0 && priceDeltaPct >= 2.0 && oiDelta < 0 && volRatio >= 1.8) {
      type = InstitutionalFootprintType.shortCovering;
      priceLevel = typicalPx;
      strength = (50.0 + math.min(30.0, (volRatio - 1.5) * 12.0))
          .clamp(50.0, 95.0)
          .toDouble();
    }
    // 4. Long Unwinding: Price sharp down + OI unwinding + volume >= 1.8x avg
    else if (priceDelta < 0 && priceDeltaPct <= -2.0 && oiDelta < 0 && volRatio >= 1.8) {
      type = InstitutionalFootprintType.longUnwinding;
      priceLevel = typicalPx;
      strength = (50.0 + math.min(30.0, (volRatio - 1.5) * 12.0))
          .clamp(50.0, 95.0)
          .toDouble();
    }

    if (type == InstitutionalFootprintType.none) return null;

    final oiTag = '${oiDelta >= 0 ? "+" : ""}$oiDelta OI';
    final summary =
        '${candle.indexName} ${candle.strike} ${candle.optionType}: ${type.label} @ ₹${priceLevel.toStringAsFixed(1)} ($oiTag • Vol ${volRatio.toStringAsFixed(1)}x)';

    return InstitutionalFootprintEvent(
      footprintId: '${candle.contractId}_${candle.minuteBucketMs}_${type.name}',
      minuteBucketMs: candle.minuteBucketMs,
      istDate: candle.istDate,
      indexName: candle.indexName,
      expiry: candle.expiry,
      strike: candle.strike,
      optionType: candle.optionType,
      contractId: candle.contractId,
      type: type,
      priceLevel: double.parse(priceLevel.toStringAsFixed(2)),
      oiDelta: oiDelta,
      volRatio: volRatio,
      bidAskImbalance: imb,
      strengthScore: double.parse(strength.toStringAsFixed(1)),
      summary: summary,
    );
  }

  /// Called by OptionChainRecorder whenever closed 1-minute option candles flush.
  Future<void> ingestClosedOptionCandles(
    List<OptionCandleDeltaRecord> closedCandles,
  ) async {
    if (closedCandles.isEmpty) return;
    bool uiChanged = false;

    for (final c in closedCandles) {
      if (c.closePrem <= 0 || c.contractId.isEmpty) continue;
      final hist = _historyByContract.putIfAbsent(
        c.contractId,
        () => _ContractRollingHistory(),
      );

      // Compute rolling 10-bar baseline range & volume BEFORE adding current bar
      double avgRange = math.max(0.25, c.highPrem - c.lowPrem);
      double avgVol = math.max(1.0, c.volumeDelta.toDouble());
      if (hist.candles.isNotEmpty) {
        final slice = hist.candles.length > 10
            ? hist.candles.sublist(hist.candles.length - 10)
            : hist.candles;
        double sumR = 0.0;
        double sumV = 0.0;
        for (final h in slice) {
          sumR += math.max(0.10, h.highPrem - h.lowPrem);
          sumV += math.max(1.0, h.volumeDelta.toDouble());
        }
        avgRange = math.max(0.25, sumR / slice.length);
        avgVol = math.max(1.0, sumV / slice.length);
      }

      final curRange = math.max(0.05, c.highPrem - c.lowPrem);
      final rangeRatio = curRange / avgRange;
      final volRatio = math.max(0.0, c.volumeDelta.toDouble()) / avgVol;
      final curIv = c.iv ?? 0.0;
      final deltaIv = (hist.lastIv != null && curIv > 0) ? (curIv - hist.lastIv!) : 0.0;
      if (curIv > 0) hist.lastIv = curIv;

      // Read Session VWAP + 6/9 EMA for this exact contract
      final vwapSnap = OptionVwapEmaEngine.instance.evaluate(
        c.contractId,
        ltp: c.closePrem,
        nowMs: c.minuteBucketMs,
      );
      final sessVwap = vwapSnap.hasData ? vwapSnap.sessionVwap : c.openPrem;
      final ema6 = vwapSnap.hasData ? vwapSnap.ema6 : c.closePrem;
      final ema9 = vwapSnap.hasData ? vwapSnap.ema9 : c.openPrem;
      if (sessVwap > 0 && c.closePrem >= sessVwap) {
        hist.consecutiveClosesAboveVwap++;
      } else {
        hist.consecutiveClosesAboveVwap = 0;
      }

      final emaGapPct = ema9 > 0 ? ((ema6 - ema9) / ema9) * 100.0 : 0.0;
      final vwapDistPct = sessVwap > 0 ? ((c.closePrem - sessVwap) / sessVwap) * 100.0 : 0.0;
      final imb = c.bidAskImbalance ?? 0.0;

      final ignition = computePreSpikeIgnitionScore(
        ema6: ema6,
        ema9: ema9,
        sessionVwap: sessVwap,
        closePrem: c.closePrem,
        closesAboveVwap: hist.consecutiveClosesAboveVwap,
        volRatio: volRatio,
        deltaIv: deltaIv,
        bidAskImbalance: imb,
        rangeRatio: rangeRatio,
      );

      // 1. Persist closed-candle pre-spike feature fingerprint to SQLite
      final featureId = '${c.contractId}_${c.minuteBucketMs}';
      unawaited(ForeverDatabase.instance.upsertPreSpikeFeature({
        'feature_id': featureId,
        'minute_bucket_ms': c.minuteBucketMs,
        'ist_date': c.istDate,
        'index_name': c.indexName,
        'expiry': c.expiry,
        'strike': c.strike,
        'option_type': c.optionType,
        'contract_id': c.contractId,
        'close_prem': c.closePrem,
        'ema6_ema9_gap_pct': double.parse(emaGapPct.toStringAsFixed(3)),
        'vwap_dist_pct': double.parse(vwapDistPct.toStringAsFixed(3)),
        'closes_above_vwap': hist.consecutiveClosesAboveVwap,
        'vol_ratio': double.parse(volRatio.toStringAsFixed(2)),
        'delta_iv': double.parse(deltaIv.toStringAsFixed(3)),
        'bid_ask_imbalance': double.parse(imb.toStringAsFixed(3)),
        'greek_delta': c.greekDelta ?? 0.0,
        'gamma': c.gamma ?? 0.0,
        'range_ratio': double.parse(rangeRatio.toStringAsFixed(2)),
        'ignition_score': ignition,
        'pre_spike_label': 0,
        'future_spike_pts': 0.0,
        'future_spike_pct': 0.0,
      }));
      totalFeaturesRecorded++;

      // 2. Live Pre-Spike Ignition Alert + Custom MP3 Slot 3 Trigger!
      if (ignition >= ignitionAlertThreshold) {
        final alert = PreSpikeAlertSnapshot(
          minuteBucketMs: c.minuteBucketMs,
          indexName: c.indexName,
          expiry: c.expiry,
          strike: c.strike,
          optionType: c.optionType,
          contractId: c.contractId,
          closePrem: c.closePrem,
          ignitionScore: ignition,
          emaGapPct: emaGapPct,
          vwapDistPct: vwapDistPct,
          volRatio: volRatio,
          deltaIv: deltaIv,
          bidAskImbalance: imb,
          summary:
              '${c.indexName} ${c.strike} ${c.optionType} @ ₹${c.closePrem.toStringAsFixed(1)} • Ignition ${ignition.toStringAsFixed(0)}% (Vol ${volRatio.toStringAsFixed(1)}x, ΔIV ${deltaIv >= 0 ? "+" : ""}${deltaIv.toStringAsFixed(1)}%)',
        );
        _recentPreSpikes.removeWhere((e) => e.contractId == c.contractId);
        _recentPreSpikes.insert(0, alert);
        if (_recentPreSpikes.length > 25) _recentPreSpikes.removeLast();
        uiChanged = true;

        unawaited(SignalSoundAlertEngine.instance.triggerForPreSpike(
          indexLabel: c.indexName,
          strike: c.strike,
          optionType: c.optionType,
          candleTimestampMs: c.minuteBucketMs,
        ));
      }

      // 3. Post-Hoc Hybrid Spike Detection => Label preceding 3 candles (t-3..t-1) as PRE_SPIKE = 1
      final close3mAgo = hist.candles.length >= 3
          ? hist.candles[hist.candles.length - 3].closePrem
          : null;
      final spikeOut = detectPremiumSpike(
        openPrem: c.openPrem,
        closePrem: c.closePrem,
        rangeRatio: rangeRatio,
        volRatio: volRatio,
        close3mAgo: close3mAgo,
      );
      if (spikeOut.isSpike && hist.candles.isNotEmpty) {
        final startLookback = math.max(0, hist.candles.length - 3);
        final prevTsList = [
          for (int i = startLookback; i < hist.candles.length; i++)
            hist.candles[i].minuteBucketMs,
        ];
        if (prevTsList.isNotEmpty) {
          unawaited(ForeverDatabase.instance.markPreSpikeLabelsForWindow(
            contractId: c.contractId,
            minuteBucketsMs: prevTsList,
            futureSpikePts: spikeOut.spikePts,
            futureSpikePct: spikeOut.spikePct,
          ));
          totalLabeledPreSpikes += prevTsList.length;
        }
      }

      // 4. Institutional Entry Price-Point Detection & Labeling
      final footprint = detectInstitutionalFootprint(
        candle: c,
        volRatio: volRatio,
      );
      if (footprint != null) {
        _recentFootprints.insert(0, footprint);
        if (_recentFootprints.length > 40) _recentFootprints.removeLast();
        uiChanged = true;
        unawaited(
          ForeverDatabase.instance.upsertInstitutionalFootprint(footprint.toDbMap()),
        );
      }

      hist.candles.add(c);
      if (hist.candles.length > 30) hist.candles.removeAt(0);
    }

    if (uiChanged) versionNotifier.value++;
  }
}
