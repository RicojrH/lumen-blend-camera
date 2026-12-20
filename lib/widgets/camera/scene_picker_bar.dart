import 'package:flutter/material.dart';

import '../../models/sample_scene.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';

/// Clean horizontal scene & custom-photo picker drawer shown in Image/Scene mode.
class ScenePickerBar extends StatelessWidget {
  final AppController controller;
  final VoidCallback onPickCustomPhoto;
  final ValueChanged<SampleScene> onSelectSampleScene;

  const ScenePickerBar({
    super.key,
    required this.controller,
    required this.onPickCustomPhoto,
    required this.onSelectSampleScene,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppTheme.glassPanel,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: SizedBox(
        height: 68,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            GestureDetector(
              onTap: onPickCustomPhoto,
              child: Container(
                width: 86,
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: controller.customBackgroundPath != null
                        ? AppTheme.accentAmber
                        : AppTheme.accentCyan.withValues(alpha: 0.45),
                    width: controller.customBackgroundPath != null ? 1.8 : 1,
                  ),
                ),
                child: const Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.add_photo_alternate_rounded,
                      color: AppTheme.accentCyan,
                      size: 20,
                    ),
                    SizedBox(height: 4),
                    Text(
                      '导入照片',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            ...SampleScene.builtInScenes.map((scene) {
              final selected = controller.customBackgroundPath == null &&
                  controller.activeSampleScene.id == scene.id;
              return GestureDetector(
                onTap: () => onSelectSampleScene(scene),
                child: Container(
                  width: 108,
                  margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: selected
                          ? AppTheme.accentAmber
                          : AppTheme.borderHairline,
                      width: selected ? 1.8 : 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.asset(scene.assetPath, fit: BoxFit.cover),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Color(0xCC000000)],
                          ),
                        ),
                      ),
                      Positioned(
                        left: 6,
                        right: 6,
                        bottom: 5,
                        child: Text(
                          scene.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }
}
