import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../theme/app_theme.dart';
import 'media_import_service.dart';
import 'photo_palette_extractor.dart';

/// 全库照片时间流条目，附带所属相册引用以便看图页与操作面板复用。
class LibraryPhotoEntry {
  const LibraryPhotoEntry({required this.album, required this.photo});

  final AlbumModel album;
  final PhotoItem photo;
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
  }) : _extractPalette =
           extractPalette ?? PhotoPaletteExtractor.extractFromPath;

  final Future<ExtractedPhotoPalette> Function(String) _extractPalette;
  final Map<String, int> _pendingFileDeletions = <String, int>{};
  final Set<String> _deletedLocalPhotoPaths = <String>{};
  Future<void>? _cleanupFuture;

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
  final List<AlbumModel> _albums = <AlbumModel>[];
  List<LibraryPhotoEntry>? _orderedPhotoEntries;
  List<AlbumModel>? _sortedAlbumsCache;
  final Map<String, List<AlbumModel>> _categoryAlbumsCache =
      <String, List<AlbumModel>>{};
  final Set<String> _recentlyAddedPhotoIds = <String>{};
  String? _recentlyAddedAlbumId;

  void _invalidateQueryCaches() {
    _orderedPhotoEntries = null;
    _sortedAlbumsCache = null;
    _categoryAlbumsCache.clear();
  }

  String _coupleLabel = '我 & 你';
  String _anniversaryDate = '';
  String _coupleSignature = '把并肩看过的光影，都收进私人画册';
  ThemeAtmosphere _themeAtmosphere = ThemeAtmosphere.adaptive;
  bool _hasSeenIntro = false;
  bool _loaded = false;
  bool _loadFailed = false;
  bool _disposed = false;

  Future<void>? _loadFuture;
  Future<bool>? _writeFuture;
  Timer? _debounce;
  int _version = 0;
  int _persistedVersion = 0;

  bool get isLoaded => _loaded;
  String get coupleLabel => _coupleLabel;
  String get anniversaryDate => _anniversaryDate;
  String get coupleSignature => _coupleSignature;
  ThemeAtmosphere get themeAtmosphere => _themeAtmosphere;
  bool get hasSeenIntro => _hasSeenIntro;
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
      if (rawAlbums is! List ||
          (pending != null &&
              (pending is! List ||
                  pending.any((p) => p is! String || p.isEmpty))) ||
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
      final parsedCategories = rawCats == null || rawCats.isEmpty
          ? List<String>.from(defaultCategories)
          : (rawCats as List)
                .cast<String>()
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList();
      if (parsedCategories.isEmpty) {
        throw const FormatException('Invalid categories');
      }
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
      if (savedAnniversary is String) {
        _anniversaryDate = savedAnniversary.trim();
      }
      final savedSignature = decoded['coupleSignature'];
      if (savedSignature is String && savedSignature.trim().isNotEmpty) {
        _coupleSignature = savedSignature.trim();
      }
      final savedAtmosphere = decoded['themeAtmosphere'];
      if (savedAtmosphere is String) {
        _themeAtmosphere = ThemeAtmosphere.fromStorage(savedAtmosphere);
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
      if (_pendingFileDeletions.isNotEmpty) {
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

  Future<void> _hydratePalettes() async {
    final targets = <({String albumId, PhotoItem photo})>[
      for (final album in _albums)
        for (final photo in album.photos)
          if (photo.isLightTone == null) (albumId: album.albumId, photo: photo),
    ];
    var changed = false;
    for (final target in targets) {
      final photo = target.photo;
      final extracted = await _extractPalette(photo.assetPath);
      if (_disposed) return;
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
      changed = true;
    }
    if (changed && !_disposed) {
      notifyListeners();
      _scheduleWrite();
    }
  }

  AlbumModel? albumById(String albumId) {
    for (final album in _albums) {
      if (album.albumId == albumId) return album;
    }
    return null;
  }

  bool containsPhotoPath(String path) => _albums.any(
    (album) => album.photos.any((photo) => photo.assetPath == path),
  );

  bool _canAttachPhoto(PhotoItem photo) =>
      !photo.isLocalFile ||
      (!_pendingFileDeletions.containsKey(photo.assetPath) &&
          !_deletedLocalPhotoPaths.contains(photo.assetPath));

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

  List<LibraryPhotoEntry> _buildOrderedPhotoEntries() {
    final list = <LibraryPhotoEntry>[];
    for (final album in albums) {
      for (final photo in album.photos) {
        list.add(LibraryPhotoEntry(album: album, photo: photo));
      }
    }
    list.sort((a, b) {
      final dateCmp = b.photo.dateLabel.compareTo(a.photo.dateLabel);
      if (dateCmp != 0) return dateCmp;
      final tsCmp = b.photo.createdAtMs.compareTo(a.photo.createdAtMs);
      if (tsCmp != 0) return tsCmp;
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

  void markIntroSeen() {
    if (_hasSeenIntro) return;
    _hasSeenIntro = true;
    notifyListeners();
    _scheduleWrite();
  }

  void setThemeAtmosphere(ThemeAtmosphere mode) {
    if (_themeAtmosphere == mode) return;
    _themeAtmosphere = mode;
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
      if (trimmed != _anniversaryDate) {
        _anniversaryDate = trimmed;
        changed = true;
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

  bool addCategory(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == '全部' || _categories.contains(trimmed)) {
      return false;
    }
    _categories.add(trimmed);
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
    notifyListeners();
    _scheduleWrite();
    return true;
  }

  void deleteCategory(String name) {
    if (_categories.length <= 1 || !_categories.contains(name)) return;
    _categories.remove(name);
    final fallback = _categories.first;
    for (var i = 0; i < _albums.length; i++) {
      if (_albums[i].category == name) {
        _albums[i] = _albums[i].copyWith(category: fallback);
      }
    }
    notifyListeners();
    _scheduleWrite();
  }

  AlbumModel createAlbum({
    required String title,
    String subtitle = '',
    String? date,
    String category = '日常',
    List<PhotoItem> initialPhotos = const <PhotoItem>[],
    bool isPinned = false,
  }) {
    final cleanTitle = title.trim().isEmpty ? '新的回忆相册' : title.trim();
    final cleanCat = category.trim().isEmpty ? '日常' : category.trim();
    if (!_categories.contains(cleanCat) && cleanCat != '全部') {
      _categories.add(cleanCat);
    }
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final cleanDate = (date == null || date.trim().isEmpty)
        ? _formatDate(now)
        : date.trim();
    final id = 'album_$nowMs';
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
  }) {
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final cleanCat = category?.trim();
    if (cleanCat != null &&
        cleanCat.isNotEmpty &&
        cleanCat != '全部' &&
        !_categories.contains(cleanCat)) {
      _categories.add(cleanCat);
    }
    _albums[idx] = _albums[idx].copyWith(
      title: title?.trim().isNotEmpty == true ? title!.trim() : null,
      subtitle: subtitle?.trim(),
      date: date?.trim().isNotEmpty == true ? date!.trim() : null,
      category: cleanCat?.isNotEmpty == true ? cleanCat : null,
      coverPhotoId: coverPhotoId,
      isPinned: isPinned,
    );
    notifyListeners();
    _scheduleWrite();
  }

  Future<void> deleteAlbum(
    String albumId, {
    bool deleteLocalFiles = true,
  }) async {
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final removed = _albums.removeAt(idx);
    _scheduleWrite();
    if (deleteLocalFiles) {
      for (final photo in removed.photos) {
        if (photo.isLocalFile) {
          _pendingFileDeletions[photo.pathIfLocal] = _version;
        }
      }
    }
    notifyListeners();
    await _finishDeletion();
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
  }) {
    final ai = _albums.indexWhere((a) => a.albumId == albumId);
    if (ai < 0) return;
    final album = _albums[ai];
    final photos = List<PhotoItem>.from(album.photos);
    final pi = photos.indexWhere((p) => p.id == photoId);
    if (pi < 0) return;
    photos[pi] = photos[pi].copyWith(
      caption: caption?.trim(),
      location: location?.trim(),
      dateLabel: dateLabel?.trim(),
      timeLabel: timeLabel?.trim(),
    );
    _albums[ai] = album.copyWith(photos: photos);
    notifyListeners();
    _scheduleWrite();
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
    for (final group in groups.entries) {
      if (group.value.isEmpty) continue;
      final index = _albums.indexWhere((a) => a.albumId == group.key);
      if (index < 0) throw ArgumentError('Unknown album');
      final album = _albums[index];
      final ids = group.value.toSet();
      if (!album.photos.map((p) => p.id).toSet().containsAll(ids)) {
        throw ArgumentError('Unknown photo');
      }
      final remaining = album.photos.where((p) => !ids.contains(p.id)).toList();
      if (deleteLocalFiles) {
        paths.addAll(
          album.photos
              .where((p) => ids.contains(p.id) && p.isLocalFile)
              .map((p) => p.pathIfLocal),
        );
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
      await flush();
    } catch (error) {
      throw AlbumDeletionException(
        committed: _persistedVersion >= deletionVersion,
        cause: error,
      );
    }
  }

  Future<void> _cleanupFiles() async {
    final existing = _cleanupFuture;
    if (existing != null) {
      await existing;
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
    var changed = false;
    var hasFailures = false;
    for (final entry in Map<String, int>.from(_pendingFileDeletions).entries) {
      if (entry.value > _persistedVersion) continue;
      if (!containsPhotoPath(entry.key)) {
        if (!await MediaImportService.instance.deleteLocalFile(entry.key)) {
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
    if (changed) {
      _scheduleWrite();
      await flushChanges();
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
    await _cleanupFiles();
  }

  Future<void> _persist({int? flushVersion}) async {
    if (_version == _persistedVersion) return;
    if (_loadFailed) throw StateError('Library must be loaded before saving');
    await load();
    while (_persistedVersion < _version) {
      if (_debounce != null &&
          (flushVersion == null || _persistedVersion >= flushVersion)) {
        return;
      }
      final current = _writeFuture ??= _writeSnapshot();
      final succeeded = await current;
      if (identical(_writeFuture, current)) _writeFuture = null;
      if (!succeeded) throw StateError('Unable to persist library');
    }
  }

  Future<bool> _writeSnapshot() async {
    final version = _version;
    final payload = <String, dynamic>{
      'categories': _categories,
      'coupleLabel': _coupleLabel,
      'anniversaryDate': _anniversaryDate,
      'coupleSignature': _coupleSignature,
      'themeAtmosphere': _themeAtmosphere.storageValue,
      'hasSeenIntro': _hasSeenIntro,
      'pendingFileDeletions': _pendingFileDeletions.keys.toList(),
      'albums': _albums.map((a) => a.toJson()).toList(),
    };
    try {
      final result = await _channel.invokeMethod<bool>(
        'write',
        <String, dynamic>{
          'fileName': _storageFileName,
          'content': jsonEncode(payload),
        },
      );
      if (result != true) return false;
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
