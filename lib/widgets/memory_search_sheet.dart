import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/vision_cluster_model.dart';
import '../pages/motion_moments_page.dart';
import '../pages/vision_cluster_page.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/offline_vision_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../utils/offline_pinyin_helper.dart';
import 'gallery_modal_sheet.dart';
import 'gallery_page_route.dart';
import 'lazy_layout_helpers.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// V10 全局回忆搜索面板：
/// - 全离线中文全拼 / 首字母 / 中英混合容错搜索 + 命中原字实时高亮；
/// - 5 枚极净多维组合轻胶囊（双人合照 / 实况动图 / 有留声 / 有悄悄话 / 精选）；
/// - 7 枚莫兰迪/自然主色调圆点筛选（零额外算力，支持外部传入 [initialColorToneKey] 一键直达）；
/// - 完整保留原生 SQLite WAL/FTS 检索与空态智能视觉聚落横滑入口。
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
}) {
  V3HapticsBridge.trigger('light_tap');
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
        theme: theme,
        onOpenAlbum: onOpenAlbum,
        onOpenPhoto: onOpenPhoto,
        onOpenMotionMoments: onOpenMotionMoments,
        initialColorToneKey: initialColorToneKey,
      );
    },
  );
}

class _MemorySearchSheetBody extends StatefulWidget {
  const _MemorySearchSheetBody({
    required this.libraryStore,
    required this.interactionStore,
    required this.theme,
    required this.onOpenAlbum,
    required this.onOpenPhoto,
    this.onOpenMotionMoments,
    this.initialColorToneKey,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final AdaptivePhotoTheme theme;
  final ValueChanged<AlbumModel> onOpenAlbum;
  final void Function(List<LibraryPhotoEntry> entries, int index) onOpenPhoto;
  final VoidCallback? onOpenMotionMoments;
  final String? initialColorToneKey;

  @override
  State<_MemorySearchSheetBody> createState() => _MemorySearchSheetBodyState();
}

class _MemorySearchSheetBodyState extends State<_MemorySearchSheetBody> {
  final TextEditingController _queryCtrl = TextEditingController();
  Timer? _queryDebounce;
  String _query = '';
  int _nativeQueryGen = 0;
  List<SearchIndexMatch> _nativeMatches = const <SearchIndexMatch>[];
  late PhotoSearchFilter _filter;

  // 按 libraryRevision 缓存单遍视觉聚落、快捷标签、动态照片与主色调计数，避免键盘弹出期间重复扫描。
  int _cachedLibRev = -1;
  Map<VisionCategory, List<LibraryPhotoEntry>> _cachedClusterMap =
      const <VisionCategory, List<LibraryPhotoEntry>>{};
  List<({VisionCategory category, List<LibraryPhotoEntry> entries})>
  _cachedNonEmptyClusters =
      const <({VisionCategory category, List<LibraryPhotoEntry> entries})>[];
  List<String> _cachedQuickTags = const <String>[];
  List<LibraryPhotoEntry> _cachedMotionEntries = const <LibraryPhotoEntry>[];
  Map<PhotoColorTone, int> _cachedColorToneCounts =
      const <PhotoColorTone, int>{};

  @override
  void initState() {
    super.initState();
    final initialTone = PhotoColorTone.fromKey(widget.initialColorToneKey);
    _filter = PhotoSearchFilter(colorTone: initialTone);
  }

  void _ensureCatalogMemoized() {
    final int libRev = widget.libraryStore.libraryRevision;
    if (libRev == _cachedLibRev) return;
    _cachedLibRev = libRev;
    _cachedClusterMap = widget.libraryStore.publicVisionClusters();
    _cachedNonEmptyClusters = List.unmodifiable(
      <({VisionCategory category, List<LibraryPhotoEntry> entries})>[
        for (final cat in VisionCategory.values)
          if ((_cachedClusterMap[cat] ?? const <LibraryPhotoEntry>[])
              .isNotEmpty)
            (category: cat, entries: _cachedClusterMap[cat]!),
      ],
    );
    _cachedQuickTags = _buildQuickTags();
    _cachedMotionEntries = widget.libraryStore.motionPhotoCount > 0
        ? widget.libraryStore.allMotionPhotoEntries()
        : const <LibraryPhotoEntry>[];
    _cachedColorToneCounts = widget.libraryStore.publicColorToneCounts();
  }

  @override
  void dispose() {
    _queryDebounce?.cancel();
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _runNativeSearch(String rawQuery) async {
    final trimmed = rawQuery.trim();
    final gen = ++_nativeQueryGen;
    if (trimmed.isEmpty) {
      if (mounted && _nativeMatches.isNotEmpty) {
        setState(() => _nativeMatches = const <SearchIndexMatch>[]);
      }
      return;
    }
    final matches = await OfflineVisionService.instance.querySearchIndex(
      trimmed,
      limit: 60,
    );
    if (!mounted || gen != _nativeQueryGen) return;
    setState(() => _nativeMatches = matches);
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

  bool _photoHasWhisper(PhotoItem photo) =>
      widget.interactionStore.whispersFor(photo).isNotEmpty;

  bool _photoHasVoice(PhotoItem photo) =>
      widget.interactionStore.hasVoiceNote(photo.id);

  bool _photoIsFeatured(PhotoItem photo) =>
      widget.interactionStore.isFeaturedPhoto(photo.id);

  bool _matchesActiveFilter(PhotoItem photo) {
    if (_filter.isEmpty) return true;
    if (_filter.onlyCouple && !photo.isCouplePhoto) return false;
    if (_filter.onlyMotion && !photo.isMotion) return false;
    if (_filter.onlyWithVoice && !_photoHasVoice(photo)) return false;
    if (_filter.onlyWithWhisper && !_photoHasWhisper(photo)) return false;
    if (_filter.onlyFeatured && !_photoIsFeatured(photo)) return false;
    if (_filter.colorTone != null &&
        !PhotoColorTone.tonesForPhoto(photo).contains(_filter.colorTone)) {
      return false;
    }
    return true;
  }

  String _buildFacetHint(LibraryPhotoEntry entry) {
    final photo = entry.photo;
    final tags = <String>[];
    if (_filter.colorTone != null) {
      tags.add(_filter.colorTone!.label);
    }
    if (_filter.onlyCouple) tags.add('双人合照');
    if (_filter.onlyMotion) tags.add(photo.motionBadgeLabel ?? '实况');
    if (_filter.onlyWithVoice) tags.add('有留声');
    if (_filter.onlyWithWhisper) tags.add('悄悄话');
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
    final trashedIds = widget.libraryStore.trashItems
        .expand((item) => item.allPhotos)
        .map((p) => p.id)
        .toSet();

    // 仅激活多维轻胶囊或主色调筛选、未输入文字时：直接单遍筛选公开活跃照片
    if (trimmed.isEmpty) {
      if (_filter.isEmpty) {
        return const <({LibraryPhotoEntry entry, String matchHint})>[];
      }
      final filtered = LibraryQuerySelector.filterByFacets(
        widget.libraryStore.orderedPhotoEntries,
        _filter,
        hasVoice: _photoHasVoice,
        hasWhisper: _photoHasWhisper,
        isFeatured: _photoIsFeatured,
        trashedPhotoIds: trashedIds,
      );
      return filtered
          .map((entry) => (entry: entry, matchHint: _buildFacetHint(entry)))
          .toList(growable: false);
    }

    final local = widget.libraryStore.searchPhotos(
      trimmed,
      userWhispersFor: (photo) =>
          widget.interactionStore.userWhispersFor(photo.id),
    );
    final publicById = <String, LibraryPhotoEntry>{
      for (final entry in widget.libraryStore.allPhotoEntries())
        if (!trashedIds.contains(entry.photo.id) &&
            LibraryQuerySelector.isPublicSafeAssetPath(entry.photo.assetPath))
          entry.photo.id: entry,
    };

    final merged = <({LibraryPhotoEntry entry, String matchHint})>[];
    final seenIds = <String>{};

    // 1. 优先纳入口径一致的原生 SQLite WAL/FTS 毫秒级命中（严格限定公开活跃相册）
    for (final m in _nativeMatches) {
      final entry = publicById[m.photoId];
      if (entry == null || !_matchesActiveFilter(entry.photo)) continue;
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
          !LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath)) {
        continue;
      }
      if (!_matchesActiveFilter(photo)) continue;
      if (seenIds.add(photo.id)) {
        merged.add(item);
      }
    }

    // 3. 结合 VisionCategory 自然词与拼音关键词匹配离线 autoTags（复用单遍聚落缓存）
    _ensureCatalogMemoized();
    final matchedCats = _matchVisionCategories(trimmed);
    for (final cat in matchedCats) {
      final catEntries =
          _cachedClusterMap[cat] ?? const <LibraryPhotoEntry>[];
      for (final entry in catEntries) {
        if (!_matchesActiveFilter(entry.photo)) continue;
        if (seenIds.add(entry.photo.id)) {
          merged.add((entry: entry, matchHint: '智能聚落 · ${cat.label}'));
        }
      }
    }
    return merged;
  }

  List<({VisionCategory category, List<LibraryPhotoEntry> entries})>
  _nonEmptyVisionClusters() {
    _ensureCatalogMemoized();
    return _cachedNonEmptyClusters;
  }

  List<String> _buildQuickTags() {
    final tags = <String>{};
    for (final entry in widget.libraryStore.orderedPhotoEntries) {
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

  void _clearAllFilters() {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _filter = PhotoSearchFilter.empty;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final reduceMotion = AppMotion.reduceMotionOf(context);

    _ensureCatalogMemoized();
    final quickTags = _cachedQuickTags;
    final trimmed = _query.trim();
    final hasSearchOrFilter = trimmed.isNotEmpty || _filter.isNotEmpty;

    final matchedAlbums = (trimmed.isEmpty || _filter.isNotEmpty)
        ? const <AlbumModel>[]
        : widget.libraryStore.searchAlbums(trimmed);
    final matchedPhotos = hasSearchOrFilter
        ? _mergeMatchedPhotos(trimmed)
        : const <({LibraryPhotoEntry entry, String matchHint})>[];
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
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.surfaceSecondary,
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.search_rounded,
                        size: 19,
                        color: theme.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const Key('memory_search_input'),
                          controller: _queryCtrl,
                          autofocus: _filter.colorTone == null,
                          onChanged: _changeQuery,
                          onSubmitted: (value) =>
                              _changeQuery(value, immediately: true),
                          style: ThemeTypography.bodyStyle(
                            color: theme.textPrimary,
                            fontSize: 14.2,
                            height: 1.25,
                          ),
                          cursorColor: theme.accent,
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: '搜地点、拼音(如 dali/dl)、聚落或悄悄话…',
                            hintStyle: ThemeTypography.editorialCaptionStyle(
                              color: theme.textSecondary.withValues(
                                alpha: 0.72,
                              ),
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
                              _nativeQueryGen++;
                              setState(() {
                                _query = '';
                                _nativeMatches = const <SearchIndexMatch>[];
                              });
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
              ),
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
          ),
          const SizedBox(height: 10),
          _buildFacetCapsulesRow(theme, reduceMotion),
          const SizedBox(height: 10),
          _buildColorToneStrip(theme, reduceMotion),
          const SizedBox(height: 12),
          Flexible(
            child: !hasSearchOrFilter
                ? _buildEmptyQueryCatalog(
                    theme: theme,
                    dpr: dpr,
                    totalClusterCards: totalClusterCards,
                    hasMotionCard: hasMotionCard,
                    motionEntries: motionEntries,
                    visionClusters: visionClusters,
                    quickTags: quickTags,
                  )
                : (matchedAlbums.isEmpty && matchedPhotos.isEmpty)
                ? SingleChildScrollView(
                    child: GalleryEmptyState(
                      theme: theme,
                      illustration: GalleryEmptyIllustration.searchLens,
                      title: trimmed.isNotEmpty
                          ? '没有找到与「$trimmed」相关的记忆'
                          : '当前筛选条件下暂无匹配照片',
                      subtitle: _filter.isNotEmpty
                          ? '试试放宽胶囊筛选或切换另一种莫兰迪色调'
                          : '支持中文、全拼（如 dali）与首字母（如 dl）快速找图',
                      actionLabel: _filter.isNotEmpty ? '清空筛选条件' : null,
                      actionKey: const Key('search_clear_filters_empty_btn'),
                      onAction: _filter.isNotEmpty ? _clearAllFilters : null,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 28,
                      ),
                    ),
                  )
                : _buildResults(
                    matchedAlbums,
                    matchedPhotos,
                    trimmed,
                    theme,
                    dpr,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildFacetCapsulesRow(AdaptivePhotoTheme theme, bool reduceMotion) {
    final duration = reduceMotion ? Duration.zero : AppMotion.quickSwitch;
    final facets = <({Key key, String label, IconData icon, bool selected, VoidCallback onTap})>[
      (
        key: const Key('search_facet_couple'),
        label: '双人合照',
        icon: Icons.people_outline_rounded,
        selected: _filter.onlyCouple,
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          setState(
            () => _filter = _filter.copyWith(onlyCouple: !_filter.onlyCouple),
          );
        },
      ),
      (
        key: const Key('search_facet_motion'),
        label: '实况动图',
        icon: Icons.motion_photos_on_outlined,
        selected: _filter.onlyMotion,
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          setState(
            () => _filter = _filter.copyWith(onlyMotion: !_filter.onlyMotion),
          );
        },
      ),
      (
        key: const Key('search_facet_voice'),
        label: '有留声',
        icon: Icons.graphic_eq_rounded,
        selected: _filter.onlyWithVoice,
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          setState(
            () => _filter = _filter.copyWith(
              onlyWithVoice: !_filter.onlyWithVoice,
            ),
          );
        },
      ),
      (
        key: const Key('search_facet_whisper'),
        label: '有悄悄话',
        icon: Icons.chat_bubble_outline_rounded,
        selected: _filter.onlyWithWhisper,
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          setState(
            () => _filter = _filter.copyWith(
              onlyWithWhisper: !_filter.onlyWithWhisper,
            ),
          );
        },
      ),
      (
        key: const Key('search_facet_featured'),
        label: '精选',
        icon: Icons.favorite_border_rounded,
        selected: _filter.onlyFeatured,
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          setState(
            () => _filter = _filter.copyWith(
              onlyFeatured: !_filter.onlyFeatured,
            ),
          );
        },
      ),
    ];

    return SizedBox(
      height: 34,
      child: ListView.separated(
        key: const Key('search_facet_capsules_strip'),
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        itemCount: facets.length + (_filter.isNotEmpty ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(width: 7),
        itemBuilder: (context, index) {
          if (_filter.isNotEmpty && index == facets.length) {
            return Semantics(
              button: true,
              label: '重置筛选',
              child: SpringPressable(
                key: const Key('search_facet_reset_btn'),
                onTap: _clearAllFilters,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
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
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.refresh_rounded,
                        size: 13,
                        color: theme.textSecondary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '重置',
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          final item = facets[index];
          return Semantics(
            button: true,
            selected: item.selected,
            label: item.label,
            child: SpringPressable(
              key: item.key,
              onTap: item.onTap,
              borderRadius: 999,
              rippleColor: theme.accent,
              child: AnimatedContainer(
                duration: duration,
                curve: AppMotion.switchCurve,
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: item.selected
                      ? theme.controlActiveBg
                      : theme.cardSurfaceBg,
                  border: Border.all(
                    color: item.selected
                        ? theme.controlActiveBg
                        : theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      item.icon,
                      size: 13.5,
                      color: item.selected
                          ? theme.controlActiveFg
                          : theme.textSecondary,
                    ),
                    const SizedBox(width: 4.5),
                    Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: item.selected
                            ? theme.controlActiveFg
                            : theme.textPrimary,
                        fontSize: 11.8,
                        fontWeight: item.selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildColorToneStrip(AdaptivePhotoTheme theme, bool reduceMotion) {
    final duration = reduceMotion ? Duration.zero : AppMotion.quickSwitch;
    final selectedTone = _filter.colorTone;
    final selectedCount = selectedTone == null
        ? 0
        : (_cachedColorToneCounts[selectedTone] ?? 0);

    return OpticalSurfaceCard(
      theme: theme,
      borderRadius: 16,
      compact: true,
      suppressShadow: true,
      color: theme.surfaceSecondary.withValues(
        alpha: theme.isLight ? 0.65 : 0.72,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '按主色调寻影',
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 11.4,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  selectedTone != null
                      ? '${selectedTone.label} · $selectedCount 帧'
                      : '7 色莫兰迪色谱 · 零算力直筛',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: ThemeTypography.monoMetaStyle(
                    color: selectedTone != null
                        ? theme.accent
                        : theme.textSecondary.withValues(alpha: 0.76),
                    fontSize: 11.0,
                    fontWeight: selectedTone != null
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            key: const Key('search_color_tone_strip'),
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: <Widget>[
                for (var i = 0; i < PhotoColorTone.values.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(width: 10),
                  _buildColorToneDot(
                    tone: PhotoColorTone.values[i],
                    selected: selectedTone == PhotoColorTone.values[i],
                    theme: theme,
                    duration: duration,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildColorToneDot({
    required PhotoColorTone tone,
    required bool selected,
    required AdaptivePhotoTheme theme,
    required Duration duration,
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
            width: 32,
            height: 32,
            child: Center(
              child: AnimatedContainer(
                duration: duration,
                curve: AppMotion.switchCurve,
                width: selected ? 28 : 24,
                height: selected ? 28 : 24,
                padding: EdgeInsets.all(selected ? 2.5 : 0),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected
                        ? theme.accent
                        : (isLightSwatch
                              ? theme.cardBorderColor
                              : Colors.transparent),
                    width: selected ? 1.6 : 0.8,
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
                      width: 0.6,
                    ),
                  ),
                  child: selected
                      ? Icon(
                          Icons.check_rounded,
                          size: 13,
                          color: isLightSwatch
                              ? const Color(0xFF2F2A26)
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
    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (totalClusterCards > 0) ...<Widget>[
            Text(
              '智能视觉聚落',
              key: const Key('search_vision_clusters_title'),
              style: ThemeTypography.editorialCaptionStyle(
                color: theme.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 10),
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
            const SizedBox(height: 16),
          ],
          Text(
            '常去的地方与主题',
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 10),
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
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 7,
                      ),
                      child: Text(
                        tag,
                        style: ThemeTypography.metaStyle(
                          color: theme.textPrimary,
                          fontSize: 12.4,
                        ),
                      ),
                    ),
                  );
                })
                .toList(growable: false),
          ),
        ],
      ),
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
    return Container(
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
          const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: <double>[0.35, 1.0],
                  colors: <Color>[Color(0x001E1B18), Color(0xB81E1B18)],
                ),
              ),
            ),
          ),
          if (badge != null)
            Positioned(
              top: 6,
              left: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  color: const Color(0x991E1B18),
                ),
                child: Text(
                  badge,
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
    );
  }

  Widget _buildResults(
    List<AlbumModel> albums,
    List<({LibraryPhotoEntry entry, String matchHint})> photos,
    String query,
    AdaptivePhotoTheme theme,
    double dpr,
  ) {
    final albumRows = albums.isEmpty ? 0 : albums.length + 2;
    Widget heading(String label) => Padding(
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

    final totalItems = albumRows + (photos.isEmpty ? 0 : photos.length + 1);
    return BoundedLazyList(
      itemCount: totalItems,
      estimatedItemExtent: 68,
      fallbackMaxHeight: 420,
      child: ListView.builder(
        itemCount: totalItems,
        itemBuilder: (context, index) {
          if (index < albumRows) {
            if (index == 0) return heading('匹配的影集（${albums.length}）');
            if (index == albumRows - 1) return const SizedBox(height: 12);
            final album = albums[index - 1];
            return _SearchAlbumRow(
              album: album,
              query: query,
              theme: theme,
              dpr: dpr,
              onTap: () {
                Navigator.of(context).pop();
                widget.onOpenAlbum(album);
              },
            );
          }
          if (index == albumRows) {
            final label = _filter.colorTone != null && query.isEmpty
                ? '${_filter.colorTone!.label} · 匹配的瞬间（${photos.length}）'
                : '匹配的瞬间与悄悄话（${photos.length}）';
            return heading(label);
          }
          final photoIndex = index - albumRows - 1;
          return _SearchPhotoRow(
            item: photos[photoIndex],
            query: query,
            theme: theme,
            dpr: dpr,
            hasVoice: _photoHasVoice(photos[photoIndex].entry.photo),
            onTap: () {
              final entries = photos
                  .map((photo) => photo.entry)
                  .toList(growable: false);
              Navigator.of(context).pop();
              widget.onOpenPhoto(entries, photoIndex);
            },
          );
        },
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

class _SearchAlbumRow extends StatelessWidget {
  const _SearchAlbumRow({
    required this.album,
    required this.query,
    required this.theme,
    required this.dpr,
    required this.onTap,
  });

  final AlbumModel album;
  final String query;
  final AdaptivePhotoTheme theme;
  final double dpr;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cover = album.coverPhotoOrNull;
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
                          ? '${album.category} · ${album.date} · ${album.photos.length} 帧'
                          : '${album.date} · ${album.photos.length} 帧',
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
