import 'dart:async';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const List<int> _kTinyPng = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

PhotoItem _stillPhoto(String id, String path) => PhotoItem(
  id: id,
  assetPath: path,
  aspectHint: 'square',
  caption: '静帧 $id',
  location: '大理',
  dateLabel: '2026.05.20',
  timeLabel: '16:00',
);

PhotoItem _livePhoto(String id, String imgPath, String videoPath) => PhotoItem(
  id: id,
  assetPath: imgPath,
  aspectHint: 'portrait',
  caption: '实况 $id',
  location: '厦门',
  dateLabel: '2026.05.20',
  timeLabel: '17:00',
  mediaType: PhotoMediaType.motionPhoto.storageValue,
  motionVideoPath: videoPath,
  hasMotionAudio: true,
  motionDurationMs: 1800,
  motionWidth: 1080,
  motionHeight: 1440,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const hapticsChannel = MethodChannel('couple_photo_prototype/haptics');
  const soundChannel = MethodChannel('couple_photo_prototype/sound');
  const mediaChannel = MethodChannel('couple_photo_prototype/media');
  const systemUxChannel = MethodChannel('couple_photo_prototype/system_ux');
  const wakelockChannel = MethodChannel('couple_photo_prototype/wakelock');
  const motionChannel = MethodChannel('couple_photo_prototype/motion_player');
  const motionEventsChannel = EventChannel(
    'couple_photo_prototype/motion_player_events',
  );
  const tiltChannel = EventChannel('couple_photo_prototype/tilt');

  late Directory tempDir;
  late String imgPath;
  late String videoPathA;
  late String videoPathB;
  late Map<String, String> storageMap;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('v123_agy_p3c_');
    final imgFile = File('${tempDir.path}${Platform.pathSeparator}cover.png')
      ..writeAsBytesSync(_kTinyPng, flush: true);
    final vidA = File('${tempDir.path}${Platform.pathSeparator}live_a.mp4')
      ..writeAsBytesSync(const <int>[0, 0, 0, 1], flush: true);
    final vidB = File('${tempDir.path}${Platform.pathSeparator}live_b.mp4')
      ..writeAsBytesSync(const <int>[0, 0, 0, 2], flush: true);
    imgPath = imgFile.path;
    videoPathA = vidA.path;
    videoPathB = vidB.path;
  });

  tearDownAll(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    storageMap = <String, String>{};
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'read':
          return storageMap[(call.arguments as Map?)?['key']?.toString() ?? ''];
        case 'write':
          final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
          final key = args['key']?.toString() ?? '';
          if (key.isNotEmpty) storageMap[key] = args['value']?.toString() ?? '';
          return true;
        case 'delete':
          storageMap.remove((call.arguments as Map?)?['key']?.toString() ?? '');
          return true;
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(mediaChannel, (_) async => null);
    messenger.setMockMethodCallHandler(systemUxChannel, (_) async => null);
    messenger.setMockMethodCallHandler(wakelockChannel, (_) async => null);
    messenger.setMockStreamHandler(
      tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      motionEventsChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(hapticsChannel, null);
    messenger.setMockMethodCallHandler(soundChannel, null);
    messenger.setMockMethodCallHandler(mediaChannel, null);
    messenger.setMockMethodCallHandler(systemUxChannel, null);
    messenger.setMockMethodCallHandler(wakelockChannel, null);
    messenger.setMockMethodCallHandler(motionChannel, null);
    messenger.setMockStreamHandler(motionEventsChannel, null);
    messenger.setMockStreamHandler(tiltChannel, null);
  });

  group('O-30: 双击落点放大、靠边偏移限制、再次双击复位与快速换图兼容', () {
    test('clampDoubleTapFocalPoint 内部坐标不做二次换算，越界点击安全夹紧边界', () {
      const rect = Rect.fromLTRB(20, 100, 370, 620);
      // 内部点击原样保留
      expect(
        PhotoViewerPage.clampDoubleTapFocalPoint(const Offset(180, 260), rect),
        equals(const Offset(180, 260)),
      );
      // 靠边越界（左上黑边 / 右下黑边）被夹紧至图片矩形边缘
      expect(
        PhotoViewerPage.clampDoubleTapFocalPoint(const Offset(2, 10), rect),
        equals(const Offset(20, 100)),
      );
      expect(
        PhotoViewerPage.clampDoubleTapFocalPoint(const Offset(389, 830), rect),
        equals(const Offset(370, 620)),
      );
    });

    testWidgets('靠边双击放大并再次双击彻底归零复位；双击动画途中快速换图不污染新页', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final photos = <PhotoItem>[
        _stillPhoto('z1', imgPath),
        _stillPhoto('z2', imgPath),
      ];
      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final album = lib.createAlbum(
        title: '双击缩放测试',
        category: '日常',
        initialPhotos: photos,
      );
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);
      final entries = photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: entries,
            initialIndex: 0,
            interactionStore: mem,
            libraryStore: lib,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      // 等待 FileImage 真实解码完成，挂载 ExtendedImageGesture
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();

      final extImgFinder = find.byType(ExtendedImage);
      expect(extImgFinder, findsOneWidget);
      final gestureStateFinder = find.byType(ExtendedImageGesture);
      expect(gestureStateFinder, findsOneWidget);
      final gestureState = tester.state<ExtendedImageGestureState>(
        gestureStateFinder,
      );
      expect(gestureState.gestureDetails?.totalScale ?? 1.0, closeTo(1.0, 0.05));

      // 1) 在右侧靠边区域双击放大
      const edgePoint = Offset(380, 420);
      await tester.tapAt(edgePoint);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(edgePoint);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }

      final zoomedScale = gestureState.gestureDetails?.totalScale ?? 1.0;
      expect(zoomedScale, greaterThan(2.0));

      // 2) 再次双击复位，scale 回到 1.0 且 offset 彻底归零
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tapAt(edgePoint);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(edgePoint);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }

      expect(gestureState.gestureDetails?.totalScale ?? 1.0, closeTo(1.0, 0.02));
      expect(
        gestureState.gestureDetails?.offset ?? Offset.zero,
        equals(Offset.zero),
      );

      // 3) 再次双击放大途中立即快速切页 -> 新页保持 1.0x 且不抛异常
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tapAt(const Offset(195, 420));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 420));
      await tester.pump(const Duration(milliseconds: 32));
      final pageController = tester
          .widget<ExtendedImageGesturePageView>(
            find.byType(ExtendedImageGesturePageView),
          )
          .controller;
      pageController.jumpToPage(1);
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }

      final nextGestureStateFinder = find.byType(ExtendedImageGesture);
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await tester.pump();
      if (nextGestureStateFinder.evaluate().isNotEmpty) {
        final nextGestureState = tester.state<ExtendedImageGestureState>(
          nextGestureStateFinder.first,
        );
        expect(
          nextGestureState.gestureDetails?.totalScale ?? 1.0,
          closeTo(1.0, 0.05),
        );
      }
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('O-34: 实况图保留静态封面至首帧、切换丢弃迟到回调不串音不闪黑', () {
    testWidgets('350ms 停稳静音预览在首帧前不挂载纹理；切图后丢弃旧图迟到 prepare/firstFrame 并释放', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      MockStreamHandlerEventSink? eventSink;
      messenger.setMockStreamHandler(
        motionEventsChannel,
        MockStreamHandler.inline(
          onListen: (_, sink) {
            eventSink = sink;
          },
          onCancel: (_) {
            eventSink = null;
          },
        ),
      );

      final prepareCalls = <Map<Object?, Object?>>[];
      final pausedTextures = <int>[];
      final disposedTextures = <int?>[];
      Completer<Map<String, Object?>>? pendingPrepareA;
      var nextTextureId = 100;

      messenger.setMockMethodCallHandler(motionChannel, (call) async {
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        switch (call.method) {
          case 'prepare':
            prepareCalls.add(args);
            final path = args['path']?.toString() ?? '';
            if (path == videoPathA && pendingPrepareA != null) {
              return pendingPrepareA.future;
            }
            final tid = ++nextTextureId;
            return <String, Object?>{
              'textureId': tid,
              'width': 1080,
              'height': 1440,
              'durationMs': 1800,
            };
          case 'play':
            return true;
          case 'pause':
            final tid = args['textureId'] as int?;
            if (tid != null) pausedTextures.add(tid);
            return true;
          case 'dispose':
            disposedTextures.add(args['textureId'] as int?);
            return true;
          default:
            return null;
        }
      });

      final photos = <PhotoItem>[
        _livePhoto('live_a', imgPath, videoPathA),
        _livePhoto('live_b', imgPath, videoPathB),
      ];
      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final album = lib.createAlbum(
        title: '实况测试相册',
        category: '日常',
        initialPhotos: photos,
      );
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);
      final entries = photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);

      pendingPrepareA = Completer<Map<String, Object?>>();

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: entries,
            initialIndex: 0,
            interactionStore: mem,
            libraryStore: lib,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      // 刚入场未满 350ms：不启动播放，静态封面可见、无 Texture
      await tester.pump(const Duration(milliseconds: 200));
      expect(prepareCalls, isEmpty);
      expect(find.byType(Texture), findsNothing);

      // 停稳超过 350ms -> 触发静音预览 prepare（muted == true）
      await tester.pump(const Duration(milliseconds: 250));
      expect(prepareCalls.length, equals(1));
      expect(prepareCalls.first['muted'], isTrue);
      expect(find.byType(Texture), findsNothing);

      // 在 live_a 的 prepare 返回前，用户立刻滑到 live_b
      final pageController = tester
          .widget<ExtendedImageGesturePageView>(
            find.byType(ExtendedImageGesturePageView),
          )
          .controller;
      pageController.jumpToPage(1);
      await tester.pump();

      // 此时 live_a 迟到的 prepare 返回了 textureId=101 -> 必须立即 pause + dispose，绝不挂载到 live_b！
      pendingPrepareA.complete(<String, Object?>{
        'textureId': 101,
        'width': 1080,
        'height': 1440,
        'durationMs': 1800,
      });
      await tester.pump();
      expect(pausedTextures, contains(101));
      expect(disposedTextures, contains(101));
      expect(find.byType(Texture), findsNothing);

      // live_a 迟到的 first_frame 事件也必须被丢弃
      eventSink?.success(<String, Object?>{
        'type': 'first_frame',
        'textureId': 101,
        'width': 1080,
        'height': 1440,
      });
      await tester.pump();
      expect(find.byType(Texture), findsNothing);

      // live_b 停稳 350ms 后准备就绪，收到首帧前仍无 Texture（保留静态封面不闪黑）
      await tester.pump(const Duration(milliseconds: 420));
      expect(prepareCalls.length, greaterThanOrEqualTo(2));
      expect(prepareCalls.last['path'], equals(videoPathB));
      expect(prepareCalls.last['muted'], isTrue);
      expect(find.byType(Texture), findsNothing);

      // 只有真正收到 live_b 对应 textureId(101+) 的 first_frame 后才挂载 Texture
      final liveBTextureId = nextTextureId;
      eventSink?.success(<String, Object?>{
        'type': 'first_frame',
        'textureId': liveBTextureId,
        'width': 1080,
        'height': 1440,
      });
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(Texture), findsOneWidget);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, liveBTextureId);

      // 长按实况图请求原声单次播放（muted == false）
      final gesture = await tester.startGesture(const Offset(195, 420));
      await tester.pump(const Duration(milliseconds: 650));
      await gesture.up();
      await tester.pump();
      expect(prepareCalls.last['muted'], isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 300));
    });
  });
}
