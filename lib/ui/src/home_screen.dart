import 'dart:math' as math;

import 'package:flutter/material.dart';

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
    _push(context, const LiveScreen());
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
                padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 0),
                child: Row(
                  children: <Widget>[
                    Builder(
                      builder: (BuildContext ctx) => UiIconButton(
                        icon: Icons.menu,
                        label: s.t('menu'),
                        size: 28,
                        onTap: () => Scaffold.of(ctx).openDrawer(),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      s.t('model'),
                      style: const TextStyle(fontSize: 15, color: UiColors.inkSoft),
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
                      icon: Icons.edit_outlined,
                      label: s.t('newChat'),
                      size: 26,
                      onTap: () => _push(context, const ChatScreen()),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (BuildContext c, BoxConstraints box) {
                    final double size = math.max(
                      120,
                      math.min(box.maxWidth - 48, box.maxHeight - 90),
                    );
                    return SingleChildScrollView(
                      child: Column(
                        children: <Widget>[
                          PopIn(
                            child: Semantics(
                              button: true,
                              label: s.t('live'),
                              child: GestureDetector(
                                onTap: () => _push(context, const LiveScreen()),
                                child: TexoReactor(size: size),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            child: Text(
                              s.greetingAt(_greetSeed),
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              style: const TextStyle(fontSize: 17, height: 1.5, color: UiColors.ink),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _HudChip(
                      icon: Icons.play_circle_outline,
                      text: s.t('s1'),
                      onTap: () => _push(context, ChatScreen(initialPrompt: s.t('s1prompt'))),
                    ),
                    const SizedBox(width: 8),
                    _HudChip(
                      icon: Icons.photo_camera_outlined,
                      text: s.t('s2'),
                      onTap: () => _push(context, const LiveScreen(startWithCamera: true)),
                    ),
                    const SizedBox(width: 8),
                    _HudChip(
                      icon: Icons.alarm,
                      text: s.t('s3'),
                      onTap: () => _push(context, ChatScreen(initialPrompt: s.t('s3prompt'))),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 22),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: <Widget>[
                    GlassCircle(
                      icon: Icons.add,
                      label: s.t('attach'),
                      color: const Color(0xFFF5B942),
                      onTap: () => _push(context, const ChatScreen(startWithAttach: true)),
                    ),
                    GlassCircle(
                      icon: Icons.chat_bubble_outline,
                      label: s.t('chatTitle'),
                      color: const Color(0xFF7AA7FF),
                      onTap: () => _push(context, const ChatScreen()),
                    ),
                    GlassCircle(
                      icon: Icons.mic,
                      label: s.t('live'),
                      size: 78,
                      active: true,
                      onTap: () => _push(context, const LiveScreen()),
                    ),
                    GlassCircle(
                      icon: Icons.photo_camera_outlined,
                      label: s.t('camera'),
                      color: const Color(0xFF34D399),
                      onTap: () => _push(context, const LiveScreen(startWithCamera: true)),
                    ),
                    GlassCircle(
                      icon: Icons.settings_outlined,
                      label: s.t('settings'),
                      onTap: () => _push(context, const SettingsScreen()),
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

/// A small suggestion panel with a HUD edge.
class _HudChip extends StatelessWidget {
  const _HudChip({required this.icon, required this.text, required this.onTap});

  final IconData icon;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
          decoration: const BoxDecoration(
            color: Color(0xB8081826),
            border: Border(
              top: BorderSide(color: Color(0xFF22D3EE), width: 2),
              bottom: BorderSide(color: Color(0x3822D3EE)),
            ),
          ),
          child: Column(
            children: <Widget>[
              Icon(icon, size: 20, color: const Color(0xFF22D3EE)),
              const SizedBox(height: 6),
              Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 11, height: 1.5, color: UiColors.ink),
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
      backgroundColor: UiColors.white,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const TexoLogo(size: 40, radius: 11, shadow: false),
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
