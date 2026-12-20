import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/app_settings.dart';
import '../models/blend_recipe.dart';
import '../models/gallery_item.dart';
import '../services/ai_relighting_service.dart';
import '../services/lighting_probe_service.dart';
import '../services/perspective_engine.dart';
import '../state/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/before_after_slider.dart';
import '../widgets/harmonized_standee_view.dart';
import '../widgets/interactive_horizon_overlay.dart';
import '../widgets/lighting_hud_bar.dart';
import '../widgets/perspective_grid_painter.dart';
import 'ai_engine_screen.dart';

enum _CompareViewMode { liveEdit, compareOriginal, compareAi }

/// Non-Destructive Photo Refinement & Re-Blend Studio ("再次溶图").
/// - Dedicated `ValueNotifier<BlendRecipe>` for 60/120fps drag & slider updates.
/// - Background-thread `SceneLightField` cached once for <0.3ms instant auto-reprobe.
/// - One-tap look presets + 360° light compass + shadow/optics + standee swap + AI relight.
class PhotoEditorScreen extends StatefulWidget {
  final AppController controller;
  final GalleryItem initialItem;

  const PhotoEditorScreen({
    super.key,
    required this.controller,
    required this.initialItem,
  });

  @override
  State<PhotoEditorScreen> createState() => _PhotoEditorScreenState();
}

class _PhotoEditorScreenState extends State<PhotoEditorScreen> {
  late GalleryItem _item;
  late final ValueNotifier<BlendRecipe> _recipeNotifier;

  ui.Image? _standeeUiImage;
  String? _loadedStandeePath;
  SceneLightField? _cachedLightField;
  double _bgAspectRatio = 9 / 16;

  int _activeTab = 0; // 0=光影, 1=阴影, 2=构图, 3=AI
  _CompareViewMode _viewMode = _CompareViewMode.liveEdit;
  bool _showGrid = false;
  bool _isSaving = false;
  bool _isRunningAi = false;
  bool _hasUnsavedChanges = false;
  String? _activePresetId;

  // Multi-touch placement baseline
  double _startScale = 1.0;
  double _startRot = 0.0;
  Offset _startAnchor = const Offset(0.5, 0.85);
  Offset _startFocal = Offset.zero;

  AppController get _ctrl => widget.controller;
  BlendRecipe get _recipe => _recipeNotifier.value;

  @override
  void initState() {
    super.initState();
    _item = widget.initialItem;
    _recipeNotifier = ValueNotifier<BlendRecipe>(_item.recipe);
    if (_item.hasAiEnhancement && _item.preferAiVersion) {
      _viewMode = _CompareViewMode.compareAi;
    }
    _loadResources();
  }

  @override
  void dispose() {
    _recipeNotifier.dispose();
    super.dispose();
  }

  Future<void> _loadResources() async {
    await _loadStandeeImage(_recipe.standeeId);
    try {
      final bytes = await _ctrl.storage.blobStore.readBytes(_item.backgroundPath);
      if (bytes != null) {
        final field = await SceneLightField.fromImageBytes(bytes);
        if (!mounted) return;
        if (field != null) {
          setState(() {
            _cachedLightField = field;
            _bgAspectRatio = field.sourceAspectRatio;
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _loadStandeeImage(String standeeId) async {
    final standee = _ctrl.findStandeeById(standeeId);
    if (standee == null) return;
    if (_loadedStandeePath == standee.cutoutPath && _standeeUiImage != null) {
      return;
    }
    final imgUi = await _ctrl.loadUiImageForFile(standee.cutoutPath);
    if (!mounted) return;
    setState(() {
      _standeeUiImage = imgUi;
      _loadedStandeePath = standee.cutoutPath;
    });
  }

  void _updateRecipe(BlendRecipe next, {String? presetId}) {
    _recipeNotifier.value = next;
    final needsHeaderUpdate = !_hasUnsavedChanges ||
        _viewMode == _CompareViewMode.compareAi ||
        _activePresetId != presetId;
    _hasUnsavedChanges = true;
    _activePresetId = presetId;
    if (_viewMode == _CompareViewMode.compareAi) {
      _viewMode = _CompareViewMode.liveEdit;
    }
    if (needsHeaderUpdate && mounted) {
      setState(() {});
    }
  }

  void _reProbeLightingFast() {
    final field = _cachedLightField;
    if (field == null) {
      _showToast('背景光场加载中，请稍候重试');
      return;
    }
    final probed = LightingProbeService.analyzeLightField(
      field,
      anchorX: _recipe.placement.anchorX,
      anchorY: _recipe.placement.anchorY,
      base: _recipe.lighting.copyWith(autoMatchEnabled: true),
    );
    _updateRecipe(_recipe.copyWith(lighting: probed), presetId: null);
    _showToast('已自动匹配环境光：${probed.kelvin.round()}K · 主光 ${probed.lightAzimuthDeg.round()}°');
  }

  Future<void> _saveRender({required bool asNewCopy}) async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    try {
      final updated = await _ctrl.reRenderGalleryItem(
        item: _item,
        newRecipe: _recipe,
        saveAsNewCopy: asNewCopy,
      );
      if (!mounted) return;
      setState(() {
        if (!asNewCopy) _item = updated;
        _hasUnsavedChanges = false;
      });
      _showToast(asNewCopy ? '已另存为新作品' : '已保存高清渲染结果');
    } catch (e) {
      if (!mounted) return;
      _showToast('渲染保存失败：$e');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _runAiDeepRelight() async {
    if (_isRunningAi) return;
    if (!_ctrl.settings.isAiConfigured) {
      await AiEngineScreen.push(context, _ctrl);
      if (!mounted || !_ctrl.settings.isAiConfigured) return;
    }

    setState(() => _isRunningAi = true);
    try {
      final updated = await _ctrl.runAiDeepRelight(
        item: _item,
        activeRecipe: _recipe,
      );
      if (!mounted) return;
      setState(() {
        _item = updated;
        _hasUnsavedChanges = false;
        _viewMode = _CompareViewMode.compareAi;
      });
      _showToast('AI 深度光影重绘完成，左右滑动可对比效果');
    } catch (e) {
      if (!mounted) return;
      _showToast('AI 深度溶图失败：$e');
    } finally {
      if (mounted) setState(() => _isRunningAi = false);
    }
  }

  Future<void> _exportCurrent() async {
    if (_hasUnsavedChanges) {
      await _saveRender(asNewCopy: false);
    }
    final targetPath =
        _viewMode == _CompareViewMode.compareAi && _item.hasAiEnhancement
            ? _item.aiEnhancedPath!
            : _item.displayPath;
    final msg = await _ctrl.storage.exportToSystemAlbum(targetPath);
    if (!mounted) return;
    _showToast(msg);
  }

  Future<void> _reopenInCamera() async {
    await _ctrl.loadGalleryItemIntoCamera(_item.copyWith(recipe: _recipe));
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  void _showToast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(duration: const Duration(seconds: 2), content: Text(msg)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bgObsidian,
      appBar: AppBar(
        title: Row(
          children: [
            Flexible(
              child: Text(
                _item.title,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15),
              ),
            ),
            if (_hasUnsavedChanges)
              Container(
                width: 6,
                height: 6,
                margin: const EdgeInsets.only(left: 6),
                decoration: const BoxDecoration(
                  color: AppTheme.accentAmber,
                  shape: BoxShape.circle,
                ),
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '原图对比',
            icon: Icon(
              _viewMode == _CompareViewMode.liveEdit
                  ? Icons.compare_rounded
                  : Icons.edit_rounded,
              size: 20,
              color: _viewMode == _CompareViewMode.liveEdit
                  ? AppTheme.textPrimary
                  : AppTheme.accentAmber,
            ),
            onPressed: () {
              setState(() {
                if (_viewMode == _CompareViewMode.liveEdit) {
                  _viewMode = _item.hasAiEnhancement
                      ? _CompareViewMode.compareAi
                      : _CompareViewMode.compareOriginal;
                } else {
                  _viewMode = _CompareViewMode.liveEdit;
                }
              });
            },
          ),
          IconButton(
            tooltip: '导出到相册',
            icon: const Icon(Icons.download_rounded, size: 20),
            onPressed: _isSaving ? null : _exportCurrent,
          ),
          PopupMenuButton<String>(
            icon: _isSaving
                ? const SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(
                    Icons.check_circle_outline_rounded,
                    color: AppTheme.accentAmber,
                    size: 21,
                  ),
            color: AppTheme.surfaceElevated,
            onSelected: (v) {
              if (v == 'overwrite') {
                _saveRender(asNewCopy: false);
              } else if (v == 'copy') {
                _saveRender(asNewCopy: true);
              } else if (v == 'camera') {
                _reopenInCamera();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'overwrite', child: Text('覆盖保存')),
              PopupMenuItem(value: 'copy', child: Text('另存为新作品')),
              PopupMenuItem(value: 'camera', child: Text('带入相机重溶')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          // 1. Live Preview Canvas (high-framerate via ValueListenableBuilder)
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: AspectRatio(
                  aspectRatio: _bgAspectRatio.clamp(0.45, 1.8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: _buildCanvasPreview(),
                  ),
                ),
              ),
            ),
          ),

          // 2. Clean Bottom Adjustment Deck
          Container(
            decoration: const BoxDecoration(
              color: AppTheme.surfaceDark,
              border: Border(top: BorderSide(color: AppTheme.borderHairline)),
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                    child: Row(
                      children: [
                        _EditorTabButton(
                          label: '光影',
                          icon: Icons.wb_sunny_outlined,
                          selected: _activeTab == 0,
                          onTap: () => setState(() => _activeTab = 0),
                        ),
                        _EditorTabButton(
                          label: '阴影',
                          icon: Icons.blur_on_rounded,
                          selected: _activeTab == 1,
                          onTap: () => setState(() => _activeTab = 1),
                        ),
                        _EditorTabButton(
                          label: '构图',
                          icon: Icons.switch_account_outlined,
                          selected: _activeTab == 2,
                          onTap: () => setState(() => _activeTab = 2),
                        ),
                        _EditorTabButton(
                          label: 'AI',
                          icon: Icons.auto_awesome_rounded,
                          selected: _activeTab == 3,
                          accent: true,
                          onTap: () => setState(() => _activeTab = 3),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    height: 204,
                    child: ValueListenableBuilder<BlendRecipe>(
                      valueListenable: _recipeNotifier,
                      builder: (_, recipe, __) => _buildActiveTabPanel(recipe),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCanvasPreview() {
    final bgWidget = _ctrl.storage.blobStore.buildImage(
      _item.backgroundPath,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => Container(color: Colors.black),
    );

    Widget buildLiveComposite() {
      return LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: (d) {
              final pl = _recipe.placement;
              _startScale = pl.userScale;
              _startRot = pl.rotationRad;
              _startAnchor = Offset(pl.anchorX, pl.anchorY);
              _startFocal = d.focalPoint;
            },
            onScaleUpdate: (d) {
              final delta = d.focalPoint - _startFocal;
              final nx =
                  (_startAnchor.dx + delta.dx / size.width).clamp(0.05, 0.95);
              final ny =
                  (_startAnchor.dy + delta.dy / size.height).clamp(0.22, 0.98);
              final ns = (_startScale * d.scale).clamp(0.25, 2.5);
              final nr = d.pointerCount >= 2
                  ? (_startRot + d.rotation).clamp(-1.2, 1.2)
                  : _recipe.placement.rotationRad;

              var nextRecipe = _recipe.copyWith(
                placement: _recipe.placement.copyWith(
                  anchorX: nx,
                  anchorY: ny,
                  userScale: ns,
                  rotationRad: nr,
                ),
              );
              if (nextRecipe.lighting.autoMatchEnabled &&
                  _cachedLightField != null) {
                nextRecipe = nextRecipe.copyWith(
                  lighting: LightingProbeService.analyzeLightField(
                    _cachedLightField!,
                    anchorX: nx,
                    anchorY: ny,
                    base: nextRecipe.lighting,
                  ),
                );
              }
              _updateRecipe(nextRecipe, presetId: _activePresetId);
            },
            child: ValueListenableBuilder<BlendRecipe>(
              valueListenable: _recipeNotifier,
              builder: (_, recipe, __) {
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    bgWidget,
                    if (_showGrid)
                      CustomPaint(
                        painter: PerspectiveGridPainter(
                          perspective:
                              recipe.perspective.copyWith(showGrid: true),
                          placement: recipe.placement,
                          lighting: recipe.lighting,
                        ),
                      ),
                    if (_standeeUiImage != null)
                      HarmonizedStandeeView(
                        standeeImage: _standeeUiImage!,
                        shaderProgram: _ctrl.harmonizeProgram,
                        viewportSize: size,
                        placement: recipe.placement,
                        perspective: recipe.perspective,
                        lighting: recipe.lighting,
                      ),
                    if (_showGrid)
                      Positioned.fill(
                        child: InteractiveHorizonOverlay(
                          perspective:
                              recipe.perspective.copyWith(showGrid: true),
                          onChanged: (nextP) => _updateRecipe(
                            recipe.copyWith(perspective: nextP),
                            presetId: _activePresetId,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          );
        },
      );
    }

    if (_viewMode == _CompareViewMode.compareOriginal) {
      return BeforeAfterSlider(
        beforeLabel: '原始照片',
        afterLabel: '光影溶图',
        beforeChild: bgWidget,
        afterChild: buildLiveComposite(),
      );
    }

    if (_viewMode == _CompareViewMode.compareAi && _item.hasAiEnhancement) {
      return BeforeAfterSlider(
        beforeLabel: '端侧溶图',
        afterLabel: 'AI 精修',
        beforeChild: _ctrl.storage.blobStore.buildImage(
          _item.compositePath,
          fit: BoxFit.cover,
        ),
        afterChild: _ctrl.storage.blobStore.buildImage(
          _item.aiEnhancedPath!,
          fit: BoxFit.cover,
        ),
      );
    }

    return buildLiveComposite();
  }

  Widget _buildActiveTabPanel(BlendRecipe recipe) {
    switch (_activeTab) {
      case 0:
        return _buildLightingTab(recipe);
      case 1:
        return _buildShadowOpticsTab(recipe);
      case 2:
        return _buildReBlendTab(recipe);
      default:
        return _buildAiRelightTab(recipe);
    }
  }

  Widget _buildLightingTab(BlendRecipe recipe) {
    final l = recipe.lighting;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
      children: [
        // One-tap presets strip
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _MiniChip(
                label: '自动匹配',
                selected: l.autoMatchEnabled,
                onTap: _reProbeLightingFast,
              ),
              ...LightingPreset.builtIn.map(
                (preset) => _MiniChip(
                  label: preset.label,
                  selected: !l.autoMatchEnabled && _activePresetId == preset.id,
                  onTap: () => _updateRecipe(
                    recipe.copyWith(lighting: preset.apply(l)),
                    presetId: preset.id,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            LightCompassDial(
              azimuthDeg: l.lightAzimuthDeg,
              size: 88,
              onChanged: (deg) => _updateRecipe(
                recipe.copyWith(
                  lighting: l.copyWith(
                    lightAzimuthDeg: deg,
                    autoMatchEnabled: false,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                children: [
                  _ParamSlider(
                    label: '色温',
                    valueText: '${l.kelvin.round()}K',
                    value: l.kelvin,
                    min: 2600,
                    max: 9500,
                    onChanged: (v) => _updateRecipe(
                      recipe.copyWith(
                        lighting: l.copyWith(kelvin: v, autoMatchEnabled: false),
                      ),
                    ),
                  ),
                  _ParamSlider(
                    label: '明暗',
                    valueText:
                        '${l.exposureEv >= 0 ? '+' : ''}${l.exposureEv.toStringAsFixed(2)}',
                    value: l.exposureEv,
                    min: -1.4,
                    max: 1.2,
                    onChanged: (v) => _updateRecipe(
                      recipe.copyWith(
                        lighting:
                            l.copyWith(exposureEv: v, autoMatchEnabled: false),
                      ),
                    ),
                  ),
                  _ParamSlider(
                    label: '融合强度',
                    valueText: '${(l.blendStrength * 100).round()}%',
                    value: l.blendStrength,
                    min: 0.0,
                    max: 1.0,
                    onChanged: (v) => _updateRecipe(
                      recipe.copyWith(lighting: l.copyWith(blendStrength: v)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        _ParamSlider(
          label: '明暗反差',
          valueText: l.contrast.toStringAsFixed(2),
          value: l.contrast,
          min: 0.65,
          max: 1.40,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(contrast: v)),
          ),
        ),
        _ParamSlider(
          label: '色彩饱和',
          valueText: '${(l.saturation * 100).round()}%',
          value: l.saturation,
          min: 0.45,
          max: 1.40,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(saturation: v)),
          ),
        ),
        _ParamSlider(
          label: '暗部柔和',
          valueText: '${(l.blackLift * 100).round()}%',
          value: l.blackLift,
          min: 0.0,
          max: 0.24,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(blackLift: v)),
          ),
        ),
        _ParamSlider(
          label: '侧光强度',
          valueText: '${(l.directionalStrength * 100).round()}%',
          value: l.directionalStrength,
          min: 0.0,
          max: 1.0,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(directionalStrength: v)),
          ),
        ),
        _ParamSlider(
          label: '环境反光',
          valueText: '${(l.ambientStrength * 100).round()}%',
          value: l.ambientStrength,
          min: 0.0,
          max: 0.85,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(ambientStrength: v)),
          ),
        ),
        _ParamSlider(
          label: '边缘融光',
          valueText: '${(l.lightWrap * 100).round()}%',
          value: l.lightWrap,
          min: 0.0,
          max: 1.0,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(lightWrap: v)),
          ),
        ),
      ],
    );
  }

  Widget _buildShadowOpticsTab(BlendRecipe recipe) {
    final l = recipe.lighting;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      children: [
        _ParamSlider(
          label: '阴影深浅',
          valueText: '${(l.shadowOpacity * 100).round()}%',
          value: l.shadowOpacity,
          min: 0.0,
          max: 1.0,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(shadowOpacity: v)),
          ),
        ),
        _ParamSlider(
          label: '阴影柔化',
          valueText: '${(l.shadowSoftness * 100).round()}%',
          value: l.shadowSoftness,
          min: 0.05,
          max: 1.0,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(shadowSoftness: v)),
          ),
        ),
        _ParamSlider(
          label: '阴影长短',
          valueText: '${l.lightElevationDeg.round()}°',
          value: l.lightElevationDeg,
          min: 12,
          max: 78,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(lightElevationDeg: v)),
          ),
        ),
        _ParamSlider(
          label: '景深虚化',
          valueText: '${l.dofBlur.toStringAsFixed(1)}px',
          value: l.dofBlur,
          min: 0.0,
          max: 5.5,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(dofBlur: v)),
          ),
        ),
        _ParamSlider(
          label: '胶片颗粒',
          valueText: '${(l.filmGrain * 100).round()}%',
          value: l.filmGrain,
          min: 0.0,
          max: 0.28,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(lighting: l.copyWith(filmGrain: v)),
          ),
        ),
      ],
    );
  }

  Widget _buildReBlendTab(BlendRecipe recipe) {
    final standees = _ctrl.standees;
    final p = recipe.perspective;
    final pl = recipe.placement;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
      children: [
        SizedBox(
          height: 52,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: standees.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, idx) {
              final s = standees[idx];
              final selected = recipe.standeeId == s.id;
              return GestureDetector(
                onTap: () {
                  _updateRecipe(recipe.copyWith(standeeId: s.id));
                  _loadStandeeImage(s.id);
                },
                child: Container(
                  padding: const EdgeInsets.fromLTRB(5, 4, 11, 4),
                  decoration: BoxDecoration(
                    color: selected
                        ? AppTheme.accentAmber.withValues(alpha: 0.18)
                        : AppTheme.surfaceElevated,
                    borderRadius: BorderRadius.circular(26),
                    border: Border.all(
                      color:
                          selected ? AppTheme.accentAmber : AppTheme.borderHairline,
                    ),
                  ),
                  child: Row(
                    children: [
                      ClipOval(
                        child: SizedBox(
                          width: 38,
                          height: 38,
                          child: _ctrl.storage.blobStore.buildImage(
                            s.cutoutPath,
                            fit: BoxFit.cover,
                            alignment: Alignment.topCenter,
                          ),
                        ),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        s.name.split('·').first.trim(),
                        style: TextStyle(
                          color: selected
                              ? AppTheme.accentAmber
                              : AppTheme.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _MiniChip(
              label: '透视网格',
              selected: _showGrid,
              onTap: () => setState(() => _showGrid = !_showGrid),
            ),
            _MiniChip(
              label: '左右翻转',
              selected: pl.flipX,
              onTap: () => _updateRecipe(
                recipe.copyWith(placement: pl.copyWith(flipX: !pl.flipX)),
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: _reopenInCamera,
              icon: const Icon(Icons.camera_rounded, size: 15),
              label: const Text('带入相机', style: TextStyle(fontSize: 11.5)),
            ),
          ],
        ),
        if (_showGrid)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 4),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: PerspectiveMode.values
                    .map(
                      (m) => _MiniChip(
                        label: m.label,
                        selected: p.mode == m,
                        onTap: () => _updateRecipe(
                          recipe.copyWith(perspective: p.copyWith(mode: m)),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ),
          ),
        _ParamSlider(
          label: '地平线高低',
          valueText: '${(p.horizonY * 100).round()}%',
          value: p.horizonY,
          min: 0.14,
          max: 0.76,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(
              perspective: p.copyWith(
                horizonY: v,
                pitchDeg: PerspectiveEngine.horizonYToPitchDeg(v),
              ),
            ),
          ),
        ),
        _ParamSlider(
          label: '画面倾斜',
          valueText: '${p.rollDeg.toStringAsFixed(1)}°',
          value: p.rollDeg,
          min: -35.0,
          max: 35.0,
          onChanged: (v) => _updateRecipe(
            recipe.copyWith(perspective: p.copyWith(rollDeg: v)),
          ),
        ),
      ],
    );
  }

  Widget _buildAiRelightTab(BlendRecipe recipe) {
    final s = _ctrl.settings;
    final previewPrompt = AiRelightingService.buildLightingAwarePrompt(
      lighting: recipe.lighting,
      basePrompt: s.customRelightPrompt,
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      children: [
        Row(
          children: [
            Icon(
              s.isAiConfigured
                  ? Icons.check_circle_rounded
                  : Icons.info_outline_rounded,
              size: 16,
              color:
                  s.isAiConfigured ? AppTheme.accentMint : AppTheme.accentAmber,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                s.isAiConfigured
                    ? '${s.aiProvider.displayName} (${s.effectiveModel})'
                    : '未配置云端 AI 密钥（可选增强）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(color: AppTheme.textPrimary, fontSize: 12),
              ),
            ),
            TextButton(
              onPressed: () async {
                await AiEngineScreen.push(context, _ctrl);
                if (mounted) setState(() {});
              },
              child: const Text('配置', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppTheme.borderHairline),
          ),
          child: Text(
            previewPrompt,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 11,
              height: 1.35,
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accentAmber,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 11),
                ),
                onPressed: _isRunningAi ? null : _runAiDeepRelight,
                icon: _isRunningAi
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.black,
                        ),
                      )
                    : const Icon(Icons.auto_awesome_rounded, size: 17),
                label: Text(
                  _isRunningAi ? 'AI 重绘中...' : '一键 AI 深度重绘',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
            if (_item.hasAiEnhancement) ...[
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: () {
                  setState(() {
                    _viewMode = _viewMode == _CompareViewMode.compareAi
                        ? _CompareViewMode.liveEdit
                        : _CompareViewMode.compareAi;
                  });
                },
                child: Text(
                  _viewMode == _CompareViewMode.compareAi ? '编辑' : '对比 AI',
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _EditorTabButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final bool accent;
  final VoidCallback onTap;

  const _EditorTabButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.accent = false,
  });

  @override
  Widget build(BuildContext context) {
    final activeColor = accent ? AppTheme.accentMint : AppTheme.accentAmber;
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? activeColor.withValues(alpha: 0.16)
                : AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? activeColor : AppTheme.borderHairline,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected ? activeColor : AppTheme.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  color: selected ? activeColor : AppTheme.textSecondary,
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _MiniChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: selected
                ? AppTheme.accentAmber.withValues(alpha: 0.18)
                : AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? AppTheme.accentAmber : AppTheme.borderHairline,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? AppTheme.accentAmber : AppTheme.textSecondary,
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _ParamSlider extends StatelessWidget {
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  const _ParamSlider({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 29,
      child: Row(
        children: [
          SizedBox(
            width: 66,
            child: Text(
              label,
              style:
                  const TextStyle(color: AppTheme.textSecondary, fontSize: 11.5),
            ),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 2.0,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                onChanged: onChanged,
              ),
            ),
          ),
          SizedBox(
            width: 46,
            child: Text(
              valueText,
              textAlign: TextAlign.right,
              style: const TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
