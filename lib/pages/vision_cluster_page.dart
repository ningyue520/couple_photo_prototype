import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/vision_cluster_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/offline_vision_service.dart';
import '../services/rituals_store.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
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
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => VisionClusterPage(
        theme: theme,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        category: category,
        ritualsStore: ritualsStore,
      ),
    ),
  );
}

class VisionClusterPage extends StatelessWidget {
  const VisionClusterPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.interactionStore,
    required this.category,
    this.ritualsStore,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final VisionCategory category;
  final RitualsStore? ritualsStore;

  void _openViewer(
    BuildContext context,
    List<LibraryPhotoEntry> entries,
    int index,
    double screenWidth,
    double dpr,
  ) {
    final thumbProviders = <String, ImageProvider>{
      for (final entry in entries)
        entry.photo.id: PhotoImageProviders.stillForTier(
          entry.photo.assetPath,
          tier: PhotoDecodeTier.microGrid,
          logicalScreenWidth: screenWidth,
          devicePixelRatio: dpr,
          isAnimated: entry.photo.isAnimatedImage,
          sha256: entry.photo.sha256,
        ),
    };
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => PhotoViewerPage(
          entries: entries,
          initialIndex: index,
          interactionStore: interactionStore,
          libraryStore: libraryStore,
          thumbnailProviders: thumbProviders,
          ritualsStore: ritualsStore,
        ),
      ),
    );
  }

  Future<void> _showMuteSheet(
    BuildContext context,
    LibraryPhotoEntry entry,
  ) async {
    V3HapticsBridge.trigger('light_tap');
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x521C1917),
      builder: (sheetCtx) {
        final pack = theme.pack;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Container(
              key: const Key('vision_cluster_mute_sheet'),
              decoration: BoxDecoration(
                color: pack.cardSurface,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: pack.cardBorder, width: 0.6),
              ),
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '移出「${category.label}」？',
                    style: ThemeTypography.sectionHeadingStyle(
                      color: pack.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '仅从该智能聚落中移除，不会删除原照片，且后续重新识图不会再次误归入此分类。',
                    style: ThemeTypography.metaStyle(
                      color: pack.textSecondary,
                      fontSize: 12.5,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: <Widget>[
                      TextButton(
                        onPressed: () => Navigator.of(sheetCtx).pop(false),
                        child: Text(
                          '取消',
                          style: ThemeTypography.bodyStyle(
                            color: pack.textSecondary,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SpringPressable(
                        key: const Key('vision_cluster_mute_confirm_btn'),
                        onTap: () => Navigator.of(sheetCtx).pop(true),
                        borderRadius: 999,
                        rippleColor: pack.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 9,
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
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (confirmed != true || !context.mounted) return;
    final muted = libraryStore.mutePhotoAutoTag(
      entry.album.albumId,
      entry.photo.id,
      category.storageKey,
    );
    if (muted) {
      unawaited(
        OfflineVisionService.instance.syncSearchIndex(
          libraryStore,
          interactionStore,
        ),
      );
      if (context.mounted) {
        GlassToast.show(
          context,
          '已永久移出「${category.label}」',
          theme: theme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final crossAxisCount = screenWidth >= 540 ? 4 : 3;

    return AnimatedBuilder(
      animation: libraryStore,
      builder: (context, _) {
        final liveTheme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: libraryStore.effectiveGalleryTheme(),
          ambientTintEnabled: libraryStore.ambientTintEnabled,
        );
        final pack = liveTheme.pack;
        final entries = libraryStore.publicPhotosForVisionCategory(category);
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
                Container(
                  padding: const EdgeInsets.fromLTRB(8, 6, 16, 10),
                  decoration: BoxDecoration(
                    color: pack.canvasBase,
                    border: Border(
                      bottom: BorderSide(color: pack.cardBorder, width: 0.6),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      IconButton(
                        key: const Key('vision_cluster_back_btn'),
                        tooltip: '返回',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 19,
                          color: pack.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Icon(
                                  category.icon,
                                  size: 17,
                                  color: pack.accent,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    category.label,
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
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(28),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  category.icon,
                                  size: 38,
                                  color: pack.textSecondary.withValues(
                                    alpha: 0.5,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  '「${category.label}」暂无公开照片',
                                  textAlign: TextAlign.center,
                                  style: ThemeTypography.bodyStyle(
                                    color: pack.textSecondary,
                                    fontSize: 14,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : GridView.builder(
                          key: const Key('vision_cluster_grid'),
                          padding: const EdgeInsets.fromLTRB(6, 8, 6, 20),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: crossAxisCount,
                                mainAxisSpacing: 4,
                                crossAxisSpacing: 4,
                              ),
                          itemCount: entries.length,
                          itemBuilder: (context, index) {
                            final entry = entries[index];
                            final photo = entry.photo;
                            final provider = PhotoImageProviders.stillForTier(
                              photo.assetPath,
                              tier: PhotoDecodeTier.microGrid,
                              logicalScreenWidth: screenWidth,
                              devicePixelRatio: dpr,
                              isAnimated: photo.isAnimatedImage,
                              sha256: photo.sha256,
                            );
                            final badge = photo.motionBadgeLabel;
                            return GestureDetector(
                              key: ValueKey<String>(
                                'vision_cluster_photo_${photo.id}',
                              ),
                              onTap: () => _openViewer(
                                context,
                                entries,
                                index,
                                screenWidth,
                                dpr,
                              ),
                              onLongPress: () =>
                                  unawaited(_showMuteSheet(context, entry)),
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
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xB8171615),
                                            borderRadius: BorderRadius.circular(
                                              5,
                                            ),
                                          ),
                                          child: Text(
                                            badge,
                                            style: ThemeTypography.numeralStyle(
                                              color: const Color(0xFFFAF8F5),
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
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
}
