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

const cyan = Color(0xFF38B6FF), blue = Color(0xFF1E7BFF);
const yellow = Color(0xFFFFD23F);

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
  final scroll = ScrollController(), row = ScrollController();
  final clock = Stopwatch()..start();
  final frame = ValueNotifier<int>(0);
  String status = 'چاوەڕێ...', mode = '';
  List<Offset> points = [];
  Size screen = Size.zero;
  Offset cursor = const Offset(100, 200), target = const Offset(100, 200);
  Offset rawLast = Offset.zero, anchor = Offset.zero;
  Offset? boxPos, wrist;
  int section = -1;
  double menuAt = -9, seen = -9, otherSeen = -9;
  String chosen = '', engine = 'CPU';
  bool busy = false;
  int frames = 0, fps = 0, pending = -1;
  bool moved = false, inBox = false;
  Offset rawStart = Offset.zero;
  double pendingAt = 0;
  static const titles = ['خێرا', 'یاری', 'ئەپ'];
  static const menus = [
    ['دەنگ +', 'دەنگ −', 'موزیک', 'شاشە', 'کوژاندنەوە', 'داخستن'],
    ['یاری ١', 'یاری ٢', 'یاری ٣', 'یاری ٤', 'یاری ٥', 'داخستن'],
    ['کامێرا', 'یوتوب', 'براوسەر', 'سیتینگ', 'ئەپ ١', 'داخستن'],
  ];
  Rect? select;
  Set<int> picked = {};
  bool showHand = true, hover = false, dark = false;
  int last = -1, light = 0, checked = 0, across = -1;
  double imgW = 1, imgH = 1, time = 0, clickTime = -9;

  @override
  void initState() {
    super.initState();
    ticker = createTicker((elapsed) {
      final now = elapsed.inMicroseconds / 1e6;
      final dt = now - time;
      time = now;
      final speed = 10 + min((target - cursor).distance / 4, 30.0);
      cursor = Offset.lerp(cursor, target, 1 - exp(-dt * speed))!;
      frame.value++;
      final h = showHand && boxPos != null && boxRect.contains(cursor);
      if (h != hover) setState(() => hover = h);
    })..start();
    start();
  }

  Future<HandLandmarker> make(Delegate d) =>
      HandLandmarker.create(HandLandmarkerOptions(
          model: VisionModels.handLandmarker,
          numHands: 2,
          delegate: d,
          runningMode: RunningMode.liveStream));

  Future<void> start() async {
    try {
      final all = await availableCameras();
      final front = all.firstWhere(
          (c) => c.lensDirection == CameraLensDirection.front,
          orElse: () => all.first);
      final c = CameraController(front, ResolutionPreset.low,
          enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420);
      await c.initialize();
      HandLandmarker t;
      try {
        t = await make(Delegate.gpu);
        engine = 'GPU';
      } catch (_) {
        t = await make(Delegate.cpu);
      }
      t.results.listen((r) {
        if (!mounted) return;
        busy = false;
        frames++;
        onFrame([
          for (final h in r.handLandmarks) [for (final p in h) Offset(p.x, p.y)]
        ]);
      }, onError: (e) => say('$e'));
      cam = c;
      task = t;
      final rot = front.sensorOrientation;
      await c.startImageStream((f) {
        final turned = rot == 90 || rot == 270;
        imgW = (turned ? f.height : f.width).toDouble();
        imgH = (turned ? f.width : f.height).toDouble();
        measure(f);
        
        busy = true;
        final now = max(clock.elapsedMilliseconds, last + 1);
        last = now;
        t.detectAsync(VisionImage.deferred(() => toImage(f, rot)),
            timestampMilliseconds: now);
      });
      say('دەستت نیشان بدە');
    } catch (e) {
      say('$e');
    }
  }

  void say(String s) {
    if (mounted && s != status) setState(() => status = s);
  }

  bool get lightOn => light == 1 || (light == 0 && dark);

  void applyLight() {
    cam
        ?.setFlashMode(lightOn ? FlashMode.torch : FlashMode.off)
        .catchError((_) {});
  }

  void nextLight() {
    setState(() => light = const [2, 0, 1][light]);
    applyLight();
  }

  void measure(CameraImage f) {
    final ms = clock.elapsedMilliseconds;
    if (ms - checked < 1000) return;
    checked = ms;
    if (mounted) {
      setState(() {
        fps = frames;
        frames = 0;
      });
    }
    final b = f.planes[0].bytes;
    var sum = 0, n = 0;
    for (var i = 0; i < b.length; i += 97) {
      sum += b[i];
      n++;
    }
    final y = sum ~/ n;
    final d = dark ? y < 170 : y < 55;
    if (d != dark && mounted) {
      setState(() => dark = d);
      applyLight();
    }
  }

  Rect get listRect => Rect.fromLTWH(
      20, screen.height * .11, screen.width - 40, screen.height * .48);
  Rect get rowRect => Rect.fromLTWH(
      20, screen.height * .61, screen.width - 40, screen.height * .11);
  Rect get lightRect =>
      Rect.fromLTWH(screen.width - 140, screen.height - 80, 120, 50);
  Rect get boxRect => boxPos! & const Size(130, 175);
  Rect get closeRect => Rect.fromLTWH(boxRect.right - 40, boxRect.top, 40, 40);

  double dist(Offset a, Offset b) =>
      Offset((a.dx - b.dx) * imgW, (a.dy - b.dy) * imgH).distance;

  Offset map(Offset m) => Offset(
      ((1 - m.dx - .2) / .6).clamp(0.0, 1.0) * screen.width,
      ((m.dy - .2) / .6).clamp(0.0, 1.0) * screen.height);

  void onHands(List<Offset> p) {
    points = p;
    if (p.length < 21 || screen == Size.zero) {
      mode = '';
      select = null;
      say('دەست نییە');
      return;
    }
    final size = max(dist(p[0], p[9]), 1.0);
    bool up(int t) => dist(p[0], p[t]) > dist(p[0], p[t - 2]) * 1.15;
    final tips = [8, 12, 16, 20].map((t) => dist(p[4], p[t]) / size).toList();
    final gathered = tips.every((d) => d < .5) &&
        dist(p[0], p[12]) > size * 1.15 &&
        dist(p[0], p[16]) > size * 1.05;

    if (gathered && mode != 'select') {
      mode = 'select';
      anchor = cursor;
      target = cursor;
      picked = {};
    }
    if (mode == 'select') {
      final spread = tips.reduce((a, b) => a + b) / 4;
      final half = ((spread - .45) / .75).clamp(0.0, 1.0) * screen.width * .5;
      setState(() {
        select = Rect.fromCircle(center: anchor, radius: half);
        picked = {
          for (var i = 0; i < 30; i++)
            if (itemRect(i).overlaps(select!) && itemRect(i).overlaps(listRect))
              i
        };
      });
      say('دیاریکردن');
      if (spread > 1.2) {
        mode = 'done';
        setState(() => select = null);
      }
      return;
    }
    if (mode == 'done') {
      if (up(12) && up(16)) return;
      mode = '';
    }

    if (up(12) || up(16) || up(20)) {
      mode = '';
      say('ڕاگیراوە');
      return;
    }
    final ratio = dist(p[4], p[8]) / size;
    final alone = up(8) && dist(p[4], p[9]) / size < .6;
    final raw = map(alone ? p[8] : (p[4] + p[8]) / 2);
    final touch = !alone && ratio < (mode == 'click' ? .3 : .18);
    final near = ratio < (mode == 'hold' ? .65 : .5);
    if (touch) {
      if (mode != 'click') {
        mode = 'click';
        target = cursor;
        click(cursor);
      }
      say('کلیک');
      return;
    }
    if (mode == 'click' && !alone && ratio < .65) return;
    if (alone || near) {
      if (mode != 'hold') {
        mode = 'hold';
        rawStart = raw;
        rawLast = raw;
        moved = false;
        inBox = showHand && boxRect.contains(cursor);
        target = cursor;
      }
      if (!moved && (raw - rawStart).distance > 25) moved = true;
      if (moved) {
        final d = raw - rawLast;
        rawLast = raw;
        if (inBox) {
          setState(() => boxPos = boxPos! + d);
          target += d;
        } else if (d.dy.abs() >= d.dx.abs()) {
          move(scroll, d.dy);
        } else {
          move(row, d.dx);
        }
      }
      say(moved ? 'سکڕۆڵ' : 'دەست دانان');
      return;
    }
    mode = '';
    if ((raw - target).distance > 7) target = raw;
    say('ماوس');
  }

  Offset get menuCenter => Offset(screen.width / 2, screen.height * .42);
  double get menuR => min(screen.width / 2 - 12, 180.0);

  void onFrame(List<List<Offset>> hands) {
    var main = <Offset>[];
    List<Offset>? other;
    if (hands.isNotEmpty) {
      var i = 0;
      final w = wrist;
      if (w != null) {
        for (var k = 1; k < hands.length; k++) {
          if ((hands[k][0] - w).distance < (hands[i][0] - w).distance) i = k;
        }
      }
      if (w != null && (hands[i][0] - w).distance > .3 && time - seen < 1) {
        other = hands[i];
      } else {
        main = hands[i];
        wrist = main[0];
        seen = time;
        if (hands.length > 1) other = hands[i == 0 ? 1 : 0];
      }
    }
    if (time - seen > 1) wrist = null;
    if (other != null &&
        main.isNotEmpty &&
        (other[0] - main[0]).distance < .18) {
      other = null;
    }
    if (other == null) pending = -1;
    onHands(main);
    if (other != null) {
      otherSeen = time;
      left(other);
    } else if (time - otherSeen > 5) {
      section = -1;
    }
  }

  void left(List<Offset> p) {
    if (p.length < 21) return;
    final size = max(dist(p[0], p[9]), 1.0);
    bool up(int t) => dist(p[0], p[t]) > dist(p[0], p[t - 2]) * 1.15;
    var next = -1;
    if (dist(p[4], p[16]) / size < .3 && up(8)) {
      next = 2;
    } else if (dist(p[4], p[8]) / size < .3 && up(12) && up(16)) {
      next = 0;
    } else if (up(8) && up(12) && !up(16) && dist(p[8], p[12]) / size < .25) {
      next = 1;
    }
    if (next != pending) {
      pending = next;
      pendingAt = time;
      return;
    }
    if (next >= 0 && next != section && time - pendingAt > .4) {
      section = next;
      menuAt = time;
      chosen = '';
      HapticFeedback.mediumImpact();
    }
  }

  bool pickMenu(Offset at) {
    if (section < 0) return false;
    final v = at - menuCenter;
    if (v.distance > menuR) return false;
    if (v.distance < menuR * .52) return true;
    final deg = atan2(v.dy, v.dx) * 180 / pi;
    final k = ((deg + 480) % 360) ~/ 60;
    final name = menus[section][k % 6];
    if (name == 'داخستن') {
      section = -1;
    } else {
      chosen = name;
    }
    return true;
  }

  void move(ScrollController c, double d) {
    if (!c.hasClients) return;
    c.jumpTo((c.offset - d * 2).clamp(0.0, c.position.maxScrollExtent));
  }

  Rect itemRect(int i) => Rect.fromLTWH(
      listRect.left,
      listRect.top + i * 64 - (scroll.hasClients ? scroll.offset : 0),
      listRect.width,
      64);

  void click(Offset at) {
    clickTime = time;
    HapticFeedback.mediumImpact();
    if (pickMenu(at)) return;
    setState(() {
      if (showHand && closeRect.contains(at)) {
        showHand = false;
      } else if (lightRect.contains(at)) {
        nextLight();
      } else if (listRect.contains(at) && scroll.hasClients) {
        picked = {(at.dy - listRect.top + scroll.offset) ~/ 64};
      } else if (rowRect.contains(at) && row.hasClients) {
        across = (at.dx - rowRect.left + row.offset) ~/ 90;
      }
    });
  }

  @override
  void dispose() {
    ticker.dispose();
    scroll.dispose();
    row.dispose();
    cam?.dispose();
    task?.dispose();
    super.dispose();
  }

  Widget label(String text, VoidCallback onTap) => GestureDetector(
      onTap: onTap,
      child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
              color: Colors.black,
              border: Border.all(color: cyan),
              borderRadius: BorderRadius.circular(14)),
          child:
              Text(text, style: const TextStyle(color: cyan, fontSize: 18))));

  Widget item(int i, bool on) => Container(
      margin: const EdgeInsets.all(4),
      color: on ? blue : Colors.white10,
      alignment: Alignment.center,
      child: Text('${i + 1}',
          style: const TextStyle(color: Colors.white, fontSize: 22)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF01070E),
      body: LayoutBuilder(builder: (context, size) {
        screen = size.biggest;
        boxPos ??= Offset(16, screen.height - 195);
        return Stack(children: [
          Positioned.fromRect(
              rect: listRect,
              child: ListView.builder(
                  controller: scroll,
                  padding: EdgeInsets.zero,
                  itemExtent: 64,
                  itemCount: 30,
                  itemBuilder: (_, i) => item(i, picked.contains(i)))),
          Positioned.fromRect(
              rect: rowRect,
              child: ListView.builder(
                  controller: row,
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.zero,
                  itemExtent: 90,
                  itemCount: 20,
                  itemBuilder: (_, i) => item(i, i == across))),
          Positioned(
              top: 40,
              left: 16,
              right: 16,
              child: Text('$status  •  $engine $fps',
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
              child: label(['خۆکار', 'داگیرساو', 'کوژاوە'][light], nextLight)),
          if (showHand) ...[
            Positioned.fromRect(
                rect: boxRect,
                child: CustomPaint(painter: HandPainter(this))),
            if (hover)
              Positioned.fromRect(
                  rect: closeRect,
                  child: label('×', () => setState(() => showHand = false))),
          ],
          Positioned.fill(
              child: IgnorePointer(
                  child: CustomPaint(
                      painter: MenuPainter(this),
                      foregroundPainter: CursorPainter(this)))),
        ]);
      }),
    );
  }
}

class HandPainter extends CustomPainter {
  HandPainter(this.s) : super(repaint: s.frame);
  final _HandTestState s;
  static const fingers = [
    [0, 1, 2, 3, 4],
    [0, 5, 6, 7, 8],
    [5, 9, 10, 11, 12],
    [9, 13, 14, 15, 16],
    [13, 17, 18, 19, 20],
    [0, 17]
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = cyan
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    canvas.drawRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(14)),
        line);
    final p = s.points;
    if (p.length < 21) return;
    final aspect = s.imgH / s.imgW;
    Offset at(int i) =>
        Offset((1 - p[i].dx) * size.width, p[i].dy * size.width * aspect);
    final bone = Paint()
      ..color = Colors.greenAccent
      ..strokeWidth = 2.5;
    for (final f in fingers) {
      for (var i = 1; i < f.length; i++) {
        canvas.drawLine(at(f[i - 1]), at(f[i]), bone);
      }
    }
    for (var i = 0; i < 21; i++) {
      canvas.drawCircle(
          at(i), i == 4 || i == 8 ? 5 : 3, Paint()..color = Colors.green);
    }
  }

  @override
  bool shouldRepaint(HandPainter old) => true;
}

class CursorPainter extends CustomPainter {
  CursorPainter(this.s) : super(repaint: s.frame);
  final _HandTestState s;

  @override
  void paint(Canvas canvas, Size size) {
    final box = s.select;
    if (box != null) {
      canvas.drawRect(box, Paint()..color = blue.withAlpha(50));
      canvas.drawRect(
          box,
          Paint()
            ..color = cyan
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2);
    }
    final line = Paint()
      ..color = blue
      ..style = PaintingStyle.stroke;
    canvas.translate(s.cursor.dx, s.cursor.dy);
    final r = s.mode == 'click' || s.mode == 'hold' ? .55 : .68;
    final t = s.time;
    void arcs(double radius, int n, double sweep, double turn, double width) {
      for (var i = 0; i < n; i++) {
        canvas.drawArc(
            Rect.fromCircle(center: Offset.zero, radius: radius * r),
            turn + i * 2 * pi / n,
            sweep,
            false,
            line..strokeWidth = width);
      }
    }

    arcs(35, 36, .05, t * .4, 3);
    arcs(30.5, 1, 1.1, -t * 1.2, 3);
    arcs(26, 3, 1.5, t * 1.5, 2.5);
    line.color = yellow;
    arcs(19, 8, .35, -t * 2, 2);
    line.color = blue;
    arcs(11, 2, 2.4, t * 3, 2);
    canvas.drawCircle(Offset.zero, 3, Paint()..color = Colors.white);
    final since = t - s.clickTime;
    if (since < .3) {
      canvas.drawCircle(
          Offset.zero,
          12 + since * 100,
          line
            ..strokeWidth = 2
            ..color = cyan.withAlpha((255 * (1 - since / .3)).round()));
    }
  }

  @override
  bool shouldRepaint(CursorPainter old) => true;
}

class MenuPainter extends CustomPainter {
  MenuPainter(this.s) : super(repaint: s.frame);
  final _HandTestState s;

  void text(Canvas canvas, String value, Offset at, double size, Color color) {
    final t = TextPainter(
        text: TextSpan(
            text: value, style: TextStyle(color: color, fontSize: size)),
        textDirection: TextDirection.rtl)
      ..layout();
    t.paint(canvas, at - Offset(t.width / 2, t.height / 2));
    t.dispose();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (s.section < 0) return;
    final c = s.menuCenter, r = s.menuR, t = s.time;
    final since = t - s.menuAt;
    final boost = 8 * (1 - exp(-since * 3));
    canvas.drawCircle(c, r + 10, Paint()..color = Colors.black.withAlpha(215));
    final line = Paint()..style = PaintingStyle.stroke;
    void ring(double radius, double width, int n, double sweep, double turn,
        Color color) {
      for (var i = 0; i < n; i++) {
        canvas.drawArc(
            Rect.fromCircle(center: c, radius: radius),
            turn + i * 2 * pi / n,
            sweep,
            false,
            line
              ..strokeWidth = width
              ..color = color);
      }
    }

    ring(r + 5, 3, 90, .02, t * .1 + boost, cyan);
    ring(r * .42, 7, 48, .045, -t * .4 - boost, yellow);
    ring(r * .35, 3, 3, 1.4, t + boost, blue);
    ring(r * .29, 1.5, 6, .6, -t * .7, cyan);
    const mix = 'ابتجحخدرسشعفقکلمنوهی';
    final random = Random();
    for (var k = 0; k < 6; k++) {
      final f = ((since - .5 - k * .22) / .8).clamp(0.0, 1.0);
      final mid = -pi / 2 + k * pi / 3;
      final path = Path()
        ..arcTo(Rect.fromCircle(center: c, radius: r), mid - .48, .96, true)
        ..arcTo(
            Rect.fromCircle(center: c, radius: r * .52), mid + .46, -.92, false)
        ..close();
      canvas.drawPath(path, Paint()..color = blue.withAlpha((50 * f).round()));
      canvas.drawPath(
          path,
          line
            ..strokeWidth = 1.2
            ..color = cyan.withAlpha((255 * f).round()));
      final name = _HandTestState.menus[s.section][k];
      final shown = f > .75
          ? name
          : List.generate(name.length, (_) => mix[random.nextInt(mix.length)])
              .join();
      text(canvas, shown, c + Offset(cos(mid), sin(mid)) * (r * .76), 13,
          Colors.white.withAlpha((40 + 215 * f).round()));
    }
    text(canvas, s.chosen.isEmpty ? _HandTestState.titles[s.section] : s.chosen,
        c, 17, Colors.white);
  }

  @override
  bool shouldRepaint(MenuPainter old) => true;
}
