import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import 'album_repository.dart';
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
  final Set<String> _recentlyAddedPhotoIds = <String>{};
  String? _recentlyAddedAlbumId;

  String _coupleLabel = '小满 & 阿泽';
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
  bool get hasSeenIntro => _hasSeenIntro;
  String? get recentlyAddedAlbumId => _recentlyAddedAlbumId;

  List<String> get categories => List<String>.unmodifiable(_categories);

  List<AlbumModel> get albums {
    final sorted = List<AlbumModel>.from(_albums);
    sorted.sort((a, b) {
      if (a.isPinned != b.isPinned) {
        return a.isPinned ? -1 : 1;
      }
      return b.createdAtMs.compareTo(a.createdAtMs);
    });
    return List<AlbumModel>.unmodifiable(sorted);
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

    if (raw != null) {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid library state');
      }
      final rawAlbums = decoded['albums'];
      final rawCats = decoded['categories'];
      if (rawAlbums is! List ||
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
        ..addAll(parsedAlbums);
      if (savedCouple != null && savedCouple.trim().isNotEmpty) {
        _coupleLabel = savedCouple.trim();
      }
      _hasSeenIntro = _hasSeenIntro || decoded['hasSeenIntro'] == true;
    } else if (_albums.isEmpty) {
      final seed =
          initialSeedAlbum ?? await const AlbumRepository().loadSeasideAlbum();
      _coupleLabel = seed.coupleLabel.trim().isNotEmpty
          ? seed.coupleLabel
          : _coupleLabel;
      _albums.add(
        seed.copyWith(
          category: '旅行',
          isPinned: true,
          createdAtMs: seed.createdAtMs > 0 ? seed.createdAtMs : 1790000000000,
        ),
      );
    }
    _loaded = true;
    _loadFailed = false;
    if (!_disposed) {
      notifyListeners();
      unawaited(_hydratePalettes());
    }
  }

  Future<void> _hydratePalettes() async {
    final targets = <({String albumId, PhotoItem photo})>[
      for (final album in _albums)
        for (final photo in album.photos)
          if (photo.isLightTone == null)
            (albumId: album.albumId, photo: photo),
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

  bool containsPhotoPath(String path) =>
      _albums.any((album) => album.photos.any((photo) => photo.assetPath == path));

  bool _canAttachPhoto(PhotoItem photo) =>
      !photo.isLocalFile ||
      (!_pendingFileDeletions.containsKey(photo.assetPath) &&
          !_deletedLocalPhotoPaths.contains(photo.assetPath));

  List<AlbumModel> albumsForCategory(String? category) {
    final all = albums;
    if (category == null || category == '全部') {
      return all;
    }
    return all.where((a) => a.category == category).toList(growable: false);
  }

  List<LibraryPhotoEntry> allPhotoEntries() {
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
    return list;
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

  void updateCoupleLabel(String label) {
    final trimmed = label.trim();
    if (trimmed.isEmpty || trimmed == _coupleLabel) return;
    _coupleLabel = trimmed;
    for (var i = 0; i < _albums.length; i++) {
      _albums[i] = _albums[i].copyWith(coupleLabel: _coupleLabel);
    }
    notifyListeners();
    _scheduleWrite();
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
    final idSet = photoIds.toSet();
    final album = _albums[idx];
    final removed = album.photos
        .where((p) => idSet.contains(p.id))
        .toList(growable: false);
    if (removed.isEmpty) return;

    final remaining = album.photos
        .where((p) => !idSet.contains(p.id))
        .toList(growable: false);
    final nextCover = remaining.any((p) => p.id == album.coverPhotoId)
        ? album.coverPhotoId
        : (remaining.isNotEmpty ? remaining.first.id : '');

    _albums[idx] = album.copyWith(
      photos: remaining,
      coverPhotoId: nextCover,
      closingLine: '那天一共 ${remaining.length} 张，下一次去哪呢',
    );
    _scheduleWrite();

    if (deleteLocalFiles) {
      for (final p in removed) {
        if (p.isLocalFile) _pendingFileDeletions[p.pathIfLocal] = _version;
      }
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
    for (final entry in Map<String, int>.from(_pendingFileDeletions).entries) {
      if (entry.value > _persistedVersion) continue;
      final referenced = _albums.any(
        (album) => album.photos.any((photo) => photo.assetPath == entry.key),
      );
      if (referenced) {
        _pendingFileDeletions.remove(entry.key);
        continue;
      }
      if (!await MediaImportService.instance.deleteLocalFile(entry.key)) {
        throw StateError('Unable to delete local photo');
      }
      _deletedLocalPhotoPaths.add(entry.key);
      if (_pendingFileDeletions[entry.key] == entry.value) {
        _pendingFileDeletions.remove(entry.key);
      }
    }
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

  Future<void> flush() async {
    _debounce?.cancel();
    _debounce = null;
    await _persist(flushVersion: _version);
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
      'hasSeenIntro': _hasSeenIntro,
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
  void dispose() {
    _disposed = true;
    unawaited(flush().catchError((Object _) {}));
    super.dispose();
  }
}

extension on PhotoItem {
  String get pathIfLocal => assetPath;
}
