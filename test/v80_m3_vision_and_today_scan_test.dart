import 'dart:convert';

import 'package:couple_photo_prototype/data/love_bucket_list_catalog.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/bucket_list_model.dart';
import 'package:couple_photo_prototype/models/vision_cluster_model.dart';
import 'package:couple_photo_prototype/pages/today_capture_scan_page.dart';
import 'package:couple_photo_prototype/pages/vision_cluster_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/local_media_gallery_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/offline_vision_service.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _visionChannel = MethodChannel(
  'couple_photo_prototype/vision_index',
);
const MethodChannel _localGalleryChannel = MethodChannel(
  'couple_photo_prototype/local_gallery',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);

final Uint8List _kTinyPng = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

Future<void> _pumpFrames(WidgetTester tester, int ms) async {
  const step = 50;
  for (var elapsed = 0; elapsed < ms; elapsed += step) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_visionChannel, null);
    messenger.setMockMethodCallHandler(_localGalleryChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    LocalMediaGalleryService.instance.clearThumbnailCache();
    OfflineVisionService.instance.setEnabled(true);
  });

  group('PhotoItem AI 字段兼容 & 恋爱 100 件小事目录与 RitualsStore 持久化', () {
    test('PhotoItem autoTags/mutedAutoTags/faceCount/aiModelVersion 向后兼容与永久排除', () {
      const legacy = PhotoItem(
        id: 'p_old',
        assetPath: '/data/user_photos/a.jpg',
        timeLabel: '12:00',
        caption: '旧图',
        aspectHint: 'portrait',
      );
      final legacyJson = legacy.toJson();
      expect(legacyJson.containsKey('autoTags'), isFalse);
      expect(legacyJson.containsKey('mutedAutoTags'), isFalse);
      expect(legacyJson.containsKey('faceCount'), isFalse);
      expect(legacyJson.containsKey('aiModelVersion'), isFalse);

      final tagged = legacy.copyWith(
        autoTags: const <String>['scenery', 'couple'],
        faceCount: 2,
        aiModelVersion: 1,
      );
      expect(tagged.isCouplePhoto, isTrue);
      expect(tagged.matchesVisionCategory(VisionCategory.scenery), isTrue);

      final muted = tagged.copyWith(mutedAutoTags: const <String>['couple']);
      expect(muted.isCouplePhoto, isFalse);
      expect(muted.effectiveAutoTags, const <String>['scenery']);

      final roundTrip = PhotoItem.fromJson(muted.toJson());
      expect(roundTrip.autoTags, const <String>['scenery', 'couple']);
      expect(roundTrip.mutedAutoTags, const <String>['couple']);
      expect(roundTrip.faceCount, 2);
      expect(roundTrip.aiModelVersion, 1);
      expect(roundTrip.isCouplePhoto, isFalse);
    });

    test('LoveBucketCatalog 严格两卷 10 篇章 × 20 条 = 200 条，RitualsStore 全 CRUD 落盘往返', () async {
      expect(LoveBucketCatalog.volume1.length, 100);
      expect(LoveBucketCatalog.volume2.length, 100);
      expect(LoveBucketCatalog.all.length, 200);
      expect(LoveBucketCatalog.all.map((e) => e.id).toSet().length, 200);
      expect(LoveBucketCatalog.volume1.first.codeLabel, 'NO.001');
      expect(LoveBucketCatalog.volume1.last.codeLabel, 'NO.100');
      expect(LoveBucketCatalog.volume2.first.codeLabel, 'NO.101');
      expect(LoveBucketCatalog.volume2.last.codeLabel, 'NO.200');

      for (final chapter in BucketChapter.values) {
        expect(
          LoveBucketCatalog.byChapter(chapter).length,
          20,
          reason: '${chapter.label} 应包含 20 条内置小事',
        );
      }

      final disk = <String, String>{};
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final args = call.arguments as Map?;
        final fileName = args?['fileName'] as String? ?? '';
        if (call.method == 'readDetailed') {
          final c = disk[fileName];
          return <String, dynamic>{'ok': true, 'exists': c != null, 'content': c};
        }
        if (call.method == 'writeDetailed') {
          disk[fileName] = args?['content'] as String? ?? '';
          return <String, dynamic>{'ok': true};
        }
        return true;
      });

      final store = RitualsStore();
      addTearDown(store.dispose);
      await store.load();

      await store.completeBucketItem(
        itemId: 'bucket_001',
        photoId: 'p_sea',
        albumId: 'album_1',
        photoPathSnapshot: '/data/user_photos/sea.jpg',
        note: '超美日落',
      );
      expect(store.bucketList.isCompleted('bucket_001'), isTrue);
      expect(store.bucketList.completionOf('bucket_001')?.note, '超美日落');

      await store.updateBucketNote('bucket_001', '橘子海晚霞');
      expect(store.bucketList.completionOf('bucket_001')?.note, '橘子海晚霞');

      final custom = await store.addCustomBucketItem(
        title: '一起去冰岛看极光',
        subtitle: '冬日心愿',
        chapter: BucketChapter.travel,
      );
      expect(store.bucketList.customItems.length, 1);
      expect(
        await store.updateCustomBucketItem(custom.id, title: '去冰岛追极光'),
        isTrue,
      );

      await store.toggleHideBucketItem('bucket_002', hidden: true);
      expect(store.bucketList.isHidden('bucket_002'), isTrue);
      final visibleMerged = LoveBucketCatalog.mergedItems(store.bucketList);
      expect(visibleMerged.length, 100); // 100 - 1 hidden + 1 custom

      // 冷启动新 store 验证持久化完整恢复
      final store2 = RitualsStore();
      addTearDown(store2.dispose);
      await store2.load();
      expect(store2.bucketList.isCompleted('bucket_001'), isTrue);
      expect(store2.bucketList.completionOf('bucket_001')?.note, '橘子海晚霞');
      expect(store2.bucketList.customItems.single.title, '去冰岛追极光');
      expect(store2.bucketList.isHidden('bucket_002'), isTrue);

      await store2.uncompleteBucketItem('bucket_001');
      expect(store2.bucketList.isCompleted('bucket_001'), isFalse);
      expect(await store2.removeCustomBucketItem(custom.id), isTrue);
      expect(store2.bucketList.customItems, isEmpty);
      expect(jsonDecode(disk['rituals_state.json']!), isA<Map<String, dynamic>>());
    });
  });

  group('OfflineVisionService、AlbumLibraryStore 视觉索引与隐私隔离', () {
    test('端侧空闲识图、SQLite 索引同步严格排除回收站与暗室，原地写标签不清空排序缓存', () async {
      final analyzedIds = <String>[];
      List<Map<Object?, Object?>>? lastUpserts;
      List<String>? lastRemovals;

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return true;
      });
      messenger.setMockMethodCallHandler(_visionChannel, (call) async {
        switch (call.method) {
          case 'analyzeBatch':
            final items = (call.arguments as Map)['items'] as List;
            final results = <Map<String, dynamic>>[];
            for (final raw in items) {
              final map = raw as Map;
              final id = map['photoId'] as String;
              analyzedIds.add(id);
              results.add(<String, dynamic>{
                'photoId': id,
                'autoTags': id == 'p_food'
                    ? <String>['food']
                    : <String>['scenery', 'couple'],
                'faceCount': id == 'p_food' ? 0 : 2,
              });
            }
            return <String, dynamic>{'supported': true, 'results': results};
          case 'syncSearchIndex':
            final args = call.arguments as Map;
            lastUpserts = (args['upserts'] as List).cast<Map<Object?, Object?>>();
            lastRemovals = (args['removePhotoIds'] as List).cast<String>();
            return <String, dynamic>{
              'ok': true,
              'indexedCount': lastUpserts!.length,
              'engine': 'fts5',
            };
          case 'querySearchIndex':
            return <String, dynamic>{
              'engine': 'fts5',
              'matches': <Map<String, dynamic>>[
                <String, dynamic>{
                  'photoId': 'p_food',
                  'albumId': 'a1',
                  'matchedField': 'autoTags',
                },
              ],
            };
          default:
            return <String, dynamic>{'ok': true};
        }
      });

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      final album = lib.createAlbum(
        title: '夏日记录',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'p_couple',
            assetPath: '/data/user_photos/couple.jpg',
            timeLabel: '16:00',
            caption: '海边合影',
            aspectHint: 'portrait',
          ),
          PhotoItem(
            id: 'p_food',
            assetPath: '/data/user_photos/cake.jpg',
            timeLabel: '18:00',
            caption: '甜品店',
            aspectHint: 'square',
          ),
          PhotoItem(
            id: 'p_trash',
            assetPath: '/data/user_photos/trash.jpg',
            timeLabel: '19:00',
            caption: '回收站图',
            aspectHint: 'square',
          ),
          PhotoItem(
            id: 'p_vault',
            assetPath: '/data/private_vault/secret.wyv',
            timeLabel: '23:00',
            caption: '暗室图',
            aspectHint: 'square',
          ),
        ],
      );
      await lib.softDeletePhotos(
        albumId: album.albumId,
        photoIds: const <String>['p_trash'],
      );

      final beforeRev = lib.libraryRevision;
      final vision = OfflineVisionService();
      await vision.scheduleIdleIndexing(lib, mem);

      // 回收站与暗室绝不进入推理与检索索引
      expect(analyzedIds, containsAll(<String>['p_couple', 'p_food']));
      expect(analyzedIds, isNot(contains('p_trash')));
      expect(analyzedIds, isNot(contains('p_vault')));
      expect(lib.libraryRevision, beforeRev, reason: '原地写视觉结果不应递增 libraryRevision 清空排序缓存');

      expect(lastUpserts, isNotNull);
      final indexedIds = lastUpserts!.map((e) => e['photoId']).toSet();
      expect(indexedIds, containsAll(<String>['p_couple', 'p_food']));
      expect(indexedIds, isNot(contains('p_trash')));
      expect(indexedIds, isNot(contains('p_vault')));
      expect(lastRemovals, contains('p_trash'));

      expect(lib.publicCouplePhotos().map((e) => e.photo.id), <String>['p_couple']);
      expect(
        lib.publicPhotosForVisionCategory(VisionCategory.food).map((e) => e.photo.id),
        <String>['p_food'],
      );

      final matches = await vision.querySearchIndex('美食');
      expect(matches.single.photoId, 'p_food');
      expect(matches.single.matchedField, 'autoTags');
    });
  });

  group('VisionClusterPage & TodayCaptureScanPage 交互与 320dp 零溢出测试', () {
    testWidgets('VisionClusterPage 长按移出分类永久生效', (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return true;
      });
      messenger.setMockMethodCallHandler(_visionChannel, (call) async {
        return <String, dynamic>{'ok': true, 'indexedCount': 0, 'engine': 'fts5'};
      });

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();
      lib.createAlbum(
        title: '美食志',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'p_cake',
            assetPath: '/tmp/cake.jpg',
            timeLabel: '14:00',
            caption: '芝士蛋糕',
            aspectHint: 'square',
            autoTags: <String>['food'],
          ),
        ],
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: VisionClusterPage(
            theme: theme,
            libraryStore: lib,
            interactionStore: mem,
            category: VisionCategory.food,
          ),
        ),
      );
      await _pumpFrames(tester, 300);

      expect(
        find.byKey(const ValueKey<String>('vision_cluster_photo_p_cake')),
        findsOneWidget,
      );
      await tester.longPress(
        find.byKey(const ValueKey<String>('vision_cluster_photo_p_cake')),
      );
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('vision_cluster_mute_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('vision_cluster_mute_confirm_btn')));
      await _pumpFrames(tester, 300);

      expect(
        find.byKey(const ValueKey<String>('vision_cluster_photo_p_cake')),
        findsNothing,
      );
      expect(lib.publicPhotosForVisionCategory(VisionCategory.food), isEmpty);
    });

    testWidgets('TodayCaptureScanPage 智能分类、全选本类、动图角标、导入回传预计算标签及 320dp 零溢出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      List<String>? importedUris;

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return true;
      });
      messenger.setMockMethodCallHandler(_localGalleryChannel, (call) async {
        switch (call.method) {
          case 'checkPermission':
            return <String, dynamic>{'status': 'granted'};
          case 'listMediaInRange':
            final includeSs = (call.arguments as Map)['includeScreenshots'] == true;
            return <String, dynamic>{
              'totalCount': includeSs ? 3 : 2,
              'items': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 't1',
                  'uri': 'content://media/external/images/media/101',
                  'displayName': 'today_couple.jpg',
                  'mimeType': 'image/jpeg',
                  'width': 1080,
                  'height': 1440,
                  'dateModifiedSec': nowMs ~/ 1000,
                  'dateTakenMs': nowMs,
                  'sizeBytes': 204800,
                  'isScreenshot': false,
                  'quickMediaKind': 'still',
                },
                <String, dynamic>{
                  'id': 't2',
                  'uri': 'content://media/external/images/media/102',
                  'displayName': 'today_food.jpg',
                  'mimeType': 'image/jpeg',
                  'width': 1080,
                  'height': 1080,
                  'dateModifiedSec': nowMs ~/ 1000,
                  'dateTakenMs': nowMs - 60000,
                  'sizeBytes': 153600,
                  'isScreenshot': false,
                  'quickMediaKind': 'still',
                },
                if (includeSs)
                  <String, dynamic>{
                    'id': 't3',
                    'uri': 'content://media/external/images/media/103',
                    'displayName': 'screenshot.png',
                    'mimeType': 'image/png',
                    'width': 1080,
                    'height': 2400,
                    'dateModifiedSec': nowMs ~/ 1000,
                    'dateTakenMs': nowMs - 120000,
                    'sizeBytes': 99000,
                    'isScreenshot': true,
                    'quickMediaKind': 'still',
                  },
              ],
            };
          case 'loadThumbnail':
            return _kTinyPng;
          case 'probeAnimatedBatch':
            return <String, dynamic>{
              'kinds': <String, String>{
                't1': 'motion_photo',
                't2': 'still',
              },
            };
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(_visionChannel, (call) async {
        if (call.method == 'analyzeBatch') {
          return <String, dynamic>{
            'supported': true,
            'results': <Map<String, dynamic>>[
              <String, dynamic>{
                'photoId': 't1',
                'autoTags': <String>['couple', 'scenery'],
                'faceCount': 2,
              },
              <String, dynamic>{
                'photoId': 't2',
                'autoTags': <String>['food'],
                'faceCount': 0,
              },
            ],
          };
        }
        return <String, dynamic>{'ok': true};
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'importUrisDetailed') {
          importedUris = ((call.arguments as Map)['uris'] as List).cast<String>();
          return <String, dynamic>{
            'operationId': 'op_today_1',
            'status': 'success',
            'items': <Map<String, dynamic>>[
              <String, dynamic>{
                'index': 0,
                'record': <String, dynamic>{
                  'path': '/data/user_photos/today_couple_imported.jpg',
                  'width': 1080,
                  'height': 1440,
                  'aspectHint': 'portrait',
                  'dateLabel': '2026.12.05',
                  'timeLabel': '18:00',
                  'createdAtMs': nowMs,
                  'mediaType': 'motion_photo',
                },
              },
            ],
          };
        }
        return null;
      });

      final lib = AlbumLibraryStore();
      addTearDown(lib.dispose);
      await lib.load();
      final targetAlbum = lib.createAlbum(
        title: '今日胶片',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'existing_food',
            assetPath: '/data/user_photos/existing.jpg',
            timeLabel: '17:59',
            caption: '',
            aspectHint: 'square',
            takenAtMs: nowMs - 60000,
            fileSizeBytes: 153600,
          ),
        ],
      );

      TodayCaptureImportResult? importResult;
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(
              textScaler: const TextScaler.linear(1.5),
            ),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                key: const Key('open_today_scan'),
                onPressed: () async {
                  importResult = await openTodayCaptureScanPage(
                    context,
                    theme: theme,
                    libraryStore: lib,
                    initialAlbumId: targetAlbum.albumId,
                  );
                },
                child: const Text('Scan'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_today_scan')));
      await _pumpFrames(tester, 500);

      // 校验 320dp @1.5x 零溢出 + 动图角标 + 已收录标识 + AI 智能分类胶囊
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey<String>('today_scan_badge_t1')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('today_scan_imported_t2')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('today_scan_cat_couple')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('today_scan_cat_food')), findsOneWidget);

      // 切到「双人合照」分类 -> 一键全选本类 -> 导入
      await tester.tap(find.byKey(const ValueKey<String>('today_scan_cat_couple')));
      await _pumpFrames(tester, 200);
      expect(find.byKey(const ValueKey<String>('today_scan_tile_t1')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('today_scan_tile_t2')), findsNothing);

      await tester.tap(find.byKey(const Key('today_scan_select_all_btn')));
      await _pumpFrames(tester, 150);
      expect(find.text('导入(1)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('today_scan_import_btn')));
      await _pumpFrames(tester, 400);

      expect(importedUris, <String>['content://media/external/images/media/101']);
      expect(importResult, isNotNull);
      expect(importResult!.targetAlbumId, targetAlbum.albumId);
      expect(importResult!.records.length, 1);
      final meta = importResult!.visionBySourceUri[
          'content://media/external/images/media/101'];
      expect(meta, isNotNull);
      expect(meta!.faceCount, 2);
      expect(meta.autoTags, containsAll(<String>['couple', 'scenery']));
      expect(importResult!.visionByRecordIndex[0]?.faceCount, 2);
    });
  });
}
