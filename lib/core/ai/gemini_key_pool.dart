/// Multi-key support for Gemini: the first key stays where it always was;
/// extra keys (key only, no model / URL) are stored as a JSON list.
library;

import 'dart:convert';

import 'gemini_provider.dart' show GeminiProvider;

const String _kExtraKeysStorageKey = 'aura_gemini_extra_keys';

/// Maximum number of EXTRA keys the user can add.
const int kMaxExtraGeminiKeys = 100;

final Map<String, DateTime> _keyCooldown = <String, DateTime>{};
int _rotationIndex = 0;
bool _multiKeyActive = false;

/// True when the user has more than one key (used to shorten the
/// per-model 429 block so the next request can use another key).
bool get geminiMultiKeyActive => _multiKeyActive;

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
  }

  Future<List<String>> getAllApiKeys() async {
    final String? primary = await this.getApiKey();
    final List<String> all = <String>[];
    if (primary != null && primary.trim().isNotEmpty) all.add(primary.trim());
    for (final String k in await this.getExtraApiKeys()) {
      if (!all.contains(k)) all.add(k);
    }
    return all;
  }

  /// Round-robin over all keys, skipping keys that recently hit a limit.
  Future<String?> getRotatingApiKey() async {
    final List<String> keys = await this.getAllApiKeys();
    _multiKeyActive = keys.length > 1;
    if (keys.isEmpty) return null;
    if (keys.length == 1) return keys.first;
    final DateTime now = DateTime.now();
    for (var n = 0; n < keys.length; n++) {
      final String k = keys[_rotationIndex % keys.length];
      _rotationIndex++;
      final DateTime? until = _keyCooldown[k];
      if (until == null || now.isAfter(until)) return k;
    }
    final String k = keys[_rotationIndex % keys.length];
    _rotationIndex++;
    return k;
  }

  void markApiKeyLimited(
    String key, {
    Duration cooldown = const Duration(minutes: 1),
  }) {
    _keyCooldown[key] = DateTime.now().add(cooldown);
  }
}
