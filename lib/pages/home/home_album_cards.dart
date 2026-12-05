import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/card_swap_stack.dart';
import '../../widgets/framed_photo_shell.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';

/// 分类空画廊引导状态：默认包裹随五套主题换装的实体空白装裱卡 [HomeEmptyGalleryCard]，
/// 亦支持各视觉分支注入专属桌面/陈列空态场景 [customBody]。
class HomeEmptyCategoryState extends StatelessWidget {
  const HomeEmptyCategoryState({
    super.key,
    required this.category,
    required this.theme,
    required this.safeBottom,
    required this.onCreateAlbum,
    this.customBody,
  });

  final String category;
  final AdaptivePhotoTheme theme;
  final double safeBottom;
  final VoidCallback onCreateAlbum;
  final Widget? customBody;

  @override
  Widget build(BuildContext context) {
    final Widget content = customBody ??
        Padding(
          padding: EdgeInsets.fromLTRB(24, 8, 24, safeBottom + 104),
          child: Center(
            child: HomeEmptyGalleryCard(
              category: category,
              theme: theme,
              onCreateAlbum: onCreateAlbum,
            ),
          ),
        );
    // 已处于外层纵向 CustomScrollView(SliverFillRemaining) 内时复用外层滚动，避免双 Scrollable 冲突；
    // 独立嵌入固定高度容器时自动套 SingleChildScrollView 防止极小屏遇手势条溢出。
    if (Scrollable.maybeOf(context, axis: Axis.vertical) != null) {
      return content;
    }
    return SingleChildScrollView(
      primary: false,
      physics: const BouncingScrollPhysics(),
      child: content,
    );
  }
}

/// V7.2 极净纯色空白浮卡引导：
/// 统一为 Apple/Muji 纯白（或暖炭）圆角浮卡 + 0.6px 发丝描边 + 双层柔弥散影（零齿孔/邮戳/插角/回纹/展签）。
class HomeEmptyGalleryCard extends StatelessWidget {
  const HomeEmptyGalleryCard({
    super.key,
    required this.category,
    required this.theme,
    required this.onCreateAlbum,
  });

  final String category;
  final AdaptivePhotoTheme theme;
  final VoidCallback onCreateAlbum;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final double ctaRadius = pack.controlPillRadius;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);
    final Color shadowInk =
        theme.isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);

    final List<BoxShadow> shadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : <BoxShadow>[
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (theme.isLight ? 0.055 : 0.24) * pack.shadowStrength,
              ),
              blurRadius: 8,
              offset: const Offset(0, 2.5),
            ),
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (theme.isLight ? 0.055 : 0.18) * pack.shadowStrength,
              ),
              blurRadius: 22,
              offset: const Offset(0, 10),
            ),
          ];

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: AnimatedContainer(
        duration: switchDuration,
        curve: pack.switchCurve,
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 20),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(pack.cardRadius),
          color: theme.paperFrameBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: pack.cardBorderWidth,
          ),
          boxShadow: shadows,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: double.infinity,
              height: 86,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(pack.photoRadius),
                color: theme.surfaceSecondary.withValues(
                  alpha: theme.isLight ? 0.55 : 0.72,
                ),
              ),
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(99),
                  color: theme.paperFrameBg.withValues(
                    alpha: theme.isLight ? 0.90 : 0.65,
                  ),
                ),
                child: Icon(
                  Icons.photo_album_outlined,
                  size: 22,
                  color: theme.accent,
                ),
              ),
            ),
            const SizedBox(height: 15),
            Text(
              category == '全部' ? '私人画廊还是空的' : '「$category」里还没有相册',
              textAlign: TextAlign.center,
              style: ThemeTypography.sectionHeadingStyle(
                color: theme.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              category == '全部'
                  ? '新建第一本专属影集，把合照与日常装裱进相纸'
                  : '新建一本专属影集，把合照与风景按主题收进画廊',
              textAlign: TextAlign.center,
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 12.2,
              ),
            ),
            const SizedBox(height: 15),
            SpringPressable(
              onTap: onCreateAlbum,
              borderRadius: ctaRadius,
              rippleColor: theme.accent,
              child: AnimatedContainer(
                duration: switchDuration,
                curve: pack.switchCurve,
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 9.5,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(ctaRadius),
                  color: theme.controlActiveBg,
                ),
                child: Text(
                  category == '全部' ? '创建第一本相册' : '创建「$category」相册',
                  textAlign: TextAlign.center,
                  style: ThemeTypography.bodyStyle(
                    color: theme.controlActiveFg,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ],
        ),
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
    this.onPlayAlbum,
    this.showPlayButton = true,
    this.coverAspectRatio,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme albumTheme;
  final double screenWidth;
  final double dpr;
  final Offset tilt;
  final bool highlightNew;
  final VoidCallback onOpenAlbum;
  final VoidCallback onLongPress;
  final VoidCallback? onPlayAlbum;
  final bool showPlayButton;
  final double? coverAspectRatio;

  @override
  Widget build(BuildContext context) {
    final cover = album.coverPhotoOrNull;

    Widget card = GestureDetector(
      onLongPress: onLongPress,
      child: SpringPressable(
        onTap: onOpenAlbum,
        borderRadius: albumTheme.cardRadius,
        pressedScale: 0.975,
        rippleColor: albumTheme.accent,
        child: FramedPhotoShell(
          theme: albumTheme,
          footer: Padding(
            padding: EdgeInsets.fromLTRB(
              14,
              11,
              (showPlayButton && onPlayAlbum != null) ? 12 : 14,
              13,
            ),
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
                          letterSpacing: albumTheme.pack.titleLetterSpacing,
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
                          fontFeatures: ThemeTypography.tabularFigures,
                        ),
                      ),
                    ],
                  ),
                ),
                if (showPlayButton && onPlayAlbum != null) ...<Widget>[
                  const SizedBox(width: 12),
                  JewelPlayButton(
                    size: 44,
                    tilt: tilt,
                    theme: albumTheme,
                    accentColor: albumTheme.accent,
                    semanticLabel: '放映回忆',
                    onPressed: onPlayAlbum!,
                  ),
                ],
              ],
            ),
          ),
          child: AspectRatio(
            aspectRatio: coverAspectRatio ?? 1.62,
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
                    alignment: const Alignment(0, -0.22),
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
                            AppTheme.warmScrimDark.withValues(alpha: 0.08),
                          ],
                          stops: const <double>[0.72, 1.0],
                        ),
                      ),
                    ),
                  ),
                ),
                if (album.category.trim().isNotEmpty || album.isPinned)
                  Positioned(
                    top: 10,
                    left: 10,
                    right: 10,
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(
                            albumTheme.controlPillRadius,
                          ),
                          color: albumTheme.isLight
                              ? const Color(0xDCFAF8F5)
                              : const Color(0xCC282420),
                          border: Border.all(
                            color: albumTheme.isLight
                                ? const Color(0x1F2F2A26)
                                : const Color(0x28F2EEE8),
                            width: 0.6,
                          ),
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
                              if (album.category.trim().isNotEmpty)
                                const SizedBox(width: 4)
                              else ...<Widget>[
                                const SizedBox(width: 3),
                                Text(
                                  '置顶',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    fontSize: 11.2,
                                    color: albumTheme.textPrimary,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ],
                            if (album.category.trim().isNotEmpty)
                              Flexible(
                                child: Text(
                                  album.category,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    fontSize: 11.2,
                                    color: albumTheme.textPrimary,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    if (highlightNew && !AppMotion.reduceMotionOf(context)) {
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
            repeatCount: 2,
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
    this.onPlayAlbum,
    this.showPlayButton = true,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme pageTheme;
  final AdaptivePhotoTheme albumTheme;
  final double screenWidth;
  final double dpr;
  final bool highlightNew;
  final VoidCallback onOpenAlbum;
  final VoidCallback onLongPress;
  final VoidCallback? onPlayAlbum;
  final bool showPlayButton;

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

    final double cardRadius = pageTheme.cardRadius;
    final double badgeRadius = pageTheme.controlPillRadius;
    final double playRadius = (pageTheme.dockRadius - 12.0).clamp(10.0, 16.0);
    final Color shadowInk =
        pageTheme.isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);
    final bool hasCategory = album.category.trim().isNotEmpty;

    Widget card = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: widget.onLongPress,
      child: AnimatedContainer(
        duration: pageTheme.effectiveSwitchDuration(context),
        curve: pageTheme.pack.switchCurve,
        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(cardRadius),
          color: pageTheme.cardSurfaceBg,
          border: Border.all(
            color: pageTheme.cardBorderColor,
            width: pageTheme.cardBorderWidth,
          ),
          boxShadow: pageTheme.shadowStrength <= 0.01
              ? const <BoxShadow>[]
              : <BoxShadow>[
                  BoxShadow(
                    color: shadowInk.withValues(
                      alpha: (pageTheme.isLight ? 0.055 : 0.22) *
                          pageTheme.shadowStrength,
                    ),
                    blurRadius: 8,
                    offset: const Offset(0, 2.5),
                  ),
                  BoxShadow(
                    color: shadowInk.withValues(
                      alpha: (pageTheme.isLight ? 0.05 : 0.18) *
                          pageTheme.shadowStrength,
                    ),
                    blurRadius: 20,
                    offset: const Offset(0, 7),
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
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 130),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              if (hasCategory) ...<Widget>[
                                Flexible(
                                  flex: 2,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(
                                        badgeRadius,
                                      ),
                                      color: albumTheme.accent.withValues(
                                        alpha: pageTheme.isLight ? 0.12 : 0.20,
                                      ),
                                    ),
                                    child: Text(
                                      album.category,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w500,
                                        color: albumTheme.accent,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                              Expanded(
                                flex: 3,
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
                          const SizedBox(height: 5),
                          AnimatedSwitcher(
                            duration: AppMotion.reduceMotionOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 240),
                            layoutBuilder: (currentChild, previousChildren) =>
                                Stack(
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
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 12.5,
                                height: 1.38,
                                color: pageTheme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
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
                          if (widget.showPlayButton &&
                              widget.onPlayAlbum != null) ...<Widget>[
                            const SizedBox(width: 6),
                            Semantics(
                              button: true,
                              label: '放映「${album.title}」',
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: widget.onPlayAlbum,
                                child: SizedBox(
                                  width: 40,
                                  height: 40,
                                  child: Center(
                                    child: Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(
                                          playRadius,
                                        ),
                                        color: pageTheme.controlActiveBg,
                                      ),
                                      child: Icon(
                                        Icons.play_arrow_rounded,
                                        size: 18,
                                        color: pageTheme.controlActiveFg,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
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

    if (widget.highlightNew && !AppMotion.reduceMotionOf(context)) {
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
            repeatCount: 2,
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
    final double tileRadius = theme.cardRadius;
    final double iconRadius = (theme.dockRadius - 10.0).clamp(12.0, 17.0);
    return SpringPressable(
      onTap: onTap,
      borderRadius: tileRadius,
      rippleColor: theme.accent,
      child: AnimatedContainer(
        duration: theme.effectiveSwitchDuration(context),
        curve: theme.pack.switchCurve,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(tileRadius),
          color: theme.cardSurfaceBg.withValues(alpha: 0.72),
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(iconRadius),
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
