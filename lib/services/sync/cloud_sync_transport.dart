import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/couple_space_model.dart';
import '../../utils/sync_worker_isolate.dart';
import 'couple_sync_protocol.dart';
import 'lan_realtime_transport.dart';
import 'webdav_sync_transport.dart';

String _cloudTrimmedString(Object? raw, {String fallback = ''}) {
  if (raw is String) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }
  return fallback;
}

String? _cloudNullableTrimmedString(Object? raw) {
  if (raw is String) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
  return null;
}

bool _cloudBool(Object? raw, {bool fallback = false}) {
  if (raw is bool) return raw;
  return fallback;
}

int _cloudFiniteInt(Object? raw, {int fallback = 0}) {
  if (raw is int) return raw;
  if (raw is num && raw.isFinite) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim()) ?? fallback;
  return fallback;
}

int? _cloudNullableFiniteInt(Object? raw) {
  if (raw is int) return raw;
  if (raw is num && raw.isFinite) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

/// 与 `server_blueprint/openapi.yaml` 100% 对齐的 7 个极简云端同步路由常量。
abstract final class CloudApiRoutes {
  static const String healthPath = '/v1/health';
  static const String pairingRoomsPath = '/v1/pairing/rooms';
  static const String sessionRefreshPath = '/v1/sessions/refresh';

  static String spaceOpsPath(String spaceId) => '/v1/spaces/$spaceId/ops';
  static String spaceWsPath(String spaceId) => '/v1/spaces/$spaceId/ws';
  static String spaceBlobsPresignPath(String spaceId) =>
      '/v1/spaces/$spaceId/blobs/presign';
  static String spaceBlobsCommitPath(String spaceId) =>
      '/v1/spaces/$spaceId/blobs/commit';
  static String spaceQuotaPath(String spaceId) => '/v1/spaces/$spaceId/quota';
  static String spaceUnbindPath(String spaceId) => '/v1/spaces/$spaceId/unbind';
  static String spaceDeviceRevokePath(String spaceId, String targetDeviceId) =>
      '/v1/spaces/$spaceId/devices/$targetDeviceId/revoke';
}

/// 云端解绑证明端到端生成回调（密钥驻留上层或原生 Keystore，绝不向传输层传递明文主密钥）。
typedef CloudUnbindProofProvider = Future<String?> Function({
  required String spaceId,
  required String unboundByMemberId,
  required int unboundAtMs,
});

/// 云端解绑证明端到端验签回调（禁止盲信服务端布尔值）。
typedef CloudUnbindProofVerifier = Future<bool> Function({
  required String spaceId,
  required String unboundByMemberId,
  required int unboundAtMs,
  required String unbindProof,
});

/// 云端 HTTP 响应抽象模型。
@immutable
class CloudHttpResponse {
  const CloudHttpResponse({
    required this.statusCode,
    required this.bodyBytes,
    this.headers = const <String, String>{},
  });

  final int statusCode;
  final Uint8List bodyBytes;
  final Map<String, String> headers;

  String get bodyText => utf8.decode(bodyBytes, allowMalformed: true);

  Map<String, dynamic>? tryDecodeJsonObject() {
    if (bodyBytes.isEmpty) return null;
    try {
      final decoded = jsonDecode(bodyText);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}

/// 云端 HTTP 执行器接口（支持测试依赖注入，默认采用 `dart:io` [DartIoCloudHttpClient]）。
abstract class CloudHttpClient {
  Future<CloudHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const <String, String>{},
    Uint8List? bodyBytes,
    Duration timeout = const Duration(seconds: 15),
  });

  Future<void> close();
}

/// 基于 Dart 标准库 `dart:io` 的零依赖 HTTPS 客户端（禁止重定向防降级/SSRF，限体防 OOM 与总超时截断）。
class DartIoCloudHttpClient implements CloudHttpClient {
  DartIoCloudHttpClient({
    HttpClient? httpClient,
    this.maxResponseBytes = defaultMaxResponseBytes,
  }) : _httpClient = httpClient ?? HttpClient();

  static const int defaultMaxResponseBytes = 36 * 1024 * 1024;

  final HttpClient _httpClient;
  final int maxResponseBytes;
  bool _closed = false;

  Duration _remainingOrThrow(DateTime deadline) {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('Cloud HTTP request exceeded total timeout');
    }
    return remaining;
  }

  @override
  Future<CloudHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const <String, String>{},
    Uint8List? bodyBytes,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_closed) {
      throw StateError('CloudHttpClient is already closed');
    }
    if (uri.scheme.toLowerCase() != 'https') {
      throw const FormatException('CloudHttpClient strictly requires https://');
    }
    final deadline = DateTime.now().add(timeout);
    await CloudEndpointValidator.assertDnsResolvesToPublicOnly(
      uri.host,
      timeout: _remainingOrThrow(deadline),
    );
    final request = await _httpClient
        .openUrl(method, uri)
        .timeout(_remainingOrThrow(deadline));
    request.followRedirects = false;
    headers.forEach((key, value) {
      request.headers.set(key, value);
    });
    if (bodyBytes != null) {
      request.contentLength = bodyBytes.length;
      request.add(bodyBytes);
    }
    final response = await request.close().timeout(_remainingOrThrow(deadline));
    final builder = BytesBuilder(copy: false);
    var totalBytes = 0;
    final iterator = StreamIterator<List<int>>(response);
    try {
      while (await iterator.moveNext().timeout(_remainingOrThrow(deadline))) {
        final chunk = iterator.current;
        totalBytes += chunk.length;
        if (totalBytes > maxResponseBytes) {
          throw HttpException(
            'Cloud HTTP response exceeded limit ($maxResponseBytes bytes)',
            uri: uri,
          );
        }
        builder.add(chunk);
      }
    } finally {
      await iterator.cancel();
    }
    final flatHeaders = <String, String>{};
    response.headers.forEach((name, values) {
      if (values.isNotEmpty) {
        flatHeaders[name.toLowerCase()] = values.join(', ');
      }
    });
    return CloudHttpResponse(
      statusCode: response.statusCode,
      bodyBytes: builder.takeBytes(),
      headers: Map<String, String>.unmodifiable(flatHeaders),
    );
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _httpClient.close(force: true);
  }
}

/// 云端 WebSocket 连接抽象（供实时房间与测试桩复用）。
abstract class CloudWebSocketConnection {
  Stream<String> get messages;
  Future<void> get done;
  void sendText(String text);
  Future<void> close([int? code, String? reason]);
}

/// 云端 WebSocket 建连工厂接口。
abstract class CloudWebSocketConnector {
  Future<CloudWebSocketConnection> connect(
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
    Iterable<String>? protocols,
  });
}

class _DartIoWebSocketConnection implements CloudWebSocketConnection {
  _DartIoWebSocketConnection(this._socket)
    : _messages = _socket
          .where((event) => event is String || event is List<int>)
          .map((event) {
            if (event is String) return event;
            return utf8.decode(event as List<int>, allowMalformed: true);
          })
          .asBroadcastStream();

  final WebSocket _socket;
  final Stream<String> _messages;

  @override
  Stream<String> get messages => _messages;

  @override
  Future<void> get done => _socket.done;

  @override
  void sendText(String text) {
    _socket.add(text);
  }

  @override
  Future<void> close([int? code, String? reason]) =>
      _socket.close(code, reason);
}

/// 基于 `dart:io` 的标准 WSS 连接器（强制 `wss://`，内置建连超时与 25s 心跳保活）。
class DartIoCloudWebSocketConnector implements CloudWebSocketConnector {
  const DartIoCloudWebSocketConnector({
    this.connectTimeout = const Duration(seconds: 15),
    this.pingInterval = const Duration(seconds: 25),
  });

  final Duration connectTimeout;
  final Duration pingInterval;

  @override
  Future<CloudWebSocketConnection> connect(
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
    Iterable<String>? protocols,
  }) async {
    if (uri.scheme.toLowerCase() != 'wss') {
      throw const FormatException('Cloud WebSocket strictly requires wss://');
    }
    await CloudEndpointValidator.assertDnsResolvesToPublicOnly(
      uri.host,
      timeout: connectTimeout,
    );
    final socket = await WebSocket.connect(
      uri.toString(),
      headers: headers,
      protocols: protocols,
    ).timeout(connectTimeout);
    socket.pingInterval = pingInterval;
    return _DartIoWebSocketConnection(socket);
  }
}

/// 云端设备会话令牌对（对齐 OpenAPI `SessionTokenPair`）。
@immutable
class CloudSessionTokens {
  const CloudSessionTokens({
    required this.spaceId,
    required this.memberId,
    required this.deviceId,
    required this.accessToken,
    required this.refreshToken,
    required this.accessTokenExpiresAtMs,
    required this.refreshTokenExpiresAtMs,
  });

  final String spaceId;
  final String memberId;
  final String deviceId;
  final String accessToken;
  final String refreshToken;
  final int accessTokenExpiresAtMs;
  final int refreshTokenExpiresAtMs;

  factory CloudSessionTokens.fromJson(Map<String, dynamic> json) {
    return CloudSessionTokens(
      spaceId: _cloudTrimmedString(json['spaceId']),
      memberId: _cloudTrimmedString(json['memberId']),
      deviceId: _cloudTrimmedString(json['deviceId']),
      accessToken: _cloudTrimmedString(json['accessToken']),
      refreshToken: _cloudTrimmedString(json['refreshToken']),
      accessTokenExpiresAtMs: _cloudFiniteInt(json['accessTokenExpiresAtMs']),
      refreshTokenExpiresAtMs: _cloudFiniteInt(json['refreshTokenExpiresAtMs']),
    );
  }
}

/// 持久化存储的云端设备会话令牌载体（用于冷启恢复与刷新前原子落盘）。
@immutable
class CloudStoredSession {
  const CloudStoredSession({
    required this.spaceId,
    required this.memberId,
    required this.deviceId,
    required this.baseUrl,
    required this.accessToken,
    required this.refreshToken,
    this.accessTokenExpiresAtMs = 0,
    this.refreshTokenExpiresAtMs = 0,
  });

  final String spaceId;
  final String memberId;
  final String deviceId;
  final String baseUrl;
  final String accessToken;
  final String refreshToken;
  final int accessTokenExpiresAtMs;
  final int refreshTokenExpiresAtMs;

  bool get hasAnyToken =>
      accessToken.trim().isNotEmpty || refreshToken.trim().isNotEmpty;

  CloudSessionTokens toSessionTokens() => CloudSessionTokens(
    spaceId: spaceId,
    memberId: memberId,
    deviceId: deviceId,
    accessToken: accessToken,
    refreshToken: refreshToken,
    accessTokenExpiresAtMs: accessTokenExpiresAtMs,
    refreshTokenExpiresAtMs: refreshTokenExpiresAtMs,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'spaceId': spaceId,
    'memberId': memberId,
    'deviceId': deviceId,
    'baseUrl': baseUrl,
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'accessTokenExpiresAtMs': accessTokenExpiresAtMs,
    'refreshTokenExpiresAtMs': refreshTokenExpiresAtMs,
  };

  static CloudStoredSession? tryFromMap(Map<Object?, Object?>? raw) {
    if (raw == null) return null;
    final nested = raw['session'];
    final source = nested is Map<Object?, Object?> ? nested : raw;
    final spaceId = _cloudTrimmedString(source['spaceId']);
    final accessToken = _cloudTrimmedString(source['accessToken']);
    final refreshToken = _cloudTrimmedString(source['refreshToken']);
    if (spaceId.isEmpty || (accessToken.isEmpty && refreshToken.isEmpty)) {
      return null;
    }
    return CloudStoredSession(
      spaceId: spaceId,
      memberId: _cloudTrimmedString(source['memberId']),
      deviceId: _cloudTrimmedString(source['deviceId']),
      baseUrl: _cloudTrimmedString(source['baseUrl']),
      accessToken: accessToken,
      refreshToken: refreshToken,
      accessTokenExpiresAtMs: _cloudFiniteInt(source['accessTokenExpiresAtMs']),
      refreshTokenExpiresAtMs: _cloudFiniteInt(
        source['refreshTokenExpiresAtMs'],
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is CloudStoredSession &&
            other.spaceId == spaceId &&
            other.memberId == memberId &&
            other.deviceId == deviceId &&
            other.baseUrl == baseUrl &&
            other.accessToken == accessToken &&
            other.refreshToken == refreshToken &&
            other.accessTokenExpiresAtMs == accessTokenExpiresAtMs &&
            other.refreshTokenExpiresAtMs == refreshTokenExpiresAtMs);
  }

  @override
  int get hashCode => Object.hash(
    spaceId,
    memberId,
    deviceId,
    baseUrl,
    accessToken,
    refreshToken,
    accessTokenExpiresAtMs,
    refreshTokenExpiresAtMs,
  );
}

/// 云端会话凭据安全持久化抽象（支持原生加密存储与测试内存桩）。
abstract interface class CloudSessionCredentialStore {
  Future<void> save(CloudStoredSession session);

  Future<CloudStoredSession?> load({
    required String spaceId,
    String? baseUrl,
    String? deviceId,
  });

  Future<void> clear({required String spaceId});
}

/// 默认基于原生安全通道（Android Keystore 加密存储）的云端会话凭据存储。
class NativeCloudSessionCredentialStore implements CloudSessionCredentialStore {
  NativeCloudSessionCredentialStore({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(kCoupleSyncMethodChannelName);

  final MethodChannel _channel;

  @override
  Future<void> save(CloudStoredSession session) async {
    final cleanSpaceId = session.spaceId.trim();
    if (cleanSpaceId.isEmpty) return;
    final normalizedUrl =
        SyncRepositoryIdentityHelper.normalizeEndpointUrl(session.baseUrl) ??
        session.baseUrl.trim();
    try {
      await _channel.invokeMethod<Object?>(
        'saveCloudSessionTokens',
        <String, Object?>{
          'spaceId': cleanSpaceId,
          'memberId': session.memberId.trim(),
          'deviceId': session.deviceId.trim(),
          'baseUrl': normalizedUrl,
          'accessToken': session.accessToken.trim(),
          'refreshToken': session.refreshToken.trim(),
          'accessTokenExpiresAtMs': session.accessTokenExpiresAtMs,
          'refreshTokenExpiresAtMs': session.refreshTokenExpiresAtMs,
        },
      );
    } on MissingPluginException {
      // 无原生插件环境（如纯 Dart 单测）安全降级不崩溃
    } on PlatformException {
      // 原生存储异常安全降级不抛出未捕获崩溃
    }
  }

  @override
  Future<CloudStoredSession?> load({
    required String spaceId,
    String? baseUrl,
    String? deviceId,
  }) async {
    final cleanSpaceId = spaceId.trim();
    if (cleanSpaceId.isEmpty) return null;
    final expectedUrl = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
      baseUrl,
    );
    final expectedDeviceId = deviceId?.trim();
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'loadCloudSessionTokens',
        <String, Object?>{
          'spaceId': cleanSpaceId,
          'baseUrl': ?expectedUrl,
          if (expectedDeviceId != null && expectedDeviceId.isNotEmpty)
            'deviceId': expectedDeviceId,
        },
      );
      if (raw == null) return null;
      if (raw.containsKey('ok') && !_cloudBool(raw['ok'], fallback: true)) {
        return null;
      }
      if (raw.containsKey('found') &&
          !_cloudBool(raw['found'], fallback: true)) {
        return null;
      }
      final parsed = CloudStoredSession.tryFromMap(raw);
      if (parsed == null || parsed.spaceId != cleanSpaceId) return null;
      if (expectedUrl != null && parsed.baseUrl.isNotEmpty) {
        final storedUrl = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
          parsed.baseUrl,
        );
        if (storedUrl != expectedUrl) return null;
      }
      if (expectedDeviceId != null &&
          expectedDeviceId.isNotEmpty &&
          parsed.deviceId.isNotEmpty &&
          parsed.deviceId != expectedDeviceId) {
        return null;
      }
      return parsed;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> clear({required String spaceId}) async {
    final cleanSpaceId = spaceId.trim();
    if (cleanSpaceId.isEmpty) return;
    try {
      await _channel.invokeMethod<Object?>(
        'clearCloudSessionTokens',
        <String, Object?>{'spaceId': cleanSpaceId},
      );
    } on MissingPluginException {
      // 无原生插件环境安全降级不崩溃
    } on PlatformException {
      // 原生清除异常安全降级不崩溃
    }
  }
}

/// 纯内存云端会话凭据存储实现（供单元测试与沙箱验证使用）。
class InMemoryCloudSessionCredentialStore
    implements CloudSessionCredentialStore {
  final Map<String, CloudStoredSession> _sessions =
      <String, CloudStoredSession>{};

  int saveCallCount = 0;
  int loadCallCount = 0;
  int clearCallCount = 0;

  CloudStoredSession? peek(String spaceId) => _sessions[spaceId.trim()];

  @override
  Future<void> save(CloudStoredSession session) async {
    saveCallCount += 1;
    final cleanSpaceId = session.spaceId.trim();
    if (cleanSpaceId.isEmpty) return;
    final normalizedUrl =
        SyncRepositoryIdentityHelper.normalizeEndpointUrl(session.baseUrl) ??
        session.baseUrl.trim();
    _sessions[cleanSpaceId] = CloudStoredSession(
      spaceId: cleanSpaceId,
      memberId: session.memberId.trim(),
      deviceId: session.deviceId.trim(),
      baseUrl: normalizedUrl,
      accessToken: session.accessToken.trim(),
      refreshToken: session.refreshToken.trim(),
      accessTokenExpiresAtMs: session.accessTokenExpiresAtMs,
      refreshTokenExpiresAtMs: session.refreshTokenExpiresAtMs,
    );
  }

  @override
  Future<CloudStoredSession?> load({
    required String spaceId,
    String? baseUrl,
    String? deviceId,
  }) async {
    loadCallCount += 1;
    final cleanSpaceId = spaceId.trim();
    final stored = _sessions[cleanSpaceId];
    if (stored == null || !stored.hasAnyToken) return null;
    final expectedUrl = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
      baseUrl,
    );
    if (expectedUrl != null && stored.baseUrl.isNotEmpty) {
      final storedUrl = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
        stored.baseUrl,
      );
      if (storedUrl != expectedUrl) return null;
    }
    final expectedDeviceId = deviceId?.trim();
    if (expectedDeviceId != null &&
        expectedDeviceId.isNotEmpty &&
        stored.deviceId.isNotEmpty &&
        stored.deviceId != expectedDeviceId) {
      return null;
    }
    return stored;
  }

  @override
  Future<void> clear({required String spaceId}) async {
    clearCallCount += 1;
    _sessions.remove(spaceId.trim());
  }
}

/// 云端连接精细就绪态（彻底区分未配置、网络不可达、未鉴权、会话过期、设备被吊销、空间解绑、仅 HTTP 可用与全实时就绪）。
enum CloudReadinessState {
  unconfigured('unconfigured'),
  endpointUnreachable('endpoint_unreachable'),
  backendReachableUnauthenticated('backend_reachable_unauthenticated'),
  sessionExpired('session_expired'),
  deviceRevoked('device_revoked'),
  spaceUnbound('space_unbound'),
  authenticatedHttpOnly('authenticated_http_only'),
  authenticatedRealtime('authenticated_realtime');

  const CloudReadinessState(this.storageValue);
  final String storageValue;

  bool get isAuthenticated =>
      this == CloudReadinessState.authenticatedHttpOnly ||
      this == CloudReadinessState.authenticatedRealtime;

  bool get isRealtimeLive => this == CloudReadinessState.authenticatedRealtime;
}

/// 云端连接分层诊断快照（明确分离网络连通性、登录鉴权态与 WebSocket 实时链路态）。
@immutable
class CloudConnectionDiagnostics {
  const CloudConnectionDiagnostics({
    required this.readiness,
    this.backendReachable = false,
    this.authenticated = false,
    this.realtimeWebSocketLive = false,
    this.lastErrorCode,
    this.lastErrorMessage,
    this.isNetworkError = false,
    this.isAuthError = false,
    this.updatedAtMs = 0,
  });

  const CloudConnectionDiagnostics.unconfigured({this.updatedAtMs = 0})
    : readiness = CloudReadinessState.unconfigured,
      backendReachable = false,
      authenticated = false,
      realtimeWebSocketLive = false,
      lastErrorCode = null,
      lastErrorMessage = null,
      isNetworkError = false,
      isAuthError = false;

  final CloudReadinessState readiness;
  final bool backendReachable;
  final bool authenticated;
  final bool realtimeWebSocketLive;
  final String? lastErrorCode;
  final String? lastErrorMessage;
  final bool isNetworkError;
  final bool isAuthError;
  final int updatedAtMs;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is CloudConnectionDiagnostics &&
            other.readiness == readiness &&
            other.backendReachable == backendReachable &&
            other.authenticated == authenticated &&
            other.realtimeWebSocketLive == realtimeWebSocketLive &&
            other.lastErrorCode == lastErrorCode &&
            other.lastErrorMessage == lastErrorMessage &&
            other.isNetworkError == isNetworkError &&
            other.isAuthError == isAuthError &&
            other.updatedAtMs == updatedAtMs);
  }

  @override
  int get hashCode => Object.hash(
    readiness,
    backendReachable,
    authenticated,
    realtimeWebSocketLive,
    lastErrorCode,
    lastErrorMessage,
    isNetworkError,
    isAuthError,
    updatedAtMs,
  );
}

enum _CloudRefreshOutcome {
  refreshed,
  noRefreshToken,
  sessionExpired,
  deviceRevoked,
  spaceUnbound,
  rateLimited,
  networkOrServerError,
}

class _RefreshSessionResult {
  const _RefreshSessionResult({
    required this.outcome,
    this.tokens,
    this.errorCode,
    this.errorMessage,
  });

  final _CloudRefreshOutcome outcome;
  final CloudSessionTokens? tokens;
  final String? errorCode;
  final String? errorMessage;
}

enum _WsOpenOutcome {
  connected,
  transientFailure,
  authExpired,
  deviceRevoked,
  spaceUnbound,
}

/// 云端空间配额快照（对齐 OpenAPI `SpaceQuotaResponse`）。
@immutable
class CloudSpaceQuota {
  const CloudSpaceQuota({
    required this.spaceId,
    required this.usedBytes,
    required this.quotaBytes,
    required this.remainingBytes,
    required this.blobCount,
    required this.latestCursor,
    required this.memberCount,
    required this.activeDeviceCount,
    required this.onlineWsCount,
    required this.maxMembers,
    required this.e2eeZeroKnowledge,
    required this.serverTimeMs,
  });

  final String spaceId;
  final int usedBytes;
  final int quotaBytes;
  final int remainingBytes;
  final int blobCount;
  final int latestCursor;
  final int memberCount;
  final int activeDeviceCount;
  final int onlineWsCount;
  final int maxMembers;
  final bool e2eeZeroKnowledge;
  final int serverTimeMs;

  factory CloudSpaceQuota.fromJson(Map<String, dynamic> json) {
    return CloudSpaceQuota(
      spaceId: _cloudTrimmedString(json['spaceId']),
      usedBytes: _cloudFiniteInt(json['usedBytes']),
      quotaBytes: _cloudFiniteInt(json['quotaBytes']),
      remainingBytes: _cloudFiniteInt(json['remainingBytes']),
      blobCount: _cloudFiniteInt(json['blobCount']),
      latestCursor: _cloudFiniteInt(json['latestCursor']),
      memberCount: _cloudFiniteInt(json['memberCount']),
      activeDeviceCount: _cloudFiniteInt(json['activeDeviceCount']),
      onlineWsCount: _cloudFiniteInt(json['onlineWsCount']),
      maxMembers: _cloudFiniteInt(json['maxMembers'], fallback: 2),
      e2eeZeroKnowledge: _cloudBool(json['e2eeZeroKnowledge']),
      serverTimeMs: _cloudFiniteInt(json['serverTimeMs']),
    );
  }
}

/// 云端火漆配对结果（支持创建、加入与轮询）。
@immutable
class CloudPairingResult {
  const CloudPairingResult({
    required this.ok,
    this.roomCode,
    this.spaceId,
    this.status,
    this.expiresAtMs,
    this.peerMemberId,
    this.peerDeviceId,
    this.peerIdentityPublicKeyB64,
    this.peerHandshakeCiphertextB64,
    this.securityEmblemHash,
    this.tokens,
    this.errorCode,
    this.errorMessage,
  });

  final bool ok;
  final String? roomCode;
  final String? spaceId;
  final String? status;
  final int? expiresAtMs;
  final String? peerMemberId;
  final String? peerDeviceId;
  final String? peerIdentityPublicKeyB64;
  final String? peerHandshakeCiphertextB64;
  final String? securityEmblemHash;
  final CloudSessionTokens? tokens;
  final String? errorCode;
  final String? errorMessage;

  factory CloudPairingResult.failure({
    required String errorCode,
    String? errorMessage,
  }) {
    return CloudPairingResult(
      ok: false,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
  }
}

/// 云端后端地址安全校验器（强制 HTTPS/WSS + 严防 SSRF 与明文降级）。
abstract final class CloudEndpointValidator {
  static Uri? validateBaseUrl(String? rawUrl) {
    final uri = WebDavPathSpec.validateHttpsEndpoint(
      rawUrl,
      allowPrivateLanHttps: false,
    );
    if (uri == null) return null;
    final cleanPath = uri.path.endsWith('/')
        ? uri.path.substring(0, uri.path.length - 1)
        : uri.path;
    return uri.replace(path: cleanPath);
  }

  static Uri buildApiUri(
    Uri baseUri,
    String apiPath, {
    Map<String, String>? queryParameters,
  }) {
    final normalizedPath = '${baseUri.path}$apiPath';
    return baseUri.replace(
      path: normalizedPath,
      queryParameters: queryParameters,
    );
  }

  static Uri buildWebSocketUri(Uri baseUri, String wsPath) {
    final normalizedPath = '${baseUri.path}$wsPath';
    return baseUri.replace(scheme: 'wss', path: normalizedPath);
  }

  /// 二次 DNS 解析反 SSRF 守卫：阻断类似 `127.0.0.1.nip.io` / `localtest.me` 指向内网或环回的域名（带超时防黑洞挂死）。
  static Future<void> assertDnsResolvesToPublicOnly(
    String host, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final addresses = await InternetAddress.lookup(host).timeout(timeout);
    if (addresses.isEmpty) {
      throw SocketException('DNS lookup returned no addresses for $host');
    }
    for (final addr in addresses) {
      if (!isPublicRoutableAddress(addr)) {
        throw SocketException(
          'Blocked SSRF DNS resolution target for host: $host',
        );
      }
    }
  }

  /// 判断已解析的 [InternetAddress] 是否属于合法公网可路由单播地址。
  static bool isPublicRoutableAddress(InternetAddress addr) {
    if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) {
      return false;
    }
    final raw = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4 && raw.length == 4) {
      final a = raw[0];
      final b = raw[1];
      if (a == 0 || a == 127 || a >= 224) return false;
      if (a == 10) return false;
      if (a == 172 && b >= 16 && b <= 31) return false;
      if (a == 192 && b == 168) return false;
      if (a == 169 && b == 254) return false;
      if (a == 100 && b >= 64 && b <= 127) return false;
      return true;
    }
    if (addr.type == InternetAddressType.IPv6 && raw.length == 16) {
      final b0 = raw[0];
      final b1 = raw[1];
      // 拦截 ::/128、::1/128、::/96（前 12 字节全 0）
      if (raw.sublist(0, 12).every((b) => b == 0)) return false;
      // 拦截 IPv4-mapped IPv6 (::ffff:0:0/96) 避免双栈绕过
      final isV4Mapped =
          raw.sublist(0, 10).every((b) => b == 0) &&
          raw[10] == 0xFF &&
          raw[11] == 0xFF;
      if (isV4Mapped) return false;
      // 拦截 NAT64 64:ff9b::/96 与文档保留段 2001:db8::/32
      if (b0 == 0x00 && b1 == 0x64 && raw[2] == 0xFF && raw[3] == 0x9B) {
        return false;
      }
      if (b0 == 0x20 && b1 == 0x01 && raw[2] == 0x0D && raw[3] == 0xB8) {
        return false;
      }
      // 拦截 Link-Local (fe80::/10)、Site-Local (fec0::/10)、ULA (fc00::/7)、Multicast (ff00::/8)
      if (b0 == 0xFE && (b1 & 0x80) == 0x80) return false;
      if ((b0 & 0xFE) == 0xFC) return false;
      if (b0 == 0xFF) return false;
      return true;
    }
    return false;
  }
}

/// 商业上云实时同步适配器（对接 `server_blueprint/openapi.yaml` 7 个极简接口 + WebSocket 自动重连）。
///
/// 安全红线：
/// 1. 未配置云端 HTTPS 地址时状态恒为 `SyncTransportConnectionState.unconfigured`，
///    **绝不发起任何公网 HTTP / WebSocket 请求**；
/// 2. 强制 HTTPS / WSS 并拦截所有内网/环回/云元数据 SSRF 地址；
/// 3. 所有 OpLog、Blob 与同屏信令均以密文传输，严格阻断暗室（Vault）与路径穿越；
/// 4. 收到 `401` 时支持 Refresh Token 滚动换签重试；WebSocket 断线采用指数退避自动重连。
class CloudSyncTransport
    implements
        CoupleSyncTransport,
        CoupleSyncUnbindSignaling,
        CoupleSyncUnbindPublisher,
        CoupleSyncDeviceRevocationPublisher,
        CoupleSyncAuthenticatedCoViewSignaling,
        CoupleSyncRepositoryIdentityProvider {
  CloudSyncTransport({
    CloudHttpClient? httpClient,
    CloudWebSocketConnector? webSocketConnector,
    MethodChannel? cryptoChannel,
    CloudSessionCredentialStore? credentialStore,
    this.coViewEncryptor,
    this.coViewDecryptor,
    this.unbindProofProvider,
    this.unbindProofVerifier,
    int Function()? nowMsProvider,
    this.baseReconnectDelay = const Duration(milliseconds: 500),
    this.maxReconnectDelay = const Duration(seconds: 30),
    this.maxReconnectAttempts = 8,
    this.enableRealtimeWebSocket = true,
  }) : _httpClient = httpClient ?? DartIoCloudHttpClient(),
       _ownsHttpClient = httpClient == null,
       _wsConnector =
           webSocketConnector ?? const DartIoCloudWebSocketConnector(),
       _cryptoChannel =
           cryptoChannel ?? const MethodChannel(kCoupleSyncMethodChannelName),
       _credentialStore =
           credentialStore ??
           NativeCloudSessionCredentialStore(channel: cryptoChannel),
       _nowMsProvider = nowMsProvider ?? _defaultNowMs;

  final CloudHttpClient _httpClient;
  final bool _ownsHttpClient;
  final CloudWebSocketConnector _wsConnector;
  final MethodChannel _cryptoChannel;
  final CloudSessionCredentialStore _credentialStore;
  final CoViewSignalEncryptor? coViewEncryptor;
  final CoViewSignalDecryptor? coViewDecryptor;
  final CloudUnbindProofProvider? unbindProofProvider;
  final CloudUnbindProofVerifier? unbindProofVerifier;
  final int Function() _nowMsProvider;
  final Duration baseReconnectDelay;
  final Duration maxReconnectDelay;
  final int maxReconnectAttempts;
  final bool enableRealtimeWebSocket;

  final StreamController<SyncTransportConnectionState> _stateController =
      StreamController<SyncTransportConnectionState>.broadcast();
  final StreamController<CloudConnectionDiagnostics> _diagnosticsController =
      StreamController<CloudConnectionDiagnostics>.broadcast();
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

  SyncTransportConnectionState _connectionState =
      SyncTransportConnectionState.unconfigured;
  CloudConnectionDiagnostics _diagnostics =
      const CloudConnectionDiagnostics.unconfigured();
  SyncTransportConfig? _config;
  Uri? _baseUri;
  String? _accessToken;
  String? _refreshToken;
  int _accessTokenExpiresAtMs = 0;
  int _refreshTokenExpiresAtMs = 0;
  bool _connected = false;
  bool _disposed = false;
  bool _manualDisconnect = false;

  static const int maxKnownRemoteBlobs = 4096;
  static const int maxPushBatchCount = 100;
  static const int maxPushBatchBytes = 480 * 1024;
  static const int _maxSeenCoViewSignals = 512;
  static const int _maxCoViewLeaders = 64;
  static const int _accessTokenRefreshLeadMs = 30 * 1000;
  static const Duration _wsConnectTimeout = Duration(seconds: 15);
  static const Set<String> _allowedPresignedHeaderNames = <String>{
    'content-type',
    'content-length',
    'content-md5',
    'if-none-match',
  };

  CloudWebSocketConnection? _wsConnection;
  StreamSubscription<String>? _wsMessageSub;
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;
  bool _openingWs = false;
  int _wsGeneration = 0;
  int _sessionGeneration = 0;
  Future<void> _credentialBarrier = Future<void>.value();

  Future<void> _runCredentialMutation(Future<void> Function() action) {
    final operation = _credentialBarrier.then((_) => action());
    _credentialBarrier = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {},
    );
    return operation;
  }

  bool _wsAuthRefreshedInCycle = false;
  int _lastWsPongAtMs = 0;
  int _rateLimitedUntilMs = 0;
  Future<_RefreshSessionResult>? _inFlightRefresh;
  final Random _jitterRandom = Random.secure();

  final Map<String, SyncPeerPresence> _onlinePeers =
      <String, SyncPeerPresence>{};
  final LinkedHashSet<String> _knownRemoteBlobs = LinkedHashSet<String>();
  final LinkedHashSet<String> _seenCoViewSignalIds = LinkedHashSet<String>();
  final LinkedHashMap<String, int> _lastCoViewUpdatedAtByLeader =
      LinkedHashMap<String, int>();
  final LinkedHashMap<String, int> _coViewClockOffsetBySender =
      LinkedHashMap<String, int>();
  int _coViewSignalSeq = 0;

  Uri? get baseUri => _baseUri;
  String? get currentAccessToken => _accessToken;
  String? get currentRefreshToken => _refreshToken;
  int get reconnectAttemptCount => _reconnectAttempt;
  bool get isWebSocketConnected => _wsConnection != null;
  int get lastWebSocketPongAtMs => _lastWsPongAtMs;
  int get rateLimitedUntilMs => _rateLimitedUntilMs;

  CloudReadinessState get readinessState => _diagnostics.readiness;
  CloudConnectionDiagnostics get diagnostics => _diagnostics;
  Stream<CloudConnectionDiagnostics> get diagnosticsStream =>
      _diagnosticsController.stream;
  bool get isBackendReachable => _diagnostics.backendReachable;
  bool get isAuthenticated => _diagnostics.authenticated;
  bool get isRealtimeWebSocketLive => _diagnostics.realtimeWebSocketLive;

  @override
  String? get activeRepositoryIdentity =>
      SyncRepositoryIdentityHelper.buildCloudRepoId(_baseUri?.toString());

  void _recordKnownRemoteBlob(String casKey) {
    _knownRemoteBlobs.remove(casKey);
    _knownRemoteBlobs.add(casKey);
    while (_knownRemoteBlobs.length > maxKnownRemoteBlobs) {
      _knownRemoteBlobs.remove(_knownRemoteBlobs.first);
    }
  }

  String _redactError(String raw) => WebDavPathSpec.redactSecrets(
    raw,
    extraSecrets: <String?>[_accessToken, _refreshToken],
  );

  int? _parseRetryAfterSeconds(Map<String, String> headers) {
    final raw = headers['retry-after']?.trim();
    if (raw == null || raw.isEmpty) return null;
    final secs = int.tryParse(raw);
    if (secs != null && secs >= 0) {
      return secs.clamp(1, 3600);
    }
    try {
      final target = HttpDate.parse(raw);
      final diffMs = target.millisecondsSinceEpoch - _nowMsProvider();
      if (diffMs <= 0) return 1;
      return ((diffMs + 999) ~/ 1000).clamp(1, 3600);
    } catch (_) {
      return null;
    }
  }

  void _recordRateLimitBackoff(Map<String, String> headers) {
    final secs = _parseRetryAfterSeconds(headers);
    if (secs != null) {
      _rateLimitedUntilMs = _nowMsProvider() + secs * 1000;
    }
  }

  static bool _isAllowedPresignedHeader(String name, String value) {
    if (name.contains('\r') ||
        name.contains('\n') ||
        value.contains('\r') ||
        value.contains('\n')) {
      return false;
    }
    final lower = name.trim().toLowerCase();
    if (lower.isEmpty) return false;
    if (_allowedPresignedHeaderNames.contains(lower)) return true;
    return lower.startsWith('x-amz-');
  }

  @override
  SyncTransportKind get kind => SyncTransportKind.cloud;

  @override
  String get transportId => 'cloud:${_config?.deviceId ?? "unassigned"}';

  @override
  SyncTransportConnectionState get connectionState => _connectionState;

  @override
  bool get isConfigured => _baseUri != null;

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

  /// 本地回调/原生 Keystore 端到端验签云端解绑证明（严禁盲信服务端返回的任何 `verifiedCryptographically` 布尔值，亦绝不在传输层接触明文主密钥）。
  Future<bool> _verifyRemoteUnbindProof({
    required String spaceId,
    required String unboundByMemberId,
    required int unboundAtMs,
    required String unbindProof,
  }) async {
    final cleanSpaceId = spaceId.trim();
    final cleanInitiator = unboundByMemberId.trim();
    final cleanProof = unbindProof.trim().toLowerCase();
    if (cleanSpaceId.isEmpty ||
        cleanInitiator.isEmpty ||
        unboundAtMs <= 0 ||
        !LanAddressGuard.isValidBlobHash(cleanProof)) {
      return false;
    }
    final customVerifier = unbindProofVerifier;
    if (customVerifier != null) {
      try {
        return await customVerifier(
          spaceId: cleanSpaceId,
          unboundByMemberId: cleanInitiator,
          unboundAtMs: unboundAtMs,
          unbindProof: cleanProof,
        );
      } catch (_) {
        return false;
      }
    }
    try {
      final raw = await _cryptoChannel.invokeMapMethod<Object?, Object?>(
        'verifyCloudUnbindProof',
        <String, Object?>{
          'spaceId': cleanSpaceId,
          'unboundByMemberId': cleanInitiator,
          'unboundAtMs': unboundAtMs,
          'unbindProof': cleanProof,
        },
      );
      return _cloudBool(raw?['verified']);
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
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
    final customProvider = unbindProofProvider;
    if (customProvider != null) {
      try {
        final provided = (await customProvider(
          spaceId: spaceId,
          unboundByMemberId: initiatorMemberId,
          unboundAtMs: unboundAtMs,
        ))?.trim().toLowerCase();
        if (provided != null && LanAddressGuard.isValidBlobHash(provided)) {
          return provided;
        }
      } catch (_) {
        // 回调异常回退原生通道
      }
    }
    try {
      final raw = await _cryptoChannel.invokeMapMethod<Object?, Object?>(
        'computeCloudUnbindProof',
        <String, Object?>{
          'spaceId': spaceId,
          'unboundByMemberId': initiatorMemberId,
          'unboundAtMs': unboundAtMs,
        },
      );
      final nativeProof = _cloudNullableTrimmedString(raw?['unbindProof'])
          ?.toLowerCase();
      if (nativeProof != null && LanAddressGuard.isValidBlobHash(nativeProof)) {
        return nativeProof;
      }
    } on MissingPluginException {
      // 无原生插件时回退空串（保持纯测试沙箱兼容）
    } on PlatformException {
      // 原生异常不阻塞体面解绑上行通知
    } catch (_) {
      // 忽略异常
    }
    return '';
  }

  Future<void> _emitVerifiedOrUnverifiedRemoteUnbind({
    required String spaceId,
    required String unboundByMemberId,
    required int rawUnboundAtMs,
    required String unbindProof,
    required bool viaOfflineTombstone,
  }) async {
    final verified = await _verifyRemoteUnbindProof(
      spaceId: spaceId,
      unboundByMemberId: unboundByMemberId,
      unboundAtMs: rawUnboundAtMs,
      unbindProof: unbindProof,
    );
    if (_disposed) return;
    _remoteUnbindController.add(
      RemoteUnbindSignal(
        spaceId: spaceId,
        initiatorMemberId: unboundByMemberId,
        unboundAtMs: rawUnboundAtMs > 0 ? rawUnboundAtMs : _nowMsProvider(),
        viaOfflineTombstone: viaOfflineTombstone,
        statusCode: RemoteUnbindSignal.httpStatusGone,
        sourceTransport: SyncTransportKind.cloud,
        reason: RemoteUnbindSignal.errorCodeSpaceUnbound,
        verifiedCryptographically: verified,
      ),
    );
  }

  Future<bool> _handlePossibleSpaceUnboundResponse(
    CloudHttpResponse resp,
  ) async {
    final json = resp.tryDecodeJsonObject();
    final errCode = _cloudNullableTrimmedString(json?['error'])?.toUpperCase();
    final isGone =
        resp.statusCode == RemoteUnbindSignal.httpStatusGone ||
        errCode == RemoteUnbindSignal.errorCodeSpaceUnbound;
    if (!isGone) return false;
    final targetSpaceId = _config != null
        ? (_cloudNullableTrimmedString(json?['spaceId']) ?? _config!.spaceId)
        : null;
    final unboundByMemberId = _cloudTrimmedString(json?['unboundByMemberId']);
    final rawUnboundAtMs = _cloudFiniteInt(json?['unboundAtMs']);
    final unbindProof = _cloudTrimmedString(json?['unbindProof']);
    _manualDisconnect = true;
    _connected = false;
    _cancelReconnectTimer();
    unawaited(_closeWebSocket());
    _updateDiagnostics(
      readiness: CloudReadinessState.spaceUnbound,
      backendReachable: true,
      authenticated: false,
      realtimeWebSocketLive: false,
      lastErrorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
      lastErrorMessage: '对方已解除双人绑定',
      isNetworkError: false,
      isAuthError: false,
    );
    _setState(SyncTransportConnectionState.disconnected);
    if (!_disposed && targetSpaceId != null && targetSpaceId.isNotEmpty) {
      await _emitVerifiedOrUnverifiedRemoteUnbind(
        spaceId: targetSpaceId,
        unboundByMemberId: unboundByMemberId,
        rawUnboundAtMs: rawUnboundAtMs,
        unbindProof: unbindProof,
        viaOfflineTombstone: true,
      );
    }
    return true;
  }

  /// 上行通知云端执行体面解绑（`POST /v1/spaces/{spaceId}/unbind`）：
  /// 持久化 `410 SPACE_UNBOUND` 墓碑与端到端 `unbindProof`，并由 Durable Object 广播 `space_unbound` 给在线伴侣；
  /// 未配置后端 URL 时物理 0 外联，直接返回 `false`。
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
    if (_disposed || !isConfigured || _baseUri == null || _config == null) {
      return false;
    }
    if (!LanAddressGuard.isSafeIdentifier(spaceId) ||
        spaceId.trim() != _config!.spaceId) {
      return false;
    }
    final cleanReason = reason.trim();
    if (cleanReason.isNotEmpty &&
        LanAddressGuard.containsVaultOrTraversal(cleanReason)) {
      return false;
    }
    final effectiveUnboundAtMs = unboundAtMs > 0
        ? unboundAtMs
        : _nowMsProvider();
    final effectiveInitiator = initiatorMemberId.trim().isNotEmpty
        ? initiatorMemberId.trim()
        : _config!.memberId;
    final effectiveProof = await _resolveOutboundUnbindProof(
      spaceId: _config!.spaceId,
      initiatorMemberId: effectiveInitiator,
      unboundAtMs: effectiveUnboundAtMs,
      explicitProof: unbindProof,
    );
    final uri = CloudEndpointValidator.buildApiUri(
      _baseUri!,
      CloudApiRoutes.spaceUnbindPath(_config!.spaceId),
    );
    final payload = <String, Object?>{
      'keepCompleteLocalCopy': true,
      if (cleanReason.isNotEmpty)
        'reason': cleanReason.length > 120
            ? cleanReason.substring(0, 120)
            : cleanReason,
      if (effectiveProof.isNotEmpty) ...<String, Object?>{
        'unbindProof': effectiveProof,
        'unboundAtMs': effectiveUnboundAtMs,
      },
    };
    final bodyBytes = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    try {
      final resp = await _sendAuthenticatedJson(
        method: 'POST',
        uri: uri,
        bodyBytes: bodyBytes,
        category: TrafficCategory.handshake,
      );
      if (resp == null) return false;
      if (resp.statusCode == 200) return true;
      if (resp.statusCode == RemoteUnbindSignal.httpStatusGone) return true;
      return false;
    } catch (_) {
      return false;
    }
  }

  /// 上行通知云端立即吊销指定同成员设备会话与 Token（`POST /v1/spaces/{spaceId}/devices/{targetDeviceId}/revoke`）。
  @override
  Future<bool> revokeRemoteDevice({
    required String spaceId,
    required String targetDeviceId,
    String reason = '',
  }) async {
    if (_disposed || !isConfigured || _baseUri == null || _config == null) {
      return false;
    }
    final cleanSpaceId = spaceId.trim();
    final cleanTargetDeviceId = targetDeviceId.trim();
    if (!LanAddressGuard.isSafeIdentifier(cleanSpaceId) ||
        cleanSpaceId != _config!.spaceId ||
        !LanAddressGuard.isSafeIdentity(cleanTargetDeviceId)) {
      return false;
    }
    final cleanReason = reason.trim();
    if (cleanReason.isNotEmpty &&
        LanAddressGuard.containsVaultOrTraversal(cleanReason)) {
      return false;
    }
    final uri = CloudEndpointValidator.buildApiUri(
      _baseUri!,
      CloudApiRoutes.spaceDeviceRevokePath(cleanSpaceId, cleanTargetDeviceId),
    );
    final payload = <String, Object?>{
      if (cleanReason.isNotEmpty)
        'reason': cleanReason.length > 120
            ? cleanReason.substring(0, 120)
            : cleanReason,
    };
    final bodyBytes = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    try {
      final resp = await _sendAuthenticatedJson(
        method: 'POST',
        uri: uri,
        bodyBytes: bodyBytes,
        category: TrafficCategory.handshake,
      );
      if (resp == null) return false;
      if (await _handlePossibleSpaceUnboundResponse(resp)) return false;
      if (resp.statusCode == 429) {
        _recordRateLimitBackoff(resp.headers);
        return false;
      }
      final ok = resp.statusCode == 200 || resp.statusCode == 204;
      if (ok &&
          _onlinePeers.remove(cleanTargetDeviceId) != null &&
          !_disposed) {
        _peersController.add(
          List<SyncPeerPresence>.unmodifiable(_onlinePeers.values),
        );
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  String get _endpointSummary {
    final uri = _baseUri;
    if (uri == null) return 'cloud://unconfigured';
    final portSuffix = uri.hasPort && uri.port != 443 ? ':${uri.port}' : '';
    return 'https://${uri.host}$portSuffix';
  }

  void _setState(SyncTransportConnectionState next) {
    if (_disposed || _connectionState == next) return;
    _connectionState = next;
    _stateController.add(next);
  }

  void _updateDiagnostics({
    required CloudReadinessState readiness,
    required bool backendReachable,
    required bool authenticated,
    required bool realtimeWebSocketLive,
    String? lastErrorCode,
    String? lastErrorMessage,
    bool isNetworkError = false,
    bool isAuthError = false,
  }) {
    if (_disposed) return;
    final sanitizedMessage = lastErrorMessage == null
        ? null
        : _redactError(lastErrorMessage);
    final next = CloudConnectionDiagnostics(
      readiness: readiness,
      backendReachable: backendReachable,
      authenticated: authenticated,
      realtimeWebSocketLive: realtimeWebSocketLive,
      lastErrorCode: lastErrorCode,
      lastErrorMessage: sanitizedMessage,
      isNetworkError: isNetworkError,
      isAuthError: isAuthError,
      updatedAtMs: _nowMsProvider(),
    );
    _diagnostics = next;
    _diagnosticsController.add(next);
  }

  bool _isAccessTokenNearExpiry() {
    if (_accessTokenExpiresAtMs <= 0) return false;
    return _nowMsProvider() + _accessTokenRefreshLeadMs >=
        _accessTokenExpiresAtMs;
  }

  static bool _isRevocationErrorCode(String? rawCode) {
    final code = rawCode?.trim().toUpperCase() ?? '';
    return code == 'DEVICE_REVOKED' || code == 'TOKEN_REUSE_DETECTED';
  }

  static bool _isDeviceRevokedResponse(
    int statusCode,
    Map<String, dynamic>? json,
  ) {
    final errCode = (_cloudNullableTrimmedString(json?['error']) ?? '')
        .toUpperCase();
    if (_isRevocationErrorCode(errCode)) return true;
    return statusCode == 403 && errCode.isEmpty;
  }

  Future<void> _persistSessionTokens(CloudSessionTokens tokens) async {
    final uri = _baseUri;
    final cfg = _config;
    if (uri == null || cfg == null) return;
    final cleanSpaceId = tokens.spaceId.trim().isNotEmpty
        ? tokens.spaceId.trim()
        : cfg.spaceId;
    final cleanAccess = tokens.accessToken.trim();
    final cleanRefresh = tokens.refreshToken.trim();
    if (cleanSpaceId.isEmpty || cleanAccess.isEmpty || cleanRefresh.isEmpty) {
      return;
    }
    final normalizedUrl =
        SyncRepositoryIdentityHelper.normalizeEndpointUrl(uri.toString()) ??
        uri.toString();
    await _runCredentialMutation(
      () => _credentialStore.save(
        CloudStoredSession(
          spaceId: cleanSpaceId,
          memberId: tokens.memberId.trim().isNotEmpty
              ? tokens.memberId.trim()
              : cfg.memberId,
          deviceId: tokens.deviceId.trim().isNotEmpty
              ? tokens.deviceId.trim()
              : cfg.deviceId,
          baseUrl: normalizedUrl,
          accessToken: cleanAccess,
          refreshToken: cleanRefresh,
          accessTokenExpiresAtMs: tokens.accessTokenExpiresAtMs,
          refreshTokenExpiresAtMs: tokens.refreshTokenExpiresAtMs,
        ),
      ),
    );
  }

  Future<void> _persistCurrentSession() async {
    final cfg = _config;
    final access = _accessToken?.trim() ?? '';
    final refresh = _refreshToken?.trim() ?? '';
    if (cfg == null || access.isEmpty || refresh.isEmpty) return;
    await _persistSessionTokens(
      CloudSessionTokens(
        spaceId: cfg.spaceId,
        memberId: cfg.memberId,
        deviceId: cfg.deviceId,
        accessToken: access,
        refreshToken: refresh,
        accessTokenExpiresAtMs: _accessTokenExpiresAtMs,
        refreshTokenExpiresAtMs: _refreshTokenExpiresAtMs,
      ),
    );
  }

  Future<void> _handleDeviceRevoked({
    required String spaceId,
    String errorCode = 'DEVICE_REVOKED',
    String? errorMessage,
  }) async {
    final generation = _sessionGeneration;
    _manualDisconnect = true;
    _connected = false;
    _accessToken = null;
    _refreshToken = null;
    _accessTokenExpiresAtMs = 0;
    _refreshTokenExpiresAtMs = 0;
    _inFlightRefresh = null;
    _cancelReconnectTimer();
    await _closeWebSocket();
    if (_disposed || generation != _sessionGeneration) return;
    final cleanSpaceId = spaceId.trim();
    if (cleanSpaceId.isNotEmpty) {
      await _runCredentialMutation(
        () => _credentialStore.clear(spaceId: cleanSpaceId),
      );
      if (_disposed || generation != _sessionGeneration) return;
    }
    _updateDiagnostics(
      readiness: CloudReadinessState.deviceRevoked,
      backendReachable: true,
      authenticated: false,
      realtimeWebSocketLive: false,
      lastErrorCode: errorCode,
      lastErrorMessage: errorMessage ?? '当前设备会话已被吊销，请重新配对',
      isNetworkError: false,
      isAuthError: true,
    );
    _setState(SyncTransportConnectionState.disconnected);
  }

  Future<void> _handleSessionExpired({
    required String spaceId,
    required bool clearStoredCredentials,
    String errorCode = 'TOKEN_EXPIRED',
    String? errorMessage,
  }) async {
    final generation = _sessionGeneration;
    _manualDisconnect = true;
    _connected = false;
    _accessToken = null;
    _accessTokenExpiresAtMs = 0;
    if (clearStoredCredentials) {
      _refreshToken = null;
      _refreshTokenExpiresAtMs = 0;
      final cleanSpaceId = spaceId.trim();
      if (cleanSpaceId.isNotEmpty) {
        await _runCredentialMutation(
          () => _credentialStore.clear(spaceId: cleanSpaceId),
        );
        if (_disposed || generation != _sessionGeneration) return;
      }
    }
    _cancelReconnectTimer();
    await _closeWebSocket();
    if (_disposed || generation != _sessionGeneration) return;
    _updateDiagnostics(
      readiness: CloudReadinessState.sessionExpired,
      backendReachable: true,
      authenticated: false,
      realtimeWebSocketLive: false,
      lastErrorCode: errorCode,
      lastErrorMessage: errorMessage ?? '云端登录会话已过期，请重新配对授权',
      isNetworkError: false,
      isAuthError: true,
    );
    _setState(SyncTransportConnectionState.disconnected);
  }

  /// 显式清理当前或指定空间在安全存储与内存中的云端会话凭据（供解绑、吊销或用户主动退出调用）。
  Future<void> clearPersistedSession({String? spaceId}) async {
    final targetSpaceId = (spaceId ?? _config?.spaceId ?? '').trim();
    if (targetSpaceId.isEmpty || targetSpaceId == _config?.spaceId) {
      _sessionGeneration++;
      _accessToken = null;
      _refreshToken = null;
      _accessTokenExpiresAtMs = 0;
      _refreshTokenExpiresAtMs = 0;
      _inFlightRefresh = null;
    }
    if (targetSpaceId.isNotEmpty) {
      await _runCredentialMutation(
        () => _credentialStore.clear(spaceId: targetSpaceId),
      );
    }
  }

  void _emitTraffic({
    required TrafficDirection direction,
    required TrafficCategory category,
    required int bytes,
  }) {
    if (_disposed || bytes <= 0) return;
    _trafficController.add(
      SyncTransportTrafficEvent(
        transportKind: SyncTransportKind.cloud,
        direction: direction,
        category: category,
        bytes: bytes,
        timestampMs: _nowMsProvider(),
        endpointSummary: _endpointSummary,
      ),
    );
  }

  /// 更新当前设备会话令牌（可由火漆配对或外部持久化恢复注入）。
  void updateSessionTokens({
    required String accessToken,
    String? refreshToken,
    int? accessTokenExpiresAtMs,
    int? refreshTokenExpiresAtMs,
  }) {
    _sessionGeneration++;
    _inFlightRefresh = null;
    _accessToken = accessToken.trim().isEmpty ? null : accessToken.trim();
    if (refreshToken != null) {
      _refreshToken = refreshToken.trim().isEmpty ? null : refreshToken.trim();
    }
    if (accessTokenExpiresAtMs != null) {
      _accessTokenExpiresAtMs = accessTokenExpiresAtMs;
    }
    if (refreshTokenExpiresAtMs != null) {
      _refreshTokenExpiresAtMs = refreshTokenExpiresAtMs;
    }
  }

  @override
  Future<bool> connect(SyncTransportConfig config) async {
    if (_disposed) return false;
    final generation = ++_sessionGeneration;
    _inFlightRefresh = null;
    await _credentialBarrier;
    if (_disposed || generation != _sessionGeneration) return false;
    _manualDisconnect = false;
    _cancelReconnectTimer();

    // 第 1 步：校验 baseUri 与核心标识符，并按需从安全存储恢复会话令牌对
    final rawBaseUrl = (config.cloudBaseUrl ?? config.endpointUrl)?.trim();
    if (rawBaseUrl == null || rawBaseUrl.isEmpty) {
      _config = null;
      _baseUri = null;
      _connected = false;
      _updateDiagnostics(
        readiness: CloudReadinessState.unconfigured,
        backendReachable: false,
        authenticated: false,
        realtimeWebSocketLive: false,
      );
      _setState(SyncTransportConnectionState.unconfigured);
      return false;
    }

    if (!LanAddressGuard.isSafeIdentifier(config.spaceId) ||
        !LanAddressGuard.isSafeIdentity(config.memberId) ||
        !LanAddressGuard.isSafeIdentity(config.deviceId)) {
      _baseUri = null;
      _connected = false;
      _updateDiagnostics(
        readiness: CloudReadinessState.unconfigured,
        backendReachable: false,
        authenticated: false,
        realtimeWebSocketLive: false,
        lastErrorCode: 'invalid_identifier',
        lastErrorMessage: '空间或设备标识非法，已拒绝云端连接',
      );
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    final validated = CloudEndpointValidator.validateBaseUrl(rawBaseUrl);
    if (validated == null) {
      _baseUri = null;
      _connected = false;
      _updateDiagnostics(
        readiness: CloudReadinessState.unconfigured,
        backendReachable: false,
        authenticated: false,
        realtimeWebSocketLive: false,
        lastErrorCode: 'invalid_endpoint',
        lastErrorMessage: '云端服务地址不符合 HTTPS 公网安全规范',
      );
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    final normalizedUrl =
        SyncRepositoryIdentityHelper.normalizeEndpointUrl(
          validated.toString(),
        ) ??
        validated.toString();
    final previousSpaceId = _config?.spaceId;
    final previousMemberId = _config?.memberId;
    final previousDeviceId = _config?.deviceId;
    final previousNormalizedUrl = _baseUri == null
        ? null
        : SyncRepositoryIdentityHelper.normalizeEndpointUrl(
            _baseUri!.toString(),
          );
    if ((previousSpaceId != null && previousSpaceId != config.spaceId) ||
        (previousMemberId != null && previousMemberId != config.memberId) ||
        (previousDeviceId != null && previousDeviceId != config.deviceId) ||
        (previousNormalizedUrl != null &&
            previousNormalizedUrl != normalizedUrl)) {
      await _closeWebSocket();
      if (_disposed || generation != _sessionGeneration) return false;
      _knownRemoteBlobs.clear();
      _onlinePeers.clear();
      _seenCoViewSignalIds.clear();
      _lastCoViewUpdatedAtByLeader.clear();
      _coViewClockOffsetBySender.clear();
      _accessToken = null;
      _refreshToken = null;
      _accessTokenExpiresAtMs = 0;
      _refreshTokenExpiresAtMs = 0;
      _inFlightRefresh = null;
      _rateLimitedUntilMs = 0;
      if (!_disposed) {
        _peersController.add(const <SyncPeerPresence>[]);
      }
    }

    _config = config;
    _baseUri = validated;

    final configAccess = config.sessionToken?.trim();
    final configRefresh = _cloudNullableTrimmedString(
      config.extra['refreshToken'],
    );
    final configAccessExp = _cloudNullableFiniteInt(
      config.extra['accessTokenExpiresAtMs'],
    );
    final configRefreshExp = _cloudNullableFiniteInt(
      config.extra['refreshTokenExpiresAtMs'],
    );
    final configHasTokens =
        (configAccess != null && configAccess.isNotEmpty) ||
        (configRefresh != null && configRefresh.isNotEmpty);

    if (configAccess != null && configAccess.isNotEmpty) {
      _accessToken = configAccess;
      _accessTokenExpiresAtMs = configAccessExp ?? 0;
    }
    if (configRefresh != null && configRefresh.isNotEmpty) {
      _refreshToken = configRefresh;
      _refreshTokenExpiresAtMs = configRefreshExp ?? 0;
    }

    if (!configHasTokens &&
        (_accessToken == null || _accessToken!.isEmpty) &&
        (_refreshToken == null || _refreshToken!.isEmpty)) {
      final restored = await _credentialStore.load(
        spaceId: config.spaceId,
        baseUrl: normalizedUrl,
        deviceId: config.deviceId,
      );
      if (_disposed || generation != _sessionGeneration) return false;
      if (restored != null &&
          (restored.memberId.isEmpty || restored.memberId == config.memberId)) {
        if (restored.accessToken.isNotEmpty) {
          _accessToken = restored.accessToken;
          _accessTokenExpiresAtMs = restored.accessTokenExpiresAtMs;
        }
        if (restored.refreshToken.isNotEmpty) {
          _refreshToken = restored.refreshToken;
          _refreshTokenExpiresAtMs = restored.refreshTokenExpiresAtMs;
        }
      }
    }

    _setState(SyncTransportConnectionState.connecting);

    // 第 2 步：探测公开 GET /v1/health
    final health = await _probeHealthEndpointDetailed(validated);
    if (_disposed || generation != _sessionGeneration) return false;
    if (!health.ok) {
      _connected = false;
      _updateDiagnostics(
        readiness: CloudReadinessState.endpointUnreachable,
        backendReachable: false,
        authenticated: false,
        realtimeWebSocketLive: false,
        lastErrorCode: health.errorCode ?? 'endpoint_unreachable',
        lastErrorMessage: health.errorMessage ?? '云端服务不可达',
        isNetworkError: true,
        isAuthError: false,
      );
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    // 第 3 步：鉴权验活（无令牌绝不置 connected；先刷新临期令牌，再经 GET /quota 验活）
    final hasAccess = _accessToken != null && _accessToken!.isNotEmpty;
    final hasRefresh = _refreshToken != null && _refreshToken!.isNotEmpty;
    if (!hasAccess && !hasRefresh) {
      _connected = false;
      _updateDiagnostics(
        readiness: CloudReadinessState.backendReachableUnauthenticated,
        backendReachable: true,
        authenticated: false,
        realtimeWebSocketLive: false,
        lastErrorCode: 'unauthenticated',
        lastErrorMessage: '云端服务可达，但尚未完成设备登录配对授权',
        isNetworkError: false,
        isAuthError: true,
      );
      _setState(SyncTransportConnectionState.disconnected);
      return false;
    }

    if ((!hasAccess || _isAccessTokenNearExpiry()) && hasRefresh) {
      final preRefresh = await _refreshSessionDetailed();
      if (_disposed || generation != _sessionGeneration) return false;
      switch (preRefresh.outcome) {
        case _CloudRefreshOutcome.refreshed:
          break;
        case _CloudRefreshOutcome.deviceRevoked:
        case _CloudRefreshOutcome.spaceUnbound:
        case _CloudRefreshOutcome.sessionExpired:
          return false;
        case _CloudRefreshOutcome.noRefreshToken:
        case _CloudRefreshOutcome.rateLimited:
        case _CloudRefreshOutcome.networkOrServerError:
          if (_accessToken == null || _accessToken!.isEmpty) {
            _connected = false;
            _updateDiagnostics(
              readiness: CloudReadinessState.endpointUnreachable,
              backendReachable: true,
              authenticated: false,
              realtimeWebSocketLive: false,
              lastErrorCode: preRefresh.errorCode ?? 'refresh_network_error',
              lastErrorMessage: preRefresh.errorMessage ?? '刷新云端会话时网络或服务端异常',
              isNetworkError: true,
              isAuthError: false,
            );
            _setState(SyncTransportConnectionState.error);
            return false;
          }
      }
    }

    final quotaVerified = await _verifySessionViaQuota(
      validated,
      spaceId: config.spaceId,
      persistIfValid: configHasTokens,
      generation: generation,
    );
    if (!quotaVerified || _disposed || generation != _sessionGeneration) {
      return false;
    }

    // 第 4 步：进入已鉴权状态，按需建立实时 WebSocket（WS 瞬时失败优雅降级为 authenticatedHttpOnly）
    _connected = true;
    _reconnectAttempt = 0;
    _wsAuthRefreshedInCycle = false;

    if (!enableRealtimeWebSocket) {
      _updateDiagnostics(
        readiness: CloudReadinessState.authenticatedHttpOnly,
        backendReachable: true,
        authenticated: true,
        realtimeWebSocketLive: false,
        isNetworkError: false,
        isAuthError: false,
      );
      _setState(SyncTransportConnectionState.connected);
      return true;
    }

    final wsOutcome = await _openWebSocket();
    if (_disposed || generation != _sessionGeneration) return false;
    switch (wsOutcome) {
      case _WsOpenOutcome.connected:
        _connected = true;
        _updateDiagnostics(
          readiness: CloudReadinessState.authenticatedRealtime,
          backendReachable: true,
          authenticated: true,
          realtimeWebSocketLive: true,
          isNetworkError: false,
          isAuthError: false,
        );
        _setState(SyncTransportConnectionState.connected);
        return true;
      case _WsOpenOutcome.transientFailure:
        _connected = true;
        _updateDiagnostics(
          readiness: CloudReadinessState.authenticatedHttpOnly,
          backendReachable: true,
          authenticated: true,
          realtimeWebSocketLive: false,
          lastErrorCode: 'ws_connect_failed',
          lastErrorMessage: '实时通道暂不可用，已降级为普通同步并自动重连',
          isNetworkError: true,
          isAuthError: false,
        );
        _setState(SyncTransportConnectionState.connected);
        return true;
      case _WsOpenOutcome.deviceRevoked:
      case _WsOpenOutcome.authExpired:
      case _WsOpenOutcome.spaceUnbound:
        return false;
    }
  }

  Future<bool> _verifySessionViaQuota(
    Uri baseUri, {
    required String spaceId,
    required bool persistIfValid,
    required int generation,
  }) async {
    final quotaUri = CloudEndpointValidator.buildApiUri(
      baseUri,
      CloudApiRoutes.spaceQuotaPath(spaceId),
    );

    Future<CloudHttpResponse> sendOnce() async {
      final resp = await _httpClient.send(
        method: 'GET',
        uri: quotaUri,
        headers: <String, String>{
          'Authorization': 'Bearer $_accessToken',
          'Accept': 'application/json',
        },
      );
      _emitTraffic(
        direction: TrafficDirection.upload,
        category: TrafficCategory.handshake,
        bytes: 64,
      );
      _emitTraffic(
        direction: TrafficDirection.download,
        category: TrafficCategory.handshake,
        bytes: resp.bodyBytes.length,
      );
      return resp;
    }

    CloudHttpResponse resp;
    try {
      resp = await sendOnce();
      if (_disposed || generation != _sessionGeneration) return false;
    } catch (e) {
      if (_disposed || generation != _sessionGeneration) return false;
      _connected = false;
      _updateDiagnostics(
        readiness: CloudReadinessState.endpointUnreachable,
        backendReachable: false,
        authenticated: false,
        realtimeWebSocketLive: false,
        lastErrorCode: 'network_error',
        lastErrorMessage: _redactError(e.toString()),
        isNetworkError: true,
        isAuthError: false,
      );
      _setState(SyncTransportConnectionState.error);
      return false;
    }

    if (resp.statusCode == 401) {
      final firstJson = resp.tryDecodeJsonObject();
      final firstErrCode =
          (_cloudNullableTrimmedString(firstJson?['error']) ?? '')
              .toUpperCase();
      if (_isRevocationErrorCode(firstErrCode)) {
        await _handleDeviceRevoked(
          spaceId: spaceId,
          errorCode: firstErrCode,
          errorMessage: _cloudNullableTrimmedString(firstJson?['message']),
        );
        return false;
      }

      if (_refreshToken != null && _refreshToken!.isNotEmpty) {
        final refreshRes = await _refreshSessionDetailed();
        if (_disposed || generation != _sessionGeneration) return false;
        switch (refreshRes.outcome) {
          case _CloudRefreshOutcome.refreshed:
            try {
              resp = await sendOnce();
              if (_disposed || generation != _sessionGeneration) return false;
            } catch (e) {
              if (_disposed || generation != _sessionGeneration) return false;
              _connected = false;
              _updateDiagnostics(
                readiness: CloudReadinessState.endpointUnreachable,
                backendReachable: false,
                authenticated: false,
                realtimeWebSocketLive: false,
                lastErrorCode: 'network_error',
                lastErrorMessage: _redactError(e.toString()),
                isNetworkError: true,
                isAuthError: false,
              );
              _setState(SyncTransportConnectionState.error);
              return false;
            }
          case _CloudRefreshOutcome.deviceRevoked:
          case _CloudRefreshOutcome.spaceUnbound:
          case _CloudRefreshOutcome.sessionExpired:
            return false;
          case _CloudRefreshOutcome.noRefreshToken:
            await _handleSessionExpired(
              spaceId: spaceId,
              clearStoredCredentials: true,
              errorCode: firstErrCode.isNotEmpty
                  ? firstErrCode
                  : 'TOKEN_EXPIRED',
              errorMessage: _cloudNullableTrimmedString(firstJson?['message']),
            );
            return false;
          case _CloudRefreshOutcome.rateLimited:
          case _CloudRefreshOutcome.networkOrServerError:
            _connected = false;
            _updateDiagnostics(
              readiness: CloudReadinessState.endpointUnreachable,
              backendReachable: true,
              authenticated: false,
              realtimeWebSocketLive: false,
              lastErrorCode: refreshRes.errorCode ?? 'refresh_network_error',
              lastErrorMessage: refreshRes.errorMessage ?? '刷新云端会话时网络异常',
              isNetworkError: true,
              isAuthError: false,
            );
            _setState(SyncTransportConnectionState.error);
            return false;
        }
      } else {
        await _handleSessionExpired(
          spaceId: spaceId,
          clearStoredCredentials: true,
          errorCode: firstErrCode.isNotEmpty ? firstErrCode : 'TOKEN_EXPIRED',
          errorMessage: _cloudNullableTrimmedString(firstJson?['message']),
        );
        return false;
      }
    }

    if (await _handlePossibleSpaceUnboundResponse(resp)) {
      return false;
    }

    final json = resp.tryDecodeJsonObject();
    final errCode = (_cloudNullableTrimmedString(json?['error']) ?? '')
        .toUpperCase();
    final errMsg = _cloudNullableTrimmedString(json?['message']);

    if (resp.statusCode == 200) {
      if (persistIfValid &&
          _refreshToken != null &&
          _refreshToken!.isNotEmpty) {
        await _persistCurrentSession();
      }
      return true;
    }

    if (_isDeviceRevokedResponse(resp.statusCode, json)) {
      await _handleDeviceRevoked(
        spaceId: spaceId,
        errorCode: errCode.isNotEmpty ? errCode : 'DEVICE_REVOKED',
        errorMessage: errMsg,
      );
      return false;
    }

    if (resp.statusCode == 401 || resp.statusCode == 403) {
      final hasRefreshLeft = _refreshToken != null && _refreshToken!.isNotEmpty;
      await _handleSessionExpired(
        spaceId: spaceId,
        clearStoredCredentials: !hasRefreshLeft,
        errorCode: errCode.isNotEmpty ? errCode : 'http_${resp.statusCode}',
        errorMessage: errMsg,
      );
      return false;
    }

    if (resp.statusCode == 429) {
      _recordRateLimitBackoff(resp.headers);
    }

    _connected = false;
    _updateDiagnostics(
      readiness: CloudReadinessState.endpointUnreachable,
      backendReachable: resp.statusCode < 500,
      authenticated: false,
      realtimeWebSocketLive: false,
      lastErrorCode: errCode.isNotEmpty ? errCode : 'http_${resp.statusCode}',
      lastErrorMessage: errMsg ?? '云端服务响应异常（HTTP ${resp.statusCode}）',
      isNetworkError: true,
      isAuthError: false,
    );
    _setState(SyncTransportConnectionState.error);
    return false;
  }

  @override
  Future<void> disconnect() async {
    final generation = ++_sessionGeneration;
    _inFlightRefresh = null;
    _manualDisconnect = true;
    _connected = false;
    _wsGeneration += 1;
    _openingWs = false;
    _wsAuthRefreshedInCycle = false;
    _cancelReconnectTimer();
    await _closeWebSocket();
    if (_disposed || generation != _sessionGeneration) return;
    // 仅清理内存会话引用，绝不破坏安全存储中的持久化会话令牌（便于退后台后冷启恢复）。
    _accessToken = null;
    _refreshToken = null;
    _accessTokenExpiresAtMs = 0;
    _refreshTokenExpiresAtMs = 0;
    _inFlightRefresh = null;
    _onlinePeers.clear();
    if (!_disposed) {
      _peersController.add(const <SyncPeerPresence>[]);
    }
    if (_diagnostics.readiness.isAuthenticated) {
      _updateDiagnostics(
        readiness: isConfigured
            ? CloudReadinessState.backendReachableUnauthenticated
            : CloudReadinessState.unconfigured,
        backendReachable: isConfigured && _diagnostics.backendReachable,
        authenticated: false,
        realtimeWebSocketLive: false,
      );
    }
    _setState(
      isConfigured
          ? SyncTransportConnectionState.disconnected
          : SyncTransportConnectionState.unconfigured,
    );
  }

  /// 接口 1/7：`GET /v1/health` 服务健康检查与 E2EE 零知识协商。
  @override
  Future<bool> checkHealth() async {
    if (_disposed || _baseUri == null) return false;
    return (await _probeHealthEndpointDetailed(_baseUri!)).ok;
  }

  Future<({bool ok, String? errorCode, String? errorMessage})>
  _probeHealthEndpointDetailed(Uri baseUri) async {
    final uri = CloudEndpointValidator.buildApiUri(
      baseUri,
      CloudApiRoutes.healthPath,
    );
    try {
      final resp = await _httpClient.send(
        method: 'GET',
        uri: uri,
        headers: const <String, String>{'Accept': 'application/json'},
      );
      _emitTraffic(
        direction: TrafficDirection.upload,
        category: TrafficCategory.handshake,
        bytes: 64,
      );
      _emitTraffic(
        direction: TrafficDirection.download,
        category: TrafficCategory.handshake,
        bytes: resp.bodyBytes.length,
      );
      if (resp.statusCode != 200) {
        return (
          ok: false,
          errorCode: 'http_${resp.statusCode}',
          errorMessage: '云端健康检查失败（HTTP ${resp.statusCode}）',
        );
      }
      final body = resp.tryDecodeJsonObject();
      if (body == null) {
        return (
          ok: false,
          errorCode: 'invalid_health_payload',
          errorMessage: '云端健康检查响应格式无效',
        );
      }
      final healthy =
          body['status'] == 'ok' &&
          body['e2eeRequired'] == true &&
          body['zeroKnowledge'] == true;
      if (!healthy) {
        return (
          ok: false,
          errorCode: 'health_policy_mismatch',
          errorMessage: '云端节点未声明强制零知识加密能力',
        );
      }
      return (ok: true, errorCode: null, errorMessage: null);
    } catch (e) {
      return (
        ok: false,
        errorCode: 'network_error',
        errorMessage: _redactError(e.toString()),
      );
    }
  }

  /// 接口 2/7（create）：`POST /v1/pairing/rooms` 创建 10 分钟火漆配对房间。
  Future<CloudPairingResult> createPairingRoom({
    required String identityPublicKeyB64,
    required String handshakeCiphertextB64,
    required String securityEmblemHash,
    int ttlSeconds = 600,
  }) async {
    if (_disposed || _baseUri == null || _config == null) {
      return CloudPairingResult.failure(
        errorCode: 'unconfigured',
        errorMessage: '云端后端未配置，未发起任何公网请求',
      );
    }
    final payload = <String, Object?>{
      'action': 'create',
      'spaceId': _config!.spaceId,
      'memberId': _config!.memberId,
      'deviceId': _config!.deviceId,
      'identityPublicKeyB64': identityPublicKeyB64.trim(),
      'handshakeCiphertextB64': handshakeCiphertextB64.trim(),
      'securityEmblemHash': securityEmblemHash.trim().toLowerCase(),
      'ttlSeconds': ttlSeconds.clamp(60, 600),
    };
    return _postPairingAction(
      payload,
      requireAuth: _accessToken != null && _accessToken!.isNotEmpty,
    );
  }

  /// 接口 2/7（join）：`POST /v1/pairing/rooms` 凭 8 位短码加入火漆配对房间（支持 `partner` / `same_member_device`）。
  Future<CloudPairingResult> joinPairingRoom({
    required String roomCode,
    required String identityPublicKeyB64,
    required String handshakeCiphertextB64,
    required String securityEmblemHash,
    String? joinMode,
  }) async {
    if (_disposed || _baseUri == null || _config == null) {
      return CloudPairingResult.failure(
        errorCode: 'unconfigured',
        errorMessage: '云端后端未配置，未发起任何公网请求',
      );
    }
    final cleanJoinMode = joinMode?.trim();
    if (cleanJoinMode != null &&
        cleanJoinMode.isNotEmpty &&
        !LanAddressGuard.isSafeIdentifier(cleanJoinMode)) {
      return CloudPairingResult.failure(
        errorCode: 'invalid_join_mode',
        errorMessage: '非法的配对加入模式标识',
      );
    }
    final payload = <String, Object?>{
      'action': 'join',
      'roomCode': roomCode.trim().toUpperCase(),
      'memberId': _config!.memberId,
      'deviceId': _config!.deviceId,
      'identityPublicKeyB64': identityPublicKeyB64.trim(),
      'handshakeCiphertextB64': handshakeCiphertextB64.trim(),
      'securityEmblemHash': securityEmblemHash.trim().toLowerCase(),
      if (cleanJoinMode != null && cleanJoinMode.isNotEmpty)
        'joinMode': cleanJoinMode,
    };
    return _postPairingAction(
      payload,
      requireAuth: _accessToken != null && _accessToken!.isNotEmpty,
    );
  }

  /// 接口 2/7（poll）：`POST /v1/pairing/rooms` 房主轮询伴侣加入结果。
  Future<CloudPairingResult> pollPairingRoom({required String roomCode}) async {
    if (_disposed || _baseUri == null || _config == null) {
      return CloudPairingResult.failure(
        errorCode: 'unconfigured',
        errorMessage: '云端后端未配置，未发起任何公网请求',
      );
    }
    final payload = <String, Object?>{
      'action': 'poll',
      'roomCode': roomCode.trim().toUpperCase(),
    };
    return _postPairingAction(payload, requireAuth: true);
  }

  Future<CloudPairingResult> _postPairingAction(
    Map<String, Object?> payload, {
    bool requireAuth = false,
  }) async {
    if (LanAddressGuard.hasForbiddenPayloadMarker(payload)) {
      return CloudPairingResult.failure(
        errorCode: 'vault_isolation_violation',
        errorMessage: '拦截到违反暗室或零明文约束的配对请求',
      );
    }
    final generation = _sessionGeneration;
    final uri = CloudEndpointValidator.buildApiUri(
      _baseUri!,
      CloudApiRoutes.pairingRoomsPath,
    );
    final bodyBytes = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (requireAuth && _accessToken != null)
        'Authorization': 'Bearer $_accessToken',
    };
    try {
      final resp = await _httpClient.send(
        method: 'POST',
        uri: uri,
        headers: headers,
        bodyBytes: bodyBytes,
      );
      if (_disposed || generation != _sessionGeneration) {
        return CloudPairingResult.failure(errorCode: 'session_changed');
      }
      _emitTraffic(
        direction: TrafficDirection.upload,
        category: TrafficCategory.handshake,
        bytes: bodyBytes.length,
      );
      _emitTraffic(
        direction: TrafficDirection.download,
        category: TrafficCategory.handshake,
        bytes: resp.bodyBytes.length,
      );
      final json = resp.tryDecodeJsonObject();
      if (resp.statusCode == 429) {
        _recordRateLimitBackoff(resp.headers);
      }
      if (resp.statusCode != 200 && resp.statusCode != 201 || json == null) {
        return CloudPairingResult.failure(
          errorCode:
              _cloudNullableTrimmedString(json?['error']) ??
              'http_${resp.statusCode}',
          errorMessage: _cloudNullableTrimmedString(json?['message']),
        );
      }

      CloudSessionTokens? tokens;
      if (json['accessToken'] is String && json['refreshToken'] is String) {
        tokens = CloudSessionTokens.fromJson(json);
        if (tokens.accessToken.isNotEmpty && tokens.refreshToken.isNotEmpty) {
          final cfg = _config!;
          if ((tokens.spaceId.isNotEmpty && tokens.spaceId != cfg.spaceId) ||
              (tokens.memberId.isNotEmpty && tokens.memberId != cfg.memberId) ||
              (tokens.deviceId.isNotEmpty && tokens.deviceId != cfg.deviceId)) {
            return CloudPairingResult.failure(
              errorCode: 'session_identity_mismatch',
            );
          }
          await _persistSessionTokens(tokens);
          if (_disposed || generation != _sessionGeneration) {
            return CloudPairingResult.failure(errorCode: 'session_changed');
          }
          _accessToken = tokens.accessToken;
          _refreshToken = tokens.refreshToken;
          _accessTokenExpiresAtMs = tokens.accessTokenExpiresAtMs;
          _refreshTokenExpiresAtMs = tokens.refreshTokenExpiresAtMs;
        }
      }

      return CloudPairingResult(
        ok: true,
        roomCode: _cloudNullableTrimmedString(json['roomCode']),
        spaceId: _cloudNullableTrimmedString(json['spaceId']),
        status: _cloudNullableTrimmedString(json['status']),
        expiresAtMs: _cloudNullableFiniteInt(json['expiresAtMs']),
        peerMemberId:
            _cloudNullableTrimmedString(json['hostMemberId']) ??
            _cloudNullableTrimmedString(json['guestMemberId']),
        peerDeviceId:
            _cloudNullableTrimmedString(json['hostDeviceId']) ??
            _cloudNullableTrimmedString(json['guestDeviceId']),
        peerIdentityPublicKeyB64:
            _cloudNullableTrimmedString(json['hostIdentityPublicKeyB64']) ??
            _cloudNullableTrimmedString(json['guestIdentityPublicKeyB64']),
        peerHandshakeCiphertextB64:
            _cloudNullableTrimmedString(json['hostHandshakeCiphertextB64']) ??
            _cloudNullableTrimmedString(json['guestHandshakeCiphertextB64']),
        securityEmblemHash:
            _cloudNullableTrimmedString(json['securityEmblemHash']) ??
            _cloudNullableTrimmedString(json['guestSecurityEmblemHash']),
        tokens: tokens,
      );
    } catch (e) {
      return CloudPairingResult.failure(
        errorCode: 'network_error',
        errorMessage: _redactError(e.toString()),
      );
    }
  }

  /// 接口 3/7：`POST /v1/sessions/refresh` 设备会话滚动换签（带 SingleFlight 锁防止并发 401 重放踢登）。
  Future<CloudSessionTokens?> refreshSession() {
    return _refreshSessionDetailed().then((res) => res.tokens);
  }

  Future<_RefreshSessionResult> _refreshSessionDetailed() {
    final existing = _inFlightRefresh;
    if (existing != null) {
      return existing;
    }
    if (_disposed ||
        _baseUri == null ||
        _config == null ||
        _refreshToken == null ||
        _refreshToken!.isEmpty) {
      return Future<_RefreshSessionResult>.value(
        const _RefreshSessionResult(
          outcome: _CloudRefreshOutcome.noRefreshToken,
          errorCode: 'missing_refresh_token',
        ),
      );
    }

    late final Future<_RefreshSessionResult> future;
    future = _performRefreshSession().whenComplete(() {
      if (identical(_inFlightRefresh, future)) {
        _inFlightRefresh = null;
      }
    });
    _inFlightRefresh = future;
    return future;
  }

  Future<_RefreshSessionResult> _performRefreshSession() async {
    if (_disposed ||
        _baseUri == null ||
        _config == null ||
        _refreshToken == null ||
        _refreshToken!.isEmpty) {
      return const _RefreshSessionResult(
        outcome: _CloudRefreshOutcome.noRefreshToken,
        errorCode: 'missing_refresh_token',
      );
    }

    final generation = _sessionGeneration;
    final targetConfig = _config!;
    final targetSpaceId = targetConfig.spaceId;
    final uri = CloudEndpointValidator.buildApiUri(
      _baseUri!,
      CloudApiRoutes.sessionRefreshPath,
    );
    final bodyBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'spaceId': targetSpaceId,
          'memberId': _config!.memberId,
          'deviceId': _config!.deviceId,
          'refreshToken': _refreshToken,
        }),
      ),
    );
    try {
      final resp = await _httpClient.send(
        method: 'POST',
        uri: uri,
        headers: const <String, String>{
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
        bodyBytes: bodyBytes,
      );
      if (_disposed || generation != _sessionGeneration) {
        return const _RefreshSessionResult(
          outcome: _CloudRefreshOutcome.networkOrServerError,
          errorCode: 'session_changed',
        );
      }
      _emitTraffic(
        direction: TrafficDirection.upload,
        category: TrafficCategory.handshake,
        bytes: bodyBytes.length,
      );
      _emitTraffic(
        direction: TrafficDirection.download,
        category: TrafficCategory.handshake,
        bytes: resp.bodyBytes.length,
      );
      if (resp.statusCode == 429) {
        _recordRateLimitBackoff(resp.headers);
        return const _RefreshSessionResult(
          outcome: _CloudRefreshOutcome.rateLimited,
          errorCode: 'http_429',
          errorMessage: '云端换签请求过于频繁，请稍后重试',
        );
      }
      if (await _handlePossibleSpaceUnboundResponse(resp)) {
        return const _RefreshSessionResult(
          outcome: _CloudRefreshOutcome.spaceUnbound,
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }

      final json = resp.tryDecodeJsonObject();
      final errCode = (_cloudNullableTrimmedString(json?['error']) ?? '')
          .toUpperCase();
      final errMsg = _cloudNullableTrimmedString(json?['message']);

      if (resp.statusCode != 200) {
        if (_isDeviceRevokedResponse(resp.statusCode, json)) {
          await _handleDeviceRevoked(
            spaceId: targetSpaceId,
            errorCode: errCode.isNotEmpty ? errCode : 'DEVICE_REVOKED',
            errorMessage: errMsg,
          );
          return _RefreshSessionResult(
            outcome: _CloudRefreshOutcome.deviceRevoked,
            errorCode: errCode.isNotEmpty ? errCode : 'DEVICE_REVOKED',
            errorMessage: errMsg,
          );
        }
        if (resp.statusCode == 401) {
          await _handleSessionExpired(
            spaceId: targetSpaceId,
            clearStoredCredentials: true,
            errorCode: errCode.isNotEmpty ? errCode : 'TOKEN_EXPIRED',
            errorMessage: errMsg,
          );
          return _RefreshSessionResult(
            outcome: _CloudRefreshOutcome.sessionExpired,
            errorCode: errCode.isNotEmpty ? errCode : 'TOKEN_EXPIRED',
            errorMessage: errMsg,
          );
        }
        // 5xx 或其他瞬时故障绝不清空安全存储中的有效凭据！
        return _RefreshSessionResult(
          outcome: _CloudRefreshOutcome.networkOrServerError,
          errorCode: errCode.isNotEmpty ? errCode : 'http_${resp.statusCode}',
          errorMessage: errMsg ?? '云端会话刷新失败（HTTP ${resp.statusCode}）',
        );
      }

      if (json == null) {
        return const _RefreshSessionResult(
          outcome: _CloudRefreshOutcome.networkOrServerError,
          errorCode: 'invalid_refresh_payload',
        );
      }
      final tokens = CloudSessionTokens.fromJson(json);
      if (tokens.accessToken.isEmpty || tokens.refreshToken.isEmpty) {
        return const _RefreshSessionResult(
          outcome: _CloudRefreshOutcome.networkOrServerError,
          errorCode: 'empty_refresh_tokens',
        );
      }
      if (_disposed ||
          generation != _sessionGeneration ||
          (tokens.spaceId.isNotEmpty &&
              tokens.spaceId != targetConfig.spaceId) ||
          (tokens.memberId.isNotEmpty &&
              tokens.memberId != targetConfig.memberId) ||
          (tokens.deviceId.isNotEmpty &&
              tokens.deviceId != targetConfig.deviceId)) {
        return const _RefreshSessionResult(
          outcome: _CloudRefreshOutcome.networkOrServerError,
          errorCode: 'space_switched_during_refresh',
        );
      }

      // 原子先落盘：必须先 await 安全存储落盘，再更新内存令牌，严防崩溃后重放旧 refresh jti 触发 TOKEN_REUSE_DETECTED！
      await _persistSessionTokens(tokens);
      if (_disposed || generation != _sessionGeneration) {
        return const _RefreshSessionResult(
          outcome: _CloudRefreshOutcome.networkOrServerError,
          errorCode: 'space_switched_during_refresh',
        );
      }
      _accessToken = tokens.accessToken;
      _refreshToken = tokens.refreshToken;
      _accessTokenExpiresAtMs = tokens.accessTokenExpiresAtMs;
      _refreshTokenExpiresAtMs = tokens.refreshTokenExpiresAtMs;
      return _RefreshSessionResult(
        outcome: _CloudRefreshOutcome.refreshed,
        tokens: tokens,
      );
    } catch (e) {
      return _RefreshSessionResult(
        outcome: _CloudRefreshOutcome.networkOrServerError,
        errorCode: 'network_error',
        errorMessage: _redactError(e.toString()),
      );
    }
  }

  List<List<Map<String, Object?>>> _partitionWireEnvelopes(
    List<Map<String, Object?>> wireEnvelopes,
  ) {
    final batches = <List<Map<String, Object?>>>[];
    var current = <Map<String, Object?>>[];
    var currentBytes = 128; // 外壳 JSON 头部预留

    for (final item in wireEnvelopes) {
      final itemBytes = utf8.encode(jsonEncode(item)).length + 2;
      final exceedsCount = current.length >= maxPushBatchCount;
      final exceedsSize =
          current.isNotEmpty && currentBytes + itemBytes > maxPushBatchBytes;
      if (exceedsCount || exceedsSize) {
        batches.add(current);
        current = <Map<String, Object?>>[];
        currentBytes = 128;
      }
      current.add(item);
      currentBytes += itemBytes;
    }
    if (current.isNotEmpty) {
      batches.add(current);
    }
    return batches;
  }

  /// 接口 4/7（Push）：`POST /v1/spaces/{spaceId}/ops` 批量幂等推送加密 OpLog 信封（自动按 100 条 / 480 KiB 分片）。
  @override
  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes) async {
    if (_disposed || !isConfigured) {
      return SyncPushResult.failure(
        errorCode: 'unconfigured',
        errorMessage: '云端同步未配置后端地址，未发起任何公网请求',
      );
    }
    if (!_connected || _config == null) {
      return SyncPushResult.failure(
        errorCode: 'not_connected',
        errorMessage: '云端同步通道尚未连接',
      );
    }
    if (envelopes.isEmpty) {
      return const SyncPushResult(accepted: true, acceptedCount: 0);
    }

    final wireEnvelopes = <Map<String, Object?>>[];
    for (final env in envelopes) {
      if (env.spaceId != _config!.spaceId ||
          !LanAddressGuard.isSafeEnvelope(env)) {
        return SyncPushResult.failure(
          errorCode: 'vault_or_invalid_envelope',
          errorMessage: '拦截到非法或违反暗室隔离规则的加密信封',
        );
      }
      wireEnvelopes.add(_toCloudEnvelopeJson(env));
    }

    final uri = CloudEndpointValidator.buildApiUri(
      _baseUri!,
      CloudApiRoutes.spaceOpsPath(_config!.spaceId),
    );
    final batches = _partitionWireEnvelopes(wireEnvelopes);

    final generation = _sessionGeneration;
    final expectedSpaceId = _config!.spaceId;
    final expectedDeviceId = _config!.deviceId;
    _setState(SyncTransportConnectionState.syncing);
    var totalAccepted = 0;
    var totalSent = 0;
    var totalRecv = 0;
    String? latestCursor;

    try {
      for (final batch in batches) {
        final batchJson = await SyncWorkerIsolate.instance.encodeJson(
          <String, Object?>{
            'protocolVersion': kCoupleSyncProtocolVersion,
            'deviceId': expectedDeviceId,
            'envelopes': batch,
          },
          complexityHint: batch.length * 8,
        );
        if (_disposed ||
            generation != _sessionGeneration ||
            !_connected ||
            _config == null ||
            _config!.spaceId != expectedSpaceId ||
            _config!.deviceId != expectedDeviceId) {
          return SyncPushResult.failure(
            errorCode: 'session_changed',
            errorMessage: '云端同步会话已断开或切换，已取消旧批次发送',
          );
        }
        final bodyBytes = Uint8List.fromList(utf8.encode(batchJson));
        final resp = await _sendAuthenticatedJson(
          method: 'POST',
          uri: uri,
          bodyBytes: bodyBytes,
          category: TrafficCategory.opLog,
        );
        if (resp == null) {
          if (generation == _sessionGeneration) {
            _setState(SyncTransportConnectionState.error);
          }
          return SyncPushResult.failure(
            errorCode: 'unauthorized',
            errorMessage: '缺少有效访问令牌',
          );
        }
        if (await _handlePossibleSpaceUnboundResponse(resp)) {
          return SyncPushResult.failure(
            errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
            errorMessage: '对方已解除双人绑定',
          );
        }
        final json = resp.tryDecodeJsonObject();
        if (resp.statusCode == 429) {
          _recordRateLimitBackoff(resp.headers);
          final retrySec = _parseRetryAfterSeconds(resp.headers);
          _setState(SyncTransportConnectionState.connected);
          return SyncPushResult.failure(
            errorCode:
                _cloudNullableTrimmedString(json?['error']) ?? 'http_429',
            errorMessage:
                _cloudNullableTrimmedString(json?['message']) ??
                (retrySec != null ? '请求过于频繁，请 ${retrySec}s 后重试' : '云端请求限流'),
          );
        }
        if (_isDeviceRevokedResponse(resp.statusCode, json)) {
          final errCode =
              _cloudNullableTrimmedString(json?['error']) ?? 'DEVICE_REVOKED';
          final errMsg =
              _cloudNullableTrimmedString(json?['message']) ?? '设备权限已被拒绝或吊销';
          await _handleDeviceRevoked(
            spaceId: _config!.spaceId,
            errorCode: errCode,
            errorMessage: errMsg,
          );
          return SyncPushResult.failure(
            errorCode: errCode,
            errorMessage: errMsg,
          );
        }
        if (resp.statusCode == 401) {
          final errCode =
              _cloudNullableTrimmedString(json?['error']) ?? 'TOKEN_EXPIRED';
          final errMsg = _cloudNullableTrimmedString(json?['message']);
          if (_refreshToken == null || _refreshToken!.isEmpty) {
            await _handleSessionExpired(
              spaceId: _config!.spaceId,
              clearStoredCredentials: true,
              errorCode: errCode,
              errorMessage: errMsg,
            );
          } else {
            _setState(SyncTransportConnectionState.error);
          }
          return SyncPushResult.failure(
            errorCode: errCode,
            errorMessage: errMsg ?? '访问令牌已失效',
          );
        }
        if (resp.statusCode == 403) {
          _setState(SyncTransportConnectionState.error);
          return SyncPushResult.failure(
            errorCode:
                _cloudNullableTrimmedString(json?['error']) ?? 'http_403',
            errorMessage:
                _cloudNullableTrimmedString(json?['message']) ?? '设备权限已被拒绝或吊销',
          );
        }
        if (resp.statusCode != 200 || json == null) {
          _setState(SyncTransportConnectionState.error);
          return SyncPushResult.failure(
            errorCode:
                _cloudNullableTrimmedString(json?['error']) ??
                'http_${resp.statusCode}',
            errorMessage: _cloudNullableTrimmedString(json?['message']),
          );
        }

        final accepted = (json['acceptedOpIds'] is List)
            ? (json['acceptedOpIds'] as List).length
            : 0;
        final duplicates = (json['duplicateOpIds'] is List)
            ? (json['duplicateOpIds'] as List).length
            : 0;
        totalAccepted += accepted + duplicates;
        totalSent += bodyBytes.length;
        totalRecv += resp.bodyBytes.length;
        final cursorVal = json['latestCursor']?.toString();
        if (cursorVal != null && cursorVal.isNotEmpty) {
          latestCursor = cursorVal;
        }
      }

      if (_connected) {
        _setState(SyncTransportConnectionState.connected);
      }
      return SyncPushResult(
        accepted: true,
        acceptedCount: totalAccepted,
        newCursor: latestCursor,
        bytesSent: totalSent,
        bytesReceived: totalRecv,
      );
    } catch (e) {
      if (generation == _sessionGeneration) {
        _setState(SyncTransportConnectionState.error);
      }
      return SyncPushResult.failure(
        errorCode: 'network_error',
        errorMessage: _redactError(e.toString()),
      );
    }
  }

  /// 接口 4/7（Pull）：`GET /v1/spaces/{spaceId}/ops?sinceCursor=&limit=` 按游标增量拉取密文 OpLog。
  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    if (_disposed || !isConfigured) {
      return SyncPullResult.failure(
        errorCode: 'unconfigured',
        errorMessage: '云端同步未配置后端地址，未发起任何公网请求',
      );
    }
    if (!_connected || _config == null) {
      return SyncPullResult.failure(
        errorCode: 'not_connected',
        errorMessage: '云端同步通道尚未连接',
      );
    }

    final safeSince = int.tryParse(sinceCursor?.trim() ?? '') ?? 0;
    final safeLimit = limit.clamp(1, 200);
    final uri = CloudEndpointValidator.buildApiUri(
      _baseUri!,
      CloudApiRoutes.spaceOpsPath(_config!.spaceId),
      queryParameters: <String, String>{
        'sinceCursor': '${safeSince < 0 ? 0 : safeSince}',
        'limit': '$safeLimit',
      },
    );

    final generation = _sessionGeneration;
    _setState(SyncTransportConnectionState.syncing);
    try {
      final resp = await _sendAuthenticatedJson(
        method: 'GET',
        uri: uri,
        category: TrafficCategory.opLog,
      );
      if (resp == null) {
        if (generation == _sessionGeneration) {
          _setState(SyncTransportConnectionState.error);
        }
        return SyncPullResult.failure(
          errorCode: 'unauthorized',
          errorMessage: '缺少有效访问令牌',
        );
      }
      if (await _handlePossibleSpaceUnboundResponse(resp)) {
        return SyncPullResult.failure(
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      final json = resp.tryDecodeJsonObject();
      if (resp.statusCode == 429) {
        _recordRateLimitBackoff(resp.headers);
        final retrySec = _parseRetryAfterSeconds(resp.headers);
        _setState(SyncTransportConnectionState.connected);
        return SyncPullResult.failure(
          errorCode: _cloudNullableTrimmedString(json?['error']) ?? 'http_429',
          errorMessage:
              _cloudNullableTrimmedString(json?['message']) ??
              (retrySec != null ? '请求过于频繁，请 ${retrySec}s 后重试' : '云端请求限流'),
        );
      }
      if (_isDeviceRevokedResponse(resp.statusCode, json)) {
        final errCode =
            _cloudNullableTrimmedString(json?['error']) ?? 'DEVICE_REVOKED';
        final errMsg =
            _cloudNullableTrimmedString(json?['message']) ?? '设备权限已被拒绝或吊销';
        await _handleDeviceRevoked(
          spaceId: _config!.spaceId,
          errorCode: errCode,
          errorMessage: errMsg,
        );
        return SyncPullResult.failure(errorCode: errCode, errorMessage: errMsg);
      }
      if (resp.statusCode == 401) {
        final errCode =
            _cloudNullableTrimmedString(json?['error']) ?? 'TOKEN_EXPIRED';
        final errMsg = _cloudNullableTrimmedString(json?['message']);
        if (_refreshToken == null || _refreshToken!.isEmpty) {
          await _handleSessionExpired(
            spaceId: _config!.spaceId,
            clearStoredCredentials: true,
            errorCode: errCode,
            errorMessage: errMsg,
          );
        } else {
          _setState(SyncTransportConnectionState.error);
        }
        return SyncPullResult.failure(
          errorCode: errCode,
          errorMessage: errMsg ?? '访问令牌已失效',
        );
      }
      if (resp.statusCode == 403) {
        _setState(SyncTransportConnectionState.error);
        return SyncPullResult.failure(
          errorCode: _cloudNullableTrimmedString(json?['error']) ?? 'http_403',
          errorMessage:
              _cloudNullableTrimmedString(json?['message']) ?? '设备权限已被拒绝或吊销',
        );
      }
      if (resp.statusCode != 200 || json == null) {
        _setState(SyncTransportConnectionState.error);
        return SyncPullResult.failure(
          errorCode:
              _cloudNullableTrimmedString(json?['error']) ??
              'http_${resp.statusCode}',
          errorMessage: _cloudNullableTrimmedString(json?['message']),
        );
      }

      final items = json['items'];
      final envelopes = <SyncEnvelopeV1>[];
      if (items is List) {
        for (final item in items) {
          if (item is! Map) continue;
          try {
            final cursorStr = item['serverCursor']?.toString();
            final rawEnv = item['envelope'];
            if (rawEnv is! Map) continue;
            final parsed = _fromCloudEnvelopeJson(
              <String, dynamic>{
                for (final entry in rawEnv.entries)
                  entry.key.toString(): entry.value,
              },
              spaceId: _config!.spaceId,
              serverCursor: cursorStr,
            );
            if (parsed != null && LanAddressGuard.isSafeEnvelope(parsed)) {
              envelopes.add(parsed);
            }
          } catch (_) {
            // 单条坏信封隔离跳过，防止毒丸阻塞整批拉取
          }
        }
      }

      final nextCursor = json['nextCursor']?.toString() ?? sinceCursor;
      final rawHasMore = _cloudBool(json['hasMore']);
      final isSpaceUnbound = _cloudBool(json['spaceUnbound']);

      // R2-NS-01: 宽限期 GET /ops 200 带 spaceUnbound: true 时，若本页仍有待合入信封或还有后续分页，
      // 严禁提前向 _remoteUnbindController 发射信号（防止 Dart 微任务 FIFO 抢跑切 isPaired=false 吞掉最终 OpLog）。
      // 将返回 hasMore 置 true 让 CoupleSpaceStore.syncNow() 先完整合入本页并拉平后续分页，
      // 直到 envelopes.isEmpty && !rawHasMore（或下一页 Worker 自然返回 410 SPACE_UNBOUND）才发射解绑信号。
      final deferUnbindSignal =
          isSpaceUnbound && (envelopes.isNotEmpty || rawHasMore);
      if (isSpaceUnbound && !deferUnbindSignal) {
        final proof = _cloudTrimmedString(json['unbindProof']);
        if (proof.isNotEmpty) {
          final unboundBy = _cloudTrimmedString(json['unboundByMemberId']);
          final rawUnboundAt = _cloudFiniteInt(json['unboundAtMs']);
          final verified = await _verifyRemoteUnbindProof(
            spaceId: _config!.spaceId,
            unboundByMemberId: unboundBy,
            unboundAtMs: rawUnboundAt,
            unbindProof: proof,
          );
          if (verified && !_disposed) {
            _remoteUnbindController.add(
              RemoteUnbindSignal(
                spaceId: _config!.spaceId,
                initiatorMemberId: unboundBy,
                unboundAtMs: rawUnboundAt > 0 ? rawUnboundAt : _nowMsProvider(),
                viaOfflineTombstone: true,
                statusCode: RemoteUnbindSignal.httpStatusGone,
                sourceTransport: SyncTransportKind.cloud,
                reason: RemoteUnbindSignal.errorCodeSpaceUnbound,
                verifiedCryptographically: true,
              ),
            );
          }
        }
      }

      if (_connected) {
        _setState(SyncTransportConnectionState.connected);
      }
      return SyncPullResult(
        envelopes: List<SyncEnvelopeV1>.unmodifiable(envelopes),
        nextCursor: nextCursor,
        hasMore: rawHasMore || deferUnbindSignal,
        bytesSent: 64,
        bytesReceived: resp.bodyBytes.length,
      );
    } catch (e) {
      if (generation == _sessionGeneration) {
        _setState(SyncTransportConnectionState.error);
      }
      return SyncPullResult.failure(
        errorCode: 'network_error',
        errorMessage: _redactError(e.toString()),
      );
    }
  }

  /// 接口 6/7（PUT）：先请求 `/v1/spaces/{spaceId}/blobs/presign`，CAS 命中免传，否则直传 R2。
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
        errorMessage: '云端同步未配置后端地址，未发起任何公网请求',
      );
    }
    if (!_connected || _config == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }

    final generation = _sessionGeneration;
    final normalizedHash = blobHash.trim().toLowerCase();
    if (!LanAddressGuard.isValidBlobHash(normalizedHash)) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'invalid_blob_hash',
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

    final presignUri = CloudEndpointValidator.buildApiUri(
      _baseUri!,
      CloudApiRoutes.spaceBlobsPresignPath(_config!.spaceId),
    );
    final reqBody = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'operation': 'put',
          'sha256': normalizedHash,
          'contentLength': encryptedBytes.length,
          'contentType': 'application/octet-stream',
          'tier': tier.nativeWireTier,
        }),
      ),
    );

    try {
      final presignResp = await _sendAuthenticatedJson(
        method: 'POST',
        uri: presignUri,
        bodyBytes: reqBody,
        category: TrafficCategory.handshake,
      );
      if (presignResp == null) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'unauthorized',
        );
      }
      if (await _handlePossibleSpaceUnboundResponse(presignResp)) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      final presignJson = presignResp.tryDecodeJsonObject();
      if (presignResp.statusCode == 429) {
        _recordRateLimitBackoff(presignResp.headers);
      }
      if (_isDeviceRevokedResponse(presignResp.statusCode, presignJson)) {
        final errCode =
            _cloudNullableTrimmedString(presignJson?['error']) ??
            'DEVICE_REVOKED';
        final errMsg = _cloudNullableTrimmedString(presignJson?['message']);
        await _handleDeviceRevoked(
          spaceId: _config!.spaceId,
          errorCode: errCode,
          errorMessage: errMsg,
        );
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: errCode,
          errorMessage: errMsg,
        );
      }
      if (presignResp.statusCode != 200 || presignJson == null) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode:
              _cloudNullableTrimmedString(presignJson?['error']) ??
              'http_${presignResp.statusCode}',
          errorMessage: _cloudNullableTrimmedString(presignJson?['message']),
        );
      }

      // CAS 秒传命中：R2 已存在相同 sha256 密文块，0 字节免传！
      if (_cloudBool(presignJson['alreadyExists'])) {
        _recordKnownRemoteBlob(casKey);
        return SyncBlobTransferResult(
          ok: true,
          blobHash: normalizedHash,
          tier: tier,
          bytesTransferred: 0,
        );
      }

      final rawSignedUrl = _cloudNullableTrimmedString(presignJson['url']);
      final signedUri = _validatePresignedTransferUrl(rawSignedUrl);
      if (signedUri == null) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'invalid_presigned_url',
        );
      }

      final headers = <String, String>{
        'Content-Type': 'application/octet-stream',
        'Content-Length': '${encryptedBytes.length}',
      };
      final rawReqHeaders = presignJson['requiredHeaders'];
      if (rawReqHeaders is Map) {
        for (final entry in rawReqHeaders.entries) {
          final k = entry.key.toString().trim();
          final v = entry.value?.toString() ?? '';
          if (_isAllowedPresignedHeader(k, v)) {
            headers[k] = v;
          }
        }
      }

      final putResp = await _httpClient.send(
        method: 'PUT',
        uri: signedUri,
        headers: headers,
        bodyBytes: encryptedBytes,
      );
      if (_disposed || generation != _sessionGeneration) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'session_changed',
        );
      }
      _emitTraffic(
        direction: TrafficDirection.upload,
        category: tier.trafficCategory,
        bytes: encryptedBytes.length,
      );
      // BE-P2-05：R2 If-None-Match: * CAS 并发命中返回 412 Precondition Failed，视为幂等上传成功。
      final isPreconditionHit = putResp.statusCode == 412;
      if (!isPreconditionHit &&
          (putResp.statusCode < 200 || putResp.statusCode >= 300)) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'r2_put_${putResp.statusCode}',
        );
      }

      // 显式调用 POST /v1/spaces/{spaceId}/blobs/commit 转正 R2 配额（失败容错不回滚，由 Worker Alarm 兜底）。
      final presignMode = _cloudTrimmedString(presignJson['mode']);
      if (presignMode != 'worker_signed_relay') {
        await _commitUploadedBlob(
          spaceId: _config!.spaceId,
          sha256: normalizedHash,
          tier: tier,
        );
      }

      if (_disposed || generation != _sessionGeneration) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'session_changed',
        );
      }
      _recordKnownRemoteBlob(casKey);
      return SyncBlobTransferResult(
        ok: true,
        blobHash: normalizedHash,
        tier: tier,
        bytesTransferred: isPreconditionHit ? 0 : encryptedBytes.length,
      );
    } catch (e) {
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: 'network_error',
        errorMessage: _redactError(e.toString()),
      );
    }
  }

  Future<void> _commitUploadedBlob({
    required String spaceId,
    required String sha256,
    required SyncBlobTier tier,
  }) async {
    if (_disposed || _baseUri == null) return;
    final commitUri = CloudEndpointValidator.buildApiUri(
      _baseUri!,
      CloudApiRoutes.spaceBlobsCommitPath(spaceId),
    );
    final commitBody = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'sha256': sha256,
          'tier': tier.nativeWireTier,
        }),
      ),
    );
    try {
      await _sendAuthenticatedJson(
        method: 'POST',
        uri: commitUri,
        bodyBytes: commitBody,
        category: TrafficCategory.handshake,
      );
    } catch (_) {
      // 转正失败不回滚已成功上传的 R2 CAS 对象，由 Worker 5 分钟 Alarm 兜底对账
    }
  }

  /// 接口 6/7（GET）：先签发预签名下载 URL，再直拉 R2 密文块并强校验 SHA-256 闭合 CAS 防投毒。
  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) async {
    if (_disposed || !isConfigured) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'unconfigured',
        errorMessage: '云端同步未配置后端地址，未发起任何公网请求',
      );
    }
    if (!_connected || _config == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }

    final generation = _sessionGeneration;
    final normalizedHash = blobHash.trim().toLowerCase();
    if (!LanAddressGuard.isValidBlobHash(normalizedHash)) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'invalid_blob_hash',
      );
    }

    final presignUri = CloudEndpointValidator.buildApiUri(
      _baseUri!,
      CloudApiRoutes.spaceBlobsPresignPath(_config!.spaceId),
    );
    final reqBody = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'operation': 'get',
          'sha256': normalizedHash,
          'contentType': 'application/octet-stream',
          'tier': tier.nativeWireTier,
        }),
      ),
    );

    try {
      final presignResp = await _sendAuthenticatedJson(
        method: 'POST',
        uri: presignUri,
        bodyBytes: reqBody,
        category: TrafficCategory.handshake,
      );
      if (presignResp == null) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'unauthorized',
        );
      }
      if (await _handlePossibleSpaceUnboundResponse(presignResp)) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: '对方已解除双人绑定',
        );
      }
      final presignJson = presignResp.tryDecodeJsonObject();
      if (presignResp.statusCode == 429) {
        _recordRateLimitBackoff(presignResp.headers);
      }
      if (_isDeviceRevokedResponse(presignResp.statusCode, presignJson)) {
        final errCode =
            _cloudNullableTrimmedString(presignJson?['error']) ??
            'DEVICE_REVOKED';
        final errMsg = _cloudNullableTrimmedString(presignJson?['message']);
        await _handleDeviceRevoked(
          spaceId: _config!.spaceId,
          errorCode: errCode,
          errorMessage: errMsg,
        );
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: errCode,
          errorMessage: errMsg,
        );
      }
      if (presignResp.statusCode != 200 || presignJson == null) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode:
              _cloudNullableTrimmedString(presignJson?['error']) ??
              'http_${presignResp.statusCode}',
          errorMessage: _cloudNullableTrimmedString(presignJson?['message']),
        );
      }

      final rawSignedUrl = _cloudNullableTrimmedString(presignJson['url']);
      final signedUri = _validatePresignedTransferUrl(rawSignedUrl);
      if (signedUri == null) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'invalid_presigned_url',
        );
      }

      final getResp = await _httpClient.send(method: 'GET', uri: signedUri);
      if (_disposed || generation != _sessionGeneration) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'session_changed',
        );
      }
      if (getResp.statusCode != 200 || getResp.bodyBytes.isEmpty) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'r2_get_${getResp.statusCode}',
        );
      }

      final actualSha256 = SyncCryptoHelper.sha256BytesHex(getResp.bodyBytes);
      if (!SyncCryptoHelper.constantTimeEquals(
        utf8.encode(actualSha256),
        utf8.encode(normalizedHash),
      )) {
        return SyncBlobTransferResult.failure(
          blobHash: normalizedHash,
          tier: tier,
          errorCode: 'blob_hash_mismatch',
          errorMessage: '下载密文块 SHA-256 校验失败，已拦截疑似损坏或投毒数据',
        );
      }

      _recordKnownRemoteBlob('${tier.storageValue}:$normalizedHash');
      _emitTraffic(
        direction: TrafficDirection.download,
        category: tier.trafficCategory,
        bytes: getResp.bodyBytes.length,
      );
      return SyncBlobTransferResult(
        ok: true,
        blobHash: normalizedHash,
        tier: tier,
        bytesTransferred: getResp.bodyBytes.length,
        encryptedBytes: getResp.bodyBytes,
      );
    } catch (e) {
      return SyncBlobTransferResult.failure(
        blobHash: normalizedHash,
        tier: tier,
        errorCode: 'network_error',
        errorMessage: _redactError(e.toString()),
      );
    }
  }

  /// 接口 7/7：`GET /v1/spaces/{spaceId}/quota` 查询空间配额与同步状态。
  Future<CloudSpaceQuota?> fetchQuota() async {
    if (_disposed || !isConfigured || !_connected || _config == null) {
      return null;
    }
    final uri = CloudEndpointValidator.buildApiUri(
      _baseUri!,
      CloudApiRoutes.spaceQuotaPath(_config!.spaceId),
    );
    try {
      final resp = await _sendAuthenticatedJson(
        method: 'GET',
        uri: uri,
        category: TrafficCategory.handshake,
      );
      if (resp == null) return null;
      if (await _handlePossibleSpaceUnboundResponse(resp)) return null;
      final json = resp.tryDecodeJsonObject();
      if (_isDeviceRevokedResponse(resp.statusCode, json)) {
        await _handleDeviceRevoked(
          spaceId: _config!.spaceId,
          errorCode:
              _cloudNullableTrimmedString(json?['error']) ?? 'DEVICE_REVOKED',
          errorMessage: _cloudNullableTrimmedString(json?['message']),
        );
        return null;
      }
      if (resp.statusCode != 200) return null;
      if (json == null) return null;
      return CloudSpaceQuota.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  /// 接口 5/7：通过 WebSocket 实时房间发送严格经标准 AES-256-GCM 加密的同屏翻相册与指尖涟漪信令。
  ///
  /// 零明文与密钥驻留铁律：
  /// - 严禁将空间主密钥放入 Dart 内存，也严禁退回任何未审计自研流密码或明文发送；
  /// - 默认桥接原生 Keystore AES-256-GCM（`encryptEnvelope`），或由外部传入标准 AES-256-GCM 回调。
  @override
  Future<bool> sendCoViewSignal(CoViewState state) async {
    if (_disposed ||
        !isConfigured ||
        !_connected ||
        _config == null ||
        _wsConnection == null) {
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
    final candidateId = 'cv_${nowMs}_${seq}_$safeDevice';
    final signalId = candidateId.length <= 64
        ? candidateId
        : 'cv_${nowMs}_${seq}_${SyncCryptoHelper.sha256Hex(_config!.deviceId).substring(0, 12)}';
    final plaintextJson = jsonEncode(state.toJson());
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
            _cryptoChannel,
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

    final frameText = jsonEncode(<String, Object?>{
      'type': 'co_view_signal',
      'signalId': signalId,
      'sentAtMs': nowMs,
      'senderMemberId': encrypted.senderMemberId.isNotEmpty
          ? encrypted.senderMemberId
          : _config!.memberId,
      'senderDeviceId': encrypted.senderDeviceId.isNotEmpty
          ? encrypted.senderDeviceId
          : _config!.deviceId,
      'keyVersion': encrypted.keyVersion,
      'nonceB64': encrypted.nonceB64,
      'ciphertextB64': encrypted.ciphertextB64,
      'authTagB64': encrypted.authTagB64,
      if (encrypted.aadB64.isNotEmpty) 'aadB64': encrypted.aadB64,
      'ttlMs': 2400,
    });
    try {
      _wsConnection!.sendText(frameText);
      _emitTraffic(
        direction: TrafficDirection.upload,
        category: TrafficCategory.coViewSignal,
        bytes: utf8.encode(frameText).length,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 计算第 [attempt] 次 WebSocket 重连退避延迟（指数退避 + 0.8~1.2 随机 Jitter，受 [maxReconnectDelay] 上限约束）。
  Duration computeReconnectDelay(int attempt) {
    final exp = min(attempt, 10);
    final baseMs = baseReconnectDelay.inMilliseconds * (1 << exp);
    final capped = min(baseMs, maxReconnectDelay.inMilliseconds);
    final jitterFactor = 0.8 + _jitterRandom.nextDouble() * 0.4;
    final jittered = max(1, (capped * jitterFactor).round());
    return Duration(
      milliseconds: min(jittered, maxReconnectDelay.inMilliseconds),
    );
  }

  bool _isAuthHandshakeError(Object error) {
    if (_isDeviceRevokedHandshakeError(error)) return false;
    final text = error.toString().toLowerCase();
    return text.contains('401') ||
        text.contains('4401') ||
        text.contains('unauthorized') ||
        text.contains('token_expired');
  }

  bool _isSpaceUnboundHandshakeError(Object error) {
    final text = error.toString().toUpperCase();
    return text.contains('410') ||
        text.contains('4410') ||
        text.contains(RemoteUnbindSignal.errorCodeSpaceUnbound);
  }

  bool _isDeviceRevokedHandshakeError(Object error) {
    final text = error.toString().toLowerCase();
    return text.contains('403') ||
        text.contains('device_revoked') ||
        text.contains('token_reuse_detected');
  }

  Future<_WsOpenOutcome> _openWebSocket() async {
    if (_disposed ||
        _manualDisconnect ||
        _openingWs ||
        _baseUri == null ||
        _config == null) {
      return _WsOpenOutcome.transientFailure;
    }
    if (_accessToken == null || _accessToken!.isEmpty) {
      return _WsOpenOutcome.authExpired;
    }

    _openingWs = true;
    final gen = ++_wsGeneration;
    try {
      await _closeWebSocket(incrementGeneration: false);
      if (_disposed || _manualDisconnect || gen != _wsGeneration) {
        return _WsOpenOutcome.transientFailure;
      }

      final wsUri = CloudEndpointValidator.buildWebSocketUri(
        _baseUri!,
        CloudApiRoutes.spaceWsPath(_config!.spaceId),
      );
      final conn = await _wsConnector
          .connect(
            wsUri,
            headers: <String, String>{'Authorization': 'Bearer $_accessToken'},
            protocols: const <String>['withyou.v1'],
          )
          .timeout(_wsConnectTimeout);
      if (_disposed || _manualDisconnect || gen != _wsGeneration) {
        try {
          await conn.close(1000, 'superseded');
        } catch (_) {
          // 忽略关闭异常
        }
        return _WsOpenOutcome.transientFailure;
      }
      _wsConnection = conn;
      _reconnectAttempt = 0;
      _wsAuthRefreshedInCycle = false;

      if (_connected) {
        _updateDiagnostics(
          readiness: CloudReadinessState.authenticatedRealtime,
          backendReachable: true,
          authenticated: true,
          realtimeWebSocketLive: true,
          isNetworkError: false,
          isAuthError: false,
        );
        _setState(SyncTransportConnectionState.connected);
      }

      _wsMessageSub = conn.messages.listen(
        _handleWsMessage,
        onError: (_) {
          if (gen == _wsGeneration) _scheduleReconnect();
        },
        onDone: () {
          if (gen == _wsGeneration) _scheduleReconnect();
        },
      );
      unawaited(
        conn.done.then(
          (_) {
            if (gen == _wsGeneration) _scheduleReconnect();
          },
          onError: (_) {
            if (gen == _wsGeneration) _scheduleReconnect();
          },
        ),
      );
      return _WsOpenOutcome.connected;
    } catch (e) {
      if (_disposed || _manualDisconnect || gen != _wsGeneration) {
        return _WsOpenOutcome.transientFailure;
      }
      if (_isSpaceUnboundHandshakeError(e)) {
        _manualDisconnect = true;
        _connected = false;
        _cancelReconnectTimer();
        _updateDiagnostics(
          readiness: CloudReadinessState.spaceUnbound,
          backendReachable: true,
          authenticated: false,
          realtimeWebSocketLive: false,
          lastErrorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          lastErrorMessage: '对方已解除双人绑定',
          isNetworkError: false,
          isAuthError: false,
        );
        if (_config != null) {
          _remoteUnbindController.add(
            RemoteUnbindSignal(
              spaceId: _config!.spaceId,
              unboundAtMs: _nowMsProvider(),
              viaOfflineTombstone: true,
              statusCode: RemoteUnbindSignal.httpStatusGone,
              sourceTransport: SyncTransportKind.cloud,
              reason: RemoteUnbindSignal.errorCodeSpaceUnbound,
              verifiedCryptographically: false,
            ),
          );
        }
        _setState(SyncTransportConnectionState.disconnected);
        return _WsOpenOutcome.spaceUnbound;
      }
      if (_isDeviceRevokedHandshakeError(e)) {
        final spaceId = _config?.spaceId ?? '';
        await _handleDeviceRevoked(
          spaceId: spaceId,
          errorCode: 'DEVICE_REVOKED',
          errorMessage: _redactError(e.toString()),
        );
        return _WsOpenOutcome.deviceRevoked;
      }
      if (_isAuthHandshakeError(e)) {
        final spaceId = _config?.spaceId ?? '';
        if (!_wsAuthRefreshedInCycle &&
            _refreshToken != null &&
            _refreshToken!.isNotEmpty) {
          _wsAuthRefreshedInCycle = true;
          final refreshRes = await _refreshSessionDetailed();
          switch (refreshRes.outcome) {
            case _CloudRefreshOutcome.refreshed:
              if (!_disposed && !_manualDisconnect && gen == _wsGeneration) {
                _openingWs = false;
                return _openWebSocket();
              }
              return _WsOpenOutcome.transientFailure;
            case _CloudRefreshOutcome.deviceRevoked:
              return _WsOpenOutcome.deviceRevoked;
            case _CloudRefreshOutcome.spaceUnbound:
              return _WsOpenOutcome.spaceUnbound;
            case _CloudRefreshOutcome.sessionExpired:
              return _WsOpenOutcome.authExpired;
            case _CloudRefreshOutcome.noRefreshToken:
              await _handleSessionExpired(
                spaceId: spaceId,
                clearStoredCredentials: true,
                errorCode: 'TOKEN_EXPIRED',
                errorMessage: '实时连接鉴权已过期',
              );
              return _WsOpenOutcome.authExpired;
            case _CloudRefreshOutcome.rateLimited:
            case _CloudRefreshOutcome.networkOrServerError:
              _scheduleReconnect();
              return _WsOpenOutcome.transientFailure;
          }
        }
        await _handleSessionExpired(
          spaceId: spaceId,
          clearStoredCredentials:
              _refreshToken == null || _refreshToken!.isEmpty,
          errorCode: 'TOKEN_EXPIRED',
          errorMessage: _redactError(e.toString()),
        );
        return _WsOpenOutcome.authExpired;
      }
      _scheduleReconnect();
      return _WsOpenOutcome.transientFailure;
    } finally {
      _openingWs = false;
    }
  }

  Future<void> _handleWsRuntimeTokenExpired() async {
    if (_disposed || _manualDisconnect || _config == null) return;
    final spaceId = _config!.spaceId;
    if (_refreshToken == null || _refreshToken!.isEmpty) {
      await _handleSessionExpired(
        spaceId: spaceId,
        clearStoredCredentials: true,
        errorCode: 'TOKEN_EXPIRED',
        errorMessage: '云端实时令牌已过期',
      );
      return;
    }
    final refreshRes = await _refreshSessionDetailed();
    if (_disposed || _manualDisconnect) return;
    switch (refreshRes.outcome) {
      case _CloudRefreshOutcome.refreshed:
        await _openWebSocket();
      case _CloudRefreshOutcome.deviceRevoked:
      case _CloudRefreshOutcome.spaceUnbound:
      case _CloudRefreshOutcome.sessionExpired:
        return;
      case _CloudRefreshOutcome.noRefreshToken:
        await _handleSessionExpired(
          spaceId: spaceId,
          clearStoredCredentials: true,
          errorCode: 'TOKEN_EXPIRED',
          errorMessage: '云端实时令牌已过期',
        );
      case _CloudRefreshOutcome.rateLimited:
      case _CloudRefreshOutcome.networkOrServerError:
        _scheduleReconnect();
    }
  }

  void _handleWsMessage(String rawText) {
    if (_disposed || _config == null) return;
    try {
      final decoded = jsonDecode(rawText);
      if (decoded is! Map) return;
      final frame = <String, dynamic>{
        for (final entry in decoded.entries) entry.key.toString(): entry.value,
      };

      final type = _cloudTrimmedString(frame['type']);
      switch (type) {
        case 'pong':
          _lastWsPongAtMs = _nowMsProvider();
        case 'op_ack':
          return;
        case 'pairing_joined':
          final devId =
              _cloudNullableTrimmedString(frame['guestDeviceId']) ??
              _cloudTrimmedString(frame['deviceId']);
          final memId =
              _cloudNullableTrimmedString(frame['guestMemberId']) ??
              _cloudTrimmedString(frame['memberId'], fallback: 'partner');
          if (LanAddressGuard.isSafeIdentity(devId)) {
            _onlinePeers[devId] = SyncPeerPresence(
              deviceId: devId,
              memberId: memId,
              deviceName:
                  _cloudNullableTrimmedString(frame['guestDeviceName']) ??
                  _cloudTrimmedString(frame['deviceName'], fallback: devId),
              discoveredAtMs: _cloudFiniteInt(
                frame['serverTimeMs'],
                fallback: _nowMsProvider(),
              ),
              isOnline: true,
            );
            _peersController.add(
              List<SyncPeerPresence>.unmodifiable(_onlinePeers.values),
            );
          }
        case 'device_registered':
          final frameSpaceId = _cloudNullableTrimmedString(frame['spaceId']);
          if (frameSpaceId != null && frameSpaceId != _config!.spaceId) return;
          final devId = _cloudTrimmedString(frame['deviceId']);
          final memId = _cloudTrimmedString(
            frame['memberId'],
            fallback: 'partner',
          );
          if (LanAddressGuard.isSafeIdentity(devId) &&
              devId != _config!.deviceId) {
            final rawName = _cloudNullableTrimmedString(frame['deviceName']);
            final formFactor = _cloudNullableTrimmedString(frame['formFactor']);
            final displayName =
                rawName ??
                (formFactor != null && formFactor.isNotEmpty
                    ? '$devId ($formFactor)'
                    : devId);
            _onlinePeers[devId] = SyncPeerPresence(
              deviceId: devId,
              memberId: memId,
              deviceName: displayName,
              discoveredAtMs: _cloudFiniteInt(
                frame['serverTimeMs'],
                fallback: _nowMsProvider(),
              ),
              isOnline: true,
            );
            _peersController.add(
              List<SyncPeerPresence>.unmodifiable(_onlinePeers.values),
            );
          }
        case 'device_revoked':
          final frameSpaceId = _cloudNullableTrimmedString(frame['spaceId']);
          if (frameSpaceId != null && frameSpaceId != _config!.spaceId) return;
          final revokedDevId =
              _cloudNullableTrimmedString(frame['revokedDeviceId']) ??
              _cloudTrimmedString(frame['deviceId']);
          if (revokedDevId == _config!.deviceId) {
            unawaited(
              _handleDeviceRevoked(
                spaceId: _config!.spaceId,
                errorCode: 'DEVICE_REVOKED',
                errorMessage: _cloudNullableTrimmedString(frame['message']),
              ),
            );
          } else if (revokedDevId.isNotEmpty &&
              _onlinePeers.remove(revokedDevId) != null) {
            _peersController.add(
              List<SyncPeerPresence>.unmodifiable(_onlinePeers.values),
            );
          }
        case 'error':
          final errCode =
              (_cloudNullableTrimmedString(frame['error']) ??
                      _cloudNullableTrimmedString(frame['code']) ??
                      '')
                  .toUpperCase();
          final statusCode = _cloudFiniteInt(frame['statusCode']);
          if (errCode == RemoteUnbindSignal.errorCodeSpaceUnbound ||
              statusCode == RemoteUnbindSignal.httpStatusGone ||
              statusCode == 4410) {
            final frameSpaceId =
                _cloudNullableTrimmedString(frame['spaceId']) ??
                _config!.spaceId;
            if (frameSpaceId != _config!.spaceId) return;
            _manualDisconnect = true;
            _connected = false;
            _cancelReconnectTimer();
            unawaited(_closeWebSocket());
            _updateDiagnostics(
              readiness: CloudReadinessState.spaceUnbound,
              backendReachable: true,
              authenticated: false,
              realtimeWebSocketLive: false,
              lastErrorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
              lastErrorMessage: '对方已解除双人绑定',
              isNetworkError: false,
              isAuthError: false,
            );
            _setState(SyncTransportConnectionState.disconnected);
            unawaited(
              _emitVerifiedOrUnverifiedRemoteUnbind(
                spaceId: frameSpaceId,
                unboundByMemberId: _cloudTrimmedString(
                  frame['unboundByMemberId'],
                ),
                rawUnboundAtMs: _cloudFiniteInt(frame['unboundAtMs']),
                unbindProof: _cloudTrimmedString(frame['unbindProof']),
                viaOfflineTombstone: false,
              ),
            );
          } else if (_isRevocationErrorCode(errCode) || statusCode == 403) {
            unawaited(
              _handleDeviceRevoked(
                spaceId: _config!.spaceId,
                errorCode: errCode.isNotEmpty ? errCode : 'DEVICE_REVOKED',
                errorMessage: _cloudNullableTrimmedString(frame['message']),
              ),
            );
          } else if (errCode == 'TOKEN_EXPIRED' ||
              errCode == 'UNAUTHORIZED' ||
              statusCode == 401 ||
              statusCode == 4401) {
            unawaited(_handleWsRuntimeTokenExpired());
          }
        case 'op_broadcast':
          final items = frame['items'];
          if (items is List) {
            for (final item in items) {
              if (item is! Map) continue;
              try {
                final cursorStr = item['serverCursor']?.toString();
                final rawEnv = item['envelope'];
                if (rawEnv is! Map) continue;
                final parsed = _fromCloudEnvelopeJson(
                  <String, dynamic>{
                    for (final entry in rawEnv.entries)
                      entry.key.toString(): entry.value,
                  },
                  spaceId: _config!.spaceId,
                  serverCursor: cursorStr,
                );
                if (parsed != null && LanAddressGuard.isSafeEnvelope(parsed)) {
                  _emitTraffic(
                    direction: TrafficDirection.download,
                    category: TrafficCategory.opLog,
                    bytes: parsed.estimatedWireBytes,
                  );
                  _inboundEnvelopeController.add(parsed);
                }
              } catch (_) {
                // 单条坏信封隔离忽略
              }
            }
          }
        case 'co_view_signal':
          final envelope = EncryptedCoViewEnvelope.tryFromJson(frame);
          if (envelope == null) return;
          final frameSentAtMs = _cloudFiniteInt(frame['sentAtMs']);
          final effectiveSentAtMs = frameSentAtMs > 0
              ? frameSentAtMs
              : _cloudFiniteInt(frame['serverTimeMs']);
          unawaited(
            _decryptAndEmitCoViewSignal(
              envelope: envelope,
              wireBytes: utf8.encode(rawText).length,
              signalId: _cloudNullableTrimmedString(frame['signalId']),
              sentAtMs: effectiveSentAtMs,
              ttlMs: _cloudFiniteInt(frame['ttlMs']),
            ),
          );
        case 'space_unbound':
          final frameSpaceId =
              _cloudNullableTrimmedString(frame['spaceId']) ?? _config!.spaceId;
          if (frameSpaceId != _config!.spaceId) return;
          _manualDisconnect = true;
          _connected = false;
          _cancelReconnectTimer();
          unawaited(_closeWebSocket());
          _updateDiagnostics(
            readiness: CloudReadinessState.spaceUnbound,
            backendReachable: true,
            authenticated: false,
            realtimeWebSocketLive: false,
            lastErrorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
            lastErrorMessage: '对方已解除双人绑定',
            isNetworkError: false,
            isAuthError: false,
          );
          _setState(SyncTransportConnectionState.disconnected);
          unawaited(
            _emitVerifiedOrUnverifiedRemoteUnbind(
              spaceId: frameSpaceId,
              unboundByMemberId: _cloudTrimmedString(
                frame['unboundByMemberId'],
              ),
              rawUnboundAtMs: _cloudFiniteInt(frame['unboundAtMs']),
              unbindProof: _cloudTrimmedString(frame['unbindProof']),
              viaOfflineTombstone: false,
            ),
          );
        case 'presence':
          final event = _cloudTrimmedString(frame['event']);
          final devId = _cloudTrimmedString(frame['deviceId']);
          final memId = _cloudTrimmedString(
            frame['memberId'],
            fallback: 'partner',
          );
          if (!LanAddressGuard.isSafeIdentity(devId)) return;
          if (event == 'disconnected') {
            _onlinePeers.remove(devId);
          } else {
            _onlinePeers[devId] = SyncPeerPresence(
              deviceId: devId,
              memberId: memId,
              deviceName: devId,
              discoveredAtMs: _nowMsProvider(),
              isOnline: true,
            );
          }
          _peersController.add(
            List<SyncPeerPresence>.unmodifiable(_onlinePeers.values),
          );
      }
    } catch (_) {
      // 全程捕获 WS 畸形载荷，绝不抛未捕获异步异常
    }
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
    final cleanSignalId = authenticatedEnvelopeId.trim();
    if (cleanFingerprint.isEmpty) {
      return false;
    }
    if (requirePositiveSentAtMs &&
        (cleanSignalId.isEmpty || authenticatedSentAtMs <= 0)) {
      return false;
    }
    final cipherReplayKey = 'c:$cleanFingerprint';
    if (_seenCoViewSignalIds.contains(cipherReplayKey) ||
        (cleanSignalId.isNotEmpty &&
            _seenCoViewSignalIds.contains('id:$cleanSignalId'))) {
      return false;
    }
    final effectiveSender = state.effectiveSenderDeviceId;
    final leaderKey = '$effectiveSender|${state.sessionId}';
    final lastTs = _lastCoViewUpdatedAtByLeader[leaderKey];
    if (lastTs != null && state.updatedAtMs < lastTs) {
      return false;
    }
    if (authenticatedSentAtMs > 0) {
      final nowMs = _nowMsProvider();
      final safeTtl = (ttlMs != null && ttlMs > 0) ? ttlMs : 60000;
      final maxWindowMs = max(safeTtl * 5, 60000);
      final observedOffsetMs = nowMs - authenticatedSentAtMs;
      final baselineOffsetMs = _coViewClockOffsetBySender[effectiveSender];
      if (baselineOffsetMs == null) {
        if (observedOffsetMs.abs() > 24 * 60 * 60 * 1000) {
          return false;
        }
        _coViewClockOffsetBySender[effectiveSender] = observedOffsetMs;
      } else {
        final relativeAgeMs = observedOffsetMs - baselineOffsetMs;
        if (relativeAgeMs > maxWindowMs) {
          return false;
        }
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
        _coViewClockOffsetBySender.remove(
          _coViewClockOffsetBySender.keys.first,
        );
      }
    }
    _seenCoViewSignalIds.add(cipherReplayKey);
    if (cleanSignalId.isNotEmpty) {
      _seenCoViewSignalIds.add('id:$cleanSignalId');
    }
    while (_seenCoViewSignalIds.length > _maxSeenCoViewSignals) {
      _seenCoViewSignalIds.remove(_seenCoViewSignalIds.first);
    }
    _lastCoViewUpdatedAtByLeader.remove(leaderKey);
    _lastCoViewUpdatedAtByLeader[leaderKey] = state.updatedAtMs;
    while (_lastCoViewUpdatedAtByLeader.length > _maxCoViewLeaders) {
      _lastCoViewUpdatedAtByLeader.remove(
        _lastCoViewUpdatedAtByLeader.keys.first,
      );
    }
    return true;
  }

  Future<void> _decryptAndEmitCoViewSignal({
    required EncryptedCoViewEnvelope envelope,
    required int wireBytes,
    String? signalId,
    int? sentAtMs,
    int? ttlMs,
  }) async {
    if (_disposed || _config == null || !envelope.isValidAesGcm) return;
    final resolvedEnvelopeId = envelope.envelopeId.trim().isNotEmpty
        ? envelope.envelopeId.trim()
        : (signalId?.trim() ?? '');
    final resolvedSentAtMs = envelope.sentAtMs > 0
        ? envelope.sentAtMs
        : (sentAtMs ?? 0);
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
            _cryptoChannel,
            spaceId: _config!.spaceId,
            envelope: effectiveEnvelope,
          );
    if (_disposed || plainJson == null || plainJson.isEmpty) return;
    try {
      final decoded = await SyncWorkerIsolate.instance.decodeJson(plainJson);
      if (decoded is! Map) return;
      final state = CoViewState.fromJson(<String, dynamic>{
        for (final entry in decoded.entries) entry.key.toString(): entry.value,
      });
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
      final authSenderDev = effectiveEnvelope.senderDeviceId.trim();
      final authSenderMem = effectiveEnvelope.senderMemberId.trim();
      var safeState = sanitizedDanmaku.length == state.activeDanmaku.length
          ? state
          : state.copyWith(activeDanmaku: sanitizedDanmaku);
      if (authSenderDev.isNotEmpty &&
          safeState.signalSenderDeviceId?.trim() != authSenderDev) {
        safeState = safeState.copyWith(signalSenderDeviceId: authSenderDev);
      }
      // R1-S-05 / R1-S-10：防重放严格绑定经过 AEAD 验签的密文指纹 + envelopeId 与认证时间戳
      // （原生通道强验 sentAtMs > 0 与 AAD 绑定；密文指纹确保篡改外层 signalId/sentAtMs 亦绝无法重放）。
      final cipherFingerprint = SyncCryptoHelper.sha256Hex(
        '$authSenderDev|${effectiveEnvelope.nonceB64}|${effectiveEnvelope.authTagB64}|${effectiveEnvelope.ciphertextB64}',
      );
      if (!_recordAndCheckCoViewReplay(
        authenticatedEnvelopeId: effectiveEnvelope.envelopeId,
        authenticatedCipherFingerprint: cipherFingerprint,
        authenticatedSentAtMs: effectiveEnvelope.sentAtMs,
        requirePositiveSentAtMs: coViewDecryptor == null,
        ttlMs: ttlMs,
        state: safeState,
      )) {
        return;
      }
      _emitTraffic(
        direction: TrafficDirection.download,
        category: TrafficCategory.coViewSignal,
        bytes: wireBytes,
      );
      _inboundCoViewController.add(safeState);
      _authenticatedCoViewController.add(
        AuthenticatedCoViewSignal(
          state: safeState,
          authenticatedSenderMemberId: authSenderMem,
          authenticatedSenderDeviceId: authSenderDev,
          envelopeId: effectiveEnvelope.envelopeId,
          sentAtMs: effectiveEnvelope.sentAtMs > 0
              ? effectiveEnvelope.sentAtMs
              : safeState.updatedAtMs,
        ),
      );
    } catch (_) {
      // 密文验签或结构异常静默丢弃
    }
  }

  void _scheduleReconnect() {
    if (_disposed ||
        _manualDisconnect ||
        !_connected ||
        !enableRealtimeWebSocket) {
      return;
    }
    if (_reconnectTimer != null) return;

    _wsMessageSub?.cancel();
    _wsMessageSub = null;
    _wsConnection = null;

    if (_diagnostics.readiness == CloudReadinessState.authenticatedRealtime) {
      _updateDiagnostics(
        readiness: CloudReadinessState.authenticatedHttpOnly,
        backendReachable: true,
        authenticated: true,
        realtimeWebSocketLive: false,
        lastErrorCode: 'ws_disconnected',
        lastErrorMessage: '实时通道已断开，正在重连（仍可普通同步）',
        isNetworkError: true,
        isAuthError: false,
      );
    }

    if (_reconnectAttempt >= maxReconnectAttempts) {
      _updateDiagnostics(
        readiness: CloudReadinessState.authenticatedHttpOnly,
        backendReachable: true,
        authenticated: true,
        realtimeWebSocketLive: false,
        lastErrorCode: 'ws_reconnect_exhausted',
        lastErrorMessage: '实时通道多次重连未恢复，当前仅普通同步可用',
        isNetworkError: true,
        isAuthError: false,
      );
      _setState(SyncTransportConnectionState.error);
      return;
    }

    final delay = computeReconnectDelay(_reconnectAttempt);
    _reconnectAttempt += 1;
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      if (_disposed || _manualDisconnect || !_connected) return;
      unawaited(_openWebSocket());
    });
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  Future<void> _closeWebSocket({bool incrementGeneration = true}) async {
    if (incrementGeneration) {
      _wsGeneration += 1;
    }
    final sub = _wsMessageSub;
    final conn = _wsConnection;
    _wsMessageSub = null;
    _wsConnection = null;
    await sub?.cancel();
    if (conn != null) {
      try {
        await conn.close(1000, 'client_disconnect');
      } catch (_) {
        // 忽略关闭异常
      }
    }
  }

  Future<CloudHttpResponse?> _sendAuthenticatedJson({
    required String method,
    required Uri uri,
    Uint8List? bodyBytes,
    required TrafficCategory category,
  }) async {
    final generation = _sessionGeneration;
    if (_accessToken == null || _accessToken!.isEmpty) {
      final refreshed = await refreshSession();
      if (_disposed || generation != _sessionGeneration || refreshed == null) {
        return null;
      }
    }

    Future<CloudHttpResponse> exec() async {
      final resp = await _httpClient.send(
        method: method,
        uri: uri,
        headers: <String, String>{
          'Authorization': 'Bearer $_accessToken',
          'Accept': 'application/json',
          if (bodyBytes != null) 'Content-Type': 'application/json',
        },
        bodyBytes: bodyBytes,
      );
      _emitTraffic(
        direction: TrafficDirection.upload,
        category: category,
        bytes: bodyBytes?.length ?? 64,
      );
      _emitTraffic(
        direction: TrafficDirection.download,
        category: category,
        bytes: resp.bodyBytes.length,
      );
      return resp;
    }

    final first = await exec();
    if (_disposed || generation != _sessionGeneration) return null;
    if (first.statusCode == 401 && _refreshToken != null) {
      final firstJson = first.tryDecodeJsonObject();
      if (_isRevocationErrorCode(
        _cloudNullableTrimmedString(firstJson?['error']),
      )) {
        return first;
      }
      final rotated = await refreshSession();
      if (_disposed || generation != _sessionGeneration) return null;
      if (rotated != null) {
        final retry = await exec();
        return _disposed || generation != _sessionGeneration ? null : retry;
      }
    }
    return first;
  }

  Uri? _validatePresignedTransferUrl(String? rawUrl) {
    if (rawUrl == null || rawUrl.isEmpty) return null;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || uri.scheme.toLowerCase() != 'https') return null;
    if (uri.userInfo.isNotEmpty) return null;
    // 复用 WebDavPathSpec 严格校验主机防 SSRF，允许 presign 附带合法 SigV4/HMAC query 参数
    final hostOnlyUri = Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    );
    final hostCheck = WebDavPathSpec.validateHttpsEndpoint(
      hostOnlyUri.toString(),
      allowPrivateLanHttps: false,
    );
    return hostCheck == null ? null : uri;
  }

  Map<String, Object?> _toCloudEnvelopeJson(SyncEnvelopeV1 env) {
    // BE-P2-05：严禁改写短 envelopeId 以免破坏原生 v2 AAD 绑定，仅在为空时兜底生成。
    final trimmedId = env.envelopeId.trim();
    final opId = trimmedId.isNotEmpty
        ? trimmedId
        : 'op_${env.sentAtMs}_${SyncCryptoHelper.randomHex(6)}';
    final hlc =
        '${env.sentAtMs.toString().padLeft(15, '0')}:000000:${env.senderDeviceId}';
    return <String, Object?>{
      'protocolVersion': env.protocolVersion,
      'opId': opId,
      'hlc': hlc,
      'senderMemberId': env.senderMemberId,
      'senderDeviceId': env.senderDeviceId,
      'keyVersion': env.keyVersion,
      'nonceB64': env.nonceB64,
      'ciphertextB64': env.ciphertextB64,
      if (env.aadB64.isNotEmpty) 'aadB64': env.aadB64,
      if (env.authTagB64.isNotEmpty) 'authTagB64': env.authTagB64,
      if (env.sentAtMs > 0) 'sentAtMs': env.sentAtMs,
      'opCount': env.opCount,
      if (env.contentDigest.isNotEmpty) 'contentDigest': env.contentDigest,
    };
  }

  SyncEnvelopeV1? _fromCloudEnvelopeJson(
    Map<String, dynamic> json, {
    required String spaceId,
    String? serverCursor,
  }) {
    final opId =
        _cloudNullableTrimmedString(json['opId']) ??
        _cloudNullableTrimmedString(json['envelopeId']) ??
        '';
    final nonceB64 = _cloudTrimmedString(json['nonceB64']);
    final ciphertextB64 = _cloudTrimmedString(json['ciphertextB64']);
    if (opId.isEmpty || nonceB64.isEmpty || ciphertextB64.isEmpty) return null;

    return SyncEnvelopeV1(
      protocolVersion: _cloudFiniteInt(
        json['protocolVersion'],
        fallback: kCoupleSyncProtocolVersion,
      ),
      envelopeId: opId,
      spaceId: spaceId,
      senderMemberId: _cloudTrimmedString(json['senderMemberId']),
      senderDeviceId: _cloudTrimmedString(json['senderDeviceId']),
      keyVersion: _cloudFiniteInt(json['keyVersion'], fallback: 1),
      cursor: serverCursor,
      sentAtMs: _cloudFiniteInt(json['sentAtMs'], fallback: _nowMsProvider()),
      nonceB64: nonceB64,
      ciphertextB64: ciphertextB64,
      aadB64: _cloudTrimmedString(json['aadB64']),
      authTagB64: _cloudTrimmedString(json['authTagB64']),
      opCount: _cloudFiniteInt(json['opCount']),
      contentDigest: _cloudTrimmedString(json['contentDigest']),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    await disconnect();
    _knownRemoteBlobs.clear();
    _seenCoViewSignalIds.clear();
    _lastCoViewUpdatedAtByLeader.clear();
    _coViewClockOffsetBySender.clear();
    _disposed = true;
    if (_ownsHttpClient) {
      await _httpClient.close();
    }
    await _stateController.close();
    await _diagnosticsController.close();
    await _inboundEnvelopeController.close();
    await _inboundCoViewController.close();
    await _authenticatedCoViewController.close();
    await _trafficController.close();
    await _peersController.close();
    await _remoteUnbindController.close();
  }

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;
}
