import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/album_model.dart';

/// Stores per-photo interactions and persists them through the native channel.
class MemoryInteractionStore extends ChangeNotifier {
  MemoryInteractionStore();

  static const int currentSchemaVersion = 2;

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/storage',
  );

  final Map<String, int> _hearts = <String, int>{};
  final Map<String, List<WhisperNote>> _userWhispers =
      <String, List<WhisperNote>>{};
  final Map<String, ValueNotifier<int>> _heartNotifiers =
      <String, ValueNotifier<int>>{};
  final ValueNotifier<int> totalExtraHeartsNotifier = ValueNotifier<int>(0);
  Future<void>? _loadFuture;
  Future<bool>? _writeFuture;
  Timer? _debounce;
  int _version = 0;
  int _persistedVersion = 0;
  int _reloadEpoch = 0;
  bool _hasDiscoveredFlip = false;
  bool _loadFailed = false;
  bool _disposed = false;

  bool get hasDiscoveredFlip => _hasDiscoveredFlip;

  int extraHeartsFor(String photoId) => _hearts[photoId] ?? 0;

  /// The listenable value is the extra count, excluding initial hearts.
  ValueListenable<int> extraHeartListenableFor(String photoId) {
    return _heartNotifiers.putIfAbsent(
      photoId,
      () => ValueNotifier<int>(extraHeartsFor(photoId)),
    );
  }

  Future<void> load() => _loadFuture ??= _load();

  /// 离线整库恢复后从磁盘重新加载互动数据，丢弃旧内存态与待写防抖。
  Future<void> reloadFromDisk() async {
    final reloadEpoch = ++_reloadEpoch;
    _debounce?.cancel();
    _debounce = null;
    final inFlightWrite = _writeFuture;
    if (inFlightWrite != null) {
      try {
        await inFlightWrite;
      } catch (_) {
        // Ignore stale write failure before reloading restored disk snapshot.
      }
    }
    if (reloadEpoch != _reloadEpoch) return;
    _hearts.clear();
    _userWhispers.clear();
    _hasDiscoveredFlip = false;
    _version = 0;
    _persistedVersion = 0;
    _loadFailed = false;
    _loadFuture = null;
    for (final notifier in _heartNotifiers.values) {
      notifier.value = 0;
    }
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
      _loadFailed = false;
    } catch (_) {
      _loadFailed = true;
      _loadFuture = null;
      rethrow;
    }
  }

  Future<void> _read() async {
    try {
      final raw = await _channel.invokeMethod<String>('read');
      if (raw == null) return;
      final decoded = jsonDecode(raw);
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
      for (final entry in hearts.entries) {
        _hearts[entry.key] = entry.value + extraHeartsFor(entry.key);
      }
      for (final entry in whispers.entries) {
        _userWhispers[entry.key] = [
          ...entry.value,
          ...?_userWhispers[entry.key],
        ];
      }
      _hasDiscoveredFlip =
          _hasDiscoveredFlip || decoded['hasDiscoveredFlip'] == true;
      if (!_disposed) {
        for (final entry in _heartNotifiers.entries) {
          entry.value.value = extraHeartsFor(entry.key);
        }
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

  List<WhisperNote> whispersFor(PhotoItem photo) => <WhisperNote>[
    ...photo.presetWhispers,
    ...(_userWhispers[photo.id] ?? const <WhisperNote>[]),
  ];

  Iterable<WhisperNote> userWhispersFor(String photoId) sync* {
    yield* _userWhispers[photoId] ?? const <WhisperNote>[];
  }

  void addHeart(String photoId) {
    addHearts(photoId);
    notifyListeners();
  }

  void addHearts(String photoId, {int count = 1}) {
    if (count <= 0) return;
    _hearts[photoId] = extraHeartsFor(photoId) + count;
    _heartNotifiers[photoId]?.value = extraHeartsFor(photoId);
    _updateTotal();
    _scheduleWrite();
  }

  void markFlipDiscovered() {
    if (_hasDiscoveredFlip) return;
    _hasDiscoveredFlip = true;
    notifyListeners();
    _scheduleWrite();
  }

  void addWhisper({
    required String photoId,
    required String author,
    required String text,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final note = WhisperNote(
      author: author,
      text: trimmed,
      timeLabel: '$hh:$mm',
      isUserCreated: true,
    );
    _userWhispers.putIfAbsent(photoId, () => <WhisperNote>[]).add(note);
    notifyListeners();
    _scheduleWrite();
  }

  void _updateTotal() {
    totalExtraHeartsNotifier.value = _hearts.values.fold<int>(
      0,
      (total, count) => total + count,
    );
  }

  /// 清理已确认删除照片的孤儿心动、悄悄话与局部计数监听。
  bool removePhotoInteractions(Iterable<String> photoIds) {
    var changed = false;
    for (final photoId in photoIds) {
      if (_hearts.remove(photoId) != null) {
        changed = true;
      }
      if (_userWhispers.remove(photoId) != null) {
        changed = true;
      }
      final notifier = _heartNotifiers.remove(photoId);
      if (notifier != null) {
        notifier.value = 0;
        // ignore: invalid_use_of_protected_member
        if (!notifier.hasListeners) {
          notifier.dispose();
        }
      }
    }
    if (!changed) return false;
    _updateTotal();
    if (!_disposed) {
      notifyListeners();
    }
    _scheduleWrite();
    return true;
  }

  /// 依据当前全库有效照片 ID 对账清理历史遗留孤儿互动数据。
  bool purgeMissingPhotoIds(Set<String> activePhotoIds) {
    final orphanIds = <String>{
      for (final id in _hearts.keys)
        if (!activePhotoIds.contains(id)) id,
      for (final id in _userWhispers.keys)
        if (!activePhotoIds.contains(id)) id,
    };
    if (orphanIds.isEmpty) return false;
    return removePhotoInteractions(orphanIds);
  }

  void _scheduleWrite() {
    _version++;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      _debounce = null;
      unawaited(_persist());
    });
  }

  /// Saves all revisions pending at the time of this call.
  Future<void> flush() {
    _debounce?.cancel();
    _debounce = null;
    return _persist(flushVersion: _version);
  }

  Future<void> removePhotoInteractionsDurably(Set<String> photoIds) async {
    await load();
    if (_disposed) throw StateError('Interaction store is closed');
    removePhotoInteractions(photoIds);
    final targetVersion = _version;
    await flush();
    if (_persistedVersion < targetVersion) {
      throw StateError('Unable to persist interaction cleanup');
    }
  }

  Future<void> _persist({int? flushVersion}) async {
    final reloadEpoch = _reloadEpoch;
    if (_version == _persistedVersion) return;
    if (_loadFailed) return;
    try {
      await load();
    } catch (_) {
      // Automatic persistence must never overwrite data after a failed read.
      return;
    }
    if (reloadEpoch != _reloadEpoch) return;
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
      if (!succeeded) return;
    }
  }

  Future<bool> _writeSnapshot() async {
    final version = _version;
    final reloadEpoch = _reloadEpoch;
    final payload = <String, dynamic>{
      'schemaVersion': currentSchemaVersion,
      'hearts': _hearts,
      'whispers': _userWhispers.map(
        (key, value) => MapEntry(key, value.map((w) => w.toJson()).toList()),
      ),
      'hasDiscoveredFlip': _hasDiscoveredFlip,
    };
    try {
      final result = await _channel.invokeMethod<bool>(
        'write',
        <String, dynamic>{'content': jsonEncode(payload)},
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
  void dispose() {
    _disposed = true;
    unawaited(flush());
    for (final notifier in _heartNotifiers.values) {
      notifier.dispose();
    }
    totalExtraHeartsNotifier.dispose();
    super.dispose();
  }
}
