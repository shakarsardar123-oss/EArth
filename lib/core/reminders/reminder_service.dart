import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../services/notifications/notification_service.dart';

/// Voice reminders: a local notification at the chosen time, and a small list
/// on the phone. Nothing is sent anywhere.
class ReminderService {
  ReminderService._();
  static final ReminderService instance = ReminderService._();

  final NotificationServiceImpl _notif = NotificationServiceImpl();
  bool _asked = false;

  Future<void> add(DateTime when, String what) async {
    if (!_asked) {
      _asked = true;
      try {
        await _notif.requestPermissions();
      } catch (_) {}
    }
    final int id = await _notif.scheduleNotification(
      title: 'بیرخستنەوە',
      body: what,
      scheduledTime: when,
    );
    final SharedPreferences sp = await SharedPreferences.getInstance();
    final List<dynamic> list = jsonDecode(sp.getString('reminders') ?? '[]') as List<dynamic>;
    final int old = DateTime.now().millisecondsSinceEpoch - 24 * 60 * 60 * 1000;
    list.removeWhere((dynamic e) => e is Map && ((e['when'] as num?) ?? 0) < old);
    list.add(<String, dynamic>{'id': id, 'when': when.millisecondsSinceEpoch, 'what': what});
    await sp.setString('reminders', jsonEncode(list));
  }
}
