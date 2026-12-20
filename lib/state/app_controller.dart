import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../models/app_settings.dart';
import '../models/blend_recipe.dart';
import '../models/gallery_item.dart';
import '../models/sample_scene.dart';
import '../models/standee_asset.dart';
import '../services/ai_relighting_service.dart';
import '../services/compositor_engine.dart';
import '../services/lighting_probe_service.dart';
import '../services/perspective_engine.dart';
import '../services/storage_service.dart';

/// Central high-performance reactive controller for LumenBlend Camera.
///
/// Architecture:
/// - High-frequency interactive state (`placementNotifier`, `perspectiveNotifier`,
///   `lightingNotifier`) uses dedicated `ValueNotifier`s so 60/120Hz drags, pinches,
///   and gyroscope updates ONLY repaint the minimal canvas layer (zero full-screen rebuilds).
/// - Low-frequency structural state (standee library, gallery, active scene/mode, settings)
///   notifies `AppController` listeners directly.
/// - Zero main-thread image decoding: all scene analysis runs via cached `SceneLightField`
///   built once in a background Isolate (`compute`).
class AppController extends ChangeNotifier {
  final StorageService storage = StorageService();
  final Uuid _uuid = const Uuid();

  /// Dedicated high-frequency notifiers for 60/120fps viewfinder smoothness.
  final ValueNotifier<PlacementTransform> placementNotifier =
      ValueNotifier<PlacementTransform>(const PlacementTransform());
  final ValueNotifier<PerspectiveState> perspectiveNotifier =
      ValueNotifier<PerspectiveState>(const PerspectiveState());
  final ValueNotifier<LightingProfile> lightingNotifier =
      ValueNotifier<LightingProfile>(const LightingProfile());
  final ValueNotifier<ui.Image?> activeStandeeImageNotifier =
      ValueNotifier<ui.Image?>(null);

  bool _initialized = false;
  bool get initialized => _initialized;

  List<StandeeAsset> _standees = [];
  List<StandeeAsset> get standees => List.unmodifiable(_standees);

  List<GalleryItem> _gallery = [];
  List<GalleryItem> get gallery => List.unmodifiable(_gallery);

  AppSettings _settings = const AppSettings();
  AppSettings get settings => _settings;

  ui.FragmentProgram? _harmonizeProgram;
  ui.FragmentProgram? get harmonizeProgram => _harmonizeProgram;

  String? _activeStandeeId;
  String? _activePresetId;
  bool _mockSceneMode = false;
  SampleScene _activeSampleScene = SampleScene.builtInScenes.first;
  String? _customBackgroundPath;

  String? get activePresetId => _activePresetId;

  /// Cached downsampled linear light field for the active mock/imported background.
  SceneLightField? _cachedMockLightField;
  String? _cachedMockFieldKey;

  final Map<String, ui.Image> _uiImageCache = {};

  StandeeAsset? get activeStandee {
    if (_standees.isEmpty) return null;
    if (_activeStandeeId != null) {
      final idx = _standees.indexWhere((s) => s.id == _activeStandeeId);
      if (idx >= 0) return _standees[idx];
    }
    return _standees.first;
  }

  PlacementTransform get placement => placementNotifier.value;
  PerspectiveState get perspective => perspectiveNotifier.value;
  LightingProfile get lighting => lightingNotifier.value;
  bool get mockSceneMode => _mockSceneMode;
  SampleScene get activeSampleScene => _activeSampleScene;
  String? get customBackgroundPath => _customBackgroundPath;
  double? get cachedMockAspectRatio => _cachedMockLightField?.sourceAspectRatio;

  BlendRecipe get currentRecipe => BlendRecipe(
        standeeId: activeStandee?.id ?? '',
        placement: placement,
        perspective: perspective,
        lighting: lighting,
      );

  bool get isMobilePlatform {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  bool get supportsLiveCamera {
    if (kIsWeb) return true;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  Future<void> initialize() async {
    if (_initialized) return;

    await storage.init();
    _settings = await storage.loadSettings();

    // Load shader, standees, and gallery in parallel for snappy startup
    final results = await Future.wait<dynamic>([
      _loadShaderSafe(),
      storage.loadOrSeedStandees(),
      storage.loadGallery(),
    ]);

    _harmonizeProgram = results[0] as ui.FragmentProgram?;
    _standees = results[1] as List<StandeeAsset>;
    _gallery = results[2] as List<GalleryItem>;

    if (_standees.isNotEmpty) {
      _activeStandeeId = _standees.first.id;
      await _syncActiveStandeeTexture();
    }

    await selectSampleScene(_activeSampleScene, notify: false);
    _mockSceneMode = !supportsLiveCamera;

    _initialized = true;
    notifyListeners();

    // Warm remaining built-in standee GPU textures silently in background for 0ms switching!
    _prewarmStandeeTextures();
  }

  Future<void> _syncActiveStandeeTexture() async {
    final s = activeStandee;
    if (s == null) {
      activeStandeeImageNotifier.value = null;
      return;
    }
    final decoded = await loadUiImageForFile(s.cutoutPath);
    if (activeStandee?.id == s.id) {
      activeStandeeImageNotifier.value = decoded;
    }
  }

  Future<void> _prewarmStandeeTextures() async {
    for (final s in _standees.take(6)) {
      if (_uiImageCache.containsKey(s.cutoutPath)) continue;
      await loadUiImageForFile(s.cutoutPath);
    }
  }

  Future<ui.FragmentProgram?> _loadShaderSafe() async {
    try {
      return await ui.FragmentProgram.fromAsset('shaders/harmonize.frag');
    } catch (e) {
      debugPrint('FragmentProgram load fallback: $e');
      return null;
    }
  }

  @override
  void dispose() {
    for (final imgUi in _uiImageCache.values) {
      imgUi.dispose();
    }
    _uiImageCache.clear();
    placementNotifier.dispose();
    perspectiveNotifier.dispose();
    lightingNotifier.dispose();
    activeStandeeImageNotifier.dispose();
    super.dispose();
  }

  Future<ui.Image?> loadUiImageForFile(
    String path, {
    bool forceReload = false,
  }) async {
    if (!forceReload && _uiImageCache.containsKey(path)) {
      return _uiImageCache[path];
    }
    try {
      final bytes = await storage.blobStore.readBytes(path);
      if (bytes == null) return null;
      // Decode a crisp GPU preview texture (960px tall) for sharp retina display at 60fps;
      // full-resolution bytes are always used during high-res export!
      final codec = await ui.instantiateImageCodec(bytes, targetHeight: 960);
      final frame = await codec.getNextFrame();
      final prev = _uiImageCache[path];
      _uiImageCache[path] = frame.image;
      if (prev != null && prev != frame.image) {
        prev.dispose();
      }
      return frame.image;
    } catch (e) {
      debugPrint('Failed decoding ui.Image from $path: $e');
      return null;
    }
  }

  void invalidateImageCache(String path) {
    final prev = _uiImageCache.remove(path);
    prev?.dispose();
    storage.blobStore.evictImageCache(path);
  }

  void selectStandee(String id) {
    if (_activeStandeeId == id) return;
    _activeStandeeId = id;
    final s = activeStandee;
    if (s != null && _uiImageCache.containsKey(s.cutoutPath)) {
      activeStandeeImageNotifier.value = _uiImageCache[s.cutoutPath];
    } else {
      _syncActiveStandeeTexture();
    }
    notifyListeners();
  }

  StandeeAsset? findStandeeById(String id) {
    final idx = _standees.indexWhere((e) => e.id == id);
    if (idx >= 0) return _standees[idx];
    return _standees.isNotEmpty ? _standees.first : null;
  }

  void updatePlacement(PlacementTransform next) {
    if (placementNotifier.value == next) return;
    placementNotifier.value = next;
  }

  void updatePerspective(PerspectiveState next) {
    if (perspectiveNotifier.value == next) return;
    perspectiveNotifier.value = next;
  }

  void updateLighting(LightingProfile next, {String? presetId}) {
    if (presetId != null) {
      _activePresetId = presetId;
    } else if (next.autoMatchEnabled) {
      _activePresetId = null;
    } else if (lightingNotifier.value != next) {
      _activePresetId = null;
    }
    if (lightingNotifier.value == next) return;
    lightingNotifier.value = next;
  }

  void applyLightingPreset(LightingPreset preset) {
    _activePresetId = preset.id;
    lightingNotifier.value = preset.apply(lightingNotifier.value);
  }

  void enableAutoLighting() {
    _activePresetId = null;
    lightingNotifier.value = lightingNotifier.value.copyWith(
      autoMatchEnabled: true,
    );
    reProbeMockBackgroundFast(force: true);
  }

  void applyProbedLighting(LightingProfile probed, {double smoothing = 0.30}) {
    final cur = lightingNotifier.value;
    if (!cur.autoMatchEnabled) return;
    lightingNotifier.value = cur.lerpTo(probed, smoothing);
  }

  void resetPlacement() {
    placementNotifier.value = PlacementTransform(
      anchorX: _mockSceneMode ? _activeSampleScene.defaultAnchorX : 0.50,
      anchorY: _mockSceneMode ? _activeSampleScene.defaultAnchorY : 0.85,
      userScale: 1.0,
    );
    reProbeMockBackgroundFast();
  }

  Future<void> setMockSceneMode(bool enabled) async {
    if (_mockSceneMode == enabled) return;
    _mockSceneMode = enabled;
    if (enabled) {
      await _ensureMockLightFieldAndProbe();
    }
    notifyListeners();
  }

  Future<void> selectSampleScene(SampleScene scene, {bool notify = true}) async {
    _activeSampleScene = scene;
    _customBackgroundPath = null;
    perspectiveNotifier.value = scene.defaultPerspective.copyWith(
      showGrid: perspective.showGrid,
      sensorSyncEnabled: perspective.sensorSyncEnabled,
    );
    placementNotifier.value = placement.copyWith(
      anchorX: scene.defaultAnchorX,
      anchorY: scene.defaultAnchorY,
    );
    await _ensureMockLightFieldAndProbe();
    if (notify) notifyListeners();
  }

  Future<void> setCustomMockBackgroundBytes(Uint8List bytes) async {
    final path = await storage.writeGalleryFile('custom_bg', bytes, ext: 'jpg');
    _customBackgroundPath = path;
    _mockSceneMode = true;
    _cachedMockFieldKey = null;
    _cachedMockLightField = await SceneLightField.fromImageBytes(bytes);
    _cachedMockFieldKey = path;
    reProbeMockBackgroundFast();
    notifyListeners();
  }

  Future<void> _ensureMockLightFieldAndProbe() async {
    final key = _customBackgroundPath ?? _activeSampleScene.assetPath;
    if (_cachedMockFieldKey != key || _cachedMockLightField == null) {
      try {
        final bytes = await readCurrentMockBackgroundBytes();
        _cachedMockLightField = await SceneLightField.fromImageBytes(bytes);
        _cachedMockFieldKey = key;
      } catch (e) {
        debugPrint('Mock light field build error: $e');
      }
    }
    reProbeMockBackgroundFast();
  }

  /// Synchronously re-probes local ambient/ground bounce & exposure at the current
  /// character anchor in < 0.3ms using the cached `SceneLightField` (ZERO decoding!).
  void reProbeMockBackgroundFast({bool force = false}) {
    if (!_mockSceneMode) return;
    if (!force && !lighting.autoMatchEnabled) return;
    final field = _cachedMockLightField;
    if (field == null) return;
    lightingNotifier.value = LightingProbeService.analyzeLightField(
      field,
      anchorX: placement.anchorX,
      anchorY: placement.anchorY,
      base: lighting,
    );
  }

  Future<void> reProbeMockBackgroundAtAnchor() async {
    if (!_mockSceneMode || !lighting.autoMatchEnabled) return;
    await _ensureMockLightFieldAndProbe();
  }

  Future<Uint8List> readCurrentMockBackgroundBytes() async {
    if (_customBackgroundPath != null) {
      final customBytes =
          await storage.blobStore.readBytes(_customBackgroundPath!);
      if (customBytes != null) return customBytes;
    }
    final data = await rootBundle.load(_activeSampleScene.assetPath);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// Captures & blends with exact WYSIWYG viewport-to-image coordinate mapping
  /// so exported photos match the live viewfinder pixel-for-pixel.
  Future<GalleryItem> captureAndBlend({
    required Uint8List backgroundBytes,
    double? viewportAspectRatio,
    bool autoProbeBeforeRender = true,
  }) async {
    final standee = activeStandee;
    if (standee == null) {
      throw Exception('请先在素材库添加至少一张二次元立绘');
    }

    // Reuse cached SceneLightField in mock mode to avoid redundant background decoding!
    final field = (_mockSceneMode && _cachedMockLightField != null)
        ? _cachedMockLightField
        : await SceneLightField.fromImageBytes(backgroundBytes);

    var recipe = BlendRecipe(
      standeeId: standee.id,
      placement: placement,
      perspective: perspective,
      lighting: lighting,
    );

    // Map viewport-space BoxFit.cover coordinates to exact canonical image-space coordinates!
    if (viewportAspectRatio != null && field != null) {
      final fit = ViewportFitTransform.cover(
        viewportAspect: viewportAspectRatio,
        imageAspect: field.sourceAspectRatio,
      );
      recipe = fit.recipeToImageSpace(recipe);
    }

    if (autoProbeBeforeRender && recipe.lighting.autoMatchEnabled && field != null) {
      final probed = LightingProbeService.analyzeLightField(
        field,
        anchorX: recipe.placement.anchorX,
        anchorY: recipe.placement.anchorY,
        base: recipe.lighting,
      );
      recipe = recipe.copyWith(lighting: probed);
      lightingNotifier.value = probed;
    }

    final standeeBytes = await storage.blobStore.readBytes(standee.cutoutPath);
    if (standeeBytes == null) {
      throw Exception('立绘素材文件读取失败');
    }

    final compositeBytes = await CompositorEngine.renderComposite(
      backgroundBytes: backgroundBytes,
      standeePngBytes: standeeBytes,
      recipe: recipe,
      maxDimension: _settings.maxExportDimension,
    );

    final bgPath =
        await storage.writeGalleryFile('bg', backgroundBytes, ext: 'jpg');
    final compPath =
        await storage.writeGalleryFile('comp', compositeBytes, ext: 'jpg');

    final now = DateTime.now();
    final item = GalleryItem(
      id: _uuid.v4(),
      title:
          '${standee.name.split('·').first.trim()} · ${now.month}/${now.day} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
      compositePath: compPath,
      backgroundPath: bgPath,
      recipe: recipe,
      createdAt: now,
      updatedAt: now,
    );

    _gallery = [item, ..._gallery];
    await storage.saveGallery(_gallery);
    notifyListeners();
    return item;
  }

  Future<GalleryItem> reRenderGalleryItem({
    required GalleryItem item,
    required BlendRecipe newRecipe,
    bool saveAsNewCopy = false,
  }) async {
    final standee = findStandeeById(newRecipe.standeeId);
    if (standee == null) {
      throw Exception('未找到对应的立绘素材');
    }

    final bgBytes = await storage.blobStore.readBytes(item.backgroundPath);
    final standeeBytes = await storage.blobStore.readBytes(standee.cutoutPath);
    if (bgBytes == null || standeeBytes == null) {
      throw Exception('原始背景或立绘素材丢失');
    }

    final compBytes = await CompositorEngine.renderComposite(
      backgroundBytes: bgBytes,
      standeePngBytes: standeeBytes,
      recipe: newRecipe,
      maxDimension: _settings.maxExportDimension,
    );

    if (saveAsNewCopy) {
      final newBgPath =
          await storage.writeGalleryFile('bg', bgBytes, ext: 'jpg');
      final newCompPath =
          await storage.writeGalleryFile('comp', compBytes, ext: 'jpg');
      final now = DateTime.now();
      final copy = GalleryItem(
        id: _uuid.v4(),
        title: '${item.title} (重溶)',
        compositePath: newCompPath,
        backgroundPath: newBgPath,
        recipe: newRecipe,
        createdAt: now,
        updatedAt: now,
      );
      _gallery = [copy, ..._gallery];
      await storage.saveGallery(_gallery);
      notifyListeners();
      return copy;
    } else {
      final newCompPath =
          await storage.writeGalleryFile('comp', compBytes, ext: 'jpg');
      await storage.blobStore.deletePath(item.compositePath);

      final updated = item.copyWith(
        compositePath: newCompPath,
        recipe: newRecipe,
        preferAiVersion: false,
        updatedAt: DateTime.now(),
      );
      _gallery = _gallery.map((e) => e.id == item.id ? updated : e).toList();
      await storage.saveGallery(_gallery);
      notifyListeners();
      return updated;
    }
  }

  Future<GalleryItem> runAiDeepRelight({
    required GalleryItem item,
    required BlendRecipe activeRecipe,
  }) async {
    final standee = findStandeeById(activeRecipe.standeeId);
    if (standee == null) {
      throw Exception('未找到立绘素材');
    }

    final bgBytes = await storage.blobStore.readBytes(item.backgroundPath);
    final standeeBytes = await storage.blobStore.readBytes(standee.cutoutPath);
    if (bgBytes == null || standeeBytes == null) {
      throw Exception('背景或立绘读取失败');
    }
    final compBytes = await CompositorEngine.renderComposite(
      backgroundBytes: bgBytes,
      standeePngBytes: standeeBytes,
      recipe: activeRecipe,
      maxDimension: 1536,
    );

    final aiBytes = await AiRelightingService.relightComposite(
      settings: _settings,
      compositeBytes: compBytes,
      backgroundBytes: bgBytes,
      standeeBytes: standeeBytes,
      recipe: activeRecipe,
    );

    final aiPath = await storage.writeGalleryFile('ai', aiBytes, ext: 'png');
    final updated = item.copyWith(
      aiEnhancedPath: aiPath,
      aiProviderTag: _settings.aiProvider.displayName,
      preferAiVersion: true,
      recipe: activeRecipe,
      updatedAt: DateTime.now(),
    );
    _gallery = _gallery.map((e) => e.id == item.id ? updated : e).toList();
    await storage.saveGallery(_gallery);
    notifyListeners();
    return updated;
  }

  Future<void> toggleGalleryAiPreference(
    GalleryItem item,
    bool preferAi,
  ) async {
    final updated = item.copyWith(preferAiVersion: preferAi);
    _gallery = _gallery.map((e) => e.id == item.id ? updated : e).toList();
    await storage.saveGallery(_gallery);
    notifyListeners();
  }

  Future<void> deleteGalleryItem(GalleryItem item) async {
    await storage.deleteGalleryFiles(item);
    _gallery = _gallery.where((e) => e.id != item.id).toList();
    await storage.saveGallery(_gallery);
    notifyListeners();
  }

  Future<void> loadGalleryItemIntoCamera(GalleryItem item) async {
    _customBackgroundPath = item.backgroundPath;
    _mockSceneMode = true;
    _activeStandeeId = item.recipe.standeeId;
    placementNotifier.value = item.recipe.placement;
    perspectiveNotifier.value = item.recipe.perspective;
    lightingNotifier.value = item.recipe.lighting;
    _cachedMockFieldKey = null;
    final bytes = await storage.blobStore.readBytes(item.backgroundPath);
    if (bytes != null) {
      _cachedMockLightField = await SceneLightField.fromImageBytes(bytes);
      _cachedMockFieldKey = item.backgroundPath;
    }
    await _syncActiveStandeeTexture();
    notifyListeners();
  }

  Future<StandeeAsset> saveMattedStandee({
    required String name,
    required Uint8List cutoutPngBytes,
    required Uint8List? originalBytes,
    required int width,
    required int height,
    required String matteMethod,
    String? overwriteId,
  }) async {
    final saved = await storage.createStandeeFile(
      name: name,
      cutoutPngBytes: cutoutPngBytes,
      originalBytes: originalBytes,
      width: width,
      height: height,
      matteMethod: matteMethod,
      overwriteId: overwriteId,
    );
    invalidateImageCache(saved.cutoutPath);

    if (overwriteId != null && _standees.any((e) => e.id == overwriteId)) {
      _standees =
          _standees.map((e) => e.id == overwriteId ? saved : e).toList();
    } else {
      _standees = [saved, ..._standees];
    }
    _activeStandeeId = saved.id;
    await _syncActiveStandeeTexture();
    await storage.saveStandees(_standees);
    notifyListeners();
    return saved;
  }

  Future<void> renameStandee(StandeeAsset asset, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    _standees = _standees
        .map((e) => e.id == asset.id ? e.copyWith(name: trimmed) : e)
        .toList();
    await storage.saveStandees(_standees);
    notifyListeners();
  }

  Future<void> deleteStandee(StandeeAsset asset) async {
    await storage.deleteStandeeFiles(asset);
    invalidateImageCache(asset.cutoutPath);
    _standees = _standees.where((e) => e.id != asset.id).toList();
    if (_activeStandeeId == asset.id) {
      _activeStandeeId = _standees.isNotEmpty ? _standees.first.id : null;
      await _syncActiveStandeeTexture();
    }
    await storage.saveStandees(_standees);
    notifyListeners();
  }

  Future<void> updateSettings(AppSettings next) async {
    _settings = next;
    await storage.saveSettings(next);
    notifyListeners();
  }
}
