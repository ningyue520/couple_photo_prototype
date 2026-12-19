import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/motion_playback_preferences.dart';
import 'package:couple_photo_prototype/services/offline_vision_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/offline_pinyin_helper.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _visionChannel = MethodChannel(
  'couple_photo_prototype/vision_index',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);

Future<void> _pumpFrames(WidgetTester tester, int ms) async {
  const step = 50;
  for (var elapsed = 0; elapsed < ms; elapsed += step) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Map<String, String> disk;

  setUp(() {
    disk = <String, String>{};
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final fileName = (args?['fileName'] as String?) ?? 'library_state.json';
      switch (call.method) {
        case 'read':
          return disk[fileName];
        case 'readDetailed':
          final content = disk[fileName];
          return <String, dynamic>{
            'ok': true,
            'exists': content != null,
            'content': content,
          };
        case 'write':
          disk[fileName] = args!['content'] as String;
          return true;
        case 'writeDetailed':
          disk[fileName] = args!['content'] as String;
          return <String, dynamic>{'ok': true};
        default:
          return true;
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_visionChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    OfflineVisionService.instance.setEnabled(true);
  });

  group('1. PhotoItem 人脸焦点 & AlbumModel 自定义排序模型向下兼容', () {
    test('PhotoItem focusX/focusY 仅非空序列化，smartAlignment 钳位且防御非有限值', () {
      const legacy = PhotoItem(
        id: 'p_legacy',
        assetPath: '/tmp/legacy.jpg',
        timeLabel: '12:00',
        caption: '旧照',
        aspectHint: 'portrait',
      );
      expect(legacy.hasFaceFocus, isFalse);
      expect(legacy.smartAlignment, Alignment.center);
      final legacyJson = legacy.toJson();
      expect(legacyJson.containsKey('focusX'), isFalse);
      expect(legacyJson.containsKey('focusY'), isFalse);

      final focused = legacy.copyWith(focusX: 0.35, focusY: -0.42);
      expect(focused.hasFaceFocus, isTrue);
      expect(focused.smartAlignment.x, closeTo(0.35, 1e-6));
      expect(focused.smartAlignment.y, closeTo(-0.42, 1e-6));

      final roundTrip = PhotoItem.fromJson(focused.toJson());
      expect(roundTrip.hasFaceFocus, isTrue);
      expect(roundTrip.focusX, closeTo(0.35, 1e-6));
      expect(roundTrip.focusY, closeTo(-0.42, 1e-6));
      expect(roundTrip.smartAlignment, const Alignment(0.35, -0.42));

      // 越界与 NaN/Infinity 安全钳位与降级
      final clamped = legacy.copyWith(focusX: 2.8, focusY: -3.4);
      expect(clamped.focusX, 1.0);
      expect(clamped.focusY, -1.0);
      expect(clamped.smartAlignment, const Alignment(1.0, -1.0));

      final badRaw = PhotoItem.fromJson(<String, dynamic>{
        ...legacyJson,
        'focusX': double.nan,
        'focusY': double.infinity,
      });
      expect(badRaw.hasFaceFocus, isFalse);
      expect(badRaw.smartAlignment, Alignment.center);

      final cleared = focused.copyWith(clearFaceFocus: true);
      expect(cleared.hasFaceFocus, isFalse);
      expect(cleared.toJson().containsKey('focusX'), isFalse);
    });

    test('AlbumModel customOrderEnabled 向后兼容默认 false 且仅开启时落盘', () {
      const album = AlbumModel(
        albumId: 'alb_1',
        title: '洱海环游',
        date: '2026.05.20',
        subtitle: '风很轻',
        coupleLabel: '我 & 你',
        coverPhotoId: '',
        closingLine: '下次再去',
        photos: <PhotoItem>[],
      );
      expect(album.customOrderEnabled, isFalse);
      expect(album.toJson().containsKey('customOrderEnabled'), isFalse);

      final custom = album.copyWith(customOrderEnabled: true);
      expect(custom.toJson()['customOrderEnabled'], isTrue);

      final restored = AlbumModel.fromJson(custom.toJson());
      expect(restored.customOrderEnabled, isTrue);

      final legacyRestored = AlbumModel.fromJson(album.toJson());
      expect(legacyRestored.customOrderEnabled, isFalse);
    });
  });

  group('2. V10 体验偏好持久化、纪念日开场仪式与旧库零破坏迁移', () {
    test('全部 V10 偏好默认安全值、读写持久化往返及旧版 JSON 迁移兼容', () async {
      // 模拟旧版 V9 JSON（不含任何 V10 新字段）
      disk['library_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': 3,
        'categories': <String>['旅行', '日常'],
        'coupleLabel': '小满 & 阿泽',
        'anniversaryDate': '2024.05.20',
        'hasSeenIntro': true,
        'albums': <Map<String, dynamic>>[],
      });

      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load();

      // 验证全部 V10 偏好安全默认值
      expect(store.alwaysShowIntroRitual, isFalse);
      expect(store.lastAnniversaryIntroDate, isNull);
      expect(store.pinchDetentSoundEnabled, isTrue);
      expect(store.viewerDoubleTapZooms, isTrue);
      expect(store.privacyRecentsBlurEnabled, isFalse);
      expect(store.vaultFaceDownLockEnabled, isTrue);

      // 纪念日当日首次自动触发开场仪式，标记后同日不再重复触发，次年同日再次触发
      final anniv2026 = DateTime(2026, 5, 20, 9, 0);
      final normalDay = DateTime(2026, 5, 21, 9, 0);
      expect(store.shouldShowAnniversaryIntroToday(anniv2026), isTrue);
      expect(store.shouldShowAnniversaryIntroToday(normalDay), isFalse);

      store.markAnniversaryIntroShownToday(anniv2026);
      expect(store.lastAnniversaryIntroDate, '2026.05.20');
      expect(store.shouldShowAnniversaryIntroToday(anniv2026), isFalse);
      expect(
        store.shouldShowAnniversaryIntroToday(DateTime(2027, 5, 20, 8, 0)),
        isTrue,
      );

      // 修改全部 V10 偏好并落盘
      store.setAlwaysShowIntroRitual(true);
      store.setPinchDetentSoundEnabled(false);
      store.setViewerDoubleTapZooms(false);
      store.setPrivacyRecentsBlurEnabled(true);
      store.setVaultFaceDownLockEnabled(false);
      await store.flushChanges();

      // 冷启新实例验证完整持久化回环
      final reloaded = AlbumLibraryStore();
      addTearDown(reloaded.dispose);
      await reloaded.load();

      expect(reloaded.alwaysShowIntroRitual, isTrue);
      expect(reloaded.lastAnniversaryIntroDate, '2026.05.20');
      expect(reloaded.shouldShowAnniversaryIntroToday(anniv2026), isFalse);
      expect(reloaded.pinchDetentSoundEnabled, isFalse);
      expect(reloaded.viewerDoubleTapZooms, isFalse);
      expect(reloaded.privacyRecentsBlurEnabled, isTrue);
      expect(reloaded.vaultFaceDownLockEnabled, isFalse);
    });
  });

  group('3. 相册拖拽重排、时间校正、人脸焦点回写与离线识图桥接', () {
    test('reorderAlbumPhotos 持久化自定义顺序，resetAlbumPhotoOrderToChronological 恢复按时间排序', () async {
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load();

      final album = store.createAlbum(
        title: '云南行',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p1',
            assetPath: '/data/photos/p1.jpg',
            timeLabel: '09:00',
            dateLabel: '2025.05.01',
            caption: '第一帧',
            aspectHint: 'portrait',
            takenAtMs: DateTime(2025, 5, 1, 9, 0).millisecondsSinceEpoch,
            takenTimeSource: 'exif',
          ),
          PhotoItem(
            id: 'p2',
            assetPath: '/data/photos/p2.jpg',
            timeLabel: '12:00',
            dateLabel: '2025.05.01',
            caption: '第二帧',
            aspectHint: 'portrait',
            takenAtMs: DateTime(2025, 5, 1, 12, 0).millisecondsSinceEpoch,
            takenTimeSource: 'exif',
          ),
          PhotoItem(
            id: 'p3',
            assetPath: '/data/photos/p3.jpg',
            timeLabel: '18:00',
            dateLabel: '2025.05.01',
            caption: '第三帧',
            aspectHint: 'portrait',
            takenAtMs: DateTime(2025, 5, 1, 18, 0).millisecondsSinceEpoch,
            takenTimeSource: 'exif',
          ),
        ],
      );

      expect(store.reorderAlbumPhotos(album.albumId, 0, 2), isTrue);
      var current = store.albumById(album.albumId)!;
      expect(current.customOrderEnabled, isTrue);
      expect(current.photos.map((p) => p.id), <String>['p2', 'p3', 'p1']);
      await store.flushChanges();

      // 冷启恢复顺序持久化校验
      final reloaded = AlbumLibraryStore();
      addTearDown(reloaded.dispose);
      await reloaded.load();
      final persisted = reloaded.albumById(album.albumId)!;
      expect(persisted.customOrderEnabled, isTrue);
      expect(persisted.photos.map((p) => p.id), <String>['p2', 'p3', 'p1']);

      // 一键恢复按时间顺序
      expect(reloaded.resetAlbumPhotoOrderToChronological(album.albumId), isTrue);
      final chrono = reloaded.albumById(album.albumId)!;
      expect(chrono.customOrderEnabled, isFalse);
      expect(chrono.photos.map((p) => p.id), <String>['p1', 'p2', 'p3']);

      // 单图时间校正 updatePhotoTakenAt
      final correctedTs = DateTime(2024, 10, 1, 17, 45).millisecondsSinceEpoch;
      expect(
        reloaded.updatePhotoTakenAt(album.albumId, 'p3', correctedTs),
        isTrue,
      );
      final updatedP3 = reloaded
          .albumById(album.albumId)!
          .photos
          .firstWhere((p) => p.id == 'p3');
      expect(updatedP3.dateLabel, '2024.10.01');
      expect(updatedP3.timeLabel, '17:45');
      expect(updatedP3.takenAtMs, correctedTs);
      expect(updatedP3.takenTimeSource, 'manual');
    });

    test('OfflineVisionService 自动解析原生 focusX/focusY 并原地落库，严禁触碰暗室且不清空排序缓存', () async {
      messenger.setMockMethodCallHandler(_visionChannel, (call) async {
        switch (call.method) {
          case 'analyzeBatch':
            final items = (call.arguments as Map)['items'] as List;
            return <String, dynamic>{
              'supported': true,
              'results': items.map((raw) {
                final m = raw as Map;
                final id = m['photoId'] as String;
                return <String, dynamic>{
                  'photoId': id,
                  'autoTags': <String>['couple', 'scenery'],
                  'faceCount': 2,
                  'focusX': 0.18,
                  'focusY': -0.26,
                };
              }).toList(),
            };
          case 'syncSearchIndex':
            return <String, dynamic>{'ok': true, 'indexedCount': 1, 'engine': 'fts5'};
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
        title: '双人漫步',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'p_face',
            assetPath: '/data/user_photos/face_couple.jpg',
            timeLabel: '16:30',
            caption: '笑脸合照',
            aspectHint: 'portrait',
          ),
          PhotoItem(
            id: 'p_vault_hidden',
            assetPath: '/data/private_vault/hidden.wyv',
            timeLabel: '22:00',
            caption: '暗室',
            aspectHint: 'portrait',
          ),
        ],
      );

      final beforeRev = lib.libraryRevision;
      final vision = OfflineVisionService();
      await vision.scheduleIdleIndexing(lib, mem);

      expect(lib.libraryRevision, beforeRev);
      final updatedFace = lib
          .albumById(album.albumId)!
          .photos
          .firstWhere((p) => p.id == 'p_face');
      expect(updatedFace.hasFaceFocus, isTrue);
      expect(updatedFace.focusX, closeTo(0.18, 1e-4));
      expect(updatedFace.focusY, closeTo(-0.26, 1e-4));
      expect(updatedFace.smartAlignment, const Alignment(0.18, -0.26));

      // 即使显式传暗室路径给 applyPhotoFaceFocusResults 也必须被忽略
      final vaultUpdated = lib.applyPhotoFaceFocusResults(<
        String,
        ({double focusX, double focusY})
      >{
        '/data/private_vault/hidden.wyv': (focusX: 0.5, focusY: -0.5),
      });
      expect(vaultUpdated, 0);
    });
  });

  group('4. 全离线拼音引擎（< 60KB）、那年今日与 7 色主色调搜图', () {
    test('offline_pinyin_helper.dart 体积严格 < 60KB，覆盖全拼/首字母/多音字/中英混合与高亮区间', () {
      final file = File('lib/utils/offline_pinyin_helper.dart');
      expect(file.existsSync(), isTrue);
      expect(
        file.lengthSync(),
        lessThan(60 * 1024),
        reason: '离线拼音映射表文件体积必须严格 < 60KB',
      );

      // 全拼与首字母
      expect(OfflinePinyinHelper.toFullPinyin('大理'), 'dali');
      expect(OfflinePinyinHelper.toInitials('大理'), 'dl');
      expect(OfflinePinyinHelper.toInitials('海边日落'), 'hbrl');

      expect(OfflinePinyinHelper.matches('大理古城', 'dali'), isTrue);
      expect(OfflinePinyinHelper.matches('大理古城', 'dl'), isTrue);
      expect(OfflinePinyinHelper.matches('大理古城', 'dlgc'), isTrue);
      expect(OfflinePinyinHelper.matches('海边晚霞', 'hb'), isTrue);
      expect(OfflinePinyinHelper.matches('海边晚霞', 'haibian'), isTrue);
      expect(OfflinePinyinHelper.matches('海边晚霞', 'hbwx'), isTrue);

      // 前缀边打字边搜 + 中英混合
      expect(OfflinePinyinHelper.matches('大理洱海', 'dal'), isTrue);
      expect(OfflinePinyinHelper.matches('大理古城', 'dali古城'), isTrue);
      expect(OfflinePinyinHelper.matches('海边咖啡', '海bian'), isTrue);
      expect(OfflinePinyinHelper.matches('2026大理', '2026dl'), isTrue);

      // 多音字地名
      expect(OfflinePinyinHelper.matches('重庆洪崖洞', 'chongqing'), isTrue);
      expect(OfflinePinyinHelper.matches('重庆洪崖洞', 'cq'), isTrue);
      expect(OfflinePinyinHelper.matches('厦门鼓浪屿', 'xiamen'), isTrue);
      expect(OfflinePinyinHelper.matches('厦门鼓浪屿', 'xm'), isTrue);
      expect(OfflinePinyinHelper.matches('成都宽窄巷子', 'cd'), isTrue);
      expect(OfflinePinyinHelper.matches('长沙橘子洲', 'changsha'), isTrue);

      // 精准高亮区间
      final range1 = OfflinePinyinHelper.findMatchRange('在大理看洱海', 'dl');
      expect(range1, isNotNull);
      expect('在大理看洱海'.substring(range1!.start, range1.end), '大理');

      final range2 = OfflinePinyinHelper.findMatchRange('海边日落合照', 'riluo');
      expect(range2, isNotNull);
      expect('海边日落合照'.substring(range2!.start, range2.end), '日落');

      // 不误匹配无关词
      expect(OfflinePinyinHelper.matches('大理古城', 'beijing'), isFalse);
    });

    test('findOnThisDayMemories 严格排除当年、回收站、暗室与未知时间，支持闰年 2.29 回退', () async {
      final lib = AlbumLibraryStore();
      addTearDown(lib.dispose);
      await lib.load();

      final album = lib.createAlbum(
        title: '岁月归档',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_2024_hit',
            assetPath: '/data/photos/2024.jpg',
            dateLabel: '2024.06.15',
            timeLabel: '10:00',
            caption: '两年前的今天',
            aspectHint: 'portrait',
            takenAtMs: DateTime(2024, 6, 15, 10, 0).millisecondsSinceEpoch,
            takenTimeSource: 'exif',
          ),
          PhotoItem(
            id: 'p_2026_same_year',
            assetPath: '/data/photos/2026.jpg',
            dateLabel: '2026.06.15',
            timeLabel: '10:00',
            caption: '今年今天不算往年',
            aspectHint: 'portrait',
            takenAtMs: DateTime(2026, 6, 15, 10, 0).millisecondsSinceEpoch,
            takenTimeSource: 'exif',
          ),
          PhotoItem(
            id: 'p_unknown_time',
            assetPath: '/data/photos/unknown.jpg',
            dateLabel: '2023.06.15',
            timeLabel: '10:00',
            caption: '未知时间',
            aspectHint: 'portrait',
            takenTimeSource: 'unknown',
          ),
          PhotoItem(
            id: 'p_trashed',
            assetPath: '/data/photos/trashed.jpg',
            dateLabel: '2023.06.15',
            timeLabel: '11:00',
            caption: '已删回收站',
            aspectHint: 'portrait',
            takenAtMs: DateTime(2023, 6, 15, 11, 0).millisecondsSinceEpoch,
            takenTimeSource: 'exif',
          ),
          PhotoItem(
            id: 'p_vault',
            assetPath: '/data/private_vault/2023.wyv',
            dateLabel: '2023.06.15',
            timeLabel: '12:00',
            caption: '暗室私密照',
            aspectHint: 'portrait',
            takenAtMs: DateTime(2023, 6, 15, 12, 0).millisecondsSinceEpoch,
            takenTimeSource: 'exif',
          ),
          PhotoItem(
            id: 'p_leap',
            assetPath: '/data/photos/leap.jpg',
            dateLabel: '2024.02.29',
            timeLabel: '14:00',
            caption: '闰年记忆',
            aspectHint: 'portrait',
            takenAtMs: DateTime(2024, 2, 29, 14, 0).millisecondsSinceEpoch,
            takenTimeSource: 'exif',
          ),
        ],
      );
      await lib.softDeletePhotos(
        albumId: album.albumId,
        photoIds: const <String>['p_trashed'],
      );

      final hits = lib.findOnThisDayMemories(DateTime(2026, 6, 15));
      expect(hits.map((e) => e.photo.id), <String>['p_2024_hit']);

      final leapHits = lib.findOnThisDayMemories(DateTime(2026, 2, 28));
      expect(leapHits.map((e) => e.photo.id), <String>['p_leap']);
    });

    test('7 枚莫兰迪/自然主色调色票归类与 Hex 映射准确无误', () {
      expect(PhotoColorTone.values, hasLength(7));
      expect(PhotoColorTone.fromKey('sunset_orange'), PhotoColorTone.sunsetOrange);
      expect(PhotoColorTone.fromKey('海岸湛蓝'), PhotoColorTone.coastalBlue);
      expect(PhotoColorTone.fromKey('#E58A4A'), PhotoColorTone.sunsetOrange);
      expect(PhotoColorTone.fromKey('#4C86B8'), PhotoColorTone.coastalBlue);
      expect(PhotoColorTone.fromKey('#558C66'), PhotoColorTone.forestGreen);
      expect(PhotoColorTone.fromKey('#1D2847'), PhotoColorTone.nightIndigo);
      expect(PhotoColorTone.fromKey('#F3F2EE'), PhotoColorTone.snowWhite);
      expect(PhotoColorTone.fromKey('#E29BAE'), PhotoColorTone.sakuraPink);
      expect(PhotoColorTone.fromKey('#8A664E'), PhotoColorTone.filmBrown);
    });

    test('LibraryMaintenanceHelper 严格遵守暗室锁定防窥隔离', () {
      const report = StorageHealthReport(
        orphanCount: 3,
        orphanBytes: 12 * 1024 * 1024,
        photoCount: 20,
        photoBytes: 60 * 1024 * 1024,
        motionBytes: 20 * 1024 * 1024,
        audioCount: 2,
        audioBytes: 10 * 1024 * 1024,
        thumbCacheBytes: 10 * 1024 * 1024,
        vaultBytes: 500 * 1024 * 1024,
      );

      final locked = LibraryMaintenanceHelper.buildFromHealthReport(
        report,
        includeVault: false,
      );
      expect(locked.visibleTotalBytes, 100 * 1024 * 1024);
      expect(
        locked.segments.any((s) => s.kind == StorageSegmentKind.vault),
        isFalse,
      );
      expect(locked.hasOrphans, isTrue);

      final unlocked = LibraryMaintenanceHelper.buildFromHealthReport(
        report,
        includeVault: true,
      );
      expect(unlocked.visibleTotalBytes, 600 * 1024 * 1024);
      expect(
        unlocked.segments.any((s) => s.kind == StorageSegmentKind.vault),
        isTrue,
      );
    });
  });

  group('5. UI 交互集成测试：搜索面板（初始色票/拼音/多维胶囊）& 设置页仪表盘/V10 开关（320dp 零溢出）', () {
    testWidgets('showMemorySearchSheet 支持 initialColorToneKey 直达、拼音搜索与多维轻胶囊组合', (
      tester,
    ) async {
      messenger.setMockMethodCallHandler(_visionChannel, (call) async {
        return <String, dynamic>{'engine': 'fts5', 'matches': <dynamic>[]};
      });

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      lib.createAlbum(
        title: '苍山洱海',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'p_sunset_dali',
            assetPath: '/tmp/dali_sunset.jpg',
            timeLabel: '18:30',
            dateLabel: '2025.08.08',
            caption: '大理日落合照',
            location: '大理洱海',
            aspectHint: 'landscape',
            primaryAuraHex: '#DE8544',
            highlightAuraHex: '#F2A663',
            isLightTone: false,
            faceCount: 2,
            autoTags: <String>['couple', 'scenery'],
            mediaType: 'motion_photo',
            motionVideoPath: '/tmp/live.mp4',
          ),
          PhotoItem(
            id: 'p_ocean_blue',
            assetPath: '/tmp/ocean.jpg',
            timeLabel: '11:00',
            dateLabel: '2025.08.09',
            caption: '海边蓝调时刻',
            location: '三亚亚龙湾',
            aspectHint: 'portrait',
            primaryAuraHex: '#4E82AD',
            highlightAuraHex: '#79ACD4',
            isLightTone: false,
          ),
        ],
      );
      mem.setVoiceNote(
        'p_sunset_dali',
        VoiceNoteAttachment(
          voiceFileName: 'vn_test_dali.m4a',
          durationMs: 4200,
          waveformBars: const <double>[0.4, 0.7, 0.5],
          recordedAtMs: 1747700000000,
          authorLabel: '我',
          fileSizeBytes: 32000,
        ),
      );

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      // 1) 通过 initialColorToneKey 一键直达「日落暖橙」同色调搜图
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_search_tone'),
                  onPressed: () => showMemorySearchSheet(
                    ctx,
                    libraryStore: lib,
                    interactionStore: mem,
                    theme: theme,
                    initialColorToneKey: PhotoColorTone.sunsetOrange.storageKey,
                    onOpenAlbum: (_) {},
                    onOpenPhoto: (_, _) {},
                  ),
                  child: const Text('搜日落色'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_search_tone')));
      await _pumpFrames(tester, 350);

      expect(find.textContaining('大理日落合照'), findsOneWidget);
      expect(find.textContaining('海边蓝调时刻'), findsNothing);

      // 2) 切换到「海岸湛蓝」色票圆点
      await tester.tap(
        find.byKey(const ValueKey<String>('search_color_tone_coastal_blue')),
      );
      await _pumpFrames(tester, 250);
      expect(find.textContaining('海边蓝调时刻'), findsOneWidget);
      expect(find.textContaining('大理日落合照'), findsNothing);

      // 3) 再次点击取消色票，输入首字母 `dl` + 自然语瞬间槽点选「有留声」精准命中
      await tester.tap(
        find.byKey(const ValueKey<String>('search_color_tone_coastal_blue')),
      );
      await _pumpFrames(tester, 200);
      await tester.enterText(find.byType(TextField).first, 'dl');
      await _pumpFrames(tester, 300);
      await tester.tap(find.byKey(const Key('inline_phrase_slot_moment')));
      await _pumpFrames(tester, 220);
      await tester.tap(
        find.byKey(
          const ValueKey<String>('inline_phrase_option_moment_with_voice'),
        ),
      );
      await _pumpFrames(tester, 220);
      expect(find.textContaining('大理日落合照'), findsOneWidget);
      expect(find.textContaining('海边蓝调时刻'), findsNothing);
    });

    testWidgets('showGallerySettingsSheet 仪表盘与 5 枚 V10 开关在 320x568 @1.5x 零溢出且不提前触发磁盘体检', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var auditCalls = 0;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'runStorageHealthAudit') {
          auditCalls++;
          return <String, dynamic>{
            'orphanCount': 0,
            'orphanBytes': 0,
            'photoCount': 2,
            'photoBytes': 4 * 1024 * 1024,
            'motionBytes': 0,
            'audioCount': 0,
            'audioBytes': 0,
            'thumbCacheBytes': 512 * 1024,
            'vaultBytes': 0,
          };
        }
        return null;
      });

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_v10_settings'),
                  onPressed: () => showGallerySettingsSheet(
                    ctx,
                    libraryStore: lib,
                    interactionStore: mem,
                    theme: theme,
                  ),
                  child: const Text('打开设置'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_v10_settings')));
      await _pumpFrames(tester, 400);

      // 首屏绝不提前调用原生磁盘扫描
      expect(auditCalls, 0);
      expect(find.byKey(const Key('settings_v10_experience_section')), findsOneWidget);
      expect(find.byKey(const Key('settings_version_footer')), findsOneWidget);

      final preview = find.byKey(const Key('settings_live_auto_preview_switch'));
      await tester.ensureVisible(preview);
      await _pumpFrames(tester, 120);
      for (final enabled in [false, true]) {
        await tester.tap(preview);
        await _pumpFrames(tester, 120);
        expect(MotionPlaybackPreferences.instance.autoPreview, enabled);
      }

      // 切换 5 枚 V10 体验精修开关验证双向绑定
      for (final keyName in const <String>[
        'settings_high_contrast_text_switch',
        'settings_always_intro_switch',
        'settings_pinch_sound_switch',
        'settings_viewer_double_tap_zoom_switch',
        'settings_recents_blur_switch',
        'settings_vault_facedown_lock_switch',
      ]) {
        final sw = find.byKey(Key(keyName));
        await tester.ensureVisible(sw);
        await _pumpFrames(tester, 120);
        await tester.tap(sw);
        await _pumpFrames(tester, 120);
      }

      expect(lib.alwaysShowIntroRitual, isTrue);
      expect(lib.highContrastTextEnabled, isTrue);
      expect(lib.pinchDetentSoundEnabled, isFalse);
      expect(lib.viewerDoubleTapZooms, isFalse);
      expect(lib.privacyRecentsBlurEnabled, isTrue);
      expect(lib.vaultFaceDownLockEnabled, isFalse);

      // 滚动检查存储仪表盘卡片渲染无异常
      final dash = find.byKey(const Key('settings_storage_dashboard_card'));
      await tester.ensureVisible(dash);
      await _pumpFrames(tester, 150);
      expect(dash, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('6. 10,000 张模拟图库全链路性能压测基准', () {
    test('万图序列化/解析/排序/那年今日/7 色统计/拼音检索性能达标', () async {
      const albumCount = 100;
      const photosPerAlbum = 100; // 10,000 photos total
      final palettes = const <({String p, String h, String a})>[
        (p: '#DE8544', h: '#F2A663', a: '#F7E7DA'), // sunsetOrange
        (p: '#4E82AD', h: '#79ACD4', a: '#E5F0F7'), // coastalBlue
        (p: '#4F8662', h: '#7FB38F', a: '#E8F3EB'), // forestGreen
        (p: '#1D2948', h: '#3C4F7C', a: '#242B3E'), // nightIndigo
        (p: '#ECEBE6', h: '#F5F4F0', a: '#F8F7F4'), // snowWhite
        (p: '#DC8EA2', h: '#EEB2C1', a: '#F9ECF0'), // sakuraPink
        (p: '#8A6751', h: '#AE8B72', a: '#F2EAE3'), // filmBrown
      ];
      final places = const <String>[
        '杭州西湖',
        '三亚海边',
        '成都锦里',
        '重庆洪崖洞',
        '厦门鼓浪屿',
        '青岛栈桥',
        '丽江古城',
      ];

      final rawAlbums = <Map<String, dynamic>>[];
      var seq = 0;
      for (var a = 0; a < albumCount; a++) {
        final photos = <Map<String, dynamic>>[];
        for (var p = 0; p < photosPerAlbum; p++) {
          final idx = seq++;
          final pal = palettes[idx % palettes.length];
          final isOnThisDay = idx % 500 == 0; // 20 photos on 05.20 of past years
          final isDali = idx % 1000 == 7; // 10 photos in 大理
          final year = isOnThisDay ? (2020 + (idx ~/ 500) % 5) : 2025;
          final month = isOnThisDay ? 5 : ((idx % 12) + 1);
          final day = isOnThisDay ? 20 : ((idx % 28) + 1);
          final dt = DateTime(year, month, day, 10 + (idx % 10), idx % 60);
          final dateLabel =
              '${year.toString().padLeft(4, '0')}.${month.toString().padLeft(2, '0')}.${day.toString().padLeft(2, '0')}';
          photos.add(
            PhotoItem(
              id: 'scale_p_$idx',
              assetPath: '/data/user_photos/scale_$idx.jpg',
              timeLabel:
                  '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}',
              dateLabel: dateLabel,
              caption: isDali ? '大理洱海晚霞 #$idx' : '日常光影瞬间 #$idx',
              location: isDali ? '大理古城' : places[idx % places.length],
              aspectHint: idx.isEven ? 'portrait' : 'landscape',
              ambientHex: pal.a,
              primaryAuraHex: pal.p,
              highlightAuraHex: pal.h,
              isLightTone: idx % 7 == 4,
              takenAtMs: dt.millisecondsSinceEpoch,
              takenTimeSource: 'exif',
              fileSizeBytes: 1200000,
              faceCount: idx % 5 == 0 ? 2 : 1,
              focusX: idx % 3 == 0 ? 0.12 : null,
              focusY: idx % 3 == 0 ? -0.24 : null,
              autoTags: idx % 5 == 0 ? const <String>['couple'] : const <String>[],
            ).toJson(),
          );
        }
        rawAlbums.add(<String, dynamic>{
          'albumId': 'scale_alb_$a',
          'title': a == 0 ? '大理漫记' : '时光画册 #$a',
          'date': '2025.05.20',
          'subtitle': '万图压测画册',
          'coupleLabel': '我 & 你',
          'coverPhotoId': 'scale_p_${a * photosPerAlbum}',
          'closingLine': '共 100 帧',
          'category': '旅行',
          'createdAtMs': 1740000000000 + a * 1000,
          'isPinned': a == 0,
          'photos': photos,
        });
      }

      final swEncode = Stopwatch()..start();
      final encoded = jsonEncode(<String, dynamic>{
        'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
        'categories': const <String>['旅行', '日常'],
        'coupleLabel': '我 & 你',
        'albums': rawAlbums,
      });
      swEncode.stop();

      disk['library_state.json'] = encoded;
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);

      final swLoad = Stopwatch()..start();
      await store.load();
      swLoad.stop();

      final swOrder = Stopwatch()..start();
      final ordered = store.orderedPhotoEntries;
      swOrder.stop();
      expect(ordered.length, 10000);

      final swOnThisDay = Stopwatch()..start();
      final onThisDay = store.findOnThisDayMemories(DateTime(2026, 5, 20));
      swOnThisDay.stop();
      expect(onThisDay.length, 20);

      final swColors = Stopwatch()..start();
      final colorCounts = store.publicColorToneCounts();
      final sunsetHits = store.filterPublicPhotosByColorTone(
        PhotoColorTone.sunsetOrange,
      );
      swColors.stop();
      expect(colorCounts[PhotoColorTone.sunsetOrange], greaterThan(1000));
      expect(sunsetHits.length, colorCounts[PhotoColorTone.sunsetOrange]);

      final swPinyin = Stopwatch()..start();
      final daliFullHits = store.searchPhotos('dali');
      final daliInitHits = store.searchPhotos('dl');
      swPinyin.stop();
      expect(daliFullHits.length, 10);
      expect(daliInitHits.length, 10);

      final swSnapshot = Stopwatch()..start();
      final health = store.buildHealthSnapshot();
      swSnapshot.stop();
      expect(health.albumCount, 100);
      expect(health.photoCount, 10000);
      expect(health.faceFocusCount, greaterThan(3000));

      // 性能预算门禁（在 CI / 本地 Dart VM 均应大幅优于上限）
      expect(
        swEncode.elapsedMilliseconds,
        lessThan(4000),
        reason: '10,000 张序列化耗时 ${swEncode.elapsedMilliseconds}ms',
      );
      expect(
        swLoad.elapsedMilliseconds,
        lessThan(5000),
        reason: '10,000 张解析建库耗时 ${swLoad.elapsedMilliseconds}ms',
      );
      expect(
        swOrder.elapsedMilliseconds,
        lessThan(1500),
        reason: '10,000 张时间排序耗时 ${swOrder.elapsedMilliseconds}ms',
      );
      expect(
        swOnThisDay.elapsedMilliseconds,
        lessThan(300),
        reason: '10,000 张那年今日扫描耗时 ${swOnThisDay.elapsedMilliseconds}ms',
      );
      expect(
        swColors.elapsedMilliseconds,
        lessThan(800),
        reason: '10,000 张 7 色统计与筛选耗时 ${swColors.elapsedMilliseconds}ms',
      );
      expect(
        swPinyin.elapsedMilliseconds,
        lessThan(2000),
        reason: '10,000 张全拼+首字母检索耗时 ${swPinyin.elapsedMilliseconds}ms',
      );
      expect(
        swSnapshot.elapsedMilliseconds,
        lessThan(1000),
        reason: '10,000 张健康快照耗时 ${swSnapshot.elapsedMilliseconds}ms',
      );
    });
  });
}
