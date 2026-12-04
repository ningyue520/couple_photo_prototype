import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../theme/app_theme.dart';
import '../../utils/image_providers.dart';
import '../../widgets/card_swap_stack.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';

/// 分类空画廊引导状态。
class HomeEmptyCategoryState extends StatelessWidget {
  const HomeEmptyCategoryState({
    super.key,
    required this.category,
    required this.theme,
    required this.safeBottom,
    required this.onCreateAlbum,
  });

  final String category;
  final AdaptivePhotoTheme theme;
  final double safeBottom;
  final VoidCallback onCreateAlbum;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(28, 0, 28, safeBottom + 76),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Icon(
            Icons.photo_album_outlined,
            size: 44,
            color: theme.textSecondary.withValues(alpha: 0.60),
          ),
          const SizedBox(height: 12),
          Text(
            category == '全部' ? '私人画廊还是空的' : '「$category」里还没有相册',
            style: AppTheme.chapterQuoteStyle.copyWith(
              color: theme.textPrimary,
              fontSize: 16.5,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            category == '全部'
                ? '新建第一本专属影集，把合照与日常收进画廊'
                : '新建一本专属影集，把合照与风景按主题收进画廊',
            textAlign: TextAlign.center,
            style: AppTheme.secondaryMetaStyle.copyWith(
              color: theme.textSecondary,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 18),
          SpringPressable(
            onTap: onCreateAlbum,
            borderRadius: 999,
            rippleColor: theme.accent,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 22,
                vertical: 11,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: theme.controlActiveBg,
              ),
              child: Text(
                category == '全部' ? '创建第一本相册' : '创建「$category」相册',
                style: TextStyle(
                  color: theme.controlActiveFg,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 置顶全宽精装实体相纸装裱画报卡。
class HomeFeaturedAlbumCard extends StatelessWidget {
  const HomeFeaturedAlbumCard({
    super.key,
    required this.album,
    required this.albumTheme,
    required this.screenWidth,
    required this.dpr,
    required this.tilt,
    required this.highlightNew,
    required this.onOpenAlbum,
    required this.onLongPress,
    required this.onPlayAlbum,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme albumTheme;
  final double screenWidth;
  final double dpr;
  final Offset tilt;
  final bool highlightNew;
  final VoidCallback onOpenAlbum;
  final VoidCallback onLongPress;
  final VoidCallback onPlayAlbum;

  @override
  Widget build(BuildContext context) {
    final cover = album.coverPhotoOrNull;

    Widget card = GestureDetector(
      onLongPress: onLongPress,
      child: SpringPressable(
        onTap: onOpenAlbum,
        borderRadius: 24,
        pressedScale: 0.975,
        rippleColor: albumTheme.accent,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            color: albumTheme.paperFrameBg,
            border: Border.all(color: albumTheme.cardBorderColor),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: albumTheme.subtleShadowColor,
                blurRadius: 26,
                spreadRadius: -2,
                offset: const Offset(0, 12),
              ),
              BoxShadow(
                color: albumTheme.photoAmbientGlowColor,
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: AspectRatio(
                    aspectRatio: 1.62,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        if (cover != null)
                          Image(
                            image: PhotoImageProviders.stillForTier(
                              cover.assetPath,
                              tier: PhotoDecodeTier.fullHero,
                              logicalScreenWidth: screenWidth,
                              devicePixelRatio: dpr,
                              isAnimated: cover.isAnimatedImage,
                            ),
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                          )
                        else
                          HomeEmptyCoverPlaceholder(
                            album: album,
                            albumTheme: albumTheme,
                            showSubtitle: true,
                          ),
                        Positioned.fill(
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: <Color>[
                                    Colors.transparent,
                                    Colors.black.withValues(alpha: 0.08),
                                  ],
                                  stops: const <double>[0.72, 1.0],
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned.fill(
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: Colors.white.withValues(
                                    alpha: albumTheme.isLight ? 0.42 : 0.14,
                                  ),
                                  width: 0.6,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          top: 10,
                          left: 10,
                          child: LiquidGlassContainer(
                            borderRadius: 999,
                            blurSigma: 0,
                            enableBlur: false,
                            isDark: true,
                            fillColor: const Color(0x96181513),
                            accentOverride: albumTheme.accent,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                if (album.isPinned) ...<Widget>[
                                  Icon(
                                    Icons.push_pin_rounded,
                                    size: 11,
                                    color: albumTheme.accent,
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                Text(
                                  album.category,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.white,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 11, 12, 13),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            album.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.albumTitleStyle.copyWith(
                              fontSize: 20.5,
                              height: 1.22,
                              color: albumTheme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${album.date} · ${album.photos.length} 帧记忆',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              fontSize: 11.5,
                              color: albumTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    JewelPlayButton(
                      size: 44,
                      tilt: tilt,
                      theme: albumTheme,
                      accentColor: albumTheme.accent,
                      semanticLabel: '放映回忆',
                      onPressed: onPlayAlbum,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (highlightNew) {
      card = TweenAnimationBuilder<double>(
        key: ValueKey<String>('new_album_${album.albumId}'),
        tween: Tween<double>(begin: 0.92, end: 1.0),
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeOutBack,
        builder: (context, scale, child) => Transform.scale(
          scale: scale,
          child: ShimmerSweep(
            borderRadius: 24,
            tintColor: albumTheme.accent,
            child: child!,
          ),
        ),
        child: card,
      );
    }
    return card;
  }
}

/// 空相册封面渐变占位。
class HomeEmptyCoverPlaceholder extends StatelessWidget {
  const HomeEmptyCoverPlaceholder({
    super.key,
    required this.album,
    required this.albumTheme,
    this.showSubtitle = false,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme albumTheme;
  final bool showSubtitle;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            albumTheme.surfaceSecondary,
            albumTheme.surfacePrimary,
          ],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.photo_library_outlined,
              size: showSubtitle ? 40 : 32,
              color: albumTheme.textSecondary.withValues(alpha: 0.72),
            ),
            if (showSubtitle && album.subtitle.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  album.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    color: albumTheme.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 全宽精装横向 CardSwap 3D 叠牌画册宽卡（所有次级相册统一保留）。
class HomeHorizontalAlbumCard extends StatefulWidget {
  const HomeHorizontalAlbumCard({
    super.key,
    required this.album,
    required this.pageTheme,
    required this.albumTheme,
    required this.screenWidth,
    required this.dpr,
    required this.highlightNew,
    required this.onOpenAlbum,
    required this.onLongPress,
    required this.onPlayAlbum,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme pageTheme;
  final AdaptivePhotoTheme albumTheme;
  final double screenWidth;
  final double dpr;
  final bool highlightNew;
  final VoidCallback onOpenAlbum;
  final VoidCallback onLongPress;
  final VoidCallback onPlayAlbum;

  @override
  State<HomeHorizontalAlbumCard> createState() =>
      _HomeHorizontalAlbumCardState();
}

class _HomeHorizontalAlbumCardState extends State<HomeHorizontalAlbumCard> {
  int _frontIndex = 0;

  @override
  void didUpdateWidget(covariant HomeHorizontalAlbumCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.album.photos.isEmpty ||
        _frontIndex >= widget.album.photos.length) {
      _frontIndex = 0;
    }
  }

  String _resolveSnippet() {
    final photos = widget.album.photos;
    if (photos.isNotEmpty) {
      final safeIdx = _frontIndex.clamp(0, photos.length - 1);
      final caption = photos[safeIdx].caption.trim();
      if (caption.isNotEmpty) return caption;
    }
    final sub = widget.album.subtitle.trim();
    if (sub.isNotEmpty) return sub;
    return '轻触翻阅此刻的光影故事';
  }

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final pageTheme = widget.pageTheme;
    final albumTheme = widget.albumTheme;
    final photos = album.photos;
    final snippet = _resolveSnippet();
    final bool hasMultiple = photos.length >= 2;
    final String countText = hasMultiple
        ? '${_frontIndex + 1} / ${photos.length} 帧'
        : '${photos.length} 帧记忆';

    Widget card = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: widget.onLongPress,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          color: pageTheme.cardSurfaceBg,
          border: Border.all(color: pageTheme.cardBorderColor),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: pageTheme.subtleShadowColor,
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            CardSwapStack(
              photos: photos,
              theme: pageTheme,
              screenWidth: widget.screenWidth,
              devicePixelRatio: widget.dpr,
              onSingleCardTap: widget.onOpenAlbum,
              onFrontPhotoChanged: (idx) {
                if (!mounted || idx == _frontIndex) return;
                setState(() => _frontIndex = idx);
              },
            ),
            const SizedBox(width: 14),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onOpenAlbum,
                child: SizedBox(
                  height: 130,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: albumTheme.accent.withValues(
                                alpha: pageTheme.isLight ? 0.14 : 0.22,
                              ),
                            ),
                            child: Text(
                              album.category,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w500,
                                color: albumTheme.accent,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              album.date,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 11.5,
                                color: pageTheme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        album.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.chapterQuoteStyle.copyWith(
                          fontSize: 17,
                          height: 1.22,
                          fontWeight: FontWeight.w500,
                          color: pageTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final int snippetLines =
                                constraints.maxHeight >= 34 ? 2 : 1;
                            return Align(
                              alignment: Alignment.centerLeft,
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 240),
                                layoutBuilder:
                                    (currentChild, previousChildren) => Stack(
                                  alignment: Alignment.centerLeft,
                                  children: <Widget>[
                                    ...previousChildren,
                                    ?currentChild,
                                  ],
                                ),
                                child: Text(
                                  snippet,
                                  key: ValueKey<String>(
                                    '${album.albumId}_${_frontIndex}_$snippet',
                                  ),
                                  maxLines: snippetLines,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 12.5,
                                    height: 1.4,
                                    color: pageTheme.textSecondary,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Flexible(
                                  child: Text(
                                    countText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTheme.secondaryMetaStyle.copyWith(
                                      fontSize: 11.5,
                                      color: pageTheme.textSecondary,
                                    ),
                                  ),
                                ),
                                if (hasMultiple) ...<Widget>[
                                  const SizedBox(width: 5),
                                  Icon(
                                    Icons.layers_outlined,
                                    size: 12,
                                    color: pageTheme.textSecondary.withValues(
                                      alpha: 0.78,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: widget.onPlayAlbum,
                            child: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: pageTheme.controlActiveBg,
                              ),
                              child: Icon(
                                Icons.play_arrow_rounded,
                                size: 17,
                                color: pageTheme.controlActiveFg,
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
          ],
        ),
      ),
    );

    if (widget.highlightNew) {
      card = TweenAnimationBuilder<double>(
        key: ValueKey<String>('new_h_card_${album.albumId}'),
        tween: Tween<double>(begin: 0.94, end: 1.0),
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutBack,
        builder: (context, scale, child) => Transform.scale(
          scale: scale,
          child: ShimmerSweep(
            borderRadius: 22,
            tintColor: albumTheme.accent,
            child: child!,
          ),
        ),
        child: card,
      );
    }
    return card;
  }
}

/// 1~2 本相册时的克制补白新建入口卡片。
class HomeCreateAlbumInlineTile extends StatelessWidget {
  const HomeCreateAlbumInlineTile({
    super.key,
    required this.theme,
    required this.coupleSignature,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final String coupleSignature;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SpringPressable(
      onTap: onTap,
      borderRadius: 18,
      rippleColor: theme.accent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: theme.cardSurfaceBg.withValues(alpha: 0.65),
          border: Border.all(color: theme.cardBorderColor),
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.controlActiveBg.withValues(
                  alpha: theme.isLight ? 0.08 : 0.14,
                ),
              ),
              child: Icon(
                Icons.add_rounded,
                size: 18,
                color: theme.textPrimary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '收录下一本专属影集',
                    style: AppTheme.bodyStyle.copyWith(
                      fontSize: 14,
                      color: theme.textPrimary,
                    ),
                  ),
                  Text(
                    coupleSignature,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 11.5,
                      color: theme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 19,
              color: theme.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}
