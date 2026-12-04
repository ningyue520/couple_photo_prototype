import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'diagnostic_log_service.dart';

/// 离线整库备份与恢复操作结果状态。
enum BackupOpStatus {
  success,
  ready,
  cancelled,
  failure;

  static BackupOpStatus? fromWire(Object? raw) {
    if (raw is! String) return null;
    return switch (raw.trim()) {
      'success' => BackupOpStatus.success,
      'ready' => BackupOpStatus.ready,
      'cancelled' => BackupOpStatus.cancelled,
      'failure' => BackupOpStatus.failure,
      _ => null,
    };
  }
}

/// 备份导出、预览校验或原子恢复的实时进度事件。
@immutable
class BackupProgress {
  const BackupProgress({
    required this.phase,
    required this.processed,
    required this.total,
  });

  final String phase;
  final int processed;
  final int total;

  double get fraction =>
      total <= 0 ? 0.0 : (processed / total).clamp(0.0, 1.0);

  static BackupProgress? fromEvent(Object? raw) {
    if (raw is! Map) return null;
    final phase = raw['phase'];
    final processed = raw['processed'];
    final total = raw['total'];
    if (phase is! String ||
        phase.isEmpty ||
        processed is! num ||
        total is! num) {
      return null;
    }
    return BackupProgress(
      phase: phase,
      processed: processed.toInt(),
      total: total.toInt(),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupProgress &&
        other.phase == phase &&
        other.processed == processed &&
        other.total == total;
  }

  @override
  int get hashCode => Object.hash(phase, processed, total);

  @override
  String toString() =>
      'BackupProgress(phase: $phase, processed: $processed, total: $total)';
}

/// 离线整库备份导出结果。
@immutable
class BackupExportResult {
  const BackupExportResult({
    required this.status,
    this.albumCount = 0,
    this.photoCount = 0,
    this.motionPhotoCount = 0,
    this.whisperCount = 0,
    this.customAudioCount = 0,
    this.errorCode,
  });

  final BackupOpStatus status;
  final int albumCount;
  final int photoCount;
  final int motionPhotoCount;
  final int whisperCount;
  final int customAudioCount;
  final String? errorCode;

  static BackupExportResult fromRaw(Object? raw) {
    if (raw is! Map) {
      return const BackupExportResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
    final status = BackupOpStatus.fromWire(raw['status']);
    if (status == null || status == BackupOpStatus.ready) {
      return const BackupExportResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
    return BackupExportResult(
      status: status,
      albumCount: _nonNegativeInt(raw['albumCount']) ?? 0,
      photoCount: _nonNegativeInt(raw['photoCount']) ?? 0,
      motionPhotoCount: _nonNegativeInt(raw['motionPhotoCount']) ?? 0,
      whisperCount: _nonNegativeInt(raw['whisperCount']) ?? 0,
      customAudioCount: _nonNegativeInt(raw['customAudioCount']) ?? 0,
      errorCode: _optionalSafeErrorCode(raw['errorCode']),
    );
  }
}

/// 备份包预览与校验结果（恢复前向用户展示清单与空间检查）。
@immutable
class BackupInspectResult {
  const BackupInspectResult({
    required this.status,
    this.sessionId,
    this.albumCount = 0,
    this.photoCount = 0,
    this.motionPhotoCount = 0,
    this.whisperCount = 0,
    this.customAudioCount = 0,
    this.customAudioBytes = 0,
    this.exportedAtMs,
    this.estimatedBytes,
    this.errorCode,
  });

  final BackupOpStatus status;
  final String? sessionId;
  final int albumCount;
  final int photoCount;
  final int motionPhotoCount;
  final int whisperCount;
  final int customAudioCount;
  final int customAudioBytes;
  final int? exportedAtMs;
  final int? estimatedBytes;
  final String? errorCode;

  static BackupInspectResult fromRaw(Object? raw) {
    if (raw is! Map) {
      return const BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
    final status = BackupOpStatus.fromWire(raw['status']);
    if (status == null || status == BackupOpStatus.success) {
      return const BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
    final sessionId = _optionalNonEmptyString(raw['sessionId']);
    if (status == BackupOpStatus.ready && sessionId == null) {
      return const BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
    return BackupInspectResult(
      status: status,
      sessionId: sessionId,
      albumCount: _nonNegativeInt(raw['albumCount']) ?? 0,
      photoCount: _nonNegativeInt(raw['photoCount']) ?? 0,
      motionPhotoCount: _nonNegativeInt(raw['motionPhotoCount']) ?? 0,
      whisperCount: _nonNegativeInt(raw['whisperCount']) ?? 0,
      customAudioCount: _nonNegativeInt(raw['customAudioCount']) ?? 0,
      customAudioBytes: _nonNegativeInt(raw['customAudioBytes']) ?? 0,
      exportedAtMs: _nonNegativeInt(raw['exportedAtMs']),
      estimatedBytes: _nonNegativeInt(raw['estimatedBytes']),
      errorCode: _optionalSafeErrorCode(raw['errorCode']),
    );
  }
}

/// 原子恢复提交结果。
@immutable
class BackupRestoreResult {
  const BackupRestoreResult({
    required this.status,
    this.errorCode,
  });

  final BackupOpStatus status;
  final String? errorCode;

  static BackupRestoreResult fromRaw(Object? raw) {
    if (raw is! Map) {
      return const BackupRestoreResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
    final status = BackupOpStatus.fromWire(raw['status']);
    if (status == null || status == BackupOpStatus.ready) {
      return const BackupRestoreResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
    return BackupRestoreResult(
      status: status,
      errorCode: _optionalSafeErrorCode(raw['errorCode']),
    );
  }
}

/// 离线整库 `.withyou` 备份、预览校验与原子恢复服务。
class BackupArchiveService {
  BackupArchiveService({
    MethodChannel? channel,
    EventChannel? progressChannel,
  }) : _channel = channel ?? _defaultChannel,
       _progressChannel = progressChannel ?? _defaultProgressChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'couple_photo_prototype/backup',
  );
  static const EventChannel _defaultProgressChannel = EventChannel(
    'couple_photo_prototype/backup_progress',
  );

  static final BackupArchiveService instance = BackupArchiveService();

  final MethodChannel _channel;
  final EventChannel _progressChannel;
  int _progressStreamToken = 0;

  /// 订阅离线备份/校验/恢复实时进度，在无插件环境或出错时静默降级并保持取消畅通。
  Stream<BackupProgress> watchProgress() => _progressChannel
      .receiveBroadcastStream(++_progressStreamToken)
      .map(BackupProgress.fromEvent)
      .where((progress) => progress != null)
      .cast<BackupProgress>()
      .handleError(
        (Object _) {},
        test: (error) =>
            error is PlatformException || error is MissingPluginException,
      );

  Future<BackupExportResult> exportBackup() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('exportBackup');
      final result = BackupExportResult.fromRaw(raw);
      if (result.status == BackupOpStatus.failure) {
        DiagnosticLogService.instance.record(
          module: 'backup',
          action: 'export',
          code: result.errorCode ?? 'io_error',
        );
      }
      return result;
    } on MissingPluginException {
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'export',
        code: 'unsupported',
      );
      return const BackupExportResult(
        status: BackupOpStatus.failure,
        errorCode: 'unsupported',
      );
    } on PlatformException catch (error) {
      final code = _safeErrorCode(error.code);
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'export',
        code: code,
      );
      return BackupExportResult(
        status: BackupOpStatus.failure,
        errorCode: code,
      );
    } on TypeError {
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'export',
        code: 'invalid_response',
      );
      return const BackupExportResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
  }

  Future<BackupInspectResult> inspectBackup() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('inspectBackup');
      final result = BackupInspectResult.fromRaw(raw);
      if (result.status == BackupOpStatus.failure) {
        DiagnosticLogService.instance.record(
          module: 'backup',
          action: 'inspect',
          code: result.errorCode ?? 'io_error',
        );
      }
      return result;
    } on MissingPluginException {
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'inspect',
        code: 'unsupported',
      );
      return const BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: 'unsupported',
      );
    } on PlatformException catch (error) {
      final code = _safeErrorCode(error.code);
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'inspect',
        code: code,
      );
      return BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: code,
      );
    } on TypeError {
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'inspect',
        code: 'invalid_response',
      );
      return const BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
  }

  Future<BackupRestoreResult> commitRestore(String sessionId) async {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) {
      return const BackupRestoreResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_session',
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'commitRestore',
        <String, dynamic>{'sessionId': cleanId},
      );
      final result = BackupRestoreResult.fromRaw(raw);
      if (result.status == BackupOpStatus.failure) {
        DiagnosticLogService.instance.record(
          module: 'backup',
          action: 'restore',
          code: result.errorCode ?? 'io_error',
        );
      }
      return result;
    } on MissingPluginException {
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'restore',
        code: 'unsupported',
      );
      return const BackupRestoreResult(
        status: BackupOpStatus.failure,
        errorCode: 'unsupported',
      );
    } on PlatformException catch (error) {
      final code = _safeErrorCode(error.code);
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'restore',
        code: code,
      );
      return BackupRestoreResult(
        status: BackupOpStatus.failure,
        errorCode: code,
      );
    } on TypeError {
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'restore',
        code: 'invalid_response',
      );
      return const BackupRestoreResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
  }

  Future<bool> cancelRestore(String sessionId) async {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'cancelRestore',
            <String, dynamic>{'sessionId': cleanId},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TypeError {
      return false;
    }
  }

  /// 将错误码映射为面向用户的友好中文提示，绝不暴露任何私有文件路径。
  static String describeError(String? errorCode) =>
      DiagnosticLogService.describeStructuredError(errorCode);
}

int? _nonNegativeInt(Object? raw) {
  if (raw is! num || !raw.isFinite) return null;
  final value = raw.toInt();
  return value < 0 ? 0 : value;
}

String? _optionalNonEmptyString(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String? _optionalSafeErrorCode(Object? raw) {
  final value = _optionalNonEmptyString(raw);
  if (value == null) return null;
  return _safeErrorCode(value);
}

String _safeErrorCode(String raw) =>
    DiagnosticLogService.sanitizeToken(raw, fallback: 'io_error');
