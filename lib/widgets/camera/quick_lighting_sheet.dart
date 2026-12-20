import 'package:flutter/material.dart';

import '../../models/blend_recipe.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';
import '../lighting_hud_bar.dart';

/// Compact, high-framerate glass lighting drawer bound directly to
/// `controller.lightingNotifier` and `controller.perspectiveNotifier`.
class QuickLightingSheet extends StatelessWidget {
  final AppController controller;
  final VoidCallback onClose;

  const QuickLightingSheet({
    super.key,
    required this.controller,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        controller.lightingNotifier,
        controller.perspectiveNotifier,
      ]),
      builder: (context, _) {
        final l = controller.lighting;
        final p = controller.perspective;
        final activePreset = controller.activePresetId;

        return Container(
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: AppTheme.glassPanel,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AppTheme.borderSubtle),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Header + One-tap Look Presets
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _PresetChip(
                            label: '自动',
                            selected: l.autoMatchEnabled,
                            onTap: controller.enableAutoLighting,
                          ),
                          ...LightingPreset.builtIn.map(
                            (preset) => _PresetChip(
                              label: preset.label,
                              selected:
                                  !l.autoMatchEnabled && activePreset == preset.id,
                              onTap: () => controller.applyLightingPreset(preset),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: onClose,
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: const BoxDecoration(
                        color: AppTheme.surfaceElevated,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 18,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Compact 360° Compass + Core Sliders side by side
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LightCompassDial(
                        azimuthDeg: l.lightAzimuthDeg,
                        size: 90,
                        onChanged: (deg) => controller.updateLighting(
                          l.copyWith(
                            lightAzimuthDeg: deg,
                            autoMatchEnabled: false,
                          ),
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '光源 ${l.lightAzimuthDeg.round()}°',
                        style: const TextStyle(
                          color: AppTheme.accentAmber,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _CompactSlider(
                          label: '冷暖',
                          valueText: '${l.kelvin.round()}K',
                          value: l.kelvin,
                          min: 2700,
                          max: 9200,
                          onChanged: (v) => controller.updateLighting(
                            l.copyWith(kelvin: v, autoMatchEnabled: false),
                          ),
                        ),
                        _CompactSlider(
                          label: '明暗',
                          valueText:
                              '${l.exposureEv >= 0 ? '+' : ''}${l.exposureEv.toStringAsFixed(1)}',
                          value: l.exposureEv,
                          min: -1.3,
                          max: 1.0,
                          onChanged: (v) => controller.updateLighting(
                            l.copyWith(exposureEv: v, autoMatchEnabled: false),
                          ),
                        ),
                        _CompactSlider(
                          label: '阴影',
                          valueText: '${(l.shadowOpacity * 100).round()}%',
                          value: l.shadowOpacity,
                          min: 0.0,
                          max: 1.0,
                          onChanged: (v) => controller.updateLighting(
                            l.copyWith(shadowOpacity: v),
                          ),
                        ),
                        _CompactSlider(
                          label: '融合',
                          valueText: '${(l.blendStrength * 100).round()}%',
                          value: l.blendStrength,
                          min: 0.0,
                          max: 1.0,
                          onChanged: (v) => controller.updateLighting(
                            l.copyWith(blendStrength: v),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (p.showGrid && p.mode == PerspectiveMode.twoPointCorner) ...[
                const SizedBox(height: 4),
                _CompactSlider(
                  label: '两点宽度',
                  valueText: '${(p.twoPointSpread * 100).round()}%',
                  value: p.twoPointSpread,
                  min: 0.22,
                  max: 0.72,
                  onChanged: (v) => controller.updatePerspective(
                    p.copyWith(twoPointSpread: v),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _PresetChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _PresetChip({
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
                ? AppTheme.accentAmber.withValues(alpha: 0.20)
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

class _CompactSlider extends StatelessWidget {
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  const _CompactSlider({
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
      height: 27,
      child: Row(
        children: [
          SizedBox(
            width: 30,
            child: Text(
              label,
              style: const TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 10.5,
              ),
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
            width: 42,
            child: Text(
              valueText,
              textAlign: TextAlign.right,
              style: const TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 10.5,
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
