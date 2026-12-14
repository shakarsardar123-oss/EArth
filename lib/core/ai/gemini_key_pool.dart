/// Multi-key support for Gemini.
///
/// - Key #1 stays in the original secure-storage slot.
/// - Extra keys (key only, no model / URL) are stored as a JSON list.
/// - [GeminiKeyManager] always uses the first usable key and moves to the
///   next one the moment a request is rejected (quota / invalid key), so
///   the user never notices. Every part of the app (chat, search, news,
///   speech, voice, Live) uses it.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'gemini_provider.dart' show GeminiProvider;

const String _kExtraKeysStorageKey = 'aura_gemini_extra_keys';

/// Maximum number of EXTRA keys the user can add.
const int kMaxExtraGeminiKeys = 100;

extension GeminiMultiKey on GeminiProvider {
  Future<List<String>> getExtraApiKeys() async {
    final String? raw = await secureStorage.read(key: _kExtraKeysStorageKey);
    if (raw == null || raw.isEmpty) return <String>[];
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return <String>[];
  }

  Future<void> setExtraApiKeys(List<String> keys) async {
    final Set<String> seen = <String>{};
    final List<String> cleaned = <String>[];
    for (final String k in keys) {
      final String t = k.trim();
      if (t.isEmpty || !seen.add(t)) continue;
      cleaned.add(t);
      if (cleaned.length >= kMaxExtraGeminiKeys) break;
    }
    if (cleaned.isEmpty) {
      await secureStorage.delete(key: _kExtraKeysStorageKey);
    } else {
      await secureStorage.write(
        key: _kExtraKeysStorageKey,
        value: jsonEncode(cleaned),
      );
    }
    GeminiKeyManager.instance.invalidate();
  }

  /// Primary key first, then the extras in the order the user added them.
  Future<List<String>> getAllApiKeys() async {
    final String? primary = await this.getApiKey();
    final List<String> all = <String>[];
    if (primary != null && primary.trim().isNotEmpty) all.add(primary.trim());
    for (final String k in await this.getExtraApiKeys()) {
      if (!all.contains(k)) all.add(k);
    }
    return all;
  }
}

class GeminiKeyManager {
  GeminiKeyManager._();
  static final GeminiKeyManager instance = GeminiKeyManager._();

  List<String> _keys = <String>[];
  bool _loaded = false;
  GeminiProvider? _attached;

  /// "key|model" (or "key|*" for every model) -> when it may be used again.
  final Map<String, DateTime> _cooldown = <String, DateTime>{};

  bool get hasMultiple => _keys.length > 1;
  int get keyCount => _keys.length;

  /// Remembers the app's provider so any part of the app can load the keys.
  void attach(GeminiProvider provider) {
    _attached ??= provider;
  }

  void invalidate() {
    _loaded = false;
  }

  Future<void> ensureLoaded(GeminiProvider provider, String? primary) async {
    final String p = (primary ?? '').trim();
    if (_loaded && (p.isEmpty || _keys.contains(p))) return;
    try {
      _keys = await provider.getAllApiKeys();
      _loaded = true;
    } catch (_) {}
  }

  /// Same as [ensureLoaded], for callers that do not hold the provider.
  Future<void> prepare([String? primary]) async {
    final GeminiProvider? p = _attached;
    if (p == null) return;
    await ensureLoaded(p, primary);
  }

  bool _cooling(String key, String model, DateTime now) {
    final DateTime? a = _cooldown['$key|$model'];
    if (a != null && now.isBefore(a)) return true;
    final DateTime? b = _cooldown['$key|*'];
    return b != null && now.isBefore(b);
  }

  /// Sticky choice: the first saved key that is not cooling for [model].
  String pick(String model, String fallback) {
    if (_keys.length < 2) return fallback;
    final DateTime now = DateTime.now();
    for (final String k in _keys) {
      if (!_cooling(k, model, now)) return k;
    }
    return fallback;
  }

  /// Call after a failed attempt. Returns true when [key] was put on
  /// cooldown AND another usable key exists, i.e. the caller should retry
  /// the same request immediately (the next [pick] gives the next key).
  bool handleFailure(String key, String model, int status, String body) {
    if (_keys.length < 2 || !_keys.contains(key)) return false;
    final DateTime now = DateTime.now();
    final String lower = body.toLowerCase();
    if (status == 429) {
      final bool daily = lower.contains('perday') || lower.contains('per day');
      Duration d = daily ? const Duration(hours: 2) : const Duration(seconds: 60);
      final RegExpMatch? m =
          RegExp(r'"retrydelay"\s*:\s*"(\d+)').firstMatch(lower);
      if (m != null && !daily) {
        final int s = int.parse(m.group(1)!);
        d = Duration(seconds: (s < 5 ? 5 : (s > 300 ? 300 : s)) + 1);
      }
      _cooldown['$key|$model'] = now.add(d);
    } else if (status == 400 &&
        (lower.contains('api_key_invalid') ||
            lower.contains('api key not valid'))) {
      _cooldown['$key|*'] = now.add(const Duration(hours: 12));
    } else if (status == 403) {
      _cooldown['$key|$model'] = now.add(const Duration(minutes: 30));
    } else {
      return false;
    }
    return _keys.any((String k) => !_cooling(k, model, now));
  }

  /// WebSocket (Live) failures arrive as close reasons / exceptions, not as
  /// HTTP codes. Returns true when it was a key problem and another key
  /// can be tried.
  bool handleLiveFailure(String key, String model, String text) {
    final String lower = text.toLowerCase();
    if (lower.contains('api key') ||
        lower.contains('api_key') ||
        lower.contains('not valid') ||
        lower.contains('permission') ||
        lower.contains('denied')) {
      return handleFailure(key, model, 400, 'API_KEY_INVALID');
    }
    if (lower.contains('quota') ||
        lower.contains('exhaust') ||
        lower.contains('exceed') ||
        lower.contains('429') ||
        lower.contains('limit') ||
        lower.contains('too many')) {
      return handleFailure(key, model, 429, text);
    }
    return false;
  }

  /// Sends a Gemini REST call and, if the key is rejected (quota / invalid),
  /// immediately repeats it with the next key. [send] gets the key to use.
  Future<http.Response> postWithFailover(
    String model,
    Future<http.Response> Function(String key) send, {
    String? primary,
  }) async {
    await prepare(primary);
    String key = pick(model, (primary ?? '').trim());
    for (int attempt = 0; ; attempt++) {
      final http.Response r = await send(key);
      if (r.statusCode >= 400 &&
          attempt < _keys.length &&
          handleFailure(key, model, r.statusCode, r.body)) {
        key = pick(model, key);
        continue;
      }
      return r;
    }
  }
}
