import 'dart:async';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../models/blend_recipe.dart';
import '../models/sample_scene.dart';
import '../services/lighting_probe_service.dart';
import '../services/perspective_engine.dart';
import '../state/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/author_info_sheet.dart';
import '../widgets/camera/camera_bottom_deck.dart';
import '../widgets/camera/camera_top_bar.dart';
import '../widgets/camera/quick_lighting_sheet.dart';
import '../widgets/camera/scene_picker_bar.dart';
import '../widgets/harmonized_standee_view.dart';
import '../widgets/interactive_horizon_overlay.dart';
import '../widgets/perspective_grid_painter.dart';
import 'ai_engine_screen.dart';
import 'asset_library_screen.dart';
import 'gallery_screen.dart';
import 'photo_editor_screen.dart';

/// Real-time Viewfinder Camera Screen (Main Interface).
///
/// Performance architecture:
/// - High-frequency interactive layers (standee, shadow, perspective grid, horizon gizmo)
///   listen exclusively to fine-grained `ValueNotifier`s -> 60/120fps zero-jank framing.
/// - Zero background decoding on drag: local lighting & ground bounce re-probe in <0.3ms.
/// - Exact WYSIWYG `viewportAspectRatio` mapping passed to `captureAndBlend`.
class CameraBlendScreen extends StatefulWidget {
  final AppController controller;

  const CameraBlendScreen({super.key, required this.controller});

  @override
  State<CameraBlendScreen> createState() => _CameraBlendScreenState();
}

class _CameraBlendScreenState extends State<CameraBlendScreen>
    with WidgetsBindingObserver {
  final PerspectiveEngine _perspectiveEngine = PerspectiveEngine();
  final ImagePicker _imagePicker = ImagePicker();

  final ValueNotifier<bool> _isDraggingNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _isAdjustingHorizonNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<bool> _isComparingOriginalNotifier =
      ValueNotifier<bool>(false);

  List<CameraDescription> _cameras = [];
  int _cameraIndex = 0;
  CameraController? _cameraController;
  bool _cameraInitializing = false;
  bool _cameraReady = false;
  String? _cameraError;
  Timer? _webVideoProbeTimer;

  DateTime _lastProbeTime = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isProbingFrame = false;

  bool _isCapturing = false;
  bool _flashVisible = false;
  bool _showLightSheet = false;
  bool _showScenePicker = false;

  Size _lastViewportSize = const Size(390, 844);

  // Gesture baseline
  double _gestureStartScale = 1.0;
  double _gestureStartRot = 0.0;
  Offset _gestureStartAnchor = const Offset(0.5, 0.85);
  Offset _gestureStartFocal = Offset.zero;

  AppController get _ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ctrl.addListener(_onStructuralChange);
    _initSensors();
    if (!_ctrl.mockSceneMode) {
      _initLiveCamera();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ctrl.removeListener(_onStructuralChange);
    _perspectiveEngine.stopListening();
    _disposeCamera();
    _isDraggingNotifier.dispose();
    _isAdjustingHorizonNotifier.dispose();
    _isComparingOriginalNotifier.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_ctrl.mockSceneMode) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _disposeCamera();
    } else if (state == AppLifecycleState.resumed) {
      _initLiveCamera();
    }
  }

  void _onStructuralChange() {
    if (mounted) setState(() {});
  }

  void _initSensors() {
    _perspectiveEngine.startListening(
      onUpdate: (pitchDeg, rollDeg, horizonY) {
        if (!_ctrl.perspective.sensorSyncEnabled || _ctrl.mockSceneMode) return;
        _ctrl.updatePerspective(
          _ctrl.perspective.copyWith(
            pitchDeg: pitchDeg,
            rollDeg: rollDeg,
            horizonY: horizonY,
          ),
        );
      },
    );
  }

  Future<void> _initLiveCamera() async {
    if (!_ctrl.supportsLiveCamera) {
      await _ctrl.setMockSceneMode(true);
      return;
    }
    if (_cameraInitializing) return;
    setState(() {
      _cameraInitializing = true;
      _cameraError = null;
    });

    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        if (!mounted) return;
        setState(() {
          _cameraInitializing = false;
          _cameraReady = false;
          _cameraError = '未检测到可用摄像头，已自动切换至实景模式';
        });
        await _ctrl.setMockSceneMode(true);
        return;
      }
      final backIdx = _cameras.indexWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
      );
      if (backIdx >= 0 && _cameraIndex == 0) {
        _cameraIndex = backIdx;
      }
      await _startCameraController(_cameras[_cameraIndex % _cameras.length]);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _cameraInitializing = false;
        _cameraReady = false;
        _cameraError = '无法获取摄像头权限，请允许权限后重试或切换「实景」模式';
      });
      if (kIsWeb) {
        await _ctrl.setMockSceneMode(true);
      }
    }
  }

  Future<void> _startCameraController(CameraDescription desc) async {
    await _disposeCamera();
    final cam = CameraController(
      desc,
      ResolutionPreset.high,
      enableAudio: false,
      imageFormatGroup: (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS)
          ? ImageFormatGroup.bgra8888
          : ImageFormatGroup.yuv420,
    );
    try {
      await cam.initialize();
      if (!kIsWeb && _ctrl.isMobilePlatform) {
        try {
          await cam.startImageStream(_onCameraStreamFrame);
        } catch (e) {
          debugPrint('ImageStream unavailable: $e');
        }
      } else if (kIsWeb) {
        _startWebVideoLightingTimer();
      }

      if (!mounted) {
        await cam.dispose();
        return;
      }
      setState(() {
        _cameraController = cam;
        _cameraReady = true;
        _cameraInitializing = false;
        _cameraError = null;
      });
    } catch (_) {
      await cam.dispose();
      if (!mounted) return;
      setState(() {
        _cameraReady = false;
        _cameraInitializing = false;
        _cameraError = '相机启动失败，请检查权限后重试';
      });
    }
  }

  void _startWebVideoLightingTimer() {
    _webVideoProbeTimer?.cancel();
    _webVideoProbeTimer = Timer.periodic(
      const Duration(milliseconds: 700),
      (_) {
        if (!mounted ||
            _ctrl.mockSceneMode ||
            !_cameraReady ||
            !_ctrl.lighting.autoMatchEnabled) {
          return;
        }
        final rgb = _ctrl.storage.blobStore
            .sampleWebVideoRgbGrid(LightingProbeService.gridSize);
        if (rgb != null) {
          final probed = LightingProbeService.analyzeRgbBytesGrid(
            rgb,
            anchorX: _ctrl.placement.anchorX,
            anchorY: _ctrl.placement.anchorY,
            base: _ctrl.lighting,
          );
          _ctrl.applyProbedLighting(probed, smoothing: 0.32);
        }
      },
    );
  }

  Future<void> _disposeCamera() async {
    _webVideoProbeTimer?.cancel();
    _webVideoProbeTimer = null;
    final cam = _cameraController;
    _cameraController = null;
    _cameraReady = false;
    if (cam != null) {
      try {
        if (!kIsWeb && cam.value.isStreamingImages) {
          await cam.stopImageStream();
        }
      } catch (_) {}
      try {
        await cam.dispose();
      } catch (_) {}
    }
  }

  void _onCameraStreamFrame(CameraImage frame) {
    if (!_ctrl.lighting.autoMatchEnabled || _isProbingFrame) return;
    final now = DateTime.now();
    if (now.difference(_lastProbeTime).inMilliseconds < 600) return;

    _lastProbeTime = now;
    _isProbingFrame = true;
    try {
      final probed = LightingProbeService.analyzeCameraImage(
        frame,
        anchorX: _ctrl.placement.anchorX,
        anchorY: _ctrl.placement.anchorY,
        base: _ctrl.lighting,
      );
      _ctrl.applyProbedLighting(probed, smoothing: 0.28);
    } finally {
      _isProbingFrame = false;
    }
  }

  Future<void> _switchToLiveCamera() async {
    setState(() => _showScenePicker = false);
    if (!_ctrl.mockSceneMode && _cameraReady) return;
    await _ctrl.setMockSceneMode(false);
    await _initLiveCamera();
  }

  Future<void> _switchToImageMode() async {
    if (!_ctrl.mockSceneMode) {
      await _disposeCamera();
      await _ctrl.setMockSceneMode(true);
      if (mounted) {
        setState(() {
          _showScenePicker = true;
          _showLightSheet = false;
        });
      }
    } else {
      setState(() {
        _showScenePicker = !_showScenePicker;
        _showLightSheet = false;
      });
    }
  }

  Future<void> _switchCameraLens() async {
    if (_ctrl.mockSceneMode || _cameras.length < 2) return;
    _cameraIndex = (_cameraIndex + 1) % _cameras.length;
    await _startCameraController(_cameras[_cameraIndex]);
  }

  Future<void> _pickCustomBackgroundPhoto() async {
    try {
      final picked = await _imagePicker.pickImage(source: ImageSource.gallery);
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      await _disposeCamera();
      await _ctrl.setCustomMockBackgroundBytes(bytes);
      if (mounted) setState(() => _showScenePicker = false);
    } catch (e) {
      if (!mounted) return;
      _showToast('导入背景照片失败：$e');
    }
  }

  Future<void> _handleShutterCapture() async {
    if (_isCapturing) return;
    if (_ctrl.activeStandee == null) {
      _showToast('请先在右下角「素材」中添加立绘');
      return;
    }

    setState(() {
      _isCapturing = true;
      _flashVisible = true;
    });
    Future.delayed(const Duration(milliseconds: 120), () {
      if (mounted) setState(() => _flashVisible = false);
    });

    try {
      late final Uint8List bytes;
      if (_ctrl.mockSceneMode) {
        bytes = await _ctrl.readCurrentMockBackgroundBytes();
      } else {
        final cam = _cameraController;
        if (cam == null || !_cameraReady || !cam.value.isInitialized) {
          throw Exception('实时相机尚未就绪，可切换左上角「实景」模式拍摄');
        }
        if (!kIsWeb && cam.value.isStreamingImages) {
          await cam.stopImageStream();
        }
        final xfile = await cam.takePicture();
        bytes = await xfile.readAsBytes();
        if (mounted &&
            !_ctrl.mockSceneMode &&
            !kIsWeb &&
            _ctrl.isMobilePlatform) {
          try {
            await cam.startImageStream(_onCameraStreamFrame);
          } catch (_) {}
        }
      }

      final viewportAspect = _lastViewportSize.height > 1
          ? _lastViewportSize.width / _lastViewportSize.height
          : null;

      final item = await _ctrl.captureAndBlend(
        backgroundBytes: bytes,
        viewportAspectRatio: viewportAspect,
      );
      if (!mounted) return;

      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 3),
          margin: const EdgeInsets.fromLTRB(14, 0, 14, 118),
          content: Text('已保存溶图：${item.title}'),
          action: SnackBarAction(
            label: '查看精修',
            textColor: AppTheme.accentAmber,
            onPressed: () {
              ScaffoldMessenger.of(context).clearSnackBars();
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => PhotoEditorScreen(
                    controller: _ctrl,
                    initialItem: item,
                  ),
                ),
              );
            },
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      _showToast('溶图失败：$e');
    } finally {
      if (mounted) setState(() => _isCapturing = false);
    }
  }

  void _restoreAutoHorizon() {
    if (_ctrl.mockSceneMode) {
      final def = _ctrl.activeSampleScene.defaultPerspective;
      _ctrl.updatePerspective(
        _ctrl.perspective.copyWith(
          horizonY: def.horizonY,
          vanishingX: def.vanishingX,
          pitchDeg: def.pitchDeg,
          rollDeg: 0.0,
          quadCorners: PerspectiveState.defaultQuadCorners,
          sensorSyncEnabled: true,
        ),
      );
    } else {
      _ctrl.updatePerspective(
        _ctrl.perspective.copyWith(
          vanishingX: 0.50,
          rollDeg: 0.0,
          quadCorners: PerspectiveState.defaultQuadCorners,
          sensorSyncEnabled: true,
        ),
      );
      _initSensors();
    }
    _showToast('已恢复自动水平参考');
  }

  void _openMoreSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surfaceDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: ValueListenableBuilder<PlacementTransform>(
            valueListenable: _ctrl.placementNotifier,
            builder: (_, pl, __) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(top: 10, bottom: 8),
                    decoration: BoxDecoration(
                      color: AppTheme.borderSubtle,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  SwitchListTile(
                    dense: true,
                    activeThumbColor: AppTheme.accentAmber,
                    secondary: const Icon(
                      Icons.straighten_rounded,
                      color: AppTheme.accentAmber,
                      size: 20,
                    ),
                    title: const Text(
                      '透视近大远小',
                      style: TextStyle(fontSize: 14),
                    ),
                    subtitle: const Text(
                      '前后移动人物时自动匹配景深比例',
                      style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                    ),
                    value: pl.lockToPerspectiveScale,
                    onChanged: (v) => _ctrl.updatePlacement(
                      pl.copyWith(lockToPerspectiveScale: v),
                    ),
                  ),
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.add_photo_alternate_outlined, size: 20),
                    title: const Text('导入本地实景照片', style: TextStyle(fontSize: 14)),
                    onTap: () {
                      Navigator.pop(ctx);
                      _pickCustomBackgroundPhoto();
                    },
                  ),
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.refresh_rounded, size: 20),
                    title: const Text('重置构图与光影', style: TextStyle(fontSize: 14)),
                    onTap: () {
                      Navigator.pop(ctx);
                      _ctrl.resetPlacement();
                      _ctrl.enableAutoLighting();
                      _restoreAutoHorizon();
                    },
                  ),
                  ListTile(
                    dense: true,
                    leading: const Icon(
                      Icons.auto_awesome_rounded,
                      size: 20,
                      color: AppTheme.accentCyan,
                    ),
                    title: const Text('AI 精修引擎配置', style: TextStyle(fontSize: 14)),
                    onTap: () {
                      Navigator.pop(ctx);
                      AiEngineScreen.push(context, _ctrl);
                    },
                  ),
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.info_outline_rounded, size: 20),
                    title: const Text('关于 LumenBlend · 作者', style: TextStyle(fontSize: 14)),
                    onTap: () {
                      Navigator.pop(ctx);
                      AuthorInfoSheet.show(context, _ctrl);
                    },
                  ),
                  const SizedBox(height: 8),
                ],
              );
            },
          ),
        );
      },
    );
  }

  void _openGallery() {
    ScaffoldMessenger.of(context).clearSnackBars();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GalleryScreen(controller: _ctrl),
      ),
    );
  }

  void _openAssetLibrary() {
    ScaffoldMessenger.of(context).clearSnackBars();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AssetLibraryScreen(controller: _ctrl),
      ),
    );
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        margin: const EdgeInsets.fromLTRB(14, 0, 14, 118),
        content: Text(message),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Full-Bleed 60/120fps Interactive Viewfinder Stage
          LayoutBuilder(
            builder: (context, constraints) {
              final viewportSize =
                  Size(constraints.maxWidth, constraints.maxHeight);
              _lastViewportSize = viewportSize;

              return Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (_showLightSheet || _showScenePicker) {
                        setState(() {
                          _showLightSheet = false;
                          _showScenePicker = false;
                        });
                      }
                    },
                    onScaleStart: (details) {
                      final pl = _ctrl.placement;
                      _gestureStartScale = pl.userScale;
                      _gestureStartRot = pl.rotationRad;
                      _gestureStartAnchor = Offset(pl.anchorX, pl.anchorY);
                      _gestureStartFocal = details.focalPoint;
                      _isDraggingNotifier.value = true;
                    },
                    onScaleUpdate: (details) {
                      final delta = details.focalPoint - _gestureStartFocal;
                      final nextX = (_gestureStartAnchor.dx +
                              delta.dx / viewportSize.width)
                          .clamp(0.05, 0.95);
                      final minY =
                          (_ctrl.perspective.horizonY + 0.04).clamp(0.18, 0.80);
                      final nextY = (_gestureStartAnchor.dy +
                              delta.dy / viewportSize.height)
                          .clamp(minY, 0.98);
                      final nextScale =
                          (_gestureStartScale * details.scale).clamp(0.28, 2.5);
                      final nextRot = details.pointerCount >= 2
                          ? (_gestureStartRot + details.rotation)
                              .clamp(-1.4, 1.4)
                          : _ctrl.placement.rotationRad;

                      _ctrl.updatePlacement(
                        _ctrl.placement.copyWith(
                          anchorX: nextX,
                          anchorY: nextY,
                          userScale: nextScale,
                          rotationRad: nextRot,
                        ),
                      );
                      // Real-time local light & floor-bounce adaptation (<0.3ms!)
                      _ctrl.reProbeMockBackgroundFast();
                    },
                    onScaleEnd: (_) {
                      _isDraggingNotifier.value = false;
                      _ctrl.reProbeMockBackgroundFast();
                    },
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // Static camera / scene background feed
                        _buildBackgroundFeed(),

                        // Perspective Grid (repaints ONLY when perspective/placement/drag changes)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: ListenableBuilder(
                              listenable: Listenable.merge([
                                _ctrl.perspectiveNotifier,
                                _ctrl.placementNotifier,
                                _ctrl.lightingNotifier,
                                _isDraggingNotifier,
                                _isAdjustingHorizonNotifier,
                              ]),
                              builder: (_, __) {
                                return CustomPaint(
                                  painter: PerspectiveGridPainter(
                                    perspective: _ctrl.perspective,
                                    placement: _ctrl.placement,
                                    lighting: _ctrl.lighting,
                                    highlightPlacement:
                                        _isDraggingNotifier.value,
                                    highlightHorizon:
                                        _isAdjustingHorizonNotifier.value,
                                  ),
                                );
                              },
                            ),
                          ),
                        ),

                        // GPU-Harmonized Standee + Multiplicative Grounded Shadow
                        Positioned.fill(
                          child: IgnorePointer(
                            child: ListenableBuilder(
                              listenable: Listenable.merge([
                                _ctrl.activeStandeeImageNotifier,
                                _ctrl.placementNotifier,
                                _ctrl.perspectiveNotifier,
                                _ctrl.lightingNotifier,
                                _isComparingOriginalNotifier,
                              ]),
                              builder: (_, __) {
                                final ui.Image? standeeImg =
                                    _ctrl.activeStandeeImageNotifier.value;
                                if (standeeImg == null ||
                                    _isComparingOriginalNotifier.value) {
                                  return const SizedBox.shrink();
                                }
                                return HarmonizedStandeeView(
                                  standeeImage: standeeImg,
                                  shaderProgram: _ctrl.harmonizeProgram,
                                  viewportSize: viewportSize,
                                  placement: _ctrl.placement,
                                  perspective: _ctrl.perspective,
                                  lighting: _ctrl.lighting,
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // On-Canvas Interactive Horizon & 4-Corner Perspective Gizmo
                  Positioned.fill(
                    child: ValueListenableBuilder<PerspectiveState>(
                      valueListenable: _ctrl.perspectiveNotifier,
                      builder: (_, persp, __) {
                        return InteractiveHorizonOverlay(
                          perspective: persp,
                          onChanged: _ctrl.updatePerspective,
                          onRestoreAutoHorizon: _restoreAutoHorizon,
                          onActiveChanged: (active) {
                            _isAdjustingHorizonNotifier.value = active;
                          },
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          ),

          // 2. Minimalist Top HUD Bar + Optional Scene Picker Drawer
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CameraTopBar(
                      controller: _ctrl,
                      onSelectLiveCamera: _switchToLiveCamera,
                      onSelectImageMode: _switchToImageMode,
                      onToggleLightSheet: () => setState(() {
                        _showLightSheet = !_showLightSheet;
                        _showScenePicker = false;
                      }),
                      onOpenMoreMenu: _openMoreSheet,
                    ),
                    if (_showScenePicker && _ctrl.mockSceneMode)
                      ScenePickerBar(
                        controller: _ctrl,
                        onPickCustomPhoto: _pickCustomBackgroundPhoto,
                        onSelectSampleScene: (SampleScene scene) async {
                          await _ctrl.selectSampleScene(scene);
                          if (mounted) setState(() => _showScenePicker = false);
                        },
                      ),
                  ],
                ),
              ),
            ),
          ),

          // 3. Minimalist Bottom Deck (Collapsible Lighting Drawer + Standee Strip + Shutter)
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Color(0x9E080A0F),
                    Color(0xEB080A0F),
                  ],
                ),
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_showLightSheet)
                      QuickLightingSheet(
                        controller: _ctrl,
                        onClose: () => setState(() => _showLightSheet = false),
                      ),
                    CameraBottomDeck(
                      controller: _ctrl,
                      showLightSheet: _showLightSheet,
                      isCapturing: _isCapturing,
                      canSwitchLens:
                          !_ctrl.mockSceneMode && _cameras.length > 1,
                      onToggleLightSheet: () => setState(() {
                        _showLightSheet = !_showLightSheet;
                        _showScenePicker = false;
                      }),
                      onCompareHoldChanged: (holding) {
                        _isComparingOriginalNotifier.value = holding;
                      },
                      onRestoreAutoHorizon: _restoreAutoHorizon,
                      onShutterPressed: _handleShutterCapture,
                      onOpenGallery: _openGallery,
                      onOpenAssetLibrary: _openAssetLibrary,
                      onSwitchLens: _switchCameraLens,
                    ),
                  ],
                ),
              ),
            ),
          ),

          // 4. Subtle Shutter Capture Flash
          if (_flashVisible)
            IgnorePointer(
              child: Container(color: Colors.white.withValues(alpha: 0.65)),
            ),
        ],
      ),
    );
  }

  Widget _buildBackgroundFeed() {
    if (_ctrl.mockSceneMode) {
      if (_ctrl.customBackgroundPath != null &&
          _ctrl.storage.blobStore.existsSync(_ctrl.customBackgroundPath!)) {
        return _ctrl.storage.blobStore.buildImage(
          _ctrl.customBackgroundPath!,
          fit: BoxFit.cover,
        );
      }
      return Image.asset(
        _ctrl.activeSampleScene.assetPath,
        fit: BoxFit.cover,
      );
    }

    if (_cameraReady &&
        _cameraController != null &&
        _cameraController!.value.isInitialized) {
      final pSize = _cameraController!.value.previewSize;
      final double previewW = pSize == null
          ? 1080
          : (kIsWeb ? pSize.width : pSize.height);
      final double previewH = pSize == null
          ? 1920
          : (kIsWeb ? pSize.height : pSize.width);

      return FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: previewW,
          height: previewH,
          child: CameraPreview(_cameraController!),
        ),
      );
    }

    return Container(
      color: AppTheme.bgObsidian,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_cameraInitializing)
            const CircularProgressIndicator(color: AppTheme.accentAmber)
          else
            const Icon(
              Icons.videocam_off_outlined,
              size: 42,
              color: AppTheme.textMuted,
            ),
          const SizedBox(height: 12),
          Text(
            _cameraInitializing
                ? '正在开启实时摄像头...'
                : (_cameraError ?? '等待开启摄像头权限'),
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12.5,
              height: 1.45,
            ),
          ),
          if (!_cameraInitializing) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accentAmber,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: _initLiveCamera,
                  icon: const Icon(Icons.videocam_rounded, size: 17),
                  label: const Text(
                    '重试相机',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _switchToImageMode,
                  icon: const Icon(Icons.photo_outlined, size: 17),
                  label: const Text('使用实景图'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
