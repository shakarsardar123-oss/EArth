import 'package:flutter/services.dart';

/// Captures the microphone natively as 16 kHz PCM.
class MicCapture {
  MicCapture(this.onChunk) {
    _out.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'micChunk' && _on) onChunk(call.arguments as Uint8List);
      return null;
    });
  }

  static const MethodChannel _ctl = MethodChannel('com.texo.texo/system_control');
  static const MethodChannel _out = MethodChannel('com.texo.texo/mic_out');

  final void Function(Uint8List) onChunk;
  bool _on = false;

  Future<bool> start() async {
    final Map<dynamic, dynamic>? r = await _ctl.invokeMethod<Map<dynamic, dynamic>>('micStart');
    _on = r?['ok'] == true;
    return _on;
  }

  Future<void> stop() async {
    _on = false;
    await _ctl.invokeMethod<dynamic>('micStop');
  }
}
