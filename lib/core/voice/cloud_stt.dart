/// cloud_stt.dart
/// Fast Sorani speech-to-text through the Gemini API, using the SAME provider
/// (key, base URL and model) the app already uses for chat. Returns null on any
/// failure so the caller can fall back to the on-device Vekol model.
library;

import '../ai/gemini_key_pool.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../ai/gemini_provider.dart'
    show GeminiProvider, kDefaultGeminiChatModel;

class CloudStt {
  CloudStt._();
  static final CloudStt instance = CloudStt._();

  static const Duration _timeout = Duration(seconds: 10);

  /// Set by the app: returns the Gemini provider the app itself uses (or null).
  GeminiProvider? Function()? resolver;

  /// Set by the app: transcribes through the SAME provider the chat uses (its
  /// key, base URL and model). This is tried first.
  Future<String?> Function(String wavBase64)? transcriber;

  late final GeminiProvider _standalone =
      GeminiProvider(secureStorage: const FlutterSecureStorage());

  /// Last result, for diagnostics ("ok", "http 404", "no key", ...).
  String lastStatus = 'not used yet';

  String? _key;
  DateTime _keyCheckedAt = DateTime.fromMillisecondsSinceEpoch(0);

  GeminiProvider _provider() => resolver?.call() ?? _standalone;

  /// True when speech can be sent to the cloud.
  Future<bool> available() async => transcriber != null || await _hasKey();

  /// True when an API key is stored (re-checked at most every 20 s).
  Future<bool> _hasKey() async {
    final DateTime now = DateTime.now();
    if (_key == null || now.difference(_keyCheckedAt).inSeconds > 20) {
      try {
        _key = (await _provider().getApiKey())?.trim();
        if ((_key ?? '').isEmpty && resolver != null) {
          _key = (await _standalone.getApiKey())?.trim();
        }
      } catch (_) {
        _key = null;
      }
      _keyCheckedAt = now;
    }
    final bool ok = _key != null && _key!.isNotEmpty;
    if (!ok) lastStatus = 'no key';
    return ok;
  }

  static const String prompt = _prompt;

  static const String _prompt =
      'Transcribe this Central Kurdish (Sorani) audio exactly, in Kurdish Arabic '
      'script. Write app names in Kurdish script (یوتیوب، تیکتۆک، سناپچات، فەیسبووک، ئینستاگرام، واتسئاپ، تێلێگرام، گووگڵ، کرۆم، سپۆتیفای، کلاش ئۆف کلانس، تێکسۆ). '
      'Common commands: بکەرەوە، بدۆزەوە، بخوێنەرەوە، سێرچ بکە، بنووسە، بیرم بخەرەوە. '
      'Output only the transcription. If there is no speech, output nothing.';

  static const List<String> _models = <String>[
    'gemini-3.5-flash-lite',
    'gemini-3.1-flash-lite',
    kDefaultGeminiChatModel,
  ];

  final Map<String, DateTime> _blockedUntil = <String, DateTime>{};

  void _block(String model, Duration d) {
    _blockedUntil[model] = DateTime.now().add(d);
  }

  List<String> _candidates() {
    final DateTime now = DateTime.now();
    final List<String> free = _models
        .where((String m) => (_blockedUntil[m]?.isAfter(now) ?? false) == false)
        .toList();
    return free.isEmpty ? _models : free;
  }

  Future<http.Response> _post(
      GeminiProvider p, String model, String wav, bool fast) async {
    final GeminiKeyManager keys = GeminiKeyManager.instance;
    await keys.prepare(_key);
    String used = keys.pick(model, _key ?? '');
    for (int n = 0; ; n++) {
      _key = used;
      final http.Response r = await _postOnce(p, model, wav, fast);
      if (r.statusCode >= 400 &&
          n < keys.keyCount &&
          keys.handleFailure(used, model, r.statusCode, r.body)) {
        used = keys.pick(model, used);
        continue;
      }
      return r;
    }
  }

  Future<http.Response> _postOnce(
      GeminiProvider p, String model, String wav, bool fast) async {
    final String baseUrl = await p.getBaseUrl();
    final Uri uri = GeminiProvider.buildGenerateContentUri(
      baseUrl: baseUrl,
      model: model,
      apiKey: _key ?? '',
    );
    final Map<String, Object?> config = <String, Object?>{
      'temperature': 0,
      'maxOutputTokens': 384,
    };
    if (fast) {
      config['thinkingConfig'] = <String, Object?>{'thinkingLevel': 'minimal'};
    }
    final Map<String, Object?> body = <String, Object?>{
      'contents': <Object?>[
        <String, Object?>{
          'role': 'user',
          'parts': <Object?>[
            <String, Object?>{'text': _prompt},
            <String, Object?>{
              'inline_data': <String, Object?>{'mime_type': 'audio/wav', 'data': wav},
            },
          ],
        },
      ],
      'generationConfig': config,
    };
    return http
        .post(
          uri,
          headers: const <String, String>{'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(_timeout);
  }

  /// Transcribes a base64 WAV (16 kHz, mono). Returns the text ('' when there
  /// was no speech) or null when the cloud could not be used.
  Future<String?> transcribe(String wavBase64) async {
    try {
      if (await _hasKey() == false) return null;
      final GeminiProvider p = _provider();
      final Stopwatch watch = Stopwatch()..start();
      http.Response? got;
      String model = '';
      for (final String m in _candidates()) {
        if (watch.elapsed.inSeconds >= 15) break;
        model = m;
        try {
          http.Response res = await _post(p, m, wavBase64, true);
          if (res.statusCode == 400) {
            res = await _post(p, m, wavBase64, false);
          }
          if (res.statusCode == 200) {
            got = res;
            break;
          }
          lastStatus = 'http ${res.statusCode} ($m)';
          if (res.statusCode == 401 || res.statusCode == 403) break;
          if (res.statusCode == 429) _block(m, const Duration(minutes: 5));
          if (res.statusCode == 404) _block(m, const Duration(hours: 6));
          if (res.statusCode >= 500) _block(m, const Duration(minutes: 1));
        } on TimeoutException {
          lastStatus = 'timeout ($m)';
          _block(m, const Duration(minutes: 1));
        }
      }
      if (got == null) return null;
      final http.Response r = got;
      final Object? decoded = jsonDecode(utf8.decode(r.bodyBytes));
      if (decoded is! Map) return null;
      final Object? cands = decoded['candidates'];
      lastStatus = 'ok ($model)';
      if (cands is! List || cands.isEmpty) return '';
      final Object? content = (cands.first as Map)['content'];
      if (content is! Map) return '';
      final Object? parts = content['parts'];
      if (parts is! List) return '';
      final StringBuffer out = StringBuffer();
      for (final Object? part in parts) {
        if (part is Map && part['text'] is String) out.write(part['text']);
      }
      return out
          .toString()
          // Write Kurdish letters one way, so commands are recognised.
          .replaceAll('\u0647\u200C', '\u06D5')
          .replaceAll('\u06BE', '\u0647')
          .trim()
          .replaceAll(RegExp('^["\u201C\u201D]+|["\u201C\u201D]+\$'), '')
          .trim();
    } catch (e) {
      lastStatus = 'error: $e';
      return null;
    }
  }
}
