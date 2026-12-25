/// live_mode_orchestrator.dart
/// AURA Assistant – P0 Remediation: Live Mode Orchestrator
///
/// Core state machine: IDLE→LISTENING→PROCESSING→SPEAKING→LISTENING cycle.
///
/// CRITICAL FIXES:
/// 1. TTS feedback loop prevention: stop STT before TTS, restart after TTS completion.
/// 2. Real TTS completion callback: uses awaitSpeakCompletion(true) → speak() resolves after speech.
/// 3. Duplicate request prevention: generation token + finalResult filter.
/// 4. Race condition prevention: session generation guards all state transitions.
/// 5. Bounded retry: max 3 consecutive errors → auto-stop.
///
/// NEVER uses timers for TTS completion — relies on VoiceService.speak() await.
library;
import '../vision/live_detect.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../live/live_greeting.dart';
import '../briefing/news_service.dart';
import '../briefing/news_search.dart';
import '../briefing/device_briefing.dart';
import '../briefing/notif_digest.dart';
import '../briefing/weather_service.dart';
import 'translate_mode.dart';
import '../voice/speech_recognition_impl.dart';
import '../phone_agent/phone_control_processor.dart';
import '../live/live_prompt.dart';

import '../phone_agent/debug_toast.dart';
import 'dart:async';

import '../../services/voice/voice_service.dart'
    show VoiceService;
import 'agent_processor.dart';
import '../agent/agent_context.dart';
import '../agent/agent_result.dart';
import '../agent/tool_intent.dart';
import '../phone_agent/phone_control_hook.dart';
import "../media/clipboard_link_prompt.dart";

import '../../domain/entities/agent_config.dart';
import '../tts/vekol_tts_service.dart';
import '../../services/memory/memory_service.dart';
import 'live_mode_state.dart';
import '../../core/errors/result.dart';
import '../floating_aura/floating_aura_overlay_position.dart';
import '../floating_aura/floating_aura_service.dart';
import '../screen_capture/screen_capture_result.dart';
import '../screen_capture/screen_capture_service.dart';
import '../screen_understanding/screen_understanding_service.dart';
import '../screen_understanding/screen_understanding_result.dart';

/// Callback for Live Mode state changes (for UI updates).
typedef LiveModeStateCallback = void Function(LiveModeState state);

/// Callback for recognized user text (for chat display).
typedef LiveModeRecognizedCallback = void Function(String text);

/// Callback for AI response text (for chat display).
typedef LiveModeResponseCallback = void Function(String text);
typedef LiveModeScreenCaptionCallback = void Function(String text);

/// Orchestrates the continuous Live Mode voice cycle.
///
/// Flow:
/// 1. User activates Live Mode → IDLE→LISTENING
/// 2. STT recognizes final result → LISTENING→PROCESSING
/// 3. AgentProcessor processes input → PROCESSING→SPEAKING
/// 4. TTS speaks response, await resolves → SPEAKING→LISTENING
/// 5. Cycle continues until user stops or error limit reached.
// ── Spoken Sorani "rest" commands ─────────────────────────────────────────
//
// Short imperative phrases ("بێدەنگ بە", "بخەوە", "شەو باش") end the session
// instead of being answered. Long sentences are never treated as commands.

/// Which rest command was spoken.
enum VoiceRestCommand { quiet, sleep, wake, run }

const List<String> _kuQuietPhrases = <String>[
  "خۆت بگوژێنەوە", "خۆت بکوژێنەوە", "خوات لەگەڵ", "خوا لەگەڵ", "خواحافیز", "خوا حافیز", "خواحافیزی", "سەلامەت بە", "ئەوەندە بەسە",
  "ئیشم پێت نەما", "کاری تۆ تەواو بوو", "خۆت ناچالاک بکە", "بڕۆ بۆ لای ئیشی خۆت", "بڕۆ بۆ ئیشی خۆت",
  'بێدەنگ بە', 'بێدەنگ', 'بێ دەنگ بە', 'بێ دەنگ', 'کپ بە', 'ئارام بە', 'ساکت بە',
  'دەنگ مەکە', 'قسە مەکە', 'هیچ مەڵێ',
];
const List<String> _kuWakePhrases = <String>['هەڵسە', 'هەستە', 'بەخەبەر بە', 'بێدار بە', 'هەڵبسە'];
const List<String> _kuRunPhrases = <String>['ڕاکە', 'ڕا بکە', 'ڕابکە'];
const List<String> _kuSleepPhrases = <String>[
  "بنوو", "بنو", "بخەوە", "بخەو", "بچۆ بخەوە", "بچۆ بنوو", "شەو باش", "شەوباش",
  "بخەوەرەوە", "ئەخەوم", "من دەخەوم", "دەچم بخەوم",
];

/// Unifies the Arabic / Persian letter variants speech recognition may produce.
String _normalizeKu(String s) {
  final String t = s
      .replaceAll(RegExp('[\u200c\u200d\u064B-\u065F\u0670]'), '')
      .replaceAll('\u064A', '\u06CC') // ي -> ی
      .replaceAll('\u0649', '\u06CC') // ى -> ی
      .replaceAll('\u0643', '\u06A9') // ك -> ک
      .replaceAll('\u0647', '\u06D5') // ه -> ە
      .replaceAll(RegExp(r'[.,!?\u061F\u060C\u061B:;"\u201C\u201D\u00AB\u00BB()\-]'), ' ')
      .toLowerCase();
  return t.replaceAll(RegExp(r'\s+'), ' ').trim();
}

VoiceRestCommand? _restCommandOf(String text) {
  final List<String> tokens =
      _normalizeKu(text).split(' ').where((String t) => t.isNotEmpty).toList();
  tokens.removeWhere(const <String>{"باشە", "ئێستا", "تکایە", "سەرۆک", "گەورەم", "مامە", "لالە", "تێکسۆ", "تێکسو", "تێکسە"}.contains);
  if (tokens.isEmpty || tokens.length > 5) return null; // a sentence, not a command
  bool has(List<String> phrases) {
    for (final String p in phrases) {
      final List<String> pt = _normalizeKu(p).split(' ');
      for (int i = 0; pt.length == tokens.length && i + pt.length <= tokens.length; i++) {
        bool ok = true;
        for (int j = 0; j < pt.length; j++) {
          if (tokens[i + j] != pt[j]) {
            ok = false;
            break;
          }
        }
        if (ok) return true;
      }
    }
    return false;
  }

  if (has(_kuSleepPhrases)) return VoiceRestCommand.sleep;
  if (has(_kuQuietPhrases)) return VoiceRestCommand.quiet;
  if (has(_kuWakePhrases)) return VoiceRestCommand.wake;
  if (has(_kuRunPhrases)) return VoiceRestCommand.run;
  return null;
}

class LiveModeOrchestrator {
  String? _pendingLink;
  DateTime? _pendingNewsAt;
  DateTime? _pendingLinkAt;

  LiveModeOrchestrator({
    required VoiceService voiceService,
    required AgentProcessor agentProcessor,
    required MemoryService memoryService,
    required FloatingAuraService floatingAuraService,
    required ScreenCaptureService screenCaptureService,
    required ScreenUnderstandingService screenUnderstandingService,
    List<String>? exitCommands,
    Duration? inactivityTimeout,
    Duration? rePromptGrace,
  })  : _voiceService = voiceService,
        _agentProcessor = agentProcessor,
        _memoryService = memoryService,
        _floatingAuraService = floatingAuraService,
        _screenCaptureService = screenCaptureService,
        _screenUnderstandingService = screenUnderstandingService,
        _exitCommands = exitCommands ?? _defaultExitCommands,
        _inactivityTimeout = inactivityTimeout,
        _rePromptGrace = rePromptGrace ?? const Duration(seconds: 8) {
    _floatingAuraService.setOverlayActionHandler((action) {
      if (action == 'endCall') {
        unawaited(stopSession());
      }
    });
  }

  final VoiceService _voiceService;
  final AgentProcessor _agentProcessor;
  final MemoryService _memoryService;
  final FloatingAuraService _floatingAuraService;
  final ScreenCaptureService _screenCaptureService;
  final ScreenUnderstandingService _screenUnderstandingService;
  LiveModeScreenCaptionCallback? onScreenCaption;

  StreamSubscription<CapturedFrame>? _screenFrameSub;
  bool _screenAnalysisInFlight = false;

  /// Phrases that explicitly end the voice session when heard while
  /// LISTENING. Matched case-insensitively as a substring of the final
  /// recognition, so "okay, stop aura" also ends the session. Covers the
  /// Kurdish Sorani exit command plus common English equivalents.
  final List<String> _exitCommands;

  /// Default localized + English exit commands. Kept as a const so the
  /// zero-config constructor keeps the assistant's advertised behaviour.
  static const List<String> _defaultExitCommands = <String>[
    // Kurdish Sorani
    'خۆت ناچالاک بکە',
    'ناچالاک بکە',
    'بەس بکە',
    'ماڵئاوا تێکسۆ',
    'ماڵئاوا',
    'کۆتایی',
    // English
    'stop aura',
    'goodbye aura',
    'goodbye',
    'that\'s all',
    'thats all',
    'stop listening',
  ];

  /// When non-null, the session ends after this much silence in LISTENING
  /// (with one gentle re-prompt first). null disables the timeout entirely
  /// so existing callers/tests are unaffected.
  final Duration? _inactivityTimeout;

  /// Extra grace period granted after the single gentle re-prompt before
  /// the session actually ends on continued silence.
  final Duration _rePromptGrace;

  Timer? _inactivityTimer;
  bool _rePromptGiven = false;

  bool _micPaused = false;

  /// True = answers are shown as text only, nothing is spoken.
  bool speechMuted = false;

  /// Overlay mic button: really stops / resumes listening.
  Future<void> setMicPaused(bool paused) async {
    _micPaused = paused;
    if (paused) {
      _cancelInactivityTimer();
      try {
        await _voiceService.stopListening();
      } catch (_) {}
    } else if (_state == LiveModeState.listening && !_isProcessingRequest) {
      await _startListening(_generation);
    }
  }

  /// Overlay translate button: starts / stops reading the screen captions.
  Future<void> setScreenTranslation(bool on) async {
    try {
      if (on) {
        await _startScreenUnderstanding();
      } else {
        await _stopScreenUnderstanding();
      }
    } catch (_) {}
  }

  LiveModeState _state = LiveModeState.idle;
  int _generation = 0;
  String? _currentSessionId;
  String? _currentConversationId;

  /// Consecutive error counter — auto-stop after [_maxConsecutiveErrors].
  int _consecutiveErrors = 0;
  static const int _maxConsecutiveErrors = 3;

  /// Returns true when the transcript has strong evidence of Sorani.
  /// This is intentionally conservative because the STT model is Sorani-only
  /// and may produce Arabic-script text for unsupported languages.
  bool _looksLikeSorani(String text) {
    final normalized = text.trim().toLowerCase();
    if (normalized.isEmpty) return false;

    // Characters that strongly distinguish Sorani from standard Arabic text.
    const strongMarkers = <String>[
      'ە',
      'ێ',
      'ۆ',
      'ڕ',
      'ڵ',
      'ڤ',
    ];

    // Common Sorani words/particles. These are used as supporting evidence,
    // not as the only signal.
    const commonWords = <String>[
      'بە',
      'لە',
      'دە',
      'ئە',
      'ئەم',
      'ئەو',
      'چی',
      'چۆن',
      'کە',
      'تۆ',
      'من',
      'ئێمە',
      'ئێستا',
      'بۆ',
      'لەگەڵ',
      'دەکەم',
      'دەکەیت',
      'دەتوانم',
      'دەتوانیت',
      'تکایە',
      'باشە',
      'ناتوانم',
    ];

    var strongCount = 0;
    for (final marker in strongMarkers) {
      if (normalized.contains(marker)) {
        strongCount++;
      }
    }

    if (strongCount >= 1) return true;

    final words = normalized
        .split(RegExp(r'[\s،؛؟,.!?]+'))
        .where((word) => word.isNotEmpty)
        .toSet();

    var commonWordCount = 0;
    for (final word in commonWords) {
      if (words.contains(word)) {
        commonWordCount++;
      }
    }

    // A single generic Arabic-script word is not enough.
    return commonWordCount >= 2;
  }

  /// This gate is used only for normal Live Mode conversation; wake-word
  /// detection is handled separately and remains language-independent.
  /// Whether a request is currently in-flight to prevent duplicates.
  bool _isProcessingRequest = false;

  /// Stream controller for state changes.
  final _stateController = StreamController<LiveModeState>.broadcast();

  /// Callbacks for UI updates.
  LiveModeStateCallback? onStateChanged;
  LiveModeRecognizedCallback? onUserRecognized;
  LiveModeResponseCallback? onAIResponse;

  /// Fired once when the session ends for a reason OTHER than an explicit
  /// [stopSession] call — i.e. a spoken exit command or the inactivity
  /// timeout. Lets the coordinator/UI dismiss the assistant pill and return
  /// to IDLE. The [String] is a short machine reason ('exit_command' |
  /// 'inactivity_timeout').
  void Function(String reason)? onSessionEnded;

  /// The answer so far, while it is still arriving (for the live caption).
  LiveModeResponseCallback? onAIPartial;

  /// Set by the app: streams a plain chat answer. Returns the full text, or null
  /// when streaming is not possible (the normal engine is used then).
  Future<String?> Function(
    String text,
    List<Map<String, dynamic>> history,
    void Function(String soFar) onPartial,
    void Function(String sentence) onSentence,
  )? chatStreamer;

  /// A spoken "wake up" / "run" command: the pill reacts, the session goes on.
  void Function(VoiceRestCommand command)? onRestCommand;

  /// Current Live Mode state.
  LiveModeState get state => _state;

  /// Alias for state (backward compat with test expectations).
  LiveModeState get currentState => _state;

  /// Stream of state changes for UI.
  Stream<LiveModeState> get stateStream => _stateController.stream;

  /// Whether a Live session is currently active.
  bool get isActive => _state.isActive;

  /// Current session ID (null when idle).
  String? get currentSessionId => _currentSessionId;

  /// Current conversation ID for persistence.
  String? get currentConversationId => _currentConversationId;

  void _setState(LiveModeState newState) {
    if (_state != newState) {
      _state = newState;
      _stateController.add(_state);
      onStateChanged?.call(_state);
    }
  }

  /// Check if a generation is still current.
  bool _isCurrentGeneration(int gen) => gen == _generation;

  // ── Public API ──

  /// Start a Live Mode session.
  /// Returns the session, or null if cannot start.
  String? _lastSummary;
  String? _awayNote;
  String objectFindTargetLive = '';

  bool skipGreetingOnce = false;

  Future<LiveModeSession?> startSession() async {
    backgroundReport = _reportLater;
    final bool quick = skipGreetingOnce;
    skipGreetingOnce = false;
    if (_state != LiveModeState.idle) return null;

    _generation++;
    final gen = _generation;
    _currentSessionId = 'live_${DateTime.now().millisecondsSinceEpoch}_$gen';
    _micPaused = false;
    speechMuted = false;
    _consecutiveErrors = 0;
    _isProcessingRequest = false;

    // Time of day + how long the user has been away (for the persona).
    try {
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getInt('texo_last_live_ms');
      final now = DateTime.now();
      final hh = now.hour.toString().padLeft(2, '0');
      final mm = now.minute.toString().padLeft(2, '0');
      var note = 'کاتی ئێستا: $hh:$mm.';
      if (last != null) {
        final d = now.difference(DateTime.fromMillisecondsSinceEpoch(last));
        if (d.inHours >= 20) {
          final span =
              d.inDays >= 1 ? '${d.inDays} ڕۆژ' : '${d.inHours} کاتژمێر';
          note += ' بەکارهێنەر $span قسەی لەگەڵ نەکردووی. لە سەرەتای یەکەم وەڵامدا بە نزیکی و گاڵتە بیخەرە بەر کە دیار نەبووە.';
        }
      }
      _awayNote = note;
      await prefs.setInt('texo_last_live_ms', now.millisecondsSinceEpoch);
    } catch (_) {}

    // Ensure we have a conversation for memory continuity.
    try {
      _lastSummary = await _memoryService.getLastSummary();
      _currentConversationId = await _memoryService.createConversation(
        title: 'دەنگی زیندوو',
        agentId: 'default',
      );
    } catch (e) {
      // If DB fails, use a transient ID so Live Mode still works.
      _currentConversationId =
          'transient_${DateTime.now().millisecondsSinceEpoch}';
    }

    _setState(LiveModeState.listening);

    // Load the voice model now so the first answer does not wait for it.
    // Text-to-speech first (the greeting needs it), then the speech
    // recogniser loads in the background while the greeting is playing.
    unawaited(VekolTtsService.instance
        .initialize()
        .then((_) => SpeechRecognitionServiceImpl.preload())
        .catchError((Object _) {}));

    // Show the floating overlay for wake-word/live sessions.
    // Overlay failure must never prevent Live Mode from starting.
    unawaited(() async { try {
      final perm = await _floatingAuraService.requestPermission();
      debugToast('TEXO overlay perm: ${perm.isFailure ? "DENIED/FAILED" : "OK"}');
      final shown = await _floatingAuraService.showOverlay(
        FloatingAuraOverlayPosition.defaults,
      );
      // ignore: avoid_print
      print('[TEXO OVERLAY] showOverlay -> $shown');
      debugToast('TEXO overlay show: ${shown.isFailure ? "FAILED" : "OK"} $shown');
    } catch (e) {
      // ignore: avoid_print
      print('[TEXO OVERLAY] error: $e');
      debugToast('TEXO overlay error: $e');
    } }());

    // Screen capture (the "Start recording or casting?" system dialog) is no
    // longer started with Live Mode: it is only asked for when a feature needs it.
    bool due = false;
    try {
      final SharedPreferences gp = await SharedPreferences.getInstance();
      final String slot = greetingSlot(DateTime.now());
      due = quick == false && gp.getString('greet.slot') != slot;
      if (due) await gp.setString('greet.slot', slot);
    } catch (_) {}
    // Greet by time of day before listening (no LLM).
    try {
      _setState(LiveModeState.speaking);
    } catch (_) {}
    try {
      if (_isCurrentGeneration(gen)) {
        if (due) await _voiceService.speak(liveGreeting(DateTime.now()), locale: 'ku');
      }
    } catch (_) {}
    try {
      final String? clipLink = await ClipboardLinkPrompt.peekNewLink();
      if (clipLink != null && _isCurrentGeneration(gen)) {
        _pendingLink = clipLink;
        _pendingLinkAt = DateTime.now();
        await _voiceService.speak("سەرۆک، لینکێکت کۆپی کردووە. بیکەمەوە؟", locale: "ku");
      }
    } catch (_) {}
    // Offer the news only after 3+ hours since the last Live ended.
    _pendingNewsAt = null;
    if (quick == false && _pendingLink == null && _isCurrentGeneration(gen)) {
      try {
        final SharedPreferences sp = await SharedPreferences.getInstance();
        final int last = sp.getInt('live.lastEnd') ?? 0;
        final DateTime now = DateTime.now();
        if (_isCurrentGeneration(gen) &&
            due) {
          final String weather = await WeatherService.instance
                  .briefing()
                  .timeout(const Duration(seconds: 20), onTimeout: () => null) ??
              'نەمتوانی کەشوهەوا بهێنم.';
          if (_isCurrentGeneration(gen)) {
            final String extra = await DeviceBriefing.note(last, withCalls: true);
            final String news = await _newsText();
            if (_isCurrentGeneration(gen)) await _voiceService.speak(news, locale: 'ku');
            if (_isCurrentGeneration(gen)) {
              await _voiceService.speak('$weather $extra'.trim(), locale: 'ku');
            }
            try {
              final List<NotifGroup> gs = await NotifDigest.allGroups(last);
              final String close = await NotifDigest.closeAlert();
              final String sum = NotifDigest.summaryOf(gs);
              final String say = '$close $sum'.trim();
              if (say.isNotEmpty && _isCurrentGeneration(gen)) {
                await _voiceService.speak(say, locale: 'ku');
              }
              if (await NotifDigest.enabled() == false) {
                final SharedPreferences np = await SharedPreferences.getInstance();
                if ((np.getBool('notif.asked') ?? false) == false) {
                  await np.setBool('notif.asked', true);
                  await _voiceService.speak(
                      'بۆ ئەوەی ئاگادارکردنەوەکانت بۆ بخوێنمەوە، مۆڵەتی ئاگادارکردنەوەکان بدە.',
                      locale: 'ku');
                  await NotifDigest.openSettings();
                }
              }
            } catch (_) {}
            if (_isCurrentGeneration(gen)) {
              await _startDigestAsk(gen);
            }
          }
        }
      } catch (_) {}
    }
    if (_isCurrentGeneration(gen)) _setState(LiveModeState.listening);
    await _startListening(gen);

    return LiveModeSession(
      sessionId: _currentSessionId!,
      generation: gen,
    );
  }

  /// Stop a Live Mode session — user-initiated.
  /// Cancels all pending work and returns to IDLE.
  Future<void> stopSession() async {
    _pendingNewsAt = null;
    _pendingLink = null;
    if (_currentSessionId != null) {
      try {
        final SharedPreferences sp = await SharedPreferences.getInstance();
        await sp.setInt('live.lastEnd', DateTime.now().millisecondsSinceEpoch);
      } catch (_) {}
    }
    _generation++; // Invalidate all pending callbacks.
    _cancelInactivityTimer();
    _rePromptGiven = false;
    await _voiceService.stopListening();
    await _voiceService.stopSpeaking();

    await _stopScreenUnderstanding();

    // Hide the floating overlay when Live Mode ends.
    try {
      await _floatingAuraService.hideOverlay();
    } catch (_) {
      // Overlay cleanup must never block Live Mode shutdown.
    }

    _isProcessingRequest = false;
    _currentSessionId = null;
    _setState(LiveModeState.idle);
  }

  /// Barge-in: the user started talking while AURA was SPEAKING.
  ///
  /// Interrupts the in-progress TTS via the SAME [VoiceService.stopSpeaking]
  /// (no second TTS engine). Stopping speech makes the awaited `speak()` in
  /// [_speakThenRestartListening] resolve, which then transitions the state
  /// machine back to LISTENING for the new request — reusing the existing
  /// cycle rather than duplicating it.
  ///
  /// Returns true if an interruption actually happened.
  ///
  /// NOTE: This is an explicit barge-in trigger (invoked by the UI's
  /// interrupt affordance or an external VAD). Fully automatic acoustic
  /// barge-in — keeping the mic open DURING TTS — is intentionally not done
  /// here because the pipeline stops STT before TTS to prevent the mic from
  /// re-ingesting AURA's own voice (no exposed hardware echo cancellation).
  /// That limitation is documented in the Phase 5 report.
  Future<bool> bargeIn() async {
    if (_state != LiveModeState.speaking) return false;
    try {
      await _voiceService.stopSpeaking();
    } catch (_) {
      // Non-fatal — the awaited speak() will still resolve and the cycle
      // will fall through to LISTENING.
    }
    return true;
  }

  // ── Exit-command + inactivity helpers ──

  /// Case-insensitive substring match against the configured exit commands.
  bool _isExitCommand(String text) {
    final normalized = text.toLowerCase().trim();
    if (normalized.isEmpty) return false;
    for (final cmd in _exitCommands) {
      final c = cmd.toLowerCase().trim();
      if (c.isNotEmpty && normalized.contains(c)) return true;
    }
    return false;
  }

  /// End the session for a non-user-button reason (exit command / timeout).
  static const List<String> _byePhrases = <String>[
    'خوات لەگەڵ گەورەم.',
    'باشە سەرۆک، خۆم دەکوژێنمەوە. بانگم بکە هەر کاتێک ویستت.',
    'چاوەڕێتم گەورەم، خوات لەگەڵ.',
  ];
  static const List<String> _nightByePhrases = <String>[
    'شەو باش مامە، لێرەم ئەگەر پێویستت بوو.',
    'دەستخۆش لالە، دەچم بخەوم. خوات لەگەڵ.',
  ];

  void _endSession(String reason) {
    final bool spoken = reason == 'sleep_command' ||
        reason == 'quiet_command' ||
        reason == 'exit_command';
    if (spoken) {
      final int hr = DateTime.now().hour;
      final List<String> pool = (reason == 'sleep_command' || hr >= 22 || hr < 3) ? _nightByePhrases : _byePhrases;
      final String bye = pool[DateTime.now().millisecondsSinceEpoch % pool.length];
      _generation++; // stop listening callbacks while we say goodbye
      _cancelInactivityTimer();
      _voiceService.stopListening().catchError((_) {});
      _voiceService.speak(bye, locale: 'ku').catchError((_) {}).whenComplete(() {
        _finishEndSession(reason);
      });
      return;
    }
    _finishEndSession(reason);
  }

  void _finishEndSession(String reason) {
    _generation++; // Invalidate pending callbacks.
    _cancelInactivityTimer();
    _rePromptGiven = false;
    _voiceService.stopListening().catchError((_) {});
    _voiceService.stopSpeaking().catchError((_) {});

    // Hide the floating overlay when the session ends by
    // spoken exit command or inactivity timeout.
    _floatingAuraService.hideOverlay().catchError((_) {});

    _isProcessingRequest = false;
    _currentSessionId = null;
    _setState(LiveModeState.idle);
    onSessionEnded?.call(reason);
  }

  void _cancelInactivityTimer() {
    _inactivityTimer?.cancel();
    _inactivityTimer = null;
  }

  /// Arm the silence timer for the current LISTENING window. On first
  /// expiry AURA gives ONE gentle spoken re-prompt and grants a grace
  /// window; on continued silence the session ends. Disabled when no
  /// [_inactivityTimeout] was configured.
  void _armInactivityTimer(int gen) {
    _cancelInactivityTimer();
    final timeout = _inactivityTimeout;
    if (timeout == null) return;
    _inactivityTimer = Timer(timeout, () => _onInactivity(gen));
  }

  Future<void> _onInactivity(int gen) async {
    if (!_isCurrentGeneration(gen)) return;
    if (_state != LiveModeState.listening) return;
    if (_isProcessingRequest) return;

    if (!_rePromptGiven) {
      // One gentle nudge, then keep listening for a grace window.
      _rePromptGiven = true;
      try {
        await _voiceService.stopListening();
        if (!_isCurrentGeneration(gen)) return;
        _setState(LiveModeState.speaking);
        await _voiceService.speak('هێشتا لێرەم، چیت پێویستە؟', locale: 'ku');
      } catch (_) {
        // Ignore — fall through to resume listening.
      }
      if (!_isCurrentGeneration(gen)) return;
      _setState(LiveModeState.listening);
      await _startListening(gen);
      // Grant grace: replace the freshly-armed timer with the grace window.
      _cancelInactivityTimer();
      _inactivityTimer = Timer(_rePromptGrace, () => _onInactivity(gen));
      return;
    }

    // Second consecutive silence — end the session.
    _endSession('inactivity_timeout');
  }


  Future<void> _startScreenUnderstanding() async {
    // Screen capture is opt-in: never open the MediaProjection dialog during Live.
    if (!_screenCaptureService.state.canCaptureFrames) {
      return;
    }

    await _screenFrameSub?.cancel();

    _screenFrameSub = _screenCaptureService.frameStream.listen(
      (frame) {
        if (_screenAnalysisInFlight) {
          return;
        }

        _screenAnalysisInFlight = true;

        _screenUnderstandingService.analyzeFrame(frame).then((result) {
          if (!result.isSuccess) return;
          final representation = result.value;
          if (representation == null) return;

          final captions = representation.textItems
              .where((item) =>
                  item.textType == TextType.caption &&
                  item.confidence >= 0.35)
              .map((item) => item.text.trim())
              .where((text) => text.isNotEmpty)
              .toList();

          if (captions.isNotEmpty) {
            onScreenCaption?.call(captions.join(' '));
          }
        }).catchError((Object _) {}).whenComplete(() {
          _screenAnalysisInFlight = false;
        });
      },
      onError: (_) {},
    );
  }

  Future<void> _stopScreenUnderstanding() async {
    await _screenFrameSub?.cancel();
    _screenFrameSub = null;
    _screenAnalysisInFlight = false;

    _screenUnderstandingService.cancel();

    if (_screenCaptureService.state.canCaptureFrames) {
      await _screenCaptureService.stopCapture();
    }
  }

  // ── Core Cycle ──

  /// Start listening with generation guard.
  /// Runs the same fast phone commands as the chat path. Returns the reply
  /// text when a command was handled, or null to let Gemini answer.
  AgentContext _fastContext() => AgentContext(
        agentConfig: const AgentConfig(
          id: 'live_fast', name: 'TEXO', description: 'live fast path',
          systemPrompt: '', modelId: 'default'),
        conversationHistory: const <Map<String, dynamic>>[],
        maxSteps: 10,
      );

  Future<String?> _tryFastLocal(String text) async {
    final hook = phoneControlHook;
    if (hook == null) return null;
    try {
      final r = await hook(text, _fastContext());
      return r?.response;
    } catch (_) {
      return null;
    }
  }

  Future<void> _startListening(int gen) async {
    if (!_isCurrentGeneration(gen)) return;
    if (_micPaused) return;

    try {
      await _voiceService.startListening(
        onRecognized: (text) {
          // CRITICAL: Only process final results to prevent duplicates.
          // VoiceServiceImpl currently fires onResult for every event.
          // We guard with _isProcessingRequest to prevent duplicate processing.
          if (!_isCurrentGeneration(gen)) { debugToast('LIVE: DROP stale-gen'); return; }
          if (_isProcessingRequest) { debugToast('LIVE: DROP busy'); return; }
          if (_state != LiveModeState.listening) { debugToast('LIVE: DROP state=$_state'); return; }
          debugToast('LIVE: ACCEPT');

          _isProcessingRequest = true;
          _onRecognizedFinal(gen, text);
        },
        locale: 'ckb_IQ',
      );
      // Session stays alive across turns; a silence timeout (if configured)
      // is the ONLY time-based path back to IDLE. TTS completion never ends
      // the session.
      _armInactivityTimer(gen);
    } catch (e) {
      if (!_isCurrentGeneration(gen)) return;
      _handleError(gen, 'STT start failed: $e');
    }
  }

  /// A sentence that was spoken together with the wake word ("hey texo, open
  /// YouTube") and transcribed afterwards: handled like any recognised speech.
  void injectUserText(String text) {
    if (_state != LiveModeState.listening || _isProcessingRequest) return;
    _onRecognizedFinal(_generation, text);
  }

  List<NotifGroup> _dgGroups = <NotifGroup>[];
  int _dgIdx = 0;
  String _dgStep = '';
  DateTime? _dgAt;

  Future<void> _startDigestAsk(int gen) async {
    try {
      
      _dgGroups = await NotifDigest.allGroups(0);
      _dgIdx = 0;
      await _askDigest(gen);
    } catch (_) {}
  }

  Future<void> _askDigest(int gen) async {
    if (_dgIdx >= _dgGroups.length) {
      _dgStep = '';
      _dgAt = null;
      return;
    }
    final NotifGroup g = _dgGroups[_dgIdx];
    _dgStep = 'who';
    if (_isCurrentGeneration(gen)) {
      await _voiceService.speak('سەبارەت بە ${g.app}، دەتەوێت بزانی کێ بوون؟', locale: 'ku');
    }
    _dgAt = DateTime.now();
  }

  Future<void> _digestReply(int gen, bool yes) async {
    try {
      await _voiceService.stopListening();
      if (_isCurrentGeneration(gen) == false) return;
      _setState(LiveModeState.speaking);
      final NotifGroup g = _dgGroups[_dgIdx];
      if (_dgStep == 'who') {
        if (yes) {
          await _voiceService.speak('${NotifDigest.who(g)}. دەتەوێت نامەکانیان بۆ بخوێنمەوە؟', locale: 'ku');
          _dgStep = 'read';
          _dgAt = DateTime.now();
        } else {
          _dgIdx++;
          await _askDigest(gen);
        }
      } else if (_dgStep == 'read') {
        if (yes) await _voiceService.speak(NotifDigest.readOut(g), locale: 'ku');
        _dgIdx++;
        await _askDigest(gen);
      }
    } catch (_) {}
    if (_isCurrentGeneration(gen) == false) return;
    _isProcessingRequest = false;
    _setState(LiveModeState.listening);
    await _startListening(gen);
  }

  Future<void> _reportLater(String msg) async {
    try {
      for (int i = 0; i < 240; i++) {
        if (_state == LiveModeState.idle) break;
        if (_state == LiveModeState.listening && _isProcessingRequest == false) break;
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (_state == LiveModeState.idle) {
        await _voiceService.speak(msg, locale: 'ku');
        return;
      }
      final int gen = _generation;
      _isProcessingRequest = true;
      await _voiceService.stopListening();
      _setState(LiveModeState.speaking);
      await _voiceService.speak(msg, locale: 'ku');
      if (_isCurrentGeneration(gen) == false) return;
      _isProcessingRequest = false;
      _setState(LiveModeState.listening);
      await _startListening(gen);
    } catch (_) {
      _isProcessingRequest = false;
    }
  }

  Future<String> _newsText() async {
    final String? found = await NewsSearch.brief();
    final List<NewsItem> items = found == null
        ? await NewsService.instance.fetchTop()
        : <NewsItem>[];
    String out = found ?? 'ببوورە، نەمتوانی هەواڵەکان بهێنم.';
    if (items.isNotEmpty) {
      final List<String>? tr = await newsTranslator?.call(items.map((NewsItem n) => n.title).toList());
      if (tr == null || tr.length != items.length) {
        out = 'ببوورە، نەمتوانی هەواڵەکان وەربگێڕم.';
      } else {
        final StringBuffer b = StringBuffer();
        for (var i = 0; i < items.length; i++) {
          b.writeln('${items[i].source}: ${tr[i]}.');
        }
        out = b.toString();
      }
    }
    final List<String> hot = await NewsService.instance.trends();
    final String trend = hot.isEmpty ? '' : 'لە Google ـی عێراق زۆرترین گەڕان لەسەر ئەمانەیە: ${hot.join('، ')}.';
    return '$out $trend';
  }

  /// Reads real RSS headlines; the model only translates them.
  Future<void> _readNews(int gen) async {
    try {
      await _voiceService.stopListening();
      if (_isCurrentGeneration(gen) == false) return;
      _setState(LiveModeState.speaking);
      Future<void> queue = Future<void>.value();
      void say(String t) {
        queue = queue.then((_) async {
          if (_isCurrentGeneration(gen)) await _voiceService.speak(t, locale: 'ku');
        }).catchError((Object _) {});
      }

      say('دەگەڕێم گەورەم.');
      final String? note = await NewsSearch.brief(onLine: say);
      say(note ?? await _newsText());
      say('چیت پێویستە؟');
      await queue;
    } catch (e) {
      debugToast('LIVE news error: $e');
    }
    if (_isCurrentGeneration(gen) == false) return;
    _isProcessingRequest = false;
    _setState(LiveModeState.listening);
    await _startListening(gen);
  }

  /// Called when STT produces a final recognition result.
  void _onRecognizedFinal(int gen, String text) {
    if (!_isCurrentGeneration(gen)) return;

    // Any recognized speech is activity — cancel the pending silence timeout.
    _cancelInactivityTimer();
    _rePromptGiven = false;

    if (text.trim().length < 2) {
      // Empty / one-letter recognition (noise) — go back to listening.
      _isProcessingRequest = false;
      _restartListening(gen);
      return;
    }

    final DateTime? newsAt = _pendingNewsAt;
    if (newsAt != null) {
      _pendingNewsAt = null;
      if (DateTime.now().difference(newsAt).inSeconds <= 40) {
        final List<String> nw = _normalizeKu(text).split(" ").where((String x) => x.isNotEmpty).toList();
        const Set<String> yesN = {"بەڵێ", "بەلێ", "بەڵی", "بەلی", "ئەرێ", "ئەری", "باشە", "بیخوێنەوە", "بخوێنەوە", "yes", "ok", "okay"};
        const Set<String> noN = {"نەخێر", "نەخێ", "نا", "مەیخوێنەوە", "no"};
        if (nw.isNotEmpty && nw.length <= 3) {
          if (nw.any(noN.contains)) {
            onUserRecognized?.call(text);
            _isProcessingRequest = false;
            _restartListening(gen);
            return;
          }
          if (nw.any(yesN.contains)) {
            onUserRecognized?.call(text);
            _readNews(gen);
            return;
          }
        }
      }
    }

        final DateTime? dgAt = _dgAt;
    if (dgAt != null) {
      if (DateTime.now().difference(dgAt).inSeconds <= 40 && _dgIdx < _dgGroups.length) {
        final List<String> dw = _normalizeKu(text).split(" ").where((String x) => x.isNotEmpty).toList();
        const Set<String> yesD = {"بەڵێ", "بەلێ", "بەڵی", "بەلی", "ئەرێ", "ئەری", "باشە", "بیڵێ", "بڵێ", "بخوێنەوە", "بیخوێنەوە", "yes", "ok", "okay"};
        const Set<String> noD = {"نەخێر", "نەخێ", "نا", "نەیخوێنیتەوە", "no"};
        if (dw.isNotEmpty && dw.length <= 3 && (dw.any(noD.contains) || dw.any(yesD.contains))) {
          final bool yes = !dw.any(noD.contains);
          _dgAt = null;
          onUserRecognized?.call(text);
          _digestReply(gen, yes);
          return;
        }
      }
      _dgAt = null;
      _dgStep = '';
    }

    final String? pendLink = _pendingLink;
    if (pendLink != null) {
      _pendingLink = null;
      final DateTime? pendAt = _pendingLinkAt;
      if (pendAt != null && DateTime.now().difference(pendAt).inSeconds <= 40) {
        final List<String> pw = _normalizeKu(text).split(" ").where((String x) => x.isNotEmpty).toList();
        const Set<String> yesW = {"بەڵێ", "بەلێ", "بەڵی", "بەلی", "ئەرێ", "ئەری", "بیکەرەوە", "بکەرەوە", "باشە", "بیکە", "یەس", "yes", "ok", "okay"};
        const Set<String> noW = {"نەخێر", "نەخێ", "نا", "نەکە", "مەیکە", "no"};
        if (pw.isNotEmpty && pw.length <= 3) {
          if (pw.any(yesW.contains)) {
            onUserRecognized?.call(text);
            ClipboardLinkPrompt.open(pendLink);
            _isProcessingRequest = false;
            _restartListening(gen);
            return;
          }
          if (pw.any(noW.contains)) {
            onUserRecognized?.call(text);
            _isProcessingRequest = false;
            _restartListening(gen);
            return;
          }
        }
      }
    }

    // Explicit spoken exit command ends the session BEFORE it ever reaches
    // the agent — so "goodbye aura" is treated as a control phrase, never
    // run as a normal request (satisfies: wake/turn does not execute an
    // arbitrary tool by itself, and TTS completion is NOT what ends it).
    final VoiceRestCommand? rest = _restCommandOf(text);
    if (rest == VoiceRestCommand.wake || rest == VoiceRestCommand.run) {
      // Only the emoji reacts; nothing is sent to the AI and listening continues.
      onUserRecognized?.call(text);
      onRestCommand?.call(rest!);
      _isProcessingRequest = false;
      _restartListening(gen);
      return;
    }
    if (rest != null) {
      onUserRecognized?.call(text);
      _endSession(rest == VoiceRestCommand.sleep ? 'sleep_command' : 'quiet_command');
      return;
    }
    if (_isExitCommand(text)) {
      onUserRecognized?.call(text);
      _endSession('exit_command');
      return;
    }

    {
      final List<String> jw = text.trim().split(RegExp(r"\s+"));
      final judge = endIntentJudge;
      if (judge != null && jw.length <= 7 && RegExp("تەواو|بەسە|ناچالاک|نەما|بڕۆ|بکوژێنەوە|بگوژێنەوە|دەستخۆش|ئیشم").hasMatch(text)) {
        judge(text).then((bool end) {
          if (!_isCurrentGeneration(gen)) return;
          if (end) {
            onUserRecognized?.call(text);
            _endSession("quiet_command");
          } else {
            onUserRecognized?.call(text);
            _setState(LiveModeState.processing);
            _stopSTTThenProcess(gen, text);
          }
        });
        return;
      }
    }

    // Notify UI of recognized text.
    onUserRecognized?.call(text);

    // Transition to PROCESSING.
    _setState(LiveModeState.processing);

    // CRITICAL: Stop STT before processing (TTS feedback loop prevention step 1).
    _stopSTTThenProcess(gen, text);
  }

  /// Reject non-Sorani speech without sending it to the agent.
  /// Then return to listening so Live Mode remains active.
  Future<void> _rejectNonSoraniAndResume(int gen) async {
    if (!_isCurrentGeneration(gen)) return;

    try {
      await _voiceService.stopListening();
    } catch (_) {}

    if (!_isCurrentGeneration(gen)) return;

    try {
      await _voiceService.speak(
        'تێناگەم، تکایە بە کوردی سۆرانی قسە بکە 😂',
        locale: 'ku',
      );
    } catch (_) {}

    if (!_isCurrentGeneration(gen)) return;

    _isProcessingRequest = false;
    _setState(LiveModeState.listening);
    await _startListening(gen);
  }

  /// Stop STT, then process the recognized text with AgentProcessor.
  /// This prevents the microphone from picking up TTS output.
  Future<void> _stopSTTThenProcess(int gen, String text) async {
    if (!_isCurrentGeneration(gen)) return;

    try {
      await _voiceService.stopListening();
    } catch (e) {
      // STT stop failure is non-fatal — continue processing.
    }

    if (!_isCurrentGeneration(gen)) return;

    // Persist user message.
    try {
      if (_currentConversationId != null) {
        await _memoryService.addMessage(
          conversationId: _currentConversationId!,
          role: 'user',
          content: text,
        );
      }
    } catch (e) {
      // Persistence failure is non-fatal — continue processing.
    }

    // Process with AgentProcessor.
    try {
      final agentConfig = await _getDefaultConfig();

      // Load conversation history for context continuity.
      List<Map<String, dynamic>> history = [];
      if (_currentConversationId != null) {
        try {
          final messages =
              await _memoryService.getMessages(_currentConversationId!);
          // Only the latest turns: a long history makes every answer slower.
          final recent = messages.length > 10
              ? messages.sublist(messages.length - 10)
              : messages;
          history = recent
              .map((m) => {
                    'role': m.role,
                    'content': m.content,
                  })
              .toList();
        } catch (e) {
          // History load failure is non-fatal.
        }
      }

      final context = AgentContext(
        agentConfig: agentConfig,
        conversationHistory: history,
        maxSteps: 10,
      );

      AgentResult? result;
      // "find X" in live: hand the target to the object screen (no model call).
      final findM = RegExp(r'(.+?)\s*(?:م|ت|ی)?\s*(?:بۆ\s*)?بدۆزە(?:رە)?وە').firstMatch(text.trim());
      if (findM != null && findM.group(1)!.trim().length >= 2) {
        objectFindTargetLive = findM.group(1)!.trim();
        PhoneControlProcessor.objectFindTarget = objectFindTargetLive;
        await _voiceService.speak('باشە، بەدوای ${objectFindTargetLive} دەگەڕێم.', locale: 'ku');
        final String found = await (LiveDetect.find?.call(objectFindTargetLive) ??
            Future<String>.value('کامێرا ئامادە نییە.'));
        if (_isCurrentGeneration(gen)) await _voiceService.speak(found, locale: 'ku');
        await _startListening(gen);
        return;
      }
      // Stop words end speech immediately, without asking the model.
      if (const ['وەستێنە', 'ڕاگرە', 'بەس', 'stop'].any((w) => text.trim().toLowerCase().startsWith(w))) {
        if (phoneAgentRunning?.call() == true) {
          stopPhoneAgent?.call();
          await _voiceService.speak('باشە، کارەکەم ڕاگرت.', locale: 'ku');
          await _startListening(gen);
          return;
        }
        try { await _voiceService.stopListening(); } catch (_) {}
        _setState(LiveModeState.idle);
        return;
      }
      // Fast local commands first (apps, flashlight, bluetooth...). No LLM.
      // News and weather are answered from the app's own live sources.
      final String key = _normalizeKu(text).replaceAll(' ', '');
      bool has(String word) =>
          key.contains(_normalizeKu(word).replaceAll(' ', ''));

      // Translation mode: said once, it stays on until turned off.
      final String? target = await TranslateMode.target();
      final bool turnOff = has('وەرگێڕان') &&
          (has('بکوژێنەوە') || has('بوەستێنە') || has('ڕابگرە'));
      final bool turnOn = has('وەربگێڕ') && has('هەموو');
      if (turnOff || turnOn) {
        String? language;
        if (turnOn) {
          language = has('ئینگلیزی')
              ? 'English'
              : has('عەرەبی')
                  ? 'Arabic'
                  : 'Central Kurdish (Sorani)';
        }
        await TranslateMode.set(language);
        await _voiceService.speak(
            turnOn ? 'دۆخی وەرگێڕان چالاک کرا.' : 'دۆخی وەرگێڕان کوژایەوە.',
            locale: 'ku');
        _isProcessingRequest = false;
        await _startListening(gen);
        return;
      }
      final translator = chatStreamer;
      if (target != null && translator != null) {
        final bool done = await _streamAndSpeak(
            gen,
            'Translate into $target. Reply with only the translation:\n$text',
            <Map<String, dynamic>>[],
            translator);
        if (done) return;
      }
      final bool brief = text.trim().split(RegExp(r'\s+')).length <= 10;
      final bool personal = has('فێیسبووک') ||
          has('فەیسبووک') ||
          has('واتس') ||
          has('نامە') ||
          has('هەواڵت');
      if (brief && !personal && has('هەواڵ')) {
        await _readNews(gen);
        return;
      }
      if (brief && has('کەشوهەوا')) {
        final String? weather = await WeatherService.instance
            .briefing()
            .timeout(const Duration(seconds: 12), onTimeout: () => null);
        if (!_isCurrentGeneration(gen)) return;
        await _voiceService.speak(weather ?? 'نەمتوانی کەشوهەوا بهێنم.',
            locale: 'ku');
        _isProcessingRequest = false;
        await _startListening(gen);
        return;
      }

      final String? remHandled = await reminderHandler?.call(text);
      if (remHandled != null) {
        await _voiceService.speak(remHandled, locale: 'ku');
        await _startListening(gen);
        return;
      }
      final fastHandled = await _tryFastLocal(text);
      if (fastHandled != null) {
        await _voiceService.speak(fastHandled, locale: 'ku');
        await _startListening(gen);
        return;
      }
      final streamer = chatStreamer;
      if (streamer != null) {
        // A phone task goes to the phone agent. Everything else is streamed and
        // spoken sentence by sentence while the answer is still being written.
        result = await phoneControlHook?.call(text, context);
        if (!_isCurrentGeneration(gen)) return;
        // Tasks (alarm, reminder, call, settings, ...) need the tools of the agent
        // engine; the plain stream has none, so only non-tasks are streamed.
        if (result == null && !looksLikeToolTask(text)) {
          final bool handled = await _streamAndSpeak(gen, text, history, streamer);
          if (handled) return;
        }
      }
      result ??= await _agentProcessor.run(
        userInput: text,
        context: context,
      );

      if (!_isCurrentGeneration(gen)) return;

      if (result.isSuccess && result.response != null) {
        _consecutiveErrors = 0; // Reset on success.
        onAIResponse?.call(result.response!);

        // Persist AI response.
        try {
          if (_currentConversationId != null) {
            await _memoryService.addMessage(
              conversationId: _currentConversationId!,
              role: 'assistant',
              content: result.response!,
            );
          }
        } catch (e) {
          // Persistence failure is non-fatal.
        }

        // Transition to SPEAKING.
        _setState(LiveModeState.speaking);

        // CRITICAL: TTS feedback loop prevention step 2:
        // Speak the response. VoiceServiceImpl.speak() uses awaitSpeakCompletion(true)
        // which means _tts.speak() resolves ONLY AFTER speech completes.
        // So speak() below resolves when TTS is done. No timer needed.
        await _speakThenRestartListening(gen, result.response!);
      } else {
        final errMsg = result.errorMessage ?? 'ببورە، هەڵەیەک ڕوویدا.';
        onAIResponse?.call(errMsg);
        _handleError(gen, 'AgentProcessor failed: $errMsg');
      }
    } catch (e) {
      if (!_isCurrentGeneration(gen)) return;
      _handleError(gen, 'AgentProcessor exception: $e');
    }
  }

  /// Streams the answer and speaks each finished sentence at once. Returns false
  /// when nothing could be streamed (the caller then uses the normal engine).
  Future<bool> _streamAndSpeak(
    int gen,
    String text,
    List<Map<String, dynamic>> history,
    Future<String?> Function(
      String text,
      List<Map<String, dynamic>> history,
      void Function(String soFar) onPartial,
      void Function(String sentence) onSentence,
    ) streamer,
  ) async {
    final List<String> queue = <String>[];
    bool started = false;
    bool pumping = false;
    String? next;

    // Takes everything waiting and asks the voice service to synthesise it
    // while the current part is still playing, so there is no gap.
    void prepare() {
      if (next != null || queue.isEmpty || speechMuted) return;
      final String ready = _cleanForSpeech(queue.join(' '));
      queue.clear();
      if (ready.isEmpty) return;
      next = ready;
      try {
        (_voiceService as dynamic).prefetch(ready);
      } catch (_) {}
    }

    Future<void> pump() async {
      if (pumping) return;
      pumping = true;
      while ((next != null || queue.isNotEmpty) && _isCurrentGeneration(gen)) {
        final String s = next ?? _cleanForSpeech(queue.join(' '));
        if (next == null) queue.clear();
        next = null;
        if (s.isEmpty || speechMuted) continue;
        try {
          final Future<void> talking = _voiceService.speak(s, locale: 'ku');
          prepare();
          await talking;
        } catch (_) {}
      }
      pumping = false;
    }

    String? full;
    try {
      full = await streamer(text, history, (String soFar) {
        if (_isCurrentGeneration(gen)) onAIPartial?.call(soFar);
      }, (String sentence) {
        if (!_isCurrentGeneration(gen)) return;
        if (!started) {
          started = true;
          _setState(LiveModeState.speaking);
        }
        // Speak in short clauses as they arrive instead of waiting for the full sentence.
        final String whole = sentence.trim();
        if (whole.length <= 90) {
          if (whole.isNotEmpty) queue.add(whole);
        } else {
          var acc = '';
          for (final part in whole.split(RegExp(r'(?<=[،,؛;:])\s+'))) {
            acc = acc.isEmpty ? part : '$acc $part';
            if (acc.length >= 45) {
              queue.add(acc);
              acc = '';
            }
          }
          if (acc.isNotEmpty) queue.add(acc);
        }
        if (pumping) {
          prepare();
        } else {
          unawaited(pump());
        }
      });
    } catch (_) {
      full = null;
    }
    if (!_isCurrentGeneration(gen)) return true;
    if ((full == null || full.trim().isEmpty) && !started) return false;

    while ((pumping || next != null || queue.isNotEmpty) && _isCurrentGeneration(gen)) {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    if (!_isCurrentGeneration(gen)) return true;

    final String answer = full ?? '';
    _consecutiveErrors = 0;
    onAIResponse?.call(answer);
    try {
      if (_currentConversationId != null) {
        await _memoryService.addMessage(
          conversationId: _currentConversationId!,
          role: 'assistant',
          content: answer,
        );
      }
    } catch (_) {}
    if (!_isCurrentGeneration(gen)) return true;
    _isProcessingRequest = false;
    _setState(LiveModeState.listening);
    await _startListening(gen);
    return true;
  }

  /// Speak the response, then restart listening.
  /// This is the REAL TTS completion callback — speak() resolves
  /// only after TTS finishes (awaitSpeakCompletion(true)).
  List<String> _splitForTts(String text) {
    final raw = text.split(RegExp(r'(?<=[.!?؟۔])\s+|\n+'));
    final out = <String>[];
    var buf = '';
    for (final p in raw) {
      final s = p.trim();
      if (s.isEmpty) continue;
      buf = buf.isEmpty ? s : '$buf $s';
      if (buf.length >= 20) {
        out.add(buf);
        buf = '';
      }
    }
    if (buf.isNotEmpty) {
      if (out.isNotEmpty) {
        out[out.length - 1] = '${out.last} $buf';
      } else {
        out.add(buf);
      }
    }
    return out.isEmpty ? [text] : out;
  }

  /// No code blocks, links or markdown symbols in the spoken text.
  String _cleanForSpeech(String t) => t
      .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
      .replaceAll(RegExp(r'https?://\S+'), ' ')
      .replaceAll(RegExp(r'[*#`_~>|]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  Future<void> _speakThenRestartListening(int gen, String text) async {
    if (!_isCurrentGeneration(gen)) return;

    try {
      // VoiceServiceImpl.speak() awaits _tts.speak() which resolves
      // only after speech completes (because awaitSpeakCompletion(true)).
      // ONE speak() call: the voice service prepares sentence N+1 while it is
      // playing sentence N, so there is no gap between sentences.
      final String spoken = _cleanForSpeech(text);
      if (spoken.isNotEmpty && !speechMuted) {
        await _voiceService.speak(spoken, locale: 'ku');
      }
    } catch (e) {
      if (!_isCurrentGeneration(gen)) return;
      // TTS error — try to continue the cycle.
      _handleError(gen, 'TTS failed: $e');
      return;
    }

    if (!_isCurrentGeneration(gen)) return;

    // TTS completed. Reset processing flag and restart listening.
    _isProcessingRequest = false;
    _setState(LiveModeState.listening);

    await _startListening(gen);
  }

  /// Restart listening after empty recognition or reset.
  Future<void> _restartListening(int gen) async {
    if (!_isCurrentGeneration(gen)) return;
    if (_state != LiveModeState.listening) return;

    try {
      await _voiceService.stopListening();
    } catch (e) {
      // Non-fatal.
    }

    if (!_isCurrentGeneration(gen)) return;
    await _startListening(gen);
  }

  // ── Error Handling with Bounded Retry ──

  /// Handle an error. Increment counter; auto-stop if limit reached.
  void _handleError(int gen, String reason) {
    if (!_isCurrentGeneration(gen)) return;

    _consecutiveErrors++;
    _isProcessingRequest = false;

    if (_consecutiveErrors >= _maxConsecutiveErrors) {
      // Auto-stop: too many consecutive errors.
      _generation++; // Invalidate all pending callbacks.
      _voiceService.stopListening().catchError((_) {});
      _voiceService.stopSpeaking().catchError((_) {});

      // Hide the floating overlay when Live Mode auto-stops
      // after too many consecutive errors.
      _floatingAuraService.hideOverlay().catchError((_) {});

      _currentSessionId = null;
      _setState(LiveModeState.error);
      // After brief error display, go idle.
      Future.delayed(const Duration(seconds: 2), () {
        _setState(LiveModeState.idle);
      });
      return;
    }

    _setState(LiveModeState.error);
    // Retry after a short delay.
    Future.delayed(const Duration(milliseconds: 500), () {
      if (!_isCurrentGeneration(gen)) return;
      _isProcessingRequest = false;
      _setState(LiveModeState.listening);
      _startListening(gen);
    });
  }

  // ── Helpers ──

  /// Get a default agent config for AgentContext.
  Future<AgentConfig> _getDefaultConfig() async {
    return AgentConfig(
      id: 'default',
      name: 'TEXO',
      description: 'یاریدەدەری تایبەتی تۆ',
      systemPrompt: liveSystemPromptWith(_lastSummary, away: _awayNote),
      modelId: 'gemini-3.6-flash',
      temperature: 0.5,
      maxTokens: 1024,
      isDefault: true,
      isActive: true,
    );
  }

  /// Dispose resources.
  void dispose() {
    _floatingAuraService.setOverlayActionHandler(null);
    unawaited(_stopScreenUnderstanding());
    _cancelInactivityTimer();
    _stateController.close();
  }
}
