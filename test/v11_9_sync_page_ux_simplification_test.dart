import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/couple_co_manage_center_page.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/services/sync/cloud_sync_transport.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/sync/webdav_sync_transport.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/qr_code_encoder.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _kSyncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const MethodChannel _kSyncEventsChannel = MethodChannel(
  'couple_photo_prototype/couple_sync_events',
);
const MethodChannel _kHapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);

Future<void> _drainAsyncAndFrames(
  WidgetTester tester, {
  int rounds = 4,
  Duration realDelay = const Duration(milliseconds: 50),
  Duration frameStep = const Duration(milliseconds: 120),
}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(realDelay));
    await tester.pump(frameStep);
  }
}

AdaptivePhotoTheme _makeTheme([
  GalleryThemeId id = GalleryThemeId.warmPaper,
]) {
  return AdaptivePhotoTheme.fromGalleryTheme(
    themeId: id,
    ambientTintEnabled: false,
  );
}

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final bright = math.max(l1, l2);
  final dark = math.min(l1, l2);
  return (bright + 0.05) / (dark + 0.05);
}

class _FakeNearbyLanTransport implements CoupleSyncTransport {
  final StreamController<SyncTransportConnectionState> _stateCtrl =
      StreamController<SyncTransportConnectionState>.broadcast();
  final StreamController<List<SyncPeerPresence>> _peersCtrl =
      StreamController<List<SyncPeerPresence>>.broadcast();
  final StreamController<SyncEnvelopeV1> _inboundCtrl =
      StreamController<SyncEnvelopeV1>.broadcast();
  final StreamController<CoViewState> _coViewCtrl =
      StreamController<CoViewState>.broadcast();
  final StreamController<SyncTransportTrafficEvent> _trafficCtrl =
      StreamController<SyncTransportTrafficEvent>.broadcast();

  SyncTransportConnectionState _state = SyncTransportConnectionState.connecting;
  List<SyncPeerPresence> _peers = const <SyncPeerPresence>[];

  @override
  SyncTransportKind get kind => SyncTransportKind.lan;

  @override
  String get transportId => 'fake_nearby_lan';

  @override
  SyncTransportConnectionState get connectionState => _state;

  @override
  bool get isConfigured => true;

  @override
  Stream<SyncTransportConnectionState> get connectionStateStream =>
      _stateCtrl.stream;

  @override
  Stream<List<SyncPeerPresence>> get discoveredPeers => _peersCtrl.stream;

  @override
  Stream<SyncEnvelopeV1> get inboundEnvelopes => _inboundCtrl.stream;

  @override
  Stream<CoViewState> get inboundCoViewSignals => _coViewCtrl.stream;

  @override
  Stream<SyncTransportTrafficEvent> get trafficEvents => _trafficCtrl.stream;

  void emitPeers(List<SyncPeerPresence> peers) {
    _peers = peers;
    if (!_peersCtrl.isClosed) {
      _peersCtrl.add(peers);
    }
  }

  @override
  Future<bool> connect(SyncTransportConfig config) async {
    _state = SyncTransportConnectionState.connecting;
    if (!_stateCtrl.isClosed) _stateCtrl.add(_state);
    if (_peers.isNotEmpty && !_peersCtrl.isClosed) {
      _peersCtrl.add(_peers);
    }
    return true;
  }

  @override
  Future<void> disconnect() async {
    _state = SyncTransportConnectionState.disconnected;
    if (!_stateCtrl.isClosed) _stateCtrl.add(_state);
  }

  @override
  Future<void> dispose() async {
    await _stateCtrl.close();
    await _peersCtrl.close();
    await _inboundCtrl.close();
    await _coViewCtrl.close();
    await _trafficCtrl.close();
  }

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    return SyncPullResult(
      envelopes: const <SyncEnvelopeV1>[],
      nextCursor: sinceCursor,
      hasMore: false,
    );
  }

  @override
  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes) async {
    return SyncPushResult(accepted: true, acceptedCount: envelopes.length);
  }

  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) async {
    return SyncBlobTransferResult(
      ok: false,
      blobHash: blobHash,
      tier: tier,
    );
  }

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    return SyncBlobTransferResult(
      ok: true,
      blobHash: blobHash,
      tier: tier,
      bytesTransferred: encryptedBytes.length,
    );
  }

  @override
  Future<bool> sendCoViewSignal(CoViewState state) async => false;

  @override
  Future<bool> checkHealth() async => true;
}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner})>
_createPairedStores() async {
  const int nowMs = 1776000000000;
  final me = CoupleSpaceStore(
    initialMemberId: 'mem_me',
    initialDeviceId: 'dev_me_phone',
    initialDisplayName: '林深',
    initialDeviceName: '林深的手机',
    nowMsProvider: () => nowMs,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_ta',
    initialDeviceId: 'dev_ta_phone',
    initialDisplayName: '阿柠',
    initialDeviceName: '阿柠的手机',
    nowMsProvider: () => nowMs + 1000,
  );
  final invite = await me.createWaxPairingInvite(spaceName: '海风与晚霞');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
  final receipt = partner.buildPartnerPairingReceipt()!;
  await me.completePairingWithReceiptAsync(receipt);
  return (me: me, partner: partner);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_kHapticsChannel, (_) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_kSyncEventsChannel, (_) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_kSyncChannel, (call) async {
          switch (call.method) {
            case 'getLocalLanAddress':
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'serverRunning': true,
                'host': '192.168.31.66',
                'port': 48720,
                'gateway': '192.168.31.1',
                'allLanIps': <String>['192.168.31.66'],
                'isLikelyEmulatorNat': false,
              };
            case 'listDiscoveredPeers':
              return <String, Object?>{
                'ok': true,
                'running': true,
                'host': '192.168.31.66',
                'port': 48720,
                'discoveredPeers': const <Map<String, Object?>>[],
              };
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            default:
              throw MissingPluginException('stubbed in test');
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_kSyncChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_kSyncEventsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_kHapticsChannel, null);
  });

  group('同步备份页极简易用重构回归验收', () {
    testWidgets(
      '彻底移除全部臃肿专业极客板块与黑话，核心开箱即用功能全可达（含附近伴侣一键连线、出示我的连线码纯净弹窗、同步习惯、我的其他设备与错误一键重试）',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });

        final fakeTransport = _FakeNearbyLanTransport();
        addTearDown(fakeTransport.dispose);
        await pair.me.connectTransport(
          fakeTransport,
          configOverride: SyncTransportConfig(
            spaceId: pair.me.space.spaceId,
            memberId: pair.me.myMemberId,
            deviceId: pair.me.myDeviceId,
          ),
        );

        String? connectedHost;
        int? connectedPort;
        List<String>? connectedCandidates;
        int addDeviceTapCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: pair.me,
              theme: _makeTheme(GalleryThemeId.warmPaper),
              localLanHostHint: '192.168.31.66',
              localLanPortHint: 48720,
              onAddMyDevice: () => addDeviceTapCount++,
              onConnectLanWithCandidates: (host, port, candidates) async {
                connectedHost = host;
                connectedPort = port;
                connectedCandidates = candidates;
                return false;
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        // 1. 断言旧臃肿专业极客 UI 板块与极客黑话彻底移除不渲染
        for (final forbiddenText in const <String>[
          '同步运行状态矩阵',
          '三档可插拔同步通道',
          '高级同步与安全审计',
          '开发者调试提示',
          '连接伴侣目标地址',
          '实时流量审计',
          '检查点与一致性自检',
          '物理 0 字节外联',
          '单人 0 外联',
          'OpLog',
          '坚果云',
          '群晖',
          'Nextcloud',
          '自定义网盘',
          '加密网盘',
          '备用同步通道',
          '异地云同步',
          '恢复云同步',
          '云盘',
        ]) {
          expect(
            find.textContaining(forbiddenText),
            findsNothing,
            reason: '极简同步页不得再渲染旧臃肿内容：$forbiddenText',
          );
        }
        for (final forbiddenKey in const <String>[
          'sync_advanced_section_card',
          'sync_advanced_section_toggle',
          'sync_advanced_section_panel',
          'sync_six_status_card',
          'sync_transport_config_card',
          'advanced_scan_lan_qr_btn',
          'lan_host_field',
          'lan_port_field',
          'sync_emulator_nat_guide',
          'traffic_audit_table_card',
          'checkpoint_consistency_card',
          'sync_standby_channels_section',
          'sync_standby_webdav_toggle',
          'sync_standby_cloud_toggle',
          'webdav_reauth_banner',
          'webdav_unreachable_banner',
          'cloud_readiness_status_badge',
          'sync_restore_cloud_banner',
        ]) {
          expect(
            find.byKey(Key(forbiddenKey)),
            findsNothing,
            reason: '旧极客控件 Key($forbiddenKey) 应已彻底删除',
          );
        }

        // 2. 断言核心开箱即用元素全部可见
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
        expect(find.text('立即同步'), findsWidgets);
        expect(find.text('扫码连线'), findsOneWidget);
        expect(find.text('出示我的连线码'), findsOneWidget);

        // 3. 模拟发现附近伴侣设备 -> 展示伴侣设备名 + 一键连线按钮（不暴露裸 IP:Port）
        fakeTransport.emitPeers(const <SyncPeerPresence>[
          SyncPeerPresence(
            deviceId: 'dev_ta_phone',
            memberId: 'mem_ta',
            deviceName: '阿柠的 iPhone',
            host: '192.168.31.88',
            port: 48720,
            candidateHosts: <String>['192.168.31.88', '192.168.43.1'],
          ),
        ]);
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.text('阿柠的 iPhone'), findsOneWidget);
        expect(find.textContaining('192.168.31.88'), findsNothing);
        final nearbyBtn = find.byKey(
          const Key('sync_nearby_peer_connect_btn_0'),
        );
        expect(nearbyBtn, findsOneWidget);
        await tester.tap(nearbyBtn);
        await tester.pump(const Duration(milliseconds: 250));

        expect(connectedHost, '192.168.31.88');
        expect(connectedPort, 48720);
        expect(connectedCandidates, contains('192.168.43.1'));

        // 连线失败后展示温和人话提示条 + 重试按钮
        expect(find.byKey(const Key('sync_inline_error_banner')), findsOneWidget);
        final retryBtn = find.byKey(const Key('sync_inline_retry_btn'));
        expect(retryBtn, findsOneWidget);
        connectedHost = null;
        await tester.tap(retryBtn);
        await tester.pump(const Duration(milliseconds: 250));
        expect(connectedHost, '192.168.31.88');

        // 4. 点开「出示我的连线码」纯净弹窗：展示真 ISO QR 码，不暴露 IP/端口/表单
        final showQrBtn = find.byKey(const Key('sync_show_my_lan_qr_btn'));
        await tester.ensureVisible(showQrBtn);
        await tester.tap(showQrBtn);
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
        final qrView = tester.widget<StandardQrCodeView>(
          find.byKey(const Key('lan_fallback_qr_card')),
        );
        expect(
          qrView.data,
          startsWith('lan://192.168.31.66:48720/${pair.me.space.spaceId}'),
        );
        expect(find.textContaining('192.168.31.66:48720'), findsNothing);
        expect(find.byKey(const Key('sync_qr_dialog_refresh_btn')), findsOneWidget);
        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsNothing);

        // 5. 切换同步习惯 + 点击「我的其他设备」
        final fullMirrorOpt = find.byKey(
          const Key('bandwidth_policy_wifi_full_mirror'),
        );
        await tester.ensureVisible(fullMirrorOpt);
        await tester.tap(fullMirrorOpt);
        await tester.pump(const Duration(milliseconds: 150));
        expect(
          pair.me.space.bandwidthPolicy,
          SyncBandwidthPolicy.wifiFullMirror,
        );

        final addDevBtn = find.byKey(const Key('sync_center_add_device_btn'));
        await tester.ensureVisible(addDevBtn);
        await tester.tap(addDevBtn);
        await tester.pump(const Duration(milliseconds: 100));
        expect(addDeviceTapCount, 1);

        // 排干 Toast 计时器
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      '全 6 套 GalleryThemePack × 3 档视口（390×844 / 320×568@1.5x / 1280×800）+ reduceMotion 均 0 溢出、0 异常且全按钮高对比不撞色',
      (tester) async {
        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });

        final viewports = <({String name, Size size, double textScale})>[
          (name: 'phone_390x844', size: const Size(390, 844), textScale: 1.0),
          (
            name: 'narrow_320x568_1.5x',
            size: const Size(320, 568),
            textScale: 1.5,
          ),
          (
            name: 'tablet_1280x800',
            size: const Size(1280, 800),
            textScale: 1.0,
          ),
        ];

        for (final themeId in GalleryThemeId.values) {
          final pack = GalleryThemePack.of(themeId);
          final theme = _makeTheme(themeId);

          // 对比度守卫：彻底杜绝红框同类背景/文字撞色（主按钮、次按钮、连线码描边按钮）
          expect(
            _contrastRatio(theme.controlActiveBg, theme.controlActiveFg),
            greaterThanOrEqualTo(4.0),
            reason: '${themeId.name} 主按钮前景色与背景色对比度不足',
          );
          expect(
            _contrastRatio(theme.surfaceSecondary, theme.textPrimary),
            greaterThanOrEqualTo(3.5),
            reason: '${themeId.name} 次按钮前景色与背景色对比度不足',
          );
          expect(
            _contrastRatio(theme.cardSurfaceBg, theme.textPrimary),
            greaterThanOrEqualTo(4.5),
            reason: '${themeId.name} 连线码辅助按钮前景色与背景色对比度不足',
          );

          for (final vp in viewports) {
            final errors = <FlutterErrorDetails>[];
            final prevOnError = FlutterError.onError;
            FlutterError.onError = (details) => errors.add(details);

            tester.view.devicePixelRatio = 1.0;
            tester.view.physicalSize = vp.size;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            try {
              await tester.pumpWidget(
                MaterialApp(
                  theme: AppTheme.buildTheme(pack: pack),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      textScaler: TextScaler.linear(vp.textScale),
                      disableAnimations: themeId == GalleryThemeId.graphiteSlate,
                    ),
                    child: child!,
                  ),
                  home: CoupleSyncCenterPage(
                    store: pair.me,
                    theme: theme,
                    onAddMyDevice: () {},
                    localLanHostHint: '192.168.31.66',
                    localLanPortHint: 48720,
                  ),
                ),
              );
              await tester.pump(const Duration(milliseconds: 220));
            } finally {
              FlutterError.onError = prevOnError;
            }

            expect(
              errors,
              isEmpty,
              reason: '${themeId.name} @ ${vp.name} 存在布局溢出或渲染异常: $errors',
            );
            expect(tester.takeException(), isNull);
            expect(
              find.byKey(const Key('sync_simple_sync_now_btn')),
              findsOneWidget,
            );
            expect(find.byKey(const Key('scan_lan_qr_btn')), findsOneWidget);
            expect(
              find.byKey(const Key('sync_show_my_lan_qr_btn')),
              findsOneWidget,
            );
            if (vp.size.width >= 1000) {
              expect(
                find.byKey(const Key('sync_center_tablet_two_pane')),
                findsOneWidget,
              );
            }
          }
        }

        // 顺带验证嵌入 CoupleCoManageCenterPage 同步 Tab 下同样极简无黑话、零溢出
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleCoManageCenterPage(
              store: pair.me,
              theme: _makeTheme(GalleryThemeId.warmPaper),
              initialTab: CoupleCoManageTab.sync,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(CoupleSyncCenterPage), findsOneWidget);
        expect(find.textContaining('物理 0 字节外联'), findsNothing);
        expect(find.textContaining('同步运行状态矩阵'), findsNothing);
        expect(find.textContaining('高级同步与安全审计'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      '「出示我的连线码」弹窗闭环：冷态自动起监听刷出二维码、切热点重开自动校准、弹窗内点刷新真更新、在途旧查询不覆盖新端口',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // 模拟冷态：先完成配对，再在挂载同步页前启用慢查询门控，制造 initState 旧查询在途竞态
        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });
        await pair.me.disconnectTransport(
          disposeTransport: true,
          preserveSavedTransportKind: true,
        );

        bool serverRunning = false;
        String currentHost = '';
        int currentPort = 0;
        List<String> currentIps = const <String>[];
        int getAddrCalls = 0;
        final Completer<Map<String, Object?>> slowInitialAddrCompleter =
            Completer<Map<String, Object?>>();

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_kSyncChannel, (call) async {
              switch (call.method) {
                case 'getLocalLanAddress':
                  getAddrCalls++;
                  if (getAddrCalls == 1) {
                    return slowInitialAddrCompleter.future;
                  }
                  return <String, Object?>{
                    'ok': true,
                    'serverRunning': serverRunning,
                    'host': currentHost,
                    'port': currentPort,
                    'gateway': '192.168.43.1',
                    'allLanIps': currentIps,
                    'isLikelyEmulatorNat': false,
                  };
                case 'startLanDiscoveryAndServer':
                  serverRunning = true;
                  if (currentHost.isEmpty) {
                    currentHost = '192.168.43.1';
                    currentPort = 48720;
                    currentIps = const <String>['192.168.43.1', '10.10.0.2'];
                  }
                  return <String, Object?>{
                    'ok': true,
                    'host': currentHost,
                    'port': currentPort,
                    'gateway': '192.168.43.1',
                    'allLanIps': currentIps,
                    'isLikelyEmulatorNat': false,
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'ok': true,
                    'running': serverRunning,
                    'host': currentHost,
                    'port': currentPort,
                    'allLanIps': currentIps,
                    'discoveredPeers': const <Map<String, Object?>>[],
                  };
                case 'stopLanService':
                  serverRunning = false;
                  return <String, Object?>{'ok': true};
                default:
                  throw MissingPluginException('stubbed in test');
              }
            });

        // 不传任何 localLanHostHint / localLanPortHint，完全走真实冷态诊断链路
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: pair.me,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));

        // 1) 冷态 + initState 旧查询仍在途时点击「出示我的连线码」
        final showQrBtn = find.byKey(const Key('sync_show_my_lan_qr_btn'));
        await tester.ensureVisible(showQrBtn);
        await tester.tap(showQrBtn);
        await tester.pump(const Duration(milliseconds: 120));

        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
        // 放行 initState 的旧慢查询（返回空冷态）：_pendingLocalLanRefresh 必须补拉最新已启动端口，绝不被旧查询覆盖卡死
        slowInitialAddrCompleter.complete(<String, Object?>{
          'ok': true,
          'serverRunning': false,
          'host': '',
          'port': 0,
          'allLanIps': const <String>[],
          'isLikelyEmulatorNat': false,
        });
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 250));

        // 弹窗应通过 _localLanRevision 自动刷新出真 ISO QR 码（含 candidateHosts）
        final qr1 = tester.widget<StandardQrCodeView>(
          find.byKey(const Key('lan_fallback_qr_card')),
        );
        expect(
          qr1.data,
          'lan://192.168.43.1:48720/${pair.me.space.spaceId}?hs=10.10.0.2',
        );

        // 2) 保持弹窗打开并模拟切到新热点 IP，点击弹窗内「刷新二维码」按钮验证 QR data 实时更新
        currentHost = '172.20.10.1';
        currentPort = 48731;
        currentIps = const <String>['172.20.10.1', '192.168.137.1'];
        final dialogRefreshBtn = find.byKey(
          const Key('sync_qr_dialog_refresh_btn'),
        );
        await tester.tap(dialogRefreshBtn);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 250));

        final qr2 = tester.widget<StandardQrCodeView>(
          find.byKey(const Key('lan_fallback_qr_card')),
        );
        expect(
          qr2.data,
          'lan://172.20.10.1:48731/${pair.me.space.spaceId}?hs=192.168.137.1',
        );

        // 关闭弹窗
        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsNothing);

        // 3) 再次切 Wi-Fi/热点后，直接重开「出示我的连线码」无需手动点刷新即自动校准为最新 IP
        currentHost = '192.168.88.5';
        currentPort = 48745;
        currentIps = const <String>['192.168.88.5'];
        await tester.tap(showQrBtn);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 250));

        final qr3 = tester.widget<StandardQrCodeView>(
          find.byKey(const Key('lan_fallback_qr_card')),
        );
        expect(qr3.data, 'lan://192.168.88.5:48745/${pair.me.space.spaceId}');

        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );
  });

  group('三大退回验收项深度闭环回归', () {
    CloudHttpResponse jsonCloudResp(int status, Map<String, Object?> body) {
      return CloudHttpResponse(
        statusCode: status,
        bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode(body))),
      );
    }

    CloudSyncTransport createScenarioCloudTransport({
      required String spaceId,
      required InMemoryCloudSessionCredentialStore credStore,
      required String Function() getScenario,
      required int nowMs,
    }) {
      final client = _MockCloudHttpClient((call) async {
        final scenario = getScenario();
        if (call.method == 'GET' && call.uri.path == CloudApiRoutes.healthPath) {
          return jsonCloudResp(200, <String, Object?>{
            'status': 'ok',
            'service': 'withyou-couple-sync',
            'apiVersion': 1,
            'protocolVersion': 1,
            'e2eeRequired': true,
            'zeroKnowledge': true,
            'r2DirectPresignEnabled': true,
            'serverTimeMs': nowMs,
          });
        }
        if (call.method == 'GET' &&
            call.uri.path == CloudApiRoutes.spaceQuotaPath(spaceId)) {
          if (scenario == 'bootstrap_valid') {
            return jsonCloudResp(200, <String, Object?>{
              'spaceId': spaceId,
              'usedBytes': 1024,
              'quotaBytes': 1024 * 1024 * 500,
              'remainingBytes': 1024 * 1024 * 500 - 1024,
              'blobCount': 1,
              'latestCursor': 1,
              'memberCount': 2,
              'activeDeviceCount': 2,
              'onlineWsCount': 1,
              'maxMembers': 2,
              'e2eeZeroKnowledge': true,
              'serverTimeMs': nowMs,
            });
          }
          if (scenario == 'expired') {
            return jsonCloudResp(401, const <String, Object?>{
              'error': 'TOKEN_EXPIRED',
              'message': 'Session expired',
            });
          }
          if (scenario == 'revoked') {
            return jsonCloudResp(403, const <String, Object?>{
              'error': 'DEVICE_REVOKED',
              'message': 'Device revoked',
            });
          }
          return jsonCloudResp(401, const <String, Object?>{
            'error': 'UNAUTHORIZED',
            'message': 'Authentication required',
          });
        }
        if (scenario == 'bootstrap_valid' &&
            call.method == 'GET' &&
            call.uri.path == CloudApiRoutes.spaceOpsPath(spaceId)) {
          return jsonCloudResp(200, <String, Object?>{
            'spaceId': spaceId,
            'sinceCursor': 0,
            'nextCursor': 0,
            'latestCursor': 0,
            'hasMore': false,
            'items': const <Object?>[],
            'serverTimeMs': nowMs,
          });
        }
        if (call.method == 'POST' &&
            call.uri.path == CloudApiRoutes.sessionRefreshPath) {
          if (scenario == 'revoked') {
            return jsonCloudResp(403, const <String, Object?>{
              'error': 'DEVICE_REVOKED',
              'message': 'Device revoked',
            });
          }
          return jsonCloudResp(401, const <String, Object?>{
            'error': 'TOKEN_EXPIRED',
            'message': 'Refresh token expired',
          });
        }
        return jsonCloudResp(401, const <String, Object?>{
          'error': 'UNAUTHORIZED',
        });
      });

      return CloudSyncTransport(
        httpClient: client,
        webSocketConnector: _NoopCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: () => nowMs,
        enableRealtimeWebSocket: false,
      );
    }

    Future<void> driveCloudFallbackScenario(
      WidgetTester tester, {
      required String scenarioName,
      required String expectedBadgeText,
      required CloudReadinessState expectedReadiness,
      required String photoIdFromMe,
      required String photoIdFromPartner,
    }) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const int nowMs = 1776100000000;
      final lanHub = _InMemoryLanHub(
        hostA: '192.168.43.10',
        portA: 48721,
        candidateIpsA: const <String>['192.168.43.10', '10.10.0.8'],
        hostB: '192.168.43.20',
        portB: 48722,
      )..install();
      addTearDown(() => tester.runAsync(lanHub.dispose));

      final credStore = InMemoryCloudSessionCredentialStore();
      final alice = CoupleSpaceStore(
        initialMemberId: 'mem_alice_$scenarioName',
        initialDeviceId: 'dev_alice_$scenarioName',
        initialDisplayName: '林深',
        initialDeviceName: '林深的手机',
        syncChannel: lanHub.channelA,
        cloudCredentialStore: credStore,
        nowMsProvider: () => nowMs,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'mem_bob_$scenarioName',
        initialDeviceId: 'dev_bob_$scenarioName',
        initialDisplayName: '阿柠',
        initialDeviceName: '阿柠的手机',
        syncChannel: lanHub.channelB,
        nowMsProvider: () => nowMs + 500,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);

      alice.debugLanTransportFactory = lanHub.createTransportA;
      bob.debugLanTransportFactory = lanHub.createTransportB;

      late final String spaceId;
      late final CloudSyncTransport cloudTransport;
      String currentScenario = 'bootstrap_valid';
      await tester.runAsync(() async {
        final invite = await alice.createWaxPairingInvite(spaceName: '落日与海');
        await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
        await alice.completePairingWithReceiptAsync(
          bob.buildPartnerPairingReceipt()!,
        );
        spaceId = alice.space.spaceId;

        cloudTransport = createScenarioCloudTransport(
          spaceId: spaceId,
          credStore: credStore,
          getScenario: () => currentScenario,
          nowMs: nowMs,
        );

        // 1) 建立历史 Cloud 配置（保存 cloudUrl 元数据），再切入未认证或会话过期态
        await alice.connectTransport(
          cloudTransport,
          configOverride: SyncTransportConfig(
            spaceId: spaceId,
            memberId: alice.myMemberId,
            deviceId: alice.myDeviceId,
            endpointUrl: 'https://relay-fallback.example.com',
            cloudBaseUrl: 'https://relay-fallback.example.com',
            sessionToken: 'bootstrap_tok',
            bandwidthPolicy: alice.space.bandwidthPolicy,
          ),
        );
        await credStore.clear(spaceId: spaceId);
        await cloudTransport.clearPersistedSession(spaceId: spaceId);
        currentScenario = scenarioName;
        await alice.connectTransport(
          cloudTransport,
          configOverride: SyncTransportConfig(
            spaceId: spaceId,
            memberId: alice.myMemberId,
            deviceId: alice.myDeviceId,
            endpointUrl: 'https://relay-fallback.example.com',
            cloudBaseUrl: 'https://relay-fallback.example.com',
            sessionToken: scenarioName == 'expired' ? 'expired_tok' : null,
            bandwidthPolicy: alice.space.bandwidthPolicy,
          ),
        );
      });
      addTearDown(() => tester.runAsync(cloudTransport.dispose));
      expect(alice.cloudReadinessState, expectedReadiness);
      expect(alice.canFallbackToLanFromCloud, isTrue);
      expect(alice.isCurrentDeviceRevoked, isFalse);
      expect(lanHub.startServerCallsA, 0);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(
            pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
          ),
          home: CoupleSyncCenterPage(
            store: alice,
            theme: _makeTheme(GalleryThemeId.warmPaper),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(
        find.byKey(const Key('cloud_readiness_status_badge')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('cloud_auth_error_banner')),
        findsNothing,
      );
      expect(find.textContaining(expectedBadgeText), findsNothing);
      final showQrBtn = find.byKey(const Key('sync_show_my_lan_qr_btn'));
      expect(showQrBtn, findsOneWidget);
      expect(find.byKey(const Key('scan_lan_qr_btn')), findsOneWidget);

      // 2) 真实点击「出示我的连线码」-> 触发 ensureLanListeningOrRescan 起服并弹出真 ISO 二维码
      await tester.ensureVisible(showQrBtn);
      await tester.tap(showQrBtn);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
      expect(lanHub.startServerCallsA, greaterThanOrEqualTo(1));
      expect(alice.activeTransport, isA<LanRealtimeTransport>());
      // 切起本地 LAN 回退监听时，原 Cloud 元数据必须完好保留不丢失
      expect(
        alice.savedTransportMeta['cloudUrl'],
        'https://relay-fallback.example.com',
      );

      final qrWidget = tester.widget<StandardQrCodeView>(
        find.byType(StandardQrCodeView),
      );
      final qrPayload = qrWidget.data;
      final parsedUri = Uri.parse(qrPayload);
      expect(parsedUri.scheme, 'lan');
      expect(parsedUri.host, '192.168.43.10');
      expect(parsedUri.port, 48721);
      expect(parsedUri.pathSegments.single, spaceId);
      expect(parsedUri.queryParameters['hs'], contains('10.10.0.8'));

      // 3) 伴侣 Bob 解析该二维码完成真实认证连线（核验 host/port/spaceIdHash），并真实双向同步照片记录
      await tester.runAsync(() async {
        final bobLan = lanHub.createTransportB();
        final candidateHosts = <String>[
          parsedUri.host,
          ...?parsedUri.queryParameters['hs']?.split(','),
        ];
        final connected = await bob.connectTransport(
          bobLan,
          configOverride: SyncTransportConfig(
            spaceId: parsedUri.pathSegments.single,
            memberId: bob.myMemberId,
            deviceId: bob.myDeviceId,
            lanHost: parsedUri.host,
            lanPort: parsedUri.port,
            lanCandidateHosts: candidateHosts,
            bandwidthPolicy: bob.space.bandwidthPolicy,
          ),
        );
        expect(connected, isTrue);
        expect(bob.hasLiveConnectedPeer, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(alice.hasLiveConnectedPeer, isTrue);

        // Alice -> Bob 真实同步照片记录
        await alice.addPhoto(
          photoId: photoIdFromMe,
          albumId: 'album_shared_fallback',
          caption: 'Cloud回退局域网传图-Alice',
          location: '洱海环路',
          takenAtMs: nowMs + 1000,
        );
        await alice.syncNow();
        await Future<void>.delayed(const Duration(milliseconds: 60));

        // Bob -> Alice 反向真实同步照片记录
        await bob.addPhoto(
          photoId: photoIdFromPartner,
          albumId: 'album_shared_fallback',
          caption: 'Cloud回退局域网传图-Bob',
          location: '双廊古镇',
          takenAtMs: nowMs + 2000,
        );
        await bob.syncNow();
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await tester.pump(const Duration(milliseconds: 160));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 160));

      expect(bob.mergeEngine.photos.containsKey(photoIdFromMe), isTrue);
      expect(
        bob.mergeEngine.photos[photoIdFromMe]!.caption,
        'Cloud回退局域网传图-Alice',
      );
      expect(alice.mergeEngine.photos.containsKey(photoIdFromPartner), isTrue);
      expect(
        alice.mergeEngine.photos[photoIdFromPartner]!.caption,
        'Cloud回退局域网传图-Bob',
      );

      await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    }

    testWidgets(
      '验收项1-A：Cloud 未认证态点击出示连线码真实起服出 ISO QR，伴侣扫码解析认证连线并双向传递照片记录',
      (tester) async {
        await driveCloudFallbackScenario(
          tester,
          scenarioName: 'healthy_no_session',
          expectedBadgeText: '等待设备授权',
          expectedReadiness: CloudReadinessState.backendReachableUnauthenticated,
          photoIdFromMe: 'photo_cloud_unauth_a',
          photoIdFromPartner: 'photo_cloud_unauth_b',
        );
      },
    );

    testWidgets(
      '验收项1-B：Cloud 会话过期态点击出示连线码真实起服出 ISO QR，伴侣扫码解析认证连线并双向传递照片记录',
      (tester) async {
        await driveCloudFallbackScenario(
          tester,
          scenarioName: 'expired',
          expectedBadgeText: '登录状态已过期',
          expectedReadiness: CloudReadinessState.sessionExpired,
          photoIdFromMe: 'photo_cloud_expired_a',
          photoIdFromPartner: 'photo_cloud_expired_b',
        );
      },
    );

    testWidgets(
      '验收项1-C：Cloud 设备吊销态严格遵守撤权红线，隐藏 LAN 出码/扫码入口、ensureLanListeningOrRescan 返回 false 且拒绝旁路连线传图',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const int nowMs = 1776150000000;
        final lanHub = _InMemoryLanHub(
          hostA: '192.168.43.10',
          portA: 48721,
          candidateIpsA: const <String>['192.168.43.10'],
          hostB: '192.168.43.20',
          portB: 48722,
        )..install();
        addTearDown(() => tester.runAsync(lanHub.dispose));

        final credStore = InMemoryCloudSessionCredentialStore();
        final alice = CoupleSpaceStore(
          initialMemberId: 'mem_alice_revoked',
          initialDeviceId: 'dev_alice_revoked',
          initialDisplayName: '林深',
          initialDeviceName: '林深的旧手机',
          syncChannel: lanHub.channelA,
          cloudCredentialStore: credStore,
          nowMsProvider: () => nowMs,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_bob_revoked',
          initialDeviceId: 'dev_bob_revoked',
          initialDisplayName: '阿柠',
          initialDeviceName: '阿柠的手机',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => nowMs + 500,
        );
        addTearDown(alice.dispose);
        addTearDown(bob.dispose);
        alice.debugLanTransportFactory = lanHub.createTransportA;
        bob.debugLanTransportFactory = lanHub.createTransportB;

        late final String spaceId;
        late final CloudSyncTransport cloudTransport;
        String scenario = 'bootstrap_valid';
        await tester.runAsync(() async {
          final invite = await alice.createWaxPairingInvite(spaceName: '星夜');
          await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
          await alice.completePairingWithReceiptAsync(
            bob.buildPartnerPairingReceipt()!,
          );
          spaceId = alice.space.spaceId;

          cloudTransport = createScenarioCloudTransport(
            spaceId: spaceId,
            credStore: credStore,
            getScenario: () => scenario,
            nowMs: nowMs,
          );

          await alice.connectTransport(
            cloudTransport,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              endpointUrl: 'https://relay-revoked.example.com',
              cloudBaseUrl: 'https://relay-revoked.example.com',
              sessionToken: 'bootstrap_tok',
              bandwidthPolicy: alice.space.bandwidthPolicy,
            ),
          );
          scenario = 'revoked';
          await alice.connectTransport(
            cloudTransport,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              endpointUrl: 'https://relay-revoked.example.com',
              cloudBaseUrl: 'https://relay-revoked.example.com',
              sessionToken: 'revoked_tok',
              bandwidthPolicy: alice.space.bandwidthPolicy,
            ),
          );
        });
        addTearDown(() => tester.runAsync(cloudTransport.dispose));

        expect(alice.cloudReadinessState, CloudReadinessState.deviceRevoked);
        expect(alice.isCurrentDeviceRevoked, isTrue);
        expect(alice.canFallbackToLanFromCloud, isFalse);

        // 1) Store 底层硬拦截：ensureLanListeningOrRescan 返回 false 且 0 次起服；旁路 connectTransport(LAN) 被拒绝
        await tester.runAsync(() async {
          expect(await alice.ensureLanListeningOrRescan(), isFalse);
          expect(lanHub.startServerCallsA, 0);

          final bypassLan = lanHub.createTransportA();
          final bypassConnected = await alice.connectTransport(
            bypassLan,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              lanHost: '192.168.43.20',
              lanPort: 48722,
            ),
          );
          expect(bypassConnected, isFalse);
          expect(lanHub.startServerCallsA, 0);
          expect(lanHub.sentFramesCount, 0);

          await alice.addPhoto(
            photoId: 'photo_revoked_must_not_sync',
            albumId: 'album_shared_revoked',
            caption: '吊销设备严禁同步',
          );
          await alice.syncNow();
        });
        expect(
          bob.mergeEngine.photos.containsKey('photo_revoked_must_not_sync'),
          isFalse,
        );

        // 2) UI 层严守撤权规则：隐藏 LAN 出码与扫码连线入口，展示撤权引导与本地安全退场入口
        var openedPairingHub = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: alice,
              theme: _makeTheme(GalleryThemeId.warmPaper),
              onOpenPairingHub: () => openedPairingHub = true,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(
          find.byKey(const Key('cloud_readiness_status_badge')),
          findsNothing,
        );
        expect(find.byKey(const Key('cloud_auth_error_banner')), findsNothing);
        expect(
          find.byKey(const Key('device_revoked_notice_banner')),
          findsOneWidget,
        );
        expect(find.textContaining('此设备的同步授权已移除'), findsWidgets);
        expect(find.byKey(const Key('sync_show_my_lan_qr_btn')), findsNothing);
        expect(find.byKey(const Key('scan_lan_qr_btn')), findsNothing);
        expect(find.byKey(const Key('sync_revoked_reauth_btn')), findsOneWidget);
        expect(
          find.byKey(const Key('sync_revoked_local_exit_btn')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('sync_revoked_reauth_btn')));
        await tester.pump(const Duration(milliseconds: 120));
        expect(openedPairingHub, isTrue);

        // 本地安全退场：清除本机失效授权，完整保留本地回忆，不向外发解绑信号
        await tester.tap(find.byKey(const Key('sync_revoked_local_exit_btn')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(alice.isPaired, isFalse);
        expect(lanHub.startServerCallsA, 0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'V12.0 仅局域网收敛回归：历史 WebDAV 失效/不可达/凭据缺失配置在 UI 上彻底零网盘入口，且点「出示我的连线码/立即同步」平滑切起局域网双向同步，保留底层 HTTPS 与 401/403 安全边界',
      (tester) async {
        // 1) 保留底层 WebDAV 传输层 HTTPS 强校与 401/403 边界精准识别（确保底层包不回归）
        expect(
          WebDavSyncTransport.isCredentialFailureCode(
            errorMessage: 'HTTP 401 Unauthorized',
          ),
          isTrue,
        );
        expect(
          WebDavSyncTransport.isCredentialFailureCode(errorCode: 'http_403'),
          isTrue,
        );
        expect(
          WebDavSyncTransport.isCredentialFailureCode(
            errorMessage: 'Synced 4012 photos successfully',
          ),
          isFalse,
        );
        const httpTestChannel = MethodChannel('test/v119_http_check');
        final httpDav = WebDavSyncTransport(channel: httpTestChannel);
        addTearDown(() => tester.runAsync(httpDav.dispose));
        final httpOk = await tester.runAsync(
          () => httpDav.connect(
            const SyncTransportConfig(
              spaceId: 'spc_http_check',
              memberId: 'mem_http',
              deviceId: 'dev_http',
              webdavBaseUrl: 'http://insecure.example.com/dav',
              webdavRootPath: '/withyou_sync',
            ),
          ),
        );
        expect(httpOk, isFalse);
        expect(httpDav.lastErrorCode, 'invalid_https_endpoint');

        // 2) 构造真实历史 WebDAV 持久化快照（含 401/403/凭据缺失/不可达历史）+ 本地积压照片
        const int nowMs = 1776200000000;
        final davHost = _InMemoryWebDavNativeHost(
          channelName: 'test/v119_webdav_removed_ui',
        )..install();
        addTearDown(davHost.uninstall);

        final lanHub = _InMemoryLanHub(
          hostA: '192.168.43.18',
          portA: 48728,
          candidateIpsA: const <String>['192.168.43.18'],
          hostB: '192.168.43.28',
          portB: 48729,
        )..install();
        addTearDown(() => tester.runAsync(lanHub.dispose));

        final aliceOrig = CoupleSpaceStore(
          initialMemberId: 'mem_dav_alice',
          initialDeviceId: 'dev_dav_alice',
          initialDisplayName: '林深',
          initialDeviceName: '林深的手机',
          syncChannel: davHost.channel,
          nowMsProvider: () => nowMs,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_dav_bob',
          initialDeviceId: 'dev_dav_bob',
          initialDisplayName: '阿柠',
          initialDeviceName: '阿柠的手机',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => nowMs + 500,
        );
        addTearDown(aliceOrig.dispose);
        addTearDown(bob.dispose);
        bob.debugLanTransportFactory = lanHub.createTransportB;

        late final String spaceId;
        late final Map<String, dynamic> snapshot;
        await tester.runAsync(() async {
          final invite = await aliceOrig.createWaxPairingInvite(
            spaceName: '纯局域网空间',
          );
          await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
          await aliceOrig.completePairingWithReceiptAsync(
            bob.buildPartnerPairingReceipt()!,
          );
          spaceId = aliceOrig.space.spaceId;

          final initDav = WebDavSyncTransport(channel: davHost.channel);
          final initOk = await aliceOrig.connectTransport(
            initDav,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: aliceOrig.myMemberId,
              deviceId: aliceOrig.myDeviceId,
              endpointUrl: 'https://dav.example.com/remote.php/dav/files/alice',
              webdavBaseUrl:
                  'https://dav.example.com/remote.php/dav/files/alice',
              webdavUsername: 'alice_old',
              webdavRootPath: '/withyou_sync',
              extra: const <String, Object?>{
                'webdavPassword': 'old_app_password',
              },
            ),
          );
          expect(initOk, isTrue);
          await aliceOrig.disconnectTransport(
            disposeTransport: true,
            preserveSavedTransportKind: true,
          );
          snapshot = aliceOrig.exportPersistenceSnapshot();
        });

        final coldAlice = CoupleSpaceStore(
          syncChannel: lanHub.channelA,
          nowMsProvider: () => nowMs + 2000,
        );
        coldAlice.debugLanTransportFactory = lanHub.createTransportA;
        addTearDown(coldAlice.dispose);
        await tester.runAsync(() async {
          coldAlice.importPersistenceSnapshot(snapshot);
          await coldAlice.addPhoto(
            photoId: 'photo_legacy_webdav_to_lan_1',
            albumId: 'album_shared_lan',
            caption: '旧网盘配置平滑切局域网直传',
            takenAtMs: nowMs + 2100,
          );
        });
        expect(coldAlice.space.transportKind, SyncTransportKind.webdav);
        expect(coldAlice.pendingOfflineOpCount, greaterThan(0));

        // 3) 6 主题 × 3 视口（含 320×568 @ 1.5x）验证 0 溢出 0 异常且彻底零网盘/云端入口
        final viewports = <({String name, Size size, double scale})>[
          (name: 'phone_390x844', size: const Size(390, 844), scale: 1.0),
          (name: 'narrow_320x568_1.5x', size: const Size(320, 568), scale: 1.5),
          (name: 'tablet_1280x800', size: const Size(1280, 800), scale: 1.0),
        ];
        for (final themeId in GalleryThemeId.values) {
          final pack = GalleryThemePack.of(themeId);
          final theme = _makeTheme(themeId);
          for (final vp in viewports) {
            final errors = <FlutterErrorDetails>[];
            final prevOnError = FlutterError.onError;
            FlutterError.onError = errors.add;
            tester.view.devicePixelRatio = 1.0;
            tester.view.physicalSize = vp.size;
            try {
              await tester.pumpWidget(
                MaterialApp(
                  theme: AppTheme.buildTheme(pack: pack),
                  builder: (ctx, child) => MediaQuery(
                    data: MediaQuery.of(ctx).copyWith(
                      textScaler: TextScaler.linear(vp.scale),
                    ),
                    child: child!,
                  ),
                  home: Scaffold(
                    body: SafeArea(
                      child: CoupleSyncCenterPage(
                        store: coldAlice,
                        theme: theme,
                        embedded: true,
                      ),
                    ),
                  ),
                ),
              );
              await tester.pump(const Duration(milliseconds: 120));
            } finally {
              FlutterError.onError = prevOnError;
            }
            expect(
              errors,
              isEmpty,
              reason: '${themeId.name}@${vp.name} 纯局域网同步页溢出或异常: $errors',
            );
            for (final forbiddenKey in const <String>[
              'sync_standby_channels_section',
              'webdav_reauth_banner',
              'webdav_unreachable_banner',
              'webdav_reauth_btn',
              'webdav_unreachable_retry_btn',
              'webdav_reauth_dialog',
              'cloud_readiness_status_badge',
              'sync_restore_cloud_banner',
            ]) {
              expect(find.byKey(Key(forbiddenKey)), findsNothing);
            }
            for (final forbiddenText in const <String>[
              '坚果云',
              '群晖',
              'Nextcloud',
              '自定义网盘',
              '加密网盘',
              '网盘授权已失效',
              '备用同步通道',
              '异地云同步',
            ]) {
              expect(find.textContaining(forbiddenText), findsNothing);
            }
            expect(find.textContaining('当前通道 · 局域网直连'), findsOneWidget);
            expect(
              tester
                  .widget<Text>(find.byKey(const Key('sync_simple_status_title')))
                  .data,
              '等待自动连线',
            );
          }
        }

        // 4) 点击「立即同步」与「出示我的连线码」-> 自动起局域网监听且与伴侣直连送达积压照片
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: Scaffold(
              body: SafeArea(
                child: CoupleSyncCenterPage(
                  store: coldAlice,
                  theme: _makeTheme(GalleryThemeId.warmPaper),
                  embedded: true,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 180));

        await tester.tap(find.byKey(const Key('sync_simple_sync_now_btn')));
        await _drainAsyncAndFrames(tester, rounds: 4);
        expect(coldAlice.activeTransport, isA<LanRealtimeTransport>());
        expect(lanHub.startServerCallsA, greaterThanOrEqualTo(1));

        await tester.ensureVisible(find.byKey(const Key('sync_show_my_lan_qr_btn')));
        await tester.tap(find.byKey(const Key('sync_show_my_lan_qr_btn')));
        await _drainAsyncAndFrames(tester, rounds: 4);
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
        final qrUri = Uri.parse(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
        );
        expect(qrUri.scheme, 'lan');
        expect(qrUri.host, '192.168.43.18');
        expect(qrUri.port, 48728);
        expect(qrUri.pathSegments.single, spaceId);

        await tester.runAsync(() async {
          final bobLan = lanHub.createTransportB();
          final ok = await bob.connectTransport(
            bobLan,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: bob.myMemberId,
              deviceId: bob.myDeviceId,
              lanHost: qrUri.host,
              lanPort: qrUri.port,
              bandwidthPolicy: bob.space.bandwidthPolicy,
            ),
          );
          expect(ok, isTrue);
          await coldAlice.syncNow();
          await Future<void>.delayed(const Duration(milliseconds: 60));
        });
        expect(coldAlice.pendingOfflineOpCount, 0);
        expect(
          bob.mergeEngine.photos.containsKey('photo_legacy_webdav_to_lan_1'),
          isTrue,
        );

        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      '验收项3-A：切网挂起、弹窗内刷新挂起、查询抛错与 serverRunning=false 均逐帧绝不渲染过期旧二维码且支持重试恢复',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });

        String currentHost = '192.168.1.10';
        int currentPort = 48720;
        bool currentRunning = true;
        bool throwOnQuery = false;
        Completer<Map<String, Object?>>? pendingQueryCompleter;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_kSyncChannel, (call) async {
              switch (call.method) {
                case 'getLocalLanAddress':
                  if (pendingQueryCompleter != null) {
                    return pendingQueryCompleter.future;
                  }
                  if (throwOnQuery) {
                    throw PlatformException(
                      code: 'LAN_QUERY_ERROR',
                      message: 'Simulated query failure',
                    );
                  }
                  return <String, Object?>{
                    'ok': currentRunning,
                    'serverRunning': currentRunning,
                    'host': currentRunning ? currentHost : '',
                    'port': currentRunning ? currentPort : 0,
                    'allLanIps': currentRunning
                        ? <String>[currentHost]
                        : const <String>[],
                    'isLikelyEmulatorNat': false,
                  };
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': currentRunning,
                    'host': currentRunning ? currentHost : '',
                    'port': currentRunning ? currentPort : 0,
                    'allLanIps': currentRunning
                        ? <String>[currentHost]
                        : const <String>[],
                    'isLikelyEmulatorNat': false,
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'ok': true,
                    'running': currentRunning,
                    'host': currentHost,
                    'port': currentPort,
                    'discoveredPeers': const <Map<String, Object?>>[],
                  };
                case 'stopLanService':
                  return <String, Object?>{'ok': true};
                default:
                  throw MissingPluginException('stubbed in test');
              }
            });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: pair.me,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        // ① 旧网段 192.168.1.10 成功出码并关闭弹窗
        final showQrBtn = find.byKey(const Key('sync_show_my_lan_qr_btn'));
        await tester.tap(showQrBtn);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(StandardQrCodeView), findsOneWidget);
        expect(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
          'lan://192.168.1.10:48720/${pair.me.space.spaceId}',
        );
        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsNothing);

        // ② 模拟切网后挂起新查询，重开弹窗 -> 逐帧 pump 多次断言旧码 192.168.1.10 绝不渲染
        final switchNetCompleter = Completer<Map<String, Object?>>();
        pendingQueryCompleter = switchNetCompleter;
        await tester.tap(showQrBtn);
        for (var frame = 0; frame < 5; frame++) {
          await tester.pump(const Duration(milliseconds: 60));
          expect(
            find.byType(StandardQrCodeView),
            findsNothing,
            reason: '切网查询挂起第 $frame 帧绝不能渲染过期旧二维码',
          );
          expect(find.text('正在生成连线码…'), findsOneWidget);
        }

        // 放行新网段 192.168.43.1 -> 渲染最新二维码
        pendingQueryCompleter = null;
        currentHost = '192.168.43.1';
        switchNetCompleter.complete(<String, Object?>{
          'ok': true,
          'serverRunning': true,
          'host': '192.168.43.1',
          'port': 48720,
          'allLanIps': const <String>['192.168.43.1'],
          'isLikelyEmulatorNat': false,
        });
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(StandardQrCodeView), findsOneWidget);
        expect(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
          'lan://192.168.43.1:48720/${pair.me.space.spaceId}',
        );

        // ③ 弹窗内点击「刷新二维码」并挂起 -> 逐帧断言码 A 立即消失，完成后渲染码 B
        final dialogRefreshCompleter = Completer<Map<String, Object?>>();
        pendingQueryCompleter = dialogRefreshCompleter;
        await tester.tap(find.byKey(const Key('sync_qr_dialog_refresh_btn')));
        for (var frame = 0; frame < 5; frame++) {
          await tester.pump(const Duration(milliseconds: 60));
          expect(
            find.byType(StandardQrCodeView),
            findsNothing,
            reason: '弹窗内点刷新挂起第 $frame 帧旧码 A 必须立即消失',
          );
        }
        pendingQueryCompleter = null;
        currentHost = '172.20.10.1';
        currentPort = 48731;
        dialogRefreshCompleter.complete(<String, Object?>{
          'ok': true,
          'serverRunning': true,
          'host': '172.20.10.1',
          'port': 48731,
          'allLanIps': const <String>['172.20.10.1'],
          'isLikelyEmulatorNat': false,
        });
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(StandardQrCodeView), findsOneWidget);
        expect(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
          'lan://172.20.10.1:48731/${pair.me.space.spaceId}',
        );

        // ④ 查询抛异常 -> 旧码 B 绝不回退展示，显示失败提示且可点重试
        throwOnQuery = true;
        await tester.tap(find.byKey(const Key('sync_qr_dialog_refresh_btn')));
        await _drainAsyncAndFrames(tester);
        expect(find.byType(StandardQrCodeView), findsNothing);
        expect(
          find.textContaining('暂未获取到可用局域网地址'),
          findsOneWidget,
        );

        // 查询返回 serverRunning: false -> 同样绝不渲染旧码
        throwOnQuery = false;
        currentRunning = false;
        await tester.tap(find.byKey(const Key('sync_qr_dialog_refresh_btn')));
        await _drainAsyncAndFrames(
          tester,
          rounds: 6,
          frameStep: const Duration(milliseconds: 150),
        );
        expect(find.byType(StandardQrCodeView), findsNothing);
        expect(
          find.textContaining('暂未获取到可用局域网地址'),
          findsOneWidget,
        );

        // 网络恢复后点击「刷新二维码」成功恢复出码
        currentRunning = true;
        currentHost = '192.168.50.2';
        currentPort = 48740;
        await tester.tap(find.byKey(const Key('sync_qr_dialog_refresh_btn')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(StandardQrCodeView), findsOneWidget);
        expect(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
          'lan://192.168.50.2:48740/${pair.me.space.spaceId}',
        );

        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      '验收项3-B：切换空间时旧空间慢查询晚到彻底丢弃，空间 B 查询未完成前绝不渲染空间 A 旧码，完成后只展示空间 B 最新确认码',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pairA = await _createPairedStores();
        final pairB = await _createPairedStores();
        addTearDown(() {
          pairA.me.dispose();
          pairA.partner.dispose();
          pairB.me.dispose();
          pairB.partner.dispose();
        });
        final String spaceIdA = pairA.me.space.spaceId;
        final String spaceIdB = pairB.me.space.spaceId;
        expect(spaceIdA, isNot(spaceIdB));

        final List<Completer<Map<String, Object?>>> queryCompleters =
            <Completer<Map<String, Object?>>>[];

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_kSyncChannel, (call) async {
              switch (call.method) {
                case 'getLocalLanAddress':
                  final c = Completer<Map<String, Object?>>();
                  queryCompleters.add(c);
                  return c.future;
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.88.6',
                    'port': 48745,
                    'allLanIps': const <String>['192.168.88.6'],
                    'isLikelyEmulatorNat': false,
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'ok': true,
                    'running': true,
                    'host': '192.168.88.6',
                    'port': 48745,
                    'discoveredPeers': const <Map<String, Object?>>[],
                  };
                case 'stopLanService':
                  return <String, Object?>{'ok': true};
                default:
                  throw MissingPluginException('stubbed in test');
              }
            });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: pairA.me,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        // 1) 在空间 A 打开弹窗，发起并挂起空间 A 的查询
        await tester.tap(find.byKey(const Key('sync_show_my_lan_qr_btn')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
        expect(queryCompleters, isNotEmpty);
        final spaceACompleters = List<Completer<Map<String, Object?>>>.of(
          queryCompleters,
        );

        // 2) 在空间 A 查询尚未完成时，合法解绑空间 A 并与新伴侣完成空间 B 配对（真实切换 spaceId）
        // 用伴侣侧（独立 syncChannel，不受主通道挂起影响）生成空间 B 邀请码，由 pairA.me 解绑后接受配对
        const partnerBChannel = MethodChannel('test/v119_space_b_partner');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(partnerBChannel, (call) async {
              if (call.method == 'getLocalLanAddress') {
                return <String, Object?>{
                  'ok': true,
                  'serverRunning': false,
                  'host': '',
                  'port': 0,
                  'allLanIps': const <String>[],
                  'isLikelyEmulatorNat': false,
                };
              }
              throw MissingPluginException('stubbed');
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(partnerBChannel, null);
        });
        final partnerBWithChannel = CoupleSpaceStore(
          initialMemberId: 'mem_ta_space_b_2',
          initialDeviceId: 'dev_ta_space_b_2',
          initialDisplayName: '小晴',
          initialDeviceName: '小晴的手机',
          syncChannel: partnerBChannel,
          nowMsProvider: () => 1776000010000,
        );
        addTearDown(partnerBWithChannel.dispose);
        await tester.runAsync(() async {
          final inviteB = await partnerBWithChannel.createWaxPairingInvite(
            spaceName: '山野来信',
          );
          await pairA.me.gracefulUnbind();
          await pairA.me.acceptWaxPairingInvite(inviteB, myDisplayName: '林深');
        });
        await tester.pump(const Duration(milliseconds: 120));
        final String realSpaceIdB = pairA.me.space.spaceId;
        expect(realSpaceIdB, isNot(spaceIdA));
        expect(pairA.me.isPaired, isTrue);
        expect(queryCompleters.length, greaterThan(spaceACompleters.length));
        final spaceBCompleter = queryCompleters.last;

        // 3) 此时空间 B 查询尚未完成，让所有旧空间 A 查询晚到返回有效端点 -> 必须彻底丢弃，绝不能把空间 A 的码渲染出来！
        for (final oldC in spaceACompleters) {
          if (!oldC.isCompleted) {
            oldC.complete(<String, Object?>{
              'ok': true,
              'serverRunning': true,
              'host': '192.168.1.99',
              'port': 48720,
              'allLanIps': const <String>['192.168.1.99'],
              'isLikelyEmulatorNat': false,
            });
          }
        }
        for (var frame = 0; frame < 4; frame++) {
          await tester.pump(const Duration(milliseconds: 60));
          expect(
            find.byType(StandardQrCodeView),
            findsNothing,
            reason: '空间 A 晚到查询结果绝不能在空间 B 未确认前渲染出二维码',
          );
        }

        // 4) 放行空间 B 的最新查询 -> 仅展示空间 B 的最新确认码
        spaceBCompleter.complete(<String, Object?>{
          'ok': true,
          'serverRunning': true,
          'host': '192.168.88.6',
          'port': 48745,
          'allLanIps': const <String>['192.168.88.6'],
          'isLikelyEmulatorNat': false,
        });
        await _drainAsyncAndFrames(tester);
        expect(find.byType(StandardQrCodeView), findsOneWidget);
        final qrB = tester.widget<StandardQrCodeView>(
          find.byType(StandardQrCodeView),
        );
        expect(qrB.data, 'lan://192.168.88.6:48745/$realSpaceIdB');
        expect(qrB.data, isNot(contains(spaceIdA)));

        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      '红队回归 P0-1：Cloud deviceRevoked 经退后台回前台与冷启快照恢复绝不洗白，严禁 LAN/WebDAV 偷跑与出站推包',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const int nowMs = 1776300000000;
        final lanHub = _InMemoryLanHub(
          hostA: '192.168.43.10',
          portA: 48721,
          candidateIpsA: const <String>['192.168.43.10'],
          hostB: '192.168.43.20',
          portB: 48722,
        )..install();
        addTearDown(() => tester.runAsync(lanHub.dispose));

        final davHost = _InMemoryWebDavNativeHost(
          channelName: 'test/v119_p0_1_dav_guard',
        )..install();
        addTearDown(davHost.uninstall);

        final credStore = InMemoryCloudSessionCredentialStore();
        final alice = CoupleSpaceStore(
          initialMemberId: 'mem_alice_p0_1',
          initialDeviceId: 'dev_alice_p0_1',
          initialDisplayName: '林深',
          initialDeviceName: '林深的旧机',
          syncChannel: lanHub.channelA,
          cloudCredentialStore: credStore,
          nowMsProvider: () => nowMs,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_bob_p0_1',
          initialDeviceId: 'dev_bob_p0_1',
          initialDisplayName: '阿柠',
          initialDeviceName: '阿柠的手机',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => nowMs + 500,
        );
        addTearDown(alice.dispose);
        addTearDown(bob.dispose);
        alice.debugLanTransportFactory = lanHub.createTransportA;

        late final String spaceId;
        String scenario = 'bootstrap_valid';
        final createdCloud = <CloudSyncTransport>[];
        addTearDown(() async {
          await tester.runAsync(() async {
            for (final c in createdCloud) {
              await c.dispose();
            }
          });
        });
        CloudSyncTransport makeCloud() {
          final t = createScenarioCloudTransport(
            spaceId: spaceId,
            credStore: credStore,
            getScenario: () => scenario,
            nowMs: nowMs,
          );
          createdCloud.add(t);
          return t;
        }

        late final Map<String, dynamic> revokedSnapshot;
        await tester.runAsync(() async {
          final invite = await alice.createWaxPairingInvite(spaceName: '长夜星火');
          await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
          await alice.completePairingWithReceiptAsync(
            bob.buildPartnerPairingReceipt()!,
          );
          spaceId = alice.space.spaceId;

          final t1 = makeCloud();
          await alice.connectTransport(
            t1,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              endpointUrl: 'https://relay-p0-1.example.com',
              cloudBaseUrl: 'https://relay-p0-1.example.com',
              sessionToken: 'valid_tok',
              bandwidthPolicy: alice.space.bandwidthPolicy,
            ),
          );
          scenario = 'revoked';
          await alice.connectTransport(
            t1,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              endpointUrl: 'https://relay-p0-1.example.com',
              cloudBaseUrl: 'https://relay-p0-1.example.com',
              sessionToken: 'revoked_tok',
              bandwidthPolicy: alice.space.bandwidthPolicy,
            ),
          );
          expect(alice.isCurrentDeviceRevoked, isTrue);
          expect(alice.canFallbackToLanFromCloud, isFalse);

          // 1) 真实退后台 + 回前台生命周期：即使无令牌重连 Cloud 也不得洗白为 backendReachableUnauthenticated
          scenario = 'healthy_no_session';
          final factories = <SyncTransportKind, CoupleSyncTransport Function()>{
            SyncTransportKind.cloud: makeCloud,
            SyncTransportKind.lan: lanHub.createTransportA,
            SyncTransportKind.webdav: () =>
                WebDavSyncTransport(channel: davHost.channel),
          };
          await alice.pauseTransportForBackground();
          expect(alice.isCurrentDeviceRevoked, isTrue);
          expect(alice.canFallbackToLanFromCloud, isFalse);
          expect(alice.cloudReadinessState, CloudReadinessState.deviceRevoked);

          final resumed = await alice.resumeTransportForForeground(factories);
          expect(resumed, isFalse);
          expect(alice.isCurrentDeviceRevoked, isTrue);
          expect(alice.canFallbackToLanFromCloud, isFalse);
          expect(alice.cloudReadinessState, CloudReadinessState.deviceRevoked);
          expect(await alice.ensureLanListeningOrRescan(), isFalse);
          expect(lanHub.startServerCallsA, 0);

          // 即使被吊销后添加离线记录，syncNow 与出站 flush 均严禁发包
          await alice.addPhoto(
            photoId: 'photo_p0_1_blocked',
            albumId: 'album_shared_p0_1',
            caption: '撤权后严禁出站',
          );
          final syncRes = await alice.syncNow();
          expect(syncRes.executed, isFalse);
          expect(syncRes.skippedReason, 'device_revoked');

          // 尝试旁路接入 WebDAV 同样严格被拦截
          final bypassDav = WebDavSyncTransport(channel: davHost.channel);
          final davBypassOk = await alice.connectTransport(
            bypassDav,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              webdavBaseUrl: 'https://dav-p0-1.example.com/dav',
              webdavUsername: 'alice',
              webdavRootPath: '/withyou_sync',
            ),
          );
          await bypassDav.dispose();
          expect(davBypassOk, isFalse);

          // 2) 导出持久化快照 -> 冷启恢复 + autoReconnectFromSavedMeta -> 仍严格吊销且禁止 LAN
          revokedSnapshot = alice.exportPersistenceSnapshot();
        });

        final coldAlice = CoupleSpaceStore(
          syncChannel: lanHub.channelA,
          cloudCredentialStore: credStore,
          nowMsProvider: () => nowMs + 5000,
        );
        addTearDown(coldAlice.dispose);
        coldAlice.debugLanTransportFactory = lanHub.createTransportA;

        await tester.runAsync(() async {
          coldAlice.importPersistenceSnapshot(revokedSnapshot);
          expect(coldAlice.isCurrentDeviceRevoked, isTrue);
          expect(coldAlice.canFallbackToLanFromCloud, isFalse);
          expect(
            coldAlice.cloudReadinessState,
            CloudReadinessState.deviceRevoked,
          );
          final reconnected = await coldAlice.autoReconnectFromSavedMeta(
            <SyncTransportKind, CoupleSyncTransport Function()>{
              SyncTransportKind.cloud: makeCloud,
              SyncTransportKind.lan: lanHub.createTransportA,
            },
          );
          expect(reconnected, isFalse);
          expect(coldAlice.isCurrentDeviceRevoked, isTrue);
          expect(coldAlice.canFallbackToLanFromCloud, isFalse);
          expect(await coldAlice.ensureLanListeningOrRescan(), isFalse);
          expect(lanHub.startServerCallsA, 0);
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: coldAlice,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.byKey(const Key('sync_show_my_lan_qr_btn')), findsNothing);
        expect(find.byKey(const Key('scan_lan_qr_btn')), findsNothing);
        expect(
          find.byKey(const Key('sync_revoked_local_exit_btn')),
          findsOneWidget,
        );

        // 本地退场活动流文案不得暴露 revoked_session 英文技术串
        await tester.tap(find.byKey(const Key('sync_revoked_local_exit_btn')));
        await _drainAsyncAndFrames(tester);
        expect(coldAlice.isPaired, isFalse);
        expect(
          coldAlice.aggregatedActivities.any(
            (a) => a.summaryText.contains('revoked_session'),
          ),
          isFalse,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      '红队回归 P2-1：活跃在线 CloudSyncTransport 会话过期时点击出示连线码直接起服回退 LAN 并双向传图',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const int nowMs = 1776310000000;
        final lanHub = _InMemoryLanHub(
          hostA: '192.168.43.15',
          portA: 48725,
          candidateIpsA: const <String>['192.168.43.15', '10.10.0.15'],
          hostB: '192.168.43.25',
          portB: 48726,
        )..install();
        addTearDown(() => tester.runAsync(lanHub.dispose));

        final credStore = InMemoryCloudSessionCredentialStore();
        final alice = CoupleSpaceStore(
          initialMemberId: 'mem_alice_live_exp',
          initialDeviceId: 'dev_alice_live_exp',
          initialDisplayName: '林深',
          initialDeviceName: '林深的手机',
          syncChannel: lanHub.channelA,
          cloudCredentialStore: credStore,
          nowMsProvider: () => nowMs,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_bob_live_exp',
          initialDeviceId: 'dev_bob_live_exp',
          initialDisplayName: '阿柠',
          initialDeviceName: '阿柠的手机',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => nowMs + 500,
        );
        addTearDown(alice.dispose);
        addTearDown(bob.dispose);
        alice.debugLanTransportFactory = lanHub.createTransportA;

        late final String spaceId;
        late final CloudSyncTransport liveCloud;
        String scenario = 'bootstrap_valid';
        await tester.runAsync(() async {
          final invite = await alice.createWaxPairingInvite(spaceName: '晴空集');
          await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
          await alice.completePairingWithReceiptAsync(
            bob.buildPartnerPairingReceipt()!,
          );
          spaceId = alice.space.spaceId;

          liveCloud = createScenarioCloudTransport(
            spaceId: spaceId,
            credStore: credStore,
            getScenario: () => scenario,
            nowMs: nowMs,
          );
          final ok = await alice.connectTransport(
            liveCloud,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              endpointUrl: 'https://relay-live-exp.example.com',
              cloudBaseUrl: 'https://relay-live-exp.example.com',
              sessionToken: 'live_valid_tok',
              bandwidthPolicy: alice.space.bandwidthPolicy,
            ),
          );
          expect(ok, isTrue);
          expect(alice.activeTransport, same(liveCloud));

          // 在活跃 CloudSyncTransport 上就地过期：保持 activeTransport 仍是 CloudSyncTransport！
          scenario = 'expired';
          await alice.syncNow();
        });
        addTearDown(() => tester.runAsync(liveCloud.dispose));

        expect(alice.activeTransport, isA<CloudSyncTransport>());
        expect(alice.cloudReadinessState, CloudReadinessState.sessionExpired);
        expect(alice.canFallbackToLanFromCloud, isTrue);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: alice,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        await tester.tap(find.byKey(const Key('sync_show_my_lan_qr_btn')));
        await _drainAsyncAndFrames(tester);

        expect(alice.activeTransport, isA<LanRealtimeTransport>());
        expect(
          alice.savedTransportMeta['cloudUrl'],
          'https://relay-live-exp.example.com',
        );
        final qr = tester.widget<StandardQrCodeView>(
          find.byType(StandardQrCodeView),
        );
        final uri = Uri.parse(qr.data);
        expect(uri.host, '192.168.43.15');
        expect(uri.port, 48725);
        expect(uri.pathSegments.single, spaceId);

        await tester.runAsync(() async {
          final bobLan = lanHub.createTransportB();
          final ok = await bob.connectTransport(
            bobLan,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: bob.myMemberId,
              deviceId: bob.myDeviceId,
              lanHost: uri.host,
              lanPort: uri.port,
              bandwidthPolicy: bob.space.bandwidthPolicy,
            ),
          );
          expect(ok, isTrue);
          await alice.addPhoto(
            photoId: 'photo_live_cloud_fallback_1',
            albumId: 'album_live_fallback',
            caption: '在线Cloud过期直接切LAN传图',
          );
          await alice.syncNow();
        });
        await _drainAsyncAndFrames(tester);
        expect(
          bob.mergeEngine.photos.containsKey('photo_live_cloud_fallback_1'),
          isTrue,
        );

        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      '红队回归 P1-3：本地合并引擎吊销且非 Cloud 上下文时，顶栏与主卡统一显示撤权提示绝不自相矛盾',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });

        // 在非 Cloud（默认 LAN）上下文下，由本地 mergeEngine 标记当前设备已吊销
        pair.me.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_local_revoke_self',
            spaceId: pair.me.space.spaceId,
            authorMemberId: pair.me.myMemberId,
            deviceId: 'dev_main_device',
            hlc: const HlcTimestamp(
              physicalMs: 1776000009000,
              logicalCounter: 1,
              deviceId: 'dev_main_device',
            ),
            type: SyncOpType.deviceRevoke,
            entityId: pair.me.myDeviceId,
            layer: SpaceIsolationLayer.shared,
            payload: <String, Object?>{
              'targetDeviceId': pair.me.myDeviceId,
              'memberId': pair.me.myMemberId,
            },
          ),
        );
        expect(pair.me.isCurrentDeviceRevoked, isTrue);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: Scaffold(
              body: SafeArea(
                child: CoupleSyncCenterPage(
                  store: pair.me,
                  theme: _makeTheme(GalleryThemeId.warmPaper),
                  embedded: true,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.textContaining('此设备的同步授权已被移除'), findsOneWidget);
        expect(
          tester
              .widget<Text>(find.byKey(const Key('sync_simple_status_title')))
              .data,
          '此设备的同步授权已移除',
        );
        expect(
          find.byKey(const Key('device_revoked_notice_banner')),
          findsOneWidget,
        );
        expect(find.textContaining('已连上'), findsNothing);
        expect(find.textContaining('等待自动连线'), findsNothing);
        expect(find.textContaining('已连接加密网盘'), findsNothing);
        expect(find.byKey(const Key('sync_show_my_lan_qr_btn')), findsNothing);
        expect(find.byKey(const Key('scan_lan_qr_btn')), findsNothing);
        expect(
          find.byKey(const Key('sync_main_lan_status_strip')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('sync_revoked_local_exit_btn')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      '红队回归 P1-1：弹窗打开前在途旧查询被 _localLanQuerySeq 作废绝不复活，空 host 不借缓存复活旧码，busy 结束后自动补拉点亮',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });

        final oldInFlightCompleter = Completer<Map<String, Object?>>();
        final startServerGate = Completer<Map<String, Object?>>();
        int addrCallCount = 0;
        bool returnEmptyHost = false;
        String latestHost = '192.168.43.88';

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_kSyncChannel, (call) async {
              switch (call.method) {
                case 'getLocalLanAddress':
                  addrCallCount++;
                  if (addrCallCount == 1) {
                    // initState 发出的旧网段慢查询（在打开弹窗前已在途）
                    return oldInFlightCompleter.future;
                  }
                  if (returnEmptyHost) {
                    return <String, Object?>{
                      'ok': true,
                      'serverRunning': true,
                      'host': '',
                      'port': 48720,
                      'allLanIps': const <String>[],
                      'isLikelyEmulatorNat': false,
                    };
                  }
                  return <String, Object?>{
                    'ok': true,
                    'serverRunning': true,
                    'host': latestHost,
                    'port': 48720,
                    'allLanIps': <String>[latestHost],
                    'isLikelyEmulatorNat': false,
                  };
                case 'startLanDiscoveryAndServer':
                  if (!startServerGate.isCompleted) {
                    return startServerGate.future;
                  }
                  return <String, Object?>{
                    'ok': true,
                    'serverRunning': true,
                    'host': latestHost,
                    'port': 48720,
                    'allLanIps': <String>[latestHost],
                    'isLikelyEmulatorNat': false,
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'ok': true,
                    'running': true,
                    'host': returnEmptyHost ? '' : latestHost,
                    'port': 48720,
                    'discoveredPeers': const <Map<String, Object?>>[],
                  };
                case 'stopLanService':
                  return <String, Object?>{'ok': true};
                default:
                  throw MissingPluginException('stubbed in test');
              }
            });

        // 即使传入了历史 localLanHostHint，切网返回空 host 时也绝不可借 Hint 复活旧码
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: pair.me,
              theme: _makeTheme(GalleryThemeId.warmPaper),
              localLanHostHint: '192.168.1.10',
              localLanPortHint: 48720,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(addrCallCount, 1);

        // 1) 在 initState 旧查询在途时打开弹窗（触发 _handleRefreshNearby 等待 startServerGate）
        await tester.tap(find.byKey(const Key('sync_show_my_lan_qr_btn')));
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);

        // 在 ensureLanListeningOrRescan() 等待期间，放行旧网段查询返回 192.168.1.10 -> 必须被 _localLanQuerySeq 作废，逐帧不渲染！
        oldInFlightCompleter.complete(<String, Object?>{
          'ok': true,
          'serverRunning': true,
          'host': '192.168.1.10',
          'port': 48720,
          'allLanIps': const <String>['192.168.1.10'],
          'isLikelyEmulatorNat': false,
        });
        for (var f = 0; f < 4; f++) {
          await tester.pump(const Duration(milliseconds: 60));
          expect(
            find.byType(StandardQrCodeView),
            findsNothing,
            reason: '弹窗打开前在途旧网段查询第 $f 帧必须被代次作废，绝不可复活旧二维码',
          );
        }

        // 放行新起服与新代次查询 -> 渲染最新 192.168.43.88
        startServerGate.complete(<String, Object?>{
          'ok': true,
          'serverRunning': true,
          'host': '192.168.43.88',
          'port': 48720,
          'allLanIps': const <String>['192.168.43.88'],
          'isLikelyEmulatorNat': false,
        });
        await _drainAsyncAndFrames(tester);
        expect(find.byType(StandardQrCodeView), findsOneWidget);
        expect(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
          'lan://192.168.43.88:48720/${pair.me.space.spaceId}',
        );

        // 2) 切网瞬间 serverRunning==true 但 host=='' 且 allLanIps==[] -> 绝不借 active.boundHost 或 localLanHostHint 复活旧码！
        returnEmptyHost = true;
        await tester.tap(find.byKey(const Key('sync_qr_dialog_refresh_btn')));
        await _drainAsyncAndFrames(tester);
        expect(find.byType(StandardQrCodeView), findsNothing);
        expect(find.textContaining('暂未获取到可用局域网地址'), findsOneWidget);

        // 恢复网络并关闭弹窗
        returnEmptyHost = false;
        latestHost = '192.168.99.2';
        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump(const Duration(milliseconds: 300));

        // 3) busy 态（连线中）打开弹窗 -> 先等待，连线结束自动补拉并点亮弹窗绝不卡死
        final busyConnectGate = Completer<bool>();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: pair.me,
              theme: _makeTheme(GalleryThemeId.warmPaper),
              onConnectLanWithCandidates: (h, p, c) => busyConnectGate.future,
            ),
          ),
        );
        await _drainAsyncAndFrames(tester);

        // 借助发现附近伴侣触发 _connecting == true
        final fakeBusyTransport = _FakeNearbyLanTransport();
        addTearDown(fakeBusyTransport.dispose);
        await tester.runAsync(() async {
          await pair.me.connectTransport(
            fakeBusyTransport,
            configOverride: SyncTransportConfig(
              spaceId: pair.me.space.spaceId,
              memberId: pair.me.myMemberId,
              deviceId: pair.me.myDeviceId,
            ),
          );
        });
        fakeBusyTransport.emitPeers(const <SyncPeerPresence>[
          SyncPeerPresence(
            deviceId: 'dev_ta_busy',
            memberId: 'mem_ta',
            deviceName: '阿柠的手机',
            host: '192.168.99.8',
            port: 48720,
          ),
        ]);
        await tester.pump(const Duration(milliseconds: 120));

        // 点击一键连线进入 busy 态，随后点击「出示我的连线码」
        await tester.tap(find.byKey(const Key('sync_nearby_peer_connect_btn_0')));
        await tester.pump(const Duration(milliseconds: 80));
        final showQrBtn = find.byKey(const Key('sync_show_my_lan_qr_btn'));
        await tester.ensureVisible(showQrBtn);
        await tester.tap(showQrBtn);
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
        expect(find.byType(StandardQrCodeView), findsNothing);
        expect(find.text('正在生成连线码…'), findsOneWidget);

        // 结束连线 busy 态 -> 弹窗应自动补拉并点亮最新二维码 192.168.99.2
        busyConnectGate.complete(false);
        await _drainAsyncAndFrames(tester);
        expect(find.byType(StandardQrCodeView), findsOneWidget);
        expect(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
          'lan://192.168.99.2:48720/${pair.me.space.spaceId}',
        );

        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

  });

  group('V11.8-5185 三项 P1 退回修复正向验收（12 条全覆盖）', () {
    testWidgets(
      'P1-1 正向复现：二维码弹窗打开期间关闭 Wi-Fi 收到断网 lan_network_changed 旧码立即消失，恢复 Wi-Fi 后自动恢复出码',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final lanHub = _InMemoryLanHub(
          hostA: '192.168.31.10',
          portA: 48721,
          candidateIpsA: const <String>['192.168.31.10'],
          hostB: '192.168.31.20',
          portB: 48722,
        )..install();
        addTearDown(() => tester.runAsync(lanHub.dispose));

        const int nowMs = 1776200000000;
        final alice = CoupleSpaceStore(
          initialMemberId: 'mem_p11_a',
          initialDeviceId: 'dev_p11_a',
          initialDisplayName: '林深',
          syncChannel: lanHub.channelA,
          nowMsProvider: () => nowMs,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_p11_b',
          initialDeviceId: 'dev_p11_b',
          initialDisplayName: '阿柠',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => nowMs + 500,
        );
        alice.debugLanTransportFactory = lanHub.createTransportA;
        bob.debugLanTransportFactory = lanHub.createTransportB;
        addTearDown(() {
          alice.dispose();
          bob.dispose();
        });

        await tester.runAsync(() async {
          final invite = await alice.createWaxPairingInvite(spaceName: '海风P1-1');
          await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
          await alice.completePairingWithReceiptAsync(
            bob.buildPartnerPairingReceipt()!,
          );
          await alice.ensureLanListeningOrRescan();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: alice,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        await _drainAsyncAndFrames(tester);

        await tester.tap(find.byKey(const Key('sync_show_my_lan_qr_btn')));
        await _drainAsyncAndFrames(tester);
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
        expect(find.byType(StandardQrCodeView), findsOneWidget);
        expect(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
          contains('lan://192.168.31.10:48721/'),
        );

        // 弹窗保持打开期间，模拟关闭 Wi-Fi：网卡无 IPv4，原生派发断网 lan_network_changed
        lanHub.hostA = '';
        lanHub.candidateIpsA = const <String>[];
        lanHub.emitNetworkChangedA(
          host: '',
          port: 48721,
          candidateHosts: const <String>[],
          hasReachableLanIp: false,
          serverRunning: true,
        );
        await _drainAsyncAndFrames(tester);

        // 断言：Transport 层旧地址彻底清空，且旧二维码必须立即消失
        final activeLan = alice.activeTransport as LanRealtimeTransport;
        expect(activeLan.boundHost, isNull);
        expect(activeLan.candidateHosts, isEmpty);
        expect(activeLan.gatewayIp, isNull);
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
        expect(
          find.byType(StandardQrCodeView),
          findsNothing,
          reason: '弹窗打开期间收到断网 lan_network_changed 后旧二维码必须立即撤除',
        );

        // 恢复同一 Wi-Fi 后，原生再次派发 lan_network_changed，弹窗自动恢复出码
        lanHub.hostA = '192.168.31.10';
        lanHub.candidateIpsA = const <String>['192.168.31.10'];
        lanHub.emitNetworkChangedA(
          host: '192.168.31.10',
          port: 48721,
          candidateHosts: const <String>['192.168.31.10'],
          hasReachableLanIp: true,
          serverRunning: true,
        );
        await _drainAsyncAndFrames(tester);

        expect(find.byType(StandardQrCodeView), findsOneWidget);
        expect(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
          contains('lan://192.168.31.10:48721/'),
        );

        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'P1-1-B：Wi-Fi 切换个人热点确认前绝无旧码，确认后出新码且 B 扫新码真实建立当前空间认证连接并收图',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final lanHub = _InMemoryLanHub(
          hostA: '192.168.31.10',
          portA: 48721,
          candidateIpsA: const <String>['192.168.31.10'],
          hostB: '192.168.43.20',
          portB: 48722,
        )..install();
        addTearDown(() => tester.runAsync(lanHub.dispose));

        const int nowMs = 1776201000000;
        final alice = CoupleSpaceStore(
          initialMemberId: 'mem_p11b_a',
          initialDeviceId: 'dev_p11b_a',
          initialDisplayName: '林深',
          syncChannel: lanHub.channelA,
          nowMsProvider: () => nowMs,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_p11b_b',
          initialDeviceId: 'dev_p11b_b',
          initialDisplayName: '阿柠',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => nowMs + 500,
        );
        alice.debugLanTransportFactory = lanHub.createTransportA;
        bob.debugLanTransportFactory = lanHub.createTransportB;
        addTearDown(() {
          alice.dispose();
          bob.dispose();
        });

        late String spaceId;
        await tester.runAsync(() async {
          final invite = await alice.createWaxPairingInvite(spaceName: '热点切网');
          spaceId = invite.spaceId;
          await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
          await alice.completePairingWithReceiptAsync(
            bob.buildPartnerPairingReceipt()!,
          );
          await alice.ensureLanListeningOrRescan();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: alice,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        await _drainAsyncAndFrames(tester);

        await tester.tap(find.byKey(const Key('sync_show_my_lan_qr_btn')));
        await _drainAsyncAndFrames(tester);
        expect(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
          'lan://192.168.31.10:48721/$spaceId',
        );

        // 切个人热点前先挂起下一次 getLocalLanAddress，验证新端点确认前逐帧无旧码
        final hotspotQueryGate = Completer<void>();
        lanHub.getAddrGateA = hotspotQueryGate;
        lanHub.hostA = '192.168.43.1';
        lanHub.portA = 48790;
        lanHub.candidateIpsA = const <String>['192.168.43.1', '10.10.0.9'];
        lanHub.emitNetworkChangedA(
          host: '192.168.43.1',
          port: 48790,
          candidateHosts: const <String>['192.168.43.1', '10.10.0.9'],
          hasReachableLanIp: true,
          serverRunning: true,
          gateway: '192.168.43.1',
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 80));

        expect(
          find.byType(StandardQrCodeView),
          findsNothing,
          reason: '切至个人热点后新端点尚未确认前绝不能继续渲染旧 Wi-Fi 二维码',
        );
        expect(
          find.text('正在生成连线码…'),
          findsOneWidget,
          reason: '收到 lan_network_changed 后弹窗必须立即进入刷新态而非闪现报错',
        );

        // 放行热点查询 -> 自动点亮新码
        hotspotQueryGate.complete();
        lanHub.getAddrGateA = null;
        await _drainAsyncAndFrames(tester);

        final newQrData = tester
            .widget<StandardQrCodeView>(find.byType(StandardQrCodeView))
            .data;
        expect(newQrData, 'lan://192.168.43.1:48790/$spaceId?hs=10.10.0.9');

        // B 解析新热点二维码完成当前空间认证建连并实际收图
        final parsed = Uri.parse(newQrData);
        await tester.runAsync(() async {
          final bobLan = lanHub.createTransportB();
          final ok = await bob.connectTransport(
            bobLan,
            configOverride: SyncTransportConfig(
              spaceId: parsed.pathSegments.single,
              memberId: bob.myMemberId,
              deviceId: bob.myDeviceId,
              lanHost: parsed.host,
              lanPort: parsed.port,
              lanCandidateHosts: <String>[
                parsed.host,
                ...?parsed.queryParameters['hs']?.split(','),
              ],
            ),
          );
          expect(ok, isTrue);
          expect(bob.hasLiveConnectedPeer, isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(alice.hasLiveConnectedPeer, isTrue);
          await alice.addPhoto(
            photoId: 'photo_after_hotspot_switch',
            albumId: 'album_hotspot',
            caption: '热点新码收图',
          );
          await alice.syncNow();
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        expect(
          bob.mergeEngine.photos.containsKey('photo_after_hotspot_switch'),
          isTrue,
        );

        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'P1-1-C：Completer 挂起旧查询后依次触发网络变更、查询失败、切空间(更换Store+释放订阅)与解绑，旧结果迟到均100%丢弃',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final lanHub = _InMemoryLanHub(
          hostA: '192.168.50.10',
          portA: 48750,
          candidateIpsA: const <String>['192.168.50.10'],
          hostB: '192.168.50.20',
          portB: 48751,
        )..install();
        addTearDown(() => tester.runAsync(lanHub.dispose));

        const int nowMs = 1776202000000;
        final alice1 = CoupleSpaceStore(
          initialMemberId: 'mem_p11c_a1',
          initialDeviceId: 'dev_p11c_a1',
          initialDisplayName: '林深',
          syncChannel: lanHub.channelA,
          nowMsProvider: () => nowMs,
        );
        final bob1 = CoupleSpaceStore(
          initialMemberId: 'mem_p11c_b1',
          initialDeviceId: 'dev_p11c_b1',
          initialDisplayName: '阿柠',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => nowMs + 500,
        );
        final alice2 = CoupleSpaceStore(
          initialMemberId: 'mem_p11c_a2',
          initialDeviceId: 'dev_p11c_a2',
          initialDisplayName: '林深2',
          syncChannel: lanHub.channelA,
          nowMsProvider: () => nowMs + 1000,
        );
        final bob2 = CoupleSpaceStore(
          initialMemberId: 'mem_p11c_b2',
          initialDeviceId: 'dev_p11c_b2',
          initialDisplayName: '阿柠2',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => nowMs + 1500,
        );
        alice1.debugLanTransportFactory = lanHub.createTransportA;
        alice2.debugLanTransportFactory = lanHub.createTransportA;
        var alice2Disposed = false;
        addTearDown(() {
          alice1.dispose();
          bob1.dispose();
          if (!alice2Disposed) {
            alice2.dispose();
          }
          bob2.dispose();
        });

        await tester.runAsync(() async {
          final inv1 = await alice1.createWaxPairingInvite(spaceName: '空间一');
          await bob1.acceptWaxPairingInvite(inv1, myDisplayName: '阿柠');
          await alice1.completePairingWithReceiptAsync(
            bob1.buildPartnerPairingReceipt()!,
          );
          await alice1.ensureLanListeningOrRescan();

          final inv2 = await alice2.createWaxPairingInvite(spaceName: '空间二');
          await bob2.acceptWaxPairingInvite(inv2, myDisplayName: '阿柠2');
          await alice2.completePairingWithReceiptAsync(
            bob2.buildPartnerPairingReceipt()!,
          );
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: alice1,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        await _drainAsyncAndFrames(tester);

        // 1) 挂起弹窗旧查询 -> 触发断网事件(新查询返回空) -> 迟到放行旧查询返回旧有效地址 -> 绝不重显旧码
        final staleQuery1 = Completer<Map<String, Object?>>();
        lanHub.nextGetAddrResultOverrideA = staleQuery1.future;
        await tester.tap(find.byKey(const Key('sync_show_my_lan_qr_btn')));
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(StandardQrCodeView), findsNothing);

        lanHub.hostA = '';
        lanHub.candidateIpsA = const <String>[];
        lanHub.emitNetworkChangedA(
          host: '',
          port: 48750,
          candidateHosts: const <String>[],
          hasReachableLanIp: false,
          serverRunning: true,
        );
        await _drainAsyncAndFrames(tester);
        staleQuery1.complete(<String, Object?>{
          'ok': true,
          'serverRunning': true,
          'host': '192.168.50.10',
          'port': 48750,
          'allLanIps': const <String>['192.168.50.10'],
          'isLikelyEmulatorNat': false,
        });
        await _drainAsyncAndFrames(tester);
        expect(find.byType(StandardQrCodeView), findsNothing);

        // 2) 挂起旧查询 -> 触发新网络事件且新查询抛错失败 -> 迟到旧查询放行绝不覆盖无码错误态
        final staleQuery2 = Completer<Map<String, Object?>>();
        lanHub.nextGetAddrResultOverrideA = staleQuery2.future;
        lanHub.emitNetworkChangedA(
          host: '192.168.50.11',
          port: 48750,
          candidateHosts: const <String>['192.168.50.11'],
          hasReachableLanIp: true,
          serverRunning: true,
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 80));

        lanHub.nextGetAddrThrowsA = true;
        lanHub.emitNetworkChangedA(
          host: '192.168.50.12',
          port: 48750,
          candidateHosts: const <String>['192.168.50.12'],
          hasReachableLanIp: true,
          serverRunning: true,
        );
        await _drainAsyncAndFrames(tester);
        staleQuery2.complete(<String, Object?>{
          'ok': true,
          'serverRunning': true,
          'host': '192.168.50.11',
          'port': 48750,
          'allLanIps': const <String>['192.168.50.11'],
          'isLikelyEmulatorNat': false,
        });
        await _drainAsyncAndFrames(tester);
        expect(find.byType(StandardQrCodeView), findsNothing);
        expect(find.textContaining('暂未获取到可用局域网地址'), findsOneWidget);

        // 3) 挂起旧查询 -> 解绑 -> 迟到旧查询放行绝不显示旧码
        final staleQuery3 = Completer<Map<String, Object?>>();
        lanHub.nextGetAddrResultOverrideA = staleQuery3.future;
        lanHub.emitNetworkChangedA(
          host: '192.168.50.13',
          port: 48750,
          candidateHosts: const <String>['192.168.50.13'],
          hasReachableLanIp: true,
          serverRunning: true,
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 80));
        await tester.runAsync(() => alice1.gracefulUnbind());
        await _drainAsyncAndFrames(tester);
        staleQuery3.complete(<String, Object?>{
          'ok': true,
          'serverRunning': true,
          'host': '192.168.50.13',
          'port': 48750,
          'allLanIps': const <String>['192.168.50.13'],
          'isLikelyEmulatorNat': false,
        });
        await _drainAsyncAndFrames(tester);
        expect(find.byType(StandardQrCodeView), findsNothing);

        // 4) P2-2：二维码弹窗保持打开期间 didUpdateWidget 更换 Store 并立即 dispose 旧 Store，零 removeListener 异常且迟到查询彻底丢弃
        final alice1DisposedBeforeTearDown = alice1;
        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pumpAndSettle();

        // 先切到已配对的 alice2 打开二维码弹窗，再保持弹窗打开切换到新 Store 并立即 dispose alice2
        final alice3 = CoupleSpaceStore(
          initialMemberId: 'mem_p11c_a3',
          initialDeviceId: 'dev_p11c_a3',
          initialDisplayName: '林深3',
          syncChannel: lanHub.channelA,
          nowMsProvider: () => nowMs + 900,
        );
        alice3.debugLanTransportFactory = lanHub.createTransportA;
        addTearDown(alice3.dispose);
        lanHub.hostA = '192.168.50.22';
        lanHub.candidateIpsA = const <String>['192.168.50.22'];
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: alice2,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        await _drainAsyncAndFrames(tester);
        await tester.tap(find.byKey(const Key('sync_show_my_lan_qr_btn')));
        await _drainAsyncAndFrames(tester);
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);

        final staleQueryBeforeSwitch = Completer<Map<String, Object?>>();
        lanHub.nextGetAddrResultOverrideA = staleQueryBeforeSwitch.future;
        await tester.tap(find.byKey(const Key('sync_qr_dialog_refresh_btn')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          lanHub.nextGetAddrResultOverrideA,
          isNull,
          reason: '旧 Store(alice2) 必须真实持有被阻塞的局域网地址查询',
        );
        // 弹窗保持打开期间更换 Store 并立即 dispose 旧 Store（alice2）
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: alice3,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        alice2Disposed = true;
        alice2.dispose();
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.takeException(), isNull);
        expect(alice1DisposedBeforeTearDown.isPaired, isFalse);

        // 在弹窗仍打开且页面未卸载时放行旧 Store 迟到查询 -> 绝不能闪回旧码或抛出异常
        staleQueryBeforeSwitch.complete(<String, Object?>{
          'ok': true,
          'serverRunning': true,
          'host': '192.168.50.97',
          'port': 48750,
          'allLanIps': const <String>['192.168.50.97'],
          'isLikelyEmulatorNat': false,
        });
        await _drainAsyncAndFrames(tester, rounds: 2);
        expect(find.byType(StandardQrCodeView), findsNothing);
        expect(tester.takeException(), isNull);

        // 直接卸载整棵页面树（弹窗尚未手动关闭），验证无 ValueNotifier / ChangeNotifier disposed 断言泄漏
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'P1-2 正向复现：Cloud 临时回退 LAN 后保留 Cloud 首选项，强停冷启优先调用 Cloud 工厂恢复',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final lanHub = _InMemoryLanHub(
          hostA: '192.168.43.10',
          portA: 48731,
          candidateIpsA: const <String>['192.168.43.10'],
          hostB: '192.168.43.20',
          portB: 48732,
        )..install();
        addTearDown(() => tester.runAsync(lanHub.dispose));

        const int nowMs = 1776210000000;
        final alice = CoupleSpaceStore(
          initialMemberId: 'mem_p12_a',
          initialDeviceId: 'dev_p12_a',
          initialDisplayName: '林深',
          syncChannel: lanHub.channelA,
          nowMsProvider: () => nowMs,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_p12_b',
          initialDeviceId: 'dev_p12_b',
          initialDisplayName: '阿柠',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => nowMs + 500,
        );
        alice.debugLanTransportFactory = lanHub.createTransportA;
        bob.debugLanTransportFactory = lanHub.createTransportB;
        addTearDown(() {
          alice.dispose();
          bob.dispose();
        });

        late String spaceId;
        final credStore = InMemoryCloudSessionCredentialStore();
        var cloudScenario = 'bootstrap_valid';
        final pushedCloudEnvelopes = <Map<String, Object?>>[];
        CloudSyncTransport makeCloud() {
          final client = _MockCloudHttpClient((call) async {
            if (call.method == 'GET' &&
                call.uri.path == CloudApiRoutes.healthPath) {
              return CloudHttpResponse(
                statusCode: 200,
                bodyBytes: Uint8List.fromList(
                  utf8.encode(
                    jsonEncode(<String, Object?>{
                      'status': 'ok',
                      'service': 'withyou-couple-sync',
                      'apiVersion': 1,
                      'protocolVersion': 1,
                      'e2eeRequired': true,
                      'zeroKnowledge': true,
                      'r2DirectPresignEnabled': true,
                      'serverTimeMs': nowMs,
                    }),
                  ),
                ),
              );
            }
            if (call.method == 'GET' &&
                call.uri.path == CloudApiRoutes.spaceQuotaPath(spaceId)) {
              if (cloudScenario == 'bootstrap_valid') {
                return CloudHttpResponse(
                  statusCode: 200,
                  bodyBytes: Uint8List.fromList(
                    utf8.encode(
                      jsonEncode(<String, Object?>{
                        'spaceId': spaceId,
                        'usedBytes': 1024,
                        'quotaBytes': 1024 * 1024 * 500,
                        'remainingBytes': 1024 * 1024 * 500 - 1024,
                        'blobCount': 0,
                        'latestCursor': pushedCloudEnvelopes.length,
                        'memberCount': 2,
                        'activeDeviceCount': 2,
                        'onlineWsCount': 1,
                        'maxMembers': 2,
                        'e2eeZeroKnowledge': true,
                        'serverTimeMs': nowMs,
                      }),
                    ),
                  ),
                );
              }
              return CloudHttpResponse(
                statusCode: 401,
                bodyBytes: Uint8List.fromList(
                  utf8.encode(
                    jsonEncode(<String, Object?>{
                      'error': 'TOKEN_EXPIRED',
                      'message': 'Token expired',
                    }),
                  ),
                ),
              );
            }
            if (call.method == 'POST' &&
                call.uri.path == CloudApiRoutes.spaceOpsPath(spaceId)) {
              final decoded =
                  jsonDecode(utf8.decode(call.bodyBytes ?? Uint8List(0)))
                      as Map<String, dynamic>;
              final rawList = (decoded['envelopes'] as List<dynamic>? ??
                  <dynamic>[]);
              for (final item in rawList.whereType<Map>()) {
                pushedCloudEnvelopes.add(<String, Object?>{
                  'cursor': pushedCloudEnvelopes.length + 1,
                  'envelope': Map<String, Object?>.from(item),
                });
              }
              return CloudHttpResponse(
                statusCode: 200,
                bodyBytes: Uint8List.fromList(
                  utf8.encode(
                    jsonEncode(<String, Object?>{
                      'accepted': true,
                      'acceptedCount': rawList.length,
                      'latestCursor': pushedCloudEnvelopes.length,
                    }),
                  ),
                ),
              );
            }
            if (call.method == 'GET' &&
                call.uri.path == CloudApiRoutes.spaceOpsPath(spaceId)) {
              final since =
                  int.tryParse(call.uri.queryParameters['sinceCursor'] ?? '0') ??
                  0;
              final items = pushedCloudEnvelopes
                  .where((e) => (e['cursor'] as int) > since)
                  .toList(growable: false);
              return CloudHttpResponse(
                statusCode: 200,
                bodyBytes: Uint8List.fromList(
                  utf8.encode(
                    jsonEncode(<String, Object?>{
                      'spaceId': spaceId,
                      'sinceCursor': since,
                      'nextCursor': pushedCloudEnvelopes.length,
                      'latestCursor': pushedCloudEnvelopes.length,
                      'hasMore': false,
                      'items': items,
                      'serverTimeMs': nowMs,
                    }),
                  ),
                ),
              );
            }
            return CloudHttpResponse(
              statusCode: 404,
              bodyBytes: Uint8List(0),
            );
          });
          return CloudSyncTransport(
            httpClient: client,
            webSocketConnector: _NoopCloudWebSocketConnector(),
            credentialStore: credStore,
            nowMsProvider: () => nowMs,
            enableRealtimeWebSocket: false,
          );
        }

        late CloudSyncTransport initialCloud;
        await tester.runAsync(() async {
          final invite = await alice.createWaxPairingInvite(spaceName: '云首选项');
          spaceId = invite.spaceId;
          await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
          await alice.completePairingWithReceiptAsync(
            bob.buildPartnerPairingReceipt()!,
          );
          initialCloud = makeCloud();
          await alice.connectTransport(
            initialCloud,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              endpointUrl: 'https://relay-p12.example.com',
              cloudBaseUrl: 'https://relay-p12.example.com',
              sessionToken: 'valid_tok',
            ),
          );
          // 切入会话过期并走临时 LAN 回退连通 Bob，实传第 1 张照片
          await credStore.clear(spaceId: spaceId);
          cloudScenario = 'expired';
          await alice.connectTransport(
            initialCloud,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              endpointUrl: 'https://relay-p12.example.com',
              cloudBaseUrl: 'https://relay-p12.example.com',
              sessionToken: 'expired_tok',
            ),
          );
          final lanOk = await alice.ensureLanListeningOrRescan();
          expect(lanOk, isTrue);

          final bobLan = lanHub.createTransportB();
          final bobConnected = await bob.connectTransport(
            bobLan,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: bob.myMemberId,
              deviceId: bob.myDeviceId,
              lanHost: '192.168.43.10',
              lanPort: 48731,
            ),
          );
          expect(bobConnected, isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await alice.addPhoto(
            photoId: 'photo_p12_via_lan_1',
            albumId: 'album_p12',
            caption: '临时局域网传图1',
          );
          await alice.syncNow();
          await Future<void>.delayed(const Duration(milliseconds: 80));
          expect(
            bob.mergeEngine.photos.containsKey('photo_p12_via_lan_1'),
            isTrue,
          );

          // 同时验证通用 connectTransport(LAN) 与 autoConnectLanAfterPairing 持久化规则完全一致
          final directLan = lanHub.createTransportA();
          await alice.connectTransport(
            directLan,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              lanHost: '192.168.43.20',
              lanPort: 48732,
            ),
          );
          expect(alice.space.transportKind, SyncTransportKind.cloud);
          expect(alice.isTemporaryLanFallback, isTrue);

          // 断开临时 LAN，离线新增第 2 张照片入待传队列，再导出快照模拟强停
          await alice.disconnectTransport(
            disposeTransport: true,
            preserveSavedTransportKind: true,
          );
          await alice.addPhoto(
            photoId: 'photo_p12_via_cloud_2',
            albumId: 'album_p12',
            caption: '冷启恢复云端送达图2',
          );
        });
        addTearDown(() => tester.runAsync(initialCloud.dispose));

        // 断言：强停前持久化首选项仍为 cloud 且待传队列非空
        expect(alice.space.transportKind, SyncTransportKind.cloud);
        expect(alice.pendingOfflineOpCount, greaterThan(0));

        // 强停冷启并恢复有效 Cloud 会话，必须实际调用 Cloud 工厂并送达队列且无重复
        final snapshot = alice.exportPersistenceSnapshot();
        final cold = CoupleSpaceStore(
          syncChannel: lanHub.channelA,
          cloudCredentialStore: credStore,
          nowMsProvider: () => nowMs + 5000,
        );
        addTearDown(cold.dispose);
        await tester.runAsync(() async {
          cold.importPersistenceSnapshot(snapshot);
        });
        expect(cold.space.transportKind, SyncTransportKind.cloud);
        expect(cold.savedTransportMeta['cloudUrl'], 'https://relay-p12.example.com');

        var cloudFactoryCalled = 0;
        var lanFactoryCalled = 0;
        CloudSyncTransport? coldCloud;
        CloudSyncTransport? bobCloud;
        await tester.runAsync(() async {
          cloudScenario = 'bootstrap_valid';
          await credStore.save(
            CloudStoredSession(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              baseUrl: 'https://relay-p12.example.com',
              accessToken: 'restored_tok',
              refreshToken: 'restored_refresh',
              accessTokenExpiresAtMs: nowMs + 3600000,
              refreshTokenExpiresAtMs: nowMs + 86400000,
            ),
          );
          final ok = await cold.autoReconnectFromSavedMeta(
            <SyncTransportKind, CoupleSyncTransport Function()>{
              SyncTransportKind.cloud: () {
                cloudFactoryCalled++;
                coldCloud = makeCloud();
                return coldCloud!;
              },
              SyncTransportKind.lan: () {
                lanFactoryCalled++;
                return lanHub.createTransportA();
              },
            },
          );
          expect(ok, isTrue);

          // Bob 连接 Cloud 拉取，确认图 2 真实送达且图 1 与图 2 均无重复
          bobCloud = makeCloud();
          await bob.connectTransport(
            bobCloud!,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: bob.myMemberId,
              deviceId: bob.myDeviceId,
              endpointUrl: 'https://relay-p12.example.com',
              cloudBaseUrl: 'https://relay-p12.example.com',
              sessionToken: 'bob_tok',
            ),
          );
          await bob.syncNow();
        });
        if (coldCloud != null) {
          addTearDown(() => tester.runAsync(coldCloud!.dispose));
        }
        if (bobCloud != null) {
          addTearDown(() => tester.runAsync(bobCloud!.dispose));
        }
        expect(cloudFactoryCalled, 1);
        expect(lanFactoryCalled, 0);
        expect(cold.activeTransport, isA<CloudSyncTransport>());
        expect(cold.space.transportKind, SyncTransportKind.cloud);
        expect(cold.isTemporaryLanFallback, isFalse);
        expect(cold.pendingOfflineOpCount, 0);
        expect(pushedCloudEnvelopes, isNotEmpty);
        expect(
          bob.mergeEngine.photos.keys,
          containsAll(<String>['photo_p12_via_lan_1', 'photo_p12_via_cloud_2']),
        );
        expect(bob.mergeEngine.photos.length, 2);

        // P1-4（5185 污染遗留快照自动恢复 Cloud）：transportKind='lan' 但保存 cloudUrl/endpointUrl，冷启必须调用 Cloud 工厂而非 LAN 工厂并送达队列无重复
        final savedBy5185 = Map<String, dynamic>.from(snapshot);
        savedBy5185['space'] =
            Map<String, dynamic>.from(savedBy5185['space'] as Map)
              ..['transportKind'] = 'lan';
        savedBy5185['transportMeta'] = <String, dynamic>{
          'cloudUrl': 'https://relay-p12.example.com',
          'endpointUrl': 'https://relay-p12.example.com',
        };
        final upgraded = CoupleSpaceStore(
          syncChannel: lanHub.channelA,
          cloudCredentialStore: credStore,
          nowMsProvider: () => nowMs + 9000,
        );
        addTearDown(upgraded.dispose);
        upgraded.importPersistenceSnapshot(savedBy5185);
        expect(
          upgraded.cloudPreferenceRecoveryState,
          CloudPreferenceRecoveryState.autoRecoverableCloud,
        );
        CloudSyncTransport? upgradedCloud;
        var upgradedCloudFactoryCalls = 0;
        var upgradedLanFactoryCalls = 0;
        await tester.runAsync(() async {
          await upgraded.addPhoto(
            photoId: 'photo_p12_5185_recovered_3',
            albumId: 'album_p12',
            caption: '5185 遗留快照自动恢复 Cloud 补传',
          );
          final ok = await upgraded.autoReconnectFromSavedMeta({
            SyncTransportKind.cloud: () {
              upgradedCloudFactoryCalls++;
              upgradedCloud = makeCloud();
              return upgradedCloud!;
            },
            SyncTransportKind.lan: () {
              upgradedLanFactoryCalls++;
              return lanHub.createTransportA();
            },
          });
          expect(ok, isTrue);
          await bob.syncNow();
        });
        if (upgradedCloud != null) {
          addTearDown(() => tester.runAsync(upgradedCloud!.dispose));
        }
        expect(
          (upgradedCloudFactoryCalls, upgradedLanFactoryCalls),
          (1, 0),
          reason: '5185 遗留污染快照冷启应自动恢复原 Cloud 首选（只调 Cloud 工厂）',
        );
        expect(upgraded.space.transportKind, SyncTransportKind.cloud);
        expect(upgraded.pendingOfflineOpCount, 0);
        expect(
          bob.mergeEngine.photos.containsKey('photo_p12_5185_recovered_3'),
          isTrue,
        );
        expect(bob.mergeEngine.photos.length, 3);

        // P1-4（无法区分临时回退与主动选 LAN 的 5185 快照 -> 极简恢复云同步入口 + 6 主题×3 视口 0 溢出 + 主动选 LAN 不误改回）
        final ambiguous5185 = Map<String, dynamic>.from(snapshot);
        ambiguous5185['space'] =
            Map<String, dynamic>.from(ambiguous5185['space'] as Map)
              ..['transportKind'] = 'lan';
        ambiguous5185['transportMeta'] = <String, dynamic>{
          'cloudUrl': 'https://relay-p12.example.com',
          'lanHost': '192.168.43.20',
          'lanPort': 48732,
          'endpointUrl': 'lan://192.168.43.20:48732/$spaceId',
        };
        final ambiguousStore = CoupleSpaceStore(
          syncChannel: lanHub.channelA,
          cloudCredentialStore: credStore,
          nowMsProvider: () => nowMs + 10000,
        );
        ambiguousStore.debugLanTransportFactory = lanHub.createTransportA;
        addTearDown(ambiguousStore.dispose);
        ambiguousStore.importPersistenceSnapshot(ambiguous5185);
        expect(
          ambiguousStore.cloudPreferenceRecoveryState,
          CloudPreferenceRecoveryState.ambiguousLegacyLanWithCloudMeta,
        );
        expect(ambiguousStore.canRestoreSavedCloudPreference, isTrue);
        await tester.runAsync(() async {
          await ambiguousStore.addPhoto(
            photoId: 'photo_p12_ambiguous_ui_restore_4',
            albumId: 'album_p12',
            caption: '点击恢复云同步入口交付',
          );
        });

        // 校验展示「恢复云同步」入口在 6 主题 × 3 视口（含 320×568@1.5x）均 0 溢出、无极客黑话
        final restoreViewports = <({String name, Size size, double scale})>[
          (name: 'phone_390x844', size: const Size(390, 844), scale: 1.0),
          (name: 'narrow_320x568_1.5x', size: const Size(320, 568), scale: 1.5),
          (name: 'tablet_1280x800', size: const Size(1280, 800), scale: 1.0),
        ];
        CloudSyncTransport? restoredCloudFromUi;
        var restoreUiCloudCalls = 0;
        final restoreBindings = HomeShellPage.buildCoupleSyncConnectionCallbacks(
          store: ambiguousStore,
          factories: <SyncTransportKind, CoupleSyncTransport Function()>{
            SyncTransportKind.cloud: () {
              restoreUiCloudCalls++;
              restoredCloudFromUi = makeCloud();
              return restoredCloudFromUi!;
            },
            SyncTransportKind.lan: lanHub.createTransportA,
          },
        );
        for (final themeId in GalleryThemeId.values) {
          final pack = GalleryThemePack.of(themeId);
          final theme = _makeTheme(themeId);
          for (final vp in restoreViewports) {
            final errors = <FlutterErrorDetails>[];
            final prevOnError = FlutterError.onError;
            FlutterError.onError = (details) => errors.add(details);
            tester.view.devicePixelRatio = 1.0;
            tester.view.physicalSize = vp.size;
            try {
              await tester.pumpWidget(
                MaterialApp(
                  theme: AppTheme.buildTheme(pack: pack),
                  builder: (ctx, child) => MediaQuery(
                    data: MediaQuery.of(ctx).copyWith(
                      textScaler: TextScaler.linear(vp.scale),
                    ),
                    child: child!,
                  ),
                  home: CoupleSyncCenterPage(
                    store: ambiguousStore,
                    theme: theme,
                    onConnectCloud: restoreBindings.onConnectCloud,
                    cloudTransportFactory: restoreBindings.cloudTransportFactory,
                  ),
                ),
              );
              await tester.pump(const Duration(milliseconds: 120));
            } finally {
              FlutterError.onError = prevOnError;
            }
            expect(
              errors,
              isEmpty,
              reason: '带恢复云同步入口 ${themeId.name}@${vp.name} 存在溢出或异常: $errors',
            );
            expect(find.byKey(const Key('sync_restore_cloud_banner')), findsNothing);
            expect(find.byKey(const Key('sync_restore_cloud_btn')), findsNothing);
            expect(find.textContaining('恢复云同步'), findsNothing);
            expect(find.textContaining('异地云同步'), findsNothing);
            expect(find.textContaining('5185'), findsNothing);
            expect(find.textContaining('transportKind'), findsNothing);
            expect(find.textContaining('OpLog'), findsNothing);
          }
        }

        // 同步页 UI 不再渲染「恢复云同步」按钮；同时保留 Store 底层 restoreSavedCloudPreference 能力验证
        await tester.runAsync(() async {
          final restored = await ambiguousStore.restoreSavedCloudPreference(
            cloudTransportFactory: restoreBindings.cloudTransportFactory,
            reconnectNow: true,
          );
          expect(restored, isTrue);
          await ambiguousStore.syncNow();
        });
        await _drainAsyncAndFrames(tester, rounds: 3);
        if (restoredCloudFromUi != null) {
          addTearDown(() => tester.runAsync(restoredCloudFromUi!.dispose));
        }
        await tester.runAsync(() => bob.syncNow());
        expect(restoreUiCloudCalls, 1);
        expect(ambiguousStore.space.transportKind, SyncTransportKind.cloud);
        expect(ambiguousStore.activeTransport, isA<CloudSyncTransport>());
        expect(ambiguousStore.canRestoreSavedCloudPreference, isFalse);
        expect(ambiguousStore.pendingOfflineOpCount, 0);
        expect(
          bob.mergeEngine.photos.containsKey('photo_p12_ambiguous_ui_restore_4'),
          isTrue,
        );
        expect(bob.mergeEngine.photos.length, 4);

        // 用户显式主动选 LAN 的历史快照：冷启保持 LAN（只调 LAN 工厂），绝不误强行改回 Cloud
        final explicitLanSnap = Map<String, dynamic>.from(snapshot);
        explicitLanSnap['space'] =
            Map<String, dynamic>.from(explicitLanSnap['space'] as Map)
              ..['transportKind'] = 'lan';
        explicitLanSnap['transportMeta'] = <String, dynamic>{
          'cloudUrl': 'https://relay-p12.example.com',
          'lanHost': '192.168.43.20',
          'lanPort': 48732,
          'preferredTransportKind': 'lan',
          'transportPreferenceSource': 'explicit_lan',
        };
        final explicitLanStore = CoupleSpaceStore(
          syncChannel: lanHub.channelA,
          cloudCredentialStore: credStore,
          nowMsProvider: () => nowMs + 11000,
        );
        addTearDown(explicitLanStore.dispose);
        explicitLanStore.importPersistenceSnapshot(explicitLanSnap);
        expect(
          explicitLanStore.cloudPreferenceRecoveryState,
          CloudPreferenceRecoveryState.explicitLanSelected,
        );
        expect(explicitLanStore.canRestoreSavedCloudPreference, isFalse);
        var explicitCloudCalls = 0;
        var explicitLanCalls = 0;
        await tester.runAsync(() async {
          await explicitLanStore.autoReconnectFromSavedMeta({
            SyncTransportKind.cloud: () {
              explicitCloudCalls++;
              return makeCloud();
            },
            SyncTransportKind.lan: () {
              explicitLanCalls++;
              return lanHub.createTransportA();
            },
          });
        });
        expect((explicitCloudCalls, explicitLanCalls), (0, 1));
        expect(explicitLanStore.space.transportKind, SyncTransportKind.lan);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));

        // P1-4 补强：仅含 endpointUrl（无 cloudUrl/cloudBaseUrl）的旧 Cloud 快照经临时 LAN 回退后，云端地址绝不被抹除，冷启仍准确恢复 Cloud
        final legacySnap = Map<String, dynamic>.from(snapshot);
        legacySnap['transportMeta'] = <String, dynamic>{
          'endpointUrl': 'https://relay-p12.example.com',
        };
        final legacyAlice = CoupleSpaceStore(
          syncChannel: lanHub.channelA,
          cloudCredentialStore: credStore,
          nowMsProvider: () => nowMs + 9000,
        );
        legacyAlice.debugLanTransportFactory = lanHub.createTransportA;
        addTearDown(legacyAlice.dispose);
        CloudSyncTransport? legacyColdCloud;
        var legacyCloudFactoryCalls = 0;
        await tester.runAsync(() async {
          legacyAlice.importPersistenceSnapshot(legacySnap);
          expect(legacyAlice.space.transportKind, SyncTransportKind.cloud);
          expect(legacyAlice.savedTransportMeta['cloudUrl'], isNull);
          expect(
            legacyAlice.savedTransportMeta['endpointUrl'],
            'https://relay-p12.example.com',
          );
          final legacyLan = lanHub.createTransportA();
          final lanFallbackOk = await legacyAlice.connectTransport(
            legacyLan,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: legacyAlice.myMemberId,
              deviceId: legacyAlice.myDeviceId,
              lanHost: '192.168.43.20',
              lanPort: 48732,
            ),
          );
          expect(lanFallbackOk, isTrue);
          expect(legacyAlice.space.transportKind, SyncTransportKind.cloud);
          expect(legacyAlice.isTemporaryLanFallback, isTrue);
          expect(
            legacyAlice.savedTransportMeta['cloudUrl'],
            'https://relay-p12.example.com',
          );
          await legacyAlice.disconnectTransport(
            disposeTransport: true,
            preserveSavedTransportKind: true,
          );
          final exportedAfterFallback = legacyAlice.exportPersistenceSnapshot();
          final legacyCold = CoupleSpaceStore(
            syncChannel: lanHub.channelA,
            cloudCredentialStore: credStore,
            nowMsProvider: () => nowMs + 12000,
          );
          addTearDown(legacyCold.dispose);
          legacyCold.importPersistenceSnapshot(exportedAfterFallback);
          final legacyReconnected = await legacyCold.autoReconnectFromSavedMeta(
            <SyncTransportKind, CoupleSyncTransport Function()>{
              SyncTransportKind.cloud: () {
                legacyCloudFactoryCalls++;
                legacyColdCloud = makeCloud();
                return legacyColdCloud!;
              },
              SyncTransportKind.lan: lanHub.createTransportA,
            },
          );
          expect(legacyReconnected, isTrue);
          expect(legacyCloudFactoryCalls, 1);
          expect(
            legacyCold.savedTransportMeta['cloudUrl'],
            'https://relay-p12.example.com',
          );
        });
        if (legacyColdCloud != null) {
          addTearDown(() => tester.runAsync(legacyColdCloud!.dispose));
        }
      },
    );

    testWidgets(
      'P1-2-B：同热点可互访但云服务不可达(endpointUnreachable)双端场景，提示清晰、开放临时 LAN 互通并保留 Cloud 首选',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final lanHub = _InMemoryLanHub(
          hostA: '192.168.43.1',
          portA: 48741,
          candidateIpsA: const <String>['192.168.43.1'],
          hostB: '192.168.43.2',
          portB: 48742,
        )..install();
        addTearDown(() => tester.runAsync(lanHub.dispose));

        const int nowMs = 1776215000000;
        final alice = CoupleSpaceStore(
          initialMemberId: 'mem_p12b_a',
          initialDeviceId: 'dev_p12b_a',
          initialDisplayName: '林深',
          syncChannel: lanHub.channelA,
          nowMsProvider: () => nowMs,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_p12b_b',
          initialDeviceId: 'dev_p12b_b',
          initialDisplayName: '阿柠',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => nowMs + 500,
        );
        alice.debugLanTransportFactory = lanHub.createTransportA;
        bob.debugLanTransportFactory = lanHub.createTransportB;
        addTearDown(() {
          alice.dispose();
          bob.dispose();
        });

        late String spaceId;
        var cloudReachable = true;
        CloudSyncTransport makeHotspotCloud() {
          return CloudSyncTransport(
            httpClient: _MockCloudHttpClient((call) async {
              if (!cloudReachable) {
                throw Exception('SocketException: No route to host');
              }
              if (call.method == 'GET' &&
                  call.uri.path == CloudApiRoutes.healthPath) {
                return CloudHttpResponse(
                  statusCode: 200,
                  bodyBytes: Uint8List.fromList(
                    utf8.encode(
                      jsonEncode(<String, Object?>{
                        'status': 'ok',
                        'service': 'withyou-couple-sync',
                        'apiVersion': 1,
                        'protocolVersion': 1,
                        'e2eeRequired': true,
                        'zeroKnowledge': true,
                        'serverTimeMs': nowMs,
                      }),
                    ),
                  ),
                );
              }
              if (call.method == 'GET' &&
                  call.uri.path == CloudApiRoutes.spaceQuotaPath(spaceId)) {
                return CloudHttpResponse(
                  statusCode: 200,
                  bodyBytes: Uint8List.fromList(
                    utf8.encode(
                      jsonEncode(<String, Object?>{
                        'spaceId': spaceId,
                        'usedBytes': 0,
                        'quotaBytes': 1024 * 1024 * 500,
                        'remainingBytes': 1024 * 1024 * 500,
                        'blobCount': 0,
                        'latestCursor': 0,
                        'memberCount': 2,
                        'activeDeviceCount': 2,
                        'onlineWsCount': 1,
                        'maxMembers': 2,
                        'e2eeZeroKnowledge': true,
                        'serverTimeMs': nowMs,
                      }),
                    ),
                  ),
                );
              }
              return CloudHttpResponse(
                statusCode: 200,
                bodyBytes: Uint8List.fromList(
                  utf8.encode(
                    jsonEncode(<String, Object?>{
                      'spaceId': spaceId,
                      'sinceCursor': 0,
                      'nextCursor': 0,
                      'latestCursor': 0,
                      'hasMore': false,
                      'items': const <Object?>[],
                    }),
                  ),
                ),
              );
            }),
            webSocketConnector: _NoopCloudWebSocketConnector(),
            credentialStore: InMemoryCloudSessionCredentialStore(),
            nowMsProvider: () => nowMs,
            enableRealtimeWebSocket: false,
          );
        }

        late CloudSyncTransport aliceCloud;
        late CloudSyncTransport bobCloud;
        await tester.runAsync(() async {
          final invite = await alice.createWaxPairingInvite(spaceName: '同热点无外网');
          spaceId = invite.spaceId;
          await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
          await alice.completePairingWithReceiptAsync(
            bob.buildPartnerPairingReceipt()!,
          );
          aliceCloud = makeHotspotCloud();
          bobCloud = makeHotspotCloud();
          await alice.connectTransport(
            aliceCloud,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              endpointUrl: 'https://relay-hotspot.example.com',
              cloudBaseUrl: 'https://relay-hotspot.example.com',
              sessionToken: 'a_tok',
            ),
          );
          await bob.connectTransport(
            bobCloud,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: bob.myMemberId,
              deviceId: bob.myDeviceId,
              endpointUrl: 'https://relay-hotspot.example.com',
              cloudBaseUrl: 'https://relay-hotspot.example.com',
              sessionToken: 'b_tok',
            ),
          );
          // 切到无外网个人热点：云端不可达
          cloudReachable = false;
          await alice.connectTransport(
            aliceCloud,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              endpointUrl: 'https://relay-hotspot.example.com',
              cloudBaseUrl: 'https://relay-hotspot.example.com',
              sessionToken: 'a_tok',
            ),
          );
        });
        addTearDown(() => tester.runAsync(() async {
          await aliceCloud.dispose();
          await bobCloud.dispose();
        }));

        expect(
          alice.cloudReadinessState,
          CloudReadinessState.endpointUnreachable,
        );
        expect(alice.canFallbackToLanFromCloud, isTrue);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: alice,
              theme: _makeTheme(GalleryThemeId.warmPaper),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.byKey(const Key('cloud_network_error_banner')), findsNothing);
        expect(find.textContaining('个人热点'), findsWidgets);
        expect(find.byKey(const Key('sync_show_my_lan_qr_btn')), findsOneWidget);
        expect(find.byKey(const Key('scan_lan_qr_btn')), findsOneWidget);

        // Alice 出码 -> Bob 扫码通过同热点临时 LAN 互通 -> 实传照片且双端均保留 Cloud 首选
        await tester.tap(find.byKey(const Key('sync_show_my_lan_qr_btn')));
        await _drainAsyncAndFrames(tester);
        final qrUri = Uri.parse(
          tester.widget<StandardQrCodeView>(find.byType(StandardQrCodeView)).data,
        );
        await tester.runAsync(() async {
          final bobLan = lanHub.createTransportB();
          final ok = await bob.connectTransport(
            bobLan,
            configOverride: SyncTransportConfig(
              spaceId: qrUri.pathSegments.single,
              memberId: bob.myMemberId,
              deviceId: bob.myDeviceId,
              lanHost: qrUri.host,
              lanPort: qrUri.port,
            ),
          );
          expect(ok, isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await alice.addPhoto(
            photoId: 'photo_hotspot_no_internet',
            albumId: 'album_hotspot_cloud_down',
            caption: '云不可达走同热点互传',
          );
          await alice.syncNow();
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });

        expect(
          bob.mergeEngine.photos.containsKey('photo_hotspot_no_internet'),
          isTrue,
        );
        expect(alice.space.transportKind, SyncTransportKind.cloud);
        expect(bob.space.transportKind, SyncTransportKind.cloud);
        expect(alice.isTemporaryLanFallback, isTrue);
        expect(bob.isTemporaryLanFallback, isTrue);

        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'P1-2-C：撤权忠实持久化替身覆盖写盘进行中/抛DISK_FULL/存储冻结三类强停冷启、极难双失败fail-closed、生产回调门控与解绑/迟到健康不洗白',
      (tester) async {
        const persistCh = MethodChannel('test/v119_p12c_revocation_persist');
        var failNextSave = false;
        var failRevocationMarker = false;
        Completer<void>? inFlightSaveGate;
        String? lastPersistedJson;
        final Map<String, Map<String, Object?>> nativeRevocationMarkers =
            <String, Map<String, Object?>>{};
        var saveCallCount = 0;
        var lanStartCalls = 0;
        var webDavCallCount = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(persistCh, (call) async {
              final args = call.arguments is Map
                  ? Map<String, Object?>.from(call.arguments as Map)
                  : const <String, Object?>{};
              switch (call.method) {
                case 'saveCoupleSpaceSnapshot':
                  saveCallCount++;
                  final gate = inFlightSaveGate;
                  if (gate != null) {
                    inFlightSaveGate = null;
                    await gate.future;
                  }
                  if (failNextSave) {
                    throw PlatformException(
                      code: 'DISK_FULL',
                      message: 'Simulated disk write failure',
                    );
                  }
                  lastPersistedJson = args['json']?.toString();
                  return const <String, Object?>{'ok': true};
                case 'loadCoupleSpaceSnapshot':
                  return <String, Object?>{
                    'exists': lastPersistedJson != null,
                    'json': lastPersistedJson,
                  };
                case 'saveDeviceRevocationMarker':
                  if (failRevocationMarker) {
                    throw PlatformException(
                      code: 'DISK_FULL',
                      message: 'Simulated revocation marker failure',
                    );
                  }
                  final spaceId = args['spaceId']?.toString().trim() ?? '';
                  final deviceId = args['deviceId']?.toString().trim() ?? '';
                  if (spaceId.isNotEmpty) {
                    nativeRevocationMarkers['$spaceId|$deviceId'] =
                        <String, Object?>{
                          'spaceId': spaceId,
                          'deviceId': deviceId,
                          'reason': args['reason']?.toString() ?? '',
                          'revokedAtMs': args['revokedAtMs'] ?? 0,
                        };
                  }
                  return const <String, Object?>{'ok': true};
                case 'loadDeviceRevocationMarker':
                  if (failRevocationMarker) {
                    throw PlatformException(
                      code: 'IO_ERROR',
                      message: 'Simulated revocation marker read failure',
                    );
                  }
                  final reqSpace = args['spaceId']?.toString().trim() ?? '';
                  final reqDevice = args['deviceId']?.toString().trim() ?? '';
                  final matchedSpaceIds = <String>[];
                  String? matchedReason;
                  for (final entry in nativeRevocationMarkers.values) {
                    final s = entry['spaceId']?.toString() ?? '';
                    final d = entry['deviceId']?.toString() ?? '';
                    final spaceMatch = reqSpace.isEmpty || s == reqSpace;
                    final devMatch =
                        reqDevice.isEmpty || d.isEmpty || d == reqDevice;
                    if (spaceMatch && devMatch && s.isNotEmpty) {
                      if (!matchedSpaceIds.contains(s)) {
                        matchedSpaceIds.add(s);
                      }
                      matchedReason ??= entry['reason']?.toString();
                    }
                  }
                  return <String, Object?>{
                    'ok': true,
                    'revoked': matchedSpaceIds.isNotEmpty,
                    'revokedSpaceIds': matchedSpaceIds,
                    if (matchedReason != null && matchedReason.isNotEmpty)
                      'reason': matchedReason,
                  };
                case 'clearDeviceRevocationMarker':
                  final reqSpace = args['spaceId']?.toString().trim() ?? '';
                  final reqDevice = args['deviceId']?.toString().trim() ?? '';
                  if (reqSpace.isEmpty || reqSpace == '*') {
                    nativeRevocationMarkers.clear();
                  } else {
                    nativeRevocationMarkers.removeWhere((_, v) {
                      final s = v['spaceId']?.toString() ?? '';
                      final d = v['deviceId']?.toString() ?? '';
                      return s == reqSpace &&
                          (reqDevice.isEmpty || d == reqDevice);
                    });
                  }
                  return const <String, Object?>{'ok': true};
                case 'startLanDiscoveryAndServer':
                  lanStartCalls++;
                  return const <String, Object?>{'ok': true};
                case 'testWebDavConnection':
                case 'saveWebDavConfig':
                  webDavCallCount++;
                  return const <String, Object?>{'ok': true};
                case 'saveSpaceKey':
                case 'storeSpaceMasterKey':
                  return const <String, Object?>{'ok': true};
                case 'hasSpaceKey':
                case 'hasSpaceMasterKey':
                case 'loadSpaceMasterKey':
                  return const <String, Object?>{
                    'ok': true,
                    'hasKey': true,
                    'found': true,
                  };
                case 'getExclusiveBindingLock':
                  return const <String, Object?>{'ok': true, 'locked': false};
                case 'clearCloudSession':
                case 'clearSpaceKey':
                case 'clearSpaceMasterKey':
                  return const <String, Object?>{'ok': true};
                default:
                  throw MissingPluginException('stubbed in persistCh');
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(persistCh, null);
        });

        const int nowMs = 1776218000000;
        final credStore = InMemoryCloudSessionCredentialStore();
        final alice = CoupleSpaceStore(
          initialMemberId: 'mem_p12c_a',
          initialDeviceId: 'dev_p12c_a',
          initialDisplayName: '林深',
          syncChannel: persistCh,
          cloudCredentialStore: credStore,
          enableDiskPersistence: true,
          nowMsProvider: () => nowMs,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_p12c_b',
          initialDeviceId: 'dev_p12c_b',
          initialDisplayName: '阿柠',
          nowMsProvider: () => nowMs + 500,
        );
        addTearDown(() {
          alice.dispose();
          bob.dispose();
        });

        late String spaceId;
        late Map<String, dynamic> staleUnrevokedSnapshot;
        var cloudMode = 'healthy';
        var cloudPushCount = 0;
        var cloudHttpCalls = 0;
        CloudSyncTransport makeCloud() {
          return CloudSyncTransport(
            httpClient: _MockCloudHttpClient((call) async {
              cloudHttpCalls++;
              if (call.method == 'POST' &&
                  call.uri.path == CloudApiRoutes.spaceOpsPath(spaceId)) {
                cloudPushCount++;
              }
              if (call.method == 'GET' &&
                  call.uri.path == CloudApiRoutes.healthPath) {
                return CloudHttpResponse(
                  statusCode: 200,
                  bodyBytes: Uint8List.fromList(
                    utf8.encode(
                      jsonEncode(<String, Object?>{
                        'status': 'ok',
                        'service': 'withyou-couple-sync',
                        'apiVersion': 1,
                        'protocolVersion': 1,
                        'e2eeRequired': true,
                        'zeroKnowledge': true,
                        'serverTimeMs': nowMs,
                      }),
                    ),
                  ),
                );
              }
              if (cloudMode == 'revoked') {
                return CloudHttpResponse(
                  statusCode: 403,
                  bodyBytes: Uint8List.fromList(
                    utf8.encode(
                      jsonEncode(<String, Object?>{
                        'error': 'DEVICE_REVOKED',
                        'message': 'Device revoked',
                      }),
                    ),
                  ),
                );
              }
              return CloudHttpResponse(
                statusCode: 200,
                bodyBytes: Uint8List.fromList(
                  utf8.encode(
                    jsonEncode(<String, Object?>{
                      'spaceId': spaceId,
                      'usedBytes': 0,
                      'quotaBytes': 1024 * 1024 * 500,
                      'remainingBytes': 1024 * 1024 * 500,
                      'blobCount': 0,
                      'latestCursor': 0,
                      'memberCount': 2,
                      'activeDeviceCount': 2,
                      'onlineWsCount': 1,
                      'maxMembers': 2,
                      'e2eeZeroKnowledge': true,
                      'serverTimeMs': nowMs,
                      'items': const <Object?>[],
                      'hasMore': false,
                    }),
                  ),
                ),
              );
            }),
            webSocketConnector: _NoopCloudWebSocketConnector(),
            credentialStore: credStore,
            nowMsProvider: () => nowMs,
            enableRealtimeWebSocket: false,
          );
        }

        CloudSyncTransport? cloudTransport;
        CloudSyncTransport? freshColdCloud;
        CloudSyncTransport? freezeCloud;
        addTearDown(() => tester.runAsync(() async {
          await cloudTransport?.dispose();
          await freshColdCloud?.dispose();
          await freezeCloud?.dispose();
        }));

        await tester.runAsync(() async {
          alice.debugRevocationPersistRetryDelayOverride = const Duration(
            milliseconds: 25,
          );
          cloudTransport = makeCloud();
          final inv = await alice.createWaxPairingInvite(spaceName: '撤权落盘加固');
          spaceId = inv.spaceId;
          await bob.acceptWaxPairingInvite(inv, myDisplayName: '阿柠');
          await alice.completePairingWithReceiptAsync(
            bob.buildPartnerPairingReceipt()!,
          );
          await alice.connectTransport(
            cloudTransport!,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
              endpointUrl: 'https://relay-rev.example.com',
              cloudBaseUrl: 'https://relay-rev.example.com',
              sessionToken: 'tok_ok',
            ),
          );
          await alice.flushChanges();
          staleUnrevokedSnapshot = alice.exportPersistenceSnapshot();

          // 场景 1（P1-2 + P1-3）：运行期已连接态收到 Cloud 403 DEVICE_REVOKED + 首次写盘失败
          // 验证运行期立即卸下活动通道、保留撤权诊断态，且不依赖退后台由前台重试 Timer 自动补写成功！
          expect(alice.activeTransport, same(cloudTransport));
          failNextSave = true;
          cloudMode = 'revoked';
          await alice.syncNow();
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(alice.isCurrentDeviceRevoked, isTrue);
          expect(alice.activeTransport, isNull);
          expect(
            alice.cloudReadinessState,
            CloudReadinessState.deviceRevoked,
          );
          expect(alice.hasPendingRevocationPersistence, isTrue);

          // 场景 1B（P1-1 首次写盘抛 DISK_FULL 且尚未重试前直接冷启，通过忠实持久化替身恢复，绝不偷传内存快照！）
          final coldBeforeRetry = CoupleSpaceStore(
            syncChannel: persistCh,
            cloudCredentialStore: credStore,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 7500,
          );
          addTearDown(coldBeforeRetry.dispose);
          expect(await coldBeforeRetry.load(), isTrue);
          expect(
            coldBeforeRetry.isCurrentDeviceRevoked,
            isTrue,
            reason: '主快照首次 DISK_FULL 后重试前强停冷启必须保留撤权态',
          );
          expect(coldBeforeRetry.isOutboundSyncBlocked, isTrue);
          expect(coldBeforeRetry.canFallbackToLanFromCloud, isFalse);

          // 旧未撤权快照注入绝不能洗白撤权态！
          alice.importPersistenceSnapshot(staleUnrevokedSnapshot);
          expect(alice.isCurrentDeviceRevoked, isTrue);

          // 同一被吊销的 cloudTransport 及新建 CloudSyncTransport 均被严格拦截，同屏信令/LAN/WebDAV 全部 0 外发
          cloudMode = 'healthy';
          final httpCallsBeforeRevokedProbes = cloudHttpCalls;
          expect(
            await alice.connectTransport(
              cloudTransport!,
              configOverride: SyncTransportConfig(
                spaceId: spaceId,
                memberId: alice.myMemberId,
                deviceId: alice.myDeviceId,
                endpointUrl: 'https://relay-rev.example.com',
                cloudBaseUrl: 'https://relay-rev.example.com',
                sessionToken: 'stale_tok',
              ),
            ),
            isFalse,
          );
          expect(await alice.ensureLanListeningOrRescan(), isFalse);
          expect(
            await alice.connectTransport(
              WebDavSyncTransport(channel: persistCh),
              configOverride: SyncTransportConfig(
                spaceId: spaceId,
                memberId: alice.myMemberId,
                deviceId: alice.myDeviceId,
                webdavBaseUrl: 'https://dav.example.com',
                webdavUsername: 'u',
                extra: const <String, Object?>{'webdavPassword': 'p'},
              ),
            ),
            isFalse,
          );
          // 验证同屏实时信令（Broadcast / Ripple / Follower / Leave）全部受撤权门控阻断
          expect(
            await alice.broadcastCoViewState(
              sessionId: 'cv_$spaceId',
              activeAlbumId: 'album_rev',
              activePhotoId: 'photo_blocked_revoked',
            ),
            isFalse,
          );
          expect(
            await alice.emitCoViewRipple(
              normalizedX: 0.5,
              normalizedY: 0.5,
            ),
            isFalse,
          );
          expect(
            await alice.joinCoViewAsFollower(
              CoViewState(
                sessionId: 'cv_$spaceId',
                leaderMemberId: bob.myMemberId,
                leaderDeviceId: bob.myDeviceId,
                activeAlbumId: 'album_rev',
                activePhotoId: 'photo_blocked_revoked',
                updatedAtMs: nowMs + 1000,
                isFollowing: true,
                participantDeviceIds: <String>{bob.myDeviceId},
              ),
            ),
            isFalse,
          );
          expect(await alice.leaveCoViewAsFollower(), isFalse);
          await alice.addPhoto(
            photoId: 'photo_blocked_revoked',
            albumId: 'album_rev',
            caption: '已撤权不可外发',
          );
          final syncRes = await alice.syncNow();
          expect(syncRes.executed, isFalse);
          expect(syncRes.skippedReason, 'device_revoked');
          final blobRes = await alice.uploadEncryptedBlob(
            blobHash: 'a' * 64,
            tier: SyncBlobTier.thumbnail,
            encryptedBytes: Uint8List(48),
          );
          expect(blobRes.ok, isFalse);
          expect(blobRes.errorCode, 'device_revoked');
          expect(cloudHttpCalls, httpCallsBeforeRevokedProbes);
          expect(lanStartCalls, 0);
          expect(webDavCallCount, 0);
          expect(cloudPushCount, 0);

          // 场景 2（P1-3 前台自动退避重试）：磁盘恢复正常后不切后台，前台重试 Timer 自动补写成功！
          failNextSave = false;
          final beforeAutoRetrySaves = saveCallCount;
          await Future<void>.delayed(const Duration(milliseconds: 90));
          expect(saveCallCount, greaterThan(beforeAutoRetrySaves));
          expect(alice.hasPendingRevocationPersistence, isFalse);
          expect(lastPersistedJson, isNotNull);

          // 场景 3（P1-2 冷启新 Cloud 实例与生产 onConnectCloud 全部拒绝且 0 外发）
          final coldAfterKill = CoupleSpaceStore(
            syncChannel: persistCh,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 8000,
          );
          addTearDown(coldAfterKill.dispose);
          expect(await coldAfterKill.load(), isTrue);
          expect(coldAfterKill.isCurrentDeviceRevoked, isTrue);
          expect(coldAfterKill.canFallbackToLanFromCloud, isFalse);

          final httpBeforeColdCloud = cloudHttpCalls;
          freshColdCloud = makeCloud();
          expect(
            await coldAfterKill.connectTransport(
              freshColdCloud!,
              configOverride: SyncTransportConfig(
                spaceId: spaceId,
                memberId: coldAfterKill.myMemberId,
                deviceId: coldAfterKill.myDeviceId,
                endpointUrl: 'https://relay-rev.example.com',
                cloudBaseUrl: 'https://relay-rev.example.com',
                sessionToken: 'fresh_but_revoked_tok',
              ),
            ),
            isFalse,
          );
          // 模拟真实 home_shell_page.dart 生产连接回调（onConnectCloud / onConnectLan* / onConnectWebDav）全部短路拒绝且 0 外联
          var prodCloudFactoryInvoked = 0;
          var prodLanFactoryInvoked = 0;
          var prodWebDavFactoryInvoked = 0;
          final prodCallbacks = HomeShellPage.buildCoupleSyncConnectionCallbacks(
            store: coldAfterKill,
            factories: <SyncTransportKind, CoupleSyncTransport Function()>{
              SyncTransportKind.cloud: () {
                prodCloudFactoryInvoked++;
                return makeCloud();
              },
              SyncTransportKind.lan: () {
                prodLanFactoryInvoked++;
                return LanRealtimeTransport.live(channel: persistCh);
              },
              SyncTransportKind.webdav: () {
                prodWebDavFactoryInvoked++;
                return WebDavSyncTransport(channel: persistCh);
              },
            },
          );
          expect(
            await prodCallbacks.onConnectCloud!(
              SyncTransportConfig(
                spaceId: spaceId,
                memberId: coldAfterKill.myMemberId,
                deviceId: coldAfterKill.myDeviceId,
                endpointUrl: 'https://relay-rev.example.com',
                cloudBaseUrl: 'https://relay-rev.example.com',
                sessionToken: 'prod_tok',
              ),
            ),
            isFalse,
          );
          expect(
            await prodCallbacks.onConnectLan!('192.168.31.88', 48720),
            isFalse,
          );
          expect(
            await prodCallbacks.onConnectLanWithCandidates!(
              '192.168.31.88',
              48720,
              const <String>['192.168.31.88'],
            ),
            isFalse,
          );
          expect(
            await prodCallbacks.onConnectWebDav!(
              SyncTransportConfig(
                spaceId: spaceId,
                memberId: coldAfterKill.myMemberId,
                deviceId: coldAfterKill.myDeviceId,
                webdavBaseUrl: 'https://dav.example.com',
                webdavUsername: 'u',
                extra: const <String, Object?>{'webdavPassword': 'p'},
              ),
            ),
            isFalse,
          );
          expect(prodCloudFactoryInvoked, 0);
          expect(prodLanFactoryInvoked, 0);
          expect(prodWebDavFactoryInvoked, 0);
          expect(
            await coldAfterKill.autoReconnectFromSavedMeta(
              <SyncTransportKind, CoupleSyncTransport Function()>{
                SyncTransportKind.cloud: makeCloud,
                SyncTransportKind.lan: () =>
                    LanRealtimeTransport.live(channel: persistCh),
                SyncTransportKind.webdav: () =>
                    WebDavSyncTransport(channel: persistCh),
              },
            ),
            isFalse,
          );
          expect(coldAfterKill.isCurrentDeviceRevoked, isTrue);
          expect(coldAfterKill.activeTransport, isNull);
          expect(cloudHttpCalls, httpBeforeColdCloud);
          expect(lanStartCalls, 0);
          expect(webDavCallCount, 0);
          expect(cloudPushCount, 0);

          // 已撤权设备执行本地解绑（gracefulUnbind）绝不向远端发解绑包且记入解绑墓碑，禁止通过旧未撤权快照复活权限
          await coldAfterKill.gracefulUnbind();
          expect(coldAfterKill.isPaired, isFalse);
          expect(cloudHttpCalls, httpBeforeColdCloud);
          expect(lanStartCalls, 0);
          expect(webDavCallCount, 0);
          expect(
            () => coldAfterKill.importPersistenceSnapshot(
              staleUnrevokedSnapshot,
            ),
            throwsA(isA<PairingExclusiveLockException>()),
          );
          expect(coldAfterKill.isPaired, isFalse);
          expect(coldAfterKill.activeTransport, isNull);

          // 场景 4（P1-1 存储冻结期发生撤权 -> 冻结期内立即强停冷启仍受撤权门控 -> 解冻零防抖补写主快照）
          nativeRevocationMarkers.clear();
          lastPersistedJson = jsonEncode(staleUnrevokedSnapshot);
          final freezeAlice = CoupleSpaceStore(
            initialMemberId: alice.myMemberId,
            initialDeviceId: alice.myDeviceId,
            initialDisplayName: '林深',
            syncChannel: persistCh,
            cloudCredentialStore: credStore,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 10000,
          );
          addTearDown(freezeAlice.dispose);
          expect(await freezeAlice.load(), isTrue);
          freezeCloud = makeCloud();
          cloudMode = 'healthy';
          await freezeAlice.connectTransport(
            freezeCloud!,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: freezeAlice.myMemberId,
              deviceId: freezeAlice.myDeviceId,
              endpointUrl: 'https://relay-rev.example.com',
              cloudBaseUrl: 'https://relay-rev.example.com',
              sessionToken: 'tok_freeze',
            ),
          );
          await freezeAlice.flushChanges();
          await freezeAlice.beginExclusiveStorageFreeze();
          final savesDuringFreezeStart = saveCallCount;
          cloudMode = 'revoked';
          await freezeAlice.syncNow();
          expect(freezeAlice.isCurrentDeviceRevoked, isTrue);
          expect(freezeAlice.hasPendingRevocationPersistence, isTrue);
          expect(saveCallCount, savesDuringFreezeStart);

          // 冻结尚未解冻即强停冷启（完全走忠实持久化替身 load()）-> 依然保留撤权并阻断外发
          final coldDuringFreeze = CoupleSpaceStore(
            syncChannel: persistCh,
            cloudCredentialStore: credStore,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 10500,
          );
          addTearDown(coldDuringFreeze.dispose);
          expect(await coldDuringFreeze.load(), isTrue);
          expect(coldDuringFreeze.isCurrentDeviceRevoked, isTrue);
          expect(coldDuringFreeze.isOutboundSyncBlocked, isTrue);

          // 解冻后无需等待 350ms 防抖，30ms 内立即完成撤权主快照补写
          freezeAlice.endExclusiveStorageFreeze();
          await Future<void>.delayed(const Duration(milliseconds: 40));
          expect(saveCallCount, greaterThan(savesDuringFreezeStart));
          expect(freezeAlice.hasPendingRevocationPersistence, isFalse);

          // 场景 5（P1-1 主快照写盘进行中强停冷启：旧写盘被 Completer 挂起期间收到撤权，强停冷启保留撤权，放行旧写盘绝不覆写撤权快照）
          nativeRevocationMarkers.clear();
          lastPersistedJson = jsonEncode(staleUnrevokedSnapshot);
          final inflightAlice = CoupleSpaceStore(
            initialMemberId: alice.myMemberId,
            initialDeviceId: alice.myDeviceId,
            initialDisplayName: '林深',
            syncChannel: persistCh,
            cloudCredentialStore: credStore,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 12000,
          );
          addTearDown(inflightAlice.dispose);
          expect(await inflightAlice.load(), isTrue);
          final inflightCloud = makeCloud();
          addTearDown(inflightCloud.dispose);
          cloudMode = 'healthy';
          await inflightAlice.connectTransport(
            inflightCloud,
            configOverride: SyncTransportConfig(
              spaceId: spaceId,
              memberId: inflightAlice.myMemberId,
              deviceId: inflightAlice.myDeviceId,
              endpointUrl: 'https://relay-rev.example.com',
              cloudBaseUrl: 'https://relay-rev.example.com',
              sessionToken: 'tok_inflight',
            ),
          );
          await inflightAlice.flushChanges();
          final pendingDiskWriteGate = Completer<void>();
          inFlightSaveGate = pendingDiskWriteGate;
          final slowOldFlush = inflightAlice.flushChanges();
          await Future<void>.delayed(const Duration(milliseconds: 10));
          cloudMode = 'revoked';
          await inflightAlice.syncNow();
          expect(inflightAlice.isCurrentDeviceRevoked, isTrue);
          // 写盘尚未完成即强停冷启 -> 忠实持久化替身立即保持撤权门控
          final coldDuringWrite = CoupleSpaceStore(
            syncChannel: persistCh,
            cloudCredentialStore: credStore,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 12500,
          );
          addTearDown(coldDuringWrite.dispose);
          expect(await coldDuringWrite.load(), isTrue);
          expect(coldDuringWrite.isCurrentDeviceRevoked, isTrue);
          expect(coldDuringWrite.isOutboundSyncBlocked, isTrue);
          // 放行旧挂起写盘 -> 串行写队列必须紧跟补写撤权快照，绝不被旧快照覆盖
          pendingDiskWriteGate.complete();
          await slowOldFlush;
          await Future<void>.delayed(const Duration(milliseconds: 40));
          nativeRevocationMarkers.clear();
          final coldFromSnapshotOnly = CoupleSpaceStore(
            syncChannel: persistCh,
            cloudCredentialStore: credStore,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 12800,
          );
          addTearDown(coldFromSnapshotOnly.dispose);
          expect(await coldFromSnapshotOnly.load(), isTrue);
          expect(
            coldFromSnapshotOnly.isCurrentDeviceRevoked,
            isTrue,
            reason: '进行中旧写盘放行后，串行队列必须保证最终落盘主快照包含撤权态',
          );

          // A kill before any revocation write takes effect leaves all durable data old.
          nativeRevocationMarkers.clear();
          lastPersistedJson = jsonEncode(staleUnrevokedSnapshot);
          await credStore.save(CloudStoredSession(
            spaceId: spaceId,
            memberId: alice.myMemberId,
            deviceId: alice.myDeviceId,
            baseUrl: 'https://relay-rev.example.com',
            accessToken: 'pre_revocation_fixture',
            refreshToken: '',
            accessTokenExpiresAtMs: nowMs + 600000,
          ));
          final coldWithOldCredential = CoupleSpaceStore(
            syncChannel: persistCh,
            cloudCredentialStore: credStore,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 13500,
          );
          addTearDown(coldWithOldCredential.dispose);
          expect(await coldWithOldCredential.load(), isTrue);
          expect(
            coldWithOldCredential.isOutboundSyncBlocked,
            isTrue,
            reason: 'A pre-revocation credential cannot authorize outbound on cold start',
          );
          expect(coldWithOldCredential.isCloudAuthorizationUnverified, isTrue);
          expect(coldWithOldCredential.canFallbackToLanFromCloud, isFalse);
          expect(
            (await coldWithOldCredential.syncNow()).skippedReason,
            'authorization_unverified',
          );

          final otherEndpoint = makeCloud();
          addTearDown(otherEndpoint.dispose);
          final callsBeforeOtherEndpoint = cloudHttpCalls;
          expect(
            await coldWithOldCredential.connectTransport(
              otherEndpoint,
              configOverride: SyncTransportConfig(
                spaceId: spaceId,
                memberId: alice.myMemberId,
                deviceId: alice.myDeviceId,
                cloudBaseUrl: 'https://other-relay.example.com',
              ),
            ),
            isFalse,
          );
          expect(cloudHttpCalls, callsBeforeOtherEndpoint);
          expect(coldWithOldCredential.isOutboundSyncBlocked, isTrue);

          final unreachableTransport = CloudSyncTransport(
            httpClient: _MockCloudHttpClient(
              (_) async => CloudHttpResponse(
                statusCode: 503,
                bodyBytes: Uint8List(0),
              ),
            ),
            credentialStore: credStore,
            enableRealtimeWebSocket: false,
          );
          addTearDown(unreachableTransport.dispose);
          expect(
            await coldWithOldCredential.verifySavedCloudAuthorization(
              () => unreachableTransport,
            ),
            isFalse,
          );
          expect(coldWithOldCredential.isOutboundSyncBlocked, isTrue);

          final verificationTransport = makeCloud();
          addTearDown(verificationTransport.dispose);
          cloudMode = 'healthy';
          expect(
            await coldWithOldCredential.autoReconnectFromSavedMeta(
              {SyncTransportKind.cloud: () => verificationTransport},
            ),
            isTrue,
          );
          expect(verificationTransport.isAuthenticated, isTrue);
          expect(coldWithOldCredential.isOutboundSyncBlocked, isFalse);

          final explicitLanSnapshot = Map<String, dynamic>.from(staleUnrevokedSnapshot);
          explicitLanSnapshot['space'] = Map<String, dynamic>.from(
            explicitLanSnapshot['space'] as Map,
          )..['transportKind'] = 'lan';
          explicitLanSnapshot['transportMeta'] = <String, Object?>{
            'cloudUrl': 'https://relay-rev.example.com',
            'preferredTransportKind': 'lan',
            'transportPreferenceSource': 'explicit_user',
          };
          lastPersistedJson = jsonEncode(explicitLanSnapshot);
          final explicitLanCold = CoupleSpaceStore(
            syncChannel: persistCh,
            cloudCredentialStore: credStore,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 13800,
          );
          addTearDown(explicitLanCold.dispose);
          expect(await explicitLanCold.load(), isTrue);
          expect(explicitLanCold.isOutboundSyncBlocked, isTrue);
          final pushesBeforeVerification = cloudPushCount;
          expect(
            await explicitLanCold.verifySavedCloudAuthorization(makeCloud),
            isTrue,
          );
          expect(explicitLanCold.isOutboundSyncBlocked, isFalse);
          expect(explicitLanCold.space.transportKind, SyncTransportKind.lan);
          expect(explicitLanCold.activeTransport, isNull);
          expect(cloudPushCount, pushesBeforeVerification);

          final legacyWithoutCredential = Map<String, dynamic>.from(
            staleUnrevokedSnapshot,
          )..remove('cloudSessionEstablishedSpaceId');
          lastPersistedJson = jsonEncode(legacyWithoutCredential);
          await credStore.clear(spaceId: spaceId);
          final legacyCold = CoupleSpaceStore(
            syncChannel: persistCh,
            cloudCredentialStore: credStore,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 13900,
          );
          addTearDown(legacyCold.dispose);
          expect(await legacyCold.load(), isTrue);
          expect(
            legacyCold.isOutboundSyncBlocked,
            isTrue,
            reason: 'An old Cloud configuration must stay gated when only credential deletion survived the kill',
          );

          // 场景 6（极端双失败：主快照写 DISK_FULL 且独立原生围栏也失败 -> 冷启进入 isCloudAuthorizationUnverified fail-closed，阻断业务外发，生产 onConnectCloud 只读核验 403 升级为已撤权）
          nativeRevocationMarkers.clear();
          lastPersistedJson = jsonEncode(staleUnrevokedSnapshot);
          await credStore.clear(spaceId: spaceId);
          failRevocationMarker = true;
          final coldUnverified = CoupleSpaceStore(
            syncChannel: persistCh,
            cloudCredentialStore: credStore,
            enableDiskPersistence: true,
            nowMsProvider: () => nowMs + 14000,
          );
          addTearDown(coldUnverified.dispose);
          expect(await coldUnverified.load(), isTrue);
          expect(coldUnverified.isCloudAuthorizationUnverified, isTrue);
          expect(coldUnverified.isOutboundSyncBlocked, isTrue);
          expect(coldUnverified.canFallbackToLanFromCloud, isFalse);
          expect(await coldUnverified.ensureLanListeningOrRescan(), isFalse);
          final unverifiedBindings =
              HomeShellPage.buildCoupleSyncConnectionCallbacks(
                store: coldUnverified,
                factories: <SyncTransportKind, CoupleSyncTransport Function()>{
                  SyncTransportKind.cloud: makeCloud,
                  SyncTransportKind.lan: () =>
                      LanRealtimeTransport.live(channel: persistCh),
                  SyncTransportKind.webdav: () =>
                      WebDavSyncTransport(channel: persistCh),
                },
              );
          expect(
            await unverifiedBindings.onConnectLan!('192.168.31.88', 48720),
            isFalse,
          );
          expect(
            await unverifiedBindings.onConnectWebDav!(
              SyncTransportConfig(
                spaceId: spaceId,
                memberId: coldUnverified.myMemberId,
                deviceId: coldUnverified.myDeviceId,
                webdavBaseUrl: 'https://dav.example.com',
                webdavUsername: 'u',
                extra: const <String, Object?>{'webdavPassword': 'p'},
              ),
            ),
            isFalse,
          );
          expect(
            await coldUnverified.broadcastCoViewState(
              sessionId: 'cv_unverified',
              activeAlbumId: 'a1',
              activePhotoId: 'p1',
            ),
            isFalse,
          );
          // 只读 Cloud 核验收到 403 DEVICE_REVOKED -> 立刻永久锁定 isCurrentDeviceRevoked = true，且后续 onConnectCloud 亦 0 外发
          failRevocationMarker = false;
          cloudMode = 'revoked';
          expect(
            await unverifiedBindings.onConnectCloud!(
              SyncTransportConfig(
                spaceId: spaceId,
                memberId: coldUnverified.myMemberId,
                deviceId: coldUnverified.myDeviceId,
                endpointUrl: 'https://relay-rev.example.com',
                cloudBaseUrl: 'https://relay-rev.example.com',
                sessionToken: 'recheck_tok',
              ),
            ),
            isFalse,
          );
          expect(coldUnverified.isCurrentDeviceRevoked, isTrue);
          expect(coldUnverified.canVerifyCloudAuthorization, isFalse);
          final callsAfterLocked = cloudHttpCalls;
          cloudMode = 'healthy';
          expect(
            await unverifiedBindings.onConnectCloud!(
              SyncTransportConfig(
                spaceId: spaceId,
                memberId: coldUnverified.myMemberId,
                deviceId: coldUnverified.myDeviceId,
                endpointUrl: 'https://relay-rev.example.com',
                cloudBaseUrl: 'https://relay-rev.example.com',
                sessionToken: 'recheck_tok_2',
              ),
            ),
            isFalse,
          );
          expect(cloudHttpCalls, callsAfterLocked);
        });
      },
    );

    testWidgets(
      'V11.8(5188) 回归：同步页净化 WithYouSync-dev_ 技术设备名为友好称呼，且已连线时不渲染冗余可一键直连绿条',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pair = await _createPairedStores();
        addTearDown(() {
          pair.me.dispose();
          pair.partner.dispose();
        });

        final fakeTransport = _FakeNearbyLanTransport();
        addTearDown(fakeTransport.dispose);
        await pair.me.connectTransport(
          fakeTransport,
          configOverride: SyncTransportConfig(
            spaceId: pair.me.space.spaceId,
            memberId: pair.me.myMemberId,
            deviceId: pair.me.myDeviceId,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: pair.me,
              theme: _makeTheme(GalleryThemeId.warmPaper),
              localLanHostHint: '192.168.31.66',
              localLanPortHint: 48720,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        // 1. 未连线状态下发现 WithYouSync-dev_ 技术串设备，自动净化且不暴露技术标识
        fakeTransport.emitPeers(const <SyncPeerPresence>[
          SyncPeerPresence(
            deviceId: 'dev_tech_peer',
            memberId: 'mem_ta',
            deviceName: 'WithYouSync-dev_aVb2YdZ36W4=',
            host: '192.168.31.99',
            port: 48720,
          ),
        ]);
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.textContaining('WithYouSync-'), findsNothing);
        expect(find.textContaining('dev_aVb2YdZ36W4'), findsNothing);
        expect(find.text('「阿柠」的设备'), findsOneWidget);
        expect(find.byKey(const Key('sync_nearby_peer_connect_btn_0')), findsOneWidget);

        // 2. 连线成功（真实 LanRealtimeTransport hasLiveConnectedPeer == true）后，
        // 即使发现列表非空也立即隐藏冗余一键直连绿条
        const int liveNowMs = 1776000000000;
        final lanHub = _InMemoryLanHub(
          hostA: '192.168.31.66',
          portA: 48720,
          candidateIpsA: const <String>['192.168.31.66'],
          hostB: '192.168.31.99',
          portB: 48721,
        )..install();
        addTearDown(lanHub.dispose);

        final aliceLive = CoupleSpaceStore(
          initialMemberId: 'mem_me_live',
          initialDeviceId: 'dev_me_live',
          initialDisplayName: '林深',
          initialDeviceName: '林深的手机',
          syncChannel: lanHub.channelA,
          nowMsProvider: () => liveNowMs,
        );
        final bobLive = CoupleSpaceStore(
          initialMemberId: 'mem_ta_live',
          initialDeviceId: 'dev_ta_live',
          initialDisplayName: '阿柠',
          initialDeviceName: '阿柠的手机',
          syncChannel: lanHub.channelB,
          nowMsProvider: () => liveNowMs + 500,
        );
        aliceLive.debugLanTransportFactory = lanHub.createTransportA;
        bobLive.debugLanTransportFactory = lanHub.createTransportB;
        addTearDown(() {
          aliceLive.dispose();
          bobLive.dispose();
        });

        await tester.runAsync(() async {
          final invite = await aliceLive.createWaxPairingInvite(
            spaceName: '海风与晚霞',
          );
          await bobLive.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
          final receipt = bobLive.buildPartnerPairingReceipt()!;
          await aliceLive.completePairingWithReceiptAsync(receipt);
          await aliceLive.ensureLanListeningOrRescan();
          final bobLan = lanHub.createTransportB();
          final ok = await bobLive.connectTransport(
            bobLan,
            configOverride: SyncTransportConfig(
              spaceId: aliceLive.space.spaceId,
              memberId: bobLive.myMemberId,
              deviceId: bobLive.myDeviceId,
              lanHost: '192.168.31.66',
              lanPort: 48720,
              bandwidthPolicy: bobLive.space.bandwidthPolicy,
            ),
          );
          expect(ok, isTrue);
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(GalleryThemeId.warmPaper),
            ),
            home: CoupleSyncCenterPage(
              store: aliceLive,
              theme: _makeTheme(GalleryThemeId.warmPaper),
              localLanHostHint: '192.168.31.66',
              localLanPortHint: 48720,
            ),
          ),
        );
        await _drainAsyncAndFrames(tester);

        expect(aliceLive.hasLiveConnectedPeer, isTrue);
        expect(find.byKey(const Key('sync_main_lan_status_strip')), findsNothing);
        expect(find.text('已在附近网络发现，可一键直连'), findsNothing);
        expect(find.text('已连上「阿柠」'), findsWidgets);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );
  });
}

class _RecordedCloudRequest {
  const _RecordedCloudRequest({
    required this.method,
    required this.uri,
    required this.headers,
    required this.bodyBytes,
  });

  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final Uint8List? bodyBytes;
}

class _MockCloudHttpClient implements CloudHttpClient {
  _MockCloudHttpClient(this._handler);

  final Future<CloudHttpResponse> Function(_RecordedCloudRequest call) _handler;

  @override
  Future<CloudHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const <String, String>{},
    Uint8List? bodyBytes,
    Duration timeout = const Duration(seconds: 15),
  }) {
    return _handler(
      _RecordedCloudRequest(
        method: method,
        uri: uri,
        headers: Map<String, String>.from(headers),
        bodyBytes: bodyBytes,
      ),
    );
  }

  @override
  Future<void> close() async {}
}

class _NoopCloudWebSocketConnector implements CloudWebSocketConnector {
  @override
  Future<CloudWebSocketConnection> connect(
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
    Iterable<String>? protocols,
  }) {
    throw StateError('WebSocket disabled in this test');
  }
}

/// 真实双端局域网内存路由器：严格校验 host/port/spaceIdHash，双向转发加密 `lan_frame` 与 `lan_peer_connected` 事件。
class _InMemoryLanHub {
  _InMemoryLanHub({
    required this.hostA,
    required this.portA,
    required this.candidateIpsA,
    required this.hostB,
    required this.portB,
  });

  String hostA;
  int portA;
  List<String> candidateIpsA;
  String hostB;
  int portB;
  Completer<void>? getAddrGateA;
  Future<Map<String, Object?>>? nextGetAddrResultOverrideA;
  bool nextGetAddrThrowsA = false;

  void emitNetworkChangedA({
    required String host,
    required int port,
    required List<String> candidateHosts,
    required bool hasReachableLanIp,
    bool serverRunning = true,
    String gateway = '',
  }) {
    if (_eventsA.isClosed) return;
    _eventsA.add(<String, Object?>{
      'type': 'lan_network_changed',
      'host': host,
      'boundHost': host,
      'localHost': host,
      'port': port,
      'localPort': port,
      'candidateHosts': candidateHosts,
      'allLanIps': candidateHosts,
      'hasReachableLanIp': hasReachableLanIp,
      'serverRunning': serverRunning,
      'gateway': gateway,
      'gatewayIp': gateway,
      'isLikelyEmulatorNat': false,
    });
  }

  final MethodChannel channelA = const MethodChannel('test/v119_lan_hub_a');
  final MethodChannel channelB = const MethodChannel('test/v119_lan_hub_b');
  final StreamController<Object?> _eventsA =
      StreamController<Object?>.broadcast();
  final StreamController<Object?> _eventsB =
      StreamController<Object?>.broadcast();
  final List<LanRealtimeTransport> _created = <LanRealtimeTransport>[];

  bool _listeningA = false;
  bool _listeningB = false;
  String _spaceHashA = '';
  String _spaceHashB = '';
  String _deviceIdA = '';
  String _deviceIdB = '';
  int startServerCallsA = 0;
  int sentFramesCount = 0;
  final Map<String, String> _spaceKeys = <String, String>{};

  LanRealtimeTransport createTransportA() {
    final t = LanRealtimeTransport.live(
      channel: channelA,
      eventStreamOverride: _eventsA.stream,
    );
    _created.add(t);
    return t;
  }

  LanRealtimeTransport createTransportB() {
    final t = LanRealtimeTransport.live(
      channel: channelB,
      eventStreamOverride: _eventsB.stream,
    );
    _created.add(t);
    return t;
  }

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channelA,
      (call) => _handleCall(isA: true, call: call),
    );
    messenger.setMockMethodCallHandler(
      channelB,
      (call) => _handleCall(isA: false, call: call),
    );
  }

  Future<Object?> _handleCall({
    required bool isA,
    required MethodCall call,
  }) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : const <String, Object?>{};
    switch (call.method) {
      case 'getLocalLanAddress':
        if (isA) {
          if (nextGetAddrThrowsA) {
            nextGetAddrThrowsA = false;
            throw PlatformException(
              code: 'LAN_QUERY_ERROR',
              message: 'Simulated query failure',
            );
          }
          final overrideFuture = nextGetAddrResultOverrideA;
          if (overrideFuture != null) {
            nextGetAddrResultOverrideA = null;
            return overrideFuture;
          }
          final gate = getAddrGateA;
          if (gate != null) {
            await gate.future;
          }
        }
        final running = isA ? _listeningA : _listeningB;
        final host = isA ? hostA : hostB;
        final port = isA ? portA : portB;
        final ips = isA ? candidateIpsA : <String>[hostB];
        return <String, Object?>{
          'ok': running,
          'serverRunning': running,
          'host': running ? host : '',
          'port': running ? port : 0,
          'gateway': host.isNotEmpty ? '192.168.43.1' : '',
          'allLanIps': running ? ips : const <String>[],
          'hasReachableLanIp': running && host.isNotEmpty,
          'isLikelyEmulatorNat': false,
        };
      case 'startLanDiscoveryAndServer':
        final hash = (args['spaceIdHash'] as String?)?.trim() ?? '';
        final devId = (args['deviceId'] as String?)?.trim() ?? '';
        if (isA) {
          startServerCallsA++;
          _listeningA = true;
          _spaceHashA = hash;
          if (devId.isNotEmpty) _deviceIdA = devId;
        } else {
          _listeningB = true;
          _spaceHashB = hash;
          if (devId.isNotEmpty) _deviceIdB = devId;
        }
        final host = isA ? hostA : hostB;
        final port = isA ? portA : portB;
        final ips = isA ? candidateIpsA : <String>[hostB];
        return <String, Object?>{
          'ok': true,
          'serverRunning': true,
          'host': host,
          'port': port,
          'gateway': '192.168.43.1',
          'allLanIps': ips,
          'isLikelyEmulatorNat': false,
        };
      case 'connectLanPeer':
        final reqHost = (args['host'] as String?)?.trim() ?? '';
        final reqPort = (args['port'] as num?)?.toInt() ?? 0;
        final reqHash = (args['spaceIdHash'] as String?)?.trim() ?? '';
        final localDev = (args['localDeviceId'] as String?)?.trim() ?? '';
        if (isA) {
          if (localDev.isNotEmpty) _deviceIdA = localDev;
          final match = _listeningB &&
              reqHost == hostB &&
              reqPort == portB &&
              reqHash.isNotEmpty &&
              reqHash == _spaceHashB;
          if (!match) {
            return <String, Object?>{'ok': false, 'error': 'Peer not matched'};
          }
          if (!_eventsB.isClosed) {
            _eventsB.add(<String, Object?>{
              'type': 'lan_peer_connected',
              'peerId': _deviceIdA,
            });
          }
          return <String, Object?>{'ok': true, 'peerId': _deviceIdB};
        } else {
          if (localDev.isNotEmpty) _deviceIdB = localDev;
          final match = _listeningA &&
              (reqHost == hostA || candidateIpsA.contains(reqHost)) &&
              reqPort == portA &&
              reqHash.isNotEmpty &&
              reqHash == _spaceHashA;
          if (!match) {
            return <String, Object?>{'ok': false, 'error': 'Peer not matched'};
          }
          if (!_eventsA.isClosed) {
            _eventsA.add(<String, Object?>{
              'type': 'lan_peer_connected',
              'peerId': _deviceIdB,
            });
          }
          return <String, Object?>{'ok': true, 'peerId': _deviceIdA};
        }
      case 'sendLanFrame':
        sentFramesCount++;
        final bytes = args['payloadBytes'];
        final targetEvents = isA ? _eventsB : _eventsA;
        final senderId = isA ? _deviceIdA : _deviceIdB;
        if (bytes is Uint8List && !targetEvents.isClosed) {
          targetEvents.add(<String, Object?>{
            'type': 'lan_frame',
            'peerId': senderId,
            'payloadBytes': bytes,
          });
        }
        return <String, Object?>{'ok': true};
      case 'listDiscoveredPeers':
        return <String, Object?>{
          'ok': true,
          'running': isA ? _listeningA : _listeningB,
          'host': isA ? hostA : hostB,
          'port': isA ? portA : portB,
          'allLanIps': isA ? candidateIpsA : <String>[hostB],
          'discoveredPeers': const <Map<String, Object?>>[],
        };
      case 'saveSpaceKey':
        final spaceId = args['spaceId']?.toString() ?? '';
        final key = args['keyMaterial']?.toString() ?? '';
        if (spaceId.isNotEmpty && key.isNotEmpty) {
          _spaceKeys[spaceId] = key;
        }
        return const <String, Object?>{'ok': true};
      case 'hasSpaceKey':
        final spaceId = args['spaceId']?.toString() ?? '';
        return <String, Object?>{
          'ok': true,
          'hasKey': _spaceKeys.containsKey(spaceId),
        };
      case 'encryptEnvelope':
        final spaceId = args['spaceId']?.toString() ?? '';
        final key = _spaceKeys[spaceId] ?? '';
        final opsJson = args['opsJson']?.toString() ?? '[]';
        final decoded = (jsonDecode(opsJson) as List<dynamic>)
            .whereType<Map>()
            .map((m) => SyncOp.fromJson(Map<String, dynamic>.from(m)))
            .toList(growable: false);
        final env = SyncCryptoHelper.sealOps(
          envelopeId: args['envelopeId']?.toString() ?? 'env_lan_hub',
          spaceId: spaceId,
          senderMemberId: args['senderMemberId']?.toString() ?? '',
          senderDeviceId: args['senderDeviceId']?.toString() ?? '',
          keyVersion: (args['keyVersion'] as num?)?.toInt() ?? 1,
          spaceKeyMaterial: key,
          ops: decoded,
          sentAtMs: (args['sentAtMs'] as num?)?.toInt() ?? 0,
        );
        return env.toJson();
      case 'decryptEnvelope':
        final spaceId = args['spaceId']?.toString() ?? '';
        final key = _spaceKeys[spaceId] ?? '';
        final env = SyncEnvelopeV1.fromJson(
          Map<String, dynamic>.from(args['envelope'] as Map),
        );
        final ops = SyncCryptoHelper.openOps(
          envelope: env,
          spaceKeyMaterial: key,
        );
        return jsonEncode(ops.map((e) => e.toJson()).toList(growable: false));
      case 'stopLanService':
        if (isA) {
          _listeningA = false;
        } else {
          _listeningB = false;
        }
        return <String, Object?>{'ok': true};
      default:
        throw MissingPluginException('stubbed in _InMemoryLanHub');
    }
  }

  Future<void> dispose() async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channelA, null);
    messenger.setMockMethodCallHandler(channelB, null);
    for (final t in _created) {
      await t.dispose();
    }
    await _eventsA.close();
    await _eventsB.close();
  }
}

/// 内存 WebDAV 原生通道桩：支持健康/503不可达/401与403凭据校验、密文 OpLog 真实落盘与双端互拉。
class _InMemoryWebDavNativeHost {
  _InMemoryWebDavNativeHost({required String channelName})
    : channel = MethodChannel(channelName);

  final MethodChannel channel;
  String mode = 'healthy'; // healthy | not_configured | dns_error | tls_error | unreachable | auth_401 | auth_403 | check_password
  String savedUsername = '';
  String savedPassword = '';
  String requiredPassword = 'old_app_password';
  Completer<void>? delayedConnection;
  Completer<void>? delayedSave;
  Completer<void>? delayedSyncPut;
  bool failNextSaveConfig = false;
  Future<Map<String, Object?>>? nextTestConnectionOverride;
  int saveConfigCalls = 0;
  int staleCommitRejections = 0;
  int lastCommittedGeneration = 0;
  int configRevision = 0;
  int testConnectionCalls = 0;
  int ensureDirsCalls = 0;
  bool? lastProbeOnly;
  bool? lastProbeEnsureDirs;
  int putCount = 0;

  final Map<String, String> _spaceKeys = <String, String>{};
  final Map<String, ({String memberId, String cursor, Uint8List bytes})>
  _remoteFiles =
      <String, ({String memberId, String cursor, Uint8List bytes})>{};

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, _handleCall);
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  }

  Map<String, Object?>? _checkErrorMode({String? overridePassword}) {
    if (mode == 'not_configured') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 0,
        'errorMessage': 'WebDAV not configured',
      };
    }
    if (mode == 'not_configured_structured') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 0,
        'errorCode': 'WEBDAV_CREDENTIALS_MISSING',
        'errorMessage': 'WebDAV not configured',
      };
    }
    if (mode == 'legacy_dns_401_without_error_code') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 0,
        'errorMessage': 'DNS failed for dav-401.example.com',
      };
    }
    if (mode == 'legacy_tls_403_without_error_code') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 0,
        'errorMessage': 'SSLHandshakeException: cert 403 failed',
      };
    }
    if (mode == 'dns_error') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 0,
        'errorCode': 'dns_error',
        'errorMessage': 'Unable to resolve host "dav.example.com"',
      };
    }
    if (mode == 'tls_error') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 0,
        'errorCode': 'tls_error',
        'errorMessage': 'SSLHandshakeException: certificate verify failed',
      };
    }
    if (mode == 'unreachable') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 503,
        'errorCode': 'http_503',
        'errorMessage': 'Service Unavailable',
      };
    }
    if (mode == 'dns_error_with_401') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 0,
        'errorCode': 'dns_error',
        'errorMessage': 'UnknownHostException: dav-401.internal',
      };
    }
    if (mode == 'tls_error_with_403') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 0,
        'errorCode': 'tls_error',
        'errorMessage': 'SSLHandshakeException: cert serial 403 invalid',
      };
    }
    if (mode == 'unreachable_with_401') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 503,
        'errorCode': 'http_503',
        'errorMessage': 'Upstream node 401 temporarily unavailable',
      };
    }
    if (mode == 'auth_401') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 401,
        'errorCode': 'http_401',
        'errorMessage': 'HTTP 401 Unauthorized',
      };
    }
    if (mode == 'auth_403') {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 403,
        'errorCode': 'http_403',
        'errorMessage': 'HTTP 403 Forbidden',
      };
    }
    final effectivePassword = overridePassword ?? savedPassword;
    if (mode == 'check_password' && effectivePassword != requiredPassword) {
      return const <String, Object?>{
        'ok': false,
        'statusCode': 401,
        'errorCode': 'http_401',
        'errorMessage': 'HTTP 401 Invalid credentials',
      };
    }
    return null;
  }

  Future<Object?> _handleCall(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : const <String, Object?>{};
    switch (call.method) {
      case 'saveSpaceKey':
        final spaceId = args['spaceId']?.toString() ?? '';
        final key = args['keyMaterial']?.toString() ?? '';
        if (spaceId.isNotEmpty && key.isNotEmpty) {
          _spaceKeys[spaceId] = key;
        }
        return <String, Object?>{'ok': true};
      case 'hasSpaceKey':
        final spaceId = args['spaceId']?.toString() ?? '';
        return <String, Object?>{
          'ok': true,
          'hasKey': _spaceKeys.containsKey(spaceId),
        };
      case 'encryptEnvelope':
        final spaceId = args['spaceId']?.toString() ?? '';
        final key = _spaceKeys[spaceId] ?? '';
        final opsJson = args['opsJson']?.toString() ?? '[]';
        final decoded = (jsonDecode(opsJson) as List<dynamic>)
            .whereType<Map>()
            .map((m) => SyncOp.fromJson(Map<String, dynamic>.from(m)))
            .toList(growable: false);
        final env = SyncCryptoHelper.sealOps(
          envelopeId: args['envelopeId']?.toString() ?? 'env_dav',
          spaceId: spaceId,
          senderMemberId: args['senderMemberId']?.toString() ?? '',
          senderDeviceId: args['senderDeviceId']?.toString() ?? '',
          keyVersion: (args['keyVersion'] as num?)?.toInt() ?? 1,
          spaceKeyMaterial: key,
          ops: decoded,
          sentAtMs: (args['sentAtMs'] as num?)?.toInt() ?? 0,
        );
        return env.toJson();
      case 'decryptEnvelope':
        final spaceId = args['spaceId']?.toString() ?? '';
        final key = _spaceKeys[spaceId] ?? '';
        final env = SyncEnvelopeV1.fromJson(
          Map<String, dynamic>.from(args['envelope'] as Map),
        );
        final ops = SyncCryptoHelper.openOps(
          envelope: env,
          spaceKeyMaterial: key,
        );
        return jsonEncode(ops.map((e) => e.toJson()).toList(growable: false));
      case 'saveWebDavConfig':
      case 'webdavSaveConfig':
        final writeGate = delayedSave;
        if (writeGate != null) {
          await writeGate.future;
        }
        if (failNextSaveConfig) {
          failNextSaveConfig = false;
          return const <String, Object?>{
            'ok': false,
            'staleCommit': false,
            'errorCode': 'webdav_save_config_failed',
            'errorMessage': 'Simulated native save failure',
          };
        }
        final Object? rawGen = args['commitGeneration'] ?? args['saveEpoch'];
        final int? commitGen = rawGen is num ? rawGen.toInt() : null;
        if (commitGen != null) {
          if (commitGen <= 0 || commitGen <= lastCommittedGeneration) {
            staleCommitRejections++;
            return <String, Object?>{
              'ok': false,
              'staleCommit': true,
              'errorCode': 'stale_webdav_commit',
              'errorMessage': 'Stale WebDAV commit rejected',
              'commitGeneration': commitGen,
              'committedGeneration': lastCommittedGeneration,
              'configRevision': configRevision,
            };
          }
          lastCommittedGeneration = commitGen;
        }
        saveConfigCalls++;
        configRevision++;
        savedUsername = args['username']?.toString().trim() ?? '';
        savedPassword = args['password']?.toString().trim() ?? '';
        return <String, Object?>{
          'ok': true,
          'staleCommit': false,
          'commitGeneration': ?commitGen,
          'committedGeneration': lastCommittedGeneration,
          'configRevision': configRevision,
        };
      case 'invalidateWebDavCommitGeneration':
      case 'advanceWebDavCommitGeneration':
        final Object? rawGen = args['commitGeneration'] ?? args['saveEpoch'];
        final int? commitGen = rawGen is num ? rawGen.toInt() : null;
        if (commitGen != null && commitGen > lastCommittedGeneration) {
          lastCommittedGeneration = commitGen;
        }
        return <String, Object?>{
          'ok': true,
          'committedGeneration': lastCommittedGeneration,
          'configRevision': configRevision,
        };
      case 'webDavEnsureDirs':
        ensureDirsCalls++;
        final err = _checkErrorMode();
        if (err != null) return err;
        return const <String, Object?>{
          'ok': true,
          'statusCode': 201,
          'bytesSent': 64,
          'bytesReceived': 64,
        };
      case 'probeWebDavCredentials':
      case 'testWebDavConnection':
        testConnectionCalls++;
        final bool isProbe =
            call.method == 'probeWebDavCredentials' ||
            args['probeOnly'] == true;
        if (isProbe) {
          lastProbeOnly = true;
          lastProbeEnsureDirs = args['ensureDirs'] == true;
        }
        final overrideFuture = nextTestConnectionOverride;
        if (overrideFuture != null) {
          nextTestConnectionOverride = null;
          return overrideFuture;
        }
        final pending = delayedConnection;
        if (pending != null) {
          await pending.future;
        }
        final probePwd = isProbe ? args['password']?.toString().trim() : null;
        final err = _checkErrorMode(overridePassword: probePwd);
        if (err != null) return err;
        return <String, Object?>{
          'ok': true,
          'statusCode': 200,
          if (isProbe) 'probeOnly': true,
          'bytesSent': 128,
          'bytesReceived': 256,
        };
      case 'webDavPutEncrypted':
        final putGate = delayedSyncPut;
        if (putGate != null) {
          await putGate.future;
        }
        final err = _checkErrorMode();
        if (err != null) return err;
        final relPath = args['relativePath']?.toString() ?? '';
        final memberId = args['memberId']?.toString() ?? '';
        final cursor = args['cursor']?.toString() ?? '';
        final rawBytes = args['encryptedBytes'];
        final bytes = rawBytes is Uint8List
            ? rawBytes
            : Uint8List.fromList((rawBytes as List).cast<int>());
        _remoteFiles[relPath] = (
          memberId: memberId,
          cursor: cursor,
          bytes: bytes,
        );
        putCount++;
        return <String, Object?>{
          'ok': true,
          'statusCode': 201,
          'bytesSent': bytes.length,
          'bytesReceived': 64,
        };
      case 'webDavListOps':
        final err = _checkErrorMode();
        if (err != null) return err;
        final entries = <Map<String, Object?>>[
          for (final entry in _remoteFiles.entries)
            <String, Object?>{
              'name': '${entry.value.cursor}.enc',
              'relativePath': entry.key,
              'memberId': entry.value.memberId,
              'cursor': entry.value.cursor,
            },
        ];
        return <String, Object?>{
          'ok': true,
          'statusCode': 207,
          'entries': entries,
          'bytesSent': 96,
          'bytesReceived': 180,
        };
      case 'webDavGetEncrypted':
        final err = _checkErrorMode();
        if (err != null) return err;
        final relPath = args['relativePath']?.toString() ?? '';
        final file = _remoteFiles[relPath];
        if (file == null) {
          return const <String, Object?>{
            'ok': false,
            'statusCode': 404,
            'errorCode': 'http_404',
            'errorMessage': 'Not Found',
          };
        }
        return <String, Object?>{
          'ok': true,
          'statusCode': 200,
          'encryptedBytes': file.bytes,
          'bytesReceived': file.bytes.length,
        };
      case 'clearWebDavConfig':
      case 'webdavClearConfig':
        final Object? rawGen = args['commitGeneration'] ?? args['saveEpoch'];
        final int? commitGen = rawGen is num ? rawGen.toInt() : null;
        if (commitGen != null && commitGen > lastCommittedGeneration) {
          lastCommittedGeneration = commitGen;
        }
        return <String, Object?>{
          'ok': true,
          'committedGeneration': lastCommittedGeneration,
          'configRevision': configRevision,
        };
      default:
        throw MissingPluginException('stubbed in _InMemoryWebDavNativeHost');
    }
  }
}
