import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/app_settings.dart';
import '../models/gallery_item.dart';
import '../models/standee_asset.dart';
import '../platform/blob_store.dart';

/// Cross-platform persistence service (iOS / Android / Desktop / Web)
/// backed by `PlatformBlobStore` + `SharedPreferences`.
class StorageService {
  static const _assetsKey = 'lumen_standee_assets_v3';
  static const _galleryKey = 'lumen_gallery_items_v1';
  static const _settingsKey = 'lumen_app_settings_v1';
  static const _seededKey = 'lumen_built_in_seeded_asoul_v3';

  final Uuid _uuid = const Uuid();
  final PlatformBlobStore blobStore = createPlatformBlobStore();
  late final SharedPreferences _prefs;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    await blobStore.init();
  }

  /// Loads standee assets and seeds the 4 pre-matted A-SOUL standees
  /// (嘉然、贝拉、乃琳、向晚) instantaneously (<100ms, zero startup CPU matting)
  /// while preserving all user-imported custom standees.
  Future<List<StandeeAsset>> loadOrSeedStandees() async {
    final existing = await loadStandees();
    final validExisting =
        existing.where((e) => blobStore.existsSync(e.cutoutPath)).toList();
    final seeded = _prefs.getBool(_seededKey) ?? false;

    if (seeded && validExisting.isNotEmpty) {
      return validExisting;
    }

    // Preserve user-imported custom standees from earlier versions
    final userCustom = validExisting.where((e) => !e.isBuiltIn).toList();

    const samples = <({
      String id,
      String name,
      String pngAsset,
      String origAsset,
      int width,
      int height,
    })>[
      (
        id: 'asoul_diana',
        name: '嘉然 · Diana',
        pngAsset: 'assets/samples/standees/standee_diana.png',
        origAsset: 'assets/samples/standees/standee_diana.jpg',
        width: 566,
        height: 1103,
      ),
      (
        id: 'asoul_bella',
        name: '贝拉 · Bella',
        pngAsset: 'assets/samples/standees/standee_bella.png',
        origAsset: 'assets/samples/standees/standee_bella.jpg',
        width: 609,
        height: 1241,
      ),
      (
        id: 'asoul_eileen',
        name: '乃琳 · Eileen',
        pngAsset: 'assets/samples/standees/standee_eileen.png',
        origAsset: 'assets/samples/standees/standee_eileen.jpg',
        width: 499,
        height: 1150,
      ),
      (
        id: 'asoul_ava',
        name: '向晚 · Ava',
        pngAsset: 'assets/samples/standees/standee_ava.png',
        origAsset: 'assets/samples/standees/standee_ava.jpg',
        width: 787,
        height: 1202,
      ),
    ];

    // Copy pre-matted studio-grade RGBA PNGs concurrently for instant cold start!
    final futures = samples.map((s) async {
      try {
        final pngData = await rootBundle.load(s.pngAsset);
        final pngBytes = pngData.buffer.asUint8List(
          pngData.offsetInBytes,
          pngData.lengthInBytes,
        );
        final cutoutPath = await blobStore.writeBytes(
          'standees',
          '${s.id}_cutout.png',
          pngBytes,
        );

        String? origPath;
        try {
          final origData = await rootBundle.load(s.origAsset);
          final origBytes = origData.buffer.asUint8List(
            origData.offsetInBytes,
            origData.lengthInBytes,
          );
          origPath = await blobStore.writeBytes(
            'standees',
            '${s.id}_orig.jpg',
            origBytes,
          );
        } catch (_) {}

        return StandeeAsset(
          id: s.id,
          name: s.name,
          cutoutPath: cutoutPath,
          originalPath: origPath,
          width: s.width,
          height: s.height,
          createdAt: DateTime.now(),
          isBuiltIn: true,
          matteMethod: 'studio_precut_rgba',
        );
      } catch (e) {
        debugPrint('Failed seeding built-in standee ${s.id}: $e');
        return null;
      }
    });

    final seededBuiltIns =
        (await Future.wait(futures)).whereType<StandeeAsset>().toList();

    final list = <StandeeAsset>[...userCustom, ...seededBuiltIns];
    await saveStandees(list);
    await _prefs.setBool(_seededKey, true);
    return list;
  }

  Future<List<StandeeAsset>> loadStandees() async {
    final raw = _prefs.getString(_assetsKey) ??
        _prefs.getString('lumen_standee_assets_v2') ??
        _prefs.getString('lumen_standee_assets_v1');
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map((e) => StandeeAsset.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveStandees(List<StandeeAsset> items) async {
    final raw = jsonEncode(items.map((e) => e.toJson()).toList());
    await _prefs.setString(_assetsKey, raw);
  }

  Future<StandeeAsset> createStandeeFile({
    required String name,
    required Uint8List cutoutPngBytes,
    required Uint8List? originalBytes,
    required int width,
    required int height,
    required String matteMethod,
    String? overwriteId,
  }) async {
    final id = overwriteId ?? _uuid.v4();
    final cutoutPath = await blobStore.writeBytes(
      'standees',
      '${id}_cutout.png',
      cutoutPngBytes,
    );

    String? origPath;
    if (originalBytes != null) {
      origPath = await blobStore.writeBytes(
        'standees',
        '${id}_orig.bin',
        originalBytes,
      );
    }

    return StandeeAsset(
      id: id,
      name: name,
      cutoutPath: cutoutPath,
      originalPath: origPath,
      width: width,
      height: height,
      createdAt: DateTime.now(),
      isBuiltIn: false,
      matteMethod: matteMethod,
    );
  }

  Future<void> deleteStandeeFiles(StandeeAsset asset) async {
    await blobStore.deletePath(asset.cutoutPath);
    if (asset.originalPath != null) {
      await blobStore.deletePath(asset.originalPath!);
    }
  }

  Future<List<GalleryItem>> loadGallery() async {
    final raw = _prefs.getString(_galleryKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map((e) => GalleryItem.fromJson(e as Map<String, dynamic>))
          .where((item) => blobStore.existsSync(item.compositePath))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveGallery(List<GalleryItem> items) async {
    final raw = jsonEncode(items.map((e) => e.toJson()).toList());
    await _prefs.setString(_galleryKey, raw);
  }

  Future<String> writeGalleryFile(
    String prefix,
    Uint8List bytes, {
    String ext = 'jpg',
  }) async {
    final id = _uuid.v4();
    return blobStore.writeBytes('gallery', '${prefix}_$id.$ext', bytes);
  }

  Future<void> deleteGalleryFiles(GalleryItem item) async {
    for (final p in [
      item.compositePath,
      item.backgroundPath,
      item.aiEnhancedPath,
    ]) {
      if (p != null) {
        await blobStore.deletePath(p);
      }
    }
  }

  Future<AppSettings> loadSettings() async {
    final raw = _prefs.getString(_settingsKey);
    if (raw == null || raw.isEmpty) return const AppSettings();
    try {
      return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const AppSettings();
    }
  }

  Future<void> saveSettings(AppSettings settings) async {
    await _prefs.setString(_settingsKey, jsonEncode(settings.toJson()));
  }

  Future<String> exportToSystemAlbum(String filePath) async {
    final bytes = await blobStore.readBytes(filePath);
    if (bytes == null) return '未找到待导出文件';
    final ext = filePath.toLowerCase().endsWith('.png') ? 'png' : 'jpg';
    return blobStore.exportToAlbumOrDownload(
      filePath,
      bytes,
      'lumen_blend_${DateTime.now().millisecondsSinceEpoch}.$ext',
    );
  }
}
