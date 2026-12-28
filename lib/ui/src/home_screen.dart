import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../presentation/screens/tv_pair_screen.dart';
import 'backend.dart';
import 'chat_screen.dart';
import 'colors.dart';
import 'history_screen.dart';
import 'dark.dart';
import 'live_screen.dart';
import 'permissions_flow.dart';
import 'reactor.dart';
import 'scope.dart';
import 'settings_screen.dart';
import 'strings.dart';
import 'widgets.dart';

void _push(BuildContext context, Widget page) {
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (BuildContext _) => page));
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  /// The app opens straight into Live, once per launch.
  static bool _openedLive = false;
  /// A new opening line every time the home screen is created.
  final int _greetSeed = math.Random().nextInt(1000);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeOnboard());
  }

  /// First start: ask for every permission, one screen at a time.
  Future<void> _maybeOnboard() async {
    if (!mounted) return;
    final Object backend = UiScope.of(context).backend;
    if (backend is! TexoPermissionsExtras) {
      _openLiveOnce();
      return;
    }
    bool needs = false;
    try {
      needs = await backend.needsOnboarding();
    } catch (_) {}
    if (!mounted) return;
    if (!needs) {
      _openLiveOnce();
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (BuildContext _) => PermissionsFlowScreen(extras: backend),
      ),
    );
    if (mounted) _openLiveOnce();
  }

  void _openLiveOnce() {
    if (_openedLive || !mounted) return;
    _openedLive = true;
  }

  Widget _readout(String label, String value, double fill) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        children: <Widget>[
          Row(
            textDirection: TextDirection.rtl,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Text(label, style: const TextStyle(fontSize: 10, letterSpacing: 1.5, color: UiColors.inkFaint)),
              Text(value, style: const TextStyle(fontSize: 11, color: Color(0xFF22D3EE))),
            ],
          ),
          const SizedBox(height: 5),
          LinearProgressIndicator(
            value: fill,
            minHeight: 3,
            color: const Color(0xFF22D3EE),
            backgroundColor: const Color(0x2E22D3EE),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final UiScope scope = UiScope.of(context);
    final UiStrings s = scope.s;
    return Scaffold(
      drawer: const TexoDrawer(),
      body: UiBackground(
        kind: 0,
        child: SafeArea(
          child: Column(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                child: Row(
                  children: <Widget>[
                    Builder(
                      builder: (BuildContext c) => UiIconButton(
                        icon: Icons.menu,
                        label: s.t('menu'),
                        size: 24,
                        onTap: () => Scaffold.of(c).openDrawer(),
                      ),
                    ),
                    const Spacer(),
                    const Text(
                      'TEXO // LIVE',
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        fontSize: 13,
                        letterSpacing: 3,
                        fontWeight: FontWeight.w700,
                        color: UiColors.violetText,
                      ),
                    ),
                    const Spacer(),
                    UiIconButton(
                      icon: Icons.settings_outlined,
                      label: s.t('settings'),
                      size: 24,
                      onTap: () => _push(context, const SettingsScreen()),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: Text(
                  s.greetingAt(_greetSeed),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  style: const TextStyle(fontSize: 15, height: 1.6, color: UiColors.inkSoft),
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (BuildContext c, BoxConstraints box) {
                    final double size = math.max(150, math.min(box.maxWidth - 36, box.maxHeight - 8));
                    return Center(
                      child: PopIn(
                        child: Semantics(
                          button: true,
                          label: s.t('live'),
                          child: GestureDetector(
                            onTap: () => _push(context, const LiveScreen()),
                            child: TexoReactor(size: size, title: 'TEXO', subtitle: s.isKu ? 'ئامادەم' : 'Ready'),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: HudPanel(
                        child: Column(
                          children: <Widget>[FutureBuilder<List<InternetAddress>>(
                              future: InternetAddress.lookup('google.com'),
                              builder: (BuildContext c, AsyncSnapshot<List<InternetAddress>> a) => _readout(
                                  'هێڵ',
                                  a.hasError ? 'نییە' : (a.hasData ? 'هەیە' : '...'),
                                  a.hasData ? 1 : 0),
                            ),
                            _readout('زمان', s.isKu ? 'کوردی' : 'ئینگلیزی', 1)],
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: HudPanel(
                        child: Column(
                          children: <Widget>[StreamBuilder<DateTime>(
                              stream: Stream<DateTime>.periodic(const Duration(seconds: 1), (_) => DateTime.now()),
                              initialData: DateTime.now(),
                              builder: (BuildContext c, AsyncSnapshot<DateTime> a) {
                                final DateTime d = a.data!;
                                return Column(
                                  children: <Widget>[
                                    _readout('کات', '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}', 1),
                                    _readout('بەروار', '${d.year}/${d.month}/${d.day}', 1),
                                  ],
                                );
                              },
                            )],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                margin: const EdgeInsets.fromLTRB(24, 14, 24, 16),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                decoration: BoxDecoration(
                  color: const Color(0xE607182A),
                  borderRadius: BorderRadius.circular(48),
                  border: Border.all(color: const Color(0x6622D3EE)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    GlassCircle(
                      icon: Icons.keyboard_outlined,
                      label: s.t('chatTitle'),
                      color: const Color(0xFF7AA7FF),
                      onTap: () => _push(context, const ChatScreen()),
                    ),
                    GlassCircle(
                      icon: Icons.mic_none_rounded,
                      label: s.t('live'),
                      size: 72,
                      active: true,
                      onTap: () => _push(context, const LiveScreen()),
                    ),
                    GlassCircle(
                      icon: Icons.photo_camera_outlined,
                      label: s.t('camera'),
                      color: const Color(0xFF34D399),
                      onTap: () => _push(context, const LiveScreen(startWithCamera: true)),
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

/// Side menu: new chat, recent chats, settings.
class TexoDrawer extends StatelessWidget {
  const TexoDrawer({super.key});

  @override
  Widget build(BuildContext context) {
    final UiScope scope = UiScope.of(context);
    final UiStrings s = scope.s;
    return Drawer(
      width: 312,
      backgroundColor: const Color(0xF507182A),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const TexoReactor(size: 46),
                  const SizedBox(width: 12),
                  Text(
                    s.t('brand'),
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              GestureDetector(
                onTap: () {
                  Navigator.of(context).pop();
                  _push(context, const ChatScreen());
                },
                child: Container(
                  height: 52,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    color: UiColors.pill,
                    borderRadius: BorderRadius.circular(26),
                  ),
                  child: Row(
                    children: <Widget>[
                      const Icon(Icons.add, size: 22, color: UiColors.pillInk),
                      const SizedBox(width: 12),
                      Text(
                        s.t('newChat'),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: UiColors.pillInk,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      s.t('recent'),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: UiColors.inkSoft,
                      ),
                    ),
                  ),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      Navigator.of(context).pop();
                      _push(context, const HistoryScreen());
                    },
                    child: Container(
                      height: 44,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        s.t('seeAll'),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: UiColors.violetText,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Expanded(
                child: FutureBuilder<List<UiConversation>>(
                  future: scope.backend.conversations(),
                  builder: (BuildContext c, AsyncSnapshot<List<UiConversation>> snap) {
                    final List<UiConversation> list =
                        (snap.data ?? const <UiConversation>[]).take(6).toList();
                    return ListView(
                      padding: EdgeInsets.zero,
                      children: <Widget>[
                        for (final UiConversation conv in list)
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              Navigator.of(context).pop();
                              _push(context, ChatScreen(conversationId: conv.id));
                            },
                            child: Container(
                              height: 48,
                              alignment: AlignmentDirectional.centerStart,
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: Text(
                                conv.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 15),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              ListTile(
                leading: const Icon(Icons.tv, size: 22),
                title: Text(s.isKu ? 'تیڤی' : 'TV'),
                onTap: () {
                  Navigator.of(context).pop();
                  _push(context, UiUnfilter(child: const TvPairScreen()));
                },
              ),
              for (final UiExtraEntry e in scope.backend.extraEntries)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    Navigator.of(context).pop();
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (BuildContext c) => UiUnfilter(child: e.builder(c))),
                    );
                  },
                  child: Container(
                    height: 52,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: <Widget>[
                        Icon(e.icon, size: 22),
                        const SizedBox(width: 12),
                        Text(
                          s.isKu ? e.titleKu : e.titleEn,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
                        ),
                      ],
                    ),
                  ),
                ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  Navigator.of(context).pop();
                  _push(context, const SettingsScreen());
                },
                child: Container(
                  height: 52,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: <Widget>[
                      const Icon(Icons.settings_outlined, size: 22),
                      const SizedBox(width: 12),
                      Text(
                        s.t('settings'),
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
