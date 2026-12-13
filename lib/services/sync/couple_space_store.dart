import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/couple_space_model.dart';
import '../../models/text_highlight_span.dart';
import '../../utils/sync_worker_isolate.dart';
import '../diagnostic_log_service.dart';
import 'cloud_sync_transport.dart';
import 'couple_sync_merge_engine.dart';
import 'couple_sync_protocol.dart';
import 'lan_realtime_transport.dart';
import 'sync_transfer_queue_models.dart';
import 'webdav_sync_transport.dart';

export 'couple_sync_merge_engine.dart'
    show
        CoupleSyncMergeEnginePart01,
        CoupleSyncMergeEnginePart02,
        CoupleSyncMergeEnginePart03,
        CoupleSyncMergeEnginePart04,
        CoupleSyncMergeEnginePart05,
        CoupleSyncMergeEnginePart06;
export 'webdav_sync_transport.dart' show WebDavFailureCategory;

part 'space_store/couple_space_store_models_part.dart';
part 'space_store/couple_space_store_part_01.dart';
part 'space_store/couple_space_store_part_02.dart';
part 'space_store/couple_space_store_part_03.dart';
part 'space_store/couple_space_store_part_04.dart';
part 'space_store/couple_space_store_part_05.dart';
part 'space_store/couple_space_store_part_06.dart';
part 'space_store/couple_space_store_part_07.dart';
part 'space_store/couple_space_store_part_08.dart';
part 'space_store/couple_space_store_part_09.dart';
part 'space_store/couple_space_store_part_10.dart';
part 'space_store/couple_space_store_part_11.dart';
part 'space_store/couple_space_store_part_12.dart';

/// 双人实时共管核心状态仓库（`ChangeNotifier`）。
///
/// 工程与隐私铁律：
/// 1. 单人未配对态严格维持 `soloOffline` 与 **物理 0 字节外联休眠**；
/// 2. 所有出站与入站 [SyncOp] 必须经 [SyncSecurityGuard] 硬拦截（暗室 Vault 0% 接入同步）；
/// 3. 支持火漆扫码配对、4 枚安全纹章验真、同一成员添加第二台设备（手机+平板）与体面解绑保留完整副本；
/// 4. 原生通道 `couple_photo_prototype/couple_sync` 桥接具备无插件测试环境平滑纯内存降级能力。
class CoupleSpaceStore extends ChangeNotifier {
  CoupleSpaceStore({
    String? initialMemberId,
    String? initialDeviceId,
    String initialDisplayName = '我',
    String initialDeviceName = '我的手机',
    DeviceFormFactor initialFormFactor = DeviceFormFactor.phone,
    MethodChannel? syncChannel,
    CoupleSyncMergeEngine? mergeEngine,
    CloudSessionCredentialStore? cloudCredentialStore,
    int Function()? nowMsProvider,
    bool? allowPureMemoryCryptoFallback,
    this.enableDiskPersistence = false,
  }) : _syncChannel = syncChannel ?? defaultSyncChannel,
       _mergeEngine = mergeEngine ?? CoupleSyncMergeEngine(),
       _cloudCredentialStore =
           cloudCredentialStore ??
           NativeCloudSessionCredentialStore(
             channel: syncChannel ?? defaultSyncChannel,
           ),
       _nowMsProvider = nowMsProvider ?? _systemNowMs,
       allowPureMemoryCryptoFallback =
           allowPureMemoryCryptoFallback ?? !kReleaseMode {
    final now = _nowMsProvider();
    final memberId = (initialMemberId != null && initialMemberId.trim().isNotEmpty)
        ? initialMemberId.trim()
        : 'mem_${SyncCryptoHelper.randomTokenB64(8)}';
    final deviceId = (initialDeviceId != null && initialDeviceId.trim().isNotEmpty)
        ? initialDeviceId.trim()
        : 'dev_${SyncCryptoHelper.randomTokenB64(8)}';
    final localPubKey = SyncCryptoHelper.randomTokenB64(24);

    _myMemberId = memberId;
    _myDeviceId = deviceId;
    _myPublicKeyB64 = localPubKey;
    _hlcClock = HlcClock(
      deviceId: deviceId,
      nowMsProvider: _nowMsProvider,
    );
    _trafficAudit = TrafficAuditSnapshot(
      sessionStartMs: now,
      soloModeZeroByteGuaranteed: true,
    );

    final initialDevice = SyncDevice(
      deviceId: deviceId,
      memberId: memberId,
      deviceName: initialDeviceName,
      formFactor: initialFormFactor,
      publicKeyB64: localPubKey,
      addedAtMs: now,
      lastSeenAtMs: now,
      isCurrentDevice: true,
      isOnline: true,
    );
    final meMember = CoupleMember(
      memberId: memberId,
      role: CoupleMemberRole.me,
      displayName: initialDisplayName,
      identityPublicKeyB64: localPubKey,
      joinedAtMs: now,
      devices: <SyncDevice>[initialDevice],
    );

    _space = CoupleSpace(
      spaceId: 'solo_$memberId',
      spaceName: '我的相册空间',
      createdAtMs: now,
      members: <CoupleMember>[meMember],
      pairingState: CouplePairingState.solo,
      syncStatus: CoupleSyncStatus.soloOffline,
      bandwidthPolicy: SyncBandwidthPolicy.fastSaver,
      transportKind: SyncTransportKind.none,
    );
  }

  static const MethodChannel defaultSyncChannel = MethodChannel(
    'couple_photo_prototype/couple_sync',
  );

  final MethodChannel _syncChannel;
  final CoupleSyncMergeEngine _mergeEngine;
  final CloudSessionCredentialStore _cloudCredentialStore;
  final int Function() _nowMsProvider;
  final bool allowPureMemoryCryptoFallback;
  final bool enableDiskPersistence;

  late String _myMemberId;
  late String _myDeviceId;
  late String _myPublicKeyB64;
  late HlcClock _hlcClock;

  late CoupleSpace _space;
  late TrafficAuditSnapshot _trafficAudit;

  /// 空间主密钥仅驻留内存或原生 Keystore，绝不序列化进 `CoupleSpace.toJson()`。
  String _spaceKeyMaterial = '';

  /// 真机冷启动后原生 Keystore 不回传明文主密钥，由本标记驱动原生加解密与解绑发包。
  bool _hasActiveSpaceKey = false;

  /// 按空间+传输通道+规范远端仓库隔离的拉取游标（杜绝跨后端/跨账号/跨通道游标污染）。
  final Map<String, String> _lastPullCursorsByTransport = <String, String>{};
  String? _lastPullCursor;

  /// R4：因解码损坏被本机显式隔离的远端对象源项 ID 集合（切空间/解绑时清空）。
  final Set<String> _quarantinedRemoteSourceIds = <String>{};
  static const int _maxQuarantinedRemoteSourceIds = 4096;

  /// R5：传输会话代数与去敏后的活跃连接配置（每次 connect/disconnect 自增，防旧会话异步倒灌）。
  int _transportSessionGeneration = 0;
  SyncTransportConfig? _activeTransportConfig;

  /// R7：前后台生命周期代数与单活串行 Reconciler 状态。
  int _lifecycleGeneration = 0;
  bool _desiredForeground = true;
  Map<SyncTransportKind, CoupleSyncTransport Function()>?
  _resumeTransportFactories;
  Future<void>? _lifecycleReconcilerInFlight;

  @visibleForTesting
  Future<void> Function()? debugBeforePauseDisconnect;

  @visibleForTesting
  LanRealtimeTransport Function()? debugLanTransportFactory;

  @visibleForTesting
  Duration? debugRevocationPersistRetryDelayOverride;

  /// P1-3：WebDAV 重授权事务单调代次令牌 extra 键（透传于页面、生产 `onConnectWebDav` 与 Store 之间）。
  static const String webDavReauthTokenExtraKey = '__webdavReauthToken';

  int? _lastWebDavStatusCode;
  bool _lastWebDavStatusCodeWasZero = false;
  String? _lastWebDavErrorCode;
  String? _lastWebDavErrorMessage;
  bool _lastWebDavSyncFailed = false;
  int _webDavReauthSeq = 0;
  int? _activeWebDavReauthToken;
  int? _activeWebDavCommitGeneration;
  final Map<int, int> _webDavCommitGenerationsByToken = <int, int>{};
  WebDavReauthPhase _webDavReauthPhase = WebDavReauthPhase.idle;

  /// P0-1 / P1-1：当前空间的本机已吊销持久化标记与冷启授权未确认 fail-closed 门控。
  String _revokedDeviceSpaceId = '';
  String? _revokedDeviceReason;
  final Set<String> _revokedDeviceSpaceIds = <String>{};
  String _cloudSessionEstablishedSpaceId = '';
  String _unverifiedCloudAuthSpaceId = '';
  bool _revokedPersistenceDirty = false;
  int _revokedPersistenceGeneration = 0;
  int _nativeRevocationMarkerPersistedGen = 0;
  Future<bool>? _nativeRevocationMarkerInFlight;
  Future<void>? _revokedDetachInFlight;
  CloudSyncTransport? _revokedCloudTransport;
  Timer? _revocationPersistRetryTimer;
  int _revocationPersistRetryAttempts = 0;
  Future<bool>? _flushInFlight;
  bool _flushFollowUpNeeded = false;
  bool _flushFollowUpUrgent = false;
  static const List<Duration> _revocationPersistRetryDelays = <Duration>[
    Duration(milliseconds: 250),
    Duration(milliseconds: 500),
    Duration(milliseconds: 1000),
    Duration(milliseconds: 2000),
    Duration(milliseconds: 4000),
  ];
  static const Duration _revocationPersistSteadyRetryDelay = Duration(
    milliseconds: 8000,
  );

  /// P1-2：当前是否处于 Cloud 首选配置下的临时局域网回退模式（保留持久化 `space.transportKind == cloud`）。
  bool _isTemporaryLanFallback = false;

  String? _attentionReason;
  bool _nativeChannelAvailable = false;
  bool _nativeCryptoChannelAvailable = false;
  bool _isLoaded = false;
  bool _loadFailed = false;
  bool _storageFrozen = false;
  bool _pendingPersistWhileFrozen = false;
  bool _disposed = false;
  int _localSeq = 0;
  Timer? _persistDebounceTimer;
  Map<String, dynamic> _savedTransportMeta = const <String, dynamic>{};

  /// 活动信箱聚合缓存版本号与最大保留条数，避免 UI 每次 build 重复全量排序折叠。
  static const int _maxRawActivities = 500;
  static const int _maxPersonalLayerOps = 500;
  static const int _maxPairingInviteTtlMs = 30 * 60 * 1000;
  static const int _maxDeviceAuthTtlMs = 15 * 60 * 1000;
  static const int _maxFutureClockSkewMs = 2 * 60 * 1000;
  static const int _maxOutboundBatchOps = 80;
  static const int _maxOutboundBatchBytesCloud = 256 * 1024;
  static const int _maxOutboundBatchBytesLocal = 1024 * 1024;
  static const int _maxSingleOpBytesCloud = 384 * 1024;
  static const int _maxSingleOpBytesLocal = 2 * 1024 * 1024;
  static const int _maxDeadLetterOps = 64;
  static const int _pinRateWindowMs = 10 * 1000;
  static const int _pinRateMaxPerPhoto = 12;
  static const int _inboundCoViewRateWindowMs = 1000;
  static const int _inboundCoViewRateMaxPerSender = 24;
  int _activitiesRevision = 0;
  int _cachedActivitiesRevision = -1;
  List<CoupleActivityEvent> _cachedAggregatedActivities =
      const <CoupleActivityEvent>[];

  /// 桥接层（CoupleLibraryBridge）隔离层与隐藏态持久化挂钩。
  Map<String, dynamic> Function()? _bridgeStateExporter;
  void Function(Map<String, dynamic> state)? _bridgeStateImporter;
  Map<String, dynamic>? _pendingImportedBridgeState;
  PhotoLayerResolver? _photoLayerResolver;

  /// 轻量解耦钩子（由 `CoupleLibraryBridge` 自动绑定，避免 UI 层强耦合 Bridge 实例）。
  VoidCallback? onRequestBackfill;

  Future<bool> Function()? onPersistRemoteProjections;
  int _remoteProjectionRevision = 0;
  int _persistedRemoteProjectionRevision = 0;
  int _remoteProjectionBuildsInFlight = 0;
  Future<bool>? _remoteProjectionWriteInFlight;
  bool Function(String voiceFileName)? onIsVoiceUploadPending;
  Future<bool> Function(String albumId)? onRevealSurpriseAlbum;

  /// R8：远端过滤检查点合入合并引擎后的回调（供 `CoupleLibraryBridge` 增量物化到本地图库/日记/仪式）。
  Future<void> Function(FilteredSnapshotMergeResult diff)?
  onRemoteFilteredCheckpointMerged;

  /// 未经端到端验签的远端解绑信号（仅暂停同步并提示核实，绝不静默销毁主密钥）。
  RemoteUnbindSignal? _unverifiedRemoteUnbindSignal;

  /// 本地未配对（或与原生锁空间哈希不一致）时检测到的原生硬件孤儿排他锁标记。
  bool _orphanNativeLockDetected = false;
  String _orphanNativeLockSpaceIdHash = '';

  /// 防重入互斥锁：串行化配对/入房、通道切换与体面解绑，严防并发击穿 1v1 排他锁。
  bool _pairingOpInFlight = false;
  Future<bool>? _connectTransportInFlight;
  Future<void>? _unbindInFlight;

  /// 已消费作废的火漆邀请摘要（`sha256(spaceId|challengeCode) -> consumedAtMs`，24h 自动 GC）。
  final Map<String, int> _consumedInviteHashes = <String, int>{};

  /// 已消费作废的一次性多设备授权码 nonce（`authNonce -> consumedAtMs`，24h 自动 GC）。
  final Map<String, int> _consumedDeviceAuthNonces = <String, int>{};

  /// 多设备授权 nonce 对应的首次设备 ID，防同一授权码被第二台陌生设备抢注。
  final Map<String, String> _consumedDeviceAuthNonceOwners = <String, String>{};

  /// 主设备签发的多设备一次性授权 nonce 白名单（`authNonce -> expiresAtMs`）。
  final Map<String, int> _issuedDeviceAuthNonces = <String, int>{};

  /// 因重放授权码或越权接入被拉黑的设备 ID，拦截其后续全部业务 SyncOp 与同屏信令。
  final Set<String> _blockedReplayDeviceIds = <String>{};

  /// 单条超大异常出站 Op 隔离死信池（防止单条异常包永久阻塞后续整队同步）。
  final List<SyncOp> _deadLetterOutboundOps = <SyncOp>[];

  /// 出站推送连续失败计数与指数退避截止时间（防止离线或错误时无限递归重试雪崩）。
  int _outboundFlushConsecutiveFailures = 0;
  int _outboundFlushBackoffUntilMs = 0;

  /// 本地微光批注按照片维度的轻量频控滑窗（防瞬时刷屏，同时不影响跨照片批量操作）。
  final Map<String, List<int>> _recentPinTimestampsByPhoto =
      <String, List<int>>{};

  /// 入站同屏信令按发件设备维度的接收频控滑窗。
  final Map<String, List<int>> _recentInboundCoViewBySender =
      <String, List<int>>{};

  /// 记录刚因 TTL 超时自动清理的待配对空间 ID，便于超时回执返回精确 `inviteExpired`。
  final Set<String> _expiredPendingSpaceIds = <String>{};

  /// 加入方接受邀请时暂存的 challengeCode，供无参 `buildPartnerPairingReceipt()` 默认回填。
  String _lastAcceptedChallengeCode = '';

  /// 内存态当前待配对邀请（供 Hub 页重进时无需重新建邀即可恢复 Step 2 二维码）。
  WaxPairingInvite? _activePendingInvite;

  /// 同屏弹幕跨机时钟锚点与本地频控（800ms 冷却 + 10 秒滑窗 <= 6 条，最多记住 128 条弹幕）。
  static const int _danmakuCooldownMs = 800;
  static const int _danmakuRateWindowMs = 10 * 1000;
  static const int _danmakuRateWindowMax = 6;
  static const int _maxDanmakuAnchors = 128;
  final Map<String, int> _danmakuLocalAnchors = <String, int>{};
  int? _lastLocalDanmakuEmittedAtMs;
  final List<int> _recentLocalDanmakuTimestamps = <int>[];

  static const int _consumedRetentionMs = 24 * 60 * 60 * 1000;

  final ValueNotifier<int> _lanNetworkRevisionNotifier = ValueNotifier<int>(0);
  final ValueNotifier<CoupleSyncProgressSnapshot> _syncProgressNotifier =
      ValueNotifier<CoupleSyncProgressSnapshot>(
        const CoupleSyncProgressSnapshot(),
      );
  final ValueNotifier<CoupleConnectionBadgeSnapshot> _connectionStateNotifier =
      ValueNotifier<CoupleConnectionBadgeSnapshot>(
        const CoupleConnectionBadgeSnapshot(),
      );
  final Map<String, ValueNotifier<int>> _photoSyncBadgeNotifiers =
      <String, ValueNotifier<int>>{};

  SyncTransferQueueTracker? _boundTransferQueueTracker;
  ValueNotifier<SyncTransferQueueSnapshot>? _fallbackTransferQueueNotifier;
  Future<bool> Function(String itemKey)? _onRetryTransferQueueItem;
  Future<int> Function()? _onRetryAllFailedTransferItems;
  VoidCallback? _onClearCompletedTransferItems;

  CoupleSyncTransport? _transport;
  StreamSubscription<SyncEnvelopeV1>? _envelopeSub;
  StreamSubscription<CoViewState>? _coViewSub;
  StreamSubscription<AuthenticatedCoViewSignal>? _authCoViewSub;
  StreamSubscription<SyncTransportTrafficEvent>? _trafficSub;
  StreamSubscription<SyncTransportConnectionState>? _connStateSub;
  StreamSubscription<List<SyncPeerPresence>>? _peersSub;
  StreamSubscription<RemoteUnbindSignal>? _remoteUnbindSub;
  StreamSubscription<RemoteUnbindSignal>? _unverifiedUnbindSub;
  StreamSubscription<LanAuthDiagnosticEvent>? _authDiagnosticSub;
  StreamSubscription<LanPeerConnectionEvent>? _lanPeerConnSub;
  StreamSubscription<LanNetworkChangedEvent>? _lanNetworkChangedSub;
  StreamSubscription<CloudConnectionDiagnostics>? _cloudDiagnosticsSub;
  int _lanNetworkRevision = 0;
  CloudConnectionDiagnostics? _lastCloudDiagnostics;
  String? _lastTransportDiagnosticError;
  int _pendingPairingGeneration = 0;
  bool _hasLocalPartnerAlias = false;

  /// 断网或传输未就绪时积压的待发加密操作队列。
  final List<SyncOp> _pendingOutboundOps = <SyncOp>[];

  /// 近期已提交的共享层操作归档（供 LAN `sync_hello` 互拉增量补发，上限 2048 条）。
  final List<SyncOp> _sharedOpArchive = <SyncOp>[];
  static const int _maxSharedOpArchiveEntries = 2048;
  Future<void>? _remoteUnbindInFlight;

  /// 本机已主动解绑的旧空间 ID 哈希墓碑（用于本地记录与原生 LAN `410 SPACE_UNBOUND` 墓碑同步）。
  final Set<String> _localUnboundSpaceHashes = <String>{};

  /// 远端操作成功合并后的监听器集合（供 `CoupleLibraryBridge` 将远端变更回放到图库/互动/仪式仓库）。
  final List<RemoteOpsAppliedCallback> _remoteOpsAppliedListeners =
      <RemoteOpsAppliedCallback>[];

  /// 伴侣单方面解绑后的监听器集合。
  final List<PartnerUnboundCallback> _partnerUnboundListeners =
      <PartnerUnboundCallback>[];

  /// 惊喜盲盒筹备期暂存的草稿操作（揭晓前绝不下发伴侣，揭晓时一并释放）。
  final Map<String, List<SyncOp>> _heldSurpriseDraftOps =
      <String, List<SyncOp>>{};

  /// 个人私享层仅同步给自己多设备的操作暂存。
  final List<SyncOp> _personalLayerOps = <SyncOp>[];

  /// 原始动态信箱事件池（对外经 5 分钟折叠聚合后输出）。
  final List<CoupleActivityEvent> _rawActivities = <CoupleActivityEvent>[];

  /// 在线伴侣/多端设备列表。
  List<SyncPeerPresence> _discoveredPeers = const <SyncPeerPresence>[];

  /// 当前活跃的跨设备同屏状态。
  CoViewState? _coViewState;

  /// 最近一次检查点压缩快照。
  SyncCheckpoint? _latestCheckpoint;
  bool _lastRemoteCapsuleDeliveredLive = false;

  /// 将底层通道/原生错误码转换为清晰易懂的中文诊断文案（供配对页与同步中心展示）。
  static String formatTransportErrorMessage(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return '';
    final upper = clean.toUpperCase();
    if (upper.contains('CLOCK_SKEW') ||
        upper.contains('TIMESTAMP') ||
        upper.contains('TIME_SKEW')) {
      return '两台设备系统时间相差过大，请先在系统设置中开启「自动设置时间」后重试';
    }
    if (upper.contains('SPACE_UNBOUND') || upper.contains('410')) {
      return '对方已解除当前双人空间绑定，请核对后重新发起配对';
    }
    if (upper.contains('AUTH') ||
        upper.contains('HMAC') ||
        upper.contains('401') ||
        upper.contains('403')) {
      return '双端安全校验未通过，请确认双方使用同一份邀请码或重新配对';
    }
    if (upper.contains('TIMEOUT') || upper.contains('TIMED OUT')) {
      return '连接对端超时，请确认双方已连入同一 Wi-Fi 或个人热点';
    }
    if (upper.contains('REFUSED') || upper.contains('UNREACHABLE')) {
      return '暂时无法访问对端地址，请确认另一台设备保持在前台且在同一 Wi-Fi/热点下';
    }
    return clean;
  }

  /// 将照片/语音/时间胶囊的逻辑媒体键统一规范为 64 位小写 hex：
  /// - 若原本已是合法 64-hex 照片哈希，原样返回小写（100% 保持既有照片加密 AAD 不变）；
  /// - 否则（如 `voice_*.m4a` 或 `capsule:<id>`）安全校验后派生规范 `sha256Hex(logicalKey)`。
  static String canonicalChunkBlobHash(String rawKey) {
    final trimmed = rawKey.trim();
    if (trimmed.isEmpty) return '';
    if (LanAddressGuard.isValidBlobHash(trimmed)) {
      return trimmed.toLowerCase();
    }
    if (LanAddressGuard.containsVaultOrTraversal(trimmed)) {
      return '';
    }
    return SyncCryptoHelper.sha256Hex(trimmed);
  }

  static List<String> _extractSavedLanCandidateHosts(
    Map<String, dynamic> meta,
  ) {
    final raw = meta['lanCandidateHosts'];
    if (raw is! List) return const <String>[];
    final result = <String>[];
    for (final item in raw) {
      final h = item?.toString().trim() ?? '';
      if (h.isNotEmpty &&
          !result.contains(h) &&
          LanAddressGuard.isAllowedLanAddress(h)) {
        result.add(h);
      }
    }
    return List<String>.unmodifiable(result);
  }

  static int _coalesceMinNonZero(int a, int b) {
    if (a <= 0) return b;
    if (b <= 0) return a;
    return a < b ? a : b;
  }

  static String _coalesceMinNonEmptyString(String a, String b) {
    final ca = a.trim();
    final cb = b.trim();
    if (ca.isEmpty) return cb;
    if (cb.isEmpty) return ca;
    return ca.compareTo(cb) <= 0 ? ca : cb;
  }

  static Set<String> _parsePayloadStringSet(Object? raw) {
    if (raw is String) {
      final cleaned = raw.trim();
      return cleaned.isEmpty ? const <String>{} : <String>{cleaned};
    }
    if (raw is Iterable) {
      final out = <String>{};
      for (final item in raw) {
        final cleaned = item?.toString().trim() ?? '';
        if (cleaned.isNotEmpty) {
          out.add(cleaned);
        }
      }
      return out;
    }
    return const <String>{};
  }

  static const int _maxFilteredCheckpointChunkBytes = 240 * 1024;
  static const int _maxFilteredCheckpointChunkNodes = 2400;
  static const int _maxFilteredCheckpointCollectionLen = 400;

  static ({int nodes, int maxCollection}) _measureJsonLimits(Object? value) {
    var nodes = 0;
    var maxCol = 0;
    void walk(Object? cur) {
      nodes += 1;
      if (nodes > _maxFilteredCheckpointChunkNodes + 1) return;
      if (cur is Map) {
        if (cur.length > maxCol) maxCol = cur.length;
        for (final entry in cur.entries) {
          walk(entry.value);
          if (nodes > _maxFilteredCheckpointChunkNodes + 1) return;
        }
      } else if (cur is Iterable) {
        var count = 0;
        for (final item in cur) {
          count += 1;
          walk(item);
          if (nodes > _maxFilteredCheckpointChunkNodes + 1) return;
        }
        if (count > maxCol) maxCol = count;
      }
    }

    walk(value);
    return (nodes: nodes, maxCollection: maxCol);
  }

  static bool _fitsFilteredCheckpointBudget(Map<String, Object?> chunk) {
    final limits = _measureJsonLimits(chunk);
    if (limits.nodes > _maxFilteredCheckpointChunkNodes ||
        limits.maxCollection > _maxFilteredCheckpointCollectionLen) {
      return false;
    }
    try {
      return utf8.encode(jsonEncode(chunk)).length <=
          _maxFilteredCheckpointChunkBytes;
    } catch (_) {
      return false;
    }
  }

  static Map<String, Object?> _asStringObjectMap(Object? raw) {
    if (raw is! Map) return const <String, Object?>{};
    return <String, Object?>{
      for (final entry in raw.entries) entry.key.toString(): entry.value,
    };
  }

  /// R8：将完整过滤检查点按字节与安全递归节点上限切分为 1..N 个自洽子快照，
  /// 确保任意规模相册均可通过 `SyncSecurityGuard` 与 LAN 单帧限额安全无损合入。
  static List<Map<String, Object?>> _splitFilteredSnapshotChunks(
    Map<String, Object?> filtered,
  ) {
    if (_fitsFilteredCheckpointBudget(filtered)) {
      return <Map<String, Object?>>[filtered];
    }

    final chunks = <Map<String, Object?>>[];
    final schemaVer = filtered['filteredSchemaVersion'] ?? 1;

    Map<String, Object?> newEmptyChunk() => <String, Object?>{
      'filteredSchemaVersion': schemaVer,
    };

    void pushMapFamilyInBatches({
      required List<String> keys,
      required Map<String, Map<String, Object?>> familyMaps,
      Map<String, List<MapEntry<String, Object?>>>? reverseAliases,
    }) {
      if (keys.isEmpty) return;
      var current = newEmptyChunk();
      var currentCount = 0;

      void flushCurrent() {
        if (currentCount > 0) {
          chunks.add(current);
          current = newEmptyChunk();
          currentCount = 0;
        }
      }

      for (final k in keys) {
        final candidate = <String, Object?>{
          for (final e in current.entries)
            e.key: e.value is Map
                ? Map<String, Object?>.from(e.value as Map)
                : e.value,
        };
        for (final famEntry in familyMaps.entries) {
          final srcMap = famEntry.value;
          if (!srcMap.containsKey(k)) continue;
          final dst =
              (candidate[famEntry.key] as Map<String, Object?>?) ??
              <String, Object?>{};
          dst[k] = srcMap[k];
          candidate[famEntry.key] = dst;
        }
        final aliases = reverseAliases?[k];
        if (aliases != null && aliases.isNotEmpty) {
          final aliasDst =
              (candidate['photoIdAliases'] as Map<String, Object?>?) ??
              <String, Object?>{};
          for (final ae in aliases) {
            aliasDst[ae.key] = ae.value;
          }
          candidate['photoIdAliases'] = aliasDst;
        }

        if (currentCount > 0 && !_fitsFilteredCheckpointBudget(candidate)) {
          flushCurrent();
          final single = newEmptyChunk();
          for (final famEntry in familyMaps.entries) {
            final srcMap = famEntry.value;
            if (!srcMap.containsKey(k)) continue;
            single[famEntry.key] = <String, Object?>{k: srcMap[k]};
          }
          if (aliases != null && aliases.isNotEmpty) {
            single['photoIdAliases'] = <String, Object?>{
              for (final ae in aliases) ae.key: ae.value,
            };
          }
          current = single;
          currentCount = 1;
        } else {
          current = candidate;
          currentCount += 1;
        }
      }
      flushCurrent();
    }

    // 1. 基础元信息片：成员设备、吊销墓碑、空间元信息、纪念日。
    final metaChunk = newEmptyChunk();
    for (final key in const <String>[
      'memberDevices',
      'memberDeviceClocks',
      'revokedDeviceClocks',
      'memberDisplayNames',
      'spaceMetaFieldClocks',
      'spaceMetaClock',
      'anniversariesSnapshot',
      'primaryAnniversaryDateSnapshot',
    ]) {
      final val = filtered[key];
      if (val != null &&
          !(val is Map && val.isEmpty) &&
          !(val is List && val.isEmpty)) {
        metaChunk[key] = val;
      }
    }
    if (metaChunk.length > 1) {
      chunks.add(metaChunk);
    }

    // 2. 相册族分片
    final albumsMap = _asStringObjectMap(filtered['albums']);
    final albumClocksMap = _asStringObjectMap(filtered['albumClocks']);
    final albumRevealClocksMap = _asStringObjectMap(
      filtered['albumRevealClocks'],
    );
    final albumKeys = <String>{
      ...albumsMap.keys,
      ...albumClocksMap.keys,
      ...albumRevealClocksMap.keys,
    }.toList()..sort();
    pushMapFamilyInBatches(
      keys: albumKeys,
      familyMaps: <String, Map<String, Object?>>{
        'albums': albumsMap,
        'albumClocks': albumClocksMap,
        'albumRevealClocks': albumRevealClocksMap,
      },
    );

    // 3. 照片族分片（关联所有照片元数据、blob epoch/淘汰集、双心/隐藏/回收站时钟与别名）
    final photosMap = _asStringObjectMap(filtered['photos']);
    final photoAliasesMap = _asStringObjectMap(filtered['photoIdAliases']);
    final photoOriginClocksMap = _asStringObjectMap(
      filtered['photoOriginClocks'],
    );
    final photoFieldClocksMap = _asStringObjectMap(
      filtered['photoFieldClocks'],
    );
    final thumbEpochsMap = _asStringObjectMap(filtered['thumbBlobEpochs']);
    final origEpochsMap = _asStringObjectMap(filtered['originalBlobEpochs']);
    final invalidThumbMap = _asStringObjectMap(
      filtered['invalidatedThumbBlobHashes'],
    );
    final invalidOrigMap = _asStringObjectMap(
      filtered['invalidatedOriginalBlobHashes'],
    );
    final heartClocksMap = _asStringObjectMap(filtered['heartClocks']);
    final hideClocksMap = _asStringObjectMap(filtered['hideClocks']);
    final trashClocksMap = _asStringObjectMap(filtered['trashClocks']);
    final trashBinMap = _asStringObjectMap(filtered['trashBin']);

    final reverseAliases = <String, List<MapEntry<String, Object?>>>{};
    for (final entry in photoAliasesMap.entries) {
      final canonical = entry.value?.toString().trim() ?? '';
      if (canonical.isNotEmpty) {
        reverseAliases
            .putIfAbsent(canonical, () => <MapEntry<String, Object?>>[])
            .add(entry);
      }
    }
    final photoKeys = <String>{
      ...photosMap.keys,
      ...photoOriginClocksMap.keys,
      ...photoFieldClocksMap.keys,
      ...thumbEpochsMap.keys,
      ...origEpochsMap.keys,
      ...invalidThumbMap.keys,
      ...invalidOrigMap.keys,
      ...heartClocksMap.keys,
      ...hideClocksMap.keys,
      ...trashClocksMap.keys,
      ...trashBinMap.keys,
      ...reverseAliases.keys,
    }.toList()..sort();
    pushMapFamilyInBatches(
      keys: photoKeys,
      familyMaps: <String, Map<String, Object?>>{
        'photos': photosMap,
        'photoOriginClocks': photoOriginClocksMap,
        'photoFieldClocks': photoFieldClocksMap,
        'thumbBlobEpochs': thumbEpochsMap,
        'originalBlobEpochs': origEpochsMap,
        'invalidatedThumbBlobHashes': invalidThumbMap,
        'invalidatedOriginalBlobHashes': invalidOrigMap,
        'heartClocks': heartClocksMap,
        'hideClocks': hideClocksMap,
        'trashClocks': trashClocksMap,
        'trashBin': trashBinMap,
      },
      reverseAliases: reverseAliases,
    );

    // 4. 交换日记族分片
    final diaryByIdMap = _asStringObjectMap(filtered['diaryById']);
    final diaryLayersMap = _asStringObjectMap(filtered['diaryLayers']);
    final diaryHlClocksMap = _asStringObjectMap(
      filtered['diaryHighlightClocks'],
    );
    final diaryHlSlotsMap = _asStringObjectMap(
      filtered['diaryHighlightMemberSlots'],
    );
    final pendingReceiptsMap = _asStringObjectMap(
      filtered['pendingDiaryReceipts'],
    );
    final pendingHlMap = _asStringObjectMap(
      filtered['pendingDiaryHighlights'],
    );
    final diaryKeys = <String>{
      ...diaryByIdMap.keys,
      ...diaryLayersMap.keys,
      ...diaryHlClocksMap.keys,
      ...diaryHlSlotsMap.keys,
      ...pendingReceiptsMap.keys,
      ...pendingHlMap.keys,
    }.toList()..sort();
    pushMapFamilyInBatches(
      keys: diaryKeys,
      familyMaps: <String, Map<String, Object?>>{
        'diaryById': diaryByIdMap,
        'diaryLayers': diaryLayersMap,
        'diaryHighlightClocks': diaryHlClocksMap,
        'diaryHighlightMemberSlots': diaryHlSlotsMap,
        'pendingDiaryReceipts': pendingReceiptsMap,
        'pendingDiaryHighlights': pendingHlMap,
      },
    );

    // 5. 照片图钉族分片
    final pinNotesMap = _asStringObjectMap(filtered['pinNotes']);
    final pinNoteClocksMap = _asStringObjectMap(filtered['pinNoteClocks']);
    final pinKeys = <String>{...pinNotesMap.keys, ...pinNoteClocksMap.keys}
        .toList()
      ..sort();
    pushMapFamilyInBatches(
      keys: pinKeys,
      familyMaps: <String, Map<String, Object?>>{
        'pinNotes': pinNotesMap,
        'pinNoteClocks': pinNoteClocksMap,
      },
    );

    // 6. 100 事、时间胶囊与默契挑图族分片
    final bucketRecordsMap = _asStringObjectMap(filtered['bucketRecords']);
    final bucketNoteClocksMap = _asStringObjectMap(
      filtered['bucketNoteClocks'],
    );
    final bucketKeys = <String>{
      ...bucketRecordsMap.keys,
      ...bucketNoteClocksMap.keys,
    }.toList()..sort();
    pushMapFamilyInBatches(
      keys: bucketKeys,
      familyMaps: <String, Map<String, Object?>>{
        'bucketRecords': bucketRecordsMap,
        'bucketNoteClocks': bucketNoteClocksMap,
      },
    );

    final capsulesMap = _asStringObjectMap(filtered['capsules']);
    final capsuleKeys = capsulesMap.keys.toList()..sort();
    pushMapFamilyInBatches(
      keys: capsuleKeys,
      familyMaps: <String, Map<String, Object?>>{'capsules': capsulesMap},
    );

    final coTriageMap = _asStringObjectMap(filtered['coTriageSessions']);
    final coTriageClocksMap = _asStringObjectMap(
      filtered['coTriageVoteClocks'],
    );
    final coTriageKeys = <String>{
      ...coTriageMap.keys,
      ...coTriageClocksMap.keys,
    }.toList()..sort();
    pushMapFamilyInBatches(
      keys: coTriageKeys,
      familyMaps: <String, Map<String, Object?>>{
        'coTriageSessions': coTriageMap,
        'coTriageVoteClocks': coTriageClocksMap,
      },
    );

    return chunks.isEmpty ? <Map<String, Object?>>[newEmptyChunk()] : chunks;
  }

  static FilteredSnapshotMergeResult _combineFilteredMergeResults(
    List<FilteredSnapshotMergeResult> diffs,
  ) {
    final albums = <String>{};
    final photos = <String>{};
    final diaries = <String>{};
    final hearts = <String>{};
    final buckets = <String>{};
    final capsules = <String>{};
    final revoked = <String>{};
    var didMutate = false;
    var anniversariesUpdated = false;
    var spaceMetaUpdated = false;
    for (final d in diffs) {
      if (d.didMutate) didMutate = true;
      albums.addAll(d.affectedAlbumIds);
      photos.addAll(d.affectedPhotoIds);
      diaries.addAll(d.affectedDiaryIds);
      hearts.addAll(d.affectedHeartPhotoIds);
      buckets.addAll(d.affectedBucketIds);
      capsules.addAll(d.affectedCapsuleIds);
      revoked.addAll(d.revokedDeviceIdsAdded);
      if (d.anniversariesUpdated) anniversariesUpdated = true;
      if (d.spaceMetaUpdated) spaceMetaUpdated = true;
    }
    return FilteredSnapshotMergeResult(
      didMutate: didMutate,
      affectedAlbumIds: Set<String>.unmodifiable(albums),
      affectedPhotoIds: Set<String>.unmodifiable(photos),
      affectedDiaryIds: Set<String>.unmodifiable(diaries),
      affectedHeartPhotoIds: Set<String>.unmodifiable(hearts),
      affectedBucketIds: Set<String>.unmodifiable(buckets),
      affectedCapsuleIds: Set<String>.unmodifiable(capsules),
      anniversariesUpdated: anniversariesUpdated,
      spaceMetaUpdated: spaceMetaUpdated,
      revokedDeviceIdsAdded: Set<String>.unmodifiable(revoked),
    );
  }

  static String _resolveSafePartnerDisplayName(
    String rawPartnerName, {
    required String myDisplayName,
    String partnerDeviceName = '',
  }) {
    final cleanSelf = myDisplayName.trim();
    final cleanPartner = rawPartnerName.trim();
    if (cleanPartner.isNotEmpty &&
        !(cleanPartner == '我' && (cleanSelf.isEmpty || cleanSelf == '我'))) {
      return cleanPartner;
    }
    const genericDeviceNames = <String>{
      '我的手机',
      '我的平板',
      '我的设备',
      '我的折叠屏',
      '我的桌面端',
      'Ta 的设备',
      '伴侣设备',
    };
    final devName = partnerDeviceName.trim();
    if (devName.isNotEmpty &&
        devName != cleanSelf &&
        !genericDeviceNames.contains(devName)) {
      return devName;
    }
    return 'Ta';
  }

  /// 估算单条出站 Op 的 JSON UTF-8 字节开销，供确定性分批与单条超大死信隔离使用。
  static int _estimateOutboundOpBytes(SyncOp op) {
    try {
      return utf8.encode(jsonEncode(op.toJson())).length;
    } catch (_) {
      return 256;
    }
  }

  static bool _isSpaceUnboundErrorCode(String? code) {
    if (code == null || code.isEmpty) return false;
    final upper = code.trim().toUpperCase();
    return upper == RemoteUnbindSignal.errorCodeSpaceUnbound ||
        upper == '410_SPACE_UNBOUND' ||
        upper == 'HTTP_410_SPACE_UNBOUND';
  }

  static String _extractAlbumIdFromOp(SyncOp op) {
    final fromPayload = op.payload['albumId'];
    if (fromPayload is String && fromPayload.trim().isNotEmpty) {
      return fromPayload.trim();
    }
    if (op.type == SyncOpType.albumMetaUpdate ||
        op.type == SyncOpType.albumSurpriseReveal) {
      return op.entityId;
    }
    return '';
  }

  @override
  void dispose() {
    _disposed = true;
    _activeWebDavReauthToken = null;
    _activeWebDavCommitGeneration = null;
    _webDavCommitGenerationsByToken.clear();
    _webDavReauthPhase = WebDavReauthPhase.idle;
    _lifecycleGeneration += 1;
    _desiredForeground = false;
    _transportSessionGeneration += 1;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    _cancelRevocationPersistRetryTimer();
    final envSub = _envelopeSub;
    final coViewSub = _coViewSub;
    final authCoViewSub = _authCoViewSub;
    final trafficSub = _trafficSub;
    final connSub = _connStateSub;
    final peersSub = _peersSub;
    final remoteUnbindSub = _remoteUnbindSub;
    final unverifiedUnbindSub = _unverifiedUnbindSub;
    final authDiagnosticSub = _authDiagnosticSub;
    final lanPeerConnSub = _lanPeerConnSub;
    final lanNetworkChangedSub = _lanNetworkChangedSub;
    final cloudDiagSub = _cloudDiagnosticsSub;
    _envelopeSub = null;
    _coViewSub = null;
    _authCoViewSub = null;
    _trafficSub = null;
    _connStateSub = null;
    _peersSub = null;
    _remoteUnbindSub = null;
    _unverifiedUnbindSub = null;
    _authDiagnosticSub = null;
    _lanPeerConnSub = null;
    _lanNetworkChangedSub = null;
    _cloudDiagnosticsSub = null;
    unawaited(envSub?.cancel().catchError((Object _) {}) ?? Future<void>.value());
    unawaited(
      coViewSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      authCoViewSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      trafficSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      connSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      peersSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      remoteUnbindSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      unverifiedUnbindSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      authDiagnosticSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      lanPeerConnSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      lanNetworkChangedSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      cloudDiagSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    final activeTransport = _transport;
    _transport = null;
    _activeTransportConfig = null;
    _lastCloudDiagnostics = null;
    if (activeTransport is LanRealtimeTransport) {
      if (activeTransport.onPeerSyncHelloReceived == _handleLanPeerSyncHello) {
        activeTransport.onPeerSyncHelloReceived = null;
      }
      if (activeTransport.onPeerSyncHelloEvent == _handleLanSyncHelloEvent) {
        activeTransport.onPeerSyncHelloEvent = null;
      }
    }
    if (activeTransport != null) {
      unawaited(activeTransport.dispose().catchError((Object _) {}));
    }
    _bridgeStateExporter = null;
    _bridgeStateImporter = null;
    _photoLayerResolver = null;
    onRequestBackfill = null;
    onRevealSurpriseAlbum = null;
    onAttachVoiceNoteAndSync = null;
    onEnsureSyncedVoiceNoteLocal = null;
    onDeliverTimeCapsuleViaBridge = null;
    onRemoteFilteredCheckpointMerged = null;
    onPersistRemoteProjections = null;
    onIsVoiceUploadPending = null;
    _remoteOpsAppliedListeners.clear();
    _partnerUnboundListeners.clear();
    _lanNetworkRevisionNotifier.dispose();
    _syncProgressNotifier.dispose();
    _connectionStateNotifier.dispose();
    _boundTransferQueueTracker = null;
    _onRetryTransferQueueItem = null;
    _onRetryAllFailedTransferItems = null;
    _onClearCompletedTransferItems = null;
    _fallbackTransferQueueNotifier?.dispose();
    _fallbackTransferQueueNotifier = null;
    for (final badge in _photoSyncBadgeNotifiers.values) {
      badge.dispose();
    }
    _photoSyncBadgeNotifiers.clear();
    super.dispose();
  }

  Future<void> Function({
    required String albumId,
    required String photoId,
    required String voiceFileName,
    required int durationMs,
    required List<double> waveformBars,
    required int recordedAtMs,
    String? authorLabel,
  })?
  onAttachVoiceNoteAndSync;
  Future<bool> Function({
    required String voiceFileName,
    String? voiceCipherSha256,
  })?
  onEnsureSyncedVoiceNoteLocal;
  Future<bool> Function({
    required String capsuleId,
    required String title,
    required String body,
    required DateTime unlockAt,
    required String senderLabel,
    required String sealStyleKey,
    String? linkedAnniversaryTitle,
    required List<String> attachedPhotoPaths,
    Map<String, Object?>? voiceNoteJson,
  })?
  onDeliverTimeCapsuleViaBridge;

  Future<({int pushed, int blocked, String? error})>? _outboundFlushInFlight;

  ValueListenable<int> photoSyncBadgeListenable(String photoId) {
    final cleanId = photoId.trim();
    return _ScopedCoupleIntValueListenable(
      () => _disposed,
      () {
        if (cleanId.isEmpty) {
          return ValueNotifier<int>(0);
        }
        return _photoSyncBadgeNotifiers.putIfAbsent(
          cleanId,
          () => ValueNotifier<int>(0),
        );
      },
      () {
        if (_disposed || cleanId.isEmpty) return;
        final notifier = _photoSyncBadgeNotifiers[cleanId];
        if (notifier != null && !notifier.hasListeners) {
          _photoSyncBadgeNotifiers.remove(cleanId);
          notifier.dispose();
        }
      },
      () => _photoSyncBadgeNotifiers[cleanId]?.value ?? 0,
    );
  }

  /// 仅推进同步进度与单图角标（不触发整 Store `notifyListeners()` 重绘全页）。
  void updateSyncTransferProgress({
    bool? syncing,
    int? pendingCount,
    int? completedCount,
    int? totalCount,
    String? touchedPhotoId,
  }) {
    if (_disposed) return;
    final prev = _syncProgressNotifier.value;
    final next = CoupleSyncProgressSnapshot(
      syncing: syncing ?? prev.syncing,
      pendingCount: pendingCount ?? prev.pendingCount,
      completedCount: completedCount ?? prev.completedCount,
      totalCount: totalCount ?? prev.totalCount,
    );
    if (next != prev) {
      _syncProgressNotifier.value = next;
    }
    final cleanPhotoId = touchedPhotoId?.trim() ?? '';
    if (cleanPhotoId.isNotEmpty) {
      final badge = _photoSyncBadgeNotifiers[cleanPhotoId];
      if (badge != null) {
        if (!badge.hasListeners) {
          _photoSyncBadgeNotifiers.remove(cleanPhotoId);
          badge.dispose();
        } else {
          badge.value = badge.value + 1;
        }
      }
    }
  }


  /// 透传当前传输层的真实可读连接诊断（如时钟偏移 CLOCK_SKEW、对端不可达、认证失败等）。
  /// 建连失败后即使底层 `_transport` 已被清理，仍保留本次会话级错误快照直至成功连通。
  String? get lastTransportDiagnosticMessage {
    final t = _transport;
    if (t is LanRealtimeTransport) {
      final raw = t.lastConnectError?.trim() ?? '';
      if (raw.isNotEmpty) {
        return CoupleSpaceStore.formatTransportErrorMessage(raw);
      }
    }
    final cached = _lastTransportDiagnosticError?.trim() ?? '';
    if (cached.isNotEmpty) {
      return cached;
    }
    return _attentionReason;
  }

  /// 已配对但通道尚未挂接或局域网暂未连上伴侣时，主动触发一次局域网自动重连或重扫探测。
  /// 单人未配对态与已吊销设备严格拒绝启动局域网监听并返回 `false`。
  /// 当 Cloud 处于未认证、会话过期或云服务不可达态时，允许安全切起绑定当前 `spaceId` 的临时局域网监听并保留原 Cloud 首选项与元数据。
  Future<bool> ensureLanListeningOrRescan() async {
    if (!isPaired || _disposed || isOutboundSyncBlocked) return false;
    if (cloudReadinessState == CloudReadinessState.spaceUnbound) return false;
    final t = _transport;
    if (t == null) {
      if (_space.transportKind == SyncTransportKind.none ||
          _space.transportKind == SyncTransportKind.lan ||
          _space.transportKind == SyncTransportKind.webdav ||
          (_space.transportKind == SyncTransportKind.cloud &&
              canFallbackToLanFromCloud)) {
        final savedHost = (_savedTransportMeta['lanHost'] as String?)?.trim();
        final savedPort = (_savedTransportMeta['lanPort'] as num?)?.toInt();
        final savedCandidates = CoupleSpaceStore._extractSavedLanCandidateHosts(
          _savedTransportMeta,
        );
        return autoConnectLanAfterPairing(
          peerHost: savedHost,
          peerPort: savedPort,
          candidateHosts: savedCandidates,
          isTemporaryFallback:
              _space.transportKind == SyncTransportKind.cloud,
        );
      }
      return false;
    }
    if (t is WebDavSyncTransport) {
      return autoConnectLanAfterPairing(
        peerHost: (_savedTransportMeta['lanHost'] as String?)?.trim(),
        peerPort: (_savedTransportMeta['lanPort'] as num?)?.toInt(),
        candidateHosts: CoupleSpaceStore._extractSavedLanCandidateHosts(_savedTransportMeta),
        isTemporaryFallback: false,
      );
    }
    if (t is CloudSyncTransport) {
      if (canFallbackToLanFromCloud) {
        final savedHost = (_savedTransportMeta['lanHost'] as String?)?.trim();
        final savedPort = (_savedTransportMeta['lanPort'] as num?)?.toInt();
        final savedCandidates = CoupleSpaceStore._extractSavedLanCandidateHosts(
          _savedTransportMeta,
        );
        return autoConnectLanAfterPairing(
          peerHost: savedHost,
          peerPort: savedPort,
          candidateHosts: savedCandidates,
          isTemporaryFallback: true,
        );
      }
      return t.isAuthenticated && t.connectionState.isReadyForTransfer;
    }
    if (t is LanRealtimeTransport && !t.hasConnectedPeer) {
      final spaceId = _space.spaceId;
      if (t.isServerRunning) {
        await t.refreshDiscoveredPeers(triggerRescan: true);
        if (_disposed ||
            !isPaired ||
            isCurrentDeviceRevoked ||
            _space.spaceId != spaceId ||
            !identical(_transport, t)) {
          return false;
        }
        if (t.hasConnectedPeer || t.isServerRunning) return true;
      }
      return autoConnectLanAfterPairing(
        peerHost: (_savedTransportMeta['lanHost'] as String?)?.trim(),
        peerPort: (_savedTransportMeta['lanPort'] as num?)?.toInt(),
        candidateHosts: CoupleSpaceStore._extractSavedLanCandidateHosts(_savedTransportMeta),
        existingTransport: t,
        isTemporaryFallback: _isTemporaryLanFallback
            ? true
            : (_space.transportKind == SyncTransportKind.cloud ? true : null),
      );
    }
    return t.connectionState.isReadyForTransfer;
  }

  static int _systemNowMs() => DateTime.now().millisecondsSinceEpoch;

  void _notifyStoreChanged() => notifyListeners();
}
