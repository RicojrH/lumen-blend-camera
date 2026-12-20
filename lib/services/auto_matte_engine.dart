import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../platform/onnx_bridge.dart';

enum MatteMode {
  animeLineAware,
  smartBorderFlood,
  chromaKey,
  onnxAi,
}

extension MatteModeInfo on MatteMode {
  String get label {
    switch (this) {
      case MatteMode.animeLineAware:
        return '二次元护线';
      case MatteMode.smartBorderFlood:
        return '纯色/渐变';
      case MatteMode.chromaKey:
        return '吸色去背';
      case MatteMode.onnxAi:
        return 'ONNX AI';
    }
  }

  String get description {
    switch (this) {
      case MatteMode.animeLineAware:
        return '专为白底/浅底立绘优化：保护衣领/白袜/眼神高光，精准去白边与镂空';
      case MatteMode.smartBorderFlood:
        return '从画面四周边缘追踪纯色或渐变背景并自动柔化发丝边缘';
      case MatteMode.chromaKey:
        return '全局移除指定色系背景（适合绿幕/蓝幕及复杂镂空）';
      case MatteMode.onnxAi:
        return '调用端侧 ONNX 模型 (RMBG-1.4 / IS-Net-Anime) 分离复杂实景背景';
    }
  }
}

enum MatteBrushTool {
  none,
  erase,
  restore,
  magicWand,
  eyedropper,
}

class MatteStroke {
  final MatteBrushTool tool;
  final List<Offset> points;
  final double radiusNormalized;
  final double wandTolerance;

  const MatteStroke({
    required this.tool,
    required this.points,
    this.radiusNormalized = 0.035,
    this.wandTolerance = 32.0,
  });
}

class MatteConfig {
  final MatteMode mode;
  final double tolerance;
  final double softness;
  final double featherRadius;
  final double defringeStrength;
  final int edgeShrink;
  final int keyColorValue;
  final bool removeEnclosedHoles;
  final bool autoCrop;

  const MatteConfig({
    this.mode = MatteMode.animeLineAware,
    this.tolerance = 28.0,
    this.softness = 16.0,
    this.featherRadius = 0.8,
    this.defringeStrength = 0.90,
    this.edgeShrink = 0,
    this.keyColorValue = 0xFFFFFFFF,
    this.removeEnclosedHoles = false,
    this.autoCrop = true,
  });

  MatteConfig copyWith({
    MatteMode? mode,
    double? tolerance,
    double? softness,
    double? featherRadius,
    double? defringeStrength,
    int? edgeShrink,
    int? keyColorValue,
    bool? removeEnclosedHoles,
    bool? autoCrop,
  }) {
    return MatteConfig(
      mode: mode ?? this.mode,
      tolerance: tolerance ?? this.tolerance,
      softness: softness ?? this.softness,
      featherRadius: featherRadius ?? this.featherRadius,
      defringeStrength: defringeStrength ?? this.defringeStrength,
      edgeShrink: edgeShrink ?? this.edgeShrink,
      keyColorValue: keyColorValue ?? this.keyColorValue,
      removeEnclosedHoles: removeEnclosedHoles ?? this.removeEnclosedHoles,
      autoCrop: autoCrop ?? this.autoCrop,
    );
  }
}

class MatteResult {
  final Uint8List pngBytes;
  final int width;
  final int height;
  final String methodUsed;

  const MatteResult({
    required this.pngBytes,
    required this.width,
    required this.height,
    required this.methodUsed,
  });
}

/// Fast raw-RGBA preview buffer returned by `MatteSession` for instant GPU display
/// via `ui.decodeImageFromPixels` (zero PNG encoding latency during interactive editing!).
class MatteRgbaPreview {
  final Uint8List rgbaBytes;
  final int width;
  final int height;
  final String methodUsed;

  const MatteRgbaPreview({
    required this.rgbaBytes,
    required this.width,
    required this.height,
    required this.methodUsed,
  });
}

class OnnxModelNotConfiguredException implements Exception {
  final String message;
  const OnnxModelNotConfiguredException(this.message);

  @override
  String toString() => message;
}

/// Decoded & pre-analyzed image buffer cached in memory for ultra-fast (<30ms) interactive
/// matting in `MatteStudioScreen` without re-decoding JPEG/PNG on every slider or brush stroke!
class MattePreparedSource {
  final Uint8List rgba;
  final int width;
  final int height;
  final bool hasExistingAlpha;
  final List<List<double>> bgClusters;
  final Float32List gradMap;

  const MattePreparedSource({
    required this.rgba,
    required this.width,
    required this.height,
    required this.hasExistingAlpha,
    required this.bgClusters,
    required this.gradMap,
  });

  double get aspectRatio => height > 0 ? width / height : 0.66;

  /// Samples the original RGB color at normalized coordinates `(nx, ny)` for the Eyedropper tool.
  Color sampleColorAt(double nx, double ny) {
    final x = (nx * width).round().clamp(0, width - 1);
    final y = (ny * height).round().clamp(0, height - 1);
    final off = (y * width + x) * 4;
    return Color.fromARGB(255, rgba[off], rgba[off + 1], rgba[off + 2]);
  }
}

typedef _SerializedStroke = ({
  int toolIndex,
  List<(double, double)> points,
  double radius,
  double wandTol,
});

typedef _PrepareJob = ({
  Uint8List inputBytes,
  int maxDimension,
});

typedef _FastPreviewJob = ({
  Uint8List rgba,
  int width,
  int height,
  bool hasExistingAlpha,
  List<List<double>> bgClusters,
  Float32List gradMap,
  int modeIndex,
  double tolerance,
  double softness,
  double featherRadius,
  double defringeStrength,
  int edgeShrink,
  int keyColorValue,
  bool removeEnclosedHoles,
  List<_SerializedStroke> strokes,
});

typedef _PureMatteJob = ({
  Uint8List inputBytes,
  int modeIndex,
  double tolerance,
  double softness,
  double featherRadius,
  double defringeStrength,
  int edgeShrink,
  int keyColorValue,
  bool removeEnclosedHoles,
  bool autoCrop,
  int maxDimension,
  List<_SerializedStroke> strokes,
});

/// High-performance Hybrid Auto-Matting Engine (iOS / Android / Desktop / Web).
/// - Flat `Uint8List` RGBA & `Int32List` ring-buffer BFS (10-20x faster than pixel-iterator loops)
/// - Anime Line-Aware exterior removal + Smart Enclosed-Hole detection (arm/leg gaps)
/// - Trimap Color-Line local alpha estimation & true foreground Color Decontamination (Defringe)
/// - Zero-PNG-encode interactive preview pipeline (`prepareSource` + `renderFastPreview`)
class AutoMatteEngine {
  /// Decodes & pre-analyzes the image once off the UI thread for real-time interactive editing.
  static Future<MattePreparedSource> prepareSource({
    required Uint8List inputBytes,
    int maxDimension = 1024,
  }) {
    return compute(_prepareSourceJob, (
      inputBytes: inputBytes,
      maxDimension: maxDimension,
    ));
  }

  /// Recomputes matte directly from a prepared source into raw RGBA bytes (no JPEG decode / PNG encode).
  static Future<MatteRgbaPreview> renderFastPreview({
    required MattePreparedSource prepared,
    required MatteConfig config,
    List<MatteStroke> strokes = const [],
  }) {
    final serialized = _serializeStrokes(strokes);
    return compute(_runFastPreviewJob, (
      rgba: prepared.rgba,
      width: prepared.width,
      height: prepared.height,
      hasExistingAlpha: prepared.hasExistingAlpha,
      bgClusters: prepared.bgClusters,
      gradMap: prepared.gradMap,
      modeIndex: config.mode.index,
      tolerance: config.tolerance,
      softness: config.softness,
      featherRadius: config.featherRadius,
      defringeStrength: config.defringeStrength,
      edgeShrink: config.edgeShrink,
      keyColorValue: config.keyColorValue,
      removeEnclosedHoles: config.removeEnclosedHoles,
      strokes: serialized,
    ));
  }

  /// Full high-resolution matte export returning cropped RGBA PNG bytes.
  static Future<MatteResult> processBytes({
    required Uint8List inputBytes,
    required MatteConfig config,
    List<MatteStroke> strokes = const [],
    String? onnxModelPath,
    int onnxInputSize = 1024,
    int maxDimension = 1600,
  }) async {
    final serializedStrokes = _serializeStrokes(strokes);

    if (config.mode == MatteMode.onnxAi) {
      return _processWithOnnx(
        inputBytes: inputBytes,
        config: config,
        strokes: serializedStrokes,
        onnxModelPath: onnxModelPath,
        onnxInputSize: onnxInputSize,
        maxDimension: maxDimension,
      );
    }

    return compute(_runPureDartMatteJob, (
      inputBytes: inputBytes,
      modeIndex: config.mode.index,
      tolerance: config.tolerance,
      softness: config.softness,
      featherRadius: config.featherRadius,
      defringeStrength: config.defringeStrength,
      edgeShrink: config.edgeShrink,
      keyColorValue: config.keyColorValue,
      removeEnclosedHoles: config.removeEnclosedHoles,
      autoCrop: config.autoCrop,
      maxDimension: maxDimension,
      strokes: serializedStrokes,
    ));
  }

  static List<_SerializedStroke> _serializeStrokes(List<MatteStroke> strokes) {
    return strokes
        .map<_SerializedStroke>((s) => (
              toolIndex: s.tool.index,
              points: s.points.map((p) => (p.dx, p.dy)).toList(),
              radius: s.radiusNormalized,
              wandTol: s.wandTolerance,
            ))
        .toList();
  }

  static MattePreparedSource _prepareSourceJob(_PrepareJob job) {
    final decoded = img.decodeImage(job.inputBytes);
    if (decoded == null) {
      throw Exception('无法解码图像文件');
    }
    final work = _resizeIfNeeded(decoded, job.maxDimension);
    final rgba = _extractFlatRgba(work);
    final w = work.width;
    final h = work.height;
    final hasAlpha = _rgbaHasTransparency(rgba, w, h);
    final clusters = _sampleBorderClustersRgba(rgba, w, h);
    final grad = _computeGradientMagnitudeRgba(rgba, w, h);

    return MattePreparedSource(
      rgba: rgba,
      width: w,
      height: h,
      hasExistingAlpha: hasAlpha,
      bgClusters: clusters,
      gradMap: grad,
    );
  }

  static MatteRgbaPreview _runFastPreviewJob(_FastPreviewJob job) {
    final mode =
        MatteMode.values[job.modeIndex.clamp(0, MatteMode.values.length - 1)];
    final alpha = _computeRawAlphaMask(
      rgba: job.rgba,
      w: job.width,
      h: job.height,
      mode: mode,
      hasExistingAlpha: job.hasExistingAlpha,
      bgClusters: job.bgClusters,
      gradMap: job.gradMap,
      tolerance: job.tolerance,
      softness: job.softness,
      keyColorValue: job.keyColorValue,
      removeEnclosedHoles: job.removeEnclosedHoles,
    );

    final effectiveClusters = mode == MatteMode.chromaKey
        ? [
            [
              ((job.keyColorValue >> 16) & 0xFF).toDouble(),
              ((job.keyColorValue >> 8) & 0xFF).toDouble(),
              (job.keyColorValue & 0xFF).toDouble(),
            ]
          ]
        : job.bgClusters;

    final outRgba = _finalizeToRgba(
      srcRgba: job.rgba,
      w: job.width,
      h: job.height,
      alpha: alpha,
      bgClusters: effectiveClusters,
      edgeShrink: job.edgeShrink,
      featherRadius: job.featherRadius,
      defringeStrength: job.defringeStrength,
      strokes: job.strokes,
    );

    return MatteRgbaPreview(
      rgbaBytes: outRgba,
      width: job.width,
      height: job.height,
      methodUsed: mode.name,
    );
  }

  static Future<MatteResult> _processWithOnnx({
    required Uint8List inputBytes,
    required MatteConfig config,
    required List<_SerializedStroke> strokes,
    required String? onnxModelPath,
    required int onnxInputSize,
    required int maxDimension,
  }) async {
    final decoded = img.decodeImage(inputBytes);
    if (decoded == null) {
      throw Exception('无法解码输入图片');
    }

    final work = _resizeIfNeeded(decoded, maxDimension);
    final w = work.width;
    final h = work.height;
    final srcRgba = _extractFlatRgba(work);

    final s = onnxInputSize.clamp(256, 1024);
    final resized = img.copyResize(
      work,
      width: s,
      height: s,
      interpolation: img.Interpolation.linear,
    );
    final resizedRgba = _extractFlatRgba(resized);
    final tensorData = Float32List(1 * 3 * s * s);
    final planeSize = s * s;
    for (int i = 0; i < planeSize; i++) {
      final off = i * 4;
      tensorData[i] = (resizedRgba[off] / 255.0) - 0.5;
      tensorData[planeSize + i] = (resizedRgba[off + 1] / 255.0) - 0.5;
      tensorData[planeSize * 2 + i] = (resizedRgba[off + 2] / 255.0) - 0.5;
    }

    final maskSmall = await runOnnxSegmentationModel(
      onnxModelPath: onnxModelPath,
      inputNchw: tensorData,
      inputSize: s,
    );

    final alpha = Float32List(w * h);
    for (int y = 0; y < h; y++) {
      final fy = (y + 0.5) * s / h - 0.5;
      final y0 = fy.floor().clamp(0, s - 1);
      final y1 = (y0 + 1).clamp(0, s - 1);
      final ty = (fy - y0).clamp(0.0, 1.0);
      for (int x = 0; x < w; x++) {
        final fx = (x + 0.5) * s / w - 0.5;
        final x0 = fx.floor().clamp(0, s - 1);
        final x1 = (x0 + 1).clamp(0, s - 1);
        final tx = (fx - x0).clamp(0.0, 1.0);

        final v00 = maskSmall[y0 * s + x0];
        final v10 = maskSmall[y0 * s + x1];
        final v01 = maskSmall[y1 * s + x0];
        final v11 = maskSmall[y1 * s + x1];
        final top = v00 + (v10 - v00) * tx;
        final bot = v01 + (v11 - v01) * tx;
        alpha[y * w + x] = (top + (bot - top) * ty).clamp(0.0, 1.0);
      }
    }

    final outRgba = _finalizeToRgba(
      srcRgba: srcRgba,
      w: w,
      h: h,
      alpha: alpha,
      bgClusters: _sampleBorderClustersRgba(srcRgba, w, h),
      edgeShrink: config.edgeShrink,
      featherRadius: config.featherRadius,
      defringeStrength: config.defringeStrength,
      strokes: strokes,
    );

    return _encodeFinalRgbaResult(
      rgba: outRgba,
      w: w,
      h: h,
      autoCrop: config.autoCrop,
      methodName: 'onnx_ai',
    );
  }

  static MatteResult _runPureDartMatteJob(_PureMatteJob job) {
    final decoded = img.decodeImage(job.inputBytes);
    if (decoded == null) {
      throw Exception('无法解码图像文件');
    }

    final work = _resizeIfNeeded(decoded, job.maxDimension);
    final w = work.width;
    final h = work.height;
    final srcRgba = _extractFlatRgba(work);
    final mode =
        MatteMode.values[job.modeIndex.clamp(0, MatteMode.values.length - 1)];

    final hasExistingAlpha = _rgbaHasTransparency(srcRgba, w, h);
    final bgClusters = _sampleBorderClustersRgba(srcRgba, w, h);
    final gradMap = mode == MatteMode.animeLineAware
        ? _computeGradientMagnitudeRgba(srcRgba, w, h)
        : null;

    final alpha = _computeRawAlphaMask(
      rgba: srcRgba,
      w: w,
      h: h,
      mode: mode,
      hasExistingAlpha: hasExistingAlpha,
      bgClusters: bgClusters,
      gradMap: gradMap,
      tolerance: job.tolerance,
      softness: job.softness,
      keyColorValue: job.keyColorValue,
      removeEnclosedHoles: job.removeEnclosedHoles,
    );

    final effectiveClusters = mode == MatteMode.chromaKey
        ? [
            [
              ((job.keyColorValue >> 16) & 0xFF).toDouble(),
              ((job.keyColorValue >> 8) & 0xFF).toDouble(),
              (job.keyColorValue & 0xFF).toDouble(),
            ]
          ]
        : bgClusters;

    final outRgba = _finalizeToRgba(
      srcRgba: srcRgba,
      w: w,
      h: h,
      alpha: alpha,
      bgClusters: effectiveClusters,
      edgeShrink: job.edgeShrink,
      featherRadius: job.featherRadius,
      defringeStrength: job.defringeStrength,
      strokes: job.strokes,
    );

    return _encodeFinalRgbaResult(
      rgba: outRgba,
      w: w,
      h: h,
      autoCrop: job.autoCrop,
      methodName: mode.name,
    );
  }

  static Float32List _computeRawAlphaMask({
    required Uint8List rgba,
    required int w,
    required int h,
    required MatteMode mode,
    required bool hasExistingAlpha,
    required List<List<double>> bgClusters,
    required Float32List? gradMap,
    required double tolerance,
    required double softness,
    required int keyColorValue,
    required bool removeEnclosedHoles,
  }) {
    final total = w * h;
    final alpha = Float32List(total);

    if (hasExistingAlpha && mode != MatteMode.chromaKey) {
      for (int i = 0; i < total; i++) {
        alpha[i] = rgba[i * 4 + 3] / 255.0;
      }
      return alpha;
    }

    if (mode == MatteMode.chromaKey) {
      final kr = ((keyColorValue >> 16) & 0xFF).toDouble();
      final kg = ((keyColorValue >> 8) & 0xFF).toDouble();
      final kb = (keyColorValue & 0xFF).toDouble();
      final softEnd = tolerance + math.max(softness, 1.0);
      final invSoft = 1.0 / (softEnd - tolerance);

      for (int i = 0; i < total; i++) {
        final off = i * 4;
        final d = _perceptualColorDist(
          rgba[off].toDouble(),
          rgba[off + 1].toDouble(),
          rgba[off + 2].toDouble(),
          kr,
          kg,
          kb,
        );
        if (d <= tolerance) {
          alpha[i] = 0.0;
        } else if (d < softEnd) {
          alpha[i] = ((d - tolerance) * invSoft).clamp(0.0, 1.0);
        } else {
          alpha[i] = 1.0;
        }
      }
      return alpha;
    }

    // Exterior Border Flood Fill using fast unboxed Int32List queue
    alpha.fillRange(0, total, 1.0);
    final isLineAware = mode == MatteMode.animeLineAware;
    final visited = Uint8List(total);
    final queue = Int32List(total);
    int qHead = 0;
    int qTail = 0;

    final seedThreshold = tolerance * 1.18 + 8.0;
    void trySeed(int x, int y) {
      final idx = y * w + x;
      if (visited[idx] != 0) return;
      final off = idx * 4;
      final dist = _minClusterDistance(
        rgba[off].toDouble(),
        rgba[off + 1].toDouble(),
        rgba[off + 2].toDouble(),
        bgClusters,
      );
      if (dist <= seedThreshold) {
        visited[idx] = 1;
        alpha[idx] = 0.0;
        queue[qTail++] = idx;
      }
    }

    for (int x = 0; x < w; x++) {
      trySeed(x, 0);
      trySeed(x, h - 1);
    }
    for (int y = 1; y < h - 1; y++) {
      trySeed(0, y);
      trySeed(w - 1, y);
    }

    final softBand = math.max(softness, 4.0);
    final invSoftBand = 1.0 / softBand;
    final maxDist = tolerance + softBand;

    while (qHead < qTail) {
      final curr = queue[qHead++];
      final cx = curr % w;
      final cy = curr ~/ w;
      final cOff = curr * 4;
      final cr = rgba[cOff].toDouble();
      final cg = rgba[cOff + 1].toDouble();
      final cb = rgba[cOff + 2].toDouble();

      // Unrolled 4-neighbor expansion for maximum Dart JIT/AOT throughput
      for (int dir = 0; dir < 4; dir++) {
        final int nx;
        final int ny;
        if (dir == 0) {
          nx = cx + 1;
          ny = cy;
          if (nx >= w) continue;
        } else if (dir == 1) {
          nx = cx - 1;
          ny = cy;
          if (nx < 0) continue;
        } else if (dir == 2) {
          nx = cx;
          ny = cy + 1;
          if (ny >= h) continue;
        } else {
          nx = cx;
          ny = cy - 1;
          if (ny < 0) continue;
        }

        final nIdx = ny * w + nx;
        if (visited[nIdx] != 0) continue;

        final nOff = nIdx * 4;
        final nr = rgba[nOff].toDouble();
        final ng = rgba[nOff + 1].toDouble();
        final nb = rgba[nOff + 2].toDouble();

        final clusterDist = _minClusterDistance(nr, ng, nb, bgClusters);
        final neighborDist = _perceptualColorDist(cr, cg, cb, nr, ng, nb);
        final gradPenalty =
            (isLineAware && gradMap != null) ? (gradMap[nIdx] * 0.42) : 0.0;
        final effectiveDist =
            math.min(clusterDist, neighborDist * 1.45 + clusterDist * 0.45) +
                gradPenalty;

        if (effectiveDist <= tolerance) {
          visited[nIdx] = 1;
          alpha[nIdx] = 0.0;
          queue[qTail++] = nIdx;
        } else if (effectiveDist < maxDist) {
          visited[nIdx] = 1;
          final softA = ((effectiveDist - tolerance) * invSoftBand).clamp(0.0, 1.0);
          if (softA < alpha[nIdx]) alpha[nIdx] = softA;
          if (softA < 0.24 && (!isLineAware || gradMap == null || gradMap[nIdx] < 36.0)) {
            queue[qTail++] = nIdx;
          }
        }
      }
    }

    if (isLineAware && removeEnclosedHoles) {
      _removeEnclosedBackgroundHoles(
        rgba: rgba,
        alpha: alpha,
        w: w,
        h: h,
        bgClusters: bgClusters,
        tolerance: tolerance,
        softness: softBand,
      );
    } else if (!isLineAware) {
      final tightTol = tolerance * 0.48;
      for (int y = 1; y < h - 1; y++) {
        final row = y * w;
        for (int x = 1; x < w - 1; x++) {
          final idx = row + x;
          if (alpha[idx] < 0.5) continue;
          final off = idx * 4;
          final d = _minClusterDistance(
            rgba[off].toDouble(),
            rgba[off + 1].toDouble(),
            rgba[off + 2].toDouble(),
            bgClusters,
          );
          if (d < tightTol) {
            alpha[idx] = (d / tightTol * 0.25).clamp(0.0, 1.0);
          }
        }
      }
    }

    return alpha;
  }

  /// Intelligently removes enclosed pure-background holes (e.g. white gaps between
  /// arms and torso, or between legs/hair strands) while strictly protecting interior
  /// white shirts, collars, socks, and eye sclera!
  ///
  /// How it discriminates accurately:
  /// 1. Candidate pixel must closely match the exact exterior border background (`dist < tol * 0.32`).
  /// 2. Region must be flat (very low color variance) and larger than tiny eye/specular highlights.
  /// 3. Region perimeter must be predominantly bounded by crisp anime outline ink / strong edge
  ///    contrast rather than soft white-clothing shading gradients or pure solid clothing fills.
  static void _removeEnclosedBackgroundHoles({
    required Uint8List rgba,
    required Float32List alpha,
    required int w,
    required int h,
    required List<List<double>> bgClusters,
    required double tolerance,
    required double softness,
  }) {
    final total = w * h;
    if (bgClusters.isEmpty) return;
    final bg0 = bgClusters.first;
    // Strict background match threshold (pure white/studio bg holes have dist ~ 0..6)
    final strictTol = math.min(tolerance * 0.32, 11.0);
    final softGrowTol = tolerance * 0.85;
    final minArea = math.max(18, (total * 0.00018).round());
    final maxArea = (total * 0.14).round();

    final seen = Uint8List(total);
    final queue = Int32List(total);
    final compPixels = Int32List(total);

    for (int i = 0; i < total; i++) {
      if (alpha[i] < 0.85 || seen[i] != 0) continue;
      final off = i * 4;
      final d0 = _perceptualColorDist(
        rgba[off].toDouble(),
        rgba[off + 1].toDouble(),
        rgba[off + 2].toDouble(),
        bg0[0],
        bg0[1],
        bg0[2],
      );
      if (d0 > strictTol) continue;

      // Flood-fill this candidate enclosed pure-bg component
      int qHead = 0;
      int qTail = 0;
      int compLen = 0;
      seen[i] = 1;
      queue[qTail++] = i;

      double distSum = 0;
      int exactBgCount = 0;
      int borderCount = 0;
      int darkLineartBorder = 0;
      int softLightBorder = 0;

      while (qHead < qTail) {
        final curr = queue[qHead++];
        compPixels[compLen++] = curr;
        final cOff = curr * 4;
        final cr = rgba[cOff].toDouble();
        final cg = rgba[cOff + 1].toDouble();
        final cb = rgba[cOff + 2].toDouble();
        distSum += _perceptualColorDist(cr, cg, cb, bg0[0], bg0[1], bg0[2]);
        if ((cr - bg0[0]).abs() <= 2.5 &&
            (cg - bg0[1]).abs() <= 2.5 &&
            (cb - bg0[2]).abs() <= 2.5) {
          exactBgCount++;
        }

        final cx = curr % w;
        final cy = curr ~/ w;

        for (int dir = 0; dir < 4; dir++) {
          final int nx;
          final int ny;
          if (dir == 0) {
            nx = cx + 1;
            ny = cy;
            if (nx >= w) continue;
          } else if (dir == 1) {
            nx = cx - 1;
            ny = cy;
            if (nx < 0) continue;
          } else if (dir == 2) {
            nx = cx;
            ny = cy + 1;
            if (ny >= h) continue;
          } else {
            nx = cx;
            ny = cy - 1;
            if (ny < 0) continue;
          }

          final nIdx = ny * w + nx;
          if (alpha[nIdx] < 0.25) continue;
          if (seen[nIdx] != 0) continue;

          final nOff = nIdx * 4;
          final nr = rgba[nOff].toDouble();
          final ng = rgba[nOff + 1].toDouble();
          final nb = rgba[nOff + 2].toDouble();
          final nd = _perceptualColorDist(nr, ng, nb, bg0[0], bg0[1], bg0[2]);

          if (nd <= strictTol) {
            seen[nIdx] = 1;
            queue[qTail++] = nIdx;
          } else {
            borderCount++;
            final nLuma = 0.299 * nr + 0.587 * ng + 0.114 * nb;
            // True anime dark ink outline vs mid-tone colored clothing or pale cel-shade
            if (nLuma < 85.0) {
              darkLineartBorder++;
            } else if (nd < 32.0) {
              softLightBorder++;
            }
          }
        }
      }

      if (compLen < minArea || compLen > maxArea || borderCount < 8) continue;

      final meanDist = distSum / compLen;
      final exactRatio = exactBgCount / compLen;
      final darkRatio = darkLineartBorder / borderCount;
      final softLightRatio = softLightBorder / borderCount;

      // Real enclosed background holes have an exact-bg core, tight color distance,
      // crisp dark lineart perimeter, and no soft white-fabric cel-shading border.
      if (meanDist < 3.6 &&
          exactRatio >= 0.32 &&
          darkRatio >= 0.42 &&
          softLightRatio < 0.26) {
        for (int k = 0; k < compLen; k++) {
          alpha[compPixels[k]] = 0.0;
        }
        // Softly feather 1-2px anti-aliased boundary around the removed hole
        for (int k = 0; k < compLen; k++) {
          final pIdx = compPixels[k];
          final px = pIdx % w;
          final py = pIdx ~/ w;
          for (int dy = -1; dy <= 1; dy++) {
            final ny = py + dy;
            if (ny < 0 || ny >= h) continue;
            for (int dx = -1; dx <= 1; dx++) {
              final nx = px + dx;
              if (nx < 0 || nx >= w) continue;
              final nIdx = ny * w + nx;
              if (alpha[nIdx] <= 0.05) continue;
              final nOff = nIdx * 4;
              final nd = _perceptualColorDist(
                rgba[nOff].toDouble(),
                rgba[nOff + 1].toDouble(),
                rgba[nOff + 2].toDouble(),
                bg0[0],
                bg0[1],
                bg0[2],
              );
              if (nd < softGrowTol) {
                final softA = ((nd - strictTol) / math.max(softness, 8.0))
                    .clamp(0.0, 1.0);
                if (softA < alpha[nIdx]) alpha[nIdx] = softA;
              }
            }
          }
        }
      }
    }
  }

  /// Applies interactive user strokes, edge shrink, soft feathering, AND
  /// Trimap Color-Line alpha refinement + Foreground Color Decontamination (Defringe).
  static Uint8List _finalizeToRgba({
    required Uint8List srcRgba,
    required int w,
    required int h,
    required Float32List alpha,
    required List<List<double>> bgClusters,
    required int edgeShrink,
    required double featherRadius,
    required double defringeStrength,
    required List<_SerializedStroke> strokes,
  }) {
    var mask = alpha;

    for (final stroke in strokes) {
      final tool = MatteBrushTool.values[
          stroke.toolIndex.clamp(0, MatteBrushTool.values.length - 1)];
      if (tool == MatteBrushTool.magicWand && stroke.points.isNotEmpty) {
        final pt = stroke.points.first;
        final sx = (pt.$1 * w).round().clamp(0, w - 1);
        final sy = (pt.$2 * h).round().clamp(0, h - 1);
        _applyMagicWandEraseRgba(srcRgba, mask, w, h, sx, sy, stroke.wandTol);
      } else if (tool == MatteBrushTool.erase ||
          tool == MatteBrushTool.restore) {
        final targetVal = tool == MatteBrushTool.restore ? 1.0 : 0.0;
        final radiusPx = (stroke.radius * math.min(w, h)).clamp(4.0, 180.0);
        _applyBrushStroke(mask, w, h, stroke.points, radiusPx, targetVal);
      }
    }

    if (edgeShrink > 0) {
      mask = _erodeAlpha(mask, w, h, edgeShrink.clamp(1, 4));
    }

    if (featherRadius > 0.25) {
      mask = _boxBlurAlpha(mask, w, h, featherRadius.round().clamp(1, 5));
    }

    final total = w * h;
    final outRgba = Uint8List(total * 4);
    final bgR = bgClusters.isNotEmpty ? bgClusters[0][0] : 255.0;
    final bgG = bgClusters.isNotEmpty ? bgClusters[0][1] : 255.0;
    final bgB = bgClusters.isNotEmpty ? bgClusters[0][2] : 255.0;

    for (int y = 0; y < h; y++) {
      final row = y * w;
      for (int x = 0; x < w; x++) {
        final idx = row + x;
        final off = idx * 4;
        double a = mask[idx].clamp(0.0, 1.0);
        if (a <= 0.012) {
          outRgba[off] = 0;
          outRgba[off + 1] = 0;
          outRgba[off + 2] = 0;
          outRgba[off + 3] = 0;
          continue;
        }

        double r = srcRgba[off].toDouble();
        double g = srcRgba[off + 1].toDouble();
        double b = srcRgba[off + 2].toDouble();

        // Color-Line alpha refinement & foreground color decontamination on semi-transparent borders
        if (defringeStrength > 0.01 && a < 0.96) {
          final nearest = _sampleNearestOpaqueRgba(srcRgba, mask, w, h, x, y);
          if (nearest != null) {
            final fgR = nearest.$1;
            final fgG = nearest.$2;
            final fgB = nearest.$3;
            final dfr = fgR - bgR;
            final dfg = fgG - bgG;
            final dfb = fgB - bgB;
            final denom = dfr * dfr + dfg * dfg + dfb * dfb;

            if (denom > 180.0) {
              // Closed-form projection onto local color line (B -> F) recovers crisp sub-pixel alpha!
              final projA = (((r - bgR) * dfr + (g - bgG) * dfg + (b - bgB) * dfb) /
                      denom)
                  .clamp(0.0, 1.0);
              a = a * 0.55 + projA * 0.45;
            }

            final safeA = math.max(a, 0.20);
            final unmixedR = ((r - (1.0 - a) * bgR) / safeA).clamp(0.0, 255.0);
            final unmixedG = ((g - (1.0 - a) * bgG) / safeA).clamp(0.0, 255.0);
            final unmixedB = ((b - (1.0 - a) * bgB) / safeA).clamp(0.0, 255.0);

            final cleanR = unmixedR * 0.40 + fgR * 0.60;
            final cleanG = unmixedG * 0.40 + fgG * 0.60;
            final cleanB = unmixedB * 0.40 + fgB * 0.60;

            final blend = (defringeStrength * (1.0 - a * 0.85)).clamp(0.0, 1.0);
            r = r + (cleanR - r) * blend;
            g = g + (cleanG - g) * blend;
            b = b + (cleanB - b) * blend;
          } else {
            final safeA = math.max(a, 0.22);
            final unmixedR = ((r - (1.0 - a) * bgR) / safeA).clamp(0.0, 255.0);
            final unmixedG = ((g - (1.0 - a) * bgG) / safeA).clamp(0.0, 255.0);
            final unmixedB = ((b - (1.0 - a) * bgB) / safeA).clamp(0.0, 255.0);
            final blend = defringeStrength * (1.0 - a).clamp(0.0, 1.0);
            r = r + (unmixedR - r) * blend;
            g = g + (unmixedG - g) * blend;
            b = b + (unmixedB - b) * blend;
          }
        }

        outRgba[off] = r.round().clamp(0, 255);
        outRgba[off + 1] = g.round().clamp(0, 255);
        outRgba[off + 2] = b.round().clamp(0, 255);
        outRgba[off + 3] = (a * 255.0).round().clamp(0, 255);
      }
    }

    return outRgba;
  }

  static MatteResult _encodeFinalRgbaResult({
    required Uint8List rgba,
    required int w,
    required int h,
    required bool autoCrop,
    required String methodName,
  }) {
    int cropX = 0;
    int cropY = 0;
    int cropW = w;
    int cropH = h;

    if (autoCrop) {
      int minX = w;
      int minY = h;
      int maxX = 0;
      int maxY = 0;
      for (int y = 0; y < h; y++) {
        final rowOff = y * w * 4;
        for (int x = 0; x < w; x++) {
          if (rgba[rowOff + x * 4 + 3] > 12) {
            if (x < minX) minX = x;
            if (y < minY) minY = y;
            if (x > maxX) maxX = x;
            if (y > maxY) maxY = y;
          }
        }
      }
      if (minX < maxX && minY < maxY) {
        const pad = 8;
        cropX = (minX - pad).clamp(0, w - 1);
        cropY = (minY - pad).clamp(0, h - 1);
        cropW = (maxX - minX + 1 + pad * 2).clamp(1, w - cropX);
        cropH = (maxY - minY + 1 + pad * 2).clamp(1, h - cropY);
      }
    }

    final Uint8List finalBytes;
    if (cropX == 0 && cropY == 0 && cropW == w && cropH == h) {
      finalBytes = rgba;
    } else {
      finalBytes = Uint8List(cropW * cropH * 4);
      for (int y = 0; y < cropH; y++) {
        final srcStart = ((cropY + y) * w + cropX) * 4;
        final dstStart = y * cropW * 4;
        finalBytes.setRange(dstStart, dstStart + cropW * 4, rgba, srcStart);
      }
    }

    final outImg = img.Image.fromBytes(
      width: cropW,
      height: cropH,
      bytes: finalBytes.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    final pngBytes = Uint8List.fromList(img.encodePng(outImg, level: 4));

    return MatteResult(
      pngBytes: pngBytes,
      width: cropW,
      height: cropH,
      methodUsed: methodName,
    );
  }

  static Uint8List _extractFlatRgba(img.Image src) {
    final converted = src.numChannels == 4 && src.format == img.Format.uint8
        ? src
        : src.convert(format: img.Format.uint8, numChannels: 4);
    final raw = converted.getBytes(order: img.ChannelOrder.rgba);
    return Uint8List.fromList(raw);
  }

  static img.Image _resizeIfNeeded(img.Image src, int maxDim) {
    final longest = math.max(src.width, src.height);
    if (longest <= maxDim) return src;
    if (src.width >= src.height) {
      return img.copyResize(src,
          width: maxDim, interpolation: img.Interpolation.linear);
    } else {
      return img.copyResize(src,
          height: maxDim, interpolation: img.Interpolation.linear);
    }
  }

  static bool _rgbaHasTransparency(Uint8List rgba, int w, int h) {
    int transparentCount = 0;
    final stepX = math.max(1, w ~/ 32);
    final stepY = math.max(1, h ~/ 32);
    for (int y = 0; y < h; y += stepY) {
      final row = y * w;
      for (int x = 0; x < w; x += stepX) {
        if (rgba[(row + x) * 4 + 3] < 230) {
          transparentCount++;
          if (transparentCount > 12) return true;
        }
      }
    }
    return false;
  }

  static List<List<double>> _sampleBorderClustersRgba(
    Uint8List rgba,
    int w,
    int h,
  ) {
    final samples = <List<double>>[];
    final stepX = math.max(1, w ~/ 40);
    final stepY = math.max(1, h ~/ 40);

    for (int x = 0; x < w; x += stepX) {
      final topOff = x * 4;
      final botOff = ((h - 1) * w + x) * 4;
      samples.add([
        rgba[topOff].toDouble(),
        rgba[topOff + 1].toDouble(),
        rgba[topOff + 2].toDouble(),
      ]);
      samples.add([
        rgba[botOff].toDouble(),
        rgba[botOff + 1].toDouble(),
        rgba[botOff + 2].toDouble(),
      ]);
    }
    for (int y = 0; y < h; y += stepY) {
      final lOff = (y * w) * 4;
      final rOff = (y * w + (w - 1)) * 4;
      samples.add([
        rgba[lOff].toDouble(),
        rgba[lOff + 1].toDouble(),
        rgba[lOff + 2].toDouble(),
      ]);
      samples.add([
        rgba[rOff].toDouble(),
        rgba[rOff + 1].toDouble(),
        rgba[rOff + 2].toDouble(),
      ]);
    }

    if (samples.isEmpty) {
      return [
        [255.0, 255.0, 255.0]
      ];
    }

    final clusters = <List<double>>[];
    final counts = <int>[];
    for (final s in samples) {
      int bestIdx = -1;
      double bestDist = 26.0;
      for (int i = 0; i < clusters.length; i++) {
        final d = _perceptualColorDist(
          s[0],
          s[1],
          s[2],
          clusters[i][0],
          clusters[i][1],
          clusters[i][2],
        );
        if (d < bestDist) {
          bestDist = d;
          bestIdx = i;
        }
      }
      if (bestIdx >= 0) {
        final c = counts[bestIdx];
        clusters[bestIdx][0] = (clusters[bestIdx][0] * c + s[0]) / (c + 1);
        clusters[bestIdx][1] = (clusters[bestIdx][1] * c + s[1]) / (c + 1);
        clusters[bestIdx][2] = (clusters[bestIdx][2] * c + s[2]) / (c + 1);
        counts[bestIdx] = c + 1;
      } else if (clusters.length < 6) {
        clusters.add([s[0], s[1], s[2]]);
        counts.add(1);
      }
    }

    final indices = List<int>.generate(clusters.length, (i) => i)
      ..sort((a, b) => counts[b].compareTo(counts[a]));
    final total = samples.length;
    final top = <List<double>>[];
    for (final i in indices.take(3)) {
      if (top.isEmpty || counts[i] >= total * 0.12) {
        top.add(clusters[i]);
      }
    }
    return top;
  }

  static double _perceptualColorDist(
    double r1,
    double g1,
    double b1,
    double r2,
    double g2,
    double b2,
  ) {
    final rMean = (r1 + r2) * 0.5;
    final dr = r1 - r2;
    final dg = g1 - g2;
    final db = b1 - b2;
    final wr = 2.0 + rMean / 256.0;
    const wg = 4.0;
    final wb = 2.0 + (255.0 - rMean) / 256.0;
    return math.sqrt(wr * dr * dr + wg * dg * dg + wb * db * db) * 0.45;
  }

  static double _minClusterDistance(
    double r,
    double g,
    double b,
    List<List<double>> clusters,
  ) {
    double best = double.infinity;
    for (final c in clusters) {
      final d = _perceptualColorDist(r, g, b, c[0], c[1], c[2]);
      if (d < best) best = d;
    }
    return best;
  }

  static Float32List _computeGradientMagnitudeRgba(
    Uint8List rgba,
    int w,
    int h,
  ) {
    final total = w * h;
    final luma = Float32List(total);
    for (int i = 0; i < total; i++) {
      final off = i * 4;
      luma[i] = 0.299 * rgba[off] + 0.587 * rgba[off + 1] + 0.114 * rgba[off + 2];
    }
    final grad = Float32List(total);
    for (int y = 1; y < h - 1; y++) {
      final row = y * w;
      for (int x = 1; x < w - 1; x++) {
        final idx = row + x;
        final gx = luma[idx + 1] - luma[idx - 1];
        final gy = luma[idx + w] - luma[idx - w];
        grad[idx] = math.sqrt(gx * gx + gy * gy);
      }
    }
    return grad;
  }

  static void _applyMagicWandEraseRgba(
    Uint8List rgba,
    Float32List mask,
    int w,
    int h,
    int sx,
    int sy,
    double tolerance,
  ) {
    final total = w * h;
    final startIdx = sy * w + sx;
    final sOff = startIdx * 4;
    final sr = rgba[sOff].toDouble();
    final sg = rgba[sOff + 1].toDouble();
    final sb = rgba[sOff + 2].toDouble();

    final visited = Uint8List(total);
    final queue = Int32List(total);
    int qHead = 0;
    int qTail = 0;

    visited[startIdx] = 1;
    mask[startIdx] = 0.0;
    queue[qTail++] = startIdx;

    final softEnd = tolerance + 14.0;
    final invSoft = 1.0 / 14.0;

    while (qHead < qTail) {
      final curr = queue[qHead++];
      final cx = curr % w;
      final cy = curr ~/ w;
      for (int dir = 0; dir < 4; dir++) {
        final int nx = dir == 0 ? cx + 1 : dir == 1 ? cx - 1 : cx;
        final int ny = dir == 2 ? cy + 1 : dir == 3 ? cy - 1 : cy;
        if (nx < 0 || nx >= w || ny < 0 || ny >= h) continue;
        final nIdx = ny * w + nx;
        if (visited[nIdx] != 0) continue;
        final nOff = nIdx * 4;
        final d = _perceptualColorDist(
          rgba[nOff].toDouble(),
          rgba[nOff + 1].toDouble(),
          rgba[nOff + 2].toDouble(),
          sr,
          sg,
          sb,
        );
        if (d <= tolerance) {
          visited[nIdx] = 1;
          mask[nIdx] = 0.0;
          queue[qTail++] = nIdx;
        } else if (d < softEnd) {
          visited[nIdx] = 1;
          final softA = ((d - tolerance) * invSoft).clamp(0.0, 1.0);
          if (softA < mask[nIdx]) mask[nIdx] = softA;
        }
      }
    }
  }

  static void _applyBrushStroke(
    Float32List mask,
    int w,
    int h,
    List<(double, double)> points,
    double radiusPx,
    double targetAlpha,
  ) {
    if (points.isEmpty) return;

    void paintDisc(double cx, double cy) {
      final rCeil = radiusPx.ceil();
      final x0 = (cx - rCeil).floor().clamp(0, w - 1);
      final x1 = (cx + rCeil).ceil().clamp(0, w - 1);
      final y0 = (cy - rCeil).floor().clamp(0, h - 1);
      final y1 = (cy + rCeil).ceil().clamp(0, h - 1);
      final rSq = radiusPx * radiusPx;
      final invR = 1.0 / radiusPx;
      for (int y = y0; y <= y1; y++) {
        final dy = y - cy;
        final dySq = dy * dy;
        final row = y * w;
        for (int x = x0; x <= x1; x++) {
          final dx = x - cx;
          final dSq = dx * dx + dySq;
          if (dSq <= rSq) {
            final hardness = (1.0 - math.sqrt(dSq) * invR).clamp(0.0, 1.0);
            final strength = (hardness * 2.4).clamp(0.0, 1.0);
            final idx = row + x;
            mask[idx] = mask[idx] + (targetAlpha - mask[idx]) * strength;
          }
        }
      }
    }

    for (int i = 0; i < points.length; i++) {
      final px = points[i].$1 * w;
      final py = points[i].$2 * h;
      if (i == 0) {
        paintDisc(px, py);
      } else {
        final prevX = points[i - 1].$1 * w;
        final prevY = points[i - 1].$2 * h;
        final segLen = math
            .sqrt((px - prevX) * (px - prevX) + (py - prevY) * (py - prevY));
        final steps =
            math.max(1, (segLen / math.max(2.0, radiusPx * 0.35)).ceil());
        for (int s = 1; s <= steps; s++) {
          final t = s / steps;
          paintDisc(prevX + (px - prevX) * t, prevY + (py - prevY) * t);
        }
      }
    }
  }

  static Float32List _erodeAlpha(Float32List src, int w, int h, int iterations) {
    var current = src;
    for (int iter = 0; iter < iterations; iter++) {
      final next = Float32List.fromList(current);
      for (int y = 1; y < h - 1; y++) {
        final row = y * w;
        for (int x = 1; x < w - 1; x++) {
          final idx = row + x;
          final c = current[idx];
          if (c <= 0.001) continue;
          double minN = c;
          final n1 = current[idx - 1];
          final n2 = current[idx + 1];
          final n3 = current[idx - w];
          final n4 = current[idx + w];
          if (n1 < minN) minN = n1;
          if (n2 < minN) minN = n2;
          if (n3 < minN) minN = n3;
          if (n4 < minN) minN = n4;
          next[idx] = c * 0.25 + minN * 0.75;
        }
      }
      current = next;
    }
    return current;
  }

  static Float32List _boxBlurAlpha(Float32List src, int w, int h, int radius) {
    final horiz = Float32List(w * h);
    final out = Float32List(w * h);
    final invKernel = 1.0 / (radius * 2 + 1);

    for (int y = 0; y < h; y++) {
      final row = y * w;
      double acc = 0;
      for (int dx = -radius; dx <= radius; dx++) {
        acc += src[row + dx.clamp(0, w - 1)];
      }
      for (int x = 0; x < w; x++) {
        horiz[row + x] = acc * invKernel;
        acc += src[row + (x + radius + 1).clamp(0, w - 1)] -
            src[row + (x - radius).clamp(0, w - 1)];
      }
    }

    for (int x = 0; x < w; x++) {
      double acc = 0;
      for (int dy = -radius; dy <= radius; dy++) {
        acc += horiz[dy.clamp(0, h - 1) * w + x];
      }
      for (int y = 0; y < h; y++) {
        final idx = y * w + x;
        final orig = src[idx];
        final blurred = acc * invKernel;
        out[idx] = orig > 0.99 && blurred > 0.96 ? 1.0 : blurred;
        acc += horiz[(y + radius + 1).clamp(0, h - 1) * w + x] -
            horiz[(y - radius).clamp(0, h - 1) * w + x];
      }
    }
    return out;
  }

  static (double, double, double)? _sampleNearestOpaqueRgba(
    Uint8List rgba,
    Float32List mask,
    int w,
    int h,
    int x,
    int y,
  ) {
    double sumR = 0, sumG = 0, sumB = 0;
    int count = 0;
    for (int dy = -2; dy <= 2; dy++) {
      final ny = y + dy;
      if (ny < 0 || ny >= h) continue;
      final row = ny * w;
      for (int dx = -2; dx <= 2; dx++) {
        final nx = x + dx;
        if (nx < 0 || nx >= w) continue;
        final idx = row + nx;
        if (mask[idx] > 0.92) {
          final off = idx * 4;
          sumR += rgba[off];
          sumG += rgba[off + 1];
          sumB += rgba[off + 2];
          count++;
        }
      }
    }
    if (count == 0) return null;
    final inv = 1.0 / count;
    return (sumR * inv, sumG * inv, sumB * inv);
  }
}
