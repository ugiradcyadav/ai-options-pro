import 'dart:async';
import 'package:flutter/foundation.dart';

enum FeedHealthLevel { live, delayed, failed }

class TypedErrorRecord {
  final String source;
  final String message;
  final int timestampMs;
  final String stackPreview;

  const TypedErrorRecord({
    required this.source,
    required this.message,
    required this.timestampMs,
    this.stackPreview = '',
  });

  Map<String, dynamic> toJson() => {
        'source': source,
        'message': message,
        'timestampMs': timestampMs,
        'stackPreview': stackPreview,
      };

  factory TypedErrorRecord.fromJson(Map<String, dynamic> m) => TypedErrorRecord(
        source: (m['source'] ?? 'unknown').toString(),
        message: (m['message'] ?? '').toString(),
        timestampMs: ((m['timestampMs'] ?? 0) as num).toInt(),
        stackPreview: (m['stackPreview'] ?? '').toString(),
      );
}

class TypedFeedHealthState {
  final FeedHealthLevel level;
  final int ageSec;
  final String reason;
  final String lastErrorSource;

  const TypedFeedHealthState({
    required this.level,
    required this.ageSec,
    required this.reason,
    this.lastErrorSource = '',
  });

  static const TypedFeedHealthState initial = TypedFeedHealthState(
    level: FeedHealthLevel.delayed,
    ageSec: 0,
    reason: 'Connecting broker feed...',
  );

  String get chipLabel {
    switch (level) {
      case FeedHealthLevel.live:
        return 'LIVE';
      case FeedHealthLevel.delayed:
        return ageSec > 0 ? 'DELAYED (${ageSec}s)' : 'DELAYED';
      case FeedHealthLevel.failed:
        final clean = reason.trim();
        return clean.isEmpty ? 'FAILED' : 'FAILED: $clean';
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TypedFeedHealthState &&
        other.level == level &&
        other.ageSec == ageSec &&
        other.reason == reason &&
        other.lastErrorSource == lastErrorSource;
  }

  @override
  int get hashCode => Object.hash(level, ageSec, reason, lastErrorSource);
}

class AppErrorLogger {
  AppErrorLogger._();

  static const int _maxEntries = 100;
  static final List<TypedErrorRecord> _entries = <TypedErrorRecord>[];

  static final ValueNotifier<TypedErrorRecord?> lastErrorNotifier =
      ValueNotifier<TypedErrorRecord?>(null);

  static final ValueNotifier<int> errorCountNotifier = ValueNotifier<int>(0);

  static Future<void> Function(List<TypedErrorRecord> entries)? _persistSink;
  static Timer? _flushTimer;
  static bool _isFlushing = false;

  static List<TypedErrorRecord> get recentErrors =>
      List<TypedErrorRecord>.unmodifiable(_entries);

  /// Attaches a durable persistence callback (e.g. SQLite `ml_calibration_state`)
  /// so recorded error logs survive app restarts and crashes.
  static void attachPersistenceSink(
    Future<void> Function(List<TypedErrorRecord> entries) sink,
  ) {
    _persistSink = sink;
    if (_entries.isNotEmpty) {
      _schedulePersist();
    }
  }

  /// Hydrates previously persisted error records on startup without overwriting
  /// fresher in-memory records captured earlier during boot.
  static void hydratePersistedEntries(List<TypedErrorRecord> persisted) {
    if (persisted.isEmpty) return;
    final seen = <String>{
      for (final e in _entries) '${e.timestampMs}|${e.source}|${e.message}',
    };
    final merged = <TypedErrorRecord>[..._entries];
    for (final rec in persisted) {
      final k = '${rec.timestampMs}|${rec.source}|${rec.message}';
      if (seen.add(k)) {
        merged.add(rec);
      }
    }
    merged.sort((a, b) => b.timestampMs.compareTo(a.timestampMs));
    _entries
      ..clear()
      ..addAll(merged.take(_maxEntries));
    if (_entries.isNotEmpty) {
      lastErrorNotifier.value = _entries.first;
      errorCountNotifier.value = _entries.length;
    }
  }

  static void record(String source, Object error, [StackTrace? stack]) {
    final msg = _sanitizeMessage(error);
    final preview = stack == null
        ? ''
        : stack.toString().split('\n').take(2).join(' | ');
    final rec = TypedErrorRecord(
      source: source,
      message: msg,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      stackPreview: preview,
    );
    _entries.insert(0, rec);
    if (_entries.length > _maxEntries) {
      _entries.removeLast();
    }
    lastErrorNotifier.value = rec;
    errorCountNotifier.value = errorCountNotifier.value + 1;
    debugPrint('[SadhuAI][$source] $msg');
    _schedulePersist();
  }

  static void _schedulePersist() {
    if (_persistSink == null) return;
    _flushTimer?.cancel();
    _flushTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(flushPersistedErrorsNow());
    });
  }

  /// Immediately flushes the rolling error log to durable storage.
  static Future<void> flushPersistedErrorsNow() async {
    final sink = _persistSink;
    if (sink == null || _isFlushing) return;
    _isFlushing = true;
    try {
      await sink(List<TypedErrorRecord>.from(_entries));
    } catch (e) {
      debugPrint('[SadhuAI][error_logger_flush] $e');
    } finally {
      _isFlushing = false;
    }
  }

  static void clear() {
    _entries.clear();
    lastErrorNotifier.value = null;
    errorCountNotifier.value = 0;
    _schedulePersist();
  }

  static String _sanitizeMessage(Object error) {
    final raw = error.toString().replaceAll('\n', ' ').trim();
    if (raw.length <= 180) return raw;
    return '${raw.substring(0, 177)}...';
  }
}
