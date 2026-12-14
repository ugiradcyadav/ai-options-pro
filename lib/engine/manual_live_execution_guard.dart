import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../core/app_error_logger.dart';
import '../data/forever_db.dart';

enum OrderTriggerOrigin {
  userManualTap,
  autoSignal,
  mlBot,
  kronosAuto,
  preSpikeAuto,
  backgroundLoop,
}

class ManualTradeAuthorization {
  final String tokenId;
  final String contractId;
  final String tradingSymbol;
  final String side; // 'BUY' | 'SELL'
  final int quantity;
  final double price;
  final int confirmedAtMs;

  const ManualTradeAuthorization({
    required this.tokenId,
    required this.contractId,
    required this.tradingSymbol,
    required this.side,
    required this.quantity,
    required this.price,
    required this.confirmedAtMs,
  });

  bool isFreshAt(int nowMs) =>
      confirmedAtMs > 0 && (nowMs - confirmedAtMs) >= 0 && (nowMs - confirmedAtMs) <= 15000;
}

class ExecutionAuditEntry {
  final int timestampMs;
  final String status; // 'MANUAL_LIVE_SENT' | 'MANUAL_LIVE_FAILED' | 'BLOCKED_AUTO_PUNCH' | 'PAPER_SIM'
  final String symbol;
  final String side;
  final int quantity;
  final double price;
  final String orderId;
  final String note;

  const ExecutionAuditEntry({
    required this.timestampMs,
    required this.status,
    required this.symbol,
    required this.side,
    required this.quantity,
    required this.price,
    required this.orderId,
    required this.note,
  });

  Map<String, dynamic> toJson() => {
        'timestampMs': timestampMs,
        'status': status,
        'symbol': symbol,
        'side': side,
        'quantity': quantity,
        'price': price,
        'orderId': orderId,
        'note': note,
      };

  factory ExecutionAuditEntry.fromJson(Map<String, dynamic> m) =>
      ExecutionAuditEntry(
        timestampMs: ((m['timestampMs'] ?? 0) as num).toInt(),
        status: (m['status'] ?? '').toString(),
        symbol: (m['symbol'] ?? '').toString(),
        side: (m['side'] ?? '').toString(),
        quantity: ((m['quantity'] ?? 0) as num).toInt(),
        price: ((m['price'] ?? 0.0) as num).toDouble(),
        orderId: (m['orderId'] ?? '').toString(),
        note: (m['note'] ?? '').toString(),
      );
}

/// Hard-Locked Manual-Only Live Execution Guard (Step 21):
/// - Enables Live Execution on Angel One SmartAPI (`isLiveExecutionEnabled = true` by default)
/// - Enforces strict Manual-Only discipline (`manualOnlyMode = true`):
///   ZERO automated signals, ML bots, Kronos triggers or background loops can punch a live order.
/// - Requires a fresh (<15s) explicit user confirmation token (`issueUserConfirmationToken`) before
///   `AngelSmartApiEngine` will transmit any live order to the exchange.
class ManualLiveExecutionGuard {
  static final ManualLiveExecutionGuard instance = ManualLiveExecutionGuard._();
  ManualLiveExecutionGuard._();

  static const String _kStateKey = 'live_manual_exec_guard_v1';

  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);

  /// Live Execution enabled by default, strictly restricted to manual user-tapped orders.
  bool isLiveExecutionEnabled = true;

  /// Hard lock preventing any automated/bot order punching.
  bool manualOnlyMode = true;

  /// Auto-places physical Stop-Loss on broker server after manual live entry fills.
  bool autoAttachBrokerSl = true;

  int blockedAutoPunchCount = 0;
  int manualLiveOrdersCount = 0;

  final Map<String, ManualTradeAuthorization> _activeTokens = {};
  final List<ExecutionAuditEntry> _auditLog = [];
  bool _hydrated = false;

  List<ExecutionAuditEntry> get auditLog => List.unmodifiable(_auditLog);

  String get bannerHeadline => isLiveExecutionEnabled
      ? 'LIVE MANUAL MODE • ANGEL ONE (AUTO-PUNCH LOCKED)'
      : 'PAPER SIM MODE • TAP TO SWITCH TO LIVE MANUAL';

  Future<void> hydrateFromDb() async {
    if (_hydrated) return;
    _hydrated = true;
    try {
      final raw = await ForeverDatabase.instance.loadMlCalibrationState(_kStateKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final m = Map<String, dynamic>.from(decoded);
          if (m.containsKey('isLiveExecutionEnabled')) {
            isLiveExecutionEnabled = m['isLiveExecutionEnabled'] == true;
          }
          if (m.containsKey('autoAttachBrokerSl')) {
            autoAttachBrokerSl = m['autoAttachBrokerSl'] == true;
          }
          blockedAutoPunchCount =
              ((m['blockedAutoPunchCount'] ?? 0) as num).toInt();
          manualLiveOrdersCount =
              ((m['manualLiveOrdersCount'] ?? 0) as num).toInt();
          final rawLogs = m['auditLog'];
          if (rawLogs is List) {
            _auditLog.clear();
            for (final item in rawLogs.take(60)) {
              if (item is Map) {
                _auditLog.add(ExecutionAuditEntry.fromJson(
                    Map<String, dynamic>.from(item)));
              }
            }
          }
        }
      }
      // Always enforce manual-only lock on startup so no background bot can ever auto-punch
      manualOnlyMode = true;
      versionNotifier.value++;
    } catch (_err, _st) {
      AppErrorLogger.record('manual_live_guard', _err, _st);
    }
  }

  Future<void> _persistState() async {
    try {
      final payload = jsonEncode({
        'isLiveExecutionEnabled': isLiveExecutionEnabled,
        'manualOnlyMode': true,
        'autoAttachBrokerSl': autoAttachBrokerSl,
        'blockedAutoPunchCount': blockedAutoPunchCount,
        'manualLiveOrdersCount': manualLiveOrdersCount,
        'auditLog': _auditLog.take(60).map((e) => e.toJson()).toList(),
      });
      await ForeverDatabase.instance.saveMlCalibrationState(
        stateKey: _kStateKey,
        payloadJson: payload,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_err, _st) {
      AppErrorLogger.record('manual_live_guard', _err, _st);
    }
  }

  void setLiveExecutionEnabled(bool enabled) {
    isLiveExecutionEnabled = enabled;
    manualOnlyMode = true; // Never unlock automated punching
    versionNotifier.value++;
    unawaited(_persistState());
  }

  void setAutoAttachBrokerSl(bool enabled) {
    autoAttachBrokerSl = enabled;
    versionNotifier.value++;
    unawaited(_persistState());
  }

  /// Issued ONLY from an explicit user tap inside the Confirm Live Order modal.
  ManualTradeAuthorization issueUserConfirmationToken({
    required String contractId,
    required String tradingSymbol,
    required String side,
    required int quantity,
    required double price,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final id = 'MAN_${ts}_${contractId}_${quantity}';
    final auth = ManualTradeAuthorization(
      tokenId: id,
      contractId: contractId,
      tradingSymbol: tradingSymbol,
      side: side.toUpperCase(),
      quantity: quantity,
      price: price,
      confirmedAtMs: ts,
    );
    _activeTokens[id] = auth;
    // Prune expired tokens
    _activeTokens.removeWhere((_, v) => !v.isFreshAt(ts));
    return auth;
  }

  /// Validates whether an order request is allowed to execute on Angel One Live.
  ({bool allowed, String reason}) evaluateOrderPermission({
    required OrderTriggerOrigin origin,
    required String contractId,
    required String tradingSymbol,
    required String side,
    required int quantity,
    required double price,
    String? manualTokenId,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;

    // 1. Block ANY non-manual origin immediately
    if (origin != OrderTriggerOrigin.userManualTap) {
      blockedAutoPunchCount++;
      _appendAudit(ExecutionAuditEntry(
        timestampMs: ts,
        status: 'BLOCKED_AUTO_PUNCH',
        symbol: tradingSymbol.isNotEmpty ? tradingSymbol : contractId,
        side: side,
        quantity: quantity,
        price: price,
        orderId: 'BLOCKED',
        note: 'Auto-punch blocked (${origin.name}) — Manual-Only Live Mode active',
      ));
      return (
        allowed: false,
        reason: 'BLOCKED: Automated order (${origin.name}) rejected. Manual trades only.',
      );
    }

    // 2. Must be in Live Execution mode
    if (!isLiveExecutionEnabled) {
      return (
        allowed: false,
        reason: 'Paper Mode is active — switch to Live Manual Mode to send real orders.',
      );
    }

    // 3. Verify fresh explicit user confirmation token (< 15 seconds old)
    if (manualTokenId == null || manualTokenId.isEmpty) {
      return (
        allowed: false,
        reason: 'Missing explicit user confirmation dialog token.',
      );
    }
    final tok = _activeTokens[manualTokenId];
    if (tok == null || !tok.isFreshAt(ts)) {
      _activeTokens.remove(manualTokenId);
      return (
        allowed: false,
        reason: 'Confirmation token expired (>15s). Tap BUY/SELL again to confirm.',
      );
    }
    if (tok.contractId != contractId ||
        tok.quantity != quantity ||
        tok.side != side.toUpperCase()) {
      return (
        allowed: false,
        reason: 'Order parameters mismatch confirmed manual dialog.',
      );
    }

    // Single-use token: consume immediately so it can never be replayed
    _activeTokens.remove(manualTokenId);
    return (allowed: true, reason: 'AUTHORIZED_MANUAL_LIVE');
  }

  /// Low-level AngelSmartApiEngine gate: blocks any direct HTTP placeOrder call lacking a valid manual token.
  ({bool allowed, String reason}) consumeRawEngineToken({
    required String? manualTokenId,
    required String symbolToken,
    required int quantity,
    int? nowMs,
  }) {
    if (!isLiveExecutionEnabled) {
      return (allowed: false, reason: 'Live execution disabled (Paper Mode)');
    }
    if (!manualOnlyMode) {
      return (allowed: true, reason: 'OK');
    }
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if (manualTokenId == null || manualTokenId.isEmpty) {
      blockedAutoPunchCount++;
      _appendAudit(ExecutionAuditEntry(
        timestampMs: ts,
        status: 'BLOCKED_AUTO_PUNCH',
        symbol: symbolToken,
        side: 'AUTO',
        quantity: quantity,
        price: 0.0,
        orderId: 'BLOCKED_ENGINE',
        note: 'Direct engine auto-order blocked (no manual confirmation token)',
      ));
      return (
        allowed: false,
        reason: 'BLOCKED_AUTO_PUNCH: AngelSmartApiEngine requires manual user confirmation.',
      );
    }
    final tok = _activeTokens[manualTokenId];
    if (tok == null || !tok.isFreshAt(ts) || tok.quantity != quantity) {
      _activeTokens.remove(manualTokenId);
      return (
        allowed: false,
        reason: 'Invalid or expired manual confirmation token.',
      );
    }
    _activeTokens.remove(manualTokenId);
    return (allowed: true, reason: 'VERIFIED');
  }

  void recordManualOrderOutcome({
    required bool isLive,
    required bool success,
    required String symbol,
    required String side,
    required int quantity,
    required double price,
    required String orderId,
    required String note,
  }) {
    if (isLive && success) {
      manualLiveOrdersCount++;
    }
    _appendAudit(ExecutionAuditEntry(
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      status: !isLive
          ? 'PAPER_SIM'
          : (success ? 'MANUAL_LIVE_SENT' : 'MANUAL_LIVE_FAILED'),
      symbol: symbol,
      side: side,
      quantity: quantity,
      price: price,
      orderId: orderId,
      note: note,
    ));
  }

  void _appendAudit(ExecutionAuditEntry entry) {
    _auditLog.insert(0, entry);
    if (_auditLog.length > 60) {
      _auditLog.removeRange(60, _auditLog.length);
    }
    versionNotifier.value++;
    unawaited(_persistState());
  }
}
