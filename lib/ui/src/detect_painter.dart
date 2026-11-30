import 'package:flutter/material.dart';

import '../../core/vision/live_detect.dart';
import '../../core/vision/live_detector.dart';

/// Fine dots on the points the detector found (face, eyes, lips, body);
/// for objects: the screen is dimmed except the object's area.
class DetectPainter extends CustomPainter {
  DetectPainter(this.r, this.mirror);

  final DetectResult? r;
  final bool mirror;

  @override
  void paint(Canvas canvas, Size size) {
    final DetectResult? res = r;
    if (res == null) return;
    final double sx = size.width / res.size.width;
    final double sy = size.height / res.size.height;
    final double sc = sx > sy ? sx : sy;
    final double dx = (size.width - res.size.width * sc) / 2;
    final double dy = (size.height - res.size.height * sc) / 2;
    Offset map(Offset q) {
      double x = q.dx * sc + dx;
      final double y = q.dy * sc + dy;
      if (mirror) x = size.width - x;
      return Offset(x, y);
    }

    if (res.mode == DetectMode.object) {
      if (res.boxes.isEmpty) return;
      final Path keep = Path();
      for (final Rect b in res.boxes) {
        final Rect rr = Rect.fromPoints(map(b.topLeft), map(b.bottomRight)).inflate(6);
        keep.addRRect(RRect.fromRectAndRadius(rr, const Radius.circular(14)));
      }
      final Path all = Path()..addRect(Offset.zero & size);
      canvas.drawPath(
        Path.combine(PathOperation.difference, all, keep),
        Paint()..color = const Color(0xA6000000),
      );
      canvas.drawPath(
        keep,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = const Color(0xB3FFFFFF),
      );
      return;
    }

    if (res.points.isEmpty) return;
    final Paint glow = Paint()..color = const Color(0x401D4ED8);
    final Paint dot = Paint()..color = const Color(0xE61D4ED8);
    final Paint core = Paint()..color = const Color(0xCCFFFFFF);
    for (final Offset q in res.points) {
      final Offset o = map(q);
      canvas.drawCircle(o, 4.5, glow);
      canvas.drawCircle(o, 2.2, dot);
      canvas.drawCircle(o, 0.8, core);
    }
  }

  @override
  bool shouldRepaint(DetectPainter old) => old.r != r || old.mirror != mirror;
}
