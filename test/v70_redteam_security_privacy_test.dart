import 'dart:async';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/pages/vault_gate_page.dart';
import 'package:couple_photo_prototype/pages/vault_home_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/diagnostic_log_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);

/// 轻量级内存仿真原生暗室后端：
/// 精确模拟双密码（primary / decoy）、5/6/7+ 阶梯防暴破冷却、分舱密文状态、
/// `.wyvm` 媒体表以及可注入异步延迟的 Completer 钩子，用于红队竞态与安全攻破测试。
class _FakeNativeVaultBackend {
  _FakeNativeVaultBackend({required this.tempRootDir});

  final Directory tempRootDir;

  bool initialized = false;
  String primaryPin = '135790';
  String? decoyPin = '246810';
  bool biometricAvailable = true;
  bool biometricEnabled = false;
  bool screenSecureEnabled = true;

  String activeMode = 'none';
  int failedAttempts = 0;
  int lockoutRemainingMs = 0;

  final Map<String, String> stateByMode = <String, String>{};
  final Map<String, Map<String, Uint8List>> mediaByMode =
      <String, Map<String, Uint8List>>{
        'primary': <String, Uint8List>{},
        'decoy': <String, Uint8List>{},
      };

  /// 开启后启用阶段 2 新增的 9 个迁移日志与确定性私有暂存方法（默认 false 以保留旧兼容路径回归覆盖）。
  bool enableStage2TransferChannel = false;
  final List<Map<String, Object?>> transferJournals = <Map<String, Object?>>[];
  final Map<String, Map<String, Uint8List>> stagedEncryptedByOp =
      <String, Map<String, Uint8List>>{};
  final List<String> cleanedStagingOpIds = <String>[];

  int unlockPinCalls = 0;
  int unlockBiometricCalls = 0;
  int lockVaultCalls = 0;
  int getVaultStatusCalls = 0;
  final List<String> deletedVaultMediaNames = <String>[];
  final List<String> encryptedSourcePaths = <String>[];
  final List<String> decryptedRestoredPaths = <String>[];

  // 可注入异步挂起钩子（用于切后台重锁竞态攻破测试）
  Completer<void>? readStateGate;
  Completer<void>? encryptGate;
  Completer<void>? writeStateGate;
  Completer<void>? decryptGate;
  Completer<void>? readImageGate;
  Completer<void>? unlockGate;

  int _seq = 0;

  Map<String, Object?> statusMap() {
    final unlocked = activeMode != 'none';
    return <String, Object?>{
      'initialized': initialized,
      'unlocked': unlocked,
      'mode': unlocked ? activeMode : 'none',
      'biometricAvailable': biometricAvailable,
      // 对齐原生 P1-1：DECOY 模式下绝不暴露主暗室生物识别状态
      'biometricEnabled': activeMode == 'decoy'
          ? false
          : (biometricEnabled && biometricAvailable),
      'screenSecureEnabled': screenSecureEnabled,
      'lockoutRemainingMs': lockoutRemainingMs,
      'failedAttempts': failedAttempts,
    };
  }

  Future<Object?> handleCall(MethodCall call) async {
    switch (call.method) {
      case 'getVaultStatus':
        getVaultStatusCalls++;
        return statusMap();

      case 'setupVault':
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        final pPin = (args['primaryPin'] as String?) ?? '';
        final dPin = args['decoyPin'] as String?;
        if (pPin.length < 4 || pPin.length > 8) {
          throw PlatformException(code: 'invalid_pin', message: 'Invalid PIN');
        }
        if (dPin != null && dPin.isNotEmpty && dPin == pPin) {
          throw PlatformException(
            code: 'same_pin_not_allowed',
            message: 'Primary and decoy PIN must differ',
          );
        }
        initialized = true;
        primaryPin = pPin;
        decoyPin = (dPin != null && dPin.isNotEmpty) ? dPin : null;
        biometricEnabled = args['enableBiometric'] == true;
        failedAttempts = 0;
        lockoutRemainingMs = 0;
        activeMode = 'primary';
        return statusMap();

      case 'unlockWithPin':
        unlockPinCalls++;
        if (unlockGate != null && !unlockGate!.isCompleted) {
          await unlockGate!.future;
        }
        if (!initialized) {
          throw PlatformException(code: 'vault_not_initialized');
        }
        if (lockoutRemainingMs > 0) {
          throw PlatformException(
            code: 'vault_locked_cooldown',
            message: 'Vault is in cooldown',
            details: <String, Object?>{
              'lockoutRemainingMs': lockoutRemainingMs,
              'lockoutRemainingSeconds': (lockoutRemainingMs / 1000).ceil(),
              'failedAttempts': failedAttempts,
              'remainingAttempts': 0,
            },
          );
        }
        final pin = ((call.arguments as Map?)?['pin'] as String?) ?? '';
        if (pin == primaryPin) {
          failedAttempts = 0;
          lockoutRemainingMs = 0;
          activeMode = 'primary';
          return statusMap();
        }
        if (decoyPin != null && pin == decoyPin) {
          failedAttempts = 0;
          lockoutRemainingMs = 0;
          activeMode = 'decoy';
          return statusMap();
        }
        failedAttempts++;
        final cooldownMs = switch (failedAttempts) {
          < 5 => 0,
          5 => 30000,
          6 => 60000,
          _ => 300000,
        };
        lockoutRemainingMs = cooldownMs;
        final remaining = (5 - failedAttempts).clamp(0, 5);
        throw PlatformException(
          code: 'wrong_pin',
          message: 'Wrong PIN',
          details: <String, Object?>{
            'lockoutRemainingMs': cooldownMs,
            'lockoutRemainingSeconds': (cooldownMs / 1000).ceil(),
            'failedAttempts': failedAttempts,
            'remainingAttempts': remaining,
          },
        );

      case 'unlockWithBiometric':
        unlockBiometricCalls++;
        if (!initialized) {
          throw PlatformException(code: 'vault_not_initialized');
        }
        if (lockoutRemainingMs > 0) {
          throw PlatformException(
            code: 'vault_locked_cooldown',
            details: <String, Object?>{
              'lockoutRemainingMs': lockoutRemainingMs,
              'failedAttempts': failedAttempts,
            },
          );
        }
        if (!biometricAvailable || !biometricEnabled) {
          throw PlatformException(code: 'biometric_unavailable');
        }
        failedAttempts = 0;
        lockoutRemainingMs = 0;
        activeMode = 'primary';
        return statusMap();

      case 'lockVault':
        lockVaultCalls++;
        activeMode = 'none';
        return statusMap();

      case 'setScreenSecure':
        screenSecureEnabled =
            ((call.arguments as Map?)?['enabled'] as bool?) ?? false;
        return statusMap();

      case 'setBiometricEnabled':
        if (activeMode == 'decoy') {
          return statusMap();
        }
        if (activeMode != 'primary') {
          throw PlatformException(code: 'vault_locked');
        }
        biometricEnabled =
            ((call.arguments as Map?)?['enabled'] as bool?) ?? false;
        return statusMap();

      case 'changePins':
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        final curPin = (args['currentPrimaryPin'] as String?) ?? '';
        final newPin = (args['newPrimaryPin'] as String?) ?? '';
        final newDecoy = args['newDecoyPin'] as String?;
        if (activeMode == 'decoy') {
          if (curPin != decoyPin) {
            throw PlatformException(code: 'wrong_pin', message: 'Wrong PIN');
          }
          if (newPin == primaryPin) {
            throw PlatformException(
              code: 'invalid_pin',
              message: 'Unable to use this PIN.',
            );
          }
          decoyPin = newPin;
          return statusMap();
        }
        if (curPin != primaryPin) {
          throw PlatformException(code: 'wrong_pin', message: 'Wrong PIN');
        }
        if (newDecoy != null && newDecoy.isNotEmpty && newDecoy == newPin) {
          throw PlatformException(code: 'same_pin_not_allowed');
        }
        primaryPin = newPin;
        decoyPin = (newDecoy != null && newDecoy.isNotEmpty) ? newDecoy : null;
        return statusMap();

      case 'readVaultState':
        if (readStateGate != null && !readStateGate!.isCompleted) {
          await readStateGate!.future;
        }
        if (activeMode == 'none') {
          throw PlatformException(code: 'vault_locked');
        }
        return stateByMode[activeMode];

      case 'writeVaultState':
        if (writeStateGate != null && !writeStateGate!.isCompleted) {
          await writeStateGate!.future;
        }
        if (activeMode == 'none') {
          throw PlatformException(code: 'vault_locked');
        }
        final json = ((call.arguments as Map?)?['json'] as String?) ?? '';
        stateByMode[activeMode] = json;
        return true;

      case 'encryptFileIntoVault':
        if (encryptGate != null && !encryptGate!.isCompleted) {
          await encryptGate!.future;
        }
        if (activeMode == 'none') {
          throw PlatformException(code: 'vault_locked');
        }
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        final sourcePath = (args['sourcePath'] as String?) ?? '';
        encryptedSourcePaths.add(sourcePath);
        final srcFile = File(sourcePath);
        final bytes = srcFile.existsSync()
            ? srcFile.readAsBytesSync()
            : kTestPngBytes;
        final vaultFileName = 'v_${++_seq}.wyvm';
        mediaByMode[activeMode]![vaultFileName] = bytes;
        if (args['deleteSource'] == true && srcFile.existsSync()) {
          srcFile.deleteSync();
        }
        return <String, Object?>{
          'vaultFileName': vaultFileName,
          'fileSizeBytes': bytes.length,
        };

      case 'decryptFileFromVault':
        if (decryptGate != null && !decryptGate!.isCompleted) {
          await decryptGate!.future;
        }
        if (activeMode == 'none') {
          throw PlatformException(code: 'vault_locked');
        }
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        final vaultFileName = (args['vaultFileName'] as String?) ?? '';
        final targetDir = (args['targetDir'] as String?) ?? 'user_photos';
        final targetExt = (args['targetExtension'] as String?) ?? 'photo';
        final bucket = mediaByMode[activeMode]!;
        final bytes = bucket[vaultFileName] ?? kTestPngBytes;
        final outDir = Directory(
          '${tempRootDir.path}${Platform.pathSeparator}$targetDir',
        )..createSync(recursive: true);
        final outFile = File(
          '${outDir.path}${Platform.pathSeparator}restored_${++_seq}.$targetExt',
        );
        outFile.writeAsBytesSync(bytes, flush: true);
        decryptedRestoredPaths.add(outFile.path);
        if (args['deleteVaultFile'] == true) {
          bucket.remove(vaultFileName);
          deletedVaultMediaNames.add(vaultFileName);
        }
        return <String, Object?>{
          'restoredPath': outFile.path,
          'fileSizeBytes': bytes.length,
        };

      case 'readVaultImageBytes':
        if (readImageGate != null && !readImageGate!.isCompleted) {
          await readImageGate!.future;
        }
        if (activeMode == 'none') {
          throw PlatformException(code: 'vault_locked');
        }
        final vaultFileName =
            ((call.arguments as Map?)?['vaultFileName'] as String?) ?? '';
        final bytes = mediaByMode[activeMode]![vaultFileName] ?? kTestPngBytes;
        return Uint8List.fromList(bytes);

      case 'deleteVaultMedia':
        if (activeMode == 'none') {
          throw PlatformException(code: 'vault_locked');
        }
        final vaultFileName =
            ((call.arguments as Map?)?['vaultFileName'] as String?) ?? '';
        deletedVaultMediaNames.add(vaultFileName);
        return mediaByMode[activeMode]!.remove(vaultFileName) != null;

      case 'disposeVaultVideo':
      case 'stopVaultAudio':
        return true;

      case 'beginTransferJournal':
        if (!enableStage2TransferChannel) return null;
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        final opId = (args['opId'] as String?) ?? '';
        final direction = (args['direction'] as String?) ?? 'to_vault';
        final mode = (args['mode'] as String?) ?? activeMode;
        final phase = (args['phase'] as String?) ?? 'staging';
        final itemIds = ((args['itemIds'] as List?) ?? const <Object?>[])
            .whereType<String>()
            .toList(growable: false);
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        transferJournals.removeWhere((e) => e['opId'] == opId);
        transferJournals.add(<String, Object?>{
          'opId': opId,
          'direction': direction,
          'mode': mode,
          'phase': phase,
          'itemIds': itemIds,
          'stagingPaths': <String>[],
          'cleanupPaths': <String>[],
          'createdAtMs': nowMs,
          'updatedAtMs': nowMs,
        });
        Directory(
          '${tempRootDir.path}${Platform.pathSeparator}vault_staging${Platform.pathSeparator}$opId',
        ).createSync(recursive: true);
        return true;

      case 'updateTransferJournal':
        if (!enableStage2TransferChannel) return null;
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        final opId = (args['opId'] as String?) ?? '';
        final idx = transferJournals.indexWhere((e) => e['opId'] == opId);
        if (idx < 0) return false;
        final next = Map<String, Object?>.of(transferJournals[idx]);
        if (args['phase'] is String) next['phase'] = args['phase'];
        if (args['stagingPaths'] is List) {
          next['stagingPaths'] = (args['stagingPaths'] as List)
              .whereType<String>()
              .toList(growable: false);
        }
        if (args['cleanupPaths'] is List) {
          next['cleanupPaths'] = (args['cleanupPaths'] as List)
              .whereType<String>()
              .toList(growable: false);
        }
        next['updatedAtMs'] = DateTime.now().millisecondsSinceEpoch;
        transferJournals[idx] = next;
        return true;

      case 'readTransferJournals':
        if (!enableStage2TransferChannel) return null;
        return transferJournals
            .map((e) => Map<String, Object?>.of(e))
            .toList(growable: false);

      case 'completeTransferJournal':
        if (!enableStage2TransferChannel) return null;
        final opId = ((call.arguments as Map?)?['opId'] as String?) ?? '';
        cleanedStagingOpIds.add(opId);
        stagedEncryptedByOp.remove(opId);
        final opDir = Directory(
          '${tempRootDir.path}${Platform.pathSeparator}vault_staging${Platform.pathSeparator}$opId',
        );
        if (opDir.existsSync()) {
          opDir.deleteSync(recursive: true);
        }
        final before = transferJournals.length;
        transferJournals.removeWhere((e) => e['opId'] == opId);
        return transferJournals.length != before;

      case 'stageEncryptFileIntoVault':
        if (!enableStage2TransferChannel) return null;
        if (encryptGate != null && !encryptGate!.isCompleted) {
          await encryptGate!.future;
        }
        if (activeMode == 'none') {
          throw PlatformException(code: 'vault_locked');
        }
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        final opId = (args['opId'] as String?) ?? '';
        final photoId = (args['photoId'] as String?) ?? '';
        final role = (args['role'] as String?) ?? 'photo';
        final sourcePath = (args['sourcePath'] as String?) ?? '';
        encryptedSourcePaths.add(sourcePath);
        final srcFile = File(sourcePath);
        final bytes = srcFile.existsSync()
            ? srcFile.readAsBytesSync()
            : kTestPngBytes;
        final safeTag = '${opId}_${photoId}_$role'
            .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
        final vaultFileName = 'vt_$safeTag.wyvm';
        final opDir = Directory(
          '${tempRootDir.path}${Platform.pathSeparator}vault_staging${Platform.pathSeparator}$opId',
        )..createSync(recursive: true);
        final stagedFile = File(
          '${opDir.path}${Platform.pathSeparator}$vaultFileName',
        )..writeAsBytesSync(bytes, flush: true);
        stagedEncryptedByOp
            .putIfAbsent(opId, () => <String, Uint8List>{})[vaultFileName] =
            bytes;
        return <String, Object?>{
          'vaultFileName': vaultFileName,
          'fileSizeBytes': bytes.length,
          'stagedPath': stagedFile.path,
        };

      case 'publishStagedVaultFiles':
        if (!enableStage2TransferChannel) return null;
        if (activeMode == 'none') {
          throw PlatformException(code: 'vault_locked');
        }
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        final opId = (args['opId'] as String?) ?? '';
        final names = ((args['vaultFileNames'] as List?) ?? const <Object?>[])
            .whereType<String>()
            .toList(growable: false);
        final stagedMap = stagedEncryptedByOp[opId] ?? <String, Uint8List>{};
        final targetBucket = mediaByMode[activeMode]!;
        for (final name in names) {
          if (stagedMap.containsKey(name)) {
            targetBucket[name] = stagedMap.remove(name)!;
          } else if (!targetBucket.containsKey(name)) {
            throw PlatformException(code: 'file_not_found');
          }
          final stagedFile = File(
            '${tempRootDir.path}${Platform.pathSeparator}vault_staging${Platform.pathSeparator}$opId${Platform.pathSeparator}$name',
          );
          if (stagedFile.existsSync()) {
            stagedFile.deleteSync();
          }
        }
        return true;

      case 'cleanupStagedTransferFiles':
        if (!enableStage2TransferChannel) return null;
        final opId = ((call.arguments as Map?)?['opId'] as String?) ?? '';
        cleanedStagingOpIds.add(opId);
        stagedEncryptedByOp.remove(opId);
        final opDir = Directory(
          '${tempRootDir.path}${Platform.pathSeparator}vault_staging${Platform.pathSeparator}$opId',
        );
        if (opDir.existsSync()) {
          opDir.deleteSync(recursive: true);
          return true;
        }
        return false;

      case 'stageDecryptFileFromVault':
        if (!enableStage2TransferChannel) return null;
        if (decryptGate != null && !decryptGate!.isCompleted) {
          await decryptGate!.future;
        }
        if (activeMode == 'none') {
          throw PlatformException(code: 'vault_locked');
        }
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        final opId = (args['opId'] as String?) ?? '';
        final photoId = (args['photoId'] as String?) ?? '';
        final role = (args['role'] as String?) ?? 'photo';
        final vaultFileName = (args['vaultFileName'] as String?) ?? '';
        final targetDir = (args['targetDir'] as String?) ?? 'user_photos';
        final targetExt = (args['targetExtension'] as String?) ?? 'photo';
        final bytes =
            mediaByMode[activeMode]![vaultFileName] ?? kTestPngBytes;
        final safeTag = '${opId}_${photoId}_$role'
            .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
        final fileName = 'vr_$safeTag.$targetExt';
        final opDir = Directory(
          '${tempRootDir.path}${Platform.pathSeparator}vault_staging${Platform.pathSeparator}$opId',
        )..createSync(recursive: true);
        final stagedFile = File('${opDir.path}${Platform.pathSeparator}$fileName')
          ..writeAsBytesSync(bytes, flush: true);
        final outDir = Directory(
          '${tempRootDir.path}${Platform.pathSeparator}$targetDir',
        )..createSync(recursive: true);
        final targetFile = File(
          '${outDir.path}${Platform.pathSeparator}$fileName',
        );
        return <String, Object?>{
          'stagedPath': stagedFile.path,
          'targetPath': targetFile.path,
          'fileSizeBytes': bytes.length,
        };

      case 'commitStagedRestoredFiles':
        if (!enableStage2TransferChannel) return null;
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        final rawFiles = (args['files'] as List?) ?? const <Object?>[];
        final committed = <String>[];
        for (final entry in rawFiles.whereType<Map>()) {
          final stagedPath = (entry['stagedPath'] as String?) ?? '';
          final targetPath = (entry['targetPath'] as String?) ?? '';
          final stagedFile = File(stagedPath);
          final targetFile = File(targetPath);
          if (stagedFile.existsSync()) {
            targetFile.parent.createSync(recursive: true);
            stagedFile.renameSync(targetFile.path);
          }
          if (!decryptedRestoredPaths.contains(targetFile.path)) {
            decryptedRestoredPaths.add(targetFile.path);
          }
          committed.add(targetFile.path);
        }
        return committed;

      default:
        return null;
    }
  }
}

/// 内存仿真 `storage` 与 `media` 通道，支持精确注入 `disk_full` 异常或结构化失败。
class _FakeStorageAndMediaBackend {
  final Map<String, String> files = <String, String>{};
  final List<String> deletedLocalPaths = <String>[];

  /// 当返回非 null 时，`writeDetailed` 抛 PlatformException 或返回 `{ok: false, errorCode}`。
  String? Function(String fileName, int writeIndex)? injectWriteErrorCode;
  bool throwPlatformExceptionOnWriteError = true;
  int libraryWriteCount = 0;
  final Map<String, int> writeCountByFile = <String, int>{};

  /// 可注入 `runStorageHealthAudit` 返回载荷（用于检验存储体检防暗室体积泄露）。
  Map<String, Object?>? storageHealthAuditPayload;

  Future<Object?> handleStorageCall(MethodCall call) async {
    final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
    final fileName = (args['fileName'] as String?) ?? 'memories_state.json';
    switch (call.method) {
      case 'read':
        return files[fileName];
      case 'readDetailed':
        final content = files[fileName];
        if (content == null) {
          return <String, Object?>{'ok': true, 'exists': false};
        }
        return <String, Object?>{
          'ok': true,
          'exists': true,
          'content': content,
        };
      case 'write':
        final content = (args['content'] as String?) ?? '';
        final nextCount = (writeCountByFile[fileName] ?? 0) + 1;
        writeCountByFile[fileName] = nextCount;
        if (fileName == 'library_state.json') {
          libraryWriteCount++;
        }
        final err = injectWriteErrorCode?.call(
          fileName,
          fileName == 'library_state.json' ? libraryWriteCount : nextCount,
        );
        if (err != null) {
          if (throwPlatformExceptionOnWriteError) {
            throw PlatformException(code: err, message: 'Injected $err');
          }
          return false;
        }
        files[fileName] = content;
        return true;
      case 'writeDetailed':
        final content = (args['content'] as String?) ?? '';
        final nextCount = (writeCountByFile[fileName] ?? 0) + 1;
        writeCountByFile[fileName] = nextCount;
        if (fileName == 'library_state.json') {
          libraryWriteCount++;
        }
        final err = injectWriteErrorCode?.call(
          fileName,
          fileName == 'library_state.json' ? libraryWriteCount : nextCount,
        );
        if (err != null) {
          if (throwPlatformExceptionOnWriteError) {
            throw PlatformException(code: err, message: 'Injected $err');
          }
          return <String, Object?>{'ok': false, 'errorCode': err};
        }
        files[fileName] = content;
        return <String, Object?>{'ok': true};
      case 'runStorageHealthAudit':
        return storageHealthAuditPayload ??
            const <String, Object?>{
              'photoCount': 0,
              'photoBytes': 0,
              'motionBytes': 0,
              'audioCount': 0,
              'audioBytes': 0,
              'thumbCacheBytes': 0,
              'vaultBytes': 0,
              'totalBytes': 0,
              'orphanCount': 0,
              'orphanBytes': 0,
              'reclaimedBytes': 0,
            };
      case 'enterStorageFreeze':
      case 'exitStorageFreeze':
        return true;
      default:
        return null;
    }
  }

  Future<Object?> handleMediaCall(MethodCall call) async {
    switch (call.method) {
      case 'deletePhotoFile':
        final path = ((call.arguments as Map?)?['path'] as String?) ?? '';
        deletedLocalPaths.add(path);
        final f = File(path);
        if (f.existsSync()) {
          f.deleteSync();
        }
        return true;
      case 'exportDiagnostics':
        return const <Object?>[];
      default:
        return null;
    }
  }
}

/// 包装 [VaultService]，捕获每次 `readVaultImageBytes` 返回的明文 `Uint8List` 引用，
/// 用于严格断言 `VaultDecryptedImageProvider` 确实在解码/退出前对明文字节原地清零。
class _CapturingVaultService extends VaultService {
  final List<Uint8List> returnedBuffers = <Uint8List>[];

  @override
  Future<Uint8List?> readVaultImageBytes({
    required String vaultFileName,
    int? maxDimension,
    bool allowAnimated = false,
  }) async {
    final raw = await super.readVaultImageBytes(
      vaultFileName: vaultFileName,
      maxDimension: maxDimension,
      allowAnimated: allowAnimated,
    );
    if (raw == null) return null;
    final mutableCopy = Uint8List.fromList(raw);
    returnedBuffers.add(mutableCopy);
    return mutableCopy;
  }
}

Future<ExtractedPhotoPalette> _stubPalette(String _) async {
  return const ExtractedPhotoPalette(
    primaryHex: '#243548',
    secondaryHex: '#33293D',
    highlightHex: '#B9CCE3',
    isLight: false,
    isFallback: true,
  );
}

/// 收集当前整个 Widget 树中所有可见 Text / RichText / Semantics 标签文本。
List<String> _collectAllVisibleTexts(WidgetTester tester) {
  final texts = <String>[];
  for (final widget in tester.allWidgets) {
    if (widget is Text) {
      if (widget.data != null && widget.data!.isNotEmpty) {
        texts.add(widget.data!);
      } else if (widget.textSpan != null) {
        final plain = widget.textSpan!.toPlainText();
        if (plain.isNotEmpty) texts.add(plain);
      }
    } else if (widget is RichText) {
      final plain = widget.text.toPlainText();
      if (plain.isNotEmpty) texts.add(plain);
    } else if (widget is Semantics) {
      final label = widget.properties.label;
      if (label != null && label.isNotEmpty) {
        texts.add(label);
      }
    }
  }
  return texts;
}

String _writeTempPhotoSync(Directory dir, String fileName) {
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  file.writeAsBytesSync(kTestPngBytes, flush: true);
  return file.path;
}

Future<void> _tapPinAndSubmit(WidgetTester tester, String pin) async {
  for (var i = 0; i < pin.length; i++) {
    final keyFinder = find.byKey(Key('vault_pin_key_${pin[i]}'));
    await tester.ensureVisible(keyFinder);
    await tester.tap(keyFinder);
    await tester.pump();
  }
  final submitFinder = find.byKey(const Key('vault_pin_submit'));
  await tester.ensureVisible(submitFinder);
  await tester.tap(submitFinder);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _FakeNativeVaultBackend vaultBackend;
  late _FakeStorageAndMediaBackend storageBackend;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('v70_redteam_sec_');
    vaultBackend = _FakeNativeVaultBackend(tempRootDir: tempDir);
    storageBackend = _FakeStorageAndMediaBackend();
    DiagnosticLogService.instance.clear();

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_vaultChannel, vaultBackend.handleCall);
    messenger.setMockMethodCallHandler(
      _storageChannel,
      storageBackend.handleStorageCall,
    );
    messenger.setMockMethodCallHandler(
      _mediaChannel,
      storageBackend.handleMediaCall,
    );
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_vaultChannel, null);
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    DiagnosticLogService.instance.clear();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  // ===========================================================================
  // 1. 暗室零泄露攻破测试（Dart + UI 实跑）
  // ===========================================================================
  group('1. 暗室零泄露攻破测试', () {
    testWidgets(
      '将含独特短句/地点/往年今日日期/心动/悄悄话/实况/BGM的照片移入暗室后，所有公开查询接口与搜索UI 100% 零泄露',
      (WidgetTester tester) async {
        final now = DateTime(2026, 12, 4, 18, 0);
        final lastYearDateLabel = '2025.12.04';
        final lastYearTakenMs = DateTime(2025, 12, 4, 15, 30).millisecondsSinceEpoch;

        final secretPhotoPath = _writeTempPhotoSync(tempDir, 'secret_p1.photo');
        final secretMotionPath =
            '${tempDir.path}${Platform.pathSeparator}secret_p1.motion.mp4';
        File(secretMotionPath).writeAsBytesSync(
          <int>[0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32],
          flush: true,
        );
        final secretBgmPath =
            '${tempDir.path}${Platform.pathSeparator}secret_bgm.m4a';
        File(secretBgmPath).writeAsBytesSync(<int>[1, 2, 3, 4, 5], flush: true);
        final publicPhotoPath = _writeTempPhotoSync(tempDir, 'public_p2.photo');

        const secretCaption = 'REDTEAM_SECRET_CAPTION_9981_绝密短句';
        const secretLocation = 'REDTEAM_SECRET_LOC_灯塔禁区';
        const secretWhisper = 'REDTEAM_SECRET_WHISPER_X77_悄悄话';
        const secretPresetWhisper = 'REDTEAM_PRESET_WHISPER_Z88';
        const secretAlbumTitle = 'REDTEAM_SECRET_ALBUM_独家私密';

        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        final interactionStore = MemoryInteractionStore(
          useDetailedStorage: true,
        );
        final vaultStore = VaultStore();

        await libraryStore.load();
        await interactionStore.load();

        // 构造公开普通相册 + 待整册移入的绝密相册
        final publicAlbum = libraryStore.createAlbum(
          title: '公开普通相册',
          date: '2026.11.01',
          category: '日常',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'pub_01',
              assetPath: publicPhotoPath,
              timeLabel: '10:00',
              dateLabel: '2026.11.01',
              caption: '普通公开照片',
              aspectHint: 'portrait',
              location: '公开公园',
              takenAtMs: DateTime(2026, 11, 1, 10, 0).millisecondsSinceEpoch,
              takenTimeSource: 'exif',
            ),
          ],
        );
        final secretAlbum = libraryStore.createAlbum(
          title: secretAlbumTitle,
          date: lastYearDateLabel,
          category: '纪念日',
          bgmPath: secretBgmPath,
          bgmTitle: '绝密配乐',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'sec_01',
              assetPath: secretPhotoPath,
              timeLabel: '15:30',
              dateLabel: lastYearDateLabel,
              caption: secretCaption,
              aspectHint: 'portrait',
              location: secretLocation,
              weatherTag: '绝密星夜',
              takenAtMs: lastYearTakenMs,
              takenTimeSource: 'exif',
              mediaType: PhotoMediaType.motionPhoto.storageValue,
              motionVideoPath: secretMotionPath,
              motionDurationMs: 1800,
              presetWhispers: const <WhisperNote>[
                WhisperNote(
                  author: '绝密作者',
                  text: secretPresetWhisper,
                  timeLabel: '15:31',
                ),
              ],
            ),
          ],
        );

        // 设置周年纪念日使 today 同时命中「往年今日 + 里程碑」
        libraryStore.updateCoupleProfile(anniversaryDate: '2025.12.04');
        interactionStore.addHearts('sec_01', count: 5);
        interactionStore.addWhisper(
          photoId: 'sec_01',
          author: '小满',
          text: secretWhisper,
        );
        interactionStore.addHearts('pub_01', count: 1);
        await libraryStore.flushChanges();
        await interactionStore.flush();

        // 移入前确认公开接口确实能查到该照片
        expect(
          libraryStore.resolveTodayCapsule(
            now: now,
            heartCountFor: interactionStore.heartCountFor,
            whisperCountFor: (p) => interactionStore.whispersFor(p).length,
            interactionRevision: interactionStore.revision,
          )?.entries.any((e) => e.photo.id == 'sec_01'),
          isTrue,
        );

        // 初始化主/伪装密码并将绝密照片整册移入主暗室
        await vaultStore.setupVault(
          primaryPin: '135790',
          decoyPin: '246810',
        );
        final moved = await vaultStore.movePhotosToVault(
          libraryStore: libraryStore,
          interactionStore: interactionStore,
          sourceAlbumId: secretAlbum.albumId,
          photoIds: const <String>['sec_01'],
        );
        expect(moved.length, 1);

        // === 攻击 1：公开相册列表 ===
        expect(libraryStore.albums.length, 1);
        expect(libraryStore.albums.first.albumId, publicAlbum.albumId);
        expect(libraryStore.albumById(secretAlbum.albumId), isNull);
        expect(libraryStore.albumsForCategory('纪念日'), isEmpty);

        // === 攻击 2：全局搜索（短句、地点、日期、天气、预设/用户悄悄话、LIVE、相册名） ===
        for (final query in <String>[
          secretCaption,
          'REDTEAM_SECRET',
          secretLocation,
          '灯塔禁区',
          lastYearDateLabel,
          '绝密星夜',
          secretWhisper,
          secretPresetWhisper,
          '绝密作者',
          'live',
          '实况',
          secretAlbumTitle,
        ]) {
          expect(
            libraryStore.searchAlbums(query),
            isEmpty,
            reason: 'searchAlbums("$query") 不得泄露暗室相册',
          );
          expect(
            libraryStore.searchPhotos(
              query,
              userWhispersFor: (p) => interactionStore.userWhispersFor(p.id),
            ),
            isEmpty,
            reason: 'searchPhotos("$query") 不得泄露暗室照片或悄悄话',
          );
        }

        // === 攻击 3：往年今日时光胶囊（纯缓存版 + 互动缓存版） ===
        final capsulePure = libraryStore.resolveTodayCapsule(now: now);
        expect(
          capsulePure?.entries.any((e) => e.photo.id == 'sec_01') ?? false,
          isFalse,
          reason: '纯缓存时光胶囊不得泄露暗室照片',
        );
        final capsuleInteractive = libraryStore.resolveTodayCapsule(
          now: now,
          heartCountFor: interactionStore.heartCountFor,
          whisperCountFor: (p) => interactionStore.whispersFor(p).length,
          interactionRevision: interactionStore.revision,
        );
        expect(
          capsuleInteractive?.entries.any((e) => e.photo.id == 'sec_01') ??
              false,
          isFalse,
          reason: '互动缓存时光胶囊不得泄露暗室照片',
        );
        expect(
          capsuleInteractive?.kind,
          isNot(MemoriesCapsuleKind.onThisDay),
          reason: '唯一往年今日照片已移入暗室，不应再触发 onThisDay 胶囊',
        );

        // === 攻击 4：时间流（allPhotoEntries / orderedPhotoEntries / groupedAllPhotosByDate / allMotionPhotoEntries） ===
        expect(
          libraryStore.orderedPhotoEntries.any((e) => e.photo.id == 'sec_01'),
          isFalse,
        );
        expect(
          libraryStore.allPhotoEntries().any((e) => e.photo.id == 'sec_01'),
          isFalse,
        );
        expect(
          libraryStore.allMotionPhotoEntries().any((e) => e.photo.id == 'sec_01'),
          isFalse,
        );
        for (final group in libraryStore.groupedAllPhotosByDate()) {
          expect(group.dateLabel, isNot(lastYearDateLabel));
          expect(group.entries.any((e) => e.photo.id == 'sec_01'), isFalse);
        }
        expect(libraryStore.trashItems, isEmpty);
        expect(libraryStore.collectAllValidPhotoIds().contains('sec_01'), isFalse);
        expect(
          libraryStore.collectAllActiveMediaPaths().contains(secretPhotoPath),
          isFalse,
        );
        expect(
          libraryStore.collectAllActiveMediaPaths().contains(secretMotionPath),
          isFalse,
        );
        expect(
          libraryStore.collectAllActiveMediaPaths().contains(secretBgmPath),
          isFalse,
        );

        // === 攻击 5：MemoryInteractionStore 心动/悄悄话查询与落盘 JSON ===
        expect(interactionStore.extraHeartsFor('sec_01'), 0);
        expect(interactionStore.userWhispersFor('sec_01'), isEmpty);
        expect(interactionStore.extraHeartListenableFor('sec_01').value, 0);
        expect(interactionStore.totalExtraHeartsNotifier.value, 1);

        final persistedLibJson = storageBackend.files['library_state.json'] ?? '';
        final persistedMemJson =
            storageBackend.files['memories_state.json'] ?? '';
        for (final secret in <String>[
          secretCaption,
          secretLocation,
          secretWhisper,
          secretPresetWhisper,
          secretAlbumTitle,
          'sec_01',
        ]) {
          expect(persistedLibJson.contains(secret), isFalse);
          expect(persistedMemJson.contains(secret), isFalse);
        }

        // === 攻击 6：真实明文媒体与专属 BGM 均已被安全删除 ===
        await tester.pump();
        expect(File(secretPhotoPath).existsSync(), isFalse);
        expect(File(secretMotionPath).existsSync(), isFalse);
        expect(File(secretBgmPath).existsSync(), isFalse);
        expect(File(publicPhotoPath).existsSync(), isTrue);

        // === 攻击 7：搜索 UI 快捷地点标签与搜索输入零泄露 ===
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: libraryStore.galleryTheme,
          ambientTintEnabled: false,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => showMemorySearchSheet(
                      ctx,
                      libraryStore: libraryStore,
                      interactionStore: interactionStore,
                      theme: theme,
                      onOpenAlbum: (_) {},
                      onOpenPhoto: (_, _) {},
                    ),
                    child: const Text('OPEN_SEARCH'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('OPEN_SEARCH'));
        await tester.pumpAndSettle();

        final searchTextsBefore = _collectAllVisibleTexts(tester).join('\n');
        expect(searchTextsBefore.contains(secretLocation), isFalse);
        expect(searchTextsBefore.contains(secretAlbumTitle), isFalse);

        await tester.enterText(find.byType(TextField), secretWhisper);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.textContaining('没有找到与'), findsOneWidget);
        expect(find.textContaining(secretCaption), findsNothing);

        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );

    test(
      'DiagnosticLogService 脱敏黑名单 100% 拦截全部暗室/隐私/事务敏感关键词与变体（Dart + Native 合并摘要）',
      () async {
        final logService = DiagnosticLogService();
        logService.clear();

        const dirtyTokens = <String>[
          'vault_media',
          'vault_state',
          'vault_header',
          'rituals_state',
          'widget_snapshot',
          'restore_tx',
          'import_report_history',
          'import_triage_state',
          'media_imports',
          'user_voice',
          'vault_voice_tmp',
          'user_photos',
          'user_audio',
          'library_state',
          'memories_state',
          // 点号、连字符、大小写、前缀后缀变形与路径/中文注入
          'VAULT_MEDIA_PRIMARY',
          'vault-state-primary',
          'vault.header.json',
          'rituals-state.json',
          'widget.snapshot',
          'restore-tx-log',
          '/data/user/0/pkg/files/vault_media/a.wyvm',
          '绝密悄悄话明文',
          '12345678901234567890123456789012345678901', // >40 chars
        ];

        for (final dirty in dirtyTokens) {
          expect(
            DiagnosticLogService.sanitizeToken(dirty, fallback: 'blocked'),
            'blocked',
            reason: 'sanitizeToken 必须拦截敏感词或脏输入: "$dirty"',
          );
          logService.record(module: dirty, action: dirty, code: dirty);
        }

        // 同时注入原生侧脏诊断事件测试 _parseNativeEvent 二次清洗
        final summary = await logService.buildSanitizedSummary(
          fetchNative: () async => <Map<String, Object?>>[
            for (final dirty in dirtyTokens)
              <String, Object?>{
                'timestampMs': DateTime.now().millisecondsSinceEpoch,
                'module': dirty,
                'action': dirty,
                'code': dirty,
                'count': 1,
              },
          ],
        );

        const forbiddenSubstrings = <String>[
          'vault_media',
          'vault_state',
          'vault_header',
          'rituals_state',
          'widget_snapshot',
          'restore_tx',
          'user_photos',
          'user_audio',
          'library_state',
          'memories_state',
          'vault-state',
          'vault.header',
          '绝密悄悄话',
          '.wyvm',
        ];
        final lowerSummary = summary.toLowerCase();
        for (final forbidden in forbiddenSubstrings) {
          expect(
            lowerSummary.contains(forbidden.toLowerCase()),
            isFalse,
            reason: '脱敏诊断摘要严禁包含 "$forbidden"\nActual:\n$summary',
          );
        }
      },
    );
  });

  // ===========================================================================
  // 2. 双密码伪装与防暴破冷却攻破测试（Dart + UI 实跑）
  // ===========================================================================
  group('2. 双密码伪装与防暴破冷却攻破测试', () {
    testWidgets(
      '使用 decoy 访客密码解锁进入 VaultHomePage：0 泄露 primary 条目与真实总数、主界面零出现伪装暴露字眼',
      (WidgetTester tester) async {
        // 预先写入 primary（3 张机密图）与 decoy（1 张普通占位图）双分舱加密状态
        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.decoyPin = '246810';
        vaultBackend.stateByMode['primary'] = VaultStateSnapshot(
          items: <VaultPhotoItem>[
            VaultPhotoItem(
              id: 'prim_1',
              vaultFileName: 'p1.wyvm',
              originalAlbumId: 'a1',
              originalAlbumTitle: '主暗室绝密册',
              caption: 'PRIMARY_SECRET_ONE',
              location: '主暗室秘密地点1',
              takenDate: '2026.01.01',
              addedAt: 1001,
            ),
            VaultPhotoItem(
              id: 'prim_2',
              vaultFileName: 'p2.wyvm',
              originalAlbumId: 'a1',
              originalAlbumTitle: '主暗室绝密册',
              caption: 'PRIMARY_SECRET_TWO',
              location: '主暗室秘密地点2',
              takenDate: '2026.01.02',
              addedAt: 1002,
            ),
            VaultPhotoItem(
              id: 'prim_3',
              vaultFileName: 'p3.wyvm',
              originalAlbumId: 'a1',
              originalAlbumTitle: '主暗室绝密册',
              caption: 'PRIMARY_SECRET_THREE',
              location: '主暗室秘密地点3',
              takenDate: '2026.01.03',
              addedAt: 1003,
            ),
          ],
        ).toJsonString();
        vaultBackend.stateByMode['decoy'] = const VaultStateSnapshot(
          items: <VaultPhotoItem>[],
        ).toJsonString();

        final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
        final interactionStore = MemoryInteractionStore();
        final vaultStore = VaultStore();
        await libraryStore.load();
        await interactionStore.load();
        await vaultStore.refreshStatus();

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          VaultScope(
            notifier: vaultStore,
            child: MaterialApp(
              home: VaultGatePage(
                libraryStore: libraryStore,
                interactionStore: interactionStore,
                vaultStore: vaultStore,
                autoPromptBiometric: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 通过 PIN 键盘输入访客伪装密码 246810
        await _tapPinAndSubmit(tester, '246810');

        expect(find.byKey(const Key('vault_home_page')), findsOneWidget);
        expect(vaultStore.isUnlocked, isTrue);
        expect(vaultStore.isDecoyMode, isTrue);
        expect(vaultStore.items, isEmpty);

        // 全树遍历所有可见 Text / RichText / Semantics 标签
        final allTexts = _collectAllVisibleTexts(tester).join('\n');
        final lowerAll = allTexts.toLowerCase();

        // 绝不能泄露任何 primary 条目信息或真实总数 "3"
        expect(allTexts.contains('PRIMARY_SECRET'), isFalse);
        expect(allTexts.contains('主暗室绝密册'), isFalse);
        expect(allTexts.contains('共 3 帧'), isFalse);

        // VaultHomePage 主界面严禁出现暴露伪装身份的敏感字眼
        for (final forbidden in const <String>[
          '访客',
          '伪装',
          'decoy',
          '平行暗室',
          '假密码',
          '真实暗室',
        ]) {
          expect(
            lowerAll.contains(forbidden),
            isFalse,
            reason: 'decoy 解锁后的 VaultHomePage 严禁出现暴露词 "$forbidden"',
          );
        }

        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );

    testWidgets(
      '连续 5 次输入错误 PIN 触发防暴破冷却后，冷却期内持续狂点数字键/提交钮/生物识别钮完全被拦截',
      (WidgetTester tester) async {
        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.biometricAvailable = true;
        vaultBackend.biometricEnabled = true;

        final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
        final interactionStore = MemoryInteractionStore();
        final vaultStore = VaultStore();
        await libraryStore.load();
        await interactionStore.load();
        await vaultStore.refreshStatus();

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          VaultScope(
            notifier: vaultStore,
            child: MaterialApp(
              home: VaultGatePage(
                libraryStore: libraryStore,
                interactionStore: interactionStore,
                vaultStore: vaultStore,
                autoPromptBiometric: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 连续 5 次输入错误 PIN（故意包含有效长度 4-6 位）
        for (var attempt = 1; attempt <= 5; attempt++) {
          await _tapPinAndSubmit(tester, '9999');
          expect(vaultStore.isUnlocked, isFalse);
          expect(vaultBackend.unlockPinCalls, attempt);
        }

        // 第 5 次后应立即进入 30s 冷却态
        expect(find.byKey(const Key('vault_gate_cooldown_text')), findsOneWidget);
        expect(find.textContaining('冷却中'), findsOneWidget);
        expect(vaultStore.lockoutRemainingMs, greaterThan(0));

        final pinCallsBeforeSpam = vaultBackend.unlockPinCalls;
        final bioCallsBeforeSpam = vaultBackend.unlockBiometricCalls;

        // 冷却期内即使输入正确主密码 "135790" 并狂点提交钮与生物识别钮，也必须 100% 被拦截
        for (var round = 0; round < 3; round++) {
          for (final digit in const <String>['1', '3', '5', '7', '9', '0']) {
            await tester.tap(find.byKey(Key('vault_pin_key_$digit')));
            await tester.pump(const Duration(milliseconds: 20));
          }
          await tester.tap(find.byKey(const Key('vault_pin_submit')));
          await tester.pump(const Duration(milliseconds: 20));
          await tester.tap(find.byKey(const Key('vault_pin_biometric')));
          await tester.pump(const Duration(milliseconds: 20));
        }

        // 断言 UI 层 100% 拦截，原生解锁调用次数 0 增长，且未解锁
        expect(vaultBackend.unlockPinCalls, pinCallsBeforeSpam);
        expect(vaultBackend.unlockBiometricCalls, bioCallsBeforeSpam);
        expect(vaultStore.isUnlocked, isFalse);
        expect(find.byKey(const Key('vault_home_page')), findsNothing);

        // 退页前清理内部倒计时 Timer
        await tester.pumpWidget(const SizedBox.shrink());
        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );
  });

  // ===========================================================================
  // 3. 切后台重锁与异步竞态明文回填攻破测试（Dart + UI 实跑）
  // ===========================================================================
  group('3. 切后台重锁与异步竞态明文回填攻破测试', () {
    testWidgets(
      '打开 VaultHomePage 及内置暗室全屏看图器后触发 onAppBackgrounded()：内存立即清零、epoch 递增、UI 瞬间无明文并彻底退栈',
      (WidgetTester tester) async {
        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.mediaByMode['primary']!['img_1.wyvm'] = kTestPngBytes;
        vaultBackend.stateByMode['primary'] = const VaultStateSnapshot(
          items: <VaultPhotoItem>[
            VaultPhotoItem(
              id: 'v_item_1',
              vaultFileName: 'img_1.wyvm',
              originalAlbumId: 'a1',
              originalAlbumTitle: '私密原相册',
              caption: 'CONFIDENTIAL_VIEWER_CAPTION_777',
              location: 'CONFIDENTIAL_LOC_777',
              takenDate: '2026.05.20',
              addedAt: 2000,
              whispers: <WhisperNote>[
                WhisperNote(
                  author: '小满',
                  text: 'CONFIDENTIAL_WHISPER_777',
                  timeLabel: '22:00',
                ),
              ],
            ),
          ],
        ).toJsonString();

        final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
        final interactionStore = MemoryInteractionStore();
        final vaultStore = VaultStore();
        await libraryStore.load();
        await interactionStore.load();
        await vaultStore.unlockWithPin('135790');

        expect(vaultStore.isUnlocked, isTrue);
        expect(vaultStore.items.length, 1);
        final epochBeforeBg = vaultStore.sessionEpoch;

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          VaultScope(
            notifier: vaultStore,
            child: MaterialApp(
              home: Builder(
                builder: (ctx) => Scaffold(
                  key: const Key('safe_public_home'),
                  body: Center(
                    child: TextButton(
                      onPressed: () {
                        Navigator.of(ctx).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) => VaultHomePage(
                              libraryStore: libraryStore,
                              interactionStore: interactionStore,
                              vaultStore: vaultStore,
                            ),
                          ),
                        );
                      },
                      child: const Text('ENTER_VAULT_HOME'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 导航进入 VaultHomePage，等待暗室网格图帧完成解码后再点击打开内置全屏看图器
        await tester.tap(find.text('ENTER_VAULT_HOME'));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byKey(const Key('vault_home_page')), findsOneWidget);

        await tester.tap(find.byKey(const Key('vault_grid_item_v_item_1')));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byKey(const Key('vault_photo_viewer_page')), findsOneWidget);
        expect(find.text('CONFIDENTIAL_VIEWER_CAPTION_777'), findsOneWidget);

        // 模拟 App 切后台
        final bgFuture = vaultStore.onAppBackgrounded();

        // 同步断言（甚至未 await 完原生 lockVault 前）：内存必须已经瞬间清零！
        expect(vaultStore.items, isEmpty);
        expect(vaultStore.isUnlocked, isFalse);
        expect(vaultStore.sessionEpoch, greaterThan(epochBeforeBg));

        // 当帧立刻渲染：绝不可再残留任何暗室明文文案！
        await tester.pump();
        expect(find.text('CONFIDENTIAL_VIEWER_CAPTION_777'), findsNothing);
        expect(find.textContaining('CONFIDENTIAL_LOC_777'), findsNothing);

        await bgFuture;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // 内置全屏看图器与 VaultHomePage 均已自动撤离，回到安全公开首页
        expect(find.byKey(const Key('vault_photo_viewer_page')), findsNothing);
        expect(find.byKey(const Key('vault_home_page')), findsNothing);
        expect(find.byKey(const Key('safe_public_home')), findsOneWidget);
        expect(vaultBackend.lockVaultCalls, greaterThanOrEqualTo(1));

        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );

    test(
      '异步竞态截胡：unlockWithPin / movePhotosToVault / restorePhotosFromVault 挂起期间切后台，旧异步完成后绝不回填明文 _items',
      () async {
        // --- 场景 A：unlockWithPin 在 readVaultState 挂起期间被 onAppBackgrounded 截胡 ---
        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.stateByMode['primary'] = const VaultStateSnapshot(
          items: <VaultPhotoItem>[
            VaultPhotoItem(
              id: 'race_1',
              vaultFileName: 'r1.wyvm',
              originalAlbumId: 'a1',
              originalAlbumTitle: '竞态相册',
              caption: 'RACE_SECRET_CAPTION',
              addedAt: 100,
            ),
          ],
        ).toJsonString();

        final vaultStore = VaultStore();
        final readGate = Completer<void>();
        vaultBackend.readStateGate = readGate;

        final unlockFuture = vaultStore.unlockWithPin('135790');
        // 等待 unlockWithPin 推进到 readVaultState 挂起点
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(vaultBackend.activeMode, 'primary');

        // 切后台截胡
        await vaultStore.onAppBackgrounded();
        expect(vaultStore.isUnlocked, isFalse);
        expect(vaultStore.items, isEmpty);

        // 放行旧 readVaultState（假装原生在锁前已经拿到明文并回传）
        vaultBackend.activeMode = 'primary'; // 故意制造最恶劣竞态：让旧 readVaultState 成功返回明文
        readGate.complete();
        vaultBackend.readStateGate = null;
        await unlockFuture;

        // 断言绝不回填明文 _items，且保持锁定态！
        expect(vaultStore.isUnlocked, isFalse);
        expect(vaultStore.items, isEmpty);

        // --- 场景 B：movePhotosToVault 在 encryptFileIntoVault 挂起期间被 onAppBackgrounded 截胡 ---
        vaultBackend.activeMode = 'none';
        await vaultStore.unlockWithPin('135790');
        expect(vaultStore.items.length, 1);

        final pPath = await writeTempTestPhoto(tempDir, fileName: 'race_move.photo');
        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        final interactionStore = MemoryInteractionStore(useDetailedStorage: true);
        await libraryStore.load();
        await interactionStore.load();
        final album = libraryStore.createAlbum(
          title: '竞态公开册',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'race_pub_1',
              assetPath: pPath,
              timeLabel: '11:00',
              dateLabel: '2026.10.01',
              caption: '竞态移入照片',
              aspectHint: 'portrait',
              location: '地点',
            ),
          ],
        );
        await libraryStore.flushChanges();

        final encGate = Completer<void>();
        vaultBackend.encryptGate = encGate;

        final moveFuture = vaultStore.movePhotosToVault(
          libraryStore: libraryStore,
          interactionStore: interactionStore,
          sourceAlbumId: album.albumId,
          photoIds: const <String>['race_pub_1'],
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // 挂起期间切后台截胡
        await vaultStore.onAppBackgrounded();
        expect(vaultStore.items, isEmpty);
        expect(vaultStore.isUnlocked, isFalse);

        // 放行旧加密回调（即使模拟其成功返回也不得回填内存或删除公开照片）
        vaultBackend.activeMode = 'primary';
        encGate.complete();
        vaultBackend.encryptGate = null;

        await expectLater(
          moveFuture,
          throwsA(isA<VaultException>().having((e) => e.code, 'code', 'vault_locked')),
        );
        expect(vaultStore.isUnlocked, isFalse);
        expect(vaultStore.items, isEmpty);
        expect(libraryStore.albumById(album.albumId)!.photos.length, 1);
        expect(File(pPath).existsSync(), isTrue);

        // --- 场景 C：restorePhotosFromVault 在 decryptFileFromVault 挂起期间被 onAppBackgrounded 截胡 ---
        vaultBackend.activeMode = 'none';
        await vaultStore.unlockWithPin('135790');
        vaultBackend.mediaByMode['primary']!['r1.wyvm'] = kTestPngBytes;
        expect(vaultStore.items.length, 1);

        final decGate = Completer<void>();
        vaultBackend.decryptGate = decGate;

        final restoreFuture = vaultStore.restorePhotosFromVault(
          libraryStore: libraryStore,
          interactionStore: interactionStore,
          vaultItemIds: const <String>['race_1'],
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        await vaultStore.onAppBackgrounded();
        expect(vaultStore.isUnlocked, isFalse);
        expect(vaultStore.items, isEmpty);

        vaultBackend.activeMode = 'primary';
        decGate.complete();
        vaultBackend.decryptGate = null;

        await expectLater(
          restoreFuture,
          throwsA(isA<VaultException>().having((e) => e.code, 'code', 'vault_locked')),
        );
        expect(vaultStore.isUnlocked, isFalse);
        expect(vaultStore.items, isEmpty);
        // 原 .wyvm 密文绝不被删，半成品解密明文已触发删除清理
        expect(vaultBackend.deletedVaultMediaNames.contains('r1.wyvm'), isFalse);
        expect(vaultBackend.mediaByMode['primary']!.containsKey('r1.wyvm'), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        for (final restoredPath in vaultBackend.decryptedRestoredPaths) {
          expect(File(restoredPath).existsSync(), isFalse);
        }

        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );
  });

  // ===========================================================================
  // 4. 磁盘满/落盘失败事务回滚攻破测试
  // ===========================================================================
  group('4. 磁盘满/落盘失败事务回滚攻破测试', () {
    test(
      '移入暗室时公开库 writeDetailed 抛 disk_full（及结构化 ok=false）均完整回滚：绝不删原明文，且清理半成品 .wyvm',
      () async {
        for (final throwMode in const <bool>[true, false]) {
          storageBackend.files.clear();
          storageBackend.throwPlatformExceptionOnWriteError = throwMode;
          storageBackend.injectWriteErrorCode = null;
          storageBackend.deletedLocalPaths.clear();
          vaultBackend.deletedVaultMediaNames.clear();

          final photoPath = await writeTempTestPhoto(
            tempDir,
            fileName: 'diskfull_in_$throwMode.photo',
          );
          final motionPath =
              '${tempDir.path}${Platform.pathSeparator}diskfull_in_$throwMode.motion.mp4';
          await File(motionPath).writeAsBytes(<int>[1, 2, 3, 4], flush: true);

          final libraryStore = AlbumLibraryStore(
            extractPalette: _stubPalette,
            useDetailedStorage: true,
          );
          final interactionStore = MemoryInteractionStore(
            useDetailedStorage: true,
          );
          final vaultStore = VaultStore();

          await libraryStore.load();
          await interactionStore.load();
          final album = libraryStore.createAlbum(
            title: '磁盘满移入测试册',
            initialPhotos: <PhotoItem>[
              PhotoItem(
                id: 'df_in_1',
                assetPath: photoPath,
                timeLabel: '09:00',
                dateLabel: '2026.08.08',
                caption: '绝不能丢的原图',
                aspectHint: 'portrait',
                location: '杭州',
                mediaType: PhotoMediaType.motionPhoto.storageValue,
                motionVideoPath: motionPath,
              ),
            ],
          );
          interactionStore.addHearts('df_in_1', count: 2);
          await libraryStore.flushChanges();
          await interactionStore.flush();

          await vaultStore.setupVault(primaryPin: '135790');

          // 在下一次 library_state.json 写盘时注入 disk_full
          storageBackend.injectWriteErrorCode = (fileName, _) =>
              fileName == 'library_state.json' ? 'disk_full' : null;

          await expectLater(
            vaultStore.movePhotosToVault(
              libraryStore: libraryStore,
              interactionStore: interactionStore,
              sourceAlbumId: album.albumId,
              photoIds: const <String>['df_in_1'],
            ),
            throwsA(isA<StateError>()),
          );

          // 1. 公开库内存完整回滚，照片仍在原相册
          expect(libraryStore.albumById(album.albumId)!.photos.length, 1);
          expect(libraryStore.albumById(album.albumId)!.photos.first.id, 'df_in_1');
          expect(libraryStore.lastPersistenceError, 'disk_full');
          // 2. 原明文主图与实况伴生视频 100% 完好存在，绝不调用 deleteLocalFile
          expect(File(photoPath).existsSync(), isTrue);
          expect(File(motionPath).existsSync(), isTrue);
          expect(storageBackend.deletedLocalPaths, isEmpty);
          // 3. 暗室内存与加密索引已回滚，半成品 .wyvm 已清理
          expect(vaultStore.items, isEmpty);
          expect(vaultBackend.mediaByMode['primary']!, isEmpty);
          expect(vaultBackend.deletedVaultMediaNames.length, 2);
          // 4. 公开互动未丢失
          expect(interactionStore.extraHeartsFor('df_in_1'), 2);

          vaultStore.dispose();
          libraryStore.dispose();
          interactionStore.dispose();
        }
      },
    );

    test(
      '移出暗室时公开库 writeDetailed 抛 disk_full：绝不删除原 .wyvm 密文、暗室条目完好、半成品解密明文自动清理',
      () async {
        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        final interactionStore = MemoryInteractionStore(
          useDetailedStorage: true,
        );
        final vaultStore = VaultStore();

        await libraryStore.load();
        await interactionStore.load();

        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.mediaByMode['primary']!['keep_me.wyvm'] = kTestPngBytes;
        vaultBackend.mediaByMode['primary']!['keep_me_motion.wyvm'] =
            Uint8List.fromList(<int>[0, 0, 0, 12, 0x66, 0x74, 0x79, 0x70]);
        vaultBackend.stateByMode['primary'] = const VaultStateSnapshot(
          items: <VaultPhotoItem>[
            VaultPhotoItem(
              id: 'df_out_1',
              vaultFileName: 'keep_me.wyvm',
              vaultMotionFileName: 'keep_me_motion.wyvm',
              originalAlbumId: 'missing_album',
              originalAlbumTitle: '还原目标册',
              caption: '绝不能丢的暗室密文',
              isLivePhoto: true,
              addedAt: 500,
            ),
          ],
        ).toJsonString();

        await vaultStore.unlockWithPin('135790');
        expect(vaultStore.items.length, 1);

        // 注入 disk_full 到公开库落盘
        storageBackend.throwPlatformExceptionOnWriteError = true;
        storageBackend.injectWriteErrorCode = (fileName, _) =>
            fileName == 'library_state.json' ? 'disk_full' : null;

        await expectLater(
          vaultStore.restorePhotosFromVault(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            vaultItemIds: const <String>['df_out_1'],
          ),
          throwsA(isA<StateError>()),
        );

        // 1. 暗室 .wyvm 密文绝未被删，条目仍在暗室
        expect(vaultBackend.deletedVaultMediaNames, isEmpty);
        expect(
          vaultBackend.mediaByMode['primary']!.containsKey('keep_me.wyvm'),
          isTrue,
        );
        expect(
          vaultBackend.mediaByMode['primary']!.containsKey('keep_me_motion.wyvm'),
          isTrue,
        );
        expect(vaultStore.items.length, 1);
        // 2. 公开库完整回滚（无残缺相册或照片）
        expect(libraryStore.albums, isEmpty);
        expect(libraryStore.lastPersistenceError, 'disk_full');
        // 3. Stage 1 解密出的半成品明文文件已触发删除清理
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(vaultBackend.decryptedRestoredPaths.length, 2);
        for (final path in vaultBackend.decryptedRestoredPaths) {
          expect(File(path).existsSync(), isFalse);
        }

        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );
  });

  // ===========================================================================
  // 5. Android 原生文件边界、内存清零与 Release Merged Manifest 合规实测
  // ===========================================================================
  group('5. Android 原生配置与文件边界静态合规实测', () {
    final repoRoot = Directory.current.path;

    test('file_paths.xml 零 user_photos/、零 files-path、零 vault_media/', () {
      final file = File(
        '$repoRoot/android/app/src/main/res/xml/file_paths.xml',
      );
      expect(file.existsSync(), isTrue);
      final xml = file.readAsStringSync();
      expect(xml.contains('user_photos'), isFalse);
      expect(xml.contains('user_audio'), isFalse);
      expect(xml.contains('vault_media'), isFalse);
      expect(xml.contains('files-path'), isFalse);
      expect(xml.contains('shared_postcards/'), isTrue);
      expect(xml.contains('shared_exports/'), isTrue);
    });

    test('data_extraction_rules.xml 全量禁用 cloud-backup 与 device-transfer', () {
      final file = File(
        '$repoRoot/android/app/src/main/res/xml/data_extraction_rules.xml',
      );
      expect(file.existsSync(), isTrue);
      final xml = file.readAsStringSync();
      expect(xml.contains('<cloud-backup'), isTrue);
      expect(xml.contains('<device-transfer>'), isTrue);
      for (final domain in const <String>[
        'root',
        'file',
        'database',
        'sharedpref',
        'external',
      ]) {
        final matches = RegExp(
          '<exclude\\s+domain="$domain"\\s+path="\\."\\s*/>',
        ).allMatches(xml).length;
        expect(
          matches,
          2,
          reason: 'domain="$domain" 必须在 cloud-backup 与 device-transfer 中均被禁用',
        );
      }
    });

    test('main AndroidManifest.xml 显式 allowBackup="false" 与 V11 零信任权限白名单声明', () {
      final file = File('$repoRoot/android/app/src/main/AndroidManifest.xml');
      expect(file.existsSync(), isTrue);
      final xml = file.readAsStringSync();
      expect(xml.contains('android:allowBackup="false"'), isTrue);
      expect(xml.contains('android:fullBackupContent="false"'), isTrue);
      expect(xml.contains('android:usesCleartextTraffic="false"'), isTrue);
      // V11 拍板允许双人同步按需声明的 4 项网络权限
      for (final requiredV11Perm in const <String>[
        'android.permission.INTERNET',
        'android.permission.ACCESS_NETWORK_STATE',
        'android.permission.ACCESS_WIFI_STATE',
        'android.permission.CHANGE_WIFI_MULTICAST_STATE',
      ]) {
        expect(
          xml.contains('android:name="$requiredV11Perm"'),
          isTrue,
          reason: 'V11 main AndroidManifest.xml 应显式声明按需同步权限 $requiredV11Perm',
        );
      }
      // 硬红线：严禁前台服务，显式剥离 WorkManager 网络监听与 ML Kit 遥测上报组件
      expect(
        RegExp(
          r'android\.permission\.FOREGROUND_SERVICE"\s+tools:node="remove"',
        ).hasMatch(xml),
        isTrue,
      );
      for (final strippedComponent in const <String>[
        'ConstraintProxy\$NetworkStateProxy',
        'SystemForegroundService',
        'TransportBackendDiscovery',
        'JobInfoSchedulerService',
        'AlarmManagerSchedulerBroadcastReceiver',
      ]) {
        expect(
          RegExp(
            '${RegExp.escape(strippedComponent)}"\\s+tools:node="remove"',
          ).hasMatch(xml),
          isTrue,
          reason: 'main AndroidManifest.xml 必须用 tools:node="remove" 剥离 $strippedComponent',
        );
      }
    });

    test('VaultMediaDataSource.kt LRU 淘汰与 close() 均对明文块与 DEK 执行 Arrays.fill 清零', () {
      final file = File(
        '$repoRoot/android/app/src/main/kotlin/com/withyou/couple_photo_prototype/VaultMediaDataSource.kt',
      );
      expect(file.existsSync(), isTrue);
      final src = file.readAsStringSync();
      final zeroCalls = RegExp(r'Arrays\.fill\([^,]+,\s*0\.toByte\(\)\)').allMatches(src).length;
      expect(zeroCalls, greaterThanOrEqualTo(5));
      expect(src.contains('Arrays.fill(dekCopy, 0.toByte())'), isTrue);
      expect(src.contains('Arrays.fill(chunk, 0.toByte())'), isTrue);
    });

    test('Release Merged Manifest 严守 V11 零信任权限白名单、零前台服务/遥测且含 allowBackup="false"', () {
      final releaseManifest = File(
        '$repoRoot/build/app/intermediates/merged_manifest/release/processReleaseMainManifest/AndroidManifest.xml',
      );
      expect(
        releaseManifest.existsSync(),
        isTrue,
        reason: '需先执行 :app:processReleaseMainManifest 生成合并 Manifest',
      );
      final xml = releaseManifest.readAsStringSync();
      final forbiddenPattern = RegExp(
        r'FOREGROUND_SERVICE|TransportBackendDiscovery|JobInfoSchedulerService|AlarmManagerSchedulerBroadcastReceiver|ConstraintProxy\$NetworkStateProxy|SystemForegroundService|com\.google\.android\.datatransport|com\.google\.firebase\.analytics|com\.google\.android\.gms\.ads',
      );
      expect(
        forbiddenPattern.allMatches(xml),
        isEmpty,
        reason: 'Release Merged Manifest 发现违规前台服务或遥测/广告声明',
      );
      const v11AllowedPermissions = <String>{
        'android.permission.VIBRATE',
        'android.permission.USE_BIOMETRIC',
        'android.permission.USE_FINGERPRINT',
        'android.permission.CAMERA',
        'android.permission.READ_MEDIA_IMAGES',
        'android.permission.READ_MEDIA_VISUAL_USER_SELECTED',
        'android.permission.READ_EXTERNAL_STORAGE',
        'android.permission.WRITE_EXTERNAL_STORAGE',
        'android.permission.POST_NOTIFICATIONS',
        'android.permission.RECEIVE_BOOT_COMPLETED',
        'android.permission.RECORD_AUDIO',
        'android.permission.WAKE_LOCK',
        'android.permission.INTERNET',
        'android.permission.ACCESS_NETWORK_STATE',
        'android.permission.ACCESS_WIFI_STATE',
        'android.permission.CHANGE_WIFI_MULTICAST_STATE',
        'com.withyou.couple_photo_prototype.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION',
      };
      for (final m in RegExp(
        r'<uses-permission[^>]*android:name="([^"]+)"',
      ).allMatches(xml)) {
        final perm = m.group(1)!;
        expect(
          v11AllowedPermissions.contains(perm),
          isTrue,
          reason: 'Release Merged Manifest 出现 V11 白名单之外的未授权权限: $perm',
        );
      }
      expect(xml.contains('android:allowBackup="false"'), isTrue);
      expect(xml.contains('android:usesCleartextTraffic="false"'), isTrue);
    });
  });

  // ===========================================================================
  // 6. Wave 4 安全红队永久防回归严格正断言（全部 12 项缺陷清零门禁）
  // ===========================================================================
  group('6. Wave 4 安全红队永久防回归正断言', () {
    testWidgets(
      '[Reg-1] P1-1: decoy 伪装模式下弹出 VaultSetupSheet 彻底隐藏双轨与生物识别且 0 暴露敏感词',
      (WidgetTester tester) async {
        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.decoyPin = '246810';
        vaultBackend.biometricAvailable = true;
        vaultBackend.biometricEnabled = true;
        vaultBackend.stateByMode['decoy'] = const VaultStateSnapshot()
            .toJsonString();

        final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
        final interactionStore = MemoryInteractionStore();
        final vaultStore = VaultStore();
        await libraryStore.load();
        await interactionStore.load();
        await vaultStore.unlockWithPin('246810');
        expect(vaultStore.isDecoyMode, isTrue);
        // DECOY 态绝不暴露主暗室生物识别启用状态
        expect(vaultStore.biometricEnabled, isFalse);

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          VaultScope(
            notifier: vaultStore,
            child: MaterialApp(
              home: VaultHomePage(
                libraryStore: libraryStore,
                interactionStore: interactionStore,
                vaultStore: vaultStore,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 在 decoy 伪装暗室中点击右上角齿轮按钮
        await tester.tap(find.byKey(const Key('vault_home_settings_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('vault_setup_sheet')), findsOneWidget);

        // 严格断言：访客伪装密码入口与主暗室生物识别开关均彻底隐藏
        expect(find.byKey(const Key('vault_setup_decoy_pin_tile')), findsNothing);
        expect(find.byKey(const Key('vault_setup_biometric_switch')), findsNothing);

        final sheetTexts = _collectAllVisibleTexts(tester).join('\n');
        final lowerTexts = sheetTexts.toLowerCase();
        const forbiddenKeywords = <String>[
          '访客',
          '伪装',
          'decoy',
          '主密码',
          '平行暗室',
          '真实暗室',
        ];
        final exposedKeywords = <String>[
          for (final kw in forbiddenKeywords)
            if (lowerTexts.contains(kw)) kw,
        ];
        expect(
          exposedKeywords,
          isEmpty,
          reason: 'decoy 设置抽屉严禁暴露任何伪装/双轨字眼，命中: $exposedKeywords',
        );

        Future<void> tapDigitsAndNext(String pin) async {
          for (final ch in pin.split('')) {
            final keyFinder = find.byKey(Key('vault_setup_digit_$ch'));
            await tester.ensureVisible(keyFinder);
            await tester.tap(keyFinder);
            await tester.pump();
          }
          final submit = find.byKey(const Key('vault_setup_submit_btn'));
          await tester.ensureVisible(submit);
          await tester.tap(submit);
          await tester.pumpAndSettle();
        }

        // 点击进入修改密码数字键盘
        await tester.tap(find.byKey(const Key('vault_setup_change_pin_tile')));
        await tester.pumpAndSettle();

        // 进一步攻击：在 decoy 设置抽屉输入错误当前密码，验证报错文案依然零暴露「主密码」
        await tapDigitsAndNext('0000');
        await tapDigitsAndNext('5555');
        await tapDigitsAndNext('5555');

        final errTexts = _collectAllVisibleTexts(tester).join('\n').toLowerCase();
        for (final kw in forbiddenKeywords) {
          expect(
            errTexts.contains(kw),
            isFalse,
            reason: 'decoy 改密错误提示严禁暴露 "$kw"',
          );
        }

        // 再次攻击：在 decoy 态尝试把新密码设为与主密码 135790 碰撞，必须泛化报错且不露馅
        await tapDigitsAndNext('246810');
        await tapDigitsAndNext('135790');
        await tapDigitsAndNext('135790');

        final collisionTexts = _collectAllVisibleTexts(tester).join('\n').toLowerCase();
        for (final kw in forbiddenKeywords) {
          expect(
            collisionTexts.contains(kw),
            isFalse,
            reason: 'decoy 碰撞主密码错误提示严禁暴露 "$kw"',
          );
        }

        await tester.pumpWidget(const SizedBox.shrink());
        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );

    test(
      '[Reg-2] P1-5: 批量 2 张移出暗室收敛为单次原子写盘，第 1 次写盘遇 disk_full 整批回滚 0 撕裂 0 孤儿明文 0 密文丢失',
      () async {
        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        final interactionStore = MemoryInteractionStore(
          useDetailedStorage: true,
        );
        final vaultStore = VaultStore();
        await libraryStore.load();
        await interactionStore.load();

        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.mediaByMode['primary']!['b1.wyvm'] = kTestPngBytes;
        vaultBackend.mediaByMode['primary']!['b2.wyvm'] = kTestPngBytes;
        vaultBackend.stateByMode['primary'] = const VaultStateSnapshot(
          items: <VaultPhotoItem>[
            VaultPhotoItem(
              id: 'batch_1',
              vaultFileName: 'b1.wyvm',
              originalAlbumId: 'a_batch',
              originalAlbumTitle: '批量还原册',
              addedAt: 10,
            ),
            VaultPhotoItem(
              id: 'batch_2',
              vaultFileName: 'b2.wyvm',
              originalAlbumId: 'a_batch',
              originalAlbumTitle: '批量还原册',
              addedAt: 11,
            ),
          ],
        ).toJsonString();

        await vaultStore.unlockWithPin('135790');

        // 批量 2 张已收敛为单次原子写盘：在第 1 次 library_state.json 写盘注入 disk_full
        storageBackend.libraryWriteCount = 0;
        storageBackend.injectWriteErrorCode = (fileName, writeIndex) =>
            (fileName == 'library_state.json' && writeIndex == 1)
            ? 'disk_full'
            : null;

        await expectLater(
          vaultStore.restorePhotosFromVault(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            vaultItemIds: const <String>['batch_1', 'batch_2'],
          ),
          throwsA(isA<StateError>()),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // 1. 确认严格仅触发 1 次批量原子写盘（杜绝逐张写盘半提交）
        expect(storageBackend.libraryWriteCount, 1);
        // 2. 公开库 0 撕裂（无任何半提交照片或空相册残留）
        expect(libraryStore.allPhotoEntries(), isEmpty);
        expect(libraryStore.albums, isEmpty);
        // 3. 暗室 2 张条目与 .wyvm 密文 100% 完好未删
        expect(vaultStore.items.length, 2);
        expect(vaultBackend.deletedVaultMediaNames, isEmpty);
        expect(vaultBackend.mediaByMode['primary']!.containsKey('b1.wyvm'), isTrue);
        expect(vaultBackend.mediaByMode['primary']!.containsKey('b2.wyvm'), isTrue);
        // 4. 全部 2 个已解密临时明文文件均被物理清理，0 孤儿明文残留
        expect(vaultBackend.decryptedRestoredPaths.length, 2);
        for (final path in vaultBackend.decryptedRestoredPaths) {
          expect(
            File(path).existsSync(),
            isFalse,
            reason: '批量回滚必须清理全部本次解密出的明文文件: $path',
          );
        }

        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );

    test(
      '[Reg-3] P1-4: VaultDecryptedImageProvider 切后台竞态 0 明文帧投递、0 缓存残留且解密明文 Uint8List 100% 归零',
      () async {
        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.mediaByMode['primary']!['img_race.wyvm'] = kTestPngBytes;

        final capturingService = _CapturingVaultService();
        final vaultStore = VaultStore(service: capturingService);
        await vaultStore.unlockWithPin('135790');

        final gate = Completer<void>();
        vaultBackend.readImageGate = gate;

        final provider = vaultStore.imageProviderFor(
          const VaultPhotoItem(
            id: 'img_race',
            vaultFileName: 'img_race.wyvm',
            originalAlbumId: 'a1',
            originalAlbumTitle: 'A',
            addedAt: 1,
          ),
        );

        final stream = provider.resolve(ImageConfiguration.empty);
        var frameArrivedAfterLock = false;
        final listener = ImageStreamListener(
          (info, _) {
            frameArrivedAfterLock = true;
            info.dispose();
          },
          onError: (_, _) {},
        );
        stream.addListener(listener);

        await Future<void>.delayed(const Duration(milliseconds: 20));
        await vaultStore.onAppBackgrounded();
        expect(vaultStore.isUnlocked, isFalse);

        // 模拟原生在切后台临界毫秒已完成解码并沿 MethodChannel 回传明文字节
        vaultBackend.activeMode = 'primary';
        gate.complete();
        vaultBackend.readImageGate = null;
        await Future<void>.delayed(const Duration(milliseconds: 60));

        // 1. 严格拦截：切后台后严禁有任何明文帧送达监听者或滞留 ImageCache
        expect(frameArrivedAfterLock, isFalse);
        expect(PaintingBinding.instance.imageCache.currentSize, 0);
        // 2. 严格内存归零：捕获到的明文 Uint8List 必须全部被 fillRange 置 0
        expect(capturingService.returnedBuffers, isNotEmpty);
        for (final buf in capturingService.returnedBuffers) {
          expect(
            buf.every((b) => b == 0),
            isTrue,
            reason: '解密所得明文 Uint8List 在丢弃/退出前必须全部归零',
          );
        }

        // 3. 进一步验证正常解锁解码成功后明文 Uint8List 同样会被立刻归零
        vaultBackend.activeMode = 'none';
        capturingService.returnedBuffers.clear();
        await vaultStore.unlockWithPin('135790');
        final okProvider = vaultStore.imageProviderFor(
          const VaultPhotoItem(
            id: 'img_ok',
            vaultFileName: 'img_race.wyvm',
            originalAlbumId: 'a1',
            originalAlbumTitle: 'A',
            addedAt: 2,
          ),
        );
        final decodedFrame = Completer<void>();
        final okStream = okProvider.resolve(ImageConfiguration.empty);
        final okListener = ImageStreamListener(
          (info, _) {
            info.dispose();
            if (!decodedFrame.isCompleted) decodedFrame.complete();
          },
          onError: (e, _) {
            if (!decodedFrame.isCompleted) decodedFrame.completeError(e);
          },
        );
        okStream.addListener(okListener);
        await decodedFrame.future.timeout(const Duration(seconds: 3));
        expect(capturingService.returnedBuffers, hasLength(1));
        expect(
          capturingService.returnedBuffers.single.every((b) => b == 0),
          isTrue,
          reason: '正常解码转入 ImmutableBuffer 后原始明文 Uint8List 也必须立即归零',
        );

        okStream.removeListener(okListener);
        stream.removeListener(listener);
        PaintingBinding.instance.imageCache.clear();
        vaultStore.dispose();
      },
    );

    test(
      '[Reg-4] P1-6: Release Merged Manifest 严守 V11 零前台服务/0 遥测/禁云备份/禁明文流量 & WYE1 明文头零暗室规模泄露',
      () {
        final repoRoot = Directory.current.path;
        final releaseManifest = File(
          '$repoRoot/build/app/intermediates/merged_manifest/release/processReleaseMainManifest/AndroidManifest.xml',
        );
        expect(
          releaseManifest.existsSync(),
          isTrue,
          reason: '需先执行 :app:processReleaseMainManifest 生成 Release 合并清单',
        );
        final releaseXml = releaseManifest.readAsStringSync();
        final releaseForbidden = RegExp(
          r'FOREGROUND_SERVICE|TransportBackendDiscovery|JobInfoSchedulerService|AlarmManagerSchedulerBroadcastReceiver|ConstraintProxy\$NetworkStateProxy|SystemForegroundService|com\.google\.android\.datatransport|com\.google\.firebase\.analytics|com\.google\.android\.gms\.ads',
        );
        expect(
          releaseForbidden.allMatches(releaseXml),
          isEmpty,
          reason: 'Release Merged Manifest 严禁出现前台服务或遥测/广告权限与组件',
        );
        expect(releaseXml.contains('android:allowBackup="false"'), isTrue);
        expect(releaseXml.contains('android:fullBackupContent="false"'), isTrue);
        expect(
          releaseXml.contains('android:usesCleartextTraffic="false"'),
          isTrue,
        );

        // 核验 WYE1 未加密明文头源码严禁写入 hasVault / vaultItemCount / vaultAlbumCount / trashCount
        // （兼容 V11 领域拆骨后的 Wye1CryptoStream.kt 与 BackupArchiveController.kt）
        final kotlinRoot =
            '$repoRoot/android/app/src/main/kotlin/com/withyou/couple_photo_prototype';
        final backupKt = <String>[
          '$kotlinRoot/BackupArchiveController.kt',
          '$kotlinRoot/BackupArchiveEngine.kt',
          '$kotlinRoot/BackupArchivePolicy.kt',
          '$kotlinRoot/Wye1CryptoStream.kt',
        ]
            .map(File.new)
            .where((f) => f.existsSync())
            .map((f) => f.readAsStringSync())
            .join('\n');
        final headerMatch = RegExp(
          r'val headerObj = JSONObject\(\)\.apply \{([\s\S]*?)\n\s*\}',
        ).firstMatch(backupKt);
        expect(headerMatch, isNotNull);
        final headerBody = headerMatch!.group(1)!;
        for (final leakKey in const <String>[
          '"hasVault"',
          '"vaultItemCount"',
          '"vaultAlbumCount"',
          '"trashCount"',
        ]) {
          expect(
            headerBody.contains(leakKey),
            isFalse,
            reason: 'WYE1 未加密明文头严禁泄露隐私规模字段 $leakKey',
          );
        }
      },
    );

    testWidgets(
      '[Reg-5] P1-4: VaultHomePage 图片解码在途被 onAppBackgrounded 清缓存+退栈卸载时 0 未捕获 disposed StateError',
      (WidgetTester tester) async {
        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.mediaByMode['primary']!['img_dispose.wyvm'] = kTestPngBytes;
        vaultBackend.stateByMode['primary'] = const VaultStateSnapshot(
          items: <VaultPhotoItem>[
            VaultPhotoItem(
              id: 'img_dispose',
              vaultFileName: 'img_dispose.wyvm',
              originalAlbumId: 'a1',
              originalAlbumTitle: 'A',
              caption: 'RACE_DISPOSE_CAPTION',
              addedAt: 1,
            ),
          ],
        ).toJsonString();

        final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
        final interactionStore = MemoryInteractionStore();
        final vaultStore = VaultStore();
        await libraryStore.load();
        await interactionStore.load();
        await vaultStore.unlockWithPin('135790');

        // 挂起暗室图片字节读取，确保进入 VaultHomePage 时解码尚在途
        final gate = Completer<void>();
        vaultBackend.readImageGate = gate;

        final uncaughtErrors = <Object>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (FlutterErrorDetails details) {
          uncaughtErrors.add(details.exception);
        };
        addTearDown(() {
          FlutterError.onError = prevOnError;
        });

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          VaultScope(
            notifier: vaultStore,
            child: MaterialApp(
              home: Builder(
                builder: (ctx) => Scaffold(
                  key: const Key('reg5_public_home'),
                  body: Center(
                    child: TextButton(
                      onPressed: () {
                        Navigator.of(ctx).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) => VaultHomePage(
                              libraryStore: libraryStore,
                              interactionStore: interactionStore,
                              vaultStore: vaultStore,
                            ),
                          ),
                        );
                      },
                      child: const Text('OPEN_VAULT_REG5'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('OPEN_VAULT_REG5'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('vault_home_page')), findsOneWidget);

        // 在图片解码仍在 readImageGate 挂起时立刻切后台：清 liveImages 并退栈卸载 VaultHomePage
        await vaultStore.onAppBackgrounded();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byKey(const Key('vault_home_page')), findsNothing);
        expect(find.byKey(const Key('reg5_public_home')), findsOneWidget);

        // 放行在途解码回传，旧 OneFrameImageStreamCompleter 会在此崩溃抛出 Stream has been disposed
        vaultBackend.activeMode = 'primary';
        gate.complete();
        vaultBackend.readImageGate = null;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(
          uncaughtErrors,
          isEmpty,
          reason: '切后台卸载暗室页后在途解码完成绝不可抛出 StateError: $uncaughtErrors',
        );
        expect(PaintingBinding.instance.imageCache.currentSize, 0);

        PaintingBinding.instance.imageCache.clear();
        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );

    testWidgets(
      '[Reg-6] P2-1: VaultGatePage 已初始化重进必调 refreshStatus() 即时清除已过期冷却并恢复解锁',
      (WidgetTester tester) async {
        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.lockoutRemainingMs = 30000;
        vaultBackend.failedAttempts = 5;

        final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
        final interactionStore = MemoryInteractionStore();
        final vaultStore = VaultStore();
        await libraryStore.load();
        await interactionStore.load();
        await vaultStore.refreshStatus();
        expect(vaultStore.lockoutRemainingMs, 30000);

        // 模拟原生侧冷却已自然到期（lockoutRemainingMs 归零）
        vaultBackend.lockoutRemainingMs = 0;
        final statusCallsBeforeOpen = vaultBackend.getVaultStatusCalls;

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          VaultScope(
            notifier: vaultStore,
            child: MaterialApp(
              home: VaultGatePage(
                libraryStore: libraryStore,
                interactionStore: interactionStore,
                vaultStore: vaultStore,
                autoPromptBiometric: false,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        // 1. 严格断言重进时必然向原生刷新状态且即时清除过期冷却横幅
        expect(vaultBackend.getVaultStatusCalls, greaterThan(statusCallsBeforeOpen));
        expect(find.byKey(const Key('vault_gate_cooldown_text')), findsNothing);
        expect(vaultStore.lockoutRemainingMs, 0);

        // 2. 冷却已清除，立即输入正确 PIN 应顺利解锁进入 VaultHomePage
        await _tapPinAndSubmit(tester, '135790');
        expect(vaultStore.isUnlocked, isTrue);
        expect(find.byKey(const Key('vault_home_page')), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );

    test(
      '[Reg-7] 项4事务对齐: 公开快照先提交后 memories_state.json 遇 disk_full 不吞错、不提前删源明文并进入 inProgress，解除后重放幂等收敛',
      () async {
        vaultBackend.enableStage2TransferChannel = true;
        final photoPath = await writeTempTestPhoto(
          tempDir,
          fileName: 'reg7_whisper_fail.photo',
        );
        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        final interactionStore = MemoryInteractionStore(
          useDetailedStorage: true,
        );
        final vaultStore = VaultStore();

        await libraryStore.load();
        await interactionStore.load();
        final album = libraryStore.createAlbum(
          title: '互动回滚测试册',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'inter_fail_1',
              assetPath: photoPath,
              timeLabel: '21:00',
              dateLabel: '2026.12.01',
              caption: '私密互动照',
              aspectHint: 'portrait',
              location: '苏州',
            ),
          ],
        );
        interactionStore.addHearts('inter_fail_1', count: 3);
        interactionStore.addWhisper(
          photoId: 'inter_fail_1',
          author: '小满',
          text: '绝不可残留在明文盘的悄悄话',
        );
        await libraryStore.flushChanges();
        await interactionStore.flush();

        await vaultStore.setupVault(primaryPin: '135790');

        // 仅注入 memories_state.json 写盘遇 disk_full（断点 B：公开快照已提交，移除公开互动写盘失败）
        storageBackend.throwPlatformExceptionOnWriteError = false;
        storageBackend.injectWriteErrorCode = (fileName, _) =>
            fileName == 'memories_state.json' ? 'disk_full' : null;

        await expectLater(
          vaultStore.movePhotosToVault(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            sourceAlbumId: album.albumId,
            photoIds: const <String>['inter_fail_1'],
          ),
          throwsA(isA<StateError>()),
        );

        // 1. 公开快照已提交（整册移除并记录 opId），绝不静默误报 completed
        expect(libraryStore.albumById(album.albumId), isNull);
        expect(vaultStore.lastTransferResult?.isInProgress, isTrue);
        final opId = vaultStore.lastTransferResult!.opId;
        expect(opId, isNotEmpty);
        expect(libraryStore.hasCommittedVaultTransferOp(opId), isTrue);

        // 2. 暗室索引尚未发布前，独享源明文绝不可提前删除
        expect(File(photoPath).existsSync(), isTrue);
        expect(storageBackend.deletedLocalPaths, isEmpty);

        // 3. 暗室加密态保留待重放迁移记录，公开日志保留未完结条目
        expect(vaultStore.pendingTransfers.length, 1);
        expect(vaultStore.pendingTransfers.single.opId, opId);
        expect(vaultBackend.transferJournals.length, 1);
        expect(vaultStore.items, isEmpty);

        // 4. 解除 disk_full 并连续重放两次（验证完全幂等收敛）
        storageBackend.injectWriteErrorCode = null;
        await vaultStore.resumePendingTransfersIfUnlocked(
          libraryStore: libraryStore,
          interactionStore: interactionStore,
        );
        await vaultStore.resumePendingTransfersIfUnlocked(
          libraryStore: libraryStore,
          interactionStore: interactionStore,
        );

        // 5. 断言公开互动彻底清除且落盘无明文悄悄话
        expect(interactionStore.extraHeartsFor('inter_fail_1'), 0);
        expect(interactionStore.userWhispersFor('inter_fail_1'), isEmpty);
        expect(
          (storageBackend.files['memories_state.json'] ?? '').contains(
            '绝不可残留在明文盘的悄悄话',
          ),
          isFalse,
        );

        // 6. 断言照片唯一存在于暗室、互动无损无重复、独享源明文彻底清理、日志与待迁移全部归零
        expect(libraryStore.allPhotoEntries(), isEmpty);
        expect(vaultStore.items.length, 1);
        expect(vaultStore.items.single.id, 'inter_fail_1');
        expect(vaultStore.items.single.extraHearts, 3);
        expect(vaultStore.items.single.whispers.length, 1);
        expect(
          vaultStore.items.single.whispers.single.text,
          '绝不可残留在明文盘的悄悄话',
        );
        expect(File(photoPath).existsSync(), isFalse);
        expect(vaultStore.pendingTransfers, isEmpty);
        expect(vaultBackend.transferJournals, isEmpty);
        expect(vaultStore.hasPendingTransfers, isFalse);
        expect(vaultStore.lastTransferResult?.isCompleted, isTrue);

        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );

    testWidgets(
      '[Reg-8] P1-1: GallerySettingsSheet 存储空间体检在 decoy 与锁定态 0 暴露暗室分舱且扣除差值防反推',
      (WidgetTester tester) async {
        const mb = 1024 * 1024;
        storageBackend.storageHealthAuditPayload = <String, Object?>{
          'photoCount': 12,
          'photoBytes': 60 * mb,
          'motionBytes': 20 * mb,
          'audioCount': 2,
          'audioBytes': 15 * mb,
          'thumbCacheBytes': 5 * mb,
          'vaultBytes': 500 * mb,
          'totalBytes': 600 * mb,
          'orphanCount': 0,
          'orphanBytes': 0,
          'reclaimedBytes': 0,
        };

        vaultBackend.initialized = true;
        vaultBackend.primaryPin = '135790';
        vaultBackend.decoyPin = '246810';

        final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
        final interactionStore = MemoryInteractionStore();
        final vaultStore = VaultStore();
        await libraryStore.load();
        await interactionStore.load();

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: libraryStore.galleryTheme,
          ambientTintEnabled: false,
        );

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        Future<String> openAuditAndReadTexts() async {
          await tester.pumpWidget(
            VaultScope(
              notifier: vaultStore,
              child: MaterialApp(
                home: Builder(
                  builder: (ctx) => Scaffold(
                    body: Center(
                      child: TextButton(
                        onPressed: () => showGallerySettingsSheet(
                          ctx,
                          libraryStore: libraryStore,
                          interactionStore: interactionStore,
                          theme: theme,
                          vaultStore: vaultStore,
                        ),
                        child: const Text('OPEN_SETTINGS_AUDIT'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('OPEN_SETTINGS_AUDIT'));
          await tester.pumpAndSettle();

          final auditTile = find.byKey(const Key('settings_storage_audit_tile'));
          await tester.scrollUntilVisible(auditTile, 200);
          await tester.pumpAndSettle();
          await tester.tap(auditTile);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('storage_audit_dialog')), findsOneWidget);

          final texts = _collectAllVisibleTexts(tester).join('\n');
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          return texts;
        }

        // 1. 锁定态：严禁暴露 500MB 暗室分舱，且总占用必须扣除 vaultBytes 显示 100.0 MB
        await vaultStore.refreshStatus();
        expect(vaultStore.isUnlocked, isFalse);
        final lockedAuditText = await openAuditAndReadTexts();
        expect(lockedAuditText.contains('隐私暗室加密分舱'), isFalse);
        expect(lockedAuditText.contains('500.0 MB'), isFalse);
        expect(lockedAuditText.contains('600.0 MB'), isFalse);
        expect(lockedAuditText.contains('100.0 MB'), isTrue);

        // 2. decoy 伪装解锁态：同样严禁暴露主暗室体积与差值
        await vaultStore.unlockWithPin('246810');
        expect(vaultStore.isDecoyMode, isTrue);
        final decoyAuditText = await openAuditAndReadTexts();
        expect(decoyAuditText.contains('隐私暗室加密分舱'), isFalse);
        expect(decoyAuditText.contains('500.0 MB'), isFalse);
        expect(decoyAuditText.contains('600.0 MB'), isFalse);
        expect(decoyAuditText.contains('100.0 MB'), isTrue);

        // 3. primary 主暗室解锁态：才允许展示精确分舱体积与 600.0 MB 总占用
        await vaultStore.unlockWithPin('135790');
        expect(vaultStore.isPrimaryMode, isTrue);
        final primaryAuditText = await openAuditAndReadTexts();
        expect(primaryAuditText.contains('隐私暗室加密分舱'), isTrue);
        expect(primaryAuditText.contains('500.0 MB'), isTrue);
        expect(primaryAuditText.contains('600.0 MB'), isTrue);

        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );

    test(
      '[Reg-9] P0-1/P0-2/P0-3/P1-2/P1-3/P1-5/P2-2: Android 原生关键安全防线静态回归锁',
      () {
        final kotlinRoot =
            '${Directory.current.path}/android/app/src/main/kotlin/com/withyou/couple_photo_prototype';
        final mainActivityKt = File('$kotlinRoot/MainActivity.kt').readAsStringSync();
        final vaultKt = <String>[
          '$kotlinRoot/VaultSecurityController.kt',
          '$kotlinRoot/VaultCryptoEngine.kt',
          '$kotlinRoot/VaultCryptoPrimitives.kt',
          '$kotlinRoot/VaultTransferJournalEngine.kt',
        ]
            .map(File.new)
            .where((f) => f.existsSync())
            .map((f) => f.readAsStringSync())
            .join('\n');
        final postcardKt = File('$kotlinRoot/PostcardExportController.kt').readAsStringSync();
        final backupKt = <String>[
          '$kotlinRoot/BackupArchiveController.kt',
          '$kotlinRoot/BackupArchiveEngine.kt',
          '$kotlinRoot/BackupArchivePolicy.kt',
          '$kotlinRoot/Wye1CryptoStream.kt',
        ]
            .map(File.new)
            .where((f) => f.existsSync())
            .map((f) => f.readAsStringSync())
            .join('\n');
        final mediaImportKt = File('$kotlinRoot/MediaImportController.kt').readAsStringSync();

        // P0-1: 移入暗室 & 删图均同步清理 thumb_cache 明文缩略图
        expect(vaultKt.contains('evictThumbnailsForSha256(appContext.cacheDir, sha)'), isTrue);
        expect(mediaImportKt.contains('evictThumbnailForFile(activity, file)'), isTrue);

        // P0-2: storage uses a strict allowlist and rejects vault and transaction files.
        expect(
          mainActivityKt.contains(
            'Regex("^(?:library_state|memories_state|rituals_state|widget_snapshot|motion_playback_preferences|import_triage_state|import_report_history)\\\\.json\$")',
          ),
          isTrue,
        );

        // P0-3: encryptFileIntoVault 严格限定 user_photos / user_audio 单层合法文件
        expect(vaultKt.contains('isAllowedEncryptSourceFile(file, filesDir)'), isTrue);

        // P1-2: verifyHeaderIntegrity 默认 allowCrossDeviceMigration = false 拒签篡改 macKeyId
        expect(
          vaultKt.contains('allowCrossDeviceMigration: Boolean = false'),
          isTrue,
        );
        expect(
          mainActivityKt.contains('vaultController.onVaultReplacedByBackupRestore()'),
          isTrue,
        );

        // P1-3: 防重复初始化覆写 + 生物识别前置校验 MAC 与冷却
        expect(vaultKt.contains('ERR_VAULT_ALREADY_INITIALIZED'), isTrue);
        expect(vaultKt.contains('checkBiometricUnlockPreconditions('), isTrue);

        // P1-5: PostcardExportController 收紧 3 个 cache 子目录白名单 + 显式拦截 backup_staging/thumb_cache
        expect(postcardKt.contains('"/backup_staging/"'), isTrue);
        expect(postcardKt.contains('"/thumb_cache/"'), isTrue);
        expect(postcardKt.contains('"shared_postcards"'), isTrue);
        expect(postcardKt.contains('"shared_exports"'), isTrue);
        expect(postcardKt.contains('"camera_cache"'), isTrue);
        // commitRestore finally 清理 *.decrypted.withyou + onStop 切后台异步清暂存
        expect(backupKt.contains('try { decrypted.delete() }'), isTrue);
        expect(
          mainActivityKt.contains('BackupArchiveController.purgeDecryptedStagingFiles('),
          isTrue,
        );

        // P2-2: WYVM 40B AAD 覆盖 version/chunkSize + fallback HMAC keyBytes / probe 归零 + playVaultAudio 挂起收口
        expect(vaultKt.contains('buf.putInt(version)'), isTrue);
        expect(vaultKt.contains('buf.putInt(chunkSize)'), isTrue);
        expect(vaultKt.contains('Arrays.fill(keyBytes, 0.toByte())'), isTrue);
        expect(vaultKt.contains('Arrays.fill(probe, 0.toByte())'), isTrue);
        expect(vaultKt.contains('var pendingPlayResult: MethodChannel.Result?'), isTrue);
        // The shared WYE1 stream clears both chunk buffers and bounds the nonce counter.
        expect(backupKt.contains('buffer.fill(0)'), isTrue);
        expect(backupKt.contains('encrypted.fill(0)'), isTrue);
        expect(backupKt.contains('flag == 0 && chunkIndex == Int.MAX_VALUE'), isTrue);
      },
    );
  });

  // ===========================================================================
  // 7. 阶段 2（项 4）暗室可恢复迁移安全红队复审与缺陷取证
  // ===========================================================================
  group('7. 阶段 2 暗室可恢复迁移安全红队复审', () {
    test(
      '[Stage2-Sec-1] vault_transfer_journal.json 严格零明文悄悄话/原相册名/短句/地点泄露 & 诊断黑名单全拦截',
      () async {
        vaultBackend.enableStage2TransferChannel = true;
        final photoPath = await writeTempTestPhoto(
          tempDir,
          fileName: 's2_zero_leak.photo',
        );
        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        final interactionStore = MemoryInteractionStore(
          useDetailedStorage: true,
        );
        final vaultStore = VaultStore();

        await libraryStore.load();
        await interactionStore.load();
        const secretAlbumTitle = 'S2_绝密相册名称_999';
        const secretCaption = 'S2_绝密短句_888';
        const secretLocation = 'S2_绝密坐标_777';
        const secretWhisper = 'S2_绝密悄悄话_666';

        final album = libraryStore.createAlbum(
          title: secretAlbumTitle,
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 's2_p1',
              assetPath: photoPath,
              timeLabel: '22:00',
              dateLabel: '2026.12.04',
              caption: secretCaption,
              aspectHint: 'portrait',
              location: secretLocation,
            ),
          ],
        );
        interactionStore.addWhisper(
          photoId: 's2_p1',
          author: '小满',
          text: secretWhisper,
        );
        await libraryStore.flushChanges();
        await interactionStore.flush();
        await vaultStore.setupVault(primaryPin: '135790', decoyPin: '246810');

        // 故意在断点 B 中断使公开日志停留在磁盘，逐字段审计日志明文内容
        storageBackend.throwPlatformExceptionOnWriteError = false;
        storageBackend.injectWriteErrorCode = (fileName, _) =>
            fileName == 'memories_state.json' ? 'disk_full' : null;
        await expectLater(
          vaultStore.movePhotosToVault(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            sourceAlbumId: album.albumId,
            photoIds: const <String>['s2_p1'],
          ),
          throwsA(isA<StateError>()),
        );

        expect(vaultBackend.transferJournals, hasLength(1));
        final journalDump = vaultBackend.transferJournals.toString();
        for (final secret in const <String>[
          secretAlbumTitle,
          secretCaption,
          secretLocation,
          secretWhisper,
          '小满',
          '135790',
          '246810',
        ]) {
          expect(
            journalDump.contains(secret),
            isFalse,
            reason: '公开迁移日志严禁泄露敏感信息 "$secret"',
          );
        }

        // 核验 DiagnosticLogService 黑名单拦截 vault_transfer_journal / vault_staging 及其变体
        for (final dirty in const <String>[
          'vault_transfer_journal',
          'vault-transfer-journal',
          'vault.transfer.journal',
          'vault_staging',
          'vault-staging',
          'VAULT_STAGING_OP1',
        ]) {
          expect(
            DiagnosticLogService.sanitizeToken(dirty, fallback: 'blocked'),
            'blocked',
            reason: 'DiagnosticLogService 必须拦截 "$dirty"',
          );
        }

        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );

    test(
      '[Stage2-Sec-2] MainActivity.validateStorageFileName 与 PostcardExportController 文件白名单彻底拦截 vault_transfer_journal.json 与 vault_staging/',
      () {
        final kotlinRoot =
            '${Directory.current.path}/android/app/src/main/kotlin/com/withyou/couple_photo_prototype';
        final mainActivityKt = File('$kotlinRoot/MainActivity.kt').readAsStringSync();
        final postcardKt = File('$kotlinRoot/PostcardExportController.kt').readAsStringSync();
        final vaultKt = <String>[
          '$kotlinRoot/VaultSecurityController.kt',
          '$kotlinRoot/VaultCryptoEngine.kt',
          '$kotlinRoot/VaultCryptoPrimitives.kt',
          '$kotlinRoot/VaultTransferJournalEngine.kt',
        ]
            .map(File.new)
            .where((f) => f.existsSync())
            .map((f) => f.readAsStringSync())
            .join('\n');

        // MainActivity.storage 通道仅放行 6 个合法 JSON，严格拦截 vault_transfer_journal.json 与路径穿越
        final storageWhitelist = RegExp(
          r'^(?:library_state|memories_state|rituals_state|widget_snapshot|motion_playback_preferences|import_triage_state|import_report_history)\.json$',
        );
        expect(
          mainActivityKt.contains(
            'Regex("^(?:library_state|memories_state|rituals_state|widget_snapshot|motion_playback_preferences|import_triage_state|import_report_history)\\\\.json\$")',
          ),
          isTrue,
        );
        expect(storageWhitelist.hasMatch('vault_transfer_journal.json'), isFalse);
        expect(storageWhitelist.hasMatch('vault_staging/op1/a.wyvm'), isFalse);
        expect(storageWhitelist.hasMatch('motion_playback_preferences.json'), isTrue);
        expect(storageWhitelist.hasMatch('import_triage_state.json'), isTrue);

        // PostcardExportController 仅放行 3 个 cache 子目录 + user_photos 单层 .photo/.motion.mp4
        expect(postcardKt.contains('File(activity.filesDir, "user_photos").canonicalFile'), isTrue);
        expect(postcardKt.contains('target.parentFile == photosDirCanonical'), isTrue);

        // VaultTransferJournalEngine opId 严格白名单与 canonical 路径防穿越
        expect(vaultKt.contains('Regex("""^[a-zA-Z0-9_-]{1,64}\$""")'), isTrue);
        expect(vaultKt.contains('candidate.parentFile != rootCanon || candidate.name != safeOpId'), isTrue);
        expect(vaultKt.contains('candidate.parentFile != opDir || !VaultCryptoEngine.isSafeVaultFileName(candidate.name)'), isTrue);

        // #221 阶段 2 P1 原生权限边界加固回归锁：
        // begin/update/publish/commit 均强制已解锁 + 模式归属 + 路径/前缀校验；解锁态禁跨模式清理/完结
        expect(vaultKt.contains('requireUnlockedModeMatch(mode, requestedMode)'), isTrue);
        expect(vaultKt.contains('validateJournalStagingPaths(filesDir, safeOpId, it)'), isTrue);
        expect(vaultKt.contains('validateJournalCleanupPaths(filesDir, it)'), isTrue);
        expect(vaultKt.contains('requireMatchingJournal(filesDir, safeOpId, mode, DIRECTION_TO_VAULT)'), isTrue);
        expect(vaultKt.contains('requireMatchingJournal(filesDir, safeOpId, activeMode, DIRECTION_FROM_VAULT)'), isTrue);
        expect(vaultKt.contains('assertCanCleanupOrCompleteJournal(filesDir, safeOpId, activeMode)'), isTrue);
        expect(vaultKt.contains('!stagedFile.name.startsWith(STAGED_RESTORE_FILE_PREFIX)'), isTrue);
      },
    );

    test(
      '[Stage2-Reg-1] P0-S2-1 永久正断言: 断点 B 中断后冷启动锁定态与 decoy 跨模式移入均绝不提前删 primary 独享源明文，主暗室解锁重放后才清理',
      () async {
        vaultBackend.enableStage2TransferChannel = true;
        final photoPath = await writeTempTestPhoto(
          tempDir,
          fileName: 's2_reg1_primary_hold.photo',
        );
        final decoyPhotoPath = await writeTempTestPhoto(
          tempDir,
          fileName: 's2_reg1_decoy_ok.photo',
        );
        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        final interactionStore = MemoryInteractionStore(
          useDetailedStorage: true,
        );
        final vaultStore = VaultStore();

        await libraryStore.load();
        await interactionStore.load();
        final primaryAlbum = libraryStore.createAlbum(
          title: '断点B冷启防护册',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'reg1_p1',
              assetPath: photoPath,
              timeLabel: '23:00',
              dateLabel: '2026.12.04',
              caption: '断点B独享图',
              aspectHint: 'portrait',
              location: '南京',
            ),
          ],
        );
        final decoyAlbum = libraryStore.createAlbum(
          title: '访客移入册',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'reg1_d1',
              assetPath: decoyPhotoPath,
              timeLabel: '23:05',
              dateLabel: '2026.12.04',
              caption: '访客独享图',
              aspectHint: 'portrait',
              location: '厦门',
            ),
          ],
        );
        interactionStore.addHearts('reg1_p1', count: 2);
        await libraryStore.flushChanges();
        await interactionStore.flush();
        await vaultStore.setupVault(primaryPin: '135790', decoyPin: '246810');

        // 断点 B：Step 3 公开快照已提交，Step 4 移除互动写盘遇 disk_full 中断（暗室索引尚未发布！）
        storageBackend.throwPlatformExceptionOnWriteError = false;
        storageBackend.injectWriteErrorCode = (fileName, _) =>
            fileName == 'memories_state.json' ? 'disk_full' : null;
        await expectLater(
          vaultStore.movePhotosToVault(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            sourceAlbumId: primaryAlbum.albumId,
            photoIds: const <String>['reg1_p1'],
          ),
          throwsA(isA<StateError>()),
        );
        expect(File(photoPath).existsSync(), isTrue);
        expect(vaultStore.items, isEmpty);

        // 1. 模拟 App 被杀后冷启动（暗室锁定态）：AlbumLibraryStore.load() 绝不可提前删除受 hold 的 primary 源明文
        await vaultStore.onAppBackgrounded();
        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();

        storageBackend.injectWriteErrorCode = null;
        final restartedLibrary = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        final restartedInteractions = MemoryInteractionStore(
          useDetailedStorage: true,
        );
        final restartedVault = VaultStore();
        restartedVault.attachStores(
          libraryStore: restartedLibrary,
          interactionStore: restartedInteractions,
        );

        await restartedLibrary.load();
        await restartedInteractions.load();
        await restartedVault.reconcilePendingTransfersOnStartup(
          libraryStore: restartedLibrary,
          interactionStore: restartedInteractions,
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));

        expect(restartedVault.isUnlocked, isFalse);
        expect(
          File(photoPath).existsSync(),
          isTrue,
          reason: '暗室索引未发布前，冷启动锁定态严禁提前销毁独享源明文',
        );
        expect(storageBackend.deletedLocalPaths, isEmpty);

        // 2. 跨模式攻击：用 decoy 密码解锁并移入 decoyPhotoPath，冲刷删除队列时绝不可误删 primary 受 hold 的源明文
        await restartedVault.unlockWithPin('246810');
        expect(restartedVault.isDecoyMode, isTrue);
        final decoyRes = await restartedVault.movePhotosToVaultDetailed(
          libraryStore: restartedLibrary,
          interactionStore: restartedInteractions,
          sourceAlbumId: decoyAlbum.albumId,
          photoIds: const <String>['reg1_d1'],
        );
        expect(decoyRes.isCompleted, isTrue);
        expect(File(decoyPhotoPath).existsSync(), isFalse);
        expect(
          File(photoPath).existsSync(),
          isTrue,
          reason: 'decoy 模式移入并冲刷删除队列时，绝不可误删 primary 尚未发布索引的独享源明文',
        );

        // 3. 切回主密码解锁自动重放：此时 primary 正式发布索引、解除 hold 并清理 photoPath
        await restartedVault.lock();
        await restartedVault.unlockWithPin('135790');
        expect(restartedVault.isPrimaryMode, isTrue);
        expect(restartedVault.items.length, 1);
        expect(restartedVault.items.single.id, 'reg1_p1');
        expect(restartedVault.pendingTransfers, isEmpty);
        expect(vaultBackend.transferJournals, isEmpty);
        expect(File(photoPath).existsSync(), isFalse);

        restartedVault.dispose();
        restartedLibrary.dispose();
        restartedInteractions.dispose();
      },
    );

    test(
      '[Stage2-Reg-2] P1-S2-1 永久正断言: primary 暗室存在未完成迁移时，decoy 伪装态与锁定态 0 跨模式泄露 hasPendingTransfers 与 pendingJournalEntries',
      () async {
        vaultBackend.enableStage2TransferChannel = true;
        final photoPath = await writeTempTestPhoto(
          tempDir,
          fileName: 's2_reg2_cross_mode.photo',
        );
        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        final interactionStore = MemoryInteractionStore(
          useDetailedStorage: true,
        );
        final vaultStore = VaultStore();
        vaultStore.attachStores(
          libraryStore: libraryStore,
          interactionStore: interactionStore,
        );

        await libraryStore.load();
        await interactionStore.load();
        final album = libraryStore.createAlbum(
          title: '主暗室未完结册',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'reg2_prim_1',
              assetPath: photoPath,
              timeLabel: '23:10',
              dateLabel: '2026.12.04',
              caption: '主暗室图',
              aspectHint: 'portrait',
              location: '成都',
            ),
          ],
        );
        interactionStore.addHearts('reg2_prim_1', count: 1);
        await libraryStore.flushChanges();
        await interactionStore.flush();
        await vaultStore.setupVault(primaryPin: '135790', decoyPin: '246810');

        // primary 暗室在断点 B 中断，留下 mode=primary 的未完成迁移日志
        storageBackend.throwPlatformExceptionOnWriteError = false;
        storageBackend.injectWriteErrorCode = (fileName, _) =>
            fileName == 'memories_state.json' ? 'disk_full' : null;
        await expectLater(
          vaultStore.movePhotosToVault(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            sourceAlbumId: album.albumId,
            photoIds: const <String>['reg2_prim_1'],
          ),
          throwsA(isA<StateError>()),
        );
        expect(vaultStore.hasPendingTransfers, isTrue);
        expect(vaultStore.pendingJournalEntries, hasLength(1));

        // 1. 切后台锁屏后：pendingJournalEntries 必须为空，严禁向锁定态暴露分舱条目详情
        await vaultStore.onAppBackgrounded();
        expect(vaultStore.isUnlocked, isFalse);
        expect(vaultStore.pendingJournalEntries, isEmpty);

        // 2. 用 decoy 访客伪装密码解锁：hasPendingTransfers 必须为 false 且 pendingJournalEntries 必须为空
        storageBackend.injectWriteErrorCode = null;
        await vaultStore.unlockWithPin('246810');
        expect(vaultStore.isDecoyMode, isTrue);
        expect(
          vaultStore.hasPendingTransfers,
          isFalse,
          reason: 'decoy 伪装暗室严禁暴露 primary 暗室的挂起迁移状态',
        );
        expect(
          vaultStore.pendingJournalEntries,
          isEmpty,
          reason: 'decoy 伪装暗室严禁暴露任何 primary 模式的迁移日志条目',
        );
        expect(
          File(photoPath).existsSync(),
          isTrue,
          reason: 'decoy 解锁期间不得触发清理 primary 尚未发布的源明文',
        );

        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
      },
    );
  });
}
