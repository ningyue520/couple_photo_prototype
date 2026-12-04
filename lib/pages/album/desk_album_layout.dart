import 'dart:math' as math;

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

/// 分支 E（`ui-v7-desk`）相册详情页专属错落相纸流：
/// 模拟「摊开整叠相纸在桌上慢慢翻」的质感——每张相纸带有 `-1.2° ~ +1.2°` 的
/// 确定性微弱自然角度（随索引与照片 ID 固定，build 间零抖动），
/// 严守 `SliverList.builder` 懒加载与零 `BackdropFilter` 性能铁律。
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

  /// 最大微倾角（±1.2°）。
  static const double maxTiltDegrees = 1.2;
  static const double maxTiltRadians = maxTiltDegrees * math.pi / 180.0;

  /// 确定性自然角度（`-1.2° ~ +1.2°`）：基于 `photoId` 与索引固定分布，绝不在 build 间抖动。
  static double deterministicTiltRadians(String photoId, int index) {
    // FNV-1a 32-bit hash 混合索引，确保同一张照片任何时候渲染角度完全一致
    int hash = 0x811c9dc5 ^ (index * 31);
    for (final unit in photoId.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    final double unit = (hash % 1000) / 999.0; // [0.0, 1.0]
    // 为保证相邻相纸摊开时呈现自然左右微错落感，结合奇偶微弱倾向
    final double magnitude = 0.25 + 0.75 * unit; // [0.25, 1.0] -> 0.3° ~ 1.2°
    final bool tiltLeft = index.isEven ? (hash % 5 != 0) : (hash % 5 == 0);
    final double signed = tiltLeft ? -magnitude : magnitude;
    return (signed * maxTiltRadians).clamp(-maxTiltRadians, maxTiltRadians);
  }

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
        final isLandscape = ratio >= 1.05;
        final double horizontalPad = isLandscape ? 20.0 : 22.0;
        final double widthFraction = isLandscape ? 0.94 : 0.82;
        final bool alignLeft = i.isEven;
        final bool isCover = photo.id == album.coverPhotoId;
        final bool isRecentlyAdded = libraryStore.isRecentlyAddedPhoto(photo.id);
        final String frameIndexStr = (i + 1).toString().padLeft(2, '0');
        final double tiltAngle = reduceMotion
            ? 0.0
            : deterministicTiltRadians(photo.id, i);

        final provider = PhotoImageProviders.stillForTier(
          photo.assetPath,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: screenWidth * widthFraction,
          devicePixelRatio: dpr,
          isAnimated: photo.isAnimatedImage,
        );

        Widget printCard = Transform.rotate(
          angle: tiltAngle,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(theme.cardRadius),
              boxShadow: <BoxShadow>[
                // 桌面摊开相纸的柔和接触底影
                BoxShadow(
                  color: theme.isLight
                      ? const Color(0x16221C16)
                      : Colors.black.withValues(alpha: 0.34),
                  blurRadius: 16,
                  spreadRadius: -3,
                  offset: const Offset(3, 8),
                ),
              ],
            ),
            child: FramedPhotoShell(
              theme: theme,
              compact: true,
              borderRadius: theme.cardRadius,
              photoRadius: theme.photoRadius,
              frameIndexLabel: frameIndexStr,
              child: GalleryPhotoCard(
                photo: photo,
                provider: provider,
                theme: theme,
                sourceKey: keyForPhoto(photo.id),
                hiddenPhotoIdListenable: hiddenSourcePhotoId,
                borderRadius: theme.photoRadius,
                aspectRatio: ratio,
                selectionMode: isSelecting,
                isSelected: selectedPhotoIds.contains(photo.id),
                badgeText: isCover ? '封面' : null,
                onTap: () => onPhotoTap(i),
                onLongPress: () => onPhotoLongPress(photo),
              ),
            ),
          ),
        );

        Widget itemBlock = Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalPad,
            0,
            horizontalPad,
            30,
          ),
          child: Align(
            alignment: alignLeft ? Alignment.centerLeft : Alignment.centerRight,
            child: FractionallySizedBox(
              widthFactor: widthFraction,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  printCard,
                  const SizedBox(height: 11),
                  Row(
                    children: <Widget>[
                      Text(
                        frameIndexStr,
                        style: ThemeTypography.numeralStyle(
                          color: theme.accent,
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${photo.timeLabel} · ${photo.location}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.secondaryMetaStyle.copyWith(
                            fontSize: 12,
                            color: theme.textSecondary,
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ValueListenableBuilder<int>(
                        valueListenable: interactionStore
                            .extraHeartListenableFor(photo.id),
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
                                style: AppTheme.secondaryMetaStyle.copyWith(
                                  fontSize: 11.5,
                                  color: theme.textSecondary,
                                  fontFeatures: ThemeTypography.tabularFigures,
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                  if (photo.caption.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 5),
                    Text(
                      photo.caption,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.bodyStyle.copyWith(
                        fontSize: 14.5,
                        height: 1.5,
                        color: theme.textPrimary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );

        if (isRecentlyAdded && !reduceMotion) {
          itemBlock = TweenAnimationBuilder<double>(
            key: ValueKey<String>('editorial_in_${photo.id}'),
            tween: Tween<double>(begin: 0.93, end: 1.0),
            duration: Duration(milliseconds: 280 + (i % 4) * 45),
            curve: Curves.easeOutBack,
            builder: (context, val, child) => Opacity(
              opacity: ((val - 0.93) / 0.07).clamp(0.2, 1.0),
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
                padding: EdgeInsets.fromLTRB(20, i == 0 ? 18 : 34, 20, 14),
                child: _DeskChapterHeading(
                  eyebrow: photo.chapterTag,
                  quote: photo.chapterNote.isNotEmpty
                      ? photo.chapterNote
                      : photo.caption,
                  theme: theme,
                ),
              )
            else if (i == 0)
              const SizedBox(height: 18),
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
              width: 18,
              height: 1.2,
              color: theme.accent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                eyebrow,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.secondaryMetaStyle.copyWith(
                  fontSize: 12,
                  letterSpacing: 1.4,
                  color: theme.accent,
                  fontWeight: FontWeight.w500,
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
            style: AppTheme.chapterQuoteStyle.copyWith(
              fontSize: 17,
              color: theme.textPrimary,
            ),
          ),
        ],
      ],
    );
  }
}
