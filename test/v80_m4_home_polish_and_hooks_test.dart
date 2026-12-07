import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/footprint_and_annual_page.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/motion_moments_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/time_capsules_page.dart';
import 'package:couple_photo_prototype/pages/wax_envelope_unseal_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/tilt_sensor_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/card_swap_stack.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/wax_envelope_export_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _ritualsChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _visionChannel = MethodChannel(
  'couple_photo_prototype/vision',
);
const MethodChannel _envelopeChannel = MethodChannel(
  'couple_photo_prototype/envelope',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const EventChannel _tiltChannel = EventChannel(
  'couple_photo_prototype/tilt',
);

final Uint8List _validPngBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0,
  0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99,
  0x3D, 0x1D, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
  0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

Future<void> _pumpFrames(WidgetTester tester, int totalMs) async {
  const int step = 40;
  final int count = (totalMs / step).ceil();
  for (int i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

Future<void> _runZeroError(
  WidgetTester tester,
  String label,
  Future<void> Function() body,
) async {
  final errors = <FlutterErrorDetails>[];
  final prev = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
  };
  try {
    await body();
  } finally {
    FlutterError.onError = prev;
  }
  expect(
    errors,
    isEmpty,
    reason:
        '$label 出现意外 FlutterError:\n${errors.map((e) => e.exceptionAsString()).join('\n')}',
  );
}

Widget _wrapViewport({
  required Widget child,
  Size size = const Size(390, 844),
  double textScale = 1.0,
  bool disableAnimations = false,
}) {
  return MaterialApp(
    theme: AppTheme.buildTheme(),
    home: MediaQuery(
      data: MediaQueryData(
        size: size,
        devicePixelRatio: 1.0,
        textScaler: TextScaler.linear(textScale),
        disableAnimations: disableAnimations,
      ),
      child: child,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempDir;
  late String photoA;
  late String photoB;
  late Map<String, String> storageFiles;
  String? pendingEnvelopeUri;
  final envelopeCalls = <MethodCall>[];
  MockStreamHandlerEventSink? tiltEventSink;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('v80_m4_home_polish_');
    photoA = '${tempDir.path}/m4_a.png';
    photoB = '${tempDir.path}/m4_b.png';
    await File(photoA).writeAsBytes(_validPngBytes, flush: true);
    await File(photoB).writeAsBytes(_validPngBytes, flush: true);
  });

  tearDownAll(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  setUp(() {
    storageFiles = <String, String>{};
    pendingEnvelopeUri = null;
    envelopeCalls.clear();
    tiltEventSink = null;
    TiltSensorService.instance.resetCalibration();

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
      final file = args['fileName'] as String? ?? 'default.json';
      switch (call.method) {
        case 'read':
          return storageFiles[file];
        case 'readDetailed':
          return <String, Object?>{'ok': true, 'data': storageFiles[file]};
        case 'write':
        case 'writeDetailed':
          storageFiles[file] = args['data'] as String? ?? '';
          return <String, Object?>{'ok': true};
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_ritualsChannel, (call) async {
      if (call.method == 'consumePendingDeepLink') return null;
      return <String, Object?>{'ok': true};
    });
    messenger.setMockMethodCallHandler(_visionChannel, (call) async {
      if (call.method == 'querySearchIndex') {
        return <String, Object?>{'ok': true, 'matches': <Object?>[]};
      }
      return <String, Object?>{'ok': true, 'indexedCount': 0, 'engine': 'fts5'};
    });
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      if (call.method == 'backfillPhotoGpsBatch') {
        return <String, Object?>{'results': <String, Object?>{}};
      }
      return <String, Object?>{'status': 'ok'};
    });
    messenger.setMockMethodCallHandler(_envelopeChannel, (call) async {
      envelopeCalls.add(call);
      switch (call.method) {
        case 'consumePendingEnvelopeUri':
          final out = pendingEnvelopeUri;
          pendingEnvelopeUri = null;
          return out == null ? null : <String, Object?>{'uri': out};
        case 'inspectEnvelope':
          return <String, Object?>{
            'status': 'ready',
            'sessionId': 'sess_m4_1',
            'packageType': 'single_album_delta',
            'encrypted': false,
            'albumTitle': '远方寄来的信',
            'photoCount': 2,
            'motionCount': 0,
            'whisperCount': 1,
            'hasBgm': false,
            'estimatedBytes': 102400,
          };
        case 'cancelEnvelopeSession':
          return <String, Object?>{'ok': true};
        default:
          return <String, Object?>{'status': 'ok'};
      }
    });
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(
        onListen: (_, sink) {
          tiltEventSink = sink;
        },
        onCancel: (_) {
          tiltEventSink = null;
        },
      ),
    );
  });

  tearDown(() {
    for (final channel in const <MethodChannel>[
      _storageChannel,
      _hapticsChannel,
      _ritualsChannel,
      _visionChannel,
      _envelopeChannel,
      _mediaChannel,
    ]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    messenger.setMockStreamHandler(_tiltChannel, null);
  });

  Future<({AlbumLibraryStore lib, MemoryInteractionStore mem, RitualsStore rit})>
  createStores() async {
    final lib = AlbumLibraryStore();
    final mem = MemoryInteractionStore();
    final rit = RitualsStore();
    await lib.load();
    await mem.load();
    await rit.load();
    lib.updateCoupleProfile(
      coupleLabel: '小满 & 阿泽',
      anniversaryDate: '2024.05.20',
      signature: '把风与笑声封进相纸',
    );
    lib.addAnniversary(
      title: '恋爱纪念日',
      date: '2024.05.20',
    );
    // 清空默认示例相册以构建精准测试集
    for (final a in List<AlbumModel>.of(lib.albums)) {
      await lib.softDeleteAlbum(a.albumId);
    }
    lib.createAlbum(
      title: '青岛看海',
      date: '2026.12.01',
      category: '旅行',
      isPinned: true,
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'p_qd_1',
          assetPath: photoA,
          timeLabel: '17:30',
          dateLabel: '2026.12.01',
          caption: '橘子海日落',
          aspectHint: 'landscape',
          location: '青岛',
          resolvedCity: '青岛',
          resolvedProvince: '山东省',
          mediaType: 'motion_photo',
          motionVideoPath: '${tempDir.path}/qd_1.motion.mp4',
        ),
        PhotoItem(
          id: 'p_qd_2',
          assetPath: photoB,
          timeLabel: '18:05',
          dateLabel: '2026.12.01',
          caption: '海堤散步',
          aspectHint: 'portrait',
          location: '青岛',
          resolvedCity: '青岛',
          resolvedProvince: '山东省',
        ),
      ],
    );
    lib.createAlbum(
      title: '川西追日落',
      date: '2026.10.12',
      category: '旅行',
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'p_cx_1',
          assetPath: photoB,
          timeLabel: '18:40',
          dateLabel: '2026.10.12',
          caption: '雪山公路',
          aspectHint: 'landscape',
          location: '成都',
          resolvedCity: '成都',
          resolvedProvince: '四川省',
        ),
      ],
    );
    lib.createAlbum(
      title: '周末咖啡馆',
      date: '2026.11.03',
      category: '日常',
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'p_cf_1',
          assetPath: photoA,
          timeLabel: '15:20',
          dateLabel: '2026.11.03',
          caption: '拉花拿铁',
          aspectHint: 'portrait',
          location: '上海',
          resolvedCity: '上海',
          resolvedProvince: '上海市',
        ),
      ],
    );
    lib.createAlbum(
      title: '在一起两周年',
      date: '2026.05.20',
      category: '纪念日',
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'p_an_1',
          assetPath: photoA,
          timeLabel: '20:00',
          dateLabel: '2026.05.20',
          caption: '烛光花束',
          aspectHint: 'portrait',
          location: '杭州',
          resolvedCity: '杭州',
          resolvedProvince: '浙江省',
        ),
      ],
    );
    lib.createAlbum(
      title: '随手拍零散卷',
      date: '2026.11.20',
      category: '',
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'p_un_1',
          assetPath: photoB,
          timeLabel: '09:00',
          dateLabel: '2026.11.20',
          caption: '晨光',
          aspectHint: 'portrait',
        ),
      ],
    );
    lib.clearRecentlyAddedMarkers();
    return (lib: lib, mem: mem, rit: rit);
  }

  testWidgets(
    '1. 首页方式 C 叠牌抽屉 + 全子分类融合版（3D切牌/2列网格/虚线新建/纪念日独有倒数/空分类极净卡）+ 去动态大横条补搜索聚落首位',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _runZeroError(tester, 'HomeOptionCAndSubcategoryMerged', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        await tester.pumpWidget(
          _wrapViewport(
            child: HomeShellPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 400);

        // 1) 彻底移除首页顶部「动态瞬间」大横条
        expect(find.byKey(const Key('home_motion_moments_entry')), findsNothing);

        // 2) 搜索页空态智能视觉聚落首位补充「动态瞬间」小封面卡，点击直达 MotionMomentsPage
        await tester.tap(find.byIcon(Icons.search_rounded));
        await _pumpFrames(tester, 360);
        expect(
          find.byKey(const Key('search_vision_cluster_motion')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('search_vision_cluster_motion')));
        await _pumpFrames(tester, 400);
        expect(find.byType(MotionMomentsPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(MotionMomentsPage))).pop();
        await _pumpFrames(tester, 320);

        // 3) 「全部」Tab 下方抽屉方式 C：按非空分类折叠为 3D 白边叠牌合集卡，未归类收进末尾「未分类」
        final allScroll = find
            .descendant(
              of: find.byKey(const PageStorageKey<String>('cat_scroll_全部')),
              matching: find.byType(Scrollable),
            )
            .first;
        final travelFolder = find.byKey(
          const ValueKey<String>('desk_folder_stack_card_旅行'),
        );
        await tester.scrollUntilVisible(travelFolder, 140, scrollable: allScroll);
        await _pumpFrames(tester, 180);
        expect(travelFolder, findsOneWidget);
        expect(find.text('青岛看海 · 川西追日落'), findsOneWidget);
        expect(find.text('2 册 · 3 帧'), findsOneWidget);

        final uncatFolder = find.byKey(
          const ValueKey<String>('desk_folder_stack_card_未分类'),
        );
        await tester.scrollUntilVisible(uncatFolder, 160, scrollable: allScroll);
        await _pumpFrames(tester, 180);
        expect(uncatFolder, findsOneWidget);

        // 滚回并点「旅行」合集卡直接切换至「旅行」子分类融合版
        await tester.scrollUntilVisible(travelFolder, -160, scrollable: allScroll);
        await _pumpFrames(tester, 160);
        await tester.tap(travelFolder);
        await _pumpFrames(tester, 520);

        // 4) 「旅行」融合版：纯白总览卡 + 3D 切牌 + 2 列分册网格 + 虚线新建卡；隐藏全局纪念日卡与旧抽屉
        expect(
          find.byKey(const Key('desk_subcategory_overview_card')),
          findsOneWidget,
        );
        expect(find.text('旅行总览'), findsOneWidget);
        expect(find.text('旅行光影集'), findsOneWidget);
        expect(find.text('2 本分册 · 3 帧'), findsOneWidget);
        expect(find.text('1 / 3 帧'), findsOneWidget);
        expect(find.text('旅行分册'), findsOneWidget);
        expect(find.text('共 2 册'), findsOneWidget);
        expect(
          find.byKey(const Key('desk_subcategory_create_album_card')),
          findsOneWidget,
        );
        expect(find.text('新建「旅行」相册'), findsOneWidget);
        // 旅行分类绝不出现纪念日倒数与全局纪念日卡
        expect(
          find.byKey(const Key('desk_anniversary_category_countdown')),
          findsNothing,
        );
        expect(find.byKey(const Key('desk_calendar_memo_card')), findsNothing);

        // 拨动左侧 3D 切牌，帧数递增至 2 / 3 帧
        await tester.tap(find.byType(CardSwapStack).first);
        await _pumpFrames(tester, 450);
        expect(find.text('2 / 3 帧'), findsOneWidget);

        // 点「浏览全部旅行照」直达 PhotoViewerPage
        await tester.tap(
          find.byKey(const Key('desk_subcategory_browse_all_btn')),
        );
        await _pumpFrames(tester, 420);
        expect(find.byType(PhotoViewerPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(PhotoViewerPage))).pop();
        await _pumpFrames(tester, 320);

        // 5) 切到「纪念日」子分类：唯有纪念日分类右侧优雅展示最近纪念日倒数
        await tester.tap(find.text('纪念日').first);
        await _pumpFrames(tester, 520);
        expect(find.text('纪念日光影集'), findsOneWidget);
        expect(
          find.byKey(const Key('desk_anniversary_category_countdown')),
          findsOneWidget,
        );

        // 6) 切到空分类「美食」：仅居中展示极净空态创建卡，无多余空白叠牌与纪念日卡
        await tester.tap(find.text('美食').first);
        await _pumpFrames(tester, 520);
        expect(
          find.byKey(const Key('desk_subcategory_empty_card')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('desk_empty_print_stack')), findsNothing);
        expect(find.byKey(const Key('desk_calendar_memo_card')), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    },
  );

  testWidgets(
    '2. 实体相纸微光（Silky Photo Glint）三层防乱闪：新建清零 + 拨牌防抖 + 陀螺仪冷却与切Tab自动停听',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _runZeroError(tester, 'SilkyPhotoGlintThreeTiers', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        await tester.pumpWidget(
          _wrapViewport(
            child: HomeShellPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        // 静止态 0 扫光浮层
        expect(find.byKey(const Key('silky_photo_glint_overlay')), findsNothing);

        // ① 仪式一次性：新建置顶相册 -> 触发 900ms 慢掠 1 遍 -> 播完自动调用 clearRecentlyAddedMarkers() 清零
        final created = stores.lib.createAlbum(
          title: '新装裱胶卷',
          category: '旅行',
          isPinned: true,
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'p_glint_1',
              assetPath: photoA,
              timeLabel: '10:00',
              dateLabel: '2026.12.05',
              caption: '初见微光',
              aspectHint: 'landscape',
            ),
          ],
        );
        expect(stores.lib.recentlyAddedAlbumId, created.albumId);
        await _pumpFrames(tester, 240);
        expect(
          find.byKey(const Key('silky_photo_glint_overlay')),
          findsOneWidget,
        );
        // 播完 900ms 后自动清零，绝不残留
        await _pumpFrames(tester, 920);
        expect(stores.lib.recentlyAddedAlbumId, isNull);
        expect(find.byKey(const Key('silky_photo_glint_overlay')), findsNothing);

        // ② 拨牌落稳 250ms 防抖轻掠 1 遍
        await tester.tap(find.byKey(const Key('desk_album_deck')));
        await _pumpFrames(tester, 120);
        expect(find.byKey(const Key('silky_photo_glint_overlay')), findsNothing);
        await _pumpFrames(tester, 260);
        expect(
          find.byKey(const Key('silky_photo_glint_overlay')),
          findsOneWidget,
        );
        await _pumpFrames(tester, 800);
        expect(find.byKey(const Key('silky_photo_glint_overlay')), findsNothing);

        // ③ 陀螺仪手腕轻晃微光：在首页相册 Tab 静止可见时已自动 attach 监听，|ΔtiltX| >= 0.28 触发物理微光，带 2.5s 冷却锁，切 Tab 自动停听
        expect(tiltEventSink, isNotNull);
        TiltSensorService.instance.tilt.value = const Offset(0.45, 0.0);
        await _pumpFrames(tester, 160);
        expect(
          find.byKey(const Key('silky_photo_glint_overlay')),
          findsOneWidget,
        );
        await _pumpFrames(tester, 800);
        expect(find.byKey(const Key('silky_photo_glint_overlay')), findsNothing);

        // 2.5s 冷却期内再次晃动绝不乱闪
        TiltSensorService.instance.tilt.value = const Offset(-0.45, 0.0);
        await _pumpFrames(tester, 160);
        expect(find.byKey(const Key('silky_photo_glint_overlay')), findsNothing);

        // 切到「照片」Tab 后，陀螺仪监听自动注销
        await tester.tap(find.text('照片'));
        await _pumpFrames(tester, 400);
        expect(tiltEventSink, isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    },
  );

  testWidgets(
    '3. M4 全宿主挂点：拾光 4 格全点亮、月历胶囊微标、首页到期胶囊 400ms 自动弹出与稍后不重复、(+) 与设置/相册火漆入口及外部 URI 唤起',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _runZeroError(tester, 'M4AllHostHooks', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        final now = DateTime.now();
        final todayDotKey =
            '${now.year.toString().padLeft(4, '0')}.${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';

        // 预置 1 封今日到期的待启封胶囊信
        await stores.rit.addTimeCapsule(
          title: '给今天的一封信',
          body: '愿我们永远保持好奇与温柔。',
          unlockAt: DateTime(now.year, now.month, now.day),
          sealStyle: WaxSealStyle.crimsonSea,
          senderLabel: '阿泽',
          createdAt: now.subtract(const Duration(days: 10)),
        );

        await tester.pumpWidget(
          _wrapViewport(
            child: HomeShellPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        // 延迟 400ms 自动弹出到期立体火漆信封
        await _pumpFrames(tester, 720);
        expect(find.textContaining('给今天的一封信'), findsWidgets);

        // 点击「稍后在拾光启封」不挡路，且本会话不重复自动弹出
        final laterBtn = find.textContaining('稍后');
        expect(laterBtn, findsOneWidget);
        await tester.tap(laterBtn);
        await _pumpFrames(tester, 400);
        expect(find.textContaining('稍后'), findsNothing);

        // 1) 切到「拾光」Tab：验证第 2 格「足迹与年度画报」（已点亮 4 城）与第 3 格「时光胶囊信」（到期计数）及月历信封微标
        await tester.tap(find.text('拾光'));
        await _pumpFrames(tester, 420);

        expect(
          find.byKey(ValueKey<String>('moments_day_capsule_badge_$todayDotKey')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('moments_day_capsule_strip')), findsOneWidget);
        expect(find.textContaining('已点亮 4 城'), findsOneWidget);
        expect(find.textContaining('1 封到期可启封'), findsOneWidget);

        // 点进「足迹与年度画报」
        final footprintTile = find.byKey(const Key('moments_card_footprint'));
        await tester.ensureVisible(footprintTile);
        await _pumpFrames(tester, 140);
        await tester.tap(footprintTile);
        await _pumpFrames(tester, 450);
        expect(find.byType(FootprintAndAnnualPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(FootprintAndAnnualPage))).pop();
        await _pumpFrames(tester, 550);

        // 点进「时光胶囊信」主珍藏馆
        final capsuleTile = find.byKey(const Key('moments_card_capsule'));
        await tester.ensureVisible(capsuleTile);
        await _pumpFrames(tester, 140);
        await tester.tap(capsuleTile);
        await _pumpFrames(tester, 450);
        expect(find.byType(TimeCapsulesPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(TimeCapsulesPage))).pop();
        await _pumpFrames(tester, 550);

        // 2) 底部 (+) 抽屉包含「拆封火漆信封」
        await tester.tap(find.bySemanticsLabel('新建或导入'));
        await _pumpFrames(tester, 360);
        final plusUnseal = find.byKey(const Key('plus_action_unseal_envelope'));
        await tester.ensureVisible(plusUnseal);
        await _pumpFrames(tester, 120);
        expect(plusUnseal, findsOneWidget);
        await tester.tap(plusUnseal);
        await _pumpFrames(tester, 420);
        expect(find.byType(WaxEnvelopeUnsealPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(WaxEnvelopeUnsealPage))).pop();
        await _pumpFrames(tester, 550);

        // 3) 切回「相册」Tab -> 进相册 -> 更多菜单含「封缄寄给 TA（火漆信封）」
        await tester.tap(find.text('相册'));
        await _pumpFrames(tester, 420);
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('desk_main_frame_stage')),
            matching: find.text('青岛看海'),
          ),
        );
        await _pumpFrames(tester, 450);
        expect(find.byType(AlbumPage), findsOneWidget);
        await tester.tap(find.byIcon(Icons.more_horiz_rounded));
        await _pumpFrames(tester, 360);
        expect(
          find.byKey(const Key('album_more_wax_envelope_tile')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('album_more_wax_envelope_tile')));
        await _pumpFrames(tester, 400);
        expect(find.byType(WaxEnvelopeExportSheet), findsOneWidget);
        Navigator.of(tester.element(find.byType(WaxEnvelopeExportSheet))).pop();
        await _pumpFrames(tester, 450);
        Navigator.of(tester.element(find.byType(AlbumPage))).pop();
        await _pumpFrames(tester, 550);

        // 4) 设置页：旧备份按钮仍在默认视口内可直接命中，同时下方包含「拆封火漆信封」
        final ctx = tester.element(find.byType(HomeShellPage));
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );
        showGallerySettingsSheet(
          ctx,
          libraryStore: stores.lib,
          interactionStore: stores.mem,
          ritualsStore: stores.rit,
          theme: theme,
        );
        await _pumpFrames(tester, 360);
        expect(
          find.byKey(const Key('settings_export_backup_btn')).hitTestable(),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_restore_backup_btn')).hitTestable(),
          findsOneWidget,
        );
        final settingsUnseal = find.byKey(
          const Key('settings_unseal_envelope_btn'),
        );
        await tester.ensureVisible(settingsUnseal);
        await _pumpFrames(tester, 120);
        expect(settingsUnseal, findsOneWidget);
        Navigator.of(tester.element(settingsUnseal)).pop();
        await _pumpFrames(tester, 300);

        // 5) 外部点击 .withyou-album 文件冷启 URI 消费自动拉起 WaxEnvelopeUnsealPage
        pendingEnvelopeUri = 'content://com.example/downloads/trip.withyou-album';
        await tester.pumpWidget(
          _wrapViewport(
            child: HomeShellPage(
              key: const Key('home_envelope_uri_relaunch'),
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 500);
        expect(find.byType(WaxEnvelopeUnsealPage), findsOneWidget);
        expect(
          envelopeCalls.any((c) => c.method == 'consumePendingEnvelopeUri'),
          isTrue,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    },
  );

  testWidgets('4. 320x568 @1.5x 极端窄屏大字零溢出压测：方式 C 抽屉 + 子分类融合版 + 拾光月历胶囊条', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'Narrow320Scale15M4Home', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);
      final now = DateTime.now();
      await stores.rit.addTimeCapsule(
        title: '跨越四季与山海的纪念信',
        body: '愿岁岁年年都如初见般炽热。',
        unlockAt: DateTime(now.year, now.month, now.day + 5),
        createdAt: now,
      );

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320, 568),
          textScale: 1.5,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
            ritualsStore: stores.rit,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 滚动方式 C 抽屉零溢出
      final allScroll = find
          .descendant(
            of: find.byKey(const PageStorageKey<String>('cat_scroll_全部')),
            matching: find.byType(Scrollable),
          )
          .first;
      final travelFolder = find.byKey(
        const ValueKey<String>('desk_folder_stack_card_旅行'),
      );
      await tester.scrollUntilVisible(travelFolder, 140, scrollable: allScroll);
      await _pumpFrames(tester, 200);
      expect(travelFolder, findsOneWidget);

      // 点击切入「旅行」子分类融合版（总览卡 + 2 列网格 + 虚线新建卡）零溢出
      await tester.tap(travelFolder);
      await _pumpFrames(tester, 520);
      expect(
        find.byKey(const Key('desk_subcategory_overview_card')),
        findsOneWidget,
      );
      final travelScroll = find
          .descendant(
            of: find.byKey(const PageStorageKey<String>('cat_scroll_旅行')),
            matching: find.byType(Scrollable),
          )
          .first;
      final createSubcatCard = find.byKey(
        const Key('desk_subcategory_create_album_card'),
      );
      await tester.scrollUntilVisible(
        createSubcatCard,
        140,
        scrollable: travelScroll,
      );
      await _pumpFrames(tester, 180);
      expect(createSubcatCard, findsOneWidget);

      // 独立渲染 HomeMomentsTab 在 320x568 @1.5x 下含 4 激活格与到期胶囊单行轻纸签零溢出
      await stores.rit.addTimeCapsule(
        title: '今日到期窄屏压测信',
        body: '拆封这一刻也能优雅零溢出。',
        unlockAt: DateTime(now.year, now.month, now.day),
        createdAt: now.subtract(const Duration(days: 3)),
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      );
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320, 568),
          textScale: 1.5,
          child: Scaffold(
            backgroundColor: theme.canvasBase,
            body: HomeMomentsTab(
              theme: theme,
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
              safeBottom: 0,
              onOpenPhotoEntries: (_, _) {},
              onPlayDayEntries: (_, _) {},
              onOpenTheaterHub: (_) {},
              onOpenWidgetStudio: () {},
              onOpenAnniversaries: () {},
              onOpenBucketList: () {},
              onOpenFootprintAndAnnual: () {},
              onOpenTimeCapsules: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('moments_day_capsule_strip')), findsOneWidget);
      expect(find.byKey(const Key('moments_card_footprint')), findsOneWidget);
      expect(find.byKey(const Key('moments_card_capsule')), findsOneWidget);
    });
  });

  testWidgets(
    '5. #95 切回相册 Tab 与应用 resumed 均在 300ms 延迟自动弹出新到期胶囊，且同会话绝不重复打扰',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _runZeroError(tester, 'DueCapsuleTabReturnAndResumed', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        await tester.pumpWidget(
          _wrapViewport(
            child: HomeShellPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 500);
        // 初始无到期胶囊，不弹窗
        expect(find.textContaining('稍后'), findsNothing);

        // 1) 切换到「拾光」Tab，期间写入 1 封刚刚到期的胶囊
        await tester.tap(find.text('拾光'));
        await _pumpFrames(tester, 360);
        final now = DateTime.now();
        await stores.rit.addTimeCapsule(
          title: '切回首页惊喜信',
          body: '回到相册桌面就收到啦。',
          unlockAt: now.subtract(const Duration(seconds: 5)),
          sealStyle: WaxSealStyle.amberHearts,
          createdAt: now.subtract(const Duration(minutes: 10)),
        );

        // 切回「相册」Tab -> 柔和延迟 300ms 自动弹出立体火漆信封（160ms 时弹层尚未出现）
        await tester.tap(find.text('相册'));
        await _pumpFrames(tester, 160);
        expect(find.textContaining('稍后'), findsNothing);
        await _pumpFrames(tester, 360);
        expect(find.textContaining('稍后'), findsOneWidget);
        expect(find.textContaining('切回首页惊喜信'), findsWidgets);

        // 点击「稍后」关闭 -> 再次切 Tab 回来绝不重复弹出同一封
        await tester.tap(find.textContaining('稍后'));
        await _pumpFrames(tester, 360);
        expect(find.textContaining('切回首页惊喜信'), findsNothing);

        await tester.tap(find.text('拾光'));
        await _pumpFrames(tester, 320);
        await tester.tap(find.text('相册'));
        await _pumpFrames(tester, 500);
        expect(find.textContaining('切回首页惊喜信'), findsNothing);

        // 2) 后台期间又有第 2 封新胶囊到期 -> resumed 回前台 300ms 后自动弹出新胶囊
        await stores.rit.addTimeCapsule(
          title: '回前台惊喜信',
          body: '从后台回来也能第一时间拆封。',
          unlockAt: now.subtract(const Duration(seconds: 2)),
          sealStyle: WaxSealStyle.pineStar,
          createdAt: now.subtract(const Duration(minutes: 5)),
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFrames(tester, 80);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFrames(tester, 520);
        expect(find.textContaining('回前台惊喜信'), findsWidgets);

        await tester.tap(find.textContaining('稍后'));
        await _pumpFrames(tester, 360);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    },
  );

  testWidgets(
    '6. #127 方案 2（拆完自动消失）：仅到期未启封显示单行轻纸签、多封收敛弹窗见全部、未到期或全部启封后立即消失（含 320x568 @1.5x 零溢出）',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _runZeroError(tester, 'MomentsDayCapsuleAutoHideAfterOpen', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day, 10);
        final todayDotKey =
            '${now.year.toString().padLeft(4, '0')}.${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';
        final openedLog = <TimeCapsuleEntry>[];

        // 预置 1 封「未到期」时光信（今天写下，未来 20 天后启封）
        final futureCap = await stores.rit.addTimeCapsule(
          title: '留给下个月的未到期信',
          body: '未到期前静静躺在信匣，不占月历底部空间。',
          unlockAt: today.add(const Duration(days: 20)),
          sealStyle: WaxSealStyle.crimsonSea,
          senderLabel: '阿泽',
          createdAt: today,
        );

        Widget buildMoments({
          required Size size,
          required double textScale,
        }) {
          final theme = AdaptivePhotoTheme.fromGalleryTheme(
            themeId: GalleryThemeId.warmPaper,
          );
          return _wrapViewport(
            size: size,
            textScale: textScale,
            child: Scaffold(
              backgroundColor: theme.canvasBase,
              body: HomeMomentsTab(
                theme: theme,
                libraryStore: stores.lib,
                interactionStore: stores.mem,
                ritualsStore: stores.rit,
                safeBottom: 0,
                onOpenPhotoEntries: (_, _) {},
                onPlayDayEntries: (_, _) {},
                onOpenTheaterHub: (_) {},
                onOpenWidgetStudio: () {},
                onOpenAnniversaries: () {},
                onOpenBucketList: () {},
                onOpenFootprintAndAnnual: () {},
                onOpenTimeCapsules: () {},
                onTapDayCapsule: openedLog.add,
                onScrollDelta: (_, _) {},
              ),
            ),
          );
        }

        // 1) 仅存在未到期胶囊时：日历日期格微标低调保留，月历底部轻纸签不显示
        await tester.pumpWidget(
          buildMoments(size: const Size(390, 844), textScale: 1.0),
        );
        await _pumpFrames(tester, 360);

        expect(
          find.byKey(ValueKey<String>('moments_day_capsule_badge_$todayDotKey')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('moments_day_capsule_strip')), findsNothing);

        // 2) 新增 1 封「已到期未启封」时光信：底部立刻出现单行轻纸签且点击直开
        final due1 = await stores.rit.addTimeCapsule(
          title: '清晨海风一封信',
          body: '今天到期的第一封轻声细语。',
          unlockAt: DateTime(now.year, now.month, now.day),
          sealStyle: WaxSealStyle.crimsonSea,
          senderLabel: '阿泽',
          createdAt: today.subtract(const Duration(days: 5)),
        );
        await _pumpFrames(tester, 300);

        final singleStrip = find.byKey(const Key('moments_day_capsule_strip'));
        expect(singleStrip, findsOneWidget);
        expect(
          find.byKey(ValueKey<String>('moments_day_capsule_item_${due1.id}')),
          findsOneWidget,
        );
        expect(find.textContaining('时光信已到期 · 《清晨海风一封信》'), findsOneWidget);
        expect(
          find.byKey(const Key('moments_day_capsule_summary_tile')),
          findsNothing,
        );
        expect(tester.getSize(singleStrip).height, lessThanOrEqualTo(52));

        await tester.tap(singleStrip);
        await _pumpFrames(tester, 180);
        expect(openedLog.map((e) => e.id), <String>[due1.id]);

        // 3) 同日增至 3 封「已到期未启封」时光信：月历内仍严格收敛为 1 条紧凑汇总纸签，绝不纵向铺 3 条长卡
        final due2 = await stores.rit.addTimeCapsule(
          title: '午后咖啡店的约定',
          body: '第二封今日到期的信。',
          unlockAt: DateTime(now.year, now.month, now.day),
          sealStyle: WaxSealStyle.amberHearts,
          senderLabel: '林夕',
          createdAt: today.subtract(const Duration(days: 4)),
        );
        final due3 = await stores.rit.addTimeCapsule(
          title: '晚霞与晚安手记',
          body: '第三封今日到期的信。',
          unlockAt: DateTime(now.year, now.month, now.day),
          sealStyle: WaxSealStyle.pineStar,
          senderLabel: '阿泽',
          createdAt: today.subtract(const Duration(days: 3)),
        );
        await _pumpFrames(tester, 300);

        final summaryTile = find.byKey(
          const Key('moments_day_capsule_summary_tile'),
        );
        expect(summaryTile, findsOneWidget);
        expect(find.textContaining('这一天有 3 封时光信待启封'), findsOneWidget);
        expect(tester.getSize(summaryTile).height, lessThanOrEqualTo(52));
        expect(
          find.byKey(ValueKey<String>('moments_day_capsule_item_${due1.id}')),
          findsNothing,
        );
        expect(
          find.byKey(ValueKey<String>('moments_day_capsule_item_${due2.id}')),
          findsNothing,
        );
        expect(
          find.byKey(ValueKey<String>('moments_day_capsule_item_${due3.id}')),
          findsNothing,
        );

        // 点击汇总纸签 -> 弹出纯色底部浮层，仅展示全部 3 封待启封信（不混入未到期信）
        await tester.tap(summaryTile);
        await _pumpFrames(tester, 360);
        expect(
          find.byKey(const Key('moments_day_capsules_sheet')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            ValueKey<String>('moments_day_capsule_sheet_item_${due1.id}'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            ValueKey<String>('moments_day_capsule_sheet_item_${due2.id}'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            ValueKey<String>('moments_day_capsule_sheet_item_${due3.id}'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            ValueKey<String>('moments_day_capsule_sheet_item_${futureCap.id}'),
          ),
          findsNothing,
        );

        await tester.tap(
          find.byKey(
            ValueKey<String>('moments_day_capsule_sheet_item_${due2.id}'),
          ),
        );
        await _pumpFrames(tester, 360);
        expect(
          find.byKey(const Key('moments_day_capsules_sheet')),
          findsNothing,
        );
        expect(openedLog.map((e) => e.id), <String>[due1.id, due2.id]);

        // 4) 极端窄屏大字（320x568 @1.5x）：汇总纸签与展开浮层均零溢出且可点击
        tester.view.physicalSize = const Size(320, 568);
        await tester.pumpWidget(
          buildMoments(size: const Size(320, 568), textScale: 1.5),
        );
        await _pumpFrames(tester, 360);
        expect(summaryTile, findsOneWidget);

        await tester.ensureVisible(summaryTile);
        await _pumpFrames(tester, 120);
        await tester.tap(summaryTile);
        await _pumpFrames(tester, 360);
        expect(
          find.byKey(const Key('moments_day_capsules_sheet')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            ValueKey<String>('moments_day_capsule_sheet_item_${due3.id}'),
          ),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(
            ValueKey<String>('moments_day_capsule_sheet_item_${due3.id}'),
          ),
        );
        await _pumpFrames(tester, 360);
        expect(openedLog.map((e) => e.id), <String>[due1.id, due2.id, due3.id]);

        // 5) 拆完自动消失：先启封 2 封（含正常启封 opened 与提前启封 openedEarly）-> 自动收敛回单封轻纸签；
        //    再启封最后 1 封 -> 全部到期胶囊启封完毕后底部轻纸签立即自动消失，日历微标仍低调保留！
        await stores.rit.openTimeCapsule(due1.id, now: today);
        await stores.rit.openTimeCapsule(due2.id, early: true, now: today);
        await _pumpFrames(tester, 300);
        expect(
          find.byKey(const Key('moments_day_capsule_summary_tile')),
          findsNothing,
        );
        expect(
          find.byKey(ValueKey<String>('moments_day_capsule_item_${due3.id}')),
          findsOneWidget,
        );

        await stores.rit.openTimeCapsule(due3.id, now: today);
        await _pumpFrames(tester, 300);
        expect(find.byKey(const Key('moments_day_capsule_strip')), findsNothing);
        expect(
          find.byKey(const Key('moments_day_capsule_summary_tile')),
          findsNothing,
        );
        expect(
          find.byKey(ValueKey<String>('moments_day_capsule_badge_$todayDotKey')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    },
  );
}
