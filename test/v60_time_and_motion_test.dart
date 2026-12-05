import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/local_media_picker_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/album_action_sheets.dart';
import 'package:couple_photo_prototype/widgets/card_swap_stack.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/photo_zoom_route.dart';
import 'package:couple_photo_prototype/widgets/spring_pressable.dart';
import 'package:extended_image/extended_image.dart';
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
const EventChannel _progressChannel = EventChannel(
  'couple_photo_prototype/media_progress',
);
const EventChannel _tiltChannel = EventChannel('couple_photo_prototype/tilt');

Future<File> _writeSolidPng(
  Directory dir,
  String name, {
  int width = 120,
  int height = 160,
  Color color = const Color(0xFF3A5F8A),
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(color, BlendMode.src);
  final image = await recorder.endRecording().toImage(width, height);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes.buffer.asUint8List());
  return file;
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockStreamHandler(_progressChannel, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
  });

  group('V6.0 真实拍摄时间、EXIF 摘要与数据可靠性', () {
    test('三级导入记录解码、极简 EXIF 摘要回落与 V3-V5 旧 JSON 兼容', () async {
      final exifRecord = ImportedPhotoRecord.fromMap(<Object?, Object?>{
        'path': '/private/user_photos/exif.photo',
        'width': 4032,
        'height': 3024,
        'aspectHint': 'landscape',
        'dateLabel': '2022.10.03',
        'timeLabel': '17:45',
        'createdAtMs': 1790000000000,
        'takenAtMs': 1664790300000,
        'takenTimeSource': 'exif',
        'exifSummary': '26mm · f/1.8',
      });
      final unknownRecord = ImportedPhotoRecord.fromMap(<Object?, Object?>{
        'path': '/private/user_photos/unknown.photo',
        'width': 1080,
        'height': 1920,
        'aspectHint': 'portrait',
        'dateLabel': '2026.12.03',
        'timeLabel': '18:00',
        'createdAtMs': 1796292000000,
        'takenTimeSource': 'unknown',
      });

      expect(exifRecord.takenAtMs, 1664790300000);
      expect(exifRecord.takenTimeSource, 'exif');
      expect(exifRecord.exifSummary, '26mm · f/1.8');
      expect(unknownRecord.takenAtMs, isNull);
      expect(unknownRecord.takenTimeSource, 'unknown');
      expect(unknownRecord.exifSummary, isNull);

      // 模拟无任何 V6 新字段的 V4/V5 历史 JSON
      final legacyAlbumJson = <String, dynamic>{
        'albumId': 'legacy_album',
        'title': '旧海边',
        'date': '2024.08.12',
        'subtitle': '海风',
        'coupleLabel': '我 & 你',
        'coverPhotoId': 'legacy_p1',
        'closingLine': '再来一次',
        'photos': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'legacy_p1',
            'assetPath': '/private/legacy_p1.jpg',
            'timeLabel': '18:20',
            'caption': '老照片',
            'aspectHint': 'portrait',
            'dateLabel': '2024.08.12',
            'createdAtMs': 1723458000000,
            'exifTag': '1080×1440 · Digital',
            'primaryAuraHex': '#232F40',
            'secondaryAuraHex': '#282336',
            'highlightAuraHex': '#B9CCE3',
            'isLightTone': false,
          },
        ],
      };

      String? writtenLibrary;
      String? writtenInteractions;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final args = call.arguments as Map?;
        final fileName = args?['fileName'] as String?;
        if (call.method == 'read') {
          if (fileName == 'library_state.json') {
            return jsonEncode(<String, dynamic>{'albums': [legacyAlbumJson]});
          }
          return jsonEncode(<String, dynamic>{'hearts': <String, int>{}});
        }
        if (call.method == 'write') {
          if (fileName == 'library_state.json') {
            writtenLibrary = args?['content'] as String?;
          } else {
            writtenInteractions = args?['content'] as String?;
          }
          return true;
        }
        return null;
      });

      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);

      await library.load();
      await interactions.load();

      final loaded = library.albumById('legacy_album')!.photos.single;
      expect(loaded.takenAtMs, isNull);
      expect(loaded.takenTimeSource, isNull);
      expect(loaded.exifSummary, isNull);
      expect(loaded.displayExifTag, '1080×1440 · Digital');
      expect(loaded.effectiveTakenAtMs, 1723458000000);

      await library.addPhotosToAlbum('legacy_album', [exifRecord, unknownRecord]);
      final added = library.albumById('legacy_album')!.photos;
      expect(added[1].displayExifTag, '26mm · f/1.8');
      expect(added[2].displayExifTag, '1080×1920 · Digital');

      interactions.addHearts('legacy_p1');
      await library.flushChanges();
      await interactions.flush();

      expect(
        (jsonDecode(writtenLibrary!) as Map<String, dynamic>)['schemaVersion'],
        AlbumLibraryStore.currentSchemaVersion,
      );
      expect(
        (jsonDecode(writtenInteractions!)
            as Map<String, dynamic>)['schemaVersion'],
        MemoryInteractionStore.currentSchemaVersion,
      );
    });

    test('全部时光按真实拍摄时间倒序排列，手改日期标记 manual 且优先级最高', () async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });

      final store = AlbumLibraryStore(
        extractPalette: (_) async => const ExtractedPhotoPalette(
          primaryHex: '#232F40',
          secondaryHex: '#282336',
          highlightHex: '#B9CCE3',
          isLight: false,
        ),
      );
      addTearDown(store.dispose);

      await store.load(
        initialSeedAlbum: const AlbumModel(
          albumId: 'a1',
          title: '混排测试',
          date: '2026.12.03',
          subtitle: '',
          coupleLabel: '我 & 你',
          coverPhotoId: '',
          closingLine: '',
          photos: <PhotoItem>[],
        ),
      );

      // 故意让 2023 年 EXIF 照片的 createdAtMs 最新（模拟后导入老照片）
      final y2023 = ImportedPhotoRecord(
        path: '/private/2023.photo',
        width: 1200,
        height: 1600,
        aspectHint: 'portrait',
        dateLabel: '2023.05.20',
        timeLabel: '14:00',
        createdAtMs: 1800000000000,
        takenAtMs: DateTime(2023, 5, 20, 14, 0).millisecondsSinceEpoch,
        takenTimeSource: 'exif',
        exifSummary: '35mm · f/2',
        operationId: 'op1',
        itemIndex: 0,
      );
      final y2024 = ImportedPhotoRecord(
        path: '/private/2024.photo',
        width: 1200,
        height: 1600,
        aspectHint: 'portrait',
        dateLabel: '2024.08.01',
        timeLabel: '09:30',
        createdAtMs: 1750000000000,
        takenAtMs: DateTime(2024, 8, 1, 9, 30).millisecondsSinceEpoch,
        takenTimeSource: 'media_store',
        operationId: 'op1',
        itemIndex: 1,
      );
      final y2026Unknown = ImportedPhotoRecord(
        path: '/private/2026.photo',
        width: 1080,
        height: 1920,
        aspectHint: 'portrait',
        dateLabel: '2026.01.10',
        timeLabel: '20:10',
        createdAtMs: DateTime(2026, 1, 10, 20, 10).millisecondsSinceEpoch,
        takenAtMs: null,
        takenTimeSource: 'unknown',
        operationId: 'op1',
        itemIndex: 2,
      );

      await store.addPhotosToAlbum('a1', [y2023, y2024, y2026Unknown]);

      final orderedIds =
          store.allPhotoEntries().map((e) => e.photo.id).toList();
      expect(orderedIds, [
        'import:op1:2', // 2026
        'import:op1:1', // 2024
        'import:op1:0', // 2023
      ]);

      // 手动将 2023 年老照片改为 2026.11.11，应跃升至最前且 source='manual'
      store.updatePhotoMeta(
        albumId: 'a1',
        photoId: 'import:op1:0',
        dateLabel: '2026.11.11',
      );
      final updated = store.albumById('a1')!.photos.first;
      expect(updated.takenTimeSource, 'manual');
      expect(
        store.allPhotoEntries().first.photo.id,
        'import:op1:0',
      );
    });

    test('批量改地点与日期保留每张照片原本 HH:mm、留空不覆盖并支持持久化', () async {
      String? savedJson;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final args = call.arguments as Map?;
        final fileName = args?['fileName'] as String?;
        if (call.method == 'read') {
          return fileName == 'library_state.json' ? savedJson : null;
        }
        if (call.method == 'write' && fileName == 'library_state.json') {
          savedJson = args?['content'] as String?;
          return true;
        }
        return true;
      });

      final store = AlbumLibraryStore();
      addTearDown(store.dispose);

      await store.load(
        initialSeedAlbum: const AlbumModel(
          albumId: 'trip',
          title: '旅行',
          date: '2026.12.01',
          subtitle: '',
          coupleLabel: '我 & 你',
          coverPhotoId: 'p1',
          closingLine: '',
          photos: <PhotoItem>[
            PhotoItem(
              id: 'p1',
              assetPath: 'assets/p1.jpg',
              dateLabel: '2026.12.01',
              timeLabel: '09:15',
              location: '此刻所在',
              caption: '一',
              aspectHint: 'portrait',
              isLightTone: false,
            ),
            PhotoItem(
              id: 'p2',
              assetPath: 'assets/p2.jpg',
              dateLabel: '2026.12.02',
              timeLabel: '17:40',
              location: '旧地点',
              caption: '二',
              aspectHint: 'landscape',
              isLightTone: true,
            ),
          ],
        ),
      );

      final count = store.batchUpdatePhotosMeta(
        albumPhotoIds: const <String, List<String>>{
          'trip': <String>['p1', 'p2'],
        },
        location: '青岛海边',
        dateLabel: '2025.10.02',
      );
      expect(count, 2);

      // 再次只改日期、地点留空，应保留 '青岛海边'
      final dateOnlyCount = store.batchUpdatePhotosMeta(
        albumPhotoIds: const <String, List<String>>{
          'trip': <String>['p2'],
        },
        location: '   ',
        dateLabel: '2025.10.03',
      );
      expect(dateOnlyCount, 1);

      await store.flushChanges();

      final reopened = AlbumLibraryStore();
      addTearDown(reopened.dispose);
      await reopened.load();

      final photos = reopened.albumById('trip')!.photos;
      expect(photos[0].location, '青岛海边');
      expect(photos[0].dateLabel, '2025.10.02');
      expect(photos[0].timeLabel, '09:15');
      expect(photos[0].takenTimeSource, 'manual');

      expect(photos[1].location, '青岛海边');
      expect(photos[1].dateLabel, '2025.10.03');
      expect(photos[1].timeLabel, '17:40');
      expect(photos[1].takenTimeSource, 'manual');
    });

    test('删图持久化确认后联动清理孤儿互动，写失败保护与共享路径保护', () async {
      var writeOk = false;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return writeOk;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async => true);

      final interactions = MemoryInteractionStore();
      addTearDown(interactions.dispose);
      await interactions.load();

      final library = AlbumLibraryStore(
        onPhotosDeletedCommitted: (ids) =>
            interactions.removePhotoInteractions(ids),
      );
      addTearDown(library.dispose);

      await library.load(
        initialSeedAlbum: const AlbumModel(
          albumId: 'a1',
          title: 'A1',
          date: '2026.10.01',
          subtitle: '',
          coupleLabel: '我 & 你',
          coverPhotoId: 'p1',
          closingLine: '',
          photos: <PhotoItem>[
            PhotoItem(
              id: 'p1',
              assetPath: '/private/p1.photo',
              timeLabel: '10:00',
              caption: '',
              aspectHint: 'portrait',
              isLightTone: false,
            ),
            PhotoItem(
              id: 'p_shared',
              assetPath: '/private/shared.photo',
              timeLabel: '11:00',
              caption: '',
              aspectHint: 'portrait',
              isLightTone: false,
            ),
          ],
        ),
      );

      // 另一本相册也引用了 shared.photo
      library.createAlbum(
        title: 'A2',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'p_shared',
            assetPath: '/private/shared.photo',
            timeLabel: '11:00',
            caption: '',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
        ],
      );

      interactions.addHearts('p1', count: 3);
      interactions.addWhisper(photoId: 'p1', author: '我', text: '留念');
      interactions.addHearts('p_shared', count: 2);
      expect(interactions.totalExtraHeartsNotifier.value, 5);

      // 1. 写盘失败时不得清理孤儿互动
      await expectLater(
        library.deletePhotos(albumId: 'a1', photoIds: <String>['p1']),
        throwsA(isA<AlbumDeletionException>()),
      );
      expect(interactions.extraHeartsFor('p1'), 3);
      expect(interactions.userWhispersFor('p1'), hasLength(1));

      // 2. 写盘成功后自动清理 p1 互动并保留共享照片 p_shared 互动
      writeOk = true;
      await library.deletePhotos(albumId: 'a1', photoIds: <String>['p_shared']);
      expect(interactions.extraHeartsFor('p1'), 0);
      expect(interactions.userWhispersFor('p1'), isEmpty);
      expect(interactions.extraHeartsFor('p_shared'), 2);
      expect(interactions.totalExtraHeartsNotifier.value, 2);
    });

    test('同毫秒连建 10 本相册 albumId 绝对唯一', () async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load();

      final ids = <String>{};
      for (var i = 0; i < 10; i++) {
        final album = store.createAlbum(title: '相册 $i');
        ids.add(album.albumId);
      }
      expect(ids, hasLength(10));
    });

    test('media_progress 事件流实时解码与容错', () async {
      messenger.setMockStreamHandler(
        _progressChannel,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            events.success(<String, Object>{
              'operationId': 'op-progress',
              'processed': 14,
              'total': 30,
              'succeeded': 13,
              'failed': 1,
            });
            events.endOfStream();
          },
        ),
      );

      final events =
          await MediaImportService.instance.watchImportProgress().toList();
      expect(events, hasLength(1));
      expect(events.single.operationId, 'op-progress');
      expect(events.single.processed, 14);
      expect(events.single.total, 30);
      expect(events.single.succeeded, 13);
      expect(events.single.failed, 1);
      expect(events.single.fraction, closeTo(14 / 30, 0.001));
    });
  });

  group('V6.0 低内存取色、编辑整理 UI 与丝滑手势动效', () {
    testWidgets('PhotoPaletteExtractor 通过 ImmutableBuffer.fromFilePath 提取本地图色板', (
      tester,
    ) async {
      await tester.runAsync(() async {
        PhotoPaletteExtractor.clearCache();
        final dir = await Directory.systemTemp.createTemp('v60_palette_');
        addTearDown(() => dir.delete(recursive: true));
        final file = await _writeSolidPng(
          dir,
          'sample.png',
          width: 64,
          height: 64,
          color: const Color(0xFF4C80B8),
        );
        final extracted = await PhotoPaletteExtractor.extractFromPath(file.path);
        expect(extracted.isFallback, isFalse);
        expect(PhotoPaletteExtractor.cachedFor(file.path), isNotNull);
      });
    });

    testWidgets('未知拍摄时间单张编辑展示提示，手动改日期后标记为 manual', (
      tester,
    ) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      const photo = PhotoItem(
        id: 'p_unknown',
        assetPath: 'assets/unknown.jpg',
        dateLabel: '2026.12.03',
        timeLabel: '12:00',
        caption: '旧图',
        aspectHint: 'portrait',
        takenTimeSource: 'unknown',
        isLightTone: false,
      );
      const album = AlbumModel(
        albumId: 'a_edit',
        title: '编辑',
        date: '2026.12.03',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'p_unknown',
        closingLine: '',
        photos: <PhotoItem>[photo],
      );
      await store.load(initialSeedAlbum: album);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showEditPhotoMetaDialog(
                  context,
                  libraryStore: store,
                  entry: const LibraryPhotoEntry(album: album, photo: photo),
                  theme: AdaptivePhotoTheme.fallbackDark,
                ),
                child: const Text('打开编辑'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开编辑'));
      await tester.pumpAndSettle();
      expect(find.text('时间未识别，可手动修正'), findsOneWidget);

      await tester.tap(find.text('2026.12.03'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      final saved = store.albumById('a_edit')!.photos.single;
      expect(saved.dateLabel, '2026.12.01');
      expect(saved.takenTimeSource, 'manual');
    });

    testWidgets('相册内页与全部时光多选「整理」批量改地点并即时生效', (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v60_ui_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          try {
            if (dir != null && dir.existsSync()) {
              await dir.delete(recursive: true);
            }
          } catch (_) {}
        });
      });
      final f1 = await tester.runAsync(() => _writeSolidPng(dir!, '1.png'));
      final f2 = await tester.runAsync(() => _writeSolidPng(dir!, '2.png'));

      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);

      await library.load(
        initialSeedAlbum: AlbumModel(
          albumId: 'alb1',
          title: '青岛看海',
          date: '2026.10.01',
          subtitle: '',
          coupleLabel: '我 & 你',
          coverPhotoId: 'p1',
          closingLine: '',
          photos: <PhotoItem>[
            PhotoItem(
              id: 'p1',
              assetPath: f1!.path,
              dateLabel: '2026.10.01',
              timeLabel: '08:30',
              location: '此刻所在',
              caption: '日出',
              aspectHint: 'portrait',
              isLightTone: false,
            ),
            PhotoItem(
              id: 'p2',
              assetPath: f2!.path,
              dateLabel: '2026.10.01',
              timeLabel: '18:10',
              location: '此刻所在',
              caption: '日落',
              aspectHint: 'portrait',
              isLightTone: false,
            ),
          ],
        ),
      );
      library.markIntroSeen();
      await interactions.load();

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: AlbumPage(
            albumId: 'alb1',
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('管理'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byType(GalleryPhotoCard).first);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('album_selection_more_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('album_selection_batch_edit_tile')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, '青岛八大关');
      await tester.pump();
      await tester.tap(find.text('应用'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 2));

      expect(library.albumById('alb1')!.photos.first.location, '青岛八大关');

      // 切换验证全部时光多选「整理」
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: HomeShellPage(
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('照片'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('选择'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byType(GalleryPhotoCard).first);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('timeline_selection_more_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('timeline_batch_edit_tile')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '栈桥');
      await tester.pump();
      await tester.tap(find.text('应用'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 2));

      expect(
        library.albumById('alb1')!.photos.any((p) => p.location == '栈桥'),
        isTrue,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('CardSwapStack 在 35% 前拦截、35%+ 连续快抽 10 次严格保序', (
      tester,
    ) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v60_swap_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          try {
            if (dir != null && dir.existsSync()) {
              await dir.delete(recursive: true);
            }
          } catch (_) {}
        });
      });
      final files = await tester.runAsync(
        () async => <File>[
          for (var i = 0; i < 4; i++) await _writeSolidPng(dir!, 'c$i.png'),
        ],
      );
      final photos = <PhotoItem>[
        for (var i = 0; i < 4; i++)
          PhotoItem(
            id: 'card_$i',
            assetPath: files![i].path,
            timeLabel: '12:00',
            caption: 'C$i',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
      ];

      final frontHistory = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: CardSwapStack(
                photos: photos,
                theme: AdaptivePhotoTheme.fallbackDark,
                screenWidth: 390,
                devicePixelRatio: 1.0,
                onFrontPhotoChanged: frontHistory.add,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 1. 首次点击换到 1；在进度 < 35% 时再点击应被拦截
      await tester.tap(find.byType(CardSwapStack));
      await tester.pump(); // 启动动画帧
      await tester.pump(const Duration(milliseconds: 90)); // ~23.7% < 35%
      await tester.tap(find.byType(CardSwapStack));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70)); // ~42% >= 35%
      expect(frontHistory, <int>[1]);

      // 2. 超过 35% 后连续快抽 10 次，每次先消耗启动帧再推进 160ms (~42%)
      for (var i = 0; i < 10; i++) {
        await tester.tap(find.byType(CardSwapStack));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 160));
      }
      await tester.pump(const Duration(milliseconds: 450));

      expect(
        frontHistory,
        <int>[1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3],
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('PhotoViewerPage 放大态严格锁手势与平衡下拉退场门槛', (
      tester,
    ) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockStreamHandler(
        _tiltChannel,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v60_viewer_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          try {
            if (dir != null && dir.existsSync()) {
              await dir.delete(recursive: true);
            }
          } catch (_) {}
        });
      });
      final imgFile = await tester.runAsync(
        () => _writeSolidPng(dir!, 'v.png', width: 300, height: 400),
      );

      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);

      final photo = PhotoItem(
        id: 'vp1',
        assetPath: imgFile!.path,
        timeLabel: '15:20',
        caption: '测试图',
        aspectHint: 'portrait',
        isLightTone: false,
      );
      final album = AlbumModel(
        albumId: 'va1',
        title: '看图测试',
        date: '2026.10.01',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'vp1',
        closingLine: '',
        photos: <PhotoItem>[photo],
      );
      await library.load(initialSeedAlbum: album);
      await interactions.load();

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => PhotoViewerPage(
                          entries: <LibraryPhotoEntry>[
                            LibraryPhotoEntry(album: album, photo: photo),
                          ],
                          initialIndex: 0,
                          interactionStore: interactions,
                          libraryStore: library,
                          thumbnailProviders: <String, ImageProvider>{},
                        ),
                      ),
                    );
                  },
                  child: const Text('打开看图'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.runAsync(() async {
        final provider = PhotoImageProviders.fullScreen(
          imgFile.path,
          logicalScreenWidth: 390,
          devicePixelRatio: 1.0,
        );
        await precacheImage(provider, tester.element(find.text('打开看图')));
      });

      await tester.tap(find.text('打开看图'));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      // 1. 放大至 2.0x 后，向下与向上拖拽都不得退出或翻面
      final extImg = tester.widget<ExtendedImage>(find.byType(ExtendedImage));
      final gestureState =
          (extImg.extendedImageGestureKey!
                  as GlobalKey<ExtendedImageGestureState>)
              .currentState!;
      gestureState.handleDoubleTap(
        scale: 2.0,
        doubleTapPosition: const Offset(195, 422),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(gestureState.gestureDetails?.totalScale, greaterThan(1.04));

      await tester.drag(find.byType(PhotoViewerPage), const Offset(0, 180));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      await tester.drag(find.byType(PhotoViewerPage), const Offset(0, -180));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(PhotoViewerPage), findsOneWidget);
      expect(find.text('下拉翻回正面'), findsNothing);

      // 恢复 1.0x
      gestureState.reset();
      await tester.pump(const Duration(milliseconds: 200));

      // 2. 未放大态：慢速短下拉 50dp (< 84dp) 停顿松手，物理弹簧回弹不退场
      final slowPull = await tester.startGesture(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await slowPull.moveBy(
        const Offset(0, 25),
        timeStamp: const Duration(milliseconds: 120),
      );
      await tester.pump(const Duration(milliseconds: 120));
      await slowPull.moveBy(
        const Offset(0, 25),
        timeStamp: const Duration(milliseconds: 240),
      );
      await tester.pump(const Duration(milliseconds: 120));
      await slowPull.moveBy(
        Offset.zero,
        timeStamp: const Duration(milliseconds: 360),
      );
      await tester.pump(const Duration(milliseconds: 120));
      await slowPull.up(timeStamp: const Duration(milliseconds: 480));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      // 3. 长下拉 140dp (> 84dp) 退场回到上一页
      await tester.drag(find.byType(PhotoViewerPage), const Offset(0, 140));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(PhotoViewerPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('PhotoZoomRoute 视口裁切几何精确性与 SpringPressable 分级', (
      tester,
    ) async {
      const source = Rect.fromLTWH(0, 0, 100, 100);
      final wideCovered =
          PhotoZoomRoute.computeCoveredRectForSource(source, 16 / 9);
      expect(wideCovered.height, closeTo(100.0, 0.01));
      expect(wideCovered.width, closeTo(177.78, 0.1));
      expect(wideCovered.center, source.center);

      final tallCovered =
          PhotoZoomRoute.computeCoveredRectForSource(source, 9 / 20);
      expect(tallCovered.width, closeTo(100.0, 0.01));
      expect(tallCovered.height, closeTo(222.22, 0.1));
      expect(tallCovered.center, source.center);

      var subtleTapped = 0;
      var ritualTapped = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                SpringPressable(
                  onTap: () => subtleTapped++,
                  child: const SizedBox(width: 80, height: 40, child: Text('S')),
                ),
                SpringPressable(
                  onTap: () => ritualTapped++,
                  feedbackStyle: SpringFeedbackStyle.ritual,
                  child: const SizedBox(width: 80, height: 40, child: Text('R')),
                ),
              ],
            ),
          ),
        ),
      );

      final defaultWidget = tester.widget<SpringPressable>(
        find.byType(SpringPressable).first,
      );
      expect(defaultWidget.feedbackStyle, SpringFeedbackStyle.subtle);

      await tester.tap(find.text('S'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('R'));
      await tester.pumpAndSettle();
      expect(subtleTapped, 1);
      expect(ritualTapped, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'showImportPhotosSheet 进度流常开导入完成、自动关窗并展示部分失败原因明细',
      (tester) async {
        // 1. 验证部分失败与中断文案明细
        const partialResult = MediaImportResult(
          operationId: 'op-partial',
          status: MediaImportStatus.partial,
          photos: <ImportedPhotoRecord>[
            ImportedPhotoRecord(
              path: '/private/a.photo',
              width: 100,
              height: 100,
              aspectHint: 'landscape',
              dateLabel: '2026.12.01',
              timeLabel: '10:00',
              createdAtMs: 1000,
            ),
          ],
          failureCount: 3,
          failureReasons: <String>['interrupted', 'invalid_image', 'interrupted'],
        );
        expect(
          formatImportStatusMessage(partialResult),
          '已读取 1 张，3 张未能导入（导入中途中断、包含损坏或无法识别的图片）。',
        );

        // 2. 常开 EventChannel：发出进度事件后返回部分失败结果，弹窗关闭且显示明细 Snackbar
        MockStreamHandlerEventSink? openSink;
        final activated = Completer<void>();
        final deactivated = Completer<void>();
        final importCompleter = Completer<Map<String, Object?>>();

        messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
        messenger.setMockStreamHandler(
          _progressChannel,
          MockStreamHandler.inline(
            onListen: (_, events) {
              openSink = events;
              if (!activated.isCompleted) activated.complete();
            },
            onCancel: (_) {
              if (!deactivated.isCompleted) deactivated.complete();
            },
          ),
        );
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') return <Object?>[];
          if (call.method == 'pickPhotosDetailed') {
            return importCompleter.future;
          }
          return true;
        });
        addTearDown(() {
          openSink?.endOfStream();
        });

        List<ImportedPhotoRecord>? imported;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () {
                      unawaited(
                        showImportPhotosSheet(
                          context,
                          theme: AdaptivePhotoTheme.fallbackDark,
                        ).then((value) => imported = value),
                      );
                    },
                    child: const Text('开始导入'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('开始导入'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('从手机相册选择（支持多选）'));
        for (var i = 0; i < 5 && !activated.isCompleted; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(activated.isCompleted, isTrue);

        openSink!.success(<String, Object?>{
          'operationId': 'op-live',
          'processed': 1,
          'total': 2,
          'succeeded': 1,
          'failed': 0,
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('正在收录照片'), findsOneWidget);
        expect(find.text('已收录 1 / 2'), findsOneWidget);

        openSink!.success(<String, Object?>{
          'operationId': 'op-live',
          'processed': 2,
          'total': 2,
          'succeeded': 1,
          'failed': 1,
        });
        await tester.pump();

        importCompleter.complete(<String, Object?>{
          'operationId': 'op-live',
          'status': 'partial',
          'items': <Map<String, Object?>>[
            <String, Object?>{
              'index': 0,
              'record': <String, Object?>{
                'path': '/private/ok.photo',
                'width': 120,
                'height': 160,
                'aspectHint': 'portrait',
                'dateLabel': '2026.12.03',
                'timeLabel': '12:00',
                'createdAtMs': 1796292000000,
              },
            },
            <String, Object?>{'index': 1, 'errorCode': 'invalid_image'},
          ],
        });
        for (var i = 0; i < 10 && imported == null; i++) {
          await tester.pump(const Duration(milliseconds: 30));
        }
        await tester.pumpAndSettle();

        expect(deactivated.isCompleted, isTrue);
        expect(imported, hasLength(1));
        expect(find.text('正在收录照片'), findsNothing);
        expect(
          find.text('已读取 1 张，1 张未能导入（包含损坏或无法识别的图片）。'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'showImportPhotosSheet 首帧竞态防孤儿进度弹窗且无 ValueNotifier 释放报错',
      (tester) async {
        final raceActivated = Completer<void>();
        final raceDeactivated = Completer<void>();
        final raceCompleter = Completer<Map<String, Object?>>();
        MockStreamHandlerEventSink? raceSink;

        messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
        messenger.setMockStreamHandler(
          _progressChannel,
          MockStreamHandler.inline(
            onListen: (_, events) {
              raceSink = events;
              if (!raceActivated.isCompleted) raceActivated.complete();
            },
            onCancel: (_) {
              if (!raceDeactivated.isCompleted) raceDeactivated.complete();
            },
          ),
        );
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') return <Object?>[];
          if (call.method == 'pickPhotosDetailed') {
            return raceCompleter.future;
          }
          return true;
        });
        addTearDown(() {
          raceSink?.endOfStream();
        });

        List<ImportedPhotoRecord>? imported;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () {
                      unawaited(
                        showImportPhotosSheet(
                          context,
                          theme: AdaptivePhotoTheme.fallbackDark,
                        ).then((value) => imported = value),
                      );
                    },
                    child: const Text('开始导入'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('开始导入'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('从手机相册选择（支持多选）'));
        for (var i = 0; i < 5 && !raceActivated.isCompleted; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(raceActivated.isCompleted, isTrue);

        raceSink!.success(<String, Object?>{
          'operationId': 'op-race',
          'processed': 1,
          'total': 1,
          'succeeded': 1,
          'failed': 0,
        });
        // 不推进首帧即立即完成 action()，制造首帧 builder 未调度前结束的竞态
        raceCompleter.complete(<String, Object?>{
          'operationId': 'op-race',
          'status': 'success',
          'items': <Map<String, Object?>>[
            <String, Object?>{
              'index': 0,
              'record': <String, Object?>{
                'path': '/private/race.photo',
                'width': 120,
                'height': 160,
                'aspectHint': 'portrait',
                'dateLabel': '2026.12.03',
                'timeLabel': '12:01',
                'createdAtMs': 1796292060000,
              },
            },
          ],
        });
        for (var i = 0; i < 10 && imported == null; i++) {
          await tester.pump(const Duration(milliseconds: 30));
        }
        await tester.pumpAndSettle();

        expect(raceDeactivated.isCompleted, isTrue);
        expect(imported?.single.path, '/private/race.photo');
        expect(find.text('正在收录照片'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'showImportPhotosSheet 首帧极速导入后立即弹出 showMovePhotosSheet 不被误杀且无残留遮罩',
      (tester) async {
        final raceActivated = Completer<void>();
        final raceCompleter = Completer<Map<String, Object?>>();
        MockStreamHandlerEventSink? raceSink;

        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          return call.method == 'read' ? null : true;
        });
        messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
        messenger.setMockStreamHandler(
          _progressChannel,
          MockStreamHandler.inline(
            onListen: (_, events) {
              raceSink = events;
              if (!raceActivated.isCompleted) raceActivated.complete();
            },
          ),
        );
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') return <Object?>[];
          if (call.method == 'pickPhotosDetailed') {
            return raceCompleter.future;
          }
          return true;
        });
        addTearDown(() {
          raceSink?.endOfStream();
        });

        final store = AlbumLibraryStore();
        final targetAlbum = store.createAlbum(
          title: '目标测试相册',
          subtitle: '用于验证导入归类不被误关',
          date: '2026.12.04',
          category: '旅行',
        );
        addTearDown(store.dispose);

        String? selectedAlbumId;
        var homeButtonClicks = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      TextButton(
                        onPressed: () async {
                          final records = await showImportPhotosSheet(
                            context,
                            theme: AdaptivePhotoTheme.fallbackDark,
                          );
                          if (records.isEmpty || !context.mounted) return;
                          final pickedId = await showMovePhotosSheet(
                            context,
                            libraryStore: store,
                            theme: AdaptivePhotoTheme.fallbackDark,
                          );
                          selectedAlbumId = pickedId;
                          if (pickedId != null) {
                            await store.addPhotosToAlbum(pickedId, records);
                          }
                        },
                        child: const Text('导入并归类'),
                      ),
                      TextButton(
                        onPressed: () => homeButtonClicks++,
                        child: const Text('主页响应校验'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('导入并归类'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('从手机相册选择（支持多选）'));
        for (var i = 0; i < 5 && !raceActivated.isCompleted; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(raceActivated.isCompleted, isTrue);

        // 模拟原生单张小图导入：同帧内先推进度再立即完成，不推进帧即进入 showMovePhotosSheet
        raceSink!.success(<String, Object?>{
          'operationId': 'op-move-race',
          'processed': 1,
          'total': 1,
          'succeeded': 1,
          'failed': 0,
        });
        raceCompleter.complete(<String, Object?>{
          'operationId': 'op-move-race',
          'status': 'success',
          'items': <Map<String, Object?>>[
            <String, Object?>{
              'index': 0,
              'record': <String, Object?>{
                'path': '/private/move_race.photo',
                'width': 120,
                'height': 160,
                'aspectHint': 'portrait',
                'dateLabel': '2026.12.04',
                'timeLabel': '20:00',
                'createdAtMs': 1796385600000,
              },
            },
          ],
        });

        await tester.pumpAndSettle();

        // 目标相册选择弹窗必须稳定留在栈顶，不得被残留的进度弹窗 pop 误杀
        expect(find.text('目标测试相册').hitTestable(), findsOneWidget);
        expect(find.text('正在收录照片'), findsNothing);

        await tester.tap(find.text('目标测试相册'));
        await tester.pumpAndSettle();

        expect(selectedAlbumId, targetAlbum.albumId);
        expect(store.albumById(targetAlbum.albumId)?.photos.length, 1);
        expect(find.text('正在收录照片'), findsNothing);

        // 主页不得有任何 barrierDismissible: false 残留灰遮罩，按钮必须正常可点
        await tester.tap(find.text('主页响应校验'));
        await tester.pump();
        expect(homeButtonClicks, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'PhotoViewerPage 下拉中加入第二指及反复打断回弹均可干净复位',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          return call.method == 'read' ? null : true;
        });
        messenger.setMockStreamHandler(
          _tiltChannel,
          MockStreamHandler.inline(onListen: (_, _) {}),
        );
        final dir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('v60_viewer_multitouch_'),
        );
        addTearDown(() async {
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
          await tester.runAsync(() async {
            try {
              if (dir != null && dir.existsSync()) {
                await dir.delete(recursive: true);
              }
            } catch (_) {}
          });
        });
        final imgFile = await tester.runAsync(
          () => _writeSolidPng(dir!, 'mt.png', width: 300, height: 400),
        );

        final library = AlbumLibraryStore();
        final interactions = MemoryInteractionStore();
        final hiddenSourceId = ValueNotifier<String?>(null);
        addTearDown(library.dispose);
        addTearDown(interactions.dispose);
        addTearDown(hiddenSourceId.dispose);

        final photo = PhotoItem(
          id: 'vmt1',
          assetPath: imgFile!.path,
          timeLabel: '16:10',
          caption: '多指打断测试图',
          aspectHint: 'portrait',
          isLightTone: false,
        );
        final album = AlbumModel(
          albumId: 'vmt_a1',
          title: '多指测试',
          date: '2026.12.03',
          subtitle: '',
          coupleLabel: '我 & 你',
          coverPhotoId: 'vmt1',
          closingLine: '',
          photos: <PhotoItem>[photo],
        );
        await library.load(initialSeedAlbum: album);
        await interactions.load();

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () {
                      Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => PhotoViewerPage(
                            entries: <LibraryPhotoEntry>[
                              LibraryPhotoEntry(album: album, photo: photo),
                            ],
                            initialIndex: 0,
                            interactionStore: interactions,
                            libraryStore: library,
                            thumbnailProviders: <String, ImageProvider>{},
                            hiddenSourcePhotoIdNotifier: hiddenSourceId,
                          ),
                        ),
                      );
                    },
                    child: const Text('进入看图'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.runAsync(() async {
          final provider = PhotoImageProviders.fullScreen(
            imgFile.path,
            logicalScreenWidth: 390,
            devicePixelRatio: 1.0,
          );
          await precacheImage(provider, tester.element(find.text('进入看图')));
        });

        await tester.tap(find.text('进入看图'));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
        expect(find.byType(PhotoViewerPage), findsOneWidget);

        final restRect = tester.getRect(find.byType(ExtendedImage));

        // 1. 单指下拉 60dp 后加入第二指，双指松手后应回弹复位而非卡在半退场状态
        final g1 = await tester.startGesture(
          const Offset(195, 420),
          pointer: 1,
        );
        await g1.moveBy(
          const Offset(0, 30),
          timeStamp: const Duration(milliseconds: 40),
        );
        await tester.pump();
        await g1.moveBy(
          const Offset(0, 30),
          timeStamp: const Duration(milliseconds: 80),
        );
        await tester.pump();
        expect(hiddenSourceId.value, 'vmt1');
        final pulledRect = tester.getRect(find.byType(ExtendedImage));
        expect(pulledRect.top, greaterThan(restRect.top + 40.0));

        final g2 = await tester.startGesture(
          const Offset(250, 420),
          pointer: 2,
        );
        await tester.pump();
        await g2.up(timeStamp: const Duration(milliseconds: 150));
        await tester.pump();
        await g1.up(timeStamp: const Duration(milliseconds: 180));

        for (var i = 0; i < 16; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.byType(PhotoViewerPage), findsOneWidget);
        expect(hiddenSourceId.value, isNull);
        final recoveredRect = tester.getRect(find.byType(ExtendedImage));
        expect(recoveredRect.top, closeTo(restRect.top, 0.5));
        expect(recoveredRect.height, closeTo(restRect.height, 0.5));

        // 2. 连续 5 轮反复打断下拉回弹动画，无异常且最终完整归位
        var ts = 300;
        for (var round = 0; round < 5; round++) {
          final pull = await tester.startGesture(
            const Offset(195, 420),
            pointer: 10 + round,
          );
          await pull.moveBy(
            const Offset(0, 24),
            timeStamp: Duration(milliseconds: ts += 50),
          );
          await tester.pump();
          await pull.moveBy(
            const Offset(0, 24),
            timeStamp: Duration(milliseconds: ts += 50),
          );
          await tester.pump();
          await pull.up(timeStamp: Duration(milliseconds: ts += 80));
          await tester.pump(const Duration(milliseconds: 40));

          final interrupt = await tester.startGesture(
            const Offset(195, 420),
            pointer: 30 + round,
          );
          await tester.pump();
          await interrupt.up(timeStamp: Duration(milliseconds: ts += 30));
          await tester.pump(const Duration(milliseconds: 20));
        }

        for (var i = 0; i < 18; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.byType(PhotoViewerPage), findsOneWidget);
        expect(hiddenSourceId.value, isNull);
        final finalRect = tester.getRect(find.byType(ExtendedImage));
        expect(finalRect.top, closeTo(restRect.top, 0.5));
        expect(finalRect.height, closeTo(restRect.height, 0.5));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'CardSwapStack 连抽接力旧退场牌零瞬跳，且减少动态下短拖直接归零',
      (tester) async {
        const photos = <PhotoItem>[
          PhotoItem(
            id: 'cs0',
            assetPath: 'assets/0.jpg',
            timeLabel: '09:00',
            caption: '0',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
          PhotoItem(
            id: 'cs1',
            assetPath: 'assets/1.jpg',
            timeLabel: '09:01',
            caption: '1',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
          PhotoItem(
            id: 'cs2',
            assetPath: 'assets/2.jpg',
            timeLabel: '09:02',
            caption: '2',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
          PhotoItem(
            id: 'cs3',
            assetPath: 'assets/3.jpg',
            timeLabel: '09:03',
            caption: '3',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
        ];

        final frontHistory = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: CardSwapStack(
                  photos: photos,
                  theme: AdaptivePhotoTheme.fallbackDark,
                  screenWidth: 390,
                  devicePixelRatio: 1.0,
                  onFrontPhotoChanged: frontHistory.add,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // 1. 首次抽牌推进约 47%，记录刚退场牌（cs0）此刻变换平移
        await tester.tap(find.byType(CardSwapStack));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));

        final card0Finder = find.descendant(
          of: find.byKey(const ValueKey<String>('csw_card_cs0_0')),
          matching: find.byType(Transform),
        );
        final mBefore = tester.widget<Transform>(card0Finder).transform;
        final dxBefore = mBefore.storage[12];
        final dyBefore = mBefore.storage[13];
        // 验证第 1 张处于向最后槽位与侧向弧线移动途中
        expect(dxBefore, lessThan(36.0));

        // 2. 立即连抽第 2 次打断，t=0 帧 cs0 平移应连续衔接零瞬跳
        await tester.tap(find.byType(CardSwapStack));
        await tester.pump();
        final mAfter = tester.widget<Transform>(card0Finder).transform;
        expect(mAfter.storage[12], closeTo(dxBefore, 0.5));
        expect(mAfter.storage[13], closeTo(dyBefore, 0.5));

        await tester.pumpAndSettle();
        expect(frontHistory, <int>[1, 2]);

        // 3. 减少动态下短拖（未达 30dp 阈值）松手不抽牌，1 帧即回静息位置
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: Scaffold(
                body: Center(
                  child: CardSwapStack(
                    key: const ValueKey<String>('reduced_stack'),
                    photos: photos,
                    theme: AdaptivePhotoTheme.fallbackDark,
                    screenWidth: 390,
                    devicePixelRatio: 1.0,
                    onFrontPhotoChanged: frontHistory.add,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final frontBeforeDrag = tester
            .widget<Transform>(card0Finder)
            .transform
            .storage[13];
        final shortDrag = await tester.startGesture(
          tester.getCenter(find.byType(CardSwapStack)),
        );
        await shortDrag.moveBy(
          const Offset(0, 19),
          timeStamp: const Duration(milliseconds: 120),
        );
        await tester.pump();
        await shortDrag.moveBy(
          const Offset(0, 14),
          timeStamp: const Duration(milliseconds: 280),
        );
        await tester.pump();
        expect(
          tester.widget<Transform>(card0Finder).transform.storage[13],
          greaterThan(frontBeforeDrag + 5.0),
        );

        await shortDrag.moveBy(
          Offset.zero,
          timeStamp: const Duration(milliseconds: 450),
        );
        await shortDrag.up(timeStamp: const Duration(milliseconds: 480));
        await tester.pump();
        expect(frontHistory, <int>[1, 2]);
        expect(
          tester.widget<Transform>(card0Finder).transform.storage[13],
          closeTo(frontBeforeDrag, 0.01),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      '真机极速导入复现：progress(0/1)+delayed未pump帧挂载 -> progress(1/1)+complete 绝不残留 ModalBarrier(dismissible: false) 遮罩',
      (tester) async {
        final raceActivated = Completer<void>();
        final raceCompleter = Completer<Map<String, Object?>>();
        MockStreamHandlerEventSink? raceSink;

        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          return call.method == 'read' ? null : true;
        });
        messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
        messenger.setMockStreamHandler(
          _progressChannel,
          MockStreamHandler.inline(
            onListen: (_, events) {
              raceSink = events;
              if (!raceActivated.isCompleted) raceActivated.complete();
            },
          ),
        );
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') return <Object?>[];
          if (call.method == 'pickPhotosDetailed') {
            return raceCompleter.future;
          }
          return true;
        });
        addTearDown(() {
          raceSink?.endOfStream();
        });

        final store = AlbumLibraryStore();
        final targetAlbum = store.createAlbum(
          title: '目标测试相册',
          subtitle: '用于验证极速导入后零僵尸遮罩',
          date: '2026.12.04',
          category: '旅行',
        );
        addTearDown(store.dispose);

        String? selectedAlbumId;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () async {
                      final records = await showImportPhotosSheet(
                        context,
                        theme: AdaptivePhotoTheme.fallbackDark,
                      );
                      if (records.isEmpty || !context.mounted) return;
                      final pickedId = await showMovePhotosSheet(
                        context,
                        libraryStore: store,
                        theme: AdaptivePhotoTheme.fallbackDark,
                      );
                      selectedAlbumId = pickedId;
                      if (pickedId != null) {
                        await store.addPhotosToAlbum(pickedId, records);
                      }
                    },
                    child: const Text('触发极速导入'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('触发极速导入'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('从手机相册选择（支持多选）'));
        for (var i = 0; i < 5 && !raceActivated.isCompleted; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(raceActivated.isCompleted, isTrue);

        // 精准复现真机序列：先派发 0/1 并等 microtask 让 overlay.insert 跑完但绝不 pump 帧（此时 entry.mounted == false）
        raceSink!.success(<String, Object?>{
          'operationId': 'op-zombie-repro',
          'processed': 0,
          'total': 1,
          'succeeded': 0,
          'failed': 0,
        });
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));

        // 不推进帧直接发 1/1 并完成 Future，随后立刻进入 showMovePhotosSheet
        raceSink!.success(<String, Object?>{
          'operationId': 'op-zombie-repro',
          'processed': 1,
          'total': 1,
          'succeeded': 1,
          'failed': 0,
        });
        raceCompleter.complete(<String, Object?>{
          'operationId': 'op-zombie-repro',
          'status': 'success',
          'items': <Map<String, Object?>>[
            <String, Object?>{
              'index': 0,
              'record': <String, Object?>{
                'path': '/private/zombie_repro.photo',
                'width': 120,
                'height': 160,
                'aspectHint': 'portrait',
                'dateLabel': '2026.12.04',
                'timeLabel': '21:00',
                'createdAtMs': 1796389200000,
              },
            },
          ],
        });

        await tester.pumpAndSettle();

        expect(find.text('正在收录照片'), findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is ModalBarrier &&
                !w.dismissible &&
                w.color == Colors.black54,
          ),
          findsNothing,
        );
        expect(find.text('目标测试相册').hitTestable(), findsOneWidget);

        await tester.tap(find.text('目标测试相册'));
        await tester.pumpAndSettle();

        expect(selectedAlbumId, targetAlbum.albumId);
        expect(store.albumById(targetAlbum.albumId)?.photos.length, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      '连续两次快速点击相册「加图」不叠弹多层导入弹窗也不触发并发 busy',
      (tester) async {
        final pendingListCompleter = Completer<List<Object?>>();
        var listPendingCalls = 0;

        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          return call.method == 'read' ? null : true;
        });
        messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
        messenger.setMockStreamHandler(
          _tiltChannel,
          MockStreamHandler.inline(onListen: (_, _) {}),
        );
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            listPendingCalls += 1;
            return pendingListCompleter.future;
          }
          return true;
        });
        const localGalleryChannel = MethodChannel(
          'couple_photo_prototype/local_gallery',
        );
        messenger.setMockMethodCallHandler(localGalleryChannel, (call) async {
          if (call.method == 'checkPermission') {
            return <String, Object?>{'status': 'granted'};
          }
          if (call.method == 'listBuckets') {
            return <String, Object?>{'buckets': const <Object?>[]};
          }
          if (call.method == 'listMedia') {
            return <String, Object?>{
              'items': const <Object?>[],
              'hasMore': false,
            };
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(localGalleryChannel, null);
        });

        final library = AlbumLibraryStore();
        final interactions = MemoryInteractionStore();
        addTearDown(library.dispose);
        addTearDown(interactions.dispose);
        final album = AlbumModel(
          albumId: 'reentry_a1',
          title: '防重入相册',
          date: '2026.12.04',
          subtitle: '测试连点',
          coupleLabel: '我 & 你',
          coverPhotoId: '',
          closingLine: '',
          photos: const <PhotoItem>[],
        );
        await library.load(initialSeedAlbum: album);
        await interactions.load();

        await tester.pumpWidget(
          MaterialApp(
            home: AlbumPage(
              albumId: album.albumId,
              libraryStore: library,
              interactionStore: interactions,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final addBtn = find.text('加图').first;
        await tester.tap(addBtn);
        await tester.pump();
        await tester.tap(addBtn, warnIfMissed: false);
        await tester.pump();

        expect(listPendingCalls, 1);

        pendingListCompleter.complete(const <Object?>[]);
        await tester.pumpAndSettle();

        expect(find.byType(LocalMediaPickerPage), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
