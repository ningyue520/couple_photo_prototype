import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home/home_album_cards.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/motion_moments_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/diagnostic_log_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/card_swap_stack.dart';
import 'package:couple_photo_prototype/widgets/create_album_sheet.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/liquid_glass.dart';
import 'package:couple_photo_prototype/widgets/postcard_export_sheet.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/foundation.dart';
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

// 极端长文案夹具（精确字数）
const String kLongAlbumTitle40 =
    '跨越四季与星辰大海的独家浪漫摄影回忆珍藏纪念画册合集第一辑完整版典藏永远不忘呀';
const String kLongBgmTitle35 =
    '夏夜晚风里的海边钢琴与海浪轻语完整珍藏加长版Live现场纪念珍藏';
const String kLongWhisper80 =
    '那天傍晚的海风特别温柔，我们沿着长长的防波堤一直走到灯塔脚下，看橘红色的晚霞慢慢融进深蓝色的海面，耳机里单曲循环着你最爱的钢琴曲，当时我就暗暗决定要陪你走完往后每一个春夏秋冬。';
const String kLongLocation30 =
    '南澳岛青澳湾环海木栈道观日落灯塔东侧第三座礁石咖啡观景露台';
const String kLongCaption =
    '落日熔金把海面铺满碎钻般的波光，你转过身喊我看浪花时眼睛里闪着比晚霞还温柔的光芒';

const List<Size> kScreenMatrix = <Size>[
  Size(320, 568), // 极窄小屏
  Size(360, 780), // 典型安卓窄屏
  Size(390, 844), // 标准屏
  Size(412, 915), // 20:9 大屏
];

const List<double> kTextScaleMatrix = <double>[1.0, 1.35, 1.5];

const List<ThemeAtmosphere> kThemeMatrix = <ThemeAtmosphere>[
  ThemeAtmosphere.velvetDark,
  ThemeAtmosphere.morningLight,
];

/// 精选覆盖全部 4 种尺寸 × 3 种字体 × 2 种主题的高压测试点，
/// 既保证每个维度全遍历，又重点覆盖最易炸裂的极窄+超大字+深浅双态。
const List<({Size size, double scale, ThemeAtmosphere theme})>
kAdversarialLayoutCases = <({Size size, double scale, ThemeAtmosphere theme})>[
  (size: Size(320, 568), scale: 1.5, theme: ThemeAtmosphere.velvetDark),
  (size: Size(320, 568), scale: 1.5, theme: ThemeAtmosphere.morningLight),
  (size: Size(320, 568), scale: 1.35, theme: ThemeAtmosphere.velvetDark),
  (size: Size(360, 780), scale: 1.5, theme: ThemeAtmosphere.morningLight),
  (size: Size(360, 780), scale: 1.35, theme: ThemeAtmosphere.velvetDark),
  (size: Size(390, 844), scale: 1.5, theme: ThemeAtmosphere.velvetDark),
  (size: Size(390, 844), scale: 1.0, theme: ThemeAtmosphere.morningLight),
  (size: Size(412, 915), scale: 1.5, theme: ThemeAtmosphere.morningLight),
  (size: Size(412, 915), scale: 1.0, theme: ThemeAtmosphere.velvetDark),
];

/// 合法 2 帧 1x1 动画 GIF89a 字节。
final Uint8List _kAnimatedGifBytes = Uint8List.fromList(<int>[
  0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
  0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00,
  0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF,
  0x21, 0xFF, 0x0B,
  0x4E, 0x45, 0x54, 0x53, 0x43, 0x41, 0x50, 0x45, 0x32, 0x2E, 0x30,
  0x03, 0x01, 0x00, 0x00, 0x00,
  0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
  0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  0x02, 0x02, 0x44, 0x01, 0x00,
  0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
  0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  0x02, 0x02, 0x4C, 0x01, 0x00,
  0x3B,
]);

Future<String> _writeSolidPng(
  Directory dir, {
  required String fileName,
  int width = 64,
  int height = 80,
  Color color = const Color(0xFF3E566E),
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(color, BlendMode.src);
  final image = await recorder.endRecording().toImage(width, height);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
  return file.path;
}

Future<String> _writeAnimatedGif(
  Directory dir, {
  String fileName = 'anim.gif',
}) async {
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(_kAnimatedGifBytes, flush: true);
  return file.path;
}

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  await tester.pump();
  const step = Duration(milliseconds: 60);
  final count = (totalMs / 60).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

String _fmtDate(DateTime dt) =>
    '${dt.year.toString().padLeft(4, '0')}.'
    '${dt.month.toString().padLeft(2, '0')}.'
    '${dt.day.toString().padLeft(2, '0')}';

/// 严格拦截所有 FlutterError（包含 0.1px RenderFlex overflow 与异常）。
Future<void> _runWithZeroFlutterErrors(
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
  final String errorReport = errors
      .map((e) {
        final ctx = e.context?.toDescription() ?? '';
        final info = e.informationCollector
                ?.call()
                .take(4)
                .map((n) => n.toDescription())
                .join(' | ') ??
            '';
        return '${e.exceptionAsString()} [ctx=$ctx] [info=$info]';
      })
      .join('\n---\n');

  if (errors.isNotEmpty) {
    fail(
      '[$contextLabel] 捕获到 ${errors.length} 个 FlutterError（零容忍）:\n'
      '$errorReport'
      '${bodyError != null ? '\n[伴随测试失败]: $bodyError' : ''}',
    );
  }
  if (uncaught != null) {
    fail('[$contextLabel] 发生未捕获异常: $uncaught');
  }
  if (bodyError != null) {
    Error.throwWithStackTrace(bodyError, bodyStack!);
  }
}

Widget _wrapViewport({
  required Size size,
  required double textScale,
  required Widget child,
  bool disableAnimations = false,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      devicePixelRatio: 1.0,
      textScaler: TextScaler.linear(textScale),
      disableAnimations: disableAnimations,
    ),
    child: MaterialApp(
      theme: AppTheme.buildTheme(),
      builder: (context, inner) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: inner ?? const SizedBox.shrink(),
        );
      },
      home: child,
    ),
  );
}

void _configureViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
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

PhotoItem _makeExtremePhoto({
  required String id,
  required String assetPath,
  required String dateLabel,
  String timeLabel = '18:30',
  String caption = kLongCaption,
  String location = kLongLocation30,
  String aspectHint = 'portrait',
  PhotoMediaType mediaType = PhotoMediaType.still,
  String? motionVideoPath,
  int? motionDurationMs,
  bool hasMotionAudio = false,
  String? takenTimeSource = 'exif',
  int? takenAtMs,
  int initialHearts = 5,
  List<WhisperNote> presetWhispers = const <WhisperNote>[],
  bool isLightTone = false,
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
    primaryAuraHex: isLightTone ? '#F6F1EA' : '#232F40',
    secondaryAuraHex: isLightTone ? '#EDE5DB' : '#2D2438',
    highlightAuraHex: '#C9A472',
    isLightTone: isLightTone,
    exifTag: '35mm · Portra 400 · f/1.8 · 1/500s',
    initialHearts: initialHearts,
    presetWhispers: presetWhispers,
    createdAtMs: takenAtMs ?? 1765000000000,
    takenAtMs: takenAtMs,
    takenTimeSource: takenTimeSource,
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
  late String darkPhotoPath;
  late String lightPhotoPath;
  late String freshDarkImportPath;
  late String freshLightImportPath;
  late String gifPhotoPath;
  late String liveVideoPath;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v62_adversarial_qa_');
    darkPhotoPath = await _writeSolidPng(
      tempDir,
      fileName: 'dark_photo.png',
      color: const Color(0xFF0A0D12),
    );
    lightPhotoPath = await _writeSolidPng(
      tempDir,
      fileName: 'light_photo.png',
      color: const Color(0xFFFDFBF8),
    );
    freshDarkImportPath = await _writeSolidPng(
      tempDir,
      fileName: 'fresh_dark_import.png',
      color: const Color(0xFF080A0E),
    );
    freshLightImportPath = await _writeSolidPng(
      tempDir,
      fileName: 'fresh_light_import.png',
      color: const Color(0xFFFEFCFA),
    );
    gifPhotoPath = await _writeAnimatedGif(tempDir, fileName: 'motion.gif');
    liveVideoPath =
        '${tempDir.path}${Platform.pathSeparator}live_sample.motion.mp4';
    File(liveVideoPath).writeAsBytesSync(const <int>[0, 1, 2, 3, 4, 5, 6, 7]);
  });

  tearDownAll(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {
        // Windows 环境下图像解码异步释放句柄时忽略清理锁冲突
      }
    }
  });

  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    PhotoImageProviders.clearProviderCache();
    PhotoPaletteExtractor.clearCache();
    DiagnosticLogService.instance.clear();
    SoundService.instance.isMuted.value = false;
    SoundService.instance.acknowledgeAudioFocusLost();

    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
      if (call.method == 'prepare') {
        return <String, dynamic>{
          'textureId': 501,
          'width': 720,
          'height': 960,
          'durationMs': 1600,
        };
      }
      return true;
    });
    messenger.setMockMethodCallHandler(_backupChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      if (call.method == 'deletePhotoFile') return true;
      if (call.method == 'exportDiagnostics') return const <Object>[];
      return null;
    });
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _soundEventChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _backupProgressChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _importProgressChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _motionPlayerEventChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    PhotoImageProviders.clearProviderCache();
    PhotoPaletteExtractor.clearCache();
    DiagnosticLogService.instance.clear();
    SoundService.instance.isMuted.value = false;
    SoundService.instance.acknowledgeAudioFocusLost();

    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_wakelockChannel, null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, null);
    messenger.setMockMethodCallHandler(_backupChannel, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
    messenger.setMockStreamHandler(_soundEventChannel, null);
    messenger.setMockStreamHandler(_backupProgressChannel, null);
    messenger.setMockStreamHandler(_importProgressChannel, null);
    messenger.setMockStreamHandler(_motionPlayerEventChannel, null);
  });

  Future<({AlbumLibraryStore lib, MemoryInteractionStore mem})>
  createExtremeStores({
    required ThemeAtmosphere atmosphere,
    int primaryAlbumPhotoCount = 8,
    bool enableCombinedCapsule = true,
    bool includeEmptyCategory = true,
  }) async {
    final storage = <String, String>{};
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final file = _resolveStorageFile(call.arguments);
      if (call.method == 'read') return storage[file];
      if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        storage[file] = args['content'] as String;
        return true;
      }
      return null;
    });

    final now = DateTime.now();
    final lastYearSameDay = DateTime(
      now.year - 1,
      now.month,
      now.month == 2 && now.day == 29 ? 28 : now.day,
    );
    final lastYearDateStr = _fmtDate(lastYearSameDay);

    final lib = AlbumLibraryStore();
    final mem = MemoryInteractionStore();
    await lib.load();
    await mem.load();
    lib.setThemeAtmosphere(atmosphere);
    lib.updateCoupleProfile(
      coupleLabel: '星辰小满 & 海风阿泽',
      anniversaryDate: enableCombinedCapsule ? lastYearDateStr : '',
      signature: '穿越人海与四季，把每一次并肩的光影都温柔珍藏在只属于我们的秘密画廊里',
    );
    if (includeEmptyCategory) {
      lib.addCategory('待写篇章');
    }

    final whispersMulti = <WhisperNote>[
      const WhisperNote(
        author: '星辰小满',
        text: kLongWhisper80,
        timeLabel: '18:32',
      ),
      const WhisperNote(
        author: '海风阿泽',
        text: kLongWhisper80,
        timeLabel: '18:35',
      ),
      const WhisperNote(
        author: '星辰小满',
        text: kLongWhisper80,
        timeLabel: '18:40',
      ),
    ];

    final photos1 = List<PhotoItem>.generate(primaryAlbumPhotoCount, (i) {
      final isLive = i % 3 == 0;
      final isGif = i % 3 == 1;
      return _makeExtremePhoto(
        id: 'adv_p_$i',
        assetPath: isGif
            ? gifPhotoPath
            : (i.isEven ? darkPhotoPath : lightPhotoPath),
        dateLabel: i < 2 ? lastYearDateStr : '2025.09.19',
        timeLabel: '18:${(i % 60).toString().padLeft(2, '0')}',
        aspectHint: i.isEven ? 'landscape' : 'portrait',
        mediaType: isLive
            ? PhotoMediaType.motionPhoto
            : (isGif ? PhotoMediaType.animatedGif : PhotoMediaType.still),
        motionVideoPath: isLive ? liveVideoPath : null,
        motionDurationMs: isLive ? 1800 : null,
        hasMotionAudio: isLive,
        takenAtMs: DateTime(
          i < 2 ? lastYearSameDay.year : 2025,
          i < 2 ? lastYearSameDay.month : 9,
          i < 2 ? lastYearSameDay.day : 19,
          18,
          i % 60,
        ).millisecondsSinceEpoch,
        takenTimeSource: 'exif',
        presetWhispers: i == 0 ? whispersMulti : const <WhisperNote>[],
        isLightTone: !i.isEven,
      );
    });

    lib.createAlbum(
      title: kLongAlbumTitle40,
      subtitle: '风很大，但橘子汽水与海边落日都是甜的，这本画册装满了我们数不清的细碎温柔',
      date: lastYearDateStr,
      category: '旅行',
      initialPhotos: photos1,
      isPinned: true,
      bgmPath: '/app/files/user_audio/extreme_bgm.mp3',
      bgmTitle: kLongBgmTitle35,
    );

    // 次级相册用于 CardSwap 3D 叠牌压测
    final photos2 = <PhotoItem>[
      _makeExtremePhoto(
        id: 'swap_live',
        assetPath: darkPhotoPath,
        dateLabel: '2025.10.01',
        mediaType: PhotoMediaType.motionPhoto,
        motionVideoPath: liveVideoPath,
        motionDurationMs: 1600,
        hasMotionAudio: true,
      ),
      _makeExtremePhoto(
        id: 'swap_gif',
        assetPath: gifPhotoPath,
        dateLabel: '2025.10.01',
        mediaType: PhotoMediaType.animatedGif,
      ),
      _makeExtremePhoto(
        id: 'swap_still_1',
        assetPath: lightPhotoPath,
        dateLabel: '2025.10.01',
        aspectHint: 'landscape',
      ),
      _makeExtremePhoto(
        id: 'swap_still_2',
        assetPath: darkPhotoPath,
        dateLabel: '2025.10.01',
        aspectHint: 'portrait',
      ),
    ];

    lib.createAlbum(
      title: kLongAlbumTitle40,
      subtitle: '第二本超长标题叠牌测试画册',
      date: '2025.10.01',
      category: '日常',
      initialPhotos: photos2,
      bgmPath: '/app/files/user_audio/second_bgm.mp3',
      bgmTitle: kLongBgmTitle35,
    );

    lib.clearRecentlyAddedMarkers();
    return (lib: lib, mem: mem);
  }

  // =========================================================================
  // 1. 极端 UI 排版轰炸（全 9 大核心页面与弹窗 × 4尺寸 × 3字体 × 深浅双主题）
  // =========================================================================
  group('1. 极端 UI 排版轰炸（零 overflow / 零异常 / 核心按钮 hitTestable）', () {
    testWidgets(
      '1.1 首页「相册」Tab（双徽章胶囊展开/折叠 + 动态瞬间顺延在置顶下方 + CardSwap + 空分类态）',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in kAdversarialLayoutCases) {
          final label =
              'HomeAlbums ${c.size.width.toInt()}x${c.size.height.toInt()} '
              'scale=${c.scale} ${c.theme.name}';
          await _runWithZeroFlutterErrors(tester, label, () async {
            _configureViewport(tester, c.size);
            final stores = await createExtremeStores(atmosphere: c.theme);
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);

            await tester.pumpWidget(
              _wrapViewport(
                size: c.size,
                textScale: c.scale,
                child: HomeShellPage(
                  libraryStore: stores.lib,
                  interactionStore: stores.mem,
                ),
              ),
            );
            await _pumpFrames(tester, 420);

            // 验证双徽章时光胶囊展开态存在且按钮可点击
            final capsule = find.byKey(const Key('home_memories_capsule'));
            final playBtn = find.byKey(const Key('home_memories_capsule_play'));
            final dismissBtn = find.byKey(
              const Key('home_memories_capsule_dismiss'),
            );
            expect(capsule, findsOneWidget, reason: '$label: 应展示双徽章时光胶囊');
            expect(
              playBtn.hitTestable(),
              findsOneWidget,
              reason: '$label: 胶囊放映按钮必须可点击',
            );
            expect(
              dismissBtn.hitTestable(),
              findsOneWidget,
              reason: '$label: 胶囊收起按钮必须可点击',
            );

            // 验证单槽位顺延：胶囊在置顶大画报上方，动态瞬间入口顺延到置顶大画报下方
            final featured = find.byType(HomeFeaturedAlbumCard);
            expect(featured, findsOneWidget);
            final capsuleY = tester.getTopLeft(capsule).dy;
            final featuredY = tester.getTopLeft(featured).dy;
            expect(
              capsuleY,
              lessThan(featuredY),
              reason: '$label: 时光胶囊必须位于置顶大画报上方',
            );

            final motionEntry = find.byKey(
              const Key('home_motion_moments_entry'),
            );
            final scrollControllerPos = tester
                .state<ScrollableState>(
                  find
                      .descendant(
                        of: find.byType(CustomScrollView).first,
                        matching: find.byType(Scrollable),
                      )
                      .first,
                )
                .position;
            final featuredAbsY = featuredY + scrollControllerPos.pixels;
            await tester.scrollUntilVisible(
              motionEntry,
              140,
              scrollable: find
                  .descendant(
                    of: find.byType(CustomScrollView).first,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            await _pumpFrames(tester, 180);
            expect(motionEntry, findsOneWidget);
            final motionAbsY =
                tester.getTopLeft(motionEntry).dy + scrollControllerPos.pixels;
            expect(
              motionAbsY,
              greaterThan(featuredAbsY),
              reason: '$label: 有胶囊时动态瞬间入口必须顺延至置顶大画报下方',
            );

            // 滚动到 CardSwap 3D 叠牌宽卡并验证零溢出 + 长按弹出相册上下文菜单零溢出
            final horizontalCard = find.byType(HomeHorizontalAlbumCard);
            await tester.scrollUntilVisible(
              horizontalCard,
              200,
              scrollable: find
                  .descendant(
                    of: find.byType(CustomScrollView).first,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            await _pumpFrames(tester, 200);
            expect(horizontalCard, findsOneWidget);

            await tester.longPress(horizontalCard);
            await _pumpFrames(tester, 360);
            expect(find.text('删除此相册').hitTestable(), findsOneWidget);
            Navigator.of(tester.element(find.text('删除此相册'))).pop();
            await _pumpFrames(tester, 240);
            expect(find.byType(CardSwapStack), findsOneWidget);

            // 滚回顶部测试胶囊收起 → 折叠态 → 再展开
            await tester.drag(
              find.byType(CustomScrollView).first,
              const Offset(0, 600),
            );
            await _pumpFrames(tester, 300);
            await tester.tap(dismissBtn);
            await _pumpFrames(tester, 240);
            final collapsed = find.byKey(
              const Key('home_memories_capsule_collapsed'),
            );
            expect(collapsed.hitTestable(), findsOneWidget);
            await tester.tap(collapsed);
            await _pumpFrames(tester, 240);
            expect(capsule, findsOneWidget);

            // 切到空分类 Tab 验证空分类态与创建按钮可点击（分类条为横向 ListView，需横向滚出尾部标签）
            final emptyTab = find.text('待写篇章');
            await tester.scrollUntilVisible(
              emptyTab,
              120,
              scrollable: find
                  .descendant(
                    of: find.byType(ListView).first,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            await _pumpFrames(tester, 180);
            await tester.tap(emptyTab);
            await _pumpFrames(tester, 420);
            expect(find.byType(HomeEmptyCategoryState), findsOneWidget);
            expect(
              find.text('创建「待写篇章」相册').hitTestable(),
              findsOneWidget,
              reason: '$label: 空分类态创建按钮必须可点击',
            );

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }
      },
    );

    testWidgets('1.2 首页「全部时光」Tab（5 项筛选胶囊 + 2/3/4 列网格 + 多选底栏）', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final c in kAdversarialLayoutCases) {
        final label =
            'HomeTimeline ${c.size.width.toInt()}x${c.size.height.toInt()} '
            'scale=${c.scale} ${c.theme.name}';
        await _runWithZeroFlutterErrors(tester, label, () async {
          _configureViewport(tester, c.size);
          final stores = await createExtremeStores(atmosphere: c.theme);
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);

          await tester.pumpWidget(
            _wrapViewport(
              size: c.size,
              textScale: c.scale,
              child: HomeShellPage(
                libraryStore: stores.lib,
                interactionStore: stores.mem,
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          // 切到「照片」Tab（320dp 窄屏下非激活 Tab 隐藏文字但保留完整 Semantics 标签）
          final timelineTabBtn = find.bySemanticsLabel('照片');
          expect(timelineTabBtn.hitTestable(), findsOneWidget);
          await tester.tap(timelineTabBtn);
          await _pumpFrames(tester, 360);

          // 验证 5 项筛选胶囊可滚动触达并切换零溢出
          for (final filterKey in const <String>[
            'timeline_filter_all',
            'timeline_filter_motion',
            'timeline_filter_still',
            'timeline_filter_hearts',
            'timeline_filter_whispers',
          ]) {
            final f = find.byKey(Key(filterKey));
            await tester.ensureVisible(f);
            await _pumpFrames(tester, 120);
            expect(f.hitTestable(), findsOneWidget, reason: '$label: $filterKey 不可点击');
            await tester.tap(f);
            await _pumpFrames(tester, 180);
          }
          final allFilterBtn = find.byKey(const Key('timeline_filter_all'));
          await tester.ensureVisible(allFilterBtn);
          await _pumpFrames(tester, 120);
          await tester.tap(allFilterBtn);
          await _pumpFrames(tester, 180);

          // 切换 2 / 3 / 4 列网格
          for (final cols in const <String>['2列', '4列', '3列']) {
            final btn = find.text(cols);
            expect(btn.hitTestable(), findsOneWidget, reason: '$label: $cols 不可点击');
            await tester.tap(btn);
            await _pumpFrames(tester, 180);
          }

          // 进入多选模式并检查方案二清爽 3 键多选底栏（移入相册 / 删除 / 更多）
          final selectBtn = find.text('选择');
          expect(selectBtn.hitTestable(), findsOneWidget);
          await tester.tap(selectBtn);
          await _pumpFrames(tester, 240);

          expect(
            find.byKey(const Key('timeline_selection_move_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('timeline_selection_delete_btn')).hitTestable(),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('timeline_selection_more_btn')).hitTestable(),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('timeline_selection_more_btn')));
          await _pumpFrames(tester, 360);
          expect(
            find.byKey(const Key('timeline_batch_edit_tile')).hitTestable(),
            findsOneWidget,
          );
          Navigator.of(
            tester.element(find.byKey(const Key('timeline_selection_more_sheet'))),
          ).pop();
          await _pumpFrames(tester, 240);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    });

    testWidgets(
      '1.3 相册内页（40字标题封面 + 120张画册/网格 + 动态筛选 + 多选底栏 + 更多菜单超长曲名 + 配乐子面板）',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in kAdversarialLayoutCases) {
          final label =
              'AlbumPage ${c.size.width.toInt()}x${c.size.height.toInt()} '
              'scale=${c.scale} ${c.theme.name}';
          await _runWithZeroFlutterErrors(tester, label, () async {
            _configureViewport(tester, c.size);
            final stores = await createExtremeStores(
              atmosphere: c.theme,
              primaryAlbumPhotoCount: 120,
            );
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);
            // 额外创建 5 本 40 字超长相册，压测「移动到相册」在 320×568 @ 1.5x 最大列表高度下绝不溢出
            for (var extra = 0; extra < 5; extra++) {
              stores.lib.createAlbum(
                title: '${kLongAlbumTitle40}_$extra',
                subtitle: '目标相册 $extra',
                date: '2025.11.0${extra + 1}',
                category: '日常',
                initialPhotos: <PhotoItem>[
                  _makeExtremePhoto(
                    id: 'move_target_p_$extra',
                    assetPath: extra.isEven ? darkPhotoPath : lightPhotoPath,
                    dateLabel: '2025.11.0${extra + 1}',
                  ),
                ],
              );
            }
            final album = stores.lib.albums.first;

            await tester.pumpWidget(
              _wrapViewport(
                size: c.size,
                textScale: c.scale,
                child: AlbumPage(
                  albumId: album.albumId,
                  libraryStore: stores.lib,
                  interactionStore: stores.mem,
                ),
              ),
            );
            await _pumpFrames(tester, 420);

            // 切到网格并验证动态筛选
            final gridBtn = find.text('网格');
            expect(gridBtn.hitTestable(), findsOneWidget);
            await tester.tap(gridBtn);
            await _pumpFrames(tester, 240);

            // 切换动态筛选
            final motionFilter = find.byKey(const Key('album_filter_motion'));
            await tester.ensureVisible(motionFilter);
            await _pumpFrames(tester, 120);
            expect(motionFilter.hitTestable(), findsOneWidget);
            await tester.tap(motionFilter);
            await _pumpFrames(tester, 240);

            final allFilter = find.byKey(const Key('album_filter_all'));
            await tester.ensureVisible(allFilter);
            await tester.tap(allFilter);
            await _pumpFrames(tester, 180);

            // 向下滚动触发吸顶态，验证吸顶栏下「动态」「管理」「更多」唯一且 100% hitTestable
            await tester.drag(
              find.byType(CustomScrollView).first,
              const Offset(0, -460),
            );
            await _pumpFrames(tester, 360);
            expect(
              find.byKey(const Key('album_filter_motion')).hitTestable(),
              findsOneWidget,
              reason: '$label: 吸顶态下动态筛选必须仍可点击',
            );
            final manageBtn = find.text('管理');
            expect(
              manageBtn.hitTestable(),
              findsOneWidget,
              reason: '$label: 吸顶态下管理按钮必须唯一且可点击',
            );
            await tester.tap(manageBtn);
            await _pumpFrames(tester, 200);

            // 点选第 1 张可见网格照片，触发「已选 1 帧」+ 方案二极净 3 键底栏（「移入相册 / 删除 / 更多」）
            final visibleCards = find.byType(GalleryPhotoCard).hitTestable();
            expect(visibleCards, findsWidgets);
            await tester.tap(visibleCards.first);
            await _pumpFrames(tester, 200);
            expect(find.text('已选 1 帧'), findsOneWidget);
            expect(
              find.byKey(const Key('album_selection_move_btn')).hitTestable(),
              findsOneWidget,
              reason: '$label: 选中1张时「移入相册」必须可点击',
            );
            expect(
              find.byKey(const Key('album_selection_delete_btn')).hitTestable(),
              findsOneWidget,
              reason: '$label: 选中1张时「删除」必须可点击',
            );
            expect(
              find.byKey(const Key('album_selection_more_btn')).hitTestable(),
              findsOneWidget,
              reason: '$label: 选中1张时「更多」必须可点击',
            );

            // 压测「移动到相册」底部弹窗（6本40字超长名候选相册）
            await tester.tap(find.byKey(const Key('album_selection_move_btn')));
            await _pumpFrames(tester, 360);
            expect(find.text('移动到相册'), findsOneWidget);
            expect(
              find.text('新建相册').hitTestable(),
              findsOneWidget,
              reason: '$label: 移动到相册弹窗中「新建相册」必须可点击',
            );
            Navigator.of(tester.element(find.text('移动到相册'))).pop();
            await _pumpFrames(tester, 300);

            // 打开方案二「更多」菜单，验证「设为封面 / 批量整理」可点击并压测「批量整理」弹窗零溢出
            await tester.tap(find.byKey(const Key('album_selection_more_btn')));
            await _pumpFrames(tester, 360);
            await tester.ensureVisible(
              find.byKey(const Key('album_selection_set_cover_tile')),
            );
            await _pumpFrames(tester, 120);
            expect(
              find.byKey(const Key('album_selection_set_cover_tile')).hitTestable(),
              findsOneWidget,
              reason: '$label: 选中1张时更多菜单「设为封面」必须可点击',
            );
            await tester.ensureVisible(
              find.byKey(const Key('album_selection_batch_edit_tile')),
            );
            await _pumpFrames(tester, 120);
            expect(
              find.byKey(const Key('album_selection_batch_edit_tile')).hitTestable(),
              findsOneWidget,
              reason: '$label: 选中1张时更多菜单「批量整理」必须可点击',
            );
            await tester.tap(
              find.byKey(const Key('album_selection_batch_edit_tile')),
            );
            await _pumpFrames(tester, 360);
            expect(find.text('批量整理（1 张）'), findsOneWidget);
            expect(find.text('应用').hitTestable(), findsOneWidget);
            await tester.tap(find.text('取消'));
            await _pumpFrames(tester, 240);

            await tester.tap(find.text('完成'));
            await _pumpFrames(tester, 180);

            // 打开吸顶态「更多」菜单并检查 35 字超长曲名 BGM 行 + 配乐子面板
            final moreBtn = find.byIcon(Icons.more_horiz_rounded);
            expect(moreBtn.hitTestable(), findsOneWidget);
            await tester.tap(moreBtn);
            await _pumpFrames(tester, 360);

            final bgmTile = find.byKey(const Key('album_more_bgm_tile'));
            expect(bgmTile.hitTestable(), findsOneWidget);
            await tester.tap(bgmTile);
            await _pumpFrames(tester, 360);

            expect(find.byKey(const Key('album_bgm_sheet')), findsOneWidget);
            expect(
              find.byKey(const Key('album_bgm_pick_btn')).hitTestable(),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('album_bgm_clear_btn')).hitTestable(),
              findsOneWidget,
            );

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }
      },
    );

    testWidgets('1.4 「动态瞬间」聚合页（子筛选 + 2/3列网格 + 播放动态剧场钮）', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final c in kAdversarialLayoutCases) {
        final label =
            'MotionMoments ${c.size.width.toInt()}x${c.size.height.toInt()} '
            'scale=${c.scale} ${c.theme.name}';
        await _runWithZeroFlutterErrors(tester, label, () async {
          _configureViewport(tester, c.size);
          final stores = await createExtremeStores(atmosphere: c.theme);
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);

          await tester.pumpWidget(
            _wrapViewport(
              size: c.size,
              textScale: c.scale,
              child: MotionMomentsPage(
                libraryStore: stores.lib,
                interactionStore: stores.mem,
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          final playTheaterBtn = find.byKey(
            const Key('motion_moments_play_theater'),
          );
          expect(
            playTheaterBtn.hitTestable(),
            findsOneWidget,
            reason: '$label: 播放动态剧场按钮必须可见可点击',
          );

          for (final key in const <String>[
            'motion_filter_all',
            'motion_filter_live',
            'motion_filter_animated',
          ]) {
            final f = find.byKey(Key(key));
            await tester.ensureVisible(f);
            await _pumpFrames(tester, 120);
            expect(f.hitTestable(), findsOneWidget);
            await tester.tap(f);
            await _pumpFrames(tester, 180);
          }

          expect(
            find.byKey(const Key('motion_grid_2')).hitTestable(),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('motion_grid_2')));
          await _pumpFrames(tester, 180);
          expect(
            find.byKey(const Key('motion_grid_3')).hitTestable(),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('motion_grid_3')));
          await _pumpFrames(tester, 180);

          final selectToggle = find.byKey(const Key('motion_select_toggle'));
          expect(selectToggle.hitTestable(), findsOneWidget);
          await tester.tap(selectToggle);
          await _pumpFrames(tester, 240);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    });

    testWidgets(
      '1.5 全屏看图器（顶栏 LIVE + 喇叭 + 3位页码 120/120 + 更多菜单超长相册名 + 底栏超长短句地点 + 3D翻面写悄悄话）',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in kAdversarialLayoutCases) {
          final label =
              'PhotoViewer ${c.size.width.toInt()}x${c.size.height.toInt()} '
              'scale=${c.scale} ${c.theme.name}';
          await _runWithZeroFlutterErrors(tester, label, () async {
            _configureViewport(tester, c.size);
            final stores = await createExtremeStores(
              atmosphere: c.theme,
              primaryAlbumPhotoCount: 120,
            );
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);

            final album = stores.lib.albums.first;
            // 把最后一张（第 120 张）设为带原声实况照片 + 多条 80 字悄悄话，确保测试 120 / 120 3位页码 + LIVE + 喇叭同屏极限宽度
            final entries = album.photos
                .map((p) => LibraryPhotoEntry(album: album, photo: p))
                .toList(growable: false);
            // index = 117 是 3 的倍数，保证 isLivePhoto && hasMotionAudio；页码为 118 / 120（双 3 位数！）
            const targetIdx = 117;
            expect(entries[targetIdx].photo.isLivePhoto, isTrue);

            await tester.pumpWidget(
              _wrapViewport(
                size: c.size,
                textScale: c.scale,
                child: PhotoViewerPage(
                  entries: entries,
                  initialIndex: targetIdx,
                  interactionStore: stores.mem,
                  libraryStore: stores.lib,
                  thumbnailProviders: const <String, ImageProvider>{},
                  onRequestEditPhoto: (_, _) async {},
                  onRequestMovePhoto: (_, _) async {},
                ),
              ),
            );
            await _pumpFrames(tester, 420);

            expect(find.text('118 / 120'), findsOneWidget);
            expect(
              find.byKey(const Key('viewer_motion_toggle_btn')),
              findsNothing,
              reason: '$label: V8.0-M3 彻底移除独立动态播放按钮',
            );
            expect(
              find.byKey(const Key('viewer_motion_sound_btn')),
              findsNothing,
              reason: '$label: V8.0-M3 彻底移除独立静音/声音按钮',
            );
            final moreBtn = find.byIcon(Icons.more_horiz_rounded);
            expect(
              moreBtn.hitTestable(),
              findsOneWidget,
              reason: '$label: 顶栏更多按钮必须可点击',
            );

            // 打开完整 5 项更多菜单（含 40 字超长相册名「设为「...」封面」+「移动到其他相册」）
            await tester.tap(moreBtn);
            await _pumpFrames(tester, 360);
            expect(find.text('生成明信片分享').hitTestable(), findsOneWidget);
            await tester.ensureVisible(find.text('移动到其他相册'));
            await _pumpFrames(tester, 120);
            expect(find.text('移动到其他相册').hitTestable(), findsOneWidget);
            await tester.ensureVisible(find.text('删除这张照片'));
            await _pumpFrames(tester, 120);
            expect(find.text('删除这张照片').hitTestable(), findsOneWidget);
            // 关闭更多菜单
            Navigator.of(
              tester.element(find.text('生成明信片分享')),
            ).pop();
            await _pumpFrames(tester, 300);

            // 触发 3D 翻面查看背面水晶明信片并写一条 80 字超长悄悄话
            final flipBtn = find.bySemanticsLabel('上滑翻面查看悄悄话');
            expect(flipBtn.hitTestable(), findsOneWidget);
            await tester.tap(flipBtn);
            await _pumpFrames(tester, 650);

            final inputField = find.byType(TextField);
            expect(inputField, findsOneWidget);
            await tester.enterText(inputField, kLongWhisper80);
            await _pumpFrames(tester, 120);
            final submitBtn = find.text('记下');
            expect(submitBtn.hitTestable(), findsOneWidget);
            await tester.tap(submitBtn);
            await _pumpFrames(tester, 300);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }
      },
    );

    testWidgets(
      '1.6 回忆剧场（宽银幕/液态梦境/拍立得三模式 + 顶栏 theater_bgm_btn + 静音钮 + theater_bgm_sheet + 后台回前台 theater_resume_prompt + 结尾页）',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in kAdversarialLayoutCases) {
          final label =
              'MemoryPlayer ${c.size.width.toInt()}x${c.size.height.toInt()} '
              'scale=${c.scale} ${c.theme.name}';
          await _runWithZeroFlutterErrors(tester, label, () async {
            _configureViewport(tester, c.size);
            final stores = await createExtremeStores(
              atmosphere: c.theme,
              primaryAlbumPhotoCount: 3,
            );
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);
            final album = stores.lib.albums.first;

            await tester.pumpWidget(
              _wrapViewport(
                size: c.size,
                textScale: c.scale,
                child: MemoryPlayerPage(
                  album: album,
                  store: stores.mem,
                  libraryStore: stores.lib,
                ),
              ),
            );
            // 跨过 1500ms intro 进入播放态
            await _pumpFrames(tester, 1750);

            // 验证顶栏 BGM 按钮、静音钮、关闭钮全部可点击
            final bgmBtn = find.byKey(const Key('theater_bgm_btn'));
            expect(
              bgmBtn.hitTestable(),
              findsOneWidget,
              reason: '$label: theater_bgm_btn 必须可点击',
            );
            expect(
              find.byTooltip('静音').hitTestable(),
              findsOneWidget,
              reason: '$label: 静音按钮必须可点击',
            );

            // 切换三模式：液态梦境 -> 复古拍立得 -> 暖光胶片
            for (final modeLabel in const <String>[
              '液态梦境',
              '复古拍立得',
              '暖光胶片',
            ]) {
              final modeFinder = find.text(modeLabel);
              await tester.ensureVisible(modeFinder);
              await _pumpFrames(tester, 120);
              expect(
                modeFinder.hitTestable(),
                findsOneWidget,
                reason: '$label: 模式 $modeLabel 必须可点击',
              );
              await tester.tap(modeFinder);
              await _pumpFrames(tester, 240);
            }

            // 点开 theater_bgm_sheet 验证超长 35 字曲名零溢出且按钮可点击
            await tester.tap(bgmBtn);
            await _pumpFrames(tester, 360);
            expect(find.byKey(const Key('theater_bgm_sheet')), findsOneWidget);
            expect(
              find.byKey(const Key('theater_bgm_pick_btn')).hitTestable(),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('theater_bgm_reset_btn')).hitTestable(),
              findsOneWidget,
            );
            Navigator.of(
              tester.element(find.byKey(const Key('theater_bgm_sheet'))),
            ).pop();
            await _pumpFrames(tester, 300);

            // 模拟后台回前台触发 theater_resume_prompt
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            );
            await _pumpFrames(tester, 180);
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
            await _pumpFrames(tester, 240);
            final resumePrompt = find.byKey(const Key('theater_resume_prompt'));
            expect(resumePrompt.hitTestable(), findsOneWidget);
            await tester.tap(resumePrompt);
            await _pumpFrames(tester, 180);

            // 推进至结尾页，验证重播 / 返回画册按钮在窄屏超大字下零溢出
            await _pumpFrames(tester, 12500);
            expect(find.text('重播').hitTestable(), findsOneWidget);
            expect(find.text('返回画册').hitTestable(), findsOneWidget);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }
      },
    );

    testWidgets(
      '1.7 明信片导出弹窗（拍立得 + 杂志胶片卡 × 单条/多条80字超长悄悄话 × 30字地点不越界 × 1.5x下maxScaleFactor:1.1生效）',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final singleWhisper = <WhisperNote>[
          const WhisperNote(
            author: '星辰小满',
            text: kLongWhisper80,
            timeLabel: '18:32',
          ),
        ];
        final multiWhispers = <WhisperNote>[
          const WhisperNote(
            author: '星辰小满',
            text: kLongWhisper80,
            timeLabel: '18:32',
          ),
          const WhisperNote(
            author: '海风阿泽',
            text: kLongWhisper80,
            timeLabel: '18:35',
          ),
          const WhisperNote(
            author: '星辰小满',
            text: kLongWhisper80,
            timeLabel: '18:40',
          ),
        ];

        for (final whispersCase in <({String name, List<WhisperNote> list})>[
          (name: 'single80', list: singleWhisper),
          (name: 'multi80', list: multiWhispers),
        ]) {
          for (final c in kAdversarialLayoutCases) {
            final label =
                'Postcard(${whispersCase.name}) '
                '${c.size.width.toInt()}x${c.size.height.toInt()} '
                'scale=${c.scale} ${c.theme.name}';
            await _runWithZeroFlutterErrors(tester, label, () async {
              _configureViewport(tester, c.size);
              final stores = await createExtremeStores(
                atmosphere: c.theme,
                primaryAlbumPhotoCount: 1,
              );
              addTearDown(stores.lib.dispose);
              addTearDown(stores.mem.dispose);

              final album = stores.lib.albums.first;
              final photo = album.photos.first.copyWith(
                caption: kLongCaption,
                location: kLongLocation30,
                presetWhispers: whispersCase.list,
              );
              final entry = LibraryPhotoEntry(album: album, photo: photo);
              final theme = AdaptivePhotoTheme.fromPhoto(
                photo,
                atmosphere: c.theme,
              );

              await tester.pumpWidget(
                _wrapViewport(
                  size: c.size,
                  textScale: c.scale,
                  child: Builder(
                    builder: (context) => Scaffold(
                      body: Center(
                        child: TextButton(
                          key: const Key('open_postcard'),
                          onPressed: () {
                            unawaited(
                              showPostcardExportSheet(
                                context,
                                entry: entry,
                                libraryStore: stores.lib,
                                interactionStore: stores.mem,
                                theme: theme,
                              ),
                            );
                          },
                          child: const Text('打开明信片'),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await _pumpFrames(tester, 120);
              await tester.tap(find.byKey(const Key('open_postcard')));
              await _pumpFrames(tester, 420);

              // 打开悄悄话开关
              final whisperChip = find.text('悄悄话');
              expect(whisperChip.hitTestable(), findsOneWidget);
              await tester.tap(whisperChip);
              await _pumpFrames(tester, 300);

              // 验证 1.5x 系统大字体下画布内部确实钳制在 maxScaleFactor: 1.1
              final polaroidFinder = find.byKey(
                const ValueKey<String>('polaroid_card'),
              );
              expect(polaroidFinder, findsOneWidget);
              if (c.scale >= 1.5) {
                final cardCtx = tester.element(polaroidFinder);
                final effectiveScaled10 = MediaQuery.textScalerOf(
                  cardCtx,
                ).scale(10.0);
                expect(
                  effectiveScaled10,
                  closeTo(11.0, 0.05),
                  reason: '$label: 画布内必须受 MediaQuery.withClampedTextScaling(maxScaleFactor: 1.1) 钳制',
                );
              }

              // 严格几何越界检查：拍立得照片右下角地点角标绝不能冲出照片框左/右边界！
              final cardRect = tester.getRect(polaroidFinder);
              final locBadgeText = find.descendant(
                of: polaroidFinder,
                matching: find.textContaining(kLongLocation30.substring(0, 6)),
              );
              expect(locBadgeText, findsOneWidget);
              final badgeRect = tester.getRect(locBadgeText);
              expect(
                badgeRect.left,
                greaterThanOrEqualTo(cardRect.left + 8.0),
                reason:
                    '$label: 拍立得超长地点角标向左冲出明信片边界! '
                    'badgeRect=$badgeRect cardRect=$cardRect',
              );
              expect(
                badgeRect.right,
                lessThanOrEqualTo(cardRect.right - 8.0),
                reason:
                    '$label: 拍立得超长地点角标向右冲出明信片边界! '
                    'badgeRect=$badgeRect cardRect=$cardRect',
              );

              // 切换到杂志胶片卡版式
              final filmTab = find.text('杂志胶片卡');
              expect(filmTab.hitTestable(), findsOneWidget);
              await tester.tap(filmTab);
              await _pumpFrames(tester, 360);
              expect(
                find.byKey(const ValueKey<String>('film_card')),
                findsOneWidget,
              );

              // 底部保存与分享按钮均可点击
              expect(find.text('保存到相册').hitTestable(), findsOneWidget);
              expect(find.text('分享给 TA').hitTestable(), findsOneWidget);

              await tester.pumpWidget(const SizedBox.shrink());
              await tester.pump();
            });
          }
        }
      },
    );

    testWidgets(
      '1.8 新建/编辑相册弹窗（深色进场选浅色图、浅色进场选深色图双向极性锁定 + 按钮对比度 + 35字超长曲名BGM行）',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // A. 双向极性锁定实测
        for (final polarityCase
            in <
              ({
                String name,
                AdaptivePhotoTheme initialTheme,
                String importedPhotoPath,
                bool expectedIsLight,
              })
            >[
              (
                name: '深色进场选纯白浅色图绝不翻白',
                initialTheme: AdaptivePhotoTheme.fallbackDark,
                importedPhotoPath: freshLightImportPath,
                expectedIsLight: false,
              ),
              (
                name: '浅色进场选纯黑深色图绝不翻黑',
                initialTheme: AdaptivePhotoTheme.fallbackLight,
                importedPhotoPath: freshDarkImportPath,
                expectedIsLight: true,
              ),
            ]) {
          await _runWithZeroFlutterErrors(tester, polarityCase.name, () async {
            _configureViewport(tester, const Size(360, 780));
            final stores = await createExtremeStores(
              atmosphere: polarityCase.expectedIsLight
                  ? ThemeAtmosphere.morningLight
                  : ThemeAtmosphere.velvetDark,
            );
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);

            messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
              if (call.method == 'listPendingImports') return const <Object>[];
              if (call.method == 'pickPhotosDetailed') {
                return <String, dynamic>{
                  'operationId': 'op-polarity-${polarityCase.expectedIsLight}',
                  'status': 'success',
                  'items': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'index': 0,
                      'record': <String, dynamic>{
                        'path': polarityCase.importedPhotoPath,
                        'width': 64,
                        'height': 80,
                        'aspectHint': 'portrait',
                        'dateLabel': '2026.05.20',
                        'timeLabel': '18:00',
                        'createdAtMs': 1765000000000,
                      },
                    },
                  ],
                };
              }
              return true;
            });

            await tester.pumpWidget(
              _wrapViewport(
                size: const Size(360, 780),
                textScale: 1.35,
                child: Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        key: const Key('open_create_sheet'),
                        onPressed: () {
                          unawaited(
                            showCreateOrEditAlbumSheet(
                              context,
                              libraryStore: stores.lib,
                              theme: polarityCase.initialTheme,
                            ),
                          );
                        },
                        child: const Text('打开建册'),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await _pumpFrames(tester, 120);
            await tester.tap(find.byKey(const Key('open_create_sheet')));
            await _pumpFrames(tester, 360);

            // 先用生产取色器真实解码像素，证明导入图本身确实与初始主题相反极性
            final extractedPalette = await tester.runAsync(
              () => PhotoPaletteExtractor.extractFromPath(
                polarityCase.importedPhotoPath,
              ),
            );
            expect(extractedPalette, isNotNull);
            expect(extractedPalette!.isFallback, isFalse);
            expect(
              extractedPalette.isLight,
              !polarityCase.expectedIsLight,
              reason: '${polarityCase.name}: 测试夹具图必须与弹窗初始极性相反',
            );

            // 点击挑照片按钮并选入反极性图片
            await tester.tap(find.text('从手机挑照片并自动取色'));
            await _pumpFrames(tester, 360);
            await tester.tap(find.text('从手机相册选择（支持多选）'));
            await _pumpFrames(tester, 450);

            expect(find.text('已挑 1 张（可继续追加）'), findsOneWidget);

            // 检查弹窗主容器极性绝不翻转
            final sheetGlass = tester.widget<LiquidGlassContainer>(
              find.byType(LiquidGlassContainer).first,
            );
            expect(sheetGlass.theme, isNotNull);
            expect(
              sheetGlass.theme!.isLight,
              polarityCase.expectedIsLight,
              reason: '${polarityCase.name}: _liveTheme 极性发生翻车!',
            );

            // 验证主按钮对比度 >= 4.5 (WCAG AA)
            final liveTheme = sheetGlass.theme!;
            expect(
              _contrastRatio(
                liveTheme.controlActiveBg,
                liveTheme.controlActiveFg,
              ),
              greaterThanOrEqualTo(4.5),
              reason: '${polarityCase.name}: 主按钮文字对比度不足 4.5',
            );

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }

        // B. 编辑态超长曲名 + 极端屏幕字体全矩阵零溢出
        for (final c in kAdversarialLayoutCases) {
          final label =
              'EditAlbumSheet ${c.size.width.toInt()}x${c.size.height.toInt()} '
              'scale=${c.scale} ${c.theme.name}';
          await _runWithZeroFlutterErrors(tester, label, () async {
            _configureViewport(tester, c.size);
            final stores = await createExtremeStores(atmosphere: c.theme);
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);
            final album = stores.lib.albums.first;
            final theme = AdaptivePhotoTheme.fromAlbum(
              album,
              atmosphere: c.theme,
            );

            await tester.pumpWidget(
              _wrapViewport(
                size: c.size,
                textScale: c.scale,
                child: Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        key: const Key('open_edit_sheet'),
                        onPressed: () {
                          unawaited(
                            showCreateOrEditAlbumSheet(
                              context,
                              libraryStore: stores.lib,
                              theme: theme,
                              existingAlbum: album,
                            ),
                          );
                        },
                        child: const Text('编辑相册'),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await _pumpFrames(tester, 120);
            await tester.tap(find.byKey(const Key('open_edit_sheet')));
            await _pumpFrames(tester, 420);

            final bgmTile = find.byKey(const Key('create_album_bgm_tile'));
            await tester.ensureVisible(bgmTile);
            await _pumpFrames(tester, 180);
            expect(bgmTile, findsOneWidget);
            expect(find.text(kLongBgmTitle35), findsOneWidget);
            expect(
              find.byKey(const Key('create_album_pick_bgm_btn')).hitTestable(),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('create_album_clear_bgm_btn')).hitTestable(),
              findsOneWidget,
            );
            expect(find.text('保存修改').hitTestable(), findsOneWidget);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }
      },
    );

    testWidgets(
      '1.9 画廊设置与离线换机面板（省空间开关 + 导出进度 + 含音频/动态恢复预览弹窗 + 隐藏诊断版本号）',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in kAdversarialLayoutCases) {
          final label =
              'GallerySettings ${c.size.width.toInt()}x${c.size.height.toInt()} '
              'scale=${c.scale} ${c.theme.name}';
          await _runWithZeroFlutterErrors(tester, label, () async {
            _configureViewport(tester, c.size);
            final stores = await createExtremeStores(atmosphere: c.theme);
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);

            final exportCompleter = Completer<Map<String, dynamic>>();
            MockStreamHandlerEventSink? progressSink;
            messenger.setMockStreamHandler(
              _backupProgressChannel,
              MockStreamHandler.inline(
                onListen: (_, sink) {
                  progressSink = sink;
                },
                onCancel: (_) {
                  progressSink = null;
                },
              ),
            );
            messenger.setMockMethodCallHandler(_backupChannel, (call) async {
              if (call.method == 'exportBackup') {
                return exportCompleter.future;
              }
              if (call.method == 'inspectBackup') {
                return <String, dynamic>{
                  'status': 'ready',
                  'sessionId': 'sess-adv-audio',
                  'albumCount': 5,
                  'photoCount': 120,
                  'motionPhotoCount': 24,
                  'whisperCount': 48,
                  'customAudioCount': 3,
                  'customAudioBytes': 12 * 1024 * 1024,
                  'exportedAtMs': 1765000000000,
                  'estimatedBytes': 256 * 1024 * 1024,
                };
              }
              if (call.method == 'cancelRestore') return true;
              return null;
            });

            final theme = c.theme == ThemeAtmosphere.morningLight
                ? AdaptivePhotoTheme.fallbackLight
                : AdaptivePhotoTheme.fallbackDark;

            await tester.pumpWidget(
              _wrapViewport(
                size: c.size,
                textScale: c.scale,
                child: Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        key: const Key('open_settings_adv'),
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
            await tester.tap(find.byKey(const Key('open_settings_adv')));
            await _pumpFrames(tester, 400);

            // 省空间开关
            final sw = find.byKey(const Key('settings_space_saver_switch'));
            expect(sw.hitTestable(), findsOneWidget);
            await tester.tap(sw);
            await _pumpFrames(tester, 180);

            // 触发导出并推一条进度条验证导出进度横幅零溢出
            final exportBtn = find.byKey(
              const Key('settings_export_backup_btn'),
            );
            await tester.ensureVisible(exportBtn);
            await tester.tap(exportBtn);
            await _pumpFrames(tester, 240);
            await tester.tap(
              find.byKey(const Key('backup_export_passphrase_confirm_btn')),
            );
            await _pumpFrames(tester, 180);
            progressSink?.success(<String, dynamic>{
              'phase': 'export',
              'processed': 64,
              'total': 120,
            });
            await _pumpFrames(tester, 180);
            expect(
              find.byKey(const Key('backup_progress_banner')),
              findsOneWidget,
            );
            exportCompleter.complete(<String, dynamic>{
              'status': 'success',
              'albumCount': 5,
              'photoCount': 120,
              'motionPhotoCount': 24,
              'whisperCount': 48,
              'customAudioCount': 3,
            });
            await _pumpFrames(tester, 300);

            // 触发恢复预览弹窗验证音频/动态预览文案与按钮可点击
            final restoreBtn = find.byKey(
              const Key('settings_restore_backup_btn'),
            );
            await tester.ensureVisible(restoreBtn);
            await tester.tap(restoreBtn);
            await _pumpFrames(tester, 360);
            final previewDialog = find.byKey(
              const Key('backup_restore_preview_dialog'),
            );
            expect(previewDialog, findsOneWidget);
            expect(
              find.descendant(
                of: previewDialog,
                matching: find.textContaining('3 首专属配乐'),
              ),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: previewDialog,
                matching: find.textContaining('24 张动态照片'),
              ),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('backup_restore_confirm_btn')).hitTestable(),
              findsOneWidget,
            );
            await tester.tap(find.text('取消'));
            await _pumpFrames(tester, 240);

            // 隐藏诊断版本号入口可见可点
            final footer = find.byKey(const Key('settings_version_footer'));
            await tester.ensureVisible(footer);
            await _pumpFrames(tester, 120);
            expect(footer.hitTestable(), findsOneWidget);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }
      },
    );
  });

  // =========================================================================
  // 2. 流畅性与反卡顿量化测试
  // =========================================================================
  group('2. 流畅性与反卡顿量化测试', () {
    testWidgets(
      '2.1 MemoryPlayerPage 连续推进 60 帧常规播放 tick：外层剧场零整页重建且全页无任何 ImageFilter.blur',
      (tester) async {
        await _runWithZeroFlutterErrors(tester, 'MemoryPlayer60fps', () async {
          _configureViewport(tester, const Size(390, 844));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final stores = await createExtremeStores(
            atmosphere: ThemeAtmosphere.velvetDark,
            primaryAlbumPhotoCount: 4,
          );
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);

          final album = stores.lib.albums.first;
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              textScale: 1.0,
              child: MemoryPlayerPage(
                album: album,
                store: stores.mem,
                libraryStore: stores.lib,
              ),
            ),
          );

          // 推进跨过 1500ms 片头与 520ms 初始 reveal 动画进入稳定常规播放阶段
          await _pumpFrames(tester, 2200);

          // 检查全页无任何 ImageFilter.blur（覆盖 ImageFiltered 与 BackdropFilter）
          final blurViolations = <String>[];
          for (final w in tester.allWidgets) {
            if (w is BackdropFilter) {
              blurViolations.add('BackdropFilter(${w.filter})');
            } else if (w is ImageFiltered) {
              final desc = w.imageFilter.toString();
              if (desc.contains('blur')) {
                blurViolations.add('ImageFiltered($desc)');
              }
            }
          }
          expect(
            blurViolations,
            isEmpty,
            reason:
                'MemoryPlayerPage 常规播放态全页严禁存在任何 ImageFilter.blur / BackdropFilter，'
                '实际命中: $blurViolations',
          );

          // 挂接 rebuild 探针，连续推进 60 帧（16ms × 60 = 960ms，处于同一张照片的常规播放期内）
          var outerShellRebuilds = 0;
          final prevRebuildHook = debugOnRebuildDirtyWidget;
          debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
            if (e.widget is MemoryPlayerPage) {
              outerShellRebuilds++;
            }
          };
          try {
            for (var frame = 0; frame < 60; frame++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
          } finally {
            debugOnRebuildDirtyWidget = prevRebuildHook;
          }

          expect(
            outerShellRebuilds,
            0,
            reason: 'MemoryPlayerPage 连续 60 帧常规播放 tick 外层剧场外壳触发了 $outerShellRebuilds 次整页重建！',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      },
    );

    testWidgets(
      '2.2 PhotoViewerPage 连续下拉拖拽 20 帧零整页重建，且多指突然介入 + 反复打断回弹均精确归位无卡死',
      (tester) async {
        await _runWithZeroFlutterErrors(tester, 'PhotoViewerPullPerf', () async {
          _configureViewport(tester, const Size(390, 844));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final stores = await createExtremeStores(
            atmosphere: ThemeAtmosphere.velvetDark,
            primaryAlbumPhotoCount: 3,
          );
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);
          final album = stores.lib.albums.first;
          final entries = album.photos
              .map((p) => LibraryPhotoEntry(album: album, photo: p))
              .toList(growable: false);

          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              textScale: 1.0,
              child: PhotoViewerPage(
                entries: entries,
                initialIndex: 2, // 静态图，排除实况自动播放干扰
                interactionStore: stores.mem,
                libraryStore: stores.lib,
                thumbnailProviders: const <String, ImageProvider>{},
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          // 开始单指向下拉动超过 10px 阈值进入下拉模式
          final finger1 = await tester.startGesture(const Offset(195, 300));
          await finger1.moveBy(const Offset(0, 16));
          await tester.pump(const Duration(milliseconds: 16));

          // 挂接 rebuild 探针，连续下拉拖拽 20 帧（每帧 2.5px，总位移 66px < 84px 退出阈值）
          var viewerPageRebuilds = 0;
          final prevRebuildHook = debugOnRebuildDirtyWidget;
          debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
            if (e.widget is PhotoViewerPage) {
              viewerPageRebuilds++;
            }
          };
          try {
            for (var i = 0; i < 20; i++) {
              await finger1.moveBy(const Offset(0.5, 2.5));
              await tester.pump(const Duration(milliseconds: 16));
            }
          } finally {
            debugOnRebuildDirtyWidget = prevRebuildHook;
          }

          expect(
            viewerPageRebuilds,
            0,
            reason: 'PhotoViewerPage 下拉拖拽 20 帧内触发了 $viewerPageRebuilds 次整页重建！',
          );

          // 多指突然介入（第二根手指落下 + 移动，迫使下拉中断并触发弹簧回弹）
          final finger2 = await tester.startGesture(const Offset(240, 340));
          await tester.pump(const Duration(milliseconds: 16));
          await finger2.moveBy(const Offset(10, 10));
          await tester.pump(const Duration(milliseconds: 16));
          await finger1.up();
          await finger2.up();
          await tester.pump(const Duration(milliseconds: 48));

          // 反复打断回弹 3 次
          for (var round = 0; round < 3; round++) {
            final g = await tester.startGesture(const Offset(195, 300));
            await g.moveBy(const Offset(0, 22));
            await tester.pump(const Duration(milliseconds: 16));
            await g.moveBy(const Offset(0, 30));
            await tester.pump(const Duration(milliseconds: 16));
            await g.up();
            await tester.pump(const Duration(milliseconds: 48));
          }

          // 等弹簧完全回弹归位
          await _pumpFrames(tester, 900);

          // 校验页内仍未异常退出且顶栏/底栏恢复可见可点击（无卡死在 pulling 状态）
          expect(find.byType(PhotoViewerPage), findsOneWidget);
          expect(
            find.byIcon(Icons.more_horiz_rounded).hitTestable(),
            findsOneWidget,
            reason: '多指打断与反复回弹后顶栏未恢复可点击，疑似卡死在下拉状态',
          );

          // 检查 Transform 偏移与缩放均精确归位 (0, 0) 与 1.0
          final transforms = tester
              .widgetList<Transform>(
                find.descendant(
                  of: find.byType(PhotoViewerPage),
                  matching: find.byType(Transform),
                ),
              )
              .toList();
          for (final t in transforms) {
            final tx = t.transform.getTranslation();
            expect(tx.x.abs(), lessThan(0.5));
            expect(tx.y.abs(), lessThan(0.5));
          }

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      },
    );

    testWidgets(
      '2.3 CardSwapStack 狂抽 20 次混合实况/动图/静态照片：无乱序、无异常、全部走静帧解码',
      (tester) async {
        await _runWithZeroFlutterErrors(tester, 'CardSwap20Swaps', () async {
          _configureViewport(tester, const Size(390, 844));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final mixedPhotos = <PhotoItem>[
            _makeExtremePhoto(
              id: 'cs_live',
              assetPath: darkPhotoPath,
              dateLabel: '2026.05.20',
              mediaType: PhotoMediaType.motionPhoto,
              motionVideoPath: liveVideoPath,
              motionDurationMs: 1600,
            ),
            _makeExtremePhoto(
              id: 'cs_gif',
              assetPath: gifPhotoPath,
              dateLabel: '2026.05.20',
              mediaType: PhotoMediaType.animatedGif,
            ),
            _makeExtremePhoto(
              id: 'cs_still_a',
              assetPath: lightPhotoPath,
              dateLabel: '2026.05.20',
              mediaType: PhotoMediaType.still,
            ),
            _makeExtremePhoto(
              id: 'cs_still_b',
              assetPath: darkPhotoPath,
              dateLabel: '2026.05.20',
              mediaType: PhotoMediaType.still,
            ),
          ];

          final frontHistory = <int>[0];
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              textScale: 1.0,
              child: Scaffold(
                body: Center(
                  child: CardSwapStack(
                    photos: mixedPhotos,
                    theme: AdaptivePhotoTheme.fallbackDark,
                    screenWidth: 390,
                    devicePixelRatio: 2.0,
                    onFrontPhotoChanged: frontHistory.add,
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 180);

          // 验证动图走 FirstFrameImageProvider 锁静帧，静态/实况封面走 ResizeImage 静帧
          final images = tester.widgetList<Image>(find.byType(Image)).toList();
          expect(images, hasLength(4));
          final gifImages = images.where(
            (img) =>
                img.image is FirstFrameImageProvider &&
                (img.image as FirstFrameImageProvider).assetPath == gifPhotoPath,
          );
          expect(
            gifImages,
            hasLength(1),
            reason: 'CardSwapStack 中的动图必须使用 FirstFrameImageProvider 锁静帧解码',
          );
          for (final img in images) {
            expect(
              img.image is FirstFrameImageProvider || img.image is ResizeImage,
              isTrue,
              reason: 'CardSwapStack 所有图片必须走静帧解码管线，禁止原图多帧解码',
            );
          }

          // 狂抽 20 次（先推进 1 帧启动 Ticker，再推进 180ms 跨越 0.35*380ms 节流窗，验证连抽 20 次全部命中且严密循环无乱序）
          final stackFinder = find.byType(CardSwapStack);
          for (var i = 0; i < 20; i++) {
            await tester.tap(stackFinder);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 180));
          }
          await _pumpFrames(tester, 600);

          expect(frontHistory.length, 21, reason: '狂抽 20 次应精准触发 20 次翻牌回调');
          for (var i = 0; i < frontHistory.length; i++) {
            expect(
              frontHistory[i],
              i % 4,
              reason: '第 $i 次抽牌后顶部索引乱序: 实际=${frontHistory[i]}, 预期=${i % 4}',
            );
          }

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      },
    );
  });

  // =========================================================================
  // 3. 前后端破坏性并发与边界对抗
  // =========================================================================
  group('3. 前后端破坏性并发与边界对抗', () {
    testWidgets(
      '3.1 CreateAlbumSheet 连续选曲 A -> 换曲 B -> 取消弹窗，A 和 B 均被回收且原相册旧 BGM 完好无损',
      (tester) async {
        await _runWithZeroFlutterErrors(tester, 'CreateAlbumBgmDraftGC', () async {
          _configureViewport(tester, const Size(390, 844));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          const existingBgmPath = '/app/files/user_audio/existing_old.mp3';
          const draftAudioA = '/app/files/user_audio/draft_A.mp3';
          const draftAudioB = '/app/files/user_audio/draft_B.mp3';
          const orphanAudioC = '/app/files/user_audio/orphan_C.mp3';

          final storage = <String, String>{};
          messenger.setMockMethodCallHandler(_storageChannel, (call) async {
            final file = _resolveStorageFile(call.arguments);
            if (call.method == 'read') return storage[file];
            if (call.method == 'write') {
              final args = call.arguments as Map<Object?, Object?>;
              storage[file] = args['content'] as String;
              return true;
            }
            return null;
          });

          final deletedPaths = <String>[];
          var pickStep = 0;
          Completer<Map<String, dynamic>>? pendingPickC;
          messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
            if (call.method == 'deletePhotoFile') {
              final args = call.arguments as Map<Object?, Object?>;
              deletedPaths.add(args['path'] as String);
              return true;
            }
            if (call.method == 'pickAudio') {
              pickStep++;
              if (pickStep == 1) {
                return <String, dynamic>{
                  'status': 'success',
                  'path': draftAudioA,
                  'title': '草稿曲目A',
                  'durationMs': 120000,
                };
              }
              if (pickStep == 2) {
                return <String, dynamic>{
                  'status': 'success',
                  'path': draftAudioB,
                  'title': '草稿曲目B',
                  'durationMs': 140000,
                };
              }
              pendingPickC = Completer<Map<String, dynamic>>();
              return pendingPickC!.future;
            }
            return null;
          });

          final lib = AlbumLibraryStore();
          await lib.load();
          addTearDown(lib.dispose);
          final album = lib.createAlbum(
            title: '带旧配乐相册',
            bgmPath: existingBgmPath,
            bgmTitle: '原装旧配乐',
          );
          await lib.flushChanges();

          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              textScale: 1.0,
              child: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: TextButton(
                      key: const Key('open_edit_bgm'),
                      onPressed: () {
                        unawaited(
                          showCreateOrEditAlbumSheet(
                            context,
                            libraryStore: lib,
                            theme: AdaptivePhotoTheme.fallbackDark,
                            existingAlbum: lib.albumById(album.albumId),
                          ),
                        );
                      },
                      child: const Text('编辑'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 120);
          await tester.tap(find.byKey(const Key('open_edit_bgm')));
          await _pumpFrames(tester, 360);

          final pickBtn = find.byKey(const Key('create_album_pick_bgm_btn'));
          await tester.ensureVisible(pickBtn);

          // 选曲 A
          await tester.tap(pickBtn);
          await _pumpFrames(tester, 180);
          expect(find.text('草稿曲目A'), findsOneWidget);
          expect(deletedPaths, isEmpty);

          // 换曲 B -> 应立即回收 A
          await tester.tap(pickBtn);
          await _pumpFrames(tester, 180);
          expect(find.text('草稿曲目B'), findsOneWidget);
          expect(deletedPaths, contains(draftAudioA));
          expect(deletedPaths, isNot(contains(existingBgmPath)));

          // 点击关闭取消弹窗 -> 应立即回收 B，原相册旧 BGM 完好无损
          await tester.tap(find.byIcon(Icons.close_rounded));
          await _pumpFrames(tester, 360);

          expect(deletedPaths, containsAll(<String>[draftAudioA, draftAudioB]));
          expect(deletedPaths, isNot(contains(existingBgmPath)));
          expect(lib.albumById(album.albumId)?.bgmPath, existingBgmPath);

          // 额外破坏测试：选曲 C 途中弹窗被 unmount，异步返回后孤儿 C 也必须立刻回收
          await tester.tap(find.byKey(const Key('open_edit_bgm')));
          await _pumpFrames(tester, 360);
          await tester.ensureVisible(pickBtn);
          await tester.tap(pickBtn);
          await _pumpFrames(tester, 120);
          expect(pendingPickC, isNotNull);

          // 在 pickAudio 返回前直接关闭弹窗
          await tester.tap(find.byIcon(Icons.close_rounded));
          await _pumpFrames(tester, 360);
          pendingPickC!.complete(<String, dynamic>{
            'status': 'success',
            'path': orphanAudioC,
            'title': '孤儿曲目C',
            'durationMs': 90000,
          });
          await _pumpFrames(tester, 180);

          expect(deletedPaths, contains(orphanAudioC));
          expect(deletedPaths, isNot(contains(existingBgmPath)));

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      },
    );

    test(
      '3.2 两本相册共享同一本地 bgmPath：删第一本不误删；写盘失败时不清理；删第二本并成功落盘后彻底清理',
      () async {
        const sharedBgmPath = '/app/files/user_audio/shared_love.mp3';
        final storage = <String, String>{};
        var failWrites = false;
        final deletedPaths = <String>[];

        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final file = _resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[file];
          if (call.method == 'write') {
            if (failWrites) return false;
            final args = call.arguments as Map<Object?, Object?>;
            storage[file] = args['content'] as String;
            return true;
          }
          return null;
        });
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'deletePhotoFile') {
            final args = call.arguments as Map<Object?, Object?>;
            deletedPaths.add(args['path'] as String);
            return true;
          }
          return null;
        });

        final lib = AlbumLibraryStore();
        await lib.load();
        final album1 = lib.createAlbum(
          title: '共享相册1',
          bgmPath: sharedBgmPath,
          bgmTitle: '共同的歌',
        );
        final album2 = lib.createAlbum(
          title: '共享相册2',
          bgmPath: sharedBgmPath,
          bgmTitle: '共同的歌',
        );
        await lib.flush();

        // 1. 删除相册 1 并 flush：共享音频绝对不被误删
        await lib.deleteAlbum(album1.albumId);
        await lib.flush();
        expect(lib.containsMediaPath(sharedBgmPath), isTrue);
        expect(
          deletedPaths,
          isEmpty,
          reason: '另一本相册仍在引用该共享 BGM，绝不可误删',
        );

        // 2. 写盘失败时删除相册 2：绝对不能删除本地音频文件
        failWrites = true;
        await expectLater(
          () => lib.deleteAlbum(album2.albumId),
          throwsA(isA<AlbumDeletionException>()),
        );
        expect(
          deletedPaths,
          isEmpty,
          reason: '写盘失败未提交前绝不能删除本地 BGM 文件',
        );

        // 3. 恢复写盘并 retryPendingDeletion / flush 后才彻底清理共享音频
        failWrites = false;
        await lib.retryPendingDeletion();
        await lib.flush();
        expect(deletedPaths, equals(<String>[sharedBgmPath]));

        lib.dispose();
      },
    );

    testWidgets(
      '3.3 PhotoViewerPage 异步 prepare 途中并发切页 / 缩放 2.0x / 3D 翻面 / dispose：零异常、零悬空纹理',
      (tester) async {
        Future<void> runRaceScenario(
          String name,
          Future<void> Function(
            WidgetTester tester,
            AlbumLibraryStore lib,
            MemoryInteractionStore mem,
          )
          triggerRace,
        ) async {
          await _runWithZeroFlutterErrors(tester, 'ViewerRace:$name', () async {
            _configureViewport(tester, const Size(390, 844));
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            final stores = await createExtremeStores(
              atmosphere: ThemeAtmosphere.velvetDark,
              primaryAlbumPhotoCount: 4,
            );
            addTearDown(stores.lib.dispose);
            addTearDown(stores.mem.dispose);

            final prepareCompleter = Completer<Map<String, dynamic>>();
            final disposedTextureIds = <int?>[];
            var prepareCount = 0;
            const racedTexId = 9001;

            messenger.setMockMethodCallHandler(_motionPlayerChannel, (
              call,
            ) async {
              if (call.method == 'prepare') {
                prepareCount++;
                if (prepareCount == 1) {
                  return prepareCompleter.future;
                }
                return <String, dynamic>{
                  'textureId': racedTexId + prepareCount,
                  'width': 720,
                  'height': 960,
                  'durationMs': 1600,
                };
              }
              if (call.method == 'dispose') {
                final args = call.arguments as Map<Object?, Object?>?;
                disposedTextureIds.add(args?['textureId'] as int?);
                return true;
              }
              return true;
            });

            final album = stores.lib.albums.first;
            final entries = album.photos
                .map((p) => LibraryPhotoEntry(album: album, photo: p))
                .toList(growable: false);
            expect(entries[0].photo.isLivePhoto, isTrue);

            // 清理前序测试残留的 pending ImageStreamCompleter，再预热首图到 ImageCache
            PaintingBinding.instance.imageCache.clear();
            PaintingBinding.instance.imageCache.clearLiveImages();
            await tester.pumpWidget(
              _wrapViewport(
                size: const Size(390, 844),
                textScale: 1.0,
                child: const SizedBox.shrink(),
              ),
            );
            await tester.runAsync(() async {
              final ctx = tester.element(find.byType(SizedBox));
              final media = MediaQuery.of(ctx);
              final provider = PhotoImageProviders.fullScreen(
                entries[0].photo.assetPath,
                logicalScreenWidth: media.size.width,
                devicePixelRatio: media.devicePixelRatio,
              );
              await precacheImage(provider, ctx);
            });

            await tester.pumpWidget(
              _wrapViewport(
                size: const Size(390, 844),
                textScale: 1.0,
                child: PhotoViewerPage(
                  entries: entries,
                  initialIndex: 0,
                  interactionStore: stores.mem,
                  libraryStore: stores.lib,
                  thumbnailProviders: const <String, ImageProvider>{},
                ),
              ),
            );
            // 推进让首帧后自动调用 prepare 挂起在 prepareCompleter
            await _pumpFrames(tester, 200);
            expect(prepareCount, 1);

            // 在 prepare 尚未完成时触发竞态操作
            await triggerRace(tester, stores.lib, stores.mem);

            // 此时放行滞后的 prepare 结果
            prepareCompleter.complete(<String, dynamic>{
              'textureId': racedTexId,
              'width': 720,
              'height': 960,
              'durationMs': 1600,
            });
            await _pumpFrames(tester, 360);

            expect(
              disposedTextureIds,
              contains(racedTexId),
              reason: '[$name] 竞态中被作废的 textureId=$racedTexId 必须立刻被 dispose，禁止悬空纹理！',
            );
            expect(find.byType(Texture), findsNothing);

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });
        }

        // 竞态 1：prepare 途中水平切页
        await runRaceScenario('切页', (tester, _, _) async {
          await tester.drag(find.byType(PhotoViewerPage), const Offset(-320, 0));
          await _pumpFrames(tester, 360);
        });

        // 竞态 2：prepare 途中缩放至 2.0x（使用 ExtendedImageGestureState 验证真实 2.0x 放大状态）
        await runRaceScenario('缩放2.0x', (tester, _, _) async {
          final extImg = tester.widget<ExtendedImage>(
            find.byType(ExtendedImage).first,
          );
          final gestureState =
              (extImg.extendedImageGestureKey!
                      as GlobalKey<ExtendedImageGestureState>)
                  .currentState!;
          gestureState.handleDoubleTap(
            scale: 2.0,
            doubleTapPosition: const Offset(195, 422),
          );
          await _pumpFrames(tester, 180);
          expect(gestureState.gestureDetails?.totalScale, greaterThan(1.5));
        });

        // 竞态 3：prepare 途中触发 3D 翻面
        await runRaceScenario('3D翻面', (tester, _, _) async {
          final flipBtn = find.bySemanticsLabel('上滑翻面查看悄悄话');
          expect(flipBtn.hitTestable(), findsOneWidget);
          await tester.tap(flipBtn);
          await _pumpFrames(tester, 360);
        });

        // 竞态 4：prepare 途中直接 dispose 页面
        await runRaceScenario('dispose', (tester, _, _) async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      },
    );

    test(
      '3.4 脱敏诊断日志恶意注入（路径/中文/敏感目录名/超100条）：上限<=80且摘要零泄露',
      () async {
        final diag = DiagnosticLogService.instance;
        diag.clear();

        // 注入 120 条含各种恶意内容与敏感词的事件
        for (var i = 0; i < 120; i++) {
          diag.record(
            module: i % 4 == 0
                ? '/data/user/0/com.withyou/files/user_photos/pic_$i.jpg'
                : (i % 4 == 1
                      ? r'C:\Users\momo\user_audio\secret.mp3'
                      : (i % 4 == 2 ? 'user_photos' : kLongAlbumTitle40)),
            action: i % 3 == 0
                ? 'user_audio_import'
                : (i % 3 == 1 ? kLongBgmTitle35 : 'pick_audio'),
            code: i % 3 == 0
                ? kLongWhisper80
                : (i % 3 == 1
                      ? 'user_photos_leak_err'
                      : 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa敏感中文泄露'),
            timestampMs: 1765000000000 + i * 1000,
          );
        }

        // 额外压测大小写/连字符/点号变体绕过尝试
        for (final variant in const <String>[
          'user-photos',
          'USER_PHOTOS',
          'user.audio',
          'library-state',
          'memories.state',
          'User_Photos_Leak',
        ]) {
          expect(
            DiagnosticLogService.sanitizeToken(variant, fallback: 'blocked'),
            'blocked',
            reason: '脱敏变体 $variant 必须被严格拦截回退',
          );
          diag.record(
            module: variant,
            action: variant,
            code: variant,
            timestampMs: 1765000900000,
          );
        }

        expect(
          diag.events.length,
          lessThanOrEqualTo(DiagnosticLogService.maxEvents),
        );
        expect(diag.events.length, 80);

        final summary = await diag.buildSanitizedSummary(
          fetchNative: () async => <Map<String, Object?>>[
            <String, Object?>{
              'timestampMs': 1765000999000,
              'module': 'user_audio',
              'action': '/storage/emulated/0/DCIM/user_photos/a.jpg',
              'code': kLongWhisper80,
              'count': 2,
            },
            <String, Object?>{
              'timestampMs': 1765000999500,
              'module': 'user-photos',
              'action': r'D:\secret\user_audio\song.flac',
              'code': 'user.audio.decode',
              'count': 1,
            },
          ],
        );

        expect(summary, contains('Events: 80'));
        expect(summary, isNot(contains('/')), reason: '摘要绝对禁止包含斜杠 /');
        expect(summary, isNot(contains(r'\')), reason: '摘要绝对禁止包含反斜杠 \\');
        for (final forbidden in const <String>[
          'user_photos',
          'user-photos',
          'user_audio',
          'user-audio',
          'library_state',
          'memories_state',
        ]) {
          expect(
            summary.toLowerCase(),
            isNot(contains(forbidden)),
            reason: '摘要绝对禁止泄露私有存储标识 $forbidden',
          );
        }
        expect(
          RegExp(r'[\u4e00-\u9fff]').hasMatch(summary),
          isFalse,
          reason: '摘要绝对禁止包含任何中文敏感词（相册名/曲名/悄悄话）:\n$summary',
        );
      },
    );

    test(
      '3.5 闰年 2024.02.29 照片与纪念日周年边界 + unknown 来源严格排除',
      () async {
        final storage = <String, String>{};
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final file = _resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[file];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            storage[file] = args['content'] as String;
            return true;
          }
          return null;
        });

        final lib = AlbumLibraryStore();
        await lib.load();
        lib.updateCoupleProfile(anniversaryDate: '2024.02.29');

        lib.createAlbum(
          title: '闰年测试相册',
          date: '2024.02.29',
          initialPhotos: <PhotoItem>[
            // 合法 EXIF 闰年照
            _makeExtremePhoto(
              id: 'leap_exif',
              assetPath: darkPhotoPath,
              dateLabel: '2024.02.29',
              takenAtMs: DateTime(2024, 2, 29, 15, 0).millisecondsSinceEpoch,
              takenTimeSource: 'exif',
            ),
            // 非法 unknown 来源闰年照（即使日期和时间戳完全吻合也必须被排除）
            _makeExtremePhoto(
              id: 'leap_unknown',
              assetPath: lightPhotoPath,
              dateLabel: '2024.02.29',
              takenAtMs: DateTime(2024, 2, 29, 16, 0).millisecondsSinceEpoch,
              takenTimeSource: 'unknown',
            ),
            // null 来源闰年照（同样必须被排除）
            _makeExtremePhoto(
              id: 'leap_null_src',
              assetPath: lightPhotoPath,
              dateLabel: '2024.02.29',
              takenAtMs: DateTime(2024, 2, 29, 17, 0).millisecondsSinceEpoch,
              takenTimeSource: null,
            ),
          ],
        );

        // 1) 2025.02.28（平年）：承接 2024.02.29 照片 + 纪念日 1 周年 -> combined，仅包含 leap_exif
        final c2025 = lib.resolveTodayCapsule(now: DateTime(2025, 2, 28));
        expect(c2025, isNotNull);
        expect(c2025!.kind, MemoriesCapsuleKind.combined);
        expect(c2025.isLeapDayFallback, isTrue);
        expect(c2025.anniversaryYears, 1);
        expect(c2025.subtitle, contains('2.29 · 闰年记忆'));
        expect(
          c2025.entries.map((e) => e.photo.id).toList(),
          equals(<String>['leap_exif']),
        );

        // 2) 2026.02.28（平年）：承接 2024.02.29 照片 + 纪念日 2 周年
        final c2026 = lib.resolveTodayCapsule(now: DateTime(2026, 2, 28));
        expect(c2026, isNotNull);
        expect(c2026!.kind, MemoriesCapsuleKind.combined);
        expect(c2026.isLeapDayFallback, isTrue);
        expect(c2026.anniversaryYears, 2);
        expect(
          c2026.entries.map((e) => e.photo.id).toList(),
          equals(<String>['leap_exif']),
        );

        // 3) 2025.03.01（平年次日）：不误判周年也不误判往年今日
        expect(lib.resolveTodayCapsule(now: DateTime(2025, 3, 1)), isNull);

        // 4) 2028.02.28（闰年 2/28）：不应提前匹配 2/29 照片或 4 周年
        expect(lib.resolveTodayCapsule(now: DateTime(2028, 2, 28)), isNull);

        // 5) 2028.02.29（闰年 2/29）：精确命中 2024.02.29 + 4 周年，isLeapDayFallback == false
        final c2028 = lib.resolveTodayCapsule(now: DateTime(2028, 2, 29));
        expect(c2028, isNotNull);
        expect(c2028!.kind, MemoriesCapsuleKind.combined);
        expect(c2028.isLeapDayFallback, isFalse);
        expect(c2028.anniversaryYears, 4);
        expect(
          c2028.entries.map((e) => e.photo.id).toList(),
          equals(<String>['leap_exif']),
        );

        // 6) 纯 unknown 来源验证：删除合法 EXIF 照、清空纪念日后，unknown 照片绝不产出任何胶囊
        lib.updateCoupleProfile(anniversaryDate: '');
        await lib.deletePhotos(
          albumId: lib.albums.first.albumId,
          photoIds: const <String>['leap_exif'],
          deleteLocalFiles: false,
        );
        expect(lib.resolveTodayCapsule(now: DateTime(2025, 2, 28)), isNull);
        expect(lib.resolveTodayCapsule(now: DateTime(2028, 2, 29)), isNull);

        lib.dispose();
      },
    );
  });
}
