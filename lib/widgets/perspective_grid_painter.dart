import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/blend_recipe.dart';
import '../services/perspective_engine.dart';
import '../theme/app_theme.dart';

/// Refined, restrained 3D perspective floor/surface guide painter.
/// Designed like a Leica/Halide architectural viewfinder: crisp hairlines,
/// zero neon clutter, and subtle placement feedback only while actively dragging or in perspective mode.
class PerspectiveGridPainter extends CustomPainter {
  final PerspectiveState perspective;
  final PlacementTransform placement;
  final LightingProfile lighting;
  final bool highlightPlacement;
  final bool highlightHorizon;

  const PerspectiveGridPainter({
    required this.perspective,
    required this.placement,
    required this.lighting,
    this.highlightPlacement = false,
    this.highlightHorizon = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final horizonPxY = perspective.horizonY.clamp(0.12, 0.82) * h;
    final vanishPxX = perspective.vanishingX.clamp(0.10, 0.90) * w;
    final anchorX = placement.anchorX * w;
    final anchorY = placement.anchorY * h;

    if (perspective.showGrid) {
      switch (perspective.mode) {
        case PerspectiveMode.onePointFloor:
          _paintRotated(canvas, vanishPxX, horizonPxY, () {
            _drawOnePointGrid(canvas, w, h, vanishPxX, horizonPxY);
            _drawHorizonLine(canvas, w, vanishPxX, horizonPxY);
          });
          break;
        case PerspectiveMode.twoPointCorner:
          _paintRotated(canvas, vanishPxX, horizonPxY, () {
            _drawTwoPointGrid(canvas, w, h, vanishPxX, horizonPxY);
            _drawHorizonLine(canvas, w, vanishPxX, horizonPxY);
          });
          break;
        case PerspectiveMode.fourCornerPlane:
          _drawFourCornerQuad(canvas, size);
          break;
        case PerspectiveMode.simpleHorizon:
          _paintRotated(canvas, vanishPxX, horizonPxY, () {
            _drawRuleOfThirds(canvas, w, h);
            _drawHorizonLine(canvas, w, vanishPxX, horizonPxY);
          });
          break;
      }
    }

    if (perspective.showGrid || highlightPlacement) {
      _drawPlacementAnchor(canvas, anchorX, anchorY);
    }
  }

  void _paintRotated(Canvas canvas, double vx, double hy, VoidCallback drawFn) {
    canvas.save();
    canvas.translate(vx, hy);
    canvas.rotate(perspective.rollDeg * math.pi / 180.0);
    canvas.translate(-vx, -hy);
    drawFn();
    canvas.restore();
  }

  void _drawOnePointGrid(
    Canvas canvas,
    double w,
    double h,
    double vx,
    double hy,
  ) {
    final diagPad = w * 0.5;
    final floorHeight = math.max(60.0, (h - hy) + diagPad * 0.4);

    final gridPaint = Paint()
      ..strokeWidth = 0.75
      ..style = PaintingStyle.stroke;

    const rayCount = 7;
    final spread = w * (1.25 + perspective.depthStrength * 0.6);
    for (int i = -rayCount; i <= rayCount; i++) {
      final t = i / rayCount;
      final bottomX = vx + t * spread;
      final centerWeight = (1.0 - t.abs() * 0.75).clamp(0.12, 1.0);
      gridPaint.color = Colors.white.withValues(alpha: 0.22 * centerWeight);
      canvas.drawLine(
        Offset(vx, hy),
        Offset(bottomX, hy + floorHeight),
        gridPaint,
      );
    }

    const rungCount = 6;
    for (int i = 1; i <= rungCount; i++) {
      final frac = i / rungCount;
      final yNorm = math.pow(frac, 2.05).toDouble();
      final y = hy + yNorm * floorHeight;
      gridPaint.color = Colors.white.withValues(alpha: 0.08 + frac * 0.16);
      canvas.drawLine(Offset(-diagPad, y), Offset(w + diagPad, y), gridPaint);
    }
  }

  void _drawTwoPointGrid(
    Canvas canvas,
    double w,
    double h,
    double vx,
    double hy,
  ) {
    final spreadPx = w * perspective.twoPointSpread.clamp(0.22, 0.75);
    final vpLeft = Offset(vx - spreadPx, hy);
    final vpRight = Offset(vx + spreadPx, hy);
    final floorHeight = math.max(80.0, h - hy + w * 0.3);

    final paintL = Paint()
      ..color = Colors.white.withValues(alpha: 0.20)
      ..strokeWidth = 0.75;
    final paintR = Paint()
      ..color = AppTheme.accentAmber.withValues(alpha: 0.20)
      ..strokeWidth = 0.75;

    const lineCount = 8;
    for (int i = 1; i <= lineCount; i++) {
      final frac = i / lineCount;
      final yTarget = hy + math.pow(frac, 1.65) * floorHeight;
      canvas.drawLine(vpLeft, Offset(w * 1.35, yTarget), paintL);
      canvas.drawLine(vpRight, Offset(-w * 0.35, yTarget), paintR);
    }

    canvas.drawLine(
      Offset(vx, hy - h * 0.22),
      Offset(vx, h),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.16)
        ..strokeWidth = 0.75,
    );
  }

  void _drawFourCornerQuad(Canvas canvas, Size size) {
    if (perspective.quadCorners.length != 4) return;
    final pts = perspective.quadCorners
        .map((c) => Offset(c.dx * size.width, c.dy * size.height))
        .toList();
    final tl = pts[0], tr = pts[1], br = pts[2], bl = pts[3];

    final path = Path()
      ..moveTo(tl.dx, tl.dy)
      ..lineTo(tr.dx, tr.dy)
      ..lineTo(br.dx, br.dy)
      ..lineTo(bl.dx, bl.dy)
      ..close();

    canvas.drawPath(
      path,
      Paint()..color = AppTheme.accentAmber.withValues(alpha: 0.06),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = (highlightHorizon ? AppTheme.accentAmber : Colors.white)
            .withValues(alpha: 0.72)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25,
    );

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.22)
      ..strokeWidth = 0.7;
    const divs = 5;
    for (int i = 1; i < divs; i++) {
      final t = i / divs;
      canvas.drawLine(Offset.lerp(tl, tr, t)!, Offset.lerp(bl, br, t)!, gridPaint);
      canvas.drawLine(Offset.lerp(tl, bl, t)!, Offset.lerp(tr, br, t)!, gridPaint);
    }
  }

  void _drawRuleOfThirds(Canvas canvas, double w, double h) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: 0.14)
      ..strokeWidth = 0.7;
    canvas.drawLine(Offset(w / 3, 0), Offset(w / 3, h), p);
    canvas.drawLine(Offset(w * 2 / 3, 0), Offset(w * 2 / 3, h), p);
    canvas.drawLine(Offset(0, h / 3), Offset(w, h / 3), p);
    canvas.drawLine(Offset(0, h * 2 / 3), Offset(w, h * 2 / 3), p);
  }

  void _drawHorizonLine(Canvas canvas, double w, double vx, double hy) {
    final isLevel = perspective.rollDeg.abs() < 1.0;
    final baseColor = highlightHorizon
        ? AppTheme.accentAmber
        : isLevel
            ? AppTheme.accentMint
            : Colors.white;
    final dashPaint = Paint()
      ..color = baseColor.withValues(alpha: highlightHorizon ? 0.90 : 0.60)
      ..strokeWidth = highlightHorizon ? 1.4 : 1.0;

    const dashW = 8.0;
    const gapW = 5.0;
    double x = -w * 0.35;
    while (x < w * 1.35) {
      if ((x - vx).abs() > 16.0) {
        canvas.drawLine(Offset(x, hy), Offset(x + dashW, hy), dashPaint);
      }
      x += dashW + gapW;
    }
  }

  void _drawPlacementAnchor(Canvas canvas, double ax, double ay) {
    final flatness = PerspectiveEngine.contactEllipseFlatness(
      placement.anchorY,
      perspective.horizonY,
    );
    final perspScale = perspective.scaleFactorAtY(placement.anchorY);
    final rx = (34.0 * perspScale * placement.userScale).clamp(20.0, 74.0);
    final ry = (rx * flatness).clamp(5.0, 24.0);

    final ringColor = highlightPlacement
        ? AppTheme.accentAmber
        : Colors.white.withValues(alpha: 0.55);

    canvas.save();
    canvas.translate(ax, ay);
    canvas.rotate(perspective.rollDeg * math.pi / 180.0);

    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: rx * 2, height: ry * 2),
      Paint()
        ..color = ringColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = highlightPlacement ? 1.4 : 1.0,
    );
    canvas.drawCircle(Offset.zero, 2.5, Paint()..color = ringColor);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant PerspectiveGridPainter oldDelegate) {
    return oldDelegate.perspective != perspective ||
        oldDelegate.placement != placement ||
        oldDelegate.lighting != lighting ||
        oldDelegate.highlightPlacement != highlightPlacement ||
        oldDelegate.highlightHorizon != highlightHorizon;
  }
}
