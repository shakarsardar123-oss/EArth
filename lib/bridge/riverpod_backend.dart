import 'dart:io';
import '../core/live/live_session.dart';
import '../core/live/live_prompt.dart';
import '../core/live_mode/translate_mode.dart';
import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io' show File;
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show AppBar, Icons, Scaffold, Theme;
import 'package:flutter/services.dart' show EventChannel, MethodCall, MethodChannel;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/audio/audio_providers.dart' show bargeInControllerProvider;
import '../core/vision/live_detect.dart';
import '../core/vision/live_vision_frame.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/agent/agent_context.dart';
import '../core/agent/agent_result.dart';
import '../core/agent/tool_intent.dart';
import '../core/ai/gemini_provider.dart' show GeminiProvider;
import '../core/ai/gemini_key_pool.dart';
import '../features/semantic_memory/application/memory_providers.dart'
    show memoryStateProvider;
import '../core/phone_agent/phone_control_hook.dart';
import '../core/reminders/reminder_service.dart';
import '../core/text/assistant_status.dart';
import '../core/text/clean_reply.dart';
import '../core/voice/cloud_stt.dart';
import '../core/tts/vekol_tts_service.dart';
import '../core/voice/speech_recognition_impl.dart' show SpeechRecognitionServiceImpl;
import '../core/ai/ai_message.dart';
import '../core/live_mode/live_mode_providers.dart';
import '../core/live_mode/live_mode_state.dart';
import '../core/localization/locale_provider.dart';
import '../core/theme/app_theme.dart';
import '../core/voice/voice_service_provider.dart';
import '../domain/services/ai_service.dart';
import '../domain/entities/agent_config.dart';
import '../presentation/providers/app_providers.dart';
import '../presentation/screens/vision_screen.dart';
import '../presentation/widgets/api_key_settings_section.dart';
import '../presentation/widgets/permissions_section.dart';
import '../ui/texo_ui.dart';
import '../ui/src/backend.dart'
    show
        TexoCameraExtras,
        TexoPermissionsExtras,
        TexoPickExtras,
        TexoStatusExtras,
        TexoStreamExtras,
        TexoKeysExtras,
        TexoMemoryExtras,
        UiMemory,
        UiPermissionItem;
import 'live_camera.dart';
import 'overlay_controller.dart';

/// Connects the new UI ([TexoBackend]) to the existing app logic (Riverpod).
class RiverpodBackend
    implements TexoBackend, TexoCameraExtras, TexoPermissionsExtras, TexoPickExtras, TexoStreamExtras, TexoStatusExtras, TexoKeysExtras, TexoMemoryExtras {
  RiverpodBackend(this._c) {
    LiveDetect.openCamera = () => _cam.start();
    LiveDetect.find = (String what) async {
      final bool was = _cam.capturing;
      try {
        LiveDetect.stop();
        if (_cam.active.value == false) await _cam.start();
        _cam.capturing = true;
        if (_cam.isFront.value) await _cam.switchCamera();
        LiveVisionFrame.clear();
        LiveVisionFrame.enabled = true;

        var frame = LiveVisionFrame.fresh(maxAge: const Duration(seconds: 5));
        for (int i = 0; i < 20 && frame == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          frame = LiveVisionFrame.fresh(maxAge: const Duration(seconds: 5));
        }
        if (frame == null) return 'وێنەم نەگرت، دووبارە بڵێوە.';
        return await askVision(base64Encode(frame),
            'لە وێنەکەدا بگەڕێ بۆ: $what. ئەگەر هەبوو بڵێ لە کوێیە و لە نزیک چییە. ئەگەر نەبوو بڵێ نەمدیت. بە کورتی بە سۆرانی.');
      } catch (e) {
        return 'نەمتوانی بگەڕێم.';
      } finally {
        _cam.capturing = was;
      }
    };
    LiveDetect.cameraIsOn = () => _cam.active.value;
    Future<void>.microtask(_initWake);
    Future<void>.microtask(_initAssist);
    Future<void>.microtask(_initCloudStt);
    // Load the voice model at start-up so Live Mode can greet at once.
    Future<void>.microtask(() {
      VekolTtsService.instance.initialize().catchError((Object _) {});
    });
    Future<void>.delayed(const Duration(seconds: 6), _ensureBackgroundAllowed);
  }

  final ProviderContainer _c;
  final LiveVoiceSource _live = LiveVoiceSource();
  final LiveCamera _cam = LiveCamera();
  late final OverlayController _overlay = OverlayController(onAction: _onOverlayAction);
  int _ovTick = 0;
  bool _micOff = false;
  bool _muted = false;
  bool _subs = false;
  String _lastYou = '';
  String _lastAi = '';

  // Typewriter: the answer is shown letter by letter, like it is being written
  // while it is spoken, instead of appearing in whole sentences.
  static const int _typeTickMs = 55; // ~18 letters a second
  String _aiTarget = '';
  int _aiShown = 0;
  Timer? _typeTimer;

  void _typeAi(String full) {
    if (full.isEmpty) return;
    // a different answer (not the same text growing): start from nothing
    if (!full.startsWith(_aiTarget) && !_aiTarget.startsWith(full)) _aiShown = 0;
    _aiTarget = full;
    _typeTimer ??= Timer.periodic(
        const Duration(milliseconds: _typeTickMs), (Timer _) => _typeStep());
  }

  void _typeStep() {
    final List<int> runes = _aiTarget.runes.toList();
    if (_aiShown >= runes.length) {
      _typeTimer?.cancel();
      _typeTimer = null;
      return;
    }
    // steady speed, faster only when the text is far ahead of the screen
    final int backlog = runes.length - _aiShown;
    final int step = backlog > 80 ? 4 : (backlog > 40 ? 3 : (backlog > 20 ? 2 : 1));
    _aiShown = _aiShown + step > runes.length ? runes.length : _aiShown + step;
    final String shown = String.fromCharCodes(runes.take(_aiShown));
    _lastAi = shown;
    _live.caption.value = shown;
    _pushOverlay();
  }

  void _resetTypewriter() {
    _typeTimer?.cancel();
    _typeTimer = null;
    _aiTarget = '';
    _aiShown = 0;
  }
  bool _translateOn = false;
  String _translatedSubtitle = '';
  String _lastCaptionSource = '';
  int _translationGeneration = 0;
  Timer? _subtitleClearTimer;
  StreamSubscription<double>? _ttsSub;
  double _ttsLevel = 0;
  int _ttsAt = 0;
  bool _muteStopped = false;
  bool _liveRunning = false;
  StreamSubscription<dynamic>? _partialSub; // live words while the user is speaking
  Future<void> _tail = Future<void>.value();
  String _lastPushKey = '';
  int _lastPushAt = 0;

  /// Start / stop of Live Mode run one after another, so quick taps can never
  /// start and stop it at the same time.
  Future<void> _serial(Future<void> Function() job) {
    final Future<void> next = _tail.then((_) => job()).catchError((Object _) {});
    _tail = next;
    return next;
  }

  String? _convId;
  Timer? _levelTimer;
  ProviderSubscription<LiveModeState>? _liveSub;
  final Stopwatch _sw = Stopwatch();

  // ---- language -------------------------------------------------------------

  String get initialLang => _c.read(overriddenLocaleProvider).code;

  void setLang(String lang) {
    _c
        .read(overriddenLocaleProvider.notifier)
        .setLocale(lang == 'en' ? AuraLocale.en : AuraLocale.ku);
  }

  // ---- identity ---------------------------------------------------------------

  @override
  List<UiExtraEntry> get extraEntries => <UiExtraEntry>[
        UiExtraEntry(
          titleKu: 'ئەی ئای (دابینکەر و مۆدێل)',
          titleEn: 'AI provider and model',
          icon: Icons.smart_toy_outlined,
          builder: (BuildContext context) => Theme(
            data: AppTheme.dark(),
            child: const TexoExtraPage(title: 'AI', child: ApiKeySettingsSection()),
          ),
        ),
        UiExtraEntry(
          titleKu: 'ڕێگەپێدانەکان',
          titleEn: 'Permissions',
          icon: Icons.verified_user_outlined,
          builder: (BuildContext context) => Theme(
            data: AppTheme.dark(),
            child: const TexoExtraPage(title: 'Permissions', child: PermissionsSection()),
          ),
        ),
      ];

  @override
  String get userName {
    final String? saved = _c.read(sharedPreferencesProvider).getString('user_name');
    return (saved != null && saved.trim().isNotEmpty) ? saved.trim() : 'شاکار';
  }

  // ---- chat ---------------------------------------------------------------------

  @override
  void beginChat(String? conversationId) {
    _convId = conversationId;
  }

  static String _short(String s, int n) {
    final String t = s.replaceAll('\n', ' ').trim();
    return t.length > n ? '${t.substring(0, n)}…' : t;
  }

  static String _mimeFor(String name, String? ext) {
    final String e = (ext ?? name.split('.').last).toLowerCase();
    const Map<String, String> m = <String, String>{
      'wav': 'audio/wav',
      'mp3': 'audio/mp3',
      'm4a': 'audio/mp4',
      'aac': 'audio/aac',
      'ogg': 'audio/ogg',
      'oga': 'audio/ogg',
      'opus': 'audio/ogg',
      'flac': 'audio/flac',
      'png': 'image/png',
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'webp': 'image/webp',
      'heic': 'image/heic',
      'pdf': 'application/pdf',
      'txt': 'text/plain',
      'md': 'text/plain',
      'mp4': 'video/mp4',
      'mov': 'video/quicktime',
      '3gp': 'video/3gpp',
    };
    return m[e] ?? 'application/octet-stream';
  }

  @override
  Future<UiAttachment?> pickAttachment() async {
    final FilePickerResult? r = await FilePicker.platform.pickFiles(
      type: FileType.any,
      allowMultiple: false,
      withData: true,
    );
    if (r == null || r.files.isEmpty) return null;
    final PlatformFile f = r.files.first;
    var bytes = f.bytes;
    if (bytes == null && f.path != null) {
      bytes = await File(f.path!).readAsBytes();
    }
    if (bytes == null) return null;
    return UiAttachment(name: f.name, mime: _mimeFor(f.name, f.extension), bytes: bytes);
  }

  @override
  Future<UiAttachment?> pickKind(String kind) async {
    const int maxBytes = 15 * 1024 * 1024;
    const String tooBig = 'فایلەکە زۆر گەورەیە (زۆرترین ١٥ مێگابایت)';
    if (kind == 'camera') {
      final XFile? x = await ImagePicker().pickImage(
        source: ImageSource.camera,
        imageQuality: 85,
        maxWidth: 2048,
      );
      if (x == null) return null;
      if (await x.length() > maxBytes) throw tooBig;
      return UiAttachment(name: x.name, mime: _mimeFor(x.name, null), bytes: await x.readAsBytes());
    }
    FileType type = FileType.any;
    List<String>? exts;
    if (kind == 'image') {
      type = FileType.image;
    } else if (kind == 'video') {
      type = FileType.video;
    } else if (kind == 'audio') {
      type = FileType.audio;
    } else if (kind == 'pdf') {
      type = FileType.custom;
      exts = <String>['pdf'];
    }
    final FilePickerResult? r = await FilePicker.platform.pickFiles(
      type: type,
      allowedExtensions: exts,
      allowMultiple: false,
      withData: false,
    );
    if (r == null || r.files.isEmpty) return null;
    final PlatformFile f = r.files.first;
    if (f.size > maxBytes) throw tooBig;
    var bytes = f.bytes;
    if (bytes == null && f.path != null) {
      bytes = await File(f.path!).readAsBytes();
    }
    if (bytes == null) return null;
    return UiAttachment(name: f.name, mime: _mimeFor(f.name, f.extension), bytes: bytes);
  }

  // ---- streamed answers (text and speech start while the answer is still coming) ----

  void Function(String)? _hookPartial;
  void Function(String)? _hookSentence;
  bool _hookSearch = false;
  bool _searchOk = true;
  DateTime? _searchOffUntil;
  bool get _searchAllowed {
    final DateTime? until = _searchOffUntil;
    if (until != null && DateTime.now().isAfter(until)) {
      _searchOffUntil = null;
      _searchOk = true;
    }
    return _searchOk;
  }

  /// Only questions about current things go to Google Search (it is slower).
  bool _needsWeb(String t) {
    final String s = t.toLowerCase();
    return RegExp(
      '(\u0626\u06D5\u0645\u0695\u06C6|\u062F\u0648\u0627\u06CC\u06CC\u0646|\u0647\u06D5\u0648\u0627\u06B5|\u0646\u0631\u062E|\u06A9\u06D5\u0634\u0648\u0647\u06D5\u0648\u0627|\u0626\u06D5\u0646\u062C\u0627\u0645\u06CC \u06CC\u0627\u0631\u06CC|\u062F\u06C6\u0644\u0627\u0631|\u062F\u06CC\u0646\u0627\u0631|کێ[ ؟]|کەی|چەند|بەرزترین|سەرۆک|وەزیر|ئەمساڵ|تازە|ڕووداو|ئەنجام|who is|when|where is|today|latest|news|price|weather|score|search|google|http|www\\.)',
    ).hasMatch(s);
  }

  // ---- the answer as a notification while the app is not on screen ----
  int _notifyAt = 0;

  bool get _inBackground {
    final AppLifecycleState? st = WidgetsBinding.instance.lifecycleState;
    return st != null && st != AppLifecycleState.resumed;
  }

  void _notifyBackground(String text, {bool force = false}) {
    if (!_inBackground || text.trim().isEmpty) return;
    final int now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - _notifyAt < 900) return;
    _notifyAt = now;
    _sysCh.invokeMethod<Object?>('notifyAnswer', <String, Object?>{'title': 'TEXO', 'text': text}).catchError((Object _) => null);
  }

  @override
  ValueListenable<String> get status => assistantStatus;

  /// The theme the user chose last time ('light', 'dark' or 'system').
  String get savedTheme => _c.read(sharedPreferencesProvider).getString('ui.theme') ?? 'dark';

  void saveTheme(String value) {
    _c.read(sharedPreferencesProvider).setString('ui.theme', value);
  }

  void _initCloudStt() {
    CloudStt.instance.resolver = () {
      final dynamic p = _c.read(selectedAIProviderProvider);
      return p is GeminiProvider ? p : null;
    };
    // Speech-to-text goes through the very provider the chat uses.
    CloudStt.instance.transcriber = _transcribeViaProvider;
    reminderHandler = _handleReminder;
    const MethodChannel('com.texo.texo/notifs').setMethodCallHandler((MethodCall call) async {
      if (call.method == 'briefNow') {
        try {
          final SharedPreferences sp = await SharedPreferences.getInstance();
          await sp.setInt('live.lastEnd', 0);
        } catch (_) {}
        await _onWake();
      }
      return null;
    });
  }

  Future<String?> _handleReminder(String text) async {
    if (!RegExp(r'بیرم\s*بخەرەوە|بیرم\s*بێنەوە|بیرمان\s*بخەرەوە|ئاگادارم\s*بکەرەوە|remind me',
            caseSensitive: false)
        .hasMatch(text)) {
      return null;
    }
    final provider = _c.read(selectedAIProviderProvider);
    if (provider.id != 'gemini') return null;
    final DateTime now = DateTime.now();
    final AgentConfig cfg = AgentConfig(
      id: 'reminder',
      name: 'Reminder',
      description: 'reminder parser',
      systemPrompt: 'Now: ${now.toIso8601String()} (local time). The user speaks Central Kurdish and wants a reminder. '
          'Reply with ONE JSON object only, no prose: {"when":"YYYY-MM-DDTHH:MM:00","what":"what to remind, short, in Kurdish"}. '
          'Resolve relative times (after 10 minutes; tomorrow evening = 18:00; next week = 7 days later at 09:00 unless an hour is said). '
          'If no time can be found reply {"when":null,"what":""}.',
      modelId: 'gemini-3.5-flash-lite',
      temperature: 0,
      maxTokens: 150,
      isDefault: false,
      isActive: true,
    );
    try {
      final res = await provider
          .complete(AIRequest(
            prompt: text,
            agentConfig: cfg,
            messages: <AIMessage>[AIMessage(role: AIMessageRole.user, content: text)],
          ))
          .timeout(const Duration(seconds: 15));
      final String? raw = RegExp(r'\{[\s\S]*\}').firstMatch(res.text)?.group(0);
      if (raw == null) return 'نەمتوانی کاتەکە تێبگەم، دووبارەی بکەرەوە.';
      final Object? d = jsonDecode(raw);
      final DateTime? when =
          d is Map && d['when'] is String ? DateTime.tryParse(d['when'] as String) : null;
      final String what = d is Map ? '${d['what'] ?? ''}'.trim() : '';
      if (when == null || when.isBefore(now)) {
        return 'نەمتوانی کاتەکە تێبگەم، دەتوانیت ڕوونتری بکەیتەوە؟';
      }
      final String label = what.isEmpty ? 'بیرخستنەوە' : what;
      await ReminderService.instance.add(when, label);
      final String hh = when.hour.toString().padLeft(2, '0');
      final String mm = when.minute.toString().padLeft(2, '0');
      final int days = DateTime(when.year, when.month, when.day)
          .difference(DateTime(now.year, now.month, now.day))
          .inDays;
      final String day = days == 0
          ? 'ئەمڕۆ'
          : (days == 1 ? 'سبەی' : '${when.year}/${when.month}/${when.day}');
      return 'باشە، $day کاتژمێر $hh:$mm بیرت دەخەمەوە: $label.';
    } catch (_) {
      return 'ببورە، نەمتوانی بیرخستنەوەکە دابنێم.';
    }
  }

  Future<String?> _transcribeViaProvider(String wavBase64) async {
    final provider = _c.read(selectedAIProviderProvider);
    // Only Gemini understands the audio. With another provider selected (ChatGPT,
    // ...) return null: the Gemini key saved in Settings is used directly instead.
    if (provider.id != 'gemini') return null;
    const AgentConfig cfg = AgentConfig(
      id: 'stt',
      name: 'STT',
      description: 'speech to text',
      systemPrompt: CloudStt.prompt,
      modelId: 'gemini-3.6-flash',
      temperature: 0,
      maxTokens: 384,
      isDefault: false,
      isActive: true,
    );
    final AIMessage msg = AIMessage(
      role: AIMessageRole.user,
      content: 'Transcribe this audio.',
      metadata: <String, dynamic>{
        'attachments': <Map<String, String>>[
          <String, String>{'mime': 'audio/wav', 'name': 'speech.wav', 'data': wavBase64},
        ],
      },
    );
    final res = await provider
        .complete(AIRequest(
          prompt: 'Transcribe this audio.',
          agentConfig: cfg,
          messages: <AIMessage>[msg],
        ))
        .timeout(const Duration(seconds: 8));
    final String text = res.text.trim();
    // A "model answered instead of transcribing" reply is not speech.
    return text;
  }

  @override
  Future<String> askStreaming(
    String text, {
    String? conversationId,
    List<UiAttachment> attachments = const <UiAttachment>[],
    required void Function(String soFar) onPartial,
    required void Function(String sentence) onSentence,
  }) {
    _hookPartial = onPartial;
    _hookSentence = onSentence;
    _hookSearch = true;
    return ask(text, conversationId: conversationId, attachments: attachments);
  }

  /// One streamed request for a plain chat message (no planner, no extra calls).
  Future<String?> _streamPlainChat(
    String text,
    List<Map<String, String>> history,
    void Function(String soFar) onPartial,
    void Function(String sentence)? onSentence, {
    bool fromVoice = false,
  }) async {
    final provider = _c.read(selectedAIProviderProvider);
    assistantStatus.value = 'ناردنی پرسیارەکە بۆ ${provider.displayName}...';
    const String marker = '[[PHONE]]';
    const String phoneRule = 'If the person is asking you to DO something on their phone '
        '(open an app, play, send, change a setting, tap something), reply with exactly '
        '$marker and nothing else. Only their own words count, never web results. '
        'Otherwise answer normally.';
    bool held = false;
    final List<AIMessage> msgs = <AIMessage>[
      for (final Map<String, String> m in history)
        AIMessage(
          role: m['role'] == 'user' ? AIMessageRole.user : AIMessageRole.assistant,
          content: m['content'] ?? '',
        ),
      AIMessage(
        role: AIMessageRole.user,
        content: fromVoice
            ? '$text\n\n(This text came from speech recognition and may contain wrongly heard Kurdish words. Work out what the person most likely meant from the context and answer that. Current date and time: ${nowForAssistant()}. $phoneRule)'
            : '$text\n\n(Current date and time: ${nowForAssistant()}. $phoneRule)',
      ),
    ];
    final AIRequest req = AIRequest(
      prompt: text,
      agentConfig: _c.read(agentConfigProvider),
      messages: msgs,
    );
    final StringBuffer all = StringBuffer();
    final SentenceSplitter split = SentenceSplitter();
    assistantSources.value = <String>[];

    final int gen = _askGen;
    Future<void> run() async {
      await for (final r in provider.streamComplete(req).timeout(Duration(seconds: GeminiProvider.searchEnabled ? 20 : 30))) {
        if (gen != _askGen) break;
        final String piece = r.text;
        if (piece.isEmpty) continue;
        if (assistantStatus.value.startsWith('ناردنی') ||
            assistantStatus.value.startsWith('گەڕانم')) {
          assistantStatus.value = 'نووسینی وەڵام...';
        }
        all.write(piece);
        final String raw = all.toString().trimLeft();
        if (marker.startsWith(raw) || raw.startsWith(marker)) {
          held = true;
          continue;
        }
        final String feed = held ? all.toString() : piece;
        held = false;
        final String shown = cleanReply(all.toString());
        onPartial(shown);
        _notifyBackground(shown);
        for (final String sentence in split.add(feed)) {
          onSentence?.call(cleanReply(sentence));
        }
      }
    }

    // Chat answers may search the web (not the voice conversation: it must be fast).
    final bool search = onSentence != null &&
        _hookSearch &&
        _searchAllowed &&
        provider.id == 'gemini' &&
        _needsWeb(text);
    try {
      GeminiProvider.searchEnabled = search;
      if (search) assistantStatus.value = 'خەریکی بیرکردنەوە و گەڕانم لە ئینتەرنێت...';
      try {
        await run();
      } catch (_) {
        // The search tool was refused: ask again without it.
        if (search && all.isEmpty) {
          _searchOk = false;
          _searchOffUntil = DateTime.now().add(const Duration(minutes: 5));
          GeminiProvider.searchEnabled = false;
          assistantStatus.value = 'ناردنی پرسیارەکە بۆ ${provider.displayName}...';
          await run();
        } else {
          rethrow;
        }
      }
    } finally {
      GeminiProvider.searchEnabled = false;
    }
    if (all.toString().trimLeft().startsWith(marker)) {
      if (gen != _askGen) return null;
      final String done = await phoneTaskRunner?.call(text, _c.read(agentConfigProvider).modelId) ??
          'ببورە، نەمتوانی.';
      onPartial(done);
      onSentence?.call(done);
      return done;
    }
    for (final String sentence in split.flush()) {
      onSentence?.call(cleanReply(sentence));
    }
    final String full = cleanReply(all.toString());
    return full.isEmpty ? null : full;
  }

  @override
  Future<String> ask(
    String text, {
    String? conversationId,
    List<UiAttachment> attachments = const <UiAttachment>[],
  }) async {
    assistantStatus.value = 'خەریکی ئامادەکردنی پرسیارەکەم...';
    assistantSources.value = <String>[];
    final void Function(String)? streamPartial = _hookPartial;
    final void Function(String)? streamSentence = _hookSentence;
    _hookPartial = null;
    _hookSentence = null;
    final bool allowSearch = _hookSearch;
    final int askGen = _askGen;
    _hookSearch = false;
    final memory = _c.read(memoryServiceProvider);
    String? convId = _convId ?? conversationId;
    try {
      convId ??= await memory.createConversation(title: _short(text, 40), agentId: 'default');
      _convId = convId;
    } catch (_) {}

    final List<Map<String, String>> history = <Map<String, String>>[];
    final List<AIMessage> historyMsgs = <AIMessage>[];
    if (convId != null) {
      try {
        for (final m in await memory.getMessages(convId)) {
          final bool user = m.role == 'user';
          history.add(<String, String>{'role': user ? 'user' : 'assistant', 'content': m.content});
          historyMsgs.add(AIMessage(
            role: user ? AIMessageRole.user : AIMessageRole.assistant,
            content: m.content,
          ));
        }
      } catch (_) {}
    }
    // A long history makes every answer slower and spends the daily quota faster.
    if (history.length > 10) history.removeRange(0, history.length - 10);
    if (historyMsgs.length > 10) historyMsgs.removeRange(0, historyMsgs.length - 10);

    String reply;
    bool ok = true;
    try {
      if (attachments.isNotEmpty) {
        int total = 0;
        for (final UiAttachment a in attachments) {
          total += a.bytes.length;
        }
        if (total > 15 * 1024 * 1024) {
          return 'فایلەکە زۆر گەورەیە. سنووری ١٥ مێگابایتە.';
        }
        final provider = _c.read(selectedAIProviderProvider);
        final msg = AIMessage(
          role: AIMessageRole.user,
          content: text,
          metadata: <String, dynamic>{
            'attachments': <Map<String, String>>[
              for (final UiAttachment a in attachments)
                <String, String>{'mime': a.mime, 'name': a.name, 'data': base64Encode(a.bytes)},
            ],
          },
        );
        final res = await provider.complete(AIRequest(
          prompt: text,
          agentConfig: _c.read(agentConfigProvider),
          messages: <AIMessage>[...historyMsgs, msg],
        ));
        reply = res.text;
      } else {
        final AgentContext ctx = AgentContext(
          agentConfig: _c.read(agentConfigProvider),
          conversationHistory: history,
          maxSteps: 10,
        );
        AgentResult? result;
        String? streamed;
        if (streamPartial != null) {
          // A phone task goes to the phone agent; everything else is streamed.
          result = await phoneControlHook?.call(text, ctx);
          // A task (alarm, reminder, call, settings, ...) needs the tools, which
          // only the agent engine has: do not answer it with a plain stream.
          if (result == null && !looksLikeToolTask(text)) {
            try {
              _hookSearch = allowSearch;
              streamed = await _streamPlainChat(text, history, streamPartial, streamSentence);
            } catch (_) {
              streamed = null;
            } finally {
              _hookSearch = false;
            }
          }
        }
        if (askGen != _askGen) return "";
        if (streamed != null && streamed.trim().isNotEmpty) {
          ok = true;
          reply = streamed;
          final List<String> src = assistantSources.value;
          if (src.isNotEmpty) {
            reply = '$reply\n\nسەرچاوەکان:\n${src.take(5).map((String e) => '\u2022 $e').join('\n')}';
          }
        } else {
          result ??= await _c.read(agentEngineProvider).run(userInput: text, context: ctx);
          ok = result.isSuccess && result.response != null;
          reply = ok
              ? cleanReply(result.response!)
              : (result.errorMessage ?? 'نەمتوانی ئەم کارە ئەنجام بدەم و شکستم هێنا.');
        }
      }
    } catch (e) {
      ok = false;
      reply = 'نەمتوانی وەڵام بدەمەوە و شکستم هێنا: $e';
    }

    if (ok && convId != null) {
      try {
        await memory.addMessage(conversationId: convId, role: 'user', content: text);
        await memory.addMessage(conversationId: convId, role: 'assistant', content: reply);
      } catch (_) {}
    }
    // The app is not on screen: bring the answer as a notification.
    _notifyBackground(reply, force: true);
    return reply;
  }

  @override
  @override
  Future<String> askVision(String imageBase64, String question) async {
    final p = _c.read(geminiProviderProvider);
    final key = await p.getApiKey();
    if (key == null || key.isEmpty) return 'کلیلی Gemini نییە.';
    final url = 'https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent?key=$key';
    final body = {
      'contents': [
        {
          'parts': [
            {'inline_data': {'mime_type': 'image/jpeg', 'data': imageBase64}},
            {'text': question},
          ]
        }
      ]
    };
    final client = HttpClient();
    try {
      final req = await client.postUrl(Uri.parse(url));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
      final res = await req.close();
      final text = await res.transform(utf8.decoder).join();
      final d = jsonDecode(text) as Map<String, dynamic>;
      final cands = d['candidates'] as List<dynamic>?;
      if (cands == null || cands.isEmpty) return 'هەڵە: ${text.substring(0, text.length.clamp(0, 160))}';
      final parts = (cands.first as Map<String, dynamic>)['content']['parts'] as List<dynamic>;
      return (parts.first as Map<String, dynamic>)['text'] as String? ?? 'وەڵام نەهات.';
    } catch (e) {
      return 'هەڵە: $e';
    } finally {
      client.close();
    }
  }

  @override
  Future<void> speak(String text) async {
    await _c.read(voiceServiceImplProvider).speak(text);
  }

  @override
  Future<List<UiConversation>> conversations() async {
    final memory = _c.read(memoryServiceProvider);
    final List<String> ids = await memory.getConversationIds(limit: 40);
    final List<UiConversation> out = <UiConversation>[];
    for (final String id in ids) {
      final msgs = await memory.getMessages(id);
      if (msgs.isEmpty) continue;
      final first = msgs.firstWhere((m) => m.role == 'user', orElse: () => msgs.first);
      final last = msgs.last;
      out.add(UiConversation(
        id: id,
        title: _short(first.content, 46),
        snippet: _short(last.content, 60),
        time: last.createdAt ?? first.createdAt ?? DateTime.now(),
      ));
    }
    return out;
  }

  @override
  Future<List<UiMessage>> messages(String conversationId) async {
    final msgs = await _c.read(memoryServiceProvider).getMessages(conversationId);
    return <UiMessage>[
      for (final m in msgs) UiMessage(isUser: m.role == 'user', text: m.content),
    ];
  }

  // ---- settings -----------------------------------------------------------------

  static const Map<String, bool> _toggleDefaults = <String, bool>{
    'wake': false,
    'read': true,
    'hap': false,
  };

  @override
  Future<Map<String, bool>> toggles() async {
    final prefs = _c.read(sharedPreferencesProvider);
    return <String, bool>{
      for (final MapEntry<String, bool> e in _toggleDefaults.entries)
        e.key: prefs.getBool('ui.toggle.${e.key}') ?? e.value,
    };
  }

  @override
  Future<void> setToggle(String key, bool value) async {
    await _c.read(sharedPreferencesProvider).setBool('ui.toggle.$key', value);
    if (key == 'wake') {
      if (value) {
        unawaited(_tryStartWake());
      } else {
        await _stopWake();
        try {
          await _sysCh.invokeMethod<Object?>('stopWakeService');
        } catch (_) {}
      }
    }
  }

  @override
  Future<Map<String, bool>> permissionStates() async {
    bool overlay = false;
    try {
      overlay = await Permission.systemAlertWindow.isGranted;
    } catch (_) {}
    // TODO: real accessibility-service status.
    return <String, bool>{'overlay': overlay, 'access': false};
  }

  @override
  Future<void> openPermission(String key) async {
    if (key == 'overlay') {
      await Permission.systemAlertWindow.request();
    } else {
      // TODO: open the Accessibility settings screen.
      await openAppSettings();
    }
  }

  @override
  Future<bool> hasApiKey() async {
    // The key of the provider that is actually selected (Gemini OR OpenAI),
    // the same one the "AI provider and model" page edits.
    final Object? k = await _c.read(selectedAIProviderProvider).getApiKey();
    return k is String && k.trim().isNotEmpty;
  }

  @override
  Future<List<UiMemory>> memories() async {
    await _c.read(memoryStateProvider.notifier).loadMemories();
    return <UiMemory>[
      for (final entry in _c.read(memoryStateProvider).memories)
        UiMemory(id: entry.id, text: entry.content, date: entry.createdAt),
    ];
  }

  @override
  Future<void> forgetMemory(String id) async {
    await _c.read(memoryStateProvider.notifier).forgetMemory(id);
  }

  @override
  Future<List<String>> extraKeys() async {
    final Object provider = _c.read(selectedAIProviderProvider);
    return provider is GeminiProvider ? await provider.getExtraApiKeys() : <String>[];
  }

  @override
  Future<void> setExtraKeys(List<String> keys) async {
    final Object provider = _c.read(selectedAIProviderProvider);
    if (provider is GeminiProvider) await provider.setExtraApiKeys(keys);
  }

  @override
  Future<void> setApiKey(String key) async {
    await _c.read(selectedAIProviderProvider).setApiKey(key.trim());
  }

  // ---- live ---------------------------------------------------------------------

  @override
  LiveVoiceSource get liveSource => _live;

  static const bool _bargeInOn = true;
  int _bargeArmGen = 0;

  /// Barge-in: while the assistant speaks, watch the mic and stop the speech
  /// when the user starts talking. Armed a little after the speech began.
  void _bargeSet(bool on) {
    if (!_bargeInOn) return;
    final int gen = ++_bargeArmGen;
    try {
      final b = _c.read(bargeInControllerProvider);
      if (!on) {
        unawaited(b.disarm().catchError((Object _) {}));
        return;
      }
      b.onBargeIn = () {
        _c.read(liveModeOrchestratorProvider).bargeIn();
      };
      Future<void>.delayed(const Duration(milliseconds: 900), () {
        if (gen != _bargeArmGen) return;
        unawaited(b.arm().catchError((Object _) {}));
      });
    } catch (_) {}
  }

  int _askGen = 0;
  @override
  int get liveStartMs => _liveRunning ? _liveStartedAtMs : 0;
  @override
  void prefetchSpeech(String text) {
    try {
      _c.read(voiceServiceImplProvider).prefetch(text);
    } catch (_) {}
  }

  @override
  Future<void> cancelCurrent() async {
    _askGen++;
    try {
      await _c.read(voiceServiceImplProvider).stopSpeaking();
    } catch (_) {}
    try {
      final hook = phoneControlHook;
      if (hook != null) {
        await hook("stop", AgentContext(agentConfig: _c.read(agentConfigProvider), conversationHistory: const <Map<String, String>>[], maxSteps: 1));
      }
    } catch (_) {}
  }

  void _applyState(LiveModeState s) {
    _live.mode.value = s == LiveModeState.processing
        ? LiveMode.thinking
        : (s == LiveModeState.speaking ? LiveMode.speaking : LiveMode.listening);
    _cam.capturing = _live.mode.value == LiveMode.listening;
    if (_muted && _live.mode.value == LiveMode.speaking && !_muteStopped) {
      _muteStopped = true;
      _c.read(voiceServiceImplProvider).stopSpeaking();
    }
    if (_live.mode.value != LiveMode.speaking) _muteStopped = false;
    _bargeSet(_live.mode.value == LiveMode.speaking);
    _pushOverlay();
  }

  // ---- wake word ("texo") -----------------------------------------------------

  static const MethodChannel _wakeCh = MethodChannel('com.texo.texo/wake');
  static const EventChannel _wakeEv = EventChannel('com.texo.texo/wake.events');
  StreamSubscription<dynamic>? _wakeSub;
  Timer? _wakeRetry;
  bool _wakeOn = false; // the native listener is running
  bool _overlayOnly = false; // this live session was started by the wake word

  bool get _wakeWanted =>
      _c.read(sharedPreferencesProvider).getBool('ui.toggle.wake') ?? false;

  Future<void> _initWake() async {
    _wakeRetry ??= Timer.periodic(const Duration(seconds: 20), (Timer _) => _tryStartWake());
    await _tryStartWake();
  }

  Future<void> _startWakeService() async {
    // A microphone foreground service lets "Hey Texo" work in the background.
    try {
      await _sysCh.invokeMethod<Object?>('startWakeService');
    } catch (_) {}
  }

  Future<void> _tryStartWake() async {
    if (_wakeWanted && await Permission.microphone.isGranted) {
      unawaited(_startWakeService());
    }
    if (_wakeOn || _liveRunning || !_wakeWanted) return;
    try {
      if (!await Permission.microphone.isGranted) return;
      _wakeSub ??= _wakeEv.receiveBroadcastStream().listen(
        (dynamic ev) => unawaited(_onWakeEvent(ev)),
        onError: (Object _) {},
      );
      final Object? ok = await _wakeCh.invokeMethod<Object?>('start');
      _wakeOn = ok == true;
    } catch (_) {}
  }

  Future<void> _stopWake() async {
    if (!_wakeOn) return;
    _wakeOn = false;
    try {
      await _wakeCh.invokeMethod<Object?>('stop');
    } catch (_) {}
  }

  // ---- assistant gesture (long press on Home) ------------------------------

  static const MethodChannel _assistCh = MethodChannel('com.texo.texo/assist');
  bool _assistBusy = false;

  Future<void> _initAssist() async {
    _assistCh.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'assist') await _consumeAssist();
      return null;
    });
    // Cold start: the gesture may already have fired before this handler existed.
    await _consumeAssist();
  }

  Future<void> _consumeAssist() async {
    if (_assistBusy) return;
    _assistBusy = true;
    try {
      final Object? r = await _assistCh.invokeMethod<Object?>('consume');
      if (r is! Map || r['ready'] != true) return;
      await _onAssist();
    } catch (_) {
    } finally {
      _assistBusy = false;
    }
  }

  /// The flash is over: only the overlay appears and the live conversation starts.
  /// Set by the host: pushes the Live screen.
  void Function()? openLiveScreen;

  /// Brings TEXO forward on its Live screen. False when that is not possible.
  Future<bool> _openFullLive({required bool fromGesture}) async {
    final void Function()? open = openLiveScreen;
    if (open == null) return false;
    try {
      if (!fromGesture) {
        if (!await Permission.systemAlertWindow.isGranted) return false;
        if (await _assistCh.invokeMethod<Object?>('front') != true) return false;
      }
    } catch (_) {
      return false;
    }
    open();
    for (int i = 0; i < 30 && !_liveRunning; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return true;
  }

  Future<void> _onAssist() async {
    if (await _openFullLive(fromGesture: true)) return;
    if (_liveRunning) return;
    _overlayOnly = true;
    _overlay.forceVisible = true;
    await _serial(_startLive);
  }

  // ---- keep working in the background -------------------------------------

  /// Asks (at most every 3 days) to be exempt from battery optimisation, so the
  /// app does not have to be set to "Unrestricted" by hand in Settings.
  Future<void> _ensureBackgroundAllowed() async {
    try {
      if (await needsOnboarding()) return; // the first-run screen asks instead
      if (await Permission.ignoreBatteryOptimizations.isGranted) return;
      final prefs = _c.read(sharedPreferencesProvider);
      final int last = prefs.getInt('texo_battery_asked_ms') ?? 0;
      final int now = DateTime.now().millisecondsSinceEpoch;
      if (now - last < 3 * 24 * 3600 * 1000) return;
      await prefs.setInt('texo_battery_asked_ms', now);
      await Permission.ignoreBatteryOptimizations.request();
    } catch (_) {}
  }

  // ---- spoken commands without a conversation: quiet / sleep / wake up ----------

  bool _sleeping = false;
  Timer? _reactTimer;

  // Several faces for every reaction; the same one is never shown twice in a row.
  static const Map<String, List<String>> _reactionSets = <String, List<String>>{
    'run': <String>['\u{1F3C3}', '\u{1F4A8}', '\u{1F680}', '\u{1F3C3}\u200D\u2640\uFE0F'],
    'wake': <String>['\u{1F929}', '\u{1F603}', '\u{1F973}', '\u{1F31E}'],
    'sleep': <String>['\u{1F634}', '\u{1F971}', '\u{1F4A4}'],
    'quiet': <String>['\u{1F92B}', '\u{1F636}', '\u{1F910}'],
  };
  final Map<String, String> _lastReaction = <String, String>{};

  String _pickReaction(String key) {
    final List<String> opts = _reactionSets[key] ?? const <String>['\u{1F642}'];
    final String last = _lastReaction[key] ?? '';
    final List<String> pool = opts.where((String e) => e != last).toList();
    final String pick = pool[DateTime.now().microsecondsSinceEpoch % pool.length];
    _lastReaction[key] = pick;
    return pick;
  }

  String? _emojiOverride;
  int _emojiUntil = 0;

  /// A command like "run" / "wake up" changes the pill face for a moment.
  void _flashEmoji(String command) {
    _emojiOverride = _pickReaction(command.contains('run') ? 'run' : 'wake');
    _emojiUntil = DateTime.now().millisecondsSinceEpoch + 2600;
  }
  String? _pendingReaction; // set by a spoken Kurdish command, shown after the session ends

  /// Shows the pill with one emoji and no conversation. [hold] = how long it stays.
  Future<void> _showReaction(String emoji, {Duration? hold}) async {
    _reactTimer?.cancel();
    _overlayOnly = true;
    _overlay.forceVisible = true;
    await _overlay.start();
    _overlay.push(<String, Object?>{
      'mode': 'listening',
      'level': 0.06,
      'emoji': emoji,
      'lang': initialLang,
      'you': '',
      'ai': '',
    });
    await _overlay.syncVisibility();
    if (hold != null) {
      _reactTimer = Timer(hold, () async {
        if (_liveRunning) return;
        _overlayOnly = false;
        _overlay.forceVisible = false;
        await _overlay.stop();
      });
    }
  }

  Future<void> _onWakeEvent(dynamic ev) async {
    if (!_wakeWanted || _liveRunning) return;
    final String kind = ev is Map ? '${ev['kind']}' : 'wake';
    switch (kind) {
      case 'quiet':
        // "texo quiet": a short shush, then the pill goes away.
        _sleeping = false;
        await _showReaction(_pickReaction('quiet'), hold: const Duration(seconds: 3));
        return;
      case 'sleep':
        // "texo sleep" / "you slept": sleeping face until woken up.
        _sleeping = true;
        await _showReaction(_pickReaction('sleep'), hold: const Duration(minutes: 10));
        return;
      case 'wakeup':
        // "wake up texo": wakes with a bright face, then the conversation starts.
        _sleeping = false;
        await _showReaction(_pickReaction('wake'));
        await Future<void>.delayed(const Duration(milliseconds: 700));
        await _onWake();
        return;
      default:
        // Plain "texo" while sleeping also wakes up, with a bright face first.
        if (_sleeping) {
          _sleeping = false;
          await _showReaction(_pickReaction('wake'));
          await Future<void>.delayed(const Duration(milliseconds: 700));
        }
        // "Hey texo, <command>": transcribe the last seconds at the same time the
        // conversation starts, then hand the command over.
        Future<String?>? heard;
        final Object? wav = ev is Map ? ev['wav'] : null;
        if (wav is String && wav.isNotEmpty) {
          final _t0 = DateTime.now();
          heard = CloudStt.instance.transcribe(wav).then((r) {
            debugPrint('TEXO_TIMING stt=${DateTime.now().difference(_t0).inMilliseconds}ms');
            return r;
          });
        }
        if (heard != null && !_liveRunning) {
          _c.read(liveModeOrchestratorProvider).skipGreetingOnce = true;
        }
        await _onWake();
        if (heard != null) {
          try {
            final String? text = await heard.timeout(const Duration(seconds: 20));
            final String cmd = _commandAfterWake(text ?? '');
            if (cmd.length >= 2 && _voiceLive != null) {
              _voiceLive!.ask(cmd);
            } else if (cmd.length >= 2 && _liveRunning) {
              // wait until the session is really listening
              for (int i = 0; i < 20; i++) {
                final LiveMode m = _c.read(liveModeOrchestratorProvider).state == LiveModeState.listening
                    ? LiveMode.listening
                    : LiveMode.thinking;
                if (m == LiveMode.listening) break;
                await Future<void>.delayed(const Duration(milliseconds: 150));
              }
              _c.read(liveModeOrchestratorProvider).injectUserText(cmd);
            }
          } catch (_) {}
        }
    }
  }

  static final RegExp _wakeWord = RegExp(
    '(\u062A\u06CE\u06A9\u0633\u06C6|\u062A\u06CC\u06A9\u0633\u06C6|\u062A\u06CE\u06A9\u0633\u0648|\u062A\u06CC\u06A9\u0633\u0648|texo|tecso|tesco|tex oh)',
    caseSensitive: false,
  );

  /// The part of a transcript that comes AFTER the last wake word.
  String _commandAfterWake(String text) {
    final String t = text.replaceAll(RegExp(r'[.,!?\u061F\u060C"]'), ' ');
    final Iterable<RegExpMatch> all = _wakeWord.allMatches(t);
    if (all.isEmpty) return '';
    final String rest = t.substring(all.last.end).trim();
    return rest.replaceAll(RegExp(r'\s+'), ' ');
  }

  /// "texo" was heard: only the overlay appears and the live conversation starts.
  Future<void> _onWake() async {
    if (_liveRunning || !_wakeWanted) return;
    if (await _openFullLive(fromGesture: false)) return;
    _overlayOnly = true;
    _overlay.forceVisible = true;
    await _serial(_startLive);
  }

  @override
  Future<void> startLive() {
    _overlayOnly = false;
    _overlay.forceVisible = false;
    return _serial(_startLive);
  }

  LiveVoiceSession? _voiceLive;
  static const bool _useGeminiLive = true;

  Future<void> _startLive() async {
    if (_liveRunning) return;
    final PermissionStatus st = await Permission.microphone.request();
    if (!st.isGranted) return;
    await _stopWake();
    _liveRunning = true;
    _liveStartedAtMs = DateTime.now().millisecondsSinceEpoch;
    _micOff = false;
    _muted = false;
    _liveSub?.close();
    _liveSub = _c.listen<LiveModeState>(
      liveModeStateProvider,
      (LiveModeState? prev, LiveModeState next) => _applyState(next),
      fireImmediately: true,
    );
    _sw
      ..reset()
      ..start();
    _levelTimer?.cancel();
    _levelTimer = Timer.periodic(const Duration(milliseconds: 16), (Timer _) => _tickLevel());
    _live.active.value = true;
    _lastYou = '';
    _resetTypewriter();
    _lastAi = '';
    _live.caption.value = '';
    // Words appear on the screen while the user is still speaking.
    _partialSub?.cancel();
    _partialSub = SpeechRecognitionServiceImpl.partials.stream.listen((String t) {
      if (!_liveRunning || _c.read(liveModeStateProvider) != LiveModeState.listening) return;
      if (t.isEmpty) return;
      _lastYou = t;
      _live.caption.value = t;
      _pushOverlay();
    });
    _ttsSub?.cancel();
    _ttsSub = _c.read(voiceServiceImplProvider).speakingLevelStream.listen((double v) {
      _ttsLevel = v.clamp(0.0, 1.0).toDouble();
      _ttsAt = DateTime.now().millisecondsSinceEpoch;
    });
    await _overlay.start();
    _pushFlags();
    final orchestrator = _c.read(liveModeOrchestratorProvider);
    orchestrator.onScreenCaption = _handleScreenCaption;
    orchestrator.onUserRecognized = (String text) {
      _resetTypewriter();
      _lastAi = '';
      _lastYou = text;
      _live.caption.value = text;
      _pushOverlay();
    };
    orchestrator.onAIResponse = (String text) {
      _typeAi(cleanReply(text.split('```').first));
    };
    orchestrator.onRestCommand = (dynamic c) => _flashEmoji('$c');
    orchestrator.onAIPartial = (String text) {
      _typeAi(cleanReply(text.split('```').first));
    };
    orchestrator.chatStreamer = (String text, List<Map<String, dynamic>> history,
        void Function(String) onPartial, void Function(String) onSentence) async {
      // liveSearch: news / scores / prices are answered from the web search, in the background.
      _hookSearch = true;
      try {
        return await _streamPlainChat(
          text,
          <Map<String, String>>[
            for (final Map<String, dynamic> m in history)
              <String, String>{'role': '${m['role']}', 'content': '${m['content']}'},
          ],
          onPartial,
          onSentence,
          fromVoice: true,
        );
      } finally {
        _hookSearch = false;
      }
    };
    orchestrator.onSessionEnded = (String reason) {
      _live.active.value = false;
      if (reason == 'sleep_command') _pendingReaction = 'sleep';
      if (reason == 'quiet_command') _pendingReaction = 'quiet';
      // No Live screen is open (wake-word session): close the overlay too.
      if (_overlayOnly || _pendingReaction != null) stopLive();
    };
    try {
      final String? key = await _c.read(selectedAIProviderProvider).getApiKey();
      if (_useGeminiLive && key != null && key.isNotEmpty) {
        final LiveVoiceSession session = await _newVoiceSession(key);
        _voiceLive = session;
        await session.start();
        return;
      }
    } catch (e) {
      // Fall back to the classic pipeline below.
      debugPrint('TEXO live api unavailable: $e');
      await _voiceLive?.stop();
      _voiceLive = null;
    }
    await orchestrator.startSession();
    // The old live-mode code may have registered its own overlay handler or
    // shown the pill while the app is visible: take both back.
    _overlay.rebind();
    await _overlay.syncVisibility();
  }

  Future<void> _handleScreenCaption(String rawText) async {
    if (!_translateOn) return;

    final String source = rawText.trim();
    if (source.isEmpty || source == _lastCaptionSource) return;
    _lastCaptionSource = source;
    final int requestId = ++_translationGeneration;

    try {
      final provider = _c.read(selectedAIProviderProvider);
      final String modelId = provider.supportedModels.isNotEmpty
          ? provider.supportedModels.first
          : 'default';
      final response = await provider.complete(
        AIRequest(
          prompt: 'Translate this visible video subtitle into natural '
              'Sorani Kurdish (Central Kurdish). Preserve the meaning and '
              'tone. Output only the translation, with no explanation.\n\n'
              'Subtitle: $source',
          agentConfig: AgentConfig.defaultConfig.copyWith(
            id: 'subtitle_translation',
            name: 'Subtitle Translation',
            description: 'Translate visible video captions into Sorani.',
            systemPrompt: 'You are a subtitle translation engine. Translate '
                'into natural Sorani Kurdish (Central Kurdish), using Kurdish '
                'Arabic script. Output only the translated text.',
            modelId: modelId,
            temperature: 0.2,
            maxTokens: 256,
          ),
          temperature: 0.2,
          maxTokens: 256,
        ),
      );

      if (!_translateOn || requestId != _translationGeneration) return;
      final String translated = response.text.trim();
      if (translated.isEmpty) return;

      _translatedSubtitle = translated;
      _pushTranslationOverlay();
      _subtitleClearTimer?.cancel();
      _subtitleClearTimer = Timer(const Duration(seconds: 5), () {
        if (requestId != _translationGeneration) return;
        _translatedSubtitle = '';
        _pushTranslationOverlay();
      });
    } catch (_) {
      // Translation failures must not interrupt Live Mode.
    }
  }

  void _pushTranslationOverlay() {
    _overlay.push(<String, Object?>{
      'trans': _translateOn,
      'translatedSubtitle': _translatedSubtitle,
    });
  }

  /// Until real microphone / TTS levels are connected, the level is a gentle
  /// speech-like envelope that depends on the live-mode state.
  void _tickLevel() {
    final double t = _sw.elapsedMilliseconds / 1000.0;
    final LiveMode m = _live.mode.value;
    final double phr = math.pow(math.max(0.0, math.sin(t * 0.85)), 0.7).toDouble();
    final double syl = 0.5 + 0.5 * math.sin(t * 6.3 + math.sin(t * 1.7) * 2);
    double v;
    if (_voiceLive != null) {
      v = _voiceLevel;
    } else if (m == LiveMode.speaking) {
      final bool real = DateTime.now().millisecondsSinceEpoch - _ttsAt < 300;
      v = real ? 0.10 + 0.85 * _ttsLevel : 0.12 + 0.75 * phr * (0.40 + 0.60 * syl);
    } else if (m == LiveMode.thinking) {
      v = 0.10 + 0.04 * math.sin(t * 2);
    } else {
      v = 0.08 + 0.05 * math.sin(t * 1.3);
    }
    _live.level.value = v;
    if (++_ovTick % 5 == 0) _pushOverlay();
  }

  @override
  Future<void> stopLive() => _serial(_stopLive);

  Future<void> _stopLive() async {
    await _voiceLive?.stop();
    _voiceLive = null;
    unawaited(cancelCurrent());
    ++_translationGeneration;
    _subtitleClearTimer?.cancel();
    _reactTimer?.cancel();
    _sleeping = false;
    _translatedSubtitle = '';
    _liveRunning = false;
    _levelTimer?.cancel();
    _levelTimer = null;
    _liveSub?.close();
    _liveSub = null;
    await _partialSub?.cancel();
    _partialSub = null;
    _resetTypewriter();
    _live.level.value = 0;
    await _cam.stop();
    await _overlay.stop();
    await _ttsSub?.cancel();
    _ttsSub = null;
    _bargeSet(false);
    try {
      await _c.read(liveModeOrchestratorProvider).stopSession();
    } catch (_) {}
    _overlayOnly = false;
    _overlay.forceVisible = false;
    // A spoken Kurdish "quiet" / "sleep" command: show the matching face.
    final String? pending = _pendingReaction;
    _pendingReaction = null;
    if (pending == 'sleep') {
      _sleeping = true;
      unawaited(_showReaction(_pickReaction('sleep'), hold: const Duration(minutes: 10)));
    } else if (pending == 'quiet') {
      unawaited(_showReaction(_pickReaction('quiet'), hold: const Duration(seconds: 3)));
    }
    // Back to waiting for "texo" once the microphone is free.
    Future<void>.delayed(const Duration(milliseconds: 900), _tryStartWake);
  }

  // Every state has several faces; the face changes every few seconds and never
  // repeats the one before. While the assistant speaks, the face follows the mood
  // of what it is saying.
  static const Map<String, List<String>> _faces = <String, List<String>>{
    'listening': <String>['\u{1F642}', '\u{1F60A}', '\u{1F60C}', '\u{1F442}'],
    'thinking': <String>['\u{1F914}', '\u{1F9D0}', '\u{1F4AD}', '\u{1F928}'],
    'greet': <String>['\u{1F44B}', '\u{1F604}', '\u{1F917}', '\u{1F64C}'],
    'thanks': <String>['\u{1F970}', '\u{1F60A}', '\u{1F64F}', '\u{1F60C}'],
    'sorry': <String>['\u{1F605}', '\u{1F648}', '\u{1F614}', '\u{1F97A}'],
    'funny': <String>['\u{1F602}', '\u{1F923}', '\u{1F606}', '\u{1F61C}'],
    'happy': <String>['\u{1F60D}', '\u{1F973}', '\u{1F929}', '\u{1F60E}'],
    'ask': <String>['\u{1F914}', '\u{1F603}', '\u{1F9D0}', '\u{1F642}', '\u{1F644}'],
    'info': <String>['\u{1F604}', '\u{1F603}', '\u{1F642}', '\u{1F60E}', '\u{1F4A1}', '\u{1F913}'],
  };
  String _faceKey = '';
  int _faceSlot = -1;
  String _faceNow = '';

  String _face(String key, int slotMs) {
    final int slot = DateTime.now().millisecondsSinceEpoch ~/ slotMs;
    if (_faceKey == key && _faceSlot == slot && _faceNow.isNotEmpty) return _faceNow;
    final List<String> pool = _faces[key] ?? _faces['info']!;
    final List<String> opts = pool.where((String e) => e != _faceNow).toList();
    _faceKey = key;
    _faceSlot = slot;
    _faceNow = opts[(slot * 31 + key.length) % opts.length];
    return _faceNow;
  }

  String _moodOf(String t) {
    final String s = t.trimRight();
    if (RegExp(r'سڵاو|بەخێر|چۆنی|hello', caseSensitive: false).hasMatch(s)) return 'greet';
    if (RegExp(r'سوپاس|thank', caseSensitive: false).hasMatch(s)) return 'thanks';
    if (RegExp(r'ببورە|نەمتوانی|ناتوانم|هەڵە|sorry', caseSensitive: false).hasMatch(s)) return 'sorry';
    if (RegExp(r'هاهاها|ها ها|پێکەنین|گاڵتە|joke').hasMatch(s)) return 'funny';
    if (RegExp(r'ئافەرین|زۆر باشە|سەرکەوتوو|دڵخۆش|خۆشحاڵ').hasMatch(s)) return 'happy';
    if (s.endsWith('\u061F') || s.endsWith('?')) return 'ask';
    return 'info';
  }

  String _emoji(LiveMode m) {
    if (_emojiOverride != null && DateTime.now().millisecondsSinceEpoch < _emojiUntil) {
      return _emojiOverride!;
    }
    if (m == LiveMode.thinking) return _face('thinking', 2600);
    if (m == LiveMode.speaking) return _face(_moodOf(_lastAi), 3200);
    return _face('listening', 4200);
  }

  int _liveStartedAtMs = 0;

  void _pushOverlay() {
    final LiveMode m = _live.mode.value;
    final double level = (_live.level.value * 20).round() / 20.0;
    final String emoji = _emoji(m);
    final int now = DateTime.now().millisecondsSinceEpoch;
    final String key = '$m|$level|$emoji|$initialLang|$_lastYou|$_lastAi|'
        '$_translateOn|$_translatedSubtitle';
    // Only talk to the native overlay when something changed (plus a
    // keep-alive once a second): far fewer platform-channel calls.
    if (key == _lastPushKey && now - _lastPushAt < 1000) return;
    _lastPushKey = key;
    _lastPushAt = now;
    _overlay.push(<String, Object?>{
      'mode': m == LiveMode.thinking ? 'thinking' : (m == LiveMode.speaking ? 'speaking' : 'listening'),
      'level': level,
      'emoji': emoji,
      'lang': initialLang,
      'you': _lastYou,
      'ai': _lastAi,
      'trans': _translateOn,
      'translatedSubtitle': _translatedSubtitle,
      if (_liveRunning && _liveStartedAtMs > 0) 'liveStartMs': _liveStartedAtMs,
    });
  }

  /// The toggles (mic, mute, subtitles) are only sent when they change: the
  /// native overlay owns them while the user taps its buttons.
  void _pushFlags() {
    _overlay.push(<String, Object?>{
      'micOff': _micOff,
      'muted': _muted,
      'subs': _subs,
      'trans': _translateOn,
      'translatedSubtitle': _translatedSubtitle,
    });
  }

  void _onOverlayAction(String action) {
    final int eq = action.indexOf('=');
    final String name = eq >= 0 ? action.substring(0, eq) : action;
    final bool? value = eq >= 0 ? action.substring(eq + 1) == '1' : null;
    switch (name) {
      case 'close':
        _live.active.value = false;
        stopLive();
        break;
      case 'mic':
        // Real switch: off = the assistant does not listen at all.
        _micOff = value ?? !_micOff;
        unawaited(_c.read(liveModeOrchestratorProvider).setMicPaused(_micOff));
        _pushFlags();
        break;
      case 'mute':
        _muted = value ?? !_muted; // best effort: speech is stopped whenever the assistant starts talking
        _c.read(liveModeOrchestratorProvider).speechMuted = _muted;
        if (_muted) _c.read(voiceServiceImplProvider).stopSpeaking();
        _pushFlags();
        break;
      case 'subs':
        _subs = value ?? !_subs;
        _pushFlags();
        break;
      case 'translate':
        _translateOn = value ?? !_translateOn;
        ++_translationGeneration;
        _lastCaptionSource = '';
        _subtitleClearTimer?.cancel();
        if (!_translateOn) _translatedSubtitle = '';
        unawaited(_c.read(liveModeOrchestratorProvider).setScreenTranslation(_translateOn));
        _pushFlags();
        _pushOverlay();
        break;
      default:
        break; // translate / guide / tray_open / tray_close / hide / show: later
    }
  }

  @override
  ValueListenable<bool> get cameraActive => _cam.active;

  @override
  Future<void> setCamera(bool on) async {
    if (on && _voiceLive != null) {
      // Camera questions still use the classic pipeline.
      await _voiceLive?.stop();
      _voiceLive = null;
      await _c.read(liveModeOrchestratorProvider).startSession();
    }
    await (on ? _cam.start() : _cam.stop());
  }

  @override
  Future<void> switchCamera() => _cam.switchCamera();

  @override
  Widget? buildCameraPreview() => _cam.preview();

  // ---- first-run permissions ---------------------------------------------------

  static const MethodChannel _sysCh = MethodChannel('com.texo.texo/floating_texo_overlay');
  static const MethodChannel _sttCh = MethodChannel('com.texo.texo/stt');

  /// Ends the running recording now (the user finished speaking).
  Future<void> _finishUtterance() async {
    try {
      await _sttCh.invokeMethod<Object?>('finish');
    } catch (_) {}
  }

  @override
  List<UiPermissionItem> get permissionItems => const <UiPermissionItem>[
        UiPermissionItem(
          id: 'mic',
          icon: Icons.mic_none,
          titleKu: 'مایکرۆفۆن',
          titleEn: 'Microphone',
          bodyKu: 'بۆ ئەوەی گوێم لە دەنگت بێت و لێت تێبگەم.',
          bodyEn: 'So I can hear you and understand you.',
        ),
        UiPermissionItem(
          id: 'notifications',
          icon: Icons.notifications_none,
          titleKu: 'ئاگادارکردنەوە',
          titleEn: 'Notifications',
          bodyKu: 'بۆ ئەلارم و ئاگادارکردنەوەکان، و بۆ ئەوەی ئۆڤەرلای TEXO بتوانێت کار بکات.',
          bodyEn: 'For alarms and reminders, and so the TEXO overlay can run.',
        ),
        UiPermissionItem(
          id: 'location',
          icon: Icons.location_on_outlined,
          titleKu: 'شوێن',
          titleEn: 'Location',
          bodyKu: 'بۆ ئەوەی بزانم لە کوێیت و ڕێنماییت بکەم.',
          bodyEn: 'So I know where you are and can guide you.',
        ),
        UiPermissionItem(
          id: 'nearby',
          icon: Icons.bluetooth_searching,
          titleKu: 'ئامێرە نزیکەکان',
          titleEn: 'Nearby devices',
          bodyKu: 'بۆ پەیوەندیکردن بە بلوتوس و ئامێرە نزیکەکان.',
          bodyEn: 'To connect to Bluetooth and nearby devices.',
        ),
        UiPermissionItem(
          id: 'audio',
          icon: Icons.music_note_outlined,
          titleKu: 'مۆسیقا و دەنگ',
          titleEn: 'Music and audio',
          bodyKu: 'بۆ ئەوەی بتوانم دەنگ و مۆسیقا بخوێنمەوە و بیانگێڕمەوە.',
          bodyEn: 'So I can play and read audio and music.',
        ),
        UiPermissionItem(
          id: 'camera',
          icon: Icons.photo_camera_outlined,
          titleKu: 'کامێرا',
          titleEn: 'Camera',
          bodyKu: 'بۆ ئەوەی ئەوەی دەیبینیت ببینم و ڕوونی بکەمەوە.',
          bodyEn: 'So I can see what you show me and explain it.',
        ),
        UiPermissionItem(
          id: 'overlay',
          icon: Icons.layers_outlined,
          titleKu: 'پەنجەرەی سەر ئەپەکان',
          titleEn: 'Display over other apps',
          bodyKu: 'بۆ ئەوەی کاتێک لە ئەپێکی تر دەبیت، TEXO بەسەر شاشەکەتەوە دەربکەوێت. لە لیستەکەدا TEXO هەڵبژێرە و چالاکی بکە.',
          bodyEn: 'So TEXO can appear on top of other apps. Pick TEXO in the list and switch it on.',
        ),
        UiPermissionItem(
          id: 'accessibility',
          icon: Icons.touch_app_outlined,
          titleKu: 'دەستڕاگەیشتن بە شاشە',
          titleEn: 'Screen access',
          bodyKu: 'بۆ ئەوەی ئەپەکان بکەمەوە، شاشە بخوێنمەوە و لێدانەکان بۆت بکەم. لە لیستەکەدا TEXO هەڵبژێرە و چالاکی بکە. ئەگەر خۆڵەمێشی بوو: زانیاری ئەپ ← سێ خاڵ ← Allow restricted settings.',
          bodyEn: 'So I can open apps, read the screen and tap for you. Pick TEXO in the list and switch it on. If it is greyed out: App info > three dots > Allow restricted settings.',
        ),
        UiPermissionItem(
          id: 'battery',
          icon: Icons.battery_charging_full,
          titleKu: 'کارکردن لە پاشبنەما',
          titleEn: 'Keep running',
          bodyKu: 'بۆ ئەوەی سیستەم TEXO دانەخات کاتێک ئەپەکە نایەتە سەر شاشە. ئەگەر پرسیاری کرد: ڕێگەپێدان (Allow).',
          bodyEn: 'So the system does not stop TEXO while it is in the background. Tap Allow when asked.',
        ),
      ];

  @override
  Future<bool> permissionGranted(String id) async {
    switch (id) {
      case 'mic':
        return Permission.microphone.isGranted;
      case 'notifications':
        return Permission.notification.isGranted;
      case 'camera':
        return Permission.camera.isGranted;
      case 'location':
        return Permission.locationWhenInUse.isGranted;
      case 'nearby':
        return Permission.bluetoothConnect.isGranted;
      case 'audio':
        return Permission.audio.isGranted;
      case 'overlay':
        final Object? ro = await _sysCh.invokeMethod<Object?>('hasPermission');
        return ro is Map && ro['granted'] == true;
      case 'accessibility':
        final Object? ra = await _sysCh.invokeMethod<Object?>('isAccessibilityEnabled');
        return ra == true;
      case 'battery':
        return Permission.ignoreBatteryOptimizations.isGranted;
    }
    return false;
  }

  @override
  Future<void> requestPermission(String id) async {
    switch (id) {
      case 'mic':
        await Permission.microphone.request();
        break;
      case 'notifications':
        await Permission.notification.request();
        break;
      case 'camera':
        await Permission.camera.request();
        break;
      case 'location':
        await Permission.locationWhenInUse.request();
        break;
      case 'nearby':
        await Permission.bluetoothConnect.request();
        break;
      case 'audio':
        await Permission.audio.request();
        break;
      case 'overlay':
        await _sysCh.invokeMethod<Object?>('requestPermission');
        break;
      case 'accessibility':
        await _sysCh.invokeMethod<Object?>('openAccessibilitySettings');
        break;
      case 'battery':
        await Permission.ignoreBatteryOptimizations.request();
        break;
    }
  }

  @override
  Future<bool> needsOnboarding() async =>
      _c.read(sharedPreferencesProvider).getBool('texo_onboarded') != true;

  @override
  Future<void> finishOnboarding() async {
    await _c.read(sharedPreferencesProvider).setBool('texo_onboarded', true);
  }

  @override
  ValueListenable<bool> get torchOn => _cam.torchOn;

  @override
  ValueListenable<bool> get cameraIsFront => _cam.isFront;

  @override
  Future<void> toggleTorch() => _cam.toggleTorch();

  @override
  Future<void> toggleMic() async {
    final LiveVoiceSession? session = _voiceLive;
    if (session == null) return _finishUtterance();
    session.muted = !session.muted;
    _live.caption.value = session.muted ? 'مایک کوژاوەیە' : '';
  }

  double _voiceLevel = 0;

  Future<LiveVoiceSession> _newVoiceSession(String key) async {
    final String? translate = await TranslateMode.target();
    final String extra = translate == null
        ? ''
        : '\nTranslation mode is on: translate everything the user says into $translate '
            'and say only the translation.';
    return LiveVoiceSession(
      apiKey: key,
      systemInstruction: '${liveSystemPromptWith(null)}'
          '\nکاتی ئێستا: ${DateTime.now()}. بۆ کاری سەر مۆبایل phone_task بەکاربهێنە.$extra',
      onPhoneTask: (String request) async {
        final AgentContext ctx = AgentContext(
          agentConfig: _c.read(agentConfigProvider),
          conversationHistory: <Map<String, String>>[],
          maxSteps: 10,
        );
        AgentResult? result = await phoneControlHook?.call(request, ctx);
        result ??= await _c.read(agentEngineProvider).run(userInput: request, context: ctx);
        return result.response ?? 'failed';
      },
      onEnd: stopLive,
      onPhase: (LivePhase phase) {
        _live.mode.value = switch (phase) {
          LivePhase.listening => LiveMode.listening,
          LivePhase.thinking => LiveMode.thinking,
          LivePhase.speaking => LiveMode.speaking,
        };
      },
      onLevel: (double v) => _voiceLevel = v,
      onUserText: (String t) {
        _lastYou = t;
        _live.caption.value = t;
        _pushOverlay();
      },
      onReplyText: (String t) {
        _lastAi = t;
        _live.caption.value = t;
        _pushOverlay();
      },
      onLost: () async {
        // The connection dropped: carry on with the classic pipeline.
        await _voiceLive?.stop();
        _voiceLive = null;
        if (_liveRunning) await _c.read(liveModeOrchestratorProvider).startSession();
      },
    );
  }
}

/// A plain page that hosts one of the old settings sections.
class TexoExtraPage extends StatelessWidget {
  const TexoExtraPage({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    );
  }
}
