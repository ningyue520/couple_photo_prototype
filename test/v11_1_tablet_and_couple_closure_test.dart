import 'dart:io';

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/couple_activity_feed_page.dart';
import 'package:couple_photo_prototype/pages/couple_co_manage_center_page.dart';
import 'package:couple_photo_prototype/pages/couple_match_triage_page.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/pages/home/desk_floating_nav_rail.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/layouts/desk_home_view.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/utils/qr_code_encoder.dart';
import 'package:couple_photo_prototype/widgets/detent_pinch_zoom_stage.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/intro_ritual_overlay.dart';
import 'package:flutter/gestures.dart';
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
const MethodChannel _ritualsChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const EventChannel _tiltChannel = EventChannel(
  'couple_photo_prototype/tilt_sensor',
);

const Size _kTabletLandscape = Size(1280, 800);
const Size _kTabletPortrait = Size(800, 1280);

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
      primaryHex: '#2C2622',
      secondaryHex: '#3B322C',
      highlightHex: '#D8B296',
      isLight: false,
    );

AdaptivePhotoTheme _testTheme([
  GalleryThemeId id = GalleryThemeId.warmPaper,
]) => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: id,
  ambientTintEnabled: false,
);

String _writeTempPng(Directory dir, String name) {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  file.writeAsBytesSync(_kTinyPng, flush: true);
  return file.path;
}

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 350]) async {
  const stepMs = 50;
  final steps = (totalMs / stepMs).ceil();
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: stepMs));
  }
}

PhotoItem _makePhoto({
  required String id,
  required String path,
  String caption = '洱海傍晚的风',
  String location = '云南 · 大理',
  String dateLabel = '2026.05.20',
  String timeLabel = '18:20',
  String aspectHint = 'landscape',
  String? sha256,
  int? takenAtMs,
}) {
  return PhotoItem(
    id: id,
    assetPath: path,
    aspectHint: aspectHint,
    caption: caption,
    location: location,
    dateLabel: dateLabel,
    timeLabel: timeLabel,
    sha256: sha256,
    takenAtMs: takenAtMs ?? DateTime(2026, 5, 20, 18, 20).millisecondsSinceEpoch,
  );
}

Future<void> _setSurface(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner, MockSyncRelayHub hub})>
_createPairedStores({int baseNowMs = 1765000000000}) async {
  var clock = baseNowMs;
  int nextNow() {
    clock += 1000;
    return clock;
  }

  final hub = MockSyncRelayHub(nowMsProvider: nextNow);
  final me = CoupleSpaceStore(
    initialMemberId: 'mem_me_v111',
    initialDeviceId: 'dev_me_tablet',
    initialDisplayName: '林晚',
    initialDeviceName: '林晚的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_ta_v111',
    initialDeviceId: 'dev_ta_phone',
    initialDisplayName: '陈屿',
    initialDeviceName: '陈屿的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );

  final invite = await me.createWaxPairingInvite(spaceName: '山海同框画廊');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '陈屿');
  final receipt = partner.buildPartnerPairingReceipt()!;
  me.completePairingWithReceipt(receipt);

  final tMe = hub.attachDevice(deviceId: me.myDeviceId);
  final tTa = hub.attachDevice(deviceId: partner.myDeviceId);
  await me.connectTransport(tMe);
  await partner.connectTransport(tTa);
  return (me: me, partner: partner, hub: hub);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempDir;
  late Map<String, String> storageFiles;
  late String? savedSpaceSnapshotJson;
  late Map<String, String> savedSpaceKeys;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('v11_1_closure_');
  });

  tearDownAll(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    storageFiles = <String, String>{};
    savedSpaceSnapshotJson = null;
    savedSpaceKeys = <String, String>{};
    BackgroundImportCoordinator.instance.resetForTesting();
    GlassToast.dismiss();

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
      final fileName =
          (args['fileName'] as String?) ??
          (args['key'] as String?) ??
          'memories_state.json';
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
          storageFiles[fileName] =
              (args['content'] as String?) ?? (args['value'] as String?) ?? '';
          return true;
        case 'writeDetailed':
          storageFiles[fileName] =
              (args['content'] as String?) ?? (args['value'] as String?) ?? '';
          return <String, Object?>{'ok': true};
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      if (call.method == 'listPendingImports') return const <Object?>[];
      if (call.method == 'acknowledgeImport') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_ritualsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_systemUxChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
      if (call.method == 'getVaultStatus' || call.method == 'getStatus') {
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
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
    messenger.setMockMethodCallHandler(_syncChannel, (call) async {
      throw MissingPluginException('test pure-memory sync fallback');
    });
  });

  tearDown(() {
    GlassToast.dismiss();
    PhotoImageProviders.onMissingSyncBlobRequested = null;
    for (final ch in <MethodChannel>[
      _storageChannel,
      _mediaChannel,
      _hapticsChannel,
      _soundChannel,
      _ritualsChannel,
      _systemUxChannel,
      _vaultChannel,
      _syncChannel,
      _wakelockChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
    messenger.setMockStreamHandler(_tiltChannel, null);
  });

  group('Group 1 · 平板横屏 1280×800 与竖屏 800×1280 四大主屏高定精修验收', () {
    testWidgets('首页双屏零溢出：横屏无丑竖直分隔线、单册省略重复小叠牌，竖屏优雅居中', (
      tester,
    ) async {
      final img1 = _writeTempPng(tempDir, 'g1_home_1.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      final rit = RitualsStore();
      addTearDown(() {
        lib.dispose();
        mem.dispose();
        rit.dispose();
      });
      await lib.load();
      await mem.load();
      await rit.load();
      lib.createAlbum(
        title: '唯一一本洱海册',
        category: '旅行',
        initialPhotos: <PhotoItem>[_makePhoto(id: 'gh1', path: img1)],
      );

      for (final vp in const <({String label, Size size, bool isLand})>[
        (label: '平板横屏 1280×800', size: _kTabletLandscape, isLand: true),
        (label: '平板竖屏 800×1280', size: _kTabletPortrait, isLand: false),
      ]) {
        final errors = <FlutterErrorDetails>[];
        final prevErr = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          await _setSurface(tester, vp.size);
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<String>('home_${vp.label}'),
              theme: AppTheme.buildTheme(),
              home: HomeShellPage(
                libraryStore: lib,
                interactionStore: mem,
                ritualsStore: rit,
              ),
            ),
          );
          await _pumpFrames(tester, 400);

          expect(errors, isEmpty, reason: '${vp.label} 首页零溢出零报错');
          if (vp.isLand) {
            final dualPaneFinder = find.byKey(
              const Key('desk_tablet_landscape_dual_pane'),
            );
            expect(dualPaneFinder, findsOneWidget);
            final dualRow = tester.widget<Row>(dualPaneFinder);
            // 左 40% + SizedBox 留白 + 右 60%，绝无丑硬竖直分隔线
            expect(dualRow.children.length, 3);
            expect(dualRow.children[1], isA<SizedBox>());
            expect(find.byType(VerticalDivider), findsNothing);
            // 仅 1 本相册时左栏隐藏多余的 01/01 重复小叠牌
            expect(find.byType(DeskAlbumDeckStack), findsNothing);
          } else {
            expect(
              find.byKey(const Key('desk_tablet_landscape_dual_pane')),
              findsNothing,
            );
            expect(find.text('精装相册封面墙'), findsNothing);
          }
        } finally {
          FlutterError.onError = prevErr;
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('看图器横屏展开侧栏时无重复 i 按钮、无底部信息岛重叠，收起恢复；竖屏零溢出', (
      tester,
    ) async {
      final img1 = _writeTempPng(tempDir, 'g1_viewer_1.png');
      final img2 = _writeTempPng(tempDir, 'g1_viewer_2.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      final rit = RitualsStore();
      addTearDown(() {
        lib.dispose();
        mem.dispose();
        rit.dispose();
      });
      await lib.load();
      await mem.load();
      await rit.load();
      final album = lib.createAlbum(
        title: '精装看图验真册',
        initialPhotos: <PhotoItem>[
          _makePhoto(id: 'gv1', path: img1, caption: '日落时分的浪'),
          _makePhoto(id: 'gv2', path: img2, caption: '海风里的灯塔'),
        ],
      );
      final entries = album.photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);

      // 1) 平板横屏 1280×800
      final errors = <FlutterErrorDetails>[];
      final prevErr = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        await _setSurface(tester, _kTabletLandscape);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: PhotoViewerPage(
              entries: entries,
              initialIndex: 0,
              interactionStore: mem,
              libraryStore: lib,
              ritualsStore: rit,
              thumbnailProviders: const <String, ImageProvider>{},
            ),
          ),
        );
        await _pumpFrames(tester, 350);

        expect(find.byKey(const Key('viewer_wide_spread_side_panel')), findsOneWidget);
        // 展开右侧明信片/EXIF 侧栏时：顶栏彻底隐藏重复 i 按钮，左侧彻底隐藏手机版底部白卡信息岛
        expect(find.byKey(const Key('viewer_darkroom_info_btn')), findsNothing);
        expect(find.byKey(const Key('viewer_bottom_overlay_bar')), findsNothing);
        expect(find.byKey(const Key('viewer_filmstrip_scrubber')), findsOneWidget);

        // 收起右侧侧栏后，顶部 i 按钮与底部信息岛优雅恢复
        await tester.tap(find.byKey(const Key('viewer_spread_collapse_btn')));
        await _pumpFrames(tester, 300);
        expect(find.byKey(const Key('viewer_wide_spread_side_panel')), findsNothing);
        expect(find.byKey(const Key('viewer_darkroom_info_btn')), findsOneWidget);
        expect(find.byKey(const Key('viewer_bottom_overlay_bar')), findsOneWidget);
        expect(errors, isEmpty);

        // 2) 平板竖屏 800×1280 零溢出
        await _setSurface(tester, _kTabletPortrait);
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey<String>('viewer_portrait_800x1280'),
            theme: AppTheme.buildTheme(),
            home: PhotoViewerPage(
              entries: entries,
              initialIndex: 0,
              interactionStore: mem,
              libraryStore: lib,
              ritualsStore: rit,
              thumbnailProviders: const <String, ImageProvider>{},
            ),
          ),
        );
        await _pumpFrames(tester, 350);
        expect(find.byKey(const Key('viewer_bottom_overlay_bar')), findsOneWidget);
        expect(errors, isEmpty);
      } finally {
        FlutterError.onError = prevErr;
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('相册单张照片在横竖屏均呈横向精装跨页零裁切；拾光默认展开月历与饱满 2 列 6 格', (
      tester,
    ) async {
      final img1 = _writeTempPng(tempDir, 'g1_single_1.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      final rit = RitualsStore();
      final vault = VaultStore();
      addTearDown(() {
        lib.dispose();
        mem.dispose();
        rit.dispose();
        vault.dispose();
      });
      await lib.load();
      await mem.load();
      await rit.load();
      final singleAlbum = lib.createAlbum(
        title: '单张精装专册',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            id: 'solo_spread_p1',
            path: img1,
            caption: '一帧定格山海',
            aspectHint: 'landscape',
          ),
        ],
      );

      final errors = <FlutterErrorDetails>[];
      final prevErr = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        // 1) 相册单张精装跨页（横屏 1280×800 与竖屏 800×1280）
        for (final size in const <Size>[_kTabletLandscape, _kTabletPortrait]) {
          await _setSurface(tester, size);
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<String>('album_single_${size.width}x${size.height}'),
              theme: AppTheme.buildTheme(),
              home: VaultScope(
                notifier: vault,
                child: AlbumPage(
                  albumId: singleAlbum.albumId,
                  libraryStore: lib,
                  interactionStore: mem,
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 350);

          final spreadFinder = find.byKey(
            const ValueKey<String>('album_featured_single_spread_solo_spread_p1'),
          );
          expect(spreadFinder, findsOneWidget);
          final spreadRect = tester.getRect(spreadFinder);
          expect(spreadRect.width, greaterThan(420.0));
          expect(spreadRect.height, lessThanOrEqualTo(size.height * 0.72));
          expect(errors, isEmpty);
        }

        // 2) 拾光页：平板横屏 1280×800 与竖屏 800×1280 默认展开月历与饱满 2 列 6 格
        for (final size in const <Size>[_kTabletLandscape, _kTabletPortrait]) {
          await _setSurface(tester, size);
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<String>('moments_${size.width}x${size.height}'),
              theme: AppTheme.buildTheme(),
              home: Scaffold(
                body: HomeMomentsTab(
                  theme: _testTheme(),
                  libraryStore: lib,
                  interactionStore: mem,
                  ritualsStore: rit,
                  safeBottom: 0,
                  nowOverride: DateTime(2026, 5, 20),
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
          await _pumpFrames(tester, 350);

          if (size == _kTabletLandscape) {
            // 平板横屏默认展开完整月历而非折叠周视图
            expect(
              find.byKey(const Key('moments_calendar_month_grid')),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('moments_calendar_week_grid')),
              findsNothing,
            );
          } else {
            // 平板竖屏支持一键展开月历且零溢出
            expect(
              find.byKey(const Key('moments_tablet_portrait_stage')),
              findsOneWidget,
            );
          }
          // 6 格核心卡片齐备
          for (final keyName in const <String>[
            'moments_card_bucket_list',
            'moments_card_footprint',
            'moments_card_capsule',
            'moments_card_theater',
            'moments_milestones_entry',
            'moments_widget_studio_entry',
          ]) {
            expect(find.byKey(Key(keyName)), findsOneWidget);
          }
          if (size == _kTabletLandscape) {
            // 横屏 2 列排布校验：第 1 格与第 2 格同行，第 3 格换行到下一行
            final r1 = tester.getRect(
              find.byKey(const Key('moments_card_bucket_list')),
            );
            final r2 = tester.getRect(
              find.byKey(const Key('moments_card_footprint')),
            );
            final r3 = tester.getRect(
              find.byKey(const Key('moments_card_capsule')),
            );
            expect((r1.top - r2.top).abs(), lessThan(4.0));
            expect(r3.top, greaterThan(r1.bottom - 1.0));
          }
          expect(errors, isEmpty);
        }
      } finally {
        FlutterError.onError = prevErr;
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('Group 2 · 时间线 DetentPinchZoomStage 平板 4/6/8 刻度同步、触控板/滚轮缩放与零壳层重建', () {
    testWidgets('平板横屏时间线同步 4/6/8 列刻度、响应触控板 PointerScale 与 Ctrl+滚轮，且 HomeShellPage 换列零顶层壳层重建', (
      tester,
    ) async {
      await _setSurface(tester, _kTabletLandscape);
      final img1 = _writeTempPng(tempDir, 'g2_tl_1.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      final rit = RitualsStore();
      addTearDown(() {
        lib.dispose();
        mem.dispose();
        rit.dispose();
      });
      await lib.load();
      await mem.load();
      await rit.load();
      lib.createAlbum(
        title: '时间线缩放测试册',
        initialPhotos: List<PhotoItem>.generate(
          10,
          (i) => _makePhoto(
            id: 'tl_p_$i',
            path: img1,
            caption: '光影第 $i 帧',
            takenAtMs: DateTime(2026, 5, 20, 10, i).millisecondsSinceEpoch,
          ),
        ),
      );

      // 1) HomeShellPage 内切换到时间线 Tab，确认 4/6/8 列与换列不重建顶层 DeskFloatingNavRail
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: HomeShellPage(
            libraryStore: lib,
            interactionStore: mem,
            ritualsStore: rit,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      await tester.tap(find.byKey(const Key('dock_tab_timeline')));
      await _pumpFrames(tester, 300);

      final railBefore = tester.widget<DeskFloatingNavRail>(
        find.byType(DeskFloatingNavRail),
      );
      expect(find.byKey(const Key('timeline_grid_columns_4')), findsOneWidget);
      expect(find.byKey(const Key('timeline_grid_columns_6')), findsOneWidget);
      expect(find.byKey(const Key('timeline_grid_columns_8')), findsOneWidget);

      // 校验 DetentPinchZoomStage 的刻度已动态同步为平板横屏 [4列, 6列, 8列, 月, 年]
      final stage = tester.widget<DetentPinchZoomStage<TimelinePinchDetent>>(
        find.byType(DetentPinchZoomStage<TimelinePinchDetent>),
      );
      expect(
        stage.detents.map((d) => d.label).toList(),
        <String>['4列', '6列', '8列', '月', '年'],
      );

      // 切换列数（6列 -> 8列 -> 4列）仅刷新局部 ValueListenableBuilder，不重建顶层 DeskFloatingNavRail 实例！
      await tester.tap(find.byKey(const Key('timeline_grid_columns_8')));
      await _pumpFrames(tester, 180);
      final railAfter8 = tester.widget<DeskFloatingNavRail>(
        find.byType(DeskFloatingNavRail),
      );
      expect(
        identical(railBefore, railAfter8),
        isTrue,
        reason: '时间线换列不得触发 HomeShellPage 顶层 setState 壳层重建',
      );

      // 2) 直接对 DetentPinchZoomStage 验证触控板 PointerScaleEvent 与 Ctrl+PointerScrollEvent
      final emitted = <int>[];
      int activeVal = 6;
      final detents = const <PinchZoomDetent<int>>[
        PinchZoomDetent<int>(value: 4, label: '4列', visualColumns: 4.0),
        PinchZoomDetent<int>(value: 6, label: '6列', visualColumns: 6.0),
        PinchZoomDetent<int>(value: 8, label: '8列', visualColumns: 8.0),
        PinchZoomDetent<int>(value: 99, label: '月', visualColumns: 10.0),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: DetentPinchZoomStage<int>(
                key: const Key('v111_pinch_signal_stage'),
                theme: _testTheme(),
                detents: detents,
                activeValue: activeVal,
                onHapticCue: (_) {},
                onSoundEffect: (_) {},
                onDetentChanged: (next) {
                  emitted.add(next);
                  setState(() => activeVal = next);
                },
                builder: (_, _, _) => const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final center = tester.getCenter(
        find.byKey(const Key('v111_pinch_signal_stage')),
      );
      // 触控板双指内捏（scale < 1.0 -> 往更密 8列方向进一档）
      tester.binding.handlePointerEvent(
        PointerScaleEvent(position: center, scale: 0.62),
      );
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump(const Duration(milliseconds: 650));
      expect(activeVal, 8);
      expect(emitted, contains(8));

      // 按住 Ctrl + 滚轮向上滚（scrollDelta.dy < 0 -> 往 6列方向退一档）
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      tester.binding.handlePointerEvent(
        PointerScrollEvent(position: center, scrollDelta: const Offset(0, -140)),
      );
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump(const Duration(milliseconds: 650));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(activeVal, 6);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('Group 3 · 单人 / 双人档案智能分态闭环', () {
    testWidgets('单人零「我 & 你 / TA / ⇄ 互换」，配对后自动双人态且改名双向同步回写 CoupleSpaceStore', (
      tester,
    ) async {
      await _setSurface(tester, _kTabletLandscape);
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      final rit = RitualsStore();
      final soloSpace = CoupleSpaceStore(
        initialMemberId: 'mem_solo_profile',
        initialDeviceId: 'dev_solo_profile',
        initialDisplayName: '我',
      );
      addTearDown(() {
        lib.dispose();
        mem.dispose();
        rit.dispose();
        soloSpace.dispose();
      });
      await lib.load();
      await mem.load();
      await rit.load();

      // 1) 单人未配对态：IntroRitualOverlay 与 HomeShellPage 均零「我 & 你」
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: IntroRitualOverlay(
            coupleLabel: lib.displayProfileLabel(isPaired: false),
            isPaired: false,
            theme: _testTheme(),
            onFinished: () {},
          ),
        ),
      );
      await _pumpFrames(tester, 200);
      expect(find.text('珍藏此刻的光影画册'), findsOneWidget);
      expect(find.text('只属于两个人的光影画册'), findsNothing);
      expect(find.textContaining('我 & 你'), findsNothing);

      // 2) 单人态进入 HomeShellPage 并打开档案弹窗 -> 零「我 & 你 / TA / ⇄ 互换」
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: HomeShellPage(
            libraryStore: lib,
            interactionStore: mem,
            ritualsStore: rit,
            coupleSpaceStore: soloSpace,
          ),
        ),
      );
      await _pumpFrames(tester, 400);
      expect(find.text('我 & 你'), findsNothing);
      expect(find.text('我的画册'), findsWidgets);

      await tester.tap(find.text('我的画册').first);
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('couple_solo_monogram_seal')), findsOneWidget);
      expect(find.byKey(const Key('couple_partner_name_field')), findsNothing);
      expect(find.byKey(const Key('couple_swap_names_btn')), findsNothing);
      await tester.tap(find.byKey(const Key('couple_sheet_close_btn')));
      await _pumpFrames(tester, 300);

      // 3) 配对后双人态：HomeShellPage 顶部显示双人落款，弹窗改名后双向同步回写 CoupleSpaceStore
      final pair = await _createPairedStores();
      addTearDown(() {
        pair.me.dispose();
        pair.partner.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey<String>('paired_profile_shell'),
          theme: AppTheme.buildTheme(),
          home: HomeShellPage(
            libraryStore: lib,
            interactionStore: mem,
            ritualsStore: rit,
            coupleSpaceStore: pair.me,
          ),
        ),
      );
      await _pumpFrames(tester, 400);
      expect(find.textContaining('林晚'), findsWidgets);
      expect(find.textContaining('陈屿'), findsWidgets);

      await tester.tap(find.textContaining('林晚').first);
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('couple_partner_name_field')), findsOneWidget);
      expect(find.byKey(const Key('couple_swap_names_btn')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('couple_self_name_field')),
        '晚晚',
      );
      await tester.enterText(
        find.byKey(const Key('couple_partner_name_field')),
        '阿屿',
      );
      await _pumpFrames(tester, 120);
      await tester.ensureVisible(
        find.byKey(const Key('couple_profile_save_btn')),
      );
      await tester.tap(find.byKey(const Key('couple_profile_save_btn')));
      await _pumpFrames(tester, 350);

      expect(pair.me.space.me?.displayName, '晚晚');
      expect(pair.me.space.partner?.displayName, '阿屿');
      expect(lib.coupleLabel, contains('晚晚'));
      expect(lib.coupleLabel, contains('阿屿'));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('Group 4 · 设置 3->1 + 大一统管理中心 + 真 ISO QR 码（火漆/多设备/局域网）+ 双向回执握手 + 冷启动快照恢复', () {
    testWidgets('全链路：设置单入口、平板横屏大一统中心、三类真 ISO QR 码、双向回执握手与冷启动快照持久化恢复', (
      tester,
    ) async {
      await _setSurface(tester, _kTabletLandscape);
      messenger.setMockMethodCallHandler(_syncChannel, (call) async {
        final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
        switch (call.method) {
          case 'getLocalLanAddress':
            return <String, Object?>{
              'host': '192.168.31.88',
              'port': 48712,
              'serverRunning': true,
            };
          case 'generateKeyPair':
            final devId = (args['deviceId'] as String?) ?? 'dev';
            return <String, Object?>{
              'publicKeyB64': 'pub_v111_$devId',
            };
          case 'storeSpaceMasterKey':
            final spaceId = (args['spaceId'] as String?) ?? '';
            final keyB64 = (args['spaceKeyB64'] as String?) ?? '';
            if (spaceId.isNotEmpty) savedSpaceKeys[spaceId] = keyB64;
            return <String, Object?>{'ok': true};
          case 'loadSpaceMasterKey':
            final spaceId = (args['spaceId'] as String?) ?? '';
            return <String, Object?>{
              'keyBase64': savedSpaceKeys[spaceId] ?? '',
            };
          case 'saveCoupleSpaceSnapshot':
            savedSpaceSnapshotJson = (args['json'] as String?) ?? '';
            return <String, Object?>{'ok': true};
          case 'loadCoupleSpaceSnapshot':
            return <String, Object?>{
              'exists':
                  savedSpaceSnapshotJson != null &&
                  savedSpaceSnapshotJson!.isNotEmpty,
              'json': savedSpaceSnapshotJson ?? '',
            };
          default:
            throw MissingPluginException('unmocked sync method ${call.method}');
        }
      });
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final initiator = CoupleSpaceStore(
        initialMemberId: 'mem_init_v111',
        initialDeviceId: 'dev_init_tablet',
        initialDisplayName: '林晚',
        initialDeviceName: '林晚的横屏平板',
        initialFormFactor: DeviceFormFactor.tablet,
        enableDiskPersistence: true,
        nowMsProvider: () => nowMs,
      );
      final joiner = CoupleSpaceStore(
        initialMemberId: 'mem_join_v111',
        initialDeviceId: 'dev_join_phone',
        initialDisplayName: '陈屿',
        initialDeviceName: '陈屿的手机',
        initialFormFactor: DeviceFormFactor.phone,
        nowMsProvider: () => nowMs + 1000,
      );
      final thirdDevice = CoupleSpaceStore(
        initialMemberId: 'mem_third_tmp',
        initialDeviceId: 'dev_init_phone_2',
        initialDisplayName: '林晚',
        initialDeviceName: '林晚的备用手机',
        initialFormFactor: DeviceFormFactor.phone,
        nowMsProvider: () => nowMs + 2000,
      );
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final vault = VaultStore();
      final rit = RitualsStore();
      addTearDown(() {
        initiator.dispose();
        joiner.dispose();
        thirdDevice.dispose();
        lib.dispose();
        vault.dispose();
        rit.dispose();
      });

      // 1) 从 CouplePhotoApp 设置抽屉验证 3->1 聚合入口直达 CoupleCoManageCenterPage
      await tester.pumpWidget(
        CouplePhotoApp(
          libraryStoreOverride: lib,
          vaultStoreOverride: vault,
          ritualsStoreOverride: rit,
          coupleSpaceStoreOverride: initiator,
          launchIntentStreamOverride:
              const Stream<Map<String, dynamic>>.empty(),
          skipIntro: true,
          maintenanceDelay: const Duration(hours: 1),
        ),
      );
      await _pumpFrames(tester, 400);

      await tester.tap(find.byKey(const Key('home_settings_btn')));
      await _pumpFrames(tester, 450);
      expect(
        find.byKey(const Key('settings_couple_co_management_card')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('settings_couple_space_hub_tile')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('settings_couple_sync_center_tile')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('settings_couple_activity_feed_tile')),
        findsNothing,
      );
      expect(find.text('与你同框 · V11.8'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const Key('settings_couple_space_hub_tile')),
      );
      await tester.tap(find.byKey(const Key('settings_couple_space_hub_tile')));
      await _pumpFrames(tester, 450);
      expect(find.byType(CoupleCoManageCenterPage), findsOneWidget);
      // 未配对态聚焦火漆配对，隐藏左侧 4 项工作区导航
      expect(find.byKey(const Key('co_manage_tablet_side_nav')), findsNothing);

      // 2) 真 ISO 火漆邀请 QR 码生成 + 真实伴侣接受生成回执码 + 双向握手
      final genInviteBtn = find.byKey(const Key('generate_wax_invite_btn'));
      await tester.ensureVisible(genInviteBtn);
      await tester.pump();
      await tester.tap(genInviteBtn);
      await tester.pump();
      await _pumpFrames(tester, 400);

      final inviteQr = tester.widget<StandardQrCodeView>(
        find.descendant(
          of: find.byKey(const Key('wax_pairing_qr_widget')),
          matching: find.byType(StandardQrCodeView),
        ),
      );
      expect(inviteQr.data, startsWith(WaxPairingInvite.qrSchemePrefix));
      final parsedInvite = WaxPairingInvite.tryParseQrOrJson(inviteQr.data);
      expect(parsedInvite, isNotNull);
      expect(parsedInvite!.lanHost, '192.168.31.88');
      expect(parsedInvite.lanPort, 48712);

      await joiner.acceptWaxPairingInvite(parsedInvite, myDisplayName: '陈屿');
      final receipt = joiner.buildPartnerPairingReceipt();
      expect(receipt, isNotNull);
      final receiptQrStr = receipt!.toCompactQrString();
      expect(receiptQrStr, startsWith(PartnerPairingReceipt.qrSchemePrefix));
      expect(PartnerPairingReceipt.tryParseQrOrJson(receiptQrStr), isNotNull);

      final scannedNextBtn = find.byKey(const Key('partner_scanned_next_btn'));
      await tester.ensureVisible(scannedNextBtn);
      await tester.pump();
      await tester.tap(scannedNextBtn);
      await tester.pump();
      await _pumpFrames(tester, 400);
      expect(
        find.byKey(const Key('partner_receipt_input_sheet')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('paste_partner_receipt_field')),
        receiptQrStr,
      );
      await _pumpFrames(tester, 120);
      final submitReceiptBtn = find.byKey(
        const Key('submit_partner_receipt_btn'),
      );
      await tester.ensureVisible(submitReceiptBtn);
      await tester.pump();
      await tester.tap(submitReceiptBtn);
      await _pumpFrames(tester, 450);

      // 双机 4 枚安全纹章严格一致，长按落印完成验真
      expect(initiator.isPaired, isTrue);
      expect(initiator.space.safetyEmblems, joiner.space.safetyEmblems);

      // 已配对态大一统中心在平板横屏自动切换为左侧柔和圆角悬浮二级导航卡
      expect(
        find.byKey(const Key('co_manage_tablet_side_nav')),
        findsOneWidget,
      );

      // 3) 真 ISO 同账号多设备授权码（withyou://dev?...）与真扩容
      final devAuth = await initiator.createSameAccountDeviceAuthPayload();
      expect(devAuth, isNotNull);
      final devQrStr = devAuth!.toCompactQrString();
      expect(devQrStr, startsWith(SameAccountDeviceAuthPayload.qrSchemePrefix));
      final parsedDevAuth = SameAccountDeviceAuthPayload.tryParseQr(devQrStr);
      expect(parsedDevAuth, isNotNull);
      await thirdDevice.joinAsMyAdditionalDevice(
        parsedDevAuth!,
        deviceName: '林晚的备用手机',
        formFactor: DeviceFormFactor.phone,
      );
      expect(thirdDevice.isPaired, isTrue);
      expect(thirdDevice.myMemberId, initiator.myMemberId);
      expect(thirdDevice.space.spaceId, initiator.space.spaceId);
      expect(
        thirdDevice.space.spaceKeyFingerprint,
        initiator.space.spaceKeyFingerprint,
      );
      expect(thirdDevice.space.members.length, 2);
      expect(thirdDevice.space.me?.devices.length, 1);
      expect(thirdDevice.space.me?.devices.single.deviceName, '林晚的备用手机');

      // 4) 切换到同步与备份 Tab：旧臃肿高级设置已彻底移除，点击「出示我的连线码」弹窗校验真 ISO 局域网 QR 码（真实私网 IP，零 192.168.1.108 硬编码）
      await tester.tap(find.byKey(const Key('co_manage_nav_sync')));
      await _pumpFrames(tester, 350);
      expect(find.byType(CoupleSyncCenterPage), findsOneWidget);
      expect(
        find.byKey(const Key('sync_advanced_section_toggle')),
        findsNothing,
      );
      final showQrBtn = find.byKey(const Key('sync_show_my_lan_qr_btn'));
      await tester.ensureVisible(showQrBtn);
      await tester.tap(showQrBtn);
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
      final lanQr = tester.widget<StandardQrCodeView>(
        find.byKey(const Key('lan_fallback_qr_card')),
      );
      expect(lanQr.data, startsWith('lan://192.168.31.88:48712/'));
      expect(find.textContaining('192.168.1.108'), findsNothing);
      expect(find.textContaining('192.168.31.88:48712'), findsNothing);
      await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
      await _pumpFrames(tester, 250);

      // 切换到动态与回收站、默契挑图 Tab 均零异常
      await tester.tap(find.byKey(const Key('co_manage_nav_activity')));
      await _pumpFrames(tester, 300);
      expect(find.byType(CoupleActivityFeedPage), findsOneWidget);

      await tester.tap(find.byKey(const Key('co_manage_nav_triage')));
      await _pumpFrames(tester, 300);
      expect(find.byType(CoupleMatchTriagePage), findsOneWidget);

      // 5) 冷启动快照持久化与原生 Keystore 主密钥恢复
      expect(
        initiator.verifySafetyEmblems(
          initiator.space.safetyEmblems.map((e) => e.code).toList(),
        ),
        isTrue,
      );
      initiator.rememberTransportMeta(<String, dynamic>{
        'kind': 'lan',
        'host': '192.168.31.99',
        'port': 48712,
        'password': 'must_not_be_persisted',
      });
      final flushed = await initiator.flushChanges();
      expect(flushed, isTrue);
      expect(savedSpaceSnapshotJson, isNotNull);
      expect(savedSpaceSnapshotJson!, isNot(contains('must_not_be_persisted')));

      final restoredStore = CoupleSpaceStore(
        enableDiskPersistence: true,
        nowMsProvider: () => nowMs + 5000,
      );
      addTearDown(restoredStore.dispose);
      final loaded = await restoredStore.load();
      expect(loaded, isTrue);
      expect(restoredStore.isPaired, isTrue);
      expect(restoredStore.space.spaceId, initiator.space.spaceId);
      expect(restoredStore.space.safetyVerified, isTrue);
      expect(restoredStore.space.partner?.displayName, '陈屿');
      expect(restoredStore.savedTransportMeta['host'], '192.168.31.99');
      expect(restoredStore.savedTransportMeta.containsKey('password'), isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('Group 5 · sync://blob/ 路径解析、共同回收站救回与挑图淘汰真回写本地库', () {
    test('PhotoImageProviders 精准注册与解析 sync://blob/ 缩略图/原图，并触发缺失补拉钩子', () {
      final thumbPath = _writeTempPng(tempDir, 'sync_blob_thumb.png');
      final origPath = _writeTempPng(tempDir, 'sync_blob_orig.png');
      const key = 'deadbeef_v111_blob';
      const virtualUri = '${PhotoImageProviders.syncBlobScheme}$key';

      final requestedKeys = <String>[];
      PhotoImageProviders.onMissingSyncBlobRequested = requestedKeys.add;

      // 尚未落盘时返回原 URI 并通知按需补拉
      expect(PhotoImageProviders.extractSyncBlobKey(virtualUri), key);
      expect(PhotoImageProviders.resolveEffectivePath(virtualUri), virtualUri);
      expect(
        PhotoImageProviders.resolveBase(virtualUri),
        isA<FirstFrameImageProvider>(),
      );
      PhotoImageProviders.notifyMissingSyncBlob(virtualUri);
      expect(requestedKeys, <String>[key]);

      // 注册缩略图后优先解析至本地缩略图路径
      final revBefore = PhotoImageProviders.syncBlobRevision.value;
      PhotoImageProviders.registerSyncBlobFile(key, thumbPath, isOriginal: false);
      expect(PhotoImageProviders.syncBlobRevision.value, revBefore + 1);
      expect(
        PhotoImageProviders.resolveEffectivePath(virtualUri, preferOriginal: false),
        thumbPath,
      );

      // 注册原图后：preferOriginal=true 解析原图，preferOriginal=false 优先缩略图
      PhotoImageProviders.registerSyncBlobFile(key, origPath, isOriginal: true);
      expect(
        PhotoImageProviders.resolveEffectivePath(virtualUri, preferOriginal: true),
        origPath,
      );
      expect(
        PhotoImageProviders.resolveEffectivePath(virtualUri, preferOriginal: false),
        thumbPath,
      );
    });

    testWidgets('共同回收站救回并设挚爱锁、彻底删除与双人挑图淘汰全部真回写本地 AlbumLibraryStore', (
      tester,
    ) async {
      await _setSurface(tester, _kTabletLandscape);
      final img1 = _writeTempPng(tempDir, 'g5_bridge_1.png');
      final img2 = _writeTempPng(tempDir, 'g5_bridge_2.png');
      final img3 = _writeTempPng(tempDir, 'g5_bridge_3.png');

      final pair = await _createPairedStores();
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      final rit = RitualsStore();
      await lib.load();
      await mem.load();
      await rit.load();
      final bridge = CoupleLibraryBridge(
        libraryStore: lib,
        coupleSpaceStore: pair.me,
        interactionStore: mem,
        ritualsStore: rit,
      );
      addTearDown(() {
        bridge.dispose();
        pair.me.dispose();
        pair.partner.dispose();
        lib.dispose();
        mem.dispose();
        rit.dispose();
      });

      final album = lib.createAlbum(
        title: '双人共管闭环测试册',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _makePhoto(id: 'cl_p1', path: img1, caption: '日出云海', sha256: 'sha_cl_1'),
          _makePhoto(id: 'cl_p2', path: img2, caption: '路边虚焦', sha256: 'sha_cl_2'),
          _makePhoto(id: 'cl_p3', path: img3, caption: '误删海滩', sha256: 'sha_cl_3'),
        ],
      );
      await bridge.flushPendingBridgeTasks();
      await pair.me.syncNow();
      await pair.partner.syncNow();

      // 1) 软删 cl_p3 至共同回收站（验证本地库移除且进入本地回收站）
      final delRes = await bridge.requestDeletePhotoWithGuard(
        albumId: album.albumId,
        photoId: 'cl_p3',
      );
      expect(delRes.deleted, isTrue);
      expect(
        lib.albumById(album.albumId)!.photos.any((p) => p.id == 'cl_p3'),
        isFalse,
      );
      expect(lib.trashItems.any((t) => t.photo?.id == 'cl_p3'), isTrue);

      // 打开 CoupleActivityFeedPage（接线 bridge）点「一键救回并设挚爱保护锁」-> 真回写本地库！
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: CoupleActivityFeedPage(
            store: pair.me,
            theme: _testTheme(),
            bridge: bridge,
          ),
        ),
      );
      await _pumpFrames(tester, 300);

      await tester.tap(find.byKey(const Key('safety_tab_shared_trash')));
      await _pumpFrames(tester, 250);
      expect(find.byKey(const Key('shared_trash_item_cl_p3')), findsOneWidget);

      await tester.tap(find.byKey(const Key('trash_rescue_lock_cl_p3')));
      await _pumpFrames(tester, 350);

      expect(
        lib.albumById(album.albumId)!.photos.any((p) => p.id == 'cl_p3'),
        isTrue,
        reason: '共同回收站一键救回必须真实还原至本地 AlbumLibraryStore',
      );
      expect(lib.trashItems.any((t) => t.photo?.id == 'cl_p3'), isFalse);
      expect(
        pair.me.mergeEngine
            .evaluateDeleteGuard(
              photoId: 'cl_p3',
              actorMemberId: pair.partner.myMemberId,
              confirmedByBoth: false,
            )
            .isAllowed,
        isFalse,
      );

      // 2) 双人默契挑图（CoupleMatchTriagePage 接线 bridge）淘汰 cl_p2 真回写本地库 + 精选建册回调
      List<String>? createdMatchedIds;
      List<String>? starredMatchedIds;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: CoupleMatchTriagePage(
            store: pair.me,
            theme: _testTheme(),
            bridge: bridge,
            albumId: album.albumId,
            albumTitle: album.title,
            candidatePhotoIds: const <String>['cl_p1', 'cl_p2'],
            onCreateMatchedAlbum: (ids) async => createdMatchedIds = ids,
            onStarMatchedPhotos: (ids) async => starredMatchedIds = ids,
          ),
        ),
      );
      await _pumpFrames(tester, 300);

      await tester.tap(find.byKey(const Key('triage_start_session_btn')));
      await _pumpFrames(tester, 250);
      final sessionId = pair.me.mergeEngine.coTriageSessions.keys.first;
      await pair.me.syncNow();
      await pair.partner.syncNow();
      await pair.partner.castCoTriageVote(
        sessionId: sessionId,
        photoId: 'cl_p1',
        vote: CoTriageVote.superLike,
        albumId: album.albumId,
      );
      await pair.partner.castCoTriageVote(
        sessionId: sessionId,
        photoId: 'cl_p2',
        vote: CoTriageVote.discard,
        albumId: album.albumId,
      );
      await pair.partner.syncNow();
      await pair.me.syncNow();
      await _pumpFrames(tester, 200);

      // 本机依次投：cl_p1 超爱（默契一致），cl_p2 舍弃（双方一致淘汰）
      final triageSemantics = tester.widget<Semantics>(find.byWidgetPredicate(
        (w) => w is Semantics && (w.properties.label?.startsWith('挑选照片，第') ?? false),
      ));
      final action = triageSemantics.properties.customSemanticsActions!.entries.singleWhere(
        (entry) => entry.key.label == '特别喜欢',
      );
      final semanticsHandle = tester.ensureSemantics();
      tester.semantics.customAction(find.semantics.byLabel(RegExp('挑选照片，第')), action.key);
      semanticsHandle.dispose();
      await _pumpFrames(tester, 200);
      await tester.drag(
        find.byKey(const Key('triage_swipe_card')),
        const Offset(-200, 0),
      );
      await _pumpFrames(tester, 350);

      expect(find.byKey(const Key('triage_reveal_report')), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const Key('triage_create_matched_album_btn')),
      );
      await tester.tap(find.byKey(const Key('triage_create_matched_album_btn')));
      await _pumpFrames(tester, 200);
      expect(createdMatchedIds, <String>['cl_p1']);

      await tester.ensureVisible(
        find.byKey(const Key('triage_star_matched_btn')),
      );
      await tester.tap(find.byKey(const Key('triage_star_matched_btn')));
      await _pumpFrames(tester, 200);
      expect(starredMatchedIds, <String>['cl_p1']);

      final trashEliminatedBtn = find.byKey(
        const Key('triage_trash_eliminated_btn'),
      );
      await tester.ensureVisible(trashEliminatedBtn);
      await tester.tap(trashEliminatedBtn);
      await _pumpFrames(tester, 350);

      // 断言 cl_p2 真实从本地相册移入本地回收站 + 共同回收站
      expect(
        lib.albumById(album.albumId)!.photos.any((p) => p.id == 'cl_p2'),
        isFalse,
        reason: '挑图一致淘汰必须真实从本地 AlbumLibraryStore 移除',
      );
      expect(lib.trashItems.any((t) => t.photo?.id == 'cl_p2'), isTrue);
      expect(pair.me.mergeEngine.photos['cl_p2']?.isTrashed, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });
}
