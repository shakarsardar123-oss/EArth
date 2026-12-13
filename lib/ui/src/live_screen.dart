import "dart:async";
import "dart:convert";
import "dart:typed_data";
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/vision/live_detector.dart';
import 'backend.dart';
import 'detect_painter.dart';
import 'chat_screen.dart';
import 'colors.dart';
import 'dark.dart';
import 'live_painter.dart';
import 'scope.dart';
import 'strings.dart';
import 'widgets.dart';

class LiveScreen extends StatefulWidget {
  const LiveScreen({super.key});

  @override
  State<LiveScreen> createState() => _LiveScreenState();
}

class _LiveScreenState extends State<LiveScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _frame =
      AnimationController(vsync: this, duration: const Duration(seconds: 1))..repeat();
  LivePainter? _painter;
  TexoBackend? _backend;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_painter == null) {
      final TexoBackend backend = UiScope.of(context).backend;
      _backend = backend;
      _painter = LivePainter(backend.liveSource, repaint: _frame);
      backend.liveSource.active.value = true;
      backend.liveSource.active.addListener(_onActive);
      backend.startLive();
    }
  }

  int _shotLeft = 0;
  bool _flash = false;

  Future<void> _screenShot(TexoBackend backend) async {
    if (_shotLeft > 0) return;
    _shotLeft = 1;
    Uint8List? bytes;
    String error = 'نەمتوانی وێنەی شاشە بگرم.';
    try {
      bytes = await const MethodChannel('com.texo.texo/screenshot').invokeMethod<Uint8List>('take');
    } on PlatformException catch (e) {
      if (e.code == 'NO_SERVICE') error = 'سەرەتا Accessibility ـی TEXO هەڵ بکە.';
    } catch (_) {}
    if (!mounted) return;
    setState(() => _shotLeft = 0);
    final Uint8List? shot = bytes;
    if (shot == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    HapticFeedback.mediumImpact();
    setState(() => _flash = true);
    await Future<void>.delayed(const Duration(milliseconds: 160));
    if (!mounted) return;
    setState(() => _flash = false);
    await Future<void>.delayed(const Duration(milliseconds: 220));
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext _) => _ShotSheet(shot: shot, backend: backend),
    );
  }

  void _onActive() {
    final TexoBackend? b = _backend;
    if (b != null && !b.liveSource.active.value && mounted) {
      Navigator.of(context).maybePop();
    }
  }

  @override
  void dispose() {
    _backend?.liveSource.active.removeListener(_onActive);
    _backend?.setCamera(false);
    _backend?.stopLive();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final UiScope scope = UiScope.of(context);
    final UiStrings s = scope.s;
    final LiveVoiceSource src = scope.backend.liveSource;
    final double top = MediaQuery.of(context).padding.top;
    return UiUnfilter(
        child: Scaffold(
      backgroundColor: UiColors.liveTop,
      body: UiBackground(
        kind: 2,
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(painter: _painter),
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: scope.backend.cameraActive,
              builder: (BuildContext c, bool on, Widget? _) {
                if (!on) return const SizedBox.shrink();
                final Widget? view = scope.backend.buildCameraPreview();
                if (view == null) return const SizedBox.shrink();
                final Object ob = scope.backend;
                final TexoCameraExtras? ex = ob is TexoCameraExtras ? ob : null;
                return Positioned.fill(
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      ClipRect(child: view),
                      // Front camera "flash": a bright screen light.
                      if (ex != null)
                        AnimatedBuilder(
                          animation: Listenable.merge(<Listenable>[ex.torchOn, ex.cameraIsFront]),
                          builder: (BuildContext c2, Widget? _) {
                            final bool light = ex.torchOn.value && ex.cameraIsFront.value;
                            return IgnorePointer(
                              child: ColoredBox(
                                color: light ? const Color(0xB3FFFFFF) : const Color(0x00FFFFFF),
                              ),
                            );
                          },
                        ),
                      ValueListenableBuilder<DetectResult?>(
                        valueListenable: LiveDetector.result,
                        builder: (BuildContext c3, DetectResult? r, Widget? _) {
                          return IgnorePointer(
                            child: AnimatedOpacity(
                              opacity: r == null ? 0.0 : 1.0,
                              duration: const Duration(milliseconds: 350),
                              child: CustomPaint(
                                painter: DetectPainter(r, ex != null && ex.cameraIsFront.value),
                                size: Size.infinite,
                              ),
                            ),
                          );
                        },
                      ),
                      // A soft shade at the bottom keeps the buttons readable.
                      const Align(
                        alignment: Alignment.bottomCenter,
                        child: SizedBox(
                          height: 260,
                          width: double.infinity,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: <Color>[Color(0x00000000), Color(0x99000000)],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            SafeArea(
              child: Column(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        GlassCircle(
                          icon: Icons.arrow_back_ios_new,
                          label: s.t('back'),
                          size: 44,
                          onTap: () => Navigator.of(context).pop(),
                        ),
                        Expanded(
                          child: Column(
                            children: <Widget>[
                              Text(
                                s.t('brand'),
                                style: const TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w500,
                                  color: UiColors.liveInk,
                                ),
                              ),
                              ValueListenableBuilder<LiveMode>(
                                valueListenable: src.mode,
                                builder: (BuildContext c, LiveMode m, Widget? _) {
                                  final String key = m == LiveMode.thinking
                                      ? 'thinking'
                                      : (m == LiveMode.speaking ? 'speaking' : 'listening');
                                  return Text(
                                    s.t(key),
                                    style: const TextStyle(
                                      fontSize: 15,
                                      height: 1.6,
                                      color: UiColors.liveSoft,
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                        // Same width as the back button, so the title stays centred.
                        SizedBox(width: 44, height: 44, child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: _LiveTimer(startMs: () { final Object ob = scope.backend; return ob is TexoStreamExtras ? ob.liveStartMs : 0; })))),
                      ],
                    ),
                  ),
                  const Spacer(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(30, 0, 30, 24),
                    child: ValueListenableBuilder<String>(
                      valueListenable: src.caption,
                      builder: (BuildContext c, String text, Widget? _) => Text(
                        text.isEmpty ? s.t('hint') : text,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 15, height: 1.8, color: UiColors.liveSoft),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 36),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        GlassCircle(
                          icon: Icons.chat_bubble_outline,
                          label: s.t('chatTitle'),
                          onTap: () => Navigator.of(context).pushReplacement(
                            MaterialPageRoute<void>(builder: (BuildContext _) => const ChatScreen()),
                          ),
                        ),
                        const SizedBox(width: 18),
                        ValueListenableBuilder<bool>(
                          valueListenable: scope.backend.cameraActive,
                          builder: (BuildContext c, bool on, Widget? _) => GlassCircle(
                            icon: on ? Icons.videocam : Icons.videocam_off_outlined,
                            label: s.t('camera'),
                            active: on,
                            onTap: () => scope.backend.setCamera(!on),
                          ),
                        ),
                        const SizedBox(width: 18),
                        Semantics(
                          button: true,
                          label: s.t('mic'),
                          child: GestureDetector(
                            onTap: () => scope.backend.toggleMic(),
                            child: Container(
                              width: 74,
                              height: 74,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: <Color>[Color(0xFF8B5CF6), Color(0xFF6D28D9)],
                                ),
                                boxShadow: <BoxShadow>[
                                  BoxShadow(color: Color(0x388B5CF6), spreadRadius: 7),
                                  BoxShadow(
                                    color: Color(0x8C8B5CF6),
                                    blurRadius: 34,
                                    offset: Offset(0, 10),
                                  ),
                                ],
                              ),
                              child: const Icon(Icons.mic, size: 30, color: Colors.white),
                            ),
                          ),
                        ),
                        const SizedBox(width: 18),
                        GlassCircle(
                          icon: Icons.close,
                          label: s.t('close'),
                          onTap: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _flash ? 1 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: const ColoredBox(color: Colors.white),
                ),
              ),
            ),
            PositionedDirectional(
              top: top + 72,
              start: 20,
              child: Column(
                children: <Widget>[
                  GlassCircle(
                    icon: Icons.screenshot_outlined,
                    label: 'وێنەی شاشە',
                    size: 44,
                    active: _shotLeft > 0,
                    onTap: () => _screenShot(scope.backend),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'شاشە',
                    style: const TextStyle(fontSize: 12, color: UiColors.liveSoft),
                  ),
                ],
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: scope.backend.cameraActive,
              builder: (BuildContext c, bool on, Widget? _) {
                if (!on) return const SizedBox.shrink();
                final Object ob = scope.backend;
                final TexoCameraExtras? ex = ob is TexoCameraExtras ? ob : null;
                return PositionedDirectional(
                  top: top + 72,
                  end: 20,
                  child: Column(
                    children: <Widget>[
                      GlassCircle(
                        icon: Icons.cameraswitch_outlined,
                        label: s.t('cameraFlip'),
                        size: 40,
                        onTap: () => scope.backend.switchCamera(),
                      ),
                      if (ex != null) ...<Widget>[
                        const SizedBox(height: 12),
                        ValueListenableBuilder<bool>(
                          valueListenable: ex.torchOn,
                          builder: (BuildContext c2, bool lit, Widget? _) => GlassCircle(
                            icon: lit ? Icons.flash_on : Icons.flash_off,
                            label: s.t('flash'),
                            size: 40,
                            active: lit,
                            onTap: () => ex.toggleTorch(),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    ));
  }
}
class _ShotSheet extends StatefulWidget {
  const _ShotSheet({required this.shot, required this.backend});
  final Uint8List shot;
  final TexoBackend backend;
  @override
  State<_ShotSheet> createState() => _ShotSheetState();
}

class _ShotSheetState extends State<_ShotSheet> {
  final TextEditingController _q = TextEditingController();
  String _answer = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (mounted) _ask();
    });
  }

  Future<void> _ask() async {
    if (_busy) return;
    final String q = _q.text.trim().isEmpty ? 'چی لەم شاشەیەدا نووسراوە و چی دەبینیت؟' : _q.text.trim();
    setState(() => _busy = true);
    String a;
    try {
      a = await widget.backend.askVision(
          base64Encode(widget.shot), 'ئەمە وێنەی شاشەی مۆبایلەکەمە. $q بە کورتی بە سۆرانی وەڵام بدەرەوە.');
    } catch (e) {
      a = 'هەڵە: $e';
    }
    if (!mounted) return;
    setState(() {
      _answer = a;
      _busy = false;
    });
    if (!a.startsWith('هەڵە')) widget.backend.speak(a).catchError((Object _) {});
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      decoration: const BoxDecoration(
        color: Color(0xF2171A2B),
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Image.memory(widget.shot, height: 180),
            ),
            const SizedBox(height: 12),
            if (_answer.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(_answer, style: const TextStyle(fontSize: 15, height: 1.8, color: Colors.white)),
              ),
            TextField(
              controller: _q,
              onSubmitted: (String _) => _ask(),
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: 'پرسیارێک لەسەر شاشەکە بکە',
                hintStyle: const TextStyle(color: Colors.white54),
                filled: true,
                fillColor: Colors.white10,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                suffixIcon: _busy
                    ? const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(strokeWidth: 2))
                    : IconButton(icon: const Icon(Icons.arrow_upward, color: Colors.white), onPressed: _ask),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LiveTimer extends StatefulWidget {
  const _LiveTimer({required this.startMs});
  final int Function() startMs;
  @override
  State<_LiveTimer> createState() => _LiveTimerState();
}

class _LiveTimerState extends State<_LiveTimer> {
  Timer? _t;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (Timer _) {
      if (mounted) setState(() {});
    });
  }
  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }
  String _two(int v) => v.toString().padLeft(2, "0");
  @override
  Widget build(BuildContext context) {
    final int start = widget.startMs();
    if (start <= 0) return const SizedBox.shrink();
    int sec = (DateTime.now().millisecondsSinceEpoch - start) ~/ 1000;
    if (sec < 0) sec = 0;
    final int h = sec ~/ 3600;
    final int m = (sec % 3600) ~/ 60;
    final int sc = sec % 60;
    final String txt = h > 0 ? "$h:${_two(m)}:${_two(sc)}" : "${_two(m)}:${_two(sc)}";
    return Text(txt, style: const TextStyle(fontSize: 13, color: UiColors.liveSoft));
  }
}
