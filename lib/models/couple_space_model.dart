import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Characters;

import '../services/sync/couple_sync_protocol.dart'
    show SafetyVerificationScope;
import 'text_highlight_span.dart';

/// V11.7 同步单行文本安全净化器（供同屏弹幕、照片图钉批注与涟漪标签统一复用）：
/// - 将换行/制表/Unicode 行段落分隔符折叠为单个空格；
/// - 彻底剥离 ASCII C0 (`U+0000–U+001F`)、DEL/C1 (`U+007F–U+009F`)、
///   Unicode Bidi 双向覆写与隔离控制符 (`U+202A–U+202E`, `U+2066–U+2069`,
///   `U+200E–U+200F`, `U+061C`) 以及零宽字符 (`U+200B–U+200D`, `U+FEFF`)；
/// - 按 Unicode 字素簇（`Characters`）严格截断至 <= [maxGraphemes]，绝不劈断 Emoji 代理对。
abstract final class SyncTextSanitizer {
  static bool _isForbiddenControlOrFormatRune(int rune) {
    if ((rune >= 0x00 && rune <= 0x1F) || (rune >= 0x7F && rune <= 0x9F)) {
      return true;
    }
    if ((rune >= 0x202A && rune <= 0x202E) ||
        (rune >= 0x2066 && rune <= 0x2069) ||
        rune == 0x200E ||
        rune == 0x200F ||
        rune == 0x061C) {
      return true;
    }
    if ((rune >= 0x200B && rune <= 0x200D) || rune == 0xFEFF) {
      return true;
    }
    return false;
  }

  static String sanitizeSingleLine(String raw, {required int maxGraphemes}) {
    if (raw.isEmpty || maxGraphemes <= 0) return '';
    final buffer = StringBuffer();
    var lastWasWhitespaceFold = false;
    for (final rune in raw.runes) {
      if (rune == 0x20 ||
          rune == 0x0A ||
          rune == 0x0D ||
          rune == 0x09 ||
          rune == 0x0B ||
          rune == 0x0C ||
          rune == 0x85 ||
          rune == 0x2028 ||
          rune == 0x2029) {
        if (!lastWasWhitespaceFold) {
          buffer.writeCharCode(0x20);
          lastWasWhitespaceFold = true;
        }
        continue;
      }
      if (_isForbiddenControlOrFormatRune(rune)) {
        continue;
      }
      lastWasWhitespaceFold = false;
      buffer.writeCharCode(rune);
    }
    final trimmed = buffer.toString().trim();
    if (trimmed.isEmpty) return '';
    final chars = Characters(trimmed);
    if (chars.length <= maxGraphemes) return trimmed;
    return chars.take(maxGraphemes).toString().trimRight();
  }
}

/// 空间成员角色：一个双人空间最多包含 2 位成员（「我」与「Ta」）。
enum CoupleMemberRole {
  me('me', '我'),
  partner('partner', 'Ta');

  const CoupleMemberRole(this.storageValue, this.defaultLabel);

  final String storageValue;
  final String defaultLabel;

  static CoupleMemberRole fromStorage(String? raw) => switch (raw?.trim()) {
    'partner' => CoupleMemberRole.partner,
    _ => CoupleMemberRole.me,
  };
}

/// 终端设备形态（用于「2 位成员 × 手机/平板多设备」解耦展示与同屏映射）。
enum DeviceFormFactor {
  phone('phone', '手机'),
  tablet('tablet', '平板'),
  foldable('foldable', '折叠屏'),
  desktop('desktop', '桌面端'),
  unknown('unknown', '未知设备');

  const DeviceFormFactor(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static DeviceFormFactor fromStorage(String? raw) => switch (raw?.trim()) {
    'phone' => DeviceFormFactor.phone,
    'tablet' => DeviceFormFactor.tablet,
    'foldable' => DeviceFormFactor.foldable,
    'desktop' => DeviceFormFactor.desktop,
    _ => DeviceFormFactor.unknown,
  };
}

/// 空间配对生命周期状态。
enum CouplePairingState {
  solo('solo', '单人离线'),
  pairingPending('pairing_pending', '火漆配对中'),
  paired('paired', '已双人共管'),
  unboundLocalCopy('unbound_local_copy', '已体面解绑（保留完整副本）');

  const CouplePairingState(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static CouplePairingState fromStorage(String? raw) => switch (raw?.trim()) {
    'pairing_pending' => CouplePairingState.pairingPending,
    'paired' => CouplePairingState.paired,
    'unbound_local_copy' => CouplePairingState.unboundLocalCopy,
    _ => CouplePairingState.solo,
  };
}

/// 三层空间可见性隔离模型。
///
/// 安全铁律：加密暗室（Vault）处于代码层物理硬隔离，**绝不**属于任何可同步分层，
/// 永远无法进入同步队列或网络信封。
enum SpaceIsolationLayer {
  /// 个人私享层：仅同步至当前成员自己的多台设备，绝不下发给伴侣。
  personal('personal', '个人私享'),

  /// 双人共管层：空间内双方与各自全部已授权设备双向同步。
  shared('shared', '双人共管'),

  /// 惊喜盲盒筹备草稿层：揭晓前仅创建者及其名下多设备可见，绝不下发给伴侣。
  surpriseDraft('surprise_draft', '惊喜筹备草稿');

  const SpaceIsolationLayer(this.storageValue, this.label);

  final String storageValue;
  final String label;

  /// 是否允许向伴侣成员分发该层操作。
  bool get allowsPartnerDelivery => this == SpaceIsolationLayer.shared;

  static SpaceIsolationLayer fromStorage(String? raw) => switch (raw?.trim()) {
    'personal' => SpaceIsolationLayer.personal,
    'surprise_draft' => SpaceIsolationLayer.surpriseDraft,
    _ => SpaceIsolationLayer.shared,
  };
}

/// 3 种相册协作模式。
enum AlbumCollabMode {
  /// 平等共管：双方自由添加、编排、双心与留声。
  equal('equal', '平等共管'),

  /// 策展人守护：非策展人可添图、双心与评论，删除或改动排序/标题受策展人保护。
  curatorGuarded('curator_guarded', '策展人守护'),

  /// 惊喜盲盒：筹备期对伴侣保密，一键揭晓后转为双人共管并派发仪式通知。
  surpriseBox('surprise_box', '惊喜盲盒');

  const AlbumCollabMode(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static AlbumCollabMode fromStorage(String? raw) => switch (raw?.trim()) {
    'curator_guarded' => AlbumCollabMode.curatorGuarded,
    'surprise_box' => AlbumCollabMode.surpriseBox,
    _ => AlbumCollabMode.equal,
  };
}

/// 三态双心收藏（基于当前成员视角解析）。
enum DualHeartState {
  /// 无人点心。
  none('none', '未收藏'),

  /// 仅自己点心（单心）。
  mineOnly('mine_only', '我喜欢'),

  /// 仅伴侣点心（Ta 偷偷喜欢）。
  partnerOnly('partner_only', 'Ta 偷偷喜欢'),

  /// 双方同时点心（金色双人挚爱）。
  mutual('mutual', '金色双人挚爱');

  const DualHeartState(this.storageValue, this.label);

  final String storageValue;
  final String label;

  bool get isMutual => this == DualHeartState.mutual;
  bool get includesPartner =>
      this == DualHeartState.partnerOnly || this == DualHeartState.mutual;
  bool get includesMine =>
      this == DualHeartState.mineOnly || this == DualHeartState.mutual;

  static DualHeartState fromStorage(String? raw) => switch (raw?.trim()) {
    'mine_only' => DualHeartState.mineOnly,
    'partner_only' => DualHeartState.partnerOnly,
    'mutual' => DualHeartState.mutual,
    _ => DualHeartState.none,
  };
}

/// 双人同步状态机（涵盖单人 0 外联休眠、三档通道、离线待发队列与告警态）。
enum CoupleSyncStatus {
  /// 单人未配对：物理 0 字节外联休眠。
  soloOffline('solo_offline', '单人离线（0 外联）'),

  /// 已配对但当前无活跃实时链路（等待通道唤醒）。
  pairedIdle('paired_idle', '已配对待机'),

  /// 同城局域网毫秒级直连同步中。
  lanRealtime('lan_realtime', '局域网实时共管'),

  /// 异地自托管 WebDAV 加密双向同步中。
  webdavSyncing('webdav_syncing', 'WebDAV 加密同步'),

  /// 商业云端实时同步中。
  cloudRealtime('cloud_realtime', '云端实时共管'),

  /// 断网或通道暂不可用，本地已积压加密待发队列，恢复后自动补发。
  pendingOfflineQueue('pending_offline_queue', '离线待同步队列'),

  /// 需要用户关注（例如安全纹章未验真、令牌过期或密钥版本失配）。
  attentionNeeded('attention_needed', '需要处理');

  const CoupleSyncStatus(this.storageValue, this.label);

  final String storageValue;
  final String label;

  bool get allowsNetwork => this != CoupleSyncStatus.soloOffline;

  bool get isRealtimeConnected =>
      this == CoupleSyncStatus.lanRealtime ||
      this == CoupleSyncStatus.cloudRealtime;

  static CoupleSyncStatus fromStorage(String? raw) => switch (raw?.trim()) {
    'paired_idle' => CoupleSyncStatus.pairedIdle,
    'lan_realtime' => CoupleSyncStatus.lanRealtime,
    'webdav_syncing' => CoupleSyncStatus.webdavSyncing,
    'cloud_realtime' => CoupleSyncStatus.cloudRealtime,
    'pending_offline_queue' => CoupleSyncStatus.pendingOfflineQueue,
    'attention_needed' => CoupleSyncStatus.attentionNeeded,
    _ => CoupleSyncStatus.soloOffline,
  };
}

/// 3 档省流同步策略。
enum SyncBandwidthPolicy {
  /// 默认：极速省流（256px WebP 缩略图秒传 + 原图 Wi-Fi 或按需补全）。
  fastSaver('fast_saver', '极速省流（推荐）'),

  /// Wi-Fi 全量原图双机镜像灾备。
  wifiFullMirror('wifi_full_mirror', 'Wi-Fi 全量原图镜像'),

  /// 仅同步文字、双心、批注与互动元数据，不自动拉取图片体。
  metadataOnly('metadata_only', '仅文字互动');

  const SyncBandwidthPolicy(this.storageValue, this.label);

  final String storageValue;
  final String label;

  /// 是否允许自动同步缩略图（256px WebP）。
  bool shouldAutoTransferThumbnail({required bool onWifi}) => switch (this) {
    SyncBandwidthPolicy.fastSaver => true,
    SyncBandwidthPolicy.wifiFullMirror => true,
    SyncBandwidthPolicy.metadataOnly => false,
  };

  /// 是否允许后台自动同步全尺寸原图。
  bool shouldAutoTransferOriginal({required bool onWifi}) => switch (this) {
    SyncBandwidthPolicy.fastSaver => false,
    SyncBandwidthPolicy.wifiFullMirror => onWifi,
    SyncBandwidthPolicy.metadataOnly => false,
  };

  /// 是否同步结构化元数据、交换日记与双心。
  bool shouldTransferMetadata() => true;

  static SyncBandwidthPolicy fromStorage(String? raw) => switch (raw?.trim()) {
    'wifi_full_mirror' => SyncBandwidthPolicy.wifiFullMirror,
    'metadata_only' => SyncBandwidthPolicy.metadataOnly,
    _ => SyncBandwidthPolicy.fastSaver,
  };
}

/// 同步传输通道类别。
enum SyncTransportKind {
  none('none', '未启用'),
  lan('lan', '局域网直连'),
  webdav('webdav', 'WebDAV 网盘'),
  cloud('cloud', '云端实时'),
  mock('mock', '内存沙箱');

  const SyncTransportKind(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static SyncTransportKind fromStorage(String? raw) => switch (raw?.trim()) {
    'lan' => SyncTransportKind.lan,
    'webdav' => SyncTransportKind.webdav,
    'cloud' => SyncTransportKind.cloud,
    'mock' => SyncTransportKind.mock,
    _ => SyncTransportKind.none,
  };
}

/// 单台授权设备描述。
@immutable
class SyncDevice {
  const SyncDevice({
    required this.deviceId,
    required this.memberId,
    required this.deviceName,
    this.formFactor = DeviceFormFactor.phone,
    this.publicKeyB64 = '',
    this.addedAtMs = 0,
    this.lastSeenAtMs = 0,
    this.isCurrentDevice = false,
    this.isOnline = false,
    this.appVersion = '11.2.0',
  });

  final String deviceId;
  final String memberId;
  final String deviceName;
  final DeviceFormFactor formFactor;
  final String publicKeyB64;
  final int addedAtMs;
  final int lastSeenAtMs;
  final bool isCurrentDevice;
  final bool isOnline;
  final String appVersion;

  SyncDevice copyWith({
    String? deviceId,
    String? memberId,
    String? deviceName,
    DeviceFormFactor? formFactor,
    String? publicKeyB64,
    int? addedAtMs,
    int? lastSeenAtMs,
    bool? isCurrentDevice,
    bool? isOnline,
    String? appVersion,
  }) {
    return SyncDevice(
      deviceId: deviceId ?? this.deviceId,
      memberId: memberId ?? this.memberId,
      deviceName: deviceName ?? this.deviceName,
      formFactor: formFactor ?? this.formFactor,
      publicKeyB64: publicKeyB64 ?? this.publicKeyB64,
      addedAtMs: addedAtMs ?? this.addedAtMs,
      lastSeenAtMs: lastSeenAtMs ?? this.lastSeenAtMs,
      isCurrentDevice: isCurrentDevice ?? this.isCurrentDevice,
      isOnline: isOnline ?? this.isOnline,
      appVersion: appVersion ?? this.appVersion,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'deviceId': deviceId,
    'memberId': memberId,
    'deviceName': deviceName,
    'formFactor': formFactor.storageValue,
    'publicKeyB64': publicKeyB64,
    'addedAtMs': addedAtMs,
    'lastSeenAtMs': lastSeenAtMs,
    'isCurrentDevice': isCurrentDevice,
    'isOnline': isOnline,
    'appVersion': appVersion,
  };

  factory SyncDevice.fromJson(Map<String, dynamic> json) {
    return SyncDevice(
      deviceId: (json['deviceId'] as String?)?.trim() ?? '',
      memberId: (json['memberId'] as String?)?.trim() ?? '',
      deviceName: (json['deviceName'] as String?)?.trim() ?? '我的设备',
      formFactor: DeviceFormFactor.fromStorage(json['formFactor'] as String?),
      publicKeyB64: (json['publicKeyB64'] as String?)?.trim() ?? '',
      addedAtMs: _parseInt(json['addedAtMs']),
      lastSeenAtMs: _parseInt(json['lastSeenAtMs']),
      isCurrentDevice: (json['isCurrentDevice'] as bool?) ?? false,
      isOnline: (json['isOnline'] as bool?) ?? false,
      appVersion: (json['appVersion'] as String?)?.trim() ?? '11.2.0',
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is SyncDevice &&
            other.deviceId == deviceId &&
            other.memberId == memberId &&
            other.deviceName == deviceName &&
            other.formFactor == formFactor &&
            other.publicKeyB64 == publicKeyB64 &&
            other.addedAtMs == addedAtMs &&
            other.lastSeenAtMs == lastSeenAtMs &&
            other.isCurrentDevice == isCurrentDevice &&
            other.isOnline == isOnline &&
            other.appVersion == appVersion);
  }

  @override
  int get hashCode => Object.hash(
    deviceId,
    memberId,
    deviceName,
    formFactor,
    publicKeyB64,
    addedAtMs,
    lastSeenAtMs,
    isCurrentDevice,
    isOnline,
    appVersion,
  );
}

/// 空间成员（最多 2 位），每位成员可挂接多台手机/平板设备。
@immutable
class CoupleMember {
  static const int maxDevicesPerMember = 5;

  const CoupleMember({
    required this.memberId,
    required this.role,
    required this.displayName,
    this.avatarTag = '',
    this.identityPublicKeyB64 = '',
    this.joinedAtMs = 0,
    this.devices = const <SyncDevice>[],
    this.safetyVerified = false,
  });

  final String memberId;
  final CoupleMemberRole role;
  final String displayName;
  final String avatarTag;
  final String identityPublicKeyB64;
  final int joinedAtMs;
  final List<SyncDevice> devices;
  final bool safetyVerified;

  bool get hasTabletDevice =>
      devices.any((d) => d.formFactor == DeviceFormFactor.tablet);

  bool get hasAnyOnlineDevice => devices.any((d) => d.isOnline);

  SyncDevice? findDevice(String deviceId) {
    for (final device in devices) {
      if (device.deviceId == deviceId) return device;
    }
    return null;
  }

  CoupleMember copyWith({
    String? memberId,
    CoupleMemberRole? role,
    String? displayName,
    String? avatarTag,
    String? identityPublicKeyB64,
    int? joinedAtMs,
    List<SyncDevice>? devices,
    bool? safetyVerified,
  }) {
    return CoupleMember(
      memberId: memberId ?? this.memberId,
      role: role ?? this.role,
      displayName: displayName ?? this.displayName,
      avatarTag: avatarTag ?? this.avatarTag,
      identityPublicKeyB64: identityPublicKeyB64 ?? this.identityPublicKeyB64,
      joinedAtMs: joinedAtMs ?? this.joinedAtMs,
      devices: devices == null
          ? this.devices
          : List<SyncDevice>.unmodifiable(devices),
      safetyVerified: safetyVerified ?? this.safetyVerified,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'memberId': memberId,
    'role': role.storageValue,
    'displayName': displayName,
    'avatarTag': avatarTag,
    'identityPublicKeyB64': identityPublicKeyB64,
    'joinedAtMs': joinedAtMs,
    'devices': devices.map((d) => d.toJson()).toList(growable: false),
    'safetyVerified': safetyVerified,
  };

  factory CoupleMember.fromJson(Map<String, dynamic> json) {
    final rawDevices = json['devices'];
    final devices = <SyncDevice>[];
    if (rawDevices is List) {
      for (final item in rawDevices) {
        if (item is Map) {
          devices.add(
            SyncDevice.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    final role = CoupleMemberRole.fromStorage(json['role'] as String?);
    return CoupleMember(
      memberId: (json['memberId'] as String?)?.trim() ?? '',
      role: role,
      displayName:
          (json['displayName'] as String?)?.trim() ?? role.defaultLabel,
      avatarTag: (json['avatarTag'] as String?)?.trim() ?? '',
      identityPublicKeyB64:
          (json['identityPublicKeyB64'] as String?)?.trim() ?? '',
      joinedAtMs: _parseInt(json['joinedAtMs']),
      devices: List<SyncDevice>.unmodifiable(devices),
      safetyVerified: (json['safetyVerified'] as bool?) ?? false,
    );
  }
}

/// 4 枚安全纹章中的单枚视觉验真徽记（由双方公钥 + spaceId 经 SHA-256 确定性派生）。
@immutable
class SafetySealEmblem {
  const SafetySealEmblem({
    required this.code,
    required this.label,
    required this.symbol,
  });

  final String code;
  final String label;
  final String symbol;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'code': code,
    'label': label,
    'symbol': symbol,
  };

  factory SafetySealEmblem.fromJson(Map<String, dynamic> json) {
    return SafetySealEmblem(
      code: (json['code'] as String?)?.trim() ?? '',
      label: (json['label'] as String?)?.trim() ?? '',
      symbol: (json['symbol'] as String?)?.trim() ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is SafetySealEmblem &&
            other.code == code &&
            other.label == label &&
            other.symbol == symbol);
  }

  @override
  int get hashCode => Object.hash(code, label, symbol);
}

/// 单个相册的双人协作元信息（空间隔离层 + 协作模式 + 策展人 + 惊喜盲盒揭晓态）。
@immutable
class SharedAlbumMeta {
  const SharedAlbumMeta({
    required this.albumId,
    this.title = '',
    this.layer = SpaceIsolationLayer.shared,
    this.collabMode = AlbumCollabMode.equal,
    this.curatorMemberId = '',
    this.isSurpriseRevealed = true,
    this.surpriseRevealAtMs,
    this.surpriseTeaserTitle = '',
    this.updatedAtMs = 0,
  });

  final String albumId;
  final String title;
  final SpaceIsolationLayer layer;
  final AlbumCollabMode collabMode;
  final String curatorMemberId;
  final bool isSurpriseRevealed;
  final int? surpriseRevealAtMs;
  final String surpriseTeaserTitle;
  final int updatedAtMs;

  /// 是否仍处于未揭晓的惊喜盲盒筹备期（绝不可向伴侣泄露内容）。
  bool get isSealedSurprise =>
      (collabMode == AlbumCollabMode.surpriseBox ||
          layer == SpaceIsolationLayer.surpriseDraft) &&
      !isSurpriseRevealed;

  /// 某位成员是否允许对该相册执行删除、重排或改名等策展级操作。
  bool canMutateStructure(String memberId) {
    if (collabMode != AlbumCollabMode.curatorGuarded) return true;
    if (curatorMemberId.isEmpty) return true;
    return curatorMemberId == memberId;
  }

  SharedAlbumMeta copyWith({
    String? albumId,
    String? title,
    SpaceIsolationLayer? layer,
    AlbumCollabMode? collabMode,
    String? curatorMemberId,
    bool? isSurpriseRevealed,
    int? surpriseRevealAtMs,
    bool clearSurpriseRevealAtMs = false,
    String? surpriseTeaserTitle,
    int? updatedAtMs,
  }) {
    return SharedAlbumMeta(
      albumId: albumId ?? this.albumId,
      title: title ?? this.title,
      layer: layer ?? this.layer,
      collabMode: collabMode ?? this.collabMode,
      curatorMemberId: curatorMemberId ?? this.curatorMemberId,
      isSurpriseRevealed: isSurpriseRevealed ?? this.isSurpriseRevealed,
      surpriseRevealAtMs: clearSurpriseRevealAtMs
          ? null
          : (surpriseRevealAtMs ?? this.surpriseRevealAtMs),
      surpriseTeaserTitle: surpriseTeaserTitle ?? this.surpriseTeaserTitle,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'albumId': albumId,
    'title': title,
    'layer': layer.storageValue,
    'collabMode': collabMode.storageValue,
    'curatorMemberId': curatorMemberId,
    'isSurpriseRevealed': isSurpriseRevealed,
    'surpriseRevealAtMs': ?surpriseRevealAtMs,
    'surpriseTeaserTitle': surpriseTeaserTitle,
    'updatedAtMs': updatedAtMs,
  };

  factory SharedAlbumMeta.fromJson(Map<String, dynamic> json) {
    return SharedAlbumMeta(
      albumId: (json['albumId'] as String?)?.trim() ?? '',
      title: (json['title'] as String?) ?? '',
      layer: SpaceIsolationLayer.fromStorage(json['layer'] as String?),
      collabMode: AlbumCollabMode.fromStorage(json['collabMode'] as String?),
      curatorMemberId: (json['curatorMemberId'] as String?)?.trim() ?? '',
      isSurpriseRevealed: (json['isSurpriseRevealed'] as bool?) ?? true,
      surpriseRevealAtMs: _parseNullableInt(json['surpriseRevealAtMs']),
      surpriseTeaserTitle: (json['surpriseTeaserTitle'] as String?) ?? '',
      updatedAtMs: _parseInt(json['updatedAtMs']),
    );
  }
}

/// 伴侣单方面解除双人绑定后的结构化通知（持久化至本地，待用户阅读确认后消隐）。
@immutable
class PartnerUnboundNotice {
  const PartnerUnboundNotice({
    required this.spaceId,
    required this.spaceTitle,
    required this.initiatorMemberId,
    required this.initiatorDisplayName,
    required this.unboundAtMs,
    this.viaOfflineTombstone = false,
    this.acknowledged = false,
    this.keepCompleteLocalCopy = true,
    this.reason = '',
  });

  final String spaceId;
  final String spaceTitle;
  final String initiatorMemberId;
  final String initiatorDisplayName;
  final int unboundAtMs;

  /// 为 `true` 表示通过离线墓碑（如 `410 SPACE_UNBOUND` 或离线重连拉取）获知解绑。
  final bool viaOfflineTombstone;

  /// 用户是否已在 UI 确认阅知本解绑通知。
  final bool acknowledged;

  /// 本机完整保留原共管照片/悄悄话/留声/百事志副本。
  final bool keepCompleteLocalCopy;

  final String reason;

  PartnerUnboundNotice copyWith({
    String? spaceId,
    String? spaceTitle,
    String? initiatorMemberId,
    String? initiatorDisplayName,
    int? unboundAtMs,
    bool? viaOfflineTombstone,
    bool? acknowledged,
    bool? keepCompleteLocalCopy,
    String? reason,
  }) {
    return PartnerUnboundNotice(
      spaceId: spaceId ?? this.spaceId,
      spaceTitle: spaceTitle ?? this.spaceTitle,
      initiatorMemberId: initiatorMemberId ?? this.initiatorMemberId,
      initiatorDisplayName: initiatorDisplayName ?? this.initiatorDisplayName,
      unboundAtMs: unboundAtMs ?? this.unboundAtMs,
      viaOfflineTombstone: viaOfflineTombstone ?? this.viaOfflineTombstone,
      acknowledged: acknowledged ?? this.acknowledged,
      keepCompleteLocalCopy:
          keepCompleteLocalCopy ?? this.keepCompleteLocalCopy,
      reason: reason ?? this.reason,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'spaceId': spaceId,
    'spaceTitle': spaceTitle,
    'initiatorMemberId': initiatorMemberId,
    'initiatorDisplayName': initiatorDisplayName,
    'unboundAtMs': unboundAtMs,
    'viaOfflineTombstone': viaOfflineTombstone,
    'acknowledged': acknowledged,
    'keepCompleteLocalCopy': keepCompleteLocalCopy,
    'reason': reason,
  };

  factory PartnerUnboundNotice.fromJson(Map<String, dynamic> json) {
    return PartnerUnboundNotice(
      spaceId: (json['spaceId'] as String?)?.trim() ?? '',
      spaceTitle: (json['spaceTitle'] as String?)?.trim() ?? '',
      initiatorMemberId: (json['initiatorMemberId'] as String?)?.trim() ?? '',
      initiatorDisplayName:
          (json['initiatorDisplayName'] as String?)?.trim() ?? 'Ta',
      unboundAtMs: _parseInt(json['unboundAtMs']),
      viaOfflineTombstone: (json['viaOfflineTombstone'] as bool?) ?? false,
      acknowledged: (json['acknowledged'] as bool?) ?? false,
      keepCompleteLocalCopy: (json['keepCompleteLocalCopy'] as bool?) ?? true,
      reason: (json['reason'] as String?) ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is PartnerUnboundNotice &&
            other.spaceId == spaceId &&
            other.spaceTitle == spaceTitle &&
            other.initiatorMemberId == initiatorMemberId &&
            other.initiatorDisplayName == initiatorDisplayName &&
            other.unboundAtMs == unboundAtMs &&
            other.viaOfflineTombstone == viaOfflineTombstone &&
            other.acknowledged == acknowledged &&
            other.keepCompleteLocalCopy == keepCompleteLocalCopy &&
            other.reason == reason);
  }

  @override
  int get hashCode => Object.hash(
    spaceId,
    spaceTitle,
    initiatorMemberId,
    initiatorDisplayName,
    unboundAtMs,
    viaOfflineTombstone,
    acknowledged,
    keepCompleteLocalCopy,
    reason,
  );
}

/// 传输层上抛给 [CoupleSpaceStore] 的远端解绑信号（来自云端 WS 广播、LAN/Cloud `410 SPACE_UNBOUND` 墓碑或 WebDAV 墓碑）。
@immutable
class RemoteUnbindSignal {
  const RemoteUnbindSignal({
    required this.spaceId,
    required this.unboundAtMs,
    this.initiatorMemberId = '',
    this.initiatorDisplayName = '',
    this.viaOfflineTombstone = true,
    this.statusCode = 410,
    this.sourceTransport = SyncTransportKind.none,
    this.reason = '',
    this.verifiedCryptographically = false,
  });

  static const int httpStatusGone = 410;
  static const String errorCodeSpaceUnbound = 'SPACE_UNBOUND';

  final String spaceId;
  final String initiatorMemberId;
  final String initiatorDisplayName;
  final int unboundAtMs;
  final bool viaOfflineTombstone;
  final int statusCode;
  final SyncTransportKind sourceTransport;
  final String reason;

  /// 该解绑信号是否已通过加密签名/挑战-HMAC 验真；未验真的明文 410 严禁直接销毁主密钥或拆散空间。
  final bool verifiedCryptographically;

  RemoteUnbindSignal copyWith({
    String? spaceId,
    String? initiatorMemberId,
    String? initiatorDisplayName,
    int? unboundAtMs,
    bool? viaOfflineTombstone,
    int? statusCode,
    SyncTransportKind? sourceTransport,
    String? reason,
    bool? verifiedCryptographically,
  }) {
    return RemoteUnbindSignal(
      spaceId: spaceId ?? this.spaceId,
      initiatorMemberId: initiatorMemberId ?? this.initiatorMemberId,
      initiatorDisplayName: initiatorDisplayName ?? this.initiatorDisplayName,
      unboundAtMs: unboundAtMs ?? this.unboundAtMs,
      viaOfflineTombstone: viaOfflineTombstone ?? this.viaOfflineTombstone,
      statusCode: statusCode ?? this.statusCode,
      sourceTransport: sourceTransport ?? this.sourceTransport,
      reason: reason ?? this.reason,
      verifiedCryptographically:
          verifiedCryptographically ?? this.verifiedCryptographically,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'spaceId': spaceId,
    'initiatorMemberId': initiatorMemberId,
    'initiatorDisplayName': initiatorDisplayName,
    'unboundAtMs': unboundAtMs,
    'viaOfflineTombstone': viaOfflineTombstone,
    'statusCode': statusCode,
    'sourceTransport': sourceTransport.storageValue,
    'reason': reason,
    'verifiedCryptographically': verifiedCryptographically,
  };

  factory RemoteUnbindSignal.fromJson(Map<String, dynamic> json) {
    return RemoteUnbindSignal(
      spaceId: _parseString(json['spaceId']).trim(),
      initiatorMemberId: _parseString(json['initiatorMemberId']).trim(),
      initiatorDisplayName: _parseString(json['initiatorDisplayName']).trim(),
      unboundAtMs: _parseNonNegativeInt(json['unboundAtMs']),
      viaOfflineTombstone: _parseBool(
        json['viaOfflineTombstone'],
        fallback: true,
      ),
      statusCode: _parseInt(json['statusCode'], fallback: httpStatusGone),
      sourceTransport: SyncTransportKind.fromStorage(
        _parseNullableString(json['sourceTransport']),
      ),
      reason: _parseString(json['reason']),
      verifiedCryptographically: _parseBool(json['verifiedCryptographically']),
    );
  }
}

/// V11.2 双人空间 1v1 单偶制排他绑定锁（仅 `paired` 态非空，仅显式解绑可释放）。
@immutable
class ExclusiveBindingLock {
  const ExclusiveBindingLock({
    required this.lockedSpaceId,
    required this.lockedPartnerMemberId,
    this.lockedPartnerName = '',
    required this.lockedAtMs,
    this.lockVersion = 1,
  });

  final String lockedSpaceId;
  final String lockedPartnerMemberId;
  final String lockedPartnerName;
  final int lockedAtMs;
  final int lockVersion;

  ExclusiveBindingLock copyWith({
    String? lockedSpaceId,
    String? lockedPartnerMemberId,
    String? lockedPartnerName,
    int? lockedAtMs,
    int? lockVersion,
  }) {
    return ExclusiveBindingLock(
      lockedSpaceId: lockedSpaceId ?? this.lockedSpaceId,
      lockedPartnerMemberId:
          lockedPartnerMemberId ?? this.lockedPartnerMemberId,
      lockedPartnerName: lockedPartnerName ?? this.lockedPartnerName,
      lockedAtMs: lockedAtMs ?? this.lockedAtMs,
      lockVersion: lockVersion ?? this.lockVersion,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'lockedSpaceId': lockedSpaceId,
    'lockedPartnerMemberId': lockedPartnerMemberId,
    'lockedPartnerName': lockedPartnerName,
    'lockedAtMs': lockedAtMs,
    'lockVersion': lockVersion,
  };

  factory ExclusiveBindingLock.fromJson(Map<String, dynamic> json) {
    return ExclusiveBindingLock(
      lockedSpaceId: _parseString(json['lockedSpaceId']).trim(),
      lockedPartnerMemberId: _parseString(json['lockedPartnerMemberId']).trim(),
      lockedPartnerName: _parseString(json['lockedPartnerName']).trim(),
      lockedAtMs: _parseInt(json['lockedAtMs']),
      lockVersion: _parseInt(json['lockVersion'], fallback: 1),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExclusiveBindingLock &&
            other.lockedSpaceId == lockedSpaceId &&
            other.lockedPartnerMemberId == lockedPartnerMemberId &&
            other.lockedPartnerName == lockedPartnerName &&
            other.lockedAtMs == lockedAtMs &&
            other.lockVersion == lockVersion);
  }

  @override
  int get hashCode => Object.hash(
    lockedSpaceId,
    lockedPartnerMemberId,
    lockedPartnerName,
    lockedAtMs,
    lockVersion,
  );
}

/// V11.2 待配对邀请持久化元信息（用于冷启动恢复 Step 2 倒计时与超时自动回落 `solo`，绝不含明文主密钥）。
@immutable
class PendingPairingInviteMeta {
  const PendingPairingInviteMeta({
    required this.spaceId,
    required this.challengeHash,
    required this.createdAtMs,
    required this.expiresAtMs,
    this.spaceName = '',
    this.challengeCode = '',
    this.lanHost = '',
    this.lanPort = 0,
    this.candidateHosts = const <String>[],
    this.sealedPayloadForResume = '',
  });

  final String spaceId;
  final String spaceName;
  final String challengeHash;
  final String challengeCode;
  final int createdAtMs;
  final int expiresAtMs;
  final String lanHost;
  final int lanPort;
  final List<String> candidateHosts;
  final String sealedPayloadForResume;

  bool isExpiredAt(int nowMs) => nowMs >= expiresAtMs;

  int remainingMsAt(int nowMs) => expiresAtMs > nowMs ? expiresAtMs - nowMs : 0;

  PendingPairingInviteMeta copyWith({
    String? spaceId,
    String? spaceName,
    String? challengeHash,
    String? challengeCode,
    int? createdAtMs,
    int? expiresAtMs,
    String? lanHost,
    int? lanPort,
    List<String>? candidateHosts,
    String? sealedPayloadForResume,
  }) {
    return PendingPairingInviteMeta(
      spaceId: spaceId ?? this.spaceId,
      spaceName: spaceName ?? this.spaceName,
      challengeHash: challengeHash ?? this.challengeHash,
      challengeCode: challengeCode ?? this.challengeCode,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      expiresAtMs: expiresAtMs ?? this.expiresAtMs,
      lanHost: lanHost ?? this.lanHost,
      lanPort: lanPort ?? this.lanPort,
      candidateHosts: candidateHosts == null
          ? this.candidateHosts
          : List<String>.unmodifiable(candidateHosts),
      sealedPayloadForResume:
          sealedPayloadForResume ?? this.sealedPayloadForResume,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'spaceId': spaceId,
    'spaceName': spaceName,
    'challengeHash': challengeHash,
    'challengeCode': challengeCode,
    'createdAtMs': createdAtMs,
    'expiresAtMs': expiresAtMs,
    if (lanHost.trim().isNotEmpty) 'lanHost': lanHost.trim(),
    if (lanPort >= 1024) 'lanPort': lanPort,
    if (candidateHosts.isNotEmpty) 'candidateHosts': candidateHosts,
    if (sealedPayloadForResume.isNotEmpty)
      'sealedPayloadForResume': sealedPayloadForResume,
  };

  factory PendingPairingInviteMeta.fromJson(Map<String, dynamic> json) {
    final rawCandidates = json['candidateHosts'];
    final parsedCandidates = <String>[];
    if (rawCandidates is List) {
      for (final item in rawCandidates) {
        final s = _parseString(item).trim();
        if (s.isNotEmpty && !parsedCandidates.contains(s)) {
          parsedCandidates.add(s);
        }
      }
    }
    return PendingPairingInviteMeta(
      spaceId: _parseString(json['spaceId']).trim(),
      spaceName: _parseString(json['spaceName']).trim(),
      challengeHash: _parseString(json['challengeHash']).trim(),
      challengeCode: _parseString(json['challengeCode']).trim(),
      createdAtMs: _parseInt(json['createdAtMs']),
      expiresAtMs: _parseInt(json['expiresAtMs']),
      lanHost: _parseString(json['lanHost']).trim(),
      lanPort: _parseInt(json['lanPort']),
      candidateHosts: List<String>.unmodifiable(parsedCandidates),
      sealedPayloadForResume: _parseString(
        json['sealedPayloadForResume'],
      ).trim(),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is PendingPairingInviteMeta &&
            other.spaceId == spaceId &&
            other.spaceName == spaceName &&
            other.challengeHash == challengeHash &&
            other.challengeCode == challengeCode &&
            other.createdAtMs == createdAtMs &&
            other.expiresAtMs == expiresAtMs &&
            other.lanHost == lanHost &&
            other.lanPort == lanPort &&
            listEquals(other.candidateHosts, candidateHosts) &&
            other.sealedPayloadForResume == sealedPayloadForResume);
  }

  @override
  int get hashCode => Object.hash(
    spaceId,
    spaceName,
    challengeHash,
    challengeCode,
    createdAtMs,
    expiresAtMs,
    lanHost,
    lanPort,
    Object.hashAll(candidateHosts),
    sealedPayloadForResume,
  );
}

/// 顶层「双人记忆空间」模型：空间 -> 最多 2 位成员 -> 多台手机/平板设备。
///
/// 安全说明：本模型不持久化任何明文空间主密钥，仅保留 `spaceKeyId`、`spaceKeyVersion`
/// 与摘要指纹 `spaceKeyFingerprint`。
@immutable
class CoupleSpace {
  const CoupleSpace({
    required this.spaceId,
    this.spaceName = '我们的记忆空间',
    this.createdAtMs = 0,
    this.members = const <CoupleMember>[],
    this.pairingState = CouplePairingState.solo,
    this.spaceKeyId = '',
    this.spaceKeyVersion = 1,
    this.spaceKeyFingerprint = '',
    this.safetyEmblems = const <SafetySealEmblem>[],
    this.safetyVerified = false,
    this.safetyVerificationScope = SafetyVerificationScope.unverified,
    this.safetyVerificationKeyVersion = 0,
    this.safetyVerificationCommitmentHex,
    this.syncStatus = CoupleSyncStatus.soloOffline,
    this.bandwidthPolicy = SyncBandwidthPolicy.fastSaver,
    this.transportKind = SyncTransportKind.none,
    this.albumMetas = const <String, SharedAlbumMeta>{},
    this.unboundAtMs,
    this.partnerUnboundNotice,
    this.exclusiveBindingLock,
    this.pendingInviteMeta,
  }) : assert(members.length <= maxMembers, '双人空间最多仅允许 2 位成员');

  static const int maxMembers = 2;

  final String spaceId;
  final String spaceName;
  final int createdAtMs;
  final List<CoupleMember> members;
  final CouplePairingState pairingState;
  final String spaceKeyId;
  final int spaceKeyVersion;
  final String spaceKeyFingerprint;
  final List<SafetySealEmblem> safetyEmblems;
  final bool safetyVerified;
  final SafetyVerificationScope safetyVerificationScope;
  final int safetyVerificationKeyVersion;
  final String? safetyVerificationCommitmentHex;
  final CoupleSyncStatus syncStatus;
  final SyncBandwidthPolicy bandwidthPolicy;
  final SyncTransportKind transportKind;
  final Map<String, SharedAlbumMeta> albumMetas;
  final int? unboundAtMs;
  final PartnerUnboundNotice? partnerUnboundNotice;
  final ExclusiveBindingLock? exclusiveBindingLock;
  final PendingPairingInviteMeta? pendingInviteMeta;

  bool get isPaired => pairingState == CouplePairingState.paired;
  bool get isSoloOffline =>
      !isPaired || syncStatus == CoupleSyncStatus.soloOffline;
  bool get canAddPartner => members.length < maxMembers && partner == null;

  CoupleMember? get me {
    for (final m in members) {
      if (m.role == CoupleMemberRole.me) return m;
    }
    return null;
  }

  CoupleMember? get partner {
    for (final m in members) {
      if (m.role == CoupleMemberRole.partner) return m;
    }
    return null;
  }

  List<SyncDevice> get allDevices {
    final result = <SyncDevice>[];
    for (final m in members) {
      result.addAll(m.devices);
    }
    return List<SyncDevice>.unmodifiable(result);
  }

  int get deviceCount {
    var count = 0;
    for (final m in members) {
      count += m.devices.length;
    }
    return count;
  }

  CoupleMember? findMember(String memberId) {
    for (final m in members) {
      if (m.memberId == memberId) return m;
    }
    return null;
  }

  CoupleSpace copyWith({
    String? spaceId,
    String? spaceName,
    int? createdAtMs,
    List<CoupleMember>? members,
    CouplePairingState? pairingState,
    String? spaceKeyId,
    int? spaceKeyVersion,
    String? spaceKeyFingerprint,
    List<SafetySealEmblem>? safetyEmblems,
    bool? safetyVerified,
    SafetyVerificationScope? safetyVerificationScope,
    int? safetyVerificationKeyVersion,
    String? safetyVerificationCommitmentHex,
    bool clearSafetyVerificationCommitmentHex = false,
    CoupleSyncStatus? syncStatus,
    SyncBandwidthPolicy? bandwidthPolicy,
    SyncTransportKind? transportKind,
    Map<String, SharedAlbumMeta>? albumMetas,
    int? unboundAtMs,
    bool clearUnboundAtMs = false,
    PartnerUnboundNotice? partnerUnboundNotice,
    bool clearPartnerUnboundNotice = false,
    ExclusiveBindingLock? exclusiveBindingLock,
    bool clearExclusiveBindingLock = false,
    PendingPairingInviteMeta? pendingInviteMeta,
    bool clearPendingInviteMeta = false,
  }) {
    final nextMembers = members == null
        ? this.members
        : List<CoupleMember>.unmodifiable(members);
    if (nextMembers.length > maxMembers) {
      throw StateError('双人空间最多仅允许 $maxMembers 位成员');
    }
    return CoupleSpace(
      spaceId: spaceId ?? this.spaceId,
      spaceName: spaceName ?? this.spaceName,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      members: nextMembers,
      pairingState: pairingState ?? this.pairingState,
      spaceKeyId: spaceKeyId ?? this.spaceKeyId,
      spaceKeyVersion: spaceKeyVersion ?? this.spaceKeyVersion,
      spaceKeyFingerprint: spaceKeyFingerprint ?? this.spaceKeyFingerprint,
      safetyEmblems: safetyEmblems == null
          ? this.safetyEmblems
          : List<SafetySealEmblem>.unmodifiable(safetyEmblems),
      safetyVerified: safetyVerified ?? this.safetyVerified,
      safetyVerificationScope:
          safetyVerificationScope ?? this.safetyVerificationScope,
      safetyVerificationKeyVersion:
          safetyVerificationKeyVersion ?? this.safetyVerificationKeyVersion,
      safetyVerificationCommitmentHex: clearSafetyVerificationCommitmentHex
          ? null
          : (safetyVerificationCommitmentHex ??
                this.safetyVerificationCommitmentHex),
      syncStatus: syncStatus ?? this.syncStatus,
      bandwidthPolicy: bandwidthPolicy ?? this.bandwidthPolicy,
      transportKind: transportKind ?? this.transportKind,
      albumMetas: albumMetas == null
          ? this.albumMetas
          : Map<String, SharedAlbumMeta>.unmodifiable(albumMetas),
      unboundAtMs: clearUnboundAtMs ? null : (unboundAtMs ?? this.unboundAtMs),
      partnerUnboundNotice: clearPartnerUnboundNotice
          ? null
          : (partnerUnboundNotice ?? this.partnerUnboundNotice),
      exclusiveBindingLock: clearExclusiveBindingLock
          ? null
          : (exclusiveBindingLock ?? this.exclusiveBindingLock),
      pendingInviteMeta: clearPendingInviteMeta
          ? null
          : (pendingInviteMeta ?? this.pendingInviteMeta),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'spaceId': spaceId,
    'spaceName': spaceName,
    'createdAtMs': createdAtMs,
    'members': members.map((m) => m.toJson()).toList(growable: false),
    'pairingState': pairingState.storageValue,
    'spaceKeyId': spaceKeyId,
    'spaceKeyVersion': spaceKeyVersion,
    'spaceKeyFingerprint': spaceKeyFingerprint,
    'safetyEmblems': safetyEmblems
        .map((e) => e.toJson())
        .toList(growable: false),
    'safetyVerified': safetyVerified,
    'safetyVerificationScope': safetyVerificationScope.storageValue,
    'safetyVerificationKeyVersion': safetyVerificationKeyVersion,
    'safetyVerificationCommitmentHex': ?safetyVerificationCommitmentHex,
    'syncStatus': syncStatus.storageValue,
    'bandwidthPolicy': bandwidthPolicy.storageValue,
    'transportKind': transportKind.storageValue,
    'albumMetas': albumMetas.map(
      (key, value) => MapEntry<String, dynamic>(key, value.toJson()),
    ),
    'unboundAtMs': ?unboundAtMs,
    if (partnerUnboundNotice != null)
      'partnerUnboundNotice': partnerUnboundNotice!.toJson(),
    if (exclusiveBindingLock != null)
      'exclusiveBindingLock': exclusiveBindingLock!.toJson(),
    if (pendingInviteMeta != null)
      'pendingInviteMeta': pendingInviteMeta!.toJson(),
  };

  factory CoupleSpace.fromJson(Map<String, dynamic> json) {
    final rawMembers = json['members'];
    final members = <CoupleMember>[];
    final seenMemberIds = <String>{};
    final seenRoles = <CoupleMemberRole>{};
    if (rawMembers is List) {
      for (final item in rawMembers) {
        if (item is Map && members.length < maxMembers) {
          final parsed = CoupleMember.fromJson(Map<String, dynamic>.from(item));
          if (parsed.memberId.isEmpty) continue;
          if (!seenMemberIds.add(parsed.memberId)) continue;
          if (!seenRoles.add(parsed.role)) continue;
          members.add(parsed);
        }
      }
    }
    final rawEmblems = json['safetyEmblems'];
    final emblems = <SafetySealEmblem>[];
    if (rawEmblems is List) {
      for (final item in rawEmblems) {
        if (item is Map) {
          emblems.add(
            SafetySealEmblem.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    final rawAlbumMetas = json['albumMetas'];
    final albumMetas = <String, SharedAlbumMeta>{};
    if (rawAlbumMetas is Map) {
      for (final entry in rawAlbumMetas.entries) {
        if (entry.value is Map) {
          final meta = SharedAlbumMeta.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
          final key = entry.key.toString();
          albumMetas[key] = meta.albumId.isEmpty
              ? meta.copyWith(albumId: key)
              : meta;
        }
      }
    }
    final parsedKeyVersion = _parseInt(json['spaceKeyVersion'], fallback: 1);
    final parsedSafetyVerified = _parseBool(json['safetyVerified']);
    final rawSafetyScope = _parseNullableString(json['safetyVerificationScope']);
    final SafetyVerificationScope parsedSafetyScope;
    if (rawSafetyScope != null && rawSafetyScope.trim().isNotEmpty) {
      final decodedScope = SafetyVerificationScope.fromStorage(rawSafetyScope);
      parsedSafetyScope = parsedSafetyVerified
          ? (decodedScope == SafetyVerificationScope.unverified
                ? SafetyVerificationScope.identityOnlyV1
                : decodedScope)
          : SafetyVerificationScope.unverified;
    } else if (parsedSafetyVerified) {
      // 旧快照缺失 safetyVerificationScope 时保守降落为 identityOnlyV1，绝不静默升格为 V2。
      parsedSafetyScope = SafetyVerificationScope.identityOnlyV1;
    } else {
      parsedSafetyScope = SafetyVerificationScope.unverified;
    }
    final parsedSafetyKeyVersion =
        parsedSafetyScope == SafetyVerificationScope.unverified
        ? 0
        : _parseNonNegativeInt(json['safetyVerificationKeyVersion']);
    final rawSafetyCommitment = _parseNullableString(
      json['safetyVerificationCommitmentHex'],
    )?.trim().toLowerCase();
    final parsedSafetyCommitment =
        parsedSafetyScope == SafetyVerificationScope.unverified ||
            rawSafetyCommitment == null ||
            rawSafetyCommitment.isEmpty
        ? null
        : rawSafetyCommitment;
    return CoupleSpace(
      spaceId: _parseString(json['spaceId']).trim(),
      spaceName: _parseString(json['spaceName'], fallback: '我们的记忆空间').trim(),
      createdAtMs: _parseNonNegativeInt(json['createdAtMs']),
      members: List<CoupleMember>.unmodifiable(members),
      pairingState: CouplePairingState.fromStorage(
        _parseNullableString(json['pairingState']),
      ),
      spaceKeyId: _parseString(json['spaceKeyId']).trim(),
      spaceKeyVersion: parsedKeyVersion < 1 ? 1 : parsedKeyVersion,
      spaceKeyFingerprint: _parseString(json['spaceKeyFingerprint']).trim(),
      safetyEmblems: List<SafetySealEmblem>.unmodifiable(emblems),
      safetyVerified: parsedSafetyVerified,
      safetyVerificationScope: parsedSafetyScope,
      safetyVerificationKeyVersion: parsedSafetyKeyVersion,
      safetyVerificationCommitmentHex: parsedSafetyCommitment,
      syncStatus: CoupleSyncStatus.fromStorage(
        _parseNullableString(json['syncStatus']),
      ),
      bandwidthPolicy: SyncBandwidthPolicy.fromStorage(
        _parseNullableString(json['bandwidthPolicy']),
      ),
      transportKind: SyncTransportKind.fromStorage(
        _parseNullableString(json['transportKind']),
      ),
      albumMetas: Map<String, SharedAlbumMeta>.unmodifiable(albumMetas),
      unboundAtMs: _parseNullableInt(json['unboundAtMs']),
      partnerUnboundNotice: json['partnerUnboundNotice'] is Map
          ? PartnerUnboundNotice.fromJson(
              Map<String, dynamic>.from(json['partnerUnboundNotice'] as Map),
            )
          : null,
      exclusiveBindingLock: json['exclusiveBindingLock'] is Map
          ? ExclusiveBindingLock.fromJson(
              Map<String, dynamic>.from(json['exclusiveBindingLock'] as Map),
            )
          : null,
      pendingInviteMeta: json['pendingInviteMeta'] is Map
          ? PendingPairingInviteMeta.fromJson(
              Map<String, dynamic>.from(json['pendingInviteMeta'] as Map),
            )
          : null,
    );
  }
}

/// 30 天共同回收站条目与挚爱保护元数据。
@immutable
class SharedTrashEntry {
  const SharedTrashEntry({
    required this.photoId,
    required this.albumId,
    required this.deletedByMemberId,
    required this.deletedAtMs,
    required this.expiresAtMs,
    this.wasMutualFavorite = false,
    this.reason = '',
    this.restoredAtMs,
    this.restoredByMemberId,
  });

  static const int retentionDays = 30;
  static const int retentionMs = retentionDays * 24 * 60 * 60 * 1000;

  final String photoId;
  final String albumId;
  final String deletedByMemberId;
  final int deletedAtMs;
  final int expiresAtMs;
  final bool wasMutualFavorite;
  final String reason;
  final int? restoredAtMs;
  final String? restoredByMemberId;

  bool get isRestored => restoredAtMs != null;

  bool isExpiredAt(int nowMs) => !isRestored && nowMs >= expiresAtMs;

  int remainingDaysAt(int nowMs) {
    final diff = expiresAtMs - nowMs;
    if (diff <= 0) return 0;
    const dayMs = 24 * 60 * 60 * 1000;
    return (diff + dayMs - 1) ~/ dayMs;
  }

  SharedTrashEntry copyWith({
    String? photoId,
    String? albumId,
    String? deletedByMemberId,
    int? deletedAtMs,
    int? expiresAtMs,
    bool? wasMutualFavorite,
    String? reason,
    int? restoredAtMs,
    bool clearRestored = false,
    String? restoredByMemberId,
  }) {
    return SharedTrashEntry(
      photoId: photoId ?? this.photoId,
      albumId: albumId ?? this.albumId,
      deletedByMemberId: deletedByMemberId ?? this.deletedByMemberId,
      deletedAtMs: deletedAtMs ?? this.deletedAtMs,
      expiresAtMs: expiresAtMs ?? this.expiresAtMs,
      wasMutualFavorite: wasMutualFavorite ?? this.wasMutualFavorite,
      reason: reason ?? this.reason,
      restoredAtMs: clearRestored ? null : (restoredAtMs ?? this.restoredAtMs),
      restoredByMemberId: clearRestored
          ? null
          : (restoredByMemberId ?? this.restoredByMemberId),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'photoId': photoId,
    'albumId': albumId,
    'deletedByMemberId': deletedByMemberId,
    'deletedAtMs': deletedAtMs,
    'expiresAtMs': expiresAtMs,
    'wasMutualFavorite': wasMutualFavorite,
    'reason': reason,
    'restoredAtMs': ?restoredAtMs,
    'restoredByMemberId': ?restoredByMemberId,
  };

  factory SharedTrashEntry.fromJson(Map<String, dynamic> json) {
    final deletedAt = _parseInt(json['deletedAtMs']);
    return SharedTrashEntry(
      photoId: (json['photoId'] as String?)?.trim() ?? '',
      albumId: (json['albumId'] as String?)?.trim() ?? '',
      deletedByMemberId: (json['deletedByMemberId'] as String?)?.trim() ?? '',
      deletedAtMs: deletedAt,
      expiresAtMs: _parseInt(
        json['expiresAtMs'],
        fallback: deletedAt + retentionMs,
      ),
      wasMutualFavorite: (json['wasMutualFavorite'] as bool?) ?? false,
      reason: (json['reason'] as String?) ?? '',
      restoredAtMs: _parseNullableInt(json['restoredAtMs']),
      restoredByMemberId: (json['restoredByMemberId'] as String?)?.trim(),
    );
  }
}

/// 删除前防误删保护锁裁决结果。
enum DeleteGuardDecision {
  allowedSoftTrash('allowed_soft_trash'),
  blockedByMutualFavoriteLock('blocked_by_mutual_favorite_lock'),
  blockedByPartnerLikeLock('blocked_by_partner_like_lock'),
  blockedByCuratorGuard('blocked_by_curator_guard');

  const DeleteGuardDecision(this.storageValue);
  final String storageValue;

  bool get isAllowed => this == DeleteGuardDecision.allowedSoftTrash;
  bool get suggestsHideForMeOnly =>
      this == DeleteGuardDecision.blockedByMutualFavoriteLock ||
      this == DeleteGuardDecision.blockedByPartnerLikeLock;
}

/// 照片字段级 LWW 保留的 1 步可撤回前值快照。
@immutable
class FieldUndoSnapshot {
  const FieldUndoSnapshot({
    required this.fieldName,
    required this.previousValue,
    required this.previousHlcRaw,
    required this.currentValue,
    required this.currentHlcRaw,
    required this.updatedByMemberId,
    required this.updatedAtMs,
  });

  final String fieldName;
  final Object? previousValue;
  final String previousHlcRaw;
  final Object? currentValue;
  final String currentHlcRaw;
  final String updatedByMemberId;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'fieldName': fieldName,
    'previousValue': previousValue,
    'previousHlcRaw': previousHlcRaw,
    'currentValue': currentValue,
    'currentHlcRaw': currentHlcRaw,
    'updatedByMemberId': updatedByMemberId,
    'updatedAtMs': updatedAtMs,
  };

  factory FieldUndoSnapshot.fromJson(Map<String, dynamic> json) {
    return FieldUndoSnapshot(
      fieldName: (json['fieldName'] as String?)?.trim() ?? '',
      previousValue: json['previousValue'],
      previousHlcRaw: (json['previousHlcRaw'] as String?) ?? '',
      currentValue: json['currentValue'],
      currentHlcRaw: (json['currentHlcRaw'] as String?) ?? '',
      updatedByMemberId: (json['updatedByMemberId'] as String?)?.trim() ?? '',
      updatedAtMs: _parseInt(json['updatedAtMs']),
    );
  }
}

/// 双人编年合册中的同步照片记录（支持 `sha256` 去重、三态双心、仅我隐藏与 FractionalIndex 排序）。
@immutable
class SyncPhotoRecord {
  const SyncPhotoRecord({
    required this.photoId,
    required this.albumId,
    this.sha256 = '',
    this.caption = '',
    this.location = '',
    this.dateLabel = '',
    this.timeLabel = '',
    this.weatherTag = '',
    this.orderKey = 'V',
    this.takenAtMs = 0,
    this.createdAtMs = 0,
    this.addedByMemberId = '',
    this.layer = SpaceIsolationLayer.shared,
    this.thumbBlobHash = '',
    this.originalBlobHash = '',
    this.fileSizeBytes = 0,
    this.likedByMemberIds = const <String>{},
    this.hiddenByMemberIds = const <String>{},
    this.aliasPhotoIds = const <String>{},
    this.isTrashed = false,
  });

  final String photoId;
  final String albumId;
  final String sha256;
  final String caption;
  final String location;
  final String dateLabel;
  final String timeLabel;
  final String weatherTag;
  final String orderKey;
  final int takenAtMs;
  final int createdAtMs;
  final String addedByMemberId;
  final SpaceIsolationLayer layer;
  final String thumbBlobHash;
  final String originalBlobHash;
  final int fileSizeBytes;
  final Set<String> likedByMemberIds;
  final Set<String> hiddenByMemberIds;
  final Set<String> aliasPhotoIds;
  final bool isTrashed;

  static final RegExp _clockTimePattern = RegExp(
    r'^(?:[01][0-9]|2[0-3]):[0-5][0-9]$',
  );

  static String normalizeTimeLabel(Object? raw) {
    final value = raw is String ? raw.trim() : '';
    return _clockTimePattern.hasMatch(value) ? value : '';
  }

  /// 解析当前成员视角下的三态双心状态。
  DualHeartState dualHeartStateFor({
    required String myMemberId,
    String? partnerMemberId,
  }) {
    final mine = likedByMemberIds.contains(myMemberId);
    final partner = partnerMemberId != null && partnerMemberId.isNotEmpty
        ? likedByMemberIds.contains(partnerMemberId)
        : likedByMemberIds.any((id) => id != myMemberId);
    if (mine && partner) return DualHeartState.mutual;
    if (mine) return DualHeartState.mineOnly;
    if (partner) return DualHeartState.partnerOnly;
    return DualHeartState.none;
  }

  /// 是否已形成双人金色挚爱（至少 2 位不同成员点赞）。
  bool get isMutualFavorite => likedByMemberIds.length >= 2;

  /// 该照片对指定成员是否可见（受回收站与「仅在我这里隐藏」共同决定）。
  bool isVisibleTo(String memberId) {
    if (isTrashed) return false;
    return !hiddenByMemberIds.contains(memberId);
  }

  SyncPhotoRecord copyWith({
    String? photoId,
    String? albumId,
    String? sha256,
    String? caption,
    String? location,
    String? dateLabel,
    String? timeLabel,
    String? weatherTag,
    String? orderKey,
    int? takenAtMs,
    int? createdAtMs,
    String? addedByMemberId,
    SpaceIsolationLayer? layer,
    String? thumbBlobHash,
    String? originalBlobHash,
    int? fileSizeBytes,
    Set<String>? likedByMemberIds,
    Set<String>? hiddenByMemberIds,
    Set<String>? aliasPhotoIds,
    bool? isTrashed,
  }) {
    return SyncPhotoRecord(
      photoId: photoId ?? this.photoId,
      albumId: albumId ?? this.albumId,
      sha256: sha256 ?? this.sha256,
      caption: caption ?? this.caption,
      location: location ?? this.location,
      dateLabel: dateLabel ?? this.dateLabel,
      timeLabel: timeLabel ?? this.timeLabel,
      weatherTag: weatherTag ?? this.weatherTag,
      orderKey: orderKey ?? this.orderKey,
      takenAtMs: takenAtMs ?? this.takenAtMs,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      addedByMemberId: addedByMemberId ?? this.addedByMemberId,
      layer: layer ?? this.layer,
      thumbBlobHash: thumbBlobHash ?? this.thumbBlobHash,
      originalBlobHash: originalBlobHash ?? this.originalBlobHash,
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
      likedByMemberIds: likedByMemberIds == null
          ? this.likedByMemberIds
          : Set<String>.unmodifiable(likedByMemberIds),
      hiddenByMemberIds: hiddenByMemberIds == null
          ? this.hiddenByMemberIds
          : Set<String>.unmodifiable(hiddenByMemberIds),
      aliasPhotoIds: aliasPhotoIds == null
          ? this.aliasPhotoIds
          : Set<String>.unmodifiable(aliasPhotoIds),
      isTrashed: isTrashed ?? this.isTrashed,
    );
  }

  Map<String, dynamic> toJson() {
    final sortedLikes = likedByMemberIds.toList()..sort();
    final sortedHidden = hiddenByMemberIds.toList()..sort();
    final sortedAliases = aliasPhotoIds.toList()..sort();
    return <String, dynamic>{
      'photoId': photoId,
      'albumId': albumId,
      'sha256': sha256,
      'caption': caption,
      'location': location,
      'dateLabel': dateLabel,
      if (timeLabel.isNotEmpty) 'timeLabel': timeLabel,
      'weatherTag': weatherTag,
      'orderKey': orderKey,
      'takenAtMs': takenAtMs,
      'createdAtMs': createdAtMs,
      'addedByMemberId': addedByMemberId,
      'layer': layer.storageValue,
      'thumbBlobHash': thumbBlobHash,
      'originalBlobHash': originalBlobHash,
      'fileSizeBytes': fileSizeBytes,
      'likedByMemberIds': sortedLikes,
      'hiddenByMemberIds': sortedHidden,
      'aliasPhotoIds': sortedAliases,
      'isTrashed': isTrashed,
    };
  }

  factory SyncPhotoRecord.fromJson(Map<String, dynamic> json) {
    return SyncPhotoRecord(
      photoId: (json['photoId'] as String?)?.trim() ?? '',
      albumId: (json['albumId'] as String?)?.trim() ?? '',
      sha256: (json['sha256'] as String?)?.trim() ?? '',
      caption: (json['caption'] as String?) ?? '',
      location: (json['location'] as String?) ?? '',
      dateLabel: (json['dateLabel'] as String?) ?? '',
      timeLabel: normalizeTimeLabel(json['timeLabel']),
      weatherTag: (json['weatherTag'] as String?) ?? '',
      orderKey: (json['orderKey'] as String?)?.trim().isNotEmpty == true
          ? (json['orderKey'] as String).trim()
          : 'V',
      takenAtMs: _parseInt(json['takenAtMs']),
      createdAtMs: _parseInt(json['createdAtMs']),
      addedByMemberId: (json['addedByMemberId'] as String?)?.trim() ?? '',
      layer: SpaceIsolationLayer.fromStorage(json['layer'] as String?),
      thumbBlobHash: (json['thumbBlobHash'] as String?)?.trim() ?? '',
      originalBlobHash: (json['originalBlobHash'] as String?)?.trim() ?? '',
      fileSizeBytes: _parseInt(json['fileSizeBytes']),
      likedByMemberIds: _parseStringSet(json['likedByMemberIds']),
      hiddenByMemberIds: _parseStringSet(json['hiddenByMemberIds']),
      aliasPhotoIds: _parseStringSet(json['aliasPhotoIds']),
      isTrashed: (json['isTrashed'] as bool?) ?? false,
    );
  }
}

/// 不可变 Append-Only 双人明信片交换日记与语音留声连播条目（带温柔已阅/已听回执与莫兰迪选字高亮）。
@immutable
class ExchangeDiaryEntry {
  static const int maxWidgetNoteLength = 15;

  static List<ExchangeDiaryEntry> parseHistory(Object? raw) {
    if (raw is! List) return const <ExchangeDiaryEntry>[];
    final entries = <String, ExchangeDiaryEntry>{};
    for (final item in raw.whereType<Map<String, dynamic>>()) {
      final entry = ExchangeDiaryEntry.fromJson(item);
      if (entry.photoId.isNotEmpty && entry.entryId.isNotEmpty) {
        entries[entry.entryId] = entry;
      }
    }
    return List<ExchangeDiaryEntry>.unmodifiable(entries.values);
  }

  const ExchangeDiaryEntry({
    required this.entryId,
    required this.photoId,
    required this.authorMemberId,
    required this.createdAtMs,
    this.authorDeviceId = '',
    this.text = '',
    this.widgetDelivery = false,
    this.voiceBlobHash = '',
    this.voiceCipherSha256 = '',
    this.voiceDurationMs = 0,
    this.waveformBars = const <double>[],
    this.readReceipts = const <String, int>{},
    this.listenedReceipts = const <String, int>{},
    this.highlights = const <TextHighlightSpan>[],
    this.highlightsUpdatedAtMs = 0,
    this.highlightsHlcRaw = '',
  });

  final String entryId;
  final String photoId;
  final String authorMemberId;
  final String authorDeviceId;
  final int createdAtMs;
  final String text;
  final bool widgetDelivery;
  final String voiceBlobHash;

  /// Cloud CAS 模式下加密语音密文 SHA-256（兼容老数据默认空串）。
  final String voiceCipherSha256;
  final int voiceDurationMs;
  final List<double> waveformBars;

  /// `memberId -> readAtMs`（温柔已阅微印）。
  final Map<String, int> readReceipts;

  /// `memberId -> listenedAtMs`（语音留声已听微印）。
  final Map<String, int> listenedReceipts;

  /// V11.3 莫兰迪选字高亮区间（兼容老数据默认空列表）。
  final List<TextHighlightSpan> highlights;

  /// 高亮最后一次更新毫秒时间戳（默认 0）。
  final int highlightsUpdatedAtMs;

  /// 高亮最新获胜 HLC 序列化串（供缺时钟恢复场景严格保持全序交换律，兼容老数据默认空串）。
  final String highlightsHlcRaw;

  bool get hasVoiceNote => voiceBlobHash.isNotEmpty && voiceDurationMs > 0;

  bool isReadBy(String memberId) => readReceipts.containsKey(memberId);
  bool isListenedBy(String memberId) => listenedReceipts.containsKey(memberId);

  ExchangeDiaryEntry copyWith({
    String? voiceCipherSha256,
    Map<String, int>? readReceipts,
    Map<String, int>? listenedReceipts,
    List<TextHighlightSpan>? highlights,
    int? highlightsUpdatedAtMs,
    String? highlightsHlcRaw,
  }) {
    return ExchangeDiaryEntry(
      entryId: entryId,
      photoId: photoId,
      authorMemberId: authorMemberId,
      authorDeviceId: authorDeviceId,
      createdAtMs: createdAtMs,
      text: text,
      widgetDelivery: widgetDelivery,
      voiceBlobHash: voiceBlobHash,
      voiceCipherSha256: voiceCipherSha256 ?? this.voiceCipherSha256,
      voiceDurationMs: voiceDurationMs,
      waveformBars: waveformBars,
      readReceipts: readReceipts == null
          ? this.readReceipts
          : Map<String, int>.unmodifiable(readReceipts),
      listenedReceipts: listenedReceipts == null
          ? this.listenedReceipts
          : Map<String, int>.unmodifiable(listenedReceipts),
      highlights: highlights == null
          ? this.highlights
          : TextHighlightSpan.normalizeForText(highlights, text),
      highlightsUpdatedAtMs:
          highlightsUpdatedAtMs ?? this.highlightsUpdatedAtMs,
      highlightsHlcRaw: highlightsHlcRaw ?? this.highlightsHlcRaw,
    );
  }

  Map<String, dynamic> toJson() {
    final sortedReads = <String, int>{
      for (final k in (readReceipts.keys.toList()..sort())) k: readReceipts[k]!,
    };
    final sortedListened = <String, int>{
      for (final k in (listenedReceipts.keys.toList()..sort()))
        k: listenedReceipts[k]!,
    };
    return <String, dynamic>{
      'entryId': entryId,
      'photoId': photoId,
      'authorMemberId': authorMemberId,
      'authorDeviceId': authorDeviceId,
      'createdAtMs': createdAtMs,
      'text': text,
      if (widgetDelivery) 'widgetDelivery': true,
      'voiceBlobHash': voiceBlobHash,
      if (voiceCipherSha256.trim().isNotEmpty)
        'voiceCipherSha256': voiceCipherSha256.trim().toLowerCase(),
      'voiceDurationMs': voiceDurationMs,
      'waveformBars': List<double>.from(waveformBars),
      'readReceipts': sortedReads,
      'listenedReceipts': sortedListened,
      if (highlights.isNotEmpty)
        'highlights': highlights
            .map((h) => h.toJson())
            .toList(growable: false),
      if (highlightsUpdatedAtMs > 0)
        'highlightsUpdatedAtMs': highlightsUpdatedAtMs,
      if (highlightsHlcRaw.trim().isNotEmpty)
        'highlightsHlcRaw': highlightsHlcRaw.trim(),
    };
  }

  factory ExchangeDiaryEntry.fromJson(Map<String, dynamic> json) {
    final rawBars = json['waveformBars'];
    final bars = <double>[];
    if (rawBars is List) {
      for (final item in rawBars) {
        if (item is num && item.isFinite) {
          bars.add(item.toDouble().clamp(0.0, 1.0));
        }
      }
    }
    final parsedText = _parseString(json['text']);
    return ExchangeDiaryEntry(
      entryId: _parseString(json['entryId']).trim(),
      photoId: _parseString(json['photoId']).trim(),
      authorMemberId: _parseString(json['authorMemberId']).trim(),
      authorDeviceId: _parseString(json['authorDeviceId']).trim(),
      createdAtMs: _parseNonNegativeInt(json['createdAtMs']),
      text: parsedText,
      widgetDelivery: json['widgetDelivery'] == true &&
          parsedText == SyncTextSanitizer.sanitizeSingleLine(
            parsedText,
            maxGraphemes: maxWidgetNoteLength,
          ),
      voiceBlobHash: _parseString(json['voiceBlobHash']).trim(),
      voiceCipherSha256: _parseString(
        json['voiceCipherSha256'],
      ).trim().toLowerCase(),
      voiceDurationMs: _parseNonNegativeInt(json['voiceDurationMs']),
      waveformBars: List<double>.unmodifiable(bars),
      readReceipts: _parseStringIntMap(json['readReceipts']),
      listenedReceipts: _parseStringIntMap(json['listenedReceipts']),
      highlights: TextHighlightSpan.parseList(
        json['highlights'],
        text: parsedText,
      ),
      highlightsUpdatedAtMs: _parseNonNegativeInt(
        json['highlightsUpdatedAtMs'],
      ),
      highlightsHlcRaw: _parseString(json['highlightsHlcRaw']).trim(),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ExchangeDiaryEntry &&
            other.entryId == entryId &&
            other.photoId == photoId &&
            other.authorMemberId == authorMemberId &&
            other.authorDeviceId == authorDeviceId &&
            other.createdAtMs == createdAtMs &&
            other.text == text &&
            other.widgetDelivery == widgetDelivery &&
            other.voiceBlobHash == voiceBlobHash &&
            other.voiceCipherSha256 == voiceCipherSha256 &&
            other.voiceDurationMs == voiceDurationMs &&
            listEquals(other.waveformBars, waveformBars) &&
            mapEquals(other.readReceipts, readReceipts) &&
            mapEquals(other.listenedReceipts, listenedReceipts) &&
            listEquals(other.highlights, highlights) &&
            other.highlightsUpdatedAtMs == highlightsUpdatedAtMs &&
            other.highlightsHlcRaw == highlightsHlcRaw);
  }

  @override
  int get hashCode => Object.hash(
    entryId,
    photoId,
    authorMemberId,
    authorDeviceId,
    createdAtMs,
    text,
    widgetDelivery,
    voiceBlobHash,
    voiceCipherSha256,
    voiceDurationMs,
    Object.hashAll(waveformBars),
    Object.hashAllUnordered(
      readReceipts.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAllUnordered(
      listenedReceipts.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAll(highlights),
    highlightsUpdatedAtMs,
    highlightsHlcRaw,
  );
}

/// 照片角落归一化微光批注（Pin Note），坐标归一化至 `[0.0, 1.0]` 以适配手机与平板不同屏幕比例。
@immutable
class PhotoPinNote {
  const PhotoPinNote({
    required this.noteId,
    required this.photoId,
    required this.authorMemberId,
    required this.normalizedX,
    required this.normalizedY,
    required this.text,
    required this.createdAtMs,
    this.updatedAtMs = 0,
    this.colorTag = 'warm_gold',
    this.isDeleted = false,
    this.readByMemberIds = const <String>{},
  });

  static const int maxTextLength = 20;

  static String sanitizeText(String raw) => SyncTextSanitizer.sanitizeSingleLine(
    raw,
    maxGraphemes: maxTextLength,
  );

  final String noteId;
  final String photoId;
  final String authorMemberId;
  final double normalizedX;
  final double normalizedY;
  final String text;
  final int createdAtMs;
  final int updatedAtMs;
  final String colorTag;
  final bool isDeleted;
  final Set<String> readByMemberIds;

  double get clampedX => _clampUnit(normalizedX);
  double get clampedY => _clampUnit(normalizedY);

  PhotoPinNote copyWith({
    double? normalizedX,
    double? normalizedY,
    String? text,
    int? updatedAtMs,
    String? colorTag,
    bool? isDeleted,
    Set<String>? readByMemberIds,
  }) {
    return PhotoPinNote(
      noteId: noteId,
      photoId: photoId,
      authorMemberId: authorMemberId,
      normalizedX: _clampUnit(normalizedX ?? this.normalizedX),
      normalizedY: _clampUnit(normalizedY ?? this.normalizedY),
      text: text == null ? this.text : sanitizeText(text),
      createdAtMs: createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      colorTag: colorTag ?? this.colorTag,
      isDeleted: isDeleted ?? this.isDeleted,
      readByMemberIds: readByMemberIds == null
          ? this.readByMemberIds
          : Set<String>.unmodifiable(readByMemberIds),
    );
  }

  Map<String, dynamic> toJson() {
    final sortedReaders = readByMemberIds.toList()..sort();
    return <String, dynamic>{
      'noteId': noteId,
      'photoId': photoId,
      'authorMemberId': authorMemberId,
      'normalizedX': clampedX,
      'normalizedY': clampedY,
      'text': sanitizeText(text),
      'createdAtMs': createdAtMs,
      'updatedAtMs': updatedAtMs,
      'colorTag': colorTag,
      'isDeleted': isDeleted,
      'readByMemberIds': sortedReaders,
    };
  }

  factory PhotoPinNote.fromJson(Map<String, dynamic> json) {
    final rawColorTag = _parseString(json['colorTag']).trim();
    return PhotoPinNote(
      noteId: _parseString(json['noteId']).trim(),
      photoId: _parseString(json['photoId']).trim(),
      authorMemberId: _parseString(json['authorMemberId']).trim(),
      normalizedX: _clampUnit(_parseDouble(json['normalizedX'], fallback: 0.5)),
      normalizedY: _clampUnit(_parseDouble(json['normalizedY'], fallback: 0.5)),
      text: sanitizeText(_parseString(json['text'])),
      createdAtMs: _parseInt(json['createdAtMs']),
      updatedAtMs: _parseInt(json['updatedAtMs']),
      colorTag: rawColorTag.isEmpty ? 'warm_gold' : rawColorTag,
      isDeleted: _parseBool(json['isDeleted']),
      readByMemberIds: _parseStringSet(json['readByMemberIds']),
    );
  }
}

/// 双人背靠背默契挑图投票选项。
enum CoTriageVote {
  keep('keep', '留下'),
  discard('discard', '舍弃'),
  superLike('super_like', '超爱');

  const CoTriageVote(this.storageValue, this.label);

  final String storageValue;
  final String label;

  bool get isPositive =>
      this == CoTriageVote.keep || this == CoTriageVote.superLike;

  static CoTriageVote fromStorage(String? raw) => switch (raw?.trim()) {
    'discard' => CoTriageVote.discard,
    'super_like' => CoTriageVote.superLike,
    _ => CoTriageVote.keep,
  };
}

/// 双人默契挑图单张聚算结果。
enum CoTriageOutcome {
  /// 至少一方尚未投票。
  pending('pending', '等待默契'),

  /// 含「超爱」且双方均为正向选择（超爱+超爱 或 超爱+留）。
  superMatch('super_match', '金色超爱 Match'),

  /// 双方都选择「留」。
  match('match', '默契保留 Match'),

  /// 一方留/超爱、另一方弃。
  conflict('conflict', '分歧待议'),

  /// 双方都选择「弃」。
  eliminated('eliminated', '一致淘汰');

  const CoTriageOutcome(this.storageValue, this.label);

  final String storageValue;
  final String label;

  bool get isMatched =>
      this == CoTriageOutcome.match || this == CoTriageOutcome.superMatch;
}

/// 单张照片在默契挑图会话中的聚算视图。
@immutable
class CoTriagePhotoResult {
  const CoTriagePhotoResult({
    required this.photoId,
    required this.votesByMember,
    required this.outcome,
    required this.isRevealed,
  });

  final String photoId;
  final Map<String, CoTriageVote> votesByMember;
  final CoTriageOutcome outcome;
  final bool isRevealed;
}

/// 双人背靠背默契挑图会话（Couple Match）。
@immutable
class CoTriageSession {
  const CoTriageSession({
    required this.sessionId,
    required this.albumId,
    required this.photoIds,
    required this.createdByMemberId,
    required this.createdAtMs,
    this.closedAtMs,
    this.revealOnlyWhenBothVoted = true,
    this.votes = const <String, Map<String, CoTriageVote>>{},
  });

  final String sessionId;
  final String albumId;
  final List<String> photoIds;
  final String createdByMemberId;
  final int createdAtMs;
  final int? closedAtMs;
  final bool revealOnlyWhenBothVoted;

  /// `photoId -> { memberId -> CoTriageVote }`
  final Map<String, Map<String, CoTriageVote>> votes;

  bool get isClosed => closedAtMs != null;

  /// 背靠背隔离视角：当 [revealOnlyWhenBothVoted] 为 true 且会话未关闭时，
  /// 若当前成员尚未对 [photoId] 投票，则不可窥见伴侣选择。
  CoTriageVote? visiblePartnerVote({
    required String photoId,
    required String myMemberId,
    required String partnerMemberId,
  }) {
    final photoVotes = votes[photoId];
    if (photoVotes == null) return null;
    if (revealOnlyWhenBothVoted &&
        !isClosed &&
        !photoVotes.containsKey(myMemberId)) {
      return null;
    }
    return photoVotes[partnerMemberId];
  }

  /// 聚算单张照片在单人离线或双人背靠背模式下的默契结果。
  CoTriageOutcome outcomeFor(
    String photoId, {
    required List<String> memberIds,
  }) {
    if (memberIds.isEmpty) return CoTriageOutcome.pending;
    final photoVotes = votes[photoId];
    if (photoVotes == null) return CoTriageOutcome.pending;
    if (memberIds.length == 1) {
      final soloVote = photoVotes[memberIds[0]];
      if (soloVote == null) return CoTriageOutcome.pending;
      return switch (soloVote) {
        CoTriageVote.discard => CoTriageOutcome.eliminated,
        CoTriageVote.superLike => CoTriageOutcome.superMatch,
        CoTriageVote.keep => CoTriageOutcome.match,
      };
    }
    final voteA = photoVotes[memberIds[0]];
    final voteB = photoVotes[memberIds[1]];
    if (voteA == null || voteB == null) {
      return CoTriageOutcome.pending;
    }
    if (voteA == CoTriageVote.discard && voteB == CoTriageVote.discard) {
      return CoTriageOutcome.eliminated;
    }
    if (voteA == CoTriageVote.discard || voteB == CoTriageVote.discard) {
      return CoTriageOutcome.conflict;
    }
    if (voteA == CoTriageVote.superLike || voteB == CoTriageVote.superLike) {
      return CoTriageOutcome.superMatch;
    }
    return CoTriageOutcome.match;
  }

  /// 返回会话内全部照片的聚算结果列表（未揭晓前严格屏蔽伴侣投票，保障背靠背盲投隔离）。
  List<CoTriagePhotoResult> evaluateAll({
    required List<String> memberIds,
    String? viewerMemberId,
  }) {
    final results = <CoTriagePhotoResult>[];
    for (final photoId in photoIds) {
      final rawVotes = votes[photoId] ?? const <String, CoTriageVote>{};
      final outcome = outcomeFor(photoId, memberIds: memberIds);
      final revealed =
          isClosed ||
          !revealOnlyWhenBothVoted ||
          outcome != CoTriageOutcome.pending ||
          (viewerMemberId != null && rawVotes.containsKey(viewerMemberId));
      final Map<String, CoTriageVote> visibleVotes;
      if (revealed) {
        visibleVotes = Map<String, CoTriageVote>.unmodifiable(rawVotes);
      } else if (viewerMemberId != null &&
          rawVotes.containsKey(viewerMemberId)) {
        visibleVotes = Map<String, CoTriageVote>.unmodifiable(
          <String, CoTriageVote>{viewerMemberId: rawVotes[viewerMemberId]!},
        );
      } else {
        visibleVotes = const <String, CoTriageVote>{};
      }
      results.add(
        CoTriagePhotoResult(
          photoId: photoId,
          votesByMember: visibleVotes,
          outcome: outcome,
          isRevealed: revealed,
        ),
      );
    }
    return List<CoTriagePhotoResult>.unmodifiable(results);
  }

  List<String> photoIdsByOutcome(
    CoTriageOutcome target, {
    required List<String> memberIds,
  }) {
    return photoIds
        .where((id) => outcomeFor(id, memberIds: memberIds) == target)
        .toList(growable: false);
  }

  List<String> matchedPhotoIds(List<String> memberIds) {
    return photoIds
        .where((id) => outcomeFor(id, memberIds: memberIds).isMatched)
        .toList(growable: false);
  }

  CoTriageSession copyWith({
    List<String>? photoIds,
    int? closedAtMs,
    bool? revealOnlyWhenBothVoted,
    Map<String, Map<String, CoTriageVote>>? votes,
  }) {
    return CoTriageSession(
      sessionId: sessionId,
      albumId: albumId,
      photoIds: photoIds == null
          ? this.photoIds
          : List<String>.unmodifiable(photoIds),
      createdByMemberId: createdByMemberId,
      createdAtMs: createdAtMs,
      closedAtMs: closedAtMs ?? this.closedAtMs,
      revealOnlyWhenBothVoted:
          revealOnlyWhenBothVoted ?? this.revealOnlyWhenBothVoted,
      votes: votes == null
          ? this.votes
          : Map<String, Map<String, CoTriageVote>>.unmodifiable(
              votes.map(
                (k, v) => MapEntry<String, Map<String, CoTriageVote>>(
                  k,
                  Map<String, CoTriageVote>.unmodifiable(v),
                ),
              ),
            ),
    );
  }

  Map<String, dynamic> toJson() {
    final sortedPhotoKeys = votes.keys.toList()..sort();
    final serializedVotes = <String, dynamic>{};
    for (final photoId in sortedPhotoKeys) {
      final memberVotes = votes[photoId]!;
      final sortedMembers = memberVotes.keys.toList()..sort();
      serializedVotes[photoId] = <String, String>{
        for (final m in sortedMembers) m: memberVotes[m]!.storageValue,
      };
    }
    return <String, dynamic>{
      'sessionId': sessionId,
      'albumId': albumId,
      'photoIds': List<String>.from(photoIds),
      'createdByMemberId': createdByMemberId,
      'createdAtMs': createdAtMs,
      'closedAtMs': ?closedAtMs,
      'revealOnlyWhenBothVoted': revealOnlyWhenBothVoted,
      'votes': serializedVotes,
    };
  }

  factory CoTriageSession.fromJson(Map<String, dynamic> json) {
    final rawPhotoIds = json['photoIds'];
    final photoIds = <String>[];
    if (rawPhotoIds is List) {
      for (final item in rawPhotoIds) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty) photoIds.add(s);
      }
    }
    final rawVotes = json['votes'];
    final votes = <String, Map<String, CoTriageVote>>{};
    if (rawVotes is Map) {
      for (final entry in rawVotes.entries) {
        final pid = entry.key.toString();
        if (entry.value is Map) {
          final inner = <String, CoTriageVote>{};
          for (final vEntry in (entry.value as Map).entries) {
            inner[vEntry.key.toString()] = CoTriageVote.fromStorage(
              vEntry.value?.toString(),
            );
          }
          votes[pid] = Map<String, CoTriageVote>.unmodifiable(inner);
        }
      }
    }
    return CoTriageSession(
      sessionId: (json['sessionId'] as String?)?.trim() ?? '',
      albumId: (json['albumId'] as String?)?.trim() ?? '',
      photoIds: List<String>.unmodifiable(photoIds),
      createdByMemberId: (json['createdByMemberId'] as String?)?.trim() ?? '',
      createdAtMs: _parseInt(json['createdAtMs']),
      closedAtMs: _parseNullableInt(json['closedAtMs']),
      revealOnlyWhenBothVoted:
          (json['revealOnlyWhenBothVoted'] as bool?) ?? true,
      votes: Map<String, Map<String, CoTriageVote>>.unmodifiable(votes),
    );
  }
}

/// 同屏翻相册指尖涟漪信令（归一化至照片内容区 `[0.0, 1.0]`）。
@immutable
class CoViewRipple {
  const CoViewRipple({
    required this.rippleId,
    required this.senderMemberId,
    required this.senderDeviceId,
    required this.normalizedX,
    required this.normalizedY,
    required this.emittedAtMs,
    this.ttlMs = defaultTtlMs,
    this.label = '',
  });

  static const int defaultTtlMs = 1400;
  static const int maxLabelLength = 12;

  static String sanitizeLabel(String raw) => SyncTextSanitizer.sanitizeSingleLine(
    raw,
    maxGraphemes: maxLabelLength,
  );

  final String rippleId;
  final String senderMemberId;
  final String senderDeviceId;
  final double normalizedX;
  final double normalizedY;
  final int emittedAtMs;
  final int ttlMs;
  final String label;

  double get clampedX => _clampUnit(normalizedX);
  double get clampedY => _clampUnit(normalizedY);

  bool isActiveAt(int nowMs) => nowMs < emittedAtMs + ttlMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'rippleId': rippleId,
    'senderMemberId': senderMemberId,
    'senderDeviceId': senderDeviceId,
    'normalizedX': clampedX,
    'normalizedY': clampedY,
    'emittedAtMs': emittedAtMs,
    'ttlMs': ttlMs > 0 ? ttlMs : defaultTtlMs,
    'label': sanitizeLabel(label),
  };

  factory CoViewRipple.fromJson(Map<String, dynamic> json) {
    final parsedTtl = _parseInt(json['ttlMs'], fallback: defaultTtlMs);
    return CoViewRipple(
      rippleId: _parseString(json['rippleId']).trim(),
      senderMemberId: _parseString(json['senderMemberId']).trim(),
      senderDeviceId: _parseString(json['senderDeviceId']).trim(),
      normalizedX: _clampUnit(_parseDouble(json['normalizedX'], fallback: 0.5)),
      normalizedY: _clampUnit(_parseDouble(json['normalizedY'], fallback: 0.5)),
      emittedAtMs: _parseNonNegativeInt(json['emittedAtMs']),
      ttlMs: parsedTtl > 0 ? parsedTtl : defaultTtlMs,
      label: sanitizeLabel(_parseString(json['label'])),
    );
  }
}

/// 同屏看图实时飘屏弹幕单条载荷（端到端加密传输，支持多轨道温和飘屏）。
@immutable
class CoViewDanmaku {
  const CoViewDanmaku({
    required this.danmakuId,
    required this.senderMemberId,
    required this.senderDeviceId,
    required this.senderName,
    required this.photoId,
    required this.text,
    required this.emittedAtMs,
    this.ttlMs = defaultTtlMs,
    this.styleTag = defaultStyleTag,
  });

  static const int defaultTtlMs = 9000;
  static const int maxTextLength = 40;
  static const String defaultStyleTag = 'soft_glass';

  final String danmakuId;
  final String senderMemberId;
  final String senderDeviceId;
  final String senderName;
  final String photoId;
  final String text;
  final int emittedAtMs;
  final int ttlMs;
  final String styleTag;

  bool isActiveAt(int nowMs) => nowMs < emittedAtMs + ttlMs;

  /// 静态净化弹幕文本：统一经 [SyncTextSanitizer] 剔除 C0/C1/DEL、换行、Bidi 与零宽控制符，并按字素簇严格截断。
  static String sanitizeText(String raw) => SyncTextSanitizer.sanitizeSingleLine(
    raw,
    maxGraphemes: maxTextLength,
  );

  CoViewDanmaku copyWith({
    String? danmakuId,
    String? senderMemberId,
    String? senderDeviceId,
    String? senderName,
    String? photoId,
    String? text,
    int? emittedAtMs,
    int? ttlMs,
    String? styleTag,
  }) {
    return CoViewDanmaku(
      danmakuId: danmakuId ?? this.danmakuId,
      senderMemberId: senderMemberId ?? this.senderMemberId,
      senderDeviceId: senderDeviceId ?? this.senderDeviceId,
      senderName: senderName ?? this.senderName,
      photoId: photoId ?? this.photoId,
      text: text ?? this.text,
      emittedAtMs: emittedAtMs ?? this.emittedAtMs,
      ttlMs: ttlMs ?? this.ttlMs,
      styleTag: styleTag ?? this.styleTag,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'danmakuId': danmakuId,
    'senderMemberId': senderMemberId,
    'senderDeviceId': senderDeviceId,
    'senderName': senderName,
    'photoId': photoId,
    'text': sanitizeText(text),
    'emittedAtMs': emittedAtMs,
    'ttlMs': ttlMs > 0 ? ttlMs : defaultTtlMs,
    'styleTag': styleTag.trim().isEmpty ? defaultStyleTag : styleTag.trim(),
  };

  factory CoViewDanmaku.fromJson(Map<String, dynamic> json) {
    final parsedTtl = _parseInt(json['ttlMs'], fallback: defaultTtlMs);
    final rawStyle = _parseString(json['styleTag']).trim();
    return CoViewDanmaku(
      danmakuId: _parseString(json['danmakuId']).trim(),
      senderMemberId: _parseString(json['senderMemberId']).trim(),
      senderDeviceId: _parseString(json['senderDeviceId']).trim(),
      senderName: _parseString(json['senderName']).trim(),
      photoId: _parseString(json['photoId']).trim(),
      text: sanitizeText(_parseString(json['text'])),
      emittedAtMs: _parseNonNegativeInt(json['emittedAtMs']),
      ttlMs: parsedTtl > 0 ? parsedTtl : defaultTtlMs,
      styleTag: rawStyle.isEmpty ? defaultStyleTag : rawStyle,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is CoViewDanmaku &&
            other.danmakuId == danmakuId &&
            other.senderMemberId == senderMemberId &&
            other.senderDeviceId == senderDeviceId &&
            other.senderName == senderName &&
            other.photoId == photoId &&
            other.text == text &&
            other.emittedAtMs == emittedAtMs &&
            other.ttlMs == ttlMs &&
            other.styleTag == styleTag);
  }

  @override
  int get hashCode => Object.hash(
    danmakuId,
    senderMemberId,
    senderDeviceId,
    senderName,
    photoId,
    text,
    emittedAtMs,
    ttlMs,
    styleTag,
  );
}

/// 跨手机/平板归一化坐标同屏状态（含指尖涟漪、实时弹幕与跨端坐标映射）。
@immutable
class CoViewState {
  const CoViewState({
    required this.sessionId,
    required this.activeAlbumId,
    required this.activePhotoId,
    required this.leaderMemberId,
    required this.leaderDeviceId,
    required this.updatedAtMs,
    this.isFollowing = true,
    this.normalizedFocusX = 0.5,
    this.normalizedFocusY = 0.5,
    this.zoomScale = 1.0,
    this.activeRipples = const <CoViewRipple>[],
    this.participantDeviceIds = const <String>{},
    this.activeDanmaku = const <CoViewDanmaku>[],
    this.signalSenderDeviceId,
  });

  static const int maxActiveRipples = 6;
  static const int maxActiveDanmaku = 12;

  final String sessionId;
  final String activeAlbumId;
  final String activePhotoId;
  final String leaderMemberId;
  final String leaderDeviceId;
  final int updatedAtMs;
  final bool isFollowing;
  final double normalizedFocusX;
  final double normalizedFocusY;
  final double zoomScale;
  final List<CoViewRipple> activeRipples;
  final Set<String> participantDeviceIds;
  final List<CoViewDanmaku> activeDanmaku;
  final String? signalSenderDeviceId;

  /// 当前同屏信令帧的真实发件设备 ID（旧版协议无该字段时回退 `leaderDeviceId`）。
  String get effectiveSenderDeviceId {
    final sender = signalSenderDeviceId?.trim();
    if (sender != null && sender.isNotEmpty) return sender;
    return leaderDeviceId.trim();
  }

  double get clampedFocusX => _clampUnit(normalizedFocusX);
  double get clampedFocusY => _clampUnit(normalizedFocusY);
  double get clampedZoom =>
      zoomScale.isFinite ? zoomScale.clamp(1.0, 8.0).toDouble() : 1.0;

  /// 将任意设备（手机竖屏 / 平板横屏）上照片显示区域内的局部像素坐标，
  /// 映射为设备无关的归一化坐标 `(nx, ny) ∈ [0.0, 1.0]²`。
  static ({double nx, double ny}) screenToNormalized({
    required double localX,
    required double localY,
    required double contentLeft,
    required double contentTop,
    required double contentWidth,
    required double contentHeight,
  }) {
    if (!contentWidth.isFinite ||
        !contentHeight.isFinite ||
        contentWidth <= 0 ||
        contentHeight <= 0) {
      return (nx: 0.5, ny: 0.5);
    }
    final nx = _clampUnit((localX - contentLeft) / contentWidth);
    final ny = _clampUnit((localY - contentTop) / contentHeight);
    return (nx: nx, ny: ny);
  }

  /// 将跨设备同步收到的归一化坐标 `(nx, ny)`，精准反向投影到目标设备
  /// 照片内容显示矩形内的屏幕局部坐标 `(x, y)`。
  static ({double x, double y}) normalizedToScreen({
    required double nx,
    required double ny,
    required double contentLeft,
    required double contentTop,
    required double contentWidth,
    required double contentHeight,
  }) {
    final safeW = contentWidth.isFinite && contentWidth > 0
        ? contentWidth
        : 0.0;
    final safeH = contentHeight.isFinite && contentHeight > 0
        ? contentHeight
        : 0.0;
    final safeLeft = contentLeft.isFinite ? contentLeft : 0.0;
    final safeTop = contentTop.isFinite ? contentTop : 0.0;
    return (
      x: safeLeft + _clampUnit(nx) * safeW,
      y: safeTop + _clampUnit(ny) * safeH,
    );
  }

  /// 过滤掉在 [nowMs] 时刻已过期的指尖涟漪。
  List<CoViewRipple> liveRipplesAt(int nowMs) {
    return activeRipples
        .where((r) => r.isActiveAt(nowMs))
        .toList(growable: false);
  }

  /// 过滤掉在 [nowMs] 时刻已过期的飘屏弹幕（最多保活 [maxActiveDanmaku] 条）。
  List<CoViewDanmaku> liveDanmakuAt(int nowMs) {
    final live = activeDanmaku.where((d) => d.isActiveAt(nowMs)).toList();
    if (live.length > maxActiveDanmaku) {
      live.removeRange(0, live.length - maxActiveDanmaku);
    }
    return List<CoViewDanmaku>.unmodifiable(live);
  }

  CoViewState copyWith({
    String? sessionId,
    String? activeAlbumId,
    String? activePhotoId,
    String? leaderMemberId,
    String? leaderDeviceId,
    int? updatedAtMs,
    bool? isFollowing,
    double? normalizedFocusX,
    double? normalizedFocusY,
    double? zoomScale,
    List<CoViewRipple>? activeRipples,
    Set<String>? participantDeviceIds,
    List<CoViewDanmaku>? activeDanmaku,
    String? signalSenderDeviceId,
  }) {
    List<CoViewRipple> boundedRipples;
    if (activeRipples == null) {
      boundedRipples = this.activeRipples;
    } else if (activeRipples.length > maxActiveRipples) {
      boundedRipples = List<CoViewRipple>.unmodifiable(
        activeRipples.sublist(activeRipples.length - maxActiveRipples),
      );
    } else {
      boundedRipples = List<CoViewRipple>.unmodifiable(activeRipples);
    }
    List<CoViewDanmaku> boundedDanmaku;
    if (activeDanmaku == null) {
      boundedDanmaku = this.activeDanmaku;
    } else if (activeDanmaku.length > maxActiveDanmaku) {
      boundedDanmaku = List<CoViewDanmaku>.unmodifiable(
        activeDanmaku.sublist(activeDanmaku.length - maxActiveDanmaku),
      );
    } else {
      boundedDanmaku = List<CoViewDanmaku>.unmodifiable(activeDanmaku);
    }
    return CoViewState(
      sessionId: sessionId ?? this.sessionId,
      activeAlbumId: activeAlbumId ?? this.activeAlbumId,
      activePhotoId: activePhotoId ?? this.activePhotoId,
      leaderMemberId: leaderMemberId ?? this.leaderMemberId,
      leaderDeviceId: leaderDeviceId ?? this.leaderDeviceId,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      isFollowing: isFollowing ?? this.isFollowing,
      normalizedFocusX: _clampUnit(normalizedFocusX ?? this.normalizedFocusX),
      normalizedFocusY: _clampUnit(normalizedFocusY ?? this.normalizedFocusY),
      zoomScale: zoomScale ?? this.zoomScale,
      activeRipples: boundedRipples,
      participantDeviceIds: participantDeviceIds == null
          ? this.participantDeviceIds
          : Set<String>.unmodifiable(participantDeviceIds),
      activeDanmaku: boundedDanmaku,
      signalSenderDeviceId: signalSenderDeviceId ?? this.signalSenderDeviceId,
    );
  }

  Map<String, dynamic> toJson() {
    final sortedParticipants = participantDeviceIds.toList()..sort();
    final boundedRipples = activeRipples.length > maxActiveRipples
        ? activeRipples.sublist(activeRipples.length - maxActiveRipples)
        : activeRipples;
    final boundedDanmaku = activeDanmaku.length > maxActiveDanmaku
        ? activeDanmaku.sublist(activeDanmaku.length - maxActiveDanmaku)
        : activeDanmaku;
    final cleanSender = signalSenderDeviceId?.trim();
    return <String, dynamic>{
      'sessionId': sessionId,
      'activeAlbumId': activeAlbumId,
      'activePhotoId': activePhotoId,
      'leaderMemberId': leaderMemberId,
      'leaderDeviceId': leaderDeviceId,
      'updatedAtMs': updatedAtMs,
      'isFollowing': isFollowing,
      'normalizedFocusX': clampedFocusX,
      'normalizedFocusY': clampedFocusY,
      'zoomScale': clampedZoom,
      'activeRipples': boundedRipples
          .map((r) => r.toJson())
          .toList(growable: false),
      'participantDeviceIds': sortedParticipants,
      'activeDanmaku': boundedDanmaku
          .map((d) => d.toJson())
          .toList(growable: false),
      if (cleanSender != null && cleanSender.isNotEmpty)
        'signalSenderDeviceId': cleanSender,
    };
  }

  factory CoViewState.fromJson(Map<String, dynamic> json, {int? nowMs}) {
    final parsedUpdatedAtMs = _parseNonNegativeInt(json['updatedAtMs']);
    final int? referenceNowMs =
        nowMs ?? (parsedUpdatedAtMs > 0 ? parsedUpdatedAtMs : null);
    final rawRipples = json['activeRipples'];
    final ripples = <CoViewRipple>[];
    if (rawRipples is List) {
      for (final item in rawRipples) {
        if (item is Map) {
          final parsed = CoViewRipple.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (parsed.rippleId.isEmpty) continue;
          if (referenceNowMs != null &&
              parsed.emittedAtMs > 0 &&
              !parsed.isActiveAt(referenceNowMs)) {
            continue;
          }
          ripples.add(parsed);
        }
      }
      if (ripples.length > maxActiveRipples) {
        ripples.removeRange(0, ripples.length - maxActiveRipples);
      }
    }
    final rawDanmaku = json['activeDanmaku'];
    final danmaku = <CoViewDanmaku>[];
    if (rawDanmaku is List) {
      for (final item in rawDanmaku) {
        if (item is Map) {
          final parsed = CoViewDanmaku.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (parsed.danmakuId.isNotEmpty && parsed.text.isNotEmpty) {
            danmaku.add(parsed);
          }
        }
      }
      if (danmaku.length > maxActiveDanmaku) {
        danmaku.removeRange(0, danmaku.length - maxActiveDanmaku);
      }
    }
    final rawSender = _parseNullableString(json['signalSenderDeviceId'])?.trim();
    return CoViewState(
      sessionId: _parseString(json['sessionId']).trim(),
      activeAlbumId: _parseString(json['activeAlbumId']).trim(),
      activePhotoId: _parseString(json['activePhotoId']).trim(),
      leaderMemberId: _parseString(json['leaderMemberId']).trim(),
      leaderDeviceId: _parseString(json['leaderDeviceId']).trim(),
      updatedAtMs: parsedUpdatedAtMs,
      isFollowing: _parseBool(json['isFollowing'], fallback: true),
      normalizedFocusX: _clampUnit(
        _parseDouble(json['normalizedFocusX'], fallback: 0.5),
      ),
      normalizedFocusY: _clampUnit(
        _parseDouble(json['normalizedFocusY'], fallback: 0.5),
      ),
      zoomScale: _parseDouble(json['zoomScale'], fallback: 1.0)
          .clamp(1.0, 8.0)
          .toDouble(),
      activeRipples: List<CoViewRipple>.unmodifiable(ripples),
      participantDeviceIds: _parseStringSet(json['participantDeviceIds']),
      activeDanmaku: List<CoViewDanmaku>.unmodifiable(danmaku),
      signalSenderDeviceId:
          rawSender != null && rawSender.isNotEmpty ? rawSender : null,
    );
  }
}

/// 100 件恋爱小事中的单人视角感言。
@immutable
class BucketMemberNote {
  const BucketMemberNote({
    required this.memberId,
    required this.note,
    required this.updatedAtMs,
    this.moodTag = '',
  });

  final String memberId;
  final String note;
  final int updatedAtMs;
  final String moodTag;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'memberId': memberId,
    'note': note,
    'updatedAtMs': updatedAtMs,
    'moodTag': moodTag,
  };

  factory BucketMemberNote.fromJson(Map<String, dynamic> json) {
    return BucketMemberNote(
      memberId: (json['memberId'] as String?)?.trim() ?? '',
      note: (json['note'] as String?) ?? '',
      updatedAtMs: _parseInt(json['updatedAtMs']),
      moodTag: (json['moodTag'] as String?) ?? '',
    );
  }
}

/// 100 件恋爱小事双视角并集记录（双方感言按成员独立存储，绝不互相覆盖）。
@immutable
class BucketDualPerspectiveRecord {
  const BucketDualPerspectiveRecord({
    required this.bucketItemId,
    this.completedByMemberIds = const <String>{},
    this.completedAtMs,
    this.notesByMember = const <String, BucketMemberNote>{},
    this.linkedPhotoIds = const <String>{},
  });

  final String bucketItemId;
  final Set<String> completedByMemberIds;
  final int? completedAtMs;
  final Map<String, BucketMemberNote> notesByMember;
  final Set<String> linkedPhotoIds;

  bool get isCompleted => completedByMemberIds.isNotEmpty;
  bool get hasBothPerspectives => notesByMember.length >= 2;

  BucketDualPerspectiveRecord copyWith({
    Set<String>? completedByMemberIds,
    int? completedAtMs,
    Map<String, BucketMemberNote>? notesByMember,
    Set<String>? linkedPhotoIds,
  }) {
    return BucketDualPerspectiveRecord(
      bucketItemId: bucketItemId,
      completedByMemberIds: completedByMemberIds == null
          ? this.completedByMemberIds
          : Set<String>.unmodifiable(completedByMemberIds),
      completedAtMs: completedAtMs ?? this.completedAtMs,
      notesByMember: notesByMember == null
          ? this.notesByMember
          : Map<String, BucketMemberNote>.unmodifiable(notesByMember),
      linkedPhotoIds: linkedPhotoIds == null
          ? this.linkedPhotoIds
          : Set<String>.unmodifiable(linkedPhotoIds),
    );
  }

  Map<String, dynamic> toJson() {
    final sortedMembers = completedByMemberIds.toList()..sort();
    final sortedPhotos = linkedPhotoIds.toList()..sort();
    final sortedNotes = <String, dynamic>{
      for (final k in (notesByMember.keys.toList()..sort()))
        k: notesByMember[k]!.toJson(),
    };
    return <String, dynamic>{
      'bucketItemId': bucketItemId,
      'completedByMemberIds': sortedMembers,
      'completedAtMs': ?completedAtMs,
      'notesByMember': sortedNotes,
      'linkedPhotoIds': sortedPhotos,
    };
  }

  factory BucketDualPerspectiveRecord.fromJson(Map<String, dynamic> json) {
    final rawNotes = json['notesByMember'];
    final notes = <String, BucketMemberNote>{};
    if (rawNotes is Map) {
      for (final entry in rawNotes.entries) {
        if (entry.value is Map) {
          notes[entry.key.toString()] = BucketMemberNote.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
        }
      }
    }
    return BucketDualPerspectiveRecord(
      bucketItemId: (json['bucketItemId'] as String?)?.trim() ?? '',
      completedByMemberIds: _parseStringSet(json['completedByMemberIds']),
      completedAtMs: _parseNullableInt(json['completedAtMs']),
      notesByMember: Map<String, BucketMemberNote>.unmodifiable(notes),
      linkedPhotoIds: _parseStringSet(json['linkedPhotoIds']),
    );
  }
}

/// 远程投递未拆封火漆时间胶囊记录。
@immutable
class RemoteTimeCapsuleNotice {
  const RemoteTimeCapsuleNotice({
    required this.capsuleId,
    required this.senderMemberId,
    required this.title,
    required this.unlockAtMs,
    required this.createdAtMs,
    this.sealedCiphertextB64 = '',
    this.isOpened = false,
    this.openedAtMs,
    this.openedByMemberId,
  });

  final String capsuleId;
  final String senderMemberId;
  final String title;
  final int unlockAtMs;
  final int createdAtMs;
  final String sealedCiphertextB64;
  final bool isOpened;
  final int? openedAtMs;
  final String? openedByMemberId;

  bool canOpenAt(int nowMs) => nowMs >= unlockAtMs;

  RemoteTimeCapsuleNotice copyWith({
    bool? isOpened,
    int? openedAtMs,
    String? openedByMemberId,
  }) {
    return RemoteTimeCapsuleNotice(
      capsuleId: capsuleId,
      senderMemberId: senderMemberId,
      title: title,
      unlockAtMs: unlockAtMs,
      createdAtMs: createdAtMs,
      sealedCiphertextB64: sealedCiphertextB64,
      isOpened: isOpened ?? this.isOpened,
      openedAtMs: openedAtMs ?? this.openedAtMs,
      openedByMemberId: openedByMemberId ?? this.openedByMemberId,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'capsuleId': capsuleId,
    'senderMemberId': senderMemberId,
    'title': title,
    'unlockAtMs': unlockAtMs,
    'createdAtMs': createdAtMs,
    'sealedCiphertextB64': sealedCiphertextB64,
    'isOpened': isOpened,
    'openedAtMs': ?openedAtMs,
    'openedByMemberId': ?openedByMemberId,
  };

  factory RemoteTimeCapsuleNotice.fromJson(Map<String, dynamic> json) {
    return RemoteTimeCapsuleNotice(
      capsuleId: (json['capsuleId'] as String?)?.trim() ?? '',
      senderMemberId: (json['senderMemberId'] as String?)?.trim() ?? '',
      title: (json['title'] as String?) ?? '',
      unlockAtMs: _parseInt(json['unlockAtMs']),
      createdAtMs: _parseInt(json['createdAtMs']),
      sealedCiphertextB64: (json['sealedCiphertextB64'] as String?) ?? '',
      isOpened: (json['isOpened'] as bool?) ?? false,
      openedAtMs: _parseNullableInt(json['openedAtMs']),
      openedByMemberId: (json['openedByMemberId'] as String?)?.trim(),
    );
  }
}

/// 动态信箱事件类型。
enum CoupleActivityKind {
  photoAdded('photo_added', '添加照片'),
  photoUpdated('photo_updated', '更新配文'),
  photoTrashed('photo_trashed', '移入共同回收站'),
  photoRestored('photo_restored', '还原照片'),
  dualHeartUpdated('dual_heart_updated', '点亮双心'),
  diaryEntryAdded('diary_entry_added', '写下交换日记'),
  voiceNoteAdded('voice_note_added', '留下语音留声'),
  receiptAcked('receipt_acked', '已阅/已听回执'),
  pinNoteAdded('pin_note_added', '贴上微光批注'),
  coTriageVoted('co_triage_voted', '参与默契挑图'),
  surpriseRevealed('surprise_revealed', '揭晓惊喜盲盒'),
  bucketNoteAdded('bucket_note_added', '点亮恋爱小事'),
  albumModeChanged('album_mode_changed', '调整协作模式'),
  capsuleDelivered('capsule_delivered', '投递火漆胶囊'),
  deviceJoined('device_joined', '新增授权设备'),
  spaceUnbound('space_unbound', '体面解绑空间');

  const CoupleActivityKind(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static CoupleActivityKind fromStorage(String? raw) {
    final cleaned = raw?.trim();
    for (final kind in CoupleActivityKind.values) {
      if (kind.storageValue == cleaned) return kind;
    }
    return CoupleActivityKind.photoAdded;
  }
}

/// 同框动态信箱条目（支持 5 分钟智能折叠聚合）。
@immutable
class CoupleActivityEvent {
  const CoupleActivityEvent({
    required this.eventId,
    required this.kind,
    required this.actorMemberId,
    required this.firstAtMs,
    required this.lastAtMs,
    this.albumId = '',
    this.targetPhotoIds = const <String>[],
    this.summaryText = '',
    this.mergedCount = 1,
    this.isRead = false,
    this.sourceOpIds = const <String>[],
  });

  final String eventId;
  final CoupleActivityKind kind;
  final String actorMemberId;
  final String albumId;
  final List<String> targetPhotoIds;
  final String summaryText;
  final int firstAtMs;
  final int lastAtMs;
  final int mergedCount;
  final bool isRead;
  final List<String> sourceOpIds;

  /// 判断两条事件是否在 5 分钟窗口内满足同人、同类、同相册的折叠条件。
  bool canFoldWith(
    CoupleActivityEvent other, {
    int windowMs = CoupleActivityAggregator.defaultWindowMs,
  }) {
    if (actorMemberId != other.actorMemberId) return false;
    if (kind != other.kind) return false;
    if (albumId != other.albumId) return false;
    final gap = other.firstAtMs >= lastAtMs
        ? other.firstAtMs - lastAtMs
        : firstAtMs - other.lastAtMs;
    return gap <= windowMs;
  }

  CoupleActivityEvent copyWith({
    List<String>? targetPhotoIds,
    String? summaryText,
    int? firstAtMs,
    int? lastAtMs,
    int? mergedCount,
    bool? isRead,
    List<String>? sourceOpIds,
  }) {
    return CoupleActivityEvent(
      eventId: eventId,
      kind: kind,
      actorMemberId: actorMemberId,
      albumId: albumId,
      targetPhotoIds: targetPhotoIds == null
          ? this.targetPhotoIds
          : List<String>.unmodifiable(targetPhotoIds),
      summaryText: summaryText ?? this.summaryText,
      firstAtMs: firstAtMs ?? this.firstAtMs,
      lastAtMs: lastAtMs ?? this.lastAtMs,
      mergedCount: mergedCount ?? this.mergedCount,
      isRead: isRead ?? this.isRead,
      sourceOpIds: sourceOpIds == null
          ? this.sourceOpIds
          : List<String>.unmodifiable(sourceOpIds),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'eventId': eventId,
    'kind': kind.storageValue,
    'actorMemberId': actorMemberId,
    'albumId': albumId,
    'targetPhotoIds': List<String>.from(targetPhotoIds),
    'summaryText': summaryText,
    'firstAtMs': firstAtMs,
    'lastAtMs': lastAtMs,
    'mergedCount': mergedCount,
    'isRead': isRead,
    'sourceOpIds': List<String>.from(sourceOpIds),
  };

  factory CoupleActivityEvent.fromJson(Map<String, dynamic> json) {
    final first = _parseNonNegativeInt(json['firstAtMs']);
    final parsedMerged = _parseInt(json['mergedCount'], fallback: 1);
    return CoupleActivityEvent(
      eventId: _parseString(json['eventId']).trim(),
      kind: CoupleActivityKind.fromStorage(_parseNullableString(json['kind'])),
      actorMemberId: _parseString(json['actorMemberId']).trim(),
      albumId: _parseString(json['albumId']).trim(),
      targetPhotoIds: _parseStringList(json['targetPhotoIds']),
      summaryText: _parseString(json['summaryText']),
      firstAtMs: first,
      lastAtMs: _parseNonNegativeInt(json['lastAtMs'], fallback: first),
      mergedCount: parsedMerged < 1 ? 1 : parsedMerged,
      isRead: _parseBool(json['isRead']),
      sourceOpIds: _parseStringList(json['sourceOpIds']),
    );
  }
}

/// 5 分钟智能折叠聚合器（避免连续导入或批量点心刷屏动态信箱）。
abstract final class CoupleActivityAggregator {
  static const int defaultWindowMs = 5 * 60 * 1000;

  /// 将动态事件按时间升序归并折叠，再以最新优先（降序）返回供信箱展示。
  static List<CoupleActivityEvent> aggregate(
    List<CoupleActivityEvent> rawEvents, {
    int windowMs = defaultWindowMs,
  }) {
    if (rawEvents.isEmpty) return const <CoupleActivityEvent>[];

    final sorted = List<CoupleActivityEvent>.from(rawEvents)
      ..sort((a, b) {
        final byTime = a.firstAtMs.compareTo(b.firstAtMs);
        if (byTime != 0) return byTime;
        return a.eventId.compareTo(b.eventId);
      });

    final folded = <CoupleActivityEvent>[];
    for (final next in sorted) {
      int matchIndex = -1;
      for (var i = folded.length - 1; i >= 0; i--) {
        if (folded[i].canFoldWith(next, windowMs: windowMs)) {
          matchIndex = i;
          break;
        }
      }
      if (matchIndex < 0) {
        folded.add(next);
      } else {
        final base = folded[matchIndex];
        final photoSet = <String>{
          ...base.targetPhotoIds,
          ...next.targetPhotoIds,
        };
        final baseOps = base.sourceOpIds.toSet();
        final nextOps = next.sourceOpIds.toSet();
        final opSet = <String>{...baseOps, ...nextOps};
        final int mergedCount;
        if (baseOps.isNotEmpty && nextOps.isNotEmpty) {
          final addedOps = nextOps.difference(baseOps).length;
          mergedCount = addedOps == 0
              ? base.mergedCount
              : (base.mergedCount + addedOps);
        } else {
          mergedCount = base.mergedCount + next.mergedCount;
        }
        final minStart = base.firstAtMs < next.firstAtMs
            ? base.firstAtMs
            : next.firstAtMs;
        final maxEnd = base.lastAtMs > next.lastAtMs
            ? base.lastAtMs
            : next.lastAtMs;
        folded[matchIndex] = base.copyWith(
          targetPhotoIds: photoSet.toList(growable: false),
          sourceOpIds: opSet.toList(growable: false),
          firstAtMs: minStart,
          lastAtMs: maxEnd,
          mergedCount: mergedCount,
          isRead: base.isRead && next.isRead,
          summaryText: _buildMergedSummary(
            kind: base.kind,
            mergedCount: mergedCount,
            fallback: next.summaryText.isNotEmpty
                ? next.summaryText
                : base.summaryText,
          ),
        );
      }
    }

    folded.sort((a, b) {
      final byLast = b.lastAtMs.compareTo(a.lastAtMs);
      if (byLast != 0) return byLast;
      return b.eventId.compareTo(a.eventId);
    });
    return List<CoupleActivityEvent>.unmodifiable(folded);
  }

  static String _buildMergedSummary({
    required CoupleActivityKind kind,
    required int mergedCount,
    required String fallback,
  }) {
    if (mergedCount <= 1) return fallback;
    return switch (kind) {
      CoupleActivityKind.photoAdded => '连续添加了 $mergedCount 张照片',
      CoupleActivityKind.dualHeartUpdated => '连续点亮了 $mergedCount 次双心',
      CoupleActivityKind.diaryEntryAdded => '连续写下了 $mergedCount 条交换日记',
      CoupleActivityKind.voiceNoteAdded => '连续留下了 $mergedCount 段语音留声',
      CoupleActivityKind.pinNoteAdded => '连续贴上了 $mergedCount 条微光批注',
      CoupleActivityKind.coTriageVoted => '连续完成了 $mergedCount 张默契挑图',
      _ => '${kind.label}（共 $mergedCount 项）',
    };
  }
}

/// 流量审计方向。
enum TrafficDirection {
  upload('upload'),
  download('download');

  const TrafficDirection(this.storageValue);
  final String storageValue;

  static TrafficDirection fromStorage(String? raw) =>
      raw?.trim() == 'download'
          ? TrafficDirection.download
          : TrafficDirection.upload;
}

/// 流量审计业务分类。
enum TrafficCategory {
  opLog('op_log', '同步操作日志'),
  thumbnail('thumbnail', '256px 缩略图'),
  originalBlob('original_blob', '全尺寸原图'),
  voiceNote('voice_note', '语音留声'),
  coViewSignal('co_view_signal', '同屏实时信令'),
  handshake('handshake', '安全握手');

  const TrafficCategory(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static TrafficCategory fromStorage(String? raw) {
    final cleaned = raw?.trim();
    for (final item in TrafficCategory.values) {
      if (item.storageValue == cleaned) return item;
    }
    return TrafficCategory.opLog;
  }
}

/// 单笔脱敏实时流量审计记录。
@immutable
class TrafficAuditEntry {
  const TrafficAuditEntry({
    required this.timestampMs,
    required this.transportKind,
    required this.direction,
    required this.category,
    required this.bytes,
    this.endpointSummary = '',
  });

  final int timestampMs;
  final SyncTransportKind transportKind;
  final TrafficDirection direction;
  final TrafficCategory category;
  final int bytes;
  final String endpointSummary;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'timestampMs': timestampMs,
    'transportKind': transportKind.storageValue,
    'direction': direction.storageValue,
    'category': category.storageValue,
    'bytes': bytes,
    'endpointSummary': endpointSummary,
  };

  factory TrafficAuditEntry.fromJson(Map<String, dynamic> json) {
    return TrafficAuditEntry(
      timestampMs: _parseNonNegativeInt(json['timestampMs']),
      transportKind: SyncTransportKind.fromStorage(
        _parseNullableString(json['transportKind']),
      ),
      direction: TrafficDirection.fromStorage(
        _parseNullableString(json['direction']),
      ),
      category: TrafficCategory.fromStorage(
        _parseNullableString(json['category']),
      ),
      bytes: _parseNonNegativeInt(json['bytes']),
      endpointSummary: _parseString(json['endpointSummary']),
    );
  }
}

/// 设置页「实时流量审计表」快照模型（单人未配对态恒为 0 字节外联）。
@immutable
class TrafficAuditSnapshot {
  const TrafficAuditSnapshot({
    this.totalBytesSent = 0,
    this.totalBytesReceived = 0,
    this.lanBytesSent = 0,
    this.lanBytesReceived = 0,
    this.webdavBytesSent = 0,
    this.webdavBytesReceived = 0,
    this.cloudBytesSent = 0,
    this.cloudBytesReceived = 0,
    this.sessionStartMs = 0,
    this.lastNetworkActivityMs,
    this.soloModeZeroByteGuaranteed = true,
    this.recentEntries = const <TrafficAuditEntry>[],
  });

  static const int maxRecentEntries = 100;

  final int totalBytesSent;
  final int totalBytesReceived;
  final int lanBytesSent;
  final int lanBytesReceived;
  final int webdavBytesSent;
  final int webdavBytesReceived;
  final int cloudBytesSent;
  final int cloudBytesReceived;
  final int sessionStartMs;
  final int? lastNetworkActivityMs;
  final bool soloModeZeroByteGuaranteed;
  final List<TrafficAuditEntry> recentEntries;

  int get totalBytes => totalBytesSent + totalBytesReceived;
  int get lanTotalBytes => lanBytesSent + lanBytesReceived;
  int get webdavTotalBytes => webdavBytesSent + webdavBytesReceived;
  int get cloudTotalBytes => cloudBytesSent + cloudBytesReceived;

  /// 记录一笔流量并返回更新后的不可变审计快照。
  TrafficAuditSnapshot record(
    TrafficAuditEntry entry, {
    required bool isSoloMode,
  }) {
    final safeBytes = entry.bytes < 0 ? 0 : entry.bytes;
    final isUpload = entry.direction == TrafficDirection.upload;
    final nextSent = totalBytesSent + (isUpload ? safeBytes : 0);
    final nextRecv = totalBytesReceived + (isUpload ? 0 : safeBytes);

    var nextLanSent = lanBytesSent;
    var nextLanRecv = lanBytesReceived;
    var nextDavSent = webdavBytesSent;
    var nextDavRecv = webdavBytesReceived;
    var nextCloudSent = cloudBytesSent;
    var nextCloudRecv = cloudBytesReceived;

    switch (entry.transportKind) {
      case SyncTransportKind.lan:
        if (isUpload) {
          nextLanSent += safeBytes;
        } else {
          nextLanRecv += safeBytes;
        }
      case SyncTransportKind.webdav:
        if (isUpload) {
          nextDavSent += safeBytes;
        } else {
          nextDavRecv += safeBytes;
        }
      case SyncTransportKind.cloud:
        if (isUpload) {
          nextCloudSent += safeBytes;
        } else {
          nextCloudRecv += safeBytes;
        }
      case SyncTransportKind.none:
      case SyncTransportKind.mock:
        break;
    }

    final nextEntries = <TrafficAuditEntry>[...recentEntries, entry];
    if (nextEntries.length > maxRecentEntries) {
      nextEntries.removeRange(0, nextEntries.length - maxRecentEntries);
    }

    final stillZeroGuaranteed =
        soloModeZeroByteGuaranteed && !(isSoloMode && safeBytes > 0);

    return TrafficAuditSnapshot(
      totalBytesSent: nextSent,
      totalBytesReceived: nextRecv,
      lanBytesSent: nextLanSent,
      lanBytesReceived: nextLanRecv,
      webdavBytesSent: nextDavSent,
      webdavBytesReceived: nextDavRecv,
      cloudBytesSent: nextCloudSent,
      cloudBytesReceived: nextCloudRecv,
      sessionStartMs: sessionStartMs,
      lastNetworkActivityMs: entry.timestampMs,
      soloModeZeroByteGuaranteed: stillZeroGuaranteed,
      recentEntries: List<TrafficAuditEntry>.unmodifiable(nextEntries),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'totalBytesSent': totalBytesSent,
    'totalBytesReceived': totalBytesReceived,
    'lanBytesSent': lanBytesSent,
    'lanBytesReceived': lanBytesReceived,
    'webdavBytesSent': webdavBytesSent,
    'webdavBytesReceived': webdavBytesReceived,
    'cloudBytesSent': cloudBytesSent,
    'cloudBytesReceived': cloudBytesReceived,
    'sessionStartMs': sessionStartMs,
    'lastNetworkActivityMs': ?lastNetworkActivityMs,
    'soloModeZeroByteGuaranteed': soloModeZeroByteGuaranteed,
    'recentEntries': recentEntries
        .map((e) => e.toJson())
        .toList(growable: false),
  };

  factory TrafficAuditSnapshot.fromJson(Map<String, dynamic> json) {
    final rawEntries = json['recentEntries'];
    final entries = <TrafficAuditEntry>[];
    if (rawEntries is List) {
      for (final item in rawEntries) {
        if (item is Map) {
          entries.add(
            TrafficAuditEntry.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return TrafficAuditSnapshot(
      totalBytesSent: _parseNonNegativeInt(json['totalBytesSent']),
      totalBytesReceived: _parseNonNegativeInt(json['totalBytesReceived']),
      lanBytesSent: _parseNonNegativeInt(json['lanBytesSent']),
      lanBytesReceived: _parseNonNegativeInt(json['lanBytesReceived']),
      webdavBytesSent: _parseNonNegativeInt(json['webdavBytesSent']),
      webdavBytesReceived: _parseNonNegativeInt(json['webdavBytesReceived']),
      cloudBytesSent: _parseNonNegativeInt(json['cloudBytesSent']),
      cloudBytesReceived: _parseNonNegativeInt(json['cloudBytesReceived']),
      sessionStartMs: _parseNonNegativeInt(json['sessionStartMs']),
      lastNetworkActivityMs: _parseNullableInt(json['lastNetworkActivityMs']),
      soloModeZeroByteGuaranteed: _parseBool(
        json['soloModeZeroByteGuaranteed'],
        fallback: true,
      ),
      recentEntries: List<TrafficAuditEntry>.unmodifiable(entries),
    );
  }
}

double _clampUnit(double value) {
  if (!value.isFinite) return 0.5;
  return value.clamp(0.0, 1.0).toDouble();
}

String _parseString(Object? raw, {String fallback = ''}) {
  if (raw == null) return fallback;
  if (raw is String) return raw;
  return fallback;
}

String? _parseNullableString(Object? raw) {
  if (raw is String) return raw;
  return null;
}

bool _parseBool(Object? raw, {bool fallback = false}) {
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  if (raw is String) {
    final lower = raw.trim().toLowerCase();
    if (lower == 'true' || lower == '1') return true;
    if (lower == 'false' || lower == '0') return false;
  }
  return fallback;
}

int _parseNonNegativeInt(Object? raw, {int fallback = 0}) {
  final value = _parseInt(raw, fallback: fallback);
  return value < 0 ? (fallback < 0 ? 0 : fallback) : value;
}

int _parseInt(Object? raw, {int fallback = 0}) {
  if (raw is int) return raw;
  if (raw is num && raw.isFinite) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim()) ?? fallback;
  return fallback;
}

int? _parseNullableInt(Object? raw) {
  if (raw == null) return null;
  if (raw is int) return raw;
  if (raw is num && raw.isFinite) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

double _parseDouble(Object? raw, {double fallback = 0.0}) {
  if (raw is double && raw.isFinite) return raw;
  if (raw is num && raw.isFinite) return raw.toDouble();
  if (raw is String) {
    final parsed = double.tryParse(raw.trim());
    if (parsed != null && parsed.isFinite) return parsed;
  }
  return fallback;
}

Set<String> _parseStringSet(Object? raw) {
  if (raw is! List) return const <String>{};
  final result = <String>{};
  for (final item in raw) {
    final s = item?.toString().trim() ?? '';
    if (s.isNotEmpty) result.add(s);
  }
  return Set<String>.unmodifiable(result);
}

List<String> _parseStringList(Object? raw) {
  if (raw is! List) return const <String>[];
  final result = <String>[];
  for (final item in raw) {
    final s = item?.toString().trim() ?? '';
    if (s.isNotEmpty) result.add(s);
  }
  return List<String>.unmodifiable(result);
}

Map<String, int> _parseStringIntMap(Object? raw) {
  if (raw is! Map) return const <String, int>{};
  final result = <String, int>{};
  for (final entry in raw.entries) {
    final key = entry.key.toString().trim();
    if (key.isEmpty) continue;
    result[key] = _parseInt(entry.value);
  }
  return Map<String, int>.unmodifiable(result);
}
