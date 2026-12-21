import 'lan_coview_back_cue_codec.dart';
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/couple_space_model.dart';
import '../../utils/scroll_aware_io_scheduler.dart';
import '../../utils/sync_worker_isolate.dart';
import 'couple_sync_protocol.dart';
import 'lan_persistent_resume_store.dart';

part 'lan_partner_proof.dart';
part 'lan_control_frame_crypto.dart';

String _lanTrimmedString(Object? raw, {String fallback = ''}) {
  if (raw is String) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }
  return fallback;
}

String? _lanNullableTrimmedString(Object? raw) {
  if (raw is String) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
  return null;
}

bool _lanBool(Object? raw, {bool fallback = false}) {
  if (raw is bool) return raw;
  return fallback;
}

int _lanFiniteInt(Object? raw, {int fallback = 0}) {
  if (raw is int) return raw;
  if (raw is num && raw.isFinite) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim()) ?? fallback;
  return fallback;
}

Uint8List? _lanUint8List(Object? raw) {
  if (raw is Uint8List) return raw;
  if (raw is List) {
    final out = Uint8List(raw.length);
    for (var i = 0; i < raw.length; i++) {
      final v = raw[i];
      if (v is! int || v < 0 || v > 255) return null;
      out[i] = v;
    }
    return out;
  }
  return null;
}

/// V11.0 同步模块统一原生方法通道名称。
const String kCoupleSyncMethodChannelName = 'couple_photo_prototype/couple_sync';

/// V11.0 同步模块统一原生事件通道名称。
const String kCoupleSyncEventChannelName =
    'couple_photo_prototype/couple_sync_events';

/// 标准 AES-256-GCM 同屏信令密文载荷（主密钥全程驻留原生 Android Keystore，绝不暴露给 Dart）。
@immutable
class EncryptedCoViewEnvelope {
  const EncryptedCoViewEnvelope({
    required this.keyVersion,
    required this.nonceB64,
    required this.ciphertextB64,
    required this.authTagB64,
    this.aadB64 = '',
    this.senderMemberId = '',
    this.senderDeviceId = '',
    this.envelopeId = '',
    this.sentAtMs = 0,
    this.algorithm = 'AES-256-GCM',
  });

  final int keyVersion;
  final String nonceB64;
  final String ciphertextB64;
  final String authTagB64;
  final String aadB64;
  final String senderMemberId;
  final String senderDeviceId;
  final String envelopeId;
  final int sentAtMs;
  final String algorithm;

  bool get isValidAesGcm =>
      algorithm == 'AES-256-GCM' &&
      keyVersion >= 1 &&
      nonceB64.trim().isNotEmpty &&
      ciphertextB64.trim().isNotEmpty &&
      authTagB64.trim().isNotEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'algorithm': algorithm,
    'keyVersion': keyVersion,
    'nonceB64': nonceB64,
    'ciphertextB64': ciphertextB64,
    'authTagB64': authTagB64,
    if (aadB64.isNotEmpty) 'aadB64': aadB64,
    if (senderMemberId.isNotEmpty) 'senderMemberId': senderMemberId,
    if (senderDeviceId.isNotEmpty) 'senderDeviceId': senderDeviceId,
    if (envelopeId.isNotEmpty) 'envelopeId': envelopeId,
    if (sentAtMs > 0) 'sentAtMs': sentAtMs,
  };

  static EncryptedCoViewEnvelope? tryFromJson(Map<Object?, Object?> raw) {
    final algorithm = _lanTrimmedString(
      raw['algorithm'],
      fallback: 'AES-256-GCM',
    );
    final keyVersion = _lanFiniteInt(raw['keyVersion'], fallback: 1);
    final nonceB64 = _lanTrimmedString(raw['nonceB64']);
    final ciphertextB64 = _lanTrimmedString(raw['ciphertextB64']);
    final authTagB64 = _lanTrimmedString(raw['authTagB64']);
    final aadB64 = _lanTrimmedString(raw['aadB64']);
    final senderMemberId = _lanTrimmedString(raw['senderMemberId']);
    final senderDeviceId = _lanTrimmedString(raw['senderDeviceId']);
    final envelopeId = _lanTrimmedString(
      raw['envelopeId'],
      fallback: _lanTrimmedString(raw['signalId']),
    );
    final sentAtMs = _lanFiniteInt(raw['sentAtMs']);
    final env = EncryptedCoViewEnvelope(
      keyVersion: keyVersion,
      nonceB64: nonceB64,
      ciphertextB64: ciphertextB64,
      authTagB64: authTagB64,
      aadB64: aadB64,
      senderMemberId: senderMemberId,
      senderDeviceId: senderDeviceId,
      envelopeId: envelopeId,
      sentAtMs: sentAtMs,
      algorithm: algorithm,
    );
    return env.isValidAesGcm ? env : null;
  }
}

/// 标准 AES-256-GCM 同屏信令加密回调（严禁退回明文或非标准流密码）。
typedef CoViewSignalEncryptor = Future<EncryptedCoViewEnvelope?> Function({
  required String spaceId,
  required String memberId,
  required String deviceId,
  required String signalId,
  required String plaintextJson,
  required int sentAtMs,
});

/// 标准 AES-256-GCM 同屏信令解密回调。
typedef CoViewSignalDecryptor = Future<String?> Function({
  required String spaceId,
  required EncryptedCoViewEnvelope envelope,
});

/// 默认原生 Keystore AES-256-GCM 同屏加密器（直接桥接原生 `encryptEnvelope` / `decryptEnvelope`）。
abstract final class NativeAesGcmCoViewCipher {
  static Future<EncryptedCoViewEnvelope?> encryptViaChannel(
    MethodChannel channel, {
    required String spaceId,
    required String memberId,
    required String deviceId,
    required String signalId,
    required String plaintextJson,
    required int sentAtMs,
    int keyVersion = 1,
  }) async {
    try {
      final raw = await channel.invokeMapMethod<Object?, Object?>(
        'encryptEnvelope',
        <String, Object?>{
          'spaceId': spaceId,
          'opsJson': plaintextJson,
          'keyVersion': keyVersion,
          'envelopeId': signalId,
          'senderMemberId': memberId,
          'senderDeviceId': deviceId,
          'sentAtMs': sentAtMs,
        },
      );
      if (raw == null) return null;
      final merged = Map<Object?, Object?>.from(raw);
      merged.putIfAbsent('senderMemberId', () => memberId);
      merged.putIfAbsent('senderDeviceId', () => deviceId);
      merged.putIfAbsent('envelopeId', () => signalId);
      merged.putIfAbsent('sentAtMs', () => sentAtMs);
      return EncryptedCoViewEnvelope.tryFromJson(merged);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<String?> decryptViaChannel(
    MethodChannel channel, {
    required String spaceId,
    required EncryptedCoViewEnvelope envelope,
  }) async {
    if (!envelope.isValidAesGcm) return null;
    try {
      final raw = await channel.invokeMethod<Object?>(
        'decryptEnvelope',
        <String, Object?>{
          'spaceId': spaceId,
          'envelope': <String, Object?>{
            'spaceId': spaceId,
            'keyVersion': envelope.keyVersion,
            'senderMemberId': envelope.senderMemberId,
            'senderDeviceId': envelope.senderDeviceId,
            if (envelope.envelopeId.isNotEmpty)
              'envelopeId': envelope.envelopeId,
            if (envelope.sentAtMs > 0) 'sentAtMs': envelope.sentAtMs,
            'nonceB64': envelope.nonceB64,
            'ciphertextB64': envelope.ciphertextB64,
            'authTagB64': envelope.authTagB64,
            'aadB64': envelope.aadB64,
          },
        },
      );
      if (raw is String && raw.trim().isNotEmpty) {
        return raw;
      }
      if (raw is Map) {
        final opsJson = raw['opsJson'];
        if (opsJson is String && opsJson.trim().isNotEmpty) {
          return opsJson;
        }
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

/// 局域网直连私网 IP 与暗室硬隔离安全守卫（与 Android 原生 `LanSyncProtocolSpec` 对齐）。
abstract final class LanAddressGuard {
  static final RegExp _safeIdRegex = RegExp(r'^[A-Za-z0-9._-]{1,64}$');
  static final RegExp _legacyIdentityRegex = RegExp(
    r'^(?:mem_|dev_)[A-Za-z0-9_-]{10}[AEIMQUYcgkosw048]=$',
  );
  static final RegExp _sha256HexRegex = RegExp(r'^[0-9a-fA-F]{64}$');
  /// `sync_hello` 协商帧 `stateDigest` 允许的最大长度（兼容 64-hex SHA-256、带算法/版本前缀摘要及 128-hex SHA-512）。
  static const int maxStateDigestLength = 128;
  static final RegExp _safeStateDigestRegex = RegExp(
    r'^[A-Za-z0-9._:\-]{1,128}$',
  );
  static final RegExp _safeVoiceFileRegex = RegExp(
    r'^(voice|vn)_[A-Za-z0-9_-]{2,110}\.(m4a|aac|mp4|wav|ogg|opus|mp3)$',
    caseSensitive: false,
  );
  static final RegExp _ipv4SegmentRegex = RegExp(r'^(0|[1-9][0-9]{0,2})$');
  static final RegExp _ipv6ZoneRegex = RegExp(r'^[A-Za-z0-9_.\-]{1,32}$');

  static const Set<String> _forbiddenPlaintextKeys = <String>{
    'plaintext',
    'plain',
    'caption',
    'diary',
    'photopath',
    'localpath',
    'filepath',
    'vault',
    'vaultpath',
    'vaultmedia',
    'spacemasterkey',
    'masterkey',
    'privatekey',
    'secretkey',
    'password',
  };

  static final RegExp _percentEscapeSeqRegex = RegExp(
    r'(?:%[0-9a-fA-F]{2})+',
  );
  static final RegExp _singlePercentByteRegex = RegExp(r'%([0-9a-fA-F]{2})');

  /// 检查任意字符串是否包含暗室（Vault）关键字、`.wyv`/`.wyvm`、伪装空间或路径穿越特征（含多轮编码与 JSON 转义还原）。
  static bool containsVaultOrTraversal(String raw) {
    var normalized = raw;
    for (var i = 0; i < 3; i++) {
      final decoded = _decodeEscapesOnce(normalized);
      if (decoded == normalized) break;
      normalized = decoded;
    }
    final lower = normalized.toLowerCase();
    return lower.contains('vault') ||
        lower.contains('decoy') ||
        lower.contains('vault_staging') ||
        lower.contains('restore_tx') ||
        lower.contains('.withyou') ||
        lower.contains('.wyv') ||
        lower.contains('.wyvm') ||
        lower.contains('..') ||
        lower.contains('\\') ||
        lower.contains('%2e') ||
        lower.contains('%2f') ||
        lower.contains('%5c') ||
        normalized.contains('\u0000');
  }

  static String _decodeEscapesOnce(String input) {
    var out = input.replaceAll(r'\/', '/');
    out = out.replaceAllMapped(RegExp(r'\\u([0-9a-fA-F]{4})'), (m) {
      final code = int.tryParse(m.group(1)!, radix: 16);
      return code == null ? m.group(0)! : String.fromCharCode(code);
    });
    // 局部逐段解码合法 %XX 序列，杜绝因串中夹带孤立 '%'（如 "100%_%76ault"）而放弃整串解码绕过检测。
    out = out.replaceAllMapped(_percentEscapeSeqRegex, (m) {
      final seq = m.group(0)!;
      try {
        return Uri.decodeComponent(seq);
      } catch (_) {
        return seq.replaceAllMapped(_singlePercentByteRegex, (bm) {
          final byteVal = int.tryParse(bm.group(1)!, radix: 16);
          return byteVal == null ? bm.group(0)! : String.fromCharCode(byteVal);
        });
      }
    });
    return out;
  }

  /// 校验空间/成员/设备标识符是否安全（拒绝暗室与路径穿越）。
  static bool isSafeIdentifier(String? id) {
    if (id == null) return false;
    final trimmed = id.trim();
    if (trimmed.isEmpty || containsVaultOrTraversal(trimmed)) return false;
    return _safeIdRegex.hasMatch(trimmed);
  }

  /// Persisted member and device IDs include the Base64URL padding in their identity.
  static bool isSafeIdentity(String? id) {
    if (id == null) return false;
    final trimmed = id.trim();
    if (containsVaultOrTraversal(trimmed)) return false;
    return _safeIdRegex.hasMatch(trimmed) ||
        _legacyIdentityRegex.hasMatch(trimmed);
  }

  /// 校验 CAS 密文块 SHA-256 十六进制摘要。
  static bool isValidBlobHash(String? hash) {
    if (hash == null) return false;
    final trimmed = hash.trim();
    if (containsVaultOrTraversal(trimmed)) return false;
    return _sha256HexRegex.hasMatch(trimmed);
  }

  /// 安全清洗 `sync_hello` 协商帧中的 `stateDigest`（CRDT 确定性摘要）：
  /// - 拒绝非字符串、超长原始输入（> 256 字符先 O(1) 截断防大串 CPU DoS）与超 128 字符值；
  /// - 强制 `[A-Za-z0-9._:\-]` 字符白名单并拦截暗室/路径穿越特征；
  /// - 任何不合规值统一返回 `null`（安全回退无摘要），绝不截断制造伪摘要。
  static String? sanitizeStateDigest(Object? raw) {
    if (raw is! String) return null;
    if (raw.length > maxStateDigestLength * 2) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty ||
        trimmed.length > maxStateDigestLength ||
        !_safeStateDigestRegex.hasMatch(trimmed) ||
        containsVaultOrTraversal(trimmed)) {
      return null;
    }
    return trimmed;
  }

  /// 校验合法离线语音留声文件名（禁止路径穿越与暗室特征）。
  static bool isValidVoiceBlobKey(String? key) {
    if (key == null) return false;
    final trimmed = key.trim();
    if (trimmed.isEmpty ||
        trimmed.startsWith('.') ||
        containsVaultOrTraversal(trimmed)) {
      return false;
    }
    return _safeVoiceFileRegex.hasMatch(trimmed);
  }

  /// 按层级校验密文块键：图片缩略图/原图强校验 64-hex SHA-256；语音留声放行 64-hex 或合法音频文件名。
  static bool isValidBlobKeyForTier(String? key, SyncBlobTier tier) {
    if (isValidBlobHash(key)) return true;
    if (tier == SyncBlobTier.voiceNote) {
      return isValidVoiceBlobKey(key);
    }
    return false;
  }

  /// 规范化媒体键：与原生 `CoupleSyncChannelSpec` 严格对齐，统一去除空白并转小写（64-hex 与语音文件名一致）。
  static String normalizeBlobKeyForTier(String raw, SyncBlobTier tier) {
    return raw.trim().toLowerCase();
  }

  /// 递归检查映射/列表结构中是否夹带暗室标识或明文违禁字段。
  static bool hasForbiddenPayloadMarker(Object? node, [int depth = 0]) {
    if (depth > 8 || node == null) return false;
    if (node is String) {
      return containsVaultOrTraversal(node);
    }
    if (node is List) {
      for (final item in node) {
        if (hasForbiddenPayloadMarker(item, depth + 1)) return true;
      }
      return false;
    }
    if (node is Map) {
      for (final entry in node.entries) {
        final key = entry.key.toString().toLowerCase();
        if (key.contains('vault') ||
            key.contains('decoy') ||
            key.contains('restore_tx') ||
            key.contains('.withyou') ||
            _forbiddenPlaintextKeys.contains(key)) {
          return true;
        }
        if (hasForbiddenPayloadMarker(entry.value, depth + 1)) return true;
      }
    }
    return false;
  }

  /// 校验 [SyncEnvelopeV1] 合法性：必须为密文信封且绝不含暗室或路径穿越标识。
  static bool isSafeEnvelope(SyncEnvelopeV1 envelope) {
    if (!isSafeIdentifier(envelope.spaceId) ||
        !isSafeIdentity(envelope.senderMemberId) ||
        !isSafeIdentity(envelope.senderDeviceId)) {
      return false;
    }
    if (envelope.envelopeId.trim().isEmpty ||
        containsVaultOrTraversal(envelope.envelopeId)) {
      return false;
    }
    if (envelope.nonceB64.trim().isEmpty ||
        envelope.ciphertextB64.trim().isEmpty) {
      return false;
    }
    if (hasForbiddenPayloadMarker(envelope.unknownFields)) {
      return false;
    }
    return true;
  }

  /// 仅放行 RFC 1918 私网、RFC 3927 Link-Local（排除云元数据 `169.254.169.254`）与
  /// IPv6 Link-Local (`fe80::/10`) / ULA (`fc00::/7`) 字面量，严防 SSRF 与 DNS Rebinding。
  static bool isAllowedLanAddress(String? host) {
    if (host == null) return false;
    final trimmed = host.trim();
    if (trimmed.isEmpty || trimmed.length > 128) return false;
    for (var i = 0; i < trimmed.length; i++) {
      final code = trimmed.codeUnitAt(i);
      if (code <= 0x20 ||
          code == 0x2F || // '/'
          code == 0x5C || // '\'
          code == 0x40 || // '@'
          code == 0x3F || // '?'
          code == 0x23) {
        // '#'
        return false;
      }
    }

    var unwrapped = trimmed;
    if (trimmed.startsWith('[') || trimmed.endsWith(']')) {
      if (!trimmed.startsWith('[') ||
          !trimmed.endsWith(']') ||
          trimmed.length <= 2) {
        return false;
      }
      unwrapped = trimmed.substring(1, trimmed.length - 1);
      if (!unwrapped.contains(':')) return false;
    }

    if (unwrapped.contains(':')) {
      return _isAllowedLanIpv6(unwrapped);
    }

    final octets = _parseStrictIpv4(unwrapped);
    if (octets == null) return false;
    final a = octets[0];
    final b = octets[1];
    final c = octets[2];
    final d = octets[3];
    if (a == 0 || a == 127 || a >= 224) return false;
    if (a == 255 && b == 255 && c == 255 && d == 255) return false;
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    if (a == 169 && b == 254) {
      if (c == 0 || c == 255) return false;
      if (c == 169 && d == 254) return false;
      if (c == 170 && d == 2) return false;
      return true;
    }
    return false;
  }

  static const Set<String> _likelyProxyTunDefaults = <String>{
    '172.19.0.1',
    '172.19.0.2',
    '10.0.0.1',
    '10.0.0.2',
    '10.8.0.1',
    '10.8.0.2',
  };

  /// B-07：过滤非法/Fake-IP（如 `198.18.0.0/15`、`100.64.0.0/10`）并按与本机活跃局域网段亲和度排序候选主机：
  /// 同 `/24` 子网 > 同 `/16` 子网 > 常规私网 IP > 疑似代理 TUN 默认网关 > `169.254.*` 链路本地地址。
  static List<String> rankCandidateHosts(
    Iterable<String> hosts, {
    Iterable<String> localLanIps = const <String>[],
  }) {
    final localOctets = <List<int>>[];
    for (final rawLocal in localLanIps) {
      final cleanLocal = rawLocal.trim();
      if (!isAllowedLanAddress(cleanLocal)) continue;
      final parsed = _parseStrictIpv4(cleanLocal);
      if (parsed != null) {
        localOctets.add(parsed);
      }
    }

    final deduped = <String>[];
    for (final raw in hosts) {
      final clean = raw.trim();
      if (clean.isEmpty || !isAllowedLanAddress(clean)) continue;
      if (!deduped.contains(clean)) {
        deduped.add(clean);
      }
    }
    if (deduped.length <= 1) return deduped;

    int priorityOf(String host) {
      final unwrapped = host.startsWith('[') && host.endsWith(']')
          ? host.substring(1, host.length - 1)
          : host;
      final octets = _parseStrictIpv4(unwrapped);
      if (octets == null) {
        return 2; // 合法 IPv6 Link-Local / ULA
      }
      if (octets[0] == 169 && octets[1] == 254) {
        return 4;
      }
      for (final local in localOctets) {
        if (local[0] == octets[0] &&
            local[1] == octets[1] &&
            local[2] == octets[2]) {
          return 0; // 同 /24 子网最高优先
        }
      }
      for (final local in localOctets) {
        if (local[0] == octets[0] && local[1] == octets[1]) {
          return 1; // 同 /16 子网次优先
        }
      }
      if (_likelyProxyTunDefaults.contains(unwrapped)) {
        return 3;
      }
      return 2;
    }

    final indexed = <({String host, int priority, int order})>[
      for (var i = 0; i < deduped.length; i++)
        (host: deduped[i], priority: priorityOf(deduped[i]), order: i),
    ];
    indexed.sort((a, b) {
      final cmp = a.priority.compareTo(b.priority);
      return cmp != 0 ? cmp : a.order.compareTo(b.order);
    });
    return <String>[for (final entry in indexed) entry.host];
  }

  static List<int>? _parseStrictIpv4(String raw) {
    final parts = raw.split('.');
    if (parts.length != 4) return null;
    final out = <int>[];
    for (final part in parts) {
      if (!_ipv4SegmentRegex.hasMatch(part)) return null;
      final value = int.tryParse(part);
      if (value == null || value < 0 || value > 255) return null;
      out.add(value);
    }
    return out;
  }

  static bool _isAllowedLanIpv6(String rawWithOptionalZone) {
    var addr = rawWithOptionalZone;
    final pctIdx = rawWithOptionalZone.indexOf('%');
    if (pctIdx >= 0) {
      final zone = rawWithOptionalZone.substring(pctIdx + 1);
      if (!_ipv6ZoneRegex.hasMatch(zone)) return false;
      addr = rawWithOptionalZone.substring(0, pctIdx);
    }
    if (addr.isEmpty || addr.contains('.') || addr.contains('%')) return false;
    final doubleColon = addr.indexOf('::');
    if (doubleColon >= 0 && addr.indexOf('::', doubleColon + 2) >= 0) {
      return false;
    }

    List<String> head;
    List<String> tail;
    if (doubleColon >= 0) {
      final hStr = addr.substring(0, doubleColon);
      final tStr = addr.substring(doubleColon + 2);
      if (hStr.startsWith(':') || tStr.endsWith(':')) return false;
      head = hStr.isEmpty ? const <String>[] : hStr.split(':');
      tail = tStr.isEmpty ? const <String>[] : tStr.split(':');
      if (head.length + tail.length >= 8) return false;
    } else {
      if (addr.startsWith(':') || addr.endsWith(':')) return false;
      head = addr.split(':');
      tail = const <String>[];
      if (head.length != 8) return false;
    }

    final groups = List<int>.filled(8, 0);
    for (var i = 0; i < head.length; i++) {
      final parsed = _parseHex16(head[i]);
      if (parsed == null) return false;
      groups[i] = parsed;
    }
    final tailStart = 8 - tail.length;
    for (var i = 0; i < tail.length; i++) {
      final parsed = _parseHex16(tail[i]);
      if (parsed == null) return false;
      groups[tailStart + i] = parsed;
    }

    final isZero = groups.every((g) => g == 0);
    final isLoopback =
        groups.sublist(0, 7).every((g) => g == 0) && groups[7] == 1;
    if (isZero || isLoopback) return false;

    // 拒绝全零接口 ID（如 fe80:: / fd00::），与原生 LanSyncServerController 白名单对齐。
    final hasNonZeroInterfaceId = groups.sublist(4, 8).any((g) => g != 0);
    if (!hasNonZeroInterfaceId) return false;

    final firstByte = (groups[0] >> 8) & 0xFF;
    final secondByte = groups[0] & 0xFF;
    final isLinkLocal = firstByte == 0xFE && (secondByte & 0xC0) == 0x80;
    final isUla = (firstByte & 0xFE) == 0xFC;
    return isLinkLocal || isUla;
  }

  static int? _parseHex16(String seg) {
    if (seg.isEmpty || seg.length > 4) return null;
    final value = int.tryParse(seg, radix: 16);
    if (value == null || value < 0 || value > 0xFFFF) return null;
    return value;
  }
}

/// 入站加密媒体 Blob 事件（LAN 对端主动推送缩略图/原图/语音密文时派发）。
@immutable
class InboundLanBlobPacket {
  const InboundLanBlobPacket({
    required this.spaceId,
    required this.blobHash,
    required this.tier,
    required this.encryptedBytes,
  });

  final String spaceId;
  final String blobHash;
  final SyncBlobTier tier;
  final Uint8List encryptedBytes;
}

/// 局域网对端真实连接/断开状态变更事件（与本地 Server 监听态严格解耦）。
@immutable
class LanPeerConnectionEvent {
  const LanPeerConnectionEvent({
    required this.peerId,
    required this.connected,
    required this.timestampMs,
  });

  final String peerId;
  final bool connected;
  final int timestampMs;
}

/// 局域网本地网卡/监听端点变化事件（断网无 IPv4、Wi-Fi 恢复、切换个人热点或停服时实时派发）。
@immutable
class LanNetworkChangedEvent {
  const LanNetworkChangedEvent({
    required this.host,
    required this.port,
    required this.candidateHosts,
    required this.gatewayIp,
    required this.serverRunning,
    required this.hasReachableLanIp,
    required this.timestampMs,
    this.reason,
  });

  final String host;
  final int port;
  final List<String> candidateHosts;
  final String? gatewayIp;
  final bool serverRunning;
  final bool hasReachableLanIp;
  final int timestampMs;
  final String? reason;
}

/// 局域网对端发来的 `sync_hello` 互拉与能力协商事件（100% 向后兼容旧节点未携带扩展字段）。
@immutable
class LanSyncHelloEvent {
  const LanSyncHelloEvent({
    required this.peerId,
    required this.knownOpIds,
    this.stateDigest,
    this.supportsFilteredCheckpoint = false,
    this.reconcileId,
    this.receivedAtMs = 0,
  });

  /// 发件伴侣设备 ID（优先取帧内 `senderDeviceId`，缺省回退连接层 `sourcePeerId`）。
  final String peerId;

  /// 对端已合入的 opId 集合（安全过滤并上限钳位至 2048 条）。
  final Set<String> knownOpIds;

  /// 对端 CRDT 确定性摘要（可选；旧节点未携带或格式不合法时为 `null`），
  /// 用于双方已完全一致时零字节跳过检查点下发。
  final String? stateDigest;

  /// 对端是否支持接收经 E2EE 信封封装的过滤检查点恢复（旧节点未携带时默认为 `false`）。
  final bool supportsFilteredCheckpoint;

  /// 可选的对账轮次标识（旧节点未携带时为 `null`）。
  final String? reconcileId;

  /// 本机收到该 `sync_hello` 帧时的本地时间戳（毫秒）。
  final int receivedAtMs;
}

class _PeerReconcileRound {
  _PeerReconcileRound({
    required this.peerId,
    required this.reconcileId,
    required this.peerSessionEpoch,
    required this.revisionAtStart,
  });

  final String peerId;
  final String reconcileId;
  final int peerSessionEpoch;
  final int revisionAtStart;
  String? batchId;
  int? chunkTotal;
  final Set<int> receivedChunks = <int>{};
  bool completedAwaitingPersist = false;
}

class _InboundReconcileCommitSnapshot {
  const _InboundReconcileCommitSnapshot({
    required this.revision,
    required this.replayedKeys,
    required this.reconciledPeers,
    required this.peerEpochs,
  });

  final int revision;
  final List<String> replayedKeys;
  final Set<String> reconciledPeers;
  final Map<String, int> peerEpochs;

  bool get isEmpty => replayedKeys.isEmpty && reconciledPeers.isEmpty;
}

/// 局域网/热点握手出现 `CLOCK_SKEW` 时的统一可读提示文案。
const String kLanClockSkewUserMessage =
    '双方设备系统时间相差超过 5 分钟，请开启自动校准时间后重试';

/// 局域网握手时钟偏移异常（显式直连 / 配对回执上抛给调用方，绝不静默返回 `false`）。
@immutable
class LanClockSkewException implements Exception {
  const LanClockSkewException({
    this.message = kLanClockSkewUserMessage,
    this.host,
    this.port,
    this.serverTsMs,
    this.localTsMs,
  });

  final String message;
  final String? host;
  final int? port;
  final int? serverTsMs;
  final int? localTsMs;

  @override
  String toString() => 'LanClockSkewException: $message';
}

/// 局域网鉴权/协议级诊断事件（例如 `CLOCK_SKEW`、`UNVERIFIED_SPACE_UNBOUND`）。
@immutable
class LanAuthDiagnosticEvent {
  const LanAuthDiagnosticEvent({
    required this.code,
    required this.message,
    required this.timestampMs,
    this.host,
    this.port,
    this.serverTsMs,
  });

  final String code;
  final String message;
  final int timestampMs;
  final String? host;
  final int? port;
  final int? serverTsMs;
}

/// 局域网在线解绑控制帧的 `unbindProof` 验签回调（测试可注入，生产默认走原生 Keystore）。
typedef LanUnbindProofVerifier =
    Future<bool> Function({
      required String spaceId,
      required String unboundByMemberId,
      required int unboundAtMs,
      required String unbindProof,
    });

/// 进程级单路由转发器：整个 Dart Isolate 对同一原生 `EventChannel` 仅维护唯一一条底层订阅，
/// 并将事件多播给全部已注册的 [LanRealtimeTransport] 实例。
///
/// - 多个实例重叠存在（例如临时配对 `tempLan` / `joinLan` 与正式实例共存）时，
///   任一临时实例注销只移除自身 Dart 回调，绝不触发原生 `onCancel` 踩踏正式实例的 `eventSink`；
/// - 当最后一个监听者注销或首监听者接入时，所有底层 `listen` / `cancel` 严格在串行队列中 `await` 执行，
///   彻底根除异步 `unawaited(sub.cancel())` 晚到冲垮新订阅的竞态。
class _NativeLanEventRouter {
  _NativeLanEventRouter(this.channelName);

  static final Map<String, _NativeLanEventRouter> _instances =
      <String, _NativeLanEventRouter>{};

  static _NativeLanEventRouter instanceFor(EventChannel channel) {
    return _instances.putIfAbsent(
      channel.name,
      () => _NativeLanEventRouter(channel.name),
    );
  }

  static Future<void> resetAllForTest({String? channelName}) async {
    final targets = channelName != null
        ? <_NativeLanEventRouter>[?_instances[channelName]]
        : List<_NativeLanEventRouter>.of(_instances.values);
    for (final router in targets) {
      await router._forceReset();
    }
    if (channelName != null) {
      _instances.remove(channelName);
    } else {
      _instances.clear();
    }
  }

  final String channelName;
  final LinkedHashSet<void Function(Map<String, Object?>)> _listeners =
      LinkedHashSet<void Function(Map<String, Object?>)>();
  StreamSubscription<Object?>? _nativeSub;
  EventChannel? _lastChannel;
  Future<void>? _pendingCancel;
  Future<void>? _activeOp;
  Timer? _reattachTimer;
  int _subSeq = 0;
  int _reattachAttempts = 0;
  static const int _maxReattachAttempts = 5;

  bool get hasActiveSubscription => _nativeSub != null;

  void _cancelReattachTimer() {
    _reattachTimer?.cancel();
    _reattachTimer = null;
  }

  void _scheduleReattachIfListenersRemain({Object? error}) {
    if (_listeners.isEmpty || _nativeSub != null) return;
    if (error is MissingPluginException) return;
    final ch = _lastChannel;
    if (ch == null) return;
    if (_reattachTimer != null || _reattachAttempts >= _maxReattachAttempts) {
      return;
    }
    final shift = min(_reattachAttempts, 4);
    final delayMs = min(150 * (1 << shift), 2400);
    _reattachAttempts += 1;
    _reattachTimer = Timer(Duration(milliseconds: delayMs), () {
      _reattachTimer = null;
      if (_listeners.isEmpty || _nativeSub != null) return;
      unawaited(ensureSubscribed(ch));
    });
  }

  Future<void> _enqueue(Future<void> Function() op) {
    final prev = _activeOp;
    Future<void> run() async {
      if (prev != null) {
        try {
          await prev;
        } catch (_) {}
      }
      await op();
    }

    late final Future<void> current;
    current = run()
        .catchError((Object _) {})
        .whenComplete(() {
          if (identical(_activeOp, current)) {
            _activeOp = null;
          }
        });
    _activeOp = current;
    return current;
  }

  Future<void> _drainPendingCancelBeforeListen() async {
    final pending = _pendingCancel;
    if (pending == null) return;
    var done = false;
    unawaited(pending.whenComplete(() => done = true));
    for (var i = 0; i < 2 && !done; i++) {
      await Future<void>.microtask(() {});
    }
    if (done) return;
    await pending.timeout(
      const Duration(milliseconds: 80),
      onTimeout: () {},
    );
  }

  Future<void> _cancelNativeSubNonBlocking(
    StreamSubscription<Object?> sub,
  ) async {
    var completed = false;
    late final Future<void> cancelOp;
    cancelOp = sub.cancel().catchError((Object _) {}).whenComplete(() {
      completed = true;
      if (identical(_pendingCancel, cancelOp)) {
        _pendingCancel = null;
      }
    });
    _pendingCancel = cancelOp;
    // 先让出微任务：同步/微任务完成的 MockStreamHandler 会立即执行完毕；
    // 若在 FakeAsync 下遇到未 mock 的 EventChannel（或原生慢 onCancel），则绝不创建泄露 Timer 也不卡死回滚/断开链，
    // 由下一次 addListener 在 _drainPendingCancelBeforeListen 中串行衔接。
    for (var i = 0; i < 2 && !completed; i++) {
      await Future<void>.microtask(() {});
    }
  }

  void resetReattachAttempts() {
    _reattachAttempts = 0;
  }

  Future<void> ensureSubscribed(
    EventChannel channel, {
    bool resetReattachAttempts = false,
  }) {
    _lastChannel = channel;
    if (resetReattachAttempts) {
      _reattachAttempts = 0;
    }
    return _enqueue(() async {
      if (_listeners.isEmpty || _nativeSub != null) return;
      await _drainPendingCancelBeforeListen();
      if (_listeners.isEmpty || _nativeSub != null) return;
      _cancelReattachTimer();
      final subId = 'lan_router_${++_subSeq}';
      try {
        late final StreamSubscription<Object?> created;
        created = channel
            .receiveBroadcastStream(<String, Object?>{'subscriptionId': subId})
            .listen(
              (Object? rawEvent) {
                _reattachAttempts = 0;
                if (rawEvent is! Map) return;
                final normalized = <String, Object?>{
                  for (final entry in rawEvent.entries)
                    entry.key.toString(): entry.value,
                };
                for (final cb in List<void Function(Map<String, Object?>)>.of(
                  _listeners,
                )) {
                  try {
                    cb(normalized);
                  } catch (_) {
                    // 单监听者异常绝不阻断其余监听者接收原生事件
                  }
                }
              },
              onError: (Object error) {
                // 底层流出错时仅释放对应句柄并受控重挂，避免在册实例永久失聪
                if (identical(_nativeSub, created)) {
                  _nativeSub = null;
                  _scheduleReattachIfListenersRemain(error: error);
                }
              },
              onDone: () {
                if (identical(_nativeSub, created)) {
                  _nativeSub = null;
                  _scheduleReattachIfListenersRemain();
                }
              },
              cancelOnError: true,
            );
        _nativeSub = created;
      } catch (e) {
        _nativeSub = null;
        _scheduleReattachIfListenersRemain(error: e);
      }
    });
  }

  Future<void> addListener(
    EventChannel channel,
    void Function(Map<String, Object?>) listener,
  ) {
    _listeners.add(listener);
    return ensureSubscribed(channel, resetReattachAttempts: true);
  }

  Future<void> removeListener(void Function(Map<String, Object?>) listener) {
    _listeners.remove(listener);
    return _enqueue(() async {
      if (_listeners.isNotEmpty) return;
      _cancelReattachTimer();
      _reattachAttempts = 0;
      final sub = _nativeSub;
      _nativeSub = null;
      if (sub != null) {
        await _cancelNativeSubNonBlocking(sub);
      }
    });
  }

  Future<void> _forceReset() async {
    _listeners.clear();
    _cancelReattachTimer();
    _reattachAttempts = 0;
    _activeOp = null;
    _pendingCancel = null;
    final sub = _nativeSub;
    _nativeSub = null;
    if (sub != null) {
      await _cancelNativeSubNonBlocking(sub);
      _pendingCancel = null;
    }
  }
}

class _InboundBlobChunkAssembly {
  _InboundBlobChunkAssembly({
    required this.transferId,
    required this.spaceId,
    required this.blobHash,
    required this.tier,
    required this.totalParts,
    required this.totalBytes,
    required this.cipherSha256,
    required this.createdAtMs,
    required this.sourcePeerId,
  }) : lastUpdatedAtMs = createdAtMs;

  final String transferId;
  final String spaceId;
  final String blobHash;
  final SyncBlobTier tier;
  final int totalParts;
  final int totalBytes;
  final String cipherSha256;
  final int createdAtMs;
  final String? sourcePeerId;
  int lastUpdatedAtMs;
  final Map<int, Uint8List> parts = <int, Uint8List>{};
  int receivedBytes = 0;
  bool endReceived = false;

  String get cacheKey => '${tier.storageValue}:$blobHash';
}

/// ¥0 同城局域网毫秒级实时传输适配器（桥接原生 `couple_photo_prototype/couple_sync` 通道）。
///
/// 原生通道方法对齐 `CoupleSyncChannelController`：
/// - `startLanDiscoveryAndServer` / `stopLanService` / `getLocalLanAddress`
/// - `connectLanPeer` / `sendLanFrame` / `listDiscoveredPeers` / `buildPairingQrPayload`
/// - 事件通道 `couple_photo_prototype/couple_sync_events`（生产 `LanRealtimeTransport.live()` 默认启用）。
String pairedLanShortCode(String spaceId, String deviceId, int port) {
  final digest = SyncCryptoHelper.sha256Hex('withyou:lan:code:v1|$spaceId|$deviceId|$port');
  return (int.parse(digest.substring(0, 8), radix: 16) % 1000000)
      .toString()
      .padLeft(6, '0');
}

SyncPeerPresence? resolvePairedLanShortCode({
  required String code,
  required String spaceId,
  required String localDeviceId,
  required Iterable<SyncPeerPresence> peers,
}) {
  if (spaceId.isEmpty || !RegExp(r'^\d{6}$').hasMatch(code)) return null;
  SyncPeerPresence? match;
  for (final peer in peers) {
    final port = peer.port;
    if (!peer.isOnline || peer.deviceId.isEmpty || peer.deviceId == localDeviceId ||
        port == null || port < 1024 || port > 65535 ||
        !LanAddressGuard.isAllowedLanAddress(peer.host) ||
        pairedLanShortCode(spaceId, peer.deviceId, port) != code) {
      continue;
    }
    if (match != null) return null;
    match = peer;
  }
  return match;
}

class LanRealtimeTransport
    implements
        CoupleSyncTransport,
        CoupleSyncUnbindSignaling,
        CoupleSyncUnbindPublisher,
        CoupleSyncAuthenticatedCoViewSignaling,
        CoupleSyncRepositoryIdentityProvider {
  /// 单帧发送密文字节阈值（默认 6 MiB 原始密文 -> 约 8 MiB Base64，远低于 16 MiB 单帧红线）。
  static const int defaultSingleFrameMaxBlobBytes = 6 * 1024 * 1024;

  /// 应用层分片每片原始密文字节数（默认 1 MiB -> 约 1.33 MiB Base64）。
  static const int defaultBlobChunkRawBytes = 1024 * 1024;

  /// 应用层分片重组允许的最大密文总长度（默认 32 MiB，与原生 `MAX_SYNC_BLOB_BYTES` 严格对齐）。
  static const int defaultMaxChunkedBlobBytes = 32 * 1024 * 1024;

  /// 原生 LAN WebSocket 单帧硬上限（16 MiB，与 Android `LanSyncProtocolSpec.MAX_WS_FRAME_BYTES` 严格对齐）。
  static const int maxNativeWebSocketFrameBytes = 16 * 1024 * 1024;

  /// 原生 LAN 应用数据帧包头字节开销（4 B Magic + 1 B PacketType，与 `encodeAppDataPacket` 对齐）。
  static const int nativeAppDataPacketHeaderBytes = 5;

  /// 单次 `sendLanFrame` 应用载荷（如 `envelopes` / `sync_hello` JSON 帧）最大可发送字节数
  /// （`16 MiB - 5 B = 16,777,211 B`；超出此值原生 `writeSessionFrame` 会拒绝发送以防 OOM DoS）。
  static const int maxSingleFramePayloadBytes =
      maxNativeWebSocketFrameBytes - nativeAppDataPacketHeaderBytes;

  /// 建议上层单次 `pushEnvelopes` 打包 `envelopes` 帧的安全目标上限（8 MiB 线缆字节）。
  ///
  /// 128 KiB ~ 256 KiB 级分片检查点 `SyncEnvelopeV1`（Base64 + JSON 封装后约 180 KiB ~ 350 KiB/片）
  /// 可无障碍单帧或多片合批推送；控制在 8 MiB 内可为 16 MiB 原生红线与 32 MiB EventChannel 背压留足余量。
  static const int recommendedMaxEnvelopeFrameBytes = 8 * 1024 * 1024;

  /// 入站信封内存缓冲硬上限（条数与字节预算，防 OOM DoS，超出按 FIFO 淘汰旧信封）。
  static const int maxInboundBufferEnvelopes = _maxInboundBufferEnvelopes;
  static const int maxInboundBufferBytes = _maxInboundBufferBytes;

  LanRealtimeTransport({
    MethodChannel? channel,
    EventChannel? eventChannel,
    this.eventStreamOverride,
    int Function()? nowMsProvider,
    this.coViewEncryptor,
    this.coViewDecryptor,
    this.unbindProofVerifier,
    this.onAuthDiagnostic,
    this.serviceType = '_withyousync._tcp.',
    this.chunkSizeBytes = 64 * 1024,
    this.listenNativeEventChannel = false,
    bool? autoConnectDiscoveredPeers,
    this.persistentResume = false,
    this.verifyBlobHashAsCipherSha256 = false,
    this.unbindFrameFlushDelay = const Duration(milliseconds: 220),
    this.stopLanServiceTimeout = const Duration(milliseconds: 2500),
    this.blobDownloadTimeout = const Duration(seconds: 15),
    this.peerReconnectBaseDelay = const Duration(milliseconds: 1000),
    this.maxPeerReconnectDelay = const Duration(seconds: 30),
    this.maxSingleFrameBlobBytes = defaultSingleFrameMaxBlobBytes,
    this.blobChunkRawBytes = defaultBlobChunkRawBytes,
    this.maxChunkedBlobBytes = defaultMaxChunkedBlobBytes,
    this.blobChunkPacingDelay = const Duration(milliseconds: 12),
    this.blobChunkPacingIntervalParts = 4,
    this.candidateRaceStaggerDelay = const Duration(milliseconds: 220),
  }) : _channel =
           channel ?? const MethodChannel(kCoupleSyncMethodChannelName),
       _eventChannel =
           eventChannel ?? const EventChannel(kCoupleSyncEventChannelName),
       _nowMsProvider = nowMsProvider ?? _defaultNowMs,
       autoConnectDiscoveredPeers =
           autoConnectDiscoveredPeers ?? listenNativeEventChannel;

  /// V11.1 生产实机工厂：默认开启原生 EventChannel 实时监听与 NSD 伴侣自动重连。
  factory LanRealtimeTransport.live({
    MethodChannel? channel,
    EventChannel? eventChannel,
    Stream<Object?>? eventStreamOverride,
    int Function()? nowMsProvider,
    CoViewSignalEncryptor? coViewEncryptor,
    CoViewSignalDecryptor? coViewDecryptor,
    LanUnbindProofVerifier? unbindProofVerifier,
    void Function(LanAuthDiagnosticEvent event)? onAuthDiagnostic,
    bool verifyBlobHashAsCipherSha256 = false,
    Duration unbindFrameFlushDelay = const Duration(milliseconds: 220),
    Duration stopLanServiceTimeout = const Duration(milliseconds: 2500),
    Duration blobDownloadTimeout = const Duration(seconds: 15),
    Duration peerReconnectBaseDelay = const Duration(milliseconds: 1000),
    Duration maxPeerReconnectDelay = const Duration(seconds: 30),
    int maxSingleFrameBlobBytes = defaultSingleFrameMaxBlobBytes,
    int blobChunkRawBytes = defaultBlobChunkRawBytes,
    int maxChunkedBlobBytes = defaultMaxChunkedBlobBytes,
    Duration blobChunkPacingDelay = const Duration(milliseconds: 12),
    int blobChunkPacingIntervalParts = 4,
    Duration candidateRaceStaggerDelay = const Duration(milliseconds: 220),
  }) {
    return LanRealtimeTransport(
      channel: channel,
      eventChannel: eventChannel,
      eventStreamOverride: eventStreamOverride,
      nowMsProvider: nowMsProvider,
      coViewEncryptor: coViewEncryptor,
      coViewDecryptor: coViewDecryptor,
      unbindProofVerifier: unbindProofVerifier,
      onAuthDiagnostic: onAuthDiagnostic,
      persistentResume: LanPersistentResumeStore.enabled,
      listenNativeEventChannel: true,
      autoConnectDiscoveredPeers: true,
      verifyBlobHashAsCipherSha256: verifyBlobHashAsCipherSha256,
      unbindFrameFlushDelay: unbindFrameFlushDelay,
      stopLanServiceTimeout: stopLanServiceTimeout,
      blobDownloadTimeout: blobDownloadTimeout,
      peerReconnectBaseDelay: peerReconnectBaseDelay,
      maxPeerReconnectDelay: maxPeerReconnectDelay,
      maxSingleFrameBlobBytes: maxSingleFrameBlobBytes,
      blobChunkRawBytes: blobChunkRawBytes,
      maxChunkedBlobBytes: maxChunkedBlobBytes,
      blobChunkPacingDelay: blobChunkPacingDelay,
      blobChunkPacingIntervalParts: blobChunkPacingIntervalParts,
      candidateRaceStaggerDelay: candidateRaceStaggerDelay,
    );
  }

  /// 仅供单元测试显式重置进程级原生事件路由器，确保跨测试用例零残留。
  @visibleForTesting
  static Future<void> debugResetNativeEventRouters({String? channelName}) =>
      _NativeLanEventRouter.resetAllForTest(channelName: channelName);

  final MethodChannel _channel;
  final EventChannel _eventChannel;
  final Stream<Object?>? eventStreamOverride;
  final int Function() _nowMsProvider;
  final CoViewSignalEncryptor? coViewEncryptor;
  final CoViewSignalDecryptor? coViewDecryptor;
  final LanUnbindProofVerifier? unbindProofVerifier;
  final void Function(LanAuthDiagnosticEvent event)? onAuthDiagnostic;
  void Function(
    String blobHash,
    SyncBlobTier tier,
    int sentBytes,
    int totalBytes,
    int resumedFromBytes,
  )? onBlobUploadProgress;
  final bool persistentResume;
  late final _disk = LanPersistentResumeStore(_channel);
  Future<void> _stagingTail = Future<void>.value();
  int _pendingStageBytes = 0;
  int _pendingStageFrames = 0;
  final _resumeOffsets = <String, int>{};
  final _retried = <String>{};
  ({String scope, Uint8List bytes})? _lastServedOriginal;
  void Function(String, SyncBlobTier, int, int, int)? onBlobDownloadProgress;

  final String serviceType;
  final int chunkSizeBytes;
  final bool listenNativeEventChannel;
  final bool autoConnectDiscoveredPeers;
  final bool verifyBlobHashAsCipherSha256;
  final Duration unbindFrameFlushDelay;
  final Duration stopLanServiceTimeout;
  final Duration blobDownloadTimeout;
  final Duration peerReconnectBaseDelay;
  final Duration maxPeerReconnectDelay;
  final int maxSingleFrameBlobBytes;
  final int blobChunkRawBytes;
  bool get autoMirrorOriginals {
    final cfg = _config;
    return cfg != null && cfg.bandwidthPolicy.shouldAutoTransferOriginal(onWifi: cfg.onWifi);
  }

  final int maxChunkedBlobBytes;
  int _cipherLimit(SyncBlobTier tier) => maxChunkedBlobBytes +
      (tier == SyncBlobTier.motion ? 1024 * 1024 : 0);
  final Duration blobChunkPacingDelay;
  final int blobChunkPacingIntervalParts;
  final Duration candidateRaceStaggerDelay;

  final StreamController<SyncTransportConnectionState> _stateController =
      StreamController<SyncTransportConnectionState>.broadcast();
  final StreamController<SyncEnvelopeV1> _inboundEnvelopeController =
      StreamController<SyncEnvelopeV1>.broadcast();
  final StreamController<CoViewState> _inboundCoViewController =
      StreamController<CoViewState>.broadcast();
  final StreamController<AuthenticatedCoViewSignal>
  _authenticatedCoViewController =
      StreamController<AuthenticatedCoViewSignal>.broadcast();
  final StreamController<SyncTransportTrafficEvent> _trafficController =
      StreamController<SyncTransportTrafficEvent>.broadcast();
  final StreamController<List<SyncPeerPresence>> _peersController =
      StreamController<List<SyncPeerPresence>>.broadcast();
  final StreamController<RemoteUnbindSignal> _remoteUnbindController =
      StreamController<RemoteUnbindSignal>.broadcast();
  final StreamController<RemoteUnbindSignal> _unverifiedUnbindController =
      StreamController<RemoteUnbindSignal>.broadcast();
  final StreamController<LanAuthDiagnosticEvent> _authDiagnosticController =
      StreamController<LanAuthDiagnosticEvent>.broadcast();
  final StreamController<InboundLanBlobPacket> _inboundBlobController =
      StreamController<InboundLanBlobPacket>.broadcast();
  final StreamController<Map<String, dynamic>> _inboundPairingAckController =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<LanPeerConnectionEvent> _peerConnectionController =
      StreamController<LanPeerConnectionEvent>.broadcast();
  final StreamController<LanNetworkChangedEvent> _networkChangedController =
      StreamController<LanNetworkChangedEvent>.broadcast();
  final StreamController<LanSyncHelloEvent> _syncHelloController =
      StreamController<LanSyncHelloEvent>.broadcast();

  StreamSubscription<Object?>? _eventSubscription;
  void Function(Map<String, Object?>)? _routerListener;
  _NativeLanEventRouter? _attachedRouter;
  Future<void>? _activeEventChannelOp;
  SyncTransportConnectionState _connectionState =
      SyncTransportConnectionState.disconnected;
  SyncTransportConfig? _config;
  bool _connected = false;
  bool _serverRunning = false;
  bool _disposed = false;
  bool _disposing = false;
  int _connectionGeneration = 0;
  int _boundPort = 0;
  String? _boundHost;
  String? _boundPairingToken;
  String? _connectedPeerId;
  int _localCursorSeq = 0;
  int _coViewSignalSeq = 0;
  int _blobTransferSeq = 0;
  String? _lastConnectError;
  final LinkedHashMap<
    String,
    ({
      String cipherSha256,
      String transferId,
      String peerId,
      int totalParts,
      int safeChunkLen,
    })
  >
  _resumableBlobUploads =
      LinkedHashMap<
        String,
        ({
          String cipherSha256,
          String transferId,
          String peerId,
          int totalParts,
          int safeChunkLen,
        })
      >();
  final _resumeReplies = <String, ({String peerId, Completer<int> response})>{};
  static const int _maxResumableBlobUploads = 64;
  String? _lastGateway;
  List<String> _localLanIps = const <String>[];
  List<String> _candidateHosts = const <String>[];
  bool _isLikelyEmulatorNat = false;
  bool _hasClockSkewError = false;
  int? _lastClockSkewServerTsMs;
  RemoteUnbindSignal? _lastUnverifiedUnbindSignal;

  static const int _maxKnownRemoteBlobs = 4096;
  static const int _maxReceivedBlobCacheEntries = 96;
  static const int _maxReceivedBlobCacheBytes = 32 * 1024 * 1024;
  static const int _maxInboundBufferEnvelopes = 256;
  static const int _maxInboundBufferBytes = 32 * 1024 * 1024;
  static const int _maxSeenCoViewSignals = 512;
  static const int _maxCoViewLeaders = 64;
  static const int _maxToleratedCoViewInitialSkewMs = 24 * 60 * 60 * 1000;
  static const int _maxAutoReconnectTimerAttempts = 8;
  static const int _maxConcurrentBlobChunkAssemblies = 4;
  static const int _maxTotalBlobChunkAssemblyBytes = 64 * 1024 * 1024;
  static const int _blobChunkAssemblyIdleTtlMs = 60 * 1000;
  static const int _maxBlobChunkParts = 128;

  final List<SyncEnvelopeV1> _inboundBuffer = <SyncEnvelopeV1>[];
  int _inboundBufferBytes = 0;

  // A rejected realtime item can also disappear from the bounded pull buffer.
  // Track compact wire identities, never additional copies of the payload.
  // A null peer marks an exact replay waiting for its snapshot write.
  final _rejectedInbound = <String, String?>{};
  final _pendingReconcilePeers = <String>{};
  bool _pendingReconcileAll = false;
  final _lastGapRequest = <String, int>{};
  static const _gapRetryDelay = Duration(seconds: 5);
  final _gapRequestsInFlight = <String>{};
  final _processedInbound = Expando<bool>();
  final _failedInbound = Expando<bool>();
  final _recordedRejectionInbound = Expando<bool>();
  final _peerSessionEpochs = <String, int>{};
  final _activeReconcileRounds = <String, _PeerReconcileRound>{};
  final _reconciledPeersAtRevision = <String>{};
  int _reconciledRevision = -1;
  int _reconcileSeq = 0;
  bool _inboundTrackingExhausted = false;
  int _rejectionRevision = 0;

  bool get hasInboundGap =>
      _inboundTrackingExhausted ||
      _rejectedInbound.isNotEmpty ||
      _pendingReconcileAll ||
      _pendingReconcilePeers.isNotEmpty;

  bool get isInboundGapAllPeers =>
      _inboundTrackingExhausted || _pendingReconcileAll;

  Set<String> get pendingGapPeers => Set<String>.unmodifiable(<String>{
    ..._pendingReconcilePeers,
    ..._rejectedInbound.values.whereType<String>(),
  });

  void seedPendingReconcile({
    required Set<String> peers,
    required bool allPeers,
  }) {
    if (_disposed) return;
    if (!allPeers && peers.isEmpty) return;
    _rejectionRevision++;
    _reconciledPeersAtRevision.clear();
    _reconciledRevision = -1;
    if (allPeers) {
      _pendingReconcileAll = true;
    }
    for (final raw in peers) {
      final clean = raw.trim();
      if (clean.isNotEmpty && _pendingReconcilePeers.length < 32) {
        _pendingReconcilePeers.add(clean);
      }
    }
  }

  void pruneUnauthorizedGapPeers(Set<String> authorizedPeers) {
    if (_disposed) return;
    _pendingReconcilePeers.removeWhere((peer) => !authorizedPeers.contains(peer));
    _rejectedInbound.removeWhere(
      (_, peer) => peer != null && !authorizedPeers.contains(peer),
    );
    _activeReconcileRounds.removeWhere(
      (peer, _) => !authorizedPeers.contains(peer),
    );
    _lastGapRequest.removeWhere((peer, _) => !authorizedPeers.contains(peer));
    if (authorizedPeers.isEmpty) {
      _pendingReconcileAll = false;
      _inboundTrackingExhausted = false;
      _reconciledPeersAtRevision.clear();
    }
  }

  String _wireKey(SyncEnvelopeV1 envelope) =>
      SyncCryptoHelper.digestHex(jsonEncode(envelope.toJson()));

  void recordInboundRejection(SyncEnvelopeV1 envelope) {
    if (_disposed || envelope.spaceId != _config?.spaceId) {
      return;
    }
    _recordedRejectionInbound[envelope] = true;
    _rejectionRevision++;
    _reconciledPeersAtRevision.clear();
    _reconciledRevision = -1;
    if (_inboundTrackingExhausted) {
      _pendingReconcileAll = true;
      return;
    }
    final key = _wireKey(envelope);
    if (_rejectedInbound.length >= _maxInboundBufferEnvelopes &&
        !_rejectedInbound.containsKey(key)) {
      _inboundTrackingExhausted = true;
      _pendingReconcileAll = true;
      return;
    }
    _rejectedInbound[key] = envelope.senderDeviceId;
  }

  void recordInboundReplay(SyncEnvelopeV1 envelope) {
    _processedInbound[envelope] = true;
    _failedInbound[envelope] = false;
    if (_rejectedInbound.isEmpty || _inboundTrackingExhausted) return;
    final key = _wireKey(envelope);
    if (_rejectedInbound.containsKey(key)) _rejectedInbound[key] = null;
  }

  /// Marks an envelope whose realtime projection/processing threw an error.
  /// If it is still in [_inboundBuffer], local `syncNow()` pull replay can
  /// recover it without network reconciliation; if already evicted (or evicted
  /// later before succeeding), records a durable inbound gap immediately.
  bool markInboundProcessingFailed(SyncEnvelopeV1 envelope) {
    if (_disposed || envelope.spaceId != _config?.spaceId) return false;
    _failedInbound[envelope] = true;
    final stillBuffered = _inboundBuffer.any((e) => identical(e, envelope));
    if (!stillBuffered && _recordedRejectionInbound[envelope] != true) {
      recordInboundRejection(envelope);
      return true;
    }
    return false;
  }

  /// Called when the transport autonomously records an inbound gap (such as an
  /// oversized envelope or FIFO eviction of an unprocessed buffered envelope).
  void Function(LanRealtimeTransport transport)? onInboundGapRecorded;

  /// Record a verified, projected filtered-checkpoint chunk against the active
  /// reconciliation round for [senderDeviceId]. Returns `true` when this chunk
  /// completes the round and awaits snapshot persistence. Never clears the gap
  /// until every chunk `0..chunkTotal-1` arrives in the same session and
  /// revision and the merged snapshot is persisted.
  bool recordCheckpointReconcileChunk({
    required String senderDeviceId,
    required String reconcileAckId,
    required String reconcileBatchId,
    required int chunkIndex,
    required int chunkTotal,
  }) {
    if (_disposed || !hasInboundGap) return false;
    final cleanPeer = senderDeviceId.trim();
    final cleanAck = reconcileAckId.trim();
    final cleanBatch = reconcileBatchId.trim();
    if (cleanPeer.isEmpty ||
        cleanAck.isEmpty ||
        cleanBatch.isEmpty ||
        !_connectedPeerIds.contains(cleanPeer) ||
        chunkTotal < 1 ||
        chunkTotal > 1024 ||
        chunkIndex < 0 ||
        chunkIndex >= chunkTotal) {
      return false;
    }
    final round = _activeReconcileRounds[cleanPeer];
    if (round == null) return false;
    if (round.reconcileId != cleanAck) return false;
    if (round.peerSessionEpoch != (_peerSessionEpochs[cleanPeer] ?? 0)) {
      return false;
    }
    if (round.revisionAtStart != _rejectionRevision) return false;
    if (round.batchId == null) {
      round.batchId = cleanBatch;
      round.chunkTotal = chunkTotal;
    } else if (round.batchId != cleanBatch || round.chunkTotal != chunkTotal) {
      return false;
    }
    round.receivedChunks.add(chunkIndex);
    if (round.receivedChunks.length == round.chunkTotal) {
      round.completedAwaitingPersist = true;
      return true;
    }
    return false;
  }

  /// Snapshot only the processed instances still retained by the pull buffer.
  List<SyncEnvelopeV1> processedBeforeSnapshot() => _inboundBuffer
      .where((item) => _processedInbound[item] == true)
      .toList(growable: false);

  /// Request filtered history without disclosing local operation identifiers.
  /// Sending a hello never acknowledges a missing envelope.
  Future<void> requestGapHistory(Set<String> authorizedPeers) async {
    if (_disposed || !hasConnectedPeer || !hasInboundGap) return;
    final candidates = isInboundGapAllPeers
        ? authorizedPeers
        : pendingGapPeers.intersection(authorizedPeers);
    _lastGapRequest.removeWhere((peer, _) => !authorizedPeers.contains(peer));
    await Future.wait(candidates.map((peer) async {
      if (!_connectedPeerIds.contains(peer)) return;
      final existingRound = _activeReconcileRounds[peer];
      final epoch = _peerSessionEpochs[peer] ?? 0;
      if (existingRound != null &&
          existingRound.completedAwaitingPersist &&
          existingRound.revisionAtStart == _rejectionRevision &&
          existingRound.peerSessionEpoch == epoch) {
        return;
      }
      final now = _nowMsProvider();
      final last = _lastGapRequest[peer];
      if (last != null && now >= last && now - last < _gapRetryDelay.inMilliseconds) {
        return;
      }
      if (!_gapRequestsInFlight.add(peer)) return;
      _lastGapRequest[peer] = now;
      final roundId = 'rec_${++_reconcileSeq}_$now';
      final revision = _rejectionRevision;
      final round = _PeerReconcileRound(
        peerId: peer,
        reconcileId: roundId,
        peerSessionEpoch: epoch,
        revisionAtStart: revision,
      );
      _activeReconcileRounds[peer] = round;
      try {
        await sendSyncHello(
          knownOpIds: const {},
          targetPeerId: peer,
          reconcileId: roundId,
        );
      } finally {
        _gapRequestsInFlight.remove(peer);
      }
    }));
  }

  /// Captures ready exact replays and completed reconcile rounds immediately
  /// before a snapshot write so [applyCapturedReconcileCommit] can atomically
  /// clear them once persistence succeeds (shared by auto-persist and syncNow).
  Object? captureReadyReconcileCommit({Set<String>? authorizedPeers}) {
    if (_disposed || !hasInboundGap) return null;
    final revision = _rejectionRevision;
    final replayed = (!_inboundTrackingExhausted &&
            _rejectedInbound.containsValue(null))
        ? _rejectedInbound.entries
            .where((entry) => entry.value == null)
            .map((entry) => entry.key)
            .toList(growable: false)
        : const <String>[];
    final reconciledPeers = <String>{};
    final peerEpochs = <String, int>{};
    for (final entry in _activeReconcileRounds.entries) {
      final epoch = _peerSessionEpochs[entry.key] ?? 0;
      if (entry.value.completedAwaitingPersist &&
          entry.value.revisionAtStart == revision &&
          entry.value.peerSessionEpoch == epoch &&
          (authorizedPeers == null || authorizedPeers.contains(entry.key))) {
        reconciledPeers.add(entry.key);
        peerEpochs[entry.key] = epoch;
      }
    }
    final snapshot = _InboundReconcileCommitSnapshot(
      revision: revision,
      replayedKeys: replayed,
      reconciledPeers: reconciledPeers,
      peerEpochs: peerEpochs,
    );
    return snapshot.isEmpty ? null : snapshot;
  }

  /// Atomically applies a previously captured commit token after the merged
  /// snapshot has been durably persisted in the same session and revision.
  bool applyCapturedReconcileCommit(
    Object? token, {
    Set<String>? authorizedPeers,
  }) {
    if (_disposed || token is! _InboundReconcileCommitSnapshot) {
      return false;
    }
    if (token.revision != _rejectionRevision) {
      return false;
    }
    final stillValidPeers = <String>{
      for (final peer in token.reconciledPeers)
        if ((_peerSessionEpochs[peer] ?? 0) == token.peerEpochs[peer] &&
            (authorizedPeers == null || authorizedPeers.contains(peer)))
          peer,
    };
    if (token.replayedKeys.isEmpty && stillValidPeers.isEmpty) {
      return false;
    }
    token.replayedKeys.forEach(_rejectedInbound.remove);
    if (stillValidPeers.isNotEmpty) {
      if (_reconciledRevision != token.revision) {
        _reconciledPeersAtRevision.clear();
        _reconciledRevision = token.revision;
      }
      _reconciledPeersAtRevision.addAll(stillValidPeers);
      _rejectedInbound.removeWhere(
        (_, peer) => peer != null && stillValidPeers.contains(peer),
      );
      for (final peer in stillValidPeers) {
        _pendingReconcilePeers.remove(peer);
        _activeReconcileRounds.remove(peer);
        _lastGapRequest.remove(peer);
      }
      if (isInboundGapAllPeers &&
          authorizedPeers != null &&
          authorizedPeers.isNotEmpty &&
          authorizedPeers.every(_reconciledPeersAtRevision.contains)) {
        _inboundTrackingExhausted = false;
        _pendingReconcileAll = false;
        _rejectedInbound.clear();
        _pendingReconcilePeers.clear();
      }
    }
    if (!hasInboundGap) {
      _lastGapRequest.clear();
      _activeReconcileRounds.clear();
      _reconciledPeersAtRevision.clear();
    }
    return true;
  }

  /// Only clear replayed or reconciled gaps after the same session has saved
  /// its projections and snapshot without any newer rejection arriving.
  Future<bool> commitInboundReplays(
    Future<bool> Function() persist, {
    Set<String>? authorizedPeers,
  }) async {
    final token = captureReadyReconcileCommit(authorizedPeers: authorizedPeers);
    if (token == null) {
      return false;
    }
    if (!await persist()) {
      return false;
    }
    return applyCapturedReconcileCommit(
      token,
      authorizedPeers: authorizedPeers,
    );
  }
  final LinkedHashSet<String> _knownRemoteBlobHashes = LinkedHashSet<String>();
  final LinkedHashMap<String, Uint8List> _receivedBlobCache =
      LinkedHashMap<String, Uint8List>();
  int _receivedBlobCacheBytes = 0;
  final Map<String, List<Completer<SyncBlobTransferResult?>>> _pendingBlobDownloads =
      <String, List<Completer<SyncBlobTransferResult?>>>{};
  final LinkedHashMap<String, _InboundBlobChunkAssembly> _inboundBlobChunks =
      LinkedHashMap<String, _InboundBlobChunkAssembly>();
  int _inboundBlobChunksTotalBytes = 0;
  final Map<String, int> _lastBlobChunkActivityAtMsByCacheKey = <String, int>{};
  final LinkedHashSet<String> _connectedPeerIds = LinkedHashSet<String>();
  final Set<String> _inFlightPeerConnectIds = <String>{};
  final Set<String> _clockSkewBlockedPeerIds = <String>{};
  final Map<String, int> _peerReconnectAttempts = <String, int>{};
  final Map<String, int> _peerNextConnectAllowedAtMs = <String, int>{};
  final Map<String, Timer> _peerReconnectTimers = <String, Timer>{};
  final LinkedHashSet<String> _seenCoViewSignalIds = LinkedHashSet<String>();
  final LinkedHashMap<String, int> _lastCoViewUpdatedAtByLeader =
      LinkedHashMap<String, int>();
  final LinkedHashMap<String, int> _coViewClockOffsetBySender =
      LinkedHashMap<String, int>();
  List<SyncPeerPresence> _peers = const <SyncPeerPresence>[];

  /// 收到对端 `blob_get` 请求时的本地密文查询钩子（供 `CoupleLibraryBridge` 注入）。
  Future<Uint8List?> Function(String blobHash, SyncBlobTier tier)?
      onResolveLocalEncryptedBlob;

  /// 收到对端 `blob_has_query` 请求时的本地可恢复文件逐项核对钩子（供 `CoupleLibraryBridge` 注入）。
  Future<Map<String, bool>> Function(
    List<({String key, String blobHash, SyncBlobTier tier})> items,
  )?
  onCheckLocalRecoverableBlobs;

  Future<Map<String, bool>> Function(
    String peer,
    List<({String key, String blobHash, SyncBlobTier tier, String photoId})> items,
  )? onCheckSavedPhotos;

  final Map<
    String,
    ({String peerId, String session, String digest, Completer<Map<String, bool>?> response})
  >
  _recoverableQueryReplies =
      <String, ({String peerId, String session, String digest, Completer<Map<String, bool>?> response})>{};
  final _controlFrames = _ControlFrames();
  final _proofReplay = <String, int>{};
  int _recoverableQuerySeq = 0;

  ({int keyVersion, String? photoHash})? Function(
    String space, String hash, SyncBlobTier tier,
  )? authorizeStagedCommit;
  void Function(String hash, SyncBlobTier tier, String path)? onStagedFile;

  /// 收到对端 `sync_hello` 互拉请求时的回调（供 `CoupleSpaceStore` 补发对端缺失的共享层 Op，保持旧签名 100% 兼容）。
  Future<void> Function(String peerId, Set<String> peerKnownOpIds)?
      onPeerSyncHelloReceived;

  /// 收到对端 `sync_hello` 互拉与能力协商事件时的完整结构化回调（携带 `stateDigest` 与 `supportsFilteredCheckpoint`）。
  Future<void> Function(LanSyncHelloEvent event)? onPeerSyncHelloEvent;

  /// V11.2 局域网 `pair_ack` 防抢注验签上下文（配对窗口期强检 challengeCode + HMAC + TTL）。
  ({
    String spaceId,
    String challengeCode,
    String spaceKeyMaterial,
    int expiresAtMs,
  })?
  _expectedPairingAckGuard;

  /// 设定局域网配对期 `pair_ack` 强校验守卫（防同网段伪造抢注）。
  void setExpectedPairingAckGuard({
    required String spaceId,
    required String challengeCode,
    required String spaceKeyMaterial,
    required int expiresAtMs,
  }) {
    _expectedPairingAckGuard = (
      spaceId: spaceId.trim(),
      challengeCode: challengeCode.trim(),
      spaceKeyMaterial: spaceKeyMaterial,
      expiresAtMs: expiresAtMs,
    );
  }

  /// 清除局域网配对期 `pair_ack` 强校验守卫（配对完成或取消后调用）。
  void clearExpectedPairingAckGuard() {
    _expectedPairingAckGuard = null;
  }

  int get boundPort => _boundPort;
  String? get boundHost => _boundHost;
  String? get connectedPeerId => _connectedPeerId;

  @override
  String? get activeRepositoryIdentity => SyncRepositoryIdentityHelper.buildLanRepoId(
    peerDeviceId: _connectedPeerId,
    host: _config?.lanHost ?? _boundHost,
    port: _config?.lanPort ?? (_boundPort > 0 ? _boundPort : null),
  );
  String? get lastConnectError => _lastConnectError;
  String? get lastGateway => _lastGateway;
  String? get gatewayIp => _lastGateway;
  List<String> get localLanIps => _localLanIps;
  List<String> get candidateHosts => _candidateHosts;
  bool get isLikelyEmulatorNat => _isLikelyEmulatorNat;
  bool get hasClockSkewError => _hasClockSkewError;
  int? get lastClockSkewServerTsMs => _lastClockSkewServerTsMs;
  RemoteUnbindSignal? get lastUnverifiedUnbindSignal =>
      _lastUnverifiedUnbindSignal;
  void clearUnverifiedUnbindSignal() {
    _lastUnverifiedUnbindSignal = null;
  }

  List<SyncPeerPresence> get currentDiscoveredPeers => _peers;
  Set<String> get connectedPeerIds => Set<String>.unmodifiable(_connectedPeerIds);

  /// 仅 1 台对端在线时保留定向 `peerId` 兼容既有单对端链路；
  /// 当 0 台或 2+ 台设备同时在线时省略 `peerId`，触发原生 `broadcastFrame` 覆盖全部已连设备。
  String? get _singleConnectedPeerIdOrNull =>
      _connectedPeerIds.length == 1 ? _connectedPeerIds.first : null;

  bool get isServerRunning => _serverRunning;
  bool get serverRunning => _serverRunning;

  /// 仅本机已起服监听但尚未连上任何伴侣对端（明确与 [hasConnectedPeer] 区分，杜绝假绿）。
  bool get isListening => _serverRunning && !hasConnectedPeer;
  bool get isListeningOnly => isListening;

  /// 是否至少存在 1 台已通过双向鉴权连通的活跃对端设备。
  bool get hasConnectedPeer => _connectedPeerIds.isNotEmpty;
  bool get isPeerConnected => hasConnectedPeer;

  Set<String> get knownRemoteBlobHashes =>
      Set<String>.unmodifiable(_knownRemoteBlobHashes);
  Stream<InboundLanBlobPacket> get inboundBlobs =>
      _inboundBlobController.stream;
  Stream<Map<String, dynamic>> get inboundPairingAcks =>
      _inboundPairingAckController.stream;
  Stream<LanPeerConnectionEvent> get peerConnectionEvents =>
      _peerConnectionController.stream;

  /// 本地局域网网卡变化或监听端点失效事件流（供 Store/UI 实时撤除旧二维码并触发刷新）。
  Stream<LanNetworkChangedEvent> get networkChangedEvents =>
      _networkChangedController.stream;

  /// 局域网对端入站 `sync_hello` 协商事件流（携带 `knownOpIds`、可选 `stateDigest` 与 `supportsFilteredCheckpoint`）。
  Stream<LanSyncHelloEvent> get syncHelloStream => _syncHelloController.stream;

  /// 非破坏性未验签解绑告警流（`UNVERIFIED_SPACE_UNBOUND` 绝不触发断连 DoS，但会向 Store/UI 明确上报核实）。
  Stream<RemoteUnbindSignal> get unverifiedRemoteUnbindNotices =>
      _unverifiedUnbindController.stream;

  /// 局域网鉴权与时钟偏移诊断流（如 `CLOCK_SKEW`）。
  Stream<LanAuthDiagnosticEvent> get authDiagnosticEvents =>
      _authDiagnosticController.stream;

  void _recordKnownRemoteBlob(String casKey) {
    _knownRemoteBlobHashes.remove(casKey);
    _knownRemoteBlobHashes.add(casKey);
    while (_knownRemoteBlobHashes.length > _maxKnownRemoteBlobs) {
      _knownRemoteBlobHashes.remove(_knownRemoteBlobHashes.first);
    }
  }

  void _putReceivedBlobCache(String key, Uint8List bytes) {
    final existing = _receivedBlobCache.remove(key);
    if (existing != null) {
      _receivedBlobCacheBytes -= existing.length;
    }
    if (bytes.length > _maxReceivedBlobCacheBytes) {
      return;
    }
    while (_receivedBlobCache.isNotEmpty &&
        (_receivedBlobCache.length >= _maxReceivedBlobCacheEntries ||
            _receivedBlobCacheBytes + bytes.length >
                _maxReceivedBlobCacheBytes)) {
      final oldestKey = _receivedBlobCache.keys.first;
      final evicted = _receivedBlobCache.remove(oldestKey);
      if (evicted != null) {
        _receivedBlobCacheBytes -= evicted.length;
      }
    }
    _receivedBlobCache[key] = bytes;
    _receivedBlobCacheBytes += bytes.length;
  }

  Uint8List? _getReceivedBlobCache(String key) {
    final cached = _receivedBlobCache.remove(key);
    if (cached == null) return null;
    _receivedBlobCache[key] = cached;
    return cached;
  }

  void _cancelPeerReconnectTimer(String peerId) {
    final timer = _peerReconnectTimers.remove(peerId);
    timer?.cancel();
  }

  void _cancelAllPeerReconnectTimers() {
    for (final timer in _peerReconnectTimers.values) {
      timer.cancel();
    }
    _peerReconnectTimers.clear();
  }

  void _clearInboundBlobChunkAssemblies() {
    _inboundBlobChunks.clear();
    _inboundBlobChunksTotalBytes = 0;
    _lastBlobChunkActivityAtMsByCacheKey.clear();
  }

  bool _recordConnectedPeer(String? peerId) {
    final clean = peerId?.trim();
    if (clean == null || clean.isEmpty) return false;
    final wasAlreadyConnected = _connectedPeerIds.contains(clean);
    _connectedPeerIds.remove(clean);
    _connectedPeerIds.add(clean);
    _connectedPeerId = clean;
    _peerReconnectAttempts.remove(clean);
    _peerNextConnectAllowedAtMs.remove(clean);
    _cancelPeerReconnectTimer(clean);
    if (!wasAlreadyConnected) {
      _peerSessionEpochs[clean] = (_peerSessionEpochs[clean] ?? 0) + 1;
      _activeReconcileRounds.remove(clean);
      _lastGapRequest.remove(clean);
    }
    if (!wasAlreadyConnected && !_disposed) {
      _peerConnectionController.add(
        LanPeerConnectionEvent(
          peerId: clean,
          connected: true,
          timestampMs: _nowMsProvider(),
        ),
      );
    }
    return !wasAlreadyConnected;
  }

  bool _removeConnectedPeer(String? peerId) {
    final clean = peerId?.trim();
    if (clean == null || clean.isEmpty) return false;
    final removed = _connectedPeerIds.remove(clean);
    if (_connectedPeerId == clean) {
      _connectedPeerId = _connectedPeerIds.isNotEmpty
          ? _connectedPeerIds.last
          : null;
    }
    if (removed) {
      _peerSessionEpochs[clean] = (_peerSessionEpochs[clean] ?? 0) + 1;
      _activeReconcileRounds.remove(clean);
      _lastGapRequest.remove(clean);
      _failRecoverableQueriesForPeer(clean);
      _peerReconnectAttempts.remove(clean);
      _peerNextConnectAllowedAtMs.remove(clean);
      _cancelPeerReconnectTimer(clean);
      if (!_disposed) {
        _peerConnectionController.add(
          LanPeerConnectionEvent(
            peerId: clean,
            connected: false,
            timestampMs: _nowMsProvider(),
          ),
        );
      }
    }
    return removed;
  }

  void _clearAllConnectedPeers() {
    if (_connectedPeerIds.isEmpty) {
      _connectedPeerId = null;
      return;
    }
    final prevPeers = List<String>.of(_connectedPeerIds);
    _connectedPeerIds.clear();
    _connectedPeerId = null;
    _failAllRecoverableQueries();
    if (!_disposed) {
      final now = _nowMsProvider();
      for (final peerId in prevPeers) {
        _peerConnectionController.add(
          LanPeerConnectionEvent(
            peerId: peerId,
            connected: false,
            timestampMs: now,
          ),
        );
      }
    }
  }

  /// 按原生 `connectedPeers` 全量差集同步活跃对端：既补充新增，更彻底清除僵尸 peerId。
  void _reconcileConnectedPeers(List<Object?> rawConnected) {
    final activeIds = <String>{};
    for (final item in rawConnected) {
      final pid = _lanNullableTrimmedString(item);
      if (pid != null && LanAddressGuard.isSafeIdentity(pid)) {
        activeIds.add(pid);
      }
    }
    final staleIds = _connectedPeerIds
        .where((id) => !activeIds.contains(id))
        .toList(growable: false);
    for (final stale in staleIds) {
      _removeConnectedPeer(stale);
    }
    for (final id in activeIds) {
      _recordConnectedPeer(id);
    }
    if (_serverRunning) {
      if (hasConnectedPeer) {
        _connected = true;
        _setState(SyncTransportConnectionState.connected);
      } else {
        _connected = false;
        _setState(SyncTransportConnectionState.connecting);
      }
    } else {
      _connected = false;
      _setState(SyncTransportConnectionState.disconnected);
    }
  }

  void _applyNativeServerStopped({String? reason}) {
    _cancelAllPeerReconnectTimers();
    _serverRunning = false;
    _connected = false;
    _boundPairingToken = null;
    _boundHost = null;
    _boundPort = 0;
    _inFlightPeerConnectIds.clear();
    _clockSkewBlockedPeerIds.clear();
    _peerReconnectAttempts.clear();
    _peerNextConnectAllowedAtMs.clear();
    _clearAllConnectedPeers();
    _completeAllPendingBlobDownloads();
    _failAllRecoverableQueries();
    _clearInboundBlobChunkAssemblies();
    if (reason != null && reason.trim().isNotEmpty) {
      _lastConnectError = reason.trim();
    }
    _setState(SyncTransportConnectionState.disconnected);
    if (!_disposed && !_networkChangedController.isClosed) {
      _networkChangedController.add(
        LanNetworkChangedEvent(
          host: '',
          port: 0,
          candidateHosts: const <String>[],
          gatewayIp: _lastGateway,
          serverRunning: false,
          hasReachableLanIp: false,
          timestampMs: _nowMsProvider(),
          reason: reason?.trim().isNotEmpty == true
              ? reason!.trim()
              : 'lan_server_stopped',
        ),
      );
    }
  }

  void _completeAllPendingBlobDownloads() {
    for (final list in _pendingBlobDownloads.values) {
      for (final waiter in list) {
        if (!waiter.isCompleted) {
          waiter.complete(null);
        }
      }
    }
    _pendingBlobDownloads.clear();
  }

  void _resetSpaceScopedState() {
    _lastGapRequest.clear();
    _rejectionRevision++;
    _rejectedInbound.clear();
    _pendingReconcilePeers.clear();
    _pendingReconcileAll = false;
    _activeReconcileRounds.clear();
    _peerSessionEpochs.clear();
    _reconciledPeersAtRevision.clear();
    _reconciledRevision = -1;
    _inboundTrackingExhausted = false;
    _lastServedOriginal = null;
    _resumeOffsets.clear();
    _retried.clear();
    _resumableBlobUploads.clear();
    _cancelAllPeerReconnectTimers();
    _inboundBuffer.clear();
    _inboundBufferBytes = 0;
    _knownRemoteBlobHashes.clear();
    _receivedBlobCache.clear();
    _receivedBlobCacheBytes = 0;
    _completeAllPendingBlobDownloads();
    _failAllRecoverableQueries();
    _clearInboundBlobChunkAssemblies();
    _connectedPeerIds.clear();
    _connectedPeerId = null;
    _boundPairingToken = null;
    _inFlightPeerConnectIds.clear();
    _clockSkewBlockedPeerIds.clear();
    _peerReconnectAttempts.clear();
    _peerNextConnectAllowedAtMs.clear();
    _seenCoViewSignalIds.clear();
    _lastCoViewUpdatedAtByLeader.clear();
    _coViewClockOffsetBySender.clear();
    _expectedPairingAckGuard = null;
    _lastUnverifiedUnbindSignal = null;
    _hasClockSkewError = false;
    _lastClockSkewServerTsMs = null;
    _localCursorSeq = 0;
    _peers = const <SyncPeerPresence>[];
    if (!_disposed) {
      _peersController.add(_peers);
    }
  }

  bool get _isEventChannelAttached =>
      _eventSubscription != null ||
      (_routerListener != null &&
          _attachedRouter != null &&
          _attachedRouter!.hasActiveSubscription);

  Future<void> _enqueueEventChannelLifecycle(Future<void> Function() op) {
    final prev = _activeEventChannelOp;
    Future<void> run() async {
      if (prev != null) {
        try {
          await prev;
        } catch (_) {}
      }
      await op();
    }

    late final Future<void> current;
    current = run()
        .catchError((Object _) {})
        .whenComplete(() {
          if (identical(_activeEventChannelOp, current)) {
            _activeEventChannelOp = null;
          }
        });
    _activeEventChannelOp = current;
    return current;
  }

  Future<void> _detachNativeEventChannelSafely() {
    final router = _attachedRouter;
    final routerListener = _routerListener;
    _attachedRouter = null;
    _routerListener = null;
    final sub = _eventSubscription;
    _eventSubscription = null;
    return _enqueueEventChannelLifecycle(() async {
      if (router != null && routerListener != null) {
        await router.removeListener(routerListener);
      }
      if (sub != null) {
        await sub.cancel().catchError((Object _) {});
      }
    });
  }

  static int _listenerSequence = 0;
  String? _nativeListenerOwner;

  Future<void> _stopNativeLanServiceWithTimeout(String? listenerOwner) async {
    if (listenerOwner == null) return;
    try {
      await _channel
          .invokeMethod<Object?>('stopLanService', <String, Object?>{
            'listenerOwner': listenerOwner,
          })
          .timeout(stopLanServiceTimeout);
    } on TimeoutException {
      // 超时不挂死断开/解绑收口流程
    } on MissingPluginException {
      // 无插件环境静默收尾
    } on PlatformException {
      // 停止失败不影响状态收敛
    }
  }

  Future<void> _rollbackServerStart() async {
    _cancelAllPeerReconnectTimers();
    _connected = false;
    _clearAllConnectedPeers();
    final listenerOwner = _nativeListenerOwner;
    _nativeListenerOwner = null;
    if (_serverRunning) {
      _serverRunning = false;
      _boundPairingToken = null;
      _boundPort = 0;
    }
    await _detachNativeEventChannelSafely();
    await _stopNativeLanServiceWithTimeout(listenerOwner);
  }

  /// 查询本机真实局域网私网 IP 与已绑定端口（绝不唤醒网络监听）。
  Future<({String host, int port, bool serverRunning})>
  queryLocalLanAddress() async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'getLocalLanAddress',
      );
      _ingestLocalNetworkDiagnosticsFromMap(raw);
      final host = _lanTrimmedString(raw?['host'], fallback: _boundHost ?? '');
      final port = _asInt(raw?['port'], fallback: _boundPort);
      final running = raw != null && raw.containsKey('serverRunning')
          ? _lanBool(raw['serverRunning'], fallback: _serverRunning)
          : (raw != null && raw.containsKey('running')
                ? _lanBool(raw['running'], fallback: _serverRunning)
                : _serverRunning);
      if (host.isNotEmpty && LanAddressGuard.isAllowedLanAddress(host)) {
        _boundHost = host;
      }
      if (port > 0) {
        _boundPort = port;
      }
      return (host: host, port: port, serverRunning: running);
    } on MissingPluginException {
      return (
        host: _boundHost ?? '',
        port: _boundPort,
        serverRunning: _serverRunning,
      );
    } on PlatformException {
      return (
        host: _boundHost ?? '',
        port: _boundPort,
        serverRunning: _serverRunning,
      );
    }
  }

  @override
  SyncTransportKind get kind => SyncTransportKind.lan;

  @override
  String get transportId => 'lan:${_config?.deviceId ?? "unassigned"}';

  @override
  SyncTransportConnectionState get connectionState => _connectionState;

  @override
  bool get isConfigured => _config != null;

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

  @override
  Stream<AuthenticatedCoViewSignal> get authenticatedInboundCoViewSignals =>
      _authenticatedCoViewController.stream;

  void _emitRemoteUnbindSignal({
    required String spaceId,
    int? unboundAtMs,
    bool viaOfflineTombstone = true,
    int statusCode = RemoteUnbindSignal.httpStatusGone,
    String initiatorMemberId = '',
    String initiatorDisplayName = '',
    String reason = RemoteUnbindSignal.errorCodeSpaceUnbound,
    bool verifiedCryptographically = false,
  }) {
    if (_disposed || spaceId.trim().isEmpty) return;
    _remoteUnbindController.add(
      RemoteUnbindSignal(
        spaceId: spaceId.trim(),
        initiatorMemberId: initiatorMemberId,
        initiatorDisplayName: initiatorDisplayName,
        unboundAtMs: unboundAtMs ?? _nowMsProvider(),
        viaOfflineTombstone: viaOfflineTombstone,
        statusCode: statusCode,
        sourceTransport: SyncTransportKind.lan,
        reason: reason,
        verifiedCryptographically: verifiedCryptographically,
      ),
    );
  }

  bool _isUnbindProofVerified(Map<Object?, Object?>? raw) {
    if (raw == null) return false;
    return _lanBool(raw['verifiedCryptographically']) ||
        _lanBool(raw['unbindProofVerified']);
  }

  bool _isUnverifiedSpaceUnboundMap(Map<Object?, Object?>? raw) {
    if (raw == null) return false;
    final code = _lanNullableTrimmedString(raw['errorCode'])?.toUpperCase();
    if (code == 'UNVERIFIED_SPACE_UNBOUND' ||
        _lanBool(raw['unverifiedSpaceUnbound'])) {
      return true;
    }
    if (raw.containsKey('spaceUnbound') &&
        !_lanBool(raw['spaceUnbound']) &&
        (_asInt(raw['statusCode']) == RemoteUnbindSignal.httpStatusGone ||
            code == RemoteUnbindSignal.errorCodeSpaceUnbound)) {
      return true;
    }
    return false;
  }

  bool _isSpaceUnboundMap(Map<Object?, Object?>? raw) {
    if (raw == null) return false;
    if (_isUnverifiedSpaceUnboundMap(raw)) {
      return false;
    }
    if (raw.containsKey('spaceUnbound') && !_lanBool(raw['spaceUnbound'])) {
      return false;
    }
    if (_lanBool(raw['spaceUnbound'])) return true;
    final code = _lanNullableTrimmedString(raw['errorCode'])?.toUpperCase();
    return code == RemoteUnbindSignal.errorCodeSpaceUnbound;
  }

  static bool? _extractNativeRunningFlag(Map<Object?, Object?>? raw) {
    if (raw == null) return null;
    if (raw['running'] is bool) return raw['running'] as bool;
    if (raw['serverRunning'] is bool) return raw['serverRunning'] as bool;
    return null;
  }

  ({bool isClockSkew, int? serverTsMs}) _extractClockSkewInfo({
    PlatformException? exception,
    Map<Object?, Object?>? map,
  }) {
    Map<Object?, Object?>? details = map;
    if (exception != null) {
      final exDetails = exception.details is Map
          ? Map<Object?, Object?>.from(exception.details as Map)
          : null;
      details ??= exDetails;
      final upperCode = exception.code.trim().toUpperCase();
      final upperMsg = (exception.message ?? '').trim().toUpperCase();
      final detailAuth = _lanNullableTrimmedString(
        exDetails?['authError'],
      )?.toUpperCase();
      final detailErr = _lanNullableTrimmedString(
        exDetails?['errorCode'],
      )?.toUpperCase();
      final hit =
          detailAuth == 'CLOCK_SKEW' ||
          detailErr == 'CLOCK_SKEW' ||
          upperCode.contains('CLOCK_SKEW') ||
          upperMsg.contains('CLOCK_SKEW');
      if (hit) {
        final rawServerTs = _asInt(exDetails?['serverTsMs']);
        return (
          isClockSkew: true,
          serverTsMs: rawServerTs > 0 ? rawServerTs : null,
        );
      }
    }
    if (details != null) {
      final authError = _lanNullableTrimmedString(
        details['authError'],
      )?.toUpperCase();
      final errorCode = _lanNullableTrimmedString(
        details['errorCode'],
      )?.toUpperCase();
      final errorMsg = (details['errorMessage'] ?? details['error'] ?? '')
          .toString()
          .toUpperCase();
      if (authError == 'CLOCK_SKEW' ||
          errorCode == 'CLOCK_SKEW' ||
          errorMsg.contains('CLOCK_SKEW')) {
        final rawServerTs = _asInt(details['serverTsMs']);
        return (
          isClockSkew: true,
          serverTsMs: rawServerTs > 0 ? rawServerTs : null,
        );
      }
    }
    return (isClockSkew: false, serverTsMs: null);
  }

  void _recordClockSkewDiagnostic({
    String? host,
    int? port,
    int? serverTsMs,
  }) {
    _hasClockSkewError = true;
    _lastClockSkewServerTsMs = serverTsMs;
    _lastConnectError = kLanClockSkewUserMessage;
    if (_disposed) return;
    final event = LanAuthDiagnosticEvent(
      code: 'CLOCK_SKEW',
      message: kLanClockSkewUserMessage,
      timestampMs: _nowMsProvider(),
      host: host,
      port: port,
      serverTsMs: serverTsMs,
    );
    _authDiagnosticController.add(event);
    onAuthDiagnostic?.call(event);
  }

  void _recordUnverifiedUnbind({
    required String spaceId,
    int? unboundAtMs,
    int statusCode = RemoteUnbindSignal.httpStatusGone,
    String initiatorMemberId = '',
    String initiatorDisplayName = '',
    String reason = 'UNVERIFIED_SPACE_UNBOUND',
    bool viaOfflineTombstone = true,
  }) {
    final cleanSpaceId = spaceId.trim();
    if (_disposed || cleanSpaceId.isEmpty) return;
    final notice = RemoteUnbindSignal(
      spaceId: cleanSpaceId,
      initiatorMemberId: initiatorMemberId.trim(),
      initiatorDisplayName: initiatorDisplayName.trim(),
      unboundAtMs: (unboundAtMs != null && unboundAtMs > 0)
          ? unboundAtMs
          : _nowMsProvider(),
      viaOfflineTombstone: viaOfflineTombstone,
      statusCode: statusCode,
      sourceTransport: SyncTransportKind.lan,
      reason: reason.trim().isNotEmpty
          ? reason.trim()
          : 'UNVERIFIED_SPACE_UNBOUND',
      verifiedCryptographically: false,
    );
    _lastUnverifiedUnbindSignal = notice;
    _lastConnectError =
        '检测到未经验签的解绑响应（UNVERIFIED_SPACE_UNBOUND），可能为伴侣已解绑或网络干扰，请与伴侣核实';
    _unverifiedUnbindController.add(notice);
    final diagEvent = LanAuthDiagnosticEvent(
      code: 'UNVERIFIED_SPACE_UNBOUND',
      message: _lastConnectError!,
      timestampMs: _nowMsProvider(),
    );
    _authDiagnosticController.add(diagEvent);
    onAuthDiagnostic?.call(diagEvent);
  }

  static bool _isSafePairingToken(String? token) {
    if (token == null) return true;
    final trimmed = token.trim();
    if (trimmed.isEmpty) return true;
    return LanAddressGuard.isSafeIdentifier(trimmed);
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
    String? endpointSummary,
  }) {
    if (_disposed || bytes <= 0) return;
    final hostLabel = _boundHost ?? _config?.lanHost ?? 'lan';
    _trafficController.add(
      SyncTransportTrafficEvent(
        transportKind: SyncTransportKind.lan,
        direction: direction,
        category: category,
        bytes: bytes,
        timestampMs: _nowMsProvider(),
        endpointSummary: endpointSummary ?? 'lan://$hostLabel:$_boundPort',
      ),
    );
  }

  @override
  Future<bool> connect(SyncTransportConfig config) async {
    if (_disposed || _disposing) return false;

    if (!LanAddressGuard.isSafeIdentifier(config.spaceId) ||
        !LanAddressGuard.isSafeIdentity(config.memberId) ||
        !LanAddressGuard.isSafeIdentity(config.deviceId)) {
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    final targetHost = config.lanHost?.trim();
    final targetPort = config.lanPort;
    if (targetHost != null && targetHost.isNotEmpty) {
      if (!LanAddressGuard.isAllowedLanAddress(targetHost)) {
        _setState(SyncTransportConnectionState.error);
        return false;
      }
      if (targetPort != null && (targetPort < 1024 || targetPort > 65535)) {
        _setState(SyncTransportConnectionState.error);
        return false;
      }
    }
    if (targetPort != null &&
        config.resolvedLanCandidateHosts.isNotEmpty &&
        (targetPort < 1024 || targetPort > 65535)) {
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    final pairingToken = _lanNullableTrimmedString(
      config.extra['pairingToken'],
    );
    if (!_isSafePairingToken(pairingToken)) {
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    final generation = ++_connectionGeneration;
    bool isCurrent() => generation == _connectionGeneration;
    final previousSpaceId = _config?.spaceId;
    if (previousSpaceId != null && previousSpaceId != config.spaceId) {
      _resetSpaceScopedState();
    }

    var canReuseRunningServer =
        _serverRunning &&
        previousSpaceId == config.spaceId &&
        pairingToken == _boundPairingToken;
    _config = config;
    if (!hasConnectedPeer) {
      _setState(SyncTransportConnectionState.connecting);
    }

    try {
      _lastConnectError = null;
      _hasClockSkewError = false;
      _lastClockSkewServerTsMs = null;
      _clockSkewBlockedPeerIds.clear();
      bool? nativeRunningHint;
      // V11.7 / R1-P0-01：先轻量探测原生通道是否已挂载（只读 0 副作用），避免无插件测试环境触发 EventChannel 的 FlutterError.reportError；
      // 确认插件在线后，严格通过进程级单路由转发器串行挂载原生 EventChannel 再启动服务端与发现，消除多实例互相踩踏 onCancel 竞态。
      if (listenNativeEventChannel && !_isEventChannelAttached) {
        if (eventStreamOverride != null) {
          await _attachNativeEventChannel(generation);
        } else {
          final preflight = await _channel.invokeMapMethod<Object?, Object?>(
            'getLocalLanAddress',
          );
          if (!isCurrent()) return false;
          _ingestLocalNetworkDiagnosticsFromMap(preflight);
          nativeRunningHint = _extractNativeRunningFlag(preflight);
          await _attachNativeEventChannel(generation);
        }
      }

      if (!isCurrent()) return false;

      // R1-P0-04：复用运行中服务端前必须先核实原生真实 running 状态，防止后台杀服后假阳性跳过起服。
      if (canReuseRunningServer) {
        var verifiedRunning = nativeRunningHint;
        if (verifiedRunning == null) {
          try {
            final statusRaw = await _channel.invokeMapMethod<Object?, Object?>(
              'listDiscoveredPeers',
            );
            if (!isCurrent()) return false;
            _ingestLocalNetworkDiagnosticsFromMap(statusRaw);
            verifiedRunning = _extractNativeRunningFlag(statusRaw);
          } on MissingPluginException {
            verifiedRunning = false;
          } on PlatformException {
            verifiedRunning = false;
          }
        }
        if (!isCurrent()) return false;
        if (verifiedRunning == false) {
          _applyNativeServerStopped();
          canReuseRunningServer = false;
        }
      }

      final spaceIdHash = SyncCryptoHelper.lanSpaceIdHash(config.spaceId);
      if (!canReuseRunningServer) {
        final preferredLocalPort = _asInt(config.extra['localLanPort']);
        final safePreferredPort =
            (preferredLocalPort >= 1024 && preferredLocalPort <= 65535)
            ? preferredLocalPort
            : 0;
        final listenerOwner =
            '${DateTime.now().microsecondsSinceEpoch}_${++_listenerSequence}';
        final serverRaw = await _channel.invokeMapMethod<Object?, Object?>(
          'startLanDiscoveryAndServer',
          <String, Object?>{
            'spaceId': config.spaceId,
            'spaceIdHash': spaceIdHash,
            'memberId': config.memberId,
            'deviceId': config.deviceId,
            'deviceName': config.deviceName,
            'serviceType': serviceType,
            'preferredPort': safePreferredPort,
            'advertiseNsd': true,
            'listenerOwner': listenerOwner,
            'pairingToken': ?pairingToken,
          },
        );
        final started = _lanBool(serverRaw?['ok'], fallback: serverRaw != null);
        if (!isCurrent()) {
          // The native start may still finish after this transport is closed.
          if (started) await _stopNativeLanServiceWithTimeout(listenerOwner);
          return false;
        }
        if (!started) {
          _connected = false;
          _serverRunning = false;
          _boundPairingToken = null;
          _lastConnectError =
              _lanNullableTrimmedString(serverRaw?['errorMessage']) ??
              '局域网监听启动失败';
          _setState(SyncTransportConnectionState.error);
          return false;
        }
        final prevServerRunning = _serverRunning;
        final prevBoundHost = _boundHost ?? '';
        final prevBoundPort = _boundPort;
        final prevCandidateKey = _candidateHosts.join(',');
        final hadPreviousEndpoint =
            prevServerRunning ||
            prevBoundHost.isNotEmpty ||
            prevBoundPort > 0 ||
            prevCandidateKey.isNotEmpty;
        _nativeListenerOwner = listenerOwner;
        _boundPort = _asInt(serverRaw?['port'], fallback: 0);
        _serverRunning = true;
        _boundPairingToken = pairingToken;
        _ingestLocalNetworkDiagnosticsFromMap(
          serverRaw,
          authoritativeSnapshot: serverRaw != null &&
              (serverRaw.containsKey('hasReachableLanIp') ||
                  serverRaw.containsKey('allLanIps') ||
                  serverRaw.containsKey('candidateHosts')),
        );
        final bool explicitUnreachable =
            serverRaw?['hasReachableLanIp'] is bool &&
            serverRaw?['hasReachableLanIp'] == false;
        final rawBoundHost =
            _lanNullableTrimmedString(serverRaw?['host']) ??
            _lanNullableTrimmedString(serverRaw?['boundHost']);
        if (explicitUnreachable) {
          _boundHost = null;
        } else if (rawBoundHost != null &&
            LanAddressGuard.isAllowedLanAddress(rawBoundHost)) {
          _boundHost = rawBoundHost;
        } else if (serverRaw != null &&
            (serverRaw.containsKey('host') ||
                serverRaw.containsKey('boundHost') ||
                serverRaw.containsKey('allLanIps') ||
                serverRaw.containsKey('candidateHosts'))) {
          _boundHost = _candidateHosts.isNotEmpty ? _candidateHosts.first : null;
        }
        final nextBoundHost = _boundHost ?? '';
        final nextCandidateKey = _candidateHosts.join(',');
        final bool endpointFingerprintChanged =
            hadPreviousEndpoint &&
            (prevBoundHost != nextBoundHost ||
                prevBoundPort != _boundPort ||
                prevCandidateKey != nextCandidateKey);
        final bool nativeReportedNetworkChange = _lanBool(
          serverRaw?['networkChanged'],
        );
        if ((endpointFingerprintChanged || nativeReportedNetworkChange) &&
            !_disposed &&
            !_disposing &&
            !_networkChangedController.isClosed) {
          _networkChangedController.add(
            LanNetworkChangedEvent(
              host: nextBoundHost,
              port: _boundPort,
              candidateHosts: _candidateHosts,
              gatewayIp: _lastGateway,
              serverRunning: _serverRunning,
              hasReachableLanIp:
                  !explicitUnreachable &&
                  (nextBoundHost.isNotEmpty || _candidateHosts.isNotEmpty),
              timestampMs: _nowMsProvider(),
              reason:
                  _lanNullableTrimmedString(serverRaw?['networkChangeReason']) ??
                  'lan_hot_start_endpoint_changed',
            ),
          );
        }
      }

      var sawClockSkew = false;
      if (targetPort != null && targetPort >= 1024) {
        final hostsToTry = <String>[];
        void addCandidateHost(String? rawHost) {
          final clean = rawHost?.trim();
          if (clean == null || clean.isEmpty) return;
          if (!LanAddressGuard.isAllowedLanAddress(clean)) return;
          if (clean == _boundHost && targetPort == _boundPort) return;
          if (!hostsToTry.contains(clean)) {
            hostsToTry.add(clean);
          }
        }

        final configuredHosts = config.resolvedLanCandidateHosts;
        final hadConfiguredCandidates = configuredHosts.isNotEmpty;
        for (final host in configuredHosts) {
          addCandidateHost(host);
        }
        // R2-P2-NET-03：非模拟器 NAT 场景且用户/历史配置了直连目标与端口时，
        // 即使历史 lanHost 恰好撞上本机 IP 被过滤导致 hostsToTry 为空，仍允许追加热点默认网关（如 192.168.43.1）兜底。
        if (hadConfiguredCandidates &&
            !_isLikelyEmulatorNat &&
            _lastGateway != null &&
            _lastGateway != _boundHost &&
            !_localLanIps.contains(_lastGateway)) {
          addCandidateHost(_lastGateway);
        }

        for (final candidateHost in hostsToTry) {
          Map<Object?, Object?>? peerRaw;
          try {
            peerRaw = await _channel.invokeMapMethod<Object?, Object?>(
              'connectLanPeer',
              <String, Object?>{
                'spaceId': config.spaceId,
                'spaceIdHash': spaceIdHash,
                'localDeviceId': config.deviceId,
                'host': candidateHost,
                'port': targetPort,
                'pairingToken': ?pairingToken,
              },
            );
          } on PlatformException catch (e) {
            if (!isCurrent()) return false;
            final detailsMap = e.details is Map
                ? Map<Object?, Object?>.from(e.details as Map)
                : null;
            final upperCode = e.code.trim().toUpperCase();
            final isUnverifiedUnbound =
                upperCode == 'UNVERIFIED_SPACE_UNBOUND' ||
                _isUnverifiedSpaceUnboundMap(detailsMap);
            if (isUnverifiedUnbound) {
              _recordUnverifiedUnbind(
                spaceId: config.spaceId,
                unboundAtMs: _asInt(
                  detailsMap?['detectedAtMs'],
                  fallback: _nowMsProvider(),
                ),
                statusCode: _asInt(
                  detailsMap?['statusCode'],
                  fallback: RemoteUnbindSignal.httpStatusGone,
                ),
              );
              peerRaw = null;
              continue;
            }
            final isUnboundException =
                upperCode == RemoteUnbindSignal.errorCodeSpaceUnbound ||
                _isSpaceUnboundMap(detailsMap);
            if (isUnboundException) {
              await _rollbackServerStart();
              if (!isCurrent()) return false;
              _emitRemoteUnbindSignal(
                spaceId: config.spaceId,
                unboundAtMs: _asInt(
                  detailsMap?['detectedAtMs'],
                  fallback: _nowMsProvider(),
                ),
                viaOfflineTombstone: true,
                statusCode: _asInt(
                  detailsMap?['statusCode'],
                  fallback: RemoteUnbindSignal.httpStatusGone,
                ),
                verifiedCryptographically: _isUnbindProofVerified(detailsMap),
              );
              _setState(SyncTransportConnectionState.disconnected);
              return false;
            }
            final skew = _extractClockSkewInfo(
              exception: e,
              map: detailsMap,
            );
            if (skew.isClockSkew) {
              sawClockSkew = true;
              _recordClockSkewDiagnostic(
                host: candidateHost,
                port: targetPort,
                serverTsMs: skew.serverTsMs,
              );
              peerRaw = null;
              continue;
            }
            // V11.7 关键止血：非 410 的直连旧端口失败绝不调用 _rollbackServerStart() 杀掉本机监听，
            // 保持本机 ServerSocket 与 NSD+UDP 发现引擎存活等待伴侣互连。
            if (!sawClockSkew) {
              _lastConnectError = e.message?.trim().isNotEmpty == true
                  ? e.message!.trim()
                  : e.code;
            }
            peerRaw = null;
          }
          if (!isCurrent()) return false;
          if (peerRaw != null) {
            if (_isUnverifiedSpaceUnboundMap(peerRaw)) {
              _recordUnverifiedUnbind(
                spaceId: config.spaceId,
                unboundAtMs: _asInt(
                  peerRaw['detectedAtMs'],
                  fallback: _nowMsProvider(),
                ),
                statusCode: _asInt(
                  peerRaw['statusCode'],
                  fallback: RemoteUnbindSignal.httpStatusGone,
                ),
              );
              continue;
            }
            if (_isSpaceUnboundMap(peerRaw)) {
              await _rollbackServerStart();
              if (!isCurrent()) return false;
              _emitRemoteUnbindSignal(
                spaceId: config.spaceId,
                unboundAtMs: _asInt(
                  peerRaw['detectedAtMs'],
                  fallback: _nowMsProvider(),
                ),
                viaOfflineTombstone: true,
                statusCode: _asInt(
                  peerRaw['statusCode'],
                  fallback: RemoteUnbindSignal.httpStatusGone,
                ),
                verifiedCryptographically: _isUnbindProofVerified(peerRaw),
              );
              _setState(SyncTransportConnectionState.disconnected);
              return false;
            }
            final skew = _extractClockSkewInfo(map: peerRaw);
            if (skew.isClockSkew) {
              sawClockSkew = true;
              _recordClockSkewDiagnostic(
                host: candidateHost,
                port: targetPort,
                serverTsMs: skew.serverTsMs,
              );
              continue;
            }
            final peerOk = _lanBool(peerRaw['ok'], fallback: true);
            if (!peerOk) {
              if (!sawClockSkew) {
                _lastConnectError =
                    _lanNullableTrimmedString(peerRaw['errorMessage']) ??
                    _lanNullableTrimmedString(peerRaw['errorCode']) ??
                    '上次地址 $candidateHost:$targetPort 暂不可达，已保持本机监听等待发现';
              }
            } else {
              final resolvedPeerId =
                  _lanNullableTrimmedString(peerRaw['peerId']) ??
                  'lan_${candidateHost}_$targetPort';
              _recordConnectedPeer(resolvedPeerId);
              _hasClockSkewError = false;
              _lastConnectError = null;
              final handshakeSent = _asInt(peerRaw['bytesSent']);
              final handshakeRecv = _asInt(peerRaw['bytesReceived']);
              if (handshakeSent > 0) {
                _emitTraffic(
                  direction: TrafficDirection.upload,
                  category: TrafficCategory.handshake,
                  bytes: handshakeSent,
                  endpointSummary: 'lan://$candidateHost:$targetPort',
                );
              }
              if (handshakeRecv > 0) {
                _emitTraffic(
                  direction: TrafficDirection.download,
                  category: TrafficCategory.handshake,
                  bytes: handshakeRecv,
                  endpointSummary: 'lan://$candidateHost:$targetPort',
                );
              }
              break;
            }
          }
        }
      }

      // 启动完成后主动拉取一次 listDiscoveredPeers，对齐原生已发现/已连通对端快照。
      await refreshDiscoveredPeers(triggerRescan: false);
      if (!isCurrent()) return false;
      if (!_serverRunning) {
        _connected = false;
        _setState(SyncTransportConnectionState.disconnected);
        return false;
      }

      // 严格拆分 serverRunning 与 hasConnectedPeer：仅当真实连上对端时才置 connected，
      // 0 对端仅起监听保持 connecting 待连线态，彻底杜绝假连通；命中时钟偏移时保持 error 提醒用户校准时间。
      if (hasConnectedPeer) {
        _connected = true;
        _hasClockSkewError = false;
        _setState(SyncTransportConnectionState.connected);
      } else if (sawClockSkew) {
        _connected = false;
        _lastConnectError = kLanClockSkewUserMessage;
        _setState(SyncTransportConnectionState.error);
      } else {
        _connected = false;
        _setState(SyncTransportConnectionState.connecting);
      }
      return true;
    } on MissingPluginException {
      if (!isCurrent()) return false;
      await _rollbackServerStart();
      if (!isCurrent()) return false;
      _setState(SyncTransportConnectionState.disconnected);
      return false;
    } on PlatformException catch (e) {
      if (!isCurrent()) return false;
      final skew = _extractClockSkewInfo(exception: e);
      if (skew.isClockSkew) {
        _recordClockSkewDiagnostic(serverTsMs: skew.serverTsMs);
      } else {
        _lastConnectError = e.message?.trim().isNotEmpty == true
            ? e.message!.trim()
            : e.code;
      }
      await _rollbackServerStart();
      if (!isCurrent()) return false;
      _setState(SyncTransportConnectionState.error);
      return false;
    }
  }

  /// 主动同步一次原生已发现设备列表；当 `triggerRescan == true` 时同时触发一轮 UDP 广播 + 热点网关探测与 NSD 刷新。
  Future<List<SyncPeerPresence>> refreshDiscoveredPeers({
    bool triggerRescan = true,
  }) async {
    if (_disposed || !_serverRunning) return _peers;
    final generation = _connectionGeneration;
    if (triggerRescan) {
      _clockSkewBlockedPeerIds.clear();
    }
    Map<Object?, Object?>? raw;
    if (triggerRescan) {
      try {
        raw = await _channel.invokeMapMethod<Object?, Object?>(
          'rescanLanPeers',
        );
      } on MissingPluginException {
        raw = null;
      } on PlatformException {
        raw = null;
      }
    }
    if (generation != _connectionGeneration) return _peers;
    if (raw == null) {
      try {
        raw = await _channel.invokeMapMethod<Object?, Object?>(
          'listDiscoveredPeers',
        );
      } on MissingPluginException {
        return _peers;
      } on PlatformException {
        return _peers;
      }
    }
    if (raw == null || _disposed || generation != _connectionGeneration) {
      return _peers;
    }
    _ingestLocalNetworkDiagnosticsFromMap(raw);
    final nativeRunning = _extractNativeRunningFlag(raw);
    if (nativeRunning == false) {
      _applyNativeServerStopped(reason: '局域网服务已停止，请重新连接');
      _peers = const <SyncPeerPresence>[];
      if (!_disposed) {
        _peersController.add(_peers);
      }
      return _peers;
    }
    final localHost =
        _lanNullableTrimmedString(raw['localHost']) ??
        _lanNullableTrimmedString(raw['boundHost']);
    if (localHost != null && LanAddressGuard.isAllowedLanAddress(localHost)) {
      _boundHost = localHost;
    }
    final localPort = _asInt(raw['localPort'], fallback: _asInt(raw['port']));
    if (localPort >= 1024 && localPort <= 65535) {
      _boundPort = localPort;
    }
    final rawConnected = raw['connectedPeers'];
    if (rawConnected is List) {
      _reconcileConnectedPeers(rawConnected);
    }
    final rawPeers = raw['peers'] ?? raw['discoveredPeers'];
    if (rawPeers is List) {
      _updateDiscoveredPeers(rawPeers);
    }
    return _peers;
  }

  void _ingestLocalNetworkDiagnosticsFromMap(
    Map<Object?, Object?>? raw, {
    bool authoritativeSnapshot = false,
  }) {
    if (raw == null) return;
    final hasGatewayKey =
        raw.containsKey('gatewayIp') || raw.containsKey('gateway');
    final gw =
        _lanNullableTrimmedString(raw['gatewayIp']) ??
        _lanNullableTrimmedString(raw['gateway']);
    if (gw != null && LanAddressGuard.isAllowedLanAddress(gw)) {
      _lastGateway = gw;
    } else if (hasGatewayKey || authoritativeSnapshot) {
      _lastGateway = null;
    }

    final mergedCandidates = <String>[];
    void addSafeIp(String? rawIp) {
      final ip = rawIp?.trim();
      if (ip != null &&
          ip.isNotEmpty &&
          LanAddressGuard.isAllowedLanAddress(ip) &&
          !mergedCandidates.contains(ip)) {
        mergedCandidates.add(ip);
      }
    }

    final bool explicitUnreachable =
        raw['hasReachableLanIp'] is bool && raw['hasReachableLanIp'] == false;
    final hasCandidateHosts = raw['candidateHosts'] is List;
    if (hasCandidateHosts && !explicitUnreachable) {
      for (final item in raw['candidateHosts'] as List) {
        addSafeIp(_lanNullableTrimmedString(item));
      }
    }

    final rawIps = raw['allLanIps'];
    if (rawIps is List) {
      final ips = <String>[];
      if (!explicitUnreachable) {
        for (final item in rawIps) {
          final ip = _lanNullableTrimmedString(item);
          if (ip != null &&
              LanAddressGuard.isAllowedLanAddress(ip) &&
              !ips.contains(ip)) {
            ips.add(ip);
            addSafeIp(ip);
          }
        }
      }
      _localLanIps = List<String>.unmodifiable(ips);
    }

    final bool hasHostKey =
        raw.containsKey('host') ||
        raw.containsKey('boundHost') ||
        raw.containsKey('localHost');
    if (explicitUnreachable) {
      _candidateHosts = const <String>[];
      _localLanIps = const <String>[];
    } else if (hasCandidateHosts ||
        rawIps is List ||
        authoritativeSnapshot) {
      addSafeIp(_lanNullableTrimmedString(raw['host']));
      addSafeIp(_lanNullableTrimmedString(raw['boundHost']));
      addSafeIp(_lanNullableTrimmedString(raw['localHost']));
      _candidateHosts = List<String>.unmodifiable(mergedCandidates);
      if (rawIps is! List) {
        _localLanIps = _candidateHosts;
      }
    } else if (hasHostKey) {
      final singleHost =
          _lanNullableTrimmedString(raw['host']) ??
          _lanNullableTrimmedString(raw['boundHost']) ??
          _lanNullableTrimmedString(raw['localHost']);
      if (singleHost != null &&
          LanAddressGuard.isAllowedLanAddress(singleHost) &&
          !_candidateHosts.contains(singleHost)) {
        _candidateHosts = List<String>.unmodifiable(<String>[
          singleHost,
          ..._candidateHosts,
        ]);
      }
    }

    if (raw['isLikelyEmulatorNat'] is bool) {
      _isLikelyEmulatorNat = raw['isLikelyEmulatorNat'] as bool;
    }
  }

  Future<void> _attachNativeEventChannel(int generation) {
    return _enqueueEventChannelLifecycle(() async {
      if (_disposed || _disposing || generation != _connectionGeneration) {
        return;
      }
      final overrideStream = eventStreamOverride;
      if (overrideStream != null) {
        final prevSub = _eventSubscription;
        _eventSubscription = null;
        if (prevSub != null) {
          await prevSub.cancel().catchError((Object _) {});
        }
        if (_disposed || _disposing || generation != _connectionGeneration) {
          return;
        }
        _eventSubscription = overrideStream.listen(
          (Object? event) {
            if (_disposed || _disposing) return;
            if (event is Map) {
              handleNativeEvent(<String, Object?>{
                for (final entry in event.entries)
                  entry.key.toString(): entry.value,
              });
            }
          },
          onError: (_) {
            // 流断开时不崩溃，交由状态检查恢复
          },
        );
        return;
      }

      if (_routerListener != null && _attachedRouter != null) {
        if (!_attachedRouter!.hasActiveSubscription) {
          await _attachedRouter!.ensureSubscribed(
            _eventChannel,
            resetReattachAttempts: true,
          );
        } else {
          _attachedRouter!.resetReattachAttempts();
        }
        return;
      }
      final router = _NativeLanEventRouter.instanceFor(_eventChannel);
      void onEvent(Map<String, Object?> normalized) {
        if (_disposed || _disposing) return;
        handleNativeEvent(normalized);
      }

      _attachedRouter = router;
      _routerListener = onEvent;
      await router.addListener(_eventChannel, onEvent);
      // 二次校验：若订阅挂接期间触发了 disconnect / dispose / 换代，立即摘除监听杜绝泄漏。
      if (_disposed || _disposing || generation != _connectionGeneration) {
        if (identical(_attachedRouter, router) &&
            identical(_routerListener, onEvent)) {
          _attachedRouter = null;
          _routerListener = null;
        }
        await router.removeListener(onEvent);
      }
    });
  }

  /// 主动连接由 NSD/火漆二维码发现的局域网伴侣设备（带严格私网 IP 白名单校验、多候选 IP 回退与 `CLOCK_SKEW` 显式透传）。
  Future<bool> connectToPeer({
    required String host,
    required int port,
    List<String> candidateHosts = const <String>[],
    String? peerIdHint,
    String? pairingToken,
  }) async {
    if (_disposed || (!_connected && !_serverRunning) || _config == null) {
      return false;
    }
    if (port < 1024 || port > 65535) return false;
    if (peerIdHint != null && !LanAddressGuard.isSafeIdentity(peerIdHint)) {
      return false;
    }
    final hostsToTry = LanAddressGuard.rankCandidateHosts(
      <String>[host, ...candidateHosts],
      localLanIps: _localLanIps,
    );
    if (hostsToTry.isEmpty) return false;

    final effectivePairingToken =
        _lanNullableTrimmedString(pairingToken) ??
        _lanNullableTrimmedString(_config!.extra['pairingToken']);
    if (!_isSafePairingToken(effectivePairingToken)) {
      return false;
    }

    final activeSpaceId = _config!.spaceId;
    final activeDeviceId = _config!.deviceId;
    final spaceIdHash = SyncCryptoHelper.lanSpaceIdHash(activeSpaceId);
    LanClockSkewException? pendingClockSkew;
    var settled = false;

    Future<({bool connected, bool terminalAbort})> attemptSingleHost(
      String targetHost,
    ) async {
      try {
        final peerRaw = await _channel.invokeMapMethod<Object?, Object?>(
          'connectLanPeer',
          <String, Object?>{
            'spaceId': activeSpaceId,
            'spaceIdHash': spaceIdHash,
            'localDeviceId': activeDeviceId,
            'host': targetHost,
            'port': port,
            'peerIdHint': ?peerIdHint,
            'pairingToken': ?effectivePairingToken,
          },
        );
        if (settled || _disposed) {
          return (connected: false, terminalAbort: false);
        }
        if (_isUnverifiedSpaceUnboundMap(peerRaw)) {
          _recordUnverifiedUnbind(
            spaceId: activeSpaceId,
            unboundAtMs: _asInt(
              peerRaw?['detectedAtMs'],
              fallback: _nowMsProvider(),
            ),
            statusCode: _asInt(
              peerRaw?['statusCode'],
              fallback: RemoteUnbindSignal.httpStatusGone,
            ),
          );
          return (connected: false, terminalAbort: false);
        }
        if (_isSpaceUnboundMap(peerRaw)) {
          _emitRemoteUnbindSignal(
            spaceId: activeSpaceId,
            unboundAtMs: _asInt(
              peerRaw?['detectedAtMs'],
              fallback: _nowMsProvider(),
            ),
            viaOfflineTombstone: true,
            statusCode: _asInt(
              peerRaw?['statusCode'],
              fallback: RemoteUnbindSignal.httpStatusGone,
            ),
            verifiedCryptographically: _isUnbindProofVerified(peerRaw),
          );
          return (connected: false, terminalAbort: true);
        }
        final skew = _extractClockSkewInfo(map: peerRaw);
        if (skew.isClockSkew) {
          _recordClockSkewDiagnostic(
            host: targetHost,
            port: port,
            serverTsMs: skew.serverTsMs,
          );
          pendingClockSkew = LanClockSkewException(
            host: targetHost,
            port: port,
            serverTsMs: skew.serverTsMs,
            localTsMs: _nowMsProvider(),
          );
          return (connected: false, terminalAbort: false);
        }
        final ok = _lanBool(peerRaw?['ok']);
        if (ok) {
          final resolvedPeerId =
              _lanNullableTrimmedString(peerRaw?['peerId']) ??
              peerIdHint ??
              'lan_${targetHost}_$port';
          _connected = true;
          _hasClockSkewError = false;
          _lastConnectError = null;
          _setState(SyncTransportConnectionState.connected);
          _recordConnectedPeer(resolvedPeerId);
          final sent = _asInt(peerRaw?['bytesSent']);
          final recv = _asInt(peerRaw?['bytesReceived']);
          if (sent > 0) {
            _emitTraffic(
              direction: TrafficDirection.upload,
              category: TrafficCategory.handshake,
              bytes: sent,
              endpointSummary: 'lan://$targetHost:$port',
            );
          }
          if (recv > 0) {
            _emitTraffic(
              direction: TrafficDirection.download,
              category: TrafficCategory.handshake,
              bytes: recv,
              endpointSummary: 'lan://$targetHost:$port',
            );
          }
          return (connected: true, terminalAbort: false);
        }
        _lastConnectError =
            _lanNullableTrimmedString(peerRaw?['errorMessage']) ??
            _lanNullableTrimmedString(peerRaw?['errorCode']) ??
            '连接 $targetHost:$port 失败';
        return (connected: false, terminalAbort: false);
      } on MissingPluginException {
        return (connected: false, terminalAbort: true);
      } on PlatformException catch (e) {
        if (settled || _disposed) {
          return (connected: false, terminalAbort: false);
        }
        final detailsMap = e.details is Map
            ? Map<Object?, Object?>.from(e.details as Map)
            : null;
        final upperCode = e.code.trim().toUpperCase();
        if (upperCode == 'UNVERIFIED_SPACE_UNBOUND' ||
            _isUnverifiedSpaceUnboundMap(detailsMap)) {
          _recordUnverifiedUnbind(
            spaceId: activeSpaceId,
            unboundAtMs: _asInt(
              detailsMap?['detectedAtMs'],
              fallback: _nowMsProvider(),
            ),
            statusCode: _asInt(
              detailsMap?['statusCode'],
              fallback: RemoteUnbindSignal.httpStatusGone,
            ),
          );
          return (connected: false, terminalAbort: false);
        }
        if (upperCode == RemoteUnbindSignal.errorCodeSpaceUnbound ||
            _isSpaceUnboundMap(detailsMap)) {
          _emitRemoteUnbindSignal(
            spaceId: activeSpaceId,
            unboundAtMs: _asInt(
              detailsMap?['detectedAtMs'],
              fallback: _nowMsProvider(),
            ),
            viaOfflineTombstone: true,
            statusCode: _asInt(
              detailsMap?['statusCode'],
              fallback: RemoteUnbindSignal.httpStatusGone,
            ),
            verifiedCryptographically: _isUnbindProofVerified(detailsMap),
          );
          return (connected: false, terminalAbort: true);
        }
        final skew = _extractClockSkewInfo(exception: e, map: detailsMap);
        if (skew.isClockSkew) {
          _recordClockSkewDiagnostic(
            host: targetHost,
            port: port,
            serverTsMs: skew.serverTsMs,
          );
          pendingClockSkew = LanClockSkewException(
            host: targetHost,
            port: port,
            serverTsMs: skew.serverTsMs,
            localTsMs: _nowMsProvider(),
          );
          return (connected: false, terminalAbort: false);
        }
        _lastConnectError = e.message?.trim().isNotEmpty == true
            ? e.message!.trim()
            : e.code;
        return (connected: false, terminalAbort: false);
      }
    }

    if (hostsToTry.length == 1) {
      final single = await attemptSingleHost(hostsToTry.first);
      if (single.connected) return true;
      if (single.terminalAbort) return false;
      if (pendingClockSkew != null) throw pendingClockSkew!;
      return false;
    }

    // B-07 Happy-Eyeballs 阶梯并发竞速：首候选立即发起，若超过 candidateRaceStaggerDelay 未响应则并发拉起下一候选，
    // 任一候选握手成功立即返回，杜绝失效网卡 5s TCP 超时拖死局域网秒连。
    final raceCompleter = Completer<bool>();
    final staggerTimers = <Timer>[];
    var pendingCount = hostsToTry.length;

    void cancelPendingTimers() {
      for (final t in staggerTimers) {
        t.cancel();
      }
      staggerTimers.clear();
    }

    void launchCandidate(String targetHost) {
      if (settled || _disposed) {
        pendingCount -= 1;
        if (pendingCount <= 0 && !raceCompleter.isCompleted) {
          raceCompleter.complete(false);
        }
        return;
      }
      unawaited(
        attemptSingleHost(targetHost).then((outcome) {
          pendingCount -= 1;
          if (settled) return;
          if (outcome.connected) {
            settled = true;
            cancelPendingTimers();
            if (!raceCompleter.isCompleted) {
              raceCompleter.complete(true);
            }
            return;
          }
          if (outcome.terminalAbort) {
            settled = true;
            cancelPendingTimers();
            if (!raceCompleter.isCompleted) {
              raceCompleter.complete(false);
            }
            return;
          }
          if (pendingCount <= 0 && !raceCompleter.isCompleted) {
            settled = true;
            cancelPendingTimers();
            if (pendingClockSkew != null) {
              raceCompleter.completeError(pendingClockSkew!);
            } else {
              raceCompleter.complete(false);
            }
          }
        }),
      );
    }

    launchCandidate(hostsToTry.first);
    for (var i = 1; i < hostsToTry.length; i++) {
      final candidate = hostsToTry[i];
      final delay = candidateRaceStaggerDelay * i;
      if (delay <= Duration.zero) {
        launchCandidate(candidate);
      } else {
        staggerTimers.add(
          Timer(delay, () {
            if (settled || _disposed) {
              pendingCount -= 1;
              if (pendingCount <= 0 && !raceCompleter.isCompleted) {
                raceCompleter.complete(false);
              }
              return;
            }
            launchCandidate(candidate);
          }),
        );
      }
    }

    return raceCompleter.future;
  }

  /// 向局域网已连上的伴侣发送 `sync_hello` 互拉与能力协商帧
  /// （仅携带本地已合入的 opId 集合、可选状态摘要与能力声明，零明文业务数据）。
  Future<bool> sendSyncHello({
    required Set<String> knownOpIds,
    String? targetPeerId,
    String? stateDigest,
    bool supportsFilteredCheckpoint = true,
    String? reconcileId,
  }) async {
    if (_disposed || !_serverRunning || !hasConnectedPeer || _config == null) {
      return false;
    }
    final safeOpIds = <String>[];
    for (final rawId in knownOpIds) {
      final clean = rawId.trim();
      if (clean.isEmpty || LanAddressGuard.containsVaultOrTraversal(clean)) {
        continue;
      }
      safeOpIds.add(clean);
      if (safeOpIds.length >= 2048) break;
    }
    final safeStateDigest = LanAddressGuard.sanitizeStateDigest(stateDigest);
    final rawReconcileId = reconcileId?.trim();
    final safeReconcileId =
        (rawReconcileId != null &&
            rawReconcileId.isNotEmpty &&
            rawReconcileId.length <= 96 &&
            !LanAddressGuard.containsVaultOrTraversal(rawReconcileId))
        ? rawReconcileId
        : null;
    final frameBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'protocolVersion': kCoupleSyncProtocolVersion,
          'frameKind': 'sync_hello',
          'spaceId': _config!.spaceId,
          'senderDeviceId': _config!.deviceId,
          'knownOpIds': safeOpIds,
          'stateDigest': ?safeStateDigest,
          'supportsFilteredCheckpoint': supportsFilteredCheckpoint,
          'reconcileId': ?safeReconcileId,
        }),
      ),
    );
    final effectivePeerId =
        (targetPeerId != null && targetPeerId.trim().isNotEmpty)
        ? targetPeerId.trim()
        : _singleConnectedPeerIdOrNull;
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'sendLanFrame',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'peerId': ?effectivePeerId,
          'frameKind': 'sync_hello',
          'payloadBytes': frameBytes,
        },
      );
      final ok = _lanBool(raw?['ok']);
      if (ok) {
        _emitTraffic(
          direction: TrafficDirection.upload,
          category: TrafficCategory.handshake,
          bytes: _asInt(raw?['bytesSent'], fallback: frameBytes.length),
        );
      }
      return ok;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 生成 10 分钟有效期的局域网火漆扫码配对 JSON（桥接原生 `buildPairingQrPayload`，携带可选 `candidateHosts`）。
  Future<String?> buildPairingQrPayload({
    required String ephemeralPubKeyBase64,
    required String pairingToken,
  }) async {
    if (_disposed || (!_connected && !_serverRunning) || _config == null) {
      return null;
    }
    if (ephemeralPubKeyBase64.trim().isEmpty || pairingToken.trim().isEmpty) {
      return null;
    }
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'buildPairingQrPayload',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'deviceName': _config!.deviceName,
          'ephemeralPubKeyBase64': ephemeralPubKeyBase64.trim(),
          'pairingToken': pairingToken.trim(),
          if (_candidateHosts.isNotEmpty) 'candidateHosts': _candidateHosts,
        },
      );
      _ingestLocalNetworkDiagnosticsFromMap(raw);
      final qrJson = _lanNullableTrimmedString(raw?['qrJson']);
      return qrJson;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> disconnect() async {
    final generation = ++_connectionGeneration;
    final listenerOwner = _nativeListenerOwner;
    _nativeListenerOwner = null;
    _cancelAllPeerReconnectTimers();
    _connected = false;
    _serverRunning = false;
    _boundPairingToken = null;
    _boundHost = null;
    _boundPort = 0;
    _inFlightPeerConnectIds.clear();
    _clockSkewBlockedPeerIds.clear();
    _peerReconnectAttempts.clear();
    _peerNextConnectAllowedAtMs.clear();
    _lastServedOriginal = null;
    _resumeOffsets.clear();
    _retried.clear();
    _resumableBlobUploads.clear();
    _clearAllConnectedPeers();
    _completeAllPendingBlobDownloads();
    _failAllRecoverableQueries();
    _clearInboundBlobChunkAssemblies();
    await _detachNativeEventChannelSafely();
    await _stopNativeLanServiceWithTimeout(listenerOwner);
    if (generation == _connectionGeneration) {
      _setState(SyncTransportConnectionState.disconnected);
    }
  }

  @override
  Future<SyncPushResult> pushEnvelopes(
    List<SyncEnvelopeV1> envelopes, {
    String? targetPeerId,
  }) async {
    if (_disposed || (!_connected && !_serverRunning) || _config == null) {
      return SyncPushResult.failure(
        errorCode: 'not_connected',
        errorMessage: '局域网实时通道尚未连接',
      );
    }
    final target = targetPeerId?.trim();
    // A directed history response must never fall back to another peer.
    if (target != null && !_connectedPeerIds.contains(target)) {
      return SyncPushResult.failure(errorCode: 'lan_target_disconnected');
    }
    if (listenNativeEventChannel && !hasConnectedPeer) {
      return SyncPushResult.failure(
        errorCode: 'no_connected_peer',
        errorMessage: '等待伴侣在同一 Wi-Fi 下连线',
      );
    }
    if (envelopes.isEmpty) {
      return const SyncPushResult(accepted: true, acceptedCount: 0);
    }

    final int generation = _connectionGeneration;
    final SyncTransportConfig snapshotConfig = _config!;
    final String expectedSpaceId = snapshotConfig.spaceId;
    final String expectedDeviceId = snapshotConfig.deviceId;

    for (final env in envelopes) {
      if (env.spaceId != expectedSpaceId ||
          !LanAddressGuard.isSafeEnvelope(env)) {
        return SyncPushResult.failure(
          errorCode: 'vault_or_invalid_envelope',
          errorMessage: '拦截到非法或违反暗室隔离规则的信封',
        );
      }
    }

    final payloadJson = await SyncWorkerIsolate.instance.encodeJson(
      <String, Object?>{
        'protocolVersion': kCoupleSyncProtocolVersion,
        'frameKind': 'envelopes',
        'spaceId': expectedSpaceId,
        'senderDeviceId': expectedDeviceId,
        'envelopes': envelopes.map((e) => e.toJson()).toList(growable: false),
      },
      complexityHint: envelopes.length * 8,
    );
    if (_disposed ||
        generation != _connectionGeneration ||
        (!_connected && !_serverRunning) ||
        _config == null ||
        _config!.spaceId != expectedSpaceId ||
        _config!.deviceId != expectedDeviceId) {
      return SyncPushResult.failure(
        errorCode: 'session_changed',
        errorMessage: '局域网会话已断开或切换，已取消旧批次发送',
      );
    }
    if (target != null && !_connectedPeerIds.contains(target)) {
      return SyncPushResult.failure(errorCode: 'lan_target_disconnected');
    }
    if (listenNativeEventChannel && !hasConnectedPeer) {
      return SyncPushResult.failure(
        errorCode: 'no_connected_peer',
        errorMessage: '等待伴侣在同一 Wi-Fi 下连线',
      );
    }
    final wireBytes = Uint8List.fromList(utf8.encode(payloadJson));
    if (wireBytes.length > maxSingleFramePayloadBytes) {
      return SyncPushResult.failure(
        errorCode: 'lan_frame_too_large',
        errorMessage:
            '局域网单帧密文体积（${wireBytes.length} B）超出单帧上限（$maxSingleFramePayloadBytes B），请分片推送',
      );
    }

    _setState(SyncTransportConnectionState.syncing);
    try {
      final peerId = target ?? _singleConnectedPeerIdOrNull;
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'sendLanFrame',
        <String, Object?>{
          'spaceId': expectedSpaceId,
          'peerId': ?peerId,
          'frameKind': 'envelopes',
          'payloadBytes': wireBytes,
          'envelopeCount': envelopes.length,
        },
      );
      if (_disposed || generation != _connectionGeneration) {
        return SyncPushResult.failure(
          errorCode: 'session_changed',
          errorMessage: '局域网会话已断开或切换，已忽略过期发送回包',
        );
      }
      _setState(
        hasConnectedPeer
            ? SyncTransportConnectionState.connected
            : SyncTransportConnectionState.connecting,
      );

      final ok = _lanBool(raw?['ok']);
      if (_isUnverifiedSpaceUnboundMap(raw)) {
        _recordUnverifiedUnbind(
          spaceId: expectedSpaceId,
          statusCode: _asInt(
            raw?['statusCode'],
            fallback: RemoteUnbindSignal.httpStatusGone,
          ),
        );
        return SyncPushResult.failure(
          errorCode: 'UNVERIFIED_SPACE_UNBOUND',
          errorMessage: '检测到未经验签的解绑信号，请与伴侣核实空间状态',
        );
      }
      if (_isSpaceUnboundMap(raw)) {
        _emitRemoteUnbindSignal(
          spaceId: expectedSpaceId,
          viaOfflineTombstone: true,
          statusCode: _asInt(
            raw?['statusCode'],
            fallback: RemoteUnbindSignal.httpStatusGone,
          ),
          verifiedCryptographically: _isUnbindProofVerified(raw),
        );
        return SyncPushResult.failure(
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      if (!ok) {
        return SyncPushResult.failure(
          errorCode: _lanTrimmedString(
            raw?['errorCode'],
            fallback: 'lan_send_failed',
          ),
          errorMessage: _lanTrimmedString(
            raw?['errorMessage'],
            fallback: '局域网密文推送失败',
          ),
        );
      }

      _localCursorSeq += envelopes.length;
      final newCursor =
          _lanNullableTrimmedString(raw?['cursor']) ??
          _localCursorSeq.toString().padLeft(12, '0');
      final sentBytes = _asInt(raw?['bytesSent'], fallback: wireBytes.length);
      final recvBytes = _asInt(raw?['bytesReceived']);

      _emitTraffic(
        direction: TrafficDirection.upload,
        category: TrafficCategory.opLog,
        bytes: sentBytes,
      );
      if (recvBytes > 0) {
        _emitTraffic(
          direction: TrafficDirection.download,
          category: TrafficCategory.opLog,
          bytes: recvBytes,
        );
      }

      return SyncPushResult(
        accepted: true,
        acceptedCount: _asInt(
          raw?['acceptedCount'],
          fallback: envelopes.length,
        ),
        newCursor: newCursor,
        bytesSent: sentBytes,
        bytesReceived: recvBytes,
      );
    } on MissingPluginException {
      _setState(
        hasConnectedPeer
            ? SyncTransportConnectionState.connected
            : SyncTransportConnectionState.connecting,
      );
      return SyncPushResult.failure(
        errorCode: 'native_plugin_unavailable',
        errorMessage: '局域网原生通道不可用',
      );
    } on PlatformException catch (e) {
      _setState(
        hasConnectedPeer
            ? SyncTransportConnectionState.connected
            : SyncTransportConnectionState.connecting,
      );
      return SyncPushResult.failure(
        errorCode: e.code,
        errorMessage: e.message ?? '局域网原生调用失败',
      );
    }
  }

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    if (_disposed || (!_connected && !_serverRunning) || _config == null) {
      return SyncPullResult.failure(
        errorCode: 'not_connected',
        errorMessage: '局域网实时通道尚未连接',
      );
    }

    final safeLimit = limit <= 0 ? 100 : limit;
    var recvBytes = 0;

    final matched = <SyncEnvelopeV1>[];
    for (final env in _inboundBuffer) {
      if (sinceCursor != null &&
          sinceCursor.isNotEmpty &&
          env.cursor != null &&
          env.cursor!.compareTo(sinceCursor) <= 0) {
        continue;
      }
      matched.add(env);
    }
    final hasMore = matched.length > safeLimit;
    final slice = hasMore ? matched.sublist(0, safeLimit) : matched;
    if (slice.isNotEmpty) {
      for (final env in slice) {
        recvBytes += env.estimatedWireBytes;
      }
    }

    final nextCursor = slice.isNotEmpty
        ? (slice.last.cursor ?? sinceCursor)
        : sinceCursor;

    return SyncPullResult(
      envelopes: List<SyncEnvelopeV1>.unmodifiable(slice),
      nextCursor: nextCursor,
      hasMore: hasMore,
      bytesReceived: recvBytes,
    );
  }

  /// Removes only the instances whose projections have been persisted.
  void acknowledgeProcessedEnvelopes(List<SyncEnvelopeV1> envelopes) {
    final processed = Set<SyncEnvelopeV1>.identity()..addAll(envelopes);
    _inboundBuffer.removeWhere((envelope) {
      if (!processed.contains(envelope)) return false;
      _inboundBufferBytes = max(
        0,
        _inboundBufferBytes - envelope.estimatedWireBytes,
      );
      return true;
    });
  }

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    if (_disposed || (!_connected && !_serverRunning) || _config == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }
    final normalizedHash = LanAddressGuard.normalizeBlobKeyForTier(
      blobHash,
      tier,
    );
    if (!LanAddressGuard.isValidBlobKeyForTier(normalizedHash, tier)) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'invalid_blob_hash',
        errorMessage: '密文块哈希非法或触及暗室红线',
      );
    }
    if (encryptedBytes.length < 28) {
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: 'e2ee_ciphertext_too_short',
        errorMessage: '密文块长度不足（至少需含 12B Nonce + 16B 认证标签）',
      );
    }

    // CAS 三级省流门禁（fastSaver / wifiFullMirror / metadataOnly）
    final policy = _config!.bandwidthPolicy;
    final onWifi = _config!.onWifi;
    if (tier == SyncBlobTier.thumbnail &&
        !policy.shouldAutoTransferThumbnail(onWifi: onWifi)) {
      return SyncBlobTransferResult.skipped(
        blobHash: normalizedHash,
        tier: tier,
      );
    }
    if ((tier == SyncBlobTier.original || tier == SyncBlobTier.motion) &&
        !policy.shouldAutoTransferOriginal(onWifi: onWifi)) {
      return SyncBlobTransferResult.skipped(
        blobHash: normalizedHash,
        tier: tier,
      );
    }
    if (listenNativeEventChannel && !hasConnectedPeer) {
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: 'no_connected_peer',
        errorMessage: '等待伴侣在同一 Wi-Fi 下连线',
      );
    }

    // CAS 去重：已确认伴侣持有该密文块，直接 0 字节秒传命中
    final casKey = '${tier.storageValue}:$normalizedHash';
    if (_knownRemoteBlobHashes.contains(casKey)) {
      return SyncBlobTransferResult(
        ok: true,
        blobHash: normalizedHash,
        tier: tier,
        bytesTransferred: 0,
      );
    }
    if (encryptedBytes.length > _cipherLimit(tier)) {
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: 'blob_too_large',
        errorMessage:
            '密文块体积（${encryptedBytes.length} B）超出局域网单文件上限（$maxChunkedBlobBytes B）',
      );
    }

    try {
      final cipherSha256 = SyncCryptoHelper.sha256BytesHex(encryptedBytes);
      final singlePeerId = _singleConnectedPeerIdOrNull;
      final shouldChunk = tier == SyncBlobTier.motion || encryptedBytes.length > maxSingleFrameBlobBytes;
      if (shouldChunk) {
        final chunkRes = await _sendChunkedBlobFrames(
          blobHash: normalizedHash,
          tier: tier,
          encryptedBytes: encryptedBytes,
          cipherSha256: cipherSha256,
          targetPeerId: singlePeerId,
        );
        if (!chunkRes.ok) {
          return chunkRes;
        }
        _recordKnownRemoteBlob(casKey);
        if (chunkRes.bytesTransferred > 0) {
          _emitTraffic(
            direction: TrafficDirection.upload,
            category: tier.trafficCategory,
            bytes: chunkRes.bytesTransferred,
          );
        }
        return chunkRes;
      }

      final raw = await _sendMediaFrame(singlePeerId, 'blob_put', {
        'blobHash': normalizedHash,
        'tier': tier.storageValue,
        'cipherSha256': cipherSha256,
      }, encryptedBytes);
      final ok = _lanBool(raw?['ok']);
      if (_isUnverifiedSpaceUnboundMap(raw)) {
        _recordUnverifiedUnbind(
          spaceId: _config!.spaceId,
          statusCode: _asInt(
            raw?['statusCode'],
            fallback: RemoteUnbindSignal.httpStatusGone,
          ),
        );
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'UNVERIFIED_SPACE_UNBOUND',
          errorMessage: '检测到未经验签的解绑信号，请与伴侣核实空间状态',
        );
      }
      if (_isSpaceUnboundMap(raw)) {
        _emitRemoteUnbindSignal(
          spaceId: _config!.spaceId,
          viaOfflineTombstone: true,
          statusCode: _asInt(
            raw?['statusCode'],
            fallback: RemoteUnbindSignal.httpStatusGone,
          ),
          verifiedCryptographically: _isUnbindProofVerified(raw),
        );
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      if (!ok) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: _lanTrimmedString(
            raw?['errorCode'],
            fallback: 'lan_blob_upload_failed',
          ),
          errorMessage: _lanNullableTrimmedString(raw?['errorMessage']),
        );
      }

      final alreadyExists = _lanBool(raw?['alreadyExists']);
      final sent = alreadyExists
          ? 0
          : _asInt(raw?['bytesSent'], fallback: encryptedBytes.length);
      _recordKnownRemoteBlob(casKey);
      if (sent > 0) {
        _emitTraffic(
          direction: TrafficDirection.upload,
          category: tier.trafficCategory,
          bytes: sent,
        );
      }
      onBlobUploadProgress?.call(
        normalizedHash,
        tier,
        sent > 0 ? sent : encryptedBytes.length,
        encryptedBytes.length,
        0,
      );
      if (sent > 0 &&
          blobChunkPacingDelay > Duration.zero &&
          ScrollAwareIoScheduler.instance.isBusy) {
        await Future<void>.delayed(blobChunkPacingDelay);
      }
      return SyncBlobTransferResult(
        ok: true,
        blobHash: normalizedHash,
        tier: tier,
        bytesTransferred: sent,
      );
    } on MissingPluginException {
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: 'native_plugin_unavailable',
      );
    } on PlatformException catch (e) {
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: e.code,
        errorMessage: e.message,
      );
    }
  }

  /// 应用层有序分片帧发送（`blob_chunk_part` + `blob_chunk_end`），确保 12~30+ MiB 高清原图稳传不撞破 16 MiB 单帧上限。
  Future<SyncBlobTransferResult> _sendChunkedBlobFrames({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
    required String cipherSha256,
    String? targetPeerId,
  }) async {
    final cfg = _config;
    if (_disposed || cfg == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }
    final safeChunkLen = max(
      1,
      min(encryptedBytes.length, min(blobChunkRawBytes, maxSingleFrameBlobBytes)),
    );
    final totalBytes = encryptedBytes.length;
    final totalParts = (totalBytes + safeChunkLen - 1) ~/ safeChunkLen;
    if (totalParts <= 0 || totalParts > _maxBlobChunkParts) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'blob_too_large',
        errorMessage: '密文分片数（$totalParts）超出安全上限',
      );
    }
    final transferSeq = ++_blobTransferSeq;
    final devDigest = SyncCryptoHelper.sha256Hex(cfg.deviceId).substring(0, 8);
    var transferId = 'bt_${_nowMsProvider()}_${transferSeq}_$devDigest';
    final resumeKey = '${cfg.spaceId}|$blobHash|${tier.storageValue}';
    final prevResume = _resumableBlobUploads.remove(resumeKey);
    var startPartIndex = 0;
    var resumedFromBytes = 0;
    final disk = persistentResume && tier != SyncBlobTier.voiceNote && LanAddressGuard.isValidBlobHash(blobHash);
    final compatible = prevResume != null &&
        prevResume.peerId == targetPeerId &&
        prevResume.cipherSha256 == cipherSha256 &&
        prevResume.totalParts == totalParts &&
        prevResume.safeChunkLen == safeChunkLen;
    if (targetPeerId != null && (compatible || disk)) {
      if (compatible) transferId = prevResume.transferId;
      startPartIndex = await _requestBlobResumePart(
        targetPeerId, transferId, cipherSha256,
        ifDisk: disk ? {
          'blobHash': blobHash, 'tier': tier.storageValue, 'chunkBytes': safeChunkLen,
          'totalParts': totalParts, 'totalBytes': totalBytes,
        } : const {},
      );
      if (startPartIndex > 0 && startPartIndex <= totalParts) {
        resumedFromBytes = min(startPartIndex * safeChunkLen, totalBytes);
      } else {
        startPartIndex = 0;
      }
    }
    onBlobUploadProgress?.call(blobHash, tier, resumedFromBytes, totalBytes, resumedFromBytes);

    final descriptor = {
      'transferId': transferId,
      'blobHash': blobHash,
      'tier': tier.storageValue,
      if (disk) 'chunkBytes': safeChunkLen,
      'totalParts': totalParts,
      'totalBytes': totalBytes,
      'cipherSha256': cipherSha256,
    };
    for (var partIndex = startPartIndex; partIndex < totalParts; partIndex++) {
      if (_disposed || !identical(cfg, _config)) {
        return SyncBlobTransferResult.failure(
          blobHash: blobHash,
          tier: tier,
          errorCode: 'transport_disposed',
        );
      }
      final start = partIndex * safeChunkLen;
      final end = min(start + safeChunkLen, totalBytes);
      final slice = Uint8List.sublistView(encryptedBytes, start, end);
      final raw = await _sendMediaFrame(targetPeerId, 'blob_chunk_part', {
        ...descriptor,
        'partIndex': partIndex,
        'partSha256': SyncCryptoHelper.sha256BytesHex(slice),
      }, slice);
      if (_isUnverifiedSpaceUnboundMap(raw)) {
        _recordUnverifiedUnbind(
          spaceId: cfg.spaceId,
          statusCode: _asInt(
            raw?['statusCode'],
            fallback: RemoteUnbindSignal.httpStatusGone,
          ),
        );
        return SyncBlobTransferResult.failure(
          blobHash: blobHash,
          tier: tier,
          errorCode: 'UNVERIFIED_SPACE_UNBOUND',
          errorMessage: '检测到未经验签的解绑信号，请与伴侣核实空间状态',
        );
      }
      if (_isSpaceUnboundMap(raw)) {
        _emitRemoteUnbindSignal(
          spaceId: cfg.spaceId,
          viaOfflineTombstone: true,
          statusCode: _asInt(
            raw?['statusCode'],
            fallback: RemoteUnbindSignal.httpStatusGone,
          ),
          verifiedCryptographically: _isUnbindProofVerified(raw),
        );
        return SyncBlobTransferResult.failure(
          blobHash: blobHash,
          tier: tier,
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      if (!_lanBool(raw?['ok'])) {
        return SyncBlobTransferResult.failure(
          blobHash: blobHash,
          tier: tier,
          errorCode: _lanTrimmedString(
            raw?['errorCode'],
            fallback: 'lan_blob_chunk_send_failed',
          ),
          errorMessage:
              _lanNullableTrimmedString(raw?['errorMessage']) ??
              '局域网大文件分片 ${partIndex + 1}/$totalParts 发送失败',
        );
      }
      if (targetPeerId != null) {
        _resumableBlobUploads.remove(resumeKey);
        if (_resumableBlobUploads.length >= _maxResumableBlobUploads) {
          _resumableBlobUploads.remove(_resumableBlobUploads.keys.first);
        }
        _resumableBlobUploads[resumeKey] = (
          cipherSha256: cipherSha256,
          transferId: transferId,
          peerId: targetPeerId,
          totalParts: totalParts,
          safeChunkLen: safeChunkLen,
        );
      }
      onBlobUploadProgress?.call(
        blobHash,
        tier,
        end,
        totalBytes,
        resumedFromBytes,
      );
      if (blobChunkPacingDelay > Duration.zero &&
          blobChunkPacingIntervalParts > 0 &&
          partIndex + 1 < totalParts &&
          (ScrollAwareIoScheduler.instance.isBusy ||
              (partIndex + 1) % blobChunkPacingIntervalParts == 0)) {
        await Future<void>.delayed(blobChunkPacingDelay);
      }
    }

    final endRaw = await _sendMediaFrame(targetPeerId, 'blob_chunk_end', descriptor);
    if (_isUnverifiedSpaceUnboundMap(endRaw)) {
      _recordUnverifiedUnbind(
        spaceId: cfg.spaceId,
        statusCode: _asInt(
          endRaw?['statusCode'],
          fallback: RemoteUnbindSignal.httpStatusGone,
        ),
      );
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'UNVERIFIED_SPACE_UNBOUND',
        errorMessage: '检测到未经验签的解绑信号，请与伴侣核实空间状态',
      );
    }
    if (_isSpaceUnboundMap(endRaw)) {
      _emitRemoteUnbindSignal(
        spaceId: cfg.spaceId,
        viaOfflineTombstone: true,
        statusCode: _asInt(
          endRaw?['statusCode'],
          fallback: RemoteUnbindSignal.httpStatusGone,
        ),
        verifiedCryptographically: _isUnbindProofVerified(endRaw),
      );
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
        errorMessage: '对方已解除双人绑定',
      );
    }
    if (!_lanBool(endRaw?['ok'])) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: _lanTrimmedString(
          endRaw?['errorCode'],
          fallback: 'lan_blob_chunk_end_failed',
        ),
        errorMessage:
            _lanNullableTrimmedString(endRaw?['errorMessage']) ??
            '局域网大文件分片结束校验帧发送失败',
      );
    }

    _resumableBlobUploads.remove(resumeKey);
    onBlobUploadProgress?.call(
      blobHash,
      tier,
      totalBytes,
      totalBytes,
      resumedFromBytes,
    );

    return SyncBlobTransferResult(
      ok: true,
      blobHash: blobHash,
      tier: tier,
      bytesTransferred: totalBytes - resumedFromBytes,
    );
  }

  Future<int> _requestBlobResumePart(String peerId, String transferId, String cipherSha, {required Map<String,Object?> ifDisk}) async {
    final response = Completer<int>();
    _resumeReplies[transferId] = (peerId: peerId, response: response);
    try {
      if (!await _sendBlobResumeFrame(peerId, 'blob_resume_query', transferId, <String, Object?>{
        ...ifDisk,
        'cipherSha256': cipherSha,
      })) {
        return 0;
      }
      return await response.future.timeout(const Duration(milliseconds: 900), onTimeout: () => 0);
    } on PlatformException {
      return 0;
    } finally {
      _resumeReplies.remove(transferId);
    }
  }

  void _failRecoverableQueriesForPeer(String peerId) {
    final ids = _recoverableQueryReplies.entries
        .where((e) => e.value.peerId == peerId)
        .map((e) => e.key)
        .toList();
    for (final id in ids) {
      final entry = _recoverableQueryReplies.remove(id);
      if (entry != null && !entry.response.isCompleted) {
        entry.response.complete(null);
      }
    }
  }

  void _failAllRecoverableQueries() {
    final entries = _recoverableQueryReplies.values.toList();
    _recoverableQueryReplies.clear();
    for (final entry in entries) {
      if (!entry.response.isCompleted) {
        entry.response.complete(null);
      }
    }
  }

  void _stageFrame(String peer, String kind, Map<Object?, Object?> frame) {
    final cfg = _config;
    final id = _lanTrimmedString(frame['transferId']);
    if (cfg == null || frame['spaceId'] != cfg.spaceId ||
        !_connectedPeerIds.contains(peer) || !LanAddressGuard.isSafeIdentifier(id)) {
      return;
    }
    // Share the backlog budget with pending authenticated descriptors.
    final payload = frame['verifiedChunk'];
    final size = payload is Uint8List ? payload.length : 0;
    if (_pendingStageFrames >= 256 || _pendingStageBytes + size > 48 * 1024 * 1024 ||
        _asInt(frame['totalBytes']) > _cipherLimit(SyncBlobTier.fromStorage(_lanTrimmedString(frame['tier'])))) {
      return;
    }
    _pendingStageBytes += size;
    _pendingStageFrames++;
    final query = kind == 'blob_resume_query';
    final finish = kind == 'blob_chunk_end';
    final hash = _lanTrimmedString(frame['blobHash']);
    final tier = SyncBlobTier.fromStorage(_lanNullableTrimmedString(frame['tier']));
    final key = '${tier.storageValue}:$hash';
    bool current() => !_disposed && identical(cfg, _config);
    _stagingTail = _stagingTail.then((_) async {
      if (!current()) return;
      var next = 0;
      try {
        final authorize = authorizeStagedCommit;
        final direct = finish && LanPersistentResumeStore.useDirectStagedFileCommit &&
            authorize != null && (tier != SyncBlobTier.thumbnail || _asInt(frame['totalBytes']) >= 256 * 1024);
        final commit = direct ? authorize(cfg.spaceId, hash, tier) : null;
        if (direct && (commit == null || !_connectedPeerIds.contains(peer) ||
            (verifyBlobHashAsCipherSha256 && frame['cipherSha256'] != hash))) {
          return;
        }
        final result = await _disk.process(peer, frame, append: !query && !finish, finish: finish, commit: commit);
        if (!current()) return;
        final total = frame['totalBytes'] as int;
        final width = frame['chunkBytes'] as int;
        if (query) {
          next = (result.bytes + width - 1) ~/ width;
          if (_resumeOffsets.length >= 64) _resumeOffsets.remove(_resumeOffsets.keys.first);
          _resumeOffsets[id] = result.bytes;
        } else if (finish) {
          _resumeOffsets.remove(id);
          if (direct) {
            final path = result.path;
            if (path == null || path.isEmpty || result.bytes != total) {
              throw const FormatException('Staged media not committed');
            }
            if (authorizeStagedCommit?.call(cfg.spaceId, hash, tier) != commit) return;
            _lastBlobChunkActivityAtMsByCacheKey.remove(key);
            _recordKnownRemoteBlob(key);
            final receipt = SyncBlobTransferResult(
              ok: true, blobHash: hash, tier: tier, localPath: path, bytesTransferred: total,
            );
            final waiters = _pendingBlobDownloads.remove(key);
            if (waiters != null) {
              for (final waiter in waiters) {
                if (!waiter.isCompleted) waiter.complete(receipt);
              }
            } else {
              onStagedFile?.call(hash, tier, path);
            }
            _emitTraffic(direction: TrafficDirection.download, category: tier.trafficCategory, bytes: total);
            return;
          }
          final data = result.data;
          if (data == null || data.length != total ||
              (verifyBlobHashAsCipherSha256 && frame['cipherSha256'] != hash)) {
            throw const FormatException('Incomplete staged blob');
          }
          _deliverVerifiedInboundBlob(blobHash: hash, tier: tier, rawBytes: data);
        } else {
          if (_lastBlobChunkActivityAtMsByCacheKey.length >= 128) {
            _lastBlobChunkActivityAtMsByCacheKey.remove(_lastBlobChunkActivityAtMsByCacheKey.keys.first);
          }
          _lastBlobChunkActivityAtMsByCacheKey[key] = _nowMsProvider();
          if (frame['partIndex'] == 0) _resumeOffsets.remove(id);
          onBlobDownloadProgress?.call(hash, tier, result.bytes, total, _resumeOffsets[id] ?? 0);
        }
      } catch (_) {
        if (finish && current() && LanAddressGuard.isValidBlobHash(hash)) {
          await retryInvalidStagedBlob(hash, tier, peer: peer);
        }
      }
      if (query && current()) {
        await _sendBlobResumeFrame(peer, 'blob_resume_reply', id, {'nextPart': next});
      }
    }).catchError((Object _) {
      // A disconnected peer must not poison the serial append chain.
    }).whenComplete(() {
      _pendingStageFrames--;
      _pendingStageBytes -= size;
    });
  }

  Future<void> retryInvalidStagedBlob(String hash, SyncBlobTier tier, {String? peer}) async {
    final target = peer ?? _singleConnectedPeerIdOrNull;
    if (!persistentResume || target == null || _disposed || tier == SyncBlobTier.voiceNote) return;
    final key = '${tier.storageValue}:$hash';
    if (_retried.contains(key)) return;
    if (_retried.length >= 64) _retried.remove(_retried.first);
    _retried.add(key);
    _receivedBlobCacheBytes -= _receivedBlobCache.remove(key)?.length ?? 0;
    try {
      await _sendBlobResumeFrame(target, 'blob_get', 'retry_${++_blobTransferSeq}', {
        'blobHash': hash, 'tier': tier.storageValue, 'fresh': true,
      });
    } on PlatformException {
      // The queue retains its explicit retry action after disconnect.
    }
  }

  Future<void> _answerBlobResumeQuery(String peerId, String transferId, String cipherSha) async {
    _evictStaleBlobChunkAssemblies(_nowMsProvider());
    final assembly = _inboundBlobChunks[transferId];
    var nextPart = 0;
    if (assembly != null && assembly.sourcePeerId == peerId && assembly.cipherSha256 == cipherSha) {
      while (assembly.parts.containsKey(nextPart)) {
        nextPart++;
      }
    }
    try {
      await _sendBlobResumeFrame(peerId, 'blob_resume_reply', transferId, <String, Object?>{
        'nextPart': nextPart,
      });
    } on PlatformException {
      // The sender can retry from zero when its probe times out.
    }
  }

  /// 等待异步局域网密文块回传（默认 15s，且在持续收到大原图分片时按窗口自动续期，零泄露 Timer）。
  Future<({SyncBlobTransferResult? bytes, bool timedOut})> _waitForPendingBlobDownload(
    String cacheKey,
    Completer<SyncBlobTransferResult?> waiter,
  ) async {
    final safeWindow = blobDownloadTimeout > Duration.zero
        ? blobDownloadTimeout
        : const Duration(milliseconds: 50);
    const maxRenewRounds = 4;
    var lastObservedActivity =
        _lastBlobChunkActivityAtMsByCacheKey[cacheKey] ?? 0;

    for (var round = 0; round < maxRenewRounds; round++) {
      var roundTimedOut = false;
      final result = await waiter.future.timeout(
        safeWindow,
        onTimeout: () {
          roundTimedOut = true;
          return null;
        },
      );
      if (!roundTimedOut) {
        return (bytes: result, timedOut: false);
      }
      if (_disposed || !_serverRunning || !hasConnectedPeer) {
        return (bytes: null, timedOut: true);
      }
      final currentActivity =
          _lastBlobChunkActivityAtMsByCacheKey[cacheKey] ?? 0;
      if (currentActivity > lastObservedActivity) {
        lastObservedActivity = currentActivity;
        continue;
      }
      return (bytes: null, timedOut: true);
    }
    return (bytes: null, timedOut: true);
  }

  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    bool? verifyBlobHashAsCipherSha256,
  }) async {
    if (_disposed || (!_connected && !_serverRunning) || _config == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }
    final normalizedHash = LanAddressGuard.normalizeBlobKeyForTier(
      blobHash,
      tier,
    );
    if (!LanAddressGuard.isValidBlobKeyForTier(normalizedHash, tier)) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'invalid_blob_hash',
      );
    }

    final strictCipherHash =
        verifyBlobHashAsCipherSha256 ?? this.verifyBlobHashAsCipherSha256;
    final hashIsSha256 = LanAddressGuard.isValidBlobHash(normalizedHash);
    final cacheKey = '${tier.storageValue}:$normalizedHash';
    final cached = _getReceivedBlobCache(cacheKey);
    if (cached != null && cached.length >= 28) {
      final cacheMatches =
          !(strictCipherHash && hashIsSha256) ||
          SyncCryptoHelper.constantTimeEquals(
            utf8.encode(SyncCryptoHelper.sha256BytesHex(cached)),
            utf8.encode(normalizedHash),
          );
      if (cacheMatches) {
        return SyncBlobTransferResult(
          ok: true,
          blobHash: normalizedHash,
          tier: tier,
          bytesTransferred: cached.length,
          encryptedBytes: cached,
        );
      }
      final evicted = _receivedBlobCache.remove(cacheKey);
      if (evicted != null) {
        _receivedBlobCacheBytes -= evicted.length;
      }
    }
    if (listenNativeEventChannel && !hasConnectedPeer) {
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: 'no_connected_peer',
        errorMessage: '等待伴侣在同一 Wi-Fi 下连线',
      );
    }

    Completer<SyncBlobTransferResult?>? asyncWaiter;
    void unregisterWaiter() {
      if (asyncWaiter == null) return;
      final waiters = _pendingBlobDownloads[cacheKey];
      if (waiters == null) return;
      waiters.remove(asyncWaiter);
      if (waiters.isEmpty) {
        _pendingBlobDownloads.remove(cacheKey);
      }
    }

    try {
      if (listenNativeEventChannel) {
        asyncWaiter = Completer<SyncBlobTransferResult?>();
        (_pendingBlobDownloads[cacheKey] ??= <Completer<SyncBlobTransferResult?>>[]).add(
          asyncWaiter,
        );
      }
      final raw = await _requestSealedBlob(normalizedHash, tier);
      if (_isUnverifiedSpaceUnboundMap(raw)) {
        unregisterWaiter();
        _recordUnverifiedUnbind(
          spaceId: _config!.spaceId,
          statusCode: _asInt(
            raw?['statusCode'],
            fallback: RemoteUnbindSignal.httpStatusGone,
          ),
        );
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'UNVERIFIED_SPACE_UNBOUND',
          errorMessage: '检测到未经验签的解绑信号，请与伴侣核实空间状态',
        );
      }
      if (_isSpaceUnboundMap(raw)) {
        unregisterWaiter();
        _emitRemoteUnbindSignal(
          spaceId: _config!.spaceId,
          viaOfflineTombstone: true,
          statusCode: _asInt(
            raw?['statusCode'],
            fallback: RemoteUnbindSignal.httpStatusGone,
          ),
          verifiedCryptographically: _isUnbindProofVerified(raw),
        );
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      final ok = _lanBool(raw?['ok']);
      final bytesRaw = raw?['encryptedBytes'] ?? raw?['payloadBytes'];
      Uint8List? data = _lanUint8List(bytesRaw);
      var downloadTimedOut = false;
      if (ok && (data == null || data.isEmpty) && asyncWaiter != null) {
        final waitResult = await _waitForPendingBlobDownload(
          cacheKey,
          asyncWaiter,
        );
        final receipt = waitResult.bytes;
        if (receipt != null && receipt.localPath != null) {
          unregisterWaiter();
          return receipt;
        }
        data = receipt?.encryptedBytes;
        downloadTimedOut = waitResult.timedOut;
      }
      unregisterWaiter();
      if (!ok || data == null || data.isEmpty) {
        final fallbackCode = downloadTimedOut ? 'download_timeout' : 'not_found';
        final fallbackMsg = downloadTimedOut
            ? '局域网下载密文块超时，请确认双方仍处于同一网络后重试'
            : null;
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: _lanTrimmedString(raw?['errorCode'], fallback: fallbackCode),
          errorMessage:
              _lanNullableTrimmedString(raw?['errorMessage']) ?? fallbackMsg,
        );
      }
      if (data.length < 28) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'e2ee_ciphertext_too_short',
          errorMessage: '局域网下载密文块长度不足（至少需含 12B Nonce + 16B 认证标签）',
        );
      }
      final responseCipherSha = _lanNullableTrimmedString(
        raw?['cipherSha256'],
      )?.toLowerCase();
      if (responseCipherSha != null) {
        if (!LanAddressGuard.isValidBlobHash(responseCipherSha) ||
            !SyncCryptoHelper.constantTimeEquals(
              utf8.encode(SyncCryptoHelper.sha256BytesHex(data)),
              utf8.encode(responseCipherSha),
            )) {
          return SyncBlobTransferResult.failure(
            blobHash: normalizedHash,
            tier: tier,
            errorCode: 'blob_hash_mismatch',
            errorMessage: '局域网下载密文块摘要失配，已拦截损坏或篡改数据',
          );
        }
      } else if (strictCipherHash && hashIsSha256) {
        final actualCipherSha = SyncCryptoHelper.sha256BytesHex(data);
        if (!SyncCryptoHelper.constantTimeEquals(
          utf8.encode(actualCipherSha),
          utf8.encode(normalizedHash),
        )) {
          return SyncBlobTransferResult.failure(
            blobHash: normalizedHash,
            tier: tier,
            errorCode: 'blob_hash_mismatch',
            errorMessage: '局域网下载密文块 CAS SHA-256 校验失败',
          );
        }
      }

      _recordKnownRemoteBlob(cacheKey);
      _emitTraffic(
        direction: TrafficDirection.download,
        category: tier.trafficCategory,
        bytes: data.length,
      );
      return SyncBlobTransferResult(
        ok: true,
        blobHash: normalizedHash,
        tier: tier,
        bytesTransferred: data.length,
        encryptedBytes: data,
      );
    } on MissingPluginException {
      unregisterWaiter();
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: 'native_plugin_unavailable',
      );
    } on PlatformException catch (e) {
      unregisterWaiter();
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: e.code,
        errorMessage: e.message,
      );
    }
  }

  @override
  Future<bool> sendCoViewSignal(CoViewState state) async {
    if (_disposed || (!_connected && !_serverRunning) || _config == null) {
      return false;
    }
    if (listenNativeEventChannel && !hasConnectedPeer) {
      return false;
    }
    if (LanAddressGuard.containsVaultOrTraversal(state.activeAlbumId) ||
        LanAddressGuard.containsVaultOrTraversal(state.activePhotoId) ||
        LanAddressGuard.containsVaultOrTraversal(state.sessionId) ||
        state.activeDanmaku.any(
          (d) =>
              LanAddressGuard.containsVaultOrTraversal(d.text) ||
              LanAddressGuard.containsVaultOrTraversal(d.photoId),
        )) {
      return false;
    }

    final nowMs = _nowMsProvider();
    final seq = ++_coViewSignalSeq;
    final safeDevice = _config!.deviceId.replaceAll(
      RegExp(r'[^A-Za-z0-9_-]'),
      '_',
    );
    final rawSignalId = 'lan_cv_${nowMs}_${seq}_$safeDevice';
    final signalId = rawSignalId.length <= 64
        ? rawSignalId
        : 'lan_cv_${nowMs}_${seq}_${SyncCryptoHelper.sha256Hex(_config!.deviceId).substring(0, 12)}';
    final cueConfig = _config;
    final plaintextJson = jsonEncode({...state.toJson(), ...?state.backCue?.encode()});

    // 强制使用标准 AES-256-GCM 加密同屏信令（严禁在非 TLS 局域网中发送明文坐标/相册/照片 ID）
    final encrypted = coViewEncryptor != null
        ? await coViewEncryptor!(
            spaceId: _config!.spaceId,
            memberId: _config!.memberId,
            deviceId: _config!.deviceId,
            signalId: signalId,
            plaintextJson: plaintextJson,
            sentAtMs: nowMs,
          )
        : await NativeAesGcmCoViewCipher.encryptViaChannel(
            _channel,
            spaceId: _config!.spaceId,
            memberId: _config!.memberId,
            deviceId: _config!.deviceId,
            signalId: signalId,
            plaintextJson: plaintextJson,
            sentAtMs: nowMs,
          );
    if (_disposed || !identical(cueConfig, _config) || encrypted == null || !encrypted.isValidAesGcm) {
      return false;
    }
    final boundEnvelope = EncryptedCoViewEnvelope(
      keyVersion: encrypted.keyVersion,
      nonceB64: encrypted.nonceB64,
      ciphertextB64: encrypted.ciphertextB64,
      authTagB64: encrypted.authTagB64,
      aadB64: encrypted.aadB64,
      senderMemberId: encrypted.senderMemberId.isNotEmpty
          ? encrypted.senderMemberId
          : _config!.memberId,
      senderDeviceId: encrypted.senderDeviceId.isNotEmpty
          ? encrypted.senderDeviceId
          : _config!.deviceId,
      envelopeId: encrypted.envelopeId.isNotEmpty
          ? encrypted.envelopeId
          : signalId,
      sentAtMs: encrypted.sentAtMs > 0 ? encrypted.sentAtMs : nowMs,
      algorithm: encrypted.algorithm,
    );

    final frameBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'frameKind': 'co_view',
          'spaceId': _config!.spaceId,
          'signalId': signalId,
          'sentAtMs': nowMs,
          'ttlMs': 2400,
          'encryptedSignal': boundEnvelope.toJson(),
        }),
      ),
    );
    try {
      final singlePeerId = _singleConnectedPeerIdOrNull;
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'sendLanFrame',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'peerId': ?singlePeerId,
          'frameKind': 'co_view',
          'payloadBytes': frameBytes,
        },
      );
      final ok = _lanBool(raw?['ok']);
      if (ok) {
        _emitTraffic(
          direction: TrafficDirection.upload,
          category: TrafficCategory.coViewSignal,
          bytes: _asInt(raw?['bytesSent'], fallback: frameBytes.length),
        );
      }
      return ok;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> checkHealth() async {
    if (_disposed || (!_connected && !_serverRunning) || _config == null) {
      return false;
    }
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'listDiscoveredPeers',
      );
      if (raw == null || _disposed) return false;
      _ingestLocalNetworkDiagnosticsFromMap(raw);
      final running = _extractNativeRunningFlag(raw) ?? true;
      if (!running) {
        _applyNativeServerStopped(reason: '局域网服务已停止，请重新连接');
        _peers = const <SyncPeerPresence>[];
        if (!_disposed) {
          _peersController.add(_peers);
        }
        return false;
      }
      final connectedPeersRaw = raw['connectedPeers'];
      if (connectedPeersRaw is List) {
        _reconcileConnectedPeers(connectedPeersRaw);
      }
      final peersRaw = raw['discoveredPeers'] ?? raw['peers'];
      if (peersRaw is List) {
        _updateDiscoveredPeers(peersRaw);
      }
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<String> _resolveOutboundUnbindProof({
    required String spaceId,
    required String initiatorMemberId,
    required int unboundAtMs,
    required String explicitProof,
  }) async {
    final cleanExplicit = explicitProof.trim().toLowerCase();
    if (LanAddressGuard.isValidBlobHash(cleanExplicit)) {
      return cleanExplicit;
    }
    if (initiatorMemberId.isEmpty || unboundAtMs <= 0) return '';
    try {
      final raw = await _channel
          .invokeMapMethod<Object?, Object?>(
            'computeUnbindProof',
            <String, Object?>{
              'spaceId': spaceId,
              'unboundByMemberId': initiatorMemberId,
              'unboundAtMs': unboundAtMs,
            },
          )
          .timeout(const Duration(milliseconds: 800));
      final computed = _lanNullableTrimmedString(
        raw?['unbindProof'],
      )?.toLowerCase();
      if (computed != null && LanAddressGuard.isValidBlobHash(computed)) {
        return computed;
      }
    } catch (_) {
      // 无法计算证明时不阻塞在线解绑或墓碑登记
    }
    return '';
  }

  Future<bool> _verifyInboundUnbindProof({
    required String spaceId,
    required String unboundByMemberId,
    required int unboundAtMs,
    required String unbindProof,
  }) async {
    final cleanProof = unbindProof.trim().toLowerCase();
    final cleanInitiator = unboundByMemberId.trim();
    if (cleanInitiator.isEmpty ||
        unboundAtMs <= 0 ||
        !LanAddressGuard.isValidBlobHash(cleanProof)) {
      return false;
    }
    final customVerifier = unbindProofVerifier;
    if (customVerifier != null) {
      try {
        return await customVerifier(
          spaceId: spaceId,
          unboundByMemberId: cleanInitiator,
          unboundAtMs: unboundAtMs,
          unbindProof: cleanProof,
        );
      } catch (_) {
        return false;
      }
    }
    try {
      final raw = await _channel
          .invokeMapMethod<Object?, Object?>(
            'verifyUnbindProof',
            <String, Object?>{
              'spaceId': spaceId,
              'unboundByMemberId': cleanInitiator,
              'unboundAtMs': unboundAtMs,
              'unbindProof': cleanProof,
            },
          )
          .timeout(const Duration(milliseconds: 1200));
      return _lanBool(raw?['verified']);
    } catch (_) {
      return false;
    }
  }

  /// 向伴侣发送高优先级 LAN 实时解绑控制帧（含短暂 flush 窗口防 TCP RST 撕毁），
  /// 并向原生局域网通道登记已解绑空间墓碑（传 `spaceId` 供原生从 Keystore 派生 410 `X-WithYou-Unbind-Proof` 校验密钥）。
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
    if (_disposed || !LanAddressGuard.isSafeIdentifier(spaceId)) return false;
    final cleanSpaceId = spaceId.trim();
    final spaceIdHash = SyncCryptoHelper.lanSpaceIdHash(cleanSpaceId);
    final effectiveUnboundAtMs = unboundAtMs > 0
        ? unboundAtMs
        : _nowMsProvider();
    final cleanInitiator = initiatorMemberId.trim().isNotEmpty
        ? initiatorMemberId.trim()
        : (_config?.memberId ?? '');
    final cleanDisplayName = initiatorDisplayName.trim();
    final cleanReason = reason.trim();

    // R1-P0-05：若当前存在活跃对端，先发一条高优先级实时解绑控制帧并短暂 flush，再落盘墓碑与停服，防止 TCP RST 撕毁在线解绑通知。
    if (_serverRunning &&
        hasConnectedPeer &&
        _config != null &&
        _config!.spaceId == cleanSpaceId) {
      try {
        final effectiveProof = await _resolveOutboundUnbindProof(
          spaceId: cleanSpaceId,
          initiatorMemberId: cleanInitiator,
          unboundAtMs: effectiveUnboundAtMs,
          explicitProof: unbindProof,
        );
        final frameBytes = Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'protocolVersion': kCoupleSyncProtocolVersion,
              'frameKind': 'space_unbound',
              'spaceId': cleanSpaceId,
              'spaceIdHash': spaceIdHash,
              'initiatorMemberId': cleanInitiator,
              if (cleanDisplayName.isNotEmpty)
                'initiatorDisplayName': cleanDisplayName,
              'unboundAtMs': effectiveUnboundAtMs,
              'reason': cleanReason.isNotEmpty
                  ? cleanReason
                  : RemoteUnbindSignal.errorCodeSpaceUnbound,
              if (effectiveProof.isNotEmpty) 'unbindProof': effectiveProof,
            }),
          ),
        );
        final singlePeerId = _singleConnectedPeerIdOrNull;
        final sentRaw = await _channel
            .invokeMapMethod<Object?, Object?>(
              'sendLanFrame',
              <String, Object?>{
                'spaceId': cleanSpaceId,
                'peerId': ?singlePeerId,
                'frameKind': 'space_unbound',
                'priority': 'high',
                'payloadBytes': frameBytes,
              },
            )
            .timeout(const Duration(milliseconds: 800));
        final frameSent = _lanBool(sentRaw?['ok']);
        if (frameSent && !_disposed && unbindFrameFlushDelay > Duration.zero) {
          await Future<void>.delayed(unbindFrameFlushDelay);
        }
      } catch (_) {
        // 控制帧发送失败或超时绝不阻塞后续原生墓碑登记与本地解绑收口
      }
    }

    try {
      final raw = await _channel
          .invokeMapMethod<Object?, Object?>(
            'markSpaceUnboundTombstone',
            <String, Object?>{
              'spaceId': cleanSpaceId,
              'spaceIdHash': spaceIdHash,
              'recordedAtMs': effectiveUnboundAtMs,
            },
          )
          .timeout(stopLanServiceTimeout);
      return _lanBool(raw?['ok'], fallback: raw != null);
    } on TimeoutException {
      return false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 处理来自 `EventChannel('couple_photo_prototype/couple_sync_events')` 或上层分发器的局域网事件。
  void handleNativeEvent(Map<String, Object?> event) {
    if (_disposed || _disposing || _config == null) return;
    final type = _lanTrimmedString(event['type']);
    final lowerType = type.toLowerCase();
    if (type == 'lan_server_stopped') {
      final stopReason =
          _lanNullableTrimmedString(event['reason']) ??
          _lanNullableTrimmedString(event['errorMessage']);
      _applyNativeServerStopped(reason: stopReason);
      return;
    }
    if (type == 'lan_auth_error') {
      final eventHash = _lanNullableTrimmedString(
        event['spaceIdHash'],
      )?.toLowerCase();
      final expectedHash = SyncCryptoHelper.lanSpaceIdHash(_config!.spaceId);
      if (eventHash != null &&
          eventHash.isNotEmpty &&
          eventHash != expectedHash) {
        return;
      }
      final authError =
          (_lanNullableTrimmedString(event['authError']) ??
                  _lanNullableTrimmedString(event['errorCode']) ??
                  '')
              .toUpperCase();
      if (authError == 'CLOCK_SKEW') {
        final rawServerTs = _asInt(event['serverTsMs']);
        final rawPort = _asInt(event['port']);
        _recordClockSkewDiagnostic(
          host: _lanNullableTrimmedString(event['host']),
          port: rawPort > 0 ? rawPort : null,
          serverTsMs: rawServerTs > 0 ? rawServerTs : null,
        );
        _cancelAllPeerReconnectTimers();
        if (!hasConnectedPeer) {
          _connected = false;
          _setState(SyncTransportConnectionState.error);
        }
        return;
      }
      if (authError == 'UNVERIFIED_SPACE_UNBOUND' ||
          _lanBool(event['unverifiedSpaceUnbound'])) {
        _recordUnverifiedUnbind(
          spaceId: _config!.spaceId,
          unboundAtMs: _asInt(
            event['detectedAtMs'],
            fallback: _nowMsProvider(),
          ),
          statusCode: _asInt(
            event['statusCode'],
            fallback: RemoteUnbindSignal.httpStatusGone,
          ),
          reason: authError.isNotEmpty ? authError : 'UNVERIFIED_SPACE_UNBOUND',
        );
        return;
      }
      final msg =
          _lanNullableTrimmedString(event['errorMessage']) ??
          (authError.isNotEmpty ? '局域网鉴权异常（$authError）' : '局域网鉴权异常');
      _lastConnectError = msg;
      final rawPort = _asInt(event['port']);
      final diag = LanAuthDiagnosticEvent(
        code: authError.isNotEmpty ? authError : 'LAN_AUTH_ERROR',
        message: msg,
        timestampMs: _nowMsProvider(),
        host: _lanNullableTrimmedString(event['host']),
        port: rawPort > 0 ? rawPort : null,
      );
      _authDiagnosticController.add(diag);
      onAuthDiagnostic?.call(diag);
      return;
    }
    if (type == 'lan_space_unbound') {
      final eventHash = _lanNullableTrimmedString(
        event['spaceIdHash'],
      )?.toLowerCase();
      final expectedHash = SyncCryptoHelper.lanSpaceIdHash(_config!.spaceId);
      if (eventHash != null &&
          eventHash.isNotEmpty &&
          eventHash != expectedHash) {
        return;
      }
      final eventCode = _lanNullableTrimmedString(
        event['errorCode'],
      )?.toUpperCase();
      if (eventCode == 'UNVERIFIED_SPACE_UNBOUND' ||
          _lanBool(event['unverifiedSpaceUnbound']) ||
          (event.containsKey('spaceUnbound') &&
              !_lanBool(event['spaceUnbound']))) {
        // R1-P1-02：绝不通过 remoteUnbindSignals 触发未验签断连 DoS，但保留可区分诊断上报供 Store/UI 提醒用户核实。
        _recordUnverifiedUnbind(
          spaceId: _config!.spaceId,
          unboundAtMs: _asInt(
            event['detectedAtMs'],
            fallback: _nowMsProvider(),
          ),
          statusCode: _asInt(
            event['statusCode'],
            fallback: RemoteUnbindSignal.httpStatusGone,
          ),
          reason: eventCode ?? 'UNVERIFIED_SPACE_UNBOUND',
        );
        return;
      }
      final verified = _isUnbindProofVerified(event);
      _emitRemoteUnbindSignal(
        spaceId: _config!.spaceId,
        unboundAtMs: _asInt(
          event['detectedAtMs'],
          fallback: _nowMsProvider(),
        ),
        viaOfflineTombstone: true,
        statusCode: _asInt(
          event['statusCode'],
          fallback: RemoteUnbindSignal.httpStatusGone,
        ),
        reason: _lanTrimmedString(
          event['errorCode'],
          fallback: RemoteUnbindSignal.errorCodeSpaceUnbound,
        ),
        verifiedCryptographically: verified,
      );
      if (verified) {
        unawaited(disconnect());
      }
      return;
    }
    if (lowerType == 'lan_network_changed') {
      _ingestLocalNetworkDiagnosticsFromMap(
        event,
        authoritativeSnapshot: true,
      );
      final bool explicitUnreachable =
          event['hasReachableLanIp'] is bool &&
          event['hasReachableLanIp'] == false;
      final nextHost =
          _lanNullableTrimmedString(event['host']) ??
          _lanNullableTrimmedString(event['boundHost']) ??
          _lanNullableTrimmedString(event['localHost']);
      if (explicitUnreachable) {
        _boundHost = null;
      } else if (nextHost != null &&
          LanAddressGuard.isAllowedLanAddress(nextHost)) {
        _boundHost = nextHost;
      } else if (_candidateHosts.isNotEmpty) {
        _boundHost = _candidateHosts.first;
      } else {
        _boundHost = null;
      }
      if (event['serverRunning'] is bool) {
        _serverRunning = event['serverRunning'] as bool;
      }
      final nextPort = _asInt(
        event['port'],
        fallback: _asInt(event['localPort']),
      );
      if (nextPort >= 1024 && nextPort <= 65535) {
        _boundPort = nextPort;
      } else if (!_serverRunning &&
          (event.containsKey('port') || event.containsKey('localPort'))) {
        _boundPort = 0;
      }
      final resolvedHost = _boundHost ?? '';
      final hasReachable =
          !explicitUnreachable &&
          (resolvedHost.isNotEmpty || _candidateHosts.isNotEmpty);
      if (!_disposed && !_disposing && !_networkChangedController.isClosed) {
        _networkChangedController.add(
          LanNetworkChangedEvent(
            host: resolvedHost,
            port: _boundPort,
            candidateHosts: _candidateHosts,
            gatewayIp: _lastGateway,
            serverRunning: _serverRunning,
            hasReachableLanIp: hasReachable,
            timestampMs: _asInt(
              event['changedAtMs'],
              fallback: _nowMsProvider(),
            ),
            reason: _lanNullableTrimmedString(event['reason']),
          ),
        );
      }
      return;
    }
    if (!_connected && !_serverRunning) return;

    switch (type) {
      case 'lan_peer_connected':
        final remotePeerId = _lanNullableTrimmedString(event['peerId']);
        final effectivePeerId = remotePeerId ?? 'lan_peer_remote';
        _connected = true;
        _setState(SyncTransportConnectionState.connected);
        _recordConnectedPeer(effectivePeerId);
      case 'lan_peer_disconnected':
        final remotePeerId = _lanNullableTrimmedString(event['peerId']);
        if (remotePeerId != null) {
          _removeConnectedPeer(remotePeerId);
        } else if (_connectedPeerIds.isNotEmpty) {
          for (final id in List<String>.of(_connectedPeerIds)) {
            _removeConnectedPeer(id);
          }
        }
        if (_connectedPeerIds.isEmpty) {
          _connected = false;
          // Keep bounded, authenticated partial assemblies until their idle deadline.
          _evictStaleBlobChunkAssemblies(_nowMsProvider());
          _completeAllPendingBlobDownloads();
          _setState(
            _serverRunning
                ? SyncTransportConnectionState.connecting
                : SyncTransportConnectionState.disconnected,
          );
        }
      case 'lan_frame':
        final sourcePeerId = _lanNullableTrimmedString(event['peerId']);
        if (sourcePeerId != null) {
          _connected = true;
          _setState(SyncTransportConnectionState.connected);
          _recordConnectedPeer(sourcePeerId);
        } else if (!_connected && _serverRunning && hasConnectedPeer) {
          _connected = true;
          _setState(SyncTransportConnectionState.connected);
        }
        final bytesRaw = event['payloadBytes'] ?? event['bytes'];
        final data = _lanUint8List(bytesRaw);
        if (data == null || data.isEmpty) return;
        _ingestInboundWireBytes(data, sourcePeerId: sourcePeerId);
      case 'lan_envelope':
        final rawEnv = event['envelope'];
        if (rawEnv is Map) {
          try {
            _ingestEnvelope(
              SyncEnvelopeV1.fromJson(
                <String, dynamic>{
                  for (final entry in rawEnv.entries)
                    entry.key.toString(): entry.value,
                },
              ),
            );
          } catch (_) {
            // 忽略畸形信封
          }
        }
      case 'lan_co_view':
        final rawEncrypted = event['encryptedSignal'];
        if (rawEncrypted is Map) {
          final envelope = EncryptedCoViewEnvelope.tryFromJson(
            Map<Object?, Object?>.from(rawEncrypted),
          );
          if (envelope != null) {
            unawaited(
              _decryptAndIngestCoView(
                envelope,
                signalId: _lanNullableTrimmedString(event['signalId']),
                sentAtMs: _asInt(event['sentAtMs']),
                ttlMs: _asInt(event['ttlMs']),
              ),
            );
          }
        }
      case 'lan_peers':
        final list = event['peers'] ?? event['discoveredPeers'];
        if (list is List) {
          _updateDiscoveredPeers(list);
        }
      case 'lan_traffic':
        // live() 模式下由 Dart 业务层按精确分类统计流量，跳过底层重复上报消除双倍计费。
        if (listenNativeEventChannel) return;
        final sent = _asInt(event['sentBytes']);
        final recv = _asInt(event['receivedBytes']);
        final cat = TrafficCategory.fromStorage(
          _lanNullableTrimmedString(event['category']),
        );
        if (sent > 0) {
          _emitTraffic(
            direction: TrafficDirection.upload,
            category: cat,
            bytes: sent,
          );
        }
        if (recv > 0) {
          _emitTraffic(
            direction: TrafficDirection.download,
            category: cat,
            bytes: recv,
          );
        }
    }
  }

  void _ingestInboundWireBytes(Uint8List data, {String? sourcePeerId}) {
    try {
      final decoded = jsonDecode(utf8.decode(data));
      if (decoded is! Map) return;
      final kind = _lanTrimmedString(decoded['frameKind']);
      if (kind == 'co_view' && decoded['encryptedSignal'] is Map) {
        final frameSpaceId = _lanNullableTrimmedString(decoded['spaceId']);
        if (_config == null ||
            (frameSpaceId != null && frameSpaceId != _config!.spaceId)) {
          return;
        }
        final envelope = EncryptedCoViewEnvelope.tryFromJson(
          Map<Object?, Object?>.from(decoded['encryptedSignal'] as Map),
        );
        if (envelope != null) {
          unawaited(
            _decryptAndIngestCoView(
              envelope,
              signalId: _lanNullableTrimmedString(decoded['signalId']),
              sentAtMs: _asInt(decoded['sentAtMs']),
              ttlMs: _asInt(decoded['ttlMs']),
            ),
          );
        }
        return;
      }
      if (kind == 'envelopes' && decoded['envelopes'] is List) {
        for (final item in decoded['envelopes'] as List) {
          if (item is Map) {
            try {
              _ingestEnvelope(
                SyncEnvelopeV1.fromJson(<String, dynamic>{
                  for (final entry in item.entries)
                    entry.key.toString(): entry.value,
                }),
              );
            } catch (_) {
              // 隔离单条损坏信封
            }
          }
        }
        return;
      }
      if (kind == 'space_unbound') {
        if (_config == null ||
            LanAddressGuard.hasForbiddenPayloadMarker(decoded)) {
          return;
        }
        final frameSpaceId = _lanNullableTrimmedString(decoded['spaceId']);
        if (frameSpaceId != null && frameSpaceId != _config!.spaceId) {
          return;
        }
        final frameHash = _lanNullableTrimmedString(
          decoded['spaceIdHash'],
        )?.toLowerCase();
        final expectedHash = SyncCryptoHelper.lanSpaceIdHash(_config!.spaceId);
        if (frameHash != null &&
            frameHash.isNotEmpty &&
            frameHash != expectedHash) {
          return;
        }
        unawaited(
          _handleInboundSpaceUnboundFrame(<String, Object?>{
            for (final entry in decoded.entries)
              entry.key.toString(): entry.value,
          }),
        );
        return;
      }
      if (_mediaKinds.contains(kind)) {
        if (sourcePeerId != null) _queueMediaFrame(sourcePeerId, kind, decoded, data.length);
        return;
      }
      if (kind == 'blob_get' || kind == 'blob_resume_query' || kind == 'blob_resume_reply') {
        if (sourcePeerId != null && decoded['sealed'] is Map && decoded.length == 2) {
          unawaited(_receiveSealedControlFrame(sourcePeerId, kind, decoded['sealed'] as Map));
        }
        return;
      }
      if (kind == 'blob_has_query' || kind == 'blob_has_reply') {
        if (sourcePeerId != null && decoded['sealed'] is Map && decoded.length == 2) {
          unawaited(_receiveProof(sourcePeerId, kind, decoded['sealed'] as Map));
        }
        return;
      }
      if (kind == 'sync_hello') {
        final spaceId = _lanNullableTrimmedString(decoded['spaceId']);
        if (_config == null ||
            (spaceId != null && spaceId != _config!.spaceId)) {
          return;
        }
        if (LanAddressGuard.hasForbiddenPayloadMarker(decoded)) return;
        final senderDeviceId =
            _lanNullableTrimmedString(decoded['senderDeviceId']) ??
            sourcePeerId ??
            '';
        if (senderDeviceId.isEmpty || senderDeviceId == _config!.deviceId) {
          return;
        }
        final rawKnown = decoded['knownOpIds'];
        final knownIds = <String>{};
        if (rawKnown is List) {
          for (final item in rawKnown) {
            if (knownIds.length >= 2048) break;
            if (item is String) {
              final clean = item.trim();
              if (clean.isNotEmpty &&
                  clean.length <= 128 &&
                  !LanAddressGuard.containsVaultOrTraversal(clean)) {
                knownIds.add(clean);
              }
            }
          }
        }
        final stateDigest = LanAddressGuard.sanitizeStateDigest(
          decoded['stateDigest'],
        );
        final supportsFilteredCheckpoint = _lanBool(
          decoded['supportsFilteredCheckpoint'],
          fallback: false,
        );
        final rawReconcileId = _lanNullableTrimmedString(
          decoded['reconcileId'],
        );
        final safeReconcileId =
            (rawReconcileId != null &&
                rawReconcileId.length <= 96 &&
                !LanAddressGuard.containsVaultOrTraversal(rawReconcileId))
            ? rawReconcileId
            : null;
        final event = LanSyncHelloEvent(
          peerId: senderDeviceId,
          knownOpIds: Set<String>.unmodifiable(knownIds),
          stateDigest: stateDigest,
          supportsFilteredCheckpoint: supportsFilteredCheckpoint,
          reconcileId: safeReconcileId,
          receivedAtMs: _nowMsProvider(),
        );
        if (!_disposed) {
          _syncHelloController.add(event);
        }
        final eventHandler = onPeerSyncHelloEvent;
        if (eventHandler != null) {
          unawaited(eventHandler(event));
        }
        final handler = onPeerSyncHelloReceived;
        if (handler != null) {
          unawaited(handler(senderDeviceId, knownIds));
        }
        return;
      }
      if (kind == 'pair_ack' && decoded['receipt'] is Map) {
        if (_config == null) return;
        final rawReceipt = decoded['receipt'] as Map;
        final map = <String, dynamic>{
          for (final entry in rawReceipt.entries)
            entry.key.toString(): entry.value,
        };
        if (LanAddressGuard.hasForbiddenPayloadMarker(decoded) ||
            LanAddressGuard.hasForbiddenPayloadMarker(map)) {
          return;
        }
        final frameChallenge = _lanTrimmedString(decoded['challengeCode']);
        final frameMac = _lanTrimmedString(decoded['ackMac']);
        if (frameChallenge.isNotEmpty &&
            _lanTrimmedString(map['challengeCode']).isEmpty) {
          map['challengeCode'] = frameChallenge;
        }
        if (frameMac.isNotEmpty && _lanTrimmedString(map['ackMac']).isEmpty) {
          map['ackMac'] = frameMac;
        }
        final receiptSpaceId =
            _lanNullableTrimmedString(map['spaceId']) ??
            _lanNullableTrimmedString(decoded['spaceId']) ??
            '';
        if (receiptSpaceId.isEmpty ||
            !LanAddressGuard.isSafeIdentifier(receiptSpaceId) ||
            receiptSpaceId != _config!.spaceId) {
          return;
        }
        final guard = _expectedPairingAckGuard;
        // V112-P0-07 / R1-S-05：严格 Fail-Closed，未建立配对守卫时绝不放行任何 pair_ack 帧。
        if (guard == null) {
          return;
        }
        final now = _nowMsProvider();
        if (now >= guard.expiresAtMs) {
          _expectedPairingAckGuard = null;
          return;
        }
        final challenge = _lanTrimmedString(map['challengeCode']);
        final ackMac = _lanTrimmedString(map['ackMac']);
        final partnerId = _lanTrimmedString(map['partnerMemberId']);
        final partnerPub = _lanTrimmedString(map['partnerPublicKeyB64']);
        if (receiptSpaceId != guard.spaceId ||
            challenge.isEmpty ||
            challenge != guard.challengeCode ||
            ackMac.isEmpty) {
          return;
        }
        if (guard.spaceKeyMaterial.isNotEmpty) {
          final macOk = SyncCryptoHelper.verifyPairingReceiptMac(
            spaceKeyMaterial: guard.spaceKeyMaterial,
            spaceId: receiptSpaceId,
            challengeCode: challenge,
            partnerMemberId: partnerId,
            partnerPublicKeyB64: partnerPub,
            actualMac: ackMac,
          );
          if (!macOk) {
            return;
          }
          if (!_disposed) {
            _inboundPairingAckController.add(map);
          }
          return;
        }
        // 冷启零明文态（guard.spaceKeyMaterial 为空）：异步调用原生 Keystore 验签，失败或插件不可用一律静默丢弃。
        unawaited(
          _verifyPairingAckViaNativeAndEmit(
            map: map,
            spaceId: receiptSpaceId,
            challengeCode: challenge,
            partnerMemberId: partnerId,
            partnerPublicKeyB64: partnerPub,
            ackMac: ackMac,
          ),
        );
      }
    } catch (_) {
      // 忽略损坏帧，绝不崩溃
    }
  }

  Future<void> _verifyPairingAckViaNativeAndEmit({
    required Map<String, dynamic> map,
    required String spaceId,
    required String challengeCode,
    required String partnerMemberId,
    required String partnerPublicKeyB64,
    required String ackMac,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'verifyPairingReceiptMac',
        <String, Object?>{
          'spaceId': spaceId,
          'challengeCode': challengeCode,
          'partnerMemberId': partnerMemberId,
          'partnerPublicKeyB64': partnerPublicKeyB64,
          'ackMac': ackMac,
        },
      );
      if (_disposed || !_lanBool(raw?['verified'])) return;
      final currentGuard = _expectedPairingAckGuard;
      if (currentGuard == null ||
          _nowMsProvider() >= currentGuard.expiresAtMs ||
          currentGuard.spaceId != spaceId ||
          currentGuard.challengeCode != challengeCode) {
        return;
      }
      _inboundPairingAckController.add(map);
    } on MissingPluginException {
      // Fail-Closed：无原生验签通道时静默丢弃
    } on PlatformException {
      // Fail-Closed：原生验签异常时静默丢弃
    } catch (_) {
      // Fail-Closed：任何异常均静默丢弃
    }
  }

  Future<void> _handleInboundSpaceUnboundFrame(
    Map<String, Object?> decoded,
  ) async {
    final cfg = _config;
    if (_disposed || cfg == null) return;
    final initiatorMemberId = _lanTrimmedString(decoded['initiatorMemberId']);
    final initiatorDisplayName = _lanTrimmedString(
      decoded['initiatorDisplayName'],
    );
    final unboundAtMs = _asInt(
      decoded['unboundAtMs'],
      fallback: _nowMsProvider(),
    );
    final reason = _lanTrimmedString(
      decoded['reason'],
      fallback: RemoteUnbindSignal.errorCodeSpaceUnbound,
    );
    final unbindProof = _lanTrimmedString(decoded['unbindProof']);
    final verified = await _verifyInboundUnbindProof(
      spaceId: cfg.spaceId,
      unboundByMemberId: initiatorMemberId,
      unboundAtMs: unboundAtMs,
      unbindProof: unbindProof,
    );
    if (_disposed || _config == null || _config!.spaceId != cfg.spaceId) {
      return;
    }
    if (verified) {
      _emitRemoteUnbindSignal(
        spaceId: cfg.spaceId,
        initiatorMemberId: initiatorMemberId,
        initiatorDisplayName: initiatorDisplayName,
        unboundAtMs: unboundAtMs,
        viaOfflineTombstone: false,
        statusCode: RemoteUnbindSignal.httpStatusGone,
        reason: reason,
        verifiedCryptographically: true,
      );
      unawaited(disconnect());
    } else {
      _recordUnverifiedUnbind(
        spaceId: cfg.spaceId,
        initiatorMemberId: initiatorMemberId,
        initiatorDisplayName: initiatorDisplayName,
        unboundAtMs: unboundAtMs,
        viaOfflineTombstone: false,
        reason: 'UNVERIFIED_SPACE_UNBOUND',
      );
    }
  }

  void _deliverVerifiedInboundBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List rawBytes,
  }) {
    if (_disposed || _config == null) return;
    final key = '${tier.storageValue}:$blobHash';
    _lastBlobChunkActivityAtMsByCacheKey.remove(key);
    _recordKnownRemoteBlob(key);
    _putReceivedBlobCache(key, rawBytes);
    final waiters = _pendingBlobDownloads.remove(key);
    if (waiters != null) {
      for (final waiter in waiters) {
        if (!waiter.isCompleted) {
          waiter.complete(SyncBlobTransferResult(
            ok: true, blobHash: blobHash, tier: tier, encryptedBytes: rawBytes,
            bytesTransferred: rawBytes.length,
          ));
        }
      }
    }
    _emitTraffic(
      direction: TrafficDirection.download,
      category: tier.trafficCategory,
      bytes: rawBytes.length,
    );
    if (!_disposed) {
      _inboundBlobController.add(
        InboundLanBlobPacket(
          spaceId: _config!.spaceId,
          blobHash: blobHash,
          tier: tier,
          encryptedBytes: rawBytes,
        ),
      );
    }
  }

  void _evictStaleBlobChunkAssemblies(int nowMs) {
    final staleIds = <String>[];
    for (final entry in _inboundBlobChunks.entries) {
      if (nowMs - entry.value.lastUpdatedAtMs > _blobChunkAssemblyIdleTtlMs) {
        staleIds.add(entry.key);
      }
    }
    for (final id in staleIds) {
      final removed = _inboundBlobChunks.remove(id);
      if (removed != null) {
        _inboundBlobChunksTotalBytes = max(
          0,
          _inboundBlobChunksTotalBytes - removed.receivedBytes,
        );
      }
    }
  }

  bool _evictOldestOtherBlobChunkAssembly({String? excludeTransferId}) {
    String? victimKey;
    int? victimUpdatedAt;
    for (final entry in _inboundBlobChunks.entries) {
      if (excludeTransferId != null && entry.key == excludeTransferId) {
        continue;
      }
      if (victimUpdatedAt == null ||
          entry.value.lastUpdatedAtMs < victimUpdatedAt) {
        victimKey = entry.key;
        victimUpdatedAt = entry.value.lastUpdatedAtMs;
      }
    }
    if (victimKey == null) return false;
    final evicted = _inboundBlobChunks.remove(victimKey);
    if (evicted != null) {
      _inboundBlobChunksTotalBytes = max(
        0,
        _inboundBlobChunksTotalBytes - evicted.receivedBytes,
      );
    }
    return true;
  }

  void _ingestInboundBlobChunkPart(Map<Object?, Object?> decoded, String? sourcePeerId) {
    final cfg = _config;
    if (_disposed || cfg == null) return;
    final spaceId = _lanTrimmedString(decoded['spaceId']);
    if (spaceId.isNotEmpty && spaceId != cfg.spaceId) return;
    final transferId = _lanTrimmedString(decoded['transferId']);
    if (!LanAddressGuard.isSafeIdentifier(transferId)) return;
    final tier = SyncBlobTier.fromStorage(
      _lanNullableTrimmedString(decoded['tier']),
    );
    final hash = LanAddressGuard.normalizeBlobKeyForTier(
      _lanTrimmedString(decoded['blobHash']),
      tier,
    );
    if (!LanAddressGuard.isValidBlobKeyForTier(hash, tier)) return;
    final cipherSha = _lanTrimmedString(decoded['cipherSha256']).toLowerCase();
    if (!LanAddressGuard.isValidBlobHash(cipherSha)) return;
    final partIndex = _asInt(decoded['partIndex'], fallback: -1);
    final totalParts = _asInt(decoded['totalParts'], fallback: 0);
    final totalBytes = _asInt(decoded['totalBytes'], fallback: 0);
    if (totalParts <= 0 ||
        totalParts > _maxBlobChunkParts ||
        partIndex < 0 ||
        partIndex >= totalParts ||
        totalBytes < 28 ||
        totalBytes > _cipherLimit(tier)) {
      return;
    }
    final chunkBytes = decoded['verifiedChunk'];
    if (chunkBytes is! Uint8List || chunkBytes.isEmpty || chunkBytes.length > totalBytes) return;

    final nowMs = _nowMsProvider();
    _evictStaleBlobChunkAssemblies(nowMs);

    var assembly = _inboundBlobChunks[transferId];
    if (assembly == null) {
      while (_inboundBlobChunks.length >= _maxConcurrentBlobChunkAssemblies) {
        if (!_evictOldestOtherBlobChunkAssembly()) break;
      }
      assembly = _InboundBlobChunkAssembly(
        transferId: transferId,
        spaceId: cfg.spaceId,
        blobHash: hash,
        tier: tier,
        totalParts: totalParts,
        totalBytes: totalBytes,
        cipherSha256: cipherSha,
        createdAtMs: nowMs,
        sourcePeerId: sourcePeerId,
      );
      _inboundBlobChunks[transferId] = assembly;
    } else {
      if (assembly.sourcePeerId != sourcePeerId ||
          assembly.blobHash != hash ||
          assembly.tier != tier ||
          assembly.totalParts != totalParts ||
          assembly.totalBytes != totalBytes ||
          assembly.cipherSha256 != cipherSha) {
        return;
      }
    }

    final existingPart = assembly.parts[partIndex];
    final deltaBytes = chunkBytes.length - (existingPart?.length ?? 0);
    if (assembly.receivedBytes + deltaBytes > assembly.totalBytes) {
      // 单会话字节超过声明总长，判定异常并丢弃
      final removed = _inboundBlobChunks.remove(transferId);
      if (removed != null) {
        _inboundBlobChunksTotalBytes = max(
          0,
          _inboundBlobChunksTotalBytes - removed.receivedBytes,
        );
      }
      return;
    }
    // R2-P1-NET-03：按最旧非己会话淘汰，彻底消除并发双大图时 oldestKey == transferId 触发的淘汰活锁。
    while (_inboundBlobChunksTotalBytes + deltaBytes >
        _maxTotalBlobChunkAssemblyBytes) {
      if (!_evictOldestOtherBlobChunkAssembly(excludeTransferId: transferId)) {
        break;
      }
    }
    if (_inboundBlobChunksTotalBytes + deltaBytes >
        _maxTotalBlobChunkAssemblyBytes) {
      return;
    }

    assembly.parts[partIndex] = chunkBytes;
    assembly.receivedBytes += deltaBytes;
    assembly.lastUpdatedAtMs = nowMs;
    _inboundBlobChunksTotalBytes += deltaBytes;
    _lastBlobChunkActivityAtMsByCacheKey[assembly.cacheKey] = nowMs;

    if (assembly.endReceived && assembly.parts.length == assembly.totalParts) {
      _tryFinalizeBlobChunkAssembly(transferId);
    }
  }

  void _ingestInboundBlobChunkEnd(Map<Object?, Object?> decoded, String? sourcePeerId) {
    final cfg = _config;
    if (_disposed || cfg == null) return;
    final spaceId = _lanTrimmedString(decoded['spaceId']);
    if (spaceId.isNotEmpty && spaceId != cfg.spaceId) return;
    final transferId = _lanTrimmedString(decoded['transferId']);
    if (!LanAddressGuard.isSafeIdentifier(transferId)) return;
    final cipherSha = _lanTrimmedString(decoded['cipherSha256']).toLowerCase();
    final totalParts = _asInt(decoded['totalParts'], fallback: 0);
    final totalBytes = _asInt(decoded['totalBytes'], fallback: 0);
    final nowMs = _nowMsProvider();
    _evictStaleBlobChunkAssemblies(nowMs);

    var assembly = _inboundBlobChunks[transferId];
    if (assembly == null) {
      // R2-P1-NET-03：允许乱序先到 blob_chunk_end 时预创建 endReceived=true 的占位会话，待全部分片补齐后自动完成重组。
      final tier = SyncBlobTier.fromStorage(
        _lanNullableTrimmedString(decoded['tier']),
      );
      final hash = LanAddressGuard.normalizeBlobKeyForTier(
        _lanTrimmedString(decoded['blobHash']),
        tier,
      );
      if (!LanAddressGuard.isValidBlobKeyForTier(hash, tier) ||
          !LanAddressGuard.isValidBlobHash(cipherSha) ||
          totalParts <= 0 ||
          totalParts > _maxBlobChunkParts ||
          totalBytes < 28 ||
          totalBytes > _cipherLimit(tier)) {
        return;
      }
      while (_inboundBlobChunks.length >= _maxConcurrentBlobChunkAssemblies) {
        if (!_evictOldestOtherBlobChunkAssembly()) break;
      }
      assembly = _InboundBlobChunkAssembly(
        transferId: transferId,
        spaceId: cfg.spaceId,
        blobHash: hash,
        tier: tier,
        totalParts: totalParts,
        totalBytes: totalBytes,
        cipherSha256: cipherSha,
        createdAtMs: nowMs,
        sourcePeerId: sourcePeerId,
      )..endReceived = true;
      _inboundBlobChunks[transferId] = assembly;
      _lastBlobChunkActivityAtMsByCacheKey[assembly.cacheKey] = nowMs;
      return;
    }
    if (sourcePeerId != assembly.sourcePeerId ||
        cipherSha != assembly.cipherSha256 ||
        totalParts != assembly.totalParts ||
        totalBytes != assembly.totalBytes) {
      return;
    }
    assembly.endReceived = true;
    assembly.lastUpdatedAtMs = nowMs;
    _lastBlobChunkActivityAtMsByCacheKey[assembly.cacheKey] = nowMs;
    if (assembly.parts.length == assembly.totalParts) {
      _tryFinalizeBlobChunkAssembly(transferId);
    }
  }

  void _tryFinalizeBlobChunkAssembly(String transferId) {
    final assembly = _inboundBlobChunks.remove(transferId);
    if (assembly == null) return;
    _inboundBlobChunksTotalBytes = max(
      0,
      _inboundBlobChunksTotalBytes - assembly.receivedBytes,
    );
    if (assembly.parts.length != assembly.totalParts) return;

    final combined = Uint8List(assembly.totalBytes);
    var offset = 0;
    for (var i = 0; i < assembly.totalParts; i++) {
      final part = assembly.parts[i];
      if (part == null || offset + part.length > assembly.totalBytes) {
        return;
      }
      combined.setRange(offset, offset + part.length, part);
      offset += part.length;
    }
    if (offset != assembly.totalBytes || combined.length < 28) return;

    final actualCipherSha = SyncCryptoHelper.sha256BytesHex(combined);
    if (!SyncCryptoHelper.constantTimeEquals(
      utf8.encode(actualCipherSha),
      utf8.encode(assembly.cipherSha256),
    )) {
      return;
    }
    if (verifyBlobHashAsCipherSha256 &&
        LanAddressGuard.isValidBlobHash(assembly.blobHash) &&
        !SyncCryptoHelper.constantTimeEquals(
          utf8.encode(actualCipherSha),
          utf8.encode(assembly.blobHash),
        )) {
      return;
    }
    _deliverVerifiedInboundBlob(
      blobHash: assembly.blobHash,
      tier: assembly.tier,
      rawBytes: combined,
    );
  }

  Future<void> _serveInboundBlobRequest(
    String blobHash,
    SyncBlobTier tier, {
    String? targetPeerId,
    bool fresh = false,
  }) async {
    if (_disposed || _config == null) return;
    final resolver = onResolveLocalEncryptedBlob;
    Uint8List? encrypted;
    if (resolver != null) {
      final source = _config;
      final scope = jsonEncode([_config!.spaceId, targetPeerId, blobHash, tier.storageValue]);
      encrypted = await resolver(blobHash, tier);
      if (persistentResume && (tier == SyncBlobTier.original || tier == SyncBlobTier.motion)) {
        // Always reauthorize the source. A new AEAD nonce would invalidate every saved part.
        if (encrypted == null || !identical(source, _config) || _disposed) return;
        if (!fresh && _lastServedOriginal?.scope == scope) encrypted = _lastServedOriginal!.bytes;
        _lastServedOriginal = (tier == SyncBlobTier.motion || encrypted.length > maxSingleFrameBlobBytes) ? (scope: scope, bytes: encrypted) : null;
      }
    }
    if (tier == SyncBlobTier.motion && encrypted == null) return;
    encrypted ??= _getReceivedBlobCache('${tier.storageValue}:$blobHash');
    if (encrypted == null ||
        encrypted.length < 28 ||
        encrypted.length > _cipherLimit(tier)) {
      return;
    }
    final cipherSha256 = SyncCryptoHelper.sha256BytesHex(encrypted);
    final effectivePeerId = (targetPeerId != null && targetPeerId.isNotEmpty)
        ? targetPeerId
        : _singleConnectedPeerIdOrNull;

    if (tier == SyncBlobTier.motion || encrypted.length > maxSingleFrameBlobBytes) {
      try {
        await _sendChunkedBlobFrames(
          blobHash: blobHash,
          tier: tier,
          encryptedBytes: encrypted,
          cipherSha256: cipherSha256,
          targetPeerId: effectivePeerId,
        );
      } catch (_) {
        // 回传失败静默忽略，由对端按需重试
      }
      return;
    }

    try {
      await _sendMediaFrame(effectivePeerId, 'blob_response', {
        'blobHash': blobHash,
        'tier': tier.storageValue,
        'cipherSha256': cipherSha256,
      }, encrypted);
    } catch (_) {
      // 回传失败静默忽略，由对端按需重试
    }
  }

  /// 向发起方局域网临时监听发送带 `challengeCode` 与 `ackMac` 验签字段的配对回执帧（支持多候选 IP 回退与 `CLOCK_SKEW` 显式透传）。
  Future<bool> sendPairingAckFrame({
    required String spaceId,
    required String host,
    required int port,
    required String localDeviceId,
    required Map<String, dynamic> receiptJson,
    List<String> candidateHosts = const <String>[],
    String challengeCode = '',
    String ackMac = '',
    String? pairingToken,
  }) async {
    if (_disposed ||
        !LanAddressGuard.isSafeIdentifier(spaceId) ||
        port < 1024 ||
        port > 65535) {
      return false;
    }
    final hostsToTry = LanAddressGuard.rankCandidateHosts(
      <String>[host, ...candidateHosts],
      localLanIps: _localLanIps,
    );
    if (hostsToTry.isEmpty) return false;

    final effectivePairingToken =
        _lanNullableTrimmedString(pairingToken) ??
        _lanNullableTrimmedString(_config?.extra['pairingToken']);
    if (!_isSafePairingToken(effectivePairingToken)) {
      return false;
    }
    final mergedReceipt = Map<String, dynamic>.from(receiptJson);
    if (LanAddressGuard.hasForbiddenPayloadMarker(mergedReceipt)) {
      return false;
    }
    final effectiveChallenge = challengeCode.trim().isNotEmpty
        ? challengeCode.trim()
        : _lanTrimmedString(mergedReceipt['challengeCode']);
    final effectiveMac = ackMac.trim().isNotEmpty
        ? ackMac.trim()
        : _lanTrimmedString(mergedReceipt['ackMac']);
    if (effectiveChallenge.isNotEmpty) {
      mergedReceipt['challengeCode'] = effectiveChallenge;
    }
    if (effectiveMac.isNotEmpty) {
      mergedReceipt['ackMac'] = effectiveMac;
    }

    final spaceIdHash = SyncCryptoHelper.lanSpaceIdHash(spaceId);
    final frameBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'frameKind': 'pair_ack',
          'spaceId': spaceId,
          if (effectiveChallenge.isNotEmpty)
            'challengeCode': effectiveChallenge,
          if (effectiveMac.isNotEmpty) 'ackMac': effectiveMac,
          'receipt': mergedReceipt,
        }),
      ),
    );
    LanClockSkewException? pendingClockSkew;

    for (final targetHost in hostsToTry) {
      try {
        final peerRaw = await _channel.invokeMapMethod<Object?, Object?>(
          'connectLanPeer',
          <String, Object?>{
            'spaceId': spaceId,
            'spaceIdHash': spaceIdHash,
            'localDeviceId': localDeviceId,
            'host': targetHost,
            'port': port,
            'pairingToken': ?effectivePairingToken,
          },
        );
        final skew = _extractClockSkewInfo(map: peerRaw);
        if (skew.isClockSkew) {
          _recordClockSkewDiagnostic(
            host: targetHost,
            port: port,
            serverTsMs: skew.serverTsMs,
          );
          pendingClockSkew = LanClockSkewException(
            host: targetHost,
            port: port,
            serverTsMs: skew.serverTsMs,
            localTsMs: _nowMsProvider(),
          );
          continue;
        }
        if (!_lanBool(peerRaw?['ok'])) {
          _lastConnectError =
              _lanNullableTrimmedString(peerRaw?['errorMessage']) ??
              _lanNullableTrimmedString(peerRaw?['errorCode']) ??
              '发送配对回执到 $targetHost:$port 失败';
          continue;
        }
        final peerId = _lanNullableTrimmedString(peerRaw?['peerId']);
        final sent = await _channel.invokeMapMethod<Object?, Object?>(
          'sendLanFrame',
          <String, Object?>{
            'spaceId': spaceId,
            if (peerId != null && peerId.isNotEmpty) 'peerId': peerId,
            'frameKind': 'pair_ack',
            'payloadBytes': frameBytes,
          },
        );
        final ok = _lanBool(sent?['ok']);
        if (ok &&
            _serverRunning &&
            _config?.spaceId == spaceId &&
            peerId != null &&
            peerId.isNotEmpty) {
          _recordConnectedPeer(peerId);
          _connected = true;
          _hasClockSkewError = false;
          _lastConnectError = null;
          _setState(SyncTransportConnectionState.connected);
        }
        if (ok) return true;
      } on PlatformException catch (e) {
        final skew = _extractClockSkewInfo(exception: e);
        if (skew.isClockSkew) {
          _recordClockSkewDiagnostic(
            host: targetHost,
            port: port,
            serverTsMs: skew.serverTsMs,
          );
          pendingClockSkew = LanClockSkewException(
            host: targetHost,
            port: port,
            serverTsMs: skew.serverTsMs,
            localTsMs: _nowMsProvider(),
          );
          continue;
        }
        _lastConnectError = e.message?.trim().isNotEmpty == true
            ? e.message!.trim()
            : e.code;
      } catch (_) {
        // 继续尝试下一个候选地址
      }
    }

    if (pendingClockSkew != null) {
      throw pendingClockSkew;
    }
    return false;
  }

  void _ingestEnvelope(SyncEnvelopeV1 env) {
    if (_config == null ||
        env.spaceId != _config!.spaceId ||
        !LanAddressGuard.isSafeEnvelope(env)) {
      return;
    }
    final wireBytes = env.estimatedWireBytes;
    if (wireBytes > _maxInboundBufferBytes) {
      recordInboundRejection(env);
      onInboundGapRecorded?.call(this);
      return;
    }
    // R1-S-04：入站缓冲区硬设 256 条与 32 MiB 预算上限，按 FIFO 淘汰旧项防 OOM DoS。
    // 若被淘汰项曾经投影/处理失败，或因 32 MiB 字节预算压力淘汰且尚未处理成功，
    // 立即记入缺口并通知 Store 持久化待核对标志；已记录拒收的旧项淘汰时不重复递增版本。
    var recordedGapOnEviction = false;
    while (_inboundBuffer.isNotEmpty &&
        (_inboundBuffer.length >= _maxInboundBufferEnvelopes ||
            _inboundBufferBytes + wireBytes > _maxInboundBufferBytes)) {
      final evictedByByteBudget =
          _inboundBufferBytes + wireBytes > _maxInboundBufferBytes;
      final evicted = _inboundBuffer.removeAt(0);
      _inboundBufferBytes = max(
        0,
        _inboundBufferBytes - evicted.estimatedWireBytes,
      );
      final alreadyRecorded = _recordedRejectionInbound[evicted] == true;
      final failedProcessing = _failedInbound[evicted] == true;
      final unprocessed = _processedInbound[evicted] != true;
      if (!alreadyRecorded &&
          (failedProcessing || (evictedByByteBudget && unprocessed))) {
        recordInboundRejection(evicted);
        recordedGapOnEviction = true;
      }
    }
    if (recordedGapOnEviction) {
      onInboundGapRecorded?.call(this);
    }
    _inboundBuffer.add(env);
    _inboundBufferBytes += wireBytes;
    _emitTraffic(
      direction: TrafficDirection.download,
      category: TrafficCategory.opLog,
      bytes: wireBytes,
    );
    _inboundEnvelopeController.add(env);
  }

  bool _recordAndCheckCoViewReplay({
    required String authenticatedEnvelopeId,
    required String authenticatedCipherFingerprint,
    required int authenticatedSentAtMs,
    required bool requirePositiveSentAtMs,
    int? ttlMs,
    required CoViewState state,
  }) {
    final cleanFingerprint = authenticatedCipherFingerprint.trim();
    final cleanEnvelopeId = authenticatedEnvelopeId.trim();
    if (cleanFingerprint.isEmpty) {
      return false;
    }
    if (requirePositiveSentAtMs &&
        (cleanEnvelopeId.isEmpty || authenticatedSentAtMs <= 0)) {
      return false;
    }
    final cipherReplayKey = 'c:$cleanFingerprint';
    if (_seenCoViewSignalIds.contains(cipherReplayKey) ||
        (cleanEnvelopeId.isNotEmpty &&
            _seenCoViewSignalIds.contains('id:$cleanEnvelopeId'))) {
      return false;
    }
    final effectiveSender = state.effectiveSenderDeviceId;
    final leaderKey = '$effectiveSender|${state.sessionId}';
    final lastTs = _lastCoViewUpdatedAtByLeader[leaderKey];
    if (lastTs != null && state.updatedAtMs < lastTs) {
      return false;
    }
    // R1-P0-06：已验签通道内的同屏信令按对端相对时钟偏移基线校验新鲜度，
    // 既避免离线平板与手机相差几分钟就把同屏帧全部误丢，又严格拦截超出相对窗口的陈旧重放帧。
    if (authenticatedSentAtMs > 0) {
      final nowMs = _nowMsProvider();
      final safeTtl = (ttlMs != null && ttlMs > 0) ? ttlMs : 60000;
      final maxWindowMs = max(safeTtl * 5, 60000);
      final observedOffsetMs = nowMs - authenticatedSentAtMs;
      final baselineOffsetMs = _coViewClockOffsetBySender[effectiveSender];
      if (baselineOffsetMs == null) {
        if (observedOffsetMs.abs() > _maxToleratedCoViewInitialSkewMs) {
          return false;
        }
        _coViewClockOffsetBySender[effectiveSender] = observedOffsetMs;
      } else {
        final relativeAgeMs = observedOffsetMs - baselineOffsetMs;
        if (relativeAgeMs > maxWindowMs) {
          return false;
        }
        // 当新帧显示更低传输延迟（observedOffset 更小）且在合理范围内时，平滑校准该发送端时钟基线。
        if (observedOffsetMs < baselineOffsetMs &&
            (baselineOffsetMs - observedOffsetMs) <= maxWindowMs) {
          _coViewClockOffsetBySender.remove(effectiveSender);
          _coViewClockOffsetBySender[effectiveSender] = observedOffsetMs;
        } else {
          _coViewClockOffsetBySender.remove(effectiveSender);
          _coViewClockOffsetBySender[effectiveSender] = baselineOffsetMs;
        }
      }
      while (_coViewClockOffsetBySender.length > _maxCoViewLeaders) {
        _coViewClockOffsetBySender.remove(_coViewClockOffsetBySender.keys.first);
      }
    }
    _seenCoViewSignalIds.add(cipherReplayKey);
    if (cleanEnvelopeId.isNotEmpty) {
      _seenCoViewSignalIds.add('id:$cleanEnvelopeId');
    }
    while (_seenCoViewSignalIds.length > _maxSeenCoViewSignals) {
      _seenCoViewSignalIds.remove(_seenCoViewSignalIds.first);
    }
    _lastCoViewUpdatedAtByLeader.remove(leaderKey);
    _lastCoViewUpdatedAtByLeader[leaderKey] = state.updatedAtMs;
    while (_lastCoViewUpdatedAtByLeader.length > _maxCoViewLeaders) {
      _lastCoViewUpdatedAtByLeader.remove(_lastCoViewUpdatedAtByLeader.keys.first);
    }
    return true;
  }

  Future<void> _decryptAndIngestCoView(
    EncryptedCoViewEnvelope envelope, {
    String? signalId,
    int? sentAtMs,
    int? ttlMs,
  }) async {
    if (_disposed ||
        (!_connected && !_serverRunning) ||
        _config == null ||
        !envelope.isValidAesGcm) {
      return;
    }
    final resolvedEnvelopeId = envelope.envelopeId.trim().isNotEmpty
        ? envelope.envelopeId.trim()
        : (signalId?.trim() ?? '');
    final resolvedSentAtMs = envelope.sentAtMs > 0
        ? envelope.sentAtMs
        : (sentAtMs ?? 0);
    if (resolvedEnvelopeId.isEmpty || resolvedSentAtMs <= 0) return;
    final effectiveEnvelope =
        (resolvedEnvelopeId == envelope.envelopeId &&
            resolvedSentAtMs == envelope.sentAtMs)
        ? envelope
        : EncryptedCoViewEnvelope(
            keyVersion: envelope.keyVersion,
            nonceB64: envelope.nonceB64,
            ciphertextB64: envelope.ciphertextB64,
            authTagB64: envelope.authTagB64,
            aadB64: envelope.aadB64,
            senderMemberId: envelope.senderMemberId,
            senderDeviceId: envelope.senderDeviceId,
            envelopeId: resolvedEnvelopeId,
            sentAtMs: resolvedSentAtMs,
            algorithm: envelope.algorithm,
          );
    final sourceConfig = _config;
    final plainJson = coViewDecryptor != null
        ? await coViewDecryptor!(
            spaceId: _config!.spaceId,
            envelope: effectiveEnvelope,
          )
        : await NativeAesGcmCoViewCipher.decryptViaChannel(
            _channel,
            spaceId: _config!.spaceId,
            envelope: effectiveEnvelope,
          );
    if (_disposed || !identical(sourceConfig, _config) || plainJson == null || plainJson.isEmpty) return;
    try {
      final decoded = jsonDecode(plainJson);
      if (decoded is! Map) return;
      var state = CoViewState.fromJson(<String, dynamic>{
        for (final entry in decoded.entries)
          entry.key.toString(): entry.value,
      });
      final authSenderDev = effectiveEnvelope.senderDeviceId.trim();
      final authSenderMem = effectiveEnvelope.senderMemberId.trim();
      if (authSenderDev.isNotEmpty &&
          state.signalSenderDeviceId?.trim() != authSenderDev) {
        state = state.copyWith(signalSenderDeviceId: authSenderDev);
      }
      // R1-S-05 / R1-S-10：防重放严格绑定经过 AEAD 验签的密文指纹 + envelopeId 与认证时间戳，严禁信任外层明文。
      final cipherFingerprint = SyncCryptoHelper.sha256Hex(
        '$authSenderDev|${effectiveEnvelope.nonceB64}|${effectiveEnvelope.authTagB64}|${effectiveEnvelope.ciphertextB64}',
      );
      if (!_recordAndCheckCoViewReplay(
        authenticatedEnvelopeId: effectiveEnvelope.envelopeId,
        authenticatedCipherFingerprint: cipherFingerprint,
        authenticatedSentAtMs: effectiveEnvelope.sentAtMs,
        requirePositiveSentAtMs: coViewDecryptor == null,
        ttlMs: ttlMs,
        state: state,
      )) {
        return;
      }
      if (decoded.containsKey('flip_state') || decoded.containsKey('flip_face') ||
          decoded.containsKey('voice_cue') || decoded.containsKey('pin_cue') ||
          decoded.containsKey('heart_burst')) {
        final offset = _coViewClockOffsetBySender[authSenderDev] ?? 0;
        final cue = CoViewBackCue.decode(decoded, activePhotoId: state.activePhotoId,
          signalId: effectiveEnvelope.envelopeId, ageMs: _nowMsProvider() - effectiveEnvelope.sentAtMs - offset);
        if (cue == null || !state.isFollowing ||
            (!cue.isReaction && (authSenderDev != state.leaderDeviceId ||
            authSenderMem != state.leaderMemberId)) || authSenderDev.isEmpty || authSenderMem.isEmpty ||
            (state.updatedAtMs - effectiveEnvelope.sentAtMs).abs() > CoViewBackCue.ttlMs) { return; }
        state = state.copyWith(backCue: cue);
      }
      _ingestCoView(
        state,
        authenticatedSenderMemberId: authSenderMem,
        authenticatedSenderDeviceId: authSenderDev,
        envelopeId: effectiveEnvelope.envelopeId,
        sentAtMs: effectiveEnvelope.sentAtMs > 0
            ? effectiveEnvelope.sentAtMs
            : state.updatedAtMs,
      );
    } catch (_) {
      // 损坏或伪造帧静默丢弃
    }
  }

  void _ingestCoView(
    CoViewState state, {
    String authenticatedSenderMemberId = '',
    String authenticatedSenderDeviceId = '',
    String envelopeId = '',
    int sentAtMs = 0,
  }) {
    if (LanAddressGuard.containsVaultOrTraversal(state.activeAlbumId) ||
        LanAddressGuard.containsVaultOrTraversal(state.activePhotoId) ||
        LanAddressGuard.containsVaultOrTraversal(state.sessionId)) {
      return;
    }
    final sanitizedDanmaku = state.activeDanmaku
        .where(
          (d) =>
              !LanAddressGuard.containsVaultOrTraversal(d.text) &&
              !LanAddressGuard.containsVaultOrTraversal(d.photoId),
        )
        .toList(growable: false);
    final safeState = sanitizedDanmaku.length == state.activeDanmaku.length
        ? state
        : state.copyWith(activeDanmaku: sanitizedDanmaku, backCue: state.backCue);
    final bytes = utf8.encode(jsonEncode(safeState.toJson())).length;
    _emitTraffic(
      direction: TrafficDirection.download,
      category: TrafficCategory.coViewSignal,
      bytes: bytes,
    );
    _inboundCoViewController.add(safeState);
    _authenticatedCoViewController.add(
      AuthenticatedCoViewSignal(
        state: safeState,
        authenticatedSenderMemberId: authenticatedSenderMemberId,
        authenticatedSenderDeviceId: authenticatedSenderDeviceId,
        envelopeId: envelopeId,
        sentAtMs: sentAtMs,
      ),
    );
  }

  void _updateDiscoveredPeers(List<Object?> rawPeers) {
    final now = _nowMsProvider();
    final safePeers = <SyncPeerPresence>[];
    for (final item in rawPeers) {
      if (item is! Map) continue;
      final host = _lanNullableTrimmedString(item['host']);
      final port = _asInt(item['port']);
      if (host != null && !LanAddressGuard.isAllowedLanAddress(host)) {
        continue;
      }
      final rawCandidates = SyncTransportConfig.parseLanCandidateHosts(
        item['candidateHosts'],
      );
      final safeCandidates = <String>[
        for (final candidate in rawCandidates)
          if (LanAddressGuard.isAllowedLanAddress(candidate) &&
              candidate != host)
            candidate,
      ];
      final deviceId =
          _lanNullableTrimmedString(item['deviceId']) ??
          _lanNullableTrimmedString(item['peerId']) ??
          '';
      if (!LanAddressGuard.isSafeIdentity(deviceId)) continue;
      safePeers.add(
        SyncPeerPresence(
          deviceId: deviceId,
          memberId: _lanTrimmedString(item['memberId'], fallback: 'partner'),
          deviceName:
              _lanNullableTrimmedString(item['deviceName']) ??
              _lanNullableTrimmedString(item['serviceName']) ??
              '伴侣设备',
          host: host,
          port: port > 0 ? port : null,
          candidateHosts: List<String>.unmodifiable(safeCandidates),
          discoveredAtMs: _asInt(item['discoveredAtMs'], fallback: now),
          isOnline: _lanBool(item['isOnline'], fallback: true),
        ),
      );
    }
    _peers = List<SyncPeerPresence>.unmodifiable(safePeers);
    if (!_disposed) {
      _peersController.add(_peers);
    }
    if (autoConnectDiscoveredPeers && _serverRunning && _config != null) {
      _scheduleAutoConnectForDiscoveredPeers(safePeers, now);
    }
  }

  void _scheduleSinglePeerReconnectTimer(String peerId, int delayMs) {
    if (_disposed || !_serverRunning || !autoConnectDiscoveredPeers) return;
    if (_connectedPeerIds.contains(peerId)) return;
    if (_peerReconnectTimers.containsKey(peerId)) return;
    final attempts = _peerReconnectAttempts[peerId] ?? 0;
    if (attempts > _maxAutoReconnectTimerAttempts) return;
    final safeDelayMs = max(1, delayMs);
    _peerReconnectTimers[peerId] = Timer(
      Duration(milliseconds: safeDelayMs),
      () {
        _peerReconnectTimers.remove(peerId);
        if (_disposed ||
            !_serverRunning ||
            !autoConnectDiscoveredPeers ||
            _connectedPeerIds.contains(peerId)) {
          return;
        }
        SyncPeerPresence? target;
        for (final p in _peers) {
          if (p.deviceId.trim() == peerId) {
            target = p;
            break;
          }
        }
        if (target == null || !target.isOnline) return;
        final scheduledAt = _peerNextConnectAllowedAtMs[peerId] ?? 0;
        final effectiveNow = max(_nowMsProvider(), scheduledAt);
        _scheduleAutoConnectForDiscoveredPeers(
          <SyncPeerPresence>[target],
          effectiveNow,
        );
      },
    );
  }

  void _scheduleAutoConnectForDiscoveredPeers(
    List<SyncPeerPresence> peers,
    int nowMs,
  ) {
    final cfg = _config;
    if (cfg == null || _disposed || !_serverRunning) return;
    final baseDelayMs = max(1, peerReconnectBaseDelay.inMilliseconds);
    final maxDelayMs = max(baseDelayMs, maxPeerReconnectDelay.inMilliseconds);
    for (final peer in peers) {
      final peerId = peer.deviceId.trim();
      final host = peer.host?.trim();
      final port = peer.port;
      if (peerId.isEmpty ||
          peerId == cfg.deviceId ||
          host == null ||
          host.isEmpty ||
          port == null ||
          port < 1024 ||
          !peer.isOnline) {
        continue;
      }
      if (_connectedPeerIds.contains(peerId) ||
          _inFlightPeerConnectIds.contains(peerId) ||
          _clockSkewBlockedPeerIds.contains(peerId)) {
        continue;
      }
      final nextAllowedAt = _peerNextConnectAllowedAtMs[peerId] ?? 0;
      if (nowMs < nextAllowedAt) {
        _scheduleSinglePeerReconnectTimer(peerId, nextAllowedAt - nowMs);
        continue;
      }

      _cancelPeerReconnectTimer(peerId);
      _inFlightPeerConnectIds.add(peerId);
      unawaited(
        () async {
          try {
            final ok = await connectToPeer(
              host: host,
              port: port,
              candidateHosts: peer.candidateHosts,
              peerIdHint: peerId,
            );
            if (!ok && !_disposed && _serverRunning) {
              final attempts = (_peerReconnectAttempts[peerId] ?? 0) + 1;
              _peerReconnectAttempts[peerId] = attempts;
              final shift = min(attempts - 1, 5);
              final backoffMs = min(baseDelayMs * (1 << shift), maxDelayMs);
              _peerNextConnectAllowedAtMs[peerId] =
                  _nowMsProvider() + backoffMs;
              _scheduleSinglePeerReconnectTimer(peerId, backoffMs);
            }
          } on LanClockSkewException {
            // R2-P1-NET-06：时钟偏移属于明确配置异常，立即停止退避重试并切换 error 态提示用户校准时间。
            if (!_disposed) {
              _clockSkewBlockedPeerIds.add(peerId);
              _cancelPeerReconnectTimer(peerId);
              _peerReconnectAttempts.remove(peerId);
              _peerNextConnectAllowedAtMs.remove(peerId);
              if (!hasConnectedPeer) {
                _connected = false;
                _setState(SyncTransportConnectionState.error);
              }
            }
          } catch (_) {
            if (!_disposed && _serverRunning) {
              final attempts = (_peerReconnectAttempts[peerId] ?? 0) + 1;
              _peerReconnectAttempts[peerId] = attempts;
              final shift = min(attempts - 1, 5);
              final backoffMs = min(baseDelayMs * (1 << shift), maxDelayMs);
              _peerNextConnectAllowedAtMs[peerId] =
                  _nowMsProvider() + backoffMs;
              _scheduleSinglePeerReconnectTimer(peerId, backoffMs);
            }
          } finally {
            _inFlightPeerConnectIds.remove(peerId);
          }
        }(),
      );
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed || _disposing) return;
    _disposing = true;
    await disconnect();
    _cancelAllPeerReconnectTimers();
    _serverRunning = false;
    _completeAllPendingBlobDownloads();
    _failAllRecoverableQueries();
    _clearInboundBlobChunkAssemblies();
    _inboundBuffer.clear();
    _inboundBufferBytes = 0;
    _receivedBlobCache.clear();
    _receivedBlobCacheBytes = 0;
    _knownRemoteBlobHashes.clear();
    _seenCoViewSignalIds.clear();
    _lastCoViewUpdatedAtByLeader.clear();
    _coViewClockOffsetBySender.clear();
    _expectedPairingAckGuard = null;
    _lastUnverifiedUnbindSignal = null;
    onBlobUploadProgress = null;
    onBlobDownloadProgress = null;
    _lastServedOriginal = null;
    _resumeOffsets.clear();
    _retried.clear();
    _resumableBlobUploads.clear();
    _disposed = true;
    await _stateController.close();
    await _inboundEnvelopeController.close();
    await _inboundCoViewController.close();
    await _authenticatedCoViewController.close();
    await _trafficController.close();
    await _peersController.close();
    await _remoteUnbindController.close();
    await _unverifiedUnbindController.close();
    await _authDiagnosticController.close();
    await _inboundBlobController.close();
    await _inboundPairingAckController.close();
    await _peerConnectionController.close();
    await _networkChangedController.close();
    await _syncHelloController.close();
  }

  static int _asInt(Object? raw, {int fallback = 0}) =>
      _lanFiniteInt(raw, fallback: fallback);

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;
}
