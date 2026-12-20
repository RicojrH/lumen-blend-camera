import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../models/standee_asset.dart';
import '../state/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/checkerboard_painter.dart';
import 'matte_studio_screen.dart';

/// Clean, minimalist Standee Asset Library.
class AssetLibraryScreen extends StatefulWidget {
  final AppController controller;

  const AssetLibraryScreen({super.key, required this.controller});

  @override
  State<AssetLibraryScreen> createState() => _AssetLibraryScreenState();
}

class _AssetLibraryScreenState extends State<AssetLibraryScreen> {
  final ImagePicker _picker = ImagePicker();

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

  Future<void> _importAndAutoMatte() async {
    try {
      final picked = await _picker.pickImage(source: ImageSource.gallery);
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      final nextIndex = _ctrl.standees.length + 1;
      final rawName = picked.name.replaceAll(RegExp(r'\.[^.]+$'), '').trim();
      final looksAutoHash = rawName.isEmpty ||
          rawName.length > 10 ||
          RegExp(r'^[a-zA-Z0-9_\-]{8,}$').hasMatch(rawName) ||
          rawName.toLowerCase().contains('image_picker') ||
          rawName.toLowerCase().startsWith('img_');
      final shortName = looksAutoHash ? '立绘 #$nextIndex' : rawName;
      if (!mounted) return;

      final saved = await Navigator.of(context).push<StandeeAsset>(
        MaterialPageRoute<StandeeAsset>(
          builder: (_) => MatteStudioScreen(
            controller: _ctrl,
            sourceBytes: bytes,
            initialName: shortName,
          ),
        ),
      );
      if (saved != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已添加立绘「${saved.name}」')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导入失败：$e')),
      );
    }
  }

  Future<void> _reMatteStandee(StandeeAsset asset) async {
    final srcPath = asset.originalPath ?? asset.cutoutPath;
    final bytes = await _ctrl.storage.blobStore.readBytes(srcPath);
    if (bytes == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未找到原始素材文件')),
      );
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push<StandeeAsset>(
      MaterialPageRoute<StandeeAsset>(
        builder: (_) => MatteStudioScreen(
          controller: _ctrl,
          sourceBytes: bytes,
          initialName: asset.name,
          overwriteAssetId: asset.id,
        ),
      ),
    );
  }

  Future<void> _renameStandee(StandeeAsset asset) async {
    final textCtrl = TextEditingController(text: asset.name);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfaceDark,
        title: const Text('重命名立绘'),
        content: TextField(
          controller: textCtrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入角色名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, textCtrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    textCtrl.dispose();
    if (result != null && result.isNotEmpty) {
      await _ctrl.renameStandee(asset, result);
    }
  }

  Future<void> _confirmDelete(StandeeAsset asset) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfaceDark,
        title: const Text('删除立绘'),
        content: Text('确定删除「${asset.name}」吗？'),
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
      await _ctrl.deleteStandee(asset);
    }
  }

  @override
  Widget build(BuildContext context) {
    final standees = _ctrl.standees;
    final activeId = _ctrl.activeStandee?.id;

    return Scaffold(
      appBar: AppBar(
        title: Text('立绘素材 (${standees.length})'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.accentAmber,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              onPressed: _importAndAutoMatte,
              icon: const Icon(Icons.add_rounded, size: 17),
              label: const Text(
                '导入抠图',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
      body: GridView.builder(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 0.70,
        ),
        itemCount: standees.length,
        itemBuilder: (context, index) {
          final asset = standees[index];
          return _buildAssetCard(asset, asset.id == activeId);
        },
      ),
    );
  }

  Widget _buildAssetCard(StandeeAsset asset, bool isSelected) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: AppTheme.surfaceDark,
            child: Column(
              children: [
                Expanded(
                  child: GestureDetector(
                    onTap: () {
                      _ctrl.selectStandee(asset.id);
                      Navigator.of(context).pop();
                    },
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        const CustomPaint(
                          painter: CheckerboardPainter(cellSize: 10),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: _ctrl.storage.blobStore.buildImage(
                            asset.cutoutPath,
                            fit: BoxFit.contain,
                            imageKey: ValueKey(
                              '${asset.cutoutPath}_${asset.width}x${asset.height}',
                            ),
                            errorBuilder: (_, __, ___) => const Center(
                              child: Icon(
                                Icons.broken_image_outlined,
                                color: AppTheme.textMuted,
                              ),
                            ),
                          ),
                        ),
                        if (isSelected)
                          Positioned(
                            left: 8,
                            top: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.accentAmber,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                '使用中',
                                style: TextStyle(
                                  color: Colors.black,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              asset.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppTheme.textPrimary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              '${asset.width}×${asset.height}',
                              style: const TextStyle(
                                color: AppTheme.textMuted,
                                fontSize: 10,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ),
                      PopupMenuButton<String>(
                        padding: EdgeInsets.zero,
                        icon: const Icon(
                          Icons.more_vert_rounded,
                          size: 18,
                          color: AppTheme.textSecondary,
                        ),
                        color: AppTheme.surfaceElevated,
                        onSelected: (v) {
                          if (v == 'use') {
                            _ctrl.selectStandee(asset.id);
                            Navigator.of(context).pop();
                          } else if (v == 'matte') {
                            _reMatteStandee(asset);
                          } else if (v == 'rename') {
                            _renameStandee(asset);
                          } else if (v == 'delete') {
                            _confirmDelete(asset);
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'use', child: Text('立即使用')),
                          PopupMenuItem(value: 'matte', child: Text('重新抠图')),
                          PopupMenuItem(value: 'rename', child: Text('重命名')),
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
              ],
            ),
          ),
          // Crisp unclipped overlay border above checkerboard
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isSelected
                      ? AppTheme.accentAmber
                      : AppTheme.borderHairline,
                  width: isSelected ? 1.8 : 1,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
