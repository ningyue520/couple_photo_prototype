import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'diagnostic_log_service.dart';

/// V7 兼容命名别名。
typedef BackupInspectionResult = BackupInspectResult;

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
    this.transferredBytes = 0,
    this.totalBytes = 0,
    this.bytesPerSec = 0,
  });

  final String phase;
  final int processed;
  final int total;
  final int transferredBytes;
  final int totalBytes;
  final int bytesPerSec;

  double get fraction =>
      totalBytes > 0 ? (transferredBytes / totalBytes).clamp(0.0, 1.0) :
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
      transferredBytes: (raw['transferredBytes'] as num?)?.toInt() ?? 0,
      totalBytes: (raw['totalBytes'] as num?)?.toInt() ?? 0,
      bytesPerSec: (raw['bytesPerSec'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupProgress &&
        other.phase == phase &&
        other.processed == processed &&
        other.total == total &&
        other.transferredBytes == transferredBytes &&
        other.totalBytes == totalBytes && other.bytesPerSec == bytesPerSec;
  }

  @override
  int get hashCode => Object.hash(phase, processed, total, transferredBytes, totalBytes, bytesPerSec);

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
    this.voiceNoteCount = 0,
    this.voiceNoteBytes = 0,
    this.isEncrypted = false,
    this.integrityVerified = false,
    this.hasVault = false,
    this.vaultItemCount = 0,
    this.trashCount = 0,
    this.errorCode,
  });

  final BackupOpStatus status;
  final int albumCount;
  final int photoCount;
  final int motionPhotoCount;
  final int whisperCount;
  final int customAudioCount;
  final int voiceNoteCount;
  final int voiceNoteBytes;
  final bool isEncrypted;
  final bool integrityVerified;
  final bool hasVault;
  final int vaultItemCount;
  final int trashCount;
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
    final vaultCount =
        _nonNegativeInt(raw['vaultItemCount'] ?? raw['vaultAlbumCount']) ?? 0;
    return BackupExportResult(
      status: status,
      albumCount: _nonNegativeInt(raw['albumCount']) ?? 0,
      photoCount: _nonNegativeInt(raw['photoCount']) ?? 0,
      motionPhotoCount: _nonNegativeInt(raw['motionPhotoCount']) ?? 0,
      whisperCount: _nonNegativeInt(raw['whisperCount']) ?? 0,
      customAudioCount: _nonNegativeInt(raw['customAudioCount']) ?? 0,
      voiceNoteCount: _nonNegativeInt(raw['voiceNoteCount']) ?? 0,
      voiceNoteBytes: _nonNegativeInt(raw['voiceNoteBytes']) ?? 0,
      isEncrypted: raw['isEncrypted'] == true || raw['encrypted'] == true,
      integrityVerified: raw['integrityVerified'] == true,
      hasVault: raw['hasVault'] == true || vaultCount > 0,
      vaultItemCount: vaultCount,
      trashCount: _nonNegativeInt(raw['trashCount']) ?? 0,
      errorCode: _optionalSafeErrorCode(raw['errorCode']),
    );
  }
}

/// 备份包预览与校验结果（恢复前向用户展示清单、加密状态、暗室/回收站与空间检查）。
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
    this.voiceNoteCount = 0,
    this.voiceNoteBytes = 0,
    this.exportedAtMs,
    this.estimatedBytes,
    this.isEncrypted = false,
    this.requiresPassphrase = false,
    this.hasVault = false,
    this.vaultItemCount = 0,
    this.trashCount = 0,
    this.schemaVersion = 2,
    this.localHasVault = false,
    this.uri,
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
  final int voiceNoteCount;
  final int voiceNoteBytes;
  final int? exportedAtMs;
  final int? estimatedBytes;
  final bool isEncrypted;
  final bool requiresPassphrase;
  final bool hasVault;
  final int vaultItemCount;
  final int trashCount;
  final int schemaVersion;
  final bool localHasVault;
  final String? uri;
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
    final uri = _optionalNonEmptyString(raw['uri']);
    final sessionId = _optionalNonEmptyString(raw['sessionId']) ?? uri;
    if (status == BackupOpStatus.ready && sessionId == null) {
      return const BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
    final isEncrypted = raw['isEncrypted'] == true || raw['encrypted'] == true;
    final vaultItemCount =
        _nonNegativeInt(raw['vaultItemCount'] ?? raw['vaultAlbumCount']) ?? 0;
    final schemaVersion = _nonNegativeInt(raw['schemaVersion']) ?? 2;
    return BackupInspectResult(
      status: status,
      sessionId: sessionId,
      albumCount: _nonNegativeInt(raw['albumCount']) ?? 0,
      photoCount: _nonNegativeInt(raw['photoCount']) ?? 0,
      motionPhotoCount: _nonNegativeInt(raw['motionPhotoCount']) ?? 0,
      whisperCount: _nonNegativeInt(raw['whisperCount']) ?? 0,
      customAudioCount: _nonNegativeInt(raw['customAudioCount']) ?? 0,
      customAudioBytes: _nonNegativeInt(raw['customAudioBytes']) ?? 0,
      voiceNoteCount: _nonNegativeInt(raw['voiceNoteCount']) ?? 0,
      voiceNoteBytes: _nonNegativeInt(raw['voiceNoteBytes']) ?? 0,
      exportedAtMs: _nonNegativeInt(raw['exportedAtMs']),
      estimatedBytes: _nonNegativeInt(raw['estimatedBytes']),
      isEncrypted: isEncrypted,
      requiresPassphrase: raw['requiresPassphrase'] == true,
      hasVault: raw['hasVault'] == true || vaultItemCount > 0,
      vaultItemCount: vaultItemCount,
      trashCount: _nonNegativeInt(raw['trashCount']) ?? 0,
      schemaVersion: schemaVersion < 1 ? 2 : schemaVersion,
      localHasVault: raw['localHasVault'] == true,
      uri: uri,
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
    this.rollbackIncomplete = false,
    this.cleanupPending = false,
    this.committedCleanupPending = false,
    this.verificationRequired = false,
  });

  final BackupOpStatus status;
  final String? errorCode;
  final bool rollbackIncomplete;
  final bool cleanupPending;
  final bool committedCleanupPending;
  final bool verificationRequired;

  bool get rolledBackCleanupPending =>
      errorCode == 'rolled_back_cleanup_pending';

  /// A failed request with this code refers to a prior committed restore.
  bool get blockedByCommittedCleanup =>
      status == BackupOpStatus.failure && committedCleanupPending;

  String? get pendingCleanupMessage {
    if (rollbackIncomplete) return null;
    if (verificationRequired) {
      return status == BackupOpStatus.success
          ? '图库恢复已生效，部分导入记录归属待核实，已保留并暂停导入'
          : '上次恢复仍有导入记录待核实，已保留记录，本次未恢复';
    }
    if (rolledBackCleanupPending) {
      return '原图库已恢复，剩余清理尚未完成，请重启应用继续处理';
    }
    if (committedCleanupPending && status == BackupOpStatus.success) {
      return '图库恢复已生效，剩余清理尚未完成，请重启应用继续处理';
    }
    if (blockedByCommittedCleanup) {
      return '上次恢复已经生效但清理尚未完成，请重启应用处理后重试';
    }
    return null;
  }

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
    final rawCode = _optionalSafeErrorCode(raw['errorCode']);
    final rollbackIncomplete =
        raw['rollbackIncomplete'] == true ||
        rawCode == 'rollback_incomplete' ||
        rawCode == 'rollback_failed';
    final verificationRequired = raw['verificationRequired'] == true ||
        rawCode == 'committed_cleanup_verification_required';
    final committedPending = verificationRequired ||
        raw['committedCleanupPending'] == true ||
        rawCode == 'committed_cleanup_pending';
    return BackupRestoreResult(
      status: rollbackIncomplete || rawCode == 'rolled_back_cleanup_pending'
          ? BackupOpStatus.failure
          : status,
      verificationRequired: verificationRequired,
      errorCode: rawCode ?? (rollbackIncomplete ? 'rollback_incomplete' : null),
      rollbackIncomplete: rollbackIncomplete,
      cleanupPending: raw['cleanupPending'] == true ||
          committedPending ||
          rawCode == 'rolled_back_cleanup_pending',
      committedCleanupPending: committedPending,
    );
  }
}

class MigrationPreflight {
  MigrationPreflight(Map<String, Object?> raw)
      : albums = raw['albums'] as int,
        originals = raw['originals'] as int,
        motion = raw['motion'] as int,
        voice = raw['voice'] as int,
        vault = raw['vault'] as int,
        totalBytes = raw['totalBytes'] as int,
        available = (raw['available'] as List? ?? const []).cast<String>(),
        missing = (raw['missing'] as List).cast<String>().toSet().toList() {
    if (missing.any((key) => !RegExp(r'^[a-f0-9]{64}$').hasMatch(key))) {
      throw const FormatException('Invalid original identity');
    }
  }

  final int albums, originals, motion, voice, vault, totalBytes;
  final List<String> missing, available;
}

/// 离线整库 `.withyou` 备份（含可选 `WYE1` 分块口令加密与暗室分舱）、预览校验与原子恢复服务。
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

  /// Returns an opaque in-memory review handle when legacy records need review.
  Future<String?> getPendingImportReview() async {
    try {
      final result = await _channel.invokeMethod<Object?>('getPendingImportReview');
      return result is String && result.isNotEmpty ? result : null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<bool> resolvePendingImportReview(String reviewId) async {
    if (reviewId.isEmpty) return false;
    try {
      return await _channel.invokeMethod<Object?>(
            'resolvePendingImportReview', {'reviewId': reviewId},
          ) == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<MigrationPreflight> preflightLanMigration({String? exchangeHistoryJson}) async {
    final raw = await _channel.invokeMapMethod<String, Object?>(
      'preflightLanMigration', {'exchangeHistoryJson': ?exchangeHistoryJson},
    );
    if (raw == null || raw['errorCode'] != null) {
      throw PlatformException(code: raw?['errorCode'] as String? ?? 'io_error');
    }
    return MigrationPreflight(raw);
  }

  Future<({String? invitation, String? errorCode})> startLanMigration({String? exchangeHistoryJson}) async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('startLanMigration', <String, Object?>{
        'exchangeHistoryJson': ?exchangeHistoryJson,
      });
      return (
        invitation: raw?['invitation'] as String?,
        errorCode: raw?['errorCode'] as String?,
      );
    } on PlatformException catch (error) {
      return (invitation: null, errorCode: error.code);
    } on MissingPluginException {
      return (invitation: null, errorCode: 'unsupported_platform');
    }
  }

  Future<String> lanMigrationStatus() async {
    return await _channel.invokeMethod<String>('getLanMigrationStatus') ?? 'failure';
  }

  Future<void> cancelLanMigration() async {
    await _channel.invokeMethod<bool>('cancelLanMigration');
  }

  Future<BackupRestoreResult> receiveLanMigration(String invitation) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'receiveLanMigration',
        <String, Object?>{'invitation': invitation},
      );
      return BackupRestoreResult.fromRaw(raw);
    } on PlatformException catch (error) {
      return BackupRestoreResult.fromRaw({'status': 'failure', 'errorCode': _safeErrorCode(error.code)});
    } on MissingPluginException {
      return const BackupRestoreResult(status: BackupOpStatus.failure, errorCode: 'unsupported_platform');
    }
  }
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

  /// 导出离线整库 `.withyou` 归档，可选传入 [passphrase] 启用 `WYE1` 256KB 分块加密，
  /// 以及 [includeVault] 控制是否一并密文打包本机暗室分舱。
  Future<BackupExportResult> exportBackup({
    String? passphrase,
    bool includeVault = false,
  }) async {
    final hasPassphrase = passphrase != null && passphrase.isNotEmpty;
    final Map<String, dynamic>? args = (!hasPassphrase && !includeVault)
        ? null
        : <String, dynamic>{
            if (hasPassphrase) 'passphrase': passphrase,
            'includeVault': includeVault,
          };
    try {
      final raw = args == null
          ? await _channel.invokeMethod<Object?>('exportBackup')
          : await _channel.invokeMethod<Object?>('exportBackup', args);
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

  /// 预览并校验 `.withyou` 备份包（不传 [uri] 时由原生调起系统 SAF 选择器）。
  Future<BackupInspectResult> inspectBackup([String? uri]) async {
    final cleanUri = uri?.trim();
    final hasUri = cleanUri != null && cleanUri.isNotEmpty;
    try {
      final raw = hasUri
          ? await _channel.invokeMethod<Object?>(
              'inspectBackup',
              <String, dynamic>{'uri': cleanUri},
            )
          : await _channel.invokeMethod<Object?>('inspectBackup');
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

  /// 校验 `WYE1` 口令并解密预览加密备份包的完整清单（错口令 `< 50ms` 返回 `wrong_passphrase`）。
  Future<BackupInspectResult> unlockInspectBackup(
    String sessionIdOrUri,
    String passphrase,
  ) async {
    final cleanTarget = sessionIdOrUri.trim();
    if (cleanTarget.isEmpty) {
      return const BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_session',
      );
    }
    if (passphrase.isEmpty) {
      return const BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: 'wrong_passphrase',
      );
    }
    final isUri = _looksLikeUri(cleanTarget);
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'unlockInspectBackup',
        <String, dynamic>{
          if (isUri) 'uri': cleanTarget else 'sessionId': cleanTarget,
          'passphrase': passphrase,
        },
      );
      final result = BackupInspectResult.fromRaw(raw);
      if (result.status == BackupOpStatus.failure) {
        DiagnosticLogService.instance.record(
          module: 'backup',
          action: 'unlock_inspect',
          code: result.errorCode ?? 'io_error',
        );
      }
      return result;
    } on MissingPluginException {
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'unlock_inspect',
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
        action: 'unlock_inspect',
        code: code,
      );
      return BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: code,
      );
    } on TypeError {
      DiagnosticLogService.instance.record(
        module: 'backup',
        action: 'unlock_inspect',
        code: 'invalid_response',
      );
      return const BackupInspectResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_response',
      );
    }
  }

  /// 提交两阶段持久化事务原子恢复；默认 `replaceLocalVault = false`，老包恢复时完整保留本机暗室。
  Future<BackupRestoreResult> commitRestore(
    String sessionIdOrUri, {
    String? passphrase,
    bool replaceLocalVault = false,
  }) async {
    final cleanId = sessionIdOrUri.trim();
    if (cleanId.isEmpty) {
      return const BackupRestoreResult(
        status: BackupOpStatus.failure,
        errorCode: 'invalid_session',
      );
    }
    final hasPassphrase = passphrase != null && passphrase.isNotEmpty;
    final isUri = _looksLikeUri(cleanId);
    final args = <String, dynamic>{
      if (isUri) 'uri': cleanId else 'sessionId': cleanId,
      if (hasPassphrase) 'passphrase': passphrase,
      'replaceLocalVault': replaceLocalVault,
    };
    try {
      final raw = await _channel.invokeMethod<Object?>('commitRestore', args);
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
      return BackupRestoreResult.fromRaw({'status': 'failure', 'errorCode': code});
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
  static String describeError(String? errorCode) => switch (errorCode) {
    'migration_no_wifi' => '请让两台手机连到同一个 Wi-Fi 或热点',
    'migration_invalid_code' => '换机码无效，请在旧手机重新生成',
    'migration_missing_originals' => '旧手机有伴侣照片尚未下载原图，请同步原图后重试',
    'migration_missing_voice' => '旧手机有交换日记的留声尚未下载，请同步这些留声后重试',
    'archive_entry_limit' => '可迁移文件或日记记录过多，当前上限为 25 万个归档条目',
    _ => DiagnosticLogService.describeStructuredError(errorCode),
  };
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

bool _looksLikeUri(String value) => value.contains('://');
