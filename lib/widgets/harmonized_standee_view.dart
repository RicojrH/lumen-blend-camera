import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/blend_recipe.dart';
import '../services/perspective_engine.dart';

/// Ultra-smooth 60/120fps GPU standee renderer with exact optical parity to `CompositorEngine`:
/// - Isolates ONLY the GPU-harmonized standee inside a `RepaintBoundary` at stable logical size
///   so 60/120Hz drags, pinches, and rotations update a sub-millisecond GPU `Transform` matrix
///   WITHOUT re-executing the fragment shader!
/// - Paints 2-pass multiplicative grounded shadows DIRECTLY onto the parent viewfinder canvas
///   (NOT inside a `RepaintBoundary`, so `BlendMode.multiply` truly preserves real floor textures!).
class HarmonizedStandeeView extends StatefulWidget {
  final ui.Image standeeImage;
  final ui.FragmentProgram? shaderProgram;
  final Size viewportSize;
  final PlacementTransform placement;
  final PerspectiveState perspective;
  final LightingProfile lighting;
  final double timeSeed;

  const HarmonizedStandeeView({
    super.key,
    required this.standeeImage,
    required this.shaderProgram,
    required this.viewportSize,
    required this.placement,
    required this.perspective,
    required this.lighting,
    this.timeSeed = 1.0,
  });

  @override
  State<HarmonizedStandeeView> createState() => _HarmonizedStandeeViewState();
}

class _HarmonizedStandeeViewState extends State<HarmonizedStandeeView> {
  ui.FragmentShader? _shader;

  @override
  void initState() {
    super.initState();
    _shader = widget.shaderProgram?.fragmentShader();
  }

  @override
  void didUpdateWidget(covariant HarmonizedStandeeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shaderProgram != widget.shaderProgram) {
      _shader?.dispose();
      _shader = widget.shaderProgram?.fragmentShader();
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final placement = widget.placement;
    final perspective = widget.perspective;
    final lighting = widget.lighting;
    final viewportSize = widget.viewportSize;
    final standeeImage = widget.standeeImage;

    final perspScale = placement.lockToPerspectiveScale
        ? perspective.scaleFactorAtY(placement.anchorY)
        : 1.0;

    // Exact parity with CompositorEngine's `bgH * 0.56` baseline
    final baseH = (viewportSize.height * 0.56).clamp(120.0, 2000.0);
    final aspect = standeeImage.height > 0
        ? standeeImage.width / standeeImage.height
        : 0.66;
    final baseW = (baseH * aspect).clamp(60.0, 2000.0);

    final totalScale = (perspScale * placement.userScale).clamp(0.20, 3.0);
    final drawH = baseH * totalScale;
    final drawW = baseW * totalScale;

    final anchorX = placement.anchorX * viewportSize.width;
    final anchorY = placement.anchorY * viewportSize.height;

    final left = anchorX - baseW * 0.5;
    final top = anchorY - baseH;

    final matrix = PerspectiveEngine.buildStandeeMatrix(
      placement: placement,
      perspective: perspective,
    )..multiply(Matrix4.diagonal3Values(totalScale, totalScale, 1.0));

    Widget standeeWidget = RepaintBoundary(
      child: SizedBox(
        width: baseW,
        height: baseH,
        child: CustomPaint(
          isComplex: true,
          willChange: false,
          painter: _HarmonizedStandeePainter(
            image: standeeImage,
            shader: _shader,
            lighting: lighting,
            timeSeed: widget.timeSeed,
          ),
        ),
      ),
    );

    if (lighting.dofBlur > 0.25 && lighting.blendStrength > 0.05) {
      final sigma =
          (lighting.dofBlur * lighting.blendStrength * 0.68).clamp(0.0, 4.5);
      if (sigma > 0.1) {
        standeeWidget = ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: TileMode.decal,
          ),
          child: standeeWidget,
        );
      }
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // NO RepaintBoundary here so BlendMode.multiply genuinely multiplies
        // against the real floor/scene pixels beneath the character!
        if (lighting.shadowOpacity > 0.01 && lighting.blendStrength > 0.01)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _LiveShadowPainter(
                  standeeImage: standeeImage,
                  anchor: Offset(anchorX, anchorY),
                  drawSize: Size(drawW, drawH),
                  flipX: placement.flipX,
                  lighting: lighting,
                  perspective: perspective,
                  viewportSize: viewportSize,
                ),
              ),
            ),
          ),
        Positioned(
          left: left,
          top: top,
          width: baseW,
          height: baseH,
          child: Transform(
            alignment: Alignment.bottomCenter,
            transform: matrix,
            child: standeeWidget,
          ),
        ),
      ],
    );
  }
}

class _LiveShadowPainter extends CustomPainter {
  final ui.Image standeeImage;
  final Offset anchor;
  final Size drawSize;
  final bool flipX;
  final LightingProfile lighting;
  final PerspectiveState perspective;
  final Size viewportSize;

  const _LiveShadowPainter({
    required this.standeeImage,
    required this.anchor,
    required this.drawSize,
    required this.flipX,
    required this.lighting,
    required this.perspective,
    required this.viewportSize,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final opacity =
        (lighting.shadowOpacity * lighting.blendStrength).clamp(0.0, 0.92);
    if (opacity <= 0.01) return;

    final amb = lighting.ambientColor;
    // Deep ambient-tinted shadow multiplier for realistic floor darkening
    final shadowBaseColor = Color.fromARGB(
      255,
      (16 + amb.r * 255 * 0.20).round().clamp(10, 64),
      (18 + amb.g * 255 * 0.22).round().clamp(12, 68),
      (24 + amb.b * 255 * 0.28).round().clamp(16, 86),
    );

    final anchorNormY = anchor.dy / math.max(1.0, viewportSize.height);
    final flatness = PerspectiveEngine.contactEllipseFlatness(
      anchorNormY,
      perspective.horizonY,
    );
    final basis = PerspectiveEngine.computeShadowBasis(
      lighting: lighting,
      perspective: perspective,
      anchorYNorm: anchorNormY,
    );
    final wAxis = basis.widthAxis;
    final hAxis = basis.heightAxis;
    final flipSign = flipX ? -1.0 : 1.0;

    final srcRect = Rect.fromLTWH(
      0,
      0,
      standeeImage.width.toDouble(),
      standeeImage.height.toDouble(),
    );
    final dstRect = Rect.fromLTWH(
      -drawSize.width * 0.5,
      -drawSize.height,
      drawSize.width,
      drawSize.height,
    );

    // 1. Directional Cast Shadow with smooth foot-to-head distance attenuation
    canvas.save();
    canvas.translate(anchor.dx, anchor.dy);

    final shadowMatrix = Matrix4.identity()
      ..setEntry(0, 0, flipSign * wAxis.dx)
      ..setEntry(1, 0, flipSign * wAxis.dy)
      ..setEntry(0, 1, -hAxis.dx)
      ..setEntry(1, 1, -hAxis.dy);
    canvas.transform(shadowMatrix.storage);

    final softSigma = (2.8 + lighting.shadowSoftness * 8.0).clamp(2.0, 11.0);
    final layerPad = softSigma * 2.5 + 12.0;
    final layerRect = dstRect.inflate(layerPad);

    // Multiply this whole cast shadow layer cleanly into the real floor pixels
    canvas.saveLayer(
      layerRect,
      Paint()..blendMode = BlendMode.multiply,
    );
    final castPaint = Paint()
      ..filterQuality = FilterQuality.low
      ..colorFilter = ColorFilter.mode(
        shadowBaseColor.withValues(alpha: (opacity * 0.56).clamp(0.0, 0.66)),
        BlendMode.srcIn,
      )
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, softSigma);

    canvas.drawImageRect(standeeImage, srcRect, dstRect, castPaint);

    // Distance fade mask: denser near feet (y=0), softer & fainter toward head (y=-H)
    final fadePaint = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = ui.Gradient.linear(
        const Offset(0, 0),
        Offset(0, -drawSize.height),
        const [
          Color(0xFFFFFFFF),
          Color(0xCCFFFFFF),
          Color(0x55FFFFFF),
          Color(0x18FFFFFF),
        ],
        const [0.0, 0.28, 0.68, 1.0],
      );
    canvas.drawRect(layerRect, fadePaint);
    canvas.restore();
    canvas.restore();

    // 2. Grounded Contact Ambient Occlusion directly under shoes (multiplicative)
    final aoW = (drawSize.width * 0.38).clamp(22.0, 170.0);
    final aoH = (aoW * flatness * 0.56).clamp(5.0, 28.0);
    final aoOuterPaint = Paint()
      ..blendMode = BlendMode.multiply
      ..color =
          shadowBaseColor.withValues(alpha: (opacity * 0.46).clamp(0.0, 0.58))
      ..maskFilter = MaskFilter.blur(
        BlurStyle.normal,
        (4.0 + lighting.shadowSoftness * 4.5).clamp(2.8, 9.5),
      );
    final aoCorePaint = Paint()
      ..blendMode = BlendMode.multiply
      ..color =
          shadowBaseColor.withValues(alpha: (opacity * 0.68).clamp(0.0, 0.76))
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.0);

    canvas.save();
    canvas.translate(anchor.dx, anchor.dy + 1.0);
    canvas.rotate(perspective.rollDeg * math.pi / 180.0);
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: aoW, height: aoH),
      aoOuterPaint,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset.zero,
        width: aoW * 0.62,
        height: aoH * 0.52,
      ),
      aoCorePaint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LiveShadowPainter oldDelegate) {
    return oldDelegate.standeeImage != standeeImage ||
        oldDelegate.anchor != anchor ||
        oldDelegate.drawSize != drawSize ||
        oldDelegate.flipX != flipX ||
        oldDelegate.lighting != lighting ||
        oldDelegate.perspective != perspective ||
        oldDelegate.viewportSize != viewportSize;
  }
}

class _HarmonizedStandeePainter extends CustomPainter {
  final ui.Image image;
  final ui.FragmentShader? shader;
  final LightingProfile lighting;
  final double timeSeed;

  const _HarmonizedStandeePainter({
    required this.image,
    required this.shader,
    required this.lighting,
    required this.timeSeed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final activeShader = shader;

    if (activeShader != null) {
      final wb = lighting.whiteBalanceRgb;
      final lightVec = lighting.lightDirectionVector;
      final amb = lighting.ambientColor;
      final key = lighting.keyLightColor;
      final gnd = lighting.groundBounceColor;

      activeShader.setFloat(0, size.width);
      activeShader.setFloat(1, size.height);
      activeShader.setFloat(2, wb[0]);
      activeShader.setFloat(3, wb[1]);
      activeShader.setFloat(4, wb[2]);
      activeShader.setFloat(5, lighting.exposureEv);
      activeShader.setFloat(6, lighting.contrast);
      activeShader.setFloat(7, lighting.blackLift);
      activeShader.setFloat(8, lighting.saturation);
      activeShader.setFloat(9, lightVec.dx);
      activeShader.setFloat(10, lightVec.dy);
      activeShader.setFloat(11, lighting.directionalStrength);
      activeShader.setFloat(12, amb.r);
      activeShader.setFloat(13, amb.g);
      activeShader.setFloat(14, amb.b);
      activeShader.setFloat(15, lighting.ambientStrength);
      activeShader.setFloat(16, lighting.lightWrap);
      activeShader.setFloat(17, lighting.filmGrain);
      activeShader.setFloat(18, lighting.blendStrength);
      activeShader.setFloat(19, timeSeed);
      activeShader.setFloat(20, key.r);
      activeShader.setFloat(21, key.g);
      activeShader.setFloat(22, key.b);
      activeShader.setFloat(23, gnd.r);
      activeShader.setFloat(24, gnd.g);
      activeShader.setFloat(25, gnd.b);
      activeShader.setImageSampler(0, image);

      canvas.saveLayer(rect, Paint());
      canvas.drawRect(rect, Paint()..shader = activeShader);
      canvas.restore();
      return;
    }

    // Graceful fallback if shader fails to compile on legacy hardware
    final wb = lighting.whiteBalanceRgb;
    final ev =
        math.pow(2.0, lighting.exposureEv * lighting.blendStrength).toDouble();
    final rScale = 1.0 + (wb[0] * ev - 1.0) * lighting.blendStrength;
    final gScale = 1.0 + (wb[1] * ev - 1.0) * lighting.blendStrength;
    final bScale = 1.0 + (wb[2] * ev - 1.0) * lighting.blendStrength;
    final lift = lighting.blackLift * 255.0 * 0.45 * lighting.blendStrength;

    final paint = Paint()
      ..filterQuality = FilterQuality.high
      ..colorFilter = ColorFilter.matrix([
        rScale, 0, 0, 0, lift,
        0, gScale, 0, 0, lift,
        0, 0, bScale, 0, lift,
        0, 0, 0, 1, 0,
      ]);

    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      rect,
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _HarmonizedStandeePainter oldDelegate) {
    return oldDelegate.image != image ||
        oldDelegate.shader != shader ||
        oldDelegate.lighting != lighting ||
        oldDelegate.timeSeed != timeSeed;
  }
}
