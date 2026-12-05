import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/offline_geo_catalog.dart';
import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/rituals_store.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/glass_toast.dart';
import '../widgets/lazy_layout_helpers.dart';
import '../widgets/spring_pressable.dart';
import 'photo_viewer_page.dart';

/// 打开「离线矢量足迹地图与年度回忆画报」页面。
Future<void> openFootprintAndAnnualPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  RitualsStore? ritualsStore,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => FootprintAndAnnualPage(
        theme: theme,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        ritualsStore: ritualsStore,
      ),
    ),
  );
}

class _PublicPhotoFootprint {
  const _PublicPhotoFootprint({
    required this.album,
    required this.photo,
    required this.geo,
  });

  final AlbumModel album;
  final PhotoItem photo;
  final ResolvedPhotoGeo? geo;
}

class _AnnualSummaryData {
  const _AnnualSummaryData({
    required this.year,
    required this.photoCount,
    required this.cityNames,
    required this.coupleCount,
    required this.heartsTotal,
    required this.whispersTotal,
    required this.peakMonth,
    required this.highlights,
  });

  final int year;
  final int photoCount;
  final List<String> cityNames;
  final int coupleCount;
  final int heartsTotal;
  final int whispersTotal;
  final int? peakMonth;
  final List<_PublicPhotoFootprint> highlights;
}

/// 极简矢量离线足迹地图 + 年度回忆画报（零地图 SDK、零联网、严格排除暗室与回收站）。
class FootprintAndAnnualPage extends StatefulWidget {
  const FootprintAndAnnualPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.interactionStore,
    this.ritualsStore,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore? ritualsStore;

  @override
  State<FootprintAndAnnualPage> createState() => _FootprintAndAnnualPageState();
}

class _FootprintAndAnnualPageState extends State<FootprintAndAnnualPage> {
  static final RegExp _monthRegExp = RegExp(r'^\d{4}[.\-/](\d{1,2})');

  final GlobalKey _posterBoundaryKey = GlobalKey();
  final ScrollController _scrollController = ScrollController();

  /// 当前地图筛选模式：null 表示全部，`'__secret__'` 表示秘密角落，`'province:广东'` 或 `'city:大理'`。
  String? _activeFilterKey;
  int? _selectedYear;
  bool _backfillingGps = false;
  bool _exportingPoster = false;

  // 按 libraryRevision / interactionRevision 记忆化足迹索引与年度汇总，避免点选交互全库重扫。
  int _cachedLibRev = -1;
  List<_PublicPhotoFootprint> _cachedAllEntries =
      const <_PublicPhotoFootprint>[];
  Map<String, int> _cachedProvinceCounts = const <String, int>{};
  Map<String, int> _cachedCityCounts = const <String, int>{};
  Map<String, int> _cachedOverseasCityCounts = const <String, int>{};
  List<_PublicPhotoFootprint> _cachedSecretEntries =
      const <_PublicPhotoFootprint>[];
  List<MapEntry<String, int>> _cachedSortedCities =
      const <MapEntry<String, int>>[];
  List<int> _cachedYears = const <int>[];

  int _cachedAnnualYear = -1;
  int _cachedAnnualLibRev = -1;
  int _cachedAnnualInterRev = -1;
  _AnnualSummaryData? _cachedAnnualData;

  AdaptivePhotoTheme get _liveTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: widget.libraryStore.effectiveGalleryTheme(),
    ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
  );

  @override
  void initState() {
    super.initState();
    widget.libraryStore.addListener(_onStoreChanged);
    widget.interactionStore.addListener(_onStoreChanged);
  }

  @override
  void didUpdateWidget(covariant FootprintAndAnnualPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.libraryStore != widget.libraryStore) {
      oldWidget.libraryStore.removeListener(_onStoreChanged);
      widget.libraryStore.addListener(_onStoreChanged);
      _cachedLibRev = -1;
      _cachedAnnualLibRev = -1;
    }
    if (oldWidget.interactionStore != widget.interactionStore) {
      oldWidget.interactionStore.removeListener(_onStoreChanged);
      widget.interactionStore.addListener(_onStoreChanged);
      _cachedAnnualInterRev = -1;
    }
  }

  @override
  void dispose() {
    widget.libraryStore.removeListener(_onStoreChanged);
    widget.interactionStore.removeListener(_onStoreChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  void _ensureFootprintsMemoized() {
    final int libRev = widget.libraryStore.libraryRevision;
    if (libRev == _cachedLibRev) return;

    final allEntries = List<_PublicPhotoFootprint>.unmodifiable(
      _collectPublicFootprints(),
    );
    final provinceCounts = <String, int>{};
    final cityCounts = <String, int>{};
    final overseasCityCounts = <String, int>{};
    final secretEntries = <_PublicPhotoFootprint>[];
    final availableYearsSet = <int>{};

    for (final entry in allEntries) {
      availableYearsSet.add(_photoYear(entry.photo));
      final geo = entry.geo;
      if (geo == null) {
        secretEntries.add(entry);
      } else {
        cityCounts[geo.city] = (cityCounts[geo.city] ?? 0) + 1;
        if (geo.isChina) {
          provinceCounts[geo.province] =
              (provinceCounts[geo.province] ?? 0) + 1;
        } else {
          overseasCityCounts[geo.city] =
              (overseasCityCounts[geo.city] ?? 0) + 1;
        }
      }
    }

    final sortedCities = cityCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final years = availableYearsSet.toList()..sort((a, b) => b.compareTo(a));
    if (years.isEmpty) years.add(DateTime.now().year);

    _cachedLibRev = libRev;
    _cachedAllEntries = allEntries;
    _cachedProvinceCounts = Map<String, int>.unmodifiable(provinceCounts);
    _cachedCityCounts = Map<String, int>.unmodifiable(cityCounts);
    _cachedOverseasCityCounts = Map<String, int>.unmodifiable(
      overseasCityCounts,
    );
    _cachedSecretEntries = List<_PublicPhotoFootprint>.unmodifiable(
      secretEntries,
    );
    _cachedSortedCities = List<MapEntry<String, int>>.unmodifiable(
      sortedCities,
    );
    _cachedYears = List<int>.unmodifiable(years);
    _cachedAnnualData = null;
  }

  _AnnualSummaryData _resolveAnnualSummary(int year) {
    final int libRev = widget.libraryStore.libraryRevision;
    final int interRev = widget.interactionStore.interactionRevision;
    if (_cachedAnnualData != null &&
        _cachedAnnualYear == year &&
        _cachedAnnualLibRev == libRev &&
        _cachedAnnualInterRev == interRev) {
      return _cachedAnnualData!;
    }
    final data = _buildAnnualSummary(year, _cachedAllEntries);
    _cachedAnnualYear = year;
    _cachedAnnualLibRev = libRev;
    _cachedAnnualInterRev = interRev;
    _cachedAnnualData = data;
    return data;
  }

  static bool _isPublicSafePath(String path) {
    final normalized = path.trim().replaceAll('\\', '/').toLowerCase();
    if (normalized.isEmpty) return false;
    return !normalized.contains('/private_vault/') &&
        !normalized.contains('/vault_media/') &&
        !normalized.contains('/vault_thumbs/') &&
        !normalized.endsWith('.wyv') &&
        !normalized.endsWith('.wyvm');
  }

  List<_PublicPhotoFootprint> _collectPublicFootprints() {
    final trashedIds = widget.libraryStore.trashItems
        .expand((item) => item.allPhotos)
        .map((p) => p.id)
        .toSet();
    final entries = <_PublicPhotoFootprint>[];
    for (final album in widget.libraryStore.albums) {
      for (final photo in album.photos) {
        if (trashedIds.contains(photo.id)) continue;
        if (!_isPublicSafePath(photo.assetPath)) continue;
        entries.add(
          _PublicPhotoFootprint(
            album: album,
            photo: photo,
            geo: OfflineGeoCatalog.resolvePhoto(photo),
          ),
        );
      }
    }
    entries.sort(
      (a, b) => b.photo.effectiveTakenAtMs.compareTo(a.photo.effectiveTakenAtMs),
    );
    return entries;
  }

  int _photoYear(PhotoItem photo) {
    final date = photo.dateLabel.trim();
    if (date.length >= 4) {
      final parsed = int.tryParse(date.substring(0, 4));
      if (parsed != null && parsed >= 1970 && parsed <= 2100) {
        return parsed;
      }
    }
    final ms = photo.effectiveTakenAtMs;
    if (ms > 0) {
      return DateTime.fromMillisecondsSinceEpoch(ms).year;
    }
    return DateTime.now().year;
  }

  int _photoMonth(PhotoItem photo) {
    final match = _monthRegExp.firstMatch(photo.dateLabel.trim());
    if (match != null) {
      final parsed = int.tryParse(match.group(1)!);
      if (parsed != null && parsed >= 1 && parsed <= 12) return parsed;
    }
    final ms = photo.effectiveTakenAtMs;
    if (ms > 0) {
      return DateTime.fromMillisecondsSinceEpoch(ms).month;
    }
    return DateTime.now().month;
  }

  _AnnualSummaryData _buildAnnualSummary(
    int year,
    List<_PublicPhotoFootprint> allEntries,
  ) {
    final yearly = allEntries
        .where((e) => _photoYear(e.photo) == year)
        .toList(growable: false);
    final cityCounts = <String, int>{};
    final monthCounts = <int, int>{};
    var coupleCount = 0;
    var heartsTotal = 0;
    var whispersTotal = 0;

    for (final entry in yearly) {
      if (entry.geo != null) {
        cityCounts[entry.geo!.city] = (cityCounts[entry.geo!.city] ?? 0) + 1;
      }
      final m = _photoMonth(entry.photo);
      monthCounts[m] = (monthCounts[m] ?? 0) + 1;
      if (entry.photo.isCouplePhoto) coupleCount++;
      heartsTotal += widget.interactionStore.heartCountFor(entry.photo);
      whispersTotal += widget.interactionStore.whispersFor(entry.photo).length;
    }

    final sortedCities = cityCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    int? peakMonth;
    var peakMonthCount = 0;
    for (final entry in monthCounts.entries) {
      if (entry.value > peakMonthCount) {
        peakMonthCount = entry.value;
        peakMonth = entry.key;
      }
    }

    final highlights = List<_PublicPhotoFootprint>.of(yearly)
      ..sort((a, b) {
        final scoreA =
            (a.photo.isCouplePhoto ? 3 : 0) +
            widget.interactionStore.heartCountFor(a.photo) +
            widget.interactionStore.whispersFor(a.photo).length * 2;
        final scoreB =
            (b.photo.isCouplePhoto ? 3 : 0) +
            widget.interactionStore.heartCountFor(b.photo) +
            widget.interactionStore.whispersFor(b.photo).length * 2;
        if (scoreB != scoreA) return scoreB.compareTo(scoreA);
        return b.photo.effectiveTakenAtMs.compareTo(a.photo.effectiveTakenAtMs);
      });

    return _AnnualSummaryData(
      year: year,
      photoCount: yearly.length,
      cityNames: sortedCities.map((e) => e.key).toList(growable: false),
      coupleCount: coupleCount,
      heartsTotal: heartsTotal,
      whispersTotal: whispersTotal,
      peakMonth: peakMonth,
      highlights: highlights.take(3).toList(growable: false),
    );
  }

  Future<void> _triggerGpsBackfill() async {
    if (_backfillingGps) return;
    V3HapticsBridge.trigger('light_tap');
    final paths = widget.libraryStore.publicLocalPhotoPathsNeedingGps();
    if (paths.isEmpty) {
      GlassToast.show(
        context,
        '全部公开照片均已检查完毕',
        theme: _liveTheme,
        icon: Icons.check_circle_outline_rounded,
      );
      return;
    }
    setState(() => _backfillingGps = true);
    try {
      final results = await MediaImportService.instance.backfillPhotoGpsBatch(
        paths,
      );
      final updated = widget.libraryStore.applyPhotoGpsResults(results);
      if (!mounted) return;
      GlassToast.show(
        context,
        updated > 0
            ? '已从旧照 EXIF 补全 $updated 张照片足迹'
            : '旧照未包含新 GPS 信息，可在「秘密角落」手动补选城市',
        theme: _liveTheme,
        icon: updated > 0
            ? Icons.travel_explore_rounded
            : Icons.info_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _backfillingGps = false);
    }
  }

  Future<void> _openAssignCitySheet(_PublicPhotoFootprint entry) async {
    V3HapticsBridge.trigger('light_tap');
    final picked = await showModalBottomSheet<OfflineGeoCity>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => _CityPickerBottomSheet(theme: _liveTheme),
    );
    if (picked == null || !mounted) return;
    final ok = widget.libraryStore.updatePhotoResolvedCity(
      albumId: entry.album.albumId,
      photoId: entry.photo.id,
      city: picked.name,
      province: picked.province,
      latitude: picked.latitude,
      longitude: picked.longitude,
    );
    if (!mounted) return;
    if (ok) {
      GlassToast.show(
        context,
        '已点亮「${picked.displayLabel}」',
        theme: _liveTheme,
        icon: Icons.location_on_rounded,
      );
    }
  }

  Future<void> _exportAnnualPoster({
    required int year,
    required bool share,
  }) async {
    if (_exportingPoster) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() => _exportingPoster = true);
    String? tempPath;
    var handedToShare = false;
    try {
      final boundary =
          _posterBoundaryKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null) {
        if (mounted) {
          GlassToast.show(
            context,
            '画报渲染中，请稍候重试',
            theme: _liveTheme,
            icon: Icons.info_outline_rounded,
          );
        }
        return;
      }
      final Size logicalSize = boundary.size;
      final double longestEdge = math.max(
        logicalSize.width,
        logicalSize.height,
      );
      final double pixelRatio = longestEdge > 0
          ? (2400.0 / longestEdge).clamp(1.25, 2.5)
          : 2.0;
      final ui.Image image = await boundary.toImage(pixelRatio: pixelRatio);
      Uint8List? pngBytes;
      try {
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        pngBytes = byteData?.buffer.asUint8List();
      } finally {
        image.dispose();
      }
      if (pngBytes == null || pngBytes.isEmpty) return;

      final outDir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}shared_postcards',
      );
      if (!await outDir.exists()) {
        await outDir.create(recursive: true);
      }
      unawaited(_pruneStaleSharedExports(outDir));
      final fileName =
          'withyou_annual_${year}_${DateTime.now().millisecondsSinceEpoch}.png';
      final tempFile = File('${outDir.path}${Platform.pathSeparator}$fileName');
      await tempFile.writeAsBytes(pngBytes, flush: true);
      tempPath = tempFile.path;
      if (!mounted) return;

      if (share) {
        handedToShare = true;
      }
      final result = share
          ? await MediaImportService.instance.shareFile(
              tempFile.path,
              mimeType: 'image/png',
              fileName: fileName,
              text: '$year 年度回忆画报 · 与你同框',
            )
          : await MediaImportService.instance.saveFileToGallery(
              tempFile.path,
              displayName: fileName,
              mimeType: 'image/png',
            );
      if (share && !result.ok) {
        handedToShare = false;
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        result.ok
            ? (share ? '已调起系统分享年度画报' : '年度画报已保存至系统相册')
            : '导出未完成（${result.errorCode ?? '请重试'}）',
        theme: _liveTheme,
        icon: result.ok
            ? Icons.check_circle_outline_rounded
            : Icons.error_outline_rounded,
      );
    } finally {
      if (!handedToShare && tempPath != null) {
        try {
          final file = File(tempPath);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      }
      if (mounted) setState(() => _exportingPoster = false);
    }
  }

  Future<void> _pruneStaleSharedExports(Directory dir) async {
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

  void _openPhotoDetail(_PublicPhotoFootprint entry) {
    final index = entry.album.photos.indexWhere((p) => p.id == entry.photo.id);
    if (index < 0) return;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final viewerEntries = entry.album.photos
        .map((p) => LibraryPhotoEntry(album: entry.album, photo: p))
        .toList(growable: false);
    final thumbProviders = <String, ImageProvider>{
      for (final item in viewerEntries)
        item.photo.id: PhotoImageProviders.stillForTier(
          item.photo.assetPath,
          tier: PhotoDecodeTier.microGrid,
          logicalScreenWidth: screenWidth,
          devicePixelRatio: dpr,
          isAnimated: item.photo.isAnimatedImage,
          sha256: item.photo.sha256,
        ),
    };
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => PhotoViewerPage(
          entries: viewerEntries,
          initialIndex: index,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          thumbnailProviders: thumbProviders,
          ritualsStore: widget.ritualsStore,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = _liveTheme;
    final pack = theme.pack;
    _ensureFootprintsMemoized();
    final allEntries = _cachedAllEntries;
    final provinceCounts = _cachedProvinceCounts;
    final cityCounts = _cachedCityCounts;
    final overseasCityCounts = _cachedOverseasCityCounts;
    final secretEntries = _cachedSecretEntries;
    final sortedCities = _cachedSortedCities;
    final years = _cachedYears;

    final activeYear =
        (_selectedYear != null && years.contains(_selectedYear))
            ? _selectedYear!
            : years.first;

    final annualData = _resolveAnnualSummary(activeYear);

    final filteredEntries = _filterEntries(allEntries, secretEntries);
    final String? selectedProvince =
        _activeFilterKey != null && _activeFilterKey!.startsWith('province:')
            ? _activeFilterKey!.substring('province:'.length)
            : null;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: theme.statusBarIconBrightness,
        statusBarBrightness: theme.isLight ? Brightness.light : Brightness.dark,
        systemNavigationBarColor: pack.canvasBase,
        systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
      ),
      child: Scaffold(
        key: const Key('footprint_and_annual_page'),
        backgroundColor: pack.canvasBase,
        body: SafeArea(
        child: Column(
          children: <Widget>[
            _buildTopBar(context, pack, theme),
            Expanded(
              child: CustomScrollView(
                controller: _scrollController,
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                slivers: <Widget>[
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
                    sliver: SliverList(
                      delegate: SliverChildListDelegate(<Widget>[
                        _buildFootprintStatsBanner(
                          pack,
                          theme,
                          provinceCount: provinceCounts.length,
                          cityCount: cityCounts.length,
                          locatedCount: allEntries.length - secretEntries.length,
                          secretCount: secretEntries.length,
                        ),
                        const SizedBox(height: 14),
                        _buildVectorChinaMapCard(
                          pack,
                          theme,
                          provinceCounts: provinceCounts,
                          selectedProvince: selectedProvince,
                          overseasCityCounts: overseasCityCounts,
                        ),
                        const SizedBox(height: 12),
                        _buildFilterChipsRow(
                          pack,
                          theme,
                          sortedCities: sortedCities,
                          secretCount: secretEntries.length,
                        ),
                        const SizedBox(height: 12),
                        _buildFilteredPhotoSection(
                          pack,
                          theme,
                          entries: filteredEntries,
                          isSecretMode: _activeFilterKey == '__secret__',
                        ),
                        const SizedBox(height: 24),
                        _buildAnnualHeader(pack, theme, years, activeYear),
                        const SizedBox(height: 12),
                        _buildAnnualPosterPreview(pack, theme, annualData),
                        const SizedBox(height: 12),
                        _buildAnnualExportActions(pack, theme, activeYear),
                      ]),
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

  List<_PublicPhotoFootprint> _filterEntries(
    List<_PublicPhotoFootprint> allEntries,
    List<_PublicPhotoFootprint> secretEntries,
  ) {
    final key = _activeFilterKey;
    if (key == null) return allEntries;
    if (key == '__secret__') return secretEntries;
    if (key.startsWith('province:')) {
      final prov = key.substring('province:'.length);
      return allEntries
          .where((e) => e.geo != null && e.geo!.province == prov)
          .toList(growable: false);
    }
    if (key.startsWith('city:')) {
      final city = key.substring('city:'.length);
      return allEntries
          .where((e) => e.geo != null && e.geo!.city == city)
          .toList(growable: false);
    }
    return allEntries;
  }

  Widget _buildTopBar(
    BuildContext context,
    GalleryThemePack pack,
    AdaptivePhotoTheme theme,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Row(
        children: <Widget>[
          SpringPressable(
            key: const Key('footprint_back_btn'),
            onTap: () => Navigator.of(context).pop(),
            borderRadius: 999,
            rippleColor: pack.accent,
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: pack.cardSurface,
                shape: BoxShape.circle,
                border: Border.all(color: pack.cardBorder, width: 0.6),
              ),
              child: Icon(
                Icons.arrow_back_ios_new_rounded,
                size: 16,
                color: pack.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '足迹与年度画报',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: pack.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '100% 离线矢量地图 · 仅统计公开相册',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: pack.textSecondary,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SpringPressable(
            key: const Key('footprint_backfill_gps_btn'),
            onTap: _backfillingGps ? null : _triggerGpsBackfill,
            borderRadius: 999,
            rippleColor: pack.accent,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              decoration: BoxDecoration(
                color: pack.cardSurface,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: pack.cardBorder, width: 0.6),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    _backfillingGps
                        ? Icons.sync_rounded
                        : Icons.my_location_rounded,
                    size: 13,
                    color: pack.accent,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _backfillingGps ? '补读中…' : '补读GPS',
                    style: ThemeTypography.metaStyle(
                      color: pack.textPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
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

  Widget _buildFootprintStatsBanner(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme, {
    required int provinceCount,
    required int cityCount,
    required int locatedCount,
    required int secretCount,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: pack.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: pack.cardBorder, width: 0.6),
      ),
      child: Row(
        children: <Widget>[
          _StatTile(
            label: '点亮省区',
            value: '$provinceCount',
            unit: '省',
            pack: pack,
          ),
          _VerticalDividerLine(color: pack.cardBorder),
          _StatTile(
            label: '点亮城市',
            value: '$cityCount',
            unit: '城',
            pack: pack,
          ),
          _VerticalDividerLine(color: pack.cardBorder),
          _StatTile(
            label: '足迹照片',
            value: '$locatedCount',
            unit: '帧',
            pack: pack,
          ),
          _VerticalDividerLine(color: pack.cardBorder),
          _StatTile(
            label: '秘密角落',
            value: '$secretCount',
            unit: '帧',
            pack: pack,
          ),
        ],
      ),
    );
  }

  Widget _buildVectorChinaMapCard(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme, {
    required Map<String, int> provinceCounts,
    required String? selectedProvince,
    required Map<String, int> overseasCityCounts,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: pack.cardSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: pack.cardBorder, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.public_rounded, size: 15, color: pack.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  selectedProvince == null
                      ? '点亮的山海版图（点选已点亮省份筛选）'
                      : '已筛选：$selectedProvince（再点取消）',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: pack.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (selectedProvince != null)
                GestureDetector(
                  onTap: () => setState(() => _activeFilterKey = null),
                  child: Text(
                    '看全部',
                    style: ThemeTypography.metaStyle(
                      color: pack.accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          AspectRatio(
            aspectRatio: 1.42,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final mapSize = Size(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                return GestureDetector(
                  key: const Key('footprint_vector_map_canvas'),
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (details) => _handleMapTap(
                    details.localPosition,
                    mapSize,
                    provinceCounts,
                  ),
                  child: RepaintBoundary(
                    child: CustomPaint(
                      size: mapSize,
                      painter: _ChinaFootprintMapPainter(
                        pack: pack,
                        provinceCounts: provinceCounts,
                        selectedProvince: selectedProvince,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (overseasCityCounts.isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: overseasCityCounts.entries.map((entry) {
                final filterKey = 'city:${entry.key}';
                final active = _activeFilterKey == filterKey;
                return SpringPressable(
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    setState(() {
                      _activeFilterKey = active ? null : filterKey;
                    });
                  },
                  borderRadius: 999,
                  rippleColor: pack.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: active ? pack.accent : pack.surfaceSecondary,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: active ? pack.accent : pack.cardBorder,
                        width: 0.6,
                      ),
                    ),
                    child: Text(
                      '海外 · ${entry.key} ${entry.value}',
                      style: ThemeTypography.metaStyle(
                        color: active ? pack.onAccent : pack.textPrimary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  void _handleMapTap(
    Offset localPos,
    Size size,
    Map<String, int> provinceCounts,
  ) {
    if (provinceCounts.isEmpty || size.width <= 0 || size.height <= 0) return;
    const pad = 10.0;
    final drawW = (size.width - pad * 2).clamp(1.0, double.infinity);
    final drawH = (size.height - pad * 2).clamp(1.0, double.infinity);

    OfflineProvinceOutline? nearest;
    var bestDist = double.infinity;
    for (final prov in OfflineGeoCatalog.chinaProvinces) {
      if ((provinceCounts[prov.name] ?? 0) <= 0) continue;
      final pt = OfflineGeoCatalog.projectChinaLatLng(
        prov.centerLat,
        prov.centerLng,
      );
      final center = Offset(pad + pt.x * drawW, pad + pt.y * drawH);
      final d = (center - localPos).distance;
      if (d < bestDist) {
        bestDist = d;
        nearest = prov;
      }
    }
    if (nearest != null && bestDist <= 42.0) {
      V3HapticsBridge.trigger('light_tap');
      final nextKey = 'province:${nearest.name}';
      setState(() {
        _activeFilterKey = _activeFilterKey == nextKey ? null : nextKey;
      });
    }
  }

  Widget _buildFilterChipsRow(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme, {
    required List<MapEntry<String, int>> sortedCities,
    required int secretCount,
  }) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      child: Row(
        children: <Widget>[
          _FilterPill(
            key: const Key('footprint_chip_all'),
            label: '全部足迹',
            active: _activeFilterKey == null,
            pack: pack,
            onTap: () => setState(() => _activeFilterKey = null),
          ),
          const SizedBox(width: 8),
          _FilterPill(
            key: const Key('footprint_chip_secret'),
            label: '秘密角落 ($secretCount)',
            active: _activeFilterKey == '__secret__',
            pack: pack,
            onTap: () => setState(() => _activeFilterKey = '__secret__'),
          ),
          for (final entry in sortedCities.take(12)) ...<Widget>[
            const SizedBox(width: 8),
            _FilterPill(
              key: Key('footprint_chip_city_${entry.key}'),
              label: '${entry.key} · ${entry.value}',
              active: _activeFilterKey == 'city:${entry.key}',
              pack: pack,
              onTap: () => setState(() {
                final k = 'city:${entry.key}';
                _activeFilterKey = _activeFilterKey == k ? null : k;
              }),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFilteredPhotoSection(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme, {
    required List<_PublicPhotoFootprint> entries,
    required bool isSecretMode,
  }) {
    if (entries.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        decoration: BoxDecoration(
          color: pack.cardSurface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: pack.cardBorder, width: 0.6),
        ),
        child: Column(
          children: <Widget>[
            Icon(
              isSecretMode
                  ? Icons.verified_rounded
                  : Icons.explore_outlined,
              size: 28,
              color: pack.textSecondary,
            ),
            const SizedBox(height: 8),
            Text(
              isSecretMode ? '秘密角落已全部归位啦' : '当前筛选下还没有公开足迹照片',
              style: ThemeTypography.bodyStyle(
                color: pack.textSecondary,
                fontSize: 13,
              ),
            ),
          ],
        ),
      );
    }

    final displayEntries = entries.take(18).toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (isSecretMode)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '以下照片缺少 GPS 或明确地名，点击照片右下角「补选城市」即可点亮地图',
              style: ThemeTypography.metaStyle(
                color: pack.textSecondary,
                fontSize: 11,
              ),
            ),
          ),
        StaticMatrixGrid(
          crossAxisCount: 3,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: 0.86,
          children: List<Widget>.generate(displayEntries.length, (index) {
            final entry = displayEntries[index];
            return GestureDetector(
              onTap: () => isSecretMode
                  ? _openAssignCitySheet(entry)
                  : _openPhotoDetail(entry),
              child: Container(
                decoration: BoxDecoration(
                  color: pack.surfaceSecondary,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: pack.cardBorder, width: 0.6),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Image(
                      image: PhotoImageProviders.stillForTier(
                        entry.photo.assetPath,
                        tier: PhotoDecodeTier.microGrid,
                        logicalScreenWidth: MediaQuery.sizeOf(context).width,
                        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                        isAnimated: entry.photo.isAnimatedImage,
                        sha256: entry.photo.sha256,
                      ),
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        color: pack.surfaceSecondary,
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.photo_outlined,
                          size: 20,
                          color: pack.textSecondary,
                        ),
                      ),
                    ),
                    Positioned(
                      left: 6,
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xB8181614),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          isSecretMode
                              ? '+ 补选城市'
                              : (entry.geo?.city ?? '秘密角落'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
        ),
      ],
    );
  }

  Widget _buildAnnualHeader(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme,
    List<int> years,
    int activeYear,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '年度回忆画报',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.sectionHeadingStyle(
            color: pack.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '把一整年的光影与城池印成可收藏的长卡片',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.metaStyle(
            color: pack.textSecondary,
            fontSize: 11,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: years.take(4).map((y) {
            final selected = y == activeYear;
            return SpringPressable(
              key: Key('annual_year_chip_$y'),
              onTap: () {
                V3HapticsBridge.trigger('light_tap');
                setState(() => _selectedYear = y);
              },
              borderRadius: 999,
              rippleColor: pack.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 5.5,
                ),
                decoration: BoxDecoration(
                  color: selected ? pack.accent : pack.cardSurface,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: selected ? pack.accent : pack.cardBorder,
                    width: 0.6,
                  ),
                ),
                child: Text(
                  '$y',
                  style: ThemeTypography.monoMetaStyle(
                    color: selected ? pack.onAccent : pack.textPrimary,
                    fontSize: 11.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildAnnualPosterPreview(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme,
    _AnnualSummaryData data,
  ) {
    final coupleLabel = widget.libraryStore.coupleLabel.trim().isEmpty
        ? '与你同框'
        : widget.libraryStore.coupleLabel.trim();
    return RepaintBoundary(
      key: _posterBoundaryKey,
      child: Container(
        key: const Key('annual_poster_card'),
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: pack.cardSurface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: pack.cardBorder, width: 0.8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: pack.accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'ANNUAL ARCHIVE · ${data.year}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: pack.accent,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ).copyWith(letterSpacing: 0.6),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    coupleLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: ThemeTypography.metaStyle(
                      color: pack.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '${data.year} · 我们并肩走过的一年',
              style: ThemeTypography.sectionHeadingStyle(
                color: pack.textPrimary,
                fontSize: 19,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              data.peakMonth != null
                  ? '这一年共定格 ${data.photoCount} 帧公开光影，${data.peakMonth} 月是我们快门最温柔的季节。'
                  : '这一年共定格 ${data.photoCount} 帧公开光影，每一帧都是彼此的证词。',
              style: ThemeTypography.bodyStyle(
                color: pack.textSecondary,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 14),
            LayoutBuilder(
              builder: (context, constraints) {
                final bool useTwoByTwo =
                    constraints.maxWidth < 340.0 ||
                    MediaQuery.textScalerOf(context).scale(1.0) > 1.15;
                final Widget box1 = _PosterMetricBox(
                  value: '${data.photoCount}',
                  label: '年度定格',
                  pack: pack,
                );
                final Widget box2 = _PosterMetricBox(
                  value: '${data.cityNames.length}',
                  label: '点亮城市',
                  pack: pack,
                );
                final Widget box3 = _PosterMetricBox(
                  value: '${data.coupleCount}',
                  label: '双人同框',
                  pack: pack,
                );
                final Widget box4 = _PosterMetricBox(
                  value: '${data.heartsTotal + data.whispersTotal}',
                  label: '心动与悄悄话',
                  pack: pack,
                );
                if (useTwoByTwo) {
                  return Column(
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(child: box1),
                          const SizedBox(width: 8),
                          Expanded(child: box2),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: <Widget>[
                          Expanded(child: box3),
                          const SizedBox(width: 8),
                          Expanded(child: box4),
                        ],
                      ),
                    ],
                  );
                }
                return Row(
                  children: <Widget>[
                    Expanded(child: box1),
                    const SizedBox(width: 8),
                    Expanded(child: box2),
                    const SizedBox(width: 8),
                    Expanded(child: box3),
                    const SizedBox(width: 8),
                    Expanded(child: box4),
                  ],
                );
              },
            ),
            if (data.highlights.isNotEmpty) ...<Widget>[
              const SizedBox(height: 14),
              Row(
                children: <Widget>[
                  for (var i = 0; i < data.highlights.length; i++) ...<Widget>[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(
                      child: AspectRatio(
                        aspectRatio: 0.82,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: pack.canvasBase,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: pack.cardBorder,
                              width: 0.6,
                            ),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(7),
                            child: Image(
                              image: PhotoImageProviders.stillForTier(
                                data.highlights[i].photo.assetPath,
                                tier: PhotoDecodeTier.microGrid,
                                logicalScreenWidth: MediaQuery.sizeOf(context).width,
                                devicePixelRatio: MediaQuery.devicePixelRatioOf(
                                  context,
                                ),
                                isAnimated: data.highlights[i].photo.isAnimatedImage,
                                sha256: data.highlights[i].photo.sha256,
                              ),
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => Container(
                                color: pack.surfaceSecondary,
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.photo_outlined,
                                  size: 18,
                                  color: pack.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
            if (data.cityNames.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                '足迹城市：${data.cityNames.take(8).join(' · ')}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: pack.textSecondary,
                  fontSize: 11,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Container(
              height: 0.6,
              color: pack.cardBorder,
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Expanded(
                  child: Text(
                    '与你同框 · 离线珍藏',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: pack.textSecondary,
                      fontSize: 10,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    '${data.year} ARCHIVE',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: ThemeTypography.metaStyle(
                      color: pack.textSecondary,
                      fontSize: 10,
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

  Widget _buildAnnualExportActions(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme,
    int year,
  ) {
    return Row(
      children: <Widget>[
        Expanded(
          child: SpringPressable(
            key: const Key('annual_poster_save_btn'),
            onTap: _exportingPoster
                ? null
                : () => _exportAnnualPoster(year: year, share: false),
            borderRadius: 14,
            rippleColor: pack.accent,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: pack.cardSurface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: pack.cardBorder, width: 0.6),
              ),
              alignment: Alignment.center,
              child: Text(
                _exportingPoster ? '生成中…' : '保存高清长卡',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  color: pack.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: SpringPressable(
            key: const Key('annual_poster_share_btn'),
            onTap: _exportingPoster
                ? null
                : () => _exportAnnualPoster(year: year, share: true),
            borderRadius: 14,
            rippleColor: pack.accent,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: pack.accent,
                borderRadius: BorderRadius.circular(14),
              ),
              alignment: Alignment.center,
              child: Text(
                _exportingPoster ? '生成中…' : '分享年度画报',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  color: pack.onAccent,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.unit,
    required this.pack,
  });

  final String label;
  final String value;
  final String unit;
  final GalleryThemePack pack;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Column(
          children: <Widget>[
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: <Widget>[
                  Text(
                    value,
                    maxLines: 1,
                    softWrap: false,
                    style: ThemeTypography.numeralStyle(
                      color: pack.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Text(
                    unit,
                    maxLines: 1,
                    softWrap: false,
                    style: ThemeTypography.metaStyle(
                      color: pack.textSecondary,
                      fontSize: 10,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: pack.textSecondary,
                fontSize: 10.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VerticalDividerLine extends StatelessWidget {
  const _VerticalDividerLine({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(width: 0.6, height: 24, color: color);
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    super.key,
    required this.label,
    required this.active,
    required this.pack,
    required this.onTap,
  });

  final String label;
  final bool active;
  final GalleryThemePack pack;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SpringPressable(
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        onTap();
      },
      borderRadius: 999,
      rippleColor: pack.accent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active ? pack.accent : pack.cardSurface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active ? pack.accent : pack.cardBorder,
            width: 0.6,
          ),
        ),
        child: Text(
          label,
          style: ThemeTypography.metaStyle(
            color: active ? pack.onAccent : pack.textPrimary,
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _PosterMetricBox extends StatelessWidget {
  const _PosterMetricBox({
    required this.value,
    required this.label,
    required this.pack,
  });

  final String value;
  final String label;
  final GalleryThemePack pack;

  @override
  Widget build(BuildContext context) {
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
        decoration: BoxDecoration(
          color: pack.canvasBase,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: pack.cardBorder, width: 0.6),
        ),
        child: Column(
          children: <Widget>[
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.numeralStyle(
                  color: pack.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  color: pack.textSecondary,
                  fontSize: 10.2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 纯 Flutter 离线矢量中国 34 省级点亮地图画笔。
class _ChinaFootprintMapPainter extends CustomPainter {
  const _ChinaFootprintMapPainter({
    required this.pack,
    required this.provinceCounts,
    required this.selectedProvince,
  });

  final GalleryThemePack pack;
  final Map<String, int> provinceCounts;
  final String? selectedProvince;

  @override
  void paint(Canvas canvas, Size size) {
    const pad = 10.0;
    final drawW = math.max(1.0, size.width - pad * 2);
    final drawH = math.max(1.0, size.height - pad * 2);

    final bgPaint = Paint()..color = pack.canvasBase;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(14)),
      bgPaint,
    );

    final maxCount = provinceCounts.values.fold<int>(
      1,
      (prev, curr) => curr > prev ? curr : prev,
    );

    for (final prov in OfflineGeoCatalog.chinaProvinces) {
      final count = provinceCounts[prov.name] ?? 0;
      final isLit = count > 0;
      final isSelected = selectedProvince == prov.name;

      final double intensity = isLit
          ? (0.36 + 0.56 * (count / maxCount)).clamp(0.36, 0.92)
          : 0.0;
      final fillPaint = Paint()
        ..style = PaintingStyle.fill
        ..color = isSelected
            ? pack.accent
            : (isLit
                  ? pack.accent.withValues(alpha: intensity)
                  : pack.surfaceSecondary);

      final strokePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isSelected ? 1.4 : 0.7
        ..strokeJoin = StrokeJoin.round
        ..color = isSelected
            ? pack.textPrimary
            : (isLit
                  ? pack.cardSurface.withValues(alpha: 0.85)
                  : pack.cardBorder);

      for (final ring in prov.rings) {
        final path = Path();
        for (var i = 0; i < ring.length; i++) {
          final projected = OfflineGeoCatalog.projectChinaLatLng(
            ring[i].$1,
            ring[i].$2,
          );
          final px = pad + projected.x * drawW;
          final py = pad + projected.y * drawH;
          if (i == 0) {
            path.moveTo(px, py);
          } else {
            path.lineTo(px, py);
          }
        }
        path.close();
        canvas.drawPath(path, fillPaint);
        canvas.drawPath(path, strokePaint);
      }
    }

    // 为点亮省份画温润高光圆点
    for (final prov in OfflineGeoCatalog.chinaProvinces) {
      final count = provinceCounts[prov.name] ?? 0;
      if (count <= 0) continue;
      final projected = OfflineGeoCatalog.projectChinaLatLng(
        prov.centerLat,
        prov.centerLng,
      );
      final center = Offset(pad + projected.x * drawW, pad + projected.y * drawH);
      final dotOuter = Paint()..color = pack.cardSurface;
      final dotInner = Paint()..color = pack.textPrimary;
      canvas.drawCircle(center, 3.4, dotOuter);
      canvas.drawCircle(center, 1.8, dotInner);
    }
  }

  @override
  bool shouldRepaint(covariant _ChinaFootprintMapPainter oldDelegate) {
    if (oldDelegate.pack.id != pack.id ||
        oldDelegate.selectedProvince != selectedProvince) {
      return true;
    }
    if (identical(oldDelegate.provinceCounts, provinceCounts)) {
      return false;
    }
    if (oldDelegate.provinceCounts.length != provinceCounts.length) {
      return true;
    }
    for (final entry in provinceCounts.entries) {
      if (oldDelegate.provinceCounts[entry.key] != entry.value) {
        return true;
      }
    }
    return false;
  }
}

/// 秘密角落城市补选弹窗。
class _CityPickerBottomSheet extends StatefulWidget {
  const _CityPickerBottomSheet({required this.theme});

  final AdaptivePhotoTheme theme;

  @override
  State<_CityPickerBottomSheet> createState() => _CityPickerBottomSheetState();
}

class _CityPickerBottomSheetState extends State<_CityPickerBottomSheet> {
  final TextEditingController _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pack = widget.theme.pack;
    final matches = OfflineGeoCatalog.searchCities(_query, limit: 30);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        key: const Key('footprint_city_picker_sheet'),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.68,
        ),
        decoration: BoxDecoration(
          color: pack.cardSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border.all(color: pack.cardBorder, width: 0.6),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(height: 10),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: pack.cardBorder,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '为这张回忆补选城市',
                      style: ThemeTypography.sectionHeadingStyle(
                        color: pack.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: pack.canvasBase,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: pack.cardBorder, width: 0.6),
                      ),
                      child: TextField(
                        key: const Key('footprint_city_search_input'),
                        controller: _controller,
                        onChanged: (v) => setState(() => _query = v),
                        style: ThemeTypography.bodyStyle(
                          color: pack.textPrimary,
                          fontSize: 14,
                        ),
                        decoration: InputDecoration(
                          border: InputBorder.none,
                          hintText: '搜索城市、景点或国家（如 大理、京都、三亚）',
                          hintStyle: ThemeTypography.metaStyle(
                            color: pack.textSecondary,
                            fontSize: 13,
                          ),
                          icon: Icon(
                            Icons.search_rounded,
                            size: 18,
                            color: pack.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: BoundedLazyList(
                  itemCount: matches.length,
                  estimatedItemExtent: 46,
                  verticalPadding: 16,
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount: matches.length,
                    separatorBuilder: (_, _) =>
                        Container(height: 0.6, color: pack.cardBorder),
                    itemBuilder: (context, index) {
                    final city = matches[index];
                    return InkWell(
                      key: Key('footprint_city_option_${city.name}'),
                      onTap: () => Navigator.of(context).pop(city),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        child: Row(
                          children: <Widget>[
                            Icon(
                              Icons.location_on_outlined,
                              size: 16,
                              color: pack.accent,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                city.displayLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  color: pack.textPrimary,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                            Text(
                              city.isChina ? '国内' : city.country,
                              style: ThemeTypography.metaStyle(
                                color: pack.textSecondary,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
