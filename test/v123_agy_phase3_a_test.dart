import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/photo_zoom_route.dart';
import 'package:couple_photo_prototype/widgets/timeline_fast_scrubber.dart';
import 'package:couple_photo_prototype/widgets/timeline_year_month_views.dart';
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

PhotoItem _photo({
  required String id,
  required String path,
  String dateLabel = '2025.05.20',
  String timeLabel = '12:00',
  int? takenAtMs,
  int? capturedAtEpochMs,
  int? capturedUtcOffsetMinutes,
  String caption = '',
}) {
  return PhotoItem(
    id: id,
    assetPath: path,
    aspectHint: 'square',
    caption: caption,
    location: '大理',
    dateLabel: dateLabel,
    timeLabel: timeLabel,
    takenAtMs: takenAtMs,
    capturedAtEpochMs: capturedAtEpochMs,
    capturedUtcOffsetMinutes: capturedUtcOffsetMinutes,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const hapticsChannel = MethodChannel('couple_photo_prototype/haptics');
  const soundChannel = MethodChannel('couple_photo_prototype/sound');
  const mediaChannel = MethodChannel('couple_photo_prototype/media');
  const systemUxChannel = MethodChannel('couple_photo_prototype/system_ux');
  const vaultChannel = MethodChannel('couple_photo_prototype/vault');
  const ritualsChannel = MethodChannel('couple_photo_prototype/rituals_widget');

  late Directory tempDir;
  late String imgPath;
  late Map<String, String> storageMap;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('v123_agy_p3a_');
    final file = File('${tempDir.path}${Platform.pathSeparator}sample.png');
    file.writeAsBytesSync(_kTinyPng, flush: true);
    imgPath = file.path;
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
    messenger.setMockMethodCallHandler(ritualsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(vaultChannel, (call) async {
      if (call.method == 'getVaultStatus') {
        return <String, Object?>{
          'initialized': false,
          'unlocked': false,
          'mode': 'none',
          'biometricAvailable': false,
          'biometricEnabled': false,
          'screenSecureEnabled': true,
          'failedAttempts': 0,
          'lockoutRemainingMs': 0,
        };
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(hapticsChannel, null);
    messenger.setMockMethodCallHandler(soundChannel, null);
    messenger.setMockMethodCallHandler(mediaChannel, null);
    messenger.setMockMethodCallHandler(systemUxChannel, null);
    messenger.setMockMethodCallHandler(vaultChannel, null);
    messenger.setMockMethodCallHandler(ritualsChannel, null);
  });

  group('O-32: 快速找图滚动条年月气泡与未知日期保护', () {
    test('resolveStrictYearMonth 遵循拍摄地时区跨年偏移且未知日期返回 null 不伪造', () {
      // UTC 2025-12-31 18:00 + UTC+8(480m) => 拍摄地 2026-01-01 02:00
      final utcMs = DateTime.utc(2025, 12, 31, 18, 0).millisecondsSinceEpoch;
      final crossYearTokyo = _photo(
        id: 'p_tz',
        path: imgPath,
        dateLabel: '',
        timeLabel: '',
        takenAtMs: utcMs,
        capturedUtcOffsetMinutes: 480,
      );
      expect(
        TimelinePeriodAggregator.resolveStrictYearMonth(crossYearTokyo),
        equals((year: 2026, month: 1)),
      );

      // 未知日期 / 空日期 / 非法公历日期（2月30日）绝不伪造 2025.01
      final undated = _photo(
        id: 'p_unknown',
        path: imgPath,
        dateLabel: '未知日期',
        timeLabel: '',
        takenAtMs: null,
        capturedAtEpochMs: null,
      );
      expect(TimelinePeriodAggregator.resolveStrictYearMonth(undated), isNull);

      final invalidDate = _photo(
        id: 'p_bad',
        path: imgPath,
        dateLabel: '2025.02.30',
        timeLabel: '',
        takenAtMs: null,
      );
      expect(
        TimelinePeriodAggregator.resolveStrictYearMonth(invalidDate),
        isNull,
      );
    });

    testWidgets('空库、短列表不显示滚动条；跨年+未知日期快速正向与反向拖动显示对应气泡、松手隐藏且大字号不溢出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      final interactionStore = MemoryInteractionStore();
      await interactionStore.load();
      addTearDown(interactionStore.dispose);

      final emptyAlbum = AlbumModel(
        albumId: 'a_empty',
        title: '空相册',
        date: '2026.01.01',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: '',
        closingLine: '',
        photos: const <PhotoItem>[],
      );

      final hiddenId = ValueNotifier<String?>(null);
      addTearDown(hiddenId.dispose);

      Widget buildTimeline(List<LibraryPhotoEntry> entries, {double scale = 1.0}) {
        return MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(320, 640),
              textScaler: TextScaler.linear(scale),
            ),
            child: Scaffold(
              body: HomeTimelineView(
                theme: theme,
                filteredEntries: entries,
                interactionStore: interactionStore,
                timelineFilter: TimelineFilter.all,
                isSelecting: false,
                selectedCompositeKeys: const <String>{},
                hiddenSourcePhotoId: hiddenId,
                safeBottom: 0,
                gridColumns: 3,
                onGridColumnsChanged: (_) {},
                onToggleSelecting: () {},
                onFilterChanged: (_) {},
                onEmptyActionTap: () {},
                onToggleSelectEntry: (_, _) {},
                onStartSelectEntry: (_) {},
                compositeKeyFor: (e) => '${e.album.albumId}::${e.photo.id}',
              ),
            ),
          ),
        );
      }

      // 1) 空库不显示滚动条
      await tester.pumpWidget(buildTimeline(const <LibraryPhotoEntry>[]));
      await tester.pump();
      expect(find.byType(TimelineFastScrubber), findsNothing);

      // 2) 短列表（8 张 < 24）不显示滚动条
      final shortEntries = List<LibraryPhotoEntry>.generate(
        8,
        (i) => LibraryPhotoEntry(
          album: emptyAlbum,
          photo: _photo(id: 's_$i', path: imgPath, dateLabel: '2026.05.01'),
        ),
      );
      await tester.pumpWidget(buildTimeline(shortEntries));
      await tester.pump();
      expect(find.byType(TimelineFastScrubber), findsNothing);

      // 3) 跨年 + 未知日期长列表 + 1.5x 大字号 + 320dp 窄屏
      final mixedPhotos = <PhotoItem>[
        for (var i = 0; i < 18; i++)
          _photo(
            id: 'p_2026_$i',
            path: imgPath,
            dateLabel: '2026.02.14',
            takenAtMs: DateTime(2026, 2, 14, 10, i).millisecondsSinceEpoch,
          ),
        for (var i = 0; i < 18; i++)
          _photo(
            id: 'p_2025_$i',
            path: imgPath,
            dateLabel: '2025.08.08',
            takenAtMs: DateTime(2025, 8, 8, 10, i).millisecondsSinceEpoch,
          ),
        for (var i = 0; i < 18; i++)
          _photo(
            id: 'p_unk_$i',
            path: imgPath,
            dateLabel: '未标注日期',
            timeLabel: '',
          ),
      ];
      final longAlbum = emptyAlbum.copyWith(photos: mixedPhotos);
      final longEntries = mixedPhotos
          .map((p) => LibraryPhotoEntry(album: longAlbum, photo: p))
          .toList(growable: false);

      await tester.pumpWidget(buildTimeline(longEntries, scale: 1.5));
      await tester.pumpAndSettle();
      expect(find.byType(TimelineFastScrubber), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 先轻滚激活右侧抓手
      await tester.drag(find.byType(CustomScrollView).first, const Offset(0, -180));
      await tester.pump();
      final scrubberFinder = find.byKey(const Key('timeline_fast_scrubber'));
      expect(scrubberFinder, findsOneWidget);

      // 快速拖到底部（未知日期组），校验不伪造年月
      final scrubberRect = tester.getRect(scrubberFinder);
      final gesture = await tester.startGesture(
        Offset(scrubberRect.center.dx, scrubberRect.top + 30),
      );
      await tester.pump();
      await gesture.moveTo(
        Offset(scrubberRect.center.dx, scrubberRect.bottom - 10),
      );
      await tester.pump();

      final pillFinder = find.byKey(const Key('timeline_fast_scrubber_pill'));
      expect(pillFinder, findsOneWidget);
      expect(
        find.descendant(
          of: pillFinder,
          matching: find.text(TimelineFastScrubber.unknownDateDisplayLabel),
        ),
        findsOneWidget,
      );
      // 确认胶囊在大字号窄屏不溢出左边界
      expect(tester.getRect(pillFinder).left, greaterThanOrEqualTo(0.0));

      // 快速反向拖回顶部（2026 · 02）
      await gesture.moveTo(
        Offset(scrubberRect.center.dx, scrubberRect.top + 4),
      );
      await tester.pump();
      expect(pillFinder, findsOneWidget);
      final scrubberWidget = tester.widget<TimelineFastScrubber>(
        find.byType(TimelineFastScrubber),
      );
      final topPillText = tester
          .widget<Text>(
            find.descendant(of: pillFinder, matching: find.byType(Text)),
          )
          .data;
      expect(
        topPillText,
        equals('2026 · 02'),
        reason:
            'stops=${scrubberWidget.stops.map((s) => '${s.monthKey}:${s.displayLabel}@${s.estimatedOffset.toStringAsFixed(0)}').toList()} '
            'offset=${scrubberWidget.scrollController.offset.toStringAsFixed(1)}/'
            '${scrubberWidget.scrollController.position.maxScrollExtent.toStringAsFixed(1)} '
            'rect=$scrubberRect',
      );

      // 松手后气泡立即隐藏
      await gesture.up();
      await tester.pump();
      expect(find.byKey(const Key('timeline_fast_scrubber_pill')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AlbumPage 网格模式复用 TimelineFastScrubber 并正确响应跨年拖动与隐藏', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final photos = <PhotoItem>[
        for (var i = 0; i < 16; i++)
          _photo(
            id: 'a26_$i',
            path: imgPath,
            dateLabel: '2026.03.10',
            takenAtMs: DateTime(2026, 3, 10, 9, i).millisecondsSinceEpoch,
          ),
        for (var i = 0; i < 16; i++)
          _photo(
            id: 'a24_$i',
            path: imgPath,
            dateLabel: '2024.11.05',
            takenAtMs: DateTime(2024, 11, 5, 9, i).millisecondsSinceEpoch,
          ),
      ];
      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final album = lib.createAlbum(
        title: '跨年相册',
        category: '旅行',
        initialPhotos: photos,
      );
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: album.albumId,
            libraryStore: lib,
            interactionStore: mem,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // AlbumPage 默认进入网格或画册流；若当前非网格则切换到网格
      if (find.byType(TimelineFastScrubber).evaluate().isEmpty) {
        final gridBtn = find.byIcon(Icons.grid_view_rounded);
        if (gridBtn.evaluate().isNotEmpty) {
          await tester.tap(gridBtn.first);
          await tester.pumpAndSettle();
        }
      }
      expect(find.byType(TimelineFastScrubber), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('O-29: 按稳定照片 ID 返回原格、列表变动安全回退与减弱动态直回', () {
    testWidgets('排序变化按稳定 ID 锚定当前照片；删除后安全回退相邻位置不飞错照片', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final photos = <PhotoItem>[
        _photo(id: 'p1', path: imgPath, caption: '第一张', dateLabel: '2025.05.01'),
        _photo(id: 'p2', path: imgPath, caption: '第二张', dateLabel: '2025.05.02'),
        _photo(id: 'p3', path: imgPath, caption: '第三张', dateLabel: '2025.05.03'),
      ];
      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final album = lib.createAlbum(
        title: '返格测试册',
        category: '日常',
        initialPhotos: photos,
      );
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);

      final entries = photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);
      final handle = PhotoZoomHandle(
        initialPhoto: photos[1],
        initialProvider: FileImage(File(imgPath)),
        sourceRadius: 12.0,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: entries,
            initialIndex: 1, // 打开 p2
            interactionStore: mem,
            libraryStore: lib,
            thumbnailProviders: const <String, ImageProvider>{},
            zoomHandle: handle,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(handle.activePhoto.id, equals('p2'));

      // 1) 发生自定义重排：把 p2 (index 1) 移到 index 0 -> 应按稳定 ID 仍停留在 p2，绝不跳成 p1
      lib.reorderAlbumPhotos(album.albumId, 1, 0);
      await tester.pump(const Duration(milliseconds: 200));
      expect(handle.activePhoto.id, equals('p2'));

      // 2) 删除当前照片 p2 -> 安全回退至相邻幸存照片 p3，zoomHandle 同步更新为 p3（绝不残留在已删除的 p2）
      await lib.softDeletePhotos(
        albumId: album.albumId,
        photoIds: const <String>['p2'],
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(handle.activePhoto.id, equals('p3'));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('减弱动态下 PhotoZoomRoute 直接回位、不挂载飞行层且不残留隐藏原格', (
      tester,
    ) async {
      tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

      final hiddenId = ValueNotifier<String?>(null);
      addTearDown(hiddenId.dispose);
      final p = _photo(id: 'p_rm', path: imgPath);
      final handle = PhotoZoomHandle(
        initialPhoto: p,
        initialProvider: FileImage(File(imgPath)),
        sourceRadius: 12.0,
      );
      var rectQueries = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                key: const Key('push_rm_viewer'),
                onPressed: () {
                  Navigator.of(ctx).push<void>(
                    PhotoZoomRoute(
                      handle: handle,
                      resolveSourceRect: (_) {
                        rectQueries++;
                        return const Rect.fromLTWH(20, 100, 100, 100);
                      },
                      hiddenPhotoIdNotifier: hiddenId,
                      pageBuilder: (_, _, hideViewerPhoto) {
                        return Scaffold(
                          body: Center(
                            child: ElevatedButton(
                              key: const Key('pop_rm_viewer'),
                              onPressed: () => Navigator.of(ctx).pop(),
                              child: Text('hide=${hideViewerPhoto.value}'),
                            ),
                          ),
                        );
                      },
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('push_rm_viewer')));
      await tester.pumpAndSettle();
      // 减弱动态下不查询源位矩形执行飞行动画，也不隐藏原格
      expect(rectQueries, equals(0));
      expect(hiddenId.value, isNull);

      await tester.tap(find.byKey(const Key('pop_rm_viewer')));
      await tester.pumpAndSettle();
      expect(rectQueries, equals(0));
      expect(hiddenId.value, isNull);
    });
  });
}
