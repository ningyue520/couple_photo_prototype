import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/album_action_sheets.dart';
import 'package:couple_photo_prototype/widgets/gallery_page_route.dart';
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
  'couple_photo_prototype/media_import_progress',
);

/// 合法 2 帧 1x1 动画 GIF89a 字节（Frame 1 红，Frame 2 蓝）。
final Uint8List _kAnimated2FrameGifBytes = Uint8List.fromList(<int>[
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

Future<String> _writeTempAnimatedGif(
  Directory dir, {
  String fileName = 'theater_anim.gif',
}) async {
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(_kAnimated2FrameGifBytes, flush: true);
  return file.path;
}

Future<String> _writeSolidPng(
  Directory dir, {
  String fileName = 'solid.png',
  int width = 120,
  int height = 160,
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

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 450]) async {
  await tester.pump();
  const step = Duration(milliseconds: 50);
  final count = (totalMs / 50).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

PhotoItem _makeTestPhoto({
  required String id,
  required String assetPath,
  String caption = '测试回忆',
  PhotoMediaType mediaType = PhotoMediaType.still,
  String? motionVideoPath,
  int? motionDurationMs,
  bool hasMotionAudio = false,
  int initialHearts = 1,
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: '18:30',
    dateLabel: '2026.05.20',
    caption: caption,
    aspectHint: 'portrait',
    location: '海风栈道',
    weatherTag: '晴朗',
    primaryAuraHex: '#232F40',
    secondaryAuraHex: '#282336',
    highlightAuraHex: '#B9CCE3',
    isLightTone: false,
    exifTag: '120×160 · Digital',
    initialHearts: initialHearts,
    createdAtMs: 1765000000000,
    takenAtMs: 1765000000000,
    takenTimeSource: 'exif',
    mediaType: mediaType.storageValue,
    motionVideoPath: motionVideoPath,
    motionDurationMs: motionDurationMs,
    hasMotionAudio: hasMotionAudio,
  );
}

AlbumModel _makeTestAlbum({
  required String albumId,
  required String title,
  required List<PhotoItem> photos,
  String category = '日常',
}) {
  return AlbumModel(
    albumId: albumId,
    title: title,
    date: '2026.05.20',
    subtitle: '阶段 B 验收相册',
    coupleLabel: '我 & 你',
    coverPhotoId: photos.isNotEmpty ? photos.first.id : '',
    closingLine: '每一帧微光都被妥善珍藏',
    photos: photos,
    category: category,
    createdAtMs: 1765000000000,
  );
}

/// 构造包含 [totalPhotos] 张照片的模拟图库 JSON（每册 50 张）。
String _buildLargeLibraryJson({
  required int totalPhotos,
  String coupleLabel = '我 & 你',
  bool spaceSaverEnabled = false,
  String pathPrefix = '/private/user_photos',
}) {
  const photosPerAlbum = 50;
  final albumCount = (totalPhotos / photosPerAlbum).ceil();
  final albums = <Map<String, dynamic>>[];
  var created = 0;
  for (var a = 0; a < albumCount; a++) {
    final photos = <Map<String, dynamic>>[];
    for (var i = 0; i < photosPerAlbum && created < totalPhotos; i++) {
      final idx = created++;
      final isLive = idx % 10 == 0;
      final photoPath = '$pathPrefix/photo_$idx.jpg';
      photos.add(<String, dynamic>{
        'id': 'p_$idx',
        'assetPath': photoPath,
        'timeLabel': '18:00',
        'dateLabel': '2026.05.20',
        'caption': '第 $idx 帧记忆',
        'aspectHint': 'portrait',
        'location': '海边',
        'weatherTag': '晴',
        'primaryAuraHex': '#232F40',
        'secondaryAuraHex': '#282336',
        'highlightAuraHex': '#B9CCE3',
        'isLightTone': false,
        'exifTag': '120×160 · Digital',
        'initialHearts': 1,
        'createdAtMs': 1765000000000 + idx * 1000,
        'takenAtMs': 1765000000000 + idx * 1000,
        'takenTimeSource': 'exif',
        'mediaType': isLive ? 'motion_photo' : 'still',
        if (isLive) 'motionVideoPath': '$pathPrefix/photo_$idx.motion.mp4',
        if (isLive) 'motionDurationMs': 1800,
        if (isLive) 'hasMotionAudio': true,
      });
    }
    albums.add(<String, dynamic>{
      'albumId': 'alb_$a',
      'title': '相册 #$a',
      'date': '2026.05.20',
      'subtitle': '第 $a 本',
      'coupleLabel': coupleLabel,
      'coverPhotoId': photos.first['id'],
      'closingLine': '珍藏此刻',
      'category': '日常',
      'createdAtMs': 1765000000000 + a * 100000,
      'photos': photos,
    });
  }
  return jsonEncode(<String, dynamic>{
    'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
    'categories': <String>['日常', '旅行'],
    'coupleLabel': coupleLabel,
    'anniversaryDate': '2024.05.20',
    'coupleSignature': '与你同框',
    'themeAtmosphere': 'warmFilm',
    'hasSeenIntro': true,
    'motionSoundEnabled': false,
    'spaceSaverEnabled': spaceSaverEnabled,
    'pendingFileDeletions': const <String>[],
    'pendingInteractionCleanups': const <Map<String, dynamic>>[],
    'albums': albums,
  });
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  setUp(() {
    PhotoImageProviders.clearProviderCache();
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
    SoundService.instance.isMuted.value = false;
    SoundService.instance.acknowledgeAudioFocusLost();
    PhotoImageProviders.clearProviderCache();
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

  String resolveStorageFile(Object? rawArgs) {
    if (rawArgs is Map<Object?, Object?>) {
      final name = rawArgs['fileName'];
      if (name is String && name.isNotEmpty) return name;
    }
    return 'memories_state.json';
  }

  group('1. 省空间模式持久化与导入参数透传', () {
    test('spaceSaverEnabled 默认 false、旧快照兼容且切换持久化', () async {
      final storage = <String, String>{
        'library_state.json': jsonEncode(<String, dynamic>{
          'schemaVersion': 2,
          'categories': <String>['日常'],
          'coupleLabel': '旧快照恋人',
          'albums': <Map<String, dynamic>>[],
        }),
      };
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = resolveStorageFile(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          final args = call.arguments as Map<Object?, Object?>;
          storage[fileName] = args['content'] as String;
          return true;
        }
        return null;
      });

      final store = AlbumLibraryStore();
      await store.load();
      expect(store.spaceSaverEnabled, isFalse);

      store.setSpaceSaverEnabled(true);
      expect(store.spaceSaverEnabled, isTrue);
      await store.flushChanges();

      final saved =
          jsonDecode(storage['library_state.json']!) as Map<String, dynamic>;
      expect(saved['spaceSaverEnabled'], isTrue);

      final reloaded = AlbumLibraryStore();
      await reloaded.load();
      expect(reloaded.spaceSaverEnabled, isTrue);

      reloaded.setSpaceSaverEnabled(false);
      await reloaded.flushChanges();
      final savedOff =
          jsonDecode(storage['library_state.json']!) as Map<String, dynamic>;
      expect(savedOff['spaceSaverEnabled'], isFalse);

      store.dispose();
      reloaded.dispose();
    });

    testWidgets(
      'showImportPhotosSheet(spaceSaver: true/false) 正确透传参数到 pickPhotosDetailed',
      (tester) async {
        final recordedCalls = <MethodCall>[];
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          recordedCalls.add(call);
          if (call.method == 'listPendingImports') {
            return const <Object>[];
          }
          if (call.method == 'pickPhotosDetailed') {
            return <String, dynamic>{
              'operationId': 'op-space-saver',
              'status': 'cancelled',
              'items': const <Object>[],
            };
          }
          return null;
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: <Widget>[
                    TextButton(
                      key: const Key('import_with_saver'),
                      onPressed: () {
                        unawaited(
                          showImportPhotosSheet(
                            context,
                            theme: AdaptivePhotoTheme.fallbackDark,
                            spaceSaver: true,
                          ),
                        );
                      },
                      child: const Text('开启省空间导入'),
                    ),
                    TextButton(
                      key: const Key('import_without_saver'),
                      onPressed: () {
                        unawaited(
                          showImportPhotosSheet(
                            context,
                            theme: AdaptivePhotoTheme.fallbackDark,
                            spaceSaver: false,
                          ),
                        );
                      },
                      child: const Text('原图导入'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('import_with_saver')));
        await _pumpFrames(tester, 350);
        await tester.tap(find.text('从手机相册选择（支持多选）'));
        await _pumpFrames(tester, 350);

        await tester.tap(find.byKey(const Key('import_without_saver')));
        await _pumpFrames(tester, 350);
        await tester.tap(find.text('从手机相册选择（支持多选）'));
        await _pumpFrames(tester, 350);

        final pickCalls = recordedCalls
            .where((c) => c.method == 'pickPhotosDetailed')
            .toList();
        expect(pickCalls, hasLength(2));
        expect(pickCalls[0].arguments, equals(<String, dynamic>{'spaceSaver': true}));
        expect(pickCalls[1].arguments, isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });

  group('2. 千图性能：O(1) 索引与 Isolate 后台落盘安全', () {
    test('1,000 张照片图库 O(1) 索引在增删改后保持完全一致', () async {
      final storage = <String, String>{
        'library_state.json': _buildLargeLibraryJson(totalPhotos: 1000),
      };
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = resolveStorageFile(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          final args = call.arguments as Map<Object?, Object?>;
          storage[fileName] = args['content'] as String;
          return true;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'deletePhotoFile') return true;
        return null;
      });

      final store = AlbumLibraryStore();
      await store.load();

      expect(store.albums.length, 20);
      expect(store.allPhotoEntries().length, 1000);
      expect(store.albumById('alb_0')?.title, '相册 #0');
      expect(store.albumById('alb_19')?.title, '相册 #19');
      expect(store.albumById('alb_missing'), isNull);

      expect(store.containsPhotoPath('/private/user_photos/photo_0.jpg'), isTrue);
      expect(
        store.containsMediaPath('/private/user_photos/photo_0.motion.mp4'),
        isTrue,
      );
      expect(store.containsPhotoPath('/private/user_photos/photo_999.jpg'), isTrue);
      expect(
        store.containsMediaPath('/private/user_photos/not_exists.jpg'),
        isFalse,
      );

      // 新增相册并校验索引同步刷新
      final created = store.createAlbum(
        title: '新增索引相册',
        date: '2026.06.01',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _makeTestPhoto(
            id: 'p_new_1',
            assetPath: '/private/user_photos/new_1.jpg',
            mediaType: PhotoMediaType.motionPhoto,
            motionVideoPath: '/private/user_photos/new_1.motion.mp4',
          ),
        ],
      );
      expect(store.albumById(created.albumId)?.title, '新增索引相册');
      expect(store.containsPhotoPath('/private/user_photos/new_1.jpg'), isTrue);
      expect(
        store.containsMediaPath('/private/user_photos/new_1.motion.mp4'),
        isTrue,
      );

      // 删除该相册后索引立即清除
      await store.deleteAlbum(created.albumId);
      expect(store.albumById(created.albumId), isNull);
      expect(store.containsPhotoPath('/private/user_photos/new_1.jpg'), isFalse);
      expect(
        store.containsMediaPath('/private/user_photos/new_1.motion.mp4'),
        isFalse,
      );

      // 更新单张照片并删除单张照片后索引同步更新
      store.updatePhotoMeta(
        albumId: 'alb_0',
        photoId: 'p_0',
        caption: '修改后的标题',
      );
      expect(store.albumById('alb_0')!.photos.first.caption, '修改后的标题');

      await store.deletePhotos(
        albumId: 'alb_0',
        photoIds: const <String>['p_0'],
      );
      expect(store.containsPhotoPath('/private/user_photos/photo_0.jpg'), isFalse);
      expect(
        store.containsMediaPath('/private/user_photos/photo_0.motion.mp4'),
        isFalse,
      );
      expect(store.allPhotoEntries().length, 999);

      store.dispose();
    });

    test('>=150 张照片走后台 Isolate 编码写盘；编码途中新编辑不被旧快照覆盖', () async {
      final storage = <String, String>{
        'library_state.json': _buildLargeLibraryJson(
          totalPhotos: 220,
          coupleLabel: '初始恋人',
        ),
      };
      final writtenLabels = <String>[];
      final firstWriteStarted = Completer<void>();
      final releaseFirstWrite = Completer<void>();
      var writeCalls = 0;

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final args = call.arguments as Map<Object?, Object?>;
        final fileName = args['fileName'] as String;
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          writeCalls++;
          final content = args['content'] as String;
          final parsed = jsonDecode(content) as Map<String, dynamic>;
          writtenLabels.add(parsed['coupleLabel'] as String);
          if (writeCalls == 1) {
            firstWriteStarted.complete();
            await releaseFirstWrite.future;
          }
          storage[fileName] = content;
          return true;
        }
        return null;
      });

      final store = AlbumLibraryStore();
      await store.load();
      expect(
        store.allPhotoEntries().length,
        greaterThanOrEqualTo(AlbumLibraryStore.isolateEncodePhotoThreshold),
      );

      store.updateCoupleProfile(coupleLabel: '第一次编辑');
      final firstFlush = store.flushChanges();
      await firstWriteStarted.future;

      // 在第一次写盘尚未返回时插入最新编辑
      store.updateCoupleProfile(coupleLabel: '第二次最新编辑');
      releaseFirstWrite.complete();
      await firstFlush;
      await store.flushChanges();

      final persisted =
          jsonDecode(storage['library_state.json']!) as Map<String, dynamic>;
      expect(persisted['coupleLabel'], '第二次最新编辑');
      expect(writtenLabels.last, '第二次最新编辑');

      store.dispose();
    });

    test('>=150 张照片图库在 dispose() 时最终 flush() 仍完整落盘（防 Isolate 写盘被短路）', () async {
      final storage = <String, String>{
        'library_state.json': _buildLargeLibraryJson(
          totalPhotos: 180,
          coupleLabel: '关闭前标题',
        ),
      };
      final writeCompleted = Completer<void>();

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final args = call.arguments as Map<Object?, Object?>;
        final fileName = args['fileName'] as String;
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          storage[fileName] = args['content'] as String;
          if (!writeCompleted.isCompleted) {
            writeCompleted.complete();
          }
          return true;
        }
        return null;
      });

      final store = AlbumLibraryStore();
      await store.load();

      // 修改后不手动 flush，直接 dispose()，验证 ≥150 张时 Isolate 编码后仍落盘
      store.updateCoupleProfile(coupleLabel: '关闭瞬间保存');
      store.dispose();

      await writeCompleted.future.timeout(const Duration(seconds: 5));
      final persisted =
          jsonDecode(storage['library_state.json']!) as Map<String, dynamic>;
      expect(persisted['coupleLabel'], '关闭瞬间保存');
    });
  });

  group('3. 双库热重载 reloadFromDisk()', () {
    test('模拟备份原子切换后双库并行 reloadFromDisk() 完整刷新且阻断旧脏写入', () async {
      final storage = <String, String>{
        'library_state.json': _buildLargeLibraryJson(
          totalPhotos: 2,
          coupleLabel: '旧设备恋人',
          spaceSaverEnabled: false,
          pathPrefix: '/old_device/user_photos',
        ),
        'memories_state.json': jsonEncode(<String, dynamic>{
          'schemaVersion': 2,
          'hearts': <String, int>{'p_0': 2},
          'whispers': <String, List<Map<String, dynamic>>>{
            'p_0': <Map<String, dynamic>>[
              <String, dynamic>{
                'author': '我',
                'text': '旧设备的悄悄话',
                'timeLabel': '10:00',
                'isUserCreated': true,
              },
            ],
          },
          'hasDiscoveredFlip': false,
        }),
      };

      final staleLibWriteStarted = Completer<void>();
      final releaseStaleLibWrite = Completer<void>();
      final staleMemWriteStarted = Completer<void>();
      final releaseStaleMemWrite = Completer<void>();
      var interceptStaleWrites = false;

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = resolveStorageFile(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          final args = call.arguments as Map<Object?, Object?>;
          if (interceptStaleWrites && fileName == 'library_state.json') {
            if (!staleLibWriteStarted.isCompleted) {
              staleLibWriteStarted.complete();
            }
            await releaseStaleLibWrite.future;
            return true;
          }
          if (interceptStaleWrites && fileName == 'memories_state.json') {
            if (!staleMemWriteStarted.isCompleted) {
              staleMemWriteStarted.complete();
            }
            await releaseStaleMemWrite.future;
            return true;
          }
          storage[fileName] = args['content'] as String;
          return true;
        }
        return null;
      });

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      await Future.wait<void>(<Future<void>>[
        libraryStore.load(),
        interactionStore.load(),
      ]);

      expect(libraryStore.coupleLabel, '旧设备恋人');
      expect(
        interactionStore.heartCountFor(
          _makeTestPhoto(id: 'p_0', assetPath: 'x'),
        ),
        3,
      );

      // 触发在途旧写入并挂起，模拟恢复时刻的并发竞态
      interceptStaleWrites = true;
      libraryStore.updateCoupleProfile(coupleLabel: '即将被作废的脏写入');
      final staleLibFlush = libraryStore.flushChanges();
      interactionStore.addHeart('p_0');
      final staleMemFlush = interactionStore.flush();
      await Future.wait<void>(<Future<void>>[
        staleLibWriteStarted.future,
        staleMemWriteStarted.future,
      ]);

      // 模拟原生 commitRestore 已原子替换磁盘快照
      storage['library_state.json'] = _buildLargeLibraryJson(
        totalPhotos: 4,
        coupleLabel: '新恢复恋人',
        spaceSaverEnabled: true,
        pathPrefix: '/new_device/user_photos',
      );
      storage['memories_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': 2,
        'hearts': <String, int>{'p_0': 9, 'p_3': 4},
        'whispers': <String, List<Map<String, dynamic>>>{
          'p_0': <Map<String, dynamic>>[
            <String, dynamic>{
              'author': '你',
              'text': '新恢复的浪漫悄悄话',
              'timeLabel': '21:15',
              'isUserCreated': true,
            },
          ],
        },
        'hasDiscoveredFlip': true,
      });

      // 并行热重载双库（reloadFromDisk 会先等待旧在途写入收尾，再按新 reloadEpoch 丢弃旧态并加载磁盘新数据）
      final reloadFuture = Future.wait<void>(<Future<void>>[
        libraryStore.reloadFromDisk(),
        interactionStore.reloadFromDisk(),
      ]);

      // 放行旧在途写入，验证其不会覆盖磁盘新数据也不会推进 _persistedVersion
      interceptStaleWrites = false;
      releaseStaleLibWrite.complete();
      releaseStaleMemWrite.complete();
      await reloadFuture;
      await Future.wait<void>(<Future<void>>[
        staleLibFlush.catchError((Object _) {}),
        staleMemFlush.catchError((Object _) {}),
      ]);

      expect(libraryStore.coupleLabel, '新恢复恋人');
      expect(libraryStore.spaceSaverEnabled, isTrue);
      expect(libraryStore.allPhotoEntries().length, 4);
      expect(
        libraryStore.containsPhotoPath('/new_device/user_photos/photo_3.jpg'),
        isTrue,
      );
      expect(
        libraryStore.containsPhotoPath('/old_device/user_photos/photo_0.jpg'),
        isFalse,
      );

      final restoredP0 = libraryStore
          .allPhotoEntries()
          .firstWhere((e) => e.photo.id == 'p_0')
          .photo;
      expect(interactionStore.heartCountFor(restoredP0), 10);
      expect(interactionStore.whispersFor(restoredP0).single.text, '新恢复的浪漫悄悄话');
      expect(interactionStore.hasDiscoveredFlip, isTrue);

      // 确认磁盘上仍保留新恢复数据，没有被旧写回破坏
      final diskLib =
          jsonDecode(storage['library_state.json']!) as Map<String, dynamic>;
      expect(diskLib['coupleLabel'], '新恢复恋人');

      libraryStore.dispose();
      interactionStore.dispose();
    });
  });

  group('4. GallerySettingsSheet 离线换机与设置面板 UI 全闭环', () {
    testWidgets(
      '首页刊头 Key(home_settings_btn) 在 360x780 + 1.4x 大字体下零溢出并打开设置面板',
      (tester) async {
        final storage = <String, String>{};
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'enterStorageFreeze' ||
              call.method == 'exitStorageFreeze') {
            return true;
          }
          final fileName = resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });

        final libraryStore = AlbumLibraryStore();
        final interactionStore = MemoryInteractionStore();
        await libraryStore.load();
        await interactionStore.load();
        libraryStore.clearRecentlyAddedMarkers();
        addTearDown(libraryStore.dispose);
        addTearDown(interactionStore.dispose);

        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              textScaler: TextScaler.linear(1.4),
            ),
            child: MaterialApp(
              home: HomeShellPage(
                libraryStore: libraryStore,
                interactionStore: interactionStore,
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 400);

        final settingsBtn = find.byKey(const Key('home_settings_btn'));
        expect(settingsBtn, findsOneWidget);

        await tester.tap(settingsBtn);
        await _pumpFrames(tester, 450);

        expect(find.byKey(const Key('settings_space_saver_switch')), findsOneWidget);
        expect(find.byKey(const Key('settings_export_backup_btn')), findsOneWidget);
        expect(find.byKey(const Key('settings_restore_backup_btn')), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets('设置面板切换 Key(settings_space_saver_switch) 实时持久化', (
      tester,
    ) async {
      final storage = <String, String>{};
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = resolveStorageFile(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          final args = call.arguments as Map<Object?, Object?>;
          storage[fileName] = args['content'] as String;
          return true;
        }
        return null;
      });

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      await libraryStore.load();
      await interactionStore.load();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const Key('open_settings'),
                  onPressed: () {
                    unawaited(
                      showGallerySettingsSheet(
                        context,
                        libraryStore: libraryStore,
                        interactionStore: interactionStore,
                        theme: AdaptivePhotoTheme.fallbackDark,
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

      await tester.tap(find.byKey(const Key('open_settings')));
      await _pumpFrames(tester, 400);

      expect(libraryStore.spaceSaverEnabled, isFalse);
      await tester.tap(find.byKey(const Key('settings_space_saver_switch')));
      await _pumpFrames(tester, 450);

      expect(libraryStore.spaceSaverEnabled, isTrue);
      await libraryStore.flushChanges();
      final disk =
          jsonDecode(storage['library_state.json']!) as Map<String, dynamic>;
      expect(disk['spaceSaverEnabled'], isTrue);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets(
      '点击 Key(settings_export_backup_btn) 先 flush 双库、展示进度条并弹成功提示',
      (tester) async {
        final storage = <String, String>{};
        final callOrder = <String>[];
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final fileName = resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            callOrder.add('write:$fileName');
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });

        MockStreamHandlerEventSink? progressSink;
        var cancelCalled = false;
        messenger.setMockStreamHandler(
          _backupProgressChannel,
          MockStreamHandler.inline(
            onListen: (_, sink) {
              progressSink = sink;
            },
            onCancel: (_) {
              cancelCalled = true;
              progressSink = null;
            },
          ),
        );

        final exportCompleter = Completer<Map<String, dynamic>>();
        messenger.setMockMethodCallHandler(_backupChannel, (call) async {
          callOrder.add('backup:${call.method}');
          if (call.method == 'exportBackup') {
            return exportCompleter.future;
          }
          return null;
        });

        final libraryStore = AlbumLibraryStore();
        final interactionStore = MemoryInteractionStore();
        await libraryStore.load();
        await interactionStore.load();
        // 制造待刷盘改动以验证导出前先 flush 双库
        libraryStore.updateCoupleProfile(coupleLabel: '导出前未刷盘');
        interactionStore.addHeart('p_export_pending');
        addTearDown(libraryStore.dispose);
        addTearDown(interactionStore.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('open_settings'),
                    onPressed: () {
                      unawaited(
                        showGallerySettingsSheet(
                          context,
                          libraryStore: libraryStore,
                          interactionStore: interactionStore,
                          theme: AdaptivePhotoTheme.fallbackDark,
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

        await tester.tap(find.byKey(const Key('open_settings')));
        await _pumpFrames(tester, 400);

        await tester.tap(find.byKey(const Key('settings_export_backup_btn')));
        await _pumpFrames(tester, 250);
        await tester.tap(
          find.byKey(const Key('backup_export_passphrase_confirm_btn')),
        );
        await _pumpFrames(tester, 150);

        // 校验正在导出横幅出现 & 实时进度更新
        expect(find.byKey(const Key('backup_progress_banner')), findsOneWidget);
        expect(progressSink, isNotNull);

        progressSink!.success(<String, dynamic>{
          'phase': 'export',
          'processed': 6,
          'total': 10,
        });
        await _pumpFrames(tester, 100);
        expect(find.text('6 / 10'), findsOneWidget);

        // 校验双库写盘在 exportBackup 调用之前完成
        final exportIndex = callOrder.indexOf('backup:exportBackup');
        expect(exportIndex, greaterThan(0));
        expect(callOrder.indexOf('write:library_state.json'), lessThan(exportIndex));
        expect(callOrder.indexOf('write:memories_state.json'), lessThan(exportIndex));

        exportCompleter.complete(<String, dynamic>{
          'status': 'success',
          'albumCount': 3,
          'photoCount': 12,
          'motionPhotoCount': 4,
          'whisperCount': 5,
        });
        await _pumpFrames(tester, 250);

        expect(cancelCalled, isTrue);
        expect(find.byKey(const Key('backup_progress_banner')), findsNothing);
        expect(find.text('已导出 3 本相册 · 12 张照片（含 4 张动态） · 保存位置不支持完整性校验'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      '点击 Key(settings_restore_backup_btn) 展示预览清单，取消必调 cancelRestore(sessionId)',
      (tester) async {
        final storage = <String, String>{};
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'enterStorageFreeze' ||
              call.method == 'exitStorageFreeze') {
            return true;
          }
          final fileName = resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });

        final backupCalls = <MethodCall>[];
        messenger.setMockMethodCallHandler(_backupChannel, (call) async {
          backupCalls.add(call);
          if (call.method == 'inspectBackup') {
            return <String, dynamic>{
              'status': 'ready',
              'sessionId': 'sess-cancel-001',
              'albumCount': 5,
              'photoCount': 42,
              'motionPhotoCount': 7,
              'whisperCount': 11,
              'exportedAtMs': 1765000000000,
              'estimatedBytes': 32 * 1024 * 1024,
            };
          }
          if (call.method == 'cancelRestore') {
            return true;
          }
          return null;
        });

        final libraryStore = AlbumLibraryStore();
        final interactionStore = MemoryInteractionStore();
        await libraryStore.load();
        await interactionStore.load();
        addTearDown(libraryStore.dispose);
        addTearDown(interactionStore.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('open_settings'),
                    onPressed: () {
                      unawaited(
                        showGallerySettingsSheet(
                          context,
                          libraryStore: libraryStore,
                          interactionStore: interactionStore,
                          theme: AdaptivePhotoTheme.fallbackDark,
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

        await tester.tap(find.byKey(const Key('open_settings')));
        await _pumpFrames(tester, 400);

        await tester.tap(find.byKey(const Key('settings_restore_backup_btn')));
        await _pumpFrames(tester, 350);

        expect(find.byKey(const Key('backup_restore_preview_dialog')), findsOneWidget);
        expect(
          find.textContaining('将恢复 5 本相册 · 42 张照片（含 7 张动态照片）· 11 条悄悄话'),
          findsOneWidget,
        );

        await tester.tap(find.text('取消'));
        await _pumpFrames(tester, 300);

        expect(find.byKey(const Key('backup_restore_preview_dialog')), findsNothing);
        final cancelCalls = backupCalls
            .where((c) => c.method == 'cancelRestore')
            .toList();
        expect(cancelCalls, hasLength(1));
        expect(
          cancelCalls.single.arguments,
          equals(<String, dynamic>{'sessionId': 'sess-cancel-001'}),
        );
        expect(
          backupCalls.where((c) => c.method == 'commitRestore'),
          isEmpty,
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      '预览弹框点击 Key(backup_restore_confirm_btn) 调 commitRestore 并触发双库重载',
      (tester) async {
        final storage = <String, String>{
          'library_state.json': _buildLargeLibraryJson(
            totalPhotos: 1,
            coupleLabel: '恢复前旧名字',
          ),
          'memories_state.json': jsonEncode(<String, dynamic>{
            'schemaVersion': 2,
            'hearts': <String, int>{'p_0': 1},
            'whispers': <String, List<Map<String, dynamic>>>{},
            'hasDiscoveredFlip': false,
          }),
        };
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'enterStorageFreeze' ||
              call.method == 'exitStorageFreeze') {
            return true;
          }
          final fileName = resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });

        final backupCalls = <MethodCall>[];
        messenger.setMockMethodCallHandler(_backupChannel, (call) async {
          backupCalls.add(call);
          if (call.method == 'inspectBackup') {
            return <String, dynamic>{
              'status': 'ready',
              'sessionId': 'sess-commit-999',
              'albumCount': 2,
              'photoCount': 6,
              'motionPhotoCount': 2,
              'whisperCount': 3,
              'exportedAtMs': 1765000000000,
              'estimatedBytes': 12 * 1024 * 1024,
            };
          }
          if (call.method == 'commitRestore') {
            // 模拟原生层原子切换了磁盘文件
            storage['library_state.json'] = _buildLargeLibraryJson(
              totalPhotos: 6,
              coupleLabel: '恢复成功的新名字',
              spaceSaverEnabled: true,
            );
            storage['memories_state.json'] = jsonEncode(<String, dynamic>{
              'schemaVersion': 2,
              'hearts': <String, int>{'p_0': 18},
              'whispers': <String, List<Map<String, dynamic>>>{
                'p_0': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'author': '你',
                    'text': '新机也能看见这句',
                    'timeLabel': '20:00',
                    'isUserCreated': true,
                  },
                ],
              },
              'hasDiscoveredFlip': true,
            });
            return <String, dynamic>{'status': 'success'};
          }
          return null;
        });

        final libraryStore = AlbumLibraryStore();
        final interactionStore = MemoryInteractionStore();
        await libraryStore.load();
        await interactionStore.load();
        addTearDown(libraryStore.dispose);
        addTearDown(interactionStore.dispose);

        var restoredCallbackCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('open_settings'),
                    onPressed: () {
                      unawaited(
                        showGallerySettingsSheet(
                          context,
                          libraryStore: libraryStore,
                          interactionStore: interactionStore,
                          theme: AdaptivePhotoTheme.fallbackDark,
                          onRestored: () => restoredCallbackCount++,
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

        await tester.tap(find.byKey(const Key('open_settings')));
        await _pumpFrames(tester, 400);

        await tester.tap(find.byKey(const Key('settings_restore_backup_btn')));
        await _pumpFrames(tester, 350);

        await tester.tap(find.byKey(const Key('backup_restore_confirm_btn')));
        await _pumpFrames(tester, 500);

        final commitCalls = backupCalls
            .where((c) => c.method == 'commitRestore')
            .toList();
        expect(commitCalls, hasLength(1));
        expect(
          commitCalls.single.arguments,
          equals(<String, dynamic>{
            'sessionId': 'sess-commit-999',
            'replaceLocalVault': false,
          }),
        );
        expect(restoredCallbackCount, 1);
        expect(libraryStore.coupleLabel, '恢复成功的新名字');
        expect(libraryStore.spaceSaverEnabled, isTrue);
        expect(libraryStore.allPhotoEntries().length, 6);
        expect(
          interactionStore.heartCountFor(
            libraryStore
                .allPhotoEntries()
                .firstWhere((e) => e.photo.id == 'p_0')
                .photo,
          ),
          19,
        );
        expect(find.text('已恢复 2 本相册 · 6 张照片（含 2 张动态）'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    test('BackupArchiveService 错误码全量中文映射且绝不泄露内部路径', () async {
      const expectedCodes = <String?>[
        'insufficient_space',
        'corrupt_archive',
        'checksum_mismatch',
        'invalid_manifest',
        'unreadable_media',
        'invalid_session',
        'busy',
        'io_error',
        'unsupported',
        'invalid_response',
        null,
        'unknown_code',
      ];
      for (final code in expectedCodes) {
        final msg = BackupArchiveService.describeError(code);
        expect(msg, isNotEmpty);
        expect(msg, isNot(contains('/data/')));
        expect(msg, isNot(contains('user_photos')));
        expect(msg, isNot(contains('Exception')));
      }
      expect(
        BackupArchiveService.describeError('insufficient_space'),
        contains('空间不足'),
      );
      expect(
        BackupArchiveService.describeError('corrupt_archive'),
        contains('损坏'),
      );
      expect(
        BackupArchiveService.describeError('checksum_mismatch'),
        contains('校验未通过'),
      );
      expect(
        BackupArchiveService.describeError('invalid_session'),
        contains('失效'),
      );

      // 模拟原生返回带私有路径信息的 PlatformException 时，只映射安全错误码
      messenger.setMockMethodCallHandler(_backupChannel, (call) async {
        throw PlatformException(
          code: 'insufficient_space',
          message: '/data/user/0/com.withyou/files/user_photos full',
        );
      });
      final service = BackupArchiveService();
      final res = await service.exportBackup();
      expect(res.status, BackupOpStatus.failure);
      expect(res.errorCode, 'insufficient_space');
      final friendly = BackupArchiveService.describeError(res.errorCode);
      expect(friendly, isNot(contains('/data/user/0')));
    });
  });

  group('5. GalleryPageRoute 丝滑转场与 opaque 稳态优化', () {
    testWidgets(
      '正常模式与 disableAnimations:true 推入/返回正常，且 opaque==true',
      (tester) async {
        final normalRoute = GalleryPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text('相册目标页'))),
        );
        expect(normalRoute.opaque, isTrue);
        expect(normalRoute.maintainState, isTrue);
        expect(normalRoute.transitionDuration, const Duration(milliseconds: 320));
        expect(
          normalRoute.reverseTransitionDuration,
          const Duration(milliseconds: 280),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('push_gallery_route'),
                    onPressed: () {
                      unawaited(
                        Navigator.of(context).push<void>(
                          GalleryPageRoute<void>(
                            builder: (_) => Scaffold(
                              body: Center(
                                child: TextButton(
                                  key: const Key('pop_gallery_route'),
                                  onPressed: () => Navigator.of(context).pop(),
                                  child: const Text('相册目标页'),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                    child: const Text('首页入口'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('push_gallery_route')));
        await tester.pumpAndSettle();
        expect(find.text('相册目标页'), findsOneWidget);
        // opaque == true 时首页稳态下应被 Navigator 置为 Offstage（不可命中）
        expect(find.text('首页入口').hitTestable(), findsNothing);

        await tester.tap(find.byKey(const Key('pop_gallery_route')));
        await tester.pumpAndSettle();
        expect(find.text('首页入口'), findsOneWidget);

        // disableAnimations: true（减少动态效果）推入与返回无异常
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              disableAnimations: true,
            ),
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: TextButton(
                      key: const Key('push_reduced'),
                      onPressed: () {
                        unawaited(
                          Navigator.of(context).push<void>(
                            GalleryPageRoute<void>(
                              builder: (pageCtx) => Scaffold(
                                body: Center(
                                  child: TextButton(
                                    key: const Key('pop_reduced'),
                                    onPressed: () => Navigator.of(pageCtx).pop(),
                                    child: const Text('降级目标页'),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                      child: const Text('降级首页'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('push_reduced')));
        await tester.pumpAndSettle();
        expect(find.text('降级目标页'), findsOneWidget);

        await tester.tap(find.byKey(const Key('pop_reduced')));
        await tester.pumpAndSettle();
        expect(find.text('降级首页'), findsOneWidget);
      },
    );
  });

  group('6. MemoryPlayerPage 120Hz 剧场重构与动态/生命周期/音频焦点回归', () {
    testWidgets(
      '宽银幕与液态梦境模式播到实况照片强制 muted:true, looping:false，收 first_frame 展示 Texture，收 completed 淡出释放',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v61_theater_1_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });
        final coverPath = await tester.runAsync(
          () => _writeSolidPng(tempDir, fileName: 'live_cover.png'),
        );
        final videoFile = File(
          '${tempDir.path}${Platform.pathSeparator}live_clip.motion.mp4',
        )..writeAsBytesSync(const <int>[1, 2, 3, 4]);

        final motionCalls = <MethodCall>[];
        var nextTextureId = 700;
        MockStreamHandlerEventSink? motionSink;
        messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
          motionCalls.add(call);
          if (call.method == 'prepare') {
            nextTextureId++;
            return <String, dynamic>{
              'textureId': nextTextureId,
              'width': 720,
              'height': 960,
              'durationMs': 1800,
            };
          }
          return true;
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

        final album = _makeTestAlbum(
          albumId: 'alb-theater-live',
          title: '实况剧场',
          photos: <PhotoItem>[
            _makeTestPhoto(
              id: 'p-live-1',
              assetPath: coverPath!,
              caption: '风吹起发梢',
              mediaType: PhotoMediaType.motionPhoto,
              motionVideoPath: videoFile.path,
              motionDurationMs: 1800,
              hasMotionAudio: true,
            ),
            _makeTestPhoto(
              id: 'p-live-2',
              assetPath: coverPath,
              caption: '液态梦境里的实况',
              mediaType: PhotoMediaType.motionPhoto,
              motionVideoPath: videoFile.path,
              motionDurationMs: 1800,
              hasMotionAudio: true,
            ),
          ],
        );
        final interactionStore = MemoryInteractionStore();
        addTearDown(interactionStore.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: MemoryPlayerPage(album: album, store: interactionStore),
          ),
        );

        // 跳过 1500ms intro 进入第一张实况照片（暖光胶片宽银幕模式）
        await _pumpFrames(tester, 1750);

        final prepareCalls = motionCalls
            .where((c) => c.method == 'prepare')
            .toList();
        expect(prepareCalls, isNotEmpty);
        final firstPrepareArgs =
            Map<Object?, Object?>.from(prepareCalls.first.arguments as Map);
        expect(firstPrepareArgs['path'], videoFile.path);
        expect(firstPrepareArgs['muted'], isTrue);
        expect(firstPrepareArgs['looping'], isFalse);
        expect(
          motionCalls.any((c) => c.method == 'play'),
          isTrue,
        );

        // 收到 first_frame 才展示 Texture
        expect(motionSink, isNotNull);
        final activeTexId = nextTextureId;
        motionSink!.success(<String, dynamic>{
          'type': 'first_frame',
          'textureId': activeTexId,
        });
        await _pumpFrames(tester, 250);
        expect(find.byType(Texture), findsOneWidget);

        // 收到 completed 后平滑淡出并释放纹理
        motionSink!.success(<String, dynamic>{
          'type': 'completed',
          'textureId': activeTexId,
        });
        await _pumpFrames(tester, 500);
        expect(find.byType(Texture), findsNothing);
        expect(motionCalls.any((c) => c.method == 'dispose'), isTrue);

        // 切换到「液态梦境」模式并进入下一张实况照片，验证同样强制 muted:true, looping:false
        motionCalls.clear();
        await tester.tap(find.text('液态梦境'));
        await _pumpFrames(tester, 200);
        await tester.tapAt(const Offset(775, 300));
        await _pumpFrames(tester, 300);
        final dreamPrepares = motionCalls
            .where((c) => c.method == 'prepare')
            .toList();
        expect(dreamPrepares, isNotEmpty);
        final dreamArgs =
            Map<Object?, Object?>.from(dreamPrepares.first.arguments as Map);
        expect(dreamArgs['muted'], isTrue);
        expect(dreamArgs['looping'], isFalse);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      '剧场复古拍立得模式：顶层实况卡播纹理，底层历史动图卡锁定 FirstFrameImageProvider 静帧',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v61_theater_2_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });
        final gifPath = await tester.runAsync(
          () => _writeTempAnimatedGif(tempDir, fileName: 'history.gif'),
        );
        final liveCover = await tester.runAsync(
          () => _writeSolidPng(tempDir, fileName: 'top_live.png'),
        );
        final videoFile = File(
          '${tempDir.path}${Platform.pathSeparator}top_live.motion.mp4',
        )..writeAsBytesSync(const <int>[5, 6, 7, 8]);

        final motionCalls = <MethodCall>[];
        MockStreamHandlerEventSink? motionSink;
        messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
          motionCalls.add(call);
          if (call.method == 'prepare') {
            return <String, dynamic>{
              'textureId': 808,
              'width': 720,
              'height': 960,
              'durationMs': 1600,
            };
          }
          return true;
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

        final album = _makeTestAlbum(
          albumId: 'alb-polaroid-stack',
          title: '拍立得剧场',
          photos: <PhotoItem>[
            _makeTestPhoto(
              id: 'p-gif-history',
              assetPath: gifPath!,
              caption: '历史动图卡',
              mediaType: PhotoMediaType.animatedGif,
            ),
            _makeTestPhoto(
              id: 'p-live-top',
              assetPath: liveCover!,
              caption: '顶层实况卡',
              mediaType: PhotoMediaType.motionPhoto,
              motionVideoPath: videoFile.path,
              motionDurationMs: 1600,
              hasMotionAudio: true,
            ),
          ],
        );
        final interactionStore = MemoryInteractionStore();
        addTearDown(interactionStore.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: MemoryPlayerPage(album: album, store: interactionStore),
          ),
        );

        // 跨过 1500ms intro 进入第 1 张（HUD 自动点亮），再切到「复古拍立得」模式
        await _pumpFrames(tester, 1750);
        await tester.tap(find.text('复古拍立得'));
        await _pumpFrames(tester, 200);

        // 点击右侧热区跳到第 2 张（顶层为实况卡，底层历史卡为第 1 张 GIF）
        await tester.tapAt(const Offset(775, 300));
        await _pumpFrames(tester, 350);

        final prepareCalls = motionCalls
            .where((c) => c.method == 'prepare')
            .toList();
        expect(prepareCalls, isNotEmpty);
        final args =
            Map<Object?, Object?>.from(prepareCalls.last.arguments as Map);
        expect(args['path'], videoFile.path);
        expect(args['muted'], isTrue);
        expect(args['looping'], isFalse);

        motionSink!.success(<String, dynamic>{
          'type': 'first_frame',
          'textureId': 808,
        });
        await _pumpFrames(tester, 250);
        expect(find.byType(Texture), findsOneWidget);

        // 检查舞台上所有 Image：底层历史 GIF 卡必须使用 FirstFrameImageProvider 锁静帧
        final images = tester.widgetList<Image>(find.byType(Image)).toList();
        final hasLockedHistoryGif = images.any(
          (img) =>
              img.image is FirstFrameImageProvider &&
              (img.image as FirstFrameImageProvider).assetPath == gifPath,
        );
        expect(
          hasLockedHistoryGif,
          isTrue,
          reason: '拍立得底层历史动图卡必须使用 FirstFrameImageProvider 锁静帧',
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      '剧场 disableAnimations:true 不播实况；后台回前台展示 theater_resume_prompt 轻触恢复；audio_focus_lost 同步静音',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v61_theater_3_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });
        final coverPath = await tester.runAsync(
          () => _writeSolidPng(tempDir, fileName: 'focus_cover.png'),
        );
        final videoFile = File(
          '${tempDir.path}${Platform.pathSeparator}focus_clip.motion.mp4',
        )..writeAsBytesSync(const <int>[9, 8, 7]);

        final motionCalls = <MethodCall>[];
        messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
          motionCalls.add(call);
          if (call.method == 'prepare') {
            return <String, dynamic>{
              'textureId': 909,
              'width': 720,
              'height': 960,
              'durationMs': 1500,
            };
          }
          return true;
        });

        MockStreamHandlerEventSink? soundEventSink;
        messenger.setMockStreamHandler(
          _soundEventChannel,
          MockStreamHandler.inline(
            onListen: (_, sink) {
              soundEventSink = sink;
            },
            onCancel: (_) {
              soundEventSink = null;
            },
          ),
        );

        final album = _makeTestAlbum(
          albumId: 'alb-theater-lifecycle',
          title: '焦点与生命周期',
          photos: <PhotoItem>[
            _makeTestPhoto(
              id: 'p-live-rm',
              assetPath: coverPath!,
              caption: '静态降级校验',
              mediaType: PhotoMediaType.motionPhoto,
              motionVideoPath: videoFile.path,
              motionDurationMs: 1500,
            ),
          ],
        );
        final interactionStore = MemoryInteractionStore();
        addTearDown(interactionStore.dispose);

        // 1) disableAnimations: true 时绝不触发实况纹理播放
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              disableAnimations: true,
            ),
            child: MaterialApp(
              home: MemoryPlayerPage(album: album, store: interactionStore),
            ),
          ),
        );
        await _pumpFrames(tester, 1800);
        expect(
          motionCalls.where((c) => c.method == 'prepare'),
          isEmpty,
          reason: 'reduceMotion 开启时不应触发实况纹理播放',
        );

        // 2) 模拟切入后台再回到前台：保持暂停态并展示 Key('theater_resume_prompt')，轻触恢复
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFrames(tester, 150);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFrames(tester, 200);

        final resumePrompt = find.byKey(const Key('theater_resume_prompt'));
        expect(resumePrompt, findsOneWidget);
        expect(find.text('轻触继续'), findsOneWidget);

        await tester.tap(resumePrompt);
        await _pumpFrames(tester, 200);
        expect(find.byKey(const Key('theater_resume_prompt')), findsNothing);

        // 3) 模拟系统音频焦点丢失事件：顶栏同步更新为静音图标并弹提示
        expect(SoundService.instance.isMuted.value, isFalse);
        expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
        expect(soundEventSink, isNotNull);

        soundEventSink!.success(<String, dynamic>{'type': 'audio_focus_lost'});
        await _pumpFrames(tester, 250);

        expect(SoundService.instance.isMuted.value, isTrue);
        expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);
        expect(find.text('声音已被其他应用占用，已切换为静音'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });
}
