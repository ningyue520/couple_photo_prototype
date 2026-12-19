import 'dart:async';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_merge_engine.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'helpers/mock_sync_transport.dart';

class _LanLikeTransport extends MockDualDeviceTransport {
  _LanLikeTransport({required super.hub, required super.deviceId});

  @override
  SyncTransportKind get kind => SyncTransportKind.lan;
}

class _TestClock {
  _TestClock(this.nowMs);
  int nowMs;
  int call() => nowMs;
  void advance(int deltaMs) => nowMs += deltaMs;
}

class _DeviceNode {
  _DeviceNode({
    required this.library,
    required this.interaction,
    required this.rituals,
    required this.space,
    required this.bridge,
    required this.transport,
  });

  final AlbumLibraryStore library;
  final MemoryInteractionStore interaction;
  final RitualsStore rituals;
  final CoupleSpaceStore space;
  final CoupleLibraryBridge bridge;
  final MockDualDeviceTransport transport;

  Future<void> dispose() async {
    bridge.dispose();
    await transport.dispose();
    space.dispose();
    library.dispose();
    interaction.dispose();
    rituals.dispose();
  }
}

PhotoItem _makePhoto(
  String id, {
  String assetPath = 'assets/sample/demo.jpg',
  String caption = '海边散步',
  String location = '厦门',
  String dateLabel = '2026.05.20',
  String? sha256,
  int takenAtMs = 1779235200000,
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: '18:30',
    dateLabel: dateLabel,
    caption: caption,
    aspectHint: 'portrait',
    location: location,
    createdAtMs: takenAtMs,
    takenAtMs: takenAtMs,
    takenTimeSource: 'manual',
    sha256: sha256,
  );
}

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#2A2220',
      secondaryHex: '#3A2E2B',
      highlightHex: '#DDA8B3',
      isLight: false,
    );

Future<({_DeviceNode alice, _DeviceNode bob, MockSyncRelayHub hub, _TestClock clock})>
_createPairedBridgeNodes({int startMs = 1765000000000}) async {
  final clock = _TestClock(startMs);
  final hub = MockSyncRelayHub(nowMsProvider: clock.call);

  final aliceLib = AlbumLibraryStore(
    extractPalette: _stubPalette,
    useDetailedStorage: false,
  );
  final bobLib = AlbumLibraryStore(
    extractPalette: _stubPalette,
    useDetailedStorage: false,
  );
  final aliceInt = MemoryInteractionStore(useDetailedStorage: false);
  final bobInt = MemoryInteractionStore(useDetailedStorage: false);
  final aliceRituals = RitualsStore();
  final bobRituals = RitualsStore();

  final aliceSpace = CoupleSpaceStore(
    initialMemberId: 'member_alice',
    initialDeviceId: 'dev_alice_phone',
    initialDisplayName: '林晚',
    initialDeviceName: '林晚的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: clock.call,
  );
  final bobSpace = CoupleSpaceStore(
    initialMemberId: 'member_bob',
    initialDeviceId: 'dev_bob_tablet',
    initialDisplayName: '周序',
    initialDeviceName: '周序的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: clock.call,
  );

  final invite = await aliceSpace.createWaxPairingInvite(
    spaceName: '同框双人相册',
    customSpaceId: 'spc_bridge_e2e',
  );
  await bobSpace.acceptWaxPairingInvite(invite, myDisplayName: '周序');
  aliceSpace.completePairingWithPartner(
    partnerMemberId: bobSpace.myMemberId,
    partnerDisplayName: '周序',
    partnerDeviceId: bobSpace.myDeviceId,
    partnerPublicKeyB64: bobSpace.myPublicKeyB64,
  );

  final aliceTransport = hub.attachDevice(deviceId: aliceSpace.myDeviceId);
  final bobTransport = hub.attachDevice(deviceId: bobSpace.myDeviceId);
  await aliceSpace.connectTransport(aliceTransport);
  await bobSpace.connectTransport(bobTransport);

  final aliceBridge = CoupleLibraryBridge(
    libraryStore: aliceLib,
    coupleSpaceStore: aliceSpace,
    interactionStore: aliceInt,
    ritualsStore: aliceRituals,
  );
  final bobBridge = CoupleLibraryBridge(
    libraryStore: bobLib,
    coupleSpaceStore: bobSpace,
    interactionStore: bobInt,
    ritualsStore: bobRituals,
  );

  return (
    alice: _DeviceNode(
      library: aliceLib,
      interaction: aliceInt,
      rituals: aliceRituals,
      space: aliceSpace,
      bridge: aliceBridge,
      transport: aliceTransport,
    ),
    bob: _DeviceNode(
      library: bobLib,
      interaction: bobInt,
      rituals: bobRituals,
      space: bobSpace,
      bridge: bobBridge,
      transport: bobTransport,
    ),
    hub: hub,
    clock: clock,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 为存储通道提供轻量内存回执，保证 softDeletePhotos 等持久化事务在单测中直接落盘成功。
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  setUp(() {
    final memoryFiles = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, (call) async {
          final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
          final fileName = args['fileName']?.toString() ?? '';
          switch (call.method) {
            case 'read':
              return memoryFiles[fileName];
            case 'readDetailed':
              return <String, Object?>{
                'ok': true,
                'content': memoryFiles[fileName],
              };
            case 'write':
              memoryFiles[fileName] = args['content']?.toString() ?? '';
              return true;
            case 'writeDetailed':
              memoryFiles[fileName] = args['content']?.toString() ?? '';
              return <String, Object?>{'ok': true};
            default:
              return true;
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, null);
  });

  group('1. 单人未配对 0 开销、0 触发同步', () {
    test('未配对态本地相册建册/加图/拖拽/悄悄话绝不触发同步且 0 外联', () async {
      final hub = MockSyncRelayHub();
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final interaction = MemoryInteractionStore(useDetailedStorage: false);
      final space = CoupleSpaceStore(
        initialMemberId: 'solo_m',
        initialDeviceId: 'solo_d',
      );
      final bridge = CoupleLibraryBridge(
        libraryStore: lib,
        coupleSpaceStore: space,
        interactionStore: interaction,
      );

      final album = lib.createAlbum(
        title: '独行日记',
        initialPhotos: <PhotoItem>[
          _makePhoto('p1', caption: '晨光'),
          _makePhoto('p2', caption: '落日'),
        ],
      );
      lib.reorderAlbumPhotos(album.albumId, 1, 0);
      await bridge.addWhisperAndSync(
        albumId: album.albumId,
        photoId: 'p1',
        author: '我',
        text: '一个人的海边',
      );
      await bridge.flushPendingBridgeTasks();

      expect(bridge.isSyncActive, isFalse);
      expect(bridge.outboundMutationCount, 0);
      expect(space.trafficAudit.totalBytes, 0);
      expect(space.trafficAudit.soloModeZeroByteGuaranteed, isTrue);
      expect(hub.observedEnvelopes, isEmpty);

      bridge.dispose();
      space.dispose();
      lib.dispose();
      interaction.dispose();
    });
  });

  group('2. 双机端到端实时同步（建册/导图/悄悄话/留声/拖拽排序/百事志/胶囊/无回放死循环）', () {
    test('remote photo projection preserves the source clock time', () async {
      final pair = await _createPairedBridgeNodes();
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);
      final album = pair.alice.library.createAlbum(
        title: 'Photo time',
        initialPhotos: [
          _makePhoto('remote_photo_time').copyWith(
            timeLabel: '15:57',
            createdAtMs: DateTime(2026, 12, 9, 16, 10).millisecondsSinceEpoch,
            takenAtMs: DateTime(2026, 12, 9, 17, 57).millisecondsSinceEpoch,
          ),
        ],
      );

      await pair.alice.bridge.flushPendingBridgeTasks();
      await pair.alice.space.syncNow();
      await pair.bob.space.syncNow();
      expect(
        pair.bob.library.albumById(album.albumId)!.photos.single.timeLabel,
        '15:57',
      );
      final record = pair.bob.space.mergeEngine.photos['remote_photo_time']!;
      expect(SyncPhotoRecord.fromJson(record.toJson()).timeLabel, '15:57');
      final peerSnapshot = pair.alice.space.mergeEngine.exportFilteredSnapshotForPeer(
        isSameMemberDevice: false,
        myMemberId: pair.alice.space.myMemberId,
      );
      final recovered = CoupleSyncMergeEngine();
      recovered.mergeFilteredSnapshot(
        peerSnapshot,
        senderMemberId: pair.alice.space.myMemberId,
        myMemberId: pair.bob.space.myMemberId,
        allowedMemberIds: {pair.alice.space.myMemberId, pair.bob.space.myMemberId},
      );
      expect(recovered.photos['remote_photo_time']?.timeLabel, '15:57');

      pair.alice.library.updatePhotoMeta(
        albumId: album.albumId,
        photoId: 'remote_photo_time',
        timeLabel: '00:00',
      );
      await pair.alice.bridge.flushPendingBridgeTasks();
      await pair.alice.space.syncNow();
      await pair.bob.space.syncNow();
      final updated = pair.bob.library.albumById(album.albumId)!.photos.single;
      expect(updated.timeLabel, '00:00');
      expect(PhotoItem.fromJson(updated.toJson()).timeLabel, '00:00');
    });

    test('old remote snapshots recover the time and retain local labels', () {
      final photo = _makePhoto(
        'old_remote_photo',
        assetPath: 'sync://blob/old_remote_photo',
        takenAtMs: DateTime(2026, 12, 9, 9, 7).millisecondsSinceEpoch,
      ).copyWith(timeLabel: '00:00');
      final snapshot = photo.toJson()..remove('takenTimeSource');

      expect(PhotoItem.fromJson(snapshot).timeLabel, '09:07');
      expect(
        PhotoItem.fromJson({...snapshot, 'takenAtMs': null}).timeLabel,
        '09:07',
      );
      expect(
        PhotoItem.fromJson({...snapshot, 'timeLabel': '20:15'}).timeLabel,
        '20:15',
      );
      expect(
        PhotoItem.fromJson({
          ...snapshot,
          'assetPath': '/test/local.jpg',
        }).timeLabel,
        '00:00',
      );
      expect(
        PhotoItem.fromJson({
          ...snapshot,
          'takenAtMs': DateTime(2026, 12, 9).millisecondsSinceEpoch,
        }).timeLabel,
        '00:00',
      );
    });

    test('Android app data paths sync ordinary imports and reject private files', () async {
      final pair = await _createPairedBridgeNodes();
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);
      const root = '/data/user/0/com.withyou.couple_photo_prototype/files';
      pair.alice.library.createAlbum(
        title: 'Local Android imports',
        initialPhotos: [
          _makePhoto('ordinary_import', assetPath: '$root/user_photos/photo.jpg'),
          _makePhoto('vault_import', assetPath: '$root/vault/photo.wyv'),
          _makePhoto('backup_import', assetPath: '$root/user_photos/photo.withyou'),
          _makePhoto('traversal_import', assetPath: '$root/user_photos/../photo.jpg'),
        ],
      );

      await pair.alice.bridge.flushPendingBridgeTasks();
      await pair.alice.space.syncNow();
      await pair.bob.space.syncNow();
      expect(pair.bob.space.mergeEngine.photos.keys, ['ordinary_import']);
    });

    test('Alice 写入完整流程经 MockDualDeviceTransport 实时同步至 Bob 三大仓库且无回放环路', () async {
      final pair = await _createPairedBridgeNodes();
      final alice = pair.alice;
      final bob = pair.bob;

      // 1. Alice 在 AlbumLibraryStore 建共管相册并导入 3 张照片。
      final createdAlbum = alice.library.createAlbum(
        title: '京都秋枫',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _makePhoto('p_kyo_1', caption: '清水寺晨雾', sha256: 'sha_kyo_1'),
          _makePhoto('p_kyo_2', caption: '鸭川晚风', sha256: 'sha_kyo_2'),
          _makePhoto('p_kyo_3', caption: '伏见稻荷', sha256: 'sha_kyo_3'),
        ],
      );
      await alice.bridge.flushPendingBridgeTasks();

      // 2. Alice 修改配文、写悄悄话、挂载留声、拖拽将第 3 张排到第 1 位。
      alice.library.updatePhotoMeta(
        albumId: createdAlbum.albumId,
        photoId: 'p_kyo_2',
        caption: '鸭川晚风与热抹茶',
        location: '京都鸭川',
      );
      alice.library.reorderAlbumPhotos(createdAlbum.albumId, 2, 0);
      await alice.bridge.flushPendingBridgeTasks();

      await alice.bridge.addWhisperAndSync(
        albumId: createdAlbum.albumId,
        photoId: 'p_kyo_2',
        author: '林晚',
        text: '这杯抹茶超级暖手',
      );
      await alice.bridge.attachVoiceNoteAndSync(
        albumId: createdAlbum.albumId,
        photoId: 'p_kyo_2',
        voiceNote: const VoiceNoteAttachment(
          voiceFileName: 'vn_kyoto_20261110_01.m4a',
          durationMs: 14000,
          waveformBars: <double>[0.2, 0.5, 0.8, 0.4],
          recordedAtMs: 1765000010000,
          authorLabel: '林晚',
        ),
      );
      await alice.bridge.completeBucketWithPerspective(
        itemId: 'b_autumn_leaves',
        note: '一起在京都看满山红叶',
        linkedPhotoId: 'p_kyo_1',
      );
      await alice.bridge.deliverTimeCapsuleAndSync(
        title: '给明年秋天的我们',
        body: '记得再去吃鸭川旁的抹茶荞麦面',
        unlockAt: DateTime.fromMillisecondsSinceEpoch(
          pair.clock.nowMs + 30 * 24 * 60 * 60 * 1000,
        ),
        senderLabel: '林晚',
      );
      alice.library.addAnniversary(
        title: '京都相遇纪念',
        date: '2025.11.10',
        isPrimary: true,
      );
      await alice.bridge.flushPendingBridgeTasks();

      await alice.space.syncNow();
      await bob.space.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 验证 Bob 的 AlbumLibraryStore 收到相册、3 张图、更新后配文与拖拽后的准确顺序！
      final bobAlbum = bob.library.albumById(createdAlbum.albumId);
      expect(bobAlbum, isNotNull);
      expect(bobAlbum!.title, '京都秋枫');
      expect(
        bobAlbum.photos.map((p) => p.id).toList(),
        equals(<String>['p_kyo_3', 'p_kyo_1', 'p_kyo_2']),
      );
      final bobP2 = bobAlbum.photos.firstWhere((p) => p.id == 'p_kyo_2');
      expect(bobP2.caption, '鸭川晚风与热抹茶');
      expect(bobP2.location, '京都鸭川');

      // 验证悄悄话与语音留声同步到 Bob 的 MemoryInteractionStore。
      final bobWhispers = bob.interaction.userWhispersFor('p_kyo_2').toList();
      expect(bobWhispers.length, 1);
      expect(bobWhispers.first.text, '这杯抹茶超级暖手');
      final bobVoice = bob.interaction.voiceNoteFor('p_kyo_2');
      expect(bobVoice, isNotNull);
      expect(bobVoice!.voiceFileName, 'vn_kyoto_20261110_01.m4a');

      // 验证 100 事打卡与远程时间胶囊同步到 Bob 的 RitualsStore。
      expect(
        bob.rituals.bucketList.completions.containsKey('b_autumn_leaves'),
        isTrue,
      );
      expect(bob.rituals.state.parsedTimeCapsules.length, 1);
      expect(
        bob.rituals.state.parsedTimeCapsules.first.title,
        '给明年秋天的我们',
      );
      expect(bob.rituals.state.parsedTimeCapsules.first.isFromPartner, isTrue);

      // 验证纪念日同步到 Bob 的 AlbumLibraryStore。
      expect(
        bob.library.anniversaries.any((a) => a.title == '京都相遇纪念'),
        isTrue,
      );

      // 核心防死循环断言：Bob 回放远端所有操作后，outboundMutationCount 必须严格为 0！
      expect(bob.bridge.inboundReplayCount, greaterThan(0));
      expect(bob.bridge.outboundMutationCount, 0);

      await alice.dispose();
      await bob.dispose();
    });
  });

  group('3. 挚爱保护锁拦截删图改「仅我隐藏」与 sha256 跨机编年去重', () {
    test('删图触发金色挚爱保护锁后自动改走仅我隐藏，伴侣相册完好不受影响', () async {
      final pair = await _createPairedBridgeNodes();
      final alice = pair.alice;
      final bob = pair.bob;

      final album = alice.library.createAlbum(
        title: '双人挚爱册',
        initialPhotos: <PhotoItem>[
          _makePhoto('p_mutual', caption: '摩天轮夜景', sha256: 'sha_wheel'),
          _makePhoto('p_plain', caption: '随手拍路灯', sha256: 'sha_lamp'),
        ],
      );
      await alice.bridge.flushPendingBridgeTasks();
      await alice.bridge.toggleFavoriteHeart(
        albumId: album.albumId,
        photoId: 'p_mutual',
        liked: true,
      );
      await alice.space.syncNow();
      await bob.space.syncNow();

      await bob.bridge.toggleFavoriteHeart(
        albumId: album.albumId,
        photoId: 'p_mutual',
        liked: true,
      );
      await bob.space.syncNow();
      await alice.space.syncNow();

      expect(alice.space.dualHeartStateOf('p_mutual'), DualHeartState.mutual);

      // Alice 尝试删除金色双人挚爱，启用保护锁拦截并降级为「仅在我这里隐藏」。
      final delRes = await alice.bridge.requestDeletePhotoWithGuard(
        albumId: album.albumId,
        photoId: 'p_mutual',
        hideForMeWhenBlocked: true,
      );
      expect(delRes.deleted, isFalse);
      expect(delRes.blockedByProtectionLock, isTrue);
      expect(delRes.decision, DeleteGuardDecision.blockedByMutualFavoriteLock);
      expect(delRes.hiddenForMeOnly, isTrue);

      await alice.bridge.flushPendingBridgeTasks();
      await alice.space.syncNow();
      await bob.space.syncNow();

      // Alice 本地可见列表已隐藏 p_mutual，但 Bob 端相册 100% 完好可见！
      expect(
        alice.bridge
            .visibleAlbumPhotos(album.albumId)
            .any((p) => p.id == 'p_mutual'),
        isFalse,
      );
      expect(
        bob.library.albumById(album.albumId)!.photos.any(
          (p) => p.id == 'p_mutual',
        ),
        isTrue,
      );
      expect(
        bob.bridge
            .visibleAlbumPhotos(album.albumId)
            .any((p) => p.id == 'p_mutual'),
        isTrue,
      );

      // 普通未收藏照片允许软删进入共同回收站并同步至 Bob。
      final plainRes = await alice.bridge.requestDeletePhotoWithGuard(
        albumId: album.albumId,
        photoId: 'p_plain',
      );
      expect(plainRes.deleted, isTrue);
      await alice.space.syncNow();
      await bob.space.syncNow();
      expect(
        bob.library.albumById(album.albumId)!.photos.any(
          (p) => p.id == 'p_plain',
        ),
        isFalse,
      );

      await alice.dispose();
      await bob.dispose();
    });

    test('双端导入相同 sha256 照片按编年去重融合不产生重复图', () async {
      final pair = await _createPairedBridgeNodes();
      final alice = pair.alice;
      final bob = pair.bob;

      final album = alice.library.createAlbum(title: '合册去重测试');
      await alice.bridge.flushPendingBridgeTasks();
      await alice.space.syncNow();
      await bob.space.syncNow();

      // 断网并发导入同一 sha256 但本地 photoId 不同的照片。
      pair.hub.setDeviceOffline(alice.space.myDeviceId, true);
      pair.hub.setDeviceOffline(bob.space.myDeviceId, true);

      alice.library.addPhotoItemsToAlbum(album.albumId, <PhotoItem>[
        _makePhoto('p_a_same', caption: '同一张烟花', sha256: 'sha_firework_999'),
      ]);
      bob.library.addPhotoItemsToAlbum(album.albumId, <PhotoItem>[
        _makePhoto('p_b_same', caption: '同一张烟花', sha256: 'sha_firework_999'),
      ]);
      await alice.bridge.flushPendingBridgeTasks();
      await bob.bridge.flushPendingBridgeTasks();

      pair.hub.setDeviceOffline(alice.space.myDeviceId, false);
      pair.hub.setDeviceOffline(bob.space.myDeviceId, false);
      await alice.space.syncNow();
      await bob.space.syncNow();
      await alice.space.syncNow();

      expect(alice.library.albumById(album.albumId)!.photos.length, 1);
      expect(bob.library.albumById(album.albumId)!.photos.length, 1);

      await alice.dispose();
      await bob.dispose();
    });
  });

  group('4. 个人私享与暗室（Vault）100% 不外泄红线测试', () {
    test('私享相册与暗室路径（含编码变形）100% 拦截不外泄至伴侣与中继层', () async {
      final pair = await _createPairedBridgeNodes();
      final alice = pair.alice;
      final bob = pair.bob;

      // 1. 先建共管相册，往里尝试塞入 4 种暗室/穿越路径照片，必须全部硬拦截！
      final sharedAlbum = alice.library.createAlbum(title: '公开相册');
      await alice.bridge.flushPendingBridgeTasks();

      alice.library.addPhotoItemsToAlbum(sharedAlbum.albumId, <PhotoItem>[
        _makePhoto('p_ok', assetPath: 'assets/ok.jpg', caption: '正常照片'),
        _makePhoto('p_v1', assetPath: '/files/vault/secret_1.jpg'),
        _makePhoto('p_v2', assetPath: 'enc_item.wyvm'),
        _makePhoto('p_v3', assetPath: '%76ault/hidden_2.jpg'),
        _makePhoto('p_v4', assetPath: '../vault_header/x.png'),
      ]);
      await alice.bridge.flushPendingBridgeTasks();

      // 2. 建个人私享相册并设隔离层为 personal，后续新增照片与悄悄话绝不泄露给伴侣！
      final personalAlbum = alice.library.createAlbum(title: '个人草稿箱');
      await alice.bridge.flushPendingBridgeTasks();
      await alice.bridge.setAlbumIsolation(
        albumId: personalAlbum.albumId,
        layer: SpaceIsolationLayer.personal,
      );
      alice.library.addPhotoItemsToAlbum(personalAlbum.albumId, <PhotoItem>[
        _makePhoto('p_priv_1', caption: 'PRIVATE_NOTE_DO_NOT_SHARE'),
      ]);
      await alice.bridge.addWhisperAndSync(
        albumId: personalAlbum.albumId,
        photoId: 'p_priv_1',
        author: '林晚',
        text: 'ONLY_FOR_MYSELF',
      );
      await alice.bridge.flushPendingBridgeTasks();

      await alice.space.syncNow();
      await bob.space.syncNow();

      expect(alice.bridge.blockedVaultMutationCount, greaterThanOrEqualTo(4));
      final bobShared = bob.library.albumById(sharedAlbum.albumId)!;
      expect(bobShared.photos.map((p) => p.id).toList(), equals(<String>['p_ok']));

      // 个人私享照片绝不可出现在 Bob 端。
      final bobHasPrivatePhoto = bob.library.albums.any(
        (a) => a.photos.any((p) => p.id == 'p_priv_1'),
      );
      expect(bobHasPrivatePhoto, isFalse);
      expect(bob.interaction.userWhispersFor('p_priv_1'), isEmpty);

      // 中继层信封 0 暗室线索、0 私享明文。
      for (final env in pair.hub.observedEnvelopes) {
        expect(
          SyncSecurityGuard.isEnvelopeOpaque(
            env,
            forbiddenPlaintexts: const <String>[
              'PRIVATE_NOTE_DO_NOT_SHARE',
              'ONLY_FOR_MYSELF',
              'secret_1.jpg',
            ],
          ),
          isTrue,
        );
      }

      await alice.dispose();
      await bob.dispose();
    });
  });

  group('5. AlbumCrudHelper 纯逻辑拆骨单测', () {
    test('分类统计、sha256 去重、批量软删与局部精准回滚纯测', () {
      final a1 = AlbumModel(
        albumId: 'a1',
        title: '海边',
        date: '2026.05.20',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'p1',
        closingLine: '2 张',
        category: '旅行',
        createdAtMs: 100,
        photos: <PhotoItem>[
          _makePhoto('p1', sha256: 's1'),
          _makePhoto('p2', sha256: 's2'),
        ],
      );
      final a2 = AlbumModel(
        albumId: 'a2',
        title: '置顶回忆',
        date: '2026.06.01',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'p3',
        closingLine: '1 张',
        category: '日常',
        createdAtMs: 50,
        isPinned: true,
        photos: <PhotoItem>[_makePhoto('p3', sha256: 's3')],
      );

      // 置顶排序与分类统计。
      final sorted = AlbumCrudHelper.sortAlbums(<AlbumModel>[a1, a2]);
      expect(sorted.first.albumId, 'a2');
      final stats = AlbumCrudHelper.computeCategoryStats(
        sorted,
        const <String>['旅行', '日常'],
      );
      expect(stats['全部']!.albumCount, 2);
      expect(stats['全部']!.photoCount, 3);
      expect(stats['旅行']!.photoCount, 2);

      // sha256 去重。
      final dedupe = AlbumCrudHelper.deduplicatePhotosBySha256AndId(
        existing: a1.photos,
        incoming: <PhotoItem>[
          _makePhoto('p_dup_s1', sha256: 's1'),
          _makePhoto('p_new', sha256: 's_new'),
        ],
      );
      expect(dedupe.addedPhotos.map((p) => p.id).toList(), equals(<String>['p_new']));
      expect(dedupe.duplicatePhotoIds, contains('p_dup_s1'));
      expect(dedupe.canonicalIdByIncomingId['p_dup_s1'], 'p1');

      // 批量软删除规划 + 精准局部回滚。
      var seq = 0;
      final plan = AlbumCrudHelper.planSoftDeletePhotoBatch(
        albums: <AlbumModel>[a1, a2],
        groups: const <String, List<String>>{
          'a1': <String>['p1'],
        },
        nowMs: 1765000000000,
        batchId: 'batch_1',
        nextTrashId: () => 'tr_${++seq}',
      );
      expect(plan.createdTrashItems.length, 1);
      final mutatedA1 = plan.updatedAlbumsByIndex[0]!;
      expect(mutatedA1.photos.length, 1);
      expect(mutatedA1.coverPhotoId, 'p2');

      final rolledBack = AlbumCrudHelper.rollbackSoftDeleteAlbumDiff(
        mutatedA1,
        plan.albumDiffs.first,
      );
      expect(rolledBack.photos.map((p) => p.id).toList(), equals(<String>['p1', 'p2']));
      expect(rolledBack.coverPhotoId, 'p1');
    });
  });

  test(
    'in-flight and queued old space work cannot enter a new space',
    () async {
      final pair = await _createPairedBridgeNodes();
      final alice = pair.alice;
      final transport = _LanLikeTransport(
        hub: pair.hub,
        deviceId: 'lan_alice',
      );
      await alice.space.connectTransport(transport);
      final readStarted = Completer<void>();
      final releaseRead = Completer<void>();
      final encryptedSpaces = <String>[];
      const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(syncChannel, (call) async {
            if (call.method == 'buildSyncMediaBytes') {
              if (!readStarted.isCompleted) readStarted.complete();
              await releaseRead.future;
              return <String, Object?>{
                'ok': true,
                'bytes': Uint8List.fromList([1, 2, 3]),
              };
            }
            if (call.method == 'encryptChunk') {
              encryptedSpaces.add((call.arguments as Map)['spaceId'] as String);
              return <String, Object?>{'chunk': Uint8List(32)};
            }
            throw MissingPluginException();
          });
      addTearDown(() {
        if (!releaseRead.isCompleted) releaseRead.complete();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(syncChannel, null);
      });
      final oldAlbum = alice.library.createAlbum(
        title: 'Old private album',
        initialPhotos: [
          _makePhoto('blocked_old_photo', assetPath: '/private/old.jpg'),
        ],
      );
      await readStarted.future.timeout(const Duration(seconds: 5));
      final queuedAlbum = alice.library.createAlbum(title: 'Queued old album');
      await alice.space.gracefulUnbind();
      final invite = await alice.space.createWaxPairingInvite(
        customSpaceId: 'new_space',
      );
      final charlie = CoupleSpaceStore(
        initialMemberId: 'charlie',
        nowMsProvider: pair.clock.call,
      );
      await charlie.acceptWaxPairingInvite(invite);
      alice.space.completePairingWithPartner(
        partnerMemberId: charlie.myMemberId,
        partnerDisplayName: 'Charlie',
        partnerDeviceId: charlie.myDeviceId,
        partnerPublicKeyB64: charlie.myPublicKeyB64,
      );
      releaseRead.complete();
      await alice.bridge.flushPendingBridgeTasks();
      expect(encryptedSpaces, isNot(contains('new_space')));
      expect(
        alice.space.mergeEngine.albums.containsKey(queuedAlbum.albumId),
        isFalse,
      );
      expect(
        alice.space.mergeEngine.photos.containsKey('blocked_old_photo'),
        isFalse,
      );
      expect(
        alice.bridge.layerForAlbum(oldAlbum.albumId),
        SpaceIsolationLayer.personal,
      );
      charlie.dispose();
      await pair.alice.dispose();
      await pair.bob.dispose();
    },
  );

  test(
    'revoking sharing while queued prevents media and metadata sync',
    () async {
      final pair = await _createPairedBridgeNodes();
      final alice = pair.alice;
      final transport = _LanLikeTransport(
        hub: pair.hub,
        deviceId: 'lan_alice',
      );
      final queuedAlbum = alice.library.createAlbum(
        title: 'Queued metadata',
        initialPhotos: [_makePhoto('queued_caption', sha256: 'caption-sha')],
      );
      await alice.bridge.flushPendingBridgeTasks();
      await alice.space.connectTransport(transport);
      final readStarted = Completer<void>();
      final releaseRead = Completer<void>();
      final encryptedSpaces = <String>[];
      const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(syncChannel, (call) async {
            if (call.method == 'buildSyncMediaBytes') {
              if (!readStarted.isCompleted) readStarted.complete();
              await releaseRead.future;
              return <String, Object?>{
                'ok': true,
                'bytes': Uint8List.fromList([1, 2, 3]),
              };
            }
            if (call.method == 'encryptChunk') {
              encryptedSpaces.add((call.arguments as Map)['spaceId'] as String);
              return <String, Object?>{'chunk': Uint8List(32)};
            }
            throw MissingPluginException();
          });
      addTearDown(() {
        if (!releaseRead.isCompleted) releaseRead.complete();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(syncChannel, null);
      });
      final oldAlbum = alice.library.createAlbum(
        title: 'Old private album',
        initialPhotos: [
          _makePhoto('blocked_old_photo', assetPath: '/private/old.jpg'),
        ],
      );
      await readStarted.future.timeout(const Duration(seconds: 5));
      alice.library.updatePhotoMeta(
        albumId: queuedAlbum.albumId,
        photoId: 'queued_caption',
        caption: 'Must stay local',
      );
      await alice.bridge.setAlbumIsolation(
        albumId: queuedAlbum.albumId,
        layer: SpaceIsolationLayer.personal,
      );
      await alice.bridge.setAlbumIsolation(
        albumId: oldAlbum.albumId,
        layer: SpaceIsolationLayer.personal,
      );
      final outboundBeforeRelease = alice.bridge.outboundMutationCount;
      releaseRead.complete();
      await alice.bridge.flushPendingBridgeTasks();
      expect(encryptedSpaces, isEmpty);
      expect(alice.bridge.outboundMutationCount, outboundBeforeRelease);
expect(alice.space.mergeEngine.photos['queued_caption']?.caption, isNot('Must stay local'));
expect(pair.bob.space.mergeEngine.photos['queued_caption']?.caption, isNot('Must stay local'));
expect(alice.bridge.layerForAlbum(oldAlbum.albumId), SpaceIsolationLayer.personal);
      await pair.alice.dispose();
      await pair.bob.dispose();
    },
  );

  test('preserves queued whispers when only the transport changes', () async {
    final pair = await _createPairedBridgeNodes();
    final alice = pair.alice;
    final album = alice.library.createAlbum(
      title: 'Shared album',
      initialPhotos: [_makePhoto('shared_note', sha256: 'note-sha')],
    );
    await alice.bridge.flushPendingBridgeTasks();
    final old = _LanLikeTransport(hub: pair.hub, deviceId: 'old_lan');
    await alice.space.connectTransport(old);

    final readStarted = Completer<void>();
    final releaseRead = Completer<void>();
    const channel = MethodChannel('couple_photo_prototype/couple_sync');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'buildSyncMediaBytes') throw MissingPluginException();
      if (!readStarted.isCompleted) readStarted.complete();
      await releaseRead.future;
      return <String, Object?>{'ok': false};
    });
    addTearDown(() {
      if (!releaseRead.isCompleted) releaseRead.complete();
      messenger.setMockMethodCallHandler(channel, null);
    });
    alice.library.createAlbum(
      title: 'Busy upload',
      initialPhotos: [_makePhoto('slow_photo', assetPath: '/test/slow.jpg')],
    );
    await readStarted.future.timeout(const Duration(seconds: 5));
    final writing = alice.bridge.addWhisperAndSync(
      albumId: album.albumId,
      photoId: 'shared_note',
      author: 'Alice',
      text: 'Keep this note',
    );
    final replacement = MockDualDeviceTransport(
      hub: pair.hub,
      deviceId: alice.space.myDeviceId,
    );
    await alice.space.connectTransport(replacement);
    releaseRead.complete();
    await writing;
    expect(
      alice.space.mergeEngine.diaryEntriesForPhoto('shared_note'),
      hasLength(1),
    );
    await pair.alice.dispose();
    await pair.bob.dispose();
  });

  test(
    'local unbind keeps old albums private through re-pair and restart',
    () async {
      final pair = await _createPairedBridgeNodes();
      final alice = pair.alice;
      final album = alice.library.createAlbum(
        title: 'Old memories',
        initialPhotos: <PhotoItem>[_makePhoto('old_photo')],
      );
      await alice.bridge.flushPendingBridgeTasks();
      await alice.space.gracefulUnbind();
      expect(
        alice.bridge.layerForAlbum(album.albumId),
        SpaceIsolationLayer.personal,
      );

      final snapshot = alice.space.exportPersistenceSnapshot();
      final restored = CoupleSpaceStore(initialMemberId: 'member_alice');
      restored.importPersistenceSnapshot(snapshot);
      final restoredBridge = CoupleLibraryBridge(
        libraryStore: alice.library,
        coupleSpaceStore: restored,
      );
      final invite = await restored.createWaxPairingInvite(
        customSpaceId: 'space_c',
      );
      final charlie = CoupleSpaceStore(initialMemberId: 'member_charlie');
      await charlie.acceptWaxPairingInvite(invite);
      restored.completePairingWithPartner(
        partnerMemberId: charlie.myMemberId,
        partnerDisplayName: 'Charlie',
        partnerDeviceId: charlie.myDeviceId,
        partnerPublicKeyB64: charlie.myPublicKeyB64,
      );
      await restoredBridge.triggerInitialBackfillIfNeeded(force: true);
      expect(
        restoredBridge.layerForAlbum(album.albumId),
        SpaceIsolationLayer.personal,
      );
      expect(restored.mergeEngine.albums.containsKey(album.albumId), isFalse);
      await restoredBridge.setAlbumIsolation(
        albumId: album.albumId,
        layer: SpaceIsolationLayer.shared,
      );
      expect(
        restoredBridge.layerForAlbum(album.albumId),
        SpaceIsolationLayer.shared,
      );
      expect(restored.mergeEngine.photos.containsKey('old_photo'), isTrue);
      restoredBridge.dispose();
      restored.dispose();
      charlie.dispose();
      await pair.alice.dispose();
      await pair.bob.dispose();
    },
  );

  test('legacy ambiguous personal albums stay private after re-pair', () async {
    final pair = await _createPairedBridgeNodes();
    final alice = pair.alice;
    final album = alice.library.createAlbum(
      title: 'Old memories',
      initialPhotos: <PhotoItem>[_makePhoto('old_photo')],
    );
    await alice.bridge.flushPendingBridgeTasks();
    await alice.space.gracefulUnbind();
    expect(
      alice.bridge.layerForAlbum(album.albumId),
      SpaceIsolationLayer.personal,
    );

    final snapshot = alice.space.exportPersistenceSnapshot();
    final bridgeState = snapshot['bridgeState'] as Map<String, dynamic>;
    bridgeState.remove('explicitPersonalAlbumIds');
    bridgeState.remove('unbindFrozenAlbumIds');
    final restored = CoupleSpaceStore(initialMemberId: 'member_alice');
    restored.importPersistenceSnapshot(snapshot);
    final restoredBridge = CoupleLibraryBridge(
      libraryStore: alice.library,
      coupleSpaceStore: restored,
    );
    final invite = await restored.createWaxPairingInvite(
      customSpaceId: 'space_c',
    );
    final charlie = CoupleSpaceStore(initialMemberId: 'member_charlie');
    await charlie.acceptWaxPairingInvite(invite);
    restored.completePairingWithPartner(
      partnerMemberId: charlie.myMemberId,
      partnerDisplayName: 'Charlie',
      partnerDeviceId: charlie.myDeviceId,
      partnerPublicKeyB64: charlie.myPublicKeyB64,
    );
    await restoredBridge.triggerInitialBackfillIfNeeded(force: true);
    expect(
      restoredBridge.layerForAlbum(album.albumId),
      SpaceIsolationLayer.personal,
    );
    expect(restored.mergeEngine.albums.containsKey(album.albumId), isFalse);
    await restoredBridge.setAlbumIsolation(
      albumId: album.albumId,
      layer: SpaceIsolationLayer.shared,
    );
    expect(
      restoredBridge.layerForAlbum(album.albumId),
      SpaceIsolationLayer.shared,
    );
    expect(restored.mergeEngine.photos.containsKey('old_photo'), isTrue);
    restoredBridge.dispose();
    restored.dispose();
    charlie.dispose();
    await pair.alice.dispose();
    await pair.bob.dispose();
  });

  group('6. 单方面解绑全链路桥接：原共管相册温和转为本地纪念册且全副本零丢失', () {
    test('Alice 单方面解绑后，Bob 的 Bridge 自动切换本地纪念册且三仓库副本 100% 保留并 0 外联', () async {
      final pair = await _createPairedBridgeNodes();
      final alice = pair.alice;
      final bob = pair.bob;

      final album = alice.library.createAlbum(
        title: '并肩看过的海',
        initialPhotos: <PhotoItem>[
          _makePhoto('p_sea_1', caption: '浪花', sha256: 'sha_sea_1'),
          _makePhoto('p_sea_2', caption: '晚风', sha256: 'sha_sea_2'),
        ],
      );
      await alice.bridge.flushPendingBridgeTasks();
      await alice.bridge.addWhisperAndSync(
        albumId: album.albumId,
        photoId: 'p_sea_1',
        author: '林晚',
        text: '这片海很蓝',
      );
      await alice.bridge.completeBucketWithPerspective(
        itemId: 'b_sea_walk',
        note: '海边赤脚散步',
      );
      await alice.space.syncNow();
      await bob.space.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(bob.library.albumById(album.albumId)!.photos.length, 2);
      expect(bob.bridge.layerForAlbum(album.albumId), SpaceIsolationLayer.shared);

      // Alice 单方面体面解绑。
      await alice.space.gracefulUnbind(keepCompleteLocalCopy: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Bob 自动收口，Bridge 收到解绑回调，原共管相册温和转为本地个人纪念册！
      expect(bob.space.isPaired, isFalse);
      expect(bob.space.hasUnreadPartnerUnboundNotice, isTrue);
      expect(bob.space.partnerUnboundNotice!.initiatorDisplayName, '林晚');
      expect(bob.bridge.partnerUnbindHandledCount, 1);
      expect(bob.bridge.isSyncActive, isFalse);
      expect(
        bob.bridge.layerForAlbum(album.albumId),
        SpaceIsolationLayer.personal,
      );

      // Bob 三大本地仓库全部副本 100% 保留一张不丢！
      expect(bob.library.albumById(album.albumId)!.photos.length, 2);
      expect(bob.interaction.userWhispersFor('p_sea_1').length, 1);
      expect(
        bob.rituals.bucketList.completions.containsKey('b_sea_walk'),
        isTrue,
      );

      // 解绑后 Bob 本地继续编辑绝不触发任何同步外联。
      final outBefore = bob.bridge.outboundMutationCount;
      bob.library.addPhotoItemsToAlbum(album.albumId, <PhotoItem>[
        _makePhoto('p_after_solo', caption: '一个人的新旅程'),
      ]);
      await bob.bridge.flushPendingBridgeTasks();
      expect(bob.bridge.outboundMutationCount, outBefore);

      await alice.dispose();
      await bob.dispose();
    });

    test('含冒号 photoId 且初始无 sha256 的新照片跨端同步生成规范 64-hex sync://blob/ 键并可正常拉取解密缩略图', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final pair = await _createPairedBridgeNodes();
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      const importedId = 'import:op_5188_mumu:0';
      final expectedHexKey = CoupleSpaceStore.canonicalChunkBlobHash(importedId);
      expect(LanAddressGuard.isValidBlobHash(expectedHexKey), isTrue);

      final recordedResolveHashes = <String>[];
      final recordedWriteHashes = <String>[];
      final writtenBlobs = <String, List<int>>{};
      final dummyThumbBytes = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4];

      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(pair.bob.space.syncChannel, (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map? ?? const {});
        final hash = args['blobHash']?.toString() ?? '';
        if (call.method == 'buildSyncMediaBytes') {
          return <String, Object?>{
            'ok': true,
            'bytes': Uint8List.fromList(dummyThumbBytes),
          };
        }
        if (call.method == 'resolveSyncBlobPath') {
          recordedResolveHashes.add(hash);
          expect(RegExp(r'^[a-z0-9_-]{8,128}$').hasMatch(hash), isTrue);
          return <String, Object?>{'exists': false};
        }
        if (call.method == 'writeSyncBlob') {
          recordedWriteHashes.add(hash);
          expect(RegExp(r'^[a-z0-9_-]{8,128}$').hasMatch(hash), isTrue);
          writtenBlobs[hash] = (args['bytes'] as List).cast<int>();
          return <String, Object?>{
            'ok': true,
            'path': '/mock/sync_blobs/thumb/$hash.bin',
          };
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(pair.bob.space.syncChannel, null);
      });

      final album = pair.alice.library.createAlbum(
        title: '新建含冒号图',
        initialPhotos: <PhotoItem>[
          _makePhoto(importedId, assetPath: '/sdcard/Pictures/demo.png', sha256: null),
        ],
      );
      await pair.alice.bridge.flushPendingBridgeTasks();
      await pair.alice.space.syncNow();
      await pair.bob.space.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final syncedPhoto = pair.bob.library.albumById(album.albumId)!.photos.single;
      expect(syncedPhoto.assetPath, 'sync://blob/$expectedHexKey');

      // 再模拟兼容 5187 遗留含冒号旧虚拟路径，ensureSyncedPhotoBlobLocal 也应自动规整为 64-hex 后查写盘
      final resolved = await pair.bob.bridge.ensureSyncedPhotoBlobLocal(
        blobKey: importedId,
        tier: SyncBlobTier.thumbnail,
      );
      expect(resolved, isNotNull);
      expect(recordedResolveHashes, everyElement(expectedHexKey));
      expect(recordedWriteHashes, contains(expectedHexKey));
      expect(writtenBlobs[expectedHexKey], equals(dummyThumbBytes));
    });
  });
}
