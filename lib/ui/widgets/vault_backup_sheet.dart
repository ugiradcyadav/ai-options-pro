import 'package:flutter/material.dart';
import '../../data/forever_db.dart';
import '../../engine/sadhu_ml_engine.dart';
import '../../engine/vault_backup_service.dart';
import '../theme/quant_theme.dart';

class VaultBackupSheet {
  VaultBackupSheet._();

  static Future<void> show(
    BuildContext context, {
    VoidCallback? onRestored,
    VoidCallback? onOpenAdvancedDb,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: QuantTheme.bgPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _VaultSheetBody(
        onRestored: onRestored,
        onOpenAdvancedDb: onOpenAdvancedDb,
      ),
    );
  }
}

class _VaultSheetBody extends StatefulWidget {
  final VoidCallback? onRestored;
  final VoidCallback? onOpenAdvancedDb;

  const _VaultSheetBody({
    this.onRestored,
    this.onOpenAdvancedDb,
  });

  @override
  State<_VaultSheetBody> createState() => _VaultSheetBodyState();
}

class _VaultSheetBodyState extends State<_VaultSheetBody> {
  Map<String, int> _counts = const {};
  bool _loading = true;
  bool _busy = false;
  String _statusMsg = '';
  bool _statusIsError = false;

  @override
  void initState() {
    super.initState();
    _reloadCounts();
  }

  Future<void> _reloadCounts() async {
    final c = await ForeverDatabase.instance.getVaultQuickCounts();
    if (mounted) {
      setState(() {
        _counts = c;
        _loading = false;
      });
    }
  }

  Future<void> _handleExport() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _statusMsg = 'Packing FP64 SQLite + ML Model + Calibration...';
      _statusIsError = false;
    });
    final res = await VaultBackupService.instance.exportFullVault();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _statusMsg = res.message;
      _statusIsError = !res.success;
    });
  }

  Future<void> _handleRestore() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _statusMsg = 'Select a .sadhuvault.gz backup from Downloads/SadhuAI_Backup...';
      _statusIsError = false;
    });
    final res = await VaultBackupService.instance.pickAndRestoreVault();
    if (!mounted) return;
    await _reloadCounts();
    if (res.success) {
      widget.onRestored?.call();
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _statusMsg = res.message;
      _statusIsError = !res.success && !res.cancelled;
    });
  }

  @override
  Widget build(BuildContext context) {
    final bars = _counts['one_min_bars'] ?? 0;
    final deltas = _counts['option_candle_deltas'] ?? 0;
    final snaps = _counts['recorded_chain_snapshots'] ?? 0;
    final evals = _counts['evaluation_history'] ?? 0;
    final isEmpty = !_loading && bars == 0 && deltas == 0 && evals == 0;
    final mlTrained = SadhuMlEngine.instance.isTrained;
    final mlNote = mlTrained
        ? 'TRAINED (OOS ${SadhuMlEngine.instance.lastReport.oosAccuracyPct.toStringAsFixed(1)}%)'
        : 'UNTRAINED';

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Permanent Data Vault',
                      style: QuantTheme.heading(size: 16)),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              // Fixed Signing Key Guarantee Banner
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: QuantTheme.positive.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(10),
                  border:
                      Border.all(color: QuantTheme.positive.withOpacity(0.45)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.verified_user_rounded,
                        color: QuantTheme.positive, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Permanent Release Key Active: Future APK updates install directly over this app without uninstalling or wiping SQLite/ML data.',
                        style: QuantTheme.label(
                          size: 10.5,
                          color: QuantTheme.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (isEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: QuantTheme.warning.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(10),
                    border:
                        Border.all(color: QuantTheme.warning.withOpacity(0.55)),
                  ),
                  child: Text(
                    'Fresh Install Detected (0 recorded bars). Tap "Restore & Merge Vault" below to load your previous backup from Downloads/SadhuAI_Backup.',
                    style: QuantTheme.label(
                      size: 10.5,
                      color: QuantTheme.textPrimary,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              // Live On-Device Stats
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: QuantTheme.bgMain,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: QuantTheme.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('ON-DEVICE PERMANENT STORAGE',
                        style: QuantTheme.mono(
                          size: 9.5,
                          color: QuantTheme.textSecondary,
                          weight: FontWeight.w800,
                        )),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        _statBox('1m Bars', '$bars'),
                        const SizedBox(width: 6),
                        _statBox('1m Deltas', '$deltas'),
                        const SizedBox(width: 6),
                        _statBox('Chain Snaps', '$snaps'),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        _statBox('Eval Trades', '$evals'),
                        const SizedBox(width: 6),
                        Expanded(
                          flex: 2,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 6),
                            decoration: BoxDecoration(
                              color: QuantTheme.bgPanel,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: QuantTheme.border),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Sadhu ML Weights',
                                    style: QuantTheme.mono(
                                        size: 8.5,
                                        color: QuantTheme.textSecondary)),
                                Text(
                                  mlNote,
                                  style: QuantTheme.mono(
                                    size: 10,
                                    color: mlTrained
                                        ? QuantTheme.positive
                                        : QuantTheme.warning,
                                    weight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton.icon(
                  onPressed: _busy ? null : _handleExport,
                  icon: const Icon(Icons.save_alt_rounded, size: 19),
                  label: Text(
                    _busy ? 'Working...' : 'Export Full Vault to Downloads',
                    style: QuantTheme.heading(size: 12.5, color: Colors.white),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: QuantTheme.headerNavy,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _handleRestore,
                  icon: const Icon(Icons.restore_rounded, size: 19),
                  label: Text(
                    'Import / Restore & Merge Vault File',
                    style: QuantTheme.heading(
                        size: 12.5, color: QuantTheme.headerNavy),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: QuantTheme.headerNavy, width: 1.3),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              if (_statusMsg.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: (_statusIsError
                            ? QuantTheme.negative
                            : QuantTheme.positive)
                        .withOpacity(0.10),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _statusMsg,
                    style: QuantTheme.mono(
                      size: 10,
                      color: _statusIsError
                          ? QuantTheme.negative
                          : QuantTheme.positive,
                      weight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
              if (widget.onOpenAdvancedDb != null) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onOpenAdvancedDb?.call();
                    },
                    icon: const Icon(Icons.tune_rounded, size: 16),
                    label: Text(
                      'Advanced DB Maintenance (Prune / Clear)',
                      style: QuantTheme.label(
                          size: 11, color: QuantTheme.textSecondary),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _statBox(String label, String val) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: QuantTheme.bgPanel,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: QuantTheme.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label,
                style: QuantTheme.mono(
                    size: 8.5, color: QuantTheme.textSecondary)),
            Text(val,
                style: QuantTheme.mono(
                    size: 11,
                    color: QuantTheme.textPrimary,
                    weight: FontWeight.w800)),
          ],
        ),
      ),
    );
  }
}
