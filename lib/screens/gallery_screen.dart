import 'package:flutter/material.dart';

import '../models/gallery_item.dart';
import '../state/app_controller.dart';
import '../theme/app_theme.dart';
import 'ai_engine_screen.dart';
import 'photo_editor_screen.dart';

/// Clean minimalist Gallery displaying rendered composites with non-destructive recipes.
class GalleryScreen extends StatefulWidget {
  final AppController controller;

  const GalleryScreen({super.key, required this.controller});

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  bool _onlyAiEnhanced = false;

  AppController get _ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_refresh);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _exportItem(GalleryItem item) async {
    final msg = await _ctrl.storage.exportToSystemAlbum(item.displayPath);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _confirmDelete(GalleryItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfaceDark,
        title: const Text('删除作品'),
        content: Text('确定删除「${item.title}」吗？此操作无法撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.accentRose),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _ctrl.deleteGalleryItem(item);
    }
  }

  @override
  Widget build(BuildContext context) {
    final aiCount = _ctrl.gallery.where((e) => e.hasAiEnhancement).length;
    final items = _onlyAiEnhanced
        ? _ctrl.gallery.where((e) => e.hasAiEnhancement).toList()
        : _ctrl.gallery;

    return Scaffold(
      appBar: AppBar(
        title: Text('图库 (${_ctrl.gallery.length})'),
        actions: [
          IconButton(
            tooltip: 'AI 精修引擎配置',
            icon: Icon(
              Icons.auto_awesome_rounded,
              size: 20,
              color: _ctrl.settings.isAiConfigured
                  ? AppTheme.accentMint
                  : AppTheme.accentAmber,
            ),
            onPressed: () => AiEngineScreen.push(context, _ctrl),
          ),
        ],
      ),
      body: Column(
        children: [
          if (aiCount > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  ChoiceChip(
                    label: Text('全部 (${_ctrl.gallery.length})'),
                    selected: !_onlyAiEnhanced,
                    onSelected: (_) => setState(() => _onlyAiEnhanced = false),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: Text('AI 精修 ($aiCount)'),
                    selected: _onlyAiEnhanced,
                    onSelected: (_) => setState(() => _onlyAiEnhanced = true),
                  ),
                ],
              ),
            ),
          Expanded(
            child: items.isEmpty
                ? _buildEmptyState()
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      childAspectRatio: 0.68,
                    ),
                    itemCount: items.length,
                    itemBuilder: (context, idx) => _buildCard(items[idx]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.photo_filter_rounded,
              size: 46,
              color: AppTheme.textMuted,
            ),
            const SizedBox(height: 12),
            Text(
              _onlyAiEnhanced ? '暂无 AI 精修成品' : '暂无溶图作品',
              style: const TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '在取景界面按下快门，即可生成光影融合作品并支持无损重调',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12.5),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.accentAmber,
                foregroundColor: Colors.black,
              ),
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.camera_alt_rounded, size: 17),
              label: const Text(
                '返回取景拍摄',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCard(GalleryItem item) {
    final lighting = item.recipe.lighting;
    return GestureDetector(
      onTap: () {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PhotoEditorScreen(
              controller: _ctrl,
              initialItem: item,
            ),
          ),
        );
      },
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surfaceDark,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppTheme.borderHairline),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _ctrl.storage.blobStore.buildImage(
              item.displayPath,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => const Center(
                child: Icon(
                  Icons.broken_image_outlined,
                  color: AppTheme.textMuted,
                ),
              ),
            ),
            Positioned(
              left: 8,
              top: 8,
              right: 8,
              child: Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
                    decoration: BoxDecoration(
                      color: const Color(0xB8080A0F),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '${lighting.kelvin.round()}K',
                      style: const TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (item.hasAiEnhancement)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.accentMint.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'AI',
                        style: TextStyle(
                          color: Colors.black,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 22, 4, 6),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0xE8080A0F)],
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    PopupMenuButton<String>(
                      padding: EdgeInsets.zero,
                      icon: const Icon(
                        Icons.more_vert_rounded,
                        color: Colors.white70,
                        size: 17,
                      ),
                      color: AppTheme.surfaceElevated,
                      onSelected: (action) async {
                        if (action == 'export') {
                          await _exportItem(item);
                        } else if (action == 'reblend_cam') {
                          await _ctrl.loadGalleryItemIntoCamera(item);
                          if (mounted) Navigator.of(context).pop();
                        } else if (action == 'delete') {
                          await _confirmDelete(item);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'export', child: Text('导出至相册')),
                        PopupMenuItem(
                          value: 'reblend_cam',
                          child: Text('带入相机重溶'),
                        ),
                        PopupMenuItem(
                          value: 'delete',
                          child: Text(
                            '删除',
                            style: TextStyle(color: AppTheme.accentRose),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
