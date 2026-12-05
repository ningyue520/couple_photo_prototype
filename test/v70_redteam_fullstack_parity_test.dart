import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/trash_item_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/photo_compare_page.dart';
import 'package:couple_photo_prototype/pages/quick_triage_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:couple_photo_prototype/services/diagnostic_log_service.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/motion_player_service.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);
const MethodChannel _backupChannel = MethodChannel(
  'couple_photo_prototype/backup',
);
const EventChannel _backupProgressChannel = EventChannel(
  'couple_photo_prototype/backup_progress',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const EventChannel _mediaProgressChannel = EventChannel(
  'couple_photo_prototype/media_progress',
);
const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _motionPlayerChannel = MethodChannel(
  'couple_photo_prototype/motion_player',
);
const EventChannel _motionPlayerEventsChannel = EventChannel(
  'couple_photo_prototype/motion_player_events',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const EventChannel _soundEventsChannel = EventChannel(
  'couple_photo_prototype/sound_events',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const EventChannel _tiltChannel = EventChannel('couple_photo_prototype/tilt');

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

const ExtractedPhotoPalette _kFastPalette = ExtractedPhotoPalette(
  primaryHex: '#2C3A4A',
  secondaryHex: '#3B2F3D',
  highlightHex: '#C7D3E3',
  isLight: false,
);

Future<ExtractedPhotoPalette> _instantPalette(String _) async => _kFastPalette;

/// 合法 1x1 RGB PNG 文件字节（避免 testWidgets FakeAsync 下 ui.Image.toByteData 挂起）。
final Uint8List _kValid1x1PngBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
  0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
  0x54, 0x08, 0xD7, 0x63, 0x60, 0x68, 0x78, 0x00,
  0x00, 0x00, 0x26, 0x00, 0x09, 0xEA, 0x05, 0x98,
  0x0B, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
  0x44, 0xAE, 0x42, 0x60, 0x82,
]);

String _writeSolidPngSync(
  Directory dir, {
  required String fileName,
}) {
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  file.writeAsBytesSync(_kValid1x1PngBytes, flush: true);
  return file.path;
}

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 500]) async {
  await tester.pump();
  const step = Duration(milliseconds: 50);
  final count = (totalMs / 50).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

PhotoItem _makePhoto({
  required String id,
  required String assetPath,
  String caption = '晚风里的合影',
  String dateLabel = '2026.05.20',
  String timeLabel = '18:30',
  String aspectHint = 'portrait',
  int? takenAtMs,
  int createdAtMs = 1765000000000,
  PhotoMediaType mediaType = PhotoMediaType.still,
  String? motionVideoPath,
  int? motionDurationMs,
  bool? hasMotionAudio,
  int? motionWidth,
  int? motionHeight,
  int? motionRotation,
  String? sha256,
  String? dHash,
  int? fileSizeBytes,
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: timeLabel,
    dateLabel: dateLabel,
    caption: caption,
    aspectHint: aspectHint,
    location: '海风栈道',
    weatherTag: '晴朗',
    primaryAuraHex: '#232F40',
    secondaryAuraHex: '#282336',
    highlightAuraHex: '#B9CCE3',
    isLightTone: false,
    exifTag: '1200×1600 · Digital',
    initialHearts: 1,
    createdAtMs: createdAtMs,
    takenAtMs: takenAtMs ?? createdAtMs,
    takenTimeSource: 'exif',
    mediaType: mediaType.storageValue,
    motionVideoPath: motionVideoPath,
    motionDurationMs: motionDurationMs,
    hasMotionAudio: hasMotionAudio,
    motionWidth: motionWidth,
    motionHeight: motionHeight,
    motionRotation: motionRotation,
    sha256: sha256,
    dHash: dHash,
    fileSizeBytes: fileSizeBytes ?? 512 * 1024,
  );
}

AlbumModel _makeAlbum({
  required String albumId,
  required String title,
  required List<PhotoItem> photos,
  String category = '旅行',
  String? bgmPath,
  String? bgmTitle,
}) {
  return AlbumModel(
    albumId: albumId,
    title: title,
    date: '2026.05.20',
    subtitle: '红队验收相册',
    coupleLabel: '我 & 你',
    coverPhotoId: photos.isNotEmpty ? photos.first.id : '',
    closingLine: '那天一共 ${photos.length} 张，下一次去哪呢',
    photos: photos,
    category: category,
    createdAtMs: 1765000000000,
    bgmPath: bgmPath,
    bgmTitle: bgmTitle,
  );
}

String _encodeLibrarySnapshot({
  required List<AlbumModel> albums,
  List<TrashItemModel> trashItems = const <TrashItemModel>[],
  List<String> categories = const <String>['旅行', '日常', '纪念日', '美食'],
}) {
  return jsonEncode(<String, dynamic>{
    'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
    'categories': categories,
    'coupleLabel': '我 & 你',
    'anniversaryDate': '2024.05.20',
    'coupleSignature': '把并肩看过的光影，都收进私人画册',
    'themeAtmosphere': 'warmFilm',
    'galleryTheme': 'warmPaper',
    'hasSeenIntro': true,
    'motionSoundEnabled': false,
    'spaceSaverEnabled': false,
    'pendingFileDeletions': const <String>[],
    'pendingInteractionCleanups': const <Map<String, dynamic>>[],
    'albums': albums.map((a) => a.toJson()).toList(growable: false),
    'trashItems': trashItems.map((t) => t.toJson()).toList(growable: false),
  });
}

String _resolveStorageFileName(Object? rawArgs) {
  if (rawArgs is Map<Object?, Object?>) {
    final fileName = rawArgs['fileName'];
    if (fileName is String && fileName.isNotEmpty) {
      return fileName;
    }
  }
  return 'memories_state.json';
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  setUp(() {
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
    PhotoPaletteExtractor.clearCache();
    SoundService.instance.isMuted.value = false;
    SoundService.instance.acknowledgeAudioFocusLost();
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _soundEventsChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _backupProgressChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _mediaProgressChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _motionPlayerEventsChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  tearDown(() {
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
    PhotoPaletteExtractor.clearCache();
    messenger.setMockMethodCallHandler(_vaultChannel, null);
    messenger.setMockMethodCallHandler(_backupChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_wakelockChannel, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
    messenger.setMockStreamHandler(_soundEventsChannel, null);
    messenger.setMockStreamHandler(_backupProgressChannel, null);
    messenger.setMockStreamHandler(_mediaProgressChannel, null);
    messenger.setMockStreamHandler(_motionPlayerEventsChannel, null);
  });

  group('1. 跨端 MethodChannel 逐字协议矩阵与类型安全红队审计', () {
    test('1.1 couple_photo_prototype/vault 全方法契约、Map<Object?, Object?> 及错误码核验', () async {
      final recordedCalls = <MethodCall>[];
      final fakePngBytes = Uint8List.fromList(<int>[137, 80, 78, 71, 13, 10]);

      messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
        recordedCalls.add(call);
        switch (call.method) {
          case 'getVaultStatus':
            return <Object?, Object?>{
              'initialized': true,
              'unlocked': false,
              'mode': 'none',
              'biometricAvailable': true,
              'biometricEnabled': false,
              'screenSecureEnabled': true,
              'lockoutRemainingMs': 0.0,
              'failedAttempts': 2.0,
            };
          case 'setupVault':
            return <Object?, Object?>{
              'initialized': true,
              'unlocked': true,
              'mode': 'primary',
              'biometricAvailable': true,
              'biometricEnabled': call.arguments['enableBiometric'] == true,
              'screenSecureEnabled': false,
              'lockoutRemainingMs': 0,
              'failedAttempts': 0,
            };
          case 'unlockWithPin':
            final pin = (call.arguments as Map)['pin'];
            if (pin == '0000') {
              throw PlatformException(
                code: 'wrong_pin',
                message: 'Incorrect PIN',
                details: <Object?, Object?>{
                  'failedAttempts': 3.0,
                  'remainingAttempts': 2.0,
                },
              );
            }
            if (pin == '9999') {
              throw PlatformException(
                code: 'vault_locked_cooldown',
                message: 'Too many failed attempts',
                details: <Object?, Object?>{
                  'failedAttempts': 5,
                  'lockoutRemainingMs': 30000.0,
                },
              );
            }
            return <Object?, Object?>{
              'initialized': true,
              'unlocked': true,
              'mode': pin == '222222' ? 'decoy' : 'primary',
              'biometricAvailable': true,
              'biometricEnabled': true,
              'screenSecureEnabled': true,
              'lockoutRemainingMs': 0,
              'failedAttempts': 0,
            };
          case 'unlockWithBiometric':
            throw PlatformException(
              code: 'biometric_invalidated',
              message: 'Key invalidated',
            );
          case 'changePins':
          case 'setBiometricEnabled':
          case 'setScreenSecure':
          case 'lockVault':
            return <Object?, Object?>{
              'initialized': true,
              'unlocked': call.method != 'lockVault',
              'mode': call.method == 'lockVault' ? 'none' : 'primary',
              'biometricAvailable': true,
              'biometricEnabled': true,
              'screenSecureEnabled': true,
              'lockoutRemainingMs': 0,
              'failedAttempts': 0,
            };
          case 'readVaultState':
            return '{"version":1,"items":[]}';
          case 'writeVaultState':
            return true;
          case 'encryptFileIntoVault':
            return <Object?, Object?>{
              'vaultFileName': 'v_media_01.wyvm',
              'fileSizeBytes': 123456.0,
            };
          case 'decryptFileFromVault':
            return <Object?, Object?>{
              'restoredPath': '/private/user_photos/restored_01.photo',
              'fileSizeBytes': 123456.0,
            };
          case 'readVaultImageBytes':
            return fakePngBytes;
          case 'deleteVaultMedia':
            return true;
          case 'openVaultVideo':
            return <Object?, Object?>{
              'textureId': 42.0,
              'width': 1080.0,
              'height': 1920.0,
              'durationMs': 2400.0,
            };
          case 'playVaultVideo':
          case 'pauseVaultVideo':
          case 'setVaultVideoMuted':
          case 'disposeVaultVideo':
          case 'playVaultAudio':
          case 'stopVaultAudio':
            return true;
          default:
            return null;
        }
      });

      final service = VaultService(channel: _vaultChannel);
      final initial = await service.getVaultStatus();
      expect(initial.initialized, isTrue);
      expect(initial.failedAttempts, 2);

      final setupStatus = await service.setupVault(
        primaryPin: '123456',
        decoyPin: '222222',
        enableBiometric: true,
      );
      expect(setupStatus.isPrimaryMode, isTrue);
      expect(setupStatus.biometricEnabled, isTrue);

      await expectLater(
        service.unlockWithPin('0000'),
        throwsA(
          isA<VaultException>()
              .having((e) => e.isWrongPin, 'isWrongPin', isTrue)
              .having((e) => e.failedAttempts, 'failedAttempts', 3)
              .having((e) => e.remainingAttempts, 'remainingAttempts', 2),
        ),
      );

      await expectLater(
        service.unlockWithPin('9999'),
        throwsA(
          isA<VaultException>()
              .having((e) => e.isCooldown, 'isCooldown', isTrue)
              .having((e) => e.lockoutRemainingMs, 'lockoutRemainingMs', 30000),
        ),
      );

      final decoy = await service.unlockWithPin('222222');
      expect(decoy.isDecoyMode, isTrue);

      await expectLater(
        service.unlockWithBiometric(title: '验证', subtitle: '解锁暗室'),
        throwsA(
          isA<VaultException>().having(
            (e) => e.code,
            'code',
            'biometric_invalidated',
          ),
        ),
      );

      expect(await service.readVaultState(), '{"version":1,"items":[]}');
      expect(await service.writeVaultState('{"version":1,"items":[]}'), isTrue);

      final enc = await service.encryptFileIntoVault(
        sourcePath: '/private/user_photos/a.photo',
        deleteSource: false,
      );
      expect(enc.vaultFileName, 'v_media_01.wyvm');
      expect(enc.fileSizeBytes, 123456);

      final dec = await service.decryptFileFromVault(
        vaultFileName: 'v_media_01.wyvm',
        targetDir: 'user_photos',
        targetExtension: 'photo',
        deleteVaultFile: false,
      );
      expect(dec.restoredPath, '/private/user_photos/restored_01.photo');

      expect(
        await service.readVaultImageBytes(
          vaultFileName: 'v_media_01.wyvm',
          maxDimension: 1200,
          allowAnimated: true,
        ),
        fakePngBytes,
      );

      final video = await service.openVaultVideo(
        vaultFileName: 'v_motion_01.wyvm',
        muted: false,
        looping: true,
      );
      expect(video, isNotNull);
      expect(video!.textureId, 42);
      expect(video.width, 1080);
      expect(video.height, 1920);
      expect(video.durationMs, 2400);

      expect(await service.playVaultVideo(42), isTrue);
      expect(await service.pauseVaultVideo(42), isTrue);
      expect(await service.setVaultVideoMuted(true, textureId: 42), isTrue);
      expect(await service.disposeVaultVideo(42), isTrue);
      expect(
        await service.playVaultAudio(
          vaultFileName: 'v_bgm_01.wyvm',
          looping: true,
        ),
        isTrue,
      );
      expect(await service.stopVaultAudio(), isTrue);
      expect(await service.deleteVaultMedia('v_media_01.wyvm'), isTrue);
      await service.changePins(
        currentPrimaryPin: '123456',
        newPrimaryPin: '654321',
        newDecoyPin: '888888',
      );
      await service.setBiometricEnabled(false);
      await service.setScreenSecure(true);
      final locked = await service.lockVault();
      expect(locked.unlocked, isFalse);

      // 逐字核对关键请求参数 key
      final setupCall = recordedCalls.firstWhere(
        (c) => c.method == 'setupVault',
      );
      expect(
        (setupCall.arguments as Map).keys.toSet(),
        containsAll(<String>['primaryPin', 'decoyPin', 'enableBiometric']),
      );
      final changePinsCall = recordedCalls.firstWhere(
        (c) => c.method == 'changePins',
      );
      expect(
        (changePinsCall.arguments as Map).keys.toSet(),
        containsAll(<String>[
          'currentPrimaryPin',
          'newPrimaryPin',
          'newDecoyPin',
        ]),
      );

      // 防回归正断言：DiagnosticLogService 全部 7 项暗室原生错误码均具备清晰中文文案，绝不落回兜底文案
      const fallbackText = '操作未能完成，请稍后重试';
      for (final code in const <String>[
        'corrupt_vault',
        'file_not_found',
        'invalid_pin',
        'same_pin_not_allowed',
        'vault_not_initialized',
        'vault_already_initialized',
        'invalid_argument',
      ]) {
        final described = DiagnosticLogService.describeStructuredError(code);
        expect(described, isNot(fallbackText), reason: 'errorCode=$code 缺失映射');
        expect(described.trim(), isNotEmpty);
      }
    });

    test('1.2 couple_photo_prototype/backup 逐字协议核验与 URI/sessionId 严格分流防回归', () async {
      final recordedCalls = <MethodCall>[];
      const validUuid = '123e4567-e89b-12d3-a456-426614174000';
      const fakeUri = 'content://com.android.externalstorage/backup.withyou';

      // 忠实复刻 BackupArchiveController.kt:3119-3131 resolveSessionIdArg 修复后的逻辑：
      // sessionId 优先按 UUID 解析，非 UUID 时按 uriToSessionMap 查表，再回查 uri 参数。
      String? nativeResolveSessionId(Map<Object?, Object?> args) {
        final direct = (args['sessionId'] as String?)?.trim();
        if (direct != null && direct.isNotEmpty) {
          if (_uuidPattern.hasMatch(direct)) return direct;
          if (direct == fakeUri) return validUuid;
        }
        final uri = (args['uri'] as String?)?.trim();
        if (uri != null && uri.isNotEmpty) {
          if (_uuidPattern.hasMatch(uri)) return uri;
          if (uri == fakeUri) return validUuid;
        }
        return direct ?? uri;
      }

      messenger.setMockMethodCallHandler(_backupChannel, (call) async {
        recordedCalls.add(call);
        final args =
            (call.arguments as Map<Object?, Object?>?) ??
            const <Object?, Object?>{};
        switch (call.method) {
          case 'exportBackup':
            return <Object?, Object?>{
              'status': 'success',
              'albumCount': 2.0,
              'photoCount': 6.0,
              'motionPhotoCount': 1.0,
              'whisperCount': 3.0,
              'customAudioCount': 1.0,
              'isEncrypted': args['passphrase'] != null,
              'hasVault': args['includeVault'] == true,
              'vaultItemCount': args['includeVault'] == true ? 4.0 : 0.0,
              'trashCount': 1.0,
            };
          case 'inspectBackup':
            return <Object?, Object?>{
              'status': 'ready',
              'sessionId': validUuid,
              'uri': fakeUri,
              'isEncrypted': true,
              'requiresPassphrase': true,
              'schemaVersion': 3.0,
              'localHasVault': true,
            };
          case 'unlockInspectBackup':
            final sid = nativeResolveSessionId(args);
            if (sid == null || !_uuidPattern.hasMatch(sid)) {
              return <Object?, Object?>{
                'status': 'failure',
                'errorCode': 'invalid_session',
              };
            }
            return <Object?, Object?>{
              'status': 'ready',
              'sessionId': sid,
              'uri': fakeUri,
              'isEncrypted': true,
              'requiresPassphrase': false,
              'albumCount': 2,
              'photoCount': 6,
              'motionPhotoCount': 1,
              'whisperCount': 3,
              'customAudioCount': 1,
              'customAudioBytes': 102400.0,
              'exportedAtMs': 1765000000000.0,
              'estimatedBytes': 2097152.0,
              'hasVault': true,
              'vaultItemCount': 4,
              'trashCount': 1,
              'schemaVersion': 3,
              'localHasVault': true,
            };
          case 'commitRestore':
            final sid = nativeResolveSessionId(args);
            if (sid == null || !_uuidPattern.hasMatch(sid)) {
              return <Object?, Object?>{
                'status': 'failure',
                'errorCode': 'invalid_session',
              };
            }
            return <Object?, Object?>{'status': 'success'};
          case 'cancelRestore':
            return true;
          default:
            return null;
        }
      });

      final service = BackupArchiveService(
        channel: _backupChannel,
        progressChannel: _backupProgressChannel,
      );

      // 验证首尾空格口令导出零裁剪
      final exportRes = await service.exportBackup(
        passphrase: ' pass 123 ',
        includeVault: true,
      );
      expect(exportRes.status, BackupOpStatus.success);
      expect(exportRes.isEncrypted, isTrue);
      expect(exportRes.hasVault, isTrue);
      expect(exportRes.vaultItemCount, 4);
      final exportArgs =
          recordedCalls.last.arguments as Map<Object?, Object?>;
      expect(exportArgs['passphrase'], ' pass 123 ');
      expect(exportArgs['includeVault'], isTrue);

      // 验证传入合法 sessionId 成功
      final okUnlock = await service.unlockInspectBackup(
        validUuid,
        ' pass 123 ',
      );
      expect(okUnlock.status, BackupOpStatus.ready);
      expect(okUnlock.requiresPassphrase, isFalse);

      // 防回归正断言：按 Dart 签名传入 URI 时仅传 'uri'、不塞入 'sessionId'，与原生 100% 互通成功！
      final uriUnlock = await service.unlockInspectBackup(
        fakeUri,
        ' pass 123 ',
      );
      expect(uriUnlock.status, BackupOpStatus.ready);
      expect(uriUnlock.requiresPassphrase, isFalse);
      final uriUnlockArgs =
          recordedCalls.last.arguments as Map<Object?, Object?>;
      expect(uriUnlockArgs.containsKey('sessionId'), isFalse);
      expect(uriUnlockArgs['uri'], fakeUri);
      expect(uriUnlockArgs['passphrase'], ' pass 123 ');

      final uriCommit = await service.commitRestore(
        fakeUri,
        passphrase: ' pass 123 ',
        replaceLocalVault: false,
      );
      expect(uriCommit.status, BackupOpStatus.success);
      final uriCommitArgs =
          recordedCalls.last.arguments as Map<Object?, Object?>;
      expect(uriCommitArgs.containsKey('sessionId'), isFalse);
      expect(uriCommitArgs['uri'], fakeUri);
      expect(uriCommitArgs['replaceLocalVault'], isFalse);

      // 防回归正断言：明文老包恢复始终显式传递 replaceLocalVault: false，且仅传 sessionId
      final plainCommit = await service.commitRestore(validUuid);
      expect(plainCommit.status, BackupOpStatus.success);
      final plainCommitArgs =
          recordedCalls.last.arguments as Map<Object?, Object?>;
      expect(plainCommitArgs['sessionId'], validUuid);
      expect(plainCommitArgs.containsKey('uri'), isFalse);
      expect(plainCommitArgs['replaceLocalVault'], isFalse);

      expect(await service.cancelRestore(validUuid), isTrue);
    });

    test('1.3 couple_photo_prototype/media & media_progress 全方法协议与 Map<Object?, Object?> 校验', () async {
      final mediaCalls = <MethodCall>[];
      final storageCalls = <MethodCall>[];

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        storageCalls.add(call);
        switch (call.method) {
          case 'runStorageHealthAudit':
            return <Object?, Object?>{
              'orphanCount': 2.0,
              'orphanBytes': 4096.0,
              'reclaimedBytes': 0.0,
              'photoCount': 5.0,
              'photoBytes': 5242880.0,
              'motionBytes': 1048576.0,
              'audioCount': 1.0,
              'audioBytes': 524288.0,
              'thumbCacheBytes': 262144.0,
              'vaultBytes': 131072.0,
            };
          case 'getDeviceMemoryTier':
            return <Object?, Object?>{
              'tier': 'high',
              'memoryClassMb': 512.0,
              'totalMemMb': 12288.0,
              'isLowRam': false,
            };
          case 'enterStorageFreeze':
          case 'exitStorageFreeze':
            return true;
          default:
            return null;
        }
      });

      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        mediaCalls.add(call);
        switch (call.method) {
          case 'pickPhotosDetailed':
            return <Object?, Object?>{
              'operationId': 'op_100',
              'status': 'success',
              'items': <Object?>[
                <Object?, Object?>{
                  'index': 0,
                  'record': <Object?, Object?>{
                    'path': '/private/user_photos/p1.photo',
                    'width': 1200,
                    'height': 1600,
                    'aspectHint': 'portrait',
                    'dateLabel': '2026.05.20',
                    'timeLabel': '18:30',
                    'createdAtMs': 1765000000000,
                    'takenAtMs': 1765000000000,
                    'takenTimeSource': 'exif',
                    'mediaType': 'motion_photo',
                    'motionVideoPath': '/private/user_photos/p1.motion.mp4',
                    'motionDurationMs': 1800.0,
                    'hasMotionAudio': true,
                    'sha256': 'a' * 64,
                    'dHash': '0123456789abcdef',
                    'fileSizeBytes': 888888.0,
                    'motionWidth': 1080.0,
                    'motionHeight': 1920.0,
                    'motionRotation': 90.0,
                  },
                },
              ],
            };
          case 'getOrBuildThumbnail':
            return <Object?, Object?>{
              'thumbPath': '/cache/thumbs/abc.webp',
              'dHash': 'fedcba9876543210',
              'sha256': 'b' * 64,
            };
          case 'saveFileToGallery':
            return <Object?, Object?>{
              'ok': true,
              'label': '系统相册 Pictures/WithYou',
            };
          case 'shareFile':
            return <Object?, Object?>{'ok': true};
          case 'purgeOrphanMedia':
            // 对齐 MediaImportController.kt:1293-1333, 1428-1430 修复后真实返回：完整 10 项全库统计 + 剩余孤儿归零
            return <Object?, Object?>{
              'orphanCount': 0,
              'orphanBytes': 0,
              'reclaimedBytes': 4096,
              'photoCount': 5,
              'photoBytes': 5242880,
              'motionBytes': 1048576,
              'audioCount': 1,
              'audioBytes': 524288,
              'thumbCacheBytes': 262144,
              'vaultBytes': 131072,
            };
          case 'getPendingImportFiles':
            return <Object?>['/cache/pending_1.jpg', ''];
          case 'clearPendingImportFiles':
          case 'deletePhotoFile':
            return true;
          default:
            return null;
        }
      });

      final mediaProgressEvents = <MediaImportProgress>[];
      messenger.setMockStreamHandler(
        _mediaProgressChannel,
        MockStreamHandler.inline(
          onListen: (_, events) {
            events.success(<Object?, Object?>{
              'operationId': 'op_100',
              'processed': 1.0,
              'total': 2.0,
              'succeeded': 1.0,
              'failed': 0.0,
            });
          },
        ),
      );

      final sub = MediaImportService.instance.watchImportProgress().listen(
        mediaProgressEvents.add,
      );
      await Future<void>.delayed(Duration.zero);
      expect(mediaProgressEvents, hasLength(1));
      expect(mediaProgressEvents.first.fraction, 0.5);
      await sub.cancel();

      final detailed = await MediaImportService.instance.pickPhotosDetailed(
        spaceSaver: true,
        maxCount: 50,
      );
      expect(detailed.status, MediaImportStatus.success);
      expect(detailed.photos.single.motionRotation, 90);
      expect(detailed.photos.single.fileSizeBytes, 888888);
      // 核实 Dart 透传了 maxCount（与 MainActivity.kt:423, 430 及 MediaImportController.kt 100% 对齐）
      final pickCall = mediaCalls.firstWhere(
        (c) => c.method == 'pickPhotosDetailed',
      );
      expect((pickCall.arguments as Map)['maxCount'], 50);

      final thumb = await MediaImportService.instance.getOrBuildThumbnail(
        '/private/user_photos/p1.photo',
        'a' * 64,
      );
      expect(thumb?.thumbPath, '/cache/thumbs/abc.webp');
      expect(thumb?.dHash, 'fedcba9876543210');

      final saveRes = await MediaImportService.instance.saveFileToGallery(
        '/cache/export_1.png',
        displayName: 'compare.png',
        mimeType: 'image/png',
      );
      expect(saveRes.ok, isTrue);

      final shareRes = await MediaImportService.instance.shareFile(
        '/cache/export_1.png',
        fileName: 'compare.png',
        mimeType: 'image/png',
        text: '分享给你',
      );
      expect(shareRes.ok, isTrue);

      final audit = await MediaImportService.instance.runStorageHealthAudit(
        activePaths: <String>{'/private/user_photos/p1.photo'},
        dryRun: true,
      );
      expect(audit.photoCount, 5);
      expect(audit.orphanCount, 2);
      expect(audit.totalBytes, 5242880 + 1048576 + 524288 + 262144 + 131072);

      final purged = await MediaImportService.instance.purgeOrphanMedia(
        <String>{'/private/user_photos/p1.photo'},
        dryRun: false,
      );
      expect(purged.reclaimedBytes, 4096);
      // 防回归正断言：清理后完整保留各分项占用统计且剩余 orphanCount/orphanBytes 归零
      expect(purged.photoCount, 5);
      expect(purged.totalBytes, 5242880 + 1048576 + 524288 + 262144 + 131072);
      expect(purged.orphanCount, 0);
      expect(purged.orphanBytes, 0);

      expect(
        await MediaImportService.instance.getPendingImportFiles(),
        <String>['/cache/pending_1.jpg'],
      );
      expect(
        await MediaImportService.instance.clearPendingImportFiles(),
        isTrue,
      );
      expect(
        await MediaImportService.instance.deleteLocalFile(
          '/private/user_photos/p1.photo',
        ),
        isTrue,
      );

      final tier = await MediaImportService.instance.getDeviceMemoryTier();
      expect(tier.tier, 'high');
      expect(tier.totalMemMb, 12288);
      expect(await MediaImportService.instance.enterStorageFreeze(), isTrue);
      expect(await MediaImportService.instance.exitStorageFreeze(), isTrue);
      expect(
        storageCalls.map((c) => c.method),
        containsAll(<String>[
          'runStorageHealthAudit',
          'getDeviceMemoryTier',
          'enterStorageFreeze',
          'exitStorageFreeze',
        ]),
      );
    });

    test('1.4 couple_photo_prototype/storage 畸形 errorCode 零 TypeError 防回归与 motion_player 协议核验', () async {
      // 1) storage 通道：非 String 畸形 errorCode 绝不抛 TypeError，安全转换为 FormatException
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'readDetailed') {
          return <Object?, Object?>{
            'ok': false,
            'exists': true,
            'errorCode': 500, // 非 String 畸形字段
          };
        }
        return null;
      });
      final malformedStore = AlbumLibraryStore(
        extractPalette: _instantPalette,
        useDetailedStorage: true,
      );
      await expectLater(
        malformedStore.load(),
        throwsA(isA<FormatException>()),
      );
      malformedStore.dispose();

      final malformedInteractionStore = MemoryInteractionStore(
        useDetailedStorage: true,
      );
      await expectLater(
        malformedInteractionStore.load(),
        throwsA(isA<FormatException>()),
      );
      malformedInteractionStore.dispose();

      // 2) motion_player & motion_player_events 通道全协议核验
      final motionCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
        motionCalls.add(call);
        switch (call.method) {
          case 'prepare':
            return <Object?, Object?>{
              'textureId': 7.0,
              'width': 1080.0,
              'height': 1920.0,
              'durationMs': 1750.0,
            };
          case 'play':
          case 'pause':
          case 'seekTo':
          case 'setMuted':
          case 'dispose':
            return true;
          default:
            return null;
        }
      });

      final receivedEvents = <MotionPlayerEvent>[];
      messenger.setMockStreamHandler(
        _motionPlayerEventsChannel,
        MockStreamHandler.inline(
          onListen: (_, events) {
            events.success(<Object?, Object?>{
              'textureId': 7,
              'type': 'first_frame',
              'width': 1080,
              'height': 1920,
              'durationMs': 1750,
            });
            events.success(<Object?, Object?>{
              'textureId': 7,
              'type': 'paused_by_lifecycle',
            });
            events.success(<Object?, Object?>{
              'textureId': 7,
              'type': 'completed',
            });
            events.success(<Object?, Object?>{
              'textureId': 7,
              'type': 'error',
              'message': 'codec_error',
            });
          },
        ),
      );

      final motionService = MotionPlayerService(
        channel: _motionPlayerChannel,
        eventChannel: _motionPlayerEventsChannel,
      );
      final sub = motionService.events.listen(receivedEvents.add);
      await Future<void>.delayed(Duration.zero);

      final session = await motionService.prepare(
        '/private/user_photos/live_1.motion.mp4',
        muted: false,
        looping: true,
        motionWidth: 1080,
        motionHeight: 1920,
        motionRotation: 90,
      );
      expect(session, isNotNull);
      expect(session!.textureId, 7);
      expect(session.durationMs, 1750);
      final prepareArgs = motionCalls.first.arguments as Map<Object?, Object?>;
      expect(prepareArgs['path'], '/private/user_photos/live_1.motion.mp4');
      expect(prepareArgs['muted'], isFalse);
      expect(prepareArgs['looping'], isTrue);
      expect(prepareArgs['motionWidth'], 1080);
      expect(prepareArgs['motionHeight'], 1920);
      expect(prepareArgs['motionRotation'], 90);

      expect(await motionService.play(7), isTrue);
      expect(await motionService.pause(7), isTrue);
      expect(await motionService.seekTo(7, 500), isTrue);
      expect(await motionService.setMuted(7, true), isTrue);
      expect(await motionService.disposeTexture(7), isTrue);

      expect(receivedEvents, hasLength(4));
      expect(receivedEvents[0].type, MotionPlayerEventType.firstFrame);
      expect(receivedEvents[1].type, MotionPlayerEventType.completed);
      expect(receivedEvents[1].pausedByLifecycle, isTrue);
      expect(receivedEvents[2].type, MotionPlayerEventType.completed);
      expect(receivedEvents[2].pausedByLifecycle, isFalse);
      expect(receivedEvents[3].type, MotionPlayerEventType.error);
      expect(receivedEvents[3].message, 'codec_error');
      await sub.cancel();
    });

    test('1.5 阶段 1-3 新增跨端协议终审：暗室 9 个迁移事务通道 + 备份 rollback_incomplete / missing_media_file', () async {
      final vaultCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
        vaultCalls.add(call);
        switch (call.method) {
          case 'beginTransferJournal':
          case 'updateTransferJournal':
          case 'publishStagedVaultFiles':
          case 'cleanupStagedTransferFiles':
          case 'completeTransferJournal':
            return true;
          case 'readTransferJournals':
            return <Object?>[
              <Object?, Object?>{
                'opId': 'tx_op_001',
                'direction': 'to_vault',
                'mode': 'primary',
                'phase': 'staging',
                'itemIds': <Object?>['p_1', 'p_2'],
                'stagingPaths': <Object?>[
                  '/private/vault_staging/tx_op_001/vt_abc.wyvm',
                ],
                'cleanupPaths': <Object?>['/private/user_photos/p_1.photo'],
                'createdAtMs': 1765000000000.0,
                'updatedAtMs': 1765000005000.0,
              },
            ];
          case 'stageEncryptFileIntoVault':
            return <Object?, Object?>{
              'vaultFileName': 'vt_0123456789abcdef01234567.wyvm',
              'fileSizeBytes': 98765.0,
              'stagedPath':
                  '/private/vault_staging/tx_op_001/vt_0123456789abcdef01234567.wyvm',
            };
          case 'stageDecryptFileFromVault':
            return <Object?, Object?>{
              'stagedPath':
                  '/private/vault_staging/tx_op_002/vr_0123456789abcdef01234567.photo',
              'targetPath':
                  '/private/user_photos/vr_0123456789abcdef01234567.photo',
              'fileSizeBytes': 98765.0,
            };
          case 'commitStagedRestoredFiles':
            return <Object?>[
              '/private/user_photos/vr_0123456789abcdef01234567.photo',
            ];
          default:
            return null;
        }
      });

      final vaultService = VaultService(channel: _vaultChannel);
      expect(
        await vaultService.beginTransferJournal(
          opId: 'tx_op_001',
          direction: VaultTransferDirection.toVault,
          mode: VaultMode.primary,
          itemIds: const <String>['p_1', 'p_2'],
          phase: 'staging',
        ),
        isTrue,
      );
      expect(
        await vaultService.updateTransferJournal(
          opId: 'tx_op_001',
          phase: 'committed',
          stagingPaths: const <String>[
            '/private/vault_staging/tx_op_001/vt_abc.wyvm',
          ],
          cleanupPaths: const <String>['/private/user_photos/p_1.photo'],
        ),
        isTrue,
      );
      final journals = await vaultService.readTransferJournals();
      expect(journals, hasLength(1));
      expect(journals.single.opId, 'tx_op_001');
      expect(journals.single.direction, VaultTransferDirection.toVault);
      expect(journals.single.mode, VaultMode.primary);
      expect(journals.single.phase, 'staging');
      expect(journals.single.itemIds, <String>['p_1', 'p_2']);
      expect(journals.single.createdAtMs, 1765000000000);
      expect(journals.single.updatedAtMs, 1765000005000);

      final stagedEnc = await vaultService.stageEncryptFileIntoVault(
        opId: 'tx_op_001',
        photoId: 'p_1',
        role: 'photo',
        sourcePath: '/private/user_photos/p_1.photo',
      );
      expect(stagedEnc.vaultFileName, 'vt_0123456789abcdef01234567.wyvm');
      expect(stagedEnc.fileSizeBytes, 98765);
      expect(stagedEnc.isLegacyDirect, isFalse);

      expect(
        await vaultService.publishStagedVaultFiles(
          opId: 'tx_op_001',
          vaultFileNames: const <String>['vt_0123456789abcdef01234567.wyvm'],
        ),
        isTrue,
      );
      expect(await vaultService.cleanupStagedTransferFiles('tx_op_001'), isTrue);
      expect(await vaultService.completeTransferJournal('tx_op_001'), isTrue);

      final stagedDec = await vaultService.stageDecryptFileFromVault(
        opId: 'tx_op_002',
        photoId: 'p_1',
        role: 'photo',
        vaultFileName: 'vt_0123456789abcdef01234567.wyvm',
        targetDir: 'user_photos',
        targetExtension: 'photo',
      );
      expect(
        stagedDec.stagedPath,
        '/private/vault_staging/tx_op_002/vr_0123456789abcdef01234567.photo',
      );
      expect(
        stagedDec.targetPath,
        '/private/user_photos/vr_0123456789abcdef01234567.photo',
      );
      expect(stagedDec.fileSizeBytes, 98765);

      final committed = await vaultService.commitStagedRestoredFiles(
        opId: 'tx_op_002',
        files: <Map<String, String>>[
          <String, String>{
            'stagedPath': stagedDec.stagedPath,
            'targetPath': stagedDec.targetPath,
          },
        ],
      );
      expect(committed, <String>[stagedDec.targetPath]);

      // 逐字核对 9 个通道方法的入参 key 完整无偏差
      final byMethod = <String, MethodCall>{
        for (final call in vaultCalls) call.method: call,
      };
      expect(
        byMethod.keys,
        containsAll(<String>[
          'beginTransferJournal',
          'updateTransferJournal',
          'readTransferJournals',
          'completeTransferJournal',
          'stageEncryptFileIntoVault',
          'publishStagedVaultFiles',
          'cleanupStagedTransferFiles',
          'stageDecryptFileFromVault',
          'commitStagedRestoredFiles',
        ]),
      );
      expect(
        (byMethod['beginTransferJournal']!.arguments as Map).keys.toSet(),
        containsAll(<String>['opId', 'direction', 'mode', 'itemIds', 'phase']),
      );
      expect(
        (byMethod['updateTransferJournal']!.arguments as Map).keys.toSet(),
        containsAll(<String>['opId', 'phase', 'stagingPaths', 'cleanupPaths']),
      );
      expect(
        (byMethod['stageEncryptFileIntoVault']!.arguments as Map).keys.toSet(),
        containsAll(<String>['opId', 'photoId', 'role', 'sourcePath']),
      );
      expect(
        (byMethod['stageDecryptFileFromVault']!.arguments as Map).keys.toSet(),
        containsAll(<String>[
          'opId',
          'photoId',
          'role',
          'vaultFileName',
          'targetDir',
          'targetExtension',
        ]),
      );
      expect(
        (byMethod['commitStagedRestoredFiles']!.arguments as Map).keys.toSet(),
        containsAll(<String>['opId', 'files']),
      );

      // 备份通道新增错误码与 rollbackIncomplete 标志核验
      messenger.setMockMethodCallHandler(_backupChannel, (call) async {
        if (call.method == 'exportBackup') {
          return <Object?, Object?>{
            'status': 'failure',
            'errorCode': 'missing_media_file',
          };
        }
        if (call.method == 'commitRestore') {
          return <Object?, Object?>{
            'status': 'failure',
            'errorCode': 'rollback_incomplete',
            'rollbackIncomplete': true,
          };
        }
        return null;
      });
      final backupService = BackupArchiveService(
        channel: _backupChannel,
        progressChannel: _backupProgressChannel,
      );
      final missingMediaExport = await backupService.exportBackup();
      expect(missingMediaExport.status, BackupOpStatus.failure);
      expect(missingMediaExport.errorCode, 'missing_media_file');

      final incompleteRestore = await backupService.commitRestore(
        '123e4567-e89b-12d3-a456-426614174000',
      );
      expect(incompleteRestore.status, BackupOpStatus.failure);
      expect(incompleteRestore.errorCode, 'rollback_incomplete');
      expect(incompleteRestore.rollbackIncomplete, isTrue);

      // 核对全部阶段 1-3 新增错误码中文映射完整
      const fallbackText = '操作未能完成，请稍后重试';
      for (final code in const <String>[
        'rollback_incomplete',
        'missing_media_file',
        'storage_busy',
        'transfer_in_progress',
      ]) {
        expect(
          DiagnosticLogService.describeStructuredError(code),
          isNot(fallbackText),
          reason: '阶段 1-3 新增错误码 $code 缺失中文映射',
        );
      }
    });
  });

  group('2. 回收站与共享媒体破坏性 E2E 测试', () {
    testWidgets('2.1 相册多选软删 -> 5秒撤销Toast立即还原 -> 软删整册 -> 推进31天到期物理清除并清互动', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync('v70_rt_trash_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final p1Path = _writeSolidPngSync(tempDir, fileName: 'tr_p1.png');
      final p2Path = _writeSolidPngSync(tempDir, fileName: 'tr_p2.png');
      final motionPath = '${tempDir.path}${Platform.pathSeparator}tr_p1.motion.mp4';
      final bgmPath = '${tempDir.path}${Platform.pathSeparator}tr_bgm.m4a';
      File(motionPath).writeAsBytesSync(<int>[0, 1, 2, 3]);
      File(bgmPath).writeAsBytesSync(<int>[4, 5, 6, 7]);

      final p1 = _makePhoto(
        id: 'tr_p1',
        assetPath: p1Path,
        caption: '海边日落第一张',
        mediaType: PhotoMediaType.motionPhoto,
        motionVideoPath: motionPath,
        motionDurationMs: 1600,
      );
      final p2 = _makePhoto(
        id: 'tr_p2',
        assetPath: p2Path,
        caption: '海边日落第二张',
      );
      final album = _makeAlbum(
        albumId: 'alb_trash_e2e',
        title: '济州岛夏夜',
        photos: <PhotoItem>[p1, p2],
        bgmPath: bgmPath,
        bgmTitle: '海浪钢琴曲',
      );

      final storage = <String, String>{
        'library_state.json': _encodeLibrarySnapshot(albums: <AlbumModel>[album]),
      };
      final deletedPaths = <String>[];

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = _resolveStorageFileName(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          storage[fileName] = (call.arguments as Map)['content'] as String;
          return true;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'deletePhotoFile') {
          deletedPaths.add((call.arguments as Map)['path'] as String);
          return true;
        }
        return null;
      });

      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      final libraryStore = AlbumLibraryStore(
        extractPalette: _instantPalette,
        useDetailedStorage: false,
      );
      libraryStore.attachDurableInteractionCleanup(
        interactionStore.removePhotoInteractionsDurably,
      );
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });

      await interactionStore.load();
      await libraryStore.load();
      interactionStore.addHearts('tr_p1', count: 3);
      interactionStore.addWhisper(
        photoId: 'tr_p1',
        author: '我',
        text: '这一刻的海风真温柔',
      );
      await interactionStore.flush();

      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: 'alb_trash_e2e',
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 切到网格模式确保两张照片同时可见，再长按选中第 1 张、轻点选中第 2 张
      final gridTab = find.text('网格');
      if (gridTab.evaluate().isNotEmpty) {
        await tester.tap(gridTab.first);
        await _pumpFrames(tester, 300);
      }

      final cards = find.byType(GalleryPhotoCard);
      expect(cards, findsAtLeastNWidgets(2));
      await tester.longPress(cards.at(0));
      await _pumpFrames(tester, 250);
      await tester.tap(cards.at(1));
      await _pumpFrames(tester, 250);
      expect(find.text('已选 2 帧'), findsOneWidget);

      // 点击删除 -> 确认删除 -> 触发 5 秒撤销 SnackBar
      await tester.tap(find.text('删除'));
      await _pumpFrames(tester, 300);
      await tester.tap(find.text('确认删除'));
      await _pumpFrames(tester, 350);

      expect(libraryStore.albumById('alb_trash_e2e')!.photos, isEmpty);
      expect(libraryStore.trashItems, hasLength(2));
      expect(deletedPaths, isEmpty);
      expect(find.text('已将 2 张照片移入 30 天回收站'), findsOneWidget);
      expect(find.text('撤销'), findsOneWidget);

      // 立即点击 5 秒撤销按钮 -> 照片与互动 100% 恢复
      await tester.tap(find.text('撤销'));
      await _pumpFrames(tester, 350);

      expect(libraryStore.albumById('alb_trash_e2e')!.photos, hasLength(2));
      expect(libraryStore.trashItems, isEmpty);
      expect(deletedPaths, isEmpty);
      expect(interactionStore.extraHeartsFor('tr_p1'), 3);
      expect(interactionStore.userWhispersFor('tr_p1'), hasLength(1));

      // 再次软删整本相册（t0），推进时间 31 天执行到期自动物理清除
      final t0 = DateTime(2026, 5, 20, 12, 0, 0);
      final albumBatchId = await libraryStore.softDeleteAlbum(
        'alb_trash_e2e',
        now: t0,
      );
      expect(albumBatchId, isNotNull);
      expect(libraryStore.albums, isEmpty);
      expect(libraryStore.trashItems, hasLength(1));
      expect(deletedPaths, isEmpty);

      // 推进 29 天：尚未到期
      final purged29 = await libraryStore.purgeExpiredTrashIfNeeded(
        now: t0.add(const Duration(days: 29)),
        interactionStore: interactionStore,
      );
      expect(purged29, 0);
      expect(libraryStore.trashItems, hasLength(1));
      expect(deletedPaths, isEmpty);

      // 推进 31 天：到期彻底物理销毁 + 互动清理
      final purged31 = await libraryStore.purgeExpiredTrashIfNeeded(
        now: t0.add(const Duration(days: 31)),
        interactionStore: interactionStore,
      );
      expect(purged31, 1);
      expect(libraryStore.trashItems, isEmpty);
      expect(
        deletedPaths,
        containsAll(<String>[p1Path, p2Path, motionPath, bgmPath]),
      );
      expect(interactionStore.extraHeartsFor('tr_p1'), 0);
      expect(interactionStore.userWhispersFor('tr_p1'), isEmpty);
    });

    test('2.2 两本相册共享本地照片路径与自定义 BGM 时，清空回收站绝不物理删共享文件', () async {
      const sharedPhotoPath = '/private/user_photos/shared_photo.photo';
      const sharedBgmPath = '/private/user_audio/shared_bgm.m4a';
      const exclusivePhotoPath = '/private/user_photos/exclusive_a.photo';
      const exclusiveMotionPath = '/private/user_photos/exclusive_a.motion.mp4';

      final albumA = _makeAlbum(
        albumId: 'alb_a',
        title: '相册 A',
        bgmPath: sharedBgmPath,
        bgmTitle: '共同的歌',
        photos: <PhotoItem>[
          _makePhoto(id: 'a_shared', assetPath: sharedPhotoPath),
          _makePhoto(
            id: 'a_exclusive',
            assetPath: exclusivePhotoPath,
            mediaType: PhotoMediaType.motionPhoto,
            motionVideoPath: exclusiveMotionPath,
            motionDurationMs: 1500,
          ),
        ],
      );
      final albumB = _makeAlbum(
        albumId: 'alb_b',
        title: '相册 B',
        bgmPath: sharedBgmPath,
        bgmTitle: '共同的歌',
        photos: <PhotoItem>[
          _makePhoto(id: 'b_shared', assetPath: sharedPhotoPath),
        ],
      );

      final storage = <String, String>{
        'library_state.json': _encodeLibrarySnapshot(
          albums: <AlbumModel>[albumA, albumB],
        ),
      };
      final deletedPaths = <String>[];

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = _resolveStorageFileName(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          storage[fileName] = (call.arguments as Map)['content'] as String;
          return true;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'deletePhotoFile') {
          deletedPaths.add((call.arguments as Map)['path'] as String);
          return true;
        }
        return null;
      });

      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      final libraryStore = AlbumLibraryStore(
        extractPalette: _instantPalette,
        useDetailedStorage: false,
      );
      libraryStore.attachDurableInteractionCleanup(
        interactionStore.removePhotoInteractionsDurably,
      );
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });

      await interactionStore.load();
      await libraryStore.load();
      interactionStore.addHearts('a_exclusive', count: 2);
      interactionStore.addHearts('a_shared', count: 1);
      interactionStore.addHearts('b_shared', count: 4);
      await interactionStore.flush();

      // 阶段 1：删除相册 A 并永久清空回收站（相册 B 仍持有共享路径）
      await libraryStore.softDeleteAlbum('alb_a');
      final emptied = await libraryStore.emptyTrash();
      expect(emptied, 1);

      // 核心铁律断言：共享照片与共享 BGM 绝不能被物理删除！
      expect(deletedPaths, isNot(contains(sharedPhotoPath)));
      expect(deletedPaths, isNot(contains(sharedBgmPath)));
      // 独享照片与独享实况视频被正确物理删除
      expect(
        deletedPaths,
        containsAll(<String>[exclusivePhotoPath, exclusiveMotionPath]),
      );
      // 活跃相册 B 完整保留，独享互动已清，共享路径互动暂留待最后一份引用释放
      expect(libraryStore.albumById('alb_b')?.photos.single.assetPath, sharedPhotoPath);
      expect(libraryStore.albumById('alb_b')?.bgmPath, sharedBgmPath);
      expect(interactionStore.extraHeartsFor('a_exclusive'), 0);
      expect(interactionStore.extraHeartsFor('a_shared'), 1);
      expect(interactionStore.extraHeartsFor('b_shared'), 4);

      // 阶段 2：继续删除相册 B 并清空回收站（释放最后一份共享路径引用）
      await libraryStore.softDeleteAlbum('alb_b');
      final emptiedB = await libraryStore.emptyTrash();
      expect(emptiedB, 1);

      // 最后一份共享引用释放后：共享物理文件、两份共享互动与 journal 均彻底清空，零死条目残留！
      expect(deletedPaths, containsAll(<String>[sharedPhotoPath, sharedBgmPath]));
      expect(interactionStore.extraHeartsFor('a_shared'), 0);
      expect(interactionStore.extraHeartsFor('b_shared'), 0);
      final persisted =
          jsonDecode(storage['library_state.json']!) as Map<String, dynamic>;
      final pendingCleanups =
          persisted['pendingInteractionCleanups'] as List<dynamic>;
      expect(pendingCleanups, isEmpty);
    });

    test('2.3 项 8 回收站缺失目标规格：原册已删单张归入「恢复的回忆」稳定ID、绝不误合同名他册且整册+单张优先归原册', () async {
      final album = _makeAlbum(
        albumId: 'alb_orphan_restore',
        title: '京都红叶季',
        category: '旅行',
        photos: <PhotoItem>[
          _makePhoto(id: 'kyoto_1', assetPath: '/private/user_photos/k1.photo'),
          _makePhoto(id: 'kyoto_2', assetPath: '/private/user_photos/k2.photo'),
        ],
      );
      final sameTitleOther = _makeAlbum(
        albumId: 'alb_same_title_other',
        title: '京都红叶季', // 与原册同名但不同 albumId，回收站恢复绝不得误合此册！
        category: '旅行',
        photos: <PhotoItem>[
          _makePhoto(
            id: 'other_1',
            assetPath: '/private/user_photos/other_1.photo',
          ),
        ],
      );

      final storage = <String, String>{
        'library_state.json': _encodeLibrarySnapshot(
          albums: <AlbumModel>[album, sameTitleOther],
        ),
      };
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = _resolveStorageFileName(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          storage[fileName] = (call.arguments as Map)['content'] as String;
          return true;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (_) async => true);

      final libraryStore = AlbumLibraryStore(
        extractPalette: _instantPalette,
        useDetailedStorage: false,
      );
      addTearDown(libraryStore.dispose);
      await libraryStore.load();

      // 1) 把原册照片全部删入回收站，再软删空的原相册（另一本同名册保持活跃）
      await libraryStore.softDeletePhotos(
        albumId: 'alb_orphan_restore',
        photoIds: const <String>['kyoto_1', 'kyoto_2'],
      );
      expect(libraryStore.albumById('alb_orphan_restore')!.photos, isEmpty);
      await libraryStore.softDeleteAlbum('alb_orphan_restore');
      expect(libraryStore.albumById('alb_orphan_restore'), isNull);
      expect(libraryStore.trashItems, hasLength(3));

      // 2) 原相册已删但存在另一本同名册 -> 恢复单张 kyoto_1 必须归入稳定 ID「恢复的回忆」，绝不误合同名册！
      final singlePhotoTrash = libraryStore.trashItems.firstWhere(
        (t) => t.kind == TrashItemKind.photo && t.photo?.id == 'kyoto_1',
      );
      final restoredSingle = await libraryStore.restoreTrashItems(
        <String>[singlePhotoTrash.id],
      );
      expect(restoredSingle, 1);
      final recoveredAlbum = libraryStore.albumById(
        AlbumLibraryStore.recoveredMemoriesAlbumId,
      );
      expect(recoveredAlbum, isNotNull);
      expect(recoveredAlbum!.title, AlbumLibraryStore.recoveredMemoriesAlbumTitle);
      expect(recoveredAlbum.photos.map((p) => p.id), <String>['kyoto_1']);
      expect(recoveredAlbum.coverPhotoId, 'kyoto_1');
      // 同名他册毫发无损
      expect(
        libraryStore.albumById('alb_same_title_other')!.photos.map((p) => p.id),
        <String>['other_1'],
      );

      // 3) 同批勾选「先删的照片 kyoto_2」与「后删的原相册 alb_orphan_restore」批量恢复：
      //    restoreTrashItems 优先恢复整册，随后 kyoto_2 精确归回原册且自动补位封面！
      final albumTrash = libraryStore.trashItems.firstWhere(
        (t) => t.kind == TrashItemKind.album,
      );
      final secondPhotoTrash = libraryStore.trashItems.firstWhere(
        (t) => t.kind == TrashItemKind.photo && t.photo?.id == 'kyoto_2',
      );
      await libraryStore.restoreTrashItems(<String>[
        secondPhotoTrash.id,
        albumTrash.id,
      ]);
      final restoredOrigin = libraryStore.albumById('alb_orphan_restore');
      expect(restoredOrigin, isNotNull);
      expect(restoredOrigin!.title, '京都红叶季');
      expect(restoredOrigin.photos.map((p) => p.id), <String>['kyoto_2']);
      expect(restoredOrigin.coverPhotoId, 'kyoto_2');

      // 4) 再次将原册软删并永久清空该整册，单独恢复 kyoto_2 -> 合入既有稳定 ID「恢复的回忆」（不重复新建）
      final t1 = DateTime(2026, 6, 1, 10, 0, 0);
      await libraryStore.softDeletePhotos(
        albumId: 'alb_orphan_restore',
        photoIds: const <String>['kyoto_2'],
        now: t1,
      );
      await libraryStore.softDeleteAlbum(
        'alb_orphan_restore',
        now: t1.add(const Duration(seconds: 5)),
      );
      final originAlbumTrash = libraryStore.trashItems.firstWhere(
        (t) => t.kind == TrashItemKind.album,
      );
      await libraryStore.purgeTrashItems(<String>[originAlbumTrash.id]);
      final remainingPhotoTrash = libraryStore.trashItems.single;
      await libraryStore.restoreTrashItems(<String>[remainingPhotoTrash.id]);

      final aggregatedRecovered = libraryStore.albumById(
        AlbumLibraryStore.recoveredMemoriesAlbumId,
      );
      expect(aggregatedRecovered, isNotNull);
      expect(
        aggregatedRecovered!.photos.map((p) => p.id),
        <String>['kyoto_1', 'kyoto_2'],
      );
      expect(
        libraryStore.albums
            .where((a) => a.albumId == AlbumLibraryStore.recoveredMemoriesAlbumId)
            .length,
        1,
      );
      expect(
        libraryStore.albumById('alb_same_title_other')!.photos.map((p) => p.id),
        <String>['other_1'],
      );
    });
  });

  group('3. 暗室 <-> 公开相册 <-> 加密备份跨系统破坏性 E2E 测试', () {
    test('3.1 整册带自定义 BGM + 心动 + 短句 + 实况视频移入暗室再无损移出还原', () async {
      const photoPath = '/private/user_photos/secret_live.photo';
      const motionPath = '/private/user_photos/secret_live.motion.mp4';
      const bgmPath = '/private/user_audio/secret_song.m4a';

      final secretAlbum = _makeAlbum(
        albumId: 'alb_secret_full',
        title: '二人秘密胶卷',
        bgmPath: bgmPath,
        bgmTitle: '深夜爵士',
        photos: <PhotoItem>[
          _makePhoto(
            id: 'sec_live_1',
            assetPath: photoPath,
            caption: '只属于我们的深夜实况',
            mediaType: PhotoMediaType.motionPhoto,
            motionVideoPath: motionPath,
            motionDurationMs: 2100,
            hasMotionAudio: true,
            motionWidth: 1080,
            motionHeight: 1920,
            motionRotation: 0,
            sha256: 'c' * 64,
            dHash: '1122334455667788',
          ),
        ],
      );

      final storage = <String, String>{
        'library_state.json': _encodeLibrarySnapshot(
          albums: <AlbumModel>[secretAlbum],
        ),
      };
      final deletedPublicPaths = <String>[];
      final encryptedSources = <String>[];
      final decryptedCalls = <Map<Object?, Object?>>[];
      final deletedVaultFiles = <String>[];
      String? vaultStateJson;
      var encSeq = 0;

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = _resolveStorageFileName(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          storage[fileName] = (call.arguments as Map)['content'] as String;
          return true;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'deletePhotoFile') {
          deletedPublicPaths.add((call.arguments as Map)['path'] as String);
          return true;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
        switch (call.method) {
          case 'setupVault':
          case 'unlockWithPin':
          case 'getVaultStatus':
            return <Object?, Object?>{
              'initialized': true,
              'unlocked': true,
              'mode': 'primary',
              'biometricAvailable': false,
              'biometricEnabled': false,
              'screenSecureEnabled': true,
            };
          case 'readVaultState':
            return vaultStateJson;
          case 'writeVaultState':
            vaultStateJson = (call.arguments as Map)['json'] as String;
            return true;
          case 'encryptFileIntoVault':
            final src = (call.arguments as Map)['sourcePath'] as String;
            encryptedSources.add(src);
            final vName = 'vault_${++encSeq}.wyvm';
            return <Object?, Object?>{
              'vaultFileName': vName,
              'fileSizeBytes': 24680,
            };
          case 'decryptFileFromVault':
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            decryptedCalls.add(args);
            final dir = args['targetDir'] as String;
            final ext = args['targetExtension'] as String? ?? 'photo';
            final name = args['vaultFileName'] as String;
            return <Object?, Object?>{
              'restoredPath': '/private/$dir/restored_$name.$ext',
              'fileSizeBytes': 24680,
            };
          case 'deleteVaultMedia':
            deletedVaultFiles.add(
              (call.arguments as Map)['vaultFileName'] as String,
            );
            return true;
          default:
            return null;
        }
      });

      final libraryStore = AlbumLibraryStore(
        extractPalette: _instantPalette,
        useDetailedStorage: false,
      );
      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
        vaultStore.dispose();
      });

      await libraryStore.load();
      await interactionStore.load();
      interactionStore.addHearts('sec_live_1', count: 3);
      interactionStore.addWhisper(
        photoId: 'sec_live_1',
        author: '我',
        text: '第一条偷偷写给你的短句',
      );
      interactionStore.addWhisper(
        photoId: 'sec_live_1',
        author: '你',
        text: '第二条回信',
      );
      await interactionStore.flush();

      await vaultStore.setupVault(primaryPin: '123456');
      expect(vaultStore.isPrimaryMode, isTrue);

      // 整册移入暗室
      final moved = await vaultStore.movePhotosToVault(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        sourceAlbumId: 'alb_secret_full',
        photoIds: const <String>['sec_live_1'],
      );
      await Future<void>.delayed(Duration.zero);

      expect(moved, hasLength(1));
      expect(libraryStore.albums, isEmpty);
      expect(encryptedSources, <String>[bgmPath, photoPath, motionPath]);
      expect(
        deletedPublicPaths,
        containsAll(<String>[photoPath, motionPath, bgmPath]),
      );
      expect(interactionStore.extraHeartsFor('sec_live_1'), 0);
      expect(interactionStore.userWhispersFor('sec_live_1'), isEmpty);

      final vItem = vaultStore.items.single;
      expect(vItem.vaultBgmTitle, '深夜爵士');
      expect(vItem.vaultBgmFileName, isNotNull);
      expect(vItem.vaultMotionFileName, isNotNull);
      expect(vItem.extraHearts, 3);
      expect(vItem.whispers, hasLength(2));

      // 移出暗室无损还原
      final restored = await vaultStore.restorePhotosFromVault(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        vaultItemIds: const <String>['sec_live_1'],
      );
      expect(restored, hasLength(1));
      expect(vaultStore.items, isEmpty);

      // 校验解密参数严格符合备份白名单目录与扩展名
      expect(
        decryptedCalls.map((m) => '${m['targetDir']}:${m['targetExtension']}'),
        <String>[
          'user_photos:photo',
          'user_photos:motion.mp4',
          'user_audio:m4a',
        ],
      );
      expect(deletedVaultFiles, hasLength(3));

      // 校验公开相册、实况、自定义 BGM、心动与短句 100% 无损恢复
      final restoredAlbum = libraryStore.albums.single;
      expect(restoredAlbum.title, '二人秘密胶卷');
      expect(restoredAlbum.hasCustomBgm, isTrue);
      expect(restoredAlbum.bgmTitle, '深夜爵士');
      expect(restoredAlbum.bgmPath, contains('/private/user_audio/'));
      expect(restoredAlbum.bgmPath, endsWith('.m4a'));

      final restoredPhoto = restoredAlbum.photos.single;
      expect(restoredPhoto.id, 'sec_live_1');
      expect(restoredPhoto.isLivePhoto, isTrue);
      expect(restoredPhoto.motionVideoPath, endsWith('.motion.mp4'));
      expect(restoredPhoto.motionDurationMs, 2100);
      expect(restoredPhoto.hasMotionAudio, isTrue);
      expect(interactionStore.extraHeartsFor('sec_live_1'), 3);
      expect(
        interactionStore.userWhispersFor('sec_live_1').map((w) => w.text),
        <String>['第一条偷偷写给你的短句', '第二条回信'],
      );
    });

    testWidgets('3.2 老版本明文备份(hasVault==false)恢复时 UI 明确提示保留本机暗室且不覆写暗室', (
      tester,
    ) async {
      const sessionId = '11111111-2222-3333-4444-555555555555';
      final restoredAlbum = _makeAlbum(
        albumId: 'alb_legacy_restored',
        title: '老包恢复出的相册',
        photos: <PhotoItem>[
          _makePhoto(id: 'leg_p1', assetPath: '/private/user_photos/leg_p1.photo'),
        ],
      );
      final storage = <String, String>{
        'library_state.json': _encodeLibrarySnapshot(albums: const <AlbumModel>[]),
      };
      Map<Object?, Object?>? capturedCommitArgs;

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = _resolveStorageFileName(call.arguments);
        switch (call.method) {
          case 'read':
            return storage[fileName];
          case 'write':
            storage[fileName] = (call.arguments as Map)['content'] as String;
            return true;
          case 'enterStorageFreeze':
          case 'exitStorageFreeze':
            return true;
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
        if (call.method == 'getVaultStatus') {
          return <Object?, Object?>{
            'initialized': true,
            'unlocked': false,
            'mode': 'none',
            'screenSecureEnabled': false,
          };
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_backupChannel, (call) async {
        switch (call.method) {
          case 'inspectBackup':
            return <Object?, Object?>{
              'status': 'ready',
              'sessionId': sessionId,
              'albumCount': 1,
              'photoCount': 1,
              'motionPhotoCount': 0,
              'whisperCount': 0,
              'customAudioCount': 0,
              'isEncrypted': false,
              'requiresPassphrase': false,
              'hasVault': false,
              'localHasVault': true,
              'schemaVersion': 2,
            };
          case 'commitRestore':
            capturedCommitArgs = Map<Object?, Object?>.from(
              call.arguments as Map,
            );
            storage['library_state.json'] = _encodeLibrarySnapshot(
              albums: <AlbumModel>[restoredAlbum],
            );
            return <Object?, Object?>{'status': 'success'};
          default:
            return null;
        }
      });

      final libraryStore = AlbumLibraryStore(
        extractPalette: _instantPalette,
        useDetailedStorage: false,
      );
      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
        vaultStore.dispose();
      });

      await libraryStore.load();
      await interactionStore.load();
      await vaultStore.refreshStatus();
      expect(vaultStore.isInitialized, isTrue);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      var restoredCallbackInvoked = false;

      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                key: const Key('open_settings_btn'),
                onPressed: () {
                  unawaited(
                    showGallerySettingsSheet(
                      ctx,
                      libraryStore: libraryStore,
                      interactionStore: interactionStore,
                      theme: theme,
                      backupService: BackupArchiveService(
                        channel: _backupChannel,
                        progressChannel: _backupProgressChannel,
                      ),
                      vaultStore: vaultStore,
                      onRestored: () => restoredCallbackInvoked = true,
                    ),
                  );
                },
                child: const Text('打开设置'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_settings_btn')));
      await _pumpFrames(tester, 400);

      await tester.tap(find.byKey(const Key('settings_restore_backup_btn')));
      await _pumpFrames(tester, 350);

      // 断言预览弹窗明确提示完整保留本机暗室，且绝不展示覆盖暗室开关
      expect(
        find.byKey(const Key('backup_restore_preview_dialog')),
        findsOneWidget,
      );
      expect(
        find.text('该备份不含隐私暗室数据，恢复公开画廊后将完整保留本机隐私暗室。'),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('backup_restore_replace_vault_switch')),
        findsNothing,
      );

      await tester.tap(find.byKey(const Key('backup_restore_confirm_btn')));
      await _pumpFrames(tester, 450);

      expect(capturedCommitArgs, isNotNull);
      expect(capturedCommitArgs!['sessionId'], sessionId);
      expect(capturedCommitArgs!['replaceLocalVault'] == true, isFalse);
      expect(restoredCallbackInvoked, isTrue);
      expect(libraryStore.albumById('alb_legacy_restored'), isNotNull);
      expect(vaultStore.isInitialized, isTrue);
    });

    testWidgets('3.3 WYE1 加密包含首尾空格口令恢复：先错口令中文报错重试，再正确口令零 .trim() 透传', (
      tester,
    ) async {
      const sessionId = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
      const secretPass = ' pass 123 ';
      final unlockPassphrases = <String>[];
      String? commitPassphrase;
      bool? commitReplaceVault;

      final storage = <String, String>{
        'library_state.json': _encodeLibrarySnapshot(albums: const <AlbumModel>[]),
      };

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = _resolveStorageFileName(call.arguments);
        switch (call.method) {
          case 'read':
            return storage[fileName];
          case 'write':
            storage[fileName] = (call.arguments as Map)['content'] as String;
            return true;
          case 'enterStorageFreeze':
          case 'exitStorageFreeze':
            return true;
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
        if (call.method == 'getVaultStatus') {
          return <Object?, Object?>{
            'initialized': true,
            'unlocked': false,
            'mode': 'none',
          };
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_backupChannel, (call) async {
        final args =
            (call.arguments as Map<Object?, Object?>?) ??
            const <Object?, Object?>{};
        switch (call.method) {
          case 'inspectBackup':
            return <Object?, Object?>{
              'status': 'ready',
              'sessionId': sessionId,
              'isEncrypted': true,
              'requiresPassphrase': true,
              'localHasVault': true,
              'schemaVersion': 3,
            };
          case 'unlockInspectBackup':
            // 0ms 同步返回极限压测：验证 _UnlockBackupPassphraseDialog 独立 StatefulWidget 生命周期
            // 在弹窗退场 150ms 动画内零 TextEditingController-used-after-dispose 崩溃！
            final pass = args['passphrase'] as String;
            unlockPassphrases.add(pass);
            if (pass != secretPass) {
              return <Object?, Object?>{
                'status': 'failure',
                'errorCode': 'wrong_passphrase',
              };
            }
            return <Object?, Object?>{
              'status': 'ready',
              'sessionId': sessionId,
              'isEncrypted': true,
              'requiresPassphrase': false,
              'albumCount': 2,
              'photoCount': 5,
              'motionPhotoCount': 1,
              'whisperCount': 2,
              'customAudioCount': 1,
              'hasVault': true,
              'vaultItemCount': 3,
              'localHasVault': true,
              'schemaVersion': 3,
            };
          case 'commitRestore':
            commitPassphrase = args['passphrase'] as String?;
            commitReplaceVault = args['replaceLocalVault'] as bool?;
            storage['library_state.json'] = _encodeLibrarySnapshot(
              albums: <AlbumModel>[
                _makeAlbum(
                  albumId: 'alb_wye1_ok',
                  title: '加密恢复相册',
                  photos: <PhotoItem>[
                    _makePhoto(
                      id: 'w1',
                      assetPath: '/private/user_photos/w1.photo',
                    ),
                  ],
                ),
              ],
            );
            return <Object?, Object?>{'status': 'success'};
          default:
            return null;
        }
      });

      final libraryStore = AlbumLibraryStore(
        extractPalette: _instantPalette,
        useDetailedStorage: false,
      );
      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
        vaultStore.dispose();
      });

      await libraryStore.load();
      await interactionStore.load();
      await vaultStore.refreshStatus();

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                key: const Key('open_settings_wye1_btn'),
                onPressed: () {
                  unawaited(
                    showGallerySettingsSheet(
                      ctx,
                      libraryStore: libraryStore,
                      interactionStore: interactionStore,
                      theme: theme,
                      backupService: BackupArchiveService(
                        channel: _backupChannel,
                        progressChannel: _backupProgressChannel,
                      ),
                      vaultStore: vaultStore,
                    ),
                  );
                },
                child: const Text('打开设置'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_settings_wye1_btn')));
      await _pumpFrames(tester, 350);
      await tester.tap(find.byKey(const Key('settings_restore_backup_btn')));
      await _pumpFrames(tester, 350);

      // Step 1：输入错口令，验证中文报错并允许重试
      expect(
        find.byKey(const Key('backup_unlock_passphrase_dialog')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('backup_unlock_passphrase_field')),
        'pass 123', // 少了首尾空格，应报错！
      );
      await tester.tap(find.byKey(const Key('backup_unlock_submit_btn')));
      await _pumpFrames(tester, 300);

      expect(
        find.text(BackupArchiveService.describeError('wrong_passphrase')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('backup_unlock_passphrase_dialog')),
        findsOneWidget,
      );

      // Step 2：输入带首尾空格的正确口令 ' pass 123 ' 解锁预览（0ms 同步返回 + 逐帧退场零崩溃）
      await tester.enterText(
        find.byKey(const Key('backup_unlock_passphrase_field')),
        secretPass,
      );
      await tester.tap(find.byKey(const Key('backup_unlock_submit_btn')));
      await _pumpFrames(tester, 400);
      expect(tester.takeException(), isNull);

      // 进入预览弹窗（默认关闭覆盖本机暗室）
      expect(
        find.byKey(const Key('backup_restore_preview_dialog')),
        findsOneWidget,
      );
      final replaceSwitch = tester.widget<Switch>(
        find.byKey(const Key('backup_restore_replace_vault_switch')),
      );
      expect(replaceSwitch.value, isFalse);

      await tester.tap(find.byKey(const Key('backup_restore_confirm_btn')));
      await _pumpFrames(tester, 450);

      // 核心断言：首尾空格逐字节零篡改
      expect(unlockPassphrases, <String>['pass 123', secretPass]);
      expect(commitPassphrase, secretPass);
      expect(commitReplaceVault, isFalse);
      expect(libraryStore.albumById('alb_wye1_ok'), isNotNull);
    });

    testWidgets('3.4 防回归正断言：恢复后先解冻再重载零撞冻竞态(P0已清零) + 孤儿清理刷新完整体检报告(P1已清零)', (
      tester,
    ) async {
      // ---------- A. 验证 P0 已清零：即使 exitStorageFreeze 延迟 20ms，双库重载也绝不撞上 restore_in_progress ----------
      const sessionId = '99999999-8888-7777-6666-555555555555';
      var nativeFreezeDepth = 0;
      var readHitFrozenError = false;
      var orphansPurged = false;
      final storage = <String, String>{
        'library_state.json': _encodeLibrarySnapshot(albums: const <AlbumModel>[]),
        'memories_state.json': jsonEncode(<String, dynamic>{
          'schemaVersion': 3,
          'hearts': <String, int>{'restored_p1': 7},
          'whispers': <String, dynamic>{},
          'hasDiscoveredFlip': true,
        }),
      };

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = _resolveStorageFileName(call.arguments);
        switch (call.method) {
          case 'enterStorageFreeze':
            nativeFreezeDepth++;
            return true;
          case 'exitStorageFreeze':
            // 模拟 Android MainActivity.freezeExecutor 独立线程池延迟释放闸门
            await Future<void>.delayed(const Duration(milliseconds: 20));
            if (nativeFreezeDepth > 0) nativeFreezeDepth--;
            return true;
          case 'readDetailed':
            // 忠实复刻 MainActivity.kt:324 storageGate.withSharedAccess 拒绝读取
            if (nativeFreezeDepth > 0) {
              readHitFrozenError = true;
              return <Object?, Object?>{
                'ok': false,
                'exists': true,
                'errorCode': 'restore_in_progress',
              };
            }
            final content = storage[fileName];
            return <Object?, Object?>{
              'ok': true,
              'exists': content != null,
              'content': content,
            };
          case 'writeDetailed':
            if (nativeFreezeDepth > 0) {
              return <Object?, Object?>{
                'ok': false,
                'errorCode': 'restore_in_progress',
              };
            }
            storage[fileName] = (call.arguments as Map)['content'] as String;
            return <Object?, Object?>{'ok': true};
          case 'runStorageHealthAudit':
            return <Object?, Object?>{
              'photoCount': 12,
              'photoBytes': 10 * 1024 * 1024,
              'motionBytes': 2 * 1024 * 1024,
              'audioCount': 1,
              'audioBytes': 1024 * 1024,
              'thumbCacheBytes': 512 * 1024,
              'vaultBytes': 0,
              'orphanCount': orphansPurged ? 0 : 2,
              'orphanBytes': orphansPurged ? 0 : 2 * 1024 * 1024,
              'reclaimedBytes': 0,
            };
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'purgeOrphanMedia') {
          orphansPurged = true;
          // 对齐 MediaImportController.kt:1293-1333, 1428-1430 修复后的完整返回
          return <Object?, Object?>{
            'photoCount': 12,
            'photoBytes': 10 * 1024 * 1024,
            'motionBytes': 2 * 1024 * 1024,
            'audioCount': 1,
            'audioBytes': 1024 * 1024,
            'thumbCacheBytes': 512 * 1024,
            'vaultBytes': 0,
            'orphanCount': 0,
            'orphanBytes': 0,
            'reclaimedBytes': 2 * 1024 * 1024,
          };
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_backupChannel, (call) async {
        switch (call.method) {
          case 'inspectBackup':
            return <Object?, Object?>{
              'status': 'ready',
              'sessionId': sessionId,
              'albumCount': 1,
              'photoCount': 1,
              'motionPhotoCount': 0,
              'whisperCount': 0,
              'customAudioCount': 0,
              'isEncrypted': false,
              'requiresPassphrase': false,
              'hasVault': false,
              'localHasVault': false,
              'schemaVersion': 3,
            };
          case 'commitRestore':
            return <Object?, Object?>{'status': 'success'};
          default:
            return null;
        }
      });

      final libraryStore = AlbumLibraryStore(
        extractPalette: _instantPalette,
        useDetailedStorage: true,
      );
      final interactionStore = MemoryInteractionStore(useDetailedStorage: true);
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });
      await libraryStore.load();
      await interactionStore.load();
      expect(interactionStore.extraHeartsFor('restored_p1'), 7);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                key: const Key('open_settings_p0_btn'),
                onPressed: () {
                  unawaited(
                    showGallerySettingsSheet(
                      ctx,
                      libraryStore: libraryStore,
                      interactionStore: interactionStore,
                      theme: theme,
                      backupService: BackupArchiveService(
                        channel: _backupChannel,
                        progressChannel: _backupProgressChannel,
                      ),
                    ),
                  );
                },
                child: const Text('打开设置'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_settings_p0_btn')));
      await _pumpFrames(tester, 350);

      await tester.tap(find.byKey(const Key('settings_restore_backup_btn')));
      await _pumpFrames(tester, 350);
      await tester.tap(find.byKey(const Key('backup_restore_confirm_btn')));
      await _pumpFrames(tester, 500);

      // 防回归正断言：先严格释闸再重载双库，0 次撞上 restore_in_progress，互动 7 次心动完整热重载！
      expect(readHitFrozenError, isFalse);
      expect(nativeFreezeDepth, 0);
      expect(interactionStore.extraHeartsFor('restored_p1'), 7);
      expect(interactionStore.lastPersistenceError, isNull);

      // ---------- B. 验证 P1 已清零：恢复成功自动收起设置面板后重新打开体检，清理孤儿保留完整统计且孤儿清零 ----------
      await tester.tap(find.byKey(const Key('open_settings_p0_btn')));
      await _pumpFrames(tester, 350);

      final auditTile = find.byKey(const Key('settings_storage_audit_tile'));
      await tester.ensureVisible(auditTile);
      await tester.tap(auditTile);
      await _pumpFrames(tester, 350);

      expect(find.byKey(const Key('storage_audit_dialog')), findsOneWidget);
      expect(find.text('照片原图（12 张）'), findsOneWidget);
      expect(find.byKey(const Key('storage_audit_purge_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('storage_audit_purge_btn')));
      await _pumpFrames(tester, 350);

      // 防回归正断言：清理后原图数完好保持 12 张，孤儿警报切换为健康文案且清理按钮消失！
      expect(find.text('照片原图（12 张）'), findsOneWidget);
      expect(find.text('图库文件索引非常健康，未发现可清理的孤儿媒体残留。'), findsOneWidget);
      expect(find.byKey(const Key('storage_audit_purge_btn')), findsNothing);
    });
  });

  group('4. 闪电筛图 <-> 双图对比联动破坏性 E2E 测试', () {
    testWidgets('4.1 相似连拍探测 -> 对比页淘汰 B -> 自动跳过不越界 -> 撤回还原 -> 淘汰 A -> 退出单次批软删', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync('v70_rt_triage_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });
      final t1Path = _writeSolidPngSync(tempDir, fileName: 't1.png');
      final t2Path = _writeSolidPngSync(tempDir, fileName: 't2.png');
      final t3Path = _writeSolidPngSync(tempDir, fileName: 't3.png');
      final t4Path = _writeSolidPngSync(tempDir, fileName: 't4.png');

      final baseTime = DateTime(2026, 5, 20, 18, 0, 0).millisecondsSinceEpoch;
      final p1 = _makePhoto(
        id: 'triage_p1',
        assetPath: t1Path,
        caption: '连拍第一帧',
        takenAtMs: baseTime,
        dHash: '0123456789abcdef',
      );
      final p2 = _makePhoto(
        id: 'triage_p2',
        assetPath: t2Path,
        caption: '连拍第二帧（相似）',
        takenAtMs: baseTime + 3000, // 3 秒连拍
        dHash: '0123456789abcdee', // 汉明距离 1 <= 10
      );
      final p3 = _makePhoto(
        id: 'triage_p3',
        assetPath: t3Path,
        caption: '远景第三帧',
        takenAtMs: baseTime + 600000,
        dHash: 'ffffffff00000000',
      );
      final p4 = _makePhoto(
        id: 'triage_p4',
        assetPath: t4Path,
        caption: '夜景第四帧',
        takenAtMs: baseTime + 1200000,
        dHash: '0000ffff0000ffff',
      );

      final album = _makeAlbum(
        albumId: 'alb_triage',
        title: '连拍筛选册',
        photos: <PhotoItem>[p1, p2, p3, p4],
      );

      final storage = <String, String>{
        'library_state.json': _encodeLibrarySnapshot(albums: <AlbumModel>[album]),
      };
      final deletedLocalPaths = <String>[];

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = _resolveStorageFileName(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          storage[fileName] = (call.arguments as Map)['content'] as String;
          return true;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'deletePhotoFile') {
          deletedLocalPaths.add((call.arguments as Map)['path'] as String);
          return true;
        }
        return null;
      });

      final libraryStore = AlbumLibraryStore(
        extractPalette: _instantPalette,
        useDetailedStorage: false,
      );
      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });
      await libraryStore.load();
      await interactionStore.load();

      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                key: const Key('enter_triage_btn'),
                onPressed: () {
                  unawaited(
                    Navigator.of(ctx).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => QuickTriagePage(
                          albumId: 'alb_triage',
                          libraryStore: libraryStore,
                          interactionStore: interactionStore,
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('进入闪电筛图'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('enter_triage_btn')));
      await _pumpFrames(tester, 400);

      // Step 1：首张 p1 应探测到连拍相似照 p2 并显示对比胶囊
      expect(find.byKey(const ValueKey<String>('triage_card_triage_p1_0')), findsOneWidget);
      expect(find.byKey(const Key('triage_compare_capsule')), findsOneWidget);

      // Step 2：点击对比胶囊进入 PhotoComparePage，点击淘汰 B（p2）
      await tester.tap(find.byKey(const Key('triage_compare_capsule')));
      await _pumpFrames(tester, 700);
      expect(find.byType(PhotoComparePage), findsOneWidget);

      await tester.tap(find.byKey(const Key('compare_eliminate_b_btn')));
      await _pumpFrames(tester, 700);

      // 返回 QuickTriagePage：停在 p1，索引未越界，胶囊已消失，待删为 1，顶栏总数精准扣除预淘汰数（1 / 3）
      expect(find.byType(PhotoComparePage), findsNothing);
      expect(find.byKey(const ValueKey<String>('triage_card_triage_p1_0')), findsOneWidget);
      expect(find.byKey(const Key('triage_compare_capsule')), findsNothing);
      expect(find.text('待删 1'), findsOneWidget);
      expect(find.text('闪电筛图 · 1 / 3'), findsOneWidget);

      // Step 3：点击「保留」p1 -> 必须自动跳过已预淘汰的 p2 直接展示 p3（绝不重复展示 p2）
      await tester.tap(find.byKey(const Key('triage_keep_btn')));
      await _pumpFrames(tester, 500);
      expect(find.byKey(const ValueKey<String>('triage_card_triage_p3_2')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('triage_card_triage_p2_1')), findsNothing);

      // Step 4：连续点击两次「撤回」-> 先回退 p1 保留，再撤回对比页对 p2 的预淘汰
      await tester.tap(find.byKey(const Key('triage_undo_btn')));
      await _pumpFrames(tester, 400);
      expect(find.byKey(const ValueKey<String>('triage_card_triage_p1_0')), findsOneWidget);
      expect(find.text('待删 1'), findsOneWidget);

      await tester.tap(find.byKey(const Key('triage_undo_btn')));
      await _pumpFrames(tester, 400);
      expect(find.byKey(const ValueKey<String>('triage_card_triage_p1_0')), findsOneWidget);
      expect(find.byKey(const Key('triage_compare_capsule')), findsOneWidget);
      expect(find.byKey(const Key('triage_pending_trash_chip')), findsNothing);

      // Step 5：再次进入对比页，本次淘汰 A（当前 p1）-> 返回后自动推进到 p2，索引不越界
      await tester.tap(find.byKey(const Key('triage_compare_capsule')));
      await _pumpFrames(tester, 700);
      await tester.tap(find.byKey(const Key('compare_eliminate_a_btn')));
      await _pumpFrames(tester, 700);

      expect(find.byKey(const ValueKey<String>('triage_card_triage_p2_1')), findsOneWidget);
      expect(find.text('待删 1'), findsOneWidget);

      // 筛图期间零落盘删除校验：此时原相册仍有全部 4 张且回收站为空
      expect(libraryStore.albumById('alb_triage')!.photos, hasLength(4));
      expect(libraryStore.trashItems, isEmpty);

      // Step 6：点击关闭 -> 确认底单把仅剩的待删项 p1 一次性送入回收站
      await tester.tap(find.byKey(const Key('triage_close_btn')));
      await _pumpFrames(tester, 450);
      expect(find.byKey(const Key('triage_exit_confirm_sheet')), findsOneWidget);
      expect(find.text('移入 30 天回收站（1 张）'), findsOneWidget);

      await tester.tap(find.byKey(const Key('triage_confirm_trash_btn')));
      await _pumpFrames(tester, 700);

      expect(find.byType(QuickTriagePage), findsNothing);
      final remainingIds = libraryStore
          .albumById('alb_triage')!
          .photos
          .map((p) => p.id)
          .toList();
      expect(remainingIds, <String>['triage_p2', 'triage_p3', 'triage_p4']);
      expect(libraryStore.trashItems, hasLength(1));
      expect(libraryStore.trashItems.single.photo?.id, 'triage_p1');
      expect(deletedLocalPaths, isEmpty);
    });
  });
}
