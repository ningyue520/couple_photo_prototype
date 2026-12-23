import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../models/duplicate_storage_models.dart';
import '../models/text_highlight_span.dart';
import '../models/voice_note_model.dart';
import '../utils/background_json_codec.dart';
import 'diagnostic_log_service.dart';
import 'voice_note_service.dart';

/// Stores per-photo interactions and persists them through the native channel.
class MemoryInteractionStore extends ChangeNotifier {
  MemoryInteractionStore({
    bool? useDetailedStorage,
    this.deltaCheckpointThreshold = defaultDeltaCheckpointThreshold,
  }) : _useDetailedStorage =
           useDetailedStorage ?? _resolveDefaultDetailedStorage();

  static const int currentSchemaVersion = 3;
  static const int defaultDeltaCheckpointThreshold = 16;
  static const String _storageFileName = 'memories_state.json';
  static const int _maxHeartNotifierEntries = 256;
  static const int _maxTrackedVaultTransferOpIds = 64;
  static const int _maxTrackedDuplicateMergeOpIds = 512;

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/storage',
  );

  static bool _resolveDefaultDetailedStorage() {
    if (kIsWeb) return false;
    try {
      return !Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return true;
    }
  }

  final bool _useDetailedStorage;
  final int deltaCheckpointThreshold;
  final List<Map<String, Object?>> _pendingDeltas = <Map<String, Object?>>[];
  int _uncompactedDeltaCount = 0;
  bool _requiresFullCheckpoint = false;
  bool _deltaWalUnsupported = false;

  int get uncompactedDeltaCount => _uncompactedDeltaCount;
  bool get hasUncompactedDeltas =>
      _uncompactedDeltaCount > 0 || _pendingDeltas.isNotEmpty;
  final Map<String, int> _hearts = <String, int>{};
  final Set<String> _favoritePhotoIds = <String>{};
  final Map<String, List<ExchangeDiaryEntry>> _archivedExchangeDiary = {};
  final Map<String, List<WhisperNote>> _userWhispers =
      <String, List<WhisperNote>>{};
  final Map<String, Map<String, List<TextHighlightSpan>>> _whisperHighlights =
      <String, Map<String, List<TextHighlightSpan>>>{};
  final Map<String, Set<String>> _clearedWhisperHighlightKeys =
      <String, Set<String>>{};
  final Map<String, Map<String, List<TextHighlightSpan>>>
  _normalizedWhisperHighlightsCache =
      <String, Map<String, List<TextHighlightSpan>>>{};
  final Map<String, VoiceNoteAttachment> _voiceNotes =
      <String, VoiceNoteAttachment>{};
  int _whisperSeq = 0;
  final List<String> _appliedVaultTransferOpIds = <String>[];
  final List<String> _appliedDuplicateMergeOpIds = <String>[];
  final Map<String, DuplicateMergeInteractionRecord>
      _appliedDuplicateMergeRecords =
      <String, DuplicateMergeInteractionRecord>{};
  int _interactionMutationEpoch = 0;
  final Map<String, ValueNotifier<int>> _heartNotifiers =
      <String, ValueNotifier<int>>{};
  final Map<String, ValueNotifier<int>> _photoInteractionNotifiers =
      <String, ValueNotifier<int>>{};
  final ValueNotifier<int> totalExtraHeartsNotifier = ValueNotifier<int>(0);
  final ValueNotifier<String?> lastPersistenceErrorNotifier =
      ValueNotifier<String?>(null);

  Future<void>? _loadFuture;
  Future<bool>? _writeFuture;
  Future<void>? _enterFreezeFuture;
  Timer? _debounce;
  int _version = 0;
  int _persistedVersion = 0;
  int _reloadEpoch = 0;
  int _revision = 0;
  bool _hasDiscoveredFlip = false;
  bool _isLoaded = false;
  bool _loadFailed = false;
  bool _storageFrozen = false;
  bool _pendingWriteWhileFrozen = false;
  bool _disposed = false;

  bool get hasDiscoveredFlip => _hasDiscoveredFlip;
  bool get isLoaded => _isLoaded;
  bool get loadFailed => _loadFailed;
  bool get isStorageFrozen => _storageFrozen;

  /// A dependent checkpoint can commit only after this snapshot is durable.
  bool get hasUnpersistedChanges =>
      _disposed ||
      _loadFailed ||
      _storageFrozen ||
      _persistedVersion < _version;
  int get revision => _revision;
  int get interactionRevision => _revision;

  /// 跨重启持久单调递增的互动变更版本号（用于 R5 重复合并重试前精确对账）。
  int get interactionMutationEpoch => _interactionMutationEpoch;
  String? get lastPersistenceError => lastPersistenceErrorNotifier.value;

  bool hasAppliedVaultTransferOp(String opId) {
    final trimmed = opId.trim();
    if (trimmed.isEmpty) return false;
    return _appliedVaultTransferOpIds.contains(trimmed);
  }

  void _recordAppliedVaultTransferOpId(String opId) {
    final trimmed = opId.trim();
    if (trimmed.isEmpty) return;
    _appliedVaultTransferOpIds.remove(trimmed);
    _appliedVaultTransferOpIds.add(trimmed);
    while (_appliedVaultTransferOpIds.length > _maxTrackedVaultTransferOpIds) {
      _appliedVaultTransferOpIds.removeAt(0);
    }
  }

  Future<void> clearAppliedVaultTransferOp(String opId) async {
    final trimmed = opId.trim();
    if (trimmed.isEmpty || !_appliedVaultTransferOpIds.remove(trimmed)) return;
    _scheduleWrite();
    if (!_storageFrozen) {
      await flush();
    }
  }

  /// 判断某次重复原图合并事务 [mergeOpId] 是否已确认落盘应用（防止断电重试重复计心）。
  bool hasAppliedDuplicateMergeOp(String mergeOpId) {
    final trimmed = mergeOpId.trim();
    if (trimmed.isEmpty) return false;
    return _appliedDuplicateMergeOpIds.contains(trimmed) ||
        _appliedDuplicateMergeRecords.containsKey(trimmed);
  }

  /// 查询指定 [mergeOpId] 已落盘的互动合并审计记录（含幸存者、源目标映射与互动版本）。
  DuplicateMergeInteractionRecord? duplicateMergeRecordForOp(String mergeOpId) {
    final trimmed = mergeOpId.trim();
    if (trimmed.isEmpty) return null;
    return _appliedDuplicateMergeRecords[trimmed];
  }

  /// 查询同一重复组 [groupKey] 下的全部历史互动合并审计记录（用于检测重试换幸存者等不一致情形）。
  List<DuplicateMergeInteractionRecord> duplicateMergeRecordsForGroupKey(
    String groupKey,
  ) {
    final trimmed = groupKey.trim();
    if (trimmed.isEmpty) return const <DuplicateMergeInteractionRecord>[];
    return _appliedDuplicateMergeRecords.values
        .where((rec) => rec.groupKey == trimmed)
        .toList(growable: false);
  }

  void _recordAppliedDuplicateMergeOpId(String mergeOpId) {
    final trimmed = mergeOpId.trim();
    if (trimmed.isEmpty) return;
    _appliedDuplicateMergeOpIds.remove(trimmed);
    _appliedDuplicateMergeOpIds.add(trimmed);
    while (_appliedDuplicateMergeOpIds.length > _maxTrackedDuplicateMergeOpIds) {
      final removed = _appliedDuplicateMergeOpIds.removeAt(0);
      _appliedDuplicateMergeRecords.remove(removed);
    }
  }

  void clearPersistenceError() {
    if (!_disposed) {
      lastPersistenceErrorNotifier.value = null;
    }
  }

  int extraHeartsFor(String photoId) => _hearts[photoId] ?? 0;

  /// The listenable value is the extra count, excluding initial hearts.
  ValueListenable<int> extraHeartListenableFor(String photoId) {
    final existing = _heartNotifiers.remove(photoId);
    if (existing != null) {
      _heartNotifiers[photoId] = existing;
      return existing;
    }
    if (_heartNotifiers.length >= _maxHeartNotifierEntries) {
      _evictUnusedHeartNotifiers();
    }
    final created = ValueNotifier<int>(extraHeartsFor(photoId));
    _heartNotifiers[photoId] = created;
    return created;
  }

  void _evictUnusedHeartNotifiers() {
    final staleKeys = <String>[];
    for (final entry in _heartNotifiers.entries) {
      // ignore: invalid_use_of_protected_member
      if (!entry.value.hasListeners) {
        staleKeys.add(entry.key);
      }
    }
    for (final key in staleKeys) {
      final removed = _heartNotifiers.remove(key);
      removed?.dispose();
    }
  }

  /// 单图轻量交互版本监听（心动 / 悄悄话 / 留声任一变动即递增通知，LRU 上限 256）。
  ValueListenable<int> photoInteractionListenableFor(String photoId) {
    final existing = _photoInteractionNotifiers.remove(photoId);
    if (existing != null) {
      _photoInteractionNotifiers[photoId] = existing;
      return existing;
    }
    if (_photoInteractionNotifiers.length >= _maxHeartNotifierEntries) {
      _evictUnusedPhotoInteractionNotifiers();
    }
    final created = ValueNotifier<int>(0);
    _photoInteractionNotifiers[photoId] = created;
    return created;
  }

  void _evictUnusedPhotoInteractionNotifiers() {
    final staleKeys = <String>[];
    for (final entry in _photoInteractionNotifiers.entries) {
      // ignore: invalid_use_of_protected_member
      if (!entry.value.hasListeners) {
        staleKeys.add(entry.key);
      }
    }
    for (final key in staleKeys) {
      final removed = _photoInteractionNotifiers.remove(key);
      removed?.dispose();
    }
  }

  void _bumpPhotoInteractionNotifier(String photoId) {
    if (_disposed) return;
    final notifier = _photoInteractionNotifiers[photoId];
    if (notifier != null) {
      notifier.value = notifier.value + 1;
    }
  }

  void _bumpAllPhotoInteractionNotifiers() {
    if (_disposed) return;
    for (final notifier in _photoInteractionNotifiers.values) {
      notifier.value = notifier.value + 1;
    }
  }

  Future<void> load() => _loadFuture ??= _load();

  /// 备份导出/恢复前排他冻结：取消待写防抖、截断在途重试并等待已发出的写盘完成。
  /// 并发重入复用同一个在途 Future，杜绝交叉竞态。
  Future<void> beginExclusiveStorageFreeze() {
    final inFlight = _enterFreezeFuture;
    if (inFlight != null) return inFlight;
    final future = _beginExclusiveStorageFreezeImpl();
    _enterFreezeFuture = future;
    return future.whenComplete(() {
      if (identical(_enterFreezeFuture, future)) {
        _enterFreezeFuture = null;
      }
    });
  }

  Future<void> _beginExclusiveStorageFreezeImpl() async {
    ++_reloadEpoch;
    _storageFrozen = true;
    _debounce?.cancel();
    _debounce = null;
    final inFlightWrite = _writeFuture;
    if (inFlightWrite != null) {
      try {
        await inFlightWrite;
      } catch (_) {
        // Ignore stale write failure while entering exclusive freeze.
      }
    }
  }

  void _restoreLocalFreezeStateSync() {
    if (!_storageFrozen) return;
    _storageFrozen = false;
    if (_disposed) return;
    if (_pendingWriteWhileFrozen || _persistedVersion < _version) {
      _pendingWriteWhileFrozen = false;
      _scheduleWrite(bumpVersion: false);
    }
  }

  /// 解除排他冻结；若冻结期间积累了未落盘修订，则重新调度写盘。
  Future<void> endExclusiveStorageFreeze() async {
    final inFlightEnter = _enterFreezeFuture;
    if (inFlightEnter != null) {
      try {
        await inFlightEnter;
      } catch (_) {}
    }
    _restoreLocalFreezeStateSync();
  }

  /// 离线整库恢复后从磁盘重新加载互动数据，丢弃旧内存态与待写防抖。
  Future<void> reloadFromDisk() async {
    final reloadEpoch = ++_reloadEpoch;
    _debounce?.cancel();
    _debounce = null;
    final inFlightEnter = _enterFreezeFuture;
    if (inFlightEnter != null) {
      try {
        await inFlightEnter;
      } catch (_) {}
    }
    final inFlightWrite = _writeFuture;
    if (inFlightWrite != null) {
      try {
        await inFlightWrite;
      } catch (_) {
        // Ignore stale write failure before reloading restored disk snapshot.
      }
    }
    if (reloadEpoch != _reloadEpoch) return;
    _storageFrozen = false;
    _pendingWriteWhileFrozen = false;
    _hearts.clear();
    _favoritePhotoIds.clear();
    _archivedExchangeDiary.clear();
    _userWhispers.clear();
    _whisperHighlights.clear();
    _clearedWhisperHighlightKeys.clear();
    _normalizedWhisperHighlightsCache.clear();
    _voiceNotes.clear();
    _appliedVaultTransferOpIds.clear();
    _appliedDuplicateMergeOpIds.clear();
    _appliedDuplicateMergeRecords.clear();
    _interactionMutationEpoch = 0;
    _pendingDeltas.clear();
    _uncompactedDeltaCount = 0;
    _requiresFullCheckpoint = false;
    _hasDiscoveredFlip = false;
    _version = 0;
    _persistedVersion = 0;
    _revision++;
    _isLoaded = false;
    _loadFailed = false;
    _loadFuture = null;
    if (!_disposed) {
      lastPersistenceErrorNotifier.value = null;
    }
    for (final notifier in _heartNotifiers.values) {
      notifier.value = 0;
    }
    _bumpAllPhotoInteractionNotifiers();
    _updateTotal();
    await load();
    if (reloadEpoch == _reloadEpoch && !_disposed) {
      _updateTotal();
      notifyListeners();
    }
  }

  Future<void> _load() async {
    try {
      await _read();
      _isLoaded = true;
      _loadFailed = false;
    } catch (_) {
      _isLoaded = false;
      _loadFailed = true;
      _loadFuture = null;
      rethrow;
    }
  }

  Future<String?> _invokeReadRaw() async {
    const args = <String, dynamic>{'fileName': _storageFileName};
    if (_useDetailedStorage) {
      try {
        final detailed = await _channel.invokeMethod<Object?>(
          'readDetailed',
          args,
        );
        if (detailed is Map) {
          final ok = detailed['ok'];
          final rawErrorCode = detailed['errorCode'];
          final errorCode = rawErrorCode?.toString().trim();
          final exists = detailed['exists'];
          if (ok == false && errorCode != 'not_found') {
            final resolvedCode = (errorCode != null && errorCode.isNotEmpty)
                ? errorCode
                : 'io_error';
            _recordPersistenceError(action: 'read', code: resolvedCode);
            throw FormatException('Native readDetailed failed: $resolvedCode');
          }
          if (exists == false) {
            return null;
          }
          final content = detailed['content'];
          if (exists == true && content is! String) {
            _recordPersistenceError(action: 'read', code: 'io_error');
            throw const FormatException('Missing interaction snapshot content');
          }
          return content is String ? content : null;
        }
        if (detailed is String) {
          return detailed;
        }
      } on MissingPluginException {
        // Fall through to legacy read channel below.
      }
    }
    final raw = await _channel.invokeMethod<String>('read', args);
    return raw;
  }

  Future<void> _read() async {
    try {
      var raw = await _invokeReadRaw();
      if (raw != null) {
      var decoded = await BackgroundJsonCodec.decode(raw);
      // 兼容少数早期单测仅对无参 read 返回 memories_state、对带参 read 返回 library_state 的桩实现。
      if (decoded is Map<String, dynamic> &&
          !decoded.containsKey('hearts') &&
          !decoded.containsKey('favoritePhotoIds') &&
          !decoded.containsKey('whispers') &&
          !decoded.containsKey('voiceNotes') &&
          !decoded.containsKey('hasDiscoveredFlip') &&
          decoded.containsKey('albums')) {
        final fallbackRaw = await _channel.invokeMethod<String>('read');
        if (fallbackRaw == null) return;
        raw = fallbackRaw;
        decoded = await BackgroundJsonCodec.decode(fallbackRaw);
      }
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid interaction state');
      }
      final hearts = <String, int>{};
      final whispers = <String, List<WhisperNote>>{};
      final rawHearts = decoded['hearts'];
      if (rawHearts != null && rawHearts is! Map<String, dynamic>) {
        throw const FormatException('Invalid hearts');
      }
      if (rawHearts is Map<String, dynamic>) {
        for (final entry in rawHearts.entries) {
          if (entry.value is! num || !(entry.value as num).isFinite) {
            throw const FormatException('Invalid heart count');
          }
          hearts[entry.key] = (entry.value as num).toInt();
        }
      }
      final rawWhispers = decoded['whispers'];
      if (rawWhispers != null && rawWhispers is! Map<String, dynamic>) {
        throw const FormatException('Invalid whispers');
      }
      if (rawWhispers is Map<String, dynamic>) {
        for (final entry in rawWhispers.entries) {
          if (entry.value is! List) {
            throw const FormatException('Invalid whisper list');
          }
          final notes = <WhisperNote>[];
          for (final item in entry.value as List) {
            if (item is! Map<String, dynamic>) {
              throw const FormatException('Invalid whisper');
            }
            final rawAuthor = item['author'];
            final rawText = item['text'];
            final rawTimeLabel = item['timeLabel'];
            final rawIsUserCreated = item['isUserCreated'];
            final rawNoteId = item['noteId'];
            final rawHighlights = item['highlights'];
            if ((rawAuthor != null && rawAuthor is! String) ||
                (rawText != null && rawText is! String) ||
                (rawTimeLabel != null && rawTimeLabel is! String) ||
                (rawIsUserCreated != null && rawIsUserCreated is! bool) ||
                (rawNoteId != null && rawNoteId is! String) ||
                (rawHighlights != null && rawHighlights is! List)) {
              throw const FormatException('Invalid whisper fields');
            }
            try {
              notes.add(WhisperNote.fromJson(item));
            } on TypeError {
              throw const FormatException('Invalid whisper fields');
            }
          }
          whispers[entry.key] = notes;
        }
      }
      final flip = decoded['hasDiscoveredFlip'];
      if (flip != null && flip is! bool) {
        throw const FormatException('Invalid flip state');
      }
      final rawFavoritePhotoIds = decoded['favoritePhotoIds'];
      if (rawFavoritePhotoIds != null &&
          (rawFavoritePhotoIds is! List ||
              rawFavoritePhotoIds.any((item) => item is! String))) {
        throw const FormatException('Invalid favoritePhotoIds');
      }
      final rawAppliedOps = decoded['appliedVaultTransferOpIds'];
      if (rawAppliedOps != null &&
          (rawAppliedOps is! List ||
              rawAppliedOps.any((item) => item is! String))) {
        throw const FormatException('Invalid appliedVaultTransferOpIds');
      }
      final rawAppliedMergeOps = decoded['appliedDuplicateMergeOpIds'];
      if (rawAppliedMergeOps != null &&
          (rawAppliedMergeOps is! List ||
              rawAppliedMergeOps.any((item) => item is! String))) {
        throw const FormatException('Invalid appliedDuplicateMergeOpIds');
      }
      final parsedVoiceNotes = <String, VoiceNoteAttachment>{};
      final rawVoiceNotes = decoded['voiceNotes'];
      if (rawVoiceNotes != null && rawVoiceNotes is! Map) {
        throw const FormatException('Invalid voiceNotes');
      }
      if (rawVoiceNotes is Map) {
        for (final entry in rawVoiceNotes.entries) {
          final photoId = entry.key?.toString().trim() ?? '';
          if (photoId.isEmpty) continue;
          final parsed = VoiceNoteAttachment.fromJson(entry.value);
          if (parsed != null) {
            parsedVoiceNotes[photoId] = parsed;
          }
        }
      }
      final parsedWhisperHighlights =
          <String, Map<String, List<TextHighlightSpan>>>{};
      final rawWhisperHighlights = decoded['whisperHighlights'];
      if (rawWhisperHighlights is Map) {
        for (final photoEntry in rawWhisperHighlights.entries) {
          final photoId = photoEntry.key?.toString().trim() ?? '';
          final noteMap = photoEntry.value;
          if (photoId.isEmpty || noteMap is! Map) continue;
          final parsedNotes = <String, List<TextHighlightSpan>>{};
          for (final noteEntry in noteMap.entries) {
            final noteKey = noteEntry.key?.toString() ?? '';
            if (noteKey.isEmpty) continue;
            final spans = TextHighlightSpan.parseList(noteEntry.value);
            if (spans.isNotEmpty) {
              parsedNotes[noteKey] = spans;
            }
          }
          if (parsedNotes.isNotEmpty) {
            parsedWhisperHighlights[photoId] = parsedNotes;
          }
        }
      }
      final parsedClearedKeys = <String, Set<String>>{};
      final rawClearedKeys = decoded['clearedWhisperHighlightKeys'];
      if (rawClearedKeys is Map) {
        for (final photoEntry in rawClearedKeys.entries) {
          final photoId = photoEntry.key?.toString().trim() ?? '';
          final keyList = photoEntry.value;
          if (photoId.isEmpty || keyList is! List) continue;
          final keys = <String>{};
          for (final item in keyList) {
            if (item is String && item.isNotEmpty) {
              keys.add(item);
            }
          }
          if (keys.isNotEmpty) {
            parsedClearedKeys[photoId] = keys;
          }
        }
      }
      for (final entry in hearts.entries) {
        _hearts[entry.key] = entry.value + extraHeartsFor(entry.key);
      }
      if (rawFavoritePhotoIds is List) {
        for (final rawId in rawFavoritePhotoIds.cast<String>()) {
          final cleanId = rawId.trim();
          if (cleanId.isNotEmpty) {
            _favoritePhotoIds.add(cleanId);
          }
        }
      }
      for (final entry in whispers.entries) {
        _userWhispers[entry.key] = [
          ...entry.value,
          ...?_userWhispers[entry.key],
        ];
      }
      for (final entry in parsedClearedKeys.entries) {
        final memHighlights = _whisperHighlights[entry.key];
        final target = _clearedWhisperHighlightKeys.putIfAbsent(
          entry.key,
          () => <String>{},
        );
        for (final k in entry.value) {
          if (memHighlights == null || !memHighlights.containsKey(k)) {
            target.add(k);
          }
        }
        if (target.isEmpty) {
          _clearedWhisperHighlightKeys.remove(entry.key);
        }
        _normalizedWhisperHighlightsCache.remove(entry.key);
      }
      for (final entry in parsedWhisperHighlights.entries) {
        final cleared = _clearedWhisperHighlightKeys[entry.key];
        final target = _whisperHighlights.putIfAbsent(
          entry.key,
          () => <String, List<TextHighlightSpan>>{},
        );
        for (final noteEntry in entry.value.entries) {
          // 严守冷启读盘竞态：若用户在读盘完成前已主动清空该条高亮，绝不从磁盘复活旧高亮。
          if (cleared != null && cleared.contains(noteEntry.key)) continue;
          target.putIfAbsent(noteEntry.key, () => noteEntry.value);
        }
        if (target.isEmpty) {
          _whisperHighlights.remove(entry.key);
        }
        _normalizedWhisperHighlightsCache.remove(entry.key);
      }
      for (final entry in parsedVoiceNotes.entries) {
        _voiceNotes.putIfAbsent(entry.key, () => entry.value);
      }
      if (rawAppliedOps is List) {
        final mergedOps = <String>[];
        for (final op in rawAppliedOps.cast<String>()) {
          final trimmed = op.trim();
          if (trimmed.isNotEmpty && !mergedOps.contains(trimmed)) {
            mergedOps.add(trimmed);
          }
        }
        for (final op in _appliedVaultTransferOpIds) {
          if (!mergedOps.contains(op)) {
            mergedOps.add(op);
          }
        }
        if (mergedOps.length > _maxTrackedVaultTransferOpIds) {
          mergedOps.removeRange(
            0,
            mergedOps.length - _maxTrackedVaultTransferOpIds,
          );
        }
        _appliedVaultTransferOpIds
          ..clear()
          ..addAll(mergedOps);
      }
      if (rawAppliedMergeOps is List) {
        final mergedMergeOps = <String>[];
        for (final op in rawAppliedMergeOps.cast<String>()) {
          final trimmed = op.trim();
          if (trimmed.isNotEmpty && !mergedMergeOps.contains(trimmed)) {
            mergedMergeOps.add(trimmed);
          }
        }
        for (final op in _appliedDuplicateMergeOpIds) {
          if (!mergedMergeOps.contains(op)) {
            mergedMergeOps.add(op);
          }
        }
        if (mergedMergeOps.length > _maxTrackedDuplicateMergeOpIds) {
          mergedMergeOps.removeRange(
            0,
            mergedMergeOps.length - _maxTrackedDuplicateMergeOpIds,
          );
        }
        _appliedDuplicateMergeOpIds
          ..clear()
          ..addAll(mergedMergeOps);
      }
      final rawAppliedMergeRecords = decoded['appliedDuplicateMergeRecords'];
      if (rawAppliedMergeRecords is List) {
        for (final item in rawAppliedMergeRecords) {
          final rec = DuplicateMergeInteractionRecord.tryFromJson(item);
          if (rec != null) {
            _appliedDuplicateMergeRecords[rec.mergeOpId] = rec;
            if (!_appliedDuplicateMergeOpIds.contains(rec.mergeOpId)) {
              _appliedDuplicateMergeOpIds.add(rec.mergeOpId);
            }
          }
        }
      }
      final rawEpoch = decoded['interactionMutationEpoch'];
      if (rawEpoch is num && rawEpoch.toInt() > _interactionMutationEpoch) {
        _interactionMutationEpoch = rawEpoch.toInt();
      }
      // Peer copies share an entry ID but belong to different photos.
      final history = decoded['archivedExchangeDiary'];
      if (history is List) {
        final entries = <(String, String), ExchangeDiaryEntry>{};
        for (final item in history.whereType<Map<String, dynamic>>()) {
          final entry = ExchangeDiaryEntry.fromJson(item);
          if (entry.photoId.isNotEmpty && entry.entryId.isNotEmpty) {
            entries[(entry.photoId, entry.entryId)] = entry;
          }
        }
        for (final entry in entries.values) {
          _archivedExchangeDiary.putIfAbsent(entry.photoId, () => []).add(entry);
        }
      }
      _hasDiscoveredFlip =
          _hasDiscoveredFlip || decoded['hasDiscoveredFlip'] == true;
      }
      await _replayPersistedDeltasOnLoad();
      _revision++;
      if (!_disposed) {
        lastPersistenceErrorNotifier.value = null;
        for (final entry in _heartNotifiers.entries) {
          entry.value.value = extraHeartsFor(entry.key);
        }
        _bumpAllPhotoInteractionNotifiers();
        _updateTotal();
        notifyListeners();
      }
    } on MissingPluginException {
      // The store remains usable in memory without a native plugin.
    }
  }

  int heartCountFor(PhotoItem photo) =>
      photo.initialHearts + extraHeartsFor(photo.id);

  int totalHearts(AlbumModel album) {
    var total = 0;
    for (final photo in album.photos) {
      total += heartCountFor(photo);
    }
    return total;
  }

  /// 为悄悄话生成老格式兼容映射键（兼容老数据与预设悄悄话）。
  static String legacyWhisperNoteKey(WhisperNote note) =>
      '${note.isUserCreated ? 'u' : 'p'}|${note.author}|${note.timeLabel}|${note.text}';

  /// 为悄悄话生成稳定的持久化映射键（优先使用唯一 `noteId` 杜绝同分钟重名碰撞，老数据与预设悄悄话兼容回落传统键）。
  static String whisperNoteKey(WhisperNote note) {
    final cleanNoteId = note.noteId.trim();
    if (cleanNoteId.isNotEmpty) {
      return 'id|$cleanNoteId';
    }
    return legacyWhisperNoteKey(note);
  }

  /// 根据稳定 `noteId` 查找指定照片下的用户自建悄悄话（供双人 `diaryHighlightUpdate` 精确镜像回写）。
  WhisperNote? findUserWhisperByNoteId(String photoId, String noteId) {
    final cleanPhotoId = photoId.trim();
    final cleanNoteId = noteId.trim();
    if (cleanPhotoId.isEmpty || cleanNoteId.isEmpty) return null;
    final list = _userWhispers[cleanPhotoId];
    if (list == null || list.isEmpty) return null;
    for (final note in list) {
      if (note.noteId.trim() == cleanNoteId) {
        return note;
      }
    }
    return null;
  }

  /// 按 `noteId` 精确同步某条悄悄话的高亮（供 `CoupleLibraryBridge` 收到远端 `diaryHighlightUpdate` 镜像回写）。
  bool updateWhisperHighlightsByNoteId({
    required String photoId,
    required String noteId,
    required List<TextHighlightSpan> highlights,
  }) {
    photoId = _writePhotoId(photoId);
    final target = findUserWhisperByNoteId(photoId, noteId);
    if (target == null) return false;
    updateWhisperHighlights(
      photoId: photoId,
      note: target,
      highlights: highlights,
    );
    return true;
  }

  /// 查询指定照片某条悄悄话的莫兰迪选字高亮区间（兼容预设悄悄话、老数据与显式清空墓碑）。
  ///
  /// 返回按完整字素簇边界预规范化的缓存不可变列表引用，确保高频 `build()` 零重复分配与归一化。
  List<TextHighlightSpan> whisperHighlightsFor(
    String photoId,
    WhisperNote note,
  ) {
    final cleanId = photoId.trim();
    if (cleanId.isEmpty || note.text.isEmpty) {
      return const <TextHighlightSpan>[];
    }
    final noteKey = whisperNoteKey(note);
    final cached = _normalizedWhisperHighlightsCache[cleanId]?[noteKey];
    if (cached != null) {
      return cached;
    }
    final cleared = _clearedWhisperHighlightKeys[cleanId];
    if (cleared != null && cleared.contains(noteKey)) {
      _normalizedWhisperHighlightsCache.putIfAbsent(
        cleanId,
        () => <String, List<TextHighlightSpan>>{},
      )[noteKey] = const <TextHighlightSpan>[];
      return const <TextHighlightSpan>[];
    }
    final storedBucket = _whisperHighlights[cleanId];
    var stored = storedBucket?[noteKey];
    var resolvedKey = noteKey;
    if (stored == null && note.noteId.trim().isNotEmpty) {
      final legacyKey = legacyWhisperNoteKey(note);
      if (cleared == null || !cleared.contains(legacyKey)) {
        final legacyStored = storedBucket?[legacyKey];
        if (legacyStored != null) {
          stored = legacyStored;
          resolvedKey = legacyKey;
        }
      }
    }
    if (stored != null) {
      final normalized = TextHighlightSpan.normalizeForText(stored, note.text);
      _whisperHighlights[cleanId]![resolvedKey] = normalized;
      _normalizedWhisperHighlightsCache.putIfAbsent(
        cleanId,
        () => <String, List<TextHighlightSpan>>{},
      )[noteKey] = normalized;
      return normalized;
    }
    if (note.highlights.isEmpty) {
      return const <TextHighlightSpan>[];
    }
    final normalized = TextHighlightSpan.normalizeForText(
      note.highlights,
      note.text,
    );
    _normalizedWhisperHighlightsCache.putIfAbsent(
      cleanId,
      () => <String, List<TextHighlightSpan>>{},
    )[noteKey] = normalized;
    return normalized;
  }

  /// 更新指定照片某条悄悄话的莫兰迪选字高亮，递增 `interactionRevision`、通知监听并安全落盘。
  void updateWhisperHighlights({
    required String photoId,
    required WhisperNote note,
    required List<TextHighlightSpan> highlights,
  }) {
    photoId = _writePhotoId(photoId);
    final cleanId = photoId.trim();
    if (cleanId.isEmpty || note.text.isEmpty) return;
    final normalized = TextHighlightSpan.normalizeForText(
      highlights,
      note.text,
    );
    final noteKey = whisperNoteKey(note);
    final alreadyCleared =
        _clearedWhisperHighlightKeys[cleanId]?.contains(noteKey) == true;
    final current = whisperHighlightsFor(cleanId, note);
    if (listEquals(current, normalized) &&
        (normalized.isNotEmpty || alreadyCleared)) {
      return;
    }

    final hasUniqueId = note.noteId.trim().isNotEmpty;
    if (normalized.isEmpty) {
      final bucket = _whisperHighlights[cleanId];
      bucket?.remove(noteKey);
      if (hasUniqueId) {
        final legacyKey = legacyWhisperNoteKey(note);
        if (legacyKey != noteKey) {
          bucket?.remove(legacyKey);
        }
      }
      if (bucket != null && bucket.isEmpty) {
        _whisperHighlights.remove(cleanId);
      }
      // 写入显式清空墓碑：防止预设自带高亮或冷启读盘把刚擦除的高亮僵尸复活。
      _clearedWhisperHighlightKeys
          .putIfAbsent(cleanId, () => <String>{})
          .add(noteKey);
      _normalizedWhisperHighlightsCache.putIfAbsent(
        cleanId,
        () => <String, List<TextHighlightSpan>>{},
      )[noteKey] = const <TextHighlightSpan>[];
    } else {
      final clearedBucket = _clearedWhisperHighlightKeys[cleanId];
      clearedBucket?.remove(noteKey);
      if (clearedBucket != null && clearedBucket.isEmpty) {
        _clearedWhisperHighlightKeys.remove(cleanId);
      }
      _whisperHighlights.putIfAbsent(
        cleanId,
        () => <String, List<TextHighlightSpan>>{},
      )[noteKey] = normalized;
      _normalizedWhisperHighlightsCache.putIfAbsent(
        cleanId,
        () => <String, List<TextHighlightSpan>>{},
      )[noteKey] = normalized;
    }

    if (note.isUserCreated) {
      final list = _userWhispers[cleanId];
      if (list != null) {
        for (var i = 0; i < list.length; i++) {
          final candidate = list[i];
          final matched = hasUniqueId
              ? candidate.noteId.trim() == note.noteId.trim()
              : (candidate.noteId.trim().isEmpty &&
                    candidate.author == note.author &&
                    candidate.text == note.text &&
                    candidate.timeLabel == note.timeLabel &&
                    candidate.isUserCreated == note.isUserCreated);
          if (matched) {
            list[i] = candidate.copyWith(highlights: normalized);
            if (hasUniqueId) break;
          }
        }
      }
    }

    _bumpPhotoInteractionNotifier(cleanId);
    _scheduleWrite();
    if (!_disposed) {
      notifyListeners();
    }
  }

  List<WhisperNote> whispersFor(PhotoItem photo) {
    final all = <WhisperNote>[
      ...photo.presetWhispers,
      ...(_userWhispers[photo.id] ?? const <WhisperNote>[]),
    ];
    final storedMap = _whisperHighlights[photo.id];
    final clearedSet = _clearedWhisperHighlightKeys[photo.id];
    if ((storedMap == null || storedMap.isEmpty) &&
        (clearedSet == null || clearedSet.isEmpty)) {
      return all;
    }
    return all
        .map((note) {
          final key = whisperNoteKey(note);
          final legacyKey = note.noteId.trim().isNotEmpty
              ? legacyWhisperNoteKey(note)
              : key;
          final touched =
              (storedMap != null &&
                  (storedMap.containsKey(key) ||
                      storedMap.containsKey(legacyKey))) ||
              (clearedSet != null && clearedSet.contains(key));
          if (!touched) return note;
          final normalized = whisperHighlightsFor(photo.id, note);
          return identical(note.highlights, normalized) ||
                  listEquals(note.highlights, normalized)
              ? note
              : note.copyWith(highlights: normalized);
        })
        .toList(growable: false);
  }

  Iterable<WhisperNote> userWhispersFor(String photoId) sync* {
    yield* _userWhispers[photoId] ?? const <WhisperNote>[];
  }

  VoiceNoteAttachment? voiceNoteFor(String photoId) => _voiceNotes[photoId];

  bool hasVoiceNote(String photoId) => _voiceNotes.containsKey(photoId);

  Map<String, VoiceNoteAttachment> get voiceNotesSnapshot =>
      Map<String, VoiceNoteAttachment>.unmodifiable(_voiceNotes);

  Set<String> get allVoiceFileNames => Set<String>.unmodifiable(
    <String>{
      ..._voiceNotes.values.map((note) => note.voiceFileName),
      for (final entries in _archivedExchangeDiary.values)
        for (final entry in entries)
          if (entry.hasVoiceNote) entry.voiceBlobHash,
    },
  );

  List<ExchangeDiaryEntry> archivedExchangeDiaryFor(String photoId) =>
      List.unmodifiable(_archivedExchangeDiary[photoId] ?? const <ExchangeDiaryEntry>[]);

  /// 本地持久化布尔收藏集合只读快照。
  Set<String> get favoritePhotoIds => Set<String>.unmodifiable(_favoritePhotoIds);

  /// 查询指定照片是否已收藏（单人离线与双人共管均可 0 延迟读取）。
  bool isFavorite(String photoId) {
    final cleanId = photoId.trim();
    if (cleanId.isEmpty) return false;
    return _favoritePhotoIds.contains(cleanId);
  }

  /// 设定指定照片的本地持久化布尔收藏状态。
  void setFavorite(String photoId, bool liked) {
    photoId = _writePhotoId(photoId);
    final cleanId = photoId.trim();
    if (cleanId.isEmpty) return;
    _favoritesEditedDuringMerge?.add(cleanId);
    final changed = liked
        ? _favoritePhotoIds.add(cleanId)
        : _favoritePhotoIds.remove(cleanId);
    if (!changed) return;
    _bumpPhotoInteractionNotifier(cleanId);
    if (!_disposed) {
      notifyListeners();
    }
    _enqueueDelta(<String, Object?>{'op': 'fav', 'p': cleanId, 'v': liked});
    _scheduleWrite(deltaOnly: true);
  }

  /// 切换指定照片的本地持久化布尔收藏状态，返回切换后的最新状态。
  bool toggleFavorite(String photoId) {
    photoId = _writePhotoId(photoId);
    final cleanId = photoId.trim();
    if (cleanId.isEmpty) return false;
    final nextLiked = !_favoritePhotoIds.contains(cleanId);
    setFavorite(cleanId, nextLiked);
    return nextLiked;
  }

  /// 精选判定：已收藏、有额外心动、用户悄悄话或离线留声的照片均为「精选」。
  bool isFeaturedPhoto(String photoId) =>
      isFavorite(photoId) ||
      extraHeartsFor(photoId) > 0 ||
      userWhispersFor(photoId).isNotEmpty ||
      hasVoiceNote(photoId);

  /// 外部模块注册的语音文件引用提供者（如双人交换日记、时光胶囊引用的语音文件名），
  /// 用于在单槽 `setVoiceNote` 覆写或 `removeVoiceNote` 时避免误删仍被引用的历史/伴侣语音文件。
  Set<String> Function()? externalReferencedVoiceFileNamesProvider;

  bool Function()? canReadExternalVoiceReferences;

  /// Defer deletion to a later orphan scan if persistence or reference reads fail.
  Future<void> _releaseVoiceFilesAfterCommit(
    Set<String> candidates, {
    Set<String>? extraReferenced,
  }) async {
    final epoch = _reloadEpoch;
    if (_disposed || _storageFrozen || _loadFailed) return;
    try {
      await flush(forceFullCheckpoint: true);
      if (epoch != _reloadEpoch ||
          !_isLoaded ||
          hasUnpersistedChanges ||
          lastPersistenceError != null ||
          canReadExternalVoiceReferences?.call() == false) {
        return;
      }
      final referenced = <String>{
        ...allVoiceFileNames,
        ...?externalReferencedVoiceFileNamesProvider?.call(),
        ...?extraReferenced,
      };
      for (final name in candidates) {
        unawaited(
          VoiceNoteService.instance.deleteVoiceFileIfUnreferenced(
            name,
            referencedFileNames: referenced,
          ),
        );
      }
    } catch (_) {
      // A missing reference source must never be treated as an empty one.
      return;
    }
  }

  /// 为指定照片挂载或替换离线留声附件，并在旧语音文件无其他引用时异步安全清理。
  void setVoiceNote(String photoId, VoiceNoteAttachment note) {
    photoId = _writePhotoId(photoId);
    final cleanId = photoId.trim();
    if (cleanId.isEmpty ||
        !VoiceNoteAttachment.isValidFileName(note.voiceFileName)) {
      return;
    }
    final previous = _voiceNotes[cleanId];
    if (previous == note) return;
    _voiceNotes[cleanId] = note;
    _bumpPhotoInteractionNotifier(cleanId);
    if (!_disposed) {
      notifyListeners();
    }
    _scheduleWrite();
    if (previous != null && previous.voiceFileName != note.voiceFileName) {
      unawaited(_releaseVoiceFilesAfterCommit({previous.voiceFileName}));
    }
  }

  /// 移除指定照片的留声附件，返回被移除的附件对象并在无引用时异步清理本地文件。
  VoiceNoteAttachment? removeVoiceNote(
    String photoId, {
    bool deleteFileIfUnreferenced = true,
    Set<String>? externalReferencedVoiceFileNames,
  }) {
    photoId = _writePhotoId(photoId);
    final removed = _voiceNotes.remove(photoId);
    if (removed == null) return null;
    _bumpPhotoInteractionNotifier(photoId);
    if (!_disposed) {
      notifyListeners();
    }
    _scheduleWrite();
    if (deleteFileIfUnreferenced) {
      unawaited(
        _releaseVoiceFilesAfterCommit(
          {removed.voiceFileName},
          extraReferenced: externalReferencedVoiceFileNames,
        ),
      );
    }
    return removed;
  }

  void addHeart(String photoId) {
    addHearts(photoId);
    notifyListeners();
  }

  void addHearts(String photoId, {int count = 1}) {
    photoId = _writePhotoId(photoId);
    if (count <= 0) return;
    final nextVal = extraHeartsFor(photoId) + count;
    _hearts[photoId] = nextVal;
    _heartNotifiers[photoId]?.value = nextVal;
    _bumpPhotoInteractionNotifier(photoId);
    _updateTotal();
    _enqueueDelta(<String, Object?>{'op': 'heart', 'p': photoId, 'v': nextVal});
    _scheduleWrite(deltaOnly: true);
  }

  /// 按确定性目标值同步照片额外心动数（用于双人 `dualHeartToggle` 幂等回放与取消心动，绝不虚增）。
  void setExtraHearts(String photoId, int count) {
    photoId = _writePhotoId(photoId);
    final cleanId = photoId.trim();
    if (cleanId.isEmpty) return;
    final clamped = count < 0 ? 0 : count;
    final current = extraHeartsFor(cleanId);
    if (current == clamped) return;
    if (clamped == 0) {
      _hearts.remove(cleanId);
    } else {
      _hearts[cleanId] = clamped;
    }
    _heartNotifiers[cleanId]?.value = clamped;
    _bumpPhotoInteractionNotifier(cleanId);
    _updateTotal();
    if (!_disposed) {
      notifyListeners();
    }
    _enqueueDelta(<String, Object?>{'op': 'heart', 'p': cleanId, 'v': clamped});
    _scheduleWrite(deltaOnly: true);
  }

  void markFlipDiscovered() {
    if (_hasDiscoveredFlip) return;
    _hasDiscoveredFlip = true;
    notifyListeners();
    _enqueueDelta(const <String, Object?>{'op': 'flip', 'v': true});
    _scheduleWrite(deltaOnly: true);
  }

  void addWhisper({
    required String photoId,
    required String author,
    required String text,
    String? noteId,
    List<TextHighlightSpan> highlights = const <TextHighlightSpan>[],
  }) {
    photoId = _writePhotoId(photoId);
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final resolvedNoteId = (noteId != null && noteId.trim().isNotEmpty)
        ? noteId.trim()
        : 'w_${now.millisecondsSinceEpoch}_${++_whisperSeq}';
    final normalizedHighlights = highlights.isEmpty
        ? const <TextHighlightSpan>[]
        : TextHighlightSpan.normalizeForText(highlights, trimmed);
    final note = WhisperNote(
      author: author,
      text: trimmed,
      timeLabel: '$hh:$mm',
      isUserCreated: true,
      noteId: resolvedNoteId,
      highlights: normalizedHighlights,
    );
    _userWhispers.putIfAbsent(photoId, () => <WhisperNote>[]).add(note);
    if (normalizedHighlights.isNotEmpty) {
      final key = whisperNoteKey(note);
      _clearedWhisperHighlightKeys[photoId]?.remove(key);
      _whisperHighlights.putIfAbsent(
        photoId,
        () => <String, List<TextHighlightSpan>>{},
      )[key] = normalizedHighlights;
      _normalizedWhisperHighlightsCache.putIfAbsent(
        photoId,
        () => <String, List<TextHighlightSpan>>{},
      )[key] = normalizedHighlights;
    }
    _bumpPhotoInteractionNotifier(photoId);
    notifyListeners();
    _scheduleWrite();
  }

  void _updateTotal() {
    totalExtraHeartsNotifier.value = _hearts.values.fold<int>(
      0,
      (total, count) => total + count,
    );
  }

  /// 清理已确认删除照片的孤儿心动、悄悄话、留声与局部计数监听。
  bool removePhotoInteractions(
    Iterable<String> photoIds, {
    bool deleteUnreferencedVoiceFiles = true,
  }) {
    var changed = false;
    final removedVoiceFileNames = <String>{};
    for (final photoId in photoIds) {
      if (_hearts.remove(photoId) != null) {
        changed = true;
      }
      if (_favoritePhotoIds.remove(photoId)) {
        changed = true;
      }
      if (_userWhispers.remove(photoId) != null) {
        changed = true;
      }
      if (_whisperHighlights.remove(photoId) != null) {
        changed = true;
      }
      if (_clearedWhisperHighlightKeys.remove(photoId) != null) {
        changed = true;
      }
      _normalizedWhisperHighlightsCache.remove(photoId);
      final removedVoice = _voiceNotes.remove(photoId);
      if (removedVoice != null) {
        changed = true;
        removedVoiceFileNames.add(removedVoice.voiceFileName);
      }
      final removedHistory = _archivedExchangeDiary.remove(photoId);
      if (removedHistory != null) {
        changed = true;
        removedVoiceFileNames.addAll(removedHistory.where((entry) => entry.hasVoiceNote).map((entry) => entry.voiceBlobHash));
      }
      final notifier = _heartNotifiers.remove(photoId);
      if (notifier != null) {
        notifier.value = 0;
        // ignore: invalid_use_of_protected_member
        if (!notifier.hasListeners) {
          notifier.dispose();
        }
      }
      final interactionNotifier = _photoInteractionNotifiers[photoId];
      if (interactionNotifier != null) {
        interactionNotifier.value = interactionNotifier.value + 1;
        // ignore: invalid_use_of_protected_member
        if (!interactionNotifier.hasListeners) {
          _photoInteractionNotifiers.remove(photoId)?.dispose();
        }
      }
    }
    if (!changed) return false;
    _updateTotal();
    if (!_disposed) {
      notifyListeners();
    }
    _scheduleWrite();
    if (deleteUnreferencedVoiceFiles && removedVoiceFileNames.isNotEmpty) {
      unawaited(_releaseVoiceFilesAfterCommit(removedVoiceFileNames));
    }
    return true;
  }

  /// 清理已删除照片的互动与留声记录，并返回被移除的语音文件名集合供调用方对账。
  Set<String> pruneForRemovedPhotos(
    Iterable<String> photoIds, {
    bool deleteUnreferencedVoiceFiles = true,
  }) {
    final idList = photoIds.toList(growable: false);
    if (idList.isEmpty) return const <String>{};
    final removedVoiceNames = <String>{};
    for (final id in idList) {
      removedVoiceNames.addAll(archivedExchangeDiaryFor(id).where((entry) => entry.hasVoiceNote).map((entry) => entry.voiceBlobHash));
      final voice = _voiceNotes[id];
      if (voice != null) {
        removedVoiceNames.add(voice.voiceFileName);
      }
    }
    removePhotoInteractions(
      idList,
      deleteUnreferencedVoiceFiles: deleteUnreferencedVoiceFiles,
    );
    return Set<String>.unmodifiable(removedVoiceNames);
  }

  /// 依据当前全库有效照片 ID 对账清理历史遗留孤儿互动数据。
  bool purgeMissingPhotoIds(Set<String> activePhotoIds) {
    final orphanIds = _collectOrphanIds(activePhotoIds);
    if (orphanIds.isEmpty) return false;
    return removePhotoInteractions(orphanIds);
  }

  Set<String> _collectOrphanIds(Set<String> validPhotoIds) => <String>{
    for (final id in _hearts.keys)
      if (!validPhotoIds.contains(id)) id,
    for (final id in _favoritePhotoIds)
      if (!validPhotoIds.contains(id)) id,
    for (final id in _userWhispers.keys)
      if (!validPhotoIds.contains(id)) id,
    for (final id in _whisperHighlights.keys)
      if (!validPhotoIds.contains(id)) id,
    for (final id in _clearedWhisperHighlightKeys.keys)
      if (!validPhotoIds.contains(id)) id,
    for (final id in _voiceNotes.keys)
      if (!validPhotoIds.contains(id)) id,
    for (final id in _archivedExchangeDiary.keys)
      if (!validPhotoIds.contains(id)) id,
  };

  /// 冷启动对账：依据包含公开图库与 30 天回收站的 [validPhotoIds] 清理孤儿互动并落盘。
  Future<int> reconcileOrphans(Set<String> validPhotoIds) async {
    await load();
    if (_disposed || _storageFrozen) return 0;
    final orphanIds = _collectOrphanIds(validPhotoIds);
    if (orphanIds.isEmpty) return 0;
    removePhotoInteractions(orphanIds);
    await flush();
    return orphanIds.length;
  }

  /// 只读采集指定照片的心动、悄悄话与留声快照（不修改公开互动库），供暗室移入第 1 步先写入暗室加密态。
  Map<String, dynamic> snapshotInteractions(List<String> photoIds) {
    if (photoIds.isEmpty) {
      return const <String, dynamic>{
        'hearts': <String, int>{},
        'whispers': <String, List<Map<String, dynamic>>>{},
      };
    }
    final uniqueIds = photoIds.toSet();
    final exportedHearts = <String, int>{};
    final exportedFavorites = <String>[];
    final exportedWhispers = <String, List<Map<String, dynamic>>>{};
    final exportedWhisperHighlights =
        <String, Map<String, List<Map<String, dynamic>>>>{};
    final exportedVoiceNotes = <String, Map<String, dynamic>>{};
    final exportedExchangeHistory = <Map<String, dynamic>>[];
    for (final id in uniqueIds) {
      exportedExchangeHistory.addAll(archivedExchangeDiaryFor(id).map((entry) => entry.toJson()));
      final count = _hearts[id];
      if (count != null && count > 0) {
        exportedHearts[id] = count;
      }
      if (_favoritePhotoIds.contains(id)) {
        exportedFavorites.add(id);
      }
      final notes = _userWhispers[id];
      if (notes != null && notes.isNotEmpty) {
        exportedWhispers[id] = notes
            .map((note) => note.toJson())
            .toList(growable: false);
      }
      final highlightsByNote = _whisperHighlights[id];
      if (highlightsByNote != null && highlightsByNote.isNotEmpty) {
        final serialized = <String, List<Map<String, dynamic>>>{};
        for (final entry in highlightsByNote.entries) {
          if (entry.value.isNotEmpty) {
            serialized[entry.key] = entry.value
                .map((s) => s.toJson())
                .toList(growable: false);
          }
        }
        if (serialized.isNotEmpty) {
          exportedWhisperHighlights[id] = serialized;
        }
      }
      final voice = _voiceNotes[id];
      if (voice != null) {
        exportedVoiceNotes[id] = voice.toJson();
      }
    }
    return <String, dynamic>{
      'hearts': exportedHearts,
      if (exportedFavorites.isNotEmpty) 'favoritePhotoIds': exportedFavorites,
      'whispers': exportedWhispers,
      if (exportedWhisperHighlights.isNotEmpty)
        'whisperHighlights': exportedWhisperHighlights,
      if (exportedVoiceNotes.isNotEmpty) 'voiceNotes': exportedVoiceNotes,
      if (exportedExchangeHistory.isNotEmpty) 'archivedExchangeDiary': exportedExchangeHistory,
    };
  }

  /// 按 photoId 幂等持久化移除公开互动记录：
  /// 若目标照片已无公开互动则直接成功返回；若有删除则必须确认落盘，失败回滚内存并抛错。
  Future<void> removeInteractionsForPhotoIds(
    List<String> photoIds, {
    bool deleteUnreferencedVoiceFiles = false,
  }) async {
    if (photoIds.isEmpty) return;
    final uniqueIds = photoIds.toSet();
    final backupExchangeHistory = <String, List<ExchangeDiaryEntry>>{
      for (final id in uniqueIds) id: ?_archivedExchangeDiary[id],
    };
    final backupHearts = <String, int>{};
    final backupFavorites = <String>{};
    final backupWhispers = <String, List<WhisperNote>>{};
    final backupWhisperHighlights =
        <String, Map<String, List<TextHighlightSpan>>>{};
    final backupClearedKeys = <String, Set<String>>{};
    final backupVoiceNotes = <String, VoiceNoteAttachment>{};
    for (final id in uniqueIds) {
      final count = _hearts[id];
      if (count != null) {
        backupHearts[id] = count;
      }
      if (_favoritePhotoIds.contains(id)) {
        backupFavorites.add(id);
      }
      final notes = _userWhispers[id];
      if (notes != null) {
        backupWhispers[id] = List<WhisperNote>.of(notes);
      }
      final highlights = _whisperHighlights[id];
      if (highlights != null) {
        backupWhisperHighlights[id] = <String, List<TextHighlightSpan>>{
          for (final e in highlights.entries)
            e.key: List<TextHighlightSpan>.of(e.value),
        };
      }
      final cleared = _clearedWhisperHighlightKeys[id];
      if (cleared != null) {
        backupClearedKeys[id] = Set<String>.of(cleared);
      }
      final voice = _voiceNotes[id];
      if (voice != null) {
        backupVoiceNotes[id] = voice;
      }
    }
    if (backupHearts.isEmpty &&
        backupFavorites.isEmpty &&
        backupWhispers.isEmpty &&
        backupWhisperHighlights.isEmpty &&
        backupClearedKeys.isEmpty &&
        backupExchangeHistory.isEmpty &&
        backupVoiceNotes.isEmpty) {
      return;
    }
    if (_storageFrozen) {
      throw StateError('Storage is frozen during interaction removal');
    }
    final changed = removePhotoInteractions(
      uniqueIds,
      deleteUnreferencedVoiceFiles: deleteUnreferencedVoiceFiles,
    );
    if (!changed) return;
    final targetVersion = _version;
    await flush();
    if (_persistedVersion < targetVersion) {
      _archivedExchangeDiary.addAll(backupExchangeHistory);
      for (final entry in backupHearts.entries) {
        _hearts[entry.key] = entry.value;
        _heartNotifiers[entry.key]?.value = entry.value;
      }
      _favoritePhotoIds.addAll(backupFavorites);
      for (final entry in backupWhispers.entries) {
        _userWhispers[entry.key] = entry.value;
      }
      for (final entry in backupWhisperHighlights.entries) {
        _whisperHighlights[entry.key] = entry.value;
        _normalizedWhisperHighlightsCache.remove(entry.key);
      }
      for (final entry in backupClearedKeys.entries) {
        _clearedWhisperHighlightKeys[entry.key] = entry.value;
        _normalizedWhisperHighlightsCache.remove(entry.key);
      }
      for (final entry in backupVoiceNotes.entries) {
        _voiceNotes[entry.key] = entry.value;
      }
      _bumpAllPhotoInteractionNotifiers();
      _revision++;
      _updateTotal();
      if (!_disposed) {
        notifyListeners();
      }
      throw StateError(
        'Unable to persist interaction removal: ${lastPersistenceError ?? 'io_error'}',
      );
    }
  }

  /// 暗室迁入专用：导出指定照片的心动与悄悄话快照并从明文互动库移除，
  /// 必须确认落盘成功后才返回；若处于冻结或落盘失败，完整回滚内存并向上抛出异常，防旧盘残留明文悄悄话。
  Future<Map<String, dynamic>> exportAndRemoveInteractions(
    List<String> photoIds,
  ) async {
    final snapshot = snapshotInteractions(photoIds);
    await removeInteractionsForPhotoIds(photoIds);
    return snapshot;
  }

  /// 暗室移出专用：对称导入心动与悄悄话快照（按内容去重），
  /// 传入 [transferOpId] 时具备严格幂等性与落盘原子保证（重放绝不重复累加心动，落盘失败回滚抛错）。
  Future<void> importInteractions(
    Map<String, dynamic> snapshot, {
    String? transferOpId,
  }) async {
    final cleanOpId = transferOpId?.trim();
    final hasOpId = cleanOpId != null && cleanOpId.isNotEmpty;
    if (hasOpId && hasAppliedVaultTransferOp(cleanOpId)) {
      return;
    }
    if (snapshot.isEmpty && !hasOpId) return;
    if (hasOpId && _storageFrozen) {
      throw StateError('Storage is frozen during interaction import');
    }

    final backupHearts = Map<String, int>.of(_hearts);
    final backupFavorites = Set<String>.of(_favoritePhotoIds);
    final backupWhispers = <String, List<WhisperNote>>{
      for (final entry in _userWhispers.entries)
        entry.key: List<WhisperNote>.of(entry.value),
    };
    final backupWhisperHighlights =
        <String, Map<String, List<TextHighlightSpan>>>{
          for (final entry in _whisperHighlights.entries)
            entry.key: <String, List<TextHighlightSpan>>{
              for (final inner in entry.value.entries)
                inner.key: List<TextHighlightSpan>.of(inner.value),
            },
        };
    final backupClearedKeys = <String, Set<String>>{
      for (final entry in _clearedWhisperHighlightKeys.entries)
        entry.key: Set<String>.of(entry.value),
    };
    final backupVoiceNotes = Map<String, VoiceNoteAttachment>.of(_voiceNotes);
    final backupExchangeHistory = Map<String, List<ExchangeDiaryEntry>>.of(_archivedExchangeDiary);
    final backupAppliedOps = List<String>.of(_appliedVaultTransferOpIds);
    final touchedPhotoIds = <String>{};
    var changed = false;
    for (final entry in ExchangeDiaryEntry.parseHistory(snapshot['archivedExchangeDiary'])) {
      final previous = archivedExchangeDiaryFor(entry.photoId);
      if (previous.any((item) => item.entryId == entry.entryId)) continue;
      _archivedExchangeDiary[entry.photoId] = [...previous, entry];
      touchedPhotoIds.add(entry.photoId);
      changed = true;
    }

    final rawHearts = snapshot['hearts'];
    if (rawHearts is Map) {
      for (final entry in rawHearts.entries) {
        final photoId = entry.key.toString();
        final value = entry.value;
        if (photoId.isEmpty || value is! num || !value.isFinite) continue;
        final delta = value.toInt();
        if (delta <= 0) continue;
        final next = extraHeartsFor(photoId) + delta;
        _hearts[photoId] = next;
        _heartNotifiers[photoId]?.value = next;
        touchedPhotoIds.add(photoId);
        changed = true;
      }
    } else if (rawHearts is List) {
      for (final item in rawHearts) {
        if (item is! String || item.isEmpty) continue;
        final next = extraHeartsFor(item) + 1;
        _hearts[item] = next;
        _heartNotifiers[item]?.value = next;
        touchedPhotoIds.add(item);
        changed = true;
      }
    }

    final rawFavorites = snapshot['favoritePhotoIds'];
    if (rawFavorites is List) {
      for (final item in rawFavorites) {
        if (item is! String) continue;
        final cleanId = item.trim();
        if (cleanId.isEmpty) continue;
        if (_favoritePhotoIds.add(cleanId)) {
          touchedPhotoIds.add(cleanId);
          changed = true;
        }
      }
    }

    final rawWhispers = snapshot['whispers'];
    if (rawWhispers is Map) {
      for (final entry in rawWhispers.entries) {
        final photoId = entry.key.toString();
        final value = entry.value;
        if (photoId.isEmpty || value is! List) continue;
        final list = _userWhispers.putIfAbsent(photoId, () => <WhisperNote>[]);
        for (final item in value) {
          WhisperNote? note;
          if (item is WhisperNote) {
            note = item;
          } else if (item is Map) {
            try {
              note = WhisperNote.fromJson(
                item.map((k, v) => MapEntry(k.toString(), v)),
              );
            } catch (_) {
              note = null;
            }
          }
          if (note == null) continue;
          final duplicate = list.any((existing) {
            if (note!.noteId.trim().isNotEmpty &&
                existing.noteId.trim().isNotEmpty) {
              return existing.noteId.trim() == note.noteId.trim();
            }
            return existing.author == note.author &&
                existing.text == note.text &&
                existing.timeLabel == note.timeLabel &&
                existing.isUserCreated == note.isUserCreated &&
                existing.noteId.trim() == note.noteId.trim();
          });
          if (!duplicate) {
            list.add(note);
            touchedPhotoIds.add(photoId);
            changed = true;
          }
        }
      }
    }

    final rawWhisperHighlights = snapshot['whisperHighlights'];
    if (rawWhisperHighlights is Map) {
      for (final entry in rawWhisperHighlights.entries) {
        final photoId = entry.key.toString().trim();
        final noteMap = entry.value;
        if (photoId.isEmpty || noteMap is! Map) continue;
        final target = _whisperHighlights.putIfAbsent(
          photoId,
          () => <String, List<TextHighlightSpan>>{},
        );
        for (final inner in noteMap.entries) {
          final noteKey = inner.key.toString();
          if (noteKey.isEmpty) continue;
          final parsedSpans = TextHighlightSpan.parseList(inner.value);
          if (parsedSpans.isEmpty) continue;
          if (!listEquals(target[noteKey], parsedSpans)) {
            target[noteKey] = parsedSpans;
            final cleared = _clearedWhisperHighlightKeys[photoId];
            cleared?.remove(noteKey);
            if (cleared != null && cleared.isEmpty) {
              _clearedWhisperHighlightKeys.remove(photoId);
            }
            _normalizedWhisperHighlightsCache[photoId]?.remove(noteKey);
            touchedPhotoIds.add(photoId);
            changed = true;
          }
        }
      }
    }

    final rawVoiceNotes = snapshot['voiceNotes'];
    if (rawVoiceNotes is Map) {
      for (final entry in rawVoiceNotes.entries) {
        final photoId = entry.key.toString().trim();
        if (photoId.isEmpty) continue;
        final VoiceNoteAttachment? parsed = entry.value is VoiceNoteAttachment
            ? entry.value as VoiceNoteAttachment
            : VoiceNoteAttachment.fromJson(entry.value);
        if (parsed == null) continue;
        if (_voiceNotes[photoId] != parsed) {
          _voiceNotes[photoId] = parsed;
          touchedPhotoIds.add(photoId);
          changed = true;
        }
      }
    }

    if (hasOpId) {
      _recordAppliedVaultTransferOpId(cleanOpId);
      changed = true;
    }

    if (!changed) return;
    for (final id in touchedPhotoIds) {
      _bumpPhotoInteractionNotifier(id);
    }
    _updateTotal();
    if (!_disposed) {
      notifyListeners();
    }
    _scheduleWrite();
    if (!_storageFrozen) {
      final targetVersion = _version;
      await flush();
      if (hasOpId && _persistedVersion < targetVersion) {
        _archivedExchangeDiary
          ..clear()
          ..addAll(backupExchangeHistory);
        _hearts
          ..clear()
          ..addAll(backupHearts);
        _favoritePhotoIds
          ..clear()
          ..addAll(backupFavorites);
        _userWhispers
          ..clear()
          ..addAll(backupWhispers);
        _whisperHighlights
          ..clear()
          ..addAll(backupWhisperHighlights);
        _clearedWhisperHighlightKeys
          ..clear()
          ..addAll(backupClearedKeys);
        _normalizedWhisperHighlightsCache.clear();
        _voiceNotes
          ..clear()
          ..addAll(backupVoiceNotes);
        _appliedVaultTransferOpIds
          ..clear()
          ..addAll(backupAppliedOps);
        for (final entry in _heartNotifiers.entries) {
          entry.value.value = extraHeartsFor(entry.key);
        }
        _bumpAllPhotoInteractionNotifiers();
        _revision++;
        _updateTotal();
        if (!_disposed) {
          notifyListeners();
        }
        throw StateError(
          'Unable to persist interaction import: ${lastPersistenceError ?? 'io_error'}',
        );
      }
    }
  }

  Set<String>? _favoritesEditedDuringMerge;
  Map<String, String> _commitRedirect = const {};

  String _writePhotoId(String id) => _commitRedirect[id.trim()] ?? id;

  /// The caller holds the library commit lock until it releases this scope.
  VoidCallback beginDuplicateMergeCommitRedirect(
    Map<String, String> sourceToTarget,
  ) {
    final previous = _commitRedirect;
    final active = {...previous, ...sourceToTarget};
    _commitRedirect = active;
    return () {
      if (identical(_commitRedirect, active)) _commitRedirect = previous;
    };
  }

  static bool _isDuplicateWhisper(
    List<WhisperNote> list,
    WhisperNote candidate,
  ) {
    final candidateId = candidate.noteId.trim();
    return list.any((existing) {
      final existingId = existing.noteId.trim();
      if (candidateId.isNotEmpty && existingId.isNotEmpty) {
        return existingId == candidateId;
      }
      return existing.author == candidate.author &&
          existing.text == candidate.text &&
          existing.timeLabel == candidate.timeLabel &&
          existing.isUserCreated == candidate.isUserCreated;
    });
  }

  List<TextHighlightSpan>? _missingHighlights(
    String target,
    Map<String, List<TextHighlightSpan>>? source,
    WhisperNote note,
  ) {
    final key = whisperNoteKey(note);
    final spans = source?[key] ?? source?[legacyWhisperNoteKey(note)];
    if (spans == null || spans.isEmpty) return null;
    final current =
        _whisperHighlights[target]?[key] ?? const <TextHighlightSpan>[];
    // Resolve equal timestamps consistently when two surviving peers sync both ways.
    final all = [...current, ...spans]
      ..sort((a, b) => a.colorId.compareTo(b.colorId));
    final combined = TextHighlightSpan.normalizeForText(all, note.text);
    return combined.isEmpty || listEquals(current, combined) ? null : combined;
  }

  /// Sources retain their non-heart data until durable library cleanup.
  bool hasUnreconciledDuplicateInteractions(
    List<DuplicateInteractionMergePlan> plans,
  ) {
    for (final plan in plans) {
      final target = plan.targetPhotoId.trim();
      if (target.isEmpty) continue;
      final notes = _userWhispers[target] ?? const <WhisperNote>[];
      final voice = _voiceNotes[target]?.voiceFileName;
      final archived = {
        if (voice != null) 'dup_voice_$voice',
        for (final e
            in _archivedExchangeDiary[target] ?? const <ExchangeDiaryEntry>[])
          e.entryId,
      };
      bool missing(WhisperNote note) => !_isDuplicateWhisper(notes, note);
      if (plan.extraWhispers.any(missing)) return true;
      final absorbed = plan.absorbedPhotoIds.map((id) => id.trim()).toSet();
      for (final id in [...absorbed, ...plan.peerPhotoIds]) {
        final src = id.trim();
        if (src.isEmpty || src == target) continue;
        if (absorbed.contains(src) && extraHeartsFor(src) > 0) return true;
        if (isFavorite(src) && !isFavorite(target)) return true;
        final file = _voiceNotes[src]?.voiceFileName;
        if (file != null && !archived.contains('dup_voice_$file')) return true;
        if (_archivedExchangeDiary[src]?.any(
              (e) => !archived.contains(e.entryId),
            ) ==
            true) {
          return true;
        }
        for (final note in [...?_userWhispers[src], ...plan.extraWhispers]) {
          if (missing(note) ||
              _missingHighlights(target, _whisperHighlights[src], note) != null) {
            return true;
          }
        }
      }
    }
    return false;
  }

  /// N-33 重复原图去重专用：按确定性 [mergeOpId] 原子无损合并红心、收藏、悄悄话、高亮、留声与归档交换日记。
  ///
  /// 铁律：
  /// 1. 幂等防重复计心：若 [mergeOpId] 已落盘且未请求增量补合并，直接返回 `false` 零修改；
  /// 2. 红心守恒：仅将同相册被移除副本（`absorbedPhotoIds`）的额外红心移交累加至幸存项并将源副本额外红心归零，
  ///    跨相册并存的 `peerPhotoIds` 保持各自红心不复制翻倍，确保任意断电瞬间总红心严格守恒；
  /// 3. 留声零丢失：若幸存项无主留声则直接继承；若存在多段不同留声文件，保留主留声并把其余留声以确定性
  ///    `entryId` 归档写入 `archivedExchangeDiary`，保证两册均能聆听且全部音频文件持续受引用保护；
  /// 4. 必须先完成 `flush(forceFullCheckpoint: true)` 落盘确认，失败完整回滚内存并抛错，绝不放行后续删盘。
  Future<bool> applyDuplicatePhotoInteractionMerge({
    required String mergeOpId,
    required List<DuplicateInteractionMergePlan> plans,
    bool allowReconcileIfAlreadyApplied = false,
    String? groupKey,
    Map<String, String> survivorByAlbum = const <String, String>{},
    Map<String, String> sourceToTarget = const <String, String>{},
  }) async {
    final cleanOpId = mergeOpId.trim();
    if (cleanOpId.isEmpty) {
      throw ArgumentError.value(mergeOpId, 'mergeOpId', 'must not be empty');
    }
    final applied = hasAppliedDuplicateMergeOp(cleanOpId);
    if (applied &&
        (!allowReconcileIfAlreadyApplied ||
            !hasUnreconciledDuplicateInteractions(plans))) {
      return false;
    }
    if (_disposed) {
      throw StateError('Interaction store is closed');
    }
    if (_storageFrozen) {
      throw StateError('Storage is frozen during duplicate interaction merge');
    }
    if (plans.isEmpty) {
      return false;
    }

    final undo = <VoidCallback>[];
    final heartChanges = <String, int>{};
    final editedFavorites = _favoritesEditedDuringMerge = <String>{};

    // 采集合并前只读快照，避免同一批次内多个跨册幸存者相互同步时受迭代顺序影响。
    final sources = {
      for (final plan in plans)
        for (final id in [...plan.absorbedPhotoIds, ...plan.peerPhotoIds])
          id.trim(),
    };
    final snapshots = {
      for (final id in sources)
        id: (
          whispers: [...?_userWhispers[id]],
          highlights: {...?_whisperHighlights[id]},
          favorite: _favoritePhotoIds.contains(id),
          voice: _voiceNotes[id],
          archive: [...?_archivedExchangeDiary[id]],
        ),
    };

    final touchedPhotoIds = <String>{};
    final transferredHeartSourceIds = <String>{};

    void mergeHighlightsForNote(
      String targetId,
      String sourceId,
      WhisperNote note,
    ) {
      final merged = _missingHighlights(
        targetId,
        snapshots[sourceId]!.highlights,
        note,
      );
      if (merged == null) return;
      final key = whisperNoteKey(note);
      final bucket = _whisperHighlights.putIfAbsent(targetId, () => {});
      final previous = bucket[key];
      final cleared =
          _clearedWhisperHighlightKeys[targetId]?.remove(key) == true;
      bucket[key] = merged;
      _normalizedWhisperHighlightsCache.putIfAbsent(targetId, () => {})[key] =
          merged;
      touchedPhotoIds.add(targetId);
      undo.add(() {
        if (!identical(_whisperHighlights[targetId]?[key], merged)) return;
        if (previous == null) {
          bucket.remove(key);
          if (bucket.isEmpty) _whisperHighlights.remove(targetId);
        } else {
          bucket[key] = previous;
        }
        if (cleared) {
          _clearedWhisperHighlightKeys.putIfAbsent(targetId, () => {}).add(key);
        }
        _normalizedWhisperHighlightsCache[targetId]?.remove(key);
      });
    }

    void appendWhisper(String targetId, WhisperNote note) {
      final list = _userWhispers.putIfAbsent(targetId, () => []);
      if (_isDuplicateWhisper(list, note)) return;
      list.add(note);
      touchedPhotoIds.add(targetId);
      undo.add(() {
        final current = _userWhispers[targetId];
        current?.removeWhere((item) => identical(item, note));
        if (current?.isEmpty == true) _userWhispers.remove(targetId);
      });
    }

    void appendArchivedEntryDedup(String targetId, ExchangeDiaryEntry entry) {
      final list = _archivedExchangeDiary.putIfAbsent(
        targetId,
        () => <ExchangeDiaryEntry>[],
      );
      if (list.any((existing) => existing.entryId == entry.entryId)) return;
      list.add(
        ExchangeDiaryEntry(
          entryId: entry.entryId,
          photoId: targetId,
          authorMemberId: entry.authorMemberId,
          authorDeviceId: entry.authorDeviceId,
          createdAtMs: entry.createdAtMs,
          text: entry.text,
          widgetDelivery: entry.widgetDelivery,
          voiceBlobHash: entry.voiceBlobHash,
          voiceCipherSha256: entry.voiceCipherSha256,
          voiceDurationMs: entry.voiceDurationMs,
          waveformBars: entry.waveformBars,
          readReceipts: entry.readReceipts,
          listenedReceipts: entry.listenedReceipts,
          highlights: entry.highlights,
          highlightsUpdatedAtMs: entry.highlightsUpdatedAtMs,
          highlightsHlcRaw: entry.highlightsHlcRaw,
        ),
      );
      final added = list.last;
      undo.add(() {
        final current = _archivedExchangeDiary[targetId];
        current?.removeWhere((item) => identical(item, added));
        if (current?.isEmpty == true) _archivedExchangeDiary.remove(targetId);
      });
      touchedPhotoIds.add(targetId);
    }

    void mergeVoiceNoteIntoTarget(
      String targetId,
      VoiceNoteAttachment incoming,
    ) {
      if (!VoiceNoteAttachment.isValidFileName(incoming.voiceFileName)) return;
      final existing = _voiceNotes[targetId];
      if (existing == null) {
        _voiceNotes[targetId] = incoming;
        undo.add(() {
          if (identical(_voiceNotes[targetId], incoming)) {
            _voiceNotes.remove(targetId);
          }
        });
        touchedPhotoIds.add(targetId);
        return;
      }
      if (existing.voiceFileName == incoming.voiceFileName) {
        return;
      }
      // 幸存照片已存在另一段主留声：以确定性 entryId 归档第二段留声，既保留原主留声又防止任一段丢失或误删。
      final archiveEntry = ExchangeDiaryEntry(
        entryId: 'dup_voice_${incoming.voiceFileName}',
        photoId: targetId,
        authorMemberId: incoming.authorLabel.trim().isNotEmpty
            ? incoming.authorLabel.trim()
            : 'local_voice',
        createdAtMs: incoming.recordedAtMs,
        text: '合并保留的原留声',
        voiceBlobHash: incoming.voiceFileName,
        voiceDurationMs: incoming.durationMs,
        waveformBars: incoming.waveformBars,
      );
      appendArchivedEntryDedup(targetId, archiveEntry);
    }

    for (final plan in plans) {
      final targetId = plan.targetPhotoId.trim();
      if (targetId.isEmpty) continue;

      final absorbedIds = plan.absorbedPhotoIds
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty && id != targetId)
          .toList(growable: false);
      final peerIds = plan.peerPhotoIds
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty && id != targetId)
          .toList(growable: false);

      // 1. 同册被吸收副本的红心无损移交累加（每个 sourceId 至多移交一次，总红心守恒）。
      var transferredHearts = 0;
      for (final sourceId in absorbedIds) {
        if (!transferredHeartSourceIds.add(sourceId)) continue;
        final srcHearts = _hearts[sourceId] ?? 0;
        if (srcHearts > 0) {
          transferredHearts += srcHearts;
          heartChanges[sourceId] = (heartChanges[sourceId] ?? 0) - srcHearts;
          _hearts.remove(sourceId);
          _heartNotifiers[sourceId]?.value = 0;
          touchedPhotoIds.add(sourceId);
        }
      }
      if (transferredHearts > 0) {
        heartChanges[targetId] =
            (heartChanges[targetId] ?? 0) + transferredHearts;
        final nextHearts = extraHeartsFor(targetId) + transferredHearts;
        _hearts[targetId] = nextHearts;
        _heartNotifiers[targetId]?.value = nextHearts;
        touchedPhotoIds.add(targetId);
      }

      // 2. 合并收藏、悄悄话、高亮、留声与归档交换日记（覆盖同册吸收项与跨册同步项）。
      final allSources = <String>[...absorbedIds, ...peerIds];
      for (final sourceId in allSources) {
        final source = snapshots[sourceId]!;
        if (source.favorite && _favoritePhotoIds.add(targetId)) {
          undo.add(() {
            if (!editedFavorites.contains(targetId)) {
              _favoritePhotoIds.remove(targetId);
            }
          });
          touchedPhotoIds.add(targetId);
        }

        for (final note in source.whispers) {
          appendWhisper(targetId, note);
          mergeHighlightsForNote(targetId, sourceId, note);
        }
        for (final note in plan.extraWhispers) {
          mergeHighlightsForNote(targetId, sourceId, note);
        }
        final voice = source.voice;
        if (voice != null) mergeVoiceNoteIntoTarget(targetId, voice);
        for (final entry in source.archive) {
          appendArchivedEntryDedup(targetId, entry);
        }
      }

      // 同步目标照片自带的额外 presetWhispers（如合并来源自带不同预设悄悄话）。
      for (final note in plan.extraWhispers) {
        appendWhisper(targetId, note);
      }
    }

    final previousMergeRecord = _appliedDuplicateMergeRecords[cleanOpId];
    final evicted =
        !applied &&
            _appliedDuplicateMergeOpIds.length == _maxTrackedDuplicateMergeOpIds
        ? _appliedDuplicateMergeOpIds.first
        : null;
    final evictedRecord = _appliedDuplicateMergeRecords[evicted];
    if (!applied) _recordAppliedDuplicateMergeOpId(cleanOpId);
    for (final id in touchedPhotoIds) {
      _bumpPhotoInteractionNotifier(id);
    }
    _updateTotal();
    if (!_disposed) {
      notifyListeners();
    }
    _scheduleWrite();
    final cleanGroupKey =
        previousMergeRecord?.groupKey ?? (groupKey ?? '').trim();
    if (cleanGroupKey.isNotEmpty) {
      _appliedDuplicateMergeRecords[cleanOpId] =
          DuplicateMergeInteractionRecord(
            mergeOpId: cleanOpId,
            groupKey: cleanGroupKey,
            survivorByAlbum:
                previousMergeRecord?.survivorByAlbum ??
                Map<String, String>.unmodifiable(survivorByAlbum),
            sourceToTarget:
                previousMergeRecord?.sourceToTarget ??
                Map<String, String>.unmodifiable(sourceToTarget),
            appliedInteractionRevision: _interactionMutationEpoch,
            appliedAtMs: DateTime.now().millisecondsSinceEpoch,
          );
    }

    final targetVersion = _version;
    try {
      await flush(forceFullCheckpoint: true);
      if (_persistedVersion >= targetVersion && lastPersistenceError == null) {
        return true;
      }
      throw StateError(
        'Unable to persist duplicate interaction merge: ${lastPersistenceError ?? 'io_error'}',
      );
    } catch (_) {
      for (final revert in undo.reversed) {
        revert();
      }
      for (final id in touchedPhotoIds) {
        final remaining = extraHeartsFor(id) - (heartChanges[id] ?? 0);
        if (remaining > 0) {
          _hearts[id] = remaining;
        } else {
          _hearts.remove(id);
        }
        _heartNotifiers[id]?.value = extraHeartsFor(id);
        _bumpPhotoInteractionNotifier(id);
      }
      if (!applied) _appliedDuplicateMergeOpIds.remove(cleanOpId);
      if (evicted != null) {
        _appliedDuplicateMergeOpIds.insert(0, evicted);
        if (evictedRecord != null) {
          _appliedDuplicateMergeRecords[evicted] = evictedRecord;
        }
      }
      if (previousMergeRecord == null) {
        _appliedDuplicateMergeRecords.remove(cleanOpId);
      } else {
        _appliedDuplicateMergeRecords[cleanOpId] = previousMergeRecord;
      }
      // Queued absolute heart values may include the reversed transfer.
      _scheduleWrite();
      _updateTotal();
      if (!_disposed) notifyListeners();
      rethrow;
    } finally {
      _favoritesEditedDuringMerge = null;
    }
  }

  void _enqueueDelta(Map<String, Object?> entry) {
    if (_deltaWalUnsupported || deltaCheckpointThreshold <= 1) {
      _requiresFullCheckpoint = true;
      return;
    }
    _pendingDeltas.add(entry);
  }

  Future<void> _replayPersistedDeltasOnLoad() async {
    if (!_useDetailedStorage || _deltaWalUnsupported) return;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'readMemoryDeltas',
        const <String, Object?>{'fileName': _storageFileName},
      );
      if (raw is! Map || raw['ok'] != true) return;
      final lines = raw['lines'];
      if (lines is! List || lines.isEmpty) {
        _uncompactedDeltaCount = 0;
        return;
      }
      var replayed = 0;
      for (final item in lines) {
        if (item is! String || item.trim().isEmpty) continue;
        final before = replayed;
        try {
          final parsed = jsonDecode(item);
          if (parsed is Map) {
            final opsRaw = parsed['ops'];
            if (opsRaw is List) {
              for (final op in opsRaw) {
                if (op is Map && _applySingleDelta(op)) {
                  replayed += 1;
                }
              }
            } else if (_applySingleDelta(parsed)) {
              replayed += 1;
            }
            final epoch = parsed['epoch'];
            if (replayed > before &&
                epoch is int &&
                epoch > _interactionMutationEpoch) {
              _interactionMutationEpoch = epoch;
            } else {
              _interactionMutationEpoch += replayed - before;
            }
          }
        } catch (_) {
          // Count valid operations preceding a malformed operation in the same batch.
          _interactionMutationEpoch += replayed - before;
        }
      }
      _uncompactedDeltaCount = replayed;
    } on MissingPluginException {
      _deltaWalUnsupported = true;
    } on PlatformException {
      // 忽略增量通道读取异常，保留基础快照
    }
  }

  bool _applySingleDelta(Map<Object?, Object?> opMap) {
    final op = (opMap['op'] as String?)?.trim() ?? '';
    switch (op) {
      case 'heart':
        final photoId = (opMap['p'] as String?)?.trim() ?? '';
        final rawVal = opMap['v'];
        if (photoId.isEmpty || rawVal is! num || !rawVal.isFinite) return false;
        final val = rawVal.toInt();
        if (val <= 0) {
          _hearts.remove(photoId);
        } else {
          _hearts[photoId] = val;
        }
        return true;
      case 'fav':
        final photoId = (opMap['p'] as String?)?.trim() ?? '';
        final val = opMap['v'];
        if (photoId.isEmpty || val is! bool) return false;
        if (val) {
          _favoritePhotoIds.add(photoId);
        } else {
          _favoritePhotoIds.remove(photoId);
        }
        return true;
      case 'flip':
        if (opMap['v'] == true) {
          _hasDiscoveredFlip = true;
          return true;
        }
        return false;
      default:
        return false;
    }
  }

  void _scheduleWrite({bool bumpVersion = true, bool deltaOnly = false}) {
    if (!deltaOnly) {
      _requiresFullCheckpoint = true;
    }
    if (bumpVersion) {
      _version++;
      _revision++;
      _interactionMutationEpoch++;
    }
    _debounce?.cancel();
    _debounce = null;
    if (_storageFrozen) {
      _pendingWriteWhileFrozen = true;
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () {
      _debounce = null;
      unawaited(_persist());
    });
  }

  /// Saves all revisions pending at the time of this call.
  /// When [forceFullCheckpoint] is `true`, any uncompacted Delta WAL entries are
  /// also compacted into `memories_state.json` even if `_version == _persistedVersion`.
  Future<void> flush({bool forceFullCheckpoint = false}) {
    _debounce?.cancel();
    _debounce = null;
    if (forceFullCheckpoint) {
      _requiresFullCheckpoint = true;
    }
    if (_storageFrozen) {
      if (_persistedVersion < _version || hasUncompactedDeltas) {
        _pendingWriteWhileFrozen = true;
      }
      return Future<void>.value();
    }
    return _persist(
      flushVersion: _version,
      forceFullCheckpoint: forceFullCheckpoint,
    );
  }

  /// R-01 (B-12): 离线备份导出前强一致性刷盘门禁——强制合并内存改动与已落盘但尚未合并的
  /// Delta WAL 至主快照 `memories_state.json`；若落盘失败则抛出 [StateError] 阻断导出，
  /// 严防备份归档遗漏近期点赞/收藏。
  Future<void> flushForBackupOrThrow() async {
    if (_disposed) {
      throw StateError('Interaction store is closed');
    }
    if (_loadFailed) {
      throw StateError('Interaction store failed to load');
    }
    if (_storageFrozen) {
      throw StateError('Interaction store is frozen');
    }
    await flush(forceFullCheckpoint: true);
    if (_loadFailed ||
        _storageFrozen ||
        lastPersistenceError != null ||
        hasUncompactedDeltas) {
      throw StateError(
        'Unable to compact interaction checkpoint before backup (${lastPersistenceError ?? "uncompacted_delta"})',
      );
    }
  }

  Future<void> removePhotoInteractionsDurably(Set<String> photoIds) async {
    await load();
    if (_disposed) throw StateError('Interaction store is closed');
    removePhotoInteractions(photoIds);
    final targetVersion = _version;
    await flush(forceFullCheckpoint: true);
    if (_persistedVersion < targetVersion || hasUncompactedDeltas) {
      throw StateError('Unable to persist interaction cleanup');
    }
  }

  Future<void> _persist({
    int? flushVersion,
    bool forceFullCheckpoint = false,
  }) async {
    final reloadEpoch = _reloadEpoch;
    if (_storageFrozen) return;
    if (forceFullCheckpoint) {
      _requiresFullCheckpoint = true;
    }
    final bool needsCheckpoint =
        (forceFullCheckpoint || _requiresFullCheckpoint) &&
        hasUncompactedDeltas;
    if (_version == _persistedVersion && !needsCheckpoint) return;
    if (_loadFailed) return;
    try {
      await load();
    } catch (_) {
      // Automatic persistence must never overwrite data after a failed read.
      return;
    }
    if (reloadEpoch != _reloadEpoch || _storageFrozen) return;
    while (_persistedVersion < _version ||
        ((forceFullCheckpoint || _requiresFullCheckpoint) &&
            hasUncompactedDeltas)) {
      if (reloadEpoch != _reloadEpoch || _storageFrozen) return;
      final bool pendingCompaction =
          (forceFullCheckpoint || _requiresFullCheckpoint) &&
          hasUncompactedDeltas;
      if (!pendingCompaction &&
          _debounce != null &&
          (flushVersion == null || _persistedVersion >= flushVersion)) {
        return;
      }
      final canAppendDelta =
          !forceFullCheckpoint &&
          !_requiresFullCheckpoint &&
          !_deltaWalUnsupported &&
          _useDetailedStorage &&
          _pendingDeltas.isNotEmpty &&
          (_uncompactedDeltaCount + _pendingDeltas.length <
              deltaCheckpointThreshold);
      final current = _writeFuture ??= canAppendDelta
          ? _writeDeltaBatch()
          : _writeSnapshot();
      final succeeded = await current;
      if (identical(_writeFuture, current)) _writeFuture = null;
      if (reloadEpoch != _reloadEpoch || _storageFrozen) return;
      if (!succeeded) return;
    }
  }

  Future<bool> _writeDeltaBatch() async {
    final version = _version;
    final reloadEpoch = _reloadEpoch;
    if (_storageFrozen || _pendingDeltas.isEmpty) return false;
    final batch = List<Map<String, Object?>>.of(_pendingDeltas);
    final entryJson = jsonEncode(<String, Object?>{
      'v': 1,
      'epoch': _interactionMutationEpoch,
      'ops': batch,
    });
    try {
      final result = await _channel.invokeMethod<Object?>(
        'appendMemoryDelta',
        <String, Object?>{
          'fileName': _storageFileName,
          'entryJson': entryJson,
        },
      );
      if (reloadEpoch != _reloadEpoch) return false;
      if (result is Map && result['ok'] == true) {
        if (_pendingDeltas.length >= batch.length) {
          _pendingDeltas.removeRange(0, batch.length);
        } else {
          _pendingDeltas.clear();
        }
        _uncompactedDeltaCount += batch.length;
        _persistedVersion = version;
        if (!_disposed) {
          lastPersistenceErrorNotifier.value = null;
        }
        return true;
      }
      // 原生 mock 未返回 ok 时降级至完整 Checkpoint 快照写盘
      _requiresFullCheckpoint = true;
      return await _writeSnapshot();
    } on MissingPluginException {
      _deltaWalUnsupported = true;
      _requiresFullCheckpoint = true;
      return await _writeSnapshot();
    } on PlatformException catch (error) {
      _recordPersistenceError(
        action: 'append_delta',
        code: error.code.isNotEmpty ? error.code : 'io_error',
      );
      return false;
    }
  }

  void _recordPersistenceError({required String action, required String code}) {
    final safeCode = DiagnosticLogService.sanitizeToken(
      code,
      fallback: 'io_error',
    );
    DiagnosticLogService.instance.record(
      module: 'interaction_store',
      action: action,
      code: safeCode,
    );
    if (!_disposed) {
      lastPersistenceErrorNotifier.value = safeCode;
    }
  }

  Future<bool> _writeSnapshot() async {
    final version = _version;
    final reloadEpoch = _reloadEpoch;
    if (_storageFrozen) return false;
    final payload = <String, dynamic>{
      'schemaVersion': currentSchemaVersion,
      'hearts': Map<String, int>.of(_hearts),
      if (_archivedExchangeDiary.isNotEmpty)
        'archivedExchangeDiary': [
          for (final entries in _archivedExchangeDiary.values)
            for (final entry in entries) entry.toJson(),
        ],
      if (_favoritePhotoIds.isNotEmpty)
        'favoritePhotoIds': _favoritePhotoIds.toList(growable: false),
      'whispers': _userWhispers.map(
        (key, value) => MapEntry(key, value.map((w) => w.toJson()).toList()),
      ),
      if (_whisperHighlights.isNotEmpty)
        'whisperHighlights': _whisperHighlights.map(
          (photoId, notes) => MapEntry(
            photoId,
            notes.map(
              (noteKey, spans) => MapEntry(
                noteKey,
                spans.map((s) => s.toJson()).toList(growable: false),
              ),
            ),
          ),
        ),
      if (_clearedWhisperHighlightKeys.isNotEmpty)
        'clearedWhisperHighlightKeys': _clearedWhisperHighlightKeys.map(
          (photoId, keys) => MapEntry(photoId, keys.toList(growable: false)),
        ),
      if (_voiceNotes.isNotEmpty)
        'voiceNotes': _voiceNotes.map(
          (key, value) => MapEntry(key, value.toJson()),
        ),
      'hasDiscoveredFlip': _hasDiscoveredFlip,
      if (_appliedVaultTransferOpIds.isNotEmpty)
        'appliedVaultTransferOpIds': List<String>.of(
          _appliedVaultTransferOpIds,
        ),
      if (_appliedDuplicateMergeOpIds.isNotEmpty)
        'appliedDuplicateMergeOpIds': List<String>.of(
          _appliedDuplicateMergeOpIds,
        ),
      if (_appliedDuplicateMergeRecords.isNotEmpty)
        'appliedDuplicateMergeRecords': _appliedDuplicateMergeRecords.values
            .map((rec) => rec.toJson())
            .toList(growable: false),
      if (_interactionMutationEpoch > 0)
        'interactionMutationEpoch': _interactionMutationEpoch,
    };
    final complexity =
        _hearts.length +
        _favoritePhotoIds.length +
        _userWhispers.length * 2 +
        _whisperHighlights.length * 2 +
        _voiceNotes.length * 2;
    final encoded = await BackgroundJsonCodec.encode(
      payload,
      complexityHint: complexity,
    );
    if (reloadEpoch != _reloadEpoch || _storageFrozen) return false;
    if (_version != version) return true;
    final args = <String, dynamic>{
      'fileName': _storageFileName,
      'content': encoded,
    };
    try {
      Object? result;
      if (_useDetailedStorage) {
        try {
          result = await _channel.invokeMethod<Object?>('writeDetailed', args);
        } on MissingPluginException {
          result = await _channel.invokeMethod<Object?>('write', args);
        }
      } else {
        result = await _channel.invokeMethod<Object?>('write', args);
      }
      if (reloadEpoch != _reloadEpoch) return false;
      if (result is Map) {
        final ok = result['ok'] == true;
        if (!ok) {
          final rawErrorCode = result['errorCode'];
          final normalizedCode = rawErrorCode?.toString().trim();
          final errorCode =
              (normalizedCode != null && normalizedCode.isNotEmpty)
              ? normalizedCode
              : 'io_error';
          _recordPersistenceError(action: 'write', code: errorCode);
          return false;
        }
        _pendingDeltas.clear();
        _uncompactedDeltaCount = 0;
        _requiresFullCheckpoint = false;
        _persistedVersion = version;
        if (!_disposed) {
          lastPersistenceErrorNotifier.value = null;
        }
        return true;
      }
      if (result != true) {
        _recordPersistenceError(action: 'write', code: 'io_error');
        return false;
      }
      _pendingDeltas.clear();
      _uncompactedDeltaCount = 0;
      _requiresFullCheckpoint = false;
      _persistedVersion = version;
      if (!_disposed) {
        lastPersistenceErrorNotifier.value = null;
      }
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      _recordPersistenceError(
        action: 'write',
        code: error.code.isNotEmpty ? error.code : 'io_error',
      );
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(flush());
    for (final notifier in _heartNotifiers.values) {
      notifier.dispose();
    }
    for (final notifier in _photoInteractionNotifiers.values) {
      notifier.dispose();
    }
    totalExtraHeartsNotifier.dispose();
    lastPersistenceErrorNotifier.dispose();
    super.dispose();
  }
}

/// 单条重复照片互动无损合并计划（供 `MemoryInteractionStore.applyDuplicatePhotoInteractionMerge` 使用）。
@immutable
class DuplicateInteractionMergePlan {
  const DuplicateInteractionMergePlan({
    required this.targetPhotoId,
    this.absorbedPhotoIds = const <String>[],
    this.peerPhotoIds = const <String>[],
    this.extraWhispers = const <WhisperNote>[],
  });

  /// 保留的幸存照片 ID。
  final String targetPhotoId;

  /// 同相册内将被删除、其互动（含红心/收藏/悄悄话/留声）全部吸收的冗余照片 ID。
  final List<String> absorbedPhotoIds;

  /// 同哈希跨相册并存的其余幸存照片 ID（同步收藏、悄悄话与留声，但不重复累加红心）。
  final List<String> peerPhotoIds;

  /// 需同步补入的额外悄悄话（例如被吸收副本独有的预设悄悄话）。
  final List<WhisperNote> extraWhispers;
}
