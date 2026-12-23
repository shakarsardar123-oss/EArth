import 'package:shared_preferences/shared_preferences.dart';

/// Remembers "translate everything into X" until the user turns it off.
class TranslateMode {
  static const String _key = 'translate.target';

  static Future<String?> target() async =>
      (await SharedPreferences.getInstance()).getString(_key);

  static Future<void> set(String? language) async {
    final SharedPreferences sp = await SharedPreferences.getInstance();
    if (language == null) {
      await sp.remove(_key);
    } else {
      await sp.setString(_key, language);
    }
  }
}
