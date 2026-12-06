import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/haptics_service.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/album_day_chapters.dart';
import '../utils/image_providers.dart';
import 'gallery_modal_sheet.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// 弹出极净纯色精装「章节目录」浮卡（V9.0-M3 `S2`）。
Future<AlbumDayChapter?> showAlbumChapterTocSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumModel album,
  required List<AlbumDayChapter> chapters,
  required int activeChapterIndex,
}) {
  if (chapters.isEmpty) return Future<AlbumDayChapter?>.value(null);
  HapticsService.instance.trigger(HapticCue.lightTap);
  return showGalleryModalSheet<AlbumDayChapter>(
    context: context,
    theme: theme,
    showDragHandle: false,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.90,
    builder: (sheetCtx) {
      return AlbumChapterTocSheet(
        theme: theme,
        album: album,
        chapters: chapters,
        activeChapterIndex: activeChapterIndex.clamp(0, chapters.length - 1),
        onSelectChapter: (chapter) {
          if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
          HapticsService.instance.trigger(HapticCue.lightTap);
          Navigator.of(sheetCtx).pop(chapter);
        },
      );
    },
  );
}

/// 极净纯色精装章节目录浮卡：展示 `DAY 01..N`、日期、当日小标题、缩略封面与照片数。
class AlbumChapterTocSheet extends StatelessWidget {
  const AlbumChapterTocSheet({
    super.key,
    required this.theme,
    required this.album,
    required this.chapters,
    required this.activeChapterIndex,
    required this.onSelectChapter,
  });

  final AdaptivePhotoTheme theme;
  final AlbumModel album;
  final List<AlbumDayChapter> chapters;
  final int activeChapterIndex;
  final ValueChanged<AlbumDayChapter> onSelectChapter;

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool narrow = screenSize.width <= 345;
    final double maxSheetHeight = (screenSize.height * 0.72).clamp(240.0, 520.0);
    final double headerReserve = 82.0;
    final double maxListHeight = math.max(120.0, maxSheetHeight - headerReserve);
    final double textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.2);
    final double minRowHeight = narrow ? 66.0 : 72.0;
    final double estimatedRowExtent = (minRowHeight * textScale).ceilToDouble();
    final double listHeight = math.min(
      maxListHeight,
      chapters.length * estimatedRowExtent +
          math.max(0, chapters.length - 1) * 1.0 +
          8.0,
    );

    int totalPhotos = 0;
    for (final c in chapters) {
      totalPhotos += c.photos.length;
    }

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(narrow ? 12 : 16, 0, narrow ? 12 : 16, 14),
          child: OpticalRimOverlay(
            theme: theme,
            borderRadius: 24,
            inset: theme.cardBorderWidth,
            child: Container(
              key: const Key('album_chapter_toc_sheet'),
              decoration: BoxDecoration(
                color: theme.paperFrameBg,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
                boxShadow: theme.opticalCardShadows(),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const SizedBox(height: 10),
                    Center(
                      child: Container(
                        width: 34,
                        height: 3.5,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(99),
                          color: theme.dividerColor.withValues(alpha: 0.9),
                        ),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        narrow ? 16 : 20,
                        12,
                        narrow ? 16 : 20,
                        12,
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  '章节目录',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.sectionHeadingStyle(
                                    color: theme.textPrimary,
                                    fontSize: 16.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  album.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.editorialCaptionStyle(
                                    color: theme.textSecondary,
                                    fontSize: 11.8,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.surfaceSecondary.withValues(
                                alpha: theme.isLight ? 0.78 : 0.62,
                              ),
                            ),
                            child: Text(
                              '${chapters.length} 天 · $totalPhotos 帧',
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.monoMetaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.0,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(height: 0.6, color: theme.dividerColor),
                    SizedBox(
                      height: listHeight,
                      child: ListView.separated(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        physics: const BouncingScrollPhysics(),
                        itemCount: chapters.length,
                        separatorBuilder: (_, _) => Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: narrow ? 16 : 20,
                          ),
                          child: Container(
                            height: 0.6,
                            color: theme.dividerColor.withValues(alpha: 0.65),
                          ),
                        ),
                        itemBuilder: (context, index) {
                          final chapter = chapters[index];
                          final bool isActive = index == activeChapterIndex;
                          final PhotoItem? thumb = chapter.photos.isNotEmpty
                              ? chapter.photos.first
                              : null;
                          final String resolvedTitle =
                              chapter.headerTitle.trim().isNotEmpty
                              ? chapter.headerTitle.trim()
                              : (chapter.shortDateLabel.isNotEmpty
                                    ? chapter.shortDateLabel
                                    : '第 ${chapter.dayIndex} 天');

                          return SpringPressable(
                            key: Key('album_chapter_toc_item_${chapter.dateKey}'),
                            onTap: () => onSelectChapter(chapter),
                            borderRadius: 14,
                            pressedScale: 0.988,
                            rippleColor: theme.accent,
                            child: Container(
                              constraints: BoxConstraints(
                                minHeight: minRowHeight,
                              ),
                              padding: EdgeInsets.symmetric(
                                horizontal: narrow ? 16 : 20,
                                vertical: 8,
                              ),
                              color: isActive
                                  ? theme.accent.withValues(
                                      alpha: theme.isLight ? 0.07 : 0.12,
                                    )
                                  : Colors.transparent,
                              child: Row(
                                children: <Widget>[
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(10),
                                    child: SizedBox(
                                      width: narrow ? 44 : 48,
                                      height: narrow ? 44 : 48,
                                      child: thumb != null
                                          ? Image(
                                              image:
                                                  PhotoImageProviders.stillForTier(
                                                    thumb.assetPath,
                                                    tier:
                                                        PhotoDecodeTier.microGrid,
                                                    logicalScreenWidth: 72,
                                                    devicePixelRatio: dpr,
                                                    isAnimated:
                                                        thumb.isAnimatedImage,
                                                    sha256: thumb.sha256,
                                                  ),
                                              fit: BoxFit.cover,
                                              gaplessPlayback: true,
                                              errorBuilder: (_, _, _) =>
                                                  ColoredBox(
                                                    color:
                                                        theme.surfaceSecondary,
                                                  ),
                                            )
                                          : ColoredBox(
                                              color: theme.surfaceSecondary,
                                              child: Icon(
                                                Icons.photo_outlined,
                                                size: 18,
                                                color: theme.textSecondary,
                                              ),
                                            ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Row(
                                          children: <Widget>[
                                            Text(
                                              chapter.displayTag,
                                              maxLines: 1,
                                              softWrap: false,
                                              style:
                                                  ThemeTypography.monoMetaStyle(
                                                    color: isActive
                                                        ? theme.accent
                                                        : theme.textPrimary,
                                                    fontSize: 11.4,
                                                    fontWeight: FontWeight.w600,
                                                    letterSpacing: 0.5,
                                                  ),
                                            ),
                                            if (chapter
                                                .shortDateLabel
                                                .isNotEmpty) ...<Widget>[
                                              const SizedBox(width: 6),
                                              Flexible(
                                                child: Text(
                                                  '· ${chapter.shortDateLabel}',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style:
                                                      ThemeTypography.monoMetaStyle(
                                                        color:
                                                            theme.textSecondary,
                                                        fontSize: 11.0,
                                                      ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          resolvedTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.bodyStyle(
                                            color: theme.textPrimary,
                                            fontSize: narrow ? 13.2 : 14.0,
                                            fontWeight: isActive
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                            height: 1.25,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Text(
                                        '${chapter.photos.length} 帧',
                                        maxLines: 1,
                                        softWrap: false,
                                        style: ThemeTypography.monoMetaStyle(
                                          color: isActive
                                              ? theme.accent
                                              : theme.textSecondary,
                                          fontSize: 11.2,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      if (isActive)
                                        Container(
                                          width: 6,
                                          height: 6,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: theme.accent,
                                          ),
                                        )
                                      else
                                        Icon(
                                          Icons.chevron_right_rounded,
                                          size: 16,
                                          color: theme.textSecondary.withValues(
                                            alpha: 0.65,
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 6),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
