import 'package:flutter/foundation.dart';

enum DetectMode { none, face, eyes, lips, body, object }

/// What the Live camera should highlight. Voice and chat set [mode];
/// the backend gives the hooks that open the camera.
class LiveDetect {
  LiveDetect._();

  static final ValueNotifier<DetectMode> mode =
      ValueNotifier<DetectMode>(DetectMode.none);

  static Future<void> Function()? openCamera;
  static bool Function()? cameraIsOn;
  static Future<String> Function(String what)? find;

  static Future<String> request(DetectMode m) async {
    final open = openCamera;
    if (open == null) return 'کامێرا ئامادە نییە.';
    final on = cameraIsOn;
    if (on == null || !on()) await open();
    mode.value = m;
    return 'باشە.';
  }

  static void stop() => mode.value = DetectMode.none;
}
