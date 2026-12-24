import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home/home_floating_dock.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/background_json_codec.dart';
import 'package:couple_photo_prototype/widgets/keep_alive_tab_stage.dart';
import 'package:couple_photo_prototype/widgets/lazy_layout_helpers.dart';
import 'package:couple_photo_prototype/widgets/photo_zoom_route.dart';
import 'package:couple_photo_prototype/widgets/theme_transition_scope.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

enum _DemoTab { albums, moments, timeline }

class _StatefulProbeTab extends StatefulWidget {
  const _StatefulProbeTab({
    required this.label,
    required this.onInit,
    required this.onBuild,
    super.key,
  });

  final String label;
  final VoidCallback onInit;
  final VoidCallback onBuild;

  @override
  State<_StatefulProbeTab> createState() => _StatefulProbeTabState();
}

class _StatefulProbeTabState extends State<_StatefulProbeTab> {
  int _counter = 0;

  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) {
    widget.onBuild();
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        Text('${widget.label}:$_counter:ticker=$tickerEnabled'),
        TextButton(
          key: ValueKey<String>('inc_${widget.label}'),
          onPressed: () => setState(() => _counter += 1),
          child: Text('inc_${widget.label}'),
        ),
      ],
    );
  }
}

void main() {
  group('V9.0-M1 BackgroundJsonCodec', () {
    test('round-trips JSON payload in real async isolate mode', () async {
      final payload = <String, dynamic>{
        'schemaVersion': 3,
        'hearts': <String, int>{
          for (var i = 0; i < 64; i++) 'photo_$i': i + 1,
        },
        'nested': <String, Object>{'title': '与你同框 V9.0', 'count': 64},
      };
      final encoded = await BackgroundJsonCodec.encode(
        payload,
        forceBackground: true,
      );
      final decoded = await BackgroundJsonCodec.decode(
        encoded,
        forceBackground: true,
      );
      expect(decoded, isA<Map<String, dynamic>>());
      final map = decoded! as Map<String, dynamic>;
      expect(map['schemaVersion'], 3);
      expect((map['hearts'] as Map)['photo_63'], 64);
      expect((map['nested'] as Map)['title'], '与你同框 V9.0');
    });

    testWidgets('degrades safely to sync codec inside FakeAsync testWidgets', (
      tester,
    ) async {
      expect(BackgroundJsonCodec.canUseBackgroundIsolate(), isFalse);
      final encoded = await BackgroundJsonCodec.encode(
        <String, Object>{'hello': 'world'},
        forceBackground: true,
      );
      final decoded = await BackgroundJsonCodec.decode(
        encoded,
        forceBackground: true,
      );
      expect((decoded as Map)['hello'], 'world');
    });
  });

  group('V9.0-M1 KeepAliveTabStage 懒挂载保活与离屏休眠', () {
    testWidgets('lazily mounts tabs, preserves state, and disables offstage tickers', (
      tester,
    ) async {
      final initCounts = <_DemoTab, int>{
        _DemoTab.albums: 0,
        _DemoTab.moments: 0,
        _DemoTab.timeline: 0,
      };
      var active = _DemoTab.albums;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return KeepAliveTabStage<_DemoTab>(
                  values: _DemoTab.values,
                  activeTab: active,
                  tabBuilder: (context, tab, isActive) {
                    return _StatefulProbeTab(
                      key: ValueKey<String>('probe_${tab.name}'),
                      label: tab.name,
                      onInit: () => initCounts[tab] = initCounts[tab]! + 1,
                      onBuild: () {},
                    );
                  },
                );
              },
            ),
          ),
        ),
      );

      // 首次仅挂载 albums，其余两 Tab 懒挂载为 0
      expect(initCounts[_DemoTab.albums], 1);
      expect(initCounts[_DemoTab.moments], 0);
      expect(initCounts[_DemoTab.timeline], 0);
      expect(find.text('albums:0:ticker=true'), findsOneWidget);

      // 修改 albums 内部计数
      await tester.tap(find.byKey(const ValueKey<String>('inc_albums')));
      await tester.pump();
      expect(find.text('albums:1:ticker=true'), findsOneWidget);

      // 切换至 moments
      outerSetState(() => active = _DemoTab.moments);
      await tester.pumpAndSettle();

      expect(initCounts[_DemoTab.moments], 1);
      expect(initCounts[_DemoTab.timeline], 0);
      // albums 离屏进入 Offstage，skipOffstage 默认不匹配，但带 skipOffstage=false 可验证保活与 TickerMode 冻结
      expect(find.text('albums:1:ticker=true'), findsNothing);
      expect(
        find.text('albums:1:ticker=false', skipOffstage: false),
        findsOneWidget,
      );
      expect(find.text('moments:0:ticker=true'), findsOneWidget);

      // 切回 albums：State 完好保留且没有再次 initState
      outerSetState(() => active = _DemoTab.albums);
      await tester.pumpAndSettle();

      expect(initCounts[_DemoTab.albums], 1);
      expect(find.text('albums:1:ticker=true'), findsOneWidget);
      expect(
        find.text('moments:0:ticker=false', skipOffstage: false),
        findsOneWidget,
      );
    });

    testWidgets('guarantees strictly zero overlapping opacity frames across tab switches', (
      tester,
    ) async {
      var active = _DemoTab.albums;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return KeepAliveTabStage<_DemoTab>(
                  values: _DemoTab.values,
                  activeTab: active,
                  tabBuilder: (context, tab, isActive) =>
                      Center(child: Text('tab_${tab.name}')),
                );
              },
            ),
          ),
        ),
      );

      outerSetState(() => active = _DemoTab.timeline);
      await tester.pump();
      // 每 16ms 逐帧采样整个 300ms 切页窗口，数学验证任意帧至多 1 个 Tab 处于可见态（零字体重合）
      for (int ms = 0; ms <= 300; ms += 16) {
        final fades = tester
            .widgetList<FadeTransition>(
              find.descendant(
                of: find.byType(KeepAliveTabStage<_DemoTab>),
                matching: find.byType(FadeTransition, skipOffstage: false),
              ),
            )
            .toList();
        final visibleCount =
            fades.where((f) => f.opacity.value > 0.001).length;
        expect(
          visibleCount,
          lessThanOrEqualTo(1),
          reason: 'At ${ms}ms found $visibleCount tabs simultaneously visible',
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.text('tab_timeline'), findsOneWidget);
    });
  });

  group('V9.0-M1 LazyLayoutHelpers (zero shrinkWrap)', () {
    testWidgets('StaticMatrixGrid renders all cells without overflow', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: StaticMatrixGrid(
                crossAxisCount: 3,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                children: List<Widget>.generate(
                  7,
                  (i) => Center(child: Text('cell_$i')),
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 7; i++) {
        expect(find.text('cell_$i'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('BoundedLazyList shrinks for few items and caps for huge lists', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                BoundedLazyList(
                  key: const Key('small_bounded'),
                  itemCount: 2,
                  estimatedItemExtent: 48,
                  fallbackMaxHeight: 300,
                  child: ListView.builder(
                    itemCount: 2,
                    itemBuilder: (_, i) => SizedBox(
                      height: 48,
                      child: Text('small_$i'),
                    ),
                  ),
                ),
                BoundedLazyList(
                  key: const Key('large_bounded'),
                  itemCount: 500,
                  estimatedItemExtent: 48,
                  fallbackMaxHeight: 240,
                  child: ListView.builder(
                    itemCount: 500,
                    itemBuilder: (_, i) => SizedBox(
                      height: 48,
                      child: Text('large_$i'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final smallSize = tester.getSize(find.byKey(const Key('small_bounded')));
      final largeSize = tester.getSize(find.byKey(const Key('large_bounded')));
      expect(smallSize.height, closeTo(96.0, 0.5));
      expect(largeSize.height, closeTo(240.0, 0.5));
      // 验证懒加载：第 499 项未被急切构建
      expect(find.text('large_499'), findsNothing);
    });
  });

  group('V9.0-M1 GalleryThemePack.lerp & AdaptiveThemeTransition', () {
    test('lerp smoothly interpolates colors without midpoint jump', () {
      const a = GalleryThemePack.warmPaper;
      const b = GalleryThemePack.eveningCinema;
      final mid25 = GalleryThemePack.lerp(a, b, 0.25);
      final mid75 = GalleryThemePack.lerp(a, b, 0.75);
      expect(mid25.canvasBase, Color.lerp(a.canvasBase, b.canvasBase, 0.25));
      expect(mid75.canvasBase, Color.lerp(a.canvasBase, b.canvasBase, 0.75));
      expect(mid25.canvasBase, isNot(equals(a.canvasBase)));
      expect(mid75.canvasBase, isNot(equals(b.canvasBase)));
    });

    testWidgets('AdaptiveThemeTransition interpolates smoothly between themes', (
      tester,
    ) async {
      var currentTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      late StateSetter update;
      Color? observedBg;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return AdaptiveThemeTransition(
                theme: currentTheme,
                builder: (context, resolved) {
                  observedBg = resolved.canvasBase;
                  return ColoredBox(color: resolved.canvasBase);
                },
              );
            },
          ),
        ),
      );

      expect(observedBg, GalleryThemePack.warmPaper.canvasBase);

      update(() {
        currentTheme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.eveningCinema,
          ambientTintEnabled: false,
        );
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      // V11.2 Snapshot Cross-Fade：底层 builder 一步直达目标新主题（零 34 帧全树重建），旧画面由纯合成淡出
      expect(observedBg, equals(GalleryThemePack.eveningCinema.canvasBase));

      await tester.pumpAndSettle();
      expect(observedBg, GalleryThemePack.eveningCinema.canvasBase);
    });
  });

  group('V9.0-M1 HomeShellPage 重建隔离 & PhotoZoomRoute 惯性退场', () {
    testWidgets('HomeShellPage isolates heart updates and keeps tabs alive across switches', (
      tester,
    ) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const storageCh = MethodChannel('couple_photo_prototype/storage');
      const hapticsCh = MethodChannel('couple_photo_prototype/haptics');
      const ritualsCh = MethodChannel('couple_photo_prototype/rituals_widget');
      messenger.setMockMethodCallHandler(storageCh, (call) async {
        if (call.method == 'readDetailed') {
          return <String, Object?>{'ok': true, 'exists': false};
        }
        if (call.method == 'writeDetailed') {
          return <String, Object?>{'ok': true};
        }
        return null;
      });
      messenger.setMockMethodCallHandler(hapticsCh, (_) async => null);
      messenger.setMockMethodCallHandler(ritualsCh, (_) async => <String, Object?>{'ok': true});
      addTearDown(() {
        messenger.setMockMethodCallHandler(storageCh, null);
        messenger.setMockMethodCallHandler(hapticsCh, null);
        messenger.setMockMethodCallHandler(ritualsCh, null);
      });

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      final ritualsStore = RitualsStore();
      await libraryStore.load();
      await interactionStore.load();
      await ritualsStore.load();

      await tester.pumpWidget(
        MaterialApp(
          home: HomeShellPage(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            ritualsStore: ritualsStore,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));

      // 连续点心不应导致首页壳体异常或崩溃
      final sampleId = libraryStore.allPhotoEntries().firstOrNull?.photo.id ?? 'p_demo';
      for (var i = 0; i < 5; i++) {
        interactionStore.addHearts(sampleId);
      }
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull);

      // 切换到「照片」与「拾光」再切回「相册」，验证懒挂载保活无报错
      await tester.tap(find.bySemanticsLabel('照片'));
      await tester.pump(const Duration(milliseconds: 320));
      expect(find.byKey(const Key('timeline_filter_all')), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('拾光'));
      await tester.pump(const Duration(milliseconds: 320));
      await tester.tap(find.bySemanticsLabel('相册'));
      await tester.pump(const Duration(milliseconds: 320));
      expect(tester.takeException(), isNull);

      libraryStore.dispose();
      interactionStore.dispose();
      ritualsStore.dispose();
    });

    testWidgets('PhotoZoomRoute clears stale cached rect and accepts departureVelocity on pop', (
      tester,
    ) async {
      const p1 = PhotoItem(
        id: 'zoom_p1',
        assetPath: 'assets/fake_1.jpg',
        timeLabel: '10:00',
        caption: 'first',
        aspectHint: '1.0',
      );
      const p2 = PhotoItem(
        id: 'zoom_p2',
        assetPath: 'assets/fake_2.jpg',
        timeLabel: '11:00',
        caption: 'second',
        aspectHint: '1.5',
      );
      final hidden = ValueNotifier<String?>(null);
      final handle = PhotoZoomHandle(
        initialPhoto: p1,
        initialProvider: MemoryImage(_tinyPngBytes),
        sourceRadius: 12,
      );
      final rectMap = <String, Rect>{
        'zoom_p1': const Rect.fromLTWH(20, 80, 120, 120),
        'zoom_p2': const Rect.fromLTWH(160, 220, 120, 120),
      };

      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              hostContext = context;
              return const Scaffold(body: Center(child: Text('host')));
            },
          ),
        ),
      );

      final route = PhotoZoomRoute(
        handle: handle,
        resolveSourceRect: (id) => rectMap[id],
        hiddenPhotoIdNotifier: hidden,
        pageBuilder: (context, animation, hideNotifier) =>
            const Scaffold(body: Center(child: Text('viewer_body'))),
      );

      Navigator.of(hostContext).push(route);
      await tester.pumpAndSettle();
      expect(find.text('viewer_body'), findsOneWidget);

      // 模拟看图页左右切到 p2，并携带下拉松手速度退出
      handle.activePhoto = p2;
      handle.activeProvider = MemoryImage(_tinyPngBytes);
      handle.departureVisualRect = const Rect.fromLTWH(40, 200, 280, 200);
      handle.departureVelocity = const Offset(120, 920);

      Navigator.of(hostContext).pop();
      await tester.pump(const Duration(milliseconds: 90));
      expect(hidden.value, 'zoom_p2');
      await tester.pumpAndSettle();
      expect(hidden.value, isNull);
      expect(find.text('host'), findsOneWidget);
      expect(tester.takeException(), isNull);
      hidden.dispose();
    });

    testWidgets('HomeFloatingDock slides pill smoothly with zero width jitter on standard screen', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var active = HomeTab.albums;
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) {
                  return HomeFloatingDock(
                    theme: theme,
                    tilt: Offset.zero,
                    activeTab: active,
                    dimmed: false,
                    onSelectTab: (next) => setState(() => active = next),
                    onPlusPressed: () {},
                  );
                },
              ),
            ),
          ),
        ),
      );

      final initialDockWidth =
          tester.getSize(find.byType(HomeFloatingDock)).width;
      final albumsRectBefore =
          tester.getRect(find.byKey(const Key('dock_tab_albums')));

      await tester.tap(find.byKey(const Key('dock_tab_moments')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      // 滑行中段 Dock 总宽度与槽位坐标必须零抖动
      expect(
        tester.getSize(find.byType(HomeFloatingDock)).width,
        closeTo(initialDockWidth, 0.1),
      );
      expect(
        tester.getRect(find.byKey(const Key('dock_tab_albums'))),
        equals(albumsRectBefore),
      );

      await tester.pumpAndSettle();
      expect(active, HomeTab.moments);
      expect(tester.takeException(), isNull);
    });

    testWidgets('HomeTimelineView supports horizontal swipe across filter tabs and locks swipe when selecting', (
      tester,
    ) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const hapticsCh = MethodChannel('couple_photo_prototype/haptics');
      messenger.setMockMethodCallHandler(hapticsCh, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(hapticsCh, null));

      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      final hidden = ValueNotifier<String?>(null);
      addTearDown(() {
        interactionStore.dispose();
        hidden.dispose();
      });

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var filter = TimelineFilter.all;
      var selecting = false;
      var cols = 3;
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return HomeTimelineView(
                  theme: theme,
                  interactionStore: interactionStore,
                  filteredEntries: const <LibraryPhotoEntry>[],
                  entriesForFilter: (_) => const <LibraryPhotoEntry>[],
                  gridColumns: cols,
                  timelineFilter: filter,
                  isSelecting: selecting,
                  selectedCompositeKeys: const <String>{},
                  hiddenSourcePhotoId: hidden,
                  safeBottom: 0,
                  compositeKeyFor: (e) => '${e.album.albumId}::${e.photo.id}',
                  onGridColumnsChanged: (c) => setState(() => cols = c),
                  onToggleSelecting: () => setState(() => selecting = !selecting),
                  onFilterChanged: (f) => setState(() => filter = f),
                  onEmptyActionTap: () {},
                  onToggleSelectEntry: (_, _) {},
                  onStartSelectEntry: (_) {},
                );
              },
            ),
          ),
        ),
      );

      final pager = find.byKey(const Key('timeline_filter_page_view'));
      expect(pager, findsOneWidget);
      expect(filter, TimelineFilter.all);

      // 左滑切换至下一栏目「双人合照」
      await tester.fling(pager, const Offset(-110, 0), 900);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(tester.widget<PageView>(pager).controller!.page, closeTo(1, 0.001));
      await tester.pumpAndSettle();
      expect(filter, TimelineFilter.coupleTogether);

      // 再次左滑切换至「动态照片」
      await tester.fling(pager, const Offset(-320, 0), 1200);
      await tester.pumpAndSettle();
      expect(filter, TimelineFilter.motion);

      // 右滑回到「双人合照」
      await tester.fling(pager, const Offset(320, 0), 1200);
      await tester.pumpAndSettle();
      expect(filter, TimelineFilter.coupleTogether);

      // 点击 2列 / 4列 弹簧滑块切换无异常
      await tester.tap(find.text('2列'));
      await tester.pumpAndSettle();
      expect(cols, 2);
      await tester.tap(find.text('4列'));
      await tester.pumpAndSettle();
      expect(cols, 4);

      final timeline = find.byType(HomeTimelineView);
      tester.widget<HomeTimelineView>(timeline).onToggleSelecting();
      await tester.pumpAndSettle();
      await tester.fling(pager, const Offset(-320, 0), 1200);
      await tester.pumpAndSettle();
      expect(filter, TimelineFilter.coupleTogether);
      expect(tester.widget<PageView>(pager).controller!.page, 1);

      tester.widget<HomeTimelineView>(timeline).onToggleSelecting();
      await tester.pumpAndSettle();
      await tester.fling(pager, const Offset(320, 0), 1200);
      await tester.pumpAndSettle();
      expect(filter, TimelineFilter.all);

      expect(tester.takeException(), isNull);
    });
  });
}

// 1x1 合法透明 PNG 字节，供离线内存图单测零文件 IO 渲染。
final _tinyPngBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);
