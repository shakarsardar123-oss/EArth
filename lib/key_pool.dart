import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;

class KeyPool {
  static const int maxKeys = 100;
  final String provider;
  KeyPool(this.provider);

  List<String> _keys = [];
  final Map<String, DateTime> _cooldown = {};
  int _i = 0;

  List<String> get keys => List.unmodifiable(_keys);
  int get count => _keys.length;
  String get _store => 'keys_$provider';

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    _keys = p.getStringList(_store) ?? [];
  }

  Future<void> save(List<String> list) async {
    _keys = list
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .take(maxKeys)
        .toList();
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_store, _keys);
  }

  String? next() {
    final now = DateTime.now();
    for (var n = 0; n < _keys.length; n++) {
      final k = _keys[_i % _keys.length];
      _i++;
      final until = _cooldown[k];
      if (until == null || now.isAfter(until)) return k;
    }
    return null;
  }

  void markLimited(String k, {Duration d = const Duration(minutes: 1)}) {
    _cooldown[k] = DateTime.now().add(d);
  }
}

Future<http.Response> callWithPool(
  KeyPool pool,
  Future<http.Response> Function(String key) send,
) async {
  for (var t = 0; t < pool.count; t++) {
    final k = pool.next();
    if (k == null) break;
    final r = await send(k);
    if (r.statusCode == 429 || r.statusCode == 403) {
      pool.markLimited(k);
      continue;
    }
    return r;
  }
  throw Exception('All keys are rate limited, try again later');
}
