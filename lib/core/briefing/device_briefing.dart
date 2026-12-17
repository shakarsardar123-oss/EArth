import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Missed calls, accessibility state and direct-file downloads.
class DeviceBriefing {
  DeviceBriefing._();
  static const MethodChannel _ch = MethodChannel('com.texo.texo/briefing');

  static Future<String> note(int since, {bool withCalls = true}) async {
    final List<String> out = <String>[];
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      if (withCalls == false) throw StateError('skip');
      if ((sp.getBool('calls.asked') ?? false) == false) {
        await sp.setBool('calls.asked', true);
        await Permission.phone.request();
      }
      final int from = since > 0
          ? since
          : DateTime.now().millisecondsSinceEpoch - const Duration(hours: 24).inMilliseconds;
      final List<dynamic>? calls = await _ch.invokeMethod<List<dynamic>>(
          'missedCalls', <String, dynamic>{'since': from});
      if (calls == null || calls.isEmpty) {
        // nothing to report
      } else {
        final String names = calls.map((dynamic e) => '$e').toSet().take(3).join('، ');
        out.add('${calls.length} پەیوەندی وەڵامنەدراوەت هەیە، لە $names.');
      }
    } catch (_) {}
    try {
      final bool? on = await _ch.invokeMethod<bool>('a11yOn');
      if (on == false) out.add('ئاگاداربە، Accessibility کوژاوەتەوە.');
    } catch (_) {}
    return out.join(' ');
  }

  /// Returns null when the text is not a download command for a link.
  static Future<String?> tryDownload(String text) async {
    final String t = text.toLowerCase();
    const List<String> words = <String>['دابەزێنە', 'دایبەزێنە', 'دایگرە', 'download'];
    if (words.any(t.contains) == false) return null;
    final RegExp link = RegExp(r'https?://\S+');
    final String? spoken = link.firstMatch(text)?.group(0);
    String url = spoken ?? '';
    if (spoken == null) {
      final ClipboardData? clip = await Clipboard.getData(Clipboard.kTextPlain);
      url = link.firstMatch(clip?.text ?? '')?.group(0) ?? '';
    }
    final Uri? uri = Uri.tryParse(url);
    if (uri == null || url.isEmpty) return null;
    final String path = uri.path.toLowerCase();
    final bool direct = path.endsWith('.mp3') || path.endsWith('.mp4');
    const List<String> blocked = <String>['youtube', 'googlevideo', 'tiktok', 'instagram', 'fbcdn'];
    if (direct == false || blocked.any(uri.host.contains)) {
      return spoken == null ? null : 'تەنها لینکی ڕاستەوخۆی mp3 یان mp4 دادەبەزێنم.';
    }
    try {
      final bool? ok = await _ch.invokeMethod<bool>('download', <String, dynamic>{'url': url});
      if (ok == true) return 'دابەزاندن دەستی پێکرد، لە Texo downloads.';
    } catch (_) {}
    return 'ببوورە، نەمتوانی دایبەزێنم.';
  }
}
