/// gemini_provider.dart
/// AURA Assistant – P1 Fix: Native Gemini AI Provider
///
/// Implements AIProvider using Google Gemini's native REST API
/// (POST /v1beta/models/{model}:generateContent?key={apikey})
/// instead of the broken OpenAI-compatible shim.
///
/// CRITICAL FIXES vs the old OpenAIProvider-for-Gemini approach:
/// 1. Uses Gemini-native auth: ?key= query parameter, NOT Authorization: Bearer
/// 2. Uses Gemini-native request format: contents[] with parts[]
/// 3. Uses Gemini-native response format: candidates[0].content.parts[0].text
/// 4. Robust error handling: empty body, non-JSON, HTTP errors, rate limits
/// 5. Never throws FormatException from jsonDecode on empty bodies
/// 6. Reports providerId as 'gemini' (not 'openai')
/// 7. AURA identity preserved: system prompt always includes Kurdish identity
library;

import 'gemini_key_pool.dart';
import 'dart:convert';

import '../text/assistant_status.dart';
import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../../domain/services/ai_service.dart';
import '../../services/ai/ai_provider.dart';
import '../../core/ai/ai_message.dart';
import '../../core/ai/ai_connection_storage.dart';
import '../../core/ai/provider_exception.dart';
import '../../core/ai/endpoint_validator.dart';
import '../../core/ai/model_discovery.dart';
import '../errors/result.dart';
import '../vision/live_vision_frame.dart';

/// Secure storage key for the Gemini API key.
const _geminiApiKeyStorageKey = 'aura_gemini_api_key';

/// Canonical Gemini native REST base URL (single source of truth).
///
/// This is the ONE place the Gemini base URL is defined. Both the live
/// chat request path and the settings "Test Connection" path resolve the
/// effective base URL through [GeminiProvider.resolveBaseUrl] and build
/// request URIs through [GeminiProvider.buildGenerateContentUri] /
/// [GeminiProvider.buildListModelsUri], so there is no second URL-building
/// implementation to drift out of sync.
const kGeminiDefaultBaseUrl =
    'https://generativelanguage.googleapis.com/v1beta';

/// Backwards-compatible internal alias for [kGeminiDefaultBaseUrl].
const _defaultGeminiBaseUrl = kGeminiDefaultBaseUrl;

/// Default Gemini model for chat.
const kDefaultGeminiChatModel = 'gemini-3.6-flash';

/// Native Gemini REST API provider implementation.
///
/// Makes actual HTTP requests to Google's Gemini API using the
/// native request/response format. API key is stored securely
/// in FlutterSecureStorage with a Gemini-specific key.
class GeminiProvider implements AIProvider, ModelDiscovery {
  /// When true, streamed chat requests may use Google Search (the answer can then
  /// be grounded in web pages, whose names are listed as sources).
  static bool searchEnabled = false;

  GeminiProvider({
    required this.secureStorage,
    this.connectionStorage,
    http.Client? httpClient,
  }) : _httpClient = httpClient ?? http.Client() {
    GeminiKeyManager.instance.attach(this);
  }

  final FlutterSecureStorage secureStorage;

  /// Optional [AIConnectionStorage] for reading the user-configured model.
  /// When null, falls back to [kDefaultGeminiChatModel].
  final AIConnectionStorage? connectionStorage;

  final http.Client _httpClient;

  @override
  String get id => 'gemini';

  @override
  String get displayName => 'Google Gemini';

  @override
  bool supportsModel(String modelId) => supportedModels.contains(modelId);

  @override
  List<String> get supportedModels => const ['gemini-3.6-flash', 'gemini-1.5-flash', 'gemini-1.5-pro', 'gemini-1.0-pro'];

  // ─── Single source of truth: base URL + request URI building ───────

  /// Resolves the effective Gemini base URL.
  ///
  /// Returns [kGeminiDefaultBaseUrl] when [stored] is null/empty, so the
  /// historical split-brain (GeminiProvider defaulting to the full URL
  /// while AIConnectionStorage defaulted to `''`) can no longer produce a
  /// malformed request URL. A non-empty stored value is used verbatim
  /// (after trailing-slash normalization).
  static String resolveBaseUrl(String? stored) {
    final trimmed = stored?.trim() ?? '';
    if (trimmed.isEmpty) return kGeminiDefaultBaseUrl;
    return EndpointValidator.normalizeTrailingSlash(trimmed);
  }

  /// Normalizes a base URL to its scheme+host root (strips any trailing
  /// `/v1beta` and trailing slashes), so we can re-append the correct
  /// versioned path exactly once.
  static String _rootBase(String? stored) {
    final resolved = resolveBaseUrl(stored);
    // Discard ANY path/query/fragment the stored value may carry — a user
    // may paste a full endpoint like ".../v1beta/models" by mistake, or an
    // old/corrupted save may leave extra segments — and rebuild from
    // scheme+host[+port] only. This guarantees buildGenerateContentUri /
    // buildListModelsUri can never produce a doubled path such as
    // ".../v1beta/models/v1beta/models".
    try {
      final uri = Uri.parse(resolved);
      if (uri.scheme.isEmpty || uri.host.isEmpty) return resolved;
      final portSuffix = uri.hasPort && uri.port != 0 ? ':${uri.port}' : '';
      return '${uri.scheme}://${uri.host}$portSuffix';
    } catch (_) {
      return resolved;
    }
  }

  /// Normalizes a model id for path use (strips any leading `models/`).
  static String _cleanModel(String model) => model
      .trim()
      .replaceAll(RegExp(r'^models/', caseSensitive: false), '')
      .replaceAll(RegExp(r'^models/', caseSensitive: false), '');

  /// Builds the native `generateContent` request URI.
  ///
  /// This is the ONE URI builder used by BOTH the live chat path and the
  /// settings connection test, guaranteeing they exercise the same URL.
  static Uri buildGenerateContentUri({
    required String? baseUrl,
    required String model,
    required String apiKey,
  }) {
    final root = _rootBase(baseUrl);
    final cleanModel = _cleanModel(model);
    return Uri.parse(
      '$root/v1beta/models/$cleanModel:generateContent?key=$apiKey',
    );
  }

  /// Builds the native `ListModels` discovery URI.
  static Uri buildListModelsUri({
    required String? baseUrl,
    required String apiKey,
  }) {
    final root = _rootBase(baseUrl);
    return Uri.parse('$root/v1beta/models?key=$apiKey&pageSize=1000');
  }

  /// Retrieves the stored Gemini API key from secure storage.
  Future<String?> getApiKey() =>
      secureStorage.read(key: _geminiApiKeyStorageKey);

  /// Stores the Gemini API key in secure storage.
  Future<void> setApiKey(String key) =>
      secureStorage.write(key: _geminiApiKeyStorageKey, value: key);

  /// Deletes the stored Gemini API key.
  Future<void> deleteApiKey() =>
      secureStorage.delete(key: _geminiApiKeyStorageKey);

  /// Retrieves the stored base URL from secure storage.
  /// Returns [_defaultGeminiBaseUrl] if nothing is stored.
  Future<String> getBaseUrl() async {
    final url = await secureStorage.read(key: 'aura_gemini_base_url');
    return url ?? _defaultGeminiBaseUrl;
  }

  /// Stores a custom Gemini base URL in secure storage.
  Future<void> setBaseUrl(String url) async {
    final result = EndpointValidator.validate(url);
    result.when(
      success: (validated) async {
        await secureStorage.write(key: 'aura_gemini_base_url', value: validated);
      },
      failure: (failure) {
        throw AIProviderException(
          message: failure.verdictReason ?? failure.message,
          errorCode: 'INVALID_BASE_URL',
          providerId: id,
        );
      },
    );
  }

  /// Clears any custom Gemini base URL, reverting future requests to
  /// [kGeminiDefaultBaseUrl].
  Future<void> clearBaseUrl() async {
    await secureStorage.delete(key: 'aura_gemini_base_url');
  }

  /// Converts AIMessage list to Gemini contents format.
  List<Map<String, dynamic>> _buildContents(
    AIRequest request,
  ) {
    final contents = <Map<String, dynamic>>[];
    final toolCallNames = <String, String>{};

    if (request.messages != null) {
      for (final msg in request.messages!) {
        // Convert assistant messages to Gemini model messages,
        // including native functionCall parts.
        if (msg.role == AIMessageRole.assistant) {
          final parts = <Map<String, dynamic>>[];

          if (msg.content.isNotEmpty) {
            parts.add({
              'text': msg.content,
            });
          }

          final toolCalls = msg.toolCalls;
          if (toolCalls != null && toolCalls.isNotEmpty) {
            for (final toolCall in toolCalls) {
              toolCallNames[toolCall.id] = toolCall.functionName;

              parts.add({
                'functionCall': {
                  'name': toolCall.functionName,
                  'args': toolCall.arguments,
                },
                if (toolCall.thoughtSignature != null)
                  'thoughtSignature': toolCall.thoughtSignature,
              });
            }
          }

          if (parts.isNotEmpty) {
            contents.add({
              'role': 'model',
              'parts': parts,
            });
          }

          continue;
        }

        // Convert internal tool results to Gemini functionResponse.
        if (msg.role == AIMessageRole.tool) {
          final functionName = toolCallNames[msg.toolCallId];

          if (functionName == null || functionName.isEmpty) {
            continue;
          }

          dynamic responseValue = msg.content;

          try {
            responseValue = jsonDecode(msg.content);
          } catch (_) {
            responseValue = {
              'result': msg.content,
            };
          }

          contents.add({
            'role': 'user',
            'parts': [
              {
                'functionResponse': {
                  'name': functionName,
                  'response': responseValue,
                },
              },
            ],
          });

          continue;
        }

        // System messages are handled separately through systemInstruction.
        // Other normal messages are Gemini user messages.
        if (msg.content.isEmpty) continue;

        final userParts = <Map<String, dynamic>>[
          {'text': msg.content},
        ];
        final attached = msg.metadata?['attachments'];
        if (attached is List) {
          for (final a in attached) {
            if (a is Map && a['data'] is String && a['mime'] is String) {
              userParts.add({
                'inlineData': {'mimeType': a['mime'], 'data': a['data']},
              });
            }
          }
        }
        contents.add({'role': 'user', 'parts': userParts});
      }
    }

    // Add user prompt if no conversation messages were supplied.
    if (request.messages == null || request.messages!.isEmpty) {
      contents.add({
        'role': 'user',
        'parts': [
          {'text': request.prompt},
        ],
      });
    }

    // LIVE-VISION: attach the current camera frame to the last user text message.
    final liveFrame = LiveVisionFrame.fresh();
    if (liveFrame != null) {
      for (var i = contents.length - 1; i >= 0; i--) {
        final c = contents[i];
        final parts = c['parts'];
        if (c['role'] == 'user' &&
            parts is List &&
            parts.any((p) => p is Map && p.containsKey('text'))) {
          final np = <dynamic>[
            ...parts,
            {'text': '(The next image is the live camera view from the user\'s phone right now.)'},
            {'inlineData': {'mimeType': 'image/jpeg', 'data': base64Encode(liveFrame)}},
          ];
          contents[i] = <String, dynamic>{...c, 'parts': np};
          break;
        }
      }
    }
    return contents;
  }

  /// Build the system instruction from the agent config.
  Map<String, dynamic>? _buildSystemInstruction(AIRequest request) {
    // Always ensure AURA identity is preserved
    const baseIdentity =
        'من تێکسۆی تایبەتی تۆم. وەڵامی کوردی سۆرانی بدەرەوە.';
    final systemPrompt = request.agentConfig.systemPrompt;
    if (systemPrompt.isEmpty && baseIdentity.isEmpty) return null;

    // Combine identity with any custom system prompt
    const appLaunchRules =
        'کاتێک داوای کردنەوەی ئەپێک دەکرێت، app_launch بەکاربهێنە و ناوی ئەپ یان package ID لە packageName بنێرە. '
        'ناوی نزیکیش تاقی بکەرەوە. تەنها دوای ئەنجامی launched=true بڵێ ئەپەکە کرایەوە؛ '
        'ئەگەر ئەنجام نەسەرکەوتوو بوو، بە ڕاستی ڕوونی بکەرەوە.';
    final combined = [
      baseIdentity,
      if (systemPrompt.isNotEmpty) systemPrompt,
      appLaunchRules,
    ].join('\n\n');

    return {
      'parts': [
        {'text': combined},
      ],
    };
  }

  /// Maps common lowercase/Dart-style type names to Gemini's required
  /// UPPERCASE JSON Schema type enum values.
  static const Map<String, String> _geminiTypeMap = {
    'string': 'STRING',
    'str': 'STRING',
    'int': 'INTEGER',
    'integer': 'INTEGER',
    'double': 'NUMBER',
    'float': 'NUMBER',
    'number': 'NUMBER',
    'num': 'NUMBER',
    'bool': 'BOOLEAN',
    'boolean': 'BOOLEAN',
    'list': 'ARRAY',
    'array': 'ARRAY',
    'map': 'OBJECT',
    'object': 'OBJECT',
    'dict': 'OBJECT',
  };

  /// Recursively walks a JSON Schema map and converts every 'type' value
  /// to the UPPERCASE format required by the Gemini API
  /// (STRING, INTEGER, NUMBER, BOOLEAN, ARRAY, OBJECT), including nested
  /// 'properties' and 'items' schemas.
  dynamic _normalizeSchemaTypes(dynamic node) {
    if (node is Map) {
      final result = <String, dynamic>{};
      node.forEach((key, value) {
        if (key == 'type' && value is String) {
          final normalized = _geminiTypeMap[value.toLowerCase()] ??
              value.toUpperCase();
          result[key] = normalized;
        } else if (key == 'properties' && value is Map) {
          final props = <String, dynamic>{};
          value.forEach((propKey, propValue) {
            props[propKey] = _normalizeSchemaTypes(propValue);
          });
          result[key] = props;
        } else if (key == 'items') {
          result[key] = _normalizeSchemaTypes(value);
        } else {
          result[key] = value is Map || value is List
              ? _normalizeSchemaTypes(value)
              : value;
        }
      });
      return result;
    } else if (node is List) {
      return node.map((e) => _normalizeSchemaTypes(e)).toList();
    }
    return node;
  }

  /// Removes fields Gemini rejects and fills in required ones.
  dynamic _cleanSchema(dynamic node, [String? nameHint]) {
    if (node is Map) {
      final out = <String, dynamic>{};
      node.forEach((key, value) {
        if (key == 'default' || key == 'example') return;
        if (key == 'properties' && value is Map) {
          final props = <String, dynamic>{};
          value.forEach((k, v) {
            props[k.toString()] = _cleanSchema(v, k.toString());
          });
          out[key.toString()] = props;
        } else if (key == 'items') {
          out[key.toString()] = _cleanSchema(value);
        } else {
          out[key.toString()] = value;
        }
      });
      if (out['type'] == 'ARRAY' && out['items'] == null) {
        final isNumeric = nameHint != null && nameHint.endsWith('_days');
        out['items'] = {'type': isNumeric ? 'INTEGER' : 'STRING'};
      }
      return out;
    }
    return node;
  }

  /// Build tool declarations in Gemini functionDeclarations format.
  List<Map<String, dynamic>>? _buildToolDeclarations(
    List<Map<String, dynamic>>? toolDefinitions,
  ) {
    if (toolDefinitions == null || toolDefinitions.isEmpty) return null;

    final declarations = toolDefinitions.map((tool) {
      final function = tool['function'] as Map<String, dynamic>? ?? tool;
      final rawParameters =
          function['parameters'] ?? tool['parameters'] ?? {};
      final normalizedParameters =
          _cleanSchema(_normalizeSchemaTypes(rawParameters))
              as Map<String, dynamic>;

      return <String, dynamic>{
        'name': function['name'] ?? tool['name'] ?? '',
        'description':
            function['description'] ?? tool['description'] ?? '',
        if ((normalizedParameters['properties'] as Map?)?.isNotEmpty ??
            false)
          'parameters': normalizedParameters,
      };
    }).toList();

    return [
      <String, dynamic>{
        'functionDeclarations': declarations,
      },
    ];
  }

  /// Newer Gemini models "think" before they answer, which adds many seconds
  /// before the first word and spends the daily quota faster. A voice assistant
  /// needs a quick answer, so thinking is kept to a minimum. If a model does not
  /// accept the field, the request is repeated once without it.
  Map<String, dynamic>? _thinkingConfigFor(String model) {
    final String m = model.toLowerCase();
    if (m.contains('gemini-3')) {
      return <String, dynamic>{'thinkingLevel': 'low'};
    }
    if (m.contains('2.5') && m.contains('flash')) {
      return <String, dynamic>{'thinkingBudget': 0};
    }
    return null;
  }

  static final Map<String, DateTime> _blockedUntil = <String, DateTime>{};

  static const List<String> _fallbackModels = <String>[
    'gemini-3.8-flash',
    'gemini-3.6-flash',
    'gemini-3.5-flash-lite',
    'gemini-3.1-flash-lite',
  ];

  List<String> _candidates(String first, Map<String, dynamic> body) {
    if (jsonEncode(body['tools'] ?? '').contains('google_search')) {
      return <String>[first];
    }
    final DateTime now = DateTime.now();
    final List<String> free = <String>{first, ..._fallbackModels}
        .where((String m) => (_blockedUntil[m]?.isAfter(now) ?? false) == false)
        .toList();
    return free.isEmpty ? <String>[first] : free;
  }

  bool _retryable(int code) => code == 404 || code == 429 || code >= 500;

  void _blockModel(String model, int code) {
    Duration? d;
    if (code == 429) d = const Duration(minutes: 5);
    if (code == 404) d = const Duration(hours: 6);
    if (code >= 500) d = const Duration(minutes: 1);
    if (d != null) _blockedUntil[model] = DateTime.now().add(d);
  }

  void _useThinking(Map<String, dynamic> body, String model) {
    final Map<String, dynamic> config =
        body['generationConfig'] as Map<String, dynamic>;
    final Map<String, dynamic>? thinking = _thinkingConfigFor(model);
    if (thinking == null) {
      config.remove('thinkingConfig');
    } else {
      config['thinkingConfig'] = thinking;
    }
  }

  Future<http.Response> _postWithFallback(String first,
      Map<String, dynamic> body, String baseUrl, String apiKey) async {
    final GeminiKeyManager keys = GeminiKeyManager.instance;
    await keys.ensureLoaded(this, apiKey);
    final Stopwatch watch = Stopwatch()..start();
    final List<String> models = _candidates(first, body);
    for (int i = 0; ; i++) {
      final String model = models[i];
      final bool last = i == models.length - 1 || watch.elapsed.inSeconds >= 20;
      _useThinking(body, model);
      final String key = keys.pick(model, apiKey);
      final Uri uri = buildGenerateContentUri(
          baseUrl: baseUrl, model: model, apiKey: key);
      Future<http.Response> send() => _httpClient
          .post(uri,
              headers: <String, String>{'Content-Type': 'application/json'},
              body: jsonEncode(body))
          .timeout(Duration(seconds: last ? 120 : 20));
      try {
        http.Response r = await send();
        if (r.statusCode == 400 && r.body.toLowerCase().contains('think')) {
          (body['generationConfig'] as Map<String, dynamic>).remove('thinkingConfig');
          r = await send();
        }
        if (r.statusCode >= 400 &&
            keys.handleFailure(key, model, r.statusCode, r.body)) {
          i--;
          continue;
        }
        _blockModel(model, r.statusCode);
        if (last || _retryable(r.statusCode) == false) return r;
      } on TimeoutException {
        _blockedUntil[model] = DateTime.now().add(const Duration(minutes: 1));
        if (last) rethrow;
      }
    }
  }

  Future<http.StreamedResponse> _sendWithFallback(String first,
      Map<String, dynamic> body, String baseUrl, String apiKey) async {
    final GeminiKeyManager keys = GeminiKeyManager.instance;
    await keys.ensureLoaded(this, apiKey);
    final Stopwatch watch = Stopwatch()..start();
    final List<String> models = _candidates(first, body);
    for (int i = 0; ; i++) {
      final String model = models[i];
      final bool last = i == models.length - 1 || watch.elapsed.inSeconds >= 15;
      _useThinking(body, model);
      final String key = keys.pick(model, apiKey);
      final Uri base = buildGenerateContentUri(
          baseUrl: baseUrl, model: model, apiKey: key);
      final Uri uri = base.replace(
        path: base.path.replaceFirst(':generateContent', ':streamGenerateContent'),
        queryParameters: <String, String>{'key': key, 'alt': 'sse'},
      );
      Future<http.StreamedResponse> send() {
        final http.Request request = http.Request('POST', uri)
          ..headers['Content-Type'] = 'application/json'
          ..body = jsonEncode(body);
        return _httpClient
            .send(request)
            .timeout(Duration(seconds: last ? 45 : 12));
      }

      try {
        http.StreamedResponse r = await send();
        if (r.statusCode == 400) {
          final String error = await r.stream.bytesToString();
          if (error.toLowerCase().contains('think')) {
            (body['generationConfig'] as Map<String, dynamic>).remove('thinkingConfig');
            r = await send();
          } else {
            if (keys.handleFailure(key, model, 400, error)) {
              i--;
              continue;
            }
            return http.StreamedResponse(
                Stream<List<int>>.value(utf8.encode(error)), 400);
          }
        }
        if ((r.statusCode == 429 || r.statusCode == 403) && keys.hasMultiple) {
          final String error = await r.stream.bytesToString();
          if (keys.handleFailure(key, model, r.statusCode, error)) {
            i--;
            continue;
          }
          r = http.StreamedResponse(
              Stream<List<int>>.value(utf8.encode(error)), r.statusCode,
              headers: r.headers, reasonPhrase: r.reasonPhrase);
        }
        _blockModel(model, r.statusCode);
        if (last || _retryable(r.statusCode) == false) return r;
        await r.stream.drain<void>();
      } on TimeoutException {
        _blockedUntil[model] = DateTime.now().add(const Duration(minutes: 1));
        if (last) rethrow;
      }
    }
  }

  @override
  Future<AIResponse> complete(AIRequest request) async {
    final apiKey = await getApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw AIProviderException(
        message:
            'Gemini API key not configured. Please set it in Settings.',
        statusCode: 401,
        errorCode: 'NO_API_KEY',
        providerId: id,
      );
    }

    final rawBaseUrl = await getBaseUrl();
    final cleanedBase = RegExp(r'https://[A-Za-z0-9._~:/?#@!$&*+,;=%-]+')
            .firstMatch(rawBaseUrl)
            ?.group(0) ??
        _defaultGeminiBaseUrl;
    final baseUrl = EndpointValidator.normalizeTrailingSlash(cleanedBase);

    // Use user-configured model from AIConnectionStorage if available,
    // otherwise fall back to the agent config modelId, then default.
    final rawModel = connectionStorage?.getModel() ??
        request.agentConfig.modelId ??
        kDefaultGeminiChatModel;
    var model = rawModel
        .replaceFirst(RegExp(r'^models/'), '')
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '');
    if (model.isEmpty) model = kDefaultGeminiChatModel;

    final temperature =
        request.temperature ?? request.agentConfig.temperature;
    final maxTokens = request.maxTokens ?? request.agentConfig.maxTokens;

    // Build the Gemini-native request body
    final body = <String, dynamic>{
      'contents': _buildContents(request),
      'generationConfig': <String, dynamic>{
        'temperature': temperature,
        'maxOutputTokens': maxTokens,
      },
    };
    final Map<String, dynamic>? thinking = _thinkingConfigFor(model);
    if (thinking != null) {
      (body['generationConfig'] as Map<String, dynamic>)['thinkingConfig'] = thinking;
    }

    // System instruction
    final systemInstruction = _buildSystemInstruction(request);
    if (systemInstruction != null) {
      body['systemInstruction'] = systemInstruction;
    }

    // Tool declarations
    final tools = _buildToolDeclarations(request.toolDefinitions);
    if (tools != null && tools.isNotEmpty) {
      body['tools'] = tools;
    }

    final stopwatch = Stopwatch()..start();

    try {
      // Gemini native API uses ?key= query param, NOT Authorization header.
      // URI built via the shared single-source-of-truth builder so the
      // live chat path and the settings connection test stay identical.
      final uri = buildGenerateContentUri(
        baseUrl: baseUrl,
        model: model,
        apiKey: apiKey,
      );

      final http.Response response =
          await _postWithFallback(model, body, baseUrl, apiKey);

      stopwatch.stop();

      // ── Robust error handling ──
      if (response.statusCode != 200) {
        // Try to parse error body, but handle empty/non-JSON gracefully
        String errorMessage;
        String? errorCode;
        try {
          if (response.body.isNotEmpty) {
            final errorBody = jsonDecode(response.body) as Map<String, dynamic>;
            final error = errorBody['error'] as Map<String, dynamic>?;
            errorMessage = error?['message'] as String? ??
                'Gemini API request failed with status ${response.statusCode}';
            errorCode = error?['status'] as String?;
          } else {
            errorMessage =
                'Gemini API request failed with status ${response.statusCode} (empty response body)';
          }
        } on FormatException {
          // Body exists but is not valid JSON
          errorMessage =
              'Gemini API returned status ${response.statusCode} with non-JSON body';
        } catch (e) {
          errorMessage =
              'Gemini API request failed with status ${response.statusCode}';
        }

        throw AIProviderException(
          message: errorMessage,
          statusCode: response.statusCode,
          errorCode: errorCode,
          providerId: id,
        );
      }

      // Parse successful response — handle empty body gracefully
      Map<String, dynamic> data;
      try {
        if (response.body.isEmpty) {
          throw AIProviderException(
            message: 'Gemini API returned 200 but with empty response body',
            statusCode: 200,
            errorCode: 'EMPTY_RESPONSE',
            providerId: id,
          );
        }
        data = jsonDecode(response.body) as Map<String, dynamic>;
      } on FormatException {
        throw AIProviderException(
          message:
              'Gemini API returned 200 but response body is not valid JSON',
          statusCode: 200,
          errorCode: 'INVALID_JSON',
          providerId: id,
        );
      }

      // Extract the text from candidates[0].content.parts[0].text
      final candidates = data['candidates'] as List<dynamic>?;
      if (candidates == null || candidates.isEmpty) {
        // Check for promptFeedback block (e.g., safety filtering)
        final promptFeedback =
            data['promptFeedback'] as Map<String, dynamic>?;
        if (promptFeedback != null) {
          final blockReason =
              promptFeedback['blockReason'] as String?;
          throw AIProviderException(
            message:
                'Gemini response blocked: ${blockReason ?? "unknown reason"}',
            statusCode: 200,
            errorCode: 'RESPONSE_BLOCKED',
            providerId: id,
          );
        }
        throw AIProviderException(
          message: 'Gemini API returned no candidates in response',
          statusCode: 200,
          errorCode: 'NO_CANDIDATES',
          providerId: id,
        );
      }

      final candidate = candidates.first as Map<String, dynamic>;
      final content = candidate['content'] as Map<String, dynamic>?;
      final parts = content?['parts'] as List<dynamic>?;

      // Extract text from parts
      String text = '';
      List<AIToolCall>? toolCalls;

      if (parts != null && parts.isNotEmpty) {
        for (final part in parts) {
          final partMap = part as Map<String, dynamic>;
          if (partMap.containsKey('text')) {
            text += partMap['text'] as String? ?? '';
          }
          // Handle function calls from Gemini
          if (partMap.containsKey('functionCall')) {
            final fc = partMap['functionCall'] as Map<String, dynamic>;
            toolCalls ??= [];
            toolCalls.add(AIToolCall(
              id: 'gemini_fc_${toolCalls.length}',
              functionName: fc['name'] as String? ?? '',
              arguments: fc['args'] as Map<String, dynamic>? ?? {},
              thoughtSignature: (partMap['thoughtSignature'] ?? partMap['thought_signature']) as String?,
            ));
          }
        }
      }

      final finishReason = candidate['finishReason'] as String?;
      final usageMetadata =
          data['usageMetadata'] as Map<String, dynamic>?;

      final aiResponse = AIResponse(
        text: text,
        modelId: model,
        conversationId: request.conversationId,
        finishReason: finishReason,
        latencyMs: stopwatch.elapsedMilliseconds,
        usage: usageMetadata != null
            ? AIUsage(
                promptTokens:
                    usageMetadata['promptTokenCount'] as int? ?? 0,
                completionTokens:
                    usageMetadata['candidatesTokenCount'] as int? ?? 0,
                totalTokens:
                    usageMetadata['totalTokenCount'] as int? ?? 0,
              )
            : null,
      );

      if (toolCalls != null && toolCalls.isNotEmpty) {
        aiResponse.toolCalls = toolCalls;
      }

      return aiResponse;
    } on AIProviderException {
      rethrow;
    } on http.ClientException catch (e) {
      throw AIProviderException(
        message: 'Network error: ${e.message}',
        providerId: id,
        originalError: e,
      );
    } on TimeoutException {
      throw AIProviderException(
        message: 'Request timed out after 120 seconds',
        providerId: id,
        errorCode: 'TIMEOUT',
      );
    } on FormatException catch (e) {
      // This should be rare with our guards, but just in case
      throw AIProviderException(
        message: 'Failed to parse Gemini response: ${e.message}',
        providerId: id,
        errorCode: 'PARSE_ERROR',
        originalError: e,
      );
    } catch (e) {
      throw AIProviderException(
        message: 'Unexpected error: $e',
        providerId: id,
        originalError: e,
      );
    }
  }

  @override
  Stream<AIResponse> streamComplete(AIRequest request) async* {
    final apiKey = await getApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw AIProviderException(
        message: 'Gemini API key not configured. Please set it in Settings.',
        statusCode: 401,
        errorCode: 'NO_API_KEY',
        providerId: id,
      );
    }

    final rawBaseUrl = await getBaseUrl();
    final cleanedBase = RegExp(r'https://[A-Za-z0-9._~:/?#@!$&*+,;=%-]+')
            .firstMatch(rawBaseUrl)
            ?.group(0) ??
        _defaultGeminiBaseUrl;
    final baseUrl = EndpointValidator.normalizeTrailingSlash(cleanedBase);

    final rawModel = connectionStorage?.getModel() ??
        request.agentConfig.modelId ??
        kDefaultGeminiChatModel;
    var model = rawModel
        .replaceFirst(RegExp(r'^models/'), '')
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '');
    if (model.isEmpty) model = kDefaultGeminiChatModel;

    final temperature =
        request.temperature ?? request.agentConfig.temperature;
    final maxTokens = request.maxTokens ?? request.agentConfig.maxTokens;

    final body = <String, dynamic>{
      'contents': _buildContents(request),
      'generationConfig': <String, dynamic>{
        'temperature': temperature,
        'maxOutputTokens': maxTokens,
      },
    };
    final Map<String, dynamic>? thinking = _thinkingConfigFor(model);
    if (thinking != null) {
      (body['generationConfig'] as Map<String, dynamic>)['thinkingConfig'] = thinking;
    }

    final systemInstruction = _buildSystemInstruction(request);
    if (systemInstruction != null) {
      body['systemInstruction'] = systemInstruction;
    }

    final tools = _buildToolDeclarations(request.toolDefinitions);
    if (tools != null && tools.isNotEmpty) {
      body['tools'] = tools;
    } else if (searchEnabled) {
      body['tools'] = <Map<String, dynamic>>[
        <String, dynamic>{'google_search': <String, dynamic>{}},
      ];
    }

    final generateUri = buildGenerateContentUri(
      baseUrl: baseUrl,
      model: model,
      apiKey: apiKey,
    );

    final uri = generateUri.replace(
      path: generateUri.path.replaceFirst(
        ':generateContent',
        ':streamGenerateContent',
      ),
      queryParameters: {
        'key': apiKey,
        'alt': 'sse',
      },
    );

    final http.Request httpRequest = http.Request('POST', uri)
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode(body);

    http.StreamedResponse response;

    try {
      response = await _sendWithFallback(model, body, baseUrl, apiKey);
    } on http.ClientException catch (e) {
      throw AIProviderException(
        message: 'Network error: ${e.message}',
        providerId: id,
        originalError: e,
      );
    } on TimeoutException {
      throw AIProviderException(
        message: 'Request timed out (no answer from Gemini)',
        providerId: id,
        errorCode: 'TIMEOUT',
      );
    }

    if (response.statusCode != 200) {
      final errorBody = await response.stream.bytesToString();

      String errorMessage =
          'Gemini streaming request failed with status '
          '${response.statusCode}';

      String? errorCode;

      try {
        if (errorBody.isNotEmpty) {
          final data = jsonDecode(errorBody) as Map<String, dynamic>;
          final error = data['error'] as Map<String, dynamic>?;
          if (error != null) {
            errorMessage =
                error['message'] as String? ?? errorMessage;
            errorCode = error['status'] as String?;
          }
        }
      } catch (_) {
        if (errorBody.isNotEmpty) {
          errorMessage = '$errorMessage: $errorBody';
        }
      }

      throw AIProviderException(
        message: errorMessage,
        statusCode: response.statusCode,
        errorCode: errorCode,
        providerId: id,
      );
    }

    final eventData = StringBuffer();
    final streamResponses = <AIResponse>[];

    void processEvent(String data) {
      if (data.trim().isEmpty || data.trim() == '[DONE]') {
        return;
      }

      final decoded = jsonDecode(data) as Map<String, dynamic>;
      final candidates = decoded['candidates'] as List<dynamic>?;

      if (candidates == null || candidates.isEmpty) {
        return;
      }

      final candidate = candidates.first as Map<String, dynamic>;
      final content = candidate['content'] as Map<String, dynamic>?;
      final parts = content?['parts'] as List<dynamic>?;

      // Web search: what it looked for and which pages it used.
      final grounding = candidate['groundingMetadata'];
      if (grounding is Map) {
        final queries = grounding['webSearchQueries'];
        if (queries is List && queries.isNotEmpty) {
          assistantStatus.value = 'گەڕان لە ئینتەرنێت: ${queries.first}';
        }
        final chunks = grounding['groundingChunks'];
        if (chunks is List) {
          final found = <String>[];
          for (final ch in chunks) {
            final web = ch is Map ? ch['web'] : null;
            if (web is Map) {
              final title = '${web['title'] ?? ''}'.trim();
              final uri = '${web['uri'] ?? ''}';
              final host = Uri.tryParse(uri)?.host ?? '';
              final label = title.isNotEmpty ? title : host;
              if (label.isNotEmpty && !found.contains(label)) found.add(label);
            }
          }
          if (found.isNotEmpty) assistantSources.value = found;
        }
      }

      var text = '';
      List<AIToolCall>? toolCalls;

      if (parts != null) {
        for (final part in parts) {
          final partMap = part as Map<String, dynamic>;

          if (partMap.containsKey('text')) {
            text += partMap['text'] as String? ?? '';
          }

          if (partMap.containsKey('functionCall')) {
            final fc = partMap['functionCall'] as Map<String, dynamic>;
            toolCalls ??= [];

            toolCalls.add(
              AIToolCall(
                id: 'gemini_fc_${toolCalls.length}',
                functionName: fc['name'] as String? ?? '',
                arguments: fc['args'] as Map<String, dynamic>? ?? {},
                thoughtSignature: (partMap['thoughtSignature'] ?? partMap['thought_signature']) as String?,
              ),
            );
          }
        }
      }

      if (text.isEmpty && (toolCalls == null || toolCalls.isEmpty)) {
        return;
      }

      final finishReason = candidate['finishReason'] as String?;
      final usageMetadata =
          decoded['usageMetadata'] as Map<String, dynamic>?;

      final aiResponse = AIResponse(
        text: text,
        modelId: model,
        conversationId: request.conversationId,
        finishReason: finishReason,
        usage: usageMetadata != null
            ? AIUsage(
                promptTokens:
                    usageMetadata['promptTokenCount'] as int? ?? 0,
                completionTokens:
                    usageMetadata['candidatesTokenCount'] as int? ?? 0,
                totalTokens:
                    usageMetadata['totalTokenCount'] as int? ?? 0,
              )
            : null,
      );

      if (toolCalls != null && toolCalls.isNotEmpty) {
        aiResponse.toolCalls = toolCalls;
      }

      streamResponses.add(aiResponse);
    }

    try {
      await for (final line in response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (line.isEmpty) {
          if (eventData.isNotEmpty) {
            final data = eventData.toString();
            eventData.clear();

            processEvent(data);
            while (streamResponses.isNotEmpty) {
              yield streamResponses.removeAt(0);
            }
          }
          continue;
        }

        if (line.startsWith('data:')) {
          final data = line.substring(5).trimLeft();
          if (eventData.isNotEmpty) {
            eventData.write('\n');
          }
          eventData.write(data);
        }
      }

      if (eventData.isNotEmpty) {
        processEvent(eventData.toString());
        while (streamResponses.isNotEmpty) {
          yield streamResponses.removeAt(0);
        }
      }
    } on FormatException catch (e) {
      throw AIProviderException(
        message: 'Failed to parse Gemini streaming response: ${e.message}',
        providerId: id,
        errorCode: 'PARSE_ERROR',
        originalError: e,
      );
    } on http.ClientException catch (e) {
      throw AIProviderException(
        message: 'Network error: ${e.message}',
        providerId: id,
        originalError: e,
      );
    }
  }

  // ─── ModelDiscovery ────────────────────────────────────────

  /// Discovers models via Gemini's native `ListModels` endpoint.
  ///
  /// Only models whose `supportedGenerationMethods` include
  /// `generateContent` are marked chat-capable, so embedding / imagen /
  /// audio / AQA models are naturally excluded by the capability filter.
  /// On any failure a structured [AIProviderException] is thrown — never a
  /// raw FormatException/SocketException.
  @override
  Future<List<AIModelInfo>> listModels() async {
    final apiKey = await getApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw AIProviderException(
        message: 'Gemini API key not configured. Please set it in Settings.',
        statusCode: 401,
        errorCode: 'NO_API_KEY',
        providerId: id,
      );
    }

    final uri = buildListModelsUri(baseUrl: await getBaseUrl(), apiKey: apiKey);

    try {
      final response = await _httpClient
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 30));

      if (response.statusCode != 200) {
        String errorMessage;
        String? errorCode;
        try {
          if (response.body.isNotEmpty) {
            final errorBody =
                jsonDecode(response.body) as Map<String, dynamic>;
            final error = errorBody['error'] as Map<String, dynamic>?;
            errorMessage = error?['message'] as String? ??
                'Gemini ListModels failed with status ${response.statusCode}';
            errorCode = error?['status'] as String?;
          } else {
            errorMessage =
                'Gemini ListModels failed with status ${response.statusCode} (empty body)';
          }
        } on FormatException {
          errorMessage =
              'Gemini ListModels returned status ${response.statusCode} with non-JSON body';
        }
        throw AIProviderException(
          message: errorMessage,
          statusCode: response.statusCode,
          errorCode: errorCode,
          providerId: id,
        );
      }

      Map<String, dynamic> data;
      try {
        data = jsonDecode(response.body) as Map<String, dynamic>;
      } on FormatException {
        throw AIProviderException(
          message: 'Gemini ListModels returned a non-JSON body',
          statusCode: 200,
          errorCode: 'INVALID_JSON',
          providerId: id,
        );
      }

      final rawModels = data['models'] as List<dynamic>? ?? const [];
      final result = <AIModelInfo>[];
      for (final raw in rawModels) {
        if (raw is! Map<String, dynamic>) continue;
        final name = raw['name'] as String? ?? '';
        if (name.isEmpty) continue;
        final normalized = _cleanModel(name);
        final methods = (raw['supportedGenerationMethods'] as List<dynamic>?)
                ?.map((m) => m.toString())
                .toList() ??
            const <String>[];
        final supportsChat = methods.contains('generateContent');
        final category =
            _categorize(normalized, methods, supportsChat: supportsChat);
        result.add(AIModelInfo(
          id: normalized,
          rawId: name,
          category: category,
          supportsChat: supportsChat && category == AIModelCategory.chat,
          // Gemini flash/pro families support function calling.
          supportsTools: supportsChat &&
              (normalized.contains('flash') || normalized.contains('pro')),
          displayName: raw['displayName'] as String?,
        ));
      }
      return result;
    } on AIProviderException {
      rethrow;
    } on http.ClientException catch (e) {
      throw AIProviderException(
        message: 'Network error during model discovery: ${e.message}',
        providerId: id,
        originalError: e,
      );
    } on TimeoutException {
      throw AIProviderException(
        message: 'Model discovery timed out',
        providerId: id,
        errorCode: 'TIMEOUT',
      );
    } catch (e) {
      throw AIProviderException(
        message: 'Unexpected error during model discovery: $e',
        providerId: id,
        originalError: e,
      );
    }
  }

  /// Classifies a Gemini model id into a coarse capability category.
  static AIModelCategory _categorize(
    String id,
    List<String> methods, {
    required bool supportsChat,
  }) {
    final lower = id.toLowerCase();
    if (lower.contains('embedding') || lower.contains('embed')) {
      return AIModelCategory.embedding;
    }
    if (lower.contains('imagen') || lower.contains('image')) {
      return AIModelCategory.image;
    }
    if (lower.contains('tts') ||
        lower.contains('audio') ||
        lower.contains('speech')) {
      return AIModelCategory.audio;
    }
    if (lower.contains('aqa')) return AIModelCategory.other;
    if (supportsChat) return AIModelCategory.chat;
    return AIModelCategory.other;
  }
}
