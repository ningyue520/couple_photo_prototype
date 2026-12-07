import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/ink_spread_photo_frame.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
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
const MethodChannel _motionPlayerChannel = MethodChannel(
  'couple_photo_prototype/motion_player',
);
const EventChannel _motionPlayerEventsChannel = EventChannel(
  'couple_photo_prototype/motion_player_events',
);
const EventChannel _tiltChannel = EventChannel(
  'couple_photo_prototype/tilt',
);

ExtractedPhotoPalette _stubPalette(String path) {
  if (path.contains('autumn')) {
    return const ExtractedPhotoPalette(
      primaryHex: '#C96D3B',
      secondaryHex: '#E8A86C',
      highlightHex: '#E59254',
      isLight: true,
    );
  }
  return const ExtractedPhotoPalette(
    primaryHex: '#5A84A8',
    secondaryHex: '#92B4CE',
    highlightHex: '#7DA8CC',
    isLight: true,
  );
}

Future<File> _writeTestPng(
  Directory dir,
  String name, {
  int width = 160,
  int height = 120,
  Color color = const Color(0xFF4A789C),
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(color, BlendMode.src);
  final image = await recorder.endRecording().toImage(width, height);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
  return file;
}

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  await tester.pump();
  const step = Duration(milliseconds: 50);
  final count = (totalMs / 50).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Directory tempDir;
  late String seaImg;
  late String autumnImg;
  late String portraitImg;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v11_4_ink_theater_');
    seaImg = (await _writeTestPng(
      tempDir,
      'sea_wave.png',
      width: 240,
      height: 160,
      color: const Color(0xFF8FB4CF),
    )).path;
    autumnImg = (await _writeTestPng(
      tempDir,
      'autumn_maple.png',
      width: 240,
      height: 160,
      color: const Color(0xFFD97C3A),
    )).path;
    portraitImg = (await _writeTestPng(
      tempDir,
      'kyoto_portrait.png',
      width: 140,
      height: 220,
      color: const Color(0xFF7B8E78),
    )).path;
  });

  tearDownAll(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  setUp(() {
    InkSpreadPhotoFrame.resetShaderCacheForTesting();
    PhotoPaletteExtractor.clearCache();

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      return call.method == 'read' ? null : true;
    });
    messenger.setMockMethodCallHandler(_systemUxChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, (_) async => true);
    messenger.setMockStreamHandler(
      _soundEventsChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
    messenger.setMockStreamHandler(
      _motionPlayerEventsChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
  });

  List<PhotoItem> buildSamplePhotos() => <PhotoItem>[
    PhotoItem(
      id: 'ink_p1',
      assetPath: seaImg,
      dateLabel: '2025.11.15',
      timeLabel: '16:40',
      location: '镰仓海岸',
      caption: '海浪轻轻退去，脚印留在日光里',
      aspectHint: 'landscape',
      primaryAuraHex: '#6E99BA',
      highlightAuraHex: '#8BB6D6',
      focusX: 0.15,
      focusY: -0.10,
    ),
    PhotoItem(
      id: 'ink_p2',
      assetPath: autumnImg,
      dateLabel: '2025.11.16',
      timeLabel: '15:20',
      location: '岚山秋枫',
      caption: '风一吹，满山枫叶都落在你肩上',
      aspectHint: 'landscape',
      primaryAuraHex: '#C96D3B',
      highlightAuraHex: '#E59254',
      faceCount: 2,
      focusX: 0.22,
      focusY: -0.15,
    ),
    PhotoItem(
      id: 'ink_p3',
      assetPath: portraitImg,
      dateLabel: '2025.11.17',
      timeLabel: '10:08',
      location: '南禅寺石阶与超长回忆地点副标题验证零溢出',
      caption: '我们在青苔与秋阳之间慢慢走过，把这一刻轻轻折叠进相册最深处的温柔光影里',
      aspectHint: 'portrait',
      primaryAuraHex: '#6F8872',
      highlightAuraHex: '#8EAA90',
      focusX: -0.18,
      focusY: -0.25,
    ),
  ];

  AlbumModel buildSampleAlbum() {
    final photos = buildSamplePhotos();
    return AlbumModel(
      albumId: 'alb_kyoto_autumn',
      title: '京都秋日行',
      date: '2025.11',
      subtitle: '红叶与晚风的私藏胶片',
      coupleLabel: '星辰 & 小满',
      coverPhotoId: photos.first.id,
      closingLine: '每一次回望，都是心动的重播',
      photos: photos,
    );
  }

  group('1. InkSpreadPhotoFrame 数学工具、正常切图与多级优雅降级', () {
    test('autoOriginForStep 优雅交替边缘 & resolveAmbientColor 完整适配 6 套主题', () {
      final origins = List<Offset>.generate(
        6,
        InkSpreadPhotoFrame.autoOriginForStep,
      );
      for (final o in origins) {
        expect(o.dx, inInclusiveRange(0.0, 1.0));
        expect(o.dy, inInclusiveRange(0.0, 1.0));
      }
      // 相邻两步应左右交替晕染，呈现水墨流动节奏
      expect((origins[0].dx - 0.5) * (origins[1].dx - 0.5), lessThan(0));

      final photo = buildSamplePhotos()[1];
      for (final pack in GalleryThemePack.all) {
        final glow = InkSpreadPhotoFrame.resolveAmbientColor(
          photo,
          themePack: pack,
        );
        expect(glow.a, closeTo(1.0, 0.001));
        final hsl = HSLColor.fromColor(glow);
        if (pack.isDark) {
          expect(hsl.lightness, inInclusiveRange(0.30, 0.54));
        } else {
          expect(hsl.lightness, inInclusiveRange(0.64, 0.84));
        }
      }
    });

    testWidgets('正常水墨切图推进并稳定落帧，左右浮丸钮回传精确触点方向', (tester) async {
      final modes = <InkSpreadRenderMode>[];
      Offset? lastPrevOrigin;
      Offset? lastNextOrigin;

      Widget buildFrame({
        required String photoKey,
        required Color ambientColor,
        required String label,
        Offset origin = const Offset(0.92, 0.50),
        int seed = 0,
      }) {
        return MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: 240,
                child: InkSpreadPhotoFrame(
                  photoKey: photoKey,
                  ambientColor: ambientColor,
                  themePack: GalleryThemePack.warmPaper,
                  transitionOrigin: origin,
                  transitionSeed: seed,
                  canGoPrevious: true,
                  canGoNext: true,
                  onPrevious: (o) => lastPrevOrigin = o,
                  onNext: (o) => lastNextOrigin = o,
                  onRenderModeChanged: modes.add,
                  child: ColoredBox(
                    key: ValueKey<String>('content_$photoKey'),
                    color: ambientColor,
                    child: Center(child: Text(label)),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(
        buildFrame(
          photoKey: 'p1',
          ambientColor: const Color(0xFF8BB6D6),
          label: '海边微风',
        ),
      );
      await _pumpFrames(tester, 180);
      expect(find.byKey(const Key('ink_spread_photo_frame')), findsOneWidget);
      expect(find.text('海边微风'), findsOneWidget);

      // 点击左右浮丸切图钮，校验回传归一化方向（左 < 0.2，右 > 0.8）
      await tester.tap(find.byKey(const Key('ink_frame_prev_btn')));
      await tester.pump();
      expect(lastPrevOrigin, isNotNull);
      expect(lastPrevOrigin!.dx, lessThan(0.2));

      await tester.tap(find.byKey(const Key('ink_frame_next_btn')));
      await tester.pump();
      expect(lastNextOrigin, isNotNull);
      expect(lastNextOrigin!.dx, greaterThan(0.8));

      // 切到图 2：水墨晕染中段（~350ms）双层过渡，结束后（~850ms）仅留目标图
      await tester.pumpWidget(
        buildFrame(
          photoKey: 'p2',
          ambientColor: const Color(0xFFE59254),
          label: '岚山秋枫',
          origin: lastNextOrigin!,
          seed: 1,
        ),
      );
      await _pumpFrames(tester, 350);
      expect(find.text('海边微风'), findsOneWidget);
      expect(find.text('岚山秋枫'), findsOneWidget);

      await _pumpFrames(tester, 550);
      expect(find.text('海边微风'), findsNothing);
      expect(find.text('岚山秋枫'), findsOneWidget);
      expect(modes, isNotEmpty);
      expect(
        modes.last,
        anyOf(
          InkSpreadRenderMode.glslInkShader,
          InkSpreadRenderMode.radialMistFallback,
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Shader 加载失败时零异常自动降级为自定义柔边径向 ShaderMask', (tester) async {
      InkSpreadRenderMode? activeMode;
      Future<ui.FragmentProgram> failingLoader(String _) {
        return Future<ui.FragmentProgram>.error(
          StateError('simulated shader load failure'),
        );
      }

      Widget buildFrame(String key, String label, Color color) {
        return MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                height: 220,
                child: InkSpreadPhotoFrame(
                  photoKey: key,
                  ambientColor: color,
                  themePack: GalleryThemePack.warmPaper,
                  shaderProgramLoader: failingLoader,
                  onRenderModeChanged: (m) => activeMode = m,
                  child: ColoredBox(
                    color: color,
                    child: Center(child: Text(label)),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildFrame('f1', '降级帧1', const Color(0xFF88AACC)));
      await _pumpFrames(tester, 180);
      expect(activeMode, InkSpreadRenderMode.radialMistFallback);

      await tester.pumpWidget(buildFrame('f2', '降级帧2', const Color(0xFFDD9966)));
      await _pumpFrames(tester, 300);

      // 转场中段命中自定义柔边径向 ShaderMask 降级层，且零异常
      expect(
        find.byKey(const Key('ink_spread_radial_fallback_mask')),
        findsOneWidget,
      );
      expect(find.text('降级帧1'), findsOneWidget);
      expect(find.text('降级帧2'), findsOneWidget);

      await _pumpFrames(tester, 600);
      expect(
        find.byKey(const Key('ink_spread_radial_fallback_mask')),
        findsNothing,
      );
      expect(find.text('降级帧1'), findsNothing);
      expect(find.text('降级帧2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('disableAnimations:true (reduceMotion) 自动切换轻量 FadeTransition', (
      tester,
    ) async {
      InkSpreadRenderMode? activeMode;

      Widget buildReduced(String key, String label, Color color) {
        return MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            disableAnimations: true,
          ),
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  height: 200,
                  child: InkSpreadPhotoFrame(
                    photoKey: key,
                    ambientColor: color,
                    themePack: GalleryThemePack.eveningCinema,
                    onRenderModeChanged: (m) => activeMode = m,
                    child: ColoredBox(
                      color: color,
                      child: Center(child: Text(label)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(
        buildReduced('rm1', '静态帧A', const Color(0xFF4A5B6C)),
      );
      await _pumpFrames(tester, 120);
      expect(activeMode, InkSpreadRenderMode.reducedMotionFade);

      await tester.pumpWidget(
        buildReduced('rm2', '静态帧B', const Color(0xFF7B5F4E)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.byKey(const Key('ink_spread_radial_fallback_mask')),
        findsNothing,
      );
      expect(find.byType(FadeTransition), findsWidgets);

      await _pumpFrames(tester, 180);
      expect(find.text('静态帧A'), findsNothing);
      expect(find.text('静态帧B'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('快速连续切图 16 次 + 中途 dispose + 异步 Shader 晚到均零泄漏零异常', (
      tester,
    ) async {
      final pendingLoader = Completer<ui.FragmentProgram>();

      Widget buildFrame(int step) {
        final Color color = step.isEven
            ? const Color(0xFF7FA6C4)
            : const Color(0xFFD98752);
        return MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                height: 220,
                child: InkSpreadPhotoFrame(
                  photoKey: 'rapid_$step',
                  ambientColor: color,
                  themePack: GalleryThemePack.warmPaper,
                  transitionOrigin: InkSpreadPhotoFrame.autoOriginForStep(step),
                  transitionSeed: step,
                  shaderProgramLoader: (_) => pendingLoader.future,
                  child: ColoredBox(
                    color: color,
                    child: Center(child: Text('连切_$step')),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildFrame(0));
      await tester.pump(const Duration(milliseconds: 40));

      // 高频打断式连续切图（每次仅推进 35ms，远小于 740ms 动画时长）
      for (int i = 1; i <= 16; i++) {
        await tester.pumpWidget(buildFrame(i));
        await tester.pump(const Duration(milliseconds: 35));
      }

      // 在水墨晕染正中途立即销毁组件树
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      // 模拟异步 Shader 在组件已 dispose 后才抛错返回，不得触发 setState after dispose
      pendingLoader.completeError(StateError('late failure after dispose'));
      await tester.pump();

      expect(tester.takeException(), isNull);
    });

    testWidgets(
      '水墨转场中段 child 含 RepaintBoundary + AnimatedOpacity + Texture(textureId: 1) 通过 ShaderMaskLayer 合成零异常',
      (tester) async {
        final prevOnError = FlutterError.onError;
        final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = prevOnError);

        InkSpreadRenderMode? activeMode;

        Widget buildTextureFrame({
          required String photoKey,
          required Color color,
          required bool mountLiveTexture,
          required double textureOpacity,
        }) {
          return MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 340,
                  height: 220,
                  child: InkSpreadPhotoFrame(
                    photoKey: photoKey,
                    ambientColor: color,
                    themePack: GalleryThemePack.warmPaper,
                    transitionOrigin: const Offset(0.92, 0.50),
                    transitionSeed: 7,
                    onRenderModeChanged: (m) => activeMode = m,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        ColoredBox(
                          color: color,
                          child: Center(child: Text(photoKey)),
                        ),
                        if (mountLiveTexture)
                          Positioned.fill(
                            child: RepaintBoundary(
                              child: AnimatedOpacity(
                                opacity: textureOpacity,
                                duration: const Duration(milliseconds: 120),
                                child: const Texture(textureId: 1),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        // 先挂载第 1 帧并等待 GLSL Shader 初始化就绪
        await tester.pumpWidget(
          buildTextureFrame(
            photoKey: 'live_frame_1',
            color: const Color(0xFF7FA6C4),
            mountLiveTexture: false,
            textureOpacity: 0.0,
          ),
        );
        await _pumpFrames(tester, 200);

        // 切至含 RepaintBoundary + AnimatedOpacity + Texture(textureId: 1) 的第 2 帧
        await tester.pumpWidget(
          buildTextureFrame(
            photoKey: 'live_frame_2',
            color: const Color(0xFFD98752),
            mountLiveTexture: true,
            textureOpacity: 0.65,
          ),
        );

        // 在 740ms 水墨晕染中段连续推进并同时变化 AnimatedOpacity，压测合成层交互
        await _pumpFrames(tester, 250);
        expect(find.byType(Texture), findsOneWidget);
        expect(find.text('live_frame_1'), findsOneWidget);
        expect(find.text('live_frame_2'), findsOneWidget);

        await tester.pumpWidget(
          buildTextureFrame(
            photoKey: 'live_frame_2',
            color: const Color(0xFFD98752),
            mountLiveTexture: true,
            textureOpacity: 1.0,
          ),
        );
        await _pumpFrames(tester, 250);
        expect(find.byType(Texture), findsOneWidget);

        // 完成转场至稳态（1.0），确认旧帧卸载且实况纹理正常留在前景
        await _pumpFrames(tester, 450);
        expect(find.text('live_frame_1'), findsNothing);
        expect(find.text('live_frame_2'), findsOneWidget);
        expect(find.byType(Texture), findsOneWidget);
        expect(
          activeMode,
          anyOf(
            InkSpreadRenderMode.glslInkShader,
            InkSpreadRenderMode.radialMistFallback,
          ),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(errors, isEmpty, reason: '实况纹理在水墨遮罩转场期间渲染不得产生异常: $errors');
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('2. MemoryPlayerPage 集成水墨画框、6 套主题与双端零溢出验收', () {
    testWidgets('晨光奶白与静夜暖炭主题完整适配、左右浮丸切图与零模糊滤镜门禁', (tester) async {
      final prevOnError = FlutterError.onError;
      final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = prevOnError);

      for (final GalleryThemePack pack in const <GalleryThemePack>[
        GalleryThemePack.warmPaper,
        GalleryThemePack.eveningCinema,
        GalleryThemePack.seaSalt,
        GalleryThemePack.teaHerb,
        GalleryThemePack.porcelain,
        GalleryThemePack.graphiteSlate,
      ]) {
        final library = AlbumLibraryStore(
          extractPalette: (p) async => _stubPalette(p),
        );
        final interactions = MemoryInteractionStore();
        await library.load();
        await interactions.load();
        library.setGalleryTheme(pack.id);
        final album = library.createAlbum(
          title: '京都秋日行',
          subtitle: '红叶与晚风',
          initialPhotos: buildSamplePhotos(),
        );

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(1024, 768)),
            child: MaterialApp(
              theme: AppTheme.buildTheme(pack: pack),
              home: MemoryPlayerPage(
                album: album,
                store: interactions,
                libraryStore: library,
                themePack: pack,
              ),
            ),
          ),
        );

        // 跳过 1500ms 片头进入水墨画框播放态
        await _pumpFrames(tester, 1750);

        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
        expect(
          scaffold.backgroundColor,
          pack.canvasBase,
          reason: '${pack.id.label} 主题下回忆剧场画布底色必须精准匹配 canvasBase',
        );
        expect(find.byKey(const Key('ink_spread_photo_frame')), findsOneWidget);
        expect(find.byKey(const Key('ink_theater_caption_bar')), findsOneWidget);
        expect(find.byKey(const Key('theater_orientation_lock_btn')), findsOneWidget);
        expect(find.byKey(const Key('theater_bgm_btn')), findsOneWidget);
        expect(find.byType(ImageFiltered), findsNothing);
        expect(find.byType(BackdropFilter), findsNothing);

        // 验证切图浮丸钮（首张仅有右钮 -> 点右钮切至第 2 张 -> 左右钮皆出现 -> 点左钮回第 1 张）
        expect(find.byKey(const Key('ink_frame_prev_btn')), findsNothing);
        expect(find.byKey(const Key('ink_frame_next_btn')), findsOneWidget);
        expect(find.text('01 / 03'), findsOneWidget);

        await tester.tap(find.byKey(const Key('ink_frame_next_btn')));
        await _pumpFrames(tester, 850);
        expect(find.text('02 / 03'), findsOneWidget);
        expect(find.byKey(const Key('ink_frame_prev_btn')), findsOneWidget);

        await tester.tap(find.byKey(const Key('ink_frame_prev_btn')));
        await _pumpFrames(tester, 850);
        expect(find.text('01 / 03'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        library.dispose();
        interactions.dispose();
      }

      expect(errors, isEmpty, reason: '6 套主题切换渲染不得产生任何异常: $errors');
    });

    testWidgets('320x568 @1.5x 极窄大字双主题（晨光奶白 + 静夜暖炭）全流程零溢出', (
      tester,
    ) async {
      final prevOnError = FlutterError.onError;
      final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = prevOnError);

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final GalleryThemePack pack in const <GalleryThemePack>[
        GalleryThemePack.warmPaper,
        GalleryThemePack.eveningCinema,
      ]) {
        final library = AlbumLibraryStore(
          extractPalette: (p) async => _stubPalette(p),
        );
        final interactions = MemoryInteractionStore();
        await library.load();
        await interactions.load();
        library.setGalleryTheme(pack.id);
        final album = library.createAlbum(
          title: '京都秋日行超长测试标题',
          subtitle: '红叶与晚风',
          initialPhotos: buildSamplePhotos(),
        );

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.5),
            ),
            child: MaterialApp(
              theme: AppTheme.buildTheme(pack: pack),
              home: MemoryPlayerPage(
                album: album,
                store: interactions,
                libraryStore: library,
                themePack: pack,
                disableInkShaderForTesting: pack.isDark,
              ),
            ),
          ),
        );

        // 1. 片头零溢出
        await _pumpFrames(tester, 300);
        // 2. 进入第 1 张播放态
        await _pumpFrames(tester, 1450);
        expect(find.byKey(const Key('ink_spread_photo_frame')), findsOneWidget);
        expect(
          find.byKey(const Key('theater_bgm_btn')).hitTestable(),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('theater_orientation_lock_btn')).hitTestable(),
          findsOneWidget,
        );

        // 3. 连续切至第 2 张、第 3 张（超长 40 字诗句与超长地点），验证零溢出
        await tester.tap(find.byKey(const Key('ink_frame_next_btn')));
        await _pumpFrames(tester, 300);
        await tester.tap(find.byKey(const Key('ink_frame_next_btn')));
        await _pumpFrames(tester, 850);
        expect(find.text('03 / 03'), findsOneWidget);

        // 4. 切换三风格：液态梦境 -> 复古拍立得 -> 暖光胶片
        for (final mode in const <String>['液态梦境', '复古拍立得', '暖光胶片']) {
          final finder = find.text(mode);
          expect(finder.hitTestable(), findsOneWidget);
          await tester.tap(finder);
          await _pumpFrames(tester, 260);
        }

        // 5. 推进到结尾页验证按钮零溢出
        await _pumpFrames(tester, 4500);
        expect(find.text('重播').hitTestable(), findsOneWidget);
        expect(find.text('返回画册').hitTestable(), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        library.dispose();
        interactions.dispose();
      }

      expect(errors, isEmpty, reason: '320x568 @1.5x 压测不得出现任何溢出或异常: $errors');
    });

    testWidgets('平板横屏 1280x800 宽幅画框 + 标题底签 + 左右浮丸连切与无障碍降级全绿', (
      tester,
    ) async {
      final prevOnError = FlutterError.onError;
      final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = prevOnError);

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final interactions = MemoryInteractionStore();
      addTearDown(interactions.dispose);
      final album = buildSampleAlbum();

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(1280, 800),
            padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
          ),
          child: MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: MemoryPlayerPage(
              album: album,
              store: interactions,
              themePack: GalleryThemePack.warmPaper,
            ),
          ),
        ),
      );

      await _pumpFrames(tester, 1750);

      // 宽屏标题与水墨宽幅画框同时清晰呈现
      expect(find.text('京都秋日行 · 回忆剧场'), findsOneWidget);
      final frameFinder = find.byKey(const Key('ink_spread_photo_frame'));
      expect(frameFinder, findsOneWidget);
      final frameSize = tester.getSize(frameFinder);
      expect(frameSize.width, greaterThan(480.0));
      expect(frameSize.height, greaterThan(320.0));

      // 快速连续点击右浮丸钮 2 次再点击左浮丸钮，验证零异常
      await tester.tap(find.byKey(const Key('ink_frame_next_btn')));
      await _pumpFrames(tester, 180);
      await tester.tap(find.byKey(const Key('ink_frame_next_btn')));
      await _pumpFrames(tester, 180);
      await tester.tap(find.byKey(const Key('ink_frame_prev_btn')));
      await _pumpFrames(tester, 850);
      expect(find.text('02 / 03'), findsOneWidget);

      // 切换 reduceMotion 同样零异常且保留画框
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(1280, 800),
            disableAnimations: true,
          ),
          child: MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.eveningCinema),
            home: MemoryPlayerPage(
              album: album,
              store: interactions,
              themePack: GalleryThemePack.eveningCinema,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 1750);
      expect(find.byKey(const Key('ink_spread_photo_frame')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(errors, isEmpty, reason: '平板横屏 1280x800 渲染不得出现异常: $errors');
    });
  });
}
