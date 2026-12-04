import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../../models/album_model.dart';
import '../../../services/album_library_store.dart';
import '../../../services/haptics_service.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/gallery_theme_pack.dart';
import '../../../theme/theme_typography.dart';
import '../../../utils/image_providers.dart';
import '../../../widgets/spring_pressable.dart';
import '../home_album_cards.dart';

/// 分支 E（`ui-v7-desk`）：阳光桌面 · 相框陈列台。
///
/// 在桌面左上角叠加一层 `RepaintBoundary` 隔离的静态自然斜射柔窗光影，
/// 绝非激光射线、网格或荧光炫光；静止态零 Ticker、零额外重绘。
class DeskSunlightOverlay extends StatelessWidget {
  const DeskSunlightOverlay({
    super.key,
    required this.theme,
  });

  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    return RepaintBoundary(
      child: IgnorePointer(
        child: CustomPaint(
          painter: _DeskSunlightPainter(
            themeId: pack.id,
            isLight: theme.isLight,
            accent: pack.accent,
            secondaryAccent: pack.secondaryAccent,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _DeskSunlightPainter extends CustomPainter {
  const _DeskSunlightPainter({
    required this.themeId,
    required this.isLight,
    required this.accent,
    required this.secondaryAccent,
  });

  final GalleryThemeId themeId;
  final bool isLight;
  final Color accent;
  final Color secondaryAccent;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final Color warmSpotColor = switch (themeId) {
      GalleryThemeId.warmPaper => const Color(0xFFFFF8EC),
      GalleryThemeId.seaSalt => const Color(0xFFFFFFFF),
      GalleryThemeId.teaHerb => const Color(0xFFFAFDF6),
      GalleryThemeId.eveningCinema => secondaryAccent,
      GalleryThemeId.porcelain => const Color(0xFFFFFFFF),
    };

    final double baseOpacity = isLight ? 0.14 : 0.065;
    final double secondaryOpacity = isLight ? 0.09 : 0.04;

    // 1. 左上自然斜射柔窗漫射主光斑（大范围软边缘椭圆，柔和倾落桌面）
    canvas.save();
    canvas.translate(size.width * 0.12, size.height * 0.14);
    canvas.rotate(0.46);
    final Rect mainBeamRect = Rect.fromCenter(
      center: Offset.zero,
      width: size.width * 0.92,
      height: size.height * 0.44,
    );
    final Paint mainBeamPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.25, -0.25),
        radius: 0.85,
        colors: <Color>[
          warmSpotColor.withValues(alpha: baseOpacity),
          warmSpotColor.withValues(alpha: baseOpacity * 0.45),
          warmSpotColor.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.52, 1.0],
      ).createShader(mainBeamRect);
    canvas.drawOval(mainBeamRect, mainBeamPaint);
    canvas.restore();

    // 2. 第二道平行微光斑（模拟自然窗棂间的软漫射余光，极克制存在感）
    canvas.save();
    canvas.translate(size.width * 0.28, size.height * 0.30);
    canvas.rotate(0.46);
    final Rect subBeamRect = Rect.fromCenter(
      center: Offset.zero,
      width: size.width * 0.72,
      height: size.height * 0.24,
    );
    final Paint subBeamPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.15, -0.1),
        radius: 0.82,
        colors: <Color>[
          warmSpotColor.withValues(alpha: secondaryOpacity),
          accent.withValues(alpha: secondaryOpacity * 0.22),
          warmSpotColor.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.48, 1.0],
      ).createShader(subBeamRect);
    canvas.drawOval(subBeamRect, subBeamPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DeskSunlightPainter oldDelegate) {
    return oldDelegate.themeId != themeId ||
        oldDelegate.isLight != isLight ||
        oldDelegate.accent != accent ||
        oldDelegate.secondaryAccent != secondaryAccent;
  }
}

/// 分支 E 分类画廊桌面舞台：
/// - 若存在胶囊/动态瞬间契约，按约定精确落位（保证既有测试位置断言 100% 成立）；
/// - 通过局部 [ValueNotifier] 刷新中央桌立主相框、双把玩小物与抽屉目录，抽牌切册零整页重建；
/// - 响应外部 `recentlyAddedAlbumId` 自动将新相册摆入桌立主相框，删剩 0/1 本或删焦点册安全降级；
/// - 底部统一保留 `safeBottom + 104` 安全留白，彻底避免浮动 Dock 遮挡末张卡片。
class DeskHomeCategoryPage extends StatefulWidget {
  const DeskHomeCategoryPage({
    super.key,
    required this.category,
    required this.filteredAlbums,
    required this.theme,
    required this.themeId,
    required this.ambientTintEnabled,
    required this.recentlyAddedAlbumId,
    required this.tilt,
    required this.safeBottom,
    required this.coupleLabel,
    required this.coupleSignature,
    required this.togetherDays,
    required this.nextMilestoneSummary,
    required this.capsule,
    required this.capsuleDismissed,
    required this.capsuleWidget,
    required this.motionEntries,
    required this.motionEntryWidget,
    required this.onOpenAlbum,
    required this.onLongPressAlbum,
    required this.onPlayAlbum,
    required this.onCreateAlbum,
    required this.onCoupleProfileTap,
    required this.onOpenMotionMoments,
    required this.onCapsuleQuickTap,
    required this.onScrollDelta,
  });

  final String category;
  final List<AlbumModel> filteredAlbums;
  final AdaptivePhotoTheme theme;
  final GalleryThemeId themeId;
  final bool ambientTintEnabled;
  final String? recentlyAddedAlbumId;
  final Offset tilt;
  final double safeBottom;
  final String coupleLabel;
  final String coupleSignature;
  final int? togetherDays;
  final String? nextMilestoneSummary;
  final MemoriesCapsulePayload? capsule;
  final bool capsuleDismissed;
  final Widget? capsuleWidget;
  final List<LibraryPhotoEntry> motionEntries;
  final Widget? motionEntryWidget;
  final ValueChanged<AlbumModel> onOpenAlbum;
  final void Function(AlbumModel album, AdaptivePhotoTheme albumTheme)
      onLongPressAlbum;
  final ValueChanged<AlbumModel> onPlayAlbum;
  final VoidCallback onCreateAlbum;
  final VoidCallback onCoupleProfileTap;
  final VoidCallback onOpenMotionMoments;
  final VoidCallback onCapsuleQuickTap;
  final void Function(double delta, double pixels) onScrollDelta;

  @override
  State<DeskHomeCategoryPage> createState() => _DeskHomeCategoryPageState();
}

class _DeskHomeCategoryPageState extends State<DeskHomeCategoryPage> {
  final ValueNotifier<String?> _focusedAlbumId = ValueNotifier<String?>(null);

  @override
  void initState() {
    super.initState();
    _syncFocusedAlbum(previousRecentId: null);
  }

  @override
  void didUpdateWidget(covariant DeskHomeCategoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncFocusedAlbum(previousRecentId: oldWidget.recentlyAddedAlbumId);
  }

  @override
  void dispose() {
    _focusedAlbumId.dispose();
    super.dispose();
  }

  void _syncFocusedAlbum({required String? previousRecentId}) {
    final albums = widget.filteredAlbums;
    if (albums.isEmpty) {
      _focusedAlbumId.value = null;
      return;
    }

    final current = _focusedAlbumId.value;
    final currentIdx = current == null
        ? -1
        : albums.indexWhere((a) => a.albumId == current);
    final currentAlbum = currentIdx >= 0 ? albums[currentIdx] : null;

    // 外部/抽屉新建相册时：若当前未锁定在置顶相册上（或新册自身置顶），自动将其摆上桌立主相框；
    // 若当前桌立的是置顶主力相册且新册为普通相册，则保留置顶相册在主画框中，新册自然落入下方抽屉。
    final recentId = widget.recentlyAddedAlbumId;
    if (recentId != null && recentId != previousRecentId) {
      final recentIdx = albums.indexWhere((a) => a.albumId == recentId);
      if (recentIdx >= 0) {
        final recentAlbum = albums[recentIdx];
        if (currentAlbum == null ||
            !currentAlbum.isPinned ||
            recentAlbum.isPinned) {
          _focusedAlbumId.value = recentId;
          return;
        }
      }
    }

    if (currentAlbum == null) {
      _focusedAlbumId.value = albums.first.albumId;
    }
  }

  int _resolveSafeFocusIndex(List<AlbumModel> albums, String? focusedId) {
    if (albums.isEmpty) return 0;
    if (focusedId != null) {
      final idx = albums.indexWhere((a) => a.albumId == focusedId);
      if (idx >= 0) return idx;
    }
    return 0;
  }

  void _selectFocusedIndex(int index) {
    final albums = widget.filteredAlbums;
    if (albums.isEmpty) return;
    final safeIdx = index.clamp(0, albums.length - 1);
    final targetId = albums[safeIdx].albumId;
    if (_focusedAlbumId.value == targetId) return;
    _focusedAlbumId.value = targetId;
  }

  @override
  Widget build(BuildContext context) {
    final albums = widget.filteredAlbums;
    final theme = widget.theme;
    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final screenHeight = screenSize.height;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool isWide = screenWidth >= 520;
    final bool isCompactHeight = screenHeight <= 620;
    final double hPad = isWide ? 24.0 : (screenWidth <= 340 ? 16.0 : 20.0);
    final double sectionGap = isCompactHeight ? 1.0 : 10.0;
    final double maxStageWidth = isWide ? 540.0 : double.infinity;

    Widget constrainStage(Widget child) {
      if (!isWide) return child;
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxStageWidth),
          child: child,
        ),
      );
    }

    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis == Axis.vertical &&
            notification.scrollDelta != null) {
          widget.onScrollDelta(
            notification.scrollDelta!,
            notification.metrics.pixels,
          );
        }
        return false;
      },
      child: CustomScrollView(
        key: PageStorageKey<String>('cat_scroll_${widget.category}'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          if (albums.isEmpty) ...<Widget>[
            if (widget.capsuleWidget != null)
              SliverToBoxAdapter(
                child: constrainStage(
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 12),
                    child: widget.capsuleWidget!,
                  ),
                ),
              ),
            SliverFillRemaining(
              hasScrollBody: false,
              fillOverscroll: false,
              child: HomeEmptyCategoryState(
                category: widget.category,
                theme: theme,
                safeBottom: widget.safeBottom,
                onCreateAlbum: widget.onCreateAlbum,
              ),
            ),
          ] else ...<Widget>[
            if (!isCompactHeight) const SliverToBoxAdapter(child: SizedBox(height: 6)),
            // 单槽位轻书签契约：有胶囊优先置于主相框上方；无胶囊有动态则动态入口置于主相框上方
            if (widget.capsuleWidget != null)
              SliverToBoxAdapter(
                child: constrainStage(
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, sectionGap),
                    child: widget.capsuleWidget!,
                  ),
                ),
              )
            else if (widget.motionEntryWidget != null)
              SliverToBoxAdapter(
                child: constrainStage(
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, sectionGap),
                    child: widget.motionEntryWidget!,
                  ),
                ),
              ),

            // 1. 中央立体装裱「桌立主相框」（局部订阅焦点变化，零整页重建）
            SliverToBoxAdapter(
              child: constrainStage(
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, sectionGap),
                  child: ValueListenableBuilder<String?>(
                    valueListenable: _focusedAlbumId,
                    builder: (context, focusedId, _) {
                      final focusIdx = _resolveSafeFocusIndex(albums, focusedId);
                      final focusedAlbum = albums[focusIdx];
                      final focusedTheme = AdaptivePhotoTheme.fromAlbumWithPack(
                        focusedAlbum,
                        themeId: widget.themeId,
                        ambientTintEnabled: widget.ambientTintEnabled,
                      );
                      return _DeskMainFrameStage(
                        album: focusedAlbum,
                        albumTheme: focusedTheme,
                        pageTheme: theme,
                        screenWidth: screenWidth,
                        dpr: dpr,
                        tilt: widget.tilt,
                        highlightNew:
                            widget.recentlyAddedAlbumId == focusedAlbum.albumId,
                        deckIndex: focusIdx,
                        deckTotal: albums.length,
                        compactHeight: isCompactHeight,
                        onOpenAlbum: () => widget.onOpenAlbum(focusedAlbum),
                        onLongPress: () => widget.onLongPressAlbum(
                          focusedAlbum,
                          focusedTheme,
                        ),
                        onPlayAlbum: () => widget.onPlayAlbum(focusedAlbum),
                      );
                    },
                  ),
                ),
              ),
            ),

            // 2. 桌面下半区「双把玩小物」：左 3D 可抽拉相纸叠 + 右实体台历便签卡
            SliverToBoxAdapter(
              child: constrainStage(
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, sectionGap),
                  child: ValueListenableBuilder<String?>(
                    valueListenable: _focusedAlbumId,
                    builder: (context, focusedId, _) {
                      final focusIdx = _resolveSafeFocusIndex(albums, focusedId);
                      return _DeskInteractivePropsRow(
                        albums: albums,
                        focusedIndex: focusIdx,
                        theme: theme,
                        screenWidth: screenWidth,
                        dpr: dpr,
                        compactHeight: isCompactHeight,
                        coupleLabel: widget.coupleLabel,
                        coupleSignature: widget.coupleSignature,
                        togetherDays: widget.togetherDays,
                        nextMilestoneSummary: widget.nextMilestoneSummary,
                        capsule: widget.capsule,
                        capsuleDismissed: widget.capsuleDismissed,
                        motionCount: widget.motionEntries.length,
                        onFocusChanged: _selectFocusedIndex,
                        onOpenAlbum: widget.onOpenAlbum,
                        onCoupleProfileTap: widget.onCoupleProfileTap,
                        onOpenMotionMoments: widget.onOpenMotionMoments,
                        onCapsuleQuickTap: widget.onCapsuleQuickTap,
                      );
                    },
                  ),
                ),
              ),
            ),

            // 若胶囊已占顶部槽位且存在动态瞬间，将动态瞬间入口顺延放在主画框下方（满足绝对位置契约）
            if (widget.capsuleWidget != null &&
                widget.motionEntryWidget != null)
              SliverToBoxAdapter(
                child: constrainStage(
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, sectionGap),
                    child: widget.motionEntryWidget!,
                  ),
                ),
              ),

            // 3. 桌面下方平滑滚出「全部桌面相册抽屉」（独立 Sliver 局部监听，不漏第 1 册且不重复）
            _DeskDrawerSliverSection(
              albums: albums,
              focusedAlbumIdListenable: _focusedAlbumId,
              theme: theme,
              themeId: widget.themeId,
              ambientTintEnabled: widget.ambientTintEnabled,
              recentlyAddedAlbumId: widget.recentlyAddedAlbumId,
              coupleSignature: widget.coupleSignature,
              screenWidth: screenWidth,
              dpr: dpr,
              hPad: hPad,
              isWide: isWide,
              maxStageWidth: maxStageWidth,
              compactHeight: isCompactHeight,
              onOpenAlbum: widget.onOpenAlbum,
              onLongPressAlbum: widget.onLongPressAlbum,
              onPlayAlbum: widget.onPlayAlbum,
              onCreateAlbum: widget.onCreateAlbum,
            ),

            // 统一足额安全底部留白，防止 320x568 下浮动 Dock 遮挡末尾卡片
            SliverToBoxAdapter(
              child: SizedBox(height: widget.safeBottom + 104),
            ),
          ],
        ],
      ),
    );
  }
}

/// 抽屉区独立 Sliver 状态节点：
/// 仅在 `_focusedAlbumId` 或相册列表变动时局部刷新抽屉，并过滤掉当前桌立相框展示的相册，
/// 保证抽牌切换后第 1 本相册不会从目录失踪，也绝不会上下重复出现。
class _DeskDrawerSliverSection extends StatefulWidget {
  const _DeskDrawerSliverSection({
    required this.albums,
    required this.focusedAlbumIdListenable,
    required this.theme,
    required this.themeId,
    required this.ambientTintEnabled,
    required this.recentlyAddedAlbumId,
    required this.coupleSignature,
    required this.screenWidth,
    required this.dpr,
    required this.hPad,
    required this.isWide,
    required this.maxStageWidth,
    required this.compactHeight,
    required this.onOpenAlbum,
    required this.onLongPressAlbum,
    required this.onPlayAlbum,
    required this.onCreateAlbum,
  });

  final List<AlbumModel> albums;
  final ValueNotifier<String?> focusedAlbumIdListenable;
  final AdaptivePhotoTheme theme;
  final GalleryThemeId themeId;
  final bool ambientTintEnabled;
  final String? recentlyAddedAlbumId;
  final String coupleSignature;
  final double screenWidth;
  final double dpr;
  final double hPad;
  final bool isWide;
  final double maxStageWidth;
  final bool compactHeight;
  final ValueChanged<AlbumModel> onOpenAlbum;
  final void Function(AlbumModel album, AdaptivePhotoTheme albumTheme)
      onLongPressAlbum;
  final ValueChanged<AlbumModel> onPlayAlbum;
  final VoidCallback onCreateAlbum;

  @override
  State<_DeskDrawerSliverSection> createState() =>
      _DeskDrawerSliverSectionState();
}

class _DeskDrawerSliverSectionState extends State<_DeskDrawerSliverSection> {
  @override
  void initState() {
    super.initState();
    widget.focusedAlbumIdListenable.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant _DeskDrawerSliverSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusedAlbumIdListenable !=
        widget.focusedAlbumIdListenable) {
      oldWidget.focusedAlbumIdListenable.removeListener(_onFocusChanged);
      widget.focusedAlbumIdListenable.addListener(_onFocusChanged);
    }
  }

  @override
  void dispose() {
    widget.focusedAlbumIdListenable.removeListener(_onFocusChanged);
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  Widget _constrainStage(Widget child) {
    if (!widget.isWide) return child;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxStageWidth),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final albums = widget.albums;
    final focusedId = widget.focusedAlbumIdListenable.value;
    final effectiveFocusId =
        (focusedId != null && albums.any((a) => a.albumId == focusedId))
            ? focusedId
            : (albums.isNotEmpty ? albums.first.albumId : null);

    final List<AlbumModel> drawerAlbums = albums
        .where((a) => a.albumId != effectiveFocusId)
        .toList(growable: false);
    final Map<String, int> drawerIndices = <String, int>{
      for (int i = 0; i < drawerAlbums.length; i++) drawerAlbums[i].albumId: i,
    };

    return SliverMainAxisGroup(
      slivers: <Widget>[
        if (drawerAlbums.isNotEmpty || albums.length <= 2)
          SliverToBoxAdapter(
            child: _constrainStage(
              Padding(
                padding: EdgeInsets.fromLTRB(
                  widget.hPad,
                  0,
                  widget.hPad,
                  widget.compactHeight ? 0 : 8,
                ),
                child: _DeskDrawerSectionHeader(
                  theme: widget.theme,
                  drawerCount: drawerAlbums.length,
                  totalCount: albums.length,
                  compactHeight: widget.compactHeight,
                ),
              ),
            ),
          ),
        if (drawerAlbums.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: widget.hPad),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final album = drawerAlbums[index];
                  final albumTheme = AdaptivePhotoTheme.fromAlbumWithPack(
                    album,
                    themeId: widget.themeId,
                    ambientTintEnabled: widget.ambientTintEnabled,
                  );
                  return KeyedSubtree(
                    key: ValueKey<String>(album.albumId),
                    child: _constrainStage(
                      Padding(
                        padding: EdgeInsets.only(
                          bottom: widget.compactHeight ? 8 : 14,
                        ),
                        child: HomeHorizontalAlbumCard(
                          key: ValueKey<String>('h_card_${album.albumId}'),
                          album: album,
                          pageTheme: widget.theme,
                          albumTheme: albumTheme,
                          screenWidth: widget.screenWidth,
                          dpr: widget.dpr,
                          highlightNew:
                              widget.recentlyAddedAlbumId == album.albumId,
                          onOpenAlbum: () => widget.onOpenAlbum(album),
                          onLongPress: () =>
                              widget.onLongPressAlbum(album, albumTheme),
                          onPlayAlbum: () => widget.onPlayAlbum(album),
                        ),
                      ),
                    ),
                  );
                },
                childCount: drawerAlbums.length,
                findChildIndexCallback: (key) =>
                    key is ValueKey<String> ? drawerIndices[key.value] : null,
              ),
            ),
          ),
        if (albums.length <= 2)
          SliverToBoxAdapter(
            child: _constrainStage(
              Padding(
                padding: EdgeInsets.fromLTRB(
                  widget.hPad,
                  0,
                  widget.hPad,
                  widget.compactHeight ? 4 : 10,
                ),
                child: HomeCreateAlbumInlineTile(
                  theme: widget.theme,
                  coupleSignature: widget.coupleSignature,
                  onTap: widget.onCreateAlbum,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 中央立体装裱「桌立主相框」包装层：
/// 为 [HomeFeaturedAlbumCard] 赋予双层自然光桌立投影、桌面陈列台衬线与切册温和过渡动效。
class _DeskMainFrameStage extends StatelessWidget {
  const _DeskMainFrameStage({
    required this.album,
    required this.albumTheme,
    required this.pageTheme,
    required this.screenWidth,
    required this.dpr,
    required this.tilt,
    required this.highlightNew,
    required this.deckIndex,
    required this.deckTotal,
    required this.compactHeight,
    required this.onOpenAlbum,
    required this.onLongPress,
    required this.onPlayAlbum,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme albumTheme;
  final AdaptivePhotoTheme pageTheme;
  final double screenWidth;
  final double dpr;
  final Offset tilt;
  final bool highlightNew;
  final int deckIndex;
  final int deckTotal;
  final bool compactHeight;
  final VoidCallback onOpenAlbum;
  final VoidCallback onLongPress;
  final VoidCallback onPlayAlbum;

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Duration switchDuration = Duration(
      milliseconds: reduceMotion ? 120 : 280,
    );

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compactHeight ? 26 : 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
        RepaintBoundary(
          child: DecoratedBox(
            key: const Key('desk_main_frame_stage'),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(albumTheme.cardRadius + 2),
              boxShadow: <BoxShadow>[
                // 1. 相框底缘着地近影（稳重立于桌面）
                BoxShadow(
                  color: pageTheme.isLight
                      ? const Color(0x221E1A16)
                      : Colors.black.withValues(alpha: 0.45),
                  blurRadius: 12,
                  spreadRadius: -3,
                  offset: const Offset(0, 8),
                ),
                // 2. 左上自然窗光投向右下方的长距柔漫射投影
                BoxShadow(
                  color: pageTheme.isLight
                      ? const Color(0x16241E18)
                      : Colors.black.withValues(alpha: 0.28),
                  blurRadius: 28,
                  spreadRadius: -4,
                  offset: const Offset(8, 16),
                ),
              ],
            ),
            child: AnimatedSwitcher(
              duration: switchDuration,
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) {
                if (reduceMotion) {
                  return FadeTransition(opacity: animation, child: child);
                }
                return FadeTransition(
                  opacity: animation,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.985, end: 1.0).animate(
                      animation,
                    ),
                    child: child,
                  ),
                );
              },
              child: KeyedSubtree(
                key: ValueKey<String>('desk_frame_${album.albumId}'),
                child: HomeFeaturedAlbumCard(
                  album: album,
                  albumTheme: albumTheme,
                  screenWidth: screenWidth,
                  dpr: dpr,
                  tilt: tilt,
                  highlightNew: highlightNew,
                  onOpenAlbum: onOpenAlbum,
                  onLongPress: onLongPress,
                  onPlayAlbum: onPlayAlbum,
                ),
              ),
            ),
          ),
        ),
        if (!compactHeight) ...<Widget>[
          const SizedBox(height: 4),
          // 桌立相框陈列台木质/瓷面微支撑线与台签指示
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Container(
                    height: 1.0,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: <Color>[
                          Colors.transparent,
                          pageTheme.cardBorderColor.withValues(alpha: 0.7),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
                if (deckTotal >= 2) ...<Widget>[
                  const SizedBox(width: 8),
                  Text(
                    '桌立 ${(deckIndex + 1).toString().padLeft(2, '0')} / ${deckTotal.toString().padLeft(2, '0')}',
                    style: ThemeTypography.metaStyle(
                      color: pageTheme.textSecondary.withValues(alpha: 0.85),
                      fontSize: 10.5,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Container(
                      height: 1.0,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: <Color>[
                            Colors.transparent,
                            pageTheme.cardBorderColor.withValues(alpha: 0.7),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    ),
    );
  }
}

/// 桌面下半区双把玩小物排布：
/// 左：3D 可抽拉相册相纸叠；右：实体桌面台历便签卡。
class _DeskInteractivePropsRow extends StatelessWidget {
  const _DeskInteractivePropsRow({
    required this.albums,
    required this.focusedIndex,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.compactHeight,
    required this.coupleLabel,
    required this.coupleSignature,
    required this.togetherDays,
    required this.nextMilestoneSummary,
    required this.capsule,
    required this.capsuleDismissed,
    required this.motionCount,
    required this.onFocusChanged,
    required this.onOpenAlbum,
    required this.onCoupleProfileTap,
    required this.onOpenMotionMoments,
    required this.onCapsuleQuickTap,
  });

  final List<AlbumModel> albums;
  final int focusedIndex;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final bool compactHeight;
  final String coupleLabel;
  final String coupleSignature;
  final int? togetherDays;
  final String? nextMilestoneSummary;
  final MemoriesCapsulePayload? capsule;
  final bool capsuleDismissed;
  final int motionCount;
  final ValueChanged<int> onFocusChanged;
  final ValueChanged<AlbumModel> onOpenAlbum;
  final VoidCallback onCoupleProfileTap;
  final VoidCallback onOpenMotionMoments;
  final VoidCallback onCapsuleQuickTap;

  @override
  Widget build(BuildContext context) {
    final bool ultraNarrow = screenWidth <= 340;
    final double deckWidth = screenWidth >= 520
        ? 146.0
        : (ultraNarrow ? 104.0 : 120.0);
    final double deckHeight = compactHeight ? 82.0 : 112.0;
    final double gap = ultraNarrow ? 10.0 : 14.0;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        DeskAlbumDeckStack(
          albums: albums,
          focusedIndex: focusedIndex,
          theme: theme,
          screenWidth: screenWidth,
          devicePixelRatio: dpr,
          width: deckWidth,
          height: deckHeight,
          onFocusChanged: onFocusChanged,
          onOpenAlbum: onOpenAlbum,
        ),
        SizedBox(width: gap),
        Expanded(
          child: DeskCalendarMemoCard(
            theme: theme,
            coupleLabel: coupleLabel,
            coupleSignature: coupleSignature,
            togetherDays: togetherDays,
            nextMilestoneSummary: nextMilestoneSummary,
            capsule: capsule,
            capsuleDismissed: capsuleDismissed,
            motionCount: motionCount,
            albumCount: albums.length,
            compactHeight: compactHeight,
            onCoupleProfileTap: onCoupleProfileTap,
            onOpenMotionMoments: onOpenMotionMoments,
            onCapsuleQuickTap: onCapsuleQuickTap,
          ),
        ),
      ],
    );
  }
}

/// 左下角：可点击 / 手指轻划抽拉的 3D 叠放相册相纸叠。
///
/// 使用 `ValueNotifier<double>` 驱动拖拽偏移并缓存静态相纸子树，确保拖动时零整卡 rebuild；
/// 拨动顶层相纸后，相纸沿自然弧线滑出并沉入叠底，同时触发 `HapticsService.polaroidDrop`，
/// 并通过 [onFocusChanged] 联动切换中央桌立主相框展示的相册。
class DeskAlbumDeckStack extends StatefulWidget {
  const DeskAlbumDeckStack({
    super.key,
    required this.albums,
    required this.focusedIndex,
    required this.theme,
    required this.screenWidth,
    required this.devicePixelRatio,
    required this.onFocusChanged,
    required this.onOpenAlbum,
    this.width = 120.0,
    this.height = 112.0,
  });

  final List<AlbumModel> albums;
  final int focusedIndex;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double devicePixelRatio;
  final ValueChanged<int> onFocusChanged;
  final ValueChanged<AlbumModel> onOpenAlbum;
  final double width;
  final double height;

  @override
  State<DeskAlbumDeckStack> createState() => _DeskAlbumDeckStackState();
}

class _DeskAlbumDeckStackState extends State<DeskAlbumDeckStack>
    with TickerProviderStateMixin {
  late final AnimationController _swapCtrl;
  late final CurvedAnimation _swapCurve;
  late final AnimationController _snapCtrl;
  final ValueNotifier<double> _dragDyNotifier = ValueNotifier<double>(0.0);
  late final Listenable _animListenable;

  int _outgoingIndex = 0;
  bool _hasOutgoing = false;
  double _snapStartDy = 0.0;
  double _dragVelocityY = 0.0;
  bool _isDragging = false;

  // 缓存相纸静态子树（避免拖拽/动画每帧重建 Image 与 DecoratedBox）
  List<Widget> _cachedSlabs = const <Widget>[];
  List<String> _cachedSignatures = const <String>[];
  GalleryThemeId? _cachedThemeId;
  bool? _cachedIsLight;
  double? _cachedScreenWidth;
  double? _cachedDpr;

  @override
  void initState() {
    super.initState();
    _swapCtrl = AnimationController(
      vsync: this,
      duration: AppMotion.cardSwap,
      value: 1.0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          _hasOutgoing = false;
        }
      });
    _swapCurve = CurvedAnimation(
      parent: _swapCtrl,
      curve: AppMotion.swapCurve,
    );
    _snapCtrl = AnimationController(
      vsync: this,
      duration: AppMotion.quickSwitch,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          _dragDyNotifier.value = 0.0;
        }
      });
    _animListenable = Listenable.merge(<Listenable>[
      _swapCurve,
      _snapCtrl,
      _dragDyNotifier,
    ]);
  }

  @override
  void didUpdateWidget(covariant DeskAlbumDeckStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.albums.length < 2) {
      _hasOutgoing = false;
      _dragDyNotifier.value = 0.0;
      _isDragging = false;
      _swapCtrl.value = 1.0;
    }
  }

  @override
  void dispose() {
    _swapCurve.dispose();
    _swapCtrl.dispose();
    _snapCtrl.dispose();
    _dragDyNotifier.dispose();
    super.dispose();
  }

  void _ensureSlabsCached() {
    final albums = widget.albums;
    final count = albums.length;
    final sigs = List<String>.generate(count, (i) {
      final a = albums[i];
      final c = a.coverPhotoOrNull;
      return '${a.albumId}|${c?.assetPath ?? ''}|${c?.isAnimatedImage ?? false}';
    }, growable: false);

    final bool unchanged = _cachedSlabs.length == count &&
        _cachedThemeId == widget.theme.pack.id &&
        _cachedIsLight == widget.theme.isLight &&
        _cachedScreenWidth == widget.screenWidth &&
        _cachedDpr == widget.devicePixelRatio &&
        _sameStrings(_cachedSignatures, sigs);
    if (unchanged) return;

    _cachedSignatures = sigs;
    _cachedThemeId = widget.theme.pack.id;
    _cachedIsLight = widget.theme.isLight;
    _cachedScreenWidth = widget.screenWidth;
    _cachedDpr = widget.devicePixelRatio;
    _cachedSlabs = List<Widget>.generate(count, (i) {
      final album = albums[i];
      final cover = album.coverPhotoOrNull;
      final badge =
          '${(i + 1).toString().padLeft(2, '0')}/${count.toString().padLeft(2, '0')}';
      return RepaintBoundary(
        child: _DeskPrintPaperSlab(
          theme: widget.theme,
          badgeText: badge,
          coverPath: cover?.assetPath,
          isAnimatedCover: cover?.isAnimatedImage ?? false,
          screenWidth: widget.screenWidth,
          dpr: widget.devicePixelRatio,
          showBadge: true,
        ),
      );
    }, growable: false);
  }

  bool _sameStrings(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  double _liveDragDy() {
    if (_snapCtrl.isAnimating) {
      return lerpDouble(
            _snapStartDy,
            0.0,
            Curves.easeOutCubic.transform(_snapCtrl.value),
          ) ??
          0.0;
    }
    return _dragDyNotifier.value;
  }

  double _rubberBand(double d) {
    final clamped = (d / 36.0).clamp(-8.0, 8.0);
    final e2x = math.exp(2.0 * clamped);
    return 36.0 * ((e2x - 1.0) / (e2x + 1.0));
  }

  void _cycleNextAlbum() {
    final count = widget.albums.length;
    if (count == 0) return;
    if (count == 1) {
      widget.onOpenAlbum(widget.albums.first);
      return;
    }
    if (_swapCtrl.isAnimating && _swapCtrl.value < 0.35) return;

    _snapCtrl.stop();
    HapticsService.instance.trigger(HapticCue.polaroidDrop);
    final currentIdx = widget.focusedIndex.clamp(0, count - 1);
    final nextIdx = (currentIdx + 1) % count;

    if (AppMotion.reduceMotionOf(context)) {
      _dragDyNotifier.value = 0.0;
      _snapStartDy = 0.0;
      _isDragging = false;
      _hasOutgoing = false;
      _swapCtrl.value = 1.0;
      widget.onFocusChanged(nextIdx);
      return;
    }

    _outgoingIndex = currentIdx;
    _hasOutgoing = true;
    _dragDyNotifier.value = 0.0;
    _snapStartDy = 0.0;
    _isDragging = false;
    widget.onFocusChanged(nextIdx);
    _swapCtrl.forward(from: 0.0);
  }

  void _onVerticalDragStart(DragStartDetails details) {
    if (widget.albums.length < 2) return;
    if (_swapCtrl.isAnimating && _swapCtrl.value < 0.35) return;
    _snapCtrl.stop();
    _isDragging = true;
    _dragVelocityY = 0.0;
    _dragDyNotifier.value = 0.0;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (!_isDragging || widget.albums.length < 2) return;
    _dragVelocityY = details.primaryDelta ?? details.delta.dy;
    _dragDyNotifier.value = _rubberBand(_dragDyNotifier.value + details.delta.dy);
  }

  void _snapBack() {
    _isDragging = false;
    if (AppMotion.reduceMotionOf(context)) {
      _snapCtrl.stop();
      _dragDyNotifier.value = 0.0;
      _snapStartDy = 0.0;
      return;
    }
    _snapStartDy = _dragDyNotifier.value;
    _snapCtrl.forward(from: 0.0);
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (!_isDragging) return;
    final vy = details.primaryVelocity ?? (_dragVelocityY * 45.0);
    if (_dragDyNotifier.value.abs() >= 22.0 || vy.abs() >= 240.0) {
      _cycleNextAlbum();
      return;
    }
    _snapBack();
  }

  @override
  Widget build(BuildContext context) {
    final albums = widget.albums;
    final theme = widget.theme;
    final count = albums.length;
    final bool canCycle = count >= 2;
    final int safeFocused =
        count == 0 ? 0 : widget.focusedIndex.clamp(0, count - 1);

    final double cardW = (widget.width - 14.0).clamp(76.0, 128.0);
    final double cardH = widget.height - 10.0;

    if (count > 0) {
      _ensureSlabsCached();
    }

    return RepaintBoundary(
      child: Semantics(
        key: const Key('desk_album_deck'),
        button: true,
        label: canCycle ? '拨动相纸叠切换桌立相册' : '查看桌立相册',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _cycleNextAlbum,
          onVerticalDragStart: canCycle ? _onVerticalDragStart : null,
          onVerticalDragUpdate: canCycle ? _onVerticalDragUpdate : null,
          onVerticalDragEnd: canCycle ? _onVerticalDragEnd : null,
          onVerticalDragCancel: canCycle ? _snapBack : null,
          child: SizedBox(
            width: widget.width,
            height: widget.height,
            child: AnimatedBuilder(
              animation: _animListenable,
              builder: (context, _) {
                final double t = _swapCurve.value;
                final double dragDy = _liveDragDy();
                final List<Widget> layers = <Widget>[];

                if (count == 0) {
                  layers.add(
                    _buildPositionedPrint(
                      left: 6,
                      top: 6,
                      width: cardW,
                      height: cardH,
                      angle: -0.03,
                      child: _DeskPrintPaperSlab(
                        theme: theme,
                        badgeText: '00',
                        coverPath: null,
                        isAnimatedCover: false,
                        screenWidth: widget.screenWidth,
                        dpr: widget.devicePixelRatio,
                        showBadge: true,
                      ),
                    ),
                  );
                } else if (count == 1) {
                  layers.add(
                    _buildPositionedPrint(
                      left: 10,
                      top: 2,
                      width: cardW,
                      height: cardH,
                      angle: 0.055,
                      child: _DeskBlankPadSlab(theme: theme),
                    ),
                  );
                  layers.add(
                    _buildPositionedPrint(
                      left: 4,
                      top: 6,
                      width: cardW,
                      height: cardH,
                      angle: -0.018,
                      child: _cachedSlabs.first,
                    ),
                  );
                } else {
                  final int visibleLayers = math.min(count, 3);
                  final List<int> slotAlbumIndices = List<int>.generate(
                    visibleLayers,
                    (slot) => (safeFocused + slot) % count,
                  );

                  for (int slot = visibleLayers - 1; slot >= 0; slot--) {
                    final int albumIdx = slotAlbumIndices[slot];
                    final album = albums[albumIdx];
                    final double slotFloat = _hasOutgoing
                        ? (slot + (1.0 - t))
                        : slot.toDouble();
                    final double angle = switch (slot) {
                      0 => 0.0 + (dragDy * 0.0022),
                      1 =>
                        -0.055 * (1.0 - (1.0 - t) * (_hasOutgoing ? 0.3 : 0.0)),
                      _ => 0.062,
                    };
                    final double dx = slotFloat * 5.0;
                    final double dy =
                        (2.0 + (visibleLayers - 1 - slotFloat) * 2.5) +
                        (slot == 0 ? dragDy : 0.0);

                    layers.add(
                      _buildPositionedPrint(
                        key: ValueKey<String>(
                          'desk_deck_slot_${album.albumId}_$slot',
                        ),
                        left: 2 + dx,
                        top: dy,
                        width: cardW,
                        height: cardH,
                        angle: angle,
                        child: _cachedSlabs[albumIdx],
                      ),
                    );
                  }

                  if (_hasOutgoing &&
                      _outgoingIndex >= 0 &&
                      _outgoingIndex < count &&
                      t < 0.99) {
                    final outAlbum = albums[_outgoingIndex];
                    final double arc = math.sin(math.pi * t);
                    final double slideX = -24.0 * arc + 10.0 * t;
                    final double slideY = -18.0 * arc + 4.0 * t;
                    final double outAngle = -0.14 * arc + 0.06 * t;
                    final double opacity = (1.0 - t * 0.85).clamp(0.0, 1.0);

                    final Widget outLayer = _buildPositionedPrint(
                      key: ValueKey<String>('desk_deck_out_${outAlbum.albumId}'),
                      left: 2 + slideX,
                      top: 6 + slideY,
                      width: cardW,
                      height: cardH,
                      angle: outAngle,
                      child: Opacity(
                        opacity: opacity,
                        child: _cachedSlabs[_outgoingIndex],
                      ),
                    );
                    if (t < 0.52) {
                      layers.add(outLayer);
                    } else {
                      layers.insert(0, outLayer);
                    }
                  }
                }

                return Stack(
                  clipBehavior: Clip.none,
                  children: layers,
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPositionedPrint({
    Key? key,
    required double left,
    required double top,
    required double width,
    required double height,
    required double angle,
    required Widget child,
  }) {
    return Positioned(
      key: key,
      left: left,
      top: top,
      width: width,
      height: height,
      child: Transform.rotate(
        angle: angle,
        child: child,
      ),
    );
  }
}

class _DeskBlankPadSlab extends StatelessWidget {
  const _DeskBlankPadSlab({required this.theme});

  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: theme.paperFrameBg.withValues(alpha: 0.82),
        border: Border.all(color: theme.cardBorderColor, width: 0.8),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: theme.subtleShadowColor,
            blurRadius: 8,
            offset: const Offset(1, 3),
          ),
        ],
      ),
    );
  }
}

class _DeskPrintPaperSlab extends StatelessWidget {
  const _DeskPrintPaperSlab({
    required this.theme,
    required this.badgeText,
    required this.coverPath,
    required this.isAnimatedCover,
    required this.screenWidth,
    required this.dpr,
    this.showBadge = false,
  });

  final AdaptivePhotoTheme theme;
  final String badgeText;
  final String? coverPath;
  final bool isAnimatedCover;
  final double screenWidth;
  final double dpr;
  final bool showBadge;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    return Container(
      padding: const EdgeInsets.fromLTRB(5, 5, 5, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: theme.paperFrameBg,
        border: Border.all(
          color: pack.frameStyle == GalleryFrameStyle.specimenDoubleLine
              ? pack.accent.withValues(alpha: 0.28)
              : theme.cardBorderColor,
          width: 0.8,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: theme.isLight
                ? const Color(0x1C1F1A16)
                : Colors.black.withValues(alpha: 0.36),
            blurRadius: 10,
            offset: const Offset(2, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: coverPath != null
                  ? Image(
                      image: PhotoImageProviders.stillForTier(
                        coverPath!,
                        tier: PhotoDecodeTier.microGrid,
                        logicalScreenWidth: screenWidth * 0.32,
                        devicePixelRatio: dpr,
                        isAnimated: isAnimatedCover,
                      ),
                      fit: BoxFit.cover,
                      alignment: const Alignment(0, -0.22),
                      gaplessPlayback: true,
                      errorBuilder: (context, _, _) => ColoredBox(
                        color: theme.surfaceSecondary,
                      ),
                    )
                  : Container(
                      color: theme.surfaceSecondary,
                      child: Icon(
                        Icons.photo_library_outlined,
                        size: 20,
                        color: theme.textSecondary,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 5),
          Row(
            children: <Widget>[
              Icon(
                Icons.layers_outlined,
                size: 10.5,
                color: theme.textSecondary.withValues(alpha: 0.78),
              ),
              const SizedBox(width: 4),
              if (showBadge)
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        badgeText,
                        maxLines: 1,
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 右下角：实体桌面台历便签卡。
///
/// 端正整合「相伴天数」「往年今日胶囊提示」「动态瞬间状态/入口」，
/// 允许自然字体缩放与弹性折行，严格保证 320dp / 360dp / 600dp 及大字体下零溢出。
class DeskCalendarMemoCard extends StatelessWidget {
  const DeskCalendarMemoCard({
    super.key,
    required this.theme,
    required this.coupleLabel,
    required this.coupleSignature,
    required this.togetherDays,
    required this.nextMilestoneSummary,
    required this.capsule,
    required this.capsuleDismissed,
    required this.motionCount,
    required this.albumCount,
    this.compactHeight = false,
    required this.onCoupleProfileTap,
    required this.onOpenMotionMoments,
    required this.onCapsuleQuickTap,
  });

  final AdaptivePhotoTheme theme;
  final String coupleLabel;
  final String coupleSignature;
  final int? togetherDays;
  final String? nextMilestoneSummary;
  final MemoriesCapsulePayload? capsule;
  final bool capsuleDismissed;
  final int motionCount;
  final int albumCount;
  final bool compactHeight;
  final VoidCallback onCoupleProfileTap;
  final VoidCallback onOpenMotionMoments;
  final VoidCallback onCapsuleQuickTap;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final String todayStr =
        '${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';
    final pack = theme.pack;

    return Container(
      key: const Key('desk_calendar_memo_card'),
      constraints: BoxConstraints(minHeight: compactHeight ? 72 : 112),
      padding: EdgeInsets.fromLTRB(
        10,
        compactHeight ? 3 : 7,
        10,
        compactHeight ? 3 : 8,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: theme.paperFrameBg,
        border: Border.all(
          color: pack.tagStyle == GalleryTagStyle.herbBookmark
              ? pack.accent.withValues(alpha: 0.30)
              : theme.cardBorderColor,
          width: 0.85,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: theme.subtleShadowColor,
            blurRadius: 14,
            offset: const Offset(1, 5),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (!compactHeight) ...<Widget>[
            // 顶部台历活页装订双孔与今日日期眉标
            Row(
              children: <Widget>[
                _CalendarBinderRing(theme: theme),
                const SizedBox(width: 5),
                _CalendarBinderRing(theme: theme),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    '台历便签 · $todayStr',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 10,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Container(
              height: 0.7,
              color: theme.dividerColor,
            ),
            const SizedBox(height: 5),
          ],

          // 核心：相伴天数（点击可编辑纪念日，响应无障碍缩放且由 FittedBox 保不溢出）
          SpringPressable(
            onTap: onCoupleProfileTap,
            borderRadius: 8,
            rippleColor: theme.accent,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                if (compactHeight) ...<Widget>[
                  _CalendarBinderRing(theme: theme),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: togetherDays != null
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: <Widget>[
                                Text(
                                  '相伴 ',
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textSecondary,
                                    fontSize: 11,
                                  ),
                                ),
                                Text(
                                  '$togetherDays',
                                  style: ThemeTypography.numeralStyle(
                                    color: theme.textPrimary,
                                    fontSize: compactHeight ? 15 : 20,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                Text(
                                  ' 天',
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textSecondary,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            )
                          : Text(
                              '点此记录纪念日',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.sectionHeadingStyle(
                                color: theme.textPrimary,
                                fontSize: 13.5,
                              ),
                            ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.edit_outlined,
                  size: 11,
                  color: theme.textSecondary.withValues(alpha: 0.75),
                ),
                if (compactHeight) ...<Widget>[
                  const SizedBox(width: 4),
                  Text(
                    todayStr,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 9.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(height: compactHeight ? 2 : 5),

          // 次级便签条 1：往年今日胶囊快览或下一个里程碑
          if (capsule != null)
            _DeskMemoChipRow(
              icon: Icons.auto_awesome_rounded,
              label: capsuleDismissed
                  ? '${capsule!.badgeLabel}（已收起）'
                  : '${capsule!.badgeLabel} · ${capsule!.title}',
              theme: theme,
              accentHighlight: true,
              compactHeight: compactHeight,
              onTap: onCapsuleQuickTap,
            )
          else
            _DeskMemoChipRow(
              icon: Icons.event_note_outlined,
              label: nextMilestoneSummary ?? coupleSignature,
              theme: theme,
              compactHeight: compactHeight,
              onTap: onCoupleProfileTap,
            ),

          SizedBox(height: compactHeight ? 1 : 4),

          // 次级便签条 2：动态瞬间提示或桌面陈列计数
          if (motionCount > 0)
            _DeskMemoChipRow(
              icon: Icons.motion_photos_on_rounded,
              label: '动态瞬间 · $motionCount 帧',
              theme: theme,
              accentHighlight: true,
              compactHeight: compactHeight,
              onTap: onOpenMotionMoments,
            )
          else
            _DeskMemoChipRow(
              icon: Icons.collections_bookmark_outlined,
              label: '桌面陈列 · $albumCount 册影集',
              theme: theme,
              compactHeight: compactHeight,
            ),
        ],
      ),
    );
  }
}

class _CalendarBinderRing extends StatelessWidget {
  const _CalendarBinderRing({required this.theme});

  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: theme.surfaceSecondary,
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.55),
          width: 1.0,
        ),
      ),
    );
  }
}

class _DeskMemoChipRow extends StatelessWidget {
  const _DeskMemoChipRow({
    required this.icon,
    required this.label,
    required this.theme,
    this.accentHighlight = false,
    this.compactHeight = false,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final AdaptivePhotoTheme theme;
  final bool accentHighlight;
  final bool compactHeight;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final content = Container(
      padding: EdgeInsets.symmetric(
        horizontal: 7,
        vertical: compactHeight ? 1.5 : 4,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: accentHighlight
            ? theme.accent.withValues(alpha: theme.isLight ? 0.10 : 0.18)
            : theme.surfaceSecondary.withValues(alpha: 0.55),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            icon,
            size: 12,
            color: accentHighlight ? theme.accent : theme.textSecondary,
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: accentHighlight ? theme.textPrimary : theme.textSecondary,
                fontSize: compactHeight ? 10 : 11,
                fontWeight: accentHighlight ? FontWeight.w500 : FontWeight.w400,
              ).copyWith(height: compactHeight ? 1.15 : null),
            ),
          ),
          if (onTap != null)
            Icon(
              Icons.chevron_right_rounded,
              size: 13,
              color: theme.textSecondary,
            ),
        ],
      ),
    );

    if (onTap == null) return content;
    return SpringPressable(
      onTap: onTap,
      borderRadius: 8,
      rippleColor: theme.accent,
      child: content,
    );
  }
}

/// 桌面下方「全部桌面相册抽屉」拉手标题栏。
class _DeskDrawerSectionHeader extends StatelessWidget {
  const _DeskDrawerSectionHeader({
    required this.theme,
    required this.drawerCount,
    required this.totalCount,
    this.compactHeight = false,
  });

  final AdaptivePhotoTheme theme;
  final int drawerCount;
  final int totalCount;
  final bool compactHeight;

  @override
  Widget build(BuildContext context) {
    final String countText = drawerCount == 0
        ? '共 $totalCount 册'
        : '其余 $drawerCount · 共 $totalCount 册';
    return Row(
      children: <Widget>[
        Container(
          width: 18,
          height: 2.5,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: theme.accent.withValues(alpha: 0.45),
          ),
        ),
        Expanded(
          child: Text(
            '全部桌面相册抽屉',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: compactHeight ? 12.5 : 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 136),
          child: Text(
            countText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 11.5,
            ),
          ),
        ),
      ],
    );
  }
}
