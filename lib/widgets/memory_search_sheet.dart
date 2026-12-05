import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/vision_cluster_model.dart';
import '../pages/motion_moments_page.dart';
import '../pages/vision_cluster_page.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/offline_vision_service.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'gallery_page_route.dart';
import 'lazy_layout_helpers.dart';
import 'liquid_glass.dart';
import 'spring_pressable.dart';

/// 全局回忆搜索面板：
/// 支持搜索相册名称/分类/副标题、照片短句/地点/日期/天气以及双人悄悄话，
/// 并支持一键点击快捷地点或分类标签快速检索。
Future<void> showMemorySearchSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required AdaptivePhotoTheme theme,
  required ValueChanged<AlbumModel> onOpenAlbum,
  required void Function(List<LibraryPhotoEntry> entries, int index)
  onOpenPhoto,
  VoidCallback? onOpenMotionMoments,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return _MemorySearchSheetBody(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        theme: theme,
        onOpenAlbum: onOpenAlbum,
        onOpenPhoto: onOpenPhoto,
        onOpenMotionMoments: onOpenMotionMoments,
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
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final AdaptivePhotoTheme theme;
  final ValueChanged<AlbumModel> onOpenAlbum;
  final void Function(List<LibraryPhotoEntry> entries, int index) onOpenPhoto;
  final VoidCallback? onOpenMotionMoments;

  @override
  State<_MemorySearchSheetBody> createState() => _MemorySearchSheetBodyState();
}

class _MemorySearchSheetBodyState extends State<_MemorySearchSheetBody> {
  final TextEditingController _queryCtrl = TextEditingController();
  Timer? _queryDebounce;
  String _query = '';
  int _nativeQueryGen = 0;
  List<SearchIndexMatch> _nativeMatches = const <SearchIndexMatch>[];

  // 按 libraryRevision 缓存单遍视觉聚落、快捷标签与动态照片列表，杜绝键盘弹出期间每帧重复全库扫描。
  int _cachedLibRev = -1;
  Map<VisionCategory, List<LibraryPhotoEntry>> _cachedClusterMap =
      const <VisionCategory, List<LibraryPhotoEntry>>{};
  List<({VisionCategory category, List<LibraryPhotoEntry> entries})>
  _cachedNonEmptyClusters =
      const <({VisionCategory category, List<LibraryPhotoEntry> entries})>[];
  List<String> _cachedQuickTags = const <String>[];
  List<LibraryPhotoEntry> _cachedMotionEntries = const <LibraryPhotoEntry>[];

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

  List<({LibraryPhotoEntry entry, String matchHint})> _mergeMatchedPhotos(
    String trimmed,
  ) {
    final local = widget.libraryStore.searchPhotos(
      trimmed,
      userWhispersFor: (photo) =>
          widget.interactionStore.userWhispersFor(photo.id),
    );
    final publicById = <String, LibraryPhotoEntry>{
      for (final entry in widget.libraryStore.allPhotoEntries())
        entry.photo.id: entry,
    };

    final merged = <({LibraryPhotoEntry entry, String matchHint})>[];
    final seenIds = <String>{};

    // 1. 优先纳入口径一致的原生 SQLite WAL/FTS 毫秒级命中（严格限定公开活跃相册）
    for (final m in _nativeMatches) {
      final entry = publicById[m.photoId];
      if (entry == null || !seenIds.add(entry.photo.id)) continue;
      final hint = switch (m.matchedField) {
        'autoTags' =>
          entry.photo.caption.isNotEmpty
              ? '${entry.photo.caption} · 智能识图'
              : '智能识图命中',
        'whispers' => '悄悄话命中',
        'location' => entry.photo.location,
        'weather' => entry.photo.weatherTag,
        'date' => entry.photo.dateLabel,
        _ => entry.photo.caption.isNotEmpty
            ? entry.photo.caption
            : entry.album.title,
      };
      merged.add((entry: entry, matchHint: hint));
    }

    // 2. 合并本地精确子串检索结果
    for (final item in local) {
      if (seenIds.add(item.entry.photo.id)) {
        merged.add(item);
      }
    }

    // 3. 结合 VisionCategory 自然词关键词匹配离线 autoTags（复用单遍聚落缓存）
    _ensureCatalogMemoized();
    final matchedCats = VisionCategory.matchQueryKeywords(trimmed);
    for (final cat in matchedCats) {
      final catEntries =
          _cachedClusterMap[cat] ?? const <LibraryPhotoEntry>[];
      for (final entry in catEntries) {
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
    _queryDebounce = Timer(const Duration(milliseconds: 150), () {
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

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final size = MediaQuery.sizeOf(context);
    final topPadding = MediaQuery.paddingOf(context).top;
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final bottomOffset = math.max(viewInsetsBottom, bottomPadding);
    final double availableH =
        size.height - topPadding - bottomOffset - 24;
    final double ceilingH =
        (size.height * 0.88) > 220.0 ? (size.height * 0.88) : 220.0;
    final maxH = availableH.clamp(220.0, ceilingH);
    final dpr = MediaQuery.devicePixelRatioOf(context);

    _ensureCatalogMemoized();
    final quickTags = _cachedQuickTags;
    final trimmed = _query.trim();

    final matchedAlbums = trimmed.isEmpty
        ? const <AlbumModel>[]
        : widget.libraryStore.searchAlbums(trimmed);
    final matchedPhotos = trimmed.isEmpty
        ? const <({LibraryPhotoEntry entry, String matchHint})>[]
        : _mergeMatchedPhotos(trimmed);
    final visionClusters = trimmed.isEmpty
        ? _nonEmptyVisionClusters()
        : const <({VisionCategory category, List<LibraryPhotoEntry> entries})>[];
    final motionEntries = trimmed.isEmpty
        ? _cachedMotionEntries
        : const <LibraryPhotoEntry>[];
    final bool hasMotionCard = motionEntries.isNotEmpty;
    final int totalClusterCards =
        (hasMotionCard ? 1 : 0) + visionClusters.length;

    return Padding(
      padding: EdgeInsets.fromLTRB(10, 0, 10, bottomOffset + 10),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: LiquidGlassContainer(
          theme: theme,
          fillColor: theme.glassFillElevated,
          borderRadius: 28,
          enableBlur: false,
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Center(
                child: Container(
                  width: 36,
                  height: 3.5,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(99),
                    color: theme.textSecondary.withValues(alpha: 0.32),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.paperFrameBg,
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
                              controller: _queryCtrl,
                              autofocus: true,
                              onChanged: _changeQuery,
                              onSubmitted: (value) =>
                                  _changeQuery(value, immediately: true),
                              style: AppTheme.bodyStyle.copyWith(
                                fontSize: 14.5,
                                color: theme.textPrimary,
                              ),
                              cursorColor: theme.accent,
                              decoration: InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                hintText: '搜相册、海边、美食、双人合照或悄悄话…',
                                hintStyle: TextStyle(
                                  fontSize: 13.5,
                                  color: theme.textSecondary.withValues(
                                    alpha: 0.72,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (trimmed.isNotEmpty)
                            GestureDetector(
                              onTap: () {
                                _queryCtrl.clear();
                                _nativeQueryGen++;
                                setState(() {
                                  _query = '';
                                  _nativeMatches = const <SearchIndexMatch>[];
                                });
                              },
                              child: Icon(
                                Icons.cancel_rounded,
                                size: 17,
                                color: theme.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                      '取消',
                      style: TextStyle(
                        color: theme.textSecondary,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Flexible(
                child: trimmed.isEmpty
                    ? SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            if (totalClusterCards > 0) ...<Widget>[
                              Text(
                                '智能视觉聚落',
                                key: const Key('search_vision_clusters_title'),
                                style: AppTheme.secondaryMetaStyle.copyWith(
                                  fontSize: 12,
                                  color: theme.textSecondary,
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
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(width: 10),
                                  itemBuilder: (context, index) {
                                    // 首位补充「动态瞬间」小封面卡（当库内有实况/动图时）
                                    if (hasMotionCard && index == 0) {
                                      final cover = motionEntries.first.photo;
                                      return SpringPressable(
                                        key: const Key(
                                          'search_vision_cluster_motion',
                                        ),
                                        onTap: () {
                                          V3HapticsBridge.trigger('light_tap');
                                          final navigator =
                                              Navigator.of(context);
                                          navigator.pop();
                                          if (widget.onOpenMotionMoments !=
                                              null) {
                                            widget.onOpenMotionMoments!();
                                          } else {
                                            navigator.push<void>(
                                              GalleryPageRoute<void>(
                                                builder: (_) =>
                                                    MotionMomentsPage(
                                                  libraryStore:
                                                      widget.libraryStore,
                                                  interactionStore:
                                                      widget.interactionStore,
                                                ),
                                              ),
                                            );
                                          }
                                        },
                                        borderRadius: 16,
                                        rippleColor: theme.accent,
                                        child: Container(
                                          width: 96,
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(16),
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
                                                image: PhotoImageProviders
                                                    .stillForTier(
                                                  cover.assetPath,
                                                  tier:
                                                      PhotoDecodeTier.microGrid,
                                                  logicalScreenWidth: 160,
                                                  devicePixelRatio: dpr,
                                                  isAnimated:
                                                      cover.isAnimatedImage,
                                                  sha256: cover.sha256,
                                                ),
                                                fit: BoxFit.cover,
                                                gaplessPlayback: true,
                                                errorBuilder: (_, _, _) =>
                                                    ColoredBox(
                                                  color: theme.surfaceSecondary,
                                                ),
                                              ),
                                              const IgnorePointer(
                                                child: DecoratedBox(
                                                  decoration: BoxDecoration(
                                                    gradient: LinearGradient(
                                                      begin:
                                                          Alignment.topCenter,
                                                      end: Alignment
                                                          .bottomCenter,
                                                      stops: <double>[
                                                        0.35,
                                                        1.0,
                                                      ],
                                                      colors: <Color>[
                                                        Color(0x001E1B18),
                                                        Color(0xB81E1B18),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              Positioned(
                                                top: 6,
                                                left: 6,
                                                child: Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 5,
                                                    vertical: 2,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                      6,
                                                    ),
                                                    color: const Color(
                                                      0x991E1B18,
                                                    ),
                                                  ),
                                                  child: const Text(
                                                    'LIVE',
                                                    style: TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 8.5,
                                                      fontWeight:
                                                          FontWeight.w700,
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
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: <Widget>[
                                                    const Text(
                                                      '动态瞬间',
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 12,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                    ),
                                                    Text(
                                                      '${motionEntries.length} 帧',
                                                      style: TextStyle(
                                                        color: Colors.white
                                                            .withValues(
                                                          alpha: 0.84,
                                                        ),
                                                        fontSize: 10.2,
                                                        fontFeatures:
                                                            ThemeTypography
                                                                .tabularFigures,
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

                                    final item = visionClusters[
                                        hasMotionCard ? index - 1 : index];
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
                                          interactionStore:
                                              widget.interactionStore,
                                          category: item.category,
                                        );
                                      },
                                      borderRadius: 16,
                                      rippleColor: theme.accent,
                                      child: Container(
                                        width: 96,
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(16),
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
                                              image:
                                                  PhotoImageProviders.stillForTier(
                                                cover.assetPath,
                                                tier: PhotoDecodeTier.microGrid,
                                                logicalScreenWidth: 160,
                                                devicePixelRatio: dpr,
                                                isAnimated:
                                                    cover.isAnimatedImage,
                                                sha256: cover.sha256,
                                              ),
                                              fit: BoxFit.cover,
                                              gaplessPlayback: true,
                                              errorBuilder: (_, _, _) =>
                                                  ColoredBox(
                                                color: theme.surfaceSecondary,
                                              ),
                                            ),
                                            const IgnorePointer(
                                              child: DecoratedBox(
                                                decoration: BoxDecoration(
                                                  gradient: LinearGradient(
                                                    begin: Alignment.topCenter,
                                                    end: Alignment.bottomCenter,
                                                    stops: <double>[0.35, 1.0],
                                                    colors: <Color>[
                                                      Color(0x001E1B18),
                                                      Color(0xB81E1B18),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                            Positioned(
                                              left: 8,
                                              right: 8,
                                              bottom: 7,
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                mainAxisSize: MainAxisSize.min,
                                                children: <Widget>[
                                                  Text(
                                                    item.category.label,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                  Text(
                                                    '${item.entries.length} 帧',
                                                    style: TextStyle(
                                                      color: Colors.white
                                                          .withValues(
                                                            alpha: 0.84,
                                                          ),
                                                      fontSize: 10.2,
                                                      fontFeatures:
                                                          ThemeTypography
                                                              .tabularFigures,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                              const SizedBox(height: 16),
                            ],
                            Text(
                              '常去的地方与主题',
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 12,
                                color: theme.textSecondary,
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
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 13,
                                          vertical: 7,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                          color: theme.cardSurfaceBg,
                                          border: Border.all(
                                            color: theme.cardBorderColor,
                                            width: theme.cardBorderWidth,
                                          ),
                                        ),
                                        child: Text(
                                          tag,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: theme.textPrimary,
                                          ),
                                        ),
                                      ),
                                    );
                                  })
                                  .toList(growable: false),
                            ),
                          ],
                        ),
                      )
                    : (matchedAlbums.isEmpty && matchedPhotos.isEmpty)
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 42),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Container(
                              width: 56,
                              height: 56,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.accent.withValues(
                                  alpha: theme.isLight ? 0.10 : 0.16,
                                ),
                              ),
                              child: Icon(
                                Icons.search_off_rounded,
                                size: 26,
                                color: theme.accent,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '没有找到与「$trimmed」相关的记忆',
                              textAlign: TextAlign.center,
                              style: AppTheme.chapterQuoteStyle.copyWith(
                                fontSize: 14.5,
                                color: theme.textPrimary,
                              ),
                            ),
                          ],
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
        ),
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
        style: AppTheme.secondaryMetaStyle.copyWith(
          fontSize: 12,
          color: theme.textSecondary,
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
            return heading('匹配的瞬间与悄悄话（${photos.length}）');
          }
          final photoIndex = index - albumRows - 1;
          return _SearchPhotoRow(
            item: photos[photoIndex],
            query: query,
            theme: theme,
            dpr: dpr,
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

TextSpan _buildHighlightedTextSpan({
  required String text,
  required String query,
  required TextStyle baseStyle,
  required Color highlightColor,
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) {
    return TextSpan(text: text, style: baseStyle);
  }
  final lower = text.toLowerCase();
  final matchIdx = lower.indexOf(q);
  if (matchIdx < 0) {
    return TextSpan(text: text, style: baseStyle);
  }
  return TextSpan(
    style: baseStyle,
    children: <InlineSpan>[
      if (matchIdx > 0) TextSpan(text: text.substring(0, matchIdx)),
      TextSpan(
        text: text.substring(matchIdx, matchIdx + q.length),
        style: baseStyle.copyWith(
          color: highlightColor,
          fontWeight: FontWeight.w600,
        ),
      ),
      if (matchIdx + q.length < text.length)
        TextSpan(text: text.substring(matchIdx + q.length)),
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
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        rippleColor: theme.accent,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: theme.cardSurfaceBg,
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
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
                        baseStyle: AppTheme.chapterQuoteStyle.copyWith(
                          fontSize: 15,
                          color: theme.textPrimary,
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
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: 11.5,
                        color: theme.textSecondary,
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
    required this.onTap,
  });

  final ({LibraryPhotoEntry entry, String matchHint}) item;
  final String query;
  final AdaptivePhotoTheme theme;
  final double dpr;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final photo = item.entry.photo;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        rippleColor: theme.accent,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: theme.cardSurfaceBg,
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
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
                        baseStyle: AppTheme.bodyStyle.copyWith(
                          fontSize: 14,
                          color: theme.textPrimary,
                        ),
                        highlightColor: theme.accent,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${item.entry.album.title} · ${photo.dateLabel} ${photo.timeLabel}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: 11.5,
                        color: theme.textSecondary,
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
