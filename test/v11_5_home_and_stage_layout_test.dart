import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/home/desk_floating_nav_rail.dart';
import 'package:couple_photo_prototype/pages/home/home_header_bar.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/pages/home/layouts/desk_home_view.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/app_window_spec.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/app_responsive_stage.dart';
import 'package:couple_photo_prototype/widgets/card_swap_stack.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _localGalleryChannel = MethodChannel(
  'couple_photo_prototype/local_gallery',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _ritualsChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const EventChannel _tiltChannel = EventChannel(
  'couple_photo_prototype/tilt_sensor',
);
const EventChannel _tiltLegacyChannel = EventChannel(
  'couple_photo_prototype/tilt',
);
const EventChannel _syncEventChannel = EventChannel(
  'couple_photo_prototype/couple_sync_events',
);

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

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#233042',
      secondaryHex: '#2D2537',
      highlightHex: '#C5D5E8',
      isLight: false,
    );

String _writePng(Directory dir, String name) {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  file.writeAsBytesSync(_kTinyPng, flush: true);
  return file.path;
}

PhotoItem _photo(
  String id,
  String path, {
  String dateLabel = '2026.12.01',
  String location = '大理',
  int? takenAtMs,
}) {
  return PhotoItem(
    id: id,
    assetPath: path,
    aspectHint: 'portrait',
    caption: '夕阳与晚风 $id',
    location: location,
    dateLabel: dateLabel,
    timeLabel: '18:20',
    takenAtMs: takenAtMs ?? DateTime(2026, 12, 1, 18, 20).millisecondsSinceEpoch,
  );
}

AlbumModel _album({
  required String id,
  required String title,
  required String category,
  required List<PhotoItem> photos,
  String date = '2026.12',
}) {
  return AlbumModel(
    albumId: id,
    title: title,
    date: date,
    subtitle: '记录这段旅行',
    coupleLabel: '林晚 & 阿屿',
    coverPhotoId: photos.isEmpty ? '' : photos.first.id,
    closingLine: '岁岁同框',
    photos: photos,
    category: category,
  );
}

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  const int step = 45;
  final int count = (totalMs / step).ceil();
  for (int i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

void _setViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner, MockSyncRelayHub hub})>
_createPairedStores() async {
  var clock = 1765000000000;
  int nextNow() => clock += 1000;
  final hub = MockSyncRelayHub(nowMsProvider: nextNow);
  final me = CoupleSpaceStore(
    initialMemberId: 'mem_v115_me',
    initialDeviceId: 'dev_v115_me',
    initialDisplayName: '林晚',
    initialDeviceName: '我的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_v115_ta',
    initialDeviceId: 'dev_v115_ta',
    initialDisplayName: '阿屿',
    initialDeviceName: 'Ta 的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );
  final invite = await me.createWaxPairingInvite(spaceName: '星海同框');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '阿屿');
  me.completePairingWithReceipt(partner.buildPartnerPairingReceipt()!);
  await me.connectTransport(hub.attachDevice(deviceId: me.myDeviceId));
  await partner.connectTransport(hub.attachDevice(deviceId: partner.myDeviceId));
  return (me: me, partner: partner, hub: hub);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Map<String, String> storageFiles;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('v115_home_stage_');
    storageFiles = <String, String>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments is Map
          ? Map<Object?, Object?>.from(call.arguments as Map)
          : const <Object?, Object?>{};
      final fileName = (args['fileName'] as String?) ?? 'memories_state.json';
      switch (call.method) {
        case 'read':
          return storageFiles[fileName];
        case 'readDetailed':
          final content = storageFiles[fileName];
          return <String, Object?>{
            'ok': true,
            'exists': content != null,
            'content': ?content,
            'recoveredFromBackup': false,
          };
        case 'write':
          storageFiles[fileName] = (args['content'] as String?) ?? '';
          return true;
        case 'writeDetailed':
          storageFiles[fileName] = (args['content'] as String?) ?? '';
          return <String, Object?>{'ok': true};
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(_mediaChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_localGalleryChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_ritualsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_systemUxChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockMethodCallHandler(
      _syncChannel,
      (_) async => throw MissingPluginException('pure-memory test sync'),
    );
    for (final ev in <EventChannel>[
      _tiltChannel,
      _tiltLegacyChannel,
      _syncEventChannel,
    ]) {
      messenger.setMockStreamHandler(
        ev,
        MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
      );
    }
  });

  tearDown(() async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final ch in <MethodChannel>[
      _storageChannel,
      _mediaChannel,
      _localGalleryChannel,
      _hapticsChannel,
      _soundChannel,
      _ritualsChannel,
      _systemUxChannel,
      _wakelockChannel,
      _syncChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
    for (final ev in <EventChannel>[
      _tiltChannel,
      _tiltLegacyChannel,
      _syncEventChannel,
    ]) {
      messenger.setMockStreamHandler(ev, null);
    }
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Group 1 · AppResponsiveStage 全站通用版心与动态列数原语', () {
    test('resolveAdaptiveGridColumns 动态列数防黑洞全边界校验', () {
      expect(resolveAdaptiveGridColumns(maxColumns: 3, itemCount: 1), 1);
      expect(resolveAdaptiveGridColumns(maxColumns: 3, itemCount: 2), 2);
      expect(resolveAdaptiveGridColumns(maxColumns: 3, itemCount: 5), 3);
      expect(
        resolveAdaptiveGridColumns(maxColumns: 3, itemCount: 1, minColumns: 2),
        2,
      );
      expect(resolveAdaptiveGridColumns(maxColumns: 3, itemCount: 0), 1);
      expect(resolveAdaptiveGridColumns(maxColumns: 0, itemCount: 4), 1);
    });

    testWidgets('AppResponsiveStage、Sliver 与 SliverWrapper 共享像素级一致左右边界', (
      tester,
    ) async {
      for (final size in const <Size>[Size(800, 1280), Size(1440, 900)]) {
        _setViewport(tester, size);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final spec = AppWindowSpec.fromSize(size);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  AppResponsiveStage(
                    spec: spec,
                    child: Container(
                      key: const Key('stage_header_box'),
                      height: 40,
                      color: Colors.amber,
                    ),
                  ),
                  Expanded(
                    child: CustomScrollView(
                      slivers: <Widget>[
                        buildResponsiveStageSliver(
                          spec: spec,
                          child: Container(
                            key: const Key('stage_sliver_box'),
                            height: 40,
                            color: Colors.blue,
                          ),
                        ),
                        buildResponsiveStageSliverWrapper(
                          spec: spec,
                          sliver: SliverToBoxAdapter(
                            child: Container(
                              key: const Key('stage_wrapper_box'),
                              height: 40,
                              color: Colors.green,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        final rHeader = tester.getRect(find.byKey(const Key('stage_header_box')));
        final rSliver = tester.getRect(find.byKey(const Key('stage_sliver_box')));
        final rWrapper = tester.getRect(find.byKey(const Key('stage_wrapper_box')));

        expect(rHeader.left, closeTo(rSliver.left, 0.01));
        expect(rHeader.right, closeTo(rSliver.right, 0.01));
        expect(rHeader.left, closeTo(rWrapper.left, 0.01));
        expect(rHeader.right, closeTo(rWrapper.right, 0.01));
        expect(
          rHeader.width,
          closeTo(spec.contentMaxWidth - spec.horizontalPadding * 2, 0.5),
        );
      }
    });

    testWidgets('clampResponsiveTextScale 在 2.0x 大字号下安全限缩至 1.25x', (
      tester,
    ) async {
      double? measuredScale;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              textScaler: TextScaler.linear(2.0),
            ),
            child: Builder(
              builder: (context) => clampResponsiveTextScale(
                context: context,
                maxScale: 1.25,
                child: Builder(
                  builder: (innerCtx) {
                    measuredScale = MediaQuery.textScalerOf(innerCtx).scale(1.0);
                    return const Text('安全限缩');
                  },
                ),
              ),
            ),
          ),
        ),
      );
      expect(measuredScale, closeTo(1.25, 0.001));
    });
  });

  group('Group 2 · 图三专项根治（少册等高居中对齐 / 分类抽屉等高 / 顶栏右推 / 左轨去重 / 叠牌零越界无 skewY）', () {
    testWidgets('平板横屏 1024×600 & 1280×800 子分类 1 册：上方通栏总览 + 下方 2 列等高大卡顶底 0px 齐平', (
      tester,
    ) async {
      final p1 = _writePng(tempDir, 'g2_1.png');
      final p2 = _writePng(tempDir, 'g2_2.png');
      final album1 = _album(
        id: 'travel_1',
        title: '新的时光相册',
        category: '旅行',
        photos: <PhotoItem>[
          _photo('gp1', p1),
          _photo('gp2', p2),
        ],
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
        ambientTintEnabled: false,
      );

      for (final size in const <Size>[Size(1024, 600), Size(1280, 800)]) {
        _setViewport(tester, size);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DeskHomeCategoryPage(
                category: '旅行',
                filteredAlbums: <AlbumModel>[album1],
                availableCategories: const <String>['全部', '旅行', '日常'],
                theme: theme,
                themeId: GalleryThemeId.eveningCinema,
                ambientTintEnabled: false,
                recentlyAddedAlbumId: null,
                coupleLabel: '林晚 & 阿屿',
                coupleSignature: '岁岁同框',
                togetherDays: 100,
                nextMilestoneSummary: '',
                nearestAnniversary: null,
                anniversaryCount: 0,
                capsule: null,
                capsuleDismissed: true,
                capsuleWidget: null,
                motionEntries: const <LibraryPhotoEntry>[],
                tilt: Offset.zero,
                safeBottom: 0,
                isPageActive: true,
                cardSoundEnabled: false,
                onOpenAlbum: (_) {},
                onLongPressAlbum: (_, _) {},
                onCreateAlbum: () {},
                onCoupleProfileTap: () {},
                onOpenMotionMoments: () {},
                onCapsuleQuickTap: () {},
                onScrollDelta: (_, _) {},
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 250);

        expect(
          find.byKey(const Key('desk_tablet_landscape_subcat_compact_stage')),
          findsOneWidget,
        );
        final overviewRect = tester.getRect(
          find.byKey(const Key('desk_subcategory_overview_card')),
        );
        final albumRect = tester.getRect(
          find.byKey(const ValueKey<String>('subcat_album_card_travel_1')),
        );
        final createRect = tester.getRect(
          find.byKey(const Key('desk_subcategory_create_album_card')),
        );

        // 相册卡与虚线新建卡顶底、高度、宽度 100% 严格对齐，彻底根治图三阶梯错位与虚线框显高
        expect(albumRect.top, closeTo(createRect.top, 0.5));
        expect(albumRect.bottom, closeTo(createRect.bottom, 0.5));
        expect(albumRect.height, closeTo(createRect.height, 0.5));
        expect(albumRect.width, closeTo(createRect.width, 1.0));
        // 卡片左右边缘与上方通栏总览条像素级对齐（消除第 3 列 1/3 右侧黑洞）
        expect(albumRect.left, closeTo(overviewRect.left, 0.5));
        expect(createRect.right, closeTo(overviewRect.right, 0.5));
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('平板横屏 1280×800 子分类 2 册：2 列相册等高齐平 + 第 2 行新建卡通栏同宽零右下黑洞', (
      tester,
    ) async {
      _setViewport(tester, const Size(1280, 800));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final p1 = _writePng(tempDir, 'g2_2a.png');
      final albums = <AlbumModel>[
        _album(id: 'tr2_0', title: '大理海风', category: '旅行', photos: <PhotoItem>[_photo('p0', p1)]),
        _album(id: 'tr2_1', title: '丽江古城', category: '旅行', photos: <PhotoItem>[_photo('p1', p1)]),
      ];
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskHomeCategoryPage(
              category: '旅行',
              filteredAlbums: albums,
              availableCategories: const <String>['全部', '旅行'],
              theme: theme,
              themeId: GalleryThemeId.eveningCinema,
              ambientTintEnabled: false,
              recentlyAddedAlbumId: null,
              coupleLabel: '林晚 & 阿屿',
              coupleSignature: '岁岁同框',
              togetherDays: 100,
              nextMilestoneSummary: '',
              nearestAnniversary: null,
              anniversaryCount: 0,
              capsule: null,
              capsuleDismissed: true,
              capsuleWidget: null,
              motionEntries: const <LibraryPhotoEntry>[],
              tilt: Offset.zero,
              safeBottom: 0,
              isPageActive: true,
              cardSoundEnabled: false,
              onOpenAlbum: (_) {},
              onLongPressAlbum: (_, _) {},
              onCreateAlbum: () {},
              onCoupleProfileTap: () {},
              onOpenMotionMoments: () {},
              onCapsuleQuickTap: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 250);

      final overviewRect = tester.getRect(
        find.byKey(const Key('desk_subcategory_overview_card')),
      );
      final r0 = tester.getRect(
        find.byKey(const ValueKey<String>('subcat_album_card_tr2_0')),
      );
      final r1 = tester.getRect(
        find.byKey(const ValueKey<String>('subcat_album_card_tr2_1')),
      );
      final createRect = tester.getRect(
        find.byKey(const Key('desk_subcategory_create_album_card')),
      );
      expect(r0.top, closeTo(r1.top, 0.5));
      expect(r0.height, closeTo(r1.height, 0.5));
      expect(createRect.width, closeTo(overviewRect.width, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('平板横屏 1280×800 子分类 3 册保持双栏且左右首卡顶边 0px 对齐', (tester) async {
      _setViewport(tester, const Size(1280, 800));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final p1 = _writePng(tempDir, 'g2_3a.png');
      final albums = List<AlbumModel>.generate(
        3,
        (i) => _album(
          id: 'tr_$i',
          title: '旅行分册 $i',
          category: '旅行',
          photos: <PhotoItem>[_photo('p_$i', p1)],
        ),
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskHomeCategoryPage(
              category: '旅行',
              filteredAlbums: albums,
              availableCategories: const <String>['全部', '旅行'],
              theme: theme,
              themeId: GalleryThemeId.eveningCinema,
              ambientTintEnabled: false,
              recentlyAddedAlbumId: null,
              coupleLabel: '林晚 & 阿屿',
              coupleSignature: '岁岁同框',
              togetherDays: 100,
              nextMilestoneSummary: '',
              nearestAnniversary: null,
              anniversaryCount: 0,
              capsule: null,
              capsuleDismissed: true,
              capsuleWidget: null,
              motionEntries: const <LibraryPhotoEntry>[],
              tilt: Offset.zero,
              safeBottom: 0,
              isPageActive: true,
              cardSoundEnabled: false,
              onOpenAlbum: (_) {},
              onLongPressAlbum: (_, _) {},
              onCreateAlbum: () {},
              onCoupleProfileTap: () {},
              onOpenMotionMoments: () {},
              onCapsuleQuickTap: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 250);

      expect(
        find.byKey(const Key('desk_tablet_landscape_subcat_dual_pane')),
        findsOneWidget,
      );
      final overviewRect = tester.getRect(
        find.byKey(const Key('desk_subcategory_overview_card')),
      );
      final firstAlbumRect = tester.getRect(
        find.byKey(const ValueKey<String>('subcat_album_card_tr_0')),
      );
      expect(overviewRect.top, closeTo(firstAlbumRect.top, 1.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('平板竖屏 800×1280 全部页分类抽屉 2 列 Row 严格等高（长短摘要高差 <= 0.5px）', (
      tester,
    ) async {
      _setViewport(tester, const Size(800, 1280));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final p1 = _writePng(tempDir, 'g2_cat.png');
      final albums = <AlbumModel>[
        _album(
          id: 'c1',
          title: '短名',
          category: '旅行',
          photos: <PhotoItem>[_photo('cp1', p1)],
        ),
        _album(
          id: 'c2',
          title: '非常长非常长的第一本日常相册名称用来撑开第二行显示测试等高效果',
          category: '日常',
          photos: <PhotoItem>[_photo('cp2', p1)],
        ),
        _album(
          id: 'c3',
          title: '还有第二本同样超长名字的日常相册名称',
          category: '日常',
          photos: <PhotoItem>[_photo('cp3', p1)],
        ),
      ];
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeskHomeCategoryPage(
              category: '全部',
              filteredAlbums: albums,
              availableCategories: const <String>['全部', '旅行', '日常'],
              theme: theme,
              themeId: GalleryThemeId.warmPaper,
              ambientTintEnabled: false,
              recentlyAddedAlbumId: null,
              coupleLabel: '林晚 & 阿屿',
              coupleSignature: '岁岁同框',
              togetherDays: 100,
              nextMilestoneSummary: '',
              nearestAnniversary: null,
              anniversaryCount: 0,
              capsule: null,
              capsuleDismissed: true,
              capsuleWidget: null,
              motionEntries: const <LibraryPhotoEntry>[],
              tilt: Offset.zero,
              safeBottom: 0,
              isPageActive: true,
              cardSoundEnabled: false,
              onOpenAlbum: (_) {},
              onLongPressAlbum: (_, _) {},
              onCreateAlbum: () {},
              onCoupleProfileTap: () {},
              onOpenMotionMoments: () {},
              onCapsuleQuickTap: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 250);

      final travelCard = find.byKey(
        const ValueKey<String>('desk_folder_stack_card_旅行'),
      );
      final dailyCard = find.byKey(
        const ValueKey<String>('desk_folder_stack_card_日常'),
      );
      await tester.scrollUntilVisible(
        travelCard,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();

      final travelRect = tester.getRect(travelCard);
      final dailyRect = tester.getRect(dailyCard);
      expect(travelRect.height, closeTo(dailyRect.height, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('顶栏 Spacer 将双人在线胶囊推至最右且高度守住 52dp；左轨已配对态隐藏重复心形胶囊', (
      tester,
    ) async {
      _setViewport(tester, const Size(1280, 800));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                HomeMagazineHeader(
                  theme: theme,
                  atmosphere: ThemeAtmosphere.velvetDark,
                  coupleLabel: '林晚 & 阿屿',
                  togetherDays: 365,
                  albumCount: 2,
                  totalPhotoCount: 19,
                  isCouplePaired: true,
                  compactLandscape: true,
                  couplePresenceSlot: Container(
                    key: const Key('mock_presence_pill'),
                    width: 112,
                    height: 32,
                    color: Colors.teal,
                  ),
                  onSearchTap: () {},
                  onAtmosphereTap: () {},
                  onCoupleProfileTap: () {},
                ),
                Expanded(
                  child: Row(
                    children: <Widget>[
                      DeskFloatingNavRail(
                        theme: theme,
                        activeTab: HomeTab.albums,
                        partnerOnline: true,
                        suppressRedundantCouplePill: true,
                        onCoupleSpaceTap: () {},
                        onSelectTab: (_) {},
                        onPlusPressed: () {},
                        onSearchTap: () {},
                        onAtmosphereTap: () {},
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final headerRect = tester.getRect(
        find.byKey(const Key('home_compact_landscape_header')),
      );
      final presenceRect = tester.getRect(
        find.byKey(const Key('mock_presence_pill')),
      );
      expect(headerRect.height, closeTo(52.0, 0.5));
      expect(presenceRect.right, greaterThan(1280.0 - 40.0));
      // 已自定义真实双人昵称时必须完整保留展示，不被抹掉
      expect(find.textContaining('林晚 & 阿屿'), findsOneWidget);
      expect(find.byKey(const Key('desk_rail_couple_space_btn')), findsNothing);
      expect(
        find.byKey(const Key('desk_rail_partner_presence_dot')),
        findsOneWidget,
      );

      // 默认泛称（如「我 & Ta」）在顶栏有双人在线胶囊时精简为「相伴 N 天」，消除重复
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeMagazineHeader(
              theme: theme,
              atmosphere: ThemeAtmosphere.velvetDark,
              coupleLabel: '我 & Ta',
              togetherDays: 365,
              albumCount: 2,
              totalPhotoCount: 19,
              isCouplePaired: true,
              compactLandscape: true,
              couplePresenceSlot: Container(
                width: 112,
                height: 32,
                color: Colors.teal,
              ),
              onSearchTap: () {},
              onAtmosphereTap: () {},
              onCoupleProfileTap: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('我 & Ta'), findsNothing);
      expect(find.text('相伴 365 天'), findsOneWidget);
    });

    testWidgets('CardSwapStack 动态包络零越界（112×114 & 134×130）且前排零 skewY 倾斜', (
      tester,
    ) async {
      final p1 = _writePng(tempDir, 'csw1.png');
      final photos = List<PhotoItem>.generate(
        4,
        (i) => _photo('cs$i', p1),
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
        ambientTintEnabled: false,
      );

      for (final dim in const <Size>[Size(112, 114), Size(134, 130)]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: CardSwapStack(
                  key: ValueKey<String>('stack_${dim.width}'),
                  photos: photos,
                  theme: theme,
                  screenWidth: 340,
                  devicePixelRatio: 1.0,
                  width: dim.width,
                  height: dim.height,
                  soundEnabled: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final boxRect = tester.getRect(find.byType(CardSwapStack));
        for (int i = 0; i < 4; i++) {
          final cardFinder = find.byKey(ValueKey<String>('csw_card_cs${i}_$i'));
          final cardRect = tester.getRect(cardFinder);
          expect(cardRect.left, greaterThanOrEqualTo(boxRect.left - 0.5));
          expect(cardRect.right, lessThanOrEqualTo(boxRect.right + 0.5));
          expect(cardRect.top, greaterThanOrEqualTo(boxRect.top - 0.5));
          expect(cardRect.bottom, lessThanOrEqualTo(boxRect.bottom + 0.5));
        }

        // 前排牌（slot 0）严格 0° 平正，无 skewY 畸变
        final frontTransform = tester.widget<Transform>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('csw_card_cs0_0')),
            matching: find.byType(Transform),
          ),
        );
        expect(frontTransform.transform.storage[1].abs(), lessThan(0.0001));
        expect(frontTransform.transform.storage[4].abs(), lessThan(0.0001));
      }
    });
  });

  group('Group 3 · 首页拾光与时间线排版清零', () {
    testWidgets('拾光手机 2×2 等高、840dp 平板指标 2×2、平板横屏折叠月历补轻精选卡', (
      tester,
    ) async {
      final p1 = _writePng(tempDir, 'mom1.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      lib.createAlbum(
        title: '春日手账',
        category: '日常',
        initialPhotos: <PhotoItem>[_photo('mp1', p1)],
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      final rit = RitualsStore();
      await rit.load();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      addTearDown(rit.dispose);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      // 1) 手机 390×844 @1.3x：2×2 四宫格同行左右等高
      _setViewport(tester, const Size(390, 844));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              textScaler: TextScaler.linear(1.3),
            ),
            child: Scaffold(
              body: HomeMomentsTab(
                theme: theme,
                libraryStore: lib,
                interactionStore: mem,
                ritualsStore: rit,
                safeBottom: 0,
                onOpenPhotoEntries: (_, _) {},
                onPlayDayEntries: (_, _) {},
                onOpenTheaterHub: (_) {},
                onOpenWidgetStudio: () {},
                onOpenAnniversaries: () {},
                onScrollDelta: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 250);
      final bucketRect = tester.getRect(
        find.byKey(const Key('moments_card_bucket_list')),
      );
      final footprintRect = tester.getRect(
        find.byKey(const Key('moments_card_footprint')),
      );
      expect(bucketRect.height, closeTo(footprintRect.height, 0.5));

      // 2) 840×600 平板横屏：消除顶部重复 4 格指标，纪念日融于主卡、计数直接做进功能卡右上角徽标
      _setViewport(tester, const Size(840, 600));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeMomentsTab(
              theme: theme,
              libraryStore: lib,
              interactionStore: mem,
              ritualsStore: rit,
              safeBottom: 0,
              onOpenPhotoEntries: (_, _) {},
              onPlayDayEntries: (_, _) {},
              onOpenTheaterHub: (_) {},
              onOpenWidgetStudio: () {},
              onOpenAnniversaries: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 250);
      expect(
        find.byKey(const Key('moments_tablet_countdown_card')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('moments_tablet_metrics_2x2')),
        findsNothing,
      );
      expect(find.text('0/100'), findsOneWidget);
      expect(find.text('1 城'), findsOneWidget);

      // 3) 平板横屏折叠月历后：左栏下方自动呈现轻精选卡防 550dp 空洞
      await tester.tap(find.byKey(const Key('moments_calendar_drawer_handle')));
      await _pumpFrames(tester, 300);
      expect(
        find.byKey(const Key('moments_tablet_collapsed_highlights_card')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('时间线月/年视图 1~2 项动态降列防黑洞 + 手机横屏 844×390 紧凑头与年卡限高不撑爆', (
      tester,
    ) async {
      final p1 = _writePng(tempDir, 'tl1.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      lib.createAlbum(
        title: '单年单月回忆',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _photo(
            'tl_p1',
            p1,
            dateLabel: '2026.12.01',
            takenAtMs: DateTime(2026, 12, 1, 10, 0).millisecondsSinceEpoch,
          ),
        ],
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      final hiddenId = ValueNotifier<String?>(null);
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      addTearDown(hiddenId.dispose);

      final entries = lib.allPhotoEntries();
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      // 1) 平板横屏 1280×800 仅 1 个月/1 年 -> 动态降列为 1（不再硬开 3 列右空 2/3）
      _setViewport(tester, const Size(1280, 800));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeTimelineView(
              theme: theme,
              interactionStore: mem,
              filteredEntries: entries,
              entriesForFilter: (_) => entries,
              gridColumns: 4,
              timelineFilter: TimelineFilter.all,
              isSelecting: false,
              selectedCompositeKeys: const <String>{},
              hiddenSourcePhotoId: hiddenId,
              safeBottom: 0,
              compositeKeyFor: (e) => '${e.album.albumId}::${e.photo.id}',
              onGridColumnsChanged: (_) {},
              onToggleSelecting: () {},
              onFilterChanged: (_) {},
              onEmptyActionTap: () {},
              onToggleSelectEntry: (_, _) {},
              onStartSelectEntry: (_) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 250);

      await tester.tap(find.byKey(const Key('timeline_zoom_month')));
      await _pumpFrames(tester, 250);
      final monthGrid = tester.widget<SliverGrid>(
        find.byKey(const Key('timeline_adaptive_month_grid')),
      );
      expect(
        (monthGrid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        1,
      );

      await tester.tap(find.byKey(const Key('timeline_zoom_year')));
      await _pumpFrames(tester, 250);
      final yearGrid = tester.widget<SliverGrid>(
        find.byKey(const Key('timeline_adaptive_year_grid')),
      );
      expect(
        (yearGrid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        1,
      );

      // 2) 手机横屏 844×390：紧凑固定头 (< 98dp) 且单年卡高度 < 320dp 不撑爆 390dp 视口
      _setViewport(tester, const Size(844, 390));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeTimelineView(
              key: const ValueKey<String>('phone_land_timeline'),
              theme: theme,
              interactionStore: mem,
              filteredEntries: entries,
              entriesForFilter: (_) => entries,
              gridColumns: 3,
              timelineFilter: TimelineFilter.all,
              isSelecting: false,
              selectedCompositeKeys: const <String>{},
              hiddenSourcePhotoId: hiddenId,
              safeBottom: 0,
              compositeKeyFor: (e) => '${e.album.albumId}::${e.photo.id}',
              onGridColumnsChanged: (_) {},
              onToggleSelecting: () {},
              onFilterChanged: (_) {},
              onEmptyActionTap: () {},
              onToggleSelectEntry: (_, _) {},
              onStartSelectEntry: (_) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 250);

      final compactHeaderRect = tester.getRect(
        find.byKey(const Key('timeline_compact_landscape_header')),
      );
      expect(compactHeaderRect.height, lessThan(98.0));

      await tester.tap(find.byKey(const Key('timeline_zoom_year')));
      await _pumpFrames(tester, 250);
      final yearCardRect = tester.getRect(
        find.byKey(const Key('timeline_year_card_2026')),
      );
      expect(yearCardRect.height, lessThan(320.0));
      expect(yearCardRect.width, lessThanOrEqualTo(465.0));
      expect(tester.takeException(), isNull);
    });
  });

  group('Group 4 · 首页 + 菜单跨 Tab 一致收敛为 4 项高频创作 & 6 主题零异常', () {
    testWidgets('手机与平板跨 相册/照片/拾光 三 Tab 点击 + 均一致呈现 4 项高频创作', (
      tester,
    ) async {
      final p1 = _writePng(tempDir, 'plus1.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      lib.createAlbum(
        title: '同框测试册',
        category: '旅行',
        initialPhotos: <PhotoItem>[_photo('pp1', p1)],
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      final rit = RitualsStore();
      await rit.load();
      final pair = await _createPairedStores();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      addTearDown(rit.dispose);
      addTearDown(pair.me.dispose);
      addTearDown(pair.partner.dispose);

      // 1) 手机竖屏 390×844（涵盖 reduceMotion: true）
      _setViewport(tester, const Size(390, 844));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              disableAnimations: true,
            ),
            child: HomeShellPage(
              libraryStore: lib,
              interactionStore: mem,
              ritualsStore: rit,
              coupleSpaceStore: pair.me,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      for (final tabKey in const <String>[
        'dock_tab_albums',
        'dock_tab_timeline',
        'dock_tab_moments',
      ]) {
        await tester.tap(find.byKey(Key(tabKey)));
        await _pumpFrames(tester, 250);

        await tester.tap(find.byKey(const Key('dock_plus_btn')));
        await _pumpFrames(tester, 250);

        expect(
          find.byKey(const Key('home_plus_creation_sheet')),
          findsOneWidget,
          reason: '手机端 $tabKey 点击 + 应一致展开 4 项创作浮盘',
        );
        expect(find.byKey(const Key('plus_action_import_photos')), findsOneWidget);
        expect(find.byKey(const Key('plus_action_capture_photo')), findsOneWidget);
        expect(find.byKey(const Key('plus_action_new_album')), findsOneWidget);
        expect(find.byKey(const Key('plus_action_editorial_collage')), findsOneWidget);
        expect(find.byKey(const Key('plus_action_unseal_envelope')), findsNothing);
        expect(find.byKey(const Key('plus_action_new_category')), findsNothing);

        await tester.tap(find.byKey(const Key('dock_plus_btn')));
        await _pumpFrames(tester, 200);
        expect(find.byKey(const Key('home_plus_creation_sheet')), findsNothing);
      }

      // 2) 平板横屏 1280×800：切到「照片」Tab 点击 + 同样一致弹出 4 项 ModalSheet
      _setViewport(tester, const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          home: HomeShellPage(
            key: const ValueKey<String>('tablet_plus_shell'),
            libraryStore: lib,
            interactionStore: mem,
            ritualsStore: rit,
            coupleSpaceStore: pair.me,
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      // 验证端到端已配对平板横屏：顶栏胶囊右推且左轨无重复心形按钮
      expect(find.byKey(const Key('desk_rail_couple_space_btn')), findsNothing);
      final headerSlotRect = tester.getRect(
        find.byKey(const Key('home_header_couple_presence_right_slot')),
      );
      expect(headerSlotRect.right, greaterThan(1180.0));

      await tester.tap(find.byKey(const Key('dock_tab_timeline')));
      await _pumpFrames(tester, 250);
      await tester.tap(find.byKey(const Key('dock_plus_btn')));
      await _pumpFrames(tester, 300);

      expect(find.byKey(const Key('home_plus_creation_sheet')), findsOneWidget);
      expect(find.byKey(const Key('plus_action_import_photos')), findsOneWidget);
      expect(find.byKey(const Key('plus_action_capture_photo')), findsOneWidget);
      expect(find.byKey(const Key('plus_action_new_album')), findsOneWidget);
      expect(find.byKey(const Key('plus_action_editorial_collage')), findsOneWidget);
      expect(find.byKey(const Key('plus_action_unseal_envelope')), findsNothing);
      expect(find.byKey(const Key('plus_action_new_category')), findsNothing);

      await tester.binding.handlePopRoute();
      await _pumpFrames(tester, 250);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
    });

    testWidgets('全 6 套 GalleryThemeId 遍历图三子分类展台零溢出零异常', (tester) async {
      _setViewport(tester, const Size(1024, 600));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final p1 = _writePng(tempDir, 'g6_t.png');
      final album1 = _album(
        id: 't_6',
        title: '主题验证相册',
        category: '旅行',
        photos: <PhotoItem>[_photo('tp6', p1)],
      );

      for (final themeId in GalleryThemeId.values) {
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: themeId,
          ambientTintEnabled: false,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DeskHomeCategoryPage(
                key: ValueKey<String>('theme_subcat_${themeId.name}'),
                category: '旅行',
                filteredAlbums: <AlbumModel>[album1],
                availableCategories: const <String>['全部', '旅行'],
                theme: theme,
                themeId: themeId,
                ambientTintEnabled: false,
                recentlyAddedAlbumId: null,
                coupleLabel: '林晚 & 阿屿',
                coupleSignature: '岁岁同框',
                togetherDays: 100,
                nextMilestoneSummary: '',
                nearestAnniversary: null,
                anniversaryCount: 0,
                capsule: null,
                capsuleDismissed: true,
                capsuleWidget: null,
                motionEntries: const <LibraryPhotoEntry>[],
                tilt: Offset.zero,
                safeBottom: 0,
                isPageActive: true,
                cardSoundEnabled: false,
                onOpenAlbum: (_) {},
                onLongPressAlbum: (_, _) {},
                onCreateAlbum: () {},
                onCoupleProfileTap: () {},
                onOpenMotionMoments: () {},
                onCapsuleQuickTap: () {},
                onScrollDelta: (_, _) {},
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 180);
        expect(
          find.byKey(const Key('desk_tablet_landscape_subcat_compact_stage')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
    });
  });
}
