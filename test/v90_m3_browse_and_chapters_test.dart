import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/album_day_chapters.dart';
import 'package:couple_photo_prototype/widgets/album_cover_crop_sheet.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/timeline_fast_scrubber.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);

final Uint8List _kTinyPng = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

AlbumModel _buildMultiDayAlbum({
  String albumId = 'alb_m3_trip',
  int photoCount = 6,
}) {
  final photos = <PhotoItem>[
    PhotoItem(
      id: 'p_d1_a',
      assetPath: 'assets/photos/seaside_01.jpg',
      timeLabel: '09:10',
      caption: '洱海初晴',
      aspectHint: 'landscape',
      dateLabel: '2025.10.01',
      location: '大理古城',
      takenAtMs: DateTime(2025, 10, 1, 9, 10).millisecondsSinceEpoch,
    ),
    PhotoItem(
      id: 'p_d1_b',
      assetPath: 'assets/photos/seaside_02.jpg',
      timeLabel: '16:20',
      caption: '风吹麦浪',
      aspectHint: 'portrait',
      dateLabel: '2025.10.01',
      location: '大理古城',
      takenAtMs: DateTime(2025, 10, 1, 16, 20).millisecondsSinceEpoch,
    ),
    PhotoItem(
      id: 'p_d2_a',
      assetPath: 'assets/photos/seaside_03.jpg',
      timeLabel: '11:00',
      caption: '喜洲咖啡',
      aspectHint: 'square',
      dateLabel: '2025.10.02',
      location: '喜洲古镇',
      takenAtMs: DateTime(2025, 10, 2, 11, 0).millisecondsSinceEpoch,
    ),
    PhotoItem(
      id: 'p_d3_a',
      assetPath: 'assets/photos/seaside_04.jpg',
      timeLabel: '18:30',
      caption: '双廊日落',
      aspectHint: 'landscape',
      dateLabel: '2025.10.03',
      location: '双廊海边',
      takenAtMs: DateTime(2025, 10, 3, 18, 30).millisecondsSinceEpoch,
    ),
  ];

  for (var i = photos.length; i < photoCount; i++) {
    final month = (i % 6) + 1;
    final day = (i % 20) + 1;
    final dt = DateTime(2025, month, day, 12, i % 60);
    photos.add(
      PhotoItem(
        id: 'p_extra_$i',
        assetPath: 'assets/photos/seaside_0${(i % 4) + 1}.jpg',
        timeLabel: '12:00',
        caption: '时光碎片 #$i',
        aspectHint: i.isEven ? 'portrait' : 'landscape',
        dateLabel:
            '2025.${month.toString().padLeft(2, '0')}.${day.toString().padLeft(2, '0')}',
        location: month.isEven ? '杭州西湖' : '大理洱海',
        takenAtMs: dt.millisecondsSinceEpoch,
      ),
    );
  }

  return AlbumModel(
    albumId: albumId,
    title: '秋日大理慢旅',
    date: '2025.10.01',
    subtitle: '风与云都在慢慢走',
    coupleLabel: '林深 · 初夏',
    coverPhotoId: photos.first.id,
    closingLine: '把秋天装进画册里',
    category: '旅行',
    photos: photos,
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  late Map<String, String> memoryFiles;

  setUp(() {
    memoryFiles = <String, String>{};
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final fileName = (args?['fileName'] as String?) ?? 'default';
      switch (call.method) {
        case 'read':
          return memoryFiles[fileName];
        case 'readDetailed':
          final content = memoryFiles[fileName];
          return <String, dynamic>{
            'ok': true,
            'exists': content != null,
            'content': content,
          };
        case 'write':
          memoryFiles[fileName] = args!['content'] as String;
          return true;
        case 'writeDetailed':
          memoryFiles[fileName] = args!['content'] as String;
          return <String, dynamic>{'ok': true};
        default:
          return null;
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    GlassToast.dismiss();
  });

  group('V9.0-M3 AlbumModel 分章/封面构图持久化回环与向后兼容', () {
    test('旧版 JSON 缺省 M3 新字段安全回落默认值，新字段越界钳位、24 字截断并完整持久化回环', () async {
      // 1) 老版本 JSON（无 chapterByDayEnabled / dayChapterTitles / coverAlignment* / coverScale）
      final legacyJson = <String, dynamic>{
        'albumId': 'alb_legacy',
        'title': '旧相册',
        'date': '2024.05.20',
        'subtitle': '初见',
        'coupleLabel': '林深 · 初夏',
        'coverPhotoId': 'p1',
        'closingLine': '未完待续',
        'photos': <Map<String, dynamic>>[
          const PhotoItem(
            id: 'p1',
            assetPath: 'assets/photos/seaside_01.jpg',
            timeLabel: '10:00',
            caption: '第一张',
            aspectHint: 'portrait',
            dateLabel: '2024.05.20',
          ).toJson(),
        ],
      };
      final legacy = AlbumModel.fromJson(legacyJson);
      expect(legacy.chapterByDayEnabled, isFalse);
      expect(legacy.dayChapterTitles, isEmpty);
      expect(legacy.coverAlignmentX, 0.0);
      expect(legacy.coverAlignmentY, 0.0);
      expect(legacy.coverScale, 1.0);
      expect(legacy.hasCustomCoverCrop, isFalse);

      // 2) 越界钳位与超长章节标题截断（<= 24 字）
      final clamped = AlbumModel.fromJson(<String, dynamic>{
        ...legacyJson,
        'chapterByDayEnabled': true,
        'coverAlignmentX': 3.5,
        'coverAlignmentY': -9.2,
        'coverScale': 9.9,
        'dayChapterTitles': <String, dynamic>{
          '2025-10-01': '一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十',
          '2025-10-02': '   ',
        },
      });
      expect(clamped.chapterByDayEnabled, isTrue);
      expect(clamped.coverAlignmentX, 1.0);
      expect(clamped.coverAlignmentY, -1.0);
      expect(clamped.coverScale, 2.5);
      expect(clamped.coverAlignment, const Alignment(1.0, -1.0));
      expect(clamped.hasCustomCoverCrop, isTrue);
      expect(clamped.dayChapterTitles['2025-10-01']!.runes.length, 24);
      expect(clamped.dayChapterTitles.containsKey('2025-10-02'), isFalse);

      // 3) AlbumLibraryStore 持久化回环
      final store1 = AlbumLibraryStore();
      addTearDown(store1.dispose);
      final seed = _buildMultiDayAlbum(photoCount: 4);
      await store1.load(initialSeedAlbum: seed);

      store1.setAlbumChapterByDayEnabled(seed.albumId, true);
      store1.setAlbumDayChapterTitle(
        seed.albumId,
        '2025-10-01',
        '大理环海第一天 · 骑行追晚风直到天黑也开心得很',
      );
      store1.setAlbumDayChapterTitle(seed.albumId, '2025-10-02', '喜洲稻田');
      store1.updateAlbumCoverCrop(
        seed.albumId,
        alignmentX: 0.35,
        alignmentY: -0.45,
        scale: 1.65,
      );
      await store1.flush();

      final rawPersisted =
          jsonDecode(memoryFiles['library_state.json']!) as Map<String, dynamic>;
      expect(rawPersisted['schemaVersion'], 3);

      final store2 = AlbumLibraryStore();
      addTearDown(store2.dispose);
      await store2.load();
      final restored = store2.albumById(seed.albumId)!;
      expect(restored.chapterByDayEnabled, isTrue);
      expect(restored.dayChapterTitles['2025-10-01']!.runes.length, 24);
      expect(restored.dayChapterTitles['2025-10-02'], '喜洲稻田');
      expect(restored.coverAlignmentX, closeTo(0.35, 0.0001));
      expect(restored.coverAlignmentY, closeTo(-0.45, 0.0001));
      expect(restored.coverScale, closeTo(1.65, 0.0001));
      expect(restored.hasCustomCoverCrop, isTrue);

      // 空串移除当日自定义标题
      store2.setAlbumDayChapterTitle(seed.albumId, '2025-10-02', '   ');
      expect(
        store2.albumById(seed.albumId)!.dayChapterTitles.containsKey('2025-10-02'),
        isFalse,
      );
    });
  });

  group('V9.0-M3 AlbumDayChapterBuilder 按天分章与主地名提取', () {
    test('按日期升序聚合、优先解析真实拍摄日、自动提取最高频非占位地名并把无日期归至末尾', () {
      final album = AlbumModel(
        albumId: 'alb_chapters',
        title: '跨城旅行',
        date: '2025.10.01',
        subtitle: '',
        coupleLabel: 'A · B',
        coverPhotoId: 'c1',
        closingLine: '',
        dayChapterTitles: const <String, String>{'2025-10-02': '自定义第二日标题'},
        photos: <PhotoItem>[
          // 故意乱序输入，检验升序排序 + 原始下标保真
          PhotoItem(
            id: 'c_undated',
            assetPath: 'assets/photos/seaside_01.jpg',
            timeLabel: '',
            caption: '无日期胶片',
            aspectHint: 'portrait',
            dateLabel: '',
            location: '未知地点',
            createdAtMs: 0,
          ),
          PhotoItem(
            id: 'c_day2',
            assetPath: 'assets/photos/seaside_02.jpg',
            timeLabel: '14:00',
            caption: '第二天',
            aspectHint: 'portrait',
            dateLabel: '2025.10.02',
            location: '丽江古城',
          ),
          PhotoItem(
            id: 'c_day1_a',
            assetPath: 'assets/photos/seaside_03.jpg',
            timeLabel: '08:00',
            caption: '第一天早',
            aspectHint: 'landscape',
            location: '此刻', // 占位地名应被忽略
            takenAtMs: DateTime(2025, 10, 1, 8, 0).millisecondsSinceEpoch,
          ),
          PhotoItem(
            id: 'c_day1_b',
            assetPath: 'assets/photos/seaside_04.jpg',
            timeLabel: '12:00',
            caption: '第一天午',
            aspectHint: 'portrait',
            location: '大理古城',
            takenAtMs: DateTime(2025, 10, 1, 12, 0).millisecondsSinceEpoch,
          ),
          PhotoItem(
            id: 'c_day1_c',
            assetPath: 'assets/photos/seaside_01.jpg',
            timeLabel: '17:00',
            caption: '第一天晚',
            aspectHint: 'portrait',
            location: '大理古城',
            capturedAtEpochMs: DateTime(2025, 10, 1, 17, 0).millisecondsSinceEpoch,
          ),
          PhotoItem(
            id: 'c_day1_d',
            assetPath: 'assets/photos/seaside_02.jpg',
            timeLabel: '18:00',
            caption: '第一天夜',
            aspectHint: 'portrait',
            location: '洱海门',
            takenAtMs: DateTime(2025, 10, 1, 18, 0).millisecondsSinceEpoch,
          ),
        ],
      );

      final chapters = AlbumDayChapterBuilder.build(album);
      expect(chapters, hasLength(3));

      expect(chapters[0].dayIndex, 1);
      expect(chapters[0].displayTag, 'DAY 01');
      expect(chapters[0].dateKey, '2025-10-01');
      expect(chapters[0].shortDateLabel, '10.01');
      expect(chapters[0].defaultLocation, '大理古城');
      expect(chapters[0].headerTitle, '大理古城');
      expect(chapters[0].photos, hasLength(4));
      expect(chapters[0].originalIndices, const <int>[2, 3, 4, 5]);

      expect(chapters[1].dayIndex, 2);
      expect(chapters[1].displayTag, 'DAY 02');
      expect(chapters[1].dateKey, '2025-10-02');
      expect(chapters[1].defaultLocation, '丽江古城');
      expect(chapters[1].customTitle, '自定义第二日标题');
      expect(chapters[1].headerTitle, '自定义第二日标题');

      expect(chapters[2].dayIndex, 3);
      expect(chapters[2].isUndated, isTrue);
      expect(chapters[2].dateKey, AlbumDayChapterBuilder.undatedDateKey);
      expect(chapters[2].shortDateLabel, '未标注');
      expect(chapters[2].defaultLocation, isEmpty);
      expect(chapters[2].photos.single.id, 'c_undated');
    });
  });

  group('V9.0-M3 HomeTimelineView 日/月/年三档 + TimelineFastScrubber + 窄屏零溢出', () {
    testWidgets('TimelineFastScrubber 24+ 张滚入显现与按拖跳转回调；<24 张自动隐藏', (
      tester,
    ) async {
      final scrollCtrl = ScrollController();
      addTearDown(scrollCtrl.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      final stops = const <TimelineScrubberStop>[
        TimelineScrubberStop(
          monthKey: '2025.06',
          displayLabel: '2025 · 06',
          estimatedOffset: 0,
          fraction: 0.0,
        ),
        TimelineScrubberStop(
          monthKey: '2025.04',
          displayLabel: '2025 · 04',
          estimatedOffset: 600,
          fraction: 0.5,
        ),
        TimelineScrubberStop(
          monthKey: '2025.01',
          displayLabel: '2025 · 01',
          estimatedOffset: 1200,
          fraction: 1.0,
        ),
      ];

      TimelineScrubberStop? jumped;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                ListView.builder(
                  controller: scrollCtrl,
                  itemCount: 30,
                  itemBuilder: (_, i) => SizedBox(
                    height: 80,
                    child: Center(child: Text('row_$i')),
                  ),
                ),
                TimelineFastScrubber(
                  theme: theme,
                  scrollController: scrollCtrl,
                  stops: stops,
                  totalPhotoCount: 30,
                  onJumpToStop: (s) => jumped = s,
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.byKey(const Key('timeline_fast_scrubber')), findsOneWidget);

      // 滚动激活淡入，随后拖抓手向下跳转月份
      scrollCtrl.jumpTo(150);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final handle = find.byKey(const Key('timeline_fast_scrubber_handle'));
      expect(handle, findsOneWidget);
      await tester.drag(handle, const Offset(0, 180));
      await tester.pump();
      expect(jumped, isNotNull);

      // 推进超过 1.4s 确认自动淡出定时器干净收尾
      await tester.pump(const Duration(milliseconds: 1600));
      expect(tester.takeException(), isNull);

      // 照片数 < 24 时彻底隐藏不挂载抓手
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                ListView.builder(
                  controller: scrollCtrl,
                  itemCount: 10,
                  itemBuilder: (_, i) => SizedBox(height: 80, child: Text('$i')),
                ),
                TimelineFastScrubber(
                  theme: theme,
                  scrollController: scrollCtrl,
                  stops: stops,
                  totalPhotoCount: 12,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('timeline_fast_scrubber')), findsNothing);
    });

    testWidgets('HomeTimelineView 宽屏日/月/年切换与 320x568 @1.5x 循环切钮三档零溢出', (
      tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);

      final interactionStore = MemoryInteractionStore();
      addTearDown(interactionStore.dispose);
      await interactionStore.load();

      final album = _buildMultiDayAlbum(photoCount: 28);
      final entries = album.photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);
      final hiddenNotifier = ValueNotifier<String?>(null);
      addTearDown(hiddenNotifier.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.porcelain,
        ambientTintEnabled: false,
      );

      TimelineZoomLevel? lastZoom;
      var columns = 3;

      Widget buildTimeline(Size size, double scale) {
        return MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(scale),
          ),
          child: MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => HomeTimelineView(
                  theme: theme,
                  interactionStore: interactionStore,
                  filteredEntries: entries,
                  entriesForFilter: (_) => entries,
                  gridColumns: columns,
                  timelineFilter: TimelineFilter.all,
                  isSelecting: false,
                  selectedCompositeKeys: const <String>{},
                  hiddenSourcePhotoId: hiddenNotifier,
                  safeBottom: 0,
                  compositeKeyFor: (e) => '${e.album.albumId}::${e.photo.id}',
                  onGridColumnsChanged: (c) => setState(() => columns = c),
                  onToggleSelecting: () {},
                  onFilterChanged: (_) {},
                  onEmptyActionTap: () {},
                  onToggleSelectEntry: (_, _) {},
                  onStartSelectEntry: (_) {},
                  onZoomLevelChanged: (z) => lastZoom = z,
                ),
              ),
            ),
          ),
        );
      }

      try {
        // 1) 标准屏 390x844 验证日/月/年三档切钮与 24+ 张滑块挂载
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(buildTimeline(const Size(390, 844), 1.0));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('timeline_zoom_day')), findsOneWidget);
        expect(find.byKey(const Key('timeline_zoom_month')), findsOneWidget);
        expect(find.byKey(const Key('timeline_zoom_year')), findsOneWidget);
        expect(find.byKey(const Key('timeline_fast_scrubber')), findsOneWidget);

        await tester.tap(find.byKey(const Key('timeline_zoom_month')));
        await tester.pumpAndSettle();
        expect(lastZoom, TimelineZoomLevel.month);

        await tester.tap(find.byKey(const Key('timeline_zoom_year')));
        await tester.pumpAndSettle();
        expect(lastZoom, TimelineZoomLevel.year);
        expect(find.text('2025'), findsWidgets);

        await tester.tap(find.byKey(const Key('timeline_zoom_day')));
        await tester.pumpAndSettle();
        expect(lastZoom, TimelineZoomLevel.day);

        // 2) 极端窄屏 320x568 @1.5x 验证循环切钮三档零溢出
        tester.view.physicalSize = const Size(320, 568);
        await tester.pumpWidget(buildTimeline(const Size(320, 568), 1.5));
        await tester.pumpAndSettle();

        final cycleBtn = find.byKey(const Key('timeline_zoom_cycle_btn'));
        expect(cycleBtn, findsOneWidget);
        await tester.tap(cycleBtn); // day -> month
        await tester.pumpAndSettle();
        expect(lastZoom, TimelineZoomLevel.month);
        await tester.tap(cycleBtn); // month -> year
        await tester.pumpAndSettle();
        expect(lastZoom, TimelineZoomLevel.year);
        await tester.tap(cycleBtn); // year -> day
        await tester.pumpAndSettle();
        expect(lastZoom, TimelineZoomLevel.day);
      } finally {
        FlutterError.onError = prevOnError;
      }

      expect(tester.takeException(), isNull);
      expect(
        errors,
        isEmpty,
        reason:
            'HomeTimelineView 在 320x568 @1.5x 不得溢出: ${errors.map((e) => e.exceptionAsString()).join('; ')}',
      );
    });
  });

  group('V9.0-M3 AlbumPage 精选/按天分章/目录浮卡 与 AlbumCoverCropSheet', () {
    testWidgets('AlbumPage 全部/精选（含留声/爱心）、按天分章开关与目录浮卡跳转正常', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);

      final album = _buildMultiDayAlbum(photoCount: 4);
      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();

      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: album.albumId,
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) 未收藏任何照片时切至「精选」呈现温润空态并可一键回看全部
      final featuredBtn = find.byKey(const Key('album_filter_featured'));
      await tester.ensureVisible(featuredBtn);
      await tester.pumpAndSettle();
      await tester.tap(featuredBtn);
      await tester.pumpAndSettle();
      final resetBtn = find.byKey(const Key('album_featured_empty_reset_btn'));
      expect(resetBtn, findsOneWidget);

      // 给第 3 张照片挂载留声（无爱心、无悄悄话）应立即命中精选！
      interactionStore.setVoiceNote(
        'p_d2_a',
        VoiceNoteAttachment(
          voiceFileName: 'vn_featured_test_01.m4a',
          durationMs: 6200,
          waveformBars: List<double>.filled(28, 0.5),
          recordedAtMs: 1700000000000,
        ),
      );
      await tester.pumpAndSettle();
      expect(interactionStore.isFeaturedPhoto('p_d2_a'), isTrue);
      expect(find.byKey(const Key('album_featured_empty_reset_btn')), findsNothing);
      expect(find.text('喜洲咖啡'), findsWidgets);

      // 切回「全部」
      await tester.tap(find.byKey(const Key('album_filter_all')));
      await tester.pumpAndSettle();

      // 2) 开启「按天分章」并打开章节目录浮卡点击跳转 DAY 02
      final chapterToggle = find.byKey(const Key('album_chapter_toggle'));
      await tester.ensureVisible(chapterToggle);
      await tester.pumpAndSettle();
      await tester.tap(chapterToggle);
      await tester.pumpAndSettle();
      expect(libraryStore.albumById(album.albumId)!.chapterByDayEnabled, isTrue);

      final tocBtn = find.byKey(const Key('album_chapter_toc_btn'));
      expect(tocBtn, findsOneWidget);
      await tester.tap(tocBtn);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('album_chapter_toc_sheet')), findsOneWidget);
      final day2Item = find.byKey(const Key('album_chapter_toc_item_2025-10-02'));
      expect(day2Item, findsOneWidget);
      await tester.tap(day2Item);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('album_chapter_toc_sheet')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AlbumCoverCropSheet 在 320x568 @1.5x 零溢出且支持重置与非破坏性构图保存', (
      tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final libraryStore = AlbumLibraryStore();
      addTearDown(libraryStore.dispose);
      final album = _buildMultiDayAlbum(photoCount: 4).copyWith(
        coverAlignmentX: 0.4,
        coverAlignmentY: -0.3,
        coverScale: 1.5,
      );
      await libraryStore.load(initialSeedAlbum: album);

      AlbumCoverCropResult? saved;
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.graphiteSlate,
        ambientTintEnabled: false,
      );

      try {
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.5),
            ),
            child: MaterialApp(
              home: Scaffold(
                body: AlbumCoverCropSheet(
                  theme: theme,
                  album: album,
                  coverPhoto: album.photos.first,
                  onCancel: () {},
                  onSave: (res) {
                    saved = res;
                    libraryStore.updateAlbumCoverCrop(
                      album.albumId,
                      alignmentX: res.alignmentX,
                      alignmentY: res.alignmentY,
                      scale: res.scale,
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 验证重置居中按钮归零
        final resetBtn = find.byKey(const Key('album_cover_crop_reset_btn'));
        await tester.ensureVisible(resetBtn);
        await tester.pumpAndSettle();
        await tester.tap(resetBtn);
        await tester.pumpAndSettle();

        // 拖动裁切画布后保存
        final viewport = find.byKey(const Key('album_cover_crop_viewport'));
        await tester.ensureVisible(viewport);
        await tester.pumpAndSettle();
        await tester.drag(viewport, const Offset(30, -25));
        await tester.pumpAndSettle();

        final saveBtn = find.byKey(const Key('album_cover_crop_save_btn'));
        await tester.ensureVisible(saveBtn);
        await tester.pumpAndSettle();
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(saved, isNotNull);
        final updated = libraryStore.albumById(album.albumId)!;
        expect(updated.coverAlignmentX, inInclusiveRange(-1.0, 1.0));
        expect(updated.coverAlignmentY, inInclusiveRange(-1.0, 1.0));
        expect(updated.coverScale, inInclusiveRange(1.0, 2.5));
        expect(updated.hasCustomCoverCrop, isTrue);

        // 验证 AlbumCoverCropImage 统一非破坏性渲染零异常
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 180,
                height: 240,
                child: AlbumCoverCropImage(
                  image: MemoryImage(_kTinyPng),
                  album: updated,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      } finally {
        FlutterError.onError = prevOnError;
      }

      expect(tester.takeException(), isNull);
      expect(
        errors,
        isEmpty,
        reason:
            'AlbumCoverCropSheet 320x568 @1.5x 不得溢出: ${errors.map((e) => e.exceptionAsString()).join('; ')}',
      );
    });
  });
}
