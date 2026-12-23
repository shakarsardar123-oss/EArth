import 'package:flutter/material.dart';

import '../../core/alarm/system_clock.dart';
import 'colors.dart';
import 'scope.dart';
import 'widgets.dart';

/// Add as many alarms as you like; the phone's Clock app rings them.
class AlarmScreen extends StatefulWidget {
  const AlarmScreen({super.key});

  @override
  State<AlarmScreen> createState() => _AlarmScreenState();
}

class _AlarmScreenState extends State<AlarmScreen> {
  static const List<String> _ku = <String>['د', 'س', 'چ', 'پ', 'هـ', 'ش', 'ی'];
  static const List<String> _en = <String>['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  final TextEditingController _label = TextEditingController();
  final Set<int> _days = <int>{};
  TimeOfDay _time = const TimeOfDay(hour: 7, minute: 0);

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final TimeOfDay? t = await showTimePicker(context: context, initialTime: _time);
    if (t != null && mounted) setState(() => _time = t);
  }

  Future<void> _save(bool ku) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final String label = _label.text.trim();
    final bool ok = await SystemClock.set(
      hour: _time.hour,
      minute: _time.minute,
      label: label.isEmpty ? 'TEXO' : label,
      days: _days.toList()..sort(),
    );
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? (ku ? 'ئەلارم دانرا' : 'Alarm set')
              : (ku ? 'نەتوانرا دابنرێت' : 'Could not set the alarm'),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool ku = UiScope.of(context).s.isKu;
    final String time =
        '${_time.hour.toString().padLeft(2, '0')}:${_time.minute.toString().padLeft(2, '0')}';
    return Scaffold(
      body: UiBackground(
        kind: 1,
        child: SafeArea(
          child: Column(
            children: <Widget>[
              HudHeader(
                title: 'TEXO // ALARMS',
                subtitle: ku ? 'ئەلارمی نوێ' : 'New alarm',
                backLabel: ku ? 'گەڕانەوە' : 'Back',
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(14),
                  children: <Widget>[
                    GestureDetector(
                      onTap: _pick,
                      child: HudPanel(
                        padding: const EdgeInsets.symmetric(vertical: 22),
                        child: Center(
                          child: Text(
                            time,
                            textDirection: TextDirection.ltr,
                            style: const TextStyle(
                              fontSize: 64,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 3,
                              color: Colors.white,
                              shadows: <Shadow>[Shadow(color: Color(0xFF22D3EE), blurRadius: 18)],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    HudPanel(
                      child: Column(
                        children: <Widget>[
                          TextField(
                            controller: _label,
                            style: const TextStyle(color: UiColors.ink),
                            decoration: InputDecoration(
                              hintText: ku ? 'ناونیشان (بۆ نموونە: دەرمان)' : 'Label',
                              hintStyle: const TextStyle(color: UiColors.inkFaint),
                              border: InputBorder.none,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            textDirection: TextDirection.ltr,
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: <Widget>[
                              for (int d = 1; d <= 7; d++)
                                GestureDetector(
                                  onTap: () => setState(() {
                                    if (!_days.remove(d)) _days.add(d);
                                  }),
                                  child: Container(
                                    width: 38,
                                    height: 38,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: _days.contains(d)
                                          ? const Color(0x4D22D3EE)
                                          : Colors.transparent,
                                      border: Border.all(color: const Color(0x6622D3EE)),
                                    ),
                                    child: Text(
                                      (ku ? _ku : _en)[d - 1],
                                      style: const TextStyle(color: UiColors.ink, fontSize: 13),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 22),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: <Widget>[
                        GlassCircle(
                          icon: Icons.alarm,
                          label: ku ? 'هەموو ئەلارمەکان' : 'All alarms',
                          color: const Color(0xFF7AA7FF),
                          size: 56,
                          onTap: SystemClock.show,
                        ),
                        GlassCircle(
                          icon: Icons.check,
                          label: ku ? 'دابنێ' : 'Set',
                          size: 76,
                          active: true,
                          onTap: () => _save(ku),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
