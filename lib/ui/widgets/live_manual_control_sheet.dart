import 'package:flutter/material.dart';
import '../../data/angel_smartapi_engine.dart';
import '../../engine/manual_live_execution_guard.dart';
import '../theme/quant_theme.dart';

class LiveManualControlSheet {
  LiveManualControlSheet._();

  static Future<void> show(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => const _LiveManualControlBody(),
    );
  }
}

class _LiveManualControlBody extends StatelessWidget {
  const _LiveManualControlBody();

  String _fmtIst(int epochMs) {
    if (epochMs <= 0) return '--:--:--';
    final ist = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    final hh = ist.hour.toString().padLeft(2, '0');
    final mm = ist.minute.toString().padLeft(2, '0');
    final ss = ist.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.of(context).size.height * 0.85;
    return ValueListenableBuilder<int>(
      valueListenable: ManualLiveExecutionGuard.instance.versionNotifier,
      builder: (context, _, __) {
        final guard = ManualLiveExecutionGuard.instance;
        final isLive = guard.isLiveExecutionEnabled;
        final jwtOk = AngelSmartApiEngine.instance.hasValidJwt;
        final logs = guard.auditLog;

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Live Execution Control (Manual Only)',
                              style: QuantTheme.heading(size: 14),
                            ),
                            Text(
                              'Angel One SmartAPI • Auto-Punch Hard-Locked 🔒',
                              style: QuantTheme.mono(
                                size: 8.6,
                                color: isLive
                                    ? QuantTheme.positive
                                    : QuantTheme.warning,
                                weight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // Live vs Paper Mode Switch Card
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: QuantTheme.bgMain,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isLive
                            ? QuantTheme.positive.withOpacity(0.55)
                            : QuantTheme.warning.withOpacity(0.55),
                      ),
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    isLive
                                        ? 'LIVE EXECUTION ENABLED (MANUAL ONLY)'
                                        : 'PAPER SIMULATION MODE',
                                    style: QuantTheme.mono(
                                      size: 9.8,
                                      color: isLive
                                          ? QuantTheme.positive
                                          : QuantTheme.warning,
                                      weight: FontWeight.w800,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    isLive
                                        ? 'Only orders confirmed by your tap in Quick-Trade are sent to Angel One.'
                                        : 'Orders execute in virtual paper simulator only.',
                                    style: QuantTheme.mono(
                                      size: 8.2,
                                      color: QuantTheme.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Switch(
                              value: isLive,
                              activeColor: QuantTheme.positive,
                              onChanged: (v) =>
                                  guard.setLiveExecutionEnabled(v),
                            ),
                          ],
                        ),
                        const Divider(color: QuantTheme.border, height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                'Auto Physical Stop-Loss on Broker Server',
                                style: QuantTheme.mono(
                                  size: 8.6,
                                  color: QuantTheme.textPrimary,
                                  weight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Switch(
                              value: guard.autoAttachBrokerSl,
                              activeColor: QuantTheme.headerNavy,
                              onChanged: (v) =>
                                  guard.setAutoAttachBrokerSl(v),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Angel JWT: ${jwtOk ? "CONNECTED ✓" : "LOGIN REQUIRED"}',
                              style: QuantTheme.mono(
                                size: 8.3,
                                color: jwtOk
                                    ? QuantTheme.positive
                                    : QuantTheme.negative,
                                weight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              'Manual Live: ${guard.manualLiveOrdersCount} • Blocked Auto: ${guard.blockedAutoPunchCount}',
                              style: QuantTheme.mono(
                                size: 8.3,
                                color: QuantTheme.headerNavy,
                                weight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'LIVE ORDER & BLOCKED AUTO-PUNCH AUDIT LOG',
                    style: QuantTheme.mono(
                      size: 8.5,
                      color: QuantTheme.textSecondary,
                      weight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Expanded(
                    child: logs.isEmpty
                        ? Center(
                            child: Text(
                              'No live or blocked orders logged yet.\nTap any strike in Option Chain / Flow Tape / Pre-Spike to place a confirmed manual trade.',
                              textAlign: TextAlign.center,
                              style: QuantTheme.label(size: 10.5),
                            ),
                          )
                        : ListView.separated(
                            itemCount: logs.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 5),
                            itemBuilder: (_, i) {
                              final e = logs[i];
                              final col = e.status == 'MANUAL_LIVE_SENT'
                                  ? QuantTheme.positive
                                  : (e.status == 'BLOCKED_AUTO_PUNCH' ||
                                          e.status == 'MANUAL_LIVE_FAILED'
                                      ? QuantTheme.negative
                                      : QuantTheme.headerNavy);
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 9, vertical: 7),
                                decoration: BoxDecoration(
                                  color: QuantTheme.bgMain,
                                  borderRadius: BorderRadius.circular(8),
                                  border:
                                      Border.all(color: col.withOpacity(0.40)),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Expanded(
                                          child: Text(
                                            '${_fmtIst(e.timestampMs)} IST • ${e.symbol} ${e.side} (${e.quantity})',
                                            style: QuantTheme.mono(
                                              size: 8.6,
                                              color: col,
                                              weight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                        Text(
                                          e.status,
                                          style: QuantTheme.mono(
                                            size: 7.9,
                                            color: col,
                                            weight: FontWeight.w800,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '₹${e.price.toStringAsFixed(1)} • ID: ${e.orderId} • ${e.note}',
                                      style: QuantTheme.mono(
                                        size: 8.1,
                                        color: QuantTheme.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
