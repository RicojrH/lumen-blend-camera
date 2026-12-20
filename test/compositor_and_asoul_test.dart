import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lumen_blend_camera/models/blend_recipe.dart';
import 'package:lumen_blend_camera/services/auto_matte_engine.dart';
import 'package:lumen_blend_camera/services/compositor_engine.dart';
import 'package:lumen_blend_camera/services/lighting_probe_service.dart';
import 'package:lumen_blend_camera/services/perspective_engine.dart';

void main() {
  group('A-SOUL built-in standee PNG assets', () {
    const standees = [
      'assets/samples/standees/standee_diana.png',
      'assets/samples/standees/standee_bella.png',
      'assets/samples/standees/standee_eileen.png',
      'assets/samples/standees/standee_ava.png',
    ];

    for (final path in standees) {
      test('$path decodes with crisp alpha transparency and opaque core', () {
        final file = File(path);
        expect(file.existsSync(), isTrue, reason: '$path should exist');
        final decoded = img.decodePng(file.readAsBytesSync());
        expect(decoded, isNotNull);
        expect(decoded!.numChannels, equals(4));
        expect(decoded.width, greaterThan(400));
        expect(decoded.height, greaterThan(900));

        // Corners must be transparent
        expect(decoded.getPixel(1, 1).a, equals(0));
        expect(decoded.getPixel(decoded.width - 2, 1).a, equals(0));

        // Center-body slice must contain opaque character pixels
        int opaqueCount = 0;
        final cx = decoded.width ~/ 2;
        final cy = decoded.height ~/ 2;
        for (int y = cy - 40; y <= cy + 40; y += 4) {
          for (int x = cx - 40; x <= cx + 40; x += 4) {
            if (decoded.getPixel(x, y).a > 240) opaqueCount++;
          }
        }
        expect(opaqueCount, greaterThan(50));
      });
    }
  });

  group('Real-scene LightingProbeService & CompositorEngine E2E', () {
    test('probes real sample scenes with physically consistent Kelvin and EV',
        () {
      final cafeBytes =
          File('assets/samples/scenes/scene_cafe_golden.jpg').readAsBytesSync();
      final nightBytes =
          File('assets/samples/scenes/scene_tokyo_night.jpg').readAsBytesSync();
      final parkBytes = File('assets/samples/scenes/scene_park_daylight.jpg')
          .readAsBytesSync();

      final cafeImg = img.decodeImage(cafeBytes)!;
      final nightImg = img.decodeImage(nightBytes)!;
      final parkImg = img.decodeImage(parkBytes)!;

      final cafeLight = LightingProbeService.analyzeImage(cafeImg);
      final nightLight = LightingProbeService.analyzeImage(nightImg);
      final parkLight = LightingProbeService.analyzeImage(parkImg);

      // Golden cafe must be noticeably warmer than Tokyo blue-hour night
      expect(cafeLight.kelvin, lessThan(nightLight.kelvin - 1200));
      // Park daylight must be brighter than Tokyo night
      expect(parkLight.exposureEv, greaterThan(nightLight.exposureEv + 0.25));
    });

    test('renders full composite of Diana in Golden Cafe with DOF & shadows',
        () async {
      final bgBytes =
          File('assets/samples/scenes/scene_cafe_golden.jpg').readAsBytesSync();
      final fgBytes =
          File('assets/samples/standees/standee_diana.png').readAsBytesSync();

      final field = SceneLightField.fromDecodedImage(img.decodeImage(bgBytes)!);
      final lighting = LightingProbeService.analyzeLightField(
        field,
        anchorX: 0.45,
        anchorY: 0.87,
      ).copyWith(dofBlur: 1.2);

      final recipe = BlendRecipe(
        standeeId: 'asoul_diana',
        placement: const PlacementTransform(
          anchorX: 0.45,
          anchorY: 0.87,
          userScale: 1.0,
        ),
        perspective: const PerspectiveState(
          horizonY: 0.44,
          vanishingX: 0.46,
          rollDeg: 2.5,
        ),
        lighting: lighting,
      );

      final sw = Stopwatch()..start();
      final outBytes = await CompositorEngine.renderComposite(
        backgroundBytes: bgBytes,
        standeePngBytes: fgBytes,
        recipe: recipe,
        maxDimension: 1280,
      );
      sw.stop();

      expect(outBytes.length, greaterThan(25000));
      final outImg = img.decodeImage(outBytes);
      expect(outImg, isNotNull);
      expect(outImg!.height, equals(1280));
      // Should complete well under 5 seconds even in debug Dart VM
      expect(sw.elapsedMilliseconds, lessThan(5000));
    });
  });

  group('ViewportFitTransform WYSIWYG mapping', () {
    test('round-trips coordinates accurately for both wider and taller images',
        () {
      for (final pair in [(0.48, 0.75), (0.75, 0.48), (0.56, 0.56)]) {
        final fit = ViewportFitTransform.cover(
          viewportAspect: pair.$1,
          imageAspect: pair.$2,
        );
        const v = Offset(0.42, 0.84);
        final imgPt = fit.viewportToImage(v);
        final back = fit.imageToViewport(imgPt);
        expect(back.dx, closeTo(v.dx, 1e-6));
        expect(back.dy, closeTo(v.dy, 1e-6));
      }
    });
  });

  group('AutoMatteEngine fast preview pipeline', () {
    test('prepareSource + renderFastPreview removes border white and keeps core',
        () async {
      final src = img.Image(width: 100, height: 100, numChannels: 4);
      img.fill(src, color: img.ColorRgba8(255, 255, 255, 255));
      for (int y = 25; y <= 75; y++) {
        for (int x = 25; x <= 75; x++) {
          final isOutline = x <= 27 || x >= 73 || y <= 27 || y >= 73;
          if (isOutline) {
            src.setPixelRgba(x, y, 24, 24, 30, 255);
          } else if (x >= 40 && x <= 60 && y >= 40 && y <= 60) {
            src.setPixelRgba(x, y, 255, 255, 255, 255);
          } else {
            src.setPixelRgba(x, y, 220, 120, 140, 255);
          }
        }
      }
      final bytes = Uint8List.fromList(img.encodeJpg(src, quality: 95));
      final prepared = await AutoMatteEngine.prepareSource(inputBytes: bytes);
      final preview = await AutoMatteEngine.renderFastPreview(
        prepared: prepared,
        config: const MatteConfig(
          mode: MatteMode.animeLineAware,
          removeEnclosedHoles: true,
          featherRadius: 0,
        ),
      );
      expect(preview.width, equals(100));
      expect(preview.height, equals(100));
      // Corner is transparent
      expect(preview.rgbaBytes[(4 * 100 + 4) * 4 + 3], equals(0));
      // Interior pink & white collar remain opaque
      expect(preview.rgbaBytes[(32 * 100 + 50) * 4 + 3], greaterThan(240));
      expect(preview.rgbaBytes[(50 * 100 + 50) * 4 + 3], greaterThan(240));
    });
  });
}
