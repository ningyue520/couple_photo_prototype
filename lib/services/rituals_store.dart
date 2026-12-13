import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/love_bucket_list_catalog.dart';
import '../models/bucket_list_model.dart';
import '../models/rituals_model.dart';
import '../models/text_highlight_span.dart';
import '../models/time_capsule_model.dart';
import '../models/voice_note_model.dart';
import '../utils/background_json_codec.dart';
import '../utils/image_providers.dart';
import 'album_library_store.dart';
import 'diagnostic_log_service.dart';
import 'voice_note_service.dart';

/// 「拾光」仪式感、恋爱百事志 2.0、火漆时光胶囊、桌面杂志小组件与离线纪念日提醒独立状态仓库。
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
  static const String _kVolume2BonusDayKey = 'volume2UnlockBonusDayKey';

  final MethodChannel _storageChannel;
  final MethodChannel _widgetChannel;

  RitualsState _state = const RitualsState();
  bool _loaded = false;
  bool _disposed = false;
  bool _loadCorrupted = false;
  bool _storageFrozen = false;
  bool _pendingWriteWhileFrozen = false;
  int _version = 0;
  int _persistedVersion = 0;
  Future<void>? _loadFuture;
  Future<bool>? _writeFuture;
  Future<void>? _enterFreezeFuture;
  Timer? _debounce;
  Set<String> Function()? _hiddenPhotoIdsProvider;
  ({String albumId, Set<String> photoIds, String note})? Function()?
      widgetDeliveryProvider;
  bool? _lastKnownNotificationPermissionGranted;

  /// 注册「仅对我隐藏」照片 ID 提供者（供桌面小组件快照自动过滤隐藏照片，向后兼容）。
  Set<String> get widgetHiddenPhotoIds => _hiddenPhotoIdsProvider?.call() ?? const {};

  void setHiddenPhotoIdsProvider(Set<String> Function()? provider) {
    _hiddenPhotoIdsProvider = provider;
  }

  bool get isLoaded => _loaded;
  bool get isLoadCorrupted => _loadCorrupted;
  bool get isStorageFrozen => _storageFrozen;
  RitualsState get state => _state;

  bool get hasUnpersistedChanges =>
      !_loaded || _disposed || _loadCorrupted || _storageFrozen ||
      _persistedVersion < _version;
  WidgetPreference get widgetPreference => _state.widgetPreference;
  BucketListState get bucketList => _state.parsedBucketList;

  /// 最近一次通过原生通道检测或申请得到的系统通知权限状态（未知时为 `null`）。
  bool? get lastKnownNotificationPermissionGranted =>
      _lastKnownNotificationPermissionGranted;

  /// 将本地日期规范化为 `YYYY-MM-DD` 自然日键。
  static String dayKeyOf(DateTime date) => formatBucketDayKey(date);

  // ==================== 恋爱百事志 2.0 防刷、约定与分卷解锁 ====================

  /// 返回指定本地自然日内已点亮的条目 ID（若当日尚未点亮任何条目返回 `null`）。
  String? todayCompletedItemId([DateTime? now]) {
    final targetDay = dayKeyOf(now ?? DateTime.now());
    final current = bucketList;
    BucketCompletionRecord? matched;
    for (final rec in current.completions.values) {
      if (rec.effectiveDayKey == targetDay) {
        if (matched == null || rec.completedAtMs >= matched.completedAtMs) {
          matched = rec;
        }
      }
    }
    return matched?.itemId;
  }

  /// 第二卷启封礼遇生效的自然日键（`YYYY-MM-DD`）：
  /// 在满 100/100 启封第二卷当天，额外放行 1 件第二卷（NO.101–NO.200）首件任务，
  /// 避免刚点亮第 100 件并翻开第二卷就遭遇「今日限 1 件」阻断。
  String? get volume2UnlockBonusDayKey =>
      normalizeBucketDayKey(_state.bucketList?[_kVolume2BonusDayKey]?.toString());

  bool _hasCompletedVolume2OnDay(String targetDay, {String? excludeItemId}) {
    final exclude = excludeItemId?.trim();
    final current = bucketList;
    for (final rec in current.completions.values) {
      if (rec.effectiveDayKey != targetDay) continue;
      if (exclude != null && exclude.isNotEmpty && rec.itemId == exclude) {
        continue;
      }
      final def = LoveBucketCatalog.findItem(current, rec.itemId);
      if (def?.volume == BucketVolume.volume2) {
        return true;
      }
    }
    return false;
  }

  /// 指定条目是否在 [now] 所在自然日点亮（用于今日标识与撤销释放名额判断）。
  bool isCompletedToday(String itemId, [DateTime? now]) {
    final cleanId = itemId.trim();
    if (cleanId.isEmpty) return false;
    final rec = bucketList.completions[cleanId];
    if (rec == null) return false;
    return rec.effectiveDayKey == dayKeyOf(now ?? DateTime.now());
  }

  /// 当日是否仍持有未消费的「第二卷新卷启封礼遇」额外首件名额。
  bool hasActiveVolume2UnlockBonus([DateTime? now]) {
    final targetDay = dayKeyOf(now ?? DateTime.now());
    return bucketList.volume2Unlocked &&
        volume2UnlockBonusDayKey == targetDay &&
        !_hasCompletedVolume2OnDay(targetDay);
  }

  /// 按本地自然日 `YYYY-MM-DD` 校验今日是否允许点亮/编辑 [itemId]：
  /// - 今日尚未点亮任何条目 -> 允许；
  /// - 今日已点亮的就是 [itemId] 本身（允许修改当天刚点亮的那 1 件）-> 允许；
  /// - 新卷启封礼遇：第二卷启封当日，若尚未点亮过任何第二卷条目，额外放行 1 件第二卷（NO.101–NO.200）首件任务；
  /// - 其余情况 -> 拒绝（防刷）。
  bool canCompleteToday(String itemId, [DateTime? now]) {
    final cleanId = itemId.trim();
    if (cleanId.isEmpty) return false;
    final currentNow = now ?? DateTime.now();
    final targetDay = dayKeyOf(currentNow);
    final current = bucketList;
    final existing = current.completions[cleanId];
    if (existing != null && existing.effectiveDayKey == targetDay) {
      return true;
    }
    final todayId = todayCompletedItemId(currentNow);
    if (todayId == null || todayId == cleanId) {
      return true;
    }
    if (current.volume2Unlocked && volume2UnlockBonusDayKey == targetDay) {
      final targetItem = LoveBucketCatalog.findItem(current, cleanId);
      if (targetItem != null &&
          targetItem.volume == BucketVolume.volume2 &&
          !_hasCompletedVolume2OnDay(targetDay, excludeItemId: cleanId)) {
        return true;
      }
    }
    return false;
  }

  /// 距离明日 `00:00` 可再次打卡还剩多久。
  Duration remainingDurationUntilTomorrow([DateTime? now]) {
    final current = now ?? DateTime.now();
    final nextMidnight = DateTime(
      current.year,
      current.month,
      current.day + 1,
    );
    final diff = nextMidnight.difference(current);
    return diff.isNegative ? Duration.zero : diff;
  }

  /// 一图限绑 1 件校验：查找除 [excludeItemId] 之外是否已有其他小事绑定了 [photoId]。
  String? findItemBoundToPhoto(String photoId, {String? excludeItemId}) {
    final cleanPhotoId = photoId.trim();
    if (cleanPhotoId.isEmpty) return null;
    final exclude = excludeItemId?.trim();
    for (final rec in bucketList.completions.values) {
      if (exclude != null && exclude.isNotEmpty && rec.itemId == exclude) {
        continue;
      }
      if (rec.photoId?.trim() == cleanPhotoId) {
        return rec.itemId;
      }
    }
    return null;
  }

  /// 第一卷《初见与烟火》（NO.001–NO.100）已完成条数。
  int get volume1CompletedCount {
    final current = bucketList;
    var count = 0;
    for (final item in LoveBucketCatalog.volume1) {
      if (current.isCompleted(item.id)) count++;
    }
    return count;
  }

  /// 第一卷是否已全部点亮（100 / 100）。
  bool get isVolume1Completed =>
      volume1CompletedCount >= LoveBucketCatalog.volume1.length;

  /// 第二卷《深海与共鸣》是否已正式启封解锁。
  bool get isVolume2Unlocked => bucketList.volume2Unlocked;

  /// 当且仅当第一卷完成 100/100 时，执行启封解锁第二卷并持久化，同时赋予启封当日一次性第二卷首件礼遇。
  Future<bool> unlockVolume2({DateTime? now}) async {
    if (!isVolume1Completed) return false;
    final current = bucketList;
    if (current.volume2Unlocked) return true;
    await _updateBucketListState(
      current.copyWith(volume2Unlocked: true),
      volume2UnlockBonusDayKey: dayKeyOf(now ?? DateTime.now()),
    );
    return true;
  }

  /// 设置或清除「明日约定」小事。
  Future<void> setTomorrowPromise(String? itemId) async {
    final clean = itemId?.trim();
    final current = bucketList;
    await _updateBucketListState(
      clean == null || clean.isEmpty
          ? current.copyWith(clearTomorrowPromise: true)
          : current.copyWith(tomorrowPromiseItemId: clean),
    );
  }

  /// 设置或清除「本周约定」小事与计划打卡日（`YYYY-MM-DD`）。
  Future<void> setWeeklyPromise(String? itemId, {String? dayKey}) async {
    final clean = itemId?.trim();
    final current = bucketList;
    if (clean == null || clean.isEmpty) {
      await _updateBucketListState(current.copyWith(clearWeeklyPromise: true));
      return;
    }
    final normalizedDay =
        normalizeBucketDayKey(dayKey) ?? dayKeyOf(DateTime.now());
    await _updateBucketListState(
      current.copyWith(
        weeklyPromiseItemId: clean,
        weeklyPromiseDayKey: normalizedDay,
      ),
    );
  }

  Future<void> _updateBucketListState(
    BucketListState next, {
    String? volume2UnlockBonusDayKey,
    bool clearVolume2UnlockBonus = false,
  }) async {
    if (_disposed) return;
    final nextJson = Map<String, dynamic>.of(next.toJson());
    final resolvedBonusDay = clearVolume2UnlockBonus || !next.volume2Unlocked
        ? null
        : (normalizeBucketDayKey(volume2UnlockBonusDayKey) ??
              this.volume2UnlockBonusDayKey);
    if (resolvedBonusDay != null && resolvedBonusDay.isNotEmpty) {
      nextJson[_kVolume2BonusDayKey] = resolvedBonusDay;
    }
    _state = _state.copyWith(bucketList: nextJson);
    _version++;
    notifyListeners();
    _scheduleWrite();
    await flushChanges();
  }

  /// 点亮指定恋爱小事（支持绑定照片快照、见证语、本地自然日键、现场打卡徽章与地点标签）。
  Future<void> completeBucketItem({
    required String itemId,
    String? photoId,
    String? albumId,
    String? photoPathSnapshot,
    String note = '',
    int? completedAtMs,
    String? completedDayKey,
    bool isLiveOnSite = false,
    String? locationLabel,
    DateTime? now,
  }) async {
    final cleanId = itemId.trim();
    if (cleanId.isEmpty) return;
    final current = bucketList;
    final existing = current.completions[cleanId];
    final effectiveNow = now ?? DateTime.now();
    final resolvedAtMs =
        completedAtMs ??
        existing?.completedAtMs ??
        effectiveNow.millisecondsSinceEpoch;
    final resolvedDayKey =
        normalizeBucketDayKey(completedDayKey) ??
        (completedAtMs != null && completedAtMs > 0
            ? dayKeyOf(DateTime.fromMillisecondsSinceEpoch(completedAtMs))
            : (existing?.effectiveDayKey ?? dayKeyOf(effectiveNow)));

    final cleanLoc = locationLabel?.trim();
    final nextCompletions = Map<String, BucketCompletionRecord>.of(
      current.completions,
    );
    nextCompletions[cleanId] = BucketCompletionRecord(
      itemId: cleanId,
      completedAtMs: resolvedAtMs,
      photoId: photoId?.trim().isEmpty == true ? null : photoId?.trim(),
      albumId: albumId?.trim().isEmpty == true ? null : albumId?.trim(),
      photoPathSnapshot: photoPathSnapshot?.trim().isEmpty == true
          ? null
          : photoPathSnapshot?.trim(),
      note: note.trim(),
      completedDayKey: resolvedDayKey,
      isLiveOnSite: isLiveOnSite,
      locationLabel: cleanLoc != null && cleanLoc.isNotEmpty ? cleanLoc : null,
    );

    final clearTomorrow = current.tomorrowPromiseItemId == cleanId;
    final clearWeekly = current.weeklyPromiseItemId == cleanId;
    await _updateBucketListState(
      current.copyWith(
        completions: nextCompletions,
        clearTomorrowPromise: clearTomorrow,
        clearWeeklyPromise: clearWeekly,
      ),
    );
  }

  /// 取消点亮指定恋爱小事（若撤销当天刚点亮的那 1 件，立即释放今日打卡名额）。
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

  /// 新增一条自定义恋爱小事并持久化（归属第三卷《我们的续篇》）。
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
    final nextTitle =
        title == null ? current.customItems[idx].title : title.trim();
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

  /// 删除自定义恋爱小事（同时清理对应完成记录、隐藏状态与约定）。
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
        clearTomorrowPromise: current.tomorrowPromiseItemId == id,
        clearWeeklyPromise: current.weeklyPromiseItemId == id,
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

  // ==================== 离线火漆时光胶囊信 CRUD、月历联动与到期调度 ====================

  /// 全部已解析时光胶囊信（按创建时间倒序）。
  List<TimeCapsuleEntry> get timeCapsules {
    final list = List<TimeCapsuleEntry>.of(_state.parsedTimeCapsules);
    list.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return List<TimeCapsuleEntry>.unmodifiable(list);
  }

  /// 待启封胶囊（按解封日升序，最快到期的在前）。
  List<TimeCapsuleEntry> get sealedTimeCapsules {
    final list = _state.parsedTimeCapsules
        .where((c) => c.isSealed)
        .toList(growable: true);
    list.sort((a, b) => a.unlockAtMs.compareTo(b.unlockAtMs));
    return List<TimeCapsuleEntry>.unmodifiable(list);
  }

  /// 已启封珍藏胶囊（按启封时间倒序，最新启封在前）。
  List<TimeCapsuleEntry> get openedTimeCapsules {
    final list = _state.parsedTimeCapsules
        .where((c) => c.isOpened)
        .toList(growable: true);
    list.sort((a, b) {
      final atA = a.openedAtMs ?? a.unlockAtMs;
      final atB = b.openedAtMs ?? b.unlockAtMs;
      return atB.compareTo(atA);
    });
    return List<TimeCapsuleEntry>.unmodifiable(list);
  }

  TimeCapsuleEntry? timeCapsuleById(String id) {
    final clean = id.trim();
    if (clean.isEmpty) return null;
    for (final c in _state.parsedTimeCapsules) {
      if (c.id == clean) return c;
    }
    return null;
  }

  /// 返回在 [now] 当天已到期且仍处于 `sealed` 状态的胶囊列表（供首页自动弹出火漆信封）。
  List<TimeCapsuleEntry> dueSealedCapsules(DateTime now) {
    final due = _state.parsedTimeCapsules
        .where((c) => c.isDueAt(now))
        .toList(growable: true);
    due.sort((a, b) => a.unlockAtMs.compareTo(b.unlockAtMs));
    return List<TimeCapsuleEntry>.unmodifiable(due);
  }

  /// 返回在指定日期键（兼容 `YYYY-MM-DD` / `YYYY.MM.DD`）写信或启封的胶囊列表，
  /// 供「拾光」手账月历在写信日与启封日点缀信封微标及重温。
  List<TimeCapsuleEntry> capsulesOnDateKey(String dayKey) {
    final normalized = normalizeBucketDayKey(dayKey);
    if (normalized == null) return const <TimeCapsuleEntry>[];
    final result = <TimeCapsuleEntry>[];
    for (final c in _state.parsedTimeCapsules) {
      final hitCreated = c.createdDayKey == normalized;
      final hitOpened = c.openedDayKey == normalized;
      final hitUnlock = c.isSealed && c.unlockDayKey == normalized;
      if (hitCreated || hitOpened || hitUnlock) {
        result.add(c);
      }
    }
    result.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return List<TimeCapsuleEntry>.unmodifiable(result);
  }

  Future<void> _updateTimeCapsules(
    List<TimeCapsuleEntry> next, {
    AlbumLibraryStore? libraryStore,
  }) async {
    if (_disposed) return;
    _state = _state.copyWith(
      timeCapsules: List<Map<String, dynamic>>.unmodifiable(
        next.map((e) => e.toJson()).toList(growable: false),
      ),
    );
    _version++;
    notifyListeners();
    _scheduleWrite();
    await flushChanges();
    if (libraryStore != null) {
      await syncFromLibrary(libraryStore);
    }
  }

  /// 全部时光胶囊所引用的合法离线语音文件名集合。
  Set<String> get allCapsuleVoiceFileNames {
    final names = <String>{};
    for (final capsule in _state.parsedTimeCapsules) {
      final fileName = capsule.voiceNote?.voiceFileName;
      if (fileName != null && VoiceNoteAttachment.isValidFileName(fileName)) {
        names.add(fileName);
      }
    }
    return Set<String>.unmodifiable(names);
  }

  /// 收集所有时光胶囊引用的公开媒体路径（防止伴侣寄来的胶囊附图被孤儿 GC 误删）。
  Set<String> collectAllReferencedMediaPaths() {
    final paths = <String>{};
    for (final capsule in _state.parsedTimeCapsules) {
      for (final raw in capsule.attachedPhotoPaths) {
        final trimmed = raw.trim();
        if (trimmed.isNotEmpty && _isPublicSafePhotoPath(trimmed)) {
          paths.add(trimmed);
        }
      }
    }
    return Set<String>.unmodifiable(paths);
  }

  /// 新建并火漆封存一封时光胶囊信（兼容 `createTimeCapsule` 别名，自动过滤暗室路径）。
  Future<TimeCapsuleEntry> createTimeCapsule({
    required String title,
    required String body,
    required DateTime unlockAt,
    WaxSealStyle sealStyle = WaxSealStyle.amberHearts,
    String senderLabel = '',
    List<String> attachedPhotoPaths = const <String>[],
    String? linkedAnniversaryTitle,
    bool isFromPartner = false,
    DateTime? createdAt,
    AlbumLibraryStore? libraryStore,
    VoiceNoteAttachment? voiceNote,
    bool allowEarlyOpen = true,
  }) => addTimeCapsule(
    title: title,
    body: body,
    unlockAt: unlockAt,
    sealStyle: sealStyle,
    senderLabel: senderLabel,
    attachedPhotoPaths: attachedPhotoPaths,
    linkedAnniversaryTitle: linkedAnniversaryTitle,
    isFromPartner: isFromPartner,
    createdAt: createdAt,
    libraryStore: libraryStore,
    voiceNote: voiceNote,
    allowEarlyOpen: allowEarlyOpen,
  );

  /// 新建并火漆封存一封时光胶囊信（自动过滤暗室路径）。
  Future<TimeCapsuleEntry> addTimeCapsule({
    required String title,
    required String body,
    required DateTime unlockAt,
    WaxSealStyle sealStyle = WaxSealStyle.amberHearts,
    String senderLabel = '',
    List<String> attachedPhotoPaths = const <String>[],
    String? linkedAnniversaryTitle,
    bool isFromPartner = false,
    DateTime? createdAt,
    AlbumLibraryStore? libraryStore,
    VoiceNoteAttachment? voiceNote,
    bool allowEarlyOpen = true,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) {
      throw ArgumentError.value(title, 'title', 'Capsule title is empty');
    }
    final nowDt = createdAt ?? DateTime.now();
    final safePhotos = attachedPhotoPaths
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty && _isPublicSafePhotoPath(p))
        .toList(growable: false);
    final safeVoiceNote =
        voiceNote != null &&
            VoiceNoteAttachment.isValidFileName(voiceNote.voiceFileName)
        ? voiceNote
        : null;
    final existing = _state.parsedTimeCapsules;
    final entry = TimeCapsuleEntry(
      id: 'capsule_${nowDt.millisecondsSinceEpoch}_${existing.length}',
      title: cleanTitle,
      body: body.trim(),
      senderLabel: senderLabel.trim(),
      sealStyle: sealStyle,
      createdAtMs: nowDt.millisecondsSinceEpoch,
      unlockAtMs: unlockAt.millisecondsSinceEpoch,
      attachedPhotoPaths: safePhotos,
      status: TimeCapsuleStatus.sealed,
      isFromPartner: isFromPartner,
      linkedAnniversaryTitle: linkedAnniversaryTitle?.trim().isEmpty == true
          ? null
          : linkedAnniversaryTitle?.trim(),
      voiceNote: safeVoiceNote,
      allowEarlyOpen: allowEarlyOpen,
    );
    await _updateTimeCapsules(
      <TimeCapsuleEntry>[entry, ...existing],
      libraryStore: libraryStore,
    );
    return entry;
  }

  /// 启封指定时光胶囊信（`early: true` 标记为「提前启封」并永久刻录印记；
  /// 若传入 [resolvedBody]，用于在启封瞬间填入经端到端解密还原的伴侣胶囊正文并清理密文封装）。
  Future<TimeCapsuleEntry?> openTimeCapsule(
    String id, {
    bool early = false,
    DateTime? now,
    AlbumLibraryStore? libraryStore,
    String? resolvedBody,
  }) async {
    if (_disposed || _loadCorrupted) return null;
    final cleanId = id.trim();
    final list = List<TimeCapsuleEntry>.of(_state.parsedTimeCapsules);
    final idx = list.indexWhere((c) => c.id == cleanId);
    if (idx < 0) return null;
    final target = list[idx];
    if (target.isOpened) return target;
    final effectiveNow = now ?? DateTime.now();
    if (early && !target.isDueAt(effectiveNow) && !target.canEarlyOpen) {
      return null;
    }
    if (target.hasSealedCiphertext &&
        (resolvedBody == null || resolvedBody.trim().isEmpty)) {
      return null;
    }
    final openedAtMs = effectiveNow.millisecondsSinceEpoch;
    final updated = target.copyWith(
      body: resolvedBody ?? target.body,
      status: early ? TimeCapsuleStatus.openedEarly : TimeCapsuleStatus.opened,
      openedAtMs: openedAtMs,
      clearSealedCiphertext: resolvedBody != null,
    );
    list[idx] = updated;
    await _updateTimeCapsules(list, libraryStore: libraryStore);
    return updated;
  }

  /// 更新指定时光胶囊信正文的莫兰迪选字高亮区间并原子落盘（重启完整恢复）。
  ///
  /// 严禁对未启封或仍处于密文封装态的胶囊写入高亮，防止正文长度侧信道或空壳正文清零；
  /// 仅在确认磁盘持久化成功后返回 `true`，失败、冻结或读取损坏态绝不谎报成功。
  Future<bool> updateCapsuleHighlights(
    String capsuleId,
    List<TextHighlightSpan> highlights,
  ) async {
    if (_disposed || _loadCorrupted || _storageFrozen) return false;
    final cleanId = capsuleId.trim();
    if (cleanId.isEmpty) return false;
    final list = List<TimeCapsuleEntry>.of(_state.parsedTimeCapsules);
    final idx = list.indexWhere((c) => c.id == cleanId);
    if (idx < 0) return false;
    final target = list[idx];
    if (target.isSealed || target.hasSealedCiphertext) return false;
    final normalized = TextHighlightSpan.normalizeForText(
      highlights,
      target.body,
    );
    if (listEquals(target.highlights, normalized)) {
      if (_persistedVersion >= _version) {
        return true;
      }
      final targetVersion = _version;
      await flushChanges();
      return !_disposed &&
          !_loadCorrupted &&
          !_storageFrozen &&
          _persistedVersion >= targetVersion;
    }
    final targetVersion = _version + 1;
    list[idx] = target.copyWith(highlights: normalized);
    await _updateTimeCapsules(list);
    return !_disposed &&
        !_loadCorrupted &&
        !_storageFrozen &&
        _persistedVersion >= targetVersion;
  }

  /// 删除指定时光胶囊信，并在对应语音文件不再被其他胶囊或外部引用时安全清理。
  Future<bool> deleteTimeCapsule(
    String id, {
    AlbumLibraryStore? libraryStore,
    Set<String> externalReferencedVoiceFileNames = const <String>{},
  }) async {
    final cleanId = id.trim();
    final existing = _state.parsedTimeCapsules;
    TimeCapsuleEntry? removed;
    final next = <TimeCapsuleEntry>[];
    for (final capsule in existing) {
      if (capsule.id == cleanId) {
        removed = capsule;
      } else {
        next.add(capsule);
      }
    }
    if (removed == null) return false;
    await _updateTimeCapsules(next, libraryStore: libraryStore);
    final removedVoiceFileName = removed.voiceNote?.voiceFileName;
    if (removedVoiceFileName != null &&
        VoiceNoteAttachment.isValidFileName(removedVoiceFileName)) {
      final stillReferenced = <String>{
        ...allCapsuleVoiceFileNames,
        ...externalReferencedVoiceFileNames,
      };
      unawaited(
        VoiceNoteService.instance.deleteVoiceFileIfUnreferenced(
          removedVoiceFileName,
          referencedFileNames: stillReferenced,
        ),
      );
    }
    return true;
  }

  /// 导入伴侣寄来的 `.withyou-capsule` 时光胶囊信，保留锁定态等待到期日启封。
  Future<TimeCapsuleEntry> importPartnerCapsule(
    TimeCapsuleEntry entry, {
    AlbumLibraryStore? libraryStore,
  }) async {
    final existing = List<TimeCapsuleEntry>.of(_state.parsedTimeCapsules);
    final safePhotos = entry.attachedPhotoPaths
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty && _isPublicSafePhotoPath(p))
        .toList(growable: false);
    var targetId = entry.id.trim();
    if (targetId.isEmpty) {
      targetId =
          'partner_capsule_${DateTime.now().millisecondsSinceEpoch}_${existing.length}';
    }
    final sanitized = entry.copyWith(
      id: targetId,
      attachedPhotoPaths: safePhotos,
      isFromPartner: true,
      status: TimeCapsuleStatus.sealed,
      clearOpenedAt: true,
      highlights: const <TextHighlightSpan>[],
    );
    final dupIdx = existing.indexWhere((c) => c.id == sanitized.id);
    if (dupIdx >= 0) {
      // 幂等防重：若已导入且仍待启封则刷新，若已启封则保持不降级为未拆
      if (existing[dupIdx].isOpened) {
        return existing[dupIdx];
      }
      existing[dupIdx] = sanitized;
    } else {
      existing.insert(0, sanitized);
    }
    await _updateTimeCapsules(existing, libraryStore: libraryStore);
    return sanitized;
  }

  // ==================== 真机内测体验版辅助方法（仅 kWithYouTestLabEnabled 调用） ====================

  /// 内测辅助：将指定待启封时光胶囊立即设为已到期（`now - 1s`），便于立即破蜡或回首页验自动弹窗。
  Future<TimeCapsuleEntry?> debugMakeCapsuleDueNow(
    String id, {
    DateTime? now,
    AlbumLibraryStore? libraryStore,
  }) async {
    final cleanId = id.trim();
    final list = List<TimeCapsuleEntry>.of(_state.parsedTimeCapsules);
    final idx = list.indexWhere((c) => c.id == cleanId);
    if (idx < 0) return null;
    final target = list[idx];
    if (!target.isSealed) return target;
    final dueMs = (now ?? DateTime.now()).millisecondsSinceEpoch - 1000;
    final updated = target.copyWith(unlockAtMs: dueMs > 0 ? dueMs : 1);
    list[idx] = updated;
    await _updateTimeCapsules(list, libraryStore: libraryStore);
    return updated;
  }

  /// 内测辅助：解除「今日限点亮 1 件」限制（将今日记录的自然日键回调至昨日，不丢失已完成记录）。
  Future<void> debugResetTodayBucketLimit([DateTime? now]) async {
    final currentNow = now ?? DateTime.now();
    final todayKey = dayKeyOf(currentNow);
    final yesterday = DateTime(
      currentNow.year,
      currentNow.month,
      currentNow.day - 1,
      12,
      0,
    );
    final yesterdayKey = dayKeyOf(yesterday);
    final current = bucketList;
    var changed = false;
    final nextCompletions = Map<String, BucketCompletionRecord>.of(
      current.completions,
    );
    for (final entry in current.completions.entries) {
      if (entry.value.effectiveDayKey == todayKey) {
        nextCompletions[entry.key] = entry.value.copyWith(
          completedDayKey: yesterdayKey,
          completedAtMs: yesterday.millisecondsSinceEpoch,
        );
        changed = true;
      }
    }
    if (!changed) return;
    await _updateBucketListState(
      current.copyWith(completions: nextCompletions),
    );
  }

  /// 内测辅助：一键将第一卷前 99 件填满（历史日期，不占今日名额），保留 NO.100 供亲手盖章触发第二卷启封仪式。
  Future<void> debugPrefillVolume1To99(AlbumLibraryStore libraryStore) async {
    final current = bucketList;
    final publicPhotos = libraryStore.orderedPhotoEntries
        .where((e) => _isPublicSafePhotoPath(e.photo.assetPath))
        .toList(growable: false);
    final nextCompletions = Map<String, BucketCompletionRecord>.of(
      current.completions,
    );
    final baseDate = DateTime(2025, 5, 1, 18, 0);
    for (var i = 0; i < 99; i++) {
      final item = LoveBucketCatalog.volume1[i];
      if (nextCompletions.containsKey(item.id)) continue;
      final dt = baseDate.add(Duration(days: i));
      final sample = i < publicPhotos.length ? publicPhotos[i] : null;
      nextCompletions[item.id] = BucketCompletionRecord(
        itemId: item.id,
        completedAtMs: dt.millisecondsSinceEpoch,
        completedDayKey: dayKeyOf(dt),
        photoId: sample?.photo.id,
        albumId: sample?.album.albumId,
        photoPathSnapshot: sample?.photo.assetPath,
        note: '内测预填见证 · ${item.title}',
        locationLabel: sample?.photo.location.trim().isNotEmpty == true
            ? sample!.photo.location.trim()
            : null,
      );
    }
    // 保留第 100 件为未点亮，确保亲手盖章可体验完整满百仪式
    nextCompletions.remove(LoveBucketCatalog.volume1[99].id);
    await _updateBucketListState(
      current.copyWith(
        completions: nextCompletions,
        volume2Unlocked: false,
      ),
      clearVolume2UnlockBonus: true,
    );
  }

  /// 内测辅助：在预演满百火漆启封仪式后临时解锁第二卷《深海与共鸣》并赋予当日首件点亮礼遇，
  /// 便于直接点亮体验 NO.101–NO.200；点击「清空测试进度」可一键还原。
  Future<bool> debugUnlockVolume2ForTestLab([DateTime? now]) async {
    final current = bucketList;
    await _updateBucketListState(
      current.copyWith(volume2Unlocked: true),
      volume2UnlockBonusDayKey: dayKeyOf(now ?? DateTime.now()),
    );
    return true;
  }

  /// 内测辅助：清空百事志点亮进度、约定与第二卷解锁态（保留自定义条目与时光胶囊信）。
  Future<void> debugResetBucketTestProgress() async {
    final current = bucketList;
    await _updateBucketListState(
      current.copyWith(
        completions: const <String, BucketCompletionRecord>{},
        clearTomorrowPromise: true,
        clearWeeklyPromise: true,
        volume2Unlocked: false,
      ),
      clearVolume2UnlockBonus: true,
    );
  }

  // ==================== 持久化读写与桌面小组件/提醒同步 ====================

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

  /// 整库备份恢复前冻结持久化：取消 220ms 防抖定时器、阻塞新写入并等待在途写盘结束。
  Future<void> enterStorageFreeze() {
    final inFlight = _enterFreezeFuture;
    if (inFlight != null) return inFlight;
    final future = _enterStorageFreezeImpl();
    _enterFreezeFuture = future;
    return future.whenComplete(() {
      if (identical(_enterFreezeFuture, future)) {
        _enterFreezeFuture = null;
      }
    });
  }

  Future<void> _enterStorageFreezeImpl() async {
    _storageFrozen = true;
    _debounce?.cancel();
    _debounce = null;
    final inFlightWrite = _writeFuture;
    if (inFlightWrite != null) {
      try {
        await inFlightWrite;
      } catch (_) {}
    }
  }

  /// 解除整库恢复存储冻结；若冻结期间积累了未落盘修改则重新调度写盘。
  void exitStorageFreeze() {
    if (!_storageFrozen) return;
    _storageFrozen = false;
    if (_disposed || _loadCorrupted) return;
    if (_pendingWriteWhileFrozen || _persistedVersion < _version) {
      _pendingWriteWhileFrozen = false;
      _scheduleWrite();
    }
  }

  /// 强制从磁盘重新加载 `rituals_state.json`（用于 `.withyou` 整库备份恢复后同步最新配置）。
  Future<void> reloadFromDisk() async {
    _debounce?.cancel();
    _debounce = null;
    final inFlightFreeze = _enterFreezeFuture;
    if (inFlightFreeze != null) {
      try {
        await inFlightFreeze;
      } catch (_) {}
    }
    final inFlightWrite = _writeFuture;
    if (inFlightWrite != null) {
      try {
        await inFlightWrite;
      } catch (_) {}
    }
    _storageFrozen = false;
    _pendingWriteWhileFrozen = false;
    _loadCorrupted = false;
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
        final decoded = await BackgroundJsonCodec.decode(raw);
        if (decoded is! Map) {
          throw const FormatException('Invalid rituals state root');
        }
        _state = RitualsState.fromJson(decoded);
        _loadCorrupted = false;
      } catch (_) {
        // 损坏或旧残片时安全回落默认态不阻断启动，同时标记损坏态阻断自动覆盖写盘
        DiagnosticLogService.instance.record(
          module: 'rituals_store',
          action: 'read',
          code: 'corrupted_json',
        );
        _loadCorrupted = true;
        _state = const RitualsState();
      }
    } else {
      _loadCorrupted = false;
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
    if (_disposed || _loadCorrupted) return;
    _debounce?.cancel();
    _debounce = null;
    if (_storageFrozen) {
      _pendingWriteWhileFrozen = true;
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 220), () {
      _debounce = null;
      unawaited(flushChanges());
    });
  }

  /// 立即冲刷全部未落盘的仪式感配置到 `rituals_state.json`（全链路单飞保护，杜绝并发双写）。
  Future<void> flushChanges() async {
    _debounce?.cancel();
    _debounce = null;
    if (_disposed || _loadCorrupted) return;
    if (_storageFrozen) {
      if (_persistedVersion < _version) {
        _pendingWriteWhileFrozen = true;
      }
      return;
    }
    while (_persistedVersion < _version) {
      if (_disposed || _loadCorrupted) break;
      if (_storageFrozen) {
        _pendingWriteWhileFrozen = true;
        break;
      }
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
      final writeTask = _encodeAndWrite(targetVersion);
      _writeFuture = writeTask;
      final bool ok;
      try {
        ok = await writeTask;
      } finally {
        if (identical(_writeFuture, writeTask)) {
          _writeFuture = null;
        }
      }
      if (!ok) {
        break;
      }
    }
  }

  Future<bool> _encodeAndWrite(int targetVersion) async {
    final String payload;
    try {
      final snapshotJson = _state.toJson();
      final complexity =
          _state.timeCapsules.length * 4 +
          ((_state.bucketList?['completions'] is Map)
              ? (_state.bucketList!['completions'] as Map).length * 2
              : 0);
      payload = await BackgroundJsonCodec.encode(
        snapshotJson,
        complexityHint: complexity,
      );
    } catch (_) {
      return false;
    }
    if (_disposed || _loadCorrupted) return false;
    if (_storageFrozen) {
      _pendingWriteWhileFrozen = true;
      return false;
    }
    if (_version != targetVersion) {
      // 编码期间产生新版本，跳过陈旧载荷令外层循环继续冲刷最新版本
      return true;
    }
    return _writeRaw(payload, targetVersion);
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
        if (ok && version <= _version && version > _persistedVersion) {
          _persistedVersion = version;
        }
        return ok;
      }
      if (result == true) {
        if (version <= _version && version > _persistedVersion) {
          _persistedVersion = version;
        }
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

  /// 构建脱敏桌面小组件快照（严格排除回收站、暗室与「仅对我隐藏」照片，仅含公开活跃照片最多 30 张）。
  Map<String, dynamic> buildWidgetSnapshot(
    AlbumLibraryStore libraryStore, {
    DateTime? now,
    Set<String>? hiddenPhotoIds,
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
    final providerHidden = _hiddenPhotoIdsProvider?.call();
    final effectiveHiddenPhotoIds = <String>{
      ...?providerHidden,
      ...?hiddenPhotoIds,
    };

    final photos = <Map<String, dynamic>>[];
    if (!pref.privacyTextOnly) {
      final candidates = _collectPublicActiveCandidates(libraryStore, pref);
      final seenIds = <String>{};
      final delivery = widgetDeliveryProvider?.call();
      final album = delivery == null ? null : libraryStore.albumById(delivery.albumId);
      if (delivery != null && album != null) {
        for (final photo in album.photos) {
          if (!delivery.photoIds.contains(photo.id) ||
              trashedPhotoIds.contains(photo.id) ||
              effectiveHiddenPhotoIds.contains(photo.id) ||
              trashedPaths.contains(photo.assetPath) ||
              !_isPublicSafePhotoPath(photo.assetPath)) {
            continue;
          }
          final path = PhotoImageProviders.resolveEffectivePath(photo.assetPath);
          if (path.startsWith(PhotoImageProviders.syncBlobScheme) ||
              !_isPublicSafePhotoPath(path)) {
            break;
          }
          seenIds.add(photo.id);
          photos.add(<String, dynamic>{
            'id': photo.id,
            'albumId': album.albumId,
            'path': path,
            'caption': delivery.note,
            'dateLabel': photo.dateLabel,
            'widgetDelivery': true,
          });
          break;
        }
      }
      for (final entry in candidates) {
        if (photos.length >= maxSnapshotPhotos) break;
        final photo = entry.photo;
        if (photo.id.isEmpty || !seenIds.add(photo.id)) continue;
        if (trashedPhotoIds.contains(photo.id)) continue;
        if (effectiveHiddenPhotoIds.contains(photo.id)) continue;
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

    final rawOverride = pref.themeOverride?.trim();
    final hasThemeOverride = rawOverride != null && rawOverride.isNotEmpty;
    final effectiveThemeId = hasThemeOverride
        ? rawOverride
        : libraryStore.effectiveGalleryTheme(now: currentNow).storageValue;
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
      'hasThemeOverride': hasThemeOverride,
      'themeScheduleMode': libraryStore.themeScheduleMode.storageValue,
      'dayThemeId': libraryStore.dayThemeId.storageValue,
      'nightThemeId': libraryStore.nightThemeId.storageValue,
      'dayStartMinutes': libraryStore.dayStartMinutes,
      'nightStartMinutes': libraryStore.nightStartMinutes,
      'refreshHours': pref.refreshHours,
      'privacyTextOnly': pref.privacyTextOnly,
      'showTogetherDays': pref.showTogetherDays,
      'updatedAtMs': currentNow.millisecondsSinceEpoch,
      'photos': photos,
    };
  }

  /// 构建纪念日与待启封时光胶囊离线提醒调度载荷（包含公/农历纪念日与待启封胶囊）。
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
    final capsules = sealedTimeCapsules
        .where((c) => c.unlockAtMs > 0)
        .map(
          (c) => <String, dynamic>{
            'id': c.id,
            'title': c.title,
            'unlockAtMs': c.unlockAtMs,
          },
        )
        .toList(growable: false);
    return <String, dynamic>{
      'coupleLabel': libraryStore.coupleLabel,
      'anniversaries': items,
      'capsules': capsules,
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
    // 统一复用暗室与路径穿越守卫，严格拦截 .wyv/.wyvm/.withyou、暗室/暂存/恢复相对及绝对路径与 .. 穿越
    return !TimeCapsuleEntry.isForbiddenVaultPath(trimmed);
  }

  /// 从 [libraryStore] 同步脱敏小组件快照并刷新离线纪念日与时光胶囊到期提醒调度。
  Future<void> syncFromLibrary(
    AlbumLibraryStore libraryStore, {
    Set<String>? hiddenPhotoIds,
  }) async {
    await syncFromLibraryWithResult(
      libraryStore,
      hiddenPhotoIds: hiddenPhotoIds,
    );
  }

  Future<bool> syncFromLibraryWithResult(
    AlbumLibraryStore libraryStore, {
    Set<String>? hiddenPhotoIds,
  }) async {
    final snapshot = buildWidgetSnapshot(
      libraryStore,
      hiddenPhotoIds: hiddenPhotoIds,
    );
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
      final result = await _widgetChannel.invokeMethod<Object?>(
        'scheduleReminders',
        reminders,
      );
      return result == true;
    } on MissingPluginException {
      return false;
    } on TypeError {
      return false;
    } on PlatformException catch (error) {
      DiagnosticLogService.instance.record(
        module: 'rituals_widget',
        action: 'schedule_reminders',
        code: DiagnosticLogService.sanitizeToken(
          error.code,
          fallback: 'io_error',
        ),
      );
      return false;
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

  void _recordNotificationPermissionStatus(bool granted) {
    _lastKnownNotificationPermissionGranted = granted;
  }

  /// 只读检查系统通知是否处于有效开启状态（覆盖全版本总开关与 Android 13+ 权限，不弹权限申请框）。
  ///
  /// 在无原生通道（`MissingPluginException`）或老测试 mock 返回 `null` 时，
  /// 不盲目假装被拒以保持老测试兼容，回落至最近已知状态或 `true`；
  /// 当通道显式返回 `bool`/`Map` 时准确反映结果并更新 `lastKnownNotificationPermissionGranted`。
  Future<bool> checkNotificationPermission() async {
    try {
      final raw = await _widgetChannel.invokeMethod<Object?>(
        'checkNotificationPermission',
      );
      if (raw == null) {
        return _lastKnownNotificationPermissionGranted ?? true;
      }
      final bool granted;
      if (raw is bool) {
        granted = raw;
      } else if (raw is Map) {
        granted = raw['granted'] == true;
      } else {
        granted = false;
      }
      _recordNotificationPermissionStatus(granted);
      return granted;
    } on MissingPluginException {
      return _lastKnownNotificationPermissionGranted ?? true;
    } on PlatformException {
      _recordNotificationPermissionStatus(false);
      return false;
    } on TypeError {
      _recordNotificationPermissionStatus(false);
      return false;
    }
  }

  /// 按需向系统申请通知权限（覆盖全版本通知总开关与 Android 13+ `POST_NOTIFICATIONS`）。
  Future<bool> requestNotificationPermission() async {
    try {
      final raw = await _widgetChannel.invokeMethod<Object?>(
        'requestNotificationPermission',
      );
      final bool granted;
      if (raw is bool) {
        granted = raw;
      } else if (raw is Map) {
        granted = raw['granted'] == true;
      } else {
        granted = false;
      }
      _recordNotificationPermissionStatus(granted);
      return granted;
    } on MissingPluginException {
      _recordNotificationPermissionStatus(false);
      return false;
    } on PlatformException {
      _recordNotificationPermissionStatus(false);
      return false;
    } on TypeError {
      _recordNotificationPermissionStatus(false);
      return false;
    }
  }

  /// 拉起系统应用通知设置页（不支持或拉起失败时返回 `false`）。
  Future<bool> openNotificationSettings() async {
    try {
      final raw = await _widgetChannel.invokeMethod<Object?>(
        'openNotificationSettings',
      );
      if (raw is bool) return raw;
      if (raw is Map) return raw['opened'] == true || raw['ok'] == true;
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
