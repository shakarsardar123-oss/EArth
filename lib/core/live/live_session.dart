import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:shared_preferences/shared_preferences.dart';

import '../briefing/news_search.dart';
import '../briefing/weather_service.dart';
import '../log/app_log.dart';
import '../phone_agent/phone_control_hook.dart';
import 'gemini_live_client.dart';
import 'mic_capture.dart';
import 'pcm_player.dart';

enum LivePhase { listening, thinking, speaking }

/// One speech-to-speech session: the microphone streams while you talk and the
/// reply plays as it arrives. Talking loudly over the reply interrupts it.
class LiveVoiceSession {
  LiveVoiceSession({
    required String apiKey,
    required String systemInstruction,
    required this.onPhoneTask,
    required this.onEnd,
    required this.onPhase,
    required this.onLevel,
    required this.onUserText,
    required this.onReplyText,
    required this.onLost,
    required this.cameraFrame,
    required this.onPlayMedia,
    required this.onCameraLight,
    required this.onRemember,
    String language = 'ckb',
  }) : _client = GeminiLiveClient(
          apiKey: apiKey,
          systemInstruction: systemInstruction,
          functions: _functions,
          language: language,
        );

  final Future<String> Function(String request) onPhoneTask;
  final void Function() onEnd;
  final void Function(LivePhase) onPhase;
  final void Function(double) onLevel;
  final void Function(String) onUserText;
  final void Function(String) onReplyText;
  final void Function() onLost;
  final Uint8List? Function() cameraFrame;
  final Future<String> Function(String query, String app) onPlayMedia;
  final Future<String> Function() onCameraLight;
  final Future<String> Function(String fact) onRemember;
  Uint8List? _sentFrame;
  int _ticks = 0;

  final GeminiLiveClient _client;
  late final MicCapture _mic = MicCapture(_onMic);
  final PcmPlayer _player = PcmPlayer();
  final List<StreamSubscription<dynamic>> _subs = <StreamSubscription<dynamic>>[];
  Timer? _timer;

  bool muted = false;
  int _playUntil = 0;
  int _working = 0;
  double _micLevel = 0;
  double _outLevel = 0;
  bool _newTurn = true;
  final StringBuffer _user = StringBuffer();
  final StringBuffer _reply = StringBuffer();

  static const List<Map<String, dynamic>> _functions = <Map<String, dynamic>>[
    <String, dynamic>{
      'name': 'phone_task',
      'description':
          'Do something on the phone: alarms, reminders, calls, messages, opening apps, '
              'settings, or anything that needs the device.',
      'parameters': <String, dynamic>{
        'type': 'OBJECT',
        'properties': <String, dynamic>{
          'request': <String, dynamic>{
            'type': 'STRING',
            'description': "The user's request, in the user's own words.",
          },
          'confirmed': <String, dynamic>{
            'type': 'BOOLEAN',
            'description': 'True only after the user said yes to the question you asked.',
          },
        },
        'required': <String>['request'],
      },
    },
    <String, dynamic>{
      'name': 'play_media',
      'description': 'Play a song, singer or video. Use this for every music or video request, '
          'including changing to another singer.',
      'parameters': <String, dynamic>{
        'type': 'OBJECT',
        'properties': <String, dynamic>{
          'query': <String, dynamic>{'type': 'STRING', 'description': 'Singer or song name.'},
          'app': <String, dynamic>{'type': 'STRING', 'description': 'youtube or music.'},
        },
        'required': <String>['query'],
      },
    },
    <String, dynamic>{
      'name': 'camera_light',
      'description': 'Turn the flash light on or off while the camera is open.',
    },
    <String, dynamic>{
      'name': 'remember',
      'description': 'Save a lasting fact or preference the user tells you, for later sessions. '
          'Never save passwords or keys.',
      'parameters': <String, dynamic>{
        'type': 'OBJECT',
        'properties': <String, dynamic>{
          'fact': <String, dynamic>{'type': 'STRING', 'description': 'One short sentence.'},
        },
        'required': <String>['fact'],
      },
    },
    <String, dynamic>{
      'name': 'list_apps',
      'description': 'List the apps installed on this phone with their ids. '
          'Call it to choose the best app for a request.',
    },
    <String, dynamic>{
      'name': 'open_app',
      'description': 'Open an installed app by the id that list_apps returned.',
      'parameters': <String, dynamic>{
        'type': 'OBJECT',
        'properties': <String, dynamic>{
          'id': <String, dynamic>{'type': 'STRING', 'description': 'App id from list_apps.'},
        },
        'required': <String>['id'],
      },
    },
    <String, dynamic>{
      'name': 'forget',
      'description': 'Delete saved facts that contain this text, only when the user asks.',
      'parameters': <String, dynamic>{
        'type': 'OBJECT',
        'properties': <String, dynamic>{
          'text': <String, dynamic>{'type': 'STRING', 'description': 'Words from the fact.'},
        },
        'required': <String>['text'],
      },
    },
    <String, dynamic>{
      'name': 'read_screen',
      'description': 'Read the text that is on the phone screen now. Use when the user asks '
          'about what is on the screen.',
    },
    <String, dynamic>{
      'name': 'daily_report',
      'description': 'Time, weather, news and battery together, for a morning or daily report.',
    },
    <String, dynamic>{
      'name': 'phone_status',
      'description': 'Battery and network state of this phone.',
    },
    <String, dynamic>{
      'name': 'check_messages',
      'description': 'New message, email and call notifications of the last 24 hours.',
    },
    <String, dynamic>{
      'name': 'hand_outside',
      'description': 'Start hand control outside the app: shows the home screen with a hand cursor.',
    },
    <String, dynamic>{
      'name': 'end_session',
      'description': 'Stop listening when the user says goodbye, be quiet or go to sleep.',
    },
  ];

  bool get _speaking => DateTime.now().millisecondsSinceEpoch < _playUntil;

  Future<void> start() async {
    await _client.connect();
    _subs
      ..add(_client.audioChunks.listen(_onAudio))
      ..add(_client.interrupted.listen((_) => _silence()))
      ..add(_client.turnComplete.listen((_) {
        AppLog.write('live you="$_user" texo="$_reply"');
        _saveRecent('$_user', '$_reply');
        _newTurn = true;
      }))
      ..add(_client.heard.listen((String t) {
        if (_newTurn) {
          _user.clear();
          _reply.clear();
          _newTurn = false;
        }
        _user.write(t);
        onUserText(_user.toString());
      }))
      ..add(_client.said.listen((String t) {
        _reply.write(t);
        onReplyText(_reply.toString());
      }))
      ..add(_client.toolCalls.listen(_onTool))
      ..add(_client.lost.listen((_) {
        AppLog.write('live connection lost');
        onLost();
      }));
    AppLog.write('live connected');
    if (!await _mic.start()) {
      await stop();
      throw StateError('mic not available');
    }
    _timer = Timer.periodic(const Duration(milliseconds: 60), (_) {
      final bool out = _speaking;
      onPhase(out
          ? LivePhase.speaking
          : (_working > 0 ? LivePhase.thinking : LivePhase.listening));
      onLevel(out ? _outLevel : _micLevel);
      // About one camera frame a second, only when it is a new one.
      if (++_ticks % 16 == 0) {
        final Uint8List? frame = cameraFrame();
        if (frame != null && !identical(frame, _sentFrame)) {
          _sentFrame = frame;
          _client.sendImage(frame);
        }
      }
    });
    // Speak first: it shows the line is ready and offers the report.
    final String left = await _takeUnfinished();
    ask('$left' 'دەستپێکی پەیوەندییە. سڵاو بکە و تەنها بپرسە: «گەورەم، دەتەوێت زانیارییەکانی کەشوهەوا و '
        'پەیوەندی و نامەکانت پێ بڵێم؟» ئێستا هیچ ئامرازێک بانگ مەکە.');
  }

  static double _level(Uint8List pcm) {
    final ByteData data = ByteData.sublistView(pcm);
    final int n = pcm.length ~/ 2;
    if (n == 0) return 0;
    double sum = 0;
    for (int i = 0; i < n; i++) {
      final double v = data.getInt16(i * 2, Endian.little) / 32768;
      sum += v * v;
    }
    return math.min(1, math.sqrt(sum / n) * 5);
  }

  void _onMic(Uint8List chunk) {
    _micLevel = muted ? 0 : _level(chunk);
    // While the reply is playing, only a clear voice gets through, so the
    // speaker does not interrupt itself.
    final bool drop = muted || (_speaking && _micLevel < .45);
    _client.sendAudio(drop ? Uint8List(chunk.length) : chunk);
  }

  void _onAudio(Uint8List chunk) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    // 24 kHz, 16-bit mono: 48 bytes per millisecond.
    _playUntil = math.max(now, _playUntil) + chunk.length ~/ 48;
    _outLevel = _level(chunk);
    _newTurn = true;
    _player.write(chunk);
  }

  void _silence() {
    _playUntil = 0;
    _player.stop();
  }

  Future<void> _onTool(LiveToolCall call) async {
    if (call.name == 'end_session') {
      _client.sendToolResult(call, 'ok');
      Timer(const Duration(seconds: 2), onEnd);
      return;
    }
    _working++;
    String result;
    try {
      result = switch (call.name) {
        'play_media' => await onPlayMedia(
            '${call.args['query'] ?? ''}', '${call.args['app'] ?? 'music'}'),
        'camera_light' => await onCameraLight(),
        'remember' => await onRemember('${call.args['fact'] ?? ''}'),
        'list_apps' => await _listApps(),
        'open_app' => await _openApp('${call.args['id'] ?? ''}'),
        'forget' => await _forget('${call.args['text'] ?? ''}'),
        'read_screen' => await _readScreen(),
        'daily_report' => await _dailyReport(),
        'phone_status' => await _phoneStatus(),
        'check_messages' => await _checkMessages(),
        'hand_outside' => await const MethodChannel('hand/action').invokeMethod<bool>('run', 'هۆم') == true
            ? 'home screen opened; the hand cursor appears only if TEXO accessibility is on'
            : 'could not start it',
        _ => await _phoneTask(
            '${call.args['confirmed'] == true ? '__yes__' : '__direct__'} ${call.args['request'] ?? ''}'),
      };
    } catch (e) {
      result = 'failed: $e';
    }
    _working--;
    AppLog.write('live tool ${call.name} ${call.args} -> $result');
    _client.sendToolResult(call, result);
  }

  static const MethodChannel _apps = MethodChannel('hand/apps');

  Future<String> _listApps() async {
    final List<Object?> list = await _apps.invokeListMethod<Object?>('list') ?? <Object?>[];
    return list.map((Object? a) {
      final Map<Object?, Object?> m = a! as Map<Object?, Object?>;
      final String kind = m['game'] == true ? ' [game]' : (m['music'] == true ? ' [music]' : '');
      return '${m['name']} = ${m['id']}$kind';
    }).join('\n');
  }

  Future<String> _openApp(String id) async {
    final bool? ok = await _apps.invokeMethod<bool>('open', id);
    return ok == true ? 'opened' : 'could not open it';
  }

  Future<String> _forget(String text) async {
    final String t = text.trim();
    if (t.isEmpty) return 'nothing to forget';
    final SharedPreferences sp = await SharedPreferences.getInstance();
    final List<String> facts = sp.getStringList('live.facts') ?? <String>[];
    final int before = facts.length;
    facts.removeWhere((String f) => f.contains(t));
    await sp.setStringList('live.facts', facts);
    final List<String> recent = sp.getStringList('live.recent') ?? <String>[];
    recent.removeWhere((String f) => f.contains(t));
    await sp.setStringList('live.recent', recent);
    return 'removed ${before - facts.length}';
  }

  static const MethodChannel _system = MethodChannel('com.texo.texo/system_control');
  static const MethodChannel _device = MethodChannel('com.texo.texo/device');

  Future<String> _readScreen() async {
    final Map<String, dynamic>? r = await _system.invokeMapMethod<String, dynamic>('a11yRead');
    final List<dynamic> nodes = (r?['nodes'] as List<dynamic>?) ?? <dynamic>[];
    if (nodes.isEmpty) return 'could not read the screen; accessibility may be off';
    final StringBuffer b = StringBuffer('app: ${r?['pkg']}\n');
    for (final dynamic n in nodes) {
      final Map<Object?, Object?> m = n as Map<Object?, Object?>;
      final String t = '${m['text'] ?? m['desc'] ?? ''}'.trim();
      if (t.isNotEmpty) b.writeln(t);
      if (b.length > 4000) break;
    }
    return b.toString();
  }

  Future<String> _phoneStatus() async {
    final StringBuffer b = StringBuffer();
    for (final String method in <String>['getBatteryInfo', 'getNetworkInfo']) {
      try {
        b.writeln('$method: ${await _device.invokeMapMethod<String, dynamic>(method)}');
      } catch (e) {
        b.writeln('$method: unknown');
      }
    }
    return b.toString();
  }

  static String _clock(DateTime t) {
    final int h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final String part = t.hour < 12 ? 'بەیانی' : 'دوای نیوەڕۆ';
    return '$h:${t.minute.toString().padLeft(2, '0')} $part';
  }

  Future<String> _dailyReport() async {
    final Future<String?> weather = WeatherService.instance
        .briefing()
        .timeout(const Duration(seconds: 20), onTimeout: () => null);
    final Future<String?> news =
        NewsSearch.brief().timeout(const Duration(seconds: 40), onTimeout: () => null);
    return 'time: ${_clock(DateTime.now())}\n'
        'weather: ${await weather ?? 'unavailable'}\n'
        'news:\n${await news ?? 'NOT FETCHED. Use Google Search yourself now: up to five important news of the last 24 hours about the Kurdistan Region, Iraq and the world, name the source of each, and say which are unconfirmed.'}\n'
        '${await _phoneStatus()}';
  }

  Future<void> _saveRecent(String you, String reply) async {
    if (you.trim().isEmpty) return;
    String cut(String s) => s.length > 160 ? s.substring(0, 160) : s;
    final SharedPreferences sp = await SharedPreferences.getInstance();
    final List<String> recent = sp.getStringList('live.recent') ?? <String>[];
    recent.add('${cut(you.trim())} -> ${cut(reply.trim())}');
    while (recent.length > 12) {
      recent.removeAt(0);
    }
    await sp.setStringList('live.recent', recent);
  }

  final List<String> _queue = <String>[];
  bool _agentBusy = false;
  static const String _started = 'باشە، دەست پێ دەکەم.';

  Future<String> _phoneTask(String request) async {
    if (_agentBusy) {
      _queue.add(request);
      _saveTasks();
      return 'QUEUED. It starts by itself after the current task. Do not call it again.';
    }
    _agentBusy = true;
    _current = request;
    _saveTasks();
    // The agent works in the background; speak its real result when it ends.
    backgroundReport = (String message) {
      AppLog.write('live agent report: $message');
      _agentBusy = false;
      if (message == 'وەستێنرا.') _queue.clear();
      _current = null;
      _saveTasks();
      ask('ڕاپۆرتی کۆتایی کارەکە: «$message». تەنها ئەمە بە کوردی بە بەکارهێنەر بڵێ.');
      _runNext();
    };
    String r;
    try {
      r = await onPhoneTask(request).timeout(const Duration(seconds: 45));
    } catch (e) {
      _agentBusy = false;
      _current = null;
      _saveTasks();
      rethrow;
    }
    if (r == _started) {
      return 'STARTED, NOT finished. Say only that you are working on it. '
          'Do not state any result. The final report will arrive as a later message. '
          'Other requests may still be called; phone tasks are queued.';
    }
    _agentBusy = false;
    _current = null;
    _saveTasks();
    if (r.startsWith('CONFIRM:')) {
      return 'NOT DONE. Nothing has happened yet. Ask the user: ${r.substring(8)} '
          'If they say yes, call phone_task again with confirmed=true.';
    }
    return r;
  }

  String? _current;

  /// The running task and the waiting ones, so that closing Live loses nothing.
  Future<void> _saveTasks() async {
    final SharedPreferences sp = await SharedPreferences.getInstance();
    await sp.setStringList('live.tasks', <String>[if (_current != null) _current!, ..._queue]);
  }

  /// Unfinished tasks of the last session. They only run again if the user says yes.
  Future<String> _takeUnfinished() async {
    final SharedPreferences sp = await SharedPreferences.getInstance();
    final List<String> left = sp.getStringList('live.tasks') ?? <String>[];
    if (left.isEmpty) return '';
    await sp.remove('live.tasks');
    final String list =
        left.map((String t) => t.replaceFirst(RegExp(r'^__(direct|yes)__ '), '')).join('؛ ');
    return 'ئەم کارانە لە دانیشتنی پێشوو تەواو نەبوون: $list. دوای سڵاو باسیان بکە و بپرسە ئایا '
        'تەواویان بکەم. تا نەڵێت بەڵێ هیچیان مەکە. ';
  }

  Future<void> _runNext() async {
    if (_queue.isEmpty || _agentBusy) return;
    final String next = _queue.removeAt(0);
    AppLog.write('live next task: $next');
    try {
      final String r = await _phoneTask(next);
      if (!_agentBusy) {
        ask('ئەنجامی کاری دواتر: «$r». بە کورتی بە بەکارهێنەر بڵێ.');
        await _runNext();
      }
    } catch (e) {
      AppLog.write('live next task failed: $e');
      await _runNext();
    }
  }

  static const MethodChannel _notifs = MethodChannel('com.texo.texo/notifs');

  Future<String> _checkMessages() async {
    if (await _notifs.invokeMethod<bool>('enabled') != true) {
      return 'notification access is off; the user must allow it for TEXO in Settings';
    }
    final int since =
        DateTime.now().subtract(const Duration(hours: 24)).millisecondsSinceEpoch;
    final String list = await _notifs.invokeMethod<String>(
            'list', <String, Object?>{'since': since, 'all': false}) ??
        '[]';
    if (list == '[]') return 'no new notifications';
    final String text = (jsonDecode(list) as List<dynamic>).map((dynamic n) {
      final Map<String, dynamic> m = n as Map<String, dynamic>;
      final DateTime at = DateTime.fromMillisecondsSinceEpoch((m['time'] as num).toInt());
      final String hm = _clock(at);
      return 'app=${m['pkg']} from=${m['title']} text=${m['text']} time=$hm';
    }).join('\n');
    return 'The fire emoji is a Snapchat streak, not a message.\n'
        '${text.length > 4000 ? text.substring(text.length - 4000) : text}';
  }

  /// Sends a typed or already transcribed request into the conversation.
  void ask(String text) => _client.sendText(text);

  Future<void> stop() async {
    _timer?.cancel();
    for (final StreamSubscription<dynamic> s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _mic.stop();
    await _client.close();
    _silence();
  }
}
