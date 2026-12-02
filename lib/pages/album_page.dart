import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/memory_interaction_store.dart';
import '../services/sound_service.dart';
import '../services/tilt_sensor_service.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import '../widgets/ambient_aura_background.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/spring_pressable.dart';
import 'memory_player_page.dart';
import 'photo_viewer_page.dart';

enum AlbumLayoutMode { magazine, grid }

/// 页面一：影集页（AC 结合体 · 光影胶片馆 × 液态玻璃旗舰版）。
/// - 3D 陀螺仪景深封面画报 + 流动玫瑰金反光
/// - 随滚动实时流转的昼夜环境光
/// - 液态玻璃悬浮行动岛（「播放回忆」流光按钮 +「杂志流 / 网格」流体切换）
/// - 四幕情绪章节错落杂志故事流 + 精致网格视图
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
  final Map<String, GlobalKey> _gridKeys = <String, GlobalKey>{};

  AlbumLayoutMode _layoutMode = AlbumLayoutMode.magazine;
  double _scrollRatio = 0.0;

  @override
  void initState() {
    super.initState();
    TiltSensorService.instance.attach();
    _scrollController.addListener(_onScroll);
    for (final photo in widget.album.photos) {
      _gridKeys[photo.id] = GlobalKey();
    }
  }

  @override
  void dispose() {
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
    final nextRatio =
        maxExtent <= 0 ? 0.0 : (_scrollController.offset / maxExtent).clamp(0.0, 1.0);
    if ((nextRatio - _scrollRatio).abs() > 0.03) {
      setState(() {
        _scrollRatio = nextRatio;
      });
    }
  }

  Color _currentAmbientColor() {
    final photos = widget.album.photos;
    if (photos.isEmpty) {
      return AppTheme.pageBg;
    }
    final scaled = _scrollRatio * (photos.length - 1);
    final idx = scaled.floor().clamp(0, photos.length - 1);
    final nextIdx = (idx + 1).clamp(0, photos.length - 1);
    final t = scaled - idx;
    return Color.lerp(
          photos[idx].ambientColor,
          photos[nextIdx].ambientColor,
          t,
        ) ??
        photos[idx].ambientColor;
  }

  Color _secondaryAmbientColor() {
    final photos = widget.album.photos;
    if (photos.length < 2) {
      return AppTheme.accentRoseSoft;
    }
    final shifted = ((_scrollRatio + 0.35).clamp(0.0, 1.0) * (photos.length - 1))
        .round()
        .clamp(0, photos.length - 1);
    return photos[shifted].ambientColor;
  }

  /// 判断指定图片或封面在影集页当前滚动位置下是否处于屏幕安全视口内。
  bool _isTargetVisible(String photoId, {bool isCover = false}) {
    final targetKey = isCover ? _coverKey : _gridKeys[photoId];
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
    return totalArea > 0 && (visibleArea / totalArea) >= 0.45;
  }

  Future<void> _openViewer({
    required int initialIndex,
    required bool openedFromCover,
    required Map<String, ImageProvider> thumbProviders,
  }) async {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    await Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        opaque: false,
        barrierColor: Colors.transparent,
        transitionDuration: Duration(milliseconds: reduceMotion ? 180 : 320),
        reverseTransitionDuration: Duration(
          milliseconds: reduceMotion ? 180 : 260,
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
      ),
    );
  }

  Future<void> _openMemoryPlayer() async {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    await Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        transitionDuration: Duration(milliseconds: reduceMotion ? 180 : 360),
        reverseTransitionDuration: Duration(
          milliseconds: reduceMotion ? 180 : 280,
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
    HapticFeedback.selectionClick();
    SoundService.instance.playSfx(AppSoundEffect.glassTap);
    setState(() {
      _layoutMode = mode;
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final screenHeight = media.size.height;
    final safeVertical = media.padding.top + media.padding.bottom;
    final availableHeight = (screenHeight - safeVertical).clamp(480.0, 1200.0);
    final dpr = media.devicePixelRatio;
    final contentWidth = (media.size.width.clamp(320.0, 480.0)) -
        AppTheme.pageHorizontalPadding * 2;
    final textScale = media.textScaler.scale(1.0);

    // 首屏硬约束：封面保持 16:10 宽高比且最大高度不超过屏高 32%，
    // 保证 360dp 大字体与 390dp 宽度下首屏完整露出封面、悬浮液态玻璃岛与首行内容
    final double ratioHeight = contentWidth * 10.0 / 16.0;
    final double maxCoverByScreen = screenHeight * 0.32;
    final double adaptiveCap =
        textScale > 1.15 ? availableHeight * 0.25 : maxCoverByScreen;
    final double coverImageHeight = ratioHeight.clamp(120.0, adaptiveCap);
    final double coverImageWidth = coverImageHeight * 16.0 / 10.0;

    final int coverCacheWidth = (coverImageWidth * dpr).round();
    final double tileLogicalWidth =
        (contentWidth - AppTheme.gridSpacing * 2) / 3.0;
    final int thumbCacheWidth = (tileLogicalWidth * dpr).round();
    final int storyCardCacheWidth = (contentWidth * dpr).round();

    final Map<String, ImageProvider> thumbProviders = <String, ImageProvider>{
      for (final photo in widget.album.photos)
        photo.id: PhotoImageProviders.thumbnail(
          photo.assetPath,
          cacheWidth: _layoutMode == AlbumLayoutMode.magazine
              ? storyCardCacheWidth
              : thumbCacheWidth,
        ),
    };
    final coverPhoto = widget.album.coverPhoto;
    final coverProvider = PhotoImageProviders.cover(
      coverPhoto.assetPath,
      cacheWidth: coverCacheWidth,
    );

    final bool compactSpacing = availableHeight < 680 || textScale > 1.15;

    return ValueListenableBuilder<Offset>(
      valueListenable: TiltSensorService.instance.tilt,
      builder: (context, tilt, _) {
        return ListenableBuilder(
          listenable: widget.store,
          builder: (context, _) {
            final totalHearts = widget.store.totalHearts(widget.album);
            return Scaffold(
              backgroundColor: AppTheme.pageBg,
              body: AmbientAuraBackground(
                activeColor: _currentAmbientColor(),
                secondaryColor: _secondaryAmbientColor(),
                tilt: tilt,
                child: SafeArea(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 480),
                      child: CustomScrollView(
                        controller: _scrollController,
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        slivers: <Widget>[
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              AppTheme.pageHorizontalPadding,
                              compactSpacing ? 8 : 12,
                              AppTheme.pageHorizontalPadding,
                              compactSpacing ? 8 : 12,
                            ),
                            sliver: SliverToBoxAdapter(
                              child: _GlassTopBar(
                                coupleLabel: widget.album.coupleLabel,
                                totalHearts: totalHearts,
                                tilt: tilt,
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppTheme.pageHorizontalPadding,
                            ),
                            sliver: SliverToBoxAdapter(
                              child: _ParallaxCoverCard(
                                album: widget.album,
                                coverPhoto: coverPhoto,
                                coverKey: _coverKey,
                                coverProvider: coverProvider,
                                coverHeight: coverImageHeight,
                                compact: compactSpacing,
                                tilt: tilt,
                                onTap: () => _openViewer(
                                  initialIndex: widget.album.coverIndex,
                                  openedFromCover: true,
                                  thumbProviders: <String, ImageProvider>{
                                    ...thumbProviders,
                                    coverPhoto.id: coverProvider,
                                  },
                                ),
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              AppTheme.pageHorizontalPadding,
                              compactSpacing ? 10 : 14,
                              AppTheme.pageHorizontalPadding,
                              compactSpacing ? 10 : 16,
                            ),
                            sliver: SliverToBoxAdapter(
                              child: _LiquidActionIsland(
                                layoutMode: _layoutMode,
                                tilt: tilt,
                                onPlayTap: _openMemoryPlayer,
                                onModeChanged: _switchLayout,
                              ),
                            ),
                          ),
                          if (_layoutMode == AlbumLayoutMode.magazine)
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(
                                AppTheme.pageHorizontalPadding,
                                0,
                                AppTheme.pageHorizontalPadding,
                                36,
                              ),
                              sliver: SliverToBoxAdapter(
                                child: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 340),
                                  switchInCurve: Curves.easeOutCubic,
                                  child: _MagazineStoryFeed(
                                    key: const ValueKey<String>('magazine_feed'),
                                    album: widget.album,
                                    store: widget.store,
                                    tileKeys: _gridKeys,
                                    thumbProviders: thumbProviders,
                                    tilt: tilt,
                                    onPhotoTap: (index) => _openViewer(
                                      initialIndex: index,
                                      openedFromCover: false,
                                      thumbProviders: thumbProviders,
                                    ),
                                  ),
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(
                                AppTheme.pageHorizontalPadding,
                                0,
                                AppTheme.pageHorizontalPadding,
                                32,
                              ),
                              sliver: SliverGrid(
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  crossAxisSpacing: AppTheme.gridSpacing,
                                  mainAxisSpacing: AppTheme.gridSpacing,
                                  childAspectRatio: 1.0,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    final photo = widget.album.photos[index];
                                    return _GridPhotoTile(
                                      key: _gridKeys[photo.id],
                                      photo: photo,
                                      index: index,
                                      total: widget.album.photos.length,
                                      hearts: widget.store.heartCountFor(photo),
                                      imageProvider: thumbProviders[photo.id]!,
                                      onTap: () => _openViewer(
                                        initialIndex: index,
                                        openedFromCover: false,
                                        thumbProviders: thumbProviders,
                                      ),
                                    );
                                  },
                                  childCount: widget.album.photos.length,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _GlassTopBar extends StatelessWidget {
  const _GlassTopBar({
    required this.coupleLabel,
    required this.totalHearts,
    required this.tilt,
  });

  final String coupleLabel;
  final int totalHearts;
  final Offset tilt;

  @override
  Widget build(BuildContext context) {
    final initials = _extractInitials(coupleLabel);
    return Row(
      children: <Widget>[
        const Expanded(
          child: Text(
            '与你同框',
            style: TextStyle(
              fontFamily: 'serif',
              fontFamilyFallback: AppTheme.serifFallback,
              fontSize: 18,
              fontWeight: FontWeight.w500,
              letterSpacing: 1.4,
              color: AppTheme.textPrimary,
            ),
          ),
        ),
        LiquidGlassContainer(
          borderRadius: 999,
          blurSigma: 12,
          tilt: tilt,
          padding: const EdgeInsets.fromLTRB(8, 5, 10, 5),
          child: Semantics(
            label: '双人印记：$coupleLabel，已点亮 $totalHearts 次心动微光',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                SizedBox(
                  width: 34,
                  height: 22,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      Positioned(
                        left: 0,
                        top: 0,
                        child: _CoupleAvatarBadge(
                          initial: initials.$1,
                          backgroundColor: AppTheme.accentRoseSoft,
                          textColor: AppTheme.accentRose,
                        ),
                      ),
                      Positioned(
                        left: 13,
                        top: 0,
                        child: _CoupleAvatarBadge(
                          initial: initials.$2,
                          backgroundColor: AppTheme.accentRose,
                          textColor: AppTheme.onAccent,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  coupleLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 12.5,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.auto_awesome,
                  size: 12,
                  color: AppTheme.accentRose.withValues(alpha: 0.9),
                ),
                const SizedBox(width: 2),
                Text(
                  '$totalHearts',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.accentRose,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  (String, String) _extractInitials(String label) {
    final parts = label.split('&').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (parts.length >= 2) {
      return (parts[0].characters.last, parts[1].characters.last);
    }
    return ('满', '泽');
  }
}

class _CoupleAvatarBadge extends StatelessWidget {
  const _CoupleAvatarBadge({
    required this.initial,
    required this.backgroundColor,
    required this.textColor,
  });

  final String initial;
  final Color backgroundColor;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 21,
      height: 21,
      decoration: BoxDecoration(
        color: backgroundColor,
        shape: BoxShape.circle,
        border: Border.all(
          color: AppTheme.cardSurface,
          width: 1.4,
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        initial,
        textScaler: TextScaler.noScaling,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          height: 1.0,
          color: textColor,
        ),
      ),
    );
  }
}

/// 3D 陀螺仪空间景深封面画报卡片。
class _ParallaxCoverCard extends StatelessWidget {
  const _ParallaxCoverCard({
    required this.album,
    required this.coverPhoto,
    required this.coverKey,
    required this.coverProvider,
    required this.coverHeight,
    required this.compact,
    required this.tilt,
    required this.onTap,
  });

  final AlbumModel album;
  final PhotoItem coverPhoto;
  final GlobalKey coverKey;
  final ImageProvider coverProvider;
  final double coverHeight;
  final bool compact;
  final Offset tilt;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final effectiveTilt = reduceMotion ? Offset.zero : tilt;

    // 限制在 ±4° 内保证高级空间感且不眩晕
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, 0.0012)
      ..rotateY(-effectiveTilt.dx * 0.065)
      ..rotateX(effectiveTilt.dy * 0.055);

    return Semantics(
      button: true,
      label: '打开封面影集《${album.title}》，${album.date}，共 ${album.photos.length} 张照片',
      child: Transform(
        transform: matrix,
        alignment: Alignment.center,
        child: SpringPressable(
          onTap: onTap,
          borderRadius: AppTheme.coverCardRadius,
          playGlassSound: true,
          child: LiquidGlassContainer(
            borderRadius: AppTheme.coverCardRadius,
            blurSigma: 14,
            tilt: effectiveTilt,
            fillColor: AppTheme.cardSurface.withValues(alpha: 0.90),
            padding: EdgeInsets.fromLTRB(
              10,
              10,
              10,
              compact ? 11 : 15,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Center(
                  child: SizedBox(
                    key: coverKey,
                    height: coverHeight,
                    width: double.infinity,
                    child: Center(
                      child: AspectRatio(
                        aspectRatio: 16 / 10,
                        child: Hero(
                          tag: 'cover_${coverPhoto.id}',
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: Stack(
                              fit: StackFit.expand,
                              children: <Widget>[
                                // 底层照片反向微位移形成空间视差
                                Transform.translate(
                                  offset: Offset(
                                    effectiveTilt.dx * 7,
                                    effectiveTilt.dy * 5,
                                  ),
                                  child: Transform.scale(
                                    scale: 1.06,
                                    child: Image(
                                      image: coverProvider,
                                      fit: BoxFit.cover,
                                      gaplessPlayback: true,
                                      semanticLabel: coverPhoto.caption,
                                    ),
                                  ),
                                ),
                                // 随倾角流动的斜向玫瑰金反光层
                                IgnorePointer(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment(
                                          -0.8 + effectiveTilt.dx * 0.6,
                                          -1.0,
                                        ),
                                        end: Alignment(
                                          0.9 + effectiveTilt.dx * 0.6,
                                          1.0,
                                        ),
                                        colors: <Color>[
                                          Colors.white.withValues(alpha: 0.14),
                                          Colors.transparent,
                                          AppTheme.accentGold.withValues(alpha: 0.08),
                                          Colors.transparent,
                                        ],
                                        stops: const <double>[0.0, 0.35, 0.65, 1.0],
                                      ),
                                    ),
                                  ),
                                ),
                                // 角落微胶片时间标签
                                Positioned(
                                  left: 10,
                                  bottom: 10,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppTheme.viewerBg.withValues(alpha: 0.45),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: Colors.white.withValues(alpha: 0.25),
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Text(
                                      'FILM · ${coverPhoto.location}',
                                      style: const TextStyle(
                                        fontSize: 10.5,
                                        letterSpacing: 0.8,
                                        color: AppTheme.viewerFg,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(height: compact ? 8 : 12),
                // 前景文字轻微正向视差，拉开与照片的景深层次
                Transform.translate(
                  offset: Offset(
                    -effectiveTilt.dx * 2.5,
                    -effectiveTilt.dy * 1.8,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        SizedBox(
                          width: double.infinity,
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            alignment: WrapAlignment.spaceBetween,
                            children: <Widget>[
                              Text(
                                album.title,
                                style: AppTheme.albumTitleStyle.copyWith(
                                  fontSize: compact ? 22 : 25,
                                ),
                              ),
                              Text(
                                '${album.date} · ${album.photos.length} 帧胶片',
                                style: AppTheme.albumDateStyle,
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: compact ? 3 : 5),
                        Text(
                          album.subtitle,
                          style: AppTheme.bodyStyle.copyWith(
                            color: AppTheme.textSecondary,
                            fontSize: compact ? 13.5 : 14.5,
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
    );
  }
}

/// 液态玻璃悬浮行动岛：左侧流光「播放回忆」主按钮 + 右侧「杂志流 / 网格」流体切换胶囊。
class _LiquidActionIsland extends StatelessWidget {
  const _LiquidActionIsland({
    required this.layoutMode,
    required this.tilt,
    required this.onPlayTap,
    required this.onModeChanged,
  });

  final AlbumLayoutMode layoutMode;
  final Offset tilt;
  final VoidCallback onPlayTap;
  final ValueChanged<AlbumLayoutMode> onModeChanged;

  @override
  Widget build(BuildContext context) {
    return LiquidGlassContainer(
      borderRadius: 999,
      blurSigma: 16,
      tilt: tilt,
      padding: const EdgeInsets.all(5),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Semantics(
              button: true,
              label: '播放回忆，进入电影级多风格回忆短片',
              child: SpringPressable(
                onTap: onPlayTap,
                borderRadius: 999,
                rippleColor: Colors.white,
                child: ShimmerSweep(
                  borderRadius: 999,
                  child: Container(
                    height: AppTheme.minTapTarget,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: <Color>[
                          Color(0xFFB55672),
                          AppTheme.accentRose,
                        ],
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: AppTheme.accentRose.withValues(alpha: 0.28),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Icon(
                          Icons.play_arrow_rounded,
                          size: 20,
                          color: AppTheme.onAccent,
                        ),
                        SizedBox(width: 6),
                        Text(
                          '播放回忆',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            letterSpacing: 1.0,
                            color: AppTheme.onAccent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          _LiquidModeSwitch(
            layoutMode: layoutMode,
            onModeChanged: onModeChanged,
          ),
        ],
      ),
    );
  }
}

class _LiquidModeSwitch extends StatelessWidget {
  const _LiquidModeSwitch({
    required this.layoutMode,
    required this.onModeChanged,
  });

  final AlbumLayoutMode layoutMode;
  final ValueChanged<AlbumLayoutMode> onModeChanged;

  @override
  Widget build(BuildContext context) {
    final isMagazine = layoutMode == AlbumLayoutMode.magazine;

    return Container(
      height: AppTheme.minTapTarget,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppTheme.cardBorder.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Stack(
        children: <Widget>[
          AnimatedAlign(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutBack,
            alignment:
                isMagazine ? Alignment.centerLeft : Alignment.centerRight,
            child: Container(
              width: 58,
              height: AppTheme.minTapTarget - 6,
              decoration: BoxDecoration(
                color: AppTheme.cardSurface,
                borderRadius: BorderRadius.circular(999),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: AppTheme.textPrimary.withValues(alpha: 0.08),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _SwitchOption(
                label: '故事',
                selected: isMagazine,
                semanticsLabel: '切换为四幕杂志故事流排版',
                onTap: () => onModeChanged(AlbumLayoutMode.magazine),
              ),
              _SwitchOption(
                label: '网格',
                selected: !isMagazine,
                semanticsLabel: '切换为三列照片网格排版',
                onTap: () => onModeChanged(AlbumLayoutMode.grid),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SwitchOption extends StatelessWidget {
  const _SwitchOption({
    required this.label,
    required this.selected,
    required this.semanticsLabel,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final String semanticsLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: semanticsLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 58,
          height: AppTheme.minTapTarget - 6,
          child: Center(
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 200),
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? AppTheme.accentRose : AppTheme.textSecondary,
              ),
              child: Text(label),
            ),
          ),
        ),
      ),
    );
  }
}

/// 视图一：四幕情绪章节错落杂志故事流（方案 C 排版灵魂 × 方案 A 液态玻璃卡片）。
class _MagazineStoryFeed extends StatelessWidget {
  const _MagazineStoryFeed({
    super.key,
    required this.album,
    required this.store,
    required this.tileKeys,
    required this.thumbProviders,
    required this.tilt,
    required this.onPhotoTap,
  });

  final AlbumModel album;
  final MemoryInteractionStore store;
  final Map<String, GlobalKey> tileKeys;
  final Map<String, ImageProvider> thumbProviders;
  final Offset tilt;
  final ValueChanged<int> onPhotoTap;

  @override
  Widget build(BuildContext context) {
    final photos = album.photos;
    final List<Widget> blocks = <Widget>[];

    int? lastChapter;
    int i = 0;
    while (i < photos.length) {
      final photo = photos[i];
      if (lastChapter != photo.chapterIndex) {
        lastChapter = photo.chapterIndex;
        if (blocks.isNotEmpty) {
          blocks.add(const SizedBox(height: 18));
        }
        blocks.add(
          _ChapterHeader(
            tag: photo.chapterTag,
            quote: photo.chapterNote,
          ),
        );
        blocks.add(const SizedBox(height: 12));
      }

      // 横图以全宽电影大画幅卡片展示；相邻两张同章节竖图组成错落双栏
      final bool canPairPortrait = !photo.isLandscape &&
          i + 1 < photos.length &&
          !photos[i + 1].isLandscape &&
          photos[i + 1].chapterIndex == photo.chapterIndex;

      if (canPairPortrait) {
        final firstIdx = i;
        final secondIdx = i + 1;
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: _MagazinePhotoCard(
                    key: tileKeys[photos[firstIdx].id],
                    photo: photos[firstIdx],
                    index: firstIdx,
                    total: photos.length,
                    hearts: store.heartCountFor(photos[firstIdx]),
                    whisperCount: store.whispersFor(photos[firstIdx]).length,
                    imageProvider: thumbProviders[photos[firstIdx].id]!,
                    aspectRatio: 0.78,
                    tilt: tilt,
                    onTap: () => onPhotoTap(firstIdx),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: _MagazinePhotoCard(
                      key: tileKeys[photos[secondIdx].id],
                      photo: photos[secondIdx],
                      index: secondIdx,
                      total: photos.length,
                      hearts: store.heartCountFor(photos[secondIdx]),
                      whisperCount: store.whispersFor(photos[secondIdx]).length,
                      imageProvider: thumbProviders[photos[secondIdx].id]!,
                      aspectRatio: 0.78,
                      tilt: tilt,
                      onTap: () => onPhotoTap(secondIdx),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        i += 2;
      } else {
        final currentIdx = i;
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _MagazinePhotoCard(
              key: tileKeys[photo.id],
              photo: photo,
              index: currentIdx,
              total: photos.length,
              hearts: store.heartCountFor(photo),
              whisperCount: store.whispersFor(photo).length,
              imageProvider: thumbProviders[photo.id]!,
              aspectRatio: photo.isLandscape ? 1.56 : 0.86,
              tilt: tilt,
              onTap: () => onPhotoTap(currentIdx),
            ),
          ),
        );
        i += 1;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: blocks,
    );
  }
}

class _ChapterHeader extends StatelessWidget {
  const _ChapterHeader({
    required this.tag,
    required this.quote,
  });

  final String tag;
  final String quote;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(tag, style: AppTheme.chapterTagStyle),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  height: 0.8,
                  color: AppTheme.accentRose.withValues(alpha: 0.24),
                ),
              ),
            ],
          ),
          if (quote.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(quote, style: AppTheme.chapterQuoteStyle),
          ],
        ],
      ),
    );
  }
}

class _MagazinePhotoCard extends StatelessWidget {
  const _MagazinePhotoCard({
    super.key,
    required this.photo,
    required this.index,
    required this.total,
    required this.hearts,
    required this.whisperCount,
    required this.imageProvider,
    required this.aspectRatio,
    required this.tilt,
    required this.onTap,
  });

  final PhotoItem photo;
  final int index;
  final int total;
  final int hearts;
  final int whisperCount;
  final ImageProvider imageProvider;
  final double aspectRatio;
  final Offset tilt;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '第 ${index + 1} 张照片（共 $total 张），${photo.timeLabel}，${photo.caption}',
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 18,
        playGlassSound: true,
        child: LiquidGlassContainer(
          borderRadius: 18,
          blurSigma: 10,
          enableBlur: false,
          tilt: tilt,
          fillColor: AppTheme.cardSurface.withValues(alpha: 0.92),
          padding: const EdgeInsets.fromLTRB(7, 7, 7, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AspectRatio(
                aspectRatio: aspectRatio,
                child: Hero(
                  tag: 'grid_${photo.id}',
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(13),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        Image(
                          image: imageProvider,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          excludeFromSemantics: true,
                        ),
                        Positioned(
                          left: 8,
                          top: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.viewerBg.withValues(alpha: 0.48),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              photo.timeLabel,
                              style: const TextStyle(
                                fontSize: 10.5,
                                color: AppTheme.viewerFg,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          right: 8,
                          bottom: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.viewerBg.withValues(alpha: 0.48),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                const Icon(
                                  Icons.auto_awesome,
                                  size: 11,
                                  color: AppTheme.accentGold,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  '$hearts',
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w500,
                                    color: AppTheme.viewerFg,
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
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  photo.caption,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    height: 1.35,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  whisperCount > 0 ? '${photo.location} · $whisperCount 条悄悄话' : photo.location,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 11.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 视图二：三列圆角精致网格缩略图。
class _GridPhotoTile extends StatelessWidget {
  const _GridPhotoTile({
    super.key,
    required this.photo,
    required this.index,
    required this.total,
    required this.hearts,
    required this.imageProvider,
    required this.onTap,
  });

  final PhotoItem photo;
  final int index;
  final int total;
  final int hearts;
  final ImageProvider imageProvider;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '第 ${index + 1} 张照片（共 $total 张），${photo.timeLabel}，${photo.caption}',
      child: SpringPressable(
        onTap: onTap,
        borderRadius: AppTheme.gridTileRadius,
        playGlassSound: true,
        child: Container(
          decoration: BoxDecoration(
            color: AppTheme.cardBorder,
            borderRadius: BorderRadius.circular(AppTheme.gridTileRadius),
          ),
          clipBehavior: Clip.antiAlias,
          child: Hero(
            tag: 'grid_${photo.id}',
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Image(
                  image: imageProvider,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  excludeFromSemantics: true,
                ),
                Positioned(
                  left: 6,
                  bottom: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.viewerBg.withValues(alpha: 0.50),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      photo.timeLabel,
                      style: const TextStyle(
                        fontSize: 10,
                        color: AppTheme.viewerFg,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 6,
                  bottom: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.viewerBg.withValues(alpha: 0.50),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(
                          Icons.auto_awesome,
                          size: 9.5,
                          color: AppTheme.accentGold,
                        ),
                        const SizedBox(width: 2),
                        Text(
                          '$hearts',
                          style: const TextStyle(
                            fontSize: 10,
                            color: AppTheme.viewerFg,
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
    );
  }
}
