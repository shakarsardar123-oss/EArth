import 'package:flutter/material.dart';

/// Colour tokens of the TEXO design (light screens + dark Live screen).
class UiColors {
  UiColors._();

  static const Color ink = Color(0xFFE6F7FF);
  static const Color inkSoft = Color(0xFFA9C7D6);
  static const Color inkFaint = Color(0xFF8FB3C4);
  static const Color violet = Color(0xFF0E7490);
  static const Color violetBubble = Color(0xFF0E7490);
  static const Color violetText = Color(0xFF22D3EE);
  static const Color skyBubble = Color(0xFF0F3A52);
  static const Color skyInk = Color(0xFFE6F7FF);
  static const Color pill = Color(0xFF0F3A52);
  static const Color pillInk = Color(0xFFBFF3FF);
  static const Color white = Color(0xFF0B1C2C);
  static const Color segTrack = Color(0xFF10273A);
  static const Color switchOff = Color(0xFF3A5566);

  static const Color lightTop = Color(0xFF050D17);
  static const Color lightMid = Color(0xFF07131F);
  static const Color lightLow = Color(0xFF0A2235);
  static const Color lightBottom = Color(0xFF0D3350);
  static const Color softMid = Color(0xFF07131F);
  static const Color softBottom = Color(0xFF0A2235);

  static const Color liveTop = Color(0xFF030911);
  static const Color liveMid = Color(0xFF071A2B);
  static const Color liveBottom = Color(0xFF0A2A45);
  static const Color liveInk = Color(0xFFE6F7FF);
  static const Color liveSoft = Color(0xFFA9C7D6);

  static const List<Color> rainbow = <Color>[
    Color(0xFF22D3EE),
    Color(0xFF3B82F6),
    Color(0xFF155E75),
    Color(0xFF67E8F9),
    Color(0xFF0E7490),
    Color(0xFF22D3EE),
  ];

  static const List<BoxShadow> cardShadow = <BoxShadow>[
    BoxShadow(color: Color(0x12285096), blurRadius: 14, offset: Offset(0, 3)),
  ];

  static Color rgba(int r, int g, int b, double a) =>
      Color.fromRGBO(r, g, b, a < 0 ? 0 : (a > 1 ? 1 : a));

  /// [s] and [l] are 0..1, [h] in degrees.
  static Color hsla(double h, double s, double l, double a) {
    final double hue = ((h % 360) + 360) % 360;
    final double alpha = a < 0 ? 0 : (a > 1 ? 1 : a);
    return HSLColor.fromAHSL(alpha, hue, s, l).toColor();
  }
}
