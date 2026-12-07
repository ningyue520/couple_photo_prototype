import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/couple_space_model.dart';
import '../../models/text_highlight_span.dart';
import 'couple_sync_merge_engine.dart';
import 'couple_sync_protocol.dart';

/// 本地照片隔离层解析回调（由 [CoupleLibraryBridge] 注入，确保出站日记/高亮严格按本地真实隔离层 Fail-Closed）。
typedef PhotoLayerResolver =
    ({String albumId, SpaceIsolationLayer layer, bool isDeliverable})?
    Function(String photoId);

/// 火漆扫码配对一次性邀请载荷（默认 10 分钟过期，仅线下扫码或私密渠道交换）。
@immutable
class WaxPairingInvite {
  const WaxPairingInvite({
    required this.spaceId,
    required this.spaceName,
    required this.inviterMemberId,
    required this.inviterDisplayName,
    required this.inviterDeviceId,
    required this.inviterDeviceName,
    required this.inviterFormFactor,
    required this.inviterPublicKeyB64,
    required this.sharedSpaceKeyMaterial,
    required this.createdAtMs,
    required this.expiresAtMs,
    required this.challengeCode,
    this.lanHost = '',
    this.lanPort = 0,
  });

  static const int defaultTtlMs = 10 * 60 * 1000;
  static const String qrSchemePrefix = 'withyou://pair?v=1&d=';

  final String spaceId;
  final String spaceName;
  final String inviterMemberId;
  final String inviterDisplayName;
  final String inviterDeviceId;
  final String inviterDeviceName;
  final DeviceFormFactor inviterFormFactor;
  final String inviterPublicKeyB64;
  final String sharedSpaceKeyMaterial;
  final int createdAtMs;
  final int expiresAtMs;
  final String challengeCode;
  final String lanHost;
  final int lanPort;

  bool isExpiredAt(int nowMs) => nowMs >= expiresAtMs;
  bool get hasLanEndpoint => lanHost.trim().isNotEmpty && lanPort >= 1024;

  WaxPairingInvite copyWith({String? lanHost, int? lanPort}) {
    return WaxPairingInvite(
      spaceId: spaceId,
      spaceName: spaceName,
      inviterMemberId: inviterMemberId,
      inviterDisplayName: inviterDisplayName,
      inviterDeviceId: inviterDeviceId,
      inviterDeviceName: inviterDeviceName,
      inviterFormFactor: inviterFormFactor,
      inviterPublicKeyB64: inviterPublicKeyB64,
      sharedSpaceKeyMaterial: sharedSpaceKeyMaterial,
      createdAtMs: createdAtMs,
      expiresAtMs: expiresAtMs,
      challengeCode: challengeCode,
      lanHost: lanHost ?? this.lanHost,
      lanPort: lanPort ?? this.lanPort,
    );
  }

  /// 生成用于真实 ISO/IEC 18004 QR Code 展示的紧凑短载荷（`withyou://pair?v=1&d=...`）。
  String toCompactQrString() {
    final compact = <String, Object?>{
      's': spaceId,
      'n': spaceName,
      'm': inviterMemberId,
      'u': inviterDisplayName,
      'd': inviterDeviceId,
      'dn': inviterDeviceName,
      'f': inviterFormFactor.storageValue,
      'p': inviterPublicKeyB64,
      'k': sharedSpaceKeyMaterial,
      'c': createdAtMs,
      'e': expiresAtMs,
      'ch': challengeCode,
      if (lanHost.trim().isNotEmpty) 'h': lanHost.trim(),
      if (lanPort >= 1024) 'pt': lanPort,
    };
    final encoded = base64Url
        .encode(utf8.encode(jsonEncode(compact)))
        .replaceAll('=', '');
    return '$qrSchemePrefix$encoded';
  }

  /// 兼容解析紧凑 QR URI（`withyou://pair?v=1&d=...`）与标准 JSON 载荷。
  static WaxPairingInvite? tryParseQrOrJson(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      if (trimmed.startsWith('withyou://pair')) {
        final uri = Uri.tryParse(trimmed);
        final data = uri?.queryParameters['d']?.trim() ?? '';
        if (data.isEmpty) return null;
        final padded = base64Url.normalize(data);
        final decoded = jsonDecode(utf8.decode(base64Url.decode(padded)));
        if (decoded is! Map) return null;
        final m = Map<String, dynamic>.from(decoded);
        final created = (m['c'] as num?)?.toInt() ?? 0;
        final invite = WaxPairingInvite(
          spaceId: (m['s'] as String?)?.trim() ?? '',
          spaceName: (m['n'] as String?)?.trim() ?? '我们的记忆空间',
          inviterMemberId: (m['m'] as String?)?.trim() ?? '',
          inviterDisplayName: (m['u'] as String?)?.trim() ?? '我',
          inviterDeviceId: (m['d'] as String?)?.trim() ?? '',
          inviterDeviceName: (m['dn'] as String?)?.trim() ?? 'Ta 的设备',
          inviterFormFactor: DeviceFormFactor.fromStorage(m['f'] as String?),
          inviterPublicKeyB64: (m['p'] as String?)?.trim() ?? '',
          sharedSpaceKeyMaterial: (m['k'] as String?)?.trim() ?? '',
          createdAtMs: created,
          expiresAtMs:
              (m['e'] as num?)?.toInt() ?? (created + defaultTtlMs),
          challengeCode: (m['ch'] as String?)?.trim() ?? '',
          lanHost: (m['h'] as String?)?.trim() ?? '',
          lanPort: (m['pt'] as num?)?.toInt() ?? 0,
        );
        if (invite.spaceId.isEmpty ||
            invite.inviterMemberId.isEmpty ||
            invite.sharedSpaceKeyMaterial.isEmpty) {
          return null;
        }
        return invite;
      }
      if (trimmed.startsWith('{')) {
        final decoded = jsonDecode(trimmed);
        if (decoded is! Map) return null;
        final invite = WaxPairingInvite.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        if (invite.spaceId.isEmpty ||
            invite.inviterMemberId.isEmpty ||
            invite.sharedSpaceKeyMaterial.isEmpty) {
          return null;
        }
        return invite;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'spaceId': spaceId,
    'spaceName': spaceName,
    'inviterMemberId': inviterMemberId,
    'inviterDisplayName': inviterDisplayName,
    'inviterDeviceId': inviterDeviceId,
    'inviterDeviceName': inviterDeviceName,
    'inviterFormFactor': inviterFormFactor.storageValue,
    'inviterPublicKeyB64': inviterPublicKeyB64,
    'sharedSpaceKeyMaterial': sharedSpaceKeyMaterial,
    'createdAtMs': createdAtMs,
    'expiresAtMs': expiresAtMs,
    'challengeCode': challengeCode,
    if (lanHost.trim().isNotEmpty) 'lanHost': lanHost.trim(),
    if (lanPort >= 1024) 'lanPort': lanPort,
  };

  factory WaxPairingInvite.fromJson(Map<String, dynamic> json) {
    final created = (json['createdAtMs'] as num?)?.toInt() ?? 0;
    return WaxPairingInvite(
      spaceId: (json['spaceId'] as String?)?.trim() ?? '',
      spaceName: (json['spaceName'] as String?)?.trim() ?? '我们的记忆空间',
      inviterMemberId: (json['inviterMemberId'] as String?)?.trim() ?? '',
      inviterDisplayName: (json['inviterDisplayName'] as String?)?.trim() ?? '我',
      inviterDeviceId: (json['inviterDeviceId'] as String?)?.trim() ?? '',
      inviterDeviceName:
          (json['inviterDeviceName'] as String?)?.trim() ?? '我的手机',
      inviterFormFactor: DeviceFormFactor.fromStorage(
        json['inviterFormFactor'] as String?,
      ),
      inviterPublicKeyB64:
          (json['inviterPublicKeyB64'] as String?)?.trim() ?? '',
      sharedSpaceKeyMaterial:
          (json['sharedSpaceKeyMaterial'] as String?)?.trim() ?? '',
      createdAtMs: created,
      expiresAtMs:
          (json['expiresAtMs'] as num?)?.toInt() ?? (created + defaultTtlMs),
      challengeCode: (json['challengeCode'] as String?)?.trim() ?? '',
      lanHost: (json['lanHost'] as String?)?.trim() ?? '',
      lanPort: (json['lanPort'] as num?)?.toInt() ?? 0,
    );
  }
}

/// V11.1 伴侣真实双向握手回执码：加入方扫码后发给发起方（同 Wi-Fi LAN 自动推送或异地扫码/粘贴），
/// 携带真实 `partnerMemberId`、`partnerDeviceId` 与 `partnerPublicKeyB64`，确保双机安全纹章 100% 一致。
@immutable
class PartnerPairingReceipt {
  const PartnerPairingReceipt({
    required this.spaceId,
    required this.partnerMemberId,
    required this.partnerDisplayName,
    required this.partnerDeviceId,
    required this.partnerDeviceName,
    required this.partnerFormFactor,
    required this.partnerPublicKeyB64,
    required this.createdAtMs,
    this.challengeCode = '',
    this.ackMac = '',
    this.lanHost = '',
    this.lanPort = 0,
  });

  static const String qrSchemePrefix = 'withyou://ack?v=1&d=';

  final String spaceId;
  final String partnerMemberId;
  final String partnerDisplayName;
  final String partnerDeviceId;
  final String partnerDeviceName;
  final DeviceFormFactor partnerFormFactor;
  final String partnerPublicKeyB64;
  final int createdAtMs;
  final String challengeCode;
  final String ackMac;
  final String lanHost;
  final int lanPort;

  String toCompactQrString() {
    final compact = <String, Object?>{
      's': spaceId,
      'm': partnerMemberId,
      'u': partnerDisplayName,
      'd': partnerDeviceId,
      'dn': partnerDeviceName,
      'f': partnerFormFactor.storageValue,
      'p': partnerPublicKeyB64,
      'c': createdAtMs,
      if (challengeCode.isNotEmpty) 'ch': challengeCode,
      if (ackMac.isNotEmpty) 'mac': ackMac,
      if (lanHost.trim().isNotEmpty) 'h': lanHost.trim(),
      if (lanPort >= 1024) 'pt': lanPort,
    };
    final encoded = base64Url
        .encode(utf8.encode(jsonEncode(compact)))
        .replaceAll('=', '');
    return '$qrSchemePrefix$encoded';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'spaceId': spaceId,
    'partnerMemberId': partnerMemberId,
    'partnerDisplayName': partnerDisplayName,
    'partnerDeviceId': partnerDeviceId,
    'partnerDeviceName': partnerDeviceName,
    'partnerFormFactor': partnerFormFactor.storageValue,
    'partnerPublicKeyB64': partnerPublicKeyB64,
    'createdAtMs': createdAtMs,
    if (challengeCode.isNotEmpty) 'challengeCode': challengeCode,
    if (ackMac.isNotEmpty) 'ackMac': ackMac,
    if (lanHost.trim().isNotEmpty) 'lanHost': lanHost.trim(),
    if (lanPort >= 1024) 'lanPort': lanPort,
  };

  factory PartnerPairingReceipt.fromJson(Map<String, dynamic> json) {
    return PartnerPairingReceipt(
      spaceId: (json['spaceId'] as String?)?.trim() ?? '',
      partnerMemberId: (json['partnerMemberId'] as String?)?.trim() ?? '',
      partnerDisplayName:
          (json['partnerDisplayName'] as String?)?.trim() ?? 'Ta',
      partnerDeviceId: (json['partnerDeviceId'] as String?)?.trim() ?? '',
      partnerDeviceName:
          (json['partnerDeviceName'] as String?)?.trim() ?? 'Ta 的设备',
      partnerFormFactor: DeviceFormFactor.fromStorage(
        json['partnerFormFactor'] as String?,
      ),
      partnerPublicKeyB64:
          (json['partnerPublicKeyB64'] as String?)?.trim() ?? '',
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      challengeCode: (json['challengeCode'] as String?)?.trim() ?? '',
      ackMac: (json['ackMac'] as String?)?.trim() ?? '',
      lanHost: (json['lanHost'] as String?)?.trim() ?? '',
      lanPort: (json['lanPort'] as num?)?.toInt() ?? 0,
    );
  }

  static PartnerPairingReceipt? tryParseQrOrJson(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      if (trimmed.startsWith('withyou://ack')) {
        final uri = Uri.tryParse(trimmed);
        final data = uri?.queryParameters['d']?.trim() ?? '';
        if (data.isEmpty) return null;
        final decoded = jsonDecode(
          utf8.decode(base64Url.decode(base64Url.normalize(data))),
        );
        if (decoded is! Map) return null;
        final m = Map<String, dynamic>.from(decoded);
        final receipt = PartnerPairingReceipt(
          spaceId: (m['s'] as String?)?.trim() ?? '',
          partnerMemberId: (m['m'] as String?)?.trim() ?? '',
          partnerDisplayName: (m['u'] as String?)?.trim() ?? 'Ta',
          partnerDeviceId: (m['d'] as String?)?.trim() ?? '',
          partnerDeviceName: (m['dn'] as String?)?.trim() ?? 'Ta 的设备',
          partnerFormFactor: DeviceFormFactor.fromStorage(m['f'] as String?),
          partnerPublicKeyB64: (m['p'] as String?)?.trim() ?? '',
          createdAtMs: (m['c'] as num?)?.toInt() ?? 0,
          challengeCode: (m['ch'] as String?)?.trim() ?? '',
          ackMac: (m['mac'] as String?)?.trim() ?? '',
          lanHost: (m['h'] as String?)?.trim() ?? '',
          lanPort: (m['pt'] as num?)?.toInt() ?? 0,
        );
        if (receipt.spaceId.isEmpty ||
            receipt.partnerMemberId.isEmpty ||
            receipt.partnerPublicKeyB64.isEmpty) {
          return null;
        }
        return receipt;
      }
      if (trimmed.startsWith('{')) {
        final decoded = jsonDecode(trimmed);
        if (decoded is! Map) return null;
        final receipt = PartnerPairingReceipt.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        if (receipt.spaceId.isEmpty ||
            receipt.partnerMemberId.isEmpty ||
            receipt.partnerPublicKeyB64.isEmpty) {
          return null;
        }
        return receipt;
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}

/// V11.2 同一成员多设备真实授权二维码载荷（一次性 authNonce、默认 5 分钟 TTL、空间级主公钥对齐 4 枚安全纹章）。
@immutable
class SameAccountDeviceAuthPayload {
  const SameAccountDeviceAuthPayload({
    required this.spaceId,
    required this.spaceName,
    required this.memberId,
    required this.displayName,
    required this.sharedSpaceKeyMaterial,
    required this.createdAtMs,
    required this.expiresAtMs,
    this.authNonce = '',
    this.maxUses = 1,
    this.memberPrimaryPublicKeyB64 = '',
    this.partnerMemberId = '',
    this.partnerDisplayName = '',
    this.partnerPublicKeyB64 = '',
    this.lanHost = '',
    this.lanPort = 0,
  });

  static const int defaultTtlMs = 5 * 60 * 1000;
  static const String qrSchemePrefix = 'withyou://dev?v=1&d=';

  final String spaceId;
  final String spaceName;
  final String memberId;
  final String displayName;
  final String sharedSpaceKeyMaterial;
  final int createdAtMs;
  final int expiresAtMs;
  final String authNonce;
  final int maxUses;
  final String memberPrimaryPublicKeyB64;
  final String partnerMemberId;
  final String partnerDisplayName;
  final String partnerPublicKeyB64;
  final String lanHost;
  final int lanPort;

  bool isExpiredAt(int nowMs) => nowMs >= expiresAtMs;

  String toCompactQrString() {
    final compact = <String, Object?>{
      's': spaceId,
      'n': spaceName,
      'm': memberId,
      'u': displayName,
      'k': sharedSpaceKeyMaterial,
      'c': createdAtMs,
      'e': expiresAtMs,
      if (authNonce.isNotEmpty) 'no': authNonce,
      if (maxUses != 1) 'mu': maxUses,
      if (memberPrimaryPublicKeyB64.isNotEmpty) 'mp': memberPrimaryPublicKeyB64,
      if (partnerMemberId.isNotEmpty) 'pm': partnerMemberId,
      if (partnerDisplayName.isNotEmpty) 'pu': partnerDisplayName,
      if (partnerPublicKeyB64.isNotEmpty) 'pp': partnerPublicKeyB64,
      if (lanHost.trim().isNotEmpty) 'h': lanHost.trim(),
      if (lanPort >= 1024) 'pt': lanPort,
    };
    final encoded = base64Url
        .encode(utf8.encode(jsonEncode(compact)))
        .replaceAll('=', '');
    return '$qrSchemePrefix$encoded';
  }

  static SameAccountDeviceAuthPayload? tryParseQr(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.startsWith('withyou://dev')) return null;
    try {
      final uri = Uri.tryParse(trimmed);
      final data = uri?.queryParameters['d']?.trim() ?? '';
      if (data.isEmpty) return null;
      final decoded = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(data))),
      );
      if (decoded is! Map) return null;
      final m = Map<String, dynamic>.from(decoded);
      final created = (m['c'] as num?)?.toInt() ?? 0;
      final payload = SameAccountDeviceAuthPayload(
        spaceId: (m['s'] as String?)?.trim() ?? '',
        spaceName: (m['n'] as String?)?.trim() ?? '我们的记忆空间',
        memberId: (m['m'] as String?)?.trim() ?? '',
        displayName: (m['u'] as String?)?.trim() ?? '我',
        sharedSpaceKeyMaterial: (m['k'] as String?)?.trim() ?? '',
        createdAtMs: created,
        expiresAtMs: (m['e'] as num?)?.toInt() ?? (created + defaultTtlMs),
        authNonce: (m['no'] as String?)?.trim() ?? '',
        maxUses: (m['mu'] as num?)?.toInt() ?? 1,
        memberPrimaryPublicKeyB64: (m['mp'] as String?)?.trim() ?? '',
        partnerMemberId: (m['pm'] as String?)?.trim() ?? '',
        partnerDisplayName: (m['pu'] as String?)?.trim() ?? '',
        partnerPublicKeyB64: (m['pp'] as String?)?.trim() ?? '',
        lanHost: (m['h'] as String?)?.trim() ?? '',
        lanPort: (m['pt'] as num?)?.toInt() ?? 0,
      );
      if (payload.spaceId.isEmpty ||
          payload.memberId.isEmpty ||
          payload.sharedSpaceKeyMaterial.isEmpty) {
        return null;
      }
      return payload;
    } catch (_) {
      return null;
    }
  }
}

/// 单次同步周期执行摘要。
@immutable
class CoupleSyncRunSummary {
  const CoupleSyncRunSummary({
    required this.executed,
    this.pushedOpCount = 0,
    this.pulledEnvelopeCount = 0,
    this.appliedRemoteOpCount = 0,
    this.blockedSecurityOpCount = 0,
    this.skippedReason,
    this.errorMessage,
  });

  final bool executed;
  final int pushedOpCount;
  final int pulledEnvelopeCount;
  final int appliedRemoteOpCount;
  final int blockedSecurityOpCount;
  final String? skippedReason;
  final String? errorMessage;
}

/// 远端同步操作合入本地合并引擎后的观察回调（供 `CoupleLibraryBridge` 增量回放）。
typedef RemoteOpsAppliedCallback = void Function(List<SyncOp> appliedOps);

/// 伴侣单方面解绑并完成本机优雅收口后的观察回调（供 `CoupleLibraryBridge` 将共管相册温和转为本地纪念册）。
typedef PartnerUnboundCallback = void Function(PartnerUnboundNotice notice);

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
    int Function()? nowMsProvider,
    bool? allowPureMemoryCryptoFallback,
    this.enableDiskPersistence = false,
  }) : _syncChannel = syncChannel ?? defaultSyncChannel,
       _mergeEngine = mergeEngine ?? CoupleSyncMergeEngine(),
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
  /// 按传输通道隔离的拉取游标（彻底杜绝 Cloud 整型游标污染 WebDAV 时间戳游标）。
  final Map<String, String> _lastPullCursorsByTransport = <String, String>{};
  String? _lastPullCursor;
  String? _attentionReason;
  bool _nativeChannelAvailable = false;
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
  int _activitiesRevision = 0;
  int _cachedActivitiesRevision = -1;
  List<CoupleActivityEvent> _cachedAggregatedActivities =
      const <CoupleActivityEvent>[];

  /// 桥接层（CoupleLibraryBridge）隔离层与隐藏态持久化挂钩。
  Map<String, dynamic> Function()? _bridgeStateExporter;
  void Function(Map<String, dynamic> state)? _bridgeStateImporter;
  Map<String, dynamic>? _pendingImportedBridgeState;
  PhotoLayerResolver? _photoLayerResolver;

  /// 未经端到端验签的远端解绑信号（仅暂停同步并提示核实，绝不静默销毁主密钥）。
  RemoteUnbindSignal? _unverifiedRemoteUnbindSignal;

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

  /// 因重放授权码或越权接入被拉黑的设备 ID，拦截其后续全部业务 SyncOp。
  final Set<String> _blockedReplayDeviceIds = <String>{};

  /// 记录刚因 TTL 超时自动清理的待配对空间 ID，便于超时回执返回精确 `inviteExpired`。
  final Set<String> _expiredPendingSpaceIds = <String>{};

  /// 加入方接受邀请时暂存的 challengeCode，供无参 `buildPartnerPairingReceipt()` 默认回填。
  String _lastAcceptedChallengeCode = '';

  /// 内存态当前待配对邀请（供 Hub 页重进时无需重新建邀即可恢复 Step 2 二维码）。
  WaxPairingInvite? _activePendingInvite;

  static const int _consumedRetentionMs = 24 * 60 * 60 * 1000;

  bool get isLoaded => _isLoaded;
  bool get loadFailed => _loadFailed;
  bool get isStorageFrozen => _storageFrozen;
  RemoteUnbindSignal? get unverifiedRemoteUnbindSignal =>
      _unverifiedRemoteUnbindSignal;
  bool get hasActiveSpaceKey =>
      _hasActiveSpaceKey || _spaceKeyMaterial.isNotEmpty;

  /// 只读时钟入口，供 UI 与测试在注入自定义时钟时与 store 保持一致时间基准。
  int currentNowMs() => _nowMsProvider();

  /// 注册桥接层（CoupleLibraryBridge）隔离层与仅我隐藏状态持久化钩子。
  /// 若冷启动 `load()` 先于注册完成，会立即把已载入的快照灌给桥接层恢复隔离边界。
  void registerBridgeStateHooks({
    required Map<String, dynamic> Function() exporter,
    required void Function(Map<String, dynamic> state) importer,
  }) {
    _bridgeStateExporter = exporter;
    _bridgeStateImporter = importer;
    final pending = _pendingImportedBridgeState;
    if (pending != null) {
      _pendingImportedBridgeState = null;
      importer(pending);
    }
  }

  /// 解除已注册的桥接层持久化钩子（供 `CoupleLibraryBridge.dispose` 调用）。
  void unregisterBridgeStateHooks({
    Map<String, dynamic> Function()? exporter,
    void Function(Map<String, dynamic> state)? importer,
  }) {
    if (exporter == null || _bridgeStateExporter == exporter) {
      _bridgeStateExporter = null;
    }
    if (importer == null || _bridgeStateImporter == importer) {
      _bridgeStateImporter = null;
    }
  }

  /// 注册本地照片隔离层解析器（由 `CoupleLibraryBridge` 绑定，杜绝 `photo == null` 时误回落 `shared` 越权外发）。
  void registerPhotoLayerResolver(PhotoLayerResolver? resolver) {
    _photoLayerResolver = resolver;
  }

  /// 解除本地照片隔离层解析器（使用值相等比对，避免 Dart 实例方法 tear-off `identical` 恒假陷阱）。
  void unregisterPhotoLayerResolver(PhotoLayerResolver? resolver) {
    if (resolver == null || _photoLayerResolver == resolver) {
      _photoLayerResolver = null;
    }
  }

  /// 供前端（如看图页背面）判断指定照片当前是否处于可向伴侣同步的公开 `shared` 层。
  ///
  /// - 若所属相册为 `personal` 私享或未揭晓 `surpriseDraft` 惊喜盲盒，严格返回 `false`；
  /// - 若已挂载 `CoupleLibraryBridge` 但无法在本地图库或同步引擎定位到该公开照片，按 Fail-Closed 返回 `false`。
  bool isPhotoDeliverableToPartner({
    required String photoId,
    String? albumId,
  }) {
    final resolved = _resolveDiaryOutboundContext(
      photoId: photoId,
      explicitAlbumId: albumId,
      requireExistingOrKnownWhenUnbound: false,
    );
    if (resolved.layer != SpaceIsolationLayer.shared) return false;
    if (resolved.albumId.isNotEmpty) {
      final albumMeta = _mergeEngine.albums[resolved.albumId];
      if (albumMeta != null &&
          (albumMeta.layer == SpaceIsolationLayer.personal ||
              albumMeta.isSealedSurprise)) {
        return false;
      }
    }
    return true;
  }

  ({String albumId, SpaceIsolationLayer layer}) _resolveDiaryOutboundContext({
    required String photoId,
    String? explicitAlbumId,
    SpaceIsolationLayer? layerOverride,
    String? entryId,
    required bool requireExistingOrKnownWhenUnbound,
  }) {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final localMeta =
        _photoLayerResolver?.call(canonical) ??
        (photoId.trim() != canonical
            ? _photoLayerResolver?.call(photoId.trim())
            : null);

    final cleanExplicitAlbum = explicitAlbumId?.trim() ?? '';
    final resolvedAlbumId = cleanExplicitAlbum.isNotEmpty
        ? cleanExplicitAlbum
        : (localMeta != null && localMeta.albumId.isNotEmpty
              ? localMeta.albumId
              : (photo?.albumId ?? ''));
    final albumMeta = resolvedAlbumId.isNotEmpty
        ? _mergeEngine.albums[resolvedAlbumId]
        : null;
    final cleanEntryId = entryId?.trim() ?? '';
    final existingDiary = cleanEntryId.isNotEmpty
        ? _mergeEngine.diaryEntryById(cleanEntryId)
        : null;
    final recordedDiaryLayer = cleanEntryId.isNotEmpty
        ? _mergeEngine.diaryLayerById(cleanEntryId)
        : null;

    if (layerOverride == SpaceIsolationLayer.personal ||
        localMeta?.layer == SpaceIsolationLayer.personal ||
        photo?.layer == SpaceIsolationLayer.personal ||
        albumMeta?.layer == SpaceIsolationLayer.personal ||
        recordedDiaryLayer == SpaceIsolationLayer.personal) {
      return (albumId: resolvedAlbumId, layer: SpaceIsolationLayer.personal);
    }
    if (layerOverride == SpaceIsolationLayer.surpriseDraft ||
        localMeta?.layer == SpaceIsolationLayer.surpriseDraft ||
        photo?.layer == SpaceIsolationLayer.surpriseDraft ||
        (albumMeta != null && albumMeta.isSealedSurprise) ||
        recordedDiaryLayer == SpaceIsolationLayer.surpriseDraft) {
      return (
        albumId: resolvedAlbumId,
        layer: SpaceIsolationLayer.surpriseDraft,
      );
    }
    if (localMeta != null && !localMeta.isDeliverable) {
      return (albumId: resolvedAlbumId, layer: SpaceIsolationLayer.personal);
    }

    if (photo == null && localMeta == null) {
      // 真机已绑定桥接层却无法定位该公开照片时，严格 Fail-Closed 为 personal，绝不默认回落 shared 外发！
      if (_photoLayerResolver != null) {
        return (albumId: resolvedAlbumId, layer: SpaceIsolationLayer.personal);
      }
      // 纯 Store 无桥接环境：高亮更新若目标日记与照片均不存在，同样 Fail-Closed 防盲发
      if (requireExistingOrKnownWhenUnbound && existingDiary == null) {
        return (albumId: resolvedAlbumId, layer: SpaceIsolationLayer.personal);
      }
    }

    return (albumId: resolvedAlbumId, layer: SpaceIsolationLayer.shared);
  }

  /// 主动请求触发一次防抖持久化（供桥接层更新隔离层/隐藏集合后使用）。
  void requestPersist() {
    _schedulePersist();
  }

  /// 备份导出/恢复前进入排他存储冻结：取消防抖写盘，阻断冻结期间落盘竞态。
  Future<void> beginExclusiveStorageFreeze() async {
    _storageFrozen = true;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
  }

  /// 解除存储冻结；若冻结期间积累了状态变更且加载健康，自动补排一次写盘。
  void endExclusiveStorageFreeze() {
    if (!_storageFrozen) return;
    _storageFrozen = false;
    if (_pendingPersistWhileFrozen && !_disposed && !_loadFailed) {
      _pendingPersistWhileFrozen = false;
      _schedulePersist();
    }
  }

  /// 离线整库恢复后重置双人同步仓库内存状态并重新从磁盘装载（单人/已配对均安全）。
  Future<bool> resetForBackupRestore() async {
    _storageFrozen = false;
    _pendingPersistWhileFrozen = false;
    _loadFailed = false;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    await disconnectTransport(disposeTransport: true);
    _mergeEngine.reset();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _pendingOutboundOps.clear();
    _rawActivities.clear();
    _activitiesRevision++;
    _localUnboundSpaceHashes.clear();
    _consumedInviteHashes.clear();
    _consumedDeviceAuthNonces.clear();
    _consumedDeviceAuthNonceOwners.clear();
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _expiredPendingSpaceIds.clear();
    _savedTransportMeta = const <String, dynamic>{};
    _pendingImportedBridgeState = null;
    _unverifiedRemoteUnbindSignal = null;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _latestCheckpoint = null;
    _coViewState = null;
    _discoveredPeers = const <SyncPeerPresence>[];
    _attentionReason = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    final meOnly = _space.me;
    if (meOnly != null) {
      _space = _space.copyWith(
        spaceId: 'solo_$_myMemberId',
        members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
        pairingState: CouplePairingState.solo,
        spaceKeyId: '',
        spaceKeyFingerprint: '',
        safetyEmblems: const <SafetySealEmblem>[],
        safetyVerified: false,
        syncStatus: CoupleSyncStatus.soloOffline,
        transportKind: SyncTransportKind.none,
        clearUnboundAtMs: true,
        clearPartnerUnboundNotice: true,
        clearExclusiveBindingLock: true,
        clearPendingInviteMeta: true,
      );
    }
    return load();
  }
  WaxPairingInvite? get activePendingInvite {
    _expireStalePendingPairingIfNeeded(notify: false);
    final inv = _activePendingInvite;
    if (inv == null) return null;
    if (inv.isExpiredAt(_nowMsProvider())) {
      _activePendingInvite = null;
      return null;
    }
    return inv;
  }

  PendingPairingInviteMeta? get pendingInviteMeta {
    _expireStalePendingPairingIfNeeded(notify: false);
    return _space.pendingInviteMeta;
  }

  ExclusiveBindingLock? get exclusiveBindingLock => _space.exclusiveBindingLock;
  Map<String, int> get consumedInviteHashes =>
      Map<String, int>.unmodifiable(_consumedInviteHashes);
  Map<String, int> get consumedDeviceAuthNonces =>
      Map<String, int>.unmodifiable(_consumedDeviceAuthNonces);
  Map<String, dynamic> get savedTransportMeta =>
      Map<String, dynamic>.unmodifiable(_savedTransportMeta);

  /// 平板/折叠屏出厂默认设备名自愈迁移：
  /// 若本机设备名仍为默认 `'我的手机'` / `'我的设备'` 等且与当前真实运行形态不符，自动修正并升级至 v11.2.0；
  /// 绝不覆盖用户手动自定义过的设备名。
  Future<bool> normalizeLocalDeviceFormFactor({
    required DeviceFormFactor actualFormFactor,
  }) async {
    final me = _space.me;
    if (me == null) return false;
    final current = me.findDevice(_myDeviceId);
    if (current == null) return false;
    const factoryDefaultNames = <String>{
      '我的手机',
      '我的设备',
      '我的平板',
      '我的折叠屏',
      '我的桌面端',
    };
    final trimmedName = current.deviceName.trim();
    final isFactoryDefault =
        trimmedName.isEmpty || factoryDefaultNames.contains(trimmedName);
    final nextName = isFactoryDefault
        ? switch (actualFormFactor) {
            DeviceFormFactor.tablet => '我的平板',
            DeviceFormFactor.foldable => '我的折叠屏',
            DeviceFormFactor.desktop => '我的桌面端',
            _ => '我的手机',
          }
        : current.deviceName;
    final changed =
        current.formFactor != actualFormFactor ||
        current.deviceName != nextName ||
        current.appVersion != '11.2.0';
    if (!changed) return false;
    final updatedDevice = current.copyWith(
      formFactor: actualFormFactor,
      deviceName: nextName,
      appVersion: '11.2.0',
    );
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == me.memberId
              ? m.copyWith(
                  devices: m.devices
                      .map((d) => d.deviceId == _myDeviceId ? updatedDevice : d)
                      .toList(growable: false),
                )
              : m,
        )
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);
    _notify();
    return true;
  }

  /// 记录非敏感同步通道元配置（如 LAN 对端地址、WebDAV 端点/用户名、Cloud 地址；绝不含密码或主密钥）。
  void rememberTransportMeta(Map<String, dynamic> meta) {
    final sanitized = <String, dynamic>{};
    for (final entry in meta.entries) {
      final key = entry.key.toLowerCase();
      if (key.contains('password') ||
          key.contains('secret') ||
          key.contains('token') ||
          key.contains('keymaterial')) {
        continue;
      }
      sanitized[entry.key] = entry.value;
    }
    _savedTransportMeta = Map<String, dynamic>.unmodifiable(sanitized);
    _schedulePersist();
  }

  /// 更新本机成员显示昵称（供单/双人档案与配对仪式双向同步）。
  void updateMyDisplayName(String displayName) {
    final clean = displayName.trim();
    if (clean.isEmpty) return;
    SyncSecurityGuard.assertSafeText(clean, fieldPath: 'displayName');
    final me = _space.me;
    if (me == null || me.displayName == clean) return;
    final updatedMembers = _space.members
        .map((m) => m.memberId == me.memberId ? m.copyWith(displayName: clean) : m)
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);
    _notify();
  }

  /// 更新伴侣在本地展示的昵称备注（仅在已配对态生效）。
  void updatePartnerDisplayNameLocal(String displayName) {
    final clean = displayName.trim();
    if (clean.isEmpty || !_space.isPaired) return;
    SyncSecurityGuard.assertSafeText(clean, fieldPath: 'partnerDisplayName');
    final partner = _space.partner;
    if (partner == null || partner.displayName == clean) return;
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == partner.memberId
              ? m.copyWith(displayName: clean)
              : m,
        )
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);
    _notify();
  }

  /// 查询本机真实局域网私网 IP 与当前监听端口（绝不唤醒网络监听）。
  Future<({String host, int port, bool serverRunning})>
  queryLocalLanAddress() async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'getLocalLanAddress',
      );
      if (raw != null) {
        _nativeChannelAvailable = true;
        final host = (raw['host'] as String?)?.trim() ?? '';
        final port = (raw['port'] as num?)?.toInt() ?? 0;
        final running = (raw['serverRunning'] as bool?) ?? false;
        return (host: host, port: port, serverRunning: running);
      }
    } on MissingPluginException {
      // 无原生插件环境静默降级
    } on PlatformException {
      // 静默降级
    }
    return (host: '', port: 0, serverRunning: false);
  }

  /// 序列化非敏感双人空间状态快照（严禁包含任何空间主密钥明文或暗室路径）。
  Map<String, dynamic> exportPersistenceSnapshot() {
    final now = _nowMsProvider();
    _gcConsumedMaps(now);
    final checkpoint = _mergeEngine.createCheckpoint(
      spaceId: _space.spaceId,
      nowMs: now,
    );
    return <String, dynamic>{
      'schemaVersion': 2,
      'myMemberId': _myMemberId,
      'myDeviceId': _myDeviceId,
      'myPublicKeyB64': _myPublicKeyB64,
      'localSeq': _localSeq,
      'lastPullCursor': _lastPullCursor,
      'lastPullCursorsByTransport': Map<String, String>.from(
        _lastPullCursorsByTransport,
      ),
      'lastAcceptedChallengeCode': _lastAcceptedChallengeCode,
      'space': _space.toJson(),
      'activities': _rawActivities.map((e) => e.toJson()).toList(growable: false),
      'pendingOutboundOps': _pendingOutboundOps
          .map((e) => e.toJson())
          .toList(growable: false),
      'heldSurpriseDraftOps': <String, dynamic>{
        for (final entry in _heldSurpriseDraftOps.entries)
          entry.key: entry.value
              .map((op) => op.toJson())
              .toList(growable: false),
      },
      'personalLayerOps': _personalLayerOps
          .map((e) => e.toJson())
          .toList(growable: false),
      if (_bridgeStateExporter != null)
        'bridgeState': _bridgeStateExporter!()
      else if (_pendingImportedBridgeState != null)
        'bridgeState': _pendingImportedBridgeState,
      'localUnboundSpaceHashes': _localUnboundSpaceHashes.toList(growable: false),
      'consumedInviteHashes': Map<String, int>.from(_consumedInviteHashes),
      'consumedDeviceAuthNonces': Map<String, int>.from(
        _consumedDeviceAuthNonces,
      ),
      'consumedDeviceAuthNonceOwners': Map<String, String>.from(
        _consumedDeviceAuthNonceOwners,
      ),
      'issuedDeviceAuthNonces': Map<String, int>.from(_issuedDeviceAuthNonces),
      'blockedReplayDeviceIds': _blockedReplayDeviceIds.toList(growable: false),
      'checkpoint': checkpoint.toJson(),
      'transportMeta': _savedTransportMeta,
    };
  }

  /// 从持久化快照恢复内存状态（若已配对将随后从原生 Keystore 恢复主密钥）。
  ///
  /// V11.2 排他锁红线：当前处于 `paired` 态时严禁导入其他 `spaceId` 的快照覆盖现役绑定；
  /// 亦严禁通过旧快照复活已记入本地墓碑的解绑空间。
  void importPersistenceSnapshot(Map<String, dynamic> data) {
    final now = _nowMsProvider();
    _expireStalePendingPairingIfNeeded(notify: false);
    final rawSpacePreview = data['space'];
    final incomingSpace = rawSpacePreview is Map
        ? CoupleSpace.fromJson(Map<String, dynamic>.from(rawSpacePreview))
        : null;

    // 先聚合快照自带墓碑，防止自相矛盾的快照将已解绑空间重新复活。
    final incomingUnboundHashes = <String>{..._localUnboundSpaceHashes};
    final previewHashes = data['localUnboundSpaceHashes'];
    if (previewHashes is List) {
      incomingUnboundHashes.addAll(
        previewHashes.whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty),
      );
    }

    if (_space.isPaired && incomingSpace != null) {
      final incomingSpaceId = incomingSpace.spaceId.trim();
      final currentPartner = _space.partner;
      final incomingPartner = incomingSpace.partner;
      final spaceChanged =
          incomingSpaceId.isNotEmpty && incomingSpaceId != _space.spaceId;
      final downgradedFromPaired = !incomingSpace.isPaired;
      final partnerTampered =
          currentPartner != null &&
          (incomingPartner == null ||
              incomingPartner.memberId != currentPartner.memberId ||
              (currentPartner.identityPublicKeyB64.isNotEmpty &&
                  incomingPartner.identityPublicKeyB64.isNotEmpty &&
                  incomingPartner.identityPublicKeyB64 !=
                      currentPartner.identityPublicKeyB64));
      if (spaceChanged || downgradedFromPaired || partnerTampered) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.alreadyPaired,
          message:
              '当前已与「${_space.partner?.displayName ?? 'Ta'}」绑定在《${_space.spaceName}》，解除当前绑定前不可通过快照覆写、替换伴侣或降级状态',
          currentSpaceId: _space.spaceId,
          currentPartnerName: _space.partner?.displayName ?? 'Ta',
        );
      }
    }

    if (_space.pairingState == CouplePairingState.pairingPending &&
        incomingSpace != null &&
        incomingSpace.spaceId.trim().isNotEmpty &&
        incomingSpace.spaceId.trim() != _space.spaceId) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.pairingPendingLocked,
        message: '当前存在未过期的火漆待配对邀请，取消待配对前不可通过快照覆写其他空间',
        currentSpaceId: _space.spaceId,
      );
    }

    if (incomingSpace != null &&
        incomingSpace.isPaired &&
        incomingSpace.spaceId.isNotEmpty &&
        incomingUnboundHashes.contains(
          SyncCryptoHelper.lanSpaceIdHash(incomingSpace.spaceId),
        )) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.spaceUnboundTombstone,
        message: '该空间已解除绑定并记入解绑墓碑，禁止通过历史快照复活',
        currentSpaceId: incomingSpace.spaceId,
        currentPartnerName: incomingSpace.partner?.displayName ?? '',
      );
    }

    final savedMemberId = (data['myMemberId'] as String?)?.trim() ?? '';
    final savedDeviceId = (data['myDeviceId'] as String?)?.trim() ?? '';
    final savedPubKey = (data['myPublicKeyB64'] as String?)?.trim() ?? '';
    if (savedMemberId.isNotEmpty) {
      _myMemberId = savedMemberId;
    }
    if (savedDeviceId.isNotEmpty) {
      _myDeviceId = savedDeviceId;
      _hlcClock = HlcClock(
        deviceId: _myDeviceId,
        nowMsProvider: _nowMsProvider,
      );
    }
    if (savedPubKey.isNotEmpty) {
      _myPublicKeyB64 = savedPubKey;
    }
    _localSeq = (data['localSeq'] as num?)?.toInt() ?? _localSeq;
    _lastPullCursor = data['lastPullCursor'] as String?;
    _lastPullCursorsByTransport.clear();
    final rawCursorsByTransport = data['lastPullCursorsByTransport'];
    if (rawCursorsByTransport is Map) {
      for (final entry in rawCursorsByTransport.entries) {
        final k = entry.key.toString().trim();
        final v = entry.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) {
          _lastPullCursorsByTransport[k] = v;
        }
      }
    } else if (_lastPullCursor != null &&
        _lastPullCursor!.trim().isNotEmpty &&
        incomingSpace != null &&
        incomingSpace.transportKind != SyncTransportKind.none) {
      final kindKey = incomingSpace.transportKind.storageValue;
      final legacyVal = _lastPullCursor!.trim();
      final isShortDigits = RegExp(r'^\d{1,12}$').hasMatch(legacyVal);
      if (!(incomingSpace.transportKind == SyncTransportKind.webdav &&
          isShortDigits)) {
        _lastPullCursorsByTransport[kindKey] = legacyVal;
      }
    }
    _lastAcceptedChallengeCode =
        (data['lastAcceptedChallengeCode'] as String?)?.trim() ?? '';

    if (incomingSpace != null) {
      _space = incomingSpace;
    }
    final rawActivities = data['activities'];
    if (rawActivities is List) {
      _rawActivities
        ..clear()
        ..addAll(
          rawActivities.whereType<Map>().map(
            (e) => CoupleActivityEvent.fromJson(Map<String, dynamic>.from(e)),
          ),
        );
      _trimRawActivities();
      _activitiesRevision++;
    }
    final rawPending = data['pendingOutboundOps'];
    if (rawPending is List) {
      _pendingOutboundOps
        ..clear()
        ..addAll(
          rawPending.whereType<Map>().map(
            (e) => SyncOp.fromJson(Map<String, dynamic>.from(e)),
          ),
        );
    }
    final rawHeldDrafts = data['heldSurpriseDraftOps'];
    if (rawHeldDrafts is Map) {
      _heldSurpriseDraftOps.clear();
      for (final entry in rawHeldDrafts.entries) {
        final albumId = entry.key.toString();
        final list = entry.value;
        if (list is List) {
          final parsed = list
              .whereType<Map>()
              .map((e) => SyncOp.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          if (parsed.isNotEmpty) {
            _heldSurpriseDraftOps[albumId] = parsed;
          }
        }
      }
    }
    final rawPersonalOps = data['personalLayerOps'];
    if (rawPersonalOps is List) {
      _personalLayerOps
        ..clear()
        ..addAll(
          rawPersonalOps.whereType<Map>().map(
            (e) => SyncOp.fromJson(Map<String, dynamic>.from(e)),
          ),
        );
      _trimPersonalLayerOps();
    }
    final rawBridgeState = data['bridgeState'];
    if (rawBridgeState is Map) {
      final normalizedBridge = Map<String, dynamic>.from(rawBridgeState);
      final importer = _bridgeStateImporter;
      if (importer != null) {
        _pendingImportedBridgeState = null;
        importer(normalizedBridge);
      } else {
        _pendingImportedBridgeState = normalizedBridge;
      }
    }
    _localUnboundSpaceHashes.addAll(incomingUnboundHashes);
    final rawIssuedNonces = data['issuedDeviceAuthNonces'];
    if (rawIssuedNonces is Map) {
      _issuedDeviceAuthNonces.clear();
      for (final entry in rawIssuedNonces.entries) {
        final exp = entry.value is num ? (entry.value as num).toInt() : 0;
        if (entry.key.toString().trim().isNotEmpty && exp > now) {
          _issuedDeviceAuthNonces[entry.key.toString().trim()] = exp;
        }
      }
    }
    final rawBlockedDevices = data['blockedReplayDeviceIds'];
    if (rawBlockedDevices is List) {
      _blockedReplayDeviceIds
        ..clear()
        ..addAll(
          rawBlockedDevices
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty),
        );
    }
    final rawConsumedInvites = data['consumedInviteHashes'];
    if (rawConsumedInvites is Map) {
      for (final entry in rawConsumedInvites.entries) {
        final ts = (entry.value as num?)?.toInt() ?? 0;
        if (entry.key.toString().isNotEmpty && ts > 0) {
          _consumedInviteHashes[entry.key.toString()] = ts;
        }
      }
    }
    final rawConsumedNonces = data['consumedDeviceAuthNonces'];
    if (rawConsumedNonces is Map) {
      for (final entry in rawConsumedNonces.entries) {
        final ts = (entry.value as num?)?.toInt() ?? 0;
        if (entry.key.toString().isNotEmpty && ts > 0) {
          _consumedDeviceAuthNonces[entry.key.toString()] = ts;
        }
      }
    }
    final rawNonceOwners = data['consumedDeviceAuthNonceOwners'];
    if (rawNonceOwners is Map) {
      for (final entry in rawNonceOwners.entries) {
        final k = entry.key.toString().trim();
        final v = entry.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) {
          _consumedDeviceAuthNonceOwners[k] = v;
        }
      }
    }
    final rawCheckpoint = data['checkpoint'];
    if (rawCheckpoint is Map) {
      final cp = SyncCheckpoint.fromJson(Map<String, dynamic>.from(rawCheckpoint));
      _mergeEngine.restoreFromCheckpoint(cp);
      _latestCheckpoint = cp;
    }
    final rawTransportMeta = data['transportMeta'];
    if (rawTransportMeta is Map) {
      _savedTransportMeta = Map<String, dynamic>.unmodifiable(
        Map<String, dynamic>.from(rawTransportMeta),
      );
    }
    _gcConsumedMaps(_nowMsProvider());
    _expireStalePendingPairingIfNeeded(notify: false);
    _seedKnownMemberDevicesToEngine();
    _syncMemberDevicesFromEngine(const <SyncOp>[]);
  }

  /// 冷启动从原生私有磁盘恢复双人空间状态与 Keystore 主密钥（单人态零网络唤醒）。
  Future<bool> load() async {
    if (_disposed) return false;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'loadCoupleSpaceSnapshot',
      );
      _nativeChannelAvailable = true;
      final exists = (raw?['exists'] as bool?) ?? false;
      final jsonStr = (raw?['json'] as String?)?.trim() ?? '';
      if (exists && jsonStr.isNotEmpty) {
        final decoded = jsonDecode(jsonStr);
        if (decoded is Map) {
          importPersistenceSnapshot(Map<String, dynamic>.from(decoded));
          _expireStalePendingPairingIfNeeded(notify: false);
          if ((_space.isPaired ||
                  _space.pairingState == CouplePairingState.pairingPending) &&
              _space.spaceId.isNotEmpty) {
            final keyRaw = await _syncChannel.invokeMapMethod<Object?, Object?>(
              'loadSpaceMasterKey',
              <String, Object?>{'spaceId': _space.spaceId},
            );
            final hasKey =
                (keyRaw?['hasKey'] as bool?) == true ||
                (keyRaw?['found'] as bool?) == true;
            if (hasKey) {
              _hasActiveSpaceKey = true;
            }
            final keyB64 = (keyRaw?['keyBase64'] as String?)?.trim() ?? '';
            if (keyB64.isNotEmpty) {
              _spaceKeyMaterial = keyB64;
              _hasActiveSpaceKey = true;
            }
            if (_space.isPaired && !hasKey && keyB64.isEmpty) {
              _attentionReason = '空间主密钥未在安全存储中就绪，当前无法完成端到端同步，请核验或解绑后重配';
              _space = _space.copyWith(
                syncStatus: CoupleSyncStatus.attentionNeeded,
              );
            }
          }
        }
      }
      await _reconcileNativeExclusiveBindingLockOnLoad();
      _loadFailed = false;
      _isLoaded = true;
      if (!_disposed) {
        notifyListeners();
      }
      return exists;
    } on MissingPluginException {
      _expireStalePendingPairingIfNeeded(notify: false);
      _loadFailed = false;
      _isLoaded = true;
      return false;
    } on PlatformException {
      _expireStalePendingPairingIfNeeded(notify: false);
      _loadFailed = true;
      _isLoaded = true;
      return false;
    } catch (_) {
      _expireStalePendingPairingIfNeeded(notify: false);
      _loadFailed = true;
      _isLoaded = true;
      return false;
    }
  }

  /// 立即将当前非敏感双人空间快照原子落盘。
  Future<bool> flushChanges() async {
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    if (_disposed || _loadFailed) return false;
    if (_storageFrozen) {
      _pendingPersistWhileFrozen = true;
      return false;
    }
    try {
      final payloadJson = jsonEncode(exportPersistenceSnapshot());
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'saveCoupleSpaceSnapshot',
        <String, Object?>{'json': payloadJson},
      );
      _nativeChannelAvailable = true;
      return (raw?['ok'] as bool?) ?? true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  void _schedulePersist() {
    if (!enableDiskPersistence || _disposed || _loadFailed) return;
    if (_storageFrozen) {
      _pendingPersistWhileFrozen = true;
      return;
    }
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      _persistDebounceTimer = null;
      unawaited(flushChanges());
    });
  }

  CoupleSyncTransport? _transport;
  StreamSubscription<SyncEnvelopeV1>? _envelopeSub;
  StreamSubscription<CoViewState>? _coViewSub;
  StreamSubscription<SyncTransportTrafficEvent>? _trafficSub;
  StreamSubscription<SyncTransportConnectionState>? _connStateSub;
  StreamSubscription<List<SyncPeerPresence>>? _peersSub;
  StreamSubscription<RemoteUnbindSignal>? _remoteUnbindSub;

  /// 断网或传输未就绪时积压的待发加密操作队列。
  final List<SyncOp> _pendingOutboundOps = <SyncOp>[];
  Future<({int pushed, int blocked, String? error})>? _outboundFlushInFlight;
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

  // ==================== 只读状态 Getter ====================

  String get myMemberId => _myMemberId;
  String get myDeviceId => _myDeviceId;
  String get myPublicKeyB64 => _myPublicKeyB64;
  CoupleSpace get space => _space;
  CoupleSyncMergeEngine get mergeEngine => _mergeEngine;
  CoupleSyncStatus get syncStatus => _space.syncStatus;
  CouplePairingState get pairingState => _space.pairingState;
  bool get isPaired => _space.isPaired;
  bool get isSoloOffline => _space.isSoloOffline;
  bool get hasPendingOfflineQueue => _pendingOutboundOps.isNotEmpty;
  int get pendingOfflineOpCount => _pendingOutboundOps.length;
  List<SyncOp> get pendingOutboundOps =>
      List<SyncOp>.unmodifiable(_pendingOutboundOps);
  TrafficAuditSnapshot get trafficAudit => _trafficAudit;
  CoViewState? get coViewState => _coViewState;
  SyncCheckpoint? get latestCheckpoint => _latestCheckpoint;
  String? get attentionReason => _attentionReason;
  bool get nativeChannelAvailable => _nativeChannelAvailable;
  List<SyncPeerPresence> get discoveredPeers => _discoveredPeers;
  CoupleSyncTransport? get activeTransport => _transport;
  MethodChannel get syncChannel => _syncChannel;

  /// V11.2 使用空间主密钥加密媒体分片/缩略图/语音字节（优先走原生 Keystore AES-256-GCM，支持冷启动零明文驻留）。
  Future<Uint8List?> encryptMediaBlob({
    required String blobHash,
    required Uint8List plainBytes,
  }) async {
    if (!isPaired || !hasActiveSpaceKey || plainBytes.isEmpty) {
      return null;
    }
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'encryptChunk',
        <String, Object?>{
          'spaceId': _space.spaceId,
          'keyVersion': _space.spaceKeyVersion,
          'blobSha256': blobHash,
          'blobHash': blobHash,
          'chunkIndex': 0,
          'plaintext': plainBytes,
          'plainBytes': plainBytes,
        },
      );
      final enc = raw?['chunk'] ?? raw?['encryptedBytes'];
      if (enc is Uint8List && enc.length >= 28) return enc;
      if (enc is List && enc.length >= 28) {
        return Uint8List.fromList(enc.cast<int>());
      }
    } on MissingPluginException {
      // 纯 Dart 测试或无原生插件环境降级
    } on PlatformException {
      return null;
    }
    if (!_canFallbackToPureMemoryCrypto || _spaceKeyMaterial.isEmpty) {
      return null;
    }
    return SyncCryptoHelper.sealBlob(
      plaintext: plainBytes,
      spaceKeyMaterial: _spaceKeyMaterial,
      blobHash: blobHash,
      keyVersion: _space.spaceKeyVersion,
    );
  }

  /// V11.2 使用空间主密钥解密媒体分片/缩略图/语音字节（支持冷启动零明文驻留走原生 Keystore）。
  Future<Uint8List?> decryptMediaBlob({
    required String blobHash,
    required Uint8List encryptedBytes,
  }) async {
    if (!isPaired || !hasActiveSpaceKey || encryptedBytes.length < 28) {
      return null;
    }
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'decryptChunk',
        <String, Object?>{
          'spaceId': _space.spaceId,
          'keyVersion': _space.spaceKeyVersion,
          'blobSha256': blobHash,
          'blobHash': blobHash,
          'chunkIndex': 0,
          'encryptedChunk': encryptedBytes,
          'encryptedBytes': encryptedBytes,
        },
      );
      final plain = raw?['plaintext'] ?? raw?['plainBytes'];
      if (plain is Uint8List && plain.isNotEmpty) return plain;
      if (plain is List && plain.isNotEmpty) {
        return Uint8List.fromList(plain.cast<int>());
      }
    } on MissingPluginException {
      // 无原生插件环境走纯 Dart 降级验证
    } on PlatformException {
      return null;
    }
    if (!_canFallbackToPureMemoryCrypto || _spaceKeyMaterial.isEmpty) {
      return null;
    }
    try {
      return SyncCryptoHelper.openBlob(
        sealedBytes: encryptedBytes,
        spaceKeyMaterial: _spaceKeyMaterial,
        blobHash: blobHash,
        keyVersion: _space.spaceKeyVersion,
      );
    } on SyncEnvelopeAuthException {
      return null;
    }
  }

  /// 通过当前活跃传输通道上传加密媒体 Blob（遵守省流策略与单人 0 外联红线）。
  Future<SyncBlobTransferResult> uploadEncryptedBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    final transport = _transport;
    if (!isPaired || transport == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'transport_not_ready',
      );
    }
    return transport.uploadBlob(
      blobHash: blobHash,
      tier: tier,
      encryptedBytes: encryptedBytes,
    );
  }

  /// 通过当前活跃传输通道下载加密媒体 Blob。
  Future<SyncBlobTransferResult> downloadEncryptedBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) async {
    final transport = _transport;
    if (!isPaired || transport == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'transport_not_ready',
      );
    }
    return transport.downloadBlob(blobHash: blobHash, tier: tier);
  }

  /// V11.1 冷启动或配对恢复后按上次配置惰性挂接同步通道（单人未配对 100% 物理 0 实例化、0 外联）。
  Future<bool> autoReconnectFromSavedMeta(
    Map<SyncTransportKind, CoupleSyncTransport Function()> factories,
  ) async {
    if (!isPaired || _disposed) return false;
    final kind = _space.transportKind;
    if (kind == SyncTransportKind.none) return false;
    final factory = factories[kind];
    if (factory == null) return false;
    final meta = _savedTransportMeta;
    final currentDev = _space.me?.findDevice(_myDeviceId);
    final webdavUrl = ((meta['webdavUrl'] as String?) ??
            (meta['webdavBaseUrl'] as String?) ??
            (kind == SyncTransportKind.webdav
                ? meta['endpointUrl'] as String?
                : null))
        ?.trim();
    final cloudUrl = ((meta['cloudUrl'] as String?) ??
            (meta['cloudBaseUrl'] as String?) ??
            (kind == SyncTransportKind.cloud
                ? meta['endpointUrl'] as String?
                : null))
        ?.trim();
    final endpointUrl = switch (kind) {
      SyncTransportKind.webdav => webdavUrl,
      SyncTransportKind.cloud => cloudUrl,
      _ => (meta['endpointUrl'] as String?)?.trim(),
    };
    final webdavRootPath = ((meta['webdavRootPath'] as String?) ??
            (meta['webdavRoot'] as String?) ??
            '/withyou_sync')
        .trim();
    final webdavUser = ((meta['webdavUsername'] as String?) ??
            (meta['webdavUser'] as String?))
        ?.trim();
    final partnerMemberId = _space.partner?.memberId.trim() ?? '';
    final config = SyncTransportConfig(
      spaceId: _space.spaceId,
      memberId: _myMemberId,
      deviceId: _myDeviceId,
      deviceName: currentDev?.deviceName ?? '我的设备',
      lanHost: (meta['lanHost'] as String?)?.trim(),
      lanPort: (meta['lanPort'] as num?)?.toInt(),
      endpointUrl: endpointUrl?.isNotEmpty == true ? endpointUrl : null,
      webdavBaseUrl: webdavUrl?.isNotEmpty == true ? webdavUrl : null,
      webdavUsername: webdavUser?.isNotEmpty == true ? webdavUser : null,
      webdavRootPath: webdavRootPath.isNotEmpty
          ? webdavRootPath
          : '/withyou_sync',
      cloudBaseUrl: cloudUrl?.isNotEmpty == true ? cloudUrl : null,
      bandwidthPolicy: _space.bandwidthPolicy,
      extra: <String, Object?>{
        if (webdavRootPath.isNotEmpty) 'webdavRootPath': webdavRootPath,
        if (webdavRootPath.isNotEmpty) 'webdavRoot': webdavRootPath,
        if (webdavUser != null && webdavUser.isNotEmpty)
          'webdavUser': webdavUser,
        if (partnerMemberId.isNotEmpty) 'partnerMemberId': partnerMemberId,
        if (meta['allowPrivateLanHttps'] is bool)
          'allowPrivateLanHttps': meta['allowPrivateLanHttps'],
      },
    );
    return connectTransport(factory(), configOverride: config);
  }

  /// 伴侣单方面解除双人绑定后的结构化通知（若有）。
  PartnerUnboundNotice? get partnerUnboundNotice => _space.partnerUnboundNotice;

  /// 是否存在尚未被用户确认阅知的伴侣解绑通知。
  bool get hasUnreadPartnerUnboundNotice {
    final notice = _space.partnerUnboundNotice;
    return notice != null && !notice.acknowledged;
  }

  /// 本机已记录的已解绑空间哈希墓碑集合（不含明文空间 ID）。
  Set<String> get localUnboundSpaceHashes =>
      Set<String>.unmodifiable(_localUnboundSpaceHashes);

  /// 标记当前伴侣解绑通知已被用户确认阅知（消隐顶部横幅/红点）。
  void acknowledgePartnerUnboundNotice() {
    final current = _space.partnerUnboundNotice;
    if (current == null || current.acknowledged) return;
    _space = _space.copyWith(
      partnerUnboundNotice: current.copyWith(acknowledged: true),
    );
    _notify();
  }

  /// 清除已阅知的伴侣解绑通知。
  void clearPartnerUnboundNotice() {
    if (_space.partnerUnboundNotice == null) return;
    _space = _space.copyWith(clearPartnerUnboundNotice: true);
    _notify();
  }

  /// 注册伴侣单方面解绑观察者（供 `CoupleLibraryBridge` 与 UI 响应）。
  void addPartnerUnboundListener(PartnerUnboundCallback listener) {
    if (!_partnerUnboundListeners.contains(listener)) {
      _partnerUnboundListeners.add(listener);
    }
  }

  /// 移除通过 [addPartnerUnboundListener] 注册的监听器。
  void removePartnerUnboundListener(PartnerUnboundCallback listener) {
    _partnerUnboundListeners.remove(listener);
  }

  /// 5 分钟智能折叠聚合后的动态信箱列表（最新优先，带版本号缓存防高频重建卡顿）。
  List<CoupleActivityEvent> get aggregatedActivities {
    if (_cachedActivitiesRevision != _activitiesRevision) {
      _cachedAggregatedActivities =
          CoupleActivityAggregator.aggregate(_rawActivities);
      _cachedActivitiesRevision = _activitiesRevision;
    }
    return _cachedAggregatedActivities;
  }

  int get unreadActivityCount =>
      aggregatedActivities.where((e) => !e.isRead).length;

  /// 当前成员视角下某本相册的有序可见照片列表。
  List<SyncPhotoRecord> visiblePhotosInAlbum(String albumId) =>
      _mergeEngine.visiblePhotosInAlbum(albumId, viewerMemberId: _myMemberId);

  /// 查询某张照片在当前成员视角下的三态双心状态。
  DualHeartState dualHeartStateOf(String photoId) {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    if (photo == null) return DualHeartState.none;
    return photo.dualHeartStateFor(
      myMemberId: _myMemberId,
      partnerMemberId: _space.partner?.memberId,
    );
  }

  /// 注册远端操作合入监听器（仅在收到并合并远端 `SyncOp` 时触发，本地操作不触发）。
  void addRemoteOpsAppliedListener(RemoteOpsAppliedCallback listener) {
    if (!_remoteOpsAppliedListeners.contains(listener)) {
      _remoteOpsAppliedListeners.add(listener);
    }
  }

  /// 移除通过 [addRemoteOpsAppliedListener] 注册的监听器。
  void removeRemoteOpsAppliedListener(RemoteOpsAppliedCallback listener) {
    _remoteOpsAppliedListeners.remove(listener);
  }

  /// 计算当前双人引擎确定性状态指纹。
  String computeDeterministicDigest() =>
      _mergeEngine.computeDeterministicDigest();

  // ==================== 原生通道探测与优雅降级 ====================

  /// 探测原生同步通道 `couple_photo_prototype/couple_sync` 能力；
  /// 无原生宿主（如单元测试环境）自动平滑降级为纯内存引擎，绝不抛异常。
  Future<Map<String, Object?>> queryNativeSyncCapabilities() async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'getCapabilities',
      );
      if (raw != null) {
        _nativeChannelAvailable = true;
        return raw.map((k, v) => MapEntry<String, Object?>(k.toString(), v));
      }
    } on MissingPluginException {
      _nativeChannelAvailable = false;
    } on PlatformException {
      _nativeChannelAvailable = false;
    } catch (_) {
      _nativeChannelAvailable = false;
    }
    return const <String, Object?>{
      'nativeCrypto': false,
      'lanNsd': false,
      'webdav': false,
      'fallbackMode': 'pure_memory',
    };
  }

  bool get _canFallbackToPureMemoryCrypto =>
      allowPureMemoryCryptoFallback && !_nativeChannelAvailable;

  Future<String> _tryNativeIdentityPublicKey() async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'generateKeyPair',
        <String, Object?>{'deviceId': _myDeviceId},
      );
      final pub = raw?['publicKeyB64']?.toString().trim();
      if (pub != null && pub.isNotEmpty) {
        _nativeChannelAvailable = true;
        return pub;
      }
      if (raw != null) {
        throw const SyncEnvelopeAuthException('原生 generateKeyPair 返回缺少 publicKeyB64');
      }
    } on MissingPluginException {
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生加密通道不可用且已禁用纯内存降级');
      }
    } on PlatformException catch (e) {
      _setAttention('原生密钥生成失败(${e.code})：${e.message ?? ''}');
      throw SyncEnvelopeAuthException(
        '原生 generateKeyPair 失败(${e.code}): ${e.message ?? ''}',
      );
    }
    return _myPublicKeyB64;
  }

  Future<void> _tryNativeStoreSpaceKey(
    String spaceId,
    String keyMaterial, {
    String partnerMemberId = '',
  }) async {
    try {
      await _syncChannel.invokeMethod<Object?>(
        'storeSpaceMasterKey',
        <String, Object?>{
          'spaceId': spaceId,
          'spaceKeyB64': keyMaterial,
          if (partnerMemberId.trim().isNotEmpty)
            'partnerMemberId': partnerMemberId.trim(),
        },
      );
      _nativeChannelAvailable = true;
    } on MissingPluginException {
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生密钥托管不可用且已禁用纯内存降级');
      }
    } on PlatformException catch (e) {
      if (e.code == 'EXCLUSIVE_BINDING_LOCKED') {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.alreadyPaired,
          message:
              '硬件级排他锁处于活跃状态，解除当前绑定前不可写入新空间主密钥',
          currentSpaceId: _space.spaceId,
          currentPartnerName: _space.partner?.displayName ?? 'Ta',
        );
      }
      _setAttention('原生空间密钥保存失败(${e.code})：${e.message ?? ''}');
      throw SyncEnvelopeAuthException(
        '原生 storeSpaceMasterKey 失败(${e.code}): ${e.message ?? ''}',
      );
    }
  }

  /// 仅在用户主动添加本人第二台设备码且冷启动内存中无明文密钥时，短时从原生 Keystore 安全导出。
  /// 优先调用 V11.2 统一契约 `exportSameAccountDeviceAuthBundle`，无新方法时平滑兼容旧通道名。
  Future<String> _tryNativeExportSpaceKeyForDeviceAuth(String spaceId) async {
    Future<String> extractKey(Map<Object?, Object?>? raw) async {
      if (raw == null) return '';
      _nativeChannelAvailable = true;
      final candidates = <Object?>[
        raw['spaceKeyB64'],
        raw['sharedSpaceKeyMaterial'],
        raw['keyBase64'],
      ];
      for (final item in candidates) {
        final str = (item as String?)?.trim() ?? '';
        if (str.isNotEmpty) return str;
      }
      return '';
    }

    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'exportSameAccountDeviceAuthBundle',
        <String, Object?>{'spaceId': spaceId},
      );
      final exported = await extractKey(raw);
      if (exported.isNotEmpty) return exported;
    } on MissingPluginException {
      // 回退到旧通道名兼容
    } on PlatformException catch (e) {
      if (e.code == 'EXCLUSIVE_BINDING_LOCKED') {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.alreadyPaired,
          message: '硬件排他锁校验失败，拒绝导出设备授权密钥',
          currentSpaceId: _space.spaceId,
          currentPartnerName: _space.partner?.displayName ?? 'Ta',
        );
      }
      return '';
    }

    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'exportSpaceMasterKeyForDeviceAuth',
        <String, Object?>{'spaceId': spaceId},
      );
      return await extractKey(raw);
    } on MissingPluginException {
      // 无原生宿主环境返回空
    } on PlatformException catch (e) {
      if (e.code == 'EXCLUSIVE_BINDING_LOCKED') {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.alreadyPaired,
          message: '硬件排他锁校验失败，拒绝导出设备授权密钥',
          currentSpaceId: _space.spaceId,
          currentPartnerName: _space.partner?.displayName ?? 'Ta',
        );
      }
    }
    return '';
  }

  Future<void> _tryNativeClearSpaceKey(String spaceId) async {
    try {
      await _syncChannel.invokeMethod<Object?>(
        'clearSpaceMasterKey',
        <String, Object?>{'spaceId': spaceId},
      );
    } on MissingPluginException {
      // 无原生宿主测试环境下平滑跳过。
    } on PlatformException {
      // 解绑清理阶段尽力释放，不阻断本地解绑回退到 soloOffline。
    }
  }

  /// 冷启加载后对账原生硬件排他锁，防止磁盘快照被替换后与原生 Keystore 排他锁撕裂。
  Future<void> _reconcileNativeExclusiveBindingLockOnLoad() async {
    try {
      final lockRaw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'getExclusiveBindingLock',
      );
      if (lockRaw == null) return;
      _nativeChannelAvailable = true;
      final locked = lockRaw['locked'] == true;
      final lockedHash = (lockRaw['spaceIdHash'] as String?)?.trim() ?? '';
      if (!locked || lockedHash.isEmpty) return;
      if (_space.spaceId.isNotEmpty && !_space.spaceId.startsWith('solo_')) {
        final localHash = SyncCryptoHelper.lanSpaceIdHash(_space.spaceId);
        if (localHash != lockedHash) {
          _attentionReason = '检测到原生硬件排他锁与本地空间记录不一致，已暂停自动同步保护数据';
          if (_space.isPaired) {
            _space = _space.copyWith(
              syncStatus: CoupleSyncStatus.attentionNeeded,
            );
          }
        }
      }
    } on MissingPluginException {
      // 无原生宿主测试环境下平滑跳过。
    } on PlatformException {
      // 探测异常不阻断启动加载。
    }
  }

  /// 冷启零明文态通过原生 Keystore 补封伴侣排他锁并获取确定性 16-hex 密钥指纹。
  Future<({bool ok, String spaceKeyFingerprint})>
  _tryNativeSealExclusiveBindingPartner(
    String spaceId,
    String partnerMemberId,
  ) async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'sealExclusiveBindingPartner',
        <String, Object?>{
          'spaceId': spaceId,
          'partnerMemberId': partnerMemberId,
        },
      );
      if (raw == null) {
        return (ok: false, spaceKeyFingerprint: '');
      }
      _nativeChannelAvailable = true;
      final ok = raw['ok'] != false;
      final fp = (raw['spaceKeyFingerprint'] as String?)?.trim() ?? '';
      return (ok: ok, spaceKeyFingerprint: fp);
    } on MissingPluginException {
      return (ok: true, spaceKeyFingerprint: '');
    } on PlatformException catch (e) {
      if (e.code == 'EXCLUSIVE_BINDING_LOCKED') {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.alreadyPaired,
          message: '硬件排他锁已锁定其他双人空间，解除当前绑定前拒绝覆写',
          currentSpaceId: _space.spaceId,
          currentPartnerName: _space.partner?.displayName ?? 'Ta',
        );
      }
      return (ok: false, spaceKeyFingerprint: '');
    }
  }

  /// 计算配对回执 MAC（有内存密钥走纯 Dart，冷启零明文态调原生 Keystore HMAC 通道）。
  Future<String> _computePairingReceiptMacSafe({
    required String spaceId,
    required String challengeCode,
    required String partnerMemberId,
    required String partnerPublicKeyB64,
  }) async {
    if (_spaceKeyMaterial.isNotEmpty) {
      return SyncCryptoHelper.computePairingReceiptMac(
        spaceKeyMaterial: _spaceKeyMaterial,
        spaceId: spaceId,
        challengeCode: challengeCode,
        partnerMemberId: partnerMemberId,
        partnerPublicKeyB64: partnerPublicKeyB64,
      );
    }
    if (!_hasActiveSpaceKey) return '';
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'computePairingReceiptMac',
        <String, Object?>{
          'spaceId': spaceId.trim(),
          'challengeCode': challengeCode.trim(),
          'partnerMemberId': partnerMemberId.trim(),
          'partnerPublicKeyB64': partnerPublicKeyB64.trim(),
        },
      );
      return (raw?['ackMac'] as String?)?.trim() ?? '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  /// 验签配对回执 MAC（强制非空；冷启零明文态调原生 Keystore HMAC 通道，严禁静默放行）。
  Future<bool> _verifyPairingReceiptMacSafe({
    required String spaceId,
    required String challengeCode,
    required String partnerMemberId,
    required String partnerPublicKeyB64,
    required String actualMac,
  }) async {
    final cleanMac = actualMac.trim();
    if (cleanMac.isEmpty) return false;
    if (_spaceKeyMaterial.isNotEmpty) {
      return SyncCryptoHelper.verifyPairingReceiptMac(
        spaceKeyMaterial: _spaceKeyMaterial,
        spaceId: spaceId,
        challengeCode: challengeCode,
        partnerMemberId: partnerMemberId,
        partnerPublicKeyB64: partnerPublicKeyB64,
        actualMac: cleanMac,
      );
    }
    if (!_hasActiveSpaceKey) return false;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'verifyPairingReceiptMac',
        <String, Object?>{
          'spaceId': spaceId.trim(),
          'challengeCode': challengeCode.trim(),
          'partnerMemberId': partnerMemberId.trim(),
          'partnerPublicKeyB64': partnerPublicKeyB64.trim(),
          'ackMac': cleanMac,
        },
      );
      return raw?['verified'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 计算云端 410 / WS `space_unbound` 的端到端 HMAC 解绑证明（有内存密钥走纯 Dart，冷启调原生）。
  Future<String> _computeCloudUnbindProofSafe({
    required String spaceId,
    required String unboundByMemberId,
    required int unboundAtMs,
  }) async {
    if (_spaceKeyMaterial.isNotEmpty) {
      return SyncCryptoHelper.computeCloudUnbindProof(
        spaceKeyMaterial: _spaceKeyMaterial,
        spaceId: spaceId,
        unboundByMemberId: unboundByMemberId,
        unboundAtMs: unboundAtMs,
      );
    }
    if (!_hasActiveSpaceKey) return '';
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'computeCloudUnbindProof',
        <String, Object?>{
          'spaceId': spaceId.trim(),
          'unboundByMemberId': unboundByMemberId.trim(),
          'unboundAtMs': unboundAtMs,
        },
      );
      return (raw?['unbindProof'] as String?)?.trim() ?? '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  /// 通知原生局域网通道记录已解绑空间哈希墓碑（必须同步传 `spaceId` 以便原生派生 `unbindKey` 签发 `X-WithYou-Unbind-Proof`）。
  Future<void> _tryNativeMarkSpaceUnboundTombstone(String spaceId) async {
    final cleanId = spaceId.trim();
    if (cleanId.isEmpty) return;
    final hash = SyncCryptoHelper.lanSpaceIdHash(cleanId);
    _localUnboundSpaceHashes.add(hash);
    try {
      await _syncChannel.invokeMethod<Object?>(
        'markSpaceUnboundTombstone',
        <String, Object?>{'spaceId': cleanId, 'spaceIdHash': hash},
      );
    } on MissingPluginException {
      // 无原生宿主测试环境下平滑跳过。
    } on PlatformException {
      // 墓碑登记失败不阻断体面解绑收口。
    }
  }

  Future<SyncEnvelopeV1> _sealEnvelope(List<SyncOp> ops) async {
    final now = _nowMsProvider();
    final envId = 'env_${_myDeviceId}_${now}_${++_localSeq}';
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'encryptEnvelope',
        <String, Object?>{
          'envelopeId': envId,
          'spaceId': _space.spaceId,
          'senderMemberId': _myMemberId,
          'senderDeviceId': _myDeviceId,
          'keyVersion': _space.spaceKeyVersion,
          'sentAtMs': now,
          'opsJson': jsonEncode(ops.map((e) => e.toJson()).toList()),
        },
      );
      if (raw != null) {
        _nativeChannelAvailable = true;
        final ciphertext = raw['ciphertextB64'];
        if (ciphertext is! String || ciphertext.trim().isEmpty) {
          throw const SyncEnvelopeAuthException(
            '原生 encryptEnvelope 返回格式非法（缺少 ciphertextB64）',
          );
        }
        return SyncEnvelopeV1.fromJson(
          raw.map((k, v) => MapEntry<String, dynamic>(k.toString(), v)),
        );
      }
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生 encryptEnvelope 返回空信封');
      }
    } on MissingPluginException {
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生加密插件缺失且已禁止静默降级');
      }
    } on PlatformException catch (e) {
      _setAttention('原生 E2EE 加密失败(${e.code})：${e.message ?? ''}');
      throw SyncEnvelopeAuthException(
        '原生 encryptEnvelope 失败(${e.code}): ${e.message ?? ''}',
      );
    }

    return SyncCryptoHelper.sealOps(
      envelopeId: envId,
      spaceId: _space.spaceId,
      senderMemberId: _myMemberId,
      senderDeviceId: _myDeviceId,
      keyVersion: _space.spaceKeyVersion,
      spaceKeyMaterial: _spaceKeyMaterial,
      ops: ops,
      sentAtMs: now,
    );
  }

  Future<List<SyncOp>> _openEnvelope(SyncEnvelopeV1 envelope) async {
    try {
      final raw = await _syncChannel.invokeMethod<Object?>(
        'decryptEnvelope',
        <String, Object?>{
          'envelope': envelope.toJson(),
          'spaceId': _space.spaceId,
        },
      );
      if (raw != null) {
        _nativeChannelAvailable = true;
        if (raw is! String || raw.isEmpty) {
          throw const SyncEnvelopeAuthException('原生 decryptEnvelope 返回空载荷');
        }
        final decoded = jsonDecode(raw);
        if (decoded is! List) {
          throw const SyncEnvelopeAuthException('原生 decryptEnvelope 返回非操作列表');
        }
        return decoded
            .whereType<Map>()
            .map((m) => SyncOp.fromJson(Map<String, dynamic>.from(m)))
            .toList(growable: false);
      }
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生 decryptEnvelope 返回 null');
      }
    } on MissingPluginException {
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生解密插件缺失且已禁止静默降级');
      }
    } on PlatformException catch (e) {
      // 严禁在真机 AEADBadTagException / 通道报错时静默降级为纯 Dart 解密！
      throw SyncEnvelopeAuthException(
        '原生 decryptEnvelope 验签或解密失败(${e.code}): ${e.message ?? ''}',
      );
    } on FormatException catch (e) {
      throw SyncEnvelopeAuthException('原生解密载荷 JSON 损坏: $e');
    }

    return SyncCryptoHelper.openOps(
      envelope: envelope,
      spaceKeyMaterial: _spaceKeyMaterial,
    );
  }

  // ==================== 火漆配对 / 1v1 排他绑定锁 / 安全纹章验真 / 多设备 / 体面解绑 ====================

  void _gcConsumedMaps(int nowMs) {
    final cutoff = nowMs - _consumedRetentionMs;
    _consumedInviteHashes.removeWhere((_, ts) => ts < cutoff);
    final expiredNonces = <String>[];
    _consumedDeviceAuthNonces.forEach((nonce, ts) {
      if (ts < cutoff) expiredNonces.add(nonce);
    });
    for (final n in expiredNonces) {
      _consumedDeviceAuthNonces.remove(n);
      _consumedDeviceAuthNonceOwners.remove(n);
    }
    _issuedDeviceAuthNonces.removeWhere((_, exp) => exp < nowMs);
  }

  /// 将当前 `_space.members` 全部已知非吊销设备种子化进合并引擎，防止引擎按 5 台上限计算时漏算主设备。
  void _seedKnownMemberDevicesToEngine() {
    for (final member in _space.members) {
      for (final dev in member.devices) {
        _mergeEngine.seedMemberDevice(dev);
      }
    }
  }

  /// 串行互斥执行配对/入房状态跃迁，严防并发双开或双扫击穿 1v1 单偶制排他锁。
  Future<T> _runExclusivePairingOp<T>(Future<T> Function() action) async {
    if (_pairingOpInFlight) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.pairingPendingLocked,
        message: '已有正在进行中的配对或设备加入操作，请稍候完成后重试',
        currentSpaceId: _space.spaceId,
        currentPartnerName: _space.partner?.displayName ?? '',
      );
    }
    _pairingOpInFlight = true;
    try {
      return await action();
    } finally {
      _pairingOpInFlight = false;
    }
  }

  /// 异步等待过期待配对空间清理原生密钥，消除过期清密与紧随新建配对之间的硬件锁竞态。
  Future<bool> _expireStalePendingPairingIfNeededAsync({
    bool notify = true,
  }) async {
    if (_space.pairingState != CouplePairingState.pairingPending) {
      return false;
    }
    final now = _nowMsProvider();
    final meta = _space.pendingInviteMeta;
    final expired = meta == null || meta.isExpiredAt(now);
    if (!expired) {
      return false;
    }
    final staleSpaceId = _space.spaceId;
    if (staleSpaceId.isNotEmpty) {
      await _tryNativeClearSpaceKey(staleSpaceId);
    }
    return _expireStalePendingPairingIfNeeded(notify: notify);
  }

  bool _isSpaceUnboundLocally(String spaceId) {
    final clean = spaceId.trim();
    if (clean.isEmpty) return false;
    final hash = SyncCryptoHelper.lanSpaceIdHash(clean);
    return _localUnboundSpaceHashes.contains(hash);
  }

  /// 检查当前 `pairingPending` 是否已超过 10 分钟有效期（或失去元信息的旧僵尸待配对），
  /// 若已过期则自动清理临时密钥锁并回落为 `solo`，彻底杜绝僵尸「火漆配对中」。
  bool expireStalePendingPairingIfNeeded({bool notify = true}) =>
      _expireStalePendingPairingIfNeeded(notify: notify);

  bool _expireStalePendingPairingIfNeeded({bool notify = true}) {
    if (_space.pairingState != CouplePairingState.pairingPending) {
      return false;
    }
    final now = _nowMsProvider();
    final meta = _space.pendingInviteMeta;
    final expired = meta == null || meta.isExpiredAt(now);
    if (!expired) {
      return false;
    }

    final staleSpaceId = _space.spaceId;
    if (staleSpaceId.isNotEmpty) {
      _expiredPendingSpaceIds.add(staleSpaceId);
      unawaited(_tryNativeClearSpaceKey(staleSpaceId));
    }
    if (meta != null && meta.challengeCode.isNotEmpty) {
      final digest = SyncCryptoHelper.computeInviteDigest(
        spaceId: meta.spaceId,
        challengeCode: meta.challengeCode,
      );
      _consumedInviteHashes[digest] = now;
    }
    _activePendingInvite = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    final meOnly = _space.me!;
    _space = _space.copyWith(
      spaceId: 'solo_$_myMemberId',
      members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
      pairingState: CouplePairingState.solo,
      spaceKeyId: '',
      spaceKeyFingerprint: '',
      safetyEmblems: const <SafetySealEmblem>[],
      safetyVerified: false,
      syncStatus: CoupleSyncStatus.soloOffline,
      transportKind: SyncTransportKind.none,
      clearExclusiveBindingLock: true,
      clearPendingInviteMeta: true,
    );
    if (notify) {
      _notify();
    }
    return true;
  }

  void _assertNotPairedForNewBinding(String actionLabel) {
    _expireStalePendingPairingIfNeeded(notify: false);
    if (_space.isPaired) {
      final partnerName = _space.partner?.displayName ?? 'Ta';
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.alreadyPaired,
        message:
            '当前已与「$partnerName」绑定在《${_space.spaceName}》，解除当前绑定前不可$actionLabel',
        currentSpaceId: _space.spaceId,
        currentPartnerName: partnerName,
      );
    }
  }

  /// 显式取消进行中的火漆待配对：立刻作废本次待配对码、释放临时锁并回落为 `solo`。
  Future<bool> cancelPendingPairing() async {
    _expireStalePendingPairingIfNeeded(notify: false);
    if (_space.isPaired) {
      final partnerName = _space.partner?.displayName ?? 'Ta';
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.alreadyPaired,
        message: '当前已完成双人绑定，请使用「体面解除绑定」而非取消待配对',
        currentSpaceId: _space.spaceId,
        currentPartnerName: partnerName,
      );
    }
    if (_space.pairingState != CouplePairingState.pairingPending) {
      return false;
    }
    final now = _nowMsProvider();
    final oldSpaceId = _space.spaceId;
    final meta = _space.pendingInviteMeta;
    if (meta != null && meta.challengeCode.isNotEmpty) {
      final digest = SyncCryptoHelper.computeInviteDigest(
        spaceId: meta.spaceId,
        challengeCode: meta.challengeCode,
      );
      _consumedInviteHashes[digest] = now;
    }
    await _tryNativeClearSpaceKey(oldSpaceId);
    _activePendingInvite = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    final meOnly = _space.me!;
    _space = _space.copyWith(
      spaceId: 'solo_$_myMemberId',
      members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
      pairingState: CouplePairingState.solo,
      spaceKeyId: '',
      spaceKeyFingerprint: '',
      safetyEmblems: const <SafetySealEmblem>[],
      safetyVerified: false,
      syncStatus: CoupleSyncStatus.soloOffline,
      transportKind: SyncTransportKind.none,
      clearExclusiveBindingLock: true,
      clearPendingInviteMeta: true,
    );
    _notify();
    return true;
  }

  void _resetEngineAndEphemeralForNewSpaceIfNeeded(String nextSpaceId) {
    final switchingFromOldSpace =
        _space.pairingState == CouplePairingState.unboundLocalCopy ||
        (_space.spaceId.isNotEmpty &&
            !_space.spaceId.startsWith('solo_') &&
            _space.spaceId != nextSpaceId);
    if (!switchingFromOldSpace) return;
    _mergeEngine.reset();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _pendingOutboundOps.clear();
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _latestCheckpoint = null;
    _coViewState = null;
    _discoveredPeers = const <SyncPeerPresence>[];
    _unverifiedRemoteUnbindSignal = null;
    _rawActivities.clear();
    _activitiesRevision++;
  }

  /// 发起火漆扫码配对邀请（纯本地生成二维码载荷，0 字节外联）。
  ///
  /// V11.2 单偶制排他锁：`paired` 态严禁新建邀请；若原 `pairingPending` 未过期而显式刷新，
  /// 先作废旧邀请并清理旧原生密钥再签发新邀请。
  Future<WaxPairingInvite> createWaxPairingInvite({
    String spaceName = '我们的记忆空间',
    int ttlMs = WaxPairingInvite.defaultTtlMs,
    String? customSpaceId,
  }) async {
    return _runExclusivePairingOp(() async {
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      _assertNotPairedForNewBinding('发起新的火漆配对邀请');
      final now = _nowMsProvider();
      _gcConsumedMaps(now);
      final clampedTtlMs = ttlMs <= 0
          ? WaxPairingInvite.defaultTtlMs
          : ttlMs.clamp(1, _maxPairingInviteTtlMs);

      final spaceId = (customSpaceId != null && customSpaceId.trim().isNotEmpty)
          ? customSpaceId.trim()
          : 'spc_${SyncCryptoHelper.randomTokenB64(12)}';
      SyncSecurityGuard.assertSafeText(spaceId, fieldPath: 'customSpaceId');
      SyncSecurityGuard.assertSafeText(spaceName, fieldPath: 'spaceName');
      if (_isSpaceUnboundLocally(spaceId)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.spaceUnboundTombstone,
          message: '该空间已解除绑定并记入墓碑，请使用全新空间标识发起配对',
          currentSpaceId: spaceId,
        );
      }

      // 先异步查询局域网信息与本机公钥，再执行清旧密与写新密，消除挂起期密钥与内存状态撕裂。
      final pubKey = await _tryNativeIdentityPublicKey();
      final lanInfo = await queryLocalLanAddress();

      // await 后二次校验排他锁，防止外部同步回调在等待期跃迁至 paired 态。
      _assertNotPairedForNewBinding('发起新的火漆配对邀请');

      // 若之前处于未过期的待配对态，先作废旧邀请并释放旧原生临时锁。
      if (_space.pairingState == CouplePairingState.pairingPending) {
        final oldMeta = _space.pendingInviteMeta;
        if (oldMeta != null && oldMeta.challengeCode.isNotEmpty) {
          final oldDigest = SyncCryptoHelper.computeInviteDigest(
            spaceId: oldMeta.spaceId,
            challengeCode: oldMeta.challengeCode,
          );
          _consumedInviteHashes[oldDigest] = now;
        }
        await _tryNativeClearSpaceKey(_space.spaceId);
      }

      _myPublicKeyB64 = pubKey;
      final sharedKey = SyncCryptoHelper.randomTokenB64(32);
      final challenge = SyncCryptoHelper.randomTokenB64(12);

      await _tryNativeStoreSpaceKey(spaceId, sharedKey);
      _resetEngineAndEphemeralForNewSpaceIfNeeded(spaceId);
      _spaceKeyMaterial = sharedKey;
      _hasActiveSpaceKey = true;

      final me = _space.me!;
      final updatedMe = me.copyWith(
        identityPublicKeyB64: pubKey,
        devices: me.devices
            .map(
              (d) => d.deviceId == _myDeviceId
                  ? d.copyWith(publicKeyB64: pubKey)
                  : d,
            )
            .toList(growable: false),
      );

      final expiresAtMs = now + clampedTtlMs;
      final challengeHash = SyncCryptoHelper.sha256Hex('$spaceId|$challenge');
      // 恢复句柄绝不含明文 sharedKey（严守 CoupleSpace.toJson() 零明文密钥红线）。
      final resumeHandle =
          'resume_v1:${SyncCryptoHelper.lanSpaceIdHash('$spaceId:$challenge')}';
      final pendingMeta = PendingPairingInviteMeta(
        spaceId: spaceId,
        spaceName: spaceName,
        challengeHash: challengeHash,
        challengeCode: challenge,
        createdAtMs: now,
        expiresAtMs: expiresAtMs,
        lanHost: lanInfo.host,
        lanPort: lanInfo.port,
        sealedPayloadForResume: resumeHandle,
      );

      _expiredPendingSpaceIds.remove(spaceId);
      _space = _space.copyWith(
        spaceId: spaceId,
        spaceName: spaceName,
        members: <CoupleMember>[updatedMe],
        pairingState: CouplePairingState.pairingPending,
        spaceKeyId:
            'sk_${SyncCryptoHelper.digestHex(sharedKey).substring(0, 12)}',
        spaceKeyVersion: 1,
        spaceKeyFingerprint: SyncCryptoHelper.digestHex(
          'fp:$spaceId:$sharedKey',
        ).substring(0, 16),
        syncStatus: CoupleSyncStatus.soloOffline,
        clearExclusiveBindingLock: true,
        pendingInviteMeta: pendingMeta,
      );
      _seedKnownMemberDevicesToEngine();

      final currentDev = updatedMe.findDevice(_myDeviceId)!;
      final invite = WaxPairingInvite(
        spaceId: spaceId,
        spaceName: spaceName,
        inviterMemberId: updatedMe.memberId,
        inviterDisplayName: updatedMe.displayName,
        inviterDeviceId: currentDev.deviceId,
        inviterDeviceName: currentDev.deviceName,
        inviterFormFactor: currentDev.formFactor,
        inviterPublicKeyB64: pubKey,
        sharedSpaceKeyMaterial: sharedKey,
        createdAtMs: now,
        expiresAtMs: expiresAtMs,
        challengeCode: challenge,
        lanHost: lanInfo.host,
        lanPort: lanInfo.port,
      );
      _activePendingInvite = invite;
      _notify();
      return invite;
    });
  }

  /// V11.2 加入方扫码接受邀请后，生成携带本机真实成员 ID、公钥、challengeCode 与防伪造 MAC 的双向握手回执码。
  PartnerPairingReceipt? buildPartnerPairingReceipt({
    String challengeCode = '',
    String lanHost = '',
    int lanPort = 0,
  }) {
    if (!_space.isPaired) return null;
    final me = _space.me;
    if (me == null) return null;
    final dev = me.findDevice(_myDeviceId);
    final effectiveChallenge = challengeCode.trim().isNotEmpty
        ? challengeCode.trim()
        : _lastAcceptedChallengeCode;
    final mac = (_spaceKeyMaterial.isNotEmpty && effectiveChallenge.isNotEmpty)
        ? SyncCryptoHelper.computePairingReceiptMac(
            spaceKeyMaterial: _spaceKeyMaterial,
            spaceId: _space.spaceId,
            challengeCode: effectiveChallenge,
            partnerMemberId: me.memberId,
            partnerPublicKeyB64: me.identityPublicKeyB64,
          )
        : '';
    return PartnerPairingReceipt(
      spaceId: _space.spaceId,
      partnerMemberId: me.memberId,
      partnerDisplayName: me.displayName,
      partnerDeviceId: dev?.deviceId ?? _myDeviceId,
      partnerDeviceName: dev?.deviceName ?? '我的设备',
      partnerFormFactor: dev?.formFactor ?? DeviceFormFactor.phone,
      partnerPublicKeyB64: me.identityPublicKeyB64,
      createdAtMs: _nowMsProvider(),
      challengeCode: effectiveChallenge,
      ackMac: mac,
      lanHost: lanHost,
      lanPort: lanPort,
    );
  }

  /// V11.2 异步版双向握手回执生成：支持冷启动内存零明文密钥时通过原生 Keystore HMAC 通道产出真 `ackMac`。
  Future<PartnerPairingReceipt?> buildPartnerPairingReceiptAsync({
    String challengeCode = '',
    String lanHost = '',
    int lanPort = 0,
  }) async {
    if (!_space.isPaired) return null;
    final me = _space.me;
    if (me == null) return null;
    final dev = me.findDevice(_myDeviceId);
    final effectiveChallenge = challengeCode.trim().isNotEmpty
        ? challengeCode.trim()
        : _lastAcceptedChallengeCode;
    final mac = effectiveChallenge.isEmpty
        ? ''
        : await _computePairingReceiptMacSafe(
            spaceId: _space.spaceId,
            challengeCode: effectiveChallenge,
            partnerMemberId: me.memberId,
            partnerPublicKeyB64: me.identityPublicKeyB64,
          );
    return PartnerPairingReceipt(
      spaceId: _space.spaceId,
      partnerMemberId: me.memberId,
      partnerDisplayName: me.displayName,
      partnerDeviceId: dev?.deviceId ?? _myDeviceId,
      partnerDeviceName: dev?.deviceName ?? '我的设备',
      partnerFormFactor: dev?.formFactor ?? DeviceFormFactor.phone,
      partnerPublicKeyB64: me.identityPublicKeyB64,
      createdAtMs: _nowMsProvider(),
      challengeCode: effectiveChallenge,
      ackMac: mac,
      lanHost: lanHost,
      lanPort: lanPort,
    );
  }

  /// V11.2 异步版回执验签与配对收口：支持真机冷启动零明文态调原生 Keystore `verifyPairingReceiptMac`
  /// 与 `sealExclusiveBindingPartner`，严防冷启恢复后跳过 MAC 验签或漏写硬件排他锁。
  Future<List<SafetySealEmblem>> completePairingWithReceiptAsync(
    PartnerPairingReceipt receipt,
  ) async {
    return _runExclusivePairingOp(() async {
      await _expireStalePendingPairingIfNeededAsync(notify: true);
      final now = _nowMsProvider();
      _gcConsumedMaps(now);
      _validatePendingReceiptPreconditions(receipt, now);

      final pendingMeta = _space.pendingInviteMeta;
      final challengeForMac = receipt.challengeCode.trim().isNotEmpty
          ? receipt.challengeCode.trim()
          : (pendingMeta?.challengeCode ?? '');
      if (challengeForMac.isNotEmpty) {
        if (receipt.ackMac.trim().isEmpty) {
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.challengeMismatch,
            message: '配对回执缺少完整性 MAC 签名，已拒绝疑似伪造回执',
            currentSpaceId: _space.spaceId,
          );
        }
        final macOk = await _verifyPairingReceiptMacSafe(
          spaceId: receipt.spaceId,
          challengeCode: challengeForMac,
          partnerMemberId: receipt.partnerMemberId,
          partnerPublicKeyB64: receipt.partnerPublicKeyB64,
          actualMac: receipt.ackMac,
        );
        if (!macOk) {
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.challengeMismatch,
            message: '配对回执完整性验签失败，已拦截疑似抢注或篡改回执',
            currentSpaceId: _space.spaceId,
          );
        }
      }

      // 先落盘原生硬件排他锁再提交内存状态，确保失败零撕裂。
      String nativeFp = '';
      if (_spaceKeyMaterial.isNotEmpty) {
        await _tryNativeStoreSpaceKey(
          _space.spaceId,
          _spaceKeyMaterial,
          partnerMemberId: receipt.partnerMemberId,
        );
      } else if (_hasActiveSpaceKey) {
        final sealed = await _tryNativeSealExclusiveBindingPartner(
          _space.spaceId,
          receipt.partnerMemberId,
        );
        if (!sealed.ok) {
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.alreadyPaired,
            message: '原生硬件排他锁更新失败，已阻断本次配对写入',
            currentSpaceId: _space.spaceId,
          );
        }
        nativeFp = sealed.spaceKeyFingerprint;
      }

      return _commitPairingWithPartnerInternal(
        partnerMemberId: receipt.partnerMemberId,
        partnerDisplayName: receipt.partnerDisplayName,
        partnerDeviceId: receipt.partnerDeviceId,
        partnerPublicKeyB64: receipt.partnerPublicKeyB64,
        partnerDeviceName: receipt.partnerDeviceName,
        partnerFormFactor: receipt.partnerFormFactor,
        nativeHardwareAlreadySealed: true,
        nativeFingerprintOverride: nativeFp,
      );
    });
  }

  void _validatePendingReceiptPreconditions(
    PartnerPairingReceipt receipt,
    int now,
  ) {
    if (_space.isPaired) {
      final partnerName = _space.partner?.displayName ?? 'Ta';
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.alreadyPaired,
        message:
            '当前已与「$partnerName」绑定在《${_space.spaceName}》，解除当前绑定前不可接受新的配对回执',
        currentSpaceId: _space.spaceId,
        currentPartnerName: partnerName,
      );
    }
    if (_space.pairingState != CouplePairingState.pairingPending) {
      if (_expiredPendingSpaceIds.contains(receipt.spaceId)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteExpired,
          message: '本次火漆配对邀请已过期，请重新生成邀请二维码',
          currentSpaceId: receipt.spaceId,
        );
      }
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.notPendingPairing,
        message: '当前没有进行中的火漆配对邀请，请先生成配对码',
        currentSpaceId: _space.spaceId,
      );
    }
    if (receipt.spaceId != _space.spaceId) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.challengeMismatch,
        message: '回执码对应的空间与当前邀请不匹配，请核对后重试',
        currentSpaceId: _space.spaceId,
      );
    }
    final pendingMeta = _space.pendingInviteMeta;
    if (pendingMeta != null) {
      if (pendingMeta.isExpiredAt(now)) {
        _expireStalePendingPairingIfNeeded(notify: true);
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteExpired,
          message: '火漆配对邀请已超过有效期，请重新生成邀请二维码',
          currentSpaceId: receipt.spaceId,
        );
      }
      if (pendingMeta.challengeCode.isNotEmpty) {
        final expectedChallenge = pendingMeta.challengeCode;
        final actualChallenge = receipt.challengeCode.trim();
        if (actualChallenge.isEmpty || actualChallenge != expectedChallenge) {
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.challengeMismatch,
            message: '配对回执校验码不匹配，疑似伪造或已失效的旧回执',
            currentSpaceId: _space.spaceId,
          );
        }
        final inviteDigest = SyncCryptoHelper.computeInviteDigest(
          spaceId: _space.spaceId,
          challengeCode: expectedChallenge,
        );
        if (_consumedInviteHashes.containsKey(inviteDigest)) {
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.inviteAlreadyConsumed,
            message: '该火漆配对邀请已被消费作废，不可重复核验',
            currentSpaceId: _space.spaceId,
          );
        }
      }
    }
  }

  /// V11.2 发起方通过伴侣真实回执码（LAN 自动回传或扫码/粘贴回执）完成配对，
  /// 强验 `pairingPending`、`spaceId`、10 分钟 TTL、`challengeCode` 与非空 `ackMac`（Fail-Closed）。
  List<SafetySealEmblem> completePairingWithReceipt(
    PartnerPairingReceipt receipt,
  ) {
    final now = _nowMsProvider();
    _gcConsumedMaps(now);
    _expireStalePendingPairingIfNeeded(notify: true);
    _validatePendingReceiptPreconditions(receipt, now);

    final pendingMeta = _space.pendingInviteMeta;
    final challengeForMac = receipt.challengeCode.trim().isNotEmpty
        ? receipt.challengeCode.trim()
        : (pendingMeta?.challengeCode ?? '');
    if (challengeForMac.isNotEmpty) {
      final cleanMac = receipt.ackMac.trim();
      if (cleanMac.isEmpty) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.challengeMismatch,
          message: '配对回执缺少完整性 MAC 签名，已拒绝疑似抢注或伪造回执',
          currentSpaceId: _space.spaceId,
        );
      }
      if (_spaceKeyMaterial.isEmpty) {
        // 冷启动零明文态下同步接口无法调用异步原生 Keystore HMAC 校验，必须 Fail-Closed 拒绝放行。
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.challengeMismatch,
          message: '当前处于冷启密钥保护态，请通过异步安全回执通道完成 MAC 验签',
          currentSpaceId: _space.spaceId,
        );
      }
      final validMac = SyncCryptoHelper.verifyPairingReceiptMac(
        spaceKeyMaterial: _spaceKeyMaterial,
        spaceId: receipt.spaceId,
        challengeCode: challengeForMac,
        partnerMemberId: receipt.partnerMemberId,
        partnerPublicKeyB64: receipt.partnerPublicKeyB64,
        actualMac: cleanMac,
      );
      if (!validMac) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.challengeMismatch,
          message: '配对回执完整性验签失败，已拦截疑似抢注或篡改回执',
          currentSpaceId: _space.spaceId,
        );
      }
    }

    return completePairingWithPartner(
      partnerMemberId: receipt.partnerMemberId,
      partnerDisplayName: receipt.partnerDisplayName,
      partnerDeviceId: receipt.partnerDeviceId,
      partnerPublicKeyB64: receipt.partnerPublicKeyB64,
      partnerDeviceName: receipt.partnerDeviceName,
      partnerFormFactor: receipt.partnerFormFactor,
    );
  }

  /// V11.2 生成同一成员名下第二台设备（如本人手机→横屏平板）的真实扫码授权载荷：
  /// 默认 5 分钟 TTL、携带一次性 `authNonce` 与主成员身份公钥，并支持冷启动无明文密钥时短时安全从 Keystore 导出。
  Future<SameAccountDeviceAuthPayload?> createSameAccountDeviceAuthPayload({
    int ttlMs = SameAccountDeviceAuthPayload.defaultTtlMs,
  }) async {
    if (!_space.isPaired || !hasActiveSpaceKey) return null;
    final me = _space.me;
    if (me == null) return null;
    if (me.devices.length >= CoupleMember.maxDevicesPerMember) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.deviceLimitReached,
        message:
            '当前账号已达单成员最多 ${CoupleMember.maxDevicesPerMember} 台设备上限，请先移除闲置设备',
        currentSpaceId: _space.spaceId,
        currentPartnerName: _space.partner?.displayName ?? 'Ta',
      );
    }

    var keyForExport = _spaceKeyMaterial;
    if (keyForExport.isEmpty && _hasActiveSpaceKey) {
      keyForExport = await _tryNativeExportSpaceKeyForDeviceAuth(
        _space.spaceId,
      );
    }
    if (keyForExport.isEmpty) return null;

    final partner = _space.partner;
    if (partner == null || partner.memberId.trim().isEmpty) return null;
    final now = _nowMsProvider();
    final clampedTtlMs = ttlMs <= 0
        ? SameAccountDeviceAuthPayload.defaultTtlMs
        : ttlMs.clamp(1, _maxDeviceAuthTtlMs);
    final lanInfo = await queryLocalLanAddress();
    final authNonce = SyncCryptoHelper.randomTokenB64(16);
    final expiresAtMs = now + clampedTtlMs;
    _issuedDeviceAuthNonces[authNonce] = expiresAtMs;
    _schedulePersist();
    return SameAccountDeviceAuthPayload(
      spaceId: _space.spaceId,
      spaceName: _space.spaceName,
      memberId: me.memberId,
      displayName: me.displayName,
      sharedSpaceKeyMaterial: keyForExport,
      createdAtMs: now,
      expiresAtMs: expiresAtMs,
      authNonce: authNonce,
      maxUses: 1,
      memberPrimaryPublicKeyB64: me.identityPublicKeyB64,
      partnerMemberId: partner.memberId,
      partnerDisplayName: partner.displayName,
      partnerPublicKeyB64: partner.identityPublicKeyB64,
      lanHost: lanInfo.host,
      lanPort: lanInfo.port,
    );
  }

  /// V11.2 第二台设备扫描同账号授权码后，无缝加入同一成员名下（不占伴侣名额）：
  /// - 已配对/待配对态严格拒绝覆写；
  /// - 校验 TTL、解绑墓碑、一次性 `authNonce`；
  /// - 使用空间级主成员公钥保持 4 枚安全纹章与主设备 100% 一致；
  /// - 自动发出 `deviceAnnounce` 操作，使伴侣端与主设备透明感知新增设备。
  Future<void> joinAsMyAdditionalDevice(
    SameAccountDeviceAuthPayload payload, {
    required String deviceName,
    required DeviceFormFactor formFactor,
  }) async {
    return _runExclusivePairingOp(() async {
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      _assertNotPairedForNewBinding('加入其他空间的多设备授权');
      if (_space.pairingState == CouplePairingState.pairingPending) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.pairingPendingLocked,
          message: '你有一份待完成的火漆配对邀请，请先取消当前待配对后再接入本人第二台设备',
          currentSpaceId: _space.spaceId,
        );
      }

      final now = _nowMsProvider();
      _gcConsumedMaps(now);
      if (payload.isExpiredAt(now) ||
          payload.createdAtMs <= 0 ||
          payload.createdAtMs > now + _maxFutureClockSkewMs ||
          payload.expiresAtMs - payload.createdAtMs > _maxDeviceAuthTtlMs) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteExpired,
          message: '设备授权二维码已过期或时间戳异常，请在主设备重新生成',
          currentSpaceId: payload.spaceId,
        );
      }
      if (_isSpaceUnboundLocally(payload.spaceId)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.spaceUnboundTombstone,
          message: '该空间已解除绑定并记入解绑墓碑，授权码已永久失效',
          currentSpaceId: payload.spaceId,
        );
      }
      final cleanNonce = payload.authNonce.trim();
      if (cleanNonce.isEmpty) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.deviceAuthAlreadyUsed,
          message: '设备授权码缺少一次性防重放凭证，已拒绝接入',
          currentSpaceId: payload.spaceId,
        );
      }
      if (_consumedDeviceAuthNonces.containsKey(cleanNonce)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.deviceAuthAlreadyUsed,
          message: '该设备授权码已使用并作废，请在主设备重新生成',
          currentSpaceId: payload.spaceId,
        );
      }

      if (payload.spaceId.trim().isEmpty ||
          payload.memberId.trim().isEmpty ||
          payload.sharedSpaceKeyMaterial.trim().isEmpty ||
          payload.partnerMemberId.trim().isEmpty) {
        throw ArgumentError('多设备授权载荷缺少空间标识、成员标识、伴侣标识或密钥材料');
      }
      if (payload.partnerMemberId.trim() == payload.memberId.trim()) {
        throw StateError('伴侣成员 ID 不能与本人相同');
      }

      SyncSecurityGuard.assertSafeText(payload.spaceId, fieldPath: 'spaceId');
      SyncSecurityGuard.assertSafeText(
        payload.spaceName,
        fieldPath: 'spaceName',
      );
      SyncSecurityGuard.assertSafeText(payload.memberId, fieldPath: 'memberId');
      SyncSecurityGuard.assertSafeText(
        payload.displayName,
        fieldPath: 'displayName',
      );
      SyncSecurityGuard.assertSafeText(
        payload.partnerMemberId,
        fieldPath: 'partnerMemberId',
      );
      if (payload.partnerDisplayName.trim().isNotEmpty) {
        SyncSecurityGuard.assertSafeText(
          payload.partnerDisplayName,
          fieldPath: 'partnerDisplayName',
        );
      }
      SyncSecurityGuard.assertSafeText(deviceName, fieldPath: 'deviceName');

      final devicePubKey = await _tryNativeIdentityPublicKey();
      final primaryMemberPubKey =
          payload.memberPrimaryPublicKeyB64.trim().isNotEmpty
          ? payload.memberPrimaryPublicKeyB64.trim()
          : devicePubKey;

      // await 后二次校验排他锁
      _assertNotPairedForNewBinding('加入其他空间的多设备授权');
      if (_space.pairingState == CouplePairingState.pairingPending) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.pairingPendingLocked,
          message: '你有一份待完成的火漆配对邀请，请先取消当前待配对后再接入本人第二台设备',
          currentSpaceId: _space.spaceId,
        );
      }

      await _tryNativeStoreSpaceKey(
        payload.spaceId,
        payload.sharedSpaceKeyMaterial,
        partnerMemberId: payload.partnerMemberId,
      );

      _resetEngineAndEphemeralForNewSpaceIfNeeded(payload.spaceId);
      _myMemberId = payload.memberId;
      _myPublicKeyB64 = primaryMemberPubKey;
      _spaceKeyMaterial = payload.sharedSpaceKeyMaterial;
      _hasActiveSpaceKey = true;

      _consumedDeviceAuthNonces[cleanNonce] = now;
      _consumedDeviceAuthNonceOwners[cleanNonce] = _myDeviceId;

      final resolvedDeviceName = deviceName.trim().isEmpty
          ? '我的${formFactor.label}'
          : deviceName.trim();
      final thisDevice = SyncDevice(
        deviceId: _myDeviceId,
        memberId: _myMemberId,
        deviceName: resolvedDeviceName,
        formFactor: formFactor,
        publicKeyB64: devicePubKey,
        addedAtMs: now,
        lastSeenAtMs: now,
        isCurrentDevice: true,
        isOnline: true,
        appVersion: '11.2.0',
      );
      final me = CoupleMember(
        memberId: _myMemberId,
        role: CoupleMemberRole.me,
        displayName: payload.displayName,
        identityPublicKeyB64: primaryMemberPubKey,
        joinedAtMs: now,
        safetyVerified: true,
        devices: <SyncDevice>[thisDevice],
      );
      final partner = CoupleMember(
        memberId: payload.partnerMemberId.trim(),
        role: CoupleMemberRole.partner,
        displayName: payload.partnerDisplayName.isEmpty
            ? 'Ta'
            : payload.partnerDisplayName,
        identityPublicKeyB64: payload.partnerPublicKeyB64,
        joinedAtMs: now,
        safetyVerified: true,
      );
      final members = <CoupleMember>[me, partner];
      var emblems = const <SafetySealEmblem>[];
      if (payload.partnerPublicKeyB64.isNotEmpty) {
        emblems = SyncCryptoHelper.deriveSafetyEmblems(
          spaceId: payload.spaceId,
          publicKeyA: primaryMemberPubKey,
          publicKeyB: payload.partnerPublicKeyB64,
        );
      }

      final bindingLock = ExclusiveBindingLock(
        lockedSpaceId: payload.spaceId,
        lockedPartnerMemberId: partner.memberId,
        lockedPartnerName: partner.displayName,
        lockedAtMs: now,
      );

      _space = _space.copyWith(
        spaceId: payload.spaceId,
        spaceName: payload.spaceName,
        members: members,
        pairingState: CouplePairingState.paired,
        spaceKeyId:
            'sk_${SyncCryptoHelper.digestHex(_spaceKeyMaterial).substring(0, 12)}',
        spaceKeyVersion: 1,
        spaceKeyFingerprint: SyncCryptoHelper.digestHex(
          'fp:${payload.spaceId}:$_spaceKeyMaterial',
        ).substring(0, 16),
        safetyEmblems: emblems,
        safetyVerified: true,
        syncStatus: CoupleSyncStatus.pairedIdle,
        clearUnboundAtMs: true,
        clearPartnerUnboundNotice: true,
        exclusiveBindingLock: bindingLock,
        clearPendingInviteMeta: true,
      );
      _seedKnownMemberDevicesToEngine();
      _attentionReason = null;

      // 透明同步公示给伴侣与主设备：广播 deviceAnnounce 操作并写入动态审计流。
      final announceOp = _buildLocalOp(
        type: SyncOpType.deviceAnnounce,
        entityId: thisDevice.deviceId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'memberId': _myMemberId,
          'memberDisplayName': me.displayName,
          'deviceId': thisDevice.deviceId,
          'deviceName': thisDevice.deviceName,
          'formFactor': thisDevice.formFactor.storageValue,
          'publicKeyB64': thisDevice.publicKeyB64,
          'addedAtMs': now,
          'appVersion': thisDevice.appVersion,
          'authNonce': cleanNonce,
        },
      );
      _recordActivity(
        kind: CoupleActivityKind.deviceJoined,
        actorMemberId: _myMemberId,
        summaryText: '接入了本人设备「${thisDevice.deviceName}（${formFactor.label}）」',
        atMs: now,
        opId: announceOp.opId,
      );
      await _commitLocalOp(announceOp);
    });
  }

  /// 伴侣侧扫码接受火漆邀请，完成双人配对并派生 4 枚确定性安全纹章。
  ///
  /// V11.2 排他铁锁：`paired` / 未过期 `pairingPending` / 解绑墓碑 / 已消费作废邀请一律拒绝。
  Future<List<SafetySealEmblem>> acceptWaxPairingInvite(
    WaxPairingInvite invite, {
    String? myDisplayName,
  }) async {
    return _runExclusivePairingOp(() async {
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      _assertNotPairedForNewBinding('接受新的火漆配对邀请');
      if (_space.pairingState == CouplePairingState.pairingPending) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.pairingPendingLocked,
          message: '你有一份待完成的火漆配对邀请，若要改为接受他人邀请，请先取消当前待配对',
          currentSpaceId: _space.spaceId,
        );
      }

      final now = _nowMsProvider();
      _gcConsumedMaps(now);
      if (invite.isExpiredAt(now) ||
          invite.createdAtMs <= 0 ||
          invite.createdAtMs > now + _maxFutureClockSkewMs ||
          invite.expiresAtMs - invite.createdAtMs > _maxPairingInviteTtlMs) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteExpired,
          message: '火漆配对邀请已超过有效期或时间戳异常，请伴侣重新生成',
          currentSpaceId: invite.spaceId,
        );
      }
      if (_isSpaceUnboundLocally(invite.spaceId)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.spaceUnboundTombstone,
          message: '该空间已解除绑定并记入墓碑，旧火漆邀请码不可复活重连',
          currentSpaceId: invite.spaceId,
        );
      }
      if (invite.inviterMemberId == _myMemberId) {
        throw StateError('不能与自己建立伴侣配对；如需添加第二台设备，请使用「添加我的设备」');
      }
      if (invite.spaceId.trim().isEmpty ||
          invite.sharedSpaceKeyMaterial.trim().isEmpty ||
          invite.inviterPublicKeyB64.trim().isEmpty ||
          invite.challengeCode.trim().isEmpty) {
        throw ArgumentError('火漆配对载荷缺少空间标识、挑战码、邀请方公钥或密钥材料');
      }
      final inviteDigest = SyncCryptoHelper.computeInviteDigest(
        spaceId: invite.spaceId,
        challengeCode: invite.challengeCode,
      );
      if (_consumedInviteHashes.containsKey(inviteDigest)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteAlreadyConsumed,
          message: '该火漆配对邀请码已被消费作废，不可重复扫码使用',
          currentSpaceId: invite.spaceId,
        );
      }

      SyncSecurityGuard.assertSafeText(
        invite.spaceId,
        fieldPath: 'invite.spaceId',
      );
      SyncSecurityGuard.assertSafeText(
        invite.spaceName,
        fieldPath: 'invite.spaceName',
      );
      SyncSecurityGuard.assertSafeText(
        invite.inviterMemberId,
        fieldPath: 'invite.inviterMemberId',
      );
      SyncSecurityGuard.assertSafeText(
        invite.inviterDeviceId,
        fieldPath: 'invite.inviterDeviceId',
      );
      SyncSecurityGuard.assertSafeText(
        invite.inviterDisplayName,
        fieldPath: 'invite.inviterDisplayName',
      );
      SyncSecurityGuard.assertSafeText(
        invite.inviterDeviceName,
        fieldPath: 'invite.inviterDeviceName',
      );
      if (myDisplayName != null) {
        SyncSecurityGuard.assertSafeText(
          myDisplayName,
          fieldPath: 'myDisplayName',
        );
      }

      final pubKey = await _tryNativeIdentityPublicKey();
      // await 后二次校验排他锁
      _assertNotPairedForNewBinding('接受新的火漆配对邀请');
      if (_space.pairingState == CouplePairingState.pairingPending) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.pairingPendingLocked,
          message: '你有一份待完成的火漆配对邀请，若要改为接受他人邀请，请先取消当前待配对',
          currentSpaceId: _space.spaceId,
        );
      }

      await _tryNativeStoreSpaceKey(
        invite.spaceId,
        invite.sharedSpaceKeyMaterial,
        partnerMemberId: invite.inviterMemberId,
      );
      _resetEngineAndEphemeralForNewSpaceIfNeeded(invite.spaceId);
      _myPublicKeyB64 = pubKey;
      _spaceKeyMaterial = invite.sharedSpaceKeyMaterial;
      _hasActiveSpaceKey = true;
      _consumedInviteHashes[inviteDigest] = now;
      _lastAcceptedChallengeCode = invite.challengeCode.trim();
      _activePendingInvite = null;

      final me = _space.me!.copyWith(
        displayName: myDisplayName?.trim().isNotEmpty == true
            ? myDisplayName!.trim()
            : _space.me!.displayName,
        identityPublicKeyB64: pubKey,
        devices: _space.me!.devices
            .map(
              (d) => d.deviceId == _myDeviceId
                  ? d.copyWith(publicKeyB64: pubKey)
                  : d,
            )
            .toList(growable: false),
      );

      final partnerDevice = SyncDevice(
        deviceId: invite.inviterDeviceId,
        memberId: invite.inviterMemberId,
        deviceName: invite.inviterDeviceName,
        formFactor: invite.inviterFormFactor,
        publicKeyB64: invite.inviterPublicKeyB64,
        addedAtMs: now,
        lastSeenAtMs: now,
        isCurrentDevice: false,
        isOnline: true,
      );
      final partner = CoupleMember(
        memberId: invite.inviterMemberId,
        role: CoupleMemberRole.partner,
        displayName: invite.inviterDisplayName,
        identityPublicKeyB64: invite.inviterPublicKeyB64,
        joinedAtMs: now,
        devices: <SyncDevice>[partnerDevice],
      );

      final emblems = SyncCryptoHelper.deriveSafetyEmblems(
        spaceId: invite.spaceId,
        publicKeyA: me.identityPublicKeyB64,
        publicKeyB: partner.identityPublicKeyB64,
      );

      final bindingLock = ExclusiveBindingLock(
        lockedSpaceId: invite.spaceId,
        lockedPartnerMemberId: partner.memberId,
        lockedPartnerName: partner.displayName,
        lockedAtMs: now,
      );

      _space = _space.copyWith(
        spaceId: invite.spaceId,
        spaceName: invite.spaceName,
        members: <CoupleMember>[me, partner],
        pairingState: CouplePairingState.paired,
        spaceKeyId:
            'sk_${SyncCryptoHelper.digestHex(_spaceKeyMaterial).substring(0, 12)}',
        spaceKeyVersion: 1,
        spaceKeyFingerprint: SyncCryptoHelper.digestHex(
          'fp:${invite.spaceId}:$_spaceKeyMaterial',
        ).substring(0, 16),
        safetyEmblems: emblems,
        safetyVerified: false,
        syncStatus: CoupleSyncStatus.pairedIdle,
        clearUnboundAtMs: true,
        clearPartnerUnboundNotice: true,
        exclusiveBindingLock: bindingLock,
        clearPendingInviteMeta: true,
      );
      _seedKnownMemberDevicesToEngine();
      _attentionReason = null;
      _notify();
      return emblems;
    });
  }

  /// 发起方确认伴侣加入，完成双人配对闭环并强制校验单偶制排他锁与最多 2 位成员上限。
  ///
  /// 仅允许在未过期的 `pairingPending` 态调用；`paired` 态（即使传入相同 `partnerMemberId`）、
  /// `solo` / `unboundLocalCopy` 态或待配对已过期时均严格拒绝。
  List<SafetySealEmblem> completePairingWithPartner({
    required String partnerMemberId,
    required String partnerDisplayName,
    required String partnerDeviceId,
    required String partnerPublicKeyB64,
    String partnerDeviceName = 'Ta 的设备',
    DeviceFormFactor partnerFormFactor = DeviceFormFactor.phone,
    String? sharedSpaceKeyMaterial,
  }) {
    return _commitPairingWithPartnerInternal(
      partnerMemberId: partnerMemberId,
      partnerDisplayName: partnerDisplayName,
      partnerDeviceId: partnerDeviceId,
      partnerPublicKeyB64: partnerPublicKeyB64,
      partnerDeviceName: partnerDeviceName,
      partnerFormFactor: partnerFormFactor,
      sharedSpaceKeyMaterial: sharedSpaceKeyMaterial,
      nativeHardwareAlreadySealed: false,
      nativeFingerprintOverride: '',
    );
  }

  List<SafetySealEmblem> _commitPairingWithPartnerInternal({
    required String partnerMemberId,
    required String partnerDisplayName,
    required String partnerDeviceId,
    required String partnerPublicKeyB64,
    String partnerDeviceName = 'Ta 的设备',
    DeviceFormFactor partnerFormFactor = DeviceFormFactor.phone,
    String? sharedSpaceKeyMaterial,
    required bool nativeHardwareAlreadySealed,
    required String nativeFingerprintOverride,
  }) {
    final now = _nowMsProvider();
    _gcConsumedMaps(now);
    _expireStalePendingPairingIfNeeded(notify: true);

    if (_space.isPaired) {
      final partnerName = _space.partner?.displayName ?? 'Ta';
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.alreadyPaired,
        message:
            '当前已与「$partnerName」绑定在《${_space.spaceName}》，解除当前绑定前拒绝覆写伴侣或加入第 3 位成员',
        currentSpaceId: _space.spaceId,
        currentPartnerName: partnerName,
      );
    }
    if (_space.pairingState != CouplePairingState.pairingPending) {
      if (_expiredPendingSpaceIds.contains(_space.spaceId)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteExpired,
          message: '火漆配对邀请已超过有效期，请重新发起配对',
          currentSpaceId: _space.spaceId,
        );
      }
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.notPendingPairing,
        message: '未发起火漆配对邀请，禁止直接写入伴侣绑定状态',
        currentSpaceId: _space.spaceId,
      );
    }
    final pendingMeta = _space.pendingInviteMeta;
    if (pendingMeta != null && pendingMeta.isExpiredAt(now)) {
      _expireStalePendingPairingIfNeeded(notify: true);
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.inviteExpired,
        message: '火漆配对邀请已过期，请重新生成二维码',
        currentSpaceId: _space.spaceId,
      );
    }
    if (_isSpaceUnboundLocally(_space.spaceId)) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.spaceUnboundTombstone,
        message: '该空间已记入解绑墓碑，无法完成配对',
        currentSpaceId: _space.spaceId,
      );
    }
    if (_space.members.length >= CoupleSpace.maxMembers) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.alreadyPaired,
        message: '双人空间最多仅允许 2 位成员，拒绝加入第 3 位成员',
        currentSpaceId: _space.spaceId,
        currentPartnerName: _space.partner?.displayName ?? 'Ta',
      );
    }
    if (partnerMemberId == _myMemberId) {
      throw StateError('伴侣成员 ID 不能与本人相同');
    }
    SyncSecurityGuard.assertSafeText(
      partnerMemberId,
      fieldPath: 'partnerMemberId',
    );
    SyncSecurityGuard.assertSafeText(
      partnerDisplayName,
      fieldPath: 'partnerDisplayName',
    );
    SyncSecurityGuard.assertSafeText(
      partnerDeviceId,
      fieldPath: 'partnerDeviceId',
    );
    SyncSecurityGuard.assertSafeText(
      partnerDeviceName,
      fieldPath: 'partnerDeviceName',
    );

    final prevSpaceSnapshot = _space;
    final prevPendingInvite = _activePendingInvite;

    if (sharedSpaceKeyMaterial != null && sharedSpaceKeyMaterial.isNotEmpty) {
      _spaceKeyMaterial = sharedSpaceKeyMaterial;
      _hasActiveSpaceKey = true;
    }

    if (pendingMeta != null && pendingMeta.challengeCode.isNotEmpty) {
      final inviteDigest = SyncCryptoHelper.computeInviteDigest(
        spaceId: _space.spaceId,
        challengeCode: pendingMeta.challengeCode,
      );
      _consumedInviteHashes[inviteDigest] = now;
    }
    _activePendingInvite = null;

    final spaceIdForSeal = _space.spaceId;
    if (!nativeHardwareAlreadySealed) {
      if (_spaceKeyMaterial.isNotEmpty) {
        unawaited(
          _tryNativeStoreSpaceKey(
            spaceIdForSeal,
            _spaceKeyMaterial,
            partnerMemberId: partnerMemberId,
          ).catchError((Object err) {
            if (_disposed) return;
            if (_space.spaceId == spaceIdForSeal && _space.isPaired) {
              _space = prevSpaceSnapshot;
              _activePendingInvite = prevPendingInvite;
              _setAttention('原生硬件排他锁写入失败，已自动回滚本次配对：$err');
            }
          }),
        );
      } else if (_hasActiveSpaceKey) {
        unawaited(
          _tryNativeSealExclusiveBindingPartner(
            spaceIdForSeal,
            partnerMemberId,
          ).then((sealed) {
            if (_disposed || _space.spaceId != spaceIdForSeal) return;
            if (!sealed.ok) {
              _space = prevSpaceSnapshot;
              _activePendingInvite = prevPendingInvite;
              _setAttention('原生硬件排他锁封存伴侣失败，已自动回滚本次配对');
              return;
            }
            if (sealed.spaceKeyFingerprint.isNotEmpty &&
                _space.spaceKeyFingerprint != sealed.spaceKeyFingerprint) {
              _space = _space.copyWith(
                spaceKeyFingerprint: sealed.spaceKeyFingerprint,
              );
              _notify();
            }
          }).catchError((Object err) {
            if (_disposed || _space.spaceId != spaceIdForSeal) return;
            _space = prevSpaceSnapshot;
            _activePendingInvite = prevPendingInvite;
            _setAttention('原生硬件排他锁封存伴侣异常，已自动回滚本次配对：$err');
          }),
        );
      }
    }

    final partnerDevice = SyncDevice(
      deviceId: partnerDeviceId,
      memberId: partnerMemberId,
      deviceName: partnerDeviceName,
      formFactor: partnerFormFactor,
      publicKeyB64: partnerPublicKeyB64,
      addedAtMs: now,
      lastSeenAtMs: now,
      isCurrentDevice: false,
      isOnline: true,
    );
    final partner = CoupleMember(
      memberId: partnerMemberId,
      role: CoupleMemberRole.partner,
      displayName: partnerDisplayName,
      identityPublicKeyB64: partnerPublicKeyB64,
      joinedAtMs: now,
      devices: <SyncDevice>[partnerDevice],
    );

    final me = _space.me!;
    final emblems = SyncCryptoHelper.deriveSafetyEmblems(
      spaceId: _space.spaceId,
      publicKeyA: me.identityPublicKeyB64,
      publicKeyB: partner.identityPublicKeyB64,
    );

    final bindingLock = ExclusiveBindingLock(
      lockedSpaceId: _space.spaceId,
      lockedPartnerMemberId: partner.memberId,
      lockedPartnerName: partner.displayName,
      lockedAtMs: now,
    );

    // 冷启零明文态绝不以空 _spaceKeyMaterial 覆写已持久化的真实 16-hex 指纹。
    final resolvedFingerprint = nativeFingerprintOverride.isNotEmpty
        ? nativeFingerprintOverride
        : (_spaceKeyMaterial.isNotEmpty
              ? SyncCryptoHelper.digestHex(
                  'fp:${_space.spaceId}:$_spaceKeyMaterial',
                ).substring(0, 16)
              : _space.spaceKeyFingerprint);

    _space = _space.copyWith(
      members: <CoupleMember>[me, partner],
      pairingState: CouplePairingState.paired,
      spaceKeyFingerprint: resolvedFingerprint,
      safetyEmblems: emblems,
      safetyVerified: false,
      syncStatus: CoupleSyncStatus.pairedIdle,
      clearUnboundAtMs: true,
      clearPartnerUnboundNotice: true,
      exclusiveBindingLock: bindingLock,
      clearPendingInviteMeta: true,
    );
    _seedKnownMemberDevicesToEngine();
    _attentionReason = null;
    _notify();
    return emblems;
  }

  /// 面对面核对 4 枚安全纹章验真（防中间人攻击）。
  bool verifySafetyEmblems(List<String> enteredEmblemCodes) {
    if (_space.safetyEmblems.length != 4 || enteredEmblemCodes.length != 4) {
      _setAttention('安全纹章数量不完整，请核对全部 4 枚纹章');
      return false;
    }
    for (var i = 0; i < 4; i++) {
      if (_space.safetyEmblems[i].code != enteredEmblemCodes[i].trim()) {
        _setAttention('安全纹章比对失配，疑似密钥异常或中间人干扰，已暂停自动信任');
        return false;
      }
    }

    final updatedMembers = _space.members
        .map((m) => m.copyWith(safetyVerified: true))
        .toList(growable: false);
    _attentionReason = null;
    _space = _space.copyWith(
      members: updatedMembers,
      safetyVerified: true,
      syncStatus: _deriveHealthyStatus(),
    );
    _notify();
    return true;
  }

  /// 为当前成员添加第二台授权设备（如手机 + 平板，不占用伴侣成员名额）。
  ///
  /// V11.2 强制约束单成员 `<= 5` 台设备，并在已配对态自动发出 `deviceAnnounce` 透明公示给伴侣端。
  SyncDevice addMyAdditionalDevice({
    required String deviceName,
    required DeviceFormFactor formFactor,
    String? deviceId,
    String? publicKeyB64,
  }) {
    SyncSecurityGuard.assertSafeText(deviceName, fieldPath: 'deviceName');
    if (deviceId != null) {
      SyncSecurityGuard.assertSafeText(deviceId, fieldPath: 'deviceId');
    }
    final now = _nowMsProvider();
    final me = _space.me!;
    final resolvedDeviceId = (deviceId != null && deviceId.trim().isNotEmpty)
        ? deviceId.trim()
        : 'dev_${SyncCryptoHelper.randomTokenB64(8)}';
    final alreadyExists = me.devices.any((d) => d.deviceId == resolvedDeviceId);
    if (!alreadyExists && me.devices.length >= CoupleMember.maxDevicesPerMember) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.deviceLimitReached,
        message:
            '单成员最多授权 ${CoupleMember.maxDevicesPerMember} 台设备，拒绝新增第 ${me.devices.length + 1} 台设备',
        currentSpaceId: _space.spaceId,
        currentPartnerName: _space.partner?.displayName ?? 'Ta',
      );
    }

    final newDevice = SyncDevice(
      deviceId: resolvedDeviceId,
      memberId: me.memberId,
      deviceName: deviceName,
      formFactor: formFactor,
      publicKeyB64: (publicKeyB64 != null && publicKeyB64.trim().isNotEmpty)
          ? publicKeyB64.trim()
          : SyncCryptoHelper.randomTokenB64(24),
      addedAtMs: now,
      lastSeenAtMs: now,
      isCurrentDevice: false,
      isOnline: true,
      appVersion: '11.2.0',
    );

    final updatedDevices = <SyncDevice>[
      ...me.devices.where((d) => d.deviceId != newDevice.deviceId),
      newDevice,
    ];
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == me.memberId
              ? m.copyWith(devices: updatedDevices)
              : m,
        )
        .toList(growable: false);

    _space = _space.copyWith(members: updatedMembers);
    String announceOpId = '';
    if (isPaired) {
      final announceOp = _buildLocalOp(
        type: SyncOpType.deviceAnnounce,
        entityId: newDevice.deviceId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'memberId': _myMemberId,
          'memberDisplayName': me.displayName,
          'deviceId': newDevice.deviceId,
          'deviceName': newDevice.deviceName,
          'formFactor': newDevice.formFactor.storageValue,
          'publicKeyB64': newDevice.publicKeyB64,
          'addedAtMs': now,
          'appVersion': newDevice.appVersion,
        },
      );
      announceOpId = announceOp.opId;
      _mergeEngine.applyOp(announceOp, throwOnSecurityViolation: false);
      _enqueueOutboundIfPaired(announceOp);
      unawaited(_tryImmediateFlush());
    }
    _recordActivity(
      kind: CoupleActivityKind.deviceJoined,
      actorMemberId: _myMemberId,
      summaryText: '绑定了新设备「$deviceName（${formFactor.label}）」',
      atMs: now,
      opId: announceOpId,
    );
    _notify();
    return newDevice;
  }

  /// 契约 E：单成员设备管理公开入口（供 Hub / 协作中心提供满 5 设备时的移除入口）。
  Future<bool> revokeMyDevice(String deviceId, {String reason = ''}) =>
      revokeMyAdditionalDevice(deviceId, reason: reason);

  /// 移除本成员名下一台非当前设备，并在已配对态向伴侣同步 `deviceRevoke` 审计通知与云端即刻踢断。
  Future<bool> revokeMyAdditionalDevice(
    String deviceId, {
    String reason = '',
  }) async {
    final cleanId = deviceId.trim();
    if (cleanId.isEmpty || cleanId == _myDeviceId) return false;
    final me = _space.me;
    if (me == null) return false;
    final target = me.findDevice(cleanId);
    if (target == null) return false;

    final now = _nowMsProvider();
    final updatedDevices = me.devices
        .where((d) => d.deviceId != cleanId)
        .toList(growable: false);
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == me.memberId
              ? m.copyWith(devices: updatedDevices)
              : m,
        )
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);

    if (isPaired) {
      final revokeOp = _buildLocalOp(
        type: SyncOpType.deviceRevoke,
        entityId: cleanId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'memberId': _myMemberId,
          'memberDisplayName': me.displayName,
          'deviceId': cleanId,
          'deviceName': target.deviceName,
          'revokedAtMs': now,
          if (reason.trim().isNotEmpty) 'reason': reason.trim(),
        },
      );
      await _commitLocalOp(revokeOp);
      final activeTransport = _transport;
      if (activeTransport != null) {
        unawaited(
          activeTransport
              .revokeRemoteDevice(
                spaceId: _space.spaceId,
                targetDeviceId: cleanId,
                reason: reason,
              )
              .catchError((Object _) => false),
        );
      }
    } else {
      _notify();
    }
    return true;
  }

  /// 体面解绑：
  /// 1. 在断开传输与销毁主密钥**之前**，用当前有效主密钥加密签发不可伪造 `spaceUnbind` 操作，
  ///    并在 [notifyTimeout]（默认 `2.5s`）内尽力推送给伴侣（LAN/Cloud 毫秒送达、WebDAV 持久化落盘）；
  /// 2. 登记旧空间哈希墓碑通知原生局域网通道（日后原伴侣重连明确回 `410 SPACE_UNBOUND`）；
  /// 3. 随后断开通道、清零密钥材料、恢复 0 外联休眠，并 100% 完整保留本地照片/交换日记/批注/百事志副本。
  Future<void> gracefulUnbind({
    bool keepCompleteLocalCopy = true,
    Duration notifyTimeout = const Duration(milliseconds: 2500),
    String reason = '',
  }) {
    final inFlight = _unbindInFlight;
    if (inFlight != null) return inFlight;
    final future = _gracefulUnbindImpl(
      keepCompleteLocalCopy: keepCompleteLocalCopy,
      notifyTimeout: notifyTimeout,
      reason: reason,
    );
    _unbindInFlight = future;
    return future.whenComplete(() {
      if (identical(_unbindInFlight, future)) {
        _unbindInFlight = null;
      }
    });
  }

  Future<void> _gracefulUnbindImpl({
    required bool keepCompleteLocalCopy,
    required Duration notifyTimeout,
    required String reason,
  }) async {
    final now = _nowMsProvider();
    final oldSpaceId = _space.spaceId;
    final oldSpaceName = _space.spaceName;
    final wasPaired = isPaired;
    final meOnly = _space.me!;
    final activeTransportSnapshot = _transport;

    if (wasPaired && oldSpaceId.isNotEmpty) {
      // 第 1 步（先发解绑信封，再断网清密钥）：确保在线伴侣实时感知、离线伴侣重连拉取可感知。
      // V11.2 冷启动修复：使用 hasActiveSpaceKey 驱动原生 Keystore 加密发包，不再因内存明文为空静默跳过！
      if (activeTransportSnapshot != null && hasActiveSpaceKey) {
        final unbindOp = _buildLocalOp(
          type: SyncOpType.spaceUnbind,
          entityId: oldSpaceId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'spaceId': oldSpaceId,
            'spaceTitle': oldSpaceName,
            'initiatorMemberId': _myMemberId,
            'initiatorDisplayName': meOnly.displayName,
            'unboundAtMs': now,
            'keepCompleteLocalCopy': keepCompleteLocalCopy,
            'reason': reason,
          },
        );
        if (SyncSecurityGuard.validateOp(unbindOp).isAllowed) {
          _mergeEngine.applyOp(unbindOp, throwOnSecurityViolation: false);
          try {
            final envelope = await _sealEnvelope(<SyncOp>[unbindOp]);
            await activeTransportSnapshot
                .pushEnvelopes(<SyncEnvelopeV1>[envelope])
                .timeout(notifyTimeout);
          } catch (_) {
            // 推送失败或超时绝不阻塞本地体面解绑；由上行解绑接口与墓碑兜底。
          }
        }
      }

      // 第 1.5 步（断连与清密钥前）：计算 E2EE 解绑证明与 WebDAV 密文墓碑，调用上行 notifySpaceUnbound 钩子
      // （触发 Cloud `POST /v1/spaces/{spaceId}/unbind` 持久化解绑证明并广播 WS，或 WebDAV 写加密墓碑）。
      if (activeTransportSnapshot != null) {
        String unbindProof = '';
        Uint8List? encryptedTombstoneBytes;
        if (hasActiveSpaceKey) {
          try {
            unbindProof = await _computeCloudUnbindProofSafe(
              spaceId: oldSpaceId,
              unboundByMemberId: _myMemberId,
              unboundAtMs: now,
            );
          } catch (_) {}
          if (activeTransportSnapshot.kind == SyncTransportKind.webdav) {
            try {
              final plainTombstone = Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'protocolVersion': kCoupleSyncProtocolVersion,
                    'status': RemoteUnbindSignal.errorCodeSpaceUnbound,
                    'spaceId': oldSpaceId,
                    'spaceIdHash': SyncCryptoHelper.lanSpaceIdHash(oldSpaceId),
                    'initiatorMemberId': _myMemberId,
                    'initiatorDisplayName': meOnly.displayName,
                    'unboundAtMs': now,
                    'reason': reason,
                    if (unbindProof.isNotEmpty) 'unbindProof': unbindProof,
                  }),
                ),
              );
              encryptedTombstoneBytes = await encryptMediaBlob(
                blobHash: SyncCryptoHelper.sha256Hex(
                  'withyou:v11.2:webdav_unbind_tombstone|${oldSpaceId.trim()}',
                ),
                plainBytes: plainTombstone,
              );
            } catch (_) {}
          }
        }
        try {
          await activeTransportSnapshot
              .notifySpaceUnbound(
                spaceId: oldSpaceId,
                initiatorMemberId: _myMemberId,
                initiatorDisplayName: meOnly.displayName,
                unboundAtMs: now,
                reason: reason,
                unbindProof: unbindProof,
                encryptedTombstoneBytes: encryptedTombstoneBytes,
              )
              .timeout(notifyTimeout);
        } catch (_) {
          // 网络不可达或超时绝不阻塞体面解绑收口。
        }
      }

      // 第 2 步：通知原生局域网通道登记已解绑空间哈希墓碑（必含 spaceId 派生 unbindKey 签发 410 HMAC 证明）。
      await _tryNativeMarkSpaceUnboundTombstone(oldSpaceId);
    }

    // 第 3 步：断开连接、销毁旧主密钥与排他锁、清理待发队列并完整保留本地回忆副本。
    await disconnectTransport(disposeTransport: true);
    await _tryNativeClearSpaceKey(oldSpaceId);
    _pendingOutboundOps.clear();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _unverifiedRemoteUnbindSignal = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _coViewState = null;
    _discoveredPeers = const <SyncPeerPresence>[];
    _attentionReason = null;

    if (!keepCompleteLocalCopy) {
      _mergeEngine.reset();
    }

    _space = _space.copyWith(
      members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
      pairingState: CouplePairingState.unboundLocalCopy,
      spaceKeyId: '',
      spaceKeyFingerprint: '',
      safetyEmblems: const <SafetySealEmblem>[],
      safetyVerified: false,
      syncStatus: CoupleSyncStatus.soloOffline,
      transportKind: SyncTransportKind.none,
      unboundAtMs: now,
      clearPartnerUnboundNotice: true,
      clearExclusiveBindingLock: true,
      clearPendingInviteMeta: true,
    );

    _recordActivity(
      kind: CoupleActivityKind.spaceUnbound,
      actorMemberId: _myMemberId,
      summaryText: keepCompleteLocalCopy
          ? '已体面解绑双人空间，完整记忆副本已安全留存在本地'
          : '已解绑双人空间',
      atMs: now,
    );
    _notify();
  }

  // ==================== 传输通道连接、省流策略与流量审计 ====================

  /// 切换 3 档省流同步策略（默认 `fastSaver`）。
  void setBandwidthPolicy(SyncBandwidthPolicy policy) {
    if (_space.bandwidthPolicy == policy) return;
    _space = _space.copyWith(bandwidthPolicy: policy);
    _notify();
  }

  /// 连接可插拔传输通道。
  ///
  /// 安全红线：若当前处于单人未配对或已解绑态，严格拒绝联网并返回 `false`，保证 0 字节外联。
  Future<bool> connectTransport(
    CoupleSyncTransport transport, {
    SyncTransportConfig? configOverride,
  }) async {
    if (!isPaired || _disposed) {
      // 严守单人未配对 0 外联铁律：绝不调用 transport.connect。
      return false;
    }
    final previousConnect = _connectTransportInFlight;
    if (previousConnect != null) {
      try {
        await previousConnect;
      } catch (_) {}
    }
    if (!isPaired || _disposed) return false;

    final future = _connectTransportImpl(
      transport,
      configOverride: configOverride,
    );
    _connectTransportInFlight = future;
    return future.whenComplete(() {
      if (identical(_connectTransportInFlight, future)) {
        _connectTransportInFlight = null;
      }
    });
  }

  Future<bool> _connectTransportImpl(
    CoupleSyncTransport transport, {
    SyncTransportConfig? configOverride,
  }) async {
    if (!isPaired || _disposed) {
      return false;
    }

    await disconnectTransport();
    _transport = transport;
    _unverifiedRemoteUnbindSignal = null;

    _trafficSub = transport.trafficEvents.listen((event) {
      _trafficAudit = _trafficAudit.record(
        event.toAuditEntry(),
        isSoloMode: !isPaired,
      );
      _notify();
    });

    _connStateSub = transport.connectionStateStream.listen((state) {
      _handleTransportConnectionState(state);
    });

    _peersSub = transport.discoveredPeers.listen((peers) {
      _discoveredPeers = List<SyncPeerPresence>.unmodifiable(peers);
      _notify();
    });

    _envelopeSub = transport.inboundEnvelopes.listen((envelope) {
      unawaited(_handleInboundEnvelope(envelope, fromOfflinePull: false));
    });

    _coViewSub = transport.inboundCoViewSignals.listen((signal) {
      _applyInboundCoViewSignal(signal);
    });

    _remoteUnbindSub = transport.remoteUnbindSignals.listen((signal) {
      unawaited(_handleRemoteUnbindSignal(signal));
    });

    final currentDev = _space.me!.findDevice(_myDeviceId);
    final partnerMemberId = _space.partner?.memberId.trim() ?? '';
    final baseConfig =
        configOverride ??
        SyncTransportConfig(
          spaceId: _space.spaceId,
          memberId: _myMemberId,
          deviceId: _myDeviceId,
          deviceName: currentDev?.deviceName ?? '我的设备',
          bandwidthPolicy: _space.bandwidthPolicy,
        );
    final mergedExtra = <String, Object?>{
      ...baseConfig.extra,
      if (partnerMemberId.isNotEmpty &&
          (baseConfig.extra['partnerMemberId'] as String?)?.trim().isNotEmpty !=
              true)
        'partnerMemberId': partnerMemberId,
      if (transport.kind == SyncTransportKind.webdav &&
          _canFallbackToPureMemoryCrypto &&
          _spaceKeyMaterial.isNotEmpty &&
          (baseConfig.extra['spaceKeyMaterial'] as String?)?.isNotEmpty != true)
        'spaceKeyMaterial': _spaceKeyMaterial,
    };
    final config = SyncTransportConfig(
      spaceId: baseConfig.spaceId,
      memberId: baseConfig.memberId,
      deviceId: baseConfig.deviceId,
      deviceName: baseConfig.deviceName,
      endpointUrl: baseConfig.endpointUrl,
      lanHost: baseConfig.lanHost,
      lanPort: baseConfig.lanPort,
      webdavBaseUrl: baseConfig.webdavBaseUrl,
      webdavUsername: baseConfig.webdavUsername,
      webdavRootPath: baseConfig.webdavRootPath,
      cloudBaseUrl: baseConfig.cloudBaseUrl,
      sessionToken: baseConfig.sessionToken,
      bandwidthPolicy: baseConfig.bandwidthPolicy,
      onWifi: baseConfig.onWifi,
      extra: mergedExtra,
    );

    bool ok;
    try {
      ok = await transport.connect(config);
    } catch (_) {
      if (identical(_transport, transport)) {
        await disconnectTransport(
          disposeTransport: false,
          preserveSavedTransportKind: true,
        );
      }
      return false;
    }

    // 若建连握手期间已触发 410 SPACE_UNBOUND 墓碑收口，先等待收口彻底完成且绝不覆写状态。
    if (_remoteUnbindInFlight != null) {
      await _remoteUnbindInFlight;
    }
    if (!isPaired || _disposed || !identical(_transport, transport)) {
      return false;
    }
    if (!ok) {
      await disconnectTransport(
        disposeTransport: false,
        preserveSavedTransportKind: true,
      );
      return false;
    }

    final savedWebdavUrl =
        (config.webdavBaseUrl ??
                (transport.kind == SyncTransportKind.webdav
                    ? config.endpointUrl
                    : null))
            ?.trim();
    final savedCloudUrl =
        (config.cloudBaseUrl ??
                (transport.kind == SyncTransportKind.cloud
                    ? config.endpointUrl
                    : null))
            ?.trim();
    final savedWebdavRoot =
        ((config.extra['webdavRootPath'] as String?) ??
                (config.extra['webdavRoot'] as String?) ??
                config.webdavRootPath)
            .trim();
    final savedWebdavUser =
        (config.webdavUsername ?? (config.extra['webdavUser'] as String?))
            ?.trim();
    rememberTransportMeta(<String, dynamic>{
      if (config.lanHost != null && config.lanHost!.trim().isNotEmpty)
        'lanHost': config.lanHost!.trim(),
      if (config.lanPort != null && config.lanPort! >= 1024)
        'lanPort': config.lanPort!,
      if (config.endpointUrl != null && config.endpointUrl!.trim().isNotEmpty)
        'endpointUrl': config.endpointUrl!.trim(),
      if (savedWebdavUrl != null && savedWebdavUrl.isNotEmpty)
        'webdavUrl': savedWebdavUrl,
      if (savedCloudUrl != null && savedCloudUrl.isNotEmpty)
        'cloudUrl': savedCloudUrl,
      if (savedWebdavRoot.isNotEmpty) 'webdavRoot': savedWebdavRoot,
      if (savedWebdavRoot.isNotEmpty) 'webdavRootPath': savedWebdavRoot,
      if (savedWebdavUser != null && savedWebdavUser.isNotEmpty)
        'webdavUser': savedWebdavUser,
      if (config.extra['allowPrivateLanHttps'] is bool)
        'allowPrivateLanHttps': config.extra['allowPrivateLanHttps'],
    });
    _space = _space.copyWith(
      transportKind: transport.kind,
      syncStatus: _deriveHealthyStatus(),
    );
    _notify();

    if (isPaired && identical(_transport, transport)) {
      await syncNow();
    }
    return isPaired && identical(_transport, transport);
  }

  /// 应用退后台时温和暂停活跃同步传输（关闭 LAN Socket / Cloud WS 省电），
  /// 但保留已保存的 `transportKind` 与元配置以便切回前台自动续连。
  Future<void> pauseTransportForBackground() async {
    if (_transport == null || _disposed) return;
    await disconnectTransport(
      disposeTransport: true,
      preserveSavedTransportKind: true,
    );
  }

  Future<void> disconnectTransport({
    bool disposeTransport = false,
    bool preserveSavedTransportKind = false,
  }) async {
    await _envelopeSub?.cancel();
    await _coViewSub?.cancel();
    await _trafficSub?.cancel();
    await _connStateSub?.cancel();
    await _peersSub?.cancel();
    await _remoteUnbindSub?.cancel();
    _envelopeSub = null;
    _coViewSub = null;
    _trafficSub = null;
    _connStateSub = null;
    _peersSub = null;
    _remoteUnbindSub = null;

    final prev = _transport;
    _transport = null;
    if (prev != null) {
      try {
        await prev.disconnect();
      } catch (_) {}
      if (disposeTransport) {
        // 严禁在入站流监听回调链路上同步 await StreamController.close() 引发关闭死锁。
        unawaited(prev.dispose().catchError((Object _) {}));
      }
    }

    if (isPaired) {
      _space = _space.copyWith(
        transportKind: preserveSavedTransportKind
            ? _space.transportKind
            : SyncTransportKind.none,
        syncStatus: _attentionReason != null
            ? CoupleSyncStatus.attentionNeeded
            : (_pendingOutboundOps.isNotEmpty
                  ? CoupleSyncStatus.pendingOfflineQueue
                  : CoupleSyncStatus.pairedIdle),
      );
    } else {
      _space = _space.copyWith(
        transportKind: SyncTransportKind.none,
        syncStatus: CoupleSyncStatus.soloOffline,
      );
    }
    _notify();
  }

  /// 执行一次完整增量双向同步（先冲刷离线队列，再按游标拉取对端密文并合并）。
  ///
  /// 单人未配对态直接 0 外联短路返回。
  Future<CoupleSyncRunSummary> syncNow() async {
    if (!isPaired) {
      return const CoupleSyncRunSummary(
        executed: false,
        skippedReason: 'solo_offline_zero_network',
      );
    }
    final transport = _transport;
    if (transport == null) {
      if (_pendingOutboundOps.isNotEmpty) {
        _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
      }
      return const CoupleSyncRunSummary(
        executed: false,
        skippedReason: 'no_transport_attached',
      );
    }

    var pushedOps = 0;
    var pulledEnvelopes = 0;
    var appliedRemote = 0;
    var blockedSecurity = 0;

    if (transport.kind == SyncTransportKind.webdav) {
      _setSyncStatus(CoupleSyncStatus.webdavSyncing);
    }

    // 1. 串行防重入冲刷待发离线队列（按 sentOpIds 精准移除，严防并发 RangeError/误删新入队操作）。
    final flushSummary = await _flushOutboundSerialized();
    pushedOps += flushSummary.pushed;
    blockedSecurity += flushSummary.blocked;
    if (flushSummary.error != null) {
      return CoupleSyncRunSummary(
        executed: true,
        pushedOpCount: pushedOps,
        blockedSecurityOpCount: blockedSecurity,
        errorMessage: flushSummary.error,
      );
    }

    // 2. 按各传输通道独立游标循环拉取远端密文信封并解密合并（杜绝跨通道游标互相污染）。
    final cursorBucketKey = transport.kind.storageValue;
    var hasMore = true;
    var safetyRounds = 0;
    var truncatedByRoundCap = false;
    while (hasMore && safetyRounds < 32 && isPaired) {
      safetyRounds += 1;
      final pullRes = await transport.pullEnvelopes(
        sinceCursor: _lastPullCursorsByTransport[cursorBucketKey],
        limit: 100,
      );
      if (!pullRes.isOk) {
        if (_isSpaceUnboundErrorCode(pullRes.errorCode)) {
          await _handleRemoteUnbindSignal(
            RemoteUnbindSignal(
              spaceId: _space.spaceId,
              unboundAtMs: _nowMsProvider(),
              viaOfflineTombstone: true,
              statusCode: RemoteUnbindSignal.httpStatusGone,
              sourceTransport: transport.kind,
              reason: pullRes.errorMessage ?? 'SPACE_UNBOUND',
              verifiedCryptographically: false,
            ),
          );
          return CoupleSyncRunSummary(
            executed: true,
            pushedOpCount: pushedOps,
            pulledEnvelopeCount: pulledEnvelopes,
            appliedRemoteOpCount: appliedRemote,
            blockedSecurityOpCount: blockedSecurity,
            skippedReason: isPaired ? 'unverified_unbind_signal' : 'partner_unbound',
          );
        }
        if (!isPaired) {
          return CoupleSyncRunSummary(
            executed: true,
            pushedOpCount: pushedOps,
            pulledEnvelopeCount: pulledEnvelopes,
            appliedRemoteOpCount: appliedRemote,
            blockedSecurityOpCount: blockedSecurity,
            skippedReason: 'partner_unbound',
          );
        }
        _setSyncStatus(
          _pendingOutboundOps.isNotEmpty
              ? CoupleSyncStatus.pendingOfflineQueue
              : CoupleSyncStatus.pairedIdle,
        );
        return CoupleSyncRunSummary(
          executed: true,
          pushedOpCount: pushedOps,
          pulledEnvelopeCount: pulledEnvelopes,
          appliedRemoteOpCount: appliedRemote,
          blockedSecurityOpCount: blockedSecurity,
          errorMessage: pullRes.errorMessage ?? pullRes.errorCode,
        );
      }

      var batchAuthFailed = false;
      for (final env in pullRes.envelopes) {
        pulledEnvelopes += 1;
        final stats = await _handleInboundEnvelope(env, fromOfflinePull: true);
        appliedRemote += stats.applied;
        blockedSecurity += stats.blocked;
        if (stats.authFailed) {
          batchAuthFailed = true;
        }
        if (!isPaired) break;
      }

      if (batchAuthFailed) {
        // 严禁在批次中出现 E2EE 解密/验签失败时无条件推进游标，避免永久跳过未解密密文包。
        return CoupleSyncRunSummary(
          executed: true,
          pushedOpCount: pushedOps,
          pulledEnvelopeCount: pulledEnvelopes,
          appliedRemoteOpCount: appliedRemote,
          blockedSecurityOpCount: blockedSecurity,
          errorMessage: 'envelope_auth_failed',
        );
      }

      if (pullRes.nextCursor != null && pullRes.nextCursor!.isNotEmpty) {
        _lastPullCursorsByTransport[cursorBucketKey] = pullRes.nextCursor!;
        _lastPullCursor = pullRes.nextCursor;
      }
      hasMore = isPaired && pullRes.hasMore && pullRes.envelopes.isNotEmpty;
      if (hasMore && safetyRounds >= 32) {
        truncatedByRoundCap = true;
      }
    }

    if (isPaired) {
      _setSyncStatus(
        truncatedByRoundCap
            ? CoupleSyncStatus.pendingOfflineQueue
            : _deriveHealthyStatus(),
      );
    }
    return CoupleSyncRunSummary(
      executed: true,
      pushedOpCount: pushedOps,
      pulledEnvelopeCount: pulledEnvelopes,
      appliedRemoteOpCount: appliedRemote,
      blockedSecurityOpCount: blockedSecurity,
      skippedReason: truncatedByRoundCap ? 'max_rounds_reached' : null,
    );
  }

  /// 重置实时流量审计会话计数。
  void resetTrafficAudit() {
    _trafficAudit = TrafficAuditSnapshot(
      sessionStartMs: _nowMsProvider(),
      soloModeZeroByteGuaranteed: true,
    );
    _notify();
  }

  // ==================== 相册模式切换与惊喜盲盒揭晓 ====================

  /// 配置相册隔离层与协作模式（平等共管 / 策展人守护 / 惊喜盲盒）。
  Future<MergeApplyResult> configureAlbumCollab({
    required String albumId,
    String title = '',
    required AlbumCollabMode mode,
    SpaceIsolationLayer? layer,
    String? curatorMemberId,
    String surpriseTeaserTitle = '',
  }) async {
    final resolvedLayer =
        layer ??
        (mode == AlbumCollabMode.surpriseBox
            ? SpaceIsolationLayer.surpriseDraft
            : SpaceIsolationLayer.shared);
    final isRevealed =
        mode != AlbumCollabMode.surpriseBox &&
        resolvedLayer != SpaceIsolationLayer.surpriseDraft;

    final op = _buildLocalOp(
      type: SyncOpType.albumMetaUpdate,
      entityId: albumId,
      layer: resolvedLayer,
      payload: <String, Object?>{
        'albumId': albumId,
        'title': title,
        'collabMode': mode.storageValue,
        'layer': resolvedLayer.storageValue,
        'curatorMemberId': curatorMemberId ?? _myMemberId,
        'isSurpriseRevealed': isRevealed,
        'surpriseTeaserTitle': surpriseTeaserTitle,
      },
    );

    final result = await _commitLocalOp(op);
    if (result.didMutateState) {
      _syncSpaceAlbumMetaFromEngine();
      _recordActivity(
        kind: CoupleActivityKind.albumModeChanged,
        actorMemberId: _myMemberId,
        albumId: albumId,
        summaryText: '将相册切换为「${mode.label}」',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return result;
  }

  /// 一键揭晓惊喜盲盒相册：将相册及所有筹备草稿转为 `shared` 共管并推送给伴侣！
  Future<MergeApplyResult> revealSurpriseAlbum(String albumId) async {
    final now = _nowMsProvider();
    final existing = _mergeEngine.albums[albumId];
    final revealOp = _buildLocalOp(
      type: SyncOpType.albumSurpriseReveal,
      entityId: albumId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': albumId,
        'title': existing?.title ?? '',
        'revealedAtMs': now,
      },
    );

    final result = await _commitLocalOp(revealOp, skipImmediatePush: true);
    if (result.didMutateState) {
      _syncSpaceAlbumMetaFromEngine();

      // 将筹备期暂存在本地的该相册全部草稿操作升格为 shared 释放给伴侣。
      final draftOps = _heldSurpriseDraftOps.remove(albumId);
      if (draftOps != null && draftOps.isNotEmpty) {
        for (final draft in draftOps) {
          final promoted = SyncOp(
            protocolVersion: draft.protocolVersion,
            opId: '${draft.opId}_reveal',
            spaceId: draft.spaceId,
            authorMemberId: draft.authorMemberId,
            deviceId: draft.deviceId,
            hlc: _hlcClock.nextLocal(),
            type: draft.type,
            rawType: draft.rawType,
            entityId: draft.entityId,
            layer: SpaceIsolationLayer.shared,
            payload: draft.payload,
            unknownFields: draft.unknownFields,
          );
          _mergeEngine.applyOp(promoted, throwOnSecurityViolation: false);
          _enqueueOutboundIfPaired(promoted);
        }
      }

      _recordActivity(
        kind: CoupleActivityKind.surpriseRevealed,
        actorMemberId: _myMemberId,
        albumId: albumId,
        summaryText: '拆开了惊喜盲盒相册「${existing?.title ?? albumId}」',
        atMs: now,
        opId: revealOp.opId,
      );
      await _tryImmediateFlush();
    }
    return result;
  }

  // ==================== 核心双人协同业务操作 ====================

  /// 向相册添加照片（支持 `sha256` 跨机编年合册去重与 `FractionalIndex` 排序键）。
  Future<MergeApplyResult> addPhoto({
    required String photoId,
    required String albumId,
    String sha256 = '',
    String caption = '',
    String location = '',
    String dateLabel = '',
    String weatherTag = '',
    String? orderKey,
    int? takenAtMs,
    String thumbBlobHash = '',
    String originalBlobHash = '',
    int fileSizeBytes = 0,
    SpaceIsolationLayer? layerOverride,
  }) async {
    final albumMeta = _mergeEngine.albums[albumId];
    final effectiveLayer =
        layerOverride ?? albumMeta?.layer ?? SpaceIsolationLayer.shared;

    var resolvedOrderKey = orderKey?.trim() ?? '';
    if (resolvedOrderKey.isEmpty) {
      final currentPhotos = visiblePhotosInAlbum(albumId);
      final tailKey = currentPhotos.isNotEmpty
          ? currentPhotos.last.orderKey
          : null;
      resolvedOrderKey = FractionalIndex.between(
        tailKey,
        null,
        jitterSeed: '$_myDeviceId:$photoId',
      );
    }

    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.photoUpsert,
      entityId: photoId,
      layer: effectiveLayer,
      payload: <String, Object?>{
        'albumId': albumId,
        'sha256': sha256,
        'caption': caption,
        'location': location,
        'dateLabel': dateLabel,
        'weatherTag': weatherTag,
        'orderKey': resolvedOrderKey,
        'takenAtMs': takenAtMs ?? now,
        'createdAtMs': now,
        'thumbBlobHash': thumbBlobHash,
        'originalBlobHash': originalBlobHash,
        'fileSizeBytes': fileSizeBytes,
      },
    );

    final result = await _commitLocalOp(op);
    if (result.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.photoAdded,
        actorMemberId: _myMemberId,
        albumId: albumId,
        photoIds: <String>[result.canonicalEntityId],
        summaryText: '添加了一张新照片',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return result;
  }

  /// 更新照片单个文本字段（字段级 LWW，自动保留 1 步可撤回前值）。
  Future<MergeApplyResult> updatePhotoField({
    required String photoId,
    required String field,
    required String value,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.photoFieldUpdate,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'field': field,
        'value': value,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.photoUpdated,
        actorMemberId: _myMemberId,
        albumId: photo?.albumId ?? '',
        photoIds: <String>[canonical],
        summaryText: '更新了照片$field',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 一键撤回某照片字段最近 1 步覆盖修改，并将撤回结果同步给伴侣。
  Future<MergeApplyResult?> undoPhotoField({
    required String photoId,
    required String field,
  }) async {
    final snapshot = _mergeEngine.undoSnapshotFor(photoId, field);
    if (snapshot == null) return null;
    return updatePhotoField(
      photoId: photoId,
      field: field,
      value: (snapshot.previousValue ?? '').toString(),
    );
  }

  /// 并发无冲突拖拽重排照片（自动生成严格介于 `beforeOrderKey` 与 `afterOrderKey` 之间的短键）。
  Future<MergeApplyResult> reorderPhoto({
    required String photoId,
    String? beforeOrderKey,
    String? afterOrderKey,
    String? explicitOrderKey,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final nextKey =
        (explicitOrderKey != null && FractionalIndex.isValidKey(explicitOrderKey))
            ? explicitOrderKey
            : FractionalIndex.between(
                beforeOrderKey,
                afterOrderKey,
                jitterSeed: '$_myDeviceId:$canonical:${_localSeq + 1}',
              );

    final op = _buildLocalOp(
      type: SyncOpType.photoReorder,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'orderKey': nextKey,
      },
    );
    return _commitLocalOp(op);
  }

  /// 切换三态双心收藏（单人点心 / Ta 偷偷喜欢 / 金色双人挚爱）。
  Future<MergeApplyResult> toggleDualHeart({
    required String photoId,
    required bool liked,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.dualHeartToggle,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'memberId': _myMemberId,
        'liked': liked,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState && liked) {
      _recordActivity(
        kind: CoupleActivityKind.dualHeartUpdated,
        actorMemberId: _myMemberId,
        albumId: photo?.albumId ?? '',
        photoIds: <String>[canonical],
        summaryText: dualHeartStateOf(canonical).isMutual
            ? '点亮了金色双人挚爱'
            : '悄悄点亮了一颗心',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 申请将照片移入 30 天共同回收站（自动触发挚爱保护锁与策展人守护校验）。
  Future<MergeApplyResult> requestTrashPhoto({
    required String photoId,
    bool confirmedByBoth = false,
    String reason = '',
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.photoSoftTrash,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'confirmedByBoth': confirmedByBoth,
        'reason': reason,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.photoTrashed,
        actorMemberId: _myMemberId,
        albumId: photo?.albumId ?? '',
        photoIds: <String>[canonical],
        summaryText: '将照片移入 30 天共同回收站',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 温情出口：「仅在我这里隐藏」照片（对伴侣 100% 无感，不影响伴侣珍藏）。
  Future<MergeApplyResult> hidePhotoForMeOnly({
    required String photoId,
    bool hidden = true,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.photoHideForMe,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'memberId': _myMemberId,
        'hidden': hidden,
      },
    );
    return _commitLocalOp(op);
  }

  /// 从 30 天共同回收站还原照片。
  Future<MergeApplyResult> restoreTrashedPhoto(String photoId) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.photoRestore,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{'albumId': photo?.albumId ?? ''},
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.photoRestored,
        actorMemberId: _myMemberId,
        albumId: photo?.albumId ?? '',
        photoIds: <String>[canonical],
        summaryText: '从共同回收站还原了照片',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 追加一条不可变双人交换日记或语音留声。
  Future<MergeApplyResult> appendExchangeDiary({
    required String photoId,
    String? entryId,
    String? albumId,
    SpaceIsolationLayer? layerOverride,
    String text = '',
    String voiceBlobHash = '',
    String voiceCipherSha256 = '',
    int voiceDurationMs = 0,
    List<double> waveformBars = const <double>[],
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final resolvedCtx = _resolveDiaryOutboundContext(
      photoId: canonical,
      explicitAlbumId: albumId,
      layerOverride: layerOverride,
      requireExistingOrKnownWhenUnbound: false,
    );
    final now = _nowMsProvider();
    final resolvedEntryId =
        (entryId != null && entryId.trim().isNotEmpty)
            ? entryId.trim()
            : 'dia_${_myDeviceId}_${now}_${++_localSeq}';

    final op = _buildLocalOp(
      type: SyncOpType.diaryAppend,
      entityId: resolvedEntryId,
      layer: resolvedCtx.layer,
      payload: <String, Object?>{
        'albumId': resolvedCtx.albumId,
        'photoId': canonical,
        'createdAtMs': now,
        'text': text,
        'voiceBlobHash': voiceBlobHash,
        if (voiceCipherSha256.trim().isNotEmpty)
          'voiceCipherSha256': voiceCipherSha256.trim().toLowerCase(),
        'voiceDurationMs': voiceDurationMs,
        'waveformBars': waveformBars,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      final hasVoice = voiceBlobHash.isNotEmpty && voiceDurationMs > 0;
      _recordActivity(
        kind: hasVoice
            ? CoupleActivityKind.voiceNoteAdded
            : CoupleActivityKind.diaryEntryAdded,
        actorMemberId: _myMemberId,
        albumId: resolvedCtx.albumId,
        photoIds: <String>[canonical],
        summaryText: hasVoice ? '留下了一段语音留声' : '写下了一条交换日记',
        atMs: now,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 发送温柔「已阅」或语音「已听」回执。
  Future<MergeApplyResult> acknowledgeDiaryReceipt({
    required String entryId,
    required bool isListened,
  }) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.diaryReceiptAck,
      entityId: entryId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'receiptKind': isListened ? 'listened' : 'read',
        'ackedAtMs': now,
      },
    );
    return _commitLocalOp(op);
  }

  /// 更新双人交换日记的莫兰迪选字高亮：
  /// - 严格执行 Fail-Closed 隔离层校验：私享层、未揭晓惊喜盲盒或未知归属照片绝不默认回落 `shared` 外发；
  /// - 本地立即可见更新，已配对公开共享态经 E2EE 加密信封与离线队列同步伴侣（单人未配对严守物理 0 字节外联）。
  Future<CoupleSyncOp?> updateExchangeDiaryHighlights({
    required String photoId,
    required String entryId,
    required List<TextHighlightSpan> highlights,
    String? albumId,
    SpaceIsolationLayer? layerOverride,
  }) async {
    final cleanEntryId = entryId.trim();
    if (cleanEntryId.isEmpty) return null;
    final canonicalPhotoId = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final existing = _mergeEngine.diaryEntryById(cleanEntryId);
    final resolvedCtx = _resolveDiaryOutboundContext(
      photoId: canonicalPhotoId,
      explicitAlbumId: albumId,
      layerOverride: layerOverride,
      entryId: cleanEntryId,
      requireExistingOrKnownWhenUnbound: true,
    );
    final now = _nowMsProvider();
    final normalized = existing != null
        ? TextHighlightSpan.normalizeForText(
            highlights,
            existing.text,
            maxCount: TextHighlightSpan.maxSpansPerEntry,
          )
        : TextHighlightSpan.parseList(
            highlights,
            maxCount: TextHighlightSpan.maxSpansPerEntry,
          );
    final baseHlc = _mergeEngine.latestDiaryHighlightClock(cleanEntryId);

    final op = _buildLocalOp(
      type: SyncOpType.diaryHighlightUpdate,
      entityId: cleanEntryId,
      layer: resolvedCtx.layer,
      payload: <String, Object?>{
        'albumId': resolvedCtx.albumId,
        'photoId': canonicalPhotoId,
        'highlights': normalized
            .map((s) => s.toJson())
            .toList(growable: false),
        if (baseHlc != null) 'baseHlc': baseHlc.serialize(),
        'updatedAtMs': now,
      },
    );
    final res = await _commitLocalOp(op);
    return res.didMutateState ? op : null;
  }

  /// 贴上或编辑照片角落归一化微光批注（Pin Note）。
  Future<MergeApplyResult> upsertPinNote({
    required String noteId,
    required String photoId,
    required double normalizedX,
    required double normalizedY,
    required String text,
    String colorTag = 'warm_gold',
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.pinNoteUpsert,
      entityId: noteId,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'photoId': canonical,
        'normalizedX': normalizedX.isFinite ? normalizedX.clamp(0.0, 1.0) : 0.5,
        'normalizedY': normalizedY.isFinite ? normalizedY.clamp(0.0, 1.0) : 0.5,
        'text': text,
        'colorTag': colorTag,
        'createdAtMs': now,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.pinNoteAdded,
        actorMemberId: _myMemberId,
        albumId: photo?.albumId ?? '',
        photoIds: <String>[canonical],
        summaryText: '在照片角落贴了一条微光批注',
        atMs: now,
        opId: op.opId,
      );
    }
    return res;
  }

  Future<MergeApplyResult> deletePinNote({
    required String noteId,
    required String photoId,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.pinNoteDelete,
      entityId: noteId,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'photoId': canonical,
      },
    );
    return _commitLocalOp(op);
  }

  /// 发起双人背靠背默契挑图会话。
  Future<MergeApplyResult> createCoTriageSession({
    required String sessionId,
    required String albumId,
    required List<String> photoIds,
    bool revealOnlyWhenBothVoted = true,
  }) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.coTriageSessionCreate,
      entityId: sessionId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': albumId,
        'photoIds': photoIds,
        'createdAtMs': now,
        'revealOnlyWhenBothVoted': revealOnlyWhenBothVoted,
      },
    );
    return _commitLocalOp(op);
  }

  /// 对默契挑图中的某张照片投出「留 / 弃 / 超爱」。
  Future<MergeApplyResult> castCoTriageVote({
    required String sessionId,
    required String photoId,
    required CoTriageVote vote,
    String albumId = '',
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final op = _buildLocalOp(
      type: SyncOpType.coTriageVote,
      entityId: sessionId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': albumId,
        'photoId': canonical,
        'vote': vote.storageValue,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.coTriageVoted,
        actorMemberId: _myMemberId,
        albumId: albumId,
        photoIds: <String>[canonical],
        summaryText: '参与了双人默契挑图',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return res;
  }

  Future<MergeApplyResult> closeCoTriageSession(String sessionId) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.coTriageClose,
      entityId: sessionId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{'closedAtMs': now},
    );
    return _commitLocalOp(op);
  }

  /// 100 件恋爱小事写入当前成员独立视角感言（与伴侣感言并集保留，绝不覆盖）。
  Future<MergeApplyResult> upsertBucketPerspective({
    required String bucketItemId,
    required String note,
    String moodTag = '',
    bool completed = true,
    String linkedPhotoId = '',
  }) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.bucketPerspectiveUpsert,
      entityId: bucketItemId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'note': note,
        'moodTag': moodTag,
        'completed': completed,
        'completedAtMs': now,
        'linkedPhotoId': linkedPhotoId,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.bucketNoteAdded,
        actorMemberId: _myMemberId,
        summaryText: '在恋爱百事志写下了自己的视角感言',
        atMs: now,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 远程投递未拆封火漆时间胶囊。
  Future<MergeApplyResult> deliverRemoteTimeCapsule({
    required String capsuleId,
    required String title,
    required int unlockAtMs,
    required String sealedCiphertextB64,
  }) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.capsuleDeliver,
      entityId: capsuleId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'title': title,
        'unlockAtMs': unlockAtMs,
        'createdAtMs': now,
        'sealedCiphertextB64': sealedCiphertextB64,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.capsuleDelivered,
        actorMemberId: _myMemberId,
        summaryText: '远程投递了一封未拆封火漆时间胶囊《$title》',
        atMs: now,
        opId: op.opId,
      );
    }
    return res;
  }

  Future<MergeApplyResult> openRemoteTimeCapsule(String capsuleId) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.capsuleOpen,
      entityId: capsuleId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{'openedAtMs': now},
    );
    return _commitLocalOp(op);
  }

  // ==================== 跨手机/平板归一化坐标同屏与指尖涟漪 ====================

  /// 广播当前同屏翻相册视口焦点（单人未配对态严格 0 外联，仅更新本地状态）。
  Future<bool> broadcastCoViewState({
    required String sessionId,
    required String activeAlbumId,
    required String activePhotoId,
    double normalizedFocusX = 0.5,
    double normalizedFocusY = 0.5,
    double zoomScale = 1.0,
    bool isFollowing = true,
  }) async {
    if (_disposed) return false;
    final now = _nowMsProvider();
    final liveRipples = _coViewState?.liveRipplesAt(now) ?? const <CoViewRipple>[];
    final nextState = CoViewState(
      sessionId: sessionId,
      activeAlbumId: activeAlbumId,
      activePhotoId: _mergeEngine.resolveCanonicalPhotoId(activePhotoId),
      leaderMemberId: _myMemberId,
      leaderDeviceId: _myDeviceId,
      updatedAtMs: now,
      isFollowing: isFollowing,
      normalizedFocusX: normalizedFocusX,
      normalizedFocusY: normalizedFocusY,
      zoomScale: zoomScale,
      activeRipples: liveRipples,
      participantDeviceIds: <String>{
        ...?_coViewState?.participantDeviceIds,
        _myDeviceId,
      },
    );
    _coViewState = nextState;
    _notify();

    if (!isPaired || _transport == null) {
      return false;
    }
    return _transport!.sendCoViewSignal(nextState);
  }

  /// 从任意设备（手机竖屏或平板横屏）照片内容区局部像素点发射归一化指尖涟漪。
  Future<bool> emitCoViewRippleFromScreenPoint({
    required double localX,
    required double localY,
    required double contentLeft,
    required double contentTop,
    required double contentWidth,
    required double contentHeight,
    String label = '',
    int ttlMs = CoViewRipple.defaultTtlMs,
  }) async {
    final normalized = CoViewState.screenToNormalized(
      localX: localX,
      localY: localY,
      contentLeft: contentLeft,
      contentTop: contentTop,
      contentWidth: contentWidth,
      contentHeight: contentHeight,
    );
    return emitCoViewRipple(
      normalizedX: normalized.nx,
      normalizedY: normalized.ny,
      label: label,
      ttlMs: ttlMs,
    );
  }

  /// 发射归一化指尖涟漪信令。
  Future<bool> emitCoViewRipple({
    required double normalizedX,
    required double normalizedY,
    String label = '',
    int ttlMs = CoViewRipple.defaultTtlMs,
  }) async {
    final now = _nowMsProvider();
    final base =
        _coViewState ??
        CoViewState(
          sessionId: 'cv_${_space.spaceId}',
          activeAlbumId: '',
          activePhotoId: '',
          leaderMemberId: _myMemberId,
          leaderDeviceId: _myDeviceId,
          updatedAtMs: now,
        );
    final ripple = CoViewRipple(
      rippleId: 'rip_${_myDeviceId}_${now}_${++_localSeq}',
      senderMemberId: _myMemberId,
      senderDeviceId: _myDeviceId,
      normalizedX: normalizedX,
      normalizedY: normalizedY,
      emittedAtMs: now,
      ttlMs: ttlMs,
      label: label,
    );
    final mergedRipples = <CoViewRipple>[...base.liveRipplesAt(now), ripple];
    final next = base.copyWith(
      updatedAtMs: now,
      normalizedFocusX: normalizedX,
      normalizedFocusY: normalizedY,
      activeRipples: mergedRipples,
      participantDeviceIds: <String>{...base.participantDeviceIds, _myDeviceId},
    );
    _coViewState = next;
    _notify();

    if (!isPaired || _transport == null) {
      return false;
    }
    return _transport!.sendCoViewSignal(next);
  }

  // ==================== 动态信箱与检查点压缩 ====================

  void markAllActivitiesRead() {
    var changed = false;
    for (var i = 0; i < _rawActivities.length; i++) {
      if (!_rawActivities[i].isRead) {
        _rawActivities[i] = _rawActivities[i].copyWith(isRead: true);
        changed = true;
      }
    }
    if (changed) {
      _activitiesRevision++;
      _notify();
    }
  }

  /// 当历史 Op 达到阈值（或 `force = true`）时生成检查点压缩快照，释放冗余 Op 记忆。
  SyncCheckpoint? compactCheckpoint({
    int minOpsThreshold = 50,
    bool force = false,
    int keepRecentOpIdCount = 256,
  }) {
    if (!force && _mergeEngine.appliedOpIds.length < minOpsThreshold) {
      return null;
    }
    final checkpoint = _mergeEngine.createCheckpoint(
      spaceId: _space.spaceId,
      nowMs: _nowMsProvider(),
      keepRecentOpIdCount: keepRecentOpIdCount,
    );
    _latestCheckpoint = checkpoint;
    _notify();
    return checkpoint;
  }

  /// 从检查点压缩快照恢复完整状态并同步相册元信息。
  void restoreFromCheckpoint(SyncCheckpoint checkpoint) {
    _mergeEngine.restoreFromCheckpoint(checkpoint);
    _latestCheckpoint = checkpoint;
    _syncSpaceAlbumMetaFromEngine();
    _notify();
  }

  /// 外部或测试环境显式尝试投递一条自定义 [SyncOp]（严过 [SyncSecurityGuard]）。
  Future<MergeApplyResult> submitCustomOp(SyncOp op) => _commitLocalOp(op);

  // ==================== 内部管线 ====================

  SyncOp _buildLocalOp({
    required SyncOpType type,
    required String entityId,
    required SpaceIsolationLayer layer,
    required Map<String, Object?> payload,
  }) {
    final hlc = _hlcClock.nextLocal();
    final opId = 'op_${_myDeviceId}_${hlc.physicalMs}_${++_localSeq}';
    return SyncOp(
      opId: opId,
      spaceId: _space.spaceId,
      authorMemberId: _myMemberId,
      deviceId: _myDeviceId,
      hlc: hlc,
      type: type,
      entityId: entityId,
      layer: layer,
      payload: Map<String, Object?>.unmodifiable(payload),
    );
  }

  Future<MergeApplyResult> _commitLocalOp(
    SyncOp op, {
    bool skipImmediatePush = false,
  }) async {
    // 第一道门禁：严格阻断任何含 vault 或路径穿越的载荷（抛 SyncSecurityViolationException）。
    SyncSecurityGuard.assertSafeOp(op);

    final result = _mergeEngine.applyOp(op, throwOnSecurityViolation: true);
    if (!result.didMutateState &&
        result.outcome != MergeApplyOutcome.unknownOpPreserved) {
      _notify();
      return result;
    }

    _enqueueOutboundIfPaired(op);
    _notify();

    if (!skipImmediatePush) {
      await _tryImmediateFlush();
    }
    return result;
  }

  void _enqueueOutboundIfPaired(SyncOp op) {
    if (!isPaired) {
      // 单人未配对态 0 外联，也不积压伴侣同步队列。
      return;
    }

    if (op.layer == SpaceIsolationLayer.personal) {
      _personalLayerOps.add(op);
      _trimPersonalLayerOps();
      return;
    }

    final albumId = _extractAlbumIdFromOp(op);
    final albumMeta = albumId.isNotEmpty ? _mergeEngine.albums[albumId] : null;
    if (op.type != SyncOpType.albumSurpriseReveal &&
        (op.layer == SpaceIsolationLayer.surpriseDraft ||
            (albumMeta != null && albumMeta.isSealedSurprise))) {
      _heldSurpriseDraftOps
          .putIfAbsent(albumId, () => <SyncOp>[])
          .add(op);
      return;
    }

    if (SyncSecurityGuard.canDeliverToPartner(
      op,
      albumMetas: _mergeEngine.albums,
    )) {
      _pendingOutboundOps.add(op);
    }
  }

  Future<void> _tryImmediateFlush() async {
    if (!isPaired || _pendingOutboundOps.isEmpty) return;
    final transport = _transport;
    if (transport == null || !transport.connectionState.isReadyForTransfer) {
      _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
      return;
    }
    await _flushOutboundSerialized();
  }

  /// 串行防重入出站队列冲刷：按 `sentOpIds` 精准清除已确认送达的操作，
  /// 确保在 `await _sealEnvelope` / `await pushEnvelopes` 期间并发入队的新操作绝不丢失且不越界。
  Future<({int pushed, int blocked, String? error})>
  _flushOutboundSerialized() {
    final inFlight = _outboundFlushInFlight;
    if (inFlight != null) {
      return inFlight.then((_) {
        if (isPaired &&
            _pendingOutboundOps.isNotEmpty &&
            _transport != null &&
            _transport!.connectionState.isReadyForTransfer) {
          return _flushOutboundSerialized();
        }
        return (pushed: 0, blocked: 0, error: null);
      });
    }

    final future = _runOutboundFlushLoop();
    _outboundFlushInFlight = future;
    return future.whenComplete(() {
      if (identical(_outboundFlushInFlight, future)) {
        _outboundFlushInFlight = null;
      }
    });
  }

  Future<({int pushed, int blocked, String? error})>
  _runOutboundFlushLoop() async {
    var totalPushed = 0;
    var totalBlocked = 0;

    for (var round = 0; round < 8; round++) {
      if (!isPaired || _pendingOutboundOps.isEmpty) break;
      final transport = _transport;
      if (transport == null || !transport.connectionState.isReadyForTransfer) {
        _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
        break;
      }

      final snapshot = List<SyncOp>.of(_pendingOutboundOps);
      final deliverable = <SyncOp>[];
      final removeFromPendingIds = <String>{};

      for (final op in snapshot) {
        if (!SyncSecurityGuard.validateOp(op).isAllowed) {
          removeFromPendingIds.add(op.opId);
          totalBlocked += 1;
          continue;
        }
        if (SyncSecurityGuard.canDeliverToPartner(
          op,
          albumMetas: _mergeEngine.albums,
        )) {
          deliverable.add(op);
        } else {
          // 离线队列期间被切层为 personal / surpriseDraft 的操作及时转存对应池，
          // 严防不可外发条目永久滞留毒化 pendingOfflineQueue。
          removeFromPendingIds.add(op.opId);
          final albumId = _extractAlbumIdFromOp(op);
          final albumMeta =
              albumId.isNotEmpty ? _mergeEngine.albums[albumId] : null;
          if (op.layer == SpaceIsolationLayer.surpriseDraft ||
              (albumMeta != null && albumMeta.isSealedSurprise)) {
            _heldSurpriseDraftOps
                .putIfAbsent(albumId, () => <SyncOp>[])
                .add(op);
          } else {
            _personalLayerOps.add(op);
            _trimPersonalLayerOps();
          }
        }
      }

      if (removeFromPendingIds.isNotEmpty) {
        _pendingOutboundOps.removeWhere(
          (op) => removeFromPendingIds.contains(op.opId),
        );
      }

      if (deliverable.isEmpty) {
        break;
      }

      SyncEnvelopeV1 envelope;
      try {
        envelope = await _sealEnvelope(deliverable);
      } on SyncEnvelopeAuthException catch (e) {
        _setAttention('出站加密失败：${e.message}');
        return (pushed: totalPushed, blocked: totalBlocked, error: e.message);
      }

      final pushRes = await transport.pushEnvelopes(<SyncEnvelopeV1>[envelope]);
      if (!pushRes.accepted) {
        if (_isSpaceUnboundErrorCode(pushRes.errorCode)) {
          await _handleRemoteUnbindSignal(
            RemoteUnbindSignal(
              spaceId: _space.spaceId,
              unboundAtMs: _nowMsProvider(),
              viaOfflineTombstone: true,
              statusCode: RemoteUnbindSignal.httpStatusGone,
              sourceTransport: transport.kind,
              reason: pushRes.errorMessage ?? 'SPACE_UNBOUND',
              verifiedCryptographically: false,
            ),
          );
          return (
            pushed: totalPushed,
            blocked: totalBlocked,
            error: pushRes.errorCode,
          );
        }
        if (isPaired) {
          _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
        }
        return (
          pushed: totalPushed,
          blocked: totalBlocked,
          error: pushRes.errorMessage ?? pushRes.errorCode,
        );
      }

      final sentOpIds = deliverable.map((op) => op.opId).toSet();
      _pendingOutboundOps.removeWhere((op) => sentOpIds.contains(op.opId));
      totalPushed += deliverable.length;
    }

    if (isPaired && _attentionReason == null) {
      _setSyncStatus(_deriveHealthyStatus());
    }
    return (pushed: totalPushed, blocked: totalBlocked, error: null);
  }

  Future<({int applied, int blocked, bool authFailed})> _handleInboundEnvelope(
    SyncEnvelopeV1 envelope, {
    bool fromOfflinePull = false,
  }) async {
    if (!isPaired || envelope.spaceId != _space.spaceId) {
      return (applied: 0, blocked: 0, authFailed: false);
    }
    if (envelope.senderDeviceId == _myDeviceId) {
      return (applied: 0, blocked: 0, authFailed: false);
    }

    // V11.2 全量入站成员白名单：任何不在 {me, partner} 内的第三人信封一律硬拒并告警。
    final partner = _space.partner;
    if (partner == null) {
      return (applied: 0, blocked: 1, authFailed: false);
    }
    final allowedMembers = <String>{_myMemberId, partner.memberId};
    if (allowedMembers.length != CoupleSpace.maxMembers ||
        !allowedMembers.contains(envelope.senderMemberId)) {
      _setAttention(
        '拦截到未知成员(${envelope.senderMemberId})发送的异常同步信封，已拒绝合入',
      );
      return (applied: 0, blocked: 1, authFailed: false);
    }

    // V11.2 吊销与重放拉黑设备拦截：已被永久吊销或重放拉黑的设备发送的任何业务 SyncOp 一律硬拒！
    if (_mergeEngine.isDeviceRevoked(envelope.senderDeviceId) ||
        _blockedReplayDeviceIds.contains(envelope.senderDeviceId)) {
      _setAttention(
        '已拦截来自已吊销或重放拉黑设备(${envelope.senderDeviceId})的同步信封',
      );
      return (applied: 0, blocked: 1, authFailed: false);
    }

    // 防止跨成员 deviceId 假冒：若该设备已明确归属另一成员，直接拒收。
    final otherMemberId = envelope.senderMemberId == _myMemberId
        ? partner.memberId
        : _myMemberId;
    final otherMember = _space.findMember(otherMemberId);
    if (otherMember != null &&
        otherMember.devices.any((d) => d.deviceId == envelope.senderDeviceId)) {
      _setAttention('拦截到跨成员冒充设备(${envelope.senderDeviceId})的异常同步信封');
      return (applied: 0, blocked: 1, authFailed: false);
    }

    List<SyncOp> ops;
    try {
      ops = await _openEnvelope(envelope);
    } on SyncEnvelopeAuthException catch (e) {
      _setAttention('收到无法通过 E2EE 验签的同步包：${e.message}');
      return (applied: 0, blocked: 1, authFailed: true);
    }

    var applied = 0;
    var blocked = 0;
    var memberDevicesChanged = false;
    var selfDeviceRevoked = false;
    String selfRevokeInitiatorDeviceId = '';
    final appliedOps = <SyncOp>[];
    SyncOp? verifiedPartnerUnbindOp;
    final batchAddedDevicesByMember = <String, Set<String>>{};

    for (final op in ops) {
      // 逐条强检：op 空间匹配、作者必须在白名单内且与信封已验签的 senderMemberId 及 senderDeviceId 一致。
      if (op.spaceId != _space.spaceId ||
          !allowedMembers.contains(op.authorMemberId) ||
          op.authorMemberId != envelope.senderMemberId ||
          (op.deviceId.trim().isNotEmpty &&
              op.deviceId.trim() != envelope.senderDeviceId)) {
        blocked += 1;
        _setAttention('拦截到身份或设备不匹配的异常同步操作，已拒绝合入');
        continue;
      }

      if (_mergeEngine.isDeviceRevoked(envelope.senderDeviceId) ||
          _blockedReplayDeviceIds.contains(envelope.senderDeviceId)) {
        blocked += 1;
        continue;
      }

      final sec = SyncSecurityGuard.validateOp(op);
      if (!sec.isAllowed) {
        blocked += 1;
        _mergeEngine.applyOp(op, throwOnSecurityViolation: false);
        continue;
      }

      if (op.type == SyncOpType.spaceUnbind) {
        if (!_isAuthorizedPartnerUnbindOp(op, envelope)) {
          blocked += 1;
          continue;
        }
        _hlcClock.receiveRemote(op.hlc);
        final res = _mergeEngine.applyOp(op, throwOnSecurityViolation: false);
        if (res.didMutateState) {
          applied += 1;
          appliedOps.add(op);
          verifiedPartnerUnbindOp = op;
        }
        continue;
      }

      // V11.2 伴侣/本人多设备透明审计与一次性 authNonce 防抢注 + 单成员 <= 5 台防单批穿透校验。
      if (op.type == SyncOpType.deviceAnnounce) {
        final devId = op.entityId.trim().isNotEmpty
            ? op.entityId.trim()
            : ((op.payload['deviceId'] as String?)?.trim() ?? '');
        final authNonce = (op.payload['authNonce'] as String?)?.trim() ?? '';
        final targetMember = _space.findMember(op.authorMemberId);
        final alreadyHas =
            targetMember?.devices.any((d) => d.deviceId == devId) ?? false;
        final isSelfNewDeviceAnnounce =
            !alreadyHas && devId.isNotEmpty && devId == envelope.senderDeviceId;

        if (_mergeEngine.isDeviceRevoked(devId)) {
          blocked += 1;
          _blockedReplayDeviceIds.add(envelope.senderDeviceId);
          _setAttention('拦截到已吊销设备($devId)企图重新公告复活');
          continue;
        }

        if (isSelfNewDeviceAnnounce && authNonce.isEmpty) {
          blocked += 1;
          _blockedReplayDeviceIds.add(envelope.senderDeviceId);
          _setAttention('拦截到缺少一次性授权码(authNonce)的新设备接入请求');
          continue;
        }

        if (authNonce.isNotEmpty) {
          final existingOwner = _consumedDeviceAuthNonceOwners[authNonce];
          if (existingOwner != null && existingOwner != devId) {
            blocked += 1;
            _blockedReplayDeviceIds.add(envelope.senderDeviceId);
            _setAttention('拦截到重复使用同一多设备授权码的异常设备接入请求');
            continue;
          }
          if (op.authorMemberId == _myMemberId &&
              _issuedDeviceAuthNonces.isNotEmpty &&
              existingOwner == null) {
            final issuedExp = _issuedDeviceAuthNonces[authNonce];
            if (issuedExp != null && _nowMsProvider() >= issuedExp) {
              blocked += 1;
              _blockedReplayDeviceIds.add(envelope.senderDeviceId);
              _setAttention('拦截到使用已过期多设备授权码的新设备接入请求');
              continue;
            }
          }
        }

        final batchAdded = batchAddedDevicesByMember.putIfAbsent(
          op.authorMemberId,
          () => <String>{},
        );
        final effectiveKnownCount =
            (targetMember?.devices.length ?? 0) +
            batchAdded
                .where(
                  (id) =>
                      !(targetMember?.devices.any((d) => d.deviceId == id) ??
                          false),
                )
                .length;
        if (!alreadyHas &&
            !batchAdded.contains(devId) &&
            effectiveKnownCount >= CoupleMember.maxDevicesPerMember) {
          blocked += 1;
          _setAttention('已拦截超出单成员 5 台设备上限的设备公告');
          continue;
        }
        _hlcClock.receiveRemote(op.hlc);
        final res = _mergeEngine.applyOp(op, throwOnSecurityViolation: false);
        if (res.didMutateState) {
          if (devId.isNotEmpty) {
            batchAdded.add(devId);
          }
          if (authNonce.isNotEmpty && devId.isNotEmpty) {
            _consumedDeviceAuthNonces[authNonce] = _nowMsProvider();
            _consumedDeviceAuthNonceOwners[authNonce] = devId;
            _issuedDeviceAuthNonces.remove(authNonce);
          }
          applied += 1;
          memberDevicesChanged = true;
          appliedOps.add(op);
          _recordRemoteActivityFromOp(op, res.canonicalEntityId);
        }
        continue;
      }

      if (op.type == SyncOpType.deviceRevoke) {
        final targetDevId = op.entityId.trim().isNotEmpty
            ? op.entityId.trim()
            : ((op.payload['deviceId'] as String?)?.trim() ?? '');
        _hlcClock.receiveRemote(op.hlc);
        final res = _mergeEngine.applyOp(op, throwOnSecurityViolation: false);
        if (res.didMutateState) {
          applied += 1;
          memberDevicesChanged = true;
          appliedOps.add(op);
          _recordRemoteActivityFromOp(op, res.canonicalEntityId);
          if (op.authorMemberId == _myMemberId &&
              targetDevId == _myDeviceId &&
              envelope.senderDeviceId != _myDeviceId) {
            selfDeviceRevoked = true;
            selfRevokeInitiatorDeviceId = envelope.senderDeviceId;
          }
        }
        continue;
      }

      // 隔离保护：非本成员的 personal 或未揭晓 surpriseDraft 绝不入本机视图。
      if (op.authorMemberId != _myMemberId &&
          op.type != SyncOpType.albumSurpriseReveal &&
          (op.layer == SpaceIsolationLayer.personal ||
              op.layer == SpaceIsolationLayer.surpriseDraft)) {
        blocked += 1;
        continue;
      }

      _hlcClock.receiveRemote(op.hlc);
      final res = _mergeEngine.applyOp(op, throwOnSecurityViolation: false);
      if (res.didMutateState) {
        applied += 1;
        appliedOps.add(op);
        _recordRemoteActivityFromOp(op, res.canonicalEntityId);
      }
    }

    if (applied > 0) {
      _syncSpaceAlbumMetaFromEngine();
      if (memberDevicesChanged) {
        _syncMemberDevicesFromEngine(appliedOps);
      }
      if (_remoteOpsAppliedListeners.isNotEmpty) {
        final listeners = List<RemoteOpsAppliedCallback>.of(
          _remoteOpsAppliedListeners,
        );
        final unmodifiableOps = List<SyncOp>.unmodifiable(appliedOps);
        for (final listener in listeners) {
          listener(unmodifiableOps);
        }
      }
      _notify();
    }

    if (selfDeviceRevoked && isPaired) {
      await _handleSelfDeviceRevoked(
        initiatorDeviceId: selfRevokeInitiatorDeviceId,
      );
      return (applied: applied, blocked: blocked, authFailed: false);
    }

    if (verifiedPartnerUnbindOp != null && isPaired) {
      final op = verifiedPartnerUnbindOp;
      final partner = _space.partner;
      final initiatorName =
          (op.payload['initiatorDisplayName'] as String?)?.trim().isNotEmpty ==
              true
          ? (op.payload['initiatorDisplayName'] as String).trim()
          : (partner?.displayName ?? 'Ta');
      final spaceTitle =
          (op.payload['spaceTitle'] as String?)?.trim().isNotEmpty == true
          ? (op.payload['spaceTitle'] as String).trim()
          : _space.spaceName;
      final unboundAtMs =
          (op.payload['unboundAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
      final reason = (op.payload['reason'] as String?) ?? '';

      await _applyPartnerInitiatedUnbind(
        spaceId: op.spaceId,
        spaceTitle: spaceTitle,
        initiatorMemberId: op.authorMemberId,
        initiatorDisplayName: initiatorName,
        unboundAtMs: unboundAtMs,
        viaOfflineTombstone: fromOfflinePull,
        reason: reason,
        sourceOpId: op.opId,
      );
    }

    return (applied: applied, blocked: blocked, authFailed: false);
  }

  /// 严防伪造拆散攻击：远端 `spaceUnbind` 必须同时满足：
  /// 1) 已经 AEAD 密文验签；2) `op.spaceId == _space.spaceId`；
  /// 3) 发起方不是自己且严格等于本空间登记的伴侣成员 ID，且载荷与信封声称的发起方完全一致。
  bool _isAuthorizedPartnerUnbindOp(SyncOp op, SyncEnvelopeV1 envelope) {
    if (!isPaired) return false;
    final partner = _space.partner;
    if (partner == null) return false;
    if (op.spaceId != _space.spaceId || envelope.spaceId != _space.spaceId) {
      return false;
    }
    if (op.authorMemberId == _myMemberId ||
        op.authorMemberId != partner.memberId ||
        envelope.senderMemberId != partner.memberId) {
      return false;
    }
    final payloadInitiator = (op.payload['initiatorMemberId'] as String?)?.trim();
    if (payloadInitiator != null &&
        payloadInitiator.isNotEmpty &&
        payloadInitiator != partner.memberId) {
      return false;
    }
    return true;
  }

  /// 处理来自传输层（云端 WS 广播或 LAN/Cloud `410 SPACE_UNBOUND` 墓碑）的远端解绑信号。
  ///
  /// 安全红线（防明文 410 / MITM 恶意拆散）：
  /// 仅当 `signal.verifiedCryptographically == true`（已通过端到端密文或签名凭证验真）时，
  /// 才自动销毁主密钥并切入 `unboundLocalCopy`；对于未验签明文信号，仅暂停传输并触发安全核实提示，
  /// 严禁在未核验前销毁空间密钥。
  Future<void> _handleRemoteUnbindSignal(RemoteUnbindSignal signal) async {
    final inFlight = _remoteUnbindInFlight;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    if (!isPaired) return;
    if (signal.spaceId.trim().isEmpty || signal.spaceId != _space.spaceId) {
      return;
    }
    final partner = _space.partner;
    if (partner == null) return;

    // 若信号显式携带了发起者 ID，则严禁非本空间伴侣伪造拆散。
    final cleanInitiatorId = signal.initiatorMemberId.trim();
    if (cleanInitiatorId.isNotEmpty &&
        (cleanInitiatorId == _myMemberId ||
            cleanInitiatorId != partner.memberId)) {
      return;
    }

    if (!signal.verifiedCryptographically) {
      _unverifiedRemoteUnbindSignal = signal;
      await disconnectTransport(
        disposeTransport: false,
        preserveSavedTransportKind: true,
      );
      _setAttention(
        '收到未经端到端验签的解绑信号（${signal.reason.isNotEmpty ? signal.reason : '410 SPACE_UNBOUND'}），'
        '已暂停同步并保留主密钥，请与伴侣核实后再决定是否解除绑定',
      );
      return;
    }

    final resolvedInitiatorId = cleanInitiatorId.isNotEmpty
        ? cleanInitiatorId
        : partner.memberId;
    final resolvedInitiatorName = signal.initiatorDisplayName.trim().isNotEmpty
        ? signal.initiatorDisplayName.trim()
        : partner.displayName;
    final resolvedUnboundAt = signal.unboundAtMs > 0
        ? signal.unboundAtMs
        : _nowMsProvider();

    await _applyPartnerInitiatedUnbind(
      spaceId: _space.spaceId,
      spaceTitle: _space.spaceName,
      initiatorMemberId: resolvedInitiatorId,
      initiatorDisplayName: resolvedInitiatorName,
      unboundAtMs: resolvedUnboundAt,
      viaOfflineTombstone: signal.viaOfflineTombstone,
      reason: signal.reason,
    );
  }

  /// 用户人工核实未验签解绑告警后，确认执行伴侣单方面解绑收口（完整保留本地全部回忆副本）。
  Future<bool> confirmPendingUnverifiedUnbind() async {
    final pending = _unverifiedRemoteUnbindSignal;
    if (!isPaired || pending == null) return false;
    _unverifiedRemoteUnbindSignal = null;
    await _handleRemoteUnbindSignal(
      pending.copyWith(verifiedCryptographically: true),
    );
    return !isPaired;
  }

  /// 伴侣单方面解绑后的本机自动优雅收口：
  /// - 立即断开传输、销毁旧主密钥、退出同屏、切入 `soloOffline`（0 外联）；
  /// - 100% 完整保留本地全部照片/悄悄话/留声/批注/百事志副本；
  /// - 写入未读 [PartnerUnboundNotice] 与动态信箱记录，并通知 `CoupleLibraryBridge`。
  Future<void> _applyPartnerInitiatedUnbind({
    required String spaceId,
    required String spaceTitle,
    required String initiatorMemberId,
    required String initiatorDisplayName,
    required int unboundAtMs,
    required bool viaOfflineTombstone,
    String reason = '',
    String sourceOpId = '',
  }) {
    final inFlight = _remoteUnbindInFlight;
    if (inFlight != null) return inFlight;
    if (!isPaired) return Future<void>.value();

    final future = _applyPartnerInitiatedUnbindImpl(
      spaceId: spaceId,
      spaceTitle: spaceTitle,
      initiatorMemberId: initiatorMemberId,
      initiatorDisplayName: initiatorDisplayName,
      unboundAtMs: unboundAtMs,
      viaOfflineTombstone: viaOfflineTombstone,
      reason: reason,
      sourceOpId: sourceOpId,
    );
    _remoteUnbindInFlight = future;
    return future.whenComplete(() {
      if (identical(_remoteUnbindInFlight, future)) {
        _remoteUnbindInFlight = null;
      }
    });
  }

  Future<void> _applyPartnerInitiatedUnbindImpl({
    required String spaceId,
    required String spaceTitle,
    required String initiatorMemberId,
    required String initiatorDisplayName,
    required int unboundAtMs,
    required bool viaOfflineTombstone,
    String reason = '',
    String sourceOpId = '',
  }) async {
    final oldSpaceId = _space.spaceId;
    if (oldSpaceId.trim().isNotEmpty) {
      _localUnboundSpaceHashes.add(SyncCryptoHelper.lanSpaceIdHash(oldSpaceId));
    }

    // 同步原子切换本地状态并切断活跃传输句柄，避免解绑信号与原生异步 I/O 之间再泄出任何包。
    final envSub = _envelopeSub;
    final coViewSub = _coViewSub;
    final trafficSub = _trafficSub;
    final connSub = _connStateSub;
    final peersSub = _peersSub;
    final remoteUnbindSub = _remoteUnbindSub;
    _envelopeSub = null;
    _coViewSub = null;
    _trafficSub = null;
    _connStateSub = null;
    _peersSub = null;
    _remoteUnbindSub = null;
    final prevTransport = _transport;
    _transport = null;

    _pendingOutboundOps.clear();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _unverifiedRemoteUnbindSignal = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _coViewState = null;
    _discoveredPeers = const <SyncPeerPresence>[];
    _attentionReason = null;

    final notice = PartnerUnboundNotice(
      spaceId: spaceId,
      spaceTitle: spaceTitle.isNotEmpty ? spaceTitle : _space.spaceName,
      initiatorMemberId: initiatorMemberId,
      initiatorDisplayName: initiatorDisplayName.isNotEmpty
          ? initiatorDisplayName
          : 'Ta',
      unboundAtMs: unboundAtMs,
      viaOfflineTombstone: viaOfflineTombstone,
      acknowledged: false,
      keepCompleteLocalCopy: true,
      reason: reason,
    );

    final meOnly = _space.me!;
    _space = _space.copyWith(
      members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
      pairingState: CouplePairingState.unboundLocalCopy,
      spaceKeyId: '',
      spaceKeyFingerprint: '',
      safetyEmblems: const <SafetySealEmblem>[],
      safetyVerified: false,
      syncStatus: CoupleSyncStatus.soloOffline,
      transportKind: SyncTransportKind.none,
      unboundAtMs: unboundAtMs,
      partnerUnboundNotice: notice,
      clearExclusiveBindingLock: true,
      clearPendingInviteMeta: true,
    );

    _recordActivity(
      kind: CoupleActivityKind.spaceUnbound,
      actorMemberId: initiatorMemberId,
      summaryText:
          '${notice.initiatorDisplayName} 已解除「${notice.spaceTitle}」的双人绑定，全部回忆副本已完整留存在本地',
      atMs: unboundAtMs,
      opId: sourceOpId,
    );

    if (_partnerUnboundListeners.isNotEmpty) {
      final listeners = List<PartnerUnboundCallback>.of(
        _partnerUnboundListeners,
      );
      for (final listener in listeners) {
        listener(notice);
      }
    }
    _notify();

    // 异步顺序落盘原生墓碑、销毁 Keystore 主密钥与硬件排他锁，最后非阻塞回收旧传输句柄，
    // 严防在入站流回调链路内同步 await prevTransport.dispose() 挂起导致跳过清密与硬件锁残死！
    await _tryNativeMarkSpaceUnboundTombstone(oldSpaceId);
    await _tryNativeClearSpaceKey(oldSpaceId);
    unawaited(
      envSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      coViewSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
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
    if (prevTransport != null) {
      unawaited(
        prevTransport
            .disconnect()
            .catchError((Object _) {})
            .then((_) => prevTransport.dispose())
            .catchError((Object _) {}),
      );
    }
  }

  /// V11.2 当前设备收到同账号主设备发出的针对自身的 `deviceRevoke` 后，
  /// 立即断开同步通道、销毁本机空间主密钥与排他锁并安全回落单人离线态。
  Future<void> _handleSelfDeviceRevoked({
    required String initiatorDeviceId,
  }) async {
    final oldSpaceId = _space.spaceId;
    final now = _nowMsProvider();
    final envSub = _envelopeSub;
    final coViewSub = _coViewSub;
    final trafficSub = _trafficSub;
    final connSub = _connStateSub;
    final peersSub = _peersSub;
    final remoteUnbindSub = _remoteUnbindSub;
    _envelopeSub = null;
    _coViewSub = null;
    _trafficSub = null;
    _connStateSub = null;
    _peersSub = null;
    _remoteUnbindSub = null;
    final prevTransport = _transport;
    _transport = null;

    _pendingOutboundOps.clear();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _unverifiedRemoteUnbindSignal = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _coViewState = null;
    _discoveredPeers = const <SyncPeerPresence>[];
    _attentionReason = '此设备已被你的主设备移除授权，已自动断开同步并清除空间密钥';

    final meOnly = _space.me!;
    final myDev = meOnly.findDevice(_myDeviceId);
    _space = _space.copyWith(
      spaceId: 'solo_$_myMemberId',
      members: <CoupleMember>[
        meOnly.copyWith(
          safetyVerified: false,
          devices: myDev != null ? <SyncDevice>[myDev] : meOnly.devices,
        ),
      ],
      pairingState: CouplePairingState.solo,
      spaceKeyId: '',
      spaceKeyFingerprint: '',
      safetyEmblems: const <SafetySealEmblem>[],
      safetyVerified: false,
      syncStatus: CoupleSyncStatus.soloOffline,
      transportKind: SyncTransportKind.none,
      clearExclusiveBindingLock: true,
      clearPendingInviteMeta: true,
    );
    _recordActivity(
      kind: CoupleActivityKind.deviceJoined,
      actorMemberId: _myMemberId,
      summaryText: '此设备已被主设备($initiatorDeviceId)移除授权，已退出双人空间同步',
      atMs: now,
    );
    _notify();

    await _tryNativeClearSpaceKey(oldSpaceId);
    unawaited(
      envSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      coViewSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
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
    if (prevTransport != null) {
      unawaited(
        prevTransport
            .disconnect()
            .catchError((Object _) {})
            .then((_) => prevTransport.dispose())
            .catchError((Object _) {}),
      );
    }
  }

  static bool _isSpaceUnboundErrorCode(String? code) {
    if (code == null || code.isEmpty) return false;
    final upper = code.trim().toUpperCase();
    return upper == RemoteUnbindSignal.errorCodeSpaceUnbound ||
        upper == '410_SPACE_UNBOUND' ||
        upper == 'HTTP_410_SPACE_UNBOUND';
  }

  void _applyInboundCoViewSignal(CoViewState incoming) {
    if (!isPaired || incoming.leaderDeviceId == _myDeviceId) return;
    final now = _nowMsProvider();
    final existingRipples = _coViewState?.liveRipplesAt(now) ?? <CoViewRipple>[];
    final rippleById = <String, CoViewRipple>{
      for (final r in existingRipples) r.rippleId: r,
      for (final r in incoming.liveRipplesAt(now)) r.rippleId: r,
    };

    _coViewState = incoming.copyWith(
      activeRipples: rippleById.values.toList(growable: false),
      participantDeviceIds: <String>{
        ...incoming.participantDeviceIds,
        _myDeviceId,
      },
    );
    _notify();
  }

  void _handleTransportConnectionState(SyncTransportConnectionState state) {
    if (!isPaired) {
      _setSyncStatus(CoupleSyncStatus.soloOffline);
      return;
    }
    switch (state) {
      case SyncTransportConnectionState.connected:
        _setSyncStatus(_deriveHealthyStatus());
      case SyncTransportConnectionState.syncing:
        _setSyncStatus(
          _transport?.kind == SyncTransportKind.webdav
              ? CoupleSyncStatus.webdavSyncing
              : _deriveHealthyStatus(),
        );
      case SyncTransportConnectionState.disconnected:
      case SyncTransportConnectionState.connecting:
      case SyncTransportConnectionState.unconfigured:
        if (_unverifiedRemoteUnbindSignal != null) {
          _setSyncStatus(CoupleSyncStatus.attentionNeeded);
          return;
        }
        _setSyncStatus(
          _pendingOutboundOps.isNotEmpty
              ? CoupleSyncStatus.pendingOfflineQueue
              : CoupleSyncStatus.pairedIdle,
        );
      case SyncTransportConnectionState.error:
        _setAttention('同步传输通道发生连接异常，已切入离线待发保护');
    }
  }

  CoupleSyncStatus _deriveHealthyStatus() {
    if (!isPaired) return CoupleSyncStatus.soloOffline;
    if (_attentionReason != null) return CoupleSyncStatus.attentionNeeded;
    if (_pendingOutboundOps.isNotEmpty) {
      return CoupleSyncStatus.pendingOfflineQueue;
    }
    final t = _transport;
    if (t == null || !t.connectionState.isReadyForTransfer) {
      return CoupleSyncStatus.pairedIdle;
    }
    return switch (t.kind) {
      SyncTransportKind.lan || SyncTransportKind.mock =>
        CoupleSyncStatus.lanRealtime,
      SyncTransportKind.webdav => CoupleSyncStatus.webdavSyncing,
      SyncTransportKind.cloud => CoupleSyncStatus.cloudRealtime,
      SyncTransportKind.none => CoupleSyncStatus.pairedIdle,
    };
  }

  void _setSyncStatus(CoupleSyncStatus next) {
    if (_space.syncStatus == next) return;
    _space = _space.copyWith(syncStatus: next);
    _notify();
  }

  void _setAttention(String reason) {
    _attentionReason = reason;
    if (isPaired) {
      _space = _space.copyWith(syncStatus: CoupleSyncStatus.attentionNeeded);
    }
    _notify();
  }

  void _syncSpaceAlbumMetaFromEngine() {
    _space = _space.copyWith(albumMetas: _mergeEngine.albums);
  }

  /// 将合并引擎中的 `deviceAnnounce` / `deviceRevoke`（含冷启持久化历史吊销集）同步回 `_space.members`（单成员 <= 5 台）。
  void _syncMemberDevicesFromEngine(List<SyncOp> appliedOps) {
    final revokedByMember = <String, Set<String>>{};
    for (final member in _space.members) {
      final persistedRevoked = _mergeEngine.revokedDeviceIdsForMember(
        member.memberId,
      );
      if (persistedRevoked.isNotEmpty) {
        revokedByMember
            .putIfAbsent(member.memberId, () => <String>{})
            .addAll(persistedRevoked);
      }
    }
    for (final op in appliedOps) {
      if (op.type == SyncOpType.deviceRevoke) {
        final devId = op.entityId.trim().isNotEmpty
            ? op.entityId.trim()
            : ((op.payload['deviceId'] as String?)?.trim() ?? '');
        if (devId.isNotEmpty) {
          revokedByMember
              .putIfAbsent(op.authorMemberId, () => <String>{})
              .add(devId);
        }
      }
    }

    final updatedMembers = _space.members
        .map((member) {
          final engineDevices = _mergeEngine.devicesForMember(member.memberId);
          final revoked = revokedByMember[member.memberId] ?? const <String>{};
          if (engineDevices.isEmpty && revoked.isEmpty) return member;

          final byId = <String, SyncDevice>{
            for (final d in member.devices)
              if (!revoked.contains(d.deviceId)) d.deviceId: d,
          };
          for (final dev in engineDevices) {
            if (revoked.contains(dev.deviceId)) {
              continue;
            }
            if (byId.containsKey(dev.deviceId)) {
              final existing = byId[dev.deviceId]!;
              byId[dev.deviceId] = existing.copyWith(
                deviceName: dev.deviceName,
                formFactor: dev.formFactor,
                lastSeenAtMs: dev.lastSeenAtMs > existing.lastSeenAtMs
                    ? dev.lastSeenAtMs
                    : existing.lastSeenAtMs,
                isOnline: true,
                appVersion: dev.appVersion,
              );
            } else if (byId.length < CoupleMember.maxDevicesPerMember) {
              byId[dev.deviceId] = dev.copyWith(
                isCurrentDevice: dev.deviceId == _myDeviceId,
              );
            }
          }
          return member.copyWith(devices: byId.values.toList(growable: false));
        })
        .toList(growable: false);

    _space = _space.copyWith(members: updatedMembers);
  }

  void _trimPersonalLayerOps() {
    if (_personalLayerOps.length > _maxPersonalLayerOps) {
      _personalLayerOps.removeRange(
        0,
        _personalLayerOps.length - _maxPersonalLayerOps,
      );
    }
  }

  void _trimRawActivities() {
    if (_rawActivities.length > _maxRawActivities) {
      _rawActivities.removeRange(0, _rawActivities.length - _maxRawActivities);
    }
  }

  void _recordActivity({
    required CoupleActivityKind kind,
    required String actorMemberId,
    required String summaryText,
    required int atMs,
    String albumId = '',
    List<String> photoIds = const <String>[],
    String opId = '',
  }) {
    _rawActivities.add(
      CoupleActivityEvent(
        eventId: 'act_${atMs}_${++_localSeq}',
        kind: kind,
        actorMemberId: actorMemberId,
        albumId: albumId,
        targetPhotoIds: photoIds,
        summaryText: summaryText,
        firstAtMs: atMs,
        lastAtMs: atMs,
        mergedCount: 1,
        isRead: actorMemberId == _myMemberId,
        sourceOpIds: opId.isEmpty ? const <String>[] : <String>[opId],
      ),
    );
    _trimRawActivities();
    _activitiesRevision++;
  }

  void _recordRemoteActivityFromOp(SyncOp op, String canonicalId) {
    final albumId = _extractAlbumIdFromOp(op);
    final atMs = op.hlc.physicalMs;
    switch (op.type) {
      case SyncOpType.photoUpsert:
        _recordActivity(
          kind: CoupleActivityKind.photoAdded,
          actorMemberId: op.authorMemberId,
          albumId: albumId,
          photoIds: <String>[canonicalId],
          summaryText: 'Ta 添加了一张新照片',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.dualHeartToggle:
        if (op.payload['liked'] == true) {
          _recordActivity(
            kind: CoupleActivityKind.dualHeartUpdated,
            actorMemberId: op.authorMemberId,
            albumId: albumId,
            photoIds: <String>[canonicalId],
            summaryText: 'Ta 点亮了一颗心',
            atMs: atMs,
            opId: op.opId,
          );
        }
      case SyncOpType.diaryAppend:
        final hasVoice =
            (op.payload['voiceBlobHash'] as String?)?.isNotEmpty == true;
        _recordActivity(
          kind: hasVoice
              ? CoupleActivityKind.voiceNoteAdded
              : CoupleActivityKind.diaryEntryAdded,
          actorMemberId: op.authorMemberId,
          albumId: albumId,
          photoIds: <String>[
            (op.payload['photoId'] as String?) ?? canonicalId,
          ],
          summaryText: hasVoice ? 'Ta 留下了一段语音留声' : 'Ta 写下了一条交换日记',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.diaryHighlightUpdate:
        final rawHighlights = op.payload['highlights'];
        if (rawHighlights is List && rawHighlights.isNotEmpty) {
          _recordActivity(
            kind: CoupleActivityKind.diaryEntryAdded,
            actorMemberId: op.authorMemberId,
            albumId: albumId,
            photoIds: <String>[
              (op.payload['photoId'] as String?) ?? canonicalId,
            ],
            summaryText: 'Ta 标亮了交换日记里的重点句子',
            atMs: atMs,
            opId: op.opId,
          );
        }
      case SyncOpType.pinNoteUpsert:
        _recordActivity(
          kind: CoupleActivityKind.pinNoteAdded,
          actorMemberId: op.authorMemberId,
          albumId: albumId,
          photoIds: <String>[
            (op.payload['photoId'] as String?) ?? canonicalId,
          ],
          summaryText: 'Ta 贴上了一条照片角落微光批注',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.albumSurpriseReveal:
        _recordActivity(
          kind: CoupleActivityKind.surpriseRevealed,
          actorMemberId: op.authorMemberId,
          albumId: albumId,
          summaryText: 'Ta 揭晓了一本惊喜盲盒相册！',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.bucketPerspectiveUpsert:
        _recordActivity(
          kind: CoupleActivityKind.bucketNoteAdded,
          actorMemberId: op.authorMemberId,
          summaryText: 'Ta 点亮并记录了一件恋爱小事',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.capsuleDeliver:
        _recordActivity(
          kind: CoupleActivityKind.capsuleDelivered,
          actorMemberId: op.authorMemberId,
          summaryText: 'Ta 远程投递了一封火漆时间胶囊',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.deviceAnnounce:
        final actorName =
            _space.findMember(op.authorMemberId)?.displayName ??
            (op.payload['memberDisplayName'] as String?)?.trim() ??
            'Ta';
        final devName =
            (op.payload['deviceName'] as String?)?.trim().isNotEmpty == true
            ? (op.payload['deviceName'] as String).trim()
            : '新设备';
        final ff = DeviceFormFactor.fromStorage(
          op.payload['formFactor'] as String?,
        );
        _recordActivity(
          kind: CoupleActivityKind.deviceJoined,
          actorMemberId: op.authorMemberId,
          summaryText:
              '$actorName 新增了授权设备「$devName（${ff.label}）」· 可在成员与设备中随时核查',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.deviceRevoke:
        final actorName =
            _space.findMember(op.authorMemberId)?.displayName ??
            (op.payload['memberDisplayName'] as String?)?.trim() ??
            'Ta';
        final devName =
            (op.payload['deviceName'] as String?)?.trim().isNotEmpty == true
            ? (op.payload['deviceName'] as String).trim()
            : '旧设备';
        _recordActivity(
          kind: CoupleActivityKind.deviceJoined,
          actorMemberId: op.authorMemberId,
          summaryText: '$actorName 移除了授权设备「$devName」',
          atMs: atMs,
          opId: op.opId,
        );
      default:
        break;
    }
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

  void _notify() {
    if (!_disposed) {
      notifyListeners();
      _schedulePersist();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    unawaited(_envelopeSub?.cancel());
    unawaited(_coViewSub?.cancel());
    unawaited(_trafficSub?.cancel());
    unawaited(_connStateSub?.cancel());
    unawaited(_peersSub?.cancel());
    unawaited(_remoteUnbindSub?.cancel());
    final activeTransport = _transport;
    _transport = null;
    if (activeTransport != null) {
      unawaited(activeTransport.dispose().catchError((Object _) {}));
    }
    _bridgeStateExporter = null;
    _bridgeStateImporter = null;
    _photoLayerResolver = null;
    _remoteOpsAppliedListeners.clear();
    _partnerUnboundListeners.clear();
    super.dispose();
  }

  static int _systemNowMs() => DateTime.now().millisecondsSinceEpoch;
}
