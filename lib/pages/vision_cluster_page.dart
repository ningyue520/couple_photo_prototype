import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/vision_cluster_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/offline_vision_service.dart';
import '../services/rituals_store.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/spring_pressable.dart';
import 'photo_viewer_page.dart';

/// 打开指定离线智能视觉聚落的公开照片网格页。
Future<void> openVisionClusterPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required VisionCategory category,
  RitualsStore? ritualsStore,
  CoupleSpaceStore? coupleSpaceStore,
}) {
  return Navigator.of(context).push<void>(
    GalleryPageRoute<void>(
      builder: (_) => VisionClusterPage(
        theme: theme,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        category: category,
        ritualsStore: ritualsStore,
        coupleSpaceStore: coupleSpaceStore,
      ),
    ),
  );
}

class VisionClusterPage extends StatefulWidget {
  const VisionClusterPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.interactionStore,
    required this.category,
    this.ritualsStore,
    this.coupleSpaceStore,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final VisionCategory category;
  final RitualsStore? ritualsStore;
  final CoupleSpaceStore? coupleSpaceStore;

  @override
  State<VisionClusterPage> createState() => _VisionClusterPageState();
}

class _VisionClusterPageState extends State<VisionClusterPage> {
  bool _muteSheetOpen = false;

  AdaptivePhotoTheme _resolveLiveTheme() {
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: widget.libraryStore.effectiveGalleryTheme(),
      ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
    );
  }

  void _openViewer(
    BuildContext context,
    List<LibraryPhotoEntry> entries,
    int index,
    double cellLogicalWidth,
    double dpr,
  ) {
    final thumbProviders = <String, ImageProvider>{
      for (final entry in entries)
        entry.photo.id: PhotoImageProviders.stillForTier(
          entry.photo.assetPath,
          tier: PhotoDecodeTier.microGrid,
          logicalScreenWidth: cellLogicalWidth,
          devicePixelRatio: dpr,
          isAnimated: entry.photo.isAnimatedImage,
          sha256: entry.photo.sha256,
        ),
    };
    Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => PhotoViewerPage(
          entries: entries,
          initialIndex: index,
          interactionStore: widget.interactionStore,
          libraryStore: widget.libraryStore,
          coupleSpaceStore: widget.coupleSpaceStore,
          thumbnailProviders: thumbProviders,
          ritualsStore: widget.ritualsStore,
        ),
      ),
    );
  }

  Future<void> _showMuteSheet(
    BuildContext context,
    LibraryPhotoEntry entry,
  ) async {
    if (_muteSheetOpen) return;
    _muteSheetOpen = true;
    V3HapticsBridge.trigger('light_tap');
    final AdaptivePhotoTheme initialTheme = _resolveLiveTheme();
    try {
      final confirmed = await showGalleryModalSheet<bool>(
        context: context,
        theme: initialTheme,
        themeListenable: widget.libraryStore,
        themeResolver: _resolveLiveTheme,
        sheetKey: const Key('vision_cluster_mute_sheet'),
        title: '移出「${widget.category.label}」？',
        builder: (sheetCtx) {
          final activeTheme =
              GalleryModalSheetScope.themeOf(sheetCtx) ?? initialTheme;
          final pack = activeTheme.pack;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '仅从该智能聚落中移除，不会删除原照片，且后续重新识图不会再次误归入此分类。',
                style: ThemeTypography.metaStyle(
                  color: pack.textSecondary,
                  fontSize: 12.5,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: () {
                      if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                      Navigator.of(sheetCtx).pop(false);
                    },
                    child: Text(
                      '取消',
                      style: ThemeTypography.bodyStyle(
                        color: pack.textSecondary,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '移出此分类',
                    child: SpringPressable(
                      key: const Key('vision_cluster_mute_confirm_btn'),
                      onTap: () {
                        if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                        Navigator.of(sheetCtx).pop(true);
                      },
                      borderRadius: 999,
                      rippleColor: pack.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Container(
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 11,
                          ),
                          decoration: BoxDecoration(
                            color: pack.controlActiveBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '移出此分类',
                            style: ThemeTypography.bodyStyle(
                              color: pack.controlActiveFg,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      );

      if (confirmed != true || !mounted) return;
      final muted = widget.libraryStore.mutePhotoAutoTag(
        entry.album.albumId,
        entry.photo.id,
        widget.category.storageKey,
      );
      if (muted) {
        unawaited(
          OfflineVisionService.instance.syncSearchIndex(
            widget.libraryStore,
            widget.interactionStore,
          ),
        );
        if (mounted) {
          GlassToast.show(
            this.context,
            '已永久移出「${widget.category.label}」',
            theme: _resolveLiveTheme(),
            icon: Icons.check_circle_outline_rounded,
          );
        }
      }
    } finally {
      _muteSheetOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final screenWidth = spec.width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool isTablet = spec.isTabletDevice;
    final double headerHPad = isTablet ? spec.horizontalPadding : 14.0;
    final double gridHPad = isTablet ? spec.horizontalPadding : 6.0;
    final double gridSpacing = isTablet ? 6.0 : 4.0;
    final double rawCrossWidth = math.max(
      120.0,
      screenWidth - mediaPadding.horizontal,
    );
    final double stageWidth = spec.contentMaxWidth.isFinite
        ? math.min(rawCrossWidth, spec.contentMaxWidth)
        : rawCrossWidth;
    final double availW = math.max(120.0, stageWidth - gridHPad * 2);
    final int crossAxisCount = spec.gridColumnsForWidth(
      availW,
      targetTileWidth: 158.0,
      minCols: 3,
      maxCols: 6,
    );
    final double cellLogicalWidth = math.max(
      56.0,
      (availW - gridSpacing * (crossAxisCount - 1)) / crossAxisCount,
    );

    return AnimatedBuilder(
      animation: widget.libraryStore,
      builder: (context, _) {
        final liveTheme = _resolveLiveTheme();
        final pack = liveTheme.pack;
        final entries = widget.libraryStore.publicPhotosForVisionCategory(
          widget.category,
        );
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: liveTheme.statusBarIconBrightness,
            statusBarBrightness: liveTheme.isLight
                ? Brightness.light
                : Brightness.dark,
            systemNavigationBarColor: pack.canvasBase,
            systemNavigationBarIconBrightness:
                liveTheme.statusBarIconBrightness,
          ),
          child: Scaffold(
            key: const Key('vision_cluster_page'),
            backgroundColor: pack.canvasBase,
            body: SafeArea(
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                AppResponsiveStage(
                  spec: spec,
                  horizontalPadding: headerHPad,
                  topPadding: spec.isCompactHeight ? 2 : 6,
                  bottomPadding: spec.isCompactHeight ? 4 : 8,
                  child: Row(
                    children: <Widget>[
                      GalleryBackButton(
                        key: const Key('vision_cluster_back_btn'),
                        theme: liveTheme,
                        onTap: () {
                          if (ModalRoute.of(context)?.isCurrent != true) return;
                          Navigator.of(context).pop();
                        },
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Icon(
                                  widget.category.icon,
                                  size: 17,
                                  color: pack.accent,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    widget.category.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.sectionHeadingStyle(
                                      color: pack.textPrimary,
                                      fontSize: 17,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${entries.length} 张 · 长按照片可移出此分类',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: pack.textSecondary,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: entries.isEmpty
                      ? GalleryEmptyState(
                          theme: liveTheme,
                          icon: widget.category.icon,
                          title: '「${widget.category.label}」暂无公开照片',
                          privacyBadgeLabel: '本机离线识图 · 零云端分析',
                          padding: spec.isCompactHeight
                              ? const EdgeInsets.symmetric(
                                  horizontal: 24,
                                  vertical: 12,
                                )
                              : const EdgeInsets.symmetric(
                                  horizontal: 28,
                                  vertical: 24,
                                ),
                        )
                      : AppResponsiveStage(
                          spec: spec,
                          horizontalPadding: gridHPad,
                          child: KeyedSubtree(
                            key: const Key('vision_cluster_grid'),
                            child: GridView.builder(
                              key: PageStorageKey<String>(
                                'vision_cluster_grid_${widget.category.storageKey}',
                              ),
                              padding: EdgeInsets.only(
                                top: isTablet ? 10 : 8,
                                bottom: isTablet ? 24 : 20,
                              ),
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: crossAxisCount,
                                    mainAxisSpacing: gridSpacing,
                                    crossAxisSpacing: gridSpacing,
                                  ),
                              itemCount: entries.length,
                              itemBuilder: (context, index) {
                                final entry = entries[index];
                                final photo = entry.photo;
                                final provider =
                                    PhotoImageProviders.stillForTier(
                                  photo.assetPath,
                                  tier: PhotoDecodeTier.microGrid,
                                  logicalScreenWidth: cellLogicalWidth,
                                  devicePixelRatio: dpr,
                                  isAnimated: photo.isAnimatedImage,
                                  sha256: photo.sha256,
                                );
                                final badge = photo.motionBadgeLabel;
                                return Semantics(
                                  button: true,
                                  label: photo.caption.isNotEmpty
                                      ? '${photo.caption}，点击查看大图，长按移出分类'
                                      : '查看照片，长按移出分类',
                                  child: GestureDetector(
                                    key: ValueKey<String>(
                                      'vision_cluster_photo_${photo.id}',
                                    ),
                                    onTap: () => _openViewer(
                                      context,
                                      entries,
                                      index,
                                      cellLogicalWidth,
                                      dpr,
                                    ),
                                    onLongPress: () => unawaited(
                                      _showMuteSheet(context, entry),
                                    ),
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(6),
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: <Widget>[
                                          ColoredBox(
                                            color: pack.surfaceSecondary,
                                            child: Image(
                                              image: provider,
                                              fit: BoxFit.cover,
                                              alignment: photo.smartAlignment,
                                              errorBuilder: (_, _, _) => Center(
                                                child: Icon(
                                                  Icons.image_outlined,
                                                  size: 20,
                                                  color: pack.textSecondary
                                                      .withValues(alpha: 0.4),
                                                ),
                                              ),
                                            ),
                                          ),
                                          if (badge != null)
                                            Positioned(
                                              right: 5,
                                              bottom: 5,
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 5,
                                                      vertical: 2,
                                                    ),
                                                decoration: BoxDecoration(
                                                  color: const Color(
                                                    0xB8171615,
                                                  ),
                                                  borderRadius:
                                                      BorderRadius.circular(5),
                                                ),
                                                child: Text(
                                                  badge,
                                                  style:
                                                      ThemeTypography.numeralStyle(
                                                        color: const Color(
                                                          0xFFFAF8F5,
                                                        ),
                                                        fontSize: 9.5,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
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
}
