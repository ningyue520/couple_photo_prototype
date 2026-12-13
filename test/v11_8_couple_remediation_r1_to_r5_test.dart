import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/sync/cloud_sync_transport.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/webdav_sync_transport.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// ============================================================================
// 共享测试基础设施（100% 确定性虚拟时钟 / 内存原生宿主 / 假云端与 WebDAV 服务端）
// ============================================================================

class _ManualClock {
  _ManualClock([this.nowMs = 1770000000000]);

  int nowMs;

  int call() => nowMs;

  void advance(int deltaMs) => nowMs += deltaMs;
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
  _MemoryNativeCoupleSyncHost(
    String channelName, {
    this.mediaBytesProvider,
  }) : channel = MethodChannel(channelName);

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

  final List<List<SyncEnvelopeV1>> _pullQueue = <List<SyncEnvelopeV1>>[];
  final List<String?> observedSinceCursors = <String?>[];
  int _cursorSeq = 0;

  final StreamController<SyncTransportConnectionState> _stateCtrl =
      StreamController<SyncTransportConnectionState>.broadcast();
  final StreamController<SyncEnvelopeV1> _inboundCtrl =
      StreamController<SyncEnvelopeV1>.broadcast();
  final StreamController<CoViewState> _coViewCtrl =
      StreamController<CoViewState>.broadcast();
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
  SyncTransportKind get kind => SyncTransportKind.mock;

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
    return SyncPushResult(
      accepted: true,
      acceptedCount: envelopes.length,
    );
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

class _RecordedCloudCall {
  const _RecordedCloudCall({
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

class _FakeCloudHttpClient implements CloudHttpClient {
  _FakeCloudHttpClient(this._handler);

  final Future<CloudHttpResponse> Function(_RecordedCloudCall call) _handler;
  final List<_RecordedCloudCall> calls = <_RecordedCloudCall>[];

  @override
  Future<CloudHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const <String, String>{},
    Uint8List? bodyBytes,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final call = _RecordedCloudCall(
      method: method,
      uri: uri,
      headers: Map<String, String>.from(headers),
      bodyBytes: bodyBytes,
    );
    calls.add(call);
    return _handler(call);
  }

  @override
  Future<void> close() async {}
}

class _FakeCloudWebSocketConnection implements CloudWebSocketConnection {
  final StreamController<String> _inbound =
      StreamController<String>.broadcast();
  final Completer<void> _doneCompleter = Completer<void>();
  final List<String> sentFrames = <String>[];
  bool closed = false;

  void injectServerFrame(Map<String, Object?> frame) {
    if (!closed && !_inbound.isClosed) {
      _inbound.add(jsonEncode(frame));
    }
  }

  @override
  Stream<String> get messages => _inbound.stream;

  @override
  Future<void> get done => _doneCompleter.future;

  @override
  void sendText(String text) {
    if (closed) throw StateError('WebSocket already closed');
    sentFrames.add(text);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    if (closed) return;
    closed = true;
    await _inbound.close();
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }
}

class _ControllableCloudWebSocketConnector implements CloudWebSocketConnector {
  bool shouldFailConnect = false;
  final List<Uri> connectedUris = <Uri>[];
  final List<_FakeCloudWebSocketConnection> connections =
      <_FakeCloudWebSocketConnection>[];

  @override
  Future<CloudWebSocketConnection> connect(
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
    Iterable<String>? protocols,
  }) async {
    connectedUris.add(uri);
    if (shouldFailConnect) {
      throw const SocketException('Simulated WebSocket handshake failure');
    }
    final conn = _FakeCloudWebSocketConnection();
    connections.add(conn);
    return conn;
  }
}

/// 轻薄观测子类：记录 Store 传给 CloudSyncTransport.pullEnvelopes 的原始 sinceCursor 参数。
class _ObservingCloudSyncTransport extends CloudSyncTransport {
  _ObservingCloudSyncTransport({
    super.httpClient,
    super.webSocketConnector,
    super.credentialStore,
    super.nowMsProvider,
    super.enableRealtimeWebSocket,
  });

  final List<String?> receivedSinceCursors = <String?>[];

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) {
    receivedSinceCursors.add(sinceCursor);
    return super.pullEnvelopes(sinceCursor: sinceCursor, limit: limit);
  }
}

CloudHttpResponse _jsonResp(int statusCode, Map<String, Object?> body) {
  return CloudHttpResponse(
    statusCode: statusCode,
    bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode(body))),
  );
}

CloudHttpResponse _healthyCloudResponse(int nowMs) => _jsonResp(200, <
  String,
  Object?
>{
  'status': 'ok',
  'service': 'withyou-couple-sync',
  'apiVersion': 1,
  'protocolVersion': 1,
  'e2eeRequired': true,
  'zeroKnowledge': true,
  'r2DirectPresignEnabled': true,
  'serverTimeMs': nowMs,
});

CloudHttpResponse _validQuotaResponse(String spaceId, int nowMs) =>
    _jsonResp(200, <String, Object?>{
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

Map<String, Object?> _sealOpToCloudWireEnvelope({
  required String envelopeId,
  required String spaceId,
  required String senderMemberId,
  required String senderDeviceId,
  required String spaceKeyMaterial,
  required List<SyncOp> ops,
  required int sentAtMs,
}) {
  final env = SyncCryptoHelper.sealOps(
    envelopeId: envelopeId,
    spaceId: spaceId,
    senderMemberId: senderMemberId,
    senderDeviceId: senderDeviceId,
    keyVersion: 1,
    spaceKeyMaterial: spaceKeyMaterial,
    ops: ops,
    sentAtMs: sentAtMs,
  );
  return <String, Object?>{
    'protocolVersion': env.protocolVersion,
    'opId': env.envelopeId,
    'spaceId': env.spaceId,
    'senderMemberId': env.senderMemberId,
    'senderDeviceId': env.senderDeviceId,
    'keyVersion': env.keyVersion,
    'nonceB64': env.nonceB64,
    'ciphertextB64': env.ciphertextB64,
    'authTagB64': env.authTagB64,
    'aadB64': env.aadB64,
    'opCount': env.opCount,
    'sentAtMs': env.sentAtMs,
    if (env.contentDigest.isNotEmpty) 'contentDigest': env.contentDigest,
  };
}

Uint8List _encodeWebDavEnvelopePayload(List<SyncEnvelopeV1> envelopes) {
  return Uint8List.fromList(
    utf8.encode(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'protocolVersion': kCoupleSyncProtocolVersion,
        'envelopes': envelopes.map((e) => e.toJson()).toList(growable: false),
      }),
    ),
  );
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
  CloudSessionCredentialStore? aliceCredStore,
  CloudSessionCredentialStore? bobCredStore,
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
    cloudCredentialStore: aliceCredStore,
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
    cloudCredentialStore: bobCredStore,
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
    test('R1-A：分两次独立 pull（先 delete、后 delayed photoUpsert）-> 0 活跃 / 1 回收站并保留有效删除时间', () async {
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

      final bobTransport = _ScriptedPullTransport(deviceId: pair.bob.myDeviceId);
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
    });

    test('R1-B：单批同一次 pull 中 delete 排在 photoUpsert 前到达 -> 0 活跃 / 1 可恢复回收站条目', () async {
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

      final bobTransport = _ScriptedPullTransport(deviceId: pair.bob.myDeviceId);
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
      expect(pair.bob.mergeEngine.trashBin[photoId]!.deletedAtMs, deleteTimeMs);
      expect(pair.bob.mergeEngine.photos[photoId]!.isTrashed, isTrue);
    });

    test('R1-C：重启持久性 + 重复投递不产生重复 trash + 合法 photoRestore 恢复恰好 1 份且清空回收站', () async {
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
      expect(bobSpace2.mergeEngine.trashBin[photoId]!.deletedAtMs, deleteTimeMs);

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
      bobTransport2.enqueuePullBatch(<SyncEnvelopeV1>[delEnv, upsEnv, dupDelEnv]);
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
    });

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

      final bobTransport = _ScriptedPullTransport(deviceId: pair.bob.myDeviceId);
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
      expect(pair.bob.mergeEngine.trashBin.containsKey(curatedPhotoId), isFalse);
    });
  });

  // ==========================================================================
  // Group R2 · Cloud 鉴权状态分离、安全存储续期、实时 WS 门控与 UI 展示
  // ==========================================================================
  group('Group R2 · Cloud 鉴权状态分离、安全存储续期、实时 WS 门控与 UI 展示', () {
    test('R2-A：同一 CloudSyncTransport 四态精准区分（健康无会话 / 过期 / 吊销自动清凭据 / 网络不可达保留凭据）', () async {
      final clock = _ManualClock(1772000000000);
      const spaceId = 'spc_r2_a';
      const baseUrl = 'https://relay-r2a.example.com';
      final credStore = InMemoryCloudSessionCredentialStore();

      var scenario = 'healthy_no_session';
      final httpClient = _FakeCloudHttpClient((call) async {
        if (scenario == 'unreachable') {
          throw const SocketException('Simulated network unreachable');
        }
        if (call.method == 'GET' && call.uri.path == '/v1/health') {
          return _healthyCloudResponse(clock.nowMs);
        }
        if (call.method == 'GET' &&
            call.uri.path == CloudApiRoutes.spaceQuotaPath(spaceId)) {
          return switch (scenario) {
            'expired' => _jsonResp(401, const <String, Object?>{
              'error': 'TOKEN_EXPIRED',
              'message': 'Access token expired',
            }),
            'revoked_quota' => _jsonResp(403, const <String, Object?>{
              'error': 'DEVICE_REVOKED',
              'message': 'Device has been revoked',
            }),
            'revoked_refresh_reuse' => _jsonResp(401, const <String, Object?>{
              'error': 'TOKEN_EXPIRED',
              'message': 'Access token expired',
            }),
            _ => _validQuotaResponse(spaceId, clock.nowMs),
          };
        }
        if (call.method == 'POST' &&
            call.uri.path == CloudApiRoutes.sessionRefreshPath) {
          if (scenario == 'expired') {
            return _jsonResp(401, const <String, Object?>{
              'error': 'TOKEN_EXPIRED',
              'message': 'Refresh token expired',
            });
          }
          if (scenario == 'revoked_refresh_reuse') {
            return _jsonResp(401, const <String, Object?>{
              'error': 'TOKEN_REUSE_DETECTED',
              'message': 'Refresh token reuse detected',
            });
          }
        }
        return _jsonResp(404, const <String, Object?>{'error': 'NOT_FOUND'});
      });

      final wsConnector = _ControllableCloudWebSocketConnector();
      final transport = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConnector,
        credentialStore: credStore,
        nowMsProvider: clock.call,
      );
      addTearDown(transport.dispose);

      const baseCfg = SyncTransportConfig(
        spaceId: spaceId,
        memberId: 'mem_alice',
        deviceId: 'dev_alice_phone',
        cloudBaseUrl: baseUrl,
      );

      // 1) /v1/health 200 但无 session
      scenario = 'healthy_no_session';
      expect(await transport.connect(baseCfg), isFalse);
      expect(
        transport.readinessState,
        CloudReadinessState.backendReachableUnauthenticated,
      );
      expect(transport.isBackendReachable, isTrue);
      expect(transport.isAuthenticated, isFalse);

      // 2) 过期 session（/quota 401 + /sessions/refresh 401 TOKEN_EXPIRED）
      scenario = 'expired';
      await credStore.save(
        CloudStoredSession(
          spaceId: spaceId,
          memberId: 'mem_alice',
          deviceId: 'dev_alice_phone',
          baseUrl: baseUrl,
          accessToken: 'expired_access_tok',
          refreshToken: 'expired_refresh_tok',
          accessTokenExpiresAtMs: clock.nowMs + 600000,
          refreshTokenExpiresAtMs: clock.nowMs + 86400000,
        ),
      );
      expect(await transport.connect(baseCfg), isFalse);
      expect(transport.readinessState, CloudReadinessState.sessionExpired);
      expect(transport.diagnostics.isAuthError, isTrue);
      expect(transport.diagnostics.isNetworkError, isFalse);

      // 3a) 被吊销设备（/quota 403 DEVICE_REVOKED）-> 安全存储凭据被自动清空
      scenario = 'revoked_quota';
      await credStore.save(
        CloudStoredSession(
          spaceId: spaceId,
          memberId: 'mem_alice',
          deviceId: 'dev_alice_phone',
          baseUrl: baseUrl,
          accessToken: 'revoked_access_tok',
          refreshToken: 'revoked_refresh_tok',
          accessTokenExpiresAtMs: clock.nowMs + 600000,
          refreshTokenExpiresAtMs: clock.nowMs + 86400000,
        ),
      );
      expect(credStore.peek(spaceId), isNotNull);
      expect(await transport.connect(baseCfg), isFalse);
      expect(transport.readinessState, CloudReadinessState.deviceRevoked);
      expect(credStore.peek(spaceId), isNull);

      // 3b) 被吊销设备（refresh 401 TOKEN_REUSE_DETECTED）-> 同样标记 deviceRevoked 并清空安全凭据
      scenario = 'revoked_refresh_reuse';
      await credStore.save(
        CloudStoredSession(
          spaceId: spaceId,
          memberId: 'mem_alice',
          deviceId: 'dev_alice_phone',
          baseUrl: baseUrl,
          accessToken: 'reuse_access_tok',
          refreshToken: 'reuse_refresh_tok',
          accessTokenExpiresAtMs: clock.nowMs + 600000,
          refreshTokenExpiresAtMs: clock.nowMs + 86400000,
        ),
      );
      expect(await transport.connect(baseCfg), isFalse);
      expect(transport.readinessState, CloudReadinessState.deviceRevoked);
      expect(credStore.peek(spaceId), isNull);

      // 4) 端点网络不可达 -> endpointUnreachable / isNetworkError=true / isAuthError=false，且绝不清空有效安全凭据
      scenario = 'unreachable';
      await credStore.save(
        CloudStoredSession(
          spaceId: spaceId,
          memberId: 'mem_alice',
          deviceId: 'dev_alice_phone',
          baseUrl: baseUrl,
          accessToken: 'valid_access_tok',
          refreshToken: 'valid_refresh_tok',
          accessTokenExpiresAtMs: clock.nowMs + 600000,
          refreshTokenExpiresAtMs: clock.nowMs + 86400000,
        ),
      );
      expect(await transport.connect(baseCfg), isFalse);
      expect(transport.readinessState, CloudReadinessState.endpointUnreachable);
      expect(transport.diagnostics.isNetworkError, isTrue);
      expect(transport.diagnostics.isAuthError, isFalse);
      expect(credStore.peek(spaceId), isNotNull);
      expect(credStore.peek(spaceId)!.refreshToken, 'valid_refresh_tok');
    });

    test('R2-B：房间授权 -> 推拉同步 -> 冷启自动续期换签原子落盘 -> 解绑彻底清除安全凭据', () async {
      final clock = _ManualClock(1772010000000);
      final aliceHost = _MemoryNativeCoupleSyncHost('test/v118_r2b_alice_sync')
        ..install();
      addTearDown(aliceHost.uninstall);

      final credStore = InMemoryCloudSessionCredentialStore();
      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r2_b',
        aliceSyncChannel: aliceHost.channel,
        aliceCredStore: credStore,
        aliceDiskPersist: true,
      );
      addTearDown(pair.bob.dispose);

      const baseUrl = 'https://relay-r2b.example.com';
      var activeAccessToken = 'tok_access_r2b_v1';
      var activeRefreshToken = 'tok_refresh_r2b_v1';
      var forceV1AccessExpired = false;
      var refreshCount = 0;
      var cursorSeq = 0;
      final serverOps = <Map<String, Object?>>[];

      // 预先在云端放入一条伴侣 Bob 的初始操作
      cursorSeq += 1;
      serverOps.add(<String, Object?>{
        'serverCursor': cursorSeq,
        'receivedAtMs': clock.nowMs + 100,
        'envelope': _sealOpToCloudWireEnvelope(
          envelopeId: 'env_bob_init_1',
          spaceId: pair.spaceId,
          senderMemberId: pair.bob.myMemberId,
          senderDeviceId: pair.bob.myDeviceId,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: clock.nowMs + 100,
          ops: <SyncOp>[
            _buildPhotoUpsertOp(
              opId: 'op_bob_init_1',
              spaceId: pair.spaceId,
              authorMemberId: pair.bob.myMemberId,
              deviceId: pair.bob.myDeviceId,
              physicalMs: clock.nowMs + 100,
              photoId: 'photo_bob_cloud_1',
              albumId: 'alb_cloud_shared',
              caption: '伴侣云端第一张图',
            ),
          ],
        ),
      });

      final wsConnector = _ControllableCloudWebSocketConnector();
      CloudHttpClient buildHttpClient() {
        return _FakeCloudHttpClient((call) async {
          if (call.method == 'GET' && call.uri.path == '/v1/health') {
            return _healthyCloudResponse(clock.nowMs);
          }
          if (call.method == 'POST' &&
              call.uri.path == CloudApiRoutes.pairingRoomsPath) {
            return _jsonResp(201, <String, Object?>{
              'roomCode': 'WY8899AA',
              'spaceId': pair.spaceId,
              'memberId': pair.alice.myMemberId,
              'deviceId': pair.alice.myDeviceId,
              'expiresAtMs': clock.nowMs + 600000,
              'accessToken': activeAccessToken,
              'refreshToken': activeRefreshToken,
              'accessTokenExpiresAtMs': clock.nowMs + 900000,
              'refreshTokenExpiresAtMs': clock.nowMs + 86400000,
            });
          }
          if (call.method == 'POST' &&
              call.uri.path == CloudApiRoutes.sessionRefreshPath) {
            final body =
                jsonDecode(utf8.decode(call.bodyBytes!))
                    as Map<String, dynamic>;
            if (body['refreshToken'] != activeRefreshToken) {
              return _jsonResp(401, const <String, Object?>{
                'error': 'TOKEN_REUSE_DETECTED',
                'message': 'Stale refresh token',
              });
            }
            refreshCount += 1;
            activeAccessToken = 'tok_access_r2b_v2';
            activeRefreshToken = 'tok_refresh_r2b_v2';
            forceV1AccessExpired = false;
            return _jsonResp(200, <String, Object?>{
              'spaceId': pair.spaceId,
              'memberId': pair.alice.myMemberId,
              'deviceId': pair.alice.myDeviceId,
              'accessToken': activeAccessToken,
              'refreshToken': activeRefreshToken,
              'accessTokenExpiresAtMs': clock.nowMs + 1800000,
              'refreshTokenExpiresAtMs': clock.nowMs + 172800000,
            });
          }
          if (call.uri.path == CloudApiRoutes.spaceQuotaPath(pair.spaceId)) {
            if (forceV1AccessExpired &&
                call.headers['Authorization'] == 'Bearer tok_access_r2b_v1') {
              return _jsonResp(401, const <String, Object?>{
                'error': 'TOKEN_EXPIRED',
                'message': 'Access token expired',
              });
            }
            if (call.headers['Authorization'] != 'Bearer $activeAccessToken') {
              return _jsonResp(401, const <String, Object?>{
                'error': 'UNAUTHORIZED',
              });
            }
            return _validQuotaResponse(pair.spaceId, clock.nowMs);
          }
          if (call.uri.path == CloudApiRoutes.spaceOpsPath(pair.spaceId)) {
            if (call.headers['Authorization'] != 'Bearer $activeAccessToken') {
              return _jsonResp(401, const <String, Object?>{
                'error': 'TOKEN_EXPIRED',
              });
            }
            if (call.method == 'POST') {
              final body =
                  jsonDecode(utf8.decode(call.bodyBytes!))
                      as Map<String, dynamic>;
              final envs = body['envelopes'] as List<dynamic>;
              final acceptedIds = <String>[];
              for (final raw in envs) {
                final envMap = Map<String, Object?>.from(raw as Map);
                cursorSeq += 1;
                acceptedIds.add(envMap['opId'] as String);
                serverOps.add(<String, Object?>{
                  'serverCursor': cursorSeq,
                  'receivedAtMs': clock.nowMs,
                  'envelope': envMap,
                });
              }
              return _jsonResp(200, <String, Object?>{
                'spaceId': pair.spaceId,
                'acceptedOpIds': acceptedIds,
                'duplicateOpIds': const <String>[],
                'latestCursor': cursorSeq,
                'serverTimeMs': clock.nowMs,
              });
            }
            if (call.method == 'GET') {
              final since =
                  int.tryParse(call.uri.queryParameters['sinceCursor'] ?? '0') ??
                  0;
              final filtered = serverOps
                  .where((item) => (item['serverCursor'] as int) > since)
                  .toList(growable: false);
              return _jsonResp(200, <String, Object?>{
                'spaceId': pair.spaceId,
                'sinceCursor': since,
                'nextCursor': filtered.isNotEmpty
                    ? filtered.last['serverCursor']
                    : since,
                'latestCursor': cursorSeq,
                'hasMore': false,
                'items': filtered,
                'serverTimeMs': clock.nowMs,
              });
            }
          }
          if (call.method == 'POST' &&
              call.uri.path == CloudApiRoutes.spaceUnbindPath(pair.spaceId)) {
            return _jsonResp(200, <String, Object?>{
              'ok': true,
              'spaceId': pair.spaceId,
            });
          }
          return _jsonResp(404, const <String, Object?>{'error': 'NOT_FOUND'});
        });
      }

      // 1) 通过 enrollCloudHostRoom 获取令牌对、自动存入安全存储并建连同步
      final enrollRes = await pair.alice.enrollCloudHostRoom(
        cloudBaseUrl: baseUrl,
        transportFactory: () => CloudSyncTransport(
          httpClient: buildHttpClient(),
          webSocketConnector: wsConnector,
          credentialStore: credStore,
          nowMsProvider: clock.call,
        ),
      );
      expect(enrollRes, isNotNull);
      expect(enrollRes!.ok, isTrue);
      expect(credStore.peek(pair.spaceId), isNotNull);
      expect(credStore.peek(pair.spaceId)!.refreshToken, 'tok_refresh_r2b_v1');
      expect(pair.alice.isCloudAuthenticated, isTrue);

      // 写入一条 Alice 本地变更并同步（验证 push & pull 均成功）
      await pair.alice.addPhoto(
        photoId: 'photo_alice_cloud_1',
        albumId: 'alb_cloud_shared',
        caption: '林晚云端首图',
      );
      final firstSync = await pair.alice.syncNow();
      expect(firstSync.completedWithoutErrors, isTrue);
      expect(
        pair.alice.mergeEngine.photos.containsKey('photo_bob_cloud_1'),
        isTrue,
      );
      expect(serverOps.length, greaterThanOrEqualTo(2));

      // 2) 模拟冷启动重启：落盘销毁旧 Store，并让 v1 accessToken 过期同时服务端新增一条伴侣操作
      await pair.alice.flushChanges();
      await pair.alice.disconnectTransport(
        disposeTransport: true,
        preserveSavedTransportKind: true,
      );
      pair.alice.dispose();

      clock.advance(10000);
      forceV1AccessExpired = true;
      cursorSeq += 1;
      serverOps.add(<String, Object?>{
        'serverCursor': cursorSeq,
        'receivedAtMs': clock.nowMs,
        'envelope': _sealOpToCloudWireEnvelope(
          envelopeId: 'env_bob_after_restart',
          spaceId: pair.spaceId,
          senderMemberId: pair.bob.myMemberId,
          senderDeviceId: pair.bob.myDeviceId,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: clock.nowMs,
          ops: <SyncOp>[
            _buildPhotoUpsertOp(
              opId: 'op_bob_after_restart',
              spaceId: pair.spaceId,
              authorMemberId: pair.bob.myMemberId,
              deviceId: pair.bob.myDeviceId,
              physicalMs: clock.nowMs,
              photoId: 'photo_bob_cloud_2',
              albumId: 'alb_cloud_shared',
              caption: '冷启续期后拉到的新图',
            ),
          ],
        ),
      });

      final coldAlice = CoupleSpaceStore(
        syncChannel: aliceHost.channel,
        cloudCredentialStore: credStore,
        nowMsProvider: clock.call,
        enableDiskPersistence: true,
      );
      addTearDown(coldAlice.dispose);
      expect(await coldAlice.load(), isTrue);

      final reconnected = await coldAlice.autoReconnectFromSavedMeta(
        <SyncTransportKind, CoupleSyncTransport Function()>{
          SyncTransportKind.cloud: () => CloudSyncTransport(
            httpClient: buildHttpClient(),
            webSocketConnector: wsConnector,
            credentialStore: credStore,
            nowMsProvider: clock.call,
          ),
        },
      );
      expect(reconnected, isTrue);
      expect(refreshCount, 1);
      expect(credStore.peek(pair.spaceId)!.accessToken, 'tok_access_r2b_v2');
      expect(credStore.peek(pair.spaceId)!.refreshToken, 'tok_refresh_r2b_v2');
      expect(coldAlice.isCloudAuthenticated, isTrue);
      expect(
        coldAlice.mergeEngine.photos.containsKey('photo_bob_cloud_2'),
        isTrue,
      );

      // 3) 解绑后安全存储凭据被彻底清除
      await coldAlice.gracefulUnbind(keepCompleteLocalCopy: true);
      expect(credStore.peek(pair.spaceId), isNull);
    });

    test('R2-C：实时功能强要求活的已鉴权 WebSocket（WS 失败降级 authenticatedHttpOnly，WS 成功升格 cloudRealtime）', () async {
      final clock = _ManualClock(1772020000000);
      final credStore = InMemoryCloudSessionCredentialStore();
      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r2_c',
        aliceCredStore: credStore,
      );
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      const baseUrl = 'https://relay-r2c.example.com';
      final httpClient = _FakeCloudHttpClient((call) async {
        if (call.method == 'GET' && call.uri.path == '/v1/health') {
          return _healthyCloudResponse(clock.nowMs);
        }
        if (call.uri.path == CloudApiRoutes.spaceQuotaPath(pair.spaceId)) {
          return _validQuotaResponse(pair.spaceId, clock.nowMs);
        }
        if (call.method == 'GET' &&
            call.uri.path == CloudApiRoutes.spaceOpsPath(pair.spaceId)) {
          return _jsonResp(200, <String, Object?>{
            'spaceId': pair.spaceId,
            'sinceCursor': 0,
            'nextCursor': 0,
            'latestCursor': 0,
            'hasMore': false,
            'items': const <Object?>[],
            'serverTimeMs': clock.nowMs,
          });
        }
        return _jsonResp(200, const <String, Object?>{'ok': true});
      });

      final wsConnector = _ControllableCloudWebSocketConnector()
        ..shouldFailConnect = true;

      final cfg = SyncTransportConfig(
        spaceId: pair.spaceId,
        memberId: pair.alice.myMemberId,
        deviceId: pair.alice.myDeviceId,
        cloudBaseUrl: baseUrl,
        sessionToken: 'tok_r2c_valid',
        extra: const <String, Object?>{'refreshToken': 'ref_r2c_valid'},
      );

      // 1) /quota 200 但 WS 建连失败 -> authenticatedHttpOnly，绝不冒充 cloudRealtime 或 hasLiveConnectedPeer
      final tHttpOnly = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConnector,
        credentialStore: credStore,
        nowMsProvider: clock.call,
        baseReconnectDelay: const Duration(hours: 1),
        maxReconnectDelay: const Duration(hours: 1),
        maxReconnectAttempts: 3,
      );
      addTearDown(tHttpOnly.dispose);

      expect(
        await pair.alice.connectTransport(tHttpOnly, configOverride: cfg),
        isTrue,
      );
      expect(
        pair.alice.cloudReadinessState,
        CloudReadinessState.authenticatedHttpOnly,
      );
      expect(pair.alice.isCloudAuthenticated, isTrue);
      expect(pair.alice.isCloudRealtimeWebSocketLive, isFalse);
      expect(pair.alice.hasLiveConnectedPeer, isFalse);
      expect(pair.alice.syncStatus, isNot(CoupleSyncStatus.cloudRealtime));

      // 2) WS 建连成功 -> 升级为 authenticatedRealtime & CoupleSyncStatus.cloudRealtime
      wsConnector.shouldFailConnect = false;
      final tRealtime = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConnector,
        credentialStore: credStore,
        nowMsProvider: clock.call,
      );
      addTearDown(tRealtime.dispose);

      expect(
        await pair.alice.connectTransport(tRealtime, configOverride: cfg),
        isTrue,
      );
      expect(
        pair.alice.cloudReadinessState,
        CloudReadinessState.authenticatedRealtime,
      );
      expect(pair.alice.isCloudAuthenticated, isTrue);
      expect(pair.alice.isCloudRealtimeWebSocketLive, isTrue);
      expect(pair.alice.syncStatus, CoupleSyncStatus.cloudRealtime);

      // 注入伴侣在线 WS presence 帧后，hasLiveConnectedPeer 变为 true
      wsConnector.connections.last.injectServerFrame(<String, Object?>{
        'type': 'presence',
        'event': 'connected',
        'deviceId': pair.bob.myDeviceId,
        'memberId': pair.bob.myMemberId,
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(pair.alice.hasLiveConnectedPeer, isTrue);
    });

    testWidgets(
      'R2-D：CoupleSyncCenterPage 保持底层鉴权诊断与撤权锁定，UI 不暴露云端徽章/横幅且绝不出现“云端加密中继已就绪”',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1100);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final clock = _ManualClock(1772030000000);
        final credStore = InMemoryCloudSessionCredentialStore();
        final pair = (await tester.runAsync(
          () => _createPairedSpaceStores(
            clock: clock,
            customSpaceId: 'spc_r2_d',
            aliceCredStore: credStore,
          ),
        ))!;
        addTearDown(pair.alice.dispose);
        addTearDown(pair.bob.dispose);

        var uiScenario = 'healthy_no_session';
        final createdTransports = <CloudSyncTransport>[];
        addTearDown(() async {
          for (final t in createdTransports) {
            await t.dispose();
          }
        });

        CloudSyncTransport createCloudTransport() {
          final client = _FakeCloudHttpClient((call) async {
            if (uiScenario == 'unreachable') {
              throw const SocketException('Simulated unreachable endpoint');
            }
            if (call.method == 'GET' && call.uri.path == '/v1/health') {
              return _healthyCloudResponse(clock.nowMs);
            }
            if (call.uri.path == CloudApiRoutes.spaceQuotaPath(pair.spaceId)) {
              if (uiScenario == 'bootstrap_valid') {
                return _validQuotaResponse(pair.spaceId, clock.nowMs);
              }
              if (uiScenario == 'expired') {
                return _jsonResp(401, const <String, Object?>{
                  'error': 'TOKEN_EXPIRED',
                  'message': 'Session expired',
                });
              }
              if (uiScenario == 'revoked') {
                return _jsonResp(403, const <String, Object?>{
                  'error': 'DEVICE_REVOKED',
                  'message': 'Device revoked',
                });
              }
            }
            if (uiScenario == 'bootstrap_valid' &&
                call.method == 'GET' &&
                call.uri.path == CloudApiRoutes.spaceOpsPath(pair.spaceId)) {
              return _jsonResp(200, <String, Object?>{
                'spaceId': pair.spaceId,
                'sinceCursor': 0,
                'nextCursor': 0,
                'latestCursor': 0,
                'hasMore': false,
                'items': const <Object?>[],
                'serverTimeMs': clock.nowMs,
              });
            }
            if (call.method == 'POST' &&
                call.uri.path == CloudApiRoutes.sessionRefreshPath) {
              return _jsonResp(401, const <String, Object?>{
                'error': 'TOKEN_EXPIRED',
              });
            }
            return _jsonResp(401, const <String, Object?>{
              'error': 'UNAUTHORIZED',
            });
          });
          final t = CloudSyncTransport(
            httpClient: client,
            webSocketConnector: _ControllableCloudWebSocketConnector(),
            credentialStore: credStore,
            nowMsProvider: clock.call,
          );
          createdTransports.add(t);
          return t;
        }

        await tester.pumpWidget(
          MaterialApp(
            home: CoupleSyncCenterPage(
              store: pair.alice,
              theme: _testTheme(),
              cloudTransportFactory: createCloudTransport,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        // 极简同步页不再堆砌云中继配置表单，而是在历史 Cloud 态主卡精准展示四态徽章与错误横幅
        Future<void> triggerCloudConnect({
          required String scenarioName,
          String token = '',
        }) async {
          await tester.runAsync(() async {
            final transport = createCloudTransport();
            // 先挂接活跃 CloudSyncTransport 建立历史云端同步上下文，再模拟该会话切入目标诊断场景
            uiScenario = 'bootstrap_valid';
            await pair.alice.connectTransport(
              transport,
              configOverride: SyncTransportConfig(
                spaceId: pair.spaceId,
                memberId: pair.alice.myMemberId,
                deviceId: pair.alice.myDeviceId,
                endpointUrl: 'https://relay-r2d.example.com',
                cloudBaseUrl: 'https://relay-r2d.example.com',
                sessionToken: 'bootstrap_tok',
                bandwidthPolicy: pair.alice.space.bandwidthPolicy,
              ),
            );
            await credStore.clear(spaceId: pair.spaceId);
            if (token.isEmpty) {
              await transport.clearPersistedSession(spaceId: pair.spaceId);
            }
            uiScenario = scenarioName;
            await pair.alice.connectTransport(
              transport,
              configOverride: SyncTransportConfig(
                spaceId: pair.spaceId,
                memberId: pair.alice.myMemberId,
                deviceId: pair.alice.myDeviceId,
                endpointUrl: 'https://relay-r2d.example.com',
                cloudBaseUrl: 'https://relay-r2d.example.com',
                sessionToken: token.isEmpty ? null : token,
                bandwidthPolicy: pair.alice.space.bandwidthPolicy,
              ),
            );
          });
          await tester.pump(const Duration(milliseconds: 250));
        }

        // 1) 健康无会话：底层保留未认证门控，UI 仅局域网（不暴露云端徽章与横幅）
        await triggerCloudConnect(scenarioName: 'healthy_no_session');
        expect(
          pair.alice.cloudReadinessState,
          CloudReadinessState.backendReachableUnauthenticated,
        );
        expect(
          find.byKey(const Key('cloud_readiness_status_badge')),
          findsNothing,
        );
        expect(find.byKey(const Key('cloud_auth_error_banner')), findsNothing);
        expect(
          find.byKey(const Key('cloud_network_error_banner')),
          findsNothing,
        );
        expect(find.byKey(const Key('sync_show_my_lan_qr_btn')), findsOneWidget);
        expect(find.byKey(const Key('scan_lan_qr_btn')), findsOneWidget);
        expect(find.textContaining('云端加密中继已就绪'), findsNothing);

        // 2) 会话过期：底层准确识别过期，UI 仍保留局域网出码/扫码能力且无云端入口
        await triggerCloudConnect(
          scenarioName: 'expired',
          token: 'expired_manual_tok',
        );
        expect(
          pair.alice.cloudReadinessState,
          CloudReadinessState.sessionExpired,
        );
        expect(
          find.byKey(const Key('cloud_readiness_status_badge')),
          findsNothing,
        );
        expect(find.byKey(const Key('cloud_auth_error_banner')), findsNothing);
        expect(
          find.byKey(const Key('cloud_network_error_banner')),
          findsNothing,
        );
        expect(find.byKey(const Key('sync_show_my_lan_qr_btn')), findsOneWidget);
        expect(find.byKey(const Key('scan_lan_qr_btn')), findsOneWidget);
        expect(find.textContaining('云端加密中继已就绪'), findsNothing);

        // 3) 网络不可达（置于终态撤权前检验，因已吊销设备严禁通过普通 connectTransport 洗白）
        await triggerCloudConnect(
          scenarioName: 'unreachable',
          token: 'valid_manual_tok',
        );
        expect(
          pair.alice.cloudReadinessState,
          CloudReadinessState.endpointUnreachable,
        );
        expect(
          find.byKey(const Key('cloud_readiness_status_badge')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('cloud_network_error_banner')),
          findsNothing,
        );
        expect(find.byKey(const Key('cloud_auth_error_banner')), findsNothing);
        expect(find.byKey(const Key('sync_show_my_lan_qr_btn')), findsOneWidget);
        expect(find.textContaining('云端加密中继已就绪'), findsNothing);

        // 4) 设备已吊销（不可洗白终态）：UI 严格禁止 LAN 出码/扫码，并展示撤权横幅与本地退场按钮
        await triggerCloudConnect(
          scenarioName: 'revoked',
          token: 'revoked_manual_tok',
        );
        expect(
          pair.alice.cloudReadinessState,
          CloudReadinessState.deviceRevoked,
        );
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
        expect(
          find.byKey(const Key('sync_revoked_local_exit_btn')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('sync_show_my_lan_qr_btn')), findsNothing);
        expect(find.byKey(const Key('scan_lan_qr_btn')), findsNothing);
        expect(
          find.byKey(const Key('cloud_network_error_banner')),
          findsNothing,
        );
        expect(find.textContaining('云端加密中继已就绪'), findsNothing);

        // 卸载页面并排干 Toast 定时器，保证 0 挂起 Timer
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );
  });

  // ==========================================================================
  // Group R3 · 缩略图/原图分 tier 独立追踪、断点重试、遗留字典序坏哈希替换与撤权阻止
  // ==========================================================================
  group('Group R3 · 缩略图/原图分 tier 独立追踪、断点重试、遗留字典序坏哈希替换与撤权阻止', () {
    test('R3-A：Cloud 缩略图/原图分别注入超时 -> 绝不提前发布未确认哈希 -> 重启后断点续传补齐原图', () async {
      final storage = _MemoryLibraryStorageHarness()..install();
      addTearDown(storage.uninstall);

      final clock = _ManualClock(1773000000000);
      final aliceHost = _MemoryNativeCoupleSyncHost(
        'test/v118_r3a_alice_sync',
        mediaBytesProvider: (path, tier) => Uint8List.fromList(
          utf8.encode('r3a_media_${tier}_${path}_0123456789abcdef'),
        ),
      )..install();
      addTearDown(aliceHost.uninstall);

      final credStore = InMemoryCloudSessionCredentialStore();
      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r3_a',
        aliceSyncChannel: aliceHost.channel,
        aliceCredStore: credStore,
        aliceDiskPersist: true,
      );
      addTearDown(pair.bob.dispose);

      var failThumbUpload = true;
      var failOriginalUpload = true;
      var presignAttemptCount = 0;
      var detectedUnboundedRetryLoop = false;
      final uploadedByTier = <String, int>{'thumb': 0, 'original': 0};
      final r2Storage = <String, Uint8List>{};
      final keyTierMap = <String, String>{};
      const baseUrl = 'https://relay-r3a.example.com';

      CloudHttpClient buildCloudClient() {
        return _FakeCloudHttpClient((call) async {
          if (call.method == 'GET' && call.uri.path == '/v1/health') {
            return _healthyCloudResponse(clock.nowMs);
          }
          if (call.uri.path == CloudApiRoutes.spaceQuotaPath(pair.spaceId)) {
            return _validQuotaResponse(pair.spaceId, clock.nowMs);
          }
          if (call.uri.path == CloudApiRoutes.spaceOpsPath(pair.spaceId)) {
            if (call.method == 'POST') {
              final body =
                  jsonDecode(utf8.decode(call.bodyBytes!))
                      as Map<String, dynamic>;
              final envs = body['envelopes'] as List<dynamic>;
              return _jsonResp(200, <String, Object?>{
                'spaceId': pair.spaceId,
                'acceptedOpIds': envs
                    .map((e) => (e as Map)['opId'].toString())
                    .toList(),
                'duplicateOpIds': const <String>[],
                'latestCursor': 1,
                'serverTimeMs': clock.nowMs,
              });
            }
            return _jsonResp(200, <String, Object?>{
              'spaceId': pair.spaceId,
              'sinceCursor': 0,
              'nextCursor': 0,
              'latestCursor': 0,
              'hasMore': false,
              'items': const <Object?>[],
              'serverTimeMs': clock.nowMs,
            });
          }
          if (call.method == 'POST' &&
              call.uri.path ==
                  CloudApiRoutes.spaceBlobsPresignPath(pair.spaceId)) {
            presignAttemptCount += 1;
            if (presignAttemptCount > 24) {
              detectedUnboundedRetryLoop = true;
              failThumbUpload = false;
              failOriginalUpload = false;
            }
            final body =
                jsonDecode(utf8.decode(call.bodyBytes!))
                    as Map<String, dynamic>;
            final sha = body['sha256'] as String;
            final tier = body['tier'] as String? ?? 'thumb';
            final key = 'spaces/${pair.spaceId}/blobs/$sha.enc';
            keyTierMap[key] = tier;
            if (r2Storage.containsKey(key)) {
              return _jsonResp(200, <String, Object?>{
                'spaceId': pair.spaceId,
                'sha256': sha,
                'objectKey': key,
                'operation': 'put',
                'alreadyExists': true,
                'url': null,
                'method': 'PUT',
                'requiredHeaders': const <String, String>{},
                'expiresAtMs': clock.nowMs + 300000,
              });
            }
            return _jsonResp(200, <String, Object?>{
              'spaceId': pair.spaceId,
              'sha256': sha,
              'objectKey': key,
              'operation': 'put',
              'alreadyExists': false,
              'url':
                  'https://acct.r2.cloudflarestorage.com/withyou-blobs/$key?X-Amz-Algorithm=AWS4-HMAC-SHA256',
              'method': 'PUT',
              'requiredHeaders': <String, String>{
                'Content-Type': 'application/octet-stream',
                'Content-Length': '${body['contentLength']}',
              },
              'expiresAtMs': clock.nowMs + 300000,
            });
          }
          if (call.uri.host == 'acct.r2.cloudflarestorage.com' &&
              call.method == 'PUT') {
            final key = call.uri.path.replaceFirst('/withyou-blobs/', '');
            final tier = keyTierMap[key] ?? 'thumb';
            if (tier == 'thumb' && failThumbUpload) {
              throw TimeoutException('Simulated thumbnail upload timeout');
            }
            if (tier == 'original' && failOriginalUpload) {
              throw TimeoutException('Simulated original upload timeout');
            }
            uploadedByTier[tier] = (uploadedByTier[tier] ?? 0) + 1;
            r2Storage[key] = Uint8List.fromList(call.bodyBytes!);
            return CloudHttpResponse(statusCode: 200, bodyBytes: Uint8List(0));
          }
          return _jsonResp(404, const <String, Object?>{'error': 'NOT_FOUND'});
        });
      }

      pair.alice.setBandwidthPolicy(SyncBandwidthPolicy.wifiFullMirror);
      final cloudTransport1 = CloudSyncTransport(
        httpClient: buildCloudClient(),
        webSocketConnector: _ControllableCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: clock.call,
        enableRealtimeWebSocket: false,
      );
      final cloudCfg = SyncTransportConfig(
        spaceId: pair.spaceId,
        memberId: pair.alice.myMemberId,
        deviceId: pair.alice.myDeviceId,
        cloudBaseUrl: baseUrl,
        sessionToken: 'tok_r3a_valid',
        bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
        onWifi: true,
        extra: const <String, Object?>{'refreshToken': 'ref_r3a_valid'},
      );
      expect(
        await pair.alice.connectTransport(
          cloudTransport1,
          configOverride: cloudCfg,
        ),
        isTrue,
      );

      final aliceLib1 = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await aliceLib1.load();

      final aliceBridge1 = CoupleLibraryBridge(
        libraryStore: aliceLib1,
        coupleSpaceStore: pair.alice,
      );

      // 阶段 1：缩略图和原图均超时失败 -> 绝不提前发布未确认哈希
      const photoId = 'photo_r3a_001';
      aliceLib1.createAlbum(
        title: '云端全量原图册',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            photoId,
            assetPath: 'local_mock/r3a_sunset.jpg',
            sha256: 'a' * 64,
          ),
        ],
      );
      await aliceBridge1.flushPendingBridgeTasks();

      expect(
        detectedUnboundedRetryLoop,
        isFalse,
        reason:
            'Cloud 缩略图/原图上传失败期间不应陷入无退避的无限重试死循环（实测 presign 调用 $presignAttemptCount 次）',
      );
      final recStage1 = pair.alice.mergeEngine.photos[photoId];
      expect(recStage1, isNotNull);
      expect(recStage1!.thumbBlobHash, isEmpty);
      expect(recStage1.originalBlobHash, isEmpty);
      expect(
        aliceBridge1.isPhotoMediaTierUploaded(
          photoId: photoId,
          tier: SyncBlobTier.thumbnail,
        ),
        isFalse,
      );
      expect(
        aliceBridge1.hasPendingPhotoMediaUpload(
          photoId: photoId,
          tier: SyncBlobTier.thumbnail,
        ),
        isTrue,
      );

      // 阶段 2：缩略图成功、原图继续超时失败 -> 仅发布 thumbBlobHash，original 维持空且 pending
      failThumbUpload = false;
      failOriginalUpload = true;
      await aliceBridge1.retryPendingPhotoMediaUploads(scanMissingShared: false);

      expect(
        detectedUnboundedRetryLoop,
        isFalse,
        reason:
            'Cloud 原图上传超时失败时不应陷入无退避的无限重试死循环（实测 presign 调用 $presignAttemptCount 次）',
      );
      final recStage2 = pair.alice.mergeEngine.photos[photoId]!;
      expect(recStage2.thumbBlobHash, isNotEmpty);
      expect(recStage2.originalBlobHash, isEmpty);
      expect(
        aliceBridge1.isPhotoMediaTierUploaded(
          photoId: photoId,
          tier: SyncBlobTier.thumbnail,
        ),
        isTrue,
      );
      expect(
        aliceBridge1.isPhotoMediaTierUploaded(
          photoId: photoId,
          tier: SyncBlobTier.original,
        ),
        isFalse,
      );
      expect(
        aliceBridge1.hasPendingPhotoMediaUpload(
          photoId: photoId,
          tier: SyncBlobTier.original,
        ),
        isTrue,
      );

      // 阶段 3：导出快照（exportPersistenceSnapshot）+ 落盘，模拟进程重启后恢复网络重试 -> 无需重新导入即可补齐 original
      final snapshot = pair.alice.exportPersistenceSnapshot();
      await aliceLib1.flushChanges();
      aliceBridge1.dispose();
      await cloudTransport1.dispose();
      pair.alice.dispose();
      aliceLib1.dispose();

      // 先校验直接 importPersistenceSnapshot 完整保留 photoMediaUploads 持久化状态
      final snapshotProbe = CoupleSpaceStore(
        syncChannel: aliceHost.channel,
        cloudCredentialStore: credStore,
        nowMsProvider: clock.call,
      );
      addTearDown(snapshotProbe.dispose);
      snapshotProbe.importPersistenceSnapshot(snapshot);
      expect(
        (snapshotProbe.exportPersistenceSnapshot()['bridgeState'] as Map?)
            ?.containsKey('photoMediaUploads'),
        isTrue,
      );

      final aliceLib2 = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      addTearDown(aliceLib2.dispose);
      await aliceLib2.load();

      // 经原生 Keystore + 快照冷启动恢复主密钥并拉起新 Bridge
      aliceHost.savedSnapshotJson = jsonEncode(snapshot);
      final aliceSpaceCold = CoupleSpaceStore(
        syncChannel: aliceHost.channel,
        cloudCredentialStore: credStore,
        nowMsProvider: clock.call,
      );
      addTearDown(aliceSpaceCold.dispose);
      expect(await aliceSpaceCold.load(), isTrue);

      final aliceBridge2 = CoupleLibraryBridge(
        libraryStore: aliceLib2,
        coupleSpaceStore: aliceSpaceCold,
      );
      addTearDown(aliceBridge2.dispose);

      expect(
        aliceBridge2.isPhotoMediaTierUploaded(
          photoId: photoId,
          tier: SyncBlobTier.thumbnail,
          transportKind: SyncTransportKind.cloud,
        ),
        isTrue,
      );
      expect(
        aliceBridge2.hasPendingPhotoMediaUpload(
          photoId: photoId,
          tier: SyncBlobTier.original,
        ),
        isTrue,
      );

      failOriginalUpload = false;
      final cloudTransport2 = CloudSyncTransport(
        httpClient: buildCloudClient(),
        webSocketConnector: _ControllableCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: clock.call,
        enableRealtimeWebSocket: false,
      );
      addTearDown(cloudTransport2.dispose);
      expect(
        await aliceSpaceCold.connectTransport(
          cloudTransport2,
          configOverride: cloudCfg,
        ),
        isTrue,
      );

      await aliceBridge2.retryPendingPhotoMediaUploads(scanMissingShared: false);
      final recStage3 = aliceSpaceCold.mergeEngine.photos[photoId]!;
      expect(recStage3.thumbBlobHash, isNotEmpty);
      expect(recStage3.originalBlobHash, isNotEmpty);
      expect(
        aliceBridge2.isPhotoMediaTierUploaded(
          photoId: photoId,
          tier: SyncBlobTier.original,
        ),
        isTrue,
      );
      expect(
        aliceBridge2.hasPendingPhotoMediaUpload(
          photoId: photoId,
          tier: SyncBlobTier.original,
        ),
        isFalse,
      );
      expect(uploadedByTier['original'], 1);
    });

    test('R3-B：WebDAV 全量模式原图失败独立追踪，恢复后非强制补传仅重传 original', () async {
      final storage = _MemoryLibraryStorageHarness()..install();
      addTearDown(storage.uninstall);

      final clock = _ManualClock(1773010000000);
      final aliceHost = _MemoryNativeCoupleSyncHost(
        'test/v118_r3b_alice_sync',
        mediaBytesProvider: (path, tier) => Uint8List.fromList(
          utf8.encode('r3b_dav_${tier}_$path'),
        ),
      )..install();
      addTearDown(aliceHost.uninstall);

      const davChannel = MethodChannel('test/v118_r3b_webdav');
      var failOriginalPut = true;
      var thumbPutCount = 0;
      var originalPutCount = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(davChannel, (call) async {
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'saveWebDavConfig':
              case 'testWebDavConnection':
              case 'clearWebDavConfig':
                return <String, Object?>{'ok': true};
              case 'webDavListOps':
                return <String, Object?>{
                  'ok': true,
                  'entries': const <Object?>[],
                };
              case 'webDavPutEncrypted':
                final kind = args['kind']?.toString() ?? '';
                if (kind == 'blob') {
                  final tier = args['tier']?.toString() ?? '';
                  final relPath = args['relativePath']?.toString() ?? '';
                  final isOrig =
                      tier == 'original' || relPath.contains('/original/');
                  if (isOrig) {
                    originalPutCount += 1;
                    if (failOriginalPut) {
                      return <String, Object?>{
                        'ok': false,
                        'statusCode': 503,
                        'errorCode': 'http_503',
                        'errorMessage': 'Original tier timeout',
                      };
                    }
                  } else {
                    thumbPutCount += 1;
                  }
                }
                return <String, Object?>{'ok': true};
              default:
                return <String, Object?>{'ok': true};
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(davChannel, null);
      });

      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r3_b',
        aliceSyncChannel: aliceHost.channel,
      );
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      pair.alice.setBandwidthPolicy(SyncBandwidthPolicy.wifiFullMirror);
      final davTransport = WebDavSyncTransport(channel: davChannel);
      addTearDown(davTransport.dispose);

      final davCfg = SyncTransportConfig(
        spaceId: pair.spaceId,
        memberId: pair.alice.myMemberId,
        deviceId: pair.alice.myDeviceId,
        webdavBaseUrl: 'https://dav-r3b.example.com/dav',
        webdavRootPath: '/withyou_r3b',
        webdavUsername: 'alice',
        bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
        onWifi: true,
        extra: const <String, Object?>{'webdavPassword': 'app_password_r3b'},
      );
      expect(
        await pair.alice.connectTransport(davTransport, configOverride: davCfg),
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
        mediaBytesProvider: (path, tier) => Uint8List.fromList(
          utf8.encode('r3c_reupload_${tier}_$path'),
        ),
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

      // Part 2：端到端 CoupleLibraryBridge.markPublishedPhotoBlobHashFailed -> Cloud 重传自动附带 epoch>=1 & replaces
      final credStore = InMemoryCloudSessionCredentialStore();
      final httpClient = _FakeCloudHttpClient((call) async {
        if (call.method == 'GET' && call.uri.path == '/v1/health') {
          return _healthyCloudResponse(clock.nowMs);
        }
        if (call.uri.path == CloudApiRoutes.spaceQuotaPath(pair.spaceId)) {
          return _validQuotaResponse(pair.spaceId, clock.nowMs);
        }
        if (call.uri.path == CloudApiRoutes.spaceOpsPath(pair.spaceId)) {
          if (call.method == 'POST') {
            final body =
                jsonDecode(utf8.decode(call.bodyBytes!))
                    as Map<String, dynamic>;
            final envs = body['envelopes'] as List<dynamic>;
            return _jsonResp(200, <String, Object?>{
              'spaceId': pair.spaceId,
              'acceptedOpIds': envs
                  .map((e) => (e as Map)['opId'].toString())
                  .toList(),
              'duplicateOpIds': const <String>[],
              'latestCursor': 1,
              'serverTimeMs': clock.nowMs,
            });
          }
          return _jsonResp(200, <String, Object?>{
            'spaceId': pair.spaceId,
            'sinceCursor': 0,
            'nextCursor': 0,
            'latestCursor': 0,
            'hasMore': false,
            'items': const <Object?>[],
            'serverTimeMs': clock.nowMs,
          });
        }
        if (call.method == 'POST' &&
            call.uri.path ==
                CloudApiRoutes.spaceBlobsPresignPath(pair.spaceId)) {
          final body =
              jsonDecode(utf8.decode(call.bodyBytes!)) as Map<String, dynamic>;
          final sha = body['sha256'] as String;
          final key = 'spaces/${pair.spaceId}/blobs/$sha.enc';
          return _jsonResp(200, <String, Object?>{
            'spaceId': pair.spaceId,
            'sha256': sha,
            'objectKey': key,
            'operation': 'put',
            'alreadyExists': false,
            'url':
                'https://acct.r2.cloudflarestorage.com/withyou-blobs/$key?X-Amz-Algorithm=AWS4-HMAC-SHA256',
            'method': 'PUT',
            'requiredHeaders': <String, String>{
              'Content-Type': 'application/octet-stream',
              'Content-Length': '${body['contentLength']}',
            },
            'expiresAtMs': clock.nowMs + 300000,
          });
        }
        if (call.uri.host == 'acct.r2.cloudflarestorage.com' &&
            call.method == 'PUT') {
          return CloudHttpResponse(statusCode: 200, bodyBytes: Uint8List(0));
        }
        return _jsonResp(404, const <String, Object?>{'error': 'NOT_FOUND'});
      });

      final cloudTransport = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: _ControllableCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: clock.call,
        enableRealtimeWebSocket: false,
      );
      addTearDown(cloudTransport.dispose);

      expect(
        await pair.alice.connectTransport(
          cloudTransport,
          configOverride: SyncTransportConfig(
            spaceId: pair.spaceId,
            memberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            cloudBaseUrl: 'https://relay-r3c.example.com',
            sessionToken: 'tok_r3c_ok',
            extra: const <String, Object?>{'refreshToken': 'ref_r3c_ok'},
          ),
        ),
        isTrue,
      );

      final aliceLib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      addTearDown(aliceLib.dispose);

      const bridgePhotoId = 'photo_r3c_bridge';
      final createdAlb = aliceLib.createAlbum(
        title: '坏哈希自愈册',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            bridgePhotoId,
            assetPath: 'local_mock/r3c_heal.jpg',
            sha256: 'c' * 64,
          ),
        ],
      );
      // 先在引擎写入遗留 epoch=0 坏哈希
      await pair.alice.addPhoto(
        photoId: bridgePhotoId,
        albumId: createdAlb.albumId,
        sha256: 'c' * 64,
        thumbBlobHash: legacyBadThumb,
        thumbBlobEpoch: 0,
      );

      final aliceBridge = CoupleLibraryBridge(
        libraryStore: aliceLib,
        coupleSpaceStore: pair.alice,
      );
      addTearDown(aliceBridge.dispose);

      final marked = aliceBridge.markPublishedPhotoBlobHashFailed(
        photoId: bridgePhotoId,
        tier: SyncBlobTier.thumbnail,
        failedHash: legacyBadThumb,
        albumId: createdAlb.albumId,
      );
      expect(marked, isTrue);

      await aliceBridge.retryPendingPhotoMediaUploads(scanMissingShared: false);
      final healedRec = pair.alice.mergeEngine.photos[bridgePhotoId]!;
      expect(healedRec.thumbBlobHash, isNotEmpty);
      expect(healedRec.thumbBlobHash, isNot(legacyBadThumb));
      expect(healedRec.thumbBlobHash.compareTo(legacyBadThumb), greaterThan(0));
      expect(
        pair.alice.mergeEngine.thumbBlobEpochFor(bridgePhotoId),
        greaterThanOrEqualTo(1),
      );
      expect(
        pair.alice.mergeEngine.invalidatedThumbBlobHashesFor(bridgePhotoId),
        contains(legacyBadThumb),
      );
    });

    test('R3-D：等待重试期间撤销共享（改为 personal 或 surpriseDraft）立即清空 pending 且 0 次上传外发', () async {
      final storage = _MemoryLibraryStorageHarness()..install();
      addTearDown(storage.uninstall);

      final clock = _ManualClock(1773030000000);
      final aliceHost = _MemoryNativeCoupleSyncHost(
        'test/v118_r3d_alice_sync',
        mediaBytesProvider: (path, tier) => Uint8List.fromList(
          utf8.encode('r3d_secret_${tier}_$path'),
        ),
      )..install();
      addTearDown(aliceHost.uninstall);

      final credStore = InMemoryCloudSessionCredentialStore();
      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r3_d',
        aliceSyncChannel: aliceHost.channel,
        aliceCredStore: credStore,
      );
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      var failAllBlobUploads = true;
      var blobUploadAttemptCount = 0;

      final httpClient = _FakeCloudHttpClient((call) async {
        if (call.method == 'GET' && call.uri.path == '/v1/health') {
          return _healthyCloudResponse(clock.nowMs);
        }
        if (call.uri.path == CloudApiRoutes.spaceQuotaPath(pair.spaceId)) {
          return _validQuotaResponse(pair.spaceId, clock.nowMs);
        }
        if (call.uri.path == CloudApiRoutes.spaceOpsPath(pair.spaceId)) {
          if (call.method == 'POST') {
            final body =
                jsonDecode(utf8.decode(call.bodyBytes!))
                    as Map<String, dynamic>;
            final envs = body['envelopes'] as List<dynamic>;
            return _jsonResp(200, <String, Object?>{
              'spaceId': pair.spaceId,
              'acceptedOpIds': envs
                  .map((e) => (e as Map)['opId'].toString())
                  .toList(),
              'duplicateOpIds': const <String>[],
              'latestCursor': 1,
              'serverTimeMs': clock.nowMs,
            });
          }
          return _jsonResp(200, <String, Object?>{
            'spaceId': pair.spaceId,
            'sinceCursor': 0,
            'nextCursor': 0,
            'latestCursor': 0,
            'hasMore': false,
            'items': const <Object?>[],
            'serverTimeMs': clock.nowMs,
          });
        }
        if (call.method == 'POST' &&
            call.uri.path ==
                CloudApiRoutes.spaceBlobsPresignPath(pair.spaceId)) {
          blobUploadAttemptCount += 1;
          if (failAllBlobUploads) {
            throw TimeoutException('Simulated offline during initial send');
          }
          final body =
              jsonDecode(utf8.decode(call.bodyBytes!)) as Map<String, dynamic>;
          final sha = body['sha256'] as String;
          final key = 'spaces/${pair.spaceId}/blobs/$sha.enc';
          return _jsonResp(200, <String, Object?>{
            'spaceId': pair.spaceId,
            'sha256': sha,
            'objectKey': key,
            'operation': 'put',
            'alreadyExists': false,
            'url':
                'https://acct.r2.cloudflarestorage.com/withyou-blobs/$key?X-Amz-Algorithm=AWS4-HMAC-SHA256',
            'method': 'PUT',
            'requiredHeaders': <String, String>{
              'Content-Type': 'application/octet-stream',
              'Content-Length': '${body['contentLength']}',
            },
            'expiresAtMs': clock.nowMs + 300000,
          });
        }
        if (call.uri.host == 'acct.r2.cloudflarestorage.com') {
          blobUploadAttemptCount += 1;
          return CloudHttpResponse(statusCode: 200, bodyBytes: Uint8List(0));
        }
        return _jsonResp(404, const <String, Object?>{'error': 'NOT_FOUND'});
      });

      pair.alice.setBandwidthPolicy(SyncBandwidthPolicy.wifiFullMirror);
      final cloudTransport = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: _ControllableCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: clock.call,
        enableRealtimeWebSocket: false,
      );
      addTearDown(cloudTransport.dispose);

      expect(
        await pair.alice.connectTransport(
          cloudTransport,
          configOverride: SyncTransportConfig(
            spaceId: pair.spaceId,
            memberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            cloudBaseUrl: 'https://relay-r3d.example.com',
            sessionToken: 'tok_r3d_valid',
            bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
            onWifi: true,
            extra: const <String, Object?>{'refreshToken': 'ref_r3d_valid'},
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

      await aliceBridge.retryPendingPhotoMediaUploads(scanMissingShared: true);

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
    });
  });

  // ==========================================================================
  // Group R4 · WebDAV 503 失败诚实上报、恢复仅应用一次与混合批次不越界
  // ==========================================================================
  group('Group R4 · WebDAV 503 失败诚实上报、恢复仅应用一次与混合批次不越界', () {
    test('R4-A：单条远端操作首次 GET 返回 503 -> 诚实上报待办不推进游标 -> 恢复后恰好应用 1 次且再次拉取幂等 0 重复', () async {
      final clock = _ManualClock(1774000000000);
      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r4_a',
      );
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      const davChannel = MethodChannel('test/v118_r4a_webdav');
      const cursor100 = '001774000000100_000001_dev_alice_phone';
      final relPath100 = WebDavPathSpec.buildOpLogRelativePath(
        pair.alice.myMemberId,
        cursor100,
      );

      final env100 = SyncCryptoHelper.sealOps(
        envelopeId: 'env_r4a_100',
        spaceId: pair.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: pair.alice.myDeviceId,
        keyVersion: 1,
        spaceKeyMaterial: pair.spaceKey,
        sentAtMs: clock.nowMs + 100,
        ops: <SyncOp>[
          _buildPhotoUpsertOp(
            opId: 'op_r4a_100',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: clock.nowMs + 100,
            photoId: 'photo_r4a_only',
            albumId: 'alb_r4a',
            caption: '503 后补拉的照片',
          ),
        ],
      );
      final payload100 = _encodeWebDavEnvelopePayload(<SyncEnvelopeV1>[env100]);

      var return503 = true;
      var getCallCount = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(davChannel, (call) async {
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'saveWebDavConfig':
              case 'testWebDavConnection':
              case 'clearWebDavConfig':
                return <String, Object?>{'ok': true};
              case 'webDavListOps':
                return <String, Object?>{
                  'ok': true,
                  'entries': <Map<String, Object?>>[
                    <String, Object?>{
                      'memberId': pair.alice.myMemberId,
                      'cursor': cursor100,
                      'name': '$cursor100.enc',
                    },
                  ],
                };
              case 'webDavGetEncrypted':
                getCallCount += 1;
                final path = args['relativePath']?.toString() ?? '';
                if (path == relPath100 && return503) {
                  return <String, Object?>{
                    'ok': false,
                    'statusCode': 503,
                    'errorCode': 'http_503',
                    'errorMessage': 'HTTP 503 Service Unavailable',
                  };
                }
                if (path == relPath100) {
                  return <String, Object?>{
                    'ok': true,
                    'encryptedBytes': payload100,
                    'bytesSent': 64,
                    'bytesReceived': payload100.length,
                  };
                }
                return <String, Object?>{
                  'ok': false,
                  'errorCode': 'not_found',
                };
              default:
                return <String, Object?>{'ok': true};
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(davChannel, null);
      });

      final davTransport = WebDavSyncTransport(channel: davChannel);
      addTearDown(davTransport.dispose);

      // 建连时会触发一次 syncNow（首次 503）
      expect(
        await pair.bob.connectTransport(
          davTransport,
          configOverride: SyncTransportConfig(
            spaceId: pair.spaceId,
            memberId: pair.bob.myMemberId,
            deviceId: pair.bob.myDeviceId,
            webdavBaseUrl: 'https://dav-r4a.example.com/dav',
            webdavRootPath: '/withyou_r4a',
            webdavUsername: 'bob',
            extra: const <String, Object?>{'webdavPassword': 'pw_r4a'},
          ),
        ),
        isTrue,
      );

      // 显式在 503 故障期调用 syncNow -> 绝不伪装成功空批，且游标未推进
      final failRun = await pair.bob.syncNow();
      expect(failRun.executed, isTrue);
      expect(failRun.completedWithoutErrors, isFalse);
      expect(failRun.hasPendingRemoteWork, isTrue);
      expect(failRun.appliedRemoteOpCount, 0);
      expect(pair.bob.mergeEngine.photos.containsKey('photo_r4a_only'), isFalse);
      expect(
        (pair.bob.exportPersistenceSnapshot()['lastPullCursorsByTransport']
                as Map)
            .isEmpty,
        isTrue,
      );

      // 恢复 200 -> 恰好应用 1 次且游标推进
      return503 = false;
      final recoverRun = await pair.bob.syncNow();
      expect(recoverRun.completedWithoutErrors, isTrue);
      expect(recoverRun.hasPendingRemoteWork, isFalse);
      expect(recoverRun.appliedRemoteOpCount, 1);
      expect(pair.bob.mergeEngine.photos.containsKey('photo_r4a_only'), isTrue);
      expect(
        (pair.bob.exportPersistenceSnapshot()['lastPullCursorsByTransport']
                as Map)
            .values
            .any((v) => v.toString().contains(cursor100)),
        isTrue,
      );

      // 再次 syncNow -> 幂等 0 重复，且不再重复 GET 已确认文件
      final getsAfterRecover = getCallCount;
      final idempotentRun = await pair.bob.syncNow();
      expect(idempotentRun.completedWithoutErrors, isTrue);
      expect(idempotentRun.hasPendingRemoteWork, isFalse);
      expect(idempotentRun.pulledEnvelopeCount, 0);
      expect(idempotentRun.appliedRemoteOpCount, 0);
      expect(getCallCount, getsAfterRecover);
    });

    test('R4-B：混合批次（同发送方组 cursor=100 首次 503、cursor=200 首次 200）-> 游标冻结不越过 100 -> 恢复后 100 补拉收敛且 200 幂等不重复', () async {
      final clock = _ManualClock(1774010000000);
      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r4_b',
      );
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      const davChannel = MethodChannel('test/v118_r4b_webdav');
      const cursor100 = '001774010000100_000001_dev_alice_phone';
      const cursor200 = '001774010000200_000002_dev_alice_phone';
      final relPath100 = WebDavPathSpec.buildOpLogRelativePath(
        pair.alice.myMemberId,
        cursor100,
      );
      final relPath200 = WebDavPathSpec.buildOpLogRelativePath(
        pair.alice.myMemberId,
        cursor200,
      );

      final env100 = SyncCryptoHelper.sealOps(
        envelopeId: 'env_r4b_100',
        spaceId: pair.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: pair.alice.myDeviceId,
        keyVersion: 1,
        spaceKeyMaterial: pair.spaceKey,
        sentAtMs: clock.nowMs + 100,
        ops: <SyncOp>[
          _buildPhotoUpsertOp(
            opId: 'op_r4b_100',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: clock.nowMs + 100,
            photoId: 'photo_r4b_100',
            albumId: 'alb_r4b',
            caption: '早期 100 号操作',
          ),
        ],
      );
      final env200 = SyncCryptoHelper.sealOps(
        envelopeId: 'env_r4b_200',
        spaceId: pair.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: pair.alice.myDeviceId,
        keyVersion: 1,
        spaceKeyMaterial: pair.spaceKey,
        sentAtMs: clock.nowMs + 200,
        ops: <SyncOp>[
          _buildPhotoUpsertOp(
            opId: 'op_r4b_200',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: clock.nowMs + 200,
            photoId: 'photo_r4b_200',
            albumId: 'alb_r4b',
            caption: '后续 200 号操作',
          ),
        ],
      );
      final payload100 = _encodeWebDavEnvelopePayload(<SyncEnvelopeV1>[env100]);
      final payload200 = _encodeWebDavEnvelopePayload(<SyncEnvelopeV1>[env200]);

      var failCursor100With503 = true;
      var entriesVisible = false;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(davChannel, (call) async {
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'saveWebDavConfig':
              case 'testWebDavConnection':
              case 'clearWebDavConfig':
                return <String, Object?>{'ok': true};
              case 'webDavListOps':
                if (!entriesVisible) {
                  return <String, Object?>{
                    'ok': true,
                    'entries': const <Object?>[],
                  };
                }
                return <String, Object?>{
                  'ok': true,
                  'entries': <Map<String, Object?>>[
                    <String, Object?>{
                      'memberId': pair.alice.myMemberId,
                      'cursor': cursor100,
                      'name': '$cursor100.enc',
                    },
                    <String, Object?>{
                      'memberId': pair.alice.myMemberId,
                      'cursor': cursor200,
                      'name': '$cursor200.enc',
                    },
                  ],
                };
              case 'webDavGetEncrypted':
                final path = args['relativePath']?.toString() ?? '';
                if (path == relPath100) {
                  if (failCursor100With503) {
                    return <String, Object?>{
                      'ok': false,
                      'statusCode': 503,
                      'errorCode': 'http_503',
                      'errorMessage': 'HTTP 503 on cursor 100',
                    };
                  }
                  return <String, Object?>{
                    'ok': true,
                    'encryptedBytes': payload100,
                    'bytesSent': 64,
                    'bytesReceived': payload100.length,
                  };
                }
                if (path == relPath200) {
                  return <String, Object?>{
                    'ok': true,
                    'encryptedBytes': payload200,
                    'bytesSent': 64,
                    'bytesReceived': payload200.length,
                  };
                }
                return <String, Object?>{
                  'ok': false,
                  'errorCode': 'not_found',
                };
              default:
                return <String, Object?>{'ok': true};
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(davChannel, null);
      });

      final davTransport = WebDavSyncTransport(channel: davChannel);
      addTearDown(davTransport.dispose);
      expect(
        await pair.bob.connectTransport(
          davTransport,
          configOverride: SyncTransportConfig(
            spaceId: pair.spaceId,
            memberId: pair.bob.myMemberId,
            deviceId: pair.bob.myDeviceId,
            webdavBaseUrl: 'https://dav-r4b.example.com/dav',
            webdavRootPath: '/withyou_r4b',
            webdavUsername: 'bob',
            extra: const <String, Object?>{'webdavPassword': 'pw_r4b'},
          ),
        ),
        isTrue,
      );

      // 第 1 轮：同时放行 cursor100（503）与 cursor200（200）
      entriesVisible = true;
      final round1 = await pair.bob.syncNow();
      expect(round1.completedWithoutErrors, isFalse);
      expect(round1.hasPendingRemoteWork, isTrue);
      expect(round1.appliedRemoteOpCount, 1);
      expect(pair.bob.mergeEngine.photos.containsKey('photo_r4b_200'), isTrue);
      expect(pair.bob.mergeEngine.photos.containsKey('photo_r4b_100'), isFalse);

      // 关键不变量：同组游标必须冻结，绝不能越过 100 推进到 200！
      final cursorsAfterRound1 =
          pair.bob.exportPersistenceSnapshot()['lastPullCursorsByTransport']
              as Map;
      expect(
        cursorsAfterRound1.values.any((v) => v.toString().contains(cursor200)),
        isFalse,
      );

      // 第 2 轮：cursor100 恢复 200 -> 100 成功补拉合入，200 幂等不重复应用
      failCursor100With503 = false;
      final round2 = await pair.bob.syncNow();
      expect(round2.completedWithoutErrors, isTrue);
      expect(round2.hasPendingRemoteWork, isFalse);
      expect(round2.appliedRemoteOpCount, 1);
      expect(pair.bob.mergeEngine.photos.containsKey('photo_r4b_100'), isTrue);
      expect(pair.bob.mergeEngine.photos.containsKey('photo_r4b_200'), isTrue);

      // 第 3 轮：完全收敛，0 重复拉取与应用
      final round3 = await pair.bob.syncNow();
      expect(round3.completedWithoutErrors, isTrue);
      expect(round3.pulledEnvelopeCount, 0);
      expect(round3.appliedRemoteOpCount, 0);
    });
  });

  // ==========================================================================
  // Group R5 · 更换仓库游标隔离与冷启持久独立
  // ==========================================================================
  group('Group R5 · 更换仓库游标隔离与冷启持久独立', () {
    test('R5-A：Cloud 仓库 A（cursor 3200）切换至同类型仓库 B（初始 cursor 1）绝不复用 3200，切回与冷启均各自独立持久化', () async {
      final clock = _ManualClock(1775000000000);
      final bobHost = _MemoryNativeCoupleSyncHost('test/v118_r5a_bob_sync')
        ..install();
      addTearDown(bobHost.uninstall);

      final credStore = InMemoryCloudSessionCredentialStore();
      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r5_a',
        bobSyncChannel: bobHost.channel,
        bobCredStore: credStore,
        bobDiskPersist: true,
      );
      addTearDown(pair.alice.dispose);

      const urlA = 'https://relay-a.example.com';
      const urlB = 'https://relay-b.example.com';

      final observedSinceA = <String?>[];
      final observedSinceB = <String?>[];

      final envA3200 = _sealOpToCloudWireEnvelope(
        envelopeId: 'env_r5_a_3200',
        spaceId: pair.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: pair.alice.myDeviceId,
        spaceKeyMaterial: pair.spaceKey,
        sentAtMs: clock.nowMs + 100,
        ops: <SyncOp>[
          _buildPhotoUpsertOp(
            opId: 'op_r5_a_3200',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: clock.nowMs + 100,
            photoId: 'photo_from_repo_a',
            albumId: 'alb_r5',
            caption: '仓库 A 照片',
          ),
        ],
      );
      final envB1 = _sealOpToCloudWireEnvelope(
        envelopeId: 'env_r5_b_1',
        spaceId: pair.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: pair.alice.myDeviceId,
        spaceKeyMaterial: pair.spaceKey,
        sentAtMs: clock.nowMs + 200,
        ops: <SyncOp>[
          _buildPhotoUpsertOp(
            opId: 'op_r5_b_1',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: clock.nowMs + 200,
            photoId: 'photo_from_repo_b',
            albumId: 'alb_r5',
            caption: '仓库 B 初始变更',
          ),
        ],
      );

      CloudHttpClient makeRepoClient({
        required String repoLabel,
        required List<String?> observedSince,
        required int itemCursor,
        required Map<String, Object?> itemEnvelope,
      }) {
        return _FakeCloudHttpClient((call) async {
          if (call.method == 'GET' && call.uri.path == '/v1/health') {
            return _healthyCloudResponse(clock.nowMs);
          }
          if (call.uri.path == CloudApiRoutes.spaceQuotaPath(pair.spaceId)) {
            return _validQuotaResponse(pair.spaceId, clock.nowMs);
          }
          if (call.method == 'GET' &&
              call.uri.path == CloudApiRoutes.spaceOpsPath(pair.spaceId)) {
            final rawSince = call.uri.queryParameters['sinceCursor'];
            observedSince.add(rawSince);
            final sinceNum = int.tryParse(rawSince ?? '0') ?? 0;
            final items = itemCursor > sinceNum
                ? <Map<String, Object?>>[
                    <String, Object?>{
                      'serverCursor': itemCursor,
                      'receivedAtMs': clock.nowMs,
                      'envelope': itemEnvelope,
                    },
                  ]
                : const <Map<String, Object?>>[];
            return _jsonResp(200, <String, Object?>{
              'spaceId': pair.spaceId,
              'sinceCursor': sinceNum,
              'nextCursor': items.isNotEmpty ? itemCursor : sinceNum,
              'latestCursor': itemCursor,
              'hasMore': false,
              'items': items,
              'serverTimeMs': clock.nowMs,
            });
          }
          return _jsonResp(200, <String, Object?>{
            'ok': true,
            'repo': repoLabel,
          });
        });
      }

      SyncTransportConfig cfgFor(String url) => SyncTransportConfig(
        spaceId: pair.spaceId,
        memberId: pair.bob.myMemberId,
        deviceId: pair.bob.myDeviceId,
        cloudBaseUrl: url,
        sessionToken: 'tok_r5_valid',
        extra: const <String, Object?>{'refreshToken': 'ref_r5_valid'},
      );

      // 1) 同步仓库 A 推进至 cursor 3200
      final transportA1 = _ObservingCloudSyncTransport(
        httpClient: makeRepoClient(
          repoLabel: 'A',
          observedSince: observedSinceA,
          itemCursor: 3200,
          itemEnvelope: envA3200,
        ),
        webSocketConnector: _ControllableCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: clock.call,
        enableRealtimeWebSocket: false,
      );
      addTearDown(transportA1.dispose);
      expect(
        await pair.bob.connectTransport(
          transportA1,
          configOverride: cfgFor(urlA),
        ),
        isTrue,
      );
      expect(transportA1.receivedSinceCursors.first, isNull);
      expect(observedSinceA.first, '0');
      expect(pair.bob.mergeEngine.photos.containsKey('photo_from_repo_a'), isTrue);

      // 2) 切换至同类型仓库 B（初始 cursor=1）-> 发给 B 的首次拉取 sinceCursor 必为 null（绝不是 3200）
      final transportB1 = _ObservingCloudSyncTransport(
        httpClient: makeRepoClient(
          repoLabel: 'B',
          observedSince: observedSinceB,
          itemCursor: 1,
          itemEnvelope: envB1,
        ),
        webSocketConnector: _ControllableCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: clock.call,
        enableRealtimeWebSocket: false,
      );
      addTearDown(transportB1.dispose);
      expect(
        await pair.bob.connectTransport(
          transportB1,
          configOverride: cfgFor(urlB),
        ),
        isTrue,
      );
      expect(transportB1.receivedSinceCursors.first, isNull);
      expect(observedSinceB.first, '0');
      expect(pair.bob.mergeEngine.photos.containsKey('photo_from_repo_b'), isTrue);

      // 3) 切回仓库 A -> 必须继续携带 3200
      final transportA2 = _ObservingCloudSyncTransport(
        httpClient: makeRepoClient(
          repoLabel: 'A',
          observedSince: observedSinceA,
          itemCursor: 3200,
          itemEnvelope: envA3200,
        ),
        webSocketConnector: _ControllableCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: clock.call,
        enableRealtimeWebSocket: false,
      );
      addTearDown(transportA2.dispose);
      expect(
        await pair.bob.connectTransport(
          transportA2,
          configOverride: cfgFor(urlA),
        ),
        isTrue,
      );
      expect(transportA2.receivedSinceCursors.first, '3200');
      expect(observedSinceA.last, '3200');

      // 4) 模拟冷启（exportPersistenceSnapshot -> importPersistenceSnapshot）分别重连 A 与 B
      await pair.bob.flushChanges();
      final exportedSnap = pair.bob.exportPersistenceSnapshot();
      bobHost.savedSnapshotJson = jsonEncode(exportedSnap);
      await pair.bob.disconnectTransport(disposeTransport: false);
      pair.bob.dispose();

      final coldBob = CoupleSpaceStore(
        syncChannel: bobHost.channel,
        cloudCredentialStore: credStore,
        nowMsProvider: clock.call,
      );
      addTearDown(coldBob.dispose);
      expect(await coldBob.load(), isTrue);

      final coldObservedA = <String?>[];
      final coldObservedB = <String?>[];

      final transportACold = _ObservingCloudSyncTransport(
        httpClient: makeRepoClient(
          repoLabel: 'A',
          observedSince: coldObservedA,
          itemCursor: 3200,
          itemEnvelope: envA3200,
        ),
        webSocketConnector: _ControllableCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: clock.call,
        enableRealtimeWebSocket: false,
      );
      addTearDown(transportACold.dispose);
      expect(
        await coldBob.connectTransport(
          transportACold,
          configOverride: cfgFor(urlA),
        ),
        isTrue,
      );
      expect(transportACold.receivedSinceCursors.first, '3200');
      expect(coldObservedA.first, '3200');

      final transportBCold = _ObservingCloudSyncTransport(
        httpClient: makeRepoClient(
          repoLabel: 'B',
          observedSince: coldObservedB,
          itemCursor: 1,
          itemEnvelope: envB1,
        ),
        webSocketConnector: _ControllableCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: clock.call,
        enableRealtimeWebSocket: false,
      );
      addTearDown(transportBCold.dispose);
      expect(
        await coldBob.connectTransport(
          transportBCold,
          configOverride: cfgFor(urlB),
        ),
        isTrue,
      );
      expect(transportBCold.receivedSinceCursors.first, '1');
      expect(coldObservedB.first, '1');
    });

    test('R5-B：WebDAV 切换不同根目录（/root_a -> /root_b）游标独立隔离，B 的较早变更全部应用且切回 A 保持独立游标', () async {
      final clock = _ManualClock(1775010000000);
      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r5_b',
      );
      addTearDown(pair.alice.dispose);
      addTearDown(pair.bob.dispose);

      const davChannel = MethodChannel('test/v118_r5b_webdav');
      const highCursorA = '001775010003200_000001_dev_alice_phone';
      const lowCursorB = '001775010000001_000001_dev_alice_phone';
      final pathA = WebDavPathSpec.buildOpLogRelativePath(
        pair.alice.myMemberId,
        highCursorA,
      );
      final pathB = WebDavPathSpec.buildOpLogRelativePath(
        pair.alice.myMemberId,
        lowCursorB,
      );
      final payloadA = _encodeWebDavEnvelopePayload(<SyncEnvelopeV1>[
        SyncCryptoHelper.sealOps(
          envelopeId: 'env_r5b_a',
          spaceId: pair.spaceId,
          senderMemberId: pair.alice.myMemberId,
          senderDeviceId: pair.alice.myDeviceId,
          keyVersion: 1,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: clock.nowMs + 3200,
          ops: <SyncOp>[
            _buildPhotoUpsertOp(
              opId: 'op_r5b_a',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: clock.nowMs + 3200,
              photoId: 'photo_dav_root_a',
              albumId: 'alb_r5b',
              caption: 'WebDAV 根目录 A',
            ),
          ],
        ),
      ]);
      final payloadB = _encodeWebDavEnvelopePayload(<SyncEnvelopeV1>[
        SyncCryptoHelper.sealOps(
          envelopeId: 'env_r5b_b',
          spaceId: pair.spaceId,
          senderMemberId: pair.alice.myMemberId,
          senderDeviceId: pair.alice.myDeviceId,
          keyVersion: 1,
          spaceKeyMaterial: pair.spaceKey,
          sentAtMs: clock.nowMs + 1,
          ops: <SyncOp>[
            _buildPhotoUpsertOp(
              opId: 'op_r5b_b',
              spaceId: pair.spaceId,
              authorMemberId: pair.alice.myMemberId,
              deviceId: pair.alice.myDeviceId,
              physicalMs: clock.nowMs + 1,
              photoId: 'photo_dav_root_b',
              albumId: 'alb_r5b',
              caption: 'WebDAV 根目录 B',
            ),
          ],
        ),
      ]);

      var activeRoot = '/root_a';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(davChannel, (call) async {
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'saveWebDavConfig':
                activeRoot = args['rootFolder']?.toString() ??
                    args['rootPath']?.toString() ??
                    activeRoot;
                return <String, Object?>{'ok': true};
              case 'testWebDavConnection':
              case 'clearWebDavConfig':
                return <String, Object?>{'ok': true};
              case 'webDavListOps':
                if (activeRoot.contains('root_a')) {
                  return <String, Object?>{
                    'ok': true,
                    'entries': <Map<String, Object?>>[
                      <String, Object?>{
                        'memberId': pair.alice.myMemberId,
                        'cursor': highCursorA,
                        'name': '$highCursorA.enc',
                      },
                    ],
                  };
                }
                return <String, Object?>{
                  'ok': true,
                  'entries': <Map<String, Object?>>[
                    <String, Object?>{
                      'memberId': pair.alice.myMemberId,
                      'cursor': lowCursorB,
                      'name': '$lowCursorB.enc',
                    },
                  ],
                };
              case 'webDavGetEncrypted':
                final rel = args['relativePath']?.toString() ?? '';
                if (rel == pathA) {
                  return <String, Object?>{
                    'ok': true,
                    'encryptedBytes': payloadA,
                    'bytesReceived': payloadA.length,
                  };
                }
                if (rel == pathB) {
                  return <String, Object?>{
                    'ok': true,
                    'encryptedBytes': payloadB,
                    'bytesReceived': payloadB.length,
                  };
                }
                return <String, Object?>{
                  'ok': false,
                  'errorCode': 'not_found',
                };
              default:
                return <String, Object?>{'ok': true};
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(davChannel, null);
      });

      final davA = WebDavSyncTransport(channel: davChannel);
      addTearDown(davA.dispose);
      expect(
        await pair.bob.connectTransport(
          davA,
          configOverride: SyncTransportConfig(
            spaceId: pair.spaceId,
            memberId: pair.bob.myMemberId,
            deviceId: pair.bob.myDeviceId,
            webdavBaseUrl: 'https://dav-r5.example.com/dav',
            webdavRootPath: '/root_a',
            webdavUsername: 'bob',
            extra: const <String, Object?>{'webdavPassword': 'pw_a'},
          ),
        ),
        isTrue,
      );
      expect(pair.bob.mergeEngine.photos.containsKey('photo_dav_root_a'), isTrue);

      final davB = WebDavSyncTransport(channel: davChannel);
      addTearDown(davB.dispose);
      expect(
        await pair.bob.connectTransport(
          davB,
          configOverride: SyncTransportConfig(
            spaceId: pair.spaceId,
            memberId: pair.bob.myMemberId,
            deviceId: pair.bob.myDeviceId,
            webdavBaseUrl: 'https://dav-r5.example.com/dav',
            webdavRootPath: '/root_b',
            webdavUsername: 'bob',
            extra: const <String, Object?>{'webdavPassword': 'pw_b'},
          ),
        ),
        isTrue,
      );
      // 关键断言：即便 B 的游标（0000001）远小于 A（0003200），切换仓库后 B 的初始变更仍被完整拉取应用！
      expect(pair.bob.mergeEngine.photos.containsKey('photo_dav_root_b'), isTrue);

      final persistedCursors =
          pair.bob.exportPersistenceSnapshot()['lastPullCursorsByTransport']
              as Map;
      expect(persistedCursors.length, 2);
      expect(
        persistedCursors.values.any((v) => v.toString().contains(highCursorA)),
        isTrue,
      );
      expect(
        persistedCursors.values.any((v) => v.toString().contains(lowCursorB)),
        isTrue,
      );
    });

    test('R5-C：旧版无来源 transportMeta 的未知来源裸游标快照导入后，首次连新服务器安全从 null 起步不乱发旧游标', () async {
      final clock = _ManualClock(1775020000000);
      final bobHost = _MemoryNativeCoupleSyncHost('test/v118_r5c_bob_sync')
        ..install();
      addTearDown(bobHost.uninstall);

      final credStore = InMemoryCloudSessionCredentialStore();
      final pair = await _createPairedSpaceStores(
        clock: clock,
        customSpaceId: 'spc_r5_c',
        bobSyncChannel: bobHost.channel,
        bobCredStore: credStore,
        bobDiskPersist: true,
      );
      addTearDown(pair.alice.dispose);

      // 构造旧版裸游标快照：lastPullCursorsByTransport={'cloud':'3200'} 且 transportMeta={}（来源未知）
      final legacySnap = pair.bob.exportPersistenceSnapshot();
      legacySnap['lastPullCursor'] = '3200';
      legacySnap['lastPullCursorsByTransport'] = <String, String>{
        'cloud': '3200',
        'webdav': '001775020003200_000001_dev_alice_phone',
      };
      legacySnap['transportMeta'] = const <String, dynamic>{};

      bobHost.savedSnapshotJson = jsonEncode(legacySnap);
      pair.bob.dispose();

      final coldBob = CoupleSpaceStore(
        syncChannel: bobHost.channel,
        cloudCredentialStore: credStore,
        nowMsProvider: clock.call,
      );
      addTearDown(coldBob.dispose);
      expect(await coldBob.load(), isTrue);

      // 导入后未知来源的旧裸游标必须被安全丢弃归零
      final afterImportSnap = coldBob.exportPersistenceSnapshot();
      expect(
        (afterImportSnap['lastPullCursorsByTransport'] as Map).isEmpty,
        isTrue,
      );
      expect(afterImportSnap['lastPullCursor'], isNull);

      final observedSince = <String?>[];
      final envNew1 = _sealOpToCloudWireEnvelope(
        envelopeId: 'env_r5c_new_1',
        spaceId: pair.spaceId,
        senderMemberId: pair.alice.myMemberId,
        senderDeviceId: pair.alice.myDeviceId,
        spaceKeyMaterial: pair.spaceKey,
        sentAtMs: clock.nowMs + 100,
        ops: <SyncOp>[
          _buildPhotoUpsertOp(
            opId: 'op_r5c_new_1',
            spaceId: pair.spaceId,
            authorMemberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            physicalMs: clock.nowMs + 100,
            photoId: 'photo_r5c_fresh_server',
            albumId: 'alb_r5c',
            caption: '新服务器首条记录',
          ),
        ],
      );

      final httpClient = _FakeCloudHttpClient((call) async {
        if (call.method == 'GET' && call.uri.path == '/v1/health') {
          return _healthyCloudResponse(clock.nowMs);
        }
        if (call.uri.path == CloudApiRoutes.spaceQuotaPath(pair.spaceId)) {
          return _validQuotaResponse(pair.spaceId, clock.nowMs);
        }
        if (call.method == 'GET' &&
            call.uri.path == CloudApiRoutes.spaceOpsPath(pair.spaceId)) {
          final rawSince = call.uri.queryParameters['sinceCursor'];
          observedSince.add(rawSince);
          final sinceNum = int.tryParse(rawSince ?? '0') ?? 0;
          final items = sinceNum < 1
              ? <Map<String, Object?>>[
                  <String, Object?>{
                    'serverCursor': 1,
                    'receivedAtMs': clock.nowMs,
                    'envelope': envNew1,
                  },
                ]
              : const <Map<String, Object?>>[];
          return _jsonResp(200, <String, Object?>{
            'spaceId': pair.spaceId,
            'sinceCursor': sinceNum,
            'nextCursor': items.isNotEmpty ? 1 : sinceNum,
            'latestCursor': 1,
            'hasMore': false,
            'items': items,
            'serverTimeMs': clock.nowMs,
          });
        }
        return _jsonResp(200, const <String, Object?>{'ok': true});
      });

      final newTransport = _ObservingCloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: _ControllableCloudWebSocketConnector(),
        credentialStore: credStore,
        nowMsProvider: clock.call,
        enableRealtimeWebSocket: false,
      );
      addTearDown(newTransport.dispose);

      expect(
        await coldBob.connectTransport(
          newTransport,
          configOverride: SyncTransportConfig(
            spaceId: pair.spaceId,
            memberId: coldBob.myMemberId,
            deviceId: coldBob.myDeviceId,
            cloudBaseUrl: 'https://relay-fresh.example.com',
            sessionToken: 'tok_r5c_fresh',
            extra: const <String, Object?>{'refreshToken': 'ref_r5c_fresh'},
          ),
        ),
        isTrue,
      );
      expect(newTransport.receivedSinceCursors, isNotEmpty);
      expect(newTransport.receivedSinceCursors.first, isNull);
      expect(observedSince.first, '0');
      expect(
        coldBob.mergeEngine.photos.containsKey('photo_r5c_fresh_server'),
        isTrue,
      );
    });
  });
}
