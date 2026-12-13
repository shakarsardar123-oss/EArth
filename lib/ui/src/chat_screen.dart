import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'backend.dart';
import 'colors.dart';
import 'history_screen.dart';
import 'live_screen.dart';
import 'scope.dart';
import 'strings.dart';
import 'widgets.dart';

class _Msg {
  _Msg(this.isUser, this.text, {this.fresh = false, this.files = const <String>[], this.timing = ''});

  final bool isUser;
  final String text;
  final bool fresh;
  final List<String> files;
  final String timing;
}

class _AttachOpt {
  const _AttachOpt(this.kind, this.icon, this.color, this.ku, this.en);

  final String kind;
  final IconData icon;
  final Color color;
  final String ku;
  final String en;
}

const List<_AttachOpt> _attachOpts = <_AttachOpt>[
  _AttachOpt('image', Icons.image_outlined, Color(0xFF3B82F6), 'وێنە', 'Photo'),
  _AttachOpt('camera', Icons.photo_camera_outlined, Color(0xFFEC4899), 'کامێرا', 'Camera'),
  _AttachOpt('video', Icons.movie_outlined, Color(0xFFEF4444), 'ڤیدیۆ', 'Video'),
  _AttachOpt('pdf', Icons.picture_as_pdf_outlined, Color(0xFFF97316), 'PDF', 'PDF'),
  _AttachOpt('audio', Icons.audiotrack_outlined, Color(0xFF8B5CF6), 'دەنگ', 'Audio'),
  _AttachOpt('file', Icons.insert_drive_file_outlined, Color(0xFF14B8A6), 'فایل', 'File'),
];

IconData _fileIcon(String mime) {
  if (mime.startsWith('audio/')) return Icons.audiotrack_outlined;
  if (mime.startsWith('image/')) return Icons.image_outlined;
  if (mime.startsWith('video/')) return Icons.movie_outlined;
  if (mime == 'application/pdf') return Icons.picture_as_pdf_outlined;
  return Icons.insert_drive_file_outlined;
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, this.conversationId, this.initialPrompt, this.startWithAttach = false});

  final String? conversationId;
  final String? initialPrompt;
  final bool startWithAttach;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _ctl = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final List<_Msg> _msgs = <_Msg>[];
  final List<UiAttachment> _pending = <UiAttachment>[];
  bool _thinking = false;
  bool _readOn = true;
  final ValueNotifier<int> _elapsedMs = ValueNotifier<int>(0);
  Timer? _tick;
  bool _started = false;
  int _reqId = 0;
  int _lastSubmitMs = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _init(UiScope.of(context).backend);
    }
  }

  Future<void> _init(TexoBackend backend) async {
    final String? id = widget.conversationId;
    backend.beginChat(id);
    backend.toggles().then<void>((Map<String, bool> t) {
      if (mounted) setState(() => _readOn = t['read'] ?? true);
    }).catchError((Object _) {});
    if (id != null) {
      final List<UiMessage> list = await backend.messages(id);
      if (!mounted) return;
      setState(() {
        for (final UiMessage m in list) {
          _msgs.add(_Msg(m.isUser, m.text));
        }
      });
      _toBottom();
    }
    if (widget.startWithAttach) {
      WidgetsBinding.instance.addPostFrameCallback((Duration _) {
        if (mounted) _pick(backend);
      });
    }
    final String? prompt = widget.initialPrompt;
    if (prompt != null && prompt.isNotEmpty) {
      await _send(backend, prompt);
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    _elapsedMs.dispose();
    _ctl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toBottom() {
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send(
    TexoBackend backend,
    String text, {
    List<UiAttachment> attachments = const <UiAttachment>[],
  }) async {
    setState(() {
      _msgs.add(_Msg(true, text, files: attachments.map((UiAttachment a) => a.name).toList()));
      _thinking = true;
    });
    final int myReq = ++_reqId;
    final Stopwatch sw = Stopwatch()..start();
    _tick?.cancel();
    _elapsedMs.value = 0;
    _tick = Timer.periodic(const Duration(milliseconds: 200), (Timer _) {
      _elapsedMs.value = sw.elapsedMilliseconds;
    });
    int firstMs = -1;
    String timingText() {
      String f(int ms) => (ms / 1000).toStringAsFixed(1);
      return firstMs >= 0
          ? 'یەکەم وشە ${f(firstMs)} چرکە · تەواو ${f(sw.elapsedMilliseconds)} چرکە'
          : 'تەواو ${f(sw.elapsedMilliseconds)} چرکە';
    }
    _toBottom();
    String reply;
    int liveIdx = -1;
    bool wantSpeak = true;
    final List<String> speakQ = <String>[];
    bool pumping = false;

    Future<void> pump() async {
      if (pumping) return;
      pumping = true;
      while (speakQ.isNotEmpty && mounted && myReq == _reqId) {
        try {
          if (!_readOn) {
            speakQ.clear();
            break;
          }
          final String spk = speakQ.removeAt(0);
          for (final String nxt in speakQ.take(2)) {
            try {
              (backend as TexoStreamExtras).prefetchSpeech(nxt);
            } catch (_) {}
          }
          await backend.speak(spk);
        } catch (_) {}
      }
      pumping = false;
    }

    try {
      if (backend is TexoStreamExtras) {
        try {
          wantSpeak = (await backend.toggles())['read'] ?? true;
        } catch (_) {}
        reply = await (backend as TexoStreamExtras).askStreaming(
          text,
          conversationId: widget.conversationId,
          attachments: attachments,
          onPartial: (String soFar) {
            if (!mounted || myReq != _reqId) return;
            if (firstMs < 0) firstMs = sw.elapsedMilliseconds;
            setState(() {
              if (liveIdx < 0) {
                _msgs.add(_Msg(false, soFar));
                liveIdx = _msgs.length - 1;
                _thinking = false;
              } else {
                _msgs[liveIdx] = _Msg(false, soFar);
              }
            });
            _toBottom();
          },
          onSentence: (String sentence) {
            if (!wantSpeak || sentence.trim().isEmpty) return;
            try {
              (backend as TexoStreamExtras).prefetchSpeech(sentence);
            } catch (_) {}
            speakQ.add(sentence);
            pump();
          },
        );
      } else {
        reply = await backend.ask(
          text,
          conversationId: widget.conversationId,
          attachments: attachments,
        );
      }
    } catch (e) {
      reply = '$e';
    }
    // Cancelled with the stop button (or a newer request started): drop the answer.
    if (!mounted || myReq != _reqId) return;
    setState(() {
      if (liveIdx >= 0) {
        _msgs[liveIdx] = _Msg(false, reply, timing: timingText());
      } else {
        _msgs.add(_Msg(false, reply, fresh: true, timing: timingText()));
      }
      _thinking = false;
    });
    _toBottom();
    // Nothing was streamed (phone task or error): read the whole answer now.
    if (liveIdx < 0) {
      backend.toggles().then<void>((Map<String, bool> t) {
        if ((t['read'] ?? true) && !reply.startsWith('ببورە') && !reply.startsWith('نەمتوانی') && mounted && myReq == _reqId) {
          backend.speak(reply);
        }
      }).catchError((Object _) {});
    }
  }

  /// Stop button: forget the running request (its answer is ignored).
  void _cancel(TexoBackend backend) {
    if (!_thinking) return;
    ++_reqId;
    try {
      (backend as TexoStreamExtras).cancelCurrent();
    } catch (_) {}
    setState(() => _thinking = false);
  }

  void _submit(TexoBackend backend) {
    final String text = _ctl.text.trim();
    if ((text.isEmpty && _pending.isEmpty) || _thinking) return;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _lastSubmitMs < 400) return; // double tap
    _lastSubmitMs = nowMs;
    final UiStrings s = UiScope.of(context).s;
    final List<UiAttachment> files = List<UiAttachment>.of(_pending);
    _ctl.clear();
    setState(_pending.clear);
    _send(backend, text.isEmpty ? s.t('attachPrompt') : text, attachments: files);
  }

  Future<String?> _attachSheet(UiStrings s) {
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext ctx) {
        final double w = (MediaQuery.of(ctx).size.width - 40) / 3;
        return Container(
          padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + MediaQuery.of(ctx).padding.bottom),
          decoration: const BoxDecoration(
            color: UiColors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: UiColors.inkFaint,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                runSpacing: 20,
                children: <Widget>[
                  for (final _AttachOpt o in _attachOpts)
                    SizedBox(
                      width: w,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => Navigator.of(ctx).pop(o.kind),
                        child: Column(
                          children: <Widget>[
                            Container(
                              width: 60,
                              height: 60,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: o.color.withAlpha(36),
                              ),
                              child: Icon(o.icon, size: 28, color: o.color),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              s.isKu ? o.ku : o.en,
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _pick(TexoBackend backend) async {
    final UiStrings s = UiScope.of(context).s;
    final String? kind = await _attachSheet(s);
    if (kind == null || !mounted) return;
    try {
      final UiAttachment? a =
          backend is TexoPickExtras ? await (backend as TexoPickExtras).pickKind(kind) : await backend.pickAttachment();
      if (a == null || !mounted) return;
      setState(() => _pending.add(a));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Widget _pendingRow(UiStrings s) {
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: <Widget>[
          for (final UiAttachment a in _pending)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: Container(
                padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
                decoration: BoxDecoration(
                  color: UiColors.white,
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: UiColors.cardShadow,
                ),
                child: Row(
                  children: <Widget>[
                    Icon(_fileIcon(a.mime), size: 18, color: UiColors.violetText),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 140),
                      child: Text(
                        a.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: UiColors.ink),
                      ),
                    ),
                    UiIconButton(
                      icon: Icons.close,
                      label: s.t('attachRemove'),
                      size: 16,
                      color: UiColors.inkSoft,
                      onTap: () => setState(() => _pending.remove(a)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _userBubble(String text, List<String> files) {
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: PopIn(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 292),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: const BoxDecoration(
            color: UiColors.skyBubble,
            borderRadius: BorderRadiusDirectional.only(
              topStart: Radius.circular(22),
              topEnd: Radius.circular(22),
              bottomStart: Radius.circular(22),
              bottomEnd: Radius.circular(6),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final String f in files)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Icon(Icons.attach_file, size: 16, color: UiColors.skyInk),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          f,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, color: UiColors.skyInk),
                        ),
                      ),
                    ],
                  ),
                ),
              Text(
                text,
                style: const TextStyle(fontSize: 16, height: 1.7, color: UiColors.skyInk),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _aiBlock(TexoBackend backend, UiStrings s, _Msg m) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 326),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const TexoLogo(size: 28, radius: 8, shadow: false),
            const SizedBox(height: 8),
            RevealText(
              m.text,
              animate: m.fresh,
              style: const TextStyle(fontSize: 16, height: 1.85, color: UiColors.ink),
            ),
            if (m.timing.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(m.timing, style: const TextStyle(fontSize: 11, color: UiColors.inkFaint)),
              ),
            Row(
              children: <Widget>[
                _action(Icons.copy, s.t('copy'), () => Clipboard.setData(ClipboardData(text: m.text))),
                _action(Icons.volume_up_outlined, s.t('read'), () => backend.speak(m.text)),
                _action(Icons.refresh, s.t('retry'), () => _retry(backend, m)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _retry(TexoBackend backend, _Msg m) {
    if (_thinking) return;
    final int i = _msgs.indexOf(m);
    for (int j = i - 1; j >= 0; j--) {
      if (_msgs[j].isUser) {
        _send(backend, _msgs[j].text);
        return;
      }
    }
  }

  Widget _action(IconData icon, String label, VoidCallback onTap) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 40,
          child: Icon(icon, size: 19, color: UiColors.inkSoft),
        ),
      ),
    );
  }

  Widget _readSwitch(TexoBackend backend, UiStrings s) {
    final String state = _readOn ? 'ON' : 'OFF';
    final Color fg = _readOn ? Colors.white : UiColors.inkSoft;
    return GestureDetector(
      onTap: () {
        final bool v = !_readOn;
        setState(() => _readOn = v);
        backend.setToggle('read', v);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: _readOn ? UiColors.violet : UiColors.white,
          borderRadius: BorderRadius.circular(22),
          boxShadow: UiColors.cardShadow,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(_readOn ? Icons.volume_up_rounded : Icons.volume_off_rounded, size: 18, color: fg),
            const SizedBox(width: 8),
            Text(
              s.isKu ? 'وەڵامەکان بە دەنگ: $state' : 'Speak replies: $state',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: fg),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final UiScope scope = UiScope.of(context);
    final UiStrings s = scope.s;
    final TexoBackend backend = scope.backend;
    final int extra = _thinking ? 1 : 0;
    return Scaffold(
      body: UiBackground(
        kind: 1,
        child: SafeArea(
          child: Column(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Row(
                  children: <Widget>[
                    UiIconButton(
                      icon: Icons.arrow_back_ios_new,
                      label: s.t('back'),
                      size: 22,
                      onTap: () => Navigator.of(context).pop(),
                    ),
                    Expanded(
                      child: Text(
                        s.t('chatTitle'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                      ),
                    ),
                    UiIconButton(
                      icon: Icons.history,
                      label: s.t('historyTitle'),
                      size: 24,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (BuildContext _) => const HistoryScreen()),
                      ),
                    ),
                  ],
                ),
              ),
              _readSwitch(backend, s),
              Expanded(
                child: ListView.separated(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  itemCount: _msgs.length + extra,
                  separatorBuilder: (BuildContext c, int i) => const SizedBox(height: 18),
                  itemBuilder: (BuildContext c, int i) {
                    if (i >= _msgs.length) {
                      return PopIn(
                        child: Row(
                          children: <Widget>[
                            const ThinkingRing(),
                            const SizedBox(width: 12),
                            ValueListenableBuilder<int>(
                              valueListenable: _elapsedMs,
                              builder: (BuildContext _, int ms, Widget? __) => Text(
                                '${(ms / 1000).toStringAsFixed(1)} چرکە',
                                style: const TextStyle(fontSize: 13, color: UiColors.inkFaint),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Builder(builder: (BuildContext bc) {
                              const TextStyle st =
                                  TextStyle(fontSize: 15, color: UiColors.violetText);
                              final Object b = backend;
                              if (b is TexoStatusExtras) {
                                return ValueListenableBuilder<String>(
                                  valueListenable: b.status,
                                  builder: (BuildContext _, String v, Widget? __) =>
                                      Text(v.isEmpty ? s.t('working') : v, style: st),
                                );
                              }
                              return Text(s.t('working'), style: st);
                            }),
                          ],
                        ),
                      );
                    }
                    final _Msg m = _msgs[i];
                    return m.isUser ? _userBubble(m.text, m.files) : _aiBlock(backend, s, m);
                  },
                ),
              ),
              if (_pending.isNotEmpty) _pendingRow(s),
              Container(
                constraints: const BoxConstraints(minHeight: 64),
                margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: UiColors.white,
                  borderRadius: BorderRadius.circular(32),
                  boxShadow: const <BoxShadow>[
                    BoxShadow(color: Color(0x261E5096), blurRadius: 28, offset: Offset(0, 8)),
                  ],
                ),
                child: Row(
                  children: <Widget>[
                    UiIconButton(
                      icon: Icons.add,
                      label: s.t('attach'),
                      size: 26,
                      onTap: () => _pick(backend),
                    ),
                    Expanded(
                      child: TextField(
                        controller: _ctl,
                        onSubmitted: (String _) => _submit(backend),
                        textInputAction: TextInputAction.send,
                        keyboardType: TextInputType.multiline,
                        minLines: 1,
                        maxLines: 5,
                        style: const TextStyle(fontSize: 17, height: 1.5, color: UiColors.ink),
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(vertical: 12),
                          border: InputBorder.none,
                          hintText: s.t('ask'),
                          hintStyle: const TextStyle(color: UiColors.inkFaint),
                        ),
                      ),
                    ),
                    UiIconButton(
                      icon: _thinking ? Icons.stop_rounded : Icons.arrow_upward,
                      label: _thinking ? (s.isKu ? 'وەستان' : 'Stop') : s.t('send'),
                      size: 20,
                      // Stop = soft white button with a softened black square.
                      color: _thinking ? const Color(0xFF3A3C48) : Colors.white,
                      background: _thinking ? const Color(0xFFEFF0F5) : UiColors.violet,
                      onTap: _thinking ? () => _cancel(backend) : () => _submit(backend),
                    ),
                    const SizedBox(width: 6),
                    GestureDetector(
                      onTap: () => Navigator.of(context).pushReplacement(
                        MaterialPageRoute<void>(builder: (BuildContext _) => const LiveScreen()),
                      ),
                      child: Semantics(
                        button: true,
                        label: s.t('live'),
                        child: Container(
                          width: 48,
                          height: 48,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: UiColors.pill,
                          ),
                          child: const Icon(Icons.graphic_eq, size: 22, color: UiColors.pillInk),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
