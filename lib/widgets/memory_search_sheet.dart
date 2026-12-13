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
import 'spring_pressable.dart';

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
  Timer? _queryDebounce;
  String _query = '';
  int _nativeQueryGen = 0;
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

  @override
  void initState() {
    super.initState();
    final initialTone = PhotoColorTone.fromKey(widget.initialColorToneKey);
    _filter = PhotoSearchFilter(colorTone: initialTone);
    widget.coupleSpaceStore?.addListener(_onCoupleSpaceChanged);
    widget.libraryStore.addListener(_onCoupleSpaceChanged);
    widget.interactionStore.addListener(_onCoupleSpaceChanged);
  }

  @override
  void didUpdateWidget(covariant _MemorySearchSheetBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.libraryStore != widget.libraryStore) {
      oldWidget.libraryStore.removeListener(_onCoupleSpaceChanged);
      widget.libraryStore.addListener(_onCoupleSpaceChanged);
      _cachedLibRev = -1;
    }
    if (oldWidget.interactionStore != widget.interactionStore) {
      oldWidget.interactionStore.removeListener(_onCoupleSpaceChanged);
      widget.interactionStore.addListener(_onCoupleSpaceChanged);
    }
    if (oldWidget.coupleSpaceStore != widget.coupleSpaceStore) {
      oldWidget.coupleSpaceStore?.removeListener(_onCoupleSpaceChanged);
      widget.coupleSpaceStore?.addListener(_onCoupleSpaceChanged);
      _cachedLibRev = -1;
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
      if (!LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath)) {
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
    widget.coupleSpaceStore?.removeListener(_onCoupleSpaceChanged);
    widget.libraryStore.removeListener(_onCoupleSpaceChanged);
    widget.interactionStore.removeListener(_onCoupleSpaceChanged);
    _queryDebounce?.cancel();
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _runNativeSearch(String rawQuery) async {
    final trimmed = rawQuery.trim();
    final gen = ++_nativeQueryGen;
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
    if (!mounted || gen != _nativeQueryGen) return;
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
    String trimmed,
  ) {
    _ensureCatalogMemoized();
    final trashedIds = _cachedTrashedIds;
    final nativeMatches = _nativeMatchesForQuery == trimmed
        ? _nativeMatches
        : const <SearchIndexMatch>[];

    // 仅激活自然语活字、多维轻胶囊或主色调筛选、未输入文字时：直接单遍筛选公开活跃照片
    if (trimmed.isEmpty) {
      if (_filter.isEmpty && _phraseFilter.isEmpty) {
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
        if (!_matchesAllFilters(entry.photo)) continue;
        matched.add((entry: entry, matchHint: _buildFacetHint(entry)));
      }
      return matched;
    }

    final local = widget.libraryStore.searchPhotos(
      trimmed,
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
    final publicById = <String, LibraryPhotoEntry>{
      for (final entry in _cachedPublicEntries) entry.photo.id: entry,
    };

    final merged = <({LibraryPhotoEntry entry, String matchHint})>[];
    final seenIds = <String>{};

    // 1. 优先纳入口径一致的原生 SQLite WAL/FTS 毫秒级命中（严格限定公开活跃相册）
    final currentMatches = local.map((hit) => hit.entry.photo.id).toSet();
    for (final m in nativeMatches) {
      if (!currentMatches.contains(m.photoId)) continue;
      final entry = publicById[m.photoId];
      if (entry == null || !_matchesAllFilters(entry.photo)) continue;
      if (!seenIds.add(entry.photo.id)) continue;
      final hint = switch (m.matchedField) {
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
      if (trashedIds.contains(photo.id) ||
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
    final bool hasAnyFilter = _filter.isNotEmpty || _phraseFilter.isNotEmpty;
    final bool hasSearchOrFilter = trimmed.isNotEmpty || hasAnyFilter;

    final matchedAlbums = (trimmed.isEmpty || hasAnyFilter)
        ? const <AlbumModel>[]
        : widget.libraryStore.searchAlbums(trimmed);
    final matchedPhotos = hasSearchOrFilter
        ? _mergeMatchedPhotos(trimmed)
        : const <({LibraryPhotoEntry entry, String matchHint})>[];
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
                onSubmitted: (value) => _changeQuery(value, immediately: true),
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
                    color: theme.textSecondary.withValues(alpha: 0.74),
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
              return _SearchPhotoRow(
                item: matchedPhotos[index],
                query: trimmed,
                theme: theme,
                dpr: dpr,
                hasVoice: _photoHasVoice(matchedPhotos[index].entry.photo),
                onTap: () {
                  final entries = matchedPhotos
                      .map((photo) => photo.entry)
                      .toList(growable: false);
                  Navigator.of(context).pop();
                  widget.onOpenPhoto(entries, index);
                },
              );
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

  Widget _buildTabletPhotoSliverGrid({
    required BuildContext context,
    required List<({LibraryPhotoEntry entry, String matchHint})> photos,
    required String query,
    required AdaptivePhotoTheme theme,
    required double dpr,
  }) {
    final double textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.35);
    final double screenW = MediaQuery.sizeOf(context).width;

    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final double availW = constraints.crossAxisExtent.isFinite &&
                constraints.crossAxisExtent > 0
            ? constraints.crossAxisExtent
            : math.max(
                480.0,
                math.min(980.0, screenW - 40.0) -
                    (screenW >= 900.0 ? 52.0 : 36.0),
              );
        // 600~760dp 折叠屏采用 3 列防 4 列挤压截断，>=768dp 宽幅平板保持 4 列。
        final int crossAxisCount =
            (screenW < 768.0 || availW < 640.0) ? 3 : 4;
        const double spacing = 12.0;
        final double tileW =
            (availW - spacing * (crossAxisCount - 1)) / crossAxisCount;
        final double footerHeight = 42.0 * textScale + 18.0;
        final double tileExtent = math.max(168.0, tileW * 0.98 + footerHeight);

        return SliverGrid(
          key: const Key('search_tablet_photo_grid'),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisSpacing: spacing,
            crossAxisSpacing: spacing,
            mainAxisExtent: tileExtent,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              final item = photos[index];
              return _TabletSearchPhotoCard(
                item: item,
                query: query,
                theme: theme,
                dpr: dpr,
                hasVoice: _photoHasVoice(item.entry.photo),
                onTap: () {
                  final entries = photos
                      .map((photo) => photo.entry)
                      .toList(growable: false);
                  Navigator.of(context).pop();
                  widget.onOpenPhoto(entries, index);
                },
              );
            },
            childCount: photos.length,
          ),
        );
      },
    );
  }

  Widget _buildQuickFacetsStrip(
    AdaptivePhotoTheme theme,
    bool reduceMotion, {
    required bool isWide,
    required bool isCompactPhone,
  }) {
    final duration = reduceMotion ? Duration.zero : AppMotion.quickSwitch;
    final selectedCity = _filter.normalizedCity;
    final cities = _cachedCities;

    Widget buildChip({
      required Key chipKey,
      required IconData icon,
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return Semantics(
        button: true,
        selected: selected,
        label: label,
        child: SpringPressable(
          key: chipKey,
          onTap: onTap,
          borderRadius: 999,
          rippleColor: theme.accent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: AnimatedContainer(
                duration: duration,
                curve: AppMotion.switchCurve,
                padding: EdgeInsets.symmetric(
                  horizontal: isCompactPhone ? 10 : 12,
                  vertical: 6.5,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: selected
                      ? theme.controlActiveBg
                      : (isWide
                            ? theme.pack.glassFillElevated
                            : theme.surfaceSecondary),
                  border: Border.all(
                    color: selected ? theme.accent : theme.cardBorderColor,
                    width: selected ? 1.0 : theme.cardBorderWidth,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      icon,
                      size: 14,
                      color: selected
                          ? theme.controlActiveFg
                          : theme.textSecondary,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: ThemeTypography.metaStyle(
                        fontSize: isCompactPhone ? 11.5 : 12.2,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: selected
                            ? theme.controlActiveFg
                            : theme.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final chips = <Widget>[
      buildChip(
        chipKey: const Key('search_facet_whisper_chip'),
        icon: Icons.chat_bubble_outline_rounded,
        label: '有悄悄话',
        selected: _filter.onlyWithWhisper,
        onTap: () => _updateFacetFilter(
          _filter.copyWith(onlyWithWhisper: !_filter.onlyWithWhisper),
        ),
      ),
      buildChip(
        chipKey: const Key('search_facet_voice_chip'),
        icon: Icons.graphic_eq_rounded,
        label: '有留声',
        selected: _filter.onlyWithVoice,
        onTap: () => _updateFacetFilter(
          _filter.copyWith(onlyWithVoice: !_filter.onlyWithVoice),
        ),
      ),
      buildChip(
        chipKey: const Key('search_facet_mutual_heart_chip'),
        icon: Icons.favorite_outline_rounded,
        label: '双方比心',
        selected: _filter.onlyMutualHeart,
        onTap: () => _updateFacetFilter(
          _filter.copyWith(onlyMutualHeart: !_filter.onlyMutualHeart),
        ),
      ),
      buildChip(
        chipKey: const Key('search_facet_motion_chip'),
        icon: Icons.motion_photos_on_outlined,
        label: '实况',
        selected: _filter.onlyMotion,
        onTap: () => _updateFacetFilter(
          _filter.copyWith(onlyMotion: !_filter.onlyMotion),
        ),
      ),
      buildChip(
        chipKey: const Key('search_facet_city_chip'),
        icon: Icons.location_on_outlined,
        label: selectedCity != null ? '城市 · $selectedCity' : '城市',
        selected: selectedCity != null || _cityPickerExpanded,
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          if (selectedCity != null && !_cityPickerExpanded) {
            setState(() => _cityPickerExpanded = true);
          } else if (cities.isNotEmpty) {
            setState(() => _cityPickerExpanded = !_cityPickerExpanded);
          } else if (selectedCity != null) {
            _updateFacetFilter(_filter.copyWith(clearCity: true));
          }
        },
      ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SingleChildScrollView(
          key: const Key('search_quick_facets_bar'),
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Row(
            children: <Widget>[
              for (var i = 0; i < chips.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(width: 7),
                chips[i],
              ],
            ],
          ),
        ),
        if (_cityPickerExpanded) ...<Widget>[
          const SizedBox(height: 6),
          if (cities.isEmpty)
            Text(
              '暂无已解析的城市坐标，可在看图页为照片补充地点',
              style: ThemeTypography.editorialCaptionStyle(
                color: theme.textSecondary,
                fontSize: 11.5,
              ),
            )
          else
            SingleChildScrollView(
              key: const Key('search_facet_city_picker_row'),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: <Widget>[
                  if (selectedCity != null) ...<Widget>[
                    SpringPressable(
                      key: const Key('search_facet_city_clear_btn'),
                      onTap: () {
                        setState(() => _cityPickerExpanded = false);
                        _updateFacetFilter(_filter.copyWith(clearCity: true));
                      },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.surfaceSecondary,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Text(
                              '全部城市',
                              style: ThemeTypography.metaStyle(
                                fontSize: 11.8,
                                color: theme.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  for (var i = 0; i < cities.length; i++) ...<Widget>[
                    if (i > 0) const SizedBox(width: 6),
                    SpringPressable(
                      key: ValueKey<String>(
                        'search_facet_city_option_${cities[i].city}',
                      ),
                      onTap: () {
                        final cityName = cities[i].city;
                        final isSame = selectedCity == cityName;
                        setState(() => _cityPickerExpanded = false);
                        _updateFacetFilter(
                          isSame
                              ? _filter.copyWith(clearCity: true)
                              : _filter.copyWith(city: cityName),
                        );
                      },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: selectedCity == cities[i].city
                                  ? theme.accent.withValues(alpha: 0.16)
                                  : theme.surfaceSecondary.withValues(
                                      alpha: 0.72,
                                    ),
                              border: Border.all(
                                color: selectedCity == cities[i].city
                                    ? theme.accent
                                    : theme.cardBorderColor,
                                width: selectedCity == cities[i].city
                                    ? 1.0
                                    : theme.cardBorderWidth,
                              ),
                            ),
                            child: Text(
                              '${cities[i].city} (${cities[i].count})',
                              style: ThemeTypography.metaStyle(
                                fontSize: 11.8,
                                fontWeight: selectedCity == cities[i].city
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: selectedCity == cities[i].city
                                    ? theme.accent
                                    : theme.textPrimary,
                              ),
                            ),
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
    );
  }

  Widget _buildColorToneStrip(
    AdaptivePhotoTheme theme,
    bool reduceMotion, {
    required bool isWide,
    required bool isCompactPhone,
  }) {
    final duration = reduceMotion ? Duration.zero : AppMotion.quickSwitch;
    final selectedTone = _filter.colorTone;
    final selectedCount = selectedTone == null
        ? 0
        : (_cachedColorToneCounts[selectedTone] ?? 0);
    final double dotTargetSize = isWide ? 36.0 : 34.0;

    final Widget dotsRow = Row(
      key: const Key('search_color_tone_strip'),
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: <Widget>[
        for (final tone in PhotoColorTone.values)
          _buildColorToneDot(
            tone: tone,
            selected: selectedTone == tone,
            theme: theme,
            duration: duration,
            targetSize: dotTargetSize,
          ),
      ],
    );

    final Widget headerRow = Row(
      children: <Widget>[
        Text(
          isWide ? '按主色调寻影' : '色调',
          style: ThemeTypography.editorialCaptionStyle(
            color: theme.textSecondary,
            fontSize: isCompactPhone ? 11.2 : 12.0,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: (selectedTone != null || isWide)
                ? Text(
                    selectedTone != null
                        ? '${selectedTone.label} · $selectedCount 帧'
                        : '7 色莫兰迪',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: ThemeTypography.monoMetaStyle(
                      color: selectedTone != null
                          ? theme.accent
                          : theme.textSecondary.withValues(alpha: 0.72),
                      fontSize: isCompactPhone ? 10.6 : 11.2,
                      fontWeight: selectedTone != null
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: isWide ? 2 : 0,
        vertical: isCompactPhone ? 2 : 4,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          headerRow,
          SizedBox(height: isCompactPhone ? 4 : 6),
          if (isWide)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: dotsRow,
              ),
            )
          else
            dotsRow,
        ],
      ),
    );
  }

  Widget _buildColorToneDot({
    required PhotoColorTone tone,
    required bool selected,
    required AdaptivePhotoTheme theme,
    required Duration duration,
    required double targetSize,
  }) {
    final isLightSwatch = tone == PhotoColorTone.snowWhite;
    return Semantics(
      button: true,
      selected: selected,
      label: '按色调筛选：${tone.label}',
      child: GestureDetector(
        key: ValueKey<String>('search_color_tone_${tone.storageKey}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _toggleColorTone(tone),
        child: Tooltip(
          message: tone.label,
          child: SizedBox(
            width: targetSize,
            height: targetSize,
            child: Center(
              child: AnimatedContainer(
                duration: duration,
                curve: AppMotion.switchCurve,
                width: selected ? 26 : 22,
                height: selected ? 26 : 22,
                padding: EdgeInsets.all(selected ? 2.4 : 0),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected
                        ? theme.accent
                        : (isLightSwatch
                              ? theme.cardBorderColor
                              : Colors.transparent),
                    width: selected ? 1.5 : 0.7,
                  ),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: tone.swatchColor,
                    border: Border.all(
                      color: theme.textPrimary.withValues(
                        alpha: isLightSwatch ? 0.18 : 0.10,
                      ),
                      width: 0.5,
                    ),
                  ),
                  child: selected
                      ? Icon(
                          Icons.check_rounded,
                          size: 12.5,
                          color: isLightSwatch
                              ? (theme.isLight
                                    ? theme.textPrimary
                                    : theme.pack.opticalShadowInk)
                              : Colors.white,
                        )
                      : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyQueryCatalog({
    required AdaptivePhotoTheme theme,
    required double dpr,
    required int totalClusterCards,
    required bool hasMotionCard,
    required List<LibraryPhotoEntry> motionEntries,
    required List<({VisionCategory category, List<LibraryPhotoEntry> entries})>
    visionClusters,
    required List<String> quickTags,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (totalClusterCards > 0) ...<Widget>[
          Text(
            '按画面找回忆',
            key: const Key('search_vision_clusters_title'),
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 108,
            child: ListView.separated(
              key: const Key('search_vision_clusters_strip'),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: totalClusterCards,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                if (hasMotionCard && index == 0) {
                  final cover = motionEntries.first.photo;
                  return SpringPressable(
                    key: const Key('search_vision_cluster_motion'),
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      final navigator = Navigator.of(context);
                      navigator.pop();
                      if (widget.onOpenMotionMoments != null) {
                        widget.onOpenMotionMoments!();
                      } else {
                        navigator.push<void>(
                          GalleryPageRoute<void>(
                            builder: (_) => MotionMomentsPage(
                              libraryStore: widget.libraryStore,
                              interactionStore: widget.interactionStore,
                              coupleSpaceStore: widget.coupleSpaceStore,
                            ),
                          ),
                        );
                      }
                    },
                    borderRadius: 16,
                    rippleColor: theme.accent,
                    child: _buildClusterCoverCard(
                      theme: theme,
                      cover: cover,
                      dpr: dpr,
                      title: '动态瞬间',
                      countLabel: '${motionEntries.length} 帧',
                      badge: 'LIVE',
                    ),
                  );
                }

                final item =
                    visionClusters[hasMotionCard ? index - 1 : index];
                final cover = item.entries.first.photo;
                return SpringPressable(
                  key: ValueKey<String>(
                    'search_vision_cluster_${item.category.storageKey}',
                  ),
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    Navigator.of(context).pop();
                    openVisionClusterPage(
                      context,
                      theme: theme,
                      libraryStore: widget.libraryStore,
                      interactionStore: widget.interactionStore,
                      category: item.category,
                      coupleSpaceStore: widget.coupleSpaceStore,
                    );
                  },
                  borderRadius: 16,
                  rippleColor: theme.accent,
                  child: _buildClusterCoverCard(
                    theme: theme,
                    cover: cover,
                    dpr: dpr,
                    title: item.category.label,
                    countLabel: '${item.entries.length} 帧',
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 14),
        ],
        if (quickTags.isNotEmpty) ...<Widget>[
          Text(
            '常去的地方与主题',
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: quickTags
                .map((tag) {
                  return SpringPressable(
                    onTap: () => _applyTag(tag),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: OpticalSurfaceCard(
                      theme: theme,
                      borderRadius: 999,
                      compact: true,
                      suppressShadow: true,
                      borderWidth: 0.5,
                      color: theme.surfaceSecondary.withValues(
                        alpha: theme.isLight ? 0.56 : 0.48,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 6.5,
                      ),
                      child: Text(
                        tag,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textPrimary,
                          fontSize: 12.2,
                        ),
                      ),
                    ),
                  );
                })
                .toList(growable: false),
          ),
        ],
      ],
    );
  }

  Widget _buildClusterCoverCard({
    required AdaptivePhotoTheme theme,
    required PhotoItem cover,
    required double dpr,
    required String title,
    required String countLabel,
    String? badge,
  }) {
    return clampResponsiveTextScale(
      context: context,
      maxScale: 1.25,
      child: Container(
        width: 96,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: theme.cardSurfaceBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Image(
              image: PhotoImageProviders.stillForTier(
                cover.assetPath,
                tier: PhotoDecodeTier.microGrid,
                logicalScreenWidth: 160,
                devicePixelRatio: dpr,
                isAnimated: cover.isAnimatedImage,
                sha256: cover.sha256,
              ),
              fit: BoxFit.cover,
              alignment: cover.smartAlignment,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) =>
                  ColoredBox(color: theme.surfaceSecondary),
            ),
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const <double>[0.38, 1.0],
                    colors: <Color>[
                      theme.pack.opticalShadowInk.withValues(alpha: 0.0),
                      theme.pack.opticalShadowInk.withValues(alpha: 0.62),
                    ],
                  ),
                ),
              ),
            ),
            if (badge != null)
              Positioned(
                top: 6,
                left: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    color: theme.pack.opticalShadowInk.withValues(alpha: 0.46),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.20),
                      width: 0.5,
                    ),
                  ),
                  child: Text(
                    badge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.monoMetaStyle(
                      color: Colors.white,
                      fontSize: 8.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              ),
            Positioned(
              left: 8,
              right: 8,
              bottom: 7,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    countLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.monoMetaStyle(
                      color: Colors.white.withValues(alpha: 0.84),
                      fontSize: 10.2,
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

/// 统一高亮文本构造器：支持直接子串与全离线拼音/首字母命中区间高亮。
TextSpan _buildHighlightedTextSpan({
  required String text,
  required String query,
  required TextStyle baseStyle,
  required Color highlightColor,
}) {
  final range = OfflinePinyinHelper.findMatchRange(text, query);
  if (range == null ||
      range.start < 0 ||
      range.end > text.length ||
      range.start >= range.end) {
    return TextSpan(text: text, style: baseStyle);
  }
  return TextSpan(
    style: baseStyle,
    children: <InlineSpan>[
      if (range.start > 0) TextSpan(text: text.substring(0, range.start)),
      TextSpan(
        text: text.substring(range.start, range.end),
        style: baseStyle.copyWith(
          color: highlightColor,
          fontWeight: FontWeight.w600,
        ),
      ),
      if (range.end < text.length) TextSpan(text: text.substring(range.end)),
    ],
  );
}

class _TabletSearchPhotoCard extends StatelessWidget {
  const _TabletSearchPhotoCard({
    required this.item,
    required this.query,
    required this.theme,
    required this.dpr,
    required this.hasVoice,
    required this.onTap,
  });

  final ({LibraryPhotoEntry entry, String matchHint}) item;
  final String query;
  final AdaptivePhotoTheme theme;
  final double dpr;
  final bool hasVoice;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final photo = item.entry.photo;
    final tone = PhotoColorTone.classifyPhoto(photo);
    final String? motionBadge = photo.motionBadgeLabel;

    return SpringPressable(
      onTap: onTap,
      borderRadius: 16,
      rippleColor: theme.accent,
      child: OpticalSurfaceCard(
        theme: theme,
        borderRadius: 16,
        compact: true,
        elevation: 0.72,
        borderWidth: 0.6,
        color: theme.pack.glassFillElevated,
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  Image(
                    image: PhotoImageProviders.stillForTier(
                      photo.assetPath,
                      tier: PhotoDecodeTier.microGrid,
                      logicalScreenWidth: 260,
                      devicePixelRatio: dpr,
                      isAnimated: photo.isAnimatedImage,
                      sha256: photo.sha256,
                    ),
                    fit: BoxFit.cover,
                    alignment: photo.smartAlignment,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => ColoredBox(
                      color: theme.surfaceSecondary,
                      child: Center(
                        child: Icon(
                          Icons.broken_image_outlined,
                          size: 24,
                          color: theme.textSecondary,
                        ),
                      ),
                    ),
                  ),
                  if (motionBadge != null || hasVoice)
                    Positioned(
                      top: 7,
                      right: 7,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (motionBadge != null)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5.5,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(6),
                                color: theme.pack.opticalShadowInk.withValues(
                                  alpha: 0.46,
                                ),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.20),
                                  width: 0.5,
                                ),
                              ),
                              child: Text(
                                motionBadge,
                                style: ThemeTypography.monoMetaStyle(
                                  color: Colors.white,
                                  fontSize: 8.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          if (hasVoice) ...<Widget>[
                            if (motionBadge != null) const SizedBox(width: 4),
                            Container(
                              padding: const EdgeInsets.all(3.5),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.pack.opticalShadowInk.withValues(
                                  alpha: 0.46,
                                ),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.20),
                                  width: 0.5,
                                ),
                              ),
                              child: const Icon(
                                Icons.graphic_eq_rounded,
                                size: 11,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
              child: clampResponsiveTextScale(
                context: context,
                maxScale: 1.25,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      photo.dateLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2.5),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Container(
                          width: 6.5,
                          height: 6.5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: tone.swatchColor,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: 0.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4.5),
                        Flexible(
                          child: Text.rich(
                            _buildHighlightedTextSpan(
                              text: item.matchHint,
                              query: query,
                              baseStyle: ThemeTypography.metaStyle(
                                color: theme.textPrimary,
                                fontSize: 11.6,
                                height: 1.25,
                              ),
                              highlightColor: theme.accent,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchAlbumRow extends StatelessWidget {
  const _SearchAlbumRow({
    required this.album,
    required this.query,
    required this.theme,
    required this.dpr,
    required this.onTap,
    this.coverPhoto,
    this.visiblePhotoCount,
  });

  final AlbumModel album;
  final PhotoItem? coverPhoto;
  final int? visiblePhotoCount;
  final String query;
  final AdaptivePhotoTheme theme;
  final double dpr;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cover = coverPhoto;
    final int photoCount = visiblePhotoCount ?? album.photos.length;
    final Alignment coverAlign = album.hasCustomCoverCrop
        ? album.coverAlignment
        : (cover?.smartAlignment ?? Alignment.center);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        rippleColor: theme.accent,
        child: OpticalSurfaceCard(
          theme: theme,
          borderRadius: 16,
          compact: true,
          suppressShadow: true,
          padding: const EdgeInsets.all(10),
          child: Row(
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: cover != null
                      ? Image(
                          image: PhotoImageProviders.stillForTier(
                            cover.assetPath,
                            tier: PhotoDecodeTier.microGrid,
                            logicalScreenWidth: 360,
                            devicePixelRatio: dpr,
                            isAnimated: cover.isAnimatedImage,
                            sha256: cover.sha256,
                          ),
                          fit: BoxFit.cover,
                          alignment: coverAlign,
                          errorBuilder: (_, _, _) => ColoredBox(
                            color: theme.accentSoft,
                            child: Icon(
                              Icons.photo_album_outlined,
                              size: 20,
                              color: theme.accent,
                            ),
                          ),
                        )
                      : ColoredBox(
                          color: theme.accentSoft,
                          child: Icon(
                            Icons.photo_album_outlined,
                            size: 20,
                            color: theme.accent,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text.rich(
                      _buildHighlightedTextSpan(
                        text: album.title,
                        query: query,
                        baseStyle: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 14.8,
                          fontWeight: FontWeight.w500,
                        ),
                        highlightColor: theme.accent,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      album.category.trim().isNotEmpty
                          ? '${album.category} · ${album.date} · $photoCount 帧'
                          : '${album.date} · $photoCount 帧',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.4,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: theme.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchPhotoRow extends StatelessWidget {
  const _SearchPhotoRow({
    required this.item,
    required this.query,
    required this.theme,
    required this.dpr,
    required this.hasVoice,
    required this.onTap,
  });

  final ({LibraryPhotoEntry entry, String matchHint}) item;
  final String query;
  final AdaptivePhotoTheme theme;
  final double dpr;
  final bool hasVoice;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final photo = item.entry.photo;
    final tone = PhotoColorTone.classifyPhoto(photo);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        rippleColor: theme.accent,
        child: OpticalSurfaceCard(
          theme: theme,
          borderRadius: 16,
          compact: true,
          suppressShadow: true,
          padding: const EdgeInsets.all(10),
          child: Row(
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Image(
                    image: PhotoImageProviders.stillForTier(
                      photo.assetPath,
                      tier: PhotoDecodeTier.microGrid,
                      logicalScreenWidth: 360,
                      devicePixelRatio: dpr,
                      isAnimated: photo.isAnimatedImage,
                      sha256: photo.sha256,
                    ),
                    fit: BoxFit.cover,
                    alignment: photo.smartAlignment,
                    errorBuilder: (_, _, _) => ColoredBox(
                      color: theme.accentSoft,
                      child: Icon(
                        Icons.broken_image_outlined,
                        size: 20,
                        color: theme.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text.rich(
                      _buildHighlightedTextSpan(
                        text: item.matchHint,
                        query: query,
                        baseStyle: ThemeTypography.bodyStyle(
                          color: theme.textPrimary,
                          fontSize: 13.8,
                          height: 1.35,
                        ),
                        highlightColor: theme.accent,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: <Widget>[
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: tone.swatchColor,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: 0.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            '${item.entry.album.title} · ${photo.dateLabel} ${photo.timeLabel}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.monoMetaStyle(
                              color: theme.textSecondary,
                              fontSize: 11.2,
                            ),
                          ),
                        ),
                        if (hasVoice) ...<Widget>[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.graphic_eq_rounded,
                            size: 13,
                            color: theme.accent,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: theme.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}
