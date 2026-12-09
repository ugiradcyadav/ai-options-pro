import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../engine/live_trade_bracket_manager.dart';
import '../theme/quant_theme.dart';

/// Opens when user taps the "Trail Lock" button on any live/paper running position.
/// Never hardcodes points: asks exact BE trigger pts, Trail Lock activation price (expiry-friendly),
/// Profit Lock % (default 90% = 10% breathing space), and optional Partial TP1 scale-out.
class TrailLockConfigSheet {
  TrailLockConfigSheet._();

  static Future<String?> show(
    BuildContext context, {
    required ManagedBracketTrade bracket,
  }) async {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _TrailLockSheetBody(bracket: bracket),
    );
  }
}

class _TrailLockSheetBody extends StatefulWidget {
  final ManagedBracketTrade bracket;
  const _TrailLockSheetBody({required this.bracket});

  @override
  State<_TrailLockSheetBody> createState() => _TrailLockSheetBodyState();
}

class _TrailLockSheetBodyState extends State<_TrailLockSheetBody> {
  late bool _beEnabled;
  late bool _trailArmed;
  late bool _tp1Enabled;
  late double _lockPct;
  late double _tp1Pct;

  late final TextEditingController _bePtsCtrl;
  late final TextEditingController _trailPriceCtrl;
  late final TextEditingController _tp1PriceCtrl;

  @override
  void initState() {
    super.initState();
    final b = widget.bracket;
    _beEnabled = b.breakEvenEnabled;
    _trailArmed = true; // Tapping Trail Lock button prepares to arm immediately
    _lockPct = b.profitLockPct > 0 ? b.profitLockPct : 90.0;
    _tp1Enabled = b.tp1Price > 0 && !b.tp1Booked && b.remainingQuantity >= b.lotSize * 2;
    _tp1Pct = b.tp1ExitPct > 0 ? b.tp1ExitPct : 50.0;

    // Smart non-hardcoded defaults: scale cleanly for low-premium expiry options
    final defaultBePts = b.beTriggerPts > 0
        ? b.beTriggerPts
        : (b.entryPrice < 30.0 ? math.max(3.0, (b.entryPrice * 0.25).roundToDouble()) : 10.0);
    final defaultTrailAct = b.trailActivationPrice > 0
        ? b.trailActivationPrice
        : (b.side == 'BUY'
            ? LiveTradeBracketManager.snapToTick(
                b.entryPrice + (b.entryPrice < 30.0 ? math.max(5.0, b.entryPrice * 0.40) : 15.0))
            : LiveTradeBracketManager.snapToTick(
                math.max(0.05, b.entryPrice - (b.entryPrice < 30.0 ? math.max(5.0, b.entryPrice * 0.40) : 15.0))));
    final defaultTp1 = b.tp1Price > 0
        ? b.tp1Price
        : (b.side == 'BUY'
            ? LiveTradeBracketManager.snapToTick(b.entryPrice * 1.14)
            : LiveTradeBracketManager.snapToTick(math.max(0.05, b.entryPrice * 0.86)));

    _bePtsCtrl = TextEditingController(text: defaultBePts.toStringAsFixed(1));
    _trailPriceCtrl = TextEditingController(text: defaultTrailAct.toStringAsFixed(2));
    _tp1PriceCtrl = TextEditingController(text: defaultTp1.toStringAsFixed(2));
  }

  @override
  void dispose() {
    _bePtsCtrl.dispose();
    _trailPriceCtrl.dispose();
    _tp1PriceCtrl.dispose();
    super.dispose();
  }

  Future<void> _apply() async {
    final b = widget.bracket;
    final bePts = double.tryParse(_bePtsCtrl.text.trim()) ?? 10.0;
    final trailAct = double.tryParse(_trailPriceCtrl.text.trim()) ?? b.trailActivationPrice;
    final tp1Px = _tp1Enabled ? (double.tryParse(_tp1PriceCtrl.text.trim()) ?? 0.0) : 0.0;

    final note = await LiveTradeBracketManager.instance.armCustomTrailAndBeLock(
      bracketId: b.id,
      breakEvenEnabled: _beEnabled,
      beTriggerPts: bePts,
      trailingLockArmed: _trailArmed,
      trailActivationPrice: trailAct,
      profitLockPct: _lockPct,
      tp1Price: tp1Px,
      tp1ExitPct: _tp1Pct,
    );
    if (mounted) Navigator.of(context).pop(note);
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.bracket;
    final beLockPx = b.computedBeLockPrice;
    final breathingPct = (100.0 - _lockPct).toStringAsFixed(0);
    final canScaleOut = !b.tp1Booked && b.remainingQuantity >= b.lotSize * 2;
    final bePtsNow = double.tryParse(_bePtsCtrl.text.trim()) ?? 10.0;
    final beActPreview = b.side == 'BUY'
        ? LiveTradeBracketManager.snapToTick(b.entryPrice + bePtsNow)
        : LiveTradeBracketManager.snapToTick(math.max(0.05, b.entryPrice - bePtsNow));

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
            16, 14, 16, MediaQuery.of(context).viewInsets.bottom + 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Trail Lock & BE Control',
                            style: QuantTheme.heading(size: 15)),
                        Text(
                          '${b.tradingSymbol} • Entry ₹${b.entryPrice.toStringAsFixed(2)} • LTP ₹${b.lastLtp.toStringAsFixed(2)} • Qty ${b.remainingQuantity}',
                          style: QuantTheme.mono(
                              size: 10, color: QuantTheme.textSecondary),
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
              // Charges-aware BE guarantee box
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: QuantTheme.positive.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: QuantTheme.positive.withOpacity(0.4)),
                ),
                child: Text(
                  'Charges-Safe BE Lock Price: ₹${beLockPx.toStringAsFixed(2)} (Entry + ₹2.00 min & covers Buy+Sell charges).',
                  style: QuantTheme.mono(
                    size: 10,
                    color: QuantTheme.textPrimary,
                    weight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              // 1. BE Lock activation points
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('Auto Breakeven (BE) Lock',
                    style: QuantTheme.heading(size: 12.5)),
                subtitle: Text(
                  'Activate BE @ ₹${beActPreview.toStringAsFixed(2)} (+${bePtsNow.toStringAsFixed(1)} pts in favor)',
                  style: QuantTheme.label(size: 10.5),
                ),
                value: _beEnabled,
                onChanged: (v) => setState(() => _beEnabled = v),
              ),
              if (_beEnabled)
                TextField(
                  controller: _bePtsCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'BE Activate after +Points (default 10, adjust for expiry)',
                    isDense: true,
                    filled: true,
                    fillColor: QuantTheme.bgMain,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
              const SizedBox(height: 10),
              // 2. 90% Trailing Lock activation price + breathing space
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '${_lockPct.toStringAsFixed(0)}% Profit Trailing Lock ($breathingPct% Breathing Space)',
                  style: QuantTheme.heading(size: 12.5),
                ),
                subtitle: Text(
                  'Locks ${_lockPct.toStringAsFixed(0)}% of spike profit dynamically — never hardcoded to fixed points.',
                  style: QuantTheme.label(size: 10.5),
                ),
                value: _trailArmed,
                onChanged: (v) => setState(() => _trailArmed = v),
              ),
              if (_trailArmed) ...[
                TextField(
                  controller: _trailPriceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Activate Trailing Lock after Price (₹)',
                    helperText:
                        'Default: Entry + 15 pts (₹${(b.entryPrice + 15.0).toStringAsFixed(2)}). Change freely for expiry premiums.',
                    isDense: true,
                    filled: true,
                    fillColor: QuantTheme.bgMain,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text('Lock %: ',
                        style: QuantTheme.label(size: 11, weight: FontWeight.w700)),
                    ...[85.0, 90.0, 95.0].map((pct) => Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(
                              '${pct.toStringAsFixed(0)}% (${(100 - pct).toStringAsFixed(0)}% space)',
                              style: QuantTheme.mono(size: 9.5),
                            ),
                            selected: (_lockPct - pct).abs() < 0.1,
                            onSelected: (_) => setState(() => _lockPct = pct),
                          ),
                        )),
                  ],
                ),
              ],
              // 3. Partial Profit Booking (TP1 Scale-Out) when multi-lot
              if (canScaleOut) ...[
                const Divider(height: 18),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('TP1 Partial Profit Booking + Auto BE Runner',
                      style: QuantTheme.heading(size: 12.5)),
                  subtitle: Text(
                    'Book ${_tp1Pct.toStringAsFixed(0)}% qty at TP1, reduce broker SL qty & lock BE on runner.',
                    style: QuantTheme.label(size: 10.5),
                  ),
                  value: _tp1Enabled,
                  onChanged: (v) => setState(() => _tp1Enabled = v),
                ),
                if (_tp1Enabled) ...[
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _tp1PriceCtrl,
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(
                            labelText: 'TP1 Price (₹)',
                            isDense: true,
                            filled: true,
                            fillColor: QuantTheme.bgMain,
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ...[50.0, 60.0, 70.0].map((p) => Padding(
                            padding: const EdgeInsets.only(left: 4),
                            child: ChoiceChip(
                              label: Text('${p.toStringAsFixed(0)}%',
                                  style: QuantTheme.mono(size: 9.5)),
                              selected: (_tp1Pct - p).abs() < 0.1,
                              onSelected: (_) => setState(() => _tp1Pct = p),
                            ),
                          )),
                    ],
                  ),
                ],
              ],
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton.icon(
                  onPressed: _apply,
                  icon: const Icon(Icons.lock_clock_rounded, size: 19),
                  label: Text(
                    'ACTIVATE ${_lockPct.toStringAsFixed(0)}% TRAIL LOCK & BE',
                    style: QuantTheme.heading(size: 12.5, color: Colors.white),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: QuantTheme.headerNavy,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
