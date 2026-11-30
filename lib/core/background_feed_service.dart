import 'package:flutter/services.dart';
import 'app_error_logger.dart';

class BackgroundFeedService {
  BackgroundFeedService._();

  static const MethodChannel _channel =
      MethodChannel('com.sadhuai.trading/bg_feed');
  static bool _running = false;

  static bool get isRunning => _running;

  static Future<void> start({String title = 'Sadhu AI • Live Feed Active'}) async {
    if (_running) return;
    try {
      await _channel.invokeMethod('start', {'title': title});
      _running = true;
    } catch (_err, _st) {
      AppErrorLogger.record('background_feed_service', _err, _st);
    }
  }

  static Future<void> stop() async {
    if (!_running) return;
    try {
      await _channel.invokeMethod('stop');
      _running = false;
    } catch (_err, _st) {
      AppErrorLogger.record('background_feed_service', _err, _st);
    }
  }
}
