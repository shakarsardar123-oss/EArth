import '../ai/gemini_key_pool.dart';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../ai/endpoint_validator.dart';
import '../ai/gemini_provider.dart';
import '../log/app_log.dart';

/// Important news via Gemini + Google Search grounding. Sources are counted
/// from the grounding metadata, not from what the model claims.
class NewsSearch {
  NewsSearch._();

  static dynamic Function()? provider;

  static Future<String?> brief({void Function(String)? onLine}) async {
    try {
      final dynamic Function()? get = provider;
      if (get == null) {
        AppLog.write('news failed: no provider');
        return null;
      }
      final dynamic p = get();
      final String? apiKey = await p.getApiKey() as String?;
      if (apiKey == null || apiKey.isEmpty) {
        AppLog.write('news failed: no api key');
        return null;
      }
      final String baseUrl = EndpointValidator.normalizeTrailingSlash(
        (await p.getBaseUrl()) as String,
      );
      dynamic storage;
      try {
        storage = p.connectionStorage;
      } catch (_) {}
      final String model = (storage?.getModel() as String?) ?? kDefaultGeminiChatModel;
      final String today = DateTime.now().toIso8601String().substring(0, 10);
      final Map<String, dynamic> body = <String, dynamic>{
        'contents': <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'parts': <Map<String, dynamic>>[
              <String, dynamic>{
                'text': 'Today is $today. Search the web for the most important news '
                    'of the last 24 hours about the Kurdistan Region, Iraq and the world. '
                    'Write at most five items in Central Kurdish (Sorani), one short '
                    'sentence per line, no introduction, no numbering, no links. '
                    'Report only what the search results say. Say something is false '
                    'only if a fact-checker says so, and name it.',
              },
            ],
          },
        ],
        'tools': <Map<String, dynamic>>[
          <String, dynamic>{'google_search': <String, dynamic>{}},
        ],
        'generationConfig': <String, dynamic>{
          'temperature': 0.2,
          'maxOutputTokens': 2000,
        },
      };
      if (onLine != null) return await _stream(baseUrl, model, apiKey, body, onLine);
      final http.Response res = await GeminiKeyManager.instance.postWithFailover(model, (String k) => http
          .post(
            GeminiProvider.buildGenerateContentUri(
              baseUrl: baseUrl,
              model: model,
              apiKey: k,
            ),
            headers: <String, String>{'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 40)), primary: apiKey);
      if (res.statusCode == 200) {
        final dynamic data = jsonDecode(utf8.decode(res.bodyBytes));
        final dynamic cand = data['candidates'][0];
        final StringBuffer text = StringBuffer();
        for (final dynamic part in cand['content']['parts'] as List<dynamic>) {
          final dynamic t = part['text'];
          if (t is String) text.write(t);
        }
        final dynamic gm = cand['groundingMetadata'];
        final List<dynamic> chunks = (gm?['groundingChunks'] as List<dynamic>?) ?? <dynamic>[];
        final List<dynamic> supports = (gm?['groundingSupports'] as List<dynamic>?) ?? <dynamic>[];
        final List<String> out = <String>[];
        for (final String raw in text.toString().split('\n')) {
          final String line = raw.trim();
          if (line.length < 15) continue;
          final Set<String> names = <String>{};
          for (final dynamic s in supports) {
            final dynamic seg = s['segment']?['text'];
            if (seg is String && seg.trim().length > 10 &&
                (line.contains(seg.trim()) || seg.contains(line))) {
              for (final dynamic i in (s['groundingChunkIndices'] as List<dynamic>?) ?? <dynamic>[]) {
                if (i is int && i >= 0 && i < chunks.length) {
                  final dynamic title = chunks[i]['web']?['title'];
                  if (title is String && title.isNotEmpty) names.add(title);
                }
              }
            }
          }
          if (names.isEmpty) continue;
          final String note = names.length >= 2
              ? 'لە ${names.length} سەرچاوە دۆزرایەوە، وەک ${names.take(2).join(" و ")}'
              : 'تەنها لە ${names.first}، پشتڕاست نەکراوەتەوە';
          out.add('${line.replaceAll("*", "")} — $note.');
        }
        if (out.isEmpty) return null;
        return out.join('\n');
      }
      AppLog.write('news failed: http ${res.statusCode}');
      return null;
    } catch (e) {
      AppLog.write('news failed: ${e.runtimeType}');
      return null;
    }
  }

  /// Speaks each line as it arrives; returns the closing note about sources.
  static Future<String?> _stream(String baseUrl, String model, String apiKey,
      Map<String, dynamic> body, void Function(String) onLine) async {
    final Uri base = GeminiProvider.buildGenerateContentUri(
        baseUrl: baseUrl, model: model, apiKey: apiKey);
    if (!base.path.contains(':generateContent')) return null;
    final Uri uri = base.replace(
      path: base.path.replaceFirst(':generateContent', ':streamGenerateContent'),
      queryParameters: <String, String>{...base.queryParameters, 'alt': 'sse'},
    );
    final http.Client client = http.Client();
    final List<String> lines = <String>[];
    final StringBuffer pending = StringBuffer();
    dynamic gm;
    void emit(String raw) {
      final String line = raw.replaceAll('*', '').trim();
      if (line.length < 15) return;
      lines.add(line);
      onLine(line);
    }

    try {
      final http.Request req = http.Request('POST', uri)
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode(body);
      final http.StreamedResponse res =
          await client.send(req).timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return null;
      final Stream<String> rows = const LineSplitter()
          .bind(utf8.decoder.bind(res.stream))
          .timeout(const Duration(seconds: 30));
      await for (final String row in rows) {
        if (!row.startsWith('data:')) continue;
        final dynamic data = jsonDecode(row.substring(5).trim());
        final dynamic cands = data['candidates'];
        if (cands is! List || cands.isEmpty) continue;
        final dynamic cand = cands[0];
        if (cand['groundingMetadata']?['groundingSupports'] != null) {
          gm = cand['groundingMetadata'];
        }
        for (final dynamic part
            in (cand['content']?['parts'] as List<dynamic>?) ?? <dynamic>[]) {
          final dynamic t = part['text'];
          if (t is String) pending.write(t);
        }
        final List<String> split = pending.toString().split('\n');
        pending.clear();
        pending.write(split.removeLast());
        split.forEach(emit);
      }
      emit(pending.toString());
    } catch (_) {
      if (lines.isEmpty) return null;
    } finally {
      client.close();
    }
    if (lines.isEmpty) return null;

    final List<dynamic> chunks = (gm?['groundingChunks'] as List<dynamic>?) ?? <dynamic>[];
    final List<dynamic> supports = (gm?['groundingSupports'] as List<dynamic>?) ?? <dynamic>[];
    final List<String> weak = <String>[];
    for (final String line in lines) {
      final Set<String> names = <String>{};
      for (final dynamic s in supports) {
        final dynamic seg = s['segment']?['text'];
        if (seg is String && seg.trim().length > 10 &&
            (line.contains(seg.trim()) || seg.contains(line))) {
          for (final dynamic i in (s['groundingChunkIndices'] as List<dynamic>?) ?? <dynamic>[]) {
            if (i is int && i >= 0 && i < chunks.length) {
              final dynamic title = chunks[i]['web']?['title'];
              if (title is String && title.isNotEmpty) names.add(title);
            }
          }
        }
      }
      if (names.length < 2) weak.add(line.split(' ').take(7).join(' '));
    }
    if (weak.isEmpty) return 'گەورەم، هەموویان لە دوو سەرچاوە یان زیاتر دۆزرانەوە.';
    return 'گەورەم، ئەمانە پشتڕاست نەکراونەتەوە، چونکە دوو سەرچاوەم بۆیان نەدۆزییەوە: ${weak.join("؛ ")}.';
  }
}
