import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/bucket_list_model.dart';
import '../models/rituals_model.dart';
import 'album_library_store.dart';
import 'diagnostic_log_service.dart';

/// 「拾光」仪式感、桌面杂志小组件与离线纪念日提醒独立状态仓库。
///
/// - 持久化分舱：`rituals_state.json`（走 `couple_photo_prototype/storage` 的
///   `readDetailed` / `writeDetailed`，并在测试 mock 仅有 `read`/`write` 时平滑降级）；
/// - 原生桥接：`couple_photo_prototype/rituals_widget`；
/// - 隐私铁律：构建的 `widget_snapshot` 严格排除回收站与私密暗室，仅含最多 30 张公开活跃照片。
class RitualsStore extends ChangeNotifier {
  RitualsStore({
    MethodChannel? storageChannel,
    MethodChannel? widgetChannel,
  }) : _storageChannel = storageChannel ?? _defaultStorageChannel,
       _widgetChannel = widgetChannel ?? _defaultWidgetChannel;

  static const MethodChannel _defaultStorageChannel = MethodChannel(
    'couple_photo_prototype/storage',
  );
  static const MethodChannel _defaultWidgetChannel = MethodChannel(
    'couple_photo_prototype/rituals_widget',
  );
  static const String storageFileName = 'rituals_state.json';
  static const int maxSnapshotPhotos = 30;

  final MethodChannel _storageChannel;
  final MethodChannel _widgetChannel;

  RitualsState _state = const RitualsState();
  bool _loaded = false;
  bool _disposed = false;
  int _version = 0;
  int _persistedVersion = 0;
  Future<void>? _loadFuture;
  Future<bool>? _writeFuture;
  Timer? _debounce;

  bool get isLoaded => _loaded;
  RitualsState get state => _state;
  WidgetPreference get widgetPreference => _state.widgetPreference;
  BucketListState get bucketList => _state.parsedBucketList;

  Future<void> _updateBucketListState(BucketListState next) async {
    if (_disposed) return;
    _state = _state.copyWith(bucketList: next.toJson());
    _version++;
    notifyListeners();
    _scheduleWrite();
    await flushChanges();
  }

  /// 点亮指定恋爱小事（支持绑定照片快照与心情随笔）。
  Future<void> completeBucketItem({
    required String itemId,
    String? photoId,
    String? albumId,
    String? photoPathSnapshot,
    String note = '',
    int? completedAtMs,
  }) async {
    final cleanId = itemId.trim();
    if (cleanId.isEmpty) return;
    final current = bucketList;
    final nextCompletions = Map<String, BucketCompletionRecord>.of(
      current.completions,
    );
    nextCompletions[cleanId] = BucketCompletionRecord(
      itemId: cleanId,
      completedAtMs: completedAtMs ?? DateTime.now().millisecondsSinceEpoch,
      photoId: photoId?.trim().isEmpty == true ? null : photoId?.trim(),
      albumId: albumId?.trim().isEmpty == true ? null : albumId?.trim(),
      photoPathSnapshot: photoPathSnapshot?.trim().isEmpty == true
          ? null
          : photoPathSnapshot?.trim(),
      note: note.trim(),
    );
    await _updateBucketListState(
      current.copyWith(completions: nextCompletions),
    );
  }

  /// 取消点亮指定恋爱小事。
  Future<void> uncompleteBucketItem(String itemId) async {
    final cleanId = itemId.trim();
    final current = bucketList;
    if (!current.completions.containsKey(cleanId)) return;
    final nextCompletions = Map<String, BucketCompletionRecord>.of(
      current.completions,
    )..remove(cleanId);
    await _updateBucketListState(
      current.copyWith(completions: nextCompletions),
    );
  }

  /// 更新已点亮恋爱小事的纪念随笔。
  Future<void> updateBucketNote(String itemId, String note) async {
    final cleanId = itemId.trim();
    final current = bucketList;
    final existing = current.completions[cleanId];
    if (existing == null) return;
    final nextCompletions = Map<String, BucketCompletionRecord>.of(
      current.completions,
    );
    nextCompletions[cleanId] = existing.copyWith(note: note.trim());
    await _updateBucketListState(
      current.copyWith(completions: nextCompletions),
    );
  }

  /// 新增一条自定义恋爱小事并持久化。
  Future<CustomBucketItem> addCustomBucketItem({
    required String title,
    String subtitle = '',
    BucketChapter chapter = BucketChapter.milestones,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) {
      throw ArgumentError.value(title, 'title', 'Bucket item title is empty');
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final current = bucketList;
    final item = CustomBucketItem(
      id: 'custom_bucket_${nowMs}_${current.customItems.length}',
      title: cleanTitle,
      subtitle: subtitle.trim(),
      chapter: chapter,
      createdAtMs: nowMs,
    );
    final nextCustom = <CustomBucketItem>[...current.customItems, item];
    await _updateBucketListState(current.copyWith(customItems: nextCustom));
    return item;
  }

  /// 编辑自定义恋爱小事。
  Future<bool> updateCustomBucketItem(
    String id, {
    String? title,
    String? subtitle,
    BucketChapter? chapter,
  }) async {
    final current = bucketList;
    final idx = current.customItems.indexWhere((item) => item.id == id);
    if (idx < 0) return false;
    final nextTitle = title == null ? current.customItems[idx].title : title.trim();
    if (nextTitle.isEmpty) return false;
    final nextList = List<CustomBucketItem>.of(current.customItems);
    nextList[idx] = nextList[idx].copyWith(
      title: nextTitle,
      subtitle: subtitle?.trim(),
      chapter: chapter,
    );
    await _updateBucketListState(current.copyWith(customItems: nextList));
    return true;
  }

  /// 删除自定义恋爱小事（同时清理对应完成记录与隐藏状态）。
  Future<bool> removeCustomBucketItem(String id) async {
    final current = bucketList;
    final nextList = current.customItems
        .where((item) => item.id != id)
        .toList(growable: false);
    if (nextList.length == current.customItems.length) return false;
    final nextCompletions = Map<String, BucketCompletionRecord>.of(
      current.completions,
    )..remove(id);
    final nextHidden = Set<String>.of(current.hiddenIds)..remove(id);
    await _updateBucketListState(
      current.copyWith(
        customItems: nextList,
        completions: nextCompletions,
        hiddenIds: nextHidden,
      ),
    );
    return true;
  }

  /// 隐藏或恢复显示指定恋爱小事（支持内置与自定义条目）。
  Future<void> toggleHideBucketItem(String itemId, {bool? hidden}) async {
    final cleanId = itemId.trim();
    if (cleanId.isEmpty) return;
    final current = bucketList;
    final nextHidden = Set<String>.of(current.hiddenIds);
    final targetHidden = hidden ?? !nextHidden.contains(cleanId);
    if (targetHidden) {
      nextHidden.add(cleanId);
    } else {
      nextHidden.remove(cleanId);
    }
    await _updateBucketListState(current.copyWith(hiddenIds: nextHidden));
  }

  /// 加载 `rituals_state.json`（幂等防重入）。
  Future<void> load() {
    final existing = _loadFuture;
    if (existing != null) return existing;
    final future = _readFromStorage();
    _loadFuture = future;
    return future.whenComplete(() {
      if (identical(_loadFuture, future) && !_loaded) {
        _loadFuture = null;
      }
    });
  }

  /// 强制从磁盘重新加载 `rituals_state.json`（用于 `.withyou` 整库备份恢复后同步最新配置）。
  Future<void> reloadFromDisk() async {
    _debounce?.cancel();
    _debounce = null;
    final inFlightWrite = _writeFuture;
    if (inFlightWrite != null) {
      try {
        await inFlightWrite;
      } catch (_) {}
    }
    _version = 0;
    _persistedVersion = 0;
    _state = const RitualsState();
    _loaded = false;
    final future = _readFromStorage();
    _loadFuture = future;
    await future;
  }

  Future<void> _readFromStorage() async {
    String? raw;
    try {
      raw = await _invokeReadRaw();
    } on MissingPluginException {
      raw = null;
    } on PlatformException catch (error) {
      DiagnosticLogService.instance.record(
        module: 'rituals_store',
        action: 'read',
        code: DiagnosticLogService.sanitizeToken(
          error.code,
          fallback: 'io_error',
        ),
      );
      raw = null;
    } on TypeError {
      raw = null;
    }

    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        _state = RitualsState.fromJson(decoded);
      } catch (_) {
        // 损坏或旧残片时安全回落默认态，不阻断启动
        _state = const RitualsState();
      }
    }
    _loaded = true;
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<String?> _invokeReadRaw() async {
    const args = <String, dynamic>{'fileName': storageFileName};
    try {
      final detailed = await _storageChannel.invokeMethod<Object?>(
        'readDetailed',
        args,
      );
      if (detailed is Map) {
        final ok = detailed['ok'];
        final exists = detailed['exists'];
        if (ok == false || exists == false) return null;
        final content = detailed['content'];
        return content is String ? content : null;
      }
      if (detailed is String) return detailed;
    } on MissingPluginException {
      // 兼容仅 mock `read` 的测试环境
    }
    try {
      return await _storageChannel.invokeMethod<String>('read', args);
    } on MissingPluginException {
      return null;
    }
  }

  /// 更新小组件偏好配置、立即持久化，并在提供 [libraryStore] 时同步刷新桌面小组件与提醒。
  Future<void> updateWidgetPreference(
    WidgetPreference pref, {
    AlbumLibraryStore? libraryStore,
  }) async {
    if (_disposed) return;
    final changed = pref != _state.widgetPreference;
    _state = _state.copyWith(widgetPreference: pref);
    if (changed) {
      _version++;
      notifyListeners();
      _scheduleWrite();
    }
    await flushChanges();
    if (libraryStore != null) {
      await syncFromLibrary(libraryStore);
    }
  }

  void _scheduleWrite() {
    if (_disposed) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 220), () {
      unawaited(flushChanges());
    });
  }

  /// 立即冲刷全部未落盘的仪式感配置到 `rituals_state.json`。
  Future<void> flushChanges() async {
    _debounce?.cancel();
    _debounce = null;
    while (_persistedVersion < _version) {
      final inFlight = _writeFuture;
      if (inFlight != null) {
        try {
          await inFlight;
        } catch (_) {
          // 继续下一轮写入
        }
        continue;
      }
      final targetVersion = _version;
      final String payload;
      try {
        payload = jsonEncode(_state.toJson());
      } catch (_) {
        break;
      }
      final writeTask = _writeRaw(payload, targetVersion);
      _writeFuture = writeTask;
      final ok = await writeTask;
      if (identical(_writeFuture, writeTask)) {
        _writeFuture = null;
      }
      if (!ok) {
        break;
      }
    }
  }

  Future<bool> _writeRaw(String content, int version) async {
    final args = <String, dynamic>{
      'fileName': storageFileName,
      'content': content,
    };
    try {
      Object? result;
      try {
        result = await _storageChannel.invokeMethod<Object?>(
          'writeDetailed',
          args,
        );
      } on MissingPluginException {
        result = await _storageChannel.invokeMethod<Object?>('write', args);
      }
      if (result is Map) {
        final ok = result['ok'] == true;
        if (ok) {
          _persistedVersion = version;
        }
        return ok;
      }
      if (result == true) {
        _persistedVersion = version;
        return true;
      }
      return false;
    } on MissingPluginException {
      return false;
    } on TypeError {
      return false;
    } on PlatformException catch (error) {
      DiagnosticLogService.instance.record(
        module: 'rituals_store',
        action: 'write',
        code: DiagnosticLogService.sanitizeToken(
          error.code,
          fallback: 'io_error',
        ),
      );
      return false;
    }
  }

  /// 构建脱敏桌面小组件快照（严格排除回收站与暗室，仅含公开活跃照片最多 30 张）。
  Map<String, dynamic> buildWidgetSnapshot(
    AlbumLibraryStore libraryStore, {
    DateTime? now,
  }) {
    final currentNow = now ?? DateTime.now();
    final pref = _state.widgetPreference;
    final resolvedList = libraryStore.resolveAnniversariesOn(currentNow);
    final nearest = resolvedList.isNotEmpty ? resolvedList.first : null;
    AnniversaryItem? primaryItem;
    for (final item in libraryStore.anniversaries) {
      if (item.isPrimary) {
        primaryItem = item;
        break;
      }
    }

    final trashedPhotoIds = libraryStore.trashItems
        .expand((e) => e.allPhotos)
        .map((p) => p.id)
        .toSet();
    final trashedPaths = libraryStore.trashItems
        .expand((e) => e.allPhotos)
        .map((p) => p.assetPath)
        .toSet();

    final photos = <Map<String, dynamic>>[];
    if (!pref.privacyTextOnly) {
      final candidates = _collectPublicActiveCandidates(libraryStore, pref);
      final seenIds = <String>{};
      for (final entry in candidates) {
        if (photos.length >= maxSnapshotPhotos) break;
        final photo = entry.photo;
        if (photo.id.isEmpty || !seenIds.add(photo.id)) continue;
        if (trashedPhotoIds.contains(photo.id)) continue;
        if (trashedPaths.contains(photo.assetPath)) continue;
        if (!_isPublicSafePhotoPath(photo.assetPath)) continue;
        photos.add(<String, dynamic>{
          'id': photo.id,
          'albumId': entry.album.albumId,
          'path': photo.assetPath,
          'caption': photo.caption,
          'dateLabel': photo.dateLabel,
        });
      }
    }

    final effectiveThemeId =
        pref.themeOverride ?? libraryStore.galleryTheme.storageValue;
    final int? togetherDays = pref.showTogetherDays
        ? AlbumLibraryStore.civilDayCount(
            libraryStore.anniversaryDate,
            currentNow,
          )
        : null;

    return <String, dynamic>{
      'coupleLabel': libraryStore.coupleLabel,
      'togetherDays': togetherDays,
      'primaryAnniversaryTitle': primaryItem?.title,
      'nearestAnniversaryTitle': nearest?.cardTitle,
      'nearestAnniversaryDaysUntil': nearest?.daysUntil,
      'nearestAnniversaryDate': nearest?.item.displayDateLabel,
      'themeId': effectiveThemeId,
      'refreshHours': pref.refreshHours,
      'privacyTextOnly': pref.privacyTextOnly,
      'showTogetherDays': pref.showTogetherDays,
      'updatedAtMs': currentNow.millisecondsSinceEpoch,
      'photos': photos,
    };
  }

  /// 构建纪念日离线提醒调度载荷（包含公历与农历字段）。
  Map<String, dynamic> buildRemindersPayload(AlbumLibraryStore libraryStore) {
    final items = libraryStore.anniversaries
        .map(
          (item) => <String, dynamic>{
            'id': item.id,
            'title': item.title,
            'date': item.date,
            'repeatYearly': item.repeatYearly,
            'calendarType': item.calendarType,
            'isLeapMonth': item.isLunar && item.isLeapMonth,
            'leadDays': List<int>.from(item.leadDays),
            'reminderEnabled': item.reminderEnabled,
          },
        )
        .toList(growable: false);
    return <String, dynamic>{
      'coupleLabel': libraryStore.coupleLabel,
      'anniversaries': items,
    };
  }

  List<LibraryPhotoEntry> _collectPublicActiveCandidates(
    AlbumLibraryStore libraryStore,
    WidgetPreference pref,
  ) {
    if (pref.sourceMode == WidgetPreference.sourceModeAlbum &&
        pref.specificAlbumId != null) {
      final album = libraryStore.albumById(pref.specificAlbumId!);
      if (album != null) {
        final entries = album.photos
            .map((photo) => LibraryPhotoEntry(album: album, photo: photo))
            .toList(growable: false);
        return entries;
      }
    }
    if (pref.sourceMode == WidgetPreference.sourceModeAll) {
      final result = <LibraryPhotoEntry>[];
      for (final album in libraryStore.albums) {
        for (final photo in album.photos) {
          result.add(LibraryPhotoEntry(album: album, photo: photo));
        }
      }
      return result;
    }
    // 默认 `recent`：按时间流降序（最新收录在前）
    return libraryStore.orderedPhotoEntries;
  }

  static bool _isPublicSafePhotoPath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;
    final normalized = trimmed.replaceAll('\\', '/').toLowerCase();
    // 严禁任何私密暗室加密路径进入小组件快照
    if (normalized.contains('/private_vault/') ||
        normalized.contains('/vault_media/') ||
        normalized.contains('/vault_thumbs/') ||
        normalized.endsWith('.wyv')) {
      return false;
    }
    return true;
  }

  /// 从 [libraryStore] 同步脱敏小组件快照并刷新离线纪念日提醒调度。
  Future<void> syncFromLibrary(AlbumLibraryStore libraryStore) async {
    final snapshot = buildWidgetSnapshot(libraryStore);
    final reminders = buildRemindersPayload(libraryStore);

    try {
      await _widgetChannel.invokeMethod<Object?>(
        'syncWidgetSnapshot',
        snapshot,
      );
    } on MissingPluginException {
      // 纯 Dart / 桌面测试安全忽略
    } on TypeError {
      // 防御异常返回类型
    } on PlatformException catch (error) {
      DiagnosticLogService.instance.record(
        module: 'rituals_widget',
        action: 'sync_snapshot',
        code: DiagnosticLogService.sanitizeToken(
          error.code,
          fallback: 'io_error',
        ),
      );
    }

    try {
      await _widgetChannel.invokeMethod<Object?>(
        'scheduleReminders',
        reminders,
      );
    } on MissingPluginException {
      // 纯 Dart / 桌面测试安全忽略
    } on TypeError {
      // 防御异常返回类型
    } on PlatformException catch (error) {
      DiagnosticLogService.instance.record(
        module: 'rituals_widget',
        action: 'schedule_reminders',
        code: DiagnosticLogService.sanitizeToken(
          error.code,
          fallback: 'io_error',
        ),
      );
    }
  }

  /// 消费冷/热启动时由桌面小组件或纪念日离线通知带来的深链目标（一次性消费）。
  Future<Map<String, dynamic>?> consumePendingDeepLink() async {
    try {
      final raw = await _widgetChannel.invokeMethod<Object?>(
        'consumePendingDeepLink',
      );
      if (raw is! Map || raw.isEmpty) return null;
      final result = <String, dynamic>{};
      for (final entry in raw.entries) {
        final key = entry.key?.toString().trim() ?? '';
        if (key.isEmpty) continue;
        result[key] = entry.value;
      }
      return result.isEmpty ? null : result;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// 请求系统桌面固定指定尺寸小组件（`size`: `'2x2'` | `'4x2'` | `'4x4'`）。
  Future<({bool supported, bool requested})> requestPinWidget(
    String size,
  ) async {
    final normalizedSize = switch (size.trim().toLowerCase()) {
      '2x2' => '2x2',
      '4x2' => '4x2',
      '4x4' => '4x4',
      _ => '2x2',
    };
    try {
      final raw = await _widgetChannel.invokeMethod<Object?>(
        'requestPinWidget',
        <String, dynamic>{'size': normalizedSize},
      );
      if (raw is Map) {
        return (
          supported: raw['supported'] == true,
          requested: raw['requested'] == true,
        );
      }
      if (raw is bool) {
        return (supported: raw, requested: raw);
      }
      return (supported: false, requested: false);
    } on MissingPluginException {
      return (supported: false, requested: false);
    } on PlatformException {
      return (supported: false, requested: false);
    } on TypeError {
      return (supported: false, requested: false);
    }
  }

  /// 按需向系统申请通知权限（Android 13+ `POST_NOTIFICATIONS`）。
  Future<bool> requestNotificationPermission() async {
    try {
      final raw = await _widgetChannel.invokeMethod<Object?>(
        'requestNotificationPermission',
      );
      if (raw is bool) return raw;
      if (raw is Map) return raw['granted'] == true;
      return false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TypeError {
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _debounce = null;
    super.dispose();
  }
}
