import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/pages/couple_activity_feed_page.dart';
import 'package:couple_photo_prototype/pages/couple_co_manage_center_page.dart';
import 'package:couple_photo_prototype/pages/couple_match_triage_page.dart';
import 'package:couple_photo_prototype/pages/couple_space_hub_page.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/time_capsules_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/services/voice_note_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/widgets/couple_presence_bouncy_pill.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'helpers/mock_sync_transport.dart';

class _ManualClock {
  _ManualClock();
  int nowMs = 1770000000000;
  int call() => nowMs;
  void advanceMs(int delta) => nowMs += delta;
}

AdaptivePhotoTheme _testTheme() => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: GalleryThemeId.warmPaper,
  ambientTintEnabled: false,
);

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#2A2220',
      secondaryHex: '#3A2E2B',
      highlightHex: '#DDA8B3',
      isLight: false,
    );

PhotoItem _makePhoto(
  String id, {
  String assetPath = 'assets/images/sample.jpg',
  String caption = '日落',
  String location = '青岛',
  String dateLabel = '2026.05.01',
  String? sha256,
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: '18:30',
    dateLabel: dateLabel,
    caption: caption,
    aspectHint: 'portrait',
    location: location,
    createdAtMs: 1770000000000,
    takenAtMs: 1770000000000,
    takenTimeSource: 'manual',
    sha256: sha256,
  );
}

Future<({CoupleSpaceStore alice, CoupleSpaceStore bob, MockSyncRelayHub hub})>
_createPairedStores(_ManualClock clock, {String spaceName = '我们的记忆空间'}) async {
  final hub = MockSyncRelayHub(nowMsProvider: clock.call);
  final alice = CoupleSpaceStore(
    initialMemberId: 'mem_alice',
    initialDeviceId: 'dev_alice_phone',
    initialDisplayName: '小晴',
    nowMsProvider: clock.call,
  );
  final bob = CoupleSpaceStore(
    initialMemberId: 'mem_bob',
    initialDeviceId: 'dev_bob_tablet',
    initialDisplayName: '阿朗',
    nowMsProvider: clock.call,
  );
  final invite = await alice.createWaxPairingInvite(spaceName: spaceName);
  await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿朗');
  final receipt = await bob.buildPartnerPairingReceiptAsync(
    challengeCode: invite.challengeCode,
  );
  await alice.completePairingWithReceiptAsync(receipt!);
  await alice.connectTransport(hub.attachDevice(deviceId: alice.myDeviceId));
  await bob.connectTransport(hub.attachDevice(deviceId: bob.myDeviceId));
  return (alice: alice, bob: bob, hub: hub);
}

({AlbumLibraryStore store, List<String> albumIds}) _seedLibraryStore({
  List<({String title, List<PhotoItem> photos})>? albumSpecs,
}) {
  final store = AlbumLibraryStore(
    extractPalette: _stubPalette,
    useDetailedStorage: false,
  );
  final specs =
      albumSpecs ??
      <({String title, List<PhotoItem> photos})>[
        (
          title: '海边周末',
          photos: <PhotoItem>[
            _makePhoto('ph_1', caption: '日落', sha256: 'a' * 64),
          ],
        ),
        (
          title: '我的草稿本',
          photos: <PhotoItem>[
            _makePhoto('ph_2', caption: '随手拍', sha256: 'b' * 64),
          ],
        ),
      ];
  final ids = <String>[];
  for (final spec in specs) {
    final created = store.createAlbum(
      title: spec.title,
      initialPhotos: spec.photos,
    );
    ids.add(created.albumId);
  }
  return (store: store, albumIds: ids);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('couple_photo_prototype/couple_sync');

  group('R1-P0-1 硬件排他锁 vs 单人态分裂死锁根治', () {
    test('冷启动单人态检测到原生孤儿排他锁自动清理自愈，新建邀请立即原子落盘', () async {
      final clock = _ManualClock();
      var nativeLocked = true;
      final clearCalls = <Map<Object?, Object?>>[];
      var saveSnapshotCalls = 0;
      String? savedJson;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            final args = call.arguments is Map
                ? Map<Object?, Object?>.from(call.arguments as Map)
                : <Object?, Object?>{};
            switch (call.method) {
              case 'loadCoupleSpaceSnapshot':
                return <String, Object?>{
                  'exists': savedJson != null,
                  'json': savedJson ?? '',
                };
              case 'saveCoupleSpaceSnapshot':
                saveSnapshotCalls += 1;
                savedJson = args['json'] as String?;
                return <String, Object?>{'ok': true};
              case 'getExclusiveBindingLock':
                return <String, Object?>{
                  'locked': nativeLocked,
                  'spaceIdHash': nativeLocked
                      ? SyncCryptoHelper.lanSpaceIdHash('spc_orphan_old')
                      : '',
                };
              case 'clearSpaceMasterKey':
                clearCalls.add(args);
                if (args['spaceId'] == '*' ||
                    args['forceClearOrphanLock'] == true) {
                  nativeLocked = false;
                }
                return <String, Object?>{'ok': true};
              case 'generateKeyPair':
                return <String, Object?>{
                  'publicKeyB64': 'pub_test_identity_key_001',
                };
              case 'getLocalLanAddress':
                return <String, Object?>{
                  'host': '192.168.43.1',
                  'port': 48720,
                  'serverRunning': false,
                  'candidateHosts': <String>['192.168.43.1', '192.168.1.88'],
                };
              case 'storeSpaceMasterKey':
                if (nativeLocked) {
                  throw PlatformException(
                    code: 'EXCLUSIVE_BINDING_LOCKED',
                    message: 'Orphan hardware lock active',
                  );
                }
                nativeLocked = true;
                return <String, Object?>{'ok': true};
              default:
                throw MissingPluginException('unmocked ${call.method}');
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final store = CoupleSpaceStore(
        enableDiskPersistence: true,
        allowPureMemoryCryptoFallback: true,
        nowMsProvider: clock.call,
      );
      addTearDown(store.dispose);

      await store.load();
      expect(store.isPaired, isFalse);
      expect(nativeLocked, isFalse);
      expect(store.hasOrphanNativeBindingLock, isFalse);
      expect(
        clearCalls.any(
          (args) =>
              args['spaceId'] == '*' && args['forceClearOrphanLock'] == true,
        ),
        isTrue,
      );

      final beforeSaves = saveSnapshotCalls;
      final invite = await store.createWaxPairingInvite(spaceName: '热恋小窝');
      expect(
        invite.candidateHosts,
        containsAll(<String>['192.168.43.1', '192.168.1.88']),
      );
      // createWaxPairingInvite 必须立即原子落盘，不等 350ms 防抖。
      expect(saveSnapshotCalls, greaterThan(beforeSaves));
    });

    testWidgets('顽固孤儿硬锁拦截时弹窗绝不死胡同，提供「清除异常残留锁」一键解锁', (tester) async {
      final clock = _ManualClock();
      var rejectClearOnce = true;
      var nativeLocked = true;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'loadCoupleSpaceSnapshot':
                return <String, Object?>{'exists': false, 'json': ''};
              case 'saveCoupleSpaceSnapshot':
                return <String, Object?>{'ok': true};
              case 'getExclusiveBindingLock':
                return <String, Object?>{
                  'locked': nativeLocked,
                  'spaceIdHash': nativeLocked
                      ? SyncCryptoHelper.lanSpaceIdHash('spc_stubborn_orphan')
                      : '',
                };
              case 'clearSpaceMasterKey':
                if (rejectClearOnce) {
                  throw PlatformException(
                    code: 'CLEAR_BUSY',
                    message: 'temporary busy',
                  );
                }
                nativeLocked = false;
                return <String, Object?>{'ok': true};
              case 'generateKeyPair':
                return <String, Object?>{'publicKeyB64': 'pub_tablet_002'};
              case 'getLocalLanAddress':
                return <String, Object?>{'host': '', 'port': 0};
              case 'storeSpaceMasterKey':
                if (nativeLocked) {
                  throw PlatformException(
                    code: 'EXCLUSIVE_BINDING_LOCKED',
                    message: 'Orphan lock still present',
                  );
                }
                nativeLocked = true;
                return <String, Object?>{'ok': true};
              default:
                throw MissingPluginException('unmocked ${call.method}');
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final store = CoupleSpaceStore(
        enableDiskPersistence: true,
        allowPureMemoryCryptoFallback: true,
        nowMsProvider: clock.call,
      );
      addTearDown(store.dispose);
      await store.load();
      expect(store.hasOrphanNativeBindingLock, isTrue);

      PairingExclusiveLockException? caught;
      try {
        await store.createWaxPairingInvite();
      } on PairingExclusiveLockException catch (e) {
        caught = e;
      }
      expect(caught, isNotNull);
      expect(store.isOrphanHardwareLockConflict(caught), isTrue);

      final theme = _testTheme();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () {
                  showExclusiveBindingBlockedDialog(
                    ctx,
                    theme: theme,
                    store: store,
                    exception: caught,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('exclusive_binding_blocked_dialog')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('exclusive_lock_reset_orphan_btn')),
        findsOneWidget,
      );
      expect(find.text('检测到异常残留的绑定锁'), findsOneWidget);

      // 放行清理后点击弹窗主按钮一键解锁。
      rejectClearOnce = false;
      await tester.tap(find.byKey(const Key('exclusive_lock_reset_orphan_btn')));
      await tester.pumpAndSettle();

      expect(nativeLocked, isFalse);
      expect(store.hasOrphanNativeBindingLock, isFalse);
      final invite = await store.createWaxPairingInvite();
      expect(invite.spaceId, isNotEmpty);
    });
  });

  group('R1-P0-2 retained albums remain private after re-pair', () {
    test('retained albums require explicit sharing after re-pair', () async {
      final clock = _ManualClock();
      final pair = await _createPairedStores(clock);
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      final seeded = _seedLibraryStore();
      final bobLibrary = seeded.store;
      addTearDown(bobLibrary.dispose);
      final sharedAlbumId = seeded.albumIds[0];
      final privateAlbumId = seeded.albumIds[1];
      final bobBridge = CoupleLibraryBridge(
        libraryStore: bobLibrary,
        coupleSpaceStore: pair.bob,
      );
      addTearDown(bobBridge.dispose);

      // Bob 显式将 privateAlbumId 设为私享；sharedAlbumId 保持默认共享。
      await bobBridge.setAlbumIsolation(
        albumId: privateAlbumId,
        layer: SpaceIsolationLayer.personal,
      );
      expect(bobBridge.layerForAlbum(sharedAlbumId), SpaceIsolationLayer.shared);
      expect(
        bobBridge.layerForAlbum(privateAlbumId),
        SpaceIsolationLayer.personal,
      );

      // Alice 主动解绑 -> Bob 收到远端解绑并冻结全库为本地纪念册(personal)。
      await pair.alice.gracefulUnbind(keepCompleteLocalCopy: true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(pair.bob.isPaired, isFalse);
      expect(
        bobBridge.layerForAlbum(sharedAlbumId),
        SpaceIsolationLayer.personal,
      );
      expect(
        bobBridge.layerForAlbum(privateAlbumId),
        SpaceIsolationLayer.personal,
      );

      // Re-pairing does not grant access to albums from the former space.
      final charlie = CoupleSpaceStore(
        initialMemberId: 'mem_charlie',
        initialDeviceId: 'dev_charlie_phone',
        initialDisplayName: '小安',
        nowMsProvider: clock.call,
      );
      addTearDown(charlie.dispose);
      final newInvite = await charlie.createWaxPairingInvite(spaceName: '新记忆空间');
      await pair.bob.acceptWaxPairingInvite(newInvite, myDisplayName: '阿朗');
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(pair.bob.isPaired, isTrue);
      expect(
        bobBridge.layerForAlbum(sharedAlbumId),
        SpaceIsolationLayer.personal,
      );
      expect(
        bobBridge.layerForAlbum(privateAlbumId),
        SpaceIsolationLayer.personal,
      );
      expect(
        pair.bob.mergeEngine.photos.values.any((p) => p.photoId == 'ph_1'),
        isFalse,
      );
      expect(
        pair.bob.mergeEngine.photos.values.any((p) => p.photoId == 'ph_2'),
        isFalse,
      );
      await bobBridge.setAlbumIsolation(
        albumId: sharedAlbumId,
        layer: SpaceIsolationLayer.shared,
      );
      expect(pair.bob.mergeEngine.photos.containsKey('ph_1'), isTrue);
      expect(pair.bob.mergeEngine.photos.containsKey('ph_2'), isFalse);
    });
  });

  group('R1-P0-3 热点多候选 IP 二维码 + 假连线防护', () {
    test('WaxPairingInvite 紧凑二维码支持多候选热点 IP 编解码并过滤公网地址', () {
      final invite = WaxPairingInvite(
        spaceId: 'spc_hotspot_1',
        spaceName: '热点测试空间',
        inviterMemberId: 'mem_1',
        inviterDisplayName: '小晴',
        inviterDeviceId: 'dev_1',
        inviterDeviceName: '我的手机',
        inviterFormFactor: DeviceFormFactor.phone,
        inviterPublicKeyB64: 'pub_key_abc',
        sharedSpaceKeyMaterial: 'key_material_xyz_0123456789abcdef',
        createdAtMs: 1770000000000,
        expiresAtMs: 1770000600000,
        challengeCode: 'ch_123',
        lanHost: '192.168.43.1',
        lanPort: 48720,
        candidateHosts: const <String>[
          '192.168.43.1',
          '192.168.1.25',
          '8.8.8.8',
        ],
      );
      final qr = invite.toCompactQrString();
      final parsed = WaxPairingInvite.tryParseQrOrJson(qr);
      expect(parsed, isNotNull);
      expect(parsed!.lanHost, '192.168.43.1');
      expect(parsed.lanPort, 48720);
      expect(
        parsed.allCandidateHosts,
        equals(<String>['192.168.43.1', '192.168.1.25']),
      );
    });

    testWidgets('同步中心仅本机监听成功但未连上对端时，绝不误报“直连已建立”', (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final clock = _ManualClock();
      final pair = (await tester.runAsync(() async {
        final p = await _createPairedStores(clock);
        await p.alice.disconnectTransport(disposeTransport: true);
        return p;
      }))!;
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);
      expect(pair.alice.hasLiveConnectedPeer, isFalse);

      final theme = _testTheme();
      await tester.pumpWidget(
        MaterialApp(
          home: CoupleSyncCenterPage(
            store: pair.alice,
            theme: theme,
            onConnectLan: (host, port) async => true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      // 通过主卡「扫码连线」输入同空间连线码触发连接，当本机仅监听成功但尚未连上对端时绝不误报已连上
      final scanLanBtn = find.byKey(const Key('scan_lan_qr_btn'));
      await tester.ensureVisible(scanLanBtn);
      await tester.pump();
      await tester.tap(scanLanBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final manualBtn = find.byKey(const Key('qr_scanner_manual_btn'));
      expect(manualBtn, findsOneWidget);
      await tester.tap(manualBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(
        find.byKey(const Key('qr_scanner_manual_input')),
        'lan://192.168.43.1:48720/${pair.alice.space.spaceId}',
      );
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(find.byKey(const Key('qr_scanner_manual_confirm_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.textContaining('已连上伴侣'), findsNothing);
      expect(find.textContaining('面对面加密直连已建立'), findsNothing);
      expect(find.byKey(const Key('sync_inline_error_banner')), findsOneWidget);
      expect(find.textContaining('暂时还没连上对方'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('R1-P0-4 平板宽屏解绑可达性、未验签解绑横幅与离线单边瞬间解绑', () {
    testWidgets('1280x800 平板横屏已配对态醒目展示概览快捷解绑与主区解绑卡，并挂载未验签远端解绑横幅', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final clock = _ManualClock();
      final pair = (await tester.runAsync(() => _createPairedStores(clock)))!;
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      // 下发未验签 410 信号验证主页横幅挂载。
      pair.hub.emitRemoteUnbindSignalTo(
        pair.bob.myDeviceId,
        RemoteUnbindSignal(
          spaceId: pair.bob.space.spaceId,
          initiatorMemberId: pair.alice.myMemberId,
          initiatorDisplayName: '小晴',
          unboundAtMs: clock.nowMs,
          verifiedCryptographically: false,
          viaOfflineTombstone: true,
          reason: '410 SPACE_UNBOUND',
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );

      final theme = _testTheme();
      await tester.pumpWidget(
        MaterialApp(
          home: CoupleSpaceHubPage(
            store: pair.bob,
            theme: theme,
            embedded: true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const Key('couple_safety_actions_accordion')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('open_graceful_unbind_btn')), findsOneWidget);
      expect(
        find.byKey(const Key('hub_unverified_remote_unbind_banner')),
        findsOneWidget,
      );

      // 确认未验签解绑横幅可一键收口。
      await tester.tap(
        find.byKey(const Key('hub_confirm_unverified_unbind_btn')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(pair.bob.isPaired, isFalse);
      expect(pair.bob.space.pairingState, CouplePairingState.unboundLocalCopy);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('R1-P1 & P2 子功能全链路回归', () {
    test('P1-6 Follower 加入同屏主动回发参与信号，Leader 端显示 2 人同屏', () async {
      final clock = _ManualClock();
      final pair = await _createPairedStores(clock);
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      await pair.alice.addPhoto(
        photoId: 'ph_coview',
        albumId: 'alb_shared',
        sha256: 'c' * 64,
        caption: '同屏照片',
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));

      await pair.alice.broadcastCoViewState(
        sessionId: 'cv_1',
        activeAlbumId: 'alb_shared',
        activePhotoId: 'ph_coview',
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(pair.alice.activeCoViewParticipantCount, 1);
      expect(pair.bob.coViewState, isNotNull);

      final sent = await pair.bob.joinCoViewAsFollower(pair.bob.coViewState!);
      expect(sent, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(pair.alice.coViewState?.leaderDeviceId, pair.alice.myDeviceId);
      expect(pair.alice.activeCoViewParticipantCount, 2);
    });

    test('P2-1 冷启动不把伴侣设备标为在线 & P2-2 修改个人昵称同步伴侣', () async {
      final clock = _ManualClock();
      final pair = await _createPairedStores(clock);
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      // P2-2: Alice 修改昵称，伴侣 Bob 端自动收到 spaceMetaUpdate 并同步更新昵称。
      pair.alice.updateMyDisplayName('橘子汽水');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(pair.bob.space.partner?.displayName, '橘子汽水');

      // P2-1: 导出快照中即使手工改写伴侣设备 isOnline: true，冷启动导入后离线态必为 false。
      final snap = pair.bob.exportPersistenceSnapshot();
      final rawSpace = Map<String, dynamic>.from(snap['space'] as Map);
      final rawMembers = (rawSpace['members'] as List)
          .map((m) => Map<String, dynamic>.from(m as Map))
          .toList();
      for (final m in rawMembers) {
        if (m['memberId'] == pair.alice.myMemberId) {
          final devs = (m['devices'] as List)
              .map(
                (d) => Map<String, dynamic>.from(d as Map)..['isOnline'] = true,
              )
              .toList();
          m['devices'] = devs;
        }
      }
      rawSpace['members'] = rawMembers;
      snap['space'] = rawSpace;

      final coldBob = CoupleSpaceStore(nowMsProvider: clock.call);
      addTearDown(coldBob.dispose);
      coldBob.importPersistenceSnapshot(snap);
      expect(coldBob.space.partner?.hasAnyOnlineDevice, isFalse);
      expect(coldBob.hasLiveConnectedPeer, isFalse);
    });

    testWidgets('P1-3 动态页取消隐藏同步清除 Bridge 本地缓存', (tester) async {
      final clock = _ManualClock();
      final setup = (await tester.runAsync(() async {
        final pair = await _createPairedStores(clock);
        final seeded = _seedLibraryStore();
        final lib = seeded.store;
        final sharedAlbumId = seeded.albumIds.first;
        final bridge = CoupleLibraryBridge(
          libraryStore: lib,
          coupleSpaceStore: pair.alice,
        );
        await bridge.triggerInitialBackfillIfNeeded(force: true);
        await bridge.hidePhotoForMeOnly(
          albumId: sharedAlbumId,
          photoId: 'ph_1',
          hidden: true,
        );
        return (pair: pair, lib: lib, bridge: bridge);
      }))!;
      addTearDown(setup.bridge.dispose);
      addTearDown(setup.lib.dispose);
      addTearDown(setup.pair.alice.dispose);
      addTearDown(setup.pair.bob.dispose);
      expect(setup.bridge.hiddenForMePhotoIds.contains('ph_1'), isTrue);

      final theme = _testTheme();
      await tester.pumpWidget(
        MaterialApp(
          home: CoupleActivityFeedPage(
            store: setup.pair.alice,
            theme: theme,
            bridge: setup.bridge,
            initialSection: CoupleSafetyNetSection.hiddenForMe,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      final unhideBtn = find.text('取消隐藏');
      expect(unhideBtn, findsOneWidget);
      await tester.tap(unhideBtn);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(setup.bridge.hiddenForMePhotoIds.contains('ph_1'), isFalse);
      expect(
        setup.pair.alice.mergeEngine.photos['ph_1']?.hiddenByMemberIds.contains(
          setup.pair.alice.myMemberId,
        ),
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('P1-4 默契挑图监听伴侣新会话自动切入', (tester) async {
      final clock = _ManualClock();
      final setup = (await tester.runAsync(() async {
        final pair = await _createPairedStores(clock);
        final seeded = _seedLibraryStore(
          albumSpecs: <({String title, List<PhotoItem> photos})>[
            (
              title: '相册A',
              photos: <PhotoItem>[
                _makePhoto('ph_a', caption: 'A', sha256: 'd' * 64),
              ],
            ),
            (
              title: '相册B',
              photos: <PhotoItem>[
                _makePhoto('ph_b', caption: 'B', sha256: 'e' * 64),
              ],
            ),
          ],
        );
        final lib = seeded.store;
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        final bridge = CoupleLibraryBridge(
          libraryStore: lib,
          coupleSpaceStore: pair.bob,
          interactionStore: interactions,
        );
        await bridge.triggerInitialBackfillIfNeeded(force: true);
        return (
          pair: pair,
          lib: lib,
          interactions: interactions,
          bridge: bridge,
          albumAId: seeded.albumIds[0],
          albumBId: seeded.albumIds[1],
        );
      }))!;
      addTearDown(setup.bridge.dispose);
      addTearDown(setup.interactions.dispose);
      addTearDown(setup.lib.dispose);
      addTearDown(setup.pair.alice.dispose);
      addTearDown(setup.pair.bob.dispose);

      final theme = _testTheme();
      await tester.pumpWidget(
        MaterialApp(
          home: CoupleMatchTriagePage(
            store: setup.pair.bob,
            theme: theme,
            bridge: setup.bridge,
            albumId: setup.albumAId,
            albumTitle: '相册A',
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('triage_start_session_btn')), findsOneWidget);

      // 伴侣 Alice 发起挑图会话（包含跨相册照片 ph_b）-> Bob 页面自动切入会话！
      await tester.runAsync(() async {
        await setup.pair.alice.createCoTriageSession(
          sessionId: 'tri_partner_1',
          albumId: setup.albumBId,
          photoIds: const <String>['ph_b'],
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
      });
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('triage_start_session_btn')), findsNothing);
      expect(setup.pair.bob.mergeEngine.coTriageSessions.isNotEmpty, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('P1-2 时间胶囊已配对态「寄给 TA」对自己的胶囊可见、对伴侣发来的胶囊隐藏', (
      tester,
    ) async {
      final clock = _ManualClock();
      final setup = (await tester.runAsync(() async {
        final pair = await _createPairedStores(clock);
        final lib = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        const storage = MethodChannel('test/r1_capsule_storage');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        String? saved;
        messenger.setMockMethodCallHandler(storage, (call) async {
          if (call.method == 'writeDetailed') {
            saved = call.arguments['content'] as String;
            return {'ok': true};
          }
          return {'ok': true, 'exists': saved != null, 'content': saved};
        });
        addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
        final rit = RitualsStore(storageChannel: storage);
        final myCapsule = await rit.addTimeCapsule(
          title: '我写的明信片',
          body: '来年一起看海',
          unlockAt: DateTime.fromMillisecondsSinceEpoch(
            clock.nowMs + const Duration(days: 30).inMilliseconds,
          ),
          isFromPartner: false,
        );
        final partnerCapsule = await rit.addTimeCapsule(
          title: '伴侣寄来的信',
          body: '密文封存中',
          unlockAt: DateTime.fromMillisecondsSinceEpoch(
            clock.nowMs + const Duration(days: 45).inMilliseconds,
          ),
          isFromPartner: true,
        );
        return (
          pair: pair,
          lib: lib,
          rit: rit,
          myCapsuleId: myCapsule.id,
          partnerCapsuleId: partnerCapsule.id,
        );
      }))!;
      addTearDown(setup.lib.dispose);
      addTearDown(setup.rit.dispose);
      addTearDown(setup.pair.alice.dispose);
      addTearDown(setup.pair.bob.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: TimeCapsulesPage(
            theme: _testTheme(),
            libraryStore: setup.lib,
            ritualsStore: setup.rit,
            coupleSpaceStore: setup.pair.alice,
            clock: () => DateTime.fromMillisecondsSinceEpoch(clock.nowMs),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(ValueKey<String>('capsule_send_partner_${setup.myCapsuleId}')),
        findsOneWidget,
      );
      expect(find.text('寄给 TA'), findsOneWidget);
      expect(
        find.byKey(
          ValueKey<String>('capsule_send_partner_${setup.partnerCapsuleId}'),
        ),
        findsNothing,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    });

    test('P1-5 缩略图上传返回 failure 时不记入已上传缓存，通道恢复后非强制补推自动重试且成功后去重', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('couple_photo_prototype/couple_sync');
      final sampleBytes = Uint8List.fromList(
        List<int>.generate(256, (i) => (i * 13 + 7) & 0xFF),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'buildSyncMediaBytes') {
              return <String, Object?>{'ok': true, 'bytes': sampleBytes};
            }
            throw MissingPluginException('unmocked ${call.method}');
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final clock = _ManualClock();
      final hub = MockSyncRelayHub(nowMsProvider: clock.call);
      final alice = CoupleSpaceStore(
        initialMemberId: 'mem_a_p15',
        initialDeviceId: 'dev_a_p15',
        initialDisplayName: '林晚',
        enableDiskPersistence: false,
        allowPureMemoryCryptoFallback: true,
        nowMsProvider: clock.call,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'mem_b_p15',
        initialDeviceId: 'dev_b_p15',
        initialDisplayName: '陈屿',
        enableDiskPersistence: false,
        allowPureMemoryCryptoFallback: true,
        nowMsProvider: clock.call,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);

      final invite = await alice.createWaxPairingInvite(spaceName: '缩略图重试');
      await bob.acceptWaxPairingInvite(invite, myDisplayName: '陈屿');
      final receipt = bob.buildPartnerPairingReceipt()!;
      await alice.completePairingWithReceiptAsync(receipt);

      final flakyTransport = _FlakyBlobMockTransport(
        hub: hub,
        deviceId: alice.myDeviceId,
        nowMsProvider: clock.call,
      )..failBlobUploads = true;
      await alice.connectTransport(flakyTransport);
      await bob.connectTransport(hub.attachDevice(deviceId: bob.myDeviceId));

      final seeded = _seedLibraryStore(
        albumSpecs: <({String title, List<PhotoItem> photos})>[
          (
            title: '重试相册',
            photos: <PhotoItem>[
              _makePhoto(
                'ph_retry_1',
                assetPath: '/storage/emulated/0/DCIM/retry_p1.jpg',
                caption: '重试图',
                sha256: 'f' * 64,
              ),
            ],
          ),
        ],
      );
      final lib = seeded.store;
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      final bridge = CoupleLibraryBridge(
        libraryStore: lib,
        coupleSpaceStore: alice,
        interactionStore: interactions,
      );
      addTearDown(bridge.dispose);
      addTearDown(interactions.dispose);
      addTearDown(lib.dispose);

      await bridge.triggerInitialBackfillIfNeeded(force: true);
      expect(flakyTransport.uploadAttempts, greaterThanOrEqualTo(1));
      expect(flakyTransport.uploadSuccesses, 0);

      // 恢复上传通道后以非强制模式（force: false）补推：
      // 因前次失败未记入 _uploadedThumbBlobKeys，本次必须自动重试并成功！
      flakyTransport.failBlobUploads = false;
      await bridge.triggerInitialBackfillIfNeeded(force: false);
      expect(flakyTransport.uploadSuccesses, 1);

      // 成功记入缓存后，再次非强制补推不再重复上传
      final attemptsAfterSuccess = flakyTransport.uploadAttempts;
      await bridge.triggerInitialBackfillIfNeeded(force: false);
      expect(flakyTransport.uploadAttempts, attemptsAfterSuccess);
    });
  });

  group('Round 2 深度复审专项回归（P0-APP-01~03 / P1-APP-02~05 / P2-APP-01~03）', () {
    test('R2-P0-APP-01 Store 订阅未验签远端解绑与 CLOCK_SKEW 诊断，建连失败后不丢诊断', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const ch = MethodChannel('couple_photo_prototype/couple_sync_r2_p01');
      final eventCtrl = StreamController<Map<String, Object?>>.broadcast();
      addTearDown(eventCtrl.close);
      var failWithClockSkew = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, (call) async {
            switch (call.method) {
              case 'getLocalLanAddress':
                return <String, Object?>{
                  'host': '192.168.43.2',
                  'port': 48720,
                  'serverRunning': true,
                };
              case 'startLanDiscoveryAndServer':
                if (failWithClockSkew) {
                  throw PlatformException(
                    code: 'CLOCK_SKEW',
                    message: 'CLOCK_SKEW: drift 3600s',
                  );
                }
                return <String, Object?>{
                  'ok': true,
                  'host': '192.168.43.2',
                  'port': 48720,
                };
              case 'listDiscoveredPeers':
                return <String, Object?>{
                  'running': true,
                  'localHost': '192.168.43.2',
                  'localPort': 48720,
                  'connectedPeers': const <Object?>[],
                  'peers': const <Object?>[],
                };
              case 'stopLanService':
                return <String, Object?>{'ok': true};
              default:
                throw MissingPluginException('unmocked ${call.method}');
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, null);
      });

      final clock = _ManualClock();
      final pair = await _createPairedStores(clock);
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      // 1) 挂接 LAN 通道，收到未验签 410 事件 -> 守红队防 DoS 契约保持 paired，但挂起未验签解绑信号！
      final lan = LanRealtimeTransport.live(
        channel: ch,
        eventStreamOverride: eventCtrl.stream,
        nowMsProvider: clock.call,
      );
      addTearDown(lan.dispose);
      final connected = await pair.bob.connectTransport(lan);
      expect(connected, isTrue);

      eventCtrl.add(<String, Object?>{
        'type': 'lan_auth_error',
        'authError': 'UNVERIFIED_SPACE_UNBOUND',
        'errorCode': 'UNVERIFIED_SPACE_UNBOUND',
        'unverifiedSpaceUnbound': true,
        'verified': false,
        'statusCode': 410,
        'spaceIdHash': SyncCryptoHelper.lanSpaceIdHash(pair.bob.space.spaceId),
        'host': '192.168.43.1',
        'port': 48720,
        'detectedAtMs': clock.nowMs,
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(pair.bob.isPaired, isTrue);
      expect(pair.bob.unverifiedRemoteUnbindSignal, isNotNull);
      expect(pair.bob.syncStatus, CoupleSyncStatus.attentionNeeded);

      // 2) 模拟建连因 CLOCK_SKEW 失败 -> 即使 _transport 已被断开置空，lastTransportDiagnosticMessage 仍保留清晰中文提示！
      failWithClockSkew = true;
      final lan2 = LanRealtimeTransport.live(
        channel: ch,
        eventStreamOverride: eventCtrl.stream,
        nowMsProvider: clock.call,
      );
      addTearDown(lan2.dispose);
      final ok2 = await pair.bob.connectTransport(lan2);
      expect(ok2, isFalse);
      expect(pair.bob.activeTransport, isNull);
      expect(
        pair.bob.lastTransportDiagnosticMessage,
        contains('系统时间'),
      );
    });

    test('R2-P0-APP-02 _connectTransportImpl 完整保留并持久化 lanCandidateHosts', () async {
      final clock = _ManualClock();
      final pair = await _createPairedStores(clock);
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      final spy = _CaptureConfigMockTransport(
        hub: pair.hub,
        deviceId: pair.bob.myDeviceId,
        nowMsProvider: clock.call,
      );
      final ok = await pair.bob.connectTransport(
        spy,
        configOverride: const SyncTransportConfig(
          spaceId: 'ignored_replaced_by_base',
          memberId: 'mem_bob',
          deviceId: 'dev_bob_tablet',
          lanHost: '192.168.43.1',
          lanPort: 48720,
          lanCandidateHosts: <String>['192.168.43.1', '192.168.1.25'],
        ),
      );
      expect(ok, isTrue);
      expect(
        spy.capturedConfig?.lanCandidateHosts,
        equals(const <String>['192.168.43.1', '192.168.1.25']),
      );
      expect(
        pair.bob.savedTransportMeta['lanCandidateHosts'],
        equals(const <String>['192.168.43.1', '192.168.1.25']),
      );
    });

    test(
      'R2-P0-APP-03 & #191 优先调用 forceResetOrphanExclusiveBindingLock + 复查失败返回 false + 写锁前复位 _loadFailed',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        const channel = MethodChannel('couple_photo_prototype/couple_sync');
        final calledMethods = <String>[];
        var nativeLocked = true;
        var rejectForceReset = true;
        var saveSnapshotCalls = 0;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calledMethods.add(call.method);
              switch (call.method) {
                case 'loadCoupleSpaceSnapshot':
                  throw PlatformException(
                    code: 'DISK_IO',
                    message: 'transient load error',
                  );
                case 'saveCoupleSpaceSnapshot':
                  saveSnapshotCalls++;
                  return <String, Object?>{'ok': true};
                case 'getExclusiveBindingLock':
                  return <String, Object?>{
                    'locked': nativeLocked,
                    'spaceIdHash': nativeLocked ? 'a' * 64 : '',
                  };
                case 'forceResetOrphanExclusiveBindingLock':
                  if (rejectForceReset) {
                    return <String, Object?>{'ok': true};
                  }
                  nativeLocked = false;
                  return <String, Object?>{'ok': true};
                case 'generateKeyPair':
                  return <String, Object?>{'publicKeyB64': 'pub_r2_p03'};
                case 'getLocalLanAddress':
                  return <String, Object?>{'host': '', 'port': 0};
                case 'storeSpaceMasterKey':
                  return <String, Object?>{'ok': true};
                default:
                  throw MissingPluginException('unmocked ${call.method}');
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final clock = _ManualClock();
        final store = CoupleSpaceStore(
          enableDiskPersistence: true,
          allowPureMemoryCryptoFallback: true,
          nowMsProvider: clock.call,
        );
        addTearDown(store.dispose);

        await store.load();
        // load() 遇 PlatformException 后 _loadFailed = true，且孤儿锁自愈复查仍锁住 -> hasOrphanNativeBindingLock = true
        expect(store.hasOrphanNativeBindingLock, isTrue);
        expect(
          calledMethods.contains('forceResetOrphanExclusiveBindingLock'),
          isTrue,
        );
        // 严禁在存在专用接口时误发 clearSpaceMasterKey('*') 毁掉解绑墓碑包装密钥！
        expect(calledMethods.contains('clearSpaceMasterKey'), isFalse);

        // 第一次手动清理仍被底层锁住 -> 返回 false 且保持孤儿锁标志
        final firstReset = await store.forceResetOrphanBindingLock();
        expect(firstReset, isFalse);
        expect(store.hasOrphanNativeBindingLock, isTrue);

        // 第二次原生真正释放锁 -> 返回 true
        rejectForceReset = false;
        final secondReset = await store.forceResetOrphanBindingLock();
        expect(secondReset, isTrue);
        expect(store.hasOrphanNativeBindingLock, isFalse);

        // 即便之前 load 失败，新建邀请也会复位 _loadFailed 并立即原子落盘！
        saveSnapshotCalls = 0;
        await store.createWaxPairingInvite(spaceName: '复位落盘空间');
        expect(saveSnapshotCalls, greaterThanOrEqualTo(1));
      },
    );

    test('R2-P1-APP-02 交换日记语音纳入白名单 & R2-P1-APP-05 解绑清空待传语音缓存', () async {
      final clock = _ManualClock();
      final pair = await _createPairedStores(clock);
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      final seeded = _seedLibraryStore(
        albumSpecs: <({String title, List<PhotoItem> photos})>[
          (
            title: '语音相册',
            photos: <PhotoItem>[
              _makePhoto('ph_v1', caption: '留声', sha256: 'c' * 64),
            ],
          ),
        ],
      );
      final lib = seeded.store;
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      final rit = RitualsStore();
      final bridge = CoupleLibraryBridge(
        libraryStore: lib,
        coupleSpaceStore: pair.alice,
        interactionStore: interactions,
        ritualsStore: rit,
      );
      addTearDown(bridge.dispose);
      addTearDown(rit.dispose);
      addTearDown(interactions.dispose);
      addTearDown(lib.dispose);
      await bridge.triggerInitialBackfillIfNeeded(force: true);

      await pair.alice.appendExchangeDiary(
        photoId: 'ph_v1',
        albumId: seeded.albumIds.first,
        text: '第一条留声',
        voiceBlobHash: 'vn_first_000001.m4a',
        voiceDurationMs: 2400,
      );
      expect(
        pair.alice.allReferencedExchangeVoiceFileNames,
        contains('vn_first_000001.m4a'),
      );
      // Bridge 自动给 interactionStore 挂上了外部引用保护提供者
      expect(interactions.externalReferencedVoiceFileNamesProvider, isNotNull);
      expect(
        interactions.externalReferencedVoiceFileNamesProvider!(),
        contains('vn_first_000001.m4a'),
      );

      // R2-P1-APP-03: 离线经 Bridge 钩子投递带绝对路径附图与语音的胶囊 ->
      // 绝对路径不外泄、sealStyle/linkedAnniversaryTitle 透传、离线语音入补传队列！
      await pair.alice.disconnectTransport(disposeTransport: true);
      final cap = TimeCapsuleEntry(
        id: 'cap_r2_01',
        title: '明年海边',
        body: '听听我的语音',
        createdAtMs: clock.nowMs,
        unlockAtMs: clock.nowMs + const Duration(days: 30).inMilliseconds,
        sealStyle: WaxSealStyle.crimsonSea,
        linkedAnniversaryTitle: '一周年纪念',
        attachedPhotoPaths: const <String>[
          '/data/user/0/com.app/files/secret_abs.jpg',
          'assets/images/sample.jpg',
        ],
        voiceNote: VoiceNoteAttachment(
          voiceFileName: 'vn_cap_offline_001.m4a',
          durationMs: 3200,
          recordedAtMs: clock.nowMs,
          waveformBars: const <double>[0.3, 0.7, 0.5],
        ),
      );
      final status = await deliverTimeCapsuleToCoupleSpace(
        capsule: cap,
        coupleSpaceStore: pair.alice,
        libraryStore: lib,
      );
      expect(status, CoupleCapsuleDeliveryStatus.queuedOffline);
      final deliveredMeta = pair.alice.mergeEngine.capsules['cap_r2_01'];
      expect(deliveredMeta, isNotNull);
      final capsuleOp = pair.alice.pendingOutboundOps.firstWhere(
        (op) => op.type == SyncOpType.capsuleDeliver && op.entityId == 'cap_r2_01',
      );
      expect(capsuleOp.payload['sealStyle'], WaxSealStyle.crimsonSea.storageKey);
      expect(capsuleOp.payload['linkedAnniversaryTitle'], '一周年纪念');
      // 校验密文中绝不包含本机绝对路径且保留印章/纪念日
      final sealedRaw = deliveredMeta!.sealedCiphertextB64;
      expect(sealedRaw.startsWith('v2_enc:'), isTrue);
      final cipherBytes = base64Url.decode(
        base64Url.normalize(sealedRaw.substring('v2_enc:'.length)),
      );
      final plainBytes = await pair.alice.decryptMediaBlob(
        blobHash: 'capsule:cap_r2_01',
        encryptedBytes: cipherBytes,
      );
      final decodedMap =
          jsonDecode(utf8.decode(plainBytes!)) as Map<String, dynamic>;
      expect(decodedMap['sealStyle'], WaxSealStyle.crimsonSea.storageKey);
      expect(decodedMap['linkedAnniversaryTitle'], '一周年纪念');
      expect(
        decodedMap['attachedPhotoPaths'],
        equals(const <String>['assets/images/sample.jpg']),
      );
      // 校验离线语音已写入 Bridge 快照的 pendingVoiceUploadFileNames
      final snapBeforeUnbind = pair.alice.exportPersistenceSnapshot();
      final bridgeStateBefore =
          snapBeforeUnbind['bridgeState'] as Map<String, dynamic>;
      expect(
        bridgeStateBefore['pendingVoiceUploadFileNames'],
        contains('vn_cap_offline_001.m4a'),
      );

      // R2-P1-APP-05: 主动解绑后立即清空待上传语音队列，防止跨空间串流！
      await pair.alice.gracefulUnbind();
      final snapAfterUnbind = pair.alice.exportPersistenceSnapshot();
      final bridgeStateAfter =
          snapAfterUnbind['bridgeState'] as Map<String, dynamic>;
      expect(
        (bridgeStateAfter['pendingVoiceUploadFileNames'] as List?) ?? const [],
        isEmpty,
      );
    });

    test('R2-P1-APP-04 Follower 退出同屏调用 leaveCoViewAsFollower 不解散 Leader 会话', () async {
      final clock = _ManualClock();
      final pair = await _createPairedStores(clock);
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      // Alice 作为 Leader 发起同屏，Bob 作为 Follower 加入 -> 2 人同屏
      await pair.alice.broadcastCoViewState(
        sessionId: 'cv_r2_leave',
        activeAlbumId: 'alb_1',
        activePhotoId: 'ph_1',
        isFollowing: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await pair.bob.joinCoViewAsFollower(pair.bob.coViewState!);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(pair.alice.coViewState?.participantDeviceIds.length, 2);

      // Bob 退出跟随 -> Alice 仍为活跃 Leader（isFollowing == true），仅人数降回 1 人
      await pair.bob.leaveCoViewAsFollower();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(pair.alice.coViewState?.isFollowing, isTrue);
      expect(pair.alice.coViewState?.leaderDeviceId, pair.alice.myDeviceId);
      expect(pair.alice.coViewState?.participantDeviceIds, <String>{
        pair.alice.myDeviceId,
      });
    });

    test('R2-P2-APP-02 昵称修改使用独立字段时钟，不被更快的空间名时钟吞掉，且可经 checkpoint 恢复', () async {
      final clock = _ManualClock();
      final pair = await _createPairedStores(clock);
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      // Bob 以更快时钟先发一条 spaceMetaUpdate(field: 'spaceName')
      clock.advanceMs(60000);
      final fasterSpaceMetaOp = SyncOp(
        opId: 'op_space_name_fast',
        spaceId: pair.bob.space.spaceId,
        authorMemberId: pair.bob.myMemberId,
        deviceId: pair.bob.myDeviceId,
        hlc: HlcTimestamp(
          physicalMs: clock.nowMs + 50000,
          logicalCounter: 1,
          deviceId: pair.bob.myDeviceId,
        ),
        type: SyncOpType.spaceMetaUpdate,
        entityId: pair.bob.space.spaceId,
        layer: SpaceIsolationLayer.shared,
        payload: const <String, Object?>{
          'field': 'spaceName',
          'spaceName': '海边记忆',
        },
      );
      pair.bob.mergeEngine.applyOp(fasterSpaceMetaOp);
      pair.alice.mergeEngine.applyOp(fasterSpaceMetaOp);

      // Alice 用当前较慢物理时钟修改昵称 -> 必须正常合入 Bob，不被 spaceName 时钟判 staleIgnored！
      pair.alice.updateMyDisplayName('清风小晴');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(pair.bob.space.partner?.displayName, '清风小晴');
      expect(
        pair.bob.mergeEngine.memberDisplayNames[pair.alice.myMemberId],
        '清风小晴',
      );

      // 导出/恢复持久化快照后仍能还原伴侣昵称
      final snap = pair.bob.exportPersistenceSnapshot();
      final restored = CoupleSpaceStore(
        initialMemberId: pair.bob.myMemberId,
        initialDeviceId: pair.bob.myDeviceId,
        nowMsProvider: clock.call,
      );
      addTearDown(restored.dispose);
      restored.importPersistenceSnapshot(snap);
      expect(restored.space.partner?.displayName, '清风小晴');
    });

    testWidgets('R2-P2-APP-01 320px 极窄屏 @1.5x 大字渲染主页横幅与按钮零溢出', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final clock = _ManualClock();
      final pair = (await tester.runAsync(() => _createPairedStores(clock)))!;
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      pair.hub.emitRemoteUnbindSignalTo(
        pair.bob.myDeviceId,
        RemoteUnbindSignal(
          spaceId: pair.bob.space.spaceId,
          initiatorMemberId: pair.alice.myMemberId,
          initiatorDisplayName: '小晴',
          unboundAtMs: clock.nowMs,
          viaOfflineTombstone: true,
          verifiedCryptographically: false,
          reason: '410 SPACE_UNBOUND',
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );

      final overflowErrors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.exceptionAsString().contains('overflowed')) {
          overflowErrors.add(details);
        } else {
          prevOnError?.call(details);
        }
      };
      addTearDown(() => FlutterError.onError = prevOnError);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(1.5),
            ),
            child: CoupleSpaceHubPage(
              store: pair.bob,
              theme: _testTheme(),
              nowMsProvider: clock.call,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(overflowErrors, isEmpty);
      expect(
        find.byKey(const Key('hub_confirm_unverified_unbind_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('couple_safety_actions_accordion')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('open_graceful_unbind_btn')), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('R2-P2-APP-03 挑图主动结轮本轮后，仍可自动切入伴侣新开的下一轮会话', (tester) async {
      final clock = _ManualClock();
      final setup = (await tester.runAsync(() async {
        final pair = await _createPairedStores(clock);
        final seeded = _seedLibraryStore(
          albumSpecs: <({String title, List<PhotoItem> photos})>[
            (
              title: '挑图册',
              photos: <PhotoItem>[
                _makePhoto('ph_t1', caption: 'T1', sha256: '1' * 64),
                _makePhoto('ph_t2', caption: 'T2', sha256: '2' * 64),
              ],
            ),
          ],
        );
        final lib = seeded.store;
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        final bridge = CoupleLibraryBridge(
          libraryStore: lib,
          coupleSpaceStore: pair.bob,
          interactionStore: interactions,
        );
        await bridge.triggerInitialBackfillIfNeeded(force: true);
        await pair.alice.createCoTriageSession(
          sessionId: 'tri_round_1',
          albumId: seeded.albumIds.first,
          photoIds: const <String>['ph_t1'],
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return (
          pair: pair,
          lib: lib,
          interactions: interactions,
          bridge: bridge,
          albumId: seeded.albumIds.first,
        );
      }))!;
      addTearDown(setup.bridge.dispose);
      addTearDown(setup.interactions.dispose);
      addTearDown(setup.lib.dispose);
      addTearDown(setup.pair.alice.dispose);
      addTearDown(setup.pair.bob.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: CoupleMatchTriagePage(
            store: setup.pair.bob,
            theme: _testTheme(),
            bridge: setup.bridge,
            albumId: setup.albumId,
            albumTitle: '挑图册',
            initialSessionId: 'tri_round_1',
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // Bob 主动结轮 tri_round_1
      await tester.runAsync(() async {
        await setup.pair.bob.closeCoTriageSession('tri_round_1');
        clock.advanceMs(5000);
        // 伴侣 Alice 新开第二轮 tri_round_2 -> Bob 必须自动切入第二轮！
        await setup.pair.alice.createCoTriageSession(
          sessionId: 'tri_round_2',
          albumId: setup.albumId,
          photoIds: const <String>['ph_t2'],
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
      });
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        setup.pair.bob.mergeEngine.coTriageSessions['tri_round_2']?.isClosed,
        isFalse,
      );
      expect(find.byKey(const Key('triage_start_session_btn')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('Round 3 终极复审定点收口回归（5 P1 + 3 P2）', () {
    testWidgets(
      'R3-P1-APP-01 伴侣退出同屏后参与者清空、首页邀请条与药丸立刻消失且未加入不误塞本机',
      (tester) async {
        final clock = _ManualClock();
        final setup = (await tester.runAsync(() async {
          final pair = await _createPairedStores(clock);
          final seeded = _seedLibraryStore(
            albumSpecs: <({String title, List<PhotoItem> photos})>[
              (
                title: '青岛日落册',
                photos: <PhotoItem>[
                  _makePhoto('ph_cv_1', caption: '落日', sha256: 'a' * 64),
                ],
              ),
            ],
          );
          final lib = seeded.store;
          final interactions = MemoryInteractionStore(useDetailedStorage: false);
          final bridge = CoupleLibraryBridge(
            libraryStore: lib,
            coupleSpaceStore: pair.bob,
            interactionStore: interactions,
          );
          await pair.alice.broadcastCoViewState(
            sessionId: 'cv_r3_01',
            activeAlbumId: seeded.albumIds.first,
            activePhotoId: 'ph_cv_1',
            isFollowing: true,
          );
          await Future<void>.delayed(const Duration(milliseconds: 40));
          return (
            pair: pair,
            lib: lib,
            interactions: interactions,
            bridge: bridge,
            albumId: seeded.albumIds.first,
          );
        }))!;
        addTearDown(setup.bridge.dispose);
        addTearDown(setup.interactions.dispose);
        addTearDown(setup.lib.dispose);
        addTearDown(setup.pair.alice.dispose);
        addTearDown(setup.pair.bob.dispose);

        // 未点击加入前，Bob 不应被误塞进 participantDeviceIds！
        expect(setup.pair.bob.coViewState?.isFollowing, isTrue);
        expect(
          setup.pair.bob.coViewState?.participantDeviceIds,
          isNot(contains(setup.pair.bob.myDeviceId)),
        );
        expect(
          setup.pair.bob.coViewState?.participantDeviceIds,
          contains(setup.pair.alice.myDeviceId),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  CouplePresenceBouncyPill(
                    theme: _testTheme(),
                    coupleSpaceStore: setup.pair.bob,
                    albumTitleResolver: (id) =>
                        setup.lib.albumById(id)?.title,
                  ),
                  Expanded(
                    child: HomeShellPage(
                      libraryStore: setup.lib,
                      interactionStore: setup.interactions,
                      coupleSpaceStore: setup.pair.bob,
                      coupleLibraryBridge: setup.bridge,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining('邀请你同屏翻看'), findsWidgets);

        // 伴侣 Alice 结束同屏会话 -> 广播 isFollowing = false
        await tester.runAsync(() async {
          await setup.pair.alice.broadcastCoViewState(
            sessionId: 'cv_r3_01',
            activeAlbumId: setup.albumId,
            activePhotoId: 'ph_cv_1',
            isFollowing: false,
          );
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
        await tester.pump(const Duration(milliseconds: 300));

        // Bob 端 isFollowing == false 且 participants 清空，药丸与首页邀请条彻底消失！
        expect(setup.pair.bob.coViewState?.isFollowing, isFalse);
        expect(setup.pair.bob.coViewState?.participantDeviceIds, isEmpty);
        expect(find.textContaining('邀请你同屏翻看'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    test(
      'R3-P1-APP-02 老快照缺失 lastPairedSpaceId 冷启同空间不误清待传语音与日记去重缓存',
      () async {
        final clock = _ManualClock();
        final pair = await _createPairedStores(clock);
        addTearDown(pair.alice.dispose);
        addTearDown(pair.bob.dispose);

        final seeded = _seedLibraryStore(
          albumSpecs: <({String title, List<PhotoItem> photos})>[
            (
              title: '共管册',
              photos: <PhotoItem>[
                _makePhoto('ph_r3_v1', caption: 'V1', sha256: 'b' * 64),
              ],
            ),
          ],
        );
        final lib = seeded.store;
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        final bridge = CoupleLibraryBridge(
          libraryStore: lib,
          coupleSpaceStore: pair.alice,
          interactionStore: interactions,
        );
        addTearDown(bridge.dispose);
        addTearDown(interactions.dispose);
        addTearDown(lib.dispose);

        // 构造老版本快照：没有 lastPairedSpaceId、backfilledSpaceIds 为空，但存在待传语音与去重集
        final snap = pair.alice.exportPersistenceSnapshot();
        final legacyBridge = Map<String, dynamic>.from(
          (snap['bridgeState'] as Map?) ?? const <String, dynamic>{},
        );
        legacyBridge.remove('lastPairedSpaceId');
        legacyBridge.remove('backfilledSpaceIds');
        legacyBridge['pendingVoiceUploadFileNames'] = <String>[
          'vn_r3_keep_0001.m4a',
        ];
        legacyBridge['voiceCipherShaByFileName'] = <String, String>{
          'vn_r3_keep_0001.m4a': 'c' * 64,
        };
        legacyBridge['appliedRemoteDiaryIds'] = <String>['diary_r3_keep_1'];
        snap['bridgeState'] = legacyBridge;

        // 冷启恢复到新 Store + Bridge 并触发状态变更回调
        final restoredStore = CoupleSpaceStore(
          initialMemberId: pair.alice.myMemberId,
          initialDeviceId: pair.alice.myDeviceId,
          nowMsProvider: clock.call,
        );
        final restoredBridge = CoupleLibraryBridge(
          libraryStore: lib,
          coupleSpaceStore: restoredStore,
          interactionStore: interactions,
        );
        addTearDown(restoredBridge.dispose);
        addTearDown(restoredStore.dispose);

        restoredStore.importPersistenceSnapshot(snap);
        // 主动触发一次同空间 notifyListeners，模拟冷启后续状态刷新进入 _onCoupleSpaceChanged
        restoredStore.setBandwidthPolicy(SyncBandwidthPolicy.wifiFullMirror);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final afterSnap = restoredStore.exportPersistenceSnapshot();
        final afterBridge = afterSnap['bridgeState'] as Map<String, dynamic>;
        expect(afterBridge['lastPairedSpaceId'], restoredStore.space.spaceId);
        expect(
          afterBridge['pendingVoiceUploadFileNames'],
          contains('vn_r3_keep_0001.m4a'),
        );
        expect(
          (afterBridge['voiceCipherShaByFileName'] as Map?)?['vn_r3_keep_0001.m4a'],
          'c' * 64,
        );
        expect(
          afterBridge['appliedRemoteDiaryIds'],
          contains('diary_r3_keep_1'),
        );

        // 解绑后应彻底清空旧空间语音与日记缓存
        await restoredStore.gracefulUnbind();
        final unboundSnap = restoredStore.exportPersistenceSnapshot();
        final unboundBridge =
            unboundSnap['bridgeState'] as Map<String, dynamic>;
        expect(
          (unboundBridge['pendingVoiceUploadFileNames'] as List?) ?? const [],
          isEmpty,
        );
        expect(
          (unboundBridge['appliedRemoteDiaryIds'] as List?) ?? const [],
          isEmpty,
        );
      },
    );

    test(
      'R3-P1-APP-03 removePhotoInteractions 删除照片时受外部交换日记/时光胶囊语音白名单保护',
      () async {
        final delegate = _RecordingVoiceNoteDelegate();
        VoiceNoteService.instance.testDelegate = delegate;
        addTearDown(() => VoiceNoteService.instance.testDelegate = null);

        const channel = MethodChannel('couple_photo_prototype/storage');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'write') return true;
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        addTearDown(interactions.dispose);
        interactions.setVoiceNote(
          'ph_keep_diary_voice',
          const VoiceNoteAttachment(
            voiceFileName: 'vn_diary_ref_0001.m4a',
            durationMs: 2400,
            recordedAtMs: 1770000000000,
            waveformBars: <double>[0.2, 0.6, 0.4],
          ),
        );
        interactions.setVoiceNote(
          'ph_only_local_voice',
          const VoiceNoteAttachment(
            voiceFileName: 'vn_local_only_0002.m4a',
            durationMs: 1800,
            recordedAtMs: 1770000000000,
            waveformBars: <double>[0.3, 0.5, 0.4],
          ),
        );
        interactions.externalReferencedVoiceFileNamesProvider = () => <String>{
          'vn_diary_ref_0001.m4a',
        };

        interactions.removePhotoInteractions(
          const <String>['ph_keep_diary_voice', 'ph_only_local_voice'],
          deleteUnreferencedVoiceFiles: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(delegate.deletedFiles, contains('vn_local_only_0002.m4a'));
        expect(delegate.deletedFiles, isNot(contains('vn_diary_ref_0001.m4a')));
      },
    );

    testWidgets(
      'R3-P1-APP-04 CoupleSpaceStore 冷启加载失败时启动维护跳过破坏性孤儿语音 GC',
      (tester) async {
        final delegate = _RecordingVoiceNoteDelegate();
        VoiceNoteService.instance.testDelegate = delegate;
        addTearDown(() => VoiceNoteService.instance.testDelegate = null);

        final storageCalls = <String>[];
        const storageChannel = MethodChannel('couple_photo_prototype/storage');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(storageChannel, (call) async {
          storageCalls.add(call.method);
          switch (call.method) {
            case 'read':
              return null;
            case 'readDetailed':
              return <String, Object?>{'ok': true, 'exists': false};
            case 'write':
              return true;
            case 'writeDetailed':
              return <String, Object?>{'ok': true};
            default:
              return true;
          }
        });
        const vaultChannel = MethodChannel('couple_photo_prototype/vault');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(vaultChannel, (call) async {
          if (call.method == 'readTransferJournals') return const <Object?>[];
          return null;
        });
        const mediaChannel = MethodChannel('couple_photo_prototype/media');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(mediaChannel, (_) async => null);
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(storageChannel, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(vaultChannel, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(mediaChannel, null);
        });

        const failChannel = MethodChannel('test/r3_load_fail_sync');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(failChannel, (call) async {
          if (call.method == 'loadCoupleSpaceSnapshot') {
            throw PlatformException(
              code: 'SNAPSHOT_READ_ERROR',
              message: 'simulated disk io failure',
            );
          }
          if (call.method == 'getExclusiveBindingLock') {
            return <String, Object?>{'locked': false};
          }
          return <String, Object?>{'ok': true};
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(failChannel, null);
        });

        final seeded = _seedLibraryStore(
          albumSpecs: <({String title, List<PhotoItem> photos})>[
            (
              title: '本地相册',
              photos: <PhotoItem>[
                _makePhoto('ph_m1', caption: 'M1', sha256: 'd' * 64),
              ],
            ),
          ],
        );
        final rituals = RitualsStore();
        final vault = VaultStore();
        final failingCoupleStore = CoupleSpaceStore(
          enableDiskPersistence: true,
          syncChannel: failChannel,
        );
        addTearDown(failingCoupleStore.dispose);
        addTearDown(vault.dispose);
        addTearDown(rituals.dispose);
        addTearDown(seeded.store.dispose);

        await tester.pumpWidget(
          CouplePhotoApp(
            skipIntro: true,
            maintenanceDelay: const Duration(milliseconds: 30),
            albumOverride: seeded.store.albums.first,
            libraryStoreOverride: seeded.store,
            ritualsStoreOverride: rituals,
            vaultStoreOverride: vault,
            coupleSpaceStoreOverride: failingCoupleStore,
            launchIntentStreamOverride:
                const Stream<Map<String, dynamic>>.empty(),
          ),
        );
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        expect(failingCoupleStore.isLoaded, isTrue);
        expect(failingCoupleStore.loadFailed, isTrue);
        // 证明启动维护队列确已执行（调用了 getDeviceMemoryTier），但双人空间加载失败时精准跳过破坏性孤儿语音清理！
        expect(storageCalls, contains('getDeviceMemoryTier'));
        expect(delegate.pruneCallCount, 0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));

        // 对照组：若双人空间正常加载完毕（即便 load 晚于 maintenanceDelay），启动维护必须先 await _coupleSpaceLoadFuture，
        // 且 pruneOrphanVoiceFiles 收到的白名单完整包含加载恢复出的交换日记语音！
        final okCompleter = Completer<Map<String, Object?>>();
        const slowOkChannel = MethodChannel('test/r3_load_slow_ok_sync');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(slowOkChannel, (call) async {
          if (call.method == 'loadCoupleSpaceSnapshot') {
            return okCompleter.future;
          }
          if (call.method == 'getExclusiveBindingLock') {
            return <String, Object?>{'locked': false};
          }
          if (call.method == 'loadSpaceMasterKey') {
            return <String, Object?>{'hasKey': true, 'found': true};
          }
          return <String, Object?>{'ok': true};
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(slowOkChannel, null);
        });

        final clock = _ManualClock();
        final pair = (await tester.runAsync(() => _createPairedStores(clock)))!;
        addTearDown(pair.alice.dispose);
        addTearDown(pair.bob.dispose);
        await tester.runAsync(() async {
          await pair.alice.appendExchangeDiary(
            photoId: 'ph_m1',
            text: '胶囊外语音保护',
            voiceBlobHash: 'vn_r3_boot_0001.m4a',
            voiceDurationMs: 2500,
          );
        });
        final persistedJson = jsonEncode(pair.alice.exportPersistenceSnapshot());

        final slowCoupleStore = CoupleSpaceStore(
          enableDiskPersistence: true,
          syncChannel: slowOkChannel,
        );
        addTearDown(slowCoupleStore.dispose);

        await tester.pumpWidget(
          CouplePhotoApp(
            skipIntro: true,
            maintenanceDelay: const Duration(milliseconds: 20),
            albumOverride: seeded.store.albums.first,
            libraryStoreOverride: seeded.store,
            ritualsStoreOverride: rituals,
            vaultStoreOverride: vault,
            coupleSpaceStoreOverride: slowCoupleStore,
            launchIntentStreamOverride:
                const Stream<Map<String, dynamic>>.empty(),
          ),
        );
        // 先推进超过 maintenanceDelay(20ms)，但 slowCoupleStore.load() 仍挂起中 -> 绝不能提前 prune！
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 30));
        }
        expect(slowCoupleStore.isLoaded, isFalse);
        expect(delegate.pruneCallCount, 0);

        // 放行 loadCoupleSpaceSnapshot -> 维护继续执行，且白名单包含交换日记语音！
        okCompleter.complete(<String, Object?>{
          'exists': true,
          'json': persistedJson,
        });
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(slowCoupleStore.isLoaded, isTrue);
        expect(slowCoupleStore.loadFailed, isFalse);
        expect(delegate.pruneCallCount, 1);
        expect(
          delegate.prunedReferencedSets.single,
          contains('vn_r3_boot_0001.m4a'),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));

        // A healthy couple snapshot cannot substitute for unreadable capsules.
        const broken = MethodChannel('test/r1_broken_rituals');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(broken, (call) async {
          if (call.method == 'readDetailed') return {'ok': false};
          throw StateError('Damaged capsule state must not be overwritten');
        });
        addTearDown(() => messenger.setMockMethodCallHandler(broken, null));
        final damaged = RitualsStore(storageChannel: broken);
        addTearDown(damaged.dispose);
        storageCalls.clear();
        await tester.pumpWidget(
          CouplePhotoApp(
            skipIntro: true,
            maintenanceDelay: const Duration(milliseconds: 20),
            albumOverride: seeded.store.albums.first,
            libraryStoreOverride: seeded.store,
            ritualsStoreOverride: damaged,
            vaultStoreOverride: vault,
            coupleSpaceStoreOverride: slowCoupleStore,
            launchIntentStreamOverride: const Stream<Map<String, dynamic>>.empty(),
          ),
        );
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(damaged.isLoadCorrupted, isTrue);
        expect(storageCalls, contains('getDeviceMemoryTier'));
        expect(delegate.pruneCallCount, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    test(
      'R3-P1-APP-05 传输层切 error 状态不覆写 CLOCK_SKEW 诊断与未验签解绑提示',
      () async {
        final clock = _ManualClock();
        final pair = await _createPairedStores(clock);
        addTearDown(pair.alice.dispose);
        addTearDown(pair.bob.dispose);

        const lanChannel = MethodChannel('test/r3_lan_error_preserve');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(lanChannel, (call) async {
          switch (call.method) {
            case 'getLocalLanAddress':
              return <String, Object?>{
                'host': '192.168.43.2',
                'port': 48720,
                'serverRunning': true,
              };
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'port': 48720,
                'host': '192.168.43.2',
              };
            case 'listDiscoveredPeers':
              return <String, Object?>{
                'running': true,
                'localHost': '192.168.43.2',
                'localPort': 48720,
                'connectedPeers': const <Object?>[],
                'peers': const <Object?>[],
              };
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            default:
              return <String, Object?>{'ok': true};
          }
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(lanChannel, null);
        });

        final eventController = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(eventController.close);

        final lan = LanRealtimeTransport.live(
          channel: lanChannel,
          eventStreamOverride: eventController.stream,
          nowMsProvider: clock.call,
        );
        addTearDown(lan.dispose);

        final connected = await pair.alice.connectTransport(lan);
        expect(connected, isTrue);
        final spaceHash = SyncCryptoHelper.lanSpaceIdHash(
          pair.alice.space.spaceId,
        );
        // 真实生产时序：lan_auth_error(CLOCK_SKEW) 先发诊断事件，随即紧跟将 transport 切入 error 状态；
        // CoupleSpaceStore._handleTransportConnectionState 绝不可用通用连接异常覆写时钟偏移诊断！
        eventController.add(<String, Object?>{
          'type': 'lan_auth_error',
          'authError': 'CLOCK_SKEW',
          'errorCode': 'CLOCK_SKEW',
          'host': '192.168.43.1',
          'port': 48720,
          'serverTsMs': clock.nowMs + 240000,
          'spaceIdHash': spaceHash,
        });
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(lan.connectionState, SyncTransportConnectionState.error);
        expect(pair.alice.attentionReason, contains('系统时间'));
        expect(
          pair.alice.attentionReason,
          isNot(contains('同步传输通道发生连接异常')),
        );
      },
    );

    test(
      'R3-P2-APP-01 多候选热点 candidateHosts 透传 autoConnectLanAfterPairing 并持久化至 lanCandidateHosts',
      () async {
        final clock = _ManualClock();
        final pair = await _createPairedStores(clock);
        addTearDown(pair.alice.dispose);
        addTearDown(pair.bob.dispose);

        final connectedHosts = <String>[];
        const lanChannel = MethodChannel('test/r3_lan_candidate_hosts');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(lanChannel, (call) async {
          switch (call.method) {
            case 'getLocalLanAddress':
              return <String, Object?>{
                'host': '192.168.43.10',
                'port': 48720,
                'serverRunning': true,
              };
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'port': 48720,
                'host': '192.168.43.10',
              };
            case 'connectLanPeer':
              final args = call.arguments as Map<Object?, Object?>?;
              final host = (args?['host'] as String?) ?? '';
              connectedHosts.add(host);
              // 模拟主 IP 不可达、第二候选热点 IP 建连成功
              if (host == '192.168.43.1') {
                return <String, Object?>{
                  'ok': true,
                  'connected': true,
                  'peerId': pair.alice.myDeviceId,
                  'host': '192.168.43.1',
                  'port': 48720,
                };
              }
              return <String, Object?>{'ok': false, 'connected': false};
            case 'listDiscoveredPeers':
              return <String, Object?>{
                'running': true,
                'localHost': '192.168.43.10',
                'localPort': 48720,
                'connectedPeers': connectedHosts.contains('192.168.43.1')
                    ? <Object?>[pair.alice.myDeviceId]
                    : const <Object?>[],
                'peers': const <Object?>[],
              };
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            default:
              return <String, Object?>{'ok': true};
          }
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(lanChannel, null);
        });

        final lan = LanRealtimeTransport(
          channel: lanChannel,
          nowMsProvider: clock.call,
        );
        addTearDown(lan.dispose);

        final ok = await pair.bob.autoConnectLanAfterPairing(
          peerHost: '10.0.0.9',
          peerPort: 48720,
          candidateHosts: const <String>['10.0.0.9', '192.168.43.1'],
          existingTransport: lan,
        );
        expect(ok, isTrue);
        expect(connectedHosts, containsAllInOrder(<String>['10.0.0.9', '192.168.43.1']));
        expect(
          pair.bob.savedTransportMeta['lanCandidateHosts'],
          containsAll(<String>['10.0.0.9', '192.168.43.1']),
        );
      },
    );

    test(
      'R3-P2-APP-02 混合大小写语音文件名经 LAN 小写化请求仍命中白名单并按磁盘真实文件名读盘加密',
      () async {
        final clock = _ManualClock();
        final pair = await _createPairedStores(clock);
        addTearDown(pair.alice.dispose);
        addTearDown(pair.bob.dispose);

        final rawAudio = Uint8List.fromList(<int>[0x11, 0x22, 0x33, 0x44, 0x55]);
        final requestedVoiceFiles = <String>[];
        const voiceChannel = MethodChannel(VoiceNoteService.methodChannelName);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(voiceChannel, (call) async {
          if (call.method == 'readVoiceFileBytes') {
            final args = call.arguments as Map<Object?, Object?>?;
            final fileName = (args?['voiceFileName'] as String?) ?? '';
            requestedVoiceFiles.add(fileName);
            // 模拟 Linux/Android 大小写敏感文件系统：只有精确大小写才返回音频字节！
            if (fileName == 'vn_MixCase_0001.m4a') {
              return <String, Object?>{'ok': true, 'bytes': rawAudio};
            }
            return null;
          }
          return <String, Object?>{'ok': true};
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(voiceChannel, null);
        });

        const lanChannel = MethodChannel('test/r3_lan_voice_case');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(lanChannel, (call) async {
          if (call.method == 'startLanServer') {
            return <String, Object?>{
              'ok': true,
              'port': 48720,
              'host': '192.168.1.20',
            };
          }
          return <String, Object?>{'ok': true};
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(lanChannel, null);
        });

        final seeded = _seedLibraryStore(
          albumSpecs: <({String title, List<PhotoItem> photos})>[
            (
              title: '有声共管册',
              photos: <PhotoItem>[
                _makePhoto('ph_v_case', caption: '留声', sha256: 'e' * 64),
              ],
            ),
          ],
        );
        final lib = seeded.store;
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        interactions.setVoiceNote(
          'ph_v_case',
          const VoiceNoteAttachment(
            voiceFileName: 'vn_MixCase_0001.m4a',
            durationMs: 2600,
            recordedAtMs: 1770000000000,
            waveformBars: <double>[0.2, 0.8, 0.4],
          ),
        );
        final bridge = CoupleLibraryBridge(
          libraryStore: lib,
          coupleSpaceStore: pair.alice,
          interactionStore: interactions,
        );
        addTearDown(bridge.dispose);
        addTearDown(interactions.dispose);
        addTearDown(lib.dispose);

        final lan = LanRealtimeTransport(channel: lanChannel);
        addTearDown(lan.dispose);
        await pair.alice.connectTransport(lan);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(lan.onResolveLocalEncryptedBlob, isNotNull);
        // 模拟原生 LAN 层把 blobHash 全部小写化后回调请求
        final encrypted = await lan.onResolveLocalEncryptedBlob!(
          'vn_mixcase_0001.m4a',
          SyncBlobTier.voiceNote,
        );
        expect(encrypted, isNotNull);
        expect(encrypted!.length, greaterThanOrEqualTo(28));
        expect(requestedVoiceFiles, contains('vn_MixCase_0001.m4a'));

        final decrypted = await pair.alice.decryptMediaBlob(
          blobHash: 'vn_MixCase_0001.m4a',
          encryptedBytes: encrypted,
        );
        expect(decrypted, equals(rawAudio));
      },
    );

    test(
      'R3-P2-APP-03 本机伴侣备注跨冷启不被 checkpoint 远端昵称覆盖，解绑重配后复位',
      () async {
        final clock = _ManualClock();
        final pair = await _createPairedStores(clock);
        addTearDown(pair.alice.dispose);
        addTearDown(pair.bob.dispose);

        // Alice 远端修改昵称并同步给 Bob -> 进入 Bob 的 mergeEngine.memberDisplayNames
        pair.alice.updateMyDisplayName('清风小晴');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(pair.bob.space.partner?.displayName, '清风小晴');

        // Bob 设置本地专属备注
        pair.bob.updatePartnerDisplayNameLocal('我的专属小晴');
        expect(pair.bob.space.partner?.displayName, '我的专属小晴');

        // 导出快照并冷启恢复 -> 必须保持本地备注，绝不被 checkpoint 中的远端昵称覆写！
        final snap = pair.bob.exportPersistenceSnapshot();
        expect(snap['hasLocalPartnerAlias'], isTrue);
        final restoredBob = CoupleSpaceStore(
          initialMemberId: pair.bob.myMemberId,
          initialDeviceId: pair.bob.myDeviceId,
          nowMsProvider: clock.call,
        );
        addTearDown(restoredBob.dispose);
        restoredBob.importPersistenceSnapshot(snap);
        expect(restoredBob.space.partner?.displayName, '我的专属小晴');

        // 收到伴侣新一次远端改名 Op 时，仍尊重用户本地专属备注（mergeEngine 同步保存远端名）
        clock.advanceMs(5000);
        restoredBob.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_remote_rename_2',
            spaceId: restoredBob.space.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: clock.nowMs,
              logicalCounter: 1,
              deviceId: pair.alice.myDeviceId,
            ),
            type: SyncOpType.spaceMetaUpdate,
            entityId: pair.alice.myMemberId,
            layer: SpaceIsolationLayer.shared,
            payload: <String, Object?>{
              'field': 'memberDisplayName',
              'memberId': pair.alice.myMemberId,
              'displayName': '秋风小晴',
            },
          ),
        );
        // 再经导入/恢复确认本地备注仍稳固
        final snap2 = restoredBob.exportPersistenceSnapshot();
        final restoredBob2 = CoupleSpaceStore(
          initialMemberId: pair.bob.myMemberId,
          initialDeviceId: pair.bob.myDeviceId,
          nowMsProvider: clock.call,
        );
        addTearDown(restoredBob2.dispose);
        restoredBob2.importPersistenceSnapshot(snap2);
        expect(restoredBob2.space.partner?.displayName, '我的专属小晴');

        // 解绑后 _hasLocalPartnerAlias 复位，重新配对新伴侣时正常展示新伴侣昵称
        await restoredBob2.gracefulUnbind();
        final unboundSnap = restoredBob2.exportPersistenceSnapshot();
        expect(unboundSnap['hasLocalPartnerAlias'], isNot(true));

        final carol = CoupleSpaceStore(
          initialMemberId: 'mem_carol',
          initialDeviceId: 'dev_carol',
          initialDisplayName: '新伴侣林溪',
          nowMsProvider: clock.call,
        );
        addTearDown(carol.dispose);
        final newInvite = await carol.createWaxPairingInvite(spaceName: '新空间');
        await restoredBob2.acceptWaxPairingInvite(newInvite, myDisplayName: '阿朗');
        expect(restoredBob2.space.partner?.displayName, '新伴侣林溪');
      },
    );
  });
}

class _RecordingVoiceNoteDelegate implements VoiceNoteServiceDelegate {
  final List<String> deletedFiles = <String>[];
  int pruneCallCount = 0;
  final List<Set<String>> prunedReferencedSets = <Set<String>>[];

  @override
  Future<bool> checkPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<({bool ok, String? errorCode})> startRecording({
    required String targetKey,
    required int maxDurationMs,
  }) async => (ok: true, errorCode: null);

  @override
  Future<({bool ok, VoiceNoteAttachment? note, String? errorCode})>
  stopRecording({required String authorLabel}) async =>
      (ok: false, note: null, errorCode: 'unused');

  @override
  Future<void> cancelRecording() async {}

  @override
  Future<bool> play(
    VoiceNoteAttachment note, {
    required String targetKey,
    int? startPositionMs,
    bool isVault = false,
    String? vaultId,
  }) async => true;

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(int positionMs) async {}

  @override
  Future<void> stopPlayback() async {}

  @override
  Future<bool> deleteVoiceFile(String voiceFileName) async {
    deletedFiles.add(voiceFileName);
    return true;
  }

  @override
  Future<int> pruneOrphanVoiceFiles(Set<String> referencedFileNames) async {
    pruneCallCount += 1;
    prunedReferencedSets.add(Set<String>.from(referencedFileNames));
    return 0;
  }
}

class _CaptureConfigMockTransport extends MockDualDeviceTransport {
  _CaptureConfigMockTransport({
    required super.hub,
    required super.deviceId,
    super.nowMsProvider,
  });

  SyncTransportConfig? capturedConfig;

  @override
  Future<bool> connect(SyncTransportConfig config) {
    capturedConfig = config;
    return super.connect(config);
  }
}

class _FlakyBlobMockTransport extends MockDualDeviceTransport {
  _FlakyBlobMockTransport({
    required super.hub,
    required super.deviceId,
    super.nowMsProvider,
  });

  bool failBlobUploads = false;
  int uploadAttempts = 0;
  int uploadSuccesses = 0;

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    uploadAttempts++;
    if (failBlobUploads) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'simulated_upload_failure',
      );
    }
    final res = await super.uploadBlob(
      blobHash: blobHash,
      tier: tier,
      encryptedBytes: encryptedBytes,
    );
    if (res.ok) {
      uploadSuccesses++;
    }
    return res;
  }
}
