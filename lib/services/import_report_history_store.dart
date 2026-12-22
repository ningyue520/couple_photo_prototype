import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef _Json = Map<String, dynamic>;

const _unknown = 'needs_verification';
const _states = {'imported', 'failed', 'exact_skipped', 'cancelled', _unknown};
final _identifier = RegExp(r'^[a-zA-Z0-9_.:-]{1,256}$');
bool _id(Object? value) =>
    value is String &&
    _identifier.hasMatch(value) &&
    !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(value);

/// Read-only batch projection. URI grants and native paths never enter it.
class ImportReport {
  ImportReport._(this._data);
  final _Json _data;
  String get batchId => _data['batchId'];
  String? get parentBatchId => _data['parentBatchId'];
  String get targetAlbumId => _data['targetAlbumId'];
  int get createdAtMs => _data['createdAtMs'];
  List get _items => _data['items'];
  int get totalRequested => _items.length;
  int _count(String state) => _items.where((i) => i['state'] == state).length;
  int get imported => _count('imported');
  int get skipped => _count('exact_skipped');
  int get failed => _count('failed');
  int get cancelled => _count('cancelled');
  int get needsVerification => _count(_unknown);
  List<int> get failedIndices => [
    for (var i = 0; i < totalRequested; i++)
      if (_items[i]['state'] == 'failed') i,
  ];
  Map<int, String> get failureCodes => {
    for (final i in failedIndices) i: _items[i]['code'] ?? 'unknown',
  };
  Iterable<String> get photoIds =>
      _items.map((i) => i['photoId']).whereType<String>();
  Set<String> get importedPhotoIds => _items
      .where((item) => item['state'] == 'imported')
      .map((item) => item['photoId'])
      .whereType<String>()
      .toSet();
  bool get ackPending =>
      (_data['chunks'] as List).any((c) => c['ackPending'] == true);
  bool get settled =>
      !ackPending && needsVerification == 0 && _data['finished'] == true;
  List<int> indicesFor(String op) =>
      List<int>.from(_chunk(_data, op)?['indices'] ?? const []);
  bool committed(String op) => _chunk(_data, op)?['committed'] == true;
  bool chunkResolved(String op) =>
      committed(op) &&
      indicesFor(op).every((i) => _items[i]['state'] != _unknown);
  bool matches(String op, int? chunk, int? attempt, List<int> indices) {
    final c = _chunk(_data, op);
    return c != null &&
        c['chunkIndex'] == chunk &&
        c['attemptId'] == attempt &&
        listEquals(indicesFor(op), indices);
  }

  bool owns(String op) => _chunk(_data, op) != null;
}

_Json? _chunk(_Json batch, String op) => (batch['chunks'] as List)
    .whereType<_Json>()
    .where((c) => c['operationId'] == op)
    .firstOrNull;

/// Serialized atomic snapshots. Publish only after Android confirms the write.
class ImportReportHistoryStore extends ChangeNotifier {
  ImportReportHistoryStore._();
  static final instance = ImportReportHistoryStore._();
  factory ImportReportHistoryStore.forTesting() => ImportReportHistoryStore._();
  static const _channel = MethodChannel('couple_photo_prototype/storage');
  static const _file = 'import_report_history.json';
  Future<void>? _tail;
  int _epoch = 0;
  bool _loaded = false;
  bool loadFailed = false;
  List<ImportReport> reports = const [];
  int get libraryEpoch => _epoch;

  Future<bool> _run([bool Function(List<_Json>)? change]) {
    final epoch = _epoch;
    Future<bool> execute() async {
      if (epoch != _epoch) return false;
      try {
        if (!_loaded || change == null) {
          final response = await _channel.invokeMapMethod<String, dynamic>(
            'readDetailed',
            const {'fileName': _file},
          );
          if (epoch != _epoch) return false;
          if (response?['ok'] != true || response?['exists'] is! bool) {
            throw const FormatException();
          }
          final data = response!['exists'] == false
              ? {'version': 1, 'batches': []}
              : jsonDecode(response['content']);
          if (data['version'] != 1) throw const FormatException();
          final next = (data['batches'] as List).cast<_Json>();
          _validate(next);
          _publish(next);
        }
        if (change == null) return true;
        if (epoch != _epoch) return false;
        final next = (jsonDecode(
          jsonEncode(reports.map((r) => r._data).toList()),
        ) as List).cast<_Json>();
        if (!change(next)) return false;
        _validate(next);
        final result = await _channel.invokeMapMethod<String, dynamic>(
          'writeDetailed',
          {
            'fileName': _file,
            'content': jsonEncode({'version': 1, 'batches': next}),
          },
        );
        if (epoch != _epoch) return false;
        if (result?['ok'] != true) throw StateError('Report not saved');
        _publish(next);
        return true;
      } catch (_) {
        if (epoch == _epoch) {
          loadFailed = true;
          _loaded = false;
          notifyListeners();
        }
        return false;
      }
    }

    final previous = _tail;
    final task = previous == null ? execute() : previous.then((_) => execute());
    late Future<void> end;
    end = task.then((_) {
      if (identical(_tail, end)) _tail = null;
    });
    _tail = end;
    return task;
  }

  void _publish(List<_Json> next) {
    reports = List.unmodifiable(next.map(ImportReport._));
    loadFailed = false;
    _loaded = true;
    notifyListeners();
  }

  static void _validate(List<_Json> records) {
    final ids = <String>{}, ops = <String>{};
    for (final b in records) {
      if (!_id(b['batchId']) ||
          !ids.add(b['batchId']) ||
          !_id(b['targetAlbumId']) ||
          b['parentBatchId'] != null && !_id(b['parentBatchId']) ||
          b['createdAtMs'] is! int ||
          b['finished'] is! bool ||
          (b['items'] as List).isEmpty) {
        throw const FormatException();
      }
      for (final i in b['items']) {
        if (!_states.contains(i['state']) ||
            i['photoId'] != null && !_id(i['photoId']) ||
            i['code'] != null && !_codes.contains(i['code'])) {
          throw const FormatException();
        }
      }
      for (final c in b['chunks'] as List) {
        final indices = (c['indices'] as List).cast<int>();
        if (!_id(c['operationId']) ||
            !ops.add(c['operationId']) ||
            c['ackPending'] is! bool ||
            c['committed'] is! bool ||
            c['attemptId'] is! int ||
            c['chunkIndex'] is! int ||
            indices.isEmpty ||
            indices.toSet().length != indices.length ||
            indices.any((i) => i < 0 || i >= b['items'].length)) {
          throw const FormatException();
        }
      }
    }
  }

  Future<void> load() async {
    await _run();
  }

  Future<void> resetForLibraryRestore() async {
    _epoch++;
    reports = const [];
    loadFailed = false;
    _loaded = false;
    notifyListeners();
    await _tail;
  }

  Future<bool> beginBatch({
    required String batchId,
    String? parentBatchId,
    required String targetAlbumId,
    required int totalRequested,
  }) => _run((list) {
    if (totalRequested <= 0 || list.any((b) => b['batchId'] == batchId)) {
      return false;
    }
    list.insert(0, {
      'batchId': batchId,
      'targetAlbumId': targetAlbumId,
      'parentBatchId': parentBatchId,
      'createdAtMs': DateTime.now().millisecondsSinceEpoch,
      'finished': false,
      'items': List.generate(
        totalRequested,
        (_) => <String, dynamic>{'state': _unknown},
      ),
      'chunks': <dynamic>[],
    });
    return true;
  });

  Future<bool> planChunk({
    required String batchId,
    required String operationId,
    required int chunkIndex,
    required int attemptId,
    required List<int> sourceIndices,
  }) => _run((list) {
    final b = list.where((b) => b['batchId'] == batchId).firstOrNull;
    if (b == null ||
        list.any((x) => _chunk(x, operationId) != null) ||
        sourceIndices.isEmpty ||
        chunkIndex < 0 ||
        attemptId < 0) {
      return false;
    }
    final items = b['items'] as List;
    for (final i in sourceIndices) {
      if (i < 0 ||
          i >= items.length ||
          !{_unknown, 'failed'}.contains(items[i]['state'])) {
        return false;
      }
      if ((b['chunks'] as List).any(
        (c) =>
            c['indices'].contains(i) &&
            (c['committed'] != true ||
                c['ackPending'] == true ||
                items[i]['state'] != 'failed'),
      )) {
        return false;
      }
    }
    for (final i in sourceIndices) {
      items[i] = <String, dynamic>{'state': _unknown};
    }
    b['finished'] = false;
    b['chunks'].add({
      'operationId': operationId,
      'chunkIndex': chunkIndex,
      'attemptId': attemptId,
      'indices': sourceIndices,
      'committed': false,
      'ackPending': false,
    });
    return true;
  });

  static const _codes = {
    'permission_denied',
    'read_failed',
    'copy_failed',
    'decode_failed',
    'unsupported',
    'storage_full',
    'disk_full',
    'missing_file',
    'skip_cleanup_failed',
    'not_found',
    'invalid_uri',
    'unknown',
    'io_error',
    'invalid_image',
  };
  Future<bool> commitChunk({
    required String batchId,
    required String operationId,
    required Map<int, String> outcomes,
    required bool ackPending,
    Map<int, String> photoIds = const {},
    Map<int, String> failureCodes = const {},
  }) => _run((list) {
    final b = list.where((b) => b['batchId'] == batchId).firstOrNull;
    if (b == null) return false;
    final c = _chunk(b, operationId);
    if (c == null || c['committed'] == true) return false;
    final indices = (c['indices'] as List).cast<int>();
    if (outcomes.keys.any((i) => !indices.contains(i))) return false;
    for (final i in indices) {
      final state = outcomes[i] ?? _unknown;
      if (!_states.contains(state)) return false;
      final code = failureCodes[i];
      b['items'][i] = <String, dynamic>{
        'state': state,
        if (_id(photoIds[i]) &&
            (state == 'imported' || state == 'exact_skipped'))
          'photoId': photoIds[i],
        if (state == 'failed') 'code': _codes.contains(code) ? code : 'unknown',
      };
    }
    c['committed'] = true;
    c['ackPending'] = ackPending;
    return true;
  });

  Future<bool> markAcknowledged({
    required String batchId,
    required String operationId,
  }) => _run((list) {
    final b = list.where((b) => b['batchId'] == batchId).firstOrNull;
    if (b == null) return false;
    final c = _chunk(b, operationId);
    if (c == null || c['committed'] != true) return false;
    c['ackPending'] = false;
    return true;
  });

  Future<bool> resolveChunk({
    required String batchId,
    required String operationId,
    required Map<int, String> outcomes,
    Map<int, String> photoIds = const {},
    Map<int, String> failureCodes = const {},
  }) => _run((list) {
    final batch = list.where((b) => b['batchId'] == batchId).firstOrNull;
    if (batch == null) return false;
    final chunk = _chunk(batch, operationId);
    if (chunk == null ||
        chunk['committed'] != true ||
        chunk['ackPending'] != true) {
      return false;
    }
    final indices = (chunk['indices'] as List).cast<int>();
    if (outcomes.length != indices.length ||
        !indices.every(outcomes.containsKey)) {
      return false;
    }
    for (final i in indices) {
      final state = outcomes[i];
      if (state == null || !_states.contains(state) || state == _unknown) {
        return false;
      }
      final item = batch['items'][i];
      if (item['state'] != _unknown &&
          (item['state'] != state ||
              (photoIds[i] != null && item['photoId'] != photoIds[i]))) {
        return false;
      }
      if ((state == 'imported' || state == 'exact_skipped') &&
          !_id(photoIds[i])) {
        return false;
      }
    }
    for (final i in indices) {
      if (batch['items'][i]['state'] != _unknown) continue;
      final state = outcomes[i]!;
      final code = failureCodes[i];
      batch['items'][i] = <String, dynamic>{
        'state': state,
        if (state == 'imported' || state == 'exact_skipped')
          'photoId': photoIds[i],
        if (state == 'failed') 'code': _codes.contains(code) ? code : 'unknown',
      };
    }
    return true;
  });

  Future<bool> finishBatch({
    required String batchId,
    required Map<int, String> remainingOutcomes,
  }) => _run((list) {
    final b = list.where((b) => b['batchId'] == batchId).firstOrNull;
    if (b == null) return false;
    for (final entry in remainingOutcomes.entries) {
      final i = entry.key;
      if (i < 0 || i >= b['items'].length || !_states.contains(entry.value)) {
        return false;
      }
      if (b['items'][i]['state'] == _unknown &&
          !(b['chunks'] as List).any((c) => c['indices'].contains(i))) {
        b['items'][i]['state'] = entry.value;
      }
    }
    b['finished'] = true;
    return true;
  });

  Future<bool> clearSettled({
    Set<String>? batchIds,
    bool Function(ImportReport)? canClear,
  }) => _run((list) {
    list.removeWhere((b) {
      final r = ImportReport._(b);
      return r.settled &&
          (batchIds == null || batchIds.contains(r.batchId)) &&
          (canClear == null || canClear(r));
    });
    return true;
  });
}
