import 'private_photo_share_choice.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/offline_geo_catalog.dart';
import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../models/vision_cluster_model.dart';
import '../pages/motion_moments_page.dart';
import '../pages/vision_cluster_page.dart';
import '../services/album_library_store.dart';
import '../services/favorite_photo_query.dart';
import '../utils/photo_edit_actions.dart';
import '../services/memory_interaction_store.dart';
import '../services/offline_vision_service.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../utils/offline_pinyin_helper.dart';
import 'app_responsive_stage.dart';
import 'gallery_modal_sheet.dart';
import 'gallery_page_route.dart';
import 'inline_phrase_filter_bar.dart';
import 'optical_surface_card.dart';
import 'postcard_export_sheet.dart';
import 'spring_pressable.dart';
import 'v124/v124_mutual_favorites_and_share_panel.dart';

import '../pages/editorial_collage_studio_page.dart';
import '../services/media_import_service.dart';
import 'album_action_sheets.dart';
import 'glass_toast.dart';

part 'search/memory_search_catalog.dart';
part 'search/memory_search_rows.dart';
part 'search/memory_search_grid.dart';
part 'search/memory_search_batch_dock.dart';

/// V11.5 全局回忆搜索面板（自然语活字筛选句 + 7 色莫兰迪极净瘦身版）：
/// - 搜索输入框下方集成中文自然语活字筛选句（年份 × 地点 × 瞬间维度，单点整枚胶囊即展开清爽贴靠候选列表）；
/// - 完整保留全离线中文全拼 / 首字母 / 中英混合容错搜索 + 命中原字实时高亮 + SQLite WAL/FTS；
/// - 删去与自然语重复的 5 枚多维胶囊与第二个重置钮，仅保留紧凑一行 7 枚莫兰迪/自然主色调圆点（`initialColorToneKey`）与空态画面卡片；
/// - 双端自适应：平板（`AppWindowSpec >= 600dp`）宽幅居中精装画廊浮窗 + 动态 3~4 列匹配照片网格，手机保持底部弹层 + 紧凑列表。
Future<void> showMemorySearchSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required AdaptivePhotoTheme theme,
  required ValueChanged<AlbumModel> onOpenAlbum,
  required void Function(List<LibraryPhotoEntry> entries, int index)
  onOpenPhoto,
  VoidCallback? onOpenMotionMoments,
  String? initialColorToneKey,
  CoupleSpaceStore? coupleSpaceStore,
}) {
  V3HapticsBridge.trigger('light_tap');
  final AppWindowSpec windowSpec = AppWindowSpec.of(context);
  if (windowSpec.isTabletDevice) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Color barrierColor = theme.pack.opticalShadowInk.withValues(
      alpha: theme.isLight ? 0.32 : 0.50,
    );
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '回忆检索',
      barrierColor: barrierColor,
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 240),
      pageBuilder: (dialogCtx, _, _) {
        return _TabletWideSearchDialogContainer(
          key: const Key('memory_search_modal_sheet'),
          theme: theme,
          child: _MemorySearchSheetBody(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            coupleSpaceStore: coupleSpaceStore,
            theme: theme,
            onOpenAlbum: onOpenAlbum,
            onOpenPhoto: onOpenPhoto,
            onOpenMotionMoments: onOpenMotionMoments,
            initialColorToneKey: initialColorToneKey,
            isTabletWide: true,
          ),
        );
      },
      transitionBuilder: (ctx, animation, _, child) {
        if (reduceMotion) return child;
        return _TabletSearchDialogTransition(
          animation: animation,
          child: child,
        );
      },
    );
  }

  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    sheetKey: const Key('memory_search_modal_sheet'),
    contentPadding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
    maxHeightFactor: 0.90,
    builder: (sheetCtx) {
      return _MemorySearchSheetBody(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        coupleSpaceStore: coupleSpaceStore,
        theme: theme,
        onOpenAlbum: onOpenAlbum,
        onOpenPhoto: onOpenPhoto,
        onOpenMotionMoments: onOpenMotionMoments,
        initialColorToneKey: initialColorToneKey,
        isTabletWide: false,
      );
    },
  );
}

class _TabletSearchDialogTransition extends StatefulWidget {
  const _TabletSearchDialogTransition({
    required this.animation,
    required this.child,
  });

  final Animation<double> animation;
  final Widget child;

  @override
  State<_TabletSearchDialogTransition> createState() =>
      _TabletSearchDialogTransitionState();
}

class _TabletSearchDialogTransitionState
    extends State<_TabletSearchDialogTransition> {
  static final Animatable<double> _scaleTween = Tween<double>(
    begin: 0.965,
    end: 1.0,
  );

  late CurvedAnimation _curved;
  late Animation<double> _scale;

  void _initAnimations(Animation<double> parent) {
    _curved = CurvedAnimation(
      parent: parent,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _scale = _scaleTween.animate(_curved);
  }

  @override
  void initState() {
    super.initState();
    _initAnimations(widget.animation);
  }

  @override
  void didUpdateWidget(covariant _TabletSearchDialogTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _curved.dispose();
      _initAnimations(widget.animation);
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _curved,
      child: ScaleTransition(scale: _scale, child: widget.child),
    );
  }
}

class _TabletWideSearchDialogContainer extends StatelessWidget {
  const _TabletWideSearchDialogContainer({
    super.key,
    required this.theme,
    required this.child,
  });

  final AdaptivePhotoTheme theme;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final double horizontalMargin = screenSize.width >= 960.0 ? 36.0 : 20.0;
    final double verticalMargin = screenSize.height >= 700.0 ? 28.0 : 16.0;
    final double maxW = math.min(
      980.0,
      math.max(320.0, screenSize.width - horizontalMargin * 2),
    );
    final double availableH = math.max(
      180.0,
      screenSize.height - keyboardInset - verticalMargin * 2,
    );
    final double maxH = math.min(
      availableH,
      math.max(180.0, (screenSize.height - keyboardInset) * 0.94),
    );
    const double radius = 26.0;

    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: '回忆检索',
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalMargin,
          verticalMargin,
          horizontalMargin,
          verticalMargin + keyboardInset,
        ),
        child: MediaQuery.removeViewInsets(
          context: context,
          removeBottom: true,
          child: Center(
            child: RepaintBoundary(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxW, maxHeight: maxH),
                child: Container(
                  decoration: BoxDecoration(
                    color: theme.canvasBase,
                    borderRadius: BorderRadius.circular(radius),
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: 0.6,
                    ),
                    boxShadow: theme.pack.opticalCardShadows(elevation: 1.25),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(radius),
                    child: OpticalRimOverlay(
                      theme: theme,
                      borderRadius: radius,
                      strokeWidth: 0.65,
                      child: Material(
                        type: MaterialType.transparency,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            screenSize.width >= 900.0 ? 26 : 18,
                            14,
                            screenSize.width >= 900.0 ? 26 : 18,
                            14,
                          ),
                          child: child,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MemorySearchSheetBody extends StatefulWidget {
  const _MemorySearchSheetBody({
    required this.libraryStore,
    required this.interactionStore,
    required this.theme,
    required this.onOpenAlbum,
    required this.onOpenPhoto,
    required this.isTabletWide,
    this.coupleSpaceStore,
    this.onOpenMotionMoments,
    this.initialColorToneKey,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final CoupleSpaceStore? coupleSpaceStore;
  final AdaptivePhotoTheme theme;
  final ValueChanged<AlbumModel> onOpenAlbum;
  final void Function(List<LibraryPhotoEntry> entries, int index) onOpenPhoto;
  final VoidCallback? onOpenMotionMoments;
  final String? initialColorToneKey;
  final bool isTabletWide;

  @override
  State<_MemorySearchSheetBody> createState() => _MemorySearchSheetBodyState();
}

class _MemorySearchSheetBodyState extends State<_MemorySearchSheetBody> {
  final TextEditingController _queryCtrl = TextEditingController();
  final _selected = <String>{};
  bool _batchBusy = false;
  void _applyState(VoidCallback action) => setState(action);
  Timer? _queryDebounce;
  FavoritePhotoQuery? _favoriteQuery;
  CoupleSpaceStore? _ownedSoloSpaceStore;
  V124HeartFilterScope? _favoriteScope;
  String _query = '';
  int _queryGeneration = 0;
  String _nativeMatchesForQuery = '';
  List<SearchIndexMatch> _nativeMatches = const <SearchIndexMatch>[];
  late PhotoSearchFilter _filter;
  InlinePhraseFilter _phraseFilter = InlinePhraseFilter.empty;
  Map<String, List<ExchangeDiaryEntry>> _sharedSearchDiary = const {};

  // 按 libraryRevision / 配对态 / 本机隐藏集缓存单遍公开照片、自然语目录、视觉聚落、快捷标签、动态照片与主色调计数，避免键盘弹出期间重复扫描。
  int _cachedLibRev = -1;
  bool _cachedIsPaired = false;
  Set<String> _cachedTrashedIds = const <String>{};
  Set<String> _cachedHiddenIds = const <String>{};
  List<LibraryPhotoEntry> _cachedPublicEntries = const <LibraryPhotoEntry>[];
  InlinePhraseCatalog _cachedPhraseCatalog = InlinePhraseCatalog.empty;
  Map<VisionCategory, List<LibraryPhotoEntry>> _cachedClusterMap =
      const <VisionCategory, List<LibraryPhotoEntry>>{};
  List<({VisionCategory category, List<LibraryPhotoEntry> entries})>
  _cachedNonEmptyClusters =
      const <({VisionCategory category, List<LibraryPhotoEntry> entries})>[];
  List<String> _cachedQuickTags = const <String>[];
  List<({String city, int count})> _cachedCities =
      const <({String city, int count})>[];
  bool _cityPickerExpanded = false;
  List<LibraryPhotoEntry> _cachedMotionEntries = const <LibraryPhotoEntry>[];
  Map<PhotoColorTone, int> _cachedColorToneCounts =
      const <PhotoColorTone, int>{};

  bool get _isPaired => widget.coupleSpaceStore?.isPaired ?? false;

  static bool _sameStringSet(Set<String> a, Set<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final id in a) {
      if (!b.contains(id)) return false;
    }
    return true;
  }

  Set<String> _collectHiddenPhotoIdsForMe() {
    final CoupleSpaceStore? space = widget.coupleSpaceStore;
    if (space == null) return const <String>{};
    final String myId = space.myMemberId.trim();
    if (myId.isEmpty) return const <String>{};
    final hidden = <String>{};
    for (final record in space.mergeEngine.photos.values) {
      if (record.hiddenByMemberIds.contains(myId)) {
        if (record.photoId.isNotEmpty) {
          hidden.add(record.photoId);
        }
        hidden.addAll(record.aliasPhotoIds);
      }
    }
    return hidden;
  }

  bool _isPhotoHiddenForMe(String photoId, {Set<String>? hiddenIds}) {
    final Set<String> activeHidden = hiddenIds ?? _cachedHiddenIds;
    if (activeHidden.contains(photoId)) return true;
    final CoupleSpaceStore? space = widget.coupleSpaceStore;
    if (space == null) return false;
    final String myId = space.myMemberId.trim();
    if (myId.isEmpty) return false;
    final String canonical = space.mergeEngine.resolveCanonicalPhotoId(photoId);
    if (activeHidden.contains(canonical)) return true;
    final rec = space.mergeEngine.photos[canonical];
    return rec != null && rec.hiddenByMemberIds.contains(myId);
  }

  void _onCoupleSpaceChanged() {
    if (!mounted) return;
    setState(() {
      _cachedLibRev = -1;
    });
  }

  void _setupFavoriteQuery() {
    _disposeFavoriteQuery();
    final CoupleSpaceStore space;
    if (widget.coupleSpaceStore != null) {
      space = widget.coupleSpaceStore!;
    } else {
      final solo = CoupleSpaceStore(initialMemberId: 'solo_local');
      _ownedSoloSpaceStore = solo;
      unawaited(solo.load());
      space = solo;
    }
    final query = FavoritePhotoQuery(
      library: widget.libraryStore,
      interactions: widget.interactionStore,
      space: space,
    );
    query.addListener(_onFavoriteQueryChanged);
    _favoriteQuery = query;
    unawaited(query.initialize());
  }

  void _disposeFavoriteQuery() {
    final query = _favoriteQuery;
    _favoriteQuery = null;
    if (query != null) {
      query.removeListener(_onFavoriteQueryChanged);
      query.dispose();
    }
    final owned = _ownedSoloSpaceStore;
    _ownedSoloSpaceStore = null;
    owned?.dispose();
  }

  void _onFavoriteQueryChanged() {
    if (!mounted) return;
    setState(() {
      _cachedLibRev = -1;
      if (_favoriteScope != null && _selected.isNotEmpty) {
        final snap = _favoriteQuery?.snapshot;
        final validIds = _favoriteScope == V124HeartFilterScope.mutualFavorites
            ? (snap?.mutual.map((e) => e.photo.id).toSet() ?? const <String>{})
            : (snap?.personal.map((e) => e.photo.id).toSet() ?? const <String>{});
        _selected.retainAll(validIds);
      }
    });
  }

  bool _selectionCleanupScheduled = false;

  void _scheduleSelectionPrune(Set<String> validVisibleIds) {
    if (_selectionCleanupScheduled) return;
    if (_selected.every(validVisibleIds.contains)) return;
    _selectionCleanupScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _selectionCleanupScheduled = false;
      if (!mounted || _selected.isEmpty) return;
      final before = _selected.length;
      final currentMatches = _mergeMatchedPhotos(_query.trim());
      final valid = currentMatches.map((hit) => hit.entry.photo.id).toSet();
      if (_selected.any((id) => !valid.contains(id))) {
        setState(() {
          _selected.retainAll(valid);
        });
      } else if (_selected.length != before) {
        setState(() {});
      }
    });
  }

  V124MutualFavoritesViewData _buildFavoriteBannerData({
    FavoritePhotoSnapshot? snapshot,
    Set<String>? visiblePhotoIds,
  }) {
    final snap = snapshot ?? _favoriteQuery?.snapshot;
    final scope = _favoriteScope ?? V124HeartFilterScope.mutualFavorites;
    if (snap == null || snap.status == FavoriteQueryStatus.loading) {
      return V124MutualFavoritesViewData(
        activeScope: scope,
        status: V124MutualFavoritesStatus.loading,
      );
    }
    if (snap.status == FavoriteQueryStatus.unavailable) {
      final space = widget.coupleSpaceStore;
      final bool isRevoked =
          space != null &&
          (space.isCurrentDeviceRevoked || space.isAuthorizationUnverified);
      return V124MutualFavoritesViewData(
        activeScope: scope,
        status: isRevoked
            ? V124MutualFavoritesStatus.revoked
            : V124MutualFavoritesStatus.loadFailed,
      );
    }
    if (snap.status == FavoriteQueryStatus.solo) {
      return V124MutualFavoritesViewData(
        activeScope: scope,
        status: V124MutualFavoritesStatus.unpaired,
        myFavoriteCount: snap.personal.length,
        mutualFavoriteCount: 0,
      );
    }
    final bool isOffline = widget.coupleSpaceStore?.hasLiveConnectedPeer != true;
    final V124MutualFavoritesStatus mutualStatus;
    if (isOffline) {
      mutualStatus = V124MutualFavoritesStatus.offlineStale;
    } else if (snap.mutual.isEmpty) {
      mutualStatus = V124MutualFavoritesStatus.empty;
    } else {
      mutualStatus = V124MutualFavoritesStatus.available;
    }
    return V124MutualFavoritesViewData(
      activeScope: scope,
      status: mutualStatus,
      myFavoriteCount: snap.personal.length,
      mutualFavoriteCount: snap.mutual.length,
      canOpenPostcard:
          _postcardTarget(snap, visiblePhotoIds: visiblePhotoIds) != null,
    );
  }

  LibraryPhotoEntry? _postcardTarget(
    FavoritePhotoSnapshot snap, {
    Set<String>? visiblePhotoIds,
  }) {
    if (_favoriteScope != V124HeartFilterScope.mutualFavorites ||
        snap.status != FavoriteQueryStatus.paired) {
      return null;
    }
    final visible =
        visiblePhotoIds ??
        _mergeMatchedPhotos(
          _query.trim(),
          favoriteSnapshot: snap,
        ).map((hit) => hit.entry.photo.id).toSet();
    final selected = _selected.intersection(visible);
    final String? targetId;
    if (selected.length == 1) {
      targetId = selected.single;
    } else if (selected.isEmpty && visible.length == 1) {
      targetId = visible.single;
    } else {
      return null;
    }
    for (final entry in snap.mutual) {
      if (entry.photo.id == targetId) return entry;
    }
    return null;
  }

  void _openPostcardFromMutualFavorites() {
    // 严格在打开前重新读取最新快照，绝不信任已渲染的旧引用
    final snap = _favoriteQuery?.snapshot;
    final target = snap == null ? null : _postcardTarget(snap);
    if (target == null) {
      GlassToast.show(
        context,
        '请先选择一张当前可见的共同心动照片',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    showPostcardExportSheet(
      context,
      entry: target,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      coupleSpaceStore: widget.coupleSpaceStore,
      theme: widget.theme,
    );
  }

  void _toggleFavoriteScope(V124HeartFilterScope scope) {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      if (_favoriteScope == scope) {
        _favoriteScope = null;
        if (scope == V124HeartFilterScope.mutualFavorites &&
            _filter.onlyMutualHeart) {
          _filter = _filter.copyWith(onlyMutualHeart: false);
        }
      } else {
        _favoriteScope = scope;
        _filter = _filter.copyWith(
          onlyMutualHeart: scope == V124HeartFilterScope.mutualFavorites,
        );
      }
      _selected.clear();
    });
    unawaited(_runNativeSearch(_query));
  }

  @override
  void initState() {
    super.initState();
    unawaited(RecentMemorySearches.load());
    final initialTone = PhotoColorTone.fromKey(widget.initialColorToneKey);
    _filter = PhotoSearchFilter(colorTone: initialTone);
    widget.coupleSpaceStore?.addListener(_onCoupleSpaceChanged);
    widget.libraryStore.addListener(_onCoupleSpaceChanged);
    widget.interactionStore.addListener(_onCoupleSpaceChanged);
    _setupFavoriteQuery();
  }

  @override
  void didUpdateWidget(covariant _MemorySearchSheetBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    var rebuildFavoriteQuery = false;
    if (oldWidget.libraryStore != widget.libraryStore) {
      oldWidget.libraryStore.removeListener(_onCoupleSpaceChanged);
      widget.libraryStore.addListener(_onCoupleSpaceChanged);
      _cachedLibRev = -1;
      rebuildFavoriteQuery = true;
    }
    if (oldWidget.interactionStore != widget.interactionStore) {
      oldWidget.interactionStore.removeListener(_onCoupleSpaceChanged);
      widget.interactionStore.addListener(_onCoupleSpaceChanged);
      rebuildFavoriteQuery = true;
    }
    if (oldWidget.coupleSpaceStore != widget.coupleSpaceStore) {
      oldWidget.coupleSpaceStore?.removeListener(_onCoupleSpaceChanged);
      widget.coupleSpaceStore?.addListener(_onCoupleSpaceChanged);
      _cachedLibRev = -1;
      rebuildFavoriteQuery = true;
    }
    if (rebuildFavoriteQuery) {
      _setupFavoriteQuery();
    }
  }

  void _ensureCatalogMemoized() {
    final int libRev = widget.libraryStore.libraryRevision;
    final bool isPaired = _isPaired;
    final Set<String> hiddenIds = _collectHiddenPhotoIdsForMe();
    if (libRev == _cachedLibRev &&
        isPaired == _cachedIsPaired &&
        _sameStringSet(hiddenIds, _cachedHiddenIds)) {
      return;
    }
    _cachedLibRev = libRev;
    _cachedIsPaired = isPaired;
    _sharedSearchDiary = OfflineVisionService.searchableSharedDiary(widget.coupleSpaceStore);
    _cachedHiddenIds = Set<String>.unmodifiable(hiddenIds);
    final trashedIds = widget.libraryStore.trashItems
        .expand((item) => item.allPhotos)
        .map((p) => p.id)
        .toSet();
    _cachedTrashedIds = Set<String>.unmodifiable(trashedIds);
    final publicEntries = <LibraryPhotoEntry>[];
    final clusterBuckets = <VisionCategory, List<LibraryPhotoEntry>>{};
    for (final entry in widget.libraryStore.orderedPhotoEntries) {
      final photo = entry.photo;
      if (trashedIds.contains(photo.id)) continue;
      if (_isPhotoHiddenForMe(photo.id, hiddenIds: _cachedHiddenIds)) continue;
      if (!widget.libraryStore.isSearchablePhoto(photo) || !LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath)) {
        continue;
      }
      publicEntries.add(entry);
      for (final cat in VisionCategory.values) {
        if (photo.matchesVisionCategory(cat)) {
          clusterBuckets.putIfAbsent(cat, () => <LibraryPhotoEntry>[]).add(entry);
        }
      }
    }
    _cachedPublicEntries = List<LibraryPhotoEntry>.unmodifiable(publicEntries);
    _cachedPhraseCatalog = InlinePhraseCatalog.extract(
      orderedEntries: _cachedPublicEntries,
      isPaired: isPaired,
    );
    _cachedClusterMap = Map<VisionCategory, List<LibraryPhotoEntry>>.unmodifiable(
      clusterBuckets.map(
        (key, value) =>
            MapEntry(key, List<LibraryPhotoEntry>.unmodifiable(value)),
      ),
    );
    _cachedNonEmptyClusters = List.unmodifiable(
      <({VisionCategory category, List<LibraryPhotoEntry> entries})>[
        for (final cat in VisionCategory.values)
          if ((_cachedClusterMap[cat] ?? const <LibraryPhotoEntry>[])
              .isNotEmpty)
            (category: cat, entries: _cachedClusterMap[cat]!),
      ],
    );
    _cachedQuickTags = _buildQuickTags(_cachedPublicEntries);
    _cachedCities = _buildCityOptions(_cachedPublicEntries);
    _cachedMotionEntries = widget.libraryStore.motionPhotoCount > 0
        ? widget.libraryStore
              .allMotionPhotoEntries()
              .where(
                (entry) =>
                    !trashedIds.contains(entry.photo.id) &&
                    !_isPhotoHiddenForMe(
                      entry.photo.id,
                      hiddenIds: _cachedHiddenIds,
                    ) &&
                    LibraryQuerySelector.isPublicSafeAssetPath(
                      entry.photo.assetPath,
                    ),
              )
              .toList(growable: false)
        : const <LibraryPhotoEntry>[];
    _cachedColorToneCounts = LibraryQuerySelector.countByColorTone(
      _cachedPublicEntries,
    );
  }

  @override
  void dispose() {
    _disposeFavoriteQuery();
    widget.coupleSpaceStore?.removeListener(_onCoupleSpaceChanged);
    widget.libraryStore.removeListener(_onCoupleSpaceChanged);
    widget.interactionStore.removeListener(_onCoupleSpaceChanged);
    _queryDebounce?.cancel();
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _runNativeSearch(String rawQuery) async {
    final trimmed = rawQuery.trim();
    final gen = ++_queryGeneration;
    final hasNativeFacets =
        _filter.onlyWithWhisper ||
        _filter.onlyWithVoice ||
        _filter.onlyMutualHeart ||
        _filter.onlyMotion ||
        _filter.normalizedCity != null;
    if (trimmed.isEmpty && !hasNativeFacets) {
      if (mounted && _nativeMatches.isNotEmpty) {
        setState(() => _nativeMatches = const <SearchIndexMatch>[]);
      }
      return;
    }
    final matches = await OfflineVisionService.instance.querySearchIndex(
      trimmed,
      limit: 60,
      onlyWithWhisper: _filter.onlyWithWhisper,
      onlyWithVoice: _filter.onlyWithVoice,
      onlyMutualHeart: _filter.onlyMutualHeart,
      onlyMotion: _filter.onlyMotion,
      city: _filter.normalizedCity,
    );
    if (!mounted || gen != _queryGeneration) return;
    setState(() {
      _nativeMatches = matches;
      _nativeMatchesForQuery = trimmed;
    });
  }

  List<VisionCategory> _matchVisionCategories(String query) {
    final matched = <VisionCategory>{
      ...VisionCategory.matchQueryKeywords(query),
    };
    if (query.length >= 2) {
      for (final cat in VisionCategory.values) {
        if (matched.contains(cat)) continue;
        if (OfflinePinyinHelper.matches(cat.label, query) ||
            cat.keywords.any(
              (kw) => OfflinePinyinHelper.matches(kw, query),
            )) {
          matched.add(cat);
        }
      }
    }
    return matched.toList(growable: false);
  }

  List<ExchangeDiaryEntry> _sharedDiaryFor(PhotoItem photo) {
    final canonical = widget.coupleSpaceStore?.mergeEngine.resolveCanonicalPhotoId(photo.id);
    return [
      ...?_sharedSearchDiary[canonical],
      ...widget.interactionStore.archivedExchangeDiaryFor(photo.id),
    ];
  }

  bool _photoHasWhisper(PhotoItem photo) =>
      widget.interactionStore.whispersFor(photo).isNotEmpty ||
      _sharedDiaryFor(photo).any((entry) => entry.text.trim().isNotEmpty);

  bool _photoHasVoice(PhotoItem photo) =>
      widget.interactionStore.hasVoiceNote(photo.id) ||
      _sharedDiaryFor(photo).any((entry) => entry.hasVoiceNote);

  bool _photoIsFeatured(PhotoItem photo) =>
      widget.interactionStore.isFeaturedPhoto(photo.id);

  bool _photoHasMutualHeart(PhotoItem photo) {
    final space = widget.coupleSpaceStore;
    return space != null && space.isPaired && space.dualHeartStateOf(photo.id).isMutual;
  }

  /// 「双人挚爱」真实判定：已配对双人空间按金色双向点心，单机模式优雅回落至单机精选。
  bool _photoIsMutualFavorite(PhotoItem photo) {
    final space = widget.coupleSpaceStore;
    if (space != null && space.isPaired) {
      return space.dualHeartStateOf(photo.id).isMutual;
    }
    return _photoIsFeatured(photo);
  }

  bool _matchesActiveFilter(PhotoItem photo) {
    if (_filter.isEmpty) return true;
    if (_filter.onlyCouple && !photo.isCouplePhoto) return false;
    if (_filter.onlyMotion && !photo.isMotion) return false;
    if (_filter.onlyWithVoice && !_photoHasVoice(photo)) return false;
    if (_filter.onlyWithWhisper && !_photoHasWhisper(photo)) return false;
    if (_filter.onlyFeatured && !_photoIsFeatured(photo)) return false;
    if (_filter.onlyMutualHeart && !_photoHasMutualHeart(photo)) return false;
    final targetCity = _filter.normalizedCity;
    if (targetCity != null) {
      final resolvedCity =
          OfflineGeoCatalog.resolvePhoto(photo)?.city.trim() ?? '';
      final rawCity = photo.resolvedCity?.trim() ?? '';
      final rawLoc = photo.location.trim();
      if (resolvedCity != targetCity &&
          rawCity != targetCity &&
          !rawLoc.contains(targetCity)) {
        return false;
      }
    }
    if (_filter.colorTone != null &&
        !PhotoColorTone.tonesForPhoto(photo).contains(_filter.colorTone)) {
      return false;
    }
    return true;
  }

  bool _matchesAllFilters(PhotoItem photo) {
    if (!_matchesActiveFilter(photo)) return false;
    if (_phraseFilter.isNotEmpty &&
        !InlinePhraseCatalog.matchesPhoto(
          photo,
          _phraseFilter,
          isMutualLove: _photoIsMutualFavorite,
          hasVoice: _photoHasVoice,
          hasWhisper: _photoHasWhisper,
        )) {
      return false;
    }
    return true;
  }

  Map<InlinePhraseMoment, int> _computeMomentCounts() {
    final baseFilter = InlinePhraseFilter(
      year: _phraseFilter.year,
      location: _phraseFilter.location,
    );
    var allCount = 0;
    var mutualCount = 0;
    var couplePhotoCount = 0;
    var voiceCount = 0;
    var whisperCount = 0;
    var motionCount = 0;
    for (final entry in _cachedPublicEntries) {
      final photo = entry.photo;
      if (!_matchesActiveFilter(photo)) continue;
      if (baseFilter.isNotEmpty &&
          !InlinePhraseCatalog.matchesPhoto(
            photo,
            baseFilter,
            isMutualLove: _photoIsMutualFavorite,
            hasVoice: _photoHasVoice,
            hasWhisper: _photoHasWhisper,
          )) {
        continue;
      }
      allCount++;
      if (_photoIsMutualFavorite(photo)) mutualCount++;
      if (photo.isCouplePhoto) couplePhotoCount++;
      if (_photoHasVoice(photo)) voiceCount++;
      if (_photoHasWhisper(photo)) whisperCount++;
      if (photo.isMotion) motionCount++;
    }
    return <InlinePhraseMoment, int>{
      InlinePhraseMoment.all: allCount,
      InlinePhraseMoment.mutualLove: mutualCount,
      InlinePhraseMoment.couplePhoto: couplePhotoCount,
      InlinePhraseMoment.withVoice: voiceCount,
      InlinePhraseMoment.withWhisper: whisperCount,
      InlinePhraseMoment.motion: motionCount,
    };
  }

  String _buildFacetHint(LibraryPhotoEntry entry) {
    final photo = entry.photo;
    final tags = <String>[];
    if (_phraseFilter.year != null) {
      tags.add('${_phraseFilter.year}年');
    }
    if (_phraseFilter.location != null) {
      tags.add(_phraseFilter.location!);
    }
    if (_phraseFilter.moment != InlinePhraseMoment.all) {
      tags.add(_phraseFilter.moment.labelFor(isPaired: _isPaired));
    }
    if (_filter.colorTone != null) {
      tags.add(_filter.colorTone!.label);
    }
    if (_filter.normalizedCity != null) {
      tags.add(_filter.normalizedCity!);
    }
    if (_filter.onlyCouple) tags.add(_isPaired ? '双人合照' : '合照瞬间');
    if (_filter.onlyMutualHeart) tags.add('双方比心');
    if (_filter.onlyMotion && _phraseFilter.moment != InlinePhraseMoment.motion) {
      tags.add(photo.motionBadgeLabel ?? '实况');
    }
    if (_filter.onlyWithVoice &&
        _phraseFilter.moment != InlinePhraseMoment.withVoice) {
      tags.add('有留声');
    }
    if (_filter.onlyWithWhisper &&
        _phraseFilter.moment != InlinePhraseMoment.withWhisper) {
      tags.add('悄悄话');
    }
    if (_filter.onlyFeatured) tags.add('精选');
    final prefix = tags.isEmpty ? '' : '${tags.join(' · ')} · ';
    if (photo.caption.trim().isNotEmpty) {
      return '$prefix${photo.caption.trim()}';
    }
    if (photo.location.trim().isNotEmpty) {
      return '$prefix${photo.location.trim()}';
    }
    return '${prefix.isEmpty ? '' : prefix}${entry.album.title}';
  }

  List<({LibraryPhotoEntry entry, String matchHint})> _mergeMatchedPhotos(
    String trimmed, {
    FavoritePhotoSnapshot? favoriteSnapshot,
  }) {
    _ensureCatalogMemoized();
    Set<String>? favoriteIds;
    if (_favoriteScope != null) {
      final snap = favoriteSnapshot ?? _favoriteQuery?.snapshot;
      if (snap == null ||
          snap.status == FavoriteQueryStatus.loading ||
          snap.status == FavoriteQueryStatus.unavailable) {
        return const <({LibraryPhotoEntry entry, String matchHint})>[];
      }
      final source = _favoriteScope == V124HeartFilterScope.mutualFavorites
          ? (snap.status == FavoriteQueryStatus.paired
                ? snap.mutual
                : const <LibraryPhotoEntry>[])
          : snap.personal;
      favoriteIds = source.map((entry) => entry.photo.id).toSet();
    }
    final trashedIds = _cachedTrashedIds;
    final nativeMatches = _nativeMatchesForQuery == trimmed
        ? _nativeMatches
        : const <SearchIndexMatch>[];

    // 仅激活自然语活字、多维轻胶囊或主色调筛选、未输入文字时：直接单遍筛选公开活跃照片
    if (trimmed.isEmpty) {
      if (_filter.isEmpty && _phraseFilter.isEmpty && favoriteIds == null) {
        return const <({LibraryPhotoEntry entry, String matchHint})>[];
      }
      final matched = <({LibraryPhotoEntry entry, String matchHint})>[];
      final byId = <String, LibraryPhotoEntry>{
        for (final entry in _cachedPublicEntries) entry.photo.id: entry,
      };
      final seen = <String>{};
      for (final entry in <LibraryPhotoEntry>[
        for (final match in nativeMatches)
          ?byId[match.photoId],
        ..._cachedPublicEntries,
      ]) {
        if (!seen.add(entry.photo.id)) continue;
        if (favoriteIds != null && !favoriteIds.contains(entry.photo.id)) continue;
        if (!_matchesAllFilters(entry.photo)) continue;
        matched.add((entry: entry, matchHint: _buildFacetHint(entry)));
      }
      return matched;
    }

    List<({LibraryPhotoEntry entry, String matchHint})> searchCurrent(String query) =>
        widget.libraryStore.searchPhotos(
      query,
      userWhispersFor: (photo) => <WhisperNote>[
        ...widget.interactionStore.userWhispersFor(photo.id),
        for (final diary in _sharedDiaryFor(photo))
          if (diary.text.trim().isNotEmpty)
            WhisperNote(author: '', text: diary.text, timeLabel: ''),
      ],
      hasVoiceFor: _photoHasVoice,
      isMutualHeartFor: _photoHasMutualHeart,
      resolvedCityFor: (photo) =>
          OfflineGeoCatalog.resolvePhoto(photo)?.city ?? photo.resolvedCity,
    );
    final local = searchCurrent(trimmed);
    final publicById = <String, LibraryPhotoEntry>{
      for (final entry in _cachedPublicEntries) entry.photo.id: entry,
    };

    final merged = <({LibraryPhotoEntry entry, String matchHint})>[];
    final seenIds = <String>{};

    // 1. 优先纳入口径一致的原生 SQLite WAL/FTS 毫秒级命中（严格限定公开活跃相册）
    final currentMatches = local.map((hit) => hit.entry.photo.id).toSet();
    final terms = trimmed.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).take(8).toList();
    final currentByTerm = <int, Set<String>>{};
    for (final m in nativeMatches) {
      final entry = publicById[m.photoId];
      if (entry == null ||
          (favoriteIds != null && !favoriteIds.contains(entry.photo.id)) ||
          !_matchesAllFilters(entry.photo)) {
        continue;
      }
      if (!currentMatches.contains(m.photoId)) {
        final ocrTerms = m.ocrMatchedTermIndexes.toSet();
        // Older native implementations identify a single OCR term by field.
        if (terms.length == 1 && m.matchedField == 'ocrText' && !m.hasOcrTermMetadata) {
          ocrTerms.add(0);
        }
        if (ocrTerms.isNotEmpty && (m.indexedSha256.isEmpty ||
            entry.photo.sha256 != m.indexedSha256)) {
          continue;
        }
        if (ocrTerms.isEmpty || !List.generate(terms.length, (i) => i).every((i) {
          if (ocrTerms.contains(i)) return true;
          return currentByTerm.putIfAbsent(i, () => searchCurrent(terms[i])
              .map((hit) => hit.entry.photo.id).toSet()).contains(m.photoId);
        })) {
          continue;
        }
      }
      if (!seenIds.add(entry.photo.id)) continue;
      final hint = switch (m.matchedField) {
        'ocrText' => '图片文字命中',
        'autoTags' =>
          entry.photo.caption.isNotEmpty
              ? '${entry.photo.caption} · 智能识图'
              : '智能识图命中',
        'whispers' => '悄悄话命中',
        'location' => entry.photo.location,
        'weather' => entry.photo.weatherTag,
        'date' => entry.photo.dateLabel,
        _ =>
          entry.photo.caption.isNotEmpty
              ? entry.photo.caption
              : entry.album.title,
      };
      merged.add((entry: entry, matchHint: hint));
    }

    // 2. 合并本地精确子串 + 全离线拼音/首字母检索结果
    for (final item in local) {
      final photo = item.entry.photo;
      if (favoriteIds != null && !favoriteIds.contains(photo.id)) continue;
      if (!publicById.containsKey(photo.id) || trashedIds.contains(photo.id) ||
          _isPhotoHiddenForMe(photo.id) ||
          !LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath)) {
        continue;
      }
      if (!_matchesAllFilters(photo)) continue;
      if (seenIds.add(photo.id)) {
        merged.add(item);
      }
    }

    // 3. 单词查询结合 VisionCategory 自然词与拼音关键词补全离线 autoTags（多词查询严守 AND 交集不越界）
    final isSingleTerm = !trimmed.contains(RegExp(r'\s+'));
    if (isSingleTerm) {
      final matchedCats = _matchVisionCategories(trimmed);
      for (final cat in matchedCats) {
        final catEntries =
            _cachedClusterMap[cat] ?? const <LibraryPhotoEntry>[];
        for (final entry in catEntries) {
          if (favoriteIds != null && !favoriteIds.contains(entry.photo.id)) continue;
          if (!_matchesAllFilters(entry.photo)) continue;
          if (seenIds.add(entry.photo.id)) {
            merged.add((entry: entry, matchHint: '画面 · ${cat.label}'));
          }
        }
      }
    }
    return merged;
  }

  List<({String city, int count})> _buildCityOptions(
    List<LibraryPhotoEntry> publicEntries,
  ) {
    final counts = <String, int>{};
    for (final entry in publicEntries) {
      final photo = entry.photo;
      final resolved =
          OfflineGeoCatalog.resolvePhoto(photo)?.city.trim() ??
          photo.resolvedCity?.trim() ??
          '';
      if (resolved.isNotEmpty) {
        counts[resolved] = (counts[resolved] ?? 0) + 1;
      }
    }
    final sorted = counts.entries.toList(growable: false)
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });
    return List<({String city, int count})>.unmodifiable(
      sorted.map((e) => (city: e.key, count: e.value)),
    );
  }

  List<({VisionCategory category, List<LibraryPhotoEntry> entries})>
  _nonEmptyVisionClusters() {
    _ensureCatalogMemoized();
    return _cachedNonEmptyClusters;
  }

  List<String> _buildQuickTags(List<LibraryPhotoEntry> publicEntries) {
    final tags = <String>{};
    for (final entry in publicEntries) {
      final loc = entry.photo.location.trim();
      if (loc.isNotEmpty) {
        tags.add(loc);
        if (tags.length >= 4) break;
      }
    }
    for (final cat in widget.libraryStore.categories) {
      tags.add(cat);
      if (tags.length >= 8) break;
    }
    return tags.toList(growable: false);
  }

  void _changeQuery(String value, {bool immediately = false}) {
    _queryGeneration++;
    _nativeMatchesForQuery = '';
    _nativeMatches = const [];
    if (_selected.isNotEmpty) setState(_selected.clear);
    _queryDebounce?.cancel();
    if (immediately || value.trim().isEmpty) {
      setState(() => _query = value);
      unawaited(_runNativeSearch(value));
      return;
    }
    _queryDebounce = Timer(const Duration(milliseconds: 120), () {
      if (!mounted) return;
      setState(() => _query = value);
      unawaited(_runNativeSearch(value));
    });
  }

  void _applyTag(String tag) {
    V3HapticsBridge.trigger('light_tap');
    _queryCtrl.text = tag;
    _queryCtrl.selection = TextSelection.collapsed(offset: tag.length);
    _changeQuery(tag, immediately: true);
  }

  void _toggleColorTone(PhotoColorTone tone) {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      if (_filter.colorTone == tone) {
        _filter = _filter.copyWith(clearColorTone: true);
      } else {
        _filter = _filter.copyWith(colorTone: tone);
      }
    });
  }

  void _updateFacetFilter(PhotoSearchFilter next) {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _filter = next;
    });
    unawaited(_runNativeSearch(_query));
  }

  void _clearAllFilters() {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _favoriteScope = null;
      _filter = PhotoSearchFilter.empty;
      _phraseFilter = InlinePhraseFilter.empty;
      _cityPickerExpanded = false;
    });
    unawaited(_runNativeSearch(_query));
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final Size screenSize = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final bool isWide = widget.isTabletWide;
    final bool isCompactPhone =
        !isWide && (screenSize.height < 620.0 || screenSize.width < 360.0);
    final bool allowAutofocus =
        _filter.colorTone == null &&
        !windowSpec.isCompactHeight &&
        !windowSpec.isPhoneLandscape;

    _ensureCatalogMemoized();
    final quickTags = _cachedQuickTags;
    final trimmed = _query.trim();
    final bool hasAnyFilter =
        _filter.isNotEmpty || _phraseFilter.isNotEmpty || _favoriteScope != null;
    final bool hasSearchOrFilter = trimmed.isNotEmpty || hasAnyFilter;

    final matchedAlbums = (trimmed.isEmpty || hasAnyFilter)
        ? const <AlbumModel>[]
        : widget.libraryStore.searchAlbums(trimmed);
    final FavoritePhotoSnapshot? favoriteSnapshot = _favoriteScope != null
        ? _favoriteQuery?.snapshot
        : null;
    final matchedPhotos = hasSearchOrFilter
        ? _mergeMatchedPhotos(trimmed, favoriteSnapshot: favoriteSnapshot)
        : const <({LibraryPhotoEntry entry, String matchHint})>[];
    final matchedPhotoIds = matchedPhotos
        .map((hit) => hit.entry.photo.id)
        .toSet();
    if (_selected.isNotEmpty) {
      _scheduleSelectionPrune(matchedPhotoIds);
    }
    final bool hasVisibleSelection = _selected.any(matchedPhotoIds.contains);
    final int liveMatchedCount = hasSearchOrFilter
        ? matchedPhotos.length
        : _cachedPublicEntries.length;
    final Map<InlinePhraseMoment, int> momentCounts = _computeMomentCounts();

    final visionClusters = !hasSearchOrFilter
        ? _nonEmptyVisionClusters()
        : const <({VisionCategory category, List<LibraryPhotoEntry> entries})>[];
    final motionEntries = !hasSearchOrFilter
        ? _cachedMotionEntries
        : const <LibraryPhotoEntry>[];
    final bool hasMotionCard = motionEntries.isNotEmpty;
    final int totalClusterCards =
        (hasMotionCard ? 1 : 0) + visionClusters.length;

    return KeyboardAwareSheetWrapper(
      theme: theme,
      dismissKeyboardOnTapOutside: false,
      child: Column(
        mainAxisSize: isWide ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildTopSearchHeader(
            theme: theme,
            trimmed: trimmed,
            isWide: isWide,
            allowAutofocus: allowAutofocus,
          ),
          SizedBox(height: isWide ? 10 : (isCompactPhone ? 5 : 8)),
          Flexible(
            child: CustomScrollView(
              physics: const BouncingScrollPhysics(),
              slivers: <Widget>[
                if (!hasSearchOrFilter) SliverToBoxAdapter(child: _recentStrip()),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(
                      bottom: isWide ? 8 : (isCompactPhone ? 4 : 6),
                    ),
                    child: _buildQuickFacetsStrip(
                      theme,
                      reduceMotion,
                      isWide: isWide,
                      isCompactPhone: isCompactPhone,
                    ),
                  ),
                ),
                if (_favoriteScope != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: isWide ? 10 : (isCompactPhone ? 6 : 8),
                      ),
                      child: V124MutualFavoritesBanner(
                        theme: theme,
                        data: _buildFavoriteBannerData(
                          snapshot: favoriteSnapshot,
                          visiblePhotoIds: matchedPhotoIds,
                        ),
                        onScopeChanged: (nextScope) {
                          if (_favoriteScope != nextScope) {
                            _toggleFavoriteScope(nextScope);
                          }
                        },
                        onOpenPostcard: _openPostcardFromMutualFavorites,
                        onRetryLoad: () {
                          final q = _favoriteQuery;
                          if (q != null) unawaited(q.initialize());
                        },
                      ),
                    ),
                  ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(
                      bottom: isWide ? 10 : (isCompactPhone ? 5 : 8),
                    ),
                    child: InlinePhraseFilterBar(
                      theme: theme,
                      value: _phraseFilter,
                      catalog: _cachedPhraseCatalog,
                      matchedCount: liveMatchedCount,
                      momentCounts: momentCounts,
                      isTabletWide: isWide,
                      hasExternalFilter: _filter.isNotEmpty,
                      isPaired: _isPaired,
                      onChanged: (next) {
                        setState(() => _phraseFilter = next);
                      },
                      onResetAll: _clearAllFilters,
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: _buildColorToneStrip(
                    theme,
                    reduceMotion,
                    isWide: isWide,
                    isCompactPhone: isCompactPhone,
                  ),
                ),
                SliverToBoxAdapter(
                  child: SizedBox(height: isWide ? 12 : (isCompactPhone ? 6 : 10)),
                ),
                ..._buildContentSlivers(
                  context: context,
                  theme: theme,
                  dpr: dpr,
                  isWide: isWide,
                  trimmed: trimmed,
                  hasAnyFilter: hasAnyFilter,
                  hasSearchOrFilter: hasSearchOrFilter,
                  matchedAlbums: matchedAlbums,
                  matchedPhotos: matchedPhotos,
                  totalClusterCards: totalClusterCards,
                  hasMotionCard: hasMotionCard,
                  motionEntries: motionEntries,
                  visionClusters: visionClusters,
                  quickTags: quickTags,
                ),
              ],
            ),
          ),
          if (hasVisibleSelection) _batchDock(matchedPhotos),
        ],
      ),
    );
  }

  Widget _buildTopSearchHeader({
    required AdaptivePhotoTheme theme,
    required String trimmed,
    required bool isWide,
    required bool allowAutofocus,
  }) {
    final Widget inputField = ConstrainedBox(
      constraints: BoxConstraints(minHeight: isWide ? 40 : 44),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: isWide ? theme.pack.glassFillElevated : theme.surfaceSecondary,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
          boxShadow: isWide
              ? theme.pack.opticalCardShadows(compact: true, elevation: 0.35)
              : null,
        ),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.search_rounded,
              size: 18.5,
              color: theme.textSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: const Key('memory_search_input'),
                controller: _queryCtrl,
                autofocus: allowAutofocus,
                onChanged: _changeQuery,
                onSubmitted: _submitQuery,
                style: ThemeTypography.bodyStyle(
                  color: theme.textPrimary,
                  fontSize: 14.0,
                  height: 1.25,
                ),
                cursorColor: theme.accent,
                decoration: InputDecoration(
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  disabledBorder: InputBorder.none,
                  hintText: '搜索地点、拼音或心情…',
                  hintStyle: ThemeTypography.editorialCaptionStyle(
                    color: theme.inputHint(0.74),
                    fontSize: 13.0,
                    height: 1.25,
                  ),
                ),
              ),
            ),
            if (trimmed.isNotEmpty)
              Semantics(
                button: true,
                label: '清空搜索词',
                child: GestureDetector(
                  key: const Key('memory_search_clear_query_btn'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    _queryCtrl.clear();
                    _changeQuery('', immediately: true);
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.cancel_rounded,
                      size: 17,
                      color: theme.textSecondary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (isWide) {
      return Row(
        children: <Widget>[
          Text(
            '回忆检索',
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textSecondary,
              fontSize: 16.5,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Align(
              alignment: Alignment.center,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: inputField,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Semantics(
            button: true,
            label: '取消搜索',
            child: SpringPressable(
              key: const Key('memory_search_tablet_close_btn'),
              onTap: () => Navigator.of(context).pop(),
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.pack.glassFillElevated,
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: 0.6,
                  ),
                  boxShadow: theme.pack.opticalCardShadows(
                    compact: true,
                    elevation: 0.5,
                  ),
                ),
                child: OpticalRimOverlay(
                  theme: theme,
                  borderRadius: 999,
                  strokeWidth: 0.6,
                  child: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: theme.textPrimary,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Row(
      children: <Widget>[
        Expanded(child: inputField),
        const SizedBox(width: 6),
        Semantics(
          button: true,
          label: '取消搜索',
          child: TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(
              '取消',
              style: ThemeTypography.bodyStyle(
                color: theme.textSecondary,
                fontSize: 14,
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildContentSlivers({
    required BuildContext context,
    required AdaptivePhotoTheme theme,
    required double dpr,
    required bool isWide,
    required String trimmed,
    required bool hasAnyFilter,
    required bool hasSearchOrFilter,
    required List<AlbumModel> matchedAlbums,
    required List<({LibraryPhotoEntry entry, String matchHint})> matchedPhotos,
    required int totalClusterCards,
    required bool hasMotionCard,
    required List<LibraryPhotoEntry> motionEntries,
    required List<({VisionCategory category, List<LibraryPhotoEntry> entries})>
    visionClusters,
    required List<String> quickTags,
  }) {
    if (!hasSearchOrFilter) {
      final List<Widget> emptySlivers = <Widget>[
        SliverToBoxAdapter(
          child: _buildEmptyQueryCatalog(
            theme: theme,
            dpr: dpr,
            totalClusterCards: totalClusterCards,
            hasMotionCard: hasMotionCard,
            motionEntries: motionEntries,
            visionClusters: visionClusters,
            quickTags: quickTags,
          ),
        ),
      ];
      if (isWide && _cachedPublicEntries.isNotEmpty) {
        final previewItems = _cachedPublicEntries
            .map(
              (entry) => (
                entry: entry,
                matchHint: entry.photo.caption.trim().isNotEmpty
                    ? entry.photo.caption.trim()
                    : (entry.photo.location.trim().isNotEmpty
                          ? entry.photo.location.trim()
                          : entry.album.title),
              ),
            )
            .toList(growable: false);
        emptySlivers.addAll(<Widget>[
          const SliverToBoxAdapter(child: SizedBox(height: 14)),
          SliverToBoxAdapter(
            child: _buildSectionHeading(
              theme,
              '全部回忆（${previewItems.length}）',
            ),
          ),
          _buildTabletPhotoSliverGrid(
            context: context,
            photos: previewItems,
            query: '',
            theme: theme,
            dpr: dpr,
          ),
        ]);
      }
      return emptySlivers;
    }

    if (matchedAlbums.isEmpty && matchedPhotos.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: GalleryEmptyState(
            theme: theme,
            illustration: GalleryEmptyIllustration.searchLens,
            title: trimmed.isNotEmpty
                ? '没有找到与「$trimmed」相关的记忆'
                : '当前筛选条件下暂无匹配照片',
            subtitle: hasAnyFilter
                ? '试试放宽年份、地点、瞬间条件或换一种色调'
                : '支持中文、全拼（如 dali）与首字母（如 dl）快速找图',
            privacyBadgeLabel: (widget.coupleSpaceStore?.isPaired == true)
                ? '本机离线检索 · 已同步内容端到端加密'
                : '本机离线检索 · 零上传',
            actionLabel: hasAnyFilter ? '清空筛选条件' : null,
            actionKey: const Key('search_clear_filters_empty_btn'),
            onAction: hasAnyFilter ? _clearAllFilters : null,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
          ),
        ),
      ];
    }

    final List<Widget> resultSlivers = <Widget>[];
    if (matchedAlbums.isNotEmpty) {
      resultSlivers.add(
        SliverToBoxAdapter(
          child: _buildSectionHeading(
            theme,
            '匹配的影集（${matchedAlbums.length}）',
          ),
        ),
      );
      resultSlivers.add(
        SliverList.builder(
          itemCount: matchedAlbums.length,
          itemBuilder: (context, index) {
            final album = matchedAlbums[index];
            final List<PhotoItem> visiblePhotos = album.photos
                .where(
                  (photo) =>
                      !_cachedTrashedIds.contains(photo.id) &&
                      !_isPhotoHiddenForMe(photo.id) &&
                      LibraryQuerySelector.isPublicSafeAssetPath(
                        photo.assetPath,
                      ),
                )
                .toList(growable: false);
            final PhotoItem? rawCover = album.coverPhotoOrNull;
            final PhotoItem? safeCover =
                (rawCover != null &&
                    !_cachedTrashedIds.contains(rawCover.id) &&
                    !_isPhotoHiddenForMe(rawCover.id) &&
                    LibraryQuerySelector.isPublicSafeAssetPath(
                      rawCover.assetPath,
                    ))
                ? rawCover
                : (visiblePhotos.isNotEmpty ? visiblePhotos.first : null);
            final Widget row = _SearchAlbumRow(
              album: album,
              coverPhoto: safeCover,
              visiblePhotoCount: visiblePhotos.length,
              query: trimmed,
              theme: theme,
              dpr: dpr,
              onTap: () {
                Navigator.of(context).pop();
                widget.onOpenAlbum(album);
              },
            );
            if (!isWide) return row;
            return Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: row,
              ),
            );
          },
        ),
      );
      resultSlivers.add(const SliverToBoxAdapter(child: SizedBox(height: 10)));
    }

    if (matchedPhotos.isNotEmpty) {
      final String photoHeadingLabel =
          _filter.colorTone != null && trimmed.isEmpty && _phraseFilter.isEmpty
          ? '${_filter.colorTone!.label} · 匹配的瞬间（${matchedPhotos.length}）'
          : '匹配的瞬间与悄悄话（${matchedPhotos.length}）';
      resultSlivers.add(
        SliverToBoxAdapter(
          child: _buildSectionHeading(theme, photoHeadingLabel),
        ),
      );
      if (isWide) {
        resultSlivers.add(
          _buildTabletPhotoSliverGrid(
            context: context,
            photos: matchedPhotos,
            query: trimmed,
            theme: theme,
            dpr: dpr,
          ),
        );
      } else {
        resultSlivers.add(
          SliverList.builder(
            itemCount: matchedPhotos.length,
            itemBuilder: (context, index) {
              return _selectable(matchedPhotos[index].entry.photo.id, _SearchPhotoRow(
                item: matchedPhotos[index],
                query: trimmed,
                theme: theme,
                dpr: dpr,
                hasVoice: _photoHasVoice(matchedPhotos[index].entry.photo),
                onTap: () => _tapResult(matchedPhotos, index),
              ));
            },
          ),
        );
      }
    }

    return resultSlivers;
  }

  Widget _buildSectionHeading(AdaptivePhotoTheme theme, String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        label,
        style: ThemeTypography.editorialCaptionStyle(
          color: theme.textSecondary,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

}
