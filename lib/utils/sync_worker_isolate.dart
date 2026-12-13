import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// V12.0 M2 (`P-01`) 常驻后台同步编解码 Isolate：
/// - 维护单实例长驻后台 Isolate，将大体积 JSON 序列化/反序列化、Base64URL 载荷编解码迁出 UI 主线程，
///   消除每次 `Isolate.run` 的频繁派生与销毁抖动；
/// - 60 秒无任务自动休眠回收，新请求到来时透明懒启动；
/// - 在 `testWidgets` 的 FakeAsync Zone 或 Web 环境下自动退化为同步执行，避免测试挂死；
/// - 若对象包含不可跨 Isolate 发送的引用或通道异常退出，自动无损回退到主线程同步编解码并重建 Worker。
class SyncWorkerIsolate {
  SyncWorkerIsolate._();

  static final SyncWorkerIsolate instance = SyncWorkerIsolate._();

  static const int defaultDecodeByteThreshold = 4096;
  static const int defaultEncodeComplexityThreshold = 24;
  static const Duration defaultIdleRecycleDuration = Duration(seconds: 60);
  static const Duration defaultRequestTimeout = Duration(seconds: 15);

  static final bool _isFlutterTestEnvironment = _detectFlutterTestEnvironment();

  static bool _detectFlutterTestEnvironment() {
    if (kIsWeb) return false;
    try {
      return Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }

  /// 当前上下文是否允许安全使用后台 Isolate（非 Web 且非 `FakeAsync` 定时器环境）。
  static bool canUseBackgroundIsolate() {
    if (kIsWeb) return false;
    if (!_isFlutterTestEnvironment) return true;
    final probe = Timer(Duration.zero, () {});
    final isFakeTimer = probe.runtimeType.toString().contains('Fake');
    probe.cancel();
    return !isFakeTimer;
  }

  /// 估算 JSON 载荷规模，避免对极小配置做无谓跨线程通信。
  static int estimatePayloadComplexity(Object? value) {
    if (value is Map) {
      var score = value.length;
      for (final entry in value.values) {
        if (entry is List) {
          score += entry.length;
        } else if (entry is Map) {
          score += entry.length;
        }
      }
      return score;
    }
    if (value is List) {
      return value.length;
    }
    return 1;
  }

  Isolate? _workerIsolate;
  ReceivePort? _receivePort;
  ReceivePort? _exitPort;
  ReceivePort? _errorPort;
  StreamSubscription<dynamic>? _receiveSub;
  StreamSubscription<dynamic>? _exitSub;
  StreamSubscription<dynamic>? _errorSub;
  SendPort? _workerSendPort;
  Future<SendPort?>? _spawnFuture;
  Timer? _idleTimer;
  int _workerGeneration = 0;
  int _nextRequestId = 0;
  int _spawnCount = 0;
  int _backgroundHandledCount = 0;
  final Map<int, ({Completer<Object?> completer, int generation})>
  _pendingRequests = <int, ({Completer<Object?> completer, int generation})>{};

  @visibleForTesting
  Duration? debugRequestTimeoutOverride;

  @visibleForTesting
  Duration? debugIdleRecycleDurationOverride;

  @visibleForTesting
  void Function(SendPort)? debugWorkerEntryOverride;

  /// 供测试观测实际拉起常驻 Isolate 的次数（验证多次请求复用同一常驻 Worker）。
  @visibleForTesting
  int get debugSpawnCount => _spawnCount;

  /// 供测试观测实际走后台 Isolate 处理完成的请求次数。
  @visibleForTesting
  int get debugBackgroundHandledCount => _backgroundHandledCount;

  @visibleForTesting
  int get debugPendingRequestCount => _pendingRequests.length;

  @visibleForTesting
  int get debugWorkerGeneration => _workerGeneration;

  /// 模拟握手后 Worker 意外被强杀（不经过正常 `_teardownWorker`），验证退出/错误端口清理在途请求。
  @visibleForTesting
  Future<void> debugKillActiveWorkerWithoutTeardown() async {
    _workerIsolate?.kill(priority: Isolate.immediate);
  }

  /// 当前常驻 Worker 是否处于活跃态。
  bool get isWorkerActive => _workerSendPort != null && _workerIsolate != null;

  /// 在后台常驻 Isolate 编码 JSON 载荷；低于阈值或测试 FakeAsync 环境同步执行。
  Future<String> encodeJson(
    Object? payload, {
    int? complexityHint,
    int complexityThreshold = defaultEncodeComplexityThreshold,
    bool forceBackground = false,
  }) async {
    final effectiveComplexity =
        complexityHint ?? estimatePayloadComplexity(payload);
    final shouldOffload =
        canUseBackgroundIsolate() &&
        (forceBackground || effectiveComplexity >= complexityThreshold);
    if (!shouldOffload) {
      return jsonEncode(payload);
    }
    final result = await _dispatchOrFallback(
      op: 'encodeJson',
      payload: payload,
      fallback: () => jsonEncode(payload),
    );
    return result is String ? result : jsonEncode(payload);
  }

  /// 在后台常驻 Isolate 解码 JSON 字符串；低于阈值或测试 FakeAsync 环境同步执行。
  Future<Object?> decodeJson(
    String raw, {
    int byteThreshold = defaultDecodeByteThreshold,
    bool forceBackground = false,
  }) async {
    final shouldOffload =
        canUseBackgroundIsolate() &&
        (forceBackground || raw.length >= byteThreshold);
    if (!shouldOffload) {
      return jsonDecode(raw);
    }
    return _dispatchOrFallback(
      op: 'decodeJson',
      payload: raw,
      fallback: () => jsonDecode(raw),
    );
  }

  /// 在后台常驻 Isolate 编码 `base64Url(utf8(jsonEncode(payload)))`。
  Future<String> encodeBase64UrlJson(
    Object? payload, {
    int? complexityHint,
    int complexityThreshold = defaultEncodeComplexityThreshold,
    bool forceBackground = false,
  }) async {
    final effectiveComplexity =
        complexityHint ?? estimatePayloadComplexity(payload);
    final shouldOffload =
        canUseBackgroundIsolate() &&
        (forceBackground || effectiveComplexity >= complexityThreshold);
    if (!shouldOffload) {
      return base64UrlEncode(utf8.encode(jsonEncode(payload)));
    }
    final result = await _dispatchOrFallback(
      op: 'encodeBase64UrlJson',
      payload: payload,
      fallback: () => base64UrlEncode(utf8.encode(jsonEncode(payload))),
    );
    return result is String
        ? result
        : base64UrlEncode(utf8.encode(jsonEncode(payload)));
  }

  /// 在后台常驻 Isolate 解码 `base64Url` 包装的 JSON 字符串。
  Future<Object?> decodeBase64UrlJson(
    String encoded, {
    int byteThreshold = 2048,
    bool forceBackground = false,
  }) async {
    final shouldOffload =
        canUseBackgroundIsolate() &&
        (forceBackground || encoded.length >= byteThreshold);
    if (!shouldOffload) {
      return jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(encoded.trim()))),
      );
    }
    return _dispatchOrFallback(
      op: 'decodeBase64UrlJson',
      payload: encoded,
      fallback: () => jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(encoded.trim()))),
      ),
    );
  }

  Future<Object?> _dispatchOrFallback({
    required String op,
    required Object? payload,
    required Object? Function() fallback,
  }) async {
    try {
      final sendPort = await _ensureWorkerSendPort();
      if (sendPort == null) {
        return fallback();
      }
      final int gen = _workerGeneration;
      final int reqId = ++_nextRequestId;
      final completer = Completer<Object?>();
      _pendingRequests[reqId] = (completer: completer, generation: gen);
      _touchIdleTimer();
      try {
        sendPort.send(<Object?>[reqId, op, payload]);
      } catch (_) {
        _pendingRequests.remove(reqId);
        return fallback();
      }
      final Duration timeout =
          debugRequestTimeoutOverride ?? defaultRequestTimeout;
      final response = await completer.future.timeout(
        timeout,
        onTimeout: () {
          _pendingRequests.remove(reqId);
          _teardownWorker(
            expectedGeneration: gen,
            reason: 'SyncWorkerIsolate request timeout',
          );
          throw TimeoutException('SyncWorkerIsolate request timeout', timeout);
        },
      );
      _backgroundHandledCount++;
      _touchIdleTimer();
      return response;
    } catch (_) {
      return fallback();
    }
  }

  Future<SendPort?> _ensureWorkerSendPort() async {
    final existing = _workerSendPort;
    if (existing != null && _workerIsolate != null) {
      return existing;
    }
    final inFlight = _spawnFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final completer = Completer<SendPort?>();
    final future = completer.future;
    _spawnFuture = future;
    final int gen = ++_workerGeneration;
    Isolate? spawnedIsolate;
    ReceivePort? receivePort;
    ReceivePort? exitPort;
    ReceivePort? errorPort;
    try {
      receivePort = ReceivePort();
      exitPort = ReceivePort();
      errorPort = ReceivePort();
      _receivePort = receivePort;
      _exitPort = exitPort;
      _errorPort = errorPort;
      final handshake = Completer<SendPort>();

      _receiveSub = receivePort.listen(
        (Object? message) {
          if (gen != _workerGeneration) return;
          if (message is SendPort) {
            if (!handshake.isCompleted) {
              handshake.complete(message);
            }
            return;
          }
          if (message is List && message.length == 3) {
            final reqId = message[0];
            final ok = message[1];
            final data = message[2];
            if (reqId is int) {
              final entry = _pendingRequests[reqId];
              if (entry == null || entry.generation != gen) {
                return;
              }
              _pendingRequests.remove(reqId);
              if (!entry.completer.isCompleted) {
                if (ok == true) {
                  entry.completer.complete(data);
                } else {
                  entry.completer.completeError(
                    StateError(data?.toString() ?? 'SyncWorkerIsolate error'),
                  );
                }
              }
            }
          }
        },
        onDone: () {
          if (gen != _workerGeneration) return;
          _teardownWorker(
            expectedGeneration: gen,
            reason: 'SyncWorkerIsolate receive port closed',
          );
        },
      );

      _exitSub = exitPort.listen((Object? _) {
        if (gen != _workerGeneration) return;
        if (!handshake.isCompleted) {
          handshake.completeError(
            StateError('SyncWorkerIsolate exited before handshake'),
          );
        }
        _teardownWorker(
          expectedGeneration: gen,
          reason: 'SyncWorkerIsolate exited unexpectedly',
        );
      });

      _errorSub = errorPort.listen((Object? err) {
        if (gen != _workerGeneration) return;
        if (!handshake.isCompleted) {
          handshake.completeError(
            StateError('SyncWorkerIsolate error before handshake: $err'),
          );
        }
        _teardownWorker(
          expectedGeneration: gen,
          reason: 'SyncWorkerIsolate uncaught error: $err',
        );
      });

      spawnedIsolate = await Isolate.spawn<SendPort>(
        debugWorkerEntryOverride ?? _syncWorkerEntry,
        receivePort.sendPort,
        onExit: exitPort.sendPort,
        onError: errorPort.sendPort,
        errorsAreFatal: true,
        debugName: 'WithYouSyncWorker',
      );
      if (gen != _workerGeneration) {
        try {
          spawnedIsolate.kill(priority: Isolate.immediate);
        } catch (_) {}
        if (!completer.isCompleted) {
          completer.complete(null);
        }
        return null;
      }
      _workerIsolate = spawnedIsolate;
      _spawnCount++;
      final workerPort = await handshake.future.timeout(
        const Duration(seconds: 5),
      );
      if (gen != _workerGeneration) {
        try {
          spawnedIsolate.kill(priority: Isolate.immediate);
        } catch (_) {}
        if (!completer.isCompleted) {
          completer.complete(null);
        }
        return null;
      }
      _workerSendPort = workerPort;
      _touchIdleTimer();
      if (!completer.isCompleted) {
        completer.complete(workerPort);
      }
      return workerPort;
    } catch (_) {
      if (spawnedIsolate != null && !identical(spawnedIsolate, _workerIsolate)) {
        try {
          spawnedIsolate.kill(priority: Isolate.immediate);
        } catch (_) {}
      }
      if (gen == _workerGeneration) {
        _teardownWorker(
          expectedGeneration: gen,
          reason: 'SyncWorkerIsolate spawn failed',
        );
      } else {
        try {
          receivePort?.close();
          exitPort?.close();
          errorPort?.close();
        } catch (_) {}
      }
      if (!completer.isCompleted) {
        completer.complete(null);
      }
      return null;
    } finally {
      if (identical(_spawnFuture, future)) {
        _spawnFuture = null;
      }
    }
  }

  void _touchIdleTimer() {
    _idleTimer?.cancel();
    if (_workerIsolate == null) {
      _idleTimer = null;
      return;
    }
    final int gen = _workerGeneration;
    final Duration idleDuration =
        debugIdleRecycleDurationOverride ?? defaultIdleRecycleDuration;
    _idleTimer = Timer(idleDuration, () {
      _idleTimer = null;
      if (gen != _workerGeneration) return;
      if (_pendingRequests.isEmpty) {
        _teardownWorker(
          expectedGeneration: gen,
          reason: 'SyncWorkerIsolate idle recycled',
        );
      } else {
        _touchIdleTimer();
      }
    });
  }

  void _teardownWorker({
    int? expectedGeneration,
    String reason = 'SyncWorkerIsolate disposed',
  }) {
    if (expectedGeneration != null && expectedGeneration != _workerGeneration) {
      return;
    }
    _workerGeneration++;
    _idleTimer?.cancel();
    _idleTimer = null;
    _workerSendPort = null;

    final receiveSub = _receiveSub;
    _receiveSub = null;
    final exitSub = _exitSub;
    _exitSub = null;
    final errorSub = _errorSub;
    _errorSub = null;
    try {
      unawaited(receiveSub?.cancel());
    } catch (_) {}
    try {
      unawaited(exitSub?.cancel());
    } catch (_) {}
    try {
      unawaited(errorSub?.cancel());
    } catch (_) {}

    final receivePort = _receivePort;
    _receivePort = null;
    final exitPort = _exitPort;
    _exitPort = null;
    final errorPort = _errorPort;
    _errorPort = null;
    try {
      receivePort?.close();
    } catch (_) {}
    try {
      exitPort?.close();
    } catch (_) {}
    try {
      errorPort?.close();
    } catch (_) {}

    final workerIsolate = _workerIsolate;
    _workerIsolate = null;
    try {
      workerIsolate?.kill(priority: Isolate.immediate);
    } catch (_) {}

    if (_pendingRequests.isNotEmpty) {
      final pendingList = _pendingRequests.values.toList(growable: false);
      _pendingRequests.clear();
      for (final entry in pendingList) {
        if (!entry.completer.isCompleted) {
          entry.completer.completeError(StateError(reason));
        }
      }
    }
  }

  /// 立即销毁常驻后台 Isolate（用于退后台释放或测试收尾）。
  Future<void> dispose() async {
    _teardownWorker();
  }

  @visibleForTesting
  void resetStatsForTesting() {
    _spawnCount = 0;
    _backgroundHandledCount = 0;
    debugRequestTimeoutOverride = null;
    debugIdleRecycleDurationOverride = null;
    debugWorkerEntryOverride = null;
  }
}

@pragma('vm:entry-point')
void _syncWorkerEntry(SendPort replyPort) {
  final inbox = ReceivePort();
  replyPort.send(inbox.sendPort);
  inbox.listen((Object? message) {
    if (message is! List || message.length != 3) {
      return;
    }
    final reqId = message[0];
    final op = message[1];
    final payload = message[2];
    try {
      final Object? result = switch (op) {
        'encodeJson' => jsonEncode(payload),
        'decodeJson' => jsonDecode(payload as String),
        'encodeBase64UrlJson' => base64UrlEncode(
          utf8.encode(jsonEncode(payload)),
        ),
        'decodeBase64UrlJson' => jsonDecode(
          utf8.decode(
            base64Url.decode(base64Url.normalize((payload as String).trim())),
          ),
        ),
        _ => throw UnsupportedError('Unknown sync worker op: $op'),
      };
      replyPort.send(<Object?>[reqId, true, result]);
    } catch (error) {
      replyPort.send(<Object?>[reqId, false, error.toString()]);
    }
  });
}
