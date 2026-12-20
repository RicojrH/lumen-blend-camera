import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/sample_scene.dart';
import '../models/standee_asset.dart';
import '../services/auto_matte_engine.dart';
import '../state/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/checkerboard_painter.dart';

enum _PreviewBackdrop { checkerboard, dark, light, realScene }

/// Ultra-Responsive Interactive Auto-Matting Studio.
/// - Pre-analyzes source image ONCE off-thread via `AutoMatteEngine.prepareSource`.
/// - Live slider & brush previews run via `renderFastPreview` + `ui.decodeImageFromPixels`
///   (ZERO JPEG decoding / ZERO PNG encoding during interactive editing -> <30ms!).
/// - High-res full auto-cropped PNG export runs only on final Save.
class MatteStudioScreen extends StatefulWidget {
  final AppController controller;
  final Uint8List sourceBytes;
  final String initialName;
  final String? overwriteAssetId;

  const MatteStudioScreen({
    super.key,
    required this.controller,
    required this.sourceBytes,
    required this.initialName,
    this.overwriteAssetId,
  });

  @override
  State<MatteStudioScreen> createState() => _MatteStudioScreenState();
}

class _MatteStudioScreenState extends State<MatteStudioScreen> {
  late final TextEditingController _nameCtrl;

  MatteConfig _config = const MatteConfig(
    mode: MatteMode.animeLineAware,
    tolerance: 28.0,
    softness: 16.0,
    featherRadius: 0.8,
    defringeStrength: 0.90,
    edgeShrink: 0,
    removeEnclosedHoles: false,
    autoCrop: false,
  );

  int _activeTab = 0; // 0 = 自动抠图, 1 = 手动精修
  MatteBrushTool _activeTool = MatteBrushTool.none;
  double _brushRadius = 0.038;
  _PreviewBackdrop _backdrop = _PreviewBackdrop.checkerboard;

  final List<MatteStroke> _strokes = [];
  List<Offset> _currentStrokePoints = [];

  MattePreparedSource? _prepared;
  ui.Image? _previewUiImage;
  bool _isPreparing = true;
  bool _isUpdatingPreview = false;
  bool _isSaving = false;
  String? _errorText;
  double _sourceAspect = 0.66;

  Timer? _debounceTimer;
  int _requestToken = 0;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.initialName);
    _prepareAndPreview();
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _previewUiImage?.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _prepareAndPreview() async {
    try {
      final prepared = await AutoMatteEngine.prepareSource(
        inputBytes: widget.sourceBytes,
        maxDimension: 1024,
      );
      if (!mounted) return;
      setState(() {
        _prepared = prepared;
        _sourceAspect = prepared.aspectRatio;
        _isPreparing = false;
      });
      await _runMattePreview();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPreparing = false;
        _errorText = '图像解码失败：$e';
      });
    }
  }

  Future<void> _configureOnnxPathDialog() async {
    final ctrl = TextEditingController(
      text: widget.controller.settings.onnxModelPath,
    );
    int inputSize = widget.controller.settings.onnxInputSize;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          backgroundColor: AppTheme.surfaceDark,
          title: const Text('配置本地 ONNX 模型'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                decoration: const InputDecoration(
                  labelText: '本地 .onnx 文件路径',
                  hintText: '/path/to/rmbg-1.4.onnx',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  ChoiceChip(
                    label: const Text('320px'),
                    selected: inputSize == 320,
                    onSelected: (_) => setModalState(() => inputSize = 320),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('1024px'),
                    selected: inputSize == 1024,
                    onSelected: (_) => setModalState(() => inputSize = 1024),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('应用'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      await widget.controller.updateSettings(
        widget.controller.settings.copyWith(
          onnxModelPath: ctrl.text.trim(),
          onnxInputSize: inputSize,
        ),
      );
      if (mounted) _scheduleMatte(immediate: true);
    }
    ctrl.dispose();
  }

  void _scheduleMatte({bool immediate = false}) {
    _debounceTimer?.cancel();
    if (immediate) {
      _runMattePreview();
    } else {
      // Fast 60ms debounce since fast-preview has zero PNG encoding latency!
      _debounceTimer =
          Timer(const Duration(milliseconds: 60), _runMattePreview);
    }
  }

  Future<ui.Image> _decodeRgbaToUiImage(Uint8List rgba, int w, int h) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      w,
      h,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }

  Future<void> _runMattePreview() async {
    final token = ++_requestToken;
    if (mounted) {
      setState(() {
        _isUpdatingPreview = true;
        _errorText = null;
      });
    }

    try {
      ui.Image decodedImg;
      if (_config.mode == MatteMode.onnxAi) {
        final result = await AutoMatteEngine.processBytes(
          inputBytes: widget.sourceBytes,
          config: _config.copyWith(autoCrop: false),
          strokes: _strokes,
          onnxModelPath: widget.controller.settings.onnxModelPath,
          onnxInputSize: widget.controller.settings.onnxInputSize,
          maxDimension: 1024,
        );
        final codec = await ui.instantiateImageCodec(result.pngBytes);
        final frame = await codec.getNextFrame();
        decodedImg = frame.image;
      } else {
        final prep = _prepared;
        if (prep == null) return;
        final preview = await AutoMatteEngine.renderFastPreview(
          prepared: prep,
          config: _config,
          strokes: _strokes,
        );
        decodedImg = await _decodeRgbaToUiImage(
          preview.rgbaBytes,
          preview.width,
          preview.height,
        );
      }

      if (!mounted || token != _requestToken) {
        decodedImg.dispose();
        return;
      }

      final old = _previewUiImage;
      setState(() {
        _previewUiImage = decodedImg;
        _isUpdatingPreview = false;
      });
      old?.dispose();
    } on OnnxModelNotConfiguredException catch (e) {
      if (!mounted || token != _requestToken) return;
      setState(() {
        _isUpdatingPreview = false;
        _errorText = e.message;
      });
    } catch (e) {
      if (!mounted || token != _requestToken) return;
      setState(() {
        _isUpdatingPreview = false;
        _errorText = '抠图失败：$e';
      });
    }
  }

  Future<void> _saveToLibrary() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    try {
      final finalMatte = await AutoMatteEngine.processBytes(
        inputBytes: widget.sourceBytes,
        config: _config.copyWith(autoCrop: true),
        strokes: _strokes,
        onnxModelPath: widget.controller.settings.onnxModelPath,
        onnxInputSize: widget.controller.settings.onnxInputSize,
        maxDimension: 1800,
      );

      final name =
          _nameCtrl.text.trim().isEmpty ? '二次元立绘' : _nameCtrl.text.trim();
      final StandeeAsset saved = await widget.controller.saveMattedStandee(
        name: name,
        cutoutPngBytes: finalMatte.pngBytes,
        originalBytes: widget.sourceBytes,
        width: finalMatte.width,
        height: finalMatte.height,
        matteMethod: finalMatte.methodUsed,
        overwriteId: widget.overwriteAssetId,
      );
      if (!mounted) return;
      Navigator.of(context).pop(saved);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存立绘失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  void _handleCanvasTapOrDraw(
    Offset localPos,
    Size canvasSize, {
    required bool isEnd,
  }) {
    final nx = (localPos.dx / canvasSize.width).clamp(0.0, 1.0);
    final ny = (localPos.dy / canvasSize.height).clamp(0.0, 1.0);

    if (_activeTool == MatteBrushTool.eyedropper) {
      if (isEnd && _prepared != null) {
        final pickedColor = _prepared!.sampleColorAt(nx, ny);
        setState(() {
          _config = _config.copyWith(
            mode: MatteMode.chromaKey,
            keyColorValue: pickedColor.toARGB32(),
          );
        });
        _scheduleMatte(immediate: true);
      }
      return;
    }

    if (_activeTool == MatteBrushTool.magicWand) {
      if (isEnd) {
        setState(() {
          _strokes.add(
            MatteStroke(
              tool: MatteBrushTool.magicWand,
              points: [Offset(nx, ny)],
              wandTolerance: _config.tolerance,
            ),
          );
        });
        _scheduleMatte(immediate: true);
      }
      return;
    }

    if (_activeTool == MatteBrushTool.erase ||
        _activeTool == MatteBrushTool.restore) {
      setState(() {
        _currentStrokePoints = [..._currentStrokePoints, Offset(nx, ny)];
      });
      if (isEnd && _currentStrokePoints.isNotEmpty) {
        setState(() {
          _strokes.add(
            MatteStroke(
              tool: _activeTool,
              points: List<Offset>.from(_currentStrokePoints),
              radiusNormalized: _brushRadius,
            ),
          );
          _currentStrokePoints = [];
        });
        _scheduleMatte(immediate: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bgObsidian,
      appBar: AppBar(
        title: const Text('立绘抠图'),
        actions: [
          if (_strokes.isNotEmpty)
            IconButton(
              tooltip: '撤销上一笔',
              icon: const Icon(Icons.undo_rounded, size: 20),
              onPressed: () {
                setState(() => _strokes.removeLast());
                _scheduleMatte(immediate: true);
              },
            ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.accentAmber,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              onPressed:
                  (_isSaving || _previewUiImage == null) ? null : _saveToLibrary,
              child: _isSaving
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.black,
                      ),
                    )
                  : const Text(
                      '保存',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // 1. Compact Name & Backdrop Bar
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 36,
                    child: TextField(
                      controller: _nameCtrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        hintText: '立绘名称',
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 0,
                        ),
                        filled: true,
                        fillColor: AppTheme.surfaceDark,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide:
                              const BorderSide(color: AppTheme.borderHairline),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _BackdropStrip(
                  selected: _backdrop,
                  onChanged: (v) => setState(() => _backdrop = v),
                ),
              ],
            ),
          ),

          // 2. Interactive Cutout Preview Canvas
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                child: AspectRatio(
                  aspectRatio: _sourceAspect.clamp(0.42, 1.7),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _buildBackdrop(),
                        _buildInteractiveMatteCanvas(),
                        if (_isPreparing)
                          Container(
                            color: Colors.black45,
                            alignment: Alignment.center,
                            child: const CircularProgressIndicator(
                              color: AppTheme.accentAmber,
                            ),
                          ),
                        if (_isUpdatingPreview && !_isPreparing)
                          const Positioned(
                            right: 10,
                            top: 10,
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppTheme.accentAmber,
                              ),
                            ),
                          ),
                        if (_errorText != null)
                          Container(
                            color: const Color(0xDD080A0F),
                            padding: const EdgeInsets.all(20),
                            alignment: Alignment.center,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.warning_amber_rounded,
                                  color: AppTheme.accentAmber,
                                  size: 32,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  _errorText!,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: AppTheme.textPrimary,
                                    fontSize: 12.5,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    OutlinedButton(
                                      onPressed: _configureOnnxPathDialog,
                                      child: const Text('指定 .onnx 模型'),
                                    ),
                                    FilledButton(
                                      onPressed: () {
                                        setState(() {
                                          _config = _config.copyWith(
                                            mode: MatteMode.animeLineAware,
                                          );
                                        });
                                        _scheduleMatte(immediate: true);
                                      },
                                      child: const Text('改用二次元护线'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),

          // 3. Clean 2-Tab Controls Deck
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
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                    child: Row(
                      children: [
                        _MatteTab(
                          label: '自动抠图',
                          icon: Icons.auto_fix_high_rounded,
                          selected: _activeTab == 0,
                          onTap: () => setState(() => _activeTab = 0),
                        ),
                        const SizedBox(width: 8),
                        _MatteTab(
                          label: '手动精修',
                          icon: Icons.brush_rounded,
                          selected: _activeTab == 1,
                          onTap: () => setState(() => _activeTab = 1),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    height: 196,
                    child: _activeTab == 0
                        ? _buildAutoMatteTab()
                        : _buildManualBrushTab(),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAutoMatteTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: MatteMode.values.map((m) {
              final selected = _config.mode == m;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(m.label),
                  selected: selected,
                  onSelected: (_) {
                    setState(() => _config = _config.copyWith(mode: m));
                    _scheduleMatte(immediate: true);
                  },
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 6),
        if (_config.mode != MatteMode.onnxAi) ...[
          _MatteSlider(
            label: '去背范围',
            valueText: _config.tolerance.round().toString(),
            value: _config.tolerance,
            min: 6,
            max: 90,
            onChanged: (v) {
              setState(() => _config = _config.copyWith(tolerance: v));
              _scheduleMatte();
            },
          ),
          _MatteSlider(
            label: '边缘柔和',
            valueText: _config.softness.round().toString(),
            value: _config.softness,
            min: 2,
            max: 45,
            onChanged: (v) {
              setState(() => _config = _config.copyWith(softness: v));
              _scheduleMatte();
            },
          ),
        ],
        _MatteSlider(
          label: '去白边',
          valueText: '${(_config.defringeStrength * 100).round()}%',
          value: _config.defringeStrength,
          min: 0.0,
          max: 1.0,
          onChanged: (v) {
            setState(() => _config = _config.copyWith(defringeStrength: v));
            _scheduleMatte();
          },
        ),
        _MatteSlider(
          label: '边缘羽化',
          valueText: '${_config.featherRadius.toStringAsFixed(1)}px',
          value: _config.featherRadius,
          min: 0.0,
          max: 3.0,
          onChanged: (v) {
            setState(() => _config = _config.copyWith(featherRadius: v));
            _scheduleMatte();
          },
        ),
        _MatteSlider(
          label: '边缘收缩',
          valueText: '${_config.edgeShrink}px',
          value: _config.edgeShrink.toDouble(),
          min: 0,
          max: 3,
          divisions: 3,
          onChanged: (v) {
            setState(() => _config = _config.copyWith(edgeShrink: v.round()));
            _scheduleMatte();
          },
        ),
        if (_config.mode == MatteMode.animeLineAware)
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            activeThumbColor: AppTheme.accentAmber,
            title: const Text(
              '自动去除手臂/发丝内部纯白镂空',
              style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
            ),
            value: _config.removeEnclosedHoles,
            onChanged: (v) {
              setState(
                  () => _config = _config.copyWith(removeEnclosedHoles: v));
              _scheduleMatte(immediate: true);
            },
          ),
      ],
    );
  }

  Widget _buildManualBrushTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
      children: [
        Row(
          children: [
            _ToolChip(
              icon: Icons.pan_tool_alt_outlined,
              label: '查看',
              selected: _activeTool == MatteBrushTool.none,
              onTap: () => setState(() => _activeTool = MatteBrushTool.none),
            ),
            _ToolChip(
              icon: Icons.cleaning_services_outlined,
              label: '擦除',
              selected: _activeTool == MatteBrushTool.erase,
              onTap: () => setState(() => _activeTool = MatteBrushTool.erase),
            ),
            _ToolChip(
              icon: Icons.brush_rounded,
              label: '恢复',
              selected: _activeTool == MatteBrushTool.restore,
              onTap: () => setState(() => _activeTool = MatteBrushTool.restore),
            ),
            _ToolChip(
              icon: Icons.auto_fix_normal_rounded,
              label: '魔棒',
              selected: _activeTool == MatteBrushTool.magicWand,
              onTap: () =>
                  setState(() => _activeTool = MatteBrushTool.magicWand),
            ),
            _ToolChip(
              icon: Icons.colorize_rounded,
              label: '吸色',
              selected: _activeTool == MatteBrushTool.eyedropper,
              onTap: () =>
                  setState(() => _activeTool = MatteBrushTool.eyedropper),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_activeTool == MatteBrushTool.erase ||
            _activeTool == MatteBrushTool.restore)
          _MatteSlider(
            label: '画笔大小',
            valueText: '${(_brushRadius * 100).round()}%',
            value: _brushRadius,
            min: 0.012,
            max: 0.12,
            onChanged: (v) => setState(() => _brushRadius = v),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              _activeTool == MatteBrushTool.none
                  ? '双指可缩放查看发丝与白边细节'
                  : _activeTool == MatteBrushTool.magicWand
                      ? '轻点画面任意封闭纯白区域，一键精准去洞'
                      : '轻点背景任意颜色，按该色系全局去背',
              style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
          ),
        const SizedBox(height: 8),
        if (_strokes.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () {
                setState(() => _strokes.clear());
                _scheduleMatte(immediate: true);
              },
              icon: const Icon(Icons.delete_sweep_outlined, size: 16),
              label: Text('清空手动笔迹 (${_strokes.length})'),
            ),
          ),
      ],
    );
  }

  Widget _buildBackdrop() {
    switch (_backdrop) {
      case _PreviewBackdrop.checkerboard:
        return const CustomPaint(painter: CheckerboardPainter(cellSize: 12));
      case _PreviewBackdrop.dark:
        return Container(color: const Color(0xFF141821));
      case _PreviewBackdrop.light:
        return Container(color: const Color(0xFFEAEEF5));
      case _PreviewBackdrop.realScene:
        return Image.asset(
          SampleScene.builtInScenes.first.assetPath,
          fit: BoxFit.cover,
        );
    }
  }

  Widget _buildInteractiveMatteCanvas() {
    final imgUi = _previewUiImage;
    if (imgUi == null) return const SizedBox.shrink();

    final previewWidget = RawImage(
      image: imgUi,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.medium,
    );

    if (_activeTool == MatteBrushTool.none) {
      return InteractiveViewer(
        minScale: 1.0,
        maxScale: 5.0,
        child: previewWidget,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) =>
              _handleCanvasTapOrDraw(d.localPosition, size, isEnd: true),
          onPanStart: (d) =>
              _handleCanvasTapOrDraw(d.localPosition, size, isEnd: false),
          onPanUpdate: (d) =>
              _handleCanvasTapOrDraw(d.localPosition, size, isEnd: false),
          onPanEnd: (_) {
            if (_currentStrokePoints.isNotEmpty) {
              _handleCanvasTapOrDraw(
                Offset(
                  _currentStrokePoints.last.dx * size.width,
                  _currentStrokePoints.last.dy * size.height,
                ),
                size,
                isEnd: true,
              );
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              previewWidget,
              if (_currentStrokePoints.isNotEmpty)
                CustomPaint(
                  painter: _LiveStrokeOverlayPainter(
                    points: _currentStrokePoints,
                    radiusNorm: _brushRadius,
                    isRestore: _activeTool == MatteBrushTool.restore,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _BackdropStrip extends StatelessWidget {
  final _PreviewBackdrop selected;
  final ValueChanged<_PreviewBackdrop> onChanged;

  const _BackdropStrip({required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    const items = [
      (_PreviewBackdrop.checkerboard, Icons.grid_4x4_rounded),
      (_PreviewBackdrop.dark, Icons.dark_mode_rounded),
      (_PreviewBackdrop.light, Icons.light_mode_rounded),
      (_PreviewBackdrop.realScene, Icons.landscape_rounded),
    ];
    return Container(
      height: 36,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: AppTheme.surfaceDark,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.borderHairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: items.map((entry) {
          final active = entry.$1 == selected;
          return GestureDetector(
            onTap: () => onChanged(entry.$1),
            child: Container(
              width: 32,
              height: 30,
              decoration: BoxDecoration(
                color: active
                    ? AppTheme.accentAmber.withValues(alpha: 0.22)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                entry.$2,
                size: 15,
                color: active ? AppTheme.accentAmber : AppTheme.textSecondary,
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

class _MatteTab extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _MatteTab({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? AppTheme.accentAmber.withValues(alpha: 0.16)
                : AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? AppTheme.accentAmber : AppTheme.borderHairline,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected ? AppTheme.accentAmber : AppTheme.textSecondary,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: selected ? AppTheme.accentAmber : AppTheme.textSecondary,
                  fontSize: 12,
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

class _ToolChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ToolChip({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 2.5),
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? AppTheme.accentCyan.withValues(alpha: 0.18)
                : AppTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? AppTheme.accentCyan : AppTheme.borderHairline,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? AppTheme.accentCyan : AppTheme.textSecondary,
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(
                  color: selected ? AppTheme.accentCyan : AppTheme.textSecondary,
                  fontSize: 10.5,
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

class _MatteSlider extends StatelessWidget {
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double> onChanged;

  const _MatteSlider({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 29,
      child: Row(
        children: [
          SizedBox(
            width: 58,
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
                divisions: divisions,
                onChanged: onChanged,
              ),
            ),
          ),
          SizedBox(
            width: 40,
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

class _LiveStrokeOverlayPainter extends CustomPainter {
  final List<Offset> points;
  final double radiusNorm;
  final bool isRestore;

  const _LiveStrokeOverlayPainter({
    required this.points,
    required this.radiusNorm,
    required this.isRestore,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final radiusPx =
        (radiusNorm * (size.width < size.height ? size.width : size.height))
            .clamp(4.0, 80.0);
    final paint = Paint()
      ..color = (isRestore ? AppTheme.accentMint : AppTheme.accentRose)
          .withValues(alpha: 0.45)
      ..strokeWidth = radiusPx * 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    if (points.length == 1) {
      canvas.drawCircle(
        Offset(points.first.dx * size.width, points.first.dy * size.height),
        radiusPx,
        paint..style = PaintingStyle.fill,
      );
      return;
    }

    final path = Path()
      ..moveTo(points.first.dx * size.width, points.first.dy * size.height);
    for (int i = 1; i < points.length; i++) {
      path.lineTo(points[i].dx * size.width, points[i].dy * size.height);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _LiveStrokeOverlayPainter oldDelegate) =>
      oldDelegate.points.length != points.length ||
      oldDelegate.radiusNorm != radiusNorm ||
      oldDelegate.isRestore != isRestore;
}
