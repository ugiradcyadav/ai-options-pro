import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../engine/monthly_institutional_tracker.dart';
import '../theme/quant_theme.dart';

class MonthlyInstitutionalCard extends StatelessWidget {
  final UnderlyingIndex index;
  final double liveSpot;

  const MonthlyInstitutionalCard({
    super.key,
    required this.index,
    required this.liveSpot,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: MonthlyInstitutionalTrackerEngine.instance.versionNotifier,
      builder: (context, _, __) {
        final tracker = MonthlyInstitutionalTrackerEngine.instance;
        final snap = tracker.latestFor(index);
        final syncing = tracker.isSyncingCycle;

        final verdictCol = snap.chainActionVerdict.contains('BULL')
            ? QuantTheme.positive
            : (snap.chainActionVerdict.contains('BEAR')
                ? QuantTheme.negative
                : QuantTheme.headerNavy);

        return QuantPanel(
          padding: const EdgeInsets.all(12),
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
                          'Monthly Expiry Institutional Game (${index.label})',
                          style: QuantTheme.heading(size: 12),
                        ),
                        Text(
                          snap.monthlyExpiryIso.isNotEmpty
                              ? 'Current Monthly: ${snap.monthlyExpiryIso} • NSE Cycle: ${snap.nseCycleDaysStored}d'
                              : 'Auto-tracks Monthly Expiry OI + Futures + NSE FII/Pro Cycle',
                          style: QuantTheme.mono(
                              size: 9, color: QuantTheme.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: syncing
                        ? null
                        : () => tracker.syncMonthlyParticipantCycle(
                              activeIndex: index,
                              activeSpot: liveSpot,
                            ),
                    icon: Icon(
                      syncing ? Icons.hourglass_top_rounded : Icons.sync_rounded,
                      size: 14,
                    ),
                    label: Text(
                      syncing ? 'SYNCING...' : 'SYNC CYCLE',
                      style: QuantTheme.mono(
                          size: 9,
                          color: QuantTheme.headerNavy,
                          weight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                decoration: BoxDecoration(
                  color: verdictCol.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: verdictCol.withOpacity(0.45)),
                ),
                child: Text(
                  snap.combinedHeadline,
                  style: QuantTheme.mono(
                      size: 9.5, color: verdictCol, weight: FontWeight.w800),
                ),
              ),
              const SizedBox(height: 8),
              // Layer 1: Live Monthly Expiry Chain + Monthly Futures
              Row(
                children: [
                  _metricCell(
                    'MONTHLY PCR',
                    snap.monthlyPcr > 0 ? snap.monthlyPcr.toStringAsFixed(2) : 'N/A',
                    snap.monthlyPcr >= 1.05
                        ? QuantTheme.positive
                        : (snap.monthlyPcr > 0 && snap.monthlyPcr <= 0.90
                            ? QuantTheme.negative
                            : QuantTheme.textPrimary),
                  ),
                  const SizedBox(width: 6),
                  _metricCell(
                    'CE OI / Δ',
                    '${MonthlyInstitutionalTrackerEngine.formatCompactContracts(snap.totalMonthlyCeOi)} (${MonthlyInstitutionalTrackerEngine.formatSignedCompact(snap.netMonthlyCeOiDelta)})',
                    QuantTheme.negative,
                  ),
                  const SizedBox(width: 6),
                  _metricCell(
                    'PE OI / Δ',
                    '${MonthlyInstitutionalTrackerEngine.formatCompactContracts(snap.totalMonthlyPeOi)} (${MonthlyInstitutionalTrackerEngine.formatSignedCompact(snap.netMonthlyPeOiDelta)})',
                    QuantTheme.positive,
                  ),
                ],
              ),
              if (snap.monthlyFuturesPrice != null && snap.monthlyFuturesPrice! > 0) ...[
                const SizedBox(height: 5),
                Text(
                  'Monthly Futures: ₹${snap.monthlyFuturesPrice!.toStringAsFixed(1)} • Basis ${snap.futuresBasisPts != null ? "${snap.futuresBasisPts! >= 0 ? "+" : ""}${snap.futuresBasisPts!.toStringAsFixed(1)} pts" : "N/A"}',
                  style: QuantTheme.mono(size: 9.5, color: QuantTheme.textSecondary),
                ),
              ],
              if (snap.topActiveStrikes.isNotEmpty) ...[
                const SizedBox(height: 7),
                Text('KEY MONTHLY EXPIRY STRIKE ACTIONS (ADD-ON / CONTINUE / REDUCE)',
                    style: QuantTheme.mono(
                        size: 8.5,
                        color: QuantTheme.textSecondary,
                        weight: FontWeight.w800)),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: snap.topActiveStrikes.map((s) {
                    final col = s.directionalBias == 'BULLISH'
                        ? QuantTheme.positive
                        : (s.directionalBias == 'BEARISH'
                            ? QuantTheme.negative
                            : QuantTheme.textSecondary);
                    return Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 4),
                      decoration: BoxDecoration(
                        color: col.withOpacity(0.10),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: col.withOpacity(0.4)),
                      ),
                      child: Text(
                        '${s.strike}${s.optionType} ${s.positioningTag} (${MonthlyInstitutionalTrackerEngine.formatSignedCompact(s.oiChangeLots)})',
                        style: QuantTheme.mono(
                            size: 8.8, color: col, weight: FontWeight.w800),
                      ),
                    );
                  }).toList(),
                ),
              ],
              // Layer 2: Official NSE Multi-Day FII & Pro Exact Contracts
              if (snap.fiiShift != null || snap.proShift != null) ...[
                const Divider(color: QuantTheme.border, height: 16),
                Text(
                  'OFFICIAL NSE MONTHLY CYCLE CONTRACTS (${snap.nseCycleDaysStored}d • Latest ${snap.latestNseDate})',
                  style: QuantTheme.mono(
                      size: 8.5,
                      color: QuantTheme.textSecondary,
                      weight: FontWeight.w800),
                ),
                const SizedBox(height: 5),
                if (snap.fiiShift != null) _participantShiftBox(snap.fiiShift!),
                if (snap.proShift != null) ...[
                  const SizedBox(height: 6),
                  _participantShiftBox(snap.proShift!),
                ],
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _metricCell(String label, String val, Color col) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
          decoration: BoxDecoration(
            color: QuantTheme.bgMain,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: QuantTheme.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: QuantTheme.mono(
                      size: 8, color: QuantTheme.textSecondary)),
              Text(val,
                  style: QuantTheme.mono(
                      size: 9.2, color: col, weight: FontWeight.w800)),
            ],
          ),
        ),
      );

  Widget _participantShiftBox(ParticipantCycleShift p) {
    final fmt = MonthlyInstitutionalTrackerEngine.formatCompactContracts;
    final sFmt = MonthlyInstitutionalTrackerEngine.formatSignedCompact;
    final col = p.postureLabel.contains('BULL') || p.postureLabel.contains('COVER')
        ? QuantTheme.positive
        : (p.postureLabel.contains('BEAR') || p.postureLabel.contains('BOOK')
            ? QuantTheme.negative
            : QuantTheme.headerNavy);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: QuantTheme.bgMain,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: col.withOpacity(0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${p.participant} • ${p.postureLabel}',
                style: QuantTheme.mono(
                    size: 9.5, color: col, weight: FontWeight.w800),
              ),
              Text(
                'Fut Long ${p.futLongRatioPct.toStringAsFixed(1)}% (1d ${sFmt(p.delta1dNetFut)})',
                style: QuantTheme.mono(
                    size: 8.8, color: QuantTheme.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            'CE Long: ${fmt(p.latestCallLong)} (1d ${sFmt(p.delta1dCallLong)} | Cyc ${sFmt(p.deltaCycleCallLong)})  •  CE Short: ${fmt(p.latestCallShort)} (1d ${sFmt(p.delta1dCallShort)})',
            style: QuantTheme.mono(size: 8.6, color: QuantTheme.textPrimary),
          ),
          Text(
            'PE Long: ${fmt(p.latestPutLong)} (1d ${sFmt(p.delta1dPutLong)} | Cyc ${sFmt(p.deltaCyclePutLong)})  •  PE Short: ${fmt(p.latestPutShort)} (1d ${sFmt(p.delta1dPutShort)})',
            style: QuantTheme.mono(size: 8.6, color: QuantTheme.textPrimary),
          ),
        ],
      ),
    );
  }
}
