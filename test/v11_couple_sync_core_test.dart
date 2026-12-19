import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_merge_engine.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'helpers/mock_sync_transport.dart';

/// 可控测试虚拟时钟。
class _FakeClock {
  _FakeClock(this.nowMs);
  int nowMs;

  int call() => nowMs;
  void advance(int deltaMs) => nowMs += deltaMs;
}

/// 快速构造已配对并接入同一 [MockSyncRelayHub] 的双机沙箱（Alice 手机 + Bob 平板）。
Future<
  ({
    MockSyncRelayHub hub,
    CoupleSpaceStore alice,
    CoupleSpaceStore bob,
    MockDualDeviceTransport aliceTransport,
    MockDualDeviceTransport bobTransport,
    _FakeClock clock,
  })
>
_createPairedDualDevices({
  int startMs = 1760000000000,
  bool autoBroadcastRealtime = true,
}) async {
  final clock = _FakeClock(startMs);
  final hub = MockSyncRelayHub(nowMsProvider: clock.call);

  final alice = CoupleSpaceStore(
    initialMemberId: 'member_alice',
    initialDeviceId: 'dev_alice_phone',
    initialDisplayName: '林晚',
    initialDeviceName: '林晚的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: clock.call,
  );
  final bob = CoupleSpaceStore(
    initialMemberId: 'member_bob',
    initialDeviceId: 'dev_bob_tablet',
    initialDisplayName: '周序',
    initialDeviceName: '周序的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: clock.call,
  );

  final invite = await alice.createWaxPairingInvite(
    spaceName: '海风与胶片',
    customSpaceId: 'space_sea_film',
  );
  final bobEmblems = await bob.acceptWaxPairingInvite(
    invite,
    myDisplayName: '周序',
  );
  final aliceEmblems = alice.completePairingWithPartner(
    partnerMemberId: bob.myMemberId,
    partnerDisplayName: '周序',
    partnerDeviceId: bob.myDeviceId,
    partnerPublicKeyB64: bob.myPublicKeyB64,
    partnerDeviceName: '周序的平板',
    partnerFormFactor: DeviceFormFactor.tablet,
  );

  expect(aliceEmblems, equals(bobEmblems));

  final aliceTransport = hub.attachDevice(
    deviceId: alice.myDeviceId,
    autoBroadcastRealtime: autoBroadcastRealtime,
  );
  final bobTransport = hub.attachDevice(
    deviceId: bob.myDeviceId,
    autoBroadcastRealtime: autoBroadcastRealtime,
  );

  await alice.connectTransport(aliceTransport);
  await bob.connectTransport(bobTransport);

  return (
    hub: hub,
    alice: alice,
    bob: bob,
    aliceTransport: aliceTransport,
    bobTransport: bobTransport,
    clock: clock,
  );
}

class _PausedPullTransport extends MockDualDeviceTransport {
  _PausedPullTransport({required super.hub, required super.deviceId});

  final pullStarted = Completer<void>();
  final pullResult = Completer<SyncPullResult>();
  bool pauseNextPull = false;

  @override
  Future<SyncPullResult> pullEnvelopes({String? sinceCursor, int limit = 100}) {
    if (!pauseNextPull) {
      return super.pullEnvelopes(sinceCursor: sinceCursor, limit: limit);
    }
    pauseNextPull = false;
    pullStarted.complete();
    return pullResult.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('replacing a transport ignores a late pull cursor', () async {
    final env = await _createPairedDualDevices();
    final oldTransport = _PausedPullTransport(
      hub: env.hub,
      deviceId: env.alice.myDeviceId,
    );
    await env.alice.connectTransport(oldTransport);
    oldTransport.pauseNextPull = true;
    final sync = env.alice.syncNow();
    await oldTransport.pullStarted.future;
    final replacement = MockDualDeviceTransport(
      hub: env.hub,
      deviceId: env.alice.myDeviceId,
    );
    await env.alice.connectTransport(replacement);
    oldTransport.pullResult.complete(SyncPullResult.empty(nextCursor: 'stale'));
    expect((await sync).skippedReason, 'sync_context_changed');
    expect(
      (env.alice.exportPersistenceSnapshot()['lastPullCursorsByTransport']
              as Map?)
          ?.values,
      isNot(contains('stale')),
    );
    env.alice.dispose();
    env.bob.dispose();
  });

  group('1. 单人未配对 0 外联休眠与原生降级', () {
    test('未配对态严格维持 soloOffline 且 0 字节外联、0 次触网调用', () async {
      final clock = _FakeClock(1760000000000);
      final hub = MockSyncRelayHub(nowMsProvider: clock.call);
      final store = CoupleSpaceStore(
        initialMemberId: 'solo_user',
        initialDeviceId: 'solo_phone',
        nowMsProvider: clock.call,
      );
      final transport = hub.attachDevice(deviceId: store.myDeviceId);

      expect(store.isPaired, isFalse);
      expect(store.isSoloOffline, isTrue);
      expect(store.syncStatus, CoupleSyncStatus.soloOffline);
      expect(store.trafficAudit.totalBytes, 0);
      expect(store.trafficAudit.soloModeZeroByteGuaranteed, isTrue);

      // 尝试连接传输通道、发起同步、同屏广播与常规业务写入，必须全部物理 0 外联。
      final connected = await store.connectTransport(transport);
      expect(connected, isFalse);

      final syncRes = await store.syncNow();
      expect(syncRes.executed, isFalse);
      expect(syncRes.skippedReason, 'solo_offline_zero_network');

      await store.addPhoto(
        photoId: 'p_solo_1',
        albumId: 'alb_solo',
        caption: '一个人的日落',
      );
      await store.toggleDualHeart(photoId: 'p_solo_1', liked: true);
      final coViewSent = await store.broadcastCoViewState(
        sessionId: 'cv_solo',
        activeAlbumId: 'alb_solo',
        activePhotoId: 'p_solo_1',
      );
      expect(coViewSent, isFalse);

      expect(transport.connectCallCount, 0);
      expect(transport.pushCallCount, 0);
      expect(transport.pullCallCount, 0);
      expect(transport.coViewCallCount, 0);
      expect(hub.observedEnvelopes, isEmpty);
      expect(store.trafficAudit.totalBytes, 0);
      expect(store.trafficAudit.soloModeZeroByteGuaranteed, isTrue);

      // 无原生宿主插件环境下探测能力必须平滑纯内存降级不抛异常。
      final caps = await store.queryNativeSyncCapabilities();
      expect(caps['fallbackMode'], 'pure_memory');
      expect(store.nativeChannelAvailable, isFalse);

      await transport.dispose();
      store.dispose();
    });
  });

  group('2. 火漆配对 / 4枚安全纹章验真 / 多设备绑定 / 体面解绑保留完整副本', () {
    test('配对、过期拒绝、成员上限2人、MITM纹章失配、添加平板设备与解绑保留副本', () async {
      final clock = _FakeClock(1760000000000);
      final alice = CoupleSpaceStore(
        initialMemberId: 'm_alice',
        initialDeviceId: 'd_alice_phone',
        initialDisplayName: '林晚',
        nowMsProvider: clock.call,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'm_bob',
        initialDeviceId: 'd_bob_phone',
        initialDisplayName: '周序',
        nowMsProvider: clock.call,
      );

      // 过期火漆邀请必须拒绝。
      final shortInvite = await alice.createWaxPairingInvite(ttlMs: 5000);
      clock.advance(6000);
      await expectLater(
        () => bob.acceptWaxPairingInvite(shortInvite),
        throwsStateError,
      );

      // 重新生成有效邀请完成双人配对。
      final invite = await alice.createWaxPairingInvite(spaceName: '四季相册');
      final bobEmblems = await bob.acceptWaxPairingInvite(invite);
      final aliceEmblems = alice.completePairingWithPartner(
        partnerMemberId: bob.myMemberId,
        partnerDisplayName: '周序',
        partnerDeviceId: bob.myDeviceId,
        partnerPublicKeyB64: bob.myPublicKeyB64,
      );

      expect(aliceEmblems.length, 4);
      expect(bobEmblems.length, 4);
      expect(
        aliceEmblems.map((e) => e.code).toList(),
        equals(bobEmblems.map((e) => e.code).toList()),
      );

      // 中间人篡改一方公钥时，4 枚安全纹章必须发生变化。
      final mitmEmblems = SyncCryptoHelper.deriveSafetyEmblems(
        spaceId: alice.space.spaceId,
        publicKeyA: alice.myPublicKeyB64,
        publicKeyB: 'FAKE_MITM_PUBLIC_KEY_ATTACKER',
      );
      expect(
        mitmEmblems.map((e) => e.code).toList(),
        isNot(equals(aliceEmblems.map((e) => e.code).toList())),
      );

      // 纹章验真失败进入 attentionNeeded，核对一致后通过验真。
      expect(
        alice.verifySafetyEmblems(const <String>['bad', 'bad', 'bad', 'bad']),
        isFalse,
      );
      expect(alice.syncStatus, CoupleSyncStatus.attentionNeeded);
      expect(
        alice.verifySafetyEmblems(aliceEmblems.map((e) => e.code).toList()),
        isTrue,
      );
      expect(alice.space.safetyVerified, isTrue);

      // 强制最多 2 位成员约束：拒绝加入第 3 位成员。
      expect(
        () => alice.completePairingWithPartner(
          partnerMemberId: 'm_charlie_intruder',
          partnerDisplayName: '路人丙',
          partnerDeviceId: 'd_charlie',
          partnerPublicKeyB64: 'pk_charlie',
        ),
        throwsStateError,
      );

      // 同一成员添加第二台设备（平板）不占用第 2 成员名额。
      final pad = alice.addMyAdditionalDevice(
        deviceName: '林晚的平板',
        formFactor: DeviceFormFactor.tablet,
      );
      expect(pad.formFactor, DeviceFormFactor.tablet);
      expect(alice.space.members.length, 2);
      expect(alice.space.me!.devices.length, 2);
      expect(alice.space.deviceCount, 3);

      // 写入照片、日记、批注与百事志后执行体面解绑，确认完整副本 100% 留存且恢复 0 外联。
      await alice.addPhoto(
        photoId: 'p_keep_1',
        albumId: 'alb_1',
        caption: '一起看过的晚霞',
      );
      await alice.appendExchangeDiary(
        photoId: 'p_keep_1',
        text: '这天海风很温柔',
      );
      await alice.upsertPinNote(
        noteId: 'pin_1',
        photoId: 'p_keep_1',
        normalizedX: 0.25,
        normalizedY: 0.75,
        text: '角落里的小灯塔',
      );
      await alice.upsertBucketPerspective(
        bucketItemId: 'bucket_001',
        note: '一起看一次海边日落',
      );

      // CoupleSpace 序列化不得泄露任何明文密钥材料。
      final spaceJson = jsonEncode(alice.space.toJson());
      expect(spaceJson.contains(invite.sharedSpaceKeyMaterial), isFalse);

      await alice.gracefulUnbind(keepCompleteLocalCopy: true);
      expect(alice.pairingState, CouplePairingState.unboundLocalCopy);
      expect(alice.syncStatus, CoupleSyncStatus.soloOffline);
      expect(alice.isPaired, isFalse);
      expect(alice.space.members.length, 1);
      expect(alice.mergeEngine.photos.containsKey('p_keep_1'), isTrue);
      expect(alice.mergeEngine.diaryEntriesForPhoto('p_keep_1').length, 1);
      expect(alice.mergeEngine.pinNotesForPhoto('p_keep_1').length, 1);
      expect(alice.mergeEngine.bucketRecords.containsKey('bucket_001'), isTrue);

      alice.dispose();
      bob.dispose();
    });
  });

  group('3. 安全红线：Vault 硬隔离、路径穿越拦截、零明文密文审计与三层空间/惊喜盲盒', () {
    test('SyncSecurityGuard 硬拦截各类暗室与路径穿越变形攻击', () {
      const hlc = HlcTimestamp(
        physicalMs: 1760000001000,
        logicalCounter: 1,
        deviceId: 'dev_evil',
      );
      final maliciousPayloads = <Map<String, Object?>>[
        <String, Object?>{'path': 'vault/secret.jpg'},
        <String, Object?>{'assetPath': 'user_vault/a.jpg'},
        <String, Object?>{'file': 'photo_123.wyvm'},
        <String, Object?>{'file': 'PHOTO.WYVM'},
        <String, Object?>{'encoded': '%76ault/photo.jpg'},
        <String, Object?>{'doubleEncoded': '%2576ault/secret.png'},
        <String, Object?>{'unicodeEscape': r'\u0076ault/secret.jpg'},
        <String, Object?>{'jsonSlashEscape': r'/data\/user\/0\/com.withyou/a.jpg'},
        <String, Object?>{'decoyVault': 'decoy_vault/hidden.jpg'},
        <String, Object?>{'vaultHeader': 'vault_header_meta'},
        <String, Object?>{'vaultVoiceTmp': 'vault_voice_tmp/a.m4a'},
        <String, Object?>{'traversal': '../shared/a.jpg'},
        <String, Object?>{'winTraversal': r'foo\..\..\bar'},
        <String, Object?>{'urlTraversal': '%2e%2e/vault_state.json'},
        <String, Object?>{'nullByte': 'clean.jpg\u0000.wyvm'},
        <String, Object?>{'absLinux': '/data/data/com.withyou/files/a.jpg'},
        <String, Object?>{'absWin': r'C:\Users\secret.jpg'},
        <String, Object?>{
          'nested': <String, Object?>{
            'items': <Object?>[
              <String, Object?>{'deepKey': 'hidden_private_vault_item'},
            ],
          },
        },
        <String, Object?>{'vault_key': 'anything'},
      ];

      final engine = CoupleSyncMergeEngine();
      for (var i = 0; i < maliciousPayloads.length; i++) {
        final op = SyncOp(
          opId: 'evil_op_$i',
          spaceId: 'spc_1',
          authorMemberId: 'm1',
          deviceId: 'd1',
          hlc: hlc,
          type: SyncOpType.photoUpsert,
          entityId: 'photo_$i',
          payload: maliciousPayloads[i],
        );
        expect(
          () => SyncSecurityGuard.assertSafeOp(op),
          throwsA(isA<SyncSecurityViolationException>()),
          reason: '恶意载荷 #$i 未被拦下: ${maliciousPayloads[i]}',
        );
        expect(
          () => engine.applyOp(op),
          throwsA(isA<SyncSecurityViolationException>()),
        );
      }

      // 未知透传字段中隐藏暗室线索同样必须硬拦截。
      final unknownVaultOp = SyncOp(
        opId: 'evil_unknown',
        spaceId: 'spc_1',
        authorMemberId: 'm1',
        deviceId: 'd1',
        hlc: hlc,
        type: SyncOpType.photoUpsert,
        entityId: 'ok_id',
        unknownFields: const <String, Object?>{'extPath': 'vault/001.wyvm'},
      );
      expect(
        () => SyncSecurityGuard.assertSafeOp(unknownVaultOp),
        throwsA(isA<SyncSecurityViolationException>()),
      );
      expect(engine.photos, isEmpty);
    });

    test('个人私享层与未揭晓惊喜盲盒绝不泄露给伴侣，揭晓后完整同步且中继全程零明文', () async {
      final env = await _createPairedDualDevices();
      final alice = env.alice;
      final bob = env.bob;

      // 1. 个人私享层照片绝不下发伴侣。
      await alice.addPhoto(
        photoId: 'p_personal_secret',
        albumId: 'alb_personal',
        caption: 'MY_PRIVATE_DIARY_SECRET_TEXT',
        layerOverride: SpaceIsolationLayer.personal,
      );

      // 2. 惊喜盲盒筹备草稿：揭晓前伴侣端不可见。
      await alice.configureAlbumCollab(
        albumId: 'alb_surprise_bday',
        title: '周序生日惊喜盒',
        mode: AlbumCollabMode.surpriseBox,
        layer: SpaceIsolationLayer.surpriseDraft,
        surpriseTeaserTitle: '生日当晚再拆开哦',
      );
      await alice.addPhoto(
        photoId: 'p_surprise_gift_1',
        albumId: 'alb_surprise_bday',
        caption: 'SURPRISE_CAKE_SECRET_999',
      );
      await alice.syncNow();
      await bob.syncNow();

      expect(bob.mergeEngine.photos.containsKey('p_personal_secret'), isFalse);
      expect(bob.mergeEngine.photos.containsKey('p_surprise_gift_1'), isFalse);

      // 3. 一键揭晓惊喜盲盒 -> 伴侣立即可见，但个人私享依然保密！
      await alice.revealSurpriseAlbum('alb_surprise_bday');
      await alice.syncNow();
      await bob.syncNow();

      expect(bob.mergeEngine.photos.containsKey('p_surprise_gift_1'), isTrue);
      expect(
        bob.mergeEngine.photos['p_surprise_gift_1']!.caption,
        'SURPRISE_CAKE_SECRET_999',
      );
      expect(
        bob.mergeEngine.albums['alb_surprise_bday']!.isSurpriseRevealed,
        isTrue,
      );
      expect(bob.mergeEngine.photos.containsKey('p_personal_secret'), isFalse);

      // 4. 红队零明文验证：中继层记录的所有信封绝对不含业务明文。
      expect(env.hub.observedEnvelopes, isNotEmpty);
      for (final envelope in env.hub.observedEnvelopes) {
        expect(
          SyncSecurityGuard.isEnvelopeOpaque(
            envelope,
            forbiddenPlaintexts: const <String>[
              'SURPRISE_CAKE_SECRET_999',
              'MY_PRIVATE_DIARY_SECRET_TEXT',
              '周序生日惊喜盒',
            ],
          ),
          isTrue,
        );
      }

      // 5. 篡改密文任意字节必须验签失败抛 SyncEnvelopeAuthException。
      final sampleEnv = env.hub.observedEnvelopes.first;
      final rawCipher = Uint8List.fromList(
        base64Url.decode(sampleEnv.ciphertextB64),
      );
      rawCipher[0] ^= 0x01;
      final tampered = sampleEnv.copyWith(
        ciphertextB64: base64UrlEncode(rawCipher),
      );
      expect(
        () => SyncCryptoHelper.openOps(
          envelope: tampered,
          spaceKeyMaterial: 'any_key',
        ),
        throwsA(isA<SyncEnvelopeAuthException>()),
      );

      // 6. 篡改信封外层 senderMemberId 但保留原 aadB64 必须因 AAD 绑定校验失败被拒绝！
      final spoofedMeta = SyncEnvelopeV1(
        envelopeId: sampleEnv.envelopeId,
        spaceId: sampleEnv.spaceId,
        senderMemberId: 'spoofed_member',
        senderDeviceId: sampleEnv.senderDeviceId,
        keyVersion: sampleEnv.keyVersion,
        sentAtMs: sampleEnv.sentAtMs,
        nonceB64: sampleEnv.nonceB64,
        ciphertextB64: sampleEnv.ciphertextB64,
        aadB64: sampleEnv.aadB64,
        authTagB64: sampleEnv.authTagB64,
        opCount: sampleEnv.opCount,
        contentDigest: sampleEnv.contentDigest,
      );
      expect(
        () => SyncCryptoHelper.openOps(
          envelope: spoofedMeta,
          spaceKeyMaterial: 'any_key',
        ),
        throwsA(isA<SyncEnvelopeAuthException>()),
      );

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      alice.dispose();
      bob.dispose();
    });
  });

  group('4. 100+ 组并发冲突、断网重连、乱序重投双机确定性收敛压测', () {
    test('双机 130+ 组并发冲突 + 中途断网 + 乱序重复重投后 100% 比特级收敛', () async {
      final env = await _createPairedDualDevices(autoBroadcastRealtime: false);
      final alice = env.alice;
      final bob = env.bob;
      final hub = env.hub;
      final clock = env.clock;

      await alice.configureAlbumCollab(
        albumId: 'alb_trip',
        title: '济州岛秋日',
        mode: AlbumCollabMode.equal,
      );
      await alice.syncNow();
      await bob.syncNow();

      // 模拟双机同时离线断网，各自独立执行 130+ 组并发冲突操作！
      hub.setDeviceOffline(alice.myDeviceId, true);
      hub.setDeviceOffline(bob.myDeviceId, true);

      // A. 15 组同 sha256 跨机导入编年合册去重冲突（不同 photoId、相同 sha256）。
      for (var i = 0; i < 15; i++) {
        clock.advance(50);
        final sha = 'sha256_shared_photo_${i.toString().padLeft(3, '0')}';
        await alice.addPhoto(
          photoId: 'p_alice_dup_$i',
          albumId: 'alb_trip',
          sha256: sha,
          caption: '林晚的配文#$i',
          location: '涯月邑',
          takenAtMs: 1759000000000 + i * 1000,
        );
        clock.advance(30);
        await bob.addPhoto(
          photoId: 'p_bob_dup_$i',
          albumId: 'alb_trip',
          sha256: sha,
          caption: '周序的配文#$i',
          weatherTag: '晴朗',
          takenAtMs: 1759000000000 + i * 1000 + 500,
        );
      }

      // B. 25 组独立照片并发编辑字段、双心、交换日记、语音留声与回执、微光批注。
      for (var i = 0; i < 25; i++) {
        final pid = 'p_shared_$i';
        clock.advance(40);
        await alice.addPhoto(
          photoId: pid,
          albumId: 'alb_trip',
          sha256: 'sha_unique_$i',
          caption: '初始配文$i',
        );
        clock.advance(20);
        await bob.updatePhotoField(
          photoId: pid,
          field: 'caption',
          value: '周序改写的配文$i',
        );
        clock.advance(10);
        await alice.updatePhotoField(
          photoId: pid,
          field: 'location',
          value: '海边咖啡馆$i',
        );
        await alice.toggleDualHeart(photoId: pid, liked: true);
        await bob.toggleDualHeart(photoId: pid, liked: true);

        final diaA = await alice.appendExchangeDiary(
          photoId: pid,
          entryId: 'dia_a_$i',
          text: '林晚的悄悄话$i',
        );
        await bob.appendExchangeDiary(
          photoId: pid,
          entryId: 'dia_b_$i',
          text: '周序的回信$i',
          voiceBlobHash: 'voice_blob_$i',
          voiceDurationMs: 12000,
          waveformBars: const <double>[0.2, 0.6, 0.9, 0.4],
        );
        // 乱序回执：在收到对方日记前先发回执！
        await bob.acknowledgeDiaryReceipt(
          entryId: diaA.canonicalEntityId,
          isListened: false,
        );
        await alice.acknowledgeDiaryReceipt(
          entryId: 'dia_b_$i',
          isListened: true,
        );

        await alice.upsertPinNote(
          noteId: 'pin_a_$i',
          photoId: pid,
          normalizedX: 0.1 + (i % 8) * 0.1,
          normalizedY: 0.2 + (i % 7) * 0.1,
          text: '看这里的光影$i',
        );
        await bob.upsertPinNote(
          noteId: 'pin_b_$i',
          photoId: pid,
          normalizedX: 0.85,
          normalizedY: 0.15,
          text: '抓拍瞬间$i',
        );
      }

      // C. 20 组 100 件恋爱小事双视角并发写入（双方感言均必须完整保留）。
      for (var i = 0; i < 20; i++) {
        final itemId = 'bucket_${i.toString().padLeft(3, '0')}';
        clock.advance(15);
        await alice.upsertBucketPerspective(
          bucketItemId: itemId,
          note: '林晚视角感言#$i',
          moodTag: '心动',
        );
        await bob.upsertBucketPerspective(
          bucketItemId: itemId,
          note: '周序视角感言#$i',
          moodTag: '治愈',
        );
      }

      // D. 15 组并发拖拽排序。
      for (var i = 0; i < 15; i++) {
        await alice.reorderPhoto(
          photoId: 'p_shared_$i',
          beforeOrderKey: 'C',
          afterOrderKey: 'Z',
        );
        await bob.reorderPhoto(
          photoId: 'p_shared_${i + 5}',
          beforeOrderKey: 'B',
          afterOrderKey: 'Y',
        );
      }

      // 断网期间操作必须安全滞留在 pendingOfflineQueue。
      expect(alice.hasPendingOfflineQueue, isTrue);
      expect(bob.hasPendingOfflineQueue, isTrue);
      expect(alice.syncStatus, CoupleSyncStatus.pendingOfflineQueue);
      expect(bob.syncStatus, CoupleSyncStatus.pendingOfflineQueue);
      expect(
        alice.pendingOfflineOpCount + bob.pendingOfflineOpCount,
        greaterThan(150),
      );

      // 恢复网络并执行双向同步 + 混沌乱序重复重投！
      hub.setDeviceOffline(alice.myDeviceId, false);
      hub.setDeviceOffline(bob.myDeviceId, false);

      final resAlice1 = await alice.syncNow();
      final resBob1 = await bob.syncNow();
      final resAlice2 = await alice.syncNow();
      expect(resAlice1.executed, isTrue);
      expect(resBob1.executed, isTrue);
      expect(resAlice2.executed, isTrue);

      // 额外注入混沌乱序 + 重复重投冲击，验证幂等与稳定。
      hub.deliverChaosBatchTo(
        targetDeviceId: alice.myDeviceId,
        shuffleOrder: true,
        duplicateDelivery: true,
        seed: 2026,
      );
      hub.deliverChaosBatchTo(
        targetDeviceId: bob.myDeviceId,
        shuffleOrder: true,
        duplicateDelivery: true,
        seed: 9999,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(alice.pendingOfflineOpCount, 0);
      expect(bob.pendingOfflineOpCount, 0);

      // 终极断言：双端全量确定性状态指纹 100% 比特级一致！
      expect(
        alice.computeDeterministicDigest(),
        equals(bob.computeDeterministicDigest()),
      );

      // 验证 sha256 去重生效（15 组双端同图仅保留 15 条规范照片而非 30 条）。
      final totalPhotos = alice.mergeEngine.photos.length;
      expect(totalPhotos, 15 + 25);

      // 验证三态双心形成金色双人挚爱、乱序回执自动补齐、100 事双视角无一覆盖。
      expect(alice.dualHeartStateOf('p_shared_0'), DualHeartState.mutual);
      expect(bob.dualHeartStateOf('p_shared_0'), DualHeartState.mutual);

      final diaries = alice.mergeEngine.diaryEntriesForPhoto('p_shared_0');
      expect(diaries.length, 2);
      final diaFromAlice = diaries.firstWhere((d) => d.entryId == 'dia_a_0');
      final diaFromBob = diaries.firstWhere((d) => d.entryId == 'dia_b_0');
      expect(diaFromAlice.isReadBy(bob.myMemberId), isTrue);
      expect(diaFromBob.isListenedBy(alice.myMemberId), isTrue);

      final bucket0 = alice.mergeEngine.bucketRecords['bucket_000']!;
      expect(bucket0.hasBothPerspectives, isTrue);
      expect(bucket0.notesByMember[alice.myMemberId]!.note, '林晚视角感言#0');
      expect(bucket0.notesByMember[bob.myMemberId]!.note, '周序视角感言#0');

      // 流量审计表必须精确记录了非零双向同步字节。
      expect(alice.trafficAudit.totalBytesSent, greaterThan(0));
      expect(alice.trafficAudit.totalBytesReceived, greaterThan(0));

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      alice.dispose();
      bob.dispose();
    });

    test('纯 CRDT 交换律与幂等律压测：120 条并发操作 5 种乱序与双倍重投 100% 收敛', () {
      final ops = <SyncOp>[];
      var ms = 1760000100000;
      for (var i = 0; i < 40; i++) {
        ms += 10;
        final pid = 'p_${i % 10}';
        ops.add(
          SyncOp(
            opId: 'upsert_a_$i',
            spaceId: 's1',
            authorMemberId: 'm_a',
            deviceId: 'dev_a',
            hlc: HlcTimestamp(physicalMs: ms, logicalCounter: i, deviceId: 'dev_a'),
            type: SyncOpType.photoUpsert,
            entityId: pid,
            payload: <String, Object?>{
              'albumId': 'alb_1',
              'sha256': 'sha_${i % 10}',
              'caption': 'A_cap_$i',
              'orderKey': FractionalIndex.between('A', 'z', jitterSeed: 'a$i'),
            },
          ),
        );
        ops.add(
          SyncOp(
            opId: 'field_b_$i',
            spaceId: 's1',
            authorMemberId: 'm_b',
            deviceId: 'dev_b',
            hlc: HlcTimestamp(
              physicalMs: ms + (i % 3),
              logicalCounter: i,
              deviceId: 'dev_b',
            ),
            type: SyncOpType.photoFieldUpdate,
            entityId: pid,
            payload: <String, Object?>{'field': 'caption', 'value': 'B_cap_$i'},
          ),
        );
        ops.add(
          SyncOp(
            opId: 'heart_$i',
            spaceId: 's1',
            authorMemberId: i.isEven ? 'm_a' : 'm_b',
            deviceId: i.isEven ? 'dev_a' : 'dev_b',
            hlc: HlcTimestamp(
              physicalMs: ms + 5,
              logicalCounter: i,
              deviceId: i.isEven ? 'dev_a' : 'dev_b',
            ),
            type: SyncOpType.dualHeartToggle,
            entityId: pid,
            payload: <String, Object?>{
              'memberId': i.isEven ? 'm_a' : 'm_b',
              'liked': i % 4 != 0,
            },
          ),
        );
      }

      expect(ops.length, 120);

      final digests = <String>{};
      final orders = <List<SyncOp>>[
        List<SyncOp>.from(ops),
        ops.reversed.toList(),
        (List<SyncOp>.from(ops)..shuffle(Random(11))),
        (List<SyncOp>.from(ops)..shuffle(Random(77))),
        (<SyncOp>[...ops, ...ops]..shuffle(Random(303))), // 双倍重投 + 乱序
      ];

      for (final order in orders) {
        final engine = CoupleSyncMergeEngine();
        engine.applyOps(order);
        digests.add(engine.computeDeterministicDigest());
      }

      expect(digests.length, 1, reason: '任意乱序与重复重投后必须收敛到唯一状态指纹');
    });
  });

  group('5. 防误删挚爱保护锁、30 天共同回收站、策展人守护与「仅在我这里隐藏」', () {
    test('金色挚爱锁与伴侣点心锁拦截误删，改走仅我隐藏不影响伴侣，普通图可软删并还原', () async {
      final env = await _createPairedDualDevices();
      final alice = env.alice;
      final bob = env.bob;

      await alice.addPhoto(
        photoId: 'p_fav',
        albumId: 'alb_common',
        caption: '我们的合照',
      );
      await alice.addPhoto(
        photoId: 'p_normal',
        albumId: 'alb_common',
        caption: '随手拍的咖啡',
      );
      await alice.toggleDualHeart(photoId: 'p_fav', liked: true);
      await alice.syncNow();
      await bob.syncNow();
      await bob.toggleDualHeart(photoId: 'p_fav', liked: true);
      await bob.syncNow();
      await alice.syncNow();

      expect(alice.dualHeartStateOf('p_fav'), DualHeartState.mutual);

      // 1. 尝试单方删金色双人挚爱 -> 必须被挚爱保护锁拦下！
      final blocked = await alice.requestTrashPhoto(photoId: 'p_fav');
      expect(blocked.outcome, MergeApplyOutcome.blockedByFavoriteProtectionLock);
      expect(
        blocked.deleteGuardDecision,
        DeleteGuardDecision.blockedByMutualFavoriteLock,
      );
      expect(blocked.deleteGuardDecision!.suggestsHideForMeOnly, isTrue);
      expect(alice.mergeEngine.photos['p_fav']!.isTrashed, isFalse);

      // 2. 温情出口：「仅在我这里隐藏」仅对林晚隐藏，周序端依旧可见！
      await alice.hidePhotoForMeOnly(photoId: 'p_fav', hidden: true);
      await alice.syncNow();
      await bob.syncNow();

      expect(
        alice.visiblePhotosInAlbum('alb_common').any((p) => p.photoId == 'p_fav'),
        isFalse,
      );
      expect(
        bob.visiblePhotosInAlbum('alb_common').any((p) => p.photoId == 'p_fav'),
        isTrue,
      );

      // 3. 普通未点心照片允许移入 30 天共同回收站，并可随时还原。
      final trashed = await alice.requestTrashPhoto(
        photoId: 'p_normal',
        reason: '重复连拍',
      );
      expect(trashed.didMutateState, isTrue);
      final trashEntry = alice.mergeEngine.trashBin['p_normal']!;
      expect(trashEntry.remainingDaysAt(env.clock.nowMs), 30);

      await alice.syncNow();
      await bob.syncNow();
      expect(bob.mergeEngine.photos['p_normal']!.isTrashed, isTrue);

      await bob.restoreTrashedPhoto('p_normal');
      await bob.syncNow();
      await alice.syncNow();
      expect(alice.mergeEngine.photos['p_normal']!.isTrashed, isFalse);

      // 4. 策展人守护模式：非策展人禁止删除/重排，允许添图与双心。
      await alice.configureAlbumCollab(
        albumId: 'alb_curated',
        title: '林晚的策展墙',
        mode: AlbumCollabMode.curatorGuarded,
        curatorMemberId: alice.myMemberId,
      );
      await alice.addPhoto(photoId: 'p_cur_1', albumId: 'alb_curated');
      await alice.syncNow();
      await bob.syncNow();

      final bobDeleteBlocked = await bob.requestTrashPhoto(photoId: 'p_cur_1');
      expect(bobDeleteBlocked.outcome, MergeApplyOutcome.blockedByCuratorGuard);
      final bobReorderBlocked = await bob.reorderPhoto(
        photoId: 'p_cur_1',
        beforeOrderKey: 'A',
        afterOrderKey: 'M',
      );
      expect(bobReorderBlocked.outcome, MergeApplyOutcome.blockedByCuratorGuard);

      // 但非策展人仍可添图与点赞。
      final bobHeartOk = await bob.toggleDualHeart(
        photoId: 'p_cur_1',
        liked: true,
      );
      expect(bobHeartOk.didMutateState, isTrue);

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      alice.dispose();
      bob.dispose();
    });

    test('字段级 LWW 保留 1 步可撤回前值并支持跨端同步撤回', () async {
      final env = await _createPairedDualDevices();
      final alice = env.alice;
      final bob = env.bob;

      await alice.addPhoto(
        photoId: 'p_undo_1',
        albumId: 'alb_u',
        caption: '旧配文：海边微风',
      );
      env.clock.advance(500);
      await alice.updatePhotoField(
        photoId: 'p_undo_1',
        field: 'caption',
        value: '新配文：晚霞满天',
      );

      final snap = alice.mergeEngine.undoSnapshotFor('p_undo_1', 'caption');
      expect(snap, isNotNull);
      expect(snap!.previousValue, '旧配文：海边微风');
      expect(snap.currentValue, '新配文：晚霞满天');

      env.clock.advance(500);
      await alice.undoPhotoField(photoId: 'p_undo_1', field: 'caption');
      await alice.syncNow();
      await bob.syncNow();

      expect(alice.mergeEngine.photos['p_undo_1']!.caption, '旧配文：海边微风');
      expect(bob.mergeEngine.photos['p_undo_1']!.caption, '旧配文：海边微风');

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      alice.dispose();
      bob.dispose();
    });

    test('并发挚爱保护锁交换律（并发点赞 vs 并发软删）与远程未拆封火漆时间胶囊同步', () async {
      // 1. 并发点赞 vs 并发软删：无论点赞先到还是软删先到，挚爱保护锁均守护照片存活且双端收敛一致。
      final baseUpsert = SyncOp(
        opId: 'op_base',
        spaceId: 'spc_lock',
        authorMemberId: 'm_a',
        deviceId: 'd_a',
        hlc: const HlcTimestamp(physicalMs: 1000, logicalCounter: 0, deviceId: 'd_a'),
        type: SyncOpType.photoUpsert,
        entityId: 'p_race',
        payload: const <String, Object?>{'albumId': 'alb_r', 'caption': '合照'},
      );
      final concurrentTrash = SyncOp(
        opId: 'op_trash_by_a',
        spaceId: 'spc_lock',
        authorMemberId: 'm_a',
        deviceId: 'd_a',
        hlc: const HlcTimestamp(physicalMs: 2000, logicalCounter: 0, deviceId: 'd_a'),
        type: SyncOpType.photoSoftTrash,
        entityId: 'p_race',
        payload: const <String, Object?>{'confirmedByBoth': false},
      );
      final concurrentPartnerLike = SyncOp(
        opId: 'op_like_by_b',
        spaceId: 'spc_lock',
        authorMemberId: 'm_b',
        deviceId: 'd_b',
        hlc: const HlcTimestamp(physicalMs: 1999, logicalCounter: 0, deviceId: 'd_b'),
        type: SyncOpType.dualHeartToggle,
        entityId: 'p_race',
        payload: const <String, Object?>{'memberId': 'm_b', 'liked': true},
      );

      final engineOrder1 = CoupleSyncMergeEngine()
        ..applyOps(<SyncOp>[baseUpsert, concurrentPartnerLike, concurrentTrash]);
      final engineOrder2 = CoupleSyncMergeEngine()
        ..applyOps(<SyncOp>[baseUpsert, concurrentTrash, concurrentPartnerLike]);

      expect(engineOrder1.photos['p_race']!.isTrashed, isFalse);
      expect(engineOrder2.photos['p_race']!.isTrashed, isFalse);
      expect(
        engineOrder1.computeDeterministicDigest(),
        equals(engineOrder2.computeDeterministicDigest()),
      );

      // 2. 远程火漆时间胶囊投递与到期拆封双机同步。
      final env = await _createPairedDualDevices();
      final unlockAt = env.clock.nowMs + 86400000;
      await env.alice.deliverRemoteTimeCapsule(
        capsuleId: 'cap_anniv_1',
        title: '一周年写给周序',
        unlockAtMs: unlockAt,
        sealedCiphertextB64: 'SEALED_WAX_CAPSULE_BYTES_B64',
      );
      await env.alice.syncNow();
      await env.bob.syncNow();

      final bobCapsule = env.bob.mergeEngine.capsules['cap_anniv_1']!;
      expect(bobCapsule.isOpened, isFalse);
      expect(bobCapsule.canOpenAt(env.clock.nowMs), isFalse);
      expect(bobCapsule.canOpenAt(unlockAt), isTrue);

      env.clock.advance(86400000);
      await env.bob.openRemoteTimeCapsule('cap_anniv_1');
      await env.bob.syncNow();
      await env.alice.syncNow();
      expect(env.alice.mergeEngine.capsules['cap_anniv_1']!.isOpened, isTrue);

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      env.alice.dispose();
      env.bob.dispose();
    });
  });

  group('6. FractionalIndex 并发排序与 HlcClock 全序推进', () {
    test('头插、尾插、窄缝反复二分插与双机同缝带 jitterSeed 并发插入严格有序无碰撞', () {
      // 头部连续插入 40 次。
      String? head;
      final headKeys = <String>[];
      for (var i = 0; i < 40; i++) {
        head = FractionalIndex.between(null, head);
        headKeys.add(head);
      }
      for (var i = 1; i < headKeys.length; i++) {
        expect(FractionalIndex.compare(headKeys[i], headKeys[i - 1]), lessThan(0));
      }

      // 尾部连续插入 40 次。
      String? tail;
      final tailKeys = <String>[];
      for (var i = 0; i < 40; i++) {
        tail = FractionalIndex.between(tail, null);
        tailKeys.add(tail);
      }
      for (var i = 1; i < tailKeys.length; i++) {
        expect(FractionalIndex.compare(tailKeys[i - 1], tailKeys[i]), lessThan(0));
      }

      // 狭小相邻间隙 ('A', 'B') 反复二分 80 次，保证严格介于边界内且全部唯一。
      var lo = 'A';
      const hi = 'B';
      final narrowKeys = <String>{};
      for (var i = 0; i < 80; i++) {
        final mid = FractionalIndex.between(lo, hi);
        expect(FractionalIndex.compare(lo, mid), lessThan(0));
        expect(FractionalIndex.compare(mid, hi), lessThan(0));
        expect(narrowKeys.add(mid), isTrue);
        lo = mid;
      }

      // 双机离线同时往同一间隙 ('M', 'N') 插图，带不同 jitterSeed 绝不碰撞。
      final kAlice = FractionalIndex.between('M', 'N', jitterSeed: 'dev_alice:p1');
      final kBob = FractionalIndex.between('M', 'N', jitterSeed: 'dev_bob:p2');
      expect(kAlice, isNot(equals(kBob)));
      expect(FractionalIndex.compare('M', kAlice), lessThan(0));
      expect(FractionalIndex.compare(kAlice, 'N'), lessThan(0));
      expect(FractionalIndex.compare('M', kBob), lessThan(0));
      expect(FractionalIndex.compare(kBob, 'N'), lessThan(0));

      // 批量均匀生成 20 个有序短键。
      final batch = FractionalIndex.generateNBetween('A', 'z', 20);
      expect(batch.length, 20);
      for (var i = 1; i < batch.length; i++) {
        expect(FractionalIndex.compare(batch[i - 1], batch[i]), lessThan(0));
      }
    });

    test('HlcClock 单调推进、序列化往返与极端超前漂移保护', () {
      var now = 1760000000000;
      final clock = HlcClock(
        deviceId: 'dev_a',
        nowMsProvider: () => now,
        maxFutureDriftMs: 60000,
      );
      final t1 = clock.nextLocal();
      final t2 = clock.nextLocal();
      expect(t2 > t1, isTrue);
      expect(HlcTimestamp.parse(t2.serialize()), equals(t2));

      // 收到极端未来 10 年的恶意时间戳时，时钟推进不得突破漂移上限。
      final maliciousFuture = HlcTimestamp(
        physicalMs: now + 10 * 365 * 24 * 60 * 60 * 1000,
        logicalCounter: 5,
        deviceId: 'dev_evil',
      );
      final advanced = clock.receiveRemote(maliciousFuture);
      expect(advanced.physicalMs, lessThanOrEqualTo(now + 60000));
      expect(advanced > t2, isTrue);
    });
  });

  group('7. 双人背靠背默契挑图（CoTriageSession）聚算', () {
    test('背靠背防窥视隔离 + Match / SuperMatch / 分歧 / 淘汰 / Pending 全状态聚算', () async {
      final env = await _createPairedDualDevices();
      final alice = env.alice;
      final bob = env.bob;
      final members = <String>[alice.myMemberId, bob.myMemberId];

      await alice.createCoTriageSession(
        sessionId: 'tri_weekend',
        albumId: 'alb_weekend',
        photoIds: const <String>['p1', 'p2', 'p3', 'p4', 'p5'],
        revealOnlyWhenBothVoted: true,
      );

      // 林晚先投票：此时周序未投，周序不应提前窥见林晚选择（背靠背）。
      await alice.castCoTriageVote(
        sessionId: 'tri_weekend',
        photoId: 'p1',
        vote: CoTriageVote.superLike,
      );
      await alice.castCoTriageVote(
        sessionId: 'tri_weekend',
        photoId: 'p2',
        vote: CoTriageVote.keep,
      );
      await alice.castCoTriageVote(
        sessionId: 'tri_weekend',
        photoId: 'p3',
        vote: CoTriageVote.keep,
      );
      await alice.castCoTriageVote(
        sessionId: 'tri_weekend',
        photoId: 'p4',
        vote: CoTriageVote.discard,
      );
      await alice.castCoTriageVote(
        sessionId: 'tri_weekend',
        photoId: 'p5',
        vote: CoTriageVote.keep,
      );

      await alice.syncNow();
      await bob.syncNow();

      final bobBefore = bob.mergeEngine.coTriageSessions['tri_weekend']!;
      expect(
        bobBefore.visiblePartnerVote(
          photoId: 'p1',
          myMemberId: bob.myMemberId,
          partnerMemberId: alice.myMemberId,
        ),
        isNull,
      );

      // 周序独立投票（p5 暂不投保持 pending）。
      await bob.castCoTriageVote(
        sessionId: 'tri_weekend',
        photoId: 'p1',
        vote: CoTriageVote.keep, // superLike + keep -> superMatch
      );
      await bob.castCoTriageVote(
        sessionId: 'tri_weekend',
        photoId: 'p2',
        vote: CoTriageVote.keep, // keep + keep -> match
      );
      await bob.castCoTriageVote(
        sessionId: 'tri_weekend',
        photoId: 'p3',
        vote: CoTriageVote.discard, // keep + discard -> conflict
      );
      await bob.castCoTriageVote(
        sessionId: 'tri_weekend',
        photoId: 'p4',
        vote: CoTriageVote.discard, // discard + discard -> eliminated
      );

      await bob.syncNow();
      await alice.syncNow();

      final sessionA = alice.mergeEngine.coTriageSessions['tri_weekend']!;
      final sessionB = bob.mergeEngine.coTriageSessions['tri_weekend']!;

      // 双方均已投 p1，背靠背揭晓对方选择。
      expect(
        sessionB.visiblePartnerVote(
          photoId: 'p1',
          myMemberId: bob.myMemberId,
          partnerMemberId: alice.myMemberId,
        ),
        CoTriageVote.superLike,
      );

      expect(sessionA.outcomeFor('p1', memberIds: members), CoTriageOutcome.superMatch);
      expect(sessionA.outcomeFor('p2', memberIds: members), CoTriageOutcome.match);
      expect(sessionA.outcomeFor('p3', memberIds: members), CoTriageOutcome.conflict);
      expect(sessionA.outcomeFor('p4', memberIds: members), CoTriageOutcome.eliminated);
      expect(sessionA.outcomeFor('p5', memberIds: members), CoTriageOutcome.pending);
      expect(sessionA.matchedPhotoIds(members), equals(<String>['p1', 'p2']));
      expect(
        sessionB.matchedPhotoIds(members),
        equals(sessionA.matchedPhotoIds(members)),
      );

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      alice.dispose();
      bob.dispose();
    });
  });

  group('8. 跨手机/平板归一化坐标同屏（CoViewState）与指尖涟漪', () {
    test('手机竖屏点击 -> 归一化同步 -> 平板横屏精准投影 + 指尖涟漪 TTL 过期', () async {
      final env = await _createPairedDualDevices();
      final alicePhone = env.alice;
      final bobTablet = env.bob;

      // 手机竖屏（390×844）照片内容区矩形：left=16, top=120, width=358, height=480。
      // 在相对位置 (0.25, 0.75) 处点击发射指尖涟漪。
      const phoneLeft = 16.0;
      const phoneTop = 120.0;
      const phoneW = 358.0;
      const phoneH = 480.0;
      final tapX = phoneLeft + phoneW * 0.25;
      final tapY = phoneTop + phoneH * 0.75;

      await alicePhone.broadcastCoViewState(
        sessionId: 'cv_live_1',
        activeAlbumId: 'alb_sea',
        activePhotoId: 'p_sunset',
        normalizedFocusX: 0.25,
        normalizedFocusY: 0.75,
        zoomScale: 2.0,
      );
      final sent = await alicePhone.emitCoViewRippleFromScreenPoint(
        localX: tapX,
        localY: tapY,
        contentLeft: phoneLeft,
        contentTop: phoneTop,
        contentWidth: phoneW,
        contentHeight: phoneH,
        label: '看这只海鸥',
        ttlMs: 1400,
      );
      expect(sent, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 10));
      final received = bobTablet.coViewState;
      expect(received, isNotNull);
      expect(received!.activePhotoId, 'p_sunset');
      expect(received.activeRipples.length, 1);

      final ripple = received.activeRipples.first;
      expect(ripple.clampedX, closeTo(0.25, 1e-6));
      expect(ripple.clampedY, closeTo(0.75, 1e-6));

      // 投影到平板横屏（1280×800）左侧画布区：left=96, top=44, width=720, height=712。
      const tabletLeft = 96.0;
      const tabletTop = 44.0;
      const tabletW = 720.0;
      const tabletH = 712.0;
      final projected = CoViewState.normalizedToScreen(
        nx: ripple.clampedX,
        ny: ripple.clampedY,
        contentLeft: tabletLeft,
        contentTop: tabletTop,
        contentWidth: tabletW,
        contentHeight: tabletH,
      );
      expect(projected.x, closeTo(tabletLeft + tabletW * 0.25, 1e-6));
      expect(projected.y, closeTo(tabletTop + tabletH * 0.75, 1e-6));

      // 超过 TTL 1400ms 后指尖涟漪自动失效。
      expect(received.liveRipplesAt(env.clock.nowMs + 1000).length, 1);
      expect(received.liveRipplesAt(env.clock.nowMs + 1500), isEmpty);

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      alicePhone.dispose();
      bobTablet.dispose();
    });
  });

  group('9. 动态信箱 5 分钟智能聚合、省流策略、检查点压缩与未知字段透传', () {
    test('5 分钟内连续添图自动折叠，跨 5 分钟拆分新条目', () async {
      final clock = _FakeClock(1760000000000);
      final store = CoupleSpaceStore(nowMsProvider: clock.call);

      for (var i = 0; i < 10; i++) {
        clock.advance(20 * 1000); // 每隔 20 秒添一张，共 200 秒 < 5 分钟
        await store.addPhoto(photoId: 'p_fold_$i', albumId: 'alb_fold');
      }
      // 跨过 6 分钟后再添一张。
      clock.advance(6 * 60 * 1000);
      await store.addPhoto(photoId: 'p_fold_late', albumId: 'alb_fold');

      final events = store.aggregatedActivities;
      expect(events.length, 2);
      // 最新优先：第 1 条是 6 分钟后那张，第 2 条是前面折叠的 10 张。
      expect(events[0].mergedCount, 1);
      expect(events[1].mergedCount, 10);
      expect(events[1].targetPhotoIds.length, 10);
      expect(events[1].summaryText, contains('10'));

      store.dispose();
    });

    test('3 档省流策略控制密文块传输行为', () async {
      final hub = MockSyncRelayHub();
      final transport = hub.attachDevice(deviceId: 'dev_policy');

      // 1. fastSaver（默认）：缩略图放行，原图后台自动传输跳过。
      await transport.connect(
        const SyncTransportConfig(
          spaceId: 'spc_p',
          memberId: 'm1',
          deviceId: 'dev_policy',
          bandwidthPolicy: SyncBandwidthPolicy.fastSaver,
          onWifi: true,
        ),
      );
      final thumbRes = await transport.uploadBlob(
        blobHash: 'h_thumb',
        tier: SyncBlobTier.thumbnail,
        encryptedBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
      );
      final origSkipped = await transport.uploadBlob(
        blobHash: 'h_orig',
        tier: SyncBlobTier.original,
        encryptedBytes: Uint8List.fromList(<int>[5, 6, 7, 8]),
      );
      expect(thumbRes.ok && !thumbRes.skippedByPolicy, isTrue);
      expect(origSkipped.ok && origSkipped.skippedByPolicy, isTrue);

      // 2. metadataOnly：缩略图与原图均跳过。
      await transport.connect(
        const SyncTransportConfig(
          spaceId: 'spc_p',
          memberId: 'm1',
          deviceId: 'dev_policy',
          bandwidthPolicy: SyncBandwidthPolicy.metadataOnly,
          onWifi: true,
        ),
      );
      final metaThumb = await transport.uploadBlob(
        blobHash: 'h_thumb_2',
        tier: SyncBlobTier.thumbnail,
        encryptedBytes: Uint8List.fromList(<int>[1, 2]),
      );
      expect(metaThumb.skippedByPolicy, isTrue);

      // 3. wifiFullMirror（Wi-Fi 下）：原图全量放行并可下载还原。
      await transport.connect(
        const SyncTransportConfig(
          spaceId: 'spc_p',
          memberId: 'm1',
          deviceId: 'dev_policy',
          bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
          onWifi: true,
        ),
      );
      final origUploaded = await transport.uploadBlob(
        blobHash: 'h_orig_full',
        tier: SyncBlobTier.original,
        encryptedBytes: Uint8List.fromList(<int>[9, 8, 7, 6]),
      );
      expect(origUploaded.ok && !origUploaded.skippedByPolicy, isTrue);
      final downloaded = await transport.downloadBlob(
        blobHash: 'h_orig_full',
        tier: SyncBlobTier.original,
      );
      expect(downloaded.ok, isTrue);
      expect(downloaded.encryptedBytes, equals(Uint8List.fromList(<int>[9, 8, 7, 6])));

      await transport.dispose();
    });

    test('检查点压缩（Checkpoint Compaction）无损恢复且保留防重放窗口', () async {
      final clock = _FakeClock(1760000000000);
      final store = CoupleSpaceStore(
        initialMemberId: 'm_c',
        initialDeviceId: 'd_c',
        nowMsProvider: clock.call,
      );

      for (var i = 0; i < 120; i++) {
        clock.advance(100);
        await store.addPhoto(
          photoId: 'p_chk_$i',
          albumId: 'alb_chk',
          caption: '瞬间#$i',
        );
      }

      final digestBefore = store.computeDeterministicDigest();
      final checkpoint = store.compactCheckpoint(
        minOpsThreshold: 50,
        keepRecentOpIdCount: 24,
      );
      expect(checkpoint, isNotNull);
      expect(checkpoint!.compactedOpCount, 120 - 24);
      expect(checkpoint.recentAppliedOpIds.length, 24);
      expect(store.mergeEngine.appliedOpIds.length, 24);

      // 经完整 JSON 序列化/反序列化后在新 Store 恢复，验证指纹比特级一致。
      final roundTrip = SyncCheckpoint.fromJson(
        jsonDecode(jsonEncode(checkpoint.toJson())) as Map<String, dynamic>,
      );
      final restoredStore = CoupleSpaceStore(
        initialMemberId: 'm_c',
        initialDeviceId: 'd_c_restored',
        nowMsProvider: clock.call,
      );
      restoredStore.restoreFromCheckpoint(roundTrip);

      expect(restoredStore.computeDeterministicDigest(), equals(digestBefore));
      expect(restoredStore.mergeEngine.photos.length, 120);

      // 重放窗口内最近操作必须被幂等忽略。
      final replayOp = SyncOp(
        opId: roundTrip.recentAppliedOpIds.last,
        spaceId: store.space.spaceId,
        authorMemberId: 'm_c',
        deviceId: 'd_c',
        hlc: roundTrip.watermarkHlc,
        type: SyncOpType.photoFieldUpdate,
        entityId: 'p_chk_119',
        payload: const <String, Object?>{'field': 'caption', 'value': '被重放篡改'},
      );
      final replayRes = restoredStore.mergeEngine.applyOp(replayOp);
      expect(replayRes.outcome, MergeApplyOutcome.duplicateIgnored);
      expect(restoredStore.mergeEngine.photos['p_chk_119']!.caption, '瞬间#119');

      store.dispose();
      restoredStore.dispose();
    });

    test('SyncOp 未来协议未知字段与未知操作类型无损透传保留', () {
      final futureJson = <String, dynamic>{
        'protocolVersion': 2,
        'opId': 'op_future_1',
        'spaceId': 'spc_future',
        'authorMemberId': 'm1',
        'deviceId': 'd1',
        'hlc': const HlcTimestamp(
          physicalMs: 1760000999000,
          logicalCounter: 3,
          deviceId: 'd1',
        ).toJson(),
        'type': 'future_spatial_sticker_v2',
        'entityId': 'ent_99',
        'layer': 'shared',
        'payload': <String, dynamic>{'sticker': 'starlight'},
        'futureHeaderFlag': true,
        'futureVectorClock': <String, int>{'d1': 9},
      };

      final parsed = SyncOp.fromJson(futureJson);
      expect(parsed.type, SyncOpType.unknown);
      expect(parsed.effectiveWireType, 'future_spatial_sticker_v2');
      expect(parsed.unknownFields['futureHeaderFlag'], isTrue);
      expect(parsed.unknownFields['futureVectorClock'], equals(<String, int>{'d1': 9}));

      final reEncoded = parsed.toJson();
      expect(reEncoded['type'], 'future_spatial_sticker_v2');
      expect(reEncoded['futureHeaderFlag'], isTrue);
      expect(reEncoded['futureVectorClock'], equals(<String, int>{'d1': 9}));

      final engine = CoupleSyncMergeEngine();
      final res = engine.applyOp(parsed);
      expect(res.outcome, MergeApplyOutcome.unknownOpPreserved);
      expect(engine.preservedUnknownOps.containsKey('op_future_1'), isTrue);
    });
  });

  group('10. 安全红队加固回归（防 E2EE 静默降级 / 并发冲刷不丢包 / 配对入口安全校验）', () {
    test('原生 decryptEnvelope/encryptEnvelope 抛出 PlatformException 时严禁静默降级并切入 attentionNeeded', () async {
      const customChannel = MethodChannel(
        'couple_photo_prototype/couple_sync_test_no_downgrade',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(customChannel, (call) async {
            if (call.method == 'encryptEnvelope') {
              throw PlatformException(
                code: 'AEAD_ENCRYPT_ERROR',
                message: 'native keystore unavailable',
              );
            }
            if (call.method == 'decryptEnvelope') {
              throw PlatformException(
                code: 'AEAD_BAD_TAG',
                message: 'GCM authentication tag mismatch',
              );
            }
            if (call.method == 'generateKeyPair') {
              return <String, Object?>{'publicKeyB64': 'NATIVE_PUB_KEY_1'};
            }
            if (call.method == 'storeSpaceMasterKey') {
              return true;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(customChannel, null);
      });

      final clock = _FakeClock(1760000000000);
      final hub = MockSyncRelayHub(nowMsProvider: clock.call);
      final store = CoupleSpaceStore(
        initialMemberId: 'm_native_a',
        initialDeviceId: 'd_native_a',
        syncChannel: customChannel,
        nowMsProvider: clock.call,
      );
      await store.createWaxPairingInvite(customSpaceId: 'spc_native_guard');
      store.completePairingWithPartner(
        partnerMemberId: 'm_native_b',
        partnerDisplayName: 'Ta',
        partnerDeviceId: 'd_native_b',
        partnerPublicKeyB64: 'PUB_B',
      );
      final transport = hub.attachDevice(deviceId: store.myDeviceId);
      await store.connectTransport(transport);

      // 写入操作尝试经原生 encryptEnvelope 加密失败时，绝不可静默降级外发，必须切入 attentionNeeded 并保留队列！
      await store.addPhoto(
        photoId: 'p_native_1',
        albumId: 'alb_n',
        caption: '秘密照片',
      );
      expect(store.syncStatus, CoupleSyncStatus.attentionNeeded);
      expect(hub.observedEnvelopes, isEmpty);
      expect(store.pendingOfflineOpCount, 1);

      // 入站收到密文包，原生 decryptEnvelope 抛 AEAD_BAD_TAG 时绝不降级解密！
      final peerTransport = hub.attachDevice(deviceId: 'd_native_b');
      await peerTransport.connect(
        const SyncTransportConfig(
          spaceId: 'spc_native_guard',
          memberId: 'm_native_b',
          deviceId: 'd_native_b',
        ),
      );
      final forged = SyncCryptoHelper.sealOps(
        envelopeId: 'env_forged',
        spaceId: 'spc_native_guard',
        senderMemberId: 'm_native_b',
        senderDeviceId: 'd_native_b',
        keyVersion: 1,
        spaceKeyMaterial: 'irrelevant',
        ops: <SyncOp>[
          SyncOp(
            opId: 'op_forged_1',
            spaceId: 'spc_native_guard',
            authorMemberId: 'm_native_b',
            deviceId: 'd_native_b',
            hlc: const HlcTimestamp(
              physicalMs: 1760000005000,
              logicalCounter: 1,
              deviceId: 'd_native_b',
            ),
            type: SyncOpType.photoUpsert,
            entityId: 'p_should_not_apply',
            payload: const <String, Object?>{'albumId': 'alb_n'},
          ),
        ],
        sentAtMs: clock.nowMs,
      );
      await peerTransport.pushEnvelopes(<SyncEnvelopeV1>[forged]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        store.mergeEngine.photos.containsKey('p_should_not_apply'),
        isFalse,
      );
      expect(store.syncStatus, CoupleSyncStatus.attentionNeeded);

      await transport.dispose();
      await peerTransport.dispose();
      store.dispose();
    });

    test('高频并发触发 addPhoto 与 syncNow 重叠冲刷绝不出现 RangeError 或丢包', () async {
      final env = await _createPairedDualDevices(autoBroadcastRealtime: true);
      final futures = <Future<Object?>>[];
      for (var i = 0; i < 24; i++) {
        futures.add(
          env.alice.addPhoto(
            photoId: 'p_burst_$i',
            albumId: 'alb_burst',
            caption: '连发#$i',
          ),
        );
        if (i % 3 == 0) {
          futures.add(env.alice.syncNow());
        }
      }
      await Future.wait(futures);
      await env.alice.syncNow();
      await env.bob.syncNow();

      expect(env.alice.pendingOfflineOpCount, 0);
      expect(env.bob.mergeEngine.photos.length, 24);
      expect(
        env.alice.computeDeterministicDigest(),
        equals(env.bob.computeDeterministicDigest()),
      );

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      env.alice.dispose();
      env.bob.dispose();
    });

    test('配对入口硬拦截含 vault 或路径穿越的恶意 spaceId / memberId / deviceId', () async {
      final clock = _FakeClock(1760000000000);
      final alice = CoupleSpaceStore(
        initialMemberId: 'm_a',
        initialDeviceId: 'd_a',
        nowMsProvider: clock.call,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'm_b',
        initialDeviceId: 'd_b',
        nowMsProvider: clock.call,
      );

      final originalSpaceId = alice.space.spaceId;
      await expectLater(
        () => alice.createWaxPairingInvite(customSpaceId: '../vault/hijack'),
        throwsA(isA<SyncSecurityViolationException>()),
      );
      expect(alice.space.spaceId, originalSpaceId);

      final badInvite = WaxPairingInvite(
        spaceId: '../vault_header',
        spaceName: '正常名称',
        inviterMemberId: 'm_a',
        inviterDisplayName: '林晚',
        inviterDeviceId: 'd_a',
        inviterDeviceName: '手机',
        inviterFormFactor: DeviceFormFactor.phone,
        inviterPublicKeyB64: 'PUB_A',
        sharedSpaceKeyMaterial: 'SECRET_KEY',
        createdAtMs: clock.nowMs,
        expiresAtMs: clock.nowMs + 60000,
        challengeCode: 'chal',
      );
      final bobSpaceBefore = bob.space.spaceId;
      await expectLater(
        () => bob.acceptWaxPairingInvite(badInvite),
        throwsA(isA<SyncSecurityViolationException>()),
      );
      expect(bob.space.spaceId, bobSpaceBefore);
      expect(bob.isPaired, isFalse);

      alice.dispose();
      bob.dispose();
    });
  });

  group('11. 单方面解绑双端感知闭环（实时推送 / 离线拉取 / 410 墓碑 / 防伪造拆散 / 副本零丢失）', () {
    test('在线 A 解绑 -> B 实时退回 soloOffline、退出同屏、收到未读 PartnerUnboundNotice 且本地副本零丢失', () async {
      final env = await _createPairedDualDevices(autoBroadcastRealtime: true);
      final alice = env.alice;
      final bob = env.bob;

      // 写入丰富双人回忆并开启同屏。
      await alice.addPhoto(
        photoId: 'p_mem_1',
        albumId: 'alb_mem',
        caption: '海边夕阳',
      );
      await alice.appendExchangeDiary(
        photoId: 'p_mem_1',
        text: '这天风很大但很开心',
      );
      await alice.upsertPinNote(
        noteId: 'pin_mem_1',
        photoId: 'p_mem_1',
        normalizedX: 0.4,
        normalizedY: 0.6,
        text: '远处的帆船',
      );
      await alice.upsertBucketPerspective(
        bucketItemId: 'bucket_sea',
        note: '一起听海浪',
      );
      await alice.broadcastCoViewState(
        sessionId: 'cv_before_unbind',
        activeAlbumId: 'alb_mem',
        activePhotoId: 'p_mem_1',
      );
      await alice.syncNow();
      await bob.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(bob.isPaired, isTrue);
      expect(bob.coViewState, isNotNull);
      expect(bob.mergeEngine.photos.containsKey('p_mem_1'), isTrue);

      // A 单方面体面解绑：先推送加密 spaceUnbind 再断网清密钥。
      env.clock.advance(5000);
      await alice.gracefulUnbind(
        keepCompleteLocalCopy: true,
        reason: '各自珍藏这段回忆',
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // 验证 A 端收口（已调用上行 notifySpaceUnbound 落墓碑并记入本地哈希墓碑）。
      expect(alice.isPaired, isFalse);
      expect(alice.syncStatus, CoupleSyncStatus.soloOffline);
      expect(alice.localUnboundSpaceHashes, isNotEmpty);
      expect(
        alice.localUnboundSpaceHashes,
        contains(SyncCryptoHelper.lanSpaceIdHash('space_sea_film')),
      );
      expect(env.aliceTransport.notifyUnbindCallCount, 1);
      expect(env.hub.isSpaceUnbound('space_sea_film'), isTrue);
      expect(alice.hasUnreadPartnerUnboundNotice, isFalse);

      // 验证 B 端实时自动优雅收口！
      expect(bob.isPaired, isFalse);
      expect(bob.pairingState, CouplePairingState.unboundLocalCopy);
      expect(bob.syncStatus, CoupleSyncStatus.soloOffline);
      expect(bob.coViewState, isNull);
      expect(bob.activeTransport, isNull);
      expect(bob.hasUnreadPartnerUnboundNotice, isTrue);

      final notice = bob.partnerUnboundNotice!;
      expect(notice.spaceId, 'space_sea_film');
      expect(notice.spaceTitle, '海风与胶片');
      expect(notice.initiatorMemberId, alice.myMemberId);
      expect(notice.initiatorDisplayName, '林晚');
      expect(notice.viaOfflineTombstone, isFalse);
      expect(notice.acknowledged, isFalse);
      expect(notice.keepCompleteLocalCopy, isTrue);
      expect(notice.reason, '各自珍藏这段回忆');

      // 序列化持久化必须保留未读通知。
      final roundTripSpace = CoupleSpace.fromJson(
        jsonDecode(jsonEncode(bob.space.toJson())) as Map<String, dynamic>,
      );
      expect(roundTripSpace.partnerUnboundNotice, equals(notice));

      // 动态信箱必须记录清晰 spaceUnbound 活动。
      expect(
        bob.aggregatedActivities.any(
          (e) =>
              e.kind == CoupleActivityKind.spaceUnbound &&
              e.summaryText.contains('林晚'),
        ),
        isTrue,
      );

      // B 确认阅知后未读态消隐。
      bob.acknowledgePartnerUnboundNotice();
      expect(bob.hasUnreadPartnerUnboundNotice, isFalse);
      expect(bob.partnerUnboundNotice!.acknowledged, isTrue);

      // B 本地全部照片/日记/批注/百事志副本 100% 完整留存，且恢复 0 外联休眠。
      expect(bob.mergeEngine.photos.containsKey('p_mem_1'), isTrue);
      expect(bob.mergeEngine.diaryEntriesForPhoto('p_mem_1').length, 1);
      expect(bob.mergeEngine.pinNotesForPhoto('p_mem_1').length, 1);
      expect(bob.mergeEngine.bucketRecords.containsKey('bucket_sea'), isTrue);

      final bytesAfterUnbind = bob.trafficAudit.totalBytes;
      final syncAfter = await bob.syncNow();
      expect(syncAfter.executed, isFalse);
      expect(bob.trafficAudit.totalBytes, bytesAfterUnbind);

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      alice.dispose();
      bob.dispose();
    });

    test('B 离线期间 A 解绑 -> B 恢复上线拉取解绑信封自动收口（viaOfflineTombstone=true）', () async {
      final env = await _createPairedDualDevices(autoBroadcastRealtime: true);
      final alice = env.alice;
      final bob = env.bob;

      await alice.addPhoto(photoId: 'p_off_1', albumId: 'alb_off');
      await alice.syncNow();
      await bob.syncNow();

      // B 断网离线。
      env.hub.setDeviceOffline(bob.myDeviceId, true);
      await alice.gracefulUnbind(keepCompleteLocalCopy: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // B 仍离线期间尚未收到解绑包。
      expect(bob.isPaired, isTrue);

      // B 重新上线执行 syncNow 拉取加密解绑包，立刻自动优雅收口！
      env.hub.setDeviceOffline(bob.myDeviceId, false);
      await bob.syncNow();

      expect(bob.isPaired, isFalse);
      expect(bob.syncStatus, CoupleSyncStatus.soloOffline);
      expect(bob.hasUnreadPartnerUnboundNotice, isTrue);
      expect(bob.partnerUnboundNotice!.viaOfflineTombstone, isTrue);
      expect(bob.partnerUnboundNotice!.initiatorDisplayName, '林晚');
      expect(bob.mergeEngine.photos.containsKey('p_off_1'), isTrue);

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      alice.dispose();
      bob.dispose();
    });

    test('无解绑信封仅命中 410 SPACE_UNBOUND 墓碑时，B 重连/拉取立即触发收口并补全伴侣昵称', () async {
      final env = await _createPairedDualDevices(autoBroadcastRealtime: false);
      final bob = env.bob;

      await env.alice.addPhoto(photoId: 'p_tomb_1', albumId: 'alb_tomb');
      await env.alice.syncNow();
      await bob.syncNow();

      // 模拟局域网/云端仅留存 410 SPACE_UNBOUND 墓碑（无在线信封）。
      env.hub.markSpaceUnbound(
        spaceId: bob.space.spaceId,
        broadcastToOnlinePeers: false,
        reason: 'HTTP 410 SPACE_UNBOUND',
      );

      final summary = await bob.syncNow();
      expect(summary.skippedReason, 'partner_unbound');
      expect(bob.isPaired, isFalse);
      expect(bob.pairingState, CouplePairingState.unboundLocalCopy);
      expect(bob.syncStatus, CoupleSyncStatus.soloOffline);
      expect(bob.hasUnreadPartnerUnboundNotice, isTrue);
      expect(bob.partnerUnboundNotice!.viaOfflineTombstone, isTrue);
      expect(bob.partnerUnboundNotice!.initiatorMemberId, env.alice.myMemberId);
      expect(bob.partnerUnboundNotice!.initiatorDisplayName, '林晚');
      expect(bob.mergeEngine.photos.containsKey('p_tomb_1'), isTrue);

      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      env.alice.dispose();
      bob.dispose();
    });

    test('安全红队：伪造非伴侣 spaceUnbind 操作或非伴侣 RemoteUnbindSignal 必须被严格拦截', () async {
      final env = await _createPairedDualDevices(autoBroadcastRealtime: true);
      final bob = env.bob;
      final spaceId = bob.space.spaceId;

      // 1. 伪造外部攻击者发出的 RemoteUnbindSignal（memberId 不是当前伴侣）。
      env.hub.emitRemoteUnbindSignalTo(
        bob.myDeviceId,
        RemoteUnbindSignal(
          spaceId: spaceId,
          initiatorMemberId: 'member_evil_intruder',
          initiatorDisplayName: '冒充者',
          unboundAtMs: env.clock.nowMs,
          viaOfflineTombstone: false,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bob.isPaired, isTrue);
      expect(bob.partnerUnboundNotice, isNull);

      // 2. 伪造错误 spaceId 的 RemoteUnbindSignal。
      env.hub.emitRemoteUnbindSignalTo(
        bob.myDeviceId,
        RemoteUnbindSignal(
          spaceId: 'other_space_id',
          initiatorMemberId: env.alice.myMemberId,
          unboundAtMs: env.clock.nowMs,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bob.isPaired, isTrue);
      expect(bob.partnerUnboundNotice, isNull);

      // 3. 伪造带有效空间密钥但 authorMemberId/payload 身份冒充的 spaceUnbind 操作必须被严格拒绝！
      final spoofClock = _FakeClock(1760000000000);
      final spoofHub = MockSyncRelayHub(nowMsProvider: spoofClock.call);
      final realA = CoupleSpaceStore(
        initialMemberId: 'm_real_a',
        initialDeviceId: 'd_real_a',
        initialDisplayName: '林晚',
        nowMsProvider: spoofClock.call,
      );
      final realB = CoupleSpaceStore(
        initialMemberId: 'm_real_b',
        initialDeviceId: 'd_real_b',
        initialDisplayName: '周序',
        nowMsProvider: spoofClock.call,
      );
      final realInvite = await realA.createWaxPairingInvite(
        customSpaceId: 'spc_auth_check',
      );
      await realB.acceptWaxPairingInvite(realInvite);
      realA.completePairingWithPartner(
        partnerMemberId: realB.myMemberId,
        partnerDisplayName: '周序',
        partnerDeviceId: realB.myDeviceId,
        partnerPublicKeyB64: realB.myPublicKeyB64,
      );
      final realBTransport = spoofHub.attachDevice(deviceId: realB.myDeviceId);
      await realB.connectTransport(realBTransport);

      final fakeSenderTransport = spoofHub.attachDevice(
        deviceId: 'dev_intruder',
      );
      await fakeSenderTransport.connect(
        const SyncTransportConfig(
          spaceId: 'spc_auth_check',
          memberId: 'member_evil_intruder',
          deviceId: 'dev_intruder',
        ),
      );
      final spoofedUnbindOp = SyncOp(
        opId: 'op_spoof_unbind_valid_key',
        spaceId: 'spc_auth_check',
        authorMemberId: 'member_evil_intruder',
        deviceId: 'dev_intruder',
        hlc: HlcTimestamp(
          physicalMs: spoofClock.nowMs + 100,
          logicalCounter: 1,
          deviceId: 'dev_intruder',
        ),
        type: SyncOpType.spaceUnbind,
        entityId: 'spc_auth_check',
        payload: const <String, Object?>{
          'spaceId': 'spc_auth_check',
          'initiatorMemberId': 'member_evil_intruder',
          'initiatorDisplayName': '冒充者',
        },
      );
      // 哪怕使用完全真实的空间主密钥签发加密信封，也因非本空间伴侣身份被拦截！
      final spoofedEnvWithRealKey = SyncCryptoHelper.sealOps(
        envelopeId: 'env_spoof_unbind_real_key',
        spaceId: 'spc_auth_check',
        senderMemberId: 'member_evil_intruder',
        senderDeviceId: 'dev_intruder',
        keyVersion: 1,
        spaceKeyMaterial: realInvite.sharedSpaceKeyMaterial,
        ops: <SyncOp>[spoofedUnbindOp],
        sentAtMs: spoofClock.nowMs + 100,
      );
      await fakeSenderTransport.pushEnvelopes(<SyncEnvelopeV1>[
        spoofedEnvWithRealKey,
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(realB.isPaired, isTrue);
      expect(realB.partnerUnboundNotice, isNull);

      await fakeSenderTransport.dispose();
      await realBTransport.dispose();
      realA.dispose();
      realB.dispose();
      await env.aliceTransport.dispose();
      await env.bobTransport.dispose();
      env.alice.dispose();
      bob.dispose();
    });

    test('gracefulUnbind 先发解绑并向原生通道登记仅含哈希的 markSpaceUnboundTombstone 再清密钥', () async {
      const channel = MethodChannel(
        'couple_photo_prototype/couple_sync_test_unbind_order',
      );
      final callLog = <String>[];
      String? recordedHash;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            callLog.add(call.method);
            final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
            if (call.method == 'markSpaceUnboundTombstone') {
              recordedHash = args['spaceIdHash']?.toString();
              return true;
            }
            if (call.method == 'clearSpaceMasterKey') {
              return true;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final clock = _FakeClock(1760000000000);
      final alice = CoupleSpaceStore(
        initialMemberId: 'm_order_a',
        initialDeviceId: 'd_order_a',
        syncChannel: channel,
        nowMsProvider: clock.call,
      );
      await alice.createWaxPairingInvite(customSpaceId: 'spc_secret_plain_id');
      alice.completePairingWithPartner(
        partnerMemberId: 'm_order_b',
        partnerDisplayName: '周序',
        partnerDeviceId: 'd_order_b',
        partnerPublicKeyB64: 'PUB_B',
      );

      callLog.clear();
      await alice.gracefulUnbind();

      expect(callLog, contains('markSpaceUnboundTombstone'));
      expect(callLog, contains('clearSpaceMasterKey'));
      expect(
        callLog.indexOf('markSpaceUnboundTombstone'),
        lessThan(callLog.indexOf('clearSpaceMasterKey')),
      );
      expect(recordedHash, isNotNull);
      expect(recordedHash!.length, 32);
      expect(recordedHash!.contains('spc_secret_plain_id'), isFalse);
      expect(
        recordedHash,
        equals(SyncCryptoHelper.lanSpaceIdHash('spc_secret_plain_id')),
      );

      alice.dispose();
    });

    test('标准 FIPS 180-4 SHA-256 官方向量与 lanSpaceIdHash（32-hex 跨端对齐 Kotlin）', () {
      // NIST FIPS 180-4 官方标准测试向量：空串、"abc"、56 字节双分组跨块消息。
      expect(
        SyncCryptoHelper.sha256Hex(''),
        equals(
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
        ),
      );
      expect(
        SyncCryptoHelper.sha256Hex('abc'),
        equals(
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        ),
      );
      expect(
        SyncCryptoHelper.sha256Hex(
          'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
        ),
        equals(
          '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
        ),
      );
      expect(
        SyncCryptoHelper.lanSpaceIdHash('abc'),
        equals('ba7816bf8f01cfea414140de5dae2223'),
      );
      expect(SyncCryptoHelper.lanSpaceIdHash('spc_test_01').length, 32);
    });
  });
}
