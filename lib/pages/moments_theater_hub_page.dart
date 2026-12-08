import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/theater_bgm_sheet.dart';
import 'memory_player_page.dart';

/// V8.0 拾光放映室：
/// 统一承接「单本相册 / 选中日期 / 心动精选 / 往年今日」回忆剧场放映与相册剧场配乐配置，
/// 全页面严格遵循阳光桌面 5 套极净纯色视觉体系（0 纹理 + 0.6px 细线浮卡）。
class MomentsTheaterHubPage extends StatefulWidget {
  const MomentsTheaterHubPage({
    super.key,
    required this.libraryStore,
    required this.interactionStore,
    this.initialDateKey,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final String? initialDateKey;

  @override
  State<MomentsTheaterHubPage> createState() => _MomentsTheaterHubPageState();
}

class _MomentsTheaterHubPageState extends State<MomentsTheaterHubPage> {
  String? _selectedDateKey;
  bool _pickingAudio = false;
  late Listenable _mergedListenable;

  // R1-P-14: 按 (libraryRevision, interactionRevision) 缓存派生日期分组、排序与心动清单，
  // 切日期或切换主题时 O(1) 查表，避免 build() 全量 O(N log N) 遍历排序。
  int _cachedDateLibraryRevision = -1;
  List<LibraryPhotoEntry> _cachedAllEntries = const <LibraryPhotoEntry>[];
  Map<String, List<LibraryPhotoEntry>> _cachedGroupedByDate =
      const <String, List<LibraryPhotoEntry>>{};
  List<String> _cachedSortedDates = const <String>[];

  int _cachedHeartLibraryRevision = -1;
  int _cachedHeartInteractionRevision = -1;
  List<LibraryPhotoEntry> _cachedHeartEntries = const <LibraryPhotoEntry>[];

  Listenable _buildMergedListenable() => Listenable.merge(<Listenable>[
    widget.libraryStore,
    widget.interactionStore.totalExtraHeartsNotifier,
  ]);

  void _invalidateDerivedCaches() {
    _cachedDateLibraryRevision = -1;
    _cachedHeartLibraryRevision = -1;
    _cachedHeartInteractionRevision = -1;
    _cachedAllEntries = const <LibraryPhotoEntry>[];
    _cachedGroupedByDate = const <String, List<LibraryPhotoEntry>>{};
    _cachedSortedDates = const <String>[];
    _cachedHeartEntries = const <LibraryPhotoEntry>[];
  }

  void _ensureDerivedCaches(AlbumLibraryStore store) {
    final int libRev = store.libraryRevision;
    final int intRev = widget.interactionStore.revision;
    if (_cachedDateLibraryRevision != libRev) {
      final allEntries = store.allPhotoEntries();
      final grouped = _groupEntriesByDate(allEntries);
      final sortedDates = grouped.keys.toList(growable: false)
        ..sort((a, b) => b.compareTo(a));
      _cachedAllEntries = allEntries;
      _cachedGroupedByDate = grouped;
      _cachedSortedDates = sortedDates;
      _cachedDateLibraryRevision = libRev;
    }
    if (_cachedHeartLibraryRevision != libRev ||
        _cachedHeartInteractionRevision != intRev) {
      _cachedHeartEntries = _resolveHeartEntries(_cachedAllEntries);
      _cachedHeartLibraryRevision = libRev;
      _cachedHeartInteractionRevision = intRev;
    }
  }

  @override
  void initState() {
    super.initState();
    _selectedDateKey = widget.initialDateKey;
    _mergedListenable = _buildMergedListenable();
  }

  @override
  void didUpdateWidget(covariant MomentsTheaterHubPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.libraryStore, widget.libraryStore) ||
        !identical(oldWidget.interactionStore, widget.interactionStore)) {
      _mergedListenable = _buildMergedListenable();
      _invalidateDerivedCaches();
    }
  }

  GalleryThemeId _effectiveThemeId(AlbumLibraryStore store) {
    return store.effectiveGalleryTheme();
  }

  String _normalizePhotoDateKey(PhotoItem photo, AlbumModel album) {
    final normalizedPhotoDate = _extractDateKey(photo.dateLabel);
    if (normalizedPhotoDate != null) return normalizedPhotoDate;
    final normalizedAlbumDate = _extractDateKey(album.date);
    if (normalizedAlbumDate != null) return normalizedAlbumDate;
    final ms = photo.createdAtMs;
    if (ms > 0 && ms <= 4102444800000) {
      try {
        final dt = DateTime.fromMillisecondsSinceEpoch(ms);
        return '${dt.year.toString().padLeft(4, '0')}.'
            '${dt.month.toString().padLeft(2, '0')}.'
            '${dt.day.toString().padLeft(2, '0')}';
      } catch (_) {
        return '';
      }
    }
    return '';
  }

  String? _extractDateKey(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final match = RegExp(r'(\d{4})[./-](\d{1,2})[./-](\d{1,2})').firstMatch(
      clean,
    );
    if (match == null) return null;
    final y = int.tryParse(match.group(1)!);
    final m = int.tryParse(match.group(2)!);
    final d = int.tryParse(match.group(3)!);
    if (y == null ||
        m == null ||
        d == null ||
        y < 1900 ||
        y > 2100 ||
        m < 1 ||
        m > 12 ||
        d < 1 ||
        d > 31) {
      return null;
    }
    final dt = DateTime(y, m, d);
    if (dt.year != y || dt.month != m || dt.day != d) {
      return null;
    }
    return '${y.toString().padLeft(4, '0')}.'
        '${m.toString().padLeft(2, '0')}.'
        '${d.toString().padLeft(2, '0')}';
  }

  Map<String, List<LibraryPhotoEntry>> _groupEntriesByDate(
    List<LibraryPhotoEntry> allEntries,
  ) {
    final grouped = <String, List<LibraryPhotoEntry>>{};
    for (final entry in allEntries) {
      final key = _normalizePhotoDateKey(entry.photo, entry.album);
      if (key.isEmpty) continue;
      grouped.putIfAbsent(key, () => <LibraryPhotoEntry>[]).add(entry);
    }
    return grouped;
  }

  List<LibraryPhotoEntry> _resolveHeartEntries(
    List<LibraryPhotoEntry> allEntries,
  ) {
    if (allEntries.isEmpty) return const <LibraryPhotoEntry>[];
    final scored = allEntries.map((entry) {
      final total = entry.photo.initialHearts +
          widget.interactionStore.extraHeartsFor(entry.photo.id);
      return (entry: entry, total: total);
    }).toList(growable: false);

    final strong = scored.where((e) => e.total >= 2).toList()
      ..sort((a, b) => b.total.compareTo(a.total));
    if (strong.isNotEmpty) {
      return strong.take(24).map((e) => e.entry).toList(growable: false);
    }
    final liked = scored.where((e) => e.total >= 1).toList()
      ..sort((a, b) => b.total.compareTo(a.total));
    return liked.take(24).map((e) => e.entry).toList(growable: false);
  }

  Future<void> _openAlbumPlayer(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (album.photos.isEmpty) {
      GlassToast.show(
        context,
        '这本相册里还没有照片，先添几张进来吧',
        theme: theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => MemoryPlayerPage(
          album: album,
          store: widget.interactionStore,
          libraryStore: widget.libraryStore,
        ),
      ),
    );
  }

  Future<void> _openVirtualPlayer({
    required String virtualId,
    required String title,
    required String date,
    required String subtitle,
    required String closingLine,
    required List<LibraryPhotoEntry> entries,
    required AdaptivePhotoTheme theme,
    required String emptyMessage,
  }) async {
    if (entries.isEmpty) {
      GlassToast.show(
        context,
        emptyMessage,
        theme: theme,
        icon: Icons.auto_awesome_outlined,
      );
      return;
    }
    final photos = entries.map((e) => e.photo).toList(growable: false);
    final virtualAlbum = AlbumModel(
      albumId: virtualId,
      title: title,
      date: date,
      subtitle: subtitle,
      coupleLabel: widget.libraryStore.coupleLabel,
      coverPhotoId: photos.first.id,
      closingLine: closingLine,
      photos: photos,
      category: '拾光放映室',
    );
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => MemoryPlayerPage(
          album: virtualAlbum,
          store: widget.interactionStore,
          libraryStore: widget.libraryStore,
        ),
      ),
    );
  }

  Future<void> _showAlbumBgmSheet(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_pickingAudio) {
      GlassToast.show(
        context,
        '正在读取背景音乐，请稍候…',
        theme: theme,
        icon: Icons.music_note_rounded,
      );
      return;
    }

    await showTheaterBgmSheet(
      context: context,
      theme: theme,
      libraryStore: widget.libraryStore,
      albumId: album.albumId,
      fallbackAlbum: album,
      title: '${album.title} · 剧场配乐',
      sheetKey: const Key('theater_hub_bgm_sheet'),
      pickButtonKey: const Key('theater_hub_bgm_pick_btn'),
      resetButtonKey: const Key('theater_hub_bgm_clear_btn'),
      showResetWhenDefault: true,
      onPickAudio: () async {
        if (_pickingAudio) return false;
        setState(() => _pickingAudio = true);
        try {
          final res = await MediaImportService.instance.pickAudio();
          final pickedPath = res.path;
          if (!mounted) {
            if (res.status == AudioPickStatus.success &&
                pickedPath != null &&
                pickedPath.isNotEmpty &&
                !widget.libraryStore.containsMediaPath(pickedPath)) {
              unawaited(MediaImportService.instance.deleteLocalFile(pickedPath));
            }
            return false;
          }
          if (res.status == AudioPickStatus.cancelled) return false;
          if (res.status == AudioPickStatus.success &&
              pickedPath != null &&
              pickedPath.isNotEmpty) {
            if (widget.libraryStore.albumById(album.albumId) == null) {
              if (!widget.libraryStore.containsMediaPath(pickedPath)) {
                unawaited(
                  MediaImportService.instance.deleteLocalFile(pickedPath),
                );
              }
              return true;
            }
            final title = res.title?.trim().isNotEmpty == true
                ? res.title!.trim()
                : '专属配乐';
            widget.libraryStore.updateAlbum(
              albumId: album.albumId,
              bgmPath: pickedPath,
              bgmTitle: title,
            );
            V3HapticsBridge.trigger('heart_bloom');
            GlassToast.show(
              context,
              '已设置剧场配乐 · $title',
              theme: theme,
              icon: Icons.music_note_rounded,
            );
            return true;
          } else {
            GlassToast.show(
              context,
              DiagnosticLogService.describeStructuredError(res.errorCode),
              theme: theme,
              icon: Icons.error_outline_rounded,
            );
            return false;
          }
        } finally {
          if (mounted) {
            setState(() => _pickingAudio = false);
          } else {
            _pickingAudio = false;
          }
        }
      },
      onResetToDefault: () async {
        final latestAlbum = widget.libraryStore.albumById(album.albumId);
        if (latestAlbum != null && latestAlbum.hasCustomBgm) {
          widget.libraryStore.updateAlbum(
            albumId: album.albumId,
            clearBgm: true,
          );
          V3HapticsBridge.trigger('light_tap');
          if (mounted) {
            GlassToast.show(
              context,
              '已恢复默认海浪音',
              theme: theme,
              icon: Icons.waves_rounded,
            );
          }
        }
        return true;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _mergedListenable,
      builder: (context, _) {
        final store = widget.libraryStore;
        final themeId = _effectiveThemeId(store);
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: themeId,
          ambientTintEnabled: false,
        );
        final spec = AppWindowSpec.of(context);
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final bool isTablet = spec.isTabletDevice && !spec.isPhoneLayout;
        final bool isWideRowHero = spec.useLeftNavRail || spec.useCompactSplit;
        final bool useGridAlbums = isTablet || spec.isPhoneLandscape;
        final double hPad = spec.horizontalPadding;
        final double stageMaxWidth = spec.contentMaxWidth;
        final double textScale = MediaQuery.textScalerOf(
          context,
        ).scale(1.0).clamp(1.0, 1.25);

        final albums = store.albums;
        _ensureDerivedCaches(store);
        final groupedByDate = _cachedGroupedByDate;
        final sortedDates = _cachedSortedDates;

        final activeDateKey =
            (_selectedDateKey != null &&
                    groupedByDate.containsKey(_selectedDateKey))
                ? _selectedDateKey
                : (sortedDates.isNotEmpty ? sortedDates.first : null);
        final selectedDayEntries = activeDateKey != null
            ? (groupedByDate[activeDateKey] ?? const <LibraryPhotoEntry>[])
            : const <LibraryPhotoEntry>[];

        final heartEntries = _cachedHeartEntries;
        final today = DateTime.now();
        final capsule = store.resolveTodayCapsule(
          now: today,
          heartCountFor: widget.interactionStore.heartCountFor,
          whisperCountFor: (p) =>
              widget.interactionStore.whispersFor(p).length,
          interactionRevision: widget.interactionStore.revision,
        );
        final onThisDayEntries = capsule?.entries ?? const <LibraryPhotoEntry>[];

        // R1-P-13: 确定性等高约束替代嵌套 Row 上的 IntrinsicHeight，消除双遍布局测量。
        final double wideHeroMinHeight =
            ((sortedDates.isNotEmpty
                    ? (isTablet ? 124.0 : 118.0)
                    : (isTablet ? 114.0 : 106.0)) *
                textScale)
                .ceilToDouble();
        final double compactQuickCardMinHeight =
            ((isTablet ? 114.0 : 104.0) * textScale).ceilToDouble();

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: theme.statusBarIconBrightness,
            statusBarBrightness:
                theme.isLight ? Brightness.light : Brightness.dark,
            systemNavigationBarColor: theme.canvasBase,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
            key: const Key('moments_theater_hub_page'),
            backgroundColor: theme.canvasBase,
            body: SafeArea(
              bottom: false,
              child: LayoutBuilder(
                builder: (context, safeConstraints) {
                  final double safeWidth = safeConstraints.maxWidth.isFinite &&
                          safeConstraints.maxWidth > 0
                      ? safeConstraints.maxWidth
                      : spec.width;
                  final double effectiveStageWidth = stageMaxWidth.isFinite
                      ? math.min(safeWidth, stageMaxWidth)
                      : safeWidth;
                  final double innerStageWidth = math.max(
                    240.0,
                    effectiveStageWidth - hPad * 2,
                  );
                  final int rawGridColumns = spec.gridColumnsForWidth(
                    innerStageWidth,
                    targetTileWidth: spec.isPhoneLandscape ? 235.0 : 295.0,
                    minCols: 2,
                    maxCols: 4,
                  );
                  final int albumGridColumns = resolveAdaptiveGridColumns(
                    maxColumns: rawGridColumns,
                    itemCount: albums.length,
                    minColumns: 1,
                  );
                  const double albumGridSpacing = 12.0;
                  final double albumGridCellWidth =
                      (innerStageWidth -
                          albumGridSpacing * (albumGridColumns - 1)) /
                      albumGridColumns;

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      AppResponsiveStage(
                        spec: spec,
                        maxWidth: stageMaxWidth,
                        horizontalPadding: hPad,
                        topPadding: spec.isCompactHeight ? 4 : 6,
                        bottomPadding: spec.isCompactHeight ? 4 : 8,
                        child: Row(
                          children: <Widget>[
                            GalleryBackButton(
                              key: const Key('theater_hub_back_btn'),
                              theme: theme,
                              onTap: () {
                                if (ModalRoute.of(context)?.isCurrent == true) {
                                  Navigator.of(context).pop();
                                }
                              },
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Text(
                                    '拾光放映室',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.titleStyle(
                                      color: theme.textPrimary,
                                      fontSize: spec.isCompactHeight ? 18 : 20,
                                      letterSpacing:
                                          theme.pack.titleLetterSpacing * 0.6,
                                    ),
                                  ),
                                  if (!spec.isCompactHeight) ...<Widget>[
                                    const SizedBox(height: 1),
                                    Text(
                                      '宽银幕、梦境与拍立得 · 随时配乐重温',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        color: theme.textSecondary,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: CustomScrollView(
                          key: const PageStorageKey<String>(
                            'moments_theater_hub_scroll',
                          ),
                          scrollCacheExtent: spec.scrollCacheExtentSpec,
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          slivers: <Widget>[
                            buildResponsiveStageSliver(
                              spec: spec,
                              maxWidth: stageMaxWidth,
                              horizontalPadding: hPad,
                              topPadding: 4,
                              bottomPadding: 10,
                              child: _buildSectionLabel('主题放映', theme),
                            ),
                            buildResponsiveStageSliver(
                              spec: spec,
                              maxWidth: stageMaxWidth,
                              horizontalPadding: hPad,
                              child: isWideRowHero
                                  ? Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Expanded(
                                          flex: 11,
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: <Widget>[
                                              Expanded(
                                                child: _TheaterQuickCard(
                                                  cardKey: const Key(
                                                    'theater_hub_hearts_card',
                                                  ),
                                                  icon: Icons
                                                      .favorite_outline_rounded,
                                                  title: '心动精选',
                                                  subtitle: heartEntries.isEmpty
                                                      ? '双击点亮心仪瞬间'
                                                      : '${heartEntries.length} 帧高光回忆',
                                                  enabled:
                                                      heartEntries.isNotEmpty,
                                                  theme: theme,
                                                  expandedLayout: isTablet,
                                                  minHeight: wideHeroMinHeight,
                                                  onTap: () =>
                                                      _openVirtualPlayer(
                                                    virtualId:
                                                        'virtual_theater_hearts',
                                                    title: '心动精选',
                                                    date:
                                                        '${today.year}.${today.month.toString().padLeft(2, '0')}.${today.day.toString().padLeft(2, '0')}',
                                                    subtitle:
                                                        '共 ${heartEntries.length} 帧心动高光',
                                                    closingLine:
                                                        '每一颗心动，都是反复爱上你的瞬间',
                                                    entries: heartEntries,
                                                    theme: theme,
                                                    emptyMessage:
                                                        '还没有心动照片，在看图页双击即可点亮心动',
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 12),
                                              Expanded(
                                                child: _TheaterQuickCard(
                                                  cardKey: const Key(
                                                    'theater_hub_on_this_day_card',
                                                  ),
                                                  icon: Icons
                                                      .auto_awesome_outlined,
                                                  title: '往年今日',
                                                  subtitle:
                                                      onThisDayEntries.isEmpty
                                                          ? '今天暂无往年记录'
                                                          : '${onThisDayEntries.length} 帧同年同日',
                                                  enabled: onThisDayEntries
                                                      .isNotEmpty,
                                                  theme: theme,
                                                  expandedLayout: isTablet,
                                                  minHeight: wideHeroMinHeight,
                                                  onTap: () =>
                                                      _openVirtualPlayer(
                                                    virtualId:
                                                        'virtual_theater_on_this_day',
                                                    title:
                                                        capsule?.title ??
                                                        '往年今日',
                                                    date:
                                                        capsule?.dateKey ??
                                                        '${today.year}.${today.month.toString().padLeft(2, '0')}.${today.day.toString().padLeft(2, '0')}',
                                                    subtitle:
                                                        capsule?.subtitle ??
                                                        '穿越时光的同日回响',
                                                    closingLine:
                                                        '年年今日，相伴如初',
                                                    entries: onThisDayEntries,
                                                    theme: theme,
                                                    emptyMessage:
                                                        '今天暂时没有往年今日的照片记录',
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          flex: 12,
                                          child: _buildDatePlaybackCard(
                                            theme: theme,
                                            sortedDates: sortedDates,
                                            activeDateKey: activeDateKey,
                                            dayEntries: selectedDayEntries,
                                            minHeight: wideHeroMinHeight,
                                          ),
                                        ),
                                      ],
                                    )
                                  : Column(
                                      children: <Widget>[
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: <Widget>[
                                            Expanded(
                                              child: _TheaterQuickCard(
                                                cardKey: const Key(
                                                  'theater_hub_hearts_card',
                                                ),
                                                icon: Icons
                                                    .favorite_outline_rounded,
                                                title: '心动精选',
                                                subtitle: heartEntries.isEmpty
                                                    ? '双击点亮心仪瞬间'
                                                    : '${heartEntries.length} 帧高光回忆',
                                                enabled:
                                                    heartEntries.isNotEmpty,
                                                theme: theme,
                                                expandedLayout: isTablet,
                                                minHeight:
                                                    compactQuickCardMinHeight,
                                                onTap: () => _openVirtualPlayer(
                                                  virtualId:
                                                      'virtual_theater_hearts',
                                                  title: '心动精选',
                                                  date:
                                                      '${today.year}.${today.month.toString().padLeft(2, '0')}.${today.day.toString().padLeft(2, '0')}',
                                                  subtitle:
                                                      '共 ${heartEntries.length} 帧心动高光',
                                                  closingLine:
                                                      '每一颗心动，都是反复爱上你的瞬间',
                                                  entries: heartEntries,
                                                  theme: theme,
                                                  emptyMessage:
                                                      '还没有心动照片，在看图页双击即可点亮心动',
                                                ),
                                              ),
                                            ),
                                            SizedBox(
                                              width: isTablet ? 12 : 10,
                                            ),
                                            Expanded(
                                              child: _TheaterQuickCard(
                                                cardKey: const Key(
                                                  'theater_hub_on_this_day_card',
                                                ),
                                                icon: Icons
                                                    .auto_awesome_outlined,
                                                title: '往年今日',
                                                subtitle:
                                                    onThisDayEntries.isEmpty
                                                        ? '今天暂无往年记录'
                                                        : '${onThisDayEntries.length} 帧同年同日',
                                                enabled: onThisDayEntries
                                                    .isNotEmpty,
                                                theme: theme,
                                                expandedLayout: isTablet,
                                                minHeight:
                                                    compactQuickCardMinHeight,
                                                onTap: () => _openVirtualPlayer(
                                                  virtualId:
                                                      'virtual_theater_on_this_day',
                                                  title:
                                                      capsule?.title ??
                                                      '往年今日',
                                                  date:
                                                      capsule?.dateKey ??
                                                      '${today.year}.${today.month.toString().padLeft(2, '0')}.${today.day.toString().padLeft(2, '0')}',
                                                  subtitle:
                                                      capsule?.subtitle ??
                                                      '穿越时光的同日回响',
                                                  closingLine: '年年今日，相伴如初',
                                                  entries: onThisDayEntries,
                                                  theme: theme,
                                                  emptyMessage:
                                                      '今天暂时没有往年今日的照片记录',
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        SizedBox(height: isTablet ? 12 : 10),
                                        _buildDatePlaybackCard(
                                          theme: theme,
                                          sortedDates: sortedDates,
                                          activeDateKey: activeDateKey,
                                          dayEntries: selectedDayEntries,
                                        ),
                                      ],
                                    ),
                            ),
                            buildResponsiveStageSliver(
                              spec: spec,
                              maxWidth: stageMaxWidth,
                              horizontalPadding: hPad,
                              topPadding: spec.isCompactHeight ? 12 : 20,
                              bottomPadding: 10,
                              child: _buildSectionLabel(
                                '按相册放映与配乐（${albums.length}）',
                                theme,
                              ),
                            ),
                            if (albums.isEmpty)
                              buildResponsiveStageSliver(
                                spec: spec,
                                maxWidth: stageMaxWidth,
                                horizontalPadding: hPad,
                                child: Center(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 420,
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 24,
                                        vertical: 26,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(
                                          theme.cardRadius,
                                        ),
                                        color: theme.cardSurfaceBg,
                                        border: Border.all(
                                          color: theme.cardBorderColor,
                                          width: theme.cardBorderWidth,
                                        ),
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: <Widget>[
                                          Container(
                                            width: 48,
                                            height: 48,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: theme.accent.withValues(
                                                alpha: theme.isLight
                                                    ? 0.12
                                                    : 0.20,
                                              ),
                                            ),
                                            child: Icon(
                                              Icons.movie_filter_outlined,
                                              size: 22,
                                              color: theme.accent,
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          Text(
                                            '还没有可放映的相册',
                                            style: ThemeTypography.bodyStyle(
                                              color: theme.textPrimary,
                                              fontSize: 15,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            '去首页新建或导入照片后，即可在此配置专属配乐并沉浸放映。',
                                            textAlign: TextAlign.center,
                                            style: ThemeTypography.metaStyle(
                                              color: theme.textSecondary,
                                              fontSize: 12.2,
                                              height: 1.5,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              )
                            else if (useGridAlbums)
                              buildResponsiveStageSliverWrapper(
                                spec: spec,
                                maxWidth: stageMaxWidth,
                                horizontalPadding: hPad,
                                sliver: SliverGrid(
                                  key: const Key('theater_hub_tablet_album_grid'),
                                  gridDelegate:
                                      SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: albumGridColumns,
                                    crossAxisSpacing: albumGridSpacing,
                                    mainAxisSpacing: albumGridSpacing,
                                    mainAxisExtent:
                                        (albumGridCellWidth *
                                                (spec.isCompactHeight
                                                    ? 0.50
                                                    : 0.56))
                                            .clamp(
                                              spec.isCompactHeight
                                                  ? 92.0
                                                  : 112.0,
                                              spec.isCompactHeight
                                                  ? 136.0
                                                  : 184.0,
                                            ) +
                                        (88.0 * textScale).ceilToDouble(),
                                  ),
                                  delegate: SliverChildBuilderDelegate(
                                    (context, index) {
                                      final album = albums[index];
                                      return _TheaterAlbumGridCard(
                                        album: album,
                                        theme: theme,
                                        cellWidth: albumGridCellWidth,
                                        dpr: dpr,
                                        onPlay: () =>
                                            _openAlbumPlayer(album, theme),
                                        onConfigureBgm: () =>
                                            _showAlbumBgmSheet(album, theme),
                                      );
                                    },
                                    childCount: albums.length,
                                  ),
                                ),
                              )
                            else
                              buildResponsiveStageSliverWrapper(
                                spec: spec,
                                maxWidth: stageMaxWidth,
                                horizontalPadding: hPad,
                                sliver: SliverList.separated(
                                  itemCount: albums.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 10),
                                  itemBuilder: (context, index) {
                                    final album = albums[index];
                                    return _TheaterAlbumTile(
                                      album: album,
                                      theme: theme,
                                      screenWidth: safeWidth,
                                      dpr: dpr,
                                      onPlay: () =>
                                          _openAlbumPlayer(album, theme),
                                      onConfigureBgm: () =>
                                          _showAlbumBgmSheet(album, theme),
                                    );
                                  },
                                ),
                              ),
                            SliverToBoxAdapter(
                              child: SizedBox(height: safeBottom + 28),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSectionLabel(String label, AdaptivePhotoTheme theme) {
    return Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: ThemeTypography.metaStyle(
        color: theme.textSecondary,
        fontSize: 12,
        letterSpacing: 0.8,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _buildDatePlaybackCard({
    required AdaptivePhotoTheme theme,
    required List<String> sortedDates,
    required String? activeDateKey,
    required List<LibraryPhotoEntry> dayEntries,
    double? minHeight,
  }) {
    final visibleDates = sortedDates.take(12).toList(growable: false);
    return Container(
      key: const Key('theater_hub_date_card'),
      constraints: minHeight != null
          ? BoxConstraints(minHeight: minHeight)
          : null,
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(theme.cardRadius - 4),
        color: theme.cardSurfaceBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent.withValues(
                    alpha: theme.isLight ? 0.11 : 0.20,
                  ),
                ),
                child: Icon(
                  Icons.calendar_today_outlined,
                  size: 16,
                  color: theme.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '按日期放映',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: theme.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      activeDateKey != null
                          ? '$activeDateKey · 共 ${dayEntries.length} 帧'
                          : '导入照片后可按任意一天重温',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.5,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              clampResponsiveTextScale(
                context: context,
                maxScale: 1.2,
                child: Semantics(
                  button: true,
                  excludeSemantics: true,
                  label: '放映当日回忆',
                  child: SpringPressable(
                    key: const Key('theater_hub_play_date_btn'),
                    onTap: () => _openVirtualPlayer(
                      virtualId:
                          'virtual_theater_day_${activeDateKey ?? 'none'}',
                      title:
                          activeDateKey != null ? '$activeDateKey 的时光' : '某日回忆',
                      date: activeDateKey ?? '',
                      subtitle: '当日共 ${dayEntries.length} 帧光影',
                      closingLine: '把这一天的温柔再看一遍',
                      entries: dayEntries,
                      theme: theme,
                      emptyMessage: '当前没有可放映的日期照片',
                    ),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 40),
                      child: Center(
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 36),
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: dayEntries.isNotEmpty
                                ? theme.controlActiveBg
                                : theme.surfaceSecondary,
                          ),
                          child: Text(
                            '放映当日',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.metaStyle(
                              color: dayEntries.isNotEmpty
                                  ? theme.controlActiveFg
                                  : theme.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (visibleDates.isNotEmpty) ...<Widget>[
            const SizedBox(height: 11),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: <Widget>[
                  for (int index = 0; index < visibleDates.length; index++) ...<Widget>[
                    if (index > 0) const SizedBox(width: 6),
                    () {
                      final dateKey = visibleDates[index];
                      final selected = dateKey == activeDateKey;
                      return Semantics(
                        button: true,
                        selected: selected,
                        excludeSemantics: true,
                        label: '选择日期 $dateKey',
                        child: SpringPressable(
                          onTap: () {
                            V3HapticsBridge.trigger('light_tap');
                            setState(() => _selectedDateKey = dateKey);
                          },
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 36),
                            child: Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: selected
                                    ? theme.accent.withValues(
                                        alpha: theme.isLight ? 0.14 : 0.24,
                                      )
                                    : theme.surfaceSecondary.withValues(
                                        alpha: 0.72,
                                      ),
                                border: Border.all(
                                  color: selected
                                      ? theme.accent.withValues(alpha: 0.55)
                                      : theme.cardBorderColor,
                                  width: theme.cardBorderWidth,
                                ),
                              ),
                              child: Text(
                                dateKey,
                                style: ThemeTypography.metaStyle(
                                  color: selected
                                      ? theme.accent
                                      : theme.textSecondary,
                                  fontSize: 11.2,
                                  fontWeight: selected
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ).copyWith(
                                  fontFeatures: ThemeTypography.tabularFigures,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }(),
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

class _TheaterQuickCard extends StatelessWidget {
  const _TheaterQuickCard({
    required this.cardKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.theme,
    required this.onTap,
    this.expandedLayout = false,
    this.minHeight,
  });

  final Key cardKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool enabled;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;
  final bool expandedLayout;
  final double? minHeight;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      label: '$title，$subtitle',
      child: SpringPressable(
        key: cardKey,
        onTap: onTap,
        borderRadius: theme.cardRadius - 4,
        pressedScale: 0.98,
        rippleColor: theme.accent,
        child: Container(
          constraints: minHeight != null
              ? BoxConstraints(minHeight: minHeight!)
              : null,
          padding: expandedLayout
              ? const EdgeInsets.fromLTRB(16, 15, 16, 15)
              : const EdgeInsets.fromLTRB(13, 13, 13, 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(theme.cardRadius - 4),
            color: theme.cardSurfaceBg,
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: expandedLayout ? 34 : 30,
                    height: expandedLayout ? 34 : 30,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.accent.withValues(
                        alpha: enabled
                            ? (theme.isLight ? 0.12 : 0.22)
                            : (theme.isLight ? 0.06 : 0.12),
                      ),
                    ),
                    child: Icon(
                      icon,
                      size: expandedLayout ? 17 : 16,
                      color: enabled ? theme.accent : theme.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  Icon(
                    Icons.play_arrow_rounded,
                    size: 18,
                    color: enabled ? theme.accent : theme.textSecondary,
                  ),
                ],
              ),
              SizedBox(height: expandedLayout ? 12 : 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: expandedLayout ? 14.5 : 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.2,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TheaterAlbumGridCard extends StatelessWidget {
  const _TheaterAlbumGridCard({
    required this.album,
    required this.theme,
    required this.cellWidth,
    required this.dpr,
    required this.onPlay,
    required this.onConfigureBgm,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme theme;
  final double cellWidth;
  final double dpr;
  final VoidCallback onPlay;
  final VoidCallback onConfigureBgm;

  @override
  Widget build(BuildContext context) {
    final cover = album.coverPhotoOrNull;
    final bgmLabel = album.hasCustomBgm
        ? (album.bgmTitle?.trim().isNotEmpty == true
            ? album.bgmTitle!.trim()
            : '专属配乐')
        : '默认 · 海浪轻语';

    return Container(
      key: ValueKey<String>('theater_album_tile_${album.albumId}'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(theme.cardRadius - 2),
        color: theme.cardSurfaceBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
        boxShadow: theme.opticalCardShadows(compact: true, elevation: 0.7),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onPlay,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (cover != null)
                    Image(
                      image: PhotoImageProviders.stillForTier(
                        cover.assetPath,
                        tier: PhotoDecodeTier.editorialCard,
                        logicalScreenWidth: cellWidth,
                        devicePixelRatio: dpr,
                        isAnimated: cover.isAnimatedImage,
                        sha256: cover.sha256,
                      ),
                      fit: BoxFit.cover,
                      alignment: cover.smartAlignment,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => ColoredBox(
                        color: theme.surfaceSecondary,
                        child: Icon(
                          Icons.photo_album_outlined,
                          size: 26,
                          color: theme.textSecondary,
                        ),
                      ),
                    )
                  else
                    ColoredBox(
                      color: theme.surfaceSecondary,
                      child: Icon(
                        Icons.photo_album_outlined,
                        size: 26,
                        color: theme.textSecondary,
                      ),
                    ),
                  Positioned(
                    left: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: AppTheme.warmScrimDark.withValues(alpha: 0.62),
                      ),
                      child: Text(
                        '${album.photos.length} 帧',
                        style: ThemeTypography.metaStyle(
                          color: Colors.white,
                          fontSize: 10.2,
                          fontWeight: FontWeight.w500,
                        ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          clampResponsiveTextScale(
            context: context,
            maxScale: 1.25,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          album.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: theme.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          bgmLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 11.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '配置「${album.title}」剧场配乐',
                    child: SpringPressable(
                      key: ValueKey<String>(
                        'theater_album_bgm_${album.albumId}',
                      ),
                      onTap: onConfigureBgm,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 38,
                          minHeight: 38,
                        ),
                        child: Center(
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: theme.surfaceSecondary,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Icon(
                              Icons.music_note_rounded,
                              size: 15,
                              color: album.hasCustomBgm
                                  ? theme.accent
                                  : theme.textSecondary,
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
                    label: '放映「${album.title}」',
                    child: SpringPressable(
                      key: ValueKey<String>(
                        'theater_album_play_${album.albumId}',
                      ),
                      onTap: onPlay,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 36),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: album.photos.isNotEmpty
                              ? theme.controlActiveBg
                              : theme.surfaceSecondary,
                        ),
                        child: Text(
                          '放映',
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: album.photos.isNotEmpty
                                ? theme.controlActiveFg
                                : theme.textSecondary,
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TheaterAlbumTile extends StatelessWidget {
  const _TheaterAlbumTile({
    required this.album,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onPlay,
    required this.onConfigureBgm,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onPlay;
  final VoidCallback onConfigureBgm;

  @override
  Widget build(BuildContext context) {
    final cover = album.coverPhotoOrNull;
    final bgmLabel = album.hasCustomBgm
        ? (album.bgmTitle?.trim().isNotEmpty == true
            ? album.bgmTitle!.trim()
            : '专属配乐')
        : '默认 · 海浪轻语';

    return SpringPressable(
      key: ValueKey<String>('theater_album_tile_${album.albumId}'),
      onTap: onPlay,
      borderRadius: theme.cardRadius - 4,
      pressedScale: 0.985,
      rippleColor: theme.accent,
      child: Container(
        padding: const EdgeInsets.fromLTRB(11, 11, 11, 11),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(theme.cardRadius - 4),
          color: theme.cardSurfaceBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Row(
          children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: SizedBox(
                width: 52,
                height: 52,
                child: cover != null
                    ? Image(
                        image: PhotoImageProviders.stillForTier(
                          cover.assetPath,
                          tier: PhotoDecodeTier.microGrid,
                          logicalScreenWidth: screenWidth * 0.25,
                          devicePixelRatio: dpr,
                          isAnimated: cover.isAnimatedImage,
                          sha256: cover.sha256,
                        ),
                        fit: BoxFit.cover,
                        alignment: cover.smartAlignment,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => ColoredBox(
                          color: theme.surfaceSecondary,
                          child: Icon(
                            Icons.photo_album_outlined,
                            size: 20,
                            color: theme.textSecondary,
                          ),
                        ),
                      )
                    : ColoredBox(
                        color: theme.surfaceSecondary,
                        child: Icon(
                          Icons.photo_album_outlined,
                          size: 20,
                          color: theme.textSecondary,
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    album.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 14.2,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${album.photos.length} 帧 · $bgmLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.4,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            clampResponsiveTextScale(
              context: context,
              maxScale: 1.2,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '配置「${album.title}」剧场配乐',
                    child: SpringPressable(
                      key: ValueKey<String>(
                        'theater_album_bgm_${album.albumId}',
                      ),
                      onTap: onConfigureBgm,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        child: Center(
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: theme.surfaceSecondary,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Icon(
                              Icons.music_note_rounded,
                              size: 15,
                              color: album.hasCustomBgm
                                  ? theme.accent
                                  : theme.textSecondary,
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
                    label: '放映「${album.title}」',
                    child: SpringPressable(
                      key: ValueKey<String>(
                        'theater_album_play_${album.albumId}',
                      ),
                      onTap: onPlay,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 38),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: album.photos.isNotEmpty
                              ? theme.controlActiveBg
                              : theme.surfaceSecondary,
                        ),
                        child: Text(
                          '放映',
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: album.photos.isNotEmpty
                                ? theme.controlActiveFg
                                : theme.textSecondary,
                            fontSize: 12,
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
    );
  }
}
