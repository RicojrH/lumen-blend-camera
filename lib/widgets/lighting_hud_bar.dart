import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/blend_recipe.dart';
import '../theme/app_theme.dart';

/// Minimalist single-line viewfinder telemetry pill (`5600K · AUTO`).
class LightingHudBar extends StatelessWidget {
  final LightingProfile lighting;
  final PerspectiveState perspective;
  final VoidCallback onTapTelemetry;
  final VoidCallback onToggleAutoLight;

  const LightingHudBar({
    super.key,
    required this.lighting,
    required this.perspective,
    required this.onTapTelemetry,
    required this.onToggleAutoLight,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTapTelemetry,
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: AppTheme.glassDark,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: lighting.keyLightColor,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white54, width: 0.8),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '${lighting.kelvin.round()}K',
              style: const TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: onToggleAutoLight,
              behavior: HitTestBehavior.opaque,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: lighting.autoMatchEnabled
                      ? AppTheme.accentAmber.withValues(alpha: 0.18)
                      : const Color(0x18FFFFFF),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  lighting.autoMatchEnabled ? 'AUTO' : '手动',
                  style: TextStyle(
                    color: lighting.autoMatchEnabled
                        ? AppTheme.accentAmber
                        : AppTheme.textSecondary,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Clean ergonomic 360° circular Light Direction Compass.
class LightCompassDial extends StatelessWidget {
  final double azimuthDeg;
  final double size;
  final ValueChanged<double> onChanged;

  const LightCompassDial({
    super.key,
    required this.azimuthDeg,
    required this.onChanged,
    this.size = 96,
  });

  void _updateFromLocal(Offset local) {
    final center = Offset(size * 0.5, size * 0.5);
    final delta = local - center;
    if (delta.distance < 6) return;
    final deg =
        (math.atan2(delta.dy, delta.dx) * 180.0 / math.pi + 360.0) % 360.0;
    onChanged(deg);
  }

  @override
  Widget build(BuildContext context) {
    final rad = azimuthDeg * math.pi / 180.0;
    final radius = size * 0.35;
    final sunX = size * 0.5 + math.cos(rad) * radius;
    final sunY = size * 0.5 + math.sin(rad) * radius;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (d) => _updateFromLocal(d.localPosition),
      onPanUpdate: (d) => _updateFromLocal(d.localPosition),
      onTapDown: (d) => _updateFromLocal(d.localPosition),
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _CompassPainter(
            sunPos: Offset(sunX, sunY),
            azimuthDeg: azimuthDeg,
          ),
        ),
      ),
    );
  }
}

class _CompassPainter extends CustomPainter {
  final Offset sunPos;
  final double azimuthDeg;

  const _CompassPainter({
    required this.sunPos,
    required this.azimuthDeg,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final outerR = size.width * 0.47;
    final trackR = size.width * 0.35;

    canvas.drawCircle(center, outerR, Paint()..color = const Color(0xCC0A0D13));
    canvas.drawCircle(
      center,
      outerR,
      Paint()
        ..color = AppTheme.borderSubtle
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    canvas.drawCircle(
      center,
      trackR,
      Paint()
        ..color = const Color(0x28FFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );

    const labelStyle = TextStyle(
      color: AppTheme.textMuted,
      fontSize: 9,
      fontWeight: FontWeight.w600,
    );
    void drawDirLabel(String text, Offset pos) {
      final tp = TextPainter(
        text: TextSpan(text: text, style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(pos.dx - tp.width * 0.5, pos.dy - tp.height * 0.5));
    }

    drawDirLabel('上', Offset(center.dx, center.dy - outerR + 8));
    drawDirLabel('下', Offset(center.dx, center.dy + outerR - 8));
    drawDirLabel('左', Offset(center.dx - outerR + 8, center.dy));
    drawDirLabel('右', Offset(center.dx + outerR - 8, center.dy));

    // Shadow opposite ray
    final opposite = center - (sunPos - center) * 0.68;
    canvas.drawLine(
      center,
      opposite,
      Paint()
        ..color = Colors.white24
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(opposite, 2.5, Paint()..color = Colors.white38);

    // Sun incoming light ray
    canvas.drawLine(
      center,
      sunPos,
      Paint()
        ..color = AppTheme.accentAmber
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round,
    );

    canvas.drawCircle(center, 3.5, Paint()..color = Colors.white70);

    // Ergonomic glowing sun thumb
    canvas.drawCircle(
      sunPos,
      12.5,
      Paint()..color = AppTheme.accentAmber.withValues(alpha: 0.22),
    );
    canvas.drawCircle(sunPos, 7.5, Paint()..color = AppTheme.accentAmber);
    canvas.drawCircle(
      sunPos,
      7.5,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );
  }

  @override
  bool shouldRepaint(covariant _CompassPainter oldDelegate) =>
      oldDelegate.sunPos != sunPos || oldDelegate.azimuthDeg != azimuthDeg;
}
