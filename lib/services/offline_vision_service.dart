import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../utils/scroll_aware_io_scheduler.dart';
import '../data/offline_geo_catalog.dart';
import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../models/vision_cluster_model.dart';
import 'album_library_store.dart';
import 'diagnostic_log_service.dart';
import 'memory_interaction_store.dart';
import 'sync/couple_space_store.dart';

/// 100% 离线端侧智能识图（ML Kit Bundled）与原生 SQLite WAL/FTS 中文检索桥接服务。
///
/// 通道：`couple_photo_prototype/vision_index`
/// - `analyzeBatch({items, modelVersion})` -> `{results, supported}`（兼容私有路径与 `content://` URI）
/// - `pauseAnalysis` / `resumeAnalysis` -> `{ok}`
/// - `syncSearchIndex({upserts, removePhotoIds, rebuildAll})` -> `{ok, indexedCount, engine}`
/// - `querySearchIndex({query, limit})` -> `{matches, engine}`
class OfflineVisionService {
  Future<({bool supported, int indexed, int faces, String? error})>
  getVisionHealthSnapshot() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getVisionHealthSnapshot',
      );
      if (raw != null) {
        return (
          supported: raw['mlKitSupported'] == true,
          indexed: raw['indexedCount'] as int,
          faces: raw['faceCount'] as int,
          error: raw['errorCode'] as String?,
        );
      }
    } catch (_) {
      // The host can be absent during an engine restart.
    }
    return (supported: false, indexed: 0, faces: 0, error: 'channel');
  }

  int indexedPhotoCount(AlbumLibraryStore library) =>
      _collectPublicActiveEntries(library)
          .where(
            (e) =>
                e.photo.isLocalFile &&
                (e.photo.aiModelVersion ?? 0) >= currentModelVersion,
          )
          .length;

  static Map<String, List<ExchangeDiaryEntry>> searchableSharedDiary(
    CoupleSpaceStore? space,
  ) {
    if (space == null || !space.isPaired) return const {};
    final engine = space.mergeEngine;
    final entries = <String, List<ExchangeDiaryEntry>>{};
    for (final entry in engine.allDiaryEntries) {
      final canonical = engine.resolveCanonicalPhotoId(entry.photoId);
      final photo = engine.photos[canonical];
      if (photo == null ||
          !photo.isVisibleTo(space.myMemberId) ||
          photo.layer != SpaceIsolationLayer.shared ||
          engine.albums[photo.albumId]?.layer != SpaceIsolationLayer.shared ||
          engine.diaryLayerById(entry.entryId) != SpaceIsolationLayer.shared) {
        continue;
      }
      entries.putIfAbsent(canonical, () => <ExchangeDiaryEntry>[]).add(entry);
    }
    return entries;
  }

  OfflineVisionService({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'couple_photo_prototype/vision_index',
  );
  static const int currentModelVersion = 2;
  static const int _batchSize = 6;

  static final OfflineVisionService instance = OfflineVisionService();

  final MethodChannel _channel;

  final ValueNotifier<bool> enabledNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<VisionIndexProgress> progressNotifier =
      ValueNotifier<VisionIndexProgress>(VisionIndexProgress.idle);
  final ValueNotifier<bool> isRunningNotifier = ValueNotifier<bool>(false);

  bool _paused = false;
  int _runEpoch = 0;

  bool get isEnabled => enabledNotifier.value;
  bool get isPaused => _paused;
  bool get isRunning => isRunningNotifier.value;

  /// 开启或关闭离线智能识图（关闭时立即中止在途推理队列）。
  void setEnabled(bool enabled) {
    if (enabledNotifier.value == enabled) return;
    enabledNotifier.value = enabled;
    if (!enabled) {
      _runEpoch++;
      isRunningNotifier.value = false;
      unawaited(pause());
    }
  }

  /// 暂停后台离线推理队列（如快速滑动、回忆剧场播放或切后台时调用）。
  Future<bool> pause() async {
    _paused = true;
    progressNotifier.value = progressNotifier.value.copyWith(isPaused: true);
    return _invokeOk('pauseAnalysis');
  }

  /// 恢复后台离线推理队列。
  Future<bool> resume() async {
    _paused = false;
    if (_ocrLibrary != null) _onTouch();
    if (_io.isBusy && _ocrLibrary != null) return true;
    progressNotifier.value = progressNotifier.value.copyWith(isPaused: false);
    return _invokeOk('resumeAnalysis');
  }

  /// 批量离线分析给定媒体条目（兼容应用私有路径与手机相册 `content://` URI）。
  Future<({List<PhotoVisionResult> results, bool supported})> analyzeMediaItems(
    List<({String photoId, String path, bool isAnimated})> items, {
    int modelVersion = currentModelVersion,
    bool restartAnalysis = false,
  }) async {
    final safePayload = <Map<String, dynamic>>[];
    for (final item in items) {
      final id = item.photoId.trim();
      final path = item.path.trim();
      if (id.isEmpty || path.isEmpty) continue;
      if (!isPublicAnalyzablePath(path)) continue;
      safePayload.add(<String, dynamic>{
        'photoId': id,
        'path': path,
        'isAnimated': item.isAnimated,
      });
    }
    if (safePayload.isEmpty) {
      return (results: const <PhotoVisionResult>[], supported: true);
    }

    try {
      final raw = await _channel.invokeMethod<Object?>(
        'analyzeBatch',
        <String, dynamic>{
          'items': safePayload,
          'modelVersion': modelVersion,
          if (restartAnalysis) 'restartAnalysis': true,
        },
      );
      if (raw is! Map) {
        return (results: const <PhotoVisionResult>[], supported: false);
      }
      final supported = raw['supported'] is bool
          ? raw['supported'] as bool
          : true;
      final rawResults = raw['results'];
      final parsed = rawResults is List
          ? rawResults
              .where((item) => item is! Map || item['itemError'] != true)
              .map(PhotoVisionResult.fromRaw)
                .whereType<PhotoVisionResult>()
                .toList(growable: false)
          : const <PhotoVisionResult>[];
      return (
        results: List<PhotoVisionResult>.unmodifiable(parsed),
        supported: supported,
      );
    } on MissingPluginException {
      return (results: const <PhotoVisionResult>[], supported: false);
    } on PlatformException catch (error) {
      DiagnosticLogService.instance.record(
        module: 'offline_vision',
        action: 'analyze_batch',
        code: DiagnosticLogService.sanitizeToken(
          error.code,
          fallback: 'vision_unavailable',
        ),
      );
      return (results: const <PhotoVisionResult>[], supported: false);
    } on TypeError {
      return (results: const <PhotoVisionResult>[], supported: false);
    }
  }

  /// 在应用空闲期分批执行公开活跃相册的离线端侧识图，并同步刷新 SQLite 检索索引。
  /// 严禁触碰回收站与暗室照片；支持 `pause()` 让步与老机 `supported=false` 优雅停机。
  Future<void> scheduleIdleIndexing(
    AlbumLibraryStore libraryStore,
    MemoryInteractionStore interactionStore, {
    bool forceReindex = false,
    bool skipEmptySync = false,
  }) async {
    if (!enabledNotifier.value || libraryStore.isStorageFrozen) return;
    if (isRunningNotifier.value && !forceReindex) return;
    final io = ScrollAwareIoScheduler.instance;
    if (io.isBusy) {
      io.scheduleDeferred('vision_idle_$hashCode', () => scheduleIdleIndexing(libraryStore,interactionStore,forceReindex:forceReindex), settleDelay:const Duration(milliseconds:500));
      return;
    }

    final epoch = ++_runEpoch;
    final candidates = _collectPublicActiveEntries(libraryStore);
    final pending = candidates
        .where((entry) {
          final photo = entry.photo;
          if (!photo.isLocalFile) return false;
          if (forceReindex) return true;
          return (photo.aiModelVersion ?? 0) < currentModelVersion;
        })
        .toList(growable: false);

    if (skipEmptySync && pending.isEmpty) return;
    final alreadyDone = candidates.length - pending.length;
    progressNotifier.value = progressNotifier.value.copyWith(
      indexedCount: alreadyDone,
      totalCount: candidates.length,
      isPaused: _paused,
    );

    if (pending.isEmpty) {
      await syncSearchIndex(libraryStore, interactionStore);
      return;
    }

    isRunningNotifier.value = true;
    var processed = alreadyDone;
    var anyUpdated = false;
    try {
      for (var start = 0; start < pending.length; start += _batchSize) {
        if (epoch != _runEpoch ||
            !enabledNotifier.value ||
            libraryStore.isStorageFrozen) {
          break;
        }
        if (io.isBusy) {
          io.scheduleDeferred('vision_idle_$hashCode', () => scheduleIdleIndexing(libraryStore,interactionStore), settleDelay:const Duration(milliseconds:500));
          break;
        }
        if (_paused) {
          progressNotifier.value = progressNotifier.value.copyWith(
            indexedCount: processed,
            totalCount: candidates.length,
            isPaused: true,
          );
          break;
        }

        final end = (start + _batchSize).clamp(0, pending.length);
        final chunk = pending.sublist(start, end);
        final batchReq = chunk
            .map(
              (entry) => (
                photoId: entry.photo.id,
                path: entry.photo.assetPath,
                isAnimated: entry.photo.isAnimatedImage,
              ),
            )
            .toList(growable: false);

        final response = await analyzeMediaItems(
          batchReq,
          modelVersion: currentModelVersion,
          restartAnalysis: forceReindex && start == 0,
        );
        if (epoch != _runEpoch) break;

        if (!response.supported) {
          progressNotifier.value = progressNotifier.value.copyWith(
            isSupported: false,
            indexedCount: processed,
            totalCount: candidates.length,
          );
          break;
        }

        final pathByPhotoId = <String, String>{
          for (final entry in chunk) entry.photo.id: entry.photo.assetPath,
        };
        final updateMap =
            <
              String,
              ({List<String> autoTags, int faceCount, int? modelVersion})
            >{};
        final focusByPath = <String, ({double focusX, double focusY})>{};
        var skippedBatch = false;
        for (final item in response.results) {
          if (item.skipped) {
            skippedBatch = true;
            continue;
          }
          updateMap[item.photoId] = (
            autoTags: item.autoTags,
            faceCount: item.faceCount,
            modelVersion: currentModelVersion,
          );
          if (item.hasFaceFocus) {
            final key = pathByPhotoId[item.photoId] ?? item.photoId;
            focusByPath[key] = (focusX: item.focusX!, focusY: item.focusY!);
          }
        }

        if (updateMap.isNotEmpty) {
          final updated = libraryStore.applyPhotoVisionResults(updateMap, fineTags: {
            for (final item in response.results) if (!item.skipped) item.photoId: item.fineTags,
          });
          if (updated > 0) {
            anyUpdated = true;
          }
        }
        if (focusByPath.isNotEmpty) {
          final focused = libraryStore.applyPhotoFaceFocusResults(focusByPath);
          if (focused > 0) {
            anyUpdated = true;
          }
        }

        processed = (processed + updateMap.length).clamp(0, candidates.length);
        progressNotifier.value = progressNotifier.value.copyWith(
          indexedCount: processed,
          totalCount: candidates.length,
          isPaused: skippedBatch || _paused,
          isSupported: true,
        );

        if (skippedBatch) {
          // 低电量或系统暂停信号触发自动让步
          break;
        }

        // 每批间让步主线程，保证 120Hz 滑动流畅
        if (end < pending.length) {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
      }

      if (epoch == _runEpoch && (anyUpdated || forceReindex)) {
        await syncSearchIndex(
          libraryStore,
          interactionStore,
          rebuildAll: forceReindex,
        );
      }
    } finally {
      if (epoch == _runEpoch) {
        isRunningNotifier.value = false;
      }
    }
  }

  /// 将公开活跃相册照片与悄悄话同步写入原生 SQLite WAL/FTS 检索库（严禁写入暗室与回收站）。
  Future<({bool ok, int indexedCount, String engine})> syncSearchIndex(
    AlbumLibraryStore libraryStore,
    MemoryInteractionStore interactionStore, {
    CoupleSpaceStore? coupleSpaceStore,
    String? onlyPhotoId,
    bool rebuildAll = false,
    Iterable<String> removePhotoIds = const <String>[],
  }) async {
    final entries = _collectPublicActiveEntries(libraryStore);
    final upserts = <Map<String, dynamic>>[];
    final isPaired = coupleSpaceStore?.isPaired ?? false;
    final diary = searchableSharedDiary(coupleSpaceStore);
    for (final entry in entries) {
      final p = entry.photo;
      if (onlyPhotoId != null && p.id != onlyPhotoId) continue;
      final whispers = interactionStore.whispersFor(p);
      final canonical =
          coupleSpaceStore?.mergeEngine.resolveCanonicalPhotoId(p.id) ?? p.id;
      final sharedDiary = <ExchangeDiaryEntry>[
        ...?diary[canonical],
        ...interactionStore.archivedExchangeDiaryFor(p.id),
      ];
      final whispersText = <String>[
        ...whispers.map((w) => w.text.trim()),
        ...sharedDiary.map((e) => e.text.trim()),
      ].where((t) => t.isNotEmpty).join(' ');
      final hasWhisper =
          whispers.isNotEmpty ||
          sharedDiary.any((e) => e.text.trim().isNotEmpty);
      final hasVoice =
          interactionStore.hasVoiceNote(p.id) ||
          sharedDiary.any((e) => e.hasVoiceNote);
      final isMutualHeart =
          isPaired && coupleSpaceStore!.dualHeartStateOf(p.id).isMutual;
      final resolvedCity =
          OfflineGeoCatalog.resolvePhoto(p)?.city.trim() ??
          p.resolvedCity?.trim() ??
          '';
      final autoTagsText = _buildSearchableAutoTagsText(p);
      upserts.add(<String, dynamic>{
        'photoId': p.id,
        'albumId': entry.album.albumId,
        'dateLabel': p.dateLabel,
        'takenAtMs': p.effectiveTakenAtMs,
        'caption': p.caption,
        'location': p.location,
        'weatherTag': p.weatherTag,
        'whispersText': whispersText,
        'autoTagsText': autoTagsText,
        'fineTags': p.fineTags,
        'customTags': p.customTags,
        'faceCount': p.faceCount ?? 0,
        'hasWhisper': hasWhisper,
        'hasVoice': hasVoice,
        'isMutualHeart': isMutualHeart,
        'isMotion': p.isMotion,
        if (resolvedCity.isNotEmpty) 'resolvedCity': resolvedCity,
        if (p.sha256 != null && p.sha256!.isNotEmpty) 'sha256': p.sha256,
        if (p.dHash != null && p.dHash!.isNotEmpty) 'dHash': p.dHash,
      });
    }

    final trashedIds = libraryStore.trashItems
        .expand((e) => e.allPhotos)
        .map((p) => p.id)
        .where((id) => id.isNotEmpty);
    final removals = <String>{
      ...libraryStore.hiddenSearchIds,
      ...removePhotoIds,
      ...trashedIds,
    }.where((id) => id.trim().isNotEmpty).toList(growable: false);

    try {
      final raw = await _channel.invokeMethod<Object?>(
        'syncSearchIndex',
        <String, dynamic>{
          'upserts': upserts,
          'removePhotoIds': removals,
          'rebuildAll': rebuildAll,
        },
      );
      if (raw is! Map) {
        return (ok: false, indexedCount: 0, engine: 'plain');
      }
      final ok = raw['ok'] == true;
      final rawCount = raw['indexedCount'];
      final indexedCount = rawCount is num && rawCount.isFinite && rawCount >= 0
          ? rawCount.toInt()
          : upserts.length;
      final engine = raw['engine']?.toString().trim().isNotEmpty == true
          ? raw['engine'].toString().trim()
          : 'plain';
      progressNotifier.value = progressNotifier.value.copyWith(
        searchEngine: engine,
      );
      if (ok && enabledNotifier.value && !libraryStore.isStorageFrozen) {
        _queueOcr(libraryStore,entries.where((e)=>onlyPhotoId==null||e.photo.id==onlyPhotoId).map((e)=>e.photo),removals.toSet());
      }
      return (ok: ok, indexedCount: indexedCount, engine: engine);
    } on MissingPluginException {
      return (ok: false, indexedCount: 0, engine: 'plain');
    } on PlatformException {
      return (ok: false, indexedCount: 0, engine: 'plain');
    } on TypeError {
      return (ok: false, indexedCount: 0, engine: 'plain');
    }
  }

  /// 照片删除或移入暗室时立即从原生 SQLite 索引库彻底剔除。
  final _pendingOcr = <String, PhotoItem>{};
  final _ocrDone = <String,String>{};
  final _io = ScrollAwareIoScheduler.instance;
  AlbumLibraryStore? _ocrLibrary;
  bool _ocrRunning=false;
  bool _touchPaused=false;
  Timer? _ocrTimer;

  void _queueOcr(AlbumLibraryStore store,Iterable<PhotoItem> photos,Set<String> removed){
    if(_ocrLibrary!=store){
      _pendingOcr.clear();
      _ocrDone.clear();
    }
    final shaPattern=RegExp(r'^[a-fA-F0-9]{64}$');
    for(final p in photos){
      final path=p.assetPath.replaceAll('\\','/');
      if(removed.contains(p.id)||!store.isSearchablePhoto(p)||!shaPattern.hasMatch(p.sha256??'')||
          !RegExp(r'^/(?:[^/]+/)*(?:user_photos|sync_blobs/original)/[^/]+$').hasMatch(path)||
          path.split('/').contains('..')||_ocrDone[p.id]==p.sha256){continue;}
      _pendingOcr[p.id]=p;
    }
    if(_pendingOcr.isEmpty)return;
    if(_ocrLibrary==null)_io.busyListenable.addListener(_onTouch);
    _ocrLibrary=store;
    _onTouch();
  }

  void _onTouch(){
    _ocrTimer?.cancel();
    if(_io.isBusy){
      if(!_touchPaused){
        _touchPaused=true;
        unawaited(_invokeOk('pauseAnalysis'));
      }
      return;
    }
    if(!_paused&&isEnabled&&(!_ocrRunning||_touchPaused)){
      _ocrTimer=Timer(const Duration(milliseconds:500),_dispatchOcr);
    }
  }

  Future<void> _dispatchOcr() async{
    final store=_ocrLibrary;
    if(store==null||store.isStorageFrozen||_io.isBusy||_paused||!isEnabled)return;
    if(_touchPaused){
      _touchPaused=false;
      await _invokeOk('resumeAnalysis');
    }
    if(_ocrRunning||_io.isBusy||_paused||_touchPaused||!isEnabled||store.isStorageFrozen)return;
    _ocrRunning=true;
    try{
      while(_pendingOcr.isNotEmpty&&!_io.isBusy&&!_paused&&!_touchPaused&&isEnabled&&!store.isStorageFrozen&&store==_ocrLibrary){
        final id=_pendingOcr.keys.first;
        final p=_pendingOcr.remove(id)!;
        if(!store.isSearchablePhoto(p)||!store.orderedPhotoEntries.any((e)=>e.photo.id==id&&e.photo.assetPath==p.assetPath&&e.photo.sha256==p.sha256))continue;
        final raw=await _channel.invokeMethod<Object?>('analyzeOcrBatch',{'items':[
          {'photoId':id,'path':p.assetPath,'sha256':p.sha256}
        ]});
        if(raw is! Map||raw['ocrSupported']==false)break;
        final results=raw['results'];
        if(results is List&&results.any((r)=>r is Map&&r['photoId']==id&&r['skipped']==false)){
          _ocrDone[id]=p.sha256!;
        }else if(_touchPaused){
          _pendingOcr[id]=p;
        }
        if(_pendingOcr.isNotEmpty)await Future<void>.delayed(const Duration(milliseconds:120));
      }
    } on MissingPluginException {return;}
      on PlatformException {return;}
    finally{
      _ocrRunning=false;
      if(_pendingOcr.isEmpty&&!_touchPaused){
        _io.busyListenable.removeListener(_onTouch);
        _ocrLibrary=null;
      }
    }
  }

  Future<bool> removePhotosFromIndex(Iterable<String> photoIds) async {
    final ids = photoIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (ids.isEmpty) return true;
    for(final id in ids){_pendingOcr.remove(id);_ocrDone.remove(id);}
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'syncSearchIndex',
        <String, dynamic>{
          'upserts': const <Map<String, dynamic>>[],
          'removePhotoIds': ids,
          'rebuildAll': false,
        },
      );
      return raw is Map && raw['ok'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TypeError {
      return false;
    }
  }

  /// 调用原生 SQLite WAL + FTS5/FTS4/普通表中文 2-gram 毫秒级检索（支持不打字纯胶囊直筛）。
  Future<List<SearchIndexMatch>> querySearchIndex(
    String query, {
    int limit = 60,
    bool onlyWithWhisper = false,
    bool onlyWithVoice = false,
    bool onlyMutualHeart = false,
    bool onlyMotion = false,
    String? city,
  }) async {
    final cleanQuery = query.trim();
    final cleanCity = city?.trim();
    final hasFacets =
        onlyWithWhisper ||
        onlyWithVoice ||
        onlyMutualHeart ||
        onlyMotion ||
        (cleanCity != null && cleanCity.isNotEmpty);
    if (cleanQuery.isEmpty && !hasFacets) return const <SearchIndexMatch>[];
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'querySearchIndex',
        <String, dynamic>{
          'query': cleanQuery,
          'limit': limit.clamp(1, 200),
          if (hasFacets)
            'facets': <String, dynamic>{
              if (onlyWithWhisper) 'hasWhisper': true,
              if (onlyWithVoice) 'hasVoice': true,
              if (onlyMutualHeart) 'isMutualHeart': true,
              if (onlyMotion) 'isMotion': true,
              if (cleanCity != null && cleanCity.isNotEmpty) 'city': cleanCity,
            },
        },
      );
      if (raw is! Map) return const <SearchIndexMatch>[];
      final engine = raw['engine']?.toString().trim();
      if (engine != null && engine.isNotEmpty) {
        progressNotifier.value = progressNotifier.value.copyWith(
          searchEngine: engine,
        );
      }
      final rawMatches = raw['matches'];
      if (rawMatches is! List) return const <SearchIndexMatch>[];
      return List<SearchIndexMatch>.unmodifiable(
        rawMatches.map(SearchIndexMatch.fromRaw).whereType<SearchIndexMatch>(),
      );
    } on MissingPluginException {
      return const <SearchIndexMatch>[];
    } on PlatformException {
      return const <SearchIndexMatch>[];
    } on TypeError {
      return const <SearchIndexMatch>[];
    }
  }

  Future<bool> _invokeOk(String method) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(method);
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TypeError {
      return false;
    }
  }

  static List<LibraryPhotoEntry> _collectPublicActiveEntries(
    AlbumLibraryStore libraryStore,
  ) {
    final trashedIds = libraryStore.trashItems
        .expand((e) => e.allPhotos)
        .map((p) => p.id)
        .toSet();
    final result = <LibraryPhotoEntry>[];
    for (final entry in libraryStore.orderedPhotoEntries) {
      final photo = entry.photo;
      if (trashedIds.contains(photo.id)) continue;
      if (!libraryStore.isSearchablePhoto(photo)) continue;
      result.add(entry);
    }
    return result;
  }

  static String _buildSearchableAutoTagsText(PhotoItem photo) {
    final tokens = <String>{};
    for (final cat in VisionCategory.values) {
      if (photo.matchesVisionCategory(cat)) {
        tokens.add(cat.storageKey);
        tokens.add(cat.label);
        tokens.addAll(cat.keywords);
      }
    }
    for (final rawTag in photo.effectiveAutoTags) {
      tokens.add(rawTag);
    }
    return tokens.join(' ');
  }

  static bool isPublicAnalyzablePath(String path) {
    final trimmed = path.trim();
    if (!LibraryQuerySelector.isPublicSafeAssetPath(trimmed)) return false;
    final lower = trimmed.replaceAll('\\', '/').toLowerCase();
    if (lower.contains('/private_vault/') ||
        lower.contains('/vault_media/') ||
        lower.contains('/vault_thumbs/') ||
        lower.endsWith('.wyv')) {
      return false;
    }
    return true;
  }
}
