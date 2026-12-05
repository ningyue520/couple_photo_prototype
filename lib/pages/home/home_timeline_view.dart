import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/album_library_store.dart';
import '../../services/memory_interaction_store.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/gallery_photo_card.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';
import 'home_types.dart';

/// 首页「全部时光」照片时间流视图（支持筛选、2/3/4 列切换与多选归类）。
class HomeTimelineView extends StatefulWidget {
  const HomeTimelineView({
    super.key,
    this.scrollController,
    required this.theme,
    required this.interactionStore,
    required this.filteredEntries,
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
  ScrollController? _ownedScrollCtrl;
  double _lastPixels = 0.0;

  ScrollController get _effectiveScrollCtrl =>
      widget.scrollController ?? (_ownedScrollCtrl ??= ScrollController());

  @override
  void initState() {
    super.initState();
    _effectiveScrollCtrl.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant HomeTimelineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      (oldWidget.scrollController ?? _ownedScrollCtrl)?.removeListener(
        _onScroll,
      );
      if (widget.scrollController != null) {
        _ownedScrollCtrl?.dispose();
        _ownedScrollCtrl = null;
      }
      _effectiveScrollCtrl.addListener(_onScroll);
    }
  }

  @override
  void dispose() {
    _effectiveScrollCtrl.removeListener(_onScroll);
    _ownedScrollCtrl?.dispose();
    _ownedScrollCtrl = null;
    super.dispose();
  }

  void _onScroll() {
    final ctrl = _effectiveScrollCtrl;
    if (!ctrl.hasClients) return;
    final pixels = ctrl.position.pixels;
    final delta = pixels - _lastPixels;
    _lastPixels = pixels;
    widget.onScrollMetricsChanged?.call(delta, pixels);
  }

  GlobalKey _keyForPhoto(String photoId) {
    final external = widget.keyForPhotoId;
    if (external != null) {
      return external(photoId);
    }
    return _ownedPhotoKeys.putIfAbsent(photoId, GlobalKey.new);
  }

  Rect? _resolvePhotoRect(String photoId) {
    final key = _ownedPhotoKeys[photoId];
    final ctx = key?.currentContext;
    if (ctx == null) return null;
    final renderObj = ctx.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return null;
    final topLeft = renderObj.localToGlobal(Offset.zero);
    return topLeft & renderObj.size;
  }

  List<({String dateLabel, List<LibraryPhotoEntry> entries})> _groupByDate(
    List<LibraryPhotoEntry> entries,
  ) {
    final map = <String, List<LibraryPhotoEntry>>{};
    for (final entry in entries) {
      map
          .putIfAbsent(entry.photo.dateLabel, () => <LibraryPhotoEntry>[])
          .add(entry);
    }
    return map.entries
        .map((e) => (dateLabel: e.key, entries: e.value))
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final filteredEntries = widget.filteredEntries;
    final gridColumns = widget.gridColumns;
    final timelineFilter = widget.timelineFilter;
    final isSelecting = widget.isSelecting;
    final selectedCompositeKeys = widget.selectedCompositeKeys;
    final safeBottom = widget.safeBottom;

    final groups = _groupByDate(filteredEntries);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeTier = gridColumns <= 2
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    final indexMap = <String, int>{};
    for (var i = 0; i < filteredEntries.length; i++) {
      indexMap[widget.compositeKeyFor(filteredEntries[i])] = i;
    }

    return CustomScrollView(
      key: const PageStorageKey<String>('home_timeline_tab'),
      controller: _effectiveScrollCtrl,
      scrollCacheExtent: const ScrollCacheExtent.viewport(1.0),
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: SafeArea(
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
                                '共 ${filteredEntries.length} 帧温柔瞬间',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.secondaryMetaStyle.copyWith(
                                  fontSize: 12,
                                  color: theme.textSecondary,
                                ),
                              ),
                            ],
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              LiquidGlassContainer(
                                theme: theme,
                                borderRadius: 999,
                                blurSigma: 0,
                                enableBlur: false,
                                fillColor: theme.glassFillElevated,
                                padding: const EdgeInsets.all(3),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <int>[2, 3, 4].map((cols) {
                                    final active = gridColumns == cols;
                                    return GestureDetector(
                                      onTap: () {
                                        if (gridColumns != cols) {
                                          V3HapticsBridge.trigger('light_tap');
                                          widget.onGridColumnsChanged(cols);
                                        }
                                      },
                                      child: AnimatedContainer(
                                        duration: const Duration(
                                          milliseconds: 220,
                                        ),
                                        curve: Curves.easeOutCubic,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 5,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          color: active
                                              ? theme.controlActiveBg
                                              : Colors.transparent,
                                        ),
                                        child: Text(
                                          '$cols列',
                                          textScaler: MediaQuery.textScalerOf(
                                            context,
                                          ).clamp(maxScaleFactor: 1.2),
                                          style: ThemeTypography.metaStyle(
                                            fontSize: 11.5,
                                            fontWeight: active
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                            color: active
                                                ? theme.controlActiveFg
                                                : theme.textSecondary,
                                          ),
                                        ),
                                      ),
                                    );
                                  }).toList(growable: false),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Builder(
                                builder: (context) {
                                  final canSelect =
                                      filteredEntries.isNotEmpty || isSelecting;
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
                                            fontSize: 12.5,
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
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Row(
                      children: <Widget>[
                        for (int i = 0; i < TimelineFilter.values.length; i++)
                          Padding(
                            padding: EdgeInsets.only(
                              right: i == TimelineFilter.values.length - 1
                                  ? 0
                                  : 6,
                            ),
                            child: Builder(
                              builder: (context) {
                                final filter = TimelineFilter.values[i];
                                final active = timelineFilter == filter;
                                return SpringPressable(
                                  key: Key('timeline_filter_${filter.name}'),
                                  onTap: () {
                                    if (timelineFilter != filter) {
                                      V3HapticsBridge.trigger('light_tap');
                                      widget.onFilterChanged(filter);
                                    }
                                  },
                                  borderRadius: 999,
                                  rippleColor: theme.accent,
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 220),
                                    curve: Curves.easeOutCubic,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      color: active
                                          ? theme.controlActiveBg
                                          : theme.cardSurfaceBg,
                                      border: Border.all(
                                        color: active
                                            ? theme.controlActiveBg
                                            : theme.cardBorderColor,
                                      ),
                                    ),
                                    child: Text(
                                      filter.label,
                                      style: ThemeTypography.metaStyle(
                                        fontSize: 11.8,
                                        fontWeight: active
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                        color: active
                                            ? theme.controlActiveFg
                                            : theme.textPrimary,
                                      ),
                                    ),
                                  ),
                                );
                              },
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
                    switch (timelineFilter) {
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
                    timelineFilter == TimelineFilter.all
                        ? '还没有收入照片'
                        : '暂无符合「${timelineFilter.label}」的照片',
                    textAlign: TextAlign.center,
                    style: AppTheme.chapterQuoteStyle.copyWith(
                      color: theme.textPrimary,
                    ),
                  ),
                  if (timelineFilter == TimelineFilter.motion ||
                      timelineFilter == TimelineFilter.still ||
                      timelineFilter == TimelineFilter.coupleTogether) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      switch (timelineFilter) {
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
                        timelineFilter == TimelineFilter.all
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
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 9),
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
                          sourceKey: _keyForPhoto(entry.photo.id),
                          hiddenPhotoIdListenable: widget.hiddenSourcePhotoId,
                          borderRadius: gridColumns == 4 ? 8 : (gridColumns == 2 ? 10 : 11),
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
                                  filteredEntries,
                                  fullIdx,
                                  _resolvePhotoRect,
                                );
                              } else {
                                widget.onOpenPhoto?.call(
                                  filteredEntries,
                                  fullIdx,
                                );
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
                      final captionText = entry.photo.caption.trim().isNotEmpty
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
                              padding: const EdgeInsets.symmetric(horizontal: 3),
                              child: Row(
                                children: <Widget>[
                                  Text(
                                    entry.photo.timeLabel,
                                    style: ThemeTypography.metaStyle(
                                      color: theme.accent,
                                      fontSize: 10,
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
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.5,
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
