import 'dart:math';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:camera/camera.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:mediapipe_vision/mediapipe_vision.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_wheel.dart';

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

class ControlModeScreen extends StatefulWidget {
  const ControlModeScreen({super.key});
  @override
  State<ControlModeScreen> createState() => _ControlModeScreenState();
}

class _ControlModeScreenState extends State<ControlModeScreen>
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
  bool moved = false, inBox = false, vertical = true;
  Offset rawStart = Offset.zero;
  double pendingAt = 0;
  int drawn = -1;
  double closeAt = -1;
  double bothAt = -1;
  double selectSize = 0;
  double volume = .5, volStart = .5, swipeAt = -9;
  Offset swipeStart = Offset.zero;
  static const sound = MethodChannel('hand/volume');
  Offset? rw, lw;
  List<Offset> smooth = [];
  int pinchFrames = 0;
  Offset knobLast = Offset.zero;
  double knobDir = 0, knobTurn = 0;
  double rt = -9, lt = -9;
  int rBad = 0, lBad = 0;
  int uiFrames = 0, ui = 0;
  Rect? selectTo;
  static const titles = ['خێرا', 'یاری', 'ئەپ'];
  static const menus = [
    ['دەنگ', 'موزیک', 'شاشە', 'کوژاندنەوە', 'سیتینگ', 'داخستن'],
    ['یاریەکان', 'ئەپەکان', 'گۆرانی', 'کامێرا', 'یوتوب', 'داخستن'],
    ['کامێرا', 'یوتوب', 'براوسەر', 'سیتینگ', 'ئەپەکان', 'داخستن'],
  ];
  Rect? select;
  Set<int> picked = {};
  String sides = '';
  double leftSeen = -9;
  bool showHand = false, hover = false, dark = false;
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
      uiFrames++;
      final to = selectTo;
      select = mode == 'select' && to != null
          ? Rect.lerp(select ?? to.center & Size.zero, to, 1 - exp(-dt * 18))
          : null;
      if (section >= 0) {
        drawn = section;
        closeAt = -1;
      } else if (drawn >= 0 && closeAt < 0) {
        closeAt = time;
      } else if (drawn >= 0 && time - closeAt > .25) {
        drawn = -1;
      }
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
      final c = CameraController(front, ResolutionPreset.medium,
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
        ], [
          for (final h in r.handedness) '${h.first.categoryName}'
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
        
        if (busy && clock.elapsedMilliseconds - last < 250) return;
        busy = true;
        final now = max(clock.elapsedMilliseconds, last + 1);
        last = now;
        t.detectAsync(VisionImage.deferred(() => toImage(f, rot)),
            timestampMilliseconds: now);
      });
      say('دەستت نیشان بدە');
      readVolume();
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
        ui = uiFrames;
        uiFrames = 0;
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

  Future<void> readVolume() async {
    try {
      volume = await sound.invokeMethod<double>('get') ?? volume;
    } catch (_) {}
  }

  bool onVolume(Offset at) {
    if (section != 0) return false;
    final v = at - menuCenter;
    if (v.distance > menuR || v.distance < menuR * .52) return false;
    return ((atan2(v.dy, v.dx) * 180 / pi + 480) % 360) ~/ 60 == 0;
  }

  void onHands(List<Offset> p) {
    points = p;
    if (p.length < 21 || screen == Size.zero) {
      if (time - rt > .25) mode = '';
      return;
    }
    final size = max(dist(p[0], p[9]), 1.0);
    bool up(int t) => dist(p[0], p[t]) > dist(p[0], p[t - 2]) * 1.15;
    final raw = map((p[4] + p[8]) / 2);
    final palm = map(p[9]);
    final ratio = dist(p[4], p[8]) / size;

    if (section >= 0 && ratio > .8 && [8, 12, 16, 20].every(up)) {
      if (mode != 'swipe') {
        mode = 'swipe';
        swipeStart = palm;
      }
      final dx = palm.dx - swipeStart.dx;
      if (dx.abs() > screen.width * .25 && time - swipeAt > .6) {
        section = (section + (dx > 0 ? 1 : 2)) % 3;
        menuAt = time;
        chosen = '';
        swipeAt = time;
        swipeStart = palm;
        HapticFeedback.mediumImpact();
      }
      say('گۆڕینی بەش');
      return;
    }

    final tips = [8, 12, 16, 20].map((t) => dist(p[4], p[t]) / size).toList();
    final gathered = tips.every((d) => d < .6) &&
        dist(p[0], p[12]) > size * 1.1 &&
        dist(p[0], p[16]) > size;
    if (gathered && mode != 'select' && section < 0) {
      mode = 'select';
      anchor = cursor;
      rawStart = palm;
      selectTo = null;
      selectSize = size;
      setState(() => picked = {});
    }
    if (mode == 'select') {
      if (size < selectSize * .7) {
        mode = '';
        selectTo = null;
        HapticFeedback.heavyImpact();
        const MethodChannel('hand/action').invokeMethod<bool>('run', 'هۆم').catchError((Object _) => false);
        return;
      }
      if (tips.reduce((a, b) => a + b) / 4 > .85) {
        mode = '';
        return;
      }
      target = anchor + (palm - rawStart) * 1.3;
      final box = Rect.fromPoints(anchor, target);
      selectTo = box;
      final next = {
        for (var i = 0; i < 30; i++)
          if (itemRect(i).overlaps(box) && itemRect(i).overlaps(listRect)) i
      };
      if (next.length != picked.length || !next.containsAll(picked)) {
        setState(() => picked = next);
      }
      say('دیاریکردن');
      return;
    }

    if (section < 0 && up(8) && up(12) && !up(16) && !up(20) && ratio > .6) {
      knob(map(p[8]));
      return;
    }

    if (mode == 'volume') {
      if (ratio < .4) {
        final v = (volStart + (rawStart.dy - palm.dy) / (screen.height * .35))
            .clamp(0.0, 1.0);
        if ((v - volume).abs() >= .03 || ((v == 0 || v == 1) && v != volume)) {
          volume = v;
          sound.invokeMethod<void>('set', volume).catchError((_) {});
        }
        chosen = 'دەنگ ${(volume * 100).round()}%';
        say('دەنگ');
      } else {
        mode = '';
      }
      return;
    }

    final folded = [12, 16, 20]
        .every((t) => dist(p[0], p[t]) < dist(p[0], p[t - 2]) * 1.15);
    if (!folded) {
      mode = '';
      say('ڕاگیراوە');
      return;
    }
    if (ratio < (mode == 'click' ? .3 : .21)) {
      if (mode != 'click') {
        target = cursor;
        if (++pinchFrames < 2) return;
        if (onVolume(cursor)) {
          mode = 'volume';
          rawStart = palm;
          volStart = volume;
          chosen = 'دەنگ ${(volume * 100).round()}%';
          HapticFeedback.mediumImpact();
          return;
        }
        mode = 'click';
        click(cursor);
      }
      say('کلیک');
      return;
    }
    pinchFrames = 0;
    if (mode == 'click' && ratio < .45) return;
    if (ratio < (mode == 'hold' ? .5 : .36) &&
        dist(p[4], p[5]) > size * .35) {
      if (mode != 'hold') {
        mode = 'hold';
        rawStart = palm;
        rawLast = palm;
        moved = false;
        target = cursor;
      }
      final from = palm - rawStart;
      if (!moved && from.distance > 30) {
        moved = true;
        vertical = from.dy.abs() >= from.dx.abs();
        rawLast = palm;
      }
      if (moved) {
        final d = palm - rawLast;
        if (section < 0) {
          move(vertical ? scroll : row, vertical ? d.dy : d.dx);
        }
        rawLast = palm;
      }
      say(moved ? 'سکڕۆڵ' : 'دەست دانان');
      return;
    }
    mode = '';
    if ((raw - target).distance > 7) target = raw;
    say('ماوس');
  }

  /// Clockwise raises the volume, anticlockwise lowers it.
  void knob(Offset tip) {
    if (mode != 'knob') {
      mode = 'knob';
      knobLast = tip;
      knobDir = 0;
      knobTurn = 0;
      say('خولانەوە بۆ دەنگ');
      return;
    }
    final d = tip - knobLast;
    if (d.distance < 16) return;
    final dir = atan2(d.dy, d.dx);
    if (knobDir != 0) {
      var turn = dir - knobDir;
      if (turn > pi) turn -= 2 * pi;
      if (turn < -pi) turn += 2 * pi;
      if (turn.abs() < 1.6) knobTurn += turn;
    }
    knobDir = dir;
    knobLast = tip;
    if (knobTurn.abs() > pi / 4) {
      final step = knobTurn.sign;
      knobTurn -= step * pi / 4;
      if (wheel != null) {
        turn += step * WheelLayout.spacing;
        return;
      }
      volume = (volume + step * .06).clamp(0.0, 1.0);
      sound.invokeMethod<void>('set', volume).catchError((_) {});
      HapticFeedback.selectionClick();
    }
    say('دەنگ ${(volume * 100).round()}%');
  }

  void flick(Offset from) {
    final vertical = from.dy.abs() >= from.dx.abs();
    final c = vertical ? scroll : row;
    final v = vertical ? from.dy : from.dx;
    if (!c.hasClients) return;
    c.animateTo(
        (c.offset - v.sign * 320).clamp(0.0, c.position.maxScrollExtent),
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeOutCubic);
  }

  Offset get menuCenter => Offset(screen.width / 2, screen.height * .42);
  double get menuR => min(screen.width / 2 - 12, 180.0);

  void onFrame(List<List<Offset>> hands, List<String> names) {
    var right = <Offset>[];
    List<Offset>? leftHand;
    for (var i = 0; i < hands.length && i < names.length; i++) {
      final w = hands[i][0];
      bool near(Offset? o, double at) =>
          o != null && time - at < .5 && (w - o).distance < .2;
      var side = names[i];
      final wasRight = near(rw, rt), wasLeft = near(lw, lt);
      if (wasRight && !wasLeft) {
        if (side == 'Right') {
          rBad = 0;
        } else if (++rBad < 8) {
          side = 'Right';
        } else {
          rw = null;
          rBad = 0;
        }
      } else if (wasLeft && !wasRight) {
        if (side == 'Left') {
          lBad = 0;
        } else if (++lBad < 8) {
          side = 'Left';
        } else {
          lw = null;
          lBad = 0;
        }
      }
      if (side == 'Right' && right.isEmpty) {
        right = hands[i];
        rw = w;
        rt = time;
      } else if (side == 'Left' && leftHand == null) {
        leftHand = hands[i];
        lw = w;
        lt = time;
      }
    }
    if (leftHand != null &&
        right.isNotEmpty &&
        (leftHand[0] - right[0]).distance < .25) {
      if (bothAt < 0) bothAt = time;
      if (time - bothAt > .5 && mounted) {
        bothAt = 1e12;
        HapticFeedback.heavyImpact();
        Navigator.of(context).popUntil((Route<dynamic> r) => r.isFirst);
        return;
      }
    } else {
      bothAt = -1;
    }
    if (leftHand != null &&
        right.isNotEmpty &&
        (leftHand[0] - right[0]).distance < .1) {
      leftHand = null;
    }
    if (right.length == 21) {
      if (smooth.length == 21) {
        right = [
          for (var i = 0; i < 21; i++)
            Offset.lerp(smooth[i], right[i],
                (.35 + (right[i] - smooth[i]).distance * 14).clamp(.35, 1.0))!
        ];
      }
      smooth = right;
    } else {
      smooth = [];
    }
    onHands(right);
    if (right.isEmpty) {
      say(leftHand != null ? 'دەستی چەپ دیارە' : 'دەست نییە');
    }
    if (leftHand != null) {
      leftSeen = time;
      left(leftHand);
    } else if (time - leftSeen > .3) {
      pending = -1;
    }
  }

  void left(List<Offset> p) {
    if (p.length < 21) return;
    final size = max(dist(p[0], p[9]), 1.0);
    var next = -1;
    if ([8, 12, 16, 20].every((t) => dist(p[0], p[t]) < size * 1.15)) {
      next = 3;
    } else {
      var best = .4;
      const tips = [8, 12, 16];
      for (var k = 0; k < 3; k++) {
        final d = dist(p[4], p[tips[k]]) / size;
        if (d < best) {
          best = d;
          next = k;
        }
      }
    }
    if (next != pending) {
      pending = next;
      pendingAt = time;
      return;
    }
    if (next == 3) {
      if (time - pendingAt > .35) section = -1;
    } else if (next >= 0 && next != section && time - pendingAt > .2) {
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
    if (v.distance < menuR * .3) {
      section = -1;
      pendingAt = 1e12;
      return true;
    }
    if (v.distance < menuR * .52) return true;
    final k = ((atan2(v.dy, v.dx) * 180 / pi + 480) % 360) ~/ 60;
    final name = menus[section][k % 6];
    if (name == 'داخستن') {
      section = -1;
      pendingAt = 1e12;
    } else {
      chosen = name;
      if (name == 'کوژاندنەوە') {
        Navigator.of(context).maybePop();
      } else {
        const MethodChannel('hand/action').invokeMethod<bool>('run', name).then((bool? ok) {
          if (ok != true) chosen = 'نەکرا';
        }).catchError((Object _) {});
      }
      run(name);
    }
    return true;
  }

  static const appsChannel = MethodChannel('hand/apps');
  final player = AudioPlayer();
  List<Map<Object?, Object?>> installed = [];
  List<WheelItem>? wheel;
  String wheelKind = '';
  double turn = WheelLayout.spacing;

  void run(String name) {
    const direct = {
      'کامێرا': 'camera',
      'یوتوب': 'com.google.android.youtube',
      'براوسەر': 'browser',
      'سیتینگ': 'settings',
    };
    const wheels = {
      'یاریەکان': 'games',
      'ئەپەکان': 'apps',
      'گۆرانی': 'music',
      'موزیک': 'music',
    };
    final target = direct[name], kind = wheels[name];
    if (target != null) openApp(target);
    if (kind != null) {
      section = -1;
      pendingAt = 1e12;
      openWheel(kind);
    }
  }

  Future<void> openApp(String what) async {
    try {
      await appsChannel.invokeMethod<bool>('open', what);
    } catch (_) {}
  }

  Future<void> openWheel(String kind) async {
    final prefs = await SharedPreferences.getInstance();
    if (installed.isEmpty) {
      try {
        final list = await appsChannel.invokeListMethod<Object?>('list');
        installed = [for (final a in list ?? []) a as Map<Object?, Object?>];
      } catch (_) {}
    }
    final chosenApps = prefs.getStringList('hand.pick.$kind') ?? [];
    WheelItem app(Map<Object?, Object?> a) => WheelItem(
        a['id'] as String, a['name'] as String,
        icon: a['icon'] as Uint8List?);
    final shown = installed.where((a) {
      if (chosenApps.isNotEmpty) return chosenApps.contains(a['id']);
      if (kind == 'games') return a['game'] == true;
      if (kind == 'music') return a['music'] == true;
      return true;
    });
    final songs = prefs.getStringList('hand.songs') ?? [];
    final items = <WheelItem>[
      const WheelItem('#pick', 'هەڵبژاردن', glyph: Icons.tune),
      if (kind == 'music') ...[
        const WheelItem('#song', 'گۆرانی زیاد بکە', glyph: Icons.library_add),
        const WheelItem('#stop', 'وەستان', glyph: Icons.stop),
        for (final path in songs)
          WheelItem('song:$path', path.split('/').last,
              glyph: Icons.music_note),
      ],
      for (final a in shown) app(a),
    ];
    if (!mounted) return;
    setState(() {
      wheelKind = kind;
      wheel = items;
      turn = WheelLayout.spacing;
    });
  }

  void closeWheel() => setState(() => wheel = null);

  void wheelClick(Offset at) {
    final items = wheel;
    if (items == null) return;
    final i = WheelLayout.hit(at, items.length, turn, screen);
    if (i == null) return;
    if (i < 0) {
      closeWheel();
      return;
    }
    final id = items[i].id;
    if (id == '#pick') {
      chooseApps(wheelKind);
    } else if (id == '#song') {
      addSongs();
    } else if (id == '#stop') {
      player.stop();
    } else if (id.startsWith('song:')) {
      player.play(DeviceFileSource(id.substring(5)));
    } else {
      closeWheel();
      openApp(id);
    }
  }

  Future<void> addSongs() async {
    final picked = await FilePicker.platform
        .pickFiles(type: FileType.audio, allowMultiple: true);
    if (picked == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('hand.songs', <String>{
      ...prefs.getStringList('hand.songs') ?? [],
      for (final path in picked.paths)
        if (path != null) path,
    }.toList());
    await openWheel('music');
  }

  /// The user ticks which apps appear; nothing ticked means automatic.
  Future<void> chooseApps(String kind) async {
    final prefs = await SharedPreferences.getInstance();
    final ticked = (prefs.getStringList('hand.pick.$kind') ?? []).toSet();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF07182A),
      builder: (_) => StatefulBuilder(
        builder: (_, refresh) => ListView(children: [
          for (final a in installed)
            CheckboxListTile(
              value: ticked.contains(a['id']),
              title: Text(a['name'] as String,
                  style: const TextStyle(color: Colors.white)),
              onChanged: (on) => refresh(() {
                final id = a['id'] as String;
                on == true ? ticked.add(id) : ticked.remove(id);
              }),
            ),
        ]),
      ),
    );
    await prefs.setStringList('hand.pick.$kind', ticked.toList());
    await openWheel(kind);
  }

  void fling(ScrollController c, double v) {
    if (wheel != null || !c.hasClients) return;
    c.animateTo(
        (c.offset - v.sign * 320).clamp(0.0, c.position.maxScrollExtent),
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeOutCubic);
  }

  void move(ScrollController c, double d) {
    if (wheel != null) {
      turn += d / 140;
      return;
    }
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
    if (wheel != null) {
      wheelClick(at);
      return;
    }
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
    player.dispose();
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
              child: Text('$status  •  $engine $fps  •  UI $ui',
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
          if (wheel != null)
            Positioned.fill(
                child: AnimatedBuilder(
                    animation: frame,
                    builder: (_, __) => wheel == null
                        ? const SizedBox()
                        : AppWheel(
                            title: {
                                  'games': 'یاری',
                                  'apps': 'ئەپ',
                                  'music': 'گۆرانی'
                                }[wheelKind] ??
                                '',
                            items: wheel!,
                            turn: turn,
                            size: screen,
                            onTurn: (d) => turn += d,
                            onTap: wheelClick))),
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
  final _ControlModeScreenState s;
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
  final _ControlModeScreenState s;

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
  final _ControlModeScreenState s;
  static final cache = <String, TextPainter>{};

  void text(Canvas canvas, String value, Offset at, double size, double f) {
    final alpha = (f * 8).round() * 255 ~/ 8;
    final t = cache.putIfAbsent(
        '$value $size $alpha',
        () => TextPainter(
            text: TextSpan(
                text: value,
                style: TextStyle(
                    color: Colors.white.withAlpha(alpha), fontSize: size)),
            textDirection: TextDirection.rtl)
          ..layout());
    t.paint(canvas, at - Offset(t.width / 2, t.height / 2));
  }

  double ease(double x) {
    final u = 1 - x.clamp(0.0, 1.0);
    return 1 - u * u * u;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (s.drawn < 0) return;
    final left = s.section < 0 ? 1 - ease((s.time - s.closeAt) / .25) : 1.0;
    final c = s.menuCenter, t = s.time;
    final since = t - s.menuAt;
    final open = ease(since / .22) * left;
    final r = s.menuR * (.85 + .15 * open);
    final spin = 3 * (1 - open);
    canvas.drawCircle(
        c, r + 10, Paint()..color = Colors.black.withAlpha((215 * open).round()));
    final line = Paint()..style = PaintingStyle.stroke;
    void ring(double radius, double width, int n, double sweep, double turn,
        Color color) {
      final oval = Rect.fromCircle(center: c, radius: radius);
      final path = Path();
      for (var i = 0; i < n; i++) {
        path.addArc(oval, turn + i * 2 * pi / n, sweep);
      }
      canvas.drawPath(
          path,
          line
            ..strokeWidth = width
            ..color = color);
    }

    ring(r + 5, 3, 72, .025, t * .1 + spin, cyan);
    ring(r * .42, 7, 40, .055, -t * .4 - spin, yellow);
    ring(r * .35, 3, 3, 1.4, t + spin, blue);
    ring(r * .29, 1.5, 6, .6, -t * .7, cyan);
    for (var k = 0; k < 6; k++) {
      final f = ease((since - k * .025) / .2) * left;
      final mid = -pi / 2 + k * pi / 3 - (1 - f) * .5;
      final outer = r * (.8 + .2 * f);
      final path = Path()
        ..arcTo(
            Rect.fromCircle(center: c, radius: outer), mid - .48, .96, true)
        ..arcTo(
            Rect.fromCircle(center: c, radius: r * .52), mid + .46, -.92, false)
        ..close();
      canvas.drawPath(path, Paint()..color = blue.withAlpha((50 * f).round()));
      canvas.drawPath(
          path,
          line
            ..strokeWidth = 1.2
            ..color = cyan.withAlpha((255 * f).round()));
      text(canvas, _ControlModeScreenState.menus[s.drawn][k],
          c + Offset(cos(mid), sin(mid)) * (r * .76), 13, f);
    }
    text(canvas, s.chosen.isEmpty ? _ControlModeScreenState.titles[s.drawn] : s.chosen,
        c, 17, open);
  }

  @override
  bool shouldRepaint(MenuPainter old) => true;
}
