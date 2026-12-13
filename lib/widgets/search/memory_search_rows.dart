part of '../memory_search_sheet.dart';

/// 统一高亮文本构造器：支持直接子串与全离线拼音/首字母命中区间高亮。
TextSpan _buildHighlightedTextSpan({
  required String text,
  required String query,
  required TextStyle baseStyle,
  required Color highlightColor,
}) {
  final range = OfflinePinyinHelper.findMatchRange(text, query);
  if (range == null ||
      range.start < 0 ||
      range.end > text.length ||
      range.start >= range.end) {
    return TextSpan(text: text, style: baseStyle);
  }
  return TextSpan(
    style: baseStyle,
    children: <InlineSpan>[
      if (range.start > 0) TextSpan(text: text.substring(0, range.start)),
      TextSpan(
        text: text.substring(range.start, range.end),
        style: baseStyle.copyWith(
          color: highlightColor,
          fontWeight: FontWeight.w600,
        ),
      ),
      if (range.end < text.length) TextSpan(text: text.substring(range.end)),
    ],
  );
}

class _TabletSearchPhotoCard extends StatelessWidget {
  const _TabletSearchPhotoCard({
    required this.item,
    required this.query,
    required this.theme,
    required this.dpr,
    required this.hasVoice,
    required this.onTap,
  });

  final ({LibraryPhotoEntry entry, String matchHint}) item;
  final String query;
  final AdaptivePhotoTheme theme;
  final double dpr;
  final bool hasVoice;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final photo = item.entry.photo;
    final tone = PhotoColorTone.classifyPhoto(photo);
    final String? motionBadge = photo.motionBadgeLabel;

    return SpringPressable(
      onTap: onTap,
      borderRadius: 16,
      rippleColor: theme.accent,
      child: OpticalSurfaceCard(
        theme: theme,
        borderRadius: 16,
        compact: true,
        elevation: 0.72,
        borderWidth: 0.6,
        color: theme.pack.glassFillElevated,
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  Image(
                    image: PhotoImageProviders.stillForTier(
                      photo.assetPath,
                      tier: PhotoDecodeTier.microGrid,
                      logicalScreenWidth: 260,
                      devicePixelRatio: dpr,
                      isAnimated: photo.isAnimatedImage,
                      sha256: photo.sha256,
                    ),
                    fit: BoxFit.cover,
                    alignment: photo.smartAlignment,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => ColoredBox(
                      color: theme.surfaceSecondary,
                      child: Center(
                        child: Icon(
                          Icons.broken_image_outlined,
                          size: 24,
                          color: theme.textSecondary,
                        ),
                      ),
                    ),
                  ),
                  if (motionBadge != null || hasVoice)
                    Positioned(
                      top: 7,
                      right: 7,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (motionBadge != null)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5.5,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(6),
                                color: theme.pack.opticalShadowInk.withValues(
                                  alpha: 0.46,
                                ),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.20),
                                  width: 0.5,
                                ),
                              ),
                              child: Text(
                                motionBadge,
                                style: ThemeTypography.monoMetaStyle(
                                  color: Colors.white,
                                  fontSize: 8.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          if (hasVoice) ...<Widget>[
                            if (motionBadge != null) const SizedBox(width: 4),
                            Container(
                              padding: const EdgeInsets.all(3.5),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.pack.opticalShadowInk.withValues(
                                  alpha: 0.46,
                                ),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.20),
                                  width: 0.5,
                                ),
                              ),
                              child: const Icon(
                                Icons.graphic_eq_rounded,
                                size: 11,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
              child: clampResponsiveTextScale(
                context: context,
                maxScale: 1.25,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      photo.dateLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2.5),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Container(
                          width: 6.5,
                          height: 6.5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: tone.swatchColor,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: 0.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4.5),
                        Flexible(
                          child: Text.rich(
                            _buildHighlightedTextSpan(
                              text: item.matchHint,
                              query: query,
                              baseStyle: ThemeTypography.metaStyle(
                                color: theme.textPrimary,
                                fontSize: 11.6,
                                height: 1.25,
                              ),
                              highlightColor: theme.accent,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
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
}

class _SearchAlbumRow extends StatelessWidget {
  const _SearchAlbumRow({
    required this.album,
    required this.query,
    required this.theme,
    required this.dpr,
    required this.onTap,
    this.coverPhoto,
    this.visiblePhotoCount,
  });

  final AlbumModel album;
  final PhotoItem? coverPhoto;
  final int? visiblePhotoCount;
  final String query;
  final AdaptivePhotoTheme theme;
  final double dpr;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cover = coverPhoto;
    final int photoCount = visiblePhotoCount ?? album.photos.length;
    final Alignment coverAlign = album.hasCustomCoverCrop
        ? album.coverAlignment
        : (cover?.smartAlignment ?? Alignment.center);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        rippleColor: theme.accent,
        child: OpticalSurfaceCard(
          theme: theme,
          borderRadius: 16,
          compact: true,
          suppressShadow: true,
          padding: const EdgeInsets.all(10),
          child: Row(
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: cover != null
                      ? Image(
                          image: PhotoImageProviders.stillForTier(
                            cover.assetPath,
                            tier: PhotoDecodeTier.microGrid,
                            logicalScreenWidth: 360,
                            devicePixelRatio: dpr,
                            isAnimated: cover.isAnimatedImage,
                            sha256: cover.sha256,
                          ),
                          fit: BoxFit.cover,
                          alignment: coverAlign,
                          errorBuilder: (_, _, _) => ColoredBox(
                            color: theme.accentSoft,
                            child: Icon(
                              Icons.photo_album_outlined,
                              size: 20,
                              color: theme.accent,
                            ),
                          ),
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
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text.rich(
                      _buildHighlightedTextSpan(
                        text: album.title,
                        query: query,
                        baseStyle: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 14.8,
                          fontWeight: FontWeight.w500,
                        ),
                        highlightColor: theme.accent,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      album.category.trim().isNotEmpty
                          ? '${album.category} · ${album.date} · $photoCount 帧'
                          : '${album.date} · $photoCount 帧',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.4,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: theme.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchPhotoRow extends StatelessWidget {
  const _SearchPhotoRow({
    required this.item,
    required this.query,
    required this.theme,
    required this.dpr,
    required this.hasVoice,
    required this.onTap,
  });

  final ({LibraryPhotoEntry entry, String matchHint}) item;
  final String query;
  final AdaptivePhotoTheme theme;
  final double dpr;
  final bool hasVoice;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final photo = item.entry.photo;
    final tone = PhotoColorTone.classifyPhoto(photo);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        rippleColor: theme.accent,
        child: OpticalSurfaceCard(
          theme: theme,
          borderRadius: 16,
          compact: true,
          suppressShadow: true,
          padding: const EdgeInsets.all(10),
          child: Row(
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Image(
                    image: PhotoImageProviders.stillForTier(
                      photo.assetPath,
                      tier: PhotoDecodeTier.microGrid,
                      logicalScreenWidth: 360,
                      devicePixelRatio: dpr,
                      isAnimated: photo.isAnimatedImage,
                      sha256: photo.sha256,
                    ),
                    fit: BoxFit.cover,
                    alignment: photo.smartAlignment,
                    errorBuilder: (_, _, _) => ColoredBox(
                      color: theme.accentSoft,
                      child: Icon(
                        Icons.broken_image_outlined,
                        size: 20,
                        color: theme.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text.rich(
                      _buildHighlightedTextSpan(
                        text: item.matchHint,
                        query: query,
                        baseStyle: ThemeTypography.bodyStyle(
                          color: theme.textPrimary,
                          fontSize: 13.8,
                          height: 1.35,
                        ),
                        highlightColor: theme.accent,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: <Widget>[
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: tone.swatchColor,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: 0.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            '${item.entry.album.title} · ${photo.dateLabel} ${photo.timeLabel}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.monoMetaStyle(
                              color: theme.textSecondary,
                              fontSize: 11.2,
                            ),
                          ),
                        ),
                        if (hasVoice) ...<Widget>[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.graphic_eq_rounded,
                            size: 13,
                            color: theme.accent,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: theme.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}
