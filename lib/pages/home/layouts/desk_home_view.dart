import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../models/album_model.dart';
import '../../../services/album_library_store.dart';
import '../../../services/haptics_service.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/gallery_theme_pack.dart';
import '../../../theme/theme_typography.dart';
import '../../../utils/image_providers.dart';
import '../../../widgets/album_cover_crop_sheet.dart';
import '../../../widgets/card_swap_stack.dart';
import '../../../widgets/framed_photo_shell.dart';
import '../../../widgets/gallery_modal_sheet.dart';
import '../../../widgets/lazy_layout_helpers.dart';
import '../../../widgets/optical_surface_card.dart';
import '../../../widgets/spring_pressable.dart';
import '../home_album_cards.dart';

/// 分支 E（`ui-v7-desk`）：阳光桌面 · 极净纯色陈列台。
///
/// 顶部呈现极克制的纯色柔和漫光（`RepaintBoundary` 隔离，0fps 零 Ticker，顶部 0.58 高度自然羽化），
/// 严守零斜向条纹光束、零生硬边界、零拟物杂件。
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

    final Color topGlowColor = switch (themeId) {
      GalleryThemeId.warmPaper => const Color(0xFFFFFCF7),
      GalleryThemeId.seaSalt => const Color(0xFFFFFFFF),
      GalleryThemeId.teaHerb => const Color(0xFFFAFCF8),
      GalleryThemeId.porcelain => const Color(0xFFFFFFFF),
      GalleryThemeId.eveningCinema => accent,
      GalleryThemeId.graphiteSlate => const Color(0xFFE4E6EE),
    };

    final double peakAlpha = switch (themeId) {
      GalleryThemeId.warmPaper => isLight ? 0.20 : 0.08,
      GalleryThemeId.seaSalt => isLight ? 0.20 : 0.08,
      GalleryThemeId.teaHerb => isLight ? 0.18 : 0.08,
      GalleryThemeId.porcelain => isLight ? 0.16 : 0.07,
      GalleryThemeId.eveningCinema => 0.09,
      GalleryThemeId.graphiteSlate => 0.08,
    };

    final Rect fullRect = Offset.zero & size;
    // 基于容器尺寸自适配的顶部椭圆漫光，确保在 y = 0.96 * size.height（裁切区 0.58H 内）完全归零无接缝
    final Rect glowRect = Rect.fromCenter(
      center: Offset(size.width * 0.42, 0.0),
      width: size.width * 1.65,
      height: size.height * 1.92,
    );
    final Paint radialWash = Paint()
      ..shader = RadialGradient(
        center: Alignment.center,
        radius: 0.5,
        colors: <Color>[
          topGlowColor.withValues(alpha: peakAlpha),
          secondaryAccent.withValues(alpha: isLight ? 0.045 : 0.025),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.48, 1.0],
      ).createShader(glowRect);
    canvas.drawRect(fullRect, radialWash);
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
    this.nearestAnniversary,
    this.anniversaryCount = 0,
    required this.capsule,
    required this.capsuleDismissed,
    required this.capsuleWidget,
    required this.motionEntries,
    this.motionEntryWidget,
    required this.onOpenAlbum,
    required this.onLongPressAlbum,
    this.onPlayAlbum,
    required this.onCreateAlbum,
    required this.onCoupleProfileTap,
    required this.onOpenMotionMoments,
    required this.onCapsuleQuickTap,
    required this.onScrollDelta,
    this.onFocusedAlbumChanged,
    this.availableCategories = const <String>[],
    this.isPageActive = true,
    this.onSelectCategory,
    this.onBrowseCategoryPhotos,
    this.onHighlightNewConsumed,
    this.scrollToTopSignal,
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
  final ResolvedAnniversary? nearestAnniversary;
  final int anniversaryCount;
  final MemoriesCapsulePayload? capsule;
  final bool capsuleDismissed;
  final Widget? capsuleWidget;
  final List<LibraryPhotoEntry> motionEntries;
  final Widget? motionEntryWidget;
  final ValueChanged<AlbumModel> onOpenAlbum;
  final void Function(AlbumModel album, AdaptivePhotoTheme albumTheme)
      onLongPressAlbum;
  final ValueChanged<AlbumModel>? onPlayAlbum;
  final VoidCallback onCreateAlbum;
  final VoidCallback onCoupleProfileTap;
  final VoidCallback onOpenMotionMoments;
  final VoidCallback onCapsuleQuickTap;
  final void Function(double delta, double pixels) onScrollDelta;
  final ValueChanged<String?>? onFocusedAlbumChanged;
  final List<String> availableCategories;
  final bool isPageActive;
  final ValueChanged<String>? onSelectCategory;
  final ValueChanged<List<LibraryPhotoEntry>>? onBrowseCategoryPhotos;
  final VoidCallback? onHighlightNewConsumed;
  final ValueListenable<int>? scrollToTopSignal;

  @override
  State<DeskHomeCategoryPage> createState() => _DeskHomeCategoryPageState();
}

class _DeskHomeCategoryPageState extends State<DeskHomeCategoryPage> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<String?> _focusedAlbumId = ValueNotifier<String?>(null);
  final ValueNotifier<int> _deckGlintEpoch = ValueNotifier<int>(0);
  final ValueNotifier<bool> _mainFrameInView = ValueNotifier<bool>(true);

  @override
  void initState() {
    super.initState();
    _syncFocusedAlbum(previousRecentId: null);
    widget.scrollToTopSignal?.addListener(_onScrollToTopRequested);
  }

  @override
  void didUpdateWidget(covariant DeskHomeCategoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scrollToTopSignal, widget.scrollToTopSignal)) {
      oldWidget.scrollToTopSignal?.removeListener(_onScrollToTopRequested);
      widget.scrollToTopSignal?.addListener(_onScrollToTopRequested);
    }
    _syncFocusedAlbum(previousRecentId: oldWidget.recentlyAddedAlbumId);
  }

  @override
  void dispose() {
    widget.scrollToTopSignal?.removeListener(_onScrollToTopRequested);
    _scrollController.dispose();
    _focusedAlbumId.dispose();
    _deckGlintEpoch.dispose();
    _mainFrameInView.dispose();
    super.dispose();
  }

  void _onScrollToTopRequested() {
    if (!mounted || !widget.isPageActive || !_scrollController.hasClients) {
      return;
    }
    if (_scrollController.offset <= 1.0) return;
    if (AppMotion.reduceMotionOf(context)) {
      _scrollController.jumpTo(0.0);
    } else {
      _scrollController.animateTo(
        0.0,
        duration: AppMotion.cardSwap,
        curve: AppMotion.swapCurve,
      );
    }
  }

  void _setFocusedAlbumId(String? nextId) {
    if (_focusedAlbumId.value == nextId) return;
    _focusedAlbumId.value = nextId;
    widget.onFocusedAlbumChanged?.call(nextId);
  }

  void _syncFocusedAlbum({required String? previousRecentId}) {
    final albums = widget.filteredAlbums;
    if (albums.isEmpty) {
      _setFocusedAlbumId(null);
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
          _setFocusedAlbumId(recentId);
          return;
        }
      }
    }

    if (currentAlbum == null) {
      _setFocusedAlbumId(albums.first.albumId);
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
    if (_focusedAlbumId.value != targetId) {
      _setFocusedAlbumId(targetId);
      _deckGlintEpoch.value += 1;
    }
  }

  Future<void> _showUncategorizedAlbumsSheet(
    BuildContext context,
    List<AlbumModel> uncategorizedAlbums,
  ) async {
    if (uncategorizedAlbums.isEmpty) return;
    if (uncategorizedAlbums.length == 1) {
      widget.onOpenAlbum(uncategorizedAlbums.first);
      return;
    }
    final theme = widget.theme;
    V3HapticsBridge.trigger('light_tap');
    final selected = await showGalleryModalSheet<AlbumModel>(
      context: context,
      theme: theme,
      sheetKey: const Key('desk_uncategorized_picker_sheet'),
      title: '未分类相册（共 ${uncategorizedAlbums.length} 册）',
      maxHeightFactor: 0.72,
      contentPadding: EdgeInsets.zero,
      builder: (sheetCtx) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Divider(height: 1, color: theme.dividerColor),
            Flexible(
              child: BoundedLazyList(
                itemCount: uncategorizedAlbums.length,
                estimatedItemExtent: 73.0,
                child: ListView.separated(
                  itemCount: uncategorizedAlbums.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: theme.dividerColor),
                  itemBuilder: (ctx, idx) {
                    final album = uncategorizedAlbums[idx];
                    return ListTile(
                      title: Text(
                        album.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: theme.textPrimary,
                          fontSize: 14.5,
                        ),
                      ),
                      subtitle: Text(
                        '${album.date} · ${album.photos.length} 帧',
                        style: ThemeTypography.monoMetaStyle(
                          fontSize: 12,
                          color: theme.textSecondary,
                        ),
                      ),
                      trailing: Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: theme.textSecondary,
                      ),
                      onTap: () => Navigator.of(sheetCtx).pop(album),
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
    if (selected != null && mounted) {
      widget.onOpenAlbum(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final albums = widget.filteredAlbums;
    final theme = widget.theme;
    final bool isAllCategory = widget.category == '全部';
    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final screenHeight = screenSize.height;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool isWide = screenWidth >= 520;
    final bool isCompactHeight = screenHeight <= 620;
    final double hPad = isWide ? 24.0 : (screenWidth <= 340 ? 16.0 : 20.0);
    final double sectionGap = isCompactHeight ? 1.0 : 10.0;
    final bool isTabletWide = screenWidth >= 600.0;
    final double maxStageWidth = isTabletWide
        ? math.min(screenWidth - 48.0, 920.0)
        : (isWide ? 540.0 : double.infinity);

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
        if (notification.metrics.axis == Axis.vertical) {
          final bool inView = notification.metrics.pixels <= 180.0;
          if (_mainFrameInView.value != inView) {
            _mainFrameInView.value = inView;
          }
          if (notification.scrollDelta != null) {
            widget.onScrollDelta(
              notification.scrollDelta!,
              notification.metrics.pixels,
            );
          }
        }
        return false;
      },
      child: CustomScrollView(
        key: PageStorageKey<String>('cat_scroll_${widget.category}'),
        controller: _scrollController,
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          if (!isAllCategory) ...<Widget>[
            // V8.0-M4 全子分类页统一升级「融合版」：彻底隐藏全局纪念日卡与旧版抽屉
            if (albums.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                fillOverscroll: false,
                child: KeyedSubtree(
                  key: const Key('desk_subcategory_empty_card'),
                  child: HomeEmptyCategoryState(
                    category: widget.category,
                    theme: theme,
                    safeBottom: widget.safeBottom,
                    onCreateAlbum: widget.onCreateAlbum,
                  ),
                ),
              )
            else ...<Widget>[
              if (!isCompactHeight)
                const SliverToBoxAdapter(child: SizedBox(height: 6)),
              // 上半区：分类光影总台 + 3D 切牌
              SliverToBoxAdapter(
                child: constrainStage(
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 18),
                    child: _DeskSubcategoryOverviewCard(
                      category: widget.category,
                      albums: albums,
                      theme: theme,
                      screenWidth: screenWidth,
                      dpr: dpr,
                      nearestAnniversary: widget.category == '纪念日'
                          ? widget.nearestAnniversary
                          : null,
                      onBrowseAllPhotos: (entries) {
                        if (entries.isNotEmpty &&
                            widget.onBrowseCategoryPhotos != null) {
                          widget.onBrowseCategoryPhotos!(entries);
                        } else if (albums.isNotEmpty) {
                          widget.onOpenAlbum(albums.first);
                        }
                      },
                      onOpenAlbum: widget.onOpenAlbum,
                    ),
                  ),
                ),
              ),
              // 下半区：2 列精装分册网格 + 末尾虚线新建卡位
              _DeskSubcategoryAlbumsGridSliver(
                category: widget.category,
                albums: albums,
                theme: theme,
                themeId: widget.themeId,
                ambientTintEnabled: widget.ambientTintEnabled,
                screenWidth: screenWidth,
                dpr: dpr,
                hPad: hPad,
                isWide: isWide,
                maxStageWidth: maxStageWidth,
                onOpenAlbum: widget.onOpenAlbum,
                onLongPressAlbum: widget.onLongPressAlbum,
                onCreateAlbum: widget.onCreateAlbum,
              ),
              SliverToBoxAdapter(
                child: SizedBox(height: widget.safeBottom + 104),
              ),
            ],
          ] else if (albums.isEmpty) ...<Widget>[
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
                    nearestAnniversary: widget.nearestAnniversary,
                    anniversaryCount: widget.anniversaryCount,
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
            if (!isCompactHeight)
              const SliverToBoxAdapter(child: SizedBox(height: 6)),
            // V8.0-M4：彻底移除首页顶部「动态瞬间」大横条；平时 0 遮挡顶格呈现主画报大相框，仅在真实往年今日显示回忆胶囊
            if (widget.capsuleWidget != null)
              SliverToBoxAdapter(
                child: constrainStage(
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, sectionGap),
                    child: widget.capsuleWidget!,
                  ),
                ),
              ),

            // 1. 中央立体装裱「桌立主相框」（局部订阅焦点变化 + 实体相纸微光）
            SliverToBoxAdapter(
              child: constrainStage(
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, sectionGap),
                  child: AnimatedBuilder(
                    animation: Listenable.merge(<Listenable>[
                      _focusedAlbumId,
                      _deckGlintEpoch,
                      _mainFrameInView,
                    ]),
                    builder: (context, _) {
                      final focusIdx =
                          _resolveSafeFocusIndex(albums, _focusedAlbumId.value);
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
                        onHighlightNewConsumed: widget.onHighlightNewConsumed,
                        deckChangeEpoch: _deckGlintEpoch.value,
                        enableTiltGlint:
                            widget.isPageActive && _mainFrameInView.value,
                        deckIndex: focusIdx,
                        deckTotal: albums.length,
                        compactHeight: isCompactHeight,
                        onOpenAlbum: () => widget.onOpenAlbum(focusedAlbum),
                        onLongPress: () => widget.onLongPressAlbum(
                          focusedAlbum,
                          focusedTheme,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),

            // 2. 桌面下半区「双把玩小物」：左 3D 可抽拉相纸叠 + 右方案 2 轻日历徽章分栏卡
            SliverToBoxAdapter(
              child: constrainStage(
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, sectionGap),
                  child: ValueListenableBuilder<String?>(
                    valueListenable: _focusedAlbumId,
                    child: DeskCalendarMemoCard(
                      theme: theme,
                      screenWidth: screenWidth,
                      coupleLabel: widget.coupleLabel,
                      coupleSignature: widget.coupleSignature,
                      togetherDays: widget.togetherDays,
                      nextMilestoneSummary: widget.nextMilestoneSummary,
                      nearestAnniversary: widget.nearestAnniversary,
                      anniversaryCount: widget.anniversaryCount,
                      capsule: widget.capsule,
                      capsuleDismissed: widget.capsuleDismissed,
                      motionCount: widget.motionEntries.length,
                      albumCount: albums.length,
                      compactHeight: isCompactHeight,
                      onCoupleProfileTap: widget.onCoupleProfileTap,
                      onOpenMotionMoments: widget.onOpenMotionMoments,
                      onCapsuleQuickTap: widget.onCapsuleQuickTap,
                    ),
                    builder: (context, focusedId, memoCardChild) {
                      final focusIdx = _resolveSafeFocusIndex(albums, focusedId);
                      return _DeskInteractivePropsRow(
                        albums: albums,
                        focusedIndex: focusIdx,
                        theme: theme,
                        screenWidth: screenWidth,
                        dpr: dpr,
                        compactHeight: isCompactHeight,
                        memoCardChild: memoCardChild!,
                        onFocusChanged: _selectFocusedIndex,
                        onOpenAlbum: widget.onOpenAlbum,
                      );
                    },
                  ),
                ),
              ),
            ),

            // 3. V8.0-M4「方式 C」：按非空分类折叠为带 3D 白边叠牌封面的横向合集卡
            _DeskCategoryFolderStacksSliver(
              albums: albums,
              availableCategories: widget.availableCategories,
              theme: theme,
              coupleSignature: widget.coupleSignature,
              screenWidth: screenWidth,
              dpr: dpr,
              hPad: hPad,
              isWide: isWide,
              maxStageWidth: maxStageWidth,
              compactHeight: isCompactHeight,
              onSelectCategory: (catName) =>
                  widget.onSelectCategory?.call(catName),
              onTapUncategorized: (uncatAlbums) =>
                  _showUncategorizedAlbumsSheet(context, uncatAlbums),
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

class _CategoryFolderGroup {
  const _CategoryFolderGroup({
    required this.name,
    required this.albums,
    required this.isUncategorized,
  });

  final String name;
  final List<AlbumModel> albums;
  final bool isUncategorized;

  int get totalPhotos {
    var sum = 0;
    for (final a in albums) {
      sum += a.photos.length;
    }
    return sum;
  }

  String get albumSummary {
    if (albums.isEmpty) return '';
    return albums.map((a) => a.title.trim()).where((t) => t.isNotEmpty).join(' · ');
  }
}

/// V8.0-M4「方式 C」：按非空分类折叠为带 3D 白边叠牌封面的横向合集卡（1:1 还原定稿视觉）。
class _DeskCategoryFolderStacksSliver extends StatelessWidget {
  const _DeskCategoryFolderStacksSliver({
    required this.albums,
    required this.availableCategories,
    required this.theme,
    required this.coupleSignature,
    required this.screenWidth,
    required this.dpr,
    required this.hPad,
    required this.isWide,
    required this.maxStageWidth,
    required this.compactHeight,
    required this.onSelectCategory,
    required this.onTapUncategorized,
    required this.onCreateAlbum,
  });

  final List<AlbumModel> albums;
  final List<String> availableCategories;
  final AdaptivePhotoTheme theme;
  final String coupleSignature;
  final double screenWidth;
  final double dpr;
  final double hPad;
  final bool isWide;
  final double maxStageWidth;
  final bool compactHeight;
  final ValueChanged<String> onSelectCategory;
  final ValueChanged<List<AlbumModel>> onTapUncategorized;
  final VoidCallback onCreateAlbum;

  Widget _constrainStage(Widget child) {
    if (!isWide) return child;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxStageWidth),
        child: child,
      ),
    );
  }

  List<_CategoryFolderGroup> _buildGroups() {
    final grouped = <String, List<AlbumModel>>{};
    final uncategorized = <AlbumModel>[];
    final knownCats = availableCategories
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty && c != '全部')
        .toList(growable: false);
    final knownSet = knownCats.toSet();

    for (final album in albums) {
      final cat = album.category.trim();
      if (cat.isEmpty) {
        uncategorized.add(album);
      } else {
        grouped.putIfAbsent(cat, () => <AlbumModel>[]).add(album);
      }
    }

    final result = <_CategoryFolderGroup>[];
    for (final cat in knownCats) {
      final list = grouped.remove(cat);
      if (list != null && list.isNotEmpty) {
        result.add(
          _CategoryFolderGroup(
            name: cat,
            albums: list,
            isUncategorized: false,
          ),
        );
      }
    }
    // 兜底保留尚未出现在 knownCats 中的非空分类
    for (final entry in grouped.entries) {
      if (entry.value.isNotEmpty) {
        result.add(
          _CategoryFolderGroup(
            name: entry.key,
            albums: entry.value,
            isUncategorized: !knownSet.contains(entry.key),
          ),
        );
      }
    }
    if (uncategorized.isNotEmpty) {
      result.add(
        _CategoryFolderGroup(
          name: '未分类',
          albums: uncategorized,
          isUncategorized: true,
        ),
      );
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final groups = _buildGroups();

    return SliverMainAxisGroup(
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: _constrainStage(
            Padding(
              padding: EdgeInsets.fromLTRB(
                hPad,
                compactHeight ? 2 : 6,
                hPad,
                compactHeight ? 6 : 12,
              ),
              child: _DeskDrawerSectionHeader(
                theme: theme,
                categoryCount: groups.length,
                totalCount: albums.length,
                compactHeight: compactHeight,
              ),
            ),
          ),
        ),
        if (groups.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            sliver: screenWidth >= 600.0
                ? SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, rowIdx) {
                        final int leftIdx = rowIdx * 2;
                        final int rightIdx = leftIdx + 1;
                        final leftGroup = groups[leftIdx];
                        final rightGroup =
                            rightIdx < groups.length ? groups[rightIdx] : null;
                        return _constrainStage(
                          Padding(
                            padding: EdgeInsets.only(
                              bottom: compactHeight ? 10 : 14,
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Expanded(
                                  child: _DeskCategoryFolderStackCard(
                                    group: leftGroup,
                                    theme: theme,
                                    screenWidth: screenWidth * 0.5,
                                    dpr: dpr,
                                    onTap: () {
                                      V3HapticsBridge.trigger('light_tap');
                                      if (leftGroup.isUncategorized) {
                                        onTapUncategorized(leftGroup.albums);
                                      } else {
                                        onSelectCategory(leftGroup.name);
                                      }
                                    },
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: rightGroup == null
                                      ? const SizedBox.shrink()
                                      : _DeskCategoryFolderStackCard(
                                          group: rightGroup,
                                          theme: theme,
                                          screenWidth: screenWidth * 0.5,
                                          dpr: dpr,
                                          onTap: () {
                                            V3HapticsBridge.trigger('light_tap');
                                            if (rightGroup.isUncategorized) {
                                              onTapUncategorized(
                                                rightGroup.albums,
                                              );
                                            } else {
                                              onSelectCategory(rightGroup.name);
                                            }
                                          },
                                        ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                      childCount: (groups.length + 1) ~/ 2,
                    ),
                  )
                : SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final group = groups[index];
                        return _constrainStage(
                          Padding(
                            padding: EdgeInsets.only(
                              bottom: compactHeight ? 10 : 14,
                            ),
                            child: _DeskCategoryFolderStackCard(
                              group: group,
                              theme: theme,
                              screenWidth: screenWidth,
                              dpr: dpr,
                              onTap: () {
                                V3HapticsBridge.trigger('light_tap');
                                if (group.isUncategorized) {
                                  onTapUncategorized(group.albums);
                                } else {
                                  onSelectCategory(group.name);
                                }
                              },
                            ),
                          ),
                        );
                      },
                      childCount: groups.length,
                    ),
                  ),
          ),
        if (albums.length <= 2)
          SliverToBoxAdapter(
            child: _constrainStage(
              Padding(
                padding: EdgeInsets.fromLTRB(
                  hPad,
                  0,
                  hPad,
                  compactHeight ? 4 : 10,
                ),
                child: HomeCreateAlbumInlineTile(
                  theme: theme,
                  coupleSignature: coupleSignature,
                  onTap: onCreateAlbum,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _DeskCategoryFolderStackCard extends StatelessWidget {
  const _DeskCategoryFolderStackCard({
    required this.group,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onTap,
  });

  final _CategoryFolderGroup group;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final bool narrow = screenWidth <= 345;
    final double cardRadius = pack.cardRadius.clamp(18.0, 24.0);
    final List<BoxShadow> shadows = theme.opticalCardShadows(compact: true);

    // 优先抽取最多 3 张不同相册的封面（同步保留所属相册自定义构图）
    final List<({AlbumModel album, PhotoItem photo})> coverEntries =
        <({AlbumModel album, PhotoItem photo})>[];
    for (final a in group.albums) {
      final c = a.coverPhotoOrNull;
      if (c != null) {
        coverEntries.add((album: a, photo: c));
        if (coverEntries.length >= 3) break;
      }
    }

    return Semantics(
      button: true,
      label:
          '${group.name}分类，${group.albums.length}册，${group.totalPhotos}帧，轻触查看',
      child: SpringPressable(
        key: ValueKey<String>('desk_folder_stack_card_${group.name}'),
        onTap: onTap,
        borderRadius: cardRadius,
        pressedScale: 0.985,
        rippleColor: theme.accent,
        child: OpticalRimOverlay(
          theme: theme,
          borderRadius: cardRadius,
          inset: pack.cardBorderWidth,
          child: Container(
          padding: EdgeInsets.fromLTRB(
            narrow ? 12 : 14,
            narrow ? 12 : 14,
            narrow ? 10 : 14,
            narrow ? 12 : 14,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(cardRadius),
            color: theme.paperFrameBg,
            border: Border.all(
              color: theme.cardBorderColor,
              width: pack.cardBorderWidth,
            ),
            boxShadow: shadows,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              _DeskCategoryCoverFanStack(
                covers: coverEntries,
                theme: theme,
                width: narrow ? 102 : 126,
                height: narrow ? 84 : 100,
                screenWidth: screenWidth,
                dpr: dpr,
              ),
              SizedBox(width: narrow ? 12 : 15),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      group.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: narrow ? 16.5 : 18.0,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      group.albumSummary.isNotEmpty
                          ? group.albumSummary
                          : '${group.albums.length} 本专属分册',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: narrow ? 12.0 : 12.8,
                        height: 1.38,
                      ),
                    ),
                    const SizedBox(height: 9),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.surfaceSecondary.withValues(
                          alpha: theme.isLight ? 0.72 : 0.62,
                        ),
                      ),
                      child: Text(
                        '${group.albums.length} 册 · ${group.totalPhotos} 帧',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.monoMetaStyle(
                          color: theme.textSecondary,
                          fontSize: 11.4,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: theme.textSecondary.withValues(alpha: 0.62),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

/// 方式 C 左侧 3D 白边叠牌封面组（1~3 张错落扇形白边拍立得相纸，1 张时配 2 层纯白空叠纸衬底）。
class _DeskCategoryCoverFanStack extends StatelessWidget {
  const _DeskCategoryCoverFanStack({
    required this.covers,
    required this.theme,
    required this.width,
    required this.height,
    required this.screenWidth,
    required this.dpr,
  });

  final List<({AlbumModel album, PhotoItem photo})> covers;
  final AdaptivePhotoTheme theme;
  final double width;
  final double height;
  final double screenWidth;
  final double dpr;

  Widget _buildPaperTile({
    ({AlbumModel album, PhotoItem photo})? cover,
    required double tileW,
    required double tileH,
    bool blankBacking = false,
  }) {
    final Color shadowInk = theme.pack.opticalShadowInk;
    final photo = cover?.photo;
    return Container(
      width: tileW,
      height: tileH,
      padding: blankBacking ? EdgeInsets.zero : const EdgeInsets.fromLTRB(4.5, 4.5, 4.5, 7.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: theme.paperFrameBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: 0.6,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: shadowInk.withValues(alpha: theme.isLight ? 0.10 : 0.30),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: blankBacking
          ? null
          : ClipRRect(
              borderRadius: BorderRadius.circular(6.5),
              child: cover != null && photo != null
                  ? AlbumCoverCropImage(
                      album: cover.album,
                      defaultAlignment: Alignment.center,
                      image: PhotoImageProviders.stillForTier(
                        photo.assetPath,
                        tier: PhotoDecodeTier.microGrid,
                        logicalScreenWidth: screenWidth * 0.3,
                        devicePixelRatio: dpr,
                        isAnimated: photo.isAnimatedImage,
                        sha256: photo.sha256,
                      ),
                      errorBuilder: (_, _, _) => ColoredBox(
                        color: theme.surfaceSecondary,
                      ),
                    )
                  : ColoredBox(
                      color: theme.surfaceSecondary.withValues(alpha: 0.72),
                      child: Icon(
                        Icons.photo_album_outlined,
                        size: 20,
                        color: theme.textSecondary,
                      ),
                    ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double tileW = (width * 0.64).clamp(64.0, 82.0);
    final double tileH = (height * 0.86).clamp(68.0, 86.0);

    final List<Widget> layers = <Widget>[];
    if (covers.length >= 3) {
      // 3 张封面扇形错落叠放
      layers.add(
        Positioned(
          left: width - tileW - 2,
          top: (height - tileH) * 0.62,
          child: Transform.rotate(
            angle: 0.11,
            child: _buildPaperTile(cover: covers[2], tileW: tileW * 0.92, tileH: tileH * 0.92),
          ),
        ),
      );
      layers.add(
        Positioned(
          left: (width - tileW) * 0.52,
          top: (height - tileH) * 0.36,
          child: Transform.rotate(
            angle: 0.035,
            child: _buildPaperTile(cover: covers[1], tileW: tileW * 0.96, tileH: tileH * 0.96),
          ),
        ),
      );
      layers.add(
        Positioned(
          left: 2,
          top: (height - tileH) * 0.45,
          child: Transform.rotate(
            angle: -0.045,
            child: _buildPaperTile(cover: covers[0], tileW: tileW, tileH: tileH),
          ),
        ),
      );
    } else if (covers.length == 2) {
      layers.add(
        Positioned(
          left: (width - tileW) * 0.68,
          top: (height - tileH) * 0.48,
          child: Transform.rotate(
            angle: 0.075,
            child: _buildPaperTile(cover: covers[1], tileW: tileW * 0.95, tileH: tileH * 0.95),
          ),
        ),
      );
      layers.add(
        Positioned(
          left: 4,
          top: (height - tileH) * 0.42,
          child: Transform.rotate(
            angle: -0.04,
            child: _buildPaperTile(cover: covers[0], tileW: tileW, tileH: tileH),
          ),
        ),
      );
    } else {
      // 1 张封面（或 0 张空册）配 2 层纯白空叠纸衬底
      layers.add(
        Positioned(
          left: (width - tileW) * 0.78,
          top: (height - tileH) * 0.56,
          child: Transform.rotate(
            angle: 0.085,
            child: _buildPaperTile(
              tileW: tileW * 0.92,
              tileH: tileH * 0.92,
              blankBacking: true,
            ),
          ),
        ),
      );
      layers.add(
        Positioned(
          left: (width - tileW) * 0.52,
          top: (height - tileH) * 0.46,
          child: Transform.rotate(
            angle: 0.042,
            child: _buildPaperTile(
              tileW: tileW * 0.96,
              tileH: tileH * 0.96,
              blankBacking: true,
            ),
          ),
        ),
      );
      layers.add(
        Positioned(
          left: 4,
          top: (height - tileH) * 0.42,
          child: Transform.rotate(
            angle: -0.04,
            child: _buildPaperTile(
              cover: covers.isNotEmpty ? covers[0] : null,
              tileW: tileW,
              tileH: tileH,
            ),
          ),
        ),
      );
    }

    return SizedBox(
      width: width,
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        children: layers,
      ),
    );
  }
}

/// V8.0-M4 子分类「融合版」上半区：纯白大圆角总览卡 + 左侧 3D 切牌叠（仅切本分类精选照）+ 右侧杂志排版。
class _DeskSubcategoryOverviewCard extends StatefulWidget {
  const _DeskSubcategoryOverviewCard({
    required this.category,
    required this.albums,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    this.nearestAnniversary,
    required this.onBrowseAllPhotos,
    required this.onOpenAlbum,
  });

  final String category;
  final List<AlbumModel> albums;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final ResolvedAnniversary? nearestAnniversary;
  final ValueChanged<List<LibraryPhotoEntry>> onBrowseAllPhotos;
  final ValueChanged<AlbumModel> onOpenAlbum;

  @override
  State<_DeskSubcategoryOverviewCard> createState() =>
      _DeskSubcategoryOverviewCardState();
}

class _DeskSubcategoryOverviewCardState
    extends State<_DeskSubcategoryOverviewCard> {
  int _frontIndex = 0;

  List<LibraryPhotoEntry> _collectAllCategoryEntries() {
    final result = <LibraryPhotoEntry>[];
    for (final album in widget.albums) {
      for (final photo in album.photos) {
        result.add(LibraryPhotoEntry(album: album, photo: photo));
      }
    }
    return result;
  }

  /// 按相册轮询抽取本分类精选照片，确保多本分册封面都能在左侧 3D 切牌中轮流露面。
  List<PhotoItem> _collectFeaturedPhotos() {
    final result = <PhotoItem>[];
    final seen = <String>{};
    var round = 0;
    while (result.length < 12) {
      var addedAny = false;
      for (final album in widget.albums) {
        if (round < album.photos.length) {
          final photo = album.photos[round];
          if (seen.add(photo.id)) {
            result.add(photo);
            if (result.length >= 12) break;
          }
          addedAny = true;
        }
      }
      if (!addedAny) break;
      round += 1;
    }
    return result;
  }

  @override
  void didUpdateWidget(covariant _DeskSubcategoryOverviewCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.category != widget.category ||
        oldWidget.albums.length != widget.albums.length) {
      _frontIndex = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final pack = theme.pack;
    final bool narrow = widget.screenWidth <= 345;
    final allEntries = _collectAllCategoryEntries();
    final featuredPhotos = _collectFeaturedPhotos();
    final int totalFrames = allEntries.length;
    final int safeIndex = featuredPhotos.isEmpty
        ? 0
        : _frontIndex.clamp(0, featuredPhotos.length - 1);
    final List<BoxShadow> shadows = theme.opticalCardShadows();

    return OpticalRimOverlay(
      theme: theme,
      borderRadius: pack.cardRadius,
      inset: pack.cardBorderWidth,
      child: Container(
        key: const Key('desk_subcategory_overview_card'),
      padding: EdgeInsets.fromLTRB(
        narrow ? 12 : 16,
        narrow ? 14 : 16,
        narrow ? 12 : 16,
        narrow ? 14 : 16,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(pack.cardRadius),
        color: theme.paperFrameBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: pack.cardBorderWidth,
        ),
        boxShadow: shadows,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          // 左侧：本分类 3D 切牌叠 + 下方帧数计数
          Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              CardSwapStack(
                key: ValueKey<String>('subcat_swap_stack_${widget.category}'),
                photos: featuredPhotos,
                theme: theme,
                screenWidth: widget.screenWidth,
                devicePixelRatio: widget.dpr,
                width: narrow ? 112 : 134,
                height: narrow ? 114 : 130,
                onSingleCardTap: () {
                  if (allEntries.isNotEmpty) {
                    widget.onBrowseAllPhotos(allEntries);
                  } else if (widget.albums.isNotEmpty) {
                    widget.onOpenAlbum(widget.albums.first);
                  }
                },
                onFrontPhotoChanged: (idx) {
                  if (!mounted || idx == _frontIndex) return;
                  setState(() => _frontIndex = idx);
                },
              ),
              const SizedBox(height: 8),
              Text(
                totalFrames > 0 ? '${safeIndex + 1} / $totalFrames 帧' : '0 帧',
                maxLines: 1,
                style: ThemeTypography.monoMetaStyle(
                  color: theme.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          SizedBox(width: narrow ? 12 : 16),
          // 右侧：杂志排版信息区
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    color: theme.surfaceSecondary.withValues(
                      alpha: theme.isLight ? 0.78 : 0.65,
                    ),
                  ),
                  child: Text(
                    '${widget.category}总览',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textPrimary,
                      fontSize: 11.2,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: 9),
                Text(
                  '${widget.category}光影集',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: theme.textPrimary,
                    fontSize: narrow ? 17.5 : 20.0,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  '${widget.albums.length} 本分册 · $totalFrames 帧',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.monoMetaStyle(
                    color: theme.textSecondary,
                    fontSize: narrow ? 12.2 : 13.0,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                // 唯有「纪念日」分类额外带出一行最近纪念日倒数，其余分类绝不出现纪念日信息
                if (widget.category == '纪念日' &&
                    widget.nearestAnniversary != null) ...<Widget>[
                  const SizedBox(height: 5),
                  Text(
                    '${widget.nearestAnniversary!.cardTitle} · ${widget.nearestAnniversary!.cardCountdownLabel}',
                    key: const Key('desk_anniversary_category_countdown'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 11.8,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  '滑动左叠切换${widget.category}瞬间',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary.withValues(alpha: 0.78),
                    fontSize: 11.5,
                  ),
                ),
                const SizedBox(height: 12),
                Semantics(
                  button: true,
                  label: '浏览全部${widget.category}照',
                  child: GestureDetector(
                    key: const Key('desk_subcategory_browse_all_btn'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      widget.onBrowseAllPhotos(allEntries);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              '浏览全部${widget.category}照',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.bodyStyle(
                                color: theme.textPrimary,
                                fontSize: narrow ? 12.4 : 13.0,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 16,
                            color: theme.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}

/// V8.0-M4 子分类「融合版」下半区：2 列精装竖版分册网格 + 末尾虚线边框「+ 新建<分类名>分册」卡位。
class _DeskSubcategoryAlbumsGridSliver extends StatelessWidget {
  const _DeskSubcategoryAlbumsGridSliver({
    required this.category,
    required this.albums,
    required this.theme,
    required this.themeId,
    required this.ambientTintEnabled,
    required this.screenWidth,
    required this.dpr,
    required this.hPad,
    required this.isWide,
    required this.maxStageWidth,
    required this.onOpenAlbum,
    required this.onLongPressAlbum,
    required this.onCreateAlbum,
  });

  final String category;
  final List<AlbumModel> albums;
  final AdaptivePhotoTheme theme;
  final GalleryThemeId themeId;
  final bool ambientTintEnabled;
  final double screenWidth;
  final double dpr;
  final double hPad;
  final bool isWide;
  final double maxStageWidth;
  final ValueChanged<AlbumModel> onOpenAlbum;
  final void Function(AlbumModel album, AdaptivePhotoTheme albumTheme)
      onLongPressAlbum;
  final VoidCallback onCreateAlbum;

  Widget _constrainStage(Widget child) {
    if (!isWide) return child;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxStageWidth),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 总格数 = 所有分册 + 1 枚末尾虚线新建卡位，宽屏（>=600dp）舒适扩展为 3 列，窄屏 2 列。
    final int columns = screenWidth >= 600.0 ? 3 : 2;
    final int totalSlots = albums.length + 1;
    final int rowCount = (totalSlots + columns - 1) ~/ columns;

    Widget buildSlot(int slotIdx) {
      if (slotIdx >= totalSlots) {
        return const SizedBox.shrink();
      }
      if (slotIdx == albums.length) {
        return _DeskSubcategoryCreateCard(
          category: category,
          theme: theme,
          onTap: onCreateAlbum,
        );
      }
      final album = albums[slotIdx];
      final albumTheme = AdaptivePhotoTheme.fromAlbumWithPack(
        album,
        themeId: themeId,
        ambientTintEnabled: ambientTintEnabled,
      );
      return _DeskSubcategoryAlbumGridCard(
        album: album,
        pageTheme: theme,
        albumTheme: albumTheme,
        screenWidth: screenWidth,
        dpr: dpr,
        onTap: () => onOpenAlbum(album),
        onLongPress: () => onLongPressAlbum(album, albumTheme),
      );
    }

    return SliverMainAxisGroup(
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: _constrainStage(
            Padding(
              padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '$category分册',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: 17.0,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '共 ${albums.length} 册',
                    maxLines: 1,
                    style: ThemeTypography.monoMetaStyle(
                      color: theme.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: hPad),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, rowIdx) {
                final int startIdx = rowIdx * columns;
                return _constrainStage(
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          for (int col = 0; col < columns; col++) ...<Widget>[
                            if (col > 0) const SizedBox(width: 12),
                            Expanded(child: buildSlot(startIdx + col)),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
              childCount: rowCount,
            ),
          ),
        ),
      ],
    );
  }
}

class _DeskSubcategoryAlbumGridCard extends StatelessWidget {
  const _DeskSubcategoryAlbumGridCard({
    required this.album,
    required this.pageTheme,
    required this.albumTheme,
    required this.screenWidth,
    required this.dpr,
    required this.onTap,
    required this.onLongPress,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme pageTheme;
  final AdaptivePhotoTheme albumTheme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  String _compactDate(String raw) {
    final clean = raw.trim();
    final match = RegExp(r'(\d{4})[./-](\d{1,2})').firstMatch(clean);
    if (match != null) {
      return '${match.group(1)}.${match.group(2)!.padLeft(2, '0')}';
    }
    return clean;
  }

  @override
  Widget build(BuildContext context) {
    final pack = pageTheme.pack;
    final cover = album.coverPhotoOrNull;
    final double cardRadius = (pack.cardRadius * 0.84).clamp(16.0, 20.0);
    final double photoRadius = (pack.photoRadius * 0.84).clamp(11.0, 14.0);
    final Color shadowInk = pack.opticalShadowInk;
    final List<BoxShadow> shadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : <BoxShadow>[
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (pageTheme.isLight ? 0.048 : 0.22) * pack.shadowStrength,
              ),
              blurRadius: 8,
              offset: const Offset(0, 2.5),
            ),
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (pageTheme.isLight ? 0.04 : 0.16) * pack.shadowStrength,
              ),
              blurRadius: 18,
              offset: const Offset(0, 7),
            ),
          ];

    return GestureDetector(
      onLongPress: onLongPress,
      child: SpringPressable(
        key: ValueKey<String>('subcat_album_card_${album.albumId}'),
        onTap: onTap,
        borderRadius: cardRadius,
        pressedScale: 0.98,
        rippleColor: albumTheme.accent,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(cardRadius),
            color: pageTheme.paperFrameBg,
            border: Border.all(
              color: pageTheme.cardBorderColor,
              width: pack.cardBorderWidth,
            ),
            boxShadow: shadows,
          ),
          padding: const EdgeInsets.fromLTRB(7.5, 7.5, 7.5, 11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(photoRadius),
                child: AspectRatio(
                  aspectRatio: 1.48,
                  child: cover != null
                      ? AlbumCoverCropImage(
                          album: album,
                          defaultAlignment: const Alignment(0, -0.18),
                          image: PhotoImageProviders.stillForTier(
                            cover.assetPath,
                            tier: PhotoDecodeTier.editorialCard,
                            logicalScreenWidth: screenWidth * 0.46,
                            devicePixelRatio: dpr,
                            isAnimated: cover.isAnimatedImage,
                            sha256: cover.sha256,
                          ),
                          errorBuilder: (_, _, _) => ColoredBox(
                            color: pageTheme.surfaceSecondary,
                          ),
                        )
                      : Container(
                          color: pageTheme.surfaceSecondary.withValues(
                            alpha: 0.65,
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.photo_album_outlined,
                            size: 24,
                            color: pageTheme.textSecondary,
                          ),
                        ),
                ),
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      album.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: pageTheme.textPrimary,
                        fontSize: 15.0,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${_compactDate(album.date)} · ${album.photos.length} 帧',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        color: pageTheme.textSecondary,
                        fontSize: 11.6,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DeskSubcategoryCreateCard extends StatelessWidget {
  const _DeskSubcategoryCreateCard({
    required this.category,
    required this.theme,
    required this.onTap,
  });

  final String category;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final double radius = (theme.cardRadius * 0.84).clamp(16.0, 20.0);
    return Semantics(
      button: true,
      label: '新建$category分册',
      child: SpringPressable(
        key: const Key('desk_subcategory_create_album_card'),
        onTap: onTap,
        borderRadius: radius,
        pressedScale: 0.98,
        rippleColor: theme.accent,
        child: CustomPaint(
          painter: _DashedRoundedRectPainter(
            radius: radius,
            color: theme.textSecondary.withValues(
              alpha: theme.isLight ? 0.28 : 0.34,
            ),
            strokeWidth: 1.1,
            dashLength: 5.5,
            gapLength: 4.5,
          ),
          child: Container(
            constraints: const BoxConstraints(minHeight: 156),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              color: theme.paperFrameBg.withValues(
                alpha: theme.isLight ? 0.38 : 0.24,
              ),
            ),
            alignment: Alignment.center,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.add_rounded,
                  size: 28,
                  color: theme.textSecondary.withValues(alpha: 0.72),
                ),
                const SizedBox(height: 8),
                Text(
                  '新建$category分册',
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 13.0,
                    fontWeight: FontWeight.w500,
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

class _DashedRoundedRectPainter extends CustomPainter {
  const _DashedRoundedRectPainter({
    required this.radius,
    required this.color,
    this.strokeWidth = 1.1,
    this.dashLength = 5.5,
    this.gapLength = 4.5,
  });

  final double radius;
  final Color color;
  final double strokeWidth;
  final double dashLength;
  final double gapLength;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    ).deflate(strokeWidth * 0.5);
    final path = Path()..addRRect(rrect);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final double next = math.min(distance + dashLength, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dashLength + gapLength;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRoundedRectPainter oldDelegate) {
    return oldDelegate.radius != radius ||
        oldDelegate.color != color ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.dashLength != dashLength ||
        oldDelegate.gapLength != gapLength;
  }
}

/// 中央极净「桌立主相框」包装层：
/// 为 [HomeFeaturedAlbumCard] 提供纯白柔光浮卡切册过渡动效、实体相纸微光与克制轻分页计数。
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
    this.onHighlightNewConsumed,
    this.deckChangeEpoch = 0,
    this.enableTiltGlint = false,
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
  final VoidCallback? onHighlightNewConsumed;
  final int deckChangeEpoch;
  final bool enableTiltGlint;

  @override
  Widget build(BuildContext context) {
    final pack = pageTheme.pack;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Duration switchDuration =
        reduceMotion ? Duration.zero : const Duration(milliseconds: 280);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        RepaintBoundary(
          child: AnimatedContainer(
            key: const Key('desk_main_frame_stage'),
            duration: pack.effectiveSwitchDuration(context),
            curve: pack.switchCurve,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(pack.cardRadius),
              boxShadow: const <BoxShadow>[],
            ),
            child: AnimatedSwitcher(
              duration: switchDuration,
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) {
                if (reduceMotion) {
                  return child;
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
                  onHighlightNewConsumed: onHighlightNewConsumed,
                  deckChangeEpoch: deckChangeEpoch,
                  enableTiltGlint: enableTiltGlint,
                  coverAspectRatio: compactHeight ? 2.35 : null,
                  onOpenAlbum: onOpenAlbum,
                  onLongPress: onLongPress,
                  showPlayButton: false,
                ),
              ),
            ),
          ),
        ),
        if (!compactHeight && deckTotal >= 2) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            '桌立 ${(deckIndex + 1).toString().padLeft(2, '0')} / ${deckTotal.toString().padLeft(2, '0')}',
            style: ThemeTypography.monoMetaStyle(
              color: pageTheme.textSecondary,
              fontSize: 11.0,
              letterSpacing: 0.6,
            ),
          ),
        ],
      ],
    );
  }
}

/// 分支 E 专属「0 本相册 / 空分类阳光桌面空态」：
/// 呈现极净纯白浮卡桌面陈列场景，保留双把玩小物与按钮锚点，在极端小屏零溢出零遮挡。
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
    this.nearestAnniversary,
    this.anniversaryCount = 0,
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
  final ResolvedAnniversary? nearestAnniversary;
  final int anniversaryCount;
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
        : (ultraNarrow ? 96.0 : 120.0);
    final double deckHeight = compactHeight ? 90.0 : 112.0;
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
          _DeskEmptyMainFrame(
            category: category,
            theme: theme,
            compactHeight: compactHeight,
            onCreateAlbum: onCreateAlbum,
          ),
          SizedBox(height: sectionGap),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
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
                  screenWidth: screenWidth,
                  coupleLabel: coupleLabel,
                  coupleSignature: coupleSignature,
                  togetherDays: togetherDays,
                  nextMilestoneSummary: nextMilestoneSummary,
                  nearestAnniversary: nearestAnniversary,
                  anniversaryCount: anniversaryCount,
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
    final double ctaRadius = pack.controlPillRadius;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);
    final String heading =
        category == '全部' ? '私人画廊还是空的' : '「$category」里还没有相册';
    final String subtitle = category == '全部'
        ? '在阳光桌面上摆出第一本影集，装裱属于你们的合照'
        : '新建一本「$category」专属影集，收进此刻的光影与故事';
    final String ctaLabel =
        category == '全部' ? '创建第一本相册' : '创建「$category」相册';

    final Widget frameFooter = Padding(
      padding: EdgeInsets.fromLTRB(
        compactHeight ? 14 : 18,
        compactHeight ? 10 : 14,
        compactHeight ? 14 : 18,
        compactHeight ? 12 : 16,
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
              fontSize: compactHeight ? 15.0 : 16.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: compactHeight ? 3.0 : 5.0),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: compactHeight ? 11.2 : 12.2,
              height: 1.4,
            ),
          ),
          SizedBox(height: compactHeight ? 10 : 14),
          SpringPressable(
            onTap: onCreateAlbum,
            borderRadius: ctaRadius,
            rippleColor: theme.accent,
            child: AnimatedContainer(
              duration: switchDuration,
              curve: pack.switchCurve,
              padding: EdgeInsets.symmetric(
                horizontal: compactHeight ? 18 : 22,
                vertical: compactHeight ? 8.0 : 10.0,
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
                  fontSize: compactHeight ? 12.5 : 13.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return RepaintBoundary(
      child: AnimatedContainer(
        key: const Key('desk_empty_frame_stage'),
        duration: switchDuration,
        curve: pack.switchCurve,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(pack.cardRadius),
          boxShadow: const <BoxShadow>[],
        ),
        child: FramedPhotoShell(
          theme: theme,
          compact: compactHeight,
          borderRadius: pack.cardRadius,
          photoRadius: pack.photoRadius,
          footer: frameFooter,
          child: _DeskEmptyApertureWindow(
            theme: theme,
            compact: compactHeight,
          ),
        ),
      ),
    );
  }
}

/// 空桌立主相框内部的极净浅色取景画窗（零虚线、零角标）。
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
    final double iconBoxSize = compact ? 32.0 : 42.0;

    return Container(
      height: height,
      width: double.infinity,
      decoration: BoxDecoration(
        color: theme.surfaceSecondary.withValues(
          alpha: theme.isLight ? 0.55 : 0.72,
        ),
        borderRadius: BorderRadius.circular(pack.photoRadius),
      ),
      alignment: Alignment.center,
      child: Container(
        width: iconBoxSize,
        height: iconBoxSize,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(99.0),
          color: theme.paperFrameBg.withValues(
            alpha: theme.isLight ? 0.88 : 0.65,
          ),
        ),
        child: Icon(
          Icons.photo_album_outlined,
          size: compact ? 16 : 20,
          color: theme.accent,
        ),
      ),
    );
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
                    angle: 0.068,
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
                    angle: -0.052,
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
/// 左：3D 可抽拉相册相纸叠；右：方案 2 轻日历徽章分栏卡（由父级复用避免抽牌重建）。
class _DeskInteractivePropsRow extends StatelessWidget {
  const _DeskInteractivePropsRow({
    required this.albums,
    required this.focusedIndex,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.compactHeight,
    required this.memoCardChild,
    required this.onFocusChanged,
    required this.onOpenAlbum,
  });

  final List<AlbumModel> albums;
  final int focusedIndex;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final bool compactHeight;
  final Widget memoCardChild;
  final ValueChanged<int> onFocusChanged;
  final ValueChanged<AlbumModel> onOpenAlbum;

  @override
  Widget build(BuildContext context) {
    final bool ultraNarrow = screenWidth <= 340;
    final double deckWidth = screenWidth >= 520
        ? 146.0
        : (ultraNarrow ? 96.0 : 120.0);
    final double deckHeight = compactHeight ? 90.0 : 112.0;
    final double gap = ultraNarrow ? 10.0 : 14.0;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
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
        Expanded(child: memoCardChild),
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
  late final Animation<double> _outgoingOpacityAnim;
  late final AnimationController _snapCtrl;
  final ValueNotifier<double> _dragDyNotifier = ValueNotifier<double>(0.0);
  late final Listenable _animListenable;

  int _outgoingIndex = 0;
  bool _hasOutgoing = false;
  double _snapStartDy = 0.0;
  double _dragVelocityY = 0.0;
  bool _isDragging = false;

  // 按 albumId 轻 LRU 缓存静态封面图片层（与动态 badgeText 解耦，连抽零闪空且严控内存）
  static const int _maxCoverCacheEntries = 12;
  final LinkedHashMap<String, ({String sig, Widget child})> _coverLruCache =
      LinkedHashMap<String, ({String sig, Widget child})>();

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
    _outgoingOpacityAnim =
        Tween<double>(begin: 1.0, end: 0.15).animate(_swapCurve);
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
    _coverLruCache.clear();
    _swapCurve.dispose();
    _swapCtrl.dispose();
    _snapCtrl.dispose();
    _dragDyNotifier.dispose();
    super.dispose();
  }

  Widget _resolveCachedCover(AlbumModel album) {
    final theme = widget.theme;
    final pack = theme.pack;
    final cover = album.coverPhotoOrNull;
    final double innerPhotoRadius = math.min(pack.photoRadius, 14.0);
    final String sig =
        '${cover?.assetPath ?? ''}|${cover?.isAnimatedImage ?? false}|'
        '${album.coverAlignmentX.toStringAsFixed(3)}|'
        '${album.coverAlignmentY.toStringAsFixed(3)}|'
        '${album.coverScale.toStringAsFixed(3)}|'
        '${pack.id.name}|${theme.isLight}|${widget.screenWidth.round()}|'
        '${widget.devicePixelRatio.toStringAsFixed(2)}';

    final existing = _coverLruCache.remove(album.albumId);
    if (existing != null && existing.sig == sig) {
      _coverLruCache[album.albumId] = existing;
      return existing.child;
    }

    final Widget built = ClipRRect(
      borderRadius: BorderRadius.circular(innerPhotoRadius),
      child: cover != null
          ? AlbumCoverCropImage(
              album: album,
              image: PhotoImageProviders.stillForTier(
                cover.assetPath,
                tier: PhotoDecodeTier.microGrid,
                logicalScreenWidth: widget.screenWidth * 0.32,
                devicePixelRatio: widget.devicePixelRatio,
                isAnimated: cover.isAnimatedImage,
                sha256: cover.sha256,
              ),
              errorBuilder: (context, _, _) => ColoredBox(
                color: theme.surfaceSecondary,
              ),
            )
          : Container(
              color: theme.surfaceSecondary.withValues(alpha: 0.72),
              child: Icon(
                Icons.photo_library_outlined,
                size: 18,
                color: theme.textSecondary,
              ),
            ),
    );

    _coverLruCache[album.albumId] = (sig: sig, child: built);
    while (_coverLruCache.length > _maxCoverCacheEntries) {
      _coverLruCache.remove(_coverLruCache.keys.first);
    }
    return built;
  }

  Widget _buildAlbumSlab(int albumIdx) {
    final albums = widget.albums;
    final album = albums[albumIdx];
    final cover = album.coverPhotoOrNull;
    final badge =
        '${(albumIdx + 1).toString().padLeft(2, '0')}/${albums.length.toString().padLeft(2, '0')}';
    return RepaintBoundary(
      child: _DeskPrintPaperSlab(
        theme: widget.theme,
        badgeText: badge,
        coverPath: cover?.assetPath,
        coverSha256: cover?.sha256,
        coverAlignment: cover?.smartAlignment ?? Alignment.center,
        isAnimatedCover: cover?.isAnimatedImage ?? false,
        screenWidth: widget.screenWidth,
        dpr: widget.devicePixelRatio,
        showBadge: true,
        cachedCoverWidget: _resolveCachedCover(album),
      ),
    );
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
                      child: _buildAlbumSlab(0),
                    ),
                  );
                } else {
                  final int visibleLayers = math.min(count, 3);
                  final List<int> slotAlbumIndices = List<int>.generate(
                    visibleLayers,
                    (slot) => (safeFocused + slot) % count,
                  );

                  const double slot1Base = -0.055;
                  const double slot2Base = 0.062;
                  for (int slot = visibleLayers - 1; slot >= 0; slot--) {
                    final int albumIdx = slotAlbumIndices[slot];
                    final album = albums[albumIdx];
                    final double slotFloat = _hasOutgoing
                        ? (slot + (1.0 - t))
                        : slot.toDouble();
                    final double angle = switch (slot) {
                      0 => 0.0 + (dragDy * 0.0022),
                      1 =>
                        slot1Base *
                            (1.0 - (1.0 - t) * (_hasOutgoing ? 0.3 : 0.0)),
                      _ => slot2Base,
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
                        child: _buildAlbumSlab(albumIdx),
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

                    final Widget outLayer = _buildPositionedPrint(
                      key: ValueKey<String>('desk_deck_out_${outAlbum.albumId}'),
                      left: 2 + slideX,
                      top: 6 + slideY,
                      width: cardW,
                      height: cardH,
                      angle: outAngle,
                      child: FadeTransition(
                        opacity: _outgoingOpacityAnim,
                        child: _buildAlbumSlab(_outgoingIndex),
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
    final Color shadowInk = pack.opticalShadowInk;
    return AnimatedContainer(
      duration: pack.effectiveSwitchDuration(context),
      curve: pack.switchCurve,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular((pack.cardRadius * 0.72).clamp(12.0, 18.0)),
        color: theme.paperFrameBg.withValues(
          alpha: depthLevel >= 2 ? 0.78 : 0.90,
        ),
        border: Border.all(
          color: theme.cardBorderColor,
          width: pack.cardBorderWidth,
        ),
        boxShadow: pack.shadowStrength <= 0.01
            ? const <BoxShadow>[]
            : <BoxShadow>[
                BoxShadow(
                  color: shadowInk.withValues(
                    alpha: (theme.isLight ? 0.05 : 0.22) * pack.shadowStrength,
                  ),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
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
    this.coverSha256,
    this.coverAlignment = Alignment.center,
    required this.isAnimatedCover,
    required this.screenWidth,
    required this.dpr,
    this.showBadge = false,
    this.emptyPlaceholderIcon = Icons.photo_library_outlined,
    this.cachedCoverWidget,
  });

  final AdaptivePhotoTheme theme;
  final String badgeText;
  final String? coverPath;
  final String? coverSha256;
  final Alignment coverAlignment;
  final bool isAnimatedCover;
  final double screenWidth;
  final double dpr;
  final bool showBadge;
  final IconData emptyPlaceholderIcon;
  final Widget? cachedCoverWidget;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final double outerRadius = (pack.cardRadius * 0.72).clamp(12.0, 18.0);
    final double innerPhotoRadius = math.min(pack.photoRadius, 11.0);
    final Color shadowInk = pack.opticalShadowInk;

    final List<BoxShadow> shadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : <BoxShadow>[
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (theme.isLight ? 0.06 : 0.24) * pack.shadowStrength,
              ),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (theme.isLight ? 0.05 : 0.18) * pack.shadowStrength,
              ),
              blurRadius: 14,
              offset: const Offset(0, 5),
            ),
          ];

    final Widget coverContent = cachedCoverWidget ??
        ClipRRect(
          borderRadius: BorderRadius.circular(innerPhotoRadius),
          child: coverPath != null
              ? Image(
                  image: PhotoImageProviders.stillForTier(
                    coverPath!,
                    tier: PhotoDecodeTier.microGrid,
                    logicalScreenWidth: screenWidth * 0.32,
                    devicePixelRatio: dpr,
                    isAnimated: isAnimatedCover,
                    sha256: coverSha256,
                  ),
                  fit: BoxFit.cover,
                  alignment: coverAlignment,
                  gaplessPlayback: true,
                  errorBuilder: (context, _, _) => ColoredBox(
                    color: theme.surfaceSecondary,
                  ),
                )
              : Container(
                  color: theme.surfaceSecondary.withValues(alpha: 0.65),
                  child: Icon(
                    emptyPlaceholderIcon,
                    size: 18,
                    color: theme.textSecondary,
                  ),
                ),
        );

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(outerRadius),
        color: theme.paperFrameBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: pack.cardBorderWidth,
        ),
        boxShadow: shadows,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(5, 5, 5, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: coverContent),
            const SizedBox(height: 5),
            Row(
              children: <Widget>[
                Icon(
                  Icons.layers_outlined,
                  size: 10.5,
                  color: theme.textSecondary,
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
                          style: ThemeTypography.monoMetaStyle(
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
    );
  }
}

/// 右下角：方案 2 · 轻日历徽章分栏卡。
///
/// 与左侧相纸叠等高对齐：
/// - 左侧：圆角柔和低饱和日历徽章（有纪念日展示下一次到来的月/日，0 条展示极简 `+` 图标）；
/// - 中间：0.6px 极淡垂直分隔线；
/// - 右侧：居中紧凑 3 行（名称 + 倒计时主行 + `共 N 个纪念日 ›` / `管理纪念日 ›`；0 条时 2 行引导）。
class DeskCalendarMemoCard extends StatelessWidget {
  const DeskCalendarMemoCard({
    super.key,
    required this.theme,
    this.screenWidth,
    required this.coupleLabel,
    required this.coupleSignature,
    required this.togetherDays,
    required this.nextMilestoneSummary,
    this.nearestAnniversary,
    this.anniversaryCount = 0,
    required this.capsule,
    required this.capsuleDismissed,
    required this.motionCount,
    required this.albumCount,
    this.compactHeight = false,
    required this.onCoupleProfileTap,
    required this.onOpenMotionMoments,
    required this.onCapsuleQuickTap,
  });

  /// 方案 2 轻日历徽章柔和底色（暗色混色 0.11 确保 8-bit 月份小字 WCAG AA >= 5.0:1）。
  static Color resolveBadgeBackground(AdaptivePhotoTheme theme) {
    return Color.alphaBlend(
      theme.accent.withValues(alpha: theme.isLight ? 0.10 : 0.11),
      theme.paperFrameBg,
    );
  }

  final AdaptivePhotoTheme theme;
  final double? screenWidth;
  final String coupleLabel;
  final String coupleSignature;
  final int? togetherDays;
  final String? nextMilestoneSummary;
  final ResolvedAnniversary? nearestAnniversary;
  final int anniversaryCount;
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
    final pack = theme.pack;
    final double cardRadius = pack.cardRadius;
    final double targetHeight = compactHeight ? 90.0 : 112.0;
    final double effectiveWidth = screenWidth ?? MediaQuery.sizeOf(context).width;
    final bool ultraNarrow = effectiveWidth <= 340;
    final Color badgeBg = resolveBadgeBackground(theme);

    final List<BoxShadow> cardShadows = theme.opticalCardShadows(compact: true);

    final nearest = nearestAnniversary;
    final double badgeWidth = ultraNarrow
        ? (compactHeight ? 42.0 : 48.0)
        : (compactHeight ? 50.0 : 58.0);
    final double badgeHeight = compactHeight ? 62.0 : 80.0;
    final double dividerGap = ultraNarrow ? 6.0 : 12.0;
    final double hPad = ultraNarrow ? 8.0 : 13.0;
    final double vPad = compactHeight ? 6.0 : 12.0;

    return SpringPressable(
      onTap: onCoupleProfileTap,
      borderRadius: cardRadius,
      pressedScale: 0.985,
      rippleColor: theme.accent,
      child: OpticalRimOverlay(
        theme: theme,
        borderRadius: cardRadius,
        inset: pack.cardBorderWidth,
        child: AnimatedContainer(
          key: const Key('desk_calendar_memo_card'),
        duration: pack.effectiveSwitchDuration(context),
        curve: pack.switchCurve,
        constraints: BoxConstraints(
          minHeight: targetHeight,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(cardRadius),
          color: theme.paperFrameBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: pack.cardBorderWidth,
          ),
          boxShadow: cardShadows,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              // 左侧：轻日历徽章
              Container(
                key: nearest != null
                    ? const Key('desk_anniversary_badge')
                    : const Key('desk_anniversary_empty_badge'),
                width: badgeWidth,
                height: badgeHeight,
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(compactHeight ? 12 : 14),
                ),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: nearest != null
                    ? FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Text(
                              '${nearest.nextOccurrence.month}月',
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: compactHeight ? 10.5 : 11.5,
                                height: 1.15,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${nearest.nextOccurrence.day}',
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.displayNumeralStyle(
                                color: theme.textPrimary,
                                fontSize: compactHeight ? 19.5 : 24.0,
                                height: 1.04,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      )
                    : Icon(
                        Icons.add_rounded,
                        size: compactHeight ? 20 : 23,
                        color: theme.accent,
                      ),
              ),
              SizedBox(width: dividerGap),
              Container(
                width: 0.6,
                height: compactHeight ? 46 : 58,
                color: theme.dividerColor,
              ),
              SizedBox(width: dividerGap),
              // 右侧：居中紧凑信息区（名称保留 ellipsis 不缩成蚂蚁字；倒计时/副标/空态 FittedBox 防裁字）
              Expanded(
                child: nearest != null
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            nearest.cardTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.sectionHeadingStyle(
                              color: theme.textPrimary,
                              fontSize: compactHeight ? 12.5 : 15.0,
                              height: 1.15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          SizedBox(height: compactHeight ? 2.0 : 4.5),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              nearest.cardCountdownLabel,
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.numeralStyle(
                                color: theme.accent,
                                fontSize: compactHeight ? 12.0 : 13.8,
                                height: 1.15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          SizedBox(height: compactHeight ? 2.0 : 5.5),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              anniversaryCount > 1
                                  ? '共 $anniversaryCount 个纪念日 ›'
                                  : '管理纪念日 ›',
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: compactHeight ? 10.0 : 11.5,
                                height: 1.15,
                              ),
                            ),
                          ),
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '记录重要纪念日',
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.sectionHeadingStyle(
                                color: theme.textPrimary,
                                fontSize: compactHeight ? 12.8 : 14.5,
                                height: 1.2,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          SizedBox(height: compactHeight ? 3.0 : 5.0),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '添加专属日子 ›',
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: compactHeight ? 10.8 : 12.0,
                                height: 1.2,
                              ),
                            ),
                          ),
                        ],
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

/// 桌面下方「全部桌面相册抽屉」拉手标题栏（方式 C：X 个分类 · 共 Y 册）。
class _DeskDrawerSectionHeader extends StatelessWidget {
  const _DeskDrawerSectionHeader({
    required this.theme,
    required this.categoryCount,
    required this.totalCount,
    this.compactHeight = false,
  });

  final AdaptivePhotoTheme theme;
  final int categoryCount;
  final int totalCount;
  final bool compactHeight;

  @override
  Widget build(BuildContext context) {
    final String countText = categoryCount > 0
        ? '$categoryCount 个分类 · 共 $totalCount 册'
        : '共 $totalCount 册';
    return Row(
      children: <Widget>[
        Container(
          width: 18,
          height: 2.5,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: theme.textPrimary.withValues(alpha: 0.78),
          ),
        ),
        Expanded(
          child: Text(
            '全部桌面相册抽屉',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: compactHeight ? 13.0 : 15.0,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 150),
          child: Text(
            countText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.monoMetaStyle(
              color: theme.textSecondary,
              fontSize: 12.0,
            ),
          ),
        ),
      ],
    );
  }
}
