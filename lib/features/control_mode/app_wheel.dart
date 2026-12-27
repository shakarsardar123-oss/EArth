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

class AppWheel extends StatefulWidget {
  const AppWheel({
    super.key,
    required this.title,
    required this.items,
    required this.turn,
    required this.size,
    required this.onTurn,
    required this.onTap,
    required this.onClosed,
    this.closing = false,
    this.picked,
  });

  final String title;
  final List<WheelItem> items;
  final double turn;
  final Size size;
  final ValueChanged<double> onTurn;
  final ValueChanged<Offset> onTap;
  final VoidCallback onClosed;
  final bool closing;
  final int? picked;

  @override
  State<AppWheel> createState() => _AppWheelState();
}

class _AppWheelState extends State<AppWheel> with SingleTickerProviderStateMixin {
  late final AnimationController anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
      reverseDuration: const Duration(milliseconds: 320));

  @override
  void initState() {
    super.initState();
    anim.forward();
  }

  @override
  void didUpdateWidget(AppWheel old) {
    super.didUpdateWidget(old);
    if (widget.closing && !old.closing) {
      anim.reverse().then((_) => widget.onClosed());
    } else if (!widget.closing && (old.closing || old.title != widget.title)) {
      anim.forward(from: 0);
    }
  }

  @override
  void dispose() {
    anim.dispose();
    super.dispose();
  }

  Widget tile(WheelItem item) => Column(children: [
        Container(
          width: 54,
          height: 54,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFF0B1C2C),
            border: Border.all(color: const Color(0xAA38B6FF)),
          ),
          child: item.icon != null
              ? Image.memory(item.icon!, gaplessPlayback: true)
              : Icon(item.glyph ?? Icons.apps, color: const Color(0xFF38B6FF)),
        ),
        Text(item.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 11)),
      ]);

  List<Widget> buildItems(double t, Offset centre) {
    final out = <Widget>[];
    Widget? front;
    for (var i = 0; i < widget.items.length; i++) {
      final p = WheelLayout.place(i, widget.items.length, widget.turn, widget.size);
      if (p == null) continue;
      final f = Curves.easeOutCubic
          .transform(((t - (i % 12) * .045) / .45).clamp(0.0, 1.0));
      var at = Offset.lerp(centre, p.$1, f)!;
      var scale = (.6 + .4 * p.$2) * f;
      var opacity = p.$2 * f;
      final chosen = widget.closing && widget.picked == i;
      if (chosen) {
        final k = 1 - t;
        at = Offset.lerp(p.$1, centre, Curves.easeInOut.transform(k))!;
        scale = (1 + sin(k * pi) * .9) * (1 - k * k);
        opacity = 1 - k * k * k;
      }
      final view = Positioned(
        left: at.dx - 38,
        top: at.dy - 30,
        width: 76,
        child: Opacity(
          opacity: opacity.clamp(0.0, 1.0),
          child: Transform.scale(scale: max(scale, 0), child: tile(widget.items[i])),
        ),
      );
      if (chosen) {
        front = view;
      } else {
        out.add(view);
      }
    }
    if (front != null) out.add(front);
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final centre = widget.size.center(Offset.zero);
    final r = WheelLayout.radius(widget.size);
    return IgnorePointer(
      ignoring: widget.closing,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) => widget.onTap(d.localPosition),
        onPanUpdate: (d) {
          final a = d.localPosition - centre;
          final b = a - d.delta;
          var turned = a.direction - b.direction;
          if (turned > pi) turned -= 2 * pi;
          if (turned < -pi) turned += 2 * pi;
          widget.onTurn(turned);
        },
        child: AnimatedBuilder(
          animation: anim,
          builder: (context, _) {
            final t = anim.value;
            final pop = max(0.0, Curves.easeOutBack.transform(t));
            return ColoredBox(
              color: const Color(0xFF01070E).withAlpha((230 * t).round()),
              child: Stack(children: [
                Positioned.fill(child: CustomPaint(painter: _FillRing(r, t))),
                Positioned.fromRect(
                  rect: Rect.fromCircle(center: centre, radius: r * .42),
                  child: Transform.scale(
                    scale: pop,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: const Color(0xFF07182A),
                        border: Border.all(color: const Color(0xFF38B6FF), width: 2),
                      ),
                      child: Center(
                        child: Text('${widget.title}\n×',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white, fontSize: 16)),
                      ),
                    ),
                  ),
                ),
                ...buildItems(t, centre),
              ]),
            );
          },
        ),
      ),
    );
  }
}

class _FillRing extends CustomPainter {
  _FillRing(this.radius, this.t);
  final double radius, t;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    final e = Curves.easeInOutCubic.transform(t);
    final line = Paint()..style = PaintingStyle.stroke;
    canvas.drawArc(
        Rect.fromCircle(center: centre, radius: radius),
        -pi / 2,
        2 * pi * e,
        false,
        line
          ..strokeWidth = 3
          ..color = const Color(0xCC38B6FF));
    final ticks = Path();
    final oval = Rect.fromCircle(center: centre, radius: radius * .52);
    for (var i = 0; i < (36 * e).floor(); i++) {
      ticks.addArc(oval, i * pi / 18 + (1 - e) * 2, .06);
    }
    canvas.drawPath(
        ticks,
        line
          ..strokeWidth = 6
          ..color = const Color(0xFFFFD23F));
  }

  @override
  bool shouldRepaint(_FillRing old) => old.t != t || old.radius != radius;
}
