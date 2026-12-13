import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/couple_co_manage_center_page.dart';
import 'package:couple_photo_prototype/pages/couple_space_hub_page.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/qr_code_encoder.dart';
import 'package:couple_photo_prototype/widgets/couple_postcard_exchange_panel.dart';
import 'package:couple_photo_prototype/widgets/couple_presence_bouncy_pill.dart';
import 'package:couple_photo_prototype/widgets/framed_photo_shell.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _ritualsChannel = MethodChannel(
  'couple_photo_prototype/rituals',
);
const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);

const Size _kPhoneSize = Size(390, 844);
const Size _kPhoneLandscapeSize = Size(844, 390);
const Size _kNarrowPhoneSize = Size(320, 568);
const Size _kTabletPortraitSize = Size(768, 1024);
const Size _kTabletCompactLandscapeSize = Size(1024, 768);
const Size _kTabletLandscapeSize = Size(1280, 800);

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

AdaptivePhotoTheme _makeTheme([
  GalleryThemeId id = GalleryThemeId.warmPaper,
]) => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: id,
  ambientTintEnabled: false,
);

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#233042',
      secondaryHex: '#2D2537',
      highlightHex: '#C5D5E8',
      isLight: false,
    );

String _writeTempPng(Directory dir, String name) {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  file.writeAsBytesSync(_kTinyPng, flush: true);
  return file.path;
}

Future<void> _setSurface(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<List<FlutterErrorDetails>> _pumpWithErrorCapture(
  WidgetTester tester,
  Widget child, {
  required Size size,
  GalleryThemeId themeId = GalleryThemeId.warmPaper,
  double textScale = 1.0,
  EdgeInsets viewPadding = EdgeInsets.zero,
}) async {
  await _setSurface(tester, size);
  final pack = GalleryThemePack.of(themeId);
  final errors = <FlutterErrorDetails>[];
  final oldHandler = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: AppTheme.buildTheme(pack: pack),
        builder: (context, widget) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            padding: viewPadding,
            viewPadding: viewPadding,
          ),
          child: widget!,
        ),
        home: child,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
  } finally {
    FlutterError.onError = oldHandler;
  }
  return errors;
}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner, MockSyncRelayHub hub})>
_createPairedStores({
  String myName = '林深',
  String partnerName = '阿柠',
  String partnerDeviceName = '阿柠的手机',
  bool connectTransports = true,
}) async {
  var clock = 1767000000000;
  int nextNow() {
    clock += 1000;
    return clock;
  }

  final hub = MockSyncRelayHub(nowMsProvider: nextNow);
  final me = CoupleSpaceStore(
    initialMemberId: 'mem_me_v115',
    initialDeviceId: 'dev_me_phone',
    initialDisplayName: myName,
    initialDeviceName: '我的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_partner_v115',
    initialDeviceId: 'dev_partner_phone',
    initialDisplayName: partnerName,
    initialDeviceName: partnerDeviceName,
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );

  final invite = await me.createWaxPairingInvite(spaceName: '山海同框');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: partnerName);
  me.completePairingWithPartner(
    partnerMemberId: partner.myMemberId,
    partnerDisplayName: partnerName,
    partnerDeviceId: partner.myDeviceId,
    partnerPublicKeyB64: partner.myPublicKeyB64,
    partnerDeviceName: partnerDeviceName,
    partnerFormFactor: DeviceFormFactor.phone,
  );

  if (connectTransports) {
    await me.connectTransport(hub.attachDevice(deviceId: me.myDeviceId));
    await partner.connectTransport(
      hub.attachDevice(deviceId: partner.myDeviceId),
    );
  }
  return (me: me, partner: partner, hub: hub);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GlassToast.dismiss();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_hapticsChannel, (call) async => null);
    messenger.setMockMethodCallHandler(_syncChannel, (call) async {
      throw MissingPluginException('test pure-memory sync fallback');
    });
    messenger.setMockMethodCallHandler(_soundChannel, (call) async => null);
    messenger.setMockMethodCallHandler(_storageChannel, (call) async => null);
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async => null);
    messenger.setMockMethodCallHandler(_ritualsChannel, (call) async => null);
    messenger.setMockMethodCallHandler(_systemUxChannel, (call) async => null);
  });

  tearDown(() {
    GlassToast.dismiss();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_syncChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_ritualsChannel, null);
    messenger.setMockMethodCallHandler(_systemUxChannel, null);
  });

  group('V11.5 双人零门槛 2 步直连、自动补推与实时同步进度', () {
    testWidgets(
      '发起方无需先填长表单一键出码，配对后不杀 LAN 通道自动建连并触发存量回补，无强制 4 纹章阻断',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v115_pair_ux_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final p1 = _writeTempPng(tempDir, 'sun_1.png');
        final p2 = _writeTempPng(tempDir, 'sun_2.png');

        final lib = AlbumLibraryStore(extractPalette: _stubPalette);
        final interaction = MemoryInteractionStore();
        await lib.load();
        await interaction.load();
        lib.createAlbum(
          title: '海边晴日',
          subtitle: '盐味海风',
          category: '旅行',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'bf_p1',
              assetPath: p1,
              sha256:
                  '1111111111111111111111111111111111111111111111111111111111111111',
              aspectHint: 'landscape',
              caption: '清晨日光',
              dateLabel: '2026.05.01',
              timeLabel: '09:00',
            ),
            PhotoItem(
              id: 'bf_p2',
              assetPath: p2,
              sha256:
                  '2222222222222222222222222222222222222222222222222222222222222222',
              aspectHint: 'portrait',
              caption: '傍晚橘色天际',
              dateLabel: '2026.05.01',
              timeLabel: '18:00',
            ),
          ],
        );

        final nowMs = 1767100000000;
        final store = CoupleSpaceStore(
          initialMemberId: 'mem_init_2step',
          initialDeviceId: 'dev_init_phone',
          initialDisplayName: '林深',
          initialDeviceName: '我的手机',
          nowMsProvider: () => nowMs,
        );
        final bridge = CoupleLibraryBridge(
          libraryStore: lib,
          coupleSpaceStore: store,
          interactionStore: interaction,
        );
        addTearDown(() {
          bridge.dispose();
          store.dispose();
          lib.dispose();
          interaction.dispose();
        });

        final errors = await _pumpWithErrorCapture(
          tester,
          CoupleSpaceHubPage(
            store: store,
            theme: _makeTheme(),
            coupleLibraryBridge: bridge,
            nowMsProvider: () => nowMs,
          ),
          size: _kPhoneSize,
        );
        expect(errors, isEmpty);

        // 1. 发起方无需填长表单，自定义表单默认收起，直接一键点击「邀请另一半」出码
        expect(
          find.byKey(const Key('pairing_customize_toggle')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('morandi_swatch_sage')), findsNothing);
        await tester.tap(find.byKey(const Key('generate_wax_invite_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));

        expect(find.byKey(const Key('wax_pairing_qr_widget')), findsOneWidget);

        // 2. 伴侣接受邀请并生成回执，发起方完成握手
        final qrWidget = tester.widget<StandardQrCodeView>(
          find.descendant(
            of: find.byKey(const Key('wax_pairing_qr_widget')),
            matching: find.byType(StandardQrCodeView),
          ),
        );
        final parsedInvite = WaxPairingInvite.tryParseQrOrJson(qrWidget.data);
        expect(parsedInvite, isNotNull);

        final partnerStore = CoupleSpaceStore(
          initialMemberId: 'mem_partner_2step',
          initialDeviceId: 'dev_partner_phone',
          initialDisplayName: '阿柠',
          initialDeviceName: '阿柠的手机',
          nowMsProvider: () => nowMs + 1000,
        );
        addTearDown(partnerStore.dispose);
        await partnerStore.acceptWaxPairingInvite(
          parsedInvite!,
          myDisplayName: '阿柠',
        );
        final receipt = partnerStore.buildPartnerPairingReceipt();
        expect(receipt, isNotNull);

        await tester.ensureVisible(
          find.byKey(const Key('partner_scanned_next_btn')),
        );
        await tester.tap(find.byKey(const Key('partner_scanned_next_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.enterText(
          find.byKey(const Key('paste_partner_receipt_field')),
          receipt!.toCompactQrString(),
        );
        await tester.pump(const Duration(milliseconds: 80));
        await tester.ensureVisible(
          find.byKey(const Key('submit_partner_receipt_btn')),
        );
        await tester.tap(find.byKey(const Key('submit_partner_receipt_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 500));

        // 3. 配对完成立即可用：主屏展示实时同步进度卡且自动触发存量补推，无强制 4 纹章/落印阻断
        expect(store.isPaired, isTrue);
        expect(
          find.byKey(const Key('hub_live_sync_progress_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('hub_sync_progress_text')),
          findsOneWidget,
        );
        expect(store.mergeEngine.photos.length, greaterThanOrEqualTo(2));

        // 4 枚安全纹章默认优雅收起在二级「隐私与加密验证」中，不拦截日常使用
        expect(find.byKey(const Key('safety_emblem_0')), findsNothing);
        expect(
          find.byKey(const Key('hub_privacy_verify_toggle')),
          findsOneWidget,
        );

        // 展开二级验证区可随时核验 4 枚安全纹章
        final verifyToggle = find.byKey(const Key('hub_privacy_verify_toggle'));
        await tester.ensureVisible(verifyToggle);
        await tester.tap(verifyToggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const Key('safety_emblem_0')), findsOneWidget);
        expect(find.byKey(const Key('wax_seal_hold_button')), findsOneWidget);
      },
    );

    testWidgets(
      '伴侣默认昵称撞名根治：伴侣为「我」时在 Hub / 共管中心 / 顶栏胶囊 / 共享卡均回落「Ta」杜绝「我 & 我」',
      (tester) async {
        final pair = await _createPairedStores(
          myName: '我',
          partnerName: '我',
          partnerDeviceName: '我的手机',
          connectTransports: false,
        );
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });

        // 1. 空间中枢检查：无「我 & 我」
        final hubErrors = await _pumpWithErrorCapture(
          tester,
          CoupleSpaceHubPage(store: pair.me, theme: _makeTheme()),
          size: _kPhoneSize,
        );
        expect(hubErrors, isEmpty);
        expect(find.textContaining('我 & 我'), findsNothing);
        expect(find.textContaining('Ta'), findsWidgets);

        // 2. 共管中心检查：无「我 & 我」
        final centerErrors = await _pumpWithErrorCapture(
          tester,
          CoupleCoManageCenterPage(store: pair.me, theme: _makeTheme()),
          size: _kPhoneSize,
        );
        expect(centerErrors, isEmpty);
        expect(find.textContaining('我 & 我'), findsNothing);

        // 3. 顶栏在线胶囊检查：杜绝 `[我][我]`，展示 `Ta`
        final pillErrors = await _pumpWithErrorCapture(
          tester,
          Scaffold(
            body: Center(
              child: CouplePresenceBouncyPill(
                theme: _makeTheme(),
                coupleSpaceStore: pair.me,
                mode: CouplePresencePresentationMode.inlineExpand,
              ),
            ),
          ),
          size: _kPhoneSize,
        );
        expect(pillErrors, isEmpty);
        expect(find.text('Ta'), findsWidgets);
        expect(find.textContaining('我 & 我'), findsNothing);

        // 4. 模块 B 共享卡检查：伴侣回落 Ta
        final sheetErrors = await _pumpWithErrorCapture(
          tester,
          Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                key: const Key('open_name_check_sheet'),
                onPressed: () => showAlbumCollabModeSheet(
                  ctx,
                  store: pair.me,
                  theme: _makeTheme(),
                  albumId: 'alb_name_check',
                  albumTitle: '秋日记忆',
                ),
                child: const Text('打开'),
              ),
            ),
          ),
          size: _kPhoneSize,
        );
        expect(sheetErrors, isEmpty);
        await tester.tap(find.byKey(const Key('open_name_check_sheet')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining('我 & 我'), findsNothing);
        expect(find.textContaining('Ta'), findsWidgets);
      },
    );
  });

  group('V11.5 顶栏在线胶囊真实在线态与防压左轨 + 同步中心大白话与排版清零', () {
    testWidgets(
      'CouplePresenceBouncyPill 未连线不亮假绿灯，平板横屏 1280×800 展开浮卡钳制不压左轨',
      (tester) async {
        // 1. 未连接任何实时传输通道：hasLiveConnectedPeer == false，不展示假在线绿灯文案
        final offlinePair = await _createPairedStores(connectTransports: false);
        addTearDown(() {
          offlinePair.me.dispose();
          offlinePair.partner.dispose();
        });
        expect(offlinePair.me.hasLiveConnectedPeer, isFalse);

        final errors = await _pumpWithErrorCapture(
          tester,
          Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                // 刻意放在靠近左轨（x = 96）处测试浮卡左缘防压左轨钳制
                padding: const EdgeInsets.only(left: 96, top: 12),
                child: CouplePresenceBouncyPill(
                  theme: _makeTheme(),
                  coupleSpaceStore: offlinePair.me,
                  mode: CouplePresencePresentationMode.headerSlotPopover,
                ),
              ),
            ),
          ),
          size: _kTabletLandscapeSize,
        );
        expect(errors, isEmpty);
        // 未连线时绝不亮假在线文案
        expect(find.textContaining('已连线 · 实时加密同步'), findsNothing);

        await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final cardFinder = find.byKey(
          const Key('couple_presence_expanded_card'),
        );
        expect(cardFinder, findsOneWidget);
        expect(find.textContaining('同 Wi-Fi'), findsWidgets);
        final rect = tester.getRect(cardFinder);
        expect(
          rect.left,
          greaterThanOrEqualTo(90.0),
          reason: '平板横屏展开浮卡左缘必须 >= 90dp 防压左侧导航轨，实测 ${rect.left}',
        );
        expect(
          rect.right,
          lessThanOrEqualTo(_kTabletLandscapeSize.width - 14.0),
        );
      },
    );

    testWidgets(
      '同步中心开箱即用极简主屏（彻底移除臃肿高级板块）+ 320×568@1.5x 与共管中心 1024×768 零溢出',
      (tester) async {
        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });
        await pair.me.addPhoto(photoId: 'sc_p1', albumId: 'alb_sc');

        // 1. 极端窄屏大字 320×568 @1.5x 验证极简主屏与连线码弹窗零溢出
        final narrowErrors = await _pumpWithErrorCapture(
          tester,
          CoupleSyncCenterPage(
            store: pair.me,
            theme: _makeTheme(),
            onAddMyDevice: () {},
          ),
          size: _kNarrowPhoneSize,
          textScale: 1.5,
        );
        expect(narrowErrors, isEmpty);
        expect(
          find.byKey(const Key('sync_simple_connection_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('sync_simple_sync_now_btn')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('scan_lan_qr_btn')), findsOneWidget);
        expect(
          find.byKey(const Key('sync_show_my_lan_qr_btn')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('bandwidth_policy_card')), findsOneWidget);
        expect(
          find.byKey(const Key('sync_center_add_device_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('sync_privacy_vault_footnote')),
          findsOneWidget,
        );
        // 旧臃肿专业极客板块已彻底移除
        expect(
          find.byKey(const Key('sync_advanced_section_panel')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('sync_advanced_section_toggle')),
          findsNothing,
        );
        expect(find.byKey(const Key('sync_six_status_card')), findsNothing);
        expect(
          find.byKey(const Key('sync_transport_config_card')),
          findsNothing,
        );
        expect(find.byKey(const Key('traffic_audit_table_card')), findsNothing);
        expect(
          find.byKey(const Key('checkpoint_consistency_card')),
          findsNothing,
        );

        // 极窄屏大字下点开「出示我的连线码」纯净弹窗同样零溢出
        final qrBtn = find.byKey(const Key('sync_show_my_lan_qr_btn'));
        await tester.ensureVisible(qrBtn);
        await tester.tap(qrBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 280));
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        // 2. 共管中心 1024×768 零三栏挤压且 4 Tab 与本机隐私说明弹层均零溢出
        final soloStore = CoupleSpaceStore();
        addTearDown(soloStore.dispose);
        final coManageErrors = await _pumpWithErrorCapture(
          tester,
          CoupleCoManageCenterPage(store: soloStore, theme: _makeTheme()),
          size: _kTabletCompactLandscapeSize,
        );
        expect(coManageErrors, isEmpty);
        await tester.tap(find.byKey(const Key('co_manage_status_pill')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const Key('solo_zero_network_audit_sheet')),
          findsOneWidget,
        );
      },
    );
  });

  group('V11.5 模块 B 常驻共享入口、玫瑰红实心收藏与远端胶囊防拉歪', () {
    testWidgets(
      '未配对态相册页仍常驻「共享」胶囊点开见引导卡；已配对态「现在送给 Ta」真实调用 revealSurpriseAlbumAndSync',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v115_album_modb_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final p1 = _writeTempPng(tempDir, 'mb_1.png');

        final lib = AlbumLibraryStore(extractPalette: _stubPalette);
        final interaction = MemoryInteractionStore();
        await lib.load();
        await interaction.load();
        final album = lib.createAlbum(
          title: '京都枫叶记',
          subtitle: '秋风私藏',
          category: '旅行',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'mb_p1',
              assetPath: p1,
              aspectHint: 'landscape',
              caption: '清水寺夕阳',
              dateLabel: '2026.10.20',
              timeLabel: '17:30',
            ),
          ],
        );

        // 1. 未配对态相册页也常驻「共享」胶囊（Key 唯一），点开展示温馨引导卡
        final soloStore = CoupleSpaceStore(
          initialMemberId: 'mem_solo_album',
          initialDeviceId: 'dev_solo_album',
        );
        addTearDown(() {
          soloStore.dispose();
          lib.dispose();
          interaction.dispose();
        });

        final soloErrors = await _pumpWithErrorCapture(
          tester,
          AlbumPage(
            albumId: album.albumId,
            libraryStore: lib,
            interactionStore: interaction,
            coupleSpaceStore: soloStore,
          ),
          size: _kPhoneSize,
        );
        expect(soloErrors, isEmpty);
        expect(
          find.byKey(const Key('album_couple_collab_badge')),
          findsOneWidget,
        );
        expect(find.text('共享'), findsOneWidget);

        await tester.tap(find.byKey(const Key('album_couple_collab_badge')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const Key('album_collab_unpaired_guide')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('album_collab_go_pair_btn')), findsOneWidget);

        // 2. 已配对态：「偷偷准备惊喜」点「现在送给 Ta」真实触发 onRevealSurpriseAlbum 回调并同步
        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });
        String? revealedAlbumId;
        pair.me.onRevealSurpriseAlbum = (String albumId) async {
          revealedAlbumId = albumId;
          await pair.me.revealSurpriseAlbum(albumId);
          return true;
        };

        final pairedErrors = await _pumpWithErrorCapture(
          tester,
          AlbumPage(
            albumId: album.albumId,
            libraryStore: lib,
            interactionStore: interaction,
            coupleSpaceStore: pair.me,
          ),
          size: _kPhoneSize,
        );
        expect(pairedErrors, isEmpty);

        await tester.tap(find.byKey(const Key('album_couple_collab_badge')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(
          find.byKey(const Key('collab_mode_option_surprise_box')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final revealBtn = find.byKey(const Key('reveal_surprise_wax_btn'));
        await tester.ensureVisible(revealBtn);
        await tester.pump();
        await tester.tap(revealBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(revealedAlbumId, album.albumId);
        expect(
          pair.me.mergeEngine.albums[album.albumId]?.isSealedSurprise,
          isFalse,
        );
      },
    );

    testWidgets(
      'DualFavoriteHeartButton 单/双人实心玫瑰红 #E05263 切换 + RemoteTimeCapsuleDeliveryCard 宽屏不拉歪',
      (tester) async {
        var soloFavorited = false;
        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });

        final errors = await _pumpWithErrorCapture(
          tester,
          StatefulBuilder(
            builder: (ctx, setLocal) => Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  DualFavoriteHeartButton(
                    theme: _makeTheme(),
                    stateOverride: soloFavorited
                        ? DualHeartState.mineOnly
                        : DualHeartState.none,
                    onToggle: () => setLocal(() => soloFavorited = !soloFavorited),
                  ),
                  const SizedBox(height: 16),
                  RemoteTimeCapsuleDeliveryCard(
                    store: pair.me,
                    theme: _makeTheme(),
                    capsule: const RemoteTimeCapsuleNotice(
                      capsuleId: 'cap_wide_test',
                      senderMemberId: 'mem_partner_v115',
                      title: '给一年后的我们',
                      unlockAtMs: 1700000000000,
                      createdAtMs: 1690000000000,
                      sealedCiphertextB64: '',
                      isOpened: false,
                    ),
                    nowMsProvider: () => 1767000000000,
                  ),
                ],
              ),
            ),
          ),
          size: _kTabletLandscapeSize,
        );
        expect(errors, isEmpty);

        // 点击前为空心图标
        expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
        await tester.tap(find.byKey(const Key('dual_favorite_heart_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));

        // 点击后切换为高辨识实心玫瑰红 #E05263
        final heartIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('dual_favorite_heart_btn')),
            matching: find.byIcon(Icons.favorite_rounded),
          ),
        );
        expect(heartIcon.color, const Color(0xFFE05263));

        // 再点一次恢复空心
        await tester.tap(find.byKey(const Key('dual_favorite_heart_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);

        // 远端胶囊在 1280×800 宽屏下紧凑自适应高度不被撑歪
        final capsuleRect = tester.getRect(
          find.byType(RemoteTimeCapsuleDeliveryCard),
        );
        expect(capsuleRect.height, lessThan(260.0));
      },
    );
  });

  group('V11.5 相册页核心排版清零（唯一共享钮、手机横屏防重叠、非吸顶无断层、四层对齐、跨页等高）', () {
    testWidgets(
      '平板竖屏 768×1024：双人 3 按钮全局唯一、四层左缘对齐、画册跨页左右两卡等高对齐',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v115_album_pad_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final p1 = _writeTempPng(tempDir, 'pad_1.png');
        final p2 = _writeTempPng(tempDir, 'pad_2.png');

        final lib = AlbumLibraryStore(extractPalette: _stubPalette);
        final interaction = MemoryInteractionStore();
        await lib.load();
        await interaction.load();
        final album = lib.createAlbum(
          title: '山海画册',
          subtitle: '两日纪行',
          category: '旅行',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'pad_p1',
              assetPath: p1,
              aspectHint: 'portrait',
              caption: '很长的第一张竖图照片说明文字用来测试高度差异是否会被拉伸齐平',
              dateLabel: '2026.05.01',
              timeLabel: '09:00',
              takenAtMs: DateTime(2026, 5, 1, 9, 0).millisecondsSinceEpoch,
            ),
            PhotoItem(
              id: 'pad_p2',
              assetPath: p2,
              aspectHint: 'landscape',
              caption: '短注',
              dateLabel: '2026.05.01',
              timeLabel: '14:00',
              takenAtMs: DateTime(2026, 5, 1, 14, 0).millisecondsSinceEpoch,
            ),
          ],
        );

        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
          lib.dispose();
          interaction.dispose();
        });

        final errors = await _pumpWithErrorCapture(
          tester,
          AlbumPage(
            albumId: album.albumId,
            libraryStore: lib,
            interactionStore: interaction,
            coupleSpaceStore: pair.me,
          ),
          size: _kTabletPortraitSize,
        );
        expect(errors, isEmpty);

        // 1. 平板竖屏双人 3 按钮全局唯一（仅在上方精装头卡，不再上下挂两份）
        expect(
          find.byKey(const Key('album_couple_collab_badge')),
          findsOneWidget,
        );
        expect(find.text('默契挑图'), findsOneWidget);
        expect(find.text('同屏翻看'), findsOneWidget);

        // 2. 四层左缘对齐：头卡 vs 工具栏切换钮 vs 画册流跨页行（含统一内边距）
        final heroRect = tester.getRect(
          find.byKey(const Key('album_tablet_portrait_hero_card')),
        );
        final modeSwitchRect = tester.getRect(find.text('画册'));
        // 工具栏内边距左侧胶囊（画册文字左缘比外框多约 12~16dp）应与头卡在同版心基准线
        expect(
          (modeSwitchRect.left - heroRect.left).abs(),
          lessThanOrEqualTo(20.0),
          reason: '工具栏应与头卡共享统一居中版心基准线',
        );

        // 3. 画册跨页左右两卡等高对齐（IntrinsicHeight + stretch + 统一画幅比）
        final spreadRowFinder = find.byKey(const Key('album_wide_spread_row_0'));
        expect(spreadRowFinder, findsOneWidget);
        final cardShells = find.descendant(
          of: spreadRowFinder,
          matching: find.byType(FramedPhotoShell),
        );
        expect(cardShells, findsNWidgets(2));
        final leftCardRect = tester.getRect(cardShells.at(0));
        final rightCardRect = tester.getRect(cardShells.at(1));
        expect(
          (leftCardRect.height - rightCardRect.height).abs(),
          lessThanOrEqualTo(1.5),
          reason:
              '跨页左右两张装裱卡必须视觉等高：left=${leftCardRect.height}, right=${rightCardRect.height}',
        );
        expect(
          (leftCardRect.left - heroRect.left).abs(),
          lessThanOrEqualTo(1.5),
          reason:
              '画册流左缘(${leftCardRect.left})应与头卡左缘(${heroRect.left})像素级对齐',
        );

        // 4. 切换到网格模式校验网格卡片左缘与头卡左缘对齐
        await tester.tap(find.text('网格'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        final firstGridTile = tester.getRect(
          find
              .descendant(
                of: find.byType(SliverGrid),
                matching: find.byType(GalleryPhotoCard),
              )
              .first,
        );
        expect(
          (firstGridTile.left - heroRect.left).abs(),
          lessThanOrEqualTo(1.5),
          reason:
              '网格左缘(${firstGridTile.left})应与头卡左缘(${heroRect.left})像素级对齐',
        );
      },
    );

    testWidgets(
      '手机横屏 844×390 封面标题与顶钮零重叠 + 手机竖屏 390×844 非吸顶无 topPadding 空白断层',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v115_album_mob_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final p1 = _writeTempPng(tempDir, 'mob_1.png');

        final lib = AlbumLibraryStore(extractPalette: _stubPalette);
        final interaction = MemoryInteractionStore();
        await lib.load();
        await interaction.load();
        final album = lib.createAlbum(
          title: '落日与海风的浪漫长标题测试相册',
          subtitle: '一段横屏自动隐藏避免拥挤的副标题',
          category: '旅行',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'mob_p1',
              assetPath: p1,
              aspectHint: 'landscape',
              caption: '海边晚霞',
              dateLabel: '2026.05.01',
              timeLabel: '18:30',
            ),
          ],
        );
        addTearDown(() {
          lib.dispose();
          interaction.dispose();
        });

        // 1. 手机横屏 844×390（含顶部状态栏安全区）：封面标题顶部 >= 浮动导航栏底部，绝对零重叠
        final landscapeErrors = await _pumpWithErrorCapture(
          tester,
          AlbumPage(
            albumId: album.albumId,
            libraryStore: lib,
            interactionStore: interaction,
          ),
          size: _kPhoneLandscapeSize,
          viewPadding: const EdgeInsets.only(top: 24),
        );
        expect(landscapeErrors, isEmpty);
        final navBarRect = tester.getRect(
          find.byKey(const Key('album_cover_top_nav_bar')),
        );
        final heroTitleRect = tester.getRect(
          find.byKey(const Key('album_cover_hero_title')),
        );
        expect(
          heroTitleRect.top,
          greaterThanOrEqualTo(navBarRect.bottom),
          reason:
              '手机横屏封面标题 top(${heroTitleRect.top}) 必须 >= 顶部按钮底缘(${navBarRect.bottom})',
        );

        // 2. 手机竖屏 390×844（模拟 44dp 刘海顶距）：未滚动非吸顶态工具栏紧贴封面，不含 44dp 空白断层
        final portraitErrors = await _pumpWithErrorCapture(
          tester,
          AlbumPage(
            albumId: album.albumId,
            libraryStore: lib,
            interactionStore: interaction,
          ),
          size: _kPhoneSize,
          viewPadding: const EdgeInsets.only(top: 44),
        );
        expect(portraitErrors, isEmpty);
        final headerBarRect = tester.getRect(
          find.byKey(const Key('album_mode_header_bar')),
        );
        expect(
          headerBarRect.height,
          lessThanOrEqualTo(94.0),
          reason:
              '非吸顶工具栏不应叠加 44dp topPadding 产生空白断层，实测高度 ${headerBarRect.height}',
        );
      },
    );
  });
}
