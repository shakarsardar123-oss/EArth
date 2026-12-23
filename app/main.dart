import 'dart:math';
import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:mediapipe_vision/mediapipe_vision.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const MaterialApp(debugShowCheckedModeBanner: false, home: HandTest()));
}

const cyan = Color(0xFF5EE7FF), orange = Color(0xFFFFB74D);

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

class _HandTestState extends State<HandTest>
    with SingleTickerProviderStateMixin {
  CameraController? cam;
  HandLandmarker? task;
  late final Ticker ticker;
  final scroll = ScrollController();
  final clock = Stopwatch()..start();
  String status = 'چاوەڕێ...';
  List<Offset> points = [];
  Size screen = Size.zero;
  Offset cursor = const Offset(100, 200), target = const Offset(100, 200);
  Offset pressAt = Offset.zero, rawStart = Offset.zero, rawLast = Offset.zero;
  Offset? boxPos;
  bool pressed = false, dragging = false, showHand = true;
  String drag = '';
  int last = -1, light = 0, checked = 0, selected = -1;
  bool dark = false;
  double imgW = 1, imgH = 1, time = 0, clickTime = -9;

  @override
  void initState() {
    super.initState();
    ticker = createTicker((elapsed) {
      final now = elapsed.inMicroseconds / 1e6;
      final dt = now - time;
      time = now;
      final speed = 8 + min((target - cursor).distance / 8, 22.0);
      setState(() => cursor = Offset.lerp(cursor, target, 1 - exp(-dt * speed))!);
    })..start();
    start();
  }

  Future<HandLandmarker> make(Delegate d) =>
      HandLandmarker.create(HandLandmarkerOptions(
          model: VisionModels.handLandmarker,
          numHands: 1,
          delegate: d,
          runningMode: RunningMode.liveStream));

  Future<void> start() async {
    try {
      final all = await availableCameras();
      final front = all.firstWhere(
          (c) => c.lensDirection == CameraLensDirection.front,
          orElse: () => all.first);
      final c = CameraController(front, ResolutionPreset.medium,
          enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420);
      await c.initialize();
      HandLandmarker t;
      try {
        t = await make(Delegate.gpu);
      } catch (_) {
        t = await make(Delegate.cpu);
      }
      t.results.listen((r) {
        if (!mounted) return;
        onHands(r.handLandmarks.isEmpty
            ? <Offset>[]
            : [for (final p in r.handLandmarks.first) Offset(p.x, p.y)]);
      }, onError: (e) => status = '$e');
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
      status = 'دەستت نیشان بدە';
    } catch (e) {
      status = '$e';
    }
  }

  bool get lightOn => light == 1 || (light == 0 && dark);

  void applyLight() {
    cam
        ?.setFlashMode(lightOn ? FlashMode.torch : FlashMode.off)
        .catchError((_) {});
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
    if (d != dark) {
      dark = d;
      applyLight();
    }
  }

  Rect get listRect => Rect.fromLTWH(
      20, screen.height * .14, screen.width - 40, screen.height * .56);
  Rect get lightRect =>
      Rect.fromLTWH(screen.width - 140, screen.height - 80, 120, 50);
  Rect get boxRect => boxPos! & const Size(130, 170);
  Rect get closeRect => Rect.fromLTWH(boxRect.right - 40, boxRect.top, 40, 40);

  double dist(Offset a, Offset b) =>
      Offset((a.dx - b.dx) * imgW, (a.dy - b.dy) * imgH).distance;

  void cancel() {
    pressed = false;
    dragging = false;
  }

  void onHands(List<Offset> p) {
    points = p;
    if (p.length < 21 || screen == Size.zero) {
      cancel();
      status = 'دەست نییە';
      return;
    }
    final folded = [12, 16, 20]
        .every((t) => dist(p[0], p[t]) < dist(p[0], p[t - 2]) * 1.15);
    if (!folded) {
      cancel();
      status = 'ڕاگیراوە: سێ پەنجەکە دابخە';
      return;
    }
    final mid = (p[4] + p[8]) / 2;
    final raw = Offset(((1 - mid.dx - .2) / .6).clamp(0.0, 1.0) * screen.width,
        ((mid.dy - .2) / .6).clamp(0.0, 1.0) * screen.height);
    final ratio = dist(p[4], p[8]) / max(dist(p[0], p[9]), 1);
    final touch = pressed ? ratio < .45 : ratio < .28;
    if (touch && !pressed) {
      pressed = true;
      dragging = false;
      pressAt = cursor;
      target = cursor;
      rawStart = raw;
      drag = showHand && boxRect.contains(cursor)
          ? 'box'
          : listRect.contains(cursor)
              ? 'scroll'
              : '';
    } else if (touch) {
      if (!dragging && (raw - rawStart).distance > 35) {
        dragging = true;
        rawLast = raw;
      }
      if (dragging) {
        final d = raw - rawLast;
        rawLast = raw;
        target = pressAt + (raw - rawStart);
        if (drag == 'box') boxPos = boxPos! + d;
        if (drag == 'scroll' && scroll.hasClients) {
          scroll.jumpTo((scroll.offset - d.dy * 1.5)
              .clamp(0.0, scroll.position.maxScrollExtent));
        }
      }
    } else {
      if (pressed && !dragging) click(pressAt);
      cancel();
      target = raw;
    }
    status = dragging ? 'ڕاکێشان' : pressed ? 'کلیک' : 'ماوس';
  }

  void click(Offset at) {
    clickTime = time;
    HapticFeedback.mediumImpact();
    if (showHand && closeRect.contains(at)) {
      showHand = false;
    } else if (lightRect.contains(at)) {
      light = (light + 1) % 3;
      applyLight();
    } else if (listRect.contains(at) && scroll.hasClients) {
      selected = ((at.dy - listRect.top + scroll.offset) / 72).floor();
    }
  }

  @override
  void dispose() {
    ticker.dispose();
    scroll.dispose();
    cam?.dispose();
    task?.dispose();
    super.dispose();
  }

  Widget label(String text) => Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
          border: Border.all(color: cyan),
          borderRadius: BorderRadius.circular(14)),
      child: Text(text, style: const TextStyle(color: cyan, fontSize: 18)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF01070E),
      body: LayoutBuilder(builder: (context, size) {
        screen = size.biggest;
        boxPos ??= Offset(16, screen.height - 190);
        return Stack(children: [
          Positioned.fromRect(
              rect: listRect,
              child: ListView.builder(
                  controller: scroll,
                  padding: EdgeInsets.zero,
                  itemExtent: 72,
                  itemCount: 30,
                  itemBuilder: (_, i) => Container(
                      margin: const EdgeInsets.all(4),
                      color: i == selected ? Colors.blue : Colors.white10,
                      alignment: Alignment.center,
                      child: Text('${i + 1}',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 24))))),
          Positioned(
              top: 40,
              left: 16,
              right: 16,
              child: Text(status,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: cyan, fontSize: 18))),
          if (lightOn)
            Positioned.fill(
                child: IgnorePointer(
                    child: DecoratedBox(
                        decoration: BoxDecoration(
                            border:
                                Border.all(color: Colors.white, width: 24))))),
          Positioned.fromRect(
              rect: lightRect,
              child: label(['خۆکار', 'داگیرساو', 'کوژاوە'][light])),
          if (showHand) ...[
            Positioned.fromRect(
                rect: boxRect,
                child: CustomPaint(painter: HandPainter(points, imgH / imgW))),
            Positioned.fromRect(rect: closeRect, child: label('×')),
          ],
          Positioned.fill(
              child: IgnorePointer(
                  child: CustomPaint(
                      painter: CursorPainter(
                          cursor, time, pressed, time - clickTime)))),
        ]);
      }),
    );
  }
}

class HandPainter extends CustomPainter {
  HandPainter(this.p, this.aspect);
  final List<Offset> p;
  final double aspect;
  static const fingers = [
    [0, 1, 2, 3, 4],
    [0, 5, 6, 7, 8],
    [0, 9, 10, 11, 12],
    [0, 13, 14, 15, 16],
    [0, 17, 18, 19, 20]
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = cyan
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    canvas.drawRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(14)),
        line);
    if (p.length < 21) return;
    Offset at(int i) =>
        Offset((1 - p[i].dx) * size.width, p[i].dy * size.width * aspect);
    for (final f in fingers) {
      for (var i = 1; i < f.length; i++) {
        canvas.drawLine(at(f[i - 1]), at(f[i]), line);
      }
    }
    for (var i = 0; i < 21; i++) {
      canvas.drawCircle(
          at(i), i == 4 || i == 8 ? 5 : 2.5, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(HandPainter old) => true;
}

class CursorPainter extends CustomPainter {
  CursorPainter(this.at, this.time, this.pressed, this.since);
  final Offset at;
  final double time, since;
  final bool pressed;

  @override
  void paint(Canvas canvas, Size size) {
    final color = pressed ? orange : cyan;
    final line = Paint()
      ..color = color
      ..strokeWidth = 2.5
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    canvas.translate(at.dx, at.dy);
    final ring = Rect.fromCircle(center: Offset.zero, radius: pressed ? 18 : 26);
    for (var i = 0; i < 3; i++) {
      canvas.drawArc(ring, time * 1.5 + i * 2 * pi / 3, 1.3, false, line);
    }
    final arrow = Path()
      ..moveTo(0, 0)
      ..lineTo(52, 45)
      ..lineTo(29, 48)
      ..lineTo(17, 71)
      ..close();
    canvas.drawPath(arrow, Paint()..color = color.withAlpha(45));
    canvas.drawPath(arrow, line);
    canvas.drawLine(const Offset(31, 57), const Offset(45, 87), line);
    canvas.drawLine(const Offset(37, 55), const Offset(51, 81), line);
    canvas.drawCircle(Offset.zero, 4, Paint()..color = Colors.white);
    if (since < .4) {
      canvas.drawCircle(Offset.zero, 10 + since * 120,
          line..color = orange.withAlpha((255 * (1 - since / .4)).round()));
    }
  }

  @override
  bool shouldRepaint(CursorPainter old) => true;
}
