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

  /// Switches to the front camera (faces) or the back one (things).
  static Future<void> Function(bool front)? useFront;
  static Future<String> Function(String what)? find;

  static Future<String> request(DetectMode m) async {
    final open = openCamera;
    if (open == null) return 'کامێرا ئامادە نییە.';
    final on = cameraIsOn;
    if (on == null || !on()) await open();
    final bool face = m == DetectMode.face || m == DetectMode.eyes || m == DetectMode.lips;
    await useFront?.call(face);
    mode.value = m;
    return 'باشە.';
  }

  static void stop() => mode.value = DetectMode.none;
}
