import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

class NotifItem {
  NotifItem(this.key, this.pkg, this.cat, this.title, this.text, this.time);
  final String key;
  final String pkg;
  final String cat;
  final String title;
  final String text;
  final int time;
}

class NotifGroup {
  NotifGroup(this.app, this.items);
  final String app;
  final List<NotifItem> items;
}

/// Counts and words for the "what did I miss" report. Everything is read from
/// the phone's own notification store; nothing is sent anywhere.
class NotifDigest {
  NotifDigest._();
  static const MethodChannel _ch = MethodChannel('com.texo.texo/notifs');

  static const Map<String, String> _apps = <String, String>{
    'com.snapchat.android': 'سناپچات',
    'com.facebook.orca': 'مەسنجەر',
    'com.facebook.katana': 'فەیسبووک',
    'com.instagram.android': 'ئینستاگرام',
    'com.zhiliaoapp.musically': 'تیکتۆک',
    'com.ss.android.ugc.trill': 'تیکتۆک',
    'org.telegram.messenger': 'تێلێگرام',
    'com.whatsapp': 'واتسئاپ',
    'com.google.android.gm': 'ئیمەیڵ',
    'com.google.android.apps.messaging': 'نامەی SMS',
    'com.samsung.android.messaging': 'نامەی SMS',
    'com.android.mms': 'نامەی SMS',
  };

  static const Map<String, String> _label = <String, String>{
    'call': 'پەیوەندی',
    'msg': 'نامە',
    'snap': 'سناپ',
    'streak': 'ستریک',
    'email': 'ئیمەیڵی تایبەت',
    'promo': 'ئیمەیڵی بانگەواز',
  };

  static final RegExp _callRe =
      RegExp(r'(calling|incoming call|missed call|video call)', caseSensitive: false);
  static final RegExp _streakRe = RegExp(r'(streak|🔥)', caseSensitive: false);
  static final RegExp _snapRe = RegExp(r'snap', caseSensitive: false);
  static final RegExp _promoRe = RegExp(
      r'(sale|offer|discount|% off|unsubscribe|newsletter|promo|deal|coupon)',
      caseSensitive: false);

  static Future<bool> enabled() async {
    try {
      return (await _ch.invokeMethod<bool>('enabled')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> openSettings() async {
    try {
      await _ch.invokeMethod<bool>('openSettings');
    } catch (_) {}
  }

  /// Notifications that are still waiting (not opened, not dismissed).
  static Future<List<NotifItem>> pending() async {
    try {
      final String? raw = await _ch.invokeMethod<String>(
          'list', <String, dynamic>{'since': 0, 'all': false});
      final Object? d = jsonDecode(raw ?? '[]');
      if (d is! List) return <NotifItem>[];
      return <NotifItem>[
        for (final Object? e in d)
          if (e is Map)
            NotifItem(
              '${e['key'] ?? ''}',
              '${e['pkg'] ?? ''}',
              '${e['cat'] ?? ''}',
              '${e['title'] ?? ''}',
              '${e['text'] ?? ''}',
              (e['time'] as num?)?.toInt() ?? 0,
            ),
      ];
    } catch (_) {
      return <NotifItem>[];
    }
  }

  static String kind(NotifItem n) {
    final String t = '${n.title} ${n.text}';
    if (n.cat == 'call' || _callRe.hasMatch(t)) return 'call';
    if (n.pkg == 'com.google.android.gm' || n.cat == 'email') {
      return _promoRe.hasMatch(t) ? 'promo' : 'email';
    }
    if (_streakRe.hasMatch(t)) return 'streak';
    if (n.pkg == 'com.snapchat.android' && _snapRe.hasMatch(t)) return 'snap';
    return 'msg';
  }

  static String _appName(String pkg) => _apps[pkg] ?? pkg.split('.').last;

  static List<NotifGroup> groups(List<NotifItem> items) {
    final Map<String, List<NotifItem>> by = <String, List<NotifItem>>{};
    for (final NotifItem n in items) {
      by.putIfAbsent(_appName(n.pkg), () => <NotifItem>[]).add(n);
    }
    final List<NotifGroup> out = <NotifGroup>[
      for (final MapEntry<String, List<NotifItem>> e in by.entries) NotifGroup(e.key, e.value),
    ];
    out.sort((NotifGroup a, NotifGroup b) => b.items.length.compareTo(a.items.length));
    return out;
  }

  static String sentence(NotifGroup g) {
    final Map<String, int> c = <String, int>{};
    for (final NotifItem n in g.items) {
      final String k = kind(n);
      c[k] = (c[k] ?? 0) + 1;
    }
    final List<String> parts = <String>[
      for (final MapEntry<String, int> e in c.entries) '${e.value} ${_label[e.key] ?? e.key}',
    ];
    return 'لە ${g.app} ${parts.join('، ')}';
  }

  /// Counts only, for example "لە سناپچات 2 پەیوەندی، 3 نامە". Empty when nothing waits.
  static Future<String> summary() async {
    final List<NotifItem> items = await pending();
    if (items.isEmpty) return '';
    final List<NotifGroup> gs = groups(items);
    return 'ئاگادارکردنەوەکانت: ${gs.map(sentence).join('، ')}.';
  }

  static const MethodChannel _brief = MethodChannel('com.texo.texo/briefing');

  /// Missed calls (from the call log) first, then the waiting notifications.
  static Future<List<NotifGroup>> allGroups(int since) async {
    final List<NotifGroup> out = <NotifGroup>[];
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      if ((sp.getBool('calls.asked') ?? false) == false) {
        await sp.setBool('calls.asked', true);
        await Permission.phone.request();
      }
      final int from = since > 0
          ? since
          : DateTime.now().millisecondsSinceEpoch - const Duration(hours: 24).inMilliseconds;
      final List<dynamic>? calls = await _brief.invokeMethod<List<dynamic>>(
          'missedCalls', <String, dynamic>{'since': from});
      if (calls != null && calls.isNotEmpty) {
        out.add(NotifGroup('تەلەفۆن', <NotifItem>[
          for (final dynamic c in calls)
            NotifItem('call', 'phone', 'call', '$c', 'پەیوەندیی وەڵامنەدراو', 0),
        ]));
      }
    } catch (_) {}
    out.addAll(groups(await pending()));
    return out;
  }

  static String summaryOf(List<NotifGroup> gs) {
    if (gs.isEmpty) return '';
    return 'ئاگادارکردنەوەکانت: ${gs.map(sentence).join('، ')}.';
  }

  static Future<List<String>> closeNames() async {
    final SharedPreferences sp = await SharedPreferences.getInstance();
    final Set<String> out = <String>{...(sp.getStringList('notif.close') ?? <String>[])};
    try {
      if ((sp.getBool('contacts.asked') ?? false) == false) {
        await sp.setBool('contacts.asked', true);
        await Permission.contacts.request();
      }
      final List<dynamic>? st = await _ch.invokeMethod<List<dynamic>>('starred');
      for (final dynamic n in st ?? <dynamic>[]) {
        out.add('$n');
      }
    } catch (_) {}
    return out.toList();
  }

  static Future<void> setCloseNames(List<String> names) async {
    final SharedPreferences sp = await SharedPreferences.getInstance();
    await sp.setStringList('notif.close', names);
  }

  /// Said before anything else when a close person wrote.
  static Future<String> closeAlert() async {
    final List<String> names = await closeNames();
    if (names.isEmpty) return '';
    final List<NotifItem> items = await pending();
    final Set<String> hits = <String>{};
    for (final NotifItem n in items) {
      for (final String name in names) {
        if (name.trim().isNotEmpty && n.title.toLowerCase().contains(name.toLowerCase())) {
          hits.add(name);
        }
      }
    }
    if (hits.isEmpty) return '';
    return 'نامەت هەیە لە ${hits.join('، ')}.';
  }

  /// Who wrote, without the message text.
  static String who(NotifGroup g) {
    final Set<String> names = <String>{};
    for (final NotifItem n in g.items) {
      if (n.title.trim().isNotEmpty) names.add(n.title.trim());
      if (names.length >= 6) break;
    }
    if (names.isEmpty) return 'ناوەکانیان نەدۆزرایەوە.';
    return names.join('، ');
  }

  /// The message texts, read straight from the notification (the app stays closed).
  static String readOut(NotifGroup g, {int max = 5}) {
    final StringBuffer b = StringBuffer();
    int i = 0;
    for (final NotifItem n in g.items) {
      if (i >= max) break;
      final String t = n.text.length > 160 ? n.text.substring(0, 160) : n.text;
      b.write('${n.title}: $t. ');
      i++;
    }
    return b.toString().trim();
  }
}
