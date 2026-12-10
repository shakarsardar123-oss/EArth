import "dart:async";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:shared_preferences/shared_preferences.dart";

const MethodChannel _linkCh = MethodChannel("com.texo.texo/device");

class ClipboardLinkPrompt {
  static bool _busy = false;

  static List<String> _packagesFor(String url) {
    final String u = url.toLowerCase();
    if (u.contains("youtube.com") || u.contains("youtu.be")) {
      return <String>["app.revanced.android.youtube", "com.vanced.android.youtube", "app.rvx.android.youtube", "com.google.android.youtube"];
    }
    if (u.contains("tiktok.com")) return <String>["com.zhiliaoapp.musically", "com.ss.android.ugc.trill"];
    if (u.contains("instagram.com")) return <String>["com.instagram.android"];
    return <String>[];
  }

  static Future<void> check(GlobalKey<NavigatorState> key) async {
    if (_busy) return;
    _busy = true;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final ClipboardData? d = await Clipboard.getData(Clipboard.kTextPlain);
      final String t = (d?.text ?? "").trim();
      if (!RegExp(r"^https?://\S+$").hasMatch(t)) return;
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      if (prefs.getString("clip.last") == t) return;
      await prefs.setString("clip.last", t);
      final BuildContext? ctx = key.currentContext;
      if (ctx == null) return;
      final bool? go = await showDialog<bool>(
        context: ctx,
        builder: (BuildContext c) => AlertDialog(
          title: const Text("لینکێکت کۆپی کردووە"),
          content: Text(t.length > 80 ? t.substring(0, 80) + "..." : t),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.of(c).pop(false), child: const Text("نەخێر")),
            TextButton(onPressed: () => Navigator.of(c).pop(true), child: const Text("بیکەرەوە")),
          ],
        ),
      );
      if (go == true) {
        await _linkCh.invokeMethod<dynamic>("openLinkIn", <String, dynamic>{"url": t, "packages": _packagesFor(t)});
      }
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  static Future<String?> peekNewLink() async {
    try {
      final ClipboardData? d = await Clipboard.getData(Clipboard.kTextPlain);
      final String t = (d?.text ?? "").trim();
      if (!RegExp(r"^https?://\S+$").hasMatch(t)) return null;
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      if (prefs.getString("clip.last") == t) return null;
      await prefs.setString("clip.last", t);
      return t;
    } catch (_) {
      return null;
    }
  }

  static Future<void> open(String url) async {
    try {
      await _linkCh.invokeMethod<dynamic>("openLinkIn", <String, dynamic>{"url": url, "packages": _packagesFor(url)});
    } catch (_) {}
  }
}
