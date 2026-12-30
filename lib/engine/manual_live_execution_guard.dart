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

enum BrokerOrderPurpose {
  newEntry,
  protectiveSl,
  modifySl,
  cancelSl,
  partialTpExit,
  fullBracketExit,
}

class ManualTradeAuthorization {
  final String tokenId;
  final String contractId;
  final String tradingSymbol;
  final String side; // 'BUY' | 'SELL'
  final int quantity;
  int remainingQuantity;
  final double price;
  final int confirmedAtMs;

  ManualTradeAuthorization({
    required this.tokenId,
    required this.contractId,
    required this.tradingSymbol,
    required this.side,
    required this.quantity,
    required this.price,
    required this.confirmedAtMs,
  }) : remainingQuantity = quantity;

  bool isFreshAt(int nowMs) =>
      confirmedAtMs > 0 &&
      (nowMs - confirmedAtMs) >= 0 &&
      (nowMs - confirmedAtMs) <= 15000;
}

class AuthorizedLiveBracketGrant {
  final String bracketId;
  final String symbolToken;
  final int maxQty;
  final int grantedAtMs;

  const AuthorizedLiveBracketGrant({
    required this.bracketId,
    required this.symbolToken,
    required this.maxQty,
    required this.grantedAtMs,
  });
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

/// Hard-Locked Non-Bypassable Manual-Only Live Execution Guard (Pass 1 Hardened):
/// 1. `manualOnlyMode` is compile-time immutable (`true`) — no code path can disable it.
/// 2. Every `AngelSmartApiEngine.placeBrokerOrder()` NEW ENTRY call MUST present a fresh (<15s)
///    manual confirmation token issued ONLY from the user's explicit confirmation dialog tap.
///    Supports NSE freeze-limit slicing by decrementing `remainingQuantity` per slice and
///    destroying the token the moment approved quantity is consumed or expires.
/// 3. Every protective broker lifecycle call (physical SL, SL modify/trail, SL cancel, partial TP,
///    manual/auto bracket exit) MUST present a registered `authorizedBracketId` originating from
///    an approved manual live entry (or hydrated open live position).
class ManualLiveExecutionGuard {
  static final ManualLiveExecutionGuard instance = ManualLiveExecutionGuard._();
  ManualLiveExecutionGuard._();

  static const String _kStateKey = 'live_manual_exec_guard_v1';

  final ValueNotifier<int> versionNotifier = ValueNotifier<int>(0);

  /// Live Execution enabled by default, strictly restricted to manual user-tapped orders.
  bool isLiveExecutionEnabled = true;

  /// Compile-time immutable hard lock preventing any automated/bot order punching.
  bool get manualOnlyMode => true;

  /// Auto-places physical Stop-Loss on broker server after manual live entry fills.
  bool autoAttachBrokerSl = true;

  int blockedAutoPunchCount = 0;
  int manualLiveOrdersCount = 0;

  final Map<String, ManualTradeAuthorization> _activeTokens = {};
  final Map<String, AuthorizedLiveBracketGrant> _authorizedBrackets = {};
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
    final id = 'MAN_${ts}_${contractId}_${quantity}_${_activeTokens.length}';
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
    _activeTokens.removeWhere((_, v) => !v.isFreshAt(ts));
    return auth;
  }

  /// Pre-flight non-consuming check used before starting an order slice loop.
  ({bool allowed, String reason}) peekEntryToken({
    required String? manualTokenId,
    required String symbolToken,
    required String side,
    required int totalQuantity,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if (!isLiveExecutionEnabled) {
      return (
        allowed: false,
        reason: 'Live execution disabled (Paper Mode is active).',
      );
    }
    if (manualTokenId == null || manualTokenId.isEmpty) {
      return (
        allowed: false,
        reason: 'BLOCKED_AUTO_PUNCH: Missing explicit manual confirmation token.',
      );
    }
    final tok = _activeTokens[manualTokenId];
    if (tok == null || !tok.isFreshAt(ts)) {
      _activeTokens.remove(manualTokenId);
      return (
        allowed: false,
        reason: 'BLOCKED_AUTO_PUNCH: Manual confirmation token expired (>15s).',
      );
    }
    if (tok.contractId != symbolToken ||
        tok.side != side.toUpperCase() ||
        totalQuantity <= 0 ||
        totalQuantity > tok.remainingQuantity) {
      return (
        allowed: false,
        reason: 'BLOCKED_AUTO_PUNCH: Order parameters mismatch confirmed manual dialog.',
      );
    }
    return (allowed: true, reason: 'AUTHORIZED_PREFLIGHT');
  }

  /// Hard HTTP-boundary gate for `AngelSmartApiEngine.placeBrokerOrder()` (newEntry).
  /// Consumes `sliceQuantity` from the approved manual confirmation token (supports freeze-limit slicing).
  ({bool allowed, String reason}) consumeEntrySliceToken({
    required String? manualTokenId,
    required String symbolToken,
    required String side,
    required int sliceQuantity,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if (!isLiveExecutionEnabled) {
      return (
        allowed: false,
        reason: 'BLOCKED: Live execution disabled (Paper Mode).',
      );
    }
    if (manualTokenId == null || manualTokenId.isEmpty) {
      blockedAutoPunchCount++;
      _appendAudit(ExecutionAuditEntry(
        timestampMs: ts,
        status: 'BLOCKED_AUTO_PUNCH',
        symbol: symbolToken,
        side: side,
        quantity: sliceQuantity,
        price: 0.0,
        orderId: 'BLOCKED_ENGINE',
        note: 'Direct placeBrokerOrder blocked — missing manual confirmation token',
      ));
      return (
        allowed: false,
        reason: 'BLOCKED_AUTO_PUNCH: AngelSmartApiEngine requires manual user confirmation.',
      );
    }
    final tok = _activeTokens[manualTokenId];
    if (tok == null || !tok.isFreshAt(ts)) {
      _activeTokens.remove(manualTokenId);
      blockedAutoPunchCount++;
      _appendAudit(ExecutionAuditEntry(
        timestampMs: ts,
        status: 'BLOCKED_AUTO_PUNCH',
        symbol: symbolToken,
        side: side,
        quantity: sliceQuantity,
        price: 0.0,
        orderId: 'BLOCKED_EXPIRED',
        note: 'Expired or invalid manual confirmation token rejected',
      ));
      return (
        allowed: false,
        reason: 'BLOCKED_AUTO_PUNCH: Invalid or expired manual confirmation token.',
      );
    }
    if (tok.contractId != symbolToken ||
        tok.side != side.toUpperCase() ||
        sliceQuantity <= 0 ||
        sliceQuantity > tok.remainingQuantity) {
      blockedAutoPunchCount++;
      _appendAudit(ExecutionAuditEntry(
        timestampMs: ts,
        status: 'BLOCKED_AUTO_PUNCH',
        symbol: symbolToken,
        side: side,
        quantity: sliceQuantity,
        price: 0.0,
        orderId: 'BLOCKED_MISMATCH',
        note: 'Order slice exceeded or mismatched confirmed manual parameters',
      ));
      return (
        allowed: false,
        reason: 'BLOCKED_AUTO_PUNCH: Slice parameters mismatch confirmed manual dialog.',
      );
    }

    tok.remainingQuantity -= sliceQuantity;
    if (tok.remainingQuantity <= 0) {
      _activeTokens.remove(manualTokenId);
    }
    return (allowed: true, reason: 'AUTHORIZED_MANUAL_SLICE');
  }

  /// Registers an active live bracket so its protective SL, trailing SL modifications,
  /// partial TP exits, and bracket square-off are authorized strictly up to `maxQty`.
  void registerAuthorizedLiveBracket({
    required String bracketId,
    required String symbolToken,
    required int maxQty,
    int? nowMs,
  }) {
    if (bracketId.isEmpty || symbolToken.isEmpty || maxQty <= 0) return;
    _authorizedBrackets[bracketId] = AuthorizedLiveBracketGrant(
      bracketId: bracketId,
      symbolToken: symbolToken,
      maxQty: maxQty,
      grantedAtMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// Revokes broker lifecycle permissions once a live bracket is fully closed.
  void revokeAuthorizedLiveBracket(String bracketId) {
    _authorizedBrackets.remove(bracketId);
  }

  /// Hard HTTP-boundary gate for broker protective/lifecycle operations
  /// (`protectiveSl`, `modifySl`, `cancelSl`, `partialTpExit`, `fullBracketExit`).
  ({bool allowed, String reason}) authorizeBrokerLifecycleAction({
    required BrokerOrderPurpose purpose,
    required String? authorizedBracketId,
    required String symbolToken,
    required int quantity,
    String? orderId,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if (purpose == BrokerOrderPurpose.newEntry) {
      return (
        allowed: false,
        reason: 'BLOCKED_AUTO_PUNCH: New entries must pass consumeEntrySliceToken.',
      );
    }
    if (authorizedBracketId == null || authorizedBracketId.isEmpty) {
      blockedAutoPunchCount++;
      _appendAudit(ExecutionAuditEntry(
        timestampMs: ts,
        status: 'BLOCKED_AUTO_PUNCH',
        symbol: symbolToken.isNotEmpty ? symbolToken : (orderId ?? 'UNKNOWN'),
        side: purpose.name.toUpperCase(),
        quantity: quantity,
        price: 0.0,
        orderId: orderId ?? 'BLOCKED_LIFECYCLE',
        note: 'Unlinked broker ${purpose.name} blocked (missing authorizedBracketId)',
      ));
      return (
        allowed: false,
        reason: 'BLOCKED_AUTO_PUNCH: Broker ${purpose.name} requires an authorized manual bracket.',
      );
    }

    final grant = _authorizedBrackets[authorizedBracketId];
    if (grant == null) {
      blockedAutoPunchCount++;
      _appendAudit(ExecutionAuditEntry(
        timestampMs: ts,
        status: 'BLOCKED_AUTO_PUNCH',
        symbol: symbolToken.isNotEmpty ? symbolToken : authorizedBracketId,
        side: purpose.name.toUpperCase(),
        quantity: quantity,
        price: 0.0,
        orderId: orderId ?? 'BLOCKED_UNREGISTERED',
        note: 'Broker ${purpose.name} blocked — bracket $authorizedBracketId not authorized',
      ));
      return (
        allowed: false,
        reason: 'BLOCKED_AUTO_PUNCH: Unregistered live bracket ($authorizedBracketId).',
      );
    }

    final requiresQtyAndToken = purpose == BrokerOrderPurpose.protectiveSl ||
        purpose == BrokerOrderPurpose.partialTpExit ||
        purpose == BrokerOrderPurpose.fullBracketExit;

    if (requiresQtyAndToken) {
      if (symbolToken != grant.symbolToken ||
          quantity <= 0 ||
          quantity > grant.maxQty) {
        blockedAutoPunchCount++;
        _appendAudit(ExecutionAuditEntry(
          timestampMs: ts,
          status: 'BLOCKED_AUTO_PUNCH',
          symbol: symbolToken,
          side: purpose.name.toUpperCase(),
          quantity: quantity,
          price: 0.0,
          orderId: 'BLOCKED_QTY_MISMATCH',
          note: 'Broker ${purpose.name} qty/token mismatch vs bracket ${grant.bracketId}',
        ));
        return (
          allowed: false,
          reason: 'BLOCKED_AUTO_PUNCH: Broker ${purpose.name} exceeds authorized bracket qty or mismatched token.',
        );
      }
    }

    return (allowed: true, reason: 'AUTHORIZED_BRACKET_${purpose.name.toUpperCase()}');
  }

  /// Validates whether an order request is allowed to execute on Angel One Live (legacy + test API).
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
    return consumeEntrySliceToken(
      manualTokenId: manualTokenId,
      symbolToken: contractId,
      side: side,
      sliceQuantity: quantity,
      nowMs: ts,
    );
  }

  /// Backward-compatible alias for raw engine checks.
  ({bool allowed, String reason}) consumeRawEngineToken({
    required String? manualTokenId,
    required String symbolToken,
    required int quantity,
    String side = 'BUY',
    int? nowMs,
  }) {
    return consumeEntrySliceToken(
      manualTokenId: manualTokenId,
      symbolToken: symbolToken,
      side: side,
      sliceQuantity: quantity,
      nowMs: nowMs,
    );
  }

  void clearForTest() {
    _activeTokens.clear();
    _authorizedBrackets.clear();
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
