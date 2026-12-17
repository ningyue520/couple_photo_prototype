import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/milestone_model.dart';
import '../models/time_capsule_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/milestone_timeline_service.dart';
import '../services/rituals_store.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/couple_anniversary_sheet.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/anniversary_book_export_sheet.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/perforated_stamp_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/wax_envelope_reveal_dialog.dart';
import 'photo_viewer_page.dart';

/// 以柔光景深转场打开「我们的里程碑」时光纵轴页。
Future<void> openLoveMilestonesPage(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  RitualsStore? ritualsStore,
  MediaImportService? mediaService,
  CoupleSpaceStore? coupleSpaceStore,
  VoidCallback? onOpenAnniversaries,
}) {
  return Navigator.of(context).push<void>(
    GalleryPageRoute<void>(
      builder: (_) => LoveMilestonesPage(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        ritualsStore: ritualsStore,
        mediaService: mediaService,
        coupleSpaceStore: coupleSpaceStore,
        onOpenAnniversaries: onOpenAnniversaries,
      ),
    ),
  );
}

/// V9.0-M4「我们的里程碑」极简时光纵轴与一键离屏高清纪念长卡页：
/// - 极净 60-30-10 纯色画布 + `Q1` 等宽大年份标尺 + `Q2` 光学细边双层柔影浮卡；
/// - 主体采用单一 `CustomScrollView` + `SliverList.builder`（零 `shrinkWrap`）；
/// - 严格隔离回收站、暗室与未启封时光胶囊，点击照片/已启封胶囊可一键重温；
/// - 一键离屏 `ui.PictureRecorder` + `Canvas` 绘制 `1080px` 宽、`<= 3200px` 高纯色长卡，
///   落盘 `cacheDir/shared_postcards/` 经文件路径通道保存或分享，彻底规避 OOM。
class LoveMilestonesPage extends StatefulWidget {
  const LoveMilestonesPage({
    super.key,
    required this.libraryStore,
    required this.interactionStore,
    this.ritualsStore,
    this.mediaService,
    this.coupleSpaceStore,
    this.onOpenAnniversaries,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore? ritualsStore;
  final MediaImportService? mediaService;
  final CoupleSpaceStore? coupleSpaceStore;
  final VoidCallback? onOpenAnniversaries;

  @override
  State<LoveMilestonesPage> createState() => _LoveMilestonesPageState();
}

class _LoveMilestonesPageState extends State<LoveMilestonesPage> {
  final ScrollController _timelineScrollController = ScrollController();
  bool _descending = true;
  int _ritualsRevision = 0;
  int _coupleRevision = 0;
  int? _selectedYearFilter;
  bool _opening = false;

  // 按 (libraryRevision, interactionRevision, ritualsVersion, coupleVersion) 记忆化节点、年份汇总、邮票精选与过滤行表，
  // 避免栈底被 interactionStore 选色唤醒或切年/排序时重复 O(N) 排序与遍历分配。
  int _cachedLibRev = -1;
  int _cachedInterRev = -1;
  int _cachedRitualsRev = -1;
  int _cachedCoupleRev = -1;
  Object? _cachedRitualsState;
  String _cachedTodayKey = '';
  List<LoveMilestoneNode> _cachedDescNodes = const <LoveMilestoneNode>[];
  List<LoveMilestoneNode>? _cachedAscNodes;
  List<({int year, int count})> _cachedDescYearSummaries =
      const <({int year, int count})>[];
  List<({int year, int count})>? _cachedAscYearSummaries;
  int _cachedPhotoNodeCount = 0;
  int _cachedCapsuleNodeCount = 0;
  String _cachedSpanText = '时光纵轴 · 自动收录重要时刻';
  bool? _cachedRowsDescending;
  List<_TimelineSliverRow> _cachedRows = const <_TimelineSliverRow>[];
  bool? _cachedViewDescending;
  int? _cachedViewYearFilter;
  bool _cachedViewValid = false;
  int? _cachedEffectiveYearFilter;
  List<LoveMilestoneNode> _cachedVisibleNodes = const <LoveMilestoneNode>[];
  List<LoveMilestoneNode> _cachedStampNodes = const <LoveMilestoneNode>[];
  List<_TimelineSliverRow> _cachedVisibleRows = const <_TimelineSliverRow>[];

  @override
  void initState() {
    super.initState();
    widget.libraryStore.addListener(_onStoreChanged);
    widget.interactionStore.addListener(_onStoreChanged);
    widget.ritualsStore?.addListener(_onRitualsChanged);
    widget.coupleSpaceStore?.addListener(_onCoupleChanged);
  }

  @override
  void didUpdateWidget(covariant LoveMilestonesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.libraryStore != widget.libraryStore) {
      oldWidget.libraryStore.removeListener(_onStoreChanged);
      widget.libraryStore.addListener(_onStoreChanged);
      _cachedLibRev = -1;
      _cachedViewValid = false;
    }
    if (oldWidget.interactionStore != widget.interactionStore) {
      oldWidget.interactionStore.removeListener(_onStoreChanged);
      widget.interactionStore.addListener(_onStoreChanged);
      _cachedInterRev = -1;
      _cachedViewValid = false;
    }
    if (oldWidget.ritualsStore != widget.ritualsStore) {
      oldWidget.ritualsStore?.removeListener(_onRitualsChanged);
      widget.ritualsStore?.addListener(_onRitualsChanged);
      _ritualsRevision++;
      _cachedRitualsRev = -1;
      _cachedViewValid = false;
    }
    if (oldWidget.coupleSpaceStore != widget.coupleSpaceStore) {
      oldWidget.coupleSpaceStore?.removeListener(_onCoupleChanged);
      widget.coupleSpaceStore?.addListener(_onCoupleChanged);
      _coupleRevision++;
      _cachedCoupleRev = -1;
      _cachedViewValid = false;
    }
  }

  @override
  void dispose() {
    _timelineScrollController.dispose();
    widget.libraryStore.removeListener(_onStoreChanged);
    widget.interactionStore.removeListener(_onStoreChanged);
    widget.ritualsStore?.removeListener(_onRitualsChanged);
    widget.coupleSpaceStore?.removeListener(_onCoupleChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onRitualsChanged() {
    _ritualsRevision++;
    if (mounted) {
      setState(() {});
    }
  }

  void _onCoupleChanged() {
    _coupleRevision++;
    if (mounted) {
      setState(() {});
    }
  }

  bool _isPhotoHiddenForMe(String photoId) {
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) return false;
    final canonical = coupleStore.mergeEngine.resolveCanonicalPhotoId(photoId);
    final rec = coupleStore.mergeEngine.photos[canonical];
    return rec != null &&
        rec.hiddenByMemberIds.contains(coupleStore.myMemberId);
  }

  List<LoveMilestoneNode> _filterHiddenMilestones(
    List<LoveMilestoneNode> rawNodes,
  ) {
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) {
      return rawNodes;
    }
    final filtered = <LoveMilestoneNode>[];
    for (final node in rawNodes) {
      final entry = node.photoEntry;
      if (entry == null || !_isPhotoHiddenForMe(entry.photo.id)) {
        filtered.add(node);
        continue;
      }
      switch (node.kind) {
        case MilestoneKind.firstPhoto:
        case MilestoneKind.photoCountMilestone:
        case MilestoneKind.firstCouplePhoto:
        case MilestoneKind.firstFootprintCity:
        case MilestoneKind.footprintCitiesMilestone:
        case MilestoneKind.firstVoiceNote:
          continue;
        case MilestoneKind.togetherDaysMilestone:
        case MilestoneKind.anniversaryMoment:
        case MilestoneKind.firstNewYear:
        case MilestoneKind.bucketVolume1Complete:
        case MilestoneKind.firstOpenedCapsule:
          filtered.add(
            LoveMilestoneNode(
              id: node.id,
              kind: node.kind,
              date: node.date,
              dateLabel: node.dateLabel,
              year: node.year,
              badgeLabel: node.badgeLabel,
              title: node.title,
              subtitle: node.kind == MilestoneKind.bucketVolume1Complete
                  ? node.subtitle
                  : '${node.dateLabel} · ${node.kind.categoryLabel}',
              capsule: node.capsule,
            ),
          );
      }
    }
    return List<LoveMilestoneNode>.unmodifiable(filtered);
  }

  void _scrollTimelineToTop() {
    if (!_timelineScrollController.hasClients) return;
    if (_timelineScrollController.offset <= 0.5) return;
    _timelineScrollController.jumpTo(0.0);
  }

  ({
    List<LoveMilestoneNode> nodes,
    List<({int year, int count})> yearSummaries,
    int? effectiveYearFilter,
    List<LoveMilestoneNode> visibleNodes,
    List<LoveMilestoneNode> stampNodes,
    List<_TimelineSliverRow> visibleRows,
    int photoNodeCount,
    int capsuleNodeCount,
    String spanText,
  })
  _resolveMemoizedTimeline() {
    final now = DateTime.now();
    final todayKey = '${now.year}-${now.month}-${now.day}';
    final int libRev = widget.libraryStore.libraryRevision;
    final int interRev = widget.interactionStore.interactionRevision;
    final Object? ritualsState = widget.ritualsStore?.state;
    final bool storeChanged =
        libRev != _cachedLibRev ||
        interRev != _cachedInterRev ||
        _ritualsRevision != _cachedRitualsRev ||
        _coupleRevision != _cachedCoupleRev ||
        !identical(ritualsState, _cachedRitualsState) ||
        todayKey != _cachedTodayKey;

    if (storeChanged) {
      _cachedDescNodes = _filterHiddenMilestones(
        MilestoneTimelineService.build(
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          ritualsStore: widget.ritualsStore,
          descending: true,
          now: now,
        ),
      );
      _cachedAscNodes = null;
      _cachedRowsDescending = null;
      _cachedViewValid = false;

      if (_cachedDescNodes.isEmpty) {
        _cachedDescYearSummaries = const <({int year, int count})>[];
        _cachedAscYearSummaries = const <({int year, int count})>[];
        _cachedPhotoNodeCount = 0;
        _cachedCapsuleNodeCount = 0;
        _cachedSpanText = '时光纵轴 · 自动收录重要时刻';
      } else {
        final countsByYear = <int, int>{};
        int earliestYear = _cachedDescNodes.first.year;
        int latestYear = _cachedDescNodes.first.year;
        int photoCount = 0;
        int capsuleCount = 0;
        for (final node in _cachedDescNodes) {
          countsByYear[node.year] = (countsByYear[node.year] ?? 0) + 1;
          if (node.year < earliestYear) earliestYear = node.year;
          if (node.year > latestYear) latestYear = node.year;
          if (node.hasPhoto) photoCount++;
          if (node.hasCapsule) capsuleCount++;
        }
        final sortedDescYears = countsByYear.keys.toList()
          ..sort((a, b) => b.compareTo(a));
        _cachedDescYearSummaries = List<({int year, int count})>.unmodifiable(
          <({int year, int count})>[
            for (final y in sortedDescYears)
              (year: y, count: countsByYear[y] ?? 0),
          ],
        );
        _cachedAscYearSummaries = null;
        _cachedPhotoNodeCount = photoCount;
        _cachedCapsuleNodeCount = capsuleCount;
        final String countLabel = _cachedDescNodes.length.toString().padLeft(
          2,
          '0',
        );
        _cachedSpanText = earliestYear == latestYear
            ? '$earliestYear · 共 $countLabel 个重要节点'
            : '$earliestYear–$latestYear · 共 $countLabel 个重要节点';
      }

      _cachedLibRev = libRev;
      _cachedInterRev = interRev;
      _cachedRitualsRev = _ritualsRevision;
      _cachedCoupleRev = _coupleRevision;
      _cachedRitualsState = ritualsState;
      _cachedTodayKey = todayKey;
    }

    final List<LoveMilestoneNode> nodes = _descending
        ? _cachedDescNodes
        : (_cachedAscNodes ??= List<LoveMilestoneNode>.unmodifiable(
            _cachedDescNodes.reversed,
          ));
    final List<({int year, int count})> yearSummaries = _descending
        ? _cachedDescYearSummaries
        : (_cachedAscYearSummaries ??=
              List<({int year, int count})>.unmodifiable(
                _cachedDescYearSummaries.reversed,
              ));

    if (_cachedRowsDescending != _descending) {
      _cachedRows = _buildFlattenedRows(nodes);
      _cachedRowsDescending = _descending;
      _cachedViewValid = false;
    }

    if (!_cachedViewValid ||
        _cachedViewDescending != _descending ||
        _cachedViewYearFilter != _selectedYearFilter) {
      final int? effectiveYearFilter =
          (_selectedYearFilter != null &&
              yearSummaries.any((e) => e.year == _selectedYearFilter))
          ? _selectedYearFilter
          : null;
      final List<LoveMilestoneNode> visibleNodes = effectiveYearFilter == null
          ? nodes
          : List<LoveMilestoneNode>.unmodifiable(
              nodes.where((n) => n.year == effectiveYearFilter),
            );
      final List<LoveMilestoneNode> stampNodes =
          List<LoveMilestoneNode>.unmodifiable(
            visibleNodes
                .where((n) => n.hasPhoto && n.photoEntry != null)
                .take(8),
          );
      final List<_TimelineSliverRow> visibleRows = effectiveYearFilter == null
          ? _cachedRows
          : _buildFlattenedRows(visibleNodes);

      _cachedEffectiveYearFilter = effectiveYearFilter;
      _cachedVisibleNodes = visibleNodes;
      _cachedStampNodes = stampNodes;
      _cachedVisibleRows = visibleRows;
      _cachedViewDescending = _descending;
      _cachedViewYearFilter = _selectedYearFilter;
      _cachedViewValid = true;
    }

    return (
      nodes: nodes,
      yearSummaries: yearSummaries,
      effectiveYearFilter: _cachedEffectiveYearFilter,
      visibleNodes: _cachedVisibleNodes,
      stampNodes: _cachedStampNodes,
      visibleRows: _cachedVisibleRows,
      photoNodeCount: _cachedPhotoNodeCount,
      capsuleNodeCount: _cachedCapsuleNodeCount,
      spanText: _cachedSpanText,
    );
  }

  AdaptivePhotoTheme _resolveTheme() {
    final themeId = widget.libraryStore.effectiveGalleryTheme();
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeId,
      ambientTintEnabled: false,
    );
  }

  void _toggleSortOrder() {
    unawaited(HapticsService.instance.trigger(HapticCue.glassSwitch));
    _scrollTimelineToTop();
    setState(() {
      _descending = !_descending;
    });
  }

  Future<void> _handleNodeTap(
    LoveMilestoneNode node,
    AdaptivePhotoTheme theme,
  ) async {
    if (_opening || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;

    final capsule = node.capsule;
    if (capsule != null && capsule.isOpened) {
      final ritualsStore = widget.ritualsStore;
      TimeCapsuleEntry targetCapsule = capsule;
      if (ritualsStore != null) {
        final latestCapsule = ritualsStore.timeCapsuleById(capsule.id);
        if (latestCapsule == null || !latestCapsule.isOpened) {
          GlassToast.show(
            context,
            '这封时光信已不在当前记录中',
            theme: theme,
            icon: Icons.mark_email_unread_outlined,
          );
          return;
        }
        targetCapsule = latestCapsule;
      }
      _opening = true;
      try {
        unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
        await showTimeCapsuleRevealExperience(
          context,
          theme: theme,
          capsule: targetCapsule,
          libraryStore: widget.libraryStore,
          ritualsStore: widget.ritualsStore,
          isReplay: false,
          skipEnvelopeToLetter: true,
          mediaService: widget.mediaService,
        );
      } finally {
        _opening = false;
      }
      return;
    }

    final entry = node.photoEntry;
    if (entry != null) {
      await _openPhotoEntry(entry, theme);
    }
  }

  Future<void> _openPhotoEntry(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    if (_opening || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;

    final trashedPhotoIds = <String>{
      for (final trash in widget.libraryStore.trashItems)
        for (final p in trash.allPhotos) p.id,
    };
    if (trashedPhotoIds.contains(entry.photo.id) ||
        _isPhotoHiddenForMe(entry.photo.id) ||
        MilestoneTimelineService.isForbiddenPrivatePath(
          entry.photo.assetPath,
        ) ||
        MilestoneTimelineService.isForbiddenPrivatePath(
          entry.photo.motionVideoPath,
        )) {
      GlassToast.show(
        context,
        '该照片已隐藏、移入回收站、私密暗室或已删除',
        theme: theme,
        icon: Icons.photo_outlined,
      );
      return;
    }

    // 实时核验目标照片仍在当前公开相册（支持跨相册移动），严禁回退过期快照或错开第 0 张
    var targetAlbum = widget.libraryStore.albumById(entry.album.albumId);
    if (targetAlbum == null ||
        !targetAlbum.photos.any((p) => p.id == entry.photo.id)) {
      targetAlbum = null;
      for (final album in widget.libraryStore.albums) {
        if (album.photos.any((p) => p.id == entry.photo.id)) {
          targetAlbum = album;
          break;
        }
      }
    }

    if (targetAlbum == null) {
      GlassToast.show(
        context,
        '该照片已移入回收站、私密暗室或已删除',
        theme: theme,
        icon: Icons.photo_outlined,
      );
      return;
    }

    final publicPhotos = targetAlbum.photos
        .where(
          (p) =>
              !trashedPhotoIds.contains(p.id) &&
              !_isPhotoHiddenForMe(p.id) &&
              !MilestoneTimelineService.isForbiddenPrivatePath(p.assetPath) &&
              !MilestoneTimelineService.isForbiddenPrivatePath(
                p.motionVideoPath,
              ),
        )
        .map((p) => LibraryPhotoEntry(album: targetAlbum!, photo: p))
        .toList(growable: false);

    final targetIdx = publicPhotos.indexWhere(
      (item) => item.photo.id == entry.photo.id,
    );
    if (targetIdx < 0) {
      GlassToast.show(
        context,
        '该照片已隐藏、移入回收站、私密暗室或已删除',
        theme: theme,
        icon: Icons.photo_outlined,
      );
      return;
    }

    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final double thumbDecodeWidth = math.min(screenWidth, 240.0);
    final thumbProviders = <String, ImageProvider>{
      for (final item in publicPhotos)
        item.photo.id: PhotoImageProviders.stillForTier(
          item.photo.assetPath,
          tier: PhotoDecodeTier.microGrid,
          logicalScreenWidth: thumbDecodeWidth,
          devicePixelRatio: dpr,
          isAnimated: item.photo.isAnimatedImage,
          sha256: item.photo.sha256,
        ),
    };

    _opening = true;
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => PhotoViewerPage(
            entries: publicPhotos,
            initialIndex: targetIdx,
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            thumbnailProviders: thumbProviders,
            ritualsStore: widget.ritualsStore,
            coupleSpaceStore: widget.coupleSpaceStore,
          ),
        ),
      );
    } finally {
      _opening = false;
    }
  }

  Future<void> _openExportPosterSheet(
    List<LoveMilestoneNode> nodes,
    AdaptivePhotoTheme theme,
  ) async {
    if (_opening || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    if (nodes.isEmpty) {
      GlassToast.show(
        context,
        '尚无里程碑节点，先收录第一帧回忆吧',
        theme: theme,
        icon: Icons.timeline_rounded,
      );
      return;
    }
    _opening = true;
    try {
      await showGalleryModalSheet<void>(
        context: context,
        theme: theme,
        showDragHandle: false,
        showFloatingClose: false,
        contentPadding: EdgeInsets.zero,
        maxHeightFactor: 0.90,
        presentation: GallerySheetPresentation.dialog,
        builder: (_) => _MilestonePosterExportSheet(
          bookOption: AnniversaryBookOption(
            library: widget.libraryStore,
            interactions: widget.interactionStore,
            rituals: widget.ritualsStore,
            couple: widget.coupleSpaceStore,
            theme: theme,
          ),
          initialThemeId: widget.libraryStore.effectiveGalleryTheme(),
          coupleLabel: widget.libraryStore.coupleLabel,
          togetherDays: widget.libraryStore.togetherDays,
          nodes: nodes,
          mediaService: widget.mediaService ?? MediaImportService.instance,
        ),
      );
    } finally {
      _opening = false;
    }
  }

  List<_TimelineSliverRow> _buildFlattenedRows(List<LoveMilestoneNode> nodes) {
    if (nodes.isEmpty) return const <_TimelineSliverRow>[];
    final rows = <_TimelineSliverRow>[];
    final yearCounts = <int, int>{};
    for (final node in nodes) {
      yearCounts[node.year] = (yearCounts[node.year] ?? 0) + 1;
    }

    int? activeYear;
    for (var i = 0; i < nodes.length; i++) {
      final node = nodes[i];
      final bool isYearStart = activeYear != node.year;
      if (isYearStart) {
        activeYear = node.year;
        rows.add(
          _YearHeaderSliverRow(
            year: node.year,
            nodeCount: yearCounts[node.year] ?? 1,
            isFirstSection: rows.isEmpty,
          ),
        );
      }
      final bool isLastInYear =
          i + 1 >= nodes.length || nodes[i + 1].year != node.year;
      rows.add(
        _MilestoneNodeSliverRow(
          node: node,
          isFirstInYear: isYearStart,
          isLastInYear: isLastInYear,
        ),
      );
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final theme = _resolveTheme();
    final spec = AppWindowSpec.of(context);
    final screenWidth = spec.width;
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool isTablet = spec.isTabletDevice;
    final bool isTabletLandscape = spec.useLeftNavRail;
    final bool isPhoneLandscape = spec.isPhoneLandscape;
    final bool isCompactHeight = spec.isCompactHeight;
    final bool isCompact = screenWidth <= 350;
    final double hPad = spec.horizontalPadding;
    final double stageMaxWidth = isTablet
        ? spec.contentMaxWidth
        : (isPhoneLandscape ? 640.0 : double.infinity);

    final memoized = _resolveMemoizedTimeline();
    final nodes = memoized.nodes;
    final yearSummaries = memoized.yearSummaries;
    final int? effectiveYearFilter = memoized.effectiveYearFilter;
    final List<LoveMilestoneNode> stampNodes = memoized.stampNodes;
    final List<_TimelineSliverRow> visibleRows = memoized.visibleRows;
    final int photoNodeCount = memoized.photoNodeCount;
    final int capsuleNodeCount = memoized.capsuleNodeCount;
    final String spanText = memoized.spanText;

    final double stampCardWidth = isTabletLandscape
        ? 204.0
        : (isTablet
              ? 204.0
              : ((isCompactHeight || isPhoneLandscape)
                    ? 164.0
                    : (screenWidth * 0.54).clamp(168.0, 224.0)));
    final double stampCardHeight = isTabletLandscape
        ? (spec.isShortTabletLandscape ? 222.0 : 268.0)
        : (isTablet
              ? 276.0
              : ((isCompactHeight || isPhoneLandscape)
                    ? 164.0
                    : (screenWidth <= 350 ? 256.0 : 276.0)));

    Widget buildTopToolbarRow({bool includeCompactTitle = false}) {
      return clampResponsiveTextScale(
        context: context,
        maxScale: 1.25,
        child: Row(
          children: <Widget>[
            GalleryBackButton(
              key: const Key('milestones_back_btn'),
              theme: theme,
              tooltip: '返回',
              onTap: () => Navigator.of(context).maybePop(),
            ),
            if (includeCompactTitle) ...<Widget>[
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '我们的里程碑',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.titleStyle(
                        color: theme.textPrimary,
                        fontSize: 17.5,
                        letterSpacing: theme.pack.titleLetterSpacing * 0.6,
                      ),
                    ),
                    Text(
                      spanText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        color: theme.textSecondary,
                        fontSize: 10.6,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
            ] else
              const Spacer(),
            Semantics(
              button: true,
              excludeSemantics: true,
              label: _descending ? '当前最新在上，点击切换正序' : '当前正序，点击切换最新在上',
              child: SpringPressable(
                key: const Key('milestones_sort_toggle_btn'),
                onTap: _toggleSortOrder,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                  child: Center(
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.cardSurfaceBg,
                        border: Border.all(
                          color: theme.cardBorderColor,
                          width: theme.cardBorderWidth,
                        ),
                      ),
                      child: Icon(
                        _descending ? Icons.south_rounded : Icons.north_rounded,
                        size: 16,
                        color: theme.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Semantics(
              button: true,
              excludeSemantics: true,
              label: '管理纪念日',
              child: Tooltip(
                message: '管理纪念日',
                child: SpringPressable(
                  key: const Key('milestones_manage_anniversaries_btn'),
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    if (widget.onOpenAnniversaries != null) {
                      widget.onOpenAnniversaries!();
                    } else {
                      unawaited(
                        showCoupleAnniversarySheet(
                          context,
                          libraryStore: widget.libraryStore,
                          theme: theme,
                          ritualsStore: widget.ritualsStore,
                          onOpenMilestones: () {},
                        ),
                      );
                    }
                  },
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    child: Center(
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.cardSurfaceBg,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Icon(
                          Icons.cake_outlined,
                          size: 16,
                          color: theme.accent,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: isCompact ? 132 : 168),
              child: Semantics(
                button: true,
                label: '导出长卡',
                child: SpringPressable(
                  key: const Key('milestones_export_poster_btn'),
                  onTap: () => _openExportPosterSheet(nodes, theme),
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 36),
                    padding: EdgeInsets.symmetric(
                      horizontal: isCompact ? 11 : 13,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: nodes.isEmpty
                          ? theme.cardSurfaceBg
                          : theme.controlActiveBg,
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: theme.cardBorderWidth,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.ios_share_rounded,
                          size: 14,
                          color: nodes.isEmpty
                              ? theme.textSecondary
                              : theme.controlActiveFg,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            '导出长卡',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.metaStyle(
                              color: nodes.isEmpty
                                  ? theme.textSecondary
                                  : theme.controlActiveFg,
                              fontSize: isCompact ? 11.4 : 12.2,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    Widget buildTabletLandscapeBody() {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppResponsiveStage(
            spec: spec,
            horizontalPadding: hPad,
            topPadding: 6,
            bottomPadding: 4,
            child: buildTopToolbarRow(),
          ),
          Expanded(
            child: AppResponsiveStage(
              spec: spec,
              horizontalPadding: hPad,
              child: Row(
                    key: const Key('milestones_tablet_landscape_split'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(
                        flex: 32,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: KeyedSubtree(
                            key: const Key('split_left_pane_top'),
                            child: SingleChildScrollView(
                              key: const PageStorageKey<String>(
                                'milestones_tablet_left_scroll',
                              ),
                              physics: const BouncingScrollPhysics(
                                parent: AlwaysScrollableScrollPhysics(),
                              ),
                              padding: EdgeInsets.only(
                                bottom: bottomPadding + 28,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  Container(
                                    key: const Key(
                                      'milestones_tablet_stats_card',
                                    ),
                                    padding: const EdgeInsets.all(18),
                                    decoration: BoxDecoration(
                                      color: theme.cardSurfaceBg,
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(
                                        color: theme.cardBorderColor,
                                        width: theme.cardBorderWidth,
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Text(
                                          '我们的里程碑',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.titleStyle(
                                            color: theme.textPrimary,
                                            fontSize: 24,
                                            letterSpacing:
                                                theme.pack.titleLetterSpacing *
                                                    0.8,
                                          ),
                                        ),
                                        const SizedBox(height: 5),
                                        Text(
                                          spanText,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.monoMetaStyle(
                                            color: theme.textSecondary,
                                            fontSize: 11.4,
                                            letterSpacing: 0.2,
                                          ),
                                        ),
                                        const SizedBox(height: 16),
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.end,
                                          children: <Widget>[
                                            Flexible(
                                              child: FittedBox(
                                                fit: BoxFit.scaleDown,
                                                alignment: Alignment.bottomLeft,
                                                child: Text(
                                                  nodes.length
                                                      .toString()
                                                      .padLeft(2, '0'),
                                                  maxLines: 1,
                                                  softWrap: false,
                                                  style: ThemeTypography
                                                      .displayNumeralStyle(
                                                    color: theme.accent,
                                                    fontSize: 34,
                                                  ),
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Flexible(
                                              child: Padding(
                                                padding: const EdgeInsets.only(
                                                  bottom: 5,
                                                ),
                                                child: FittedBox(
                                                  fit: BoxFit.scaleDown,
                                                  alignment:
                                                      Alignment.bottomLeft,
                                                  child: Text(
                                                    'NODES',
                                                    maxLines: 1,
                                                    softWrap: false,
                                                    style: ThemeTypography
                                                        .monoMetaStyle(
                                                      color:
                                                          theme.textSecondary,
                                                      fontSize: 10.5,
                                                      letterSpacing: 1.1,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 12),
                                        Container(
                                          height: 0.6,
                                          color: theme.dividerColor,
                                        ),
                                        const SizedBox(height: 12),
                                        Row(
                                          children: <Widget>[
                                            Expanded(
                                              child: _buildTabletStatMetric(
                                                label: '跨越年份',
                                                value: '${yearSummaries.length}',
                                                theme: theme,
                                              ),
                                            ),
                                            Expanded(
                                              child: _buildTabletStatMetric(
                                                label: '光影帧',
                                                value: '$photoNodeCount',
                                                theme: theme,
                                              ),
                                            ),
                                            Expanded(
                                              child: _buildTabletStatMetric(
                                                label: '时光信',
                                                value: '$capsuleNodeCount',
                                                theme: theme,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (yearSummaries.isNotEmpty) ...<Widget>[
                                    const SizedBox(height: 14),
                                    Container(
                                      key: const Key(
                                        'milestones_tablet_year_index',
                                      ),
                                      padding: const EdgeInsets.all(14),
                                      decoration: BoxDecoration(
                                        color: theme.cardSurfaceBg,
                                        borderRadius: BorderRadius.circular(20),
                                        border: Border.all(
                                          color: theme.cardBorderColor,
                                          width: theme.cardBorderWidth,
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: <Widget>[
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                            ),
                                            child: Text(
                                              '年份索引',
                                              style: ThemeTypography.metaStyle(
                                                color: theme.textSecondary,
                                                fontSize: 11.8,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          _buildYearIndexItem(
                                            label: '全部年份',
                                            count: nodes.length,
                                            selected:
                                                effectiveYearFilter == null,
                                            theme: theme,
                                            onTap: () {
                                              if (_selectedYearFilter != null) {
                                                unawaited(
                                                  HapticsService.instance
                                                      .trigger(
                                                    HapticCue.lightTap,
                                                  ),
                                                );
                                                _scrollTimelineToTop();
                                                setState(
                                                  () =>
                                                      _selectedYearFilter = null,
                                                );
                                              }
                                            },
                                          ),
                                          for (final item
                                              in yearSummaries) ...<Widget>[
                                            const SizedBox(height: 4),
                                            _buildYearIndexItem(
                                              label: '${item.year} 年',
                                              count: item.count,
                                              selected: effectiveYearFilter ==
                                                  item.year,
                                              theme: theme,
                                              onTap: () {
                                                unawaited(
                                                  HapticsService.instance
                                                      .trigger(
                                                    HapticCue.lightTap,
                                                  ),
                                                );
                                                _scrollTimelineToTop();
                                                setState(() {
                                                  _selectedYearFilter =
                                                      effectiveYearFilter ==
                                                              item.year
                                                          ? null
                                                          : item.year;
                                                });
                                              },
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        flex: 68,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: KeyedSubtree(
                            key: const Key('split_right_pane_top'),
                            child: CustomScrollView(
                              key: const PageStorageKey<String>(
                                'milestones_tablet_right_timeline_scroll',
                              ),
                              controller: _timelineScrollController,
                              scrollCacheExtent: spec.scrollCacheExtentSpec,
                              physics: const BouncingScrollPhysics(
                                parent: AlwaysScrollableScrollPhysics(),
                              ),
                              slivers: <Widget>[
                                if (stampNodes.isNotEmpty)
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.only(
                                        top: 0,
                                        bottom: 12,
                                      ),
                                      child: PerforatedStampStrip(
                                        nodes: stampNodes,
                                        theme: theme,
                                        cardWidth: stampCardWidth,
                                        cardHeight: stampCardHeight,
                                        dpr: dpr,
                                        horizontalPadding: 6.0,
                                        cardSpacing: 14,
                                        onTapNode: (node) =>
                                            _handleNodeTap(node, theme),
                                      ),
                                    ),
                                  ),
                                if (visibleRows.isEmpty)
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.only(
                                        top: 0,
                                        bottom: 32,
                                      ),
                                      child: _buildEmptyState(
                                        theme: theme,
                                        compact: false,
                                      ),
                                    ),
                                  )
                                else
                                  SliverList.builder(
                                    itemCount: visibleRows.length,
                                    itemBuilder: (context, index) {
                                      final row = visibleRows[index];
                                      return switch (row) {
                                        _YearHeaderSliverRow() =>
                                          _buildYearHeaderRow(
                                            row: row,
                                            theme: theme,
                                            compact: false,
                                            firstSectionTop:
                                                stampNodes.isNotEmpty
                                                ? 4.0
                                                : 0.0,
                                          ),
                                        _MilestoneNodeSliverRow() =>
                                          _buildMilestoneNodeRow(
                                            row: row,
                                            theme: theme,
                                            compact: false,
                                            screenWidth: screenWidth,
                                            dpr: dpr,
                                            enlargedThumb: true,
                                          ),
                                      };
                                    },
                                  ),
                                SliverToBoxAdapter(
                                  child: SizedBox(height: bottomPadding + 36),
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
            ],
          );
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: theme.statusBarIconBrightness,
        statusBarBrightness: theme.isLight ? Brightness.light : Brightness.dark,
        systemNavigationBarColor: theme.canvasBase,
        systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
      ),
      child: Scaffold(
        key: const Key('love_milestones_page'),
        backgroundColor: theme.canvasBase,
        body: SafeArea(
          bottom: false,
          child: isTabletLandscape
              ? buildTabletLandscapeBody()
              : CustomScrollView(
                  key: const PageStorageKey<String>(
                    'milestones_portrait_timeline_scroll',
                  ),
                  controller: _timelineScrollController,
                  scrollCacheExtent: spec.scrollCacheExtentSpec,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  slivers: <Widget>[
                    // 顶部极净刊头：统一 AppResponsiveStage 对齐左右边界；矮横屏压缩单行头释放时间线首屏
                    buildResponsiveStageSliver(
                      spec: spec,
                      maxWidth: stageMaxWidth,
                      horizontalPadding: hPad,
                      topPadding: isCompactHeight ? 4 : 6,
                      bottomPadding: isCompactHeight ? 6 : 14,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          buildTopToolbarRow(
                            includeCompactTitle: isCompactHeight,
                          ),
                          if (!isCompactHeight) ...<Widget>[
                            const SizedBox(height: 16),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: <Widget>[
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Text(
                                        '我们的里程碑',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.titleStyle(
                                          color: theme.textPrimary,
                                          fontSize: isCompact ? 22 : 26,
                                          letterSpacing:
                                              theme.pack.titleLetterSpacing *
                                              0.8,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        spanText,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.monoMetaStyle(
                                          color: theme.textSecondary,
                                          fontSize: isCompact ? 11.0 : 11.6,
                                          letterSpacing: 0.25,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (nodes.isNotEmpty) ...<Widget>[
                                  const SizedBox(width: 10),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Text(
                                        nodes.length.toString().padLeft(2, '0'),
                                        style: ThemeTypography
                                            .displayNumeralStyle(
                                          color: theme.accent,
                                          fontSize: isCompact ? 26 : 30,
                                        ),
                                      ),
                                      Text(
                                        'NODES',
                                        style: ThemeTypography.monoMetaStyle(
                                          color: theme.textSecondary,
                                          fontSize: 9.5,
                                          letterSpacing: 1.0,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 12),
                          ] else
                            const SizedBox(height: 6),
                          if (yearSummaries.length > 1 ||
                              effectiveYearFilter != null) ...<Widget>[
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(),
                              child: Row(
                                children: <Widget>[
                                  _buildPortraitYearPill(
                                    label: '全部年份',
                                    selected: effectiveYearFilter == null,
                                    theme: theme,
                                    onTap: () {
                                      if (_selectedYearFilter == null) {
                                        return;
                                      }
                                      unawaited(
                                        HapticsService.instance.trigger(
                                          HapticCue.lightTap,
                                        ),
                                      );
                                      _scrollTimelineToTop();
                                      setState(
                                        () => _selectedYearFilter = null,
                                      );
                                    },
                                  ),
                                  for (final item in yearSummaries) ...<Widget>[
                                    const SizedBox(width: 6),
                                    _buildPortraitYearPill(
                                      label: '${item.year} · ${item.count}',
                                      selected:
                                          effectiveYearFilter == item.year,
                                      theme: theme,
                                      onTap: () {
                                        unawaited(
                                          HapticsService.instance.trigger(
                                            HapticCue.lightTap,
                                          ),
                                        );
                                        _scrollTimelineToTop();
                                        setState(() {
                                          _selectedYearFilter =
                                              effectiveYearFilter == item.year
                                              ? null
                                              : item.year;
                                        });
                                      },
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            SizedBox(height: isCompactHeight ? 6 : 10),
                          ],
                          Container(
                            height: 0.6,
                            color: theme.dividerColor,
                          ),
                        ],
                      ),
                    ),

                    if (stampNodes.isNotEmpty)
                      buildResponsiveStageSliver(
                        spec: spec,
                        maxWidth: stageMaxWidth,
                        horizontalPadding: 0,
                        topPadding: isCompactHeight ? 0 : 4,
                        bottomPadding: isCompactHeight ? 4 : 14,
                        child: PerforatedStampStrip(
                          nodes: stampNodes,
                          theme: theme,
                          cardWidth: stampCardWidth,
                          cardHeight: stampCardHeight,
                          dpr: dpr,
                          horizontalPadding: hPad,
                          cardSpacing: isCompact ? 12 : 14,
                          onTapNode: (node) => _handleNodeTap(node, theme),
                        ),
                      ),

                    if (visibleRows.isEmpty)
                      buildResponsiveStageSliver(
                        spec: spec,
                        maxWidth: stageMaxWidth,
                        horizontalPadding: hPad,
                        topPadding: 24,
                        bottomPadding: 32,
                        child: _buildEmptyState(
                          theme: theme,
                          compact: isCompact,
                        ),
                      )
                    else
                      buildResponsiveStageSliverWrapper(
                        spec: spec,
                        maxWidth: stageMaxWidth,
                        horizontalPadding: hPad,
                        sliver: SliverList.builder(
                          itemCount: visibleRows.length,
                          itemBuilder: (context, index) {
                            final row = visibleRows[index];
                            return switch (row) {
                              _YearHeaderSliverRow() => _buildYearHeaderRow(
                                row: row,
                                theme: theme,
                                compact: isCompact,
                              ),
                              _MilestoneNodeSliverRow() =>
                                _buildMilestoneNodeRow(
                                  row: row,
                                  theme: theme,
                                  compact: isCompact,
                                  screenWidth: screenWidth,
                                  dpr: dpr,
                                ),
                            };
                          },
                        ),
                      ),

                    SliverToBoxAdapter(
                      child: SizedBox(height: bottomPadding + 36),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildPortraitYearPill({
    required String label,
    required bool selected,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: selected ? theme.controlActiveBg : theme.cardSurfaceBg,
            border: Border.all(
              color: selected ? theme.controlActiveBg : theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: ThemeTypography.monoMetaStyle(
              color: selected ? theme.controlActiveFg : theme.textSecondary,
              fontSize: 11.2,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabletStatMetric({
    required String label,
    required String value,
    required AdaptivePhotoTheme theme,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          value,
          style: ThemeTypography.numeralStyle(
            color: theme.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.metaStyle(
            color: theme.textSecondary,
            fontSize: 10.8,
          ),
        ),
      ],
    );
  }

  Widget _buildYearIndexItem({
    required String label,
    required int count,
    required bool selected,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      label: '$label，$count 个节点',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: selected ? theme.accentSoft : Colors.transparent,
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: selected ? theme.accent : theme.textPrimary,
                    fontSize: 12.6,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              Text(
                count.toString().padLeft(2, '0'),
                style: ThemeTypography.monoMetaStyle(
                  color: selected ? theme.accent : theme.textSecondary,
                  fontSize: 11.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState({
    required AdaptivePhotoTheme theme,
    required bool compact,
  }) {
    return OpticalSurfaceCard(
      key: const Key('milestones_empty_state'),
      theme: theme,
      compact: true,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 18 : 24,
        vertical: compact ? 28 : 36,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: theme.accentSoft,
            ),
            child: Icon(
              Icons.timeline_rounded,
              size: 22,
              color: theme.accent,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '时光纵轴静候第一帧',
            textAlign: TextAlign.center,
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '导入第一张合照、设下纪念日或启封时光信后，这里会安静为你串联每一个值得铭记的节点。',
            textAlign: TextAlign.center,
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12.6,
              height: 1.55,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildYearHeaderRow({
    required _YearHeaderSliverRow row,
    required AdaptivePhotoTheme theme,
    required bool compact,
    double firstSectionTop = 4.0,
  }) {
    final year = Text(
      row.year.toString(),
      style: ThemeTypography.displayNumeralStyle(
        color: theme.textPrimary,
        fontSize: compact ? 24 : 28,
        letterSpacing: -0.4,
      ),
    );
    final count = Text(
      '${row.nodeCount.toString().padLeft(2, '0')} 节点',
      style: ThemeTypography.monoMetaStyle(
        color: theme.textSecondary,
        fontSize: 11,
      ),
    );
    return Padding(
      padding: EdgeInsets.only(
        top: row.isFirstSection ? firstSectionTop : 18,
        bottom: 10,
      ),
      child: MediaQuery.textScalerOf(context).scale(11) > 13.75
          ? Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              children: [year, count],
            )
          : Row(
              children: [
                year,
                const SizedBox(width: 10),
                Expanded(child: Container(height: 0.6, color: theme.dividerColor)),
                const SizedBox(width: 10),
                count,
              ],
            ),
    );
  }
  Widget _buildMilestoneNodeRow({
    required _MilestoneNodeSliverRow row,
    required AdaptivePhotoTheme theme,
    required bool compact,
    required double screenWidth,
    required double dpr,
    bool enlargedThumb = false,
  }) {
    final node = row.node;
    final bool canOpen = node.hasCapsule || node.hasPhoto;
    final double cardRadius = (theme.cardRadius - 4).clamp(12.0, 20.0);
    final double railWidth = compact ? 20.0 : 24.0;
    final double lineCenterX = railWidth * 0.5;
    final double thumbSize = compact ? 52.0 : (enlargedThumb ? 72.0 : 62.0);

    final bool isSingleInYear = row.isFirstInYear && row.isLastInYear;

    return Stack(
      children: <Widget>[
        // 纵轴细线（覆盖行间 12dp 缝隙消除断裂，单节点不画多余断尾线）
        if (!isSingleInYear)
          Positioned(
            left: lineCenterX - 0.3,
            top: row.isFirstInYear ? 22.5 : 0.0,
            bottom: row.isLastInYear ? null : 0.0,
            height: row.isLastInYear ? 22.5 : null,
            width: 0.6,
            child: DecoratedBox(
              decoration: BoxDecoration(color: theme.dividerColor),
            ),
          ),
        // 纵轴节点圆点
        Positioned(
          left: lineCenterX - 4.5,
          top: 18,
          child: Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: theme.accent,
              border: Border.all(
                color: theme.canvasBase,
                width: 1.8,
              ),
            ),
          ),
        ),
        // 右侧极净纯色卡片（底边距归入内部使纵轴细线自然衔接下一节点）
        Padding(
          padding: EdgeInsets.fromLTRB(
            railWidth + (compact ? 6 : 8),
            0,
            0,
            row.isLastInYear ? 6 : 12,
          ),
          child: RepaintBoundary(
              child: SpringPressable(
                key: Key('milestone_node_${node.id}'),
                onTap: canOpen ? () => _handleNodeTap(node, theme) : null,
                borderRadius: cardRadius,
                pressedScale: 0.985,
                rippleColor: theme.accent,
                child: OpticalRimOverlay(
                  theme: theme,
                  borderRadius: cardRadius,
                  inset: theme.cardBorderWidth,
                  child: Container(
                    padding: EdgeInsets.fromLTRB(
                      compact ? 12 : 14,
                      12,
                      compact ? 12 : 14,
                      12,
                    ),
                    decoration: BoxDecoration(
                      color: theme.cardSurfaceBg,
                      borderRadius: BorderRadius.circular(cardRadius),
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: theme.cardBorderWidth,
                      ),
                      boxShadow: theme.opticalCardShadows(compact: true),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: <Widget>[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: theme.accentSoft,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                node.badgeLabel,
                                style: ThemeTypography.monoMetaStyle(
                                  color: theme.accent,
                                  fontSize: 10.4,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.4,
                                ),
                              ),
                            ),
                            Text(
                              node.dateLabel,
                              style: ThemeTypography.monoMetaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.2,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Text(
                                    node.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.sectionHeadingStyle(
                                      color: theme.textPrimary,
                                      fontSize: compact ? 14.2 : 15.0,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    node.subtitle,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.editorialCaptionStyle(
                                      color: theme.textSecondary,
                                      fontSize: compact ? 11.6 : 12.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (node.photoEntry != null) ...<Widget>[
                              const SizedBox(width: 10),
                              _buildNodeThumbnail(
                                entry: node.photoEntry!,
                                size: thumbSize,
                                theme: theme,
                                screenWidth: screenWidth,
                                dpr: dpr,
                              ),
                            ] else if (node.capsule != null) ...<Widget>[
                              const SizedBox(width: 10),
                              _buildCapsuleBadgeThumb(
                                capsule: node.capsule!,
                                size: thumbSize,
                                theme: theme,
                              ),
                            ],
                          ],
                        ),
                        if (canOpen) ...<Widget>[
                          const SizedBox(height: 8),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Flexible(
                                child: Text(
                                  node.hasCapsule ? '重读这封时光信' : '重温这一帧',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textSecondary,
                                    fontSize: 11.0,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 14,
                                color: theme.textSecondary,
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
  }

  Widget _buildNodeThumbnail({
    required LibraryPhotoEntry entry,
    required double size,
    required AdaptivePhotoTheme theme,
    required double screenWidth,
    required double dpr,
  }) {
    final provider = PhotoImageProviders.stillForTier(
      entry.photo.assetPath,
      tier: PhotoDecodeTier.microGrid,
      logicalScreenWidth: size,
      devicePixelRatio: dpr,
      isAnimated: entry.photo.isAnimatedImage,
      sha256: entry.photo.sha256,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: size,
        height: size,
        color: theme.surfaceSecondary,
        child: Image(
          image: provider,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, _, _) => Icon(
            Icons.photo_outlined,
            size: 20,
            color: theme.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildCapsuleBadgeThumb({
    required TimeCapsuleEntry capsule,
    required double size,
    required AdaptivePhotoTheme theme,
  }) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: theme.surfaceSecondary,
        border: Border.all(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      child: Icon(
        Icons.mark_email_read_outlined,
        size: 22,
        color: theme.isLight
            ? capsule.sealStyle.waxShadow
            : capsule.sealStyle.emblemColor,
      ),
    );
  }
}

sealed class _TimelineSliverRow {
  const _TimelineSliverRow();
}

class _YearHeaderSliverRow extends _TimelineSliverRow {
  const _YearHeaderSliverRow({
    required this.year,
    required this.nodeCount,
    required this.isFirstSection,
  });

  final int year;
  final int nodeCount;
  final bool isFirstSection;
}

class _MilestoneNodeSliverRow extends _TimelineSliverRow {
  const _MilestoneNodeSliverRow({
    required this.node,
    required this.isFirstInYear,
    required this.isLastInYear,
  });

  final LoveMilestoneNode node;
  final bool isFirstInYear;
  final bool isLastInYear;
}

/// 底部纯色纪念长卡导出确认面板（6 套纯色皮肤一键切换 + 离屏 Canvas 写盘保存/分享）。
class _MilestonePosterExportSheet extends StatefulWidget {
  const _MilestonePosterExportSheet({
    required this.bookOption,
    required this.initialThemeId,
    required this.coupleLabel,
    required this.togetherDays,
    required this.nodes,
    required this.mediaService,
  });

  final Widget bookOption;
  final GalleryThemeId initialThemeId;
  final String coupleLabel;
  final int? togetherDays;
  final List<LoveMilestoneNode> nodes;
  final MediaImportService mediaService;

  @override
  State<_MilestonePosterExportSheet> createState() =>
      _MilestonePosterExportSheetState();
}

class _MilestonePosterExportSheetState
    extends State<_MilestonePosterExportSheet> {
  late GalleryThemeId _selectedThemeId;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _selectedThemeId = widget.initialThemeId;
  }

  AdaptivePhotoTheme get _sheetTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: _selectedThemeId,
    ambientTintEnabled: false,
  );

  Future<void> _runExport({required bool share}) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    String? tempPath;
    var handedToShare = false;
    var shouldAutoClose = false;
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      final rendered = await MilestonePosterRenderer.renderToTempPng(
        nodes: widget.nodes,
        coupleLabel: widget.coupleLabel,
        togetherDays: widget.togetherDays,
        themePack: GalleryThemePack.of(_selectedThemeId),
      );
      tempPath = rendered?.filePath;
      if (!mounted) return;
      if (tempPath == null || tempPath.isEmpty) {
        GlassToast.show(
          context,
          '生成里程碑长卡失败，请稍后重试',
          theme: _sheetTheme,
          icon: Icons.error_outline_rounded,
        );
        return;
      }

      final fileName =
          'withyou_milestones_${DateTime.now().millisecondsSinceEpoch}.png';
      if (share) {
        handedToShare = true;
      }
      final result = share
          ? await widget.mediaService.shareFile(
              tempPath,
              mimeType: 'image/png',
              fileName: fileName,
              text: '${widget.coupleLabel} · 我们的里程碑',
            )
          : await widget.mediaService.saveFileToGallery(
              tempPath,
              displayName: fileName,
              mimeType: 'image/png',
            );
      if (share && !result.ok) {
        handedToShare = false;
      }
      if (!mounted) return;

      if (result.ok) {
        unawaited(HapticsService.instance.trigger(HapticCue.polaroidDrop));
        GlassToast.show(
          context,
          share
              ? '已调起系统分享里程碑长卡'
              : '里程碑长卡已保存至 ${result.label ?? '系统相册'}',
          theme: _sheetTheme,
          icon: Icons.check_circle_outline_rounded,
        );
        shouldAutoClose = true;
      } else {
        GlassToast.show(
          context,
          share ? '打开分享面板失败，请稍后重试' : '保存长卡失败，请检查相册权限',
          theme: _sheetTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (_) {
      handedToShare = false;
      if (mounted) {
        GlassToast.show(
          context,
          '导出纪念长卡异常，请稍后重试',
          theme: _sheetTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (!handedToShare && tempPath != null) {
        try {
          final file = File(tempPath);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      }
      if (mounted) {
        setState(() => _exporting = false);
        if (shouldAutoClose && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop();
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = _sheetTheme;
    final size = MediaQuery.sizeOf(context);
    final double mediaH = size.height;
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final bool compact = size.width <= 350;
    final bool compactHeight = mediaH < 520.0;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(context);
    final featured = MilestonePosterRenderer.selectFeaturedNodes(widget.nodes);

    // 宿主 GalleryModalSheet 已提供圆角外壳、描边、SafeArea 与高度上限，绝不二次套娃或压死矮屏高度。
    return PopScope(
      canPop: !_exporting,
      child: Container(
        key: const Key('milestones_export_sheet'),
        color: theme.canvasBase,
        padding: EdgeInsets.fromLTRB(
          isDesktopModal ? 20 : 18,
          compactHeight ? 10 : (isDesktopModal ? 16 : 12),
          isDesktopModal ? 20 : 18,
          isDesktopModal
              ? 18
              : (bottomPadding > 0 ? bottomPadding + 10 : (compactHeight ? 12 : 16)),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (!isDesktopModal) ...<Widget>[
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(99),
                      color: theme.textSecondary.withValues(alpha: 0.28),
                    ),
                  ),
                ),
                SizedBox(height: compactHeight ? 8 : 12),
              ],
              clampResponsiveTextScale(
                context: context,
                maxScale: 1.25,
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '导出纯色纪念长卡',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 15.5,
                        ),
                      ),
                    ),
                    Semantics(
                      button: true,
                      enabled: !_exporting,
                      excludeSemantics: true,
                      label: '关闭导出面板',
                      child: SpringPressable(
                        onTap: _exporting
                            ? null
                            : () {
                                if (ModalRoute.of(context)?.isCurrent != true) {
                                  return;
                                }
                                Navigator.of(context).maybePop();
                              },
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
                            child: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.surfaceSecondary,
                              ),
                              child: Icon(
                                Icons.close_rounded,
                                size: 16,
                                color: theme.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            SizedBox(height: compactHeight ? 6 : 10),
            Flexible(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (!_exporting) widget.bookOption,
                    // 精简长卡概览预览卡
                    OpticalSurfaceCard(
                      theme: theme,
                      compact: true,
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            'MILESTONES · 1080PX POSTER',
                            style: ThemeTypography.monoMetaStyle(
                              color: theme.accent,
                              fontSize: 10.2,
                              letterSpacing: 0.8,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${widget.coupleLabel} · 我们的里程碑',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.sectionHeadingStyle(
                              color: theme.textPrimary,
                              fontSize: 14.5,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '精选 ${featured.length} / ${widget.nodes.length} 个重要节点 · 离线高清直出，不含回收站与暗室照片',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: theme.textSecondary,
                              fontSize: 11.6,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '选择长卡底纸色',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.6,
                      ),
                    ),
                    const SizedBox(height: 8),
                    clampResponsiveTextScale(
                      context: context,
                      maxScale: 1.25,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: GalleryThemePack.all
                            .map((pack) {
                              final selected = pack.id == _selectedThemeId;
                              return SpringPressable(
                                onTap: _exporting
                                    ? null
                                    : () => setState(
                                        () => _selectedThemeId = pack.id,
                                      ),
                                borderRadius: 999,
                                rippleColor: theme.accent,
                                child: Container(
                                  constraints: const BoxConstraints(
                                    minHeight: 32,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: selected
                                        ? theme.controlActiveBg
                                        : theme.cardSurfaceBg,
                                    border: Border.all(
                                      color: selected
                                          ? theme.controlActiveBg
                                          : theme.cardBorderColor,
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Container(
                                        width: 11,
                                        height: 11,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: pack.canvasBase,
                                          border: Border.all(
                                            color:
                                                pack.canvasBase
                                                            .computeLuminance() >
                                                        0.65
                                                    ? const Color(0x331F1C19)
                                                    : const Color(0x33FFFFFF),
                                            width: 0.9,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        pack.id.label,
                                        style: ThemeTypography.metaStyle(
                                          color: selected
                                              ? theme.controlActiveFg
                                              : theme.textPrimary,
                                          fontSize: 11.4,
                                          fontWeight: selected
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            })
                            .toList(growable: false),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            clampResponsiveTextScale(
              context: context,
              maxScale: 1.25,
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: SpringPressable(
                      key: const Key('milestones_poster_save_btn'),
                      onTap: _exporting
                          ? null
                          : () => _runExport(share: false),
                      borderRadius: 14,
                      rippleColor: theme.accent,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          color: theme.controlActiveBg,
                        ),
                        child: Text(
                          _exporting ? '生成中…' : '保存到相册',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: theme.controlActiveFg,
                            fontSize: compact ? 13.0 : 13.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SpringPressable(
                      key: const Key('milestones_poster_share_btn'),
                      onTap: _exporting
                          ? null
                          : () => _runExport(share: true),
                      borderRadius: 14,
                      rippleColor: theme.accent,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          color: theme.cardSurfaceBg,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Text(
                          _exporting ? '准备中…' : '分享长卡',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: theme.textPrimary,
                            fontSize: compact ? 13.0 : 13.8,
                            fontWeight: FontWeight.w600,
                          ),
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
    ),
    );
  }
}

/// 离屏 `ui.PictureRecorder` + `Canvas` 纪念长卡渲染器（固定安全宽 `1080px`，控高 `<= 3200px`，零 OOM）。
class MilestonePosterRenderer {
  const MilestonePosterRenderer._();

  static const int posterWidth = 1080;
  static const int maxPosterHeight = 3200;
  static const int maxExportNodes = 12;

  /// 若节点超过 12 个，保首保尾均匀精选最多 12 个代表性节点，严控成图高度 <= 3200px。
  static List<LoveMilestoneNode> selectFeaturedNodes(
    List<LoveMilestoneNode> nodes, {
    int limit = maxExportNodes,
  }) {
    if (nodes.length <= limit) {
      return List<LoveMilestoneNode>.unmodifiable(nodes);
    }
    if (limit <= 1) {
      return <LoveMilestoneNode>[nodes.first];
    }
    final picked = <LoveMilestoneNode>[];
    final usedIndices = <int>{};
    for (var i = 0; i < limit; i++) {
      final rawIdx = (i * (nodes.length - 1) / (limit - 1)).round().clamp(
        0,
        nodes.length - 1,
      );
      if (usedIndices.add(rawIdx)) {
        picked.add(nodes[rawIdx]);
      }
    }
    return List<LoveMilestoneNode>.unmodifiable(picked);
  }

  /// 离屏绘制阳光桌面纯色纪念长卡并写盘至 `shared_postcards/` 临时 PNG 文件。
  static Future<({String filePath, int width, int height})?> renderToTempPng({
    required List<LoveMilestoneNode> nodes,
    required String coupleLabel,
    required GalleryThemePack themePack,
    int? togetherDays,
  }) async {
    final featured = selectFeaturedNodes(nodes);
    if (featured.isEmpty) return null;

    const double width = 1080.0;
    const double padX = 68.0;
    const double headerHeight = 290.0;
    const double footerHeight = 148.0;
    const double itemGap = 22.0;

    final int count = featured.length;
    final double availableForCards =
        maxPosterHeight - headerHeight - footerHeight - itemGap * (count - 1);
    final double cardHeight = (availableForCards / count)
        .floorToDouble()
        .clamp(156.0, 206.0);
    final int totalHeight = math.min(
      maxPosterHeight,
      (headerHeight + count * cardHeight + (count - 1) * itemGap + footerHeight)
          .ceil(),
    );

    // 预解码少量低分辨率公开缩略图（严格拦截暗室路径并在 finally 全部 dispose）
    final decodedThumbs = <String, ui.Image>{};
    try {
      for (final node in featured) {
        final photo = node.photoEntry?.photo;
        if (photo == null) continue;
        if (MilestoneTimelineService.isForbiddenPrivatePath(photo.assetPath)) {
          continue;
        }
        if (decodedThumbs.containsKey(photo.id)) continue;
        final img = await _decodeSafeThumb(photo.assetPath, maxEdge: 220);
        if (img != null) {
          decodedThumbs[photo.id] = img;
        }
      }

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(
        recorder,
        Rect.fromLTWH(0, 0, width, totalHeight.toDouble()),
      );

      // 1. 纯色画布底面
      canvas.drawRect(
        Rect.fromLTWH(0, 0, width, totalHeight.toDouble()),
        Paint()..color = themePack.canvasBase,
      );

      // 2. 顶部极净刊头
      _paintText(
        canvas,
        text: 'MILESTONES · OUR TIMELINE',
        style: ThemeTypography.monoMetaStyle(
          color: themePack.accent,
          fontSize: 20,
          letterSpacing: 2.2,
          fontWeight: FontWeight.w600,
        ),
        offset: const Offset(padX, 68),
        maxWidth: width - padX * 2 - 140,
      );

      _paintText(
        canvas,
        text: '我们的里程碑',
        style: ThemeTypography.titleStyle(
          color: themePack.textPrimary,
          fontSize: 54,
          letterSpacing: 1.0,
        ),
        offset: const Offset(padX, 108),
        maxWidth: width - padX * 2 - 140,
      );

      final subLine = togetherDays != null
          ? '$coupleLabel · 相伴第 $togetherDays 天'
          : '$coupleLabel · 珍藏时光纵轴';
      _paintText(
        canvas,
        text: subLine,
        style: ThemeTypography.metaStyle(
          color: themePack.textSecondary,
          fontSize: 24,
        ),
        offset: const Offset(padX, 184),
        maxWidth: width - padX * 2 - 150,
      );

      // 右上角等宽节点数徽记
      final countPainter = TextPainter(
        text: TextSpan(
          text: nodes.length.toString().padLeft(2, '0'),
          style: ThemeTypography.displayNumeralStyle(
            color: themePack.accent,
            fontSize: 64,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      );
      try {
        countPainter.layout();
        countPainter.paint(
          canvas,
          Offset(width - padX - countPainter.width, 96),
        );
      } finally {
        countPainter.dispose();
      }
      final countCapPainter = TextPainter(
        text: TextSpan(
          text: 'NODES',
          style: ThemeTypography.monoMetaStyle(
            color: themePack.textSecondary,
            fontSize: 16,
            letterSpacing: 2.0,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      );
      try {
        countCapPainter.layout();
        countCapPainter.paint(
          canvas,
          Offset(width - padX - countCapPainter.width, 168),
        );
      } finally {
        countCapPainter.dispose();
      }

      // 刊头下 1.2px 细线
      final rulePaint = Paint()
        ..color = themePack.cardBorder
        ..strokeWidth = 1.4;
      canvas.drawLine(
        const Offset(padX, 244),
        const Offset(width - padX, 244),
        rulePaint,
      );

      // 3. 纵轴连线与节点纯色卡片
      const double railX = padX + 18.0;
      const double cardLeft = padX + 54.0;
      final double cardWidth = width - cardLeft - padX;
      final double firstDotY = headerHeight + 48.0;
      final double lastDotY =
          headerHeight + (count - 1) * (cardHeight + itemGap) + 48.0;

      if (count > 1) {
        canvas.drawLine(
          Offset(railX, firstDotY),
          Offset(railX, lastDotY),
          Paint()
            ..color = themePack.cardBorder
            ..strokeWidth = 2.0,
        );
      }

      for (var i = 0; i < count; i++) {
        final node = featured[i];
        final double cardTop = headerHeight + i * (cardHeight + itemGap);
        final double dotY = cardTop + 48.0;

        // 轴点（外环留白 + 内心主色）
        canvas.drawCircle(
          Offset(railX, dotY),
          11.0,
          Paint()..color = themePack.canvasBase,
        );
        canvas.drawCircle(
          Offset(railX, dotY),
          7.0,
          Paint()..color = themePack.accent,
        );

        final cardRect = Rect.fromLTWH(cardLeft, cardTop, cardWidth, cardHeight);
        final cardRRect = RRect.fromRectAndRadius(
          cardRect,
          const Radius.circular(26),
        );

        // 轻柔偏移影
        if (themePack.shadowStrength > 0.01) {
          canvas.drawRRect(
            cardRRect.shift(const Offset(0, 6)),
            Paint()
              ..color = themePack.opticalShadowInk.withValues(
                alpha: themePack.isDark ? 0.24 : 0.06,
              )
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
          );
        }

        // 纯色卡片填充 + 光学细描边
        canvas.drawRRect(cardRRect, Paint()..color = themePack.cardSurface);
        canvas.drawRRect(
          cardRRect,
          Paint()
            ..color = themePack.cardBorder
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );

        final ui.Image? thumb = node.photoEntry != null
            ? decodedThumbs[node.photoEntry!.photo.id]
            : null;
        final double thumbSide = (cardHeight - 44.0).clamp(108.0, 146.0);
        final double textMaxWidth = thumb != null
            ? cardWidth - 56 - thumbSide - 24
            : cardWidth - 56;

        // 微标胶囊 + 日期
        final badgeStyle = ThemeTypography.monoMetaStyle(
          color: themePack.accent,
          fontSize: 18,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.8,
        );
        final badgePainter = TextPainter(
          text: TextSpan(text: node.badgeLabel, style: badgeStyle),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        );
        late final RRect badgeRect;
        try {
          badgePainter.layout();
          badgeRect = RRect.fromRectAndRadius(
            Rect.fromLTWH(
              cardLeft + 28,
              cardTop + 22,
              badgePainter.width + 20,
              32,
            ),
            const Radius.circular(8),
          );
          canvas.drawRRect(
            badgeRect,
            Paint()
              ..color = themePack.accent.withValues(
                alpha: themePack.isDark ? 0.22 : 0.12,
              ),
          );
          badgePainter.paint(canvas, Offset(cardLeft + 38, cardTop + 27));
        } finally {
          badgePainter.dispose();
        }

        _paintText(
          canvas,
          text: node.dateLabel,
          style: ThemeTypography.monoMetaStyle(
            color: themePack.textSecondary,
            fontSize: 20,
          ),
          offset: Offset(badgeRect.right + 16, cardTop + 26),
          maxWidth: math.max(80, textMaxWidth - badgeRect.width - 16),
        );

        // 标题与副标
        _paintText(
          canvas,
          text: node.title,
          style: ThemeTypography.sectionHeadingStyle(
            color: themePack.textPrimary,
            fontSize: 30,
          ),
          offset: Offset(cardLeft + 28, cardTop + 66),
          maxWidth: textMaxWidth,
          maxLines: 1,
        );

        _paintText(
          canvas,
          text: node.subtitle,
          style: ThemeTypography.editorialCaptionStyle(
            color: themePack.textSecondary,
            fontSize: 21,
            height: 1.35,
          ),
          offset: Offset(cardLeft + 28, cardTop + 112),
          maxWidth: textMaxWidth,
          maxLines: 2,
        );

        // 右侧圆角裁切实景缩略照
        if (thumb != null) {
          final dstRect = Rect.fromLTWH(
            cardRect.right - 24 - thumbSide,
            cardTop + (cardHeight - thumbSide) * 0.5,
            thumbSide,
            thumbSide,
          );
          _paintCoverRoundedImage(canvas, thumb, dstRect, radius: 18);
        }
      }

      // 4. 底部极净落款
      final footerY = totalHeight - 86.0;
      canvas.drawLine(
        Offset(padX, footerY - 24),
        Offset(width - padX, footerY - 24),
        rulePaint,
      );
      _paintText(
        canvas,
        text: '与你同框 · 离线珍藏',
        style: ThemeTypography.metaStyle(
          color: themePack.textSecondary,
          fontSize: 20,
        ),
        offset: Offset(padX, footerY),
        maxWidth: 460,
      );

      final todayLabel = LoveMilestoneNode.formatDateLabel(DateTime.now());
      final datePainter = TextPainter(
        text: TextSpan(
          text: todayLabel,
          style: ThemeTypography.monoMetaStyle(
            color: themePack.textSecondary,
            fontSize: 20,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      );
      try {
        datePainter.layout();
        datePainter.paint(
          canvas,
          Offset(width - padX - datePainter.width, footerY),
        );
      } finally {
        datePainter.dispose();
      }

      final picture = recorder.endRecording();
      ui.Image? image;
      Uint8List? bytes;
      try {
        image = await picture.toImage(posterWidth, totalHeight);
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        bytes = byteData?.buffer.asUint8List();
      } finally {
        image?.dispose();
        picture.dispose();
      }
      if (bytes == null || bytes.isEmpty) return null;

      final dir =
          await MediaImportService.instance.resolveExportCacheDirectory();
      unawaited(_pruneStaleSharedExports(dir));
      final ts = DateTime.now().millisecondsSinceEpoch;
      final outFile = File(
        '${dir.path}${Platform.pathSeparator}withyou_milestones_$ts.png',
      );
      await outFile.writeAsBytes(bytes, flush: true);
      return (filePath: outFile.path, width: posterWidth, height: totalHeight);
    } finally {
      for (final img in decodedThumbs.values) {
        img.dispose();
      }
    }
  }

  static Future<void> _pruneStaleSharedExports(Directory dir) async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(minutes: 10));
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entity.delete().catchError((Object _) => entity);
        }
      }
    } catch (_) {}
  }

  static void _paintText(
    Canvas canvas, {
    required String text,
    required TextStyle style,
    required Offset offset,
    required double maxWidth,
    int maxLines = 1,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: '…',
    );
    try {
      painter.layout(maxWidth: maxWidth.clamp(1.0, double.infinity));
      painter.paint(canvas, offset);
    } finally {
      painter.dispose();
    }
  }

  static void _paintCoverRoundedImage(
    Canvas canvas,
    ui.Image image,
    Rect dst, {
    required double radius,
  }) {
    final double srcW = image.width.toDouble();
    final double srcH = image.height.toDouble();
    if (srcW <= 0 || srcH <= 0) return;

    final double srcRatio = srcW / srcH;
    final double dstRatio = dst.width / dst.height;
    Rect src;
    if (srcRatio > dstRatio) {
      final double cropW = srcH * dstRatio;
      src = Rect.fromLTWH((srcW - cropW) * 0.5, 0, cropW, srcH);
    } else {
      final double cropH = srcW / dstRatio;
      src = Rect.fromLTWH(0, (srcH - cropH) * 0.5, srcW, cropH);
    }

    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(dst, Radius.circular(radius)));
    canvas.drawImageRect(
      image,
      src,
      dst,
      Paint()..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
  }

  static Future<ui.Image?> _decodeSafeThumb(
    String path, {
    required int maxEdge,
  }) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      if (path.startsWith('assets/')) {
        try {
          buffer = await ui.ImmutableBuffer.fromAsset(path);
        } catch (_) {
          final data = await rootBundle.load(path);
          buffer = await ui.ImmutableBuffer.fromUint8List(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          );
        }
      } else {
        final file = File(path);
        if (!await file.exists()) return null;
        if (await file.length() <= 0) return null;
        buffer = await ui.ImmutableBuffer.fromFilePath(path);
      }

      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final srcW = descriptor.width;
      final srcH = descriptor.height;
      int? targetW;
      int? targetH;
      if (srcW > 0 && srcH > 0) {
        final scale = math.min(1.0, maxEdge / math.max(srcW, srcH));
        if (scale < 1.0) {
          targetW = math.max(1, (srcW * scale).round());
          targetH = math.max(1, (srcH * scale).round());
        }
      }
      codec = await descriptor.instantiateCodec(
        targetWidth: targetW,
        targetHeight: targetH,
      );
      final frame = await codec.getNextFrame();
      return frame.image;
    } catch (_) {
      return null;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}
