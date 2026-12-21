import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

/// A filtered view of a local import batch.
class ImportTriageBatch {
  const ImportTriageBatch({
    required this.id,
    required this.createdAtMs,
    required this.pendingPhotoIds,
    required this.completedPhotoIds,
  });

  final String id;
  final int createdAtMs;
  final List<String> pendingPhotoIds;
  final List<String> completedPhotoIds;
}

class _Batch {
  _Batch(this.id, this.createdAtMs, this.photos, this.completed);
  final String id;
  final int createdAtMs;
  final List<String> photos;
  final Set<String> completed;
}

/// Private, durable local triage metadata. Callers must recheck visibility.
class ImportTriageStore {
  ImportTriageStore._();
  static final ImportTriageStore instance = ImportTriageStore._();
  factory ImportTriageStore.forTesting() => ImportTriageStore._();

  static const _channel = MethodChannel('couple_photo_prototype/storage');
  static const _file = 'import_triage_state.json';
  Future<void>? _tail;

  Future<T> _serialized<T>(Future<T> Function() action) {
    final previous = _tail;
    final Future<T> result = previous == null
        ? Future<T>.sync(action)
        : previous.then((_) => action());
    late final Future<void> next;
    next = result.then<void>(
      (_) {
        if (identical(_tail, next)) _tail = null;
      },
      onError: (Object error, StackTrace stack) {
        if (identical(_tail, next)) _tail = null;
      },
    );
    _tail = next;
    return result;
  }

  static bool _validId(Object? id) =>
      id is String && id.isNotEmpty && id.length <= 256;

  Future<List<_Batch>> _load() async {
    final response = await _channel.invokeMethod<Object?>(
      'readDetailed',
      const {'fileName': _file},
    );
    if (response is! Map ||
        response['ok'] != true ||
        response['exists'] is! bool) {
      throw const FormatException('Import triage read failed');
    }
    if (response['exists'] == false) {
      return <_Batch>[];
    }
    final content = response['content'];
    if (content is! String) {
      throw const FormatException('Import triage content unavailable');
    }
    final decoded = jsonDecode(content);
    if (decoded is! Map ||
        decoded['version'] != 1 ||
        decoded['batches'] is! List) {
      throw const FormatException('Invalid import triage state');
    }
    final batches = <_Batch>[];
    final batchIds = <String>{};
    for (final raw in decoded['batches'] as List) {
      if (raw is! Map ||
          !_validId(raw['id']) ||
          raw['createdAtMs'] is! int ||
          (raw['createdAtMs'] as int) < 0 ||
          raw['photos'] is! List ||
          raw['completed'] is! List) {
        throw const FormatException('Invalid import triage batch');
      }
      final id = raw['id'] as String;
      final photos = raw['photos'] as List;
      final completed = raw['completed'] as List;
      if (!batchIds.add(id) ||
          photos.any((v) => !_validId(v)) ||
          completed.any((v) => !_validId(v))) {
        throw const FormatException('Invalid import triage identities');
      }
      final ids = photos.cast<String>();
      final done = completed.cast<String>().toSet();
      if (ids.toSet().length != ids.length ||
          done.length != completed.length ||
          !ids.toSet().containsAll(done)) {
        throw const FormatException('Invalid import triage progress');
      }
      batches.add(_Batch(id, raw['createdAtMs'] as int, List.of(ids), done));
    }
    return batches;
  }

  Future<void> _save(List<_Batch> batches) async {
    final content = jsonEncode({
      'version': 1,
      'batches': [
        for (final batch in batches)
          {
            'id': batch.id,
            'createdAtMs': batch.createdAtMs,
            'photos': batch.photos,
            'completed': batch.completed.toList(),
          },
      ],
    });
    final response = await _channel.invokeMethod<Object?>('writeDetailed', {
      'fileName': _file,
      'content': content,
    });
    if (response is! Map || response['ok'] != true) {
      throw StateError('Import triage write failed');
    }
  }

  /// Called only after the imported photos have been committed to the library.
  Future<void> recordBatch({
    required String id,
    required int createdAtMs,
    required Iterable<String> photoIds,
  }) => _serialized(() async {
    final ids = photoIds.toSet().toList();
    if (!_validId(id) || createdAtMs < 0 || ids.any((id) => !_validId(id))) {
      throw ArgumentError('Invalid import batch');
    }
    if (ids.isEmpty) return;
    final current = await _load();
    final existing = current.where((batch) => batch.id == id).firstOrNull;
    if (existing != null) {
      if (existing.photos.length != ids.length ||
          !existing.photos.toSet().containsAll(ids)) {
        throw StateError('Import batch identity already exists');
      }
      return;
    }
    await _save([...current, _Batch(id, createdAtMs, ids, <String>{})]);
  });

  /// Records an immutable per-operation triage chunk after durable library commit.
  /// Excludes any photo IDs already tracked (pending or completed) in existing
  /// triage batches so recovery never duplicates triage or resurrects completed
  /// photos, and never appends different sets under an existing batch ID.
  Future<void> recordOperationChunk({
    required String operationId,
    required int createdAtMs,
    required Iterable<String> photoIds,
  }) => _serialized(() async {
    final cleanOpId = operationId.trim();
    final ids = photoIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (!_validId(cleanOpId) ||
        createdAtMs < 0 ||
        ids.any((id) => !_validId(id))) {
      throw ArgumentError('Invalid operation triage chunk');
    }
    if (ids.isEmpty) return;
    final current = await _load();
    final alreadyTracked = <String>{
      for (final batch in current) ...batch.photos,
    };
    final untracked = ids
        .where((id) => !alreadyTracked.contains(id))
        .toList(growable: false);
    if (untracked.isEmpty) return;

    final existingIds = current.map((batch) => batch.id).toSet();
    final baseId = 'op_triage:$cleanOpId';
    var chunkId = baseId;
    var attempt = 1;
    while (existingIds.contains(chunkId)) {
      chunkId = '$baseId:a${attempt++}';
    }
    await _save([...current, _Batch(chunkId, createdAtMs, untracked, <String>{})]);
  });

  /// Visibility must be checked against the current library and active identity.
  Future<List<ImportTriageBatch>> visibleBatches(
    bool Function(String photoId) canView,
  ) => _serialized(() async {
    final batches = await _load();
    final result = <ImportTriageBatch>[];
    for (final batch in batches) {
      final visible = <String>[];
      for (final id in batch.photos) {
        try {
          if (canView(id)) visible.add(id);
        } catch (_) {
          // A failed authorization check never exposes an item.
        }
      }
      if (visible.isEmpty) continue;
      result.add(
        ImportTriageBatch(
          id: batch.id,
          createdAtMs: batch.createdAtMs,
          pendingPhotoIds: List.unmodifiable(
            visible.where((id) => !batch.completed.contains(id)),
          ),
          completedPhotoIds: List.unmodifiable(
            visible.where(batch.completed.contains),
          ),
        ),
      );
    }
    return List.unmodifiable(result);
  });

  /// Returns the number actually changed after rechecking current visibility.
  Future<int> setCompleted({
    required String batchId,
    Set<String>? reportPhotoIds,
    required Iterable<String> photoIds,
    required bool completed,
    required bool Function(String photoId) canView,
  }) => _serialized(() async {
    final current = await _load();
    final requested = photoIds.toSet();
    final updated = List<_Batch>.of(current);
    var changed = 0;
    // One report can own many immutable chunks, including recovered operations.
    for (var index = 0; index < current.length; index++) {
      final batch = current[index];
      if (reportPhotoIds == null && batch.id != batchId) continue;
      final next = Set<String>.of(batch.completed);
      for (final id in batch.photos) {
        if (!requested.contains(id) ||
            (reportPhotoIds != null && !reportPhotoIds.contains(id))) {
          continue;
        }
        var visible = false;
        try {
          visible = canView(id);
        } catch (_) {}
        if (!visible) continue;
        if (completed ? next.add(id) : next.remove(id)) changed++;
      }
      updated[index] = _Batch(batch.id, batch.createdAtMs, batch.photos, next);
    }
    if (changed == 0) return 0;
    await _save(updated);
    return changed;
  });
}
