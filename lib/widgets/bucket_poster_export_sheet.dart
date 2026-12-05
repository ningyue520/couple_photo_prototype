import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/love_bucket_list_catalog.dart';
import '../models/album_model.dart';
import '../models/bucket_list_model.dart';
import '../services/album_library_store.dart';
import '../services/media_import_service.dart';
import '../services/rituals_store.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'glass_toast.dart';
import 'spring_pressable.dart';

/// 弹出「恋爱 100 件小事 · 阳光桌面高清进度战报长卡」导出面板：
/// - 支持切换 5 套阳光桌面极净纯色底色；
/// - 严格隔离暗室与回收站照片（仅渲染公开活跃真照，其余以极简抽象印章或文字替代，零泄密）；
/// - 渲染后写临时 PNG 至 `cacheDir/shared_postcards/` 经 `saveFileToGallery` / `shareFile` 导出，零 OOM。
Future<void> showBucketPosterExportSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  MediaImportService? mediaService,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0x661C1917),
    builder: (sheetCtx) {
      return _BucketPosterExportSheetBody(
        hostContext: context,
        initialThemeId: libraryStore.galleryTheme,
        libraryStore: libraryStore,
        ritualsStore: ritualsStore,
        mediaService: mediaService ?? MediaImportService.instance,
      );
    },
  );
}

class _BucketPosterExportSheetBody extends StatefulWidget {
  const _BucketPosterExportSheetBody({
    required this.hostContext,
    required this.initialThemeId,
    required this.libraryStore,
    required this.ritualsStore,
    required this.mediaService,
  });

  final BuildContext hostContext;
  final GalleryThemeId initialThemeId;
  final AlbumLibraryStore libraryStore;
  final RitualsStore ritualsStore;
  final MediaImportService mediaService;

  @override
  State<_BucketPosterExportSheetBody> createState() =>
      _BucketPosterExportSheetBodyState();
}

class _BucketPosterExportSheetBodyState
    extends State<_BucketPosterExportSheetBody> {
  final GlobalKey _posterBoundaryKey = GlobalKey();
  late GalleryThemeId _themeId;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _themeId = widget.initialThemeId;
  }

  AdaptivePhotoTheme get _posterTheme =>
      AdaptivePhotoTheme.fromGalleryTheme(themeId: _themeId);

  static bool _isVaultLikePath(String? path) {
    if (path == null) return false;
    final lower = path.trim().replaceAll('\\', '/').toLowerCase();
    return lower.contains('/private_vault/') ||
        lower.contains('/vault_media/') ||
        lower.contains('/vault_thumbs/') ||
        lower.endsWith('.wyv');
  }

  PhotoItem? _resolvePublicPhoto(BucketCompletionRecord rec) {
    final pid = rec.photoId?.trim();
    if (pid == null || pid.isEmpty) return null;
    if (_isVaultLikePath(rec.photoPathSnapshot)) return null;
    for (final entry in widget.libraryStore.allPhotoEntries()) {
      if (entry.photo.id == pid && !_isVaultLikePath(entry.photo.assetPath)) {
        return entry.photo;
      }
    }
    return null;
  }

  Future<String?> _renderPosterToTempPng() async {
    final boundary =
        _posterBoundaryKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    if (boundary == null) return null;
    if (boundary.debugNeedsPaint) {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return null;
    }

    final size = boundary.size;
    final maxSide = math.max(size.width, size.height).clamp(1.0, 4000.0);
    final double pixelRatio = (2200.0 / maxSide).clamp(1.5, 2.6);

    final ui.Image image = await boundary.toImage(pixelRatio: pixelRatio);
    Uint8List? bytes;
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      bytes = byteData?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
    if (bytes == null || bytes.isEmpty) return null;

    final dir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}shared_postcards',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final ts = DateTime.now().millisecondsSinceEpoch;
    final outFile = File(
      '${dir.path}${Platform.pathSeparator}withyou_bucket_poster_$ts.png',
    );
    await outFile.writeAsBytes(bytes, flush: true);
    return outFile.path;
  }

  Future<void> _export({required bool share}) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    String? tempPath;
    try {
      V3HapticsBridge.trigger('light_tap');
      tempPath = await _renderPosterToTempPng();
      if (!mounted) return;
      if (tempPath == null || tempPath.isEmpty) {
        GlassToast.show(
          context,
          '生成进度战报失败，请稍后重试',
          theme: _posterTheme,
          icon: Icons.error_outline_rounded,
        );
        return;
      }
      final fileName =
          'withyou_bucket_poster_${DateTime.now().millisecondsSinceEpoch}.png';
      final res = share
          ? await widget.mediaService.shareFile(
              tempPath,
              mimeType: 'image/png',
              fileName: fileName,
              text: '与你同框 · 恋爱 100 件小事进度战报',
            )
          : await widget.mediaService.saveFileToGallery(
              tempPath,
              displayName: fileName,
              mimeType: 'image/png',
            );
      if (!mounted) return;
      if (res.ok) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          share
              ? '已调起系统分享'
              : '战报长图已保存至 ${res.label ?? '系统相册'}',
          theme: _posterTheme,
          icon: Icons.check_circle_outline_rounded,
        );
      } else {
        GlassToast.show(
          context,
          share ? '打开分享面板失败，请稍后重试' : '保存战报失败，请检查存储权限',
          theme: _posterTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '导出战报异常，请稍后重试',
          theme: _posterTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (!share && tempPath != null) {
        try {
          final file = File(tempPath);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      }
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = _posterTheme;
    final media = MediaQuery.of(context);
    final screenWidth = media.size.width;
    final dpr = media.devicePixelRatio;
    final maxH = (media.size.height * 0.88).clamp(320.0, 740.0);

    final state = widget.ritualsStore.bucketList;
    final visibleItems = LoveBucketCatalog.mergedItems(state);
    final totalCount = visibleItems.length;
    final completedItems = visibleItems
        .where((i) => state.isCompleted(i.id))
        .toList(growable: false);
    final completedCount = completedItems.length;

    // 精选最多 6 张已点亮公开真照（严格过滤暗室与回收站）
    final showcasePhotos = <({BucketListItemDef item, PhotoItem? photo, bool isVault})>[];
    for (final item in completedItems) {
      if (showcasePhotos.length >= 6) break;
      final rec = state.completionOf(item.id);
      if (rec == null) continue;
      final isVault = _isVaultLikePath(rec.photoPathSnapshot);
      final publicPhoto = isVault ? null : _resolvePublicPhoto(rec);
      showcasePhotos.add((item: item, photo: publicPhoto, isVault: isVault));
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        10,
        0,
        10,
        media.padding.bottom > 0 ? 8 : 10,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Container(
          key: const Key('bucket_poster_export_sheet'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          decoration: BoxDecoration(
            color: theme.canvasBase,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '导出恋爱进度战报',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    SpringPressable(
                      onTap: () => Navigator.of(context).pop(),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.surfaceSecondary,
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: theme.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: RepaintBoundary(
                      key: _posterBoundaryKey,
                      child: Container(
                        key: const Key('bucket_poster_canvas'),
                        padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(20),
                          color: theme.paperFrameBg,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: <Widget>[
                                Flexible(
                                  child: Text(
                                    'LOVE BUCKET LIST',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: theme.accent,
                                      fontSize: 10,
                                      letterSpacing: 1.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    widget.libraryStore.togetherDays != null
                                        ? '相伴第 ${widget.libraryStore.togetherDays} 天'
                                        : widget.libraryStore.coupleLabel,
                                    maxLines: 1,
                                    textAlign: TextAlign.right,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: theme.textSecondary,
                                      fontSize: 10.5,
                                    ).copyWith(
                                      fontFeatures:
                                          ThemeTypography.tabularFigures,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: <Widget>[
                                Text(
                                  '$completedCount',
                                  style: ThemeTypography.titleStyle(
                                    color: theme.textPrimary,
                                    fontSize: 34,
                                  ).copyWith(
                                    fontFeatures:
                                        ThemeTypography.tabularFigures,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    '/ $totalCount 件恋爱小事已点亮',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: theme.textSecondary,
                                      fontSize: 12.2,
                                    ).copyWith(
                                      fontFeatures:
                                          ThemeTypography.tabularFigures,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            // 五篇章微型进度条
                            for (final chapter in BucketChapter.values)
                              _buildChapterProgressRow(
                                chapter: chapter,
                                state: state,
                                theme: theme,
                              ),
                            if (showcasePhotos.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 12),
                              GridView.builder(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                itemCount: showcasePhotos.length,
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  crossAxisSpacing: 6,
                                  mainAxisSpacing: 6,
                                ),
                                itemBuilder: (context, idx) {
                                  final slot = showcasePhotos[idx];
                                  return Container(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(10),
                                      color: theme.surfaceSecondary,
                                      border: Border.all(
                                        color: theme.cardBorderColor,
                                        width: theme.cardBorderWidth,
                                      ),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: slot.photo != null
                                        ? Image(
                                            image:
                                                PhotoImageProviders.stillForTier(
                                              slot.photo!.assetPath,
                                              tier: PhotoDecodeTier.microGrid,
                                              logicalScreenWidth:
                                                  screenWidth / 3,
                                              devicePixelRatio: dpr,
                                              isAnimated:
                                                  slot.photo!.isAnimatedImage,
                                            ),
                                            fit: BoxFit.cover,
                                            gaplessPlayback: true,
                                            errorBuilder: (_, _, _) =>
                                                _buildAbstractStamp(
                                              theme: theme,
                                              code: slot.item.codeLabel,
                                              isVault: false,
                                            ),
                                          )
                                        : _buildAbstractStamp(
                                            theme: theme,
                                            code: slot.item.codeLabel,
                                            isVault: slot.isVault,
                                          ),
                                  );
                                },
                              ),
                            ],
                            const SizedBox(height: 12),
                            Divider(height: 1, color: theme.dividerColor),
                            const SizedBox(height: 8),
                            Text(
                              '${widget.libraryStore.coupleLabel} · 与你同框离线珍藏',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 10.8,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                // 5 套阳光桌面纯色换底圆点
                Row(
                  children: <Widget>[
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: GalleryThemeId.values.map((id) {
                            final pack = GalleryThemePack.of(id);
                            final selected = _themeId == id;
                            return Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: GestureDetector(
                                key: ValueKey<String>(
                                  'bucket_poster_theme_${id.storageValue}',
                                ),
                                onTap: () {
                                  V3HapticsBridge.trigger('light_tap');
                                  setState(() => _themeId = id);
                                },
                                child: Container(
                                  width: 26,
                                  height: 26,
                                  padding: const EdgeInsets.all(2),
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: selected
                                          ? theme.accent
                                          : theme.cardBorderColor,
                                      width: selected ? 1.8 : 0.8,
                                    ),
                                  ),
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: pack.canvasBase,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(growable: false),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: SpringPressable(
                        key: const Key('bucket_poster_save_btn'),
                        onTap: _exporting ? null : () => _export(share: false),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 10.5),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.controlActiveBg,
                          ),
                          child: Text(
                            _exporting ? '生成中…' : '保存战报',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.bodyStyle(
                              color: theme.controlActiveFg,
                              fontSize: 13.2,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SpringPressable(
                        key: const Key('bucket_poster_share_btn'),
                        onTap: _exporting ? null : () => _export(share: true),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 10.5),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.cardSurfaceBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Text(
                            '分享给 TA',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.bodyStyle(
                              color: theme.textPrimary,
                              fontSize: 13.2,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChapterProgressRow({
    required BucketChapter chapter,
    required BucketListState state,
    required AdaptivePhotoTheme theme,
  }) {
    final items = LoveBucketCatalog.mergedItems(state, chapter: chapter);
    final done = items.where((i) => state.isCompleted(i.id)).length;
    final ratio = items.isEmpty ? 0.0 : (done / items.length).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 70,
            child: Text(
              chapter.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 11,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: Container(
                height: 5,
                color: theme.surfaceSecondary,
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: ratio,
                  child: Container(color: theme.accent),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$done/${items.length}',
            style: ThemeTypography.metaStyle(
              color: theme.textPrimary,
              fontSize: 10.6,
              fontWeight: FontWeight.w500,
            ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
          ),
        ],
      ),
    );
  }

  Widget _buildAbstractStamp({
    required AdaptivePhotoTheme theme,
    required String code,
    required bool isVault,
  }) {
    return Container(
      color: theme.surfaceSecondary,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            isVault ? Icons.lock_outline_rounded : Icons.auto_awesome_outlined,
            size: 16,
            color: theme.accent,
          ),
          const SizedBox(height: 3),
          Text(
            isVault ? '暗室珍藏' : code,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 9.5,
            ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
          ),
        ],
      ),
    );
  }
}
