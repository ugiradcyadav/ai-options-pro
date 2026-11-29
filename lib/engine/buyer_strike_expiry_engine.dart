import 'dart:math' as math;
import '../core/models.dart';
import '../data/strike_selector.dart';
import 'risk_engine.dart';

class BuyerExpiryAssessment {
  final String selectedExpiryIso;
  final String recommendedExpiryIso;
  final double dteDays;
  final bool shouldRollToNext;
  final String reason;

  const BuyerExpiryAssessment({
    required this.selectedExpiryIso,
    required this.recommendedExpiryIso,
    required this.dteDays,
    required this.shouldRollToNext,
    required this.reason,
  });
}

class BuyerStrikeCandidate {
  final StrikeRowSnapshot row;
  final bool isCall;
  final double entryPremium;
  final double absDelta;
  final double spreadPct;
  final double chargesPerUnitInr;
  final double breakevenPremium;
  final double score;
  final String strikeTag; // 'ITM-1' | 'ATM' | 'OTM+1' | ...
  final List<String> whySelected;

  const BuyerStrikeCandidate({
    required this.row,
    required this.isCall,
    required this.entryPremium,
    required this.absDelta,
    required this.spreadPct,
    required this.chargesPerUnitInr,
    required this.breakevenPremium,
    required this.score,
    required this.strikeTag,
    required this.whySelected,
  });
}

/// Phase 4: Option-Buyer-Only Expiry & Strike Selector (works across ALL 4 indices).
class BuyerStrikeExpiryEngine {
  BuyerStrikeExpiryEngine._();

  static const double minIdealDelta = 0.40;
  static const double maxIdealDelta = 0.65;
  static const double targetIdealDelta = 0.52;

  /// Evaluates current expiry vs next expiry for option buyers (theta-burn safety on 0-DTE afternoon).
  static BuyerExpiryAssessment evaluateExpiry({
    required String activeExpiryIso,
    required List<String> availableExpiries,
    required int nowMs,
  }) {
    final nowUtc = DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true);
    final ist = nowUtc.add(const Duration(hours: 5, minutes: 30));
    final istMins = ist.hour * 60 + ist.minute;
    final dte = StrikeSelectionEngine.computeDaysToExpiry(
      activeExpiryIso,
      nowUtc: nowUtc,
    );

    String nextExpiry = activeExpiryIso;
    for (final exp in availableExpiries) {
      if (exp.compareTo(activeExpiryIso) > 0) {
        nextExpiry = exp;
        break;
      }
    }

    final isZeroDteAfternoon = dte <= 0.25 && istMins >= (13 * 60 + 30);
    if (isZeroDteAfternoon && nextExpiry != activeExpiryIso) {
      return BuyerExpiryAssessment(
        selectedExpiryIso: activeExpiryIso,
        recommendedExpiryIso: nextExpiry,
        dteDays: dte,
        shouldRollToNext: true,
        reason:
            '0-DTE afternoon theta spike (${(dte * 24).toStringAsFixed(1)}h left) — next expiry $nextExpiry preferred for buyers.',
      );
    }

    if (dte <= 0.35) {
      return BuyerExpiryAssessment(
        selectedExpiryIso: activeExpiryIso,
        recommendedExpiryIso: activeExpiryIso,
        dteDays: dte,
        shouldRollToNext: false,
        reason:
            '0-DTE active (${(dte * 24).toStringAsFixed(1)}h left) — high gamma, strict stop-loss & quick profit lock required.',
      );
    }

    return BuyerExpiryAssessment(
      selectedExpiryIso: activeExpiryIso,
      recommendedExpiryIso: activeExpiryIso,
      dteDays: dte,
      shouldRollToNext: false,
      reason:
          'Expiry $activeExpiryIso (${dte.toStringAsFixed(1)} DTE) — balanced delta-to-theta ratio for option buying.',
    );
  }

  /// Selects the optimal BUY CE / BUY PE strike from the active chain using delta, spread, liquidity & T12 breakeven.
  static BuyerStrikeCandidate? selectBestBuyerStrike({
    required UnderlyingIndex index,
    required String expiryIso,
    required bool isCall,
    required List<StrikeRowSnapshot> chainRows,
    required int nowMs,
    double maxSpreadPct = 0.80,
  }) {
    if (chainRows.isEmpty) return null;
    final exchangeSeg = index == UnderlyingIndex.sensex ? 'BFO' : 'NFO';

    // Candidate pool: buyer execution band (ATM -2 to +2), or all rows if chain is small
    final pool = chainRows.where((r) => r.offset.abs() <= 2).toList();
    final scanRows = pool.isNotEmpty ? pool : chainRows;

    BuyerStrikeCandidate? best;
    for (final r in scanRows) {
      final secId = isCall ? r.ceSecurityId : r.peSecurityId;
      final ltp = isCall ? r.ceLtp : r.peLtp;
      if (secId.isEmpty || ltp < 2.0 || r.lotSize <= 0) continue;

      final bid = isCall ? r.ceBid : r.peBid;
      final ask = isCall ? r.ceAsk : r.peAsk;
      double spreadPct = 0.25;
      if (bid != null && ask != null && bid > 0 && ask >= bid) {
        final mid = 0.5 * (bid + ask);
        if (mid > 0) spreadPct = ((ask - bid) / mid) * 100.0;
      }

      final deltaRaw = isCall ? r.ceDelta : r.peDelta;
      final absDelta = deltaRaw.abs() > 0.01 ? deltaRaw.abs() : 0.50;
      final vol = isCall ? r.ceVolume : r.peVolume;
      final oi = isCall ? r.ceOi : r.peOi;
      final theta = (isCall ? r.ceTheta : r.peTheta).abs();
      final iv = isCall ? r.ceIv : r.peIv;

      // Exact round-trip statutory cost per unit (T12 dynamic schedule)
      final costs = RiskEngine.computeRoundTripCostsAndSlippage(
        entryPremium: ltp,
        exitPremium: ltp,
        quantity: r.lotSize,
        spreadPct: spreadPct,
        barVolume: math.max(100, vol),
        exchangeSegment: exchangeSeg,
      );
      final chargesPerUnit = costs.totalStatutoryChargesInr / r.lotSize;
      final breakeven = ltp + chargesPerUnit;

      // Multi-factor buyer quality score (0..100)
      double score = 50.0;
      // 1. Delta efficiency (prefer 0.40..0.65 centered near 0.52)
      final deltaDist = (absDelta - targetIdealDelta).abs();
      if (absDelta >= minIdealDelta && absDelta <= maxIdealDelta) {
        score += 24.0 - (deltaDist * 60.0);
      } else {
        score -= math.min(25.0, deltaDist * 80.0);
      }
      // 2. Tight bid-ask spread
      if (spreadPct <= maxSpreadPct) {
        score += (maxSpreadPct - spreadPct) * 18.0;
      } else {
        score -= 22.0 + (spreadPct - maxSpreadPct) * 15.0;
      }
      // 3. Liquidity (volume + OI)
      score += math.min(12.0, math.log(math.max(1, vol + 1)) * 1.1);
      score += math.min(8.0, math.log(math.max(1, oi + 1)) * 0.7);
      // 4. Cost-drag penalty (statutory cost as % of premium)
      final costDragPct = (chargesPerUnit / ltp) * 100.0;
      score -= math.min(15.0, costDragPct * 3.0);
      // 5. Theta drag check
      final thetaDragPct = ltp > 0 ? (theta / ltp) * 100.0 : 0.0;
      if (thetaDragPct > 18.0) score -= 6.0;

      final tag = _moneynessTag(r.offset, isCall);
      final why = <String>[
        '[WHY STRIKE] ${r.strike} ${isCall ? "CE" : "PE"} ($tag) selected • Δ ${deltaRaw.toStringAsFixed(2)} (target 0.40–0.65)',
        '[LIQUIDITY] Spread ${spreadPct.toStringAsFixed(2)}% (cap ${maxSpreadPct.toStringAsFixed(2)}%) • Vol $vol • OI $oi lots',
        '[BREAKEVEN] Entry ₹${ltp.toStringAsFixed(2)} + T12 charges ₹${chargesPerUnit.toStringAsFixed(2)}/u → Breakeven ₹${breakeven.toStringAsFixed(2)}',
        if (iv != null)
          '[GREEKS] IV ${iv.toStringAsFixed(1)}% • Θ -₹${theta.toStringAsFixed(1)}/day (${thetaDragPct.toStringAsFixed(1)}% prem/day)',
      ];

      final cand = BuyerStrikeCandidate(
        row: r,
        isCall: isCall,
        entryPremium: ltp,
        absDelta: absDelta,
        spreadPct: spreadPct,
        chargesPerUnitInr: chargesPerUnit,
        breakevenPremium: breakeven,
        score: score,
        strikeTag: tag,
        whySelected: why,
      );

      if (best == null || cand.score > best.score) {
        best = cand;
      }
    }

    return best;
  }

  static String _moneynessTag(int offset, bool isCall) {
    if (offset == 0) return 'ATM';
    if (isCall) {
      return offset < 0 ? 'ITM${offset.abs()}' : 'OTM+$offset';
    } else {
      return offset > 0 ? 'ITM$offset' : 'OTM+${offset.abs()}';
    }
  }
}
