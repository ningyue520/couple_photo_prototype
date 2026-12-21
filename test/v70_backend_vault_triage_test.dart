import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/trash_item_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/photo_compare_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/quick_triage_page.dart';
import 'package:couple_photo_prototype/pages/trash_bin_page.dart';
import 'package:couple_photo_prototype/pages/vault_gate_page.dart';
import 'package:couple_photo_prototype/pages/vault_home_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:couple_photo_prototype/services/burst_similarity_helper.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/motion_player_service.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);
const MethodChannel _backupChannel = MethodChannel(
  'couple_photo_prototype/backup',
);
const EventChannel _backupProgressChannel = EventChannel(
  'couple_photo_prototype/backup_progress',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const EventChannel _tiltChannel = EventChannel('couple_photo_prototype/tilt');
const MethodChannel _motionPlayerChannel = MethodChannel(
  'couple_photo_prototype/motion_player',
);
const EventChannel _motionPlayerEventChannel = EventChannel(
  'couple_photo_prototype/motion_player_events',
);

/// 合法 2 帧 1x1 GIF89a 字节（纯同步常量，解码零依赖）。
final Uint8List _kSampleGifBytes = Uint8List.fromList(<int>[
  0x47, 0x49, 0x46, 0x38, 0x39, 0x61, // GIF89a
  0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00, // 1x1, GCT
  0xFF, 0x88, 0x66, 0x33, 0x66, 0x99, // 2 colors
  0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
  0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  0x02, 0x02, 0x44, 0x01, 0x00,
  0x3B,
]);

Uint8List? _cachedSamplePngBytes;

Future<Uint8List> _samplePngBytes() async {
  if (_cachedSamplePngBytes != null) return _cachedSamplePngBytes!;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(const Color(0xFF4A6FA5), BlendMode.src);
  final image = await recorder.endRecording().toImage(32, 32);
  final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  _cachedSamplePngBytes = data.buffer.asUint8List();
  return _cachedSamplePngBytes!;
}

Future<String> _createTempPhotoFile(
  Directory dir,
  String name, {
  bool asPng = true,
}) async {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  final bytes = asPng ? await _samplePngBytes() : _kSampleGifBytes;
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

Future<String> _createTempDummyFile(Directory dir, String name) async {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  await file.writeAsBytes(utf8.encode('dummy-media-$name'), flush: true);
  return file.path;
}

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#233042',
      secondaryHex: '#2D2537',
      highlightHex: '#C5D5E8',
      isLight: false,
    );

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 420]) async {
  await tester.pump();
  const step = Duration(milliseconds: 50);
  final count = (totalMs / 50).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

/// 统一仿真原生存储（支持 `read/write` 与 `readDetailed/writeDetailed` + `enterStorageFreeze/exitStorageFreeze` 闸门语义）。
class _FakeNativeStorage {
  _FakeNativeMedia? mediaDelegate;
  final Map<String, String> files = <String, String>{};
  final List<String> callLog = <String>[];
  int freezeDepth = 0;
  bool failNextWrite = false;
  String writeErrorCode = 'disk_full';

  bool get isFrozen => freezeDepth > 0;

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_storageChannel, _handleCall);
  }

  Future<Object?> _handleCall(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<Object?, Object?>.from(call.arguments as Map)
        : const <Object?, Object?>{};
    final fileName = (args['fileName'] as String?) ?? 'memories_state.json';
    callLog.add(
      call.method == 'enterStorageFreeze' || call.method == 'exitStorageFreeze'
          ? call.method
          : '${call.method}:$fileName',
    );

    switch (call.method) {
      case 'enterStorageFreeze':
        freezeDepth++;
        return true;
      case 'exitStorageFreeze':
        if (freezeDepth > 0) freezeDepth--;
        return true;
      case 'read':
        if (isFrozen) {
          throw PlatformException(code: 'restore_in_progress');
        }
        return files[fileName];
      case 'readDetailed':
        if (isFrozen) {
          return <String, Object?>{
            'ok': false,
            'errorCode': 'restore_in_progress',
            'recoveredFromBackup': false,
          };
        }
        final content = files[fileName];
        return <String, Object?>{
          'ok': true,
          'exists': content != null,
          'content': ?content,
          'recoveredFromBackup': false,
        };
      case 'write':
        if (isFrozen) return false;
        if (failNextWrite) {
          failNextWrite = false;
          return false;
        }
        files[fileName] = args['content'] as String;
        return true;
      case 'writeDetailed':
        if (isFrozen) {
          return <String, Object?>{
            'ok': false,
            'errorCode': 'restore_in_progress',
          };
        }
        if (failNextWrite) {
          failNextWrite = false;
          return <String, Object?>{
            'ok': false,
            'errorCode': writeErrorCode,
          };
        }
        files[fileName] = args['content'] as String;
        return <String, Object?>{'ok': true};
      case 'runStorageHealthAudit':
      case 'getDeviceMemoryTier':
        if (mediaDelegate != null) {
          return mediaDelegate!._handleCall(call);
        }
        throw MissingPluginException('Unhandled storage method: ${call.method}');
      default:
        throw MissingPluginException('Unhandled storage method: ${call.method}');
    }
  }
}

/// 统一仿真原生媒体通道（记录删图、体检与孤儿清理调用）。
class _FakeNativeMedia {
  final List<String> deletedPaths = <String>[];
  final List<Map<String, Object?>> auditCalls = <Map<String, Object?>>[];
  final List<Map<String, Object?>> purgeCalls = <Map<String, Object?>>[];
  Map<String, Object?> auditResponse = <String, Object?>{
    'orphanCount': 2,
    'orphanBytes': 4096,
    'reclaimedBytes': 0,
    'photoCount': 12,
    'photoBytes': 24 * 1024 * 1024,
    'motionBytes': 6 * 1024 * 1024,
    'audioCount': 2,
    'audioBytes': 3 * 1024 * 1024,
    'thumbCacheBytes': 512 * 1024,
    'vaultBytes': 2 * 1024 * 1024,
  };
  Map<String, Object?> purgeResponse = <String, Object?>{
    'orphanCount': 2,
    'orphanBytes': 4096,
    'reclaimedBytes': 4096,
  };

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_mediaChannel, _handleCall);
  }

  Future<Object?> _handleCall(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(
            (call.arguments as Map).map((k, v) => MapEntry(k.toString(), v)),
          )
        : const <String, Object?>{};
    switch (call.method) {
      case 'deletePhotoFile':
        final path = args['path'] as String?;
        if (path != null && path.isNotEmpty) {
          deletedPaths.add(path);
        }
        return true;
      case 'runStorageHealthAudit':
        auditCalls.add(args);
        return auditResponse;
      case 'purgeOrphanMedia':
        purgeCalls.add(args);
        return purgeResponse;
      case 'getDeviceMemoryTier':
        return <String, Object?>{'tier': 'high', 'memoryClassMb': 512};
      case 'listPendingImports':
      case 'getPendingImportFiles':
        return const <Object?>[];
      default:
        throw MissingPluginException('Unhandled storage method: ${call.method}');
    }
  }
}

/// 仿真原生隐私暗室（支持双密码、错误冷却、分舱状态读写、加解密记录、防截屏与延迟读取）。
class _FakeNativeVault {
  bool initialized = false;
  bool unlocked = false;
  String mode = 'none';
  String primaryPin = '';
  String? decoyPin;
  bool biometricAvailable = true;
  bool biometricEnabled = false;
  bool screenSecureEnabled = false;
  int failedAttempts = 0;
  int lockoutRemainingMs = 0;

  final Map<String, String> stateJsonByMode = <String, String>{};
  final Map<String, Uint8List> mediaBytesByFile = <String, Uint8List>{};
  final List<String> deletedVaultFiles = <String>[];
  final List<Map<String, Object?>> encryptCalls = <Map<String, Object?>>[];
  final List<Map<String, Object?>> decryptCalls = <Map<String, Object?>>[];
  final List<bool> screenSecureCalls = <bool>[];
  int lockCalls = 0;
  int _seq = 1;

  Completer<String?>? pendingReadVaultStateCompleter;
  Uint8List defaultImageBytes = _kSampleGifBytes;

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_vaultChannel, _handleCall);
  }

  Map<String, Object?> _statusMap() => <String, Object?>{
    'initialized': initialized,
    'unlocked': unlocked,
    'mode': unlocked ? mode : 'none',
    'biometricAvailable': biometricAvailable,
    'biometricEnabled': biometricEnabled,
    'screenSecureEnabled': screenSecureEnabled,
    'lockoutRemainingMs': lockoutRemainingMs,
    'failedAttempts': failedAttempts,
  };

  Future<Object?> _handleCall(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(
            (call.arguments as Map).map((k, v) => MapEntry(k.toString(), v)),
          )
        : const <String, Object?>{};
    switch (call.method) {
      case 'getVaultStatus':
        return _statusMap();
      case 'setupVault':
        final p = (args['primaryPin'] as String?) ?? '';
        final d = args['decoyPin'] as String?;
        if (d != null && d == p) {
          throw PlatformException(code: 'same_pin_not_allowed');
        }
        primaryPin = p;
        decoyPin = d;
        biometricEnabled = args['enableBiometric'] == true;
        initialized = true;
        unlocked = true;
        mode = 'primary';
        failedAttempts = 0;
        lockoutRemainingMs = 0;
        return _statusMap();
      case 'changePins':
        final cur = (args['currentPrimaryPin'] as String?) ?? '';
        final nextP = (args['newPrimaryPin'] as String?) ?? '';
        final nextD = args['newDecoyPin'] as String?;
        if (cur != primaryPin) {
          throw PlatformException(code: 'wrong_pin');
        }
        if (nextD != null && nextD.isNotEmpty && nextD == nextP) {
          throw PlatformException(code: 'same_pin_not_allowed');
        }
        primaryPin = nextP;
        decoyPin = (nextD == null || nextD.isEmpty) ? null : nextD;
        return _statusMap();
      case 'unlockWithPin':
        if (lockoutRemainingMs > 0) {
          throw PlatformException(
            code: 'vault_locked_cooldown',
            details: <String, Object?>{
              'lockoutRemainingMs': lockoutRemainingMs,
              'failedAttempts': failedAttempts,
            },
          );
        }
        final pin = (args['pin'] as String?) ?? '';
        if (pin == primaryPin && primaryPin.isNotEmpty) {
          unlocked = true;
          mode = 'primary';
          failedAttempts = 0;
          lockoutRemainingMs = 0;
          return _statusMap();
        }
        if (decoyPin != null && decoyPin!.isNotEmpty && pin == decoyPin) {
          unlocked = true;
          mode = 'decoy';
          failedAttempts = 0;
          lockoutRemainingMs = 0;
          return _statusMap();
        }
        failedAttempts++;
        if (failedAttempts >= 5) {
          lockoutRemainingMs = 30000;
          throw PlatformException(
            code: 'vault_locked_cooldown',
            details: <String, Object?>{
              'lockoutRemainingMs': lockoutRemainingMs,
              'failedAttempts': failedAttempts,
            },
          );
        }
        throw PlatformException(
          code: 'wrong_pin',
          details: <String, Object?>{
            'failedAttempts': failedAttempts,
            'remainingAttempts': 5 - failedAttempts,
          },
        );
      case 'lockVault':
        lockCalls++;
        unlocked = false;
        mode = 'none';
        return _statusMap();
      case 'setScreenSecure':
        screenSecureEnabled = args['enabled'] == true;
        screenSecureCalls.add(screenSecureEnabled);
        return _statusMap();
      case 'setBiometricEnabled':
        biometricEnabled = args['enabled'] == true;
        return _statusMap();
      case 'readVaultState':
        if (!unlocked) {
          throw PlatformException(code: 'vault_locked');
        }
        if (pendingReadVaultStateCompleter != null) {
          final c = pendingReadVaultStateCompleter!;
          pendingReadVaultStateCompleter = null;
          return c.future;
        }
        return stateJsonByMode[mode];
      case 'writeVaultState':
        if (!unlocked) {
          throw PlatformException(code: 'vault_locked');
        }
        stateJsonByMode[mode] = (args['json'] as String?) ?? '';
        return true;
      case 'encryptFileIntoVault':
        if (!unlocked) {
          throw PlatformException(code: 'vault_locked');
        }
        encryptCalls.add(args);
        final fileName = 'vm_${_seq++}.wyvm';
        mediaBytesByFile[fileName] = defaultImageBytes;
        return <String, Object?>{
          'vaultFileName': fileName,
          'fileSizeBytes': 1024,
        };
      case 'decryptFileFromVault':
        if (!unlocked) {
          throw PlatformException(code: 'vault_locked');
        }
        decryptCalls.add(args);
        final targetDir = (args['targetDir'] as String?) ?? 'user_photos';
        final targetExt = (args['targetExtension'] as String?) ?? 'photo';
        final restoredPath =
            '/data/user/0/app/files/$targetDir/restored_${_seq++}.$targetExt';
        return <String, Object?>{
          'restoredPath': restoredPath,
          'fileSizeBytes': 1024,
        };
      case 'deleteVaultMedia':
        final name = args['vaultFileName'] as String?;
        if (name != null) {
          deletedVaultFiles.add(name);
          mediaBytesByFile.remove(name);
        }
        return true;
      case 'readVaultImageBytes':
        if (!unlocked) {
          throw PlatformException(code: 'vault_locked');
        }
        final name = args['vaultFileName'] as String?;
        return mediaBytesByFile[name] ?? defaultImageBytes;
      default:
        throw MissingPluginException('Unhandled storage method: ${call.method}');
    }
  }
}

void _installPassiveChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
  messenger.setMockStreamHandler(
    _motionPlayerEventChannel,
    MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
  );
  messenger.setMockStreamHandler(
    _tiltChannel,
    MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
  );
  messenger.setMockStreamHandler(
    _backupProgressChannel,
    MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
  );
}

void _clearAllMockChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in <MethodChannel>[
    _storageChannel,
    _mediaChannel,
    _vaultChannel,
    _backupChannel,
    _hapticsChannel,
    _soundChannel,
    _wakelockChannel,
    _motionPlayerChannel,
  ]) {
    messenger.setMockMethodCallHandler(ch, null);
  }
  messenger.setMockStreamHandler(_tiltChannel, null);
  messenger.setMockStreamHandler(_backupProgressChannel, null);
  messenger.setMockStreamHandler(_motionPlayerEventChannel, null);
}

PhotoItem _makePhoto({
  required String id,
  required String assetPath,
  String caption = '记忆瞬间',
  String dateLabel = '2026.05.20',
  String timeLabel = '18:30',
  String aspectHint = 'portrait',
  int? takenAtMs,
  int? capturedAtEpochMs,
  String? dHash,
  String? sha256,
  int? fileSizeBytes = 204800,
  String? mediaType,
  String? motionVideoPath,
  int? motionDurationMs,
  bool? hasMotionAudio,
  int? motionWidth,
  int? motionHeight,
  int? motionRotation,
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: timeLabel,
    caption: caption,
    aspectHint: aspectHint,
    location: '海边木栈道',
    weatherTag: '微风晴',
    exifTag: '35mm · f/1.8',
    initialHearts: 1,
    dateLabel: dateLabel,
    takenAtMs: takenAtMs,
    capturedAtEpochMs: capturedAtEpochMs ?? takenAtMs,
    dHash: dHash,
    sha256: sha256,
    fileSizeBytes: fileSizeBytes,
    mediaType: mediaType,
    motionVideoPath: motionVideoPath,
    motionDurationMs: motionDurationMs,
    hasMotionAudio: hasMotionAudio,
    motionWidth: motionWidth,
    motionHeight: motionHeight,
    motionRotation: motionRotation,
  );
}

AlbumModel _makeAlbum({
  required String id,
  required String title,
  required List<PhotoItem> photos,
  String category = '旅行',
  String? bgmPath,
  String? bgmTitle,
}) {
  return AlbumModel(
    albumId: id,
    title: title,
    date: '2026.05',
    subtitle: '光影收藏',
    coupleLabel: '我们',
    coverPhotoId: photos.isNotEmpty ? photos.first.id : '',
    closingLine: '每一次按下快门，都是把当下留给未来。',
    category: category,
    photos: photos,
    bgmPath: bgmPath,
    bgmTitle: bgmTitle,
  );
}

Widget _wrapApp({
  required Widget home,
  VaultStore? vaultStore,
  Size surfaceSize = const Size(390, 844),
  bool disableAnimations = false,
}) {
  Widget app = MaterialApp(
    theme: AppTheme.buildTheme(),
    home: home,
  );
  if (vaultStore != null) {
    app = VaultScope(notifier: vaultStore, child: app);
  }
  return MediaQuery(
    data: MediaQueryData(
      size: surfaceSize,
      devicePixelRatio: 2.0,
      disableAnimations: disableAnimations,
    ),
    child: app,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _FakeNativeStorage fakeStorage;
  late _FakeNativeMedia fakeMedia;
  late _FakeNativeVault fakeVault;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('v70_acceptance_');
    fakeMedia = _FakeNativeMedia()..install();
    fakeStorage = _FakeNativeStorage()
      ..mediaDelegate = fakeMedia
      ..install();
    fakeVault = _FakeNativeVault()..install();
    _installPassiveChannels();
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
  });

  tearDown(() async {
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
    _clearAllMockChannels();
    if (tempDir.existsSync()) {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  // =========================================================================
  // Group 1: V7.0 后端核心与 #108 P0/P1/P2 修复回归
  // =========================================================================
  group('Group 1: V7.0 后端核心与 P0/P1/P2 修复回归', () {
    test('P0-1 排他冻结协议：防抖写盘被冻结截断，reloadFromDisk 先释放原生冻结再读新盘', () async {
      final photoOld = _makePhoto(
        id: 'p_old',
        assetPath: '/data/user/0/app/files/user_photos/old.photo',
      );
      final photoNew = _makePhoto(
        id: 'p_new',
        assetPath: '/data/user/0/app/files/user_photos/new.photo',
        caption: '恢复后的全新画册',
      );

      final store = AlbumLibraryStore(
        useDetailedStorage: true,
        extractPalette: _stubPalette,
      );
      await store.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_old',
          title: '旧画册',
          photos: <PhotoItem>[photoOld],
        ),
      );
      await store.flushChanges();
      fakeStorage.callLog.clear();

      // 触发未落盘修改（挂起防抖计时器）
      store.updateAlbum(albumId: 'alb_old', title: '旧画册修改待写');
      expect(store.isStorageFrozen, isFalse);

      // 1. 进入排他冻结：取消防抖，原生 freezeDepth 变为 1
      await store.beginExclusiveStorageFreeze();
      expect(store.isStorageFrozen, isTrue);
      expect(fakeStorage.freezeDepth, 1);

      // 重复调用应幂等，不重复递增原生 freezeDepth
      await store.beginExclusiveStorageFreeze();
      expect(fakeStorage.freezeDepth, 1);

      // 冻结期内尝试写盘不应发出任何 writeDetailed
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        fakeStorage.callLog.where((e) => e.startsWith('writeDetailed')),
        isEmpty,
      );

      // 2. 模拟 commitRestore 原子替换磁盘 JSON
      final restoredJson = jsonEncode(<String, dynamic>{
        'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
        'albums': <Map<String, dynamic>>[
          _makeAlbum(
            id: 'alb_restored',
            title: '新恢复画册',
            photos: <PhotoItem>[photoNew],
          ).toJson(),
        ],
        'categories': <String>['旅行'],
      });
      fakeStorage.files['library_state.json'] = restoredJson;

      // 3. reloadFromDisk() 必须先释放原生 exitStorageFreeze 再执行 readDetailed
      await store.reloadFromDisk();
      expect(fakeStorage.freezeDepth, 0);
      expect(store.isStorageFrozen, isFalse);
      expect(store.albums.length, 1);
      expect(store.albums.first.albumId, 'alb_restored');
      expect(store.albums.first.title, '新恢复画册');

      final exitIdx = fakeStorage.callLog.indexOf('exitStorageFreeze');
      final readIdx = fakeStorage.callLog.indexOf(
        'readDetailed:library_state.json',
      );
      expect(exitIdx, greaterThanOrEqualTo(0));
      expect(readIdx, greaterThan(exitIdx));

      // 4. finally 调用 endExclusiveStorageFreeze() 应幂等且不重复触发原生解锁
      final logLenBefore = fakeStorage.callLog.length;
      await store.endExclusiveStorageFreeze();
      expect(fakeStorage.callLog.length, logLenBefore);
      expect(fakeStorage.freezeDepth, 0);

      // 5. 恢复完成后新修改可以正常写盘
      store.updateAlbum(albumId: 'alb_restored', title: '恢复后再编辑');
      await store.flushChanges();
      expect(
        fakeStorage.callLog.where(
          (e) => e == 'writeDetailed:library_state.json',
        ),
        isNotEmpty,
      );
      store.dispose();
    });

    test('P0-4 暗室转移落盘失败保护：移入与移出写盘失败时回滚内存且绝不删除源文件或密文', () async {
      final photoPath = await _createTempPhotoFile(tempDir, 'secret.photo');
      final photo = _makePhoto(id: 'p_sec', assetPath: photoPath);

      final libraryStore = AlbumLibraryStore(
        useDetailedStorage: true,
        extractPalette: _stubPalette,
      );
      final interactionStore = MemoryInteractionStore(useDetailedStorage: true);
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_sec',
          title: '私密候选',
          photos: <PhotoItem>[photo],
        ),
      );
      await interactionStore.load();
      await libraryStore.flushChanges();

      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      await vaultStore.setupVault(primaryPin: '1234');

      // 场景 A：移入暗室时公开库 writeDetailed 失败（disk_full）
      fakeStorage.failNextWrite = true;
      fakeStorage.writeErrorCode = 'disk_full';
      await expectLater(
        () => vaultStore.movePhotosToVault(
          libraryStore: libraryStore,
          interactionStore: interactionStore,
          sourceAlbumId: 'alb_sec',
          photoIds: <String>['p_sec'],
        ),
        throwsA(anything),
      );

      // 公开照片回滚保留，原图明文绝未被删除，暗室密文被回滚销毁且索引为空
      expect(libraryStore.albumById('alb_sec')?.photos.length, 1);
      expect(fakeMedia.deletedPaths, isEmpty);
      expect(vaultStore.items, isEmpty);
      expect(fakeVault.deletedVaultFiles, isNotEmpty);

      // 场景 B：正常移入后再模拟移出时公开库落盘失败
      fakeVault.deletedVaultFiles.clear();
      final moved = await vaultStore.movePhotosToVault(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        sourceAlbumId: 'alb_sec',
        photoIds: <String>['p_sec'],
      );
      expect(moved.length, 1);
      expect(vaultStore.items.length, 1);

      fakeStorage.failNextWrite = true;
      fakeStorage.writeErrorCode = 'disk_full';
      await expectLater(
        () => vaultStore.restorePhotosFromVault(
          libraryStore: libraryStore,
          interactionStore: interactionStore,
          vaultItemIds: <String>['p_sec'],
        ),
        throwsA(anything),
      );

      // 移出写盘失败时：暗室条目与 .wyvm 密文完整保留，绝不删暗室密文！
      expect(vaultStore.items.length, 1);
      expect(fakeVault.deletedVaultFiles, isEmpty);

      vaultStore.dispose();
      libraryStore.dispose();
      interactionStore.dispose();
    });

    test('P1-9 V3–V6.2 老 JSON 零报错升级、真实日期零篡改、今日胶囊缓存命中与 revision 精准失效', () async {
      // 模拟 V3–V6.2 旧版档案：无 trashItems/sha256/dHash/capturedAtEpochMs/fileSizeBytes，含真实日期 2026.09.19
      final takenMs = DateTime(2026, 9, 19, 17, 20).millisecondsSinceEpoch;
      final legacyJson = jsonEncode(<String, dynamic>{
        'schemaVersion': 3,
        'albums': <Map<String, dynamic>>[
          <String, dynamic>{
            'albumId': 'alb_legacy',
            'title': '旧版海边相册',
            'date': '2026.09',
            'subtitle': '2026 秋',
            'category': '旅行',
            'coverPhotoId': 'legacy_p1',
            'coupleLabel': '我们',
            'closingLine': '旧版回忆',
            'photos': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'legacy_p1',
                'assetPath': '/data/user/0/app/files/user_photos/legacy_p1.photo',
                'timeLabel': '17:20',
                'caption': '秋日日落一',
                'aspectHint': 'portrait',
                'location': '鼓浪屿',
                'weatherTag': '晴',
                'exifTag': '35mm',
                'initialHearts': 2,
                'dateLabel': '2026.09.19',
                'takenAtMs': takenMs,
                'takenTimeSource': 'exif',
              },
              <String, dynamic>{
                'id': 'legacy_p1b',
                'assetPath': '/data/user/0/app/files/user_photos/legacy_p1b.photo',
                'timeLabel': '17:35',
                'caption': '秋日日落二',
                'aspectHint': 'portrait',
                'location': '鼓浪屿',
                'weatherTag': '晴',
                'exifTag': '35mm',
                'initialHearts': 1,
                'dateLabel': '2026.09.19',
                'takenAtMs': takenMs + 60000,
                'takenTimeSource': 'exif',
              },
              <String, dynamic>{
                'id': 'legacy_p2_unmodified_date',
                'assetPath': '/data/user/0/app/files/user_photos/legacy_p2.photo',
                'timeLabel': '18:05',
                'caption': '旧版无 takenAtMs 保持真实日期',
                'aspectHint': 'portrait',
                'location': '鼓浪屿',
                'weatherTag': '晴',
                'exifTag': '35mm',
                'initialHearts': 1,
                'dateLabel': '2026.09.19',
              },
            ],
          },
        ],
        'categories': <String>['旅行'],
      });
      fakeStorage.files['library_state.json'] = legacyJson;

      final libraryStore = AlbumLibraryStore(
        useDetailedStorage: true,
        extractPalette: _stubPalette,
      );
      final interactionStore = MemoryInteractionStore(useDetailedStorage: true);
      await libraryStore.load();
      await interactionStore.load();

      expect(libraryStore.albums.length, 1);
      final loadedPhoto = libraryStore.albums.first.photos.first;
      expect(loadedPhoto.dateLabel, '2026.09.19');
      expect(libraryStore.albums.first.photos[2].dateLabel, '2026.09.19');
      expect(libraryStore.trashItems, isEmpty);

      // 设置情侣纪念日为 2026.05.20，在 2027.05.20（1 周年里程碑日且非往年今日）触发里程碑精选计算
      libraryStore.updateCoupleProfile(anniversaryDate: '2026.05.20');

      // 连续两次以相同 interactionRevision 调用 resolveTodayCapsule -> 第 2 次命中缓存
      final targetDate = DateTime(2027, 5, 20);
      var heartCallbacks = 0;
      int heartFn(PhotoItem p) {
        heartCallbacks++;
        return interactionStore.heartCountFor(p);
      }

      final c1 = libraryStore.resolveTodayCapsule(
        now: targetDate,
        heartCountFor: heartFn,
        whisperCountFor: (p) => interactionStore.whispersFor(p).length,
        interactionRevision: interactionStore.revision,
      );
      expect(c1, isNotNull);
      final callsAfterFirst = heartCallbacks;
      expect(callsAfterFirst, greaterThan(0));

      final c2 = libraryStore.resolveTodayCapsule(
        now: targetDate,
        heartCountFor: heartFn,
        whisperCountFor: (p) => interactionStore.whispersFor(p).length,
        interactionRevision: interactionStore.revision,
      );
      expect(identical(c1, c2), isTrue);
      expect(heartCallbacks, callsAfterFirst);

      // 互动变化 -> revision 递增 -> 胶囊缓存自动失效重算
      final revBefore = interactionStore.revision;
      interactionStore.addHeart('legacy_p1');
      expect(interactionStore.revision, greaterThan(revBefore));

      final c3 = libraryStore.resolveTodayCapsule(
        now: targetDate,
        heartCountFor: heartFn,
        whisperCountFor: (p) => interactionStore.whispersFor(p).length,
        interactionRevision: interactionStore.revision,
      );
      expect(c3, isNotNull);
      expect(heartCallbacks, greaterThan(callsAfterFirst));

      libraryStore.dispose();
      interactionStore.dispose();
    });

    testWidgets('P1-8 MotionPlayerEvent.pausedByLifecycle 解析、prepare 透传尺寸旋转角与 PhotoViewerPage 复位', (
      tester,
    ) async {
      // 1. 事件协议单元测试
      final lifecycleEvent = MotionPlayerEvent.fromEvent(<String, Object?>{
        'textureId': 42,
        'type': 'paused_by_lifecycle',
      });
      expect(lifecycleEvent, isNotNull);
      expect(lifecycleEvent!.type, MotionPlayerEventType.completed);
      expect(lifecycleEvent.pausedByLifecycle, isTrue);

      // 2. PhotoViewerPage 实况透传与生命周期暂停复位
      final imgPath = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'live_cover.photo'),
      );
      final videoPath = await tester.runAsync(
        () => _createTempDummyFile(tempDir, 'live_cover.motion.mp4'),
      );
      final livePhoto = _makePhoto(
        id: 'p_live_rot',
        assetPath: imgPath!,
        mediaType: PhotoMediaType.motionPhoto.storageValue,
        motionVideoPath: videoPath!,
        motionDurationMs: 2400,
        hasMotionAudio: true,
        motionWidth: 1920,
        motionHeight: 1080,
        motionRotation: 90,
      );
      final album = _makeAlbum(
        id: 'alb_live',
        title: '实况画册',
        photos: <PhotoItem>[livePhoto],
      );

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();

      Map<Object?, Object?>? capturedPrepareArgs;
      final disposedTextureIds = <int>[];
      MockStreamHandlerEventSink? motionSink;

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
        switch (call.method) {
          case 'prepare':
            capturedPrepareArgs = Map<Object?, Object?>.from(
              call.arguments as Map,
            );
            return <String, Object?>{
              'textureId': 7,
              'width': 1080,
              'height': 1920,
              'durationMs': 2400,
            };
          case 'play':
            return true;
          case 'dispose':
            final tid = (call.arguments as Map)['textureId'] as int;
            disposedTextureIds.add(tid);
            return null;
          default:
            return null;
        }
      });
      messenger.setMockStreamHandler(
        _motionPlayerEventChannel,
        MockStreamHandler.inline(
          onListen: (_, sink) {
            motionSink = sink;
          },
          onCancel: (_) {
            motionSink = null;
          },
        ),
      );

      await tester.pumpWidget(
        _wrapApp(
          home: PhotoViewerPage(
            entries: <LibraryPhotoEntry>[
              LibraryPhotoEntry(album: album, photo: livePhoto),
            ],
            initialIndex: 0,
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      await _pumpFrames(tester, 500);

      // 校验 prepare 透传了 motionWidth/motionHeight/motionRotation
      expect(capturedPrepareArgs, isNotNull);
      expect(capturedPrepareArgs!['motionWidth'], 1920);
      expect(capturedPrepareArgs!['motionHeight'], 1080);
      expect(capturedPrepareArgs!['motionRotation'], 90);

      // 推送 first_frame -> 展示 Texture
      motionSink?.success(<String, Object?>{
        'textureId': 7,
        'type': 'first_frame',
        'width': 1080,
        'height': 1920,
      });
      await _pumpFrames(tester, 250);
      expect(find.byType(Texture), findsOneWidget);

      // 推送 paused_by_lifecycle -> 立刻停播回静帧并释放纹理
      motionSink?.success(<String, Object?>{
        'textureId': 7,
        'type': 'paused_by_lifecycle',
      });
      await _pumpFrames(tester, 300);
      expect(find.byType(Texture), findsNothing);
      expect(disposedTextureIds, contains(7));

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      libraryStore.dispose();
      interactionStore.dispose();
    });

    test('BurstSimilarityHelper 64-bit dHash 汉明距离、15s 时间窗与连拍分组边界验证', () {
      expect(
        BurstSimilarityHelper.hammingDistance(
          '0000000000000000',
          '0000000000000000',
        ),
        0,
      );
      // 0x03FF 有 10 个 1；0x07FF 有 11 个 1
      expect(
        BurstSimilarityHelper.hammingDistance(
          '0x0000000000000000',
          '00000000000003ff',
        ),
        10,
      );
      expect(
        BurstSimilarityHelper.hammingDistance(
          '0000000000000000',
          '00000000000007ff',
        ),
        11,
      );
      expect(BurstSimilarityHelper.hammingDistance('bad', '0000'), isNull);

      final baseTs = DateTime(2026, 6, 1, 12, 0, 0).millisecondsSinceEpoch;
      final p1 = _makePhoto(
        id: 'b1',
        assetPath: 'a.photo',
        takenAtMs: baseTs,
        dHash: '0000000000000000',
      );
      final p2SameHash = _makePhoto(
        id: 'b2',
        assetPath: 'b.photo',
        takenAtMs: baseTs + 60000, // 超过 15s，但 dHash 距离 = 10 命中
        dHash: '00000000000003ff',
      );
      final p3TimeHit = _makePhoto(
        id: 'b3',
        assetPath: 'c.photo',
        takenAtMs: baseTs + 15000, // 恰好 15s 命中
        dHash: 'ffffffffffffffff',
      );
      final p4Miss = _makePhoto(
        id: 'b4',
        assetPath: 'd.photo',
        takenAtMs: baseTs + 15001, // 15001ms 且 dHash 距离 = 11 不命中
        dHash: '00000000000007ff',
      );

      expect(BurstSimilarityHelper.arePhotosSimilar(p1, p1), isFalse);
      expect(BurstSimilarityHelper.arePhotosSimilar(p1, p2SameHash), isTrue);
      expect(BurstSimilarityHelper.arePhotosSimilar(p1, p3TimeHit), isTrue);
      expect(BurstSimilarityHelper.arePhotosSimilar(p1, p4Miss), isFalse);

      // findSimilarCandidate 优先最小 dHash 汉明距离
      final pCloserHash = _makePhoto(
        id: 'b5',
        assetPath: 'e.photo',
        takenAtMs: baseTs + 90000,
        dHash: '0000000000000003', // 距离 = 2
      );
      final best = BurstSimilarityHelper.findSimilarCandidate(
        p1,
        <PhotoItem>[p4Miss, p3TimeHit, p2SameHash, pCloserHash],
      );
      expect(best?.id, 'b5');

      // groupBurstRuns 只保留 >= 2 的连拍簇
      final isolated = _makePhoto(
        id: 'iso',
        assetPath: 'iso.photo',
        takenAtMs: baseTs + 900000,
        dHash: 'aaaaaaaaaaaaaaaa',
      );
      final runs = BurstSimilarityHelper.groupBurstRuns(<PhotoItem>[
        p1,
        p3TimeHit,
        isolated,
      ]);
      expect(runs.length, 1);
      expect(runs.first.map((p) => p.id).toList(), <String>['b1', 'b3']);
    });

    testWidgets('P1-1 CouplePhotoApp 生命周期回归：inactive 不重锁暗室，paused 才清零上锁', (
      tester,
    ) async {
      final imgPath = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'app_life.photo'),
      );
      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_life',
          title: '生命周期测试',
          photos: <PhotoItem>[_makePhoto(id: 'pl1', assetPath: imgPath!)],
        ),
      );
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      await vaultStore.setupVault(primaryPin: '4321');
      expect(vaultStore.isUnlocked, isTrue);

      await tester.pumpWidget(
        CouplePhotoApp(
          libraryStoreOverride: libraryStore,
          vaultStoreOverride: vaultStore,
          skipIntro: true,
          maintenanceDelay: const Duration(hours: 1),
        ),
      );
      await _pumpFrames(tester, 300);

      // 模拟弹出 BiometricPrompt / 通知栏进入 inactive -> 绝不可重锁暗室
      final epochBefore = vaultStore.sessionEpoch;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _pumpFrames(tester, 150);
      expect(vaultStore.isUnlocked, isTrue);
      expect(vaultStore.sessionEpoch, epochBefore);
      expect(fakeVault.lockCalls, 0);

      // 真正进入后台 paused -> 立刻清零内存并调用原生上锁
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _pumpFrames(tester, 200);
      expect(vaultStore.isUnlocked, isFalse);
      expect(vaultStore.items, isEmpty);
      expect(vaultStore.sessionEpoch, greaterThan(epochBefore));
      expect(fakeVault.lockCalls, greaterThanOrEqualTo(1));

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      vaultStore.dispose();
      libraryStore.dispose();
    });
  });

  // =========================================================================
  // Group 2: 王牌 1 — 30 天本地回收站全链路
  // =========================================================================
  group('Group 2: 30 天本地回收站全链路', () {
    test('单图/整册软删保留互动与本地文件引用（reconcileOrphans 零误杀）+ 5 秒撤销恢复', () async {
      final p1Path = '/data/user/0/app/files/user_photos/tr_p1.photo';
      final p1Motion = '/data/user/0/app/files/user_photos/tr_p1.motion.mp4';
      final p2Path = '/data/user/0/app/files/user_photos/tr_p2.photo';
      final bgmPath = '/data/user/0/app/files/user_audio/alb_b.m4a';

      final p1 = _makePhoto(
        id: 'tr_p1',
        assetPath: p1Path,
        mediaType: PhotoMediaType.motionPhoto.storageValue,
        motionVideoPath: p1Motion,
      );
      final p2 = _makePhoto(id: 'tr_p2', assetPath: p2Path);
      final p3 = _makePhoto(
        id: 'tr_p3',
        assetPath: '/data/user/0/app/files/user_photos/tr_p3.photo',
      );

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_a',
          title: '相册 A',
          photos: <PhotoItem>[p1, p2],
        ),
      );
      libraryStore.createAlbum(
        title: '相册 B',
        subtitle: '带 BGM',
        category: '旅行',
        initialPhotos: <PhotoItem>[p3],
        bgmPath: bgmPath,
        bgmTitle: '晚风',
      );
      final albBId = libraryStore.albums.firstWhere((a) => a.title == '相册 B').albumId;
      await interactionStore.load();

      interactionStore.addHearts('tr_p1', count: 4);
      interactionStore.addWhisper(
        photoId: 'tr_p1',
        author: '我',
        text: '软删后绝不能丢',
      );

      // 1. 软删单张实况图
      final batchId = await libraryStore.softDeletePhotos(
        albumId: 'alb_a',
        photoIds: <String>['tr_p1'],
      );
      expect(batchId, isNotNull);
      expect(libraryStore.albumById('alb_a')!.photos.length, 1);
      expect(libraryStore.trashItems.length, 1);
      expect(fakeMedia.deletedPaths, isEmpty);

      // 回收站内 ID 与路径必须仍在保护集合内
      final validIds = libraryStore.collectAllValidPhotoIds();
      final activePaths = libraryStore.collectAllActiveMediaPaths();
      expect(validIds, contains('tr_p1'));
      expect(activePaths, containsAll(<String>[p1Path, p1Motion]));

      // 孤儿互动对账绝不能误杀回收站照片的心动与悄悄话
      final pruned = await interactionStore.reconcileOrphans(validIds);
      expect(pruned, 0);
      expect(interactionStore.extraHeartsFor('tr_p1'), 4);
      expect(interactionStore.userWhispersFor('tr_p1').length, 1);

      // 2. 5 秒撤销批次恢复
      final restored = await libraryStore.restoreTrashBatch(batchId!);
      expect(restored, 1);
      expect(libraryStore.trashItems, isEmpty);
      expect(
        libraryStore.albumById('alb_a')!.photos.any((p) => p.id == 'tr_p1'),
        isTrue,
      );

      // 3. 整本相册软删与恢复（完整保留 BGM）
      final albBatchId = await libraryStore.softDeleteAlbum(albBId);
      expect(albBatchId, isNotNull);
      expect(libraryStore.albumById(albBId), isNull);
      expect(libraryStore.trashItems.first.kind, TrashItemKind.album);
      expect(libraryStore.collectAllActiveMediaPaths(), contains(bgmPath));

      final restoredAlbPhotos = await libraryStore.restoreTrashBatch(albBatchId!);
      expect(restoredAlbPhotos, 1);
      final restoredAlb = libraryStore.albumById(albBId);
      expect(restoredAlb, isNotNull);
      expect(restoredAlb!.bgmPath, bgmPath);

      libraryStore.dispose();
      interactionStore.dispose();
    });

    test('purgeExpiredTrashIfNeeded 精准销毁超 30 天条目并保护未到期条目', () async {
      final expiredPath = '/data/user/0/app/files/user_photos/exp.photo';
      final freshPath = '/data/user/0/app/files/user_photos/fresh.photo';
      final pExpired = _makePhoto(id: 'p_exp', assetPath: expiredPath);
      final pFresh = _makePhoto(id: 'p_fresh', assetPath: freshPath);

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_exp',
          title: '过期测试册',
          photos: <PhotoItem>[pExpired, pFresh],
        ),
      );
      await interactionStore.load();
      libraryStore.attachDurableInteractionCleanup(
        interactionStore.removePhotoInteractionsDurably,
      );
      interactionStore.addHearts('p_exp', count: 2);
      interactionStore.addHearts('p_fresh', count: 5);

      final now = DateTime(2026, 12, 4, 12, 0);
      await libraryStore.softDeletePhotos(
        albumId: 'alb_exp',
        photoIds: <String>['p_exp'],
        now: now.subtract(const Duration(days: 31)),
      );
      await libraryStore.softDeletePhotos(
        albumId: 'alb_exp',
        photoIds: <String>['p_fresh'],
        now: now.subtract(const Duration(days: 5)),
      );
      expect(libraryStore.trashItems.length, 2);

      final purged = await libraryStore.purgeExpiredTrashIfNeeded(
        now: now,
        interactionStore: interactionStore,
      );
      expect(purged, 1);
      expect(libraryStore.trashItems.length, 1);
      expect(libraryStore.trashItems.first.photo?.id, 'p_fresh');
      expect(fakeMedia.deletedPaths, contains(expiredPath));
      expect(fakeMedia.deletedPaths, isNot(contains(freshPath)));
      expect(interactionStore.extraHeartsFor('p_exp'), 0);
      expect(interactionStore.extraHeartsFor('p_fresh'), 5);

      libraryStore.dispose();
      interactionStore.dispose();
    });

    testWidgets('TrashBinPage 360dp 窄屏渲染：单条恢复、多选永久删除二次确认、一键清空', (
      tester,
    ) async {
      final img1 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'tb1.photo'),
      );
      final img2 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'tb2.photo'),
      );
      final img3 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'tb3.photo'),
      );

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_tb',
          title: '回收站相册',
          photos: <PhotoItem>[
            _makePhoto(id: 'tb_p1', assetPath: img1!, caption: '单图一'),
            _makePhoto(id: 'tb_p2', assetPath: img2!, caption: '单图二'),
          ],
        ),
      );
      libraryStore.createAlbum(
        title: '整册三',
        subtitle: '整本软删',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _makePhoto(id: 'tb_p3', assetPath: img3!, caption: '整册图'),
        ],
      );
      final alb3Id = libraryStore.albums.firstWhere((a) => a.title == '整册三').albumId;
      await interactionStore.load();

      await libraryStore.softDeletePhotos(
        albumId: 'alb_tb',
        photoIds: <String>['tb_p1', 'tb_p2'],
      );
      await libraryStore.softDeleteAlbum(alb3Id);
      expect(libraryStore.trashItems.length, 3);

      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          surfaceSize: const Size(360, 740),
          home: TrashBinPage(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await _pumpFrames(tester, 450);

      // 1. 轻点第 1 条卡片 -> 底部面板恢复到原相册
      final firstItem = libraryStore.trashItems.firstWhere(
        (item) => item.photo?.id == 'tb_p1',
      );
      await tester.tap(find.byKey(ValueKey<String>('trash_card_${firstItem.id}')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('trash_item_restore_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('trash_item_restore_btn')));
      await _pumpFrames(tester, 400);

      expect(libraryStore.trashItems.length, 2);
      expect(
        libraryStore.albumById('alb_tb')!.photos.any((p) => p.id == 'tb_p1'),
        isTrue,
      );

      // 2. 点击「选择」多选第 2 条 -> 永久删除二次确认
      await tester.tap(find.byKey(const Key('trash_select_toggle_btn')));
      await _pumpFrames(tester, 200);
      final secondItem = libraryStore.trashItems.firstWhere(
        (item) => item.photo?.id == 'tb_p2',
      );
      await tester.tap(find.byKey(ValueKey<String>('trash_card_${secondItem.id}')));
      await _pumpFrames(tester, 150);
      await tester.tap(find.byKey(const Key('trash_purge_btn')));
      await _pumpFrames(tester, 250);
      expect(find.byKey(const Key('trash_purge_confirm_dialog')), findsOneWidget);
      await tester.tap(find.byKey(const Key('trash_purge_confirm_btn')));
      await _pumpFrames(tester, 400);

      expect(libraryStore.trashItems.length, 1);
      expect(fakeMedia.deletedPaths, contains(img2));

      // 3. 点击顶部「清空」-> 二次确认后变空态
      await tester.tap(find.byKey(const Key('trash_empty_btn')));
      await _pumpFrames(tester, 250);
      expect(find.byKey(const Key('trash_empty_confirm_dialog')), findsOneWidget);
      await tester.tap(find.byKey(const Key('trash_empty_confirm_btn')));
      await _pumpFrames(tester, 400);

      expect(libraryStore.trashItems, isEmpty);
      expect(find.text('最近删除空空如也'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      libraryStore.dispose();
      interactionStore.dispose();
    });
  });

  // =========================================================================
  // Group 3: 王牌 1 — 真隐私暗室全链路
  // =========================================================================
  group('Group 3: 真隐私暗室全链路', () {
    testWidgets('首页长按刊头进 VaultGatePage + VaultSetupSheet 主/伪装同码拦截与成功初始化', (
      tester,
    ) async {
      final img = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'home_v.photo'),
      );
      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_hv',
          title: '首页暗室测试',
          photos: <PhotoItem>[_makePhoto(id: 'hv1', assetPath: img!)],
        ),
      );
      await interactionStore.load();
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          vaultStore: vaultStore,
          home: HomeShellPage(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await _pumpFrames(tester, 450);

      // 1. 长按首页刊头「与你同框」直入纯键盘 2 步 6 位设密暗室门禁（零科普阻断页）
      expect(find.byKey(const Key('home_vault_secret_title')), findsOneWidget);
      await tester.longPress(find.byKey(const Key('home_vault_secret_title')));
      await _pumpFrames(tester, 450);
      expect(find.byKey(const Key('vault_gate_page')), findsOneWidget);
      expect(find.byKey(const Key('vault_keypad_stage')), findsOneWidget);

      Future<void> tapGateDigits(String pin) async {
        for (final ch in pin.split('')) {
          final keyFinder = find.byKey(Key('vault_pin_key_$ch'));
          await tester.ensureVisible(keyFinder);
          await tester.tap(keyFinder);
          await tester.pump(const Duration(milliseconds: 20));
        }
      }

      // 2. 输满 6 位主密码 135724 自动推进至再次确认 -> 再次输满 135724 自动开启并进入暗室
      await tapGateDigits('135724');
      await _pumpFrames(tester, 260);
      await tapGateDigits('135724');
      await _pumpFrames(tester, 500);

      expect(fakeVault.initialized, isTrue);
      expect(fakeVault.primaryPin, '135724');
      expect(vaultStore.isPrimaryMode, isTrue);
      expect(find.byKey(const Key('vault_home_page')), findsOneWidget);

      // 3. 在暗室内二级设置中设置访客伪装密码：输入与主密码相同的 135724 被拦截，换 975318 成功
      await tester.tap(find.byKey(const Key('vault_home_settings_btn')));
      await _pumpFrames(tester, 400);
      expect(find.byKey(const Key('vault_setup_sheet')), findsOneWidget);

      final decoyTile = find.byKey(const Key('vault_setup_decoy_pin_tile'));
      await tester.ensureVisible(decoyTile);
      await tester.tap(decoyTile);
      await _pumpFrames(tester, 260);

      Future<void> tapSetupDigits(String pin) async {
        for (final ch in pin.split('')) {
          final keyFinder = find.byKey(Key('vault_setup_digit_$ch'));
          await tester.ensureVisible(keyFinder);
          await tester.tap(keyFinder);
          await tester.pump();
        }
      }

      // 第一步：先校验当前主密码 135724 进入伪装密码设置步
      await tapSetupDigits('135724');
      await tester.tap(find.byKey(const Key('vault_setup_submit_btn')));
      await _pumpFrames(tester, 250);

      // 第二步：输入与主密码相同的 135724 触发同码拦截横幅
      await tapSetupDigits('135724');
      await tester.tap(find.byKey(const Key('vault_setup_submit_btn')));
      await _pumpFrames(tester, 250);
      expect(find.byKey(const Key('vault_setup_error_banner')), findsOneWidget);
      expect(find.text('伪装密码不能与主密码相同'), findsOneWidget);

      // 换用不同的 6 位伪装密码 975318 成功保存
      await tapSetupDigits('975318');
      await tester.tap(find.byKey(const Key('vault_setup_submit_btn')));
      await _pumpFrames(tester, 300);

      expect(fakeVault.decoyPin, '975318');
      expect(vaultStore.isPrimaryMode, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      vaultStore.dispose();
      libraryStore.dispose();
      interactionStore.dispose();
    });

    testWidgets('VaultGatePage 锁定态：5 次错密触发冷却 + 伪装/主密码无痕分流且零身份暴露', (
      tester,
    ) async {
      fakeVault
        ..initialized = true
        ..unlocked = false
        ..primaryPin = '2468'
        ..decoyPin = '8642'
        ..stateJsonByMode['primary'] = jsonEncode(<String, dynamic>{
          'version': 1,
          'items': <Map<String, dynamic>>[
            const VaultPhotoItem(
              id: 'real_item_1',
              vaultFileName: 'real_1.wyvm',
              originalAlbumId: 'alb1',
              originalAlbumTitle: '真画册',
              addedAt: 1700000000000,
            ).toJson(),
          ],
        })
        ..stateJsonByMode['decoy'] = jsonEncode(<String, dynamic>{
          'version': 1,
          'items': <Map<String, dynamic>>[],
        });

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load();
      await interactionStore.load();
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      await vaultStore.refreshStatus();

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          vaultStore: vaultStore,
          home: VaultGatePage(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            vaultStore: vaultStore,
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      Future<void> inputPinAndSubmit(String pin) async {
        for (final ch in pin.split('')) {
          await tester.tap(find.byKey(Key('vault_pin_key_$ch')));
          await tester.pump(const Duration(milliseconds: 25));
        }
        await tester.tap(find.byKey(const Key('vault_pin_submit')));
        await _pumpFrames(tester, 250);
      }

      // 1. 连续 5 次输错触发冷却态
      for (var i = 0; i < 5; i++) {
        await inputPinAndSubmit('1111');
      }
      expect(find.byKey(const Key('vault_gate_cooldown_text')), findsOneWidget);
      expect(vaultStore.isUnlocked, isFalse);

      // 2. 重置冷却后输入访客伪装密码 8642 -> 无痕进入 VaultHomePage（decoy 空分舱）
      fakeVault
        ..failedAttempts = 0
        ..lockoutRemainingMs = 0;
      await vaultStore.refreshStatus();
      await tester.pumpWidget(
        _wrapApp(
          vaultStore: vaultStore,
          home: VaultGatePage(
            key: const ValueKey<String>('gate_decoy_phase'),
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            vaultStore: vaultStore,
          ),
        ),
      );
      await _pumpFrames(tester, 250);
      await inputPinAndSubmit('8642');
      await _pumpFrames(tester, 450);

      expect(find.byKey(const Key('vault_home_page')), findsOneWidget);
      expect(vaultStore.isDecoyMode, isTrue);
      expect(vaultStore.items, isEmpty);
      // 严禁暴露「伪装」或「访客」字样
      expect(find.textContaining('伪装'), findsNothing);
      expect(find.textContaining('访客'), findsNothing);
      expect(find.text('隐私暗室'), findsOneWidget);

      // 3. 上锁后输入主密码 2468 -> 无痕进入主分舱（含 real_item_1）
      await vaultStore.lock();
      await _pumpFrames(tester, 400);
      await tester.pumpWidget(
        _wrapApp(
          vaultStore: vaultStore,
          home: VaultGatePage(
            key: const ValueKey<String>('gate_primary_phase'),
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            vaultStore: vaultStore,
          ),
        ),
      );
      await _pumpFrames(tester, 250);
      await inputPinAndSubmit('2468');
      await _pumpFrames(tester, 450);

      expect(find.byKey(const Key('vault_home_page')), findsOneWidget);
      expect(vaultStore.isPrimaryMode, isTrue);
      expect(vaultStore.items.length, 1);
      expect(vaultStore.items.first.id, 'real_item_1');

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      vaultStore.dispose();
      libraryStore.dispose();
      interactionStore.dispose();
    });

    test('实况+独享BGM+互动整册移入暗室再无损移出（验证 P0-5 motion.mp4、removeEmptyAlbum 与 BGM 还原）', () async {
      final photoPath = await _createTempPhotoFile(tempDir, 'v_live.photo');
      final motionPath = await _createTempDummyFile(tempDir, 'v_live.motion.mp4');
      final bgmPath = await _createTempDummyFile(tempDir, 'v_bgm.m4a');

      final livePhoto = _makePhoto(
        id: 'p_vlive',
        assetPath: photoPath,
        mediaType: PhotoMediaType.motionPhoto.storageValue,
        motionVideoPath: motionPath,
        motionDurationMs: 2600,
        hasMotionAudio: true,
        motionWidth: 1440,
        motionHeight: 1920,
        motionRotation: 0,
      );

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_vlive',
          title: '独享配乐实况册',
          photos: <PhotoItem>[livePhoto],
          bgmPath: bgmPath,
          bgmTitle: '月光曲',
        ),
      );
      await interactionStore.load();
      interactionStore.addHearts('p_vlive', count: 3);
      interactionStore.addWhisper(
        photoId: 'p_vlive',
        author: '我',
        text: '暗室私密悄悄话',
      );

      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      await vaultStore.setupVault(primaryPin: '1234');

      // 1. 整册唯一一张移入暗室
      final moved = await vaultStore.movePhotosToVault(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        sourceAlbumId: 'alb_vlive',
        photoIds: <String>['p_vlive'],
      );
      expect(moved.length, 1);
      // 整册清空后应移除空相册以释放独享 BGM
      expect(libraryStore.albumById('alb_vlive'), isNull);
      expect(fakeMedia.deletedPaths, containsAll(<String>[photoPath, motionPath, bgmPath]));
      // 公开明文互动应被清空
      expect(interactionStore.extraHeartsFor('p_vlive'), 0);
      expect(interactionStore.userWhispersFor('p_vlive'), isEmpty);

      final vItem = vaultStore.items.single;
      expect(vItem.hasMotionVideo, isTrue);
      expect(vItem.hasBgm, isTrue);
      expect(vItem.vaultBgmTitle, '月光曲');
      expect(vItem.motionExtension, 'motion.mp4');
      expect(vItem.sourceExtension, 'photo');
      expect(vItem.extraHearts, 3);
      expect(vItem.whispers.length, 1);

      // 2. 从暗室移出还原回原相册
      final restored = await vaultStore.restorePhotosFromVault(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        vaultItemIds: <String>['p_vlive'],
      );
      expect(restored.length, 1);
      expect(vaultStore.items, isEmpty);

      // 验证原生 decryptFileFromVault 的目标目录与扩展名严格符合 P0-5 白名单
      final photoDecrypt = fakeVault.decryptCalls.firstWhere(
        (c) => c['vaultFileName'] == vItem.vaultFileName,
      );
      final motionDecrypt = fakeVault.decryptCalls.firstWhere(
        (c) => c['vaultFileName'] == vItem.vaultMotionFileName,
      );
      final bgmDecrypt = fakeVault.decryptCalls.firstWhere(
        (c) => c['vaultFileName'] == vItem.vaultBgmFileName,
      );
      expect(photoDecrypt['targetDir'], 'user_photos');
      expect(photoDecrypt['targetExtension'], 'photo');
      expect(motionDecrypt['targetDir'], 'user_photos');
      expect(motionDecrypt['targetExtension'], 'motion.mp4');
      expect(bgmDecrypt['targetDir'], 'user_audio');
      expect(bgmDecrypt['targetExtension'], 'm4a');

      // 原相册（整册移入后重新建册还原标题）、专属 BGM、实况伴生路径与心动/悄悄话全部无损还原
      final restoredAlbum = libraryStore.albums.firstWhere(
        (a) => a.photos.any((p) => p.id == 'p_vlive'),
      );
      expect(restoredAlbum.title, '独享配乐实况册');
      expect(restoredAlbum.bgmPath, isNotNull);
      expect(restoredAlbum.bgmPath!.endsWith('.m4a'), isTrue);
      expect(restoredAlbum.bgmTitle, '月光曲');
      expect(restoredAlbum.photos.single.motionVideoPath!.endsWith('.motion.mp4'), isTrue);
      expect(interactionStore.extraHeartsFor('p_vlive'), 3);
      expect(interactionStore.userWhispersFor('p_vlive').single.text, '暗室私密悄悄话');
      expect(
        fakeVault.deletedVaultFiles,
        containsAll(<String>[
          vItem.vaultFileName,
          vItem.vaultMotionFileName!,
          vItem.vaultBgmFileName!,
        ]),
      );

      vaultStore.dispose();
      libraryStore.dispose();
      interactionStore.dispose();
    });

    testWidgets('VaultHomePage 内存解密网格渲染 + 防截屏开关 + sessionEpoch 过期响应防回填与锁屏遮罩', (
      tester,
    ) async {
      final pngBytes = await tester.runAsync(_samplePngBytes);
      fakeVault
        ..defaultImageBytes = pngBytes!
        ..initialized = true
        ..unlocked = false
        ..primaryPin = '2580'
        ..stateJsonByMode['primary'] = jsonEncode(<String, dynamic>{
          'version': 1,
          'items': <Map<String, dynamic>>[
            const VaultPhotoItem(
              id: 'vh_1',
              vaultFileName: 'vh_1.wyvm',
              originalAlbumId: 'alb1',
              originalAlbumTitle: '原相册',
              isHearted: true,
              extraHearts: 2,
              addedAt: 1700000000000,
            ).toJson(),
          ],
        });

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load();
      await interactionStore.load();
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      await vaultStore.unlockWithPin('2580');

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          vaultStore: vaultStore,
          home: VaultHomePage(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            vaultStore: vaultStore,
          ),
        ),
      );
      // 等待 VaultDecryptedImageProvider 首帧异步解码完毕，避免卸载时图片流竞态
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await _pumpFrames(tester, 400);

      expect(find.byKey(const Key('vault_home_grid')), findsOneWidget);
      expect(find.byKey(const Key('vault_grid_item_vh_1')), findsOneWidget);

      // 开启防截屏保护 -> 展示徽章并调原生 setScreenSecure(true)
      await vaultStore.setScreenSecure(true);
      await _pumpFrames(tester, 200);
      expect(fakeVault.screenSecureCalls, contains(true));
      expect(find.text('防截屏已开启'), findsOneWidget);

      // 锁屏遮罩与 sessionEpoch 防过期异步回填
      final delayedRead = Completer<String?>();
      fakeVault.pendingReadVaultStateCompleter = delayedRead;
      // 模拟一次正在途中的解锁读盘被切后台打断
      final unlockFuture = vaultStore.unlockWithPin('2580');
      await tester.pump();
      await vaultStore.onAppBackgrounded();
      delayedRead.complete(fakeVault.stateJsonByMode['primary']);
      await unlockFuture;
      await _pumpFrames(tester, 150);

      expect(vaultStore.isUnlocked, isFalse);
      expect(vaultStore.items, isEmpty);
      expect(find.byKey(const Key('vault_home_locked_shield')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await _pumpFrames(tester, 150);
      vaultStore.dispose();
      libraryStore.dispose();
      interactionStore.dispose();
    });

    testWidgets('AlbumPage 多选移入暗室 + PhotoViewerPage 更多菜单移入暗室 UI 闭环', (
      tester,
    ) async {
      final img1 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'mv1.photo'),
      );
      final img2 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'mv2.photo'),
      );

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_mv',
          title: '移入测试册',
          photos: <PhotoItem>[
            _makePhoto(id: 'mv_p1', assetPath: img1!, caption: '图一'),
            _makePhoto(id: 'mv_p2', assetPath: img2!, caption: '图二'),
          ],
        ),
      );
      await interactionStore.load();

      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      await vaultStore.setupVault(primaryPin: '1234');

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // 1. AlbumPage 通过更多菜单进入多选并勾选第一张网格图 -> 点击 album_move_to_vault_btn 移入暗室
      await tester.pumpWidget(
        _wrapApp(
          vaultStore: vaultStore,
          home: AlbumPage(
            albumId: 'alb_mv',
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await _pumpFrames(tester, 450);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await _pumpFrames(tester, 300);
      await tester.tap(find.text('批量管理相册内照片'));
      await _pumpFrames(tester, 300);
      // 勾选第一张网格照片（跳过顶部 Hero 封面，点最后出现的网格卡片图）
      await tester.tap(find.byType(Image).last);
      await _pumpFrames(tester, 250);
      expect(find.byKey(const Key('album_selection_more_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('album_selection_more_btn')));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('album_move_to_vault_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('album_move_to_vault_btn')));
      await _pumpFrames(tester, 450);

      expect(libraryStore.albumById('alb_mv')!.photos.length, 1);
      expect(vaultStore.items.length, 1);

      // 2. PhotoViewerPage 打开剩余那张 -> 点更多 -> 点击 viewer_move_to_vault_tile 移入暗室
      final remainingAlbum = libraryStore.albumById('alb_mv')!;
      await tester.pumpWidget(
        _wrapApp(
          vaultStore: vaultStore,
          home: PhotoViewerPage(
            entries: <LibraryPhotoEntry>[
              LibraryPhotoEntry(
                album: remainingAlbum,
                photo: remainingAlbum.photos.single,
              ),
            ],
            initialIndex: 0,
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      await _pumpFrames(tester, 450);

      final moreBtn = find.byIcon(Icons.more_horiz_rounded);
      expect(moreBtn, findsWidgets);
      await tester.tap(moreBtn.first);
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('viewer_move_to_vault_tile')), findsOneWidget);
      await tester.tap(find.byKey(const Key('viewer_move_to_vault_tile')));
      await _pumpFrames(tester, 450);

      expect(vaultStore.items.length, 2);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      vaultStore.dispose();
      libraryStore.dispose();
      interactionStore.dispose();
    });
  });

  // =========================================================================
  // Group 4: 王牌 2 — 闪电滑卡筛图与双图同步对比全链路
  // =========================================================================
  group('Group 4: 闪电滑卡筛图与双图同步对比全链路', () {
    testWidgets('AlbumPage 更多菜单进 QuickTriagePage：保留/待删零落盘/心动+撤回回滚/退出单次批量软删', (
      tester,
    ) async {
      final img1 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'qt1.photo'),
      );
      final img2 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'qt2.photo'),
      );
      final img3 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'qt3.photo'),
      );

      final img4 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'qt4.photo'),
      );

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_qt',
          title: '快筛测试册',
          photos: <PhotoItem>[
            _makePhoto(id: 'qt_1', assetPath: img1!, caption: '保留图一'),
            _makePhoto(id: 'qt_2', assetPath: img2!, caption: '待删图一'),
            _makePhoto(id: 'qt_3', assetPath: img3!, caption: '心动撤回再删图'),
            _makePhoto(id: 'qt_4', assetPath: img4!, caption: '保留图二'),
          ],
        ),
      );
      await interactionStore.load();

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          disableAnimations: true,
          home: AlbumPage(
            albumId: 'alb_qt',
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 从 AlbumPage 更多菜单进入闪电筛图
      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('album_quick_triage_tile')), findsOneWidget);
      await tester.tap(find.byKey(const Key('album_quick_triage_tile')));
      await _pumpFrames(tester, 400);
      expect(find.byType(QuickTriagePage), findsOneWidget);

      // 第 1 张：保留
      await tester.tap(find.byKey(const Key('triage_keep_btn')));
      await _pumpFrames(tester, 150);

      // 第 2 张：标为待删（筛图期间零软删写入回收站）
      await tester.tap(find.byKey(const Key('triage_delete_btn')));
      await _pumpFrames(tester, 150);
      expect(libraryStore.trashCount, 0);
      expect(libraryStore.albumById('alb_qt')!.photos.length, 4);

      // 第 3 张：先心动（V7.0 零中途写盘契约：纯内存暂存，未退出前不写 interactionStore）
      // -> 撤回（内存归零，回到 qt_3 且徽章显示原心动 1）-> 标为待删
      await tester.tap(find.byKey(const Key('triage_heart_btn')));
      await _pumpFrames(tester, 150);
      expect(interactionStore.extraHeartsFor('qt_3'), 0);

      await tester.tap(find.byKey(const Key('triage_undo_btn')));
      await _pumpFrames(tester, 200);
      expect(interactionStore.extraHeartsFor('qt_3'), 0);
      expect(
        find.byKey(const ValueKey<String>('triage_heart_count_qt_3')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('triage_heart_count_qt_3')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('triage_delete_btn')));
      await _pumpFrames(tester, 150);

      // 第 4 张：心动保留 -> 全部过完且存在待删项 -> 自动弹出确认整理面板（退出前仍零落库）
      await tester.tap(find.byKey(const Key('triage_heart_btn')));
      await _pumpFrames(tester, 350);
      expect(interactionStore.extraHeartsFor('qt_4'), 0);

      expect(find.byKey(const Key('triage_exit_confirm_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('triage_confirm_trash_btn')));
      await _pumpFrames(tester, 400);

      // 单次软删 2 张入 30 天回收站，相册剩余保留的那 2 张，且仅退出后一次性提交暂存心动
      expect(libraryStore.trashCount, 2);
      expect(libraryStore.albumById('alb_qt')!.photos.map((p) => p.id), <String>[
        'qt_1',
        'qt_4',
      ]);
      expect(interactionStore.extraHeartsFor('qt_3'), 0);
      expect(interactionStore.extraHeartsFor('qt_4'), 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      libraryStore.dispose();
      interactionStore.dispose();
    });

    testWidgets('QuickTriagePage 探测相似连拍浮现 triage_compare_capsule 直达对比页并淘汰搭档', (
      tester,
    ) async {
      final img1 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'bs1.photo'),
      );
      final img2 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'bs2.photo'),
      );
      final baseTs = DateTime(2026, 7, 1, 10, 0, 0).millisecondsSinceEpoch;

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_bs',
          title: '连拍画册',
          photos: <PhotoItem>[
            _makePhoto(
              id: 'bs_1',
              assetPath: img1!,
              takenAtMs: baseTs,
              dHash: '0000000000000000',
            ),
            _makePhoto(
              id: 'bs_2',
              assetPath: img2!,
              takenAtMs: baseTs + 4000,
              dHash: '0000000000000003',
            ),
          ],
        ),
      );
      await interactionStore.load();

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          disableAnimations: true,
          home: QuickTriagePage(
            albumId: 'alb_bs',
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      // 浮现「发现相似连拍 · 双图对比」胶囊
      expect(find.byKey(const Key('triage_compare_capsule')), findsOneWidget);
      await tester.tap(find.byKey(const Key('triage_compare_capsule')));
      await _pumpFrames(tester, 400);

      expect(find.byType(PhotoComparePage), findsOneWidget);
      // 淘汰 B 侧（bs_2）-> 回到快筛页且已计入待删 1 张
      await tester.tap(find.byKey(const Key('compare_eliminate_b_btn')));
      await _pumpFrames(tester, 700);

      expect(find.byType(QuickTriagePage), findsOneWidget);
      expect(find.byKey(const Key('triage_pending_trash_chip')), findsOneWidget);
      await tester.tap(find.byKey(const Key('triage_pending_trash_chip')));
      await _pumpFrames(tester, 350);
      await tester.tap(find.byKey(const Key('triage_confirm_trash_btn')));
      await _pumpFrames(tester, 400);

      expect(libraryStore.trashCount, 1);
      expect(libraryStore.albumById('alb_bs')!.photos.single.id, 'bs_1');

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      libraryStore.dispose();
      interactionStore.dispose();
    });

    testWidgets('PhotoComparePage 横图默认上下分屏、手动切左右、双侧 5x 同步/独立矩阵联动与淘汰软删', (
      tester,
    ) async {
      final imgA = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'cmp_a.photo'),
      );
      final imgB = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'cmp_b.photo'),
      );
      final photoA = _makePhoto(
        id: 'cmp_a',
        assetPath: imgA!,
        aspectHint: 'landscape',
      );
      final photoB = _makePhoto(
        id: 'cmp_b',
        assetPath: imgB!,
        aspectHint: 'landscape',
      );

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_cmp',
          title: '双图对比册',
          photos: <PhotoItem>[photoA, photoB],
        ),
      );
      await interactionStore.load();

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          home: PhotoComparePage(
            photoA: photoA,
            photoB: photoB,
            albumId: 'alb_cmp',
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      // 1. 两张横图默认上下分屏，点击切换为左右分屏
      expect(find.text('上下'), findsOneWidget);
      await tester.tap(find.byKey(const Key('compare_layout_toggle_btn')));
      await _pumpFrames(tester, 200);
      expect(find.text('左右'), findsOneWidget);

      // 2. 获取双侧 InteractiveViewer 的 TransformationController 验证同步/独立缩放
      final viewers = tester
          .widgetList<InteractiveViewer>(find.byType(InteractiveViewer))
          .toList(growable: false);
      expect(viewers.length, 2);
      final ctrlA = viewers[0].transformationController!;
      final ctrlB = viewers[1].transformationController!;

      // 默认同步模式：A 放大至 3.0x -> B 同步变为 3.0x 且倍率标签更新
      ctrlA.value = Matrix4.diagonal3Values(3.0, 3.0, 1.0);
      await tester.pump();
      expect(ctrlB.value.getMaxScaleOnAxis(), closeTo(3.0, 1e-3));
      expect(find.text('3.0×'), findsOneWidget);

      // 切为独立缩放：A 放大至 4.5x -> B 保持 3.0x 不变
      await tester.tap(find.byKey(const Key('compare_sync_toggle_btn')));
      await _pumpFrames(tester, 150);
      expect(find.text('独立缩放'), findsOneWidget);

      ctrlA.value = Matrix4.diagonal3Values(4.5, 4.5, 1.0);
      await tester.pump();
      expect(ctrlB.value.getMaxScaleOnAxis(), closeTo(3.0, 1e-3));

      // 重新开启同步缩放：B 立即对齐 A 的 4.5x
      await tester.tap(find.byKey(const Key('compare_sync_toggle_btn')));
      await _pumpFrames(tester, 150);
      expect(find.text('同步缩放'), findsOneWidget);
      expect(ctrlB.value.getMaxScaleOnAxis(), closeTo(4.5, 1e-3));

      // 3. 点击「淘汰此图」(A) -> 软删进入 30 天回收站
      await tester.tap(find.byKey(const Key('compare_eliminate_a_btn')));
      await _pumpFrames(tester, 300);
      expect(libraryStore.trashCount, 1);
      expect(libraryStore.albumById('alb_cmp')!.photos.single.id, 'cmp_b');

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      libraryStore.dispose();
      interactionStore.dispose();
    });

    testWidgets('AlbumPage（album_compare_btn）与首页时间流（timeline_compare_btn）多选 2 张直达对比页', (
      tester,
    ) async {
      final img1 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'sel1.photo'),
      );
      final img2 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'sel2.photo'),
      );

      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load(
        initialSeedAlbum: _makeAlbum(
          id: 'alb_sel1',
          title: '相册甲',
          photos: <PhotoItem>[
            _makePhoto(
              id: 's1',
              assetPath: img1!,
              caption: '比对图一',
              dateLabel: '2026.08.01',
            ),
            _makePhoto(
              id: 's2',
              assetPath: img2!,
              caption: '比对图二',
              dateLabel: '2026.08.02',
            ),
          ],
        ),
      );
      await interactionStore.load();

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // 1. AlbumPage 通过更多菜单进多选：勾选 1 张时不显示，勾选第 2 张时浮现 album_compare_btn 并直达 PhotoComparePage
      await tester.pumpWidget(
        _wrapApp(
          home: AlbumPage(
            albumId: 'alb_sel1',
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await _pumpFrames(tester, 450);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await _pumpFrames(tester, 300);
      await tester.tap(find.text('批量管理相册内照片'));
      await _pumpFrames(tester, 300);

      // 向上滚动 CustomScrollView 让 2 张 GalleryPhotoCard 依次进入可视区并勾选
      await tester.drag(
        find.byType(CustomScrollView).first,
        const Offset(0, -320),
      );
      await _pumpFrames(tester, 300);

      final photoCards = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == 'GalleryPhotoCard',
      );
      expect(photoCards, findsAtLeastNWidgets(2));
      await tester.tap(photoCards.at(0));
      await _pumpFrames(tester, 200);
      // 方案二：仅选 1 张时，点「更多」菜单中的「双图对比」仅给轻提示，不进入对比页
      await tester.tap(find.byKey(const Key('album_selection_more_btn')));
      await _pumpFrames(tester, 350);
      await tester.tap(find.byKey(const Key('album_compare_btn')));
      await _pumpFrames(tester, 350);
      expect(find.byType(PhotoComparePage), findsNothing);

      await tester.drag(
        find.byType(CustomScrollView).first,
        const Offset(0, -380),
      );
      await _pumpFrames(tester, 300);
      await tester.tap(photoCards.at(1));
      await _pumpFrames(tester, 200);
      await tester.tap(find.byKey(const Key('album_selection_more_btn')));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('album_compare_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('album_compare_btn')));
      await _pumpFrames(tester, 500);
      expect(find.byType(PhotoComparePage), findsOneWidget);
      // 退出 PhotoComparePage 再切换测试首页时间流
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded).first);
      await _pumpFrames(tester, 400);

      // 2. 首页时间流跨相册多选 2 张 -> timeline_compare_btn -> 淘汰相册乙照片归属精准
      final img3 = await tester.runAsync(
        () => _createTempPhotoFile(tempDir, 'sel3.photo'),
      );
      libraryStore.createAlbum(
        title: '相册乙',
        subtitle: '跨册对比',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _makePhoto(id: 's3', assetPath: img3!, dateLabel: '2026.08.03'),
        ],
      );
      final alb2Id = libraryStore.albums.firstWhere((a) => a.title == '相册乙').albumId;

      await tester.pumpWidget(
        _wrapApp(
          home: HomeShellPage(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await _pumpFrames(tester, 450);

      // 切换到「照片」时间流标签
      await tester.tap(find.text('照片'));
      await _pumpFrames(tester, 450);

      final timelineImages = find.byType(Image);
      expect(timelineImages, findsAtLeastNWidgets(2));
      await tester.longPress(timelineImages.at(0));
      await _pumpFrames(tester, 250);
      await tester.tap(timelineImages.at(1));
      await _pumpFrames(tester, 250);
      expect(find.byKey(const Key('timeline_selection_more_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('timeline_selection_more_btn')));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('timeline_compare_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('timeline_compare_btn')));
      await _pumpFrames(tester, 450);
      expect(find.byType(PhotoComparePage), findsOneWidget);

      // 淘汰 A 侧（按时间倒序第一张是 2026.08.03 的 s3，属于相册乙）
      await tester.tap(find.byKey(const Key('compare_eliminate_a_btn')));
      await _pumpFrames(tester, 450);
      expect(libraryStore.albumById(alb2Id)?.photos ?? const <PhotoItem>[], isEmpty);
      expect(libraryStore.albumById('alb_sel1')!.photos.length, 2);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      libraryStore.dispose();
      interactionStore.dispose();
    });
  });

  // =========================================================================
  // Group 5: GallerySettingsSheet 存储空间体检与加密备份交互
  // =========================================================================
  group('Group 5: GallerySettingsSheet 存储空间体检与加密备份', () {
    testWidgets('存储空间体检弹窗与一键清理孤儿媒体交互闭环', (tester) async {
      fakeMedia.auditResponse = {...fakeMedia.auditResponse, 'lowSpace': true};
      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load();
      await interactionStore.load();

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_audit_trigger'),
                  onPressed: () => showGallerySettingsSheet(
                    ctx,
                    libraryStore: libraryStore,
                    interactionStore: interactionStore,
                    theme: AdaptivePhotoTheme.fromGalleryTheme(
                      themeId: libraryStore.galleryTheme,
                    ),
                    mediaService: MediaImportService.instance,
                  ),
                  child: const Text('打开体检'),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 200);

      await tester.tap(find.byKey(const Key('open_audit_trigger')));
      await _pumpFrames(tester, 400);

      final auditTile = find.byKey(const Key('settings_storage_audit_tile'));
      await tester.ensureVisible(auditTile);
      await tester.tap(auditTile);
      await _pumpFrames(tester, 350);

      expect(find.byKey(const Key('storage_audit_dialog')), findsOneWidget);
      expect(find.textContaining('不足 500 MB'), findsOneWidget);
      expect(find.textContaining('12 张'), findsOneWidget);
      expect(find.byKey(const Key('storage_audit_purge_btn')), findsOneWidget);
      expect(fakeMedia.auditCalls.length, 1);
      expect(fakeMedia.auditCalls.first['dryRun'], isTrue);

      // 模拟清理后二次体检返回最新健康状态（孤儿清零但保留完整 12 张照片统计）
      fakeMedia.auditResponse = <String, Object?>{
        ...fakeMedia.auditResponse,
        'lowSpace': false,
        'orphanCount': 0,
        'orphanBytes': 0,
        'reclaimedBytes': 0,
      };
      // 触发一键清理孤儿媒体
      await tester.tap(find.byKey(const Key('storage_audit_purge_btn')));
      await _pumpFrames(tester, 350);

      expect(fakeMedia.purgeCalls.length, 1);
      expect(fakeMedia.purgeCalls.first['dryRun'], isFalse);
      expect(fakeMedia.auditCalls.length, 2);
      expect(find.textContaining('12 张'), findsOneWidget);
      expect(find.byKey(const Key('storage_audit_purge_btn')), findsNothing);
      expect(find.textContaining('不足 500 MB'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      libraryStore.dispose();
      interactionStore.dispose();
    });

    testWidgets('WYE1 口令加密 + 含暗室分舱导出：含首尾空格口令零 trim 原样透传', (
      tester,
    ) async {
      fakeVault.initialized = true;
      fakeVault.unlocked = true;
      fakeVault.mode = 'primary';
      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load();
      await interactionStore.load();
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      await vaultStore.refreshStatus();

      Map<Object?, Object?>? capturedExportArgs;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_backupChannel, (call) async {
            if (call.method == 'exportBackup') {
              capturedExportArgs = Map<Object?, Object?>.from(
                call.arguments as Map,
              );
              return <String, Object?>{
                'status': 'success',
                'albumCount': 1,
                'photoCount': 2,
                'motionPhotoCount': 0,
                'whisperCount': 0,
                'customAudioCount': 0,
                'isEncrypted': true,
                'hasVault': true,
                'vaultItemCount': 3,
              };
            }
            return null;
          });

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          vaultStore: vaultStore,
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_settings_trigger'),
                  onPressed: () => showGallerySettingsSheet(
                    ctx,
                    libraryStore: libraryStore,
                    interactionStore: interactionStore,
                    theme: AdaptivePhotoTheme.fromGalleryTheme(
                      themeId: libraryStore.galleryTheme,
                    ),
                    vaultStore: vaultStore,
                    backupService: BackupArchiveService(
                      channel: _backupChannel,
                      progressChannel: _backupProgressChannel,
                    ),
                  ),
                  child: const Text('打开设置'),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 200);

      await tester.tap(find.byKey(const Key('open_settings_trigger')));
      await _pumpFrames(tester, 400);

      // 点击导出备份 -> 弹出二合一导出选项与密码弹窗
      final exportBtn = find.byKey(const Key('settings_export_backup_btn'));
      await tester.ensureVisible(exportBtn);
      await tester.tap(exportBtn);
      await _pumpFrames(tester, 300);
      expect(
        find.byKey(const Key('backup_export_passphrase_dialog')),
        findsOneWidget,
      );

      // 在弹窗内开启「同时备份隐私暗室」应自动联动开启加密开关并展开密码栏
      final includeVaultSwitch = find.byKey(
        const Key('backup_export_include_vault_switch'),
      );
      await tester.ensureVisible(includeVaultSwitch);
      await tester.tap(includeVaultSwitch);
      await _pumpFrames(tester, 200);

      final encryptSwitchWidget = tester.widget<Switch>(
        find.byKey(const Key('backup_export_encrypt_switch')),
      );
      expect(encryptSwitchWidget.value, isTrue);

      // 输入含首尾空格的 6 位口令 ' ab12 '（严禁被 .trim() 篡改）
      await tester.enterText(
        find.byKey(const Key('backup_export_passphrase_field')),
        ' ab12 ',
      );
      await tester.enterText(
        find.byKey(const Key('backup_export_passphrase_confirm_field')),
        ' ab12 ',
      );
      await tester.tap(
        find.byKey(const Key('backup_export_passphrase_confirm_btn')),
      );
      await _pumpFrames(tester, 400);

      expect(capturedExportArgs, isNotNull);
      expect(capturedExportArgs!['passphrase'], ' ab12 ');
      expect(capturedExportArgs!['includeVault'], isTrue);

      await tester.ensureVisible(exportBtn);
      await tester.tap(exportBtn);
      await _pumpFrames(tester, 300);
      expect(includeVaultSwitch, findsOneWidget);
      fakeVault.unlocked = false;
      fakeVault.mode = 'none';
      await vaultStore.refreshStatus();
      await _pumpFrames(tester, 400);
      final exportDialog = find.byKey(const Key('backup_export_passphrase_dialog'));
      expect(exportDialog, findsNothing);

      for (final mode in ['none', 'decoy']) {
        fakeVault.mode = mode;
        fakeVault.unlocked = mode == 'decoy';
        await vaultStore.refreshStatus();
        await tester.ensureVisible(exportBtn);
        await tester.tap(exportBtn);
        await _pumpFrames(tester, 300);
        expect(exportDialog, findsOneWidget);
        expect(includeVaultSwitch, findsNothing);
        Navigator.of(tester.element(exportDialog)).pop();
        await _pumpFrames(tester, 400);
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      vaultStore.dispose();
      libraryStore.dispose();
      interactionStore.dispose();
    });

    testWidgets('WYE1 加密备份恢复：错口令提示重试 -> 正确口令解锁 -> 老包默认保留暗室 -> 排他冻结与恢复回调', (
      tester,
    ) async {
      fakeVault.initialized = true;
      final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load();
      await interactionStore.load();
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      await vaultStore.refreshStatus();

      var onRestoredCalled = false;
      Map<Object?, Object?>? commitArgs;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_backupChannel, (call) async {
            final args = call.arguments is Map
                ? Map<Object?, Object?>.from(call.arguments as Map)
                : const <Object?, Object?>{};
            switch (call.method) {
              case 'inspectBackup':
                return <String, Object?>{
                  'status': 'ready',
                  'sessionId': 'sess_enc_1',
                  'isEncrypted': true,
                  'requiresPassphrase': true,
                  'localHasVault': true,
                };
              case 'unlockInspectBackup':
                if (args['passphrase'] != ' ok99 ') {
                  return <String, Object?>{
                    'status': 'failure',
                    'errorCode': 'wrong_passphrase',
                  };
                }
                return <String, Object?>{
                  'status': 'ready',
                  'sessionId': 'sess_enc_1',
                  'isEncrypted': true,
                  'requiresPassphrase': false,
                  'hasVault': false,
                  'localHasVault': true,
                  'albumCount': 2,
                  'photoCount': 5,
                  'motionPhotoCount': 1,
                  'whisperCount': 3,
                };
              case 'commitRestore':
                commitArgs = args;
                return <String, Object?>{'status': 'success'};
              default:
                return null;
            }
          });

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          vaultStore: vaultStore,
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_restore_trigger'),
                  onPressed: () => showGallerySettingsSheet(
                    ctx,
                    libraryStore: libraryStore,
                    interactionStore: interactionStore,
                    theme: AdaptivePhotoTheme.fromGalleryTheme(
                      themeId: libraryStore.galleryTheme,
                    ),
                    vaultStore: vaultStore,
                    backupService: BackupArchiveService(
                      channel: _backupChannel,
                      progressChannel: _backupProgressChannel,
                    ),
                    onRestored: () => onRestoredCalled = true,
                  ),
                  child: const Text('打开恢复'),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 200);

      await tester.tap(find.byKey(const Key('open_restore_trigger')));
      await _pumpFrames(tester, 400);

      final restoreBtn = find.byKey(const Key('settings_restore_backup_btn'));
      await tester.ensureVisible(restoreBtn);
      await tester.tap(restoreBtn);
      await _pumpFrames(tester, 350);

      // 1. 弹出解锁口令对话框，输入错口令 -> 提示错误并停留在当前对话框
      expect(
        find.byKey(const Key('backup_unlock_passphrase_dialog')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('backup_unlock_passphrase_field')),
        'wrong',
      );
      await tester.tap(find.byKey(const Key('backup_unlock_submit_btn')));
      await _pumpFrames(tester, 300);
      expect(
        find.byKey(const Key('backup_unlock_passphrase_dialog')),
        findsOneWidget,
      );

      // 2. 输入正确含空格口令 ' ok99 ' -> 弹出预览确认框（提示保留本机隐私暗室）
      await tester.enterText(
        find.byKey(const Key('backup_unlock_passphrase_field')),
        ' ok99 ',
      );
      await tester.tap(find.byKey(const Key('backup_unlock_submit_btn')));
      await _pumpFrames(tester, 350);

      expect(
        find.byKey(const Key('backup_restore_preview_dialog')),
        findsOneWidget,
      );
      expect(find.textContaining('完整保留本机隐私暗室'), findsOneWidget);

      // 3. 确认恢复 -> 验证参数透传、冻结解冻闭环与 onRestored 回调
      await tester.tap(find.byKey(const Key('backup_restore_confirm_btn')));
      await _pumpFrames(tester, 450);

      expect(commitArgs, isNotNull);
      expect(commitArgs!['passphrase'], ' ok99 ');
      expect(commitArgs!['replaceLocalVault'], isFalse);
      expect(fakeStorage.freezeDepth, 0);
      expect(onRestoredCalled, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 100);
      vaultStore.dispose();
      libraryStore.dispose();
      interactionStore.dispose();
    });
  });

  group('Group 6: 阶段 2（项 4）暗室移入与移出全断点可恢复事务故障注入', () {
    late Directory tempRoot;
    late _TransactionalVaultHarness harness;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('v70_vault_tx_');
      harness = _TransactionalVaultHarness(tempRoot);
      harness.install();
    });

    tearDown(() async {
      _clearAllMockChannels();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    Future<
      ({
        String livePhotoPath,
        String liveMotionPath,
        String soloBgmPath,
        String sharedBgmPath,
        String sharedPhotoPath,
        String sharedMotionPath,
        String keepPhotoPath,
      })
    >
    seedRichPublicGallery() async {
      final livePhotoPath = await _createTempPhotoFile(
        harness.photosDir,
        'live_main_1.photo',
      );
      final liveMotionPath = await _createTempDummyFile(
        harness.photosDir,
        'live_main_1.motion.mp4',
      );
      final soloBgmPath = await _createTempDummyFile(
        harness.audioDir,
        'solo_track.m4a',
      );
      final sharedBgmPath = await _createTempDummyFile(
        harness.audioDir,
        'shared_track.m4a',
      );
      final sharedPhotoPath = await _createTempPhotoFile(
        harness.photosDir,
        'shared_bgm_photo.photo',
      );
      final sharedMotionPath = await _createTempDummyFile(
        harness.photosDir,
        'shared_bgm_photo.motion.mp4',
      );
      final keepPhotoPath = await _createTempPhotoFile(
        harness.photosDir,
        'keep_public.photo',
      );

      final soloAlbum = _makeAlbum(
        id: 'alb_solo',
        title: '独享夜色海边',
        bgmPath: soloBgmPath,
        bgmTitle: '海风独奏.m4a',
        photos: <PhotoItem>[
          _makePhoto(
            id: 'p_live_solo',
            assetPath: livePhotoPath,
            caption: '海边实况瞬间',
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            motionVideoPath: liveMotionPath,
            motionDurationMs: 2400,
            hasMotionAudio: true,
            motionWidth: 1080,
            motionHeight: 1440,
          ),
        ],
      );
      final sharedAlbumA = _makeAlbum(
        id: 'alb_shared_a',
        title: '共享配乐相册 A',
        bgmPath: sharedBgmPath,
        bgmTitle: '共同旋律.m4a',
        photos: <PhotoItem>[
          _makePhoto(
            id: 'p_shared_bgm',
            assetPath: sharedPhotoPath,
            caption: '带共享配乐的实况',
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            motionVideoPath: sharedMotionPath,
            motionDurationMs: 1800,
            hasMotionAudio: true,
          ),
        ],
      );
      final sharedAlbumB = _makeAlbum(
        id: 'alb_shared_b',
        title: '保留公开相册 B',
        bgmPath: sharedBgmPath,
        bgmTitle: '共同旋律.m4a',
        photos: <PhotoItem>[
          _makePhoto(
            id: 'p_keep_public',
            assetPath: keepPhotoPath,
            caption: '公开保留照片',
          ),
        ],
      );

      harness.storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
        'albums': <Map<String, dynamic>>[
          soloAlbum.toJson(),
          sharedAlbumA.toJson(),
          sharedAlbumB.toJson(),
        ],
        'customCategories': const <String>[],
        'spaceSaverEnabled': false,
        'motionSoundEnabled': false,
        'galleryTheme': 'mist_silk',
      });
      harness.storageFiles['memories_state.json'] = jsonEncode(
        <String, dynamic>{
          'schemaVersion': MemoryInteractionStore.currentSchemaVersion,
          'hearts': <String, int>{'p_live_solo': 3, 'p_shared_bgm': 2},
          'whispers': <String, List<Map<String, dynamic>>>{
            'p_live_solo': <Map<String, dynamic>>[
              const WhisperNote(
                author: '你',
                text: '第一句海边悄悄话',
                timeLabel: '21:10',
                isUserCreated: true,
              ).toJson(),
              const WhisperNote(
                author: '我',
                text: '第二句星光悄悄话',
                timeLabel: '21:12',
                isUserCreated: true,
              ).toJson(),
            ],
            'p_shared_bgm': <Map<String, dynamic>>[
              const WhisperNote(
                author: '你',
                text: '共享曲目下的告白',
                timeLabel: '22:00',
                isUserCreated: true,
              ).toJson(),
            ],
          },
          'hasDiscoveredFlip': true,
        },
      );

      return (
        livePhotoPath: livePhotoPath,
        liveMotionPath: liveMotionPath,
        soloBgmPath: soloBgmPath,
        sharedBgmPath: sharedBgmPath,
        sharedPhotoPath: sharedPhotoPath,
        sharedMotionPath: sharedMotionPath,
        keepPhotoPath: keepPhotoPath,
      );
    }

    Future<
      ({
        AlbumLibraryStore lib,
        MemoryInteractionStore inter,
        VaultStore vault,
      })
    >
    bootFreshStores({bool unlockPrimary = false}) async {
      final lib = AlbumLibraryStore(
        useDetailedStorage: true,
        extractPalette: _stubPalette,
      );
      final inter = MemoryInteractionStore(useDetailedStorage: true);
      final vault = VaultStore(
        service: VaultService(channel: _vaultChannel),
        mediaService: MediaImportService.instance,
      );
      vault.attachStores(libraryStore: lib, interactionStore: inter);
      await lib.load();
      await inter.load();
      await vault.refreshStatus();
      if (unlockPrimary) {
        await vault.unlockWithPin('246810');
      }
      return (lib: lib, inter: inter, vault: vault);
    }

    test('移入断点 A：加密暂存后、公开快照提交前中断（disk_full + 切后台）冷启重试两次后原库与源文件完好、暗室零残留', () async {
      final paths = await seedRichPublicGallery();
      var stores = await bootFreshStores();
      await stores.vault.setupVault(primaryPin: '246810', decoyPin: '135790');

      // 子场景 A1：加密暂存完成、公开快照提交遇 disk_full 失败
      harness.failNextWriteForFile['library_state.json'] = 'disk_full';
      await expectLater(
        stores.vault.movePhotosToVaultDetailed(
          libraryStore: stores.lib,
          interactionStore: stores.inter,
          sourceAlbumId: 'alb_solo',
          photoIds: const <String>['p_live_solo'],
        ),
        throwsA(anything),
      );
      expect(stores.vault.lastTransferResult?.isFailed, isTrue);
      expect(stores.lib.albumById('alb_solo')?.photos.length, 1);
      expect(stores.vault.items, isEmpty);
      expect(File(paths.livePhotoPath).existsSync(), isTrue);
      expect(File(paths.liveMotionPath).existsSync(), isTrue);
      expect(File(paths.soloBgmPath).existsSync(), isTrue);
      expect(harness.stagingFileCount(), 0);
      expect(harness.primaryVaultMediaFiles(), isEmpty);
      expect(harness.journals, isEmpty);

      // 子场景 A2：加密暂存并写完暗室 pendingTransfer 后、公开快照提交前切后台强锁（模拟冷启残留未提交事务）
      var backgroundedOnce = false;
      harness.onAfterWriteVaultState = (_) {
        if (!backgroundedOnce) {
          backgroundedOnce = true;
          unawaited(stores.vault.onAppBackgrounded());
        }
      };
      await expectLater(
        stores.vault.movePhotosToVaultDetailed(
          libraryStore: stores.lib,
          interactionStore: stores.inter,
          sourceAlbumId: 'alb_solo',
          photoIds: const <String>['p_live_solo'],
        ),
        throwsA(isA<VaultException>()),
      );
      harness.onAfterWriteVaultState = null;

      // 模拟进程重启：重建全新三套 Store（先处于锁定态）
      stores.vault.dispose();
      stores.lib.dispose();
      stores.inter.dispose();
      harness.simulateProcessRestart();

      stores = await bootFreshStores(unlockPrimary: false);
      await stores.vault.reconcilePendingTransfersOnStartup(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );
      expect(stores.vault.isUnlocked, isFalse);
      expect(harness.stagingFileCount(), 0);

      // 解锁暗室并连续重放两次：过期 pendingTransfer 自动清除，原公开库与源文件毫发无损
      await stores.vault.unlockWithPin('246810');
      await stores.vault.resumePendingTransfersIfUnlocked(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );
      await stores.vault.resumePendingTransfersIfUnlocked(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );

      expect(stores.lib.albumById('alb_solo')?.photos.length, 1);
      expect(stores.inter.extraHeartsFor('p_live_solo'), 3);
      expect(stores.inter.userWhispersFor('p_live_solo').length, 2);
      expect(stores.vault.items, isEmpty);
      expect(stores.vault.pendingTransfers, isEmpty);
      expect(stores.vault.hasPendingTransfers, isFalse);
      expect(harness.journals, isEmpty);
      expect(harness.stagingFileCount(), 0);
      expect(harness.primaryVaultMediaFiles(), isEmpty);
      expect(File(paths.livePhotoPath).existsSync(), isTrue);
      expect(File(paths.liveMotionPath).existsSync(), isTrue);
      expect(File(paths.soloBgmPath).existsSync(), isTrue);

      stores.vault.dispose();
      stores.lib.dispose();
      stores.inter.dispose();
    });

    test('移入断点 B：公开快照提交后、公开互动移除前遇 disk_full 中断 -> 冷启解锁重放两次后照片归属唯一、独享明文清理、共享 BGM 保留', () async {
      final paths = await seedRichPublicGallery();
      var stores = await bootFreshStores();
      await stores.vault.setupVault(primaryPin: '246810', decoyPin: '135790');

      // 1) 移入带独享 BGM + 实况 + 悄悄话的相册，在公开互动移除写盘时注入 disk_full
      harness.failNextWriteForFile['memories_state.json'] = 'disk_full';
      final resSolo = await stores.vault.movePhotosToVaultDetailed(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
        sourceAlbumId: 'alb_solo',
        photoIds: const <String>['p_live_solo'],
      );
      expect(resSolo.isInProgress, isTrue);
      expect(resSolo.isCompleted, isFalse);
      expect(stores.lib.albumById('alb_solo'), isNull);
      // 暗室索引尚未发布前，严禁提前删除独享源明文！
      expect(File(paths.livePhotoPath).existsSync(), isTrue);
      expect(File(paths.liveMotionPath).existsSync(), isTrue);
      expect(File(paths.soloBgmPath).existsSync(), isTrue);

      // 2) 同时移入共享 BGM 相册 A，在公开快照写盘后触发切后台中断（同样停在公开互动移除前）
      var bgTriggered = false;
      harness.onAfterStorageWrite = (fileName) {
        if (fileName == 'library_state.json' && !bgTriggered) {
          bgTriggered = true;
          unawaited(stores.vault.onAppBackgrounded());
        }
      };
      final resShared = await stores.vault.movePhotosToVaultDetailed(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
        sourceAlbumId: 'alb_shared_a',
        photoIds: const <String>['p_shared_bgm'],
      );
      harness.onAfterStorageWrite = null;
      expect(resShared.isInProgress, isTrue);
      expect(stores.lib.albumById('alb_shared_a'), isNull);
      expect(File(paths.sharedPhotoPath).existsSync(), isTrue);
      expect(File(paths.sharedMotionPath).existsSync(), isTrue);
      expect(File(paths.sharedBgmPath).existsSync(), isTrue);

      // 3) 模拟冷启动：先在暗室锁定态执行对账 -> 保持锁定且不提前删独享源明文
      stores.vault.dispose();
      stores.lib.dispose();
      stores.inter.dispose();
      harness.simulateProcessRestart();

      stores = await bootFreshStores(unlockPrimary: false);
      await stores.vault.reconcilePendingTransfersOnStartup(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );
      expect(stores.vault.isUnlocked, isFalse);
      expect(stores.vault.hasPendingTransfers, isTrue);
      expect(File(paths.livePhotoPath).existsSync(), isTrue);
      expect(File(paths.soloBgmPath).existsSync(), isTrue);
      expect(File(paths.sharedBgmPath).existsSync(), isTrue);

      // 4) 解锁暗室（自动重放）+ 再连续重放两次，验证幂等收敛
      await stores.vault.unlockWithPin('246810');
      await stores.vault.resumePendingTransfersIfUnlocked(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );
      await stores.vault.resumePendingTransfersIfUnlocked(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );

      // 归属唯一：公开库仅剩 alb_shared_b，暗室精确 2 条且无重复
      expect(stores.lib.albums.map((a) => a.albumId).toList(), <String>[
        'alb_shared_b',
      ]);
      expect(stores.vault.items.length, 2);
      final vSolo = stores.vault.items.firstWhere((e) => e.id == 'p_live_solo');
      final vShared = stores.vault.items.firstWhere(
        (e) => e.id == 'p_shared_bgm',
      );
      expect(vSolo.hasMotionVideo, isTrue);
      expect(vSolo.hasBgm, isTrue);
      expect(vSolo.extraHearts, 3);
      expect(vSolo.whispers.length, 2);
      expect(vShared.hasMotionVideo, isTrue);
      expect(vShared.hasBgm, isTrue);
      expect(vShared.extraHearts, 2);
      expect(vShared.whispers.length, 1);

      // 公开互动彻底移除，无明文残留
      expect(stores.inter.extraHeartsFor('p_live_solo'), 0);
      expect(stores.inter.userWhispersFor('p_live_solo'), isEmpty);
      expect(stores.inter.extraHeartsFor('p_shared_bgm'), 0);
      expect(stores.inter.userWhispersFor('p_shared_bgm'), isEmpty);

      // 独享源明文全部清理，共享 BGM 100% 保留给公开相册 B
      expect(File(paths.livePhotoPath).existsSync(), isFalse);
      expect(File(paths.liveMotionPath).existsSync(), isFalse);
      expect(File(paths.soloBgmPath).existsSync(), isFalse);
      expect(File(paths.sharedPhotoPath).existsSync(), isFalse);
      expect(File(paths.sharedMotionPath).existsSync(), isFalse);
      expect(File(paths.sharedBgmPath).existsSync(), isTrue);
      expect(File(paths.keepPhotoPath).existsSync(), isTrue);

      expect(stores.lib.hasPendingFileDeletions, isFalse);
      expect(stores.vault.hasPendingTransfers, isFalse);
      expect(harness.journals, isEmpty);
      expect(harness.stagingFileCount(), 0);

      stores.vault.dispose();
      stores.lib.dispose();
      stores.inter.dispose();
    });

    test('移入断点 C：公开互动移除保存后、暗室索引发布前失败 -> 冷启解锁重放两次后归属唯一且独享明文清理', () async {
      final paths = await seedRichPublicGallery();
      var stores = await bootFreshStores();
      await stores.vault.setupVault(primaryPin: '246810', decoyPin: '135790');

      // 第 1 次 writeVaultState 是写 pendingTransfer（放行），第 2 次是正式发布暗室索引（注入 disk_full）
      var writeVaultCount = 0;
      harness.onBeforeWriteVaultState = (_) {
        writeVaultCount++;
        if (writeVaultCount == 2) {
          throw PlatformException(code: 'disk_full');
        }
      };

      final res = await stores.vault.movePhotosToVaultDetailed(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
        sourceAlbumId: 'alb_solo',
        photoIds: const <String>['p_live_solo'],
      );
      harness.onBeforeWriteVaultState = null;

      expect(res.isInProgress, isTrue);
      expect(res.isCompleted, isFalse);
      // 公开图库与公开互动已移除，但暗室正式索引尚未发布，源文件暂未删除
      expect(stores.lib.albumById('alb_solo'), isNull);
      expect(stores.inter.extraHeartsFor('p_live_solo'), 0);
      expect(stores.inter.userWhispersFor('p_live_solo'), isEmpty);
      expect(stores.vault.items, isEmpty);
      expect(File(paths.livePhotoPath).existsSync(), isTrue);
      expect(File(paths.liveMotionPath).existsSync(), isTrue);
      expect(File(paths.soloBgmPath).existsSync(), isTrue);

      // 重建 Store 模拟冷启 -> 解锁 -> 连续重放两次
      stores.vault.dispose();
      stores.lib.dispose();
      stores.inter.dispose();
      harness.simulateProcessRestart();

      stores = await bootFreshStores(unlockPrimary: false);
      await stores.vault.reconcilePendingTransfersOnStartup(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );
      expect(stores.vault.isUnlocked, isFalse);
      expect(File(paths.livePhotoPath).existsSync(), isTrue);

      await stores.vault.unlockWithPin('246810');
      await stores.vault.resumePendingTransfersIfUnlocked(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );
      await stores.vault.resumePendingTransfersIfUnlocked(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );

      expect(stores.vault.items.length, 1);
      final item = stores.vault.items.single;
      expect(item.id, 'p_live_solo');
      expect(item.hasMotionVideo, isTrue);
      expect(item.hasBgm, isTrue);
      expect(item.extraHearts, 3);
      expect(item.whispers.length, 2);
      expect(File(paths.livePhotoPath).existsSync(), isFalse);
      expect(File(paths.liveMotionPath).existsSync(), isFalse);
      expect(File(paths.soloBgmPath).existsSync(), isFalse);
      expect(stores.lib.hasPendingFileDeletions, isFalse);
      expect(stores.vault.hasPendingTransfers, isFalse);
      expect(harness.journals, isEmpty);
      expect(harness.stagingFileCount(), 0);

      stores.vault.dispose();
      stores.lib.dispose();
      stores.inter.dispose();
    });

    test('移入断点 D：暗室索引发布后删除独享源文件失败 -> 报告 inProgress 且持久化待删队列，重启恢复后自动补删并保共享 BGM', () async {
      final paths = await seedRichPublicGallery();
      var stores = await bootFreshStores();
      await stores.vault.setupVault(primaryPin: '246810', decoyPin: '135790');

      harness.failMediaDeletes = true;
      final res1 = await stores.vault.movePhotosToVaultDetailed(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
        sourceAlbumId: 'alb_solo',
        photoIds: const <String>['p_live_solo'],
      );
      expect(res1.isInProgress, isTrue);
      expect(res1.isCompleted, isFalse);
      expect(res1.pendingPlaintextCleanup, isTrue);
      expect(stores.vault.lastTransferResult?.isInProgress, isTrue);
      expect(stores.vault.items.length, 1);
      expect(stores.lib.hasPendingFileDeletions, isTrue);
      expect(File(paths.livePhotoPath).existsSync(), isTrue);
      expect(File(paths.liveMotionPath).existsSync(), isTrue);
      expect(File(paths.soloBgmPath).existsSync(), isTrue);

      // 再移入共享 BGM 相册，验证即使待删队列恢复执行，共享 BGM 依然受保护
      final res2 = await stores.vault.movePhotosToVaultDetailed(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
        sourceAlbumId: 'alb_shared_a',
        photoIds: const <String>['p_shared_bgm'],
      );
      expect(res2.isInProgress, isTrue);
      expect(res2.pendingPlaintextCleanup, isTrue);

      // 重建 Store 模拟重启并解除删文件故障 -> 锁定态冷启动即可自动补删并完结已发布索引的 journal
      stores.vault.dispose();
      stores.lib.dispose();
      stores.inter.dispose();
      harness.simulateProcessRestart();
      harness.failMediaDeletes = false;

      stores = await bootFreshStores(unlockPrimary: false);
      await stores.vault.reconcilePendingTransfersOnStartup(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );

      expect(File(paths.livePhotoPath).existsSync(), isFalse);
      expect(File(paths.liveMotionPath).existsSync(), isFalse);
      expect(File(paths.soloBgmPath).existsSync(), isFalse);
      expect(File(paths.sharedPhotoPath).existsSync(), isFalse);
      expect(File(paths.sharedMotionPath).existsSync(), isFalse);
      expect(File(paths.sharedBgmPath).existsSync(), isTrue);
      expect(stores.lib.hasPendingFileDeletions, isFalse);
      expect(harness.journals, isEmpty);
      expect(stores.vault.hasPendingTransfers, isFalse);

      // 解锁后再重试两次幂等
      await stores.vault.unlockWithPin('246810');
      await stores.vault.resumePendingTransfersIfUnlocked(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );
      await stores.vault.resumePendingTransfersIfUnlocked(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
      );
      expect(stores.vault.items.length, 2);
      expect(stores.vault.hasPendingTransfers, isFalse);

      stores.vault.dispose();
      stores.lib.dispose();
      stores.inter.dispose();
    });

    Future<
      ({
        AlbumLibraryStore lib,
        MemoryInteractionStore inter,
        VaultStore vault,
        VaultPhotoItem vaultItem,
        Set<String> initialVaultFiles,
      })
    >
    prepareVaultWithSingleRichItem() async {
      await seedRichPublicGallery();
      final stores = await bootFreshStores();
      await stores.vault.setupVault(primaryPin: '246810', decoyPin: '135790');
      final res = await stores.vault.movePhotosToVaultDetailed(
        libraryStore: stores.lib,
        interactionStore: stores.inter,
        sourceAlbumId: 'alb_solo',
        photoIds: const <String>['p_live_solo'],
      );
      expect(res.isCompleted, isTrue);
      expect(stores.vault.items.length, 1);
      final vaultItem = stores.vault.items.single;
      final initialVaultFiles = harness.primaryVaultMediaFiles();
      expect(initialVaultFiles.length, 3); // photo + motion + bgm
      return (
        lib: stores.lib,
        inter: stores.inter,
        vault: stores.vault,
        vaultItem: vaultItem,
        initialVaultFiles: initialVaultFiles,
      );
    }

    test('移出断点 A：解密暂存后、公开快照提交前中断 -> 暗室锁定态冷启立清未提交明文暂存、保持锁定且原暗室记录与 .wyvm 完好', () async {
      final setup = await prepareVaultWithSingleRichItem();
      var lib = setup.lib;
      var inter = setup.inter;
      var vault = setup.vault;
      final vaultItem = setup.vaultItem;

      // 子场景 A1：解密并移入后公开快照写盘遇 disk_full -> 即时回滚清理明文并保留暗室记录与 .wyvm
      harness.failNextWriteForFile['library_state.json'] = 'disk_full';
      await expectLater(
        vault.restorePhotosFromVaultDetailed(
          libraryStore: lib,
          interactionStore: inter,
          vaultItemIds: <String>[vaultItem.id],
        ),
        throwsA(anything),
      );
      expect(vault.lastTransferResult?.isFailed, isTrue);
      expect(lib.albumById('alb_solo'), isNull);
      expect(vault.items.length, 1);
      expect(harness.stagingFileCount(), 0);
      expect(harness.primaryVaultMediaFiles(), setup.initialVaultFiles);

      // 子场景 A2：解密暂存完成（私有暂存区已落盘明文）、尚未提交公开快照时切后台强锁并模拟强杀，
      // 刻意保留一份未提交暂存目录 + 公开日志，验证冷启动锁定态彻底清除明文暂存！
      var bgTriggered = false;
      harness.onBeforeCommitStagedRestored = (opId) {
        if (!bgTriggered) {
          bgTriggered = true;
          unawaited(vault.onAppBackgrounded());
          throw PlatformException(code: 'vault_locked');
        }
      };
      // 临时阻止异常路径立即清暂存，精准模拟强杀断电留在磁盘上的明文暂存文件
      harness.blockNextCleanupStaging = true;
      await expectLater(
        vault.restorePhotosFromVaultDetailed(
          libraryStore: lib,
          interactionStore: inter,
          vaultItemIds: <String>[vaultItem.id],
        ),
        throwsA(isA<VaultException>()),
      );
      harness.onBeforeCommitStagedRestored = null;
      harness.blockNextCleanupStaging = false;

      // 确认模拟断电后磁盘暂存区确实存在未提交明文文件
      expect(harness.stagingFileCount(), greaterThan(0));

      vault.dispose();
      lib.dispose();
      inter.dispose();
      harness.simulateProcessRestart();

      // 冷启动（锁定态）：必须立即清空所有未提交明文暂存、维持锁定态、保留原 .wyvm
      final rebooted = await bootFreshStores(unlockPrimary: false);
      lib = rebooted.lib;
      inter = rebooted.inter;
      vault = rebooted.vault;

      await vault.reconcilePendingTransfersOnStartup(
        libraryStore: lib,
        interactionStore: inter,
      );
      expect(vault.isUnlocked, isFalse);
      expect(harness.stagingFileCount(), 0);
      expect(harness.journals, isEmpty);
      expect(harness.primaryVaultMediaFiles(), setup.initialVaultFiles);
      expect(lib.albumById('alb_solo'), isNull);

      // 解锁并重放两次：原暗室条目与 3 个 .wyvm 完好无损，pendingTransfers 清空
      await vault.unlockWithPin('246810');
      await vault.resumePendingTransfersIfUnlocked(
        libraryStore: lib,
        interactionStore: inter,
      );
      await vault.resumePendingTransfersIfUnlocked(
        libraryStore: lib,
        interactionStore: inter,
      );
      expect(vault.items.length, 1);
      expect(vault.items.single.id, vaultItem.id);
      expect(vault.pendingTransfers, isEmpty);
      expect(vault.hasPendingTransfers, isFalse);
      expect(harness.primaryVaultMediaFiles(), setup.initialVaultFiles);

      vault.dispose();
      lib.dispose();
      inter.dispose();
    });

    test('移出断点 B：公开快照提交后、公开互动合并前遇 disk_full 中断 -> 冷启解锁重放两次后照片唯一、心动不双倍、悄悄话去重、原 .wyvm 清理', () async {
      final setup = await prepareVaultWithSingleRichItem();
      var lib = setup.lib;
      var inter = setup.inter;
      var vault = setup.vault;
      final vaultItem = setup.vaultItem;

      harness.failNextWriteForFile['memories_state.json'] = 'disk_full';
      final res = await vault.restorePhotosFromVaultDetailed(
        libraryStore: lib,
        interactionStore: inter,
        vaultItemIds: <String>[vaultItem.id],
      );
      expect(res.isInProgress, isTrue);
      expect(res.isCompleted, isFalse);
      expect(lib.albumById('alb_solo')?.photos.length, 1);
      expect(inter.extraHeartsFor(vaultItem.id), 0);
      expect(inter.userWhispersFor(vaultItem.id), isEmpty);
      // 尚未完成暗室索引移除前，原 .wyvm 仍完整保留
      expect(harness.primaryVaultMediaFiles(), setup.initialVaultFiles);

      // 重建 Store 模拟冷启 -> 先锁定态对账（保持锁定、不删 .wyvm）-> 解锁自动重放 + 再手动重放两次
      vault.dispose();
      lib.dispose();
      inter.dispose();
      harness.simulateProcessRestart();

      final rebooted = await bootFreshStores(unlockPrimary: false);
      lib = rebooted.lib;
      inter = rebooted.inter;
      vault = rebooted.vault;

      await vault.reconcilePendingTransfersOnStartup(
        libraryStore: lib,
        interactionStore: inter,
      );
      expect(vault.isUnlocked, isFalse);
      expect(harness.primaryVaultMediaFiles(), setup.initialVaultFiles);

      await vault.unlockWithPin('246810');
      await vault.resumePendingTransfersIfUnlocked(
        libraryStore: lib,
        interactionStore: inter,
      );
      await vault.resumePendingTransfersIfUnlocked(
        libraryStore: lib,
        interactionStore: inter,
      );

      final restoredAlbum = lib.albumById('alb_solo');
      expect(restoredAlbum, isNotNull);
      expect(restoredAlbum!.photos.length, 1);
      final restoredPhoto = restoredAlbum.photos.single;
      expect(restoredPhoto.id, vaultItem.id);
      expect(File(restoredPhoto.assetPath).existsSync(), isTrue);
      expect(
        restoredPhoto.motionVideoPath != null &&
            File(restoredPhoto.motionVideoPath!).existsSync(),
        isTrue,
      );
      expect(
        restoredAlbum.bgmPath != null &&
            File(restoredAlbum.bgmPath!).existsSync(),
        isTrue,
      );
      // 互动严格幂等：重放多次心动精确为 3、悄悄话精确为 2 条无重复！
      expect(inter.extraHeartsFor(vaultItem.id), 3);
      expect(inter.userWhispersFor(vaultItem.id).length, 2);
      // 暗室记录与原 .wyvm 全部清空
      expect(vault.items, isEmpty);
      expect(vault.pendingTransfers, isEmpty);
      expect(vault.hasPendingTransfers, isFalse);
      expect(harness.primaryVaultMediaFiles(), isEmpty);
      expect(harness.journals, isEmpty);
      expect(harness.stagingFileCount(), 0);

      vault.dispose();
      lib.dispose();
      inter.dispose();
    });

    test('移出断点 C：公开互动合并保存后、暗室索引移除前中断 -> 冷启解锁重放两次后照片唯一、互动零重复且原 .wyvm 彻底清理', () async {
      final setup = await prepareVaultWithSingleRichItem();
      var lib = setup.lib;
      var inter = setup.inter;
      var vault = setup.vault;
      final vaultItem = setup.vaultItem;

      // 移出过程：第 1 次写意图，第 2 次写 targetRestoreFiles，第 3 次是 Step 5 移除暗室条目（注入 disk_full）
      var vaultWriteCount = 0;
      harness.onBeforeWriteVaultState = (_) {
        vaultWriteCount++;
        if (vaultWriteCount == 3) {
          throw PlatformException(code: 'disk_full');
        }
      };

      final res = await vault.restorePhotosFromVaultDetailed(
        libraryStore: lib,
        interactionStore: inter,
        vaultItemIds: <String>[vaultItem.id],
      );
      harness.onBeforeWriteVaultState = null;

      expect(res.isInProgress, isTrue);
      expect(res.isCompleted, isFalse);
      expect(lib.albumById('alb_solo')?.photos.length, 1);
      expect(inter.extraHeartsFor(vaultItem.id), 3);
      expect(inter.userWhispersFor(vaultItem.id).length, 2);
      expect(vault.items.length, 1);
      expect(harness.primaryVaultMediaFiles(), setup.initialVaultFiles);

      // 重建 Store 模拟冷启 -> 解锁自动重放 + 再手动重放两次
      vault.dispose();
      lib.dispose();
      inter.dispose();
      harness.simulateProcessRestart();

      final rebooted = await bootFreshStores(unlockPrimary: false);
      lib = rebooted.lib;
      inter = rebooted.inter;
      vault = rebooted.vault;

      await vault.reconcilePendingTransfersOnStartup(
        libraryStore: lib,
        interactionStore: inter,
      );
      await vault.unlockWithPin('246810');
      await vault.resumePendingTransfersIfUnlocked(
        libraryStore: lib,
        interactionStore: inter,
      );
      await vault.resumePendingTransfersIfUnlocked(
        libraryStore: lib,
        interactionStore: inter,
      );

      expect(lib.albumById('alb_solo')?.photos.length, 1);
      expect(inter.extraHeartsFor(vaultItem.id), 3);
      expect(inter.userWhispersFor(vaultItem.id).length, 2);
      expect(vault.items, isEmpty);
      expect(vault.pendingTransfers, isEmpty);
      expect(vault.hasPendingTransfers, isFalse);
      expect(harness.primaryVaultMediaFiles(), isEmpty);
      expect(harness.journals, isEmpty);
      expect(harness.stagingFileCount(), 0);

      vault.dispose();
      lib.dispose();
      inter.dispose();
    });

    test('移出断点 D：暗室索引移除后、删除原 .wyvm 前失败 -> 报告 inProgress 且保留待清理密文队列，重启解锁重放后彻底清理原 .wyvm', () async {
      final setup = await prepareVaultWithSingleRichItem();
      var lib = setup.lib;
      var inter = setup.inter;
      var vault = setup.vault;
      final vaultItem = setup.vaultItem;

      // 注入原生 deleteVaultMedia 失败，验证 Step 5 移除暗室索引后 Step 6 不会吞错伪报 completed，也不会泄露孤儿 .wyvm
      harness.failVaultMediaDeletes = true;
      final res = await vault.restorePhotosFromVaultDetailed(
        libraryStore: lib,
        interactionStore: inter,
        vaultItemIds: <String>[vaultItem.id],
      );
      expect(res.isInProgress, isTrue);
      expect(res.isCompleted, isFalse);
      expect(vault.lastTransferResult?.isInProgress, isTrue);
      expect(vault.items, isEmpty);
      expect(vault.hasPendingTransfers, isTrue);
      expect(harness.primaryVaultMediaFiles(), setup.initialVaultFiles);

      // 解除 deleteVaultMedia 故障并重建 Store 模拟重启 -> 解锁后自动重放收尾 + 再重放一次幂等
      vault.dispose();
      lib.dispose();
      inter.dispose();
      harness.simulateProcessRestart();
      harness.failVaultMediaDeletes = false;

      final rebooted = await bootFreshStores(unlockPrimary: false);
      lib = rebooted.lib;
      inter = rebooted.inter;
      vault = rebooted.vault;

      await vault.reconcilePendingTransfersOnStartup(
        libraryStore: lib,
        interactionStore: inter,
      );
      expect(vault.isUnlocked, isFalse);
      // 锁定态无密钥不触碰暗室密文
      expect(harness.primaryVaultMediaFiles(), setup.initialVaultFiles);

      await vault.unlockWithPin('246810');
      await vault.resumePendingTransfersIfUnlocked(
        libraryStore: lib,
        interactionStore: inter,
      );
      await vault.resumePendingTransfersIfUnlocked(
        libraryStore: lib,
        interactionStore: inter,
      );

      expect(lib.albumById('alb_solo')?.photos.length, 1);
      expect(inter.extraHeartsFor(vaultItem.id), 3);
      expect(inter.userWhispersFor(vaultItem.id).length, 2);
      expect(vault.items, isEmpty);
      expect(vault.hasPendingTransfers, isFalse);
      expect(harness.primaryVaultMediaFiles(), isEmpty);
      expect(harness.journals, isEmpty);
      expect(harness.stagingFileCount(), 0);

      vault.dispose();
      lib.dispose();
      inter.dispose();
    });
  });

  // =========================================================================
  // Group 7: 阶段 3（项 5 回收站持久化确认 + 项 7 连拍只比较下一张 + 项 8 「恢复的回忆」）
  // =========================================================================
  group('Group 7: 阶段 3（项 5 回收站持久化 + 项 7 连拍单对比较 + 项 8 恢复的回忆）', () {
    late Directory stage3Dir;
    late _TransactionalVaultHarness harness;

    setUp(() async {
      stage3Dir = await Directory.systemTemp.createTemp('v70_stage3_');
      harness = _TransactionalVaultHarness(stage3Dir);
      harness.install();
    });

    tearDown(() async {
      _clearAllMockChannels();
      if (await stage3Dir.exists()) {
        await stage3Dir.delete(recursive: true);
      }
    });

    Future<AlbumLibraryStore> rebootLibraryStore() async {
      final store = AlbumLibraryStore(
        useDetailedStorage: true,
        extractPalette: _stubPalette,
      );
      await store.load();
      return store;
    }

    test('项 5：软删/还原/撤销/彻底删除注入 disk_full 均返回失败且回滚一致，解除后重试立即可读', () async {
      final p1Path = await _createTempPhotoFile(harness.photosDir, 's3_p1.photo');
      final p2Path = await _createTempPhotoFile(harness.photosDir, 's3_p2.photo');
      final p3Path = await _createTempPhotoFile(harness.photosDir, 's3_p3.photo');

      final albA = _makeAlbum(
        id: 'alb_s3_a',
        title: '持久化相册 A',
        photos: <PhotoItem>[
          _makePhoto(id: 'p_s3_1', assetPath: p1Path, caption: '照片 1'),
          _makePhoto(id: 'p_s3_2', assetPath: p2Path, caption: '照片 2'),
        ],
      );
      final albB = _makeAlbum(
        id: 'alb_s3_b',
        title: '持久化相册 B',
        photos: <PhotoItem>[
          _makePhoto(id: 'p_s3_3', assetPath: p3Path, caption: '照片 3'),
        ],
      );

      harness.storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
        'albums': <Map<String, dynamic>>[albA.toJson(), albB.toJson()],
        'customCategories': const <String>[],
        'spaceSaverEnabled': false,
        'motionSoundEnabled': false,
        'galleryTheme': 'mist_silk',
      });

      var store = await rebootLibraryStore();
      expect(store.albumById('alb_s3_a')?.photos.length, 2);
      expect(store.trashItems, isEmpty);

      // 1) 单图软删注入 disk_full -> 抛 AlbumDeletionException(committed: false)，内存与重启后均保持原态
      harness.failNextWriteForFile['library_state.json'] = 'disk_full';
      await expectLater(
        store.softDeletePhotos(
          albumId: 'alb_s3_a',
          photoIds: const <String>['p_s3_1'],
        ),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            isFalse,
          ),
        ),
      );
      expect(store.albumById('alb_s3_a')?.photos.length, 2);
      expect(store.trashItems, isEmpty);
      expect(File(p1Path).existsSync(), isTrue);

      store.dispose();
      store = await rebootLibraryStore();
      expect(store.albumById('alb_s3_a')?.photos.length, 2);
      expect(store.trashItems, isEmpty);

      // 2) 整册软删注入 disk_full -> 同样失败回滚且物理文件保留
      harness.failNextWriteForFile['library_state.json'] = 'disk_full';
      await expectLater(
        store.softDeleteAlbum('alb_s3_b'),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            isFalse,
          ),
        ),
      );
      expect(store.albumById('alb_s3_b'), isNotNull);
      expect(store.trashItems, isEmpty);
      expect(File(p3Path).existsSync(), isTrue);

      // 解除故障后重试单图软删与整册软删 -> 重建 Store 验证立即落盘可读
      final batchPhoto = await store.softDeletePhotos(
        albumId: 'alb_s3_a',
        photoIds: const <String>['p_s3_1'],
      );
      expect(batchPhoto, isNotNull);
      final batchAlbum = await store.softDeleteAlbum('alb_s3_b');
      expect(batchAlbum, isNotNull);

      store.dispose();
      store = await rebootLibraryStore();
      expect(store.albumById('alb_s3_a')?.photos.map((p) => p.id), <String>[
        'p_s3_2',
      ]);
      expect(store.albumById('alb_s3_b'), isNull);
      expect(store.trashItems.length, 2);
      expect(File(p1Path).existsSync(), isTrue);
      expect(File(p3Path).existsSync(), isTrue);

      // 3) 撤销（restoreTrashBatch）注入 disk_full -> 失败回滚，重启仍在回收站
      harness.failNextWriteForFile['library_state.json'] = 'disk_full';
      await expectLater(
        store.restoreTrashBatch(batchPhoto!),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            isFalse,
          ),
        ),
      );
      expect(store.albumById('alb_s3_a')?.photos.length, 1);
      expect(store.trashItems.length, 2);

      store.dispose();
      store = await rebootLibraryStore();
      expect(store.albumById('alb_s3_a')?.photos.length, 1);
      expect(store.trashItems.length, 2);

      // 解除故障后重试撤销 -> 重建 Store 验证立即可读
      final restoredBatchCount = await store.restoreTrashBatch(batchPhoto);
      expect(restoredBatchCount, 1);
      store.dispose();
      store = await rebootLibraryStore();
      expect(store.albumById('alb_s3_a')?.photos.length, 2);
      expect(store.trashItems.length, 1);

      // 4) 回收站单项恢复（restoreTrashItems）注入 disk_full -> 失败回滚，解除后重试成功
      final albumTrashId = store.trashItems.single.id;
      harness.failNextWriteForFile['library_state.json'] = 'disk_full';
      await expectLater(
        store.restoreTrashItems(<String>[albumTrashId]),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            isFalse,
          ),
        ),
      );
      expect(store.albumById('alb_s3_b'), isNull);
      expect(store.trashItems.length, 1);

      final restoredAlbumCount = await store.restoreTrashItems(<String>[
        albumTrashId,
      ]);
      expect(restoredAlbumCount, 1);
      store.dispose();
      store = await rebootLibraryStore();
      expect(store.albumById('alb_s3_b')?.photos.length, 1);
      expect(store.trashItems, isEmpty);

      // 5) 彻底删除（purgeTrashItems & emptyTrash）Step 1 快照注入 disk_full -> 失败回滚且绝不删物理文件
      await store.softDeletePhotos(
        albumId: 'alb_s3_a',
        photoIds: const <String>['p_s3_1'],
      );
      await store.softDeleteAlbum('alb_s3_b');
      expect(store.trashItems.length, 2);

      final photoTrashId = store.trashItems
          .firstWhere((e) => e.kind == TrashItemKind.photo)
          .id;
      harness.failNextWriteForFile['library_state.json'] = 'disk_full';
      await expectLater(
        store.purgeTrashItems(<String>[photoTrashId]),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            isFalse,
          ),
        ),
      );
      expect(store.trashItems.length, 2);
      expect(File(p1Path).existsSync(), isTrue);

      store.dispose();
      store = await rebootLibraryStore();
      expect(store.trashItems.length, 2);
      expect(File(p1Path).existsSync(), isTrue);

      // emptyTrash 同样注入 disk_full -> 失败回滚且物理文件全部完好
      harness.failNextWriteForFile['library_state.json'] = 'disk_full';
      await expectLater(
        store.emptyTrash(),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            isFalse,
          ),
        ),
      );
      expect(store.trashItems.length, 2);
      expect(File(p1Path).existsSync(), isTrue);
      expect(File(p3Path).existsSync(), isTrue);

      // 解除 disk_full 后重试 emptyTrash -> 重建 Store 验证回收站已清空且物理照片彻底删除
      final purged = await store.emptyTrash();
      expect(purged, 2);
      store.dispose();
      store = await rebootLibraryStore();
      expect(store.trashItems, isEmpty);
      expect(File(p1Path).existsSync(), isFalse);
      expect(File(p3Path).existsSync(), isFalse);
      expect(File(p2Path).existsSync(), isTrue);

      store.dispose();
    });

    test('项 5：彻底删除仅失败物理清理 -> 抛 AlbumDeletionException(committed: true)，重启解除故障后自动补删', () async {
      final p1Path = await _createTempPhotoFile(
        harness.photosDir,
        's3_purge_fail.photo',
      );
      final m1Path = await _createTempDummyFile(
        harness.photosDir,
        's3_purge_fail.motion.mp4',
      );
      final alb = _makeAlbum(
        id: 'alb_s3_purge',
        title: '物理清理重试测试',
        photos: <PhotoItem>[
          _makePhoto(
            id: 'p_purge_1',
            assetPath: p1Path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            motionVideoPath: m1Path,
          ),
        ],
      );
      harness.storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
        'albums': <Map<String, dynamic>>[alb.toJson()],
        'customCategories': const <String>[],
        'spaceSaverEnabled': false,
        'motionSoundEnabled': false,
        'galleryTheme': 'mist_silk',
      });

      var store = await rebootLibraryStore();
      await store.softDeletePhotos(
        albumId: 'alb_s3_purge',
        photoIds: const <String>['p_purge_1'],
      );
      final trashId = store.trashItems.single.id;

      // 仅让物理文件删除失败，快照写盘正常成功
      harness.failMediaDeletes = true;
      await expectLater(
        store.purgeTrashItems(<String>[trashId]),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            isTrue,
          ),
        ),
      );
      // 条目保持已删、持久化重试队列非空、物理文件暂存磁盘
      expect(store.trashItems, isEmpty);
      expect(store.hasPendingFileDeletions, isTrue);
      expect(File(p1Path).existsSync(), isTrue);
      expect(File(m1Path).existsSync(), isTrue);

      // 解除物理删除故障并重建 Store 模拟重启 -> 自动补做清理
      store.dispose();
      harness.failMediaDeletes = false;
      store = await rebootLibraryStore();
      expect(store.trashItems, isEmpty);
      await store.flushPendingFileDeletionsNow();
      expect(store.hasPendingFileDeletions, isFalse);
      expect(File(p1Path).existsSync(), isFalse);
      expect(File(m1Path).existsSync(), isFalse);

      store.dispose();
    });

    testWidgets('项 7：连拍推荐只比较下一张有效照片（不越张、淘汰后衔接下一张、撤回还原、末张与无拍摄时间边界）', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final p1Path = '${harness.photosDir.path}${Platform.pathSeparator}t7_1.photo';
      final p2Path = '${harness.photosDir.path}${Platform.pathSeparator}t7_2.photo';
      final p3Path = '${harness.photosDir.path}${Platform.pathSeparator}t7_3.photo';
      final p4Path = '${harness.photosDir.path}${Platform.pathSeparator}t7_4.photo';
      File(p1Path).writeAsBytesSync(_kSampleGifBytes, flush: true);
      File(p2Path).writeAsBytesSync(_kSampleGifBytes, flush: true);
      File(p3Path).writeAsBytesSync(_kSampleGifBytes, flush: true);
      File(p4Path).writeAsBytesSync(_kSampleGifBytes, flush: true);

      final baseMs = DateTime(2026, 5, 20, 12, 0, 0).millisecondsSinceEpoch;
      // 场景 1：3 张照片 [s1, s2, s3] — s1 与 s2 不相似（差 2h + dHash 距离 64），但 s1 与 s3 高度相似（同 dHash + 差 3s）
      final albSkip = _makeAlbum(
        id: 'alb_t7_skip',
        title: '三张不越张相册',
        photos: <PhotoItem>[
          _makePhoto(
            id: 's1',
            assetPath: p1Path,
            caption: '第一张主角',
            takenAtMs: baseMs,
            dHash: '0000000000000000',
          ),
          _makePhoto(
            id: 's2',
            assetPath: p2Path,
            caption: '第二张无关',
            takenAtMs: baseMs + 7200 * 1000,
            dHash: 'ffffffffffffffff',
          ),
          _makePhoto(
            id: 's3',
            assetPath: p3Path,
            caption: '第三张高度相似',
            takenAtMs: baseMs + 3000,
            dHash: '0000000000000001',
          ),
        ],
      );

      // 场景 2：4 张同会话淘汰与撤回链 [c0, c1, c2, c3]：
      // c0 与 c1 相似，c0 与 c2 不相似，c0 与 c3 高度相似；
      // 另配 3 张全相似链 [b1, b2, b3] 验证淘汰 b2 后 b3 立即成为候选且撤回恢复 b2！
      final albChain3 = _makeAlbum(
        id: 'alb_t7_chain3',
        title: '三张连续淘汰相册',
        photos: <PhotoItem>[
          _makePhoto(
            id: 'b1',
            assetPath: p1Path,
            caption: '连拍一号',
            takenAtMs: baseMs,
            dHash: '1111111111111110',
          ),
          _makePhoto(
            id: 'b2',
            assetPath: p2Path,
            caption: '连拍二号',
            takenAtMs: baseMs + 2000,
            dHash: '1111111111111111',
          ),
          _makePhoto(
            id: 'b3',
            assetPath: p3Path,
            caption: '连拍三号',
            takenAtMs: baseMs + 4000,
            dHash: '1111111111111112',
          ),
        ],
      );

      final albChain4 = _makeAlbum(
        id: 'alb_t7_chain4',
        title: '四张淘汰防越张相册',
        photos: <PhotoItem>[
          _makePhoto(
            id: 'c0',
            assetPath: p1Path,
            caption: '四张首张',
            takenAtMs: baseMs,
            dHash: '0000000000000000',
          ),
          _makePhoto(
            id: 'c1',
            assetPath: p2Path,
            caption: '四张次张相似',
            takenAtMs: baseMs + 2000,
            dHash: '0000000000000001',
          ),
          _makePhoto(
            id: 'c2',
            assetPath: p3Path,
            caption: '四张第三不相似',
            takenAtMs: baseMs + 9000 * 1000,
            dHash: 'ffffffffffffffff',
          ),
          _makePhoto(
            id: 'c3',
            assetPath: p4Path,
            caption: '四张末张高度相似',
            takenAtMs: baseMs + 3000,
            dHash: '0000000000000002',
          ),
        ],
      );

      // 场景 3：无拍摄时间（takenAtMs == null）边界：
      // nt1 与 nt2 无拍摄时间但 dHash 汉明距离 = 1（应推荐）；nt2 与 nt3 均无拍摄时间且无 dHash（不应误推）
      final albNoTime = _makeAlbum(
        id: 'alb_t7_notime',
        title: '无拍摄时间相册',
        photos: <PhotoItem>[
          _makePhoto(
            id: 'nt1',
            assetPath: p1Path,
            caption: '无时间一',
            dHash: '0000000000000000',
          ),
          _makePhoto(
            id: 'nt2',
            assetPath: p2Path,
            caption: '无时间二',
            dHash: '0000000000000001',
          ),
          _makePhoto(
            id: 'nt3',
            assetPath: p3Path,
            caption: '无时间三无哈希',
          ),
        ],
      );

      harness.storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
        'albums': <Map<String, dynamic>>[
          albSkip.toJson(),
          albChain3.toJson(),
          albChain4.toJson(),
          albNoTime.toJson(),
        ],
        'customCategories': const <String>[],
        'spaceSaverEnabled': false,
        'motionSoundEnabled': false,
        'galleryTheme': 'mist_silk',
      });

      final store = await rebootLibraryStore();
      final inter = MemoryInteractionStore(useDetailedStorage: true);
      await inter.load();

      // 1) 三张不越张：s1 面对 s2（不相似）严禁推荐 s3；淘汰 s2 后再看 s1，s3 立刻成为候选！
      await tester.pumpWidget(
        _wrapApp(
          disableAnimations: true,
          home: QuickTriagePage(
            key: const ValueKey<String>('t7_skip_before'),
            albumId: 'alb_t7_skip',
            libraryStore: store,
            interactionStore: inter,
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('triage_compare_capsule')), findsNothing);

      // 推进至末张 s3：无下一张 -> 无推荐
      await tester.tap(find.byKey(const Key('triage_keep_btn')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('triage_keep_btn')));
      await tester.pump();
      expect(find.byKey(const Key('triage_compare_capsule')), findsNothing);

      // 淘汰第二张 s2 后，s1 的下一张有效照片变为 s3 -> 立刻出现连拍推荐胶囊！
      await store.softDeletePhotos(
        albumId: 'alb_t7_skip',
        photoIds: const <String>['s2'],
      );
      await tester.pumpWidget(
        _wrapApp(
          disableAnimations: true,
          home: QuickTriagePage(
            key: const ValueKey<String>('t7_skip_after'),
            albumId: 'alb_t7_skip',
            libraryStore: store,
            interactionStore: inter,
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('triage_compare_capsule')), findsOneWidget);

      // 2) 同会话对比淘汰第二张 -> 第三张自动顶上成为候选；点撤回后第二张恢复为候选！
      await tester.pumpWidget(
        _wrapApp(
          disableAnimations: true,
          home: QuickTriagePage(
            key: const ValueKey<String>('t7_chain3'),
            albumId: 'alb_t7_chain3',
            libraryStore: store,
            interactionStore: inter,
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('triage_compare_capsule')), findsOneWidget);

      // 打开对比页确认右侧是 b2 -> 淘汰右侧 b2
      await tester.tap(find.byKey(const Key('triage_compare_capsule')));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoComparePage), findsOneWidget);
      expect(
        tester.widget<PhotoComparePage>(find.byType(PhotoComparePage)).photoB.id,
        'b2',
      );
      await tester.tap(find.byKey(const Key('compare_eliminate_b_btn')));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoComparePage), findsNothing);

      // 返回滑卡页仍停在 b1，此时 b2 已淘汰，下一张有效照自动切为 b3 -> 仍有推荐且打开对比右侧变为 b3！
      expect(find.byKey(const Key('triage_compare_capsule')), findsOneWidget);
      await tester.tap(find.byKey(const Key('triage_compare_capsule')));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoComparePage), findsOneWidget);
      expect(
        tester.widget<PhotoComparePage>(find.byType(PhotoComparePage)).photoB.id,
        'b3',
      );
      Navigator.of(tester.element(find.byType(PhotoComparePage))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(PhotoComparePage), findsNothing);

      // 点击撤回恢复 b2 -> 再次进对比页确认候选还原为 b2
      await tester.tap(find.byKey(const Key('triage_undo_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('triage_compare_capsule')), findsOneWidget);
      await tester.tap(find.byKey(const Key('triage_compare_capsule')));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoComparePage), findsOneWidget);
      expect(
        tester.widget<PhotoComparePage>(find.byType(PhotoComparePage)).photoB.id,
        'b2',
      );
      Navigator.of(tester.element(find.byType(PhotoComparePage))).pop();
      await tester.pumpAndSettle();

      // 3) 四张淘汰防越张：c0~c1 -> 淘汰 c1 后下一张变为 c2（不相似，即便 c3 相似）-> 胶囊立刻消失；撤回 c1 -> 胶囊恢复
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(
        _wrapApp(
          disableAnimations: true,
          home: QuickTriagePage(
            key: const ValueKey<String>('t7_chain4'),
            albumId: 'alb_t7_chain4',
            libraryStore: store,
            interactionStore: inter,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('triage_compare_capsule')), findsOneWidget);
      await tester.tap(find.byKey(const Key('triage_compare_capsule')));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoComparePage), findsOneWidget);
      await tester.tap(find.byKey(const Key('compare_eliminate_b_btn')));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoComparePage), findsNothing);
      expect(find.byKey(const Key('triage_compare_capsule')), findsNothing);
      await tester.tap(find.byKey(const Key('triage_undo_btn')));
      await tester.pump();
      expect(find.byKey(const Key('triage_compare_capsule')), findsOneWidget);

      // 4) 无拍摄时间边界：nt1->nt2 靠 dHash 推荐；推进到 nt2->nt3（无时间无 dHash）不误推；末张 nt3 无推荐
      await tester.pumpWidget(
        _wrapApp(
          disableAnimations: true,
          home: QuickTriagePage(
            key: const ValueKey<String>('t7_notime'),
            albumId: 'alb_t7_notime',
            libraryStore: store,
            interactionStore: inter,
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('triage_compare_capsule')), findsOneWidget);
      await tester.tap(find.byKey(const Key('triage_keep_btn')));
      await tester.pump();
      expect(find.byKey(const Key('triage_compare_capsule')), findsNothing);
      await tester.tap(find.byKey(const Key('triage_keep_btn')));
      await tester.pump();
      expect(find.byKey(const Key('triage_compare_capsule')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      store.dispose();
      inter.dispose();
    });

    testWidgets('项 7：1,000 张相册连续推进且每次候选仅比较 1 对（O(1) 行为与源码契约双验）', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // 源码静态契约锁：QuickTriagePage 严禁调用全量扫描 findSimilarCandidate，且 _recomputeSimilarCandidate 仅比较 1 对
      final triageSrc = File(
        'lib/pages/quick_triage_page.dart',
      ).readAsStringSync();
      expect(triageSrc.contains('findSimilarCandidate'), isFalse);
      final recomputeMatch = RegExp(
        r'void _recomputeSimilarCandidate\(\)\s*\{[\s\S]*?\n  \}',
      ).firstMatch(triageSrc);
      expect(recomputeMatch, isNotNull);
      final recomputeBody = recomputeMatch!.group(0)!;
      expect(
        RegExp(r'arePhotosSimilar\(').allMatches(recomputeBody).length,
        1,
      );
      expect(RegExp(r'\b(for|while)\s*\(').hasMatch(recomputeBody), isFalse);

      // 构造 1,000 张相册：每对 (2k, 2k+1) 相似，(2k+1, 2k+2) 不相似
      final photoPath =
          '${harness.photosDir.path}${Platform.pathSeparator}t7_1000.photo';
      File(photoPath).writeAsBytesSync(_kSampleGifBytes, flush: true);
      final startMs = DateTime(2026, 1, 1, 8, 0, 0).millisecondsSinceEpoch;
      final photos = List<PhotoItem>.generate(1000, (i) {
        final pairIdx = i ~/ 2;
        final isSecondInPair = i.isOdd;
        final pairBaseMs = startMs + pairIdx * 3600 * 1000;
        final hashPrefix = (pairIdx % 2 == 0) ? '00000000' : 'ffffffff';
        final hashSuffix = isSecondInPair ? '00000001' : '00000000';
        return _makePhoto(
          id: 'p1000_$i',
          assetPath: photoPath,
          caption: '连拍千张 #$i',
          takenAtMs: pairBaseMs + (isSecondInPair ? 3000 : 0),
          dHash: '$hashPrefix$hashSuffix',
        );
      });
      final album1000 = _makeAlbum(
        id: 'alb_t7_1000',
        title: '千张相册压测',
        photos: photos,
      );

      harness.storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
        'albums': <Map<String, dynamic>>[album1000.toJson()],
        'customCategories': const <String>[],
        'spaceSaverEnabled': false,
        'motionSoundEnabled': false,
        'galleryTheme': 'mist_silk',
      });

      final store = await rebootLibraryStore();
      final inter = MemoryInteractionStore(useDetailedStorage: true);
      await inter.load();

      await tester.pumpWidget(
        _wrapApp(
          disableAnimations: true,
          home: QuickTriagePage(
            albumId: 'alb_t7_1000',
            libraryStore: store,
            interactionStore: inter,
          ),
        ),
      );
      await tester.pump();

      final sw = Stopwatch()..start();
      // 完整连续推进全部 1,000 张，逐抽样点验证相邻推荐与末张边界
      final keepBtn = find.byKey(const Key('triage_keep_btn'));
      for (var i = 0; i < 1000; i++) {
        if (i == 0 || i == 250 || i == 500 || i == 998) {
          expect(
            find.byKey(const Key('triage_compare_capsule')),
            findsOneWidget,
            reason: '偶数索引 $i 与下一张 ${i + 1} 相似，应浮现推荐胶囊',
          );
        } else if (i == 1 || i == 251 || i == 501 || i == 999) {
          expect(
            find.byKey(const Key('triage_compare_capsule')),
            findsNothing,
            reason: '奇数或末张索引 $i 不应出现推荐胶囊',
          );
        }
        await tester.tap(keepBtn);
        await tester.pump();
      }
      sw.stop();

      // 全部 1,000 张推进完成后展示完成页主按钮
      expect(find.byKey(const Key('triage_finish_primary_btn')), findsOneWidget);
      expect(sw.elapsedMilliseconds, lessThan(20000));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      store.dispose();
      inter.dispose();
    });

    test('项 8：两本同名相册隔离恢复至「恢复的回忆」+ 原册存在直回 + 批量含整册/单图恢复 + 空封面自动补位', () async {
      final k1Path = await _createTempPhotoFile(harness.photosDir, 'k1.photo');
      final k2Path = await _createTempPhotoFile(harness.photosDir, 'k2.photo');
      final k3Path = await _createTempPhotoFile(harness.photosDir, 'k3.photo');
      final k4Path = await _createTempPhotoFile(harness.photosDir, 'k4.photo');
      final k5Path = await _createTempPhotoFile(harness.photosDir, 'k5.photo');

      // 两本完全同名的相册（不同 albumId），用于证明绝不按标题误合他册！
      final kyoto1 = _makeAlbum(
        id: 'alb_kyoto_1',
        title: '春日京都',
        photos: <PhotoItem>[
          _makePhoto(id: 'p_k1', assetPath: k1Path, caption: '京都一册照 1'),
          _makePhoto(id: 'p_k2', assetPath: k2Path, caption: '京都一册照 2'),
        ],
      );
      final kyoto2 = _makeAlbum(
        id: 'alb_kyoto_2',
        title: '春日京都',
        photos: <PhotoItem>[
          _makePhoto(id: 'p_k3', assetPath: k3Path, caption: '京都二册保留照'),
        ],
      );
      // 第三本相册用于测试「原册存在且空封面时自动补位封面」与「整册+单图同批恢复」
      final singleCoverAlbum = _makeAlbum(
        id: 'alb_empty_cover',
        title: '空封面补位相册',
        photos: <PhotoItem>[
          _makePhoto(id: 'p_k4', assetPath: k4Path, caption: '唯一封面照'),
        ],
      );
      final batchAlbum = _makeAlbum(
        id: 'alb_batch_whole',
        title: '整册与单图合批测试',
        photos: <PhotoItem>[
          _makePhoto(id: 'p_k5', assetPath: k5Path, caption: '合批照片'),
        ],
      );

      harness.storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
        'albums': <Map<String, dynamic>>[
          kyoto1.toJson(),
          kyoto2.toJson(),
          singleCoverAlbum.toJson(),
          batchAlbum.toJson(),
        ],
        'customCategories': const <String>[],
        'spaceSaverEnabled': false,
        'motionSoundEnabled': false,
        'galleryTheme': 'mist_silk',
      });

      var store = await rebootLibraryStore();

      // 1) 从第一本「春日京都」软删 p_k1，再彻底删除第一本「春日京都」（令原册 alb_kyoto_1 彻底缺失）
      await store.softDeletePhotos(
        albumId: 'alb_kyoto_1',
        photoIds: const <String>['p_k1'],
      );
      final pK1TrashId = store.trashItems
          .firstWhere((t) => t.photo?.id == 'p_k1')
          .id;
      await store.softDeleteAlbum('alb_kyoto_1');
      final albK1TrashId = store.trashItems
          .firstWhere((t) => t.kind == TrashItemKind.album && t.originalAlbumId == 'alb_kyoto_1')
          .id;
      await store.purgeTrashItems(<String>[albK1TrashId]);
      expect(store.albumById('alb_kyoto_1'), isNull);

      // 恢复 p_k1：严禁误入同名第二本 alb_kyoto_2，必须进入稳定 ID「恢复的回忆」！
      final restoredMissing = await store.restoreTrashItems(<String>[
        pK1TrashId,
      ]);
      expect(restoredMissing, 1);

      final kyoto2After = store.albumById('alb_kyoto_2')!;
      expect(kyoto2After.photos.map((p) => p.id).toList(), <String>['p_k3']);
      expect(kyoto2After.coverPhotoId, 'p_k3');

      final recoveredAlbum = store.albumById(
        AlbumLibraryStore.recoveredMemoriesAlbumId,
      );
      expect(recoveredAlbum, isNotNull);
      expect(recoveredAlbum!.title, AlbumLibraryStore.recoveredMemoriesAlbumTitle);
      expect(recoveredAlbum.title, '恢复的回忆');
      expect(recoveredAlbum.photos.map((p) => p.id).toList(), <String>['p_k1']);
      expect(recoveredAlbum.coverPhotoId, 'p_k1');

      // 2) 原册存在且空封面（软删 alb_empty_cover 唯一照片令 coverPhotoId == ''）-> 恢复回原册并自动补位封面！
      await store.softDeletePhotos(
        albumId: 'alb_empty_cover',
        photoIds: const <String>['p_k4'],
      );
      expect(store.albumById('alb_empty_cover')!.photos, isEmpty);
      expect(store.albumById('alb_empty_cover')!.coverPhotoId, isEmpty);
      final pK4TrashId = store.trashItems
          .firstWhere((t) => t.photo?.id == 'p_k4')
          .id;

      // 3) 批量恢复：同时软删 alb_batch_whole 的单图 p_k5 后再软删空整册 alb_batch_whole，
      // 再同批恢复 [pK4TrashId, pK5TrashId, wholeBatchTrashId]，验证整册优先且单图全部回各自原册
      await store.softDeletePhotos(
        albumId: 'alb_batch_whole',
        photoIds: const <String>['p_k5'],
      );
      final pK5TrashId = store.trashItems
          .firstWhere((t) => t.photo?.id == 'p_k5')
          .id;
      await store.softDeleteAlbum('alb_batch_whole');
      final wholeBatchTrashId = store.trashItems
          .firstWhere(
            (t) =>
                t.kind == TrashItemKind.album &&
                t.originalAlbumId == 'alb_batch_whole',
          )
          .id;

      final batchRestoredCount = await store.restoreTrashItems(<String>[
        pK4TrashId,
        pK5TrashId,
        wholeBatchTrashId,
      ]);
      expect(batchRestoredCount, 3);

      // 重建 Store 验证全部落盘结果一致
      store.dispose();
      store = await rebootLibraryStore();

      final emptyCoverAfter = store.albumById('alb_empty_cover')!;
      expect(emptyCoverAfter.photos.map((p) => p.id).toList(), <String>[
        'p_k4',
      ]);
      expect(emptyCoverAfter.coverPhotoId, 'p_k4');

      final wholeBatchAfter = store.albumById('alb_batch_whole')!;
      expect(wholeBatchAfter.photos.map((p) => p.id).toList(), <String>[
        'p_k5',
      ]);
      expect(wholeBatchAfter.coverPhotoId, 'p_k5');

      // 「恢复的回忆」仅包含原册缺失的 p_k1，且 alb_kyoto_2 始终保持原样
      expect(
        store
            .albumById(AlbumLibraryStore.recoveredMemoriesAlbumId)!
            .photos
            .map((p) => p.id)
            .toList(),
        <String>['p_k1'],
      );
      expect(store.albumById('alb_kyoto_2')!.photos.map((p) => p.id).toList(), <
        String
      >['p_k3']);

      // 再次从另一本已删除相册恢复单图 -> 必须复用同一稳定 ID「恢复的回忆」，绝不重复新建第二本！
      await store.softDeletePhotos(
        albumId: 'alb_batch_whole',
        photoIds: const <String>['p_k5'],
      );
      final pK5TrashAgain = store.trashItems
          .firstWhere((t) => t.photo?.id == 'p_k5')
          .id;
      await store.softDeleteAlbum('alb_batch_whole');
      final albAgainTrash = store.trashItems
          .firstWhere(
            (t) =>
                t.kind == TrashItemKind.album &&
                t.originalAlbumId == 'alb_batch_whole',
          )
          .id;
      await store.purgeTrashItems(<String>[albAgainTrash]);
      await store.restoreTrashItems(<String>[pK5TrashAgain]);

      final recoveredMatches = store.albums
          .where((a) => a.albumId == AlbumLibraryStore.recoveredMemoriesAlbumId)
          .toList();
      expect(recoveredMatches.length, 1);
      expect(recoveredMatches.single.photos.map((p) => p.id).toList(), <String>[
        'p_k1',
        'p_k5',
      ]);

      store.dispose();
    });
  });
}

/// 真实临时目录驱动的高保真原生通道仿真器（覆盖全部 9 个暗室迁移事务通道方法与断点故障注入）。
class _TransactionalVaultHarness {
  _TransactionalVaultHarness(this.rootDir)
    : photosDir = Directory(
        '${rootDir.path}${Platform.pathSeparator}user_photos',
      )..createSync(recursive: true),
      audioDir = Directory('${rootDir.path}${Platform.pathSeparator}user_audio')
        ..createSync(recursive: true),
      stagingRoot = Directory(
        '${rootDir.path}${Platform.pathSeparator}vault_staging',
      )..createSync(recursive: true),
      vaultPrimaryDir = Directory(
        '${rootDir.path}${Platform.pathSeparator}vault_media${Platform.pathSeparator}primary',
      )..createSync(recursive: true),
      vaultDecoyDir = Directory(
        '${rootDir.path}${Platform.pathSeparator}vault_media${Platform.pathSeparator}decoy',
      )..createSync(recursive: true);

  final Directory rootDir;
  final Directory photosDir;
  final Directory audioDir;
  final Directory stagingRoot;
  final Directory vaultPrimaryDir;
  final Directory vaultDecoyDir;

  final Map<String, String> storageFiles = <String, String>{};
  final Map<String, String> failNextWriteForFile = <String, String>{};
  final Map<String, String> vaultStateByMode = <String, String>{};
  final Map<String, Map<String, Object?>> journals =
      <String, Map<String, Object?>>{};

  bool initialized = false;
  bool unlocked = false;
  String mode = 'none';
  String primaryPin = '';
  String? decoyPin;

  bool failMediaDeletes = false;
  bool failVaultMediaDeletes = false;
  bool blockNextCleanupStaging = false;

  void Function(String fileName)? onAfterStorageWrite;
  void Function(String json)? onBeforeWriteVaultState;
  void Function(String json)? onAfterWriteVaultState;
  void Function(String opId)? onBeforeCommitStagedRestored;

  void simulateProcessRestart() {
    unlocked = false;
    mode = 'none';
  }

  Directory _activeVaultMediaDir([String? overrideMode]) {
    final target = overrideMode ?? mode;
    return target == 'decoy' ? vaultDecoyDir : vaultPrimaryDir;
  }

  int stagingFileCount() {
    if (!stagingRoot.existsSync()) return 0;
    return stagingRoot
        .listSync(recursive: true)
        .whereType<File>()
        .length;
  }

  Set<String> primaryVaultMediaFiles() {
    if (!vaultPrimaryDir.existsSync()) return const <String>{};
    return vaultPrimaryDir
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .toSet();
  }

  String _deterministicHash24(String input) {
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    var h3 = 0x85ebca6b;
    for (final unit in input.codeUnits) {
      h1 = ((h1 ^ unit) * 0x01000193) & 0xffffffff;
      h2 = ((h2 ^ (unit * 31)) * 0x01000193) & 0xffffffff;
      h3 = ((h3 ^ (unit * 131)) * 0x01000193) & 0xffffffff;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}'
        '${h3.toRadixString(16).padLeft(8, '0')}';
  }

  Map<String, Object?> _statusMap() => <String, Object?>{
    'initialized': initialized,
    'unlocked': unlocked,
    'mode': unlocked ? mode : 'none',
    'biometricAvailable': true,
    'biometricEnabled': false,
    'screenSecureEnabled': false,
    'lockoutRemainingMs': 0,
    'failedAttempts': 0,
  };

  void install() {
    _installPassiveChannels();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_storageChannel, _handleStorage);
    messenger.setMockMethodCallHandler(_mediaChannel, _handleMedia);
    messenger.setMockMethodCallHandler(_vaultChannel, _handleVault);
  }

  Future<Object?> _handleStorage(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<Object?, Object?>.from(call.arguments as Map)
        : const <Object?, Object?>{};
    final fileName = (args['fileName'] as String?) ?? 'memories_state.json';
    switch (call.method) {
      case 'enterStorageFreeze':
      case 'exitStorageFreeze':
        return true;
      case 'read':
        return storageFiles[fileName];
      case 'readDetailed':
        final content = storageFiles[fileName];
        return <String, Object?>{
          'ok': true,
          'exists': content != null,
          'content': ?content,
          'recoveredFromBackup': false,
        };
      case 'write':
        final err = failNextWriteForFile.remove(fileName);
        if (err != null) return false;
        storageFiles[fileName] = args['content'] as String;
        onAfterStorageWrite?.call(fileName);
        return true;
      case 'writeDetailed':
        final err = failNextWriteForFile.remove(fileName);
        if (err != null) {
          return <String, Object?>{'ok': false, 'errorCode': err};
        }
        storageFiles[fileName] = args['content'] as String;
        onAfterStorageWrite?.call(fileName);
        return <String, Object?>{'ok': true};
      default:
        throw MissingPluginException('Unhandled storage: ${call.method}');
    }
  }

  Future<Object?> _handleMedia(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(
            (call.arguments as Map).map((k, v) => MapEntry(k.toString(), v)),
          )
        : const <String, Object?>{};
    switch (call.method) {
      case 'deletePhotoFile':
        final path = (args['path'] as String?) ?? '';
        if (failMediaDeletes) return false;
        if (path.isNotEmpty) {
          final file = File(path);
          if (file.existsSync()) {
            file.deleteSync();
          }
        }
        return true;
      case 'getDeviceMemoryTier':
        return <String, Object?>{'tier': 'high', 'memoryClassMb': 512};
      case 'listPendingImports':
      case 'getPendingImportFiles':
        return const <Object?>[];
      default:
        throw MissingPluginException('Unhandled media: ${call.method}');
    }
  }

  Future<Object?> _handleVault(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(
            (call.arguments as Map).map((k, v) => MapEntry(k.toString(), v)),
          )
        : const <String, Object?>{};
    switch (call.method) {
      case 'getVaultStatus':
        return _statusMap();
      case 'setupVault':
        primaryPin = (args['primaryPin'] as String?) ?? '';
        decoyPin = args['decoyPin'] as String?;
        initialized = true;
        unlocked = true;
        mode = 'primary';
        return _statusMap();
      case 'unlockWithPin':
        final pin = (args['pin'] as String?) ?? '';
        if (pin == primaryPin && primaryPin.isNotEmpty) {
          unlocked = true;
          mode = 'primary';
          return _statusMap();
        }
        if (decoyPin != null && decoyPin == pin) {
          unlocked = true;
          mode = 'decoy';
          return _statusMap();
        }
        throw PlatformException(code: 'wrong_pin');
      case 'lockVault':
        unlocked = false;
        mode = 'none';
        return _statusMap();
      case 'readVaultState':
        if (!unlocked) throw PlatformException(code: 'vault_locked');
        return vaultStateByMode[mode];
      case 'writeVaultState':
        if (!unlocked) throw PlatformException(code: 'vault_locked');
        final json = (args['json'] as String?) ?? '';
        onBeforeWriteVaultState?.call(json);
        vaultStateByMode[mode] = json;
        onAfterWriteVaultState?.call(json);
        return true;
      case 'beginTransferJournal':
        final opId = (args['opId'] as String?) ?? '';
        final now = DateTime.now().millisecondsSinceEpoch;
        journals[opId] = <String, Object?>{
          'opId': opId,
          'direction': (args['direction'] as String?) ?? 'to_vault',
          'mode': (args['mode'] as String?) ?? mode,
          'phase': (args['phase'] as String?) ?? 'staging',
          'itemIds': List<String>.from(
            (args['itemIds'] as List?)?.cast<String>() ?? const <String>[],
          ),
          'stagingPaths': <String>[],
          'cleanupPaths': <String>[],
          'createdAtMs': now,
          'updatedAtMs': now,
        };
        Directory(
          '${stagingRoot.path}${Platform.pathSeparator}$opId',
        ).createSync(recursive: true);
        return true;
      case 'updateTransferJournal':
        final opId = (args['opId'] as String?) ?? '';
        final existing = journals[opId];
        if (existing == null) return false;
        existing['phase'] = (args['phase'] as String?) ?? existing['phase'];
        if (args['stagingPaths'] is List) {
          existing['stagingPaths'] = List<String>.from(
            (args['stagingPaths'] as List).cast<String>(),
          );
        }
        if (args['cleanupPaths'] is List) {
          existing['cleanupPaths'] = List<String>.from(
            (args['cleanupPaths'] as List).cast<String>(),
          );
        }
        existing['updatedAtMs'] = DateTime.now().millisecondsSinceEpoch;
        return true;
      case 'readTransferJournals':
        return journals.values
            .map((e) => Map<String, Object?>.from(e))
            .toList(growable: false);
      case 'completeTransferJournal':
        final opId = (args['opId'] as String?) ?? '';
        if (!blockNextCleanupStaging) {
          final dir = Directory(
            '${stagingRoot.path}${Platform.pathSeparator}$opId',
          );
          if (dir.existsSync()) dir.deleteSync(recursive: true);
          journals.remove(opId);
        }
        return true;
      case 'cleanupStagedTransferFiles':
        final opId = (args['opId'] as String?) ?? '';
        if (blockNextCleanupStaging) {
          return true;
        }
        final dir = Directory(
          '${stagingRoot.path}${Platform.pathSeparator}$opId',
        );
        if (dir.existsSync()) dir.deleteSync(recursive: true);
        return true;
      case 'stageEncryptFileIntoVault':
        if (!unlocked) throw PlatformException(code: 'vault_locked');
        final opId = (args['opId'] as String?) ?? '';
        final photoId = (args['photoId'] as String?) ?? '';
        final role = (args['role'] as String?) ?? 'photo';
        final sourcePath = (args['sourcePath'] as String?) ?? '';
        final srcFile = File(sourcePath);
        if (!srcFile.existsSync()) {
          throw PlatformException(code: 'file_not_found');
        }
        final hash24 = _deterministicHash24('$opId:$photoId:$role');
        final vaultFileName = 'vt_$hash24.wyvm';
        final opDir = Directory(
          '${stagingRoot.path}${Platform.pathSeparator}$opId',
        )..createSync(recursive: true);
        final stagedFile = File(
          '${opDir.path}${Platform.pathSeparator}$vaultFileName',
        );
        final bytes = srcFile.readAsBytesSync();
        final publishedFile = File(
          '${_activeVaultMediaDir().path}${Platform.pathSeparator}$vaultFileName',
        );
        if (!publishedFile.existsSync() && !stagedFile.existsSync()) {
          stagedFile.writeAsBytesSync(bytes, flush: true);
        }
        return <String, Object?>{
          'vaultFileName': vaultFileName,
          'fileSizeBytes': bytes.length,
          'stagedPath': stagedFile.path,
        };
      case 'publishStagedVaultFiles':
        if (!unlocked) throw PlatformException(code: 'vault_locked');
        final opId = (args['opId'] as String?) ?? '';
        final names = List<String>.from(
          (args['vaultFileNames'] as List?)?.cast<String>() ?? const <String>[],
        );
        final opDir = Directory(
          '${stagingRoot.path}${Platform.pathSeparator}$opId',
        );
        final targetDir = _activeVaultMediaDir();
        for (final name in names) {
          final staged = File('${opDir.path}${Platform.pathSeparator}$name');
          final target = File(
            '${targetDir.path}${Platform.pathSeparator}$name',
          );
          if (target.existsSync()) {
            if (staged.existsSync()) staged.deleteSync();
            continue;
          }
          if (!staged.existsSync()) {
            throw PlatformException(code: 'file_not_found');
          }
          staged.renameSync(target.path);
        }
        return true;
      case 'stageDecryptFileFromVault':
        if (!unlocked) throw PlatformException(code: 'vault_locked');
        final opId = (args['opId'] as String?) ?? '';
        final photoId = (args['photoId'] as String?) ?? '';
        final role = (args['role'] as String?) ?? 'photo';
        final vaultFileName = (args['vaultFileName'] as String?) ?? '';
        final targetDirName = (args['targetDir'] as String?) ?? 'user_photos';
        final ext = (args['targetExtension'] as String?) ?? 'photo';
        final vaultFile = File(
          '${_activeVaultMediaDir().path}${Platform.pathSeparator}$vaultFileName',
        );
        if (!vaultFile.existsSync()) {
          throw PlatformException(code: 'file_not_found');
        }
        final hash24 = _deterministicHash24('$opId:$photoId:$role');
        final outName = 'vr_$hash24.$ext';
        final opDir = Directory(
          '${stagingRoot.path}${Platform.pathSeparator}$opId',
        )..createSync(recursive: true);
        final stagedFile = File('${opDir.path}${Platform.pathSeparator}$outName');
        final destParent = targetDirName == 'user_audio' ? audioDir : photosDir;
        final targetFile = File(
          '${destParent.path}${Platform.pathSeparator}$outName',
        );
        final bytes = vaultFile.readAsBytesSync();
        if (!targetFile.existsSync() && !stagedFile.existsSync()) {
          stagedFile.writeAsBytesSync(bytes, flush: true);
        }
        return <String, Object?>{
          'stagedPath': stagedFile.path,
          'targetPath': targetFile.path,
          'fileSizeBytes': bytes.length,
        };
      case 'commitStagedRestoredFiles':
        final opId = (args['opId'] as String?) ?? '';
        onBeforeCommitStagedRestored?.call(opId);
        final files = (args['files'] as List?) ?? const <Object?>[];
        final committed = <String>[];
        for (final raw in files) {
          if (raw is! Map) continue;
          final stagedPath = (raw['stagedPath'] as String?) ?? '';
          final targetPath = (raw['targetPath'] as String?) ?? '';
          if (targetPath.isEmpty) continue;
          final targetFile = File(targetPath);
          final stagedFile = File(stagedPath);
          if (targetFile.existsSync()) {
            if (stagedFile.existsSync()) stagedFile.deleteSync();
            committed.add(targetPath);
            continue;
          }
          if (stagedFile.existsSync()) {
            targetFile.parent.createSync(recursive: true);
            stagedFile.renameSync(targetPath);
            committed.add(targetPath);
          }
        }
        return committed;
      case 'deleteVaultMedia':
        if (!unlocked) throw PlatformException(code: 'vault_locked');
        if (failVaultMediaDeletes) return false;
        final name = (args['vaultFileName'] as String?) ?? '';
        if (name.isNotEmpty) {
          final file = File(
            '${_activeVaultMediaDir().path}${Platform.pathSeparator}$name',
          );
          if (file.existsSync()) file.deleteSync();
        }
        return true;
      case 'readVaultImageBytes':
        if (!unlocked) throw PlatformException(code: 'vault_locked');
        return _kSampleGifBytes;
      default:
        throw MissingPluginException('Unhandled vault: ${call.method}');
    }
  }
}
