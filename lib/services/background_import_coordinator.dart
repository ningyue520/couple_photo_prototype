import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'album_library_store.dart';
import 'diagnostic_log_service.dart';
import 'import_triage_store.dart';
import 'import_report_history_store.dart';
import 'media_import_service.dart';

/// 后台非阻塞导入队列运行态枚举。
enum BackgroundImportStatus {
  idle,
  running,
  cancelling,
  completed,
  partial,
  cancelled,
  failed,
}

/// 单条导入失败项脱敏摘要（严禁包含原始本地绝对路径或敏感信息）。
@immutable
class BackgroundImportFailureRecord {
  const BackgroundImportFailureRecord({
    required this.itemId,
    required this.displayName,
    required this.errorCode,
    required this.retryable,
  });

  final String itemId;
  final String displayName;
  final String errorCode;
  final bool retryable;
}

/// 单次后台队列导入任务完成后的汇总报告。
@immutable
class BackgroundImportSummary {
  const BackgroundImportSummary({
    required this.taskId,
    required this.targetAlbumId,
    required this.targetAlbumTitle,
    required this.totalRequested,
    required this.succeededCount,
    required this.failedCount,
    required this.cancelled,
    required this.importedRecords,
    this.persistenceFailed = false,
    this.persistenceErrorCode,
    this.retryableCount = 0,
    this.skippedCount = 0,
    this.failureRecords = const <BackgroundImportFailureRecord>[],
  });

  final String taskId;
  final String targetAlbumId;
  final String targetAlbumTitle;
  final int totalRequested;
  final int succeededCount;
  final int failedCount;
  final bool cancelled;
  final List<ImportedPhotoRecord> importedRecords;
  final bool persistenceFailed;
  final String? persistenceErrorCode;

  /// Explicit failures that can be retried while the source grants remain valid.
  final int retryableCount;
  final int skippedCount;
  final List<BackgroundImportFailureRecord> failureRecords;
}

/// 后台队列实时不可变状态快照（驱动顶部 [FloatingImportProgressPill] 进度胶囊）。
@immutable
class BackgroundImportState {
  const BackgroundImportState({
    this.status = BackgroundImportStatus.idle,
    this.activeTaskId,
    this.targetAlbumId,
    this.targetAlbumTitle,
    this.processed = 0,
    this.total = 0,
    this.succeeded = 0,
    this.failed = 0,
    this.queuedTaskCount = 0,
    this.lastSummary,
  });

  static const BackgroundImportState idle = BackgroundImportState();

  final BackgroundImportStatus status;
  final String? activeTaskId;
  final String? targetAlbumId;
  final String? targetAlbumTitle;
  final int processed;
  final int total;
  final int succeeded;
  final int failed;
  final int queuedTaskCount;
  final BackgroundImportSummary? lastSummary;

  bool get isActive =>
      status == BackgroundImportStatus.running ||
      status == BackgroundImportStatus.cancelling;

  bool get isVisible => status != BackgroundImportStatus.idle;

  double get progress {
    if (total <= 0) return 0.0;
    return (processed / total).clamp(0.0, 1.0);
  }

  String get displayLabel {
    switch (status) {
      case BackgroundImportStatus.idle:
        return '';
      case BackgroundImportStatus.running:
        final suffix = queuedTaskCount > 0 ? ' · 排队 $queuedTaskCount' : '';
        return '正在收入 $processed/$total$suffix';
      case BackgroundImportStatus.cancelling:
        return '正在停止收入 $processed/$total';
      case BackgroundImportStatus.completed:
        if (lastSummary?.persistenceFailed == true) {
          return '已收入 $succeeded 张，存储异常待保存';
        }
        final skipped = lastSummary?.skippedCount ?? 0;
        return skipped > 0
            ? '已收入 $succeeded 张，重复跳过 $skipped 张'
            : '已收入 $succeeded 张照片';
      case BackgroundImportStatus.partial:
        if (lastSummary?.persistenceFailed == true) {
          return '已收入 $succeeded 张，存储异常待保存';
        }
        final skipped = lastSummary?.skippedCount ?? 0;
        return skipped > 0
            ? '已收入 $succeeded 张，重复跳过 $skipped 张，失败 $failed 张'
            : '已收入 $succeeded 张，失败 $failed 张';
      case BackgroundImportStatus.cancelled:
        return succeeded > 0 ? '已停止，保留已收入 $succeeded 张' : '已取消本次导入';
      case BackgroundImportStatus.failed:
        return '导入未完成，请稍后重试';
    }
  }

  BackgroundImportState copyWith({
    BackgroundImportStatus? status,
    String? activeTaskId,
    bool clearActiveTask = false,
    String? targetAlbumId,
    String? targetAlbumTitle,
    int? processed,
    int? total,
    int? succeeded,
    int? failed,
    int? queuedTaskCount,
    BackgroundImportSummary? lastSummary,
  }) {
    return BackgroundImportState(
      status: status ?? this.status,
      activeTaskId: clearActiveTask
          ? null
          : (activeTaskId ?? this.activeTaskId),
      targetAlbumId: clearActiveTask
          ? null
          : (targetAlbumId ?? this.targetAlbumId),
      targetAlbumTitle: clearActiveTask
          ? null
          : (targetAlbumTitle ?? this.targetAlbumTitle),
      processed: processed ?? this.processed,
      total: total ?? this.total,
      succeeded: succeeded ?? this.succeeded,
      failed: failed ?? this.failed,
      queuedTaskCount: queuedTaskCount ?? this.queuedTaskCount,
      lastSummary: lastSummary ?? this.lastSummary,
    );
  }
}

typedef BackgroundBatchUriImporter = Future<MediaImportResult> Function(
  List<String> uris, {
  required bool spaceSaver,
  required int maxCount,
});

typedef BackgroundImportAcknowledge = Future<bool> Function(String operationId);

typedef BackgroundBatchCommittedCallback = FutureOr<void> Function(
  String targetAlbumId,
  List<ImportedPhotoRecord> records,
);

typedef BackgroundImportCompletedCallback = FutureOr<void> Function(
  BackgroundImportSummary summary,
);

class _QueuedImportTask {
  _QueuedImportTask({
    required this.taskId,
    required this.uris,
    required this.targetAlbumId,
    required this.targetAlbumTitle,
    required this.spaceSaver,
    required this.chunkSize,
    this.libraryStore,
    this.onBatchImported,
    this.onCompleted,
    this.parentBatchId,
    this.reportBatchId,
    this.sourceIndices,
    this.attemptId = 0,
  });

  final String taskId;
  final List<String> uris;
  final String targetAlbumId;
  final String targetAlbumTitle;
  final bool spaceSaver;
  final int chunkSize;
  final AlbumLibraryStore? libraryStore;
  final BackgroundBatchCommittedCallback? onBatchImported;
  final BackgroundImportCompletedCallback? onCompleted;
  final String? parentBatchId;
  final String? reportBatchId;
  final List<int>? sourceIndices;
  final int attemptId;

  bool cancelled = false;
}

class _RetryableImport {
  _RetryableImport(
    _QueuedImportTask task,
    this.uris,
    this.indices,
    this.libraryEpoch,
  ) : taskId = task.taskId,
      targetAlbumId = task.targetAlbumId,
      spaceSaver = task.spaceSaver,
      chunkSize = task.chunkSize,
      requiresLibrary = task.libraryStore != null,
      reportBatchId = task.reportBatchId ?? task.taskId,
      attemptId = task.attemptId + 1;

  final String taskId;
  final String targetAlbumId;
  final bool spaceSaver;
  final int chunkSize;
  final bool requiresLibrary;
  final List<String> uris;
  final List<int> indices;
  final String reportBatchId;
  final int attemptId;
  final int? libraryEpoch;
}

/// V10.0 后台非阻塞队列导入协调器：
/// - 选图确认或系统分享收图后即刻提交后台分批拷贝与落库，零全屏锁屏干等；
/// - 每完成一个小分片（默认 8 张）即刻回调落盘并实时渐显至相册与时间线；
/// - 支持 FIFO 多任务排队、随时取消当前任务/清空队列、实时进度流与自动收尾。
class BackgroundImportCoordinator {
  BackgroundImportCoordinator._({
    BackgroundBatchUriImporter? batchImporter,
    BackgroundImportAcknowledge? acknowledgeImporter,
    this._triageStore,
    this._reportStore,
    this.completedDisplayDuration = const Duration(milliseconds: 2400),
  }) : _batchImporter = batchImporter ?? _defaultBatchImporter,
       _acknowledgeImporter =
           acknowledgeImporter ?? MediaImportService.instance.acknowledgeImport;

  factory BackgroundImportCoordinator.forTesting({
    BackgroundBatchUriImporter? batchImporter,
    BackgroundImportAcknowledge? acknowledgeImporter,
    ImportTriageStore? triageStore,
    ImportReportHistoryStore? reportStore,
    Duration completedDisplayDuration = const Duration(milliseconds: 2400),
  }) {
    return BackgroundImportCoordinator._(
      batchImporter: batchImporter,
      acknowledgeImporter: acknowledgeImporter,
      triageStore: triageStore,
      reportStore: reportStore,
      completedDisplayDuration: completedDisplayDuration,
    );
  }

  static final BackgroundImportCoordinator instance =
      BackgroundImportCoordinator._(
        triageStore: ImportTriageStore.instance,
        reportStore: ImportReportHistoryStore.instance,
      );

  static Future<MediaImportResult> _defaultBatchImporter(
    List<String> uris, {
    required bool spaceSaver,
    required int maxCount,
  }) {
    return MediaImportService.instance.importUrisDetailed(
      uris,
      spaceSaver: spaceSaver,
      maxCount: maxCount,
    );
  }

  final BackgroundBatchUriImporter _batchImporter;
  final BackgroundImportAcknowledge _acknowledgeImporter;
  final ImportTriageStore? _triageStore;
  final ImportReportHistoryStore? _reportStore;
  final Duration completedDisplayDuration;

  final ValueNotifier<BackgroundImportState> _stateNotifier =
      ValueNotifier<BackgroundImportState>(BackgroundImportState.idle);
  final StreamController<BackgroundImportState> _streamController =
      StreamController<BackgroundImportState>.broadcast();
  final Queue<_QueuedImportTask> _queue = Queue<_QueuedImportTask>();

  _QueuedImportTask? _activeTask;
  bool _pumping = false;
  bool _libraryRestoreInProgress = false;
  int _libraryRestoreEpoch = 0;
  int _pendingImportActions = 0;
  int _taskSeq = 0;
  int _resetGeneration = 0;
  Timer? _autoDismissTimer;
  StreamSubscription<MediaImportProgress>? _nativeProgressSub;
  final LinkedHashMap<String, _RetryableImport> _retryableImports =
      LinkedHashMap();

  ValueListenable<BackgroundImportState> get stateListenable => _stateNotifier;

  BackgroundImportState get state => _stateNotifier.value;

  Stream<BackgroundImportState> get stateStream => _streamController.stream;

  bool get hasActiveOrQueuedWork => _activeTask != null || _queue.isNotEmpty;
  bool get isLibraryRestoreInProgress => _libraryRestoreInProgress;
  int get libraryRestoreEpoch => _libraryRestoreEpoch;

  /// Excludes imports for the full restore and reload window.
  bool tryBeginLibraryRestore() {
    if (_libraryRestoreInProgress ||
        _pendingImportActions != 0 ||
        hasActiveOrQueuedWork ||
        _pumping) {
      return false;
    }
    _libraryRestoreInProgress = true;
    _libraryRestoreEpoch++;
    return true;
  }

  void endLibraryRestore() {
    _libraryRestoreInProgress = false;
  }

  /// Keeps manual recovery and staging cleanup outside library replacement.
  bool tryBeginPendingImportAction() {
    if (_libraryRestoreInProgress) return false;
    _pendingImportActions++;
    return true;
  }

  void endPendingImportAction() {
    assert(_pendingImportActions > 0);
    if (_pendingImportActions > 0) _pendingImportActions--;
  }

  /// Call only after the replacement has committed, while the gate is held.
  void resetForLibraryRestore() {
    if (!_libraryRestoreInProgress ||
        _pendingImportActions != 0 ||
        hasActiveOrQueuedWork ||
        _pumping) {
      throw StateError('Library restore requires an idle import coordinator');
    }
    _resetGeneration++;
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _retryableImports.clear();
    _emit(BackgroundImportState.idle);
  }

  int retryableCountForBatch(String batchId) {
    final retry = _retryableImports[batchId];
    if (retry == null) return 0;
    final report = _reportStore;
    if (report == null) return retry.uris.length;
    if (report.loadFailed || retry.libraryEpoch != report.libraryEpoch) {
      return 0;
    }
    final matches = report.reports.where(
      (item) => item.batchId == retry.reportBatchId,
    );
    if (matches.length != 1) return 0;
    final failed = matches.single.failedIndices.toSet();
    return retry.indices.every(failed.contains) ? retry.uris.length : 0;
  }

  /// Retries only explicitly identified failures from the latest completed task.
  /// Source permissions are rechecked by the native importer.
  String? retryFailed(
    String taskId, {
    AlbumLibraryStore? libraryStore,
    BackgroundBatchCommittedCallback? onBatchImported,
    BackgroundImportCompletedCallback? onCompleted,
  }) {
    final retry = _retryableImports[taskId];
    if (retry == null ||
        retryableCountForBatch(taskId) == 0 ||
        hasActiveOrQueuedWork ||
        (libraryStore == null &&
            (retry.requiresLibrary || onBatchImported == null)) ||
        (libraryStore != null &&
            (!libraryStore.isLoaded ||
                libraryStore.isStorageFrozen ||
                libraryStore.loadFailed ||
                libraryStore.albumById(retry.targetAlbumId) == null))) {
      return null;
    }
    _retryableImports.removeWhere((_, value) => identical(value, retry));
    return enqueueUriImport(
      uris: retry.uris,
      targetAlbumId: retry.targetAlbumId,
      targetAlbumTitle:
          libraryStore?.albumById(retry.targetAlbumId)?.title ?? '',
      spaceSaver: retry.spaceSaver,
      chunkSize: retry.chunkSize,
      libraryStore: libraryStore,
      onBatchImported: onBatchImported,
      onCompleted: onCompleted,
      reportBatchId: retry.reportBatchId,
      sourceIndices: retry.indices,
      attemptId: retry.attemptId,
    );
  }

  /// 将一批本地 Content URI 提交至后台非阻塞队列导入，立即返回任务 ID。
  String enqueueUriImport({
    required List<String> uris,
    required String targetAlbumId,
    String targetAlbumTitle = '',
    bool spaceSaver = false,
    int chunkSize = 8,
    AlbumLibraryStore? libraryStore,
    BackgroundBatchCommittedCallback? onBatchImported,
    BackgroundImportCompletedCallback? onCompleted,
    String? parentBatchId,
    String? reportBatchId,
    List<int>? sourceIndices,
    int attemptId = 0,
  }) {
    if (_libraryRestoreInProgress) {
      throw StateError('Cannot import while a library restore is in progress');
    }
    final cleanUris = uris
        .map((u) => u.trim())
        .where((u) => u.isNotEmpty)
        .toList(growable: false);
    final taskId =
        'bg_import_${DateTime.now().microsecondsSinceEpoch}_${++_taskSeq}';
    if (cleanUris.isEmpty) {
      return taskId;
    }

    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;

    final task = _QueuedImportTask(
      taskId: taskId,
      uris: cleanUris,
      targetAlbumId: targetAlbumId,
      targetAlbumTitle: targetAlbumTitle.trim(),
      spaceSaver: spaceSaver,
      chunkSize: chunkSize.clamp(1, MediaImportService.maxImportBatchSize),
      libraryStore: libraryStore,
      onBatchImported: onBatchImported,
      onCompleted: onCompleted,
      parentBatchId: parentBatchId,
      reportBatchId: reportBatchId,
      sourceIndices: sourceIndices,
      attemptId: attemptId,
    );
    _queue.addLast(task);

    if (_activeTask != null) {
      _emit(_stateNotifier.value.copyWith(queuedTaskCount: _queue.length));
    }

    if (!_pumping) {
      unawaited(_pumpQueue());
    }
    return taskId;
  }

  /// 取消当前正在进行的导入任务（已完成分片保留落库，剩余分片不再继续）。
  void cancelCurrent() {
    final active = _activeTask;
    if (active == null || active.cancelled) return;
    active.cancelled = true;
    _emit(
      _stateNotifier.value.copyWith(status: BackgroundImportStatus.cancelling),
    );
  }

  /// 取消当前任务并清空后续全部排队任务。
  void cancelAll() {
    _queue.clear();
    _retryableImports.clear();
    final active = _activeTask;
    if (active != null) {
      active.cancelled = true;
      _emit(
        _stateNotifier.value.copyWith(
          status: BackgroundImportStatus.cancelling,
          queuedTaskCount: 0,
        ),
      );
    } else {
      dismissBanner();
    }
  }

  /// 立即隐藏已结束状态的顶部提示胶囊。
  void dismissBanner() {
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    if (!_stateNotifier.value.isActive &&
        _stateNotifier.value.status != BackgroundImportStatus.idle) {
      _emit(BackgroundImportState.idle);
    }
  }

  /// 仅用于测试重置单例队列与定时器，防止跨用例状态污染。
  void resetForTesting() {
    _resetGeneration++;
    _libraryRestoreInProgress = false;
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _retryableImports.clear();
    _nativeProgressSub?.cancel();
    _nativeProgressSub = null;
    _queue.clear();
    final active = _activeTask;
    if (active != null) {
      active.cancelled = true;
    }
    _activeTask = null;
    _pumping = false;
    _emit(BackgroundImportState.idle);
  }

  void dispose() {
    resetForTesting();
    _stateNotifier.dispose();
    unawaited(_streamController.close());
  }

  Future<void> _pumpQueue() async {
    if (_pumping) return;
    final generation = _resetGeneration;
    _pumping = true;
    try {
      while (_queue.isNotEmpty && generation == _resetGeneration) {
        final task = _queue.removeFirst();
        _activeTask = task;
        await _runSingleTask(task, generation: generation);
        if (generation != _resetGeneration) return;
        _activeTask = null;
      }
    } finally {
      if (generation == _resetGeneration) {
        _pumping = false;
        _activeTask = null;
      }
    }
  }

  Future<void> _runSingleTask(
    _QueuedImportTask task, {
    required int generation,
  }) async {
    final total = task.uris.length;
    var processed = 0;
    var succeeded = 0;
    var failed = 0;
    var skipped = 0;
    final allImported = <ImportedPhotoRecord>[];
    final deferredAckOpIds = <String>[];
    final retryableUris = <String>[];
    final retryableIndices = <int>[];
    final failureRecords = <BackgroundImportFailureRecord>[];
    final seenUris = <String>{};
    final duplicateUris = <String>{};
    for (final uri in task.uris) {
      if (!seenUris.add(uri)) duplicateUris.add(uri);
    }
    var persistenceFailed = false;
    String? persistenceErrorCode;
    final report = _reportStore;
    final reportBatchId = task.reportBatchId ?? task.taskId;
    final sourceIndices =
        task.sourceIndices ?? List<int>.generate(total, (i) => i);
    var reportBatchOpened = report != null && task.reportBatchId != null;
    if (sourceIndices.length != total ||
        sourceIndices.toSet().length != total) {
      persistenceFailed = true;
      persistenceErrorCode = 'invalid_source_indices';
    } else if (report != null && task.reportBatchId == null) {
      try {
        if (!await report.beginBatch(
          batchId: reportBatchId,
          parentBatchId: task.parentBatchId,
          targetAlbumId: task.targetAlbumId,
          totalRequested: total,
        )) {
          persistenceFailed = true;
          persistenceErrorCode = 'report_write_failed';
        } else {
          reportBatchOpened = true;
        }
      } catch (_) {
        persistenceFailed = true;
        persistenceErrorCode = 'report_write_failed';
      }
    }

    _emit(
      BackgroundImportState(
        status: BackgroundImportStatus.running,
        activeTaskId: task.taskId,
        targetAlbumId: task.targetAlbumId,
        targetAlbumTitle: task.targetAlbumTitle,
        processed: 0,
        total: total,
        succeeded: 0,
        failed: 0,
        queuedTaskCount: _queue.length,
        lastSummary: _stateNotifier.value.lastSummary,
      ),
    );

    // 仅在使用真实原生服务时监听细粒度单张进度，测试注入 executor 保持零额外通道依赖。
    final bool useNativeStream = identical(
      _batchImporter,
      _defaultBatchImporter,
    );
    var chunkBaseProcessed = 0;
    if (useNativeStream) {
      _nativeProgressSub?.cancel();
      _nativeProgressSub = MediaImportService.instance
          .watchImportProgress()
          .listen((event) {
            if (!identical(_activeTask, task) || task.cancelled) return;
            final nextProcessed = (chunkBaseProcessed + event.processed).clamp(
              processed,
              total,
            );
            if (nextProcessed > processed) {
              _emit(
                _stateNotifier.value.copyWith(
                  processed: nextProcessed,
                  queuedTaskCount: _queue.length,
                ),
              );
            }
          });
    }

    try {
      for (var start = 0; start < total; start += task.chunkSize) {
        if (task.cancelled || persistenceFailed) break;
        final end = (start + task.chunkSize).clamp(0, total);
        final chunk = task.uris.sublist(start, end);
        chunkBaseProcessed = start;
        final chunkSourceIndices = sourceIndices.sublist(start, end);
        final chunkIndex = start ~/ task.chunkSize;
        final operationId = _newOperationId();
        final candidates = _exactSkipCandidates(task);
        if (report != null) {
          try {
            if (!await report.planChunk(
              batchId: reportBatchId,
              operationId: operationId,
              chunkIndex: chunkIndex,
              attemptId: task.attemptId,
              sourceIndices: chunkSourceIndices,
            )) {
              throw StateError('report_write_failed');
            }
          } catch (_) {
            persistenceFailed = true;
            persistenceErrorCode = 'report_write_failed';
            break;
          }
        }

        MediaImportResult result;
        try {
          result = useNativeStream && report != null
              ? await MediaImportService.instance.importUrisDetailed(
                  chunk,
                  spaceSaver: task.spaceSaver,
                  maxCount: chunk.length,
                  operationId: operationId,
                  batchId: reportBatchId,
                  chunkIndex: chunkIndex,
                  attemptId: task.attemptId,
                  sourceIndices: chunkSourceIndices,
                  exactSkipCandidates: candidates,
                )
              : await _batchImporter(
                  chunk,
                  spaceSaver: task.spaceSaver,
                  maxCount: chunk.length,
                );
        } catch (error) {
          DiagnosticLogService.instance.record(
            module: 'bg_import',
            action: 'chunk_import',
            code: 'exception',
          );
          result = MediaImportResult(
            operationId: null,
            status: MediaImportStatus.failure,
            photos: const <ImportedPhotoRecord>[],
            failureCount: chunk.length,
          );
        }

        if (result.photos.isNotEmpty) {
          allImported.addAll(result.photos);
          var batchCommitted =
              task.libraryStore == null && task.onBatchImported != null;
          try {
            if (task.libraryStore != null) {
              await task.libraryStore!.addPhotosToAlbum(
                task.targetAlbumId,
                result.photos,
              );
              final album = task.libraryStore!.albumById(task.targetAlbumId);
              batchCommitted =
                  task.libraryStore!.isLoaded &&
                  !task.libraryStore!.isStorageFrozen &&
                  album != null &&
                  result.photos.every(
                    (record) => album.photos.any(
                      (photo) => photo.assetPath == record.path,
                    ),
                  );
            }
            if (task.onBatchImported != null) {
              await task.onBatchImported!(task.targetAlbumId, result.photos);
            }
          } catch (_) {
            if (task.libraryStore == null) batchCommitted = false;
            DiagnosticLogService.instance.record(
              module: 'bg_import',
              action: 'commit_batch',
              code: 'callback_error',
            );
          }
          if (!batchCommitted) {
            persistenceFailed = true;
            persistenceErrorCode ??= 'commit_failed';
          }
          if (!result.journalPersisted) {
            persistenceFailed = true;
            persistenceErrorCode ??= DiagnosticLogService.sanitizeToken(
              result.errorCode ?? 'journal_write_failed',
              fallback: 'journal_write_failed',
            );
          }
          final opId = result.operationId;
          if (report == null &&
              batchCommitted &&
              result.journalPersisted &&
              opId != null &&
              opId.isNotEmpty) {
            if (task.libraryStore != null) {
              deferredAckOpIds.add(opId);
            } else {
              final acked = await _acknowledgeImporter(opId)
                  .catchError((Object _) => false);
              if (!acked) {
                persistenceFailed = true;
                persistenceErrorCode ??= 'ack_failed';
              }
            }
          }
        }

        final successfulIndices = result.photos
            .map((photo) => photo.itemIndex)
            .whereType<int>()
            .toSet();
        var recordedFailuresInChunk = 0;
        for (final entry in result.failedItems.entries) {
          final index = entry.key;
          final rawCode = entry.value.trim();
          final safeCode = DiagnosticLogService.sanitizeToken(
            rawCode.isEmpty ? 'import_failed' : rawCode,
            fallback: 'import_failed',
          );
          if (index >= 0 &&
              index < chunk.length &&
              !successfulIndices.contains(index)) {
            final isRetryable = !duplicateUris.contains(chunk[index]);
            if (isRetryable) {
              retryableUris.add(chunk[index]);
              retryableIndices.add(chunkSourceIndices[index]);
            }
            failureRecords.add(
              BackgroundImportFailureRecord(
                itemId: '${task.taskId}_f_${start + index}',
                displayName: _safeImportItemDisplayName(
                  chunk[index],
                  fallbackIndex: start + index + 1,
                ),
                errorCode: safeCode,
                retryable: isRetryable,
              ),
            );
            recordedFailuresInChunk++;
          }
        }

        final batchSucceeded = result.photos.length;
        final batchSkipped = result.skippedCount;
        final batchFailed = result.failureCount > 0
            ? result.failureCount
            : (result.status == MediaImportStatus.failure ? chunk.length : 0);
        if (batchFailed > recordedFailuresInChunk) {
          final missing = batchFailed - recordedFailuresInChunk;
          for (var i = 0; i < missing; i++) {
            final reasonRaw = i < result.failureReasons.length
                ? result.failureReasons[i].trim()
                : 'import_failed';
            final safeCode = DiagnosticLogService.sanitizeToken(
              reasonRaw.isEmpty ? 'import_failed' : reasonRaw,
              fallback: 'import_failed',
            );
            failureRecords.add(
              BackgroundImportFailureRecord(
                itemId: '${task.taskId}_u_${start}_$i',
                displayName: '照片 #${start + recordedFailuresInChunk + i + 1}',
                errorCode: safeCode,
                retryable: false,
              ),
            );
          }
        }
        if (report != null) {
          try {
            if (persistenceFailed) {
              throw StateError('import_persistence_unconfirmed');
            }
            final library = task.libraryStore;
            if (library == null ||
                !library.isLoaded ||
                library.isStorageFrozen ||
                library.loadFailed) {
              throw StateError('library_unavailable');
            }
            if (result.operationId != operationId ||
                !result.journalPersisted ||
                result.batchId != reportBatchId ||
                result.chunkIndex != chunkIndex ||
                result.attemptId != task.attemptId ||
                !listEquals(result.sourceIndices, chunkSourceIndices)) {
              throw StateError('journal_unavailable');
            }
            await library.flushChanges();
            final album = library.albumById(task.targetAlbumId);
            if (album == null ||
                library.hasUnpersistedChanges ||
                library.isStorageFrozen) {
              throw StateError('library_unavailable');
            }
            final outcomes = <int, String>{
              for (final i in chunkSourceIndices) i: 'needs_verification',
            };
            final photoIds = <int, String>{};
            final failureCodes = <int, String>{};
            final importedIds = <String>{};
            for (final photo in result.photos) {
              final i = photo.itemIndex;
              final id = photo.stablePhotoId;
              if (i == null ||
                  i < 0 ||
                  i >= chunk.length ||
                  id == null ||
                  !album.photos.any(
                    (p) => p.id == id && p.assetPath == photo.path,
                  )) {
                throw StateError('import_identity_unavailable');
              }
              outcomes[chunkSourceIndices[i]] = 'imported';
              photoIds[chunkSourceIndices[i]] = id;
              importedIds.add(id);
            }
            for (final item in result.skippedItems) {
              final matching = candidates.where(
                (p) => p['photoId'] == item.matchedPhotoId,
              );
              final candidate = matching.length == 1 ? matching.single : null;
              if (item.index < 0 ||
                  item.index >= chunk.length ||
                  candidate == null ||
                  !album.photos.any(
                    (p) =>
                        p.id == item.matchedPhotoId &&
                        !p.isMotion &&
                        p.motionVideoPath == null &&
                        p.assetPath == candidate['path'] &&
                        p.sha256?.toLowerCase() == candidate['sha256'],
                  )) {
                throw StateError('skip_identity_unavailable');
              }
              outcomes[chunkSourceIndices[item.index]] = 'exact_skipped';
              photoIds[chunkSourceIndices[item.index]] = item.matchedPhotoId;
            }
            for (final entry in result.failedItems.entries) {
              if (entry.key < 0 || entry.key >= chunk.length) {
                throw StateError('invalid_failure_index');
              }
              final sourceIndex = chunkSourceIndices[entry.key];
              if (entry.value == 'interrupted' ||
                  entry.value == 'journal_write_failed') {
                continue;
              }
              outcomes[sourceIndex] = 'failed';
              failureCodes[sourceIndex] = DiagnosticLogService.sanitizeToken(
                entry.value,
                fallback: 'import_failed',
              );
            }
            if (outcomes.values.contains('needs_verification')) {
              throw StateError('incomplete_chunk');
            }
            if (importedIds.isNotEmpty && _triageStore != null) {
              await _triageStore.recordBatch(
                id: '$reportBatchId:c$chunkIndex:a${task.attemptId}',
                createdAtMs: DateTime.now().millisecondsSinceEpoch,
                photoIds: importedIds,
              );
              await library.flushChanges();
              final current = library.albumById(task.targetAlbumId);
              if (!library.isLoaded ||
                  library.isStorageFrozen ||
                  library.hasUnpersistedChanges ||
                  current == null ||
                  !result.photos.every(
                    (r) => current.photos.any(
                      (p) => p.id == r.stablePhotoId && p.assetPath == r.path,
                    ),
                  ) ||
                  !result.skippedItems.every(
                    (s) => current.photos.any(
                      (p) =>
                          p.id == s.matchedPhotoId &&
                          candidates.any(
                            (c) =>
                                c['photoId'] == p.id &&
                                c['path'] == p.assetPath &&
                                c['sha256'] == p.sha256?.toLowerCase(),
                          ) &&
                          !p.isMotion &&
                          p.motionVideoPath == null,
                    ),
                  )) {
                throw StateError('library_changed');
              }
            }
            if (!await report.commitChunk(
              batchId: reportBatchId,
              operationId: operationId,
              outcomes: outcomes,
              ackPending: true,
              photoIds: photoIds,
              failureCodes: failureCodes,
            )) {
              throw StateError('report_write_failed');
            }
            await library.flushChanges();
            final beforeAck = library.albumById(task.targetAlbumId);
            if (!library.isLoaded ||
                library.isStorageFrozen ||
                library.hasUnpersistedChanges ||
                beforeAck == null ||
                !result.photos.every(
                  (r) => beforeAck.photos.any(
                    (p) => p.id == r.stablePhotoId && p.assetPath == r.path,
                  ),
                ) ||
                !result.skippedItems.every(
                  (s) => beforeAck.photos.any(
                    (p) =>
                        p.id == s.matchedPhotoId &&
                        !p.isMotion &&
                        p.motionVideoPath == null &&
                        candidates.any(
                          (c) =>
                              c['photoId'] == p.id &&
                              c['path'] == p.assetPath &&
                              c['sha256'] == p.sha256?.toLowerCase(),
                        ),
                  ),
                )) {
              throw StateError('library_changed');
            }
            if (!await _acknowledgeImporter(operationId)
                .catchError((Object _) => false)) {
              throw StateError('ack_failed');
            }
            if (!await report.markAcknowledged(
              batchId: reportBatchId,
              operationId: operationId,
            )) {
              throw StateError('report_write_failed');
            }
          } catch (_) {
            persistenceFailed = true;
            persistenceErrorCode ??= 'import_persistence_unconfirmed';
          }
        }
        succeeded += batchSucceeded;
        skipped += batchSkipped;
        failed += batchFailed;
        processed = end;

        _emit(
          _stateNotifier.value.copyWith(
            status: task.cancelled
                ? BackgroundImportStatus.cancelling
                : BackgroundImportStatus.running,
            processed: processed,
            succeeded: succeeded,
            failed: failed,
            queuedTaskCount: _queue.length,
          ),
        );

        // 让出微任务帧间隙，确保 UI 渐显与手势响应丝滑零阻塞。
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      await _nativeProgressSub?.cancel();
      _nativeProgressSub = null;
    }

    if (report != null && reportBatchOpened && sourceIndices.length == total) {
      try {
        final remaining = <int, String>{
          for (var i = processed; i < total; i++)
            sourceIndices[i]: task.cancelled
                ? 'cancelled'
                : 'needs_verification',
        };
        if (!await report.finishBatch(
          batchId: reportBatchId,
          remainingOutcomes: remaining,
        )) {
          throw StateError('report_write_failed');
        }
      } catch (_) {
        persistenceFailed = true;
        persistenceErrorCode ??= 'report_write_failed';
      }
    }

    if (report == null && allImported.isNotEmpty && task.libraryStore != null) {
      final library = task.libraryStore!;
      final paths = allImported.map((item) => item.path).toSet();
      Set<String> attachedIds() {
        final album = library.albumById(task.targetAlbumId);
        if (!library.isLoaded ||
            library.isStorageFrozen ||
            library.hasUnpersistedChanges ||
            album == null) {
          throw StateError('Import snapshot is unavailable');
        }
        final attached = <String>{};
        final identities = <(String, String)>{};
        for (final photo in album.photos) {
          if (!paths.contains(photo.assetPath)) continue;
          attached.add(photo.assetPath);
          identities.add((photo.assetPath, photo.id));
        }
        if (attached.length != paths.length) {
          throw StateError(
            'Imported media is not attached to the target album',
          );
        }
        return {
          for (final record in allImported)
            if (record.stablePhotoId case final id?)
              if (identities.contains((record.path, id))) id,
        };
      }

      try {
        await library.flushChanges();
        final photoIds = attachedIds();
        if (_triageStore != null) {
          await _triageStore.recordBatch(
            id: task.taskId,
            createdAtMs: DateTime.now().millisecondsSinceEpoch,
            photoIds: photoIds,
          );
          if (!attachedIds().containsAll(photoIds)) {
            throw StateError(
              'Imported media changed during triage persistence',
            );
          }
        }
        if (!persistenceFailed) {
          var allAcked = true;
          for (final opId in deferredAckOpIds) {
            final acked = await _acknowledgeImporter(opId)
                .catchError((Object _) => false);
            if (!acked) {
              allAcked = false;
            }
          }
          if (!allAcked) {
            persistenceFailed = true;
            persistenceErrorCode ??= 'ack_failed';
          }
        }
      } catch (error) {
        persistenceFailed = true;
        final recordedCode =
            task.libraryStore!.lastPersistenceErrorNotifier.value;
        persistenceErrorCode ??= DiagnosticLogService.sanitizeToken(
          (recordedCode != null && recordedCode.isNotEmpty)
              ? recordedCode
              : 'io_error',
          fallback: 'io_error',
        );
        DiagnosticLogService.instance.record(
          module: 'bg_import',
          action: 'flush_library',
          code: persistenceErrorCode,
        );
      }
    }

    final summary = BackgroundImportSummary(
      taskId: task.taskId,
      targetAlbumId: task.targetAlbumId,
      targetAlbumTitle: task.targetAlbumTitle,
      totalRequested: total,
      succeededCount: succeeded,
      failedCount: failed,
      skippedCount: skipped,
      cancelled: task.cancelled,
      importedRecords: List<ImportedPhotoRecord>.unmodifiable(allImported),
      persistenceFailed: persistenceFailed,
      persistenceErrorCode: persistenceErrorCode,
      retryableCount: persistenceFailed || task.cancelled
          ? 0
          : retryableUris.length,
      failureRecords: List<BackgroundImportFailureRecord>.unmodifiable(
        failureRecords,
      ),
    );

    if (!persistenceFailed && !task.cancelled && retryableUris.isNotEmpty) {
      final retry = _RetryableImport(
        task,
        List<String>.unmodifiable(retryableUris),
        List<int>.unmodifiable(retryableIndices),
        _reportStore?.libraryEpoch,
      );
      _retryableImports[task.taskId] = retry;
      _retryableImports[retry.reportBatchId] = retry;
      while (_retryableImports.length > 10) {
        _retryableImports.remove(_retryableImports.keys.first);
      }
    }

    if (task.onCompleted != null) {
      try {
        await task.onCompleted!(summary);
      } catch (_) {
        DiagnosticLogService.instance.record(
          module: 'bg_import',
          action: 'complete_callback',
          code: 'callback_error',
        );
      }
    }

    final BackgroundImportStatus finalStatus;
    if (task.cancelled) {
      finalStatus = BackgroundImportStatus.cancelled;
    } else if (persistenceFailed) {
      finalStatus = BackgroundImportStatus.partial;
    } else if (succeeded + skipped > 0 && failed == 0) {
      finalStatus = BackgroundImportStatus.completed;
    } else if (succeeded + skipped > 0 && failed > 0) {
      finalStatus = BackgroundImportStatus.partial;
    } else {
      finalStatus = BackgroundImportStatus.failed;
    }

    if (generation != _resetGeneration) {
      return;
    }

    _emit(
      BackgroundImportState(
        status: finalStatus,
        activeTaskId: task.taskId,
        targetAlbumId: task.targetAlbumId,
        targetAlbumTitle: task.targetAlbumTitle,
        processed: processed,
        total: total,
        succeeded: succeeded,
        failed: failed,
        queuedTaskCount: _queue.length,
        lastSummary: summary,
      ),
    );

    if (_queue.isEmpty &&
        completedDisplayDuration > Duration.zero &&
        generation == _resetGeneration) {
      _autoDismissTimer?.cancel();
      _autoDismissTimer = Timer(completedDisplayDuration, () {
        if (generation == _resetGeneration && !_stateNotifier.value.isActive) {
          _emit(BackgroundImportState.idle);
        }
      });
    }
  }

  void _emit(BackgroundImportState next) {
    _stateNotifier.value = next;
    if (!_streamController.isClosed) {
      _streamController.add(next);
    }
  }

  static String _newOperationId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  static List<Map<String, String>> _exactSkipCandidates(
    _QueuedImportTask task,
  ) {
    final library = task.libraryStore;
    if (library == null ||
        !library.isLoaded ||
        library.isStorageFrozen ||
        library.loadFailed) {
      return const [];
    }
    final album = library.albumById(task.targetAlbumId);
    if (album == null) return const [];
    final validSha = RegExp(r'^[a-fA-F0-9]{64}$');
    return [
      for (final photo in album.photos)
        if (!photo.isMotion &&
            photo.motionVideoPath == null &&
            validSha.hasMatch(photo.sha256 ?? '') &&
            photo.assetPath.isNotEmpty)
          {
            'sha256': photo.sha256!.toLowerCase(),
            'path': photo.assetPath,
            'photoId': photo.id,
          },
    ];
  }

  static String _safeImportItemDisplayName(
    String rawUri, {
    required int fallbackIndex,
  }) {
    final trimmed = rawUri.trim();
    if (trimmed.isEmpty) return '照片 #$fallbackIndex';
    final parsed = Uri.tryParse(trimmed);
    final segments =
        parsed?.pathSegments
            .where((segment) => segment.trim().isNotEmpty)
            .toList(growable: false) ??
        const <String>[];
    final candidate = segments.isNotEmpty ? segments.last.trim() : '';
    if (candidate.isEmpty ||
        candidate.contains('/') ||
        candidate.contains('\\') ||
        candidate.length > 48) {
      return '照片 #$fallbackIndex';
    }
    return candidate;
  }
}
