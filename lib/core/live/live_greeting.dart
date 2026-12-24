import 'dart:math';

String liveGreeting(DateTime now) {
  const names = ['سەرۆک', 'گەورەم', 'مامە'];
  final String name = names[Random().nextInt(names.length)];
  final int h = now.hour;
  String time = 'شەوێکی';
  if (h >= 3 && h < 5) time = 'بەرەبەیانێکی';
  if (h >= 5 && h < 12) time = 'بەیانییەکی';
  if (h >= 12 && h < 15) time = 'نیوەڕۆیەکی';
  if (h >= 15 && h < 17) time = 'عەسرێکی';
  if (h >= 17 && h < 22) time = 'ئێوارەیەکی';
  return 'بەهیوای $time ئارام و خۆش $name. هیوادارم باش بیت.';
}

/// One key per part of the day, so the greeting and briefing run once in it.
String greetingSlot(DateTime now) {
  final int h = now.hour;
  String slot = 'night';
  if (h >= 3 && h < 5) slot = 'dawn';
  if (h >= 5 && h < 12) slot = 'morning';
  if (h >= 12 && h < 15) slot = 'noon';
  if (h >= 15 && h < 17) slot = 'afternoon';
  if (h >= 17 && h < 22) slot = 'evening';
  return '${now.year}-${now.month}-${now.day}-$slot';
}
