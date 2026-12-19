import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/couple_co_manage_center_page.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_motion.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/couple_postcard_exchange_panel.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/optical_surface_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'helpers/mock_sync_transport.dart';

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
const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);

const Size _kPhoneSize = Size(390, 844);
const Size _kNarrowPhoneSize = Size(320, 568);
const Size _kTabletPortraitSize = Size(768, 1024);
const Size _kTabletLandscapeSize = Size(1280, 800);

AdaptivePhotoTheme _makeTheme([
  GalleryThemeId id = GalleryThemeId.warmPaper,
]) => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: id,
  ambientTintEnabled: false,
);

/// 轻量包装既有 [CoupleSyncTransport]，以覆盖真实 LAN / LAN 传输种类映射。
class _KindOverrideTransport implements CoupleSyncTransport {
  _KindOverrideTransport(this._inner, this.overrideKind);

  final CoupleSyncTransport _inner;
  final SyncTransportKind overrideKind;

  @override
  SyncTransportKind get kind => overrideKind;

  @override
  String get transportId => _inner.transportId;

  @override
  SyncTransportConnectionState get connectionState => _inner.connectionState;

  @override
  bool get isConfigured => _inner.isConfigured;

  @override
  Stream<SyncTransportConnectionState> get connectionStateStream =>
      _inner.connectionStateStream;

  @override
  Stream<SyncEnvelopeV1> get inboundEnvelopes => _inner.inboundEnvelopes;

  @override
  Stream<CoViewState> get inboundCoViewSignals => _inner.inboundCoViewSignals;

  @override
  Stream<SyncTransportTrafficEvent> get trafficEvents => _inner.trafficEvents;

  @override
  Stream<List<SyncPeerPresence>> get discoveredPeers => _inner.discoveredPeers;

  @override
  Future<bool> connect(SyncTransportConfig config) => _inner.connect(config);

  @override
  Future<void> disconnect() => _inner.disconnect();

  @override
  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes) =>
      _inner.pushEnvelopes(envelopes);

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) => _inner.pullEnvelopes(sinceCursor: sinceCursor, limit: limit);

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) => _inner.uploadBlob(
    blobHash: blobHash,
    tier: tier,
    encryptedBytes: encryptedBytes,
  );

  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) => _inner.downloadBlob(blobHash: blobHash, tier: tier);

  @override
  Future<bool> sendCoViewSignal(CoViewState state) =>
      _inner.sendCoViewSignal(state);

  @override
  Future<bool> checkHealth() => _inner.checkHealth();

  @override
  Future<void> dispose() => _inner.dispose();
}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner, MockSyncRelayHub hub})>
_createPairedStores({
  int baseNowMs = 1766000000000,
  SyncTransportKind? transportKindOverride,
  bool attachSecondDeviceForMe = false,
}) async {
  var clock = baseNowMs;
  int nextNow() {
    clock += 1000;
    return clock;
  }

  final hub = MockSyncRelayHub(nowMsProvider: nextNow);
  final me = CoupleSpaceStore(
    initialMemberId: 'mem_linxi',
    initialDeviceId: 'dev_linxi_phone',
    initialDisplayName: '林夕',
    initialDeviceName: '我的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_ache',
    initialDeviceId: 'dev_ache_phone',
    initialDisplayName: '阿澈',
    initialDeviceName: '阿澈的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );

  final invite = await me.createWaxPairingInvite(spaceName: '京都秋日空间');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '阿澈');
  me.completePairingWithPartner(
    partnerMemberId: partner.myMemberId,
    partnerDisplayName: '阿澈',
    partnerDeviceId: partner.myDeviceId,
    partnerPublicKeyB64: partner.myPublicKeyB64,
    partnerDeviceName: '阿澈的手机',
    partnerFormFactor: DeviceFormFactor.phone,
  );

  CoupleSyncTransport tMe = hub.attachDevice(deviceId: me.myDeviceId);
  CoupleSyncTransport tTa = hub.attachDevice(deviceId: partner.myDeviceId);
  if (transportKindOverride != null) {
    tMe = _KindOverrideTransport(tMe, transportKindOverride);
    tTa = _KindOverrideTransport(tTa, transportKindOverride);
  }
  await me.connectTransport(tMe);
  await partner.connectTransport(tTa);

  if (attachSecondDeviceForMe) {
    final authPayload = await me.createSameAccountDeviceAuthPayload();
    if (authPayload != null) {
      final meTablet = CoupleSpaceStore(
        initialMemberId: 'mem_temp_tablet',
        initialDeviceId: 'dev_linxi_tablet',
        initialDisplayName: '林夕',
        initialDeviceName: '林夕的平板',
        initialFormFactor: DeviceFormFactor.tablet,
        nowMsProvider: nextNow,
      );
      await meTablet.joinAsMyAdditionalDevice(
        authPayload,
        deviceName: '林夕的平板',
        formFactor: DeviceFormFactor.tablet,
      );
      final tTab = hub.attachDevice(deviceId: meTablet.myDeviceId);
      await meTablet.connectTransport(tTab);
      await meTablet.syncNow();
      await me.syncNow();
      await partner.syncNow();
      meTablet.dispose();
    }
  }

  return (me: me, partner: partner, hub: hub);
}

Future<void> _setSurface(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _pumpHostAndOpenSheet(
  WidgetTester tester, {
  required CoupleSpaceStore store,
  required Size size,
  GalleryThemeId themeId = GalleryThemeId.warmPaper,
  double textScale = 1.0,
  bool disableAnimations = false,
  String albumId = 'alb_kyoto',
  String albumTitle = '京都秋日行',
  VoidCallback? onCopyEncryptedToken,
  VoidCallback? onSendWaxInvite,
  VoidCallback? onManageCoupleSpace,
}) async {
  await _setSurface(tester, size);
  final pack = GalleryThemePack.of(themeId);
  final theme = _makeTheme(themeId);
  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      debugShowCheckedModeBanner: false,
      theme: AppTheme.buildTheme(pack: pack),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: Scaffold(
        backgroundColor: theme.canvasBase,
        body: Center(
          child: Builder(
            builder: (ctx) => ElevatedButton(
              key: const Key('open_test_collab_card'),
              onPressed: () => showAlbumCollabModeSheet(
                ctx,
                store: store,
                theme: theme,
                albumId: albumId,
                albumTitle: albumTitle,
                onCopyEncryptedToken: onCopyEncryptedToken,
                onSendWaxInvite: onSendWaxInvite,
                onManageCoupleSpace: onManageCoupleSpace,
              ),
              child: const Text('打开协作卡'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.tap(find.byKey(const Key('open_test_collab_card')));
  await tester.pump();
  if (!disableAnimations) {
    await tester.pump(const Duration(milliseconds: 320));
  }
}

Future<List<FlutterErrorDetails>> _captureFlutterErrors(
  Future<void> Function() action,
) async {
  final errors = <FlutterErrorDetails>[];
  final oldHandler = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await action();
  } finally {
    FlutterError.onError = oldHandler;
  }
  return errors;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GlassToast.dismiss();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_hapticsChannel, (call) async => null);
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
        .setMockMethodCallHandler(_systemUxChannel, (call) async => null);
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
        .setMockMethodCallHandler(_systemUxChannel, null);
  });

  group('V11.5 模块 B · 平铺式大白话相册共享与权限卡', () {
    testWidgets('三档大白话模式点选即刻生效、真实 store 写入、惊喜筹备防泄露与现在送给 Ta 完整闭环', (
      tester,
    ) async {
      final paired = await _createPairedStores(
        transportKindOverride: SyncTransportKind.lan,
        attachSecondDeviceForMe: true,
      );
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
      });

      final errors = await _captureFlutterErrors(() async {
        await _pumpHostAndOpenSheet(
          tester,
          store: paired.me,
          size: _kPhoneSize,
          albumId: 'alb_kyoto',
          albumTitle: '京都秋日行',
        );

        // 1. 验证默认平铺 3 张大白话模式卡（无需展开折叠条、无需保存钮）与纯净底栏
        expect(find.byKey(const Key('album_collab_mode_sheet')), findsOneWidget);
        expect(find.text('共享《京都秋日行》'), findsOneWidget);
        expect(find.byKey(const Key('album_collab_close_btn')), findsOneWidget);
        expect(
          find.byKey(const Key('album_collab_mode_expanded_panel')),
          findsOneWidget,
        );
        expect(find.text('一起管理'), findsWidgets);
        expect(find.text('我来整理'), findsOneWidget);
        expect(find.text('偷偷准备惊喜'), findsOneWidget);
        expect(find.byKey(const Key('save_collab_mode_btn')), findsNothing);
        expect(find.text('复制加密信物'), findsNothing);
        expect(find.text('寄出火漆邀请'), findsNothing);
        expect(
          find.byKey(const Key('album_collab_sync_now_btn')),
          findsOneWidget,
        );
        expect(find.text('立即同步本相册'), findsOneWidget);
        expect(find.textContaining('林夕'), findsWidgets);
        expect(find.textContaining('阿澈'), findsWidgets);

        // 2. 点选「我来整理」立即写入 store（零保存确认钮）
        await tester.tap(
          find.byKey(const Key('collab_mode_option_curator_guarded')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 280));

        expect(
          paired.me.mergeEngine.albums['alb_kyoto']?.collabMode,
          AlbumCollabMode.curatorGuarded,
        );

        // 3. 点选「偷偷准备惊喜」立即写入并展开悬念语输入框与「现在送给 Ta」主钮
        await tester.tap(
          find.byKey(const Key('collab_mode_option_surprise_box')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('surprise_teaser_field')), findsOneWidget);
        expect(find.byKey(const Key('surprise_box_reveal_card')), findsOneWidget);
        expect(find.byKey(const Key('reveal_surprise_wax_btn')), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('surprise_teaser_field')),
          '京都枫叶秘密惊喜',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        final sealedMeta = paired.me.mergeEngine.albums['alb_kyoto'];
        expect(sealedMeta?.collabMode, AlbumCollabMode.surpriseBox);
        expect(sealedMeta?.isSealedSurprise, isTrue);
        expect(sealedMeta?.surpriseTeaserTitle, '京都枫叶秘密惊喜');

        // 惊喜筹备期同步不向伴侣泄露
        await paired.me.syncNow();
        await paired.partner.syncNow();
        expect(
          paired.partner.mergeEngine.albums['alb_kyoto']?.isSealedSurprise,
          isNot(true),
        );

        // 4. 点击「现在送给 Ta」，校验状态解封并成功推送给伴侣
        final revealBtn = find.byKey(const Key('reveal_surprise_wax_btn'));
        await tester.ensureVisible(revealBtn);
        await tester.pump();
        await tester.tap(revealBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          paired.me.mergeEngine.albums['alb_kyoto']?.isSealedSurprise,
          isFalse,
        );
        await paired.me.syncNow();
        await paired.partner.syncNow();
        expect(
          paired.partner.mergeEngine.albums['alb_kyoto']?.isSurpriseRevealed,
          isTrue,
        );
        expect(find.byKey(const Key('album_collab_mode_sheet')), findsNothing);
      });
      expect(errors, isEmpty);
    });

    testWidgets('我来整理权限拦截：非策展人无法篡改伴侣守护相册模式', (
      tester,
    ) async {
      final paired = await _createPairedStores();
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
      });

      // 由伴侣锁定该相册为「我来整理」
      await paired.partner.configureAlbumCollab(
        albumId: 'alb_guarded',
        title: '阿澈策展集',
        mode: AlbumCollabMode.curatorGuarded,
      );
      await paired.partner.syncNow();
      await paired.me.syncNow();
      expect(
        paired.me.mergeEngine.albums['alb_guarded']?.curatorMemberId,
        paired.partner.myMemberId,
      );

      final errors = await _captureFlutterErrors(() async {
        await _pumpHostAndOpenSheet(
          tester,
          store: paired.me,
          size: _kPhoneSize,
          albumId: 'alb_guarded',
          albumTitle: '阿澈策展集',
        );

        expect(
          find.byKey(const Key('collab_curator_guard_notice')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('collab_mode_option_equal')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // 真实 store 校验拦截：模式仍保持策展人守护
        expect(
          paired.me.mergeEngine.albums['alb_guarded']?.collabMode,
          AlbumCollabMode.curatorGuarded,
        );
      });
      expect(errors, isEmpty);
    });

    testWidgets('未配对温馨引导卡直达连线 + 已配对纯净底栏「立即同步本相册」真实同步', (
      tester,
    ) async {
      // 1. 未配对本地态：展示温馨引导卡与「一键去连线另一半」直达双人空间
      final soloStore = CoupleSpaceStore(
        initialMemberId: 'mem_solo',
        initialDeviceId: 'dev_solo_phone',
        initialDisplayName: '林夕',
        initialDeviceName: '我的手机',
      );
      addTearDown(soloStore.dispose);

      final soloErrors = await _captureFlutterErrors(() async {
        await _pumpHostAndOpenSheet(
          tester,
          store: soloStore,
          size: _kPhoneSize,
          albumTitle: '未配对相册',
        );

        expect(
          find.byKey(const Key('album_collab_unpaired_guide')),
          findsOneWidget,
        );
        expect(find.text('一键去连线另一半'), findsOneWidget);
        expect(find.text('复制加密信物'), findsNothing);
        expect(find.text('寄出火漆邀请'), findsNothing);

        await tester.tap(find.byKey(const Key('album_collab_go_pair_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(CoupleCoManageCenterPage), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
      expect(soloErrors, isEmpty);

      // 2. 已配对 LAN 态：底部唯一主钮「立即同步本相册」触发真实同步，不出现串台双钮
      final lanPair = await _createPairedStores(
        transportKindOverride: SyncTransportKind.lan,
      );
      addTearDown(() {
        lanPair.me.dispose();
        lanPair.partner.dispose();
      });

      final lanErrors = await _captureFlutterErrors(() async {
        await _pumpHostAndOpenSheet(
          tester,
          store: lanPair.me,
          size: _kPhoneSize,
          albumTitle: '京都秋日行',
        );
        expect(
          find.byKey(const Key('album_collab_sync_now_btn')),
          findsOneWidget,
        );
        expect(find.text('立即同步本相册'), findsOneWidget);
        expect(find.text('复制加密信物'), findsNothing);
        expect(find.text('寄出火漆邀请'), findsNothing);

        await tester.tap(find.byKey(const Key('album_collab_sync_now_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      });
      expect(lanErrors, isEmpty);
    });

    testWidgets('惊喜扩展动效与 reduceMotion 无过冲瞬切验证', (tester) async {
      final paired = await _createPairedStores();
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
      });

      // 1. 开启 reduceMotion：跳过 AnimatedSize 同步重排与 BackdropFilter，单帧瞬切惊喜区
      final reducedErrors = await _captureFlutterErrors(() async {
        await _pumpHostAndOpenSheet(
          tester,
          store: paired.me,
          size: _kPhoneSize,
          disableAnimations: true,
        );

        expect(
          find.descendant(
            of: find.byKey(const Key('album_collab_mode_sheet')),
            matching: find.byType(AnimatedSize),
          ),
          findsNothing,
        );
        expect(find.byType(BackdropFilter), findsNothing);

        await tester.tap(
          find.byKey(const Key('collab_mode_option_surprise_box')),
        );
        await tester.pump();
        expect(find.byKey(const Key('surprise_teaser_field')), findsOneWidget);

        await tester.tap(find.byKey(const Key('collab_mode_option_equal')));
        await tester.pump();
        expect(find.byKey(const Key('surprise_teaser_field')), findsNothing);
      });
      expect(reducedErrors, isEmpty);

      // 2. 关闭 reduceMotion：AnimatedSize 使用标准 AppMotion.quickSwitch
      final normalErrors = await _captureFlutterErrors(() async {
        await _pumpHostAndOpenSheet(
          tester,
          store: paired.me,
          size: _kPhoneSize,
          disableAnimations: false,
        );
        final normalAnimatedSize = tester.widget<AnimatedSize>(
          find
              .descendant(
                of: find.byKey(const Key('album_collab_mode_sheet')),
                matching: find.byType(AnimatedSize),
              )
              .first,
        );
        expect(normalAnimatedSize.duration, AppMotion.quickSwitch);
      });
      expect(normalErrors, isEmpty);
    });

    testWidgets('全 6 套主题适配（重点核验晨光奶白与静夜暖炭底色、OpticalRimOverlay 与关闭钮）', (
      tester,
    ) async {
      final paired = await _createPairedStores(
        transportKindOverride: SyncTransportKind.lan,
      );
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
      });

      for (final pack in GalleryThemePack.all) {
        final errors = await _captureFlutterErrors(() async {
          await _pumpHostAndOpenSheet(
            tester,
            store: paired.me,
            size: _kPhoneSize,
            themeId: pack.id,
          );
          final sheetFinder = find.byKey(const Key('album_collab_mode_sheet'));
          expect(sheetFinder, findsOneWidget);
          final container = tester.widget<Container>(sheetFinder);
          final decoration = container.decoration! as BoxDecoration;
          expect(decoration.color, pack.glassFillElevated);
          expect(
            find.descendant(
              of: sheetFinder,
              matching: find.byType(OpticalRimOverlay),
            ),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const Key('album_collab_close_btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(sheetFinder, findsNothing);
        });
        expect(errors, isEmpty, reason: '主题 ${pack.label} 不应产生异常');
      }
    });

    testWidgets('320×568 @1.5x 极端窄屏大字零溢出（含全展开三档模式、惊喜筹备与静夜暖炭）', (
      tester,
    ) async {
      final paired = await _createPairedStores(
        transportKindOverride: SyncTransportKind.lan,
        attachSecondDeviceForMe: true,
      );
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
      });

      await paired.me.configureAlbumCollab(
        albumId: 'alb_narrow',
        title: '京都秋日漫步与红叶记忆收藏夹',
        mode: AlbumCollabMode.surpriseBox,
        surpriseTeaserTitle: '这是一份超长悬念副标题用于测试极端窄屏不溢出',
      );

      for (final themeId in const <GalleryThemeId>[
        GalleryThemeId.warmPaper,
        GalleryThemeId.eveningCinema,
      ]) {
        final errors = await _captureFlutterErrors(() async {
          await _pumpHostAndOpenSheet(
            tester,
            store: paired.me,
            size: _kNarrowPhoneSize,
            themeId: themeId,
            textScale: 1.5,
            albumId: 'alb_narrow',
            albumTitle: '京都秋日漫步与红叶记忆收藏夹',
          );

          expect(
            find.byKey(const Key('album_collab_mode_expanded_panel')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('surprise_box_reveal_card')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('surprise_teaser_field')), findsOneWidget);
        });

        final overflowErrors = errors.where(
          (e) =>
              e.exceptionAsString().contains('RenderFlex overflowed') ||
              e.exceptionAsString().contains('overflowed by'),
        );
        expect(
          overflowErrors,
          isEmpty,
          reason:
              '320x568 @1.5x (${themeId.label}) 溢出: ${overflowErrors.map((e) => e.exceptionAsString()).join('\n')}',
        );
        expect(errors, isEmpty);
      }
    });

    testWidgets('平板横屏 1280×800 与平板竖屏 768×1024 居中 440dp 限宽精装浮窗 + 柔化背景无溢出', (
      tester,
    ) async {
      final paired = await _createPairedStores(
        transportKindOverride: SyncTransportKind.lan,
        attachSecondDeviceForMe: true,
      );
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
      });

      for (final size in const <Size>[
        _kTabletLandscapeSize,
        _kTabletPortraitSize,
      ]) {
        final errors = await _captureFlutterErrors(() async {
          await _pumpHostAndOpenSheet(
            tester,
            store: paired.me,
            size: size,
            themeId: GalleryThemeId.warmPaper,
          );

          final sheetFinder = find.byKey(const Key('album_collab_mode_sheet'));
          expect(sheetFinder, findsOneWidget);
          final rect = tester.getRect(sheetFinder);
          expect(
            rect.width,
            lessThanOrEqualTo(440.5),
            reason: '平板 $size 下协作浮窗宽度应受限于 440dp，实测 ${rect.width}',
          );
          expect(
            (rect.center.dx - size.width / 2).abs(),
            lessThanOrEqualTo(1.5),
            reason: '平板 $size 下协作浮窗应水平居中，实测 center=${rect.center.dx}',
          );
          expect(
            find.byType(BackdropFilter),
            findsNothing,
            reason: 'R1-U-26 已将协作浮窗升级为 120Hz 静态柔罩 FadeTransition，不再使用全屏实时 BackdropFilter',
          );
          final scrimFinder = find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).gradient is RadialGradient,
          );
          expect(scrimFinder, findsOneWidget, reason: '全屏静态柔罩层必须正常渲染');
          expect(
            find.ancestor(
              of: scrimFinder,
              matching: find.byType(FadeTransition),
            ),
            findsWidgets,
            reason: '静态柔罩层应通过 FadeTransition 渐显过渡',
          );
          expect(
            find.ancestor(
              of: scrimFinder,
              matching: find.byType(ScaleTransition),
            ),
            findsNothing,
            reason: '全屏静态柔罩必须位于 ScaleTransition 之外以避免入场缩放硬边缝隙',
          );
          expect(
            tester.getSize(scrimFinder),
            size,
            reason: '全屏静态柔罩层应始终铺满整个视口',
          );
          expect(
            find.ancestor(
              of: sheetFinder,
              matching: find.byType(ScaleTransition),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('album_collab_mode_expanded_panel')),
            findsOneWidget,
          );
        });
        expect(errors, isEmpty, reason: '平板 $size 不应产生布局异常');
      }
    });
  });
}
