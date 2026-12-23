import 'package:flutter/services.dart';

/// Sets alarms in the phone's Clock app.
class SystemClock {
  static const MethodChannel _channel = MethodChannel('com.texo.texo/clock');

  /// [days] uses DateTime weekdays (Monday = 1 ... Sunday = 7).
  static Future<bool> set({
    required int hour,
    required int minute,
    String label = 'TEXO',
    List<int> days = const <int>[],
  }) async {
    try {
      final bool? ok = await _channel.invokeMethod<bool>('set', <String, Object>{
        'hour': hour,
        'minute': minute,
        'label': label,
        // Android counts from Sunday = 1.
        'days': <int>[for (final int d in days) d % 7 + 1],
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> show() async {
    try {
      await _channel.invokeMethod<bool>('show');
    } catch (_) {}
  }
}
