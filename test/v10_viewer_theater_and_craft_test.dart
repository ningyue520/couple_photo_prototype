import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/collage_template_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/pages/editorial_collage_studio_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/photo_compare_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/time_curtain_compare_page.dart';
import 'package:couple_photo_prototype/pages/time_frame_camera_page.dart';
import 'package:couple_photo_prototype/pages/viewer/viewer_display_controller.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/overlay_camera_service.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/tilt_sensor_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/postcard_export_sheet.dart';
import 'package:couple_photo_prototype/widgets/viewer_exif_darkroom_sheet.dart';
import 'package:couple_photo_prototype/widgets/viewer_filmstrip_scrubber.dart';
import 'package:extended_image/extended_image.dart';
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
const MethodChannel _cameraChannel = MethodChannel(
  'couple_photo_prototype/camera',
);
const EventChannel _cameraEventsChannel = EventChannel(
  'couple_photo_prototype/camera_events',
);
const EventChannel _tiltChannel = EventChannel(
  'couple_photo_prototype/tilt',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);

ExtractedPhotoPalette _stubPalette(String _) => const ExtractedPhotoPalette(
  primaryHex: '#D8825C',
  secondaryHex: '#4E7A9E',
  highlightHex: '#F3D7B8',
  isLight: false,
);

Future<File> _writeTestPng(
  Directory dir,
  String name, {
  int width = 120,
  int height = 160,
  Color color = const Color(0xFF446688),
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
  const step = Duration(milliseconds: 60);
  final count = (totalMs / 60).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Directory tempDir;
  late String imgA;
  late String imgB;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('v10_viewer_craft_');
    imgA = (await _writeTestPng(tempDir, 'photo_a.png')).path;
    imgB = (await _writeTestPng(tempDir, 'photo_b.png')).path;
  });

  tearDownAll(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  setUp(() {
    ViewerDisplayController.resetForTesting();
    GlassToast.dismiss();
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      return call.method == 'read' ? null : true;
    });
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_systemUxChannel, (_) async => true);
  });

  tearDown(() {
    GlassToast.dismiss();
    ViewerDisplayController.resetForTesting();
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_systemUxChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_cameraChannel, null);
    messenger.setMockStreamHandler(_cameraEventsChannel, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
  });

  group('1. 底部实体胶片微缩条 ViewerFilmstripScrubber', () {
    testWidgets('点击切帧、横向滑扫跨帧触发 crownTick 震动、纯净态淡出隐退且零额外 ExtendedImage', (
      tester,
    ) async {
      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      addTearDown(library.dispose);
      await library.load();

      final photos = List<PhotoItem>.generate(
        8,
        (i) => PhotoItem(
          id: 'film_$i',
          assetPath: i.isEven ? imgA : imgB,
          timeLabel: '10:0$i',
          caption: '胶片帧 $i',
          aspectHint: 'portrait',
        ),
      );
      final album = library.createAlbum(title: '胶片测试', initialPhotos: photos);
      final entries = photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList();
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        photo: photos.first,
      );

      final selectedLog = <({int index, bool immediate})>[];
      final hapticFrames = <int>[];
      var visible = true;
      var currentIdx = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              return Scaffold(
                body: Center(
                  child: ViewerFilmstripScrubber(
                    entries: entries,
                    currentIndex: currentIdx,
                    theme: theme,
                    visible: visible,
                    onSelectIndex: (idx, {required immediate}) {
                      selectedLog.add((index: idx, immediate: immediate));
                      setState(() => currentIdx = idx);
                    },
                    onFrameTickHaptic: hapticFrames.add,
                  ),
                ),
              );
            },
          ),
        ),
      );
      await _pumpFrames(tester, 180);

      // 内部只允许标准 Image，绝不引入 ExtendedImage
      expect(find.byType(ExtendedImage), findsNothing);
      expect(find.byKey(const ValueKey<String>('filmstrip_frame_film_0')), findsOneWidget);

      // 点击第 2 帧 -> 平滑切换回调 immediate == false
      await tester.tap(find.byKey(const ValueKey<String>('filmstrip_frame_film_2')));
      await _pumpFrames(tester, 180);
      expect(selectedLog.any((e) => e.index == 2 && !e.immediate), isTrue);

      // 横向滑扫定位 -> immediate == true 且触发跨帧表冠微震
      await tester.drag(
        find.byKey(const Key('viewer_filmstrip_list')),
        const Offset(-120, 0),
      );
      await _pumpFrames(tester, 180);
      expect(selectedLog.any((e) => e.immediate), isTrue);
      expect(hapticFrames, isNotEmpty);

      // 纯净模式隐退
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: ViewerFilmstripScrubber(
                entries: entries,
                currentIndex: currentIdx,
                theme: theme,
                visible: false,
                onSelectIndex: (_, {required immediate}) {},
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 220);
      final opacity = tester.widget<AnimatedOpacity>(
        find.byKey(const Key('viewer_filmstrip_opacity')),
      );
      expect(opacity.opacity, 0.0);
    });
  });

  group('2. EXIF 暗房信息卡与 5 色主色调联动搜图', () {
    test('DarkroomPaletteHelper 稳定产出 5 枚有效 Hex 与标准 7 色系键', () {
      const photo = PhotoItem(
        id: 'pal_1',
        assetPath: 'assets/demo.jpg',
        timeLabel: '18:20',
        caption: '日落海岸',
        aspectHint: 'landscape',
        primaryAuraHex: '#E07A4B',
        secondaryAuraHex: '#3B78A6',
        highlightAuraHex: '#F7E7CE',
        ambientHex: '#23304A',
      );
      final swatches = DarkroomPaletteHelper.extractFiveSwatches(photo);
      expect(swatches, hasLength(5));
      const allowedTones = <String>{
        'sunset_orange',
        'coastal_blue',
        'forest_green',
        'night_indigo',
        'snow_white',
        'sakura_pink',
        'film_brown',
      };
      for (final s in swatches) {
        expect(RegExp(r'^#[0-9A-F]{6}$').hasMatch(s.hex), isTrue);
        expect(allowedTones.contains(s.toneKey), isTrue);
        expect(s.label, isNotEmpty);
      }
      expect(
        DarkroomPaletteHelper.classifyColorTone(const Color(0xFF3A82B5)).toneKey,
        'coastal_blue',
      );
      expect(
        DarkroomPaletteHelper.classifyColorTone(const Color(0xFF3E8E5A)).toneKey,
        'forest_green',
      );
    });

    testWidgets('屏幕下半区上滑仅触发 3D 翻面绝不误弹暗房卡；顶栏 ⓘ 与背面 ⓘ 确定打开暗房卡并联动色票搜图', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();
      interactions.markFlipDiscovered();

      final photo1 = PhotoItem(
        id: 'darkroom_p1',
        assetPath: imgA,
        timeLabel: '16:30',
        dateLabel: '2025.05.20',
        takenAtMs: DateTime(2025, 5, 20, 16, 30).millisecondsSinceEpoch,
        caption: '海边晴空',
        location: '厦门 · 鼓浪屿',
        aspectHint: 'portrait',
        mediaType: 'image',
        primaryAuraHex: '#3B78A6',
        secondaryAuraHex: '#E07A4B',
        highlightAuraHex: '#F3D7B8',
      );
      final photo2 = PhotoItem(
        id: 'darkroom_p2',
        assetPath: imgB,
        timeLabel: '19:10',
        dateLabel: '2025.05.21',
        caption: '落日咖啡馆',
        aspectHint: 'portrait',
      );
      final album = library.createAlbum(
        title: '夏日海风',
        initialPhotos: <PhotoItem>[photo1, photo2],
      );
      interactions.addWhisper(
        photoId: photo1.id,
        author: '林澈',
        text: '这一刻海风好温柔',
      );
      interactions.setVoiceNote(
        photo1.id,
        VoiceNoteAttachment(
          voiceFileName: 'vn_darkroom_01.m4a',
          durationMs: 6500,
          waveformBars: const <double>[0.2, 0.5, 0.8, 0.4],
          recordedAtMs: 1747730000000,
          authorLabel: '林澈',
        ),
      );

      final entries = <LibraryPhotoEntry>[
        LibraryPhotoEntry(album: album, photo: photo1),
        LibraryPhotoEntry(album: album, photo: photo2),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: PhotoViewerPage(
            entries: entries,
            initialIndex: 0,
            interactionStore: interactions,
            libraryStore: library,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      await _pumpFrames(tester, 260);

      // 1. 屏幕下半区（y=610，胶片条上方画布）单指大幅上滑 -> 100% 唯一进入 3D 明信片背面，绝不误弹暗房卡
      await tester.flingFrom(
        const Offset(195, 610),
        const Offset(0, -240),
        900,
      );
      await _pumpFrames(tester, 480);
      expect(find.byKey(const Key('viewer_exif_darkroom_sheet')), findsNothing);
      expect(find.text('下拉翻回正面'), findsOneWidget);

      // 2. 点击明信片背面右上角极简 ⓘ 轻钮 -> 确定打开 EXIF 暗房参数卡
      expect(
        find.byKey(const Key('viewer_back_darkroom_info_btn')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('viewer_back_darkroom_info_btn')));
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('viewer_exif_darkroom_sheet')), findsOneWidget);
      expect(find.byKey(const Key('darkroom_color_space_badge')), findsOneWidget);
      expect(find.textContaining('P3'), findsWidgets);
      expect(find.textContaining('厦门 · 鼓浪屿'), findsWidgets);
      expect(find.textContaining('夏日海风'), findsWidgets);
      expect(
        find.descendant(
          of: find.byKey(const Key('viewer_exif_darkroom_sheet')),
          matching: find.textContaining('这一刻海风好温柔'),
        ),
        findsOneWidget,
      );

      // 关闭暗房卡并翻回正面
      Navigator.of(tester.element(find.byType(PhotoViewerPage))).pop();
      await _pumpFrames(tester, 300);
      await tester.tap(find.text('下拉翻回正面'));
      await _pumpFrames(tester, 420);

      // 3. 正面点击顶栏 ⓘ 按钮 -> 确定打开 EXIF 暗房参数卡并校验 5 枚色票联动搜图
      await tester.tap(find.byKey(const Key('viewer_darkroom_info_btn')));
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('viewer_exif_darkroom_sheet')), findsOneWidget);
      for (var i = 0; i < 5; i++) {
        expect(find.byKey(ValueKey<String>('darkroom_swatch_$i')), findsOneWidget);
      }

      // 点击第 0 枚色票 -> 联动打开全局回忆搜索面板（按相似色调筛选）
      await tester.tap(find.byKey(const ValueKey<String>('darkroom_swatch_0')));
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('memory_search_modal_sheet')), findsOneWidget);
    });

    testWidgets('底部胶片条拖动与带轻度纵向抖动的左右翻页绝不误触发翻面或下拉退出', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();
      interactions.markFlipDiscovered();

      final photos = List<PhotoItem>.generate(
        4,
        (i) => PhotoItem(
          id: 'guard_p$i',
          assetPath: i.isEven ? imgA : imgB,
          timeLabel: '12:0$i',
          caption: '防误触照片 $i',
          aspectHint: 'portrait',
        ),
      );
      final album = library.createAlbum(title: '防误触相册', initialPhotos: photos);
      final entries = photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList();

      final hidden = ValueNotifier<String?>(null);
      addTearDown(hidden.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: PhotoViewerPage(
            hiddenSourcePhotoIdNotifier: hidden,
            entries: entries,
            initialIndex: 0,
            interactionStore: interactions,
            libraryStore: library,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      await _pumpFrames(tester, 260);

      // 1. 在底部胶片条上斜向大幅向上/向下拖扫 -> 绝不误触发 3D 翻面或下拉退出
      final filmstripCenter = tester.getCenter(
        find.byKey(const Key('viewer_filmstrip_list')),
      );
      await tester.dragFrom(filmstripCenter, const Offset(-90, -60));
      await _pumpFrames(tester, 300);
      expect(find.text('下拉翻回正面'), findsNothing);
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      await tester.dragFrom(filmstripCenter, const Offset(80, 70));
      await _pumpFrames(tester, 300);
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      // 2. 在画布中央斜向左右翻页（含 16px 上下抖动，低于 18px 死区与 1.85 斜率比）-> 稳定翻页不翻面不退出
      await tester.dragFrom(const Offset(320, 422), const Offset(-260, -16));
      await _pumpFrames(tester, 420);
      expect(find.text('下拉翻回正面'), findsNothing);
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      for (final sign in [1.0, -1.0]) {
        int index() => tester
            .widget<ViewerFilmstripScrubber>(find.byType(ViewerFilmstripScrubber))
            .currentIndex;
        final before = index();
        final swipe = await tester.startGesture(const Offset(320, 422));
        for (final point in [
          Offset(-6, sign * 22),
          Offset(-86, sign * 56),
          Offset(-34, sign * 108),
          Offset(-270, sign * 130),
        ]) {
          await swipe.moveTo(const Offset(320, 422) + point);
          await tester.pump(const Duration(milliseconds: 32));
          expect(hidden.value, isNull);
        }
        await swipe.up();
        await _pumpFrames(tester, 650);
        expect(index(), before + 1);
        expect(find.byKey(const Key('viewer_filmstrip_list')), findsOneWidget);
      }
    });

    testWidgets('EXIF 暗房信息卡点击校准拍摄时间回调落盘 updatePhotoTakenAt', (tester) async {
      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      addTearDown(library.dispose);
      await library.load();

      final initialTakenAt = DateTime(2024, 8, 10, 12, 0).millisecondsSinceEpoch;
      final photo = PhotoItem(
        id: 'calib_1',
        assetPath: imgA,
        timeLabel: '12:00',
        dateLabel: '2024.08.10',
        takenAtMs: initialTakenAt,
        caption: '旧胶卷',
        aspectHint: 'portrait',
      );
      final album = library.createAlbum(
        title: '校准相册',
        initialPhotos: <PhotoItem>[photo],
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        photo: photo,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Scaffold(
            body: ViewerExifDarkroomSheet(
              entry: LibraryPhotoEntry(album: album, photo: photo),
              theme: theme,
              onCalibrateTakenAt: (dt) async {
                library.updatePhotoTakenAt(
                  album.albumId,
                  photo.id,
                  dt.millisecondsSinceEpoch,
                );
              },
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 180);

      await tester.tap(find.byKey(const Key('darkroom_calibrate_time_btn')));
      await _pumpFrames(tester, 260);
      await tester.tap(find.text('下一步'));
      await _pumpFrames(tester, 260);
      await tester.tap(find.text('校准保存'));
      await _pumpFrames(tester, 260);

      final updated = library.albumById(album.albumId)!.photos.first;
      expect(updated.takenTimeSource, 'manual');
    });
  });

  group('3. 看图页 HDR 通道、方向锁、宽屏精装对开与双击双模式缩放', () {
    testWidgets('进出看图页切换 HDR/default 通道；非纯净态展示方向锁、静止纯净态彻底隐藏且旋转瞬间短暂浮现 2.5s；宽屏(>=600)呈现左右对开共赏', (
      tester,
    ) async {
      final colorModeCalls = <String>[];
      messenger.setMockMethodCallHandler(_systemUxChannel, (call) async {
        if (call.method == 'setPreferredColorMode') {
          final mode = (call.arguments as Map?)?['mode']?.toString() ?? '';
          colorModeCalls.add(mode);
        }
        return true;
      });

      // 宽屏/折叠屏展开态 840x680
      tester.view.physicalSize = const Size(840, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();
      interactions.markFlipDiscovered();

      final photo1 = PhotoItem(
        id: 'wide_p1',
        assetPath: imgA,
        timeLabel: '15:00',
        caption: '折叠屏对开共赏',
        aspectHint: 'landscape',
      );
      final photo2 = PhotoItem(
        id: 'wide_p2',
        assetPath: imgB,
        timeLabel: '16:00',
        caption: '第二张风景',
        aspectHint: 'landscape',
      );
      final album = library.createAlbum(
        title: '精装画册',
        initialPhotos: <PhotoItem>[photo1, photo2],
      );
      interactions.addWhisper(
        photoId: photo1.id,
        author: '林澈',
        text: '右侧常驻悄悄话',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: PhotoViewerPage(
            entries: <LibraryPhotoEntry>[
              LibraryPhotoEntry(album: album, photo: photo1),
              LibraryPhotoEntry(album: album, photo: photo2),
            ],
            initialIndex: 0,
            interactionStore: interactions,
            libraryStore: library,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      await _pumpFrames(tester, 240);

      // 1. 进入自动激活 HDR
      expect(colorModeCalls, contains('hdr'));

      // 2. 宽屏并排对开布局：左正面主图 + 右常驻明信片悄悄话 + 非纯净态方向锁按钮可见
      expect(find.byKey(const Key('viewer_wide_spread_layout')), findsOneWidget);
      expect(find.text('右侧常驻悄悄话'), findsOneWidget);
      expect(find.byKey(const Key('viewer_filmstrip_scrubber')), findsOneWidget);
      expect(find.byKey(const Key('viewer_orientation_lock_pill')), findsOneWidget);
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsOneWidget);

      // 非纯净态点击方向锁切换锁定状态
      await tester.tap(find.byKey(const Key('viewer_orientation_lock_btn')));
      await _pumpFrames(tester, 180);
      expect(ViewerDisplayController.orientationLockMode.isLocked, isTrue);

      // 3. 点击左侧大图中央切换纯净模式 -> 右侧明信片收起、方向锁胶囊彻底隐藏、零任何黑点
      await tester.tapAt(const Offset(240, 340));
      await _pumpFrames(tester, 260);
      expect(find.byKey(const Key('viewer_orientation_lock_pill')), findsNothing);
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsNothing);
      expect(find.byKey(const Key('viewer_pure_motion_dot')), findsNothing);
      expect(find.byKey(const Key('viewer_pure_voice_dot')), findsNothing);

      // 4. 纯净模式下模拟屏幕横竖屏方向切换（840x680 -> 390x844）-> 短暂浮现 2.5s 自动彻底淡出
      tester.view.physicalSize = const Size(390, 844);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsOneWidget);

      // 超过 2.5s 后自动彻底淡出消失
      await tester.pump(const Duration(milliseconds: 2600));
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsNothing);

      // 离开看图页还原默认色彩空间
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 120);
      expect(colorModeCalls.last, 'default');
    });

    testWidgets('viewerDoubleTapZooms=true 时双击在 1.0x ↔ 2.5x 精准缩放并升级 FilterQuality.high', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();
      interactions.markFlipDiscovered();

      // 1. V11.5 默认 viewerDoubleTapZooms == true：双击默认 1.0x ↔ 2.5x 精准缩放
      expect(library.viewerDoubleTapZooms, isTrue);

      final photo = PhotoItem(
        id: 'zoom_p1',
        assetPath: imgA,
        timeLabel: '14:00',
        caption: '锐利缩放',
        aspectHint: 'portrait',
      );
      final album = library.createAlbum(title: '缩放测试', initialPhotos: <PhotoItem>[photo]);

      // 挂载前先预热全屏图至 ImageCache，确保首帧同步进入 LoadState.completed
      PhotoImageProviders.clearProviderCache(clearImageCache: true);
      await tester.pumpWidget(
        const MaterialApp(
          home: SizedBox(key: Key('precache_host')),
        ),
      );
      await tester.runAsync(() async {
        final ctx = tester.element(find.byKey(const Key('precache_host')));
        final provider = PhotoImageProviders.fullScreen(
          imgA,
          logicalScreenWidth: 390,
          devicePixelRatio: 1.0,
        );
        await precacheImage(provider, ctx);
        final sharpProvider = PhotoImageProviders.forTier(
          imgA,
          tier: PhotoDecodeTier.fullZoomable,
          logicalScreenWidth: 390 * 1.25,
          devicePixelRatio: 1.0,
        );
        await precacheImage(sharpProvider, ctx);
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              devicePixelRatio: 1.0,
              disableAnimations: true,
            ),
            child: PhotoViewerPage(
              entries: <LibraryPhotoEntry>[
                LibraryPhotoEntry(album: album, photo: photo),
              ],
              initialIndex: 0,
              interactionStore: interactions,
              libraryStore: library,
              thumbnailProviders: const <String, ImageProvider>{},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 260);

      // 1. 默认双击缩放：双击屏幕中央 -> 放大至 2.5x、升级 FilterQuality.high 且不误加点赞
      final heartsBefore = interactions.extraHeartsFor(photo.id);
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await _pumpFrames(tester, 300);

      final extImg = tester.widget<ExtendedImage>(find.byType(ExtendedImage));
      final gestureState =
          (extImg.extendedImageGestureKey!
                  as GlobalKey<ExtendedImageGestureState>)
              .currentState!;
      expect(gestureState.gestureDetails?.totalScale ?? 1.0, closeTo(2.5, 0.15));
      expect(extImg.filterQuality, FilterQuality.high);
      expect(interactions.extraHeartsFor(photo.id), heartsBefore);

      // 再次双击 -> 回到 1.0x
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await _pumpFrames(tester, 300);
      expect(gestureState.gestureDetails?.totalScale ?? 1.0, closeTo(1.0, 0.1));

      // 2. 手动关闭双击缩放后：双击不再缩放（保持 1.0x）
      library.setViewerDoubleTapZooms(false);
      await _pumpFrames(tester, 120);
      final heartsInitial = interactions.extraHeartsFor(photo.id);
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await _pumpFrames(tester, 260);
      expect(interactions.extraHeartsFor(photo.id), greaterThan(heartsInitial));
      final extImgAfter = tester.widget<ExtendedImage>(find.byType(ExtendedImage));
      final gestureStateAfter =
          (extImgAfter.extendedImageGestureKey!
                  as GlobalKey<ExtendedImageGestureState>)
              .currentState!;
      expect(gestureStateAfter.gestureDetails?.totalScale ?? 1.0, closeTo(1.0, 0.05));
    });
  });

  group('4. 双人剧场电影级人脸感知 Ken Burns 运镜 & 影院横屏/HDR', () {
    test('TheaterKenBurnsPlan 针对偏心人脸与双人合照规划运镜且全程绝不把人脸推出画外', () {
      const viewport = Size(390, 844);

      // 1. 无焦点 -> 优雅回退经典中心微推
      const noFocusPhoto = PhotoItem(
        id: 'kb_none',
        assetPath: 'assets/a.jpg',
        timeLabel: '10:00',
        caption: '风景',
        aspectHint: 'landscape',
      );
      final fallbackPlan = TheaterKenBurnsPlan.forPhoto(
        noFocusPhoto,
        index: 0,
        viewportSize: viewport,
      );
      expect(fallbackPlan.mode, KenBurnsCameraMode.classicCenterPush);
      expect(fallbackPlan.hasFaceFocus, isFalse);

      // 2. 强烈偏右上角的人脸（focusX=0.72, focusY=-0.58）-> faceZoomIn 且全程保持在画内
      const edgeFacePhoto = PhotoItem(
        id: 'kb_edge',
        assetPath: 'assets/b.jpg',
        timeLabel: '11:00',
        caption: '笑脸',
        aspectHint: 'portrait',
        focusX: 0.72,
        focusY: -0.58,
      );
      final zoomPlan = TheaterKenBurnsPlan.forPhoto(
        edgeFacePhoto,
        index: 0,
        viewportSize: viewport,
      );
      expect(zoomPlan.mode, KenBurnsCameraMode.faceZoomIn);
      expect(zoomPlan.endScale, greaterThan(zoomPlan.startScale));

      for (final t in const <double>[0.0, 0.25, 0.5, 0.75, 1.0]) {
        final proj = zoomPlan.projectedFaceNormalizedAt(t, viewport);
        expect(
          proj.dx.abs(),
          lessThanOrEqualTo(0.95),
          reason: 'faceZoomIn t=$t 不得将人脸横向推出画外: $proj',
        );
        expect(
          proj.dy.abs(),
          lessThanOrEqualTo(0.95),
          reason: 'faceZoomIn t=$t 不得将人脸纵向推出画外: $proj',
        );
      }

      // 3. 双人合照（faceCount=2, odd index）-> coupleGentlePan 且全程不把人脸推出画外
      const centeredCouple = PhotoItem(
        id: 'kb_couple_center',
        assetPath: 'assets/c.jpg',
        timeLabel: '17:30',
        caption: '中轴合照',
        aspectHint: 'landscape',
        faceCount: 2,
        focusX: -0.10,
        focusY: -0.20,
      );
      final centerPanPlan = TheaterKenBurnsPlan.forPhoto(
        centeredCouple,
        index: 1,
        viewportSize: viewport,
      );
      expect(centerPanPlan.mode, KenBurnsCameraMode.coupleGentlePan);
      expect(
        (centerPanPlan.endOffset.dx - centerPanPlan.startOffset.dx).abs(),
        greaterThan(10.0),
      );
      for (final t in const <double>[0.0, 0.5, 1.0]) {
        final proj = centerPanPlan.projectedFaceNormalizedAt(t, viewport);
        expect(proj.dx.abs(), lessThanOrEqualTo(0.95));
        expect(proj.dy.abs(), lessThanOrEqualTo(0.95));
      }

      // 偏心双人合照自动收窄横移幅度，防止边缘露白或把人脸推出画外
      const edgeCouple = PhotoItem(
        id: 'kb_couple_edge',
        assetPath: 'assets/d.jpg',
        timeLabel: '17:35',
        caption: '偏心合照',
        aspectHint: 'landscape',
        faceCount: 2,
        focusX: -0.45,
        focusY: -0.32,
      );
      final edgePanPlan = TheaterKenBurnsPlan.forPhoto(
        edgeCouple,
        index: 1,
        viewportSize: viewport,
      );
      expect(edgePanPlan.mode, KenBurnsCameraMode.coupleGentlePan);
      expect(
        (edgePanPlan.endOffset.dx - edgePanPlan.startOffset.dx).abs(),
        greaterThan(1.0),
      );
      for (final t in const <double>[0.0, 0.5, 1.0]) {
        final proj = edgePanPlan.projectedFaceNormalizedAt(t, viewport);
        expect(proj.dx.abs(), lessThanOrEqualTo(0.95));
        expect(proj.dy.abs(), lessThanOrEqualTo(0.95));
      }
    });

    testWidgets('MemoryPlayerPage 激活 HDR 窗口并提供横屏影院方向锁按钮', (tester) async {
      final colorModeCalls = <String>[];
      messenger.setMockMethodCallHandler(_systemUxChannel, (call) async {
        if (call.method == 'setPreferredColorMode') {
          colorModeCalls.add((call.arguments as Map?)?['mode']?.toString() ?? '');
        }
        return true;
      });

      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();

      final photo = PhotoItem(
        id: 'th_1',
        assetPath: imgA,
        timeLabel: '19:00',
        caption: '夕阳剧场',
        aspectHint: 'landscape',
        focusX: 0.25,
        focusY: -0.2,
      );
      final album = library.createAlbum(title: '夕阳影院', initialPhotos: <PhotoItem>[photo]);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: MemoryPlayerPage(
            album: album,
            store: interactions,
            libraryStore: library,
          ),
        ),
      );
      await _pumpFrames(tester, 260);

      expect(colorModeCalls, contains('hdr'));
      expect(find.byKey(const Key('theater_orientation_lock_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('theater_orientation_lock_btn')));
      await _pumpFrames(tester, 180);
      expect(ViewerDisplayController.orientationLockMode.isLocked, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester, 120);
      expect(colorModeCalls.last, 'default');
    });
  });

  group('5. 时光幕布 & 双图对比：横屏方向锁 + 二代撤销 GlassToast', () {
    testWidgets('TimeCurtainComparePage 与 PhotoComparePage 方向锁、HDR 及二代撤销闭环', (
      tester,
    ) async {
      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      addTearDown(library.dispose);
      await library.load();

      final photoA = PhotoItem(
        id: 'cmp_a',
        assetPath: imgA,
        timeLabel: '10:00',
        dateLabel: '2024.05.20',
        caption: '去年同框',
        aspectHint: 'portrait',
      );
      final photoB = PhotoItem(
        id: 'cmp_b',
        assetPath: imgB,
        timeLabel: '10:05',
        dateLabel: '2025.05.20',
        caption: '今年同框',
        aspectHint: 'portrait',
      );
      final album = library.createAlbum(
        title: '双图测试',
        initialPhotos: <PhotoItem>[photoA, photoB],
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        photo: photoA,
      );

      // 5.1 时间幕布对比方向锁
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: TimeCurtainComparePage(
            theme: theme,
            currentPhoto: photoB,
            originPhoto: photoA,
          ),
        ),
      );
      await _pumpFrames(tester, 220);
      expect(find.byKey(const Key('time_curtain_orientation_lock_btn')), findsOneWidget);
      expect(ViewerDisplayController.currentColorMode, 'hdr');

      final interactions = MemoryInteractionStore();
      addTearDown(interactions.dispose);
      await interactions.load();

      // 5.2 双图对比方向锁 + 二代撤销 GlassToast
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: PhotoComparePage(
            photoA: photoA,
            photoB: photoB,
            libraryStore: library,
            interactionStore: interactions,
            albumId: album.albumId,
          ),
        ),
      );
      await _pumpFrames(tester, 220);
      expect(find.byKey(const Key('compare_orientation_lock_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('compare_eliminate_a_btn')));
      await _pumpFrames(tester, 260);
      expect(find.byKey(const Key('trash_undo_snackbar')), findsOneWidget);
      expect(find.byKey(const Key('trash_undo_action_btn')), findsOneWidget);
      expect(library.albumById(album.albumId)!.photos, hasLength(1));

      await tester.tap(find.byKey(const Key('trash_undo_action_btn')));
      await _pumpFrames(tester, 260);
      expect(library.albumById(album.albumId)!.photos, hasLength(2));
    });
  });

  group('6. 创作工坊手感精修：相机焦段/EV/快门闪白/水平磁吸 & 拼图缩放/磁吸/互换', () {
    testWidgets('TimeFrameCameraPage 0.5x/1x/2x 焦段刻度、对焦环 EV 滑杆与水平仪磁吸震动', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final cameraCalls = <MethodCall>[];
      final hapticsCalls = <String>[];
      messenger.setMockMethodCallHandler(_hapticsChannel, (call) async {
        final cue = (call.arguments as Map?)?['cue']?.toString() ?? '';
        hapticsCalls.add(cue);
        return true;
      });
      messenger.setMockMethodCallHandler(_cameraChannel, (call) async {
        cameraCalls.add(call);
        switch (call.method) {
          case 'checkPermission':
          case 'requestPermission':
            return <String, Object?>{'granted': true, 'permanentlyDenied': false};
          case 'openCamera':
            return <String, Object?>{
              'textureId': 77,
              'previewWidth': 1080,
              'previewHeight': 1440,
              'rotationDegrees': 0,
              'isFrontMirror': false,
              'minZoom': 0.5,
              'maxZoom': 4.0,
              'hasFlash': true,
            };
          case 'getCameraCapabilities':
            return <String, Object?>{
              'ok': true,
              'minZoom': 0.5,
              'maxZoom': 4.0,
              'zoomRatio': 1.0,
              'exposureSupported': true,
              'minEv': -2.0,
              'maxEv': 2.0,
              'ev': 0.0,
            };
          case 'setZoomRatio':
            return <String, Object?>{
              'ok': true,
              'zoomRatio': (call.arguments as Map)['ratio'],
              'minZoom': 0.5,
              'maxZoom': 4.0,
            };
          case 'setExposureCompensation':
            return <String, Object?>{
              'ok': true,
              'ev': (call.arguments as Map)['ev'],
              'minEv': -2.0,
              'maxEv': 2.0,
            };
          case 'focusAt':
          case 'closeCamera':
            return true;
          default:
            return true;
        }
      });
      messenger.setMockStreamHandler(
        _cameraEventsChannel,
        MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
      );
      messenger.setMockStreamHandler(
        _tiltChannel,
        MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
      );

      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      addTearDown(library.dispose);
      await library.load();
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: TimeFrameCameraPage(
            theme: theme,
            libraryStore: library,
            cameraService: OverlayCameraService.instance,
          ),
        ),
      );
      await _pumpFrames(tester, 360);

      // 1. 0.5x / 1x / 2x 快捷焦段刻度条存在，点切 0.5x 与 2.0x 下发 setZoomRatio
      expect(find.byKey(const Key('camera_zoom_preset_bar')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('camera_zoom_preset_0.5')));
      await _pumpFrames(tester, 140);
      await tester.tap(find.byKey(const ValueKey<String>('camera_zoom_preset_2.0')));
      await _pumpFrames(tester, 180);
      expect(
        cameraCalls.any(
          (c) =>
              c.method == 'setZoomRatio' &&
              ((c.arguments as Map)['ratio'] as num).toDouble() == 0.5,
        ),
        isTrue,
      );
      expect(
        cameraCalls.any(
          (c) =>
              c.method == 'setZoomRatio' &&
              ((c.arguments as Map)['ratio'] as num).toDouble() == 2.0,
        ),
        isTrue,
      );

      // 2. 点击预览画面中心呼出对焦环与紧邻的曝光 EV 滑杆，并上下滑动调整 EV
      await tester.tapAt(const Offset(195, 360));
      await _pumpFrames(tester, 160);
      expect(find.byKey(const Key('camera_focus_ring')), findsOneWidget);
      expect(find.byKey(const Key('camera_ev_slider_track')), findsOneWidget);

      await tester.drag(
        find.byKey(const Key('camera_ev_slider_track')),
        const Offset(0, -40),
      );
      await _pumpFrames(tester, 180);
      expect(
        cameraCalls.any((c) => c.method == 'setExposureCompensation'),
        isTrue,
      );

      // 3. 水平仪由倾斜归零 -> 触发 magnetic_snap 磁吸震动
      TiltSensorService.instance.tilt.value = const Offset(0.5, 0.0);
      await _pumpFrames(tester, 60);
      TiltSensorService.instance.tilt.value = Offset.zero;
      await _pumpFrames(tester, 60);
      expect(hapticsCalls, contains('magnetic_snap'));
    });

    test('CollageSlotTransform.applyMagneticSnap 居中吸附与参考线计算精确无误', () {
      final snapped = CollageSlotTransform.applyMagneticSnap(
        const Offset(3.2, -4.1),
      );
      expect(snapped.offset, Offset.zero);
      expect(snapped.snappedX, isTrue);
      expect(snapped.snappedY, isTrue);

      final free = CollageSlotTransform.applyMagneticSnap(
        const Offset(24.0, -18.5),
      );
      expect(free.offset, const Offset(24.0, -18.5));
      expect(free.snappedX, isFalse);
      expect(free.snappedY, isFalse);
    });

    testWidgets('EditorialCollageStudioPage 分格默认人脸锚点对齐、缩放与长按两格拖拽互换位置', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      addTearDown(library.dispose);
      await library.load();

      final photoA = PhotoItem(
        id: 'col_a',
        assetPath: imgA,
        timeLabel: '10:00',
        caption: '左格笑脸',
        aspectHint: 'portrait',
        focusX: 0.4,
        focusY: -0.35,
      );
      final photoB = PhotoItem(
        id: 'col_b',
        assetPath: imgB,
        timeLabel: '11:00',
        caption: '右格笑脸',
        aspectHint: 'portrait',
        focusX: -0.3,
        focusY: -0.25,
      );
      final album = library.createAlbum(
        title: '拼图相册',
        initialPhotos: <PhotoItem>[photoA, photoB],
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        photo: photoA,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: EditorialCollageStudioPage(
            theme: theme,
            libraryStore: library,
            initialTemplate: CollageTemplateKind.editorialSpread,
            initialEntries: <LibraryPhotoEntry>[
              LibraryPhotoEntry(album: album, photo: photoA),
              LibraryPhotoEntry(album: album, photo: photoB),
            ],
          ),
        ),
      );
      await _pumpFrames(tester, 260);

      final slot0Finder = find.byKey(const ValueKey<String>('collage_slot_0'));
      final slot1Finder = find.byKey(const ValueKey<String>('collage_slot_1'));
      expect(slot0Finder, findsOneWidget);
      expect(slot1Finder, findsOneWidget);

      // 校验默认使用 photo.smartAlignment 对齐防裁脸
      final imgInSlot0 = tester.widget<Image>(
        find.descendant(of: slot0Finder, matching: find.byType(Image)).first,
      );
      expect(imgInSlot0.alignment, photoA.smartAlignment);
      final initialSlot0Provider = imgInSlot0.image;

      // 长按格 0 拖拽到格 1 触发位置互换
      final fromCenter = tester.getCenter(slot0Finder);
      final toCenter = tester.getCenter(slot1Finder);
      final gesture = await tester.startGesture(fromCenter);
      await tester.pump(const Duration(milliseconds: 620));
      await gesture.moveTo(toCenter);
      await tester.pump(const Duration(milliseconds: 120));
      await gesture.up();
      await _pumpFrames(tester, 260);

      final swappedSlot1Img = tester.widget<Image>(
        find.descendant(of: slot1Finder, matching: find.byType(Image)).first,
      );
      expect(swappedSlot1Img.image, initialSlot0Provider);
    });
  });

  group('7. 320x568 @ 1.5x 极窄大字双主题零溢出压测', () {
    testWidgets('PhotoViewerPage 与 PostcardExportSheet 在 320x568 @ 1.5x 下 0 FlutterError', (
      tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = prevOnError);

      final library = AlbumLibraryStore(extractPalette: (p) async => _stubPalette(p));
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();
      interactions.markFlipDiscovered();

      final photo1 = PhotoItem(
        id: 'narrow_1',
        assetPath: imgA,
        timeLabel: '20:45',
        dateLabel: '2025.05.20',
        caption: '超长浪漫标题验证极窄大字屏幕绝不溢出一像素',
        location: '杭州 · 西湖苏堤春晓长桥畔',
        aspectHint: 'portrait',
      );
      final photo2 = PhotoItem(
        id: 'narrow_2',
        assetPath: imgB,
        timeLabel: '21:10',
        caption: '第二张图',
        aspectHint: 'portrait',
      );
      final album = library.createAlbum(
        title: '窄屏测试',
        initialPhotos: <PhotoItem>[photo1, photo2],
      );

      for (final themeId in const <GalleryThemeId>[
        GalleryThemeId.warmPaper,
        GalleryThemeId.eveningCinema,
      ]) {
        library.setGalleryTheme(themeId);
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              devicePixelRatio: 1.0,
              textScaler: TextScaler.linear(1.5),
            ),
            child: MaterialApp(
              theme: AppTheme.buildTheme(),
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  textScaler: const TextScaler.linear(1.5),
                ),
                child: child ?? const SizedBox.shrink(),
              ),
              home: PhotoViewerPage(
                entries: <LibraryPhotoEntry>[
                  LibraryPhotoEntry(album: album, photo: photo1),
                  LibraryPhotoEntry(album: album, photo: photo2),
                ],
                initialIndex: 0,
                interactionStore: interactions,
                libraryStore: library,
                thumbnailProviders: const <String, ImageProvider>{},
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 220);

        // 也渲染明信片导出预览卡验证 320x568 @ 1.5x 零溢出
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: themeId,
          photo: photo1,
        );
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              devicePixelRatio: 1.0,
              textScaler: TextScaler.linear(1.5),
            ),
            child: MaterialApp(
              theme: AppTheme.buildTheme(),
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  textScaler: const TextScaler.linear(1.5),
                ),
                child: child ?? const SizedBox.shrink(),
              ),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: ElevatedButton(
                      onPressed: () => showPostcardExportSheet(
                        ctx,
                        entry: LibraryPhotoEntry(album: album, photo: photo1),
                        libraryStore: library,
                        interactionStore: interactions,
                        theme: theme,
                      ),
                      child: const Text('导出明信片'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 120);
        await tester.tap(find.text('导出明信片'));
        await _pumpFrames(tester, 260);
        // 清理当轮打开的弹窗，避免遮挡下一轮主题按钮
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }

      expect(
        errors,
        isEmpty,
        reason: '320x568 @ 1.5x 发现布局或框架异常:\n${errors.join('\n')}',
      );
      expect(tester.takeException(), isNull);
    });
  });
}
