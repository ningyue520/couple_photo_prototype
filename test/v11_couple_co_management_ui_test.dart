import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/couple_activity_feed_page.dart';
import 'package:couple_photo_prototype/pages/couple_co_manage_center_page.dart';
import 'package:couple_photo_prototype/pages/couple_match_triage_page.dart';
import 'package:couple_photo_prototype/pages/couple_space_hub_page.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/pages/home/desk_floating_nav_rail.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/qr_code_encoder.dart';
import 'package:couple_photo_prototype/widgets/couple_co_view_overlay.dart';
import 'package:couple_photo_prototype/widgets/couple_postcard_exchange_panel.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/photo_pin_notes_overlay.dart';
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
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);

const Size _kPhoneSize = Size(390, 844);
const Size _kTabletLandscapeSize = Size(1280, 800);

class _ListenerFailureStore extends CoupleSpaceStore {
  _ListenerFailureStore({
    required super.initialMemberId,
    required super.initialDeviceId,
    required super.initialDisplayName,
    required super.initialDeviceName,
    required super.nowMsProvider,
  });

  bool failListener = false;

  @override
  Future<bool> ensureLanListeningOrRescan() => failListener
      ? Future<bool>.value(false)
      : super.ensureLanListeningOrRescan();

  @override
  String? get lastTransportDiagnosticMessage =>
      failListener ? '本机监听测试失败' : super.lastTransportDiagnosticMessage;
}

AdaptivePhotoTheme _makeTheme([
  GalleryThemeId id = GalleryThemeId.warmPaper,
]) => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: id,
  ambientTintEnabled: false,
);

Future<void> _setSurface(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _pumpAndCheckZeroOverflow(
  WidgetTester tester,
  Widget page, {
  required Size size,
  GalleryThemeId themeId = GalleryThemeId.warmPaper,
  bool disableAnimations = false,
}) async {
  await _setSurface(tester, size);
  final errors = <FlutterErrorDetails>[];
  final oldHandler = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
  };
  try {
    final pack = GalleryThemePack.of(themeId);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.buildTheme(pack: pack),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: disableAnimations,
          ),
          child: child!,
        ),
        home: page,
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    final overflowErrors = errors.where(
      (e) =>
          e.exceptionAsString().contains('RenderFlex overflowed') ||
          e.exceptionAsString().contains('overflowed by'),
    );
    expect(
      overflowErrors,
      isEmpty,
      reason:
          '在尺寸 $size 主题 ${themeId.label} 下出现溢出：${overflowErrors.map((e) => e.exceptionAsString()).join('\n')}',
    );
    expect(
      errors,
      isEmpty,
      reason:
          '在尺寸 $size 主题 ${themeId.label} 下出现未预期 FlutterError：${errors.map((e) => e.exceptionAsString()).join('\n')}',
    );
  } finally {
    FlutterError.onError = oldHandler;
  }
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
    initialMemberId: 'mem_me',
    initialDeviceId: 'dev_me_phone',
    initialDisplayName: '林深',
    initialDeviceName: '林深的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_ta',
    initialDeviceId: 'dev_ta_tablet',
    initialDisplayName: '阿柠',
    initialDeviceName: '阿柠的横屏平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );

  final invite = await me.createWaxPairingInvite(spaceName: '山海同框空间');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
  me.completePairingWithPartner(
    partnerMemberId: partner.myMemberId,
    partnerDisplayName: '阿柠',
    partnerDeviceId: partner.myDeviceId,
    partnerPublicKeyB64: partner.myPublicKeyB64,
    partnerDeviceName: '阿柠的横屏平板',
    partnerFormFactor: DeviceFormFactor.tablet,
  );

  final tMe = hub.attachDevice(deviceId: me.myDeviceId);
  final tTa = hub.attachDevice(deviceId: partner.myDeviceId);
  await me.connectTransport(tMe);
  await partner.connectTransport(tTa);
  return (me: me, partner: partner, hub: hub);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final recordedHaptics = <String>[];

  setUp(() {
    recordedHaptics.clear();
    GlassToast.dismiss();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_hapticsChannel, (call) async {
          if (call.method == 'play' && call.arguments is Map) {
            final cue = (call.arguments as Map)['cue']?.toString();
            if (cue != null) recordedHaptics.add(cue);
          }
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_syncChannel, (call) async {
          throw MissingPluginException('test pure-memory sync fallback');
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_soundChannel, (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_storageChannel, (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_mediaChannel, (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ritualsChannel, (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_systemUxChannel, (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_vaultChannel, (call) async {
          if (call.method == 'getStatus') {
            return <String, Object?>{
              'initialized': false,
              'unlocked': false,
              'screenSecure': false,
            };
          }
          return null;
        });
  });

  tearDown(() {
    GlassToast.dismiss();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_hapticsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_syncChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_soundChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_storageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_mediaChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ritualsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_systemUxChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_vaultChannel, null);
  });

  group('1. CoupleSpaceHubPage · 火漆配对 3 步仪式 / 多设备 / 体面解绑', () {
    testWidgets('手机 390×844 完整走通 3 步火漆配对、长按 0.8s 落印、添加横屏平板与体面解绑保留副本', (
      tester,
    ) async {
      final nowMs = 1765000000000;
      final store = _ListenerFailureStore(
        initialMemberId: 'mem_lin',
        initialDeviceId: 'dev_lin_phone',
        initialDisplayName: '林深',
        initialDeviceName: '我的手机',
        nowMsProvider: () => nowMs,
      );
      await store.addPhoto(
        photoId: 'photo_keep_local',
        albumId: 'alb_1',
        caption: '一定要留下的海边日落',
      );

      await _pumpAndCheckZeroOverflow(
        tester,
        CoupleSpaceHubPage(
          store: store,
          theme: _makeTheme(),
          nowMsProvider: () => nowMs,
        ),
        size: _kPhoneSize,
      );

      expect(find.byKey(const Key('couple_hub_phone_scroll')), findsOneWidget);
      expect(find.textContaining('0 字节外联'), findsWidgets);

      // 步骤 1：展开可选自定义选项选择莫兰迪色点并生成 10 分钟火漆信物
      final customizeToggle = find.byKey(const Key('pairing_customize_toggle'));
      await tester.ensureVisible(customizeToggle);
      await tester.tap(customizeToggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      final sageSwatch = find.byKey(const Key('morandi_swatch_sage'));
      await tester.ensureVisible(sageSwatch);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(sageSwatch);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.ensureVisible(
        find.byKey(const Key('generate_wax_invite_btn')),
      );
      await tester.tap(find.byKey(const Key('generate_wax_invite_btn')));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('wax_pairing_qr_widget')), findsOneWidget);
      expect(
        find.byKey(const Key('wax_pairing_six_digit_code')),
        findsOneWidget,
      );
      expect(find.textContaining('10:00'), findsOneWidget);

      // 步骤 2 → 步骤 3：真实伴侣扫码接受火漆邀请并生成回执，发起方粘贴回执完成双向公钥握手
      final qrWidget = tester.widget<StandardQrCodeView>(
        find.descendant(
          of: find.byKey(const Key('wax_pairing_qr_widget')),
          matching: find.byType(StandardQrCodeView),
        ),
      );
      final parsedInvite = WaxPairingInvite.tryParseQrOrJson(qrWidget.data);
      expect(parsedInvite, isNotNull);

      final partnerStore = CoupleSpaceStore(
        initialMemberId: 'mem_aning',
        initialDeviceId: 'dev_aning_phone',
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
      await tester.pump(const Duration(milliseconds: 350));

      expect(
        find.byKey(const Key('partner_receipt_input_sheet')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('paste_partner_receipt_field')),
        receipt!.toCompactQrString(),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.ensureVisible(
        find.byKey(const Key('submit_partner_receipt_btn')),
      );
      await tester.tap(find.byKey(const Key('submit_partner_receipt_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // 配对完成后立即可用，顶部直接展示实时同步进度卡，4 枚安全纹章与火漆落印收进二级折叠区
      expect(
        find.byKey(const Key('hub_live_sync_progress_card')),
        findsOneWidget,
      );
      expect(store.space.safetyEmblems, partnerStore.space.safetyEmblems);
      expect(store.space.safetyVerified, isFalse);
      expect(store.hasLiveConnectedPeer, isFalse);
      expect(find.text('已与 阿柠 配对'), findsOneWidget);
      expect(find.text('已与 阿柠 连线'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == '第 2 步：连线自动同步，等待连线',
        ),
        findsOneWidget,
      );
      store.failListener = true;
      await tester.tap(find.byKey(const Key('hub_trigger_backfill_btn')));
      await tester.pump();
      expect(find.text('本机监听测试失败'), findsNWidgets(3));
      GlassToast.dismiss();
      store.failListener = false;

      // 展开二级「隐私与加密验证」核验 4 枚安全纹章并长按火漆章满 0.8s 落印
      final privacyToggle = find.byKey(const Key('hub_privacy_verify_toggle'));
      await tester.ensureVisible(privacyToggle);
      await tester.tap(privacyToggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      for (var i = 0; i < 4; i++) {
        expect(find.byKey(Key('safety_emblem_$i')), findsOneWidget);
      }

      // 长按火漆章满 0.8s 触发线性马达落印验真
      final sealFinder = find.byKey(const Key('wax_seal_hold_button'));
      await tester.ensureVisible(sealFinder);
      await tester.pump();
      final gesture = await tester.startGesture(tester.getCenter(sealFinder));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump(const Duration(milliseconds: 450));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 250));

      expect(store.space.safetyVerified, isTrue);
      expect(recordedHaptics, contains('brass_stamp'));
      expect(
        find.byKey(const Key('hub_safety_verified_badge')),
        findsOneWidget,
      );

      // 添加第二台设备（我的横屏平板），不占用伴侣成员名额
      final addDevBtn = find.byKey(const Key('open_add_device_sheet_btn'));
      await tester.ensureVisible(addDevBtn);
      await tester.pump();
      await tester.tap(addDevBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byKey(const Key('couple_add_device_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('confirm_add_device_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      expect(store.space.members.length, 2);
      expect(store.space.deviceCount, 3);
      expect(find.text('我的横屏平板'), findsOneWidget);

      // 体面解除绑定：二次确认并完整保留本地照片副本
      final unbindBtn = find.byKey(const Key('open_graceful_unbind_btn'));
      await tester.ensureVisible(unbindBtn);
      await tester.pump();
      await tester.tap(unbindBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(
        find.byKey(const Key('couple_graceful_unbind_sheet')),
        findsOneWidget,
      );
      expect(find.textContaining('完整保留本地全部照片'), findsWidgets);

      await tester.tap(find.byKey(const Key('unbind_ack_checkbox')));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const Key('confirm_graceful_unbind_btn')));
      await tester.pump();
      // 配对成功后自动维持了真实局域网通道，体面解绑需经过真实 socket 断连与超时收口。
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await tester.pump(const Duration(milliseconds: 2600));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await tester.pump(const Duration(milliseconds: 450));

      expect(store.pairingState, CouplePairingState.unboundLocalCopy);
      expect(store.isSoloOffline, isTrue);
      expect(store.mergeEngine.photos.containsKey('photo_keep_local'), isTrue);

      store.dispose();
    });

    testWidgets('平板横屏 1280×800 双栏排布且深色主题零溢出', (tester) async {
      final pair = await _createPairedStores();
      addTearDown(() {
        pair.me.dispose();
        pair.partner.dispose();
      });

      await _pumpAndCheckZeroOverflow(
        tester,
        CoupleSpaceHubPage(
          store: pair.me,
          theme: _makeTheme(GalleryThemeId.eveningCinema),
        ),
        size: _kTabletLandscapeSize,
        themeId: GalleryThemeId.eveningCinema,
      );

      expect(
        find.byKey(const Key('couple_hub_tablet_two_pane')),
        findsOneWidget,
      );
    });
  });

  group('2. CoupleSyncCenterPage · 单人 0 流量公示 / 6 态 / WebDAV HTTPS / 压缩自检', () {
    testWidgets('手机 390×844 单人 0 字节外联公示、WebDAV 强制拦截 HTTP 与检查点自检', (
      tester,
    ) async {
      final store = CoupleSpaceStore();
      addTearDown(store.dispose);

      await _pumpAndCheckZeroOverflow(
        tester,
        CoupleSyncCenterPage(store: store, theme: _makeTheme()),
        size: _kPhoneSize,
      );

      // 单人未配对 0 外联休眠公示 + 主屏大白话连线状态卡
      expect(find.byKey(const Key('solo_zero_network_banner')), findsOneWidget);
      expect(find.byKey(const Key('sync_simple_connection_card')), findsOneWidget);
      expect(store.trafficAudit.totalBytes, 0);

      // 切换 3 档省流策略（主屏直接可见）
      final mirrorOpt = find.byKey(
        const Key('bandwidth_policy_wifi_full_mirror'),
      );
      await tester.ensureVisible(mirrorOpt);
      await tester.tap(mirrorOpt);
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        store.space.bandwidthPolicy,
        SyncBandwidthPolicy.wifiFullMirror,
      );

      // 展开二级「高级同步与安全审计」验证 0 B 流量审计表、WebDAV HTTPS 拦截与检查点自检
      final advToggle = find.byKey(const Key('sync_advanced_section_toggle'));
      await tester.ensureVisible(advToggle);
      await tester.tap(advToggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('0 B'), findsWidgets);

      // 切换到 WebDAV 面板，输入明文 http:// 强制拦截
      final webdavTab = find.byKey(const Key('transport_tab_webdav'));
      await tester.ensureVisible(webdavTab);
      await tester.tap(webdavTab);
      await tester.pump(const Duration(milliseconds: 150));

      await tester.enterText(
        find.byKey(const Key('webdav_url_field')),
        'http://dav.example.com/dav/',
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('webdav_https_error_text')), findsOneWidget);

      await tester.tap(find.byKey(const Key('webdav_connect_submit_btn')));
      await tester.pump(const Duration(milliseconds: 150));
      expect(store.trafficAudit.totalBytes, 0);

      // 切换回坚果云预设（合法 HTTPS），错误提示消失
      await tester.tap(find.byKey(const Key('webdav_preset_jianguoyun')));
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const Key('webdav_https_error_text')), findsNothing);

      // 检查点压缩与一致性自检
      final compactBtn = find.byKey(const Key('compact_checkpoint_btn'));
      await tester.ensureVisible(compactBtn);
      await tester.tap(compactBtn);
      await tester.pump(const Duration(milliseconds: 150));
      expect(store.latestCheckpoint, isNotNull);

      final checkBtn = find.byKey(const Key('consistency_self_check_btn'));
      await tester.ensureVisible(checkBtn);
      await tester.tap(checkBtn);
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        find.byKey(const Key('consistency_report_banner')),
        findsOneWidget,
      );
    });

    testWidgets('平板横屏 1280×800 双栏同步与流量审计零溢出', (tester) async {
      final pair = await _createPairedStores();
      addTearDown(() {
        pair.me.dispose();
        pair.partner.dispose();
      });
      await pair.me.addPhoto(photoId: 'sync_p1', albumId: 'alb_1');

      await _pumpAndCheckZeroOverflow(
        tester,
        CoupleSyncCenterPage(store: pair.me, theme: _makeTheme()),
        size: _kTabletLandscapeSize,
      );

      expect(
        find.byKey(const Key('sync_center_tablet_two_pane')),
        findsOneWidget,
      );
      // 展开二级高级审计面板核验流量审计表
      final advToggle = find.byKey(const Key('sync_advanced_section_toggle'));
      await tester.ensureVisible(advToggle);
      await tester.tap(advToggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byKey(const Key('traffic_audit_table_card')), findsOneWidget);
      expect(pair.me.trafficAudit.totalBytes, greaterThan(0));
    });
  });

  group('3. CoupleActivityFeedPage · 5 分钟折叠 / 30 天回收站救回锁 / 仅我隐藏', () {
    testWidgets('手机 390×844 与平板 1280×800 折叠聚合、一键救回并设挚爱保护锁、取消仅我隐藏', (
      tester,
    ) async {
      final pair = await _createPairedStores();
      addTearDown(() {
        pair.me.dispose();
        pair.partner.dispose();
      });

      // 5 分钟内连续添加 3 张照片触发智能折叠
      await pair.me.addPhoto(
        photoId: 'act_p1',
        albumId: 'alb_trip',
        caption: '大理洱海清晨',
      );
      await pair.me.addPhoto(
        photoId: 'act_p2',
        albumId: 'alb_trip',
        caption: '苍山索道云雾',
      );
      await pair.me.addPhoto(
        photoId: 'act_p3',
        albumId: 'alb_trip',
        caption: '古城晚霞',
      );
      await pair.me.requestTrashPhoto(
        photoId: 'act_p2',
        reason: '测试移入共同回收站',
      );
      await pair.me.hidePhotoForMeOnly(photoId: 'act_p3', hidden: true);

      await _pumpAndCheckZeroOverflow(
        tester,
        CoupleActivityFeedPage(store: pair.me, theme: _makeTheme()),
        size: _kPhoneSize,
      );

      // 断言 5 分钟折叠聚合徽标 ×3
      expect(find.text('×3'), findsOneWidget);

      // 切到 30 天共同回收站并「一键救回并设挚爱保护锁」
      await tester.tap(find.byKey(const Key('safety_tab_shared_trash')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('shared_trash_item_act_p2')), findsOneWidget);
      expect(find.textContaining('由 林深 移入回收站'), findsOneWidget);

      await tester.tap(find.byKey(const Key('trash_rescue_lock_act_p2')));
      await tester.pump(const Duration(milliseconds: 250));

      expect(pair.me.mergeEngine.photos['act_p2']?.isTrashed, isFalse);
      // 挚爱保护锁生效：伴侣单方尝试删除将被拦截
      final guard = pair.me.mergeEngine.evaluateDeleteGuard(
        photoId: 'act_p2',
        actorMemberId: pair.partner.myMemberId,
        confirmedByBoth: false,
      );
      expect(guard.isAllowed, isFalse);

      // 切到「仅在我这里隐藏」并取消隐藏
      await tester.tap(find.byKey(const Key('safety_tab_hidden_for_me')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('hidden_photo_card_act_p3')), findsOneWidget);
      await tester.tap(find.byKey(const Key('unhide_photo_btn_act_p3')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        pair.me.mergeEngine.photos['act_p3']?.isVisibleTo(pair.me.myMemberId),
        isTrue,
      );

      // 平板横屏双栏零溢出
      await _pumpAndCheckZeroOverflow(
        tester,
        CoupleActivityFeedPage(store: pair.me, theme: _makeTheme()),
        size: _kTabletLandscapeSize,
      );
      expect(
        find.byKey(const Key('activity_feed_tablet_two_pane')),
        findsOneWidget,
      );
    });
  });

  group('4. CoupleMatchTriagePage · 背靠背划卡 / 平板左 62% 右 340dp / 揭晓报告', () {
    testWidgets('平板横屏 1280×800 验证左 62% 舞台 + 右 340dp 队列、划卡揭晓与一致淘汰入回收站', (
      tester,
    ) async {
      final pair = await _createPairedStores();
      addTearDown(() {
        pair.me.dispose();
        pair.partner.dispose();
      });

      await pair.me.addPhoto(
        photoId: 'tri_1',
        albumId: 'alb_m',
        caption: '并肩看烟花',
      );
      await pair.me.addPhoto(
        photoId: 'tri_2',
        albumId: 'alb_m',
        caption: '路边抓拍微糊',
      );
      await pair.me.addPhoto(
        photoId: 'tri_3',
        albumId: 'alb_m',
        caption: '重复连拍废片',
      );
      await pair.partner.syncNow();

      await _pumpAndCheckZeroOverflow(
        tester,
        CoupleMatchTriagePage(
          store: pair.me,
          theme: _makeTheme(),
          albumId: 'alb_m',
        ),
        size: _kTabletLandscapeSize,
      );

      // 发起 3 张背靠背挑图
      await tester.tap(find.byKey(const Key('triage_start_session_btn')));
      await tester.pump(const Duration(milliseconds: 200));

      final leftRect = tester.getRect(
        find.byKey(const Key('triage_tablet_left_stage')),
      );
      final rightRect = tester.getRect(
        find.byKey(const Key('triage_tablet_right_rail')),
      );
      expect(rightRect.width, inInclusiveRange(320.0, 400.0));
      expect(leftRect.width / _kTabletLandscapeSize.width, greaterThan(0.60));

      // 伴侣背靠背先投完 3 张（1 超爱，2 弃，3 弃）
      final sessionId = pair.me.mergeEngine.coTriageSessions.keys.first;
      await pair.partner.syncNow();
      await pair.partner.castCoTriageVote(
        sessionId: sessionId,
        photoId: 'tri_1',
        vote: CoTriageVote.superLike,
        albumId: 'alb_m',
      );
      await pair.partner.castCoTriageVote(
        sessionId: sessionId,
        photoId: 'tri_2',
        vote: CoTriageVote.discard,
        albumId: 'alb_m',
      );
      await pair.partner.castCoTriageVote(
        sessionId: sessionId,
        photoId: 'tri_3',
        vote: CoTriageVote.discard,
        albumId: 'alb_m',
      );
      await pair.me.syncNow();
      await tester.pump(const Duration(milliseconds: 150));

      // 未划完前顶部仅显示对端进度 3/3，绝不提前进入揭晓报告
      expect(find.text('3/3'), findsOneWidget);
      expect(find.byKey(const Key('triage_reveal_report')), findsNothing);

      // 我依次投：tri_1 上滑/点击超爱、tri_2 右滑留下（分歧）、tri_3 左滑舍弃（一致淘汰）
      await tester.tap(find.byKey(const Key('triage_vote_super_btn')));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.drag(
        find.byKey(const Key('triage_swipe_card')),
        const Offset(180, 0),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.drag(
        find.byKey(const Key('triage_swipe_card')),
        const Offset(-180, 0),
      );
      await tester.pump(const Duration(milliseconds: 250));

      // 双方完成，自动呈现仪式感揭晓报告
      expect(find.byKey(const Key('triage_reveal_report')), findsOneWidget);
      expect(find.textContaining('💯 默契一致'), findsWidgets);
      expect(find.textContaining('🤔 分歧待商量'), findsWidgets);
      expect(find.textContaining('🗑️ 双方淘汰'), findsWidgets);

      // 一键将双方淘汰照片入共同回收站
      final trashBtn = find.byKey(const Key('triage_trash_eliminated_btn'));
      await tester.ensureVisible(trashBtn);
      await tester.pump();
      await tester.tap(trashBtn);
      await tester.pump(const Duration(milliseconds: 200));

      expect(pair.me.mergeEngine.photos['tri_3']?.isTrashed, isTrue);

      // 手机 390×844 下同样零溢出
      await _pumpAndCheckZeroOverflow(
        tester,
        CoupleMatchTriagePage(
          store: pair.me,
          theme: _makeTheme(),
          albumId: 'alb_m',
          initialSessionId: sessionId,
        ),
        size: _kPhoneSize,
      );
      expect(find.byKey(const Key('triage_phone_stage')), findsOneWidget);
    });
  });

  group('5. CoupleCoViewOverlay · 呼吸条 / 换我来翻 / 归一化涟漪 / 3 枚微意象气泡', () {
    testWidgets('手机与平板归一化坐标点击发射指尖涟漪并完成主控权接力', (tester) async {
      final pair = await _createPairedStores();
      addTearDown(() {
        pair.me.dispose();
        pair.partner.dispose();
      });

      // 由伴侣发起同屏，当前主控为伴侣
      await pair.partner.broadcastCoViewState(
        sessionId: 'cv_demo',
        activeAlbumId: 'alb_1',
        activePhotoId: 'p_1',
      );
      await tester.pump(const Duration(milliseconds: 80));

      var takeControlTapped = false;
      final nowFixed = DateTime.now().millisecondsSinceEpoch;
      await _pumpAndCheckZeroOverflow(
        tester,
        Scaffold(
          body: CoupleCoViewOverlay(
            store: pair.me,
            theme: _makeTheme(),
            activeAlbumId: 'alb_1',
            activePhotoId: 'p_1',
            enableBreathPulse: false,
            nowMsProvider: () => nowFixed,
            onTakeControl: () => takeControlTapped = true,
            child: const ColoredBox(color: Color(0xFF22201E)),
          ),
        ),
        size: _kPhoneSize,
        disableAnimations: true,
      );

      expect(find.byKey(const Key('co_view_top_breath_bar')), findsOneWidget);
      expect(find.text('看这里'), findsOneWidget);
      expect(find.text('超喜欢'), findsOneWidget);
      expect(find.bySemanticsLabel('心动'), findsOneWidget);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);

      // 点击「换我来翻」接管主控权
      await tester.tap(find.byKey(const Key('co_view_take_control_btn')));
      await tester.pump(const Duration(milliseconds: 120));
      expect(takeControlTapped, isTrue);
      expect(pair.me.coViewState?.leaderMemberId, pair.me.myMemberId);

      // 切换微意象气泡为「超喜欢」并轻触画面中心发射归一化指尖涟漪
      await tester.tap(find.byKey(const Key('co_view_micro_bubble_1')));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 150));

      final ripples = pair.me.coViewState?.activeRipples ?? const [];
      expect(ripples, isNotEmpty);
      expect(ripples.last.clampedX, closeTo(0.5, 0.05));
      expect(ripples.last.clampedY, closeTo(0.5, 0.05));
      expect(ripples.last.label, '超喜欢');

      // 平板横屏同样精准投影且零溢出
      await _pumpAndCheckZeroOverflow(
        tester,
        Scaffold(
          body: CoupleCoViewOverlay(
            store: pair.me,
            theme: _makeTheme(),
            activeAlbumId: 'alb_1',
            activePhotoId: 'p_1',
            enableBreathPulse: false,
            child: const ColoredBox(color: Color(0xFF22201E)),
          ),
        ),
        size: _kTabletLandscapeSize,
        disableAnimations: true,
      );
    });
  });

  group('6. PhotoPinNotesOverlay · 纯净态 100% 隐藏与展开态长按落点微光批注', () {
    testWidgets('纯净态完全隐藏，展开态显示微光点并支持长按新建 <= 20 字彩蛋批注', (
      tester,
    ) async {
      final store = CoupleSpaceStore();
      addTearDown(store.dispose);
      await store.addPhoto(photoId: 'pin_p1', albumId: 'alb_1');
      await store.upsertPinNote(
        noteId: 'pin_existing',
        photoId: 'pin_p1',
        normalizedX: 0.35,
        normalizedY: 0.42,
        text: '你在这里偷笑',
      );

      // 1. 纯净态：100% 隐藏
      await _pumpAndCheckZeroOverflow(
        tester,
        Scaffold(
          body: PhotoPinNotesOverlay(
            store: store,
            theme: _makeTheme(),
            photoId: 'pin_p1',
            isChromeVisible: false,
            child: const ColoredBox(color: Color(0xFF1F1C19)),
          ),
        ),
        size: _kPhoneSize,
      );
      expect(find.byKey(const Key('pin_notes_overlay_active')), findsNothing);
      expect(find.byKey(const Key('pin_note_dot_pin_existing')), findsNothing);
      expect(find.text('你在这里偷笑'), findsNothing);

      // 2. 展开态：呈现微光点与气泡，并支持长按落点新建批注
      await _pumpAndCheckZeroOverflow(
        tester,
        Scaffold(
          body: PhotoPinNotesOverlay(
            store: store,
            theme: _makeTheme(),
            photoId: 'pin_p1',
            isChromeVisible: true,
            child: const ColoredBox(color: Color(0xFF1F1C19)),
          ),
        ),
        size: _kTabletLandscapeSize,
      );
      expect(find.byKey(const Key('pin_note_dot_pin_existing')), findsOneWidget);
      expect(find.text('你在这里偷笑'), findsOneWidget);

      await tester.longPressAt(const Offset(900, 480));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('pin_note_create_sheet')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('pin_note_text_field')),
        '海风吹乱了你的刘海',
      );
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const Key('pin_note_submit_btn')));
      await tester.pump(const Duration(milliseconds: 300));

      final notes = store.mergeEngine.pinNotesForPhoto('pin_p1');
      expect(notes.length, 2);
      expect(notes.last.text, '海风吹乱了你的刘海');
      expect(notes.last.text.runes.length, lessThanOrEqualTo(20));
    });
  });

  group('7. CouplePostcardExchangePanel + 双心 + 协作弹层 + 远端胶囊 + 双视角 100 事', () {
    testWidgets('全套明信片与协作组件在手机 390×844 与平板 1280×800 交互闭环且零溢出', (
      tester,
    ) async {
      final pair = await _createPairedStores();
      addTearDown(() {
        pair.me.dispose();
        pair.partner.dispose();
      });

      await pair.me.addPhoto(
        photoId: 'card_p1',
        albumId: 'alb_surprise',
        caption: '秘密筹备的生日海边',
      );
      await pair.partner.syncNow();
      // 伴侣先悄悄点心（形成「Ta 偷偷喜欢」）并写一条交换日记 + 投递远端胶囊 + 写百事感言
      await pair.partner.toggleDualHeart(photoId: 'card_p1', liked: true);
      await pair.partner.appendExchangeDiary(
        photoId: 'card_p1',
        entryId: 'mirrored_diary_entry',
        text: '这张夕阳我好喜欢',
        voiceBlobHash: 'voice_ta_01',
        voiceDurationMs: 6000,
      );
      await pair.partner.deliverRemoteTimeCapsule(
        capsuleId: 'cap_remote_1',
        title: '一周年悄悄信',
        unlockAtMs: DateTime.now().millisecondsSinceEpoch - 60000,
        sealedCiphertextB64: 'c2VhbGVkX2xldHRlcg==',
      );
      await pair.partner.upsertBucketPerspective(
        bucketItemId: 'bucket_01',
        note: '那天海风很咸但你笑得很甜',
        moodTag: '心动',
      );
      await pair.me.syncNow();
      await pair.me.configureAlbumCollab(
        albumId: 'alb_surprise',
        title: '生日惊喜盲盒',
        mode: AlbumCollabMode.surpriseBox,
      );

      Widget buildShowcase() {
        final capsule = pair.me.mergeEngine.capsules['cap_remote_1']!;
        return Scaffold(
          backgroundColor: _makeTheme().canvasBase,
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      DualFavoriteHeartButton(
                        theme: _makeTheme(),
                        store: pair.me,
                        photoId: 'card_p1',
                      ),
                      const SizedBox(width: 10),
                      Builder(
                        builder: (ctx) => ElevatedButton(
                          key: const Key('open_collab_sheet_test_btn'),
                          onPressed: () => showAlbumCollabModeSheet(
                            ctx,
                            store: pair.me,
                            theme: _makeTheme(),
                            albumId: 'alb_surprise',
                            albumTitle: '生日惊喜盲盒',
                          ),
                          child: const Text('协作模式'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  CouplePostcardExchangePanel(
                    store: pair.me,
                    theme: _makeTheme(),
                    photoId: 'card_p1',
                    legacyWhispers: const [
                      WhisperNote(
                        author: 'Ta',
                        text: '这张夕阳我好喜欢',
                        timeLabel: '16:08',
                        noteId: 'mirrored_diary_entry',
                      ),
                      WhisperNote(
                        author: '我',
                        text: '真正的配对前留言',
                        timeLabel: '10:00',
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  RemoteTimeCapsuleDeliveryCard(
                    store: pair.me,
                    theme: _makeTheme(),
                    capsule: capsule,
                  ),
                  const SizedBox(height: 12),
                  BucketDualPerspectiveCard(
                    store: pair.me,
                    theme: _makeTheme(),
                    bucketItemId: 'bucket_01',
                    itemNumber: 1,
                    title: '一起看一次海边日落',
                  ),
                ],
              ),
            ),
          ),
        );
      }

      await _pumpAndCheckZeroOverflow(
        tester,
        buildShowcase(),
        size: _kPhoneSize,
      );

      expect(find.text('配对前单人记忆'), findsOneWidget);
      expect(find.text('真正的配对前留言'), findsOneWidget);
      expect(find.text('这张夕阳我好喜欢'), findsOneWidget);

      // 1. 三态双心：从「Ta 偷偷喜欢」点亮为「金色双人挚爱」
      expect(find.text('Ta 偷偷喜欢'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dual_favorite_heart_btn')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(pair.me.dualHeartStateOf('card_p1'), DualHeartState.mutual);
      expect(find.text('金色双人挚爱'), findsOneWidget);

      // 2. 明信片交换日记写新留言 + 语音留声连播触发温柔已听邮戳
      await tester.enterText(
        find.byKey(const Key('postcard_diary_input')),
        '我也超级喜欢这一张！',
      );
      await tester.tap(find.byKey(const Key('postcard_send_diary_btn')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('我也超级喜欢这一张！'), findsOneWidget);

      await tester.tap(find.byKey(const Key('postcard_voice_playlist_btn')));
      await tester.pump(const Duration(milliseconds: 200));
      // R10：播放刚开始且尚未达标时绝不提前发送「我已听」回执
      expect(find.text('我已听'), findsNothing);
      // 消耗定时器完成模拟连播后才发出温柔已听邮戳
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.text('我已听'), findsOneWidget);

      // 3. 远端火漆时间胶囊启封
      final openCapsuleBtn = find.byKey(
        const Key('remote_capsule_open_btn_cap_remote_1'),
      );
      await tester.ensureVisible(openCapsuleBtn);
      await tester.tap(openCapsuleBtn);
      await tester.pump(const Duration(milliseconds: 200));
      expect(pair.me.mergeEngine.capsules['cap_remote_1']?.isOpened, isTrue);

      // 4. 双视角 100 事并排卡写入我的感言且保留伴侣感言
      expect(find.text('那天海风很咸但你笑得很甜'), findsOneWidget);
      final editBucketBtn = find.byKey(
        const Key('bucket_edit_my_note_bucket_01'),
      );
      await tester.ensureVisible(editBucketBtn);
      await tester.pump();
      await tester.tap(editBucketBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.enterText(
        find.byKey(const Key('bucket_my_note_field')),
        '下次还要牵手去同一片海',
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const Key('bucket_save_note_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(
        pair.me.mergeEngine.bucketRecords['bucket_01']?.hasBothPerspectives,
        isTrue,
      );

      // 5. 相册协作模式弹层：一键火漆揭晓惊喜盲盒
      final openCollabBtn = find.byKey(const Key('open_collab_sheet_test_btn'));
      await tester.ensureVisible(openCollabBtn);
      await tester.pump();
      await tester.tap(openCollabBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byKey(const Key('surprise_box_reveal_card')), findsOneWidget);
      await tester.tap(find.byKey(const Key('reveal_surprise_wax_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(
        pair.me.mergeEngine.albums['alb_surprise']?.isSealedSurprise,
        isFalse,
      );

      // 6. 平板横屏 1280×800 渲染零溢出
      await _pumpAndCheckZeroOverflow(
        tester,
        buildShowcase(),
        size: _kTabletLandscapeSize,
      );
    });
  });

  group('8. CouplePhotoApp + HomeShellPage + GallerySettingsSheet 主壳端到端接线', () {
    testWidgets(
      '手机 390×844 单人未配对 0 外联，经 GallerySettingsSheet 直达三大双人页面零溢出',
      (tester) async {
        await _setSurface(tester, _kPhoneSize);
        final lib = AlbumLibraryStore();
        final vault = VaultStore();
        final rituals = RitualsStore();
        final couple = CoupleSpaceStore(
          initialMemberId: 'mem_solo_e2e',
          initialDeviceId: 'dev_solo_e2e',
        );
        addTearDown(() {
          lib.dispose();
          vault.dispose();
          rituals.dispose();
          couple.dispose();
        });

        final errors = <FlutterErrorDetails>[];
        final oldHandler = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          await tester.pumpWidget(
            CouplePhotoApp(
              albumOverride: const AlbumModel(
                albumId: 'e2e_album_1',
                title: '初见海风',
                date: '2026.05.20',
                subtitle: '山海有期',
                coupleLabel: '林深 · 阿柠',
                coverPhotoId: '',
                closingLine: '岁岁同框',
                photos: <PhotoItem>[],
              ),
              libraryStoreOverride: lib,
              vaultStoreOverride: vault,
              ritualsStoreOverride: rituals,
              coupleSpaceStoreOverride: couple,
              launchIntentStreamOverride:
                  const Stream<Map<String, dynamic>>.empty(),
              skipIntro: true,
              maintenanceDelay: const Duration(hours: 1),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          // 单人未配对态 0 外联铁律
          expect(couple.syncStatus, CoupleSyncStatus.soloOffline);
          expect(couple.isSoloOffline, isTrue);
          expect(couple.activeTransport, isNull);
          expect(couple.trafficAudit.totalBytes, 0);

          // V11.1 3->1 聚合总入口：设置页 → 大一统「双人同框共管中心」→ 单人 0 外联公示与同步预检
          await tester.tap(find.byKey(const Key('home_settings_btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          final coupleCardFinder = find.byKey(
            const Key('settings_couple_co_management_card'),
          );
          expect(coupleCardFinder, findsOneWidget);
          await tester.ensureVisible(coupleCardFinder);
          await tester.pump(const Duration(milliseconds: 150));
          expect(find.text('未配对 · 单人纯离线'), findsOneWidget);
          expect(find.text('双人同框共管中心'), findsOneWidget);
          expect(
            find.byKey(const Key('settings_couple_sync_center_tile')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('settings_couple_activity_feed_tile')),
            findsNothing,
          );

          final hubTileFinder = find.byKey(
            const Key('settings_couple_space_hub_tile'),
          );
          await tester.ensureVisible(hubTileFinder);
          await tester.pump(const Duration(milliseconds: 120));
          await tester.tap(hubTileFinder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          expect(find.byType(CoupleCoManageCenterPage), findsOneWidget);
          expect(find.byType(CoupleSpaceHubPage), findsOneWidget);

          // 点击顶部状态胶囊查看「单人 0 字节外联公示」，并切入同步与审计详情
          await tester.tap(find.byKey(const Key('co_manage_status_pill')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(
            find.byKey(const Key('solo_zero_network_audit_sheet')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('solo_zero_network_banner')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('solo_preview_sync_audit_btn')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.byType(CoupleSyncCenterPage), findsOneWidget);
          expect(
            find.byKey(const Key('solo_zero_network_banner')),
            findsOneWidget,
          );

          // 返回火漆配对
          await tester.tap(find.byKey(const Key('solo_back_to_pairing_btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(CoupleSpaceHubPage), findsOneWidget);

          // 全程单人未配对 0 字节外联 + 0 overflow
          expect(couple.trafficAudit.totalBytes, 0);
          expect(errors, isEmpty);
        } finally {
          FlutterError.onError = oldHandler;
        }
      },
    );

    testWidgets(
      '平板横屏 1280×800 设置页呈右侧抽屉且 DeskFloatingNavRail 呼吸微点直达双人空间中枢',
      (tester) async {
        await _setSurface(tester, _kTabletLandscapeSize);
        final pair = await _createPairedStores();
        final lib = AlbumLibraryStore();
        final vault = VaultStore();
        final rituals = RitualsStore();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
          lib.dispose();
          vault.dispose();
          rituals.dispose();
        });

        final errors = <FlutterErrorDetails>[];
        final oldHandler = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          await tester.pumpWidget(
            CouplePhotoApp(
              albumOverride: const AlbumModel(
                albumId: 'e2e_tablet_album',
                title: '双人横屏画廊',
                date: '2026.06.01',
                subtitle: '山海并肩',
                coupleLabel: '林深 · 阿柠',
                coverPhotoId: '',
                closingLine: '岁岁同框',
                photos: <PhotoItem>[],
              ),
              libraryStoreOverride: lib,
              vaultStoreOverride: vault,
              ritualsStoreOverride: rituals,
              coupleSpaceStoreOverride: pair.me,
              launchIntentStreamOverride:
                  const Stream<Map<String, dynamic>>.empty(),
              skipIntro: true,
              maintenanceDelay: const Duration(hours: 1),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          // 左侧悬浮导航轨就绪；已配对常规态不在左轨重复挂双人空间按钮，由顶栏在线胶囊唯一承载
          expect(find.byType(DeskFloatingNavRail), findsOneWidget);
          expect(
            find.byKey(const Key('desk_rail_couple_space_btn')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('presence_pill_toggle_btn')),
            findsOneWidget,
          );

          // 平板横屏打开设置页：强制以右侧全高抽屉呈现且展示已配对动态副标题
          await tester.tap(find.byKey(const Key('home_settings_btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          expect(
            find.byKey(const Key('gallery_modal_side_drawer_surface')),
            findsOneWidget,
          );
          final tabletCoupleCard = find.byKey(
            const Key('settings_couple_co_management_card'),
          );
          await tester.ensureVisible(tabletCoupleCard);
          await tester.pump(const Duration(milliseconds: 120));
          expect(find.textContaining('已与 阿柠 共管'), findsOneWidget);

          // 关闭设置抽屉后，经顶栏唯一在线胶囊展开直达 CoupleSpaceHubPage
          await tester.tap(
            find.descendant(
              of: find.byKey(const Key('gallery_modal_side_drawer_surface')),
              matching: find.byIcon(Icons.close_rounded),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(find.byKey(const Key('presence_pill_space_btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          expect(find.byType(CoupleSpaceHubPage), findsOneWidget);
          expect(
            find.byKey(const Key('couple_hub_tablet_two_pane')),
            findsOneWidget,
          );
          expect(errors, isEmpty);
        } finally {
          FlutterError.onError = oldHandler;
        }
      },
    );
  });

  group('9. 单方面解绑后对方温柔感知与收口 UI（手机 390×844 与平板横屏 1280×800）', () {
    testWidgets(
      '手机 390×844：A 单方面解绑后 B 同屏浮层自动退出弹 Toast，同步中心与空间中枢展示告知卡并点「知道了」优雅收起',
      (tester) async {
        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });

        await pair.me.broadcastCoViewState(
          sessionId: 'cv_unbind_test',
          activeAlbumId: 'alb_1',
          activePhotoId: 'p_1',
        );

        var exitedCoView = false;
        final theme = _makeTheme();

        // 1) 同屏翻阅浮层挂载中
        await _pumpAndCheckZeroOverflow(
          tester,
          Scaffold(
            body: CoupleCoViewOverlay(
              store: pair.me,
              theme: theme,
              activeAlbumId: 'alb_1',
              activePhotoId: 'p_1',
              enableBreathPulse: false,
              onExitCoView: () => exitedCoView = true,
              child: const SizedBox.expand(),
            ),
          ),
          size: _kPhoneSize,
        );
        expect(find.byKey(const Key('co_view_top_breath_bar')), findsOneWidget);

        // 2) A（阿柠）单方面发起体面解绑 → B（林深）实时收到并收口
        await tester.runAsync(() async {
          await pair.partner.gracefulUnbind(keepCompleteLocalCopy: true);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(pair.me.isPaired, isFalse);
        expect(pair.me.hasUnreadPartnerUnboundNotice, isTrue);
        expect(exitedCoView, isTrue);
        expect(find.byKey(const Key('co_view_top_breath_bar')), findsNothing);
        expect(
          find.text('对方已解除双人绑定，全部本地回忆已完整保留'),
          findsOneWidget,
        );

        // 清理 Toast 后，打开同步中心验证告知卡
        GlassToast.dismiss();
        await tester.pump(const Duration(milliseconds: 300));

        await _pumpAndCheckZeroOverflow(
          tester,
          CoupleSyncCenterPage(store: pair.me, theme: theme),
          size: _kPhoneSize,
        );
        expect(
          find.byKey(const Key('partner_unbound_notice_card')),
          findsOneWidget,
        );
        expect(find.text('对方已解除双人绑定'), findsOneWidget);
        expect(find.textContaining('阿柠'), findsWidgets);
        expect(find.textContaining('完整保存在本机'), findsOneWidget);
        expect(
          find.byKey(const Key('solo_zero_network_banner')),
          findsOneWidget,
        );

        // 3) 打开空间中枢验证告知卡，并点击「知道了」优雅收起
        await _pumpAndCheckZeroOverflow(
          tester,
          CoupleSpaceHubPage(store: pair.me, theme: theme),
          size: _kPhoneSize,
        );
        expect(
          find.byKey(const Key('partner_unbound_notice_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('ack_partner_unbound_btn')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('ack_partner_unbound_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(pair.me.hasUnreadPartnerUnboundNotice, isFalse);
        expect(
          find.byKey(const Key('partner_unbound_notice_card')),
          findsNothing,
        );
      },
    );

    testWidgets(
      '平板横屏 1280×800：A 解绑后 B 导航轨微点轻示、设置页展示「阿柠 已解除双人绑定 · 查看详情」且一键直达空间中枢确认收起',
      (tester) async {
        await _setSurface(tester, _kTabletLandscapeSize);
        final pair = await _createPairedStores();
        final lib = AlbumLibraryStore();
        final vault = VaultStore();
        final rituals = RitualsStore();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
          lib.dispose();
          vault.dispose();
          rituals.dispose();
        });

        final errors = <FlutterErrorDetails>[];
        final oldHandler = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          await tester.pumpWidget(
            CouplePhotoApp(
              albumOverride: const AlbumModel(
                albumId: 'e2e_tablet_unbind',
                title: '双人横屏画廊',
                date: '2026.06.01',
                subtitle: '山海并肩',
                coupleLabel: '林深 · 阿柠',
                coverPhotoId: '',
                closingLine: '岁岁同框',
                photos: <PhotoItem>[],
              ),
              libraryStoreOverride: lib,
              vaultStoreOverride: vault,
              ritualsStoreOverride: rituals,
              coupleSpaceStoreOverride: pair.me,
              launchIntentStreamOverride:
                  const Stream<Map<String, dynamic>>.empty(),
              skipIntro: true,
              maintenanceDelay: const Duration(hours: 1),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          // A（阿柠）单方面解绑
          await tester.runAsync(() async {
            await pair.partner.gracefulUnbind(keepCompleteLocalCopy: true);
            await Future<void>.delayed(const Duration(milliseconds: 20));
          });
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          expect(pair.me.isPaired, isFalse);
          expect(pair.me.hasUnreadPartnerUnboundNotice, isTrue);

          // 左侧悬浮导航轨出现低饱和暖金解绑微点提示
          expect(
            find.byKey(const Key('desk_rail_partner_unbound_indicator')),
            findsOneWidget,
          );

          // 打开设置抽屉，校验副标题动态变为「阿柠 已解除双人绑定 · 查看详情」
          await tester.tap(find.byKey(const Key('home_settings_btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          expect(
            find.byKey(const Key('gallery_modal_side_drawer_surface')),
            findsOneWidget,
          );
          final coupleCard = find.byKey(
            const Key('settings_couple_co_management_card'),
          );
          await tester.ensureVisible(coupleCard);
          await tester.pump(const Duration(milliseconds: 120));
          expect(
            find.text('「阿柠 已解除双人绑定 · 查看详情」'),
            findsOneWidget,
          );
          expect(find.text('已解绑'), findsOneWidget);

          // 关闭设置抽屉，点击左侧轨微点一键进入双栏空间中枢查看并确认「知道了」
          await tester.tap(
            find.descendant(
              of: find.byKey(const Key('gallery_modal_side_drawer_surface')),
              matching: find.byIcon(Icons.close_rounded),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          await tester.tap(find.byKey(const Key('desk_rail_couple_space_btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          expect(find.byType(CoupleSpaceHubPage), findsOneWidget);
          expect(
            find.byKey(const Key('couple_hub_tablet_two_pane')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('partner_unbound_notice_card')),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const Key('ack_partner_unbound_btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(pair.me.hasUnreadPartnerUnboundNotice, isFalse);
          expect(
            find.byKey(const Key('partner_unbound_notice_card')),
            findsNothing,
          );

          // 返回主壳后左侧轨解绑指示已消隐
          await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(
            find.byKey(const Key('desk_rail_partner_unbound_indicator')),
            findsNothing,
          );
          expect(errors, isEmpty);
        } finally {
          FlutterError.onError = oldHandler;
        }
      },
    );
  });
}
