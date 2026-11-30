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
      final int total = img.planes.fold<int>(0, (int n, Plane p) => n + p.bytes.length);
      final Uint8List all = Uint8List(total);
      int off = 0;
      for (final Plane p in img.planes) {
        all.setRange(off, off + p.bytes.length, p.bytes);
        off += p.bytes.length;
      }
      final InputImage input = InputImage.fromBytes(
        bytes: all,
        metadata: InputImageMetadata(
          size: Size(img.width.toDouble(), img.height.toDouble()),
          rotation: rot,
          format: InputImageFormatValue.fromRawValue(img.format.raw) ?? InputImageFormat.nv21,
          bytesPerRow: img.planes.first.bytesPerRow,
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
