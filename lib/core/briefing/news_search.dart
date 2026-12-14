import '../ai/gemini_key_pool.dart';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../ai/endpoint_validator.dart';
import '../ai/gemini_provider.dart';

/// Important news via Gemini + Google Search grounding. Sources are counted
/// from the grounding metadata, not from what the model claims.
class NewsSearch {
  NewsSearch._();

  static dynamic Function()? provider;

  static Future<String?> brief() async {
    try {
      final dynamic Function()? get = provider;
      if (get == null) return null;
      final dynamic p = get();
      final String? apiKey = await p.getApiKey() as String?;
      if (apiKey == null || apiKey.isEmpty) return null;
      final String baseUrl = EndpointValidator.normalizeTrailingSlash(
        (await p.getBaseUrl()) as String,
      );
      final dynamic storage = p.connectionStorage;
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
      return null;
    } catch (_) {
      return null;
    }
  }
}
