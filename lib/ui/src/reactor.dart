import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Draws the TEXO arc reactor. Cyan in every state.
void paintReactor(Canvas canvas, Offset center, double r, double seconds, double level) {
  const Color cyan = Color(0xFF22D3EE);
  final double pulse = (math.sin(seconds * 2.4) + 1) / 2;
  final double halo = r * (1.25 + 0.12 * pulse + 0.45 * level);
  canvas.drawCircle(
    center,
    halo,
    Paint()
      ..shader = RadialGradient(
        colors: <Color>[cyan.withValues(alpha: 0.42), cyan.withValues(alpha: 0)],
      ).createShader(Rect.fromCircle(center: center, radius: halo)),
  );

  final Paint line = Paint()..style = PaintingStyle.stroke;

  // Outer dashed ring.
  line
    ..strokeWidth = r * 0.022
    ..color = cyan.withValues(alpha: 0.75);
  final Rect outer = Rect.fromCircle(center: center, radius: r * 0.94);
  for (int i = 0; i < 24; i++) {
    canvas.drawArc(outer, seconds * 0.35 + i * math.pi / 12, math.pi / 20, false, line);
  }

  // Twelve segments turning the other way.
  final Rect band = Rect.fromCircle(center: center, radius: r * 0.72);
  line
    ..strokeWidth = r * 0.2
    ..color = cyan.withValues(alpha: 0.28 + 0.3 * level);
  for (int i = 0; i < 12; i++) {
    canvas.drawArc(band, -seconds * 0.25 + i * math.pi / 6, math.pi / 6 - 0.09, false, line);
  }
  line
    ..strokeWidth = r * 0.016
    ..color = cyan;
  canvas.drawCircle(center, r * 0.6, line);
  canvas.drawCircle(center, r * 0.84, line);

  // Core with the T mark.
  final double core = r * (0.45 + 0.03 * pulse + 0.07 * level);
  canvas.drawCircle(
    center,
    core,
    Paint()
      ..shader = const RadialGradient(
        colors: <Color>[Color(0xFFFFFFFF), Color(0xFFBFF6FF), Color(0xFF0E7490)],
        stops: <double>[0, 0.45, 1],
      ).createShader(Rect.fromCircle(center: center, radius: core)),
  );
  final Paint mark = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = r * 0.09
    ..color = const Color(0xFF06222F);
  canvas.drawLine(center + Offset(-r * 0.21, -r * 0.14), center + Offset(r * 0.21, -r * 0.14), mark);
  canvas.drawLine(center + Offset(0, -r * 0.14), center + Offset(0, r * 0.22), mark);
}

/// A self-animating reactor for ordinary layouts.
class TexoReactor extends StatefulWidget {
  const TexoReactor({super.key, this.size = 180, this.title, this.subtitle});

  final double size;

  /// When set, the HUD shows this text in its centre instead of the core.
  final String? title;
  final String? subtitle;

  @override
  State<TexoReactor> createState() => _TexoReactorState();
}

class _TexoReactorState extends State<TexoReactor> with SingleTickerProviderStateMixin {
  late final AnimationController _frame =
      AnimationController(vsync: this, duration: const Duration(seconds: 1))..repeat();
  final Stopwatch _watch = Stopwatch()..start();

  @override
  void dispose() {
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget ring = RepaintBoundary(
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: _ReactorPainter(_watch, _frame, widget.title == null),
      ),
    );
    final String? title = widget.title;
    if (title == null) return ring;
    return SizedBox.square(
      dimension: widget.size,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          ring,
          Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                title,
                textDirection: TextDirection.ltr,
                style: TextStyle(
                  fontSize: widget.size * 0.11,
                  letterSpacing: widget.size * 0.028,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                  shadows: const <Shadow>[Shadow(color: Color(0xFF22D3EE), blurRadius: 18)],
                ),
              ),
              if (widget.subtitle != null)
                Text(
                  widget.subtitle!,
                  style: const TextStyle(fontSize: 14, color: Color(0xFFBFF6FF)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ReactorPainter extends CustomPainter {
  _ReactorPainter(this.watch, Listenable repaint, this.core) : super(repaint: repaint);

  final Stopwatch watch;
  final bool core;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    final double half = size.shortestSide / 2;
    final double t = watch.elapsedMicroseconds / 1e6;
    final Paint line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = const Color(0x9922D3EE);
    // Tick ring, slowly turning.
    for (int i = 0; i < 60; i++) {
      final double a = t * 0.1 + i * math.pi / 30;
      final Offset d = Offset(math.cos(a), math.sin(a));
      canvas.drawLine(c + d * (half * 0.9), c + d * (half * (i % 5 == 0 ? 1.0 : 0.95)), line);
    }
    // Two bright arcs running the other way.
    line
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xFF22D3EE);
    final Rect arc = Rect.fromCircle(center: c, radius: half * 0.82);
    canvas.drawArc(arc, -t * 0.6, 0.9, false, line);
    canvas.drawArc(arc, -t * 0.6 + math.pi, 0.5, false, line);
    if (core) {
      paintReactor(canvas, c, half * 0.66, t, 0);
    } else {
      final double pulse = (math.sin(t * 2.4) + 1) / 2;
      final double halo = half * (0.66 + 0.06 * pulse);
      canvas.drawCircle(
        c,
        halo,
        Paint()
          ..shader = RadialGradient(
            colors: const <Color>[Color(0x66BFF6FF), Color(0x4D22D3EE), Color(0x0022D3EE)],
          ).createShader(Rect.fromCircle(center: c, radius: halo)),
      );
      final Paint inner = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0x8022D3EE);
      canvas.drawCircle(c, half * 0.72, inner);
      canvas.drawCircle(c, half * 0.62, inner..color = const Color(0x4022D3EE));
    }
  }

  @override
  bool shouldRepaint(covariant _ReactorPainter oldDelegate) => false;
}
