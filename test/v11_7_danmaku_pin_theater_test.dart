import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/vision_cluster_model.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/motion_moments_page.dart';
import 'package:couple_photo_prototype/pages/photo_compare_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/vision_cluster_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/co_view_danmaku_stage.dart';
import 'package:couple_photo_prototype/widgets/couple_co_view_overlay.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/ink_spread_photo_frame.dart';
import 'package:couple_photo_prototype/widgets/liquid_pullout_menu.dart';
import 'package:couple_photo_prototype/widgets/theater_bgm_sheet.dart';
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
const EventChannel _tiltChannel = EventChannel('couple_photo_prototype/tilt');

Future<File> _writeTestPng(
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
      isLight: false,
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
_createPairedStores({bool connectTransport = true}) async {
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
  final invite = await me.createWaxPairingInvite(spaceName: '秋风双人空间');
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

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v11_7_danmaku_pin_theater_');
    imgA = (await _writeTestPng(
      tempDir,
      'a.png',
      color: const Color(0xFF6B93B4),
    )).path;
    imgB = (await _writeTestPng(
      tempDir,
      'b.png',
      color: const Color(0xFFC87D4E),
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
  });

  tearDown(() {
    GlassToast.dismiss();
    _clearMockChannels();
  });

  group('1. 图二根治：单人本地贴角落批注主区直达、无坐标黑话、无下划线与轻菜单底部渐隐', () {
    testWidgets('单人未配对态主区直见「贴角落批注」、贴完显徽标 1 条且 0 外联、弹窗无浮点坐标与下划线', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactions = MemoryInteractionStore();
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      // 单人未配对态 CoupleSpaceStore（严守 0 外联）
      final soloCoupleStore = CoupleSpaceStore(
        initialMemberId: 'mem_solo',
        initialDeviceId: 'dev_solo',
        initialDisplayName: '我',
      );
      addTearDown(() {
        soloCoupleStore.dispose();
        vaultStore.dispose();
        interactions.dispose();
        library.dispose();
      });

      final p1 = PhotoItem(
        id: 'solo_pin_p1',
        assetPath: imgA,
        timeLabel: '18:30',
        caption: '夕阳窗台',
        location: '阳台',
        aspectHint: 'portrait',
      );
      final album = AlbumModel(
        albumId: 'alb_solo_pin',
        title: '单人影集',
        date: '2026.06.01',
        subtitle: '日常',
        coupleLabel: '我',
        coverPhotoId: p1.id,
        closingLine: '晚安',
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
              coupleSpaceStore: soloCoupleStore,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 360);

      expect(soloCoupleStore.isPaired, isFalse);

      // 1) 打开 … 轻菜单：主区直接可见「贴角落批注」（位于分隔线上方！）
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);

      final pinTileFinder = find.byKey(const Key('viewer_pin_note_tile'));
      final dividerFinder = find.byKey(const Key('liquid_pullout_menu_divider'));
      expect(pinTileFinder.hitTestable(), findsOneWidget);
      expect(find.text('贴角落批注'), findsOneWidget);
      expect(dividerFinder, findsOneWidget);
      expect(
        tester.getRect(pinTileFinder).bottom,
        lessThanOrEqualTo(tester.getRect(dividerFinder).top + 1.0),
        reason: '「贴角落批注」必须位于顶部高频主区（分隔线上方）一眼可见',
      );

      // 2) 点击进入贴批注模式 -> 点照片弹输入卡 -> 核对无浮点坐标黑话与聚焦 OutlineInputBorder
      await tester.tap(pinTileFinder);
      await _pumpFrames(tester, 260);
      expect(find.byKey(const Key('pin_note_active_banner')), findsOneWidget);

      await tester.tapAt(const Offset(195, 420));
      await _pumpFrames(tester, 320);
      expect(find.byKey(const Key('pin_note_create_sheet')), findsOneWidget);
      expect(find.text('已锁定当前位置'), findsOneWidget);
      expect(find.textContaining('落点 ('), findsNothing);

      final pinField = tester.widget<TextField>(
        find.byKey(const Key('pin_note_text_field')),
      );
      expect(pinField.decoration?.focusedBorder, isA<OutlineInputBorder>());

      await tester.enterText(
        find.byKey(const Key('pin_note_text_field')),
        '单人也能贴温柔彩蛋',
      );
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.byKey(const Key('pin_note_submit_btn')));
      await _pumpFrames(tester, 360);

      // 单人 0 外联严格校验 + 本地批注可见
      expect(soloCoupleStore.pendingOfflineOpCount, 0);
      expect(find.text('单人也能贴温柔彩蛋'), findsOneWidget);

      // 3) 再次打开轻菜单：附带「1 条」轻徽标
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);
      expect(find.text('1 条'), findsOneWidget);

      await tester.tap(find.byKey(const Key('liquid_pullout_menu_close_btn')));
      await _pumpFrames(tester, 260);

      // 4) 翻面至明信片背面：悄悄话输入框四边均显式 InputBorder.none（0 下划线）
      await tester.tap(find.bySemanticsLabel('上滑翻面查看悄悄话'));
      await _pumpFrames(tester, 450);
      final whisperField = tester.widget<TextField>(
        find.byKey(const Key('viewer_whisper_input')),
      );
      expect(whisperField.decoration?.border, InputBorder.none);
      expect(whisperField.decoration?.enabledBorder, InputBorder.none);
      expect(whisperField.decoration?.focusedBorder, InputBorder.none);
      expect(whisperField.decoration?.disabledBorder, InputBorder.none);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('LiquidPulloutMenu 溢出滚动时展示底部 14dp 柔雾渐隐，滚到底部自动消隐', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 420);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      );
      final actions = List<LiquidPulloutMenuAction>.generate(
        11,
        (i) => LiquidPulloutMenuAction(
          key: Key('overflow_act_$i'),
          icon: Icons.star_border_rounded,
          label: '轻菜单动作项 $i',
          isPrimary: i < 4,
          onTap: () {},
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.eveningCinema),
          home: Scaffold(
            body: LiquidPulloutMenu(
              theme: theme,
              actions: actions,
              animation: const AlwaysStoppedAnimation<double>(1.0),
              initialAnchorRect: const Rect.fromLTWH(310, 12, 36, 36),
              onRequestDismiss: () {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 260);

      final fadeFinder = find.byKey(const Key('liquid_pullout_menu_scroll_fade'));
      expect(fadeFinder, findsOneWidget);
      expect(tester.widget<AnimatedOpacity>(fadeFinder).opacity, 1.0);

      // 滚到底部后底部渐隐自动消隐
      await tester.drag(
        find.byKey(const Key('liquid_pullout_menu_scroll_view')),
        const Offset(0, -600),
      );
      await _pumpFrames(tester, 300);
      expect(tester.widget<AnimatedOpacity>(fadeFinder).opacity, 0.0);
    });

    testWidgets('MotionMomentsPage 与 VisionClusterPage 接收 coupleSpaceStore 且顶栏零溢出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactions = MemoryInteractionStore();
      final coupleStore = CoupleSpaceStore();
      addTearDown(() {
        coupleStore.dispose();
        interactions.dispose();
        library.dispose();
      });
      await library.load();
      await interactions.load();

      final errors = await _captureFlutterErrors(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: MotionMomentsPage(
              libraryStore: library,
              interactionStore: interactions,
              coupleSpaceStore: coupleStore,
            ),
          ),
        );
        await _pumpFrames(tester, 200);
        expect(find.text('动态瞬间'), findsOneWidget);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: VisionClusterPage(
              theme: AdaptivePhotoTheme.fromGalleryTheme(
                themeId: GalleryThemeId.warmPaper,
              ),
              libraryStore: library,
              interactionStore: interactions,
              category: VisionCategory.scenery,
              coupleSpaceStore: coupleStore,
            ),
          ),
        );
        await _pumpFrames(tester, 200);
        expect(find.byKey(const Key('vision_cluster_page')), findsOneWidget);
      });
      expect(errors, isEmpty);
    });
  });

  group('2. 图八重塑 + 同屏上半屏实时弹幕（10%~38% 安全带、2~3 轨防追尾、双向同步与键盘适配）', () {
    test('弹幕几何纯函数：常规 3 轨 / 矮横屏 2 轨严守 10%~38% 上半带，尾距 >= 24dp 永不追尾', () {
      // 手机竖屏 390x844
      final phoneBand = computeCoViewDanmakuBandGeometry(
        viewport: const Size(390, 844),
        topSafeInset: 92,
      );
      expect(phoneBand.trackCount, 3);
      expect(phoneBand.bandTop, greaterThanOrEqualTo(844 * 0.10));
      expect(phoneBand.bandBottom, lessThanOrEqualTo(844 * 0.38));
      expect(phoneBand.speedDpPerSec, closeTo(390 / 5.4, 0.01));

      // 激活贴批注模式时自动下移避让顶部批注提示条，仍严守 <= 38%
      final phonePinBand = computeCoViewDanmakuBandGeometry(
        viewport: const Size(390, 844),
        topSafeInset: 92,
        avoidTopPinBanner: true,
      );
      expect(phonePinBand.bandTop, greaterThan(phoneBand.bandTop));
      expect(phonePinBand.bandBottom, lessThanOrEqualTo(844 * 0.38));

      // 平板横屏 1280x800
      final tabletBand = computeCoViewDanmakuBandGeometry(
        viewport: const Size(1280, 800),
        topSafeInset: 96,
      );
      expect(tabletBand.trackCount, 3);
      expect(tabletBand.bandTop, greaterThanOrEqualTo(800 * 0.10));
      expect(tabletBand.bandBottom, lessThanOrEqualTo(800 * 0.38));
      expect(tabletBand.speedDpPerSec, 125.0);

      // 手机矮横屏 844x390 -> 降为 2 轨且不越 38%
      final compactBand = computeCoViewDanmakuBandGeometry(
        viewport: const Size(844, 390),
        topSafeInset: 64,
      );
      expect(compactBand.trackCount, 2);
      expect(compactBand.bandBottom, lessThanOrEqualTo(390 * 0.38 + 0.5));

      // 防追尾判定：width=120, gap=24, speed=72 -> 2.0s 恰好 144dp 清空
      expect(
        isDanmakuTrackClear(
          nowMs: 1000 + 1500,
          lastEmittedAtMs: 1000,
          lastEstimatedWidth: 120,
          speedDpPerSec: 72,
        ),
        isFalse,
      );
      expect(
        isDanmakuTrackClear(
          nowMs: 1000 + 2000,
          lastEmittedAtMs: 1000,
          lastEstimatedWidth: 120,
          speedDpPerSec: 72,
        ),
        isTrue,
      );
    });

    testWidgets('彻底去刺耳词、底部等宽输入条发送双向飘屏、上半屏不压人脸、软键盘抬起与 reduceMotion 降级', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const String bannedWord = '\u7b11\u6b7b';
      final library = AlbumLibraryStore(extractPalette: _stubPalette);
      final interactions = MemoryInteractionStore();
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      final paired = await _createPairedStores(connectTransport: true);
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
        vaultStore.dispose();
        interactions.dispose();
        library.dispose();
      });

      final p1 = PhotoItem(
        id: 'dmk_p1',
        assetPath: imgA,
        timeLabel: '20:10',
        caption: '今晚月色好温柔',
        location: '湖畔木桥',
        aspectHint: 'portrait',
      );
      final p2 = PhotoItem(
        id: 'dmk_p2',
        assetPath: imgB,
        timeLabel: '20:25',
        caption: '路灯下的影子',
        aspectHint: 'portrait',
      );
      final album = AlbumModel(
        albumId: 'alb_dmk',
        title: '同屏弹幕影集',
        date: '2026.08.15',
        subtitle: '散步',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: p1.id,
        closingLine: '晚安',
        photos: <PhotoItem>[p1, p2],
      );
      await library.load(initialSeedAlbum: album);
      await interactions.load();
      interactions.markFlipDiscovered();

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
      await _pumpFrames(tester, 360);

      // 1) 彻底无刺耳词，快捷词为 看这里 / 超喜欢 / 矢量心形（心动）
      expect(find.text(bannedWord), findsNothing);
      expect(CoupleCoViewOverlay.microReactionBubbles, <String>[
        '看这里',
        '超喜欢',
        '♥',
      ]);
      expect(find.text('看这里'), findsOneWidget);
      expect(find.text('超喜欢'), findsOneWidget);
      expect(find.bySemanticsLabel('心动'), findsOneWidget);

      // 2) 底部极净单行弹幕输入条高 42dp，与下方底栏左右等宽齐平，输入框四边 InputBorder.none
      final inputBarRect = tester.getRect(
        find.byKey(const Key('co_view_danmaku_input_bar')),
      );
      final bottomBarRect = tester.getRect(
        find.byKey(const Key('viewer_bottom_overlay_bar')),
      );
      expect(inputBarRect.height, closeTo(42.0, 1.0));
      expect(inputBarRect.left, closeTo(16.0, 1.0));
      expect(inputBarRect.right, closeTo(390.0 - 16.0, 1.0));
      expect(bottomBarRect.left, closeTo(0.0, 1.0));

      final danmakuField = tester.widget<TextField>(
        find.byKey(const Key('co_view_danmaku_text_field')),
      );
      expect(danmakuField.decoration?.border, InputBorder.none);
      expect(danmakuField.decoration?.enabledBorder, InputBorder.none);
      expect(danmakuField.decoration?.focusedBorder, InputBorder.none);

      // 3) 聚焦输入超过 32 字展示计数 34/40 -> 发送后清空并收起键盘 -> 上半屏飘出且同步到伴侣端
      await tester.tap(find.byKey(const Key('co_view_danmaku_text_field')));
      await _pumpFrames(tester, 120);
      const String longLine = '这一张逆光里的微笑真的太温柔了，以后每次翻到都会想起今晚的风和灯影';
      expect(longLine.runes.length, 33);
      await tester.enterText(
        find.byKey(const Key('co_view_danmaku_text_field')),
        longLine,
      );
      await _pumpFrames(tester, 80);
      expect(find.byKey(const Key('co_view_danmaku_counter')), findsOneWidget);
      expect(find.text('33/40'), findsOneWidget);

      await tester.tap(find.byKey(const Key('co_view_danmaku_send_btn')));
      await _pumpFrames(tester, 300);

      // 发送后输入框清空，本机和伴侣端均收到弹幕，且屏幕上飘出的弹幕严格位于上半屏（10%~38%）
      expect(danmakuField.controller?.text, isEmpty);
      final myDanmaku = paired.me.coViewState?.activeDanmaku ?? const [];
      final partnerDanmaku =
          paired.partner.coViewState?.activeDanmaku ?? const [];
      expect(myDanmaku, isNotEmpty);
      expect(myDanmaku.last.text, longLine);
      expect(partnerDanmaku, isNotEmpty);
      expect(partnerDanmaku.last.text, longLine);

      final flyingFinder = find.byKey(
        ValueKey<String>('danmaku_item_${myDanmaku.last.danmakuId}'),
      );
      expect(flyingFinder, findsOneWidget);
      final flyingRect = tester.getRect(flyingFinder);
      expect(flyingRect.top, greaterThanOrEqualTo(844 * 0.10 - 1.0));
      expect(flyingRect.bottom, lessThanOrEqualTo(844 * 0.38 + 1.0));

      // 4) 点击底部快捷词「看这里」与矢量「心动」可直接发射温柔飘屏弹幕且不崩不溢
      await tester.tap(find.byKey(const Key('co_view_micro_bubble_0')));
      await _pumpFrames(tester, 120);
      expect(
        paired.me.coViewState?.activeDanmaku.any((d) => d.text == '看这里'),
        isTrue,
      );

      // 5) 伴侣反向（Follower -> Leader）发一条弹幕，本机也能收到并在上半屏飘出
      final sentByPartner = await paired.partner.emitCoViewDanmaku(
        text: '阿泽也超喜欢这张',
        photoId: p1.id,
        albumId: album.albumId,
      );
      expect(sentByPartner, isTrue);
      await _pumpFrames(tester, 260);
      expect(find.text('阿泽也超喜欢这张'), findsOneWidget);

      // 5) 模拟软键盘弹出：弹幕框平滑上移，胶片条与底卡暂隐零溢出；轻点照片优先收起键盘而非误发涟漪
      final ripplesBeforeTap =
          paired.me.coViewState?.activeRipples.length ?? 0;
      await tester.tap(find.byKey(const Key('co_view_danmaku_text_field')));
      await _pumpFrames(tester, 120);
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await _pumpFrames(tester, 200);
      expect(find.byKey(const Key('viewer_filmstrip_scrubber')), findsNothing);
      expect(find.byKey(const Key('viewer_bottom_overlay_bar')), findsNothing);
      final raisedBarRect = tester.getRect(
        find.byKey(const Key('co_view_danmaku_input_bar')),
      );
      expect(raisedBarRect.bottom, lessThanOrEqualTo(844.0 - 280.0));

      // 轻点照片中央：消费事件收起键盘，不新增涟漪
      await tester.tapAt(const Offset(195, 360));
      await _pumpFrames(tester, 180);
      expect(
        paired.me.coViewState?.activeRipples.length ?? 0,
        ripplesBeforeTap,
      );
      tester.view.resetViewInsets();
      await _pumpFrames(tester, 200);

      // 6) 平板横屏 1280x800 对开态：顶部细条保留 micro_reaction_bar，左侧照片区底部停靠 maxWidth<=440 弹幕输入条
      tester.view.physicalSize = const Size(1280, 800);
      await _pumpFrames(tester, 360);
      final tabletInputRect = tester.getRect(
        find.byKey(const Key('co_view_danmaku_input_bar')),
      );
      expect(tabletInputRect.width, lessThanOrEqualTo(440.5));
      expect(find.byKey(const Key('co_view_micro_reaction_bar')), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('reduceMotion 降级：弹幕居中静态柔淡驻留 3.0s 后自动回收', (
      tester,
    ) async {
      final store = CoupleSpaceStore(
        initialMemberId: 'mem_rm',
        initialDeviceId: 'dev_rm',
      );
      addTearDown(store.dispose);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            disableAnimations: true,
          ),
          child: MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: Scaffold(
              body: CoViewDanmakuStage(
                store: store,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.warmPaper,
                ),
                activePhotoId: 'p_rm',
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 120);

      final emitted = await store.emitCoViewDanmaku(
        text: '静静停留三秒钟',
        photoId: 'p_rm',
      );
      expect(emitted, isTrue);
      await _pumpFrames(tester, 200);
      expect(find.text('静静停留三秒钟'), findsOneWidget);

      // 超过 3300ms 生命周期后自动淡出回收
      await tester.pump(const Duration(milliseconds: 3400));
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('静静停留三秒钟'), findsNothing);
    });
  });

  group('3. 图六回忆剧场高定重塑、BGM 调色与双图对比顶栏对齐', () {
    testWidgets('平板横屏 1280x800 回忆剧场顶栏右按钮贴齐最右、暂停钮位于底部不压人脸、深色画框收细为 3.5~4.5dp', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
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
      library.setGalleryTheme(GalleryThemeId.graphiteSlate);

      final album = library.createAlbum(
        title: '新的时光相册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'th_v117_1',
            assetPath: imgA,
            dateLabel: '2026.12.07',
            timeLabel: '20:00',
            location: '此刻所在',
            caption: '此刻的光影碎片',
            aspectHint: 'portrait',
          ),
          PhotoItem(
            id: 'th_v117_2',
            assetPath: imgB,
            dateLabel: '2026.12.07',
            timeLabel: '21:00',
            location: '晚风街角',
            caption: '一起散步',
            aspectHint: 'landscape',
          ),
        ],
      );

      final errors = await _captureFlutterErrors(() async {
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(1280, 800)),
            child: MaterialApp(
              theme: AppTheme.buildTheme(pack: GalleryThemePack.graphiteSlate),
              home: MemoryPlayerPage(
                album: album,
                store: interactions,
                libraryStore: library,
                themePack: GalleryThemePack.graphiteSlate,
                disableInkShaderForTesting: true,
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 1750);

        // 1) 顶栏关闭圆钮必须像素级贴齐 1080dp 居中版心最右端（绝不再悬停在 68% 处！）
        // 1280 宽下 maxWidth=1080 居中 -> 右缘 = 1180, hudHPad=28 -> 按钮右缘 ≈ 1152
        final closeBtnRect = tester.getRect(find.byTooltip('关闭回忆放映'));
        final pagePillRect = tester.getRect(
          find.byKey(const Key('theater_page_index_pill')),
        );
        expect(
          closeBtnRect.right,
          closeTo(1280.0 - pagePillRect.left, 2.0),
          reason: '顶栏右按钮右缘必须与左侧页码胶囊对称贴齐顶部进度条最右端',
        );

        // 2) 暂停/继续圆钮移至底部风格切换胶囊左侧（36x36），彻底移出人脸中心区！
        final pauseBtnRect = tester.getRect(
          find.byKey(const Key('theater_center_play_pause_btn')),
        );
        final stylePillRect = tester.getRect(find.text('暖光胶片'));
        expect(pauseBtnRect.width, closeTo(36.0, 1.0));
        expect(pauseBtnRect.height, closeTo(36.0, 1.0));
        expect(
          pauseBtnRect.center.dy,
          greaterThan(700.0),
          reason: '暂停按钮必须位于底部操作区，绝不可压在照片中央人脸区',
        );
        expect(
          pauseBtnRect.right,
          lessThan(stylePillRect.left),
          reason: '暂停圆钮应位于底部风格切换胶囊左侧',
        );

        // 3) 深色暗房主题画框收细为 3.5~4.5dp，且零 BackdropFilter / ImageFiltered
        final frameWidget = tester.widget<InkSpreadPhotoFrame>(
          find.byType(InkSpreadPhotoFrame),
        );
        expect(frameWidget.paperBorderWidth, inInclusiveRange(3.5, 4.5));
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.byType(ImageFiltered), findsNothing);

        // 4) 后台恢复提示下移至下半区（Alignment(0, 0.72)）永不压人脸
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFrames(tester, 200);
        final resumeRect = tester.getRect(
          find.byKey(const Key('theater_resume_prompt')),
        );
        expect(
          resumeRect.center.dy,
          greaterThan(560.0),
          reason: '后台恢复提示胶囊应下移避开中央人脸区',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });

      expect(errors, isEmpty, reason: '回忆剧场重塑渲染不得产生异常: $errors');
    });

    testWidgets('theater_bgm_sheet 全深浅主题走语义令牌零溢出 & PhotoComparePage 平板顶栏贴齐最右', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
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
      final p1 = PhotoItem(
        id: 'cmp_1',
        assetPath: imgA,
        timeLabel: '10:00',
        caption: '对比左图',
        aspectHint: 'portrait',
      );
      final p2 = PhotoItem(
        id: 'cmp_2',
        assetPath: imgB,
        timeLabel: '10:02',
        caption: '对比右图',
        aspectHint: 'portrait',
      );
      final album = library.createAlbum(
        title: '对比相册',
        initialPhotos: <PhotoItem>[p1, p2],
      );

      // 1) PhotoComparePage 平板横屏顶栏最右按钮紧贴最右端（消除 Flexible+Expanded 悬中）
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.graphiteSlate),
          home: PhotoComparePage(
            photoA: p1,
            photoB: p2,
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await _pumpFrames(tester, 260);
      final syncBtnRect = tester.getRect(
        find.byKey(const Key('compare_sync_toggle_btn')),
      );
      expect(
        syncBtnRect.right,
        greaterThan(1200.0),
        reason: '平板横屏双图对比顶栏右半按钮组必须紧贴最右端，绝不可悬停在屏幕中右',
      );

      // 2) theater_bgm_sheet 在石墨深灰（冷灰暗房）主题渲染零异常
      final graphiteTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.graphiteSlate,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.graphiteSlate),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const Key('open_bgm_test_btn'),
                  onPressed: () => showTheaterBgmSheet(
                    context: ctx,
                    theme: graphiteTheme,
                    libraryStore: library,
                    albumId: album.albumId,
                    fallbackAlbum: album,
                    onPickAudio: () async => false,
                    onResetToDefault: () async => false,
                  ),
                  child: const Text('打开配乐'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_bgm_test_btn')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('theater_bgm_sheet')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
