import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';

class WheelItem {
  const WheelItem(this.id, this.name, {this.icon, this.glyph});
  final String id;
  final String name;
  final Uint8List? icon;
  final IconData? glyph;
}

/// Items travel three quarters of a circle, from the top (270°) clockwise to
/// the left (180°), and melt into the centre at both ends.
class WheelLayout {
  static const double spacing = pi / 6;
  static const double sweep = pi * 1.5;

  static double radius(Size size) => min(size.width, size.height) * .39;

  /// Position and visibility (0..1) of item [i], or null while hidden.
  static (Offset, double)? place(int i, int count, double turn, Size size) {
    final loop = max(count * spacing, sweep + spacing);
    final s = (i * spacing + turn) % loop;
    if (s > sweep) return null;
    final f = min(1.0, min(s / spacing, (sweep - s) / spacing));
    final angle = pi * 1.5 + s;
    final r = radius(size) * (.3 + .7 * f);
    return (size.center(Offset.zero) + Offset(cos(angle), sin(angle)) * r, f);
  }

  /// Index of the item under [at], -1 for the centre, null for empty space.
  static int? hit(Offset at, int count, double turn, Size size) {
    if ((at - size.center(Offset.zero)).distance < radius(size) * .45) return -1;
    for (var i = 0; i < count; i++) {
      final p = place(i, count, turn, size);
      if (p != null && p.$2 > .4 && (at - p.$1).distance < 34) return i;
    }
    return null;
  }
}

class AppWheel extends StatelessWidget {
  const AppWheel({
    super.key,
    required this.title,
    required this.items,
    required this.turn,
    required this.size,
    required this.onTurn,
    required this.onTap,
  });

  final String title;
  final List<WheelItem> items;
  final double turn;
  final Size size;
  final ValueChanged<double> onTurn;
  final ValueChanged<Offset> onTap;

  @override
  Widget build(BuildContext context) {
    final centre = size.center(Offset.zero);
    final r = WheelLayout.radius(size);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (d) => onTap(d.localPosition),
      onPanUpdate: (d) {
        final a = d.localPosition - centre;
        final b = a - d.delta;
        var turned = a.direction - b.direction;
        if (turned > pi) turned -= 2 * pi;
        if (turned < -pi) turned += 2 * pi;
        onTurn(turned);
      },
      child: ColoredBox(
        color: const Color(0xE601070E),
        child: Stack(children: [
          Positioned.fromRect(
            rect: Rect.fromCircle(center: centre, radius: r),
            child: const DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.fromBorderSide(
                    BorderSide(color: Color(0x5538B6FF), width: 2)),
              ),
            ),
          ),
          Positioned.fromRect(
            rect: Rect.fromCircle(center: centre, radius: r * .42),
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF07182A),
                border: Border.all(color: const Color(0xFF38B6FF), width: 2),
                boxShadow: const [
                  BoxShadow(color: Color(0x6638B6FF), blurRadius: 24)
                ],
              ),
              child: Center(
                child: Text('$title\n×',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 16)),
              ),
            ),
          ),
          for (var i = 0; i < items.length; i++)
            if (WheelLayout.place(i, items.length, turn, size) case final p?)
              Positioned(
                left: p.$1.dx - 38,
                top: p.$1.dy - 30,
                width: 76,
                child: Opacity(
                  opacity: p.$2,
                  child: Transform.scale(
                    scale: .6 + .4 * p.$2,
                    child: Column(children: [
                      Container(
                        width: 54,
                        height: 54,
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0xFF0B1C2C),
                          border: Border.all(color: const Color(0xAA38B6FF)),
                        ),
                        child: items[i].icon != null
                            ? Image.memory(items[i].icon!, gaplessPlayback: true)
                            : Icon(items[i].glyph ?? Icons.apps,
                                color: const Color(0xFF38B6FF)),
                      ),
                      Text(items[i].name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 11)),
                    ]),
                  ),
                ),
              ),
        ]),
      ),
    );
  }
}
