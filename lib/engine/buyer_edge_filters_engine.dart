import 'dart:math' as math;
import '../core/models.dart';
import '../data/strike_selector.dart';
import 'math_greeks.dart';

class IvPercentileReport {
  final double currentAtmIvPct;
  final double? ivPercentile; // 0..100 (% of stored days below current IV)
  final double? ivRank; // 0..100 ((cur - min) / (max - min) * 100)
  final int historyDays;
  final double vegaToDeltaRatio;
  final bool ivCrushRiskBlocked;
  final String badge; // 'LOW IV' | 'NORMAL IV' | 'HIGH IV' | 'IV CRUSH SHIELD' | 'WARMING UP'
  final String note;

  const IvPercentileReport({
    required this.currentAtmIvPct,
    required this.ivPercentile,
    required this.ivRank,
    required this.historyDays,
    required this.vegaToDeltaRatio,
    required this.ivCrushRiskBlocked,
    required this.badge,
    required this.note,
  });
}

class MaxPainPinReport {
  final int maxPainStrike;
  final double distancePct;
  final double dteDays;
  final double netGexCr;
  final bool isPinnedTrap;
  final String note;

  const MaxPainPinReport({
    required this.maxPainStrike,
    required this.distancePct,
    required this.dteDays,
    required this.netGexCr,
    required this.isPinnedTrap,
    required this.note,
  });
}

class ShortCoveringReport {
  final String direction; // 'CE_SHORT_COVERING' | 'PE_SHORT_COVERING' | 'NONE'
  final int unwindingLots;
  final double confidenceBoostPct;
  final String summary;

  const ShortCoveringReport({
    required this.direction,
    required this.unwindingLots,
    required this.confidenceBoostPct,
    required this.summary,
  });

  bool get isCeCovering => direction == 'CE_SHORT_COVERING';
  bool get isPeCovering => direction == 'PE_SHORT_COVERING';
  bool get isActive => direction != 'NONE';
}

class BuyerEdgeSnapshot {
  final String indexLabel;
  final IvPercentileReport ivReport;
  final MaxPainPinReport maxPainReport;
  final ShortCoveringReport shortCoveringReport;
  final bool vetoNewEntries;
  final String vetoReason;

  const BuyerEdgeSnapshot({
    required this.indexLabel,
    required this.ivReport,
    required this.maxPainReport,
    required this.shortCoveringReport,
    required this.vetoNewEntries,
    required this.vetoReason,
  });

  static BuyerEdgeSnapshot collecting(String indexLabel) => BuyerEdgeSnapshot(
        indexLabel: indexLabel,
        ivReport: const IvPercentileReport(
          currentAtmIvPct: 0.0,
          ivPercentile: null,
          ivRank: null,
          historyDays: 0,
          vegaToDeltaRatio: 0.0,
          ivCrushRiskBlocked: false,
          badge: 'WARMING UP',
          note: 'Waiting for live ATM IV quotes...',
        ),
        maxPainReport: const MaxPainPinReport(
          maxPainStrike: 0,
          distancePct: 0.0,
          dteDays: 0.0,
          netGexCr: 0.0,
          isPinnedTrap: false,
          note: 'Waiting for option chain...',
        ),
        shortCoveringReport: const ShortCoveringReport(
          direction: 'NONE',
          unwindingLots: 0,
          confidenceBoostPct: 0.0,
          summary: 'No active writer short-covering detected.',
        ),
        vetoNewEntries: false,
        vetoReason: '',
      );
}

/// Option-Buyer-Only Edge Filters:
/// 1) 30-90d IV Percentile (IVP) / IV Rank (IVR) + Event IV-Crush Shield
/// 2) Expiry / Low-DTE Max Pain Pinning Blocker
/// 3) ATM/ITM Writer Short-Covering Momentum Trigger
class BuyerEdgeFiltersEngine {
  BuyerEdgeFiltersEngine._();

  static const double ivCrushBlockIvpThreshold = 80.0;
  static const int minDaysForStrictIvp = 10;
  static const double maxPainPinBandPct = 0.20; // ±0.20% around Max Pain

  static IvPercentileReport evaluateIvPercentile({
    required double currentAtmIvPct,
    required List<double> historicalDailyIvs,
    double atmVega = 0.0,
    double atmDeltaAbs = 0.50,
  }) {
    final validHist = historicalDailyIvs.where((v) => v > 0 && v < 250).toList();
    final vegaDelta =
        atmVega.abs() / math.max(0.10, atmDeltaAbs.abs());

    if (currentAtmIvPct <= 0) {
      return IvPercentileReport(
        currentAtmIvPct: 0.0,
        ivPercentile: null,
        ivRank: null,
        historyDays: validHist.length,
        vegaToDeltaRatio: vegaDelta,
        ivCrushRiskBlocked: false,
        badge: 'WARMING UP',
        note: 'Waiting for valid ATM IV...',
      );
    }

    double? ivp;
    double? ivr;
    if (validHist.length >= 2) {
      int below = 0;
      double minIv = validHist.first;
      double maxIv = validHist.first;
      for (final v in validHist) {
        if (v < currentAtmIvPct) below++;
        if (v < minIv) minIv = v;
        if (v > maxIv) maxIv = v;
      }
      ivp = (below / validHist.length) * 100.0;
      final span = maxIv - minIv;
      ivr = span > 0.25
          ? (((currentAtmIvPct - minIv) / span) * 100.0).clamp(0.0, 100.0).toDouble()
          : 50.0;
    }

    final bool strictIvpBlock = validHist.length >= minDaysForStrictIvp &&
        ivp != null &&
        ivp >= ivCrushBlockIvpThreshold;
    final bool extremeEventSpike =
        currentAtmIvPct >= 35.0 && vegaDelta >= 18.0;
    final bool blocked = strictIvpBlock || extremeEventSpike;

    String badge = 'NORMAL IV';
    if (blocked) {
      badge = 'IV CRUSH SHIELD';
    } else if (ivp == null || validHist.length < minDaysForStrictIvp) {
      badge = 'WARMING UP (${validHist.length}d)';
    } else if (ivp >= 65.0) {
      badge = 'ELEVATED IV';
    } else if (ivp <= 30.0) {
      badge = 'CHEAP IV (IDEAL)';
    }

    final ivpTxt = ivp != null ? '${ivp.toStringAsFixed(0)}%' : 'N/A';
    final ivrTxt = ivr != null ? '${ivr.toStringAsFixed(0)}%' : 'N/A';
    final note = blocked
        ? 'IV CRUSH RISK: ATM IV ${currentAtmIvPct.toStringAsFixed(1)}% (IVP $ivpTxt / IVR $ivrTxt, V/Δ ${vegaDelta.toStringAsFixed(1)}) — avoid overpaying for naked options.'
        : 'ATM IV ${currentAtmIvPct.toStringAsFixed(1)}% • IVP $ivpTxt • IVR $ivrTxt (${validHist.length}d) • V/Δ ${vegaDelta.toStringAsFixed(1)}';

    return IvPercentileReport(
      currentAtmIvPct: currentAtmIvPct,
      ivPercentile: ivp,
      ivRank: ivr,
      historyDays: validHist.length,
      vegaToDeltaRatio: vegaDelta,
      ivCrushRiskBlocked: blocked,
      badge: badge,
      note: note,
    );
  }

  static MaxPainPinReport evaluateMaxPainPinning({
    required List<StrikeRowSnapshot> chainRows,
    required double spot,
    required String expiryIso,
    required double signedSpotMom,
    int? nowMs,
  }) {
    if (chainRows.isEmpty || spot <= 0 || expiryIso.isEmpty) {
      return const MaxPainPinReport(
        maxPainStrike: 0,
        distancePct: 0.0,
        dteDays: 0.0,
        netGexCr: 0.0,
        isPinnedTrap: false,
        note: 'Max Pain waiting for live chain.',
      );
    }

    final tYears = StrikeSelectionEngine.computeFractionalYearsToExpiryIst(
      expiryIso,
      nowUtc: nowMs != null ? DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true) : null,
    );
    final dteDays = tYears * 365.0;
    final gex = MathGreeksEngine.computeDealerPositioning(
      chainRows,
      spot,
      timeYears: tYears,
    );
    final mp = gex.maxPainStrike;
    if (mp <= 0) {
      return MaxPainPinReport(
        maxPainStrike: 0,
        distancePct: 0.0,
        dteDays: dteDays,
        netGexCr: gex.netGexCr,
        isPinnedTrap: false,
        note: 'Max Pain unavailable.',
      );
    }

    final distPct = ((spot - mp).abs() / spot) * 100.0;
    final bool nearExpiry = dteDays <= 0.65;
    final bool insidePinBand = distPct <= maxPainPinBandPct;
    final bool weakMom = signedSpotMom.abs() < 0.0008;
    final bool dealerPinningGex = gex.netGexCr >= -0.05;
    final bool pinned = nearExpiry && insidePinBand && weakMom && dealerPinningGex;

    final note = pinned
        ? 'MAX PAIN PIN TRAP: Spot ${spot.toStringAsFixed(0)} glued to Max Pain $mp (${distPct.toStringAsFixed(2)}% away, ${dteDays.toStringAsFixed(2)} DTE) — theta burn zone.'
        : 'Max Pain $mp (${distPct.toStringAsFixed(2)}% away • ${dteDays.toStringAsFixed(1)} DTE • Net GEX ${gex.netGexCr >= 0 ? "+" : ""}${gex.netGexCr.toStringAsFixed(1)} Cr)';

    return MaxPainPinReport(
      maxPainStrike: mp,
      distancePct: distPct,
      dteDays: dteDays,
      netGexCr: gex.netGexCr,
      isPinnedTrap: pinned,
      note: note,
    );
  }

  /// Detects aggressive ATM/ITM CE or PE writer OI unwinding (Short Covering) that fuels buyer spikes.
  static ShortCoveringReport evaluateWriterShortCovering({
    required List<StrikeRowSnapshot> chainRows,
    required double signedSpotMom,
    int lookbackMinutes = 15,
    int minUnwindLots = 40000,
  }) {
    if (chainRows.isEmpty) {
      return const ShortCoveringReport(
        direction: 'NONE',
        unwindingLots: 0,
        confidenceBoostPct: 0.0,
        summary: 'No chain rows for short-covering scan.',
      );
    }

    int ceUnwind = 0;
    int peUnwind = 0;
    int validRows = 0;

    for (final r in chainRows) {
      if (r.offset.abs() > 2) continue;
      final cChg = lookbackMinutes == 5
          ? r.ceOiChange5m
          : (lookbackMinutes == 60 ? r.ceOiChange60m : r.ceOiChange15m);
      final pChg = lookbackMinutes == 5
          ? r.peOiChange5m
          : (lookbackMinutes == 60 ? r.peOiChange60m : r.peOiChange15m);
      if (cChg != null) {
        validRows++;
        if (cChg < 0) ceUnwind += cChg.abs();
      }
      if (pChg != null) {
        validRows++;
        if (pChg < 0) peUnwind += pChg.abs();
      }
    }

    if (validRows == 0) {
      return const ShortCoveringReport(
        direction: 'NONE',
        unwindingLots: 0,
        confidenceBoostPct: 0.0,
        summary: 'Collecting OI delta snapshots for short-covering scan...',
      );
    }

    if (ceUnwind >= minUnwindLots &&
        ceUnwind > (peUnwind * 1.35) &&
        signedSpotMom >= 0.00025) {
      return ShortCoveringReport(
        direction: 'CE_SHORT_COVERING',
        unwindingLots: ceUnwind,
        confidenceBoostPct: 8.0,
        summary:
            'CE WRITER SHORT COVERING: -$ceUnwind CE OI unwinding near ATM while spot rises (+${(signedSpotMom * 100).toStringAsFixed(2)}%) — bullish spike fuel (+8% conf).',
      );
    }

    if (peUnwind >= minUnwindLots &&
        peUnwind > (ceUnwind * 1.35) &&
        signedSpotMom <= -0.00025) {
      return ShortCoveringReport(
        direction: 'PE_SHORT_COVERING',
        unwindingLots: peUnwind,
        confidenceBoostPct: 8.0,
        summary:
            'PE WRITER SHORT COVERING: -$peUnwind PE OI unwinding near ATM while spot falls (${(signedSpotMom * 100).toStringAsFixed(2)}%) — bearish flush fuel (+8% conf).',
      );
    }

    return const ShortCoveringReport(
      direction: 'NONE',
      unwindingLots: 0,
      confidenceBoostPct: 0.0,
      summary: 'No aggressive ATM writer short-covering unwind right now.',
    );
  }

  /// Combines all 3 Option-Buyer Edge Filters into a single snapshot.
  static BuyerEdgeSnapshot evaluateAll({
    required String indexLabel,
    required String expiryIso,
    required double spot,
    required List<StrikeRowSnapshot> chainRows,
    required double signedSpotMom,
    required List<double> historicalDailyIvs,
    int lookbackMinutes = 15,
    int? nowMs,
  }) {
    StrikeRowSnapshot? atm;
    int bestOff = 999999;
    for (final r in chainRows) {
      if (r.offset.abs() < bestOff) {
        bestOff = r.offset.abs();
        atm = r;
      }
    }

    double atmIv = 0.0;
    double atmVega = 0.0;
    double atmDeltaAbs = 0.50;
    if (atm != null) {
      final ceIv = atm.ceIv ?? 0.0;
      final peIv = atm.peIv ?? 0.0;
      if (ceIv > 0 && peIv > 0) {
        atmIv = 0.5 * (ceIv + peIv);
      } else {
        atmIv = math.max(ceIv, peIv);
      }
      atmVega = 0.5 * (atm.ceVega.abs() + atm.peVega.abs());
      atmDeltaAbs = 0.5 * (atm.ceDelta.abs() + atm.peDelta.abs());
    }

    final ivRep = evaluateIvPercentile(
      currentAtmIvPct: atmIv,
      historicalDailyIvs: historicalDailyIvs,
      atmVega: atmVega,
      atmDeltaAbs: atmDeltaAbs,
    );
    final mpRep = evaluateMaxPainPinning(
      chainRows: chainRows,
      spot: spot,
      expiryIso: expiryIso,
      signedSpotMom: signedSpotMom,
      nowMs: nowMs,
    );
    final scRep = evaluateWriterShortCovering(
      chainRows: chainRows,
      signedSpotMom: signedSpotMom,
      lookbackMinutes: lookbackMinutes,
    );

    bool veto = false;
    String vetoReason = '';
    if (ivRep.ivCrushRiskBlocked) {
      veto = true;
      vetoReason = ivRep.note;
    } else if (mpRep.isPinnedTrap && !scRep.isActive) {
      veto = true;
      vetoReason = mpRep.note;
    }

    return BuyerEdgeSnapshot(
      indexLabel: indexLabel,
      ivReport: ivRep,
      maxPainReport: mpRep,
      shortCoveringReport: scRep,
      vetoNewEntries: veto,
      vetoReason: vetoReason,
    );
  }
}
