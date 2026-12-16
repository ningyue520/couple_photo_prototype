import 'package:flutter/rendering.dart' show RenderParagraph;
import 'dart:io';
import 'dart:math' as math;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/viewer/viewer_overlay_chrome.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/utils/photo_edit_fields.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/liquid_pullout_menu.dart';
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
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const EventChannel _motionPlayerEventChannel = EventChannel(
  'couple_photo_prototype/motion_player_events',
);
const EventChannel _tiltChannel = EventChannel(
  'couple_photo_prototype/tilt_sensor',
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

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  const int stepMs = 40;
  final int steps = (totalMs / stepMs).ceil();
  for (int i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: stepMs));
  }
}

void _installMockChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_storageChannel, (call) async {
    if (call.method == 'read') return null;
    return true;
  });
  messenger.setMockMethodCallHandler(_mediaChannel, (call) async => null);
  messenger.setMockMethodCallHandler(_hapticsChannel, (call) async => true);
  messenger.setMockMethodCallHandler(_soundChannel, (call) async => true);
  messenger.setMockMethodCallHandler(_ritualsChannel, (call) async => true);
  messenger.setMockMethodCallHandler(_systemUxChannel, (call) async => true);
  messenger.setMockMethodCallHandler(_wakelockChannel, (call) async => true);
  messenger.setMockMethodCallHandler(_syncChannel, (call) async => null);
  messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
    switch (call.method) {
      case 'getStatus':
        return <String, Object?>{
          'initialized': true,
          'unlocked': true,
          'mode': 'primary',
          'biometricSupported': false,
          'biometricEnabled': false,
          'primaryCount': 0,
          'decoyCount': 0,
          'lockoutRemainingMs': 0,
        };
      case 'listItems':
        return <Object?>[];
      default:
        return true;
    }
  });
  messenger.setMockStreamHandler(
    _motionPlayerEventChannel,
    MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
  );
  messenger.setMockStreamHandler(
    _tiltChannel,
    MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
  );
}

void _clearMockChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_storageChannel, null);
  messenger.setMockMethodCallHandler(_mediaChannel, null);
  messenger.setMockMethodCallHandler(_hapticsChannel, null);
  messenger.setMockMethodCallHandler(_soundChannel, null);
  messenger.setMockMethodCallHandler(_ritualsChannel, null);
  messenger.setMockMethodCallHandler(_systemUxChannel, null);
  messenger.setMockMethodCallHandler(_wakelockChannel, null);
  messenger.setMockMethodCallHandler(_syncChannel, null);
  messenger.setMockMethodCallHandler(_vaultChannel, null);
  messenger.setMockStreamHandler(_motionPlayerEventChannel, null);
  messenger.setMockStreamHandler(_tiltChannel, null);
}

class _ViewerFixture {
  _ViewerFixture({
    required this.tempDir,
    required this.libraryStore,
    required this.interactionStore,
    required this.ritualsStore,
    required this.vaultStore,
    required this.entries,
    this.coupleSpaceStore,
    this.partnerCoupleStore,
  });

  final Directory tempDir;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore ritualsStore;
  final VaultStore vaultStore;
  final List<LibraryPhotoEntry> entries;
  final CoupleSpaceStore? coupleSpaceStore;
  final CoupleSpaceStore? partnerCoupleStore;

  void dispose() {
    GlassToast.dismiss();
    coupleSpaceStore?.dispose();
    partnerCoupleStore?.dispose();
    ritualsStore.dispose();
    vaultStore.dispose();
    interactionStore.dispose();
    libraryStore.dispose();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }
}

Future<_ViewerFixture> _buildViewerFixture({
  GalleryThemeId themeId = GalleryThemeId.warmPaper,
  String albumTitle = '鸭川晚风 · 京都秋日行',
  bool paired = false,
}) async {
  final Directory dir = Directory.systemTemp.createTempSync(
    'v11_4_liquid_menu_',
  );
  final File photoFile = File('${dir.path}${Platform.pathSeparator}p1.png')
    ..writeAsBytesSync(_kTinyPng, flush: true);

  final PhotoItem p1 = PhotoItem(
    id: 'photo_genie_1',
    assetPath: photoFile.path,
    timeLabel: '2025.11.16',
    caption: '鸭川晚风',
    location: '京都 · 鸭川',
    weatherTag: '微风 17°C',
    aspectHint: 'portrait',
    isLightTone: !themeId.isDark,
  );
  final AlbumModel album = AlbumModel(
    albumId: 'alb_genie_1',
    title: albumTitle,
    date: '2025.11.16',
    subtitle: '落日散步',
    coupleLabel: '林深 & 阿柠',
    coverPhotoId: p1.id,
    closingLine: '一起看晚风',
    photos: <PhotoItem>[p1],
  );

  final AlbumLibraryStore libraryStore = AlbumLibraryStore(
    extractPalette: _stubPalette,
  );
  await libraryStore.load(initialSeedAlbum: album);
  libraryStore.setGalleryTheme(themeId);

  final MemoryInteractionStore interactionStore = MemoryInteractionStore();
  await interactionStore.load();

  final RitualsStore ritualsStore = RitualsStore();
  final VaultStore vaultStore = VaultStore(
    service: VaultService(channel: _vaultChannel),
  );
  await vaultStore.refreshStatus();

  CoupleSpaceStore? coupleStore;
  CoupleSpaceStore? partnerStore;
  if (paired) {
    var nowMs = 1765000000000;
    int nextNow() => nowMs += 1000;
    coupleStore = CoupleSpaceStore(
      initialMemberId: 'mem_lin',
      initialDeviceId: 'dev_lin_phone',
      initialDisplayName: '林深',
      initialDeviceName: '林深的手机',
      initialFormFactor: DeviceFormFactor.phone,
      nowMsProvider: nextNow,
    );
    partnerStore = CoupleSpaceStore(
      initialMemberId: 'mem_aning',
      initialDeviceId: 'dev_aning_tablet',
      initialDisplayName: '阿柠',
      initialDeviceName: '阿柠的平板',
      initialFormFactor: DeviceFormFactor.tablet,
      nowMsProvider: nextNow,
    );
    final invite = await coupleStore.createWaxPairingInvite(
      spaceName: '鸭川双人空间',
    );
    await partnerStore.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
    coupleStore.completePairingWithPartner(
      partnerMemberId: partnerStore.myMemberId,
      partnerDisplayName: '阿柠',
      partnerDeviceId: partnerStore.myDeviceId,
      partnerPublicKeyB64: partnerStore.myPublicKeyB64,
      partnerDeviceName: '阿柠的平板',
      partnerFormFactor: DeviceFormFactor.tablet,
    );
  }

  return _ViewerFixture(
    tempDir: dir,
    libraryStore: libraryStore,
    interactionStore: interactionStore,
    ritualsStore: ritualsStore,
    vaultStore: vaultStore,
    coupleSpaceStore: coupleStore,
    partnerCoupleStore: partnerStore,
    entries: <LibraryPhotoEntry>[LibraryPhotoEntry(album: album, photo: p1)],
  );
}

Future<List<FlutterErrorDetails>> _captureFlutterErrors(
  Future<void> Function() body,
) async {
  final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
  final oldHandler = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
  };
  try {
    await body();
  } finally {
    FlutterError.onError = oldHandler;
  }
  return errors;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(_installMockChannels);
  tearDown(() {
    GlassToast.dismiss();
    _clearMockChannels();
  });

  testWidgets('Open caption editor preserves a concurrent partner city edit', (tester) async {
    final fixture = await _buildViewerFixture();
    addTearDown(fixture.dispose);
    final entry = fixture.entries.single;
    await tester.pumpWidget(
      VaultScope(
        notifier: fixture.vaultStore,
        child: MaterialApp(
          home: PhotoViewerPage(
            entries: fixture.entries,
            initialIndex: 0,
            interactionStore: fixture.interactionStore,
            libraryStore: fixture.libraryStore,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      ),
    );
    await _pumpFrames(tester, 400);
    await tester.tap(find.byTooltip('更多操作'));
    await _pumpFrames(tester, 360);
    await tester.tap(find.text('编辑心情短句与地点'));
    await _pumpFrames(tester, 360);
    expect(find.text('编辑照片故事'), findsOneWidget);

    final initial = fixture.libraryStore.albumById(entry.album.albumId)!.photos.single;
    final peerPhoto = initial.copyWith(
      replaceCity: true,
      originalCity: captureSnapshot(initial).city,
      location: '浙江 · 杭州',
      resolvedCity: '杭州',
      resolvedProvince: '浙江',
    );
    final applied = fixture.libraryStore.applySyncedAlbumMutation(
      SyncedAlbumMutation(
        kind: SyncedAlbumMutationKind.updatePhotoFields,
        albumId: entry.album.albumId,
        photoId: initial.id,
        photoFields: photoEditDelta(initial, peerPhoto),
      ),
    );
    expect(applied, isTrue);
    await tester.enterText(find.byType(TextField).first, '新的心情');
    await tester.tap(find.text('保存'));
    await _pumpFrames(tester, 360);
    final saved = fixture.libraryStore.albumById(entry.album.albumId)!.photos.single;
    expect(saved.caption, '新的心情');
    expect(saved.location, '浙江 · 杭州');
    expect(saved.resolvedCity, '杭州');
    expect(saved.resolvedProvince, '浙江');
    expect(saved.originalCity, captureSnapshot(initial).city);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  group('1. 液态吸附轻菜单几何引擎与无缝液桥路径纯函数', () {
    test('四端与极窄屏锚定几何严格满足宽 210~248dp、高 <= min(0.62H, 420) 且不侵占对开侧板', () {
      // 手机竖屏 390x844
      final phoneGeo = computeLiquidPulloutMenuGeometry(
        screenSize: const Size(390, 844),
        safePadding: const EdgeInsets.only(top: 44, bottom: 34),
        anchorRect: const Rect.fromLTWH(340, 53, 36, 36),
      );
      expect(phoneGeo.cardWidth, inInclusiveRange(210.0, 248.0));
      expect(phoneGeo.maxCardHeight, lessThanOrEqualTo(420.0));
      expect(phoneGeo.cardRight, closeTo(376.0, 0.5));
      expect(phoneGeo.cardLeft, greaterThanOrEqualTo(12.0));
      expect(phoneGeo.opensAbove, isFalse);

      // 极窄屏 320x568
      final narrowGeo = computeLiquidPulloutMenuGeometry(
        screenSize: const Size(320, 568),
        safePadding: const EdgeInsets.only(top: 20),
        anchorRect: const Rect.fromLTWH(270, 29, 36, 36),
      );
      expect(narrowGeo.cardWidth, lessThanOrEqualTo(232.0));
      expect(narrowGeo.cardWidth, lessThanOrEqualTo(320.0 - 32.0));
      expect(narrowGeo.maxCardHeight, lessThanOrEqualTo(568.0 * 0.62 + 0.01));
      expect(narrowGeo.cardLeft, greaterThanOrEqualTo(12.0));
      expect(narrowGeo.cardRight, lessThanOrEqualTo(320.0 - 12.0));

      // 手机横屏 844x390（含左右刘海 SafeArea）
      final phoneLandGeo = computeLiquidPulloutMenuGeometry(
        screenSize: const Size(844, 390),
        safePadding: const EdgeInsets.only(left: 44, right: 44, top: 8, bottom: 21),
        anchorRect: const Rect.fromLTWH(750, 17, 36, 36),
      );
      expect(phoneLandGeo.cardWidth, inInclusiveRange(210.0, 248.0));
      expect(phoneLandGeo.maxCardHeight, lessThanOrEqualTo(390.0 * 0.62 + 0.01));
      expect(phoneLandGeo.cardRight, lessThanOrEqualTo(844.0 - 44.0 - 12.0));

      // 平板横屏对开态 1280x800（右侧明信片侧板 372dp，左侧主舞台宽 908dp）
      final spreadGeo = computeLiquidPulloutMenuGeometry(
        screenSize: const Size(1280, 800),
        safePadding: const EdgeInsets.only(top: 24),
        anchorRect: const Rect.fromLTWH(908 - 14 - 36, 33, 36, 36),
      );
      expect(spreadGeo.cardWidth, inInclusiveRange(210.0, 248.0));
      expect(spreadGeo.cardRight, lessThanOrEqualTo(908.0));
      expect(spreadGeo.maxCardHeight, lessThanOrEqualTo(420.0));

      // 锚点靠近底部时自动向上翻转展开，避免裁切
      final bottomAnchorGeo = computeLiquidPulloutMenuGeometry(
        screenSize: const Size(390, 844),
        safePadding: const EdgeInsets.only(top: 44, bottom: 34),
        anchorRect: const Rect.fromLTWH(340, 760, 36, 36),
      );
      expect(bottomAnchorGeo.opensAbove, isTrue);
      expect(bottomAnchorGeo.cardTop, greaterThanOrEqualTo(44.0 + 12.0));
    });

    test('buildLiquidPulloutUnifiedPath 在展开/收起全进度与上下方向均生成合法路径', () {
      const Offset center = Offset(358, 71);
      const Rect cardRect = Rect.fromLTWH(144, 99, 232, 320);
      for (final double p in const <double>[0.0, 0.08, 0.35, 0.72, 1.0]) {
        final Path downPath = buildLiquidPulloutUnifiedPath(
          knobCenter: center,
          knobRadius: 18.0,
          cardRect: cardRect,
          cardRadius: 22.0,
          progress: p,
          opensAbove: false,
        );
        final Rect downBounds = downPath.getBounds();
        expect(downBounds.isEmpty, isFalse);
        expect(downBounds.width.isFinite, isTrue);
        expect(downBounds.height.isFinite, isTrue);

        final Path upPath = buildLiquidPulloutUnifiedPath(
          knobCenter: const Offset(358, 760),
          knobRadius: 18.0,
          cardRect: const Rect.fromLTWH(144, 420, 232, 310),
          cardRadius: 22.0,
          progress: p,
          opensAbove: true,
        );
        final Rect upBounds = upPath.getBounds();
        expect(upBounds.isEmpty, isFalse);
        expect(upBounds.width.isFinite, isTrue);
      }
    });
  });

  group('2. LiquidPulloutMenu 原地锚定展开、× 吸回收起、动作回调、尺寸变更安全与 reduceMotion', () {
    testWidgets('锚定展开、点击 × 与遮罩弹性吸回收起、点击动作单次回调并清理 Overlay', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final GlobalKey anchorKey = GlobalKey();
      final List<String> tapped = <String>[];
      bool isMenuOpen = false;
      late StateSetter hostSetState;

      final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: StatefulBuilder(
            builder: (context, setState) {
              hostSetState = setState;
              return Scaffold(
                body: Stack(
                  children: <Widget>[
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: ViewerTopOverlayBar(
                        visible: true,
                        isFlipped: false,
                        indexText: '01 / 04',
                        theme: theme,
                        moreButtonKey: anchorKey,
                        isMoreMenuOpen: isMenuOpen,
                        onBackTap: () {},
                        onMoreTap: () async {
                          hostSetState(() => isMenuOpen = true);
                          try {
                            await showLiquidPulloutMenu<void>(
                              context: context,
                              theme: theme,
                              anchorKey: anchorKey,
                              actions: <LiquidPulloutMenuAction>[
                                LiquidPulloutMenuAction(
                                  key: const Key('act_p1'),
                                  icon: Icons.auto_awesome_mosaic_outlined,
                                  label: '生成明信片分享',
                                  isPrimary: true,
                                  onTap: () => tapped.add('p1'),
                                ),
                                LiquidPulloutMenuAction(
                                  key: const Key('act_p2'),
                                  icon: Icons.edit_note_rounded,
                                  label: '编辑心情短句与地点',
                                  isPrimary: true,
                                  onTap: () => tapped.add('p2'),
                                ),
                                LiquidPulloutMenuAction(
                                  key: const Key('act_p3'),
                                  icon: Icons.camera_enhance_outlined,
                                  label: '以此图跨时空同框',
                                  isPrimary: true,
                                  onTap: () => tapped.add('p3'),
                                ),
                                LiquidPulloutMenuAction(
                                  key: const Key('act_p4'),
                                  icon: Icons.checklist_rounded,
                                  label: '点亮恋爱小事',
                                  isPrimary: true,
                                  onTap: () => tapped.add('p4'),
                                ),
                                LiquidPulloutMenuAction(
                                  key: const Key('act_s1'),
                                  icon: Icons.tune_rounded,
                                  label: '照片暗房参数与主色调',
                                  onTap: () => tapped.add('s1'),
                                ),
                                LiquidPulloutMenuAction(
                                  key: const Key('act_s2'),
                                  icon: Icons.delete_outline_rounded,
                                  label: '删除这张照片',
                                  isDestructive: true,
                                  onTap: () => tapped.add('s2'),
                                ),
                              ],
                            );
                          } finally {
                            hostSetState(() => isMenuOpen = false);
                          }
                        },
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();

      // 1) 点击右上角「更多操作」原地拉出液态浮卡，圆钮过渡为 ×
      expect(find.byTooltip('更多操作'), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);

      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsOneWidget);
      expect(find.byKey(const Key('liquid_pullout_menu_card')), findsOneWidget);
      expect(find.byKey(const Key('liquid_pullout_menu_divider')), findsOneWidget);
      expect(find.byKey(const Key('liquid_pullout_menu_close_btn')), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsWidgets);

      // 浮卡宽度精巧，不遮挡左侧主画面
      final Rect cardRect = tester.getRect(
        find.byKey(const Key('liquid_pullout_menu_card')),
      );
      final Rect anchorRect = tester.getRect(find.byKey(anchorKey));
      expect(cardRect.width, inInclusiveRange(210.0, 248.0));
      expect(cardRect.right, closeTo(anchorRect.right, 2.0));
      expect(cardRect.top, greaterThan(anchorRect.bottom));

      // 2) 点击右上角 × 圆钮弹性吸回关闭，顶栏恢复 more_horiz_rounded
      await tester.tap(find.byKey(const Key('liquid_pullout_menu_close_btn')));
      await _pumpFrames(tester, 320);
      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsNothing);
      expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
      expect(tapped, isEmpty);

      // 3) 再次展开 -> 点击外部遮罩安全吸回收起
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsOneWidget);
      await tester.tapAt(const Offset(40, 420));
      await _pumpFrames(tester, 320);
      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsNothing);

      // 4) 再次展开 -> 点击动作项触发回调并自动收起无残留
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);
      await tester.tap(find.byKey(const Key('act_s1')));
      await _pumpFrames(tester, 320);
      expect(tapped, <String>['s1']);
      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('屏幕旋转/尺寸变化时零崩溃安全收起，无残留 Overlay', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final GlobalKey anchorKey = GlobalKey();
      final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      );

      final errors = await _captureFlutterErrors(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.eveningCinema),
            home: Builder(
              builder: (context) => Scaffold(
                body: Align(
                  alignment: Alignment.topRight,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 16, right: 14),
                    child: GestureDetector(
                      key: anchorKey,
                      onTap: () => showLiquidPulloutMenu<void>(
                        context: context,
                        theme: theme,
                        anchorKey: anchorKey,
                        actions: <LiquidPulloutMenuAction>[
                          LiquidPulloutMenuAction(
                            icon: Icons.tune_rounded,
                            label: '暗房参数',
                            isPrimary: true,
                            onTap: () {},
                          ),
                          LiquidPulloutMenuAction(
                            icon: Icons.delete_outline_rounded,
                            label: '删除这张照片',
                            isDestructive: true,
                            onTap: () {},
                          ),
                        ],
                      ),
                      child: const SizedBox(
                        width: 36,
                        height: 36,
                        child: Icon(Icons.more_horiz_rounded),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.byKey(anchorKey));
        await _pumpFrames(tester, 320);
        expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsOneWidget);

        // 模拟旋转至横屏 844x390
        tester.view.physicalSize = const Size(844, 390);
        await _pumpFrames(tester, 360);

        expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsNothing);
      });

      expect(errors, isEmpty, reason: '旋转屏幕时不得产生任何异常: $errors');
    });

    testWidgets('reduceMotion 开启时简洁淡入淡出微缩，动作回调与关闭零异常', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final GlobalKey anchorKey = GlobalKey();
      bool fired = false;
      final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: ViewerTopOverlayBar(
                visible: true,
                isFlipped: false,
                indexText: '01 / 01',
                theme: theme,
                moreButtonKey: anchorKey,
                onBackTap: () {},
                onMoreTap: () => showLiquidPulloutMenu<void>(
                  context: context,
                  theme: theme,
                  anchorKey: anchorKey,
                  actions: <LiquidPulloutMenuAction>[
                    LiquidPulloutMenuAction(
                      key: const Key('rm_action'),
                      icon: Icons.auto_awesome_mosaic_outlined,
                      label: '生成明信片分享',
                      isPrimary: true,
                      onTap: () => fired = true,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 200);
      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsOneWidget);
      expect(find.byKey(const Key('rm_action')).hitTestable(), findsOneWidget);

      await tester.tap(find.byKey(const Key('rm_action')));
      await _pumpFrames(tester, 200);
      expect(fired, isTrue);
      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('3. PhotoViewerPage 全量既有动作 Key、晨光奶白+静夜暖炭主题与双端极端视口压测', () {
    testWidgets('已配对态全量 10 项既有动作与 Key 零丢失 + Navigator.pop 兼容 + 同屏切换闭环', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixture = await _buildViewerFixture(
        themeId: GalleryThemeId.warmPaper,
        paired: true,
      );
      addTearDown(fixture.dispose);

      await tester.pumpWidget(
        VaultScope(
          notifier: fixture.vaultStore,
          child: MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: PhotoViewerPage(
              entries: fixture.entries,
              initialIndex: 0,
              interactionStore: fixture.interactionStore,
              libraryStore: fixture.libraryStore,
              thumbnailProviders: const <String, ImageProvider>{},
              ritualsStore: fixture.ritualsStore,
              coupleSpaceStore: fixture.coupleSpaceStore,
              onRequestEditPhoto: (_, _) async {},
              onRequestMovePhoto: (_, _) async {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 点击「更多操作」Semantics 按钮原地拉出液态菜单
      expect(find.bySemanticsLabel('更多操作'), findsOneWidget);
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);

      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsOneWidget);
      expect(find.byKey(const Key('liquid_pullout_menu_divider')), findsOneWidget);

      // 核对全部既有动作与 V11.5 贴批注入口 Key 一个不少
      expect(find.text('生成明信片分享').hitTestable(), findsOneWidget);
      expect(find.text('编辑心情短句与地点').hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('viewer_time_frame_tile')).hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('viewer_light_bucket_tile')).hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('viewer_pin_note_tile')).hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('viewer_coview_toggle_tile')).hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('viewer_exif_darkroom_tile')).hitTestable(), findsOneWidget);
      expect(find.textContaining('设为「'), findsOneWidget);
      expect(find.text('移动到其他相册'), findsOneWidget);
      expect(find.byKey(const Key('viewer_move_to_vault_tile')), findsOneWidget);
      expect(find.text('删除这张照片'), findsOneWidget);
      expect(find.byKey(const Key('viewer_edit_date_city')).hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('viewer_edit_tags')).hitTestable(), findsOneWidget);

      await tester.tap(find.byKey(const Key('viewer_edit_date_city')));
      await _pumpFrames(tester, 400);
      expect(find.text('拍摄日期与城市'), findsOneWidget);
      Navigator.of(tester.element(find.text('拍摄日期与城市'))).pop();
      await _pumpFrames(tester, 320);
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);
      await tester.tap(find.byKey(const Key('viewer_edit_tags')));
      await _pumpFrames(tester, 400);
      expect(find.text('标签'), findsOneWidget);
      Navigator.of(tester.element(find.text('标签'))).pop();
      await _pumpFrames(tester, 320);
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);

      // 验证与既有回归测试一致的 Navigator.of(...).pop() 安全收起，不误关 PhotoViewerPage
      Navigator.of(tester.element(find.text('生成明信片分享'))).pop();
      await _pumpFrames(tester, 320);
      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsNothing);
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      // 再次打开并点击双人同屏切换，验证状态联动
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);
      await tester.tap(find.byKey(const Key('viewer_coview_toggle_tile')));
      await _pumpFrames(tester, 320);
      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsNothing);

      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);
      expect(find.text('退出双人同屏一起看'), findsOneWidget);

      // 收起菜单并卸载页面，验证无残留异常
      await tester.tap(find.byKey(const Key('liquid_pullout_menu_close_btn')));
      await _pumpFrames(tester, 300);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('晨光奶白与静夜暖炭主题在 320x568 @1.5x 极窄屏大字与平板横屏 1280x800 对开态零溢出', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const String longAlbumTitle =
          '京都鸭川秋日晚风极长纪念影集四十字符压测标题验证单行省略绝不溢出';

      final List<({String tag, Size size, double textScale, GalleryThemeId themeId, bool expectSpread})>
      cases = <({String tag, Size size, double textScale, GalleryThemeId themeId, bool expectSpread})>[
        (
          tag: '晨光奶白_320x568@1.5x极窄屏',
          size: const Size(320, 568),
          textScale: 1.5,
          themeId: GalleryThemeId.warmPaper,
          expectSpread: false,
        ),
        (
          tag: '静夜暖炭_320x568@1.5x极窄屏',
          size: const Size(320, 568),
          textScale: 1.5,
          themeId: GalleryThemeId.eveningCinema,
          expectSpread: false,
        ),
        (
          tag: '晨光奶白_平板横屏1280x800对开态',
          size: const Size(1280, 800),
          textScale: 1.0,
          themeId: GalleryThemeId.warmPaper,
          expectSpread: true,
        ),
        (
          tag: '静夜暖炭_平板横屏1280x800对开态',
          size: const Size(1280, 800),
          textScale: 1.0,
          themeId: GalleryThemeId.eveningCinema,
          expectSpread: true,
        ),
      ];

      for (final c in cases) {
        final errors = await _captureFlutterErrors(() async {
          tester.view.physicalSize = c.size;
          tester.view.devicePixelRatio = 1.0;

          final fixture = await _buildViewerFixture(
            themeId: c.themeId,
            albumTitle: longAlbumTitle,
            paired: true,
          );
          try {
            await tester.pumpWidget(
              VaultScope(
                notifier: fixture.vaultStore,
                child: MaterialApp(
                  theme: AppTheme.buildTheme(
                    pack: GalleryThemePack.of(c.themeId),
                  ),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      textScaler: TextScaler.linear(c.textScale),
                      padding: const EdgeInsets.only(top: 24, bottom: 16),
                    ),
                    child: child!,
                  ),
                  home: PhotoViewerPage(
                      entries: fixture.entries,
                      initialIndex: 0,
                      interactionStore: fixture.interactionStore,
                      libraryStore: fixture.libraryStore,
                      thumbnailProviders: const <String, ImageProvider>{},
                      ritualsStore: fixture.ritualsStore,
                      coupleSpaceStore: fixture.coupleSpaceStore,
                      onRequestEditPhoto: (_, _) async {},
                      onRequestMovePhoto: (_, _) async {},
                    ),
                ),
              ),
            );
            await _pumpFrames(tester, 420);

            await tester.tap(find.byTooltip('更多操作'));
            await _pumpFrames(tester, 360);

            final Finder cardFinder = find.byKey(
              const Key('liquid_pullout_menu_card'),
            );
            expect(
              cardFinder,
              findsOneWidget,
              reason: '[${c.tag}] 液态吸附轻菜单必须展开',
            );
            final editTitle = find.descendant(
              of: find.text('编辑心情短句与地点'),
              matching: find.byType(RichText),
            );
            expect(tester.renderObject<RenderParagraph>(editTitle).didExceedMaxLines, isFalse);
            expect(find.byKey(const Key('viewer_edit_date_city')).hitTestable(), findsOneWidget);
            expect(find.byKey(const Key('viewer_edit_tags')).hitTestable(), findsOneWidget);
            final Rect cardRect = tester.getRect(cardFinder);
            expect(
              cardRect.left,
              greaterThanOrEqualTo(0.0),
              reason: '[${c.tag}] 菜单左缘越界',
            );
            expect(
              cardRect.right,
              lessThanOrEqualTo(c.size.width),
              reason: '[${c.tag}] 菜单右缘越界',
            );
            expect(
              cardRect.height,
              lessThanOrEqualTo(c.size.height * 0.62 + 1.5),
              reason: '[${c.tag}] 菜单高度超过 0.62 倍屏高上限',
            );

            if (c.expectSpread) {
              final Finder sidePanelFinder = find.byKey(
                const Key('viewer_wide_spread_side_panel'),
              );
              expect(sidePanelFinder, findsOneWidget);
              final Rect sidePanelRect = tester.getRect(sidePanelFinder);
              expect(
                cardRect.right,
                lessThanOrEqualTo(sidePanelRect.left + 0.5),
                reason: '[${c.tag}] 平板横屏对开态液态菜单不得越界覆盖右侧明信片侧板',
              );
            }

            // 滚动触达底部动作项，确认大字窄屏下全部动作可达且可点击
            await tester.ensureVisible(
              find.byKey(const Key('viewer_move_to_vault_tile')),
            );
            await _pumpFrames(tester, 120);
            expect(
              find.byKey(const Key('viewer_move_to_vault_tile')).hitTestable(),
              findsOneWidget,
              reason: '[${c.tag}] 移入隐私暗室不可点击',
            );
            await tester.ensureVisible(find.text('删除这张照片'));
            await _pumpFrames(tester, 120);
            expect(
              find.text('删除这张照片').hitTestable(),
              findsOneWidget,
              reason: '[${c.tag}] 删除这张照片不可点击',
            );

            await tester.tap(find.byKey(const Key('liquid_pullout_menu_close_btn')));
            await _pumpFrames(tester, 300);
            expect(
              find.byKey(const Key('liquid_pullout_menu_overlay')),
              findsNothing,
            );

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          } finally {
            fixture.dispose();
          }
        });

        expect(
          errors,
          isEmpty,
          reason: '[${c.tag}] 产生 FlutterError/溢出: $errors',
        );
      }
    });

    testWidgets('全 6 套 GalleryThemePack 主题渲染液态轻菜单均零异常', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final GalleryThemePack pack in GalleryThemePack.all) {
        final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: pack.id,
        );
        final GlobalKey anchorKey = GlobalKey();
        final errors = await _captureFlutterErrors(() async {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.buildTheme(pack: pack),
              home: Builder(
                builder: (context) => Scaffold(
                  body: ViewerTopOverlayBar(
                    visible: true,
                    isFlipped: false,
                    indexText: '01 / 02',
                    theme: theme,
                    moreButtonKey: anchorKey,
                    onBackTap: () {},
                    onMoreTap: () => showLiquidPulloutMenu<void>(
                      context: context,
                      theme: theme,
                      anchorKey: anchorKey,
                      actions: <LiquidPulloutMenuAction>[
                        LiquidPulloutMenuAction(
                          icon: Icons.auto_awesome_mosaic_outlined,
                          label: '生成明信片分享',
                          isPrimary: true,
                          onTap: () {},
                        ),
                        LiquidPulloutMenuAction(
                          icon: Icons.tune_rounded,
                          label: '照片暗房参数与主色调',
                          onTap: () {},
                        ),
                        LiquidPulloutMenuAction(
                          icon: Icons.delete_outline_rounded,
                          label: '删除这张照片',
                          isDestructive: true,
                          onTap: () {},
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.tap(find.byTooltip('更多操作'));
          await _pumpFrames(tester, 320);
          expect(find.byKey(const Key('liquid_pullout_menu_card')), findsOneWidget);
          await tester.tap(find.byKey(const Key('liquid_pullout_menu_close_btn')));
          await _pumpFrames(tester, 260);
        });
        expect(errors, isEmpty, reason: '主题 ${pack.label} 渲染异常: $errors');
      }
    });
  });

  group('4. 照片区域自适应毛玻璃（亮图/暗图/复杂纹理/WCAG 对比度/稳态模糊）', () {
    double wcagContrast(Color fg, Color bg) {
      final double l1 = math.max(fg.computeLuminance(), bg.computeLuminance());
      final double l2 = math.min(fg.computeLuminance(), bg.computeLuminance());
      return (l1 + 0.05) / (l2 + 0.05);
    }

    test('resolveAdaptiveLiquidGlassStyle 在亮图、暗图与高对比分界图均输出真实毛玻璃且满足 WCAG AA+', () {
      final AdaptivePhotoTheme lightTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      final AdaptivePhotoTheme darkTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      );

      // 1) 浅色主题 + 雨天暗绿/深紫复杂图 -> 自动切入烟熏深色毛玻璃 + 高对比亮字与亮红
      final AdaptiveLiquidGlassStyle onDarkPhoto =
          resolveAdaptiveLiquidGlassStyle(
            theme: lightTheme,
            backdrop: const LiquidGlassBackdropMetrics(
              luminance: 0.28,
              contrastStdDev: 0.24,
              tintColor: Color(0xFF354A33),
              isSampled: true,
            ),
            blurActive: true,
          );
      expect(onDarkPhoto.useDarkGlass, isTrue);
      expect(onDarkPhoto.surfaceBaseColor.a, inInclusiveRange(0.74, 0.88));
      expect(onDarkPhoto.surfaceTopColor.a, greaterThanOrEqualTo(0.74));
      expect(onDarkPhoto.blurSigma, greaterThanOrEqualTo(20.0));
      // 哪怕最极端局部纯白透穿，前景色与合成底色对比度依然远超 WCAG AA (4.5)
      final Color worstOnWhite = Color.alphaBlend(
        onDarkPhoto.surfaceBaseColor,
        Colors.white,
      );
      final Color worstOnBlack = Color.alphaBlend(
        onDarkPhoto.surfaceBaseColor,
        Colors.black,
      );
      expect(
        wcagContrast(onDarkPhoto.textPrimary, worstOnWhite),
        greaterThanOrEqualTo(6.5),
      );
      expect(
        wcagContrast(onDarkPhoto.dangerColor, worstOnWhite),
        greaterThanOrEqualTo(4.2),
      );
      expect(
        wcagContrast(onDarkPhoto.dangerColor, worstOnBlack),
        greaterThanOrEqualTo(7.0),
      );

      // 2) 浅色主题 + 亮天空/雪景图 -> 保持柔雾乳白毛玻璃 + 深墨高对比文字
      final AdaptiveLiquidGlassStyle onBrightPhoto =
          resolveAdaptiveLiquidGlassStyle(
            theme: lightTheme,
            backdrop: const LiquidGlassBackdropMetrics(
              luminance: 0.82,
              contrastStdDev: 0.12,
              tintColor: Color(0xFFDDE7F0),
              isSampled: true,
            ),
            blurActive: true,
          );
      expect(onBrightPhoto.useDarkGlass, isFalse);
      expect(onBrightPhoto.surfaceBaseColor.a, inInclusiveRange(0.76, 0.88));
      final Color lightWorstOnBlack = Color.alphaBlend(
        onBrightPhoto.surfaceBaseColor,
        Colors.black,
      );
      expect(
        wcagContrast(onBrightPhoto.textPrimary, lightWorstOnBlack),
        greaterThanOrEqualTo(7.5),
      );
      expect(
        wcagContrast(onBrightPhoto.dangerColor, Colors.white),
        greaterThanOrEqualTo(5.0),
      );

      // 3) 高对比黑白分界线图（平板跨边场景）：blurSigma 与雾度自动加强
      final AdaptiveLiquidGlassStyle lowVariance =
          resolveAdaptiveLiquidGlassStyle(
            theme: lightTheme,
            backdrop: const LiquidGlassBackdropMetrics(
              luminance: 0.58,
              contrastStdDev: 0.04,
            ),
            blurActive: true,
          );
      final AdaptiveLiquidGlassStyle highVariance =
          resolveAdaptiveLiquidGlassStyle(
            theme: lightTheme,
            backdrop: const LiquidGlassBackdropMetrics(
              luminance: 0.58,
              contrastStdDev: 0.36,
            ),
            blurActive: true,
          );
      expect(highVariance.blurSigma, greaterThan(lowVariance.blurSigma));
      expect(
        highVariance.surfaceBaseColor.a,
        greaterThan(lowVariance.surfaceBaseColor.a),
      );

      // 4) 深色主题在亮图上仍维持深色烟熏毛玻璃并自动加浓防透底
      final AdaptiveLiquidGlassStyle darkOnBright =
          resolveAdaptiveLiquidGlassStyle(
            theme: darkTheme,
            backdrop: const LiquidGlassBackdropMetrics(
              luminance: 0.88,
              contrastStdDev: 0.18,
            ),
            blurActive: true,
          );
      expect(darkOnBright.useDarkGlass, isTrue);
      expect(
        wcagContrast(
          darkOnBright.textPrimary,
          Color.alphaBlend(darkOnBright.surfaceBaseColor, Colors.white),
        ),
        greaterThanOrEqualTo(7.5),
      );
    });

    test('LiquidGlassBackdropMetrics.fromRgba 精准区分右上暗区与亮区及混合高方差', () {
      // 构造 4x4 图：左半全白、右半全黑，仅采样右半区域应精准识别为暗区
      final Uint8List rgba = Uint8List(4 * 4 * 4);
      for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
          final int i = (y * 4 + x) * 4;
          final int v = x < 2 ? 245 : 24;
          rgba[i] = v;
          rgba[i + 1] = v;
          rgba[i + 2] = v;
          rgba[i + 3] = 255;
        }
      }
      final LiquidGlassBackdropMetrics rightRegion =
          LiquidGlassBackdropMetrics.fromRgba(
            rgba,
            width: 4,
            height: 4,
            region: const Rect.fromLTWH(0.5, 0.0, 0.5, 1.0),
          );
      expect(rightRegion.luminance, lessThan(0.15));
      expect(rightRegion.contrastStdDev, lessThan(0.05));

      final LiquidGlassBackdropMetrics fullRegion =
          LiquidGlassBackdropMetrics.fromRgba(
            rgba,
            width: 4,
            height: 4,
            region: const Rect.fromLTWH(0.0, 0.0, 1.0, 1.0),
          );
      expect(fullRegion.luminance, inInclusiveRange(0.45, 0.60));
      expect(fullRegion.contrastStdDev, greaterThan(0.35));
    });

    testWidgets('展开稳态真实挂载 BackdropFilter 且表面填充层不丢失底色不透明度', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final GlobalKey anchorKey = GlobalKey();
      final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Builder(
            builder: (context) => Scaffold(
              body: ViewerTopOverlayBar(
                visible: true,
                isFlipped: false,
                indexText: '01 / 06',
                theme: theme,
                moreButtonKey: anchorKey,
                onBackTap: () {},
                onMoreTap: () => showLiquidPulloutMenu<void>(
                  context: context,
                  theme: theme,
                  anchorKey: anchorKey,
                  backdropMetrics: const LiquidGlassBackdropMetrics(
                    luminance: 0.25,
                    contrastStdDev: 0.25,
                    tintColor: Color(0xFF2D432A),
                  ),
                  actions: <LiquidPulloutMenuAction>[
                    LiquidPulloutMenuAction(
                      icon: Icons.auto_awesome_mosaic_outlined,
                      label: '生成明信片分享',
                      isPrimary: true,
                      onTap: () {},
                    ),
                    LiquidPulloutMenuAction(
                      icon: Icons.delete_outline_rounded,
                      label: '删除这张照片',
                      isDestructive: true,
                      onTap: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 400);

      // 展开落定后必须挂载局部裁切 BackdropFilter 毛玻璃
      expect(
        find.byKey(const Key('liquid_pullout_menu_backdrop_blur')),
        findsOneWidget,
      );
      // 表面填充层仅使用合成渐变（不再混用 color + gradient 吞底色），且渐变色具备真实磨砂不透明度
      final DecoratedBox surfaceBox = tester.widget<DecoratedBox>(
        find.byKey(const Key('liquid_pullout_menu_surface_fill')),
      );
      final BoxDecoration decoration = surfaceBox.decoration as BoxDecoration;
      expect(decoration.color, isNull);
      final LinearGradient grad = decoration.gradient! as LinearGradient;
      for (final Color c in grad.colors) {
        expect(c.a, greaterThanOrEqualTo(0.72));
      }

      // 暗图自适应切换为高对比亮色文字（象牙白），非深色文字陷进暗底
      final Text titleText = tester.widget<Text>(find.text('生成明信片分享'));
      expect(titleText.style!.color!.computeLuminance(), greaterThan(0.8));

      await tester.tap(find.byKey(const Key('liquid_pullout_menu_close_btn')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('liquid_pullout_menu_overlay')), findsNothing);
    });
  });
}
