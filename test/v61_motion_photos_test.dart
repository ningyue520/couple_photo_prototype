import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/motion_moments_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/motion_player_service.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/photo_warmup_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:couple_photo_prototype/widgets/photo_zoom_route.dart';
import 'package:couple_photo_prototype/widgets/postcard_export_sheet.dart';
import 'package:extended_image/extended_image.dart';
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

/// 合法 2 帧 1x1 动画 GIF89a 字节（Frame 1 红，Frame 2 蓝，循环播放）。
final Uint8List kAnimated2FrameGifBytes = Uint8List.fromList(<int>[
  // Header: GIF89a
  0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
  // Logical Screen Descriptor: 1x1, GCT=1 (2 colors), bg=0, aspect=0
  0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00,
  // Global Color Table: color 0 = red, color 1 = blue
  0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF,
  // Application Extension: NETSCAPE2.0 loop forever
  0x21, 0xFF, 0x0B,
  0x4E, 0x45, 0x54, 0x53, 0x43, 0x41, 0x50, 0x45, 0x32, 0x2E, 0x30,
  0x03, 0x01, 0x00, 0x00, 0x00,
  // Frame 1 GCE (delay 100ms)
  0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
  // Frame 1 Image Descriptor (1x1)
  0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  // LZW min code size = 2; codes: Clear(4), Color(0), EOI(5) -> 0x44, 0x01
  0x02, 0x02, 0x44, 0x01, 0x00,
  // Frame 2 GCE (delay 100ms)
  0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
  // Frame 2 Image Descriptor (1x1)
  0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  // LZW min code size = 2; codes: Clear(4), Color(1), EOI(5) -> 0x4C, 0x01
  0x02, 0x02, 0x4C, 0x01, 0x00,
  // Trailer
  0x3B,
]);

Future<String> _writeTempAnimatedGif(
  Directory dir, {
  String fileName = 'animated_sample.gif',
}) async {
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(kAnimated2FrameGifBytes, flush: true);
  return file.path;
}

Future<String> _writeSolidPng(
  Directory dir, {
  String fileName = 'solid.png',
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
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
  return file.path;
}

ExtractedPhotoPalette _stubPalette(String _) => const ExtractedPhotoPalette(
  primaryHex: '#232F40',
  secondaryHex: '#282336',
  highlightHex: '#B9CCE3',
  isLight: false,
);

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 450]) async {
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

  setUp(() {
    PhotoImageProviders.clearProviderCache();
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  tearDown(() {
    PhotoImageProviders.clearProviderCache();
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_wakelockChannel, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, null);
    messenger.setMockStreamHandler(_motionPlayerEventChannel, null);
  });

  group('1. 旧 JSON 兼容与 V6.1 动态字段及静音偏好持久化', () {
    test('V3-V6.0 旧 JSON 零报错加载，V6.1 四字段与 motionSoundEnabled 读写一致', () async {
      final legacyPayload = <String, dynamic>{
        'schemaVersion': 2,
        'coupleLabel': '小满 & 阿泽',
        'albums': <Map<String, dynamic>>[
          <String, dynamic>{
            'albumId': 'legacy_v60',
            'title': '旧版相册',
            'date': '2025.05.20',
            'subtitle': '无动态字段',
            'coupleLabel': '小满 & 阿泽',
            'coverPhotoId': 'old_1',
            'closingLine': '旧回忆',
            'photos': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'old_1',
                'assetPath': '/private/user_photos/old_1.photo',
                'timeLabel': '10:00',
                'caption': '旧静态图',
                'aspectHint': 'portrait',
                'dateLabel': '2025.05.20',
                'createdAtMs': 1747706400000,
                'primaryAuraHex': '#232F40',
                'secondaryAuraHex': '#282336',
                'highlightAuraHex': '#B9CCE3',
                'isLightTone': false,
              },
            ],
          },
        ],
      };

      String? persistedLibraryJson = jsonEncode(legacyPayload);
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final args = call.arguments as Map?;
        if (call.method == 'read') {
          if (args?['fileName'] == 'library_state.json') {
            return persistedLibraryJson;
          }
          return null;
        }
        if (call.method == 'write') {
          if (args?['fileName'] == 'library_state.json') {
            persistedLibraryJson = args?['content'] as String?;
          }
          return true;
        }
        return null;
      });

      final store = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      addTearDown(store.dispose);
      await store.load();

      expect(store.motionSoundEnabled, isFalse);
      final oldPhoto = store.albumById('legacy_v60')!.photos.single;
      expect(oldPhoto.resolvedMediaType, PhotoMediaType.still);
      expect(oldPhoto.isMotion, isFalse);
      expect(oldPhoto.isLivePhoto, isFalse);
      expect(oldPhoto.isAnimatedImage, isFalse);
      expect(oldPhoto.motionBadgeLabel, isNull);
      expect(oldPhoto.hasLocalMotionVideo, isFalse);

      // 导入实况、多帧 GIF、多帧 WebP 与畸形字段容错记录
      final liveRecord = ImportedPhotoRecord.fromMap(<Object?, Object?>{
        'path': '/private/user_photos/op1.0.photo',
        'width': 1080,
        'height': 1440,
        'aspectHint': 'portrait',
        'dateLabel': '2026.12.01',
        'timeLabel': '14:20',
        'createdAtMs': 1796106000000,
        'mediaType': 'motion_photo',
        'motionVideoPath': '/private/user_photos/op1.0.motion.mp4',
        'motionDurationMs': 2350,
        'hasMotionAudio': true,
      }, operationId: 'op1', itemIndex: 0);
      final gifRecord = ImportedPhotoRecord.fromMap(<Object?, Object?>{
        'path': '/private/user_photos/op1.1.photo',
        'width': 800,
        'height': 800,
        'aspectHint': 'square',
        'dateLabel': '2026.12.02',
        'timeLabel': '15:10',
        'createdAtMs': 1796195400000,
        'mediaType': 'animated_gif',
        'motionDurationMs': -10, // 无效值应忽略
        'hasMotionAudio': 'not_a_bool', // 脏类型容错
      }, operationId: 'op1', itemIndex: 1);
      final webpRecord = ImportedPhotoRecord.fromMap(<Object?, Object?>{
        'path': '/private/user_photos/op1.2.photo',
        'width': 960,
        'height': 720,
        'aspectHint': 'landscape',
        'dateLabel': '2026.12.03',
        'timeLabel': '16:30',
        'createdAtMs': 1796286600000,
        'mediaType': 'animated_webp',
      }, operationId: 'op1', itemIndex: 2);

      await store.addPhotosToAlbum('legacy_v60', <ImportedPhotoRecord>[
        liveRecord,
        gifRecord,
        webpRecord,
      ]);
      expect(store.motionPhotoCount, 3);
      expect(store.toggleMotionSound(), isTrue);
      expect(store.motionSoundEnabled, isTrue);
      await store.flushChanges();

      // 重新初始化仓库验证完整落盘往返
      final reloaded = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      addTearDown(reloaded.dispose);
      await reloaded.load();

      expect(reloaded.motionSoundEnabled, isTrue);
      final photos = reloaded.albumById('legacy_v60')!.photos;
      expect(photos, hasLength(4));

      final reloadedLive = photos[1];
      expect(reloadedLive.resolvedMediaType, PhotoMediaType.motionPhoto);
      expect(reloadedLive.isMotion, isTrue);
      expect(reloadedLive.isLivePhoto, isTrue);
      expect(reloadedLive.motionBadgeLabel, 'LIVE');
      expect(reloadedLive.motionVideoPath, '/private/user_photos/op1.0.motion.mp4');
      expect(reloadedLive.motionDurationMs, 2350);
      expect(reloadedLive.hasMotionAudio, isTrue);
      expect(reloadedLive.hasLocalMotionVideo, isTrue);

      final reloadedGif = photos[2];
      expect(reloadedGif.resolvedMediaType, PhotoMediaType.animatedGif);
      expect(reloadedGif.isAnimatedImage, isTrue);
      expect(reloadedGif.motionBadgeLabel, 'GIF');
      expect(reloadedGif.motionDurationMs, isNull);
      expect(reloadedGif.hasMotionAudio, isNull);

      final reloadedWebp = photos[3];
      expect(reloadedWebp.resolvedMediaType, PhotoMediaType.animatedWebp);
      expect(reloadedWebp.isAnimatedImage, isTrue);
      expect(reloadedWebp.motionBadgeLabel, 'GIF');
    });
  });

  group('2. 伴生 .motion.mp4 删图联动清理与全局动态搜索', () {
    test('写失败保护：写盘失败不删伴生视频，恢复后重试才删除', () async {
      var allowWrite = false;
      final deletedPaths = <String>[];
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        if (call.method == 'write') return allowWrite;
        return null;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'deletePhotoFile') {
          deletedPaths.add((call.arguments as Map)['path'] as String);
          return true;
        }
        return true;
      });

      final store = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      addTearDown(store.dispose);
      await store.load(
        initialSeedAlbum: const AlbumModel(
          albumId: 'a_fail',
          title: '写失败保护相册',
          date: '2026.12.01',
          subtitle: '',
          coupleLabel: '我 & 你',
          coverPhotoId: 'p_live',
          closingLine: '',
          photos: <PhotoItem>[
            PhotoItem(
              id: 'p_live',
              assetPath: '/private/user_photos/fail_1.photo',
              timeLabel: '12:00',
              caption: '海浪实况',
              aspectHint: 'portrait',
              mediaType: 'motion_photo',
              motionVideoPath: '/private/user_photos/fail_1.motion.mp4',
              motionDurationMs: 1800,
              hasMotionAudio: true,
              isLightTone: false,
            ),
          ],
        ),
      );

      await expectLater(
        () => store.deletePhotos(albumId: 'a_fail', photoIds: const ['p_live']),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            isFalse,
          ),
        ),
      );
      expect(deletedPaths, isEmpty);

      // 恢复写盘能力并重试
      allowWrite = true;
      await store.retryPendingDeletion();
      expect(
        deletedPaths,
        containsAll(<String>[
          '/private/user_photos/fail_1.photo',
          '/private/user_photos/fail_1.motion.mp4',
        ]),
      );
    });

    test('跨相册共享同 motionVideoPath 保留至最后一个引用消失', () async {
      final deletedPaths = <String>[];
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'deletePhotoFile') {
          deletedPaths.add((call.arguments as Map)['path'] as String);
          return true;
        }
        return true;
      });

      const sharedMotion = '/private/user_photos/shared_01.motion.mp4';
      final store = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      addTearDown(store.dispose);
      await store.load();

      final albumA = store.createAlbum(
        title: '相册A',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'live_a',
            assetPath: '/private/user_photos/shared_a.photo',
            timeLabel: '10:00',
            caption: 'A的实况',
            aspectHint: 'portrait',
            mediaType: 'motion_photo',
            motionVideoPath: sharedMotion,
            isLightTone: false,
          ),
        ],
      );
      final albumB = store.createAlbum(
        title: '相册B',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'live_b',
            assetPath: '/private/user_photos/shared_b.photo',
            timeLabel: '10:01',
            caption: 'B的实况',
            aspectHint: 'portrait',
            mediaType: 'motion_photo',
            motionVideoPath: sharedMotion,
            isLightTone: false,
          ),
        ],
      );

      // 删除相册 A：独有原图被删，共享伴生视频必须保留
      await store.deleteAlbum(albumA.albumId);
      expect(deletedPaths, contains('/private/user_photos/shared_a.photo'));
      expect(deletedPaths, isNot(contains(sharedMotion)));
      expect(store.containsMediaPath(sharedMotion), isTrue);

      // 删除相册 B（最后引用）：共享伴生视频随即安全删除
      await store.deleteAlbum(albumB.albumId);
      expect(deletedPaths, contains('/private/user_photos/shared_b.photo'));
      expect(deletedPaths, contains(sharedMotion));
      expect(store.containsMediaPath(sharedMotion), isFalse);
    });

    test('全局搜索准确命中 实况 / LIVE / GIF / 动态 且具备英文词边界防误命中', () async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final store = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      addTearDown(store.dispose);
      await store.load();
      store.createAlbum(
        title: '混合相册',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 's_still',
            assetPath: '/private/user_photos/s1.photo',
            timeLabel: '09:00',
            caption: '静物咖啡',
            location: '书店',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
          PhotoItem(
            id: 's_live',
            assetPath: '/private/user_photos/s2.photo',
            timeLabel: '11:00',
            caption: '海风拂面',
            location: '海滩',
            aspectHint: 'portrait',
            mediaType: 'motion_photo',
            motionVideoPath: '/private/user_photos/s2.motion.mp4',
            isLightTone: false,
          ),
          PhotoItem(
            id: 's_gif',
            assetPath: '/private/user_photos/s3.photo',
            timeLabel: '13:00',
            caption: '烟花绽放',
            location: '江边',
            aspectHint: 'square',
            mediaType: 'animated_gif',
            isLightTone: false,
          ),
          PhotoItem(
            id: 's_webp',
            assetPath: '/private/user_photos/s4.photo',
            timeLabel: '15:00',
            caption: '小猫伸懒腰',
            location: '家里',
            aspectHint: 'square',
            mediaType: 'animated_webp',
            isLightTone: false,
          ),
        ],
      );

      final hitShiKuang = store.searchPhotos('实况');
      expect(hitShiKuang.map((r) => r.entry.photo.id), <String>['s_live']);
      expect(hitShiKuang.single.matchHint, '动态照片 · LIVE');

      final hitLive = store.searchPhotos('LIVE');
      expect(hitLive.map((r) => r.entry.photo.id), <String>['s_live']);

      final hitGif = store.searchPhotos('GIF');
      expect(
        hitGif.map((r) => r.entry.photo.id),
        unorderedEquals(<String>['s_gif', 's_webp']),
      );
      expect(hitGif.first.matchHint, '动态照片 · GIF');

      final hitDynamic = store.searchPhotos('动态');
      expect(
        hitDynamic.map((r) => r.entry.photo.id),
        unorderedEquals(<String>['s_live', 's_gif', 's_webp']),
      );

      // 英文词边界防误命中（olive / gifted 不应触发 live / gif）
      expect(store.searchPhotos('olive'), isEmpty);
      expect(store.searchPhotos('gifted'), isEmpty);
    });
  });

  group('3. FirstFrameImageProvider 与 stillForTier 单帧解码', () {
    testWidgets('对真实本地 PNG 与多帧 GIF 仅解码单帧、零异常', (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('v61_first_frame_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
      });

      final pngPath = (await tester.runAsync(
        () => _writeSolidPng(dir, fileName: 'local_still.png', width: 200, height: 100),
      ))!;
      final gifPath = (await tester.runAsync(
        () => _writeTempAnimatedGif(dir, fileName: 'multi_frame.gif'),
      ))!;

      // 验证多帧 GIF 本身确实包含 2 帧
      final rawFrameCount = (await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(
          await File(gifPath).readAsBytes(),
        );
        final count = codec.frameCount;
        codec.dispose();
        return count;
      }))!;
      expect(rawFrameCount, 2);

      // stillForTier 对动图返回 FirstFrameImageProvider，静态图保持 ResizeImage
      final gifProvider = PhotoImageProviders.stillForTier(
        gifPath,
        tier: PhotoDecodeTier.microGrid,
        logicalScreenWidth: 360,
        devicePixelRatio: 2,
        isAnimated: true,
      );
      final stillProvider = PhotoImageProviders.stillForTier(
        pngPath,
        tier: PhotoDecodeTier.microGrid,
        logicalScreenWidth: 360,
        devicePixelRatio: 2,
        isAnimated: false,
      );
      final fullStillProvider = PhotoImageProviders.stillFullScreen(
        gifPath,
        logicalScreenWidth: 360,
        devicePixelRatio: 2,
      );
      expect(gifProvider, isA<FirstFrameImageProvider>());
      expect(stillProvider, isA<ResizeImage>());
      expect(fullStillProvider, isA<FirstFrameImageProvider>());

      // 真实解码多帧 GIF：仅产生单帧回调（OneFrameImageStreamCompleter）
      var gifFrameCallbacks = 0;
      ImageInfo? decodedGif;
      await tester.runAsync(() async {
        final completer = Completer<ImageInfo>();
        final stream = gifProvider.resolve(ImageConfiguration.empty);
        late final ImageStreamListener listener;
        listener = ImageStreamListener(
          (info, _) {
            gifFrameCallbacks++;
            if (!completer.isCompleted) completer.complete(info);
          },
          onError: (e, st) {
            if (!completer.isCompleted) completer.completeError(e, st);
          },
        );
        stream.addListener(listener);
        decodedGif = await completer.future;
        await Future<void>.delayed(const Duration(milliseconds: 220));
        stream.removeListener(listener);
      });
      expect(gifFrameCallbacks, 1);
      expect(decodedGif!.image.width, 1);
      expect(decodedGif!.image.height, 1);
      decodedGif!.dispose();

      // 真实解码本地 PNG 且 targetWidth 限宽有效
      final pngFirstFrame = FirstFrameImageProvider(
        pngPath,
        targetWidth: 80,
        targetHeight: 160,
      );
      ImageInfo? decodedPng;
      await tester.runAsync(() async {
        final completer = Completer<ImageInfo>();
        final stream = pngFirstFrame.resolve(ImageConfiguration.empty);
        late final ImageStreamListener listener;
        listener = ImageStreamListener(
          (info, _) {
            stream.removeListener(listener);
            if (!completer.isCompleted) completer.complete(info);
          },
          onError: (e, st) {
            stream.removeListener(listener);
            if (!completer.isCompleted) completer.completeError(e, st);
          },
        );
        stream.addListener(listener);
        decodedPng = await completer.future;
      });
      expect(decodedPng!.image.width, 80);
      expect(decodedPng!.image.height, 40);
      decodedPng!.dispose();
    });

    testWidgets('首页封面、全局搜索结果与画册预热遇多帧 GIF 均锁定首帧静图', (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('v61_still_coverage_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final gifPath = (await tester.runAsync(
        () => _writeTempAnimatedGif(dir, fileName: 'cover_anim.gif'),
      ))!;

      final library = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();

      final album = library.createAlbum(
        title: '动图封面影集',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'gif_cover_1',
            assetPath: gifPath,
            timeLabel: '21:00',
            dateLabel: '2026.12.04',
            caption: '霓虹雨滴',
            aspectHint: 'square',
            mediaType: 'animated_gif',
            isLightTone: false,
          ),
        ],
      );
      library.clearRecentlyAddedMarkers();

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: <Widget>[
                  Expanded(
                    child: HomeShellPage(
                      libraryStore: library,
                      interactionStore: interactions,
                    ),
                  ),
                  TextButton(
                    onPressed: () => showMemorySearchSheet(
                      context,
                      libraryStore: library,
                      interactionStore: interactions,
                      theme: AdaptivePhotoTheme.fallbackDark,
                      onOpenAlbum: (_) {},
                      onOpenPhoto: (_, _) {},
                    ),
                    child: const Text('打开搜索验证'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 首页全部封面/回响/智能入口渲染的 GIF 图像必须均为 FirstFrameImageProvider
      final homeImages = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(homeImages, isNotEmpty);
      expect(
        homeImages.every((img) => img.image is FirstFrameImageProvider),
        isTrue,
      );

      // 校验 PhotoWarmupService.warmupEditorialBatch 对动图预热也走 FirstFrameImageProvider
      await tester.runAsync(() async {
        await PhotoWarmupService.warmupEditorialBatch(
          tester.element(find.text('打开搜索验证')),
          album,
        );
      });

      // 打开搜索并输入 GIF -> 搜索结果缩略图均锁定 FirstFrameImageProvider
      await tester.tap(find.text('打开搜索验证'));
      await _pumpFrames(tester, 350);
      await tester.enterText(find.byType(TextField), 'GIF');
      await _pumpFrames(tester, 300);
      expect(find.text('动态照片 · GIF'), findsOneWidget);
      final allImagesWithSearch =
          tester.widgetList<Image>(find.byType(Image)).toList();
      expect(
        allImagesWithSearch.every((img) => img.image is FirstFrameImageProvider),
        isTrue,
      );

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });

  group('4. TimelineFilter 5 项筛选与 360dp 大字体零溢出', () {
    testWidgets('5 项筛选准确生效，360dp + 1.4x 大字体零溢出', (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('v61_timeline_filter_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
      });

      final pngPath = (await tester.runAsync(
        () => writeTempTestPhoto(dir, fileName: 'still.png'),
      ))!;
      final gifPath = (await tester.runAsync(
        () => _writeTempAnimatedGif(dir, fileName: 'anim.gif'),
      ))!;

      final library = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();

      library.createAlbum(
        title: '四季相册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'tf_live',
            assetPath: pngPath,
            timeLabel: '10:00',
            dateLabel: '2026.12.01',
            caption: '实况海浪',
            aspectHint: 'portrait',
            initialHearts: 3,
            mediaType: 'motion_photo',
            motionVideoPath: '/private/user_photos/tf_live.motion.mp4',
            isLightTone: false,
          ),
          PhotoItem(
            id: 'tf_gif',
            assetPath: gifPath,
            timeLabel: '11:00',
            dateLabel: '2026.12.01',
            caption: '动图烟花',
            aspectHint: 'square',
            initialHearts: 1,
            mediaType: 'animated_gif',
            isLightTone: false,
          ),
          PhotoItem(
            id: 'tf_still_whisper',
            assetPath: pngPath,
            timeLabel: '12:00',
            dateLabel: '2026.12.01',
            caption: '静帧咖啡',
            aspectHint: 'landscape',
            initialHearts: 1,
            presetWhispers: const <WhisperNote>[
              WhisperNote(author: '我', text: '很好喝', timeLabel: '12:05'),
            ],
            isLightTone: false,
          ),
        ],
      );
      library.clearRecentlyAddedMarkers();

      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              textScaler: TextScaler.linear(1.4),
            ),
            child: HomeShellPage(
              libraryStore: library,
              interactionStore: interactions,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 切到「全部时光」Tab（底部 Dock 按钮为「照片」）
      await tester.tap(find.text('照片'));
      await _pumpFrames(tester, 400);
      expect(find.text('共 3 帧温柔瞬间'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('motion_badge_tf_live')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('motion_badge_tf_gif')), findsOneWidget);

      // 动态照片（2 张）
      await tester.tap(find.byKey(const Key('timeline_filter_motion')));
      await _pumpFrames(tester, 300);
      expect(find.text('共 2 帧温柔瞬间'), findsOneWidget);

      // 静态照片（1 张）
      await tester.tap(find.byKey(const Key('timeline_filter_still')));
      await _pumpFrames(tester, 300);
      expect(find.text('共 1 帧温柔瞬间'), findsOneWidget);

      // 心动精选（totalHearts >= 2 -> 1 张）
      await tester.ensureVisible(find.byKey(const Key('timeline_filter_hearts')));
      await tester.tap(find.byKey(const Key('timeline_filter_hearts')));
      await _pumpFrames(tester, 300);
      expect(find.text('共 1 帧温柔瞬间'), findsOneWidget);

      // 有悄悄话（1 张）
      await tester.ensureVisible(find.byKey(const Key('timeline_filter_whispers')));
      await tester.tap(find.byKey(const Key('timeline_filter_whispers')));
      await _pumpFrames(tester, 300);
      expect(find.text('共 1 帧温柔瞬间'), findsOneWidget);

      // 回到全部（3 张）
      await tester.ensureVisible(find.byKey(const Key('timeline_filter_all')));
      await tester.tap(find.byKey(const Key('timeline_filter_all')));
      await _pumpFrames(tester, 300);
      expect(find.text('共 3 帧温柔瞬间'), findsOneWidget);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });

  group('5. 相册内页「仅看动态」切换与删末张动态图自动复位', () {
    testWidgets('纯静态相册隐藏，含动态显示，删最后一张动态自动切回全部', (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (_) async => true);

      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('v61_album_filter_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final pngPath = (await tester.runAsync(
        () => writeTempTestPhoto(dir, fileName: 'album_still.png'),
      ))!;

      final library = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();

      final staticAlbum = library.createAlbum(
        title: '纯静态影集',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'st_1',
            assetPath: pngPath,
            timeLabel: '09:00',
            caption: '纯静态图',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
        ],
      );
      final mixedAlbum = library.createAlbum(
        title: '动静混合影集',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'mx_still',
            assetPath: pngPath,
            timeLabel: '10:00',
            caption: '静帧风景',
            aspectHint: 'landscape',
            isLightTone: false,
          ),
          PhotoItem(
            id: 'mx_live',
            assetPath: pngPath,
            timeLabel: '10:30',
            caption: '唯一实况图',
            aspectHint: 'portrait',
            mediaType: 'motion_photo',
            motionVideoPath: '/private/user_photos/mx_live.motion.mp4',
            isLightTone: false,
          ),
        ],
      );

      // 1. 纯静态相册隐藏切换按钮
      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: staticAlbum.albumId,
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('album_motion_filter_toggle')), findsNothing);

      // 2. 含动态相册显示切换按钮并支持切到「动态 (1)」
      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: mixedAlbum.albumId,
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('album_motion_filter_toggle')), findsOneWidget);
      expect(find.text('动态 1'), findsOneWidget);
      expect(find.text('静帧风景'), findsOneWidget);

      await tester.tap(find.byKey(const Key('album_filter_motion')));
      await tester.pumpAndSettle();
      expect(find.text('1 帧动态'), findsOneWidget);
      expect(find.text('静帧风景'), findsNothing);
      expect(find.text('唯一实况图'), findsOneWidget);

      // 3. 删除最后一张动态照片，自动切回全部并隐藏开关
      await library.deletePhotos(
        albumId: mixedAlbum.albumId,
        photoIds: const <String>['mx_live'],
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('album_motion_filter_toggle')), findsNothing);
      expect(find.text('静帧风景'), findsOneWidget);
      expect(find.text('唯一实况图'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('6. 首页「动态瞬间」智能入口与 MotionMomentsPage', () {
    testWidgets('无动态图隐藏，有动态图显示，进入聚合页校验子筛选与剧场入口', (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('v61_motion_moments_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final pngPath = (await tester.runAsync(
        () => writeTempTestPhoto(dir, fileName: 'mm_still.png'),
      ))!;
      final gifPath = (await tester.runAsync(
        () => _writeTempAnimatedGif(dir, fileName: 'mm_anim.gif'),
      ))!;

      final library = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();

      final album = library.createAlbum(
        title: '日常相册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'mm_still_1',
            assetPath: pngPath,
            timeLabel: '08:00',
            caption: '普通静态图',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
        ],
      );
      library.clearRecentlyAddedMarkers();

      await tester.pumpWidget(
        MaterialApp(
          home: HomeShellPage(
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 无动态图时智能入口完全隐藏
      expect(find.byKey(const Key('home_motion_moments_entry')), findsNothing);

      // 新增 1 张实况 + 1 张动图后入口自动显现，且不污染分类栏
      library.addPhotoItemsToAlbum(album.albumId, <PhotoItem>[
        PhotoItem(
          id: 'mm_live_1',
          assetPath: pngPath,
          timeLabel: '14:00',
          dateLabel: '2026.12.03',
          caption: '实况微风',
          aspectHint: 'portrait',
          mediaType: 'motion_photo',
          motionVideoPath: '/private/user_photos/mm_live_1.motion.mp4',
          isLightTone: false,
        ),
        PhotoItem(
          id: 'mm_gif_1',
          assetPath: gifPath,
          timeLabel: '15:00',
          dateLabel: '2026.12.03',
          caption: '动图星火',
          aspectHint: 'square',
          mediaType: 'animated_gif',
          isLightTone: false,
        ),
      ]);
      await _pumpFrames(tester, 350);

      expect(library.categories, isNot(contains('动态瞬间')));
      // V8.0-M4：彻底移除首页相册顶部「动态瞬间」大横条，改由搜索页空态智能聚落首位承接
      expect(find.byKey(const Key('home_motion_moments_entry')), findsNothing);

      // 点搜索按钮 -> 空态智能聚落首位「动态瞬间」小封面卡 -> 点进 MotionMomentsPage
      await tester.tap(find.byIcon(Icons.search_rounded));
      await _pumpFrames(tester, 400);
      expect(find.byKey(const Key('search_vision_cluster_motion')), findsOneWidget);
      expect(find.text('动态瞬间'), findsOneWidget);
      await tester.tap(find.byKey(const Key('search_vision_cluster_motion')));
      await _pumpFrames(tester, 450);
      expect(find.byType(MotionMomentsPage), findsOneWidget);
      expect(find.text('全部动态 (2)'), findsOneWidget);
      expect(find.text('实况 LIVE (1)'), findsOneWidget);
      expect(find.text('动图 GIF (1)'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('motion_badge_mm_live_1')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('motion_badge_mm_gif_1')), findsOneWidget);

      final mode = find.byKey(const Key('motion_moments_live_mode'));
      await tester.tap(mode);
      await tester.pump();
      expect(find.text('实况：柔滑循环'), findsOneWidget);
      await tester.tap(mode);
      await tester.pump();
      expect(find.text('实况：单次原声'), findsOneWidget);

      // 子筛选：仅看实况 LIVE
      await tester.tap(find.byKey(const Key('motion_filter_live')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const ValueKey<String>('motion_badge_mm_live_1')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('motion_badge_mm_gif_1')), findsNothing);

      // 子筛选：仅看动图 GIF
      await tester.tap(find.byKey(const Key('motion_filter_animated')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const ValueKey<String>('motion_badge_mm_live_1')), findsNothing);
      expect(find.byKey(const ValueKey<String>('motion_badge_mm_gif_1')), findsOneWidget);

      // 切回全部动态并点击一键播放动态剧场
      await tester.tap(find.byKey(const Key('motion_filter_all')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('motion_moments_play_theater')), findsOneWidget);

      await tester.tap(find.byKey(const Key('motion_moments_play_theater')));
      await _pumpFrames(tester, 400);
      expect(find.byType(MemoryPlayerPage), findsOneWidget);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });

  group('7. PhotoViewerPage 动态照片播放、控制、手势隔离与转场/明信片静帧', () {
    testWidgets('实况停稳后静音播放，首帧显示，长按播放原声', (tester) async {
      final calls = <MethodCall>[];
      var nextTextureId = 100;
      MockStreamHandlerEventSink? eventSink;

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
        calls.add(call);
        if (call.method == 'prepare') {
          final tid = nextTextureId++;
          return <String, Object?>{
            'textureId': tid,
            'width': 1080,
            'height': 1440,
            'durationMs': 1800,
          };
        }
        return true;
      });
      messenger.setMockStreamHandler(
        _motionPlayerEventChannel,
        MockStreamHandler.inline(
          onListen: (_, sink) {
            eventSink = sink;
          },
          onCancel: (_) {
            eventSink = null;
          },
        ),
      );

      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('v61_viewer_live_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final imgPath = (await tester.runAsync(
        () => _writeSolidPng(dir, fileName: 'live_cover.png', width: 300, height: 400),
      ))!;

      final library = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();
      interactions.markFlipDiscovered();

      final livePhoto = PhotoItem(
        id: 'vl_1',
        assetPath: imgPath,
        timeLabel: '16:20',
        caption: '海风实况',
        aspectHint: 'portrait',
        mediaType: 'motion_photo',
        motionVideoPath: '/private/user_photos/vl_1.motion.mp4',
        motionDurationMs: 1800,
        hasMotionAudio: true,
        isLightTone: false,
      );
      final album = library.createAlbum(
        title: '实况看图测试',
        initialPhotos: <PhotoItem>[livePhoto],
      );
      final entries = <LibraryPhotoEntry>[
        LibraryPhotoEntry(album: album, photo: livePhoto),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: entries,
            initialIndex: 0,
            interactionStore: interactions,
            libraryStore: library,
            thumbnailProviders: <String, ImageProvider>{},
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final held = await tester.startGesture(const Offset(160, 280));
      await tester.pump(const Duration(milliseconds: 400));
      expect(calls.where((c) => c.method == 'prepare'), isEmpty);
      await held.cancel();
      await tester.pump(const Duration(milliseconds: 200));
      final brief = await tester.startGesture(const Offset(160, 280));
      await tester.pump(const Duration(milliseconds: 50));
      await brief.cancel();
      await tester.pump(const Duration(milliseconds: 349));
      expect(calls.where((c) => c.method == 'prepare'), isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();

      // Automatic previews are silent and start only after the viewer settles.
      final prepareCall = calls.firstWhere((c) => c.method == 'prepare');
      expect((prepareCall.arguments as Map)['path'], '/private/user_photos/vl_1.motion.mp4');
      expect((prepareCall.arguments as Map)['muted'], isTrue);
      expect((prepareCall.arguments as Map)['looping'], isFalse);
      expect(find.byKey(const Key('viewer_motion_toggle_btn')), findsNothing);
      expect(find.byKey(const Key('viewer_motion_sound_btn')), findsNothing);
      expect(
        calls.any((c) => c.method == 'play' && (c.arguments as Map)['textureId'] == 100),
        isTrue,
      );

      // 收到 first_frame 前绝不挂载 Texture（零黑闪）
      expect(find.byType(Texture), findsNothing);

      // 派发 first_frame -> 挂载 Texture(100)
      eventSink!.success(<String, Object?>{
        'textureId': 100,
        'type': 'first_frame',
        'width': 1080,
        'height': 1440,
        'durationMs': 1800,
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(Texture), findsOneWidget);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 100);

      // The preview stops after 1.2 seconds even if the clip has not ended.
      await tester.pump(const Duration(milliseconds: 1050));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(Texture), findsNothing);
      expect(
        calls.any((c) => c.method == 'dispose' && (c.arguments as Map)['textureId'] == 100),
        isTrue,
      );

      // 长按画面触发重播（默认有声 muted: false），分配新纹理 101
      await tester.longPressAt(const Offset(200, 320));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final replayPrepare = calls.lastWhere((c) => c.method == 'prepare');
      expect((replayPrepare.arguments as Map)['muted'], isFalse);
      expect(
        calls.any((c) => c.method == 'play' && (c.arguments as Map)['textureId'] == 101),
        isTrue,
      );

      eventSink!.success(<String, Object?>{
        'textureId': 101,
        'type': 'first_frame',
        'width': 1080,
        'height': 1440,
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(Texture), findsOneWidget);

      // 派发 completed -> 平滑淡出并释放纹理 101
      eventSink!.success(<String, Object?>{
        'textureId': 101,
        'type': 'completed',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byType(Texture), findsNothing);
      expect(
        calls.any((c) => c.method == 'dispose' && (c.arguments as Map)['textureId'] == 101),
        isTrue,
      );

      final liveMode = find.byKey(const Key('viewer_live_mode'));
      expect(liveMode, findsOneWidget);
      await tester.tap(liveMode);
      await tester.pump();
      final loopPrepare = calls.lastWhere((c) => c.method == 'prepare');
      expect((loopPrepare.arguments as Map)['muted'], isTrue);
      expect((loopPrepare.arguments as Map)['looping'], isTrue);
      eventSink!.success({'textureId': 102, 'type': 'first_frame'});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 4999));
      expect(find.byType(Texture), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(calls.any((c) => c.method == 'pause' &&
          (c.arguments as Map)['textureId'] == 102), isTrue);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(Texture), findsNothing);
      expect(calls.any((c) => c.method == 'dispose' &&
          (c.arguments as Map)['textureId'] == 102), isTrue);

      await tester.tap(liveMode);
      await tester.pump();
      final singlePrepare = calls.lastWhere((c) => c.method == 'prepare');
      expect((singlePrepare.arguments as Map)['muted'], isFalse);
      expect((singlePrepare.arguments as Map)['looping'], isFalse);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets('放大至 2.0x 或翻面立即停播，长按仙女棒星轨仍正常加心动', (tester) async {
      final calls = <MethodCall>[];
      var nextTextureId = 200;
      MockStreamHandlerEventSink? eventSink;

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
        calls.add(call);
        if (call.method == 'prepare') {
          return <String, Object?>{
            'textureId': nextTextureId++,
            'width': 1080,
            'height': 1440,
            'durationMs': 2000,
          };
        }
        return true;
      });
      messenger.setMockStreamHandler(
        _motionPlayerEventChannel,
        MockStreamHandler.inline(
          onListen: (_, sink) {
            eventSink = sink;
          },
          onCancel: (_) {
            eventSink = null;
          },
        ),
      );

      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('v61_viewer_gestures_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final imgPath = (await tester.runAsync(
        () => _writeSolidPng(dir, fileName: 'gestures_live.png', width: 300, height: 400),
      ))!;

      final library = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();
      interactions.markFlipDiscovered();

      final livePhoto = PhotoItem(
        id: 'vg_1',
        assetPath: imgPath,
        timeLabel: '18:00',
        caption: '黄昏实况',
        aspectHint: 'portrait',
        mediaType: 'motion_photo',
        motionVideoPath: '/private/user_photos/vg_1.motion.mp4',
        motionDurationMs: 2000,
        hasMotionAudio: true,
        isLightTone: false,
      );
      final album = library.createAlbum(
        title: '手势隔离相册',
        initialPhotos: <PhotoItem>[livePhoto],
      );

      // 先在挂载 PhotoViewerPage 前预热图片至 ImageCache，确保首帧同步进入 LoadState.completed
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.runAsync(() async {
        final ctx = tester.element(find.byType(SizedBox));
        final media = MediaQuery.of(ctx);
        final provider = PhotoImageProviders.fullScreen(
          imgPath,
          logicalScreenWidth: media.size.width,
          devicePixelRatio: media.devicePixelRatio,
        );
        await precacheImage(provider, ctx);
      });

      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: <LibraryPhotoEntry>[
              LibraryPhotoEntry(album: album, photo: livePhoto),
            ],
            initialIndex: 0,
            interactionStore: interactions,
            libraryStore: library,
            thumbnailProviders: <String, ImageProvider>{},
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      eventSink!.success(<String, Object?>{
        'textureId': 200,
        'type': 'first_frame',
        'width': 1080,
        'height': 1440,
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      expect(find.byType(Texture), findsOneWidget);

      // 1. 放大至 2.0x 立即停止动态播放并销毁纹理
      final extImg = tester.widget<ExtendedImage>(find.byType(ExtendedImage));
      final gestureState =
          (extImg.extendedImageGestureKey!
                  as GlobalKey<ExtendedImageGestureState>)
              .currentState!;
      gestureState.handleDoubleTap(
        scale: 2.0,
        doubleTapPosition: const Offset(200, 300),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(gestureState.gestureDetails?.totalScale, greaterThan(1.04));
      expect(find.byType(Texture), findsNothing);
      expect(
        calls.any((c) => c.method == 'dispose' && (c.arguments as Map)['textureId'] == 200),
        isTrue,
      );

      // 恢复 1.0x 并通过长按画面重播（分配纹理 201）
      gestureState.reset();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.longPressAt(const Offset(200, 320));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      eventSink!.success(<String, Object?>{
        'textureId': 201,
        'type': 'first_frame',
        'width': 1080,
        'height': 1440,
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      expect(find.byType(Texture), findsOneWidget);

      // 2a. V11.5 默认 viewerDoubleTapZooms == true：双击实况画面触发 2.5x 缩放并停止实况释放纹理 201
      expect(library.viewerDoubleTapZooms, isTrue);
      await tester.tapAt(const Offset(200, 320));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(const Offset(200, 320));
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      final latestGestureState =
          (tester
                      .widget<ExtendedImage>(find.byType(ExtendedImage))
                      .extendedImageGestureKey!
                  as GlobalKey<ExtendedImageGestureState>)
              .currentState!;
      expect(
        latestGestureState.gestureDetails?.totalScale ?? 1.0,
        greaterThan(1.4),
      );
      expect(find.byType(Texture), findsNothing);
      expect(
        calls.any((c) => c.method == 'dispose' && (c.arguments as Map)['textureId'] == 201),
        isTrue,
      );

      // 再次双击复位 1.0x（等待弹簧落定），然后切换至关闭双击缩放模式并长按重播（分配纹理 202）
      await tester.tapAt(const Offset(200, 320));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(const Offset(200, 320));
      for (int i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(
        latestGestureState.gestureDetails?.totalScale ?? 1.0,
        closeTo(1.0, 0.05),
      );
      library.setViewerDoubleTapZooms(false);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.longPressAt(const Offset(200, 320));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      eventSink!.success(<String, Object?>{
        'textureId': 202,
        'type': 'first_frame',
        'width': 1080,
        'height': 1440,
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      expect(find.byType(Texture), findsOneWidget);

      // 2b. viewerDoubleTapZooms == false：双击画面触发心动点赞 +1 且不放大图片，不与 LIVE 冲突
      final heartsBefore = interactions.extraHeartsFor(livePhoto.id);
      await tester.tapAt(const Offset(200, 320));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(const Offset(200, 320));
      await tester.pump(const Duration(milliseconds: 180));
      expect(interactions.extraHeartsFor(livePhoto.id), greaterThan(heartsBefore));
      expect(
        latestGestureState.gestureDetails?.totalScale ?? 1.0,
        closeTo(1.0, 0.02),
      );

      // 3. 点击底部翻面进入 3D 背面 -> 立即停播并释放纹理 202
      await tester.tap(find.bySemanticsLabel('上滑翻面查看悄悄话'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Texture), findsNothing);
      expect(
        calls.any((c) => c.method == 'dispose' && (c.arguments as Map)['textureId'] == 202),
        isTrue,
      );

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets('异步准备完成后播放静音预览', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      final prepareCompleter = Completer<Map<String, Object?>>();

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
        calls.add(call);
        if (call.method == 'prepare') {
          return prepareCompleter.future;
        }
        return true;
      });
      messenger.setMockStreamHandler(
        _motionPlayerEventChannel,
        MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
      );

      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('v61_viewer_mute_race_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final imgPath = (await tester.runAsync(
        () => _writeSolidPng(dir, fileName: 'mute_race.png', width: 200, height: 300),
      ))!;

      final library = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();
      interactions.markFlipDiscovered();

      final livePhoto = PhotoItem(
        id: 'vmr_1',
        assetPath: imgPath,
        timeLabel: '17:00',
        caption: '竞态实况',
        aspectHint: 'portrait',
        mediaType: 'motion_photo',
        motionVideoPath: '/private/user_photos/vmr_1.motion.mp4',
        hasMotionAudio: true,
        isLightTone: false,
      );
      final album = library.createAlbum(
        title: '静音竞态测试',
        initialPhotos: <PhotoItem>[livePhoto],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: <LibraryPhotoEntry>[
              LibraryPhotoEntry(album: album, photo: livePhoto),
            ],
            initialIndex: 0,
            interactionStore: interactions,
            libraryStore: library,
            thumbnailProviders: <String, ImageProvider>{},
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // The pending automatic preview must remain muted.
      expect(calls.where((c) => c.method == 'prepare'), hasLength(1));
      expect((calls.first.arguments as Map)['muted'], isTrue);
      expect(find.byKey(const Key('viewer_motion_sound_btn')), findsNothing);

      // Touching while the native surface is still preparing invalidates it.
      final touching = await tester.startGesture(const Offset(160, 280));
      prepareCompleter.complete(<String, Object?>{
        'textureId': 300,
        'width': 1080,
        'height': 1440,
        'durationMs': 1500,
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        calls.any((c) => c.method == 'play' && (c.arguments as Map)['textureId'] == 300),
        isFalse,
      );
      await touching.cancel();
      await tester.pump(const Duration(milliseconds: 349));
      expect(calls.where((c) => c.method == 'prepare'), hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(calls.where((c) => c.method == 'prepare'), hasLength(2));

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets('disableAnimations (reduceMotion) 时不自动播放实况且 360dp 大字体顶栏零溢出', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
        calls.add(call);
        return true;
      });
      messenger.setMockStreamHandler(
        _motionPlayerEventChannel,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );

      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('v61_viewer_reduce_motion_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final imgPath = (await tester.runAsync(
        () => _writeSolidPng(dir, fileName: 'rm_live.png', width: 200, height: 300),
      ))!;

      final library = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();
      interactions.markFlipDiscovered();

      final photos = List<PhotoItem>.generate(
        105,
        (i) => PhotoItem(
          id: 'rm_$i',
          assetPath: imgPath,
          timeLabel: '12:00',
          caption: '无障碍实况 $i',
          aspectHint: 'portrait',
          mediaType: i == 99 ? 'motion_photo' : 'still',
          motionVideoPath:
              i == 99 ? '/private/user_photos/rm_99.motion.mp4' : null,
          hasMotionAudio: i == 99 ? true : null,
          isLightTone: false,
        ),
      );
      final album = library.createAlbum(
        title: '大字体无障碍测试',
        initialPhotos: photos,
      );
      final entries = photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);

      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              disableAnimations: true,
              textScaler: TextScaler.linear(1.4),
            ),
            child: PhotoViewerPage(
              entries: entries,
              initialIndex: 99,
              interactionStore: interactions,
              libraryStore: library,
              thumbnailProviders: <String, ImageProvider>{},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      expect(calls.where((c) => c.method == 'prepare'), isEmpty);
      expect(find.byType(Texture), findsNothing);
      expect(find.byKey(const Key('viewer_motion_toggle_btn')), findsNothing);
      expect(find.byKey(const Key('viewer_motion_sound_btn')), findsNothing);
      expect(find.text('100 / 105'), findsOneWidget);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets('PhotoZoomRoute 与 PostcardExportSheet 对动态照片正常静态渲染无异常', (
      tester,
    ) async {
      var savedCount = 0;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'saveImageToGallery') {
          savedCount++;
          return <String, Object?>{'ok': true, 'label': 'Pictures/WithYou'};
        }
        return true;
      });
      messenger.setMockMethodCallHandler(_motionPlayerChannel, (_) async => null);
      messenger.setMockStreamHandler(
        _motionPlayerEventChannel,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );

      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('v61_zoom_postcard_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final gifPath = (await tester.runAsync(
        () => _writeTempAnimatedGif(dir, fileName: 'postcard_anim.gif'),
      ))!;

      final library = AlbumLibraryStore(
        extractPalette: (path) async => _stubPalette(path),
      );
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load();
      await interactions.load();
      interactions.markFlipDiscovered();

      final gifPhoto = PhotoItem(
        id: 'zp_gif',
        assetPath: gifPath,
        timeLabel: '20:15',
        dateLabel: '2026.12.04',
        caption: '跨年烟花动图',
        location: '外滩',
        weatherTag: '晴夜',
        aspectHint: 'square',
        mediaType: 'animated_gif',
        isLightTone: false,
      );
      final album = library.createAlbum(
        title: '烟花夜',
        initialPhotos: <PhotoItem>[gifPhoto],
      );
      final entry = LibraryPhotoEntry(album: album, photo: gifPhoto);
      final hiddenId = ValueNotifier<String?>(null);
      addTearDown(hiddenId.dispose);

      // 1. 验证 PhotoZoomRoute 飞图转场对动图走首帧静图且顺利进入/退出
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  TextButton(
                    onPressed: () {
                      final thumb = PhotoImageProviders.stillForTier(
                        gifPhoto.assetPath,
                        tier: PhotoDecodeTier.microGrid,
                        logicalScreenWidth: 360,
                        devicePixelRatio: 2,
                        isAnimated: gifPhoto.isAnimatedImage,
                      );
                      final handle = PhotoZoomHandle(
                        initialPhoto: gifPhoto,
                        initialProvider: thumb,
                        sourceRadius: 12,
                      );
                      Navigator.of(context).push<void>(
                        PhotoZoomRoute(
                          handle: handle,
                          resolveSourceRect: (_) => const Rect.fromLTWH(40, 120, 100, 100),
                          hiddenPhotoIdNotifier: hiddenId,
                          pageBuilder: (_, _, hideViewerPhotoNotifier) => PhotoViewerPage(
                            entries: <LibraryPhotoEntry>[entry],
                            initialIndex: 0,
                            interactionStore: interactions,
                            libraryStore: library,
                            thumbnailProviders: <String, ImageProvider>{
                              gifPhoto.id: thumb,
                            },
                            zoomHandle: handle,
                            hideViewerPhotoNotifier: hideViewerPhotoNotifier,
                            hiddenSourcePhotoIdNotifier: hiddenId,
                          ),
                        ),
                      );
                    },
                    child: const Text('打开动图看图'),
                  ),
                  TextButton(
                    onPressed: () => showPostcardExportSheet(
                      context,
                      entry: entry,
                      libraryStore: library,
                      interactionStore: interactions,
                      theme: AdaptivePhotoTheme.fallbackDark,
                    ),
                    child: const Text('打开动图明信片'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开动图看图'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      // 飞行中图像使用 FirstFrameImageProvider（静帧封面）
      final flightImages = tester.widgetList<Image>(find.byType(Image));
      expect(
        flightImages.any((img) => img.image is FirstFrameImageProvider),
        isTrue,
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      // 返回首页
      await tester.tap(find.byTooltip('返回'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(PhotoViewerPage), findsNothing);

      // 2. 验证 PostcardExportSheet 对动图静态预览并导出 PNG
      await tester.tap(find.text('打开动图明信片'));
      await tester.pumpAndSettle();
      expect(find.text('制作回忆明信片'), findsOneWidget);
      final postcardImages = tester.widgetList<Image>(find.byType(Image));
      expect(
        postcardImages.any((img) => img.image is FirstFrameImageProvider),
        isTrue,
      );

      await tester.tap(find.text('保存到相册'));
      await tester.pump(const Duration(milliseconds: 300));
      for (var i = 0; i < 20 && savedCount == 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(savedCount, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await tester.pump(const Duration(milliseconds: 200));
    });
  });

  group('8. MotionPlayerService 通道契约与异步切静音边界', () {
    test('MotionPlayerService 模型解析与异常降级安全', () async {
      expect(
        MotionPlayerSession.fromMap(<String, Object?>{
          'textureId': 7,
          'width': 1080,
          'height': 1920,
          'durationMs': 1500,
        })?.aspectRatio,
        closeTo(1080 / 1920, 0.0001),
      );
      expect(MotionPlayerSession.fromMap('invalid'), isNull);
      expect(
        MotionPlayerEvent.fromEvent(<String, Object?>{
          'textureId': 7,
          'type': 'first_frame',
          'width': 720,
          'height': 1280,
          'durationMs': 1200,
        })?.type,
        MotionPlayerEventType.firstFrame,
      );
      expect(
        MotionPlayerEvent.fromEvent(<String, Object?>{
          'textureId': 7,
          'type': 'completed',
        })?.type,
        MotionPlayerEventType.completed,
      );
      expect(
        MotionPlayerEvent.fromEvent(<String, Object?>{
          'textureId': 7,
          'type': 'error',
          'message': 'decode failed',
        })?.message,
        'decode failed',
      );

      // 无通道实现时安全降级不抛异常
      final service = MotionPlayerService(
        channel: const MethodChannel('couple_photo_prototype/missing_test_ch'),
        eventChannel: const EventChannel('couple_photo_prototype/missing_test_ev'),
      );
      expect(await service.prepare('/private/a.motion.mp4', muted: true), isNull);
      expect(await service.prepare('assets/demo.mp4', muted: true), isNull);
      expect(await service.play(1), isFalse);
      expect(await service.pause(1), isFalse);
      expect(await service.seekTo(1, 500), isFalse);
      expect(await service.setMuted(1, false), isFalse);
      expect(await service.disposeTexture(1), isFalse);
    });
  });
}
