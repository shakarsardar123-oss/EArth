import 'package:flutter/services.dart';

/// Writes app activity and errors to Download/texo.log.
class AppLog {
  static const MethodChannel _channel = MethodChannel('com.texo.texo/crashlog');

  static void write(String message) {
    _channel.invokeMethod<void>('line', message).catchError((Object _) {});
  }
}
