/// Phone-control entry point.
///
/// [tryHandle] is installed as [phoneControlHook] and is called from
/// AgentEngine.run() for every screen. [run] only delegates to [inner]
/// (the hook already ran inside it), so nothing is classified twice.
library;

import 'phone_control_hook.dart';
import 'package:audioplayers/audioplayers.dart';
import '../briefing/device_briefing.dart';
import '../media/media_player_service.dart';
import '../agent/tool_intent.dart';
import 'dart:math' as math;
import '../vision/live_detect.dart';
import '../../ui/src/theme_bus.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../domain/entities/agent_config.dart';
import '../../domain/services/ai_service.dart';
import '../../services/ai/ai_provider.dart';
import '../ai/ai_message.dart';
import '../agent/agent_context.dart';
import '../agent/agent_result.dart';
import '../live_mode/agent_processor.dart';
import 'phone_agent.dart';

class PhoneControlProcessor implements AgentProcessor {
  PhoneControlProcessor({
    required this.providerGetter,
    this.inner,
  });

  final AIProvider Function() providerGetter;
  final AgentProcessor? inner;

  String _modelId = 'default';

  static const MethodChannel _sys =
      MethodChannel('com.texo.texo/system_control');
  static const MethodChannel _ovColor =
      MethodChannel('com.texo.texo/floating_texo_overlay');

  late final PhoneAgent _agent = PhoneAgent(
    llm: _llm,
    askConsent: _consent,
    log: (l) => _toast(l),
  );

  // Cheap pre-filter so ordinary chat never pays for a classifier call.
  static final RegExp _hint = RegExp(
    r'(ئۆڤەر|ڕەنگ|overlay|color|تێم|تاریک|دارک|theme|dark mode|light mode|بکەرەوە|بکەوە|بکەنەوە|هەڵکە|هەڵبکە|دابنێ|دایبنێ|بدۆزەوە|بگەڕێ|بچۆ|بنێرە|بنووسە|'
    r'دایبگرە|بگۆڕە|بکوژێنەوە|ئەلارم|ئەلەرم|ئەپ|یوتوب|فەیسبووک|ئینستاگرام|تیکتۆک|'
    r'واتسئەپ|تێلێگرام|سناپ|گۆرانی|وای ?فای|بلوتوس|open|launch|play|search|go to|'
    r'alarm|turn on|turn off|send|call|youtube|facebook|instagram|whatsapp|'
    r'پەخش|لێبدە|ڤیدیۆ|مەسێنجەر|ڤایبەر|سپۆتیفای|گووگڵ|کرۆم|نەخشە|ڕێکخستن|'
    r'spotify|chrome|maps|settings|message|telegram|snapchat|tiktok|'
    r'website|browser|google|wifi|bluetooth|volume|brightness|flashlight|camera|'
    r'contacts|call|sms|gmail|twitter|http|www|'
    r'کۆمێنت|مالپەڕ|وێبسایت|گووگڵ|براوزەر|ڕووناکی|دەنگ|فلاش|کامێرا|پەیام|'
    r'پەیوەندی|تەلەفۆن|جیمەیل|ئێکس|تویتەر|ئینتەرنێت)',
    caseSensitive: false,
  );

  @override
  Future<AgentResult> run({
    required String userInput,
    required AgentContext context,
  }) async {
    final i = inner;
    if (i == null) {
      return const AgentResult.failure(errorMessage: 'no inner processor');
    }
    return i.run(userInput: userInput, context: context);
  }

  bool get agentRunning => _agent.isRunning;

  void stopAgent() {
    _cancelRequested = true;
    try {
      _agent.stop();
    } catch (_) {}
  }

  String _startBackground(String task) {
    _toast('TEXO: agent starting (background)');
    final void Function(String message)? report = backgroundReport;
    _agent.run(task).then((r) {
      if (r.success && r.killed == false) _playSuccess();
      report?.call(r.killed
          ? 'وەستێنرا.'
          : (r.success ? r.message : 'ببورە، نەمتوانی: ${r.message}'));
    }).catchError((Object e) {
      report?.call('ببورە، هەڵەیەک ڕوویدا لە کارەکەدا.');
    });
    return 'باشە، دەست پێ دەکەم.';
  }

  /// Runs a task the chat model recognised as a phone action.
  Future<String> runTask(String userInput, String modelId) async {
    _modelId = modelId;
    if (_agent.isRunning) return 'کارەکەی پێشووم تەواو نەبووە. ئەگەر دەتەوێت ڕایبگرم، بڵێ ڕاگرە.';
    final _Intent it = await _classify(userInput);
    if (it.chat) return 'نەمزانی چ کارێک بکەم، دەتوانی ڕوونتر بیڵێیت؟';
    if (it.needsConfirm) {
      _pendingInput = userInput;
      _pendingAt = DateTime.now();
      pendingConfirmation = true;
      return it.question;
    }
    _toast('TEXO: agent starting (model)');
    if (backgroundReport != null) return _startBackground(userInput);
    final r = await _agent.run(userInput);
    _toast('TEXO: agent finished: ${r.message}');
    if (r.success && r.killed == false) _playSuccess();
    return r.killed ? 'وەستێنرا.' : (r.success ? r.message : 'ببورە، نەمتوانی: ${r.message}');
  }

  Future<AgentResult?> tryHandle(String userInput, AgentContext context) async {
    // Live has already understood the request: go straight to the agent.
    if (userInput.startsWith('__direct__ ') || userInput.startsWith('__yes__ ')) {
      final bool yes = userInput.startsWith('__yes__ ');
      final String task = userInput.substring(userInput.indexOf(' ') + 1);
      _pendingInput = null;
      pendingConfirmation = false;
      if (_agent.isRunning) {
        return const AgentResult.success(response: 'کارەکەی پێشووم تەواو نەبووە.');
      }
      if (!yes) {
        final _Intent it = await _classify(task);
        if (it.needsConfirm) {
          return AgentResult.success(response: 'CONFIRM:${it.question}');
        }
      }
      return AgentResult.success(response: _startBackground(task));
    }
    final String? pend = _pendingInput;
    if (pend != null) {
      final bool fresh = _pendingAt != null &&
          DateTime.now().difference(_pendingAt!).inSeconds <= 30;
      _pendingInput = null;
      _pendingAt = null;
      pendingConfirmation = false;
      if (fresh) {
        final String ans = userInput.toLowerCase().replaceAll(RegExp(r'[.,!?\u061F\u060C]'), ' ').trim();
        final List<String> w = ans.split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
        if (w.length <= 3) {
          if (w.any(_noWords.contains)) {
            return const AgentResult.success(response: 'باشە، هەڵمەوەشاندەوە.');
          }
          if (w.any(_yesWords.contains)) {
            _modelId = context.agentConfig.modelId;
            _toast('TEXO: agent starting (confirmed)');
            if (backgroundReport != null) return AgentResult.success(response: _startBackground(pend));
            final r = await _agent.run(pend);
            _toast('TEXO: agent finished: ${r.message}');
            if (r.success && r.killed == false) _playSuccess();
            return AgentResult.success(response: r.killed ? 'وەستێنرا.' : (r.success ? r.message : 'ببورە، نەمتوانی: ${r.message}'));
          }
        }
      }
    }
    if (!userInput.contains('دیاری') && RegExp(r'وەستێنە|ڕاگرە|وەستە|stop|cancel').hasMatch(userInput.toLowerCase())) {
      _cancelRequested = true;
      try { await MediaPlayerService.instance.stop(); } catch (_) {}
      try { _agent.stop(); } catch (_) {}
      return const AgentResult.success(response: 'وەستێنرا.');
    }
    _cancelRequested = false;
    final String lowD = userInput.toLowerCase();
    if (RegExp(r'(دیاری\s*کردن|دیاریکردن).*(بوەستێنە|ڕاگرە|وەستێنە)|دیاری\s*مەکە').hasMatch(lowD)) {
      LiveDetect.stop();
      return const AgentResult.success(response: 'باشە، دیاریکردنم وەستاند.');
    }
    if (RegExp(r'دیاری\s*بکە|نیشان\s*بدە|دیاری\s*کردنی|دیاریکردنی').hasMatch(lowD)) {
      DetectMode? dm;
      if (lowD.contains('جەستە')) {
        dm = DetectMode.body;
      } else if (lowD.contains('لێو')) {
        dm = DetectMode.lips;
      } else if (lowD.contains('دەموچاو') || lowD.contains('دەم و چاو') || lowD.contains('ڕووخسار')) {
        dm = DetectMode.face;
      } else if (lowD.contains('چاو')) {
        dm = DetectMode.eyes;
      } else if (RegExp(r'دیاری\s*بکە').hasMatch(lowD) ||
          lowD.contains('شت') ||
          lowD.contains('ئەمە') ||
          lowD.contains('ئەوە')) {
        dm = DetectMode.object;
      }
      if (dm != null) {
        final String r = await LiveDetect.request(dm);
        return AgentResult.success(response: r == 'باشە.' ? 'باشە، دیاری دەکەم.' : r);
      }
    }
    if ((lowD.contains('ئۆڤەر') || lowD.contains('overlay')) &&
        !RegExp(r'ڕەنگ|color').hasMatch(lowD) &&
        RegExp(r'سەرەوە|ناوەڕاست|ناوەند|خوارەوە|خوار|top|bottom|center').hasMatch(lowD)) {
      final String where = RegExp(r'خوارەوە|خوار|bottom').hasMatch(lowD)
          ? 'bottom'
          : (RegExp(r'ناوەڕاست|ناوەند|center').hasMatch(lowD) ? 'center' : 'top');
      try {
        final dynamic ok = await _ovColor.invokeMethod<dynamic>('overlayMove', <String, dynamic>{'where': where});
        if (ok == false) {
          return const AgentResult.success(response: 'ئۆڤەرلا ئێستا کراوە نییە.');
        }
        return const AgentResult.success(response: 'باشە، ئۆڤەرلام جوڵاند.');
      } catch (_) {
        return const AgentResult.failure(errorMessage: 'نەمتوانی ئۆڤەرلا بجوڵێنم.');
      }
    }
    // News, scores, prices, weather: the answer comes from the web search in the
    // background (chat path), never from the phone's own browser.
    final bool webFirst = RegExp(
      r'هەواڵ|ئەنجامی یاری|یاری(?!دەد)|گۆڵ|نرخ|دۆلار|دینار|کەشوهەوا|دوایین|news|score|price|weather|latest',
    ).hasMatch(lowD);
    final bool wantsPhone = RegExp(
      r'لە (ناو )?(مۆبایل|مۆبایلەکەم|ئامێر)|لەسەر مۆبایل|یوتوب|یوتیوب|تیکتۆک|ئینستاگرام|فەیسبووک|کرۆم|براوزەر|youtube|tiktok|instagram|facebook|chrome|browser|بکەرەوە|بکەوە',
    ).hasMatch(lowD);
    if (webFirst && !wantsPhone) return null;
    if (RegExp("ڕادیۆ|رادیو|radio", caseSensitive: false).hasMatch(lowD) && RegExp("بکەرەوە|بکەوە|لێبدە|هەڵکە|بخە|play|open").hasMatch(lowD)) {
      const Set<String> rw = <String>{"ڕادیۆ", "ڕادیۆی", "رادیو", "radio", "بکەرەوە", "بکەوە", "لێبدە", "هەڵکە", "بخە", "بۆم", "تکایە", "play", "open"};
      String rq = lowD.split(RegExp("[ ]+")).where((String w) => w.isNotEmpty && !rw.contains(w)).join(" ").trim();
      if (rq.isEmpty) rq = "kurd";
      final String? rn = await MediaPlayerService.instance.playRadio(rq);
      if (rn != null) return AgentResult.success(response: "ڕادیۆی $rn م کردەوە.");
      return const AgentResult.success(response: "ڕادیۆکەم نەدۆزییەوە.");
    }
    if (RegExp("پۆدکاست|پۆدکەست|podcast", caseSensitive: false).hasMatch(lowD) && RegExp("بکەرەوە|بکەوە|لێبدە|هەڵکە|بخە|play|open").hasMatch(lowD)) {
      const Set<String> pw = <String>{"پۆدکاست", "پۆدکاستی", "پۆدکەست", "podcast", "بکەرەوە", "بکەوە", "لێبدە", "هەڵکە", "بخە", "بۆم", "تکایە", "play", "open"};
      final String pq = lowD.split(RegExp("[ ]+")).where((String w) => w.isNotEmpty && !pw.contains(w)).join(" ").trim();
      final String? pn = await MediaPlayerService.instance.playPodcast(pq);
      if (pn != null) return AgentResult.success(response: "پۆدکاستی $pn م کردەوە.");
      return const AgentResult.success(response: "پۆدکاستەکەم نەدۆزییەوە.");
    }
    if (!_hint.hasMatch(userInput)) return null;
    _modelId = context.agentConfig.modelId;

    if (_agent.isRunning) {
      return const AgentResult.success(
        response: 'کارەکەی پێشووم تەواو نەبووە. ئەگەر دەتەوێت ڕایبگرم، بڵێ ڕاگرە.',
      );
    }
    if (RegExp("فلاش|فڵاش|flashlight|torch|چرای مۆبایل").hasMatch(lowD) && RegExp("دواتر|ئەوجا|ئینجا|پاشان").hasMatch(lowD)) {
      final bool tfOn = RegExp("هەڵکە|هەڵبکە|بگیرسێنە").hasMatch(lowD);
      final bool tfOff = RegExp("بکوژێنەوە|بیکوژێنەوە|دایبخە").hasMatch(lowD);
      if (tfOn != tfOff) {
        final tf = await _fastCall(_sys, "torch", {"on": tfOn});
        final bool tfOk = tf["ok"] != false && tf["error"] == null;
        _toast(tfOk ? "TEXO: flashlight OK" : "TEXO: flashlight failed");
        final String tfRest = userInput.split(RegExp("دواتر|ئەوجا|ئینجا|پاشان")).where((p) => !RegExp("فلاش|فڵاش|flashlight|torch|چرای مۆبایل").hasMatch(p.toLowerCase())).join(" ").trim();
        if (tfRest.isEmpty) return AgentResult.success(response: tfOk ? "فلاشم هەڵکرد." : "نەمتوانی فلاش بگۆڕم.");
        userInput = tfRest.replaceAll(RegExp("[؟?]"), "").trim();
      }
    }
    if (!_isPhoneTaskLocal(userInput)) return null;

    final fast = await _tryFast(userInput);
    if (fast != null) return AgentResult.success(response: fast);

    // Let the model decide: talk, act at once, or ask first.
    if (judgedChat(userInput)) return null; // already judged on the first call
    final _Intent it = await _classify(userInput);
    if (it.chat) {
      markChatIntent(userInput);
      return null;
    }
    if (it.needsConfirm) {
      _pendingInput = userInput;
      _pendingAt = DateTime.now();
      pendingConfirmation = true;
      return AgentResult.success(response: it.question);
    }
    _toast('TEXO: agent starting');
    if (backgroundReport != null) return AgentResult.success(response: _startBackground(userInput));
    final r = await _agent.run(userInput);
    _toast('TEXO: agent finished: ${r.message}');
    if (r.success && r.killed == false) _playSuccess();
    return AgentResult.success(response: r.killed ? 'وەستێنرا.' : (r.success ? r.message : 'ببورە، نەمتوانی: ${r.message}'));
  }

  static final RegExp _questionLike = RegExp(
    r'(^|\s)(چی|چیە|چییە|چین|چۆن|چۆنە|بۆچی|کێ|کێیە|کەی|کەیە|لەکوێ|لەکوێیە|کامە|کامەیە|کام|چەند|چەندە|ئایا|what|how|why|who|when|where)(\s|$)|[؟?]\s*$',
    caseSensitive: false,
  );

  /// Information requests (news, weather, prices, sports ...) are answered inside
  /// the app. The phone agent is only for ACTIONS on the phone.
  static final RegExp _infoLike = RegExp(
    r'(هەواڵ|کەش و هەوا|کەشوهەوا|پلەی گەرمی|نرخ|بەهای|دراو|دۆلار|ئەنجامی یاری|وەرزش|news|weather|price|score)',
    caseSensitive: false,
  );

  /// Words that mean "do something on the phone / open an app".
  static final RegExp _actionLike = RegExp(
    r'(بکەرەوە|بکەوە|بکەنەوە|ئەپ|یوتوب|یوتیوب|فەیسبووک|ئینستاگرام|تیکتۆک|واتسئەپ|تێلێگرام|سناپ|فلاش|هەڵکە|کوژێنەوە|'
    r'وێبسایت|مالپەڕ|گووگڵ|کرۆم|براوزەر|website|browser|google|chrome|open|launch)',
    caseSensitive: false,
  );

  /// Clear "do it" verbs: a sentence that has one is a phone task even if it
  /// also contains a question word (e.g. "open TikTok, how many ...").
  static final RegExp _doVerb = RegExp(
    r'(بکەرەوە|بکەوە|بکەنەوە|بدۆزەوە|بخوێنەرەوە|بیخوێنەرەوە|بگەڕێ|سێرچ|بنێرە|بنووسە|لێبدە|open|launch|search|read|play|send)',
    caseSensitive: false,
  );

  /// Local PHONE/CHAT decision: no LLM call (saves one request per command).
  bool _isPhoneTaskLocal(String text) {
    final t = text.trim();
    final isPhone = (_doVerb.hasMatch(t) && _actionLike.hasMatch(t)) ||
        (!_questionLike.hasMatch(t) &&
            !(_infoLike.hasMatch(t) && !_actionLike.hasMatch(t)));
    _toast('TEXO: local classifier -> ${isPhone ? 'PHONE' : 'CHAT'}');
    return isPhone;
  }

  static const MethodChannel _dev = MethodChannel('com.texo.texo/device');

  static final RegExp _musicWords = RegExp(
    r'(گۆرانی|گۆرانییەک|موزیک|میوزیک|مۆزیک|مۆسیقا|یوتوب|یوتیوب|youtube|play)',
    caseSensitive: false,
  );
  static const Set<String> _fillers = {
    'لە', 'یوتوب', 'یوتیوب', 'youtube', 'play', 'گۆرانییەک', 'گۆرانی',
    'موزیک', 'میوزیک', 'مۆزیک', 'مۆسیقا', 'بکەوە', 'بکەرەوە', 'بکەنەوە',
    'لێبدە', 'دابنێ', 'بدۆزەوە', 'بگەڕێ', 'بۆم', 'تکایە', 'ئەپی', 'ئەپ',
    'هەڵکە', 'هەڵبکە', 'بکە', 'بکەن', 'بیکە', 'پەخش', 'پەخشی', 'بخەرە', 'بخە',
    'و', 'ئەو', 'ئەم',
  };
  static const Set<String> _openWords = {'بکەرەوە', 'بکەنەوە', 'بکەوە'};
  static const Map<String, String> _appNames = {
    'یوتوب': 'youtube', 'یوتیوب': 'youtube', 'فەیسبووک': 'facebook',
    'ئینستاگرام': 'instagram', 'تیکتۆک': 'tiktok', 'واتسئەپ': 'whatsapp',
    'تێلێگرام': 'telegram', 'سناپ': 'snapchat',
  };

  static final RegExp _songWord =
      RegExp(r'^گۆرانی(?:ەکی|ەک|ەکە|ەکان|یەکی|یەک)?$');
  static const Set<String> _chatWords = {
    'سڵاو', 'سلاو', 'چۆنیت', 'چۆنی', 'دەتوانی', 'دەتوانیت', 'ئایا',
  };

  /// Search query for a music request. Returns '' when no song is named, or
  /// null for free-form sentences (greetings, long requests): the agent
  /// handles those instead of guessing a query from the whole sentence.
  String? _extractMusicQuery(List<String> tokens) {
    if (tokens.length > 8) return null;
    if (tokens.any((w) => _chatWords.contains(w))) return null;
    const extra = <String>{'بۆ', 'ئێستا', 'ئەمجارە', 'هەر'};
    final songIdx = tokens.indexWhere((w) => _songWord.hasMatch(w));
    final rest = songIdx >= 0 ? tokens.sublist(songIdx + 1) : tokens;
    final q = rest
        .where((w) => !_fillers.contains(w.toLowerCase()) && !extra.contains(w))
        .join(' ')
        .trim();
    if (q.split(' ').where((w) => w.isNotEmpty).length > 4) return null;
    return q;
  }

  /// Id of the first video that YouTube finds for [query] (null if not found).
  Future<String?> _firstYoutubeId(String query) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final uri = Uri.https('www.youtube.com', '/results', {'search_query': query});
      final req = await client.getUrl(uri);
      req.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) '
        'Chrome/124.0 Mobile Safari/537.36',
      );
      req.headers.set(HttpHeaders.acceptLanguageHeader, 'en-US,en;q=0.9');
      req.cookies.add(Cookie('CONSENT', 'YES+1'));
      final res = await req.close().timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return null;
      final body = await res
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 12));
      final m = RegExp(r'"videoRenderer":\{"videoId":"([A-Za-z0-9_-]{11})"').firstMatch(body) ??
          RegExp(r'"videoId":"([A-Za-z0-9_-]{11})"').firstMatch(body);
      return m?.group(1);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static const String _pkgYtMusic = 'com.google.android.apps.youtube.music';
  static const String _pkgSpotify = 'com.spotify.music';
  /// Plays [q] on YouTube without asking. A modded client is preferred (it can
  /// keep playing in the background). Inside a game it plays in the background.
  Future<String?> _playYoutubeSmart(String q) async {
    const List<String> order = <String>[
      "app.revanced.android.youtube",
      "com.vanced.android.youtube",
      "app.rvx.android.youtube",
      "com.google.android.youtube",
    ];
    final Map<String, dynamic> inst =
        await _fastCall(_dev, "installedPackages", <String, dynamic>{"ids": order});
    final List<String> found =
        ((inst["found"] as List?) ?? const []).map((e) => "$e").toList();
    final List<String> pkgs = order.where(found.contains).toList();
    if (pkgs.isEmpty) return null;
    final Map<String, dynamic> scr = await _fastCall(_sys, "a11yRead", <String, dynamic>{});
    final String fg = "${scr["pkg"] ?? ""}";
    var inGame = false;
    if (fg.isNotEmpty && fg != "com.texo.texo") {
      final Map<String, dynamic> g =
          await _fastCall(_dev, "isGamePackage", <String, dynamic>{"pkg": fg});
      inGame = g["game"] == true;
    }
    final bool modded = pkgs.first != "com.google.android.youtube";
    if (inGame && !modded) {
      return "یوتوبی مۆدم نییە بۆ لێدان لە پاشبنەما، بۆیە یارییەکەت ناگۆڕم.";
    }
    final String? id = q.isEmpty ? null : await _firstYoutubeId(q);
    final String url = id != null
        ? "https://www.youtube.com/watch?v=$id"
        : "https://www.youtube.com/results?search_query=${Uri.encodeQueryComponent(q)}";
    await _fastCall(_sys, "agentBegin", <String, dynamic>{});
    var played = false;
    for (final String p in pkgs) {
      final Map<String, dynamic> r = await _fastCall(_sys, "a11yStartIntent", <String, dynamic>{
        "action": "android.intent.action.VIEW",
        "data": url,
        "package": p,
      });
      if (r["ok"] != false) {
        played = true;
        break;
      }
    }
    if (played && inGame) {
      await Future<void>.delayed(const Duration(milliseconds: 3500));
      await _fastCall(_dev, "launchApp", <String, dynamic>{"packageId": fg});
    }
    await _fastCall(_sys, "agentEnd", <String, dynamic>{});
    if (!played) return null;
    return inGame ? "لە پاشبنەما لێمدا." : "لە یوتوب پەخشم کرد.";
  }


  /// Music apps to try in order, so Android never shows the app chooser.
  List<String> _musicPackages(String text) {
    final l = text.toLowerCase();
    final wantsSpotify = l.contains('spotify') ||
        l.contains('سپۆتیفای') ||
        l.contains('سپوتیفای');
    return wantsSpotify
        ? [_pkgSpotify, _pkgYtMusic]
        : [_pkgYtMusic, _pkgSpotify];
  }

  Future<Map<String, dynamic>> _fastCall(
      MethodChannel ch, String m, Map<String, dynamic> a) async {
    try {
      final r = await ch.invokeMethod<dynamic>(m, a);
      if (r is Map) return Map<String, dynamic>.from(r);
      return {'ok': true};
    } on PlatformException catch (e) {
      return {'ok': false, 'error': '${e.code}'};
    } on MissingPluginException {
      return {'ok': false, 'error': 'missing'};
    }
  }

  /// Direct Android intents, no LLM and no screen reading.
  /// Returns a reply text on success, null to fall back to the agent.
  bool _cancelRequested = false;
  /// Set by voice/chat; read by the object finder screen.
  static String objectFindTarget = '';

  // ignore: library_private_types_in_public_api
  Future<String?> tryFastForTest(String text) => _tryFast(text);

  static const List<String> _okLead = <String>[
    'بەسەر چاو گەورەم، ',
    'فەرموو گەورەم، ',
    'ئامادەیە گەورەم، ',
    'کرا گەورەم، ',
    '',
  ];
  static final math.Random _okRng = math.Random();
  static int _okLast = -1;

  /// A different opening each time. Only used for answers that report a success.
  String _ok(String base) {
    _playSuccess();
    var i = _okRng.nextInt(_okLead.length);
    if (i == _okLast) i = (i + 1) % _okLead.length;
    _okLast = i;
    return _okLead[i] + base;
  }

  Future<String?> _tryFast(String text) async {
    final String? dl = await DeviceBriefing.tryDownload(text);
    if (dl == null) {} else { return dl; }
    if (_cancelRequested) return null;
    final t = text.trim();
    final lowT = t.toLowerCase();
    var asciiT = lowT;
    const arDigits = '٠١٢٣٤٥٦٧٨٩';
    for (var i = 0; i < 10; i++) {
      asciiT = asciiT.replaceAll(arDigits[i], '$i');
    }
    final noYt = !lowT.contains('یوتوب') && !lowT.contains('یوتیوب') && !lowT.contains('youtube');
    final onPhone = RegExp(r'لە (ناو )?(مۆبایل|مۆبایلەکەم|ئامێر|فایل)|لەسەر مۆبایل|لە گەلەری').hasMatch(lowT);
    final songish = RegExp(r'گۆرانی|موزیک|میوزیک|مۆزیک|song|music').hasMatch(lowT);
    final byLength = RegExp(r'(\d{1,2})\s*[:.]\s*(\d{2})').firstMatch(asciiT);
    if (songish && noYt && (onPhone || byLength != null)) {
      var minMs = 0;
      var maxMs = 0;
      if (byLength != null) {
        final sec = int.parse(byLength.group(1)!) * 60 + int.parse(byLength.group(2)!);
        minMs = (sec - 2) * 1000;
        maxMs = (sec + 2) * 1000;
      }
      const stop = {
        'گۆرانی', 'گۆرانییەک', 'گۆرانیەک', 'گۆرانییەکم', 'گۆرانیەکم', 'گۆرانییەکی', 'گۆرانیەکی',
        'موزیک', 'میوزیک', 'لە', 'ناو', 'مۆبایل', 'مۆبایلەکەم', 'مۆبایلەکە', 'هەیە', 'پێمە', 'پێیە',
        'نووسیومە', 'کۆنەکە', 'ئەوە', 'کە', 'هەڵکە', 'لێبدە', 'بۆم', 'بدۆزەوە', 'دابنێ', 'سانیەیە',
        'چرکەیە', 'خولەکە', 'ماوەکەی', 'ئەو', 'ئەم', 'و', 'بە', 'یەک', 'پەخش', 'بکە',
      };
      final who = lowT
          .split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty && !stop.contains(w) && !RegExp(r'[0-9٠-٩:.]').hasMatch(w))
          .join(' ');
      final r = await _fastCall(_sys, 'searchAudio', {'query': who, 'minMs': minMs, 'maxMs': maxMs});
      if (r['needsPermission'] == true) {
        return 'مۆڵەتی خوێندنەوەی گۆرانییەکانم نەبوو، داوام کرد؛ ڕێگە بدە و دووبارە بیڵێ.';
      }
      if (r['ok'] == false) return 'گەڕان لە گۆرانییەکانی مۆبایل شکستی هێنا.';
      final items = (r['items'] as List?) ?? const [];
      if (items.isEmpty) return 'هیچ گۆرانییەکم نەدۆزییەوە لەو مۆبایلەدا بەو وەسفە.';
      final first = items.first as Map;
      final p = await _fastCall(_sys, 'playAudio', {'id': first['id']});
      final names = items.take(3).map((d) => d is Map ? '${d['title']}' : '').join('، ');
      if (p['ok'] != false && p['error'] == null) {
        return items.length == 1 ? 'لێمدا: ${first['title']}.' : 'یەکەمیانم لێدا (${first['title']}). ئەوانی تر: $names';
      }
      return 'گۆرانییەکەم دۆزییەوە (${first['title']}) بەڵام نەمتوانی لێی بدەم.';
    }
    final callish = RegExp(r'پەیوەندی (بکە|پێوە بکە)|تەلەفۆن (بکە|بۆ)|زەنگ (بۆ|لێبدە)|\bcall\b').hasMatch(lowT);
    if (callish && !lowT.contains('بلوتوس') && !lowT.contains('وایفای') && !lowT.contains('wifi')) {
      const cstop = {
        'پەیوەندی', 'بکە', 'بە', 'بۆ', 'تەلەفۆن', 'زەنگ', 'لێبدە', 'پێوە', 'call', 'تکایە',
        'ئەو', 'ئەم', 'کەسە', 'ژمارەی', 'ژمارە',
      };
      final who = lowT.split(RegExp(r'\s+')).where((w) => w.isNotEmpty && !cstop.contains(w)).join(' ');
      final r = await _fastCall(_sys, 'dialContact', {'query': who});
      if (r['needsPermission'] == true) {
        return 'مۆڵەتی کۆنتاکتەکانم نەبوو، داوام کرد؛ ڕێگە بدە و دووبارە بیڵێ.';
      }
      if (r['error'] == 'not_found') return 'لە کۆنتاکتەکاندا نەمدۆزییەوە: $who';
      if (r['error'] == 'ambiguous') {
        return 'چەند کەسێک دەچن: ${((r['names'] as List?) ?? const []).join('، ')}. کامیان؟';
      }
      if (r['ok'] == false) return 'نەمتوانی ژمارەکە بکەمەوە.';
      return 'ژمارەی ${r['name']}م کردەوە لە دایلەر؛ دوگمەی پەیوەندی دابگرە.';
    }
    final tokens = t.split(RegExp(r'\s+'));
    final hasYoutube = tokens.any((w) {
      final l = w.toLowerCase();
      return l == 'یوتوب' || l == 'یوتیوب' || l == 'youtube';
    });

    if (_musicWords.hasMatch(t)) {
      final q = _extractMusicQuery(tokens);
      if (q == null) return null; // free-form sentence: the agent handles it
      if (q.isEmpty && hasYoutube) {
        final r = await _fastCall(_dev, 'launchApp', {'packageId': 'youtube'});
        return (r['ok'] != false && r['error'] == null) ? _ok('یوتوبم کردەوە.') : null;
      }
      if (!hasYoutube) {
        await _fastCall(_sys, 'agentBegin', {});
        var r = <String, dynamic>{'ok': false};
        for (final pkg in _musicPackages(t)) {
          r = await _fastCall(_sys, 'a11yStartIntent', {
            'action': 'android.media.action.MEDIA_PLAY_FROM_SEARCH',
            'package': pkg,
            'extras': {
              'query': q,
              'android.intent.extra.focus': 'vnd.android.cursor.item/*',
            },
          });
          if (r['ok'] != false) break;
        }
        await _fastCall(_sys, 'agentEnd', {});
        if (r['ok'] != false) {
          return q.isEmpty ? 'موزیکم دەست پێکرد.' : 'داوای لێدانی «$q»م نارد.';
        }
      }
      if (q.isNotEmpty) {
        // Play the first match directly. If it cannot be found, hand the task
        // to the agent: it opens the search and taps the first video itself.
        final smart = await _playYoutubeSmart(q);
        if (smart != null) return _ok(smart);
        final id = await _firstYoutubeId(q);
        if (id != null) {
          final r = await _fastCall(
              _dev, 'launchUrl', {'url': 'https://www.youtube.com/watch?v=$id'});
          if (r['ok'] != false && r['error'] == null) {
            return _ok('لە یوتوب «$q»م پەخش کرد.');
          }
        }
      }
      return null;
    }

    if (tokens.length >= 2 && _openWords.contains(tokens.last)) {
      final name = tokens
          .sublist(0, tokens.length - 1)
          .where((w) => w != 'ئەپی' && w != 'ئەپ')
          .join('')
          .toLowerCase();
      final pkg = _appNames[name];
      if (pkg != null) {
        final r = await _fastCall(_dev, 'launchApp', {'packageId': pkg});
        if (r['ok'] != false && r['error'] == null) return _ok('کردمەوە.');
      }
    }

    final low = t.toLowerCase();
    final findM = RegExp(r'(.+?)\s*(?:م|ت|ی)?\s*(?:بۆ\s*)?بدۆزەوە').firstMatch(low);
    if (findM != null && findM.group(1)!.trim().length >= 2 && !low.contains('ئەپ') && !low.contains('یوتوب')) {
      objectFindTarget = findM.group(1)!.trim();
      return 'باشە، بەدوای ${objectFindTarget} دەگەڕێم. ئامێرەکە بکەرەوە و پیشانی بدە.';
    }
    final themeWord = RegExp(r'تێم|ڕەنگی ئەپ|theme|dark mode|light mode|مۆدی تاریک|دارک مۆد').hasMatch(low);
    final wDark = RegExp(r'تاریک|ڕەش|دارک|dark').hasMatch(low);
    final wLight = RegExp(r'ڕووناک|سپی|لایت|light').hasMatch(low);
    if (themeWord && !low.contains('ئۆڤەر') && (wDark != wLight)) {
      themeRequest.value = wDark ? 'dark' : 'light';
      return wDark ? 'تێمی تاریکم دانا.' : 'تێمی ڕووناکم دانا.';
    }
    if ((low.contains('ئۆڤەر') || low.contains('overlay')) &&
        RegExp(r'ڕەنگ|بکە بە|بگۆڕە|color').hasMatch(low)) {
      const colorWords = [
        'ڕەش', 'رەش', 'سپی', 'سوور', 'شین', 'سەوز', 'زەرد', 'مۆر', 'پرتەقاڵی',
        'پەمەیی', 'خۆڵەمێشی', 'ئاسمانی', 'قاوەیی', 'black', 'white', 'red',
        'blue', 'green', 'yellow', 'purple', 'orange', 'pink', 'gray', 'grey',
        'brown', 'sky',
      ];
      String? bgName;
      String? fgName;
      for (final clause in low.split(RegExp(r'\s+و\s+|[،,]'))) {
        if (!colorWords.any((w) => clause.contains(w))) continue;
        if (RegExp(r'دەق|نووسین|فۆنت|text|font').hasMatch(clause)) {
          fgName ??= clause;
        } else {
          bgName ??= clause;
        }
      }
      if (bgName != null || fgName != null) {
        try {
          await _ovColor.invokeMethod<dynamic>('overlayState', <String, dynamic>{
            if (bgName != null) 'bgName': bgName,
            if (fgName != null) 'fgName': fgName,
          });
          return 'ڕەنگەکەم بۆ ئۆڤەرلا نارد (ئەگەر ئۆڤەرلا کراوەیە دەگۆڕێت).';
        } catch (_) {
          return 'نەمتوانی ڕەنگ بنێرم بۆ ئۆڤەرلا.';
        }
      }
    }
    final isBt = low.contains('بلوتوس') || low.contains('بلوتوث') || low.contains('bluetooth');
    final isWifi = RegExp(r'وای ?فای|wifi|wi-fi').hasMatch(low);
    final wantsOn = RegExp(r'هەڵکە|هەڵبکە|چالاک|turn on|enable').hasMatch(low);
    final wantsOff = RegExp(r'بکوژێنەوە|دایبخە|ناچالاک|turn off|disable').hasMatch(low);
    final wantsList = RegExp(r'جووتکراو|paired').hasMatch(low);

    if (isBt && wantsList && !wantsOn && !wantsOff) {
      final r = await _fastCall(_sys, 'listPairedBluetooth', {});
      if (r['needsPermission'] == true) return 'مۆڵەتی بلوتوسم نییە.';
      final devs = r['devices'];
      if (devs is List && devs.isNotEmpty) {
        final names = devs
            .map((d) => d is Map ? (d['name'] ?? '').toString() : '')
            .where((n) => n.isNotEmpty)
            .join('، ');
        return 'ئامێرە جووتکراوەکان: $names';
      }
      if (devs is List) return 'هیچ ئامێرێکی جووتکراو نییە.';
    }
    if ((isBt || isWifi) && (wantsOn || wantsOff)) {
      final r = await _fastCall(
          _sys, isBt ? 'setBluetoothEnabled' : 'setWifiEnabled', {'enable': wantsOn});
      if (r['ok'] != false && r['error'] == null) {
        if (r['requiresUserAction'] == true || r['method'] == 'settings_panel') {
          return 'پانێلەکەم کردەوە، خۆت بیگۆڕە.';
        }
        return wantsOn ? 'هەڵمکرد.' : 'کوژاندمەوە.';
      }
    }

    if (RegExp(r'فلاش|فڵاش|flashlight|torch|چرای مۆبایل').hasMatch(low)) {
      final tOn = RegExp(r'هەڵکە|هەڵبکە|بگیرسێنە|turn on|\bon\b').hasMatch(low);
      final tOff = RegExp(r'بکوژێنەوە|بیکوژێنەوە|دایبخە|turn off|\boff\b').hasMatch(low);
      if (tOn != tOff) {
        final r = await _fastCall(_sys, 'torch', {'on': tOn});
        if (r['ok'] != false && r['error'] == null) return _ok(tOn ? 'فلاشم هەڵکرد.' : 'فلاشم کوژاندەوە.');
        return 'نەمتوانی فلاش بگۆڕم (${r['error'] ?? 'نەزانراو'}).';
      }
    }

    if (isBt && !wantsOn && !wantsOff) {
      if (RegExp(r'نزیک|دەوروبەر|بدۆزەوە|بگەڕێ|scan|nearby').hasMatch(low)) {
        final r = await _fastCall(_sys, 'scanBluetooth', {});
        if (r['needsPermission'] == true) {
          return 'مۆڵەتی گەڕانی بلوتوسم نەبوو، داوام کرد؛ ڕێگە بدە و دووبارە بیڵێ.';
        }
        if (r['ok'] == false) {
          return r['error'] == 'bluetooth_off' ? 'بلوتوس کوژاوەتەوە؛ یەکەم هەڵی بکە.' : 'گەڕانی بلوتوس نەستا.';
        }
        final devs = (r['devices'] as List?) ?? const [];
        if (devs.isEmpty) {
          return 'هیچ ئامێرێکی نزیکم نەدۆزییەوە؛ دڵنیابە ئامێرەکە لە دۆخی جووتبوون (pairing) دایە.';
        }
        final names = devs
            .take(5)
            .map((d) => d is Map ? ('${d['name']}'.isEmpty ? 'بێ ناو' : '${d['name']}') : '')
            .join('، ');
        return 'نزیکترین ئامێرەکان: $names. بڵێ «پەیوەست بە» و ناوی ئامێرەکە.';
      }
      if (RegExp(r'پەیوەست|جووت بکە|connect|pair').hasMatch(low)) {
        final r = await _fastCall(_sys, 'bondBluetooth', {'query': low});
        if (r['needsPermission'] == true) return 'مۆڵەتی بلوتوسم نەبوو، داوام کرد؛ ڕێگە بدە و دووبارە بیڵێ.';
        if (r['error'] == 'no_scan') return 'یەکەم بڵێ «ئامێرە نزیکەکان بدۆزەوە».';
        if (r['error'] == 'ambiguous') {
          return 'کامیان؟ ${((r['names'] as List?) ?? const []).join('، ')}';
        }
        if (r['ok'] == false) return 'نەمتوانی جووتی بکەم.';
        return 'داوای جووتکردنی ${r['name']}م نارد؛ ئەگەر پەنجەرەیەک هات «Pair» بدە.';
      }
    }
    return null;
  }

  Future<bool> _isPhoneTask(String text) async {
    try {
      final out = await _llm(
        'Reply with exactly one word: PHONE or CHAT.',
        'Decide if the user message asks to operate the phone itself '
        '(open an app, play something in an app, search inside an app, set an '
        'alarm, change a setting, navigate to a page, send a message, call '
        'someone, etc.) or is just conversation / a general question.\n\n'
        'Message: $text',
      );
      final isPhone = out.toUpperCase().contains('PHONE');
      _toast('TEXO: classifier -> ${isPhone ? 'PHONE' : 'CHAT'}');
      return isPhone;
    } catch (e) {
      _toast('TEXO: classifier error: $e');
      return false;
    }
  }

  String? _pendingInput;
  DateTime? _pendingAt;
  static const Set<String> _yesWords = {
    'بەڵێ', 'بەلێ', 'بەڵی', 'ئەری', 'ئا', 'باشە', 'بکە', 'بیکە', 'ئۆکەی', 'دروستە', 'yes', 'ok', 'okay',
  };
  static const Set<String> _noWords = {
    'نەخێر', 'نەخیر', 'نا', 'نەکە', 'مەیکە', 'مەکە', 'وازبێنە', 'هەڵوەشێنەوە', 'no', 'cancel',
  };

  /// One model call: chat, act at once, or ask first. Any failure keeps the
  /// old behaviour (act at once).
  Future<_Intent> _classify(String text) async {
    try {
      final String raw = await _llm(
        'You analyse one spoken request (Kurdish Sorani, it may contain speech recognition mistakes). '
        'Reply with ONE JSON object only, no markdown, with keys: intent (CHAT, PHONE or WEB), '
        'risk (low, medium or high), confidence (0 to 1), confirm. '
        'PHONE means the user wants something DONE on the phone (open an app, play or search inside an app, alarm, call, message, setting). '
        'CHAT means conversation, an answer, advice, a story, a joke, a song or a poem said by the assistant. '
        'WEB means news, scores, prices or weather. '
        'risk: low = harmless and easy to undo (open an app, play media, volume, flashlight); '
        'medium = affects other people or data (call, send a message, set an alarm); '
        'high = deletes data, spends money or contacts many people. '
        'confidence: how sure you are that the text is a clear and correctly recognised request. '
        'confirm: only for PHONE, a short yes or no question in Kurdish Sorani that restates what you will do, '
        'for example asking whether to call a named person; otherwise null.',
        text,
      ).timeout(const Duration(seconds: 6));
      final Match? m = RegExp(r'\{[\s\S]*\}').firstMatch(raw);
      if (m == null) return const _Intent();
      final dynamic j = jsonDecode(m.group(0)!);
      if (j is! Map) return const _Intent();
      final String intent = '${j['intent']}'.toUpperCase();
      final String risk = '${j['risk']}'.toLowerCase();
      final double conf = (j['confidence'] is num) ? (j['confidence'] as num).toDouble() : 1.0;
      if (intent.contains('CHAT') || intent.contains('WEB')) return const _Intent(chat: true);
      final bool confirm = risk == 'medium' || risk == 'high' || conf < 0.6;
      String q = '${j['confirm'] ?? ''}'.trim();
      if (q.isEmpty || q == 'null') q = 'ئایا مەبەستت ئەمە بوو: «$text»؟';
      return _Intent(needsConfirm: confirm, question: q);
    } catch (_) {
      return const _Intent();
    }
  }

  /// Asks the model whether a short utterance tells the assistant to end the
  /// Live session. Any failure or doubt means false (the session stays on).
  Future<bool> judgeEnd(String text) async {
    try {
      final String ans = await _llm(
        "A user talks to a voice assistant. Decide if this utterance tells the assistant to END or deactivate itself now: stop listening, go to sleep, you are no longer needed, turn yourself off. It is NOT an end request if it asks for a task, asks a question, only says that something is finished, or turns a phone feature off such as flashlight, wifi or volume. The text is Kurdish Sorani and may contain speech recognition mistakes. Answer with ONE word: END or NO.",
        text,
      ).timeout(const Duration(seconds: 6));
      final String u = ans.toUpperCase();
      return u.contains("END") && !u.contains("NO");
    } catch (_) {
      return false;
    }
  }

  /// Translates news headlines into Central Kurdish (Sorani) without adding
  /// anything. Returns null on any failure, so the caller never reads a guess.
  Future<List<String>?> translateHeadlines(List<String> titles) async {
    if (titles.isEmpty) return <String>[];
    try {
      final StringBuffer numbered = StringBuffer();
      for (var i = 0; i < titles.length; i++) {
        numbered.writeln("${i + 1}. ${titles[i]}");
      }
      final String ans = await _llm(
        "Translate each numbered news headline into Central Kurdish (Sorani) in Arabic script. Keep every name and number exact. Do not add, remove or explain anything. Reply with the same numbering, one line per headline, nothing else.",
        numbered.toString(),
      ).timeout(const Duration(seconds: 15));
      final List<String> out = <String>[];
      for (final String line in ans.split("\n")) {
        final RegExpMatch? m = RegExp(r"^\s*\d+[.)-]\s*(.+)$").firstMatch(line);
        if (m != null) out.add(m.group(1)!.trim());
      }
      return out.length == titles.length ? out : null;
    } catch (_) {
      return null;
    }
  }

  /// Asks the model whether the request is an action on the phone or plain
  /// conversation. Any failure keeps the old behaviour (phone task).
  Future<bool> _intentIsChat(String text) async {
    try {
      final String ans = await _llm(
        'You decide what a spoken request (Kurdish Sorani, it may contain speech recognition mistakes) needs. '
        'Answer with ONE word. PHONE: the user asks to DO something on the phone (open an app, set an alarm, call, message, change a setting, search or play inside an app). '
        'CHAT: the user wants an answer, a conversation, advice, a story, a joke, a song or a poem said by the assistant itself, or asks any question. '
        'The words song or video alone do not mean PHONE unless the user clearly asks to open or play it on the phone. Answer only PHONE or CHAT.',
        text,
      ).timeout(const Duration(seconds: 6));
      final String u = ans.toUpperCase();
      return u.contains('CHAT') && !u.contains('PHONE');
    } catch (_) {
      return false;
    }
  }

  Future<String> _llm(String system, String user) async {
    final cfg = AgentConfig(
      id: 'phone_agent',
      name: 'Phone Agent',
      description: 'Phone control agent',
      systemPrompt: system,
      modelId: _modelId,
      temperature: 0.2,
      maxTokens: 2048,
    );
    final res = await providerGetter().complete(
      AIRequest(
        prompt: user,
        agentConfig: cfg,
        messages: [
          AIMessage.fromMap({'role': 'user', 'content': user}),
        ],
        temperature: 0.2,
        maxTokens: 2048,
      ),
    );
    return res.text;
  }

  Future<bool> _consent(String reason) async {
    try {
      final r = await _sys.invokeMethod<dynamic>('agentAsk', {'message': reason});
      return r is Map && r['allowed'] == true;
    } catch (_) {
      return false;
    }
  }

  void _toast(String m) {
    final msg = m.length > 140 ? m.substring(0, 140) : m;
    _sys
        .invokeMethod<dynamic>('agentToast', {'message': msg})
        .catchError((_) {});
  }
}

class _Intent {
  const _Intent({this.chat = false, this.needsConfirm = false, this.question = ''});
  final bool chat;
  final bool needsConfirm;
  final String question;
}

final AudioPlayer _successPlayer = AudioPlayer();

Future<void> _playSuccess() async {
  try {
    await _successPlayer.stop();
    await _successPlayer.play(AssetSource('audio/texo_click.wav'));
  } catch (_) {}
}
