import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../services/album_library_store.dart';
import '../../services/memory_interaction_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_window_spec.dart';
import '../../theme/theme_typography.dart';
import '../../utils/album_day_chapters.dart';
import '../../utils/image_providers.dart';
import '../../widgets/framed_photo_shell.dart';
import '../../widgets/gallery_photo_card.dart';

/// 相册按天分章极净章节头（V9.0-M3 `N5`，画册流与网格双版式复用）：
/// `DAY 01 · 10.01 · 大理`（等宽 `monoMetaStyle` 编号 + `0.6px` 细线），轻点标题可编辑当日小标题。
class AlbumDayChapterHeader extends StatelessWidget {
  const AlbumDayChapterHeader({
    super.key,
    required this.chapter,
    required this.theme,
    this.anchorKey,
    this.onEditTitle,
    this.horizontalPadding = 20.0,
    this.topPadding = 18.0,
    this.bottomPadding = 10.0,
  });

  final AlbumDayChapter chapter;
  final AdaptivePhotoTheme theme;
  final GlobalKey? anchorKey;
  final ValueChanged<AlbumDayChapter>? onEditTitle;
  final double horizontalPadding;
  final double topPadding;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final String resolvedTitle = chapter.headerTitle.trim();
    final bool hasTitle = resolvedTitle.isNotEmpty;
    final String displayTitle = hasTitle ? resolvedTitle : '轻点添加当日小标题';
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final bool stackedLayout = screenWidth <= 360.0 || textScale >= 1.25;

    final Widget titleWidget = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Flexible(
          child: Text(
            displayTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.sectionHeadingStyle(
              color: hasTitle
                  ? theme.textPrimary
                  : theme.textSecondary.withValues(alpha: 0.65),
              fontSize: 13.8,
              fontWeight: hasTitle ? FontWeight.w500 : FontWeight.w400,
              height: 1.25,
            ),
          ),
        ),
        if (onEditTitle != null) ...<Widget>[
          const SizedBox(width: 5),
          Icon(
            Icons.edit_outlined,
            size: 12.5,
            color: theme.textSecondary.withValues(alpha: 0.65),
          ),
        ],
      ],
    );

    final Widget metaTagGroup = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          chapter.displayTag,
          maxLines: 1,
          softWrap: false,
          style: ThemeTypography.monoMetaStyle(
            color: theme.accent,
            fontSize: 12.0,
            letterSpacing: 0.6,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (chapter.shortDateLabel.isNotEmpty) ...<Widget>[
          const SizedBox(width: 6),
          Text(
            '·',
            style: ThemeTypography.monoMetaStyle(
              color: theme.textSecondary,
              fontSize: 11.5,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            chapter.shortDateLabel,
            maxLines: 1,
            softWrap: false,
            style: ThemeTypography.monoMetaStyle(
              color: theme.textSecondary,
              fontSize: 11.5,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ],
    );

    final Widget countBadge = Text(
      '${chapter.photos.length} 帧',
      maxLines: 1,
      softWrap: false,
      style: ThemeTypography.monoMetaStyle(
        color: theme.textSecondary,
        fontSize: 10.8,
      ),
    );

    final Widget inner = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.35,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          topPadding,
          horizontalPadding,
          bottomPadding,
        ),
        child: Container(
          key: Key('album_day_chapter_header_${chapter.dateKey}'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              GestureDetector(
                key: Key('album_day_chapter_edit_${chapter.dateKey}'),
                behavior: HitTestBehavior.opaque,
                onTap: onEditTitle == null ? null : () => onEditTitle!(chapter),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: stackedLayout
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Flexible(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: metaTagGroup,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                countBadge,
                              ],
                            ),
                            const SizedBox(height: 3),
                            titleWidget,
                          ],
                        )
                      : Row(
                          children: <Widget>[
                            Flexible(
                              flex: 0,
                              child: metaTagGroup,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '·',
                              style: ThemeTypography.monoMetaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.5,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(child: titleWidget),
                            const SizedBox(width: 8),
                            countBadge,
                          ],
                        ),
                ),
              ),
              const SizedBox(height: 6),
              Container(
                height: 0.6,
                color: theme.dividerColor.withValues(alpha: 0.78),
              ),
            ],
          ),
        ),
      ),
    );

    if (anchorKey == null) return inner;
    return KeyedSubtree(key: anchorKey, child: inner);
  }
}

/// 分支 E（`ui-v7-desk`）V7.2 / V9.0-M3 极净 Apple / Muji 相册详情画廊流：
/// 彻底零胶带、零卡片歪斜（全 0° 端正陈列），纯白大留白相片卡 + 清晰底部序号/日期/图注，
/// 支持按天分章 `DAY 01 · MM.DD · 地名/自定义小标题`（可轻点编辑），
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
    this.onPhotoTapWithProvider,
    required this.onPhotoLongPress,
    this.dayChapters,
    this.keyForChapter,
    this.onEditChapterTitle,
    this.isTabletLandscapeSplit = false,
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
  final void Function(int index, ImageProvider provider)?
  onPhotoTapWithProvider;
  final void Function(PhotoItem photo) onPhotoLongPress;
  final List<AlbumDayChapter>? dayChapters;
  final GlobalKey Function(String dateKey)? keyForChapter;
  final ValueChanged<AlbumDayChapter>? onEditChapterTitle;
  final bool isTabletLandscapeSplit;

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
    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final screenHeight = screenSize.height;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    // V11.2 仅平板设备（shortestSide >= 600）启用精装跨页排版，手机横屏 844×390 走限宽限高单栏防切半。
    final bool isTabletSpread = windowSpec.isTabletDevice;
    final bool isPhoneLandscape = windowSpec.isPhoneLandscape;
    final bool isWide = screenWidth >= 520;
    final double maxContentWidth = isPhoneLandscape
        ? (screenHeight * 1.04).clamp(320.0, 420.0)
        : (isWide ? 560.0 : double.infinity);

    final bool useDayChapters =
        dayChapters != null && dayChapters!.isNotEmpty;
    final Map<int, AlbumDayChapter> dayChapterStarts = <int, AlbumDayChapter>{};
    if (useDayChapters) {
      var cursor = 0;
      for (final chapter in dayChapters!) {
        if (chapter.photos.isEmpty) continue;
        if (cursor < photos.length) {
          dayChapterStarts[cursor] = chapter;
        }
        cursor += chapter.photos.length;
      }
    }

    final chapterStarts = <int>{};
    final photoIndices = <String, int>{};
    String lastChapterTag = '';
    for (var i = 0; i < photos.length; i++) {
      final photo = photos[i];
      photoIndices[photo.id] = i;
      if (!useDayChapters &&
          photo.chapterTag.isNotEmpty &&
          photo.chapterTag != lastChapterTag) {
        lastChapterTag = photo.chapterTag;
        chapterStarts.add(i);
      }
    }

    // 宽屏/折叠屏展开态（>= 600dp）：呈现精装对开双栏画册排版（按章自动分行配对，零拉伸变形）。
    if (isTabletSpread) {
      final rows = <({AlbumDayChapter? dayHeader, int? legacyHeaderIdx, int leftIdx, int? rightIdx})>[];
      var cursor = 0;
      while (cursor < photos.length) {
        final dayHeader = dayChapterStarts[cursor];
        final int? legacyHeader =
            dayHeader == null && chapterStarts.contains(cursor) ? cursor : null;
        final int leftIdx = cursor;
        int? rightIdx;
        if (cursor + 1 < photos.length &&
            !dayChapterStarts.containsKey(cursor + 1) &&
            !chapterStarts.contains(cursor + 1)) {
          rightIdx = cursor + 1;
          cursor += 2;
        } else {
          cursor += 1;
        }
        rows.add((
          dayHeader: dayHeader,
          legacyHeaderIdx: legacyHeader,
          leftIdx: leftIdx,
          rightIdx: rightIdx,
        ));
      }

      // 根据平板横竖屏真实右侧净宽与视口高度动态计算安全画幅比例，确保每张装裱卡在一屏内完整呼吸零裁切。
      final bool isLandscapeSplit =
          isTabletLandscapeSplit || windowSpec.useLeftNavRail;
      final double stageMaxW = isLandscapeSplit
          ? 960.0
          : windowSpec.contentMaxWidth;
      final double hEdgePad = isLandscapeSplit
          ? 12.0
          : windowSpec.horizontalPadding;
      final double rEdgePad = isLandscapeSplit
          ? 16.0
          : windowSpec.horizontalPadding;
      final double estimatedStageW = (isLandscapeSplit
              ? (screenWidth - 320.0)
              : math.min(screenWidth, stageMaxW))
          .clamp(460.0, stageMaxW);
      final double singleColCardW = math.max(
        180.0,
        (estimatedStageW - hEdgePad - rEdgePad - 20.0) * 0.5,
      );
      final double maxSafePhotoH = (screenHeight * 0.56).clamp(220.0, 460.0);
      final double minSafeSpreadRatio = (singleColCardW / maxSafePhotoH).clamp(
        0.74,
        1.12,
      );

      double resolveUnifiedPairRatio(int leftIndex, int rightIndex) {
        final double leftRaw = _aspectRatioForHint(
          photos[leftIndex].aspectHint,
        ).clamp(0.75, 1.5);
        final double rightRaw = _aspectRatioForHint(
          photos[rightIndex].aspectHint,
        ).clamp(0.75, 1.5);
        final double target;
        if (leftRaw < 0.95 && rightRaw < 0.95) {
          target = 0.85;
        } else if (leftRaw > 1.15 && rightRaw > 1.15) {
          target = 1.35;
        } else {
          target = 1.05;
        }
        return math.max(target, minSafeSpreadRatio);
      }

      Widget buildSpreadCard(int i, {double? ratioOverride}) {
        final photo = photos[i];
        final rawRatio = _aspectRatioForHint(photo.aspectHint).clamp(0.75, 1.5);
        final ratio = ratioOverride ?? math.max(rawRatio, minSafeSpreadRatio);
        final isCover = photo.id == album.coverPhotoId;
        final String frameIndexStr = (i + 1).toString().padLeft(2, '0');
        final pack = theme.pack;
        final provider = PhotoImageProviders.stillForTier(
          photo.assetPath,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: singleColCardW,
          devicePixelRatio: dpr,
          isAnimated: photo.isAnimatedImage,
          sha256: photo.sha256,
        );
        final String metaLine = photo.dateLabel.isNotEmpty
            ? '${photo.dateLabel} · ${photo.timeLabel}${photo.location.isNotEmpty ? ' · ${photo.location}' : ''}'
            : '${photo.timeLabel}${photo.location.isNotEmpty ? ' · ${photo.location}' : ''}';
        return FramedPhotoShell(
          theme: theme,
          compact: false,
          animateThemeTransition: false,
          suppressShadow: true,
          borderRadius: pack.cardRadius,
          photoRadius: pack.photoRadius,
          footer: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 13),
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
                        fontSize: 13.0,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        metaLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.monoMetaStyle(
                          color: theme.textSecondary,
                          fontSize: 11.2,
                        ),
                      ),
                    ),
                    ValueListenableBuilder<int>(
                      valueListenable:
                          interactionStore.photoInteractionListenableFor(
                            photo.id,
                          ),
                      builder: (context, _, _) {
                        final hearts = interactionStore.heartCountFor(photo);
                        if (hearts <= 0) return const SizedBox.shrink();
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const SizedBox(width: 6),
                            Icon(
                              Icons.favorite_rounded,
                              size: 12,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              '$hearts',
                              style: ThemeTypography.monoMetaStyle(
                                color: theme.accent,
                                fontSize: 11.0,
                                fontWeight: FontWeight.w600,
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
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 13.5,
                      height: 1.45,
                    ),
                  ),
                ],
              ],
            ),
          ),
          child: GalleryPhotoCard(
            photo: photo,
            provider: provider,
            theme: theme,
            lightweight: true,
            suppressShadow: true,
            imageAlignment: photo.smartAlignment,
            sourceKey: keyForPhoto(photo.id),
            hiddenPhotoIdListenable: hiddenSourcePhotoId,
            borderRadius: pack.photoRadius,
            aspectRatio: ratio,
            selectionMode: isSelecting,
            isSelected: selectedPhotoIds.contains(photo.id),
            badgeText: isCover ? '封面' : null,
            onTap: () {
              if (onPhotoTapWithProvider != null) {
                onPhotoTapWithProvider!(i, provider);
              } else {
                onPhotoTap(i);
              }
            },
            onLongPress: () => onPhotoLongPress(photo),
          ),
        );
      }

      /// 单张或奇数末张升级为「左图右注横向精装跨页大卡」，彻底消除右半屏 50% 死白。
      Widget buildFeaturedSingleSpreadCard(int i) {
        final photo = photos[i];
        final isCover = photo.id == album.coverPhotoId;
        final String frameIndexStr = (i + 1).toString().padLeft(2, '0');
        final pack = theme.pack;
        final double featureMaxH = (screenHeight * 0.62).clamp(260.0, 440.0);
        final provider = PhotoImageProviders.stillForTier(
          photo.assetPath,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: estimatedStageW * 0.56,
          devicePixelRatio: dpr,
          isAnimated: photo.isAnimatedImage,
          sha256: photo.sha256,
        );
        final String metaLine = photo.dateLabel.isNotEmpty
            ? '${photo.dateLabel} · ${photo.timeLabel}${photo.location.isNotEmpty ? ' · ${photo.location}' : ''}'
            : '${photo.timeLabel}${photo.location.isNotEmpty ? ' · ${photo.location}' : ''}';
        return Container(
          key: ValueKey<String>('album_featured_single_spread_${photo.id}'),
          decoration: BoxDecoration(
            color: theme.paperFrameBg,
            borderRadius: BorderRadius.circular(pack.cardRadius),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
            boxShadow: theme.opticalCardShadows(compact: true),
          ),
          padding: const EdgeInsets.all(14),
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.25,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  flex: 56,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: featureMaxH),
                    child: GalleryPhotoCard(
                      photo: photo,
                      provider: provider,
                      theme: theme,
                      lightweight: true,
                      suppressShadow: true,
                      imageAlignment: photo.smartAlignment,
                      sourceKey: keyForPhoto(photo.id),
                      hiddenPhotoIdListenable: hiddenSourcePhotoId,
                      borderRadius: pack.photoRadius,
                      aspectRatio: _aspectRatioForHint(photo.aspectHint)
                          .clamp(0.82, 1.48),
                      selectionMode: isSelecting,
                      isSelected: selectedPhotoIds.contains(photo.id),
                      badgeText: isCover ? '封面' : null,
                      onTap: () {
                        if (onPhotoTapWithProvider != null) {
                          onPhotoTapWithProvider!(i, provider);
                        } else {
                          onPhotoTap(i);
                        }
                      },
                      onLongPress: () => onPhotoLongPress(photo),
                    ),
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(
                  flex: 44,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Text(
                              'NO.$frameIndexStr',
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
                                style: ThemeTypography.monoMetaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          photo.caption.isNotEmpty
                              ? photo.caption
                              : album.title,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.titleStyle(
                            color: theme.textPrimary,
                            fontSize: 18.5,
                            height: 1.36,
                          ),
                        ),
                        if (photo.weatherTag.trim().isNotEmpty) ...<Widget>[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: theme.surfaceSecondary,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              photo.weatherTag,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.2,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        ValueListenableBuilder<int>(
                          valueListenable:
                              interactionStore.photoInteractionListenableFor(
                                photo.id,
                              ),
                          builder: (context, _, _) {
                            final hearts = interactionStore.heartCountFor(photo);
                            final notes = interactionStore.whispersFor(photo);
                            return Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      hearts > 0
                                          ? Icons.favorite_rounded
                                          : Icons.favorite_border_rounded,
                                      size: 14,
                                      color: theme.accent,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      hearts > 0 ? '$hearts 次心动' : '轻点看图写手记',
                                      style: ThemeTypography.metaStyle(
                                        color: theme.textSecondary,
                                        fontSize: 11.8,
                                      ),
                                    ),
                                  ],
                                ),
                                if (notes.isNotEmpty)
                                  Text(
                                    '${notes.length} 条悄悄话',
                                    style: ThemeTypography.metaStyle(
                                      color: theme.accent,
                                      fontSize: 11.8,
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }

      final double leftEdgePad = hEdgePad;
      final double rightEdgePad = rEdgePad;

      return SliverList.builder(
        itemCount: rows.length,
        itemBuilder: (context, rowIdx) {
          final row = rows[rowIdx];
          final int? legacyIdx = row.legacyHeaderIdx;
          final bool isFirstRow = rowIdx == 0;
          final bool alignSplitTop = isLandscapeSplit && isFirstRow;
          final String rowStableKey =
              'album_wide_spread_row_${photos[row.leftIdx].id}_${row.rightIdx != null ? photos[row.rightIdx!].id : 'single'}';
          final double? pairRatio = row.rightIdx != null
              ? resolveUnifiedPairRatio(row.leftIdx, row.rightIdx!)
              : null;
          return Center(
            key: ValueKey<String>(rowStableKey),
            child: ConstrainedBox(
              key: Key('album_wide_spread_row_$rowIdx'),
              constraints: BoxConstraints(maxWidth: stageMaxW),
              child: Column(
                key: alignSplitTop ? const Key('split_right_pane_top') : null,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (row.dayHeader != null)
                    AlbumDayChapterHeader(
                      chapter: row.dayHeader!,
                      theme: theme,
                      anchorKey: keyForChapter?.call(row.dayHeader!.dateKey),
                      onEditTitle: onEditChapterTitle,
                      horizontalPadding: leftEdgePad,
                      topPadding: isFirstRow
                          ? (isLandscapeSplit ? 2.0 : 18.0)
                          : 26.0,
                      bottomPadding: 12,
                    )
                  else if (legacyIdx != null)
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        leftEdgePad,
                        isFirstRow
                            ? (isLandscapeSplit ? 2.0 : 18.0)
                            : 28.0,
                        rightEdgePad,
                        12,
                      ),
                      child: _DeskChapterHeading(
                        eyebrow: photos[legacyIdx].chapterTag,
                        quote: photos[legacyIdx].chapterNote.isNotEmpty
                            ? photos[legacyIdx].chapterNote
                            : photos[legacyIdx].caption,
                        theme: theme,
                      ),
                    )
                  else if (isFirstRow && !isLandscapeSplit)
                    const SizedBox(height: 18),
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      leftEdgePad,
                      (isFirstRow && isLandscapeSplit) ? 0.0 : 4.0,
                      rightEdgePad,
                      22.0,
                    ),
                    child: row.rightIdx != null
                        ? IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                Expanded(
                                  child: buildSpreadCard(
                                    row.leftIdx,
                                    ratioOverride: pairRatio,
                                  ),
                                ),
                                const SizedBox(width: 20),
                                Expanded(
                                  child: buildSpreadCard(
                                    row.rightIdx!,
                                    ratioOverride: pairRatio,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : buildFeaturedSingleSpreadCard(row.leftIdx),
                  ),
                ],
              ),
            ),
          );
        },
      );
    }

    final double singleColEffectiveW = isPhoneLandscape
        ? math.max(240.0, maxContentWidth - 40.0)
        : (isWide ? 520.0 : math.max(240.0, screenWidth - 40.0));
    final double singleColMaxPhotoH = isPhoneLandscape
        ? (screenHeight * 0.54).clamp(170.0, 260.0)
        : double.infinity;
    final double minSafeSingleRatio = isPhoneLandscape
        ? (singleColEffectiveW / singleColMaxPhotoH).clamp(1.05, 1.52)
        : 0.65;

    return SliverList.builder(
      itemCount: photos.length,
      findChildIndexCallback: (key) =>
          key is ValueKey<String> ? photoIndices[key.value] : null,
      itemBuilder: (context, i) {
        final photo = photos[i];
        final rawRatio = _aspectRatioForHint(photo.aspectHint).clamp(0.65, 1.65);
        final ratio = math.max(rawRatio, minSafeSingleRatio);
        final isCover = photo.id == album.coverPhotoId;
        final isRecentlyAdded = libraryStore.isRecentlyAddedPhoto(photo.id);
        final String frameIndexStr = (i + 1).toString().padLeft(2, '0');
        final pack = theme.pack;
        final AlbumDayChapter? startingDayChapter = dayChapterStarts[i];

        final provider = PhotoImageProviders.stillForTier(
          photo.assetPath,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: screenWidth * 0.92,
          devicePixelRatio: dpr,
          isAnimated: photo.isAnimatedImage,
          sha256: photo.sha256,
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
                      style: ThemeTypography.monoMetaStyle(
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
                            style: ThemeTypography.monoMetaStyle(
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
          suppressShadow: true,
          borderRadius: pack.cardRadius,
          photoRadius: pack.photoRadius,
          footer: printFooter,
          child: GalleryPhotoCard(
            photo: photo,
            provider: provider,
            theme: theme,
            lightweight: true,
            suppressShadow: true,
            imageAlignment: photo.smartAlignment,
            sourceKey: keyForPhoto(photo.id),
            hiddenPhotoIdListenable: hiddenSourcePhotoId,
            borderRadius: pack.photoRadius,
            aspectRatio: ratio,
            selectionMode: isSelecting,
            isSelected: selectedPhotoIds.contains(photo.id),
            badgeText: isCover ? '封面' : null,
            onTap: () {
              if (onPhotoTapWithProvider != null) {
                onPhotoTapWithProvider!(i, provider);
              } else {
                onPhotoTap(i);
              }
            },
            onLongPress: () => onPhotoLongPress(photo),
          ),
        );

        Widget itemBlock = Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
          child: printCard,
        );

        if (isRecentlyAdded && !reduceMotion) {
          itemBlock = _EditorialCardEntrance(
            key: ValueKey<String>('editorial_in_${photo.id}'),
            duration: Duration(milliseconds: 260 + (i % 4) * 40),
            child: itemBlock,
          );
        }

        Widget column = Column(
          key: ValueKey<String>(photo.id),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (startingDayChapter != null)
              AlbumDayChapterHeader(
                chapter: startingDayChapter,
                theme: theme,
                anchorKey: keyForChapter?.call(startingDayChapter.dateKey),
                onEditTitle: onEditChapterTitle,
                topPadding: i == 0 ? 16 : 24,
                bottomPadding: 10,
              )
            else if (chapterStarts.contains(i))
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

/// 新入场画册卡纯合成层柔滑显影与微缩入场（零 `Opacity` `saveLayer` 开销）。
class _EditorialCardEntrance extends StatefulWidget {
  const _EditorialCardEntrance({
    super.key,
    required this.duration,
    required this.child,
  });

  final Duration duration;
  final Widget child;

  @override
  State<_EditorialCardEntrance> createState() => _EditorialCardEntranceState();
}

class _EditorialCardEntranceState extends State<_EditorialCardEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacityAnim;
  late final Animation<double> _scaleAnim;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration)
      ..forward();
    final curve = CurveTween(curve: Curves.easeOutCubic);
    _opacityAnim =
        Tween<double>(begin: 0.2, end: 1.0).chain(curve).animate(_controller);
    _scaleAnim =
        Tween<double>(begin: 0.95, end: 1.0).chain(curve).animate(_controller);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacityAnim,
      child: ScaleTransition(
        scale: _scaleAnim,
        child: widget.child,
      ),
    );
  }
}
