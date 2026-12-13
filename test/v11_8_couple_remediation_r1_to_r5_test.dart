import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// ============================================================================
// 共享测试基础设施（100% 确定性虚拟时钟 / 内存原生宿主 / 内存传输 服务端）
// ============================================================================

class _ManualClock {
  _ManualClock([this.nowMs = 1770000000000]);

  int nowMs;

  int call() => nowMs;

  void advance(int deltaMs) => nowMs += deltaMs;
}

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#2A2220',
      secondaryHex: '#3A2E2B',
      highlightHex: '#DDA8B3',
      isLight: false,
    );

PhotoItem _makePhoto(
  String id, {
  String assetPath = 'local_mock/photo_demo.jpg',
  String caption = '海风与晚霞',
  String location = '厦门',
  String dateLabel = '2026.05.20',
  String? sha256,
  int takenAtMs = 1770000000000,
  int fileSizeBytes = 204800,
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
    fileSizeBytes: fileSizeBytes,
  );
}

/// 内存原生同步宿主桩：模拟真机 Keystore 主密钥、快照落盘与本地媒体字节生成。
class _MemoryNativeCoupleSyncHost {
  _MemoryNativeCoupleSyncHost(String channelName, {this.mediaBytesProvider})
    : channel = MethodChannel(channelName);

  final MethodChannel channel;
  final Uint8List Function(String path, String tier)? mediaBytesProvider;

  String? savedSnapshotJson;
  final Map<String, String> spaceKeys = <String, String>{};
  final Set<String> unboundSpaceHashes = <String>{};
  String? exclusiveLockSpaceHash;

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, _handle);
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  }

  Future<Object?> _handle(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : const <String, Object?>{};
    switch (call.method) {
      case 'saveCoupleSpaceSnapshot':
        savedSnapshotJson = args['json']?.toString() ?? '';
        return <String, Object?>{'ok': true};
      case 'loadCoupleSpaceSnapshot':
        return <String, Object?>{
          'ok': true,
          'exists': savedSnapshotJson != null && savedSnapshotJson!.isNotEmpty,
          'json': savedSnapshotJson ?? '',
        };
      case 'storeSpaceMasterKey':
        final spaceId = args['spaceId']?.toString().trim() ?? '';
        final keyB64 = args['spaceKeyB64']?.toString().trim() ?? '';
        if (spaceId.isNotEmpty && keyB64.isNotEmpty) {
          spaceKeys[spaceId] = keyB64;
          exclusiveLockSpaceHash = SyncCryptoHelper.lanSpaceIdHash(spaceId);
        }
        return <String, Object?>{'ok': true};
      case 'loadSpaceMasterKey':
        final spaceId = args['spaceId']?.toString().trim() ?? '';
        final key = spaceKeys[spaceId];
        return <String, Object?>{
          'ok': true,
          'hasKey': key != null && key.isNotEmpty,
          'found': key != null && key.isNotEmpty,
          'keyBase64': ?key,
        };
      case 'deleteSpaceMasterKey':
      case 'clearSpaceMasterKey':
        final spaceId = args['spaceId']?.toString().trim() ?? '';
        spaceKeys.remove(spaceId);
        exclusiveLockSpaceHash = null;
        return <String, Object?>{'ok': true};
      case 'markSpaceUnboundTombstone':
        final hash = args['spaceIdHash']?.toString().trim() ?? '';
        if (hash.isNotEmpty) {
          unboundSpaceHashes.add(hash);
        }
        exclusiveLockSpaceHash = null;
        return <String, Object?>{'ok': true};
      case 'getExclusiveBindingLockStatus':
      case 'queryExclusiveBindingLock':
        return <String, Object?>{
          'ok': true,
          'locked': exclusiveLockSpaceHash != null,
          'spaceIdHash': exclusiveLockSpaceHash ?? '',
        };
      case 'clearExclusiveBindingLock':
      case 'forceResetOrphanBindingLock':
        exclusiveLockSpaceHash = null;
        return <String, Object?>{'ok': true};
      case 'encryptEnvelope':
        final spaceId = args['spaceId']?.toString() ?? '';
        final key = spaceKeys[spaceId] ?? '';
        if (key.isEmpty) {
          throw PlatformException(
            code: 'KEY_MISSING',
            message: 'Missing key for $spaceId',
          );
        }
        final opsJson = args['opsJson']?.toString() ?? '[]';
        final decoded = (jsonDecode(opsJson) as List<dynamic>)
            .whereType<Map>()
            .map((m) => SyncOp.fromJson(Map<String, dynamic>.from(m)))
            .toList(growable: false);
        final env = SyncCryptoHelper.sealOps(
          envelopeId: args['envelopeId']?.toString() ?? 'env_host',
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
        final key = spaceKeys[spaceId] ?? '';
        if (key.isEmpty) {
          throw PlatformException(
            code: 'KEY_MISSING',
            message: 'Missing key for $spaceId',
          );
        }
        final env = SyncEnvelopeV1.fromJson(
          Map<String, dynamic>.from(args['envelope'] as Map),
        );
        final ops = SyncCryptoHelper.openOps(
          envelope: env,
          spaceKeyMaterial: key,
        );
        return jsonEncode(ops.map((e) => e.toJson()).toList(growable: false));
      case 'encryptChunk':
        final spaceId = args['spaceId']?.toString() ?? '';
        final key = spaceKeys[spaceId] ?? '';
        if (key.isEmpty) {
          throw PlatformException(
            code: 'KEY_MISSING',
            message: 'Missing key for $spaceId',
          );
        }
        final blobHash =
            (args['blobHash'] ?? args['blobSha256'])?.toString() ?? '';
        final rawPlain = args['plainBytes'] ?? args['plaintext'];
        final plainBytes = rawPlain is Uint8List
            ? rawPlain
            : Uint8List.fromList((rawPlain as List).cast<int>());
        final sealed = SyncCryptoHelper.sealBlob(
          plaintext: plainBytes,
          spaceKeyMaterial: key,
          blobHash: blobHash,
          keyVersion: (args['keyVersion'] as num?)?.toInt() ?? 1,
        );
        return <String, Object?>{'ok': true, 'encryptedBytes': sealed};
      case 'decryptChunk':
        final spaceId = args['spaceId']?.toString() ?? '';
        final key = spaceKeys[spaceId] ?? '';
        if (key.isEmpty) {
          throw PlatformException(
            code: 'KEY_MISSING',
            message: 'Missing key for $spaceId',
          );
        }
        final blobHash =
            (args['blobHash'] ?? args['blobSha256'])?.toString() ?? '';
        final rawEnc = args['encryptedBytes'] ?? args['encryptedChunk'];
        final encBytes = rawEnc is Uint8List
            ? rawEnc
            : Uint8List.fromList((rawEnc as List).cast<int>());
        final opened = SyncCryptoHelper.openBlob(
          sealedBytes: encBytes,
          spaceKeyMaterial: key,
          blobHash: blobHash,
          keyVersion: (args['keyVersion'] as num?)?.toInt() ?? 1,
        );
        return <String, Object?>{'ok': true, 'plainBytes': opened};
      case 'buildSyncMediaBytes':
        final path = args['path']?.toString() ?? '';
        final tier = args['tier']?.toString() ?? 'thumb';
        final bytes =
            mediaBytesProvider?.call(path, tier) ??
            Uint8List.fromList(utf8.encode('media:$tier:$path:payload_bytes'));
        return <String, Object?>{'ok': true, 'bytes': bytes};
      case 'computeCloudUnbindProof':
        final spaceId = args['spaceId']?.toString() ?? '';
        final initiator = args['unboundByMemberId']?.toString() ?? '';
        final atMs = (args['unboundAtMs'] as num?)?.toInt() ?? 0;
        final key = spaceKeys[spaceId] ?? 'fallback_unbind_key';
        return <String, Object?>{
          'ok': true,
          'unbindProof': SyncCryptoHelper.sha256Hex(
            'unbind|$spaceId|$initiator|$atMs|$key',
          ),
        };
      default:
        return null;
    }
  }
}

/// 内存版 `AlbumLibraryStore` 磁盘通道桩（模拟图库与回收站跨进程持久化重启）。
class _MemoryLibraryStorageHarness {
  static const MethodChannel _storageChannel = MethodChannel(
    'couple_photo_prototype/storage',
  );

  final Map<String, String> files = <String, String>{};

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_storageChannel, (call) async {
          final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
          final fileName = args['fileName']?.toString() ?? '';
          switch (call.method) {
            case 'read':
              return files[fileName];
            case 'readDetailed':
              return <String, Object?>{'ok': true, 'content': files[fileName]};
            case 'write':
              files[fileName] = args['content']?.toString() ?? '';
              return true;
            case 'writeDetailed':
              files[fileName] = args['content']?.toString() ?? '';
              return <String, Object?>{'ok': true};
            default:
              return true;
          }
        });
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_storageChannel, null);
  }
}

/// 精确脚本化拉取通道：用于 R1 严格控制单批或分批乱序信封交付顺序。
class _ScriptedPullTransport implements CoupleSyncTransport {
  _ScriptedPullTransport({required this.deviceId});

  final String deviceId;
  bool Function(SyncBlobTier)? reject;

  final List<List<SyncEnvelopeV1>> _pullQueue = <List<SyncEnvelopeV1>>[];
  final List<String?> observedSinceCursors = <String?>[];
  int _cursorSeq = 0;

  final StreamController<SyncTransportConnectionState> _stateCtrl =
      StreamController<SyncTransportConnectionState>.broadcast();
  final StreamController<SyncEnvelopeV1> _inboundCtrl =
      StreamController<SyncEnvelopeV1>.broadcast();
  final StreamController<CoViewState> _coViewCtrl =
      StreamController<CoViewState>.broadcast();
  bool partial = false;
  final StreamController<SyncTransportTrafficEvent> _trafficCtrl =
      StreamController<SyncTransportTrafficEvent>.broadcast();
  final StreamController<List<SyncPeerPresence>> _peersCtrl =
      StreamController<List<SyncPeerPresence>>.broadcast();

  SyncTransportConnectionState _state =
      SyncTransportConnectionState.disconnected;

  void enqueuePullBatch(List<SyncEnvelopeV1> batch) {
    _pullQueue.add(List<SyncEnvelopeV1>.from(batch));
  }

  @override
  SyncTransportKind get kind => SyncTransportKind.lan;

  @override
  String get transportId => 'scripted:$deviceId';

  @override
  SyncTransportConnectionState get connectionState => _state;

  @override
  bool get isConfigured => true;

  @override
  Stream<SyncTransportConnectionState> get connectionStateStream =>
      _stateCtrl.stream;

  @override
  Stream<SyncEnvelopeV1> get inboundEnvelopes => _inboundCtrl.stream;

  @override
  Stream<CoViewState> get inboundCoViewSignals => _coViewCtrl.stream;

  @override
  Stream<SyncTransportTrafficEvent> get trafficEvents => _trafficCtrl.stream;

  @override
  Stream<List<SyncPeerPresence>> get discoveredPeers => _peersCtrl.stream;

  @override
  Future<bool> connect(SyncTransportConfig config) async {
    _state = SyncTransportConnectionState.connected;
    if (!_stateCtrl.isClosed) _stateCtrl.add(_state);
    return true;
  }

  @override
  Future<void> disconnect() async {
    _state = SyncTransportConnectionState.disconnected;
    if (!_stateCtrl.isClosed) _stateCtrl.add(_state);
  }

  @override
  Future<bool> checkHealth() async => true;

  @override
  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes) async {
    return SyncPushResult(accepted: true, acceptedCount: envelopes.length);
  }

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    observedSinceCursors.add(sinceCursor);
    if (_pullQueue.isEmpty) {
      return SyncPullResult.empty(nextCursor: sinceCursor);
    }
    final batch = _pullQueue.removeAt(0);
    _cursorSeq += 1;
    return SyncPullResult(
      envelopes: batch,
      partialFailure: partial,
      failedSourceCount: partial ? 1 : 0,
      partialErrorCode: partial ? 'timeout' : null,
      nextCursor: 'scripted_cursor_$_cursorSeq',
      hasMore: false,
    );
  }

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    if (reject?.call(tier) == true) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'timeout',
      );
    }
    return SyncBlobTransferResult(
      ok: true,
      blobHash: blobHash,
      tier: tier,
      bytesTransferred: encryptedBytes.length,
    );
  }

  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) async {
    return SyncBlobTransferResult.failure(
      blobHash: blobHash,
      tier: tier,
      errorCode: 'not_found',
    );
  }

  @override
  Future<bool> sendCoViewSignal(CoViewState state) async => true;

  @override
  Future<void> dispose() async {
    await _stateCtrl.close();
    await _inboundCtrl.close();
    await _coViewCtrl.close();
    await _trafficCtrl.close();
    await _peersCtrl.close();
  }
}

Future<
  ({
    CoupleSpaceStore alice,
    CoupleSpaceStore bob,
    String spaceId,
    String spaceKey,
  })
>
_createPairedSpaceStores({
  required _ManualClock clock,
  String customSpaceId = 'spc_v118_remed',
  MethodChannel? aliceSyncChannel,
  MethodChannel? bobSyncChannel,
  bool aliceDiskPersist = false,
  bool bobDiskPersist = false,
}) async {
  final alice = CoupleSpaceStore(
    initialMemberId: 'mem_alice',
    initialDeviceId: 'dev_alice_phone',
    initialDisplayName: '林晚',
    initialDeviceName: '林晚的手机',
    initialFormFactor: DeviceFormFactor.phone,
    syncChannel: aliceSyncChannel,
    nowMsProvider: clock.call,
    enableDiskPersistence: aliceDiskPersist,
  );
  final bob = CoupleSpaceStore(
    initialMemberId: 'mem_bob',
    initialDeviceId: 'dev_bob_tablet',
    initialDisplayName: '周序',
    initialDeviceName: '周序的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    syncChannel: bobSyncChannel,
    nowMsProvider: clock.call,
    enableDiskPersistence: bobDiskPersist,
  );

  final invite = await alice.createWaxPairingInvite(
    spaceName: '双人光影册',
    customSpaceId: customSpaceId,
  );
  await bob.acceptWaxPairingInvite(invite, myDisplayName: '周序');
  alice.completePairingWithPartner(
    partnerMemberId: bob.myMemberId,
    partnerDisplayName: '周序',
    partnerDeviceId: bob.myDeviceId,
    partnerPublicKeyB64: bob.myPublicKeyB64,
    partnerDeviceName: '周序的平板',
    partnerFormFactor: DeviceFormFactor.tablet,
  );

  return (
    alice: alice,
    bob: bob,
    spaceId: invite.spaceId,
    spaceKey: invite.sharedSpaceKeyMaterial,
  );
}

SyncOp _buildPhotoUpsertOp({
  required String opId,
  required String spaceId,
  required String authorMemberId,
  required String deviceId,
  required int physicalMs,
  int logicalCounter = 1,
  required String photoId,
  required String albumId,
  String caption = '晚风海边',
  String sha256 = '',
}) {
  return SyncOp(
    opId: opId,
    spaceId: spaceId,
    authorMemberId: authorMemberId,
    deviceId: deviceId,
    hlc: HlcTimestamp(
      physicalMs: physicalMs,
      logicalCounter: logicalCounter,
      deviceId: deviceId,
    ),
    type: SyncOpType.photoUpsert,
    entityId: photoId,
    payload: <String, Object?>{
      'albumId': albumId,
      'caption': caption,
      'location': '鼓浪屿',
      'dateLabel': '2026.05.20',
      'takenAtMs': physicalMs,
      'createdAtMs': physicalMs,
      if (sha256.isNotEmpty) 'sha256': sha256,
    },
  );
}

SyncOp _buildAlbumMetaOp({
  required String opId,
  required String spaceId,
  required String authorMemberId,
  required String deviceId,
  required int physicalMs,
  int logicalCounter = 1,
  required String albumId,
  String title = '双人海边相册',
  AlbumCollabMode collabMode = AlbumCollabMode.equal,
  String? curatorMemberId,
}) {
  return SyncOp(
    opId: opId,
    spaceId: spaceId,
    authorMemberId: authorMemberId,
    deviceId: deviceId,
    hlc: HlcTimestamp(
      physicalMs: physicalMs,
      logicalCounter: logicalCounter,
      deviceId: deviceId,
    ),
    type: SyncOpType.albumMetaUpdate,
    entityId: albumId,
    payload: <String, Object?>{
      'title': title,
      'layer': SpaceIsolationLayer.shared.storageValue,
      'collabMode': collabMode.storageValue,
      'curatorMemberId': curatorMemberId ?? authorMemberId,
      'isSurpriseRevealed': true,
    },
  );
}

SyncOp _buildSoftTrashOp({
  required String opId,
  required String spaceId,
  required String authorMemberId,
  required String deviceId,
  required int physicalMs,
  int logicalCounter = 1,
  required String photoId,
  required String albumId,
  bool confirmedByBoth = false,
  String reason = '误拍删除',
}) {
  return SyncOp(
    opId: opId,
    spaceId: spaceId,
    authorMemberId: authorMemberId,
    deviceId: deviceId,
    hlc: HlcTimestamp(
      physicalMs: physicalMs,
      logicalCounter: logicalCounter,
      deviceId: deviceId,
    ),
    type: SyncOpType.photoSoftTrash,
    entityId: photoId,
    payload: <String, Object?>{
      'albumId': albumId,
      'confirmedByBoth': confirmedByBoth,
      'reason': reason,
    },
  );
}

SyncOp _buildRestoreOp({
  required String opId,
  required String spaceId,
  required String authorMemberId,
  required String deviceId,
  required int physicalMs,
  int logicalCounter = 1,
  required String photoId,
  required String albumId,
}) {
  return SyncOp(
    opId: opId,
    spaceId: spaceId,
    authorMemberId: authorMemberId,
    deviceId: deviceId,
    hlc: HlcTimestamp(
      physicalMs: physicalMs,
      logicalCounter: logicalCounter,
      deviceId: deviceId,
    ),
    type: SyncOpType.photoRestore,
    entityId: photoId,
    payload: <String, Object?>{'albumId': albumId},
  );
}

int _countActivePhotoOccurrences(AlbumLibraryStore library, String photoId) {
  var count = 0;
  for (final album in library.albums) {
    for (final p in album.photos) {
      if (p.id == photoId) count += 1;
    }
  }
  return count;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ==========================================================================
  // Group R1 · 乱序删除不复活（Out-of-Order Delete Before Upsert）
  // ==========================================================================
  group('Group R1 · 乱序删除不复活（Out-of-Order Delete Before Upsert）', () {
    test(
      'R1-A：分两次独立 pull（先 delete、后 delayed photoUpsert）-> 0 活跃 / 1 回收站并保留有效删除时间',
      () async {
        final storage = _MemoryLibraryStorageHarness()..install();
        addTearDown(storage.uninstall);

        final clock = _ManualClock(1771000000000);
        final pair = await _createPairedSpaceStores(
          clock: clock,
          customSpaceId: 'spc_r1_a',
        );
        addTearDown(pair.alice.dispose);
        addTearDown(pair.bob.dispose);

        final bobLib = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        addTearDown(bobLib.dispose);

        final bobTransport = _ScriptedPullTransport(
          deviceId: pair.bob.myDeviceId,
        );
        addTearDown(bobTransport.dispose);
        await pair.bob.connectTransport(bobTransport);

        final bobBridge = CoupleLibraryBridge(
          libraryStore: bobLib,
          coupleSpaceStore: pair.bob,
        );
        addTearDown(bobBridge.dispose);

        const albumId = 'alb_r1_a';
        const photoId = 'photo_r1_a_001';
        final upsertTimeMs = clock.nowMs + 1000;
        final deleteTimeMs = clock.nowMs + 8000;

        // 第 1 次 pull：仅收到有效删除时间的 photoSoftTrash
        final deleteEnv = SyncCryptoHelper.sealOps(
          envelopeId: 'env_r1a_del_1',
          spaceId: pair.spaceId,
          senderMemberId: pair.alice.myMemberId,
          senderDeviceId: pair.alice.myDeviceId,
          keyVersion: 1,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: deleteTimeMs,
          ops: <SyncOp>[
            _buildSoftTrashOp(
              opId: 'op_r1a_del',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: deleteTimeMs,
              photoId: photoId,
              albumId: albumId,
            ),
          ],
        );
        bobTransport.enqueuePullBatch(<SyncEnvelopeV1>[deleteEnv]);
        final pull1 = await pair.bob.syncNow();
        expect(pull1.completedWithoutErrors, isTrue);
        await bobBridge.flushPendingBridgeTasks();

        expect(_countActivePhotoOccurrences(bobLib, photoId), 0);

        // 第 2 次 pull：延迟到达 albumMetaUpdate + photoUpsert
        final upsertEnv = SyncCryptoHelper.sealOps(
          envelopeId: 'env_r1a_ups_2',
          spaceId: pair.spaceId,
          senderMemberId: pair.alice.myMemberId,
          senderDeviceId: pair.alice.myDeviceId,
          keyVersion: 1,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: upsertTimeMs,
          ops: <SyncOp>[
            _buildAlbumMetaOp(
              opId: 'op_r1a_alb',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: upsertTimeMs,
              albumId: albumId,
            ),
            _buildPhotoUpsertOp(
              opId: 'op_r1a_ups',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: upsertTimeMs,
              logicalCounter: 2,
              photoId: photoId,
              albumId: albumId,
              caption: '被先行删除的晚霞',
            ),
          ],
        );
        bobTransport.enqueuePullBatch(<SyncEnvelopeV1>[upsertEnv]);
        final pull2 = await pair.bob.syncNow();
        expect(pull2.completedWithoutErrors, isTrue);
        await bobBridge.flushPendingBridgeTasks();

        // 断言：活跃相册严格 0 份，回收站恰好 1 份可恢复条目且保留有效删除时间戳
        expect(_countActivePhotoOccurrences(bobLib, photoId), 0);
        expect(bobLib.trashItems.length, 1);
        expect(bobLib.trashItems.single.photo?.id, photoId);
        expect(bobLib.trashItems.single.deletedAtEpochMs, deleteTimeMs);
        expect(bobLib.trashItems.single.originalAlbumId, albumId);

        final engineTrash = pair.bob.mergeEngine.trashBin[photoId];
        expect(engineTrash, isNotNull);
        expect(engineTrash!.isRestored, isFalse);
        expect(engineTrash.deletedAtMs, deleteTimeMs);
        expect(pair.bob.mergeEngine.photos[photoId]?.isTrashed, isTrue);
      },
    );

    test(
      'R1-B：单批同一次 pull 中 delete 排在 photoUpsert 前到达 -> 0 活跃 / 1 可恢复回收站条目',
      () async {
        final storage = _MemoryLibraryStorageHarness()..install();
        addTearDown(storage.uninstall);

        final clock = _ManualClock(1771010000000);
        final pair = await _createPairedSpaceStores(
          clock: clock,
          customSpaceId: 'spc_r1_b',
        );
        addTearDown(pair.alice.dispose);
        addTearDown(pair.bob.dispose);

        final bobLib = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        addTearDown(bobLib.dispose);

        final bobTransport = _ScriptedPullTransport(
          deviceId: pair.bob.myDeviceId,
        );
        addTearDown(bobTransport.dispose);
        await pair.bob.connectTransport(bobTransport);

        final bobBridge = CoupleLibraryBridge(
          libraryStore: bobLib,
          coupleSpaceStore: pair.bob,
        );
        addTearDown(bobBridge.dispose);

        const albumId = 'alb_r1_b';
        const photoId = 'photo_r1_b_001';
        final upsertTimeMs = clock.nowMs + 500;
        final deleteTimeMs = clock.nowMs + 9500;

        final singleBatchEnv = SyncCryptoHelper.sealOps(
          envelopeId: 'env_r1b_single_batch',
          spaceId: pair.spaceId,
          senderMemberId: pair.alice.myMemberId,
          senderDeviceId: pair.alice.myDeviceId,
          keyVersion: 1,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: deleteTimeMs,
          ops: <SyncOp>[
            _buildSoftTrashOp(
              opId: 'op_r1b_del',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: deleteTimeMs,
              photoId: photoId,
              albumId: albumId,
            ),
            _buildAlbumMetaOp(
              opId: 'op_r1b_alb',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: upsertTimeMs,
              albumId: albumId,
            ),
            _buildPhotoUpsertOp(
              opId: 'op_r1b_ups',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: upsertTimeMs,
              logicalCounter: 2,
              photoId: photoId,
              albumId: albumId,
              caption: '同批乱序晚霞',
            ),
          ],
        );

        bobTransport.enqueuePullBatch(<SyncEnvelopeV1>[singleBatchEnv]);
        final pull = await pair.bob.syncNow();
        expect(pull.completedWithoutErrors, isTrue);
        await bobBridge.flushPendingBridgeTasks();

        expect(_countActivePhotoOccurrences(bobLib, photoId), 0);
        expect(bobLib.trashItems.length, 1);
        expect(bobLib.trashItems.single.photo?.id, photoId);
        expect(bobLib.trashItems.single.deletedAtEpochMs, deleteTimeMs);
        expect(pair.bob.mergeEngine.trashBin.length, 1);
        expect(
          pair.bob.mergeEngine.trashBin[photoId]!.deletedAtMs,
          deleteTimeMs,
        );
        expect(pair.bob.mergeEngine.photos[photoId]!.isTrashed, isTrue);
      },
    );

    test(
      'R1-C：重启持久性 + 重复投递不产生重复 trash + 合法 photoRestore 恢复恰好 1 份且清空回收站',
      () async {
        final storage = _MemoryLibraryStorageHarness()..install();
        addTearDown(storage.uninstall);

        final bobHost = _MemoryNativeCoupleSyncHost('test/v118_r1c_bob_sync')
          ..install();
        addTearDown(bobHost.uninstall);

        final clock = _ManualClock(1771020000000);
        final pair = await _createPairedSpaceStores(
          clock: clock,
          customSpaceId: 'spc_r1_c',
          bobSyncChannel: bobHost.channel,
          bobDiskPersist: true,
        );
        addTearDown(pair.alice.dispose);

        final bobLib1 = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        await bobLib1.load();

        final bobTransport1 = _ScriptedPullTransport(
          deviceId: pair.bob.myDeviceId,
        );
        await pair.bob.connectTransport(bobTransport1);

        final bobBridge1 = CoupleLibraryBridge(
          libraryStore: bobLib1,
          coupleSpaceStore: pair.bob,
        );

        const albumId = 'alb_r1_c';
        const photoId = 'photo_r1_c_001';
        final upsertTimeMs = clock.nowMs + 1000;
        final deleteTimeMs = clock.nowMs + 6000;
        final restoreTimeMs = clock.nowMs + 12000;

        final delEnv = SyncCryptoHelper.sealOps(
          envelopeId: 'env_r1c_del',
          spaceId: pair.spaceId,
          senderMemberId: pair.alice.myMemberId,
          senderDeviceId: pair.alice.myDeviceId,
          keyVersion: 1,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: deleteTimeMs,
          ops: <SyncOp>[
            _buildSoftTrashOp(
              opId: 'op_r1c_del',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: deleteTimeMs,
              photoId: photoId,
              albumId: albumId,
            ),
          ],
        );
        final upsEnv = SyncCryptoHelper.sealOps(
          envelopeId: 'env_r1c_ups',
          spaceId: pair.spaceId,
          senderMemberId: pair.alice.myMemberId,
          senderDeviceId: pair.alice.myDeviceId,
          keyVersion: 1,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: upsertTimeMs,
          ops: <SyncOp>[
            _buildAlbumMetaOp(
              opId: 'op_r1c_alb',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: upsertTimeMs,
              albumId: albumId,
            ),
            _buildPhotoUpsertOp(
              opId: 'op_r1c_ups',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: upsertTimeMs,
              logicalCounter: 2,
              photoId: photoId,
              albumId: albumId,
              caption: '跨重启可恢复照片',
            ),
          ],
        );

        bobTransport1.enqueuePullBatch(<SyncEnvelopeV1>[delEnv]);
        await pair.bob.syncNow();
        bobTransport1.enqueuePullBatch(<SyncEnvelopeV1>[upsEnv]);
        await pair.bob.syncNow();
        await bobBridge1.flushPendingBridgeTasks();

        expect(_countActivePhotoOccurrences(bobLib1, photoId), 0);
        expect(bobLib1.trashItems.length, 1);

        // 落盘并销毁旧实例，模拟完整进程冷启动重启
        await bobLib1.flushChanges();
        await pair.bob.flushChanges();
        bobBridge1.dispose();
        await bobTransport1.dispose();
        pair.bob.dispose();
        bobLib1.dispose();

        // 冷启重建 AlbumLibraryStore + CoupleSpaceStore + CoupleLibraryBridge
        final bobLib2 = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        addTearDown(bobLib2.dispose);
        await bobLib2.load();

        final bobSpace2 = CoupleSpaceStore(
          syncChannel: bobHost.channel,
          nowMsProvider: clock.call,
          enableDiskPersistence: true,
        );
        addTearDown(bobSpace2.dispose);
        expect(await bobSpace2.load(), isTrue);

        final bobBridge2 = CoupleLibraryBridge(
          libraryStore: bobLib2,
          coupleSpaceStore: bobSpace2,
        );
        addTearDown(bobBridge2.dispose);

        // 重启后断言：仍严格 0 活跃 / 1 回收站
        expect(_countActivePhotoOccurrences(bobLib2, photoId), 0);
        expect(bobLib2.trashItems.length, 1);
        expect(bobLib2.trashItems.single.photo?.id, photoId);
        expect(bobLib2.trashItems.single.deletedAtEpochMs, deleteTimeMs);
        expect(bobSpace2.mergeEngine.trashBin.length, 1);
        expect(
          bobSpace2.mergeEngine.trashBin[photoId]!.deletedAtMs,
          deleteTimeMs,
        );

        final bobTransport2 = _ScriptedPullTransport(
          deviceId: bobSpace2.myDeviceId,
        );
        addTearDown(bobTransport2.dispose);
        await bobSpace2.connectTransport(bobTransport2);

        // 重复投递完全相同的 delete/upsert 以及新 opId 的重复语义 delete/upsert -> 不产生重复 trash
        final dupDelEnv = SyncCryptoHelper.sealOps(
          envelopeId: 'env_r1c_dup_del',
          spaceId: pair.spaceId,
          senderMemberId: pair.alice.myMemberId,
          senderDeviceId: pair.alice.myDeviceId,
          keyVersion: 1,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: deleteTimeMs,
          ops: <SyncOp>[
            _buildSoftTrashOp(
              opId: 'op_r1c_del_dup2',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: deleteTimeMs,
              photoId: photoId,
              albumId: albumId,
            ),
            _buildPhotoUpsertOp(
              opId: 'op_r1c_ups_dup2',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: upsertTimeMs,
              logicalCounter: 3,
              photoId: photoId,
              albumId: albumId,
              caption: '跨重启可恢复照片',
            ),
          ],
        );
        bobTransport2.enqueuePullBatch(<SyncEnvelopeV1>[
          delEnv,
          upsEnv,
          dupDelEnv,
        ]);
        await bobSpace2.syncNow();
        await bobBridge2.flushPendingBridgeTasks();

        expect(_countActivePhotoOccurrences(bobLib2, photoId), 0);
        expect(bobLib2.trashItems.length, 1);
        expect(bobSpace2.mergeEngine.trashBin.length, 1);

        // 投递合法 photoRestore -> 活跃相册恰好 1 份且 trashItems 彻底清空无残留
        final restoreEnv = SyncCryptoHelper.sealOps(
          envelopeId: 'env_r1c_restore',
          spaceId: pair.spaceId,
          senderMemberId: pair.alice.myMemberId,
          senderDeviceId: pair.alice.myDeviceId,
          keyVersion: 1,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: restoreTimeMs,
          ops: <SyncOp>[
            _buildRestoreOp(
              opId: 'op_r1c_restore',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: restoreTimeMs,
              photoId: photoId,
              albumId: albumId,
            ),
          ],
        );
        bobTransport2.enqueuePullBatch(<SyncEnvelopeV1>[restoreEnv]);
        final restoreSync = await bobSpace2.syncNow();
        expect(restoreSync.completedWithoutErrors, isTrue);
        await bobBridge2.flushPendingBridgeTasks();

        expect(_countActivePhotoOccurrences(bobLib2, photoId), 1);
        expect(bobLib2.trashItems, isEmpty);
        expect(bobSpace2.mergeEngine.photos[photoId]!.isTrashed, isFalse);
        expect(
          bobSpace2.mergeEngine.trashBin.values.where((e) => !e.isRestored),
          isEmpty,
        );
      },
    );

    test('R1-D：乱序到达软删仍受双心挚爱锁与策展人守护锁（含 albumMetaUpdate 后到重算）严格保护', () async {
      final storage = _MemoryLibraryStorageHarness()..install();
      addTearDown(storage.uninstall);

      final clock = _ManualClock(1771030000000);
      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r1_d',
      );
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      final bobLib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      addTearDown(bobLib.dispose);

      final bobTransport = _ScriptedPullTransport(
        deviceId: pair.bob.myDeviceId,
      );
      addTearDown(bobTransport.dispose);
      await pair.bob.connectTransport(bobTransport);

      final bobBridge = CoupleLibraryBridge(
        libraryStore: bobLib,
        coupleSpaceStore: pair.bob,
      );
      addTearDown(bobBridge.dispose);

      // 场景 1：双心挚爱锁保护乱序软删
      const favAlbumId = 'alb_r1d_fav';
      const favPhotoId = 'photo_r1d_fav';
      final t0 = clock.nowMs + 1000;
      final tDelFav = clock.nowMs + 5000;

      // Bob 先为该照片点亮珍藏心标（或伴侣收藏先于 upsert 存在）
      await pair.bob.toggleDualHeart(photoId: favPhotoId, liked: true);

      // Alice 乱序发出单方 photoSoftTrash（confirmedByBoth: false）先于 photoUpsert 到达
      final favBatchEnv = SyncCryptoHelper.sealOps(
        envelopeId: 'env_r1d_fav_batch',
        spaceId: pair.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: pair.alice.myDeviceId,
        keyVersion: 1,
        spaceKeyMaterial: pair.spaceKey,
        sentAtMs: tDelFav,
        ops: <SyncOp>[
          SyncOp(
            opId: 'op_r1d_alice_heart',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: t0,
              logicalCounter: 1,
              deviceId: pair.alice.myDeviceId,
            ),
            type: SyncOpType.dualHeartToggle,
            entityId: favPhotoId,
            payload: const <String, Object?>{'liked': true},
          ),
          _buildSoftTrashOp(
            opId: 'op_r1d_fav_del',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: tDelFav,
            photoId: favPhotoId,
            albumId: favAlbumId,
            confirmedByBoth: false,
          ),
          _buildAlbumMetaOp(
            opId: 'op_r1d_fav_alb',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: t0,
            albumId: favAlbumId,
            title: '双心挚爱册',
          ),
          _buildPhotoUpsertOp(
            opId: 'op_r1d_fav_ups',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: t0,
            logicalCounter: 2,
            photoId: favPhotoId,
            albumId: favAlbumId,
            caption: '双心珍藏照片',
          ),
        ],
      );
      bobTransport.enqueuePullBatch(<SyncEnvelopeV1>[favBatchEnv]);
      await pair.bob.syncNow();
      await bobBridge.flushPendingBridgeTasks();

      expect(_countActivePhotoOccurrences(bobLib, favPhotoId), 1);
      expect(
        bobLib.trashItems.where((t) => t.photo?.id == favPhotoId),
        isEmpty,
      );
      expect(pair.bob.mergeEngine.photos[favPhotoId]!.isTrashed, isFalse);

      // 场景 2：策展人守护锁（含 albumMetaUpdate 后到重算场景）
      const curatedAlbumId = 'alb_r1d_curated';
      const curatedPhotoId = 'photo_r1d_curated';
      final tCurUpsert = clock.nowMs + 10000;
      final tCurDel = clock.nowMs + 15000;
      final tCurMeta = clock.nowMs + 16000;

      // 第 1 批：非策展人 Alice 的乱序软删先到，随后 photoUpsert 到达（此时策展人 albumMetaUpdate 尚未到达）
      final curatedEarlyEnv = SyncCryptoHelper.sealOps(
        envelopeId: 'env_r1d_curated_early',
        spaceId: pair.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: pair.alice.myDeviceId,
        keyVersion: 1,
        spaceKeyMaterial: pair.spaceKey,
        sentAtMs: tCurDel,
        ops: <SyncOp>[
          _buildSoftTrashOp(
            opId: 'op_r1d_cur_del',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: tCurDel,
            photoId: curatedPhotoId,
            albumId: curatedAlbumId,
            confirmedByBoth: true,
          ),
          _buildPhotoUpsertOp(
            opId: 'op_r1d_cur_ups',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: tCurUpsert,
            photoId: curatedPhotoId,
            albumId: curatedAlbumId,
            caption: '策展人守护照',
          ),
        ],
      );
      bobTransport.enqueuePullBatch(<SyncEnvelopeV1>[curatedEarlyEnv]);
      await pair.bob.syncNow();
      await bobBridge.flushPendingBridgeTasks();

      // 第 2 批：宣告 Bob 为策展人的 albumMetaUpdate 后到 -> 触发重算撤销 Alice 越权软删
      final curatedMetaEnv = SyncCryptoHelper.sealOps(
        envelopeId: 'env_r1d_curated_meta',
        spaceId: pair.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: pair.alice.myDeviceId,
        keyVersion: 1,
        spaceKeyMaterial: pair.spaceKey,
        sentAtMs: tCurMeta,
        ops: <SyncOp>[
          _buildAlbumMetaOp(
            opId: 'op_r1d_cur_meta',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: tCurMeta,
            albumId: curatedAlbumId,
            title: '周序策展纪念册',
            collabMode: AlbumCollabMode.curatorGuarded,
            curatorMemberId: pair.bob.myMemberId,
          ),
        ],
      );
      bobTransport.enqueuePullBatch(<SyncEnvelopeV1>[curatedMetaEnv]);
      await pair.bob.syncNow();
      await bobBridge.flushPendingBridgeTasks();

      expect(_countActivePhotoOccurrences(bobLib, curatedPhotoId), 1);
      expect(
        bobLib.trashItems.where((t) => t.photo?.id == curatedPhotoId),
        isEmpty,
      );
      expect(pair.bob.mergeEngine.photos[curatedPhotoId]!.isTrashed, isFalse);
      expect(
        pair.bob.mergeEngine.trashBin.containsKey(curatedPhotoId),
        isFalse,
      );
    });
  });

  // ==========================================================================
  group('Group R3 · 缩略图/原图分 tier 独立追踪、断点重试、遗留字典序坏哈希替换与撤权阻止', () {
    test('R3-B：内存传输 全量模式原图失败独立追踪，恢复后非强制补传仅重传 original', () async {
      final storage = _MemoryLibraryStorageHarness()..install();
      addTearDown(storage.uninstall);

      final clock = _ManualClock(1773010000000);
      final aliceHost = _MemoryNativeCoupleSyncHost(
        'test/v118_r3b_alice_sync',
        mediaBytesProvider: (path, tier) =>
            Uint8List.fromList(utf8.encode('r3b_dav_${tier}_$path')),
      )..install();
      addTearDown(aliceHost.uninstall);

      var failOriginalPut = true;
      var thumbPutCount = 0;
      var originalPutCount = 0;

      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r3_b',
        aliceSyncChannel: aliceHost.channel,
      );
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      pair.alice.setBandwidthPolicy(SyncBandwidthPolicy.wifiFullMirror);
      final memoryTransport =
          _ScriptedPullTransport(deviceId: pair.alice.myDeviceId)
            ..reject = (tier) {
              if (tier == SyncBlobTier.original) {
                originalPutCount++;
                return failOriginalPut;
              }
              thumbPutCount++;
              return false;
            };
      addTearDown(memoryTransport.dispose);

      final memoryCfg = SyncTransportConfig(
        spaceId: pair.spaceId,
        memberId: pair.alice.myMemberId,
        deviceId: pair.alice.myDeviceId,
        bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
        onWifi: true,
      );
      expect(
        await pair.alice.connectTransport(
          memoryTransport,
          configOverride: memoryCfg,
        ),
        isTrue,
      );

      final aliceLib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      addTearDown(aliceLib.dispose);

      final aliceBridge = CoupleLibraryBridge(
        libraryStore: aliceLib,
        coupleSpaceStore: pair.alice,
      );
      addTearDown(aliceBridge.dispose);

      const photoId = 'photo_r3b_001';
      aliceLib.createAlbum(
        title: '网盘全量相册',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            photoId,
            assetPath: 'local_mock/r3b_lake.jpg',
            sha256: 'b' * 64,
          ),
        ],
      );
      await aliceBridge.flushPendingBridgeTasks();
      // 非 Cloud 通道的首次分层上传由后台微任务异步调度，等待其完成本轮落账。
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(
        aliceBridge.isPhotoMediaTierUploaded(
          photoId: photoId,
          tier: SyncBlobTier.thumbnail,
        ),
        isTrue,
      );
      expect(
        aliceBridge.isPhotoMediaTierUploaded(
          photoId: photoId,
          tier: SyncBlobTier.original,
        ),
        isFalse,
      );
      expect(
        aliceBridge.hasPendingPhotoMediaUpload(
          photoId: photoId,
          tier: SyncBlobTier.original,
        ),
        isTrue,
      );

      // 恢复 original 上传，重置计数器后非强制重试 -> 仅重传 original，不再重复上传 thumbnail
      failOriginalPut = false;
      thumbPutCount = 0;
      originalPutCount = 0;

      await aliceBridge.retryPendingPhotoMediaUploads(scanMissingShared: false);

      expect(thumbPutCount, 0);
      expect(originalPutCount, 1);
      expect(
        aliceBridge.isPhotoMediaTierUploaded(
          photoId: photoId,
          tier: SyncBlobTier.thumbnail,
        ),
        isTrue,
      );
      expect(
        aliceBridge.isPhotoMediaTierUploaded(
          photoId: photoId,
          tier: SyncBlobTier.original,
        ),
        isTrue,
      );
      expect(
        aliceBridge.hasPendingPhotoMediaUpload(
          photoId: photoId,
          tier: SyncBlobTier.original,
        ),
        isFalse,
      );
    });

    test('R3-C：遗留字典序靠前坏哈希 0000...0001 被新健康哈希（epoch>=1 + replaces）穿透合并与引擎替换，且延迟旧哈希不可覆写', () async {
      final storage = _MemoryLibraryStorageHarness()..install();
      addTearDown(storage.uninstall);

      final clock = _ManualClock(1773020000000);
      final aliceHost = _MemoryNativeCoupleSyncHost(
        'test/v118_r3c_alice_sync',
        mediaBytesProvider: (path, tier) =>
            Uint8List.fromList(utf8.encode('r3c_reupload_${tier}_$path')),
      )..install();
      addTearDown(aliceHost.uninstall);

      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r3_c',
        aliceSyncChannel: aliceHost.channel,
      );
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      const legacyBadThumb =
          '0000000000000000000000000000000000000000000000000000000000000001';
      const legacyBadOrig =
          '0000000000000000000000000000000000000000000000000000000000000002';
      const healthyHighThumb =
          'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff9999';
      const healthyHighOrig =
          'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff9998';

      // Part 1：验证离线合并（_mergeCoalescedOp）+ MergeEngine 精确穿透替换与防延迟回退
      const coalescePhotoId = 'photo_r3c_coalesce';
      const albumId = 'alb_r3c';

      // Bob 端预先存有旧版 epoch=0 的字典序极小坏哈希
      await pair.bob.addPhoto(
        photoId: coalescePhotoId,
        albumId: albumId,
        caption: '旧版盲写照',
        thumbBlobHash: legacyBadThumb,
        originalBlobHash: legacyBadOrig,
        thumbBlobEpoch: 0,
        originalBlobEpoch: 0,
      );
      expect(
        pair.bob.mergeEngine.photos[coalescePhotoId]!.thumbBlobHash,
        legacyBadThumb,
      );
      expect(pair.bob.mergeEngine.thumbBlobEpochFor(coalescePhotoId), 0);

      // Alice 离线队列先后入队旧坏哈希与新健康替换哈希 -> 触发 CoupleSpaceStore._mergeCoalescedOp
      await pair.alice.addPhoto(
        photoId: coalescePhotoId,
        albumId: albumId,
        caption: '旧版盲写照',
        thumbBlobHash: legacyBadThumb,
        originalBlobHash: legacyBadOrig,
        thumbBlobEpoch: 0,
        originalBlobEpoch: 0,
      );
      clock.advance(500);
      await pair.alice.addPhoto(
        photoId: coalescePhotoId,
        albumId: albumId,
        caption: '旧版盲写照',
        thumbBlobHash: healthyHighThumb,
        originalBlobHash: healthyHighOrig,
        thumbBlobEpoch: 1,
        originalBlobEpoch: 1,
        replacesThumbBlobHashes: const <String>[legacyBadThumb],
        replacesOriginalBlobHashes: const <String>[legacyBadOrig],
      );

      final snapAfterCoalesce = pair.alice.exportPersistenceSnapshot();
      final pendingList =
          (snapAfterCoalesce['pendingOutboundOps'] as List<dynamic>)
              .map((e) => SyncOp.fromJson(Map<String, dynamic>.from(e as Map)))
              .where(
                (op) =>
                    op.type == SyncOpType.photoUpsert &&
                    op.entityId == coalescePhotoId,
              )
              .toList();
      expect(pendingList.length, 1);
      final coalescedOp = pendingList.single;
      expect(coalescedOp.payload['thumbBlobHash'], healthyHighThumb);
      expect(coalescedOp.payload['originalBlobHash'], healthyHighOrig);
      expect(coalescedOp.payload['thumbBlobEpoch'], 1);
      expect(coalescedOp.payload['originalBlobEpoch'], 1);

      // 合并后的 op 投递给 Bob 的 MergeEngine -> 成功替换掉字典序更小的 0000...0001 / 0000...0002
      pair.bob.mergeEngine.applyOp(coalescedOp);
      expect(
        pair.bob.mergeEngine.photos[coalescePhotoId]!.thumbBlobHash,
        healthyHighThumb,
      );
      expect(
        pair.bob.mergeEngine.photos[coalescePhotoId]!.originalBlobHash,
        healthyHighOrig,
      );
      expect(
        pair.bob.mergeEngine.thumbBlobEpochFor(coalescePhotoId),
        greaterThanOrEqualTo(1),
      );
      expect(
        pair.bob.mergeEngine.originalBlobEpochFor(coalescePhotoId),
        greaterThanOrEqualTo(1),
      );

      // 延迟到达的旧失效哈希（即使 HLC 更新）绝不能覆写健康哈希
      clock.advance(5000);
      pair.bob.mergeEngine.applyOp(
        SyncOp(
          opId: 'op_r3c_late_stale_bad_hash',
          spaceId: pair.spaceId,
          authorMemberId: pair.alice.myMemberId,
          deviceId: pair.alice.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: clock.nowMs,
            logicalCounter: 9,
            deviceId: pair.alice.myDeviceId,
          ),
          type: SyncOpType.photoUpsert,
          entityId: coalescePhotoId,
          payload: const <String, Object?>{
            'albumId': albumId,
            'thumbBlobHash': legacyBadThumb,
            'originalBlobHash': legacyBadOrig,
            'thumbBlobEpoch': 0,
            'originalBlobEpoch': 0,
          },
        ),
      );
      expect(
        pair.bob.mergeEngine.photos[coalescePhotoId]!.thumbBlobHash,
        healthyHighThumb,
      );
      expect(
        pair.bob.mergeEngine.photos[coalescePhotoId]!.originalBlobHash,
        healthyHighOrig,
      );
    });

    test(
      'R3-D：等待重试期间撤销共享（改为 personal 或 surpriseDraft）立即清空 pending 且 0 次上传外发',
      () async {
        final storage = _MemoryLibraryStorageHarness()..install();
        addTearDown(storage.uninstall);

        final clock = _ManualClock(1773030000000);
        final aliceHost = _MemoryNativeCoupleSyncHost(
          'test/v118_r3d_alice_sync',
          mediaBytesProvider: (path, tier) =>
              Uint8List.fromList(utf8.encode('r3d_secret_${tier}_$path')),
        )..install();
        addTearDown(aliceHost.uninstall);

        final pair = await _createPairedSpaceStores(
          clock: clock,
          customSpaceId: 'spc_r3_d',
          aliceSyncChannel: aliceHost.channel,
        );
        addTearDown(pair.alice.dispose);
        addTearDown(pair.bob.dispose);

        var failAllBlobUploads = true;
        var blobUploadAttemptCount = 0;

        pair.alice.setBandwidthPolicy(SyncBandwidthPolicy.wifiFullMirror);
        final memoryTransport =
            _ScriptedPullTransport(deviceId: pair.alice.myDeviceId)
              ..reject = (tier) {
                blobUploadAttemptCount++;
                return failAllBlobUploads;
              };
        addTearDown(memoryTransport.dispose);

        expect(
          await pair.alice.connectTransport(
            memoryTransport,
            configOverride: SyncTransportConfig(
              spaceId: pair.spaceId,
              memberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
              onWifi: true,
            ),
          ),
          isTrue,
        );

        final aliceLib = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        addTearDown(aliceLib.dispose);

        final aliceBridge = CoupleLibraryBridge(
          libraryStore: aliceLib,
          coupleSpaceStore: pair.alice,
        );
        addTearDown(aliceBridge.dispose);

        // 创建两本共享相册：一本随后撤权为 personal，另一本随后撤权为 surpriseDraft
        const photoPersonal = 'photo_r3d_personal';
        const photoSurprise = 'photo_r3d_surprise';
        final albumToPersonal = aliceLib.createAlbum(
          title: '改私享相册',
          initialPhotos: <PhotoItem>[
            _makePhoto(
              photoPersonal,
              assetPath: 'local_mock/r3d_p1.jpg',
              sha256: 'd' * 64,
            ),
          ],
        );
        final albumToSurprise = aliceLib.createAlbum(
          title: '改惊喜盲盒草稿册',
          initialPhotos: <PhotoItem>[
            _makePhoto(
              photoSurprise,
              assetPath: 'local_mock/r3d_p2.jpg',
              sha256: 'e' * 64,
            ),
          ],
        );
        await aliceBridge.flushPendingBridgeTasks();

        expect(
          aliceBridge.hasPendingPhotoMediaUpload(
            photoId: photoPersonal,
            tier: SyncBlobTier.thumbnail,
          ),
          isTrue,
        );
        expect(
          aliceBridge.hasPendingPhotoMediaUpload(
            photoId: photoSurprise,
            tier: SyncBlobTier.thumbnail,
          ),
          isTrue,
        );

        // 撤权：分别改为 personal 与 surpriseDraft
        await aliceBridge.setAlbumIsolation(
          albumId: albumToPersonal.albumId,
          layer: SpaceIsolationLayer.personal,
        );
        await aliceBridge.setAlbumIsolation(
          albumId: albumToSurprise.albumId,
          layer: SpaceIsolationLayer.surpriseDraft,
          surpriseTeaserTitle: '生日彩蛋',
        );
        await aliceBridge.flushPendingBridgeTasks();

        // 恢复网络并清零上传计数 -> 触发重试必须严格 0 次上传且 pending 彻底清空
        failAllBlobUploads = false;
        blobUploadAttemptCount = 0;

        await aliceBridge.retryPendingPhotoMediaUploads(
          scanMissingShared: true,
        );

        expect(blobUploadAttemptCount, 0);
        expect(
          aliceBridge.hasPendingPhotoMediaUpload(
            photoId: photoPersonal,
            tier: SyncBlobTier.thumbnail,
          ),
          isFalse,
        );
        expect(
          aliceBridge.hasPendingPhotoMediaUpload(
            photoId: photoPersonal,
            tier: SyncBlobTier.original,
          ),
          isFalse,
        );
        expect(
          aliceBridge.hasPendingPhotoMediaUpload(
            photoId: photoSurprise,
            tier: SyncBlobTier.thumbnail,
          ),
          isFalse,
        );
        expect(
          aliceBridge.hasPendingPhotoMediaUpload(
            photoId: photoSurprise,
            tier: SyncBlobTier.original,
          ),
          isFalse,
        );
      },
    );
  });

  for (final kind in ['webdav', 'cloud', 'retired']) {
    for (final revoked in [false, true]) {
      for (final scoped in [false, true]) {
        test('Migrate $kind with revoked=$revoked scoped=$scoped', () async {
          final pair = await _createPairedSpaceStores(clock: _ManualClock());
          addTearDown(pair.alice.dispose);
          addTearDown(pair.bob.dispose);
          final snapshot = pair.alice.exportPersistenceSnapshot();
          (snapshot['space'] as Map)['transportKind'] = kind;
          snapshot['transportMeta'] = {
            'preferredTransportKind': kind,
            'endpointUrl': 'ignored',
            'lanHost': '192.168.1.2',
            'lanPort': 8123,
          };
          snapshot['lastPullCursor'] = 'old';
          snapshot['lastPullCursorsByTransport'] = {
            if (scoped) 'v2|space=${pair.spaceId}|kind=$kind|repo=old': 'old',
          };
          if (revoked) snapshot['revokedDeviceSpaceId'] = pair.spaceId;
          pair.alice.importPersistenceSnapshot(snapshot);
          expect(pair.alice.space.transportKind, SyncTransportKind.lan);
          expect(pair.alice.savedTransportMeta, {
            'preferredTransportKind': 'lan',
            'lanHost': '192.168.1.2',
            'lanPort': 8123,
          });
          expect(pair.alice.isOutboundSyncBlocked, revoked);
          expect(
            pair.alice.exportPersistenceSnapshot()['lastPullCursor'],
            isNull,
          );
          final transport = _ScriptedPullTransport(
            deviceId: pair.alice.myDeviceId,
          );
          addTearDown(transport.dispose);
          expect(await pair.alice.connectTransport(transport), !revoked);
          expect(
            transport.observedSinceCursors,
            revoked ? isEmpty : everyElement(isNull),
          );
        });
      }
    }
  }
  for (final mixed in [true, false]) {
    test('Partial pull leaves the cursor retryable, mixed=$mixed', () async {
      final clock = _ManualClock();
      final pair = await _createPairedSpaceStores(clock: clock);
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);
      final receiver = _ScriptedPullTransport(deviceId: pair.bob.myDeviceId);
      addTearDown(receiver.dispose);
      await pair.bob.connectTransport(receiver);
      final env = SyncCryptoHelper.sealOps(
        envelopeId: 'partial',
        spaceId: pair.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: pair.alice.myDeviceId,
        keyVersion: 1,
        spaceKeyMaterial: pair.spaceKey,
        sentAtMs: clock.nowMs,
        ops: [
          _buildSoftTrashOp(
            opId: 'delete_once',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: clock.nowMs,
            photoId: 'photo',
            albumId: 'album',
          ),
        ],
      );
      receiver.partial = true;
      receiver.enqueuePullBatch([if (mixed) env]);
      expect((await pair.bob.syncNow()).completedWithoutErrors, isFalse);
      receiver.partial = false;
      receiver.enqueuePullBatch([env]);
      expect((await pair.bob.syncNow()).completedWithoutErrors, isTrue);
      expect(receiver.observedSinceCursors.last, isNull);
      expect(
        pair.bob.mergeEngine.appliedOpIds.where((id) => id == 'delete_once'),
        hasLength(1),
      );
      await pair.bob.syncNow();
      expect(receiver.observedSinceCursors.last, 'scripted_cursor_2');
    });
  }

  test('A second LAN peer cannot inherit another peer cursor', () async {
    final pair = await _createPairedSpaceStores(clock: _ManualClock());
    addTearDown(pair.alice.dispose);
    addTearDown(pair.bob.dispose);
    Future<_ScriptedPullTransport> attach(String host) async {
      final transport = _ScriptedPullTransport(deviceId: pair.bob.myDeviceId);
      addTearDown(transport.dispose);
      expect(
        await pair.bob.connectTransport(
          transport,
          configOverride: SyncTransportConfig(
            spaceId: pair.spaceId,
            memberId: pair.bob.myMemberId,
            deviceId: pair.bob.myDeviceId,
            lanHost: host,
            lanPort: 8123,
          ),
        ),
        isTrue,
      );
      return transport;
    }

    final first = await attach('192.168.0.2');
    first.enqueuePullBatch([]);
    await pair.bob.syncNow();
    expect((await attach('192.168.0.3')).observedSinceCursors.first, isNull);
    expect(
      (await attach('192.168.0.2')).observedSinceCursors.first,
      'scripted_cursor_1',
    );
  });
}
