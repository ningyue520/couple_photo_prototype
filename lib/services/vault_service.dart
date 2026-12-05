import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/vault_model.dart';
import 'diagnostic_log_service.dart';

/// 隐私暗室原生操作结构化异常，完整保留原生错误码与冷却/重试详情。
@immutable
class VaultException implements Exception {
  const VaultException({
    required this.code,
    this.message,
    this.details = const <String, Object?>{},
  });

  final String code;
  final String? message;
  final Map<String, Object?> details;

  bool get isWrongPin => code == 'wrong_pin';
  bool get isCooldown => code == 'vault_locked_cooldown';
  bool get isBiometricCancelled => code == 'biometric_cancelled';
  bool get isBiometricUnavailable => code == 'biometric_unavailable';
  bool get isDiskFull => code == 'disk_full' || code == 'insufficient_space';
  bool get isVaultLocked => code == 'vault_locked';

  int get lockoutRemainingMs {
    final rawMs = details['lockoutRemainingMs'];
    if (rawMs is num && rawMs.isFinite && rawMs > 0) {
      return rawMs.toInt();
    }
    final rawSec = details['lockoutRemainingSeconds'];
    if (rawSec is num && rawSec.isFinite && rawSec > 0) {
      return (rawSec * 1000).round();
    }
    return 0;
  }

  int? get failedAttempts {
    final raw = details['failedAttempts'];
    if (raw is num && raw.isFinite && raw >= 0) return raw.toInt();
    return null;
  }

  int? get remainingAttempts {
    final raw = details['remainingAttempts'];
    if (raw is num && raw.isFinite && raw >= 0) return raw.toInt();
    return null;
  }

  @override
  String toString() => 'VaultException(code: $code)';
}

/// 加密落盘至暗室 `.wyvm` 后的结果。
@immutable
class VaultEncryptedFileResult {
  const VaultEncryptedFileResult({
    required this.vaultFileName,
    required this.fileSizeBytes,
  });

  final String vaultFileName;
  final int fileSizeBytes;

  factory VaultEncryptedFileResult.fromMap(Map<Object?, Object?> raw) {
    final name = (raw['vaultFileName'] as String?)?.trim() ?? '';
    final sizeRaw = raw['fileSizeBytes'];
    final size = sizeRaw is num && sizeRaw.isFinite && sizeRaw > 0
        ? sizeRaw.toInt()
        : 0;
    return VaultEncryptedFileResult(
      vaultFileName: name,
      fileSizeBytes: size,
    );
  }
}

/// 确定性暂存加密文件的结果（移入暗室第 1 阶段）。
@immutable
class VaultStagedEncryptResult {
  const VaultStagedEncryptResult({
    required this.vaultFileName,
    required this.fileSizeBytes,
    required this.stagedPath,
    this.isLegacyDirect = false,
  });

  final String vaultFileName;
  final int fileSizeBytes;
  final String stagedPath;

  /// 为 true 表示测试旧桩未实现暂存通道而降级直写至暗室目录。
  final bool isLegacyDirect;

  factory VaultStagedEncryptResult.fromMap(Map<Object?, Object?> raw) {
    final name = (raw['vaultFileName'] as String?)?.trim() ?? '';
    final stagedPath = (raw['stagedPath'] as String?)?.trim() ?? '';
    final sizeRaw = raw['fileSizeBytes'];
    final size = sizeRaw is num && sizeRaw.isFinite && sizeRaw > 0
        ? sizeRaw.toInt()
        : 0;
    return VaultStagedEncryptResult(
      vaultFileName: name,
      fileSizeBytes: size,
      stagedPath: stagedPath,
    );
  }
}

/// 从暗室 `.wyvm` 解密还原至公开目录后的结果。
@immutable
class VaultDecryptedFileResult {
  const VaultDecryptedFileResult({
    required this.restoredPath,
    required this.fileSizeBytes,
  });

  final String restoredPath;
  final int fileSizeBytes;

  factory VaultDecryptedFileResult.fromMap(Map<Object?, Object?> raw) {
    final path = (raw['restoredPath'] as String?)?.trim() ?? '';
    final sizeRaw = raw['fileSizeBytes'];
    final size = sizeRaw is num && sizeRaw.isFinite && sizeRaw > 0
        ? sizeRaw.toInt()
        : 0;
    return VaultDecryptedFileResult(
      restoredPath: path,
      fileSizeBytes: size,
    );
  }
}

/// 确定性暂存解密文件的结果（移出暗室第 1 阶段）。
@immutable
class VaultStagedDecryptResult {
  const VaultStagedDecryptResult({
    required this.stagedPath,
    required this.targetPath,
    required this.fileSizeBytes,
    this.isLegacyDirect = false,
  });

  final String stagedPath;
  final String targetPath;
  final int fileSizeBytes;

  /// 为 true 表示测试旧桩未实现暂存通道而降级直写至公开目标路径。
  final bool isLegacyDirect;

  factory VaultStagedDecryptResult.fromMap(Map<Object?, Object?> raw) {
    final stagedPath = (raw['stagedPath'] as String?)?.trim() ?? '';
    final targetPath = (raw['targetPath'] as String?)?.trim() ?? '';
    final sizeRaw = raw['fileSizeBytes'];
    final size = sizeRaw is num && sizeRaw.isFinite && sizeRaw > 0
        ? sizeRaw.toInt()
        : 0;
    return VaultStagedDecryptResult(
      stagedPath: stagedPath,
      targetPath: targetPath,
      fileSizeBytes: size,
    );
  }
}

/// 暗室零明文落盘流式实况视频播放器会话信息。
@immutable
class VaultVideoSession {
  const VaultVideoSession({
    required this.textureId,
    required this.width,
    required this.height,
    required this.durationMs,
  });

  final int textureId;
  final int width;
  final int height;
  final int durationMs;

  double? get aspectRatio => width > 0 && height > 0 ? width / height : null;

  static VaultVideoSession? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final textureId = raw['textureId'];
    if (textureId is! num) return null;
    final width = raw['width'];
    final height = raw['height'];
    final durationMs = raw['durationMs'];
    return VaultVideoSession(
      textureId: textureId.toInt(),
      width: width is num ? width.toInt() : 0,
      height: height is num ? height.toInt() : 0,
      durationMs: durationMs is num ? durationMs.toInt() : 0,
    );
  }
}

/// 隐私暗室原生 MethodChannel 桥接服务（`couple_photo_prototype/vault`）。
class VaultService {
  VaultService({MethodChannel? channel})
    : _channel = channel ?? defaultChannel;

  static const String channelName = 'couple_photo_prototype/vault';
  static MethodChannel defaultChannel = const MethodChannel(channelName);

  static VaultService instance = VaultService();

  final MethodChannel _channel;
  int _activeSessionVersion = 0;

  /// 当前活跃暗室会话版本号：每次锁定、切后台或切换模式同步递增，
  /// 供在途图片解码在切后台临界毫秒即时识别失效并丢弃明文帧。
  int get activeSessionVersion => _activeSessionVersion;

  /// 立即作废所有在途的旧会话图片解码任务。
  void bumpSessionVersion() {
    _activeSessionVersion++;
  }

  Future<VaultStatus> getVaultStatus() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('getVaultStatus');
      return _parseStatus(raw);
    } on MissingPluginException {
      return VaultStatus.uninitialized;
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'status');
    }
  }

  Future<VaultStatus> setupVault({
    required String primaryPin,
    String? decoyPin,
    bool enableBiometric = false,
  }) async {
    final args = <String, dynamic>{
      'primaryPin': primaryPin,
      if (decoyPin != null && decoyPin.isNotEmpty) 'decoyPin': decoyPin,
      'enableBiometric': enableBiometric,
    };
    return _invokeStatus('setupVault', args, action: 'setup');
  }

  Future<VaultStatus> unlockWithPin(String pin) {
    return _invokeStatus(
      'unlockWithPin',
      <String, dynamic>{'pin': pin},
      action: 'unlock_pin',
    );
  }

  Future<VaultStatus> unlockWithBiometric({
    String? title,
    String? subtitle,
  }) {
    final args = <String, dynamic>{
      if (title != null && title.isNotEmpty) 'title': title,
      if (subtitle != null && subtitle.isNotEmpty) 'subtitle': subtitle,
    };
    return _invokeStatus(
      'unlockWithBiometric',
      args.isEmpty ? null : args,
      action: 'unlock_bio',
    );
  }

  Future<VaultStatus> lockVault() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('lockVault');
      return _parseStatus(raw);
    } on MissingPluginException {
      return VaultStatus.uninitialized;
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'lock');
    }
  }

  Future<VaultStatus> changePins({
    required String currentPrimaryPin,
    required String newPrimaryPin,
    String? newDecoyPin,
  }) {
    return _invokeStatus(
      'changePins',
      <String, dynamic>{
        'currentPrimaryPin': currentPrimaryPin,
        'newPrimaryPin': newPrimaryPin,
        if (newDecoyPin != null && newDecoyPin.isNotEmpty)
          'newDecoyPin': newDecoyPin,
      },
      action: 'change_pins',
    );
  }

  Future<VaultStatus> setBiometricEnabled(bool enabled) {
    return _invokeStatus(
      'setBiometricEnabled',
      <String, dynamic>{'enabled': enabled},
      action: 'set_bio',
    );
  }

  Future<VaultStatus> setScreenSecure(bool enabled) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'setScreenSecure',
        <String, dynamic>{'enabled': enabled},
      );
      return _parseStatus(raw);
    } on MissingPluginException {
      return VaultStatus(screenSecureEnabled: enabled);
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'screen_secure');
    }
  }

  Future<String?> readVaultState() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('readVaultState');
      if (raw == null) return null;
      if (raw is String) return raw;
      if (raw is Map && raw['content'] is String) {
        return raw['content'] as String;
      }
      return null;
    } on MissingPluginException {
      throw const VaultException(code: 'unsupported');
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'read_state');
    }
  }

  Future<bool> writeVaultState(String json) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'writeVaultState',
        <String, dynamic>{'json': json},
      );
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return false;
    } on MissingPluginException {
      throw const VaultException(code: 'unsupported');
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'write_state');
    }
  }

  Future<VaultEncryptedFileResult> encryptFileIntoVault({
    required String sourcePath,
    bool deleteSource = false,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'encryptFileIntoVault',
        <String, dynamic>{
          'sourcePath': sourcePath,
          'deleteSource': deleteSource,
        },
      );
      if (raw is! Map) {
        throw const VaultException(code: 'invalid_response');
      }
      final result = VaultEncryptedFileResult.fromMap(raw);
      if (result.vaultFileName.isEmpty) {
        throw const VaultException(code: 'invalid_response');
      }
      return result;
    } on MissingPluginException {
      throw const VaultException(code: 'unsupported');
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'encrypt_media');
    }
  }

  Future<VaultDecryptedFileResult> decryptFileFromVault({
    required String vaultFileName,
    String targetDir = 'user_photos',
    String? targetExtension,
    bool deleteVaultFile = false,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'decryptFileFromVault',
        <String, dynamic>{
          'vaultFileName': vaultFileName,
          'targetDir': targetDir,
          if (targetExtension != null && targetExtension.isNotEmpty)
            'targetExtension': targetExtension,
          'deleteVaultFile': deleteVaultFile,
        },
      );
      if (raw is! Map) {
        throw const VaultException(code: 'invalid_response');
      }
      final result = VaultDecryptedFileResult.fromMap(raw);
      if (result.restoredPath.isEmpty) {
        throw const VaultException(code: 'invalid_response');
      }
      return result;
    } on MissingPluginException {
      throw const VaultException(code: 'unsupported');
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'decrypt_media');
    }
  }

  /// 先写迁移意图日志，再建确定性暂存目录 `filesDir/vault_staging/<opId>/`。
  Future<bool> beginTransferJournal({
    required String opId,
    required VaultTransferDirection direction,
    VaultMode? mode,
    required List<String> itemIds,
    String phase = 'staging',
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'beginTransferJournal',
        <String, dynamic>{
          'opId': opId,
          'direction': direction.wireValue,
          if (mode != null && mode != VaultMode.none) 'mode': mode.wireValue,
          'itemIds': itemIds,
          'phase': phase,
        },
      );
      if (raw == null) return true;
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return false;
    } on MissingPluginException {
      return true;
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'begin_transfer');
    }
  }

  /// 更新原生公开侧迁移日志的阶段、暂存路径或待清理路径。
  Future<bool> updateTransferJournal({
    required String opId,
    required String phase,
    List<String>? stagingPaths,
    List<String>? cleanupPaths,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'updateTransferJournal',
        <String, dynamic>{
          'opId': opId,
          'phase': phase,
          'stagingPaths': ?stagingPaths,
          'cleanupPaths': ?cleanupPaths,
        },
      );
      if (raw == null) return true;
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return false;
    } on MissingPluginException {
      return true;
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'update_transfer');
    }
  }

  /// 读取全部未完成迁移日志（暗室锁定态亦可安全调用，仅含脱敏元数据）。
  Future<List<VaultTransferJournalEntry>> readTransferJournals() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('readTransferJournals');
      if (raw is! List) return const <VaultTransferJournalEntry>[];
      final entries = <VaultTransferJournalEntry>[];
      for (final item in raw) {
        final parsed = VaultTransferJournalEntry.fromMap(item);
        if (parsed != null) entries.add(parsed);
      }
      return List<VaultTransferJournalEntry>.unmodifiable(entries);
    } on MissingPluginException {
      return const <VaultTransferJournalEntry>[];
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'read_transfer_journals');
    }
  }

  /// 结束迁移日志并清理 `filesDir/vault_staging/<opId>/`（暗室锁定态亦可调用）。
  Future<bool> completeTransferJournal(String opId) async {
    if (opId.trim().isEmpty) return false;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'completeTransferJournal',
        <String, dynamic>{'opId': opId},
      );
      if (raw == null) return true;
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return false;
    } on MissingPluginException {
      return true;
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'complete_transfer');
    }
  }

  /// 确定性加密暂存至 `filesDir/vault_staging/<opId>/vt_<sha24>.wyvm`（绝不删除源文件或缩略图）。
  /// 若旧测试通道桩未实现该方法而返回 `null`/`MissingPluginException`，平滑回落至 `encryptFileIntoVault`。
  Future<VaultStagedEncryptResult> stageEncryptFileIntoVault({
    required String opId,
    required String photoId,
    required String role,
    required String sourcePath,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'stageEncryptFileIntoVault',
        <String, dynamic>{
          'opId': opId,
          'photoId': photoId,
          'role': role,
          'sourcePath': sourcePath,
        },
      );
      if (raw == null) {
        final legacy = await encryptFileIntoVault(
          sourcePath: sourcePath,
          deleteSource: false,
        );
        return VaultStagedEncryptResult(
          vaultFileName: legacy.vaultFileName,
          fileSizeBytes: legacy.fileSizeBytes,
          stagedPath: '',
          isLegacyDirect: true,
        );
      }
      if (raw is! Map) {
        throw const VaultException(code: 'invalid_response');
      }
      final result = VaultStagedEncryptResult.fromMap(raw);
      if (result.vaultFileName.isEmpty) {
        throw const VaultException(code: 'invalid_response');
      }
      return result;
    } on MissingPluginException {
      final legacy = await encryptFileIntoVault(
        sourcePath: sourcePath,
        deleteSource: false,
      );
      return VaultStagedEncryptResult(
        vaultFileName: legacy.vaultFileName,
        fileSizeBytes: legacy.fileSizeBytes,
        stagedPath: '',
        isLegacyDirect: true,
      );
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'stage_encrypt_media');
    }
  }

  /// 将已暂存的密文原子发布至 `filesDir/vault_media/<mode>/`（重放幂等）。
  Future<bool> publishStagedVaultFiles({
    required String opId,
    required List<String> vaultFileNames,
  }) async {
    if (vaultFileNames.isEmpty) return true;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'publishStagedVaultFiles',
        <String, dynamic>{
          'opId': opId,
          'vaultFileNames': vaultFileNames,
        },
      );
      if (raw == null) return true;
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return false;
    } on MissingPluginException {
      return true;
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'publish_staged_vault');
    }
  }

  /// 递归清理未提交的暂存目录 `filesDir/vault_staging/<opId>/`（暗室锁定态亦可调用）。
  Future<bool> cleanupStagedTransferFiles(String opId) async {
    if (opId.trim().isEmpty) return false;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'cleanupStagedTransferFiles',
        <String, dynamic>{'opId': opId},
      );
      if (raw == null) return true;
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return false;
    } on MissingPluginException {
      return true;
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'cleanup_staged_transfer');
    }
  }

  /// 确定性解密暂存至 `filesDir/vault_staging/<opId>/vr_<sha24>.<ext>`（保留原 `.wyvm` 密文不动）。
  /// 若旧测试通道桩未实现该方法而返回 `null`/`MissingPluginException`，平滑回落至 `decryptFileFromVault`。
  Future<VaultStagedDecryptResult> stageDecryptFileFromVault({
    required String opId,
    required String photoId,
    required String role,
    required String vaultFileName,
    String targetDir = 'user_photos',
    String? targetExtension,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'stageDecryptFileFromVault',
        <String, dynamic>{
          'opId': opId,
          'photoId': photoId,
          'role': role,
          'vaultFileName': vaultFileName,
          'targetDir': targetDir,
          if (targetExtension != null && targetExtension.isNotEmpty)
            'targetExtension': targetExtension,
        },
      );
      if (raw == null) {
        final legacy = await decryptFileFromVault(
          vaultFileName: vaultFileName,
          targetDir: targetDir,
          targetExtension: targetExtension,
          deleteVaultFile: false,
        );
        return VaultStagedDecryptResult(
          stagedPath: legacy.restoredPath,
          targetPath: legacy.restoredPath,
          fileSizeBytes: legacy.fileSizeBytes,
          isLegacyDirect: true,
        );
      }
      if (raw is! Map) {
        throw const VaultException(code: 'invalid_response');
      }
      final result = VaultStagedDecryptResult.fromMap(raw);
      if (result.targetPath.isEmpty) {
        throw const VaultException(code: 'invalid_response');
      }
      return result;
    } on MissingPluginException {
      final legacy = await decryptFileFromVault(
        vaultFileName: vaultFileName,
        targetDir: targetDir,
        targetExtension: targetExtension,
        deleteVaultFile: false,
      );
      return VaultStagedDecryptResult(
        stagedPath: legacy.restoredPath,
        targetPath: legacy.restoredPath,
        fileSizeBytes: legacy.fileSizeBytes,
        isLegacyDirect: true,
      );
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'stage_decrypt_media');
    }
  }

  /// 将暂存解密明文原子移入正式 `user_photos/` / `user_audio/`（目标已存在则幂等跳过）。
  Future<List<String>> commitStagedRestoredFiles({
    required String opId,
    required List<Map<String, String>> files,
  }) async {
    if (files.isEmpty) return const <String>[];
    final wireFiles = files
        .map(
          (entry) => <String, String>{
            'stagedPath': entry['stagedPath'] ?? '',
            'targetPath': entry['targetPath'] ?? '',
          },
        )
        .toList(growable: false);
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'commitStagedRestoredFiles',
        <String, dynamic>{
          'opId': opId,
          'files': wireFiles,
        },
      );
      if (raw == null) {
        return List<String>.unmodifiable(
          wireFiles
              .map((entry) => entry['targetPath'] ?? '')
              .where((p) => p.isNotEmpty),
        );
      }
      if (raw is List) {
        return List<String>.unmodifiable(
          raw
              .whereType<String>()
              .map((p) => p.trim())
              .where((p) => p.isNotEmpty),
        );
      }
      throw const VaultException(code: 'invalid_response');
    } on MissingPluginException {
      return List<String>.unmodifiable(
        wireFiles
            .map((entry) => entry['targetPath'] ?? '')
            .where((p) => p.isNotEmpty),
      );
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'commit_staged_restored');
    }
  }

  Future<Uint8List?> readVaultImageBytes({
    required String vaultFileName,
    int? maxDimension,
    bool allowAnimated = false,
  }) async {
    if (vaultFileName.trim().isEmpty) return null;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'readVaultImageBytes',
        <String, dynamic>{
          'vaultFileName': vaultFileName,
          if (maxDimension != null && maxDimension > 0)
            'maxDimension': maxDimension,
          'allowAnimated': allowAnimated,
        },
      );
      if (raw is Uint8List) return raw;
      if (raw is Map && raw['bytes'] is Uint8List) {
        return raw['bytes'] as Uint8List;
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'read_image');
    }
  }

  Future<bool> deleteVaultMedia(String vaultFileName) async {
    if (vaultFileName.trim().isEmpty) return false;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'deleteVaultMedia',
        <String, dynamic>{'vaultFileName': vaultFileName},
      );
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'delete_media');
    }
  }

  Future<VaultVideoSession?> openVaultVideo({
    required String vaultFileName,
    bool muted = true,
    bool looping = false,
  }) async {
    if (vaultFileName.trim().isEmpty) return null;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'openVaultVideo',
        <String, dynamic>{
          'vaultFileName': vaultFileName,
          'muted': muted,
          'looping': looping,
        },
      );
      return VaultVideoSession.fromMap(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: 'open_video');
    }
  }

  Future<bool> playVaultVideo([int? textureId]) => _invokeMediaBool(
    'playVaultVideo',
    arguments: textureId == null
        ? null
        : <String, dynamic>{'textureId': textureId},
  );

  Future<bool> pauseVaultVideo([int? textureId]) => _invokeMediaBool(
    'pauseVaultVideo',
    arguments: textureId == null
        ? null
        : <String, dynamic>{'textureId': textureId},
  );

  Future<bool> setVaultVideoMuted(bool muted, {int? textureId}) =>
      _invokeMediaBool(
        'setVaultVideoMuted',
        arguments: <String, dynamic>{
          'muted': muted,
          'textureId': ?textureId,
        },
      );

  Future<bool> disposeVaultVideo([int? textureId]) => _invokeMediaBool(
    'disposeVaultVideo',
    arguments: textureId == null
        ? null
        : <String, dynamic>{'textureId': textureId},
  );

  Future<bool> playVaultAudio({
    required String vaultFileName,
    bool looping = true,
  }) {
    if (vaultFileName.trim().isEmpty) return Future<bool>.value(false);
    return _invokeMediaBool(
      'playVaultAudio',
      arguments: <String, dynamic>{
        'vaultFileName': vaultFileName,
        'looping': looping,
      },
    );
  }

  Future<bool> stopVaultAudio() => _invokeMediaBool('stopVaultAudio');

  Future<VaultStatus> _invokeStatus(
    String method,
    Map<String, dynamic>? arguments, {
    required String action,
  }) async {
    try {
      final raw = arguments == null
          ? await _channel.invokeMethod<Object?>(method)
          : await _channel.invokeMethod<Object?>(method, arguments);
      return _parseStatus(raw);
    } on MissingPluginException {
      throw const VaultException(code: 'unsupported');
    } on PlatformException catch (error) {
      throw _convertPlatformException(error, action: action);
    }
  }

  Future<bool> _invokeMediaBool(
    String method, {
    Map<String, dynamic>? arguments,
  }) async {
    try {
      final raw = arguments == null
          ? await _channel.invokeMethod<Object?>(method)
          : await _channel.invokeMethod<Object?>(method, arguments);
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

  static VaultStatus _parseStatus(Object? raw) {
    if (raw is Map) {
      return VaultStatus.fromMap(raw);
    }
    return VaultStatus.uninitialized;
  }

  static VaultException _convertPlatformException(
    PlatformException error, {
    required String action,
  }) {
    final code = _normalizeVaultCode(error.code);
    final details = _extractDetailsMap(error.details);
    DiagnosticLogService.instance.record(
      module: 'vault',
      action: action,
      code: DiagnosticLogService.sanitizeToken(code, fallback: 'io_error'),
    );
    return VaultException(
      code: code,
      message: error.message,
      details: details,
    );
  }

  static String _normalizeVaultCode(String rawCode) {
    final trimmed = rawCode.trim();
    if (trimmed.isEmpty) return 'io_error';
    final lower = trimmed.toLowerCase();
    // 严格保留暗室核心错误码（避免因 sanitizeToken 拦截 vault_* 前缀而丢失业务码）。
    const knownCodes = <String>{
      'wrong_pin',
      'vault_locked_cooldown',
      'biometric_cancelled',
      'biometric_unavailable',
      'biometric_invalidated',
      'disk_full',
      'insufficient_space',
      'vault_locked',
      'vault_not_initialized',
      'vault_already_initialized',
      'same_pin_not_allowed',
      'invalid_pin',
      'invalid_argument',
      'restore_in_progress',
      'transfer_in_progress',
      'missing_media_file',
      'storage_busy',
      'rollback_incomplete',
      'io_error',
      'unsupported',
    };
    if (knownCodes.contains(lower)) return lower;
    return DiagnosticLogService.sanitizeToken(lower, fallback: 'io_error');
  }

  static Map<String, Object?> _extractDetailsMap(Object? rawDetails) {
    if (rawDetails is Map) {
      return Map<String, Object?>.unmodifiable(
        rawDetails.map((key, value) => MapEntry(key.toString(), value)),
      );
    }
    if (rawDetails is num && rawDetails.isFinite && rawDetails > 0) {
      return Map<String, Object?>.unmodifiable(<String, Object?>{
        'lockoutRemainingMs': rawDetails.toInt(),
      });
    }
    return const <String, Object?>{};
  }
}
