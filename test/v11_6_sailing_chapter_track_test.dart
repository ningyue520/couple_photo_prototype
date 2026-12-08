import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album/tablet_album_split_view.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/album_day_chapters.dart';
import 'package:couple_photo_prototype/widgets/sailing_chapter_track.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);

List<SailingChapterItem> _buildSampleItems(int count) {
  const List<String> titles = <String>[
    '初抵京都',
    '清水寺晨光',
    '岚山秋枫',
    '鸭川晚风',
    '宇治茶室',
    '归程留影',
  ];
  return List<SailingChapterItem>.generate(count, (index) {
    final int day = index + 1;
    final String dayStr = day.toString().padLeft(2, '0');
    final String dateKey = '2025-11-${(14 + index).toString().padLeft(2, '0')}';
    return SailingChapterItem(
      id: dateKey,
      tag: 'DAY $dayStr',
      title: titles[index % titles.length],
      trailingText: '${6 + (index % 9)}',
      semanticLabel: 'DAY $dayStr ${titles[index % titles.length]}',
      itemKey: Key('album_rail_chapter_$dateKey'),
    );
  }, growable: false);
}

AlbumModel _buildSampleAlbum(int dayCount) {
  final List<PhotoItem> photos = <PhotoItem>[];
  const List<String> places = <String>[
    '京都 · 东山',
    '京都 · 清水寺',
    '京都 · 岚山',
    '京都 · 鸭川',
    '京都 · 宇治',
  ];
  for (int i = 0; i < dayCount; i++) {
    final int day = 14 + i;
    final String dateStr = '2025.11.${day.toString().padLeft(2, '0')}';
    photos.add(
      PhotoItem(
        id: 'photo_day_${i + 1}',
        assetPath: 'missing_placeholder_${i + 1}.png',
        aspectHint: i.isEven ? 'landscape' : 'portrait',
        caption: '第 ${i + 1} 天留影',
        dateLabel: dateStr,
        timeLabel: '10:30',
        takenAtMs: DateTime(2025, 11, day, 10, 30).millisecondsSinceEpoch,
        location: places[i % places.length],
      ),
    );
  }
  return AlbumModel(
    albumId: 'alb_kyoto_autumn',
    title: '京都秋日行',
    subtitle: '红叶与晚风的五日手记',
    date: '2025.11.14–11.18',
    coupleLabel: '林叙 & 晚星',
    category: '旅行',
    coverPhotoId: photos.isNotEmpty ? photos.first.id : '',
    closingLine: '山枫与晚风都留在纸页里。',
    photos: photos,
  );
}

Future<void> _pumpSteps(WidgetTester tester, int totalMs, {int stepMs = 40}) async {
  final int steps = (totalMs / stepMs).ceil();
  for (int i = 0; i < steps; i++) {
    await tester.pump(Duration(milliseconds: stepMs));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_storageChannel, (_) async => null);
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_storageChannel, null);
  });

  group('1. SailingTrackGeometry 曲线凹湾与端点对接数学不变量', () {
    test('远离活跃行保持笔直，活跃行中心柔和向左微弯，首尾圆环连接点严格回归基准轴', () {
      const SailingTrackGeometry geometry = SailingTrackGeometry(
        itemCount: 6,
        cardHeight: 36.0,
        rowGap: 6.0,
      );

      final double boatY = geometry.centerYForIndex(2.0);
      final double farTopX = geometry.railXAt(geometry.lineStartY, boatY);
      final double farBottomX = geometry.railXAt(geometry.lineEndY, boatY);
      final double bayCenterX = geometry.railXAt(boatY, boatY);

      expect(farTopX, closeTo(SailingTrackGeometry.railBaseX, 0.001));
      expect(farBottomX, closeTo(SailingTrackGeometry.railBaseX, 0.001));
      expect(bayCenterX, lessThan(SailingTrackGeometry.railBaseX - 10.0));
      expect(bayCenterX, greaterThan(0.0));

      // 单章节时首尾端点包络仍保证准确对接圆环
      const SailingTrackGeometry single = SailingTrackGeometry(
        itemCount: 1,
        cardHeight: 36.0,
        rowGap: 6.0,
      );
      final double singleBoatY = single.centerYForIndex(0.0);
      expect(
        single.railXAt(single.lineStartY, singleBoatY),
        closeTo(SailingTrackGeometry.railBaseX, 0.001),
      );
      expect(
        single.railXAt(single.lineEndY, singleBoatY),
        closeTo(SailingTrackGeometry.railBaseX, 0.001),
      );
      expect(
        single.railXAt(singleBoatY, singleBoatY),
        lessThan(SailingTrackGeometry.railBaseX - 8.0),
      );
    });
  });

  group('2. SailingChapterTrack 独立组件交互、临界阻尼弹簧与 reduceMotion', () {
    testWidgets('多章节渲染、保留 album_rail_chapter_* Key、点击准确回调且临界阻尼滑行无过冲', (
      tester,
    ) async {
      final ValueNotifier<int> activeNotifier = ValueNotifier<int>(0);
      addTearDown(activeNotifier.dispose);

      final List<SailingChapterItem> items = _buildSampleItems(6);
      final List<int> tappedIndices = <int>[];
      final GlobalKey<SailingChapterTrackState> trackKey =
          GlobalKey<SailingChapterTrackState>();
      final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            backgroundColor: theme.paperFrameBg,
            body: SizedBox(
              width: 280,
              child: SingleChildScrollView(
                child: SailingChapterTrack(
                  key: trackKey,
                  items: items,
                  activeIndexNotifier: activeNotifier,
                  theme: theme,
                  onSelectIndex: tappedIndices.add,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('sailing_chapter_track_canvas')), findsOneWidget);
      for (final SailingChapterItem item in items) {
        expect(find.byKey(item.itemKey!), findsOneWidget);
      }

      // 点击第 3 章（索引 2）验证回调
      await tester.tap(find.byKey(const Key('album_rail_chapter_2025-11-16')));
      await tester.pump(const Duration(milliseconds: 120));
      expect(tappedIndices, <int>[2]);

      // 切换活跃章节 0 -> 4，采样滑行过程验证平滑推进与零过冲
      activeNotifier.value = 4;
      await tester.pump();

      double maxPos = 0.0;
      bool sawMidFlight = false;
      bool sawTilt = false;
      for (int i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 24));
        final SailingBoatSnapshot snap = trackKey.currentState!.debugSnapshot(
          trackKey.currentContext!,
        );
        if (snap.indexPosition > 0.2 && snap.indexPosition < 3.8) {
          sawMidFlight = true;
        }
        if (snap.tiltRadians.abs() > 0.001) {
          sawTilt = true;
        }
        if (snap.indexPosition > maxPos) {
          maxPos = snap.indexPosition;
        }
      }

      expect(sawMidFlight, isTrue, reason: '小船应经临界阻尼弹簧平滑滑行而非瞬跳');
      expect(sawTilt, isTrue, reason: '滑行期间小船应呈现微倾航行姿态');
      expect(maxPos, lessThanOrEqualTo(4.02), reason: '临界阻尼弹簧严禁过冲');

      final SailingBoatSnapshot settled = trackKey.currentState!.debugSnapshot(
        trackKey.currentContext!,
      );
      expect(settled.indexPosition, closeTo(4.0, 0.02));
      expect(settled.tiltRadians, closeTo(0.0, 0.005));

      // 卸载后继续触发 notifier 严禁报错（验证严格 dispose 与 removeListener）
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(() => activeNotifier.value = 1, returnsNormally);
    });

    testWidgets('reduceMotion 模式下直达目标行无滑行过冲且倾角归零', (tester) async {
      final ValueNotifier<int> activeNotifier = ValueNotifier<int>(0);
      addTearDown(activeNotifier.dispose);

      final GlobalKey<SailingChapterTrackState> trackKey =
          GlobalKey<SailingChapterTrackState>();
      final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      );

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              disableAnimations: true,
            ),
            child: Scaffold(
              backgroundColor: theme.paperFrameBg,
              body: SizedBox(
                width: 280,
                child: SingleChildScrollView(
                  child: SailingChapterTrack(
                    key: trackKey,
                    items: _buildSampleItems(6),
                    activeIndexNotifier: activeNotifier,
                    theme: theme,
                    onSelectIndex: (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      activeNotifier.value = 5;
      await tester.pump();

      final SailingBoatSnapshot immediate = trackKey.currentState!
          .debugSnapshot(trackKey.currentContext!);
      expect(immediate.indexPosition, closeTo(5.0, 0.001));
      expect(immediate.tiltRadians, 0.0);

      await _pumpSteps(tester, 180);
      final SailingBoatSnapshot afterFade = trackKey.currentState!
          .debugSnapshot(trackKey.currentContext!);
      expect(afterFade.opacity, closeTo(1.0, 0.01));
    });

    testWidgets('可滚动长目录（24 章）滚动后小船中心与目标行屏幕坐标零漂移对齐', (
      tester,
    ) async {
      final ValueNotifier<int> activeNotifier = ValueNotifier<int>(0);
      final ScrollController scrollController = ScrollController();
      addTearDown(activeNotifier.dispose);
      addTearDown(scrollController.dispose);

      final List<SailingChapterItem> items = _buildSampleItems(24);
      final List<int> tapped = <int>[];
      final GlobalKey<SailingChapterTrackState> trackKey =
          GlobalKey<SailingChapterTrackState>();
      final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            backgroundColor: theme.paperFrameBg,
            body: Center(
              child: SizedBox(
                width: 280,
                height: 280,
                child: SailingChapterTrack(
                  key: trackKey,
                  items: items,
                  activeIndexNotifier: activeNotifier,
                  theme: theme,
                  scrollController: scrollController,
                  onSelectIndex: tapped.add,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 向下滚动 320dp 并切换活跃章节至第 10 章（索引 9）
      scrollController.jumpTo(320.0);
      activeNotifier.value = 9;
      await _pumpSteps(tester, 700);

      final Key targetRowKey = items[9].itemKey!;
      expect(find.byKey(targetRowKey), findsOneWidget);

      final RenderBox trackBox =
          tester.renderObject<RenderBox>(find.byKey(trackKey));
      final Offset trackTopLeft = trackBox.localToGlobal(Offset.zero);
      final Offset rowCenterGlobal = tester.getCenter(find.byKey(targetRowKey));
      final SailingBoatSnapshot snap = trackKey.currentState!.debugSnapshot(
        trackKey.currentContext!,
      );
      final double paintedBoatGlobalY =
          trackTopLeft.dy - scrollController.offset + snap.boatCenterY;

      expect(
        (paintedBoatGlobalY - rowCenterGlobal.dy).abs(),
        lessThan(0.5),
        reason: '滚动后小船游标绘制 Y 必须与目标章节行中心逐像素对齐（零漂移）',
      );

      await tester.tap(find.byKey(targetRowKey));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tapped, <int>[9]);
    });
  });

  group('3. 六套 GalleryThemePack 全覆盖 + 窄屏 320×568 @1.5x + 空/单章边界', () {
    testWidgets('全部 6 套主题（含晨光奶白与静夜暖炭）在 320×568 @1.5x 大字号下零溢出', (
      tester,
    ) async {
      final ValueNotifier<int> activeNotifier = ValueNotifier<int>(1);
      addTearDown(activeNotifier.dispose);

      final List<SailingChapterItem> items = <SailingChapterItem>[
        const SailingChapterItem(
          id: '2025-11-14',
          tag: 'DAY 01',
          title: '京都东山清水寺超长标题测试自动省略截断不溢出',
          trailingText: '18',
          itemKey: Key('album_rail_chapter_2025-11-14'),
        ),
        const SailingChapterItem(
          id: '2025-11-15',
          tag: 'DAY 02',
          title: '岚山渡月桥与保津川秋枫',
          trailingText: '24',
          itemKey: Key('album_rail_chapter_2025-11-15'),
        ),
        const SailingChapterItem(
          id: '2025-11-16',
          tag: 'DAY 03',
          title: '宇治平等院茶室慢游',
          trailingText: '12',
          itemKey: Key('album_rail_chapter_2025-11-16'),
        ),
      ];

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      for (final GalleryThemeId themeId in GalleryThemeId.values) {
        final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
            themeId: themeId,
          );
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<String>('theme_${themeId.storageValue}'),
              debugShowCheckedModeBanner: false,
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 568),
                  textScaler: TextScaler.linear(1.5),
                ),
                child: Scaffold(
                  backgroundColor: theme.paperFrameBg,
                  body: SailingChapterTrack(
                    items: items,
                    activeIndexNotifier: activeNotifier,
                    theme: theme,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    onSelectIndex: (_) {},
                  ),
                ),
              ),
            ),
          );
          await _pumpSteps(tester, 200);
        } finally {
          FlutterError.onError = prevOnError;
        }
        expect(
          errors,
          isEmpty,
          reason: '主题 ${themeId.label} 在 320×568 @1.5x 下出现异常或溢出: $errors',
        );
      }
    });

    testWidgets('空章节、单章节与动态缩减章节数边界零异常', (tester) async {
      final ValueNotifier<int> activeNotifier = ValueNotifier<int>(4);
      addTearDown(activeNotifier.dispose);
      final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      Widget buildTrack(List<SailingChapterItem> items) => MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: SizedBox(
            width: 280,
            height: 300,
            child: SailingChapterTrack(
              items: items,
              activeIndexNotifier: activeNotifier,
              theme: theme,
              onSelectIndex: (_) {},
            ),
          ),
        ),
      );

      // 1) 空章节
      await tester.pumpWidget(buildTrack(const <SailingChapterItem>[]));
      await tester.pump();
      expect(
        find.byKey(const Key('sailing_chapter_track_sliver_canvas')),
        findsNothing,
      );

      // 2) 单章节
      final List<SailingChapterItem> single = _buildSampleItems(1);
      await tester.pumpWidget(buildTrack(single));
      await tester.pump();
      expect(find.byKey(single.first.itemKey!), findsOneWidget);

      // 3) 多章节后动态缩减为 2 章节（原 activeIndex = 4 应安全钳制）
      await tester.pumpWidget(buildTrack(_buildSampleItems(6)));
      await _pumpSteps(tester, 240);
      await tester.pumpWidget(buildTrack(_buildSampleItems(2)));
      await _pumpSteps(tester, 240);
      expect(find.byKey(const Key('album_rail_chapter_2025-11-14')), findsOneWidget);
      expect(find.byKey(const Key('album_rail_chapter_2025-11-15')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('4. TabletAlbumSplitView 平板横屏 1280×800 集成验收', () {
    testWidgets('晨光奶白与静夜暖炭主题 1280×800 零溢出，左栏骨架与全部 Key 完整保留', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final MemoryInteractionStore interactionStore = MemoryInteractionStore();
      await interactionStore.load();

      final AlbumModel multiDayAlbum = _buildSampleAlbum(5);
      final List<AlbumDayChapter> multiChapters = AlbumDayChapterBuilder.build(
        multiDayAlbum,
      );
      final ValueNotifier<int> activeChapterNotifier = ValueNotifier<int>(0);
      addTearDown(activeChapterNotifier.dispose);

      for (final GalleryThemeId themeId in <GalleryThemeId>[
        GalleryThemeId.warmPaper,
        GalleryThemeId.eveningCinema,
      ]) {
        final List<AlbumDayChapter> selectedChapters = <AlbumDayChapter>[];
        final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
            themeId: themeId,
          );
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<String>('split_${themeId.storageValue}'),
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                backgroundColor: theme.canvasBase,
                body: TabletAlbumSplitView(
                  album: multiDayAlbum,
                  theme: theme,
                  interactionStore: interactionStore,
                  layoutMode: AlbumLayoutMode.editorial,
                  photoFilter: AlbumPhotoFilter.all,
                  motionCount: 0,
                  featuredCount: 2,
                  chapterByDayEnabled: true,
                  dayChapters: multiChapters,
                  activeChapterIndexNotifier: activeChapterNotifier,
                  isSelecting: false,
                  isReordering: false,
                  customOrderEnabled: false,
                  canManage: true,
                  onBack: () {},
                  onAddPhotos: () {},
                  onToggleSelecting: () {},
                  onMoreTap: () {},
                  onModeChanged: (_) {},
                  onFilterChanged: (_) {},
                  onToggleChapterByDay: () {},
                  onSelectChapter: selectedChapters.add,
                  rightStage: const ColoredBox(
                    key: Key('test_right_stage_clean'),
                    color: Colors.transparent,
                    child: SizedBox.expand(),
                  ),
                ),
              ),
            ),
          );
          await _pumpSteps(tester, 250);

          // 左栏原骨架（封面、筛选胶囊、底部操作钮）与右侧舞台 100% 保持原样
          expect(
            find.byKey(const Key('album_tablet_landscape_split_view')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('album_tablet_left_rail')), findsOneWidget);
          expect(find.byKey(const Key('album_filter_all')), findsOneWidget);
          expect(find.byKey(const Key('album_chapter_toggle')), findsOneWidget);
          expect(find.text('添置照片'), findsOneWidget);
          expect(find.text('管理'), findsOneWidget);
          expect(find.byKey(const Key('test_right_stage_clean')), findsOneWidget);

          // 曲线小船章节轨已接入且完整保留原有 Key
          expect(
            find.byKey(const Key('album_tablet_chapter_tree')),
            findsOneWidget,
          );
          expect(find.byType(SliverSailingChapterTrack), findsOneWidget);
          for (final AlbumDayChapter chapter in multiChapters) {
            expect(
              find.byKey(Key('album_rail_chapter_${chapter.dateKey}')),
              findsOneWidget,
            );
          }

          // 点击第 3 天章节并切换活跃章节索引
          final AlbumDayChapter targetChapter = multiChapters[2];
          final Finder targetFinder = find.byKey(
            Key('album_rail_chapter_${targetChapter.dateKey}'),
          );
          await tester.ensureVisible(targetFinder);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(targetFinder);
          activeChapterNotifier.value = 2;
          await _pumpSteps(tester, 450);

          expect(selectedChapters, hasLength(1));
          expect(selectedChapters.first.dateKey, targetChapter.dateKey);
        } finally {
          FlutterError.onError = prevOnError;
        }
        expect(
          errors,
          isEmpty,
          reason: 'TabletAlbumSplitView(${themeId.label}) 出现异常或溢出: $errors',
        );
      }

      // 单章节与空章节边界验证
      final AdaptivePhotoTheme warmTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      for (final List<AlbumDayChapter> boundaryChapters
          in <List<AlbumDayChapter>>[
            const <AlbumDayChapter>[],
            AlbumDayChapterBuilder.build(_buildSampleAlbum(1)),
          ]) {
        final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<int>(boundaryChapters.length),
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                backgroundColor: warmTheme.canvasBase,
                body: TabletAlbumSplitView(
                  album: _buildSampleAlbum(boundaryChapters.length),
                  theme: warmTheme,
                  interactionStore: interactionStore,
                  layoutMode: AlbumLayoutMode.editorial,
                  photoFilter: AlbumPhotoFilter.all,
                  motionCount: 0,
                  featuredCount: 0,
                  chapterByDayEnabled: true,
                  dayChapters: boundaryChapters,
                  activeChapterIndexNotifier: activeChapterNotifier,
                  isSelecting: false,
                  isReordering: false,
                  customOrderEnabled: false,
                  canManage: boundaryChapters.isNotEmpty,
                  onBack: () {},
                  onAddPhotos: () {},
                  onToggleSelecting: boundaryChapters.isNotEmpty ? () {} : null,
                  onMoreTap: () {},
                  onModeChanged: (_) {},
                  onFilterChanged: (_) {},
                  onToggleChapterByDay: () {},
                  onSelectChapter: (_) {},
                  rightStage: const SizedBox.expand(),
                ),
              ),
            ),
          );
          await _pumpSteps(tester, 200);
          if (boundaryChapters.isEmpty) {
            expect(
              find.byKey(const Key('album_tablet_chapter_tree')),
              findsNothing,
            );
          } else {
            expect(
              find.byKey(const Key('album_tablet_chapter_tree')),
              findsOneWidget,
            );
            expect(
              find.byKey(
                Key('album_rail_chapter_${boundaryChapters.first.dateKey}'),
              ),
              findsOneWidget,
            );
          }
        } finally {
          FlutterError.onError = prevOnError;
        }
        expect(
          errors,
          isEmpty,
          reason: 'TabletAlbumSplitView 章节数=${boundaryChapters.length} 边界报错: $errors',
        );
      }
    });

    testWidgets('快速反向切章（0→4 中途急切回 0）零反冲过冲零回弹', (tester) async {
      final ValueNotifier<int> activeNotifier = ValueNotifier<int>(0);
      addTearDown(activeNotifier.dispose);
      final GlobalKey<SailingChapterTrackState> trackKey =
          GlobalKey<SailingChapterTrackState>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              height: 460,
              child: SailingChapterTrack(
                key: trackKey,
                items: _buildSampleItems(5),
                activeIndexNotifier: activeNotifier,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.warmPaper,
                ),
                onSelectIndex: (idx) => activeNotifier.value = idx,
              ),
            ),
          ),
        ),
      );
      await _pumpSteps(tester, 120);

      activeNotifier.value = 4;
      await _pumpSteps(tester, 80);
      final double turnPos = trackKey.currentState!
          .debugSnapshot(tester.element(find.byKey(trackKey)))
          .indexPosition;
      expect(turnPos, greaterThan(0.2));

      activeNotifier.value = 0;
      double prev = turnPos;
      for (int i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final double cur = trackKey.currentState!
            .debugSnapshot(tester.element(find.byKey(trackKey)))
            .indexPosition;
        expect(
          cur,
          lessThanOrEqualTo(prev + 0.002),
          reason: '急转回第 0 章期间不得继续向下反冲（step=$i prev=$prev cur=$cur）',
        );
        expect(
          cur,
          greaterThanOrEqualTo(-0.001),
          reason: '抵达第 0 章不得向上过冲回弹（step=$i cur=$cur）',
        );
        prev = cur;
      }
      expect(prev, closeTo(0.0, 0.02));
    });

    testWidgets('平板横屏真实 AlbumPage 点击 DAY 02 期间与落定后小船单调顺流、绝不中途或触底弹回 DAY 01', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final List<PhotoItem> twoDayPhotos = <PhotoItem>[
        for (int i = 0; i < 4; i++)
          PhotoItem(
            id: 'd1_p$i',
            assetPath: 'missing_d1_$i.png',
            aspectHint: 'landscape',
            dateLabel: '2026.12.04',
            timeLabel: '10:0$i',
            location: '旧街',
            caption: '第一天 $i',
            takenAtMs: DateTime(2026, 12, 4, 10, i).millisecondsSinceEpoch,
            presetWhispers: const <WhisperNote>[],
          ),
        for (int i = 0; i < 15; i++)
          PhotoItem(
            id: 'd2_p$i',
            assetPath: 'missing_d2_$i.png',
            aspectHint: 'portrait',
            dateLabel: '2026.12.07',
            timeLabel: '14:${(10 + i).toString().padLeft(2, '0')}',
            location: '海边',
            caption: '第二天 $i',
            takenAtMs: DateTime(2026, 12, 7, 14, 10 + i).millisecondsSinceEpoch,
            presetWhispers: const <WhisperNote>[],
          ),
      ];

      final AlbumLibraryStore libraryStore = AlbumLibraryStore(
        extractPalette: (_) async => const ExtractedPhotoPalette(
          primaryHex: '#4A423B',
          secondaryHex: '#6B7B6E',
          highlightHex: '#E2C08D',
          isLight: false,
        ),
        useDetailedStorage: false,
      );
      await libraryStore.load();
      final AlbumModel twoDayAlbum = libraryStore.createAlbum(
        title: '双日防回弹测试册',
        category: '日常',
        initialPhotos: twoDayPhotos,
      );
      final MemoryInteractionStore interactionStore = MemoryInteractionStore(
        useDetailedStorage: false,
      );
      await interactionStore.load();
      final VaultStore vaultStore = VaultStore();

      await tester.pumpWidget(
        VaultScope(
          notifier: vaultStore,
          child: MaterialApp(
            home: AlbumPage(
              albumId: twoDayAlbum.albumId,
              libraryStore: libraryStore,
              interactionStore: interactionStore,
            ),
          ),
        ),
      );
      await _pumpSteps(tester, 240);

      final Finder day2Finder = find.byKey(
        const Key('album_rail_chapter_2026-12-07'),
      );
      if (day2Finder.evaluate().isEmpty) {
        await tester.tap(find.byKey(const Key('album_chapter_toggle')));
        await _pumpSteps(tester, 200);
      }
      expect(day2Finder, findsOneWidget);

      await tester.tap(day2Finder);

      final SliverSailingChapterTrackState trackState =
          tester.state<SliverSailingChapterTrackState>(
            find.byType(SliverSailingChapterTrack),
          );
      final BuildContext trackCtx = tester.element(
        find.byType(SliverSailingChapterTrack),
      );

      double maxSeen = 0.0;
      for (int i = 0; i < 45; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        final double pos = trackState.debugSnapshot(trackCtx).indexPosition;
        expect(
          pos,
          greaterThanOrEqualTo(maxSeen - 0.005),
          reason:
              '点击 DAY 02 后滚动期间与落定后小船绝不得向 DAY 01 回弹（step=$i maxSeen=$maxSeen cur=$pos）',
        );
        if (pos > maxSeen) maxSeen = pos;
      }

      expect(
        trackState.debugSnapshot(trackCtx).indexPosition,
        closeTo(1.0, 0.02),
        reason: '动画与滚动彻底结束后小船应稳稳停泊在 DAY 02（1.0）',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpSteps(tester, 200);
      vaultStore.dispose();
      libraryStore.dispose();
      interactionStore.dispose();
    });
  });
}
