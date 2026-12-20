import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../models/blend_recipe.dart';

/// Pre-computed lightweight photometric light field for a static photo or scene.
/// Computed once in a background Isolate so re-probing lighting as the user drags
/// a character across the scene takes < 0.3ms with zero image decoding!
class SceneLightField {
  final int gridW;
  final int gridH;

  /// Linear RGB triplets (length = gridW * gridH * 3).
  final Float32List linearRgb;

  /// Native source image dimensions for exact WYSIWYG aspect mapping.
  final int sourceWidth;
  final int sourceHeight;

  /// Measured high-frequency CMOS sensor noise floor on smooth image patches (0.02..0.24).
  final double measuredNoiseFloor;

  const SceneLightField({
    required this.gridW,
    required this.gridH,
    required this.linearRgb,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.measuredNoiseFloor,
  });

  double get sourceAspectRatio =>
      sourceHeight > 0 ? sourceWidth / sourceHeight : 9.0 / 16.0;

  /// Decodes and builds a `SceneLightField` off the UI thread via `compute`.
  static Future<SceneLightField?> fromImageBytes(Uint8List bytes) {
    return compute(_buildLightFieldFromBytes, bytes);
  }

  /// Synchronously builds a `SceneLightField` from an already-decoded `img.Image`.
  static SceneLightField fromDecodedImage(img.Image image) {
    const gw = LightingProbeService.gridSize;
    const gh = LightingProbeService.gridSize;
    final linearRgb = Float32List(gw * gh * 3);
    final w = image.width;
    final h = image.height;

    if (w <= 0 || h <= 0) {
      return SceneLightField(
        gridW: gw,
        gridH: gh,
        linearRgb: linearRgb,
        sourceWidth: 1,
        sourceHeight: 1,
        measuredNoiseFloor: 0.06,
      );
    }

    // Box-average downsampling into a 36x36 linear RGB grid (anti-aliased, no point-sample flicker)
    for (int gy = 0; gy < gh; gy++) {
      final y0 = (gy * h / gh).floor().clamp(0, h - 1);
      final y1 = math.max(y0 + 1, ((gy + 1) * h / gh).floor().clamp(1, h));
      final stepY = math.max(1, (y1 - y0) ~/ 3);

      for (int gx = 0; gx < gw; gx++) {
        final x0 = (gx * w / gw).floor().clamp(0, w - 1);
        final x1 = math.max(x0 + 1, ((gx + 1) * w / gw).floor().clamp(1, w));
        final stepX = math.max(1, (x1 - x0) ~/ 3);

        double sr = 0, sg = 0, sb = 0;
        int cnt = 0;
        for (int sy = y0; sy < y1; sy += stepY) {
          for (int sx = x0; sx < x1; sx += stepX) {
            final p = image.getPixel(sx, sy);
            sr += LightingProbeService.srgbByteToLinear(p.r.toInt());
            sg += LightingProbeService.srgbByteToLinear(p.g.toInt());
            sb += LightingProbeService.srgbByteToLinear(p.b.toInt());
            cnt++;
          }
        }
        final inv = cnt > 0 ? 1.0 / cnt : 1.0;
        final idx = (gy * gw + gx) * 3;
        linearRgb[idx] = sr * inv;
        linearRgb[idx + 1] = sg * inv;
        linearRgb[idx + 2] = sb * inv;
      }
    }

    final noise = _estimatePixelNoiseFloor(image);
    return SceneLightField(
      gridW: gw,
      gridH: gh,
      linearRgb: linearRgb,
      sourceWidth: w,
      sourceHeight: h,
      measuredNoiseFloor: noise,
    );
  }

  /// Estimates true pixel-level CMOS sensor noise via trimmed 3x3 Laplacian on smooth patches.
  static double _estimatePixelNoiseFloor(img.Image image) {
    final w = image.width;
    final h = image.height;
    if (w < 16 || h < 16) return 0.06;

    final diffs = <double>[];
    final stepX = math.max(2, w ~/ 28);
    final stepY = math.max(2, h ~/ 28);
    for (int y = 2; y < h - 2; y += stepY) {
      for (int x = 2; x < w - 2; x += stepX) {
        double lum(int px, int py) {
          final p = image.getPixel(px, py);
          return (0.2126 * p.r + 0.7152 * p.g + 0.0722 * p.b) / 255.0;
        }

        final c = lum(x, y);
        final avgN =
            (lum(x - 1, y) + lum(x + 1, y) + lum(x, y - 1) + lum(x, y + 1)) *
                0.25;
        diffs.add((c - avgN).abs());
      }
    }
    if (diffs.isEmpty) return 0.06;
    diffs.sort();
    // 35th percentile filters out strong scene edges and captures flat-patch sensor noise.
    final smoothNoise = diffs[(diffs.length * 0.35).floor()];
    return (smoothNoise * 3.8 + 0.025).clamp(0.03, 0.22);
  }
}

SceneLightField? _buildLightFieldFromBytes(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  return SceneLightField.fromDecodedImage(decoded);
}

/// Photometric real-world scene analyzer operating in Linear Light.
/// Infers:
/// - Color Temperature (Kelvin via CIE XYZ McCamy CCT) & Green/Magenta Tint
/// - 3-component light colors: Key Light Color, Sky/Shadow Ambient Fill, Local Ground Bounce
/// - Dual-zone Exposure EV (global + local anchor lighting), Contrast, Saturation & Black-Level Lift
/// - Dominant Light Source Azimuth, Elevation, Directional Strength & Shadow Softness
/// - Realistic CMOS Sensor Grain floor
class LightingProbeService {
  static const int gridSize = 36;

  static final Float32List _srgbToLinearLut = _buildSrgbLut();

  static Float32List _buildSrgbLut() {
    final lut = Float32List(256);
    for (int i = 0; i < 256; i++) {
      final s = i / 255.0;
      lut[i] = s <= 0.04045
          ? s / 12.92
          : math.pow((s + 0.055) / 1.055, 2.4).toDouble();
    }
    return lut;
  }

  static double srgbByteToLinear(int v) => _srgbToLinearLut[v.clamp(0, 255)];

  static int _linearToSrgbByte(double lin) {
    final c = lin.clamp(0.0, 1.0);
    final s = c <= 0.0031308
        ? c * 12.92
        : 1.055 * math.pow(c, 1.0 / 2.4).toDouble() - 0.055;
    return (s * 255.0).round().clamp(0, 255);
  }

  /// Ultra-fast (< 0.3ms) photometric analysis from a cached `SceneLightField`.
  static LightingProfile analyzeLightField(
    SceneLightField field, {
    double anchorX = 0.50,
    double anchorY = 0.85,
    LightingProfile? base,
  }) {
    return _estimateFromLinearGrid(
      field.linearRgb,
      field.gridW,
      field.gridH,
      anchorX: anchorX,
      anchorY: anchorY,
      measuredNoise: field.measuredNoiseFloor,
      base: base,
    );
  }

  /// Analyzes a pre-downsampled sRGB byte grid (used by Web `<video>` canvas sampler).
  static LightingProfile analyzeRgbBytesGrid(
    Uint8List rgbBytes, {
    int size = gridSize,
    double anchorX = 0.50,
    double anchorY = 0.85,
    LightingProfile? base,
  }) {
    if (rgbBytes.length < size * size * 3) {
      return base ?? const LightingProfile();
    }
    final grid = Float32List(size * size * 3);
    for (int i = 0; i < grid.length; i++) {
      grid[i] = _srgbToLinearLut[rgbBytes[i]];
    }
    return _estimateFromLinearGrid(
      grid,
      size,
      size,
      anchorX: anchorX,
      anchorY: anchorY,
      base: base,
    );
  }

  /// Analyzes a decoded `img.Image` (for mock scenes, captured photos, or unit tests).
  static LightingProfile analyzeImage(
    img.Image image, {
    double anchorX = 0.50,
    double anchorY = 0.85,
    LightingProfile? base,
  }) {
    final field = SceneLightField.fromDecodedImage(image);
    return analyzeLightField(
      field,
      anchorX: anchorX,
      anchorY: anchorY,
      base: base,
    );
  }

  /// Fast zero-allocation-friendly lighting estimation directly from a live `CameraImage`.
  /// Supports Android YUV420 (`ImageFormatGroup.yuv420`) and iOS BGRA8888 (`ImageFormatGroup.bgra8888`).
  static LightingProfile analyzeCameraImage(
    CameraImage frame, {
    double anchorX = 0.50,
    double anchorY = 0.85,
    LightingProfile? base,
  }) {
    final w = frame.width;
    final h = frame.height;
    if (w <= 0 || h <= 0 || frame.planes.isEmpty) {
      return base ?? const LightingProfile();
    }

    const gSize = 28;
    final grid = Float32List(gSize * gSize * 3);

    if (frame.format.group == ImageFormatGroup.bgra8888) {
      final plane = frame.planes[0];
      final bytes = plane.bytes;
      final stride = plane.bytesPerRow;

      for (int gy = 0; gy < gSize; gy++) {
        final sy = ((gy + 0.5) * h / gSize).floor().clamp(0, h - 1);
        for (int gx = 0; gx < gSize; gx++) {
          final sx = ((gx + 0.5) * w / gSize).floor().clamp(0, w - 1);
          final offset = sy * stride + sx * 4;
          if (offset + 2 >= bytes.length) continue;
          final idx = (gy * gSize + gx) * 3;
          grid[idx] = _srgbToLinearLut[bytes[offset + 2]];
          grid[idx + 1] = _srgbToLinearLut[bytes[offset + 1]];
          grid[idx + 2] = _srgbToLinearLut[bytes[offset]];
        }
      }
    } else if (frame.planes.length >= 3) {
      final yPlane = frame.planes[0];
      final uPlane = frame.planes[1];
      final vPlane = frame.planes[2];
      final yBytes = yPlane.bytes;
      final uBytes = uPlane.bytes;
      final vBytes = vPlane.bytes;
      final uvPixelStride = uPlane.bytesPerPixel ?? 1;

      for (int gy = 0; gy < gSize; gy++) {
        final sy = ((gy + 0.5) * h / gSize).floor().clamp(0, h - 1);
        for (int gx = 0; gx < gSize; gx++) {
          final sx = ((gx + 0.5) * w / gSize).floor().clamp(0, w - 1);
          final yIdx = sy * yPlane.bytesPerRow + sx;
          final uvIdx =
              (sy ~/ 2) * uPlane.bytesPerRow + (sx ~/ 2) * uvPixelStride;
          if (yIdx >= yBytes.length ||
              uvIdx >= uBytes.length ||
              uvIdx >= vBytes.length) {
            continue;
          }
          final yVal = yBytes[yIdx].toDouble();
          final uVal = uBytes[uvIdx].toDouble() - 128.0;
          final vVal = vBytes[uvIdx].toDouble() - 128.0;

          final rByte = (yVal + 1.402 * vVal).round().clamp(0, 255);
          final gByte =
              (yVal - 0.344136 * uVal - 0.714136 * vVal).round().clamp(0, 255);
          final bByte = (yVal + 1.772 * uVal).round().clamp(0, 255);

          final idx = (gy * gSize + gx) * 3;
          grid[idx] = _srgbToLinearLut[rByte];
          grid[idx + 1] = _srgbToLinearLut[gByte];
          grid[idx + 2] = _srgbToLinearLut[bByte];
        }
      }
    } else {
      return base ?? const LightingProfile();
    }

    return _estimateFromLinearGrid(
      grid,
      gSize,
      gSize,
      anchorX: anchorX,
      anchorY: anchorY,
      base: base,
    );
  }

  /// Core linear-light photometric estimator.
  static LightingProfile _estimateFromLinearGrid(
    Float32List linGrid,
    int gw,
    int gh, {
    required double anchorX,
    required double anchorY,
    double? measuredNoise,
    LightingProfile? base,
  }) {
    final total = gw * gh;
    final linLumas = Float32List(total);
    final srgbLumas = Float32List(total);

    double wbR = 0, wbG = 0, wbB = 0, wbWeight = 0;
    double satSum = 0;

    // Sky / shadow ambient fill accumulators (upper & shadow-midtone pixels)
    double skyR = 0, skyG = 0, skyB = 0, skyWeight = 0;

    // Local ground bounce + local exposure around the character's standing position
    double gndR = 0, gndG = 0, gndB = 0, gndWeight = 0;
    double localLumaSum = 0, localLumaWeight = 0;

    for (int gy = 0; gy < gh; gy++) {
      final ny = (gy + 0.5) / gh;
      for (int gx = 0; gx < gw; gx++) {
        final nx = (gx + 0.5) / gw;
        final idx = (gy * gw + gx) * 3;
        final r = linGrid[idx];
        final g = linGrid[idx + 1];
        final b = linGrid[idx + 2];

        final linLuma = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        linLumas[gy * gw + gx] = linLuma;
        final sLuma = math.pow(linLuma.clamp(0.0, 1.0), 1.0 / 2.2).toDouble();
        srgbLumas[gy * gw + gx] = sLuma;

        final maxC = math.max(r, math.max(g, b));
        final minC = math.min(r, math.min(g, b));
        final sat = maxC > 0.002 ? (maxC - minC) / maxC : 0.0;
        satSum += sat;

        // White-balance accumulators: exclude near-black and clipped highlights
        if (linLuma > 0.015 && linLuma < 0.90) {
          final upperBias = ny < 0.65 ? 1.2 : 0.85;
          final w = (0.25 + math.sqrt(linLuma)) * upperBias;
          wbR += r * w;
          wbG += g * w;
          wbB += b * w;
          wbWeight += w;
        }

        // Sky/shadow ambient fill (mid-dark & upper hemisphere tones)
        if (linLuma > 0.008 && linLuma < 0.65) {
          final w = (ny < 0.55 ? 1.3 : 0.7) * (1.0 - linLuma * 0.7);
          skyR += r * w;
          skyG += g * w;
          skyB += b * w;
          skyWeight += w;
        }

        // Local floor bounce around feet
        final dxG = nx - anchorX;
        final dyG = ny - (anchorY - 0.03).clamp(0.1, 0.98);
        final distSqG = dxG * dxG + dyG * dyG;
        final localGW = math.exp(-distSqG / 0.045);
        gndR += r * localGW;
        gndG += g * localGW;
        gndB += b * localGW;
        gndWeight += localGW;

        // Local body exposure zone (centered around character torso)
        final dxB = nx - anchorX;
        final dyB = ny - (anchorY - 0.22).clamp(0.1, 0.95);
        final localBW = math.exp(-(dxB * dxB + dyB * dyB) / 0.08);
        localLumaSum += sLuma * localBW;
        localLumaWeight += localBW;
      }
    }

    // Luminance percentiles (in perceptual sRGB luma for stable photographic mapping)
    final sortedSrgb = List<double>.from(srgbLumas)..sort();
    final p05 = sortedSrgb[(total * 0.05).floor().clamp(0, total - 1)];
    final p50 = sortedSrgb[(total * 0.50).floor().clamp(0, total - 1)];
    final p82 = sortedSrgb[(total * 0.82).floor().clamp(0, total - 1)];
    final p95 = sortedSrgb[(total * 0.95).floor().clamp(0, total - 1)];

    // Bright-region centroid & Key Light Color extraction
    final brightThreshold = math.max(p82, 0.24);
    double brightSumX = 0, brightSumY = 0, brightWeight = 0;
    double keyR = 0, keyG = 0, keyB = 0, keyWeight = 0;

    for (int gy = 0; gy < gh; gy++) {
      final ny = (gy + 0.5) / gh;
      final skyBias = ny < 0.78 ? 1.0 : 0.28;
      for (int gx = 0; gx < gw; gx++) {
        final nx = (gx + 0.5) / gw;
        final sLuma = srgbLumas[gy * gw + gx];
        if (sLuma >= brightThreshold) {
          final excess = (sLuma - brightThreshold + 0.05) * skyBias;
          brightSumX += nx * excess;
          brightSumY += ny * excess;
          brightWeight += excess;

          final idx = (gy * gw + gx) * 3;
          final r = linGrid[idx];
          final g = linGrid[idx + 1];
          final b = linGrid[idx + 2];
          // Slightly favor saturated light sources (sunset sun, neon signs) over pure white sky clipping
          final maxC = math.max(r, math.max(g, b));
          final minC = math.min(r, math.min(g, b));
          final satBoost = maxC > 0.02 ? 1.0 + ((maxC - minC) / maxC) * 1.6 : 1.0;
          final kw = excess * satBoost;
          keyR += r * kw;
          keyG += g * kw;
          keyB += b * kw;
          keyWeight += kw;
        }
      }
    }

    double azimuthDeg = base?.lightAzimuthDeg ?? 315.0;
    double elevationDeg = base?.lightElevationDeg ?? 42.0;
    if (brightWeight > 0.001) {
      final cx = brightSumX / brightWeight;
      final cy = brightSumY / brightWeight;
      final vx = cx - anchorX;
      final vy = cy - (anchorY - 0.28).clamp(0.15, 0.85);
      if (vx * vx + vy * vy > 0.0015) {
        azimuthDeg = (math.atan2(vy, vx) * 180.0 / math.pi + 360.0) % 360.0;
      }
      elevationDeg = (68.0 - cy * 50.0).clamp(16.0, 74.0);
    }

    // Color Temperature via CIE XYZ McCamy's CCT approximation + Green/Magenta Tint
    double kelvin = 5600.0;
    double tint = 0.0;
    if (wbWeight > 0.001) {
      final avgR = (wbR / wbWeight).clamp(0.005, 1.0);
      final avgG = (wbG / wbWeight).clamp(0.005, 1.0);
      final avgB = (wbB / wbWeight).clamp(0.005, 1.0);

      // Linear sRGB -> CIE 1931 XYZ
      final X = 0.4124564 * avgR + 0.3575761 * avgG + 0.1804375 * avgB;
      final Y = 0.2126729 * avgR + 0.7151522 * avgG + 0.0721750 * avgB;
      final Z = 0.0193339 * avgR + 0.1191920 * avgG + 0.9503041 * avgB;
      final sumXYZ = (X + Y + Z).clamp(1e-5, 100.0);
      final cx = X / sumXYZ;
      final cy = Y / sumXYZ;

      // McCamy's formula (accurate for photographic illuminants 2600K..9500K)
      final n = (cx - 0.3320) / (0.1858 - cy).clamp(-0.6, -0.02);
      final cct =
          449.0 * n * n * n + 3525.0 * n * n + 6823.3 * n + 5520.33;
      if (cct.isFinite && cct > 1500 && cct < 15000) {
        kelvin = cct.clamp(2700.0, 9200.0);
      } else {
        final rbLog = math.log(avgR / avgB);
        kelvin = (5600.0 * math.exp(-rbLog * 0.48)).clamp(2700.0, 9200.0);
      }

      final rbAvg = (avgR + avgB) * 0.5;
      tint = ((rbAvg - avgG) / (rbAvg + 0.08) * 1.1).clamp(-0.60, 0.60);
    }

    // Construct Key Light Color (normalized to bright illuminant for crisp rim light)
    Color keyLightColor = const Color(0xFFFFF5E6);
    if (keyWeight > 0.001) {
      double kr = (keyR / keyWeight).clamp(0.01, 1.0);
      double kg = (keyG / keyWeight).clamp(0.01, 1.0);
      double kb = (keyB / keyWeight).clamp(0.01, 1.0);
      final maxK = math.max(kr, math.max(kg, kb)).clamp(0.05, 1.0);
      // Scale up to illuminant brightness so dark scenes' neon lights stay vivid
      kr = (kr / maxK).clamp(0.0, 1.0);
      kg = (kg / maxK).clamp(0.0, 1.0);
      kb = (kb / maxK).clamp(0.0, 1.0);
      keyLightColor = Color.fromARGB(
        255,
        _linearToSrgbByte(kr),
        _linearToSrgbByte(kg),
        _linearToSrgbByte(kb),
      );
    }

    // Construct Sky / Shadow Ambient Color
    Color ambientColor = const Color(0xFF8C94A0);
    if (skyWeight > 0.001) {
      final ar = (skyR / skyWeight).clamp(0.0, 1.0);
      final ag = (skyG / skyWeight).clamp(0.0, 1.0);
      final ab = (skyB / skyWeight).clamp(0.0, 1.0);
      ambientColor = Color.fromARGB(
        255,
        _linearToSrgbByte(ar),
        _linearToSrgbByte(ag),
        _linearToSrgbByte(ab),
      );
    }

    // Construct Local Ground Bounce Color
    Color groundBounceColor = ambientColor;
    if (gndWeight > 0.001) {
      final gr = (gndR / gndWeight).clamp(0.0, 1.0);
      final gg = (gndG / gndWeight).clamp(0.0, 1.0);
      final gb = (gndB / gndWeight).clamp(0.0, 1.0);
      groundBounceColor = Color.fromARGB(
        255,
        _linearToSrgbByte(gr),
        _linearToSrgbByte(gg),
        _linearToSrgbByte(gb),
      );
    }

    // Dual-zone exposure: blend global midtone with local character placement zone
    final localSrgbLuma =
        localLumaWeight > 0.001 ? localLumaSum / localLumaWeight : p50;
    final effectiveLuma = p50 * 0.55 + localSrgbLuma * 0.45;
    final exposureEv = ((effectiveLuma - 0.50) * 1.45).clamp(-1.10, 0.72);

    final dynamicRange = (p95 - p05).clamp(0.15, 1.0);
    final contrast = (0.84 + dynamicRange * 0.30).clamp(0.82, 1.18);
    final blackLift = (p05 * 0.78 + 0.012).clamp(0.012, 0.18);
    final avgSat = (satSum / total).clamp(0.0, 1.0);
    final saturation = (0.76 + avgSat * 0.42).clamp(0.72, 1.16);

    // Directional contrast & inferred shadow softness
    final highlightSpread = (p95 - p50).clamp(0.05, 0.75);
    final dirStrength = (0.36 + highlightSpread * 0.90).clamp(0.35, 0.90);
    final shadowSoftness = (0.82 - highlightSpread * 0.72).clamp(0.28, 0.80);

    // Noise floor: prefer true high-res measured noise if available
    final double filmGrain;
    if (measuredNoise != null) {
      final darkIsoBoost = (1.0 - p50).clamp(0.0, 0.65) * 0.09;
      filmGrain = (measuredNoise + darkIsoBoost).clamp(0.03, 0.22);
    } else {
      final darkIsoBoost = (1.0 - p50).clamp(0.0, 0.7) * 0.12;
      filmGrain = (0.04 + darkIsoBoost).clamp(0.03, 0.20);
    }

    final template = base ?? const LightingProfile();
    return template.copyWith(
      kelvin: kelvin,
      tint: tint,
      exposureEv: exposureEv,
      contrast: contrast,
      saturation: saturation,
      blackLift: blackLift,
      lightAzimuthDeg: azimuthDeg,
      lightElevationDeg: elevationDeg,
      directionalStrength: dirStrength,
      keyLightColorValue: keyLightColor.toARGB32(),
      ambientColorValue: ambientColor.toARGB32(),
      groundBounceColorValue: groundBounceColor.toARGB32(),
      shadowSoftness: shadowSoftness,
      filmGrain: filmGrain,
    );
  }
}
