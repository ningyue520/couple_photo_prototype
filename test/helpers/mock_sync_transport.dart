import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';

// ==================== 全内存双机/多机并发加密同步沙箱 ====================

/// 全内存双机/多机中继总线（模拟零知识中继节点、乱序投递、重复重投、断网与恢复）。
class MockSyncRelayHub {
  MockSyncRelayHub({int Function()? nowMsProvider})
    : _nowMsProvider = nowMsProvider ?? _defaultNowMs;

  final int Function() _nowMsProvider;
  final Map<String, MockDualDeviceTransport> _transports =
      <String, MockDualDeviceTransport>{};
  final Set<String> _offlineDeviceIds = <String>{};
  final List<_StoredEnvelope> _envelopeLog = <_StoredEnvelope>[];
  final Map<String, Uint8List> _blobPool = <String, Uint8List>{};
  final Map<String, RemoteUnbindSignal> _unboundSpaceTombstones =
      <String, RemoteUnbindSignal>{};

  int _cursorSeq = 0;

  /// 记录所有经过中继的加密信封（供安全红队测试断言零明文泄露）。
  List<SyncEnvelopeV1> get observedEnvelopes => List<SyncEnvelopeV1>.unmodifiable(
    _envelopeLog.map((e) => e.envelope),
  );

  /// 记录中继层看到的所有已上传密文块哈希。
  Set<String> get storedBlobKeys => Set<String>.unmodifiable(_blobPool.keys);

  bool isDeviceOffline(String deviceId) => _offlineDeviceIds.contains(deviceId);

  bool isSpaceUnbound(String spaceId) =>
      _unboundSpaceTombstones.containsKey(spaceId);

  RemoteUnbindSignal? tombstoneForSpace(String spaceId) =>
      _unboundSpaceTombstones[spaceId];

  /// 在沙箱中登记某空间的 `410 SPACE_UNBOUND` 墓碑（模拟服务端/LAN 墓碑落盘）；
  /// 当 [broadcastToOnlinePeers] 为 `true` 时，立即向同空间其他在线设备广播 [RemoteUnbindSignal]。
  void markSpaceUnbound({
    required String spaceId,
    String initiatorMemberId = '',
    String initiatorDisplayName = '',
    String? excludeDeviceId,
    int? unboundAtMs,
    bool broadcastToOnlinePeers = false,
    String reason = '',
    bool verifiedCryptographically = true,
  }) {
    final signal = RemoteUnbindSignal(
      spaceId: spaceId,
      initiatorMemberId: initiatorMemberId,
      initiatorDisplayName: initiatorDisplayName,
      unboundAtMs: unboundAtMs ?? _nowMsProvider(),
      viaOfflineTombstone: !broadcastToOnlinePeers,
      statusCode: RemoteUnbindSignal.httpStatusGone,
      sourceTransport: SyncTransportKind.mock,
      reason: reason,
      verifiedCryptographically: verifiedCryptographically,
    );
    _unboundSpaceTombstones[spaceId] = signal;
    if (broadcastToOnlinePeers) {
      for (final entry in _transports.entries) {
        if (entry.key == excludeDeviceId) continue;
        final peer = entry.value;
        if (!peer._connected || isDeviceOffline(entry.key)) continue;
        if (peer._config?.spaceId != spaceId) continue;
        peer._deliverRemoteUnbindSignal(
          signal.copyWith(viaOfflineTombstone: false),
        );
      }
    }
  }

  /// 向指定在线设备投递一条远端解绑信号（用于精确模拟 WS 广播或 LAN `410 SPACE_UNBOUND`）。
  void emitRemoteUnbindSignalTo(
    String targetDeviceId,
    RemoteUnbindSignal signal,
  ) {
    final target = _transports[targetDeviceId];
    if (target == null || !target._connected || isDeviceOffline(targetDeviceId)) {
      return;
    }
    target._deliverRemoteUnbindSignal(signal);
  }

  /// 设置某台设备进入或退出断网状态。
  void setDeviceOffline(String deviceId, bool offline) {
    if (offline) {
      _offlineDeviceIds.add(deviceId);
      _transports[deviceId]?._notifyHubOfflineChanged(true);
    } else {
      _offlineDeviceIds.remove(deviceId);
      _transports[deviceId]?._notifyHubOfflineChanged(false);
    }
  }

  /// 创建一台挂接到本中继沙箱的虚拟设备传输通道。
  MockDualDeviceTransport attachDevice({
    required String deviceId,
    bool autoBroadcastRealtime = true,
  }) {
    final transport = MockDualDeviceTransport(
      hub: this,
      deviceId: deviceId,
      autoBroadcastRealtime: autoBroadcastRealtime,
      nowMsProvider: _nowMsProvider,
    );
    _transports[deviceId] = transport;
    return transport;
  }

  /// 向目标设备以混沌模式投递中继历史信封（支持随机乱序与重复重投压测）。
  void deliverChaosBatchTo({
    required String targetDeviceId,
    bool shuffleOrder = true,
    bool duplicateDelivery = true,
    int seed = 42,
    String? spaceId,
  }) {
    final target = _transports[targetDeviceId];
    if (target == null ||
        !target._connected ||
        isDeviceOffline(targetDeviceId)) {
      return;
    }
    final batch = <SyncEnvelopeV1>[];
    for (final item in _envelopeLog) {
      if (item.envelope.senderDeviceId == targetDeviceId) continue;
      if (spaceId != null && item.envelope.spaceId != spaceId) continue;
      batch.add(item.envelope);
      if (duplicateDelivery) {
        batch.add(item.envelope);
      }
    }
    if (shuffleOrder && batch.length > 1) {
      batch.shuffle(Random(seed));
    }
    for (final env in batch) {
      target._deliverInboundEnvelope(env);
    }
  }

  String _appendEnvelope(SyncEnvelopeV1 envelope) {
    _cursorSeq += 1;
    final cursor = _cursorSeq.toString().padLeft(12, '0');
    final stamped = envelope.copyWith(cursor: cursor);
    _envelopeLog.add(_StoredEnvelope(seq: _cursorSeq, envelope: stamped));
    return cursor;
  }

  void _broadcastEnvelope(SyncEnvelopeV1 stamped) {
    for (final entry in _transports.entries) {
      final peerId = entry.key;
      final peer = entry.value;
      if (peerId == stamped.senderDeviceId) continue;
      if (!peer._connected || isDeviceOffline(peerId)) continue;
      if (peer._config?.spaceId != stamped.spaceId) continue;
      if (peer.autoBroadcastRealtime) {
        peer._deliverInboundEnvelope(stamped);
      }
    }
  }

  List<_StoredEnvelope> _queryAfter({
    required String spaceId,
    required String excludeDeviceId,
    String? sinceCursor,
    required int limit,
  }) {
    final afterSeq = int.tryParse(sinceCursor ?? '') ?? 0;
    final matched = <_StoredEnvelope>[];
    for (final item in _envelopeLog) {
      if (item.seq <= afterSeq) continue;
      if (item.envelope.spaceId != spaceId) continue;
      if (item.envelope.senderDeviceId == excludeDeviceId) continue;
      matched.add(item);
      if (matched.length >= limit) break;
    }
    return matched;
  }

  void _broadcastCoView(String senderDeviceId, String spaceId, CoViewState state) {
    for (final entry in _transports.entries) {
      final peerId = entry.key;
      final peer = entry.value;
      if (peerId == senderDeviceId) continue;
      if (!peer._connected || isDeviceOffline(peerId)) continue;
      if (peer._config?.spaceId != spaceId) continue;
      peer._deliverInboundCoView(state);
    }
  }

  void _notifyPresenceChanged(String spaceId) {
    final activePeers = <SyncPeerPresence>[];
    final now = _nowMsProvider();
    for (final entry in _transports.entries) {
      final cfg = entry.value._config;
      if (!entry.value._connected ||
          cfg == null ||
          cfg.spaceId != spaceId ||
          isDeviceOffline(entry.key)) {
        continue;
      }
      activePeers.add(
        SyncPeerPresence(
          deviceId: cfg.deviceId,
          memberId: cfg.memberId,
          deviceName: cfg.deviceName,
          discoveredAtMs: now,
          isOnline: true,
        ),
      );
    }
    for (final entry in _transports.entries) {
      final t = entry.value;
      if (t._config?.spaceId == spaceId && !t._disposed) {
        final others = activePeers
            .where((p) => p.deviceId != entry.key)
            .toList(growable: false);
        t._peersController.add(others);
      }
    }
  }

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;
}

class _StoredEnvelope {
  const _StoredEnvelope({required this.seq, required this.envelope});
  final int seq;
  final SyncEnvelopeV1 envelope;
}

/// 全内存双机并发加密同步传输适配器（实现 [CoupleSyncTransport]、[CoupleSyncUnbindSignaling]、[CoupleSyncUnbindPublisher] 与 [CoupleSyncRepositoryIdentityProvider]）。
class MockDualDeviceTransport
    implements
        CoupleSyncTransport,
        CoupleSyncUnbindSignaling,
        CoupleSyncUnbindPublisher,
        CoupleSyncRepositoryIdentityProvider {
  MockDualDeviceTransport({
    required this.hub,
    required this.deviceId,
    this.autoBroadcastRealtime = true,
    int Function()? nowMsProvider,
  }) : _nowMsProvider = nowMsProvider ?? _defaultNowMs;

  final MockSyncRelayHub hub;
  final String deviceId;
  bool autoBroadcastRealtime;
  final int Function() _nowMsProvider;

  final StreamController<SyncTransportConnectionState> _stateController =
      StreamController<SyncTransportConnectionState>.broadcast();
  final StreamController<SyncEnvelopeV1> _inboundEnvelopeController =
      StreamController<SyncEnvelopeV1>.broadcast();
  final StreamController<CoViewState> _inboundCoViewController =
      StreamController<CoViewState>.broadcast();
  final StreamController<SyncTransportTrafficEvent> _trafficController =
      StreamController<SyncTransportTrafficEvent>.broadcast();
  final StreamController<List<SyncPeerPresence>> _peersController =
      StreamController<List<SyncPeerPresence>>.broadcast();
  final StreamController<RemoteUnbindSignal> _remoteUnbindController =
      StreamController<RemoteUnbindSignal>.broadcast();

  SyncTransportConnectionState _connectionState =
      SyncTransportConnectionState.disconnected;
  SyncTransportConfig? _config;
  bool _connected = false;
  bool _disposed = false;

  /// 记录调用计数，方便单人 0 外联测试严格断言「0 次触网」。
  int connectCallCount = 0;
  int pushCallCount = 0;
  int pullCallCount = 0;
  int coViewCallCount = 0;
  int notifyUnbindCallCount = 0;

  @override
  SyncTransportKind get kind => SyncTransportKind.mock;

  @override
  String get transportId => 'mock:$deviceId';

  @override
  SyncTransportConnectionState get connectionState => _connectionState;

  @override
  bool get isConfigured => _config != null;

  @override
  String? get activeRepositoryIdentity {
    final cfg = _config;
    if (cfg != null) {
final rawUrl = cfg.endpointUrl;
      final normalized = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
        rawUrl,
      );
      if (normalized != null) {
        return 'mock|url=$normalized';
      }
    }
    return 'mock|hub=${identityHashCode(hub)}';
  }

  @override
  Stream<SyncTransportConnectionState> get connectionStateStream =>
      _stateController.stream;

  @override
  Stream<SyncEnvelopeV1> get inboundEnvelopes =>
      _inboundEnvelopeController.stream;

  @override
  Stream<CoViewState> get inboundCoViewSignals =>
      _inboundCoViewController.stream;

  @override
  Stream<SyncTransportTrafficEvent> get trafficEvents =>
      _trafficController.stream;

  @override
  Stream<List<SyncPeerPresence>> get discoveredPeers => _peersController.stream;

  @override
  Stream<RemoteUnbindSignal> get remoteUnbindSignals =>
      _remoteUnbindController.stream;

  void _deliverRemoteUnbindSignal(RemoteUnbindSignal signal) {
    if (_disposed) return;
    _remoteUnbindController.add(signal);
  }

  void _setState(SyncTransportConnectionState next) {
    if (_disposed || _connectionState == next) return;
    _connectionState = next;
    _stateController.add(next);
  }

  void _emitTraffic({
    required TrafficDirection direction,
    required TrafficCategory category,
    required int bytes,
  }) {
    if (_disposed || bytes <= 0) return;
    _trafficController.add(
      SyncTransportTrafficEvent(
        transportKind: kind,
        direction: direction,
        category: category,
        bytes: bytes,
        timestampMs: _nowMsProvider(),
        endpointSummary: 'mock://relay/${_config?.spaceId ?? "local"}',
      ),
    );
  }

  void _notifyHubOfflineChanged(bool offline) {
    if (!_connected || _disposed) return;
    _setState(
      offline
          ? SyncTransportConnectionState.disconnected
          : SyncTransportConnectionState.connected,
    );
    if (_config != null) {
      hub._notifyPresenceChanged(_config!.spaceId);
    }
  }

  void _deliverInboundEnvelope(SyncEnvelopeV1 envelope) {
    if (_disposed || !_connected || hub.isDeviceOffline(deviceId)) return;
    _emitTraffic(
      direction: TrafficDirection.download,
      category: TrafficCategory.opLog,
      bytes: envelope.estimatedWireBytes,
    );
    _inboundEnvelopeController.add(envelope);
  }

  void _deliverInboundCoView(CoViewState state) {
    if (_disposed || !_connected || hub.isDeviceOffline(deviceId)) return;
    final bytes = utf8.encode(jsonEncode(state.toJson())).length;
    _emitTraffic(
      direction: TrafficDirection.download,
      category: TrafficCategory.coViewSignal,
      bytes: bytes,
    );
    _inboundCoViewController.add(state);
  }

  @override
  Future<bool> connect(SyncTransportConfig config) async {
    connectCallCount += 1;
    if (_disposed) return false;
    _config = config;
    _setState(SyncTransportConnectionState.connecting);
    if (hub.isDeviceOffline(deviceId)) {
      _connected = false;
      _setState(SyncTransportConnectionState.disconnected);
      return false;
    }
    final tombstone = hub.tombstoneForSpace(config.spaceId);
    if (tombstone != null) {
      _connected = false;
      _setState(SyncTransportConnectionState.disconnected);
      _deliverRemoteUnbindSignal(
        tombstone.copyWith(viaOfflineTombstone: true),
      );
      return false;
    }
    _connected = true;
    _setState(SyncTransportConnectionState.connected);
    hub._notifyPresenceChanged(config.spaceId);
    return true;
  }

  @override
  Future<void> disconnect() async {
    final spaceId = _config?.spaceId;
    _connected = false;
    _setState(SyncTransportConnectionState.disconnected);
    if (spaceId != null) {
      hub._notifyPresenceChanged(spaceId);
    }
  }

  @override
  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes) async {
    pushCallCount += 1;
    if (_disposed || !_connected || _config == null) {
      return SyncPushResult.failure(
        errorCode: 'not_connected',
        errorMessage: '传输通道尚未连接',
      );
    }
    if (hub.isDeviceOffline(deviceId)) {
      return SyncPushResult.failure(
        errorCode: 'network_offline',
        errorMessage: '设备当前离线，操作已保留在本地待发队列',
      );
    }
    final tombstone = hub.tombstoneForSpace(_config!.spaceId);
    if (tombstone != null) {
      _deliverRemoteUnbindSignal(
        tombstone.copyWith(viaOfflineTombstone: true),
      );
      return SyncPushResult.failure(
        errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
        errorMessage: 'HTTP 410 SPACE_UNBOUND',
      );
    }
    if (envelopes.isEmpty) {
      return const SyncPushResult(accepted: true, acceptedCount: 0);
    }

    var totalBytes = 0;
    String? lastCursor;
    final stampedList = <SyncEnvelopeV1>[];
    for (final env in envelopes) {
      final bytes = env.estimatedWireBytes;
      totalBytes += bytes;
      lastCursor = hub._appendEnvelope(env);
      stampedList.add(env.copyWith(cursor: lastCursor));
    }

    _emitTraffic(
      direction: TrafficDirection.upload,
      category: TrafficCategory.opLog,
      bytes: totalBytes,
    );

    for (final stamped in stampedList) {
      hub._broadcastEnvelope(stamped);
    }

    return SyncPushResult(
      accepted: true,
      acceptedCount: envelopes.length,
      newCursor: lastCursor,
      bytesSent: totalBytes,
      bytesReceived: 32,
    );
  }

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    pullCallCount += 1;
    if (_disposed || !_connected || _config == null) {
      return SyncPullResult.failure(
        errorCode: 'not_connected',
        errorMessage: '传输通道尚未连接',
      );
    }
    if (hub.isDeviceOffline(deviceId)) {
      return SyncPullResult.failure(
        errorCode: 'network_offline',
        errorMessage: '设备当前离线，无法拉取增量',
      );
    }

    final safeLimit = limit <= 0 ? 100 : limit;
    final items = hub._queryAfter(
      spaceId: _config!.spaceId,
      excludeDeviceId: deviceId,
      sinceCursor: sinceCursor,
      limit: safeLimit + 1,
    );
    if (items.isEmpty) {
      final tombstone = hub.tombstoneForSpace(_config!.spaceId);
      if (tombstone != null) {
        _deliverRemoteUnbindSignal(
          tombstone.copyWith(viaOfflineTombstone: true),
        );
        return SyncPullResult.failure(
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: 'HTTP 410 SPACE_UNBOUND',
        );
      }
    }
    final hasMore = items.length > safeLimit;
    final slice = hasMore ? items.sublist(0, safeLimit) : items;
    final envelopes = slice.map((e) => e.envelope).toList(growable: false);
    final nextCursor = slice.isNotEmpty
        ? slice.last.envelope.cursor
        : sinceCursor;

    var recvBytes = 0;
    for (final env in envelopes) {
      recvBytes += env.estimatedWireBytes;
    }
    if (recvBytes > 0) {
      _emitTraffic(
        direction: TrafficDirection.download,
        category: TrafficCategory.opLog,
        bytes: recvBytes,
      );
    }

    return SyncPullResult(
      envelopes: envelopes,
      nextCursor: nextCursor,
      hasMore: hasMore,
      bytesSent: 24,
      bytesReceived: recvBytes,
    );
  }

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    if (_disposed || !_connected || _config == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }
    if (hub.isDeviceOffline(deviceId)) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'network_offline',
      );
    }
    final policy = _config!.bandwidthPolicy;
    final onWifi = _config!.onWifi;
    if (tier == SyncBlobTier.thumbnail &&
        !policy.shouldAutoTransferThumbnail(onWifi: onWifi)) {
      return SyncBlobTransferResult.skipped(blobHash: blobHash, tier: tier);
    }
    if (tier == SyncBlobTier.original &&
        !policy.shouldAutoTransferOriginal(onWifi: onWifi)) {
      return SyncBlobTransferResult.skipped(blobHash: blobHash, tier: tier);
    }

    final key = '${_config!.spaceId}/${tier.storageValue}/$blobHash';
    hub._blobPool[key] = Uint8List.fromList(encryptedBytes);
    _emitTraffic(
      direction: TrafficDirection.upload,
      category: tier.trafficCategory,
      bytes: encryptedBytes.length,
    );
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
    if (_disposed || !_connected || _config == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }
    if (hub.isDeviceOffline(deviceId)) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'network_offline',
      );
    }

    final key = '${_config!.spaceId}/${tier.storageValue}/$blobHash';
    final data = hub._blobPool[key];
    if (data == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_found',
      );
    }
    _emitTraffic(
      direction: TrafficDirection.download,
      category: tier.trafficCategory,
      bytes: data.length,
    );
    return SyncBlobTransferResult(
      ok: true,
      blobHash: blobHash,
      tier: tier,
      bytesTransferred: data.length,
      encryptedBytes: Uint8List.fromList(data),
    );
  }

  @override
  Future<bool> sendCoViewSignal(CoViewState state) async {
    coViewCallCount += 1;
    if (_disposed || !_connected || _config == null) return false;
    if (hub.isDeviceOffline(deviceId)) return false;
    final bytes = utf8.encode(jsonEncode(state.toJson())).length;
    _emitTraffic(
      direction: TrafficDirection.upload,
      category: TrafficCategory.coViewSignal,
      bytes: bytes,
    );
    hub._broadcastCoView(deviceId, _config!.spaceId, state);
    return true;
  }

  @override
  Future<bool> notifySpaceUnbound({
    required String spaceId,
    required String initiatorMemberId,
    String initiatorDisplayName = '',
    required int unboundAtMs,
    String reason = '',
    String unbindProof = '',
    Uint8List? encryptedTombstoneBytes,
  }) async {
    notifyUnbindCallCount += 1;
    if (_disposed || !_connected || _config == null) return false;
    if (hub.isDeviceOffline(deviceId)) return false;
    hub.markSpaceUnbound(
      spaceId: spaceId,
      initiatorMemberId: initiatorMemberId,
      initiatorDisplayName: initiatorDisplayName,
      excludeDeviceId: deviceId,
      unboundAtMs: unboundAtMs,
      broadcastToOnlinePeers: autoBroadcastRealtime,
      reason: reason,
    );
    return true;
  }

  @override
  Future<bool> checkHealth() async {
    return !_disposed && _connected && !hub.isDeviceOffline(deviceId);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _connected = false;
    await _stateController.close();
    await _inboundEnvelopeController.close();
    await _inboundCoViewController.close();
    await _trafficController.close();
    await _peersController.close();
    await _remoteUnbindController.close();
  }

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;
}
