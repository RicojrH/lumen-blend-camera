import 'package:flutter/material.dart';

import '../../models/blend_recipe.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';
import '../lighting_hud_bar.dart';

/// Minimalist single-row Leica/Halide-style top camera HUD bar.
/// Uses targeted `ValueListenableBuilder`s so live light & perspective telemetry
/// never trigger parent screen rebuilds.
class CameraTopBar extends StatelessWidget {
  final AppController controller;
  final VoidCallback onSelectLiveCamera;
  final VoidCallback onSelectImageMode;
  final VoidCallback onToggleLightSheet;
  final VoidCallback onOpenMoreMenu;

  const CameraTopBar({
    super.key,
    required this.controller,
    required this.onSelectLiveCamera,
    required this.onSelectImageMode,
    required this.onToggleLightSheet,
    required this.onOpenMoreMenu,
  });

  @override
  Widget build(BuildContext context) {
    final isMock = controller.mockSceneMode;

    return Row(
      children: [
        _SourceSegmentPill(
          isImageMode: isMock,
          onSelectCamera: onSelectLiveCamera,
          onSelectImage: onSelectImageMode,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: ListenableBuilder(
                listenable: Listenable.merge([
                  controller.lightingNotifier,
                  controller.perspectiveNotifier,
                ]),
                builder: (context, _) {
                  return LightingHudBar(
                    lighting: controller.lighting,
                    perspective: controller.perspective,
                    onTapTelemetry: onToggleLightSheet,
                    onToggleAutoLight: () {
                      final cur = controller.lighting;
                      if (cur.autoMatchEnabled) {
                        controller.updateLighting(
                          cur.copyWith(autoMatchEnabled: false),
                        );
                      } else {
                        controller.enableAutoLighting();
                      }
                    },
                  );
                },
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        ValueListenableBuilder<PerspectiveState>(
          valueListenable: controller.perspectiveNotifier,
          builder: (context, persp, _) {
            return _CircleHudButton(
              icon: persp.showGrid
                  ? Icons.grid_on_rounded
                  : Icons.grid_off_rounded,
              active: persp.showGrid,
              tooltip: '透视参考线',
              onTap: () => controller.updatePerspective(
                persp.copyWith(showGrid: !persp.showGrid),
              ),
            );
          },
        ),
        const SizedBox(width: 6),
        _CircleHudButton(
          icon: Icons.more_horiz_rounded,
          active: false,
          tooltip: '更多选项与关于',
          onTap: onOpenMoreMenu,
        ),
      ],
    );
  }
}

class _SourceSegmentPill extends StatelessWidget {
  final bool isImageMode;
  final VoidCallback onSelectCamera;
  final VoidCallback onSelectImage;

  const _SourceSegmentPill({
    required this.isImageMode,
    required this.onSelectCamera,
    required this.onSelectImage,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 32,
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: AppTheme.glassDark,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SegmentTab(
            label: '相机',
            selected: !isImageMode,
            accent: AppTheme.accentAmber,
            onTap: onSelectCamera,
          ),
          _SegmentTab(
            label: '实景',
            selected: isImageMode,
            accent: AppTheme.accentCyan,
            onTap: onSelectImage,
          ),
        ],
      ),
    );
  }
}

class _SegmentTab extends StatelessWidget {
  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  const _SegmentTab({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.22) : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? accent : AppTheme.textSecondary,
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _CircleHudButton extends StatelessWidget {
  final IconData icon;
  final bool active;
  final String tooltip;
  final VoidCallback onTap;

  const _CircleHudButton({
    required this.icon,
    required this.active,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: AppTheme.glassDark,
            shape: BoxShape.circle,
            border: Border.all(
              color: active
                  ? AppTheme.accentCyan.withValues(alpha: 0.72)
                  : AppTheme.borderSubtle,
            ),
          ),
          child: Icon(
            icon,
            size: 16,
            color: active ? AppTheme.accentCyan : AppTheme.textPrimary,
          ),
        ),
      ),
    );
  }
}
