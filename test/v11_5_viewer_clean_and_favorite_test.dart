import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/ink_spread_photo_frame.dart';
import 'package:couple_photo_prototype/widgets/viewer_filmstrip_scrubber.dart';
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
const EventChannel _soundEventsChannel = EventChannel(
  'couple_photo_prototype/sound_events',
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
const MethodChannel _motionPlayerChannel = MethodChannel(
  'couple_photo_prototype/motion_player',
);
const EventChannel _motionPlayerEventsChannel = EventChannel(
  'couple_photo_prototype/motion_player_events',
);
const EventChannel _tiltChannel = EventChannel(
  'couple_photo_prototype/tilt',
);

Future<File> _writePng(
  Directory dir,
  String name, {
  int width = 180,
  int height = 240,
  Color color = const Color(0xFF5D84A6),
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(color, BlendMode.src);
  final image = await recorder.endRecording().toImage(width, height);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
  return file;
}

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#35516B',
      secondaryHex: '#4E6B84',
      highlightHex: '#B9CEE0',
      isLight: true,
    );

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  await tester.pump();
  const int step = 40;
  final int count = (totalMs / step).ceil();
  for (int i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

void _installMockChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_storageChannel, (call) async {
    return call.method == 'read' ? null : true;
  });
  messenger.setMockMethodCallHandler(_mediaChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_soundChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_ritualsChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_systemUxChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_syncChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_motionPlayerChannel, (_) async => true);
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
    _soundEventsChannel,
    MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
  );
  messenger.setMockStreamHandler(
    _motionPlayerEventsChannel,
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
  messenger.setMockMethodCallHandler(_motionPlayerChannel, null);
  messenger.setMockMethodCallHandler(_vaultChannel, null);
  messenger.setMockStreamHandler(_soundEventsChannel, null);
  messenger.setMockStreamHandler(_motionPlayerEventsChannel, null);
  messenger.setMockStreamHandler(_tiltChannel, null);
}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner, MockSyncRelayHub hub})>
_createPairedStores({bool connectTransport = false}) async {
  var nowMs = 1765000000000;
  int nextNow() => nowMs += 1000;
  final me = CoupleSpaceStore(
    initialMemberId: 'mem_me',
    initialDeviceId: 'dev_me_phone',
    initialDisplayName: '小满',
    initialDeviceName: '小满的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_ta',
    initialDeviceId: 'dev_ta_tablet',
    initialDisplayName: '阿泽',
    initialDeviceName: '阿泽的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );
  final invite = await me.createWaxPairingInvite(spaceName: '海风双人空间');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '阿泽');
  me.completePairingWithPartner(
    partnerMemberId: partner.myMemberId,
    partnerDisplayName: '阿泽',
    partnerDeviceId: partner.myDeviceId,
    partnerPublicKeyB64: partner.myPublicKeyB64,
    partnerDeviceName: '阿泽的平板',
    partnerFormFactor: DeviceFormFactor.tablet,
  );
  final hub = MockSyncRelayHub(nowMsProvider: nextNow);
  if (connectTransport) {
    await me.connectTransport(hub.attachDevice(deviceId: me.myDeviceId));
    await partner.connectTransport(
      hub.attachDevice(deviceId: partner.myDeviceId),
    );
  }
  return (me: me, partner: partner, hub: hub);
}

Future<List<FlutterErrorDetails>> _captureFlutterErrors(
  Future<void> Function() body,
) async {
  final prev = FlutterError.onError;
  final captured = <FlutterErrorDetails>[];
  FlutterError.onError = captured.add;
  try {
    await body();
  } finally {
    FlutterError.onError = prev;
  }
  return captured;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String imgA;
  late String imgB;
  late String imgC;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v11_5_viewer_clean_');
    imgA = (await _writePng(
      tempDir,
      'a.png',
      color: const Color(0xFF6B93B4),
    )).path;
    imgB = (await _writePng(
      tempDir,
      'b.png',
      color: const Color(0xFFC87D4E),
    )).path;
    imgC = (await _writePng(
      tempDir,
      'c.png',
      width: 240,
      height: 160,
      color: const Color(0xFF6F8F77),
    )).path;
  });

  tearDownAll(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  setUp(() {
    _installMockChannels();
    InkSpreadPhotoFrame.resetShaderCacheForTesting();
    PhotoPaletteExtractor.clearCache();
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
  });

  tearDown(() {
    GlassToast.dismiss();
    _clearMockChannels();
  });

  group('1. 看图页 5 刀极净布局、零物理重叠与三端自适应', () {
    testWidgets('手机竖屏同屏多图：顶栏与同屏条 0 重叠、腰部 0 贴批注浮钮、底部流式 Column 0 重叠且移除 ✨ N', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactions = MemoryInteractionStore();
      final vaultStore = VaultStore(service: VaultService(channel: _vaultChannel));
      final paired = await _createPairedStores(connectTransport: false);
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
        vaultStore.dispose();
        interactions.dispose();
        library.dispose();
      });

      final p1 = PhotoItem(
        id: 'clean_p1',
        assetPath: imgA,
        timeLabel: '20:54',
        caption: '此刻的光影碎片',
        location: '此刻所在 · 日常记录',
        aspectHint: 'portrait',
        initialHearts: 1,
      );
      final p2 = PhotoItem(
        id: 'clean_p2',
        assetPath: imgB,
        timeLabel: '21:10',
        caption: '晚风轻拂',
        location: '海滨栈道',
        aspectHint: 'portrait',
      );
      final album = AlbumModel(
        albumId: 'alb_clean',
        title: '晚风影集',
        date: '2026.05.20',
        subtitle: '散步',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: p1.id,
        closingLine: '晚安',
        photos: <PhotoItem>[p1, p2],
      );
      await library.load(initialSeedAlbum: album);
      await interactions.load();
      interactions.markFlipDiscovered();

      final errors = await _captureFlutterErrors(() async {
        await tester.pumpWidget(
          VaultScope(
            notifier: vaultStore,
            child: MaterialApp(
              theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
              home: PhotoViewerPage(
                entries: <LibraryPhotoEntry>[
                  LibraryPhotoEntry(album: album, photo: p1),
                  LibraryPhotoEntry(album: album, photo: p2),
                ],
                initialIndex: 0,
                interactionStore: interactions,
                libraryStore: library,
                thumbnailProviders: const <String, ImageProvider>{},
                coupleSpaceStore: paired.me,
                initialCoViewing: true,
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        // 1) 顶栏方向锁与同屏条物理 0 重叠
        final topBarRect = tester.getRect(
          find.byKey(const Key('viewer_top_overlay_bar')),
        );
        final lockRect = tester.getRect(
          find.byKey(const Key('viewer_orientation_lock_pill')),
        );
        final coViewTopRect = tester.getRect(
          find.byKey(const Key('co_view_top_breath_bar')),
        );
        expect(lockRect.bottom, lessThanOrEqualTo(topBarRect.bottom + 1.0));
        expect(
          topBarRect.bottom,
          lessThanOrEqualTo(coViewTopRect.top + 0.5),
          reason: '顶栏与同屏细条绝不可发生重叠',
        );
        expect(
          lockRect.overlaps(coViewTopRect),
          isFalse,
          reason: '方向锁按钮绝不可与同屏条重叠',
        );

        // 2) 未连上对端时显示琥珀待连文案，绝不虚报 (2 端)
        expect(find.text('等待伴侣连线…'), findsOneWidget);
        expect(find.textContaining('2 端'), findsNothing);

        // 3) 画面腰部 0 常驻悬空「贴批注」浮动按钮；「轻点发涟漪」冗余前缀与「✨ 1」均已彻底移除
        expect(find.text('贴批注'), findsNothing);
        expect(find.text('轻点发涟漪'), findsNothing);
        expect(find.byIcon(Icons.auto_awesome), findsNothing);
        expect(find.text('未收藏'), findsNothing);

        // 4) 底部统一流式 Column：涟漪条、36dp 胶片条、单卡玻璃信息岛物理 0 重叠
        final microDockRect = tester.getRect(
          find.byKey(const Key('co_view_micro_reaction_bar')),
        );
        final filmstripRect = tester.getRect(
          find.byKey(const Key('viewer_filmstrip_scrubber')),
        );
        final bottomBarRect = tester.getRect(
          find.byKey(const Key('viewer_bottom_overlay_bar')),
        );
        expect(microDockRect.height, lessThanOrEqualTo(36.0));
        expect(filmstripRect.height, closeTo(ViewerFilmstripScrubber.stripHeight, 1.0));
        expect(ViewerFilmstripScrubber.stripHeight, 36.0);
        expect(microDockRect.bottom, lessThanOrEqualTo(filmstripRect.top + 0.5));
        expect(filmstripRect.bottom, lessThanOrEqualTo(bottomBarRect.top + 0.5));
        expect(find.byKey(const Key('viewer_flip_edge_handle')), findsOneWidget);
        expect(find.bySemanticsLabel('上滑翻面查看悄悄话'), findsOneWidget);

        // 5) 顶部同屏钮 & 底部红心钮均存在且可点击
        expect(
          find.byKey(const Key('viewer_toggle_coview_btn')).hitTestable(),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('viewer_dual_favorite_heart_btn')).hitTestable(),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });

      expect(errors, isEmpty, reason: '手机竖屏同屏看图页不得产生布局异常: $errors');
    });

    testWidgets('平板横屏 1280x800 对开同屏态：涟漪并入顶条同行、红心迁至右侧侧栏顶栏；手机矮横屏 844x390 隐藏胶片与副标', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactions = MemoryInteractionStore();
      final vaultStore = VaultStore(service: VaultService(channel: _vaultChannel));
      final paired = await _createPairedStores(connectTransport: true);
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
        vaultStore.dispose();
        interactions.dispose();
        library.dispose();
      });

      final p1 = PhotoItem(
        id: 'wide_clean_1',
        assetPath: imgA,
        timeLabel: '14:48',
        caption: '冰块撞进玻璃杯',
        location: '礁石边木桌小店',
        aspectHint: 'portrait',
      );
      final p2 = PhotoItem(
        id: 'wide_clean_2',
        assetPath: imgB,
        timeLabel: '15:20',
        caption: '海面碎金',
        location: '环海东路',
        aspectHint: 'landscape',
      );
      final album = AlbumModel(
        albumId: 'alb_wide_clean',
        title: '夏日海边',
        date: '2026.07.18',
        subtitle: '礁石小店',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: p1.id,
        closingLine: '见海',
        photos: <PhotoItem>[p1, p2],
      );
      await library.load(initialSeedAlbum: album);
      await interactions.load();
      interactions.markFlipDiscovered();

      // A. 平板横屏 1280x800 对开同屏态
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      final tabletErrors = await _captureFlutterErrors(() async {
        await tester.pumpWidget(
          VaultScope(
            notifier: vaultStore,
            child: MaterialApp(
              theme: AppTheme.buildTheme(pack: GalleryThemePack.eveningCinema),
              home: PhotoViewerPage(
                entries: <LibraryPhotoEntry>[
                  LibraryPhotoEntry(album: album, photo: p1),
                  LibraryPhotoEntry(album: album, photo: p2),
                ],
                initialIndex: 0,
                interactionStore: interactions,
                libraryStore: library,
                thumbnailProviders: const <String, ImageProvider>{},
                coupleSpaceStore: paired.me,
                initialCoViewing: true,
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 400);

        final coViewTopRect = tester.getRect(
          find.byKey(const Key('co_view_top_breath_bar')),
        );
        final microBarRect = tester.getRect(
          find.byKey(const Key('co_view_micro_reaction_bar')),
        );
        final heartRect = tester.getRect(
          find.byKey(const Key('viewer_dual_favorite_heart_btn')),
        );
        final sidePanelRect = tester.getRect(
          find.byKey(const Key('viewer_wide_spread_side_panel')),
        );

        // 涟漪条直接并入顶部同屏细条同行（不再堆积在照片底部！）
        expect(microBarRect.top, lessThan(140.0));
        expect(microBarRect.center.dy, closeTo(coViewTopRect.center.dy, 6.0));
        // 红心收藏位于右侧侧栏顶栏内
        expect(heartRect.left, greaterThanOrEqualTo(sidePanelRect.left));
        expect(heartRect.top, lessThan(80.0));
        // 左侧照片区底部只有轻胶片条，无手机底卡
        expect(find.byKey(const Key('viewer_bottom_overlay_bar')), findsNothing);
        expect(find.byKey(const Key('viewer_filmstrip_scrubber')), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
      expect(tabletErrors, isEmpty, reason: '平板横屏对开同屏不得异常: $tabletErrors');

      // B. 手机矮横屏 844x390：隐藏胶片条与副标题行，保持 >70% 净空
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      final compactErrors = await _captureFlutterErrors(() async {
        await tester.pumpWidget(
          VaultScope(
            notifier: vaultStore,
            child: MaterialApp(
              theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
              home: PhotoViewerPage(
                entries: <LibraryPhotoEntry>[
                  LibraryPhotoEntry(album: album, photo: p1),
                  LibraryPhotoEntry(album: album, photo: p2),
                ],
                initialIndex: 0,
                interactionStore: interactions,
                libraryStore: library,
                thumbnailProviders: const <String, ImageProvider>{},
                coupleSpaceStore: paired.me,
                initialCoViewing: true,
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        expect(find.byKey(const Key('viewer_filmstrip_scrubber')), findsNothing);
        expect(find.text('礁石边木桌小店'), findsNothing);
        final bottomRect = tester.getRect(
          find.byKey(const Key('viewer_bottom_overlay_bar')),
        );
        expect(bottomRect.height, lessThanOrEqualTo(60.0));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
      expect(compactErrors, isEmpty, reason: '手机矮横屏不得溢出: $compactErrors');
    });
  });

  group('2. 唯一实心红心二态收藏（单人 / 双人 0 延迟切换）与极净手势契约', () {
    testWidgets('单人与双人配对态收藏红心 0 延迟秒变（含未入同步表旧图），静态图长按不加光尘，单击留白仅切纯净模式不闪退', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactions = MemoryInteractionStore();
      final vaultStore = VaultStore(service: VaultService(channel: _vaultChannel));
      final paired = await _createPairedStores(connectTransport: false);
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
        vaultStore.dispose();
        interactions.dispose();
        library.dispose();
      });

      final legacyPhoto = PhotoItem(
        id: 'legacy_unregistered_photo',
        assetPath: imgA,
        timeLabel: '18:00',
        caption: '配对前的旧相片',
        aspectHint: 'landscape',
      );
      final album = AlbumModel(
        albumId: 'alb_fav',
        title: '红心收藏',
        date: '2026.04.01',
        subtitle: '测试',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: legacyPhoto.id,
        closingLine: '结束',
        photos: <PhotoItem>[legacyPhoto],
      );
      await library.load(initialSeedAlbum: album);
      await interactions.load();
      interactions.markFlipDiscovered();

      // 1) 单人未配对态：红心按钮同样可见且点击 0 延迟切换本地持久化收藏
      await tester.pumpWidget(
        VaultScope(
          notifier: vaultStore,
          child: MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: PhotoViewerPage(
              entries: <LibraryPhotoEntry>[
                LibraryPhotoEntry(album: album, photo: legacyPhoto),
              ],
              initialIndex: 0,
              interactionStore: interactions,
              libraryStore: library,
              thumbnailProviders: const <String, ImageProvider>{},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 300);

      final heartBtn = find.byKey(const Key('viewer_dual_favorite_heart_btn'));
      expect(heartBtn, findsOneWidget);
      expect(interactions.isFavorite(legacyPhoto.id), isFalse);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);

      await tester.tap(heartBtn);
      await _pumpFrames(tester, 200);
      expect(interactions.isFavorite(legacyPhoto.id), isTrue);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);

      // 再点取消收藏（二态开关，绝不无限累加）
      await tester.tap(heartBtn);
      await _pumpFrames(tester, 200);
      expect(interactions.isFavorite(legacyPhoto.id), isFalse);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);

      // 2) 极净手势契约：静态图长按不触发魔杖光尘过载
      final heartsBeforeLongPress = interactions.extraHeartsFor(legacyPhoto.id);
      await tester.longPressAt(const Offset(195, 422));
      await _pumpFrames(tester, 260);
      expect(interactions.extraHeartsFor(legacyPhoto.id), heartsBeforeLongPress);

      // 3) 极净手势契约：单击照片上方留白区仅切纯净模式，绝不退出看图页（等待超过 300ms 双击窗口结算）
      await tester.tapAt(const Offset(195, 110));
      await _pumpFrames(tester, 450);
      expect(find.byType(PhotoViewerPage), findsOneWidget);
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsNothing);

      // 再次单击恢复非纯净态
      await tester.tapAt(const Offset(195, 110));
      await _pumpFrames(tester, 450);
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsOneWidget);

      // 4) 双人配对态（旧图尚未入 _mergeEngine.photos）：点击红心 0 延迟秒变已收藏并同步写入双心
      await tester.pumpWidget(
        VaultScope(
          notifier: vaultStore,
          child: MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: PhotoViewerPage(
              entries: <LibraryPhotoEntry>[
                LibraryPhotoEntry(album: album, photo: legacyPhoto),
              ],
              initialIndex: 0,
              interactionStore: interactions,
              libraryStore: library,
              thumbnailProviders: const <String, ImageProvider>{},
              coupleSpaceStore: paired.me,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 300);

      await tester.tap(heartBtn);
      await _pumpFrames(tester, 260);
      expect(interactions.isFavorite(legacyPhoto.id), isTrue);
      expect(paired.me.dualHeartStateOf(legacyPhoto.id).includesMine, isTrue);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('同屏发涟漪与贴批注显式消费点击不透传底层切纯净态，且贴完批注自动退回普通态', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactions = MemoryInteractionStore();
      final vaultStore = VaultStore(service: VaultService(channel: _vaultChannel));
      final paired = await _createPairedStores(connectTransport: true);
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
        vaultStore.dispose();
        interactions.dispose();
        library.dispose();
      });

      final p1 = PhotoItem(
        id: 'gesture_p1',
        assetPath: imgA,
        timeLabel: '16:20',
        caption: '落日海岸',
        aspectHint: 'portrait',
      );
      final album = AlbumModel(
        albumId: 'alb_gesture',
        title: '手势契约',
        date: '2026.05.20',
        subtitle: '海风',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: p1.id,
        closingLine: '完',
        photos: <PhotoItem>[p1],
      );
      await library.load(initialSeedAlbum: album);
      await interactions.load();
      interactions.markFlipDiscovered();

      await tester.pumpWidget(
        VaultScope(
          notifier: vaultStore,
          child: MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: PhotoViewerPage(
              entries: <LibraryPhotoEntry>[
                LibraryPhotoEntry(album: album, photo: p1),
              ],
              initialIndex: 0,
              interactionStore: interactions,
              libraryStore: library,
              thumbnailProviders: const <String, ImageProvider>{},
              coupleSpaceStore: paired.me,
              initialCoViewing: true,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 360);

      // 1) 同屏开启态轻点照片中央：发射涟漪并显式消费点击，顶栏与同屏条必须仍保持可见（绝不切纯净态）
      await tester.tapAt(const Offset(195, 420));
      await _pumpFrames(tester, 450);
      expect(paired.me.coViewState?.activeRipples ?? const [], isNotEmpty);
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsOneWidget);
      expect(find.byKey(const Key('co_view_top_breath_bar')), findsOneWidget);

      // 2) 通过右上角 … 轻菜单开启「贴角落微光批注」
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 320);
      await tester.tap(find.byKey(const Key('viewer_pin_note_tile')));
      await _pumpFrames(tester, 260);
      expect(find.byKey(const Key('pin_note_active_banner')), findsOneWidget);

      // 激活态轻点照片中央：弹批注创建面板，绝不切纯净态
      await tester.tapAt(const Offset(195, 420));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('pin_note_create_sheet')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('pin_note_text_field')),
        '这里光线好温柔',
      );
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.byKey(const Key('pin_note_submit_btn')));
      await _pumpFrames(tester, 360);

      // 贴完一条自动退出贴批注模式，且批注圆点与文案留在画面上，顶栏依然可见
      expect(find.byKey(const Key('pin_note_active_banner')), findsNothing);
      expect(find.text('这里光线好温柔'), findsOneWidget);
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('3. 同屏 Follower 体验：自动跨相册定位 & 未同步照片温和进度提示', () {
    testWidgets('伴侣已在另一本相册开启同屏时，本机以 Follower 加入并自动跨相册跟随；未同步完则先提示待落盘后自动跳入', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactions = MemoryInteractionStore();
      final vaultStore = VaultStore(service: VaultService(channel: _vaultChannel));
      final paired = await _createPairedStores(connectTransport: true);
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
        vaultStore.dispose();
        interactions.dispose();
        library.dispose();
      });

      final pA = PhotoItem(
        id: 'albA_p1',
        assetPath: imgA,
        timeLabel: '10:00',
        caption: '相册A照片',
        aspectHint: 'portrait',
      );
      final pB = PhotoItem(
        id: 'albB_p1',
        assetPath: imgB,
        timeLabel: '15:30',
        caption: '相册B伴侣正在看',
        aspectHint: 'portrait',
      );
      final albumA = AlbumModel(
        albumId: 'alb_A',
        title: '相册A',
        date: '2026.05.01',
        subtitle: 'A',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: pA.id,
        closingLine: 'A',
        photos: <PhotoItem>[pA],
      );
      await library.load(initialSeedAlbum: albumA);
      final albumB = library.createAlbum(
        title: '相册B',
        initialPhotos: <PhotoItem>[pB],
      );
      await interactions.load();
      interactions.markFlipDiscovered();

      // 1) 伴侣先在相册 B 广播同屏
      await paired.partner.broadcastCoViewState(
        sessionId: 'cv_partner_session',
        activeAlbumId: albumB.albumId,
        activePhotoId: pB.id,
        isFollowing: true,
      );
      await _pumpFrames(tester, 120);

      // 本机正停留在相册 A，点击顶栏同屏按钮加入 -> 自动作为 Follower 跨相册跳到相册 B 的 pB！
      await tester.pumpWidget(
        VaultScope(
          notifier: vaultStore,
          child: MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: PhotoViewerPage(
              entries: <LibraryPhotoEntry>[
                LibraryPhotoEntry(album: albumA, photo: pA),
              ],
              initialIndex: 0,
              interactionStore: interactions,
              libraryStore: library,
              thumbnailProviders: const <String, ImageProvider>{},
              coupleSpaceStore: paired.me,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 300);
      expect(find.textContaining('相册A照片'), findsOneWidget);

      await tester.tap(find.byKey(const Key('viewer_toggle_coview_btn')));
      await _pumpFrames(tester, 360);

      // 不抢占 Leader（仍是伴侣主控），且已自动跨相册定位到「相册B伴侣正在看」
      expect(paired.me.coViewState?.leaderDeviceId, paired.partner.myDeviceId);
      expect(find.textContaining('相册B伴侣正在看'), findsOneWidget);
      expect(find.byKey(const Key('co_view_take_control_btn')), findsOneWidget);

      // 2) 伴侣切到一张尚未同步到本机的远端照片 -> 居中温和提示「正在同步 Ta 正在看的照片…」
      final pendingRemotePhoto = PhotoItem(
        id: 'remote_pending_p3',
        assetPath: imgC,
        timeLabel: '19:45',
        caption: '刚同步落盘的新照',
        aspectHint: 'landscape',
      );
      await paired.partner.broadcastCoViewState(
        sessionId: 'cv_partner_session',
        activeAlbumId: albumB.albumId,
        activePhotoId: pendingRemotePhoto.id,
        isFollowing: true,
      );
      await _pumpFrames(tester, 260);
      expect(find.byKey(const Key('viewer_coview_syncing_hint')), findsOneWidget);
      expect(find.text('正在同步 Ta 正在看的照片…'), findsOneWidget);

      // 模拟后台同步把照片写入本地公开相册 B -> 自动跳入该照片且同步提示消失
      library.addPhotoItemsToAlbum(albumB.albumId, <PhotoItem>[
        pendingRemotePhoto,
      ]);
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('viewer_coview_syncing_hint')), findsNothing);
      expect(find.textContaining('刚同步落盘的新照'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('4. 回忆剧场 4 项净化（暂停并入页码、平板浮钮随 HUD 隐退、跟手左右滑切图、居中大播控）', () {
    testWidgets('播放态居中大播控暂停并入页码、左右滑切图流畅、平板 HUD 隐退同步隐藏左右浮钮', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactions = MemoryInteractionStore();
      addTearDown(() {
        interactions.dispose();
        library.dispose();
      });
      await library.load();
      await interactions.load();
      final album = library.createAlbum(
        title: '剧场净化验证',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'th_clean_1',
            assetPath: imgA,
            timeLabel: '10:00',
            caption: '第一帧',
            aspectHint: 'landscape',
          ),
          PhotoItem(
            id: 'th_clean_2',
            assetPath: imgB,
            timeLabel: '11:00',
            caption: '第二帧',
            aspectHint: 'landscape',
          ),
          PhotoItem(
            id: 'th_clean_3',
            assetPath: imgC,
            timeLabel: '12:00',
            caption: '第三帧',
            aspectHint: 'landscape',
          ),
        ],
      );

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size(1024, 768)),
          child: MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: MemoryPlayerPage(
              album: album,
              store: interactions,
              libraryStore: library,
              themePack: GalleryThemePack.warmPaper,
              disableInkShaderForTesting: true,
            ),
          ),
        ),
      );
      // 跨过 1500ms 片头进入播放态
      await _pumpFrames(tester, 1750);
      expect(find.text('01 / 03'), findsOneWidget);

      // 1) 居中大「暂停/继续」播控钮出现，点按暂停 -> 状态并入页码「01 / 03 · 已暂停」，无额外压画框独立「已暂停」胶囊
      final centerBtn = find.byKey(const Key('theater_center_play_pause_btn'));
      expect(centerBtn.hitTestable(), findsOneWidget);
      await tester.tap(centerBtn);
      await _pumpFrames(tester, 200);
      expect(find.text('01 / 03 · 已暂停'), findsOneWidget);
      expect(find.text('已暂停'), findsNothing);

      // 2) 跟手左滑切到第 2 张，再右滑回第 1 张
      await tester.dragFrom(const Offset(600, 400), const Offset(-160, 0));
      await _pumpFrames(tester, 450);
      expect(find.text('02 / 03 · 已暂停'), findsOneWidget);

      await tester.dragFrom(const Offset(400, 400), const Offset(160, 0));
      await _pumpFrames(tester, 450);
      expect(find.text('01 / 03 · 已暂停'), findsOneWidget);

      // 3) 恢复播放并等 HUD 自动隐藏 -> 平板左右切图浮钮同步淡隐（navigationPillOpacity == 0.0）
      await tester.tap(centerBtn);
      await _pumpFrames(tester, 2400);
      final inkFrame = tester.widget<InkSpreadPhotoFrame>(
        find.byType(InkSpreadPhotoFrame),
      );
      expect(inkFrame.navigationPillOpacity, 0.0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('5. sync://blob/ 图片落盘后 GalleryPhotoCard 与 PhotoViewerPage 自动重绘', () {
    testWidgets('syncBlobRevision 递增并注册本地文件后，卡片与看图页自动脱离占位淡入真实图', (
      tester,
    ) async {
      const fakeSha =
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      const syncUri = 'sync://blob/$fakeSha';

      final library = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactions = MemoryInteractionStore();
      addTearDown(() {
        interactions.dispose();
        library.dispose();
      });

      final syncPhoto = PhotoItem(
        id: 'sync_photo_1',
        assetPath: syncUri,
        sha256: fakeSha,
        timeLabel: '20:00',
        caption: '远端同步照',
        aspectHint: 'portrait',
      );
      final album = AlbumModel(
        albumId: 'alb_sync',
        title: '同步相册',
        date: '2026.05.20',
        subtitle: '云端',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: syncPhoto.id,
        closingLine: '完',
        photos: <PhotoItem>[syncPhoto],
      );
      await library.load(initialSeedAlbum: album);
      await interactions.load();
      interactions.markFlipDiscovered();

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        photo: syncPhoto,
      );

      // 1) GalleryPhotoCard：未落盘先展示柔和云端等待占位，落盘后自动切换渲染真实 Image
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 160,
                height: 200,
                child: GalleryPhotoCard(
                  photo: syncPhoto,
                  provider: PhotoImageProviders.sharedGridTile(
                    syncUri,
                    logicalScreenWidth: 390,
                    devicePixelRatio: 1.0,
                    sha256: fakeSha,
                  ),
                  theme: theme,
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 160);
      expect(
        find.byKey(const ValueKey<String>('sync_blob_pending_sync_photo_1')),
        findsOneWidget,
      );

      // 模拟后台解密落盘
      PhotoImageProviders.registerSyncBlobFile(fakeSha, imgA);
      await _pumpFrames(tester, 320);
      expect(
        find.byKey(const ValueKey<String>('sync_blob_pending_sync_photo_1')),
        findsNothing,
      );
      expect(find.byType(Image), findsOneWidget);

      // 2) PhotoViewerPage：清空缓存模拟尚未落盘 -> 显示温和同步中 -> 落盘后自动重绘
      PhotoImageProviders.clearProviderCache(clearImageCache: true);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: PhotoViewerPage(
            entries: <LibraryPhotoEntry>[
              LibraryPhotoEntry(album: album, photo: syncPhoto),
            ],
            initialIndex: 0,
            interactionStore: interactions,
            libraryStore: library,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      await _pumpFrames(tester, 260);
      expect(find.text('照片暂时无法显示'), findsNothing);

      PhotoImageProviders.registerSyncBlobFile(fakeSha, imgA, isOriginal: true);
      await _pumpFrames(tester, 360);
      expect(find.text('正在同步原图…'), findsNothing);
      expect(find.text('照片暂时无法显示'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
