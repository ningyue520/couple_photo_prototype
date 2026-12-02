import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/media_import_service.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import 'create_album_sheet.dart';
import 'liquid_glass.dart';
import 'spring_pressable.dart';

Future<bool> performAlbumDeletion(
  BuildContext context,
  AlbumLibraryStore store,
  Future<void> Function() delete,
) async {
  try {
    await delete();
    return true;
  } on AlbumDeletionException catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error.committed ? '删除已保存，照片文件待清理。' : '删除尚未保存，照片文件已保留。',
          ),
          action: SnackBarAction(
            label: '重试',
            onPressed: () => unawaited(
              performAlbumDeletion(context, store, store.retryPendingDeletion),
            ),
          ),
        ),
      );
    }
    return error.committed;
  }
}

/// 弹出「导入照片」选项：从系统相册多选或系统相机直拍。
Future<List<ImportedPhotoRecord>> showImportPhotosSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
}) async {
  final service = MediaImportService.instance;
  MediaImportResult? recovered;
  try {
    final pending = await service.listPendingImports();
    recovered = pending.where((result) => result.photos.isNotEmpty).firstOrNull;
  } on PlatformException {
    // A fresh import can still succeed if recovery is unavailable.
  } on FormatException {
    // Malformed recovery records are preserved by the native side.
  }
  if (!context.mounted) return const [];
  final previousImport = recovered;
  V3HapticsBridge.trigger('light_tap');
  final choice = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: LiquidGlassContainer(
            theme: theme,
            fillColor: theme.glassFillElevated,
            borderRadius: 24,
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
                  child: Row(
                    children: <Widget>[
                      Text(
                        '收录新照片',
                        style: AppTheme.chapterQuoteStyle.copyWith(
                          color: theme.textPrimary,
                          fontSize: 16,
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: theme.dividerColor),
                if (previousImport != null)
                  _SheetOptionRow(
                    icon: Icons.history_rounded,
                    title: '继续上次导入（${previousImport.photos.length} 张）',
                    theme: theme,
                    onTap: () => Navigator.of(sheetCtx).pop('recover'),
                  ),
                _SheetOptionRow(
                  icon: Icons.photo_library_outlined,
                  title: '从手机相册选择（支持多选）',
                  theme: theme,
                  onTap: () => Navigator.of(sheetCtx).pop('pick'),
                ),
                _SheetOptionRow(
                  icon: Icons.photo_camera_outlined,
                  title: '拍一张立刻收录',
                  theme: theme,
                  onTap: () => Navigator.of(sheetCtx).pop('camera'),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  final result = switch (choice) {
    'pick' => await service.pickPhotosDetailed(),
    'camera' => await service.capturePhotoDetailed(),
    'recover' => previousImport,
    _ => null,
  };
  if (result == null || !context.mounted) return const [];
  final message = switch (result.status) {
    MediaImportStatus.failure => '照片导入失败，请重试。',
    MediaImportStatus.partial => '已读取 ${result.photos.length} 张，${result.failureCount} 张未能导入。',
    _ => null,
  };
  if (message != null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
  return result.photos;
}

Future<bool> saveImportedPhotos(
  BuildContext context,
  AlbumLibraryStore store,
  List<ImportedPhotoRecord> records,
) async {
  try {
    await store.flush();
    if (!records.every((photo) => store.containsPhotoPath(photo.path))) {
      throw StateError('Missing an imported photo reference');
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('照片尚未保存，可从「继续上次导入」重试。')),
      );
    }
    return false;
  }
  final operationIds = records.map((photo) => photo.operationId).nonNulls.toSet();
  for (final id in operationIds) {
    await MediaImportService.instance.acknowledgeImport(id);
  }
  return true;
}

/// 编辑单张照片的心情短句与地点。
Future<void> showEditPhotoMetaDialog(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required LibraryPhotoEntry entry,
  required AdaptivePhotoTheme theme,
}) async {
  final captionCtrl = TextEditingController(text: entry.photo.caption);
  final locationCtrl = TextEditingController(text: entry.photo.location);

  await showDialog<void>(
    context: context,
    builder: (dialogCtx) {
      return Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 22),
        child: LiquidGlassContainer(
          theme: theme,
          fillColor: theme.glassFillElevated,
          borderRadius: 24,
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '编辑照片故事',
                style: AppTheme.chapterQuoteStyle.copyWith(
                  fontSize: 17,
                  color: theme.textPrimary,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: captionCtrl,
                style: AppTheme.bodyStyle.copyWith(color: theme.textPrimary),
                cursorColor: theme.accent,
                decoration: InputDecoration(
                  labelText: '心情短句',
                  labelStyle: TextStyle(color: theme.textSecondary, fontSize: 13),
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.dividerColor),
                  ),
                  focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.accent),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: locationCtrl,
                style: AppTheme.bodyStyle.copyWith(color: theme.textPrimary),
                cursorColor: theme.accent,
                decoration: InputDecoration(
                  labelText: '地点名称',
                  labelStyle: TextStyle(color: theme.textSecondary, fontSize: 13),
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.dividerColor),
                  ),
                  focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.accent),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: () => Navigator.of(dialogCtx).pop(),
                    child: Text(
                      '取消',
                      style: TextStyle(color: theme.textSecondary),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SpringPressable(
                    onTap: () {
                      libraryStore.updatePhotoMeta(
                        albumId: entry.album.albumId,
                        photoId: entry.photo.id,
                        caption: captionCtrl.text,
                        location: locationCtrl.text,
                      );
                      Navigator.of(dialogCtx).pop();
                    },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.accent,
                      ),
                      child: Text(
                        '保存',
                        style: TextStyle(
                          color: theme.onAccent,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
  captionCtrl.dispose();
  locationCtrl.dispose();
}

/// 选择目标相册以移动选中的照片（支持原地新建相册并直接移入）。
Future<String?> showMovePhotosSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  String? excludeAlbumId,
}) async {
  final candidates = libraryStore.albums
      .where((a) => a.albumId != excludeAlbumId)
      .toList(growable: false);

  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: LiquidGlassContainer(
            theme: theme,
            fillColor: theme.glassFillElevated,
            borderRadius: 24,
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 16, 10),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '移动到相册',
                          style: AppTheme.chapterQuoteStyle.copyWith(
                            fontSize: 16,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          final created = await showCreateOrEditAlbumSheet(
                            sheetCtx,
                            libraryStore: libraryStore,
                            theme: theme,
                          );
                          if (created != null && sheetCtx.mounted) {
                            Navigator.of(sheetCtx).pop(created.albumId);
                          }
                        },
                        icon: Icon(Icons.add_rounded, size: 18, color: theme.accent),
                        label: Text(
                          '新建相册',
                          style: TextStyle(color: theme.accent, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: theme.dividerColor),
                if (candidates.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      '还没有其他相册，点右上角新建一个吧',
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        color: theme.textSecondary,
                      ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 280),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: candidates.length,
                      itemBuilder: (context, index) {
                        final target = candidates[index];
                        final cover = target.coverPhotoOrNull;
                        return InkWell(
                          onTap: () =>
                              Navigator.of(sheetCtx).pop(target.albumId),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 10,
                            ),
                            child: Row(
                              children: <Widget>[
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: SizedBox(
                                    width: 44,
                                    height: 44,
                                    child: cover != null
                                        ? Image(
                                            image: PhotoImageProviders.forTier(
                                              cover.assetPath,
                                              tier: PhotoDecodeTier.microGrid,
                                              logicalScreenWidth: 360,
                                              devicePixelRatio: 2,
                                            ),
                                            fit: BoxFit.cover,
                                          )
                                        : ColoredBox(
                                            color: theme.accentSoft,
                                            child: Icon(
                                              Icons.photo_album_outlined,
                                              size: 20,
                                              color: theme.accent,
                                            ),
                                          ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        target.title,
                                        style: AppTheme.bodyStyle.copyWith(
                                          color: theme.textPrimary,
                                        ),
                                      ),
                                      Text(
                                        '${target.category} · ${target.photos.length} 张',
                                        style: AppTheme.secondaryMetaStyle
                                            .copyWith(
                                              fontSize: 11.5,
                                              color: theme.textSecondary,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  color: theme.textSecondary,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// 新建或重命名分类弹窗。
Future<String?> showCategoryNameDialog(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  String title = '新建相册分类',
  String initialValue = '',
}) async {
  final ctrl = TextEditingController(text: initialValue);
  final result = await showDialog<String>(
    context: context,
    builder: (dialogCtx) {
      return Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 26),
        child: LiquidGlassContainer(
          theme: theme,
          fillColor: theme.glassFillElevated,
          borderRadius: 24,
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                title,
                style: AppTheme.chapterQuoteStyle.copyWith(
                  fontSize: 16.5,
                  color: theme.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                autofocus: true,
                style: AppTheme.bodyStyle.copyWith(color: theme.textPrimary),
                cursorColor: theme.accent,
                decoration: InputDecoration(
                  hintText: '如：胶片、演唱会、居家日常…',
                  hintStyle: TextStyle(
                    color: theme.textSecondary.withValues(alpha: 0.65),
                    fontSize: 13.5,
                  ),
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.dividerColor),
                  ),
                  focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.accent),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: () => Navigator.of(dialogCtx).pop(),
                    child: Text('取消', style: TextStyle(color: theme.textSecondary)),
                  ),
                  const SizedBox(width: 8),
                  SpringPressable(
                    onTap: () => Navigator.of(dialogCtx).pop(ctrl.text.trim()),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.accent,
                      ),
                      child: Text(
                        '确定',
                        style: TextStyle(color: theme.onAccent, fontSize: 13.5),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
  ctrl.dispose();
  return (result != null && result.isNotEmpty) ? result : null;
}

/// 修改双人署名昵称弹窗。
Future<void> showCoupleLabelDialog(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
}) async {
  final ctrl = TextEditingController(text: libraryStore.coupleLabel);
  await showDialog<void>(
    context: context,
    builder: (dialogCtx) {
      return Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 26),
        child: LiquidGlassContainer(
          theme: theme,
          fillColor: theme.glassFillElevated,
          borderRadius: 24,
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '自定义画册署名',
                style: AppTheme.chapterQuoteStyle.copyWith(
                  fontSize: 16.5,
                  color: theme.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '使用 & 连接两位名字，翻面写悄悄话会自动同步切换署名',
                style: AppTheme.secondaryMetaStyle.copyWith(
                  fontSize: 12,
                  color: theme.textSecondary,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                style: AppTheme.bodyStyle.copyWith(color: theme.textPrimary),
                cursorColor: theme.accent,
                decoration: InputDecoration(
                  hintText: '小满 & 阿泽',
                  hintStyle: TextStyle(color: theme.textSecondary),
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.dividerColor),
                  ),
                  focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.accent),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: () => Navigator.of(dialogCtx).pop(),
                    child: Text('取消', style: TextStyle(color: theme.textSecondary)),
                  ),
                  const SizedBox(width: 8),
                  SpringPressable(
                    onTap: () {
                      libraryStore.updateCoupleLabel(ctrl.text);
                      Navigator.of(dialogCtx).pop();
                    },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.accent,
                      ),
                      child: Text(
                        '保存',
                        style: TextStyle(color: theme.onAccent, fontSize: 13.5),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
  ctrl.dispose();
}

class _SheetOptionRow extends StatelessWidget {
  const _SheetOptionRow({
    required this.icon,
    required this.title,
    required this.theme,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 21, color: theme.accent),
            const SizedBox(width: 14),
            Text(
              title,
              style: AppTheme.bodyStyle.copyWith(
                color: theme.textPrimary,
                fontSize: 15,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
