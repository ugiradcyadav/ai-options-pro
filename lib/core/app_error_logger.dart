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

  static List<TypedErrorRecord> get recentErrors =>
      List<TypedErrorRecord>.unmodifiable(_entries);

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
  }

  static void clear() {
    _entries.clear();
    lastErrorNotifier.value = null;
    errorCountNotifier.value = 0;
  }

  static String _sanitizeMessage(Object error) {
    final raw = error.toString().replaceAll('\n', ' ').trim();
    if (raw.length <= 180) return raw;
    return '${raw.substring(0, 177)}...';
  }
}
