import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/album_library_store.dart';
import '../../services/memory_interaction_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/gallery_photo_card.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';
import 'home_types.dart';

/// 首页「全部时光」照片时间流视图（V9.0-M1 升级版）：
/// - 支持在照片墙区域直接左右跟手滑动切换顶部 6 大筛选栏目（全部 / 双人合照 / 动态 / 静态 / 心动 / 悄悄话）；
/// - 顶部筛选胶囊随手势实时平滑插值高亮并自动居中滚动，多选态自动锁定横滑防误触；
/// - 右上角 `2列 | 3列 | 4列` 升级为临界阻尼物理滑行胶囊，彻底告别硬闪切换；
/// - 按筛选栏目做 O(1) 分组缓存与分页隔离 GlobalKey，确保 120Hz 丝滑与零重影转场。
class HomeTimelineView extends StatefulWidget {
  const HomeTimelineView({
    super.key,
    this.scrollController,
    required this.theme,
    required this.interactionStore,
    required this.filteredEntries,
    this.entriesForFilter,
    required this.gridColumns,
    required this.timelineFilter,
    required this.isSelecting,
    required this.selectedCompositeKeys,
    required this.hiddenSourcePhotoId,
    required this.safeBottom,
    required this.compositeKeyFor,
    this.keyForPhotoId,
    this.onScrollMetricsChanged,
    required this.onGridColumnsChanged,
    required this.onToggleSelecting,
    required this.onFilterChanged,
    required this.onEmptyActionTap,
    required this.onToggleSelectEntry,
    required this.onStartSelectEntry,
    this.onOpenPhoto,
    this.onOpenPhotoWithRect,
  });

  final ScrollController? scrollController;
  final AdaptivePhotoTheme theme;
  final MemoryInteractionStore interactionStore;
  final List<LibraryPhotoEntry> filteredEntries;
  final List<LibraryPhotoEntry> Function(TimelineFilter filter)? entriesForFilter;
  final int gridColumns;
  final TimelineFilter timelineFilter;
  final bool isSelecting;
  final Set<String> selectedCompositeKeys;
  final ValueListenable<String?> hiddenSourcePhotoId;
  final double safeBottom;
  final String Function(LibraryPhotoEntry entry) compositeKeyFor;
  final GlobalKey Function(String photoId)? keyForPhotoId;
  final void Function(double delta, double pixels)? onScrollMetricsChanged;
  final ValueChanged<int> onGridColumnsChanged;
  final VoidCallback onToggleSelecting;
  final ValueChanged<TimelineFilter> onFilterChanged;
  final VoidCallback onEmptyActionTap;
  final void Function(String compositeKey, bool currentlySelected)
      onToggleSelectEntry;
  final ValueChanged<String> onStartSelectEntry;
  final void Function(List<LibraryPhotoEntry> entries, int index)? onOpenPhoto;
  final void Function(
    List<LibraryPhotoEntry> entries,
    int index,
    Rect? Function(String photoId) resolveRect,
  )? onOpenPhotoWithRect;

  @override
  State<HomeTimelineView> createState() => _HomeTimelineViewState();
}

class _HomeTimelineViewState extends State<HomeTimelineView> {
  final Map<String, GlobalKey> _ownedPhotoKeys = <String, GlobalKey>{};
  final Map<TimelineFilter, GlobalKey> _filterChipKeys =
      <TimelineFilter, GlobalKey>{
        for (final f in TimelineFilter.values) f: GlobalKey(),
      };
  late final PageController _filterPageCtrl;
  late final ValueNotifier<double> _filterPageValue;
  final ScrollController _chipScrollCtrl = ScrollController();

  int? _programmaticTargetPage;
  int _programmaticAnimToken = 0;
  double _lastVerticalPixels = 0.0;

  // 按筛选栏目分别缓存日期分组与索引表，确保横滑相邻两页及切换列数时 O(1) 零重算。
  final Map<TimelineFilter, _MemoizedTimelinePage> _pageCache =
      <TimelineFilter, _MemoizedTimelinePage>{};

  static int _indexOfFilter(TimelineFilter filter) =>
      TimelineFilter.values.indexOf(filter).clamp(
        0,
        TimelineFilter.values.length - 1,
      );

  @override
  void initState() {
    super.initState();
    final initialIdx = _indexOfFilter(widget.timelineFilter);
    _filterPageCtrl = PageController(initialPage: initialIdx);
    _filterPageValue = ValueNotifier<double>(initialIdx.toDouble());
    _filterPageCtrl.addListener(_onFilterPageScroll);
  }

  @override
  void didUpdateWidget(covariant HomeTimelineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.timelineFilter != widget.timelineFilter) {
      final targetIdx = _indexOfFilter(widget.timelineFilter);
      if (_filterPageCtrl.hasClients) {
        final currentPage = _filterPageCtrl.page?.round() ?? targetIdx;
        if (currentPage != targetIdx) {
          _animateToFilterPage(targetIdx);
        }
      } else {
        _filterPageValue.value = targetIdx.toDouble();
      }
    }
  }

  @override
  void dispose() {
    _filterPageCtrl
      ..removeListener(_onFilterPageScroll)
      ..dispose();
    _filterPageValue.dispose();
    _chipScrollCtrl.dispose();
    super.dispose();
  }

  void _onFilterPageScroll() {
    if (!_filterPageCtrl.hasClients) return;
    final page = _filterPageCtrl.page;
    if (page != null) {
      _filterPageValue.value = page.clamp(
        0.0,
        (TimelineFilter.values.length - 1).toDouble(),
      );
    }
  }

  void _animateToFilterPage(int targetIdx) {
    if (!_filterPageCtrl.hasClients) return;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final int token = ++_programmaticAnimToken;
    if (reduceMotion) {
      _programmaticTargetPage = null;
      _filterPageCtrl.jumpToPage(targetIdx);
      _filterPageValue.value = targetIdx.toDouble();
      return;
    }
    _programmaticTargetPage = targetIdx;
    unawaited(
      _filterPageCtrl
          .animateToPage(
            targetIdx,
            duration: const Duration(milliseconds: 220),
            curve: AppMotion.swapCurve,
          )
          .whenComplete(() {
            if (_programmaticAnimToken == token &&
                _programmaticTargetPage == targetIdx) {
              _programmaticTargetPage = null;
            }
          }),
    );
  }

  void _scrollFilterChipIntoView(
    TimelineFilter filter, {
    bool onlyIfClipped = true,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_chipScrollCtrl.hasClients) return;
      final chipCtx = _filterChipKeys[filter]?.currentContext;
      if (chipCtx == null || !chipCtx.mounted) return;
      if (onlyIfClipped) {
        final renderObj = chipCtx.findRenderObject();
        if (renderObj is RenderBox && renderObj.hasSize) {
          final screenW = MediaQuery.sizeOf(context).width;
          final left = renderObj.localToGlobal(Offset.zero).dx;
          final right = left + renderObj.size.width;
          // 胶囊已完整处于可视区内时保持静止，不无谓拖曳横栏与用户连续点击打架
          if (left >= 12.0 && right <= screenW - 12.0) {
            return;
          }
        }
      }
      final reduceMotion = AppMotion.reduceMotionOf(context);
      unawaited(
        Scrollable.ensureVisible(
          chipCtx,
          alignment: 0.5,
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  void _handlePageChanged(int index) {
    if (_programmaticTargetPage != null && _programmaticTargetPage != index) {
      return;
    }
    final bool wasProgrammatic = _programmaticTargetPage == index;
    _programmaticTargetPage = null;
    final nextFilter = TimelineFilter.values[index.clamp(
      0,
      TimelineFilter.values.length - 1,
    )];
    if (!wasProgrammatic) {
      _scrollFilterChipIntoView(nextFilter);
    }
    if (nextFilter != widget.timelineFilter) {
      V3HapticsBridge.trigger('light_tap');
      widget.onFilterChanged(nextFilter);
    }
  }

  GlobalKey? _keyForPhoto(TimelineFilter filter, String photoId) {
    final bool isActiveFilter = filter == widget.timelineFilter;
    final external = widget.keyForPhotoId;
    if (external != null) {
      return isActiveFilter ? external(photoId) : null;
    }
    return _ownedPhotoKeys.putIfAbsent(
      '${filter.name}::$photoId',
      GlobalKey.new,
    );
  }

  Rect? _resolvePhotoRect(String photoId) {
    final activeKey = _ownedPhotoKeys['${widget.timelineFilter.name}::$photoId'];
    final ctx = activeKey?.currentContext;
    if (ctx == null) return null;
    final renderObj = ctx.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return null;
    final topLeft = renderObj.localToGlobal(Offset.zero);
    return topLeft & renderObj.size;
  }

  List<LibraryPhotoEntry> _entriesFor(TimelineFilter filter) {
    if (filter == widget.timelineFilter) {
      return widget.filteredEntries;
    }
    final resolver = widget.entriesForFilter;
    if (resolver != null) {
      return resolver(filter);
    }
    return const <LibraryPhotoEntry>[];
  }

  _MemoizedTimelinePage _memoizedPageFor(
    TimelineFilter filter,
    List<LibraryPhotoEntry> entries,
  ) {
    final cached = _pageCache[filter];
    if (cached != null && identical(cached.entriesRef, entries)) {
      return cached;
    }
    final map = <String, List<LibraryPhotoEntry>>{};
    final indexMap = <String, int>{};
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      indexMap[widget.compositeKeyFor(entry)] = i;
      map
          .putIfAbsent(entry.photo.dateLabel, () => <LibraryPhotoEntry>[])
          .add(entry);
    }
    final groups = map.entries
        .map((e) => (dateLabel: e.key, entries: e.value))
        .toList(growable: false);
    final next = _MemoizedTimelinePage(
      entriesRef: entries,
      groups: groups,
      indexMap: indexMap,
    );
    _pageCache[filter] = next;
    return next;
  }

  bool _handleVerticalScrollNotification(
    ScrollUpdateNotification notification,
    TimelineFilter pageFilter,
  ) {
    if (pageFilter != widget.timelineFilter) return false;
    if (notification.metrics.axis != Axis.vertical) return false;
    final pixels = notification.metrics.pixels;
    final delta = notification.scrollDelta ?? (pixels - _lastVerticalPixels);
    _lastVerticalPixels = pixels;
    widget.onScrollMetricsChanged?.call(delta, pixels);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final activeEntries = widget.filteredEntries;
    final gridColumns = widget.gridColumns;
    final isSelecting = widget.isSelecting;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 12, 0, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 10,
                      runSpacing: 8,
                      children: <Widget>[
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              '全部时光',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textScaler: MediaQuery.textScalerOf(
                                context,
                              ).clamp(maxScaleFactor: 1.35),
                              style: AppTheme.albumTitleStyle.copyWith(
                                fontSize: 28,
                                color: theme.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '共 ${activeEntries.length} 帧温柔瞬间',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.monoMetaStyle(
                                fontSize: 12,
                                letterSpacing: 0.2,
                                fontWeight: FontWeight.w400,
                                color: theme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            _SlidingColumnsSelector(
                              theme: theme,
                              gridColumns: gridColumns,
                              onChanged: widget.onGridColumnsChanged,
                            ),
                            const SizedBox(width: 8),
                            Builder(
                              builder: (context) {
                                final canSelect =
                                    activeEntries.isNotEmpty || isSelecting;
                                return SpringPressable(
                                  onTap: canSelect
                                      ? () {
                                          V3HapticsBridge.trigger('light_tap');
                                          widget.onToggleSelecting();
                                        }
                                      : null,
                                  borderRadius: 999,
                                  rippleColor: theme.accent,
                                  child: Opacity(
                                    opacity: canSelect ? 1.0 : 0.42,
                                    child: LiquidGlassContainer(
                                      theme: theme,
                                      borderRadius: 999,
                                      blurSigma: 0,
                                      enableBlur: false,
                                      fillColor: isSelecting
                                          ? theme.controlActiveBg
                                          : theme.glassFillElevated,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 7,
                                      ),
                                      child: Text(
                                        isSelecting ? '完成' : '选择',
                                        textScaler: MediaQuery.textScalerOf(
                                          context,
                                        ).clamp(maxScaleFactor: 1.2),
                                        style: ThemeTypography.metaStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                          color: isSelecting
                                              ? theme.controlActiveFg
                                              : theme.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                // 横向筛选胶囊条：随下方 PageView 滑动实时平滑插值色板并自动居中当前栏目
                ValueListenableBuilder<double>(
                  valueListenable: _filterPageValue,
                  builder: (context, pagePos, _) {
                    return SingleChildScrollView(
                      controller: _chipScrollCtrl,
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(
                        children: <Widget>[
                          for (int i = 0; i < TimelineFilter.values.length; i++)
                            Padding(
                              key: _filterChipKeys[TimelineFilter.values[i]],
                              padding: EdgeInsets.only(
                                right: i == TimelineFilter.values.length - 1
                                    ? 0
                                    : 6,
                              ),
                              child: _buildFilterChip(
                                context,
                                filter: TimelineFilter.values[i],
                                highlight: (1.0 - (pagePos - i).abs()).clamp(
                                  0.0,
                                  1.0,
                                ),
                                theme: theme,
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
        ),
        // 下方 6 栏目可左右跟手滑动 PageView（多选态自动锁定横滑防误触）
        Expanded(
          child: PageView.builder(
            key: const Key('timeline_filter_page_view'),
            controller: _filterPageCtrl,
            physics: isSelecting
                ? const NeverScrollableScrollPhysics()
                : const BouncingScrollPhysics(),
            onPageChanged: _handlePageChanged,
            itemCount: TimelineFilter.values.length,
            itemBuilder: (context, pageIndex) {
              final pageFilter = TimelineFilter.values[pageIndex];
              return _buildFilterPageBody(context, pageFilter);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildFilterChip(
    BuildContext context, {
    required TimelineFilter filter,
    required double highlight,
    required AdaptivePhotoTheme theme,
  }) {
    final Color bgColor = Color.lerp(
      theme.cardSurfaceBg,
      theme.controlActiveBg,
      highlight,
    )!;
    final Color borderColor = Color.lerp(
      theme.cardBorderColor,
      theme.controlActiveBg,
      highlight,
    )!;
    final Color textColor = Color.lerp(
      theme.textPrimary,
      theme.controlActiveFg,
      highlight,
    )!;

    return SpringPressable(
      key: Key('timeline_filter_${filter.name}'),
      onTap: () {
        if (widget.timelineFilter != filter) {
          V3HapticsBridge.trigger('light_tap');
          // 由父级回写 timelineFilter 后在 didUpdateWidget 单一路径驱动动画，避免双次启动竞态。
          widget.onFilterChanged(filter);
        }
      },
      borderRadius: 999,
      rippleColor: theme.accent,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: bgColor,
          border: Border.all(color: borderColor),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text(
            filter.label,
            style: ThemeTypography.metaStyle(
              fontSize: 11.8,
              // 稳定字重避免滑动横移时胶囊宽度抖动
              fontWeight: FontWeight.w500,
              color: textColor,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFilterPageBody(BuildContext context, TimelineFilter pageFilter) {
    final theme = widget.theme;
    final gridColumns = widget.gridColumns;
    final isSelecting = widget.isSelecting && pageFilter == widget.timelineFilter;
    final selectedCompositeKeys = widget.selectedCompositeKeys;
    final safeBottom = widget.safeBottom;

    final entries = _entriesFor(pageFilter);
    final memo = _memoizedPageFor(pageFilter, entries);
    final groups = memo.groups;
    final indexMap = memo.indexMap;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeTier = gridColumns <= 2
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (n) => _handleVerticalScrollNotification(n, pageFilter),
      child: CustomScrollView(
        key: PageStorageKey<String>('home_timeline_page_${pageFilter.name}'),
        scrollCacheExtent: const ScrollCacheExtent.viewport(1.0),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          if (groups.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              fillOverscroll: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(32, 0, 32, safeBottom + 76),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Icon(
                      switch (pageFilter) {
                        TimelineFilter.all => Icons.photo_outlined,
                        TimelineFilter.coupleTogether =>
                          Icons.people_outline_rounded,
                        TimelineFilter.motion => Icons.motion_photos_on_rounded,
                        TimelineFilter.still => Icons.photo_camera_outlined,
                        TimelineFilter.hearts ||
                        TimelineFilter.whispers => Icons.auto_awesome_outlined,
                      },
                      size: 42,
                      color: theme.textSecondary.withValues(alpha: 0.6),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      pageFilter == TimelineFilter.all
                          ? '还没有收入照片'
                          : '暂无符合「${pageFilter.label}」的照片',
                      textAlign: TextAlign.center,
                      style: AppTheme.chapterQuoteStyle.copyWith(
                        color: theme.textPrimary,
                      ),
                    ),
                    if (pageFilter == TimelineFilter.motion ||
                        pageFilter == TimelineFilter.still ||
                        pageFilter == TimelineFilter.coupleTogether) ...<Widget>[
                      const SizedBox(height: 6),
                      Text(
                        switch (pageFilter) {
                          TimelineFilter.coupleTogether =>
                            '离线智能识图完成分析后，双人同框照将自动汇聚于此',
                          TimelineFilter.motion =>
                            '导入实况照片或动图后，会动的瞬间将自动归类于此',
                          _ => '当前影集中尚未包含静态照片记录',
                        },
                        textAlign: TextAlign.center,
                        style: AppTheme.secondaryMetaStyle.copyWith(
                          fontSize: 12.5,
                          color: theme.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SpringPressable(
                      onTap: widget.onEmptyActionTap,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.controlActiveBg,
                        ),
                        child: Text(
                          pageFilter == TimelineFilter.all
                              ? '导入第一张照片'
                              : '查看全部照片',
                          style: TextStyle(
                            color: theme.controlActiveFg,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else ...<Widget>[
            for (final group in groups) ...<Widget>[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 9),
                  child: _TimelineDateSectionHeader(
                    dateLabel: group.dateLabel,
                    count: group.entries.length,
                    theme: theme,
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverGrid(
                  delegate: SliverChildBuilderDelegate(
                    (context, idx) {
                      final entry = group.entries[idx];
                      final cKey = widget.compositeKeyFor(entry);
                      final selected = selectedCompositeKeys.contains(cKey);
                      final provider = PhotoImageProviders.stillForTier(
                        entry.photo.assetPath,
                        tier: decodeTier,
                        logicalScreenWidth: screenWidth / gridColumns,
                        devicePixelRatio: dpr,
                        isAnimated: entry.photo.isAnimatedImage,
                      );
                      final hasWhisper = widget.interactionStore
                          .whispersFor(entry.photo)
                          .isNotEmpty;

                      final photoCard = Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          GalleryPhotoCard(
                            photo: entry.photo,
                            provider: provider,
                            theme: theme,
                            lightweight: true,
                            sourceKey: _keyForPhoto(pageFilter, entry.photo.id),
                            hiddenPhotoIdListenable: widget.hiddenSourcePhotoId,
                            borderRadius: gridColumns == 4
                                ? 8
                                : (gridColumns == 2 ? 10 : 11),
                            selectionMode: isSelecting,
                            isSelected: selected,
                            onTap: () {
                              if (isSelecting) {
                                V3HapticsBridge.trigger('light_tap');
                                widget.onToggleSelectEntry(cKey, selected);
                              } else {
                                final fullIdx = indexMap[cKey] ?? 0;
                                if (widget.onOpenPhotoWithRect != null) {
                                  widget.onOpenPhotoWithRect!(
                                    entries,
                                    fullIdx,
                                    _resolvePhotoRect,
                                  );
                                } else {
                                  widget.onOpenPhoto?.call(entries, fullIdx);
                                }
                              }
                            },
                            onLongPress: () {
                              V3HapticsBridge.trigger('light_tap');
                              widget.onStartSelectEntry(cKey);
                            },
                          ),
                          if (gridColumns <= 3 && !isSelecting)
                            Positioned(
                              right: 6,
                              bottom: 6,
                              child: ValueListenableBuilder<int>(
                                valueListenable: widget.interactionStore
                                    .extraHeartListenableFor(entry.photo.id),
                                builder: (context, extraHearts, _) {
                                  final totalHearts =
                                      entry.photo.initialHearts + extraHearts;
                                  if (!hasWhisper && totalHearts < 2) {
                                    return const SizedBox.shrink();
                                  }
                                  return IgnorePointer(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(999),
                                        color: AppTheme.warmScrimDark
                                            .withValues(alpha: 0.56),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: <Widget>[
                                          if (hasWhisper)
                                            const Icon(
                                              Icons.chat_bubble_outline_rounded,
                                              size: 9.5,
                                              color: Colors.white,
                                            ),
                                          if (hasWhisper && totalHearts >= 2)
                                            const SizedBox(width: 3),
                                          if (totalHearts >= 2)
                                            Icon(
                                              Icons.favorite_rounded,
                                              size: 9.5,
                                              color: theme.accent,
                                            ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                        ],
                      );

                      if (gridColumns == 2) {
                        final captionText =
                            entry.photo.caption.trim().isNotEmpty
                                ? entry.photo.caption.trim()
                                : entry.photo.location;
                        return Container(
                          padding: const EdgeInsets.fromLTRB(5, 5, 5, 6),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: theme.paperFrameBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: 0.7,
                            ),
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: theme.subtleShadowColor,
                                blurRadius: 10,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Expanded(child: photoCard),
                              const SizedBox(height: 5),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
                                child: Row(
                                  children: <Widget>[
                                    Text(
                                      entry.photo.timeLabel,
                                      style: ThemeTypography.monoMetaStyle(
                                        color: theme.accent,
                                        fontSize: 10,
                                        letterSpacing: 0.25,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    const SizedBox(width: 5),
                                    Expanded(
                                      child: Text(
                                        captionText,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.metaStyle(
                                          color: theme.textSecondary,
                                          fontSize: 10.5,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      return photoCard;
                    },
                    childCount: group.entries.length,
                  ),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: gridColumns,
                    crossAxisSpacing: gridColumns == 4 ? 5 : 8,
                    mainAxisSpacing: gridColumns == 4 ? 5 : 8,
                    childAspectRatio: gridColumns == 2 ? 0.84 : 1.0,
                  ),
                ),
              ),
            ],
            SliverToBoxAdapter(child: SizedBox(height: safeBottom + 104)),
          ],
        ],
      ),
    );
  }
}

class _MemoizedTimelinePage {
  const _MemoizedTimelinePage({
    required this.entriesRef,
    required this.groups,
    required this.indexMap,
  });

  final List<LibraryPhotoEntry> entriesRef;
  final List<({String dateLabel, List<LibraryPhotoEntry> entries})> groups;
  final Map<String, int> indexMap;
}

/// 顶部 `2列 | 3列 | 4列` 临界阻尼弹簧滑行胶囊选择器（与底部悬浮 Dock 同源丝滑手感）。
class _SlidingColumnsSelector extends StatefulWidget {
  const _SlidingColumnsSelector({
    required this.theme,
    required this.gridColumns,
    required this.onChanged,
  });

  final AdaptivePhotoTheme theme;
  final int gridColumns;
  final ValueChanged<int> onChanged;

  @override
  State<_SlidingColumnsSelector> createState() =>
      _SlidingColumnsSelectorState();
}

class _SlidingColumnsSelectorState extends State<_SlidingColumnsSelector>
    with SingleTickerProviderStateMixin {
  static const List<int> _options = <int>[2, 3, 4];
  static const SpringDescription _spring = SpringDescription(
    mass: 1.0,
    stiffness: 400.0,
    damping: 32.0,
  );

  late final AnimationController _ctrl;

  static double _indexFor(int cols) {
    final idx = _options.indexOf(cols);
    return (idx < 0 ? 1 : idx).toDouble();
  }

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController.unbounded(
      vsync: this,
      value: _indexFor(widget.gridColumns),
    );
  }

  @override
  void didUpdateWidget(covariant _SlidingColumnsSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.gridColumns != widget.gridColumns) {
      final target = _indexFor(widget.gridColumns);
      if (AppMotion.reduceMotionOf(context)) {
        _ctrl.stop();
        _ctrl.value = target;
      } else {
        _ctrl.animateWith(
          SpringSimulation(
            _spring,
            _ctrl.value,
            target,
            _ctrl.velocity.clamp(-6.0, 6.0),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.2);
    final double slotWidth = (36.0 * textScale).roundToDouble();
    final double slotHeight = (26.0 * textScale).roundToDouble();

    return LiquidGlassContainer(
      theme: theme,
      borderRadius: 999,
      blurSigma: 0,
      enableBlur: false,
      fillColor: theme.glassFillElevated,
      padding: const EdgeInsets.all(3),
      child: SizedBox(
        width: slotWidth * _options.length,
        height: slotHeight,
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (context, _) {
            final pos = _ctrl.value.clamp(-0.08, (_options.length - 1) + 0.08);
            final stretch = 1.0 + math.min(0.04, _ctrl.velocity.abs() * 0.005);
            return Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned(
                  left: 0,
                  top: 0,
                  width: slotWidth,
                  height: slotHeight,
                  child: IgnorePointer(
                    child: Transform.translate(
                      offset: Offset(pos * slotWidth, 0),
                      child: Transform.scale(
                        scaleX: stretch,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.controlActiveBg,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    for (int i = 0; i < _options.length; i++)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          final cols = _options[i];
                          if (widget.gridColumns != cols) {
                            V3HapticsBridge.trigger('light_tap');
                            widget.onChanged(cols);
                          }
                        },
                        child: SizedBox(
                          width: slotWidth,
                          height: slotHeight,
                          child: Center(
                            child: Text(
                              '${_options[i]}列',
                              textScaler: MediaQuery.textScalerOf(
                                context,
                              ).clamp(maxScaleFactor: 1.2),
                              style: ThemeTypography.metaStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                                color: Color.lerp(
                                  theme.textSecondary,
                                  theme.controlActiveFg,
                                  (1.0 - (pos - i).abs()).clamp(0.0, 1.0),
                                )!,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _TimelineDateSectionHeader extends StatelessWidget {
  const _TimelineDateSectionHeader({
    required this.dateLabel,
    required this.count,
    required this.theme,
  });

  final String dateLabel;
  final int count;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    final parts = dateLabel.split('.');
    final hasFullParts = parts.length == 3 && parts[0].length == 4;
    final monthDay = hasFullParts ? '${parts[1]}.${parts[2]}' : dateLabel;
    final yearPrefix = hasFullParts ? '${parts[0]} · ' : '';

    return Row(
      children: <Widget>[
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: theme.accent,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          monthDay,
          style: ThemeTypography.numeralStyle(
            color: theme.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Row(
            children: <Widget>[
              Flexible(
                child: Text(
                  '$yearPrefix$count 帧',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.monoMetaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.5,
                    letterSpacing: 0.25,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  height: 0.6,
                  color: theme.dividerColor,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
