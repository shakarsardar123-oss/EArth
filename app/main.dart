import 'dart:math';
import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mediapipe_vision/mediapipe_vision.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const MaterialApp(debugShowCheckedModeBanner: false, home: HandTest()));
}

VisionImage toImage(CameraImage f, int rot) {
  const s = 2;
  final sw = f.width ~/ s, sh = f.height ~/ s;
  final turned = rot == 90 || rot == 270;
  final w = turned ? sh : sw, h = turned ? sw : sh;
  final yp = f.planes[0], up = f.planes[1], vp = f.planes[2];
  final step = up.bytesPerPixel ?? 1;
  final out = Uint8List(w * h * 4);
  for (var sy = 0; sy < sh; sy++) {
    for (var sx = 0; sx < sw; sx++) {
      final y = yp.bytes[sy * s * yp.bytesPerRow + sx * s];
      final i = (sy * s ~/ 2) * up.bytesPerRow + (sx * s ~/ 2) * step;
      final u = up.bytes[i] - 128, v = vp.bytes[i] - 128;
      var dx = sx, dy = sy;
      if (rot == 90) { dx = sh - 1 - sy; dy = sx; }
      if (rot == 180) { dx = sw - 1 - sx; dy = sh - 1 - sy; }
      if (rot == 270) { dx = sy; dy = sw - 1 - sx; }
      final o = (dy * w + dx) * 4;
      out[o] = (y + ((1436 * v) >> 10)).clamp(0, 255);
      out[o + 1] = (y - ((352 * u + 731 * v) >> 10)).clamp(0, 255);
      out[o + 2] = (y + ((1815 * u) >> 10)).clamp(0, 255);
      out[o + 3] = 255;
    }
  }
  return VisionImage.fromPixels(
      pixels: out, width: w, height: h, format: VisionPixelFormat.rgba);
}

class HandTest extends StatefulWidget {
  const HandTest({super.key});
  @override
  State<HandTest> createState() => _HandTestState();
}

class _HandTestState extends State<HandTest> {
  CameraController? cam;
  HandLandmarker? task;
  String status = 'چاوەڕێ...';
  List<Offset> points = [];
  Offset cursor = const Offset(.5, .5);
  bool pinch = false;
  int light = 0, checked = 0;
  bool dark = false;
  int last = -1;
  double imgW = 1, imgH = 1;
  Size screen = Size.zero;
  final clock = Stopwatch()..start();
  final counts = List<int>.filled(6, 0);

  @override
  void initState() {
    super.initState();
    start();
  }

  Future<void> start() async {
    try {
      final all = await availableCameras();
      final front = all.firstWhere(
          (c) => c.lensDirection == CameraLensDirection.front,
          orElse: () => all.first);
      final c = CameraController(front, ResolutionPreset.medium,
          enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420);
      await c.initialize();
      final t = await HandLandmarker.create(HandLandmarkerOptions(
          model: VisionModels.handLandmarker,
          numHands: 1,
          runningMode: RunningMode.liveStream));
      t.results.listen((r) {
        if (!mounted) return;
        onHands(r.handLandmarks.isEmpty
            ? <Offset>[]
            : [for (final p in r.handLandmarks.first) Offset(p.x, p.y)]);
      }, onError: (e) => setState(() => status = '$e'));
      cam = c;
      task = t;
      final rot = front.sensorOrientation;
      await c.startImageStream((f) {
        final turned = rot == 90 || rot == 270;
        imgW = (turned ? f.height : f.width).toDouble();
        imgH = (turned ? f.width : f.height).toDouble();
        measure(f);
        final now = max(clock.elapsedMilliseconds, last + 1);
        last = now;
        t.detectAsync(VisionImage.deferred(() => toImage(f, rot)),
            timestampMilliseconds: now);
      });
      setState(() => status = 'دەستت نیشان بدە');
    } catch (e) {
      setState(() => status = '$e');
    }
  }

  bool get lightOn => light == 1 || (light == 0 && dark);

  Rect get lightRect =>
      Rect.fromLTWH(screen.width - 160, screen.height - 100, 120, 55);

  void applyLight() {
    cam
        ?.setFlashMode(lightOn ? FlashMode.torch : FlashMode.off)
        .catchError((_) {});
  }

  void nextLight() {
    light = (light + 1) % 3;
    applyLight();
  }

  void measure(CameraImage f) {
    final ms = clock.elapsedMilliseconds;
    if (ms - checked < 1000) return;
    checked = ms;
    final b = f.planes[0].bytes;
    var sum = 0, n = 0;
    for (var i = 0; i < b.length; i += 97) {
      sum += b[i];
      n++;
    }
    final y = sum ~/ n;
    final d = dark ? y < 150 : y < 60;
    if (d != dark && mounted) {
      setState(() {
        dark = d;
        applyLight();
      });
    }
  }

  double dist(Offset a, Offset b) =>
      Offset((a.dx - b.dx) * imgW, (a.dy - b.dy) * imgH).distance;

  Rect tile(int i) {
    final w = screen.width / 2, h = screen.height * .7 / 3;
    return Rect.fromLTWH((i % 2) * w, screen.height * .15 + (i ~/ 2) * h, w, h)
        .deflate(14);
  }

  void onHands(List<Offset> p) {
    setState(() {
      points = p;
      if (p.length < 21) {
        pinch = false;
        status = 'دەست نییە';
        return;
      }
      final ratio = dist(p[4], p[8]) / max(dist(p[0], p[9]), 1);
      final was = pinch;
      pinch = was ? ratio < .5 : ratio < .3;
      final open = [8, 12, 16, 20]
          .every((t) => dist(p[0], p[t]) > dist(p[0], p[t - 2]) * 1.15);
      if (pinch) {
        status = 'کلیک';
        if (!was &&
            lightRect.contains(Offset(
                cursor.dx * screen.width, cursor.dy * screen.height))) {
          nextLight();
        }
        if (!was) {
          final at = Offset(cursor.dx * screen.width, cursor.dy * screen.height);
          for (var i = 0; i < 6; i++) {
            if (tile(i).contains(at)) {
              counts[i]++;
              HapticFeedback.mediumImpact();
            }
          }
        }
      } else if (open) {
        status = 'ڕاگیراوە';
      } else {
        status = 'ماوس';
        final target = Offset(((1 - p[8].dx - .15) / .7).clamp(0.0, 1.0),
            ((p[8].dy - .15) / .7).clamp(0.0, 1.0));
        cursor = Offset.lerp(cursor, target, .4)!;
      }
    });
  }

  @override
  void dispose() {
    cam?.dispose();
    task?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(builder: (context, box) {
        screen = box.biggest;
        final at = Offset(cursor.dx * screen.width, cursor.dy * screen.height);
        return Stack(children: [
          for (var i = 0; i < 6; i++)
            Positioned.fromRect(
              rect: tile(i),
              child: Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: tile(i).contains(at) ? Colors.blue : Colors.white12,
                    borderRadius: BorderRadius.circular(24)),
                child: Text('${counts[i]}',
                    style: const TextStyle(color: Colors.white, fontSize: 40)),
              ),
            ),
          Positioned(
              top: 40,
              left: 16,
              right: 16,
              child: Text(status,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 22))),
          if (lightOn)
            Positioned.fill(
                child: IgnorePointer(
                    child: Container(
                        decoration: BoxDecoration(
                            border: Border.all(
                                color: Colors.white, width: 30))))),
          Positioned.fromRect(
              rect: lightRect,
              child: GestureDetector(
                  onTap: () => setState(nextLight),
                  child: Container(
                      alignment: Alignment.center,
                      color: Colors.black87,
                      child: Text(['خۆکار', 'داگیرساو', 'کوژاوە'][light],
                          style: const TextStyle(
                              color: Colors.white, fontSize: 18))))),
          for (final p in points)
            Positioned(
                left: 16 + (1 - p.dx) * 120,
                bottom: 16 + (1 - p.dy) * 120 * imgH / imgW,
                child: const Icon(Icons.circle, size: 5, color: Colors.green)),
          Positioned(
              left: at.dx - 18,
              top: at.dy - 18,
              child: Icon(pinch ? Icons.circle : Icons.radio_button_unchecked,
                  size: 36, color: Colors.cyanAccent)),
        ]);
      }),
    );
  }
}
