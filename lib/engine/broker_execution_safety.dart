import 'dart:math' as math;

class SpreadGuardSnapshot {
  final double spreadPts;
  final double spreadPct;
  final bool isWarning;
  final bool isCritical;
  final String label;

  const SpreadGuardSnapshot({
    required this.spreadPts,
    required this.spreadPct,
    required this.isWarning,
    required this.isCritical,
    required this.label,
  });
}

/// Option-buyer live execution safety primitives:
/// 1) NSE/BSE exchange freeze-quantity auto-slicing (lot-aligned)
/// 2) Dynamic SL trigger-to-limit buffer widened by live spread & volatility
/// 3) Live bid-ask spread-spike detector
/// 4) Angel One OrderBook & Net-Position snapshot extractors for reconciliation
class BrokerExecutionSafety {
  BrokerExecutionSafety._();

  static double snapToTick(double price, {double tickSize = 0.05}) {
    if (price <= 0) return tickSize;
    final snapped = (price / tickSize).round() * tickSize;
    return double.parse(math.max(tickSize, snapped).toStringAsFixed(2));
  }

  /// Conservative per-order exchange freeze limits (aligned down to lotSize).
  static int freezeLimitForIndex(String indexName) {
    final u = indexName.toUpperCase();
    if (u.contains('BANK')) return 600;
    if (u.contains('SENSEX')) return 1000;
    if (u.contains('FIN')) return 1800;
    return 1800;
  }

  /// Splits totalQty into exchange-safe chunks aligned to lotSize.
  static List<int> sliceQuantityByFreezeLimit({
    required int totalQty,
    required int lotSize,
    required String indexName,
  }) {
    if (totalQty <= 0 || lotSize <= 0) return const [];
    final freeze = freezeLimitForIndex(indexName);
    final maxPerOrder = math.max(lotSize, (freeze ~/ lotSize) * lotSize);
    final slices = <int>[];
    int rem = totalQty;
    while (rem > 0) {
      final chunk = rem > maxPerOrder ? maxPerOrder : rem;
      slices.add(chunk);
      rem -= chunk;
    }
    return slices;
  }

  /// Dynamic SL trigger-to-limit buffer accounting for live bid-ask spread & intraday range.
  static double computeDynamicSlLimitPrice({
    required String side,
    required double triggerPrice,
    double liveSpreadPts = 0.0,
    double recentRangePts = 0.0,
    double tickSize = 0.05,
  }) {
    final rawBuf = math.max(
      0.50,
      math.max(
        triggerPrice * 0.015,
        math.max(liveSpreadPts * 1.5, recentRangePts * 0.35),
      ),
    );
    final cappedBuf = math.min(rawBuf, math.max(2.50, triggerPrice * 0.06));
    if (side == 'BUY') {
      return snapToTick(math.max(tickSize, triggerPrice - cappedBuf), tickSize: tickSize);
    }
    return snapToTick(triggerPrice + cappedBuf, tickSize: tickSize);
  }

  /// Detects abnormal bid-ask spread explosions on live option ticks.
  static SpreadGuardSnapshot evaluateSpreadSpike({
    required double? bestBid,
    required double? bestAsk,
    required double ltp,
    double warnPct = 1.5,
    double criticalPct = 3.0,
  }) {
    if (bestBid == null || bestAsk == null || bestBid <= 0 || bestAsk < bestBid) {
      return const SpreadGuardSnapshot(
        spreadPts: 0.0,
        spreadPct: 0.0,
        isWarning: false,
        isCritical: false,
        label: 'OK',
      );
    }
    final pts = bestAsk - bestBid;
    final mid = (bestAsk + bestBid) / 2.0;
    final pct = mid > 0 ? (pts / mid) * 100.0 : 0.0;
    final crit = pct >= criticalPct;
    final warn = !crit && pct >= warnPct;
    final lbl = crit
        ? 'CRITICAL SPREAD ${pct.toStringAsFixed(1)}%'
        : (warn ? 'WIDE SPREAD ${pct.toStringAsFixed(1)}%' : 'OK');
    return SpreadGuardSnapshot(
      spreadPts: pts,
      spreadPct: pct,
      isWarning: warn,
      isCritical: crit,
      label: lbl,
    );
  }

  /// Extracts total net open quantity for [symbolToken] from Angel One getPosition payload.
  static int extractBrokerNetQty(
    List<Map<String, dynamic>> positions,
    String symbolToken,
  ) {
    if (symbolToken.isEmpty) return 0;
    int net = 0;
    for (final p in positions) {
      final tok = (p['symboltoken'] ?? p['token'] ?? '').toString().trim();
      if (tok != symbolToken) continue;
      net += int.tryParse((p['netqty'] ?? '0').toString().trim()) ?? 0;
    }
    return net;
  }

  /// Finds a specific order row by orderid in Angel One getOrderBook payload.
  static Map<String, dynamic>? findOrderById(
    List<Map<String, dynamic>> orders,
    String orderId,
  ) {
    if (orderId.isEmpty) return null;
    for (final o in orders) {
      final id = (o['orderid'] ?? o['uniqueorderid'] ?? '').toString().trim();
      if (id == orderId) return o;
    }
    return null;
  }
}
