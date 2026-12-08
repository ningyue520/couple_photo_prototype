import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/couple_space_model.dart';
import 'couple_sync_protocol.dart';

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
  static final RegExp _sha256HexRegex = RegExp(r'^[0-9a-fA-F]{64}$');
  static final RegExp _safeVoiceFileRegex = RegExp(
    r'^[A-Za-z0-9._-]{1,128}\.(m4a|aac|wav|ogg|opus)$',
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

  /// 校验 CAS 密文块 SHA-256 十六进制摘要。
  static bool isValidBlobHash(String? hash) {
    if (hash == null) return false;
    final trimmed = hash.trim();
    if (containsVaultOrTraversal(trimmed)) return false;
    return _sha256HexRegex.hasMatch(trimmed);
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

  /// 规范化媒体键：图片类统一小写；语音文件名保留合法原名（不破坏磁盘文件名匹配）。
  static String normalizeBlobKeyForTier(String raw, SyncBlobTier tier) {
    final trimmed = raw.trim();
    if (tier == SyncBlobTier.voiceNote && !isValidBlobHash(trimmed)) {
      return trimmed;
    }
    return trimmed.toLowerCase();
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
        !isSafeIdentifier(envelope.senderMemberId) ||
        !isSafeIdentifier(envelope.senderDeviceId)) {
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

/// ¥0 同城局域网毫秒级实时传输适配器（桥接原生 `couple_photo_prototype/couple_sync` 通道）。
///
/// 原生通道方法对齐 `CoupleSyncChannelController`：
/// - `startLanDiscoveryAndServer` / `stopLanService` / `getLocalLanAddress`
/// - `connectLanPeer` / `sendLanFrame` / `listDiscoveredPeers` / `buildPairingQrPayload`
/// - 事件通道 `couple_photo_prototype/couple_sync_events`（生产 `LanRealtimeTransport.live()` 默认启用）。
class LanRealtimeTransport
    implements
        CoupleSyncTransport,
        CoupleSyncUnbindSignaling,
        CoupleSyncUnbindPublisher,
        CoupleSyncAuthenticatedCoViewSignaling {
  LanRealtimeTransport({
    MethodChannel? channel,
    EventChannel? eventChannel,
    int Function()? nowMsProvider,
    this.coViewEncryptor,
    this.coViewDecryptor,
    this.serviceType = '_withyousync._tcp.',
    this.chunkSizeBytes = 64 * 1024,
    this.listenNativeEventChannel = false,
    bool? autoConnectDiscoveredPeers,
    this.verifyBlobHashAsCipherSha256 = false,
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
    int Function()? nowMsProvider,
    CoViewSignalEncryptor? coViewEncryptor,
    CoViewSignalDecryptor? coViewDecryptor,
    bool verifyBlobHashAsCipherSha256 = false,
  }) {
    return LanRealtimeTransport(
      channel: channel,
      eventChannel: eventChannel,
      nowMsProvider: nowMsProvider,
      coViewEncryptor: coViewEncryptor,
      coViewDecryptor: coViewDecryptor,
      listenNativeEventChannel: true,
      autoConnectDiscoveredPeers: true,
      verifyBlobHashAsCipherSha256: verifyBlobHashAsCipherSha256,
    );
  }

  final MethodChannel _channel;
  final EventChannel _eventChannel;
  final int Function() _nowMsProvider;
  final CoViewSignalEncryptor? coViewEncryptor;
  final CoViewSignalDecryptor? coViewDecryptor;
  final String serviceType;
  final int chunkSizeBytes;
  final bool listenNativeEventChannel;
  final bool autoConnectDiscoveredPeers;
  final bool verifyBlobHashAsCipherSha256;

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
  final StreamController<InboundLanBlobPacket> _inboundBlobController =
      StreamController<InboundLanBlobPacket>.broadcast();
  final StreamController<Map<String, dynamic>> _inboundPairingAckController =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<LanPeerConnectionEvent> _peerConnectionController =
      StreamController<LanPeerConnectionEvent>.broadcast();

  StreamSubscription<Object?>? _eventSubscription;
  SyncTransportConnectionState _connectionState =
      SyncTransportConnectionState.disconnected;
  SyncTransportConfig? _config;
  bool _connected = false;
  bool _serverRunning = false;
  bool _disposed = false;
  int _boundPort = 0;
  String? _boundHost;
  String? _boundPairingToken;
  String? _connectedPeerId;
  int _localCursorSeq = 0;
  int _coViewSignalSeq = 0;
  String? _lastConnectError;
  String? _lastGateway;
  List<String> _localLanIps = const <String>[];
  bool _isLikelyEmulatorNat = false;

  static const int _maxKnownRemoteBlobs = 4096;
  static const int _maxReceivedBlobCacheEntries = 96;
  static const int _maxReceivedBlobCacheBytes = 24 * 1024 * 1024;
  static const int _maxInboundBufferEnvelopes = 256;
  static const int _maxInboundBufferBytes = 32 * 1024 * 1024;
  static const int _maxSeenCoViewSignals = 512;
  static const int _maxCoViewLeaders = 64;

  final List<SyncEnvelopeV1> _inboundBuffer = <SyncEnvelopeV1>[];
  int _inboundBufferBytes = 0;
  final LinkedHashSet<String> _knownRemoteBlobHashes = LinkedHashSet<String>();
  final LinkedHashMap<String, Uint8List> _receivedBlobCache =
      LinkedHashMap<String, Uint8List>();
  int _receivedBlobCacheBytes = 0;
  final Map<String, List<Completer<Uint8List?>>> _pendingBlobDownloads =
      <String, List<Completer<Uint8List?>>>{};
  final LinkedHashSet<String> _connectedPeerIds = LinkedHashSet<String>();
  final Set<String> _inFlightPeerConnectIds = <String>{};
  final Map<String, int> _peerReconnectAttempts = <String, int>{};
  final Map<String, int> _peerNextConnectAllowedAtMs = <String, int>{};
  final LinkedHashSet<String> _seenCoViewSignalIds = LinkedHashSet<String>();
  final LinkedHashMap<String, int> _lastCoViewUpdatedAtByLeader =
      LinkedHashMap<String, int>();
  List<SyncPeerPresence> _peers = const <SyncPeerPresence>[];

  /// 收到对端 `blob_get` 请求时的本地密文查询钩子（供 `CoupleLibraryBridge` 注入）。
  Future<Uint8List?> Function(String blobHash, SyncBlobTier tier)?
      onResolveLocalEncryptedBlob;

  /// 收到对端 `sync_hello` 互拉请求时的回调（供 `CoupleSpaceStore` 补发对端缺失的共享层 Op）。
  Future<void> Function(String peerId, Set<String> peerKnownOpIds)?
      onPeerSyncHelloReceived;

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
  String? get lastConnectError => _lastConnectError;
  String? get lastGateway => _lastGateway;
  List<String> get localLanIps => _localLanIps;
  bool get isLikelyEmulatorNat => _isLikelyEmulatorNat;
  List<SyncPeerPresence> get currentDiscoveredPeers => _peers;
  Set<String> get connectedPeerIds => Set<String>.unmodifiable(_connectedPeerIds);

  /// 仅 1 台对端在线时保留定向 `peerId` 兼容既有单对端链路；
  /// 当 0 台或 2+ 台设备同时在线时省略 `peerId`，触发原生 `broadcastFrame` 覆盖全部已连设备。
  String? get _singleConnectedPeerIdOrNull =>
      _connectedPeerIds.length == 1 ? _connectedPeerIds.first : null;

  bool get isServerRunning => _serverRunning;
  bool get serverRunning => _serverRunning;
  bool get hasConnectedPeer => _connectedPeerIds.isNotEmpty;
  Set<String> get knownRemoteBlobHashes =>
      Set<String>.unmodifiable(_knownRemoteBlobHashes);
  Stream<InboundLanBlobPacket> get inboundBlobs =>
      _inboundBlobController.stream;
  Stream<Map<String, dynamic>> get inboundPairingAcks =>
      _inboundPairingAckController.stream;
  Stream<LanPeerConnectionEvent> get peerConnectionEvents =>
      _peerConnectionController.stream;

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

  bool _recordConnectedPeer(String? peerId) {
    final clean = peerId?.trim();
    if (clean == null || clean.isEmpty) return false;
    final wasAlreadyConnected = _connectedPeerIds.contains(clean);
    _connectedPeerIds.remove(clean);
    _connectedPeerIds.add(clean);
    _connectedPeerId = clean;
    _peerReconnectAttempts.remove(clean);
    _peerNextConnectAllowedAtMs.remove(clean);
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
      _peerReconnectAttempts.remove(clean);
      _peerNextConnectAllowedAtMs.remove(clean);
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
    _inboundBuffer.clear();
    _inboundBufferBytes = 0;
    _knownRemoteBlobHashes.clear();
    _receivedBlobCache.clear();
    _receivedBlobCacheBytes = 0;
    _completeAllPendingBlobDownloads();
    _connectedPeerIds.clear();
    _connectedPeerId = null;
    _boundPairingToken = null;
    _inFlightPeerConnectIds.clear();
    _peerReconnectAttempts.clear();
    _peerNextConnectAllowedAtMs.clear();
    _seenCoViewSignalIds.clear();
    _lastCoViewUpdatedAtByLeader.clear();
    _expectedPairingAckGuard = null;
    _localCursorSeq = 0;
    _peers = const <SyncPeerPresence>[];
    if (!_disposed) {
      _peersController.add(_peers);
    }
  }

  void _detachNativeEventChannelSafely() {
    final sub = _eventSubscription;
    _eventSubscription = null;
    if (sub == null) return;
    unawaited(sub.cancel().catchError((Object _) {}));
  }

  Future<void> _rollbackServerStart() async {
    _connected = false;
    _connectedPeerId = null;
    _connectedPeerIds.clear();
    _detachNativeEventChannelSafely();
    if (_serverRunning) {
      _serverRunning = false;
      try {
        await _channel.invokeMethod<Object?>('stopLanService');
      } on MissingPluginException {
        // 无插件环境静默收尾
      } on PlatformException {
        // 回滚失败不抛出崩溃
      }
    }
  }

  /// 查询本机真实局域网私网 IP 与已绑定端口（绝不唤醒网络监听）。
  Future<({String host, int port, bool serverRunning})>
  queryLocalLanAddress() async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'getLocalLanAddress',
      );
      final host = _lanTrimmedString(raw?['host'], fallback: _boundHost ?? '');
      final port = _asInt(raw?['port'], fallback: _boundPort);
      final running = _lanBool(raw?['serverRunning'], fallback: _serverRunning);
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
    String reason = RemoteUnbindSignal.errorCodeSpaceUnbound,
    bool verifiedCryptographically = false,
  }) {
    if (_disposed || spaceId.trim().isEmpty) return;
    _remoteUnbindController.add(
      RemoteUnbindSignal(
        spaceId: spaceId.trim(),
        initiatorMemberId: initiatorMemberId,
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

  bool _isSpaceUnboundMap(Map<Object?, Object?>? raw) {
    if (raw == null) return false;
    final code = _lanNullableTrimmedString(raw['errorCode'])?.toUpperCase();
    if (code == 'UNVERIFIED_SPACE_UNBOUND' ||
        _lanBool(raw['unverifiedSpaceUnbound'])) {
      return false;
    }
    if (raw.containsKey('spaceUnbound') && !_lanBool(raw['spaceUnbound'])) {
      return false;
    }
    if (_lanBool(raw['spaceUnbound'])) return true;
    return code == RemoteUnbindSignal.errorCodeSpaceUnbound;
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
    if (_disposed) return false;

    if (!LanAddressGuard.isSafeIdentifier(config.spaceId) ||
        !LanAddressGuard.isSafeIdentifier(config.memberId) ||
        !LanAddressGuard.isSafeIdentifier(config.deviceId)) {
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

    final pairingToken = _lanNullableTrimmedString(
      config.extra['pairingToken'],
    );
    if (!_isSafePairingToken(pairingToken)) {
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    final previousSpaceId = _config?.spaceId;
    if (previousSpaceId != null && previousSpaceId != config.spaceId) {
      _resetSpaceScopedState();
    }

    final canReuseRunningServer =
        _serverRunning &&
        previousSpaceId == config.spaceId &&
        pairingToken == _boundPairingToken;
    _config = config;
    if (!hasConnectedPeer) {
      _setState(SyncTransportConnectionState.connecting);
    }

    try {
      _lastConnectError = null;
      // V11.7：先轻量探测原生通道是否已挂载（只读 0 副作用），避免无插件测试环境触发 EventChannel 的 FlutterError.reportError；
      // 确认插件在线后，严格先挂载原生 EventChannel 再启动服务端与发现，消除早期 lan_peers / lan_peer_connected 丢事件竞态。
      if (listenNativeEventChannel && _eventSubscription == null) {
        final preflight = await _channel.invokeMapMethod<Object?, Object?>(
          'getLocalLanAddress',
        );
        _ingestLocalNetworkDiagnosticsFromMap(preflight);
        _attachNativeEventChannel();
      }
      final spaceIdHash = SyncCryptoHelper.lanSpaceIdHash(config.spaceId);
      if (!canReuseRunningServer) {
        final preferredLocalPort = _asInt(config.extra['localLanPort']);
        final safePreferredPort =
            (preferredLocalPort >= 1024 && preferredLocalPort <= 65535)
            ? preferredLocalPort
            : 0;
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
            'pairingToken': ?pairingToken,
          },
        );
        final started = _lanBool(serverRaw?['ok'], fallback: serverRaw != null);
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
        _boundPort = _asInt(serverRaw?['port'], fallback: 0);
        _serverRunning = true;
        _boundPairingToken = pairingToken;
        _ingestLocalNetworkDiagnosticsFromMap(serverRaw);
        final rawBoundHost =
            _lanNullableTrimmedString(serverRaw?['host']) ??
            _lanNullableTrimmedString(serverRaw?['boundHost']);
        if (rawBoundHost != null &&
            LanAddressGuard.isAllowedLanAddress(rawBoundHost)) {
          _boundHost = rawBoundHost;
        }
      }

      if (targetHost != null &&
          targetHost.isNotEmpty &&
          targetPort != null &&
          targetPort >= 1024) {
        Map<Object?, Object?>? peerRaw;
        try {
          peerRaw = await _channel.invokeMapMethod<Object?, Object?>(
            'connectLanPeer',
            <String, Object?>{
              'spaceId': config.spaceId,
              'spaceIdHash': spaceIdHash,
              'localDeviceId': config.deviceId,
              'host': targetHost,
              'port': targetPort,
              'pairingToken': ?pairingToken,
            },
          );
        } on PlatformException catch (e) {
          final detailsMap = e.details is Map
              ? Map<Object?, Object?>.from(e.details as Map)
              : null;
          final upperCode = e.code.trim().toUpperCase();
          final isUnverifiedUnbound =
              upperCode == 'UNVERIFIED_SPACE_UNBOUND' ||
              _lanBool(detailsMap?['unverifiedSpaceUnbound']) ||
              (detailsMap != null &&
                  detailsMap.containsKey('spaceUnbound') &&
                  !_lanBool(detailsMap['spaceUnbound']));
          final isUnboundException =
              !isUnverifiedUnbound &&
              (upperCode == RemoteUnbindSignal.errorCodeSpaceUnbound ||
                  _isSpaceUnboundMap(detailsMap));
          if (isUnboundException) {
            await _rollbackServerStart();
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
          // V11.7 关键止血：非 410 的直连旧端口失败绝不调用 _rollbackServerStart() 杀掉本机监听，
          // 保持本机 ServerSocket 与 NSD+UDP 发现引擎存活等待伴侣互连。
          _lastConnectError =
              e.message?.trim().isNotEmpty == true ? e.message!.trim() : e.code;
          peerRaw = null;
        }
        if (peerRaw != null) {
          if (_isSpaceUnboundMap(peerRaw)) {
            await _rollbackServerStart();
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
          final peerOk = _lanBool(peerRaw['ok'], fallback: true);
          if (!peerOk) {
            // 非 410 SPACE_UNBOUND 的普通直连失败：保留本机监听与发现存活，仅记诊断信息并降级等待态。
            _lastConnectError =
                _lanNullableTrimmedString(peerRaw['errorMessage']) ??
                _lanNullableTrimmedString(peerRaw['errorCode']) ??
                '上次地址 $targetHost:$targetPort 暂不可达，已保持本机监听等待发现';
          } else {
            final resolvedPeerId =
                _lanNullableTrimmedString(peerRaw['peerId']) ??
                'lan_${targetHost}_$targetPort';
            _recordConnectedPeer(resolvedPeerId);
            final handshakeSent = _asInt(peerRaw['bytesSent']);
            final handshakeRecv = _asInt(peerRaw['bytesReceived']);
            if (handshakeSent > 0) {
              _emitTraffic(
                direction: TrafficDirection.upload,
                category: TrafficCategory.handshake,
                bytes: handshakeSent,
                endpointSummary: 'lan://$targetHost:$targetPort',
              );
            }
            if (handshakeRecv > 0) {
              _emitTraffic(
                direction: TrafficDirection.download,
                category: TrafficCategory.handshake,
                bytes: handshakeRecv,
                endpointSummary: 'lan://$targetHost:$targetPort',
              );
            }
          }
        }
      }

      // 启动完成后主动拉取一次 listDiscoveredPeers，对齐原生已发现/已连通对端快照。
      await refreshDiscoveredPeers(triggerRescan: false);

      // 严格拆分 serverRunning 与 hasConnectedPeer：仅当真实连上对端时才置 connected，
      // 0 对端仅起监听保持 connecting 待连线态，彻底杜绝假连通。
      if (hasConnectedPeer) {
        _connected = true;
        _setState(SyncTransportConnectionState.connected);
      } else {
        _connected = false;
        _setState(SyncTransportConnectionState.connecting);
      }
      return true;
    } on MissingPluginException {
      await _rollbackServerStart();
      _setState(SyncTransportConnectionState.disconnected);
      return false;
    } on PlatformException catch (e) {
      _lastConnectError =
          e.message?.trim().isNotEmpty == true ? e.message!.trim() : e.code;
      await _rollbackServerStart();
      _setState(SyncTransportConnectionState.error);
      return false;
    }
  }

  /// 主动同步一次原生已发现设备列表；当 `triggerRescan == true` 时同时触发一轮 UDP 广播 + 热点网关探测与 NSD 刷新。
  Future<List<SyncPeerPresence>> refreshDiscoveredPeers({
    bool triggerRescan = true,
  }) async {
    if (_disposed || !_serverRunning) return _peers;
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
    if (raw == null || _disposed) return _peers;
    _ingestLocalNetworkDiagnosticsFromMap(raw);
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
      for (final item in rawConnected) {
        final pid = _lanNullableTrimmedString(item);
        if (pid != null && LanAddressGuard.isSafeIdentifier(pid)) {
          _recordConnectedPeer(pid);
        }
      }
    }
    final rawPeers = raw['peers'] ?? raw['discoveredPeers'];
    if (rawPeers is List) {
      _updateDiscoveredPeers(rawPeers);
    }
    return _peers;
  }

  void _ingestLocalNetworkDiagnosticsFromMap(Map<Object?, Object?>? raw) {
    if (raw == null) return;
    final gw = _lanNullableTrimmedString(raw['gateway']);
    if (gw != null && LanAddressGuard.isAllowedLanAddress(gw)) {
      _lastGateway = gw;
    } else if (raw.containsKey('gateway')) {
      _lastGateway = null;
    }
    final rawIps = raw['allLanIps'];
    if (rawIps is List) {
      final ips = <String>[];
      for (final item in rawIps) {
        final ip = _lanNullableTrimmedString(item);
        if (ip != null &&
            LanAddressGuard.isAllowedLanAddress(ip) &&
            !ips.contains(ip)) {
          ips.add(ip);
        }
      }
      _localLanIps = List<String>.unmodifiable(ips);
    }
    if (raw['isLikelyEmulatorNat'] is bool) {
      _isLikelyEmulatorNat = raw['isLikelyEmulatorNat'] as bool;
    }
  }

  void _attachNativeEventChannel() {
    _eventSubscription?.cancel();
    _eventSubscription = _eventChannel.receiveBroadcastStream().listen(
      (Object? event) {
        if (event is Map) {
          handleNativeEvent(<String, Object?>{
            for (final entry in event.entries)
              entry.key.toString(): entry.value,
          });
        }
      },
      onError: (_) {
        // 无插件或流断开时不崩溃，交由状态检查恢复
      },
    );
  }

  /// 主动连接由 NSD/火漆二维码发现的局域网伴侣设备（带严格私网 IP 白名单校验与 `pairingToken` 透传）。
  Future<bool> connectToPeer({
    required String host,
    required int port,
    String? peerIdHint,
    String? pairingToken,
  }) async {
    if (_disposed || (!_connected && !_serverRunning) || _config == null) {
      return false;
    }
    if (!LanAddressGuard.isAllowedLanAddress(host)) return false;
    if (port < 1024 || port > 65535) return false;
    if (peerIdHint != null && !LanAddressGuard.isSafeIdentifier(peerIdHint)) {
      return false;
    }
    final effectivePairingToken =
        _lanNullableTrimmedString(pairingToken) ??
        _lanNullableTrimmedString(_config!.extra['pairingToken']);
    if (!_isSafePairingToken(effectivePairingToken)) {
      return false;
    }

    try {
      final spaceIdHash = SyncCryptoHelper.lanSpaceIdHash(_config!.spaceId);
      final peerRaw = await _channel.invokeMapMethod<Object?, Object?>(
        'connectLanPeer',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'spaceIdHash': spaceIdHash,
          'localDeviceId': _config!.deviceId,
          'host': host.trim(),
          'port': port,
          'peerIdHint': ?peerIdHint,
          'pairingToken': ?effectivePairingToken,
        },
      );
      if (_isSpaceUnboundMap(peerRaw)) {
        _emitRemoteUnbindSignal(
          spaceId: _config!.spaceId,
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
        return false;
      }
      final ok = _lanBool(peerRaw?['ok']);
      if (ok) {
        final resolvedPeerId =
            _lanNullableTrimmedString(peerRaw?['peerId']) ??
            peerIdHint ??
            'lan_${host.trim()}_$port';
        _connected = true;
        _setState(SyncTransportConnectionState.connected);
        _recordConnectedPeer(resolvedPeerId);
        final sent = _asInt(peerRaw?['bytesSent']);
        final recv = _asInt(peerRaw?['bytesReceived']);
        if (sent > 0) {
          _emitTraffic(
            direction: TrafficDirection.upload,
            category: TrafficCategory.handshake,
            bytes: sent,
            endpointSummary: 'lan://${host.trim()}:$port',
          );
        }
        if (recv > 0) {
          _emitTraffic(
            direction: TrafficDirection.download,
            category: TrafficCategory.handshake,
            bytes: recv,
            endpointSummary: 'lan://${host.trim()}:$port',
          );
        }
      }
      return ok;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 向局域网已连上的伴侣发送 `sync_hello` 互拉帧（仅携带本地已合入的 opId 集合，零明文业务数据）。
  Future<bool> sendSyncHello({
    required Set<String> knownOpIds,
    String? targetPeerId,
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
    final frameBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'protocolVersion': kCoupleSyncProtocolVersion,
          'frameKind': 'sync_hello',
          'spaceId': _config!.spaceId,
          'senderDeviceId': _config!.deviceId,
          'knownOpIds': safeOpIds,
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

  /// 生成 10 分钟有效期的局域网火漆扫码配对 JSON（桥接原生 `buildPairingQrPayload`）。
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
        },
      );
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
    final wasRunning = _connected || _serverRunning;
    final prevPeers = List<String>.of(_connectedPeerIds);
    _connected = false;
    _serverRunning = false;
    _boundPairingToken = null;
    _connectedPeerId = null;
    _connectedPeerIds.clear();
    _inFlightPeerConnectIds.clear();
    _peerReconnectAttempts.clear();
    _peerNextConnectAllowedAtMs.clear();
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
    _completeAllPendingBlobDownloads();
    _detachNativeEventChannelSafely();
    if (wasRunning) {
      try {
        await _channel.invokeMethod<Object?>('stopLanService');
      } on MissingPluginException {
        // 无插件环境静默收尾
      } on PlatformException {
        // 停止失败不影响状态收敛
      }
    }
    _setState(SyncTransportConnectionState.disconnected);
  }

  @override
  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes) async {
    if (_disposed || (!_connected && !_serverRunning) || _config == null) {
      return SyncPushResult.failure(
        errorCode: 'not_connected',
        errorMessage: '局域网实时通道尚未连接',
      );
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

    for (final env in envelopes) {
      if (env.spaceId != _config!.spaceId ||
          !LanAddressGuard.isSafeEnvelope(env)) {
        return SyncPushResult.failure(
          errorCode: 'vault_or_invalid_envelope',
          errorMessage: '拦截到非法或违反暗室隔离规则的信封',
        );
      }
    }

    final payloadJson = jsonEncode(<String, Object?>{
      'protocolVersion': kCoupleSyncProtocolVersion,
      'frameKind': 'envelopes',
      'spaceId': _config!.spaceId,
      'senderDeviceId': _config!.deviceId,
      'envelopes': envelopes.map((e) => e.toJson()).toList(growable: false),
    });
    final wireBytes = Uint8List.fromList(utf8.encode(payloadJson));

    _setState(SyncTransportConnectionState.syncing);
    try {
      final singlePeerId = _singleConnectedPeerIdOrNull;
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'sendLanFrame',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'peerId': ?singlePeerId,
          'frameKind': 'envelopes',
          'payloadBytes': wireBytes,
          'envelopeCount': envelopes.length,
        },
      );
      _setState(
        hasConnectedPeer
            ? SyncTransportConnectionState.connected
            : SyncTransportConnectionState.connecting,
      );

      final ok = _lanBool(raw?['ok']);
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
        acceptedCount: _asInt(raw?['acceptedCount'], fallback: envelopes.length),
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
      final consumedIds = slice.map((e) => e.envelopeId).toSet();
      _inboundBuffer.removeWhere((e) {
        if (consumedIds.contains(e.envelopeId)) {
          _inboundBufferBytes = max(0, _inboundBufferBytes - e.estimatedWireBytes);
          return true;
        }
        return false;
      });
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
    if (tier == SyncBlobTier.original &&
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

    try {
      final cipherSha256 = SyncCryptoHelper.sha256BytesHex(encryptedBytes);
      final Uint8List wireBytes = listenNativeEventChannel
          ? Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'frameKind': 'blob_put',
                  'spaceId': _config!.spaceId,
                  'blobHash': normalizedHash,
                  'tier': tier.storageValue,
                  'cipherSha256': cipherSha256,
                  'encryptedB64': base64Encode(encryptedBytes),
                }),
              ),
            )
          : encryptedBytes;
      final singlePeerId = _singleConnectedPeerIdOrNull;
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'sendLanFrame',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'peerId': ?singlePeerId,
          'frameKind': 'blob_put',
          'blobHash': normalizedHash,
          'tier': tier.storageValue,
          'payloadBytes': wireBytes,
          'chunkSizeBytes': chunkSizeBytes,
        },
      );
      final ok = _lanBool(raw?['ok']);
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

    Completer<Uint8List?>? asyncWaiter;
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
      final requestPayload = Uint8List.fromList(
        utf8.encode(
          jsonEncode(<String, Object?>{
            'frameKind': 'blob_get',
            'spaceId': _config!.spaceId,
            'blobHash': normalizedHash,
            'tier': tier.storageValue,
          }),
        ),
      );
      if (listenNativeEventChannel) {
        asyncWaiter = Completer<Uint8List?>();
        (_pendingBlobDownloads[cacheKey] ??= <Completer<Uint8List?>>[]).add(
          asyncWaiter,
        );
      }
      final singlePeerId = _singleConnectedPeerIdOrNull;
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'sendLanFrame',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'peerId': ?singlePeerId,
          'frameKind': 'blob_get',
          'blobHash': normalizedHash,
          'tier': tier.storageValue,
          'payloadBytes': requestPayload,
        },
      );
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
      if (ok && (data == null || data.isEmpty) && asyncWaiter != null) {
        data = await asyncWaiter.future.timeout(
          const Duration(seconds: 4),
          onTimeout: () => null,
        );
      }
      unregisterWaiter();
      if (!ok || data == null || data.isEmpty) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: _lanTrimmedString(raw?['errorCode'], fallback: 'not_found'),
          errorMessage: _lanNullableTrimmedString(raw?['errorMessage']),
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
    final plaintextJson = jsonEncode(state.toJson());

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
    if (encrypted == null || !encrypted.isValidAesGcm) {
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
      final running = _lanBool(raw?['running'], fallback: raw != null);
      final peersRaw = raw?['discoveredPeers'] ?? raw?['peers'];
      if (peersRaw is List) {
        _updateDiscoveredPeers(peersRaw);
      }
      final connectedPeersRaw = raw?['connectedPeers'];
      if (connectedPeersRaw is List) {
        for (final item in connectedPeersRaw) {
          final id = _lanNullableTrimmedString(item);
          if (id != null && LanAddressGuard.isSafeIdentifier(id)) {
            _recordConnectedPeer(id);
          }
        }
      }
      return running;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 向原生局域网通道登记已解绑空间墓碑（传 `spaceId` 供原生从 Keystore 派生 410 `X-WithYou-Unbind-Proof` 校验密钥，并保留 32-hex `spaceIdHash`）。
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
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'markSpaceUnboundTombstone',
        <String, Object?>{
          'spaceId': cleanSpaceId,
          'spaceIdHash': spaceIdHash,
          'recordedAtMs': unboundAtMs > 0 ? unboundAtMs : _nowMsProvider(),
        },
      );
      return _lanBool(raw?['ok'], fallback: raw != null);
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 处理来自 `EventChannel('couple_photo_prototype/couple_sync_events')` 或上层分发器的局域网事件。
  void handleNativeEvent(Map<String, Object?> event) {
    if (_disposed || _config == null) return;
    final type = _lanTrimmedString(event['type']);
    if (type == 'lan_space_unbound') {
      final eventCode = _lanNullableTrimmedString(
        event['errorCode'],
      )?.toUpperCase();
      if (eventCode == 'UNVERIFIED_SPACE_UNBOUND' ||
          _lanBool(event['unverifiedSpaceUnbound']) ||
          (event.containsKey('spaceUnbound') &&
              !_lanBool(event['spaceUnbound']))) {
        return;
      }
      final eventHash = _lanNullableTrimmedString(
        event['spaceIdHash'],
      )?.toLowerCase();
      final expectedHash = SyncCryptoHelper.lanSpaceIdHash(_config!.spaceId);
      if (eventHash != null &&
          eventHash.isNotEmpty &&
          eventHash != expectedHash) {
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
      if ((kind == 'blob_put' || kind == 'blob_response') &&
          decoded['blobHash'] is String &&
          decoded['encryptedB64'] is String) {
        final spaceId = _lanTrimmedString(decoded['spaceId']);
        if (_config == null ||
            (spaceId.isNotEmpty && spaceId != _config!.spaceId)) {
          return;
        }
        final tier = SyncBlobTier.fromStorage(
          _lanNullableTrimmedString(decoded['tier']),
        );
        final hash = LanAddressGuard.normalizeBlobKeyForTier(
          _lanTrimmedString(decoded['blobHash']),
          tier,
        );
        if (!LanAddressGuard.isValidBlobKeyForTier(hash, tier)) return;
        final rawBytes = Uint8List.fromList(
          base64Decode(_lanTrimmedString(decoded['encryptedB64'])),
        );
        if (rawBytes.length < 28) return;
        final expectedCipherSha = _lanNullableTrimmedString(
          decoded['cipherSha256'],
        )?.toLowerCase();
        if (expectedCipherSha != null) {
          if (!LanAddressGuard.isValidBlobHash(expectedCipherSha) ||
              !SyncCryptoHelper.constantTimeEquals(
                utf8.encode(SyncCryptoHelper.sha256BytesHex(rawBytes)),
                utf8.encode(expectedCipherSha),
              )) {
            return;
          }
        } else if (verifyBlobHashAsCipherSha256 &&
            LanAddressGuard.isValidBlobHash(hash)) {
          final actualCipherSha = SyncCryptoHelper.sha256BytesHex(rawBytes);
          if (!SyncCryptoHelper.constantTimeEquals(
            utf8.encode(actualCipherSha),
            utf8.encode(hash),
          )) {
            return;
          }
        }
        final key = '${tier.storageValue}:$hash';
        _recordKnownRemoteBlob(key);
        _putReceivedBlobCache(key, rawBytes);
        final waiters = _pendingBlobDownloads.remove(key);
        if (waiters != null) {
          for (final waiter in waiters) {
            if (!waiter.isCompleted) {
              waiter.complete(rawBytes);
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
              blobHash: hash,
              tier: tier,
              encryptedBytes: rawBytes,
            ),
          );
        }
        return;
      }
      if (kind == 'blob_get' && decoded['blobHash'] is String) {
        final spaceId = _lanNullableTrimmedString(decoded['spaceId']);
        if (_config == null ||
            (spaceId != null && spaceId != _config!.spaceId)) {
          return;
        }
        final tier = SyncBlobTier.fromStorage(
          _lanNullableTrimmedString(decoded['tier']),
        );
        final hash = LanAddressGuard.normalizeBlobKeyForTier(
          _lanTrimmedString(decoded['blobHash']),
          tier,
        );
        if (LanAddressGuard.isValidBlobKeyForTier(hash, tier)) {
          unawaited(
            _serveInboundBlobRequest(
              hash,
              tier,
              targetPeerId: sourcePeerId,
            ),
          );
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

  Future<void> _serveInboundBlobRequest(
    String blobHash,
    SyncBlobTier tier, {
    String? targetPeerId,
  }) async {
    if (_disposed || _config == null) return;
    final resolver = onResolveLocalEncryptedBlob;
    Uint8List? encrypted;
    if (resolver != null) {
      encrypted = await resolver(blobHash, tier);
    }
    encrypted ??= _getReceivedBlobCache('${tier.storageValue}:$blobHash');
    if (encrypted == null || encrypted.length < 28) return;
    final cipherSha256 = SyncCryptoHelper.sha256BytesHex(encrypted);
    final frameBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'frameKind': 'blob_response',
          'spaceId': _config!.spaceId,
          'blobHash': blobHash,
          'tier': tier.storageValue,
          'cipherSha256': cipherSha256,
          'encryptedB64': base64Encode(encrypted),
        }),
      ),
    );
    final effectivePeerId = (targetPeerId != null && targetPeerId.isNotEmpty)
        ? targetPeerId
        : _singleConnectedPeerIdOrNull;
    try {
      await _channel.invokeMapMethod<Object?, Object?>(
        'sendLanFrame',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'peerId': ?effectivePeerId,
          'frameKind': 'blob_response',
          'blobHash': blobHash,
          'tier': tier.storageValue,
          'payloadBytes': frameBytes,
        },
      );
    } catch (_) {
      // 回传失败静默忽略，由对端按需重试
    }
  }

  /// 向发起方局域网临时监听发送带 `challengeCode` 与 `ackMac` 验签字段的配对回执帧（防同网段伪造抢注）。
  Future<bool> sendPairingAckFrame({
    required String spaceId,
    required String host,
    required int port,
    required String localDeviceId,
    required Map<String, dynamic> receiptJson,
    String challengeCode = '',
    String ackMac = '',
    String? pairingToken,
  }) async {
    if (_disposed ||
        !LanAddressGuard.isSafeIdentifier(spaceId) ||
        !LanAddressGuard.isAllowedLanAddress(host) ||
        port < 1024 ||
        port > 65535) {
      return false;
    }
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
    try {
      final spaceIdHash = SyncCryptoHelper.lanSpaceIdHash(spaceId);
      final peerRaw = await _channel.invokeMapMethod<Object?, Object?>(
        'connectLanPeer',
        <String, Object?>{
          'spaceId': spaceId,
          'spaceIdHash': spaceIdHash,
          'localDeviceId': localDeviceId,
          'host': host,
          'port': port,
          'pairingToken': ?effectivePairingToken,
        },
      );
      if (!_lanBool(peerRaw?['ok'])) return false;
      final peerId = _lanNullableTrimmedString(peerRaw?['peerId']);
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
        _setState(SyncTransportConnectionState.connected);
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  void _ingestEnvelope(SyncEnvelopeV1 env) {
    if (_config == null ||
        env.spaceId != _config!.spaceId ||
        !LanAddressGuard.isSafeEnvelope(env)) {
      return;
    }
    final wireBytes = env.estimatedWireBytes;
    if (wireBytes > _maxInboundBufferBytes) {
      return;
    }
    // R1-S-04：入站缓冲区硬设 256 条与 32 MiB 预算上限，按 FIFO 淘汰旧项防 OOM DoS。
    while (_inboundBuffer.isNotEmpty &&
        (_inboundBuffer.length >= _maxInboundBufferEnvelopes ||
            _inboundBufferBytes + wireBytes > _maxInboundBufferBytes)) {
      final evicted = _inboundBuffer.removeAt(0);
      _inboundBufferBytes = max(
        0,
        _inboundBufferBytes - evicted.estimatedWireBytes,
      );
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
    if (authenticatedSentAtMs > 0) {
      final nowMs = _nowMsProvider();
      final safeTtl = (ttlMs != null && ttlMs > 0) ? ttlMs : 60000;
      final maxWindowMs = max(safeTtl * 5, 60000);
      if (nowMs - authenticatedSentAtMs > maxWindowMs) {
        return false;
      }
    }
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
    if (_disposed || plainJson == null || plainJson.isEmpty) return;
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
        : state.copyWith(activeDanmaku: sanitizedDanmaku);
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
      final deviceId =
          _lanNullableTrimmedString(item['deviceId']) ??
          _lanNullableTrimmedString(item['peerId']) ??
          '';
      if (!LanAddressGuard.isSafeIdentifier(deviceId)) continue;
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

  void _scheduleAutoConnectForDiscoveredPeers(
    List<SyncPeerPresence> peers,
    int nowMs,
  ) {
    final cfg = _config;
    if (cfg == null || _disposed || !_serverRunning) return;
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
          _inFlightPeerConnectIds.contains(peerId)) {
        continue;
      }
      final nextAllowedAt = _peerNextConnectAllowedAtMs[peerId] ?? 0;
      if (nowMs < nextAllowedAt) continue;

      _inFlightPeerConnectIds.add(peerId);
      unawaited(
        connectToPeer(
          host: host,
          port: port,
          peerIdHint: peerId,
        ).then((ok) {
          if (!ok && !_disposed) {
            final attempts = (_peerReconnectAttempts[peerId] ?? 0) + 1;
            _peerReconnectAttempts[peerId] = attempts;
            final shift = min(attempts - 1, 5);
            final backoffMs = min(1000 * (1 << shift), 30000);
            _peerNextConnectAllowedAtMs[peerId] = _nowMsProvider() + backoffMs;
          }
        }).whenComplete(() {
          _inFlightPeerConnectIds.remove(peerId);
        }),
      );
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    await disconnect();
    _serverRunning = false;
    _completeAllPendingBlobDownloads();
    _inboundBuffer.clear();
    _inboundBufferBytes = 0;
    _receivedBlobCache.clear();
    _receivedBlobCacheBytes = 0;
    _knownRemoteBlobHashes.clear();
    _seenCoViewSignalIds.clear();
    _lastCoViewUpdatedAtByLeader.clear();
    _expectedPairingAckGuard = null;
    _disposed = true;
    await _stateController.close();
    await _inboundEnvelopeController.close();
    await _inboundCoViewController.close();
    await _authenticatedCoViewController.close();
    await _trafficController.close();
    await _peersController.close();
    await _remoteUnbindController.close();
    await _inboundBlobController.close();
    await _inboundPairingAckController.close();
    await _peerConnectionController.close();
  }

  static int _asInt(Object? raw, {int fallback = 0}) =>
      _lanFiniteInt(raw, fallback: fallback);

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;
}
