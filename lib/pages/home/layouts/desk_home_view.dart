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
import '../../../widgets/framed_photo_shell.dart';
import '../../../widgets/spring_pressable.dart';
import '../home_album_cards.dart';

/// 分支 E（`ui-v7-desk`）：阳光桌面 · 相框陈列台。
///
/// 随五套 [GalleryThemePack] 呈现专属的静态自然漫射光影（`RepaintBoundary` 隔离，0fps 零 Ticker）：
/// - `warmPaper`：午后温暖斜射百叶柔窗光
/// - `seaSalt`：清朗海边柔白斜晨光
/// - `teaHerb`：林间茶室斑驳柔和叶影光
/// - `eveningCinema`：深夜桌角暖钨丝台灯柔和光晕
/// - `porcelain`：美术馆顶部天窗极净漫射高光
/// 严守零激光射线、零硬边网格与零荧光炫光。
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

    switch (themeId) {
      case GalleryThemeId.warmPaper:
        _paintWarmAfternoonBlinds(canvas, size);
      case GalleryThemeId.seaSalt:
        _paintSeaMorningSunlight(canvas, size);
      case GalleryThemeId.teaHerb:
        _paintTeaDappledFoliage(canvas, size);
      case GalleryThemeId.eveningCinema:
        _paintEveningTungstenLamp(canvas, size);
      case GalleryThemeId.porcelain:
        _paintPorcelainSkylight(canvas, size);
    }
  }

  /// 1. 午后暖纸：午后温暖斜射百叶柔窗光（三道宽窄错落、大半径羽化柔光带）。
  void _paintWarmAfternoonBlinds(Canvas canvas, Size size) {
    const Color warmCream = Color(0xFFFFF7E8);
    const Color warmHoney = Color(0xFFF9EBD2);
    final double factor = isLight ? 1.0 : 0.48;

    void drawSoftSlat({
      required double cx,
      required double cy,
      required double widthFactor,
      required double heightFactor,
      required double alpha,
      required Color tint,
    }) {
      canvas.save();
      canvas.translate(size.width * cx, size.height * cy);
      canvas.rotate(0.47);
      final Rect rect = Rect.fromCenter(
        center: Offset.zero,
        width: size.width * widthFactor,
        height: size.height * heightFactor,
      );
      final Paint paint = Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.22, -0.18),
          radius: 0.86,
          colors: <Color>[
            tint.withValues(alpha: alpha * factor),
            tint.withValues(alpha: alpha * 0.44 * factor),
            tint.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.54, 1.0],
        ).createShader(rect);
      canvas.drawOval(rect, paint);
      canvas.restore();
    }

    drawSoftSlat(
      cx: 0.14,
      cy: 0.11,
      widthFactor: 0.96,
      heightFactor: 0.30,
      alpha: 0.17,
      tint: warmCream,
    );
    drawSoftSlat(
      cx: 0.25,
      cy: 0.24,
      widthFactor: 0.84,
      heightFactor: 0.20,
      alpha: 0.125,
      tint: warmHoney,
    );
    drawSoftSlat(
      cx: 0.36,
      cy: 0.37,
      widthFactor: 0.68,
      heightFactor: 0.15,
      alpha: 0.085,
      tint: warmCream,
    );
  }

  /// 2. 海盐晴空：清朗海边柔白斜晨光（高透洁净斜光带 + 极轻晴雾散射）。
  void _paintSeaMorningSunlight(Canvas canvas, Size size) {
    const Color crispWhite = Color(0xFFFFFFFF);
    const Color seaMistGlow = Color(0xFFF0F8FC);
    final double factor = isLight ? 1.0 : 0.45;

    canvas.save();
    canvas.translate(size.width * 0.10, size.height * 0.12);
    canvas.rotate(0.58);
    final Rect mainRect = Rect.fromCenter(
      center: Offset.zero,
      width: size.width * 1.05,
      height: size.height * 0.38,
    );
    canvas.drawOval(
      mainRect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.30, -0.20),
          radius: 0.88,
          colors: <Color>[
            crispWhite.withValues(alpha: 0.22 * factor),
            seaMistGlow.withValues(alpha: 0.10 * factor),
            crispWhite.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.52, 1.0],
        ).createShader(mainRect),
    );
    canvas.restore();

    canvas.save();
    canvas.translate(size.width * 0.32, size.height * 0.27);
    canvas.rotate(0.58);
    final Rect mistRect = Rect.fromCenter(
      center: Offset.zero,
      width: size.width * 0.72,
      height: size.height * 0.22,
    );
    canvas.drawOval(
      mistRect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.15, -0.10),
          radius: 0.84,
          colors: <Color>[
            crispWhite.withValues(alpha: 0.13 * factor),
            accent.withValues(alpha: 0.025 * factor),
            crispWhite.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.50, 1.0],
        ).createShader(mistRect),
    );
    canvas.restore();
  }

  /// 3. 山野茶笺：林间茶室斑驳柔和叶影光（柔焦日光斑 + 轻盈林荫隙影）。
  void _paintTeaDappledFoliage(Canvas canvas, Size size) {
    const Color teaSun = Color(0xFFFCFDF6);
    const Color leafShade = Color(0xFF536954);
    final double factor = isLight ? 1.0 : 0.45;

    // 左上整体自然采光柔底
    final Rect ambientRect = Rect.fromCircle(
      center: Offset(size.width * 0.16, size.height * 0.14),
      radius: size.width * 0.68,
    );
    canvas.drawOval(
      ambientRect,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            teaSun.withValues(alpha: 0.15 * factor),
            teaSun.withValues(alpha: 0.05 * factor),
            teaSun.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.55, 1.0],
        ).createShader(ambientRect),
    );

    // 错落分布的柔和斑驳叶隙光点（全部大羽化径向渐变，绝无硬圆斑）
    final List<({double x, double y, double rx, double ry, double angle, double a})>
        dapples = <({double x, double y, double rx, double ry, double angle, double a})>[
      (x: 0.12, y: 0.09, rx: 0.22, ry: 0.11, angle: 0.42, a: 0.14),
      (x: 0.30, y: 0.16, rx: 0.18, ry: 0.09, angle: 0.36, a: 0.11),
      (x: 0.18, y: 0.26, rx: 0.24, ry: 0.10, angle: 0.50, a: 0.10),
      (x: 0.44, y: 0.24, rx: 0.16, ry: 0.08, angle: 0.32, a: 0.08),
      (x: 0.28, y: 0.38, rx: 0.19, ry: 0.085, angle: 0.46, a: 0.075),
    ];

    for (final d in dapples) {
      canvas.save();
      canvas.translate(size.width * d.x, size.height * d.y);
      canvas.rotate(d.angle);
      final Rect spotRect = Rect.fromCenter(
        center: Offset.zero,
        width: size.width * d.rx * 2,
        height: size.width * d.ry * 2,
      );
      canvas.drawOval(
        spotRect,
        Paint()
          ..shader = RadialGradient(
            colors: <Color>[
              teaSun.withValues(alpha: d.a * factor),
              teaSun.withValues(alpha: d.a * 0.35 * factor),
              teaSun.withValues(alpha: 0.0),
            ],
            stops: const <double>[0.0, 0.58, 1.0],
          ).createShader(spotRect),
      );
      canvas.restore();
    }

    // 极克制的两缕浅叶影（给斑驳感增加层次，存在感极轻）
    canvas.save();
    canvas.translate(size.width * 0.05, size.height * 0.20);
    canvas.rotate(0.55);
    final Rect shadeRect = Rect.fromCenter(
      center: Offset.zero,
      width: size.width * 0.46,
      height: size.width * 0.14,
    );
    canvas.drawOval(
      shadeRect,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            leafShade.withValues(alpha: 0.032 * factor),
            leafShade.withValues(alpha: 0.0),
          ],
        ).createShader(shadeRect),
    );
    canvas.restore();
  }

  /// 4. 晚风映室：深夜桌角暖钨丝台灯柔和光晕（温柔倾洒的台灯暖光池，零科技感）。
  void _paintEveningTungstenLamp(Canvas canvas, Size size) {
    const Color tungstenCore = Color(0xFFEBD0A4);
    final Color tungstenWarm = Color.lerp(secondaryAccent, accent, 0.55)!;

    // 台灯灯罩在左上桌角形成的柔和主光晕
    final Offset lampOrigin = Offset(size.width * 0.18, size.height * 0.08);
    final Rect haloRect = Rect.fromCenter(
      center: lampOrigin,
      width: size.width * 0.92,
      height: size.height * 0.54,
    );
    canvas.drawOval(
      haloRect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.24, -0.36),
          radius: 0.92,
          colors: <Color>[
            tungstenCore.withValues(alpha: 0.135),
            tungstenWarm.withValues(alpha: 0.068),
            tungstenWarm.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.48, 1.0],
        ).createShader(haloRect),
    );

    // 暖钨丝向桌中主相框轻落的第二层柔漫射光池
    canvas.save();
    canvas.translate(size.width * 0.34, size.height * 0.28);
    canvas.rotate(0.28);
    final Rect spillRect = Rect.fromCenter(
      center: Offset.zero,
      width: size.width * 0.86,
      height: size.height * 0.36,
    );
    canvas.drawOval(
      spillRect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.12, -0.20),
          radius: 0.85,
          colors: <Color>[
            tungstenCore.withValues(alpha: 0.065),
            tungstenWarm.withValues(alpha: 0.024),
            tungstenWarm.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.55, 1.0],
        ).createShader(spillRect),
    );
    canvas.restore();
  }

  /// 5. 釉白画集：美术馆顶部天窗极净漫射高光（极克制顶部中央漫射冷白光）。
  void _paintPorcelainSkylight(Canvas canvas, Size size) {
    const Color galleryWhite = Color(0xFFFFFFFF);
    final double factor = isLight ? 1.0 : 0.42;

    final Rect skylightRect = Rect.fromCenter(
      center: Offset(size.width * 0.50, size.height * 0.06),
      width: size.width * 1.16,
      height: size.height * 0.42,
    );
    canvas.drawOval(
      skylightRect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(0.0, -0.45),
          radius: 0.92,
          colors: <Color>[
            galleryWhite.withValues(alpha: 0.20 * factor),
            galleryWhite.withValues(alpha: 0.075 * factor),
            galleryWhite.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.50, 1.0],
        ).createShader(skylightRect),
    );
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
                customBody: constrainStage(
                  DeskEmptyGalleryStage(
                    category: widget.category,
                    theme: theme,
                    screenWidth: screenWidth,
                    hPad: hPad,
                    compactHeight: isCompactHeight,
                    safeBottom: widget.safeBottom,
                    coupleLabel: widget.coupleLabel,
                    coupleSignature: widget.coupleSignature,
                    togetherDays: widget.togetherDays,
                    nextMilestoneSummary: widget.nextMilestoneSummary,
                    capsule: widget.capsule,
                    capsuleDismissed: widget.capsuleDismissed,
                    motionCount: widget.motionEntries.length,
                    onCreateAlbum: widget.onCreateAlbum,
                    onCoupleProfileTap: widget.onCoupleProfileTap,
                    onOpenMotionMoments: widget.onOpenMotionMoments,
                    onCapsuleQuickTap: widget.onCapsuleQuickTap,
                  ),
                ),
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
/// 为 [HomeFeaturedAlbumCard] 赋予随 5 套主题调和的桌立落影、立体材质底座托槽 [DeskFramePlinthBase] 与切册过渡动效。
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
    final pack = pageTheme.pack;
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Duration switchDuration = Duration(
      milliseconds: reduceMotion ? 120 : 280,
    );

    final List<BoxShadow> stageShadows =
        isPorcelain || pack.shadowStrength <= 0.01
            ? const <BoxShadow>[]
            : <BoxShadow>[
                // 左上自然窗光投向右下方的克制桌立着地影（配合 FramedPhotoShell 内部单层柔影，杜绝 3 层糊影）
                BoxShadow(
                  color: pageTheme.isLight
                      ? const Color(0x1E221B15)
                          .withValues(alpha: 0.14 * pack.shadowStrength)
                      : Colors.black
                          .withValues(alpha: 0.34 * pack.shadowStrength),
                  blurRadius: 18,
                  spreadRadius: -3,
                  offset: const Offset(6, 12),
                ),
              ];

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compactHeight ? 38 : 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          RepaintBoundary(
            child: AnimatedContainer(
              key: const Key('desk_main_frame_stage'),
              duration: pack.switchDuration,
              curve: pack.switchCurve,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(
                  isPorcelain ? pack.cardRadius : pack.cardRadius + 1,
                ),
                boxShadow: stageShadows,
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
          // 随五套主题切换材质的立体相框托座 / 桌沿落影
          DeskFramePlinthBase(
            theme: pageTheme,
            compact: compactHeight,
            captionLabel: (!compactHeight && deckTotal >= 2)
                ? '桌立 ${(deckIndex + 1).toString().padLeft(2, '0')} / ${deckTotal.toString().padLeft(2, '0')}'
                : null,
          ),
        ],
      ),
    );
  }
}

/// 中央桌立主相框底部的「实体材质托座 / 桌沿落影」（有图态与 0 本空态共用）：
/// - `warmPaper`：温润浅木座（橡木暖渐变 + 顶沿受光高光 + 相框插槽微凹线）
/// - `seaSalt`：净白烤漆座（清透釉白烤漆 + 淡海盐描边）
/// - `teaHerb`：茶褐细木条（宋式案几深茶褐木条 + 竹青顶线）
/// - `eveningCinema`：暗胡桃铜边座（深胡桃木 + 顶部拉丝暖黄铜细嵌条）
/// - `porcelain`：`2px` 建筑石墨细座且彻底零糊影
class DeskFramePlinthBase extends StatelessWidget {
  const DeskFramePlinthBase({
    super.key,
    required this.theme,
    this.compact = false,
    this.captionLabel,
  });

  final AdaptivePhotoTheme theme;
  final bool compact;
  final String? captionLabel;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final double barHeight = isPorcelain ? 2.0 : (compact ? 5.0 : 9.0);
    final double hInset = compact ? 18.0 : 22.0;

    Widget plinthBar;
    if (isPorcelain) {
      // 釉白画集：2px 建筑石墨细座，彻底零糊影，两端附 4px 建筑标尺短立脚
      plinthBar = Padding(
        padding: EdgeInsets.symmetric(horizontal: hInset),
        child: Row(
          children: <Widget>[
            Container(width: 1.0, height: 5.0, color: pack.textPrimary),
            Expanded(
              child: Container(
                height: 2.0,
                color: pack.textPrimary.withValues(alpha: 0.88),
              ),
            ),
            Container(width: 1.0, height: 5.0, color: pack.textPrimary),
          ],
        ),
      );
    } else {
      final (Color topColor, Color bottomColor, Color topRim, Color borderColor,
          double radius) = switch (pack.id) {
        GalleryThemeId.warmPaper => (
            const Color(0xFFE4D3BC),
            const Color(0xFFCBB293),
            const Color(0xCCFFFBF4),
            const Color(0x458A6E4E),
            5.0,
          ),
        GalleryThemeId.seaSalt => (
            const Color(0xFFFAFDFE),
            const Color(0xFFE3EDF2),
            const Color(0xEEFFFFFF),
            pack.accent.withValues(alpha: 0.28),
            6.0,
          ),
        GalleryThemeId.teaHerb => (
            const Color(0xFF8C765E),
            const Color(0xFF6E5A46),
            pack.accent.withValues(alpha: 0.36),
            const Color(0x554E3E2E),
            3.0,
          ),
        GalleryThemeId.eveningCinema => (
            const Color(0xFF312922),
            const Color(0xFF1A1612),
            pack.accent.withValues(alpha: 0.78),
            pack.accent.withValues(alpha: 0.38),
            2.5,
          ),
        GalleryThemeId.porcelain => (
            pack.textPrimary,
            pack.textPrimary,
            pack.textPrimary,
            pack.textPrimary,
            0.0,
          ),
      };

      plinthBar = Padding(
        padding: EdgeInsets.symmetric(horizontal: hInset),
        child: AnimatedContainer(
          duration: pack.switchDuration,
          curve: pack.switchCurve,
          height: barHeight,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(radius * 0.45),
              bottom: Radius.circular(radius),
            ),
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[topColor, bottomColor],
            ),
            border: Border.all(color: borderColor, width: 0.7),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: theme.isLight
                    ? const Color(0x22231B13)
                        .withValues(alpha: 0.16 * pack.shadowStrength)
                    : Colors.black.withValues(alpha: 0.42),
                blurRadius: compact ? 6 : 10,
                spreadRadius: -1,
                offset: Offset(2, compact ? 3 : 5),
              ),
            ],
          ),
          child: Stack(
            children: <Widget>[
              // 托座顶沿受光高光 / 暗房拉丝黄铜细嵌条
              Positioned(
                left: 6,
                right: 6,
                top: 0.6,
                child: Container(
                  height: pack.id == GalleryThemeId.eveningCinema ? 1.1 : 0.9,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(99),
                    color: topRim,
                  ),
                ),
              ),
              // 中央实体相框卡槽细凹痕
              Positioned(
                left: 22,
                right: 22,
                top: 0,
                child: Container(
                  height: 1.5,
                  color: Colors.black.withValues(
                    alpha: theme.isLight ? 0.10 : 0.36,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      key: const Key('desk_frame_plinth_base'),
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(height: isPorcelain ? 3.0 : 1.5),
        plinthBar,
        if (captionLabel != null) ...<Widget>[
          const SizedBox(height: 5),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Container(
                    height: isPorcelain ? 0.8 : 1.0,
                    decoration: isPorcelain
                        ? BoxDecoration(
                            color: pack.cardBorder.withValues(alpha: 0.45),
                          )
                        : BoxDecoration(
                            gradient: LinearGradient(
                              colors: <Color>[
                                Colors.transparent,
                                theme.cardBorderColor.withValues(alpha: 0.7),
                                Colors.transparent,
                              ],
                            ),
                          ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  captionLabel!,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary.withValues(alpha: 0.88),
                    fontSize: 10.5,
                    letterSpacing: 0.8,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Container(
                    height: isPorcelain ? 0.8 : 1.0,
                    decoration: isPorcelain
                        ? BoxDecoration(
                            color: pack.cardBorder.withValues(alpha: 0.45),
                          )
                        : BoxDecoration(
                            gradient: LinearGradient(
                              colors: <Color>[
                                Colors.transparent,
                                theme.cardBorderColor.withValues(alpha: 0.7),
                                Colors.transparent,
                              ],
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// 分支 E 专属「0 本相册 / 空分类阳光桌面空态」：
/// 彻底告别孤立的通用占位卡，呈现完整温馨的桌面陈列场景——
/// - 上半区：中央立着一幅带立体材质托座 [DeskFramePlinthBase] 的空装裱桌立主相框，
///   深度随五套 [GalleryThemePack] 变形（拍立得压痕 / 四角插角邮戳 / 宋式双线折角 / 35mm 齿孔 / 3px 建筑展签）；
/// - 下半区：左侧一叠待装入的实体空白相纸叠（轻触可建册）+ 右侧亮起今日日期与相伴天数的真实活页双孔台历便签卡；
/// - 完整保留原有文案与按钮锚点，在 `320×568 @1.5x` / `360×680 @1.3x` / `390×844` / `600×960` 零溢出零遮挡。
class DeskEmptyGalleryStage extends StatelessWidget {
  const DeskEmptyGalleryStage({
    super.key,
    required this.category,
    required this.theme,
    required this.screenWidth,
    required this.hPad,
    required this.compactHeight,
    required this.safeBottom,
    required this.coupleLabel,
    required this.coupleSignature,
    required this.togetherDays,
    required this.nextMilestoneSummary,
    required this.capsule,
    required this.capsuleDismissed,
    required this.motionCount,
    required this.onCreateAlbum,
    required this.onCoupleProfileTap,
    required this.onOpenMotionMoments,
    required this.onCapsuleQuickTap,
  });

  final String category;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double hPad;
  final bool compactHeight;
  final double safeBottom;
  final String coupleLabel;
  final String coupleSignature;
  final int? togetherDays;
  final String? nextMilestoneSummary;
  final MemoriesCapsulePayload? capsule;
  final bool capsuleDismissed;
  final int motionCount;
  final VoidCallback onCreateAlbum;
  final VoidCallback onCoupleProfileTap;
  final VoidCallback onOpenMotionMoments;
  final VoidCallback onCapsuleQuickTap;

  @override
  Widget build(BuildContext context) {
    final bool ultraNarrow = screenWidth <= 340;
    final double deckWidth = screenWidth >= 520
        ? 146.0
        : (ultraNarrow ? 104.0 : 120.0);
    final double deckHeight = compactHeight ? 76.0 : 112.0;
    final double gap = ultraNarrow ? 10.0 : 14.0;
    final double topGap = compactHeight ? 2.0 : 8.0;
    final double sectionGap = compactHeight ? 10.0 : 14.0;

    return Padding(
      key: const Key('desk_empty_gallery_stage'),
      padding: EdgeInsets.fromLTRB(hPad, topGap, hPad, safeBottom + 104),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 1. 中央空装裱桌立主相框 + 立体材质底座托槽
          _DeskEmptyMainFrame(
            category: category,
            theme: theme,
            compactHeight: compactHeight,
            onCreateAlbum: onCreateAlbum,
          ),
          SizedBox(height: sectionGap),
          // 2. 下半区温馨桌面双小物：左待装入实体空白相纸叠 + 右真实活页双孔台历便签卡
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _DeskEmptyPrintStack(
                theme: theme,
                width: deckWidth,
                height: deckHeight,
                onTap: onCreateAlbum,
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
                  albumCount: 0,
                  compactHeight: compactHeight,
                  onCoupleProfileTap: onCoupleProfileTap,
                  onOpenMotionMoments: onOpenMotionMoments,
                  onCapsuleQuickTap: onCapsuleQuickTap,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DeskEmptyMainFrame extends StatelessWidget {
  const _DeskEmptyMainFrame({
    required this.category,
    required this.theme,
    required this.compactHeight,
    required this.onCreateAlbum,
  });

  final String category;
  final AdaptivePhotoTheme theme;
  final bool compactHeight;
  final VoidCallback onCreateAlbum;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final double ctaRadius = pack.controlPillRadius;
    final String heading =
        category == '全部' ? '私人画廊还是空的' : '「$category」里还没有相册';
    final String subtitle = category == '全部'
        ? '在阳光桌面上摆出第一本影集，装裱属于你们的合照'
        : '新建一本「$category」专属影集，收进此刻的光影与故事';
    final String ctaLabel =
        category == '全部' ? '创建第一本相册' : '创建「$category」相册';

    final List<BoxShadow> stageShadows =
        isPorcelain || pack.shadowStrength <= 0.01
            ? const <BoxShadow>[]
            : <BoxShadow>[
                BoxShadow(
                  color: theme.isLight
                      ? const Color(0x1E221B15)
                          .withValues(alpha: 0.13 * pack.shadowStrength)
                      : Colors.black
                          .withValues(alpha: 0.34 * pack.shadowStrength),
                  blurRadius: 16,
                  spreadRadius: -3,
                  offset: const Offset(5, 10),
                ),
              ];

    final Widget frameFooter = Padding(
      padding: EdgeInsets.fromLTRB(
        compactHeight ? 12 : 16,
        compactHeight ? 6 : 10,
        compactHeight ? 12 : 16,
        compactHeight ? 8 : 13,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            heading,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: compactHeight ? 14.5 : 16.0,
              fontWeight: FontWeight.w500,
            ),
          ),
          SizedBox(height: compactHeight ? 2.5 : 4.0),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: compactHeight ? 11.0 : 12.0,
              height: 1.35,
            ),
          ),
          SizedBox(height: compactHeight ? 8 : 12),
          SpringPressable(
            onTap: onCreateAlbum,
            borderRadius: ctaRadius,
            rippleColor: theme.accent,
            child: AnimatedContainer(
              duration: pack.switchDuration,
              curve: pack.switchCurve,
              padding: EdgeInsets.symmetric(
                horizontal: compactHeight ? 16 : 20,
                vertical: compactHeight ? 7.5 : 9.5,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(ctaRadius),
                color: theme.controlActiveBg,
              ),
              child: Text(
                ctaLabel,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  color: theme.controlActiveFg,
                  fontSize: compactHeight ? 12.5 : 13.0,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        RepaintBoundary(
          child: AnimatedContainer(
            key: const Key('desk_empty_frame_stage'),
            duration: pack.switchDuration,
            curve: pack.switchCurve,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(
                isPorcelain ? pack.cardRadius : pack.cardRadius + 1,
              ),
              boxShadow: stageShadows,
            ),
            child: FramedPhotoShell(
              theme: theme,
              compact: compactHeight,
              borderRadius: pack.cardRadius,
              photoRadius: pack.photoRadius,
              frameIndexLabel: '00',
              footer: frameFooter,
              child: _DeskEmptyApertureWindow(
                theme: theme,
                compact: compactHeight,
              ),
            ),
          ),
        ),
        DeskFramePlinthBase(
          theme: theme,
          compact: compactHeight,
          captionLabel: compactHeight ? null : '桌面展位 · 待放入首册',
        ),
      ],
    );
  }
}

/// 空桌立主相框内部的优雅虚线取景画窗（静态 RepaintBoundary CustomPaint，0fps）。
class _DeskEmptyApertureWindow extends StatelessWidget {
  const _DeskEmptyApertureWindow({
    required this.theme,
    required this.compact,
  });

  final AdaptivePhotoTheme theme;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final double height = compact ? 54.0 : 94.0;
    final double iconBoxSize = compact ? 30.0 : 40.0;
    final double iconRadius = pack.usesHardEditorialOutline
        ? 2.0
        : (pack.dockRadius >= 24 ? 99.0 : 7.0);

    final Color apertureBg = switch (pack.id) {
      GalleryThemeId.warmPaper => pack.canvasBase.withValues(alpha: 0.42),
      GalleryThemeId.seaSalt => pack.canvasBase.withValues(alpha: 0.46),
      GalleryThemeId.teaHerb => pack.canvasBase.withValues(alpha: 0.48),
      GalleryThemeId.eveningCinema => const Color(0xFF191613),
      GalleryThemeId.porcelain => pack.canvasBase.withValues(alpha: 0.52),
    };

    return SizedBox(
      height: height,
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: apertureBg,
          borderRadius: BorderRadius.circular(pack.photoRadius),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _DeskDashedAperturePainter(
                      color: pack.usesHardEditorialOutline
                          ? pack.textPrimary.withValues(alpha: 0.34)
                          : pack.accent.withValues(
                              alpha: theme.isLight ? 0.44 : 0.50,
                            ),
                      radius: pack.photoRadius,
                      frameStyle: pack.frameStyle,
                    ),
                  ),
                ),
              ),
            ),
            Container(
              width: iconBoxSize,
              height: iconBoxSize,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(iconRadius),
                color: theme.accent.withValues(
                  alpha: theme.isLight ? 0.11 : 0.18,
                ),
                border: pack.usesHardEditorialOutline
                    ? Border.all(
                        color: pack.cardBorder.withValues(alpha: 0.65),
                        width: 0.85,
                      )
                    : null,
              ),
              child: Icon(
                pack.frameStyle == GalleryFrameStyle.cinema35mm
                    ? Icons.local_movies_outlined
                    : Icons.photo_album_outlined,
                size: compact ? 16 : 20,
                color: theme.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeskDashedAperturePainter extends CustomPainter {
  const _DeskDashedAperturePainter({
    required this.color,
    required this.radius,
    required this.frameStyle,
  });

  final Color color;
  final double radius;
  final GalleryFrameStyle frameStyle;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Rect rect = Rect.fromLTWH(7, 7, size.width - 14, size.height - 14);
    if (rect.width <= 8 || rect.height <= 8) return;

    final double safeRadius =
        (radius - 3.0).clamp(1.5, math.min(rect.width, rect.height) * 0.25);
    final Path outline = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(safeRadius)));

    final Paint dashPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.95;

    final double dashLen =
        frameStyle == GalleryFrameStyle.galleryRecessedMat ? 4.5 : 5.5;
    final double gapLen = 4.0;

    for (final metric in outline.computeMetrics()) {
      double dist = 0.0;
      while (dist < metric.length) {
        final double next = math.min(dist + dashLen, metric.length);
        canvas.drawPath(metric.extractPath(dist, next), dashPaint);
        dist = next + gapLen;
      }
    }

    // 胶片 / 展墙主题四角极轻取景短准线
    if (frameStyle == GalleryFrameStyle.cinema35mm ||
        frameStyle == GalleryFrameStyle.galleryRecessedMat) {
      final Paint tickPaint = Paint()
        ..color = color.withValues(alpha: (color.a * 1.15).clamp(0.0, 1.0))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.05;
      const double arm = 6.0;
      const double m = 3.5;
      // 左上
      canvas.drawLine(Offset(m, m + arm), const Offset(m, m), tickPaint);
      canvas.drawLine(const Offset(m, m), Offset(m + arm, m), tickPaint);
      // 右上
      canvas.drawLine(
        Offset(size.width - m - arm, m),
        Offset(size.width - m, m),
        tickPaint,
      );
      canvas.drawLine(
        Offset(size.width - m, m),
        Offset(size.width - m, m + arm),
        tickPaint,
      );
      // 左下
      canvas.drawLine(
        Offset(m, size.height - m - arm),
        Offset(m, size.height - m),
        tickPaint,
      );
      canvas.drawLine(
        Offset(m, size.height - m),
        Offset(m + arm, size.height - m),
        tickPaint,
      );
      // 右下
      canvas.drawLine(
        Offset(size.width - m - arm, size.height - m),
        Offset(size.width - m, size.height - m),
        tickPaint,
      );
      canvas.drawLine(
        Offset(size.width - m, size.height - m - arm),
        Offset(size.width - m, size.height - m),
        tickPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DeskDashedAperturePainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.radius != radius ||
        oldDelegate.frameStyle != frameStyle;
  }
}

/// 空态左下角：一叠 3 层错落叠放的「待装入空白实体相纸叠」，
/// 圆角、描边、阴影与装帧元素同步跟随 5 套 [GalleryThemePack]，轻触即可新建第一本相册。
class _DeskEmptyPrintStack extends StatelessWidget {
  const _DeskEmptyPrintStack({
    required this.theme,
    required this.width,
    required this.height,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final double width;
  final double height;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final double cardW = (width - 14.0).clamp(76.0, 128.0);
    final double cardH = height - 10.0;
    final bool isPorcelain = pack.usesHardEditorialOutline;

    return RepaintBoundary(
      child: Semantics(
        key: const Key('desk_empty_print_stack'),
        button: true,
        label: '待装入的空白相纸叠，轻触新建相册',
        child: SpringPressable(
          onTap: onTap,
          borderRadius: pack.cardRadius,
          pressedScale: 0.97,
          rippleColor: theme.accent,
          child: SizedBox(
            width: width,
            height: height,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                // 底层空白相纸
                Positioned(
                  left: 11,
                  top: 2,
                  width: cardW,
                  height: cardH,
                  child: Transform.rotate(
                    angle: isPorcelain ? 0.028 : 0.068,
                    child: _DeskBlankPadSlab(theme: theme, depthLevel: 2),
                  ),
                ),
                // 中层空白相纸
                Positioned(
                  left: 6,
                  top: 4,
                  width: cardW,
                  height: cardH,
                  child: Transform.rotate(
                    angle: isPorcelain ? -0.022 : -0.052,
                    child: _DeskBlankPadSlab(theme: theme, depthLevel: 1),
                  ),
                ),
                // 顶层待装入实体相纸
                Positioned(
                  left: 2,
                  top: 7,
                  width: cardW,
                  height: cardH,
                  child: _DeskPrintPaperSlab(
                    theme: theme,
                    badgeText: '待装入',
                    coverPath: null,
                    isAnimatedCover: false,
                    screenWidth: width,
                    dpr: 1.0,
                    showBadge: true,
                    emptyPlaceholderIcon: Icons.add_photo_alternate_outlined,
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
    final double deckHeight = compactHeight ? 76.0 : 112.0;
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
  const _DeskBlankPadSlab({
    required this.theme,
    this.depthLevel = 1,
  });

  final AdaptivePhotoTheme theme;
  final int depthLevel;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final Color borderColor = switch (pack.frameStyle) {
      GalleryFrameStyle.specimenDoubleLine =>
        pack.accent.withValues(alpha: 0.44),
      GalleryFrameStyle.cinema35mm => pack.accent.withValues(alpha: 0.30),
      GalleryFrameStyle.galleryRecessedMat => pack.cardBorder,
      GalleryFrameStyle.postcardTape => pack.accent.withValues(alpha: 0.26),
      GalleryFrameStyle.classicPaperBorder => theme.cardBorderColor,
    };

    return AnimatedContainer(
      duration: pack.switchDuration,
      curve: pack.switchCurve,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(pack.cardRadius),
        color: theme.paperFrameBg.withValues(
          alpha: depthLevel >= 2 ? 0.72 : 0.86,
        ),
        border: Border.all(
          color: borderColor,
          width: isPorcelain ? 1.0 : pack.cardBorderWidth,
        ),
        boxShadow: isPorcelain || pack.shadowStrength <= 0.01
            ? const <BoxShadow>[]
            : <BoxShadow>[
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
    this.emptyPlaceholderIcon = Icons.photo_library_outlined,
  });

  final AdaptivePhotoTheme theme;
  final String badgeText;
  final String? coverPath;
  final bool isAnimatedCover;
  final double screenWidth;
  final double dpr;
  final bool showBadge;
  final IconData emptyPlaceholderIcon;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final double outerRadius = pack.cardRadius;
    final double innerPhotoRadius = math.min(pack.photoRadius, 14.0);
    final Color borderColor = switch (pack.frameStyle) {
      GalleryFrameStyle.specimenDoubleLine =>
        pack.accent.withValues(alpha: 0.56),
      GalleryFrameStyle.cinema35mm => pack.accent.withValues(alpha: 0.36),
      GalleryFrameStyle.galleryRecessedMat => pack.cardBorder,
      GalleryFrameStyle.postcardTape => pack.accent.withValues(alpha: 0.30),
      GalleryFrameStyle.classicPaperBorder => theme.cardBorderColor,
    };

    final List<BoxShadow> shadows =
        isPorcelain || pack.shadowStrength <= 0.01
            ? const <BoxShadow>[]
            : <BoxShadow>[
                BoxShadow(
                  color: theme.isLight
                      ? const Color(0x1C1F1A16)
                          .withValues(alpha: 0.14 * pack.shadowStrength)
                      : Colors.black.withValues(alpha: 0.36),
                  blurRadius: 10,
                  offset: const Offset(2, 4),
                ),
              ];

    return AnimatedContainer(
      duration: pack.switchDuration,
      curve: pack.switchCurve,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(outerRadius),
        color: theme.paperFrameBg,
        border: Border.all(
          color: borderColor,
          width: isPorcelain ? 1.0 : pack.cardBorderWidth,
        ),
        boxShadow: shadows,
      ),
      child: Stack(
        children: <Widget>[
          if (pack.frameStyle == GalleryFrameStyle.specimenDoubleLine)
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _DeskTeaDoubleLinePainter(
                      color: pack.accent.withValues(alpha: 0.32),
                      outerRadius: outerRadius,
                      inset: 3.0,
                    ),
                  ),
                ),
              ),
            ),
          if (pack.frameStyle == GalleryFrameStyle.postcardTape)
            Positioned(
              right: 4,
              bottom: 3,
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: const Size(26, 12),
                    painter: _DeskSeaPostmarkPainter(
                      color: pack.accent.withValues(alpha: 0.22),
                    ),
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(5, 5, 5, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(innerPhotoRadius),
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
                            color: theme.surfaceSecondary.withValues(
                              alpha: isPorcelain ? 0.55 : 0.72,
                            ),
                            child: Icon(
                              emptyPlaceholderIcon,
                              size: 18,
                              color: theme.textSecondary,
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: <Widget>[
                    Icon(
                      pack.frameStyle == GalleryFrameStyle.cinema35mm
                          ? Icons.local_movies_outlined
                          : Icons.layers_outlined,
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
          ),
        ],
      ),
    );
  }
}

/// 右下角：实体桌面活页双孔台历便签卡。
///
/// 使用 [AnimatedContainer] 同步跟随 [GalleryThemePack] 的 `cardRadius`（20/24/10/8/3px）、
/// `usesHardEditorialOutline`（`porcelain` 零弥散影 + `1px` 石墨实线、`teaHerb` 宋式双细线、`seaSalt` 邮戳波纹），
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
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final double cardRadius = pack.cardRadius;
    final Color borderColor = switch (pack.frameStyle) {
      GalleryFrameStyle.specimenDoubleLine =>
        pack.accent.withValues(alpha: 0.54),
      GalleryFrameStyle.cinema35mm => pack.accent.withValues(alpha: 0.36),
      GalleryFrameStyle.galleryRecessedMat => pack.cardBorder,
      GalleryFrameStyle.postcardTape => pack.accent.withValues(alpha: 0.28),
      GalleryFrameStyle.classicPaperBorder => theme.cardBorderColor,
    };

    final List<BoxShadow> cardShadows =
        isPorcelain || pack.shadowStrength <= 0.01
            ? const <BoxShadow>[]
            : <BoxShadow>[
                BoxShadow(
                  color: theme.subtleShadowColor,
                  blurRadius: 14,
                  offset: const Offset(1, 5),
                ),
              ];

    return AnimatedContainer(
      key: const Key('desk_calendar_memo_card'),
      duration: pack.switchDuration,
      curve: pack.switchCurve,
      constraints: BoxConstraints(minHeight: compactHeight ? 72 : 112),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(cardRadius),
        color: theme.paperFrameBg,
        border: Border.all(
          color: borderColor,
          width: isPorcelain ? 1.0 : pack.cardBorderWidth,
        ),
        boxShadow: cardShadows,
      ),
      child: Stack(
        children: <Widget>[
          if (pack.frameStyle == GalleryFrameStyle.specimenDoubleLine)
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _DeskTeaDoubleLinePainter(
                      color: pack.accent.withValues(alpha: 0.30),
                      outerRadius: cardRadius,
                      inset: 3.5,
                    ),
                  ),
                ),
              ),
            ),
          if (pack.frameStyle == GalleryFrameStyle.postcardTape)
            Positioned(
              right: 8,
              top: compactHeight ? 3 : 6,
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: const Size(34, 14),
                    painter: _DeskSeaPostmarkPainter(
                      color: pack.accent.withValues(alpha: 0.19),
                    ),
                  ),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              10,
              compactHeight ? 3 : 7,
              10,
              compactHeight ? 3 : 8,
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
                    height: isPorcelain ? 0.8 : 0.7,
                    color: isPorcelain
                        ? pack.cardBorder.withValues(alpha: 0.55)
                        : theme.dividerColor,
                  ),
                  const SizedBox(height: 5),
                ],

                // 核心：相伴天数（点击可编辑纪念日，响应无障碍缩放且由 FittedBox 保不溢出）
                SpringPressable(
                  onTap: onCoupleProfileTap,
                  borderRadius: isPorcelain ? 3.0 : 8.0,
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.baseline,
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

                // 次级便签条 2：动态瞬间提示、桌面陈列计数或空态静候提示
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
                    label: albumCount == 0
                        ? '桌面待陈列 · 静候首册'
                        : '桌面陈列 · $albumCount 册影集',
                    theme: theme,
                    compactHeight: compactHeight,
                  ),
              ],
            ),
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
    final pack = theme.pack;
    final bool isPorcelain = pack.usesHardEditorialOutline;
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        shape: isPorcelain ? BoxShape.rectangle : BoxShape.circle,
        borderRadius: isPorcelain ? BorderRadius.circular(1.5) : null,
        color: isPorcelain ? Colors.transparent : theme.surfaceSecondary,
        border: Border.all(
          color: isPorcelain
              ? pack.textPrimary.withValues(alpha: 0.72)
              : theme.accent.withValues(alpha: 0.55),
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
    final pack = theme.pack;
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final double chipRadius = isPorcelain
        ? 2.5
        : (pack.cardRadius * 0.42).clamp(4.0, 10.0);

    final content = AnimatedContainer(
      duration: pack.switchDuration,
      curve: pack.switchCurve,
      padding: EdgeInsets.symmetric(
        horizontal: 7,
        vertical: compactHeight ? 1.5 : 4,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(chipRadius),
        color: accentHighlight
            ? theme.accent.withValues(alpha: theme.isLight ? 0.10 : 0.18)
            : theme.surfaceSecondary.withValues(alpha: isPorcelain ? 0.48 : 0.55),
        border: isPorcelain
            ? Border.all(
                color: pack.cardBorder.withValues(alpha: 0.35),
                width: 0.7,
              )
            : null,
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
                color:
                    accentHighlight ? theme.textPrimary : theme.textSecondary,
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
      borderRadius: chipRadius,
      rippleColor: theme.accent,
      child: content,
    );
  }
}

/// 山野茶笺双细线内框静态绘制器（RepaintBoundary 隔离）。
class _DeskTeaDoubleLinePainter extends CustomPainter {
  const _DeskTeaDoubleLinePainter({
    required this.color,
    required this.outerRadius,
    required this.inset,
  });

  final Color color;
  final double outerRadius;
  final double inset;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= inset * 2 + 4 || size.height <= inset * 2 + 4) return;
    final Rect innerRect = Rect.fromLTWH(
      inset,
      inset,
      size.width - inset * 2,
      size.height - inset * 2,
    );
    final double r = math.max(2.0, outerRadius - inset * 0.75);
    canvas.drawRRect(
      RRect.fromRectAndRadius(innerRect, Radius.circular(r)),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7,
    );
  }

  @override
  bool shouldRepaint(covariant _DeskTeaDoubleLinePainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.outerRadius != outerRadius ||
        oldDelegate.inset != inset;
  }
}

/// 海盐晴空淡雅波纹邮戳静态绘制器（RepaintBoundary 隔离）。
class _DeskSeaPostmarkPainter extends CustomPainter {
  const _DeskSeaPostmarkPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Paint stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85
      ..strokeCap = StrokeCap.round;

    final double r = math.min(size.height * 0.36, 5.2);
    final Offset ringCenter = Offset(r + 1.5, size.height * 0.5);
    canvas.drawCircle(ringCenter, r, stroke);

    final double startX = ringCenter.dx + r + 3.0;
    final double endX = size.width - 1.0;
    if (endX <= startX + 4.0) return;

    for (final double yFrac in const <double>[0.32, 0.68]) {
      final Path wave = Path();
      final double baseY = size.height * yFrac;
      wave.moveTo(startX, baseY);
      final double span = endX - startX;
      wave.quadraticBezierTo(
        startX + span * 0.25,
        baseY - 1.6,
        startX + span * 0.5,
        baseY,
      );
      wave.quadraticBezierTo(
        startX + span * 0.75,
        baseY + 1.6,
        endX,
        baseY,
      );
      canvas.drawPath(wave, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant _DeskSeaPostmarkPainter oldDelegate) {
    return oldDelegate.color != color;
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
    final bool isPorcelain = theme.pack.usesHardEditorialOutline;
    final String countText = drawerCount == 0
        ? '共 $totalCount 册'
        : '其余 $drawerCount · 共 $totalCount 册';
    return Row(
      children: <Widget>[
        Container(
          width: 18,
          height: isPorcelain ? 1.5 : 2.5,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(isPorcelain ? 0 : 999),
            color: isPorcelain
                ? theme.textPrimary.withValues(alpha: 0.78)
                : theme.accent.withValues(alpha: 0.45),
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
