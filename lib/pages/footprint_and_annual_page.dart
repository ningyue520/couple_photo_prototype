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
import '../services/diagnostic_log_service.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/rituals_store.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/lazy_layout_helpers.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import 'photo_viewer_page.dart';

/// 打开「离线矢量足迹地图与年度回忆画报」页面。
Future<void> openFootprintAndAnnualPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  RitualsStore? ritualsStore,
  CoupleSpaceStore? coupleSpaceStore,
}) {
  return Navigator.of(context).push<void>(
    GalleryPageRoute<void>(
      builder: (_) => FootprintAndAnnualPage(
        theme: theme,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        ritualsStore: ritualsStore,
        coupleSpaceStore: coupleSpaceStore,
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
    this.coupleSpaceStore,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore? ritualsStore;
  final CoupleSpaceStore? coupleSpaceStore;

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
  bool _assignCitySheetOpen = false;
  bool _tabletAnnualMode = false;
  int _coupleRevision = 0;

  // 按 libraryRevision / interactionRevision / coupleRevision 记忆化足迹索引与年度汇总，避免点选交互全库重扫。
  int _cachedLibRev = -1;
  int _cachedCoupleRev = -1;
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
  int _cachedAnnualCoupleRev = -1;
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
    widget.coupleSpaceStore?.addListener(_onCoupleChanged);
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
    if (oldWidget.coupleSpaceStore != widget.coupleSpaceStore) {
      oldWidget.coupleSpaceStore?.removeListener(_onCoupleChanged);
      widget.coupleSpaceStore?.addListener(_onCoupleChanged);
      _coupleRevision++;
      _cachedCoupleRev = -1;
      _cachedAnnualCoupleRev = -1;
    }
  }

  @override
  void dispose() {
    widget.libraryStore.removeListener(_onStoreChanged);
    widget.interactionStore.removeListener(_onStoreChanged);
    widget.coupleSpaceStore?.removeListener(_onCoupleChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  void _onCoupleChanged() {
    _coupleRevision++;
    if (mounted) setState(() {});
  }

  bool _isPhotoHiddenForMe(String photoId) {
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) return false;
    final canonical = coupleStore.mergeEngine.resolveCanonicalPhotoId(photoId);
    final rec = coupleStore.mergeEngine.photos[canonical];
    return rec != null &&
        rec.hiddenByMemberIds.contains(coupleStore.myMemberId);
  }

  void _ensureFootprintsMemoized() {
    final int libRev = widget.libraryStore.libraryRevision;
    if (libRev == _cachedLibRev && _coupleRevision == _cachedCoupleRev) return;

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
    _cachedCoupleRev = _coupleRevision;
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
        _cachedAnnualInterRev == interRev &&
        _cachedAnnualCoupleRev == _coupleRevision) {
      return _cachedAnnualData!;
    }
    final data = _buildAnnualSummary(year, _cachedAllEntries);
    _cachedAnnualYear = year;
    _cachedAnnualLibRev = libRev;
    _cachedAnnualInterRev = interRev;
    _cachedAnnualCoupleRev = _coupleRevision;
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
        if (_isPhotoHiddenForMe(photo.id)) continue;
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
            ? '已从旧照拍摄信息补全 $updated 张照片足迹'
            : '旧照未包含位置信息，可在「秘密角落」手动补选城市',
        theme: _liveTheme,
        icon: updated > 0
            ? Icons.travel_explore_rounded
            : Icons.info_outline_rounded,
      );
    } catch (error) {
      DiagnosticLogService.instance.record(
        module: 'footprint_annual',
        action: 'backfill_gps',
        code: error is PlatformException ? error.code : 'io_error',
      );
      if (mounted) {
        GlassToast.show(
          context,
          error is PlatformException
              ? DiagnosticLogService.describeStructuredError(error.code)
              : '补读旧照位置信息未能完成，请稍后重试',
          theme: _liveTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _backfillingGps = false);
    }
  }

  Future<void> _openAssignCitySheet(_PublicPhotoFootprint entry) async {
    if (_assignCitySheetOpen || _exportingPoster) return;
    _assignCitySheetOpen = true;
    V3HapticsBridge.trigger('light_tap');
    try {
      final picked = await showGalleryModalSheet<OfflineGeoCity>(
        context: context,
        theme: _liveTheme,
        sheetKey: const Key('footprint_city_picker_sheet'),
        title: '为这张回忆补选城市',
        maxHeightFactor: 0.72,
        contentPadding: EdgeInsets.zero,
        themeListenable: widget.libraryStore,
        themeResolver: () => _liveTheme,
        builder: (sheetCtx) => _CityPickerBottomSheet(
          theme: GalleryModalSheetScope.themeOf(sheetCtx) ?? _liveTheme,
        ),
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
    } finally {
      _assignCitySheetOpen = false;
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
      if (boundary == null ||
          !boundary.attached ||
          !boundary.hasSize ||
          boundary.size.isEmpty) {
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

      final outDir = await MediaImportService.instance
          .resolveExportCacheDirectory();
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
            : DiagnosticLogService.describeStructuredError(result.errorCode),
        theme: _liveTheme,
        icon: result.ok
            ? Icons.check_circle_outline_rounded
            : Icons.error_outline_rounded,
      );
    } catch (error) {
      handedToShare = false;
      DiagnosticLogService.instance.record(
        module: 'footprint_annual',
        action: share ? 'share_poster' : 'save_poster',
        code: error is PlatformException ? error.code : 'io_error',
      );
      if (mounted) {
        GlassToast.show(
          context,
          error is PlatformException
              ? DiagnosticLogService.describeStructuredError(error.code)
              : '年度画报导出未能完成，请稍后重试',
          theme: _liveTheme,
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
    if (_isPhotoHiddenForMe(entry.photo.id)) return;
    final latestAlbum =
        widget.libraryStore.albumById(entry.album.albumId) ?? entry.album;
    final trashedIds = widget.libraryStore.trashItems
        .expand((item) => item.allPhotos)
        .map((p) => p.id)
        .toSet();
    final visiblePhotos = latestAlbum.photos
        .where(
          (p) =>
              !trashedIds.contains(p.id) &&
              !_isPhotoHiddenForMe(p.id) &&
              _isPublicSafePath(p.assetPath),
        )
        .toList(growable: false);
    final index = visiblePhotos.indexWhere((p) => p.id == entry.photo.id);
    if (index < 0) return;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final double thumbDecodeWidth = math.min(screenWidth / 3.0, 240.0);
    final viewerEntries = visiblePhotos
        .map((p) => LibraryPhotoEntry(album: latestAlbum, photo: p))
        .toList(growable: false);
    final thumbProviders = <String, ImageProvider>{
      for (final item in viewerEntries)
        item.photo.id: PhotoImageProviders.stillForTier(
          item.photo.assetPath,
          tier: PhotoDecodeTier.microGrid,
          logicalScreenWidth: thumbDecodeWidth,
          devicePixelRatio: dpr,
          isAnimated: item.photo.isAnimatedImage,
          sha256: item.photo.sha256,
        ),
    };
    Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => PhotoViewerPage(
          entries: viewerEntries,
          initialIndex: index,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          thumbnailProviders: thumbProviders,
          ritualsStore: widget.ritualsStore,
          coupleSpaceStore: widget.coupleSpaceStore,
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
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final bool isSplitLandscape = windowSpec.useCompactSplit;
    final bool isTabletPortrait =
        windowSpec.isTabletDevice && !isSplitLandscape;
    final double hPad = windowSpec.horizontalPadding;

    Widget buildBodyContent() {
      if (isSplitLandscape) {
        if (_tabletAnnualMode) {
          final double annualStageMaxW = windowSpec.contentMaxWidth.isFinite
              ? math.min(windowSpec.contentMaxWidth, 1080.0)
              : double.infinity;
          return AppResponsiveStage(
            spec: windowSpec,
            maxWidth: annualStageMaxW,
            horizontalPadding: hPad,
            topPadding: 6,
            bottomPadding: 12,
            child: Row(
              key: const Key('footprint_tablet_annual_split'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  flex: 52,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final double availW = constraints.maxWidth;
                      final double designW = math.min(
                        480.0,
                        math.max(280.0, availW),
                      );
                      return SingleChildScrollView(
                        key: const PageStorageKey<String>(
                          'footprint_annual_poster_scroll',
                        ),
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Align(
                          key: const Key('split_left_pane_top'),
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            key: const Key('annual_poster_stage'),
                            constraints: BoxConstraints(maxWidth: designW),
                            child: KeyedSubtree(
                              key: const Key(
                                'footprint_tablet_annual_poster_guard',
                              ),
                              child: _buildAnnualPosterPreview(
                                pack,
                                theme,
                                annualData,
                                posterLogicalWidth: designW,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 18),
                Expanded(
                  flex: 48,
                  child: KeyedSubtree(
                    key: const Key('split_right_pane_top'),
                    child: SingleChildScrollView(
                      key: const PageStorageKey<String>(
                        'footprint_annual_right_scroll',
                      ),
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          _buildAnnualHeader(pack, theme, years, activeYear),
                          const SizedBox(height: 12),
                          _buildFootprintStatsBanner(
                            pack,
                            theme,
                            provinceCount: provinceCounts.length,
                            cityCount: cityCounts.length,
                            locatedCount:
                                allEntries.length - secretEntries.length,
                            secretCount: secretEntries.length,
                            compact: windowSpec.isCompactHeight,
                          ),
                          const SizedBox(height: 12),
                          _buildAnnualExportActions(pack, theme, activeYear),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        return AppResponsiveStage(
          spec: windowSpec,
          horizontalPadding: hPad,
          topPadding: windowSpec.isCompactHeight ? 4 : 6,
          bottomPadding: windowSpec.isCompactHeight ? 8 : 14,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double availW = constraints.maxWidth;
              final double availH = constraints.maxHeight;
              final bool compactLandscape =
                  availH < 440.0 || windowSpec.isCompactHeight;
              final double gap = compactLandscape ? 12.0 : 18.0;
              final double innerW = math.max(320.0, availW - gap);
              final int leftFlex = compactLandscape ? 54 : 58;
              final int rightFlex = 100 - leftFlex;
              final double rightPaneW = innerW * (rightFlex / 100.0);
              final int rawGridCols = windowSpec.gridColumnsForWidth(
                rightPaneW,
                targetTileWidth: compactLandscape ? 136.0 : 162.0,
                minCols: 2,
                maxCols: 3,
              );
              final int gridCols = resolveAdaptiveGridColumns(
                maxColumns: rawGridCols,
                itemCount: filteredEntries.length,
                minColumns: 2,
              );

              final Widget statsBanner = _buildFootprintStatsBanner(
                pack,
                theme,
                provinceCount: provinceCounts.length,
                cityCount: cityCounts.length,
                locatedCount: allEntries.length - secretEntries.length,
                secretCount: secretEntries.length,
                compact: compactLandscape,
              );
              final Widget mapCard = _buildVectorChinaMapCard(
                pack,
                theme,
                provinceCounts: provinceCounts,
                selectedProvince: selectedProvince,
                overseasCityCounts: overseasCityCounts,
                fillAvailableHeight: true,
                compact: compactLandscape,
              );

              return Row(
                key: const Key('footprint_tablet_landscape_split'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(
                    flex: leftFlex,
                    child: compactLandscape
                        ? KeyedSubtree(
                            key: const Key('split_left_pane_top'),
                            child: mapCard,
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              KeyedSubtree(
                                key: const Key('split_left_pane_top'),
                                child: statsBanner,
                              ),
                              const SizedBox(height: 10),
                              Expanded(child: mapCard),
                            ],
                          ),
                  ),
                  SizedBox(width: gap),
                  Expanded(
                    flex: rightFlex,
                    child: SingleChildScrollView(
                      key: const PageStorageKey<String>('footprint_map_scroll'),
                      controller: _scrollController,
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      padding: const EdgeInsets.only(bottom: 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          if (compactLandscape) ...<Widget>[
                            KeyedSubtree(
                              key: const Key('split_right_pane_top'),
                              child: statsBanner,
                            ),
                            const SizedBox(height: 8),
                            _buildRightFilterHeaderCard(
                              pack,
                              theme,
                              sortedCities: sortedCities,
                              secretCount: secretEntries.length,
                              filteredCount: filteredEntries.length,
                              compact: compactLandscape,
                            ),
                          ] else
                            KeyedSubtree(
                              key: const Key('split_right_pane_top'),
                              child: _buildRightFilterHeaderCard(
                                pack,
                                theme,
                                sortedCities: sortedCities,
                                secretCount: secretEntries.length,
                                filteredCount: filteredEntries.length,
                                compact: compactLandscape,
                              ),
                            ),
                          if (!compactLandscape &&
                              sortedCities.isNotEmpty) ...<Widget>[
                            const SizedBox(height: 10),
                            _buildTabletCityRankCard(
                              pack,
                              sortedCities: sortedCities,
                            ),
                          ],
                          SizedBox(height: compactLandscape ? 8 : 10),
                          _buildFilteredPhotoSection(
                            pack,
                            theme,
                            entries: filteredEntries,
                            isSecretMode: _activeFilterKey == '__secret__',
                            crossAxisCount: gridCols,
                            sectionWidth: rightPaneW,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      }

      final double portraitStageInnerW = math.max(
        240.0,
        (isTabletPortrait
                ? math.min(windowSpec.width, windowSpec.contentMaxWidth)
                : windowSpec.width) -
            hPad * 2,
      );
      final double annualPosterWidth = math.min(480.0, portraitStageInnerW);

      final Widget singleColumnScroll = CustomScrollView(
        key: const PageStorageKey<String>('footprint_map_scroll'),
        controller: _scrollController,
        scrollCacheExtent: windowSpec.scrollCacheExtentSpec,
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 28),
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
                  crossAxisCount: isTabletPortrait
                      ? resolveAdaptiveGridColumns(
                          maxColumns: 3,
                          itemCount: filteredEntries.length,
                          minColumns: 2,
                        )
                      : 2,
                  sectionWidth: portraitStageInnerW,
                ),
                const SizedBox(height: 24),
                _buildAnnualHeader(pack, theme, years, activeYear),
                const SizedBox(height: 12),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        KeyedSubtree(
                          key: const Key('annual_poster_stage'),
                          child: _buildAnnualPosterPreview(
                            pack,
                            theme,
                            annualData,
                            posterLogicalWidth: annualPosterWidth,
                          ),
                        ),
                        const SizedBox(height: 12),
                        _buildAnnualExportActions(pack, theme, activeYear),
                      ],
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ],
      );
      if (isTabletPortrait) {
        return AppResponsiveStage(
          spec: windowSpec,
          horizontalPadding: 0,
          child: KeyedSubtree(
            key: const Key('footprint_tablet_portrait_stage'),
            child: singleColumnScroll,
          ),
        );
      }
      return singleColumnScroll;
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: theme.statusBarIconBrightness,
        statusBarBrightness: theme.isLight ? Brightness.light : Brightness.dark,
        systemNavigationBarColor: pack.canvasBase,
        systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
      ),
      child: PopScope(
        canPop: !_exportingPoster,
        child: Scaffold(
          key: const Key('footprint_and_annual_page'),
          backgroundColor: pack.canvasBase,
          body: SafeArea(
            child: Column(
              children: <Widget>[
                _buildTopBar(
                  context,
                  pack,
                  theme,
                  windowSpec: windowSpec,
                  showTabletModeSwitcher: isSplitLandscape,
                ),
                Expanded(child: buildBodyContent()),
              ],
            ),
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
    AdaptivePhotoTheme theme, {
    required AppWindowSpec windowSpec,
    bool showTabletModeSwitcher = false,
  }) {
    final double hPad = windowSpec.horizontalPadding;
    final bool compactTop = windowSpec.isCompactHeight;
    final double? topBarMaxW =
        (showTabletModeSwitcher && _tabletAnnualMode && windowSpec.contentMaxWidth.isFinite)
            ? math.min(windowSpec.contentMaxWidth, 1080.0)
            : null;
    return AppResponsiveStage(
      spec: windowSpec,
      maxWidth: topBarMaxW,
      horizontalPadding: hPad,
      topPadding: compactTop ? 2 : 6,
      bottomPadding: compactTop ? 2 : 4,
      child: clampResponsiveTextScale(
        context: context,
        maxScale: 1.25,
        child: Row(
          children: <Widget>[
            GalleryBackButton(
              key: const Key('footprint_back_btn'),
              theme: theme,
              enabled: !_exportingPoster,
              onTap: () {
                if (_exportingPoster) return;
                if (ModalRoute.of(context)?.isCurrent == true) {
                  Navigator.of(context).pop();
                }
              },
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '足迹与年度画报',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: pack.textPrimary,
                      fontSize: compactTop ? 15.5 : 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (!compactTop)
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
            if (showTabletModeSwitcher) ...<Widget>[
              const SizedBox(width: 8),
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.15,
                child: Container(
                  padding: const EdgeInsets.all(2.5),
                  decoration: BoxDecoration(
                    color: pack.cardSurface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: pack.cardBorder, width: 0.6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _buildTabletModeChip(
                        key: const Key('footprint_tablet_mode_map'),
                        label: '足迹地图',
                        active: !_tabletAnnualMode,
                        pack: pack,
                        onTap: _exportingPoster
                            ? null
                            : () {
                                if (!_tabletAnnualMode) return;
                                V3HapticsBridge.trigger('light_tap');
                                setState(() => _tabletAnnualMode = false);
                              },
                      ),
                      _buildTabletModeChip(
                        key: const Key('footprint_tablet_mode_annual'),
                        label: '年度画报',
                        active: _tabletAnnualMode,
                        pack: pack,
                        onTap: _exportingPoster
                            ? null
                            : () {
                                if (_tabletAnnualMode) return;
                                V3HapticsBridge.trigger('light_tap');
                                setState(() => _tabletAnnualMode = true);
                              },
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(width: 8),
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.15,
              child: Semantics(
                button: true,
                enabled: !_backfillingGps,
                excludeSemantics: true,
                label: _backfillingGps ? '补读位置信息中' : '补全足迹',
                child: Opacity(
                  opacity: _backfillingGps ? 0.52 : 1.0,
                  child: SpringPressable(
                    key: const Key('footprint_backfill_gps_btn'),
                    onTap: _backfillingGps ? null : _triggerGpsBackfill,
                    borderRadius: 999,
                    rippleColor: pack.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 7,
                      ),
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
                            _backfillingGps ? '补读中…' : '补全足迹',
                            maxLines: 1,
                            softWrap: false,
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
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabletModeChip({
    required Key key,
    required String label,
    required bool active,
    required GalleryThemePack pack,
    required VoidCallback? onTap,
  }) {
    final bool enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: active,
      label: label,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.45,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: active ? pack.accent : Colors.transparent,
            ),
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: ThemeTypography.metaStyle(
                color: active ? pack.onAccent : pack.textSecondary,
                fontSize: 11.8,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabletCityRankCard(
    GalleryThemePack pack, {
    required List<MapEntry<String, int>> sortedCities,
  }) {
    final topCities = sortedCities.take(5).toList(growable: false);
    final int maxCount = topCities.isEmpty ? 1 : math.max(1, topCities.first.value);
    return Container(
      key: const Key('footprint_tablet_city_rank_card'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: pack.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: pack.cardBorder, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '城市足迹统计榜',
            style: ThemeTypography.metaStyle(
              color: pack.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          for (int i = 0; i < topCities.length; i++) ...<Widget>[
            Semantics(
              button: true,
              selected: _activeFilterKey == 'city:${topCities[i].key}',
              label: '${topCities[i].key}，${topCities[i].value} 张照片',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  final k = 'city:${topCities[i].key}';
                  setState(() {
                    _activeFilterKey = _activeFilterKey == k ? null : k;
                  });
                },
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: <Widget>[
                      SizedBox(
                        width: 68,
                        child: Text(
                          topCities[i].key,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: _activeFilterKey == 'city:${topCities[i].key}'
                                ? pack.accent
                                : pack.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            height: 6,
                            color: pack.surfaceSecondary,
                            alignment: Alignment.centerLeft,
                            child: FractionallySizedBox(
                              widthFactor: (topCities[i].value / maxCount).clamp(
                                0.12,
                                1.0,
                              ),
                              child: Container(color: pack.accent),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${topCities[i].value}',
                        style: ThemeTypography.monoMetaStyle(
                          color: pack.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 右栏顶部齐平筛选总卡：与左栏统计卡同材质、同圆角、同顶线齐平，彻底消除右栏孤立悬浮胶囊。
  Widget _buildRightFilterHeaderCard(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme, {
    required List<MapEntry<String, int>> sortedCities,
    required int secretCount,
    required int filteredCount,
    bool compact = false,
  }) {
    final String activeTitle;
    if (_activeFilterKey == null) {
      activeTitle = '全部足迹影集';
    } else if (_activeFilterKey == '__secret__') {
      activeTitle = '秘密角落';
    } else if (_activeFilterKey!.startsWith('province:')) {
      activeTitle = _activeFilterKey!.substring('province:'.length);
    } else if (_activeFilterKey!.startsWith('city:')) {
      activeTitle = _activeFilterKey!.substring('city:'.length);
    } else {
      activeTitle = '足迹筛选';
    }

    return Container(
      key: const Key('footprint_right_filter_header_card'),
      padding: EdgeInsets.fromLTRB(
        14,
        compact ? 8 : 11,
        14,
        compact ? 8 : 11,
      ),
      decoration: BoxDecoration(
        color: pack.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: pack.cardBorder, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.photo_library_outlined, size: 14, color: pack.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  activeTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: pack.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '$filteredCount 帧',
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.monoMetaStyle(
                  color: pack.textSecondary,
                  fontSize: 11.2,
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 6 : 8),
          _buildFilterChipsRow(
            pack,
            theme,
            sortedCities: sortedCities,
            secretCount: secretCount,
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
    bool compact = false,
  }) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 14,
        vertical: compact ? 7 : 12,
      ),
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
    bool fillAvailableHeight = false,
    bool compact = false,
  }) {
    Widget buildMapCanvas() {
      return AspectRatio(
        aspectRatio: 1.42,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final mapSize = Size(
              constraints.maxWidth,
              constraints.maxHeight,
            );
            return Semantics(
              container: true,
              label: selectedProvince == null ? '足迹地图' : '足迹地图，已选择$selectedProvince',
              hint: provinceCounts.isEmpty ? '暂无点亮的省份' : '使用自定义操作选择省份',
              customSemanticsActions: {
                for (final entry in provinceCounts.entries)
                  if (entry.value > 0)
                    CustomSemanticsAction(label: '查看${entry.key}，${entry.value}张照片'): () {
                      final key = 'province:${entry.key}';
                      setState(() => _activeFilterKey = _activeFilterKey == key ? null : key);
                    },
              },
              child: GestureDetector(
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
              ),
            );
          },
        ),
      );
    }

    Widget buildOverseasChips() {
      final chips = overseasCityCounts.entries.map((entry) {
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
              maxLines: 1,
              softWrap: false,
              style: ThemeTypography.metaStyle(
                color: active ? pack.onAccent : pack.textPrimary,
                fontSize: 11,
              ),
            ),
          ),
        );
      }).toList();

      if (fillAvailableHeight) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Row(
            children: <Widget>[
              for (int i = 0; i < chips.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(width: 6),
                chips[i],
              ],
            ],
          ),
        );
      }
      return Wrap(spacing: 6, runSpacing: 6, children: chips);
    }

    return Container(
      key: const Key('footprint_china_map_card'),
      padding: EdgeInsets.all(compact ? 10 : 14),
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
                    fontSize: compact ? 11.2 : 12,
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
          SizedBox(height: compact ? 6 : 10),
          if (fillAvailableHeight)
            Expanded(child: Center(child: buildMapCanvas()))
          else
            buildMapCanvas(),
          if (overseasCityCounts.isNotEmpty) ...<Widget>[
            SizedBox(height: compact ? 6 : 10),
            buildOverseasChips(),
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
            label: '秘密角落 $secretCount',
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
    int crossAxisCount = 3,
    double? sectionWidth,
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
    final double resolvedSectionW =
        sectionWidth ?? math.max(240.0, MediaQuery.sizeOf(context).width - 32.0);
    final double spacing = crossAxisCount <= 2 ? 10.0 : 8.0;
    final double tileLogicalWidth = math.max(
      64.0,
      (resolvedSectionW - spacing * (crossAxisCount - 1)) / crossAxisCount,
    );
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (isSecretMode)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '以下照片缺少位置信息或明确地名，点击照片右下角「补选城市」即可点亮地图',
              style: ThemeTypography.metaStyle(
                color: pack.textSecondary,
                fontSize: 11,
              ),
            ),
          ),
        StaticMatrixGrid(
          crossAxisCount: crossAxisCount,
          mainAxisSpacing: spacing,
          crossAxisSpacing: spacing,
          childAspectRatio: crossAxisCount <= 2 ? 0.80 : 0.78,
          children: List<Widget>.generate(displayEntries.length, (index) {
            final entry = displayEntries[index];
            final bool hasCity = entry.geo != null;
            final String labelText = isSecretMode
                ? '+ 补选城市'
                : (entry.geo?.city ?? '秘密角落');
            return RepaintBoundary(
              child: GestureDetector(
                onTap: () => isSecretMode
                    ? _openAssignCitySheet(entry)
                    : _openPhotoDetail(entry),
                child: Container(
                  decoration: BoxDecoration(
                    color: pack.cardSurface,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: pack.cardBorder, width: 0.6),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(
                        child: Image(
                          image: PhotoImageProviders.stillForTier(
                            entry.photo.assetPath,
                            tier: PhotoDecodeTier.microGrid,
                            logicalScreenWidth: tileLogicalWidth,
                            devicePixelRatio: dpr,
                            isAnimated: entry.photo.isAnimatedImage,
                            sha256: entry.photo.sha256,
                          ),
                          fit: BoxFit.cover,
                          alignment: entry.photo.smartAlignment,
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
                      ),
                      clampResponsiveTextScale(
                        context: context,
                        maxScale: 1.25,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 30),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: pack.cardSurface,
                            border: Border(
                              top: BorderSide(
                                color: pack.cardBorder.withValues(alpha: 0.55),
                                width: 0.5,
                              ),
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                isSecretMode
                                    ? Icons.add_location_alt_outlined
                                    : (hasCity
                                          ? Icons.place_outlined
                                          : Icons.explore_outlined),
                                size: 11.5,
                                color: isSecretMode || hasCity
                                    ? pack.accent
                                    : pack.textSecondary,
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  labelText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: isSecretMode
                                        ? pack.accent
                                        : pack.textPrimary,
                                    fontSize: 10.8,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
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
          children: years.map((y) {
            final selected = y == activeYear;
            return Semantics(
              button: true,
              enabled: !_exportingPoster,
              selected: selected,
              label: '$y 年',
              child: Opacity(
                opacity: _exportingPoster ? 0.55 : 1.0,
                child: SpringPressable(
                  key: Key('annual_year_chip_$y'),
                  onTap: _exportingPoster
                      ? null
                      : () {
                          V3HapticsBridge.trigger('light_tap');
                          setState(() => _selectedYear = y);
                        },
                  borderRadius: 999,
                  rippleColor: pack.accent,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 38),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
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
                        fontSize: 11.4,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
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
    _AnnualSummaryData data, {
    double? posterLogicalWidth,
  }) {
    final double resolvedPosterW =
        posterLogicalWidth ??
        math.min(MediaQuery.sizeOf(context).width - 32.0, 480.0);
    final double highlightTileW = math.max(
      72.0,
      (resolvedPosterW - 52.0) / math.max(1, data.highlights.length),
    );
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
                final bool isPaired = widget.coupleSpaceStore?.isPaired == true;
                final Widget box3 = _PosterMetricBox(
                  value: '${data.coupleCount}',
                  label: isPaired ? '双人同框' : '人物合照',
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
                        aspectRatio: data.highlights.length == 1 ? 1.32 : 0.82,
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
                                logicalScreenWidth: highlightTileW,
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
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 120),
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
    final AdaptivePhotoTheme activeTheme =
        GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final pack = activeTheme.pack;
    final matches = OfflineGeoCatalog.searchCities(_query, limit: 30);
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );

    final Widget content = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
          child: OpticalSurfaceCard(
            theme: activeTheme,
            borderRadius: 12,
            elevation: 0.15,
            color: pack.canvasBase,
            padding: const EdgeInsets.symmetric(horizontal: 12),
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
                return Semantics(
                  button: true,
                  label: '选择城市 ${city.displayLabel}',
                  child: InkWell(
                    key: Key('footprint_city_option_${city.name}'),
                    onTap: () {
                      if (ModalRoute.of(context)?.isCurrent == true) {
                        Navigator.of(context).pop(city);
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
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
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );

    if (isDesktopModal) {
      return content;
    }
    return KeyboardAwareSheetWrapper(
      theme: activeTheme,
      child: content,
    );
  }
}
