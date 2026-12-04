import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../services/album_library_store.dart';
import '../../services/memory_interaction_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/framed_photo_shell.dart';
import '../../widgets/gallery_photo_card.dart';

/// 分支 E（`ui-v7-desk`）V7.2 极净 Apple / Muji 相册详情画廊流：
/// 彻底零胶带、零卡片歪斜（全 0° 端正陈列），纯白大留白相片卡 + 清晰底部序号/日期/图注，
/// 严守 `SliverList.builder` 懒加载、`FramedPhotoShell(animateThemeTransition: false)` 与
/// `GalleryPhotoCard(suppressShadow: true)` 高刷零卡顿性能。
class DeskAlbumSpreadSliver extends StatelessWidget {
  const DeskAlbumSpreadSliver({
    super.key,
    required this.album,
    required this.photos,
    required this.theme,
    required this.libraryStore,
    required this.interactionStore,
    required this.hiddenSourcePhotoId,
    required this.isSelecting,
    required this.selectedPhotoIds,
    required this.keyForPhoto,
    required this.onPhotoTap,
    required this.onPhotoLongPress,
  });

  final AlbumModel album;
  final List<PhotoItem> photos;
  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final ValueListenable<String?> hiddenSourcePhotoId;
  final bool isSelecting;
  final Set<String> selectedPhotoIds;
  final GlobalKey Function(String photoId) keyForPhoto;
  final void Function(int index) onPhotoTap;
  final void Function(PhotoItem photo) onPhotoLongPress;

  static double _aspectRatioForHint(String hint) {
    final parsed = double.tryParse(hint);
    if (parsed != null && parsed > 0.3 && parsed < 3.0) return parsed;
    switch (hint) {
      case 'landscape':
        return 1.38;
      case 'square':
        return 1.0;
      case 'portrait':
      default:
        return 0.78;
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final bool isWide = screenWidth >= 520;
    final double maxContentWidth = isWide ? 560.0 : double.infinity;

    final chapterStarts = <int>{};
    final photoIndices = <String, int>{};
    String lastChapterTag = '';
    for (var i = 0; i < photos.length; i++) {
      final photo = photos[i];
      photoIndices[photo.id] = i;
      if (photo.chapterTag.isNotEmpty && photo.chapterTag != lastChapterTag) {
        lastChapterTag = photo.chapterTag;
        chapterStarts.add(i);
      }
    }

    return SliverList.builder(
      itemCount: photos.length,
      findChildIndexCallback: (key) =>
          key is ValueKey<String> ? photoIndices[key.value] : null,
      itemBuilder: (context, i) {
        final photo = photos[i];
        final ratio = _aspectRatioForHint(photo.aspectHint).clamp(0.65, 1.65);
        final isCover = photo.id == album.coverPhotoId;
        final isRecentlyAdded = libraryStore.isRecentlyAddedPhoto(photo.id);
        final String frameIndexStr = (i + 1).toString().padLeft(2, '0');
        final pack = theme.pack;

        final provider = PhotoImageProviders.stillForTier(
          photo.assetPath,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: screenWidth * 0.92,
          devicePixelRatio: dpr,
          isAnimated: photo.isAnimatedImage,
        );

        final String metaLine = photo.dateLabel.isNotEmpty
            ? '${photo.dateLabel} · ${photo.timeLabel}${photo.location.isNotEmpty ? ' · ${photo.location}' : ''}'
            : '${photo.timeLabel}${photo.location.isNotEmpty ? ' · ${photo.location}' : ''}';

        final Widget printFooter = Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    frameIndexStr,
                    style: ThemeTypography.numeralStyle(
                      color: theme.accent,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      metaLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ValueListenableBuilder<int>(
                    valueListenable:
                        interactionStore.extraHeartListenableFor(photo.id),
                    builder: (context, extra, _) {
                      final total = photo.initialHearts + extra;
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.favorite_rounded,
                            size: 12,
                            color: theme.accent,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            '$total',
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
              if (photo.caption.isNotEmpty) ...<Widget>[
                const SizedBox(height: 7),
                Text(
                  photo.caption,
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 14,
                    height: 1.52,
                  ),
                ),
              ],
            ],
          ),
        );

        final Widget printCard = FramedPhotoShell(
          theme: theme,
          compact: false,
          animateThemeTransition: false,
          borderRadius: pack.cardRadius,
          photoRadius: pack.photoRadius,
          frameIndexLabel: frameIndexStr,
          footer: printFooter,
          child: GalleryPhotoCard(
            photo: photo,
            provider: provider,
            theme: theme,
            lightweight: true,
            suppressShadow: true,
            sourceKey: keyForPhoto(photo.id),
            hiddenPhotoIdListenable: hiddenSourcePhotoId,
            borderRadius: pack.photoRadius,
            aspectRatio: ratio,
            selectionMode: isSelecting,
            isSelected: selectedPhotoIds.contains(photo.id),
            badgeText: isCover ? '封面' : null,
            onTap: () => onPhotoTap(i),
            onLongPress: () => onPhotoLongPress(photo),
          ),
        );

        Widget itemBlock = Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
          child: printCard,
        );

        if (isRecentlyAdded && !reduceMotion) {
          itemBlock = TweenAnimationBuilder<double>(
            key: ValueKey<String>('editorial_in_${photo.id}'),
            tween: Tween<double>(begin: 0.95, end: 1.0),
            duration: Duration(milliseconds: 260 + (i % 4) * 40),
            curve: Curves.easeOutCubic,
            builder: (context, val, child) => Opacity(
              opacity: ((val - 0.95) / 0.05).clamp(0.2, 1.0),
              child: Transform.scale(scale: val, child: child),
            ),
            child: itemBlock,
          );
        }

        Widget column = Column(
          key: ValueKey<String>(photo.id),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (chapterStarts.contains(i))
              Padding(
                padding: EdgeInsets.fromLTRB(20, i == 0 ? 18 : 30, 20, 12),
                child: _DeskChapterHeading(
                  eyebrow: photo.chapterTag,
                  quote: photo.chapterNote.isNotEmpty
                      ? photo.chapterNote
                      : photo.caption,
                  theme: theme,
                ),
              )
            else if (i == 0)
              const SizedBox(height: 16),
            itemBlock,
          ],
        );

        if (isWide) {
          column = Center(
            key: ValueKey<String>(photo.id),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxContentWidth),
              child: column,
            ),
          );
        }
        return column;
      },
    );
  }
}

class _DeskChapterHeading extends StatelessWidget {
  const _DeskChapterHeading({
    required this.eyebrow,
    required this.quote,
    required this.theme,
  });

  final String eyebrow;
  final String quote;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Container(
              width: 16,
              height: 1.5,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(99),
                color: theme.accent,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                eyebrow,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: theme.accent,
                  fontSize: 12,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        if (quote.isNotEmpty) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            quote,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 16.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ],
    );
  }
}
