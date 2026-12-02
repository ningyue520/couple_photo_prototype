import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/memory_interaction_store.dart';
import '../services/photo_warmup_service.dart';
import '../services/sound_service.dart';
import '../services/tilt_sensor_service.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';
import 'memory_player_page.dart';
import 'photo_viewer_page.dart';

enum AlbumLayoutMode { editorial, grid }

/// 页面一：影集页（V3 流光丝绸高定画册 × 无框巨幅海报 × 错落浮空画册流）。
class AlbumPage extends StatefulWidget {
  const AlbumPage({
    super.key,
    required this.album,
    required this.store,
  });

  final AlbumModel album;
  final MemoryInteractionStore store;

  @override
  State<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends State<AlbumPage> {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _coverKey = GlobalKey();
  final GlobalKey _playButtonKey = GlobalKey();
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};

  AlbumLayoutMode _layoutMode = AlbumLayoutMode.editorial;
  double _scrollRatio = 0.0;
  bool _isScrolling = false;
  Timer? _scrollIdleTimer;
  Animation<double>? _viewerRouteAnimation;

  @override
  void initState() {
    super.initState();
    TiltSensorService.instance.attach();
    _scrollController.addListener(_onScroll);
    for (final photo in widget.album.photos) {
      _itemKeys[photo.id] = GlobalKey();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(PhotoWarmupService.warmupEditorialBatch(context, widget.album));
      }
    });
  }

  @override
  void dispose() {
    _scrollIdleTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    TiltSensorService.instance.detach();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final maxExtent = _scrollController.position.maxScrollExtent;
    final nextRatio = maxExtent <= 0
        ? 0.0
        : (_scrollController.offset / maxExtent).clamp(0.0, 1.0);
    if ((nextRatio - _scrollRatio).abs() > 0.015) {
      setState(() {
        _scrollRatio = nextRatio;
      });
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification ||
        notification is ScrollUpdateNotification) {
      _scrollIdleTimer?.cancel();
      if (!_isScrolling) {
        setState(() => _isScrolling = true);
      }
      _scrollIdleTimer = Timer(const Duration(milliseconds: 260), () {
        if (mounted && _isScrolling) {
          setState(() => _isScrolling = false);
        }
      });
    } else if (notification is ScrollEndNotification) {
      _scrollIdleTimer?.cancel();
      _scrollIdleTimer = Timer(const Duration(milliseconds: 260), () {
        if (mounted && _isScrolling) {
          setState(() => _isScrolling = false);
        }
      });
    }
    return false;
  }

  bool _isTargetVisible(String photoId, {bool isCover = false}) {
    final targetKey = isCover ? _coverKey : _itemKeys[photoId];
    final targetContext = targetKey?.currentContext;
    if (targetContext == null || !targetContext.mounted) {
      return false;
    }

    final renderObject = targetContext.findRenderObject();
    if (renderObject is! RenderBox ||
        !renderObject.hasSize ||
        !renderObject.attached) {
      return false;
    }

    final topLeft = renderObject.localToGlobal(Offset.zero);
    final rect = topLeft & renderObject.size;
    final media = MediaQuery.of(context);
    final viewport = Rect.fromLTRB(
      0,
      media.padding.top,
      media.size.width,
      media.size.height - media.padding.bottom,
    );

    final intersection = rect.intersect(viewport);
    if (intersection.width <= 0 || intersection.height <= 0) {
      return false;
    }

    final visibleArea = intersection.width * intersection.height;
    final totalArea = rect.width * rect.height;
    return totalArea > 0 && (visibleArea / totalArea) >= 0.42;
  }

  Future<void> _openViewer({
    required int initialIndex,
    required bool openedFromCover,
    required Map<String, ImageProvider> thumbProviders,
  }) async {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final route = PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.transparent,
      transitionDuration: Duration(milliseconds: reduceMotion ? 180 : 360),
      reverseTransitionDuration: Duration(
        milliseconds: reduceMotion ? 180 : 320,
      ),
      pageBuilder: (context, animation, secondaryAnimation) {
        return FadeTransition(
          opacity: CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
          ),
          child: PhotoViewerPage(
            album: widget.album,
            store: widget.store,
            initialIndex: initialIndex,
            openedFromCover: openedFromCover,
            thumbnailProviders: thumbProviders,
            isTargetVisible: _isTargetVisible,
          ),
        );
      },
    );

    final future = Navigator.of(context).push<void>(route);
    if (mounted) {
      setState(() {
        _viewerRouteAnimation = route.animation;
      });
    }
    try {
      await future;
    } finally {
      if (mounted) {
        setState(() {
          if (_viewerRouteAnimation == route.animation) {
            _viewerRouteAnimation = null;
          }
        });
      }
    }
  }

  Future<void> _openMemoryPlayer() async {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    Offset? originOffset;
    final playBox =
        _playButtonKey.currentContext?.findRenderObject() as RenderBox?;
    if (playBox != null && playBox.hasSize && playBox.attached) {
      originOffset = playBox.localToGlobal(playBox.size.center(Offset.zero));
    }

    await Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: Duration(milliseconds: reduceMotion ? 180 : 420),
        reverseTransitionDuration: Duration(
          milliseconds: reduceMotion ? 180 : 300,
        ),
        pageBuilder: (context, animation, secondaryAnimation) {
          return FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: Curves.easeOut,
            ),
            child: MemoryPlayerPage(
              album: widget.album,
              store: widget.store,
              originOffset: originOffset,
            ),
          );
        },
      ),
    );
  }

  void _switchLayout(AlbumLayoutMode mode) {
    if (_layoutMode == mode) {
      return;
    }
    V3HapticsBridge.trigger('glass_switch');
    SoundService.instance.playSfx(AppSoundEffect.glassTap);
    setState(() {
      _layoutMode = mode;
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final screenWidth = media.size.width;
    final screenHeight = media.size.height;
    final dpr = media.devicePixelRatio;
    final textScale = media.textScaler.scale(1.0);
    final reduceMotion = media.disableAnimations;

    final bool compactLargeText = textScale > 1.15 && screenHeight < 720;
    final double heroHeight = compactLargeText
        ? (screenHeight * 0.54).clamp(310.0, 460.0)
        : (screenHeight * 0.60).clamp(340.0, 520.0);

    final PhotoDecodeTier bodyTier = _layoutMode == AlbumLayoutMode.editorial
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    final Map<String, ImageProvider> thumbProviders = <String, ImageProvider>{
      for (final photo in widget.album.photos)
        photo.id: PhotoImageProviders.forTier(
          photo.assetPath,
          tier: bodyTier,
          logicalScreenWidth: screenWidth,
          devicePixelRatio: dpr,
        ),
    };
    final coverPhoto = widget.album.coverPhoto;
    final coverProvider = PhotoImageProviders.forTier(
      coverPhoto.assetPath,
      tier: PhotoDecodeTier.fullHero,
      logicalScreenWidth: screenWidth,
      devicePixelRatio: dpr,
    );

    final currentPalette = VelvetSilkPalette.forProgress(
      widget.album,
      _scrollRatio,
    );

    return Scaffold(
      backgroundColor: AppTheme.obsidianDeep,
      body: ValueListenableBuilder<Offset>(
        valueListenable: TiltSensorService.instance.tilt,
        builder: (context, tilt, _) {
          return SilkShaderCanvas(
            palette: currentPalette,
            tilt: tilt,
            tyndallIntensity: 0.72,
            child: AnimatedBuilder(
              animation: _viewerRouteAnimation ?? kAlwaysDismissedAnimation,
              builder: (context, child) {
                final rawT = _viewerRouteAnimation?.value ?? 0.0;
                final depthT = reduceMotion
                    ? 0.0
                    : Curves.easeOutCubic.transform(rawT.clamp(0.0, 1.0));
                final scale = 1.0 - 0.07 * depthT;
                return Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Transform.scale(
                      scale: scale,
                      alignment: Alignment.center,
                      child: child,
                    ),
                    if (depthT > 0.005)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: ColoredBox(
                            color: Colors.black.withValues(alpha: 0.36 * depthT),
                          ),
                        ),
                      ),
                  ],
                );
              },
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  NotificationListener<ScrollNotification>(
                    onNotification: _handleScrollNotification,
                    child: MediaQuery.removePadding(
                      context: context,
                      removeTop: true,
                      child: CustomScrollView(
                        controller: _scrollController,
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        slivers: <Widget>[
                          SliverToBoxAdapter(
                            child: _HeroPosterHeader(
                              album: widget.album,
                              store: widget.store,
                              coverPhoto: coverPhoto,
                              coverProvider: coverProvider,
                              coverKey: _coverKey,
                              playButtonKey: _playButtonKey,
                              scrollController: _scrollController,
                              heroHeight: heroHeight,
                              topPadding: media.padding.top,
                              tilt: tilt,
                              reduceMotion: reduceMotion,
                              onTapCover: () => _openViewer(
                                initialIndex: widget.album.coverIndex,
                                openedFromCover: true,
                                thumbProviders: thumbProviders,
                              ),
                              onTapPlay: _openMemoryPlayer,
                            ),
                          ),
                          if (_layoutMode == AlbumLayoutMode.editorial)
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(
                                AppTheme.pageHorizontalPadding,
                                8,
                                AppTheme.pageHorizontalPadding,
                                0,
                              ),
                              sliver: SliverList(
                                delegate: SliverChildListDelegate(
                                  _buildEditorialBody(
                                    context: context,
                                    coverPhotoId: coverPhoto.id,
                                    thumbProviders: thumbProviders,
                                    reduceMotion: reduceMotion,
                                  ),
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(
                                AppTheme.pageHorizontalPadding,
                                18,
                                AppTheme.pageHorizontalPadding,
                                0,
                              ),
                              sliver: SliverGrid(
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  crossAxisSpacing: AppTheme.gridSpacing,
                                  mainAxisSpacing: AppTheme.gridSpacing,
                                  childAspectRatio: 0.76,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    final photo = widget.album.photos[index];
                                    return _buildGridTile(
                                      photo: photo,
                                      index: index,
                                      provider: thumbProviders[photo.id]!,
                                    );
                                  },
                                  childCount: widget.album.photos.length,
                                ),
                              ),
                            ),
                          SliverToBoxAdapter(
                            child: _buildAlbumColophon(media.padding.bottom),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: media.padding.bottom + 18,
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: _isScrolling ? 0.50 : 1.0,
                        duration: Duration(milliseconds: reduceMotion ? 60 : 220),
                        child: AnimatedScale(
                          scale: (_isScrolling && !reduceMotion) ? 0.93 : 1.0,
                          duration:
                              Duration(milliseconds: reduceMotion ? 60 : 220),
                          curve: Curves.easeOutCubic,
                          child: _FloatingModePill(
                            layoutMode: _layoutMode,
                            tilt: tilt,
                            onSelect: _switchLayout,
                          ),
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
    );
  }

  List<Widget> _buildEditorialBody({
    required BuildContext context,
    required String coverPhotoId,
    required Map<String, ImageProvider> thumbProviders,
    required bool reduceMotion,
  }) {
    final List<Widget> widgets = <Widget>[];
    int lastChapter = -1;
    int portraitOrder = 0;

    for (int i = 0; i < widget.album.photos.length; i++) {
      final photo = widget.album.photos[i];
      if (photo.id == coverPhotoId) {
        continue;
      }
      final displayIndex = i + 1;
      final numberLabel = displayIndex.toString().padLeft(2, '0');

      if (photo.chapterIndex != lastChapter) {
        lastChapter = photo.chapterIndex;
        widgets.add(
          _ChapterDivider(
            tag: photo.chapterTag,
            note: photo.chapterNote,
            isFirst: widgets.isEmpty,
          ),
        );
      }

      if (photo.isLandscape) {
        widgets.add(
          _EditorialLandscapeSpread(
            itemKey: _itemKeys[photo.id]!,
            photo: photo,
            displayIndex: displayIndex,
            numberLabel: numberLabel,
            provider: thumbProviders[photo.id]!,
            scrollController: _scrollController,
            reduceMotion: reduceMotion,
            onTap: () => _openViewer(
              initialIndex: i,
              openedFromCover: false,
              thumbProviders: thumbProviders,
            ),
          ),
        );
      } else {
        final bool textOnLeft = portraitOrder.isEven;
        portraitOrder += 1;
        widgets.add(
          _EditorialPortraitSpread(
            itemKey: _itemKeys[photo.id]!,
            photo: photo,
            displayIndex: displayIndex,
            numberLabel: numberLabel,
            textOnLeft: textOnLeft,
            provider: thumbProviders[photo.id]!,
            scrollController: _scrollController,
            reduceMotion: reduceMotion,
            onTap: () => _openViewer(
              initialIndex: i,
              openedFromCover: false,
              thumbProviders: thumbProviders,
            ),
          ),
        );
      }
    }

    return widgets;
  }

  Widget _buildGridTile({
    required PhotoItem photo,
    required int index,
    required ImageProvider provider,
  }) {
    final numberLabel = (index + 1).toString().padLeft(2, '0');
    return Semantics(
      button: true,
      label: '第 ${index + 1} 张照片：${photo.caption}',
      child: SpringPressable(
        onTap: () => _openViewer(
          initialIndex: index,
          openedFromCover: false,
          thumbProviders: <String, ImageProvider>{photo.id: provider},
        ),
        borderRadius: AppTheme.gridTileRadius,
        rippleColor: AppTheme.accentGold,
        child: Container(
          key: _itemKeys[photo.id],
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.gridTileRadius),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.34),
                blurRadius: 14,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppTheme.gridTileRadius),
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Hero(
                  tag: 'grid_${photo.id}',
                  child: Image(
                    image: provider,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.48),
                        ],
                        stops: const <double>[0.58, 1.0],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 8,
                  bottom: 6,
                  child: Text(
                    numberLabel,
                    style: AppTheme.eyebrowStyle.copyWith(
                      fontSize: 10.5,
                      letterSpacing: 1.4,
                      color: AppTheme.textPrimary.withValues(alpha: 0.88),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAlbumColophon(double bottomInset) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppTheme.pageHorizontalPadding,
        36,
        AppTheme.pageHorizontalPadding,
        bottomInset + 96,
      ),
      child: Column(
        children: <Widget>[
          Container(
            width: 36,
            height: 1,
            color: AppTheme.accentGold.withValues(alpha: 0.35),
          ),
          const SizedBox(height: 14),
          Text(
            widget.album.closingLine,
            textAlign: TextAlign.center,
            style: AppTheme.chapterQuoteStyle.copyWith(
              fontSize: 13.5,
              color: AppTheme.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'WITH YOU · 35MM FILM ARCHIVE',
            textAlign: TextAlign.center,
            style: AppTheme.eyebrowStyle.copyWith(
              fontSize: 10,
              color: AppTheme.accentGold.withValues(alpha: 0.65),
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroPosterHeader extends StatelessWidget {
  const _HeroPosterHeader({
    required this.album,
    required this.store,
    required this.coverPhoto,
    required this.coverProvider,
    required this.coverKey,
    required this.playButtonKey,
    required this.scrollController,
    required this.heroHeight,
    required this.topPadding,
    required this.tilt,
    required this.reduceMotion,
    required this.onTapCover,
    required this.onTapPlay,
  });

  final AlbumModel album;
  final MemoryInteractionStore store;
  final PhotoItem coverPhoto;
  final ImageProvider coverProvider;
  final GlobalKey coverKey;
  final GlobalKey playButtonKey;
  final ScrollController scrollController;
  final double heroHeight;
  final double topPadding;
  final Offset tilt;
  final bool reduceMotion;
  final VoidCallback onTapCover;
  final VoidCallback onTapPlay;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: heroHeight,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTapCover,
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (rect) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  Colors.white,
                  Colors.white,
                  Colors.transparent,
                ],
                stops: <double>[0.0, 0.72, 1.0],
              ).createShader(rect),
              child: ClipRect(
                child: AnimatedBuilder(
                animation: scrollController,
                builder: (context, child) {
                  final offset = scrollController.hasClients
                      ? scrollController.offset
                      : 0.0;
                  double dy = 0.0;
                  double scale = 1.0;
                  if (!reduceMotion) {
                    if (offset >= 0) {
                      dy = (offset * 0.45).clamp(0.0, heroHeight * 0.48);
                      scale = 1.0 + (offset / 900.0).clamp(0.0, 0.14);
                    } else {
                      final pull = -offset;
                      scale = 1.0 + (pull / 420.0).clamp(0.0, 0.24);
                      dy = -pull * 0.12;
                    }
                  }
                  return Transform.translate(
                    offset: Offset(tilt.dx * -5.0, dy),
                    child: Transform.scale(
                      scale: scale,
                      alignment: Alignment.center,
                      child: child,
                    ),
                  );
                },
                child: Container(
                  key: coverKey,
                  child: Hero(
                    tag: 'cover_${coverPhoto.id}',
                    child: Image(
                      image: coverProvider,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
          ),

          // 顶部状态栏暗柔遮罩，保障透明状态下文字与信号栏清晰
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topPadding + 78,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Colors.black.withValues(alpha: 0.56),
                      Colors.black.withValues(alpha: 0.18),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),

          // 左上暖金丁达尔光束柔光
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: const Alignment(-0.85, -1.0),
                    end: const Alignment(0.45, 0.55),
                    colors: <Color>[
                      AppTheme.accentGold.withValues(alpha: 0.14),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),

          // 底部长行程局部压暗衬托刊头文字，边缘收归透明彻底消除接缝线
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Colors.transparent,
                      AppTheme.obsidianDeep.withValues(alpha: 0.24),
                      AppTheme.obsidianDeep.withValues(alpha: 0.54),
                      Colors.transparent,
                    ],
                    stops: const <double>[0.42, 0.64, 0.86, 1.0],
                  ),
                ),
              ),
            ),
          ),

          // 顶部浮动品牌标与情侣心动微胶囊
          Positioned(
            top: topPadding + 10,
            left: AppTheme.pageHorizontalPadding,
            right: AppTheme.pageHorizontalPadding,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Flexible(
                  child: Text(
                    '与你同框',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.albumTitleStyle.copyWith(
                      fontSize: 18,
                      letterSpacing: 2.4,
                      shadows: <Shadow>[
                        Shadow(
                          color: Colors.black.withValues(alpha: 0.45),
                          blurRadius: 10,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                ValueListenableBuilder<int>(
                  valueListenable: store.totalExtraHeartsNotifier,
                  builder: (context, _, _) {
                    final total = store.totalHearts(album);
                    return LiquidGlassContainer(
                      borderRadius: 999,
                      blurSigma: 16,
                      isDark: true,
                      tilt: tilt,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            album.coupleLabel,
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              fontSize: 11.5,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '✦$total',
                            style: AppTheme.eyebrowStyle.copyWith(
                              fontSize: 11,
                              letterSpacing: 0.8,
                              color: AppTheme.accentGold,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
          ),

          // 底部杂志刊头排印 + 56dp 珠宝圆形播放按钮
          Positioned(
            left: AppTheme.pageHorizontalPadding,
            right: AppTheme.pageHorizontalPadding,
            bottom: 18,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onTapCover,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '${album.date} · WITH YOU · ${album.photos.length.toString().padLeft(2, '0')} FRAMES',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.eyebrowStyle,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          album.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.albumTitleStyle,
                        ),
                        const SizedBox(height: 5),
                        Text(
                          album.subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.secondaryMetaStyle,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Container(
                  key: playButtonKey,
                  child: JewelPlayButton(
                    onPressed: onTapPlay,
                    tilt: tilt,
                    size: 56,
                    semanticLabel: '播放回忆',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ChapterDivider extends StatelessWidget {
  const _ChapterDivider({
    required this.tag,
    required this.note,
    required this.isFirst,
  });

  final String tag;
  final String note;
  final bool isFirst;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: isFirst ? 8 : 34, bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(tag, style: AppTheme.chapterTagStyle),
              const SizedBox(width: 12),
              Expanded(
                child: Container(
                  height: 0.75,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: <Color>[
                        AppTheme.accentGold.withValues(alpha: 0.42),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (note.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              note,
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 12.5,
                color: AppTheme.textSecondary.withValues(alpha: 0.88),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _EditorialPortraitSpread extends StatelessWidget {
  const _EditorialPortraitSpread({
    required this.itemKey,
    required this.photo,
    required this.displayIndex,
    required this.numberLabel,
    required this.textOnLeft,
    required this.provider,
    required this.scrollController,
    required this.reduceMotion,
    required this.onTap,
  });

  final GlobalKey itemKey;
  final PhotoItem photo;
  final int displayIndex;
  final String numberLabel;
  final bool textOnLeft;
  final ImageProvider provider;
  final ScrollController scrollController;
  final bool reduceMotion;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textColumn = Expanded(
      flex: 36,
      child: Padding(
        padding: EdgeInsets.only(
          left: textOnLeft ? 0 : 14,
          right: textOnLeft ? 14 : 0,
          top: 6,
          bottom: 6,
        ),
        child: Column(
          crossAxisAlignment:
              textOnLeft ? CrossAxisAlignment.start : CrossAxisAlignment.end,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Column(
              crossAxisAlignment:
                  textOnLeft ? CrossAxisAlignment.start : CrossAxisAlignment.end,
              children: <Widget>[
                Text(numberLabel, style: AppTheme.editorialNumeralStyle),
                const SizedBox(height: 10),
                Text(
                  photo.timeLabel,
                  style: AppTheme.eyebrowStyle.copyWith(
                    letterSpacing: 1.8,
                    color: AppTheme.accentGold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  photo.location,
                  textAlign: textOnLeft ? TextAlign.left : TextAlign.right,
                  style: AppTheme.secondaryMetaStyle.copyWith(fontSize: 11.5),
                ),
              ],
            ),
            const SizedBox(height: 22),
            Text(
              photo.caption,
              textAlign: textOnLeft ? TextAlign.left : TextAlign.right,
              style: AppTheme.chapterQuoteStyle.copyWith(fontSize: 14.5),
            ),
          ],
        ),
      ),
    );

    final imageBlock = Expanded(
      flex: 64,
      child: _ParallaxEditorialPhoto(
        itemKey: itemKey,
        photo: photo,
        displayIndex: displayIndex,
        aspectRatio: 0.76,
        provider: provider,
        scrollController: scrollController,
        reduceMotion: reduceMotion,
        onTap: onTap,
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: textOnLeft
            ? <Widget>[textColumn, imageBlock]
            : <Widget>[imageBlock, textColumn],
      ),
    );
  }
}

class _EditorialLandscapeSpread extends StatelessWidget {
  const _EditorialLandscapeSpread({
    required this.itemKey,
    required this.photo,
    required this.displayIndex,
    required this.numberLabel,
    required this.provider,
    required this.scrollController,
    required this.reduceMotion,
    required this.onTap,
  });

  final GlobalKey itemKey;
  final PhotoItem photo;
  final int displayIndex;
  final String numberLabel;
  final ImageProvider provider;
  final ScrollController scrollController;
  final bool reduceMotion;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 30),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _ParallaxEditorialPhoto(
            itemKey: itemKey,
            photo: photo,
            displayIndex: displayIndex,
            aspectRatio: 16 / 10,
            provider: provider,
            scrollController: scrollController,
            reduceMotion: reduceMotion,
            onTap: onTap,
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              Text(
                numberLabel,
                style: AppTheme.editorialNumeralStyle.copyWith(fontSize: 36),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      photo.caption,
                      style: AppTheme.chapterQuoteStyle,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${photo.timeLabel} · ${photo.location} · ${FilmExifHelper.tagFor(photo)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 24% 窗口反向视差 + 8° 底部进场重阻尼透视回正组件。
class _ParallaxEditorialPhoto extends StatefulWidget {
  const _ParallaxEditorialPhoto({
    required this.itemKey,
    required this.photo,
    required this.displayIndex,
    required this.aspectRatio,
    required this.provider,
    required this.scrollController,
    required this.reduceMotion,
    required this.onTap,
  });

  final GlobalKey itemKey;
  final PhotoItem photo;
  final int displayIndex;
  final double aspectRatio;
  final ImageProvider provider;
  final ScrollController scrollController;
  final bool reduceMotion;
  final VoidCallback onTap;

  @override
  State<_ParallaxEditorialPhoto> createState() =>
      _ParallaxEditorialPhotoState();
}

class _ParallaxEditorialPhotoState extends State<_ParallaxEditorialPhoto> {
  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '第 ${widget.displayIndex} 张照片：${widget.photo.caption}',
      child: AnimatedBuilder(
        animation: widget.scrollController,
        builder: (context, child) {
          double tiltX = 0.0;
          double cardScale = 1.0;
          double imageParallaxDy = 0.0;

          if (!widget.reduceMotion && context.mounted) {
            final renderObject = context.findRenderObject();
            if (renderObject is RenderBox &&
                renderObject.hasSize &&
                renderObject.attached) {
              final screenH = MediaQuery.sizeOf(context).height;
              if (screenH > 0) {
                final topLeft = renderObject.localToGlobal(Offset.zero);
                final centerY = topLeft.dy + renderObject.size.height * 0.5;
                final normalized =
                    ((centerY / screenH) - 0.5) * 2.0; // -1(顶) .. 1(底)
                final maxShift = renderObject.size.height * 0.12;
                imageParallaxDy =
                    (-normalized.clamp(-1.0, 1.0) * maxShift).clamp(
                  -maxShift,
                  maxShift,
                );

                // 刚进入底部 22% 视口的卡片施加最高 8° 仰角与 0.94x -> 1.0x 回正
                final bottomRatio = topLeft.dy / screenH;
                if (bottomRatio > 0.78) {
                  final enterT =
                      ((1.0 - bottomRatio) / 0.22).clamp(0.0, 1.0);
                  final ease = Curves.easeOutCubic.transform(enterT);
                  tiltX = (1.0 - ease) * (8.0 * math.pi / 180.0);
                  cardScale = 0.94 + 0.06 * ease;
                }
              }
            }
          }

          return Transform(
            alignment: Alignment.center,
            transform: Matrix4.identity()
              ..setEntry(3, 2, 0.001)
              ..rotateX(tiltX)
              ..scaleByDouble(cardScale, cardScale, 1.0, 1.0),
            child: SpringPressable(
              onTap: widget.onTap,
              borderRadius: 8,
              rippleColor: AppTheme.accentGold,
              child: Container(
                key: widget.itemKey,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.42),
                      blurRadius: 24,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: AspectRatio(
                  aspectRatio: widget.aspectRatio,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Hero(
                      tag: 'grid_${widget.photo.id}',
                      child: Transform.translate(
                        offset: Offset(0, imageParallaxDy),
                        child: Transform.scale(
                          scale: widget.reduceMotion ? 1.0 : 1.24,
                          child: Image(
                            image: widget.provider,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FloatingModePill extends StatelessWidget {
  const _FloatingModePill({
    required this.layoutMode,
    required this.tilt,
    required this.onSelect,
  });

  final AlbumLayoutMode layoutMode;
  final Offset tilt;
  final ValueChanged<AlbumLayoutMode> onSelect;

  @override
  Widget build(BuildContext context) {
    return LiquidGlassContainer(
      borderRadius: 999,
      blurSigma: 20,
      isDark: true,
      tilt: tilt,
      padding: const EdgeInsets.all(4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _PillSegment(
            label: '画册',
            selected: layoutMode == AlbumLayoutMode.editorial,
            onTap: () => onSelect(AlbumLayoutMode.editorial),
          ),
          const SizedBox(width: 4),
          _PillSegment(
            label: '网格',
            selected: layoutMode == AlbumLayoutMode.grid,
            onTap: () => onSelect(AlbumLayoutMode.grid),
          ),
        ],
      ),
    );
  }
}

class _PillSegment extends StatelessWidget {
  const _PillSegment({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            gradient: selected
                ? LinearGradient(
                    colors: <Color>[
                      AppTheme.accentRose.withValues(alpha: 0.72),
                      AppTheme.accentGold.withValues(alpha: 0.36),
                    ],
                  )
                : null,
          ),
          child: Text(
            label,
            style: AppTheme.bodyStyle.copyWith(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
              color: selected ? AppTheme.textPrimary : AppTheme.textSecondary,
              letterSpacing: 1.0,
            ),
          ),
        ),
      ),
    );
  }
}
