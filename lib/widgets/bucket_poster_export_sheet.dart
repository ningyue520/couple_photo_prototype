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
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'lazy_layout_helpers.dart';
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
  Widget? bookOption,
  MediaImportService? mediaService,
}) {
  V3HapticsBridge.trigger('light_tap');
  final ValueNotifier<GalleryThemeId> themeIdNotifier =
      ValueNotifier<GalleryThemeId>(libraryStore.galleryTheme);
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    showDragHandle: false,
    showFloatingClose: false,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.94,
    presentation: GallerySheetPresentation.dialog,
    themeListenable: themeIdNotifier,
    ownedNotifiers: <ChangeNotifier>[themeIdNotifier],
    themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeIdNotifier.value,
      ambientTintEnabled: libraryStore.ambientTintEnabled,
    ),
    builder: (sheetCtx) {
      return _BucketPosterExportSheetBody(
        bookOption: bookOption,
        hostContext: context,
        themeIdNotifier: themeIdNotifier,
        libraryStore: libraryStore,
        ritualsStore: ritualsStore,
        mediaService: mediaService ?? MediaImportService.instance,
      );
    },
  );
}

class _BucketPosterExportSheetBody extends StatefulWidget {
  const _BucketPosterExportSheetBody({
    this.bookOption,
    required this.hostContext,
    required this.themeIdNotifier,
    required this.libraryStore,
    required this.ritualsStore,
    required this.mediaService,
  });

  final Widget? bookOption;
  final BuildContext hostContext;
  final ValueNotifier<GalleryThemeId> themeIdNotifier;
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
  bool _exportingShare = false;

  @override
  void initState() {
    super.initState();
    _themeId = widget.themeIdNotifier.value;
  }

  AdaptivePhotoTheme get _posterTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: _themeId,
    ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
  );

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
    RenderRepaintBoundary? boundary =
        _posterBoundaryKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    if (boundary == null || !boundary.attached) return null;
    if (boundary.debugNeedsPaint || !boundary.hasSize || boundary.size.isEmpty) {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return null;
      boundary =
          _posterBoundaryKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
    }
    if (boundary == null ||
        !boundary.attached ||
        !boundary.hasSize ||
        boundary.size.isEmpty) {
      return null;
    }

    final size = boundary.size;
    final maxSide = math.max(size.width, size.height).clamp(1.0, 4000.0);
    final double pixelRatio = (2200.0 / maxSide).clamp(1.0, 2.6);

    final ui.Image image = await boundary.toImage(pixelRatio: pixelRatio);
    Uint8List? bytes;
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      bytes = byteData?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
    if (bytes == null || bytes.isEmpty) return null;

    final dir = await widget.mediaService.resolveExportCacheDirectory();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final outFile = File(
      '${dir.path}${Platform.pathSeparator}withyou_bucket_poster_$ts.png',
    );
    await outFile.writeAsBytes(bytes, flush: true);
    return outFile.path;
  }

  void _showExportToast(String message, {required IconData icon}) {
    final BuildContext? toastCtx = widget.hostContext.mounted
        ? widget.hostContext
        : (mounted ? context : null);
    if (toastCtx == null) return;
    GlassToast.show(
      toastCtx,
      message,
      theme: _posterTheme,
      icon: icon,
    );
  }

  Future<void> _export({required bool share}) async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _exportingShare = share;
    });
    String? tempPath;
    try {
      V3HapticsBridge.trigger('light_tap');
      tempPath = await _renderPosterToTempPng();
      if (tempPath == null || tempPath.isEmpty) {
        _showExportToast(
          '生成进度战报失败，请稍后重试',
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
      if (res.ok) {
        V3HapticsBridge.trigger('heart_bloom');
        _showExportToast(
          share
              ? '已调起系统分享'
              : '战报长图已保存至 ${res.label ?? '系统相册'}',
          icon: Icons.check_circle_outline_rounded,
        );
      } else {
        _showExportToast(
          share ? '打开分享面板失败，请稍后重试' : '保存战报失败，请检查存储权限',
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (_) {
      _showExportToast(
        '导出战报异常，请稍后重试',
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (!share && tempPath != null) {
        try {
          final file = File(tempPath);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportingShare = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = _posterTheme;
    final Size screenSize = MediaQuery.sizeOf(context);
    final double screenWidth = screenSize.width;
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final double bottomPadding = MediaQuery.paddingOf(context).bottom;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(context);
    final double availableH = math.max(
      180.0,
      screenSize.height - bottomPadding - 24.0,
    );
    final double upperH = math.min(740.0, availableH);
    final double lowerH = math.min(320.0, upperH);
    final double maxH = (screenSize.height * 0.88).clamp(lowerH, upperH);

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

    final Widget sheetBody = Container(
      key: const Key('bucket_poster_export_sheet'),
      padding: isDesktopModal
          ? const EdgeInsets.fromLTRB(18, 12, 18, 16)
          : EdgeInsets.fromLTRB(16, 12, 16, bottomPadding > 0 ? 10 : 14),
      color: Colors.transparent,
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
                const SizedBox(width: 6),
                Semantics(
                  container: true,
                  button: true,
                  enabled: !_exporting,
                  excludeSemantics: true,
                  label: '关闭战报导出',
                  child: SpringPressable(
                    onTap: _exporting
                        ? null
                        : () {
                            if (ModalRoute.of(context)?.isCurrent != true) {
                              return;
                            }
                            Navigator.of(context).pop();
                          },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: theme.surfaceSecondary.withValues(
                              alpha: _exporting ? 0.5 : 1.0,
                            ),
                          ),
                          child: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: _exporting
                                ? theme.textSecondary.withValues(alpha: 0.4)
                                : theme.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
                Flexible(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      if (!_exporting && widget.bookOption != null) widget.bookOption!,
                      RepaintBoundary(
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
                              StaticMatrixGrid(
                                crossAxisCount: 3,
                                crossAxisSpacing: 6,
                                mainAxisSpacing: 6,
                                children: List<Widget>.generate(
                                  showcasePhotos.length,
                                  (idx) {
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
                                              image: PhotoImageProviders
                                                  .stillForTier(
                                                slot.photo!.assetPath,
                                                tier: PhotoDecodeTier.microGrid,
                                                logicalScreenWidth:
                                                    screenWidth / 3,
                                                devicePixelRatio: dpr,
                                                isAnimated:
                                                    slot.photo!.isAnimatedImage,
                                                sha256: slot.photo!.sha256,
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
                    ]),
                  ),
                ),
                const SizedBox(height: 6),
                // 6 套阳光桌面纯色换底圆点（>= 44×44dp 无障碍热区 + 实时联动外框）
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
                            return Semantics(
                              button: true,
                              selected: selected,
                              enabled: !_exporting,
                              excludeSemantics: true,
                              label: '海报底色：${id.label}',
                              child: GestureDetector(
                                key: ValueKey<String>(
                                  'bucket_poster_theme_${id.storageValue}',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onTap: _exporting
                                    ? null
                                    : () {
                                        if (!mounted ||
                                            ModalRoute.of(context)?.isCurrent !=
                                                true) {
                                          return;
                                        }
                                        V3HapticsBridge.trigger('light_tap');
                                        widget.themeIdNotifier.value = id;
                                        setState(() => _themeId = id);
                                      },
                                child: SizedBox(
                                  width: 44,
                                  height: 44,
                                  child: Center(
                                    child: Opacity(
                                      opacity: _exporting ? 0.55 : 1.0,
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
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Semantics(
                        button: true,
                        enabled: !_exporting,
                        excludeSemantics: true,
                        label: (_exporting && !_exportingShare)
                            ? '正在生成战报'
                            : '保存战报',
                        child: SpringPressable(
                          key: const Key('bucket_poster_save_btn'),
                          onTap: _exporting
                              ? null
                              : () {
                                  if (!mounted ||
                                      ModalRoute.of(context)?.isCurrent !=
                                          true) {
                                    return;
                                  }
                                  unawaited(_export(share: false));
                                },
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: Opacity(
                            opacity:
                                (_exporting && _exportingShare) ? 0.55 : 1.0,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10.5,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.controlActiveBg,
                                ),
                                child: Text(
                                  (_exporting && !_exportingShare)
                                      ? '生成中…'
                                      : '保存战报',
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
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Semantics(
                        button: true,
                        enabled: !_exporting,
                        excludeSemantics: true,
                        label: (_exporting && _exportingShare)
                            ? '正在生成并准备分享'
                            : '分享给 TA',
                        child: SpringPressable(
                          key: const Key('bucket_poster_share_btn'),
                          onTap: _exporting
                              ? null
                              : () {
                                  if (!mounted ||
                                      ModalRoute.of(context)?.isCurrent !=
                                          true) {
                                    return;
                                  }
                                  unawaited(_export(share: true));
                                },
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: Opacity(
                            opacity:
                                (_exporting && !_exportingShare) ? 0.55 : 1.0,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10.5,
                                ),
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
                                  (_exporting && _exportingShare)
                                      ? '生成中…'
                                      : '分享给 TA',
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
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );

    return PopScope(
      canPop: !_exporting,
      child: isDesktopModal
          ? sheetBody
          : ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxH),
              child: sheetBody,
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
