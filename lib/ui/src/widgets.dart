import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'colors.dart';
import 'reactor.dart';
import 'dark.dart';

/// Light (0), soft light (1) or dark Live (2) screen background.
class UiBackground extends StatelessWidget {
  const UiBackground({super.key, required this.kind, required this.child});

  final int kind;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    Gradient gradient;
    if (kind == 0) {
      gradient = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[
          UiColors.lightTop,
          UiColors.lightMid,
          UiColors.lightLow,
          UiColors.lightBottom,
        ],
        stops: <double>[0, 0.38, 0.76, 1],
      );
    } else if (kind == 1) {
      gradient = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[UiColors.lightTop, UiColors.softMid, UiColors.softBottom],
        stops: <double>[0, 0.6, 1],
      );
    } else {
      gradient = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[UiColors.liveTop, UiColors.liveMid, UiColors.liveBottom],
        stops: <double>[0, 0.52, 1],
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(gradient: gradient),
      child: CustomPaint(painter: const _HudBackdropPainter(), child: child),
    );
  }
}

/// The TEXO app logo (falls back to a gradient square if the asset is missing).
class TexoLogo extends StatelessWidget {
  const TexoLogo({super.key, this.size = 84, this.radius = 20, this.shadow = true});

  final double size;
  final double radius;
  final bool shadow;

  @override
  Widget build(BuildContext context) => UiUnfilter(child: _logo());

  Widget _logo() {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: shadow
            ? const <BoxShadow>[
                BoxShadow(color: Color(0x4746AAAA), blurRadius: 28, offset: Offset(0, 10)),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.asset(
          'assets/logo/texo_logo.png',
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (BuildContext c, Object e, StackTrace? s) => const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[Color(0xFF3B6FE0), UiColors.violet],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fade + slide + scale entrance after an optional delay.
class PopIn extends StatefulWidget {
  const PopIn({super.key, required this.child, this.delay = Duration.zero});

  final Widget child;
  final Duration delay;

  @override
  State<PopIn> createState() => _PopInState();
}

class _PopInState extends State<PopIn> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 500));
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer(widget.delay, () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        final double e = Curves.easeOutCubic.transform(_c.value);
        return Opacity(
          opacity: e,
          child: Transform.translate(
            offset: Offset(0, 10 * (1 - e)),
            child: Transform.scale(scale: 0.96 + 0.04 * e, child: child),
          ),
        );
      },
    );
  }
}

class _StarPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width, h = size.height;
    final Path p = Path()
      ..moveTo(w * 0.5, 0)
      ..lineTo(w * 0.62, h * 0.38)
      ..lineTo(w, h * 0.5)
      ..lineTo(w * 0.62, h * 0.62)
      ..lineTo(w * 0.5, h)
      ..lineTo(w * 0.38, h * 0.62)
      ..lineTo(0, h * 0.5)
      ..lineTo(w * 0.38, h * 0.38)
      ..close();
    final Paint paint = Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(w, h),
        const <Color>[Color(0xFFFFFFFF), Color(0xFF67E8F9), Color(0xFF22D3EE)],
        const <double>[0, 0.6, 1],
      );
    canvas.drawPath(p, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// A suggestion "question" card: rainbow border that keeps turning, appears
/// out of a blur, with sparkles that twinkle around it.
class MagicCard extends StatefulWidget {
  const MagicCard({
    super.key,
    required this.icon,
    required this.text,
    required this.onTap,
    this.delay = Duration.zero,
  });

  final IconData icon;
  final String text;
  final VoidCallback onTap;
  final Duration delay;

  @override
  State<MagicCard> createState() => _MagicCardState();
}

class _MagicCardState extends State<MagicCard> with TickerProviderStateMixin {
  late final AnimationController _enter =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 950));
  late final AnimationController _spin =
      AnimationController(vsync: this, duration: const Duration(seconds: 7))..repeat();
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer(widget.delay, () {
      if (mounted) _enter.forward();
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    _enter.dispose();
    _spin.dispose();
    super.dispose();
  }

  Widget _spark(double phase) {
    final double t = (_spin.value * 2.5 + phase) % 1.0;
    final double a = t < 0.45 ? t / 0.45 : (t < 0.7 ? 1 - (t - 0.45) / 0.25 : 0.0);
    return IgnorePointer(
      child: Opacity(
        opacity: a.clamp(0.0, 1.0).toDouble(),
        child: Transform.rotate(
          angle: t * math.pi / 2,
          child: Transform.scale(
            scale: 0.2 + 0.8 * a,
            child: CustomPaint(size: const Size(13, 13), painter: _StarPainter()),
          ),
        ),
      ),
    );
  }

  Widget _card() {
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        GestureDetector(
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.all(1.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              gradient: SweepGradient(
                colors: UiColors.rainbow,
                transform: GradientRotation(_spin.value * 2 * math.pi),
              ),
            ),
            child: Container(
              constraints: const BoxConstraints(minHeight: 56),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xED0B1C2C),
                borderRadius: BorderRadius.circular(18.5),
              ),
              child: Row(
                children: <Widget>[
                  Icon(widget.icon, size: 26, color: UiColors.ink),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      widget.text,
                      style: const TextStyle(fontSize: 16.5, height: 1.5, color: UiColors.ink),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        PositionedDirectional(end: 16, top: -6, child: _spark(0.0)),
        PositionedDirectional(start: 34, bottom: -6, child: _spark(0.45)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[_enter, _spin]),
      builder: (BuildContext context, Widget? _) {
        final double e = Curves.easeOutCubic.transform(_enter.value);
        Widget card = _card();
        if (e < 1) {
          final double sigma = 10 * (1 - e) + 0.001;
          card = ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
            child: card,
          );
        }
        return Opacity(
          opacity: e,
          child: Transform.translate(
            offset: Offset(0, 16 * (1 - e)),
            child: Transform.scale(scale: 0.95 + 0.05 * e, child: card),
          ),
        );
      },
    );
  }
}

class _SlideGradient extends GradientTransform {
  const _SlideGradient(this.dx);

  final double dx;

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) {
    return Matrix4.translationValues(bounds.width * dx, 0.0, 0.0);
  }
}

/// Text that materialises with a rainbow shimmer passing through it once.
class RevealText extends StatefulWidget {
  const RevealText(this.text, {super.key, required this.style, this.animate = false});

  final String text;
  final TextStyle style;
  final bool animate;

  @override
  State<RevealText> createState() => _RevealTextState();
}

class _RevealTextState extends State<RevealText> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));

  @override
  void initState() {
    super.initState();
    if (widget.animate) _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.animate) return Text(widget.text, style: widget.style);
    return AnimatedBuilder(
      animation: _c,
      builder: (BuildContext context, Widget? _) {
        if (_c.isCompleted) return Text(widget.text, style: widget.style);
        final double t = Curves.easeOut.transform(_c.value);
        return ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (Rect rect) => LinearGradient(
            colors: const <Color>[
              UiColors.ink,
              UiColors.ink,
              Color(0xFF22D3EE),
              Color(0xFF3B82F6),
              Color(0xFF67E8F9),
              UiColors.ink,
              UiColors.ink,
            ],
            stops: const <double>[0, 0.36, 0.46, 0.5, 0.54, 0.64, 1],
            transform: _SlideGradient(1 - 2 * t),
          ).createShader(rect),
          child: Text(widget.text, style: widget.style.copyWith(color: Colors.white)),
        );
      },
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.t);

  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = Offset.zero & size;
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        colors: UiColors.rainbow,
        transform: GradientRotation(t * 2 * math.pi),
      ).createShader(rect);
    canvas.drawCircle(rect.center, 10, paint);
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) => old.t != t;
}

/// Small spinning rainbow ring shown while the assistant works.
class ThinkingRing extends StatefulWidget {
  const ThinkingRing({super.key});

  @override
  State<ThinkingRing> createState() => _ThinkingRingState();
}

class _ThinkingRingState extends State<ThinkingRing> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (BuildContext context, Widget? _) =>
          CustomPaint(size: const Size(26, 26), painter: _RingPainter(_c.value)),
    );
  }
}

/// Round HUD button: a segmented reactor ring around an icon.
class GlassCircle extends StatelessWidget {
  const GlassCircle({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.size = 52,
    this.active = false,
    this.color = const Color(0xFF22D3EE),
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final double size;
  final bool active;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        child: CustomPaint(
          painter: _HudRingPainter(color, active),
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(icon, color: active ? Colors.white : color, size: size * 0.42),
          ),
        ),
      ),
    );
  }
}

class _HudRingPainter extends CustomPainter {
  _HudRingPainter(this.color, this.active);

  final Color color;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    final double r = size.shortestSide / 2;
    canvas.drawCircle(
      c,
      r * 1.25,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[color.withValues(alpha: active ? 0.45 : 0.16), color.withValues(alpha: 0)],
        ).createShader(Rect.fromCircle(center: c, radius: r * 1.25)),
    );
    canvas.drawCircle(
      c,
      r * 0.72,
      Paint()..color = active ? color.withValues(alpha: 0.35) : const Color(0xE607182A),
    );
    final Paint line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = r * 0.16
      ..color = color.withValues(alpha: active ? 0.75 : 0.32);
    final Rect band = Rect.fromCircle(center: c, radius: r * 0.88);
    for (int i = 0; i < 8; i++) {
      canvas.drawArc(band, i * 0.7854 + 0.06, 0.66, false, line);
    }
    line
      ..strokeWidth = 1.2
      ..color = color.withValues(alpha: 0.8);
    canvas.drawCircle(c, r * 0.72, line);
  }

  @override
  bool shouldRepaint(covariant _HudRingPainter old) => old.color != color || old.active != active;
}

/// 44x44 tappable icon with a label for accessibility.
class UiIconButton extends StatelessWidget {
  const UiIconButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.color = UiColors.ink,
    this.background,
    this.size = 24,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color color;
  final Color? background;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: background == null
              ? null
              : BoxDecoration(shape: BoxShape.circle, color: background),
          child: Icon(icon, color: color, size: size),
        ),
      ),
    );
  }
}

/// Soft aurora glows over a faint HUD grid, behind every screen.
class _HudBackdropPainter extends CustomPainter {
  const _HudBackdropPainter();

  @override
  void paint(Canvas canvas, Size size) {
    void glow(Offset at, double radius, Color color, double alpha) {
      canvas.drawCircle(
        at,
        radius,
        Paint()
          ..shader = RadialGradient(
            colors: <Color>[color.withValues(alpha: alpha), color.withValues(alpha: 0)],
          ).createShader(Rect.fromCircle(center: at, radius: radius)),
      );
    }

    final double w = size.width;
    final double h = size.height;
    glow(Offset(w * 0.12, h * 0.2), w * 0.75, const Color(0xFF22D3EE), 0.2);
    glow(Offset(w * 0.98, h * 0.55), w * 0.8, const Color(0xFF2563EB), 0.24);
    glow(Offset(w * 0.18, h * 0.9), w * 0.7, const Color(0xFF0D9488), 0.18);
    final Paint grid = Paint()
      ..strokeWidth = 1
      ..color = const Color(0x0F22D3EE);
    for (double x = 0; x < w; x += 32) {
      canvas.drawLine(Offset(x, 0), Offset(x, h), grid);
    }
    for (double y = 0; y < h; y += 32) {
      canvas.drawLine(Offset(0, y), Offset(w, y), grid);
    }
  }

  @override
  bool shouldRepaint(covariant _HudBackdropPainter old) => false;
}

/// Glass panel with reactor-style corner brackets.
class HudPanel extends StatelessWidget {
  const HudPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.fromLTRB(14, 12, 14, 12),
    this.accent = const Color(0xFF22D3EE),
    this.leftBar = false,
    this.rightBar = false,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color accent;
  final bool leftBar;
  final bool rightBar;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      foregroundPainter: _BracketPainter(accent, leftBar, rightBar),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: const Color(0xB8081826),
          border: Border.all(color: const Color(0x3822D3EE)),
        ),
        child: child,
      ),
    );
  }
}

class _BracketPainter extends CustomPainter {
  _BracketPainter(this.color, this.leftBar, this.rightBar);

  final Color color;
  final bool leftBar;
  final bool rightBar;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint p = Paint()
      ..strokeWidth = 2
      ..color = color;
    final double w = size.width;
    final double h = size.height;
    void corner(double x, double y, double dx, double dy) {
      canvas.drawLine(Offset(x, y), Offset(x + dx, y), p);
      canvas.drawLine(Offset(x, y), Offset(x, y + dy), p);
    }

    corner(0, 0, 10, 10);
    corner(w, 0, -10, 10);
    corner(0, h, 10, -10);
    corner(w, h, -10, -10);
    p.strokeWidth = 3;
    if (leftBar) canvas.drawLine(Offset(1.5, 0), Offset(1.5, h), p);
    if (rightBar) canvas.drawLine(Offset(w - 1.5, 0), Offset(w - 1.5, h), p);
  }

  @override
  bool shouldRepaint(covariant _BracketPainter old) =>
      old.color != color || old.leftBar != leftBar || old.rightBar != rightBar;
}

/// Screen header: back button, small reactor, HUD title and subtitle.
class HudHeader extends StatelessWidget {
  const HudHeader({
    super.key,
    required this.title,
    required this.subtitle,
    required this.backLabel,
    this.trailing = const <Widget>[],
  });

  final String title;
  final String subtitle;
  final String backLabel;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0x4022D3EE))),
      ),
      child: Row(
        children: <Widget>[
          GlassCircle(
            icon: Icons.arrow_back_ios_new,
            label: backLabel,
            size: 38,
            onTap: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 10),
          const TexoReactor(size: 46),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  textDirection: TextDirection.ltr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    letterSpacing: 2.5,
                    fontWeight: FontWeight.w700,
                    color: UiColors.ink,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: UiColors.inkSoft),
                ),
              ],
            ),
          ),
          ...trailing,
        ],
      ),
    );
  }
}
