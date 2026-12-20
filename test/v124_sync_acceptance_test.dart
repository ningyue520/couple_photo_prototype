import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/mock_sync_transport.dart';

class _ControlledPull extends MockDualDeviceTransport {
  _ControlledPull({required super.hub, required super.deviceId});

  SyncEnvelopeV1? envelope;
  List<SyncEnvelopeV1>? envelopes;
  bool nextHasMore = false;
  bool nextPartialFailure = false;
  String? fixedNextCursor;
  int pullCalls = 0;
  String? lastCursor;

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    pullCalls++;
    lastCursor = sinceCursor;
    final list = envelopes ?? (envelope == null ? <SyncEnvelopeV1>[] : [envelope!]);
    return SyncPullResult(
      envelopes: list,
      nextCursor: fixedNextCursor ?? (list.isEmpty ? null : 'cursor-after-envelope'),
      hasMore: nextHasMore,
      partialFailure: nextPartialFailure,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(syncChannel, (call) async {
      if (call.method == 'loadSpaceMasterKey') return {'hasKey': true};
      throw MissingPluginException();
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(syncChannel, null));

  test(
    'projection failure does not acknowledge the incoming envelope',
    () async {
      final alice = CoupleSpaceStore(
        initialMemberId: 'alice',
        initialDeviceId: 'dev_a',
        enableDiskPersistence: false,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'bob',
        initialDeviceId: 'dev_b',
        enableDiskPersistence: false,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await alice.load();
      await bob.load();
      final invite = await alice.createWaxPairingInvite(
        customSpaceId: 'space_acceptance',
      );
      await bob.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
      alice.completePairingWithPartner(
        partnerMemberId: bob.myMemberId,
        partnerDisplayName: 'Bob',
        partnerDeviceId: bob.myDeviceId,
        partnerPublicKeyB64: bob.myPublicKeyB64,
      );
      final hub = MockSyncRelayHub();
      final sender = MockDualDeviceTransport(hub: hub, deviceId: 'dev_b');
      final receiver = _ControlledPull(hub: hub, deviceId: 'dev_a');
      await bob.connectTransport(
        sender,
        configOverride: SyncTransportConfig(
          spaceId: bob.space.spaceId,
          memberId: bob.myMemberId,
          deviceId: 'dev_b',
        ),
      );
      await alice.connectTransport(
        receiver,
        configOverride: SyncTransportConfig(
          spaceId: alice.space.spaceId,
          memberId: alice.myMemberId,
          deviceId: 'dev_a',
        ),
      );
      await bob.submitCustomOp(
        SyncOp(
          opId: 'projection-op',
          spaceId: bob.space.spaceId,
          entityId: 'photo-1',
          type: SyncOpType.photoUpsert,
          hlc: HlcTimestamp(
            physicalMs: DateTime.now().millisecondsSinceEpoch,
            logicalCounter: 1,
            deviceId: 'dev_b',
          ),
          authorMemberId: 'bob',
          deviceId: 'dev_b',
          payload: {'albumId': 'shared', 'sha256': 'a' * 64, 'layer': 'shared'},
        ),
      );
      await bob.syncNow();
      receiver.envelope = hub.observedEnvelopes.last;
      alice.onPersistRemoteProjections = () async => true;
      var projectionAttempts = 0;
      var projectionApplied = false;
      void failingProjection(List<SyncOp> _) {
        projectionAttempts++;
        if (projectionAttempts < 3) throw StateError('projection failed');
        projectionApplied = true;
      }

      var completedCalls = 0;
      alice.addRemoteOpsAppliedListener((_) => completedCalls++);
      alice.addRemoteOpsAppliedListener(failingProjection);
      final first = await alice.syncNow();
      expect(first.hasPendingRemoteWork, isTrue);
      expect(first.errorMessage, isNotNull);
      final second = await alice.syncNow();
      expect(second.hasPendingRemoteWork, isTrue);
      final retry = await alice.syncNow();
      expect(receiver.lastCursor, isNot('cursor-after-envelope'));
      expect(projectionApplied, isTrue);
      expect(completedCalls, 1);
      expect(retry.hasPendingRemoteWork, isFalse);
    },
  );

  test(
    'S01/S02: same-envelope unbind takes precedence over failing projection, persists cleanly, and reconnect does not replay stale failed closures',
    () async {
      final savedSnapshots = <String>[];
      var allowSaveSnapshot = false;
      messenger.setMockMethodCallHandler(syncChannel, (call) async {
        if (call.method == 'loadSpaceMasterKey') return {'hasKey': true};
        if (call.method == 'saveCoupleSpaceSnapshot' && allowSaveSnapshot) {
          final args = (call.arguments as Map).cast<String, Object?>();
          savedSnapshots.add(args['json'] as String? ?? '');
          return {'ok': true};
        }
        if (call.method == 'markSpaceUnboundTombstone' ||
            call.method == 'clearSpaceMasterKey' ||
            call.method == 'forceResetOrphanExclusiveBindingLock' ||
            call.method == 'clearDeviceRevocationMarker' ||
            call.method == 'persistDeviceRevocationMarker') {
          return {'ok': true};
        }
        throw MissingPluginException();
      });

      final alice = CoupleSpaceStore(
        initialMemberId: 'alice',
        initialDeviceId: 'dev_a',
        enableDiskPersistence: true,
        allowPureMemoryCryptoFallback: true,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'bob',
        initialDeviceId: 'dev_b',
        enableDiskPersistence: false,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await alice.load();
      await bob.load();
      final invite = await alice.createWaxPairingInvite(
        customSpaceId: 'space_s02_unbind',
      );
      await bob.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
      alice.completePairingWithPartner(
        partnerMemberId: bob.myMemberId,
        partnerDisplayName: 'Bob',
        partnerDeviceId: bob.myDeviceId,
        partnerPublicKeyB64: bob.myPublicKeyB64,
      );

      final hub = MockSyncRelayHub();
      final sender = MockDualDeviceTransport(hub: hub, deviceId: 'dev_b');
      final receiver = _ControlledPull(hub: hub, deviceId: 'dev_a');
      await alice.connectTransport(
        receiver,
        configOverride: SyncTransportConfig(
          spaceId: alice.space.spaceId,
          memberId: alice.myMemberId,
          deviceId: 'dev_a',
        ),
      );

      // 构造同包同时包含业务更新与合法 spaceUnbind（先在未连 transport 时入队两条，再连接并一次性 syncNow 封入同一信封）
      final now = DateTime.now().millisecondsSinceEpoch;
      final bizOp = SyncOp(
        opId: 'op_biz_before_unbind',
        spaceId: bob.space.spaceId,
        entityId: 'photo_s02',
        type: SyncOpType.photoUpsert,
        hlc: HlcTimestamp(physicalMs: now, logicalCounter: 1, deviceId: 'dev_b'),
        authorMemberId: 'bob',
        deviceId: 'dev_b',
        payload: {'albumId': 'shared', 'sha256': 'b' * 64, 'layer': 'shared'},
      );
      final unbindOp = SyncOp(
        opId: 'op_partner_unbind',
        spaceId: bob.space.spaceId,
        entityId: bob.space.spaceId,
        type: SyncOpType.spaceUnbind,
        hlc: HlcTimestamp(physicalMs: now + 1, logicalCounter: 2, deviceId: 'dev_b'),
        authorMemberId: 'bob',
        deviceId: 'dev_b',
        payload: {'initiatorDisplayName': 'Bob', 'spaceTitle': bob.space.spaceName},
      );
      await bob.submitCustomOp(bizOp);
      await bob.submitCustomOp(unbindOp);
      await bob.connectTransport(
        sender,
        configOverride: SyncTransportConfig(
          spaceId: bob.space.spaceId,
          memberId: bob.myMemberId,
          deviceId: 'dev_b',
        ),
      );
      await bob.syncNow();
      final mixedEnv = hub.observedEnvelopes.last;

      var throwingCalls = 0;
      alice.onPersistRemoteProjections = () async => false; // 模拟宿主写盘失败，验证解绑快照不被旧 revision 阻断
      alice.addRemoteOpsAppliedListener((_) {
        throwingCalls++;
        throw StateError('ui projection failed');
      });

      savedSnapshots.clear();
      allowSaveSnapshot = true;
      receiver.envelope = mixedEnv;
      final summary = await alice.syncNow();
      expect(summary.skippedReason, 'partner_unbound');
      expect(alice.isPaired, isFalse);
      // 关键：解绑快照必须成功落盘（说明 _remoteProjectionRevision 已与 _pendingProjections 同步清理）
      expect(savedSnapshots, isNotEmpty);
      expect(throwingCalls, 1);

      // 重建新实例验证同空间重连/换空间，且确认旧会话加密包不被新空间接受
      allowSaveSnapshot = false;
      final aliceReconnected = CoupleSpaceStore(
        initialMemberId: 'alice',
        initialDeviceId: 'dev_a',
        enableDiskPersistence: false,
      );
      addTearDown(aliceReconnected.dispose);
      await aliceReconnected.load();
      final invite2 = await aliceReconnected.createWaxPairingInvite(
        customSpaceId: 'space_s02_unbind',
      );
      final bob2 = CoupleSpaceStore(
        initialMemberId: 'bob',
        initialDeviceId: 'dev_b2',
        enableDiskPersistence: false,
      );
      addTearDown(bob2.dispose);
      await bob2.load();
      await bob2.acceptWaxPairingInvite(invite2, myDisplayName: 'Bob');
      aliceReconnected.completePairingWithPartner(
        partnerMemberId: bob2.myMemberId,
        partnerDisplayName: 'Bob',
        partnerDeviceId: bob2.myDeviceId,
        partnerPublicKeyB64: bob2.myPublicKeyB64,
      );
      expect(aliceReconnected.isPaired, isTrue);
      final receiver2 = _ControlledPull(hub: hub, deviceId: 'dev_a');
      await aliceReconnected.connectTransport(
        receiver2,
        configOverride: SyncTransportConfig(
          spaceId: aliceReconnected.space.spaceId,
          memberId: aliceReconnected.myMemberId,
          deviceId: 'dev_a',
        ),
      );
      receiver2.envelope = mixedEnv;
      final oldSessionSummary = await aliceReconnected.syncNow();
      expect(oldSessionSummary.appliedRemoteOpCount, 0);
      expect(aliceReconnected.isPaired, isTrue);
      expect(throwingCalls, 1);
    },
  );

  test(
    'S03: blocked saveCoupleSpaceSnapshot(A) -> mutate B -> dispose persists B after A, and freeze waits for in-flight save',
    () async {
      final firstSaveStarted = Completer<void>();
      final releaseFirstSave = Completer<void>();
      final persistedPayloads = <String>[];
      var saveCount = 0;
      messenger.setMockMethodCallHandler(syncChannel, (call) async {
        if (call.method == 'loadSpaceMasterKey') return {'hasKey': true};
        if (call.method == 'loadCoupleSpaceSnapshot') {
          return {'exists': false, 'json': null};
        }
        if (call.method == 'saveCoupleSpaceSnapshot') {
          saveCount++;
          final currentCall = saveCount;
          final args = (call.arguments as Map).cast<String, Object?>();
          final jsonStr = args['json'] as String? ?? '';
          if (currentCall == 1) {
            if (!firstSaveStarted.isCompleted) firstSaveStarted.complete();
            await releaseFirstSave.future;
          }
          persistedPayloads.add(jsonStr);
          return {'ok': true};
        }
        return null;
      });

      final store = CoupleSpaceStore(
        initialMemberId: 'alice',
        initialDeviceId: 'dev_a',
        enableDiskPersistence: true,
      );
      await store.load();

      // 触发 A 保存并阻塞
      store.setBandwidthPolicy(SyncBandwidthPolicy.metadataOnly);
      final flushA = store.flushChanges();
      await firstSaveStarted.future;

      // 在 A 阻塞期间修改为 B 并调用 dispose()
      store.setBandwidthPolicy(SyncBandwidthPolicy.wifiFullMirror);
      store.dispose();
      releaseFirstSave.complete();
      await flushA;
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(persistedPayloads.length, greaterThanOrEqualTo(2));
      final lastMap = jsonDecode(persistedPayloads.last) as Map<String, dynamic>;
      final spaceMap = lastMap['space'] as Map<String, dynamic>;
      expect(spaceMap['bandwidthPolicy'], SyncBandwidthPolicy.wifiFullMirror.storageValue);

      // 另测 beginExclusiveStorageFreeze 等待在途写入完成
      final freezeStart = Completer<void>();
      final freezeRelease = Completer<void>();
      var freezeSaveFinished = false;
      messenger.setMockMethodCallHandler(syncChannel, (call) async {
        if (call.method == 'loadSpaceMasterKey') return {'hasKey': true};
        if (call.method == 'loadCoupleSpaceSnapshot') {
          return {'exists': false, 'json': null};
        }
        if (call.method == 'saveCoupleSpaceSnapshot') {
          if (!freezeStart.isCompleted) freezeStart.complete();
          await freezeRelease.future;
          freezeSaveFinished = true;
          return {'ok': true};
        }
        return null;
      });
      final store2 = CoupleSpaceStore(
        initialMemberId: 'alice2',
        initialDeviceId: 'dev_a2',
        enableDiskPersistence: true,
      );
      addTearDown(store2.dispose);
      await store2.load();
      store2.setBandwidthPolicy(SyncBandwidthPolicy.metadataOnly);
      final inFlight = store2.flushChanges();
      await freezeStart.future;
      var freezeCompleted = false;
      final freezeFuture = store2.beginExclusiveStorageFreeze().then((_) {
        freezeCompleted = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(freezeCompleted, isFalse);
      freezeRelease.complete();
      await Future.wait(<Future<Object?>>[inFlight, freezeFuture]);
      expect(freezeSaveFinished, isTrue);
      expect(freezeCompleted, isTrue);
    },
  );

  test(
    'S04 & S14: exact 2-round pure replay exit, empty hasMore stagnation reports pending work, and 100-op batch replay applies cleanly',
    () async {
      final alice = CoupleSpaceStore(
        initialMemberId: 'alice',
        initialDeviceId: 'dev_a',
        enableDiskPersistence: false,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'bob',
        initialDeviceId: 'dev_b',
        enableDiskPersistence: false,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await alice.load();
      await bob.load();
      final invite = await alice.createWaxPairingInvite(
        customSpaceId: 'space_s04_s14',
      );
      await bob.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
      alice.completePairingWithPartner(
        partnerMemberId: bob.myMemberId,
        partnerDisplayName: 'Bob',
        partnerDeviceId: bob.myDeviceId,
        partnerPublicKeyB64: bob.myPublicKeyB64,
      );
      final hub = MockSyncRelayHub();
      final sender = MockDualDeviceTransport(hub: hub, deviceId: 'dev_b');
      final receiver = _ControlledPull(hub: hub, deviceId: 'dev_a');
      await alice.connectTransport(
        receiver,
        configOverride: SyncTransportConfig(
          spaceId: alice.space.spaceId,
          memberId: alice.myMemberId,
          deviceId: 'dev_a',
        ),
      );

      // 1. 批量回放 100 条真实业务 ops（S14）
      final baseMs = DateTime.now().millisecondsSinceEpoch;
      for (var i = 0; i < 100; i++) {
        await bob.submitCustomOp(
          SyncOp(
            opId: 'batch_100_op_$i',
            spaceId: bob.space.spaceId,
            entityId: 'photo_100_$i',
            type: SyncOpType.photoUpsert,
            hlc: HlcTimestamp(physicalMs: baseMs + i, logicalCounter: i + 1, deviceId: 'dev_b'),
            authorMemberId: 'bob',
            deviceId: 'dev_b',
            payload: <String, dynamic>{
              'albumId': 'shared_100',
              'sha256': i.toRadixString(16).padLeft(64, '0'),
              'layer': 'shared',
            },
          ),
        );
      }
      final beforeCount = hub.observedEnvelopes.length;
      await bob.connectTransport(
        sender,
        configOverride: SyncTransportConfig(
          spaceId: bob.space.spaceId,
          memberId: bob.myMemberId,
          deviceId: 'dev_b',
        ),
      );
      await bob.syncNow();
      final batchEnvs = hub.observedEnvelopes.sublist(beforeCount);
      expect(batchEnvs, isNotEmpty);
      receiver.envelopes = batchEnvs;
      receiver.fixedNextCursor = 'cursor-100';
      receiver.nextHasMore = false;
      var notifyCount = 0;
      alice.addListener(() => notifyCount++);
      final r100 = await alice.syncNow();
      expect(r100.appliedRemoteOpCount, 100);
      expect(r100.hasPendingRemoteWork, isFalse);
      expect(alice.mergeEngine.photos.length, 100);
      expect(notifyCount, lessThanOrEqualTo(20));

      // 2. S04：已有游标纯重放 + hasMore=true -> 精确 2 轮退出
      receiver.pullCalls = 0;
      receiver.nextHasMore = true;
      receiver.fixedNextCursor = 'cursor-100'; // 游标不变，纯重放
      final replayRes = await alice.syncNow();
      expect(receiver.pullCalls, 2);
      expect(replayRes.appliedRemoteOpCount, 0);
      expect(replayRes.hasPendingRemoteWork, isTrue);
      expect(replayRes.errorMessage, 'stagnant_replay_page');
      expect(alice.space.syncStatus, CoupleSyncStatus.pendingOfflineQueue);

      receiver.nextHasMore = false;
      final terminal = await alice.syncNow();
      expect(terminal.hasPendingRemoteWork, isFalse);
      expect(terminal.errorMessage, isNull);

      // 3. S04：空信封 + hasMore=true + 游标未前进 -> 绝不误报完成
      receiver.pullCalls = 0;
      receiver.envelope = null;
      receiver.envelopes = const <SyncEnvelopeV1>[];
      receiver.nextHasMore = true;
      receiver.fixedNextCursor = 'cursor-100';
      final emptyStagnant = await alice.syncNow();
      expect(emptyStagnant.hasPendingRemoteWork, isTrue);
      expect(emptyStagnant.errorMessage, isNotNull);

      receiver.pullCalls = 0;
      receiver.fixedNextCursor = 'cursor-101';
      final advanced = await alice.syncNow();
      expect(receiver.pullCalls, 2);
      expect(receiver.lastCursor, 'cursor-101');
      expect(advanced.hasPendingRemoteWork, isTrue);

      // 4. S04：partialFailure=true -> 不误报完成
      receiver.pullCalls = 0;
      receiver.envelopes = batchEnvs;
      receiver.nextHasMore = false;
      receiver.nextPartialFailure = true;
      final partialRes = await alice.syncNow();
      expect(partialRes.hasPendingRemoteWork, isTrue);
    },
  );
}
