import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'backend.dart';
import 'reactor.dart';

/// Paints the Live screen: the arc reactor, voice rings and a waveform that
/// travels from right to left. Give it a [repaint] listenable that fires every
/// frame (an AnimationController that repeats).
class LivePainter extends CustomPainter {
  LivePainter(this.src, {Listenable? repaint}) : super(repaint: repaint);

  final LiveVoiceSource src;

  final Stopwatch _sw = Stopwatch()..start();
  final List<double> _history = List<double>.filled(40, 0, growable: true);

  double _last = 0;
  double _level = 0;
  double _sample = 0;

  @override
  void paint(Canvas canvas, Size size) {
    final double t = _sw.elapsedMicroseconds / 1e6;
    final double dt = _last == 0 ? 0.016 : math.min(0.05, t - _last);
    _last = t;

    final LiveMode mode = src.mode.value;
    final double target = src.level.value.clamp(0.0, 1.0).toDouble();
    _level += (target - _level) * (1 - math.exp(-dt * (target > _level ? 18 : 8)));

    _sample += dt;
    if (_sample >= 0.06) {
      _sample = 0;
      _history
        ..removeAt(0)
        ..add(_level);
    }

    final double k = size.width / 390.0;
    final Offset center = Offset(size.width / 2, size.height * 0.456);
    final double r0 = 82.0 * k;
    const Color cyan = Color(0xFF22D3EE);

    // Faint HUD grid.
    final Paint grid = Paint()
      ..strokeWidth = 1
      ..color = cyan.withValues(alpha: 0.06);
    for (double x = 0; x < size.width; x += 32 * k) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (double y = 0; y < size.height; y += 32 * k) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    // Thin rings that move with the voice. Thinking turns them faster.
    final Paint ring = Paint()..style = PaintingStyle.stroke;
    final double speed = mode == LiveMode.thinking ? 2.4 : 0.4;
    for (int i = 0; i < 3; i++) {
      final double radius = r0 * (1.38 + 0.2 * i) + _level * (14 + 8 * i) * k;
      ring
        ..strokeWidth = 1.4
        ..color = cyan.withValues(alpha: 0.6 - 0.16 * i);
      final Rect rect = Rect.fromCircle(center: center, radius: radius);
      final double start = t * speed * (i.isEven ? 1 : -1);
      for (int part = 0; part < 3; part++) {
        canvas.drawArc(rect, start + part * math.pi * 2 / 3, math.pi * 0.55, false, ring);
      }
    }

    paintReactor(canvas, center, r0 * 1.15, t, _level);

    // A picture (map, photo) shown while the answer is spoken.
    final ui.Image? img = src.content.value;
    if (img != null && mode == LiveMode.speaking) {
      final double radius = r0 * 1.15;
      final Rect dst = Rect.fromCircle(center: center, radius: radius);
      final double side = math.min(img.width, img.height).toDouble();
      final Rect from = Rect.fromCenter(
        center: Offset(img.width / 2, img.height / 2),
        width: side,
        height: side,
      );
      canvas.save();
      canvas.clipPath(Path()..addOval(dst));
      canvas.drawImageRect(img, from, dst, Paint()..filterQuality = FilterQuality.medium);
      canvas.restore();
      ring
        ..strokeWidth = 2
        ..color = cyan;
      canvas.drawCircle(center, radius, ring);
    }

    // Small mic meter at the top right: moves from right to left.
    final Paint meter = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.5 * k;
    final double top = size.height * 0.15;
    for (int i = 0; i < _history.length; i++) {
      final double h = (2 + _history[i] * 18) * k;
      final double x = size.width - 20 * k - (_history.length - 1 - i) * 3.4 * k;
      meter.color = const Color(0xFFBFF6FF).withValues(alpha: 0.15 + 0.85 * i / _history.length);
      canvas.drawLine(Offset(x, top - h / 2), Offset(x, top + h / 2), meter);
    }

    // Voice history, newest on the right.
    final double baseline = center.dy + r0 * 2.3;
    final double step = size.width * 0.8 / _history.length;
    final Paint bar = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 3 * k;
    for (int i = 0; i < _history.length; i++) {
      final double h = (2 + _history[i] * 34) * k;
      final double x = size.width * 0.1 + i * step;
      bar.color = cyan.withValues(alpha: 0.25 + 0.75 * i / _history.length);
      canvas.drawLine(Offset(x, baseline - h / 2), Offset(x, baseline + h / 2), bar);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
