import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/blend_recipe.dart';
import '../services/perspective_engine.dart';
import '../theme/app_theme.dart';

/// Clean, restrained on-canvas perspective gizmo.
/// Only visible & interactive when Perspective Grid mode is explicitly enabled so it
/// NEVER interferes with character dragging during normal camera framing!
class InteractiveHorizonOverlay extends StatefulWidget {
  final PerspectiveState perspective;
  final ValueChanged<PerspectiveState> onChanged;
  final ValueChanged<bool>? onActiveChanged;
  final VoidCallback? onRestoreAutoHorizon;

  const InteractiveHorizonOverlay({
    super.key,
    required this.perspective,
    required this.onChanged,
    this.onActiveChanged,
    this.onRestoreAutoHorizon,
  });

  @override
  State<InteractiveHorizonOverlay> createState() =>
      _InteractiveHorizonOverlayState();
}

class _InteractiveHorizonOverlayState extends State<InteractiveHorizonOverlay> {
  bool _isDragging = false;
  bool _isRotatingMode = false;
  double _startRollDeg = 0.0;
  double _startPointerAngleRad = 0.0;
  double _startHorizonY = 0.44;
  double _startVanishX = 0.50;
  Offset _startViewportPos = Offset.zero;

  Offset _globalToViewport(Offset globalPos) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return globalPos;
    return box.globalToLocal(globalPos);
  }

  void _onPanStart(DragStartDetails details, Size viewportSize) {
    final pos = _globalToViewport(details.globalPosition);
    final vp = Offset(
      widget.perspective.vanishingX.clamp(0.10, 0.90) * viewportSize.width,
      widget.perspective.horizonY.clamp(0.12, 0.82) * viewportSize.height,
    );

    final deltaFromVp = pos - vp;
    final rollRad = widget.perspective.rollDeg * math.pi / 180.0;
    final alongHorizon =
        deltaFromVp.dx * math.cos(rollRad) + deltaFromVp.dy * math.sin(rollRad);

    final rotateThreshold = (viewportSize.width * 0.16).clamp(52.0, 108.0);
    _isRotatingMode = alongHorizon.abs() > rotateThreshold;

    _startViewportPos = pos;
    _startHorizonY = widget.perspective.horizonY;
    _startVanishX = widget.perspective.vanishingX;
    _startRollDeg = widget.perspective.rollDeg;
    _startPointerAngleRad = math.atan2(deltaFromVp.dy, deltaFromVp.dx);

    setState(() => _isDragging = true);
    widget.onActiveChanged?.call(true);
  }

  void _onPanUpdate(DragUpdateDetails details, Size viewportSize) {
    final pos = _globalToViewport(details.globalPosition);

    if (_isRotatingMode) {
      final vp = Offset(
        widget.perspective.vanishingX.clamp(0.10, 0.90) * viewportSize.width,
        widget.perspective.horizonY.clamp(0.12, 0.82) * viewportSize.height,
      );
      final delta = pos - vp;
      if (delta.distance < 16.0) return;

      final currentAngle = math.atan2(delta.dy, delta.dx);
      double angleDiffRad = currentAngle - _startPointerAngleRad;
      while (angleDiffRad > math.pi) {
        angleDiffRad -= 2.0 * math.pi;
      }
      while (angleDiffRad < -math.pi) {
        angleDiffRad += 2.0 * math.pi;
      }

      double nextRoll =
          (_startRollDeg + angleDiffRad * 180.0 / math.pi).clamp(-35.0, 35.0);
      // Gentle magnetic snap to 0° level
      if (nextRoll.abs() < 0.8) nextRoll = 0.0;

      widget.onChanged(
        widget.perspective.copyWith(
          rollDeg: nextRoll,
          sensorSyncEnabled: false,
        ),
      );
    } else {
      final dragDelta = pos - _startViewportPos;
      final nextVx =
          (_startVanishX + dragDelta.dx / viewportSize.width).clamp(0.14, 0.86);
      final nextHy =
          (_startHorizonY + dragDelta.dy / viewportSize.height).clamp(0.14, 0.80);
      widget.onChanged(
        widget.perspective.copyWith(
          vanishingX: nextVx,
          horizonY: nextHy,
          pitchDeg: PerspectiveEngine.horizonYToPitchDeg(nextHy),
          sensorSyncEnabled: false,
        ),
      );
    }
  }

  void _onPanEnd() {
    if (mounted) setState(() => _isDragging = false);
    widget.onActiveChanged?.call(false);
  }

  void _onDoubleTap() {
    if (widget.onRestoreAutoHorizon != null) {
      widget.onRestoreAutoHorizon!();
    } else {
      widget.onChanged(
        widget.perspective.copyWith(
          rollDeg: 0.0,
          vanishingX: 0.50,
          sensorSyncEnabled: true,
        ),
      );
    }
  }

  void _updateQuadCorner(int idx, Offset globalPos, Size size) {
    final local = _globalToViewport(globalPos);
    final nx = (local.dx / size.width).clamp(0.03, 0.97);
    final ny = (local.dy / size.height).clamp(0.12, 0.96);
    final next = List<Offset>.from(widget.perspective.quadCorners);
    next[idx] = Offset(nx, ny);

    final farY = ((next[0].dy + next[1].dy) * 0.5 - 0.14).clamp(0.12, 0.78);
    final bottomAngleRad = math.atan2(
      (next[2].dy - next[3].dy) * size.height,
      (next[2].dx - next[3].dx) * size.width,
    );
    final rollDeg = (bottomAngleRad * 180.0 / math.pi).clamp(-35.0, 35.0);

    widget.onChanged(
      widget.perspective.copyWith(
        quadCorners: next,
        horizonY: farY,
        pitchDeg: PerspectiveEngine.horizonYToPitchDeg(farY),
        rollDeg: rollDeg,
        sensorSyncEnabled: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.perspective.showGrid) {
      return const SizedBox.shrink();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);

        if (widget.perspective.mode == PerspectiveMode.fourCornerPlane) {
          return _buildQuadCornerHandles(size);
        }

        final vx = widget.perspective.vanishingX.clamp(0.10, 0.90) * size.width;
        final hy = widget.perspective.horizonY.clamp(0.12, 0.82) * size.height;
        final stripWidth = size.width * 1.4;
        const stripHeight = 44.0;
        final rollRad = widget.perspective.rollDeg * math.pi / 180.0;

        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _HorizonHandlesPainter(
                    perspective: widget.perspective,
                    active: _isDragging,
                  ),
                ),
              ),
            ),
            Positioned(
              left: vx - stripWidth * 0.5,
              top: hy - stripHeight * 0.5,
              width: stripWidth,
              height: stripHeight,
              child: Transform.rotate(
                angle: rollRad,
                alignment: Alignment.center,
                child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onDoubleTap: _onDoubleTap,
                    onPanStart: (d) => _onPanStart(d, size),
                    onPanUpdate: (d) => _onPanUpdate(d, size),
                    onPanEnd: (_) => _onPanEnd(),
                    onPanCancel: _onPanEnd,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildQuadCornerHandles(Size size) {
    final corners = widget.perspective.quadCorners;
    const labels = ['1', '2', '3', '4'];

    return Stack(
      clipBehavior: Clip.none,
      children: [
        for (int i = 0; i < 4; i++)
          Positioned(
            left: corners[i].dx * size.width - 20,
            top: corners[i].dy * size.height - 20,
            width: 40,
            height: 40,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => widget.onActiveChanged?.call(true),
              onPanUpdate: (d) => _updateQuadCorner(i, d.globalPosition, size),
              onPanEnd: (_) => widget.onActiveChanged?.call(false),
              child: Center(
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: AppTheme.glassDark,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppTheme.accentAmber, width: 1.8),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    labels[i],
                    style: const TextStyle(
                      color: AppTheme.accentAmber,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _HorizonHandlesPainter extends CustomPainter {
  final PerspectiveState perspective;
  final bool active;

  const _HorizonHandlesPainter({
    required this.perspective,
    required this.active,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final vx = perspective.vanishingX.clamp(0.10, 0.90) * w;
    final hy = perspective.horizonY.clamp(0.12, 0.82) * h;

    final isLevel = perspective.rollDeg.abs() < 1.0;
    final vpColor = active
        ? AppTheme.accentAmber
        : isLevel
            ? AppTheme.accentMint
            : Colors.white;

    canvas.save();
    canvas.translate(vx, hy);
    canvas.rotate(perspective.rollDeg * math.pi / 180.0);
    canvas.translate(-vx, -hy);

    final wingDist = (w * 0.28).clamp(72.0, 126.0);

    // Center VP handle
    final vpCenter = Offset(vx, hy);
    canvas.drawCircle(vpCenter, 12, Paint()..color = const Color(0xCC080A0F));
    canvas.drawCircle(
      vpCenter,
      11,
      Paint()
        ..color = vpColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
    canvas.drawCircle(vpCenter, 2.5, Paint()..color = vpColor);

    // Left & Right minimalist rotation wing handles
    for (final gx in [vx - wingDist, vx + wingDist]) {
      if (gx < 22 || gx > w - 22) continue;
      final center = Offset(gx, hy);
      canvas.drawCircle(center, 10, Paint()..color = const Color(0xCC080A0F));
      canvas.drawCircle(
        center,
        9,
        Paint()
          ..color = AppTheme.accentAmber
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
      final arcRect = Rect.fromCircle(center: center, radius: 4.5);
      final arcPaint = Paint()
        ..color = AppTheme.accentAmber
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(arcRect, -math.pi * 0.65, math.pi * 0.8, false, arcPaint);
      canvas.drawArc(arcRect, math.pi * 0.35, math.pi * 0.8, false, arcPaint);
    }

    // Compact angle readout badge ONLY while actively dragging or tilted
    if (active || !isLevel) {
      final rollSign = perspective.rollDeg >= 0 ? '+' : '';
      final tp = TextPainter(
        text: TextSpan(
          text: '$rollSign${perspective.rollDeg.toStringAsFixed(1)}°',
          style: TextStyle(
            color: vpColor,
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final pillRect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(vx, hy - 22),
          width: tp.width + 12,
          height: tp.height + 4,
        ),
        const Radius.circular(8),
      );
      canvas.drawRRect(pillRect, Paint()..color = const Color(0xCC080A0F));
      tp.paint(canvas, Offset(vx - tp.width * 0.5, hy - 22 - tp.height * 0.5));
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HorizonHandlesPainter oldDelegate) =>
      oldDelegate.perspective != perspective || oldDelegate.active != active;
}
