import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/couple_co_manage_center_page.dart';
import 'package:couple_photo_prototype/pages/couple_space_hub_page.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'helpers/mock_sync_transport.dart';

const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const EventChannel _syncEventChannel = EventChannel(
  'couple_photo_prototype/couple_sync_events',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _qrChannel = MethodChannel(
  'couple_photo_prototype/qr_scanner',
);
const EventChannel _qrEventChannel = EventChannel(
  'couple_photo_prototype/qr_scanner_events',
);

AdaptivePhotoTheme _makeTheme([
  GalleryThemeId id = GalleryThemeId.warmPaper,
]) => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: id,
  ambientTintEnabled: false,
);

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 300]) async {
  const stepMs = 50;
  final steps = (totalMs / stepMs).ceil();
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: stepMs));
  }
}

void _installDefaultChannelMocks() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_syncChannel, (_) async {
    throw MissingPluginException('pure memory test mode');
  });
  messenger.setMockStreamHandler(
    _syncEventChannel,
    MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
  );
  messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_storageChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_qrChannel, (call) async {
    if (call.method == 'startScanner' || call.method == 'checkPermission') {
      return <String, Object?>{'ok': false, 'permissionDenied': true};
    }
    return null;
  });
  messenger.setMockStreamHandler(
    _qrEventChannel,
    MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
  );
}

void _clearDefaultChannelMocks() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in <MethodChannel>[
    _syncChannel,
    _hapticsChannel,
    _soundChannel,
    _storageChannel,
    _qrChannel,
  ]) {
    messenger.setMockMethodCallHandler(ch, null);
  }
  messenger.setMockStreamHandler(_syncEventChannel, null);
  messenger.setMockStreamHandler(_qrEventChannel, null);
}

class _ManualClock {
  int nowMs = 1765000000000;
  int call() => nowMs;
  void advance(Duration delta) => nowMs += delta.inMilliseconds;
}

Future<
  ({
    CoupleSpaceStore alice,
    CoupleSpaceStore bob,
    MockSyncRelayHub hub,
    WaxPairingInvite invite,
    PartnerPairingReceipt receipt,
  })
>
_createPairedCouple(_ManualClock clock) async {
  final hub = MockSyncRelayHub(nowMsProvider: clock.call);
  final alice = CoupleSpaceStore(
    initialMemberId: 'mem_alice',
    initialDeviceId: 'dev_alice_phone',
    initialDisplayName: '林晚',
    initialDeviceName: '林晚的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: clock.call,
  );
  final bob = CoupleSpaceStore(
    initialMemberId: 'mem_bob',
    initialDeviceId: 'dev_bob_tablet',
    initialDisplayName: '陈屿',
    initialDeviceName: '陈屿的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: clock.call,
  );

  final invite = await alice.createWaxPairingInvite(spaceName: '山海同框');
  clock.advance(const Duration(seconds: 2));
  await bob.acceptWaxPairingInvite(invite, myDisplayName: '陈屿');
  final receipt = bob.buildPartnerPairingReceipt()!;
  clock.advance(const Duration(seconds: 2));
  alice.completePairingWithReceipt(receipt);

  final tAlice = hub.attachDevice(deviceId: alice.myDeviceId);
  final tBob = hub.attachDevice(deviceId: bob.myDeviceId);
  await alice.connectTransport(tAlice);
  await bob.connectTransport(tBob);
  return (
    alice: alice,
    bob: bob,
    hub: hub,
    invite: invite,
    receipt: receipt,
  );
}

Matcher _throwsLockCode(PairingExclusiveLockCode code) => throwsA(
  isA<PairingExclusiveLockException>()
      .having((e) => e.code, 'code', code)
      .having((e) => e, 'extends StateError', isA<StateError>()),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GlassToast.dismiss();
    _installDefaultChannelMocks();
  });

  tearDown(() {
    GlassToast.dismiss();
    _clearDefaultChannelMocks();
  });

  group('V11.2 双人空间 1v1 单偶制排他绑定锁红队测试（RT-01 ~ RT-15）', () {
    test('RT-01 已配对禁止二次建邀：抛 alreadyPaired 且原空间与伴侣零变动', () async {
      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
      });

      final origSpaceId = pair.alice.space.spaceId;
      final origFingerprint = pair.alice.space.spaceKeyFingerprint;
      final origPartnerId = pair.alice.space.partner!.memberId;
      final origPartnerPub = pair.alice.space.partner!.identityPublicKeyB64;

      await expectLater(
        () => pair.alice.createWaxPairingInvite(spaceName: '第三者新空间'),
        _throwsLockCode(PairingExclusiveLockCode.alreadyPaired),
      );

      expect(pair.alice.isPaired, isTrue);
      expect(pair.alice.space.spaceId, origSpaceId);
      expect(pair.alice.space.spaceKeyFingerprint, origFingerprint);
      expect(pair.alice.space.partner?.memberId, origPartnerId);
      expect(pair.alice.space.partner?.identityPublicKeyB64, origPartnerPub);
    });

    test('RT-02 已配对禁止扫码出轨：acceptWaxPairingInvite(thirdParty) 抛 alreadyPaired', () async {
      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      final charlie = CoupleSpaceStore(
        initialMemberId: 'mem_charlie',
        initialDeviceId: 'dev_charlie_phone',
        initialDisplayName: '第三人小丙',
        nowMsProvider: clock.call,
      );
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
        charlie.dispose();
      });

      final thirdInvite = await charlie.createWaxPairingInvite(
        spaceName: '偷偷另建空间',
      );
      final origSpaceId = pair.alice.space.spaceId;
      final origFingerprint = pair.alice.space.spaceKeyFingerprint;

      await expectLater(
        () => pair.alice.acceptWaxPairingInvite(thirdInvite),
        _throwsLockCode(PairingExclusiveLockCode.alreadyPaired),
      );

      expect(pair.alice.isPaired, isTrue);
      expect(pair.alice.space.spaceId, origSpaceId);
      expect(pair.alice.space.spaceKeyFingerprint, origFingerprint);
      expect(pair.alice.space.partner?.memberId, 'mem_bob');
    });

    test('RT-03 已配对禁止回执与同ID/异ID伴侣覆写：公钥与设备表零篡改', () async {
      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
      });

      final origPub = pair.alice.space.partner!.identityPublicKeyB64;
      final origDevIds = pair.alice.space.partner!.devices
          .map((d) => d.deviceId)
          .toList();

      // 攻击 1：向已配对态重放/伪造回执
      expect(
        () => pair.alice.completePairingWithReceipt(pair.receipt),
        _throwsLockCode(PairingExclusiveLockCode.alreadyPaired),
      );

      // 攻击 2：传入相同 partnerMemberId 企图覆盖伴侣公钥与设备列表
      expect(
        () => pair.alice.completePairingWithPartner(
          partnerMemberId: pair.bob.myMemberId,
          partnerDisplayName: '冒充陈屿',
          partnerDeviceId: 'dev_evil_hijack',
          partnerPublicKeyB64: 'EVIL_FORGED_PUBKEY_B64',
        ),
        _throwsLockCode(PairingExclusiveLockCode.alreadyPaired),
      );

      // 攻击 3：传入第三人 partnerMemberId
      expect(
        () => pair.alice.completePairingWithPartner(
          partnerMemberId: 'mem_charlie',
          partnerDisplayName: '第三人',
          partnerDeviceId: 'dev_charlie',
          partnerPublicKeyB64: 'CHARLIE_PUBKEY_B64',
        ),
        _throwsLockCode(PairingExclusiveLockCode.alreadyPaired),
      );

      expect(pair.alice.space.partner?.identityPublicKeyB64, origPub);
      expect(
        pair.alice.space.partner?.devices.map((d) => d.deviceId).toList(),
        origDevIds,
      );
    });

    test('RT-04 已配对禁止多设备码绕过覆写：joinAsMyAdditionalDevice 抛 alreadyPaired', () async {
      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      final otherPair = await _createPairedCouple(clock);
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
        otherPair.alice.dispose();
        otherPair.bob.dispose();
      });

      final otherDevAuth = await otherPair.alice
          .createSameAccountDeviceAuthPayload();
      expect(otherDevAuth, isNotNull);

      final origMemberId = pair.alice.myMemberId;
      final origSpaceId = pair.alice.space.spaceId;
      final origFp = pair.alice.space.spaceKeyFingerprint;

      await expectLater(
        () => pair.alice.joinAsMyAdditionalDevice(
          otherDevAuth!,
          deviceName: '劫持平板',
          formFactor: DeviceFormFactor.tablet,
        ),
        _throwsLockCode(PairingExclusiveLockCode.alreadyPaired),
      );

      expect(pair.alice.myMemberId, origMemberId);
      expect(pair.alice.space.spaceId, origSpaceId);
      expect(pair.alice.space.spaceKeyFingerprint, origFp);
    });

    test('RT-05 待配对态防双头竞态 + cancelPendingPairing() 释放锁恢复 solo', () async {
      final clock = _ManualClock();
      final alice = CoupleSpaceStore(
        initialMemberId: 'mem_alice',
        initialDeviceId: 'dev_alice',
        initialDisplayName: '林晚',
        nowMsProvider: clock.call,
      );
      final charlie = CoupleSpaceStore(
        initialMemberId: 'mem_charlie',
        initialDeviceId: 'dev_charlie',
        initialDisplayName: '小丙',
        nowMsProvider: clock.call,
      );
      final otherPair = await _createPairedCouple(clock);
      addTearDown(() {
        alice.dispose();
        charlie.dispose();
        otherPair.alice.dispose();
        otherPair.bob.dispose();
      });

      await alice.createWaxPairingInvite(spaceName: '待配对空间');
      final charlieInvite = await charlie.createWaxPairingInvite(
        spaceName: '小丙空间',
      );
      final otherDevAuth = await otherPair.alice
          .createSameAccountDeviceAuthPayload();

      // 未过期的 pairingPending 态拒绝扫码他人邀请与多设备加入
      expect(alice.space.pairingState, CouplePairingState.pairingPending);
      await expectLater(
        () => alice.acceptWaxPairingInvite(charlieInvite),
        _throwsLockCode(PairingExclusiveLockCode.pairingPendingLocked),
      );
      await expectLater(
        () => alice.joinAsMyAdditionalDevice(
          otherDevAuth!,
          deviceName: '冲突设备',
          formFactor: DeviceFormFactor.tablet,
        ),
        _throwsLockCode(PairingExclusiveLockCode.pairingPendingLocked),
      );

      // 显式取消待配对 -> 立即释放临时锁回 solo -> 可合法接受新邀请
      final cancelled = await alice.cancelPendingPairing();
      expect(cancelled, isTrue);
      expect(alice.space.pairingState, CouplePairingState.solo);
      expect(alice.space.pendingInviteMeta, isNull);

      await alice.acceptWaxPairingInvite(charlieInvite, myDisplayName: '林晚');
      expect(alice.isPaired, isTrue);
      expect(alice.space.spaceId, charlieInvite.spaceId);
    });

    test('RT-06 10 分钟 TTL 过期自动释放与冷启动防僵尸 + 过期回执拒绝', () async {
      final clock = _ManualClock();
      String? persistedJson;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_syncChannel, (call) async {
        switch (call.method) {
          case 'saveCoupleSpaceSnapshot':
            persistedJson = (call.arguments as Map)['json'] as String?;
            return <String, Object?>{'ok': true};
          case 'loadCoupleSpaceSnapshot':
            return <String, Object?>{
              'ok': true,
              'exists': persistedJson != null,
              'json': persistedJson,
            };
          case 'storeSpaceMasterKey':
          case 'clearSpaceMasterKey':
            return <String, Object?>{'ok': true};
          case 'loadSpaceMasterKey':
            return <String, Object?>{'found': true, 'hasKey': true};
          case 'getLocalLanAddress':
            return <String, Object?>{'host': '', 'port': 0};
          default:
            throw MissingPluginException('unmocked ${call.method}');
        }
      });

      final alice = CoupleSpaceStore(
        initialMemberId: 'mem_alice',
        initialDeviceId: 'dev_alice',
        initialDisplayName: '林晚',
        enableDiskPersistence: true,
        nowMsProvider: clock.call,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'mem_bob',
        initialDeviceId: 'dev_bob',
        initialDisplayName: '陈屿',
        nowMsProvider: clock.call,
      );
      addTearDown(() {
        alice.dispose();
        bob.dispose();
      });

      final invite = await alice.createWaxPairingInvite(spaceName: '限时火漆');
      await bob.acceptWaxPairingInvite(invite, myDisplayName: '陈屿');
      final staleReceipt = bob.buildPartnerPairingReceipt()!;
      await alice.flushChanges();
      expect(persistedJson, isNotNull);

      // 推进时间超过 10 分钟 TTL
      clock.advance(const Duration(minutes: 10, seconds: 5));

      // 1) 在原实例提交过期回执 -> 抛 inviteExpired 且自动回落 solo
      expect(
        () => alice.completePairingWithReceipt(staleReceipt),
        _throwsLockCode(PairingExclusiveLockCode.inviteExpired),
      );
      expect(alice.space.pairingState, CouplePairingState.solo);

      // 2) 冷启动从旧持久化快照恢复 -> load() 自动过期清理，杜绝僵尸「火漆配对中」
      final coldRestart = CoupleSpaceStore(
        enableDiskPersistence: true,
        nowMsProvider: clock.call,
      );
      addTearDown(coldRestart.dispose);
      await coldRestart.load();
      expect(coldRestart.space.pairingState, CouplePairingState.solo);
      expect(coldRestart.space.pendingInviteMeta, isNull);
    });

    test('RT-07 邀请码一次性作废与防截屏重放', () async {
      final clock = _ManualClock();
      final alice = CoupleSpaceStore(
        initialMemberId: 'mem_alice',
        initialDeviceId: 'dev_alice',
        initialDisplayName: '林晚',
        nowMsProvider: clock.call,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'mem_bob',
        initialDeviceId: 'dev_bob',
        initialDisplayName: '陈屿',
        nowMsProvider: clock.call,
      );
      final charlie = CoupleSpaceStore(
        initialMemberId: 'mem_charlie',
        initialDeviceId: 'dev_charlie',
        initialDisplayName: '第三人',
        nowMsProvider: clock.call,
      );
      addTearDown(() {
        alice.dispose();
        bob.dispose();
        charlie.dispose();
      });

      final invite = await alice.createWaxPairingInvite(spaceName: '一次火漆');
      await bob.acceptWaxPairingInvite(invite, myDisplayName: '陈屿');
      final bobReceipt = bob.buildPartnerPairingReceipt()!;
      alice.completePairingWithReceipt(bobReceipt);

      // 场景 A：第三人 C 扫截屏拿到同一 invite 并构造伪造回执发给已配对的 A -> 被 A 排他锁拒绝
      await charlie.acceptWaxPairingInvite(invite, myDisplayName: '第三人');
      final charlieReceipt = charlie.buildPartnerPairingReceipt()!;
      expect(
        () => alice.completePairingWithReceipt(charlieReceipt),
        _throwsLockCode(PairingExclusiveLockCode.alreadyPaired),
      );
      expect(alice.space.partner?.memberId, 'mem_bob');

      // 场景 B：B 消费过 invite 后即使解绑/取消再扫同一份旧 invite -> 因一次性消耗/解绑墓碑永久拒收
      await bob.gracefulUnbind(keepCompleteLocalCopy: true);
      await expectLater(
        () => bob.acceptWaxPairingInvite(invite),
        throwsA(
          isA<PairingExclusiveLockException>().having(
            (e) => e.code,
            'code',
            anyOf(
              PairingExclusiveLockCode.inviteAlreadyConsumed,
              PairingExclusiveLockCode.spaceUnboundTombstone,
            ),
          ),
        ),
      );

      // 场景 C：邀请方生成邀请后主动取消，重放旧回执被拒绝
      final dave = CoupleSpaceStore(
        initialMemberId: 'mem_dave',
        initialDeviceId: 'dev_dave',
        nowMsProvider: clock.call,
      );
      final eve = CoupleSpaceStore(
        initialMemberId: 'mem_eve',
        initialDeviceId: 'dev_eve',
        nowMsProvider: clock.call,
      );
      addTearDown(() {
        dave.dispose();
        eve.dispose();
      });
      final inv2 = await dave.createWaxPairingInvite(spaceName: '测试取消');
      await eve.acceptWaxPairingInvite(inv2);
      final eveReceipt = eve.buildPartnerPairingReceipt()!;
      await dave.cancelPendingPairing();
      expect(
        () => dave.completePairingWithReceipt(eveReceipt),
        _throwsLockCode(PairingExclusiveLockCode.notPendingPairing),
      );
    });

    test('RT-08 challengeCode / ackMac 与 LAN pair_ack 防伪造抢注', () async {
      final clock = _ManualClock();
      final alice = CoupleSpaceStore(
        initialMemberId: 'mem_alice',
        initialDeviceId: 'dev_alice',
        initialDisplayName: '林晚',
        nowMsProvider: clock.call,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'mem_bob',
        initialDeviceId: 'dev_bob',
        initialDisplayName: '陈屿',
        nowMsProvider: clock.call,
      );
      addTearDown(() {
        alice.dispose();
        bob.dispose();
      });

      final invite = await alice.createWaxPairingInvite(spaceName: '防抢注空间');
      await bob.acceptWaxPairingInvite(invite, myDisplayName: '陈屿');
      final validReceipt = bob.buildPartnerPairingReceipt()!;
      expect(validReceipt.challengeCode, invite.challengeCode);
      expect(validReceipt.ackMac, isNotEmpty);

      // 1) 错误 challengeCode 的回执被拒绝
      final badChallengeReceipt = PartnerPairingReceipt(
        spaceId: validReceipt.spaceId,
        partnerMemberId: validReceipt.partnerMemberId,
        partnerDisplayName: validReceipt.partnerDisplayName,
        partnerDeviceId: validReceipt.partnerDeviceId,
        partnerDeviceName: validReceipt.partnerDeviceName,
        partnerFormFactor: validReceipt.partnerFormFactor,
        partnerPublicKeyB64: validReceipt.partnerPublicKeyB64,
        createdAtMs: validReceipt.createdAtMs,
        challengeCode: 'WRONG_CHALLENGE_CODE',
        ackMac: validReceipt.ackMac,
      );
      expect(
        () => alice.completePairingWithReceipt(badChallengeReceipt),
        _throwsLockCode(PairingExclusiveLockCode.challengeMismatch),
      );

      // 2) 篡改 ackMac 的回执被拒绝
      final forgedMacReceipt = PartnerPairingReceipt(
        spaceId: validReceipt.spaceId,
        partnerMemberId: validReceipt.partnerMemberId,
        partnerDisplayName: validReceipt.partnerDisplayName,
        partnerDeviceId: validReceipt.partnerDeviceId,
        partnerDeviceName: validReceipt.partnerDeviceName,
        partnerFormFactor: validReceipt.partnerFormFactor,
        partnerPublicKeyB64: validReceipt.partnerPublicKeyB64,
        createdAtMs: validReceipt.createdAtMs,
        challengeCode: validReceipt.challengeCode,
        ackMac: '0000000000000000deadbeef12345678',
      );
      expect(
        () => alice.completePairingWithReceipt(forgedMacReceipt),
        _throwsLockCode(PairingExclusiveLockCode.challengeMismatch),
      );

      // 3) LAN pair_ack 守卫拦截伪造帧并放行合法签名帧
      MockStreamHandlerEventSink? lanEventSink;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_syncChannel, (call) async {
        switch (call.method) {
          case 'startLanDiscoveryAndServer':
            return <String, Object?>{
              'ok': true,
              'host': '192.168.31.10',
              'port': 48712,
            };
          case 'stopLanDiscoveryAndServer':
            return <String, Object?>{'ok': true};
          default:
            return <String, Object?>{'ok': true};
        }
      });
      messenger.setMockStreamHandler(
        _syncEventChannel,
        MockStreamHandler.inline(
          onListen: (_, sink) => lanEventSink = sink,
          onCancel: (_) => lanEventSink = null,
        ),
      );

      final lan = LanRealtimeTransport(
        nowMsProvider: clock.call,
        listenNativeEventChannel: true,
      );
      addTearDown(lan.dispose);
      final receivedAcks = <Map<String, dynamic>>[];
      lan.inboundPairingAcks.listen(receivedAcks.add);

      await lan.connect(
        SyncTransportConfig(
          spaceId: invite.spaceId,
          memberId: alice.myMemberId,
          deviceId: alice.myDeviceId,
        ),
      );
      lan.setExpectedPairingAckGuard(
        spaceId: invite.spaceId,
        challengeCode: invite.challengeCode,
        spaceKeyMaterial: invite.sharedSpaceKeyMaterial,
        expiresAtMs: invite.expiresAtMs,
      );

      // 注入伪造 ackMac 的 LAN pair_ack 帧 -> 必须拦截丢弃
      final forgedFrameBytes = utf8.encode(
        jsonEncode(<String, Object?>{
          'frameKind': 'pair_ack',
          'spaceId': invite.spaceId,
          'challengeCode': invite.challengeCode,
          'ackMac': 'forged_mac_hex_0000',
          'receipt': forgedMacReceipt.toJson(),
        }),
      );
      lanEventSink?.success(<String, Object?>{
        'type': 'lan_frame',
        'peerId': 'evil_sniffer',
        'payloadBytes': Uint8List.fromList(forgedFrameBytes),
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(receivedAcks, isEmpty);

      // 注入合法签名 pair_ack 帧 -> 正常放行
      final validFrameBytes = utf8.encode(
        jsonEncode(<String, Object?>{
          'frameKind': 'pair_ack',
          'spaceId': invite.spaceId,
          'challengeCode': invite.challengeCode,
          'ackMac': validReceipt.ackMac,
          'receipt': validReceipt.toJson(),
        }),
      );
      lanEventSink?.success(<String, Object?>{
        'type': 'lan_frame',
        'peerId': bob.myDeviceId,
        'payloadBytes': Uint8List.fromList(validFrameBytes),
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(receivedAcks, hasLength(1));
      expect(receivedAcks.single['partnerMemberId'], bob.myMemberId);

      // 合法回执最终通过
      alice.completePairingWithReceipt(validReceipt);
      expect(alice.isPaired, isTrue);
    });

    test('RT-09 多设备授权码一次性作废 + 5 设备上限 + 伴侣透明公示 + 4 纹章一致', () async {
      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      final alicePad = CoupleSpaceStore(
        initialMemberId: 'mem_temp_pad',
        initialDeviceId: 'dev_alice_tablet',
        initialDisplayName: '未绑定平板',
        initialDeviceName: '林晚的横屏平板',
        initialFormFactor: DeviceFormFactor.tablet,
        nowMsProvider: clock.call,
      );
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
        alicePad.dispose();
      });

      final devAuth = await pair.alice.createSameAccountDeviceAuthPayload();
      expect(devAuth, isNotNull);
      expect(devAuth!.authNonce, isNotEmpty);
      expect(
        devAuth.expiresAtMs - devAuth.createdAtMs,
        lessThanOrEqualTo(5 * 60 * 1000),
      );

      // 第二台设备扫码加入
      await alicePad.joinAsMyAdditionalDevice(
        devAuth,
        deviceName: '林晚的横屏平板',
        formFactor: DeviceFormFactor.tablet,
      );

      // 4 枚安全纹章与主设备 100% 一致
      expect(alicePad.space.safetyEmblems, pair.alice.space.safetyEmblems);
      expect(alicePad.space.safetyEmblems, pair.bob.space.safetyEmblems);

      // 连接同步通道后自动推送 deviceAnnounce 给伴侣端
      final tPad = pair.hub.attachDevice(deviceId: alicePad.myDeviceId);
      await alicePad.connectTransport(tPad);
      await alicePad.syncNow();
      await pair.bob.syncNow();
      await pair.alice.syncNow();

      // 伴侣端透明可见林晚已增至 2 台设备，且动态流记录审计事件
      expect(pair.bob.space.partner?.devices.length, 2);
      expect(
        pair.bob.space.partner?.devices.any(
          (d) => d.deviceId == 'dev_alice_tablet',
        ),
        isTrue,
      );
      expect(
        pair.bob.aggregatedActivities.any(
          (a) =>
              a.kind == CoupleActivityKind.deviceJoined ||
              a.summaryText.contains('林晚的横屏平板'),
        ),
        isTrue,
      );

      // 同一 authNonce 重放拦截（解绑模拟另一空白设备/同实例重放）
      final replayDevice = CoupleSpaceStore(
        initialMemberId: 'mem_replay',
        initialDeviceId: 'dev_replay_1',
        nowMsProvider: clock.call,
      );
      addTearDown(replayDevice.dispose);
      await replayDevice.joinAsMyAdditionalDevice(
        devAuth,
        deviceName: '首次消费设备',
        formFactor: DeviceFormFactor.phone,
      );
      // 模拟解绑后企图重放同一个已消耗的 authNonce（或主设备通过合并拒绝同 nonce）
      final tReplay = pair.hub.attachDevice(deviceId: replayDevice.myDeviceId);
      await replayDevice.connectTransport(tReplay);
      await replayDevice.syncNow();
      await pair.bob.syncNow();
      // 伴侣端已记录该 authNonce 被 dev_alice_tablet 消费，拒绝第三台设备凭同一 nonce 混入设备列表
      expect(
        pair.bob.space.partner?.devices.any(
          (d) => d.deviceId == 'dev_replay_1',
        ),
        isFalse,
      );

      // 单成员 5 台设备上限校验（林晚已有 2 台，再增 3 台至 5 台，第 6 台必须抛 deviceLimitReached）
      for (var i = 3; i <= CoupleMember.maxDevicesPerMember; i++) {
        pair.alice.addMyAdditionalDevice(
          deviceId: 'dev_alice_extra_$i',
          deviceName: '备用机 $i',
          formFactor: DeviceFormFactor.phone,
        );
      }
      expect(
        pair.alice.space.me?.devices.length,
        CoupleMember.maxDevicesPerMember,
      );
      expect(
        () => pair.alice.addMyAdditionalDevice(
          deviceId: 'dev_alice_extra_6',
          deviceName: '超限第6台',
          formFactor: DeviceFormFactor.phone,
        ),
        _throwsLockCode(PairingExclusiveLockCode.deviceLimitReached),
      );
      await expectLater(
        () => pair.alice.createSameAccountDeviceAuthPayload(),
        _throwsLockCode(PairingExclusiveLockCode.deviceLimitReached),
      );
    });

    test('RT-10 解绑释放闭环 + 墓碑防复活：解绑后可重新配对他人，但旧空间永不可复活', () async {
      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      final oldSpaceId = pair.alice.space.spaceId;
      final oldInvite = pair.invite;
      final oldDevAuth = await pair.alice.createSameAccountDeviceAuthPayload();
      final oldSnapshot = pair.alice.exportPersistenceSnapshot();

      final newPartner = CoupleSpaceStore(
        initialMemberId: 'mem_new_partner',
        initialDeviceId: 'dev_new_partner',
        initialDisplayName: '新伴侣',
        nowMsProvider: clock.call,
      );
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
        newPartner.dispose();
      });

      // 体面解除绑定
      await pair.alice.gracefulUnbind(keepCompleteLocalCopy: true);
      expect(
        pair.alice.space.pairingState,
        CouplePairingState.unboundLocalCopy,
      );

      // 1) 旧空间 ID、旧邀请码、旧多设备码、旧快照全部命中墓碑被永久拦截
      await expectLater(
        () => pair.alice.createWaxPairingInvite(customSpaceId: oldSpaceId),
        _throwsLockCode(PairingExclusiveLockCode.spaceUnboundTombstone),
      );
      await expectLater(
        () => pair.alice.acceptWaxPairingInvite(oldInvite),
        throwsA(
          isA<PairingExclusiveLockException>().having(
            (e) => e.code,
            'code',
            anyOf(
              PairingExclusiveLockCode.spaceUnboundTombstone,
              PairingExclusiveLockCode.inviteAlreadyConsumed,
            ),
          ),
        ),
      );
      await expectLater(
        () => pair.alice.joinAsMyAdditionalDevice(
          oldDevAuth!,
          deviceName: '企图复活旧空间',
          formFactor: DeviceFormFactor.tablet,
        ),
        _throwsLockCode(PairingExclusiveLockCode.spaceUnboundTombstone),
      );
      expect(
        () => pair.alice.importPersistenceSnapshot(oldSnapshot),
        _throwsLockCode(PairingExclusiveLockCode.spaceUnboundTombstone),
      );

      // 2) 解绑后可合法与新对象重新建立全新双人空间
      final freshInvite = await pair.alice.createWaxPairingInvite(
        spaceName: '新的旅程',
      );
      await newPartner.acceptWaxPairingInvite(
        freshInvite,
        myDisplayName: '新伴侣',
      );
      final freshReceipt = newPartner.buildPartnerPairingReceipt()!;
      pair.alice.completePairingWithReceipt(freshReceipt);
      expect(pair.alice.isPaired, isTrue);
      expect(pair.alice.space.partner?.memberId, 'mem_new_partner');
    });

    test('RT-11 入站信封第三人拦截：伪造合法密钥但 sender/author 非法均被丢弃不入 CRDT', () async {
      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
      });

      final spaceId = pair.alice.space.spaceId;
      final sharedKey = pair.invite.sharedSpaceKeyMaterial;
      final tIntruder = pair.hub.attachDevice(deviceId: 'dev_intruder');

      // 攻击 1：senderMemberId = 'mem_intruder'（不在 {me, partner} 白名单）
      final op1 = SyncOp(
        opId: 'op_evil_sender_1',
        spaceId: spaceId,
        hlc: HlcTimestamp(
          physicalMs: clock.nowMs + 5000,
          logicalCounter: 1,
          deviceId: 'dev_intruder',
        ),
        authorMemberId: 'mem_intruder',
        deviceId: 'dev_intruder',
        type: SyncOpType.photoUpsert,
        entityId: 'photo_evil_1',
        layer: SpaceIsolationLayer.shared,
        payload: const <String, Object?>{
          'albumId': 'alb_evil',
          'caption': '第三者注入照片',
        },
      );
      final env1 = SyncCryptoHelper.sealOps(
        envelopeId: 'env_evil_1',
        spaceId: spaceId,
        senderMemberId: 'mem_intruder',
        senderDeviceId: 'dev_intruder',
        keyVersion: 1,
        spaceKeyMaterial: sharedKey,
        ops: <SyncOp>[op1],
        sentAtMs: clock.nowMs + 5000,
      );

      // 攻击 2：信封 sender 伪装伴侣，但内部 op.authorMemberId 与 senderMemberId 不一致
      final op2 = SyncOp(
        opId: 'op_evil_author_2',
        spaceId: spaceId,
        hlc: HlcTimestamp(
          physicalMs: clock.nowMs + 6000,
          logicalCounter: 1,
          deviceId: 'dev_intruder',
        ),
        authorMemberId: 'mem_intruder',
        deviceId: 'dev_intruder',
        type: SyncOpType.photoUpsert,
        entityId: 'photo_evil_2',
        layer: SpaceIsolationLayer.shared,
        payload: const <String, Object?>{
          'albumId': 'alb_evil',
          'caption': '伪装作者注入照片',
        },
      );
      final env2 = SyncCryptoHelper.sealOps(
        envelopeId: 'env_evil_2',
        spaceId: spaceId,
        senderMemberId: pair.bob.myMemberId,
        senderDeviceId: 'dev_intruder',
        keyVersion: 1,
        spaceKeyMaterial: sharedKey,
        ops: <SyncOp>[op2],
        sentAtMs: clock.nowMs + 6000,
      );

      await tIntruder.pushEnvelopes(<SyncEnvelopeV1>[env1, env2]);
      await pair.alice.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(pair.alice.mergeEngine.photos.containsKey('photo_evil_1'), isFalse);
      expect(pair.alice.mergeEngine.photos.containsKey('photo_evil_2'), isFalse);
    });

    test('RT-12 已配对快照导入防覆写 + 原生冷启动无明文密钥仍可加密与发解绑包', () async {
      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      final otherPair = await _createPairedCouple(clock);
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
        otherPair.alice.dispose();
        otherPair.bob.dispose();
      });

      // 1) 已配对态导入另一个空间的持久化快照 -> 必须抛 alreadyPaired
      final otherSnap = otherPair.alice.exportPersistenceSnapshot();
      expect(
        () => pair.alice.importPersistenceSnapshot(otherSnap),
        _throwsLockCode(PairingExclusiveLockCode.alreadyPaired),
      );
      expect(pair.alice.space.spaceId, pair.invite.spaceId);

      // 2) 模拟 Android 真机冷启动：loadSpaceMasterKey 只返回 {found: true, hasKey: true}（绝不回传明文 keyBase64）
      final savedSnapJson = jsonEncode(pair.alice.exportPersistenceSnapshot());
      var nativeEncryptEnvelopeCalls = 0;
      var nativeEncryptChunkCalls = 0;
      var nativeClearKeyCalls = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_syncChannel, (call) async {
        switch (call.method) {
          case 'loadCoupleSpaceSnapshot':
            return <String, Object?>{
              'ok': true,
              'exists': true,
              'json': savedSnapJson,
            };
          case 'saveCoupleSpaceSnapshot':
            return <String, Object?>{'ok': true};
          case 'loadSpaceMasterKey':
            // 严守原生不泄明文密钥契约：无 keyBase64 字段
            return <String, Object?>{'found': true, 'hasKey': true};
          case 'encryptChunk':
            nativeEncryptChunkCalls++;
            return <String, Object?>{
              'ok': true,
              'chunk': Uint8List.fromList(List<int>.filled(48, 0xAB)),
            };
          case 'encryptEnvelope':
            nativeEncryptEnvelopeCalls++;
            final args = Map<Object?, Object?>.from(call.arguments as Map);
            return <String, Object?>{
              'protocolVersion': 1,
              'envelopeId': args['envelopeId'],
              'spaceId': args['spaceId'],
              'senderMemberId': args['senderMemberId'],
              'senderDeviceId': args['senderDeviceId'],
              'keyVersion': args['keyVersion'] ?? 1,
              'sentAtMs': args['sentAtMs'] ?? clock.nowMs,
              'nonceB64': 'AAAAAAAAAAAAAAAA',
              'ciphertextB64': 'QUJDREVGR0hJSktMTU5PUA==',
              'authTagB64': 'MTIzNDU2Nzg5MDEyMzQ1Ng==',
            };
          case 'markSpaceUnboundTombstone':
            return <String, Object?>{'ok': true};
          case 'clearSpaceMasterKey':
            nativeClearKeyCalls++;
            return <String, Object?>{'ok': true};
          case 'getLocalLanAddress':
            return <String, Object?>{'host': '', 'port': 0};
          default:
            throw MissingPluginException('unmocked ${call.method}');
        }
      });

      final coldStore = CoupleSpaceStore(
        enableDiskPersistence: true,
        nowMsProvider: clock.call,
      );
      addTearDown(coldStore.dispose);
      final loaded = await coldStore.load();
      expect(loaded, isTrue);
      expect(coldStore.isPaired, isTrue);
      expect(coldStore.hasActiveSpaceKey, isTrue);

      // 无 Dart 明文密钥仍可通过原生 Keystore 加密媒体块
      final encBlob = await coldStore.encryptMediaBlob(
        plainBytes: Uint8List.fromList(List<int>.filled(32, 0x2A)),
        blobHash: 'a' * 64,
      );
      expect(encBlob, isNotNull);
      expect(nativeEncryptChunkCalls, 1);

      // 无 Dart 明文密钥仍可通过原生 Keystore 加密发送解绑信封并清锁
      final tCold = pair.hub.attachDevice(deviceId: coldStore.myDeviceId);
      await coldStore.connectTransport(tCold);
      await coldStore.gracefulUnbind(keepCompleteLocalCopy: true);
      expect(nativeEncryptEnvelopeCalls, greaterThanOrEqualTo(1));
      expect(nativeClearKeyCalls, greaterThanOrEqualTo(1));
      expect(coldStore.space.pairingState, CouplePairingState.unboundLocalCopy);
    });

    testWidgets('RT-13 UI 排他守卫：已配对态隐藏建邀入口，扫他人配对/多设备/异空间码弹出温柔阻断弹窗', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      final stranger = CoupleSpaceStore(
        initialMemberId: 'mem_stranger',
        initialDeviceId: 'dev_stranger',
        initialDisplayName: '陌生人',
        nowMsProvider: clock.call,
      );
      final strangerInvite = await stranger.createWaxPairingInvite(
        spaceName: '陌生人空间',
      );
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
        stranger.dispose();
      });

      final origSpaceId = pair.alice.space.spaceId;
      final theme = _makeTheme();

      // 1) 已配对态打开共管中心：建邀/加入他人入口不可见
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: CoupleCoManageCenterPage(store: pair.alice, theme: theme),
        ),
      );
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('generate_wax_invite_btn')), findsNothing);
      expect(find.byKey(const Key('paste_pairing_payload_btn')), findsNothing);
      expect(find.byKey(const Key('open_add_device_sheet_btn')), findsOneWidget);

      // 2) 切到同步与审计 Tab -> 点击扫 LAN 码 -> 注入他人空间的 withyou://pair -> 弹出排他阻断弹窗
      await tester.tap(find.byKey(const Key('co_manage_nav_sync')));
      await _pumpFrames(tester, 300);
      expect(find.byType(CoupleSyncCenterPage), findsOneWidget);

      final scanLanBtn = find.byKey(const Key('scan_lan_qr_btn'));
      await tester.ensureVisible(scanLanBtn);
      await tester.pump();
      await tester.tap(scanLanBtn);
      await _pumpFrames(tester, 350);

      final manualBtn = find.byKey(const Key('qr_scanner_manual_btn'));
      expect(manualBtn, findsOneWidget);
      await tester.tap(manualBtn);
      await _pumpFrames(tester, 250);

      await tester.enterText(
        find.byKey(const Key('qr_scanner_manual_input')),
        strangerInvite.toCompactQrString(),
      );
      await _pumpFrames(tester, 120);
      await tester.tap(find.byKey(const Key('qr_scanner_manual_confirm_btn')));
      await _pumpFrames(tester, 350);

      expect(
        find.byKey(const Key('exclusive_binding_blocked_dialog')),
        findsOneWidget,
      );
      expect(find.textContaining('陈屿'), findsWidgets);
      expect(pair.alice.space.spaceId, origSpaceId);

      // 关闭阻断弹窗后，再测异空间 lan:// 二维码同样被排他拦截
      await tester.tap(find.text('知道了'));
      await _pumpFrames(tester, 250);

      await tester.ensureVisible(scanLanBtn);
      await tester.tap(scanLanBtn);
      await _pumpFrames(tester, 350);
      await tester.tap(find.byKey(const Key('qr_scanner_manual_btn')));
      await _pumpFrames(tester, 250);
      await tester.enterText(
        find.byKey(const Key('qr_scanner_manual_input')),
        'lan://192.168.31.99:48712/${strangerInvite.spaceId}',
      );
      await _pumpFrames(tester, 120);
      await tester.tap(find.byKey(const Key('qr_scanner_manual_confirm_btn')));
      await _pumpFrames(tester, 350);

      expect(
        find.byKey(const Key('exclusive_binding_blocked_dialog')),
        findsOneWidget,
      );
      expect(pair.alice.space.spaceId, origSpaceId);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('RT-14 截图 4 回归（1280×800 横屏平板）：自动识别我的平板、消我（我）、取消待配对、双栏顶线齐平', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final errors = <FlutterErrorDetails>[];
      final prevHandler = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = prevHandler);

      final clock = _ManualClock();
      final tabletStore = CoupleSpaceStore(
        initialMemberId: 'mem_tab',
        initialDeviceId: 'dev_tab_1',
        initialDisplayName: '我',
        initialDeviceName: '我的手机',
        initialFormFactor: DeviceFormFactor.phone,
        nowMsProvider: clock.call,
      );
      final customNameStore = CoupleSpaceStore(
        initialMemberId: 'mem_custom',
        initialDeviceId: 'dev_custom_1',
        initialDisplayName: '林晚',
        initialDeviceName: '客厅大屏 Pro',
        initialFormFactor: DeviceFormFactor.phone,
        nowMsProvider: clock.call,
      );
      addTearDown(() {
        tabletStore.dispose();
        customNameStore.dispose();
      });

      // 1) 平板形态自愈：出厂默认「我的手机」自动迁移为「我的平板」，绝不覆盖用户自定义名
      final migrated = await tabletStore.normalizeLocalDeviceFormFactor(
        actualFormFactor: DeviceFormFactor.tablet,
      );
      expect(migrated, isTrue);
      expect(tabletStore.space.me?.devices.single.deviceName, '我的平板');
      expect(
        tabletStore.space.me?.devices.single.formFactor,
        DeviceFormFactor.tablet,
      );
      expect(tabletStore.space.me?.devices.single.appVersion, '11.2.0');

      await customNameStore.normalizeLocalDeviceFormFactor(
        actualFormFactor: DeviceFormFactor.tablet,
      );
      expect(customNameStore.space.me?.devices.single.deviceName, '客厅大屏 Pro');
      expect(
        customNameStore.space.me?.devices.single.formFactor,
        DeviceFormFactor.tablet,
      );

      // 2) 进入待配对态并渲染 CoupleSpaceHubPage（1280×800）：无「我（我）」、显「我的平板」、双栏顶线齐平、点取消恢复单人态
      await tabletStore.createWaxPairingInvite(spaceName: '平板测试空间');
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: CoupleSpaceHubPage(
            store: tabletStore,
            theme: _makeTheme(),
            nowMsProvider: clock.call,
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      expect(find.textContaining('我（我）'), findsNothing);
      expect(find.textContaining('我(我)'), findsNothing);
      expect(find.textContaining('我的平板'), findsWidgets);
      expect(find.textContaining('平板 · v11.2.0'), findsWidgets);

      final leftTop = tester.getRect(find.byKey(const Key('split_left_pane_top')));
      final rightTop = tester.getRect(find.byKey(const Key('split_right_pane_top')));
      expect((leftTop.top - rightTop.top).abs(), lessThanOrEqualTo(2.0));

      final cancelBtn = find.byKey(const Key('cancel_pending_pairing_btn'));
      expect(cancelBtn, findsOneWidget);
      await tester.ensureVisible(cancelBtn);
      await tester.pump();
      await tester.tap(cancelBtn);
      await _pumpFrames(tester, 350);

      expect(tabletStore.space.pairingState, CouplePairingState.solo);
      expect(errors, isEmpty, reason: '截图 4 平板横屏不应产生任何 FlutterError: $errors');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    test('RT-15 Worker 蓝图合规校验：MemberBindingRegistryDO 绑定迁移全接线、410 墓碑拦截、2 人上限与单设备吊销', () {
      final workerFile = File(
        'server_blueprint${Platform.pathSeparator}cloudflare_worker${Platform.pathSeparator}src${Platform.pathSeparator}index.ts',
      );
      final wranglerFile = File(
        'server_blueprint${Platform.pathSeparator}cloudflare_worker${Platform.pathSeparator}wrangler.toml',
      );
      expect(workerFile.existsSync(), isTrue);
      expect(wranglerFile.existsSync(), isTrue);
      final src = workerFile.readAsStringSync();
      final wrangler = wranglerFile.readAsStringSync();

      // 1) wrangler.toml 生产与 dev 均已绑定并迁移 MemberBindingRegistryDO
      expect(wrangler, contains('name = "MEMBER_BINDINGS"'));
      expect(wrangler, contains('class_name = "MemberBindingRegistryDO"'));
      expect(wrangler, contains('new_sqlite_classes = ["MemberBindingRegistryDO"]'));

      // 2) /register-device 顶部强制检查解绑墓碑返回 410 SPACE_UNBOUND
      final regStart = src.indexOf("if (path === '/register-device'");
      expect(regStart, greaterThan(-1));
      final regSnippet = src.substring(regStart, regStart + 2200);
      expect(regSnippet, contains('buildSpaceUnboundResponse'));
      expect(src, contains("error: 'SPACE_UNBOUND'"));
      expect(src, contains("type: 'device_registered'"));

      // 3) 严格成员上限 <= 2（单偶制）+ 单设备吊销路由
      expect(src, contains('MAX_MEMBERS_PER_SPACE'));
      expect(src, contains('ALLOWED_DEVICE_REVOKE_KEYS'));
      expect(src, contains('DEVICE_REVOKED'));

      // 4) 配对房间 join 原子抢占 + MemberBindingRegistryDO 全链路接线 + 失败补偿 rollback-join
      final pairingIdx = src.indexOf('async function handlePairingRooms');
      expect(pairingIdx, greaterThan(-1));
      final joinIdx = src.indexOf("if (action === 'join')", pairingIdx);
      expect(joinIdx, greaterThan(-1));
      final pollIdx = src.indexOf("if (action === 'poll')", joinIdx);
      expect(pollIdx, greaterThan(joinIdx));
      final joinBlock = src.substring(joinIdx, pollIdx);
      expect(joinBlock, contains('https://internal/join'));
      expect(joinBlock, contains('https://internal/rollback-join'));
      expect(joinBlock, contains('https://internal/register-device'));
      expect(src, contains('env.MEMBER_BINDINGS'));
      expect(src, contains('export class MemberBindingRegistryDO'));
      expect(src, contains('x-wy-internal-auth'));
    });

    test('RT-16 空 ackMac 拒绝 + 冷启零明文态调原生 compute/verifyPairingReceiptMac 与 sealExclusiveBindingPartner', () async {
      final clock = _ManualClock();
      final alice = CoupleSpaceStore(
        initialMemberId: 'mem_alice_rt16',
        initialDeviceId: 'dev_alice_rt16',
        initialDisplayName: '林晚',
        nowMsProvider: clock.call,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'mem_bob_rt16',
        initialDeviceId: 'dev_bob_rt16',
        initialDisplayName: '陈屿',
        nowMsProvider: clock.call,
      );
      addTearDown(() {
        alice.dispose();
        bob.dispose();
      });

      final invite = await alice.createWaxPairingInvite(spaceName: '空MAC与冷启测试');
      await bob.acceptWaxPairingInvite(invite);
      final validReceipt = bob.buildPartnerPairingReceipt()!;

      // 1) 空 ackMac 必须被拒绝（彻底堵死 ackMac="" 跳过验签洞）
      final emptyMacReceipt = PartnerPairingReceipt(
        spaceId: validReceipt.spaceId,
        partnerMemberId: validReceipt.partnerMemberId,
        partnerDisplayName: validReceipt.partnerDisplayName,
        partnerDeviceId: validReceipt.partnerDeviceId,
        partnerDeviceName: validReceipt.partnerDeviceName,
        partnerFormFactor: validReceipt.partnerFormFactor,
        partnerPublicKeyB64: validReceipt.partnerPublicKeyB64,
        createdAtMs: validReceipt.createdAtMs,
        challengeCode: validReceipt.challengeCode,
        ackMac: '',
      );
      expect(
        () => alice.completePairingWithReceipt(emptyMacReceipt),
        _throwsLockCode(PairingExclusiveLockCode.challengeMismatch),
      );

      // 2) 模拟冷启动恢复（loadSpaceMasterKey 遵循零明文契约仅返 found/hasKey，不返 keyBase64）
      final pendingSnapshotJson = jsonEncode(alice.exportPersistenceSnapshot());
      final keyBySpace = <String, String>{
        invite.spaceId: invite.sharedSpaceKeyMaterial,
      };
      var verifyNativeCalls = 0;
      var computeNativeCalls = 0;
      var sealPartnerCalls = 0;

      const coldCh = MethodChannel('test/rt16_cold_zero_plain_ch');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(coldCh, (MethodCall call) async {
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'loadCoupleSpaceSnapshot':
                return <String, Object?>{
                  'exists': true,
                  'json': pendingSnapshotJson,
                };
              case 'loadSpaceMasterKey':
                final sid = args['spaceId'] as String? ?? '';
                final exists = keyBySpace.containsKey(sid);
                return <String, Object?>{
                  'found': exists,
                  'hasKey': exists,
                  'spaceId': sid,
                };
              case 'getExclusiveBindingLock':
                return <String, Object?>{'locked': false};
              case 'computePairingReceiptMac':
                computeNativeCalls += 1;
                final sid = args['spaceId'] as String? ?? '';
                final key = keyBySpace[sid] ?? '';
                final mac = SyncCryptoHelper.computePairingReceiptMac(
                  spaceKeyMaterial: key,
                  spaceId: sid,
                  challengeCode: args['challengeCode'] as String? ?? '',
                  partnerMemberId: args['partnerMemberId'] as String? ?? '',
                  partnerPublicKeyB64:
                      args['partnerPublicKeyB64'] as String? ?? '',
                );
                return <String, Object?>{'ok': true, 'ackMac': mac};
              case 'verifyPairingReceiptMac':
                verifyNativeCalls += 1;
                final sid = args['spaceId'] as String? ?? '';
                final key = keyBySpace[sid] ?? '';
                final ok = SyncCryptoHelper.verifyPairingReceiptMac(
                  spaceKeyMaterial: key,
                  spaceId: sid,
                  challengeCode: args['challengeCode'] as String? ?? '',
                  partnerMemberId: args['partnerMemberId'] as String? ?? '',
                  partnerPublicKeyB64:
                      args['partnerPublicKeyB64'] as String? ?? '',
                  actualMac: args['ackMac'] as String? ?? '',
                );
                return <String, Object?>{'ok': true, 'verified': ok};
              case 'sealExclusiveBindingPartner':
                sealPartnerCalls += 1;
                final sid = args['spaceId'] as String? ?? '';
                final key = keyBySpace[sid] ?? '';
                final fp = SyncCryptoHelper.digestHex(
                  'fp:$sid:$key',
                ).substring(0, 16);
                return <String, Object?>{
                  'ok': true,
                  'spaceKeyFingerprint': fp,
                };
              default:
                return null;
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(coldCh, null);
      });

      final coldAlice = CoupleSpaceStore(
        initialMemberId: 'mem_alice_rt16',
        initialDeviceId: 'dev_alice_rt16',
        syncChannel: coldCh,
        nowMsProvider: clock.call,
      );
      addTearDown(coldAlice.dispose);
      expect(await coldAlice.load(), isTrue);
      expect(coldAlice.hasActiveSpaceKey, isTrue);

      // 冷启零明文态下同步 completePairingWithReceipt 严格 Fail-Closed，绝不放行篡改 MAC
      expect(
        () => coldAlice.completePairingWithReceipt(validReceipt),
        _throwsLockCode(PairingExclusiveLockCode.challengeMismatch),
      );

      // 冷启零明文态下异步 completePairingWithReceiptAsync 走原生验签并封存硬件排他锁
      final emblems = await coldAlice.completePairingWithReceiptAsync(
        validReceipt,
      );
      expect(emblems.length, 4);
      expect(verifyNativeCalls, 1);
      expect(sealPartnerCalls, 1);
      expect(coldAlice.isPaired, isTrue);
      expect(
        coldAlice.space.spaceKeyFingerprint,
        equals(bob.space.spaceKeyFingerprint),
      );

      // 冷启零明文态下异步 buildPartnerPairingReceiptAsync 亦走原生 computePairingReceiptMac
      final coldBobSnap = jsonEncode(bob.exportPersistenceSnapshot());
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(coldCh, (MethodCall call) async {
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            if (call.method == 'loadCoupleSpaceSnapshot') {
              return <String, Object?>{'exists': true, 'json': coldBobSnap};
            }
            if (call.method == 'loadSpaceMasterKey') {
              return <String, Object?>{'found': true, 'hasKey': true};
            }
            if (call.method == 'getExclusiveBindingLock') {
              return <String, Object?>{'locked': false};
            }
            if (call.method == 'computePairingReceiptMac') {
              computeNativeCalls += 1;
              final sid = args['spaceId'] as String? ?? '';
              return <String, Object?>{
                'ok': true,
                'ackMac': SyncCryptoHelper.computePairingReceiptMac(
                  spaceKeyMaterial: keyBySpace[sid] ?? '',
                  spaceId: sid,
                  challengeCode: args['challengeCode'] as String? ?? '',
                  partnerMemberId: args['partnerMemberId'] as String? ?? '',
                  partnerPublicKeyB64:
                      args['partnerPublicKeyB64'] as String? ?? '',
                ),
              };
            }
            return null;
          });
      final coldBob = CoupleSpaceStore(
        initialMemberId: 'mem_bob_rt16',
        initialDeviceId: 'dev_bob_rt16',
        syncChannel: coldCh,
        nowMsProvider: clock.call,
      );
      addTearDown(coldBob.dispose);
      await coldBob.load();
      final asyncReceipt = await coldBob.buildPartnerPairingReceiptAsync();
      expect(asyncReceipt, isNotNull);
      expect(asyncReceipt!.ackMac, equals(validReceipt.ackMac));
      expect(computeNativeCalls, 1);
    });

    test('RT-17 并发配对互斥锁不击穿 1v1 排他锁：在途建邀挂起期并发双开/双扫一律被拒', () async {
      final clock = _ManualClock();
      final gate = Completer<String>();
      const raceCh = MethodChannel('test/rt17_pairing_mutex_ch');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(raceCh, (MethodCall call) async {
            if (call.method == 'generateKeyPair') {
              final pk = await gate.future;
              return <String, Object?>{'publicKeyB64': pk};
            }
            if (call.method == 'storeSpaceMasterKey') {
              return <String, Object?>{'ok': true};
            }
            if (call.method == 'queryLocalLanAddress') {
              return <String, Object?>{'ok': true, 'host': '192.168.1.20', 'port': 41300};
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(raceCh, null);
      });

      final alice = CoupleSpaceStore(
        initialMemberId: 'mem_alice_rt17',
        initialDeviceId: 'dev_alice_rt17',
        syncChannel: raceCh,
        nowMsProvider: clock.call,
      );
      addTearDown(alice.dispose);

      // 发起第一次建邀并在原生公钥获取处挂起
      final firstFuture = alice.createWaxPairingInvite(spaceName: '首邀');
      await Future<void>.delayed(Duration.zero);

      // 并发二次建邀必须被互斥锁拦截
      await expectLater(
        () => alice.createWaxPairingInvite(spaceName: '并发抢占'),
        _throwsLockCode(PairingExclusiveLockCode.pairingPendingLocked),
      );

      gate.complete('pk_alice_rt17_valid');
      final firstInvite = await firstFuture;
      expect(alice.space.spaceId, firstInvite.spaceId);
      expect(alice.space.pairingState, CouplePairingState.pairingPending);
    });

    test('RT-18 多设备吊销全链路防穿透：被吊销设备自断清密、禁高 HLC 复活、强拦业务 SyncOp、且 revokeMyDevice 释放 5 设备槽位', () async {
      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
      });

      // 1) 林晚授权第 2 台设备（平板）加入
      final devAuth = await pair.alice.createSameAccountDeviceAuthPayload();
      expect(devAuth, isNotNull);
      final tablet = CoupleSpaceStore(
        initialMemberId: 'mem_temp_tablet',
        initialDeviceId: 'dev_alice_tablet_rt18',
        nowMsProvider: clock.call,
      );
      addTearDown(tablet.dispose);
      await tablet.joinAsMyAdditionalDevice(
        devAuth!,
        deviceName: '林晚的平板',
        formFactor: DeviceFormFactor.tablet,
      );
      final tTablet = pair.hub.attachDevice(deviceId: tablet.myDeviceId);
      await tablet.connectTransport(tTablet);
      await tablet.syncNow();
      await pair.alice.syncNow();
      await pair.bob.syncNow();
      expect(
        pair.alice.space.me!.devices.any((d) => d.deviceId == 'dev_alice_tablet_rt18'),
        isTrue,
      );

      // 2) 满 5 设备后无法继续签发，调 revokeMyDevice 立即释放槽位
      for (var i = 3; i <= CoupleMember.maxDevicesPerMember; i++) {
        pair.alice.addMyAdditionalDevice(
          deviceId: 'dev_alice_pad_$i',
          deviceName: '备用机 $i',
          formFactor: DeviceFormFactor.phone,
        );
      }
      await expectLater(
        () => pair.alice.createSameAccountDeviceAuthPayload(),
        _throwsLockCode(PairingExclusiveLockCode.deviceLimitReached),
      );

      final revoked = await pair.alice.revokeMyDevice(
        'dev_alice_tablet_rt18',
        reason: 'lost_device',
      );
      expect(revoked, isTrue);
      expect(pair.alice.space.me!.devices.length, 4);
      final nextAuth = await pair.alice.createSameAccountDeviceAuthPayload();
      expect(nextAuth, isNotNull);

      // 3) 同步吊销指令到伴侣端与失窃平板：失窃平板必须立即自断、清密并回落 solo！
      await pair.alice.syncNow();
      await pair.bob.syncNow();
      await tablet.syncNow();
      expect(tablet.isPaired, isFalse);
      expect(tablet.pairingState, CouplePairingState.solo);
      expect(tablet.hasActiveSpaceKey, isFalse);
      expect(
        pair.bob.space.partner!.devices.any(
          (d) => d.deviceId == 'dev_alice_tablet_rt18',
        ),
        isFalse,
      );

      // 4) 失窃平板尝试拨快本地时钟发送更高 HLC 的 deviceAnnounce 企图复活 + 发送恶意 photoUpsert 篡改图库
      clock.advance(const Duration(minutes: 10));
      final futureMs = clock.nowMs;
      final evilAnnounce = SyncOp(
        opId: 'op_evil_resurrect_01',
        spaceId: pair.alice.space.spaceId,
        authorMemberId: pair.alice.myMemberId,
        deviceId: 'dev_alice_tablet_rt18',
        hlc: HlcTimestamp(
          physicalMs: futureMs,
          logicalCounter: 99,
          deviceId: 'dev_alice_tablet_rt18',
        ),
        type: SyncOpType.deviceAnnounce,
        entityId: 'dev_alice_tablet_rt18',
        payload: <String, Object?>{
          'memberId': pair.alice.myMemberId,
          'deviceId': 'dev_alice_tablet_rt18',
          'deviceName': '复活的失窃平板',
          'formFactor': 'tablet',
          'authNonce': 'forged_resurrect_nonce',
        },
      );
      final evilPhotoOp = SyncOp(
        opId: 'op_evil_photo_tamper_01',
        spaceId: pair.alice.space.spaceId,
        authorMemberId: pair.alice.myMemberId,
        deviceId: 'dev_alice_tablet_rt18',
        hlc: HlcTimestamp(
          physicalMs: futureMs + 10,
          logicalCounter: 1,
          deviceId: 'dev_alice_tablet_rt18',
        ),
        type: SyncOpType.photoUpsert,
        entityId: 'photo_stolen_tamper',
        payload: const <String, Object?>{
          'albumId': 'alb_1',
          'caption': '恶意注入照片',
        },
      );
      final evilEnv = SyncCryptoHelper.sealOps(
        envelopeId: 'env_stolen_tablet_attack',
        spaceId: pair.alice.space.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: 'dev_alice_tablet_rt18',
        keyVersion: 1,
        spaceKeyMaterial: pair.invite.sharedSpaceKeyMaterial,
        ops: <SyncOp>[evilAnnounce, evilPhotoOp],
        sentAtMs: futureMs,
      );
      final rogueTransport = pair.hub.attachDevice(
        deviceId: 'dev_alice_tablet_rt18',
      );
      await rogueTransport.connect(
        SyncTransportConfig(
          spaceId: pair.alice.space.spaceId,
          memberId: pair.alice.myMemberId,
          deviceId: 'dev_alice_tablet_rt18',
        ),
      );
      await rogueTransport.pushEnvelopes(<SyncEnvelopeV1>[evilEnv]);
      await pair.alice.syncNow();
      await pair.bob.syncNow();

      // 主设备与伴侣端均拦截复活且图库零篡改
      expect(
        pair.alice.space.me!.devices.any(
          (d) => d.deviceId == 'dev_alice_tablet_rt18',
        ),
        isFalse,
      );
      expect(
        pair.bob.space.partner!.devices.any(
          (d) => d.deviceId == 'dev_alice_tablet_rt18',
        ),
        isFalse,
      );
      expect(
        pair.alice.mergeEngine.photos.containsKey('photo_stolen_tamper'),
        isFalse,
      );
      expect(
        pair.bob.mergeEngine.photos.containsKey('photo_stolen_tamper'),
        isFalse,
      );
    });

    test('RT-19 快照同 spaceId 顶包/降级拦截 + 未验签 410 不拆散且保留主密钥', () async {
      final clock = _ManualClock();
      final pair = await _createPairedCouple(clock);
      addTearDown(() {
        pair.alice.dispose();
        pair.bob.dispose();
      });

      // 1) 同 spaceId 替换 partner 或降级为 solo 的快照必须抛 alreadyPaired
      final snap = pair.alice.exportPersistenceSnapshot();
      final spaceMap = Map<String, dynamic>.from(snap['space'] as Map);
      final soloDowngradeSnap = Map<String, dynamic>.from(snap)
        ..['space'] = (Map<String, dynamic>.from(spaceMap)
          ..['pairingState'] = CouplePairingState.solo.storageValue);
      expect(
        () => pair.alice.importPersistenceSnapshot(soloDowngradeSnap),
        _throwsLockCode(PairingExclusiveLockCode.alreadyPaired),
      );

      final swappedPartnerSnap = Map<String, dynamic>.from(snap)
        ..['space'] = (Map<String, dynamic>.from(spaceMap)
          ..['members'] = <Object?>[
            (spaceMap['members'] as List).first,
            <String, Object?>{
              'memberId': 'mem_imposter_swap',
              'role': 'partner',
              'displayName': '顶包伴侣',
              'identityPublicKeyB64': 'pk_imposter',
            },
          ]);
      expect(
        () => pair.alice.importPersistenceSnapshot(swappedPartnerSnap),
        _throwsLockCode(PairingExclusiveLockCode.alreadyPaired),
      );

      // 2) 未验签 410 信号绝不拆散空间也不销毁主密钥，直到人工确认 confirmPendingUnverifiedUnbind
      pair.hub.markSpaceUnbound(
        spaceId: pair.alice.space.spaceId,
        initiatorMemberId: pair.bob.myMemberId,
        unboundAtMs: clock.nowMs,
        broadcastToOnlinePeers: true,
        verifiedCryptographically: false,
      );
      await pair.alice.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(pair.alice.isPaired, isTrue);
      expect(pair.alice.hasActiveSpaceKey, isTrue);
      expect(pair.alice.unverifiedRemoteUnbindSignal, isNotNull);
      expect(pair.alice.syncStatus, CoupleSyncStatus.attentionNeeded);

      final confirmed = await pair.alice.confirmPendingUnverifiedUnbind();
      expect(confirmed, isTrue);
      expect(pair.alice.isPaired, isFalse);
      expect(pair.alice.pairingState, CouplePairingState.unboundLocalCopy);
    });
  });
}
