import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/quant_theme.dart';

/// Deep midnight space gradient canvas with ambient top electric-blue & violet glows.
class NeonCosmosBackground extends StatelessWidget {
  final Widget child;
  const NeonCosmosBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFF070D24),
            Color(0xFF050A1B),
            Color(0xFF040714),
          ],
          stops: [0.0, 0.45, 1.0],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            top: -90,
            left: -60,
            child: IgnorePointer(
              child: Container(
                width: 260,
                height: 260,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFF2563EB).withOpacity(0.24),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: -70,
            right: -50,
            child: IgnorePointer(
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFF7C3AED).withOpacity(0.20),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

/// Reusable Neon Glowing Glass Card with gradient rim, inner translucent fill,
/// outer bloom shadow, and optional custom vector artwork backdrop.
class NeonGlowCard extends StatelessWidget {
  final Widget child;
  final Color glowColor;
  final Color? secondaryGlowColor;
  final List<Color>? backgroundColors;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final double borderWidth;
  final CustomPainter? backdropPainter;

  const NeonGlowCard({
    super.key,
    required this.child,
    this.glowColor = const Color(0xFF2563EB),
    this.secondaryGlowColor,
    this.backgroundColors,
    this.padding = const EdgeInsets.all(12),
    this.borderRadius = 14,
    this.borderWidth = 1.25,
    this.backdropPainter,
  });

  @override
  Widget build(BuildContext context) {
    final rimEnd = secondaryGlowColor ?? glowColor.withOpacity(0.45);
    final bgColors = backgroundColors ??
        [
          Color.lerp(const Color(0xFF0C1530), glowColor, 0.14)!,
          const Color(0xFF0A1128),
          Color.lerp(const Color(0xFF091024), rimEnd, 0.12)!,
        ];

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            glowColor.withOpacity(0.85),
            rimEnd.withOpacity(0.65),
            glowColor.withOpacity(0.40),
          ],
        ),
        boxShadow: [
          BoxShadow(
            color: glowColor.withOpacity(0.22),
            blurRadius: 16,
            spreadRadius: 0.5,
            offset: const Offset(0, 4),
          ),
          BoxShadow(
            color: Colors.black.withOpacity(0.45),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      padding: EdgeInsets.all(borderWidth),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(math.max(0, borderRadius - borderWidth)),
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: bgColors,
            ),
          ),
          child: Stack(
            children: [
              if (backdropPainter != null)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(painter: backdropPainter),
                  ),
                ),
              // Subtle top specular highlight sheen
              Positioned(
                top: 0,
                left: 16,
                right: 16,
                height: 1.0,
                child: IgnorePointer(
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.transparent,
                          Colors.white.withOpacity(0.28),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: padding,
                child: child,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Glowing Neon Pill Badge (e.g., NO TRADE, NORMAL, WARMING UP, SCORE, FLOW, HISTORY).
class NeonPillButton extends StatelessWidget {
  final String text;
  final Color color;
  final VoidCallback? onTap;
  final double fontSize;
  final EdgeInsetsGeometry padding;

  const NeonPillButton({
    super.key,
    required this.text,
    required this.color,
    this.onTap,
    this.fontSize = 8.4,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
  });

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      padding: padding,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.lerp(color, Colors.white, 0.14)!.withOpacity(0.32),
            color.withOpacity(0.18),
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.88), width: 1.0),
        boxShadow: [
          BoxShadow(
            color: color.withOpacity(0.35),
            blurRadius: 8,
            spreadRadius: 0.2,
          ),
        ],
      ),
      child: Text(
        text,
        style: QuantTheme.mono(
          size: fontSize,
          color: Colors.white,
          weight: FontWeight.w800,
        ),
      ),
    );
    if (onTap == null) return pill;
    return GestureDetector(onTap: onTap, child: pill);
  }
}

/// Full-width glowing electric-blue-to-violet Spot Chart launcher bar.
class NeonSpotChartBanner extends StatelessWidget {
  final String indexLabel;
  final String subtitleTags;
  final VoidCallback onTap;

  const NeonSpotChartBanner({
    super.key,
    required this.indexLabel,
    this.subtitleTags = 'WF25 • VWAP • 6/9E',
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9.5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          gradient: const LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [
              Color(0xFF0E3A8A),
              Color(0xFF1D4ED8),
              Color(0xFF4C1D95),
            ],
          ),
          border: Border.all(
            color: const Color(0xFF60A5FA).withOpacity(0.75),
            width: 1.1,
          ),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF2563EB).withOpacity(0.34),
              blurRadius: 12,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          children: [
            const Icon(Icons.bolt_rounded, color: Color(0xFF38BDF8), size: 17),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Open $indexLabel Spot Chart (1m/5m/15m)',
                overflow: TextOverflow.ellipsis,
                style: QuantTheme.mono(
                  size: 10.2,
                  color: Colors.white,
                  weight: FontWeight.w800,
                ),
              ),
            ),
            Container(
              width: 1,
              height: 14,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              color: Colors.white.withOpacity(0.28),
            ),
            const Icon(Icons.grid_view_rounded, color: Color(0xFF60A5FA), size: 13),
            const SizedBox(width: 4),
            Text(
              subtitleTags,
              style: QuantTheme.mono(
                size: 8.6,
                color: const Color(0xFFE0F2FE),
                weight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Custom-painted glowing rising logo for "AI Options Pro" header.
class NeonBrandLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final barW = w * 0.14;
    final heights = [0.28, 0.44, 0.62, 0.80];
    final colors = [
      const Color(0xFF0EA5E9),
      const Color(0xFF38BDF8),
      const Color(0xFF22C55E),
      const Color(0xFF10F07A),
    ];
    for (int i = 0; i < 4; i++) {
      final x = w * (0.10 + i * 0.21);
      final bh = h * heights[i];
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, h - bh, barW, bh),
        const Radius.circular(2.5),
      );
      canvas.drawRRect(
        rect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [colors[i].withOpacity(0.35), colors[i]],
          ).createShader(rect.outerRect),
      );
    }

    // Golden rising trend arrow across the bars
    final arrowPath = Path()
      ..moveTo(w * 0.08, h * 0.62)
      ..quadraticBezierTo(w * 0.45, h * 0.48, w * 0.86, h * 0.12);
    canvas.drawPath(
      arrowPath,
      Paint()
        ..color = const Color(0xFFFBBF24)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );
    // Arrowhead
    final tip = Offset(w * 0.88, h * 0.10);
    final head = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(tip.dx - 7, tip.dy + 1.5)
      ..lineTo(tip.dx - 2, tip.dy + 7.5)
      ..close();
    canvas.drawPath(head, Paint()..color = const Color(0xFFFDE047));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Glowing mini sparkline painter for the 4 Index Ticker Cards.
class NeonMiniSparklinePainter extends CustomPainter {
  final Color color;
  final bool isPositive;
  final int seed;

  const NeonMiniSparklinePainter({
    required this.color,
    required this.isPositive,
    this.seed = 0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final pts = isPositive
        ? [0.85, 0.72, 0.78, 0.56, 0.62, 0.42, 0.48, 0.20]
        : [0.25, 0.40, 0.32, 0.58, 0.46, 0.70, 0.62, 0.84];
    final path = Path();
    final fill = Path();
    for (int i = 0; i < pts.length; i++) {
      final t = i / (pts.length - 1);
      final wobble = math.sin((i + seed) * 1.4) * 0.05;
      final x = t * size.width;
      final y = ((pts[i] + wobble).clamp(0.10, 0.92).toDouble()) * size.height;
      if (i == 0) {
        path.moveTo(x, y);
        fill.moveTo(x, size.height);
        fill.lineTo(x, y);
      } else {
        path.lineTo(x, y);
        fill.lineTo(x, y);
      }
    }
    fill.lineTo(size.width, size.height);
    fill.close();

    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withOpacity(0.32), color.withOpacity(0.0)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height)),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant NeonMiniSparklinePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.isPositive != isPositive;
}

/// Glowing Hero Current Signal Backdrop: rising neon bars + upward momentum arrow + ambient radial glow.
class NeonBullHeroBackdropPainter extends CustomPainter {
  final Color accentColor;
  final bool isBearish;

  const NeonBullHeroBackdropPainter({
    this.accentColor = const Color(0xFF10F07A),
    this.isBearish = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // Right-side ambient neon bloom
    final bloomCenter = Offset(w * 0.82, h * 0.52);
    canvas.drawCircle(
      bloomCenter,
      h * 0.78,
      Paint()
        ..shader = RadialGradient(
          colors: [
            accentColor.withOpacity(0.26),
            accentColor.withOpacity(0.06),
            Colors.transparent,
          ],
        ).createShader(Rect.fromCircle(center: bloomCenter, radius: h * 0.78)),
    );

    // Rising glowing momentum bars along bottom-right
    const barCount = 9;
    final startX = w * 0.56;
    final step = (w * 0.40) / barCount;
    for (int i = 0; i < barCount; i++) {
      final frac = (i + 1) / barCount;
      final bh = h * (0.14 + frac * 0.44);
      final x = startX + i * step;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, h - bh - 4, step * 0.58, bh),
        const Radius.circular(2.5),
      );
      canvas.drawRRect(
        rect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              accentColor.withOpacity(0.06),
              accentColor.withOpacity(0.28 + frac * 0.25),
            ],
          ).createShader(rect.outerRect),
      );
    }

    // Sleek glowing momentum trend arrow sweeping behind the right side
    final p = Path();
    if (!isBearish) {
      p.moveTo(w * 0.58, h * 0.78);
      p.quadraticBezierTo(w * 0.74, h * 0.62, w * 0.88, h * 0.24);
    } else {
      p.moveTo(w * 0.58, h * 0.26);
      p.quadraticBezierTo(w * 0.74, h * 0.46, w * 0.88, h * 0.78);
    }
    canvas.drawPath(
      p,
      Paint()
        ..color = accentColor.withOpacity(0.32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.0
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    canvas.drawPath(
      p,
      Paint()
        ..color = accentColor.withOpacity(0.82)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant NeonBullHeroBackdropPainter oldDelegate) =>
      oldDelegate.accentColor != accentColor || oldDelegate.isBearish != isBearish;
}

/// Glowing mini candlesticks backdrop for the 1m Last Candle Anomaly card.
class NeonCandleBackdropPainter extends CustomPainter {
  const NeonCandleBackdropPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final startX = w * 0.76;
    final candles = [
      (0.55, 0.82, true),
      (0.45, 0.70, false),
      (0.50, 0.78, true),
      (0.38, 0.65, false),
      (0.42, 0.76, true),
      (0.52, 0.84, false),
      (0.40, 0.72, true),
    ];
    for (int i = 0; i < candles.length; i++) {
      final c = candles[i];
      final x = startX + i * 8.5;
      if (x > w - 8) break;
      final col = c.$3 ? const Color(0xFF10F07A) : const Color(0xFFFF4567);
      final top = h * c.$1;
      final bot = h * c.$2;
      canvas.drawLine(
        Offset(x, top - 6),
        Offset(x, bot + 5),
        Paint()
          ..color = col.withOpacity(0.55)
          ..strokeWidth = 1.2,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x - 2.3, top, 4.6, math.max(5.0, bot - top)),
          const Radius.circular(1.2),
        ),
        Paint()..color = col.withOpacity(0.75),
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Glowing amber/gold rising equalizer bars backdrop for the Buyer Edge card.
class NeonBarsBackdropPainter extends CustomPainter {
  final Color color;
  const NeonBarsBackdropPainter({this.color = const Color(0xFFF59E0B)});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final glowRect = Rect.fromLTWH(w * 0.55, 0, w * 0.45, h);
    canvas.drawRect(
      glowRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [Colors.transparent, color.withOpacity(0.22)],
        ).createShader(glowRect),
    );
    const count = 11;
    final startX = w * 0.62;
    final step = (w * 0.35) / count;
    for (int i = 0; i < count; i++) {
      final frac = (i + 1) / count;
      final bh = h * (0.12 + frac * 0.50);
      final x = startX + i * step;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, h - bh - 3, step * 0.62, bh),
          const Radius.circular(2),
        ),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              const Color(0xFFEA580C).withOpacity(0.25),
              const Color(0xFFFACC15).withOpacity(0.65),
            ],
          ).createShader(Rect.fromLTWH(x, h - bh - 3, step * 0.62, bh)),
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Glowing cyan/blue bullseye target backdrop for the Kronos Target & Pre-Spike card.
class NeonTargetBackdropPainter extends CustomPainter {
  final Color color;
  const NeonTargetBackdropPainter({this.color = const Color(0xFF38BDF8)});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width - 34, size.height * 0.54);
    for (final r in [34.0, 24.0, 14.0]) {
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..color = color.withOpacity(0.22)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
    }
    canvas.drawCircle(center, 5.5, Paint()..color = color.withOpacity(0.48));
    // Diagonal arrow pointing into bullseye
    canvas.drawLine(
      Offset(center.dx + 26, center.dy - 26),
      center,
      Paint()
        ..color = const Color(0xFF60A5FA).withOpacity(0.55)
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
