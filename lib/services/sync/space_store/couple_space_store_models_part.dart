part of '../couple_space_store.dart';

/// V12.0 M2 (`P-02`) 传输进度细粒度只读快照（仅进度胶囊订阅，跳变时不触发整页 rebuild）。
@immutable
class CoupleSyncProgressSnapshot {
  const CoupleSyncProgressSnapshot({
    this.syncing = false,
    this.pendingCount = 0,
    this.completedCount = 0,
    this.totalCount = 0,
  });

  final bool syncing;
  final int pendingCount;
  final int completedCount;
  final int totalCount;

  double get progressRatio {
    if (totalCount <= 0) return pendingCount <= 0 ? 1.0 : 0.0;
    return (completedCount / totalCount).clamp(0.0, 1.0);
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is CoupleSyncProgressSnapshot &&
            other.syncing == syncing &&
            other.pendingCount == pendingCount &&
            other.completedCount == completedCount &&
            other.totalCount == totalCount);
  }

  @override
  int get hashCode =>
      Object.hash(syncing, pendingCount, completedCount, totalCount);
}

/// V12.0 M2 (`P-02`) 顶栏在线与连接态细粒度快照。
@immutable
class CoupleConnectionBadgeSnapshot {
  const CoupleConnectionBadgeSnapshot({
    this.isPaired = false,
    this.liveConnected = false,
    this.transportKind = SyncTransportKind.lan,
    this.partnerName = '伴侣',
    this.isRevoked = false,
    this.syncStatus = CoupleSyncStatus.soloOffline,
    this.hasUnreadPartnerUnboundNotice = false,
  });

  final bool isPaired;
  final bool liveConnected;
  final SyncTransportKind transportKind;
  final String partnerName;
  final bool isRevoked;
  final CoupleSyncStatus syncStatus;
  final bool hasUnreadPartnerUnboundNotice;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is CoupleConnectionBadgeSnapshot &&
            other.isPaired == isPaired &&
            other.liveConnected == liveConnected &&
            other.transportKind == transportKind &&
            other.partnerName == partnerName &&
            other.isRevoked == isRevoked &&
            other.syncStatus == syncStatus &&
            other.hasUnreadPartnerUnboundNotice ==
                hasUnreadPartnerUnboundNotice);
  }

  @override
  int get hashCode => Object.hash(
    isPaired,
    liveConnected,
    transportKind,
    partnerName,
    isRevoked,
    syncStatus,
    hasUnreadPartnerUnboundNotice,
  );
}

/// WebDAV 重授权生命周期相位（供 UI 在不可中断提交期锁定取消/返回/遮罩/超时）。
enum WebDavReauthPhase {
  /// 当前无进行中的 WebDAV 重授权事务。
  idle,

  /// 远端凭据与目录探针校验期（允许取消、系统返回、遮罩关闭与超时）。
  probing,

  /// 原生安全存储保存凭据与 Store 原子接管通道期（不可中断，需等待实际结果后再反馈）。
  committing,

  /// 凭据与通道已提交接管完成，正在执行后续待传队列同步（已退出不可中断期）。
  syncing,
}

/// 5185 遗留快照或历史通道首选的云端恢复判定态。
enum CloudPreferenceRecoveryState {
  /// 无需恢复（当前已是 Cloud、未配对、非 LAN 或无合法云端配置）。
  none,

  /// 可确定原首选为 Cloud（如 5185 临时 LAN 回退污染快照），冷启将自动恢复 Cloud 首选。
  autoRecoverableCloud,

  /// 历史 LAN 快照同时保留合法云端地址但无法确定是否由用户主动切换，不强制改回并提供恢复入口。
  ambiguousLegacyLanWithCloudMeta,

  /// 明确由用户主动选择 LAN，不强制改回 Cloud。
  explicitLanSelected,
}

/// WebDAV 历史通道健康分级状态（供同步中心精准区分健康/断连/不可达/凭据失效/本地凭据缺失五态）。
enum WebDavConnectionHealthState {
  /// 当前不处于 WebDAV 同步上下文。
  notApplicable,

  /// 已建立活跃且健康的 WebDAV 连接。
  healthy,

  /// 持久化快照保留了 WebDAV 配置，但当前无活动通道或已断开。
  noActiveTransport,

  /// 网络错误、DNS/TLS 异常、超时或服务端 5xx 等导致的网盘服务暂不可达。
  serviceUnreachable,

  /// 本机安全存储缺少有效 WebDAV 凭据（如旧快照/重置安全区），需要按需重新授权登录。
  credentialsMissing,

  /// HTTP 401/403 授权过期或账号/应用密码失效，需要按需重新授权。
  credentialsInvalid;

  /// 是否需要引导用户打开重新授权弹窗。
  bool get requiresReauth =>
      this == WebDavConnectionHealthState.credentialsMissing ||
      this == WebDavConnectionHealthState.credentialsInvalid;
}

/// 兼容别名：云端配对房间授权结果类型。
typedef CloudPairingRoomResult = CloudPairingResult;

/// 本地照片隔离层解析回调（由 [CoupleLibraryBridge] 注入，确保出站日记/高亮/图钉/同屏严格按本地真实隔离层 Fail-Closed）。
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
    this.candidateHosts = const <String>[],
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
  final List<String> candidateHosts;

  bool isExpiredAt(int nowMs) => nowMs >= expiresAtMs;
  bool get hasLanEndpoint =>
      (lanHost.trim().isNotEmpty || candidateHosts.isNotEmpty) &&
      lanPort >= 1024;

  /// 按优先级合并去重后的全部合法私网候选地址（优先 `lanHost`，次选热点/多网卡 `candidateHosts`）。
  List<String> get allCandidateHosts {
    final result = <String>[];
    final primary = lanHost.trim();
    if (primary.isNotEmpty && LanAddressGuard.isAllowedLanAddress(primary)) {
      result.add(primary);
    }
    for (final raw in candidateHosts) {
      final h = raw.trim();
      if (h.isNotEmpty &&
          !result.contains(h) &&
          LanAddressGuard.isAllowedLanAddress(h)) {
        result.add(h);
      }
    }
    return List<String>.unmodifiable(result);
  }

  WaxPairingInvite copyWith({
    String? lanHost,
    int? lanPort,
    List<String>? candidateHosts,
  }) {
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
      candidateHosts: candidateHosts == null
          ? this.candidateHosts
          : List<String>.unmodifiable(candidateHosts),
    );
  }

  /// 生成用于真实 ISO/IEC 18004 QR Code 展示的紧凑短载荷（`withyou://pair?v=1&d=...`）。
  String toCompactQrString() {
    final primary = lanHost.trim();
    final extraHosts = allCandidateHosts
        .where((h) => h != primary)
        .take(4)
        .toList(growable: false);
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
      if (primary.isNotEmpty) 'h': primary,
      if (lanPort >= 1024) 'pt': lanPort,
      if (extraHosts.isNotEmpty) 'hs': extraHosts,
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
        final rawCandidates = m['hs'];
        final parsedCandidates = <String>[];
        if (rawCandidates is List) {
          for (final item in rawCandidates) {
            final s = item?.toString().trim() ?? '';
            if (s.isNotEmpty &&
                !parsedCandidates.contains(s) &&
                LanAddressGuard.isAllowedLanAddress(s)) {
              parsedCandidates.add(s);
            }
          }
        }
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
          candidateHosts: List<String>.unmodifiable(parsedCandidates),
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
    if (candidateHosts.isNotEmpty) 'candidateHosts': candidateHosts,
  };

  factory WaxPairingInvite.fromJson(Map<String, dynamic> json) {
    final created = (json['createdAtMs'] as num?)?.toInt() ?? 0;
    final rawCandidates = json['candidateHosts'];
    final parsedCandidates = <String>[];
    if (rawCandidates is List) {
      for (final item in rawCandidates) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty && !parsedCandidates.contains(s)) {
          parsedCandidates.add(s);
        }
      }
    }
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
      candidateHosts: List<String>.unmodifiable(parsedCandidates),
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
    this.candidateHosts = const <String>[],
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
  final List<String> candidateHosts;

  List<String> get allCandidateHosts {
    final result = <String>[];
    final primary = lanHost.trim();
    if (primary.isNotEmpty && LanAddressGuard.isAllowedLanAddress(primary)) {
      result.add(primary);
    }
    for (final raw in candidateHosts) {
      final h = raw.trim();
      if (h.isNotEmpty &&
          !result.contains(h) &&
          LanAddressGuard.isAllowedLanAddress(h)) {
        result.add(h);
      }
    }
    return List<String>.unmodifiable(result);
  }

  String toCompactQrString() {
    final primary = lanHost.trim();
    final extraHosts = allCandidateHosts
        .where((h) => h != primary)
        .take(4)
        .toList(growable: false);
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
      if (primary.isNotEmpty) 'h': primary,
      if (lanPort >= 1024) 'pt': lanPort,
      if (extraHosts.isNotEmpty) 'hs': extraHosts,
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
    if (candidateHosts.isNotEmpty) 'candidateHosts': candidateHosts,
  };

  factory PartnerPairingReceipt.fromJson(Map<String, dynamic> json) {
    final rawCandidates = json['candidateHosts'];
    final parsedCandidates = <String>[];
    if (rawCandidates is List) {
      for (final item in rawCandidates) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty && !parsedCandidates.contains(s)) {
          parsedCandidates.add(s);
        }
      }
    }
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
      candidateHosts: List<String>.unmodifiable(parsedCandidates),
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
        final rawCandidates = m['hs'];
        final parsedCandidates = <String>[];
        if (rawCandidates is List) {
          for (final item in rawCandidates) {
            final s = item?.toString().trim() ?? '';
            if (s.isNotEmpty &&
                !parsedCandidates.contains(s) &&
                LanAddressGuard.isAllowedLanAddress(s)) {
              parsedCandidates.add(s);
            }
          }
        }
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
          candidateHosts: List<String>.unmodifiable(parsedCandidates),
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
    this.safetyVerified = false,
    this.safetyVerificationScope = SafetyVerificationScope.unverified,
    this.safetyVerificationKeyVersion = 0,
    this.safetyVerificationCommitmentHex,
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
  final bool safetyVerified;
  final SafetyVerificationScope safetyVerificationScope;
  final int safetyVerificationKeyVersion;
  final String? safetyVerificationCommitmentHex;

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
      if (safetyVerified &&
          safetyVerificationScope !=
              SafetyVerificationScope.unverified) ...<String, Object?>{
        'sv': true,
        'svs': safetyVerificationScope.storageValue,
        if (safetyVerificationKeyVersion > 0)
          'svk': safetyVerificationKeyVersion,
        if (safetyVerificationCommitmentHex != null &&
            safetyVerificationCommitmentHex!.trim().isNotEmpty)
          'svc': safetyVerificationCommitmentHex!.trim().toLowerCase(),
      },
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
      final rawSv = m['sv'] == true;
      final rawSvs = SafetyVerificationScope.fromStorage(
        (m['svs'] as String?)?.trim(),
      );
      final parsedSvk = (m['svk'] as num?)?.toInt() ?? 0;
      final rawSvc = (m['svc'] as String?)?.trim().toLowerCase();
      final effectiveSv = rawSv && rawSvs != SafetyVerificationScope.unverified;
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
        safetyVerified: effectiveSv,
        safetyVerificationScope: effectiveSv
            ? rawSvs
            : SafetyVerificationScope.unverified,
        safetyVerificationKeyVersion:
            effectiveSv && parsedSvk > 0 ? parsedSvk : 0,
        safetyVerificationCommitmentHex:
            effectiveSv && rawSvc != null && rawSvc.isNotEmpty ? rawSvc : null,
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
    this.hasPendingRemoteWork = false,
    this.skippedReason,
    this.errorMessage,
  });

  final bool executed;
  final int pushedOpCount;
  final int pulledEnvelopeCount;
  final int appliedRemoteOpCount;
  final int blockedSecurityOpCount;
  final bool hasPendingRemoteWork;
  final String? skippedReason;
  final String? errorMessage;

  bool get completedWithoutErrors =>
      executed &&
      skippedReason == null &&
      errorMessage == null &&
      !hasPendingRemoteWork &&
      blockedSecurityOpCount == 0;
}

/// 远端同步操作合入本地合并引擎后的观察回调（供 `CoupleLibraryBridge` 增量回放）。
typedef RemoteOpsAppliedCallback = void Function(List<SyncOp> appliedOps);

/// 伴侣单方面解绑并完成本机优雅收口后的观察回调（供 `CoupleLibraryBridge` 将共管相册温和转为本地纪念册）。
typedef PartnerUnboundCallback = void Function(PartnerUnboundNotice notice);

extension _CoupleSpaceStoreNullableStringExt on String {
  String? get takeIfNotEmpty => isEmpty ? null : this;
}

class _ScopedCoupleIntValueListenable implements ValueListenable<int> {
  _ScopedCoupleIntValueListenable(
    this._isStoreDisposed,
    this._acquire,
    this._releaseIfUnused,
    this._readCurrent,
  );

  final bool Function() _isStoreDisposed;
  final ValueNotifier<int> Function() _acquire;
  final void Function() _releaseIfUnused;
  final int Function() _readCurrent;
  final List<VoidCallback> _listeners = <VoidCallback>[];
  ValueNotifier<int>? _backing;

  @override
  int get value => _backing?.value ?? _readCurrent();

  void _onBackingChanged() {
    final snapshot = List<VoidCallback>.of(_listeners);
    for (final cb in snapshot) {
      cb();
    }
  }

  @override
  void addListener(VoidCallback listener) {
    if (_isStoreDisposed()) return;
    if (_listeners.isEmpty) {
      final backing = _acquire();
      _backing = backing;
      backing.addListener(_onBackingChanged);
    }
    _listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
    if (_listeners.isEmpty) {
      final backing = _backing;
      _backing = null;
      if (backing != null && !_isStoreDisposed()) {
        try {
          backing.removeListener(_onBackingChanged);
        } catch (_) {}
      }
      _releaseIfUnused();
    }
  }
}
