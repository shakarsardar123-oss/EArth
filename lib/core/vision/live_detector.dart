import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import 'live_detect.dart';

/// Points found in one camera frame. [size] is the frame size after rotation.
class DetectResult {
  const DetectResult(this.mode, this.points, this.size, [this.boxes = const <Rect>[]]);
  final DetectMode mode;
  final List<Offset> points;
  final Size size;
  final List<Rect> boxes;
}

class LiveDetector {
  LiveDetector._();

  static final ValueNotifier<DetectResult?> result =
      ValueNotifier<DetectResult?>(null);

  static FaceDetector? _face;
  static PoseDetector? _pose;
  static ObjectDetector? _obj;
  static bool _busy = false;

  static const Set<FaceContourType> _eyes = <FaceContourType>{
    FaceContourType.leftEye,
    FaceContourType.rightEye,
    FaceContourType.leftEyebrowTop,
    FaceContourType.leftEyebrowBottom,
    FaceContourType.rightEyebrowTop,
    FaceContourType.rightEyebrowBottom,
  };
  static const Set<FaceContourType> _lips = <FaceContourType>{
    FaceContourType.upperLipTop,
    FaceContourType.upperLipBottom,
    FaceContourType.lowerLipTop,
    FaceContourType.lowerLipBottom,
  };

  static Future<void> process(CameraImage img, CameraDescription cam) async {
    final DetectMode m = LiveDetect.mode.value;
    if (_busy || m == DetectMode.none) return;
    _busy = true;
    try {
      final InputImageRotation? rot =
          InputImageRotationValue.fromRawValue(cam.sensorOrientation);
      if (rot == null) return;
      final bool yuv = img.planes.length == 3;
      final Uint8List all = yuv ? _toNv21(img) : img.planes.first.bytes;
      final InputImage input = InputImage.fromBytes(
        bytes: all,
        metadata: InputImageMetadata(
          size: Size(img.width.toDouble(), img.height.toDouble()),
          rotation: rot,
          format: yuv
              ? InputImageFormat.nv21
              : InputImageFormatValue.fromRawValue(img.format.raw) ?? InputImageFormat.nv21,
          bytesPerRow: yuv ? img.width : img.planes.first.bytesPerRow,
        ),
      );
      final bool swap =
          rot == InputImageRotation.rotation90deg || rot == InputImageRotation.rotation270deg;
      final Size size = swap
          ? Size(img.height.toDouble(), img.width.toDouble())
          : Size(img.width.toDouble(), img.height.toDouble());
      final List<Offset> pts = <Offset>[];
      final List<Rect> boxes = <Rect>[];
      if (m == DetectMode.object) {
        _obj ??= ObjectDetector(
          options: ObjectDetectorOptions(
            mode: DetectionMode.stream,
            classifyObjects: false,
            multipleObjects: true,
          ),
        );
        final List<DetectedObject> objs = await _obj!.processImage(input);
        for (final DetectedObject o in objs) {
          boxes.add(o.boundingBox);
        }
      } else if (m == DetectMode.body) {
        _pose ??= PoseDetector(options: PoseDetectorOptions(mode: PoseDetectionMode.stream));
        final List<Pose> poses = await _pose!.processImage(input);
        for (final Pose p in poses) {
          for (final PoseLandmark l in p.landmarks.values) {
            pts.add(Offset(l.x, l.y));
          }
        }
      } else {
        _face ??= FaceDetector(
          options: FaceDetectorOptions(
            enableContours: true,
            performanceMode: FaceDetectorMode.fast,
          ),
        );
        final List<Face> faces = await _face!.processImage(input);
        for (final Face f in faces) {
          for (final MapEntry<FaceContourType, FaceContour?> e in f.contours.entries) {
            final FaceContour? c = e.value;
            if (c == null) continue;
            if (m == DetectMode.eyes && !_eyes.contains(e.key)) continue;
            if (m == DetectMode.lips && !_lips.contains(e.key)) continue;
            for (final Point<int> p in c.points) {
              pts.add(Offset(p.x.toDouble(), p.y.toDouble()));
            }
          }
        }
      }
      result.value = DetectResult(m, pts, size, boxes);
    } catch (_) {
      // a missed frame is fine
    } finally {
      _busy = false;
    }
  }

  static Uint8List _toNv21(CameraImage img) {
    final int w = img.width;
    final int h = img.height;
    final Uint8List out = Uint8List(w * h * 3 ~/ 2);
    final Plane y = img.planes[0];
    final Plane u = img.planes[1];
    final Plane v = img.planes[2];
    for (int r = 0; r < h; r++) {
      out.setRange(r * w, r * w + w, y.bytes, r * y.bytesPerRow);
    }
    final int us = u.bytesPerPixel ?? 1;
    final int vs = v.bytesPerPixel ?? 1;
    int o = w * h;
    for (int r = 0; r < h ~/ 2; r++) {
      for (int c = 0; c < w ~/ 2; c++) {
        out[o++] = v.bytes[r * v.bytesPerRow + c * vs];
        out[o++] = u.bytes[r * u.bytesPerRow + c * us];
      }
    }
    return out;
  }

  static Future<void> close() async {
    result.value = null;
    try {
      await _face?.close();
      await _pose?.close();
      await _obj?.close();
    } catch (_) {}
    _face = null;
    _pose = null;
    _obj = null;
  }
}
