import 'dart:async';
import 'dart:io' show File;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:permission_handler/permission_handler.dart';

import "../core/phone_agent/debug_toast.dart";
import '../core/vision/live_detect.dart';
import '../core/vision/live_detector.dart';
import '../core/vision/live_vision_frame.dart';

/// Camera for Live Mode: shows a preview and keeps the latest still frame in
/// [LiveVisionFrame] (one photo every 2 s, only while the assistant listens).
///
/// Every operation (start, stop, switch, flash) runs one after another in a
/// queue, so pressing the buttons quickly can never open or close the camera
/// twice at the same time.
class LiveCamera {
  LiveCamera() {
    LiveDetect.mode.addListener(_onDetectMode);
  }

  final ValueNotifier<bool> active = ValueNotifier<bool>(false);

  /// Flash on. Back camera: the real torch. Front camera: the UI draws a
  /// bright screen light instead (phones have no front torch).
  final ValueNotifier<bool> torchOn = ValueNotifier<bool>(false);

  /// True while the front camera is open.
  final ValueNotifier<bool> isFront = ValueNotifier<bool>(false);

  /// Photos are only taken while this is true (the assistant is listening).
  bool capturing = true;

  /// Automatic light (front camera: the screen light) from the brightness of
  /// each photo. A manual toggle turns it off until the camera is reopened.
  bool autoTorch = true;

  CameraController? _ctl;
  List<CameraDescription> _cams = const <CameraDescription>[];
  int _idx = 0;
  Timer? _timer;
  bool _busy = false;
  Future<void> _queue = Future<void>.value();
  int _epoch = 0;

  Future<void> _run(Future<void> Function() job) {
    final Future<void> next = _queue.then((_) => job()).catchError((Object _) {});
    _queue = next;
    return next;
  }

  Future<void> start() => _run(_start);

  Future<void> stop() {
    _epoch++; // an unfinished start / switch notices this and gives up
    return _run(_stop);
  }

  Future<void> switchCamera() => _run(_switch);

  Future<void> toggleTorch() => _run(_torch);

  Future<void> _start() async {
    if (active.value) return;
    final int ep = _epoch;
    try {
      final PermissionStatus st = await Permission.camera.request();
      if (!st.isGranted) {
        debugToast("Camera: permission denied");
        return;
      }
      if (ep != _epoch) return;
      _cams = await availableCameras();
      if (_cams.isEmpty || ep != _epoch) return;
      final int back =
          _cams.indexWhere((CameraDescription c) => c.lensDirection == CameraLensDirection.front);
      _idx = back >= 0 ? back : 0;
      try {
        await _open(ep);
      } catch (e1) {
        debugToast("Camera: open failed ($e1), retrying");
        await Future<void>.delayed(const Duration(milliseconds: 700));
        if (ep != _epoch) return;
        await _open(ep);
      }
    } catch (_) {
      await _stop();
    }
  }

  Future<void> _open(int ep) async {
    final CameraController? old = _ctl;
    _ctl = null;
    active.value = false;
    torchOn.value = false;
    autoTorch = true;
    try {
      await old?.dispose();
    } catch (_) {}
    final CameraController c = CameraController(
      _cams[_idx],
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.nv21,
    );
    try {
      await c.initialize();
      // The default is "auto": in a dark room every still photo (one every 2 s)
      // fired the flash like a camera. The flash only runs when the user asks.
      try {
        await c.setFlashMode(FlashMode.off);
      } catch (_) {}
    } catch (_) {
      try {
        await c.dispose();
      } catch (_) {}
      rethrow;
    }
    if (ep != _epoch) {
      try {
        await c.dispose();
      } catch (_) {}
      return;
    }
    _ctl = c;
    isFront.value = _cams[_idx].lensDirection == CameraLensDirection.front;
    LiveVisionFrame.enabled = true;
    active.value = true;
    unawaited(_run(_syncStream));
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 2), (Timer _) => _capture());
    unawaited(_capture());
  }

  Future<void> _switch() async {
    if (!active.value || _cams.length < 2) return;
    final int ep = _epoch;
    final CameraLensDirection cur = _cams[_idx].lensDirection;
    int next = _cams.indexWhere((CameraDescription c) =>
        c.lensDirection != cur && c.lensDirection != CameraLensDirection.external);
    if (next < 0) next = (_idx + 1) % _cams.length;
    _idx = next;
    try {
      await _open(ep);
    } catch (_) {
      await _stop();
    }
  }

  Future<void> _torch() async {
    autoTorch = false;
    await _applyTorch(!torchOn.value);
  }

  Future<void> _applyTorch(bool want) async {
    final CameraController? c = _ctl;
    if (c == null || !c.value.isInitialized) return;
    if (isFront.value) {
      torchOn.value = want; // the UI draws the screen light
      return;
    }
    try {
      await c.setFlashMode(want ? FlashMode.torch : FlashMode.off);
      torchOn.value = want;
    } catch (_) {}
  }

  Future<void> _capture() async {
    final CameraController? c = _ctl;
    if (c == null || !c.value.isInitialized || _busy || !capturing || c.value.isStreamingImages) return;
    if (c.value.isTakingPicture) return;
    _busy = true;
    try {
      final XFile f = await c.takePicture();
      final Uint8List bytes = await f.readAsBytes();
      LiveVisionFrame.set(bytes);
      if (autoTorch && isFront.value) unawaited(_autoLight(bytes));
      try {
        await File(f.path).delete();
      } catch (_) {}
      // Some phones switch the torch off when a photo is taken: put it back.
      if (torchOn.value && !isFront.value) {
        try {
          await c.setFlashMode(FlashMode.torch);
        } catch (_) {}
      }
    } catch (_) {
      // ignore: a missed frame is fine
    } finally {
      _busy = false;
    }
  }

  void _onDetectMode() {
    unawaited(_run(_syncStream));
  }

  Future<void> _syncStream() async {
    final CameraController? c = _ctl;
    if (c == null || !c.value.isInitialized) return;
    final bool want = LiveDetect.mode.value != DetectMode.none;
    try {
      if (want && !c.value.isStreamingImages) {
        final CameraDescription d = _cams[_idx];
        await c.startImageStream((CameraImage img) {
          unawaited(LiveDetector.process(img, d));
        });
      } else if (!want && c.value.isStreamingImages) {
        await c.stopImageStream();
        LiveDetector.result.value = null;
      }
    } catch (_) {}
  }

  Future<void> _autoLight(Uint8List bytes) async {
    try {
      final ui.Codec codec = await ui.instantiateImageCodec(bytes, targetWidth: 32);
      final ui.FrameInfo fi = await codec.getNextFrame();
      final ByteData? bd = await fi.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      fi.image.dispose();
      codec.dispose();
      if (bd == null) return;
      final int n = bd.lengthInBytes ~/ 4;
      if (n == 0) return;
      double sum = 0;
      for (int i = 0; i < n; i++) {
        sum += 0.299 * bd.getUint8(i * 4) +
            0.587 * bd.getUint8(i * 4 + 1) +
            0.114 * bd.getUint8(i * 4 + 2);
      }
      final double avg = sum / n;
      if (!autoTorch || !isFront.value) return;
      if (!torchOn.value && avg < 40) {
        await _applyTorch(true);
      } else if (torchOn.value && avg > 120) {
        await _applyTorch(false);
      }
    } catch (_) {}
  }

  Widget? preview() {
    final CameraController? c = _ctl;
    if (c == null || !c.value.isInitialized) return null;
    final Size? ps = c.value.previewSize;
    if (ps == null) return CameraPreview(c);
    return FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(width: ps.height, height: ps.width, child: CameraPreview(c)),
    );
  }

  Future<void> _stop() async {
    _timer?.cancel();
    _timer = null;
    active.value = false;
    torchOn.value = false;
    LiveVisionFrame.clear();
    LiveDetector.result.value = null;
    final CameraController? c = _ctl;
    _ctl = null;
    try {
      await c?.setFlashMode(FlashMode.off);
    } catch (_) {}
    try {
      await c?.dispose();
    } catch (_) {}
  }
}
