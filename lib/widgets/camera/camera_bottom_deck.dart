import 'package:flutter/material.dart';

import '../../models/blend_recipe.dart';
import '../../models/standee_asset.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';

/// Minimalist bottom camera deck:
/// 1. Lightweight contextual action row (Perspective mode chips when grid is ON,
///    or 3 subtle quick pills: 光影 / 翻转 / 长按原图)
/// 2. Crisp A-SOUL / custom standee avatar selector strip
/// 3. Tactile pro shutter row (Gallery · Shutter · Lens/Library)
class CameraBottomDeck extends StatelessWidget {
  final AppController controller;
  final bool showLightSheet;
  final bool isCapturing;
  final bool canSwitchLens;
  final VoidCallback onToggleLightSheet;
  final ValueChanged<bool> onCompareHoldChanged;
  final VoidCallback onRestoreAutoHorizon;
  final VoidCallback onShutterPressed;
  final VoidCallback onOpenGallery;
  final VoidCallback onOpenAssetLibrary;
  final VoidCallback onSwitchLens;

  const CameraBottomDeck({
    super.key,
    required this.controller,
    required this.showLightSheet,
    required this.isCapturing,
    required this.canSwitchLens,
    required this.onToggleLightSheet,
    required this.onCompareHoldChanged,
    required this.onRestoreAutoHorizon,
    required this.onShutterPressed,
    required this.onOpenGallery,
    required this.onOpenAssetLibrary,
    required this.onSwitchLens,
  });

  @override
  Widget build(BuildContext context) {
    final activeStandee = controller.activeStandee;
    final latestGallery =
        controller.gallery.isNotEmpty ? controller.gallery.first : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Contextual quick strip (no clutter!)
        _buildQuickActionStrip(),
        const SizedBox(height: 8),

        // Standee avatar carousel
        _StandeeStrip(
          controller: controller,
          activeStandee: activeStandee,
          onOpenLibrary: onOpenAssetLibrary,
        ),
        const SizedBox(height: 12),

        // Tactile camera shutter bar
        Padding(
          padding: const EdgeInsets.fromLTRB(26, 0, 26, 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _DeckThumbButton(
                controller: controller,
                label: '图库',
                badgeCount: controller.gallery.length,
                imagePath: latestGallery?.displayPath,
                fallbackIcon: Icons.photo_library_outlined,
                onTap: onOpenGallery,
              ),
              _ShutterButton(
                isCapturing: isCapturing,
                onTap: onShutterPressed,
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (canSwitchLens) ...[
                    GestureDetector(
                      onTap: onSwitchLens,
                      child: Container(
                        width: 38,
                        height: 38,
                        margin: const EdgeInsets.only(right: 10),
                        decoration: BoxDecoration(
                          color: AppTheme.glassDark,
                          shape: BoxShape.circle,
                          border: Border.all(color: AppTheme.borderSubtle),
                        ),
                        child: const Icon(
                          Icons.cameraswitch_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                      ),
                    ),
                  ],
                  _DeckThumbButton(
                    controller: controller,
                    label: '素材',
                    imagePath: activeStandee?.cutoutPath,
                    fallbackIcon: Icons.face_retouching_natural_rounded,
                    accentBorder: true,
                    onTap: onOpenAssetLibrary,
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildQuickActionStrip() {
    return ListenableBuilder(
      listenable: Listenable.merge([
        controller.perspectiveNotifier,
        controller.placementNotifier,
      ]),
      builder: (context, _) {
        final p = controller.perspective;
        final pl = controller.placement;

        if (p.showGrid && !showLightSheet) {
          const shortLabels = <PerspectiveMode, String>{
            PerspectiveMode.onePointFloor: '一点',
            PerspectiveMode.twoPointCorner: '两点',
            PerspectiveMode.fourCornerPlane: '四角',
            PerspectiveMode.simpleHorizon: '水平',
          };
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ...PerspectiveMode.values.map((mode) {
                  final selected = p.mode == mode;
                  return Padding(
                    padding: const EdgeInsets.only(right: 5),
                    child: _QuickPill(
                      label: shortLabels[mode] ?? mode.label,
                      active: selected,
                      activeColor: AppTheme.accentCyan,
                      onTap: () => controller.updatePerspective(
                        p.copyWith(mode: mode),
                      ),
                    ),
                  );
                }),
                _QuickPill(
                  icon: Icons.my_location_rounded,
                  label: '复位',
                  active: p.sensorSyncEnabled,
                  activeColor: AppTheme.accentMint,
                  onTap: onRestoreAutoHorizon,
                ),
              ],
            ),
          );
        }

        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _QuickPill(
              icon: Icons.wb_sunny_outlined,
              label: '光影',
              active: showLightSheet,
              activeColor: AppTheme.accentAmber,
              onTap: onToggleLightSheet,
            ),
            const SizedBox(width: 8),
            _QuickPill(
              icon: Icons.flip_rounded,
              label: '翻转',
              active: pl.flipX,
              activeColor: AppTheme.accentAmber,
              onTap: () => controller.updatePlacement(
                pl.copyWith(flipX: !pl.flipX),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTapDown: (_) => onCompareHoldChanged(true),
              onTapUp: (_) => onCompareHoldChanged(false),
              onTapCancel: () => onCompareHoldChanged(false),
              child: const _QuickPillVisual(
                icon: Icons.visibility_outlined,
                label: '按住对比',
                active: false,
                activeColor: AppTheme.accentCyan,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _QuickPill extends StatelessWidget {
  final IconData? icon;
  final String label;
  final bool active;
  final Color activeColor;
  final VoidCallback onTap;

  const _QuickPill({
    this.icon,
    required this.label,
    required this.active,
    required this.activeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: _QuickPillVisual(
        icon: icon,
        label: label,
        active: active,
        activeColor: activeColor,
      ),
    );
  }
}

class _QuickPillVisual extends StatelessWidget {
  final IconData? icon;
  final String label;
  final bool active;
  final Color activeColor;

  const _QuickPillVisual({
    this.icon,
    required this.label,
    required this.active,
    required this.activeColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: active ? activeColor.withValues(alpha: 0.20) : AppTheme.glassDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: active ? activeColor.withValues(alpha: 0.8) : AppTheme.borderHairline,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: 13,
              color: active ? activeColor : AppTheme.textSecondary,
            ),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              color: active ? activeColor : AppTheme.textPrimary,
              fontSize: 11,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _StandeeStrip extends StatelessWidget {
  final AppController controller;
  final StandeeAsset? activeStandee;
  final VoidCallback onOpenLibrary;

  const _StandeeStrip({
    required this.controller,
    required this.activeStandee,
    required this.onOpenLibrary,
  });

  @override
  Widget build(BuildContext context) {
    final items = controller.standees;
    if (items.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      height: 44,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        scrollDirection: Axis.horizontal,
        itemCount: items.length + 1,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          if (index == items.length) {
            return GestureDetector(
              onTap: onOpenLibrary,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: AppTheme.glassDark,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: AppTheme.borderHairline),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.add_rounded, size: 16, color: AppTheme.accentCyan),
                    SizedBox(width: 3),
                    Text(
                      '导入',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          final s = items[index];
          final selected = activeStandee?.id == s.id;
          final shortName = s.name.split('·').first.trim();

          return GestureDetector(
            onTap: () => controller.selectStandee(s.id),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.fromLTRB(4, 3, 11, 3),
              decoration: BoxDecoration(
                color: selected
                    ? AppTheme.accentAmber.withValues(alpha: 0.22)
                    : AppTheme.glassDark,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: selected ? AppTheme.accentAmber : AppTheme.borderHairline,
                  width: selected ? 1.4 : 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipOval(
                    child: Container(
                      width: 34,
                      height: 34,
                      color: AppTheme.surfaceElevated,
                      child: controller.storage.blobStore.buildImage(
                        s.cutoutPath,
                        fit: BoxFit.cover,
                        alignment: Alignment.topCenter,
                        errorBuilder: (_, __, ___) =>
                            const Icon(Icons.person, size: 16),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 64),
                    child: Text(
                      shortName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected
                            ? AppTheme.accentAmber
                            : AppTheme.textPrimary,
                        fontSize: 11.5,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ShutterButton extends StatelessWidget {
  final bool isCapturing;
  final VoidCallback onTap;

  const _ShutterButton({
    required this.isCapturing,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        width: 68,
        height: 68,
        padding: const EdgeInsets.all(3.5),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: isCapturing ? AppTheme.accentAmber : Colors.white,
            width: 3.0,
          ),
        ),
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isCapturing ? AppTheme.accentAmber : Colors.white,
          ),
          child: isCapturing
              ? const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: Colors.black,
                    ),
                  ),
                )
              : null,
        ),
      ),
    );
  }
}

class _DeckThumbButton extends StatelessWidget {
  final AppController controller;
  final String label;
  final int? badgeCount;
  final String? imagePath;
  final IconData fallbackIcon;
  final bool accentBorder;
  final VoidCallback onTap;

  const _DeckThumbButton({
    required this.controller,
    required this.label,
    required this.imagePath,
    required this.fallbackIcon,
    required this.onTap,
    this.badgeCount,
    this.accentBorder = false,
  });

  @override
  Widget build(BuildContext context) {
    final hasImg = imagePath != null &&
        controller.storage.blobStore.existsSync(imagePath!);

    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: accentBorder
                        ? AppTheme.accentAmber.withValues(alpha: 0.72)
                        : AppTheme.borderSubtle,
                    width: 1.3,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: hasImg
                    ? controller.storage.blobStore.buildImage(
                        imagePath!,
                        fit: BoxFit.cover,
                        alignment: Alignment.topCenter,
                        errorBuilder: (_, __, ___) =>
                            Icon(fallbackIcon, color: AppTheme.textSecondary, size: 20),
                      )
                    : Icon(fallbackIcon, color: AppTheme.textSecondary, size: 20),
              ),
              if (badgeCount != null && badgeCount! > 0)
                Positioned(
                  right: -5,
                  top: -5,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: AppTheme.accentAmber,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$badgeCount',
                      style: const TextStyle(
                        color: Colors.black,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: const TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 10,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
