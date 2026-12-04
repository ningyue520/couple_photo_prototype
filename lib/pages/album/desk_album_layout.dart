import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../services/album_library_store.dart';
import '../../services/memory_interaction_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/gallery_theme_pack.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/framed_photo_shell.dart';
import '../../widgets/gallery_photo_card.dart';

/// 分支 E（`ui-v7-desk`）相册详情页专属错落相纸流：
/// 模拟「摊开整叠实体相纸在桌上慢慢翻」的质感——每张相纸顶部带半透明桌面纸胶带意象、
/// 底部为实体银盐宽底边签名区（含等宽序号、端正时间地点标与 4–6 行完整图注），
/// 整体以 `-1.2° ~ +1.2°` 确定性自然角度微倾摊开，严守 `SliverList.builder` 懒加载与零多余阴影。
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
    int hash = 0x811c9dc5 ^ (index * 31);
    for (final unit in photoId.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    final double unit = (hash % 1000) / 999.0; // [0.0, 1.0]
    final double magnitude = 0.25 + 0.75 * unit; // 0.3° ~ 1.2°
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

        final String metaLine = photo.dateLabel.isNotEmpty
            ? '${photo.dateLabel} · ${photo.timeLabel}${photo.location.isNotEmpty ? ' · ${photo.location}' : ''}'
            : '${photo.timeLabel}${photo.location.isNotEmpty ? ' · ${photo.location}' : ''}';

        // 实体相纸宽底边签名区（纳入 FramedPhotoShell 纸面内部，与桌面摊开拍立得相纸统一质感）
        final Widget printFooter = Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 13),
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
                      fontSize: 14,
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
                const SizedBox(height: 6),
                Text(
                  photo.caption,
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
              ],
            ],
          ),
        );

        // 仅使用 FramedPhotoShell 自带阴影（剥离外层多余 BoxShadow 避免 3 层叠影），
        // 顶部叠加极轻半透明和纸贴条意象强化实体桌面摊开感。
        final Widget printCard = Transform.rotate(
          angle: tiltAngle,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.topCenter,
            children: <Widget>[
              FramedPhotoShell(
                theme: theme,
                compact: false,
                borderRadius: theme.cardRadius,
                photoRadius: theme.photoRadius,
                framePadding: const EdgeInsets.fromLTRB(9, 9, 9, 0),
                frameIndexLabel: frameIndexStr,
                footer: printFooter,
                child: GalleryPhotoCard(
                  photo: photo,
                  provider: provider,
                  theme: theme,
                  lightweight: true,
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
              Positioned(
                top: -4,
                child: IgnorePointer(
                  child: _DeskWashiTapeStrip(
                    theme: theme,
                    tiltSign: tiltAngle >= 0 ? -1.0 : 1.0,
                  ),
                ),
              ),
            ],
          ),
        );

        Widget itemBlock = Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalPad,
            6,
            horizontalPad,
            26,
          ),
          child: Align(
            alignment: alignLeft ? Alignment.centerLeft : Alignment.centerRight,
            child: FractionallySizedBox(
              widthFactor: widthFraction,
              child: printCard,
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
                padding: EdgeInsets.fromLTRB(20, i == 0 ? 18 : 32, 20, 12),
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

/// 桌面实体相纸顶部轻量半透明和纸贴条（低饱和、15% 克制存在感，随 5 套主题调和）。
class _DeskWashiTapeStrip extends StatelessWidget {
  const _DeskWashiTapeStrip({
    required this.theme,
    required this.tiltSign,
  });

  final AdaptivePhotoTheme theme;
  final double tiltSign;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final Color tapeColor = switch (pack.id) {
      GalleryThemeId.warmPaper => const Color(0xCCEDE2D2),
      GalleryThemeId.seaSalt => const Color(0xCCE3ECF0),
      GalleryThemeId.teaHerb => const Color(0xCCE5ECE2),
      GalleryThemeId.eveningCinema => const Color(0x99352F29),
      GalleryThemeId.porcelain => const Color(0xCCF0EFEA),
    };
    return Transform.rotate(
      angle: tiltSign * 0.045,
      child: Container(
        width: 30,
        height: 9,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(2),
          color: tapeColor,
          border: Border.all(
            color: pack.accent.withValues(alpha: theme.isLight ? 0.22 : 0.28),
            width: 0.5,
          ),
        ),
      ),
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
                style: ThemeTypography.metaStyle(
                  color: theme.accent,
                  fontSize: 12,
                  letterSpacing: 1.4,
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
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ],
    );
  }
}
