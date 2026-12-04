import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/anniversary_item.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../utils/image_providers.dart';
import 'media_import_service.dart';
import 'photo_palette_extractor.dart';

export '../models/anniversary_item.dart';

/// 全库照片时间流条目，附带所属相册引用以便看图页与操作面板复用。
class LibraryPhotoEntry {
  const LibraryPhotoEntry({required this.album, required this.photo});

  final AlbumModel album;
  final PhotoItem photo;
}

/// 首页「往年今日 / 相爱里程碑」时光胶囊类型。
enum MemoriesCapsuleKind { onThisDay, milestone, combined }

/// 首页时光胶囊聚合结果（支持跨多年往年今日、闰年回退、整天数与精确日历周年里程碑）。
class MemoriesCapsulePayload {
  const MemoriesCapsulePayload({
    required this.kind,
    required this.badgeLabel,
    required this.title,
    required this.subtitle,
    required this.entries,
    required this.yearsSpanned,
    required this.isLeapDayFallback,
    required this.milestoneDays,
    required this.anniversaryYears,
    required this.dateKey,
  });

  final MemoriesCapsuleKind kind;
  final String badgeLabel;
  final String title;
  final String subtitle;
  final List<LibraryPhotoEntry> entries;
  final List<int> yearsSpanned;
  final bool isLeapDayFallback;
  final int? milestoneDays;
  final int? anniversaryYears;
  final String dateKey;
}

/// 多相册、自定义分类、导入照片元数据及应用设置的本地离线仓库。
class AlbumDeletionException implements Exception {
  const AlbumDeletionException({required this.committed, required this.cause});

  final bool committed;
  final Object cause;

  @override
  String toString() =>
      'AlbumDeletionException(committed: $committed, cause: $cause)';
}

class AlbumLibraryStore extends ChangeNotifier {
  AlbumLibraryStore({
    Future<ExtractedPhotoPalette> Function(String)? extractPalette,
    this.onPhotosDeletedCommitted,
  }) : _extractPalette =
           extractPalette ?? PhotoPaletteExtractor.extractFromPath;

  static const int currentSchemaVersion = 2;
  static const int isolateEncodePhotoThreshold = 150;

  final Future<ExtractedPhotoPalette> Function(String) _extractPalette;
  void Function(Set<String> removedPhotoIds)? onPhotosDeletedCommitted;
  final Map<String, int> _pendingFileDeletions = <String, int>{};
  final Map<String, ({String path, bool isLocal, int version})>
  _pendingInteractionCleanups =
      <String, ({String path, bool isLocal, int version})>{};
  final Set<String> _deletedLocalPhotoPaths = <String>{};
  Future<void>? _cleanupFuture;
  Future<void>? _interactionCleanupFuture;
  Future<void> Function(Set<String>)? _durableInteractionCleanup;
  final Set<String> _interactionCleanupIds = <String>{};
  final Set<String> _interactionCleanupPaths = <String>{};

  void attachInteractionCleanup(
    void Function(Set<String> removedPhotoIds)? callback,
  ) {
    onPhotosDeletedCommitted = callback;
  }

  void attachDurableInteractionCleanup(
    Future<void> Function(Set<String>) callback,
  ) {
    _durableInteractionCleanup = callback;
  }

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/storage',
  );
  static const String _storageFileName = 'library_state.json';

  static const List<String> defaultCategories = <String>[
    '旅行',
    '日常',
    '纪念日',
    '美食',
  ];

  final List<String> _categories = List<String>.from(defaultCategories);
  ({String oldName, String newName})? _lastRenamedCategory;

  /// 仅在 `renameCategory` 同步派发 `notifyListeners()` 期间携带 `oldName -> newName`，
  /// 供 UI 监听器无缝迁移当前选中的分类而不误退回「全部」。
  ({String oldName, String newName})? get lastRenamedCategory =>
      _lastRenamedCategory;
  final List<AlbumModel> _albums = <AlbumModel>[];
  List<LibraryPhotoEntry>? _orderedPhotoEntries;
  List<LibraryPhotoEntry>? _motionPhotoEntriesCache;
  List<AlbumModel>? _sortedAlbumsCache;
  final Map<String, List<AlbumModel>> _categoryAlbumsCache =
      <String, List<AlbumModel>>{};
  Map<String, AlbumModel>? _albumByIdCache;
  Set<String>? _photoPathCache;
  Set<String>? _mediaPathCache;
  String? _capsuleCacheDateKey;
  bool _hasCapsuleCache = false;
  MemoriesCapsulePayload? _capsuleCache;
  String? _nearestAnniversaryCacheDateKey;
  bool _hasNearestAnniversaryCache = false;
  ResolvedAnniversary? _nearestAnniversaryCache;
  final Set<String> _recentlyAddedPhotoIds = <String>{};
  String? _recentlyAddedAlbumId;

  void _invalidateQueryCaches() {
    _orderedPhotoEntries = null;
    _motionPhotoEntriesCache = null;
    _sortedAlbumsCache = null;
    _categoryAlbumsCache.clear();
    _albumByIdCache = null;
    _photoPathCache = null;
    _mediaPathCache = null;
    _capsuleCacheDateKey = null;
    _hasCapsuleCache = false;
    _capsuleCache = null;
    _nearestAnniversaryCacheDateKey = null;
    _hasNearestAnniversaryCache = false;
    _nearestAnniversaryCache = null;
  }

  void _invalidateDerivedCaches() => _invalidateQueryCaches();

  String _coupleLabel = '我 & 你';
  String _anniversaryDate = '';
  final List<AnniversaryItem> _anniversaries = <AnniversaryItem>[];
  String _coupleSignature = '把并肩看过的光影，都收进私人画册';
  ThemeAtmosphere _themeAtmosphere = ThemeAtmosphere.adaptive;
  GalleryThemeId _galleryTheme = GalleryThemeId.warmPaper;
  GalleryThemeId _lastLightGalleryTheme = GalleryThemeId.warmPaper;
  bool _ambientTintEnabled = true;
  bool _hasSeenIntro = false;
  bool _motionSoundEnabled = false;
  bool _spaceSaverEnabled = false;
  String? _dismissedCapsuleDate;
  bool _loaded = false;
  bool _loadFailed = false;
  bool _disposed = false;

  Future<void>? _loadFuture;
  Future<bool>? _writeFuture;
  Timer? _debounce;
  int _version = 0;
  int _persistedVersion = 0;
  int _reloadEpoch = 0;
  int _idSeq = 0;
  bool _hydratingPalettes = false;
  bool _pendingHydration = false;
  String? _priorityAlbumId;

  bool get isLoaded => _loaded;
  String get coupleLabel => _coupleLabel;
  String get anniversaryDate => _anniversaryDate;
  List<AnniversaryItem> get anniversaries =>
      List<AnniversaryItem>.unmodifiable(_anniversaries);
  ResolvedAnniversary? get nearestAnniversary {
    final now = DateTime.now();
    final key = _formatDate(now);
    if (_hasNearestAnniversaryCache &&
        _nearestAnniversaryCacheDateKey == key) {
      return _nearestAnniversaryCache;
    }
    final resolved = resolveNearestAnniversaryOn(now);
    _nearestAnniversaryCacheDateKey = key;
    _nearestAnniversaryCache = resolved;
    _hasNearestAnniversaryCache = true;
    return resolved;
  }
  String get coupleSignature => _coupleSignature;
  ThemeAtmosphere get themeAtmosphere => _themeAtmosphere;
  GalleryThemeId get galleryTheme => _galleryTheme;
  GalleryThemePack get activeThemePack => GalleryThemePack.of(_galleryTheme);
  bool get ambientTintEnabled => _ambientTintEnabled;
  bool get hasSeenIntro => _hasSeenIntro;
  bool get motionSoundEnabled => _motionSoundEnabled;
  bool get spaceSaverEnabled => _spaceSaverEnabled;
  String? get dismissedCapsuleDate => _dismissedCapsuleDate;
  String? get recentlyAddedAlbumId => _recentlyAddedAlbumId;

  /// 计算从纪念日起至今的相伴天数（含当天，至少 1 天）；若未设置或格式无效则返回 null。
  int? get togetherDays {
    return civilDayCount(_anniversaryDate, DateTime.now());
  }

  static int? civilDayCount(String date, DateTime now) {
    final parsed = _parseDate(date);
    if (parsed == null) return null;
    final today = DateTime.utc(now.year, now.month, now.day);
    final diff = today.difference(parsed).inDays;
    if (diff < 0) return null;
    return diff + 1;
  }

  /// 计算距离下一个百天或周年纪念日的友好摘要。
  String? get nextMilestoneSummary => nextMilestoneSummaryOn(DateTime.now());

  String? nextMilestoneSummaryOn(DateTime now) {
    final days = civilDayCount(_anniversaryDate, now);
    final start = _parseDate(_anniversaryDate);
    if (days == null || start == null) return null;
    final today = DateTime.utc(now.year, now.month, now.day);

    final nextHundred = ((days ~/ 100) + 1) * 100;
    final hundredLeft = nextHundred - days;

    int nextYearNum = today.year - start.year;
    if (nextYearNum < 1) nextYearNum = 1;
    DateTime anniversary(int year) {
      final lastDay = DateTime.utc(year, start.month + 1, 0).day;
      return DateTime.utc(year, start.month, start.day.clamp(1, lastDay));
    }

    DateTime nextAnniv = anniversary(start.year + nextYearNum);
    if (!nextAnniv.isAfter(today)) {
      nextYearNum += 1;
      nextAnniv = anniversary(start.year + nextYearNum);
    }
    final annivLeft = nextAnniv.difference(today).inDays;

    if (annivLeft <= hundredLeft) {
      return '距 $nextYearNum 周年还有 $annivLeft 天';
    }
    return '距 $nextHundred 天还有 $hundredLeft 天';
  }

  static DateTime? _parseDate(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(RegExp(r'[./-]'));
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || y < 1 || y > 9999 || m == null || d == null) return null;
    if (m < 1 || m > 12 || d < 1 || d > 31) return null;
    final dt = DateTime.utc(y, m, d);
    if (dt.year != y || dt.month != m || dt.day != d) return null;
    return dt;
  }

  /// 校验并格式化纪念日日期为 `YYYY.MM.DD`；非法日期（如 `2023.02.29`）返回 `null`。
  static String? normalizeAnniversaryDate(String raw) {
    final parsed = _parseDate(raw);
    if (parsed == null) return null;
    final y = parsed.year.toString().padLeft(4, '0');
    final m = parsed.month.toString().padLeft(2, '0');
    final d = parsed.day.toString().padLeft(2, '0');
    return '$y.$m.$d';
  }

  ResolvedAnniversary? _resolveSingleAnniversary(
    AnniversaryItem item,
    DateTime today,
    DateTime todayUtc,
  ) {
    final originUtc = _parseDate(item.date);
    if (originUtc == null) return null;

    final elapsedDiff = todayUtc.difference(originUtc).inDays;
    final int? elapsedDays = elapsedDiff >= 0 ? elapsedDiff + 1 : null;

    DateTime nextOccurrence;
    int daysUntil;
    int? anniversaryNumber;

    if (item.repeatYearly) {
      if (originUtc.isAfter(todayUtc)) {
        // 未来年份的每年循环纪念日以起始日为下界，严禁时空倒流提前 1 年触发
        nextOccurrence = DateTime(
          originUtc.year,
          originUtc.month,
          originUtc.day,
        );
        daysUntil = originUtc.difference(todayUtc).inDays;
        anniversaryNumber = null;
      } else {
        DateTime occurrenceForYear(int year) {
          final lastDay = DateTime.utc(year, originUtc.month + 1, 0).day;
          return DateTime(year, originUtc.month, originUtc.day.clamp(1, lastDay));
        }

        var candidate = occurrenceForYear(today.year);
        var candidateUtc = DateTime.utc(
          candidate.year,
          candidate.month,
          candidate.day,
        );
        if (candidateUtc.isBefore(todayUtc)) {
          candidate = occurrenceForYear(today.year + 1);
          candidateUtc = DateTime.utc(
            candidate.year,
            candidate.month,
            candidate.day,
          );
        }
        nextOccurrence = candidate;
        daysUntil = candidateUtc.difference(todayUtc).inDays;
        anniversaryNumber = nextOccurrence.year > originUtc.year
            ? (nextOccurrence.year - originUtc.year)
            : null;
      }
    } else {
      nextOccurrence = DateTime(
        originUtc.year,
        originUtc.month,
        originUtc.day,
      );
      daysUntil = originUtc.difference(todayUtc).inDays;
      anniversaryNumber = null;
    }

    return ResolvedAnniversary(
      item: item,
      nextOccurrence: nextOccurrence,
      daysUntil: daysUntil,
      anniversaryNumber: anniversaryNumber,
      elapsedDays: elapsedDays,
    );
  }

  static int _compareResolvedAnniversary(
    ResolvedAnniversary a,
    int aIndex,
    ResolvedAnniversary b,
    int bIndex,
  ) {
    final aUpcoming = a.daysUntil >= 0;
    final bUpcoming = b.daysUntil >= 0;
    if (aUpcoming != bUpcoming) {
      return aUpcoming ? -1 : 1;
    }
    final daysCmp = aUpcoming
        ? a.daysUntil.compareTo(b.daysUntil)
        : b.daysUntil.compareTo(a.daysUntil);
    if (daysCmp != 0) return daysCmp;
    if (a.item.isPrimary != b.item.isPrimary) {
      return a.item.isPrimary ? -1 : 1;
    }
    return aIndex.compareTo(bIndex);
  }

  /// 按「离 `now` 最近」规则计算并排序全部纪念日：
  /// 1. 未到期（`daysUntil >= 0`）永远排在已过期（`daysUntil < 0`）之前；
  /// 2. 未到期按 `daysUntil` 升序（`0` = 今天最优先），同天并列优先 `isPrimary`，再保序；
  /// 3. 已过期按 `daysUntil` 降序（刚过 1 天排在刚过 30 天前面），同天并列优先 `isPrimary`，再保序。
  List<ResolvedAnniversary> resolveAnniversariesOn(DateTime now) {
    if (_anniversaries.isEmpty) return const <ResolvedAnniversary>[];
    final today = DateTime(now.year, now.month, now.day);
    final todayUtc = DateTime.utc(today.year, today.month, today.day);

    final scored = <({ResolvedAnniversary resolved, int originalIndex})>[];
    for (var i = 0; i < _anniversaries.length; i++) {
      final resolved = _resolveSingleAnniversary(
        _anniversaries[i],
        today,
        todayUtc,
      );
      if (resolved != null) {
        scored.add((resolved: resolved, originalIndex: i));
      }
    }

    scored.sort(
      (a, b) => _compareResolvedAnniversary(
        a.resolved,
        a.originalIndex,
        b.resolved,
        b.originalIndex,
      ),
    );

    return List<ResolvedAnniversary>.unmodifiable(
      scored.map((e) => e.resolved),
    );
  }

  /// O(K) 单遍扫描返回相对于 `now` 最近的一条纪念日；若无纪念日则返回 `null`。
  ResolvedAnniversary? resolveNearestAnniversaryOn(DateTime now) {
    if (_anniversaries.isEmpty) return null;
    final today = DateTime(now.year, now.month, now.day);
    final todayUtc = DateTime.utc(today.year, today.month, today.day);

    ResolvedAnniversary? best;
    var bestIndex = -1;
    for (var i = 0; i < _anniversaries.length; i++) {
      final resolved = _resolveSingleAnniversary(
        _anniversaries[i],
        today,
        todayUtc,
      );
      if (resolved == null) continue;
      if (best == null ||
          _compareResolvedAnniversary(resolved, i, best, bestIndex) < 0) {
        best = resolved;
        bestIndex = i;
      }
    }
    return best;
  }

  List<String> get categories => List<String>.unmodifiable(_categories);

  List<AlbumModel> get albums {
    final cached = _sortedAlbumsCache;
    if (cached != null) return cached;
    final sorted = List<AlbumModel>.from(_albums);
    sorted.sort((a, b) {
      if (a.isPinned != b.isPinned) {
        return a.isPinned ? -1 : 1;
      }
      return b.createdAtMs.compareTo(a.createdAtMs);
    });
    return _sortedAlbumsCache = List<AlbumModel>.unmodifiable(sorted);
  }

  bool isRecentlyAddedPhoto(String photoId) =>
      _recentlyAddedPhotoIds.contains(photoId);

  void clearRecentlyAddedMarkers() {
    _recentlyAddedPhotoIds.clear();
    _recentlyAddedAlbumId = null;
  }

  Future<void> load({AlbumModel? initialSeedAlbum}) {
    final existing = _loadFuture;
    if (existing != null) return existing;
    final future = _read(initialSeedAlbum);
    _loadFuture = future;
    return future.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        if (identical(_loadFuture, future)) _loadFuture = null;
        _loadFailed = true;
        Error.throwWithStackTrace(error, stack);
      },
    );
  }

  /// 离线整库备份恢复后从磁盘重新加载完整图库状态，并清理图像与取色缓存。
  Future<void> reloadFromDisk() async {
    final reloadEpoch = ++_reloadEpoch;
    _debounce?.cancel();
    _debounce = null;
    final inFlightWrite = _writeFuture;
    if (inFlightWrite != null) {
      try {
        await inFlightWrite;
      } catch (_) {
        // Ignore stale write failure before replacing state from restored disk.
      }
    }
    if (reloadEpoch != _reloadEpoch) return;
    _albums.clear();
    _categories
      ..clear()
      ..addAll(defaultCategories);
    _pendingFileDeletions.clear();
    _pendingInteractionCleanups.clear();
    _deletedLocalPhotoPaths.clear();
    _interactionCleanupIds.clear();
    _interactionCleanupPaths.clear();
    _recentlyAddedPhotoIds.clear();
    _recentlyAddedAlbumId = null;
    _coupleLabel = '我 & 你';
    _anniversaryDate = '';
    _anniversaries.clear();
    _coupleSignature = '把并肩看过的光影，都收进私人画册';
    _themeAtmosphere = ThemeAtmosphere.adaptive;
    _galleryTheme = GalleryThemeId.warmPaper;
    _lastLightGalleryTheme = GalleryThemeId.warmPaper;
    _ambientTintEnabled = true;
    _hasSeenIntro = false;
    _motionSoundEnabled = false;
    _spaceSaverEnabled = false;
    _dismissedCapsuleDate = null;
    _priorityAlbumId = null;
    _version = 0;
    _persistedVersion = 0;
    _loaded = false;
    _loadFailed = false;
    _loadFuture = null;
    _invalidateQueryCaches();
    PhotoImageProviders.clearProviderCache();
    PhotoPaletteExtractor.clearCache();
    await load();
  }

  Future<void> _read(AlbumModel? initialSeedAlbum) async {
    String? raw;
    try {
      raw = await _channel.invokeMethod<String>('read', <String, dynamic>{
        'fileName': _storageFileName,
      });
    } on MissingPluginException {
      // Preserve the demo fallback when the platform channel is unavailable.
    }

    var cleanedLegacyDemo = false;
    if (raw != null) {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid library state');
      }
      final rawAlbums = decoded['albums'];
      final rawCats = decoded['categories'];
      final pending = decoded['pendingFileDeletions'];
      final pendingInteractions = decoded['pendingInteractionCleanups'];
      if (rawAlbums is! List ||
          (pending != null &&
              (pending is! List ||
                  pending.any((p) => p is! String || p.isEmpty))) ||
          (pendingInteractions != null &&
              (pendingInteractions is! List ||
                  pendingInteractions.any(
                    (item) =>
                        item is! Map ||
                        item['id'] is! String ||
                        (item['id'] as String).isEmpty ||
                        item['path'] is! String ||
                        item['isLocal'] is! bool,
                  ))) ||
          (rawCats != null &&
              (rawCats is! List || rawCats.any((value) => value is! String))) ||
          (decoded['coupleLabel'] != null &&
              decoded['coupleLabel'] is! String) ||
          (decoded['hasSeenIntro'] != null &&
              decoded['hasSeenIntro'] is! bool)) {
        throw const FormatException('Invalid library fields');
      }
      final parsedAlbums = rawAlbums.map((value) {
        if (value is! Map<String, dynamic>) {
          throw const FormatException('Invalid album');
        }
        return AlbumModel.fromJson(value);
      }).toList();
      final cleanedAlbums = <AlbumModel>[];
      for (final album in parsedAlbums) {
        final keptPhotos = album.photos
            .where((photo) => !photo.assetPath.startsWith('assets/photos/'))
            .toList(growable: false);
        final removedDemo = keptPhotos.length != album.photos.length;
        if (removedDemo) {
          cleanedLegacyDemo = true;
        }
        if (album.albumId == 'seaside_20260919' && keptPhotos.isEmpty) {
          cleanedLegacyDemo = true;
          continue;
        }
        if (removedDemo) {
          final hasCover = keptPhotos.any(
            (photo) => photo.id == album.coverPhotoId,
          );
          cleanedAlbums.add(
            album.copyWith(
              photos: keptPhotos,
              coverPhotoId: hasCover
                  ? album.coverPhotoId
                  : (keptPhotos.isNotEmpty ? keptPhotos.first.id : ''),
            ),
          );
        } else {
          cleanedAlbums.add(album);
        }
      }
      final parsedCategories = rawCats == null
          ? List<String>.from(defaultCategories)
          : LinkedHashSet<String>.from(
              (rawCats as List)
                  .cast<String>()
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty && s != '全部'),
            ).toList();
      final savedCouple = decoded['coupleLabel'] as String?;
      _categories
        ..clear()
        ..addAll(parsedCategories);
      _albums
        ..clear()
        ..addAll(cleanedAlbums);
      if (pending is List) {
        for (final path in pending.cast<String>()) {
          _pendingFileDeletions[path] = 0;
        }
      }
      if (pendingInteractions is List) {
        for (final item in pendingInteractions) {
          _pendingInteractionCleanups[item['id'] as String] = (
            path: item['path'] as String,
            isLocal: item['isLocal'] as bool,
            version: 0,
          );
        }
      }
      if (savedCouple != null && savedCouple.trim().isNotEmpty) {
        final trimmed = savedCouple.trim();
        if (cleanedLegacyDemo &&
            _albums.isEmpty &&
            trimmed == '小满 & 阿泽') {
          _coupleLabel = '我 & 你';
        } else {
          _coupleLabel = trimmed;
        }
      }
      final savedAnniversary = decoded['anniversaryDate'];
      final trimmedLegacyAnniversary =
          savedAnniversary is String ? savedAnniversary.trim() : '';
      final rawAnniversaries = decoded['anniversaries'];
      _anniversaries.clear();
      if (rawAnniversaries is List) {
        final seenIds = <String>{};
        var hasPrimary = false;
        for (final entry in rawAnniversaries) {
          final parsed = AnniversaryItem.tryFromJson(
            entry,
            normalizeDate: normalizeAnniversaryDate,
          );
          if (parsed == null || !seenIds.add(parsed.id)) continue;
          final effectivePrimary = parsed.isPrimary && !hasPrimary;
          if (effectivePrimary) hasPrimary = true;
          _anniversaries.add(
            effectivePrimary == parsed.isPrimary
                ? parsed
                : parsed.copyWith(isPrimary: false),
          );
        }
        final primaryIdx = _anniversaries.indexWhere((e) => e.isPrimary);
        _anniversaryDate =
            primaryIdx >= 0 ? _anniversaries[primaryIdx].date : '';
      } else {
        final normalizedLegacy = normalizeAnniversaryDate(
          trimmedLegacyAnniversary,
        );
        if (normalizedLegacy != null) {
          _anniversaryDate = normalizedLegacy;
          _anniversaries.add(
            AnniversaryItem(
              id: 'primary_together',
              title: '在一起',
              date: normalizedLegacy,
              repeatYearly: true,
              isPrimary: true,
            ),
          );
        } else {
          // 清理老版本非法脏串，避免阻塞后续主纪念日逻辑
          _anniversaryDate = '';
        }
      }
      final savedSignature = decoded['coupleSignature'];
      if (savedSignature is String && savedSignature.trim().isNotEmpty) {
        _coupleSignature = savedSignature.trim();
      }
      final savedAtmosphere = decoded['themeAtmosphere'];
      if (savedAtmosphere is String) {
        _themeAtmosphere = ThemeAtmosphere.fromStorage(savedAtmosphere);
      }
      final savedGalleryTheme = decoded['galleryTheme'];
      if (savedGalleryTheme is String) {
        _galleryTheme = GalleryThemeId.fromStorage(savedGalleryTheme);
        if (!_galleryTheme.isDark) {
          _lastLightGalleryTheme = _galleryTheme;
        }
      } else if (_themeAtmosphere == ThemeAtmosphere.velvetDark) {
        _galleryTheme = GalleryThemeId.eveningCinema;
      }
      final savedAmbientTint = decoded['ambientTintEnabled'];
      if (savedAmbientTint is bool) {
        _ambientTintEnabled = savedAmbientTint;
      }
      final savedMotionSound = decoded['motionSoundEnabled'];
      if (savedMotionSound is bool) {
        _motionSoundEnabled = savedMotionSound;
      }
      final savedSpaceSaver = decoded['spaceSaverEnabled'];
      if (savedSpaceSaver is bool) {
        _spaceSaverEnabled = savedSpaceSaver;
      }
      final savedDismissedCapsuleDate = decoded['dismissedCapsuleDate'];
      if (savedDismissedCapsuleDate is String &&
          savedDismissedCapsuleDate.trim().isNotEmpty) {
        _dismissedCapsuleDate = savedDismissedCapsuleDate.trim();
      }
      _hasSeenIntro = _hasSeenIntro || decoded['hasSeenIntro'] == true;
    } else if (_albums.isEmpty && initialSeedAlbum != null) {
      _coupleLabel = initialSeedAlbum.coupleLabel.trim().isNotEmpty
          ? initialSeedAlbum.coupleLabel
          : _coupleLabel;
      _albums.add(
        initialSeedAlbum.copyWith(
          category: '旅行',
          isPinned: true,
          createdAtMs: initialSeedAlbum.createdAtMs > 0
              ? initialSeedAlbum.createdAtMs
              : 1790000000000,
        ),
      );
    }
    _invalidateQueryCaches();
    _loaded = true;
    _loadFailed = false;
    if (cleanedLegacyDemo) {
      _scheduleWrite();
    }
    if (!_disposed) {
      notifyListeners();
      unawaited(_hydratePalettes());
      if (_pendingFileDeletions.isNotEmpty ||
          _pendingInteractionCleanups.isNotEmpty) {
        unawaited(
          Future<void>(() async {
            try {
              await retryPendingDeletion();
            } catch (_) {
              // Keep the persisted journal for a later retry.
            }
          }),
        );
      }
    }
  }

  /// 将当前浏览相册排入取色队列最高优先级。
  void prioritizeAlbumPalette(String albumId) {
    _priorityAlbumId = albumId;
    if (_loaded && !_disposed) {
      unawaited(_hydratePalettes());
    }
  }

  Future<void> _hydratePalettes() async {
    if (_disposed) return;
    if (_hydratingPalettes) {
      _pendingHydration = true;
      return;
    }
    _hydratingPalettes = true;
    try {
      do {
        _pendingHydration = false;
        await _runPaletteHydrationPass();
      } while (_pendingHydration && !_disposed);
    } finally {
      _hydratingPalettes = false;
    }
  }

  List<({String albumId, PhotoItem photo})> _collectPaletteTargets() {
    final seen = <String>{};
    final result = <({String albumId, PhotoItem photo})>[];

    void addTarget(AlbumModel album, PhotoItem photo) {
      if (photo.isLightTone != null) return;
      final key = '${album.albumId}::${photo.id}::${photo.assetPath}';
      if (seen.add(key)) {
        result.add((albumId: album.albumId, photo: photo));
      }
    }

    final priorityId = _priorityAlbumId;
    if (priorityId != null) {
      final priorityAlbum = albumById(priorityId);
      if (priorityAlbum != null) {
        final cover = priorityAlbum.coverPhotoOrNull;
        if (cover != null) addTarget(priorityAlbum, cover);
        for (final photo in priorityAlbum.photos) {
          addTarget(priorityAlbum, photo);
        }
      }
    }

    for (final album in _albums) {
      final cover = album.coverPhotoOrNull;
      if (cover != null) addTarget(album, cover);
    }

    for (final album in _albums) {
      for (final photo in album.photos) {
        addTarget(album, photo);
      }
    }

    return result;
  }

  Future<void> _runPaletteHydrationPass() async {
    const int batchSize = 6;
    final reloadEpoch = _reloadEpoch;
    final targets = _collectPaletteTargets();
    var pendingBatch = 0;
    for (final target in targets) {
      if (_disposed || reloadEpoch != _reloadEpoch) return;
      final photo = target.photo;
      final extracted = await _extractPalette(photo.assetPath);
      if (_disposed || reloadEpoch != _reloadEpoch) return;
      if (extracted.isFallback) continue;
      final ai = _albums.indexWhere((album) => album.albumId == target.albumId);
      if (ai < 0) continue;
      final album = _albums[ai];
      final pi = album.photos.indexWhere(
        (item) => item.id == photo.id && item.assetPath == photo.assetPath,
      );
      if (pi < 0) continue;
      final current = album.photos[pi];
      if (current.isLightTone != null) continue;
      final photos = List<PhotoItem>.from(album.photos);
      photos[pi] = current.copyWith(
        primaryAuraHex: extracted.primaryHex,
        secondaryAuraHex: extracted.secondaryHex,
        highlightAuraHex: extracted.highlightHex,
        isLightTone: extracted.isLight,
      );
      _albums[ai] = album.copyWith(photos: photos);
      _invalidateQueryCaches();
      pendingBatch++;
      if (pendingBatch >= batchSize) {
        pendingBatch = 0;
        if (!_disposed) {
          notifyListeners();
          _scheduleWrite();
        }
      }
    }
    if (pendingBatch > 0 && !_disposed) {
      notifyListeners();
      _scheduleWrite();
    }
  }

  AlbumModel? albumById(String albumId) {
    final cache = _albumByIdCache ??= <String, AlbumModel>{
      for (final album in _albums) album.albumId: album,
    };
    return cache[albumId];
  }

  bool containsPhotoPath(String path) {
    final cache = _photoPathCache ??= _buildPhotoPathCache();
    return cache.contains(path);
  }

  bool containsMediaPath(String path) {
    final cache = _mediaPathCache ??= _buildMediaPathCache();
    return cache.contains(path);
  }

  /// 判断指定路径是否已进入待删除或已清理集合（供「继续上次导入」跳过僵尸路径）。
  bool isPhotoPathDeletedOrPending(String path) {
    return _pendingFileDeletions.containsKey(path) ||
        _deletedLocalPhotoPaths.contains(path) ||
        _interactionCleanupPaths.contains(path);
  }

  Set<String> _buildPhotoPathCache() {
    final paths = <String>{};
    for (final album in _albums) {
      for (final photo in album.photos) {
        paths.add(photo.assetPath);
      }
    }
    return paths;
  }

  Set<String> _buildMediaPathCache() {
    final paths = <String>{};
    for (final album in _albums) {
      final bgmPath = album.bgmPath;
      if (bgmPath != null && bgmPath.isNotEmpty) {
        paths.add(bgmPath);
      }
      for (final photo in album.photos) {
        paths.add(photo.assetPath);
        final motionPath = photo.motionVideoPath;
        if (motionPath != null && motionPath.isNotEmpty) {
          paths.add(motionPath);
        }
      }
    }
    return paths;
  }

  bool _canAttachPhoto(PhotoItem photo) {
    if (_interactionCleanupIds.contains(photo.id) ||
        _interactionCleanupPaths.contains(photo.assetPath)) {
      return false;
    }
    if (photo.isLocalFile &&
        (_pendingFileDeletions.containsKey(photo.assetPath) ||
            _deletedLocalPhotoPaths.contains(photo.assetPath))) {
      return false;
    }
    final motionPath = photo.motionVideoPath;
    if (motionPath != null &&
        motionPath.isNotEmpty &&
        photo.hasLocalMotionVideo &&
        (_pendingFileDeletions.containsKey(motionPath) ||
            _deletedLocalPhotoPaths.contains(motionPath))) {
      return false;
    }
    return true;
  }

  List<AlbumModel> albumsForCategory(String? category) {
    if (category == null || category == '全部') {
      return albums;
    }
    return _categoryAlbumsCache.putIfAbsent(
      category,
      () => List<AlbumModel>.unmodifiable(
        albums.where((a) => a.category == category),
      ),
    );
  }

  List<LibraryPhotoEntry> allPhotoEntries() =>
      List<LibraryPhotoEntry>.of(orderedPhotoEntries);

  List<LibraryPhotoEntry> get orderedPhotoEntries =>
      _orderedPhotoEntries ??= _buildOrderedPhotoEntries();

  List<LibraryPhotoEntry> allMotionPhotoEntries() =>
      _motionPhotoEntriesCache ??= List<LibraryPhotoEntry>.unmodifiable(
        orderedPhotoEntries.where((entry) => entry.photo.isMotion),
      );

  int get motionPhotoCount => allMotionPhotoEntries().length;

  List<PhotoItem> photosInAlbumFiltered(
    String albumId, {
    required bool onlyMotion,
  }) {
    final album = albumById(albumId);
    if (album == null) return const <PhotoItem>[];
    if (!onlyMotion) return album.photos;
    return List<PhotoItem>.unmodifiable(
      album.photos.where((photo) => photo.isMotion),
    );
  }

  /// 将 `yyyy.MM.dd` 与 `HH:mm` 合成毫秒级本地拍摄时间戳；日期无效时返回 null。
  static int? composeTakenAtMs(String dateLabel, String timeLabel) {
    final date = _parseDate(dateLabel);
    if (date == null) return null;
    var hour = 0;
    var minute = 0;
    final parts = timeLabel.trim().split(':');
    if (parts.length == 2) {
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (h != null && h >= 0 && h <= 23 && m != null && m >= 0 && m <= 59) {
        hour = h;
        minute = m;
      }
    }
    return DateTime(date.year, date.month, date.day, hour, minute)
        .millisecondsSinceEpoch;
  }

  int _sortTimestampFor(PhotoItem photo) {
    if (photo.effectiveTakenAtMs > 0) return photo.effectiveTakenAtMs;
    return composeTakenAtMs(photo.dateLabel, photo.timeLabel) ?? 0;
  }

  List<LibraryPhotoEntry> _buildOrderedPhotoEntries() {
    final list = <LibraryPhotoEntry>[];
    for (final album in albums) {
      for (final photo in album.photos) {
        list.add(LibraryPhotoEntry(album: album, photo: photo));
      }
    }
    list.sort((a, b) {
      final tsCmp = _sortTimestampFor(b.photo).compareTo(_sortTimestampFor(a.photo));
      if (tsCmp != 0) return tsCmp;
      final dateCmp = b.photo.dateLabel.compareTo(a.photo.dateLabel);
      if (dateCmp != 0) return dateCmp;
      return b.photo.timeLabel.compareTo(a.photo.timeLabel);
    });
    return List<LibraryPhotoEntry>.unmodifiable(list);
  }

  List<({String dateLabel, List<LibraryPhotoEntry> entries})>
  groupedAllPhotosByDate() {
    final entries = allPhotoEntries();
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

  static const Set<String> _trustedTakenTimeSources = <String>{
    'exif',
    'media_store',
    'manual',
  };
  static const Set<int> _fixedMilestoneDays = <int>{100, 200, 520, 1000, 1314};

  static bool _isLeapYear(int year) =>
      (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0);

  static ({int year, int month, int day})? _resolveTrustedPhotoDate(
    PhotoItem photo,
  ) {
    final source = photo.takenTimeSource?.trim();
    if (source == null || !_trustedTakenTimeSources.contains(source)) {
      return null;
    }
    final parsed = _parseDate(photo.dateLabel);
    if (parsed != null) {
      return (year: parsed.year, month: parsed.month, day: parsed.day);
    }
    final takenAtMs = photo.takenAtMs;
    if (takenAtMs != null && takenAtMs > 0) {
      final local = DateTime.fromMillisecondsSinceEpoch(takenAtMs);
      return (year: local.year, month: local.month, day: local.day);
    }
    return null;
  }

  /// 聚合当日「往年今日 + 相爱里程碑」时光胶囊（严格过滤未知拍摄时间，支持平年 2/28 承接 2/29 与精确日历周年）。
  MemoriesCapsulePayload? resolveTodayCapsule({
    DateTime? now,
    int Function(PhotoItem photo)? heartCountFor,
    int Function(PhotoItem photo)? whisperCountFor,
  }) {
    final today = now ?? DateTime.now();
    final dateKey = _formatDate(today);
    final canUseCache = heartCountFor == null && whisperCountFor == null;
    if (canUseCache && _hasCapsuleCache && _capsuleCacheDateKey == dateKey) {
      return _capsuleCache;
    }

    final payload = _computeTodayCapsule(
      today: today,
      dateKey: dateKey,
      heartCountFor: heartCountFor,
      whisperCountFor: whisperCountFor,
    );
    if (canUseCache) {
      _capsuleCacheDateKey = dateKey;
      _capsuleCache = payload;
      _hasCapsuleCache = true;
    }
    return payload;
  }

  MemoriesCapsulePayload? _computeTodayCapsule({
    required DateTime today,
    required String dateKey,
    int Function(PhotoItem photo)? heartCountFor,
    int Function(PhotoItem photo)? whisperCountFor,
  }) {
    final entries = orderedPhotoEntries;
    final isCommonFeb28 =
        !_isLeapYear(today.year) && today.month == 2 && today.day == 28;

    final matchedWithYear = <({int year, LibraryPhotoEntry entry})>[];
    final yearsSet = <int>{};
    var isLeapDayFallback = false;

    for (final entry in entries) {
      final date = _resolveTrustedPhotoDate(entry.photo);
      if (date == null || date.year >= today.year) continue;
      final isExactMatch = date.month == today.month && date.day == today.day;
      final isLeapFallbackMatch =
          isCommonFeb28 && date.month == 2 && date.day == 29;
      if (!isExactMatch && !isLeapFallbackMatch) continue;
      if (isLeapFallbackMatch) {
        isLeapDayFallback = true;
      }
      yearsSet.add(date.year);
      matchedWithYear.add((year: date.year, entry: entry));
    }

    matchedWithYear.sort((a, b) {
      final yearCmp = b.year.compareTo(a.year);
      if (yearCmp != 0) return yearCmp;
      return _sortTimestampFor(b.entry.photo)
          .compareTo(_sortTimestampFor(a.entry.photo));
    });
    final onThisDayEntries = List<LibraryPhotoEntry>.unmodifiable(
      matchedWithYear.map((item) => item.entry),
    );
    final yearsSpanned = List<int>.unmodifiable(
      yearsSet.toList()..sort((a, b) => b.compareTo(a)),
    );

    int? milestoneDays;
    int? anniversaryYears;
    final start = _parseDate(_anniversaryDate);
    if (start != null) {
      final days = civilDayCount(_anniversaryDate, today);
      if (days != null &&
          (_fixedMilestoneDays.contains(days) ||
              (days >= 2000 && days % 1000 == 0))) {
        milestoneDays = days;
      }
      if (today.year > start.year) {
        final anniversaryDay =
            (!_isLeapYear(today.year) && start.month == 2 && start.day == 29)
            ? 28
            : start.day;
        if (today.month == start.month && today.day == anniversaryDay) {
          anniversaryYears = today.year - start.year;
        }
      }
    }

    final hasOnThisDay = onThisDayEntries.isNotEmpty;
    final hasMilestone = milestoneDays != null || anniversaryYears != null;
    if (!hasOnThisDay && !hasMilestone) return null;

    String buildMilestoneBadge() {
      if (anniversaryYears != null && milestoneDays != null) {
        return '相爱 $anniversaryYears 周年 · 相伴 $milestoneDays 天';
      }
      if (anniversaryYears != null) {
        return '相爱 $anniversaryYears 周年';
      }
      return '相伴 $milestoneDays 天';
    }

    String buildMilestoneTitle() {
      if (anniversaryYears != null) {
        return '相爱 $anniversaryYears 周年纪念';
      }
      return '相伴 $milestoneDays 天纪念';
    }

    String buildOnThisDaySummary() {
      final count = onThisDayEntries.length;
      final base = yearsSpanned.length > 1
          ? '跨越 ${yearsSpanned.length} 年 · $count 帧回忆'
          : '${today.year - yearsSpanned.first} 年前的今天 · $count 帧回忆';
      return isLeapDayFallback ? '$base · 2.29 · 闰年记忆' : base;
    }

    if (hasOnThisDay && hasMilestone) {
      final milestoneBadge = buildMilestoneBadge();
      return MemoriesCapsulePayload(
        kind: MemoriesCapsuleKind.combined,
        badgeLabel: '$milestoneBadge · 往年今日',
        title: buildMilestoneTitle(),
        subtitle: buildOnThisDaySummary(),
        entries: onThisDayEntries,
        yearsSpanned: yearsSpanned,
        isLeapDayFallback: isLeapDayFallback,
        milestoneDays: milestoneDays,
        anniversaryYears: anniversaryYears,
        dateKey: dateKey,
      );
    }

    if (hasOnThisDay) {
      final title = isLeapDayFallback
          ? '2.29 · 闰年记忆'
          : (yearsSpanned.length > 1
                ? '跨越 ${yearsSpanned.length} 年的今天'
                : '${today.year - yearsSpanned.first} 年前的今天');
      return MemoriesCapsulePayload(
        kind: MemoriesCapsuleKind.onThisDay,
        badgeLabel: '往年今日',
        title: title,
        subtitle: buildOnThisDaySummary(),
        entries: onThisDayEntries,
        yearsSpanned: yearsSpanned,
        isLeapDayFallback: isLeapDayFallback,
        milestoneDays: null,
        anniversaryYears: null,
        dateKey: dateKey,
      );
    }

    int scoreHearts(PhotoItem photo) =>
        heartCountFor?.call(photo) ?? photo.initialHearts;

    int scoreWhispers(PhotoItem photo) =>
        whisperCountFor?.call(photo) ?? photo.presetWhispers.length;

    final ranked = List<LibraryPhotoEntry>.of(entries)
      ..sort((a, b) {
        final hasWhisperA = scoreWhispers(a.photo) > 0 ? 1 : 0;
        final hasWhisperB = scoreWhispers(b.photo) > 0 ? 1 : 0;
        if (hasWhisperA != hasWhisperB) {
          return hasWhisperB.compareTo(hasWhisperA);
        }
        final heartsCmp = scoreHearts(b.photo).compareTo(scoreHearts(a.photo));
        if (heartsCmp != 0) return heartsCmp;
        final whispersCmp = scoreWhispers(
          b.photo,
        ).compareTo(scoreWhispers(a.photo));
        if (whispersCmp != 0) return whispersCmp;
        return _sortTimestampFor(b.photo).compareTo(_sortTimestampFor(a.photo));
      });
    final selected = List<LibraryPhotoEntry>.unmodifiable(ranked.take(16));
    return MemoriesCapsulePayload(
      kind: MemoriesCapsuleKind.milestone,
      badgeLabel: buildMilestoneBadge(),
      title: buildMilestoneTitle(),
      subtitle: selected.isEmpty
          ? '今天是属于你们的特别纪念日'
          : '为你精选 ${selected.length} 帧高光回忆',
      entries: selected,
      yearsSpanned: const <int>[],
      isLeapDayFallback: false,
      milestoneDays: milestoneDays,
      anniversaryYears: anniversaryYears,
      dateKey: dateKey,
    );
  }

  bool isCapsuleDismissedOn(DateTime now) =>
      _dismissedCapsuleDate == _formatDate(now);

  void dismissCapsuleForDate([DateTime? now]) {
    final key = _formatDate(now ?? DateTime.now());
    if (_dismissedCapsuleDate == key) return;
    _dismissedCapsuleDate = key;
    notifyListeners();
    _scheduleWrite();
  }

  void expandCapsule() {
    if (_dismissedCapsuleDate == null) return;
    _dismissedCapsuleDate = null;
    notifyListeners();
    _scheduleWrite();
  }

  void markIntroSeen() {
    if (_hasSeenIntro) return;
    _hasSeenIntro = true;
    notifyListeners();
    _scheduleWrite();
  }

  void setMotionSoundEnabled(bool enabled) {
    if (_motionSoundEnabled == enabled) return;
    _motionSoundEnabled = enabled;
    notifyListeners();
    _scheduleWrite();
  }

  bool toggleMotionSound() {
    final next = !_motionSoundEnabled;
    setMotionSoundEnabled(next);
    return next;
  }

  void setSpaceSaverEnabled(bool enabled) {
    if (_spaceSaverEnabled == enabled) return;
    _spaceSaverEnabled = enabled;
    notifyListeners();
    _scheduleWrite();
  }

  bool toggleSpaceSaver() {
    final next = !_spaceSaverEnabled;
    setSpaceSaverEnabled(next);
    return next;
  }

  void setThemeAtmosphere(ThemeAtmosphere mode) {
    if (_themeAtmosphere == mode) return;
    _themeAtmosphere = mode;
    if (mode == ThemeAtmosphere.velvetDark) {
      if (!_galleryTheme.isDark) {
        _lastLightGalleryTheme = _galleryTheme;
      }
      _galleryTheme = GalleryThemeId.eveningCinema;
    } else if (mode == ThemeAtmosphere.morningLight && _galleryTheme.isDark) {
      _galleryTheme = _lastLightGalleryTheme;
    }
    notifyListeners();
    _scheduleWrite();
  }

  void setGalleryTheme(GalleryThemeId id) {
    final nextAtmosphere = id.isDark
        ? ThemeAtmosphere.velvetDark
        : ThemeAtmosphere.morningLight;
    if (_galleryTheme == id && _themeAtmosphere == nextAtmosphere) return;
    _galleryTheme = id;
    if (!id.isDark) {
      _lastLightGalleryTheme = id;
    }
    _themeAtmosphere = nextAtmosphere;
    notifyListeners();
    _scheduleWrite();
  }

  void setAmbientTintEnabled(bool enabled) {
    if (_ambientTintEnabled == enabled) return;
    _ambientTintEnabled = enabled;
    notifyListeners();
    _scheduleWrite();
  }

  ThemeAtmosphere cycleThemeAtmosphere() {
    final next = switch (_themeAtmosphere) {
      ThemeAtmosphere.adaptive => ThemeAtmosphere.morningLight,
      ThemeAtmosphere.morningLight => ThemeAtmosphere.velvetDark,
      ThemeAtmosphere.velvetDark => ThemeAtmosphere.adaptive,
    };
    setThemeAtmosphere(next);
    return next;
  }

  void updateCoupleLabel(String label) {
    updateCoupleProfile(coupleLabel: label);
  }

  String _nextAnniversaryId() =>
      'anniv_${DateTime.now().millisecondsSinceEpoch}_${_idSeq++}';

  void updateCoupleProfile({
    String? coupleLabel,
    String? anniversaryDate,
    String? signature,
  }) {
    if (anniversaryDate != null &&
        anniversaryDate.trim().isNotEmpty &&
        _parseDate(anniversaryDate) == null) {
      throw const FormatException('Invalid anniversary date');
    }
    bool changed = false;
    if (coupleLabel != null) {
      final trimmed = coupleLabel.trim();
      if (trimmed.isNotEmpty && trimmed != _coupleLabel) {
        _coupleLabel = trimmed;
        for (var i = 0; i < _albums.length; i++) {
          _albums[i] = _albums[i].copyWith(coupleLabel: _coupleLabel);
        }
        changed = true;
      }
    }
    if (anniversaryDate != null) {
      final trimmed = anniversaryDate.trim();
      if (trimmed.isEmpty) {
        if (_anniversaryDate.isNotEmpty) {
          _anniversaryDate = '';
          changed = true;
        }
        final primaryIdx = _anniversaries.indexWhere((e) => e.isPrimary);
        if (primaryIdx >= 0) {
          final currentPrimary = _anniversaries[primaryIdx];
          if (currentPrimary.title == '在一起') {
            _anniversaries.removeAt(primaryIdx);
          } else {
            _anniversaries[primaryIdx] = currentPrimary.copyWith(
              isPrimary: false,
            );
          }
          changed = true;
        }
      } else {
        final normalized = normalizeAnniversaryDate(trimmed)!;
        if (normalized != _anniversaryDate) {
          _anniversaryDate = normalized;
          changed = true;
        }
        final primaryIdx = _anniversaries.indexWhere((e) => e.isPrimary);
        if (primaryIdx >= 0) {
          if (_anniversaries[primaryIdx].date != normalized) {
            _anniversaries[primaryIdx] = _anniversaries[primaryIdx].copyWith(
              date: normalized,
            );
            changed = true;
          }
        } else {
          final hasDefaultId = _anniversaries.any(
            (e) => e.id == 'primary_together',
          );
          _anniversaries.add(
            AnniversaryItem(
              id: hasDefaultId ? _nextAnniversaryId() : 'primary_together',
              title: '在一起',
              date: normalized,
              repeatYearly: true,
              isPrimary: true,
            ),
          );
          changed = true;
        }
      }
    }
    if (signature != null) {
      final trimmed = signature.trim();
      if (trimmed != _coupleSignature) {
        _coupleSignature = trimmed.isEmpty ? '把并肩看过的光影，都收进私人画册' : trimmed;
        changed = true;
      }
    }
    if (!changed) return;
    notifyListeners();
    _scheduleWrite();
  }

  /// 捕获当前纪念日列表与主日期快照，用于在落盘失败时原子回滚内存状态。
  ({
    List<AnniversaryItem> items,
    String primaryDate,
    int version,
  }) captureAnniversarySnapshot() {
    return (
      items: List<AnniversaryItem>.unmodifiable(_anniversaries),
      primaryDate: _anniversaryDate,
      version: _version,
    );
  }

  /// 写盘失败时恢复纪念日快照，确保不残留未落盘脏条目且不阻塞后续合法持久化。
  void restoreAnniversarySnapshot(
    ({
      List<AnniversaryItem> items,
      String primaryDate,
      int version,
    }) snapshot,
  ) {
    _anniversaries
      ..clear()
      ..addAll(snapshot.items);
    _anniversaryDate = snapshot.primaryDate;
    if (_version == snapshot.version + 1 &&
        _persistedVersion == snapshot.version) {
      _debounce?.cancel();
      _debounce = null;
      _version = snapshot.version;
    }
    notifyListeners();
  }

  /// 新增一条纪念日记录并自动持久化；严格尊重调用方显式传入的 `isPrimary`。
  AnniversaryItem addAnniversary({
    required String title,
    required String date,
    bool repeatYearly = true,
    bool isPrimary = false,
  }) {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) {
      throw ArgumentError.value(title, 'title', 'Anniversary title is empty');
    }
    final normalizedDate = normalizeAnniversaryDate(date);
    if (normalizedDate == null) {
      throw const FormatException('Invalid anniversary date');
    }
    if (isPrimary) {
      for (var i = 0; i < _anniversaries.length; i++) {
        if (_anniversaries[i].isPrimary) {
          _anniversaries[i] = _anniversaries[i].copyWith(isPrimary: false);
        }
      }
      _anniversaryDate = normalizedDate;
    }
    final item = AnniversaryItem(
      id: _nextAnniversaryId(),
      title: cleanTitle,
      date: normalizedDate,
      repeatYearly: repeatYearly,
      isPrimary: isPrimary,
    );
    _anniversaries.add(item);
    notifyListeners();
    _scheduleWrite();
    return item;
  }

  /// 修改已有纪念日并保持唯一主纪念日与 `_anniversaryDate` 双向同步。
  bool updateAnniversary(
    String id, {
    String? title,
    String? date,
    bool? repeatYearly,
    bool? isPrimary,
  }) {
    final idx = _anniversaries.indexWhere((e) => e.id == id);
    if (idx < 0) return false;
    final current = _anniversaries[idx];

    final nextTitle = title == null ? current.title : title.trim();
    if (nextTitle.isEmpty) {
      throw ArgumentError.value(title, 'title', 'Anniversary title is empty');
    }
    String nextDate = current.date;
    if (date != null) {
      final normalized = normalizeAnniversaryDate(date);
      if (normalized == null) {
        throw const FormatException('Invalid anniversary date');
      }
      nextDate = normalized;
    }
    final nextRepeat = repeatYearly ?? current.repeatYearly;
    final nextPrimary = isPrimary ?? current.isPrimary;

    final updated = current.copyWith(
      title: nextTitle,
      date: nextDate,
      repeatYearly: nextRepeat,
      isPrimary: nextPrimary,
    );

    var changed = updated != current;
    if (nextPrimary) {
      for (var i = 0; i < _anniversaries.length; i++) {
        if (i != idx && _anniversaries[i].isPrimary) {
          _anniversaries[i] = _anniversaries[i].copyWith(isPrimary: false);
          changed = true;
        }
      }
      if (_anniversaryDate != nextDate) {
        _anniversaryDate = nextDate;
        changed = true;
      }
    } else if (current.isPrimary) {
      if (_anniversaryDate.isNotEmpty) {
        _anniversaryDate = '';
        changed = true;
      }
    }

    if (!changed) return false;
    _anniversaries[idx] = updated;
    notifyListeners();
    _scheduleWrite();
    return true;
  }

  /// 删除指定纪念日；允许删至 0 条并平滑清空主纪念日日期。
  bool deleteAnniversary(String id) {
    final idx = _anniversaries.indexWhere((e) => e.id == id);
    if (idx < 0) return false;
    final removed = _anniversaries.removeAt(idx);
    if (removed.isPrimary) {
      _anniversaryDate = '';
    }
    notifyListeners();
    _scheduleWrite();
    return true;
  }

  /// 全局搜索匹配的影集。
  List<AlbumModel> searchAlbums(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const <AlbumModel>[];
    return albums
        .where((album) {
          return album.title.toLowerCase().contains(q) ||
              album.subtitle.toLowerCase().contains(q) ||
              album.category.toLowerCase().contains(q) ||
              album.date.toLowerCase().contains(q);
        })
        .toList(growable: false);
  }

  /// 全局搜索匹配的照片瞬间与悄悄话，返回照片条目及命中原因摘要。
  List<({LibraryPhotoEntry entry, String matchHint})> searchPhotos(
    String query, {
    Map<String, List<WhisperNote>>? userWhispersByPhotoId,
    Iterable<WhisperNote> Function(PhotoItem photo)? userWhispersFor,
  }) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) {
      return const <({LibraryPhotoEntry entry, String matchHint})>[];
    }
    final results = <({LibraryPhotoEntry entry, String matchHint})>[];
    for (final entry in orderedPhotoEntries) {
      final p = entry.photo;
      String? hint;
      if (p.caption.toLowerCase().contains(q)) {
        hint = p.caption;
      } else if (p.location.toLowerCase().contains(q)) {
        hint = '地点 · ${p.location}';
      } else if (p.dateLabel.toLowerCase().contains(q)) {
        hint = '日期 · ${p.dateLabel}';
      } else if (p.weatherTag.toLowerCase().contains(q)) {
        hint = '天气 · ${p.weatherTag}';
      } else if (p.isLivePhoto && _matchesLiveSearch(q)) {
        hint = '动态照片 · LIVE';
      } else if (p.isAnimatedImage && _matchesAnimatedImageSearch(q)) {
        hint = '动态照片 · GIF';
      } else {
        final allWhispers = _searchableWhispers(
          p.presetWhispers,
          userWhispersFor?.call(p) ?? userWhispersByPhotoId?[p.id],
        );
        for (final w in allWhispers) {
          if (w.text.toLowerCase().contains(q) ||
              w.author.toLowerCase().contains(q)) {
            hint = '悄悄话 · ${w.author}：${w.text}';
            break;
          }
        }
      }
      if (hint != null) {
        results.add((entry: entry, matchHint: hint));
      }
    }
    return results;
  }

  Iterable<WhisperNote> _searchableWhispers(
    List<WhisperNote> preset,
    Iterable<WhisperNote>? custom,
  ) sync* {
    yield* preset;
    if (custom != null) yield* custom;
  }

  static final RegExp _liveKeywordPattern = RegExp(
    r'(?:^|[^a-z0-9])live(?:photo)?(?:[^a-z0-9]|$)',
  );
  static final RegExp _gifKeywordPattern = RegExp(
    r'(?:^|[^a-z0-9])gif(?:[^a-z0-9]|$)',
  );
  static final RegExp _webpKeywordPattern = RegExp(
    r'(?:^|[^a-z0-9])webp(?:[^a-z0-9]|$)',
  );

  static bool _matchesLiveSearch(String q) =>
      q.contains('实况') || q.contains('动态') || _liveKeywordPattern.hasMatch(q);

  static bool _matchesAnimatedImageSearch(String q) =>
      q.contains('动图') ||
      q.contains('动态') ||
      _gifKeywordPattern.hasMatch(q) ||
      _webpKeywordPattern.hasMatch(q);

  bool addCategory(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == '全部' || _categories.contains(trimmed)) {
      return false;
    }
    _categories.add(trimmed);
    _invalidateDerivedCaches();
    notifyListeners();
    _scheduleWrite();
    return true;
  }

  bool renameCategory(String oldName, String newName) {
    final trimmed = newName.trim();
    if (trimmed.isEmpty ||
        trimmed == '全部' ||
        trimmed == oldName ||
        _categories.contains(trimmed)) {
      return false;
    }
    final idx = _categories.indexOf(oldName);
    if (idx < 0) return false;
    _categories[idx] = trimmed;
    for (var i = 0; i < _albums.length; i++) {
      if (_albums[i].category == oldName) {
        _albums[i] = _albums[i].copyWith(category: trimmed);
      }
    }
    _invalidateDerivedCaches();
    _lastRenamedCategory = (oldName: oldName, newName: trimmed);
    try {
      notifyListeners();
    } finally {
      _lastRenamedCategory = null;
    }
    _scheduleWrite();
    return true;
  }

  void deleteCategory(String name) {
    if (!_categories.contains(name)) return;
    _categories.remove(name);
    for (var i = 0; i < _albums.length; i++) {
      if (_albums[i].category == name) {
        _albums[i] = _albums[i].copyWith(category: '');
      }
    }
    _invalidateDerivedCaches();
    notifyListeners();
    _scheduleWrite();
  }

  void reorderCategories(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _categories.length) return;
    var targetIndex = newIndex;
    if (targetIndex > oldIndex) {
      targetIndex -= 1;
    }
    if (targetIndex < 0 || targetIndex >= _categories.length) return;
    if (oldIndex == targetIndex) return;
    final moved = _categories.removeAt(oldIndex);
    _categories.insert(targetIndex, moved);
    _invalidateDerivedCaches();
    notifyListeners();
    _scheduleWrite();
  }

  AlbumModel createAlbum({
    required String title,
    String subtitle = '',
    String? date,
    String category = '',
    List<PhotoItem> initialPhotos = const <PhotoItem>[],
    bool isPinned = false,
    String? bgmPath,
    String? bgmTitle,
  }) {
    final cleanTitle = title.trim().isEmpty ? '新的回忆相册' : title.trim();
    final rawCat = category.trim();
    final cleanCat = (rawCat.isEmpty || rawCat == '全部') ? '' : rawCat;
    if (cleanCat.isNotEmpty && !_categories.contains(cleanCat)) {
      _categories.add(cleanCat);
    }
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final cleanDate = (date == null || date.trim().isEmpty)
        ? _formatDate(now)
        : date.trim();
    final cleanBgmPath = bgmPath?.trim();
    final cleanBgmTitle = bgmTitle?.trim();
    final hasBgm = cleanBgmPath != null && cleanBgmPath.isNotEmpty;
    final id = 'album_${nowMs}_${_idSeq++}';
    final photos = List<PhotoItem>.unmodifiable(
      initialPhotos.where(_canAttachPhoto),
    );
    final coverId = photos.isNotEmpty ? photos.first.id : '';
    final album = AlbumModel(
      albumId: id,
      title: cleanTitle,
      date: cleanDate,
      subtitle: subtitle.trim().isEmpty ? '记录这一天的光线与温度' : subtitle.trim(),
      coupleLabel: _coupleLabel,
      coverPhotoId: coverId,
      closingLine: '这一次拍了 ${photos.length} 张，下一次去哪呢',
      photos: photos,
      category: cleanCat,
      createdAtMs: nowMs,
      isPinned: isPinned,
      bgmPath: hasBgm ? cleanBgmPath : null,
      bgmTitle: hasBgm && cleanBgmTitle != null && cleanBgmTitle.isNotEmpty
          ? cleanBgmTitle
          : null,
    );
    _albums.add(album);
    _recentlyAddedAlbumId = id;
    for (final p in photos) {
      _recentlyAddedPhotoIds.add(p.id);
    }
    notifyListeners();
    _scheduleWrite();
    unawaited(_hydratePalettes());
    return album;
  }

  void updateAlbum({
    required String albumId,
    String? title,
    String? subtitle,
    String? date,
    String? category,
    String? coverPhotoId,
    bool? isPinned,
    String? bgmPath,
    String? bgmTitle,
    bool clearBgm = false,
  }) {
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final String? trimmedCat = category?.trim();
    final String? nextCat = trimmedCat == null
        ? null
        : ((trimmedCat.isEmpty || trimmedCat == '全部') ? '' : trimmedCat);
    final current = _albums[idx];
    if (nextCat != null &&
        nextCat.isNotEmpty &&
        nextCat != current.category &&
        !_categories.contains(nextCat)) {
      _categories.add(nextCat);
    }
    final oldBgmPath = current.bgmPath;
    final shouldClearBgm =
        clearBgm || (bgmPath != null && bgmPath.trim().isEmpty);
    final nextBgmPath = shouldClearBgm ? null : bgmPath?.trim();
    final isReplacingBgmPath =
        nextBgmPath != null && nextBgmPath != oldBgmPath;
    final cleanBgmTitle = shouldClearBgm
        ? null
        : (bgmTitle != null && bgmTitle.trim().isNotEmpty
              ? bgmTitle.trim()
              : null);
    final nextBgmTitle = shouldClearBgm
        ? null
        : (cleanBgmTitle ?? (isReplacingBgmPath ? '自定义配乐' : null));
    _albums[idx] = current.copyWith(
      title: title?.trim().isNotEmpty == true ? title!.trim() : null,
      subtitle: subtitle?.trim(),
      date: date?.trim().isNotEmpty == true ? date!.trim() : null,
      category: nextCat,
      coverPhotoId: coverPhotoId,
      isPinned: isPinned,
      bgmPath: nextBgmPath,
      bgmTitle: nextBgmTitle,
      clearBgm: shouldClearBgm,
    );
    final replacedLocalBgm = oldBgmPath != null &&
        oldBgmPath.isNotEmpty &&
        !oldBgmPath.startsWith('assets/') &&
        oldBgmPath != _albums[idx].bgmPath;
    notifyListeners();
    _scheduleWrite();
    if (replacedLocalBgm) {
      _pendingFileDeletions[oldBgmPath] = _version;
      unawaited(_cleanupPendingFilesAfterCommit());
    }
  }

  Future<void> _cleanupPendingFilesAfterCommit() async {
    final reloadEpoch = _reloadEpoch;
    try {
      await flushChanges();
      if (reloadEpoch != _reloadEpoch) return;
      await _cleanupFiles();
    } catch (_) {
      // Keep pendingFileDeletions persisted for next startup or retryPendingDeletion.
    }
  }

  Future<void> deleteAlbum(
    String albumId, {
    bool deleteLocalFiles = true,
  }) async {
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final removed = _albums.removeAt(idx);
    _scheduleWrite();
    if (deleteLocalFiles &&
        removed.hasCustomBgm &&
        !removed.bgmPath!.startsWith('assets/')) {
      _pendingFileDeletions[removed.bgmPath!] = _version;
    }
    for (final photo in removed.photos) {
      _pendingInteractionCleanups[photo.id] = (
        path: photo.assetPath,
        isLocal: photo.isLocalFile,
        version: _version,
      );
      if (deleteLocalFiles) {
        if (photo.isLocalFile) {
          _pendingFileDeletions[photo.pathIfLocal] = _version;
        }
        if (photo.hasLocalMotionVideo) {
          _pendingFileDeletions[photo.motionVideoPath!] = _version;
        }
      }
    }
    notifyListeners();
    await _finishDeletion();
  }

  /// 仅撤回尚未持久化成功的内存新建草稿相册，绝不清理本地导入文件。
  void discardDraftAlbum(String albumId) {
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final removed = _albums.removeAt(idx);
    if (_recentlyAddedAlbumId == albumId) {
      _recentlyAddedAlbumId = null;
    }
    for (final p in removed.photos) {
      _recentlyAddedPhotoIds.remove(p.id);
    }
    notifyListeners();
  }

  Future<List<PhotoItem>> addPhotosToAlbum(
    String albumId,
    List<ImportedPhotoRecord> records,
  ) async {
    if (records.isEmpty || albumById(albumId) == null) {
      return const <PhotoItem>[];
    }
    final items = <PhotoItem>[];
    final batchPaths = <String>{};
    final baseTs = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < records.length; i++) {
      final r = records[i];
      if (!batchPaths.add(r.path) ||
          (r.operationId != null && containsPhotoPath(r.path))) {
        continue;
      }
      items.add(
        PhotoItem(
          id: r.stablePhotoId ?? 'u_${baseTs}_$i',
          assetPath: r.path,
          timeLabel: r.timeLabel,
          dateLabel: r.dateLabel,
          caption: '此刻的光影碎片',
          aspectHint: r.aspectHint,
          location: '此刻所在',
          weatherTag: '日常记录',
          exifTag: '${r.width}×${r.height} · Digital',
          initialHearts: 1,
          createdAtMs: r.createdAtMs,
          takenAtMs: r.takenAtMs,
          takenTimeSource: r.takenTimeSource ?? 'unknown',
          exifSummary: r.exifSummary,
          mediaType: r.mediaType,
          motionVideoPath: r.motionVideoPath,
          motionDurationMs: r.motionDurationMs,
          hasMotionAudio: r.hasMotionAudio,
        ),
      );
    }
    final attachable = items.where(_canAttachPhoto).toList(growable: false);
    addPhotoItemsToAlbum(albumId, attachable);
    return attachable;
  }

  void addPhotoItemsToAlbum(String albumId, List<PhotoItem> items) {
    final attachable = items.where(_canAttachPhoto).toList(growable: false);
    if (attachable.isEmpty) return;
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final album = _albums[idx];
    final updatedPhotos = <PhotoItem>[...album.photos, ...attachable];
    final coverId = album.coverPhotoId.isNotEmpty
        ? album.coverPhotoId
        : updatedPhotos.first.id;
    for (final p in attachable) {
      _recentlyAddedPhotoIds.add(p.id);
    }
    _albums[idx] = album.copyWith(
      photos: updatedPhotos,
      coverPhotoId: coverId,
      closingLine: '那天一共 ${updatedPhotos.length} 张，下一次去哪呢',
    );
    notifyListeners();
    _scheduleWrite();
    unawaited(_hydratePalettes());
  }

  void setAlbumCover({required String albumId, required String photoId}) {
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    if (!_albums[idx].photos.any((p) => p.id == photoId)) return;
    _albums[idx] = _albums[idx].copyWith(coverPhotoId: photoId);
    notifyListeners();
    _scheduleWrite();
  }

  void updatePhotoMeta({
    required String albumId,
    required String photoId,
    String? caption,
    String? location,
    String? dateLabel,
    String? timeLabel,
    int? takenAtMs,
    String? takenTimeSource,
  }) {
    final ai = _albums.indexWhere((a) => a.albumId == albumId);
    if (ai < 0) return;
    final album = _albums[ai];
    final photos = List<PhotoItem>.from(album.photos);
    final pi = photos.indexWhere((p) => p.id == photoId);
    if (pi < 0) return;
    final current = photos[pi];
    final nextDate = dateLabel?.trim();
    final nextTime = timeLabel?.trim();
    final dateChanged = nextDate != null && nextDate.isNotEmpty;
    final timeChanged = nextTime != null && nextTime.isNotEmpty;
    final resolvedDate = dateChanged ? nextDate : current.dateLabel;
    final resolvedTime = timeChanged ? nextTime : current.timeLabel;
    final int? nextTakenAtMs = takenAtMs ??
        ((dateChanged || timeChanged)
            ? composeTakenAtMs(resolvedDate, resolvedTime)
            : null);
    final String? nextSource = takenTimeSource ??
        ((dateChanged || timeChanged) ? 'manual' : null);
    photos[pi] = current.copyWith(
      caption: caption?.trim(),
      location: location?.trim(),
      dateLabel: nextDate,
      timeLabel: nextTime,
      takenAtMs: nextTakenAtMs,
      takenTimeSource: nextSource,
    );
    _albums[ai] = album.copyWith(photos: photos);
    notifyListeners();
    _scheduleWrite();
  }

  /// 批量更新多张照片的地点与/或拍摄日期（留空字段不覆盖原值；修改日期时保留各自时刻并记为 manual）。
  int batchUpdatePhotosMeta({
    required Map<String, List<String>> albumPhotoIds,
    String? location,
    String? dateLabel,
  }) {
    final cleanLocation = location?.trim();
    final cleanDate = dateLabel?.trim();
    final hasLocation = cleanLocation != null && cleanLocation.isNotEmpty;
    final hasDate = cleanDate != null && cleanDate.isNotEmpty;
    if ((!hasLocation && !hasDate) || albumPhotoIds.isEmpty) {
      return 0;
    }
    var updatedCount = 0;
    for (final entry in albumPhotoIds.entries) {
      if (entry.value.isEmpty) continue;
      final ai = _albums.indexWhere((a) => a.albumId == entry.key);
      if (ai < 0) continue;
      final album = _albums[ai];
      final idSet = entry.value.toSet();
      final photos = List<PhotoItem>.from(album.photos);
      var albumChanged = false;
      for (var i = 0; i < photos.length; i++) {
        final photo = photos[i];
        if (!idSet.contains(photo.id)) continue;
        final nextTakenAt = hasDate
            ? (composeTakenAtMs(cleanDate, photo.timeLabel) ?? photo.takenAtMs)
            : null;
        photos[i] = photo.copyWith(
          location: hasLocation ? cleanLocation : null,
          dateLabel: hasDate ? cleanDate : null,
          takenAtMs: nextTakenAt,
          takenTimeSource: hasDate ? 'manual' : null,
        );
        albumChanged = true;
        updatedCount++;
      }
      if (albumChanged) {
        _albums[ai] = album.copyWith(photos: photos);
      }
    }
    if (updatedCount > 0) {
      notifyListeners();
      _scheduleWrite();
    }
    return updatedCount;
  }

  void movePhotos({
    required String fromAlbumId,
    required String toAlbumId,
    required List<String> photoIds,
  }) {
    if (fromAlbumId == toAlbumId || photoIds.isEmpty) return;
    final fromIdx = _albums.indexWhere((a) => a.albumId == fromAlbumId);
    final toIdx = _albums.indexWhere((a) => a.albumId == toAlbumId);
    if (fromIdx < 0 || toIdx < 0) return;

    final idSet = photoIds.toSet();
    final fromAlbum = _albums[fromIdx];
    final toAlbum = _albums[toIdx];

    final moved = fromAlbum.photos
        .where((p) => idSet.contains(p.id))
        .toList(growable: false);
    if (moved.isEmpty) return;

    final remaining = fromAlbum.photos
        .where((p) => !idSet.contains(p.id))
        .toList(growable: false);
    final nextFromCover = remaining.any((p) => p.id == fromAlbum.coverPhotoId)
        ? fromAlbum.coverPhotoId
        : (remaining.isNotEmpty ? remaining.first.id : '');

    final existingTargetIds = toAlbum.photos.map((p) => p.id).toSet();
    final mergedTarget = <PhotoItem>[
      ...toAlbum.photos,
      ...moved.where((p) => !existingTargetIds.contains(p.id)),
    ];
    final nextToCover = toAlbum.coverPhotoId.isNotEmpty
        ? toAlbum.coverPhotoId
        : (mergedTarget.isNotEmpty ? mergedTarget.first.id : '');

    _albums[fromIdx] = fromAlbum.copyWith(
      photos: remaining,
      coverPhotoId: nextFromCover,
      closingLine: '那天一共 ${remaining.length} 张，下一次去哪呢',
    );
    _albums[toIdx] = toAlbum.copyWith(
      photos: mergedTarget,
      coverPhotoId: nextToCover,
      closingLine: '那天一共 ${mergedTarget.length} 张，下一次去哪呢',
    );
    notifyListeners();
    _scheduleWrite();
  }

  Future<void> deletePhotos({
    required String albumId,
    required List<String> photoIds,
    bool deleteLocalFiles = true,
  }) async {
    if (photoIds.isEmpty) return;
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final existingIds = _albums[idx].photos.map((p) => p.id).toSet();
    final selected = photoIds.where(existingIds.contains).toList();
    if (selected.isEmpty) return;
    await _deletePhotoBatch({albumId: selected}, deleteLocalFiles);
  }

  Future<void> deletePhotoBatch(Map<String, List<String>> groups) =>
      _deletePhotoBatch(groups, true);

  Future<void> _deletePhotoBatch(
    Map<String, List<String>> groups,
    bool deleteLocalFiles,
  ) async {
    final updates = <int, AlbumModel>{};
    final paths = <String>{};
    final removedPhotos = <PhotoItem>[];
    for (final group in groups.entries) {
      if (group.value.isEmpty) continue;
      final index = _albums.indexWhere((a) => a.albumId == group.key);
      if (index < 0) throw ArgumentError('Unknown album');
      final album = _albums[index];
      final ids = group.value.toSet();
      if (!album.photos.map((p) => p.id).toSet().containsAll(ids)) {
        throw ArgumentError('Unknown photo');
      }
      final removed = album.photos
          .where((p) => ids.contains(p.id))
          .toList(growable: false);
      removedPhotos.addAll(removed);
      final remaining = album.photos.where((p) => !ids.contains(p.id)).toList();
      if (deleteLocalFiles) {
        for (final photo in removed) {
          if (photo.isLocalFile) {
            paths.add(photo.pathIfLocal);
          }
          if (photo.hasLocalMotionVideo) {
            paths.add(photo.motionVideoPath!);
          }
        }
      }
      updates[index] = album.copyWith(
        photos: remaining,
        coverPhotoId: remaining.any((p) => p.id == album.coverPhotoId)
            ? album.coverPhotoId
            : (remaining.isEmpty ? '' : remaining.first.id),
        closingLine: '那天一共 ${remaining.length} 张，下一次去哪呢',
      );
    }
    if (updates.isEmpty) return;
    for (final update in updates.entries) {
      _albums[update.key] = update.value;
    }
    _scheduleWrite();
    for (final photo in removedPhotos) {
      _pendingInteractionCleanups[photo.id] = (
        path: photo.assetPath,
        isLocal: photo.isLocalFile,
        version: _version,
      );
    }
    for (final path in paths) {
      _pendingFileDeletions[path] = _version;
    }
    notifyListeners();
    await _finishDeletion();
  }

  /// Retries an optimistic removal and any deferred file cleanup.
  Future<void> retryPendingDeletion() => _finishDeletion();

  Future<void> _finishDeletion() async {
    final deletionVersion = _version;
    try {
      await flushChanges();
      await _flushCommittedInteractionCleanups();
      await _cleanupFiles();
    } catch (error) {
      throw AlbumDeletionException(
        committed: _persistedVersion >= deletionVersion,
        cause: error,
      );
    }
  }

  Future<void> _flushCommittedInteractionCleanups() async {
    final reloadEpoch = _reloadEpoch;
    final existing = _interactionCleanupFuture;
    if (existing != null) {
      await existing;
      if (reloadEpoch != _reloadEpoch) return;
      return _flushCommittedInteractionCleanups();
    }
    final future = _runInteractionCleanup();
    _interactionCleanupFuture = future;
    try {
      await future;
    } finally {
      if (identical(_interactionCleanupFuture, future)) {
        _interactionCleanupFuture = null;
      }
    }
  }

  Future<void> _runInteractionCleanup() async {
    final reloadEpoch = _reloadEpoch;
    final durable = _durableInteractionCleanup;
    final legacy = onPhotosDeletedCommitted;
    if (durable == null && legacy == null) return;
    if (_persistedVersion < _version) {
      await flushChanges();
      if (reloadEpoch != _reloadEpoch) return;
    }
    if (_pendingInteractionCleanups.isEmpty) return;
    final committedIds = <String>[];
    for (final entry in _pendingInteractionCleanups.entries) {
      if (entry.value.version <= _persistedVersion) {
        committedIds.add(entry.key);
      }
    }
    if (committedIds.isEmpty) return;

    final activePhotoIds = <String>{};
    final activeLocalPaths = <String>{};
    for (final album in _albums) {
      for (final photo in album.photos) {
        activePhotoIds.add(photo.id);
        if (photo.isLocalFile) {
          activeLocalPaths.add(photo.assetPath);
        }
      }
    }

    final orphanIds = <String>{};
    for (final id in committedIds) {
      final meta = _pendingInteractionCleanups[id];
      if (meta == null) continue;
      if (activePhotoIds.contains(id)) continue;
      if (meta.isLocal && activeLocalPaths.contains(meta.path)) continue;
      orphanIds.add(id);
    }
    if (orphanIds.isNotEmpty) {
      final entries = {
        for (final id in orphanIds) id: _pendingInteractionCleanups[id]!,
      };
      _interactionCleanupIds.addAll(orphanIds);
      _interactionCleanupPaths.addAll(
        entries.values
            .where((entry) => entry.isLocal)
            .map((entry) => entry.path),
      );
      try {
        if (durable != null) {
          await durable(orphanIds);
          if (reloadEpoch != _reloadEpoch) return;
        } else {
          legacy!(orphanIds);
          if (reloadEpoch != _reloadEpoch) return;
        }
        for (final entry in entries.entries) {
          if (_pendingInteractionCleanups[entry.key] == entry.value) {
            _pendingInteractionCleanups.remove(entry.key);
          }
        }
        _scheduleWrite();
        await flushChanges();
        if (reloadEpoch != _reloadEpoch) return;
      } finally {
        if (reloadEpoch == _reloadEpoch) {
          _interactionCleanupIds.removeAll(orphanIds);
          _interactionCleanupPaths.removeAll(
            entries.values.map((entry) => entry.path),
          );
        }
      }
    }
  }

  Future<void> _cleanupFiles() async {
    final reloadEpoch = _reloadEpoch;
    final existing = _cleanupFuture;
    if (existing != null) {
      await existing;
      if (reloadEpoch != _reloadEpoch) return;
      return _cleanupFiles();
    }
    final future = _runCleanup();
    _cleanupFuture = future;
    try {
      await future;
    } finally {
      if (identical(_cleanupFuture, future)) _cleanupFuture = null;
    }
  }

  Future<void> _runCleanup() async {
    final reloadEpoch = _reloadEpoch;
    var changed = false;
    var hasFailures = false;
    for (final entry in Map<String, int>.from(_pendingFileDeletions).entries) {
      if (reloadEpoch != _reloadEpoch) return;
      if (entry.value > _persistedVersion) continue;
      if (!containsMediaPath(entry.key)) {
        final deleted = await MediaImportService.instance.deleteLocalFile(
          entry.key,
        );
        if (reloadEpoch != _reloadEpoch) return;
        if (!deleted) {
          hasFailures = true;
          continue;
        }
        _deletedLocalPhotoPaths.add(entry.key);
      }
      if (_pendingFileDeletions[entry.key] == entry.value) {
        _pendingFileDeletions.remove(entry.key);
        changed = true;
      }
    }
    if (reloadEpoch != _reloadEpoch) return;
    if (changed) {
      _scheduleWrite();
      await flushChanges();
      if (reloadEpoch != _reloadEpoch) return;
    }
    if (hasFailures) throw StateError('Unable to delete some local photos');
  }

  String _formatDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y.$m.$d';
  }

  void _scheduleWrite() {
    _version++;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      _debounce = null;
      unawaited(_persist().catchError((Object _) {}));
    });
  }

  /// Waits for the state snapshot without waiting for unrelated file cleanup.
  Future<void> flushChanges() async {
    _debounce?.cancel();
    _debounce = null;
    await _persist(flushVersion: _version);
  }

  Future<void> flush() async {
    await flushChanges();
    await _flushCommittedInteractionCleanups();
    await _cleanupFiles();
  }

  Future<void> _persist({int? flushVersion}) async {
    final reloadEpoch = _reloadEpoch;
    if (_version == _persistedVersion) return;
    if (_loadFailed) throw StateError('Library must be loaded before saving');
    await load();
    while (_persistedVersion < _version) {
      if (reloadEpoch != _reloadEpoch) return;
      if (_debounce != null &&
          (flushVersion == null || _persistedVersion >= flushVersion)) {
        return;
      }
      final current = _writeFuture ??= _writeSnapshot();
      final succeeded = await current;
      if (identical(_writeFuture, current)) _writeFuture = null;
      if (reloadEpoch != _reloadEpoch) return;
      if (!succeeded) throw StateError('Unable to persist library');
    }
  }

  static Future<String> _encodePayloadInIsolate(
    Map<String, dynamic> payload,
  ) => Isolate.run(() => jsonEncode(payload));

  Future<bool> _writeSnapshot() async {
    final version = _version;
    final reloadEpoch = _reloadEpoch;
    var photoCount = 0;
    for (final album in _albums) {
      photoCount += album.photos.length;
    }
    final payload = <String, dynamic>{
      'schemaVersion': currentSchemaVersion,
      'categories': List<String>.of(_categories),
      'coupleLabel': _coupleLabel,
      'anniversaryDate': _anniversaryDate,
      'anniversaries': _anniversaries.map((e) => e.toJson()).toList(),
      'coupleSignature': _coupleSignature,
      'themeAtmosphere': _themeAtmosphere.storageValue,
      'galleryTheme': _galleryTheme.storageValue,
      'ambientTintEnabled': _ambientTintEnabled,
      'hasSeenIntro': _hasSeenIntro,
      'motionSoundEnabled': _motionSoundEnabled,
      'spaceSaverEnabled': _spaceSaverEnabled,
      'dismissedCapsuleDate': ?_dismissedCapsuleDate,
      'pendingFileDeletions': _pendingFileDeletions.keys.toList(),
      'pendingInteractionCleanups': _pendingInteractionCleanups.entries
          .map(
            (entry) => <String, dynamic>{
              'id': entry.key,
              'path': entry.value.path,
              'isLocal': entry.value.isLocal,
            },
          )
          .toList(),
      'albums': _albums.map((a) => a.toJson()).toList(),
    };
    final String encoded;
    if (!kIsWeb && photoCount >= isolateEncodePhotoThreshold) {
      String? isolateResult;
      try {
        isolateResult = await _encodePayloadInIsolate(payload);
      } catch (_) {
        isolateResult = null;
      }
      if (reloadEpoch != _reloadEpoch) return false;
      if (_version != version) return true;
      encoded = isolateResult ?? jsonEncode(payload);
    } else {
      encoded = jsonEncode(payload);
    }
    try {
      final result = await _channel.invokeMethod<bool>(
        'write',
        <String, dynamic>{
          'fileName': _storageFileName,
          'content': encoded,
        },
      );
      if (result != true || reloadEpoch != _reloadEpoch) return false;
      _persistedVersion = version;
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  void notifyListeners() {
    _invalidateQueryCaches();
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(flush().catchError((Object _) {}));
    super.dispose();
  }
}

extension on PhotoItem {
  String get pathIfLocal => assetPath;
}
