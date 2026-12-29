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
import '../../features/control_mode/select_screen.dart';
import 'reactor.dart';
import 'scope.dart';
import 'strings.dart';
import 'widgets.dart';
import '../../features/control_mode/control_mode_screen.dart' show ControlModeScreen;

class LiveScreen extends StatefulWidget {
  const LiveScreen({super.key, this.startWithCamera = false});

  final bool startWithCamera;

  /// True while a Live screen is on the navigator.
  static bool isOpen = false;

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
      if (widget.startWithCamera) {
        WidgetsBinding.instance.addPostFrameCallback((Duration _) {
          if (mounted) backend.setCamera(true);
        });
      }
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
  void initState() {
    super.initState();
    LiveScreen.isOpen = true;
  }

  @override
  void dispose() {
    LiveScreen.isOpen = false;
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
            Center(
              child: ValueListenableBuilder<LiveMode>(
                valueListenable: src.mode,
                builder: (BuildContext c, LiveMode m, Widget? _) => TexoReactor(
                  size: MediaQuery.of(c).size.width - 72,
                  title: 'TEXO',
                  subtitle: m == LiveMode.thinking
                      ? 'بیر دەکەمەوە'
                      : (m == LiveMode.speaking ? 'قسە دەکەم' : 'گوێ دەگرم'),
                ),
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
                              const Text(
                                'TEXO // LIVE',
                                textDirection: TextDirection.ltr,
                                style: TextStyle(
                                  fontSize: 17,
                                  letterSpacing: 4,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF22D3EE),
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
                  ValueListenableBuilder<bool>(
                    valueListenable: scope.backend.cameraActive,
                    builder: (BuildContext c, bool on, Widget? _) {
                      if (on) return const SizedBox.shrink();
                      Widget line(String name, String value) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              textDirection: TextDirection.rtl,
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: <Widget>[
                                Text(name, style: const TextStyle(fontSize: 12, color: UiColors.liveSoft)),
                                Text(value, style: const TextStyle(fontSize: 12, color: Color(0xFF22D3EE))),
                              ],
                            ),
                          );
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                        child: HudPanel(
                          child: Column(
                            children: <Widget>[
                              ValueListenableBuilder<LiveMode>(
                                valueListenable: src.mode,
                                builder: (BuildContext c2, LiveMode m, Widget? _) => line(
                                    'دۆخ',
                                    m == LiveMode.thinking
                                        ? 'بیرکردنەوە'
                                        : (m == LiveMode.speaking ? 'قسەکردن' : 'گوێگرتن')),
                              ),
                              line('کامێرا', 'داخراو'),
                              line('زمان', s.isKu ? 'کوردی' : 'ئینگلیزی'),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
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
                          color: const Color(0xFF7AA7FF),
                          label: s.t('chatTitle'),
                          onTap: () => Navigator.of(context).pushReplacement(
                            MaterialPageRoute<void>(builder: (BuildContext _) => const ChatScreen()),
                          ),
                        ),
                        const SizedBox(width: 14),
                        ValueListenableBuilder<bool>(
                          valueListenable: scope.backend.cameraActive,
                          builder: (BuildContext c, bool on, Widget? _) => GlassCircle(
                            icon: on ? Icons.videocam : Icons.videocam_off_outlined,
                            label: s.t('camera'),
                            color: const Color(0xFF34D399),
                            active: on,
                            onTap: () => scope.backend.setCamera(!on),
                          ),
                        ),
                        const SizedBox(width: 14),
                        GlassCircle(
                          icon: Icons.mic_none_rounded,
                          label: s.t('mic'),
                          size: 76,
                          active: true,
                          onTap: () => scope.backend.toggleMic(),
                        ),
                        const SizedBox(width: 14),
                        GlassCircle(
                          icon: Icons.close,
                          color: const Color(0xFFFF6B6B),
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
                    'خوێندنەوەی شاشە',
                    style: const TextStyle(fontSize: 12, color: UiColors.liveSoft),
                  ),
                  if (scope.backend is TexoLangExtras) ...<Widget>[
                    const SizedBox(height: 10),
                    _LanguageRow(extras: scope.backend as TexoLangExtras),
                  ],
                  const SizedBox(height: 14),
                  GlassCircle(
                    icon: Icons.back_hand_outlined,
                    label: 'دۆخی کۆنتڕۆڵ',
                    size: 44,
                    onTap: () {
                      if (scope.backend.cameraActive.value) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('سەرەتا کامێرای Live دابخە')),
                        );
                        return;
                      }
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => const ControlModeScreen()),
                      );
                    },
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'کۆنتڕۆڵ',
                    style: TextStyle(fontSize: 12, color: UiColors.liveSoft),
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
                        color: const Color(0xFF34D399),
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
                            color: const Color(0xFFF5B942),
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
            TextButton.icon(
              icon: const Icon(Icons.crop_free_rounded),
              label: const Text('دیاریکردن'),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (BuildContext _) => SelectScreen(shot: widget.shot, backend: widget.backend))),
            ),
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

/// Four buttons: which language you are speaking.
class _LanguageRow extends StatefulWidget {
  const _LanguageRow({required this.extras});

  final TexoLangExtras extras;

  @override
  State<_LanguageRow> createState() => _LanguageRowState();
}

class _LanguageRowState extends State<_LanguageRow> {
  static const Map<String, String> _names = <String, String>{
    'ckb': 'کوردی',
    'ar': 'عربي',
    'fa-IR': 'فارسی',
    'en-US': 'English',
  };
  String _current = 'ckb';

  @override
  void initState() {
    super.initState();
    widget.extras.liveLanguage().then((String v) {
      if (mounted) setState(() => _current = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      alignment: WrapAlignment.center,
      children: <Widget>[
        for (final MapEntry<String, String> e in _names.entries)
          GestureDetector(
            onTap: () {
              setState(() => _current = e.key);
              widget.extras.setLiveLanguage(e.key);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: _current == e.key ? const Color(0x4D22D3EE) : const Color(0x99081826),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0x8022D3EE)),
              ),
              child: Text(e.value, style: const TextStyle(fontSize: 12, color: Color(0xFFE6F7FF))),
            ),
          ),
      ],
    );
  }
}
