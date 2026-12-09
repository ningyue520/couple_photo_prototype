import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/couple_space_model.dart';
import '../../models/text_highlight_span.dart';
import 'cloud_sync_transport.dart';
import 'couple_sync_merge_engine.dart';
import 'couple_sync_protocol.dart';
import 'lan_realtime_transport.dart';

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

  /// 云端会话凭据安全存储只读访问器（供传输层工厂与测试共享同一安全凭据库）。
  CloudSessionCredentialStore get cloudCredentialStore => _cloudCredentialStore;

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

  bool get isLoaded => _isLoaded;
  bool get loadFailed => _loadFailed;
  bool get isStorageFrozen => _storageFrozen;
  RemoteUnbindSignal? get unverifiedRemoteUnbindSignal =>
      _unverifiedRemoteUnbindSignal;
  bool get hasActiveSpaceKey =>
      _hasActiveSpaceKey || _spaceKeyMaterial.isNotEmpty;

  /// R4：已被本地显式隔离的损坏远端源项 ID 只读视图。
  Set<String> get quarantinedRemoteSourceIds =>
      Set<String>.unmodifiable(_quarantinedRemoteSourceIds);

  /// R2：当前云端分层诊断快照（明确分离后端连通性、登录鉴权态与实时 WS 态）。
  CloudConnectionDiagnostics? get cloudDiagnostics {
    final t = _transport;
    if (t is CloudSyncTransport) return t.diagnostics;
    if (t == null &&
        isPaired &&
        _space.transportKind == SyncTransportKind.cloud) {
      return _lastCloudDiagnostics;
    }
    return null;
  }

  /// R2：当前云端就绪状态分级（非云端通道或未配对时返回 `unconfigured`）。
  CloudReadinessState get cloudReadinessState =>
      cloudDiagnostics?.readiness ?? CloudReadinessState.unconfigured;

  /// R2：云端后端公开健康检查是否可达（绝不代表已完成设备鉴权）。
  bool get isCloudBackendReachable =>
      cloudDiagnostics?.backendReachable ?? false;

  /// R2：当前设备是否已完成云端会话鉴权（通过有效令牌验活）。
  bool get isCloudAuthenticated => cloudDiagnostics?.authenticated ?? false;

  /// R2：云端实时 WebSocket 链路是否已建立并在线。
  bool get isCloudRealtimeWebSocketLive =>
      cloudDiagnostics?.realtimeWebSocketLive ?? false;

  /// R6：当前空间是否已完成绑定空间主密钥的 V2 安全纹章验真，且密钥版本匹配当前活跃版本。
  bool get isSpaceKeySafetyVerified =>
      _space.safetyVerified &&
      _space.safetyVerificationScope ==
          SafetyVerificationScope.identityAndSpaceKeyV2 &&
      _space.safetyVerificationKeyVersion == _space.spaceKeyVersion;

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

  /// 校验目标相册/照片是否允许经由同屏状态或实时弹幕向外广播给伴侣（Fail-Closed 防暗室/私享/隐藏照泄露）。
  bool _isPhotoSafeForCoViewBroadcast({
    required String photoId,
    String albumId = '',
  }) {
    final cleanPhotoId = photoId.trim();
    final cleanAlbumId = albumId.trim();
    if (LanAddressGuard.containsVaultOrTraversal(cleanPhotoId) ||
        LanAddressGuard.containsVaultOrTraversal(cleanAlbumId)) {
      return false;
    }
    if (cleanPhotoId.isNotEmpty &&
        !SyncSecurityGuard.validateTextValue(
          cleanPhotoId,
          fieldPath: 'coView.activePhotoId',
        ).isAllowed) {
      return false;
    }
    if (cleanAlbumId.isNotEmpty &&
        !SyncSecurityGuard.validateTextValue(
          cleanAlbumId,
          fieldPath: 'coView.activeAlbumId',
        ).isAllowed) {
      return false;
    }
    if (cleanAlbumId.isNotEmpty) {
      final albumMeta = _mergeEngine.albums[cleanAlbumId];
      if (albumMeta != null &&
          (albumMeta.layer == SpaceIsolationLayer.personal ||
              albumMeta.isSealedSurprise)) {
        return false;
      }
    }
    if (cleanPhotoId.isEmpty) {
      return true;
    }
    final canonical = _mergeEngine.resolveCanonicalPhotoId(cleanPhotoId);
    final photo = _mergeEngine.photos[canonical];
    if (photo != null && photo.hiddenByMemberIds.contains(_myMemberId)) {
      return false;
    }
    return isPhotoDeliverableToPartner(
      photoId: canonical,
      albumId: cleanAlbumId.isEmpty ? null : cleanAlbumId,
    );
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
    _sharedOpArchive.clear();
    _rawActivities.clear();
    _activitiesRevision++;
    _localUnboundSpaceHashes.clear();
    _consumedInviteHashes.clear();
    _consumedDeviceAuthNonces.clear();
    _consumedDeviceAuthNonceOwners.clear();
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _deadLetterOutboundOps.clear();
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;
    _recentPinTimestampsByPhoto.clear();
    _recentInboundCoViewBySender.clear();
    _expiredPendingSpaceIds.clear();
    _savedTransportMeta = const <String, dynamic>{};
    _pendingImportedBridgeState = null;
    _unverifiedRemoteUnbindSignal = null;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _quarantinedRemoteSourceIds.clear();
    _lastCloudDiagnostics = null;
    _latestCheckpoint = null;
    _coViewState = null;
    _resetCoViewDanmakuTracking();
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
        safetyVerificationScope: SafetyVerificationScope.unverified,
        safetyVerificationKeyVersion: 0,
        clearSafetyVerificationCommitmentHex: true,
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
    final me = _ensureMeMember();
    if (me.displayName == clean) return;
    final updatedMembers = _space.members
        .map((m) => m.memberId == me.memberId ? m.copyWith(displayName: clean) : m)
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);
    _notify();
    if (isPaired && hasActiveSpaceKey) {
      final now = _nowMsProvider();
      final op = _buildLocalOp(
        type: SyncOpType.spaceMetaUpdate,
        entityId: _myMemberId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'field': 'memberDisplayName',
          'memberId': _myMemberId,
          'memberDisplayName': clean,
          'updatedAtMs': now,
        },
      );
      unawaited(
        _commitLocalOp(op).catchError(
          (Object _) => MergeApplyResult(
            opId: op.opId,
            outcome: MergeApplyOutcome.staleIgnored,
            canonicalEntityId: op.entityId,
          ),
        ),
      );
    }
  }

  /// 更新伴侣在本地展示的昵称备注（仅在已配对态生效，记录本地备注标记防止冷启被远端昵称覆盖）。
  void updatePartnerDisplayNameLocal(String displayName) {
    final clean = displayName.trim();
    if (clean.isEmpty || !_space.isPaired) return;
    SyncSecurityGuard.assertSafeText(clean, fieldPath: 'partnerDisplayName');
    final partner = _space.partner;
    if (partner == null) return;
    final changed = partner.displayName != clean || !_hasLocalPartnerAlias;
    if (!changed) return;
    _hasLocalPartnerAlias = true;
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
    final diag = await queryLocalLanDiagnostics();
    return (
      host: diag.host,
      port: diag.port,
      serverRunning: diag.serverRunning,
    );
  }

  /// 查询本机局域网完整诊断信息（含默认网关、全部候选私网 IP 与模拟器 NAT 识别，绝不唤醒网络监听）。
  Future<
    ({
      String host,
      int port,
      bool serverRunning,
      String gateway,
      List<String> allLanIps,
      bool isLikelyEmulatorNat,
    })
  >
  queryLocalLanDiagnostics() async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'getLocalLanAddress',
      );
      if (raw != null) {
        _nativeChannelAvailable = true;
        final host = (raw['host'] as String?)?.trim() ?? '';
        final port = (raw['port'] as num?)?.toInt() ?? 0;
        final running = (raw['serverRunning'] as bool?) ?? false;
        final gateway =
            ((raw['gateway'] as String?) ?? (raw['gatewayIp'] as String?) ?? '')
                .trim();
        final allIps = <String>[];
        void addRawIpList(Object? rawList) {
          if (rawList is! List) return;
          for (final item in rawList) {
            final s = item?.toString().trim() ?? '';
            if (s.isNotEmpty && !allIps.contains(s)) {
              allIps.add(s);
            }
          }
        }
        addRawIpList(raw['candidateHosts']);
        addRawIpList(raw['allLanIps']);
        if (host.isNotEmpty && !allIps.contains(host)) {
          allIps.insert(0, host);
        }
        final isLikelyEmulatorNat =
            (raw['isLikelyEmulatorNat'] as bool?) ??
            ((host == '10.0.2.15' || host == '10.0.2.16') &&
                (gateway == '10.0.2.2' || gateway.isEmpty));
        return (
          host: host,
          port: port,
          serverRunning: running,
          gateway: gateway,
          allLanIps: List<String>.unmodifiable(allIps),
          isLikelyEmulatorNat: isLikelyEmulatorNat,
        );
      }
    } on MissingPluginException {
      // 无原生插件环境静默降级
    } on PlatformException {
      // 静默降级
    }
    return (
      host: '',
      port: 0,
      serverRunning: false,
      gateway: '',
      allLanIps: const <String>[],
      isLikelyEmulatorNat: false,
    );
  }

  /// 序列化非敏感双人空间状态快照（严禁包含任何空间主密钥明文或暗室路径）。
  Map<String, dynamic> exportPersistenceSnapshot() {
    final now = _nowMsProvider();
    _gcConsumedMaps(now);
    final checkpoint = _mergeEngine.createCheckpoint(
      spaceId: _space.spaceId,
      nowMs: now,
      keepRecentOpIdCount: _maxSharedOpArchiveEntries,
      mutateInMemoryState: false,
    );
    return <String, dynamic>{
      'schemaVersion': 2,
      'myMemberId': _myMemberId,
      'myDeviceId': _myDeviceId,
      'myPublicKeyB64': _myPublicKeyB64,
      'localSeq': _localSeq,
      'lastPullCursor': _lastPullCursor,
      'lastPullCursorsByTransport': <String, String>{
        for (final entry in _lastPullCursorsByTransport.entries)
          if (!entry.key.startsWith('ephemeral|')) entry.key: entry.value,
      },
      if (_quarantinedRemoteSourceIds.isNotEmpty)
        'quarantinedRemoteSourceIds':
            (_quarantinedRemoteSourceIds.toList()..sort()),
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
      if (_hasLocalPartnerAlias) 'hasLocalPartnerAlias': true,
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
        previewHashes
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty),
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
    // R5：先解析 transportMeta，便于下方对历史裸游标做严格来源校验与确定性迁移。
    final rawTransportMeta = data['transportMeta'];
    if (rawTransportMeta is Map) {
      _savedTransportMeta = Map<String, dynamic>.unmodifiable(
        Map<String, dynamic>.from(rawTransportMeta),
      );
    } else {
      _savedTransportMeta = const <String, dynamic>{};
    }

    _lastPullCursor = data['lastPullCursor'] as String?;
    _lastPullCursorsByTransport.clear();
    final effectiveSpaceId =
        (incomingSpace != null && incomingSpace.spaceId.trim().isNotEmpty)
        ? incomingSpace.spaceId.trim()
        : _space.spaceId.trim();
    final scopedPrefix = 'v2|space=$effectiveSpaceId|';

    final rawCursorsByTransport = data['lastPullCursorsByTransport'];
    if (rawCursorsByTransport is Map && rawCursorsByTransport.isNotEmpty) {
      // 第一遍先载入所有合法且属于当前 spaceId 的 V2 作用域游标，确保不被旧裸键覆盖。
      final legacyBareEntries = <MapEntry<String, String>>[];
      for (final entry in rawCursorsByTransport.entries) {
        final k = entry.key.toString().trim();
        final v = entry.value?.toString().trim() ?? '';
        if (k.isEmpty || v.isEmpty) continue;
        if (SyncRepositoryIdentityHelper.isScopedCursorBucketKey(k)) {
          if (effectiveSpaceId.isNotEmpty && k.startsWith(scopedPrefix)) {
            _lastPullCursorsByTransport[k] = v;
          }
        } else {
          legacyBareEntries.add(MapEntry<String, String>(k, v));
        }
      }
      // 第二遍对旧版裸 kind 游标严格按 transportMeta 来源校验：来源已知才迁移，来源未知直接丢弃归零。
      for (final entry in legacyBareEntries) {
        final parsedKind = SyncTransportKind.fromStorage(entry.key);
        if (parsedKind == SyncTransportKind.none ||
            parsedKind.storageValue != entry.key ||
            effectiveSpaceId.isEmpty) {
          continue;
        }
        final provenanceRepoId = _deriveProvenanceRepoIdFromMeta(
          parsedKind,
          _savedTransportMeta,
          incomingTransportKind: incomingSpace?.transportKind,
        );
        if (provenanceRepoId == null || provenanceRepoId.isEmpty) {
          continue;
        }
        final migratedKey = SyncRepositoryIdentityHelper.buildCursorBucketKey(
          spaceId: effectiveSpaceId,
          kind: parsedKind,
          repositoryIdentity: provenanceRepoId,
        );
        _lastPullCursorsByTransport.putIfAbsent(migratedKey, () => entry.value);
      }
    } else if (_lastPullCursor != null &&
        _lastPullCursor!.trim().isNotEmpty &&
        incomingSpace != null &&
        incomingSpace.transportKind != SyncTransportKind.none &&
        effectiveSpaceId.isNotEmpty) {
      final legacyVal = _lastPullCursor!.trim();
      final isShortDigits = RegExp(r'^\d{1,12}$').hasMatch(legacyVal);
      if (!(incomingSpace.transportKind == SyncTransportKind.webdav &&
          isShortDigits)) {
        final provenanceRepoId = _deriveProvenanceRepoIdFromMeta(
          incomingSpace.transportKind,
          _savedTransportMeta,
          incomingTransportKind: incomingSpace.transportKind,
        );
        if (provenanceRepoId != null && provenanceRepoId.isNotEmpty) {
          final migratedKey = SyncRepositoryIdentityHelper.buildCursorBucketKey(
            spaceId: effectiveSpaceId,
            kind: incomingSpace.transportKind,
            repositoryIdentity: provenanceRepoId,
          );
          _lastPullCursorsByTransport[migratedKey] = legacyVal;
        }
      }
    }
    if (_lastPullCursorsByTransport.isEmpty) {
      _lastPullCursor = null;
    }

    _quarantinedRemoteSourceIds.clear();
    final rawQuarantined = data['quarantinedRemoteSourceIds'];
    if (rawQuarantined is List) {
      for (final item in rawQuarantined) {
        final cleaned = item?.toString().trim() ?? '';
        if (cleaned.isNotEmpty) {
          _quarantinedRemoteSourceIds.add(cleaned);
          if (_quarantinedRemoteSourceIds.length >=
              _maxQuarantinedRemoteSourceIds) {
            break;
          }
        }
      }
    }
    _lastAcceptedChallengeCode =
        (data['lastAcceptedChallengeCode'] as String?)?.trim() ?? '';

    if (incomingSpace != null) {
      // P2-1: 冷启恢复快照绝不继承陈旧伴侣设备在线态，仅本机当前设备默认在线。
      final normalizedMembers = incomingSpace.members
          .map(
            (m) => m.copyWith(
              devices: m.devices
                  .map(
                    (d) => d.copyWith(
                      isCurrentDevice: d.deviceId == _myDeviceId,
                      isOnline: d.deviceId == _myDeviceId,
                    ),
                  )
                  .toList(growable: false),
            ),
          )
          .toList(growable: false);
      _space = incomingSpace.copyWith(members: normalizedMembers);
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
    _hasLocalPartnerAlias = data['hasLocalPartnerAlias'] == true;
    final rawCheckpoint = data['checkpoint'];
    if (rawCheckpoint is Map) {
      final cp = SyncCheckpoint.fromJson(Map<String, dynamic>.from(rawCheckpoint));
      _mergeEngine.restoreFromCheckpoint(cp);
      _latestCheckpoint = cp;
      final restoredNames = _mergeEngine.memberDisplayNames;
      if (restoredNames.isNotEmpty && !_hasLocalPartnerAlias) {
        final myName = _space.me?.displayName ?? '我';
        final updatedMembers = _space.members
            .map((m) {
              if (m.memberId == _myMemberId) return m;
              final rawName = restoredNames[m.memberId]?.trim() ?? '';
              if (rawName.isEmpty ||
                  !SyncSecurityGuard.validateTextValue(
                    rawName,
                    fieldPath: 'memberDisplayName',
                  ).isAllowed) {
                return m;
              }
              return m.copyWith(
                displayName: _resolveSafePartnerDisplayName(
                  rawName,
                  myDisplayName: myName,
                ),
              );
            })
            .toList(growable: false);
        _space = _space.copyWith(members: updatedMembers);
      }
    }
    final beforeCoalesceCount = _pendingOutboundOps.length;
    _coalescePendingOutboundQueue();
    if (_pendingOutboundOps.length < beforeCoalesceCount) {
      _schedulePersist();
    }
    _gcConsumedMaps(_nowMsProvider());
    _expireStalePendingPairingIfNeeded(notify: false);
    _seedKnownMemberDevicesToEngine();
    _syncMemberDevicesFromEngine(const <SyncOp>[]);
  }

  /// 冷启动从原生私有磁盘恢复双人空间状态与 Keystore 主密钥（单人态零网络唤醒）。
  Future<bool> load() async {
    if (_disposed) return false;
    var exists = false;
    var recoveredFromCorruptOrTombstone = false;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'loadCoupleSpaceSnapshot',
      );
      _nativeChannelAvailable = true;
      _nativeCryptoChannelAvailable = true;
      exists = (raw?['exists'] as bool?) ?? false;
      final jsonStr = (raw?['json'] as String?)?.trim() ?? '';
      if (exists && jsonStr.isNotEmpty) {
        try {
          final decoded = jsonDecode(jsonStr);
          if (decoded is Map) {
            importPersistenceSnapshot(Map<String, dynamic>.from(decoded));
            await _expireStalePendingPairingIfNeededAsync(notify: false);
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
        } on PairingExclusiveLockException {
          // 磁盘快照落入墓碑或冲突态时安全回落单人离线并清理孤儿锁，绝不永久置 _loadFailed=true 死锁落盘。
          recoveredFromCorruptOrTombstone = true;
          final meOnly = _ensureMeMember();
          _spaceKeyMaterial = '';
          _hasActiveSpaceKey = false;
          _activePendingInvite = null;
          _space = _space.copyWith(
            spaceId: 'solo_$_myMemberId',
            members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
            pairingState: CouplePairingState.solo,
            spaceKeyId: '',
            spaceKeyFingerprint: '',
            safetyEmblems: const <SafetySealEmblem>[],
            safetyVerified: false,
            safetyVerificationScope: SafetyVerificationScope.unverified,
            safetyVerificationKeyVersion: 0,
            clearSafetyVerificationCommitmentHex: true,
            syncStatus: CoupleSyncStatus.soloOffline,
            transportKind: SyncTransportKind.none,
            clearExclusiveBindingLock: true,
            clearPendingInviteMeta: true,
          );
          await _tryNativeForceResetOrphanLock(reason: 'tombstone_snapshot_load');
        } on FormatException {
          // 损坏 JSON 快照同样降级为单人离线且保持可落盘自愈。
          recoveredFromCorruptOrTombstone = true;
        }
      }
      await _reconcileNativeExclusiveBindingLockOnLoad();
      _loadFailed = false;
      _isLoaded = true;
      if (recoveredFromCorruptOrTombstone && enableDiskPersistence) {
        await flushChanges();
      }
      if (!_disposed) {
        notifyListeners();
      }
      return exists;
    } on MissingPluginException {
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      _loadFailed = false;
      _isLoaded = true;
      return false;
    } on PlatformException {
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      await _reconcileNativeExclusiveBindingLockOnLoad();
      _loadFailed = true;
      _isLoaded = true;
      return false;
    } catch (_) {
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      await _reconcileNativeExclusiveBindingLockOnLoad();
      _loadFailed = false;
      _isLoaded = true;
      return false;
    }
  }

  bool get _hasPendingRemoteProjections =>
      _remoteProjectionBuildsInFlight > 0 ||
      _remoteProjectionRevision != _persistedRemoteProjectionRevision;

  Future<bool> _ensureRemoteProjectionsPersisted() {
    if (_remoteProjectionBuildsInFlight > 0) return Future.value(false);
    final persist = onPersistRemoteProjections;
    final revision = _remoteProjectionRevision;
    if (revision == _persistedRemoteProjectionRevision) {
      return Future.value(true);
    }
    if (persist == null) return Future.value(false);
    final existing = _remoteProjectionWriteInFlight;
    if (existing != null) return existing;
    return _remoteProjectionWriteInFlight = Future<bool>.sync(persist)
        .then((saved) {
          if (!saved ||
              _disposed ||
              !identical(persist, onPersistRemoteProjections) ||
              revision != _remoteProjectionRevision ||
              _remoteProjectionBuildsInFlight > 0) {
            return false;
          }
          _persistedRemoteProjectionRevision = revision;
          return true;
        }, onError: (Object _, StackTrace _) => false)
        .whenComplete(() {
          _remoteProjectionWriteInFlight = null;
        });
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
    if (_hasPendingRemoteProjections) {
      if (!await _ensureRemoteProjectionsPersisted() ||
          _disposed ||
          _loadFailed ||
          _storageFrozen ||
          _hasPendingRemoteProjections) {
        return false;
      }
    }
    try {
      final payloadJson = jsonEncode(exportPersistenceSnapshot());
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'saveCoupleSpaceSnapshot',
        <String, Object?>{'json': payloadJson},
      );
      _nativeChannelAvailable = true;
      _nativeCryptoChannelAvailable = true;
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
  StreamSubscription<AuthenticatedCoViewSignal>? _authCoViewSub;
  StreamSubscription<SyncTransportTrafficEvent>? _trafficSub;
  StreamSubscription<SyncTransportConnectionState>? _connStateSub;
  StreamSubscription<List<SyncPeerPresence>>? _peersSub;
  StreamSubscription<RemoteUnbindSignal>? _remoteUnbindSub;
  StreamSubscription<RemoteUnbindSignal>? _unverifiedUnbindSub;
  StreamSubscription<LanAuthDiagnosticEvent>? _authDiagnosticSub;
  StreamSubscription<LanPeerConnectionEvent>? _lanPeerConnSub;
  StreamSubscription<CloudConnectionDiagnostics>? _cloudDiagnosticsSub;
  CloudConnectionDiagnostics? _lastCloudDiagnostics;
  String? _lastTransportDiagnosticError;
  int _pendingPairingGeneration = 0;
  bool _hasLocalPartnerAlias = false;

  /// 断网或传输未就绪时积压的待发加密操作队列。
  final List<SyncOp> _pendingOutboundOps = <SyncOp>[];

  /// 近期已提交的共享层操作归档（供 LAN `sync_hello` 互拉增量补发，上限 2048 条）。
  final List<SyncOp> _sharedOpArchive = <SyncOp>[];
  static const int _maxSharedOpArchiveEntries = 2048;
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
  bool isOpPendingOutbound(String opId) {
    final cleanId = opId.trim();
    if (cleanId.isEmpty) return false;
    return _pendingOutboundOps.any((op) => op.opId == cleanId);
  }
  bool _lastRemoteCapsuleDeliveredLive = false;
  bool get lastRemoteCapsuleDeliveredLive => _lastRemoteCapsuleDeliveredLive;
  TrafficAuditSnapshot get trafficAudit => _trafficAudit;
  CoViewState? get coViewState => _coViewState;
  SyncCheckpoint? get latestCheckpoint => _latestCheckpoint;
  String? get attentionReason => _attentionReason;
  bool get nativeChannelAvailable => _nativeChannelAvailable;
  bool get hasOrphanNativeBindingLock => _orphanNativeLockDetected;
  String get orphanNativeLockSpaceIdHash => _orphanNativeLockSpaceIdHash;
  List<SyncPeerPresence> get discoveredPeers => _discoveredPeers;
  CoupleSyncTransport? get activeTransport => _transport;
  MethodChannel get syncChannel => _syncChannel;

  /// 透传当前传输层的真实可读连接诊断（如时钟偏移 CLOCK_SKEW、对端不可达、认证失败等）。
  /// 建连失败后即使底层 `_transport` 已被清理，仍保留本次会话级错误快照直至成功连通。
  String? get lastTransportDiagnosticMessage {
    final t = _transport;
    if (t is LanRealtimeTransport) {
      final raw = t.lastConnectError?.trim() ?? '';
      if (raw.isNotEmpty) {
        return formatTransportErrorMessage(raw);
      }
    }
    final cached = _lastTransportDiagnosticError?.trim() ?? '';
    if (cached.isNotEmpty) {
      return cached;
    }
    return _attentionReason;
  }

  /// 全量双人交换日记引用的有效本地语音文件名集合（供冷启 3 秒孤儿语音 GC 与单槽覆写防误删白名单使用）。
  Set<String> get allReferencedExchangeVoiceFileNames {
    final result = <String>{};
    for (final entry in _mergeEngine.allDiaryEntries) {
      final raw = entry.voiceBlobHash.trim();
      if (raw.isEmpty) continue;
      final normalized = raw.replaceAll('\\', '/').split('/').last.trim();
      if (normalized.isNotEmpty &&
          !LanAddressGuard.containsVaultOrTraversal(normalized)) {
        result.add(normalized);
        result.add(normalized.toLowerCase());
      }
    }
    return Set<String>.unmodifiable(result);
  }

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

  /// 永不崩溃获取当前「我」成员实体：即使异常快照缺失 me 也自动兜底构造，杜绝 `_space.me!` 空指针崩溃。
  CoupleMember _ensureMeMember() {
    final existing = _space.me;
    if (existing != null) return existing;
    final now = _nowMsProvider();
    final fallbackDevice = SyncDevice(
      deviceId: _myDeviceId,
      memberId: _myMemberId,
      deviceName: '我的设备',
      formFactor: DeviceFormFactor.phone,
      publicKeyB64: _myPublicKeyB64,
      addedAtMs: now,
      lastSeenAtMs: now,
      isCurrentDevice: true,
      isOnline: true,
      appVersion: '11.2.0',
    );
    return CoupleMember(
      memberId: _myMemberId,
      role: CoupleMemberRole.me,
      displayName: '我',
      identityPublicKeyB64: _myPublicKeyB64,
      joinedAtMs: now,
      safetyVerified: false,
      devices: <SyncDevice>[fallbackDevice],
    );
  }

  bool _hasActiveUnexpiredPendingPairing() {
    if (_space.pairingState != CouplePairingState.pairingPending) return false;
    final meta = _space.pendingInviteMeta;
    if (meta == null) return false;
    return !meta.isExpiredAt(_nowMsProvider());
  }

  /// 判断当前是否属于「本地未绑定/状态不一致，但原生硬件排他锁残留拦截」异常。
  bool isOrphanHardwareLockConflict([PairingExclusiveLockException? error]) {
    if (_orphanNativeLockDetected && !isPaired) return true;
    if (!isPaired &&
        error != null &&
        error.code == PairingExclusiveLockCode.alreadyPaired) {
      return true;
    }
    if (!isPaired &&
        error != null &&
        error.code == PairingExclusiveLockCode.notPendingPairing &&
        error.message.contains('硬件排他锁')) {
      return true;
    }
    return false;
  }

  /// 一键强制清理孤儿原生硬件排他锁与本地残留锁定态，立即落盘恢复干净的单人可配对态。
  /// 优先调用原生 `forceResetOrphanExclusiveBindingLock`（避免破坏解绑墓碑密钥），清完后强制二次核验原生锁状态。
  Future<bool> forceResetOrphanBindingLock() async {
    if (_disposed) return false;
    final oldSpaceId = _space.spaceId.trim();
    if (_transport != null) {
      await disconnectTransport(disposeTransport: true);
    }
    if (oldSpaceId.isNotEmpty && !oldSpaceId.startsWith('solo_')) {
      await clearPersistedCloudSession(spaceId: oldSpaceId);
      await _tryNativeClearSpaceKey(oldSpaceId);
    }
    final cleared = await _tryNativeForceResetOrphanLock(
      reason: 'user_force_reset_orphan_lock',
    );
    var stillLocked = !cleared;
    String remainingHash = _orphanNativeLockSpaceIdHash;
    if (cleared) {
      try {
        final recheck = await _syncChannel.invokeMapMethod<Object?, Object?>(
          'getExclusiveBindingLock',
        );
        if (recheck != null) {
          stillLocked = recheck['locked'] == true;
          remainingHash = (recheck['spaceIdHash'] as String?)?.trim() ?? '';
        } else {
          stillLocked = false;
        }
      } on MissingPluginException {
        stillLocked = false;
      } on PlatformException {
        stillLocked = true;
      }
    }

    if (stillLocked) {
      _orphanNativeLockDetected = true;
      _orphanNativeLockSpaceIdHash = remainingHash;
      _attentionReason = '原生硬件排他锁暂未释放，请稍后重试清除异常残留锁';
      _notify();
      return false;
    }

    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _unverifiedRemoteUnbindSignal = null;
    _lastTransportDiagnosticError = null;
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    _attentionReason = null;
    _loadFailed = false;
    _hasLocalPartnerAlias = false;
    _pendingPairingGeneration += 1;
    final meOnly = _ensureMeMember();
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
      safetyVerificationScope: SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
      syncStatus: CoupleSyncStatus.soloOffline,
      transportKind: SyncTransportKind.none,
      clearExclusiveBindingLock: true,
      clearPendingInviteMeta: true,
    );
    _notify();
    if (enableDiskPersistence) {
      await flushChanges();
    }
    return true;
  }

  /// 当前活跃传输通道是否已真实连上至少 1 个对端设备（绝不把 0 对端监听误报为已连通）。
  bool get hasLiveConnectedPeer {
    if (!isPaired) return false;
    final t = _transport;
    if (t == null) return false;
    if (t is LanRealtimeTransport) {
      return t.hasConnectedPeer;
    }
    if (t.kind == SyncTransportKind.mock) {
      return t.connectionState.isReadyForTransfer;
    }
    if (t.kind == SyncTransportKind.cloud) {
      if (t is CloudSyncTransport) {
        if (!t.isAuthenticated || !t.isRealtimeWebSocketLive) {
          return false;
        }
      }
      if (!t.connectionState.isReadyForTransfer) return false;
      return _discoveredPeers.any(
            (p) => p.isOnline && p.deviceId != _myDeviceId,
          ) ||
          (_space.partner?.hasAnyOnlineDevice ?? false);
    }
    return false;
  }

  /// R2：作为房主在云端注册授权房间（获取设备令牌并安全落盘，同时立即拉起已鉴权云端会话）。
  Future<CloudPairingResult?> enrollCloudHostRoom({
    required String cloudBaseUrl,
    required CoupleSyncTransport Function() transportFactory,
    int ttlSeconds = 600,
  }) async {
    if (_disposed || !isPaired) return null;
    final cleanUrl = cloudBaseUrl.trim();
    if (cleanUrl.isEmpty) return null;

    final currentDev = _ensureMeMember().findDevice(_myDeviceId);
    final config = SyncTransportConfig(
      spaceId: _space.spaceId,
      memberId: _myMemberId,
      deviceId: _myDeviceId,
      deviceName: currentDev?.deviceName ?? '我的设备',
      endpointUrl: cleanUrl,
      cloudBaseUrl: cleanUrl,
      bandwidthPolicy: _space.bandwidthPolicy,
      extra: <String, Object?>{
        if (_space.partner?.memberId.trim().isNotEmpty == true)
          'partnerMemberId': _space.partner!.memberId.trim(),
      },
    );

    final rawTransport = transportFactory();
    if (rawTransport is! CloudSyncTransport) {
      unawaited(rawTransport.dispose().catchError((Object _) {}));
      return CloudPairingResult.failure(
        errorCode: 'invalid_transport_type',
        errorMessage: '云端授权需要 CloudSyncTransport 实例',
      );
    }
    final cloudTransport = rawTransport;

    // 第 1 步：初始化并校验云端基地址与基础配置（未鉴权时返回 false 但保留 _baseUri/_config）。
    await cloudTransport.connect(config);
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    if (!cloudTransport.isConfigured) {
      _lastCloudDiagnostics = cloudTransport.diagnostics;
      _lastTransportDiagnosticError = formatTransportErrorMessage(
        cloudTransport.diagnostics.lastErrorMessage ?? '云端服务地址不符合安全规范',
      );
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      _notify();
      return CloudPairingResult.failure(
        errorCode:
            cloudTransport.diagnostics.lastErrorCode ?? 'invalid_endpoint',
        errorMessage: _lastTransportDiagnosticError,
      );
    }

    // 第 2 步：以零明文摘要创建 10 分钟云端授权房间（由 transport 自动持久化返回令牌）。
    final seal = await resolveActiveSafetySeal();
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    final emblemHash = _deriveCloudRoomEmblemHash(seal);
    final handshakeCipher = base64Url
        .encode(
          utf8.encode(
            SyncCryptoHelper.sha256Hex(
              'cloud_host:${_space.spaceId}:$_myMemberId:$_myDeviceId:$emblemHash',
            ),
          ),
        )
        .replaceAll('=', '');

    final res = await cloudTransport.createPairingRoom(
      identityPublicKeyB64: _myPublicKeyB64,
      handshakeCiphertextB64: handshakeCipher,
      securityEmblemHash: emblemHash,
      ttlSeconds: ttlSeconds,
    );
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    if (!res.ok) {
      _lastCloudDiagnostics = cloudTransport.diagnostics;
      _lastTransportDiagnosticError = formatTransportErrorMessage(
        res.errorMessage ?? res.errorCode ?? '创建云端授权房间失败',
      );
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      _notify();
      return res;
    }

    final issuedTokens = res.tokens;
    if (issuedTokens != null &&
        issuedTokens.accessToken.isNotEmpty &&
        issuedTokens.refreshToken.isNotEmpty) {
      final normalizedUrl =
          SyncRepositoryIdentityHelper.normalizeEndpointUrl(cleanUrl) ??
          cleanUrl;
      await _cloudCredentialStore.save(
        CloudStoredSession(
          spaceId: _space.spaceId,
          memberId: _myMemberId,
          deviceId: _myDeviceId,
          baseUrl: normalizedUrl,
          accessToken: issuedTokens.accessToken,
          refreshToken: issuedTokens.refreshToken,
          accessTokenExpiresAtMs: issuedTokens.accessTokenExpiresAtMs,
          refreshTokenExpiresAtMs: issuedTokens.refreshTokenExpiresAtMs,
        ),
      );
    }

    final connectConfig = SyncTransportConfig(
      spaceId: config.spaceId,
      memberId: config.memberId,
      deviceId: config.deviceId,
      deviceName: config.deviceName,
      endpointUrl: config.endpointUrl,
      cloudBaseUrl: config.cloudBaseUrl,
      sessionToken: issuedTokens?.accessToken,
      bandwidthPolicy: config.bandwidthPolicy,
      extra: <String, Object?>{
        ...config.extra,
        if (issuedTokens != null && issuedTokens.refreshToken.isNotEmpty)
          'refreshToken': issuedTokens.refreshToken,
        if (issuedTokens != null && issuedTokens.accessTokenExpiresAtMs > 0)
          'accessTokenExpiresAtMs': issuedTokens.accessTokenExpiresAtMs,
        if (issuedTokens != null && issuedTokens.refreshTokenExpiresAtMs > 0)
          'refreshTokenExpiresAtMs': issuedTokens.refreshTokenExpiresAtMs,
      },
    );
    if (_unverifiedRemoteUnbindSignal == null && !_orphanNativeLockDetected) {
      _attentionReason = null;
    }
    await connectTransport(cloudTransport, configOverride: connectConfig);
    return res;
  }

  /// R2：凭短码加入云端授权房间（自动安全落盘令牌并立即建立已鉴权云端会话）。
  Future<CloudPairingResult?> joinCloudPairingRoom({
    required String cloudBaseUrl,
    required String roomCode,
    required CoupleSyncTransport Function() transportFactory,
    String joinMode = 'partner',
  }) async {
    if (_disposed || !isPaired) return null;
    final cleanUrl = cloudBaseUrl.trim();
    final cleanCode = roomCode.trim().toUpperCase();
    if (cleanUrl.isEmpty || cleanCode.isEmpty) return null;

    final currentDev = _ensureMeMember().findDevice(_myDeviceId);
    final config = SyncTransportConfig(
      spaceId: _space.spaceId,
      memberId: _myMemberId,
      deviceId: _myDeviceId,
      deviceName: currentDev?.deviceName ?? '我的设备',
      endpointUrl: cleanUrl,
      cloudBaseUrl: cleanUrl,
      bandwidthPolicy: _space.bandwidthPolicy,
      extra: <String, Object?>{
        if (_space.partner?.memberId.trim().isNotEmpty == true)
          'partnerMemberId': _space.partner!.memberId.trim(),
      },
    );

    final rawTransport = transportFactory();
    if (rawTransport is! CloudSyncTransport) {
      unawaited(rawTransport.dispose().catchError((Object _) {}));
      return CloudPairingResult.failure(
        errorCode: 'invalid_transport_type',
        errorMessage: '云端授权需要 CloudSyncTransport 实例',
      );
    }
    final cloudTransport = rawTransport;

    await cloudTransport.connect(config);
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    if (!cloudTransport.isConfigured) {
      _lastCloudDiagnostics = cloudTransport.diagnostics;
      _lastTransportDiagnosticError = formatTransportErrorMessage(
        cloudTransport.diagnostics.lastErrorMessage ?? '云端服务地址不符合安全规范',
      );
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      _notify();
      return CloudPairingResult.failure(
        errorCode:
            cloudTransport.diagnostics.lastErrorCode ?? 'invalid_endpoint',
        errorMessage: _lastTransportDiagnosticError,
      );
    }

    final seal = await resolveActiveSafetySeal();
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    final emblemHash = _deriveCloudRoomEmblemHash(seal);
    final handshakeCipher = base64Url
        .encode(
          utf8.encode(
            SyncCryptoHelper.sha256Hex(
              'cloud_join:${_space.spaceId}:$_myMemberId:$_myDeviceId:$cleanCode:$emblemHash',
            ),
          ),
        )
        .replaceAll('=', '');

    final res = await cloudTransport.joinPairingRoom(
      roomCode: cleanCode,
      identityPublicKeyB64: _myPublicKeyB64,
      handshakeCiphertextB64: handshakeCipher,
      securityEmblemHash: emblemHash,
      joinMode: joinMode,
    );
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    if (!res.ok) {
      _lastCloudDiagnostics = cloudTransport.diagnostics;
      _lastTransportDiagnosticError = formatTransportErrorMessage(
        res.errorMessage ?? res.errorCode ?? '加入云端授权房间失败',
      );
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      _notify();
      return res;
    }

    final issuedTokens = res.tokens;
    if (issuedTokens != null &&
        issuedTokens.accessToken.isNotEmpty &&
        issuedTokens.refreshToken.isNotEmpty) {
      final normalizedUrl =
          SyncRepositoryIdentityHelper.normalizeEndpointUrl(cleanUrl) ??
          cleanUrl;
      await _cloudCredentialStore.save(
        CloudStoredSession(
          spaceId: _space.spaceId,
          memberId: _myMemberId,
          deviceId: _myDeviceId,
          baseUrl: normalizedUrl,
          accessToken: issuedTokens.accessToken,
          refreshToken: issuedTokens.refreshToken,
          accessTokenExpiresAtMs: issuedTokens.accessTokenExpiresAtMs,
          refreshTokenExpiresAtMs: issuedTokens.refreshTokenExpiresAtMs,
        ),
      );
    }

    final connectConfig = SyncTransportConfig(
      spaceId: config.spaceId,
      memberId: config.memberId,
      deviceId: config.deviceId,
      deviceName: config.deviceName,
      endpointUrl: config.endpointUrl,
      cloudBaseUrl: config.cloudBaseUrl,
      sessionToken: issuedTokens?.accessToken,
      bandwidthPolicy: config.bandwidthPolicy,
      extra: <String, Object?>{
        ...config.extra,
        if (issuedTokens != null && issuedTokens.refreshToken.isNotEmpty)
          'refreshToken': issuedTokens.refreshToken,
        if (issuedTokens != null && issuedTokens.accessTokenExpiresAtMs > 0)
          'accessTokenExpiresAtMs': issuedTokens.accessTokenExpiresAtMs,
        if (issuedTokens != null && issuedTokens.refreshTokenExpiresAtMs > 0)
          'refreshTokenExpiresAtMs': issuedTokens.refreshTokenExpiresAtMs,
      },
    );
    if (_unverifiedRemoteUnbindSignal == null && !_orphanNativeLockDetected) {
      _attentionReason = null;
    }
    await connectTransport(cloudTransport, configOverride: connectConfig);
    return res;
  }

  /// R2：清理当前活跃云端通道与安全存储中持久化的云端会话凭据。
  Future<void> clearPersistedCloudSession({String? spaceId}) async {
    final targetSpaceId = (spaceId ?? _space.spaceId).trim();
    final active = _transport;
    if (active is CloudSyncTransport) {
      try {
        await active.clearPersistedSession(
          spaceId: targetSpaceId.isNotEmpty ? targetSpaceId : null,
        );
      } catch (_) {}
    }
    if (targetSpaceId.isNotEmpty) {
      try {
        await _cloudCredentialStore.clear(spaceId: targetSpaceId);
      } catch (_) {}
    }
    if (targetSpaceId.isEmpty || targetSpaceId == _space.spaceId) {
      _lastCloudDiagnostics = null;
    }
  }

  String _deriveCloudRoomEmblemHash(BoundSafetyEmblemSeal? seal) {
    if (seal != null && seal.commitmentHex.trim().isNotEmpty) {
      return SyncCryptoHelper.sha256Hex(seal.commitmentHex.trim());
    }
    final codes = _space.safetyEmblems.map((e) => e.code).join('|');
    if (codes.isNotEmpty) {
      return SyncCryptoHelper.sha256Hex('${_space.spaceId}|$codes');
    }
    return SyncCryptoHelper.sha256Hex('${_space.spaceId}|$_myPublicKeyB64');
  }

  /// 真实同屏人数：本机 1 + 在线参与同屏的对端数；未真实连通对端时恒为 1（绝不硬编码假 2 端）。
  int get activeCoViewParticipantCount {
    if (!isPaired || !hasLiveConnectedPeer) return 1;
    final state = _coViewState;
    if (state == null) return 1;
    final participants = <String>{
      _myDeviceId,
      for (final id in state.participantDeviceIds)
        if (id.trim().isNotEmpty) id.trim(),
    };
    if (state.isFollowing && state.leaderDeviceId.trim().isNotEmpty) {
      participants.add(state.leaderDeviceId.trim());
    }
    return participants.length;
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

  /// V11.2 使用空间主密钥加密媒体分片/缩略图/语音字节（优先走原生 Keystore AES-256-GCM，支持冷启动零明文驻留）。
  Future<Uint8List?> encryptMediaBlob({
    required String blobHash,
    required Uint8List plainBytes,
  }) async {
    if (!isPaired || !hasActiveSpaceKey || plainBytes.isEmpty) {
      return null;
    }
    final canonicalBlobSha = canonicalChunkBlobHash(blobHash);
    if (canonicalBlobSha.isEmpty) return null;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'encryptChunk',
        <String, Object?>{
          'spaceId': _space.spaceId,
          'keyVersion': _space.spaceKeyVersion,
          'blobSha256': canonicalBlobSha,
          'blobHash': canonicalBlobSha,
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
      blobHash: canonicalBlobSha,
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
    final canonicalBlobSha = canonicalChunkBlobHash(blobHash);
    if (canonicalBlobSha.isEmpty) return null;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'decryptChunk',
        <String, Object?>{
          'spaceId': _space.spaceId,
          'keyVersion': _space.spaceKeyVersion,
          'blobSha256': canonicalBlobSha,
          'blobHash': canonicalBlobSha,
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
        blobHash: canonicalBlobSha,
        keyVersion: _space.spaceKeyVersion,
      );
    } on SyncEnvelopeAuthException {
      // 兼容旧纯内存测试用原始逻辑键密封的密文
      if (canonicalBlobSha != blobHash.trim()) {
        try {
          return SyncCryptoHelper.openBlob(
            sealedBytes: encryptedBytes,
            spaceKeyMaterial: _spaceKeyMaterial,
            blobHash: blobHash.trim(),
            keyVersion: _space.spaceKeyVersion,
          );
        } on SyncEnvelopeAuthException {
          return null;
        }
      }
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
    var kind = _space.transportKind;
    if (kind == SyncTransportKind.none) {
      if (!factories.containsKey(SyncTransportKind.lan)) {
        return false;
      }
      kind = SyncTransportKind.lan;
    }
    final factory = factories[kind];
    if (factory == null) return false;
    final meta = _savedTransportMeta;
    final currentDev = _space.me?.findDevice(_myDeviceId);
    final savedWebdavUrl =
        ((meta['webdavUrl'] as String?) ??
                (meta['webdavBaseUrl'] as String?) ??
                (kind == SyncTransportKind.webdav
                    ? meta['endpointUrl'] as String?
                    : null))
            ?.trim();
    final savedCloudUrl =
        ((meta['cloudUrl'] as String?) ??
                (meta['cloudBaseUrl'] as String?) ??
                (kind == SyncTransportKind.cloud
                    ? meta['endpointUrl'] as String?
                    : null))
            ?.trim();
    final savedEndpoint = switch (kind) {
      SyncTransportKind.webdav => savedWebdavUrl,
      SyncTransportKind.cloud => savedCloudUrl,
      _ => (meta['endpointUrl'] as String?)?.trim(),
    };
    final savedWebdavUser =
        ((meta['webdavUsername'] as String?) ??
                (meta['webdavUser'] as String?))
            ?.trim();
    final savedWebdavRoot =
        ((meta['webdavRootPath'] as String?) ??
                (meta['webdavRoot'] as String?) ??
                '/withyou_sync')
            .trim();
    final partnerMemberId =
        _space.partner?.memberId.trim().takeIfNotEmpty ??
        (meta['partnerMemberId'] as String?)?.trim().takeIfNotEmpty;
    final savedCandidateHosts = _extractSavedLanCandidateHosts(meta);
    final config = SyncTransportConfig(
      spaceId: _space.spaceId,
      memberId: _myMemberId,
      deviceId: _myDeviceId,
      deviceName: currentDev?.deviceName ?? '我的设备',
      lanHost: (meta['lanHost'] as String?)?.trim(),
      lanPort: (meta['lanPort'] as num?)?.toInt(),
      lanCandidateHosts: savedCandidateHosts,
      endpointUrl: savedEndpoint?.isNotEmpty == true ? savedEndpoint : null,
      webdavBaseUrl: savedWebdavUrl?.isNotEmpty == true ? savedWebdavUrl : null,
      webdavUsername:
          savedWebdavUser?.isNotEmpty == true ? savedWebdavUser : null,
      webdavRootPath:
          savedWebdavRoot.isNotEmpty ? savedWebdavRoot : '/withyou_sync',
      cloudBaseUrl: savedCloudUrl?.isNotEmpty == true ? savedCloudUrl : null,
      bandwidthPolicy: _space.bandwidthPolicy,
      extra: <String, Object?>{
        'partnerMemberId': ?partnerMemberId,
        if (savedWebdavRoot.isNotEmpty) 'webdavRootPath': savedWebdavRoot,
        if (savedWebdavRoot.isNotEmpty) 'webdavRoot': savedWebdavRoot,
        if (savedWebdavUser != null && savedWebdavUser.isNotEmpty)
          'webdavUser': savedWebdavUser,
        if (meta['webdavPresetId'] is String)
          'webdavPresetId': meta['webdavPresetId'],
        if (meta['allowPrivateLanHttps'] is bool)
          'allowPrivateLanHttps': meta['allowPrivateLanHttps'],
      },
    );
    return connectTransport(factory(), configOverride: config);
  }

  /// 配对完成后自动复用/建立局域网同步通道、持久化 `transportKind = lan` 并触发首次存量相册补推。
  ///
  /// 支持多候选私网 IP（含手机个人热点子网与多网卡地址）顺序探测，并在配对刚完成后的切通道瞬态
  /// 进行短暂重试，消除发起方清空临时配对 token 窗口造成的连接假失败。
  Future<bool> autoConnectLanAfterPairing({
    String? peerHost,
    int? peerPort,
    List<String>? candidateHosts,
    LanRealtimeTransport? existingTransport,
  }) async {
    if (!isPaired || _disposed) return false;
    final validPort =
        (peerPort != null && peerPort >= 1024 && peerPort <= 65535)
        ? peerPort
        : null;
    final hostsToTry = <String>[];
    final primaryHost = peerHost?.trim() ?? '';
    if (primaryHost.isNotEmpty &&
        LanAddressGuard.isAllowedLanAddress(primaryHost)) {
      hostsToTry.add(primaryHost);
    }
    if (candidateHosts != null) {
      for (final raw in candidateHosts) {
        final h = raw.trim();
        if (h.isNotEmpty &&
            !hostsToTry.contains(h) &&
            LanAddressGuard.isAllowedLanAddress(h)) {
          hostsToTry.add(h);
        }
      }
    }
    final hasPeerEndpoint = hostsToTry.isNotEmpty && validPort != null;
    final currentDev = _space.me?.findDevice(_myDeviceId);
    final transport =
        existingTransport ??
        (_transport is LanRealtimeTransport
            ? _transport as LanRealtimeTransport
            : LanRealtimeTransport.live(channel: _syncChannel));
    transport.clearExpectedPairingAckGuard();

    var ok = false;
    var connectedHost = '';
    if (hasPeerEndpoint) {
      for (var attempt = 0; attempt < 2 && isPaired && !_disposed; attempt++) {
        for (final host in hostsToTry) {
          if (!isPaired || _disposed) return false;
          final cfg = SyncTransportConfig(
            spaceId: _space.spaceId,
            memberId: _myMemberId,
            deviceId: _myDeviceId,
            deviceName: currentDev?.deviceName ?? '我的设备',
            lanHost: host,
            lanPort: validPort,
            lanCandidateHosts: hostsToTry,
            bandwidthPolicy: _space.bandwidthPolicy,
          );
          final res = await connectTransport(transport, configOverride: cfg);
          if (res && transport.hasConnectedPeer) {
            ok = true;
            connectedHost = host;
            break;
          }
          if (res) {
            ok = true;
          }
        }
        if (transport.hasConnectedPeer) break;
        if (attempt == 0 && isPaired && !_disposed) {
          // 容忍发起方从临时配对监听切换至正式 HMAC 通道的短暂窗口。
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
      }
    }

    if (!ok && isPaired && !_disposed) {
      // 直连对端暂不可达时（如跨子网或对端正在切换监听），自动回退为本地 NSD 监听等待自动建连。
      final listenOnlyConfig = SyncTransportConfig(
        spaceId: _space.spaceId,
        memberId: _myMemberId,
        deviceId: _myDeviceId,
        deviceName: currentDev?.deviceName ?? '我的设备',
        bandwidthPolicy: _space.bandwidthPolicy,
      );
      ok = await connectTransport(transport, configOverride: listenOnlyConfig);
    }

    if (ok && isPaired && !_disposed) {
      if (connectedHost.isNotEmpty &&
          validPort != null &&
          transport.hasConnectedPeer) {
        rememberTransportMeta(<String, dynamic>{
          ..._savedTransportMeta,
          'lanHost': connectedHost,
          'lanPort': validPort,
          if (hostsToTry.isNotEmpty) 'lanCandidateHosts': hostsToTry,
        });
      }
      if (_space.transportKind != SyncTransportKind.lan) {
        _space = _space.copyWith(transportKind: SyncTransportKind.lan);
        _notify();
      }
      onRequestBackfill?.call();
    }
    return ok;
  }

  /// 已配对但通道尚未挂接或局域网暂未连上伴侣时，主动触发一次局域网自动重连或重扫探测。
  /// 单人未配对态严格 0 字节外联直接返回 `false`。
  Future<bool> ensureLanListeningOrRescan() async {
    if (!isPaired || _disposed) return false;
    final t = _transport;
    if (t == null) {
      if (_space.transportKind == SyncTransportKind.none ||
          _space.transportKind == SyncTransportKind.lan) {
        final savedHost = (_savedTransportMeta['lanHost'] as String?)?.trim();
        final savedPort = (_savedTransportMeta['lanPort'] as num?)?.toInt();
        final savedCandidates = _extractSavedLanCandidateHosts(
          _savedTransportMeta,
        );
        return autoConnectLanAfterPairing(
          peerHost: savedHost,
          peerPort: savedPort,
          candidateHosts: savedCandidates,
        );
      }
      return false;
    }
    if (t is LanRealtimeTransport && !t.hasConnectedPeer) {
      final spaceId = _space.spaceId;
      if (t.isServerRunning) {
        await t.refreshDiscoveredPeers(triggerRescan: true);
        if (_disposed ||
            !isPaired ||
            _space.spaceId != spaceId ||
            !identical(_transport, t)) {
          return false;
        }
        if (t.hasConnectedPeer || t.isServerRunning) return true;
      }
      return autoConnectLanAfterPairing(
        peerHost: (_savedTransportMeta['lanHost'] as String?)?.trim(),
        peerPort: (_savedTransportMeta['lanPort'] as num?)?.toInt(),
        candidateHosts: _extractSavedLanCandidateHosts(_savedTransportMeta),
        existingTransport: t,
      );
    }
    return t.connectionState.isReadyForTransfer;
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
  /// 优先读已同步照片表，未入表时自动回退聚合 `_heartClocks`，根除未同步旧图点心无响应死锁。
  DualHeartState dualHeartStateOf(String photoId) {
    final likedMembers = _mergeEngine.likedMemberIdsFor(photoId);
    if (likedMembers.isEmpty) return DualHeartState.none;
    final mine = likedMembers.contains(_myMemberId);
    final partnerId = _space.partner?.memberId;
    final partnerLiked = partnerId != null && partnerId.isNotEmpty
        ? likedMembers.contains(partnerId)
        : likedMembers.any((id) => id != _myMemberId);
    if (mine && partnerLiked) return DualHeartState.mutual;
    if (mine) return DualHeartState.mineOnly;
    if (partnerLiked) return DualHeartState.partnerOnly;
    return DualHeartState.none;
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
        if (raw['nativeCrypto'] == true) {
          _nativeCryptoChannelAvailable = true;
        }
        return raw.map((k, v) => MapEntry<String, Object?>(k.toString(), v));
      }
    } on MissingPluginException {
      _nativeChannelAvailable = false;
      _nativeCryptoChannelAvailable = false;
    } on PlatformException {
      _nativeChannelAvailable = false;
      _nativeCryptoChannelAvailable = false;
    } catch (_) {
      _nativeChannelAvailable = false;
      _nativeCryptoChannelAvailable = false;
    }
    return const <String, Object?>{
      'nativeCrypto': false,
      'lanNsd': false,
      'webdav': false,
      'fallbackMode': 'pure_memory',
    };
  }

  bool get _canFallbackToPureMemoryCrypto =>
      allowPureMemoryCryptoFallback && !_nativeCryptoChannelAvailable;

  Future<String> _tryNativeIdentityPublicKey() async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'generateKeyPair',
        <String, Object?>{'deviceId': _myDeviceId},
      );
      final pub = raw?['publicKeyB64']?.toString().trim();
      if (pub != null && pub.isNotEmpty) {
        _nativeChannelAvailable = true;
        _nativeCryptoChannelAvailable = true;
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
    Future<void> invokeStore() async {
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
      _nativeCryptoChannelAvailable = true;
      _orphanNativeLockDetected = false;
      _orphanNativeLockSpaceIdHash = '';
    }

    try {
      await invokeStore();
    } on MissingPluginException {
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生密钥托管不可用且已禁用纯内存降级');
      }
    } on PlatformException catch (e) {
      if (e.code == 'EXCLUSIVE_BINDING_LOCKED') {
        // P0-1: 本地明确未配对且无有效待配对时，原生锁属历史残留孤儿锁，优先通过专用接口安全自愈一次！
        if (!_space.isPaired && !_hasActiveUnexpiredPendingPairing()) {
          final cleared = await _tryNativeForceResetOrphanLock(
            reason: 'auto_heal_on_store_space_key',
          );
          if (cleared) {
            try {
              await invokeStore();
              return;
            } on PlatformException catch (retryErr) {
              if (retryErr.code != 'EXCLUSIVE_BINDING_LOCKED') {
                _setAttention(
                  '原生空间密钥保存失败(${retryErr.code})：${retryErr.message ?? ''}',
                );
                throw SyncEnvelopeAuthException(
                  '原生 storeSpaceMasterKey 失败(${retryErr.code}): ${retryErr.message ?? ''}',
                );
              }
            }
          }
          _orphanNativeLockDetected = true;
          _attentionReason = '检测到历史残留的硬件排他锁，清除异常残留锁后即可正常配对';
          _notify();
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.notPendingPairing,
            message: '检测到历史残留的硬件排他锁（当前本机处于未配对状态），请点击「清除异常残留锁」后重试',
            currentSpaceId: _space.spaceId,
            currentPartnerName: '',
          );
        }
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

  Future<bool> _tryNativeClearSpaceKey(
    String spaceId, {
    bool forceClearOrphanLock = false,
  }) async {
    try {
      // R2-P0-APP-03 / P0-NET-01：保留合法非空 spaceId，绝不盲目覆写为 '*' 误伤解绑墓碑包装密钥。
      final trimmed = spaceId.trim();
      final targetId = trimmed.isEmpty ? '*' : trimmed;
      await _syncChannel.invokeMethod<Object?>(
        'clearSpaceMasterKey',
        <String, Object?>{
          'spaceId': targetId,
          if (forceClearOrphanLock) 'forceClearOrphanLock': true,
        },
      );
      return true;
    } on MissingPluginException {
      // 无原生宿主测试环境下平滑跳过。
      return true;
    } on PlatformException {
      // 解绑清理阶段尽力释放，不阻断本地解绑回退到 soloOffline。
      return false;
    }
  }

  /// 优先调用原生专用孤儿排他锁清理通道 `forceResetOrphanExclusiveBindingLock`（不破坏离线解绑墓碑包装密钥），
  /// 在未实现该方法的旧宿主/测试环境下再降级回落 `clearSpaceMasterKey('*', forceClearOrphanLock: true)`。
  Future<bool> _tryNativeForceResetOrphanLock({
    String reason = 'orphan_lock_reset',
  }) async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'forceResetOrphanExclusiveBindingLock',
        <String, Object?>{'reason': reason},
      );
      if (raw != null && raw['ok'] == false) {
        return false;
      }
      return true;
    } on MissingPluginException {
      return _tryNativeClearSpaceKey('*', forceClearOrphanLock: true);
    } on PlatformException {
      return false;
    }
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

  /// 冷启加载后对账原生硬件排他锁，防止磁盘快照与原生 Keystore 排他锁撕裂造成「单人态却被硬锁拦截」死砖。
  Future<void> _reconcileNativeExclusiveBindingLockOnLoad() async {
    try {
      final lockRaw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'getExclusiveBindingLock',
      );
      if (lockRaw == null) return;
      _nativeChannelAvailable = true;
      final locked = lockRaw['locked'] == true;
      final lockedHash = (lockRaw['spaceIdHash'] as String?)?.trim() ?? '';
      final isLocalUnboundOrSolo =
          !_space.isPaired && !_hasActiveUnexpiredPendingPairing();

      if (!locked || lockedHash.isEmpty) {
        _orphanNativeLockDetected = false;
        _orphanNativeLockSpaceIdHash = '';
        if (isLocalUnboundOrSolo && _space.exclusiveBindingLock != null) {
          _space = _space.copyWith(clearExclusiveBindingLock: true);
          if (enableDiskPersistence) {
            await flushChanges();
          }
        }
        return;
      }

      // P0-1 核心修复：本地已明确处于单人离线 / 已解绑态（1/2 成员，无伴侣），原生仍残留硬件锁 -> 优先调用专用孤儿锁自愈！
      if (isLocalUnboundOrSolo) {
        final cleared = await _tryNativeForceResetOrphanLock(
          reason: 'cold_start_reconcile_orphan_lock',
        );
        var stillLocked = !cleared;
        if (cleared) {
          try {
            final recheck = await _syncChannel.invokeMapMethod<Object?, Object?>(
              'getExclusiveBindingLock',
            );
            stillLocked = recheck != null && recheck['locked'] == true;
          } on MissingPluginException {
            stillLocked = false;
          } on PlatformException {
            stillLocked = false;
          }
        }
        if (!stillLocked) {
          _orphanNativeLockDetected = false;
          _orphanNativeLockSpaceIdHash = '';
          if (_space.exclusiveBindingLock != null ||
              _space.pendingInviteMeta != null) {
            _space = _space.copyWith(
              clearExclusiveBindingLock: true,
              clearPendingInviteMeta: true,
            );
            if (enableDiskPersistence) {
              await flushChanges();
            }
          }
        } else {
          _orphanNativeLockDetected = true;
          _orphanNativeLockSpaceIdHash = lockedHash;
          _attentionReason = '检测到上次配对残留的硬件排他锁，请点击「清除异常残留锁」恢复配对';
        }
        return;
      }

      if (_space.spaceId.isNotEmpty && !_space.spaceId.startsWith('solo_')) {
        final localHash = SyncCryptoHelper.lanSpaceIdHash(_space.spaceId);
        if (localHash != lockedHash) {
          _orphanNativeLockDetected = true;
          _orphanNativeLockSpaceIdHash = lockedHash;
          _attentionReason = '检测到原生硬件排他锁与本地空间记录不一致，已暂停自动同步保护数据';
          if (_space.isPaired) {
            _space = _space.copyWith(
              syncStatus: CoupleSyncStatus.attentionNeeded,
            );
          }
        } else {
          _orphanNativeLockDetected = false;
          _orphanNativeLockSpaceIdHash = '';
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

  /// 通知原生局域网通道记录已解绑空间哈希墓碑（必须同步传 `spaceId` 以便原生在清主密钥前派生 `unbindKey` 签发 `X-WithYou-Unbind-Proof`）。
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
        _nativeCryptoChannelAvailable = true;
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
        _nativeCryptoChannelAvailable = true;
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

  /// 异步等待过期待配对空间清理原生密钥并立即落盘，消除过期清密与紧随新建配对之间的硬件锁竞态。
  Future<bool> expireStalePendingPairingIfNeededAsync({
    bool notify = true,
  }) => _expireStalePendingPairingIfNeededAsync(notify: notify);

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
    if (staleSpaceId.isNotEmpty && !staleSpaceId.startsWith('solo_')) {
      final cleared = await _tryNativeClearSpaceKey(staleSpaceId);
      if (!cleared) {
        await _tryNativeForceResetOrphanLock(
          reason: 'expire_stale_pending_async',
        );
      }
    } else {
      await _tryNativeForceResetOrphanLock(
        reason: 'expire_stale_pending_async',
      );
    }
    final mutated = _expireStalePendingPairingLocalState(
      notify: notify,
      alreadyClearedNative: true,
    );
    if (mutated && enableDiskPersistence) {
      await flushChanges();
    }
    return mutated;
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

  bool _expireStalePendingPairingIfNeeded({bool notify = true}) =>
      _expireStalePendingPairingLocalState(
        notify: notify,
        alreadyClearedNative: false,
      );

  bool _expireStalePendingPairingLocalState({
    required bool notify,
    required bool alreadyClearedNative,
  }) {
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
    final expiryGen = ++_pendingPairingGeneration;
    if (staleSpaceId.isNotEmpty) {
      _expiredPendingSpaceIds.add(staleSpaceId);
      if (!alreadyClearedNative) {
        unawaited(
          Future<void>(() async {
            if (_disposed ||
                expiryGen != _pendingPairingGeneration ||
                _space.pairingState != CouplePairingState.solo ||
                !_space.spaceId.startsWith('solo_')) {
              return;
            }
            final cleared = await _tryNativeClearSpaceKey(staleSpaceId);
            if (!cleared &&
                !_disposed &&
                expiryGen == _pendingPairingGeneration &&
                _space.pairingState == CouplePairingState.solo &&
                _space.spaceId.startsWith('solo_')) {
              await _tryNativeForceResetOrphanLock(
                reason: 'expire_stale_pending_deferred',
              );
            }
            if (enableDiskPersistence && !_disposed) {
              await flushChanges();
            }
          }),
        );
      }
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
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    final meOnly = _ensureMeMember();
    _space = _space.copyWith(
      spaceId: 'solo_$_myMemberId',
      members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
      pairingState: CouplePairingState.solo,
      spaceKeyId: '',
      spaceKeyFingerprint: '',
      safetyEmblems: const <SafetySealEmblem>[],
      safetyVerified: false,
      safetyVerificationScope: SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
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
    await _expireStalePendingPairingIfNeededAsync(notify: false);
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
    final cleared = await _tryNativeClearSpaceKey(oldSpaceId);
    if (!cleared) {
      await _tryNativeForceResetOrphanLock(reason: 'cancel_pending_pairing');
    }
    _pendingPairingGeneration += 1;
    _loadFailed = false;
    _activePendingInvite = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    final meOnly = _ensureMeMember();
    _space = _space.copyWith(
      spaceId: 'solo_$_myMemberId',
      members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
      pairingState: CouplePairingState.solo,
      spaceKeyId: '',
      spaceKeyFingerprint: '',
      safetyEmblems: const <SafetySealEmblem>[],
      safetyVerified: false,
      safetyVerificationScope: SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
      syncStatus: CoupleSyncStatus.soloOffline,
      transportKind: SyncTransportKind.none,
      clearExclusiveBindingLock: true,
      clearPendingInviteMeta: true,
    );
    _notify();
    if (enableDiskPersistence) {
      await flushChanges();
    }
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
    _sharedOpArchive.clear();
    _deadLetterOutboundOps.clear();
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;
    _recentPinTimestampsByPhoto.clear();
    _recentInboundCoViewBySender.clear();
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _quarantinedRemoteSourceIds.clear();
    _lastCloudDiagnostics = null;
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _latestCheckpoint = null;
    _coViewState = null;
    _resetCoViewDanmakuTracking();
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
      final lanDiag = await queryLocalLanDiagnostics();
      final candidateHosts = lanDiag.allLanIps
          .where((ip) => LanAddressGuard.isAllowedLanAddress(ip))
          .toList(growable: false);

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
        final cleared = await _tryNativeClearSpaceKey(_space.spaceId);
        if (!cleared) {
          await _tryNativeForceResetOrphanLock(
            reason: 'replace_pending_invite',
          );
        }
      }

      _pendingPairingGeneration += 1;
      _myPublicKeyB64 = pubKey;
      final sharedKey = SyncCryptoHelper.randomTokenB64(32);
      final challenge = SyncCryptoHelper.randomTokenB64(12);

      await _tryNativeStoreSpaceKey(spaceId, sharedKey);
      _loadFailed = false;
      _resetEngineAndEphemeralForNewSpaceIfNeeded(spaceId);
      _spaceKeyMaterial = sharedKey;
      _hasActiveSpaceKey = true;

      final me = _ensureMeMember();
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
        lanHost: lanDiag.host,
        lanPort: lanDiag.port,
        candidateHosts: candidateHosts,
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

      final currentDev = updatedMe.findDevice(_myDeviceId);
      final invite = WaxPairingInvite(
        spaceId: spaceId,
        spaceName: spaceName,
        inviterMemberId: updatedMe.memberId,
        inviterDisplayName: updatedMe.displayName,
        inviterDeviceId: currentDev?.deviceId ?? _myDeviceId,
        inviterDeviceName: currentDev?.deviceName ?? '我的设备',
        inviterFormFactor: currentDev?.formFactor ?? DeviceFormFactor.phone,
        inviterPublicKeyB64: pubKey,
        sharedSpaceKeyMaterial: sharedKey,
        createdAtMs: now,
        expiresAtMs: expiresAtMs,
        challengeCode: challenge,
        lanHost: lanDiag.host,
        lanPort: lanDiag.port,
        candidateHosts: candidateHosts,
      );
      _activePendingInvite = invite;
      _notify();
      // P0-1: 原生写锁后立即原子落盘，消除 350ms 防抖窗口强杀导致的「原生已锁、磁盘仍为 solo」死砖！
      if (enableDiskPersistence) {
        await flushChanges();
      }
      return invite;
    });
  }

  /// 更新当前待配对邀请中的本机局域网监听地址、候选多网卡 IP 与真实端口（供发起方启动/恢复监听或开关热点后即时同步二维码）。
  void updateActivePendingInviteLanEndpoint({
    required String lanHost,
    required int lanPort,
    List<String>? candidateHosts,
  }) {
    final cleanHost = lanHost.trim();
    final safePort = lanPort >= 1024 && lanPort <= 65535 ? lanPort : 0;
    final cleanCandidates = candidateHosts
        ?.map((s) => s.trim())
        .where((s) => s.isNotEmpty && LanAddressGuard.isAllowedLanAddress(s))
        .toSet()
        .toList(growable: false);
    var changed = false;
    final active = _activePendingInvite;
    if (active != null &&
        (active.lanHost != cleanHost ||
            active.lanPort != safePort ||
            (cleanCandidates != null &&
                !listEquals(active.candidateHosts, cleanCandidates)))) {
      _activePendingInvite = active.copyWith(
        lanHost: cleanHost,
        lanPort: safePort,
        candidateHosts: cleanCandidates,
      );
      changed = true;
    }
    final meta = _space.pendingInviteMeta;
    if (meta != null &&
        (meta.lanHost != cleanHost ||
            meta.lanPort != safePort ||
            (cleanCandidates != null &&
                !listEquals(meta.candidateHosts, cleanCandidates)))) {
      _space = _space.copyWith(
        pendingInviteMeta: meta.copyWith(
          lanHost: cleanHost,
          lanPort: safePort,
          candidateHosts: cleanCandidates,
        ),
      );
      changed = true;
    }
    if (changed) {
      _notify();
    }
  }

  /// V11.2 加入方扫码接受邀请后，生成携带本机真实成员 ID、公钥、challengeCode 与防伪造 MAC 的双向握手回执码。
  PartnerPairingReceipt? buildPartnerPairingReceipt({
    String challengeCode = '',
    String lanHost = '',
    int lanPort = 0,
    List<String> candidateHosts = const <String>[],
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
      candidateHosts: candidateHosts,
    );
  }

  /// V11.2 异步版双向握手回执生成：支持冷启动内存零明文密钥时通过原生 Keystore HMAC 通道产出真 `ackMac`。
  Future<PartnerPairingReceipt?> buildPartnerPairingReceiptAsync({
    String challengeCode = '',
    String lanHost = '',
    int lanPort = 0,
    List<String> candidateHosts = const <String>[],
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
      candidateHosts: candidateHosts,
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

      _pendingPairingGeneration += 1;
      _loadFailed = false;
      _hasLocalPartnerAlias = false;
      final emblems = _commitPairingWithPartnerInternal(
        partnerMemberId: receipt.partnerMemberId,
        partnerDisplayName: receipt.partnerDisplayName,
        partnerDeviceId: receipt.partnerDeviceId,
        partnerPublicKeyB64: receipt.partnerPublicKeyB64,
        partnerDeviceName: receipt.partnerDeviceName,
        partnerFormFactor: receipt.partnerFormFactor,
        nativeHardwareAlreadySealed: true,
        nativeFingerprintOverride: nativeFp,
      );
      if (enableDiskPersistence) {
        await flushChanges();
      }
      return emblems;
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
    final carrySafetyAttestation =
        _space.safetyVerified &&
        _space.safetyVerificationScope != SafetyVerificationScope.unverified;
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
      safetyVerified: carrySafetyAttestation,
      safetyVerificationScope: carrySafetyAttestation
          ? _space.safetyVerificationScope
          : SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: carrySafetyAttestation
          ? _space.safetyVerificationKeyVersion
          : 0,
      safetyVerificationCommitmentHex: carrySafetyAttestation
          ? _space.safetyVerificationCommitmentHex
          : null,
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
      const targetSpaceKeyVersion = 1;
      var inheritedSafetyVerified = false;
      var inheritedScope = SafetyVerificationScope.unverified;
      var inheritedKeyVersion = 0;
      String? inheritedCommitmentHex;

      if (payload.safetyVerified &&
          payload.safetyVerificationScope !=
              SafetyVerificationScope.unverified) {
        if (payload.safetyVerificationScope ==
            SafetyVerificationScope.identityAndSpaceKeyV2) {
          final expectedCommitment =
              payload.safetyVerificationCommitmentHex?.trim().toLowerCase() ??
              '';
          if (payload.partnerPublicKeyB64.trim().isNotEmpty &&
              payload.safetyVerificationKeyVersion == targetSpaceKeyVersion &&
              expectedCommitment.isNotEmpty) {
            try {
              final localSeal = SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
                spaceId: payload.spaceId,
                publicKeyA: primaryMemberPubKey,
                publicKeyB: payload.partnerPublicKeyB64.trim(),
                spaceKeyMaterialB64: payload.sharedSpaceKeyMaterial,
                keyVersion: targetSpaceKeyVersion,
              );
              if (localSeal.commitmentHex == expectedCommitment &&
                  localSeal.keyVersion == targetSpaceKeyVersion) {
                inheritedSafetyVerified = true;
                inheritedScope = SafetyVerificationScope.identityAndSpaceKeyV2;
                inheritedKeyVersion = localSeal.keyVersion;
                inheritedCommitmentHex = localSeal.commitmentHex;
              }
            } catch (_) {
              // V2 承诺派生或校验异常时保守降为未验证
            }
          }
        } else if (payload.safetyVerificationScope ==
            SafetyVerificationScope.identityOnlyV1) {
          inheritedSafetyVerified = true;
          inheritedScope = SafetyVerificationScope.identityOnlyV1;
        }
      }

      final me = CoupleMember(
        memberId: _myMemberId,
        role: CoupleMemberRole.me,
        displayName: payload.displayName,
        identityPublicKeyB64: primaryMemberPubKey,
        joinedAtMs: now,
        safetyVerified: inheritedSafetyVerified,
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
        safetyVerified: inheritedSafetyVerified,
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
        spaceKeyVersion: targetSpaceKeyVersion,
        spaceKeyFingerprint: SyncCryptoHelper.digestHex(
          'fp:${payload.spaceId}:$_spaceKeyMaterial',
        ).substring(0, 16),
        safetyEmblems: emblems,
        safetyVerified: inheritedSafetyVerified,
        safetyVerificationScope: inheritedScope,
        safetyVerificationKeyVersion: inheritedKeyVersion,
        safetyVerificationCommitmentHex: inheritedCommitmentHex,
        clearSafetyVerificationCommitmentHex: inheritedCommitmentHex == null,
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

      final baseMe = _ensureMeMember();
      final me = baseMe.copyWith(
        displayName: myDisplayName?.trim().isNotEmpty == true
            ? myDisplayName!.trim()
            : baseMe.displayName,
        identityPublicKeyB64: pubKey,
        devices: baseMe.devices
            .map(
              (d) => d.deviceId == _myDeviceId
                  ? d.copyWith(publicKeyB64: pubKey)
                  : d,
            )
            .toList(growable: false),
      );

      final safePartnerName = _resolveSafePartnerDisplayName(
        invite.inviterDisplayName,
        myDisplayName: me.displayName,
        partnerDeviceName: invite.inviterDeviceName,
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
        isOnline: false,
      );
      final partner = CoupleMember(
        memberId: invite.inviterMemberId,
        role: CoupleMemberRole.partner,
        displayName: safePartnerName,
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
        safetyVerificationScope: SafetyVerificationScope.unverified,
        safetyVerificationKeyVersion: 0,
        clearSafetyVerificationCommitmentHex: true,
        syncStatus: CoupleSyncStatus.pairedIdle,
        clearUnboundAtMs: true,
        clearPartnerUnboundNotice: true,
        exclusiveBindingLock: bindingLock,
        clearPendingInviteMeta: true,
      );
      _seedKnownMemberDevicesToEngine();
      _pendingPairingGeneration += 1;
      _loadFailed = false;
      _hasLocalPartnerAlias = false;
      _attentionReason = null;
      _orphanNativeLockDetected = false;
      _orphanNativeLockSpaceIdHash = '';
      _notify();
      if (enableDiskPersistence) {
        await flushChanges();
      }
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

    final me = _ensureMeMember();
    final safePartnerName = _resolveSafePartnerDisplayName(
      partnerDisplayName,
      myDisplayName: me.displayName,
      partnerDeviceName: partnerDeviceName,
    );
    final partnerDevice = SyncDevice(
      deviceId: partnerDeviceId,
      memberId: partnerMemberId,
      deviceName: partnerDeviceName,
      formFactor: partnerFormFactor,
      publicKeyB64: partnerPublicKeyB64,
      addedAtMs: now,
      lastSeenAtMs: now,
      isCurrentDevice: false,
      isOnline: false,
    );
    final partner = CoupleMember(
      memberId: partnerMemberId,
      role: CoupleMemberRole.partner,
      displayName: safePartnerName,
      identityPublicKeyB64: partnerPublicKeyB64,
      joinedAtMs: now,
      devices: <SyncDevice>[partnerDevice],
    );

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
      safetyVerificationScope: SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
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

  /// R6：解析当前活跃空间的 V2 密钥强绑定安全纹章印记（优先原生 Keystore 零明文派生，测试环境安全回退纯 Dart HKDF）。
  /// 若原生不可用且内存无明文空间主密钥，诚实返回 `null`（由上层退回 V1 身份公钥核验）。
  Future<BoundSafetyEmblemSeal?> resolveActiveSafetySeal() async {
    if (_disposed || !isPaired) return null;
    final spaceId = _space.spaceId.trim();
    final pubA = _space.me?.identityPublicKeyB64.trim() ?? '';
    final pubB = _space.partner?.identityPublicKeyB64.trim() ?? '';
    if (spaceId.isEmpty || pubA.isEmpty || pubB.isEmpty) {
      return null;
    }
    final keyVersion = _space.spaceKeyVersion < 1 ? 1 : _space.spaceKeyVersion;

    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'deriveSafetyEmblems',
        <String, Object?>{
          'spaceId': spaceId,
          'publicKeyA': pubA,
          'publicKeyB': pubB,
          'keyVersion': keyVersion,
        },
      );
      if (raw != null && raw['ok'] != false) {
        final map = <String, dynamic>{
          for (final entry in raw.entries) entry.key.toString(): entry.value,
        };
        final parsed = BoundSafetyEmblemSeal.fromJson(map);
        if (parsed.scope == SafetyVerificationScope.identityAndSpaceKeyV2 &&
            parsed.emblemIds.length == 4 &&
            parsed.commitmentHex.length == 32 &&
            parsed.checkCode.isNotEmpty) {
          return parsed;
        }
      }
    } on MissingPluginException {
      // 无原生插件环境（如纯 Dart 单元测试）平滑回退纯内存派生
    } on PlatformException {
      // 原生 Keystore 未命中或调用异常，尝试内存兜底或退回 V1
    } catch (_) {}

    if (_spaceKeyMaterial.trim().isNotEmpty) {
      try {
        return SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
          spaceId: spaceId,
          publicKeyA: pubA,
          publicKeyB: pubB,
          spaceKeyMaterialB64: _spaceKeyMaterial,
          keyVersion: keyVersion,
        );
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// 面对面核对 4 枚安全纹章验真（防中间人攻击；支持 V1 仅身份公钥与 V2 身份公钥+空间主密钥强绑定分级落盘）。
  bool verifySafetyEmblems(
    List<String> enteredEmblemCodes, {
    SafetyVerificationScope? verifiedScope,
    int? verifiedKeyVersion,
    String? verifiedCommitmentHex,
  }) {
    if (enteredEmblemCodes.length != 4) {
      _setAttention('安全纹章数量不完整，请核对全部 4 枚纹章');
      return false;
    }
    final cleanedCodes = enteredEmblemCodes.map((e) => e.trim()).toList();
    if (cleanedCodes.any((c) => c.isEmpty)) {
      _setAttention('安全纹章数量不完整，请核对全部 4 枚纹章');
      return false;
    }

    if (verifiedScope == SafetyVerificationScope.unverified) {
      _setAttention('无效的安全验真范围，已拒绝信任升级');
      return false;
    }

    if (verifiedScope == SafetyVerificationScope.identityAndSpaceKeyV2) {
      final expectedVersion = _space.spaceKeyVersion < 1
          ? 1
          : _space.spaceKeyVersion;
      final resolvedVersion = verifiedKeyVersion ?? expectedVersion;
      final cleanCommitment =
          verifiedCommitmentHex?.trim().toLowerCase() ?? '';
      final isValidHex32 = RegExp(r'^[0-9a-f]{32}$').hasMatch(cleanCommitment);
      if (resolvedVersion != expectedVersion ||
          !isValidHex32 ||
          !hasActiveSpaceKey) {
        _setAttention('空间密钥安全纹章承诺或密钥版本不匹配，已暂停自动信任');
        return false;
      }

      final mePub = _space.me?.identityPublicKeyB64.trim() ?? '';
      final partnerPub = _space.partner?.identityPublicKeyB64.trim() ?? '';
      if (_spaceKeyMaterial.trim().isNotEmpty &&
          mePub.isNotEmpty &&
          partnerPub.isNotEmpty) {
        final expectedSeal = SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
          spaceId: _space.spaceId,
          publicKeyA: mePub,
          publicKeyB: partnerPub,
          spaceKeyMaterialB64: _spaceKeyMaterial,
          keyVersion: resolvedVersion,
        );
        if (expectedSeal.commitmentHex != cleanCommitment) {
          _setAttention('安全纹章承诺校验失配，疑似密钥异常或中间人干扰，已暂停自动信任');
          return false;
        }
        for (var i = 0; i < 4; i++) {
          if (expectedSeal.emblemIds[i] != cleanedCodes[i]) {
            _setAttention('安全纹章比对失配，疑似密钥异常或中间人干扰，已暂停自动信任');
            return false;
          }
        }
      } else {
        final validCatalog = SyncCryptoHelper.emblemCatalog
            .map((e) => e.code)
            .toSet();
        if (cleanedCodes.toSet().length != 4 ||
            !cleanedCodes.every(validCatalog.contains)) {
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
        safetyVerificationScope: SafetyVerificationScope.identityAndSpaceKeyV2,
        safetyVerificationKeyVersion: resolvedVersion,
        safetyVerificationCommitmentHex: cleanCommitment,
        syncStatus: _deriveHealthyStatus(),
      );
      _notify();
      return true;
    }

    if (_space.safetyEmblems.length != 4) {
      _setAttention('安全纹章数量不完整，请核对全部 4 枚纹章');
      return false;
    }
    for (var i = 0; i < 4; i++) {
      if (_space.safetyEmblems[i].code != cleanedCodes[i]) {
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
      safetyVerificationScope: SafetyVerificationScope.identityOnlyV1,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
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
    final me = _ensureMeMember();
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
    final meOnly = _ensureMeMember();
    final activeTransportSnapshot = _transport;
    final bool canNotifyRemoteNow =
        activeTransportSnapshot != null &&
        (activeTransportSnapshot is! LanRealtimeTransport ||
            activeTransportSnapshot.hasConnectedPeer);
    final bool isDisconnectedCloudOrWebDav =
        activeTransportSnapshot != null &&
        (activeTransportSnapshot.kind == SyncTransportKind.webdav ||
            activeTransportSnapshot.kind == SyncTransportKind.cloud) &&
        !activeTransportSnapshot.connectionState.isReadyForTransfer;
    final Duration effectiveNotifyTimeout = isDisconnectedCloudOrWebDav
        ? (notifyTimeout < const Duration(milliseconds: 600)
              ? notifyTimeout
              : const Duration(milliseconds: 600))
        : notifyTimeout;

    if (wasPaired && oldSpaceId.isNotEmpty) {
      // 第 1 步（先发解绑信封，再断网清密钥）：仅当传输可达时推送；离线单边解绑零等待瞬间成功！
      // V11.2 冷启动修复：使用 hasActiveSpaceKey 驱动原生 Keystore 加密发包，不再因内存明文为空静默跳过！
      // P2-APP-03：WebDAV/Cloud 处于非连接态时并发发送并缩短超时，避免主动解绑顺序卡等 2×2.5s。
      Future<void> pushUnbindEnvelopeTask() async {
        if (!canNotifyRemoteNow || !hasActiveSpaceKey) return;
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
                .timeout(effectiveNotifyTimeout);
          } catch (_) {
            // 推送失败或超时绝不阻塞本地体面解绑；由上行解绑接口与墓碑兜底。
          }
        }
      }

      Future<void> notifyRemoteUnbindTask() async {
        if (!canNotifyRemoteNow) return;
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
              .timeout(effectiveNotifyTimeout);
        } catch (_) {
          // 网络不可达或超时绝不阻塞体面解绑收口。
        }
      }

      if (isDisconnectedCloudOrWebDav) {
        await Future.wait<void>(<Future<void>>[
          pushUnbindEnvelopeTask(),
          notifyRemoteUnbindTask(),
        ]);
      } else {
        await pushUnbindEnvelopeTask();
        await notifyRemoteUnbindTask();
        // 在线实时解绑后给底层 TCP/WS 极短优雅 flush 窗口，确保对端及时收到解绑控制帧。
        if (canNotifyRemoteNow &&
            (activeTransportSnapshot.kind == SyncTransportKind.lan ||
                activeTransportSnapshot.kind == SyncTransportKind.cloud)) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
      }

      // 第 2 步：在清除 Keystore 主密钥之前通知原生局域网通道登记已解绑空间哈希墓碑
      // （必含 spaceId 派生 unbindKey 以签发 X-WithYou-Unbind-Proof）。
      await _tryNativeMarkSpaceUnboundTombstone(oldSpaceId);
    }

    // 第 3 步：清理云端安全存储会话凭据、断开连接、销毁旧主密钥与排他锁、清理待发队列并完整保留本地回忆副本。
    if (activeTransportSnapshot is CloudSyncTransport) {
      try {
        await activeTransportSnapshot.clearPersistedSession(
          spaceId: oldSpaceId.isNotEmpty ? oldSpaceId : null,
        );
      } catch (_) {}
    }
    await clearPersistedCloudSession(spaceId: oldSpaceId);
    await disconnectTransport(disposeTransport: true);
    if (oldSpaceId.isNotEmpty && !oldSpaceId.startsWith('solo_')) {
      final clearedById = await _tryNativeClearSpaceKey(oldSpaceId);
      if (!clearedById || _orphanNativeLockDetected) {
        await _tryNativeForceResetOrphanLock(reason: 'graceful_unbind_cleanup');
      }
    } else {
      await _tryNativeForceResetOrphanLock(reason: 'graceful_unbind_cleanup');
    }
    _lastTransportDiagnosticError = null;
    _lastCloudDiagnostics = null;
    _hasLocalPartnerAlias = false;
    _pendingPairingGeneration += 1;
    _pendingOutboundOps.clear();
    _sharedOpArchive.clear();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _deadLetterOutboundOps.clear();
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;
    _recentPinTimestampsByPhoto.clear();
    _recentInboundCoViewBySender.clear();
    _unverifiedRemoteUnbindSignal = null;
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    _loadFailed = false;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _quarantinedRemoteSourceIds.clear();
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _coViewState = null;
    _resetCoViewDanmakuTracking();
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
      safetyVerificationScope: SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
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
    if (enableDiskPersistence) {
      await flushChanges();
    }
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

    if (!identical(_transport, transport)) {
      await disconnectTransport();
    } else {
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
      _cloudDiagnosticsSub = null;
      await Future.wait<void>(<Future<void>>[
        if (envSub != null) envSub.cancel().catchError((Object _) {}),
        if (coViewSub != null) coViewSub.cancel().catchError((Object _) {}),
        if (authCoViewSub != null)
          authCoViewSub.cancel().catchError((Object _) {}),
        if (trafficSub != null) trafficSub.cancel().catchError((Object _) {}),
        if (connSub != null) connSub.cancel().catchError((Object _) {}),
        if (peersSub != null) peersSub.cancel().catchError((Object _) {}),
        if (remoteUnbindSub != null)
          remoteUnbindSub.cancel().catchError((Object _) {}),
        if (unverifiedUnbindSub != null)
          unverifiedUnbindSub.cancel().catchError((Object _) {}),
        if (authDiagnosticSub != null)
          authDiagnosticSub.cancel().catchError((Object _) {}),
        if (lanPeerConnSub != null)
          lanPeerConnSub.cancel().catchError((Object _) {}),
        if (cloudDiagSub != null)
          cloudDiagSub.cancel().catchError((Object _) {}),
      ]);
    }
    if (!isPaired || _disposed) {
      return false;
    }

    final currentDev = _ensureMeMember().findDevice(_myDeviceId);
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
      lanCandidateHosts: baseConfig.lanCandidateHosts,
      webdavBaseUrl: baseConfig.webdavBaseUrl,
      webdavUsername: baseConfig.webdavUsername,
      webdavRootPath: baseConfig.webdavRootPath,
      cloudBaseUrl: baseConfig.cloudBaseUrl,
      sessionToken: baseConfig.sessionToken,
      bandwidthPolicy: baseConfig.bandwidthPolicy,
      onWifi: baseConfig.onWifi,
      extra: mergedExtra,
    );

    _transportSessionGeneration += 1;
    _transport = transport;
    _activeTransportConfig = _sanitizeConfigForActiveMeta(config);
    _unverifiedRemoteUnbindSignal = null;
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;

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
      unawaited(_handleInboundEnvelope(envelope, transport: transport));
    });

    final authCoViewStream = transport.authenticatedInboundCoViewSignalsOrNull;
    if (authCoViewStream != null) {
      _authCoViewSub = authCoViewStream.listen((authSignal) {
        _applyInboundCoViewSignal(
          authSignal.state,
          authenticatedSenderMemberId: authSignal.authenticatedSenderMemberId,
          authenticatedSenderDeviceId: authSignal.authenticatedSenderDeviceId,
        );
      });
    } else {
      _coViewSub = transport.inboundCoViewSignals.listen((signal) {
        _applyInboundCoViewSignal(signal);
      });
    }

    _remoteUnbindSub = transport.remoteUnbindSignals.listen((signal) {
      unawaited(_handleRemoteUnbindSignal(signal));
    });

    if (transport is CloudSyncTransport) {
      _cloudDiagnosticsSub = transport.diagnosticsStream.listen((diag) {
        _handleCloudDiagnosticsEvent(transport, diag);
      });
    }

    if (transport is LanRealtimeTransport) {
      transport.onPeerSyncHelloEvent = _handleLanSyncHelloEvent;
      if (transport.onPeerSyncHelloReceived == _handleLanPeerSyncHello) {
        transport.onPeerSyncHelloReceived = null;
      }
      _unverifiedUnbindSub = transport.unverifiedRemoteUnbindNotices.listen((
        signal,
      ) {
        if (_disposed || !isPaired || !identical(_transport, transport)) return;
        if (signal.spaceId.trim().isNotEmpty &&
            signal.spaceId.trim() != _space.spaceId) {
          return;
        }
        // R2-P0-APP-01：严格保留防 DoS 不主动拆连契约，仅挂起未验签解绑确认横幅供用户显式核实。
        _unverifiedRemoteUnbindSignal = signal;
        _attentionReason =
            '检测到伴侣可能已离线解除绑定，但缺少密码学证明；核实后可在下方手动解除并保留全部本地回忆';
        _space = _space.copyWith(syncStatus: CoupleSyncStatus.attentionNeeded);
        _notify();
      });
      _authDiagnosticSub = transport.authDiagnosticEvents.listen((event) {
        if (_disposed || !isPaired || !identical(_transport, transport)) return;
        final rawMsg = event.message.trim().isNotEmpty
            ? event.message.trim()
            : event.code.trim();
        if (rawMsg.isEmpty) return;
        final formatted = formatTransportErrorMessage(rawMsg);
        _lastTransportDiagnosticError = formatted;
        if (event.code.toUpperCase().contains('CLOCK_SKEW')) {
          _attentionReason = formatted;
        }
        _notify();
      });
      _lanPeerConnSub = transport.peerConnectionEvents.listen((event) {
        _handleLanPeerConnectionEvent(transport, event);
      });
    }

    bool ok;
    try {
      ok = await transport.connect(config);
    } on LanClockSkewException catch (e) {
      _lastTransportDiagnosticError = formatTransportErrorMessage(e.message);
      _attentionReason = _lastTransportDiagnosticError;
      if (identical(_transport, transport)) {
        await disconnectTransport(
          disposeTransport: false,
          preserveSavedTransportKind: true,
        );
      }
      return false;
    } catch (e) {
      final rawErr = transport is LanRealtimeTransport
          ? (transport.lastConnectError?.trim() ?? '')
          : '';
      final errText = rawErr.isNotEmpty ? rawErr : e.toString();
      if (errText.trim().isNotEmpty) {
        _lastTransportDiagnosticError = formatTransportErrorMessage(errText);
      }
      if (transport is CloudSyncTransport) {
        _lastCloudDiagnostics = transport.diagnostics;
      }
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
      CloudConnectionDiagnostics? failedCloudDiag;
      if (transport is CloudSyncTransport) {
        failedCloudDiag = transport.diagnostics;
        final rawMsg = failedCloudDiag.lastErrorMessage?.trim() ?? '';
        if (rawMsg.isNotEmpty) {
          _lastTransportDiagnosticError = formatTransportErrorMessage(rawMsg);
        }
        if (failedCloudDiag.readiness == CloudReadinessState.deviceRevoked) {
          await clearPersistedCloudSession(spaceId: _space.spaceId);
          _attentionReason =
              _lastTransportDiagnosticError ?? '当前设备云端会话已被吊销，请重新配对授权';
        } else if (failedCloudDiag.readiness ==
                CloudReadinessState.sessionExpired ||
            failedCloudDiag.readiness ==
                CloudReadinessState.backendReachableUnauthenticated) {
          _attentionReason =
              _lastTransportDiagnosticError ?? '云端服务可达，但尚未完成设备登录配对授权';
        }
      } else if (transport is LanRealtimeTransport) {
        final rawErr = transport.lastConnectError?.trim() ?? '';
        if (rawErr.isNotEmpty) {
          _lastTransportDiagnosticError = formatTransportErrorMessage(rawErr);
          if (transport.hasClockSkewError) {
            _attentionReason = _lastTransportDiagnosticError;
          }
        }
      }
      await disconnectTransport(
        disposeTransport: false,
        preserveSavedTransportKind: true,
      );
      if (failedCloudDiag != null && !_disposed && _transport == null) {
        _lastCloudDiagnostics = failedCloudDiag;
        _notify();
      }
      return false;
    }

    if (transport is CloudSyncTransport) {
      _lastCloudDiagnostics = transport.diagnostics;
      if (transport.isAuthenticated &&
          _unverifiedRemoteUnbindSignal == null &&
          !_orphanNativeLockDetected) {
        _lastTransportDiagnosticError = null;
      }
    } else {
      _lastCloudDiagnostics = null;
      if (transport is LanRealtimeTransport && !transport.hasConnectedPeer) {
        final rawErr = transport.lastConnectError?.trim() ?? '';
        if (rawErr.isNotEmpty) {
          _lastTransportDiagnosticError = formatTransportErrorMessage(rawErr);
        }
      } else {
        _lastTransportDiagnosticError = null;
      }
    }

    final shouldPersistLanEndpoint =
        transport is! LanRealtimeTransport || transport.hasConnectedPeer;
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
      if (!shouldPersistLanEndpoint &&
          _savedTransportMeta['lanHost'] is String &&
          (_savedTransportMeta['lanHost'] as String).trim().isNotEmpty)
        'lanHost': (_savedTransportMeta['lanHost'] as String).trim(),
      if (!shouldPersistLanEndpoint &&
          _savedTransportMeta['lanPort'] is num &&
          (_savedTransportMeta['lanPort'] as num).toInt() >= 1024)
        'lanPort': (_savedTransportMeta['lanPort'] as num).toInt(),
      if (shouldPersistLanEndpoint &&
          config.lanHost != null &&
          config.lanHost!.trim().isNotEmpty)
        'lanHost': config.lanHost!.trim(),
      if (shouldPersistLanEndpoint &&
          config.lanPort != null &&
          config.lanPort! >= 1024)
        'lanPort': config.lanPort!,
      if (shouldPersistLanEndpoint && config.resolvedLanCandidateHosts.isNotEmpty)
        'lanCandidateHosts': config.resolvedLanCandidateHosts
      else if (!shouldPersistLanEndpoint &&
          _extractSavedLanCandidateHosts(_savedTransportMeta).isNotEmpty)
        'lanCandidateHosts': _extractSavedLanCandidateHosts(
          _savedTransportMeta,
        ),
      if (config.endpointUrl != null && config.endpointUrl!.trim().isNotEmpty)
        'endpointUrl': config.endpointUrl!.trim(),
      if (savedWebdavUrl != null && savedWebdavUrl.isNotEmpty) ...<String, dynamic>{
        'webdavUrl': savedWebdavUrl,
        'webdavBaseUrl': savedWebdavUrl,
        if (config.endpointUrl == null || config.endpointUrl!.trim().isEmpty)
          'endpointUrl': savedWebdavUrl,
      },
      if (savedCloudUrl != null && savedCloudUrl.isNotEmpty) ...<String, dynamic>{
        'cloudUrl': savedCloudUrl,
        'cloudBaseUrl': savedCloudUrl,
      },
      if (savedWebdavUser != null && savedWebdavUser.isNotEmpty)
        'webdavUser': savedWebdavUser,
      if (savedWebdavRoot.isNotEmpty) 'webdavRoot': savedWebdavRoot,
      if (savedWebdavRoot.isNotEmpty) 'webdavRootPath': savedWebdavRoot,
      if (config.extra['webdavPresetId'] is String)
        'webdavPresetId': config.extra['webdavPresetId'],
      if (config.extra['allowPrivateLanHttps'] is bool)
        'allowPrivateLanHttps': config.extra['allowPrivateLanHttps'],
      if (_space.partner?.memberId.trim().isNotEmpty == true)
        'partnerMemberId': _space.partner!.memberId.trim(),
    });
    if (transport is LanRealtimeTransport) {
      _setPartnerOnlineState(
        transport.hasConnectedPeer,
        peerId: transport.connectedPeerId,
        notify: false,
      );
    }
    _space = _space.copyWith(
      transportKind: transport.kind,
      syncStatus: _deriveHealthyStatus(),
    );
    _notify();

    if (isPaired && identical(_transport, transport)) {
      if (transport is LanRealtimeTransport) {
        if (transport.hasConnectedPeer) {
          unawaited(
            transport.sendSyncHello(
              knownOpIds: _mergeEngine.appliedOpIds,
              targetPeerId: transport.connectedPeerId,
              stateDigest: _mergeEngine.computeDeterministicDigest(),
              supportsFilteredCheckpoint: true,
            ),
          );
          await syncNow();
        }
      } else {
        await syncNow();
      }
    }
    return isPaired && identical(_transport, transport);
  }

  /// R7：应用退后台时递增生命周期代数并通过单活串行 Reconciler 温和暂停活跃同步传输，
  /// 保留已保存的 `transportKind` 与元配置以便切回前台自动收敛续连。
  Future<void> pauseTransportForBackground() async {
    if (_disposed) return;
    _lifecycleGeneration += 1;
    _desiredForeground = false;
    await _runLifecycleReconciler();
  }

  /// R7：应用恢复前台时递增生命周期代数并通过单活串行 Reconciler 自动重连或刷新同步通道，
  /// 彻底消灭“退后台慢断开 + 瞬切回前台”并发竞态导致的离线假死。
  Future<bool> resumeTransportForForeground(
    Map<SyncTransportKind, CoupleSyncTransport Function()> factories,
  ) async {
    if (_disposed) return false;
    _lifecycleGeneration += 1;
    _desiredForeground = true;
    _resumeTransportFactories = factories;
    await _runLifecycleReconciler();
    if (_disposed || !_desiredForeground || !isPaired) return false;
    final t = _transport;
    if (t == null) return false;
    if (t is CloudSyncTransport) {
      return t.isAuthenticated && t.connectionState.isReadyForTransfer;
    }
    if (t is LanRealtimeTransport) {
      return t.hasConnectedPeer || t.isServerRunning;
    }
    return t.connectionState.isReadyForTransfer;
  }

  Future<void> _runLifecycleReconciler() {
    final inFlight = _lifecycleReconcilerInFlight;
    if (inFlight != null) return inFlight;
    final future = _executeLifecycleReconcilerLoop();
    _lifecycleReconcilerInFlight = future;
    return future.whenComplete(() {
      if (identical(_lifecycleReconcilerInFlight, future)) {
        _lifecycleReconcilerInFlight = null;
      }
    });
  }

  Future<void> _executeLifecycleReconcilerLoop() async {
    var processedGen = -1;
    while (!_disposed && processedGen != _lifecycleGeneration) {
      final targetGen = _lifecycleGeneration;
      final wantForeground = _desiredForeground;
      final factories = _resumeTransportFactories;
      processedGen = targetGen;

      if (!wantForeground) {
        if (_transport != null) {
          final hook = debugBeforePauseDisconnect;
          if (hook != null) {
            try {
              await hook();
            } catch (_) {}
          }
          if (_disposed) return;
          if (_lifecycleGeneration != targetGen) {
            continue;
          }
          if (_transport != null) {
            await disconnectTransport(
              disposeTransport: true,
              preserveSavedTransportKind: true,
            );
          }
        }
      } else if (isPaired) {
        if (_transport == null) {
          if (factories != null) {
            await autoReconnectFromSavedMeta(factories);
          }
        } else {
          await ensureLanListeningOrRescan();
          if (!_disposed &&
              isPaired &&
              _lifecycleGeneration == targetGen &&
              _desiredForeground &&
              _transport != null) {
            await syncNow();
          }
        }
      }
    }
  }

  Future<void> disconnectTransport({
    bool disposeTransport = false,
    bool preserveSavedTransportKind = false,
  }) async {
    // R7 & R5：在任何 await 之前先同步原子摘除活跃通道、去敏配置与全部 11 条流订阅句柄，
    // 并递增会话代数，彻底杜绝旧断开链路异步结束时倒灌覆写新通道状态。
    _transportSessionGeneration += 1;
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
    _cloudDiagnosticsSub = null;
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;

    final prev = _transport;
    _transport = null;
    _activeTransportConfig = null;
    _lastCloudDiagnostics = null;
    _discoveredPeers = const <SyncPeerPresence>[];
    if (prev is LanRealtimeTransport) {
      if (prev.onPeerSyncHelloReceived == _handleLanPeerSyncHello) {
        prev.onPeerSyncHelloReceived = null;
      }
      if (prev.onPeerSyncHelloEvent == _handleLanSyncHelloEvent) {
        prev.onPeerSyncHelloEvent = null;
      }
    }

    await Future.wait<void>(<Future<void>>[
      if (envSub != null) envSub.cancel().catchError((Object _) {}),
      if (coViewSub != null) coViewSub.cancel().catchError((Object _) {}),
      if (authCoViewSub != null) authCoViewSub.cancel().catchError((Object _) {}),
      if (trafficSub != null) trafficSub.cancel().catchError((Object _) {}),
      if (connSub != null) connSub.cancel().catchError((Object _) {}),
      if (peersSub != null) peersSub.cancel().catchError((Object _) {}),
      if (remoteUnbindSub != null)
        remoteUnbindSub.cancel().catchError((Object _) {}),
      if (unverifiedUnbindSub != null)
        unverifiedUnbindSub.cancel().catchError((Object _) {}),
      if (authDiagnosticSub != null)
        authDiagnosticSub.cancel().catchError((Object _) {}),
      if (lanPeerConnSub != null)
        lanPeerConnSub.cancel().catchError((Object _) {}),
      if (cloudDiagSub != null) cloudDiagSub.cancel().catchError((Object _) {}),
    ]);

    if (prev != null) {
      try {
        await prev.disconnect();
      } catch (_) {}
      if (disposeTransport) {
        // 严禁在入站流监听回调链路上同步 await StreamController.close() 引发关闭死锁。
        unawaited(prev.dispose().catchError((Object _) {}));
      }
    }

    // 严格守卫：异步断开期间若已销毁或已挂接新通道，绝不覆盖新通道在线态。
    if (_disposed || _transport != null) return;

    if (isPaired) {
      _setPartnerOnlineState(false, notify: false);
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

  SyncTransportConfig _sanitizeConfigForActiveMeta(SyncTransportConfig config) {
    final safeExtra = <String, Object?>{};
    for (final entry in config.extra.entries) {
      final lower = entry.key.toLowerCase();
      if (lower.contains('password') ||
          lower.contains('secret') ||
          lower.contains('token') ||
          lower.contains('keymaterial')) {
        continue;
      }
      safeExtra[entry.key] = entry.value;
    }
    return SyncTransportConfig(
      spaceId: config.spaceId,
      memberId: config.memberId,
      deviceId: config.deviceId,
      deviceName: config.deviceName,
      endpointUrl: config.endpointUrl,
      lanHost: config.lanHost,
      lanPort: config.lanPort,
      lanCandidateHosts: config.lanCandidateHosts,
      webdavBaseUrl: config.webdavBaseUrl,
      webdavUsername: config.webdavUsername,
      webdavRootPath: config.webdavRootPath,
      cloudBaseUrl: config.cloudBaseUrl,
      sessionToken: null,
      bandwidthPolicy: config.bandwidthPolicy,
      onWifi: config.onWifi,
      extra: Map<String, Object?>.unmodifiable(safeExtra),
    );
  }

  String? _deriveRepositoryIdentityFromConfig({
    required CoupleSyncTransport transport,
    required SyncTransportConfig? config,
  }) {
    return switch (transport.kind) {
      SyncTransportKind.cloud => SyncRepositoryIdentityHelper.buildCloudRepoId(
        config?.cloudBaseUrl ?? config?.endpointUrl,
      ),
      SyncTransportKind.webdav =>
        SyncRepositoryIdentityHelper.buildWebDavRepoId(
          config?.webdavBaseUrl ?? config?.endpointUrl,
          rootPath:
              ((config?.extra['webdavRootPath'] as String?) ??
                      (config?.extra['webdavRoot'] as String?) ??
                      config?.webdavRootPath)
                  ?.trim(),
          username:
              (config?.webdavUsername ??
                      (config?.extra['webdavUser'] as String?))
                  ?.trim(),
        ),
      SyncTransportKind.lan => SyncRepositoryIdentityHelper.buildLanRepoId(
        peerDeviceId: transport is LanRealtimeTransport
            ? transport.connectedPeerId
            : null,
        host: config?.lanHost,
        port: config?.lanPort,
      ),
      SyncTransportKind.mock => () {
        final norm = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
          config?.endpointUrl,
        );
        return norm != null ? 'mock|url=$norm' : null;
      }(),
      SyncTransportKind.none => null,
    };
  }

  String? _deriveProvenanceRepoIdFromMeta(
    SyncTransportKind kind,
    Map<String, dynamic> meta, {
    SyncTransportKind? incomingTransportKind,
  }) {
    if (meta.isEmpty) return null;
    switch (kind) {
      case SyncTransportKind.cloud:
        final cloudUrl =
            ((meta['cloudUrl'] as String?) ??
                    (meta['cloudBaseUrl'] as String?) ??
                    (incomingTransportKind == SyncTransportKind.cloud
                        ? meta['endpointUrl'] as String?
                        : null))
                ?.trim();
        return SyncRepositoryIdentityHelper.buildCloudRepoId(cloudUrl);
      case SyncTransportKind.webdav:
        final webdavUrl =
            ((meta['webdavUrl'] as String?) ??
                    (meta['webdavBaseUrl'] as String?) ??
                    (incomingTransportKind == SyncTransportKind.webdav
                        ? meta['endpointUrl'] as String?
                        : null))
                ?.trim();
        final webdavRoot =
            ((meta['webdavRootPath'] as String?) ??
                    (meta['webdavRoot'] as String?))
                ?.trim();
        final webdavUser =
            ((meta['webdavUsername'] as String?) ??
                    (meta['webdavUser'] as String?))
                ?.trim();
        return SyncRepositoryIdentityHelper.buildWebDavRepoId(
          webdavUrl,
          rootPath: webdavRoot,
          username: webdavUser,
        );
      case SyncTransportKind.lan:
        final host = (meta['lanHost'] as String?)?.trim();
        final port = (meta['lanPort'] as num?)?.toInt();
        return SyncRepositoryIdentityHelper.buildLanRepoId(
          host: host,
          port: port,
        );
      case SyncTransportKind.mock:
        final endpoint = (meta['endpointUrl'] as String?)?.trim();
        final norm = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
          endpoint,
        );
        return norm != null ? 'mock|url=$norm' : null;
      case SyncTransportKind.none:
        return null;
    }
  }

  /// Media receipts use the same logical repository scope as the pull cursor.
  String? get activeSyncRepositoryId {
    final transport = _transport;
    return transport == null
        ? null
        : _resolveCursorBucketKey(transport, _space.spaceId);
  }

  String _resolveCursorBucketKey(
    CoupleSyncTransport transport,
    String spaceId,
  ) {
    final cleanSpaceId = spaceId.trim();
    String? repoId;
    if (transport is CoupleSyncRepositoryIdentityProvider) {
      final provided =
          (transport as CoupleSyncRepositoryIdentityProvider)
              .activeRepositoryIdentity
              ?.trim();
      if (provided != null && provided.isNotEmpty) {
        repoId = provided;
      }
    }
    if (repoId == null || repoId.isEmpty) {
      repoId = _deriveRepositoryIdentityFromConfig(
        transport: transport,
        config: _activeTransportConfig,
      );
    }
    if (repoId != null && repoId.isNotEmpty) {
      return SyncRepositoryIdentityHelper.buildCursorBucketKey(
        spaceId: cleanSpaceId,
        kind: transport.kind,
        repositoryIdentity: repoId,
      );
    }
    // 仓库身份完全未知：使用仅当前通道实例作用域的临时键，严禁读取裸旧游标乱发给未知服务器。
    return 'ephemeral|space=$cleanSpaceId|kind=${transport.kind.storageValue}|inst=${identityHashCode(transport)}';
  }

  bool _isCurrentSyncContext(String spaceId, CoupleSyncTransport transport) =>
      !_disposed &&
      isPaired &&
      _space.spaceId == spaceId &&
      identical(_transport, transport);

  bool _isCurrentSyncSession(
    String spaceId,
    CoupleSyncTransport transport,
    int sessionGen,
  ) =>
      _isCurrentSyncContext(spaceId, transport) &&
      _transportSessionGeneration == sessionGen;

  /// 执行一次完整增量双向同步（先冲刷离线队列，再按分桶游标两阶段确认拉取对端密文并合并）。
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

    final spaceId = _space.spaceId;
    final sessionGen = _transportSessionGeneration;
    final cursorBucketKey = _resolveCursorBucketKey(transport, spaceId);
    CoupleSyncRunSummary interrupted() {
      if (_space.partnerUnboundNotice?.spaceId == spaceId) {
        return const CoupleSyncRunSummary(
          executed: true,
          skippedReason: 'partner_unbound',
        );
      }
      return const CoupleSyncRunSummary(
        executed: false,
        skippedReason: 'sync_context_changed',
      );
    }

    var pushedOps = 0;
    var pulledEnvelopes = 0;
    var appliedRemote = 0;
    var blockedSecurity = 0;

    if (transport.kind == SyncTransportKind.webdav) {
      _setSyncStatus(CoupleSyncStatus.webdavSyncing);
    }

    // 1. 串行防重入冲刷待发离线队列（显式 syncNow 跳过退避冷却，按分批 sentOpIds 精准清除落盘）。
    final flushSummary = await _flushOutboundSerialized(ignoreBackoff: true);
    if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
      return interrupted();
    }
    pushedOps += flushSummary.pushed;
    blockedSecurity += flushSummary.blocked;
    if (flushSummary.error != null) {
      return CoupleSyncRunSummary(
        executed: true,
        pushedOpCount: pushedOps,
        blockedSecurityOpCount: blockedSecurity,
        hasPendingRemoteWork: _pendingOutboundOps.isNotEmpty,
        errorMessage: flushSummary.error,
      );
    }

    // 2. 按空间+通道+仓库独立分桶游标循环拉取远端密文信封并执行两阶段源项确认。
    var hasMore = true;
    var safetyRounds = 0;
    var truncatedByRoundCap = false;
    var hasPendingRemoteWork = false;
    var anyBatchAuthFailed = false;
    String? pullErrorMessage;

    while (hasMore && safetyRounds < 32 && isPaired) {
      safetyRounds += 1;
      final sinceCursor = _lastPullCursorsByTransport[cursorBucketKey];
      final pullRes = await transport.pullEnvelopes(
        sinceCursor: sinceCursor,
        limit: 100,
      );
      if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
        return interrupted();
      }
      if (!pullRes.isOk) {
        if (_isSpaceUnboundErrorCode(pullRes.errorCode)) {
          await _handleRemoteUnbindSignal(
            RemoteUnbindSignal(
              spaceId: spaceId,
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
            skippedReason:
                isPaired ? 'unverified_unbind_signal' : 'partner_unbound',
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
        hasPendingRemoteWork = true;
        final rawErr =
            pullRes.errorMessage ?? pullRes.errorCode ?? 'sync_pull_failed';
        pullErrorMessage = formatTransportErrorMessage(rawErr);
        break;
      }

      var batchAuthFailed = false;
      final acceptedEnvIds = <String>{};
      final failedEnvIds = <String>{};
      for (final env in pullRes.envelopes) {
        pulledEnvelopes += 1;
        final stats = await _handleInboundEnvelope(
          env,
          transport: transport,
          fromOfflinePull: true,
        );
        if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
          return interrupted();
        }
        appliedRemote += stats.applied;
        blockedSecurity += stats.blocked;
        if (stats.authFailed) {
          batchAuthFailed = true;
          anyBatchAuthFailed = true;
          failedEnvIds.add(env.envelopeId);
        } else {
          acceptedEnvIds.add(env.envelopeId);
        }
        if (!isPaired) break;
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

      if (_hasPendingRemoteProjections) {
        final projectionsSaved = await _ensureRemoteProjectionsPersisted();
        if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
          return interrupted();
        }
        if (!projectionsSaved || _hasPendingRemoteProjections) {
          hasPendingRemoteWork = true;
          pullErrorMessage = '本地同步记录暂未保存，请重试';
          break;
        }
      }

      var quarantinedAdded = false;
      if (pullRes.pulledSources.isNotEmpty) {
        final acceptedSourceIds = <String>{};
        final quarantinedSourceIds = <String>{};
        final failedSourceIds = <String>{};
        for (final item in pullRes.pulledSources) {
          final srcId = item.sourceId.trim();
          if (srcId.isEmpty) continue;
          if (item.decodeCorrupted) {
            quarantinedSourceIds.add(srcId);
            if (_quarantinedRemoteSourceIds.length <
                    _maxQuarantinedRemoteSourceIds &&
                _quarantinedRemoteSourceIds.add(srcId)) {
              quarantinedAdded = true;
            }
          } else if (item.envelopeIds.any(failedEnvIds.contains)) {
            failedSourceIds.add(srcId);
          } else if (item.selfEchoOnly ||
              item.envelopeIds.isEmpty ||
              item.envelopeIds.every(acceptedEnvIds.contains)) {
            acceptedSourceIds.add(srcId);
          } else {
            failedSourceIds.add(srcId);
          }
        }
        if (transport is CoupleSyncPullAckTransport) {
          final ackCursor = (transport as CoupleSyncPullAckTransport)
              .acknowledgePullBatch(
                baseCursor: sinceCursor,
                acceptedSourceIds: acceptedSourceIds,
                quarantinedSourceIds: quarantinedSourceIds,
                failedSourceIds: failedSourceIds,
              );
          if (_isCurrentSyncSession(spaceId, transport, sessionGen) &&
              ackCursor != null &&
              ackCursor.isNotEmpty) {
            _lastPullCursorsByTransport[cursorBucketKey] = ackCursor;
            _lastPullCursor = ackCursor;
            _schedulePersist();
          }
        } else if (!batchAuthFailed &&
            !pullRes.partialFailure &&
            pullRes.nextCursor != null &&
            pullRes.nextCursor!.isNotEmpty) {
          _lastPullCursorsByTransport[cursorBucketKey] = pullRes.nextCursor!;
          _lastPullCursor = pullRes.nextCursor;
          _schedulePersist();
        }
      } else if (!batchAuthFailed &&
          !pullRes.partialFailure &&
          pullRes.nextCursor != null &&
          pullRes.nextCursor!.isNotEmpty) {
        _lastPullCursorsByTransport[cursorBucketKey] = pullRes.nextCursor!;
        _lastPullCursor = pullRes.nextCursor;
        _schedulePersist();
      }
      if (quarantinedAdded) {
        _schedulePersist();
      }

      if (batchAuthFailed || pullRes.partialFailure) {
        hasPendingRemoteWork = true;
        if (batchAuthFailed) {
          pullErrorMessage = 'envelope_auth_failed';
        } else {
          final rawPartial =
              pullRes.partialErrorMessage ??
              pullRes.partialErrorCode ??
              'partial_pull_failure';
          pullErrorMessage = formatTransportErrorMessage(rawPartial);
        }
        break;
      }

      final nextActiveCursor = _lastPullCursorsByTransport[cursorBucketKey];
      final cursorAdvanced =
          nextActiveCursor != null && nextActiveCursor != sinceCursor;
      hasMore =
          isPaired &&
          pullRes.hasMore &&
          (pullRes.envelopes.isNotEmpty ||
              (pullRes.pulledSources.isNotEmpty && cursorAdvanced));
      if (hasMore && safetyRounds >= 32) {
        truncatedByRoundCap = true;
        hasPendingRemoteWork = true;
      }
    }

    if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
      return interrupted();
    }

    if (anyBatchAuthFailed) {
      _setSyncStatus(CoupleSyncStatus.attentionNeeded);
      return CoupleSyncRunSummary(
        executed: true,
        pushedOpCount: pushedOps,
        pulledEnvelopeCount: pulledEnvelopes,
        appliedRemoteOpCount: appliedRemote,
        blockedSecurityOpCount: blockedSecurity,
        hasPendingRemoteWork: true,
        errorMessage: pullErrorMessage ?? 'envelope_auth_failed',
      );
    }

    if (hasPendingRemoteWork) {
      _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
      return CoupleSyncRunSummary(
        executed: true,
        pushedOpCount: pushedOps,
        pulledEnvelopeCount: pulledEnvelopes,
        appliedRemoteOpCount: appliedRemote,
        blockedSecurityOpCount: blockedSecurity,
        hasPendingRemoteWork: true,
        skippedReason: (pullErrorMessage == null && truncatedByRoundCap)
            ? 'max_rounds_reached'
            : null,
        errorMessage: pullErrorMessage,
      );
    }

    if (isPaired) {
      _setSyncStatus(_deriveHealthyStatus());
    }
    return CoupleSyncRunSummary(
      executed: true,
      pushedOpCount: pushedOps,
      pulledEnvelopeCount: pulledEnvelopes,
      appliedRemoteOpCount: appliedRemote,
      blockedSecurityOpCount: blockedSecurity,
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
      // 同时清洗草稿中携带的 `albumMetaUpdate(collabMode: 'surpriseBox')`，
      // 彻底防止升格后更高 HLC 将已揭晓盲盒重新锁回 surpriseBox。
      final draftOps = _heldSurpriseDraftOps.remove(albumId);
      if (draftOps != null && draftOps.isNotEmpty) {
        for (final draft in draftOps) {
          var promotedPayload = draft.payload;
          if (draft.type == SyncOpType.albumMetaUpdate) {
            final sanitized = Map<String, Object?>.from(draft.payload);
            sanitized['layer'] = SpaceIsolationLayer.shared.storageValue;
            sanitized['isSurpriseRevealed'] = true;
            if (sanitized['collabMode'] ==
                AlbumCollabMode.surpriseBox.storageValue) {
              sanitized['collabMode'] = AlbumCollabMode.equal.storageValue;
            }
            promotedPayload = Map<String, Object?>.unmodifiable(sanitized);
          }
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
            payload: promotedPayload,
            unknownFields: draft.unknownFields,
          );
          _mergeEngine.applyOp(promoted, throwOnSecurityViolation: false);
          _enqueueOutboundIfPaired(promoted);
        }
        _syncSpaceAlbumMetaFromEngine();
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

  /// 向相册添加照片（支持 `sha256` 跨机编年合册去重、`FractionalIndex` 排序键与 R3 媒体哈希代次替换）。
  Future<MergeApplyResult> addPhoto({
    required String photoId,
    required String albumId,
    String sha256 = '',
    String caption = '',
    String location = '',
    String dateLabel = '',
    String timeLabel = '',
    String weatherTag = '',
    String? orderKey,
    int? takenAtMs,
    String thumbBlobHash = '',
    String originalBlobHash = '',
    int thumbBlobEpoch = 0,
    int originalBlobEpoch = 0,
    Iterable<String> replacesThumbBlobHashes = const <String>[],
    Iterable<String> replacesOriginalBlobHashes = const <String>[],
    int fileSizeBytes = 0,
    SpaceIsolationLayer? layerOverride,
  }) async {
    final albumMeta = _mergeEngine.albums[albumId];
    final effectiveLayer =
        layerOverride ?? albumMeta?.layer ?? SpaceIsolationLayer.shared;

    final canonicalExistingId = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final existingPhoto = _mergeEngine.photos[canonicalExistingId];
    var resolvedOrderKey = orderKey?.trim() ?? '';
    if (resolvedOrderKey.isEmpty &&
        existingPhoto != null &&
        existingPhoto.orderKey.trim().isNotEmpty) {
      resolvedOrderKey = existingPhoto.orderKey.trim();
    }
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

    final cleanThumbEpoch = thumbBlobEpoch < 0 ? 0 : thumbBlobEpoch;
    final cleanOrigEpoch = originalBlobEpoch < 0 ? 0 : originalBlobEpoch;
    final cleanTimeLabel = SyncPhotoRecord.normalizeTimeLabel(timeLabel);
    final cleanReplacesThumb = replacesThumbBlobHashes
        .map((h) => h.trim())
        .where((h) => h.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final cleanReplacesOrig = replacesOriginalBlobHashes
        .map((h) => h.trim())
        .where((h) => h.isNotEmpty)
        .toSet()
        .toList()
      ..sort();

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
        if (cleanTimeLabel.isNotEmpty) 'timeLabel': cleanTimeLabel,
        'weatherTag': weatherTag,
        'orderKey': resolvedOrderKey,
        'takenAtMs': takenAtMs ?? now,
        'createdAtMs': now,
        'thumbBlobHash': thumbBlobHash,
        'originalBlobHash': originalBlobHash,
        if (cleanThumbEpoch > 0) 'thumbBlobEpoch': cleanThumbEpoch,
        if (cleanOrigEpoch > 0) 'originalBlobEpoch': cleanOrigEpoch,
        if (cleanReplacesThumb.isNotEmpty)
          'replacesThumbBlobHash': cleanReplacesThumb.length == 1
              ? cleanReplacesThumb.single
              : cleanReplacesThumb,
        if (cleanReplacesOrig.isNotEmpty)
          'replacesOriginalBlobHash': cleanReplacesOrig.length == 1
              ? cleanReplacesOrig.single
              : cleanReplacesOrig,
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
  ///
  /// 严格执行 Fail-Closed 隔离层校验（私享/暗室/隐藏照不外发伴侣）、文本单行净化 + 20 字限长与单照滑窗频控。
  Future<MergeApplyResult> upsertPinNote({
    required String noteId,
    required String photoId,
    required double normalizedX,
    required double normalizedY,
    required String text,
    String colorTag = 'warm_gold',
    String? albumId,
    SpaceIsolationLayer? layerOverride,
  }) async {
    // 净化前先过安全护栏，防止暗室路径被截断逃逸。
    SyncSecurityGuard.assertSafeText(text, fieldPath: 'pinNote.text');
    SyncSecurityGuard.assertSafeText(colorTag, fieldPath: 'pinNote.colorTag');
    final sanitizedText = SyncTextSanitizer.sanitizeSingleLine(
      text,
      maxGraphemes: PhotoPinNote.maxTextLength,
    );
    if (sanitizedText.isEmpty) {
      return MergeApplyResult(
        opId: '',
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
        message: 'empty_pin_text',
      );
    }

    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final now = _nowMsProvider();

    // 单照维度轻量滑窗频控：同一照片 10 秒内最多 12 次本地写入（不影响跨照片批处理）。
    final rateBucket = _recentPinTimestampsByPhoto.putIfAbsent(
      canonical,
      () => <int>[],
    );
    rateBucket.removeWhere((ts) => ts > now || now - ts >= _pinRateWindowMs);
    if (rateBucket.length >= _pinRateMaxPerPhoto) {
      return MergeApplyResult(
        opId: '',
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: noteId,
        message: 'pin_rate_limited',
      );
    }

    final resolvedCtx = _resolveDiaryOutboundContext(
      photoId: canonical,
      explicitAlbumId: albumId,
      layerOverride: layerOverride,
      requireExistingOrKnownWhenUnbound: false,
    );
    final effectiveLayer =
        (photo != null && photo.hiddenByMemberIds.contains(_myMemberId))
        ? SpaceIsolationLayer.personal
        : resolvedCtx.layer;
    final cleanColor = colorTag.trim().isEmpty ? 'warm_gold' : colorTag.trim();

    final op = _buildLocalOp(
      type: SyncOpType.pinNoteUpsert,
      entityId: noteId,
      layer: effectiveLayer,
      payload: <String, Object?>{
        'albumId': resolvedCtx.albumId,
        'photoId': canonical,
        'normalizedX': normalizedX.isFinite ? normalizedX.clamp(0.0, 1.0) : 0.5,
        'normalizedY': normalizedY.isFinite ? normalizedY.clamp(0.0, 1.0) : 0.5,
        'text': sanitizedText,
        'colorTag': cleanColor,
        'createdAtMs': now,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      rateBucket.add(now);
      if (effectiveLayer == SpaceIsolationLayer.shared) {
        _recordActivity(
          kind: CoupleActivityKind.pinNoteAdded,
          actorMemberId: _myMemberId,
          albumId: resolvedCtx.albumId,
          photoIds: <String>[canonical],
          summaryText: '在照片角落贴了一条微光批注',
          atMs: now,
          opId: op.opId,
        );
      }
    }
    return res;
  }

  Future<MergeApplyResult> deletePinNote({
    required String noteId,
    required String photoId,
    String? albumId,
    SpaceIsolationLayer? layerOverride,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final resolvedCtx = _resolveDiaryOutboundContext(
      photoId: canonical,
      explicitAlbumId: albumId,
      layerOverride: layerOverride,
      requireExistingOrKnownWhenUnbound: false,
    );
    final effectiveLayer =
        (photo != null && photo.hiddenByMemberIds.contains(_myMemberId))
        ? SpaceIsolationLayer.personal
        : resolvedCtx.layer;
    final op = _buildLocalOp(
      type: SyncOpType.pinNoteDelete,
      entityId: noteId,
      layer: effectiveLayer,
      payload: <String, Object?>{
        'albumId': resolvedCtx.albumId,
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
  ///
  /// 完成后可通过 [lastRemoteCapsuleDeliveredLive] 与 [isOpPendingOutbound]
  /// 精确区分「已实时加密送达伴侣」还是「已安全暂存离线队列，连线后自动送达」。
  Future<MergeApplyResult> deliverRemoteTimeCapsule({
    required String capsuleId,
    required String title,
    required int unlockAtMs,
    required String sealedCiphertextB64,
    String? sealStyle,
    String? linkedAnniversaryTitle,
  }) async {
    _lastRemoteCapsuleDeliveredLive = false;
    final now = _nowMsProvider();
    final cleanSealStyle = sealStyle?.trim() ?? '';
    final cleanLinkedTitle = linkedAnniversaryTitle?.trim() ?? '';
    final op = _buildLocalOp(
      type: SyncOpType.capsuleDeliver,
      entityId: capsuleId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'title': title,
        'unlockAtMs': unlockAtMs,
        'createdAtMs': now,
        'sealedCiphertextB64': sealedCiphertextB64,
        if (cleanSealStyle.isNotEmpty) 'sealStyle': cleanSealStyle,
        if (cleanLinkedTitle.isNotEmpty)
          'linkedAnniversaryTitle': cleanLinkedTitle,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _lastRemoteCapsuleDeliveredLive =
          isPaired &&
          hasLiveConnectedPeer &&
          !isOpPendingOutbound(op.opId);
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

  /// 广播当前同屏翻相册视口焦点（单人未配对态严格 0 外联；私享/暗室/未揭晓盲盒/仅我隐藏照严格 Fail-Closed 禁发）。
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
    final cleanAlbumId = activeAlbumId.trim();
    final canonicalPhotoId = activePhotoId.trim().isEmpty
        ? ''
        : _mergeEngine.resolveCanonicalPhotoId(activePhotoId);
    if (!_isPhotoSafeForCoViewBroadcast(
      photoId: canonicalPhotoId,
      albumId: cleanAlbumId,
    )) {
      return false;
    }

    final now = _nowMsProvider();
    final liveRipples = _coViewState?.liveRipplesAt(now) ?? const <CoViewRipple>[];
    final liveDanmaku = _mergeLiveDanmaku(
      existing: _coViewState?.activeDanmaku ?? const <CoViewDanmaku>[],
      incoming: const <CoViewDanmaku>[],
      nowMs: now,
    );
    final nextState = CoViewState(
      sessionId: sessionId,
      activeAlbumId: cleanAlbumId,
      activePhotoId: canonicalPhotoId,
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
      activeDanmaku: liveDanmaku,
      signalSenderDeviceId: _myDeviceId,
    );
    _coViewState = nextState;
    _notify();

    if (!_canSendRealtimeCoViewSignal(_transport)) {
      return false;
    }
    return _transport!.sendCoViewSignal(nextState);
  }

  /// P1-6: 同屏跟随者（Follower）加入伴侣发起的同屏会话时主动回发加入/参与信号，
  /// 严守不篡改 Leader 身份与焦点的原则，使 Leader 端实时感知并正确展示 `2 人同屏`。
  Future<bool> joinCoViewAsFollower(CoViewState remoteState) async {
    if (_disposed || !isPaired) return false;
    final leaderDev = remoteState.leaderDeviceId.trim();
    if (leaderDev.isEmpty || leaderDev == _myDeviceId) {
      return false;
    }
    final now = _nowMsProvider();
    final participants = <String>{
      ...remoteState.participantDeviceIds,
      leaderDev,
      _myDeviceId,
    };
    final ackState = remoteState.copyWith(
      updatedAtMs: now > remoteState.updatedAtMs ? now : remoteState.updatedAtMs,
      isFollowing: true,
      participantDeviceIds: participants,
      signalSenderDeviceId: _myDeviceId,
    );
    _coViewState = ackState;
    _notify();
    final transport = _transport;
    if (!_canSendRealtimeCoViewSignal(transport)) return false;
    return transport!.sendCoViewSignal(ackState);
  }

  /// R2-P1-APP-04: 同屏跟随者（Follower）主动退出跟随或关闭看图页时，
  /// 严格保持原 Leader 身份不变，仅将本机移出 `participantDeviceIds` 后通知 Leader（绝不篡改解散对方会话）。
  Future<bool> leaveCoViewAsFollower() async {
    if (_disposed || !isPaired) return false;
    final current = _coViewState;
    if (current == null) return false;
    final leaderDev = current.leaderDeviceId.trim();
    if (leaderDev.isEmpty || leaderDev == _myDeviceId) {
      return false;
    }
    final now = _nowMsProvider();
    final remaining = Set<String>.from(current.participantDeviceIds)
      ..remove(_myDeviceId);
    if (remaining.isEmpty) {
      remaining.add(leaderDev);
    }
    final leaveSignal = current.copyWith(
      updatedAtMs: now > current.updatedAtMs ? now : current.updatedAtMs,
      isFollowing: false,
      participantDeviceIds: remaining,
      signalSenderDeviceId: _myDeviceId,
    );
    _coViewState = current.copyWith(
      updatedAtMs: leaveSignal.updatedAtMs,
      participantDeviceIds: remaining,
      signalSenderDeviceId: _myDeviceId,
    );
    _notify();
    final transport = _transport;
    if (!_canSendRealtimeCoViewSignal(transport)) return false;
    return transport!.sendCoViewSignal(leaveSignal);
  }

  /// 跨机时钟免疫：首次见到某条远端/本机 `danmakuId` 时锚定本机当前时间 `nowMs`，
  /// 避免跨机时钟差导致远端弹幕一收到就过期或因后续同屏心跳被重复触发飘屏。
  int danmakuLocalAnchorMs(String danmakuId, int fallbackEmittedAtMs) {
    final cleanId = danmakuId.trim();
    if (cleanId.isEmpty) return fallbackEmittedAtMs;
    final existing = _danmakuLocalAnchors[cleanId];
    if (existing != null) return existing;
    final anchor = _nowMsProvider();
    _recordDanmakuAnchor(cleanId, anchor);
    return anchor;
  }

  /// 发射一条同屏实时飘屏弹幕（内置 800ms 冷却 + 10 秒滑窗最多 6 条 + 暗室路径检查）。
  ///
  /// 校验通过后本机 0ms 立即合入 `_coViewState` 并 `_notify()`，若处于已配对且已连线态，
  /// 复用 `sendCoViewSignal` 加密推送给伴侣（单人未配对态严格 0 外联）。
  Future<bool> emitCoViewDanmaku({
    required String text,
    required String photoId,
    String albumId = '',
    String styleTag = 'soft_glass',
  }) async {
    if (_disposed) return false;
    final cleanText = CoViewDanmaku.sanitizeText(text);
    if (cleanText.isEmpty) return false;

    final cleanPhotoId = photoId.trim();
    final cleanAlbumId = albumId.trim();
    final cleanStyleTag = styleTag.trim().isEmpty
        ? CoViewDanmaku.defaultStyleTag
        : styleTag.trim();

    if (!_isSafeCoViewDanmakuPayload(
      text: cleanText,
      photoId: cleanPhotoId,
      albumId: cleanAlbumId,
      styleTag: cleanStyleTag,
    )) {
      return false;
    }
    if (!_isPhotoSafeForCoViewBroadcast(
      photoId: cleanPhotoId.isEmpty
          ? (_coViewState?.activePhotoId ?? '')
          : cleanPhotoId,
      albumId: cleanAlbumId.isEmpty
          ? (_coViewState?.activeAlbumId ?? '')
          : cleanAlbumId,
    )) {
      return false;
    }

    final now = _nowMsProvider();
    final lastEmitted = _lastLocalDanmakuEmittedAtMs;
    if (lastEmitted != null &&
        now >= lastEmitted &&
        now - lastEmitted < _danmakuCooldownMs) {
      return false;
    }
    _recentLocalDanmakuTimestamps.removeWhere(
      (ts) => ts > now || now - ts >= _danmakuRateWindowMs,
    );
    if (_recentLocalDanmakuTimestamps.length >= _danmakuRateWindowMax) {
      return false;
    }

    _lastLocalDanmakuEmittedAtMs = now;
    _recentLocalDanmakuTimestamps.add(now);

    final canonicalPhotoId = cleanPhotoId.isEmpty
        ? (_coViewState?.activePhotoId ?? '')
        : _mergeEngine.resolveCanonicalPhotoId(cleanPhotoId);
    final base =
        _coViewState ??
        CoViewState(
          sessionId: 'cv_${_space.spaceId}',
          activeAlbumId: cleanAlbumId,
          activePhotoId: canonicalPhotoId,
          leaderMemberId: _myMemberId,
          leaderDeviceId: _myDeviceId,
          updatedAtMs: now,
          signalSenderDeviceId: _myDeviceId,
        );
    final resolvedAlbumId = cleanAlbumId.isNotEmpty
        ? cleanAlbumId
        : base.activeAlbumId;
    final resolvedPhotoId = canonicalPhotoId.isNotEmpty
        ? canonicalPhotoId
        : base.activePhotoId;
    final senderName = (_space.me?.displayName.trim().isNotEmpty ?? false)
        ? _space.me!.displayName.trim()
        : '我';

    final danmakuId = 'dmk_${_myDeviceId}_${now}_${++_localSeq}';
    _recordDanmakuAnchor(danmakuId, now);
    final item = CoViewDanmaku(
      danmakuId: danmakuId,
      senderMemberId: _myMemberId,
      senderDeviceId: _myDeviceId,
      senderName: senderName,
      photoId: resolvedPhotoId,
      text: cleanText,
      emittedAtMs: now,
      ttlMs: CoViewDanmaku.defaultTtlMs,
      styleTag: cleanStyleTag,
    );

    final mergedDanmaku = _mergeLiveDanmaku(
      existing: base.activeDanmaku,
      incoming: <CoViewDanmaku>[item],
      nowMs: now,
    );
    final next = base.copyWith(
      activeAlbumId: base.activeAlbumId.isEmpty
          ? resolvedAlbumId
          : base.activeAlbumId,
      activePhotoId: base.activePhotoId.isEmpty
          ? resolvedPhotoId
          : base.activePhotoId,
      updatedAtMs: now,
      activeRipples: base.liveRipplesAt(now),
      activeDanmaku: mergedDanmaku,
      participantDeviceIds: <String>{...base.participantDeviceIds, _myDeviceId},
      signalSenderDeviceId: _myDeviceId,
    );
    _coViewState = next;
    _notify();

    if (_canSendRealtimeCoViewSignal(_transport)) {
      await _transport!.sendCoViewSignal(next);
    }
    return true;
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
    if (_disposed) return false;
    if (LanAddressGuard.containsVaultOrTraversal(label) ||
        !SyncSecurityGuard.validateTextValue(
          label,
          fieldPath: 'coView.ripple.label',
        ).isAllowed) {
      return false;
    }
    final cleanLabel = SyncTextSanitizer.sanitizeSingleLine(
      label,
      maxGraphemes: 24,
    );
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
          signalSenderDeviceId: _myDeviceId,
        );
    if (base.activePhotoId.isNotEmpty &&
        !_isPhotoSafeForCoViewBroadcast(
          photoId: base.activePhotoId,
          albumId: base.activeAlbumId,
        )) {
      return false;
    }
    final ripple = CoViewRipple(
      rippleId: 'rip_${_myDeviceId}_${now}_${++_localSeq}',
      senderMemberId: _myMemberId,
      senderDeviceId: _myDeviceId,
      normalizedX: normalizedX,
      normalizedY: normalizedY,
      emittedAtMs: now,
      ttlMs: ttlMs,
      label: cleanLabel,
    );
    final mergedRipples = <CoViewRipple>[...base.liveRipplesAt(now), ripple];
    final liveDanmaku = _mergeLiveDanmaku(
      existing: base.activeDanmaku,
      incoming: const <CoViewDanmaku>[],
      nowMs: now,
    );
    final next = base.copyWith(
      updatedAtMs: now,
      normalizedFocusX: normalizedX,
      normalizedFocusY: normalizedY,
      activeRipples: mergedRipples,
      activeDanmaku: liveDanmaku,
      participantDeviceIds: <String>{...base.participantDeviceIds, _myDeviceId},
      signalSenderDeviceId: _myDeviceId,
    );
    _coViewState = next;
    _notify();

    if (!_canSendRealtimeCoViewSignal(_transport)) {
      return false;
    }
    return _transport!.sendCoViewSignal(next);
  }

  bool _canSendRealtimeCoViewSignal(CoupleSyncTransport? transport) {
    if (!isPaired || transport == null) return false;
    if (transport is CloudSyncTransport) {
      return transport.isAuthenticated && transport.isRealtimeWebSocketLive;
    }
    return true;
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

  /// 计算幂等覆写类出站操作的 LWW 合并语义键；追加事件类或带关联照片的心愿返回 `null`（完整保留）。
  String? _outboundCoalesceKey(SyncOp op) {
    final entityId = op.entityId.trim();
    switch (op.type) {
      case SyncOpType.albumMetaUpdate:
        return 'album_meta|$entityId';
      case SyncOpType.photoUpsert:
        // 严禁按 resolveCanonicalPhotoId 折叠不同 photoId 别名，防止同 sha256 孤儿被吞；
        // 仅在相同原始 entityId 下配合语义级合并保留前一条非空元数据。
        return 'photo_upsert|$entityId';
      case SyncOpType.photoFieldUpdate:
        final field = (op.payload['field'] as String?)?.trim() ?? '';
        return 'photo_field|${_mergeEngine.resolveCanonicalPhotoId(entityId)}|$field';
      case SyncOpType.photoReorder:
        return 'photo_reorder|${_mergeEngine.resolveCanonicalPhotoId(entityId)}';
      case SyncOpType.dualHeartToggle:
        return 'dual_heart|${_mergeEngine.resolveCanonicalPhotoId(entityId)}|${op.authorMemberId.trim()}';
      case SyncOpType.photoHideForMe:
        return 'photo_hide|${_mergeEngine.resolveCanonicalPhotoId(entityId)}|${op.authorMemberId.trim()}';
      case SyncOpType.diaryHighlightUpdate:
        return 'diary_highlight|$entityId|${op.authorMemberId.trim()}';
      case SyncOpType.spaceMetaUpdate:
        final field = (op.payload['field'] as String?)?.trim() ?? '';
        return 'space_meta|$entityId|$field';
      case SyncOpType.bucketPerspectiveUpsert:
        // 带 linkedPhotoId 的心愿打卡属于 G-Set 并集增量，严禁合并覆盖！
        final linkedPhotoId =
            (op.payload['linkedPhotoId'] as String?)?.trim() ?? '';
        if (linkedPhotoId.isNotEmpty) {
          return null;
        }
        return 'bucket_perspective|$entityId|${op.authorMemberId.trim()}';
      case SyncOpType.capsuleOpen:
        return 'capsule_open|$entityId';
      default:
        return null;
    }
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

  /// 对同键可合并操作执行无损语义合并（older.hlc <= newer.hlc），严格对齐 `CoupleSyncMergeEngine` 代数律：
  /// - `photoUpsert`：`takenAtMs`/`createdAtMs` 取非零最小值、`fileSizeBytes` 取最大值、
  ///   `sha256`/`thumbBlobHash`/`originalBlobHash` 取非空字典序最小，文本 LWW 字段非空覆盖、空继承；
  /// - `bucketPerspectiveUpsert`（仅无 linkedPhotoId）：仅 `completed == true` 参与 `completedAtMs` 比较，
  ///   `newerNote.isNotEmpty || newerMood.isNotEmpty` 整组采纳 `newer` 的 `(note, moodTag)`，同为空才继承 `older`。
  SyncOp _mergeCoalescedOp(SyncOp older, SyncOp newer) {
    if (newer.type == SyncOpType.photoUpsert) {
      final merged = Map<String, Object?>.from(older.payload);
      final olderTaken = (older.payload['takenAtMs'] as num?)?.toInt() ?? 0;
      final newerTaken = (newer.payload['takenAtMs'] as num?)?.toInt() ?? 0;
      final olderCreated =
          (older.payload['createdAtMs'] as num?)?.toInt() ??
          older.hlc.physicalMs;
      final newerCreated =
          (newer.payload['createdAtMs'] as num?)?.toInt() ??
          newer.hlc.physicalMs;
      final olderSize = (older.payload['fileSizeBytes'] as num?)?.toInt() ?? 0;
      final newerSize = (newer.payload['fileSizeBytes'] as num?)?.toInt() ?? 0;
      final olderSha =
          (older.payload['sha256'] as String?)?.trim().toLowerCase() ?? '';
      final newerSha =
          (newer.payload['sha256'] as String?)?.trim().toLowerCase() ?? '';
      final olderThumb = (older.payload['thumbBlobHash'] as String?)?.trim() ?? '';
      final newerThumb = (newer.payload['thumbBlobHash'] as String?)?.trim() ?? '';
      final olderOrig =
          (older.payload['originalBlobHash'] as String?)?.trim() ?? '';
      final newerOrig =
          (newer.payload['originalBlobHash'] as String?)?.trim() ?? '';
      final olderThumbEpoch =
          (older.payload['thumbBlobEpoch'] as num?)?.toInt() ?? 0;
      final newerThumbEpoch =
          (newer.payload['thumbBlobEpoch'] as num?)?.toInt() ?? 0;
      final olderOrigEpoch =
          (older.payload['originalBlobEpoch'] as num?)?.toInt() ?? 0;
      final newerOrigEpoch =
          (newer.payload['originalBlobEpoch'] as num?)?.toInt() ?? 0;
      final olderInvalidThumb = _parsePayloadStringSet(
        older.payload['replacesThumbBlobHash'],
      );
      final newerInvalidThumb = _parsePayloadStringSet(
        newer.payload['replacesThumbBlobHash'],
      );
      final olderInvalidOrig = _parsePayloadStringSet(
        older.payload['replacesOriginalBlobHash'],
      );
      final newerInvalidOrig = _parsePayloadStringSet(
        newer.payload['replacesOriginalBlobHash'],
      );

      const algebraFields = <String>{
        'takenAtMs',
        'createdAtMs',
        'fileSizeBytes',
        'sha256',
        'thumbBlobHash',
        'originalBlobHash',
        'thumbBlobEpoch',
        'originalBlobEpoch',
        'replacesThumbBlobHash',
        'replacesOriginalBlobHash',
      };
      for (final entry in newer.payload.entries) {
        final key = entry.key;
        if (algebraFields.contains(key)) continue;
        final val = entry.value;
        if (val == null) continue;
        if (val is String && val.trim().isEmpty) {
          final prev = merged[key];
          if (prev is String && prev.trim().isNotEmpty) {
            continue;
          }
        }
        if (val is num && val <= 0) {
          final prev = merged[key];
          if (prev is num && prev > 0) {
            continue;
          }
        }
        merged[key] = val;
      }

      if (older.payload.containsKey('takenAtMs') ||
          newer.payload.containsKey('takenAtMs')) {
        merged['takenAtMs'] = _coalesceMinNonZero(olderTaken, newerTaken);
      }
      merged['createdAtMs'] = _coalesceMinNonZero(olderCreated, newerCreated);
      if (older.payload.containsKey('fileSizeBytes') ||
          newer.payload.containsKey('fileSizeBytes')) {
        merged['fileSizeBytes'] = newerSize > olderSize ? newerSize : olderSize;
      }
      final mergedSha = _coalesceMinNonEmptyString(olderSha, newerSha);
      if (mergedSha.isNotEmpty ||
          older.payload.containsKey('sha256') ||
          newer.payload.containsKey('sha256')) {
        merged['sha256'] = mergedSha;
      }

      final mergedThumb = CoupleSyncMergeEngine.mergePhotoBlobHashReference(
        existingHash: olderThumb,
        existingEpoch: olderThumbEpoch,
        incomingHash: newerThumb,
        incomingEpoch: newerThumbEpoch,
        existingInvalidated: olderInvalidThumb,
        incomingInvalidated: newerInvalidThumb,
      );
      if (mergedThumb.hash.isNotEmpty ||
          older.payload.containsKey('thumbBlobHash') ||
          newer.payload.containsKey('thumbBlobHash')) {
        merged['thumbBlobHash'] = mergedThumb.hash;
      }
      if (mergedThumb.epoch > 0) {
        merged['thumbBlobEpoch'] = mergedThumb.epoch;
      } else {
        merged.remove('thumbBlobEpoch');
      }
      if (mergedThumb.invalidatedHashes.isNotEmpty) {
        final sortedInvalidThumb = mergedThumb.invalidatedHashes.toList()
          ..sort();
        merged['replacesThumbBlobHash'] = sortedInvalidThumb.length == 1
            ? sortedInvalidThumb.single
            : sortedInvalidThumb;
      } else {
        merged.remove('replacesThumbBlobHash');
      }

      final mergedOrig = CoupleSyncMergeEngine.mergePhotoBlobHashReference(
        existingHash: olderOrig,
        existingEpoch: olderOrigEpoch,
        incomingHash: newerOrig,
        incomingEpoch: newerOrigEpoch,
        existingInvalidated: olderInvalidOrig,
        incomingInvalidated: newerInvalidOrig,
      );
      if (mergedOrig.hash.isNotEmpty ||
          older.payload.containsKey('originalBlobHash') ||
          newer.payload.containsKey('originalBlobHash')) {
        merged['originalBlobHash'] = mergedOrig.hash;
      }
      if (mergedOrig.epoch > 0) {
        merged['originalBlobEpoch'] = mergedOrig.epoch;
      } else {
        merged.remove('originalBlobEpoch');
      }
      if (mergedOrig.invalidatedHashes.isNotEmpty) {
        final sortedInvalidOrig = mergedOrig.invalidatedHashes.toList()..sort();
        merged['replacesOriginalBlobHash'] = sortedInvalidOrig.length == 1
            ? sortedInvalidOrig.single
            : sortedInvalidOrig;
      } else {
        merged.remove('replacesOriginalBlobHash');
      }

      return SyncOp(
        protocolVersion: newer.protocolVersion,
        opId: newer.opId,
        spaceId: newer.spaceId,
        authorMemberId: newer.authorMemberId,
        deviceId: newer.deviceId,
        hlc: newer.hlc,
        type: newer.type,
        rawType: newer.rawType,
        entityId: newer.entityId,
        layer: newer.layer,
        payload: Map<String, Object?>.unmodifiable(merged),
        unknownFields: newer.unknownFields,
      );
    }

    if (newer.type == SyncOpType.bucketPerspectiveUpsert) {
      final merged = Map<String, Object?>.from(older.payload);
      final newerNote = (newer.payload['note'] as String?) ?? '';
      final newerMood = (newer.payload['moodTag'] as String?) ?? '';
      if (newerNote.isNotEmpty || newerMood.isNotEmpty) {
        merged['note'] = newerNote;
        merged['moodTag'] = newerMood;
        final newerNoteAt =
            (newer.payload['noteUpdatedAtMs'] as num?)?.toInt();
        merged['noteUpdatedAtMs'] =
            (newerNoteAt != null && newerNoteAt > 0)
            ? newerNoteAt
            : newer.hlc.physicalMs;
      } else {
        if (!merged.containsKey('note')) {
          merged['note'] = newer.payload['note'] ?? '';
        }
        if (!merged.containsKey('moodTag')) {
          merged['moodTag'] = newer.payload['moodTag'] ?? '';
        }
        final olderNote = (older.payload['note'] as String?) ?? '';
        final olderMood = (older.payload['moodTag'] as String?) ?? '';
        if (olderNote.isNotEmpty || olderMood.isNotEmpty) {
          final olderNoteAt =
              (older.payload['noteUpdatedAtMs'] as num?)?.toInt();
          merged['noteUpdatedAtMs'] =
              (olderNoteAt != null && olderNoteAt > 0)
              ? olderNoteAt
              : older.hlc.physicalMs;
        } else {
          merged.remove('noteUpdatedAtMs');
        }
      }
      final olderCompleted = older.payload['completed'] == true;
      final newerCompleted = newer.payload['completed'] == true;
      merged['completed'] = olderCompleted || newerCompleted;
      final olderAt = olderCompleted
          ? ((older.payload['completedAtMs'] as num?)?.toInt() ??
                older.hlc.physicalMs)
          : 0;
      final newerAt = newerCompleted
          ? ((newer.payload['completedAtMs'] as num?)?.toInt() ??
                newer.hlc.physicalMs)
          : 0;
      if (olderAt > 0 && newerAt > 0) {
        merged['completedAtMs'] = olderAt < newerAt ? olderAt : newerAt;
      } else if (newerAt > 0) {
        merged['completedAtMs'] = newerAt;
      } else if (olderAt > 0) {
        merged['completedAtMs'] = olderAt;
      } else {
        merged.remove('completedAtMs');
      }
      merged['linkedPhotoId'] = '';
      return SyncOp(
        protocolVersion: newer.protocolVersion,
        opId: newer.opId,
        spaceId: newer.spaceId,
        authorMemberId: newer.authorMemberId,
        deviceId: newer.deviceId,
        hlc: newer.hlc,
        type: newer.type,
        rawType: newer.rawType,
        entityId: newer.entityId,
        layer: newer.layer,
        payload: Map<String, Object?>.unmodifiable(merged),
        unknownFields: newer.unknownFields,
      );
    }

    return newer;
  }

  /// 向指定队列按语义键执行 LWW 幂等合并入队（同键按 HLC 升序执行语义合并，杜绝离线重复膨胀与元数据丢失）。
  void _enqueueCoalescedOp(List<SyncOp> queue, SyncOp op) {
    if (queue.any((existing) => existing.opId == op.opId)) {
      return;
    }
    final key = _outboundCoalesceKey(op);
    if (key == null) {
      queue.add(op);
      return;
    }

    final matched = <SyncOp>[];
    final removeIndices = <int>[];
    for (var i = 0; i < queue.length; i++) {
      final existing = queue[i];
      if (_outboundCoalesceKey(existing) == key) {
        matched.add(existing);
        removeIndices.add(i);
      }
    }
    if (matched.isEmpty) {
      queue.add(op);
      return;
    }
    matched.add(op);
    matched.sort((a, b) => a.hlc.compareTo(b.hlc));
    var merged = matched.first;
    for (var i = 1; i < matched.length; i++) {
      merged = _mergeCoalescedOp(merged, matched[i]);
    }
    for (var i = removeIndices.length - 1; i >= 0; i--) {
      queue.removeAt(removeIndices[i]);
    }
    queue.add(merged);
  }

  /// 冷启动或恢复快照后对历史待同步队列执行一次性 LWW 语义瘦身去重。
  void _coalescePendingOutboundQueue() {
    if (_pendingOutboundOps.length <= 1) return;
    final original = List<SyncOp>.of(_pendingOutboundOps);
    _pendingOutboundOps.clear();
    for (final op in original) {
      _enqueueCoalescedOp(_pendingOutboundOps, op);
    }
  }

  void _enqueueOutboundIfPaired(SyncOp op) {
    if (!isPaired) {
      // 单人未配对态 0 外联，也不积压伴侣同步队列。
      return;
    }

    if (op.layer == SpaceIsolationLayer.personal) {
      _enqueueCoalescedOp(_personalLayerOps, op);
      _trimPersonalLayerOps();
      return;
    }

    final albumId = _extractAlbumIdFromOp(op);
    final albumMeta = albumId.isNotEmpty ? _mergeEngine.albums[albumId] : null;
    if (op.type != SyncOpType.albumSurpriseReveal &&
        (op.layer == SpaceIsolationLayer.surpriseDraft ||
            (albumMeta != null && albumMeta.isSealedSurprise))) {
      final bucket = _heldSurpriseDraftOps.putIfAbsent(albumId, () => <SyncOp>[]);
      _enqueueCoalescedOp(bucket, op);
      return;
    }

    if (SyncSecurityGuard.canDeliverToPartner(
      op,
      albumMetas: _mergeEngine.albums,
    )) {
      _enqueueCoalescedOp(_pendingOutboundOps, op);
      _recordSharedOpArchive(op);
    }
  }

  void _recordSharedOpArchive(SyncOp op) {
    _enqueueCoalescedOp(_sharedOpArchive, op);
    if (_sharedOpArchive.length > _maxSharedOpArchiveEntries) {
      _sharedOpArchive.removeRange(
        0,
        _sharedOpArchive.length - _maxSharedOpArchiveEntries,
      );
    }
  }

  void _handleLanPeerConnectionEvent(
    LanRealtimeTransport transport,
    LanPeerConnectionEvent event,
  ) {
    if (_disposed || !isPaired || !identical(_transport, transport)) return;
    if (event.connected) {
      _outboundFlushConsecutiveFailures = 0;
      _outboundFlushBackoffUntilMs = 0;
      _lastTransportDiagnosticError = null;
      if (_attentionReason != null &&
          _unverifiedRemoteUnbindSignal == null &&
          !_orphanNativeLockDetected) {
        _attentionReason = null;
      }
      _setPartnerOnlineState(true, peerId: event.peerId, notify: false);
      _space = _space.copyWith(syncStatus: _deriveHealthyStatus());
      _notify();
      unawaited(_flushOutboundSerialized(ignoreBackoff: true));
      unawaited(
        transport.sendSyncHello(
          knownOpIds: _mergeEngine.appliedOpIds,
          targetPeerId: event.peerId,
          stateDigest: _mergeEngine.computeDeterministicDigest(),
          supportsFilteredCheckpoint: true,
        ),
      );
      onRequestBackfill?.call();
    } else {
      final stillHasAny = transport.hasConnectedPeer;
      _setPartnerOnlineState(
        stillHasAny,
        peerId: stillHasAny ? event.peerId : null,
        notify: false,
      );
      _space = _space.copyWith(syncStatus: _deriveHealthyStatus());
      _notify();
    }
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

  /// 兼容旧签名转发至 [LanSyncHelloEvent] 处理器（不重复绑定两个回调避免双发）。
  Future<void> _handleLanPeerSyncHello(
    String peerId,
    Set<String> peerKnownOpIds,
  ) {
    return _handleLanSyncHelloEvent(
      LanSyncHelloEvent(
        peerId: peerId,
        knownOpIds: peerKnownOpIds,
        supportsFilteredCheckpoint: false,
        receivedAtMs: _nowMsProvider(),
      ),
    );
  }

  /// R8：处理对端 LAN `sync_hello` 互拉与能力协商事件：
  /// - 严格校验 peerId 归属合法成员且未吊销；
  /// - `stateDigest` 与本机一致时零字节短路跳过；
  /// - 新版本对端下发安全分片的加密 `filteredCheckpointV1`（完整持久化状态）；
  /// - 老版本对端执行无 `_sharedOpArchive.isEmpty` 短路的增强全实体合成补推。
  Future<void> _handleLanSyncHelloEvent(LanSyncHelloEvent event) async {
    if (_disposed || !isPaired) return;
    final transport = _transport;
    if (transport is! LanRealtimeTransport || !transport.hasConnectedPeer) {
      return;
    }
    final cleanPeerId = event.peerId.trim();
    if (cleanPeerId == _myDeviceId ||
        !transport.connectedPeerIds.contains(cleanPeerId)) {
      return;
    }
    if (_mergeEngine.isDeviceRevoked(cleanPeerId) ||
        _blockedReplayDeviceIds.contains(cleanPeerId)) {
      return;
    }

    final partner = _space.partner;
    if (partner == null) return;

    final isSameMemberDevice =
        (_space.me?.devices.any((d) => d.deviceId == cleanPeerId) ?? false) ||
        _mergeEngine
            .devicesForMember(_myMemberId)
            .any((d) => d.deviceId == cleanPeerId);
    final localDigest = _mergeEngine.computeDeterministicDigest();
    if (event.stateDigest != null &&
        event.stateDigest!.trim().isNotEmpty &&
        event.stateDigest!.trim() == localDigest) {
      return;
    }

    final spaceId = _space.spaceId;
    final sessionGen = _transportSessionGeneration;
    bool canSend() =>
        _isCurrentSyncSession(spaceId, transport, sessionGen) &&
        transport.connectedPeerIds.contains(cleanPeerId) &&
        !_mergeEngine.isDeviceRevoked(cleanPeerId) &&
        !_blockedReplayDeviceIds.contains(cleanPeerId);

    final filtered = _mergeEngine.exportFilteredSnapshotForPeer(
      isSameMemberDevice: isSameMemberDevice,
      myMemberId: _myMemberId,
    );
    if (event.supportsFilteredCheckpoint) {
      final chunks = _splitFilteredSnapshotChunks(filtered);
      final now = _nowMsProvider();
      for (var i = 0; i < chunks.length; i++) {
        if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) return;
        final chunkOp = SyncOp(
          opId: 'cp_filtered_${_myDeviceId}_${now}_${++_localSeq}',
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.checkpointCompacted,
          entityId: spaceId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'filteredCheckpointV1': chunks[i],
            'chunkIndex': i,
            'chunkTotal': chunks.length,
          },
        );
        if (!_fitsFilteredCheckpointBudget(chunks[i]) ||
            !SyncSecurityGuard.validateOp(chunkOp).isAllowed) {
          if (canSend()) _setAttention('局域网历史补传未完成：部分历史记录超出同步限制');
          return;
        }
        if (!await _sendLanHistoryBatch(transport, cleanPeerId, [
          chunkOp,
        ], canSend)) {
          return;
        }
      }
      return;
    }

    // 兼容老版本对端：先发 archive 差集，再无条件按合并引擎完整持久化状态合成幂等全实体补推。
    final peerKnownOpIds = event.knownOpIds;
    final historyRevision = SyncCryptoHelper.digestHex(jsonEncode(filtered));
    String legacyReplayId(String kind, String entityId) {
      // A changed checkpoint must be eligible for replay after the old ID
      // was acknowledged. Hash the ID to stay within legacy frame limits.
      final stamp = SyncCryptoHelper.digestHex(
        '$kind|$_myDeviceId|$entityId|$historyRevision',
      );
      return 'sync_hello_${kind}_$stamp';
    }

    final opsToSend = <SyncOp>[];
    final queuedOpIds = <String>{};

    void tryEnqueue(SyncOp op) {
      if (peerKnownOpIds.contains(op.opId) || !queuedOpIds.add(op.opId)) {
        return;
      }
      final deliverable = isSameMemberDevice
          ? SyncSecurityGuard.canDeliverToOwnDevice(op)
          : SyncSecurityGuard.canDeliverToPartner(
              op,
              albumMetas: _mergeEngine.albums,
            );
      if (deliverable) {
        opsToSend.add(op);
      }
    }

    for (final op in _sharedOpArchive) {
      tryEnqueue(op);
    }

    final allowedAlbumIds = <String>{};
    for (final meta in _mergeEngine.albums.values) {
      if (meta.layer != SpaceIsolationLayer.shared || meta.isSealedSurprise) {
        continue;
      }
      allowedAlbumIds.add(meta.albumId);
      final synthId = legacyReplayId('album', meta.albumId);
      tryEnqueue(
        SyncOp(
          opId: synthId,
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.albumMetaUpdate,
          entityId: meta.albumId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'albumId': meta.albumId,
            'title': meta.title,
            'collabMode': meta.collabMode.storageValue,
            'layer': meta.layer.storageValue,
            'curatorMemberId': meta.curatorMemberId,
            'isSurpriseRevealed': meta.isSurpriseRevealed,
            'surpriseTeaserTitle': meta.surpriseTeaserTitle,
          },
        ),
      );
    }

    final allowedPhotoIds = <String>{};
    for (final photo in _mergeEngine.photos.values) {
      if (photo.layer != SpaceIsolationLayer.shared) {
        continue;
      }
      final albumMeta = _mergeEngine.albums[photo.albumId];
      if (albumMeta != null && !allowedAlbumIds.contains(photo.albumId)) {
        continue;
      }
      allowedPhotoIds.add(photo.photoId);
      final thumbEpoch = _mergeEngine.thumbBlobEpochFor(photo.photoId);
      final origEpoch = _mergeEngine.originalBlobEpochFor(photo.photoId);
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('photo', photo.photoId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.photoUpsert,
          entityId: photo.photoId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'albumId': photo.albumId,
            'sha256': photo.sha256,
            'caption': photo.caption,
            'location': photo.location,
            'dateLabel': photo.dateLabel,
            if (photo.timeLabel.isNotEmpty) 'timeLabel': photo.timeLabel,
            'weatherTag': photo.weatherTag,
            'orderKey': photo.orderKey,
            'takenAtMs': photo.takenAtMs,
            'createdAtMs': photo.createdAtMs,
            'thumbBlobHash': photo.thumbBlobHash,
            'originalBlobHash': photo.originalBlobHash,
            if (thumbEpoch > 0) 'thumbBlobEpoch': thumbEpoch,
            if (origEpoch > 0) 'originalBlobEpoch': origEpoch,
            'fileSizeBytes': photo.fileSizeBytes,
          },
        ),
      );
      if (photo.isTrashed) {
        final trashEntry = _mergeEngine.trashBin[photo.photoId];
        tryEnqueue(
          SyncOp(
            opId: legacyReplayId('trash', photo.photoId),
            spaceId: spaceId,
            authorMemberId: _myMemberId,
            deviceId: _myDeviceId,
            hlc: _hlcClock.nextLocal(),
            type: SyncOpType.photoSoftTrash,
            entityId: photo.photoId,
            layer: SpaceIsolationLayer.shared,
            payload: <String, Object?>{
              'albumId': photo.albumId,
              'confirmedByBoth': true,
              'reason': trashEntry?.reason ?? '',
            },
          ),
        );
      }
      if (photo.likedByMemberIds.contains(_myMemberId)) {
        tryEnqueue(
          SyncOp(
            opId: legacyReplayId('heart', photo.photoId),
            spaceId: spaceId,
            authorMemberId: _myMemberId,
            deviceId: _myDeviceId,
            hlc: _hlcClock.nextLocal(),
            type: SyncOpType.dualHeartToggle,
            entityId: photo.photoId,
            layer: SpaceIsolationLayer.shared,
            payload: <String, Object?>{
              'albumId': photo.albumId,
              'memberId': _myMemberId,
              'liked': true,
            },
          ),
        );
      }
    }

    for (final diary in _mergeEngine.allDiaryEntries) {
      if (diary.authorMemberId != _myMemberId) continue;
      final diaryLayer =
          _mergeEngine.diaryLayerById(diary.entryId) ??
          SpaceIsolationLayer.shared;
      if (diaryLayer != SpaceIsolationLayer.shared) continue;
      final canonicalPhotoId = _mergeEngine.resolveCanonicalPhotoId(
        diary.photoId,
      );
      if (_mergeEngine.photos.containsKey(canonicalPhotoId) &&
          !allowedPhotoIds.contains(canonicalPhotoId)) {
        continue;
      }
      final albumId = _mergeEngine.photos[canonicalPhotoId]?.albumId ?? '';
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('diary', diary.entryId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.diaryAppend,
          entityId: diary.entryId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'albumId': albumId,
            'photoId': canonicalPhotoId,
            'createdAtMs': diary.createdAtMs,
            'text': diary.text,
            'voiceBlobHash': diary.voiceBlobHash,
            if (diary.voiceCipherSha256.isNotEmpty)
              'voiceCipherSha256': diary.voiceCipherSha256,
            'voiceDurationMs': diary.voiceDurationMs,
            'waveformBars': diary.waveformBars,
          },
        ),
      );
    }

    for (final pin in _mergeEngine.pinNotes.values) {
      if (pin.isDeleted || pin.authorMemberId != _myMemberId) continue;
      final canonicalPhotoId = _mergeEngine.resolveCanonicalPhotoId(
        pin.photoId,
      );
      if (_mergeEngine.photos.containsKey(canonicalPhotoId) &&
          !allowedPhotoIds.contains(canonicalPhotoId)) {
        continue;
      }
      final albumId = _mergeEngine.photos[canonicalPhotoId]?.albumId ?? '';
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('pin', pin.noteId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.pinNoteUpsert,
          entityId: pin.noteId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'albumId': albumId,
            'photoId': canonicalPhotoId,
            'normalizedX': pin.clampedX,
            'normalizedY': pin.clampedY,
            'text': pin.text,
            'colorTag': pin.colorTag,
            'createdAtMs': pin.createdAtMs,
          },
        ),
      );
    }

    for (final bucket in _mergeEngine.bucketRecords.values) {
      final myNote = bucket.notesByMember[_myMemberId];
      final completedByMe = bucket.completedByMemberIds.contains(_myMemberId);
      if (myNote == null && !completedByMe) continue;
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('bucket', bucket.bucketItemId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.bucketPerspectiveUpsert,
          entityId: bucket.bucketItemId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'note': myNote?.note ?? '',
            'moodTag': myNote?.moodTag ?? '',
            'completed': completedByMe,
            'completedAtMs':
                bucket.completedAtMs ?? myNote?.updatedAtMs ?? _nowMsProvider(),
            'linkedPhotoId': bucket.linkedPhotoIds.isNotEmpty
                ? bucket.linkedPhotoIds.first
                : '',
          },
        ),
      );
    }

    for (final cap in _mergeEngine.capsules.values) {
      if (cap.senderMemberId != _myMemberId) continue;
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('capsule', cap.capsuleId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.capsuleDeliver,
          entityId: cap.capsuleId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'title': cap.title,
            'unlockAtMs': cap.unlockAtMs,
            'createdAtMs': cap.createdAtMs,
            'sealedCiphertextB64': cap.sealedCiphertextB64,
          },
        ),
      );
    }

    final annivs = _mergeEngine.anniversariesSnapshot;
    final primaryAnniv = _mergeEngine.primaryAnniversaryDateSnapshot;
    if (annivs.isNotEmpty ||
        (primaryAnniv != null && primaryAnniv.isNotEmpty)) {
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('anniversaries', spaceId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.spaceMetaUpdate,
          entityId: spaceId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            if (annivs.isNotEmpty) 'anniversaries': annivs,
            if (primaryAnniv != null && primaryAnniv.isNotEmpty)
              'primaryAnniversaryDate': primaryAnniv,
          },
        ),
      );
    }

    if (opsToSend.isEmpty) return;

    const batchSize = 50;
    for (var i = 0; i < opsToSend.length; i += batchSize) {
      if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) return;
      final end = (i + batchSize < opsToSend.length)
          ? i + batchSize
          : opsToSend.length;
      final slice = opsToSend.sublist(i, end);
      if (!await _sendLanHistoryBatch(transport, cleanPeerId, slice, canSend)) {
        return;
      }
    }
  }

  Future<bool> _sendLanHistoryBatch(
    LanRealtimeTransport transport,
    String peerId,
    List<SyncOp> batch,
    bool Function() canSend,
  ) async {
    if (!canSend()) return false;
    try {
      final envelope = await _sealEnvelope(batch);
      for (var attempt = 0; attempt < 3 && canSend(); attempt++) {
        final result = await transport.pushEnvelopes([
          envelope,
        ], targetPeerId: peerId);
        if (result.accepted && result.acceptedCount == 1) return true;
        if (attempt < 2 && canSend()) {
          await Future<void>.delayed(
            Duration(milliseconds: 200 * (attempt + 1)),
          );
        }
      }
    } catch (_) {
      // Keep the existing history available for the next exchange.
    }
    if (canSend()) _setAttention('局域网历史补传未完成，请重新连线后重试');
    return false;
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

  void _setPartnerOnlineState(
    bool online, {
    String? peerId,
    bool notify = true,
  }) {
    final partner = _space.partner;
    if (partner == null) return;
    final cleanPeerId = peerId?.trim() ?? '';
    final now = _nowMsProvider();
    var changed = false;
    final updatedDevices = partner.devices.map((d) {
      final matchesTarget =
          cleanPeerId.isEmpty ||
          d.deviceId == cleanPeerId ||
          partner.devices.length == 1;
      if (!matchesTarget) return d;
      if (d.isOnline == online && (!online || d.lastSeenAtMs >= now)) {
        return d;
      }
      changed = true;
      return d.copyWith(
        isOnline: online,
        lastSeenAtMs: online ? now : d.lastSeenAtMs,
      );
    }).toList(growable: false);
    if (!changed) return;
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == partner.memberId
              ? m.copyWith(devices: updatedDevices)
              : m,
        )
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);
    if (notify) {
      _notify();
    }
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

  Future<void> _tryImmediateFlush() async {
    if (!isPaired || _pendingOutboundOps.isEmpty) return;
    final transport = _transport;
    if (transport == null || !transport.connectionState.isReadyForTransfer) {
      _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
      return;
    }
    await _flushOutboundSerialized();
  }

  /// 估算单条出站 Op 的 JSON UTF-8 字节开销，供确定性分批与单条超大死信隔离使用。
  static int _estimateOutboundOpBytes(SyncOp op) {
    try {
      return utf8.encode(jsonEncode(op.toJson())).length;
    } catch (_) {
      return 256;
    }
  }

  /// 串行防重入出站队列冲刷：按分批 `sentOpIds` 精准清除已确认送达的操作，
  /// 结合指数退避冷却与错误短路，彻底杜绝并发重试雪崩与单批超大被 413 永久卡死。
  Future<({int pushed, int blocked, String? error})> _flushOutboundSerialized({
    bool ignoreBackoff = false,
    bool retriedAfterInFlight = false,
  }) {
    if (ignoreBackoff) {
      _outboundFlushConsecutiveFailures = 0;
      _outboundFlushBackoffUntilMs = 0;
    } else if (_outboundFlushBackoffUntilMs > _nowMsProvider()) {
      if (isPaired && _pendingOutboundOps.isNotEmpty) {
        _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
      }
      return Future<({int pushed, int blocked, String? error})>.value(
        (pushed: 0, blocked: 0, error: 'outbound_backoff_active'),
      );
    }

    final inFlight = _outboundFlushInFlight;
    if (inFlight != null) {
      final spaceId = _space.spaceId;
      final originalTransport = _transport;
      return inFlight.then((prevResult) {
        if (originalTransport == null ||
            !_isCurrentSyncContext(spaceId, originalTransport)) {
          return (pushed: 0, blocked: 0, error: 'sync_context_changed');
        }
        final transport = _transport;
        final canTransferNow =
            isPaired &&
            _pendingOutboundOps.isNotEmpty &&
            transport != null &&
            transport.connectionState.isReadyForTransfer &&
            (transport is! LanRealtimeTransport || transport.hasConnectedPeer);
        // R2-NS-09: 普通自动冲刷遇错立即短路防重试雪崩；
        // 但 ignoreBackoff == true（如 LAN 刚建连或用户显式 syncNow）汇入即将失败的飞行中批次时，
        // 若通道已就绪且队列非空，清退避并至多追加 1 轮冲刷（防无限递归）。
        if (prevResult.error != null) {
          if (!ignoreBackoff || retriedAfterInFlight || !canTransferNow) {
            return prevResult;
          }
          _outboundFlushConsecutiveFailures = 0;
          _outboundFlushBackoffUntilMs = 0;
          return _flushOutboundSerialized(
            ignoreBackoff: true,
            retriedAfterInFlight: true,
          );
        }
        if (canTransferNow &&
            !retriedAfterInFlight &&
            (ignoreBackoff ||
                _outboundFlushBackoffUntilMs <= _nowMsProvider())) {
          return _flushOutboundSerialized(
            ignoreBackoff: ignoreBackoff,
            retriedAfterInFlight: true,
          );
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

  void _recordOutboundFlushFailure() {
    _outboundFlushConsecutiveFailures =
        (_outboundFlushConsecutiveFailures + 1).clamp(1, 10);
    final shift = (_outboundFlushConsecutiveFailures - 1).clamp(0, 5);
    final delayMs = (1000 << shift).clamp(1000, 30000);
    _outboundFlushBackoffUntilMs = _nowMsProvider() + delayMs;
  }

  Future<({int pushed, int blocked, String? error})>
  _runOutboundFlushLoop() async {
    final spaceId = _space.spaceId;
    var totalPushed = 0;
    var totalBlocked = 0;

    for (var round = 0; round < 256; round++) {
      if (!isPaired || _pendingOutboundOps.isEmpty) break;
      final transport = _transport;
      if (transport == null ||
          !transport.connectionState.isReadyForTransfer ||
          (transport is LanRealtimeTransport && !transport.hasConnectedPeer)) {
        _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
        break;
      }

      final isCloud = transport.kind == SyncTransportKind.cloud;
      final maxBatchBytes = isCloud
          ? _maxOutboundBatchBytesCloud
          : _maxOutboundBatchBytesLocal;
      final maxSingleOpBytes = isCloud
          ? _maxSingleOpBytesCloud
          : _maxSingleOpBytesLocal;

      final snapshot = List<SyncOp>.of(_pendingOutboundOps);
      final batch = <SyncOp>[];
      var batchBytes = 0;
      final removeFromPendingIds = <String>{};

      for (final op in snapshot) {
        if (!SyncSecurityGuard.validateOp(op).isAllowed) {
          removeFromPendingIds.add(op.opId);
          totalBlocked += 1;
          continue;
        }
        if (!SyncSecurityGuard.canDeliverToPartner(
          op,
          albumMetas: _mergeEngine.albums,
        )) {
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
          continue;
        }

        final opBytes = _estimateOutboundOpBytes(op);
        if (opBytes > maxSingleOpBytes) {
          // 单条超大异常 Op 隔离至死信池，严防单条异常载荷导致整条同步队列永久 413 死锁。
          removeFromPendingIds.add(op.opId);
          totalBlocked += 1;
          _deadLetterOutboundOps.add(op);
          if (_deadLetterOutboundOps.length > _maxDeadLetterOps) {
            _deadLetterOutboundOps.removeRange(
              0,
              _deadLetterOutboundOps.length - _maxDeadLetterOps,
            );
          }
          _setAttention('已隔离单条超限同步操作(${op.type.name})，其余同步不受影响');
          continue;
        }

        if (batch.isNotEmpty &&
            (batch.length >= _maxOutboundBatchOps ||
                batchBytes + opBytes > maxBatchBytes)) {
          break;
        }
        batch.add(op);
        batchBytes += opBytes;
      }

      if (removeFromPendingIds.isNotEmpty) {
        _pendingOutboundOps.removeWhere(
          (op) => removeFromPendingIds.contains(op.opId),
        );
        _schedulePersist();
      }

      if (batch.isEmpty) {
        if (_pendingOutboundOps.isEmpty) break;
        continue;
      }

      SyncEnvelopeV1 envelope;
      try {
        envelope = await _sealEnvelope(batch);
      } on SyncEnvelopeAuthException catch (e) {
        if (!_isCurrentSyncContext(spaceId, transport)) {
          return (
            pushed: totalPushed,
            blocked: totalBlocked,
            error: 'sync_context_changed',
          );
        }
        _recordOutboundFlushFailure();
        _setAttention('出站加密失败：${e.message}');
        return (pushed: totalPushed, blocked: totalBlocked, error: e.message);
      }

      if (!_isCurrentSyncContext(spaceId, transport)) {
        return (
          pushed: totalPushed,
          blocked: totalBlocked,
          error: 'sync_context_changed',
        );
      }
      // A queued operation can be withdrawn while the envelope is sealing.
      if (batch.any(
        (op) => !SyncSecurityGuard.canDeliverToPartner(
          op,
          albumMetas: _mergeEngine.albums,
        ),
      )) {
        continue;
      }
      final pushRes = await transport.pushEnvelopes(<SyncEnvelopeV1>[envelope]);
      if (!_isCurrentSyncContext(spaceId, transport)) {
        return (
          pushed: totalPushed,
          blocked: totalBlocked,
          error: 'sync_context_changed',
        );
      }
      if (!pushRes.accepted) {
        if (_isSpaceUnboundErrorCode(pushRes.errorCode)) {
          await _handleRemoteUnbindSignal(
            RemoteUnbindSignal(
              spaceId: spaceId,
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
        _recordOutboundFlushFailure();
        if (isPaired) {
          _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
        }
        return (
          pushed: totalPushed,
          blocked: totalBlocked,
          error: pushRes.errorMessage ?? pushRes.errorCode,
        );
      }

      _outboundFlushConsecutiveFailures = 0;
      _outboundFlushBackoffUntilMs = 0;
      final sentOpIds = batch.map((op) => op.opId).toSet();
      _pendingOutboundOps.removeWhere((op) => sentOpIds.contains(op.opId));
      totalPushed += batch.length;
      _schedulePersist();
    }

    if (isPaired && _attentionReason == null) {
      _setSyncStatus(_deriveHealthyStatus());
    }
    return (pushed: totalPushed, blocked: totalBlocked, error: null);
  }

  Future<({int applied, int blocked, bool authFailed})> _handleInboundEnvelope(
    SyncEnvelopeV1 envelope, {
    required CoupleSyncTransport transport,
    bool fromOfflinePull = false,
  }) async {
    if (!_isCurrentSyncContext(envelope.spaceId, transport)) {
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
      if (!_isCurrentSyncContext(envelope.spaceId, transport)) {
        return (applied: 0, blocked: 0, authFailed: false);
      }
      _setAttention('收到无法通过 E2EE 验签的同步包：${e.message}');
      return (applied: 0, blocked: 1, authFailed: true);
    }

    if (!_isCurrentSyncContext(envelope.spaceId, transport)) {
      return (applied: 0, blocked: 0, authFailed: false);
    }

    var applied = 0;
    var blocked = 0;
    var memberDevicesChanged = false;
    var selfDeviceRevoked = false;
    String selfRevokeInitiatorDeviceId = '';
    final appliedOps = <SyncOp>[];
    final filteredCheckpointDiffs = <FilteredSnapshotMergeResult>[];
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

      if (op.type == SyncOpType.checkpointCompacted &&
          op.payload['filteredCheckpointV1'] is Map) {
        final rawCp = op.payload['filteredCheckpointV1'] as Map;
        final checkpointMap = <String, Object?>{
          for (final entry in rawCp.entries) entry.key.toString(): entry.value,
        };
        _hlcClock.receiveRemote(op.hlc);
        final diff = _mergeEngine.mergeFilteredSnapshot(
          checkpointMap,
          senderMemberId: envelope.senderMemberId,
          myMemberId: _myMemberId,
          allowedMemberIds: allowedMembers,
          revokedDeviceIds: _blockedReplayDeviceIds,
        );
        if (diff.didMutate) {
          applied += 1;
          filteredCheckpointDiffs.add(diff);
          if (diff.spaceMetaUpdated || diff.revokedDeviceIdsAdded.isNotEmpty) {
            memberDevicesChanged = true;
          }
          if (diff.revokedDeviceIdsAdded.contains(_myDeviceId) &&
              envelope.senderMemberId == _myMemberId &&
              envelope.senderDeviceId != _myDeviceId) {
            selfDeviceRevoked = true;
            selfRevokeInitiatorDeviceId = envelope.senderDeviceId;
          }
        }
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
        if (op.type == SyncOpType.spaceMetaUpdate && !_hasLocalPartnerAlias) {
          final incomingName =
              (op.payload['memberDisplayName'] as String?)?.trim() ?? '';
          if (incomingName.isNotEmpty &&
              op.authorMemberId != _myMemberId &&
              SyncSecurityGuard.validateTextValue(
                incomingName,
                fieldPath: 'memberDisplayName',
              ).isAllowed) {
            final myName = _space.me?.displayName ?? '我';
            final safeName = _resolveSafePartnerDisplayName(
              incomingName,
              myDisplayName: myName,
            );
            final updatedMembers = _space.members
                .map(
                  (m) => m.memberId == op.authorMemberId
                      ? m.copyWith(displayName: safeName)
                      : m,
                )
                .toList(growable: false);
            _space = _space.copyWith(members: updatedMembers);
          }
        }
        _recordRemoteActivityFromOp(op, res.canonicalEntityId);
      }
    }

    if (applied > 0) {
      _syncSpaceAlbumMetaFromEngine();
      if (memberDevicesChanged) {
        _syncMemberDevicesFromEngine(appliedOps);
      }
      if (filteredCheckpointDiffs.any((d) => d.spaceMetaUpdated) &&
          !_hasLocalPartnerAlias) {
        final mergedNames = _mergeEngine.memberDisplayNames;
        if (mergedNames.isNotEmpty) {
          final myName = _space.me?.displayName ?? '我';
          final updatedMembers = _space.members
              .map((m) {
                if (m.memberId == _myMemberId) return m;
                final rawName = mergedNames[m.memberId]?.trim() ?? '';
                if (rawName.isEmpty ||
                    !SyncSecurityGuard.validateTextValue(
                      rawName,
                      fieldPath: 'memberDisplayName',
                    ).isAllowed) {
                  return m;
                }
                return m.copyWith(
                  displayName: _resolveSafePartnerDisplayName(
                    rawName,
                    myDisplayName: myName,
                  ),
                );
              })
              .toList(growable: false);
          _space = _space.copyWith(members: updatedMembers);
        }
      }
      final trackProjection = onPersistRemoteProjections != null;
      if (trackProjection) {
        _remoteProjectionRevision++;
        _remoteProjectionBuildsInFlight++;
      }
      try {
        if (_remoteOpsAppliedListeners.isNotEmpty && appliedOps.isNotEmpty) {
          final listeners = List<RemoteOpsAppliedCallback>.of(
            _remoteOpsAppliedListeners,
          );
          final unmodifiableOps = List<SyncOp>.unmodifiable(appliedOps);
          for (final listener in listeners) {
            listener(unmodifiableOps);
          }
        }
        if (filteredCheckpointDiffs.isNotEmpty) {
          final mergedDiff = filteredCheckpointDiffs.length == 1
              ? filteredCheckpointDiffs.single
              : _combineFilteredMergeResults(filteredCheckpointDiffs);
          final cpHandler = onRemoteFilteredCheckpointMerged;
          if (cpHandler != null) {
            await cpHandler(mergedDiff);
          }
        }
      } finally {
        if (trackProjection) _remoteProjectionBuildsInFlight--;
        _notify();
      }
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
    _transportSessionGeneration += 1;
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
    _cloudDiagnosticsSub = null;
    final prevTransport = _transport;
    _transport = null;
    _activeTransportConfig = null;
    _lastCloudDiagnostics = null;
    if (prevTransport is LanRealtimeTransport) {
      if (prevTransport.onPeerSyncHelloReceived == _handleLanPeerSyncHello) {
        prevTransport.onPeerSyncHelloReceived = null;
      }
      if (prevTransport.onPeerSyncHelloEvent == _handleLanSyncHelloEvent) {
        prevTransport.onPeerSyncHelloEvent = null;
      }
    }

    _pendingOutboundOps.clear();
    _sharedOpArchive.clear();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _deadLetterOutboundOps.clear();
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;
    _recentPinTimestampsByPhoto.clear();
    _recentInboundCoViewBySender.clear();
    _unverifiedRemoteUnbindSignal = null;
    _lastTransportDiagnosticError = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _quarantinedRemoteSourceIds.clear();
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _coViewState = null;
    _resetCoViewDanmakuTracking();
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

    final meOnly = _ensureMeMember();
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    _loadFailed = false;
    _hasLocalPartnerAlias = false;
    _space = _space.copyWith(
      members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
      pairingState: CouplePairingState.unboundLocalCopy,
      spaceKeyId: '',
      spaceKeyFingerprint: '',
      safetyEmblems: const <SafetySealEmblem>[],
      safetyVerified: false,
      safetyVerificationScope: SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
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

    // 异步顺序落盘原生墓碑、清理云端安全存储会话凭据、销毁 Keystore 主密钥与硬件排他锁并立即持久化快照，
    // 最后非阻塞回收旧传输句柄，严防在入站流回调链路内同步 await prevTransport.dispose() 挂起。
    if (prevTransport is CloudSyncTransport) {
      try {
        await prevTransport.clearPersistedSession(spaceId: oldSpaceId);
      } catch (_) {}
    }
    await clearPersistedCloudSession(spaceId: oldSpaceId);
    await _tryNativeMarkSpaceUnboundTombstone(oldSpaceId);
    final clearedKey = await _tryNativeClearSpaceKey(oldSpaceId);
    if (!clearedKey) {
      await _tryNativeForceResetOrphanLock(
        reason: 'partner_initiated_unbind_cleanup',
      );
    }
    if (enableDiskPersistence) {
      await flushChanges();
    }
    unawaited(
      envSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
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
      cloudDiagSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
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
  /// 立即断开同步通道、清理云端安全存储凭据、销毁本机空间主密钥与排他锁并安全回落单人离线态。
  Future<void> _handleSelfDeviceRevoked({
    required String initiatorDeviceId,
  }) async {
    final oldSpaceId = _space.spaceId;
    final now = _nowMsProvider();
    _transportSessionGeneration += 1;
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
    _cloudDiagnosticsSub = null;
    final prevTransport = _transport;
    _transport = null;
    _activeTransportConfig = null;
    _lastCloudDiagnostics = null;
    if (prevTransport is LanRealtimeTransport) {
      if (prevTransport.onPeerSyncHelloReceived == _handleLanPeerSyncHello) {
        prevTransport.onPeerSyncHelloReceived = null;
      }
      if (prevTransport.onPeerSyncHelloEvent == _handleLanSyncHelloEvent) {
        prevTransport.onPeerSyncHelloEvent = null;
      }
    }

    _pendingOutboundOps.clear();
    _sharedOpArchive.clear();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _deadLetterOutboundOps.clear();
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;
    _recentPinTimestampsByPhoto.clear();
    _recentInboundCoViewBySender.clear();
    _unverifiedRemoteUnbindSignal = null;
    _lastTransportDiagnosticError = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _quarantinedRemoteSourceIds.clear();
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _coViewState = null;
    _resetCoViewDanmakuTracking();
    _discoveredPeers = const <SyncPeerPresence>[];
    _attentionReason = '此设备已被你的主设备移除授权，已自动断开同步并清除空间密钥';

    final meOnly = _ensureMeMember();
    final myDev = meOnly.findDevice(_myDeviceId);
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    _loadFailed = false;
    _hasLocalPartnerAlias = false;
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
      safetyVerificationScope: SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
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

    if (prevTransport is CloudSyncTransport) {
      try {
        await prevTransport.clearPersistedSession(spaceId: oldSpaceId);
      } catch (_) {}
    }
    await clearPersistedCloudSession(spaceId: oldSpaceId);
    final clearedSelf = await _tryNativeClearSpaceKey(oldSpaceId);
    if (!clearedSelf) {
      await _tryNativeForceResetOrphanLock(reason: 'self_device_revoked');
    }
    if (enableDiskPersistence) {
      await flushChanges();
    }
    unawaited(
      envSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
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
      cloudDiagSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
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

  void _resetCoViewDanmakuTracking() {
    _danmakuLocalAnchors.clear();
    _lastLocalDanmakuEmittedAtMs = null;
    _recentLocalDanmakuTimestamps.clear();
  }

  void _recordDanmakuAnchor(String danmakuId, int anchorMs) {
    final cleanId = danmakuId.trim();
    if (cleanId.isEmpty) return;
    if (_danmakuLocalAnchors.containsKey(cleanId)) return;
    while (_danmakuLocalAnchors.length >= _maxDanmakuAnchors) {
      _danmakuLocalAnchors.remove(_danmakuLocalAnchors.keys.first);
    }
    _danmakuLocalAnchors[cleanId] = anchorMs;
  }

  bool _isSafeCoViewDanmakuPayload({
    required String text,
    required String photoId,
    required String albumId,
    required String styleTag,
  }) {
    if (LanAddressGuard.containsVaultOrTraversal(text) ||
        LanAddressGuard.containsVaultOrTraversal(photoId) ||
        LanAddressGuard.containsVaultOrTraversal(albumId) ||
        LanAddressGuard.containsVaultOrTraversal(styleTag)) {
      return false;
    }
    if (!SyncSecurityGuard.validateTextValue(
          text,
          fieldPath: 'danmaku.text',
        ).isAllowed ||
        !SyncSecurityGuard.validateTextValue(
          photoId,
          fieldPath: 'danmaku.photoId',
        ).isAllowed ||
        !SyncSecurityGuard.validateTextValue(
          albumId,
          fieldPath: 'danmaku.albumId',
        ).isAllowed) {
      return false;
    }
    return true;
  }

  List<CoViewDanmaku> _mergeLiveDanmaku({
    required List<CoViewDanmaku> existing,
    required List<CoViewDanmaku> incoming,
    required int nowMs,
  }) {
    final byId = <String, CoViewDanmaku>{};
    void consider(CoViewDanmaku item) {
      if (item.danmakuId.trim().isEmpty) return;
      final cleanText = CoViewDanmaku.sanitizeText(item.text);
      if (cleanText.isEmpty) return;
      if (!_isSafeCoViewDanmakuPayload(
        text: cleanText,
        photoId: item.photoId,
        albumId: '',
        styleTag: item.styleTag,
      )) {
        return;
      }
      final anchorMs = danmakuLocalAnchorMs(item.danmakuId, item.emittedAtMs);
      final ttl = item.ttlMs > 0 ? item.ttlMs : CoViewDanmaku.defaultTtlMs;
      if (nowMs >= anchorMs + ttl) return;
      byId[item.danmakuId] = item.text == cleanText
          ? item
          : item.copyWith(text: cleanText);
    }

    for (final item in existing) {
      consider(item);
    }
    for (final item in incoming) {
      consider(item);
    }

    final merged = byId.values.toList()
      ..sort((a, b) {
        final anchorA = _danmakuLocalAnchors[a.danmakuId] ?? a.emittedAtMs;
        final anchorB = _danmakuLocalAnchors[b.danmakuId] ?? b.emittedAtMs;
        final byAnchor = anchorA.compareTo(anchorB);
        if (byAnchor != 0) return byAnchor;
        return a.danmakuId.compareTo(b.danmakuId);
      });
    if (merged.length > CoViewState.maxActiveDanmaku) {
      merged.removeRange(0, merged.length - CoViewState.maxActiveDanmaku);
    }
    return List<CoViewDanmaku>.unmodifiable(merged);
  }

  void _applyInboundCoViewSignal(
    CoViewState incoming, {
    String? authenticatedSenderMemberId,
    String? authenticatedSenderDeviceId,
  }) {
    if (!isPaired) return;
    final partner = _space.partner;
    if (partner == null) return;

    final authDeviceId = authenticatedSenderDeviceId?.trim() ?? '';
    final effectiveSender = authDeviceId.isNotEmpty
        ? authDeviceId
        : incoming.effectiveSenderDeviceId;
    if (effectiveSender.isEmpty || effectiveSender == _myDeviceId) return;

    // 吊销或重放拉黑设备的同屏信令一律硬拒。
    if (_mergeEngine.isDeviceRevoked(effectiveSender) ||
        _blockedReplayDeviceIds.contains(effectiveSender)) {
      return;
    }

    // 校验已认证成员身份属于 {me, partner} 白名单；若非认证流则反查设备归属，绝不允许伴侣伪造为 _myMemberId。
    final allowedMembers = <String>{_myMemberId, partner.memberId};
    final rawAuthMember = authenticatedSenderMemberId?.trim() ?? '';
    if (rawAuthMember.isNotEmpty && !allowedMembers.contains(rawAuthMember)) {
      return;
    }
    var resolvedAuthMemberId = rawAuthMember;
    if (resolvedAuthMemberId.isEmpty) {
      for (final m in _space.members) {
        if (m.devices.any((d) => d.deviceId == effectiveSender)) {
          resolvedAuthMemberId = m.memberId;
          break;
        }
      }
      if (resolvedAuthMemberId.isEmpty) {
        resolvedAuthMemberId = partner.memberId;
      }
    }

    // 防暗室路径/越界载荷混入入站同屏信令。
    if (LanAddressGuard.containsVaultOrTraversal(incoming.activePhotoId) ||
        LanAddressGuard.containsVaultOrTraversal(incoming.activeAlbumId)) {
      return;
    }

    final now = _nowMsProvider();
    // 入站同屏滑窗限流（单发件设备 1 秒内最多 24 帧），防御高频同屏洪泛 DoS。
    final senderTimestamps = _recentInboundCoViewBySender.putIfAbsent(
      effectiveSender,
      () => <int>[],
    );
    senderTimestamps.removeWhere(
      (ts) => ts > now || now - ts >= _inboundCoViewRateWindowMs,
    );
    if (senderTimestamps.length >= _inboundCoViewRateMaxPerSender) {
      return;
    }
    senderTimestamps.add(now);

    final current = _coViewState;
    final isFollowerFeedbackToMeAsLeader =
        current != null &&
        incoming.leaderDeviceId.trim() == _myDeviceId &&
        effectiveSender != _myDeviceId;

    // 强绑定 Leader 成员身份：非 Follower 反馈帧且发件人为伴侣时，严禁其伪造 leaderMemberId == _myMemberId。
    if (!isFollowerFeedbackToMeAsLeader &&
        resolvedAuthMemberId != _myMemberId) {
      final claimedLeaderMember = incoming.leaderMemberId.trim();
      if (claimedLeaderMember.isNotEmpty &&
          claimedLeaderMember != resolvedAuthMemberId) {
        return;
      }
    }

    final existingRipples = current?.liveRipplesAt(now) ?? <CoViewRipple>[];
    final existingRippleIds = existingRipples.map((r) => r.rippleId).toSet();
    final rippleById = <String, CoViewRipple>{
      for (final r in existingRipples) r.rippleId: r,
    };
    for (final r in incoming.activeRipples) {
      final cleanId = r.rippleId.trim();
      if (cleanId.isEmpty) continue;
      if (LanAddressGuard.containsVaultOrTraversal(r.label)) continue;
      final isFreshRipple =
          r.isActiveAt(now) ||
          (r.senderDeviceId != _myDeviceId &&
              (r.emittedAtMs - now).abs() <= 120000);
      if (!isFreshRipple) continue;
      // 对新出现的入站涟漪强制绑定发送者成员身份，防止伴侣冒充本机发射涟漪。
      if (!existingRippleIds.contains(cleanId) &&
          resolvedAuthMemberId.isNotEmpty &&
          r.senderMemberId.trim() != resolvedAuthMemberId) {
        continue;
      }
      final cleanLabel = SyncTextSanitizer.sanitizeSingleLine(
        r.label,
        maxGraphemes: 24,
      );
      rippleById[cleanId] = CoViewRipple(
        rippleId: cleanId,
        senderMemberId: r.senderMemberId,
        senderDeviceId: r.senderDeviceId,
        normalizedX: r.normalizedX,
        normalizedY: r.normalizedY,
        emittedAtMs: r.emittedAtMs,
        ttlMs: r.ttlMs,
        label: cleanLabel,
      );
    }

    final existingDanmaku = current?.activeDanmaku ?? const <CoViewDanmaku>[];
    final existingDanmakuIds = existingDanmaku
        .map((d) => d.danmakuId.trim())
        .toSet();
    final verifiedIncomingDanmaku = <CoViewDanmaku>[];
    for (final d in incoming.activeDanmaku) {
      final cleanId = d.danmakuId.trim();
      if (cleanId.isEmpty) continue;
      // 已经存在于本地历史列表中的弹幕（如 Follower 回显我方历史弹幕）放行；
      // 新出现的弹幕必须严格匹配已认证发件人成员身份，严防冒充发送者！
      if (!existingDanmakuIds.contains(cleanId) &&
          resolvedAuthMemberId.isNotEmpty &&
          d.senderMemberId.trim() != resolvedAuthMemberId) {
        continue;
      }
      verifiedIncomingDanmaku.add(d);
    }

    final mergedDanmaku = _mergeLiveDanmaku(
      existing: existingDanmaku,
      incoming: verifiedIncomingDanmaku,
      nowMs: now,
    );

    // 若本机当前是 Leader，且收到的是 Follower 发来的互动/进退帧（加入、涟漪、弹幕或主动离开），
    // 仅合并涟漪、弹幕与参与者集合，绝不覆写 Leader 本地的最新翻页、缩放与活跃状态。
    if (isFollowerFeedbackToMeAsLeader) {
      final leaderParticipants = <String>{
        ...current.participantDeviceIds,
        _myDeviceId,
      };
      if (incoming.isFollowing) {
        leaderParticipants.addAll(incoming.participantDeviceIds);
        leaderParticipants.add(effectiveSender);
      } else {
        leaderParticipants.remove(effectiveSender);
      }
      _coViewState = current.copyWith(
        updatedAtMs: now > current.updatedAtMs ? now : current.updatedAtMs,
        activeRipples: rippleById.values.toList(growable: false),
        activeDanmaku: mergedDanmaku,
        participantDeviceIds: leaderParticipants,
        signalSenderDeviceId: effectiveSender,
      );
      _notify();
      return;
    }

    // R3-P1-APP-01: 仅当本机之前已作为 Follower 加入同一活跃会话时才保留 _myDeviceId；
    // 收到伴侣 Leader 结束帧（isFollowing == false）时彻底清空参与者集合，杜绝首页横幅与药丸滞留。
    final Set<String> participants;
    if (!incoming.isFollowing) {
      participants = const <String>{};
    } else {
      final alreadyJoined =
          current != null &&
          current.isFollowing &&
          current.sessionId == incoming.sessionId &&
          current.participantDeviceIds.contains(_myDeviceId);
      participants = <String>{
        ...incoming.participantDeviceIds,
        if (incoming.leaderDeviceId.trim().isNotEmpty)
          incoming.leaderDeviceId.trim(),
        effectiveSender,
        if (alreadyJoined) _myDeviceId,
      };
    }

    _coViewState = incoming.copyWith(
      leaderMemberId: resolvedAuthMemberId.isNotEmpty
          ? resolvedAuthMemberId
          : incoming.leaderMemberId,
      activeRipples: rippleById.values.toList(growable: false),
      activeDanmaku: mergedDanmaku,
      participantDeviceIds: participants,
      signalSenderDeviceId: effectiveSender,
    );
    _notify();
  }

  void _handleCloudDiagnosticsEvent(
    CloudSyncTransport transport,
    CloudConnectionDiagnostics diag,
  ) {
    if (_disposed || !identical(_transport, transport)) return;
    _lastCloudDiagnostics = diag;
    final rawMsg = diag.lastErrorMessage?.trim() ?? '';
    if (diag.readiness == CloudReadinessState.deviceRevoked) {
      final formatted = rawMsg.isNotEmpty
          ? formatTransportErrorMessage(rawMsg)
          : '当前设备云端会话已被吊销，请重新配对授权';
      _lastTransportDiagnosticError = formatted;
      _attentionReason = formatted;
      unawaited(
        clearPersistedCloudSession(spaceId: _space.spaceId)
            .catchError((Object _) {})
            .then((_) {
              if (!_disposed && identical(_transport, transport)) {
                _lastCloudDiagnostics = diag;
              }
            }),
      );
    } else if (diag.readiness == CloudReadinessState.sessionExpired ||
        diag.readiness == CloudReadinessState.backendReachableUnauthenticated) {
      if (rawMsg.isNotEmpty) {
        _lastTransportDiagnosticError = formatTransportErrorMessage(rawMsg);
      }
      if (_unverifiedRemoteUnbindSignal == null && !_orphanNativeLockDetected) {
        _attentionReason =
            _lastTransportDiagnosticError ??
            (diag.readiness == CloudReadinessState.sessionExpired
                ? '云端登录会话已过期，请重新配对授权'
                : '云端服务可达，但尚未完成设备登录配对授权');
      }
    } else if (diag.readiness == CloudReadinessState.endpointUnreachable) {
      if (rawMsg.isNotEmpty) {
        _lastTransportDiagnosticError = formatTransportErrorMessage(rawMsg);
      }
    } else if (diag.authenticated) {
      if (_unverifiedRemoteUnbindSignal == null && !_orphanNativeLockDetected) {
        _lastTransportDiagnosticError = null;
        _attentionReason = null;
      }
    }

    if (isPaired) {
      _space = _space.copyWith(syncStatus: _deriveHealthyStatus());
    }
    _notify();
  }

  void _handleTransportConnectionState(SyncTransportConnectionState state) {
    if (!isPaired) {
      _setSyncStatus(CoupleSyncStatus.soloOffline);
      return;
    }
    switch (state) {
      case SyncTransportConnectionState.connected:
        if (_transport is! LanRealtimeTransport ||
            (_transport as LanRealtimeTransport).hasConnectedPeer) {
          if (_transport is! CloudSyncTransport ||
              (_transport as CloudSyncTransport).isAuthenticated) {
            _lastTransportDiagnosticError = null;
            if (_unverifiedRemoteUnbindSignal == null &&
                !_orphanNativeLockDetected) {
              _attentionReason = null;
            }
          }
        }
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
        if (_transport is CloudSyncTransport) {
          _setSyncStatus(_deriveHealthyStatus());
          return;
        }
        _setSyncStatus(
          _pendingOutboundOps.isNotEmpty
              ? CoupleSyncStatus.pendingOfflineQueue
              : CoupleSyncStatus.pairedIdle,
        );
      case SyncTransportConnectionState.error:
        // R3-P1-APP-05: 保留已有未验签解绑提示或精确诊断（如 CLOCK_SKEW），绝不被通用文案覆盖冲毁。
        if (_unverifiedRemoteUnbindSignal != null) {
          _setSyncStatus(CoupleSyncStatus.attentionNeeded);
          return;
        }
        final t = _transport;
        if (t is CloudSyncTransport &&
            t.readinessState == CloudReadinessState.endpointUnreachable) {
          _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
          return;
        }
        final existingDiag = _lastTransportDiagnosticError?.trim() ?? '';
        if (existingDiag.isNotEmpty) {
          _setAttention(existingDiag);
        } else if (_attentionReason == null ||
            _attentionReason!.trim().isEmpty) {
          _setAttention('同步传输通道发生连接异常，已切入离线待发保护');
        } else {
          _setSyncStatus(CoupleSyncStatus.attentionNeeded);
        }
    }
  }

  CoupleSyncStatus _deriveHealthyStatus() {
    if (!isPaired) return CoupleSyncStatus.soloOffline;
    if (_attentionReason != null) return CoupleSyncStatus.attentionNeeded;
    final t = _transport;
    if (t is CloudSyncTransport) {
      if (!t.isAuthenticated) {
        return switch (t.readinessState) {
          CloudReadinessState.sessionExpired ||
          CloudReadinessState.deviceRevoked ||
          CloudReadinessState.backendReachableUnauthenticated =>
            CoupleSyncStatus.attentionNeeded,
          CloudReadinessState.endpointUnreachable =>
            CoupleSyncStatus.pendingOfflineQueue,
          CloudReadinessState.spaceUnbound => CoupleSyncStatus.soloOffline,
          CloudReadinessState.unconfigured ||
          CloudReadinessState.authenticatedHttpOnly ||
          CloudReadinessState.authenticatedRealtime =>
            _pendingOutboundOps.isNotEmpty
                ? CoupleSyncStatus.pendingOfflineQueue
                : CoupleSyncStatus.pairedIdle,
        };
      }
      if (_pendingOutboundOps.isNotEmpty) {
        return CoupleSyncStatus.pendingOfflineQueue;
      }
      if (!t.connectionState.isReadyForTransfer) {
        return CoupleSyncStatus.pairedIdle;
      }
      return t.isRealtimeWebSocketLive
          ? CoupleSyncStatus.cloudRealtime
          : CoupleSyncStatus.pairedIdle;
    }
    if (_pendingOutboundOps.isNotEmpty) {
      return CoupleSyncStatus.pendingOfflineQueue;
    }
    if (t == null || !t.connectionState.isReadyForTransfer) {
      return CoupleSyncStatus.pairedIdle;
    }
    if (t is LanRealtimeTransport && !t.hasConnectedPeer) {
      return CoupleSyncStatus.pairedIdle;
    }
    return switch (t.kind) {
      SyncTransportKind.lan || SyncTransportKind.mock =>
        CoupleSyncStatus.lanRealtime,
      SyncTransportKind.webdav => CoupleSyncStatus.webdavSyncing,
      SyncTransportKind.cloud =>
        isCloudAuthenticated && isCloudRealtimeWebSocketLive
            ? CoupleSyncStatus.cloudRealtime
            : CoupleSyncStatus.pairedIdle,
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
          final liveOnlinePeerIds = hasLiveConnectedPeer
              ? _discoveredPeers
                    .where((p) => p.isOnline)
                    .map((p) => p.deviceId)
                    .toSet()
              : const <String>{};
          for (final dev in engineDevices) {
            if (revoked.contains(dev.deviceId)) {
              continue;
            }
            final isSelfDev = dev.deviceId == _myDeviceId;
            final isLiveOnline =
                isSelfDev || liveOnlinePeerIds.contains(dev.deviceId);
            if (byId.containsKey(dev.deviceId)) {
              final existing = byId[dev.deviceId]!;
              byId[dev.deviceId] = existing.copyWith(
                deviceName: dev.deviceName,
                formFactor: dev.formFactor,
                lastSeenAtMs: dev.lastSeenAtMs > existing.lastSeenAtMs
                    ? dev.lastSeenAtMs
                    : existing.lastSeenAtMs,
                isOnline: isLiveOnline,
                appVersion: dev.appVersion,
              );
            } else if (byId.length < CoupleMember.maxDevicesPerMember) {
              byId[dev.deviceId] = dev.copyWith(
                isCurrentDevice: isSelfDev,
                isOnline: isLiveOnline,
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
    _lifecycleGeneration += 1;
    _desiredForeground = false;
    _transportSessionGeneration += 1;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    unawaited(_envelopeSub?.cancel());
    unawaited(_coViewSub?.cancel());
    unawaited(_authCoViewSub?.cancel());
    unawaited(_trafficSub?.cancel());
    unawaited(_connStateSub?.cancel());
    unawaited(_peersSub?.cancel());
    unawaited(_remoteUnbindSub?.cancel());
    unawaited(_unverifiedUnbindSub?.cancel());
    unawaited(_authDiagnosticSub?.cancel());
    unawaited(_lanPeerConnSub?.cancel());
    unawaited(_cloudDiagnosticsSub?.cancel());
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
    super.dispose();
  }

  static int _systemNowMs() => DateTime.now().millisecondsSinceEpoch;
}

extension _CoupleSpaceStoreNullableStringExt on String {
  String? get takeIfNotEmpty => isEmpty ? null : this;
}
