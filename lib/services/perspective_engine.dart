import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../models/blend_recipe.dart';

/// Exact WYSIWYG coordinate mapping between a `BoxFit.cover` viewport
/// and the underlying uncropped background photo.
class ViewportFitTransform {
  final double cropX;
  final double cropY;
  final double spanX;
  final double spanY;
  final double heightScaleRatio;

  const ViewportFitTransform({
    required this.cropX,
    required this.cropY,
    required this.spanX,
    required this.spanY,
    required this.heightScaleRatio,
  });

  static const ViewportFitTransform identity = ViewportFitTransform(
    cropX: 0.0,
    cropY: 0.0,
    spanX: 1.0,
    spanY: 1.0,
    heightScaleRatio: 1.0,
  );

  /// Computes how an image of aspect `imageAspect` is cropped inside a `BoxFit.cover`
  /// viewport of aspect `viewportAspect`.
  factory ViewportFitTransform.cover({
    required double viewportAspect,
    required double imageAspect,
  }) {
    if (viewportAspect <= 0.01 || imageAspect <= 0.01) {
      return identity;
    }
    if (imageAspect > viewportAspect) {
      // Image is wider than viewport -> left/right cropped, full height visible.
      final sx = (viewportAspect / imageAspect).clamp(0.1, 1.0);
      return ViewportFitTransform(
        cropX: (1.0 - sx) * 0.5,
        cropY: 0.0,
        spanX: sx,
        spanY: 1.0,
        heightScaleRatio: 1.0,
      );
    } else {
      // Image is taller than viewport -> top/bottom cropped, full width visible.
      final sy = (imageAspect / viewportAspect).clamp(0.1, 1.0);
      return ViewportFitTransform(
        cropX: 0.0,
        cropY: (1.0 - sy) * 0.5,
        spanX: 1.0,
        spanY: sy,
        heightScaleRatio: sy,
      );
    }
  }

  /// Maps a normalized viewport point `(vx, vy)` to normalized full-image coordinates.
  Offset viewportToImage(Offset v) {
    return Offset(
      (cropX + v.dx * spanX).clamp(0.0, 1.0),
      (cropY + v.dy * spanY).clamp(0.0, 1.0),
    );
  }

  /// Maps a normalized full-image point `(ix, iy)` back to normalized viewport coordinates.
  Offset imageToViewport(Offset i) {
    return Offset(
      ((i.dx - cropX) / spanX).clamp(0.0, 1.0),
      ((i.dy - cropY) / spanY).clamp(0.0, 1.0),
    );
  }

  /// Converts a viewport-space `BlendRecipe` into exact image-space coordinates
  /// so PhotoEditorScreen and CompositorEngine match the live viewfinder pixel-for-pixel.
  BlendRecipe recipeToImageSpace(BlendRecipe recipe) {
    final p = recipe.perspective;
    final pl = recipe.placement;

    final imgAnchor = viewportToImage(Offset(pl.anchorX, pl.anchorY));
    final imgHorizon = viewportToImage(Offset(p.vanishingX, p.horizonY));
    final imgQuad = p.quadCorners.map(viewportToImage).toList(growable: false);

    final nextPerspective = p.copyWith(
      horizonY: imgHorizon.dy,
      vanishingX: imgHorizon.dx,
      twoPointSpread: (p.twoPointSpread * spanX).clamp(0.16, 0.72),
      quadCorners: imgQuad,
      pitchDeg: PerspectiveEngine.horizonYToPitchDeg(imgHorizon.dy),
    );

    // Preserve visual standee height relative to the image:
    final oldPerspScale = pl.lockToPerspectiveScale
        ? p.scaleFactorAtY(pl.anchorY)
        : 1.0;
    final newPerspScale = pl.lockToPerspectiveScale
        ? nextPerspective.scaleFactorAtY(imgAnchor.dy)
        : 1.0;
    final perspRatio =
        newPerspScale > 0.01 ? (oldPerspScale / newPerspScale) : 1.0;
    final adjustedScale =
        (pl.userScale * heightScaleRatio * perspRatio).clamp(0.22, 2.8);

    return recipe.copyWith(
      placement: pl.copyWith(
        anchorX: imgAnchor.dx,
        anchorY: imgAnchor.dy,
        userScale: adjustedScale,
      ),
      perspective: nextPerspective,
    );
  }
}

/// Fuses device accelerometer data into real-time 3D perspective horizon & pitch/roll angles,
/// and provides geometric helpers for perspective grid lines, 3D standee transforms, and shadows.
class PerspectiveEngine {
  StreamSubscription<AccelerometerEvent>? _accelSub;
  double _filteredPitchDeg = -8.0;
  double _filteredRollDeg = 0.0;
  bool _hasReading = false;

  /// Typical smartphone main camera vertical FOV (~62 deg).
  static const double verticalFovDeg = 62.0;

  bool get isSupportedPlatform {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  /// Starts streaming smoothed pitch/roll updates derived from gravity vector.
  void startListening({
    required void Function(double pitchDeg, double rollDeg, double horizonY)
        onUpdate,
  }) {
    stopListening();
    if (!isSupportedPlatform) return;

    try {
      _accelSub = accelerometerEventStream(
        samplingPeriod: SensorInterval.uiInterval,
      ).listen(
        (AccelerometerEvent event) {
          final raw = computeOrientationFromGravity(event.x, event.y, event.z);
          if (!_hasReading) {
            _filteredPitchDeg = raw.pitchDeg;
            _filteredRollDeg = raw.rollDeg;
            _hasReading = true;
          } else {
            const alpha = 0.14;
            _filteredPitchDeg += (raw.pitchDeg - _filteredPitchDeg) * alpha;
            _filteredRollDeg += (raw.rollDeg - _filteredRollDeg) * alpha;
          }
          final horizonY = pitchToHorizonY(_filteredPitchDeg);
          onUpdate(_filteredPitchDeg, _filteredRollDeg, horizonY);
        },
        onError: (Object error) {
          debugPrint('PerspectiveEngine sensor error: $error');
        },
      );
    } catch (e) {
      debugPrint('PerspectiveEngine unable to attach accelerometer: $e');
    }
  }

  void stopListening() {
    _accelSub?.cancel();
    _accelSub = null;
    _hasReading = false;
  }

  /// Pure math conversion from portrait device gravity vector `(gx, gy, gz)` in m/s^2
  /// to camera pitch (deg, negative = tilted downward) and roll (deg).
  static ({double pitchDeg, double rollDeg}) computeOrientationFromGravity(
    double gx,
    double gy,
    double gz,
  ) {
    final horizMag = math.sqrt(gx * gx + gy * gy).clamp(0.001, 100.0);
    final pitchRad = -math.atan2(gz, horizMag);
    final rollRad = math.atan2(-gx, gy.abs() < 0.1 ? 0.1 : gy);

    final pitchDeg = (pitchRad * 180.0 / math.pi).clamp(-55.0, 40.0);
    final rollDeg = (rollRad * 180.0 / math.pi).clamp(-30.0, 30.0);
    return (pitchDeg: pitchDeg, rollDeg: rollDeg);
  }

  /// Maps camera pitch angle (degrees) to normalized screen horizon Y (0.14..0.78).
  static double pitchToHorizonY(double pitchDeg) {
    final halfFovRad = (verticalFovDeg * 0.5) * math.pi / 180.0;
    final pitchRad = pitchDeg * math.pi / 180.0;
    final offset = math.tan(pitchRad) / (2.0 * math.tan(halfFovRad));
    return (0.50 + offset).clamp(0.14, 0.78);
  }

  /// Inverse helper: converts a user-dragged horizonY back to approximate pitch degrees.
  static double horizonYToPitchDeg(double horizonY) {
    final halfFovRad = (verticalFovDeg * 0.5) * math.pi / 180.0;
    final pitchRad = math.atan((horizonY - 0.50) * 2.0 * math.tan(halfFovRad));
    return (pitchRad * 180.0 / math.pi).clamp(-55.0, 40.0);
  }

  /// Builds a 3D perspective Matrix4 for rendering the standee naturally on the ground plane,
  /// including coupling to camera pitch & horizon roll (`rollDeg`).
  static Matrix4 buildStandeeMatrix({
    required PlacementTransform placement,
    required PerspectiveState perspective,
  }) {
    final autoTiltX = (perspective.pitchDeg * 0.0045).clamp(-0.18, 0.12);
    final totalTiltX = (placement.tiltXRad + autoTiltX).clamp(-0.38, 0.38);
    final rollRad = perspective.rollDeg * math.pi / 180.0;

    final m = Matrix4.identity()
      ..setEntry(3, 2, 0.0012 * perspective.depthStrength)
      ..rotateZ(placement.rotationRad + rollRad)
      ..rotateX(totalTiltX)
      ..rotateY(placement.yawYRad);

    if (placement.flipX) {
      m.multiply(Matrix4.diagonal3Values(-1.0, 1.0, 1.0));
    }
    return m;
  }

  /// Computes continuous, non-degenerate 360-degree ground-plane basis vectors
  /// `(widthAxis, heightAxis)` mapping standee local width `u` (-W/2..+W/2) and
  /// height from feet `h` (0..H) onto 2D viewport ground coordinates around `(anchorX, anchorY)`.
  ///
  /// Keeps shoe-contact width grounded while preserving natural 3D body thickness
  /// even under pure side lighting (0° / 180°) so shadows never collapse to a 1px slit.
  static ({Offset widthAxis, Offset heightAxis}) computeShadowBasis({
    required LightingProfile lighting,
    required PerspectiveState perspective,
    required double anchorYNorm,
  }) {
    final lightVec = lighting.lightDirectionVector;
    final castDirX = -lightVec.dx;
    final castDirY = -lightVec.dy;

    final flatness = contactEllipseFlatness(anchorYNorm, perspective.horizonY);
    final shadowLen = lighting.shadowLengthFactor;

    final hx = castDirX * shadowLen * 0.78;
    final hy = castDirY * shadowLen * flatness * 1.48;

    // Grounded horizontal base that smoothly adds subtle perpendicular floor volume
    // when light approaches pure side-angles (|castDirY| -> 0), guaranteeing |det| > 0 everywhere.
    final wx = castDirY * 0.92;
    final wy = -castDirX * flatness * 0.56;

    final rollRad = perspective.rollDeg * math.pi / 180.0;
    final cosR = math.cos(rollRad);
    final sinR = math.sin(rollRad);

    return (
      widthAxis: Offset(wx * cosR - wy * sinR, wx * sinR + wy * cosR),
      heightAxis: Offset(hx * cosR - hy * sinR, hx * sinR + hy * cosR),
    );
  }

  static double groundDepthRatio(double anchorY, double horizonY) {
    final safeH = horizonY.clamp(0.10, 0.78);
    return ((anchorY - safeH) / (1.0 - safeH)).clamp(0.05, 1.25);
  }

  static double estimateDistanceMeters(double anchorY, double horizonY) {
    final depth = groundDepthRatio(anchorY, horizonY);
    return (1.2 / depth).clamp(0.8, 18.0);
  }

  static double contactEllipseFlatness(double anchorY, double horizonY) {
    final depth = groundDepthRatio(anchorY, horizonY);
    return (0.14 + depth * 0.22).clamp(0.12, 0.42);
  }
}
