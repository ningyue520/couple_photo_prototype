import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/couple_space_model.dart';
import '../../utils/sync_worker_isolate.dart';
import 'couple_sync_protocol.dart';
import 'lan_realtime_transport.dart';

String _davTrimmedString(Object? raw, {String fallback = ''}) {
  if (raw is String) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }
  return fallback;
}

String? _davNullableTrimmedString(Object? raw) {
  if (raw is String) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
  return null;
}

bool _davBool(Object? raw, {bool fallback = false}) {
  if (raw is bool) return raw;
  return fallback;
}

int _davFiniteInt(Object? raw, {int fallback = 0}) {
  if (raw is int) return raw;
  if (raw is num && raw.isFinite) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim()) ?? fallback;
  return fallback;
}

Uint8List? _davUint8List(Object? raw) {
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

/// 主流免费 WebDAV 预设描述（对齐 Android 原生 `WebDavSyncSpec.PRESETS`）。
@immutable
class WebDavProviderPreset {
  const WebDavProviderPreset({
    required this.id,
    required this.displayName,
    required this.defaultEndpointUrl,
    required this.defaultRootPath,
    required this.requiresAppPassword,
  });

  final String id;
  final String displayName;
  final String defaultEndpointUrl;
  final String defaultRootPath;
  final bool requiresAppPassword;
}

/// WebDAV 密文无锁同步纯路径、HTTPS 强校验与脱敏规范层（对齐 `WebDavSyncSpec`）。
abstract final class WebDavPathSpec {
  static const String opsDir = 'ops';
  static const String blobsDir = 'blobs';
  static const String encExtension = '.enc';
  static const String defaultRootFolder = 'WithYouSync';
  static const String unbindTombstoneFileName = 'unbind_tombstone.enc';
  static const String spaceRosterFileName = 'space_roster.enc';

  /// 为指定空间生成 64-hex 标准 SHA-256 墓碑分块绑定摘要（对齐原生 `CoupleCryptoEngine.buildChunkAad`）。
  static String unbindTombstoneBlobHash(String spaceId) =>
      SyncCryptoHelper.sha256Hex(
        'withyou:v11.2:webdav_unbind_tombstone|${spaceId.trim()}',
      );

  static const List<WebDavProviderPreset> presets = <WebDavProviderPreset>[
    WebDavProviderPreset(
      id: 'jianguoyun',
      displayName: '坚果云 WebDAV',
      defaultEndpointUrl: 'https://dav.jianguoyun.com/dav/',
      defaultRootPath: defaultRootFolder,
      requiresAppPassword: true,
    ),
    WebDavProviderPreset(
      id: 'nextcloud',
      displayName: 'Nextcloud / OwnCloud',
      defaultEndpointUrl: 'https://cloud.example.com/remote.php/dav/files/',
      defaultRootPath: defaultRootFolder,
      requiresAppPassword: true,
    ),
    WebDavProviderPreset(
      id: 'custom',
      displayName: '自定义 HTTPS WebDAV / 家庭 NAS',
      defaultEndpointUrl: 'https://',
      defaultRootPath: defaultRootFolder,
      requiresAppPassword: false,
    ),
  ];

  static final RegExp _safeSegmentRegex = RegExp(r'^[A-Za-z0-9_-]{1,64}$');
  static final RegExp _safeCursorRegex = RegExp(r'^[A-Za-z0-9._-]{1,96}$');
  static final RegExp _sha256HexRegex = RegExp(r'^[0-9a-fA-F]{64}$');
  static final RegExp _dnsLabelRegex = RegExp(
    r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$',
  );
  static final RegExp _ipv4SegmentRegex = RegExp(r'^(0|[1-9][0-9]{0,2})$');
  static final RegExp _numericOrHexHostRegex = RegExp(
    r'^(?:0x[0-9a-f]+|[0-9]+)$',
  );
  static final RegExp _authHeaderRegex = RegExp(
    r'(Authorization\s*:\s*(?:Basic|Bearer)\s+)([^\s,;"]+)',
    caseSensitive: false,
  );
  static final RegExp _standaloneAuthSchemeRegex = RegExp(
    r'(\b(?:Basic|Bearer)\s+)([A-Za-z0-9\-._~+/=]{6,})',
    caseSensitive: false,
  );
  static final RegExp _urlUserInfoRegex = RegExp(
    r'(https?://)([^/\s@:]+):([^/\s@]+)@',
    caseSensitive: false,
  );
  static final RegExp _secretKvRegex = RegExp(
    r'("?(?:password|passwd|pwd|secret|token|accessToken|access_token|refreshToken|refresh_token|sessionToken|session_token|authorization|auth|apiKey|api_key)"?\s*[:=]\s*"?)([^"\s,&;]+)("?)',
    caseSensitive: false,
  );

  static const Set<String> _forbiddenSsrfHosts = <String>{
    'localhost',
    'localhost.localdomain',
    'ip6-localhost',
    'ip6-loopback',
    'metadata',
    'metadata.google.internal',
    'metadata.goog',
    'instance-data',
    '169.254.169.254',
  };

  /// 强制校验 WebDAV 端点：仅允许 `https://`，绝不接受明文 HTTP、内嵌账密、环回、云元数据与越界 SSRF。
  static Uri? validateHttpsEndpoint(
    String? rawUrl, {
    bool allowPrivateLanHttps = false,
  }) {
    if (rawUrl == null) return null;
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty || trimmed.length > 1024) return null;
    for (var i = 0; i < trimmed.length; i++) {
      final code = trimmed.codeUnitAt(i);
      if (code <= 0x20 || code == 0x5C) return null;
    }
    if (!trimmed.toLowerCase().startsWith('https://')) return null;

    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme.toLowerCase() != 'https') return null;
    if (uri.userInfo.isNotEmpty) return null;
    if (uri.hasQuery || uri.hasFragment) return null;
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return null;

    final hostLower = uri.host.trim().toLowerCase();
    if (hostLower.isEmpty || hostLower.endsWith('.')) return null;
    if (!_isAllowedRemoteHost(
      hostLower,
      allowPrivateLanHttps: allowPrivateLanHttps,
    )) {
      return null;
    }

    if (LanAddressGuard.containsVaultOrTraversal(uri.path)) return null;
    return uri;
  }

  static bool _isAllowedRemoteHost(
    String hostLower, {
    required bool allowPrivateLanHttps,
  }) {
    final unwrapped = hostLower.startsWith('[') && hostLower.endsWith(']')
        ? hostLower.substring(1, hostLower.length - 1)
        : hostLower;
    if (unwrapped.isEmpty) return false;
    if (_forbiddenSsrfHosts.contains(unwrapped) ||
        unwrapped.endsWith('.localhost') ||
        unwrapped.endsWith('.localdomain') ||
        unwrapped.endsWith('.internal')) {
      return false;
    }

    if (unwrapped.contains(':')) {
      final bytes = _parseStrictIpv6Bytes(unwrapped);
      if (bytes == null) return false;
      return _isAllowedIpv6Bytes(
        bytes,
        allowPrivateLanHttps: allowPrivateLanHttps,
      );
    }

    if (_numericOrHexHostRegex.hasMatch(unwrapped)) return false;

    final parts = unwrapped.split('.');
    final looksNumeric =
        parts.length >= 2 &&
        parts.length <= 4 &&
        parts.every(
          (p) =>
              p.isNotEmpty &&
              (p.startsWith('0x') || RegExp(r'^[0-9]+$').hasMatch(p)),
        );
    if (looksNumeric) {
      if (parts.length != 4) return false;
      final octets = <int>[];
      for (final p in parts) {
        if (!_ipv4SegmentRegex.hasMatch(p)) return false;
        final v = int.tryParse(p);
        if (v == null || v < 0 || v > 255) return false;
        octets.add(v);
      }
      final a = octets[0];
      final b = octets[1];
      if (a == 0 ||
          a == 127 ||
          (a == 169 && b == 254) ||
          (a == 100 && b >= 64 && b <= 127) ||
          a >= 224) {
        return false;
      }
      final isPrivate =
          a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168);
      if (isPrivate && !allowPrivateLanHttps) return false;
      return true;
    }

    if (parts.length < 2) return false;
    for (final label in parts) {
      if (!_dnsLabelRegex.hasMatch(label)) return false;
    }
    if (RegExp(r'^[0-9]+$').hasMatch(parts.last)) return false;
    return true;
  }

  /// 严格解析纯 IPv6 字面量为 16 字节二进制（拒绝 `%zone`、含 `.` 混合写法与畸形压缩，防一切变形绕过）。
  static Uint8List? _parseStrictIpv6Bytes(String raw) {
    if (raw.isEmpty || raw.contains('.') || raw.contains('%')) return null;
    final doubleColon = raw.indexOf('::');
    if (doubleColon >= 0 && raw.indexOf('::', doubleColon + 2) >= 0) {
      return null;
    }

    List<String> head;
    List<String> tail;
    if (doubleColon >= 0) {
      final hStr = raw.substring(0, doubleColon);
      final tStr = raw.substring(doubleColon + 2);
      if (hStr.startsWith(':') || tStr.endsWith(':')) return null;
      head = hStr.isEmpty ? const <String>[] : hStr.split(':');
      tail = tStr.isEmpty ? const <String>[] : tStr.split(':');
      if (head.length + tail.length >= 8) return null;
    } else {
      if (raw.startsWith(':') || raw.endsWith(':')) return null;
      head = raw.split(':');
      tail = const <String>[];
      if (head.length != 8) return null;
    }

    final groups = List<int>.filled(8, 0);
    for (var i = 0; i < head.length; i++) {
      final value = _parseHex16(head[i]);
      if (value == null) return null;
      groups[i] = value;
    }
    final tailStart = 8 - tail.length;
    for (var i = 0; i < tail.length; i++) {
      final value = _parseHex16(tail[i]);
      if (value == null) return null;
      groups[tailStart + i] = value;
    }

    final out = Uint8List(16);
    for (var i = 0; i < 8; i++) {
      out[i * 2] = (groups[i] >> 8) & 0xFF;
      out[i * 2 + 1] = groups[i] & 0xFF;
    }
    return out;
  }

  static int? _parseHex16(String seg) {
    if (seg.isEmpty || seg.length > 4) return null;
    for (var i = 0; i < seg.length; i++) {
      final c = seg.codeUnitAt(i);
      final isDigit = c >= 0x30 && c <= 0x39;
      final isLower = c >= 0x61 && c <= 0x66;
      final isUpper = c >= 0x41 && c <= 0x46;
      if (!isDigit && !isLower && !isUpper) return null;
    }
    final value = int.tryParse(seg, radix: 16);
    if (value == null || value < 0 || value > 0xFFFF) return null;
    return value;
  }

  /// 对 16 字节 IPv6 二进制执行按位掩码反 SSRF 审计：
  /// 永久拦截 `::/128`、`::1/128`、`::ffff:0:0/96`（含纯 hex `::ffff:7f00:1`）、`::/96`、`64:ff9b::/96`、
  /// `fe80::/10`（覆盖 `fe80`..`febf` 全段）、`fec0::/10`、`ff00::/8`、`100::/64`、`2001:db8::/32`；
  /// `fc00::/7` (ULA) 默认拦截，仅 `allowPrivateLanHttps = true` 放行。
  static bool _isAllowedIpv6Bytes(
    Uint8List bytes, {
    required bool allowPrivateLanHttps,
  }) {
    if (bytes.length != 16) return false;
    final b0 = bytes[0];
    final b1 = bytes[1];

    // 未指定 ::/128 与 环回 ::1/128 与 IPv4-compatible ::/96（前 12 字节全 0）
    var first12Zero = true;
    for (var i = 0; i < 12; i++) {
      if (bytes[i] != 0) {
        first12Zero = false;
        break;
      }
    }
    if (first12Zero) return false;

    // IPv4-mapped ::ffff:0:0/96（前 10 字节全 0 且 [10..11] == 0xFFFF）
    var first10Zero = true;
    for (var i = 0; i < 10; i++) {
      if (bytes[i] != 0) {
        first10Zero = false;
        break;
      }
    }
    if (first10Zero && bytes[10] == 0xFF && bytes[11] == 0xFF) return false;

    // IPv4-translated ::ffff:0:0:0/96 或 NAT64 well-known 64:ff9b::/96
    if (b0 == 0x00 && b1 == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B) {
      return false;
    }

    // Discard-only 0100::/64
    if (b0 == 0x01 && b1 == 0x00) {
      var zeros = true;
      for (var i = 2; i < 8; i++) {
        if (bytes[i] != 0) {
          zeros = false;
          break;
        }
      }
      if (zeros) return false;
    }

    // Documentation 2001:db8::/32
    if (b0 == 0x20 && b1 == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8) {
      return false;
    }

    // Link-Local fe80::/10 (fe80..febf) 与 Site-Local fec0::/10 (fec0..feff)
    if (b0 == 0xFE && (b1 & 0x80) == 0x80) return false;

    // Multicast ff00::/8
    if (b0 == 0xFF) return false;

    // Unique Local fc00::/7 (fc00..fdff)
    final isUla = (b0 & 0xFE) == 0xFC;
    if (isUla && !allowPrivateLanHttps) return false;

    return true;
  }

  /// 校验并规范化 WebDAV 根目录（最多 4 级安全目录名，严禁 `..` 与 `vault`）。
  static String? sanitizeRootFolder(String? rawRoot) {
    final trimmed = rawRoot?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == '/') return '';
    if (LanAddressGuard.containsVaultOrTraversal(trimmed)) return null;
    if (trimmed.contains('?') || trimmed.contains('#')) return null;
    final segments = trimmed
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.length > 4) return null;
    for (final seg in segments) {
      if (!_safeSegmentRegex.hasMatch(seg) ||
          LanAddressGuard.containsVaultOrTraversal(seg)) {
        return null;
      }
    }
    return segments.join('/');
  }

  static bool isValidMemberId(String memberId) {
    if (memberId.isEmpty || LanAddressGuard.containsVaultOrTraversal(memberId)) {
      return false;
    }
    return _safeSegmentRegex.hasMatch(memberId);
  }

  static bool isValidCursor(String cursor) {
    if (cursor.isEmpty ||
        cursor == '.' ||
        cursor == '..' ||
        cursor.startsWith('.') ||
        cursor.endsWith('.')) {
      return false;
    }
    if (LanAddressGuard.containsVaultOrTraversal(cursor)) return false;
    return _safeCursorRegex.hasMatch(cursor);
  }

  /// 构建无锁并发 OpLog 密文路径：`ops/<memberId>/<cursor>.enc`。
  static String buildOpLogRelativePath(String memberId, String cursor) {
    if (!isValidMemberId(memberId)) {
      throw const FormatException('Unsafe WebDAV memberId rejected');
    }
    if (!isValidCursor(cursor)) {
      throw const FormatException('Unsafe WebDAV cursor rejected');
    }
    return '$opsDir/$memberId/$cursor$encExtension';
  }

  static const Set<String> allowedBlobTierSegments = <String>{
    'thumb',
    'original',
    'voice',
  };

  /// 将 [SyncBlobTier] 映射为 WebDAV 分层子目录段（`thumb` / `original` / `voice`），避免缩略图与原图互相覆盖。
  static String blobTierSegment(SyncBlobTier tier) => switch (tier) {
    SyncBlobTier.thumbnail => 'thumb',
    SyncBlobTier.original => 'original',
    SyncBlobTier.voiceNote => 'voice',
  };

  /// 规范化密文块哈希：图片层严格要求 64-hex；语音层支持 64-hex 或合法音频文件名（派生确定性 64-hex）。
  static String normalizeBlobSha256(
    String rawBlobKey, {
    SyncBlobTier? tier,
  }) {
    final trimmed = rawBlobKey.trim();
    if (trimmed.isEmpty || LanAddressGuard.containsVaultOrTraversal(trimmed)) {
      throw const FormatException('Unsafe WebDAV blob sha256 rejected');
    }
    final lower = trimmed.toLowerCase();
    if (_sha256HexRegex.hasMatch(lower)) {
      return lower;
    }
    if (tier == SyncBlobTier.voiceNote &&
        LanAddressGuard.isValidVoiceBlobKey(lower)) {
      return SyncCryptoHelper.sha256Hex(lower);
    }
    throw const FormatException('Unsafe WebDAV blob sha256 rejected');
  }

  /// 构建内容寻址密文块路径：
  /// - 指定 [tier] 时：`blobs/thumb/<sha256>.enc`、`blobs/original/<sha256>.enc`、`blobs/voice/<sha256>.enc`（互不覆盖）；
  /// - 未指定 [tier] 时保持兼容旧路径：`blobs/<sha256>.enc`。
  static String buildBlobRelativePath(
    String sha256, {
    SyncBlobTier? tier,
  }) {
    final cleaned = normalizeBlobSha256(sha256, tier: tier);
    if (tier != null) {
      return '$blobsDir/${blobTierSegment(tier)}/$cleaned$encExtension';
    }
    return '$blobsDir/$cleaned$encExtension';
  }

  /// 校验相对同步路径是否严格落在允许的无锁目录树内。
  static bool isSafeRelativeSyncPath(String relativePath) {
    if (relativePath.isEmpty ||
        relativePath.startsWith('/') ||
        LanAddressGuard.containsVaultOrTraversal(relativePath)) {
      return false;
    }
    final parts = relativePath.split('/');
    if (parts.any((p) => p.isEmpty || p == '.' || p == '..')) return false;
    if (parts[0] == opsDir && parts.length == 3) {
      final fileName = parts[2];
      if (!fileName.endsWith(encExtension)) return false;
      final cursor = fileName.substring(
        0,
        fileName.length - encExtension.length,
      );
      return isValidMemberId(parts[1]) && isValidCursor(cursor);
    }
    if (parts[0] == blobsDir && parts.length == 2) {
      final fileName = parts[1];
      if (!fileName.endsWith(encExtension)) return false;
      final hash = fileName.substring(
        0,
        fileName.length - encExtension.length,
      );
      return _sha256HexRegex.hasMatch(hash);
    }
    if (parts[0] == blobsDir &&
        parts.length == 3 &&
        allowedBlobTierSegments.contains(parts[1])) {
      final fileName = parts[2];
      if (!fileName.endsWith(encExtension)) return false;
      final hash = fileName.substring(
        0,
        fileName.length - encExtension.length,
      );
      return _sha256HexRegex.hasMatch(hash);
    }
    return false;
  }

  /// 对错误日志或端点摘要执行敏感凭据全维度脱敏。
  static String redactSecrets(
    String raw, {
    String? password,
    String? authHeader,
    Iterable<String?>? extraSecrets,
  }) {
    var out = raw;
    if (authHeader != null && authHeader.isNotEmpty) {
      out = out.replaceAll(authHeader, 'Basic [REDACTED]');
    }
    if (password != null && password.length >= 2) {
      out = out.replaceAll(password, '[REDACTED]');
    }
    if (extraSecrets != null) {
      for (final secret in extraSecrets) {
        if (secret != null && secret.length >= 2) {
          out = out.replaceAll(secret, '[REDACTED]');
        }
      }
    }
    out = out.replaceAllMapped(
      _authHeaderRegex,
      (m) => '${m.group(1)}[REDACTED]',
    );
    out = out.replaceAllMapped(
      _standaloneAuthSchemeRegex,
      (m) => '${m.group(1)}[REDACTED]',
    );
    out = out.replaceAllMapped(
      _urlUserInfoRegex,
      (m) => '${m.group(1)}[REDACTED]@',
    );
    out = out.replaceAllMapped(
      _secretKvRegex,
      (m) => '${m.group(1)}[REDACTED]${m.group(3)}',
    );
    return out;
  }
}

/// WebDAV 五类可区分故障归因（与 `WebDavConnectionHealthState` 配合，供 UI/诊断精准提示）。
enum WebDavFailureCategory {
  /// 当前无故障或已恢复健康。
  none,

  /// 本地安全存储缺少 WebDAV 凭据（含 `WEBDAV_CREDENTIALS_MISSING` 与旧 `"WebDAV not configured"`）。
  credentialsMissing,

  /// 远端明确返回 HTTP 401/403 或结构化鉴权失败码。
  authUnauthorized,

  /// 域名解析失败（DNS 错误）。
  dnsError,

  /// TLS/SSL 证书或握手失败。
  tlsError,

  /// 服务端 5xx、超时、断网或连接不可达。
  serverOrNetworkError,
}

/// ¥0 异地无服务器加密 WebDAV 同步适配器（桥接原生 `couple_photo_prototype/couple_sync` 通道）。
///
/// 原生通道方法对齐 `CoupleSyncChannelController`：
/// - `saveWebDavConfig` / `testWebDavConnection` / `clearWebDavConfig`
/// - `webDavListOps` / `webDavPutEncrypted` / `webDavGetEncrypted` / `webDavDelete`
class WebDavSyncTransport
    implements
        CoupleSyncTransport,
        CoupleSyncUnbindSignaling,
        CoupleSyncUnbindPublisher,
        CoupleSyncRepositoryIdentityProvider,
        CoupleSyncPullAckTransport {
  WebDavSyncTransport({
    MethodChannel? channel,
    int Function()? nowMsProvider,
    this.verifyBlobHashAsCipherSha256 = false,
  }) : _channel =
           channel ?? const MethodChannel(kCoupleSyncMethodChannelName),
       _nowMsProvider = nowMsProvider ?? _defaultNowMs;

  final MethodChannel _channel;
  final int Function() _nowMsProvider;
  final bool verifyBlobHashAsCipherSha256;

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
      SyncTransportConnectionState.unconfigured;
  SyncTransportConfig? _config;
  Uri? _validatedEndpoint;
  String _sanitizedRootFolder = WebDavPathSpec.defaultRootFolder;
  String? _activeUsername;
  bool _connected = false;
  bool _disposed = false;
  int _pushSequence = 0;
  int _lastPushedTimestampMs = 0;
  int _connectionGeneration = 0;
  int? _lastStatusCode;
  bool _lastStatusCodeWasZero = false;
  String? _lastErrorCode;
  String? _lastErrorMessage;

  static int _nextCommitGeneration = 0;
  static final Map<String, int> _lastCommittedGenerationByChannel =
      <String, int>{};

  static const int _maxKnownRemoteBlobs = 4096;
  static const int _maxPulledOpPaths = 4096;
  static const String _compositeCursorPrefix = 'v2:';
  static final RegExp _legacyOpCursorRegex = RegExp(
    r'^\d{15}_[A-Za-z0-9._-]{1,80}$',
  );
  static final RegExp _opCursorDeviceRegex = RegExp(
    r'^(\d{15})_(\d{6})_(.+?)(?:_r[0-9a-f]{6})?$',
  );
  /// 可选的提交前门控回调键（由重授权事务注入）：返回 `false` 时严禁保存新凭据或接管连接态。
  static const String commitGateExtraKey = '__webdavCommitGate';

  /// 可选的单调提交代际序号键（严格正整数，对齐原生 `saveWebDavConfig.commitGeneration` 防滞后覆盖）。
  static const String commitGenerationExtraKey = '__webdavCommitGeneration';

  /// 可选的提交阶段状态回调键（`void Function(String phase)`：`probing`/`committing`/`saved`/`failed`）。
  static const String commitPhaseCallbackExtraKey = '__webdavCommitPhaseCallback';

  /// 分配进程级严格单调递增的 WebDAV 提交代际序号（>= 1，换 Store 绝不倒退）。
  static int allocateCommitGeneration() {
    _nextCommitGeneration += 1;
    return _nextCommitGeneration;
  }

  static int _lastCommittedGenerationForChannel(MethodChannel channel) =>
      _lastCommittedGenerationByChannel[channel.name] ?? 0;

  static void _advanceCommittedGenerationForChannel(
    MethodChannel channel,
    int commitGeneration,
  ) {
    if (commitGeneration <= 0) return;
    final current = _lastCommittedGenerationByChannel[channel.name] ?? 0;
    if (commitGeneration > current) {
      _lastCommittedGenerationByChannel[channel.name] = commitGeneration;
    }
  }

  /// 在取消/超时/作废未提交重授权事务时单调推进 Dart 与原生水位线，阻断滞后 `saveWebDavConfig` 晚到覆盖凭据。
  static Future<void> invalidateCommitGenerationOnChannel(
    MethodChannel channel,
    int commitGeneration,
  ) async {
    if (commitGeneration <= 0) return;
    _advanceCommittedGenerationForChannel(channel, commitGeneration);
    try {
      await channel.invokeMapMethod<Object?, Object?>(
        'invalidateWebDavCommitGeneration',
        <String, Object?>{'commitGeneration': commitGeneration},
      );
    } on MissingPluginException {
      // 旧原生实现或测试 mock 未注册该方法时静默降级
    } on PlatformException {
      // 水位线推进失败不抛出未捕获异常
    }
  }

  static const Set<String> _sensitiveExtraKeys = <String>{
    'webdavpassword',
    'password',
    'passwd',
    'pwd',
    '__webdavcommitgate',
    '__webdavcommitgeneration',
    '__webdavcommitphasecallback',
    '__webdavreauthtoken',
  };

  final LinkedHashSet<String> _knownRemoteBlobs = LinkedHashSet<String>();
  final LinkedHashSet<String> _pulledOpPaths = LinkedHashSet<String>();
  final Map<String, _WebDavPendingSourceRecord> _pendingPullSourcesById =
      <String, _WebDavPendingSourceRecord>{};
  List<_WebDavPendingSourceRecord> _lastPullOrderedRecords =
      const <_WebDavPendingSourceRecord>[];

  String? get activeEndpointUrl => _validatedEndpoint?.toString();
  String get sanitizedRootFolder => _sanitizedRootFolder;
  int? get lastStatusCode => _lastStatusCode;
  bool get lastStatusCodeWasZero => _lastStatusCodeWasZero;
  String? get lastErrorCode => _lastErrorCode;
  String? get lastErrorMessage => _lastErrorMessage;
  int? get _effectiveFailureStatusCode =>
      _lastStatusCode ?? (_lastStatusCodeWasZero ? 0 : null);
  WebDavFailureCategory get failureCategory {
    if (_lastStatusCode == null &&
        !_lastStatusCodeWasZero &&
        _lastErrorCode == null &&
        _lastErrorMessage == null) {
      return WebDavFailureCategory.none;
    }
    return classifyFailureCategory(
      statusCode: _effectiveFailureStatusCode,
      errorCode: _lastErrorCode,
      errorMessage: _lastErrorMessage,
    );
  }

  bool get hasMissingCredentialsError =>
      failureCategory == WebDavFailureCategory.credentialsMissing;
  bool get hasCredentialError =>
      failureCategory == WebDavFailureCategory.authUnauthorized;

  static const Set<String> _structuredAuthErrorCodes = <String>{
    'http_401',
    'http_403',
    'unauthorized',
    'forbidden',
    'auth_failed',
    'invalid_auth',
    'invalid_credentials',
    'credentials_invalid',
    'webdav_auth_failed',
    'webdav_unauthorized',
    'webdav_forbidden',
  };

  static const Set<String> _structuredDnsErrorCodes = <String>{
    'dns_error',
    'unknown_host',
    'host_lookup_failed',
    'dns_failed',
  };

  static const Set<String> _structuredTlsErrorCodes = <String>{
    'tls_error',
    'ssl_error',
    'certificate_error',
    'handshake_error',
    'tls_handshake_failed',
  };

  static const Set<String> _genericFallbackErrorCodes = <String>{
    '',
    'webdav_connect_failed',
    'webdav_connect_exception',
    'webdav_pull_failed',
    'webdav_put_failed',
    'webdav_get_failed',
    'webdav_delete_failed',
    'webdav_save_config_failed',
    'webdav_list_failed',
    'webdav_ensure_dirs_failed',
  };

  static bool _looksLikeDnsMessage(String lowerMsg) {
    if (lowerMsg.isEmpty) return false;
    return lowerMsg.contains('dns') ||
        lowerMsg.contains('unknownhost') ||
        lowerMsg.contains('unknown host') ||
        lowerMsg.contains('unable to resolve host') ||
        lowerMsg.contains('no address associated with hostname') ||
        lowerMsg.contains('nodename nor servname') ||
        lowerMsg.contains('name or service not known') ||
        lowerMsg.contains('getaddrinfo') ||
        lowerMsg.contains('域名解析');
  }

  static bool _looksLikeTlsMessage(String lowerMsg) {
    if (lowerMsg.isEmpty) return false;
    return lowerMsg.contains('tls') ||
        lowerMsg.contains('ssl') ||
        lowerMsg.contains('handshake') ||
        lowerMsg.contains('certificate') ||
        lowerMsg.contains('x509') ||
        lowerMsg.contains('certpath') ||
        lowerMsg.contains('trust anchor') ||
        lowerMsg.contains('证书');
  }

  static bool _looksLikeNetworkOrServerMessage(String lowerMsg) {
    if (lowerMsg.isEmpty) return false;
    return lowerMsg.contains('timeout') ||
        lowerMsg.contains('timed out') ||
        lowerMsg.contains('socket') ||
        lowerMsg.contains('connectexception') ||
        lowerMsg.contains('connection refused') ||
        lowerMsg.contains('connection reset') ||
        lowerMsg.contains('network is unreachable') ||
        lowerMsg.contains('no route to host') ||
        lowerMsg.contains('eofexception') ||
        lowerMsg.contains('broken pipe') ||
        lowerMsg.contains('bad gateway') ||
        lowerMsg.contains('service unavailable') ||
        lowerMsg.contains('gateway timeout') ||
        lowerMsg.contains('internal server error');
  }

  /// 精准识别本地安全存储缺少 WebDAV 凭据（与 401/403 鉴权失效及 DNS/TLS/5xx 服务不可达严格互斥）。
  static bool isMissingCredentialsFailureCode({
    int? statusCode,
    String? errorCode,
    String? errorMessage,
  }) {
    final lowerCode = errorCode?.trim().toLowerCase() ?? '';
    if (lowerCode == 'webdav_credentials_missing' ||
        lowerCode == 'webdav_not_configured' ||
        lowerCode == 'credentials_missing' ||
        lowerCode == 'missing_credentials') {
      return true;
    }
    final bool isZeroOrUnsetStatus = statusCode == null || statusCode == 0;
    if (isZeroOrUnsetStatus &&
        !_structuredDnsErrorCodes.contains(lowerCode) &&
        !_structuredTlsErrorCodes.contains(lowerCode) &&
        !_structuredAuthErrorCodes.contains(lowerCode)) {
      final lowerMsg = errorMessage?.trim().toLowerCase() ?? '';
      if (lowerMsg.contains('webdav not configured') ||
          lowerMsg.contains('credentials missing') ||
          lowerMsg.contains('missing credentials') ||
          lowerMsg.contains('未配置加密网盘凭据') ||
          lowerMsg.contains('网盘凭据缺失') ||
          lowerMsg.contains('缺少加密网盘凭据')) {
        return true;
      }
    }
    return false;
  }

  /// 将 WebDAV 失败响应精准归入五类故障：结构化错误码与真实 HTTP 状态码优先，
  /// 文本中的 401/403（如主机名 `dav-401.example.com`）绝不构成授权失败。
  static WebDavFailureCategory classifyFailureCategory({
    int? statusCode,
    String? errorCode,
    String? errorMessage,
  }) {
    final cleanCode = errorCode?.trim() ?? '';
    final cleanMsg = errorMessage?.trim() ?? '';
    if (statusCode == null && cleanCode.isEmpty && cleanMsg.isEmpty) {
      return WebDavFailureCategory.none;
    }
    if (isMissingCredentialsFailureCode(
      statusCode: statusCode,
      errorCode: cleanCode,
      errorMessage: cleanMsg,
    )) {
      return WebDavFailureCategory.credentialsMissing;
    }
    // 1. 真实 HTTP 状态码优先
    if (statusCode == 401 || statusCode == 403) {
      return WebDavFailureCategory.authUnauthorized;
    }
    if (statusCode != null && statusCode > 0) {
      return WebDavFailureCategory.serverOrNetworkError;
    }

    // 2. 结构化错误码优先
    final lowerCode = cleanCode.toLowerCase();
    if (_structuredDnsErrorCodes.contains(lowerCode)) {
      return WebDavFailureCategory.dnsError;
    }
    if (_structuredTlsErrorCodes.contains(lowerCode)) {
      return WebDavFailureCategory.tlsError;
    }
    if (_structuredAuthErrorCodes.contains(lowerCode)) {
      return WebDavFailureCategory.authUnauthorized;
    }
    const Set<String> structuredServerOrNetworkCodes = <String>{
      'timeout',
      'network_unreachable',
      'connection_refused',
      'io_error',
      'stale_webdav_commit',
      'invalid_https_endpoint',
      'invalid_root_folder',
      'security_blocked',
      'native_plugin_unavailable',
      'webdav_unconfigured',
      'invalid_identity',
      'space_unbound',
      'http_404',
      'http_408',
      'http_409',
      'http_410',
      'http_429',
      'http_5xx',
    };
    if (structuredServerOrNetworkCodes.contains(lowerCode) ||
        lowerCode.startsWith('http_5') ||
        lowerCode.startsWith('http_4')) {
      return WebDavFailureCategory.serverOrNetworkError;
    }

    // 3. 旧格式无真实 HTTP 状态码（statusCode == 0 或 null）且无具体结构化错误码时分析错误文本：
    //    绝不通过数字正则匹配文本中的 401/403，优先识别 DNS / TLS / 网络故障。
    final lowerMsg = cleanMsg.toLowerCase();
    if (_looksLikeDnsMessage(lowerMsg)) {
      return WebDavFailureCategory.dnsError;
    }
    if (_looksLikeTlsMessage(lowerMsg)) {
      return WebDavFailureCategory.tlsError;
    }
    if (_looksLikeNetworkOrServerMessage(lowerMsg)) {
      return WebDavFailureCategory.serverOrNetworkError;
    }
    // 明确 statusCode == 0 说明底层未收到 HTTP 响应，无结构化鉴权码时绝不误判为授权失败
    if (statusCode == 0) {
      return WebDavFailureCategory.serverOrNetworkError;
    }
    // 仅兼容纯文本（statusCode == null 且非明确非鉴权错误码）传入明确鉴权失败文案的场景
    if (_genericFallbackErrorCodes.contains(lowerCode) &&
        (lowerMsg.contains('unauthorized') ||
            lowerMsg.contains('forbidden') ||
            lowerMsg.contains('密码错误') ||
            lowerMsg.contains('授权失效') ||
            lowerMsg.contains('授权已失效') ||
            lowerMsg.contains('认证失败') ||
            lowerMsg.contains('鉴权失败'))) {
      return WebDavFailureCategory.authUnauthorized;
    }
    return WebDavFailureCategory.serverOrNetworkError;
  }

  static bool isCredentialFailureCode({
    int? statusCode,
    String? errorCode,
    String? errorMessage,
  }) {
    return classifyFailureCategory(
          statusCode: statusCode,
          errorCode: errorCode,
          errorMessage: errorMessage,
        ) ==
        WebDavFailureCategory.authUnauthorized;
  }

  /// 是否需要重新授权（本地凭据缺失或 401/403 凭据失效）。
  static bool isReauthRequiredFailureCode({
    int? statusCode,
    String? errorCode,
    String? errorMessage,
  }) {
    final category = classifyFailureCategory(
      statusCode: statusCode,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
    return category == WebDavFailureCategory.credentialsMissing ||
        category == WebDavFailureCategory.authUnauthorized;
  }

  void _clearLastFailure() {
    _lastStatusCode = null;
    _lastStatusCodeWasZero = false;
    _lastErrorCode = null;
    _lastErrorMessage = null;
  }

  void _recordLastFailure({
    int? statusCode,
    String? errorCode,
    String? errorMessage,
  }) {
    _lastStatusCode = (statusCode != null && statusCode > 0) ? statusCode : null;
    _lastStatusCodeWasZero = statusCode == 0;
    _lastErrorCode = errorCode?.trim().isNotEmpty == true
        ? errorCode!.trim()
        : null;
    final cleanMsg = errorMessage?.trim() ?? '';
    _lastErrorMessage = cleanMsg.isNotEmpty
        ? WebDavPathSpec.redactSecrets(cleanMsg)
        : null;
  }

  @override
  String? get activeRepositoryIdentity =>
      SyncRepositoryIdentityHelper.buildWebDavRepoId(
        _validatedEndpoint?.toString(),
        rootPath: _sanitizedRootFolder,
        username: _activeUsername,
      );

  void _recordKnownRemoteBlob(String casKey) {
    _knownRemoteBlobs.remove(casKey);
    _knownRemoteBlobs.add(casKey);
    while (_knownRemoteBlobs.length > _maxKnownRemoteBlobs) {
      _knownRemoteBlobs.remove(_knownRemoteBlobs.first);
    }
  }

  void _recordPulledOpPath(String relPath) {
    _pulledOpPaths.remove(relPath);
    _pulledOpPaths.add(relPath);
    while (_pulledOpPaths.length > _maxPulledOpPaths) {
      _pulledOpPaths.remove(_pulledOpPaths.first);
    }
  }

  void _resetSpaceCaches() {
    _knownRemoteBlobs.clear();
    _pulledOpPaths.clear();
    _pendingPullSourcesById.clear();
    _lastPullOrderedRecords = const <_WebDavPendingSourceRecord>[];
    _lastPushedTimestampMs = 0;
  }

  static SyncTransportConfig _stripSensitiveConfigSecrets(
    SyncTransportConfig config,
  ) {
    if (config.extra.isEmpty) return config;
    final cleaned = <String, Object?>{};
    for (final entry in config.extra.entries) {
      if (_sensitiveExtraKeys.contains(entry.key.trim().toLowerCase())) {
        continue;
      }
      cleaned[entry.key] = entry.value;
    }
    return config.copyWith(extra: Map<String, Object?>.unmodifiable(cleaned));
  }

  static String _safeDeviceSegment(String deviceId) {
    final replaced = deviceId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    if (replaced.isEmpty) return 'dev';
    return replaced.length <= 48 ? replaced : replaced.substring(0, 48);
  }

  static String _extractOpGroupKey(String memberId, String cursor) {
    final m = _opCursorDeviceRegex.firstMatch(cursor);
    if (m != null) {
      final dev = m.group(3)!;
      if (dev.isNotEmpty) {
        return '$memberId:$dev';
      }
    }
    return memberId;
  }

  static String? _extractOpDeviceSegment(String cursor) {
    final m = _opCursorDeviceRegex.firstMatch(cursor);
    return m?.group(3);
  }

  static int? _extractOpTimestampMs(String cursor) {
    final m = _opCursorDeviceRegex.firstMatch(cursor);
    if (m == null) return null;
    return int.tryParse(m.group(1)!);
  }

  static ({Map<String, String> groupCursors, String? legacyCursor})
  _decodeSinceCursor(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) {
      return (groupCursors: <String, String>{}, legacyCursor: null);
    }
    if (trimmed.startsWith(_compositeCursorPrefix)) {
      final body = trimmed.substring(_compositeCursorPrefix.length);
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map) {
          final map = <String, String>{};
          for (final entry in decoded.entries) {
            final k = entry.key.toString().trim();
            final v = _davNullableTrimmedString(entry.value);
            if (k.isNotEmpty &&
                v != null &&
                WebDavPathSpec.isValidCursor(v) &&
                _legacyOpCursorRegex.hasMatch(v)) {
              map[k] = v;
            }
          }
          return (groupCursors: map, legacyCursor: null);
        }
      } catch (_) {
        // 损坏的复合游标退回全量安全重拉（由上层 appliedOpIds 幂等去重）
        return (groupCursors: <String, String>{}, legacyCursor: null);
      }
    }
    // BE-P2-04 / V112-P0-11 防御：仅接受 15 位零填充时间戳前缀的 WebDAV 旧游标，
    // 拒绝来自 Cloud 的短纯数字游标（如 "12"）或 LAN 游标造成字典序误跳过！
    if (!_legacyOpCursorRegex.hasMatch(trimmed)) {
      return (groupCursors: <String, String>{}, legacyCursor: null);
    }
    return (groupCursors: <String, String>{}, legacyCursor: trimmed);
  }

  static String? _encodeCompositeCursor(
    Map<String, String> groupCursors, {
    String? fallback,
  }) {
    if (groupCursors.isEmpty) return fallback;
    final sortedKeys = groupCursors.keys.toList()..sort();
    final ordered = <String, String>{
      for (final k in sortedKeys) k: groupCursors[k]!,
    };
    return '$_compositeCursorPrefix${jsonEncode(ordered)}';
  }

  static String _resolveWebDavErrorCode(
    Map<Object?, Object?>? raw, {
    required String fallback,
  }) {
    final explicit = _davNullableTrimmedString(raw?['errorCode']);
    if (explicit != null) return explicit;
    final statusCode = _davFiniteInt(raw?['statusCode']);
    final rawMsg = _davNullableTrimmedString(raw?['errorMessage']);
    if (isMissingCredentialsFailureCode(
      statusCode: statusCode,
      errorMessage: rawMsg,
    )) {
      return 'WEBDAV_CREDENTIALS_MISSING';
    }
    if (statusCode == RemoteUnbindSignal.httpStatusGone) {
      return RemoteUnbindSignal.errorCodeSpaceUnbound;
    }
    if (statusCode == 401) return 'http_401';
    if (statusCode == 403) return 'http_403';
    if (statusCode == 404) return 'http_404';
    if (statusCode == 429) return 'http_429';
    if (statusCode == 507) return 'http_507';
    if (statusCode >= 500) return 'http_5xx';
    if (statusCode >= 400) return 'http_$statusCode';
    if (statusCode == 0 && rawMsg != null && rawMsg.isNotEmpty) {
      final lowerMsg = rawMsg.toLowerCase();
      if (_looksLikeDnsMessage(lowerMsg)) return 'dns_error';
      if (_looksLikeTlsMessage(lowerMsg)) return 'tls_error';
      if (lowerMsg.contains('timeout') || lowerMsg.contains('timed out')) {
        return 'timeout';
      }
      if (_looksLikeNetworkOrServerMessage(lowerMsg)) {
        return 'network_unreachable';
      }
    }
    return fallback;
  }

  @override
  SyncTransportKind get kind => SyncTransportKind.webdav;

  @override
  String get transportId => 'webdav:${_config?.deviceId ?? "unassigned"}';

  @override
  SyncTransportConnectionState get connectionState => _connectionState;

  @override
  bool get isConfigured => _validatedEndpoint != null;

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

  /// V11.2 主动向 WebDAV 远端写入端到端认证加密的解绑墓碑 `unbind_tombstone.enc`（严禁明文 PII 写盘）。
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
    if (_disposed || !isConfigured || !_connected || _config == null) {
      return false;
    }
    final cleanSpaceId = spaceId.trim();
    if (cleanSpaceId.isEmpty || cleanSpaceId != _config!.spaceId) {
      return false;
    }
    if (!WebDavPathSpec.isValidMemberId(initiatorMemberId)) {
      return false;
    }
    final effectiveUnboundAtMs = unboundAtMs > 0
        ? unboundAtMs
        : _nowMsProvider();
    final tombstonePayload = await _resolveEncryptedTombstoneBytes(
      spaceId: cleanSpaceId,
      initiatorMemberId: initiatorMemberId.trim(),
      initiatorDisplayName: initiatorDisplayName.trim(),
      unboundAtMs: effectiveUnboundAtMs,
      reason: reason.trim(),
      providedEncryptedBytes: encryptedTombstoneBytes,
    );
    // V112-P0-06 / R1-S-06 Fail-Closed：无法保证端到端加密时严禁明文写盘！
    if (tombstonePayload == null || tombstonePayload.length < 28) {
      return false;
    }
    try {
      final raw = await _channel
          .invokeMapMethod<Object?, Object?>(
            'webDavPutEncrypted',
            <String, Object?>{
              'spaceId': _config!.spaceId,
              'kind': 'unbind_tombstone',
              'memberId': initiatorMemberId.trim(),
              'cursor': 'unbind_tombstone',
              'relativePath': WebDavPathSpec.unbindTombstoneFileName,
              'ensureDirs': true,
              'encryptedBytes': tombstonePayload,
            },
          )
          .timeout(const Duration(seconds: 5));
      final ok = _davBool(raw?['ok']);
      final sent = _asInt(raw?['bytesSent'], fallback: tombstonePayload.length);
      if (ok && sent > 0) {
        _emitTraffic(
          direction: TrafficDirection.upload,
          category: TrafficCategory.opLog,
          bytes: sent,
        );
      }
      return ok;
    } on TimeoutException {
      return false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<Uint8List?> _resolveEncryptedTombstoneBytes({
    required String spaceId,
    required String initiatorMemberId,
    required String initiatorDisplayName,
    required int unboundAtMs,
    required String reason,
    Uint8List? providedEncryptedBytes,
  }) async {
    if (providedEncryptedBytes != null && providedEncryptedBytes.length >= 28) {
      return providedEncryptedBytes;
    }
    final plainBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'protocolVersion': kCoupleSyncProtocolVersion,
          'status': RemoteUnbindSignal.errorCodeSpaceUnbound,
          'spaceId': spaceId,
          'spaceIdHash': SyncCryptoHelper.lanSpaceIdHash(spaceId),
          'initiatorMemberId': initiatorMemberId,
          'initiatorDisplayName': initiatorDisplayName,
          'unboundAtMs': unboundAtMs,
          'reason': reason,
        }),
      ),
    );
    final tombstoneBlobHash = WebDavPathSpec.unbindTombstoneBlobHash(spaceId);
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'encryptChunk',
        <String, Object?>{
          'spaceId': spaceId,
          'blobHash': tombstoneBlobHash,
          'blobSha256': tombstoneBlobHash,
          'chunkIndex': 0,
          'plainBytes': plainBytes,
        },
      );
      final encrypted = _extractChunkBytes(
        raw,
        primaryKey: 'encryptedBytes',
        fallbackKey: 'chunk',
        base64Key: 'chunkBase64',
      );
      if (encrypted != null && encrypted.length >= 28) {
        return encrypted;
      }
    } on MissingPluginException {
      // 无原生加密通道时继续尝试纯 Dart 空间密钥加密
    } on PlatformException {
      // 原生加密失败时继续尝试纯 Dart 空间密钥加密
    } catch (_) {
      // 忽略异常
    }
    final keyMaterial = _davNullableTrimmedString(
      _config?.extra['spaceKeyMaterial'],
    );
    if (keyMaterial != null && keyMaterial.isNotEmpty) {
      return SyncCryptoHelper.sealBlob(
        plaintext: plainBytes,
        spaceKeyMaterial: keyMaterial,
        blobHash: tombstoneBlobHash,
      );
    }
    return null;
  }

  static Uint8List? _extractChunkBytes(
    Map<Object?, Object?>? raw, {
    required String primaryKey,
    required String fallbackKey,
    required String base64Key,
  }) {
    if (raw == null) return null;
    final direct =
        _davUint8List(raw[primaryKey]) ?? _davUint8List(raw[fallbackKey]);
    if (direct != null && direct.isNotEmpty) return direct;
    final b64 = _davNullableTrimmedString(raw[base64Key]);
    if (b64 != null) {
      try {
        return Uint8List.fromList(base64Decode(b64));
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Future<
    ({
      bool verified,
      String initiatorMemberId,
      String initiatorDisplayName,
      int unboundAtMs,
      String reason,
      int bytesSent,
      int bytesReceived,
    })
  >
  _fetchAndVerifyWebDavTombstone(String relativePath) async {
    final fallbackNow = _nowMsProvider();
    if (_disposed ||
        _config == null ||
        relativePath.trim().isEmpty ||
        LanAddressGuard.containsVaultOrTraversal(relativePath)) {
      return (
        verified: false,
        initiatorMemberId: '',
        initiatorDisplayName: '',
        unboundAtMs: fallbackNow,
        reason: RemoteUnbindSignal.errorCodeSpaceUnbound,
        bytesSent: 0,
        bytesReceived: 0,
      );
    }
    var sent = 0;
    var recv = 0;
    Uint8List? encryptedBytes;
    try {
      final getRaw = await _channel.invokeMapMethod<Object?, Object?>(
        'webDavGetEncrypted',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'kind': 'unbind_tombstone',
          'relativePath': relativePath,
        },
      );
      sent += _asInt(getRaw?['bytesSent']);
      recv += _asInt(getRaw?['bytesReceived']);
      if (_davBool(getRaw?['ok'])) {
        encryptedBytes = _davUint8List(getRaw?['encryptedBytes']);
        if (encryptedBytes != null && recv == 0) {
          recv += encryptedBytes.length;
        }
      }
    } catch (_) {
      encryptedBytes = null;
    }
    if (encryptedBytes == null || encryptedBytes.length < 28) {
      return (
        verified: false,
        initiatorMemberId: '',
        initiatorDisplayName: '',
        unboundAtMs: fallbackNow,
        reason: RemoteUnbindSignal.errorCodeSpaceUnbound,
        bytesSent: sent,
        bytesReceived: recv,
      );
    }

    final spaceId = _config!.spaceId;
    final tombstoneBlobHash = WebDavPathSpec.unbindTombstoneBlobHash(spaceId);
    Uint8List? decryptedBytes;
    try {
      final decRaw = await _channel.invokeMapMethod<Object?, Object?>(
        'decryptChunk',
        <String, Object?>{
          'spaceId': spaceId,
          'blobHash': tombstoneBlobHash,
          'blobSha256': tombstoneBlobHash,
          'chunkIndex': 0,
          'encryptedBytes': encryptedBytes,
        },
      );
      decryptedBytes = _extractChunkBytes(
        decRaw,
        primaryKey: 'plainBytes',
        fallbackKey: 'plaintext',
        base64Key: 'plaintextBase64',
      );
    } on MissingPluginException {
      decryptedBytes = null;
    } on PlatformException {
      decryptedBytes = null;
    } catch (_) {
      decryptedBytes = null;
    }
    if (decryptedBytes == null) {
      final keyMaterial = _davNullableTrimmedString(
        _config?.extra['spaceKeyMaterial'],
      );
      if (keyMaterial != null && keyMaterial.isNotEmpty) {
        try {
          decryptedBytes = SyncCryptoHelper.openBlob(
            sealedBytes: encryptedBytes,
            spaceKeyMaterial: keyMaterial,
            blobHash: tombstoneBlobHash,
          );
        } catch (_) {
          decryptedBytes = null;
        }
      }
    }
    if (decryptedBytes == null || decryptedBytes.isEmpty) {
      return (
        verified: false,
        initiatorMemberId: '',
        initiatorDisplayName: '',
        unboundAtMs: fallbackNow,
        reason: RemoteUnbindSignal.errorCodeSpaceUnbound,
        bytesSent: sent,
        bytesReceived: recv,
      );
    }

    try {
      final decoded = jsonDecode(utf8.decode(decryptedBytes));
      if (decoded is! Map) {
        throw const FormatException('Tombstone payload is not a JSON object');
      }
      final status = _davTrimmedString(decoded['status']).toUpperCase();
      final decodedHash = _davTrimmedString(
        decoded['spaceIdHash'],
      ).toLowerCase();
      final expectedHash = SyncCryptoHelper.lanSpaceIdHash(spaceId);
      final decodedSpaceId = _davNullableTrimmedString(decoded['spaceId']);
      if (status != RemoteUnbindSignal.errorCodeSpaceUnbound ||
          decodedHash != expectedHash ||
          (decodedSpaceId != null && decodedSpaceId != spaceId)) {
        return (
          verified: false,
          initiatorMemberId: '',
          initiatorDisplayName: '',
          unboundAtMs: fallbackNow,
          reason: RemoteUnbindSignal.errorCodeSpaceUnbound,
          bytesSent: sent,
          bytesReceived: recv,
        );
      }
      return (
        verified: true,
        initiatorMemberId: _davTrimmedString(decoded['initiatorMemberId']),
        initiatorDisplayName: _davTrimmedString(
          decoded['initiatorDisplayName'],
        ),
        unboundAtMs: _asInt(decoded['unboundAtMs'], fallback: fallbackNow),
        reason: _davTrimmedString(
          decoded['reason'],
          fallback: RemoteUnbindSignal.errorCodeSpaceUnbound,
        ),
        bytesSent: sent,
        bytesReceived: recv,
      );
    } catch (_) {
      return (
        verified: false,
        initiatorMemberId: '',
        initiatorDisplayName: '',
        unboundAtMs: fallbackNow,
        reason: RemoteUnbindSignal.errorCodeSpaceUnbound,
        bytesSent: sent,
        bytesReceived: recv,
      );
    }
  }

  bool _checkAndEmitSpaceUnbound(
    Map<Object?, Object?>? raw, {
    bool verifiedCryptographically = false,
    String? initiatorMemberIdOverride,
    String? initiatorDisplayNameOverride,
    int? unboundAtMsOverride,
    String? reasonOverride,
  }) {
    if (raw == null || _config == null) return false;
    final isGone =
        _davBool(raw['spaceUnbound']) ||
        _asInt(raw['statusCode']) == RemoteUnbindSignal.httpStatusGone ||
        _davNullableTrimmedString(raw['errorCode'])?.toUpperCase() ==
            RemoteUnbindSignal.errorCodeSpaceUnbound;
    if (!isGone) return false;
    // V112-P0-06：绝不盲信服务端/目录项返回的 verifiedCryptographically 布尔值，
    // 仅接受客户端本地/原生解密验签后显式传入的 verifiedCryptographically。
    if (!_disposed) {
      _remoteUnbindController.add(
        RemoteUnbindSignal(
          spaceId: _config!.spaceId,
          initiatorMemberId:
              initiatorMemberIdOverride ??
              _davTrimmedString(raw['unboundByMemberId']),
          initiatorDisplayName: initiatorDisplayNameOverride ?? '',
          unboundAtMs:
              unboundAtMsOverride ??
              _asInt(raw['unboundAtMs'], fallback: _nowMsProvider()),
          viaOfflineTombstone: true,
          statusCode: RemoteUnbindSignal.httpStatusGone,
          sourceTransport: SyncTransportKind.webdav,
          reason: reasonOverride ?? RemoteUnbindSignal.errorCodeSpaceUnbound,
          verifiedCryptographically: verifiedCryptographically,
        ),
      );
    }
    return true;
  }

  String get _endpointSummary {
    final ep = _validatedEndpoint;
    if (ep == null) return 'webdav://unconfigured';
    final portSuffix = ep.hasPort && ep.port != 443 ? ':${ep.port}' : '';
    return 'https://${ep.host}$portSuffix';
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
        transportKind: SyncTransportKind.webdav,
        direction: direction,
        category: category,
        bytes: bytes,
        timestampMs: _nowMsProvider(),
        endpointSummary: _endpointSummary,
      ),
    );
  }

  @override
  Future<bool> connect(SyncTransportConfig config) async {
    if (_disposed) return false;

    final rawUrl =
        (config.webdavBaseUrl ??
                config.endpointUrl ??
                _davNullableTrimmedString(config.extra['webdavUrl']))
            ?.trim();
    if (rawUrl == null || rawUrl.isEmpty) {
      _recordLastFailure(
        errorCode: 'webdav_unconfigured',
        errorMessage: '未配置加密网盘地址',
      );
      _validatedEndpoint = null;
      _connected = false;
      _setState(SyncTransportConnectionState.unconfigured);
      return false;
    }

    if (!LanAddressGuard.isSafeIdentifier(config.spaceId) ||
        !WebDavPathSpec.isValidMemberId(config.memberId) ||
        !LanAddressGuard.isSafeIdentity(config.deviceId)) {
      _recordLastFailure(
        errorCode: 'invalid_identity',
        errorMessage: '空间或成员标识不符合安全规范',
      );
      _validatedEndpoint = null;
      _connected = false;
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    final allowPrivateLan = _davBool(config.extra['allowPrivateLanHttps']);
    final validated = WebDavPathSpec.validateHttpsEndpoint(
      rawUrl,
      allowPrivateLanHttps: allowPrivateLan,
    );
    if (validated == null) {
      _recordLastFailure(
        errorCode: 'invalid_https_endpoint',
        errorMessage: '加密网盘地址仅支持合法 HTTPS 链接，请核对配置',
      );
      _validatedEndpoint = null;
      _connected = false;
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    final cleanRoot = WebDavPathSpec.sanitizeRootFolder(config.webdavRootPath);
    if (cleanRoot == null) {
      _recordLastFailure(
        errorCode: 'invalid_root_folder',
        errorMessage: '加密网盘同步目录不符合安全规范',
      );
      _validatedEndpoint = null;
      _connected = false;
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    final nextUsernameRaw =
        (config.webdavUsername ??
                _davNullableTrimmedString(config.extra['webdavUsername']))
            ?.trim();
    final nextUsername =
        (nextUsernameRaw != null && nextUsernameRaw.isNotEmpty)
        ? nextUsernameRaw
        : null;
    final previousSpaceId = _config?.spaceId;
    final previousRepoId = activeRepositoryIdentity;
    final nextRepoId = SyncRepositoryIdentityHelper.buildWebDavRepoId(
      validated.toString(),
      rootPath: cleanRoot,
      username: nextUsername,
    );
    if ((previousSpaceId != null && previousSpaceId != config.spaceId) ||
        (previousRepoId != null &&
            nextRepoId != null &&
            previousRepoId != nextRepoId)) {
      _resetSpaceCaches();
    }

    final password = _davNullableTrimmedString(config.extra['webdavPassword']);
    final presetId = _davTrimmedString(
      config.extra['webdavPresetId'],
      fallback: 'custom',
    );
    final bool Function()? commitGate =
        config.extra[commitGateExtraKey] is bool Function()
        ? config.extra[commitGateExtraKey] as bool Function()
        : null;
    final Object? rawCommitGeneration = config.extra[commitGenerationExtraKey];
    final int? providedCommitGeneration =
        rawCommitGeneration is int && rawCommitGeneration > 0
        ? rawCommitGeneration
        : null;
    final void Function(String phase)? commitPhaseCallback =
        config.extra[commitPhaseCallbackExtraKey] is void Function(String)
        ? config.extra[commitPhaseCallbackExtraKey] as void Function(String)
        : null;
    if (commitGate != null && !commitGate()) {
      return false;
    }
    final sanitizedConfig = _stripSensitiveConfigSecrets(config);

    // 绝不将明文 webdavPassword 或运行时门控闭包长期驻留在 _config 堆内存中。
    _connectionGeneration += 1;
    _config = sanitizedConfig;
    _validatedEndpoint = validated;
    _sanitizedRootFolder = cleanRoot;
    _activeUsername = nextUsername;
    _clearLastFailure();
    _setState(SyncTransportConnectionState.connecting);

    final bool hasNewCredentials =
        password != null &&
        password.isNotEmpty &&
        nextUsername != null &&
        nextUsername.isNotEmpty;
    final int? effectiveCommitGeneration = hasNewCredentials
        ? (providedCommitGeneration ?? allocateCommitGeneration())
        : null;

    var enteredCommitPhase = false;
    try {
      commitPhaseCallback?.call('probing');
      // P1-3 原子 Validate-Before-Commit：携带新凭据时先在纯内存完成远端鉴权与目录探针校验，
      // 严禁在全部远端网络往返通过且门控放行前覆写原生安全存储里的旧凭据。
      final testRaw = await _channel.invokeMapMethod<Object?, Object?>(
        'testWebDavConnection',
        <String, Object?>{
          'spaceId': sanitizedConfig.spaceId,
          'memberId': sanitizedConfig.memberId,
          'endpointUrl': validated.toString(),
          'rootFolder': _sanitizedRootFolder,
          'remoteBasePath': _sanitizedRootFolder,
          'allowPrivateLanHttps': allowPrivateLan,
          'ensureDirs': true,
          if (hasNewCredentials) ...<String, Object?>{
            'probeOnly': true,
            'username': nextUsername,
            'password': password,
          },
        },
      );
      final ok = _davBool(testRaw?['ok']);
      final sent = _asInt(
        testRaw?['bytesSent'],
        fallback: _asInt(testRaw?['sentBytes']),
      );
      final recv = _asInt(
        testRaw?['bytesReceived'],
        fallback: _asInt(testRaw?['receivedBytes']),
      );
      if (sent > 0) {
        _emitTraffic(
          direction: TrafficDirection.upload,
          category: TrafficCategory.handshake,
          bytes: sent,
        );
      }
      if (recv > 0) {
        _emitTraffic(
          direction: TrafficDirection.download,
          category: TrafficCategory.handshake,
          bytes: recv,
        );
      }

      if (_disposed || (commitGate != null && !commitGate())) {
        _connected = false;
        if (!_disposed) {
          _setState(SyncTransportConnectionState.disconnected);
        }
        commitPhaseCallback?.call('failed');
        return false;
      }

      if (!ok) {
        final statusCode = _davFiniteInt(testRaw?['statusCode']);
        final errCode = _resolveWebDavErrorCode(
          testRaw,
          fallback: 'webdav_connect_failed',
        );
        final errMsg = _davTrimmedString(
          testRaw?['errorMessage'],
          fallback: isMissingCredentialsFailureCode(
            statusCode: statusCode,
            errorCode: errCode,
          )
              ? '本机缺少加密网盘凭据，请重新登录验证'
              : (isCredentialFailureCode(
                    statusCode: statusCode,
                    errorCode: errCode,
                  )
                  ? 'WebDAV 授权校验失败（$errCode）'
                  : '无法连接加密网盘服务'),
        );
        _recordLastFailure(
          statusCode: statusCode,
          errorCode: errCode,
          errorMessage: errMsg,
        );
        _connected = false;
        _setState(SyncTransportConnectionState.error);
        commitPhaseCallback?.call('failed');
        return false;
      }

      if (hasNewCredentials) {
        final int commitGen = effectiveCommitGeneration!;
        if (_disposed ||
            (commitGate != null && !commitGate()) ||
            commitGen <= _lastCommittedGenerationForChannel(_channel)) {
          _connected = false;
          if (!_disposed) {
            _setState(SyncTransportConnectionState.disconnected);
          }
          commitPhaseCallback?.call('failed');
          return false;
        }
        enteredCommitPhase = true;
        commitPhaseCallback?.call('committing');
        final cfgRaw = await _channel.invokeMapMethod<Object?, Object?>(
          'saveWebDavConfig',
          <String, Object?>{
            'spaceId': sanitizedConfig.spaceId,
            'presetId': presetId,
            'endpointUrl': validated.toString(),
            'rootFolder': _sanitizedRootFolder,
            'remoteBasePath': _sanitizedRootFolder,
            'username': nextUsername,
            'password': password,
            'allowPrivateLanHttps': allowPrivateLan,
            'commitGeneration': commitGen,
          },
        );
        final bool staleCommit =
            _davBool(cfgRaw?['staleCommit']) ||
            _davNullableTrimmedString(cfgRaw?['errorCode'])?.toLowerCase() ==
                'stale_webdav_commit';
        final int nativeCommittedGen = _davFiniteInt(
          cfgRaw?['committedGeneration'],
        );
        if (nativeCommittedGen > 0) {
          _advanceCommittedGenerationForChannel(_channel, nativeCommittedGen);
        }
        if (staleCommit ||
            _disposed ||
            (commitGate != null && !commitGate()) ||
            commitGen < _lastCommittedGenerationForChannel(_channel)) {
          _connected = false;
          if (!_disposed) {
            _setState(SyncTransportConnectionState.disconnected);
          }
          commitPhaseCallback?.call('failed');
          return false;
        }
        if (cfgRaw != null && !_davBool(cfgRaw['ok'], fallback: true)) {
          _recordLastFailure(
            statusCode: _davFiniteInt(cfgRaw['statusCode']),
            errorCode: _resolveWebDavErrorCode(
              cfgRaw,
              fallback: 'webdav_save_config_failed',
            ),
            errorMessage: _davTrimmedString(
              cfgRaw['errorMessage'],
              fallback: '保存加密网盘配置失败',
            ),
          );
          _connected = false;
          _setState(SyncTransportConnectionState.error);
          commitPhaseCallback?.call('failed');
          return false;
        }
        _advanceCommittedGenerationForChannel(_channel, commitGen);
      }

      _clearLastFailure();
      _connected = true;
      _setState(SyncTransportConnectionState.connected);
      commitPhaseCallback?.call('saved');
      return true;
    } on MissingPluginException {
      if (_disposed || (commitGate != null && !commitGate())) {
        _connected = false;
        if (enteredCommitPhase) commitPhaseCallback?.call('failed');
        return false;
      }
      _recordLastFailure(
        errorCode: 'native_plugin_unavailable',
        errorMessage: 'WebDAV 原生通道不可用',
      );
      _connected = false;
      _setState(SyncTransportConnectionState.disconnected);
      commitPhaseCallback?.call('failed');
      return false;
    } on PlatformException catch (e) {
      if (_disposed || (commitGate != null && !commitGate())) {
        _connected = false;
        if (enteredCommitPhase) commitPhaseCallback?.call('failed');
        return false;
      }
      _recordLastFailure(
        errorCode: e.code,
        errorMessage: e.message ?? 'WebDAV 连接异常',
      );
      _connected = false;
      _setState(SyncTransportConnectionState.error);
      commitPhaseCallback?.call('failed');
      return false;
    }
  }

  /// 清除原生侧保存的 WebDAV 加密凭据并断开连接。
  Future<void> clearSavedConfig() async {
    final clearGen = allocateCommitGeneration();
    _advanceCommittedGenerationForChannel(_channel, clearGen);
    await disconnect();
    _resetSpaceCaches();
    _validatedEndpoint = null;
    _activeUsername = null;
    _config = null;
    _setState(SyncTransportConnectionState.unconfigured);
    try {
      await _channel.invokeMethod<Object?>(
        'clearWebDavConfig',
        <String, Object?>{'commitGeneration': clearGen},
      );
    } on MissingPluginException {
      // 无插件环境静默收尾
    } on PlatformException {
      // 清除失败不抛出崩溃
    }
  }

  /// 安全删除远端已确认淘汰的加密文件（如检查点压缩后清理旧 OpLog）。
  Future<bool> deleteRemoteEncrypted(String relativePath) async {
    if (_disposed || !isConfigured || !_connected || _config == null) {
      return false;
    }
    if (!WebDavPathSpec.isSafeRelativeSyncPath(relativePath)) return false;
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'webDavDelete',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'relativePath': relativePath,
        },
      );
      return _davBool(raw?['ok']);
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> disconnect() async {
    _connectionGeneration += 1;
    _connected = false;
    _config = null;
    _pendingPullSourcesById.clear();
    _lastPullOrderedRecords = const <_WebDavPendingSourceRecord>[];
    _setState(
      isConfigured
          ? SyncTransportConnectionState.disconnected
          : SyncTransportConnectionState.unconfigured,
    );
  }

  @override
  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes) async {
    if (_disposed || !isConfigured) {
      return SyncPushResult.failure(
        errorCode: 'unconfigured',
        errorMessage: 'WebDAV 尚未配置',
      );
    }
    if (!_connected || _config == null) {
      return SyncPushResult.failure(
        errorCode: 'not_connected',
        errorMessage: 'WebDAV 通道尚未连接',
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

    final int generation = _connectionGeneration;
    final SyncTransportConfig snapshotConfig = _config!;
    final String expectedSpaceId = snapshotConfig.spaceId;
    final String expectedMemberId = snapshotConfig.memberId;
    final Uri? expectedEndpoint = _validatedEndpoint;
    final String expectedRoot = _sanitizedRootFolder;

    _pushSequence += 1;
    // BE-P2-04：维护单调递增时间戳下界，防止设备系统时钟回调生成小于对端基线的文件名导致漏拉。
    final wallNowMs = _nowMsProvider();
    final monotonicNowMs = wallNowMs > _lastPushedTimestampMs
        ? wallNowMs
        : _lastPushedTimestampMs;
    _lastPushedTimestampMs = monotonicNowMs;
    final safeDevice = _safeDeviceSegment(snapshotConfig.deviceId);
    final rand6 = SyncCryptoHelper.randomHex(6);
    final cursor =
        '${monotonicNowMs.toString().padLeft(15, '0')}_${_pushSequence.toString().padLeft(6, '0')}_${safeDevice}_r$rand6';
    final relativePath = WebDavPathSpec.buildOpLogRelativePath(
      expectedMemberId,
      cursor,
    );

    final stamped = envelopes
        .map((e) => e.copyWith(cursor: cursor))
        .toList(growable: false);
    final payloadJson = await SyncWorkerIsolate.instance.encodeJson(
      <String, Object?>{
        'protocolVersion': kCoupleSyncProtocolVersion,
        'spaceId': expectedSpaceId,
        'cursor': cursor,
        'envelopes': stamped.map((e) => e.toJson()).toList(growable: false),
      },
      complexityHint: stamped.length * 8,
    );
    if (_disposed ||
        generation != _connectionGeneration ||
        !_connected ||
        _config == null ||
        _config!.spaceId != expectedSpaceId ||
        _config!.memberId != expectedMemberId ||
        _validatedEndpoint != expectedEndpoint ||
        _sanitizedRootFolder != expectedRoot) {
      return SyncPushResult.failure(
        errorCode: 'session_changed',
        errorMessage: 'WebDAV 会话已断开或切换，已取消旧批次发送',
      );
    }
    final payloadBytes = Uint8List.fromList(utf8.encode(payloadJson));

    _setState(SyncTransportConnectionState.syncing);
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'webDavPutEncrypted',
        <String, Object?>{
          'spaceId': expectedSpaceId,
          'kind': 'op_log',
          'memberId': expectedMemberId,
          'cursor': cursor,
          'relativePath': relativePath,
          'encryptedBytes': payloadBytes,
        },
      );
      if (_disposed || generation != _connectionGeneration) {
        return SyncPushResult.failure(
          errorCode: 'session_changed',
          errorMessage: 'WebDAV 会话已断开或切换，已忽略过期发送回包',
        );
      }

      final ok = _davBool(raw?['ok']);
      if (_checkAndEmitSpaceUnbound(raw)) {
        _setState(SyncTransportConnectionState.disconnected);
        return SyncPushResult.failure(
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      if (!ok) {
        final statusCode = _davFiniteInt(raw?['statusCode']);
        final errCode = _resolveWebDavErrorCode(
          raw,
          fallback: 'webdav_put_failed',
        );
        final safeMsg = WebDavPathSpec.redactSecrets(
          _davTrimmedString(raw?['errorMessage'], fallback: 'WebDAV 密文写入失败'),
        );
        _recordLastFailure(
          statusCode: statusCode,
          errorCode: errCode,
          errorMessage: safeMsg,
        );
        if (isReauthRequiredFailureCode(
          statusCode: statusCode,
          errorCode: errCode,
          errorMessage: safeMsg,
        )) {
          _connected = false;
          _setState(SyncTransportConnectionState.error);
        } else {
          _setState(SyncTransportConnectionState.connected);
        }
        return SyncPushResult.failure(
          errorCode: errCode,
          errorMessage: safeMsg,
        );
      }
      _clearLastFailure();
      _setState(SyncTransportConnectionState.connected);

      final sent = _asInt(raw?['bytesSent'], fallback: payloadBytes.length);
      final recv = _asInt(raw?['bytesReceived']);
      _emitTraffic(
        direction: TrafficDirection.upload,
        category: TrafficCategory.opLog,
        bytes: sent,
      );
      if (recv > 0) {
        _emitTraffic(
          direction: TrafficDirection.download,
          category: TrafficCategory.opLog,
          bytes: recv,
        );
      }

      return SyncPushResult(
        accepted: true,
        acceptedCount: envelopes.length,
        newCursor: cursor,
        bytesSent: sent,
        bytesReceived: recv,
      );
    } on MissingPluginException {
      _recordLastFailure(
        errorCode: 'native_plugin_unavailable',
        errorMessage: 'WebDAV 原生通道不可用',
      );
      _setState(SyncTransportConnectionState.connected);
      return SyncPushResult.failure(
        errorCode: 'native_plugin_unavailable',
        errorMessage: 'WebDAV 原生通道不可用',
      );
    } on PlatformException catch (e) {
      final safeMsg = WebDavPathSpec.redactSecrets(
        e.message ?? 'WebDAV 异常',
      );
      _recordLastFailure(errorCode: e.code, errorMessage: safeMsg);
      if (isReauthRequiredFailureCode(errorCode: e.code, errorMessage: safeMsg)) {
        _connected = false;
        _setState(SyncTransportConnectionState.error);
      } else {
        _setState(SyncTransportConnectionState.connected);
      }
      return SyncPushResult.failure(
        errorCode: e.code,
        errorMessage: safeMsg,
      );
    }
  }

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    if (_disposed || !isConfigured) {
      return SyncPullResult.failure(
        errorCode: 'unconfigured',
        errorMessage: 'WebDAV 尚未配置',
      );
    }
    if (!_connected || _config == null) {
      return SyncPullResult.failure(
        errorCode: 'not_connected',
        errorMessage: 'WebDAV 通道尚未连接',
      );
    }

    final safeLimit = limit <= 0 ? 100 : limit;
    final partnerMemberId = _davNullableTrimmedString(
      _config!.extra['partnerMemberId'],
    );
    if (partnerMemberId != null &&
        !WebDavPathSpec.isValidMemberId(partnerMemberId)) {
      return SyncPullResult.failure(
        errorCode: 'invalid_member_id',
        errorMessage: '伴侣成员标识非法或触及暗室隔离红线',
      );
    }

    final parsedSince = _decodeSinceCursor(sinceCursor);
    final updatedGroupCursors = Map<String, String>.from(
      parsedSince.groupCursors,
    );
    final legacyCursor = parsedSince.legacyCursor;
    final selfDeviceSeg = _safeDeviceSegment(_config!.deviceId);

    _setState(SyncTransportConnectionState.syncing);
    var totalSent = 0;
    var totalRecv = 0;

    try {
      // 按设备复合游标在 Dart 层精确过滤，传空 sinceCursor 避免原生单游标截断跨设备慢时钟文件。
      final listRaw = await _channel.invokeMapMethod<Object?, Object?>(
        'webDavListOps',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'memberId': _config!.memberId,
          'partnerMemberId': ?partnerMemberId,
          'includeSelfMember': true,
          'sinceCursor': '',
        },
      );
      totalSent += _asInt(listRaw?['bytesSent']);
      totalRecv += _asInt(listRaw?['bytesReceived']);

      final listOk = _davBool(listRaw?['ok']);
      if (_checkAndEmitSpaceUnbound(listRaw)) {
        _setState(SyncTransportConnectionState.disconnected);
        return SyncPullResult.failure(
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      if (!listOk) {
        final statusCode = _davFiniteInt(listRaw?['statusCode']);
        final errCode = _resolveWebDavErrorCode(
          listRaw,
          fallback: 'webdav_list_failed',
        );
        final safeMsg = WebDavPathSpec.redactSecrets(
          _davTrimmedString(
            listRaw?['errorMessage'],
            fallback: 'WebDAV 目录枚举失败',
          ),
        );
        _recordLastFailure(
          statusCode: statusCode,
          errorCode: errCode,
          errorMessage: safeMsg,
        );
        if (isReauthRequiredFailureCode(
          statusCode: statusCode,
          errorCode: errCode,
          errorMessage: safeMsg,
        )) {
          _connected = false;
          _setState(SyncTransportConnectionState.error);
        } else {
          _setState(SyncTransportConnectionState.connected);
        }
        return SyncPullResult.failure(
          errorCode: errCode,
          errorMessage: safeMsg,
        );
      }

      final rawEntries = listRaw?['entries'];
      final allowedMembers = <String>{
        _config!.memberId,
        ?partnerMemberId,
      };
      final observedMembers = <String>{};

      // BE-P2-04：优先审计原生 PROPFIND ops/ Depth:1 返回的真实全部成员目录列表，堵住第 3 成员盲区！
      final rawMemberDirs = listRaw?['memberDirectories'];
      if (rawMemberDirs is List) {
        for (final rawDir in rawMemberDirs) {
          final dirName = _davTrimmedString(rawDir);
          if (dirName.isEmpty) continue;
          if (!WebDavPathSpec.isValidMemberId(dirName)) {
            _setState(SyncTransportConnectionState.error);
            return SyncPullResult.failure(
              errorCode: 'THIRD_PARTY_MEMBER_DETECTED',
              errorMessage:
                  '检测到 WebDAV 网盘存在非法成员目录（$dirName），已阻断同步以保护 1v1 双人空间安全',
            );
          }
          observedMembers.add(dirName);
          if (allowedMembers.length >= CoupleSpace.maxMembers &&
              !allowedMembers.contains(dirName)) {
            _setState(SyncTransportConnectionState.error);
            return SyncPullResult.failure(
              errorCode: 'THIRD_PARTY_MEMBER_DETECTED',
              errorMessage:
                  '检测到 WebDAV 网盘存在异常第 3 位成员目录（$dirName），已阻断同步以保护 1v1 双人空间安全',
            );
          }
        }
        if (observedMembers.length > CoupleSpace.maxMembers) {
          _setState(SyncTransportConnectionState.error);
          return SyncPullResult.failure(
            errorCode: 'THIRD_PARTY_MEMBER_DETECTED',
            errorMessage: '检测到 WebDAV 网盘成员目录超出 2 人上限，已阻断同步',
          );
        }
      }

      final legacyDevSeg = legacyCursor != null
          ? _extractOpDeviceSegment(legacyCursor)
          : null;
      String? tombstoneRelativePath;
      final candidates = <_WebDavOpRef>[];
      if (rawEntries is List) {
        for (final entry in rawEntries) {
          if (entry is! Map) continue;
          final name = _davTrimmedString(entry['name']);
          final rawRelPath = _davTrimmedString(entry['relativePath']);
          if (name == WebDavPathSpec.unbindTombstoneFileName ||
              rawRelPath == WebDavPathSpec.unbindTombstoneFileName ||
              rawRelPath.endsWith(
                '/${WebDavPathSpec.unbindTombstoneFileName}',
              )) {
            // V112-P0-06 / R1-S-06：绝不在此处直接短路跳过同批其他加密 OpLog（其中可能含加密签名的 spaceUnbind OpLog），
            // 记录墓碑路径，待常规 OpLog 完整拉回后再按需下载并本地解密验签。
            tombstoneRelativePath ??= rawRelPath.isNotEmpty
                ? rawRelPath
                : WebDavPathSpec.unbindTombstoneFileName;
            continue;
          }

          final memberId = _davTrimmedString(entry['memberId']);
          if (memberId.isNotEmpty && WebDavPathSpec.isValidMemberId(memberId)) {
            observedMembers.add(memberId);
            // V11.2 1v1 成员名册审计：若网盘出现异常第 3 个 ops/<unknownMemberId>/ 目录，立刻阻断同步！
            if (allowedMembers.length >= CoupleSpace.maxMembers &&
                !allowedMembers.contains(memberId)) {
              _setState(SyncTransportConnectionState.error);
              return SyncPullResult.failure(
                errorCode: 'THIRD_PARTY_MEMBER_DETECTED',
                errorMessage:
                    '检测到 WebDAV 网盘存在异常第 3 位成员目录（$memberId），已阻断同步以保护 1v1 双人空间安全',
              );
            }
          }
          if (observedMembers.length > CoupleSpace.maxMembers) {
            _setState(SyncTransportConnectionState.error);
            return SyncPullResult.failure(
              errorCode: 'THIRD_PARTY_MEMBER_DETECTED',
              errorMessage: '检测到 WebDAV 网盘成员目录超出 2 人上限，已阻断同步',
            );
          }

          var cursor = _davTrimmedString(entry['cursor']);
          if (cursor.isEmpty) {
            if (name.endsWith(WebDavPathSpec.encExtension)) {
              cursor = name.substring(
                0,
                name.length - WebDavPathSpec.encExtension.length,
              );
            }
          }
          if (!WebDavPathSpec.isValidMemberId(memberId) ||
              !WebDavPathSpec.isValidCursor(cursor)) {
            continue;
          }
          // 跳过本机自己推送的 OpLog 文件（同账号另一台设备不同 deviceId 保留拉取），
          // 并顺便吸收历史最大时间戳作为时钟回调单调下界。
          final devSeg = _extractOpDeviceSegment(cursor);
          if (memberId == _config!.memberId &&
              devSeg != null &&
              devSeg == selfDeviceSeg) {
            final selfTs = _extractOpTimestampMs(cursor);
            if (selfTs != null && selfTs > _lastPushedTimestampMs) {
              _lastPushedTimestampMs = selfTs;
            }
            continue;
          }

          final groupKey = _extractOpGroupKey(memberId, cursor);
          // BE-P2-04：对未出现在 groupCursors 中的新设备组不套用 legacyCursor，避免慢时钟新设备漏拉。
          final String? groupBaseline;
          if (updatedGroupCursors.containsKey(groupKey)) {
            groupBaseline = updatedGroupCursors[groupKey];
          } else if (legacyCursor != null && devSeg == legacyDevSeg) {
            groupBaseline = legacyCursor;
          } else {
            groupBaseline = null;
          }
          if (groupBaseline != null &&
              groupBaseline.isNotEmpty &&
              cursor.compareTo(groupBaseline) <= 0) {
            continue;
          }
          final relPath = WebDavPathSpec.buildOpLogRelativePath(
            memberId,
            cursor,
          );
          if (_pulledOpPaths.contains(relPath)) continue;
          candidates.add(
            _WebDavOpRef(
              memberId: memberId,
              groupKey: groupKey,
              cursor: cursor,
              relativePath: relPath,
            ),
          );
        }
      }

      candidates.sort((a, b) {
        final byCursor = a.cursor.compareTo(b.cursor);
        if (byCursor != 0) return byCursor;
        return a.groupKey.compareTo(b.groupKey);
      });

      final allEnvelopes = <SyncEnvelopeV1>[];
      final pulledSources = <SyncPulledSourceItem>[];
      final batchRecords = <_WebDavPendingSourceRecord>[];
      final blockedGroups = <String>{};
      final previewGroupCursors = Map<String, String>.from(updatedGroupCursors);
      var failedSourceCount = 0;
      String? firstErrorCode;
      String? firstErrorMessage;
      var hasCorruptedSource = false;
      var hasAdvanceableSelfEcho = false;
      var hasMore = false;

      _pendingPullSourcesById.clear();
      _lastPullOrderedRecords = const <_WebDavPendingSourceRecord>[];

      for (var i = 0; i < candidates.length; i++) {
        if (allEnvelopes.length >= safeLimit) {
          hasMore = true;
          break;
        }
        final item = candidates[i];
        final getRaw = await _channel.invokeMapMethod<Object?, Object?>(
          'webDavGetEncrypted',
          <String, Object?>{
            'spaceId': _config!.spaceId,
            'kind': 'op_log',
            'memberId': item.memberId,
            'cursor': item.cursor,
            'relativePath': item.relativePath,
          },
        );
        totalSent += _asInt(getRaw?['bytesSent']);
        totalRecv += _asInt(getRaw?['bytesReceived']);
        if (_checkAndEmitSpaceUnbound(getRaw)) {
          _setState(SyncTransportConnectionState.disconnected);
          return SyncPullResult.failure(
            errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
            errorMessage: '对方已解除双人绑定',
          );
        }

        final getOk = _davBool(getRaw?['ok']);
        final data = getOk ? _davUint8List(getRaw?['encryptedBytes']) : null;
        if (!getOk || data == null || data.isEmpty) {
          // 单文件下载失败或返回空体：立即冻结该设备组游标，绝不写入 _pulledOpPaths，保证下次重试！
          blockedGroups.add(item.groupKey);
          failedSourceCount += 1;
          if (firstErrorCode == null) {
            firstErrorCode = !getOk
                ? _resolveWebDavErrorCode(getRaw, fallback: 'webdav_get_failed')
                : 'webdav_empty_payload';
            firstErrorMessage = WebDavPathSpec.redactSecrets(
              _davTrimmedString(
                getRaw?['errorMessage'],
                fallback: !getOk ? 'WebDAV 文件拉取失败' : 'WebDAV 文件返回空内容',
              ),
            );
          }
          final failedRecord = _WebDavPendingSourceRecord(
            sourceId: item.relativePath,
            groupKey: item.groupKey,
            cursor: item.cursor,
            downloadFailed: true,
            selfEchoOnly: false,
            decodeCorrupted: false,
          );
          batchRecords.add(failedRecord);
          _pendingPullSourcesById[item.relativePath] = failedRecord;
          continue;
        }
        if (_asInt(getRaw?['bytesReceived']) == 0) {
          totalRecv += data.length;
        }

        final decodedBatch = _decodeEnvelopesBatchDetailed(
          data: data,
          expectedSpaceId: _config!.spaceId,
          selfDeviceId: _config!.deviceId,
          fallbackCursor: item.cursor,
        );

        if (decodedBatch.decodeCorrupted) {
          // 确定性格式损坏毒丸：绝不静默推进游标，交由 Store 隔离决策后在 acknowledgePullBatch 推进。
          hasCorruptedSource = true;
          blockedGroups.add(item.groupKey);
          pulledSources.add(
            SyncPulledSourceItem(
              sourceId: item.relativePath,
              groupKey: item.groupKey,
              cursor: item.cursor,
              envelopeIds: const <String>[],
              selfEchoOnly: false,
              decodeCorrupted: true,
            ),
          );
          final corruptedRecord = _WebDavPendingSourceRecord(
            sourceId: item.relativePath,
            groupKey: item.groupKey,
            cursor: item.cursor,
            downloadFailed: false,
            selfEchoOnly: false,
            decodeCorrupted: true,
          );
          batchRecords.add(corruptedRecord);
          _pendingPullSourcesById[item.relativePath] = corruptedRecord;
          continue;
        }

        if (decodedBatch.selfEchoOnly) {
          // 仅含本机自推回声：待 Store 确认后再通过 acknowledgePullBatch 写入 _pulledOpPaths 并推进游标。
          pulledSources.add(
            SyncPulledSourceItem(
              sourceId: item.relativePath,
              groupKey: item.groupKey,
              cursor: item.cursor,
              envelopeIds: const <String>[],
              selfEchoOnly: true,
              decodeCorrupted: false,
            ),
          );
          final echoRecord = _WebDavPendingSourceRecord(
            sourceId: item.relativePath,
            groupKey: item.groupKey,
            cursor: item.cursor,
            downloadFailed: false,
            selfEchoOnly: true,
            decodeCorrupted: false,
          );
          batchRecords.add(echoRecord);
          _pendingPullSourcesById[item.relativePath] = echoRecord;
          if (!blockedGroups.contains(item.groupKey)) {
            hasAdvanceableSelfEcho = true;
            final prev = previewGroupCursors[item.groupKey];
            if (prev == null || item.cursor.compareTo(prev) > 0) {
              previewGroupCursors[item.groupKey] = item.cursor;
            }
          }
          continue;
        }

        allEnvelopes.addAll(decodedBatch.foreignEnvelopes);
        final envIds = decodedBatch.foreignEnvelopes
            .map((e) => e.envelopeId)
            .toList(growable: false);
        pulledSources.add(
          SyncPulledSourceItem(
            sourceId: item.relativePath,
            groupKey: item.groupKey,
            cursor: item.cursor,
            envelopeIds: List<String>.unmodifiable(envIds),
            selfEchoOnly: false,
            decodeCorrupted: false,
          ),
        );
        final okRecord = _WebDavPendingSourceRecord(
          sourceId: item.relativePath,
          groupKey: item.groupKey,
          cursor: item.cursor,
          downloadFailed: false,
          selfEchoOnly: false,
          decodeCorrupted: false,
        );
        batchRecords.add(okRecord);
        _pendingPullSourcesById[item.relativePath] = okRecord;
        // 严禁在 pullEnvelopes 中提前调用 _recordPulledOpPath，统一延后至 acknowledgePullBatch！
        if (!blockedGroups.contains(item.groupKey)) {
          final prev = previewGroupCursors[item.groupKey];
          if (prev == null || item.cursor.compareTo(prev) > 0) {
            previewGroupCursors[item.groupKey] = item.cursor;
          }
        }
      }

      _lastPullOrderedRecords = List<_WebDavPendingSourceRecord>.unmodifiable(
        batchRecords,
      );

      if (tombstoneRelativePath != null &&
          allEnvelopes.isEmpty &&
          failedSourceCount == 0 &&
          !hasCorruptedSource) {
        final tombstoneCheck = await _fetchAndVerifyWebDavTombstone(
          tombstoneRelativePath,
        );
        totalSent += tombstoneCheck.bytesSent;
        totalRecv += tombstoneCheck.bytesReceived;
        if (totalSent > 0) {
          _emitTraffic(
            direction: TrafficDirection.upload,
            category: TrafficCategory.opLog,
            bytes: totalSent,
          );
        }
        if (totalRecv > 0) {
          _emitTraffic(
            direction: TrafficDirection.download,
            category: TrafficCategory.opLog,
            bytes: totalRecv,
          );
        }
        _checkAndEmitSpaceUnbound(
          const <String, Object?>{
            'spaceUnbound': true,
            'statusCode': RemoteUnbindSignal.httpStatusGone,
            'errorCode': RemoteUnbindSignal.errorCodeSpaceUnbound,
          },
          verifiedCryptographically: tombstoneCheck.verified,
          initiatorMemberIdOverride: tombstoneCheck.initiatorMemberId,
          initiatorDisplayNameOverride: tombstoneCheck.initiatorDisplayName,
          unboundAtMsOverride: tombstoneCheck.unboundAtMs,
          reasonOverride: tombstoneCheck.reason,
        );
        _setState(
          tombstoneCheck.verified
              ? SyncTransportConnectionState.disconnected
              : SyncTransportConnectionState.connected,
        );
        return SyncPullResult.failure(
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '检测到远端解绑墓碑（unbind_tombstone.enc），对方已解除双人绑定',
        );
      }

      if (totalSent > 0) {
        _emitTraffic(
          direction: TrafficDirection.upload,
          category: TrafficCategory.opLog,
          bytes: totalSent,
        );
      }
      if (totalRecv > 0) {
        _emitTraffic(
          direction: TrafficDirection.download,
          category: TrafficCategory.opLog,
          bytes: totalRecv,
        );
      }

      // 诚实报告全失败：503 / 超时等失败绝不伪装为成功空批次！
      if (allEnvelopes.isEmpty &&
          failedSourceCount > 0 &&
          !hasAdvanceableSelfEcho) {
        final errCode = firstErrorCode ?? 'webdav_pull_failed';
        final errMsg = firstErrorMessage ?? 'WebDAV 文件拉取失败';
        _recordLastFailure(errorCode: errCode, errorMessage: errMsg);
        if (isReauthRequiredFailureCode(
          errorCode: errCode,
          errorMessage: errMsg,
        )) {
          _connected = false;
          _setState(SyncTransportConnectionState.error);
        } else {
          _setState(SyncTransportConnectionState.connected);
        }
        return SyncPullResult.failure(
          errorCode: errCode,
          errorMessage: errMsg,
          failedSourceCount: failedSourceCount,
        );
      }

      final safePreviewCursor = _encodeCompositeCursor(
        previewGroupCursors,
        fallback: sinceCursor,
      );

      if (failedSourceCount > 0) {
        final errCode = firstErrorCode ?? 'webdav_pull_failed';
        final errMsg = firstErrorMessage ?? '部分 WebDAV 文件拉取失败';
        _recordLastFailure(errorCode: errCode, errorMessage: errMsg);
        if (isReauthRequiredFailureCode(
          errorCode: errCode,
          errorMessage: errMsg,
        )) {
          _connected = false;
          _setState(SyncTransportConnectionState.error);
        } else {
          _setState(SyncTransportConnectionState.connected);
        }
        return SyncPullResult(
          envelopes: List<SyncEnvelopeV1>.unmodifiable(allEnvelopes),
          nextCursor: safePreviewCursor,
          hasMore: false,
          bytesSent: totalSent,
          bytesReceived: totalRecv,
          partialFailure: true,
          failedSourceCount: failedSourceCount,
          partialErrorCode: errCode,
          partialErrorMessage: errMsg,
          pulledSources: List<SyncPulledSourceItem>.unmodifiable(pulledSources),
        );
      }

      _clearLastFailure();
      _setState(SyncTransportConnectionState.connected);
      return SyncPullResult(
        envelopes: List<SyncEnvelopeV1>.unmodifiable(allEnvelopes),
        nextCursor: safePreviewCursor,
        hasMore: hasMore || tombstoneRelativePath != null,
        bytesSent: totalSent,
        bytesReceived: totalRecv,
        pulledSources: List<SyncPulledSourceItem>.unmodifiable(pulledSources),
      );
    } on MissingPluginException {
      _recordLastFailure(
        errorCode: 'native_plugin_unavailable',
        errorMessage: 'WebDAV 原生通道不可用',
      );
      _setState(SyncTransportConnectionState.connected);
      return SyncPullResult.failure(
        errorCode: 'native_plugin_unavailable',
        errorMessage: 'WebDAV 原生通道不可用',
      );
    } on PlatformException catch (e) {
      final safeMsg = WebDavPathSpec.redactSecrets(
        e.message ?? 'WebDAV 拉取异常',
      );
      _recordLastFailure(errorCode: e.code, errorMessage: safeMsg);
      if (isReauthRequiredFailureCode(errorCode: e.code, errorMessage: safeMsg)) {
        _connected = false;
        _setState(SyncTransportConnectionState.error);
      } else {
        _setState(SyncTransportConnectionState.connected);
      }
      return SyncPullResult.failure(
        errorCode: e.code,
        errorMessage: safeMsg,
      );
    }
  }

  /// 两阶段拉取确认：仅在 Store 真正完成解密合入落盘或毒丸隔离决策后，
  /// 按设备组严格有序前缀写入 `_pulledOpPaths` 并推进复合游标。
  @override
  String? acknowledgePullBatch({
    String? baseCursor,
    required Set<String> acceptedSourceIds,
    Set<String> quarantinedSourceIds = const <String>{},
    Set<String> failedSourceIds = const <String>{},
  }) {
    final parsedBase = _decodeSinceCursor(baseCursor);
    final updatedGroupCursors = Map<String, String>.from(
      parsedBase.groupCursors,
    );
    final frozenGroups = <String>{};

    for (final record in _lastPullOrderedRecords) {
      final sourceId = record.sourceId;
      final isFailed =
          record.downloadFailed || failedSourceIds.contains(sourceId);
      final isAcknowledged =
          !isFailed &&
          (acceptedSourceIds.contains(sourceId) ||
              quarantinedSourceIds.contains(sourceId));

      if (!isAcknowledged) {
        // 下载期失败、Store 处理失败或尚未确认的源项：冻结该组游标且绝不写入 _pulledOpPaths，
        // 确保失败项的 cursor > 冻结后的组游标，下次重拉必定补齐。
        frozenGroups.add(record.groupKey);
        continue;
      }

      _recordPulledOpPath(sourceId);
      if (!frozenGroups.contains(record.groupKey)) {
        final prev = updatedGroupCursors[record.groupKey];
        if (prev == null || record.cursor.compareTo(prev) > 0) {
          updatedGroupCursors[record.groupKey] = record.cursor;
        }
      }
    }

    return _encodeCompositeCursor(updatedGroupCursors, fallback: baseCursor);
  }

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    if (_disposed || !isConfigured) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'unconfigured',
      );
    }
    if (!_connected || _config == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }

    final String normalizedHash;
    final String relativePath;
    try {
      normalizedHash = WebDavPathSpec.normalizeBlobSha256(blobHash, tier: tier);
      relativePath = WebDavPathSpec.buildBlobRelativePath(
        normalizedHash,
        tier: tier,
      );
    } on FormatException catch (e) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'invalid_blob_hash',
        errorMessage: e.message,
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

    final casKey = '${tier.storageValue}:$normalizedHash';
    if (_knownRemoteBlobs.contains(casKey)) {
      return SyncBlobTransferResult(
        ok: true,
        blobHash: normalizedHash,
        tier: tier,
        bytesTransferred: 0,
      );
    }

    try {
      final cipherSha256 = SyncCryptoHelper.sha256BytesHex(encryptedBytes);
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'webDavPutEncrypted',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'kind': 'blob',
          'sha256': normalizedHash,
          'cipherSha256': cipherSha256,
          'relativePath': relativePath,
          'tier': tier.storageValue,
          'encryptedBytes': encryptedBytes,
        },
      );
      final ok = _davBool(raw?['ok']);
      if (_checkAndEmitSpaceUnbound(raw)) {
        _setState(SyncTransportConnectionState.disconnected);
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      if (!ok) {
        final statusCode = _davFiniteInt(raw?['statusCode']);
        final errCode = _resolveWebDavErrorCode(
          raw,
          fallback: 'webdav_put_blob_failed',
        );
        final safeMsg = WebDavPathSpec.redactSecrets(
          _davTrimmedString(
            raw?['errorMessage'],
            fallback: 'WebDAV 密文块上传失败',
          ),
        );
        if (isReauthRequiredFailureCode(
          statusCode: statusCode,
          errorCode: errCode,
          errorMessage: safeMsg,
        )) {
          _recordLastFailure(
            statusCode: statusCode,
            errorCode: errCode,
            errorMessage: safeMsg,
          );
          _connected = false;
          _setState(SyncTransportConnectionState.error);
        }
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: errCode,
          errorMessage: safeMsg,
        );
      }

      final sent = _asInt(raw?['bytesSent'], fallback: encryptedBytes.length);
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
      final safeMsg = WebDavPathSpec.redactSecrets(
        e.message ?? 'WebDAV 上传异常',
      );
      if (isReauthRequiredFailureCode(errorCode: e.code, errorMessage: safeMsg)) {
        _recordLastFailure(errorCode: e.code, errorMessage: safeMsg);
        _connected = false;
        _setState(SyncTransportConnectionState.error);
      }
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: e.code,
        errorMessage: safeMsg,
      );
    }
  }

  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    bool? verifyBlobHashAsCipherSha256,
  }) async {
    if (_disposed || !isConfigured) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'unconfigured',
      );
    }
    if (!_connected || _config == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }

    final rawKeyIsSha256 = LanAddressGuard.isValidBlobHash(blobHash.trim());
    final String normalizedHash;
    final String relativePath;
    try {
      normalizedHash = WebDavPathSpec.normalizeBlobSha256(blobHash, tier: tier);
      relativePath = WebDavPathSpec.buildBlobRelativePath(
        normalizedHash,
        tier: tier,
      );
    } on FormatException catch (e) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'invalid_blob_hash',
        errorMessage: e.message,
      );
    }

    final strictCipherHash =
        verifyBlobHashAsCipherSha256 ?? this.verifyBlobHashAsCipherSha256;
    try {
      var raw = await _channel.invokeMapMethod<Object?, Object?>(
        'webDavGetEncrypted',
        <String, Object?>{
          'spaceId': _config!.spaceId,
          'kind': 'blob',
          'sha256': normalizedHash,
          'relativePath': relativePath,
          'tier': tier.storageValue,
        },
      );
      if (_checkAndEmitSpaceUnbound(raw)) {
        _setState(SyncTransportConnectionState.disconnected);
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      var ok = _davBool(raw?['ok']);
      var data = _davUint8List(raw?['encryptedBytes']);
      // 向后兼容历史旧版客户端未分层路径 `blobs/<sha>.enc`
      if ((!ok || data == null || data.isEmpty) &&
          tier == SyncBlobTier.thumbnail) {
        final legacyPath = WebDavPathSpec.buildBlobRelativePath(normalizedHash);
        final legacyRaw = await _channel.invokeMapMethod<Object?, Object?>(
          'webDavGetEncrypted',
          <String, Object?>{
            'spaceId': _config!.spaceId,
            'kind': 'blob',
            'sha256': normalizedHash,
            'relativePath': legacyPath,
            'tier': tier.storageValue,
          },
        );
        if (_checkAndEmitSpaceUnbound(legacyRaw)) {
          _setState(SyncTransportConnectionState.disconnected);
          return SyncBlobTransferResult.failure(
            blobHash: normalizedHash,
            tier: tier,
            errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
            errorMessage: '对方已解除双人绑定',
          );
        }
        final legacyOk = _davBool(legacyRaw?['ok']);
        final legacyData = _davUint8List(legacyRaw?['encryptedBytes']);
        if (legacyOk && legacyData != null && legacyData.isNotEmpty) {
          raw = legacyRaw;
          ok = true;
          data = legacyData;
        }
      }
      if (!ok || data == null || data.isEmpty) {
        final statusCode = _davFiniteInt(raw?['statusCode']);
        final errCode = _resolveWebDavErrorCode(raw, fallback: 'not_found');
        final safeMsg = WebDavPathSpec.redactSecrets(
          _davTrimmedString(raw?['errorMessage'], fallback: '远端密文块不存在'),
        );
        if (isReauthRequiredFailureCode(
          statusCode: statusCode,
          errorCode: errCode,
          errorMessage: safeMsg,
        )) {
          _recordLastFailure(
            statusCode: statusCode,
            errorCode: errCode,
            errorMessage: safeMsg,
          );
          _connected = false;
          _setState(SyncTransportConnectionState.error);
        }
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: errCode,
          errorMessage: safeMsg,
        );
      }
      if (data.length < 28) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'e2ee_ciphertext_too_short',
          errorMessage: 'WebDAV 下载密文块长度不足（至少需含 12B Nonce + 16B 认证标签）',
        );
      }
      final expectedCipherSha =
          (_davNullableTrimmedString(raw?['cipherSha256']) ??
                  _davNullableTrimmedString(raw?['contentSha256']))
              ?.toLowerCase();
      if (expectedCipherSha != null) {
        if (!LanAddressGuard.isValidBlobHash(expectedCipherSha) ||
            !SyncCryptoHelper.constantTimeEquals(
              utf8.encode(SyncCryptoHelper.sha256BytesHex(data)),
              utf8.encode(expectedCipherSha),
            )) {
          return SyncBlobTransferResult.failure(
            blobHash: normalizedHash,
            tier: tier,
            errorCode: 'blob_hash_mismatch',
            errorMessage: 'WebDAV 下载密文块 SHA-256 校验失败，已拦截损坏或篡改数据',
          );
        }
      } else if (strictCipherHash && rawKeyIsSha256) {
        final actualCipherSha = SyncCryptoHelper.sha256BytesHex(data);
        if (!SyncCryptoHelper.constantTimeEquals(
          utf8.encode(actualCipherSha),
          utf8.encode(normalizedHash),
        )) {
          return SyncBlobTransferResult.failure(
            blobHash: normalizedHash,
            tier: tier,
            errorCode: 'blob_hash_mismatch',
            errorMessage: 'WebDAV 下载密文块 CAS SHA-256 校验失败',
          );
        }
      }

      _recordKnownRemoteBlob('${tier.storageValue}:$normalizedHash');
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
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: 'native_plugin_unavailable',
      );
    } on PlatformException catch (e) {
      final safeMsg = WebDavPathSpec.redactSecrets(
        e.message ?? 'WebDAV 下载异常',
      );
      if (isReauthRequiredFailureCode(errorCode: e.code, errorMessage: safeMsg)) {
        _recordLastFailure(errorCode: e.code, errorMessage: safeMsg);
        _connected = false;
        _setState(SyncTransportConnectionState.error);
      }
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: e.code,
        errorMessage: safeMsg,
      );
    }
  }

  /// WebDAV 为异步网盘同步通道，不支持毫秒级实时同屏信令，优雅返回 `false` 且 0 字节外联。
  @override
  Future<bool> sendCoViewSignal(CoViewState state) async => false;

  @override
  Future<bool> checkHealth() async {
    if (_disposed || !isConfigured || !_connected) return false;
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'testWebDavConnection',
        <String, Object?>{
          'endpointUrl': _validatedEndpoint.toString(),
          'rootFolder': _sanitizedRootFolder,
          'ensureDirs': false,
        },
      );
      final ok = _davBool(raw?['ok']);
      final sent = _asInt(raw?['bytesSent']);
      final recv = _asInt(raw?['bytesReceived']);
      if (sent > 0) {
        _emitTraffic(
          direction: TrafficDirection.upload,
          category: TrafficCategory.handshake,
          bytes: sent,
        );
      }
      if (recv > 0) {
        _emitTraffic(
          direction: TrafficDirection.download,
          category: TrafficCategory.handshake,
          bytes: recv,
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
  Future<void> dispose() async {
    if (_disposed) return;
    _connectionGeneration += 1;
    await disconnect();
    _resetSpaceCaches();
    _validatedEndpoint = null;
    _activeUsername = null;
    _config = null;
    _disposed = true;
    await _stateController.close();
    await _inboundEnvelopeController.close();
    await _inboundCoViewController.close();
    await _trafficController.close();
    await _peersController.close();
    await _remoteUnbindController.close();
  }

  ({
    List<SyncEnvelopeV1> foreignEnvelopes,
    bool selfEchoOnly,
    bool decodeCorrupted,
  })
  _decodeEnvelopesBatchDetailed({
    required Uint8List data,
    required String expectedSpaceId,
    required String selfDeviceId,
    required String fallbackCursor,
  }) {
    try {
      final decoded = jsonDecode(utf8.decode(data));
      final foreignOut = <SyncEnvelopeV1>[];
      var validCount = 0;
      var selfEchoCount = 0;

      void acceptEnvelope(SyncEnvelopeV1 rawEnv) {
        var env = rawEnv;
        if (env.cursor == null || env.cursor!.isEmpty) {
          env = env.copyWith(cursor: fallbackCursor);
        }
        if (env.spaceId != expectedSpaceId ||
            !LanAddressGuard.isSafeEnvelope(env)) {
          return;
        }
        validCount += 1;
        if (env.senderDeviceId == selfDeviceId) {
          selfEchoCount += 1;
        } else {
          foreignOut.add(env);
        }
      }

      if (decoded is Map) {
        final rawList = decoded['envelopes'];
        if (rawList is List) {
          for (final item in rawList) {
            if (item is Map) {
              try {
                final env = SyncEnvelopeV1.fromJson(<String, dynamic>{
                  for (final entry in item.entries)
                    entry.key.toString(): entry.value,
                });
                acceptEnvelope(env);
              } catch (_) {
                // 单条坏信封隔离跳过，防毒丸阻塞批次
              }
            }
          }
        } else if (decoded['envelopeId'] is String) {
          final env = SyncEnvelopeV1.fromJson(<String, dynamic>{
            for (final entry in decoded.entries)
              entry.key.toString(): entry.value,
          });
          acceptEnvelope(env);
        }
      }

      if (validCount == 0) {
        return (
          foreignEnvelopes: const <SyncEnvelopeV1>[],
          selfEchoOnly: false,
          decodeCorrupted: true,
        );
      }
      final isSelfEchoOnly =
          foreignOut.isEmpty && selfEchoCount == validCount;
      return (
        foreignEnvelopes: foreignOut,
        selfEchoOnly: isSelfEchoOnly,
        decodeCorrupted: false,
      );
    } catch (_) {
      return (
        foreignEnvelopes: const <SyncEnvelopeV1>[],
        selfEchoOnly: false,
        decodeCorrupted: true,
      );
    }
  }

  static int _asInt(Object? raw, {int fallback = 0}) =>
      _davFiniteInt(raw, fallback: fallback);

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;
}

class _WebDavOpRef {
  const _WebDavOpRef({
    required this.memberId,
    required this.groupKey,
    required this.cursor,
    required this.relativePath,
  });

  final String memberId;
  final String groupKey;
  final String cursor;
  final String relativePath;
}

class _WebDavPendingSourceRecord {
  const _WebDavPendingSourceRecord({
    required this.sourceId,
    required this.groupKey,
    required this.cursor,
    required this.downloadFailed,
    required this.selfEchoOnly,
    required this.decodeCorrupted,
  });

  final String sourceId;
  final String groupKey;
  final String cursor;
  final bool downloadFailed;
  final bool selfEchoOnly;
  final bool decodeCorrupted;
}
