import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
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
import 'package:couple_photo_prototype/services/diagnostic_log_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/vault_setup_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const EventChannel _soundEventChannel = EventChannel(
  'couple_photo_prototype/sound_events',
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
const MethodChannel _backupChannel = MethodChannel(
  'couple_photo_prototype/backup',
);
const EventChannel _backupProgressChannel = EventChannel(
  'couple_photo_prototype/backup_progress',
);
const EventChannel _importProgressChannel = EventChannel(
  'couple_photo_prototype/media_progress',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);

/// 精确 60 字中文相册标题极端夹具。
const String kLongAlbumTitle60 =
    '在二零二六年橘色海风落日里把我们走过的青岛山海与老街石板路全部温柔装订进只属于彼此的永恒光影私人美术馆珍藏典藏纪念大画册';

/// 精确 100 字中文短句极端夹具。
const String kLongCaption100 =
    '风从海面吹过来的时候你正好转过身对我笑，夕阳落在你发梢和白色衬衫的褶皱里，那一瞬间连空气都变得很轻很慢，我想把这一秒钟的呼吸、海浪声、橘子汽水的气泡和我们并肩站在一起的温度全部原封不动地珍藏进时光里。';

/// 30 字超长地点极端夹具。
const String kLongLocation30 = '中国山东省青岛市市南区八大关太平角海滨木栈道礁石观景台日落灯塔';

/// 35 字超长曲名极端夹具。
const String kLongBgmTitle35 = '夏夜晚风里的海边钢琴与海浪轻语完整珍藏加长版现场录音交响协奏曲Live';

class RedteamViewportCase {
  const RedteamViewportCase(this.size, this.scale, this.themeId);

  final Size size;
  final double scale;
  final GalleryThemeId themeId;

  String get tag =>
      '${size.width.toInt()}x${size.height.toInt()}@${scale}x/${themeId.name}';
}

/// 覆盖全部 5 套五维主题（全员经受 320×568 @ 1.5x 极窄矮屏超大字拷打）
/// + 全部 4 种极端视口与字号组合。
const List<RedteamViewportCase> kV7RedteamMatrix = <RedteamViewportCase>[
  RedteamViewportCase(Size(320, 568), 1.5, GalleryThemeId.warmPaper),
  RedteamViewportCase(Size(320, 568), 1.5, GalleryThemeId.seaSalt),
  RedteamViewportCase(Size(320, 568), 1.5, GalleryThemeId.teaHerb),
  RedteamViewportCase(Size(320, 568), 1.5, GalleryThemeId.eveningCinema),
  RedteamViewportCase(Size(320, 568), 1.5, GalleryThemeId.porcelain),
  RedteamViewportCase(Size(360, 780), 1.35, GalleryThemeId.seaSalt),
  RedteamViewportCase(Size(390, 844), 1.0, GalleryThemeId.teaHerb),
  RedteamViewportCase(Size(412, 915), 1.5, GalleryThemeId.eveningCinema),
];

Future<Uint8List> _encodeSolidPngBytes({
  required Color color,
  int width = 80,
  int height = 60,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return byteData!.buffer.asUint8List();
}

Future<String> _writePngFile(
  Directory dir, {
  required String fileName,
  required Uint8List bytes,
}) async {
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

Future<void> _pumpFrames(WidgetTester tester, int totalMs) async {
  const stepMs = 60;
  var elapsed = 0;
  while (elapsed < totalMs) {
    final dt = math.min(stepMs, totalMs - elapsed);
    await tester.pump(Duration(milliseconds: dt));
    elapsed += dt;
  }
}

void _configureViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
}

Widget _wrapRedteamApp({
  required Size size,
  required double textScale,
  required Widget child,
  VaultStore? vaultStore,
}) {
  Widget root = child;
  if (vaultStore != null) {
    root = VaultScope(notifier: vaultStore, child: root);
  }
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      devicePixelRatio: 1.0,
      textScaler: TextScaler.linear(textScale),
    ),
    child: MaterialApp(
      theme: AppTheme.buildTheme(),
      builder: (context, inner) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: inner ?? const SizedBox.shrink(),
        );
      },
      home: root,
    ),
  );
}

/// 严苛零容忍 FlutterError 守卫：捕获任何 0.1px RenderFlex overflow、越界或布局异常。
Future<void> _runZeroOverflow(
  WidgetTester tester,
  String contextLabel,
  Future<void> Function() body,
) async {
  final errors = <FlutterErrorDetails>[];
  final prevOnError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    errors.add(details);
  };
  Object? bodyError;
  StackTrace? bodyStack;
  try {
    await body();
  } catch (err, st) {
    bodyError = err;
    bodyStack = st;
  } finally {
    FlutterError.onError = prevOnError;
  }

  final dynamic uncaught = tester.takeException();
  if (errors.isNotEmpty) {
    final report = errors
        .map((e) {
          final ctx = e.context?.toDescription() ?? '';
          final info = e.informationCollector
                  ?.call()
                  .take(5)
                  .map((n) => n.toDescription())
                  .join(' | ') ??
              '';
          return '${e.exceptionAsString()} [ctx=$ctx] [info=$info]';
        })
        .join('\n---\n');
    fail(
      '[$contextLabel] 捕获到 ${errors.length} 个 FlutterError（零容忍）:\n'
      '$report'
      '${bodyError != null ? '\n[伴随断言失败]: $bodyError' : ''}',
    );
  }
  if (uncaught != null) {
    fail('[$contextLabel] 未捕获异常: $uncaught');
  }
  if (bodyError != null) {
    Error.throwWithStackTrace(bodyError, bodyStack!);
  }
}

void _expectNoBackdropFilter(WidgetTester tester, String label) {
  final blurs = tester.allWidgets.whereType<BackdropFilter>().toList();
  expect(
    blurs,
    isEmpty,
    reason: '[$label] 严禁存在 BackdropFilter / ImageFilter.blur，实际发现: $blurs',
  );
}

Future<void> _tapHitTestable(
  WidgetTester tester,
  Finder finder,
  String label,
  String targetName, {
  bool ensureVisibleFirst = false,
}) async {
  if (ensureVisibleFirst) {
    await tester.ensureVisible(finder);
    await _pumpFrames(tester, 120);
  }
  expect(
    finder.hitTestable(),
    findsOneWidget,
    reason: '[$label] 关键按钮「$targetName」必须可见且 100% hitTestable',
  );
  await tester.tap(finder);
}

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

String _resolveStorageFile(Object? rawArgs) {
  if (rawArgs is Map<Object?, Object?>) {
    final name = rawArgs['fileName'];
    if (name is String && name.isNotEmpty) return name;
  }
  return 'memories_state.json';
}

PhotoItem _makeV7Photo({
  required String id,
  required String assetPath,
  required String dateLabel,
  String timeLabel = '18:30',
  String caption = kLongCaption100,
  String location = kLongLocation30,
  String aspectHint = 'portrait',
  int? width,
  int? height,
  int? fileSizeBytes,
  String? dHash,
  PhotoMediaType mediaType = PhotoMediaType.still,
  String? motionVideoPath,
  int? motionDurationMs,
  bool hasMotionAudio = false,
  int? takenAtMs,
  List<WhisperNote> presetWhispers = const <WhisperNote>[],
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: timeLabel,
    dateLabel: dateLabel,
    caption: caption,
    aspectHint: aspectHint,
    location: location,
    weatherTag: '橘色海风落日 · 23°C',
    primaryAuraHex: '#232F40',
    secondaryAuraHex: '#2D2438',
    highlightAuraHex: '#C9A472',
    exifTag: '35mm · Kodak Portra 400 · f/1.4 · 1/1250s · ISO 400',
    exifSummary: '35mm · Kodak Portra 400 · f/1.4 · 1/1250s · ISO 400',
    motionWidth: width ?? (aspectHint == 'landscape' ? 4032 : 3024),
    motionHeight: height ?? (aspectHint == 'landscape' ? 3024 : 4032),
    fileSizeBytes: fileSizeBytes ?? 6842190,
    dHash: dHash,
    initialHearts: 5,
    presetWhispers: presetWhispers,
    createdAtMs: takenAtMs ?? 1765000000000,
    takenAtMs: takenAtMs ?? 1765000000000,
    takenTimeSource: 'exif',
    mediaType: mediaType.storageValue,
    motionVideoPath: motionVideoPath,
    motionDurationMs: motionDurationMs,
    hasMotionAudio: hasMotionAudio,
  );
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Directory tempDir;
  late Uint8List landscapePngBytes;
  late Uint8List portraitPngBytes;
  late String landscapePhotoPath;
  late String portraitPhotoPath;
  late String liveVideoPath;

  setUpAll(() async {
    expect(kLongAlbumTitle60.length, 60);
    expect(kLongCaption100.length, 100);

    tempDir = Directory.systemTemp.createTempSync('v70_redteam_ui_');
    landscapePngBytes = await _encodeSolidPngBytes(
      color: const Color(0xFF4C6478),
      width: 120,
      height: 80,
    );
    portraitPngBytes = await _encodeSolidPngBytes(
      color: const Color(0xFF8B6A5A),
      width: 80,
      height: 120,
    );
    landscapePhotoPath = await _writePngFile(
      tempDir,
      fileName: 'landscape.png',
      bytes: landscapePngBytes,
    );
    portraitPhotoPath = await _writePngFile(
      tempDir,
      fileName: 'portrait.png',
      bytes: portraitPngBytes,
    );
    liveVideoPath =
        '${tempDir.path}${Platform.pathSeparator}sample_live.motion.mp4';
    File(liveVideoPath).writeAsBytesSync(const <int>[0, 1, 2, 3, 4, 5, 6, 7]);
  });

  tearDownAll(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    PhotoImageProviders.clearProviderCache();
    PhotoPaletteExtractor.clearCache();
    DiagnosticLogService.instance.clear();
    SoundService.instance.isMuted.value = false;

    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      if (call.method == 'listPendingImports') return const <Object>[];
      if (call.method == 'getPendingImportFiles') return const <Object>[];
      if (call.method == 'exportDiagnostics') return const <Object>[];
      if (call.method == 'runStorageHealthAudit' ||
          call.method == 'purgeOrphanMedia') {
        return <String, dynamic>{
          'orphanCount': 12,
          'orphanBytes': 186 * 1024 * 1024,
          'reclaimedBytes': 0,
          'photoCount': 9999,
          'photoBytes': 4200 * 1024 * 1024,
          'motionBytes': 980 * 1024 * 1024,
          'audioCount': 18,
          'audioBytes': 125 * 1024 * 1024,
          'thumbCacheBytes': 64 * 1024 * 1024,
          'vaultBytes': 320 * 1024 * 1024,
        };
      }
      return true;
    });
    messenger.setMockMethodCallHandler(_backupChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
      if (call.method == 'getVaultStatus') {
        return VaultStatus.uninitialized.toMap();
      }
      if (call.method == 'setScreenSecure') {
        final args = call.arguments as Map<Object?, Object?>?;
        return VaultStatus(
          initialized: true,
          screenSecureEnabled: args?['enabled'] == true,
        ).toMap();
      }
      return true;
    });

    for (final ch in const <EventChannel>[
      _tiltChannel,
      _soundEventChannel,
      _backupProgressChannel,
      _importProgressChannel,
      _motionPlayerEventChannel,
    ]) {
      messenger.setMockStreamHandler(
        ch,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
    }
  });

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    PhotoImageProviders.clearProviderCache();
    PhotoPaletteExtractor.clearCache();

    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_wakelockChannel, null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, null);
    messenger.setMockMethodCallHandler(_backupChannel, null);
    messenger.setMockMethodCallHandler(_vaultChannel, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
    messenger.setMockStreamHandler(_soundEventChannel, null);
    messenger.setMockStreamHandler(_backupProgressChannel, null);
    messenger.setMockStreamHandler(_importProgressChannel, null);
    messenger.setMockStreamHandler(_motionPlayerEventChannel, null);
  });

  Future<({AlbumLibraryStore lib, MemoryInteractionStore mem})> createStores({
    required GalleryThemeId themeId,
    int photoCount = 6,
  }) async {
    final storage = <String, String>{};
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final file = _resolveStorageFile(call.arguments);
      if (call.method == 'read') return storage[file];
      if (call.method == 'readDetailed') {
        return <String, dynamic>{
          'exists': storage.containsKey(file),
          'content': storage[file],
        };
      }
      if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        storage[file] = args['content'] as String;
        return true;
      }
      if (call.method == 'writeDetailed') {
        final args = call.arguments as Map<Object?, Object?>;
        storage[file] = args['content'] as String;
        return <String, dynamic>{'ok': true};
      }
      if (call.method == 'runStorageHealthAudit') {
        return <String, dynamic>{
          'orphanCount': 12,
          'orphanBytes': 186 * 1024 * 1024,
          'reclaimedBytes': 0,
          'photoCount': 9999,
          'photoBytes': 4200 * 1024 * 1024,
          'motionBytes': 980 * 1024 * 1024,
          'audioCount': 18,
          'audioBytes': 125 * 1024 * 1024,
          'thumbCacheBytes': 64 * 1024 * 1024,
          'vaultBytes': 320 * 1024 * 1024,
        };
      }
      return true;
    });

    final lib = AlbumLibraryStore();
    final mem = MemoryInteractionStore();
    await lib.load();
    await mem.load();
    lib.setGalleryTheme(themeId);

    const baseTs = 1765000000000;
    final photos = List<PhotoItem>.generate(photoCount, (i) {
      final isLive = i % 3 == 0;
      return _makeV7Photo(
        id: 'v7_p_$i',
        assetPath: i.isEven ? portraitPhotoPath : landscapePhotoPath,
        dateLabel: '2026.05.20',
        timeLabel: '18:${(i % 60).toString().padLeft(2, '0')}',
        aspectHint: i.isEven ? 'portrait' : 'landscape',
        dHash: i < 2 ? '0f1e2d3c4b5a6978' : 'ffffffff0000000${i % 10}',
        takenAtMs: i < 2 ? baseTs + i * 3000 : baseTs + (i + 10) * 60000,
        mediaType: isLive ? PhotoMediaType.motionPhoto : PhotoMediaType.still,
        motionVideoPath: isLive ? liveVideoPath : null,
        motionDurationMs: isLive ? 1800 : null,
        hasMotionAudio: isLive,
        presetWhispers: i == 0
            ? const <WhisperNote>[
                WhisperNote(
                  author: '星辰小满',
                  text: kLongCaption100,
                  timeLabel: '18:30',
                ),
              ]
            : const <WhisperNote>[],
      );
    });

    lib.createAlbum(
      title: kLongAlbumTitle60,
      subtitle: kLongCaption100,
      date: '2026.05.20',
      category: '旅行',
      initialPhotos: photos,
      isPinned: true,
      bgmPath: '/app/files/user_audio/v7_bgm.mp3',
      bgmTitle: kLongBgmTitle35,
    );
    lib.clearRecentlyAddedMarkers();
    return (lib: lib, mem: mem);
  }

  /// 构造可控的 Mock VaultStore，支持未初始化 / 锁定(带生物识别+冷却) / 已解锁空态 / 已解锁网格态 / 挂起迁移横幅。
  Future<VaultStore> createMockVaultStore({
    required VaultStatus initialStatus,
    List<VaultPhotoItem> initialItems = const <VaultPhotoItem>[],
    List<VaultPendingTransfer> initialPendingTransfers =
        const <VaultPendingTransfer>[],
    List<Map<String, dynamic>> initialJournals = const <Map<String, dynamic>>[],
    bool triggerCooldownOnPin = false,
  }) async {
    var currentStatus = initialStatus;
    final journals = initialJournals
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    var stateJson = jsonEncode(<String, dynamic>{
      'version': 1,
      'items': initialItems.map((e) => e.toJson()).toList(growable: false),
      if (initialPendingTransfers.isNotEmpty)
        'pendingTransfers': initialPendingTransfers
            .map((e) => e.toJson())
            .toList(growable: false),
    });

    messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
      switch (call.method) {
        case 'getVaultStatus':
          return currentStatus.toMap();
        case 'setupVault':
          currentStatus = currentStatus.copyWith(
            initialized: true,
            unlocked: true,
            mode: VaultMode.primary,
          );
          return currentStatus.toMap();
        case 'changePins':
          return currentStatus.toMap();
        case 'unlockWithPin':
          if (triggerCooldownOnPin) {
            throw PlatformException(
              code: 'vault_locked_cooldown',
              message: 'cooldown',
              details: <String, dynamic>{
                'lockoutRemainingMs': 30000,
                'failedAttempts': 5,
              },
            );
          }
          currentStatus = currentStatus.copyWith(
            initialized: true,
            unlocked: true,
            mode: VaultMode.primary,
          );
          return currentStatus.toMap();
        case 'unlockWithBiometric':
          currentStatus = currentStatus.copyWith(
            initialized: true,
            unlocked: true,
            mode: VaultMode.primary,
          );
          return currentStatus.toMap();
        case 'lockVault':
          currentStatus = currentStatus.copyWith(
            unlocked: false,
            mode: VaultMode.none,
          );
          return currentStatus.toMap();
        case 'setBiometricEnabled':
          final args = call.arguments as Map<Object?, Object?>?;
          currentStatus = currentStatus.copyWith(
            biometricEnabled: args?['enabled'] == true,
          );
          return currentStatus.toMap();
        case 'setScreenSecure':
          final args = call.arguments as Map<Object?, Object?>?;
          currentStatus = currentStatus.copyWith(
            screenSecureEnabled: args?['enabled'] == true,
          );
          return currentStatus.toMap();
        case 'readVaultState':
          return stateJson;
        case 'writeVaultState':
          final args = call.arguments as Map<Object?, Object?>?;
          final nextJson = args?['json'] ?? args?['content'];
          if (nextJson is String) {
            stateJson = nextJson;
          }
          return true;
        case 'readVaultImageBytes':
          return portraitPngBytes;
        case 'deleteVaultFile':
          return true;
        case 'openVaultVideo':
          return <String, dynamic>{
            'textureId': 7001,
            'width': 720,
            'height': 960,
            'durationMs': 1800,
          };
        case 'playVaultVideo':
        case 'pauseVaultVideo':
        case 'setVaultVideoMuted':
        case 'disposeVaultVideo':
          return true;
        case 'readTransferJournals':
          return List<Map<String, dynamic>>.from(journals);
        case 'completeTransferJournal':
          final args = call.arguments as Map<Object?, Object?>?;
          final opId = args?['opId'];
          journals.removeWhere((j) => j['opId'] == opId);
          return true;
        case 'stageEncryptFileIntoVault':
        case 'encryptFileIntoVault':
          final args = call.arguments as Map<Object?, Object?>?;
          final photoId = (args?['photoId'] as String?) ?? 'mock_item';
          final role = (args?['role'] as String?) ?? 'photo';
          return <String, dynamic>{
            'vaultFileName': 'vt_${photoId}_$role.wyvm',
            'fileSizeBytes': 128,
            'stagedPath': 'mock_staged/vt_${photoId}_$role.wyvm',
          };
        case 'publishStagedVaultFiles':
        case 'cleanupStagedTransferFiles':
          return true;
        case 'commitStagedRestoredFiles':
          return const <String>[];
        default:
          return true;
      }
    });

    final store = VaultStore();
    await store.refreshStatus();
    return store;
  }

  // =========================================================================
  // 0. 静态红线审计 & 五维主题对比度校验
  // =========================================================================
  group('0. V7.0 UI 静态合规红线与五维主题对比度审计', () {
    test('0.1 V7.0 全部新增与改动 UI 文件零 flutter/material.dart、零 BackdropFilter、零硬编码主背景/主文字色值', () {
      const v7NewUiFiles = <String>[
        'lib/pages/trash_bin_page.dart',
        'lib/pages/vault_gate_page.dart',
        'lib/pages/vault_home_page.dart',
        'lib/widgets/vault_setup_sheet.dart',
        'lib/pages/quick_triage_page.dart',
        'lib/pages/photo_compare_page.dart',
      ];
      const v7ModifiedUiFiles = <String>[
        'lib/widgets/gallery_settings_sheet.dart',
        'lib/pages/home_shell_page.dart',
        'lib/pages/home/home_header_bar.dart',
        'lib/pages/home/home_floating_dock.dart',
        'lib/pages/album_page.dart',
        'lib/pages/photo_viewer_page.dart',
        'lib/widgets/album_action_sheets.dart',
      ];

      final materialRegex = RegExp(r'''package:flutter/material\.dart''');
      final blurCodeRegex = RegExp(r'\b(BackdropFilter|ImageFilter\.blur)\b');
      final hardcodedHexColorRegex = RegExp(r'\bColor\(\s*0x[0-9a-fA-F]{8}\s*\)');

      for (final relPath in <String>[...v7NewUiFiles, ...v7ModifiedUiFiles]) {
        final file = File(relPath);
        expect(file.existsSync(), isTrue, reason: '缺失目标 UI 文件: $relPath');
        final content = file.readAsStringSync();
        expect(
          materialRegex.hasMatch(content),
          isFalse,
          reason: '$relPath 禁止引入 package:flutter/material.dart',
        );
      }

      for (final relPath in v7NewUiFiles) {
        final lines = File(relPath).readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trim();
          if (trimmed.startsWith('//') || trimmed.startsWith('*')) continue;
          expect(
            blurCodeRegex.hasMatch(trimmed),
            isFalse,
            reason: '$relPath:${i + 1} V7.0 新页面严禁使用 BackdropFilter/ImageFilter.blur',
          );
          expect(
            hardcodedHexColorRegex.hasMatch(trimmed),
            isFalse,
            reason:
                '$relPath:${i + 1} V7.0 新页面严禁硬编码固定 Color(0x...) 色值: $trimmed',
          );
        }
      }
    });

    test('0.2 六套深度主题（warmPaper/seaSalt/teaHerb/eveningCinema/porcelain/graphiteSlate）对比度与极性完备性', () {
      expect(GalleryThemeId.values.length, 6);
      for (final id in GalleryThemeId.values) {
        final pack = GalleryThemePack.of(id);
        final theme = AdaptivePhotoTheme.fromGalleryTheme(themeId: id);
        expect(theme.isLight, !id.isDark, reason: '${id.name} 明暗极性不匹配');

        final primaryOnCanvas = _contrastRatio(pack.textPrimary, pack.canvasBase);
        final primaryOnPaper = _contrastRatio(
          pack.textPrimary,
          pack.paperSurface,
        );
        final controlBtnContrast = _contrastRatio(
          pack.controlActiveFg,
          pack.controlActiveBg,
        );
        expect(
          primaryOnCanvas,
          greaterThanOrEqualTo(7.0),
          reason: '${id.name} 主文字与画布对比度不足: $primaryOnCanvas',
        );
        expect(
          primaryOnPaper,
          greaterThanOrEqualTo(7.0),
          reason: '${id.name} 主文字与纸面对比度不足: $primaryOnPaper',
        );
        expect(
          controlBtnContrast,
          greaterThanOrEqualTo(7.0),
          reason: '${id.name} 主操作按钮文字对比度不足: $controlBtnContrast',
        );
      }
    });
  });

  // =========================================================================
  // 1. TrashBinPage 红队对抗
  // =========================================================================
  group('1. TrashBinPage 五维主题 × 极端视口/大字/长文案/9999徽标红队压测', () {
    testWidgets('1.1 TrashBinPage 空态 + 混合网格 + 单条Sheet + 多选底栏 + 清空/删除确认弹窗', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final c in kV7RedteamMatrix) {
        await _runZeroOverflow(tester, 'TrashBin ${c.tag}', () async {
          _configureViewport(tester, c.size);
          final stores = await createStores(
            themeId: c.themeId,
            photoCount: 4,
          );
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);

          // A. 空态
          await tester.pumpWidget(
            _wrapRedteamApp(
              size: c.size,
              textScale: c.scale,
              child: TrashBinPage(
                libraryStore: stores.lib,
                interactionStore: stores.mem,
              ),
            ),
          );
          await _pumpFrames(tester, 300);
          expect(find.text('最近删除空空如也'), findsOneWidget);
          _expectNoBackdropFilter(tester, 'TrashBin-Empty ${c.tag}');

          // B. 构造单图 + 整册（60字相册名 + 100字短句 + 剩余2天紧急角标 + 高计数整册）混合回收站
          final album1 = stores.lib.albums.first;
          await stores.lib.softDeletePhotos(
            albumId: album1.albumId,
            photoIds: <String>[album1.photos.first.id],
            now: DateTime.now().subtract(const Duration(days: 28)),
          );
          final extraAlbum = stores.lib.createAlbum(
            title: kLongAlbumTitle60,
            subtitle: kLongCaption100,
            date: '2026.05.20',
            initialPhotos: <PhotoItem>[
              _makeV7Photo(
                id: 'trash_album_p1',
                assetPath: landscapePhotoPath,
                dateLabel: '2026.05.20',
                mediaType: PhotoMediaType.motionPhoto,
                motionVideoPath: liveVideoPath,
              ),
              _makeV7Photo(
                id: 'trash_album_p2',
                assetPath: portraitPhotoPath,
                dateLabel: '2026.05.20',
              ),
            ],
          );
          await stores.lib.softDeleteAlbum(extraAlbum.albumId);
          await _pumpFrames(tester, 300);

          _expectNoBackdropFilter(tester, 'TrashBin-Grid ${c.tag}');

          // 点击首张回收站卡片弹出单条操作 Sheet
          final firstCardId = stores.lib.trashItems.first.id;
          await _tapHitTestable(
            tester,
            find.byKey(ValueKey<String>('trash_card_$firstCardId')),
            'TrashBin ${c.tag}',
            '首张回收站卡片',
          );
          await _pumpFrames(tester, 360);
          expect(
            find.byKey(const Key('trash_item_restore_btn')).hitTestable(),
            findsOneWidget,
            reason: '[TrashBin ${c.tag}] 单条 Sheet 恢复按钮不可点击',
          );
          expect(
            find.byKey(const Key('trash_item_purge_btn')).hitTestable(),
            findsOneWidget,
            reason: '[TrashBin ${c.tag}] 单条 Sheet 永久删除按钮不可点击',
          );
          Navigator.of(
            tester.element(find.byKey(const Key('trash_item_restore_btn'))),
          ).pop();
          await _pumpFrames(tester, 240);

          // 进入多选模式并勾选 1 项，验证底栏全部按钮 hitTestable + 永久删除确认弹窗
          await _tapHitTestable(
            tester,
            find.byKey(const Key('trash_select_toggle_btn')),
            'TrashBin ${c.tag}',
            '管理/多选钮',
          );
          await _pumpFrames(tester, 240);
          await _tapHitTestable(
            tester,
            find.byKey(ValueKey<String>('trash_card_$firstCardId')),
            'TrashBin ${c.tag}',
            '多选勾选首张卡片',
          );
          await _pumpFrames(tester, 200);
          expect(
            find.byKey(const Key('trash_select_all_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('trash_restore_btn')).hitTestable(),
            findsOneWidget,
          );
          await _tapHitTestable(
            tester,
            find.byKey(const Key('trash_purge_btn')),
            'TrashBin ${c.tag}',
            '底栏永久删除钮',
          );
          await _pumpFrames(tester, 300);
          expect(
            find.byKey(const Key('trash_purge_confirm_dialog')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('trash_purge_confirm_btn')).hitTestable(),
            findsOneWidget,
          );
          await _tapHitTestable(
            tester,
            find.text('取消'),
            'TrashBin ${c.tag}',
            '取消永久删除',
          );
          await _pumpFrames(tester, 240);

          // 退出多选并验证顶部「清空」确认弹窗
          await _tapHitTestable(
            tester,
            find.byKey(const Key('trash_select_toggle_btn')),
            'TrashBin ${c.tag}',
            '完成退出多选',
          );
          await _pumpFrames(tester, 240);
          await _tapHitTestable(
            tester,
            find.byKey(const Key('trash_empty_btn')),
            'TrashBin ${c.tag}',
            '顶部清空按钮',
          );
          await _pumpFrames(tester, 300);
          expect(
            find.byKey(const Key('trash_empty_confirm_dialog')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('trash_empty_confirm_btn')).hitTestable(),
            findsOneWidget,
          );
          await _tapHitTestable(
            tester,
            find.text('再想想'),
            'TrashBin ${c.tag}',
            '取消清空弹窗',
          );
          await _pumpFrames(tester, 240);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    });

    testWidgets('1.2 TrashBinPage 极端 9999 张计数徽标在 320×568 @ 1.5x 下零溢出', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _runZeroOverflow(tester, 'TrashBin-9999 320x568@1.5x', () async {
        _configureViewport(tester, const Size(320, 568));
        final stores = await createStores(
          themeId: GalleryThemeId.eveningCinema,
          photoCount: 1,
        );
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);

        final templatePhoto = _makeV7Photo(
          id: 'p_9999',
          assetPath: portraitPhotoPath,
          dateLabel: '2026.05.20',
        );
        final hugeAlbum = stores.lib.createAlbum(
          title: kLongAlbumTitle60,
          date: '2026.05.20',
          initialPhotos: List<PhotoItem>.filled(9999, templatePhoto),
        );
        await stores.lib.softDeleteAlbum(hugeAlbum.albumId);

        await tester.pumpWidget(
          _wrapRedteamApp(
            size: const Size(320, 568),
            textScale: 1.5,
            child: TrashBinPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
            ),
          ),
        );
        await _pumpFrames(tester, 360);
        expect(find.textContaining('9999'), findsWidgets);
        _expectNoBackdropFilter(tester, 'TrashBin-9999');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    });
  });

  // =========================================================================
  // 2. VaultGatePage 红队对抗
  // =========================================================================
  group('2. VaultGatePage 五维主题 × 极端视口/大字红队压测', () {
    testWidgets('2.1 VaultGatePage 未初始化引导态 + 锁定态 PIN 键盘与生物识别 + 5次输错冷却倒计时态', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final c in kV7RedteamMatrix) {
        await _runZeroOverflow(tester, 'VaultGate ${c.tag}', () async {
          _configureViewport(tester, c.size);
          final stores = await createStores(themeId: c.themeId, photoCount: 1);
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);

          // A. 未初始化引导态
          final uninitVault = await createMockVaultStore(
            initialStatus: const VaultStatus(
              initialized: false,
              biometricAvailable: true,
            ),
          );
          addTearDown(uninitVault.dispose);

          await tester.pumpWidget(
            _wrapRedteamApp(
              size: c.size,
              textScale: c.scale,
              vaultStore: uninitVault,
              child: VaultGatePage(
                libraryStore: stores.lib,
                interactionStore: stores.mem,
                vaultStore: uninitVault,
              ),
            ),
          );
          await _pumpFrames(tester, 300);
          _expectNoBackdropFilter(tester, 'VaultGate-Uninit ${c.tag}');
          expect(
            find.byKey(const Key('vault_gate_setup_btn')).hitTestable(),
            findsOneWidget,
            reason: '[VaultGate ${c.tag}] 未初始化引导按钮不可点击',
          );

          // B. 锁定态（0-9 键盘 + 生物识别钮 + 退格 + 确认）+ 触发 5 次输错冷却态
          final lockedVault = await createMockVaultStore(
            initialStatus: const VaultStatus(
              initialized: true,
              unlocked: false,
              biometricAvailable: true,
              biometricEnabled: true,
            ),
            triggerCooldownOnPin: true,
          );
          addTearDown(lockedVault.dispose);

          await tester.pumpWidget(
            _wrapRedteamApp(
              size: c.size,
              textScale: c.scale,
              vaultStore: lockedVault,
              child: VaultGatePage(
                libraryStore: stores.lib,
                interactionStore: stores.mem,
                vaultStore: lockedVault,
              ),
            ),
          );
          await _pumpFrames(tester, 300);
          _expectNoBackdropFilter(tester, 'VaultGate-Locked ${c.tag}');

          for (final digit in const <String>[
            '1',
            '2',
            '3',
            '4',
            '5',
            '6',
            '7',
            '8',
            '9',
            '0',
          ]) {
            final keyFinder = find.byKey(Key('vault_pin_key_$digit'));
            await tester.ensureVisible(keyFinder);
            await _pumpFrames(tester, 60);
            expect(
              keyFinder.hitTestable(),
              findsOneWidget,
              reason: '[VaultGate ${c.tag}] 数字键 $digit 不可点击',
            );
          }
          expect(
            find.byKey(const Key('vault_pin_biometric')).hitTestable(),
            findsOneWidget,
            reason: '[VaultGate ${c.tag}] 生物识别按钮不可点击',
          );
          expect(
            find.byKey(const Key('vault_pin_backspace')).hitTestable(),
            findsOneWidget,
            reason: '[VaultGate ${c.tag}] 退格按钮不可点击',
          );

          // 真实点击输入 4 位错误 PIN 并提交触发 5 次冷却倒计时态
          for (final d in const <String>['1', '2', '3', '4']) {
            await _tapHitTestable(
              tester,
              find.byKey(Key('vault_pin_key_$d')),
              'VaultGate ${c.tag}',
              '数字键 $d',
              ensureVisibleFirst: true,
            );
            await _pumpFrames(tester, 60);
          }
          await _tapHitTestable(
            tester,
            find.byKey(const Key('vault_pin_submit')),
            'VaultGate ${c.tag}',
            '确认解锁按钮',
            ensureVisibleFirst: true,
          );
          await _pumpFrames(tester, 360);

          expect(
            find.byKey(const Key('vault_gate_cooldown_text')),
            findsOneWidget,
            reason: '[VaultGate ${c.tag}] 触发冷却后必须显示冷却倒计时文案',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    });
  });

  // =========================================================================
  // 3. VaultHomePage 红队对抗
  // =========================================================================
  group('3. VaultHomePage 五维主题 × 极端视口/大字红队压测', () {
    testWidgets('3.1 VaultHomePage 空态 + 网格态 + 多选底栏 + 销毁二次确认弹窗 + 内置暗室全屏看图器', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final c in kV7RedteamMatrix) {
        await _runZeroOverflow(tester, 'VaultHome ${c.tag}', () async {
          _configureViewport(tester, c.size);
          final stores = await createStores(themeId: c.themeId, photoCount: 1);
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);

          // A. 空态
          final emptyVault = await createMockVaultStore(
            initialStatus: const VaultStatus(
              initialized: true,
              unlocked: true,
              mode: VaultMode.primary,
              screenSecureEnabled: true,
            ),
          );
          addTearDown(emptyVault.dispose);

          await tester.pumpWidget(
            _wrapRedteamApp(
              size: c.size,
              textScale: c.scale,
              vaultStore: emptyVault,
              child: VaultHomePage(
                libraryStore: stores.lib,
                interactionStore: stores.mem,
                vaultStore: emptyVault,
              ),
            ),
          );
          await _pumpFrames(tester, 300);
          expect(find.byKey(const Key('vault_home_empty_state')), findsOneWidget);
          expect(
            find.byKey(const Key('vault_empty_settings_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('vault_home_lock_btn')).hitTestable(),
            findsOneWidget,
          );
          _expectNoBackdropFilter(tester, 'VaultHome-Empty ${c.tag}');

          // B. 网格态 + 多选 + 销毁确认弹窗 + 内置全屏暗室看图器
          final vaultItems = <VaultPhotoItem>[
            VaultPhotoItem(
              id: 'vi_live_1',
              vaultFileName: 'v_live_1.wyvm',
              vaultMotionFileName: 'v_live_1_motion.wyvm',
              originalAlbumId: 'a1',
              originalAlbumTitle: kLongAlbumTitle60,
              caption: kLongCaption100,
              location: kLongLocation30,
              takenDate: '2026.05.20',
              isHearted: true,
              extraHearts: 99,
              isLivePhoto: true,
              whispers: const <WhisperNote>[
                WhisperNote(
                  author: '星辰小满',
                  text: kLongCaption100,
                  timeLabel: '18:30',
                ),
              ],
              addedAt: 1765000000000,
            ),
            VaultPhotoItem(
              id: 'vi_gif_2',
              vaultFileName: 'v_gif_2.wyvm',
              originalAlbumId: 'a1',
              originalAlbumTitle: kLongAlbumTitle60,
              caption: kLongCaption100,
              location: kLongLocation30,
              takenDate: '2026.05.21',
              isAnimatedImage: true,
              addedAt: 1765000001000,
            ),
          ];
          final gridVault = await createMockVaultStore(
            initialStatus: const VaultStatus(
              initialized: true,
              unlocked: true,
              mode: VaultMode.primary,
              screenSecureEnabled: true,
              biometricAvailable: true,
            ),
            initialItems: vaultItems,
          );
          addTearDown(gridVault.dispose);

          await tester.pumpWidget(
            _wrapRedteamApp(
              size: c.size,
              textScale: c.scale,
              vaultStore: gridVault,
              child: VaultHomePage(
                libraryStore: stores.lib,
                interactionStore: stores.mem,
                vaultStore: gridVault,
              ),
            ),
          );
          await _pumpFrames(tester, 360);
          _expectNoBackdropFilter(tester, 'VaultHome-Grid ${c.tag}');

          // 进入多选 -> 勾选第 1 张 -> 验证底栏「移出还原」「永久销毁」-> 弹出销毁二次确认弹窗
          await _tapHitTestable(
            tester,
            find.byKey(const Key('vault_home_select_btn')),
            'VaultHome ${c.tag}',
            '多选按钮',
          );
          await _pumpFrames(tester, 240);
          await _tapHitTestable(
            tester,
            find.byKey(const Key('vault_grid_item_vi_live_1')),
            'VaultHome ${c.tag}',
            '勾选第1张暗室照',
          );
          await _pumpFrames(tester, 200);
          expect(
            find.byKey(const Key('vault_restore_btn')).hitTestable(),
            findsOneWidget,
          );
          await _tapHitTestable(
            tester,
            find.byKey(const Key('vault_delete_btn')),
            'VaultHome ${c.tag}',
            '底栏永久销毁钮',
          );
          await _pumpFrames(tester, 300);
          expect(
            find.byKey(const Key('vault_delete_confirm_dialog')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('vault_delete_confirm_btn')).hitTestable(),
            findsOneWidget,
          );
          await _tapHitTestable(
            tester,
            find.text('取消'),
            'VaultHome ${c.tag}',
            '取消销毁弹窗',
          );
          await _pumpFrames(tester, 240);

          // 退出多选并进入内置暗室全屏看图器
          await _tapHitTestable(
            tester,
            find.byKey(const Key('vault_home_cancel_select_btn')),
            'VaultHome ${c.tag}',
            '退出多选',
          );
          await _pumpFrames(tester, 200);
          await _tapHitTestable(
            tester,
            find.byKey(const Key('vault_grid_item_vi_live_1')),
            'VaultHome ${c.tag}',
            '打开暗室看图器',
          );
          await _pumpFrames(tester, 360);

          expect(find.byKey(const Key('vault_photo_viewer_page')), findsOneWidget);
          _expectNoBackdropFilter(tester, 'VaultViewer ${c.tag}');
          expect(
            find.byKey(const Key('vault_viewer_back_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('vault_viewer_live_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('vault_viewer_mute_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('vault_viewer_restore_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('vault_viewer_delete_btn')).hitTestable(),
            findsOneWidget,
          );
          await _tapHitTestable(
            tester,
            find.byKey(const Key('vault_viewer_whispers_btn')),
            'VaultViewer ${c.tag}',
            '悄悄话按钮',
          );
          await _pumpFrames(tester, 360);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    });

    testWidgets(
      '3.2 VaultHomePage 挂起迁移待续传横幅（vault_pending_transfer_banner）五维主题 × 极端视口/大字零溢出可点击',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in kV7RedteamMatrix) {
          await _runZeroOverflow(
            tester,
            'VaultHome-PendingBanner ${c.tag}',
            () async {
              _configureViewport(tester, c.size);
              final stores = await createStores(
                themeId: c.themeId,
                photoCount: 1,
              );
              addTearDown(stores.lib.dispose);
              addTearDown(stores.mem.dispose);

              final stagedPendingItem = VaultPhotoItem(
                id: 'vi_pending_staged_2',
                vaultFileName: 'v_pending_staged_2.wyvm',
                originalAlbumId: 'a1',
                originalAlbumTitle: kLongAlbumTitle60,
                caption: kLongCaption100,
                location: kLongLocation30,
                takenDate: '2026.05.20',
                addedAt: 1765000001000,
              );
              final pendingVault = await createMockVaultStore(
                initialStatus: const VaultStatus(
                  initialized: true,
                  unlocked: true,
                  mode: VaultMode.primary,
                  screenSecureEnabled: true,
                ),
                initialItems: <VaultPhotoItem>[
                  VaultPhotoItem(
                    id: 'vi_pending_1',
                    vaultFileName: 'v_pending_1.wyvm',
                    originalAlbumId: 'a1',
                    originalAlbumTitle: kLongAlbumTitle60,
                    caption: kLongCaption100,
                    location: kLongLocation30,
                    takenDate: '2026.05.20',
                    addedAt: 1765000000000,
                  ),
                ],
                initialPendingTransfers: <VaultPendingTransfer>[
                  VaultPendingTransfer(
                    opId: 'op_pending_ui_1',
                    direction: VaultTransferDirection.toVault,
                    mode: VaultMode.primary,
                    sourceAlbumId: 'a1',
                    stagedItems: <VaultPhotoItem>[stagedPendingItem],
                    createdAtMs: 1765000000000,
                  ),
                ],
                initialJournals: <Map<String, dynamic>>[
                  <String, dynamic>{
                    'opId': 'op_pending_ui_1',
                    'direction': 'to_vault',
                    'mode': 'primary',
                    'phase': 'public_committed',
                    'itemIds': <String>['vi_pending_staged_2'],
                    'stagingPaths': const <String>[],
                    'cleanupPaths': const <String>[],
                    'createdAtMs': 1765000000000,
                    'updatedAtMs': 1765000001000,
                  },
                ],
              );
              addTearDown(pendingVault.dispose);

              await tester.pumpWidget(
                _wrapRedteamApp(
                  size: c.size,
                  textScale: c.scale,
                  vaultStore: pendingVault,
                  child: VaultHomePage(
                    libraryStore: stores.lib,
                    interactionStore: stores.mem,
                    vaultStore: pendingVault,
                  ),
                ),
              );
              await _pumpFrames(tester, 360);
              _expectNoBackdropFilter(
                tester,
                'VaultHome-PendingBanner ${c.tag}',
              );

              final banner = find.byKey(
                const Key('vault_pending_transfer_banner'),
              );
              expect(
                banner.hitTestable(),
                findsOneWidget,
                reason:
                    '[VaultHome-PendingBanner ${c.tag}] 待续传横幅必须可见且 100% hitTestable',
              );
              await tester.tap(banner);
              await _pumpFrames(tester, 480);
              expect(
                find.byKey(const Key('vault_pending_transfer_banner')),
                findsNothing,
                reason: '[VaultHome-PendingBanner ${c.tag}] 点击续传完成后横幅应自动消退',
              );

              await tester.pumpWidget(const SizedBox.shrink());
              await _pumpFrames(tester, 3200);
            },
          );
        }
      },
    );
  });

  // =========================================================================
  // 4. VaultSetupSheet 红队对抗
  // =========================================================================
  group('4. VaultSetupSheet 五维主题 × 极端视口/大字红队压测', () {
    testWidgets('4.1 VaultSetupSheet 首次开启模式 + 修改密码与防截屏开关模式', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final c in kV7RedteamMatrix) {
        await _runZeroOverflow(tester, 'VaultSetupSheet ${c.tag}', () async {
          _configureViewport(tester, c.size);
          final theme = AdaptivePhotoTheme.fromGalleryTheme(themeId: c.themeId);
          final vaultStore = await createMockVaultStore(
            initialStatus: const VaultStatus(
              initialized: true,
              unlocked: true,
              mode: VaultMode.primary,
              biometricAvailable: true,
              biometricEnabled: false,
              screenSecureEnabled: true,
            ),
          );
          addTearDown(vaultStore.dispose);

          for (final isChangeMode in const <bool>[false, true]) {
            await tester.pumpWidget(
              _wrapRedteamApp(
                size: c.size,
                textScale: c.scale,
                vaultStore: vaultStore,
                child: Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        key: const Key('open_vault_setup'),
                        onPressed: () {
                          unawaited(
                            VaultSetupSheet.show(
                              context,
                              vaultStore: vaultStore,
                              theme: theme,
                              isChangeMode: isChangeMode,
                            ),
                          );
                        },
                        child: const Text('打开暗室设置'),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await _pumpFrames(tester, 120);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('open_vault_setup')),
              'VaultSetup(${isChangeMode ? "change" : "init"}) ${c.tag}',
              '打开设置',
            );
            await _pumpFrames(tester, 360);

            expect(find.byKey(const Key('vault_setup_sheet')), findsOneWidget);
            _expectNoBackdropFilter(
              tester,
              'VaultSetup(${isChangeMode ? "change" : "init"}) ${c.tag}',
            );
            expect(
              find.byKey(const Key('vault_setup_close_btn')).hitTestable(),
              findsOneWidget,
            );

            if (isChangeMode) {
              await _tapHitTestable(
                tester,
                find.byKey(const Key('vault_setup_screen_secure_switch')),
                'VaultSetup(change) ${c.tag}',
                '防截屏开关',
                ensureVisibleFirst: true,
              );
              await _pumpFrames(tester, 180);
              await tester.ensureVisible(
                find.byKey(const Key('vault_setup_biometric_switch')),
              );
              await _pumpFrames(tester, 80);
              expect(
                find
                    .byKey(const Key('vault_setup_biometric_switch'))
                    .hitTestable(),
                findsOneWidget,
              );
              expect(
                find
                    .byKey(const Key('vault_setup_change_pin_tile'))
                    .hitTestable(),
                findsOneWidget,
              );
            } else {
              // 极简数字键盘：设置 1234 -> 确认页故意输 1235 触发错误横幅验证窄屏大字零溢出
              for (final ch in <String>['1', '2', '3', '4']) {
                await _tapHitTestable(
                  tester,
                  find.byKey(Key('vault_setup_digit_$ch')),
                  'VaultSetup(init) ${c.tag}',
                  '数字键 $ch',
                  ensureVisibleFirst: true,
                );
                await tester.pump();
              }
              await _tapHitTestable(
                tester,
                find.byKey(const Key('vault_setup_submit_btn')),
                'VaultSetup(init) ${c.tag}',
                '进入确认步',
                ensureVisibleFirst: true,
              );
              await _pumpFrames(tester, 200);
              for (final ch in <String>['1', '2', '3', '5']) {
                await _tapHitTestable(
                  tester,
                  find.byKey(Key('vault_setup_digit_$ch')),
                  'VaultSetup(init) ${c.tag}',
                  '确认数字键 $ch',
                  ensureVisibleFirst: true,
                );
                await tester.pump();
              }
              await _tapHitTestable(
                tester,
                find.byKey(const Key('vault_setup_submit_btn')),
                'VaultSetup(init) ${c.tag}',
                '提交触发校验横幅',
                ensureVisibleFirst: true,
              );
              await _pumpFrames(tester, 240);
              expect(
                find.byKey(const Key('vault_setup_error_banner')),
                findsOneWidget,
              );
            }

            await _tapHitTestable(
              tester,
              find.byKey(const Key('vault_setup_close_btn')),
              'VaultSetup ${c.tag}',
              '关闭弹窗',
            );
            await _pumpFrames(tester, 240);
          }

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    });
  });

  // =========================================================================
  // 5. QuickTriagePage 红队对抗
  // =========================================================================
  group('5. QuickTriagePage 五维主题 × 极端视口/大字/长文案红队压测', () {
    testWidgets('5.1 QuickTriagePage 连拍相似胶囊 + 底部4键 + 退出批量软删确认 Sheet', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final c in kV7RedteamMatrix) {
        await _runZeroOverflow(tester, 'QuickTriage ${c.tag}', () async {
          _configureViewport(tester, c.size);
          final stores = await createStores(themeId: c.themeId, photoCount: 5);
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);
          final album = stores.lib.albums.first;

          await tester.pumpWidget(
            _wrapRedteamApp(
              size: c.size,
              textScale: c.scale,
              child: QuickTriagePage(
                albumId: album.albumId,
                libraryStore: stores.lib,
                interactionStore: stores.mem,
              ),
            ),
          );
          await _pumpFrames(tester, 360);
          _expectNoBackdropFilter(tester, 'QuickTriage ${c.tag}');

          // 连拍相似胶囊与底部 4 键必须全部可点
          expect(
            find.byKey(const Key('triage_compare_capsule')).hitTestable(),
            findsOneWidget,
            reason: '[QuickTriage ${c.tag}] 连拍相似胶囊不可点击',
          );
          expect(
            find.byKey(const Key('triage_delete_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('triage_undo_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('triage_heart_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('triage_keep_btn')).hitTestable(),
            findsOneWidget,
          );

          // 点待删标记 1 张 -> 点关闭弹出批量软删确认 Sheet
          await _tapHitTestable(
            tester,
            find.byKey(const Key('triage_delete_btn')),
            'QuickTriage ${c.tag}',
            '待删按钮',
          );
          await _pumpFrames(tester, 400);
          await _tapHitTestable(
            tester,
            find.byKey(const Key('triage_close_btn')),
            'QuickTriage ${c.tag}',
            '顶栏关闭钮',
          );
          await _pumpFrames(tester, 360);

          expect(
            find.byKey(const Key('triage_exit_confirm_sheet')),
            findsOneWidget,
          );
          _expectNoBackdropFilter(tester, 'QuickTriage-ExitSheet ${c.tag}');
          expect(
            find.byKey(const Key('triage_confirm_trash_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('triage_discard_exit_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('triage_continue_btn')).hitTestable(),
            findsOneWidget,
          );

          await _tapHitTestable(
            tester,
            find.byKey(const Key('triage_continue_btn')),
            'QuickTriage ${c.tag}',
            '继续筛选钮',
          );
          await _pumpFrames(tester, 240);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    });
  });

  // =========================================================================
  // 6. PhotoComparePage 红队对抗
  // =========================================================================
  group('6. PhotoComparePage 五维主题 × 极端视口/大字/横竖分屏红队压测', () {
    testWidgets('6.1 PhotoComparePage 横图上下分屏 + 竖图左右分屏 + 顶栏切换 + 长元信息徽标 + 淘汰钮', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final c in kV7RedteamMatrix) {
        await _runZeroOverflow(tester, 'PhotoCompare ${c.tag}', () async {
          _configureViewport(tester, c.size);
          final stores = await createStores(themeId: c.themeId, photoCount: 2);
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);
          final album = stores.lib.albums.first;

          final landscapeA = _makeV7Photo(
            id: 'cmp_land_a',
            assetPath: landscapePhotoPath,
            dateLabel: '2026.05.20',
            aspectHint: 'landscape',
            width: 4032,
            height: 3024,
            fileSizeBytes: 12456789,
          );
          final landscapeB = _makeV7Photo(
            id: 'cmp_land_b',
            assetPath: landscapePhotoPath,
            dateLabel: '2026.05.20',
            aspectHint: 'landscape',
            width: 4032,
            height: 3024,
            fileSizeBytes: 15892341,
          );

          await tester.pumpWidget(
            _wrapRedteamApp(
              size: c.size,
              textScale: c.scale,
              child: PhotoComparePage(
                photoA: landscapeA,
                photoB: landscapeB,
                libraryStore: stores.lib,
                interactionStore: stores.mem,
                albumId: album.albumId,
                onEliminate: (_) {},
              ),
            ),
          );
          await _pumpFrames(tester, 360);
          _expectNoBackdropFilter(tester, 'PhotoCompare-TopBottom ${c.tag}');

          // 验证横图默认上下分屏及全部核心控件 hitTestable
          expect(find.text('上下'), findsOneWidget);
          expect(
            find.byKey(const Key('compare_eliminate_a_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('compare_eliminate_b_btn')).hitTestable(),
            findsOneWidget,
          );

          // 切换左右分屏 + 独立/同步缩放
          await _tapHitTestable(
            tester,
            find.byKey(const Key('compare_layout_toggle_btn')),
            'PhotoCompare ${c.tag}',
            '切换分屏布局',
          );
          await _pumpFrames(tester, 240);
          expect(find.text('左右'), findsOneWidget);
          expect(
            find.byKey(const Key('compare_eliminate_a_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('compare_eliminate_b_btn')).hitTestable(),
            findsOneWidget,
          );

          await _tapHitTestable(
            tester,
            find.byKey(const Key('compare_sync_toggle_btn')),
            'PhotoCompare ${c.tag}',
            '切换同步缩放',
          );
          await _pumpFrames(tester, 240);
          expect(find.text('独立缩放'), findsOneWidget);

          // 竖图默认左右分屏验证
          final portraitA = _makeV7Photo(
            id: 'cmp_port_a',
            assetPath: portraitPhotoPath,
            dateLabel: '2026.05.20',
            aspectHint: 'portrait',
            width: 3024,
            height: 4032,
          );
          final portraitB = _makeV7Photo(
            id: 'cmp_port_b',
            assetPath: portraitPhotoPath,
            dateLabel: '2026.05.20',
            aspectHint: 'portrait',
            width: 3024,
            height: 4032,
          );
          await tester.pumpWidget(
            _wrapRedteamApp(
              size: c.size,
              textScale: c.scale,
              child: PhotoComparePage(
                photoA: portraitA,
                photoB: portraitB,
                libraryStore: stores.lib,
                interactionStore: stores.mem,
                albumId: album.albumId,
                onEliminate: (_) {},
              ),
            ),
          );
          await _pumpFrames(tester, 300);
          expect(find.text('左右'), findsOneWidget);
          expect(
            find.byKey(const Key('compare_eliminate_a_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('compare_eliminate_b_btn')).hitTestable(),
            findsOneWidget,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    });
  });

  // =========================================================================
  // 7. GallerySettingsSheet 红队对抗
  // =========================================================================
  group('7. GallerySettingsSheet 五维主题 × 极端视口/大字/全弹窗红队压测', () {
    testWidgets(
      '7.1 GallerySettingsSheet 存储与隐私4项入口 + 老包/暗室覆盖恢复确认弹窗 + 存储空间体检弹窗',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in kV7RedteamMatrix) {
          await _runZeroOverflow(tester, 'Settings-Main ${c.tag}', () async {
            _configureViewport(tester, c.size);
            final stores = await createStores(themeId: c.themeId, photoCount: 3);
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);
            await stores.lib.softDeletePhotos(
              albumId: stores.lib.albums.first.albumId,
              photoIds: <String>[stores.lib.albums.first.photos.first.id],
            );

            final vaultStore = await createMockVaultStore(
              initialStatus: const VaultStatus(
                initialized: true,
                unlocked: false,
                screenSecureEnabled: true,
              ),
            );
            addTearDown(vaultStore.dispose);

            var inspectMode = 'with_vault';
            messenger.setMockMethodCallHandler(_backupChannel, (call) async {
              if (call.method == 'inspectBackup') {
                if (inspectMode == 'with_vault') {
                  return <String, dynamic>{
                    'status': 'ready',
                    'sessionId': 'sess_vault_1',
                    'albumCount': 12,
                    'photoCount': 9999,
                    'motionPhotoCount': 480,
                    'customAudioCount': 9,
                    'whisperCount': 520,
                    'trashCount': 88,
                    'isEncrypted': false,
                    'requiresPassphrase': false,
                    'hasVault': true,
                    'vaultItemCount': 128,
                    'localHasVault': true,
                    'exportedAtMs': 1765000000000,
                    'estimatedBytes': 1024 * 1024 * 1024,
                  };
                }
                return <String, dynamic>{
                  'status': 'ready',
                  'sessionId': 'sess_legacy_2',
                  'albumCount': 8,
                  'photoCount': 9999,
                  'motionPhotoCount': 320,
                  'customAudioCount': 5,
                  'whisperCount': 420,
                  'trashCount': 66,
                  'isEncrypted': false,
                  'requiresPassphrase': false,
                  'hasVault': false,
                  'localHasVault': true,
                  'exportedAtMs': 1765000000000,
                  'estimatedBytes': 512 * 1024 * 1024,
                };
              }
              if (call.method == 'cancelRestore') return true;
              return <String, dynamic>{'status': 'cancelled'};
            });

            final theme = AdaptivePhotoTheme.fromGalleryTheme(
              themeId: c.themeId,
            );
            await tester.pumpWidget(
              _wrapRedteamApp(
                size: c.size,
                textScale: c.scale,
                vaultStore: vaultStore,
                child: Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        key: const Key('open_v7_settings'),
                        onPressed: () {
                          unawaited(
                            showGallerySettingsSheet(
                              context,
                              libraryStore: stores.lib,
                              interactionStore: stores.mem,
                              theme: theme,
                            ),
                          );
                        },
                        child: const Text('打开设置'),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await _pumpFrames(tester, 120);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('open_v7_settings')),
              'Settings-Main ${c.tag}',
              '打开设置弹窗',
            );
            await _pumpFrames(tester, 360);

            // 1. 含暗室覆盖开关的恢复确认弹窗
            inspectMode = 'with_vault';
            await _tapHitTestable(
              tester,
              find.byKey(const Key('settings_restore_backup_btn')),
              'Settings-Main ${c.tag}',
              '从备份恢复(含暗室)',
              ensureVisibleFirst: true,
            );
            await _pumpFrames(tester, 300);
            expect(
              find.byKey(const Key('backup_restore_preview_dialog')),
              findsOneWidget,
            );
            final replaceVaultSwitch = find.byKey(
              const Key('backup_restore_replace_vault_switch'),
            );
            await tester.ensureVisible(replaceVaultSwitch);
            await _pumpFrames(tester, 120);
            expect(replaceVaultSwitch.hitTestable(), findsOneWidget);
            expect(
              find.byKey(const Key('backup_restore_confirm_btn')).hitTestable(),
              findsOneWidget,
            );
            await _tapHitTestable(
              tester,
              find.text('取消'),
              'Settings-Main ${c.tag}',
              '取消含暗室恢复弹窗',
            );
            await _pumpFrames(tester, 240);

            // 2. 老包无暗室 + 本机已有暗室保留提示恢复弹窗
            inspectMode = 'legacy_no_vault';
            await _tapHitTestable(
              tester,
              find.byKey(const Key('settings_restore_backup_btn')),
              'Settings-Main ${c.tag}',
              '从备份恢复(老包)',
              ensureVisibleFirst: true,
            );
            await _pumpFrames(tester, 300);
            expect(
              find.byKey(const Key('backup_restore_preview_dialog')),
              findsOneWidget,
            );
            expect(find.textContaining('完整保留本机隐私暗室'), findsOneWidget);
            await _tapHitTestable(
              tester,
              find.text('取消'),
              'Settings-Main ${c.tag}',
              '取消老包恢复弹窗',
            );
            await _pumpFrames(tester, 240);

            // 3. 滚动到「存储与隐私」全部 4 项入口并打开存储空间体检弹窗
            for (final keyName in const <String>[
              'settings_trash_tile',
              'settings_vault_tile',
              'settings_screen_secure_switch',
              'settings_storage_audit_tile',
            ]) {
              final f = find.byKey(Key(keyName));
              await tester.ensureVisible(f);
              await _pumpFrames(tester, 120);
              expect(
                f.hitTestable(),
                findsOneWidget,
                reason: '[Settings-Main ${c.tag}] 存储与隐私入口 $keyName 不可点击',
              );
            }
            expect(
              find.byKey(const Key('settings_version_footer')).hitTestable(),
              findsOneWidget,
            );

            await _tapHitTestable(
              tester,
              find.byKey(const Key('settings_storage_audit_tile')),
              'Settings-Main ${c.tag}',
              '存储空间体检入口',
              ensureVisibleFirst: true,
            );
            await _pumpFrames(tester, 300);
            expect(find.byKey(const Key('storage_audit_dialog')), findsOneWidget);
            expect(
              find.byKey(const Key('storage_audit_purge_btn')).hitTestable(),
              findsOneWidget,
            );
            await _tapHitTestable(
              tester,
              find.text('关闭'),
              'Settings-Main ${c.tag}',
              '关闭体检弹窗',
            );
            await _pumpFrames(tester, 240);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }
      },
    );
  });

  // =========================================================================
  // 8. HomeShellPage 红队对抗
  // =========================================================================
  group('8. HomeShellPage 五维主题 × 极端视口/大字红队压测', () {
    testWidgets(
      '8.1 HomeShellPage 顶部双横幅（PersistenceError + 待恢复导入）+ 时间流多选2张浮条含「对比」「暗室」',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in kV7RedteamMatrix) {
          await _runZeroOverflow(tester, 'HomeShell ${c.tag}', () async {
            _configureViewport(tester, c.size);
            final stores = await createStores(themeId: c.themeId, photoCount: 4);
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);
            final vaultStore = await createMockVaultStore(
              initialStatus: const VaultStatus(
                initialized: true,
                unlocked: true,
                mode: VaultMode.primary,
              ),
            );
            addTearDown(vaultStore.dispose);

            // 先排空初始化防抖写盘，再激活 PersistenceError 横幅与待恢复导入横幅
            await stores.lib.flushChanges();
            stores.lib.lastPersistenceErrorNotifier.value = 'disk_full';
            stores.lib.setPendingImportFiles(
              List<String>.generate(12, (i) => '/tmp/pending_$i.jpg'),
            );

            await tester.pumpWidget(
              _wrapRedteamApp(
                size: c.size,
                textScale: c.scale,
                vaultStore: vaultStore,
                child: HomeShellPage(
                  libraryStore: stores.lib,
                  interactionStore: stores.mem,
                ),
              ),
            );
            await _pumpFrames(tester, 360);

            expect(
              find.byKey(const Key('home_persistence_error_banner')),
              findsOneWidget,
            );
            expect(
              find
                  .byKey(const Key('home_persistence_error_dismiss_btn'))
                  .hitTestable(),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('home_pending_imports_banner')),
              findsOneWidget,
            );
            expect(
              find
                  .byKey(const Key('home_pending_imports_resume_btn'))
                  .hitTestable(),
              findsOneWidget,
            );
            expect(
              find
                  .byKey(const Key('home_pending_imports_dismiss_btn'))
                  .hitTestable(),
              findsOneWidget,
            );

            // 切到「照片」时间流 Tab -> 多选勾选 2 张照片 -> 验证浮条含「对比」「暗室」「整理」「移入相册」「删除」
            await _tapHitTestable(
              tester,
              find.bySemanticsLabel('照片'),
              'HomeShell ${c.tag}',
              '照片Tab',
            );
            await _pumpFrames(tester, 360);
            await _tapHitTestable(
              tester,
              find.text('选择'),
              'HomeShell ${c.tag}',
              '进入时间流多选',
            );
            await _pumpFrames(tester, 240);

            final gridPhotos = find.byType(GalleryPhotoCard).hitTestable();
            expect(gridPhotos, findsAtLeastNWidgets(2));
            await tester.tap(gridPhotos.at(0));
            await _pumpFrames(tester, 120);
            await tester.tap(gridPhotos.at(1));
            await _pumpFrames(tester, 200);

            expect(find.text('已选 2 帧'), findsOneWidget);
            expect(
              find.byKey(const Key('timeline_selection_move_btn')).hitTestable(),
              findsOneWidget,
              reason: '[HomeShell ${c.tag}] 选2张时时间流底栏「移入相册」不可点击',
            );
            expect(
              find.byKey(const Key('timeline_selection_delete_btn')).hitTestable(),
              findsOneWidget,
              reason: '[HomeShell ${c.tag}] 选2张时时间流底栏「删除」不可点击',
            );
            expect(
              find.byKey(const Key('timeline_selection_more_btn')).hitTestable(),
              findsOneWidget,
              reason: '[HomeShell ${c.tag}] 选2张时时间流底栏「更多」不可点击',
            );
            // 展开时间流方案二「更多」轻菜单，逐项校验「双图对比 / 批量整理 / 移入隐私暗室」零溢出且可点击
            await _tapHitTestable(
              tester,
              find.byKey(const Key('timeline_selection_more_btn')),
              'HomeShell ${c.tag}',
              '时间流多选更多菜单',
            );
            await _pumpFrames(tester, 360);
            for (final item in <(Key, String)>[
              (const Key('timeline_compare_btn'), '双图对比'),
              (const Key('timeline_batch_edit_tile'), '批量整理'),
              (const Key('timeline_vault_btn'), '移入隐私暗室'),
            ]) {
              await tester.ensureVisible(find.byKey(item.$1));
              await _pumpFrames(tester, 120);
              expect(
                find.byKey(item.$1).hitTestable(),
                findsOneWidget,
                reason: '[HomeShell ${c.tag}] 时间流更多菜单「${item.$2}」不可点击',
              );
            }
            Navigator.of(
              tester.element(
                find.byKey(const Key('timeline_selection_more_sheet')),
              ),
            ).pop();
            await _pumpFrames(tester, 240);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }
      },
    );
  });

  // =========================================================================
  // 9. AlbumPage 红队对抗
  // =========================================================================
  group('9. AlbumPage 五维主题 × 极端视口/大字红队压测', () {
    testWidgets(
      '9.1 AlbumPage 多选2张底栏含「对比」「暗室」「删除」 + 更多菜单含「闪电筛图」完整6项列表',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in kV7RedteamMatrix) {
          await _runZeroOverflow(tester, 'AlbumPage ${c.tag}', () async {
            _configureViewport(tester, c.size);
            final stores = await createStores(
              themeId: c.themeId,
              photoCount: 24,
            );
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);
            final vaultStore = await createMockVaultStore(
              initialStatus: const VaultStatus(
                initialized: true,
                unlocked: true,
                mode: VaultMode.primary,
              ),
            );
            addTearDown(vaultStore.dispose);
            final album = stores.lib.albums.first;

            await tester.pumpWidget(
              _wrapRedteamApp(
                size: c.size,
                textScale: c.scale,
                vaultStore: vaultStore,
                child: AlbumPage(
                  albumId: album.albumId,
                  libraryStore: stores.lib,
                  interactionStore: stores.mem,
                ),
              ),
            );
            await _pumpFrames(tester, 360);

            // 切网格 -> 适度下滚露出照片卡 -> 多选勾选 2 张 -> 验证 5 按钮同屏 hitTestable
            await _tapHitTestable(
              tester,
              find.text('网格'),
              'AlbumPage ${c.tag}',
              '网格模式',
            );
            await _pumpFrames(tester, 240);
            await tester.drag(
              find.byType(CustomScrollView).first,
              const Offset(0, -260),
            );
            await _pumpFrames(tester, 300);

            await _tapHitTestable(
              tester,
              find.text('管理'),
              'AlbumPage ${c.tag}',
              '管理多选',
            );
            await _pumpFrames(tester, 200);

            final cards = find.byType(GalleryPhotoCard).hitTestable();
            expect(cards, findsAtLeastNWidgets(2));
            await tester.tap(cards.at(0));
            await _pumpFrames(tester, 120);
            await tester.tap(cards.at(1));
            await _pumpFrames(tester, 200);

            expect(find.text('已选 2 帧'), findsOneWidget);
            expect(
              find.byKey(const Key('album_selection_move_btn')).hitTestable(),
              findsOneWidget,
              reason: '[AlbumPage ${c.tag}] 选2张时底栏「移入相册」不可点击',
            );
            expect(
              find.byKey(const Key('album_selection_delete_btn')).hitTestable(),
              findsOneWidget,
              reason: '[AlbumPage ${c.tag}] 选2张时底栏「删除」不可点击',
            );
            expect(
              find.byKey(const Key('album_selection_more_btn')).hitTestable(),
              findsOneWidget,
              reason: '[AlbumPage ${c.tag}] 选2张时底栏「更多」不可点击',
            );

            // 打开方案二多选「更多」轻菜单：验证「双图对比 / 批量整理 / 闪电筛图 / 移入隐私暗室」均零溢出且可点击
            await _tapHitTestable(
              tester,
              find.byKey(const Key('album_selection_more_btn')),
              'AlbumPage ${c.tag}',
              '多选更多菜单',
            );
            await _pumpFrames(tester, 360);
            for (final item in <(Key, String)>[
              (const Key('album_compare_btn'), '双图对比'),
              (const Key('album_selection_batch_edit_tile'), '批量整理'),
              (const Key('album_selection_triage_tile'), '闪电筛图'),
              (const Key('album_move_to_vault_btn'), '移入隐私暗室'),
            ]) {
              await tester.ensureVisible(find.byKey(item.$1));
              await _pumpFrames(tester, 120);
              expect(
                find.byKey(item.$1).hitTestable(),
                findsOneWidget,
                reason: '[AlbumPage ${c.tag}] 多选更多菜单「${item.$2}」不可点击',
              );
            }
            Navigator.of(
              tester.element(find.byKey(const Key('album_selection_more_sheet'))),
            ).pop();
            await _pumpFrames(tester, 300);

            // 退出多选 -> 打开更多菜单（含「闪电筛图」共 6 项）
            await _tapHitTestable(
              tester,
              find.text('完成'),
              'AlbumPage ${c.tag}',
              '退出多选',
            );
            await _pumpFrames(tester, 200);
            await _tapHitTestable(
              tester,
              find.byIcon(Icons.more_horiz_rounded),
              'AlbumPage ${c.tag}',
              '更多按钮',
            );
            await _pumpFrames(tester, 360);

            await tester.ensureVisible(
              find.byKey(const Key('album_quick_triage_tile')),
            );
            await _pumpFrames(tester, 120);
            expect(
              find.byKey(const Key('album_quick_triage_tile')).hitTestable(),
              findsOneWidget,
              reason: '[AlbumPage ${c.tag}] 更多菜单「闪电筛图」不可点击',
            );
            await tester.ensureVisible(
              find.byKey(const Key('album_more_bgm_tile')),
            );
            await _pumpFrames(tester, 120);
            expect(
              find.byKey(const Key('album_more_bgm_tile')).hitTestable(),
              findsOneWidget,
            );
            await tester.ensureVisible(find.text('删除整本相册'));
            await _pumpFrames(tester, 120);
            expect(find.text('删除整本相册').hitTestable(), findsOneWidget);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }
      },
    );

    testWidgets(
      '9.2 AlbumPage 底部极净收束尾声（已撤「开启双模式回忆剧场」大卡）在 320×568 @ 1.5x 下零溢出',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _runZeroOverflow(tester, 'AlbumPage-Footer 320x568@1.5x', () async {
          _configureViewport(tester, const Size(320, 568));
          final stores = await createStores(
            themeId: GalleryThemeId.warmPaper,
            photoCount: 3,
          );
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);
          final album = stores.lib.albums.first;

          await tester.pumpWidget(
            _wrapRedteamApp(
              size: const Size(320, 568),
              textScale: 1.5,
              child: AlbumPage(
                albumId: album.albumId,
                libraryStore: stores.lib,
                interactionStore: stores.mem,
              ),
            ),
          );
          await _pumpFrames(tester, 360);
          await _tapHitTestable(
            tester,
            find.text('网格'),
            'AlbumPage-Footer',
            '网格模式',
          );
          await _pumpFrames(tester, 240);
          await tester.drag(
            find.byType(CustomScrollView).first,
            const Offset(0, -420),
          );
          await _pumpFrames(tester, 300);
          expect(find.text('开启双模式回忆剧场'), findsNothing);
          expect(
            find.byKey(const Key('album_closing_line_text')),
            findsOneWidget,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      },
    );
  });

  // =========================================================================
  // 10. PhotoViewerPage 红队对抗
  // =========================================================================
  group('10. PhotoViewerPage 五维主题 × 极端视口/大字红队压测', () {
    testWidgets('10.1 PhotoViewerPage 完整6项更多菜单（含移入隐私暗室）+ 软删撤销 SnackBar', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final c in kV7RedteamMatrix) {
        await _runZeroOverflow(tester, 'PhotoViewer ${c.tag}', () async {
          _configureViewport(tester, c.size);
          final stores = await createStores(themeId: c.themeId, photoCount: 4);
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);
          final vaultStore = await createMockVaultStore(
            initialStatus: const VaultStatus(
              initialized: true,
              unlocked: true,
              mode: VaultMode.primary,
            ),
          );
          addTearDown(vaultStore.dispose);
          final album = stores.lib.albums.first;
          final entries = album.photos
              .map((p) => LibraryPhotoEntry(album: album, photo: p))
              .toList(growable: false);

          await tester.pumpWidget(
            _wrapRedteamApp(
              size: c.size,
              textScale: c.scale,
              vaultStore: vaultStore,
              child: PhotoViewerPage(
                entries: entries,
                initialIndex: 0,
                interactionStore: stores.mem,
                libraryStore: stores.lib,
                thumbnailProviders: const <String, ImageProvider>{},
                onRequestEditPhoto: (_, _) async {},
                onRequestMovePhoto: (_, _) async {},
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          await _tapHitTestable(
            tester,
            find.byIcon(Icons.more_horiz_rounded),
            'PhotoViewer ${c.tag}',
            '顶栏更多按钮',
          );
          await _pumpFrames(tester, 360);

          // 验证全部 6 项在 320×568 @ 1.5x 下均可滚动触达、零溢出、可点击
          await tester.ensureVisible(
            find.byKey(const Key('viewer_move_to_vault_tile')),
          );
          await _pumpFrames(tester, 120);
          expect(
            find.byKey(const Key('viewer_move_to_vault_tile')).hitTestable(),
            findsOneWidget,
            reason: '[PhotoViewer ${c.tag}] 「移入隐私暗室」不可点击',
          );
          await tester.ensureVisible(find.text('删除这张照片'));
          await _pumpFrames(tester, 120);
          await _tapHitTestable(
            tester,
            find.text('删除这张照片'),
            'PhotoViewer ${c.tag}',
            '删除这张照片',
          );
          await _pumpFrames(tester, 360);

          // 验证软删 5 秒撤销 SnackBar 正常展示且「撤销」按钮 hitTestable
          expect(
            find.text('撤销').hitTestable(),
            findsOneWidget,
            reason: '[PhotoViewer ${c.tag}] 软删撤销 SnackBar「撤销」按钮不可点击',
          );
          await _tapHitTestable(
            tester,
            find.text('撤销'),
            'PhotoViewer ${c.tag}',
            '撤销软删',
          );
          await _pumpFrames(tester, 240);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    });
  });

  // =========================================================================
  // 11. GallerySettingsSheet 口令输入弹窗退场生命周期红队压测
  // =========================================================================
  group('11. GallerySettingsSheet 口令输入弹窗退场生命周期压测', () {
    testWidgets(
      '11.1 导出加密口令弹窗与解锁加密包弹窗（输入文本后提交/取消退场零 TextEditingController 提前 dispose 崩溃）',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in kV7RedteamMatrix) {
          await _runZeroOverflow(tester, 'Settings-PassDialog ${c.tag}', () async {
            _configureViewport(tester, c.size);
            final stores = await createStores(themeId: c.themeId, photoCount: 2);
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);
            final vaultStore = await createMockVaultStore(
              initialStatus: const VaultStatus(
                initialized: true,
                unlocked: false,
                screenSecureEnabled: true,
              ),
            );
            addTearDown(vaultStore.dispose);

            messenger.setMockMethodCallHandler(_backupChannel, (call) async {
              if (call.method == 'inspectBackup') {
                return <String, dynamic>{
                  'status': 'ready',
                  'sessionId': 'sess_enc_1',
                  'isEncrypted': true,
                  'requiresPassphrase': true,
                  'localHasVault': true,
                };
              }
              if (call.method == 'unlockInspectBackup') {
                return <String, dynamic>{
                  'status': 'ready',
                  'sessionId': 'sess_enc_1',
                  'albumCount': 12,
                  'photoCount': 9999,
                  'motionPhotoCount': 480,
                  'customAudioCount': 9,
                  'whisperCount': 520,
                  'trashCount': 88,
                  'isEncrypted': true,
                  'requiresPassphrase': false,
                  'hasVault': true,
                  'vaultItemCount': 128,
                  'localHasVault': true,
                  'exportedAtMs': 1765000000000,
                  'estimatedBytes': 1024 * 1024 * 1024,
                };
              }
              if (call.method == 'cancelRestore') return true;
              return <String, dynamic>{'status': 'cancelled'};
            });

            final theme = AdaptivePhotoTheme.fromGalleryTheme(
              themeId: c.themeId,
            );
            await tester.pumpWidget(
              _wrapRedteamApp(
                size: c.size,
                textScale: c.scale,
                vaultStore: vaultStore,
                child: Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        key: const Key('open_v7_settings_pass'),
                        onPressed: () {
                          unawaited(
                            showGallerySettingsSheet(
                              context,
                              libraryStore: stores.lib,
                              interactionStore: stores.mem,
                              theme: theme,
                            ),
                          );
                        },
                        child: const Text('打开设置'),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await _pumpFrames(tester, 120);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('open_v7_settings_pass')),
              'Settings-PassDialog ${c.tag}',
              '打开设置弹窗',
            );
            await _pumpFrames(tester, 360);

            // 1. 点击导出弹出二合一选项与密码弹窗，开启加密输入口令并取消退场
            await _tapHitTestable(
              tester,
              find.byKey(const Key('settings_export_backup_btn')),
              'Settings-PassDialog ${c.tag}',
              '导出整库备份按钮',
              ensureVisibleFirst: true,
            );
            await _pumpFrames(tester, 300);
            expect(
              find.byKey(const Key('backup_export_passphrase_dialog')),
              findsOneWidget,
            );
            await _tapHitTestable(
              tester,
              find.byKey(const Key('backup_export_encrypt_switch')),
              'Settings-PassDialog ${c.tag}',
              '加密导出开关',
              ensureVisibleFirst: true,
            );
            await _pumpFrames(tester, 200);
            await tester.enterText(
              find.byKey(const Key('backup_export_passphrase_field')),
              '1234',
            );
            await tester.enterText(
              find.byKey(const Key('backup_export_passphrase_confirm_field')),
              '1234',
            );
            expect(
              find
                  .byKey(const Key('backup_export_passphrase_confirm_btn'))
                  .hitTestable(),
              findsOneWidget,
            );
            await _tapHitTestable(
              tester,
              find.text('取消'),
              'Settings-PassDialog ${c.tag}',
              '取消加密口令弹窗',
            );
            await _pumpFrames(tester, 300);

            // 2. 解锁加密包口令弹窗输入口令解锁并退场过渡至恢复预览弹窗
            await _tapHitTestable(
              tester,
              find.byKey(const Key('settings_restore_backup_btn')),
              'Settings-PassDialog ${c.tag}',
              '从备份恢复(加密包)',
              ensureVisibleFirst: true,
            );
            await _pumpFrames(tester, 300);
            expect(
              find.byKey(const Key('backup_unlock_passphrase_dialog')),
              findsOneWidget,
            );
            await tester.enterText(
              find.byKey(const Key('backup_unlock_passphrase_field')),
              ' pass 123 ',
            );
            await _tapHitTestable(
              tester,
              find.byKey(const Key('backup_unlock_submit_btn')),
              'Settings-PassDialog ${c.tag}',
              '解锁预览按钮',
            );
            await _pumpFrames(tester, 360);
            expect(
              find.byKey(const Key('backup_restore_preview_dialog')),
              findsOneWidget,
            );
            await _tapHitTestable(
              tester,
              find.text('取消'),
              'Settings-PassDialog ${c.tag}',
              '取消恢复预览弹窗',
            );
            await _pumpFrames(tester, 240);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }
      },
    );
  });

  // =========================================================================
  // 12. 阶段 3 项 6 验收：滑卡批量删除与独立双图对比淘汰 5 秒撤销入口 + 持久化重启 + disk_full 重试
  // =========================================================================
  group('12. 阶段 3 项 6 验收：滑卡批量删除 & 独立双图淘汰 5 秒撤销入口与持久化故障重试', () {
    /// 搭建支持动态 disk_full 故障注入与冷重启重建 Store 读盘的受控存储夹具。
    Future<
      ({
        AlbumLibraryStore lib,
        MemoryInteractionStore mem,
        Map<String, String> disk,
        void Function(bool fail) setDiskFull,
        Future<AlbumLibraryStore> Function() rebootLibraryStore,
      })
    >
    createStage3DiskBackedStores({
      required GalleryThemeId themeId,
      int photoCount = 8,
    }) async {
      final disk = <String, String>{};
      var diskFull = false;

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final file = _resolveStorageFile(call.arguments);
        if (call.method == 'read') return disk[file];
        if (call.method == 'readDetailed') {
          return <String, dynamic>{
            'exists': disk.containsKey(file),
            'content': disk[file],
          };
        }
        if (call.method == 'write') {
          if (diskFull) return false;
          final args = call.arguments as Map<Object?, Object?>;
          disk[file] = args['content'] as String;
          return true;
        }
        if (call.method == 'writeDetailed') {
          if (diskFull) {
            return <String, dynamic>{'ok': false, 'errorCode': 'disk_full'};
          }
          final args = call.arguments as Map<Object?, Object?>;
          disk[file] = args['content'] as String;
          return <String, dynamic>{'ok': true};
        }
        return true;
      });

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      await lib.load();
      await mem.load();
      lib.setGalleryTheme(themeId);

      const baseTs = 1765000000000;
      final photos = List<PhotoItem>.generate(photoCount, (i) {
        return _makeV7Photo(
          id: 's3_p_$i',
          assetPath: i.isEven ? portraitPhotoPath : landscapePhotoPath,
          dateLabel: '2026.05.20',
          timeLabel: '18:${(i % 60).toString().padLeft(2, '0')}',
          aspectHint: i.isEven ? 'portrait' : 'landscape',
          takenAtMs: baseTs + i * 60000,
        );
      });

      lib.createAlbum(
        title: kLongAlbumTitle60,
        subtitle: kLongCaption100,
        date: '2026.05.20',
        category: '旅行',
        initialPhotos: photos,
        isPinned: true,
      );
      lib.clearRecentlyAddedMarkers();
      await lib.flushChanges();

      return (
        lib: lib,
        mem: mem,
        disk: disk,
        setDiskFull: (bool fail) => diskFull = fail,
        rebootLibraryStore: () async {
          final fresh = AlbumLibraryStore();
          await fresh.load();
          return fresh;
        },
      );
    }

    testWidgets(
      '12.1 滑卡批量删除 5 秒撤销入口（AlbumPage -> QuickTriagePage -> 返回 AlbumPage）：5秒撤销重启保留 + 消失后回收站恢复 + disk_full 留页重试',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const size = Size(320, 568);
        const scale = 1.5;
        await _runZeroOverflow(
          tester,
          'Stage3-Item6-QuickTriage 320x568@1.5x',
          () async {
            _configureViewport(tester, size);
            final env = await createStage3DiskBackedStores(
              themeId: GalleryThemeId.warmPaper,
              photoCount: 8,
            );
            addTearDown(env.lib.dispose);
            addTearDown(env.mem.dispose);
            final albumId = env.lib.albums.first.albumId;
            final originalIds = env.lib
                .albumById(albumId)!
                .photos
                .map((p) => p.id)
                .toList();

            await tester.pumpWidget(
              _wrapRedteamApp(
                size: size,
                textScale: scale,
                child: AlbumPage(
                  albumId: albumId,
                  libraryStore: env.lib,
                  interactionStore: env.mem,
                ),
              ),
            );
            await _pumpFrames(tester, 360);

            Future<void> openQuickTriageFromAlbum() async {
              await _tapHitTestable(
                tester,
                find.byIcon(Icons.more_horiz_rounded),
                'QuickTriageUndo',
                '相册更多按钮',
              );
              await _pumpFrames(tester, 360);
              await _tapHitTestable(
                tester,
                find.byKey(const Key('album_quick_triage_tile')),
                'QuickTriageUndo',
                '闪电筛图入口',
                ensureVisibleFirst: true,
              );
              await _pumpFrames(tester, 840);
              expect(find.byType(QuickTriagePage), findsOneWidget);
            }

            Future<void> markTwoAndConfirmTrash() async {
              await _tapHitTestable(
                tester,
                find.byKey(const Key('triage_delete_btn')),
                'QuickTriageUndo',
                '第1张待删',
              );
              await _pumpFrames(tester, 360);
              await _tapHitTestable(
                tester,
                find.byKey(const Key('triage_delete_btn')),
                'QuickTriageUndo',
                '第2张待删',
              );
              await _pumpFrames(tester, 360);
              await _tapHitTestable(
                tester,
                find.byKey(const Key('triage_close_btn')),
                'QuickTriageUndo',
                '退出滑卡页',
              );
              await _pumpFrames(tester, 480);
              expect(
                find.byKey(const Key('triage_exit_confirm_sheet')),
                findsOneWidget,
              );
              await _tapHitTestable(
                tester,
                find.byKey(const Key('triage_confirm_trash_btn')),
                'QuickTriageUndo',
                '确认移入回收站',
              );
              await _pumpFrames(tester, 960);
            }

            // ---------- 场景 A：5 秒内撤销 -> 整批恢复且重启后磁盘仍保留 ----------
            await openQuickTriageFromAlbum();
            await markTwoAndConfirmTrash();

            expect(find.byType(QuickTriagePage), findsNothing);
            expect(env.lib.albumById(albumId)!.photos.length, 6);
            expect(env.lib.trashCount, 2);
            expect(find.byKey(const Key('trash_undo_snackbar')), findsOneWidget);

            await _tapHitTestable(
              tester,
              find.byKey(const Key('trash_undo_action_btn')),
              'QuickTriageUndo-A',
              '5秒撤销按钮',
            );
            await _pumpFrames(tester, 420);

            expect(env.lib.albumById(albumId)!.photos.length, 8);
            expect(env.lib.trashCount, 0);
            final rebootA = await env.rebootLibraryStore();
            addTearDown(rebootA.dispose);
            expect(
              rebootA.albumById(albumId)!.photos.map((p) => p.id).toSet(),
              equals(originalIds.toSet()),
              reason: '5 秒内点击撤销后，重建 Store 模拟重启磁盘照片必须 100% 保留',
            );
            expect(rebootA.trashCount, 0);

            // ---------- 场景 B：5 秒提示消失后仍可在回收站中恢复 ----------
            await openQuickTriageFromAlbum();
            await markTwoAndConfirmTrash();

            expect(find.byKey(const Key('trash_undo_snackbar')), findsOneWidget);
            expect(env.lib.albumById(albumId)!.photos.length, 6);
            expect(env.lib.trashCount, 2);

            // 推进超过 5 秒让撤销提示自动消失
            await _pumpFrames(tester, 6500);
            expect(
              find.byKey(const Key('trash_undo_snackbar')),
              findsNothing,
              reason: '超过 5 秒后撤销提示应自动消失',
            );
            // 仍可在回收站中恢复整批
            final trashIds = env.lib.trashItems.map((e) => e.id).toList();
            expect(trashIds.length, 2);
            final restoredFromTrash = await env.lib.restoreTrashItems(trashIds);
            await _pumpFrames(tester, 240);
            expect(restoredFromTrash, 2);
            expect(env.lib.albumById(albumId)!.photos.length, 8);
            final rebootB = await env.rebootLibraryStore();
            addTearDown(rebootB.dispose);
            expect(rebootB.albumById(albumId)!.photos.length, 8);
            expect(rebootB.trashCount, 0);

            // ---------- 场景 C：注入 disk_full 写盘失败 -> 无成功提示、无撤销条、留页可重试 ----------
            await openQuickTriageFromAlbum();
            await _tapHitTestable(
              tester,
              find.byKey(const Key('triage_delete_btn')),
              'QuickTriageUndo-C',
              '故障第1张待删',
            );
            await _pumpFrames(tester, 360);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('triage_delete_btn')),
              'QuickTriageUndo-C',
              '故障第2张待删',
            );
            await _pumpFrames(tester, 360);

            env.setDiskFull(true);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('triage_close_btn')),
              'QuickTriageUndo-C',
              '关闭触发确认弹窗(disk_full)',
            );
            await _pumpFrames(tester, 360);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('triage_confirm_trash_btn')),
              'QuickTriageUndo-C',
              '提交触发 disk_full 失败',
            );
            await _pumpFrames(tester, 720);

            // 断言：仍停留在 QuickTriagePage、无成功提示、无撤销条、待删队列保留、库未被误改
            expect(
              find.byType(QuickTriagePage),
              findsOneWidget,
              reason: 'disk_full 写盘失败后必须停留在 QuickTriagePage 供重试',
            );
            expect(find.byKey(const Key('trash_undo_snackbar')), findsNothing);
            expect(find.textContaining('已将 2 张照片移入'), findsNothing);
            expect(
              find.byKey(const Key('triage_pending_trash_chip')).hitTestable(),
              findsOneWidget,
              reason: '写盘失败后待删队列计数胶囊必须保留以允许重试',
            );
            expect(env.lib.albumById(albumId)!.photos.length, 8);
            expect(env.lib.trashCount, 0);

            // 解除 disk_full 后直接点击待删胶囊重试提交 -> 成功返回 AlbumPage 并展示 5 秒撤销条
            env.setDiskFull(false);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('triage_pending_trash_chip')),
              'QuickTriageUndo-C',
              '点击待删胶囊重试',
            );
            await _pumpFrames(tester, 480);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('triage_confirm_trash_btn')),
              'QuickTriageUndo-C',
              '重试确认移入回收站',
            );
            await _pumpFrames(tester, 960);
            expect(find.byType(QuickTriagePage), findsNothing);
            expect(find.byKey(const Key('trash_undo_snackbar')), findsOneWidget);
            expect(env.lib.albumById(albumId)!.photos.length, 6);

            // 排空 Toast/SnackBar 计时器后安全卸载
            await _pumpFrames(tester, 6500);
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          },
        );
      },
    );

    testWidgets(
      '12.2 独立双图对比淘汰 5 秒撤销入口（AlbumPage 多选2张 -> PhotoComparePage -> 返回 AlbumPage）：多选刷新 + 5秒撤销重启保留 + 消失后回收站恢复 + disk_full 留页不误刷新多选并重试',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const size = Size(320, 568);
        const scale = 1.5;
        await _runZeroOverflow(
          tester,
          'Stage3-Item6-Compare 320x568@1.5x',
          () async {
            _configureViewport(tester, size);
            final env = await createStage3DiskBackedStores(
              themeId: GalleryThemeId.eveningCinema,
              photoCount: 12,
            );
            addTearDown(env.lib.dispose);
            addTearDown(env.mem.dispose);
            final albumId = env.lib.albums.first.albumId;
            final originalIds = env.lib
                .albumById(albumId)!
                .photos
                .map((p) => p.id)
                .toList();

            await tester.pumpWidget(
              _wrapRedteamApp(
                size: size,
                textScale: scale,
                child: AlbumPage(
                  albumId: albumId,
                  libraryStore: env.lib,
                  interactionStore: env.mem,
                ),
              ),
            );
            await _pumpFrames(tester, 360);

            // 切网格模式并下滚露出照片卡
            await _tapHitTestable(tester, find.text('网格'), 'CompareUndo', '网格');
            await _pumpFrames(tester, 240);
            await tester.drag(
              find.byType(CustomScrollView).first,
              const Offset(0, -240),
            );
            await _pumpFrames(tester, 300);

            Future<void> ensureSelectTwoAndOpenCompare() async {
              if (find.text('管理').evaluate().isNotEmpty) {
                await _tapHitTestable(
                  tester,
                  find.text('管理'),
                  'CompareUndo',
                  '进入多选',
                );
                await _pumpFrames(tester, 200);
              }
              if (find.text('已选 2 帧').evaluate().isEmpty) {
                final cards = find.byType(GalleryPhotoCard).hitTestable();
                expect(cards, findsAtLeastNWidgets(3));
                if (find.text('已选 1 帧').evaluate().isNotEmpty) {
                  await tester.tap(cards.at(2));
                  await _pumpFrames(tester, 180);
                } else {
                  await tester.tap(cards.at(0));
                  await _pumpFrames(tester, 120);
                  await tester.tap(cards.at(1));
                  await _pumpFrames(tester, 180);
                }
              }
              expect(find.text('已选 2 帧'), findsOneWidget);
              await _tapHitTestable(
                tester,
                find.byKey(const Key('album_selection_more_btn')),
                'CompareUndo',
                '多选更多菜单',
              );
              await _pumpFrames(tester, 360);
              await _tapHitTestable(
                tester,
                find.byKey(const Key('album_compare_btn')),
                'CompareUndo',
                '打开双图对比',
              );
              await _pumpFrames(tester, 720);
              expect(find.byType(PhotoComparePage), findsOneWidget);
            }

            // ---------- 场景 A：淘汰 -> 返回 AlbumPage 多选刷新为「已选 1 帧」+ 5 秒撤销重启保留 ----------
            await ensureSelectTwoAndOpenCompare();
            await _tapHitTestable(
              tester,
              find.byKey(const Key('compare_eliminate_a_btn')),
              'CompareUndo-A',
              '淘汰图A',
            );
            await _pumpFrames(tester, 840);

            expect(find.byType(PhotoComparePage), findsNothing);
            expect(
              find.text('已选 1 帧'),
              findsOneWidget,
              reason: '淘汰成功后返回 AlbumPage 必须自动刷新多选状态为「已选 1 帧」',
            );
            expect(find.byKey(const Key('trash_undo_snackbar')), findsOneWidget);
            expect(env.lib.albumById(albumId)!.photos.length, 11);
            expect(env.lib.trashCount, 1);

            await _tapHitTestable(
              tester,
              find.byKey(const Key('trash_undo_action_btn')),
              'CompareUndo-A',
              '5秒撤销按钮',
            );
            await _pumpFrames(tester, 420);

            expect(env.lib.albumById(albumId)!.photos.length, 12);
            expect(env.lib.trashCount, 0);
            final rebootA = await env.rebootLibraryStore();
            addTearDown(rebootA.dispose);
            expect(
              rebootA.albumById(albumId)!.photos.map((p) => p.id).toSet(),
              equals(originalIds.toSet()),
              reason: '5 秒撤销淘汰后，重建 Store 模拟重启磁盘照片必须 100% 保留',
            );

            // ---------- 场景 B：再次淘汰并等 5 秒提示消失 -> 回收站仍可恢复 ----------
            await ensureSelectTwoAndOpenCompare();
            await _tapHitTestable(
              tester,
              find.byKey(const Key('compare_eliminate_a_btn')),
              'CompareUndo-B',
              '再次淘汰图A',
            );
            await _pumpFrames(tester, 840);
            expect(find.byKey(const Key('trash_undo_snackbar')), findsOneWidget);
            expect(env.lib.albumById(albumId)!.photos.length, 11);
            expect(env.lib.trashCount, 1);

            await _pumpFrames(tester, 6500);
            expect(find.byKey(const Key('trash_undo_snackbar')), findsNothing);
            final trashId = env.lib.trashItems.single.id;
            final restored = await env.lib.restoreTrashItems(<String>[trashId]);
            await _pumpFrames(tester, 240);
            expect(restored, 1);
            expect(env.lib.albumById(albumId)!.photos.length, 12);
            final rebootB = await env.rebootLibraryStore();
            addTearDown(rebootB.dispose);
            expect(rebootB.albumById(albumId)!.photos.length, 12);

            // ---------- 场景 C：注入 disk_full -> 停留在对比页无成功/撤销提示，返回后多选态未被误刷新，解除故障可重试 ----------
            await ensureSelectTwoAndOpenCompare();
            env.setDiskFull(true);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('compare_eliminate_a_btn')),
              'CompareUndo-C',
              'disk_full 下点击淘汰图A',
            );
            await _pumpFrames(tester, 720);

            expect(
              find.byType(PhotoComparePage),
              findsOneWidget,
              reason: 'disk_full 写盘失败后必须停留在 PhotoComparePage 绝不退出',
            );
            expect(find.byKey(const Key('trash_undo_snackbar')), findsNothing);
            expect(find.textContaining('已将淘汰照片移入'), findsNothing);
            expect(env.lib.albumById(albumId)!.photos.length, 12);
            expect(env.lib.trashCount, 0);

            // 主动点返回回到 AlbumPage：验证多选状态未被误刷新（依然保持「已选 2 帧」）
            await _tapHitTestable(
              tester,
              find.byIcon(Icons.arrow_back_ios_new_rounded).last,
              'CompareUndo-C',
              '从对比页返回相册',
            );
            await _pumpFrames(tester, 840);
            expect(find.byType(PhotoComparePage), findsNothing);
            expect(
              find.text('已选 2 帧'),
              findsOneWidget,
              reason: '写盘失败未淘汰时，返回 AlbumPage 绝不可误刷新多选态',
            );
            expect(find.byKey(const Key('trash_undo_snackbar')), findsNothing);

            // 解除 disk_full 后再次进入对比页重试淘汰 -> 成功返回并刷新为「已选 1 帧」+ 展示 5 秒撤销条
            env.setDiskFull(false);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('album_selection_more_btn')),
              'CompareUndo-C',
              '再次打开多选更多菜单',
            );
            await _pumpFrames(tester, 360);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('album_compare_btn')),
              'CompareUndo-C',
              '再次打开对比页重试',
            );
            await _pumpFrames(tester, 720);
            await _tapHitTestable(
              tester,
              find.byKey(const Key('compare_eliminate_a_btn')),
              'CompareUndo-C',
              '解除故障后淘汰图A',
            );
            await _pumpFrames(tester, 840);

            expect(find.byType(PhotoComparePage), findsNothing);
            expect(find.text('已选 1 帧'), findsOneWidget);
            expect(find.byKey(const Key('trash_undo_snackbar')), findsOneWidget);
            expect(env.lib.albumById(albumId)!.photos.length, 11);

            // 排空 Toast/SnackBar 计时器后安全卸载
            await _pumpFrames(tester, 6500);
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          },
        );
      },
    );
  });

  // =========================================================================
  // 13. 阶段 2 方案二合并测试版专项回归：velvetDark 暗室防闪白 + 0 分类软删 + 阳光桌面无侵入
  // =========================================================================
  group('13. 阶段 2 方案二合并回归（暗室 velvetDark 防闪白 + 0 分类与回收站 + 阳光桌面 0 侵入）', () {
    testWidgets(
      '13.1 VaultGatePage & VaultHomePage 在 ThemeAtmosphere.velvetDark 下强制映射 eveningCinema 深炭底色防闪白',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        _configureViewport(tester, const Size(360, 740));

        final stores = await createStores(
          themeId: GalleryThemeId.warmPaper,
          photoCount: 2,
        );
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        stores.lib.setThemeAtmosphere(ThemeAtmosphere.velvetDark);

        final lockedVault = await createMockVaultStore(
          initialStatus: const VaultStatus(
            initialized: true,
            unlocked: false,
          ),
        );
        addTearDown(lockedVault.dispose);

        await tester.pumpWidget(
          _wrapRedteamApp(
            size: const Size(360, 740),
            textScale: 1.0,
            vaultStore: lockedVault,
            child: VaultGatePage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              vaultStore: lockedVault,
            ),
          ),
        );
        await _pumpFrames(tester, 300);

        final gateScaffold = tester.widget<Scaffold>(
          find.byKey(const Key('vault_gate_page')),
        );
        expect(
          gateScaffold.backgroundColor,
          GalleryThemePack.eveningCinema.canvasBase,
          reason: 'velvetDark 下 VaultGatePage 必须映射 eveningCinema 深炭底色防闪白',
        );

        final unlockedVault = await createMockVaultStore(
          initialStatus: const VaultStatus(
            initialized: true,
            unlocked: true,
            mode: VaultMode.primary,
          ),
        );
        addTearDown(unlockedVault.dispose);

        await tester.pumpWidget(
          _wrapRedteamApp(
            size: const Size(360, 740),
            textScale: 1.0,
            vaultStore: unlockedVault,
            child: VaultHomePage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              vaultStore: unlockedVault,
            ),
          ),
        );
        await _pumpFrames(tester, 300);

        final homeScaffold = tester.widget<Scaffold>(
          find.byKey(const Key('vault_home_page')),
        );
        expect(
          homeScaffold.backgroundColor,
          GalleryThemePack.eveningCinema.canvasBase,
          reason: 'velvetDark 下 VaultHomePage 必须映射 eveningCinema 深炭底色防闪白',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '13.2 0 自定义分类态 + 首页零侵入态（常态零状态横幅、长按标题进暗室）+ 回收站软删恢复闭环',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        _configureViewport(tester, const Size(360, 740));

        final stores = await createStores(
          themeId: GalleryThemeId.warmPaper,
          photoCount: 3,
        );
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        // 清空全部自定义分类至 0 分类态
        for (final cat in List<String>.from(stores.lib.categories)) {
          stores.lib.deleteCategory(cat);
        }
        expect(stores.lib.categories, isEmpty);

        final vaultStore = await createMockVaultStore(
          initialStatus: const VaultStatus(
            initialized: true,
            unlocked: false,
          ),
        );
        addTearDown(vaultStore.dispose);

        await tester.pumpWidget(
          _wrapRedteamApp(
            size: const Size(360, 740),
            textScale: 1.0,
            vaultStore: vaultStore,
            child: HomeShellPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
            ),
          ),
        );
        await _pumpFrames(tester, 450);

        // 常态下首页 0 额外横幅侵扰
        expect(find.byKey(const Key('home_persistence_error_banner')), findsNothing);
        expect(find.byKey(const Key('home_pending_imports_banner')), findsNothing);
        expect(find.byKey(const Key('home_vault_secret_title')), findsOneWidget);

        // 0 分类状态下软删相册并从回收站恢复闭环
        final targetAlbumId = stores.lib.albums.first.albumId;
        final batchId = await stores.lib.softDeleteAlbum(targetAlbumId);
        expect(batchId, isNotNull);
        expect(stores.lib.trashCount, 3);
        final restored = await stores.lib.restoreTrashBatch(batchId!);
        expect(restored, 1);
        expect(stores.lib.trashCount, 0);
        expect(stores.lib.albumById(targetAlbumId)?.photos.length, 3);

        // 隐蔽长按首页标题「与你同框」可唤起隐私暗室门禁
        await tester.longPress(find.byKey(const Key('home_vault_secret_title')));
        await _pumpFrames(tester, 450);
        expect(find.byKey(const Key('vault_gate_page')), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '13.3 暗室锁定态点击「移入隐私暗室」-> VaultGatePage(popOnUnlock: true) 解锁后直返原页并立即完成迁移',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        _configureViewport(tester, const Size(360, 780));

        final stores = await createStores(
          themeId: GalleryThemeId.warmPaper,
          photoCount: 3,
        );
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        final album = stores.lib.albums.first;

        final lockedVault = await createMockVaultStore(
          initialStatus: const VaultStatus(
            initialized: true,
            unlocked: false,
          ),
        );
        addTearDown(lockedVault.dispose);

        await tester.pumpWidget(
          _wrapRedteamApp(
            size: const Size(360, 780),
            textScale: 1.0,
            vaultStore: lockedVault,
            child: AlbumPage(
              albumId: album.albumId,
              libraryStore: stores.lib,
              interactionStore: stores.mem,
            ),
          ),
        );
        await _pumpFrames(tester, 450);

        await tester.tap(find.text('网格'));
        await _pumpFrames(tester, 250);
        await tester.drag(
          find.byType(CustomScrollView).first,
          const Offset(0, -240),
        );
        await _pumpFrames(tester, 250);
        await tester.tap(find.text('管理'));
        await _pumpFrames(tester, 200);
        await tester.tap(find.byType(GalleryPhotoCard).hitTestable().first);
        await _pumpFrames(tester, 200);

        // 点击「更多」->「移入隐私暗室」弹出门禁页（popOnUnlock: true）
        await tester.tap(find.byKey(const Key('album_selection_more_btn')));
        await _pumpFrames(tester, 360);
        await tester.tap(find.byKey(const Key('album_move_to_vault_btn')));
        await _pumpFrames(tester, 450);

        expect(find.byKey(const Key('vault_gate_page')), findsOneWidget);
        expect(find.byKey(const Key('vault_home_page')), findsNothing);

        // 输入默认正确主密码 1234 并提交解锁
        for (final digit in const <String>['1', '2', '3', '4']) {
          await tester.tap(find.byKey(Key('vault_pin_key_$digit')));
          await _pumpFrames(tester, 60);
        }
        await tester.tap(find.byKey(const Key('vault_pin_submit')));
        await _pumpFrames(tester, 700);

        // 必须直接返回原 AlbumPage（绝不跳入 VaultHomePage）并已完成加密迁移
        expect(find.byKey(const Key('vault_home_page')), findsNothing);
        expect(find.byKey(const Key('vault_gate_page')), findsNothing);
        expect(find.byType(AlbumPage), findsOneWidget);
        expect(lockedVault.isUnlocked, isTrue);
        expect(lockedVault.items.length, 1);
        expect(stores.lib.albumById(album.albumId)!.photos.length, 2);

        await _pumpFrames(tester, 2500);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test(
      '13.4 全 5 套纯色主题撤销浮条（paperSurface+accent）与 dangerColor+onAccent 对比度均 >= 4.5:1',
      () {
        for (final id in GalleryThemeId.values) {
          final pack = GalleryThemePack.of(id);
          final undoAccentContrast = _contrastRatio(
            pack.accent,
            pack.paperSurface,
          );
          final dangerOnAccentContrast = _contrastRatio(
            pack.onAccent,
            pack.dangerColor,
          );
          expect(
            undoAccentContrast,
            greaterThanOrEqualTo(4.5),
            reason: '${id.name} 撤销按钮与浮条底色对比度不足: $undoAccentContrast',
          );
          expect(
            dangerOnAccentContrast,
            greaterThanOrEqualTo(4.5),
            reason: '${id.name} dangerColor 实心按钮文字对比度不足: $dangerOnAccentContrast',
          );
        }
      },
    );
  });
}
