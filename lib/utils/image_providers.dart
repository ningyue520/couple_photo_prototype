import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

enum PhotoDecodeTier {
  scrubMicro,
  microGrid,
  editorialCard,
  polaroidStage,
  fullHero,
  viewerFit,
  fullZoomable,
}

class _DecodeCancelledException implements Exception {
  const _DecodeCancelledException();
}

class _DecodeCancellationToken {
  bool _cancelled = false;
  bool _settled = false;
  bool _evictedFromCache = false;
  VoidCallback? _cacheEvictor;
  final List<VoidCallback> _listeners = <VoidCallback>[];

  bool get isCancelled => _cancelled;
  bool get isSettled => _settled;

  void attachCacheEvictor(VoidCallback evictor) {
    _cacheEvictor = evictor;
    if (_cancelled && !_settled && !_evictedFromCache) {
      evictFromCacheOnce();
    }
  }

  void evictFromCacheOnce() {
    if (_evictedFromCache) return;
    _evictedFromCache = true;
    final evictor = _cacheEvictor;
    _cacheEvictor = null;
    if (evictor != null) {
      try {
        evictor();
      } catch (_) {}
    }
  }

  void markSettled() {
    _settled = true;
    _cacheEvictor = null;
    _listeners.clear();
  }

  void onCancel(VoidCallback listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final copy = List<VoidCallback>.of(_listeners);
    _listeners.clear();
    for (final cb in copy) {
      cb();
    }
    evictFromCacheOnce();
  }
}

Future<T> _runInRootZone<T>(
  Future<T> Function() action,
  _DecodeCancellationToken token, {
  void Function(T value)? onCancelDiscard,
}) {
  final completer = Completer<T>();
  Zone.root.run(() {
    Future<T>.sync(action).then<void>(
      (T value) {
        if (token.isCancelled) {
          onCancelDiscard?.call(value);
          if (!completer.isCompleted) {
            completer.completeError(const _DecodeCancelledException());
          }
          return;
        }
        if (!completer.isCompleted) {
          completer.complete(value);
        }
      },
      onError: (Object err, StackTrace stack) {
        if (!completer.isCompleted) {
          completer.completeError(
            token.isCancelled ? const _DecodeCancelledException() : err,
            stack,
          );
        }
      },
    );
  });
  return completer.future;
}

(int?, int?) _computeFitDecodeDimensions(
  int srcWidth,
  int srcHeight,
  int? targetWidth,
  int? targetHeight,
) {
  int? decodeWidth;
  int? decodeHeight;
  if (srcWidth > 0 &&
      srcHeight > 0 &&
      (targetWidth != null || targetHeight != null)) {
    var scaleFactor = 1.0;
    if (targetWidth != null && targetWidth > 0) {
      scaleFactor = math.min(scaleFactor, targetWidth / srcWidth);
    }
    if (targetHeight != null && targetHeight > 0) {
      scaleFactor = math.min(scaleFactor, targetHeight / srcHeight);
    }
    if (scaleFactor < 1.0) {
      decodeWidth = math.max(1, (srcWidth * scaleFactor).round());
      decodeHeight = math.max(1, (srcHeight * scaleFactor).round());
    }
  }
  return (decodeWidth, decodeHeight);
}

Future<ui.ImmutableBuffer> _loadFileImmutableBufferInCurrentZone(
  String path,
  _DecodeCancellationToken token,
) async {
  final file = File(path);
  final lengthInBytes = await file.length();
  if (token.isCancelled) {
    throw const _DecodeCancelledException();
  }
  if (lengthInBytes == 0) {
    throw StateError('$file is empty and cannot be loaded as an image.');
  }
  final buffer = await ui.ImmutableBuffer.fromFilePath(path);
  if (token.isCancelled) {
    buffer.dispose();
    throw const _DecodeCancelledException();
  }
  return buffer;
}

Future<ui.ImmutableBuffer> _loadAssetImmutableBuffer(
  String assetPath,
  AssetBundle bundle,
  _GatedDecodeSession session,
  _DecodeCancellationToken token,
) async {
  try {
    return await session.runStep(
      () => bundle.loadBuffer(assetPath),
      runInRootZone: false,
    );
  } catch (err) {
    if (err is _DecodeCancelledException || token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    final data = await session.runStep(
      () => bundle.load(assetPath),
      runInRootZone: false,
    );
    if (token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    return session.runStep(
      () => ui.ImmutableBuffer.fromUint8List(bytes),
      runInRootZone: false,
    );
  }
}

Future<({ui.Codec codec, ui.FrameInfo firstFrame})>
_decodeDescriptorWithFitFirstFrame(
  ui.ImmutableBuffer buffer, {
  required int? targetWidth,
  required int? targetHeight,
  required _DecodeCancellationToken token,
}) async {
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.FrameInfo? firstFrame;
  var handedOff = false;
  try {
    if (token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    final (decodeWidth, decodeHeight) = _computeFitDecodeDimensions(
      descriptor.width,
      descriptor.height,
      targetWidth,
      targetHeight,
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: decodeWidth,
      targetHeight: decodeHeight,
    );
    if (token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    firstFrame = await codec.getNextFrame();
    if (token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    handedOff = true;
    return (codec: codec, firstFrame: firstFrame);
  } finally {
    descriptor?.dispose();
    buffer.dispose();
    if (!handedOff) {
      firstFrame?.image.dispose();
      codec?.dispose();
    }
  }
}

Future<_GateReleasingCodec> _decodeCallbackFirstFrame(
  ui.ImmutableBuffer buffer,
  ImageDecoderCallback decode,
  _GatedDecodeSession session,
  _DecodeCancellationToken token,
) async {
  ui.ImmutableBuffer? unownedBuffer = buffer;
  ui.ImageDescriptor? probeDescriptor;
  ui.Codec? codec;
  ui.FrameInfo? firstFrame;
  var handedOff = false;
  try {
    if (token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    // 预校验图像头，防止损坏图在 SDK instantiateImageCodecWithSize 进 try/finally 前抛异常导致泄漏 buffer。
    probeDescriptor = await ui.ImageDescriptor.encoded(unownedBuffer);
    probeDescriptor.dispose();
    probeDescriptor = null;
    if (token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    final rawBuffer = unownedBuffer;
    unownedBuffer = null;
    codec = await decode(rawBuffer);
    if (token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    firstFrame = await codec.getNextFrame();
    if (token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    token.markSettled();
    session.release();
    handedOff = true;
    return _GateReleasingCodec.prefetched(codec, firstFrame);
  } finally {
    probeDescriptor?.dispose();
    unownedBuffer?.dispose();
    if (!handedOff) {
      firstFrame?.image.dispose();
      codec?.dispose();
    }
  }
}

/// 绑定单次解码任务生命周期的闸门会话：
/// - 在任何不可中断的异步 IO/解码步骤外层通过 [Zone.root] 跟踪完成回调，
///   彻底避免测试 `FakeAsync` Zone 销毁或未 pump 时遗漏释放并发槽位；
/// - 若任务正在执行不可中断步骤（`_inFlightOps > 0`），取消时绝不提前归还槽位，
///   待该步骤实际结束时在 `Zone.root` 自动归还。
class _GatedDecodeSession {
  _GatedDecodeSession(this.token, VoidCallback releaseGate)
    : _releaseGate = releaseGate {
    token.onCancel(() {
      if (_inFlightOps == 0) {
        release();
      }
    });
  }

  final _DecodeCancellationToken token;
  VoidCallback? _releaseGate;
  int _inFlightOps = 0;

  void release() {
    final cb = _releaseGate;
    if (cb != null) {
      _releaseGate = null;
      cb();
    }
  }

  Future<T> runStep<T>(
    Future<T> Function() action, {
    bool runInRootZone = true,
  }) {
    if (token.isCancelled) {
      release();
      return Future<T>.error(const _DecodeCancelledException());
    }
    _inFlightOps += 1;
    var finished = false;
    void onStepFinished() {
      if (finished) return;
      finished = true;
      _inFlightOps -= 1;
      if (_inFlightOps == 0 && token.isCancelled) {
        release();
      }
    }

    if (!runInRootZone) {
      final Future<T> future;
      try {
        future = action();
      } catch (_) {
        _inFlightOps -= 1;
        release();
        rethrow;
      }
      future.then<void>(
        (_) => onStepFinished(),
        onError: (Object _, StackTrace _) => onStepFinished(),
      );
      return future;
    }

    final completer = Completer<T>();
    final Future<T> rootFuture;
    try {
      rootFuture = Zone.root.run(action);
    } catch (_) {
      _inFlightOps -= 1;
      release();
      rethrow;
    }
    Zone.root.run(() {
      rootFuture.then<void>(
        (T value) {
          onStepFinished();
          if (!completer.isCompleted) {
            completer.complete(value);
          }
        },
        onError: (Object err, StackTrace stack) {
          onStepFinished();
          if (!completer.isCompleted) {
            completer.completeError(
              token.isCancelled ? const _DecodeCancelledException() : err,
              stack,
            );
          }
        },
      );
    });
    return completer.future;
  }
}

/// V12.0 M2 (`P-04`) 解码并发闸门：
/// - 高速甩滑期限制并发解码数至 2，普通态限制至 4，防止解码队列挤爆 Impeller/GPU；
/// - 配合流 `onDisposed` 取消令牌，对已滑出屏幕的排队任务就地短路取消、零浪费解码。
class _PhotoDecodeGate {
  _PhotoDecodeGate._();

  static final _PhotoDecodeGate instance = _PhotoDecodeGate._();
  static const int normalMaxConcurrent = 4;
  static const int fastFlingMaxConcurrent = 2;

  int _activeCount = 0;
  int _maxObservedActiveCount = 0;
  int _cancelledCount = 0;
  bool _fastFlingMode = false;
  final List<({Completer<_GatedDecodeSession?> completer, _DecodeCancellationToken token})>
  _waiters = <({Completer<_GatedDecodeSession?> completer, _DecodeCancellationToken token})>[];

  int get effectiveLimit =>
      _fastFlingMode ? fastFlingMaxConcurrent : normalMaxConcurrent;

  void setFastFlingMode(bool fastFling) {
    _fastFlingMode = fastFling;
    _pump();
  }

  _GatedDecodeSession _grantSlot(_DecodeCancellationToken token) {
    _activeCount += 1;
    if (_activeCount > _maxObservedActiveCount) {
      _maxObservedActiveCount = _activeCount;
    }
    var released = false;
    void releaseOnce() {
      if (released) return;
      released = true;
      if (_activeCount > 0) {
        _activeCount -= 1;
      }
      _pump();
    }

    return _GatedDecodeSession(token, releaseOnce);
  }

  Future<_GatedDecodeSession?> acquire(_DecodeCancellationToken token) {
    if (token.isCancelled) {
      _cancelledCount += 1;
      return SynchronousFuture<_GatedDecodeSession?>(null);
    }
    if (_activeCount < effectiveLimit) {
      return SynchronousFuture<_GatedDecodeSession?>(_grantSlot(token));
    }
    final completer = Completer<_GatedDecodeSession?>();
    final waiter = (completer: completer, token: token);
    _waiters.add(waiter);
    token.onCancel(() {
      if (_waiters.remove(waiter) && !completer.isCompleted) {
        _cancelledCount += 1;
        completer.complete(null);
      }
    });
    return completer.future;
  }

  void _pump() {
    while (_activeCount < effectiveLimit && _waiters.isNotEmpty) {
      final next = _waiters.removeAt(0);
      if (next.token.isCancelled) {
        _cancelledCount += 1;
        if (!next.completer.isCompleted) {
          next.completer.complete(null);
        }
        continue;
      }
      if (!next.completer.isCompleted) {
        next.completer.complete(_grantSlot(next.token));
      }
    }
  }

  void resetForTesting() {
    _fastFlingMode = false;
    _activeCount = 0;
    _maxObservedActiveCount = 0;
    _cancelledCount = 0;
    for (final w in _waiters) {
      if (!w.completer.isCompleted) {
        w.completer.complete(null);
      }
    }
    _waiters.clear();
  }
}

int _safeImageCachePendingCount() {
  try {
    return PaintingBinding.instance.imageCache.pendingImageCount;
  } catch (_) {
    return 0;
  }
}

class _GateReleasingCodec implements ui.Codec {
  _GateReleasingCodec.prefetched(
    this._inner,
    ui.FrameInfo firstFrame,
  ) : _prefetchedFirstFrame = firstFrame;

  final ui.Codec _inner;
  ui.FrameInfo? _prefetchedFirstFrame;
  ui.FrameInfo? _lastDeliveredFrame;
  final Set<ui.FrameInfo> _pendingDeliveryFrames = <ui.FrameInfo>{};
  bool _frameDecodeStarted = false;
  bool _disposed = false;

  bool get frameDecodeStarted => _frameDecodeStarted;

  void markDeliveredFrameConsumed() {
    _lastDeliveredFrame = null;
  }

  void _deliverFrameWhenAlive(
    ui.FrameInfo frame,
    Completer<ui.FrameInfo> completer,
    Zone targetZone,
  ) {
    if (_disposed) {
      frame.image.dispose();
      targetZone.scheduleMicrotask(() {
        if (!completer.isCompleted) {
          completer.completeError(const _DecodeCancelledException());
        }
      });
      return;
    }
    _pendingDeliveryFrames.add(frame);
    targetZone.scheduleMicrotask(() {
      final stillOwned = _pendingDeliveryFrames.remove(frame);
      if (_disposed || !stillOwned) {
        if (stillOwned) {
          frame.image.dispose();
        }
        if (!completer.isCompleted) {
          completer.completeError(const _DecodeCancelledException());
        }
        return;
      }
      if (!completer.isCompleted) {
        _lastDeliveredFrame = frame;
        completer.complete(frame);
      }
    });
  }

  @override
  int get frameCount => _inner.frameCount;

  @override
  int get repetitionCount => _inner.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    if (_disposed) {
      return Future<ui.FrameInfo>.error(const _DecodeCancelledException());
    }
    _frameDecodeStarted = true;
    _lastDeliveredFrame = null;
    final callerZone = Zone.current;
    final completer = Completer<ui.FrameInfo>.sync();
    final prefetched = _prefetchedFirstFrame;
    if (prefetched != null) {
      _prefetchedFirstFrame = null;
      _deliverFrameWhenAlive(prefetched, completer, callerZone);
      return completer.future;
    }
    final Future<ui.FrameInfo> rootFuture;
    try {
      rootFuture = Zone.root.run(_inner.getNextFrame);
    } catch (err, stack) {
      return Future<ui.FrameInfo>.error(err, stack);
    }
    Zone.root.run(() {
      rootFuture.then<void>(
        (ui.FrameInfo frame) => _deliverFrameWhenAlive(
          frame,
          completer,
          callerZone,
        ),
        onError: (Object err, StackTrace stack) {
          callerZone.scheduleMicrotask(() {
            if (!completer.isCompleted) {
              completer.completeError(
                _disposed ? const _DecodeCancelledException() : err,
                stack,
              );
            }
          });
        },
      );
    });
    return completer.future;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final unused = _prefetchedFirstFrame;
    _prefetchedFirstFrame = null;
    unused?.image.dispose();
    final unconsumed = _lastDeliveredFrame;
    _lastDeliveredFrame = null;
    unconsumed?.image.dispose();
    if (_pendingDeliveryFrames.isNotEmpty) {
      final pending = List<ui.FrameInfo>.of(_pendingDeliveryFrames);
      _pendingDeliveryFrames.clear();
      for (final frame in pending) {
        frame.image.dispose();
      }
    }
    _inner.dispose();
  }
}

@immutable
class _GatedImageKey {
  const _GatedImageKey({
    required this.assetPath,
    required this.preferOriginal,
    this.bundle,
    this.sourceConfiguration,
    this.onEvictCacheKey,
  });

  final String assetPath;
  final bool preferOriginal;
  final AssetBundle? bundle;
  final ImageConfiguration? sourceConfiguration;
  final void Function(ImageConfiguration configuration)? onEvictCacheKey;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _GatedImageKey &&
        other.assetPath == assetPath &&
        other.preferOriginal == preferOriginal &&
        other.bundle == bundle;
  }

  @override
  int get hashCode => Object.hash(assetPath, preferOriginal, bundle);
}

/// 统一静态图限流解码源：将全部本地文件与资产静图接入 [_PhotoDecodeGate]，
/// 确保高速甩滑期并发严格 <= 2、排队取消即时撤销，且已开始的底层解码仅在真实结束后归还槽位。
@immutable
class _GatedImageProvider extends ImageProvider<_GatedImageKey> {
  const _GatedImageProvider(
    this.assetPath, {
    this.preferOriginal = false,
    this.onEvictCacheKey,
  });

  final String assetPath;
  final bool preferOriginal;
  final void Function(ImageConfiguration configuration)? onEvictCacheKey;

  @override
  Future<_GatedImageKey> obtainKey(ImageConfiguration configuration) {
    final isAsset = assetPath.startsWith('assets/');
    return SynchronousFuture<_GatedImageKey>(
      _GatedImageKey(
        assetPath: assetPath,
        preferOriginal: preferOriginal,
        bundle: isAsset ? (configuration.bundle ?? rootBundle) : null,
        sourceConfiguration: configuration,
        onEvictCacheKey: onEvictCacheKey,
      ),
    );
  }

  @override
  ImageStreamCompleter loadImage(
    _GatedImageKey key,
    ImageDecoderCallback decode,
  ) {
    final token = _DecodeCancellationToken()
      ..attachCacheEvictor(() {
        key.onEvictCacheKey?.call(
          key.sourceConfiguration ?? ImageConfiguration.empty,
        );
        try {
          PaintingBinding.instance.imageCache.evict(key, includeLive: true);
        } catch (_) {}
      });
    return _CancellableMultiFrameImageStreamCompleter(
      token,
      codec: _loadCodec(key, decode, token),
      scale: 1.0,
      debugLabel: 'Gated(${key.assetPath})',
    );
  }

  Future<ui.Codec> _loadCodec(
    _GatedImageKey key,
    ImageDecoderCallback decode,
    _DecodeCancellationToken token,
  ) async {
    if (token.isCancelled) {
      token.evictFromCacheOnce();
      throw const _DecodeCancelledException();
    }
    final isAsset = key.assetPath.startsWith('assets/');
    final hook = PhotoImageProviders.debugBeforeDecodeHook;
    if (!isAsset && hook == null) {
      try {
        return await _runInRootZone<ui.Codec>(
          () async {
            final session = await _PhotoDecodeGate.instance.acquire(token);
            if (session == null || token.isCancelled) {
              session?.release();
              throw const _DecodeCancelledException();
            }
            try {
              return await session.runStep(
                () async {
                  final buffer = await _loadFileImmutableBufferInCurrentZone(
                    key.assetPath,
                    token,
                  );
                  return _decodeCallbackFirstFrame(
                    buffer,
                    decode,
                    session,
                    token,
                  );
                },
                runInRootZone: false,
              );
            } finally {
              session.release();
            }
          },
          token,
          onCancelDiscard: (ui.Codec c) => c.dispose(),
        );
      } catch (_) {
        token.evictFromCacheOnce();
        rethrow;
      }
    }

    final session = await _PhotoDecodeGate.instance.acquire(token);
    if (session == null || token.isCancelled) {
      session?.release();
      token.evictFromCacheOnce();
      throw const _DecodeCancelledException();
    }
    ui.ImmutableBuffer? assetBuffer;
    try {
      if (hook != null) {
        await session.runStep(
          () => hook(key.assetPath),
          runInRootZone: false,
        );
        if (token.isCancelled) {
          throw const _DecodeCancelledException();
        }
      }
      if (isAsset) {
        final bundle = key.bundle ?? rootBundle;
        assetBuffer = await _loadAssetImmutableBuffer(
          key.assetPath,
          bundle,
          session,
          token,
        );
        final rawBuffer = assetBuffer;
        assetBuffer = null;
        final wrapped = await session.runStep(
          () => _decodeCallbackFirstFrame(rawBuffer, decode, session, token),
        );
        if (token.isCancelled) {
          wrapped.dispose();
          throw const _DecodeCancelledException();
        }
        return wrapped;
      }
      final wrapped = await session.runStep(
        () async {
          final buffer = await _loadFileImmutableBufferInCurrentZone(
            key.assetPath,
            token,
          );
          return _decodeCallbackFirstFrame(buffer, decode, session, token);
        },
      );
      if (token.isCancelled) {
        wrapped.dispose();
        throw const _DecodeCancelledException();
      }
      return wrapped;
    } catch (_) {
      session.release();
      token.evictFromCacheOnce();
      rethrow;
    } finally {
      assetBuffer?.dispose();
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _GatedImageProvider &&
        other.assetPath == assetPath &&
        other.preferOriginal == preferOriginal;
  }

  @override
  int get hashCode => Object.hash(assetPath, preferOriginal);
}

/// 轻量化首帧静图解码器：对多帧 GIF / 动态 WebP 仅解码首帧并输出单帧流，
/// 避免网格与 3D 叠牌触发无谓的多帧循环动画与内存暴涨。
@immutable
class FirstFrameImageProvider extends ImageProvider<FirstFrameImageProvider> {
  const FirstFrameImageProvider(
    this.assetPath, {
    this.targetWidth,
    this.targetHeight,
    this.scale = 1.0,
    this.preferOriginal = false,
  });

  final String assetPath;
  final int? targetWidth;
  final int? targetHeight;
  final double scale;
  final bool preferOriginal;

  @override
  Future<FirstFrameImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<FirstFrameImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    FirstFrameImageProvider key,
    ImageDecoderCallback decode,
  ) {
    InformationCollector? collector;
    assert(() {
      collector = () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<FirstFrameImageProvider>('Image key', key),
      ];
      return true;
    }());
    final token = _DecodeCancellationToken()
      ..attachCacheEvictor(() {
        try {
          PaintingBinding.instance.imageCache.evict(key, includeLive: true);
        } catch (_) {}
      });
    return _GuardedOneFrameImageStreamCompleter(
      _loadFirstFrame(key, token),
      token,
      informationCollector: collector,
    );
  }

  Future<ImageInfo> _loadFirstFrame(
    FirstFrameImageProvider key,
    _DecodeCancellationToken token,
  ) async {
    ui.ImmutableBuffer? assetBuffer;
    _GatedDecodeSession? session;
    try {
      if (token.isCancelled) {
        throw const _DecodeCancelledException();
      }
      final blobKey = PhotoImageProviders.extractSyncBlobKey(key.assetPath);
      var effectivePath = PhotoImageProviders.resolveEffectivePath(
        key.assetPath,
        preferOriginal: key.preferOriginal,
      );
      if (effectivePath.startsWith(PhotoImageProviders.syncBlobScheme)) {
        await PhotoImageProviders.notifyMissingSyncBlob(
          effectivePath,
          preferOriginal: key.preferOriginal,
        );
        if (token.isCancelled) {
          throw const _DecodeCancelledException();
        }
        effectivePath = PhotoImageProviders.resolveEffectivePath(
          key.assetPath,
          preferOriginal: key.preferOriginal,
        );
        if (effectivePath.startsWith(PhotoImageProviders.syncBlobScheme)) {
          PaintingBinding.instance.imageCache.evict(key);
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder);
          final picture = recorder.endRecording();
          try {
            return ImageInfo(
              image: await picture.toImage(1, 1),
              scale: key.scale,
              debugLabel: PhotoImageProviders.pendingSyncImageLabel,
            );
          } finally {
            picture.dispose();
          }
        }
      }
      final isAsset = effectivePath.startsWith('assets/');
      final hook = PhotoImageProviders.debugBeforeDecodeHook;
      if (!isAsset && hook == null) {
        if (key.preferOriginal &&
            blobKey != null &&
            !PhotoImageProviders.hasCachedSyncBlobOriginal(blobKey)) {
          PhotoImageProviders.notifyMissingSyncBlob(
            key.assetPath,
            preferOriginal: true,
          );
        }
        return await _runInRootZone<ImageInfo>(
          () async {
            final rootSession = await _PhotoDecodeGate.instance.acquire(token);
            if (rootSession == null || token.isCancelled) {
              rootSession?.release();
              throw const _DecodeCancelledException();
            }
            try {
              return await rootSession.runStep(
                () async {
                  final buffer = await _loadFileImmutableBufferInCurrentZone(
                    effectivePath,
                    token,
                  );
                  final decoded = await _decodeDescriptorWithFitFirstFrame(
                    buffer,
                    targetWidth: key.targetWidth,
                    targetHeight: key.targetHeight,
                    token: token,
                  );
                  decoded.codec.dispose();
                  token.markSettled();
                  rootSession.release();
                  return ImageInfo(
                    image: decoded.firstFrame.image,
                    scale: key.scale,
                    debugLabel: 'FirstFrame(${key.assetPath})',
                  );
                },
                runInRootZone: false,
              );
            } finally {
              rootSession.release();
            }
          },
          token,
          onCancelDiscard: (ImageInfo info) => info.dispose(),
        );
      }

      session = await _PhotoDecodeGate.instance.acquire(token);
      if (session == null || token.isCancelled) {
        throw const _DecodeCancelledException();
      }
      final activeSession = session;
      if (hook != null) {
        await activeSession.runStep(
          () => hook(effectivePath),
          runInRootZone: false,
        );
        if (token.isCancelled) {
          throw const _DecodeCancelledException();
        }
      }
      if (isAsset) {
        assetBuffer = await _loadAssetImmutableBuffer(
          effectivePath,
          rootBundle,
          activeSession,
          token,
        );
        final rawBuffer = assetBuffer;
        assetBuffer = null;
        final info = await activeSession.runStep(
          () async {
            final decoded = await _decodeDescriptorWithFitFirstFrame(
              rawBuffer,
              targetWidth: key.targetWidth,
              targetHeight: key.targetHeight,
              token: token,
            );
            decoded.codec.dispose();
            token.markSettled();
            activeSession.release();
            return ImageInfo(
              image: decoded.firstFrame.image,
              scale: key.scale,
              debugLabel: 'FirstFrame(${key.assetPath})',
            );
          },
        );
        if (token.isCancelled) {
          info.dispose();
          throw const _DecodeCancelledException();
        }
        return info;
      }

      if (key.preferOriginal &&
          blobKey != null &&
          !PhotoImageProviders.hasCachedSyncBlobOriginal(blobKey)) {
        PhotoImageProviders.notifyMissingSyncBlob(
          key.assetPath,
          preferOriginal: true,
        );
      }
      final info = await activeSession.runStep(
        () async {
          final buffer = await _loadFileImmutableBufferInCurrentZone(
            effectivePath,
            token,
          );
          final decoded = await _decodeDescriptorWithFitFirstFrame(
            buffer,
            targetWidth: key.targetWidth,
            targetHeight: key.targetHeight,
            token: token,
          );
          decoded.codec.dispose();
          token.markSettled();
          activeSession.release();
          return ImageInfo(
            image: decoded.firstFrame.image,
            scale: key.scale,
            debugLabel: 'FirstFrame(${key.assetPath})',
          );
        },
      );
      if (token.isCancelled) {
        info.dispose();
        throw const _DecodeCancelledException();
      }
      return info;
    } on _DecodeCancelledException {
      token.evictFromCacheOnce();
      rethrow;
    } catch (_) {
      token.evictFromCacheOnce();
      final blobKey = PhotoImageProviders.extractSyncBlobKey(key.assetPath);
      final effectivePath = PhotoImageProviders.resolveEffectivePath(
        key.assetPath,
        preferOriginal: key.preferOriginal,
      );
      if (!effectivePath.startsWith('assets/') &&
          !effectivePath.startsWith(PhotoImageProviders.syncBlobScheme)) {
        final evictedSyncKeys = PhotoImageProviders._evictDiskThumbnailAndCollectSyncKeys(
          sha256: blobKey,
          thumbPath: effectivePath,
        );
        for (final syncKey in evictedSyncKeys) {
          PhotoImageProviders.notifyMissingSyncBlob(
            '${PhotoImageProviders.syncBlobScheme}$syncKey',
            preferOriginal: key.preferOriginal,
          );
        }
      }
      rethrow;
    } finally {
      session?.release();
      assetBuffer?.dispose();
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is FirstFrameImageProvider &&
        other.assetPath == assetPath &&
        other.targetWidth == targetWidth &&
        other.targetHeight == targetHeight &&
        other.scale == scale &&
        other.preferOriginal == preferOriginal;
  }

  @override
  int get hashCode =>
      Object.hash(assetPath, targetWidth, targetHeight, scale, preferOriginal);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'FirstFrameImageProvider')}('
      '"$assetPath", targetWidth: $targetWidth, '
      'targetHeight: $targetHeight, scale: $scale, '
      'preferOriginal: $preferOriginal)';
}

/// 具备 `onDisposed` 守卫的单帧图像流完成器：
/// 彻底防止异步首帧解码完成时流已被提前释放（如胶片条快速滑出视口）触发
/// Flutter `OneFrameImageStreamCompleter` 的 `Bad state: Stream has been disposed.` 崩溃，
/// 并同步释放多余的 `ImageInfo` 显存句柄防止泄漏。
class _GuardedOneFrameImageStreamCompleter extends ImageStreamCompleter {
  _GuardedOneFrameImageStreamCompleter(
    Future<ImageInfo> imageFuture,
    this._cancelToken, {
    InformationCollector? informationCollector,
  }) : _pendingCountAtCreation = _safeImageCachePendingCount() {
    unawaited(
      imageFuture.then<void>(
        (ImageInfo image) {
          if (_disposed || (_cancelToken?.isCancelled ?? false)) {
            image.dispose();
            return;
          }
          setImage(image);
        },
        onError: (Object exception, StackTrace stack) {
          if (_disposed ||
              (_cancelToken?.isCancelled ?? false) ||
              exception is _DecodeCancelledException) {
            return;
          }
          reportError(
            context: ErrorDescription('resolving a single-frame image stream'),
            exception: exception,
            stack: stack,
            informationCollector: informationCollector,
            silent: true,
          );
        },
      ),
    );
  }

  final _DecodeCancellationToken? _cancelToken;
  final int _pendingCountAtCreation;
  bool _disposed = false;
  final List<ImageStreamListener> _activeListeners = <ImageStreamListener>[];
  ImageStreamListener? _cachePendingListener;
  bool _sawFirstListener = false;
  bool _hadRealListener = false;

  @override
  void addListener(ImageStreamListener listener) {
    if (!_sawFirstListener) {
      _sawFirstListener = true;
      if (_safeImageCachePendingCount() > _pendingCountAtCreation) {
        _cachePendingListener = listener;
      } else {
        _hadRealListener = true;
      }
    } else {
      _hadRealListener = true;
    }
    _activeListeners.add(listener);
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    _activeListeners.remove(listener);
    if (identical(listener, _cachePendingListener)) {
      _cachePendingListener = null;
    }
    super.removeListener(listener);
    final hasRealListeners = _activeListeners.any(
      (l) => !identical(l, _cachePendingListener),
    );
    if ((!hasListeners || (_hadRealListener && !hasRealListeners)) &&
        !_disposed &&
        !(_cancelToken?.isSettled ?? true)) {
      _cancelToken?.cancel();
    }
  }

  @override
  void onDisposed() {
    _disposed = true;
    _cancelToken?.cancel();
    super.onDisposed();
  }
}

class _CancellableMultiFrameImageStreamCompleter
    extends MultiFrameImageStreamCompleter {
  _CancellableMultiFrameImageStreamCompleter(
    this._cancelToken, {
    required Future<ui.Codec> codec,
    required super.scale,
    super.debugLabel,
  }) : _pendingCountAtCreation = _safeImageCachePendingCount(),
       super(codec: codec) {
    unawaited(
      codec.then<void>(
        (ui.Codec resolved) {
          if (resolved is! _GateReleasingCodec) return;
          _trackedCodec = resolved;
          if (!resolved.frameDecodeStarted &&
              (_disposed || _cancelToken.isCancelled)) {
            resolved.dispose();
            _trackedCodec = null;
          }
        },
        onError: (Object _) {},
      ),
    );
  }

  final _DecodeCancellationToken _cancelToken;
  final int _pendingCountAtCreation;
  bool _disposed = false;
  final List<ImageStreamListener> _activeListeners = <ImageStreamListener>[];
  ImageStreamListener? _cachePendingListener;
  bool _sawFirstListener = false;
  bool _hadRealListener = false;
  _GateReleasingCodec? _trackedCodec;

  @override
  void addListener(ImageStreamListener listener) {
    if (!_sawFirstListener) {
      _sawFirstListener = true;
      if (_safeImageCachePendingCount() > _pendingCountAtCreation) {
        _cachePendingListener = listener;
      } else {
        _hadRealListener = true;
      }
    } else {
      _hadRealListener = true;
    }
    _activeListeners.add(listener);
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    _activeListeners.remove(listener);
    if (identical(listener, _cachePendingListener)) {
      _cachePendingListener = null;
    }
    super.removeListener(listener);
    final hasRealListeners = _activeListeners.any(
      (l) => !identical(l, _cachePendingListener),
    );
    if ((!hasListeners || (_hadRealListener && !hasRealListeners)) &&
        !_disposed &&
        !_cancelToken.isSettled) {
      _cancelToken.cancel();
    }
  }

  @override
  void reportError({
    DiagnosticsNode? context,
    required Object exception,
    StackTrace? stack,
    InformationCollector? informationCollector,
    bool silent = false,
  }) {
    if (_disposed ||
        _cancelToken.isCancelled ||
        exception is _DecodeCancelledException) {
      return;
    }
    super.reportError(
      context: context,
      exception: exception,
      stack: stack,
      informationCollector: informationCollector,
      silent: silent,
    );
  }

  @override
  void setImage(ImageInfo image) {
    _trackedCodec?.markDeliveredFrameConsumed();
    super.setImage(image);
  }

  @override
  void onDisposed() {
    _disposed = true;
    _cancelToken.cancel();
    final tracked = _trackedCodec;
    _trackedCodec = null;
    if (tracked != null && !tracked.frameDecodeStarted) {
      tracked.dispose();
    }
    super.onDisposed();
  }
}

/// 磁盘缩略图优先解码器：热路径零同步 `File.existsSync()`，
/// 优先异步解码缓存缩略图；若缩略图已被系统清理或损坏，自动驱逐注册表并无缝回退解码原图。
@immutable
class _DiskThumbnailImageProvider
    extends ImageProvider<_DiskThumbnailImageProvider> {
  const _DiskThumbnailImageProvider({
    required this.thumbPath,
    required this.fallbackPath,
    required this.targetWidth,
    required this.targetHeight,
    this.sha256,
  });

  final String thumbPath;
  final String fallbackPath;
  final int targetWidth;
  final int targetHeight;
  final String? sha256;

  @override
  Future<_DiskThumbnailImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) {
    return SynchronousFuture<_DiskThumbnailImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _DiskThumbnailImageProvider key,
    ImageDecoderCallback decode,
  ) {
    final token = _DecodeCancellationToken()
      ..attachCacheEvictor(() {
        try {
          PaintingBinding.instance.imageCache.evict(key, includeLive: true);
        } catch (_) {}
      });
    return _CancellableMultiFrameImageStreamCompleter(
      token,
      codec: _loadCodec(key, token),
      scale: 1.0,
      debugLabel: 'DiskThumb(${key.thumbPath})',
    );
  }

  Future<ui.Codec> _loadCodec(
    _DiskThumbnailImageProvider key,
    _DecodeCancellationToken token,
  ) async {
    if (token.isCancelled) {
      token.evictFromCacheOnce();
      throw const _DecodeCancelledException();
    }
    final hook = PhotoImageProviders.debugBeforeDecodeHook;
    final thumbIsSpecial =
        key.thumbPath.startsWith('assets/') ||
        key.thumbPath.startsWith(PhotoImageProviders.syncBlobScheme);
    final fallbackIsSpecial =
        key.fallbackPath.startsWith('assets/') ||
        key.fallbackPath.startsWith(PhotoImageProviders.syncBlobScheme);
    if (hook == null && !thumbIsSpecial && !fallbackIsSpecial) {
      final evictedSyncKeys = <String>{};
      try {
        return await _runInRootZone<ui.Codec>(
          () async {
            final session = await _PhotoDecodeGate.instance.acquire(token);
            if (session == null || token.isCancelled) {
              session?.release();
              throw const _DecodeCancelledException();
            }
            try {
              return await session.runStep(
                () async {
                  try {
                    return await _decodeLocalPathWithFitInCurrentZone(
                      key.thumbPath,
                      targetWidth: key.targetWidth,
                      targetHeight: key.targetHeight,
                      session: session,
                      token: token,
                    );
                  } on _DecodeCancelledException {
                    rethrow;
                  } catch (_) {
                    if (token.isCancelled) {
                      throw const _DecodeCancelledException();
                    }
                    evictedSyncKeys.addAll(
                      PhotoImageProviders._evictDiskThumbnailAndCollectSyncKeys(
                        sha256: key.sha256,
                        thumbPath: key.thumbPath,
                      ),
                    );
                    return _decodeLocalPathWithFitInCurrentZone(
                      key.fallbackPath,
                      targetWidth: key.targetWidth,
                      targetHeight: key.targetHeight,
                      session: session,
                      token: token,
                    );
                  }
                },
                runInRootZone: false,
              );
            } finally {
              session.release();
            }
          },
          token,
          onCancelDiscard: (ui.Codec c) => c.dispose(),
        );
      } on _DecodeCancelledException {
        token.evictFromCacheOnce();
        rethrow;
      } catch (_) {
        token.evictFromCacheOnce();
        evictedSyncKeys.addAll(
          PhotoImageProviders._evictDiskThumbnailAndCollectSyncKeys(
            sha256: key.sha256,
            thumbPath: key.fallbackPath,
          ),
        );
        for (final syncKey in evictedSyncKeys) {
          PhotoImageProviders.notifyMissingSyncBlob(
            '${PhotoImageProviders.syncBlobScheme}$syncKey',
          );
        }
        rethrow;
      }
    }

    final session = await _PhotoDecodeGate.instance.acquire(token);
    if (session == null || token.isCancelled) {
      session?.release();
      token.evictFromCacheOnce();
      throw const _DecodeCancelledException();
    }
    try {
      if (hook != null) {
        await session.runStep(
          () => hook(key.thumbPath),
          runInRootZone: false,
        );
        if (token.isCancelled) {
          throw const _DecodeCancelledException();
        }
      }
      final wrapped = await _decodePathWithFitSession(
        key.thumbPath,
        targetWidth: key.targetWidth,
        targetHeight: key.targetHeight,
        session: session,
        token: token,
      );
      if (token.isCancelled) {
        wrapped.dispose();
        throw const _DecodeCancelledException();
      }
      return wrapped;
    } on _DecodeCancelledException {
      session.release();
      token.evictFromCacheOnce();
      rethrow;
    } catch (_) {
      if (token.isCancelled) {
        session.release();
        token.evictFromCacheOnce();
        throw const _DecodeCancelledException();
      }
      final evictedThumbSyncKeys =
          PhotoImageProviders._evictDiskThumbnailAndCollectSyncKeys(
            sha256: key.sha256,
            thumbPath: key.thumbPath,
          );
      try {
        final fallbackWrapped = await _decodePathWithFitSession(
          key.fallbackPath,
          targetWidth: key.targetWidth,
          targetHeight: key.targetHeight,
          session: session,
          token: token,
        );
        if (token.isCancelled) {
          fallbackWrapped.dispose();
          throw const _DecodeCancelledException();
        }
        return fallbackWrapped;
      } catch (err) {
        session.release();
        token.evictFromCacheOnce();
        if (err is _DecodeCancelledException) {
          rethrow;
        }
        final evictedFallbackSyncKeys =
            PhotoImageProviders._evictDiskThumbnailAndCollectSyncKeys(
              sha256: key.sha256,
              thumbPath: key.fallbackPath,
            );
        if (!key.fallbackPath.startsWith(PhotoImageProviders.syncBlobScheme)) {
          final allEvictedSyncKeys = <String>{
            ...evictedThumbSyncKeys,
            ...evictedFallbackSyncKeys,
          };
          for (final syncKey in allEvictedSyncKeys) {
            PhotoImageProviders.notifyMissingSyncBlob(
              '${PhotoImageProviders.syncBlobScheme}$syncKey',
            );
          }
        }
        rethrow;
      }
    }
  }

  static Future<ui.Codec> _decodeLocalPathWithFitInCurrentZone(
    String path, {
    required int targetWidth,
    required int targetHeight,
    required _GatedDecodeSession session,
    required _DecodeCancellationToken token,
  }) async {
    final buffer = await _loadFileImmutableBufferInCurrentZone(path, token);
    final decoded = await _decodeDescriptorWithFitFirstFrame(
      buffer,
      targetWidth: targetWidth,
      targetHeight: targetHeight,
      token: token,
    );
    token.markSettled();
    session.release();
    return _GateReleasingCodec.prefetched(decoded.codec, decoded.firstFrame);
  }

  static Future<ui.Codec> _decodePathWithFitSession(
    String path, {
    required int targetWidth,
    required int targetHeight,
    required _GatedDecodeSession session,
    required _DecodeCancellationToken token,
  }) async {
    if (token.isCancelled) {
      throw const _DecodeCancelledException();
    }
    if (path.startsWith(PhotoImageProviders.syncBlobScheme)) {
      PhotoImageProviders.notifyMissingSyncBlob(path);
      throw StateError('Sync media blob pending download: $path');
    }
    if (!path.startsWith('assets/')) {
      return session.runStep(
        () => _decodeLocalPathWithFitInCurrentZone(
          path,
          targetWidth: targetWidth,
          targetHeight: targetHeight,
          session: session,
          token: token,
        ),
      );
    }
    ui.ImmutableBuffer? assetBuffer;
    try {
      assetBuffer = await _loadAssetImmutableBuffer(
        path,
        rootBundle,
        session,
        token,
      );
      final rawBuffer = assetBuffer;
      assetBuffer = null;
      return await session.runStep(
        () async {
          final decoded = await _decodeDescriptorWithFitFirstFrame(
            rawBuffer,
            targetWidth: targetWidth,
            targetHeight: targetHeight,
            token: token,
          );
          token.markSettled();
          session.release();
          return _GateReleasingCodec.prefetched(
            decoded.codec,
            decoded.firstFrame,
          );
        },
      );
    } finally {
      assetBuffer?.dispose();
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _DiskThumbnailImageProvider &&
        other.thumbPath == thumbPath &&
        other.fallbackPath == fallbackPath &&
        other.targetWidth == targetWidth &&
        other.targetHeight == targetHeight &&
        other.sha256 == sha256;
  }

  @override
  int get hashCode =>
      Object.hash(thumbPath, fallbackPath, targetWidth, targetHeight, sha256);
}

class PhotoImageProviders {
  PhotoImageProviders._();

  static const int _maximumProviders = 256;
  static const int _maximumThumbEntries = 4096;
  static const String syncBlobScheme = 'sync://blob/';
  static const String pendingSyncImageLabel = 'Sync media pending';
  static final _cache = <(String, int, bool, bool), ImageProvider>{};
  static final _diskThumbProviderCache = <(String, String, int, bool), ImageProvider>{};
  static final Map<String, String> _diskThumbPathBySha256 = <String, String>{};
  static final Map<String, String> _scrubDiskThumbPathBySha256 =
      <String, String>{};
  static final Map<String, String> _syncBlobThumbPathByKey = <String, String>{};
  static final Map<String, String> _syncBlobOriginalPathByKey =
      <String, String>{};
  static final Map<
    ImageProvider,
    ({
      String rawAssetPath,
      String effectivePath,
      bool isDiskThumb,
      Object cacheMapKey,
    })
  >
  _highResTracked =
      <
        ImageProvider,
        ({
          String rawAssetPath,
          String effectivePath,
          bool isDiskThumb,
          Object cacheMapKey,
        })
      >{};
  static ({int removedProviders, int evictedImageCacheEntries})
  _lastHighResReleaseStats = (
    removedProviders: 0,
    evictedImageCacheEntries: 0,
  );

  @visibleForTesting
  static Future<void> Function(String path)? debugBeforeDecodeHook;

  /// 当同步解密媒体 Blob 落盘后递增，供关注同步图的视图即时刷新。
  static final ValueNotifier<int> syncBlobRevision = ValueNotifier<int>(0);

  /// 外部桥接层可注册缺失同步媒体按需补拉钩子（兼容旧签名，默认按缩略图档位触发）。
  static void Function(String blobKey)? onMissingSyncBlobRequested;

  /// 外部桥接层可注册带档位信息的缺失同步媒体按需补拉钩子（`preferOriginal == true` 时请求原图）。
  static Future<void> Function(String blobKey, bool preferOriginal)?
      onMissingSyncBlobRequestedWithTier;

  static String? extractSyncBlobKey(String path) {
    final trimmed = path.trim();
    if (!trimmed.startsWith(syncBlobScheme)) return null;
    final key = trimmed.substring(syncBlobScheme.length).trim().toLowerCase();
    return key.isEmpty ? null : key;
  }

  /// Losing a companion also requires a fresh native resolve on next full view.
  static void forgetEvictedOriginals(Set<String> paths) {
    if (paths.isEmpty) return;
    final companions = <String>{
      for (final path in paths)
        if (path.endsWith('.motion.mp4'))
          path.split('/').last.split('.').first,
    };
    _syncBlobOriginalPathByKey.removeWhere(
      (key, path) => paths.contains(path) || companions.contains(key),
    );
    _cache.removeWhere((key, _) => paths.contains(key.$1));
    syncBlobRevision.value++;
  }

  /// 查询指定 `blobKey` 或 `sync://blob/<key>` 是否已在本地缓存原图文件。
  static bool hasCachedSyncBlobOriginal(String blobKeyOrUri) {
    final cleanKey =
        extractSyncBlobKey(blobKeyOrUri) ?? blobKeyOrUri.trim().toLowerCase();
    if (cleanKey.isEmpty) return false;
    final path = _syncBlobOriginalPathByKey[cleanKey];
    return path != null && path.isNotEmpty;
  }

  /// 注册已解密落盘的同步媒体文件路径（`isOriginal == true` 优先级高于缩略图）。
  static void registerSyncBlobFile(
    String blobKeyOrSha,
    String localFilePath, {
    bool isOriginal = false,
  }) {
    final cleanKey = blobKeyOrSha.trim().toLowerCase();
    final cleanPath = localFilePath.trim();
    if (cleanKey.isEmpty || cleanPath.isEmpty) return;
    final map = isOriginal ? _syncBlobOriginalPathByKey : _syncBlobThumbPathByKey;
    final previousPath = map.remove(cleanKey);
    final previousThumbPath = _syncBlobThumbPathByKey[cleanKey];
    if (map.length >= _maximumThumbEntries) {
      map.remove(map.keys.first);
    }
    map[cleanKey] = cleanPath;
    if (!isOriginal) {
      registerDiskThumbnail(cleanKey, cleanPath);
    }
    final virtualUri = '$syncBlobScheme$cleanKey';
    bool matchesEntryPath(String candidate) {
      if (candidate == cleanPath) return true;
      if (previousPath != null && candidate == previousPath) return true;
      if (isOriginal &&
          previousThumbPath != null &&
          candidate == previousThumbPath) {
        return true;
      }
      return candidate.trim().toLowerCase() == virtualUri;
    }

    _cache.removeWhere((k, _) => matchesEntryPath(k.$1));
    _diskThumbProviderCache.removeWhere(
      (k, _) => matchesEntryPath(k.$1) || matchesEntryPath(k.$2),
    );
    try {
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache.evict(FileImage(File(cleanPath)));
      imageCache.evict(FileImage(File(virtualUri)));
      if (previousPath != null && previousPath != cleanPath) {
        imageCache.evict(FileImage(File(previousPath)));
      }
      if (isOriginal &&
          previousThumbPath != null &&
          previousThumbPath != cleanPath) {
        imageCache.evict(FileImage(File(previousThumbPath)));
      }
    } catch (_) {
      // 无 WidgetsBinding 的纯 Dart 环境下安全忽略。
    }
    syncBlobRevision.value += 1;
  }

  static String? cachedSyncBlobPath(
    String blobKeyOrSha, {
    bool preferOriginal = false,
  }) {
    final cleanKey = blobKeyOrSha.trim().toLowerCase();
    if (cleanKey.isEmpty) return null;
    if (preferOriginal) {
      return _syncBlobOriginalPathByKey[cleanKey] ??
          _syncBlobThumbPathByKey[cleanKey] ??
          _diskThumbPathBySha256[cleanKey];
    }
    return _syncBlobThumbPathByKey[cleanKey] ??
        _syncBlobOriginalPathByKey[cleanKey] ??
        _diskThumbPathBySha256[cleanKey];
  }

  /// 将虚拟 `sync://blob/<key>` 解析为真实本地已缓存文件路径；未落盘时返回原 URI。
  static String resolveEffectivePath(
    String rawPath, {
    bool preferOriginal = false,
  }) {
    final blobKey = extractSyncBlobKey(rawPath);
    if (blobKey == null) return rawPath;
    final resolved = cachedSyncBlobPath(
      blobKey,
      preferOriginal: preferOriginal,
    );
    return (resolved != null && resolved.isNotEmpty) ? resolved : rawPath;
  }

  static Future<void> notifyMissingSyncBlob(
    String virtualUri, {
    bool preferOriginal = false,
  }) async {
    final key = extractSyncBlobKey(virtualUri);
    if (key == null) return;
    onMissingSyncBlobRequested?.call(key);
    await onMissingSyncBlobRequestedWithTier?.call(key, preferOriginal);
  }

  static void registerDiskThumbnail(
    String sha256,
    String thumbPath, {
    PhotoDecodeTier? tier,
  }) {
    final normalizedKey = sha256.trim().toLowerCase();
    final normalizedPath = thumbPath.trim();
    if (normalizedKey.isEmpty || normalizedPath.isEmpty) return;
    final targetMap = tier == PhotoDecodeTier.scrubMicro
        ? _scrubDiskThumbPathBySha256
        : _diskThumbPathBySha256;
    targetMap.remove(normalizedKey);
    if (targetMap.length >= _maximumThumbEntries) {
      targetMap.remove(targetMap.keys.first);
    }
    targetMap[normalizedKey] = normalizedPath;
  }

  static String? cachedDiskThumbnailPath(
    String? sha256, {
    PhotoDecodeTier? tier,
  }) {
    if (sha256 == null) return null;
    final normalizedKey = sha256.trim().toLowerCase();
    if (normalizedKey.isEmpty) return null;
    final targetMap = tier == PhotoDecodeTier.scrubMicro
        ? _scrubDiskThumbPathBySha256
        : _diskThumbPathBySha256;
    final existing = targetMap.remove(normalizedKey);
    if (existing == null) return null;
    targetMap[normalizedKey] = existing;
    return existing;
  }

  /// 磁盘缩略图或同步缓存图读取失败、外部清理时，同步驱逐磁盘缩略图与同步图路径映射及关联 Provider 缓存，
  /// 确保本地同步缓存图损坏或被清理后能重新触发 `notifyMissingSyncBlob` 补拉。
  static void evictDiskThumbnail({String? sha256, String? thumbPath}) {
    _evictDiskThumbnailAndCollectSyncKeys(
      sha256: sha256,
      thumbPath: thumbPath,
    );
  }

  static Set<String> _evictDiskThumbnailAndCollectSyncKeys({
    String? sha256,
    String? thumbPath,
  }) {
    final evictedSyncKeys = <String>{};
    final evictedPaths = <String>{};
    final evictedVirtualUrisLower = <String>{};

    final rawSha = sha256?.trim();
    final normalizedSha = rawSha != null && rawSha.isNotEmpty
        ? (extractSyncBlobKey(rawSha) ?? rawSha.toLowerCase())
        : null;
    if (normalizedSha != null && normalizedSha.isNotEmpty) {
      final removedScrub = _scrubDiskThumbPathBySha256.remove(normalizedSha);
      if (removedScrub != null && removedScrub.isNotEmpty) {
        evictedPaths.add(removedScrub);
      }
      final removedDisk = _diskThumbPathBySha256.remove(normalizedSha);
      if (removedDisk != null && removedDisk.isNotEmpty) {
        evictedPaths.add(removedDisk);
      }
      final removedSyncThumb = _syncBlobThumbPathByKey.remove(normalizedSha);
      if (removedSyncThumb != null && removedSyncThumb.isNotEmpty) {
        evictedSyncKeys.add(normalizedSha);
        evictedPaths.add(removedSyncThumb);
      }
      final removedSyncOriginal =
          _syncBlobOriginalPathByKey.remove(normalizedSha);
      if (removedSyncOriginal != null && removedSyncOriginal.isNotEmpty) {
        evictedSyncKeys.add(normalizedSha);
        evictedPaths.add(removedSyncOriginal);
      }
      evictedVirtualUrisLower.add('$syncBlobScheme$normalizedSha');
    }

    final normalizedPath = thumbPath?.trim();
    if (normalizedPath != null && normalizedPath.isNotEmpty) {
      evictedPaths.add(normalizedPath);
      final pathSyncKey = extractSyncBlobKey(normalizedPath);
      if (pathSyncKey != null && pathSyncKey.isNotEmpty) {
        evictedVirtualUrisLower.add('$syncBlobScheme$pathSyncKey');
      }
      _diskThumbPathBySha256.removeWhere((_, path) => path == normalizedPath);
      _scrubDiskThumbPathBySha256.removeWhere(
        (_, path) => path == normalizedPath,
      );
      _syncBlobThumbPathByKey.removeWhere((key, path) {
        if (path == normalizedPath) {
          evictedSyncKeys.add(key);
          evictedVirtualUrisLower.add('$syncBlobScheme$key');
          return true;
        }
        return false;
      });
      _syncBlobOriginalPathByKey.removeWhere((key, path) {
        if (path == normalizedPath) {
          evictedSyncKeys.add(key);
          evictedVirtualUrisLower.add('$syncBlobScheme$key');
          return true;
        }
        return false;
      });
    }

    if (evictedPaths.isNotEmpty || evictedVirtualUrisLower.isNotEmpty) {
      bool matchesEvicted(String candidate) {
        if (evictedPaths.contains(candidate)) return true;
        if (evictedVirtualUrisLower.isNotEmpty &&
            evictedVirtualUrisLower.contains(candidate.trim().toLowerCase())) {
          return true;
        }
        return false;
      }

      _diskThumbProviderCache.removeWhere(
        (key, _) => matchesEvicted(key.$1) || matchesEvicted(key.$2),
      );
      _cache.removeWhere((key, _) => matchesEvicted(key.$1));
    }

    return evictedSyncKeys;
  }

  static ImageProvider<Object> resolveBase(
    String path, {
    bool preferOriginal = false,
  }) {
    final blobKey = extractSyncBlobKey(path);
    final effective = resolveEffectivePath(
      path,
      preferOriginal: preferOriginal,
    );
    if (effective.startsWith('assets/')) {
      return AssetImage(effective);
    }
    if (effective.startsWith(syncBlobScheme)) {
      return FirstFrameImageProvider(effective, preferOriginal: preferOriginal);
    }
    if (preferOriginal &&
        blobKey != null &&
        !hasCachedSyncBlobOriginal(blobKey)) {
      notifyMissingSyncBlob(path, preferOriginal: true);
    }
    return FileImage(File(effective));
  }

  static const List<int> microGridBuckets = <int>[240, 360, 480];

  /// 平板高密度 5–12 列微网格离散降采样像素桶，避免 6/8 列同屏解码击穿 `ImageCache`。
  static const List<int> denseMicroGridBuckets = <int>[160, 200, 240, 320];

  /// V10.0 共享标准网格离散像素解码桶：
  /// - 2/3/4 列（或未传 [columns]）严格收敛到 `[240, 360, 480]`，切列与双指缩放 100% 命中缓存零回归；
  /// - 平板 6/8 列（`columns >= 5`）自动收敛到高密度降采样桶 `[160, 200, 240, 320]`，防止内存击穿 `ImageCache`。
  static int microGridBucketWidth(
    double logicalScreenWidth,
    double devicePixelRatio, {
    int? columns,
  }) {
    final width = logicalScreenWidth.isNaN || devicePixelRatio.isNaN
        ? 0.0
        : logicalScreenWidth * devicePixelRatio;
    final safeWidth = width.isNaN || !width.isFinite || width < 0.0
        ? 0.0
        : width;
    if (columns != null && columns >= 5) {
      final int effectiveColumns = columns.clamp(5, 12);
      final double rawDense = (safeWidth / effectiveColumns) * 1.1;
      for (final bucket in denseMicroGridBuckets) {
        if (rawDense <= bucket) return bucket;
      }
      return denseMicroGridBuckets.last;
    }
    final double raw = safeWidth / 3.0;
    for (final bucket in microGridBuckets) {
      if (raw <= bucket) return bucket;
    }
    return microGridBuckets.last;
  }

  static int _resolveWidthForTier(
    PhotoDecodeTier tier,
    double logicalScreenWidth,
    double devicePixelRatio, {
    int? columns,
  }) {
    if (tier == PhotoDecodeTier.scrubMicro) {
      return 120;
    }
    if (tier == PhotoDecodeTier.microGrid) {
      return microGridBucketWidth(
        logicalScreenWidth,
        devicePixelRatio,
        columns: columns,
      );
    }
    final width = logicalScreenWidth.isNaN || devicePixelRatio.isNaN
        ? 0.0
        : logicalScreenWidth * devicePixelRatio;
    final safeWidth = width.isNaN || !width.isFinite || width < 0.0
        ? 0.0
        : width;
    if (tier == PhotoDecodeTier.viewerFit) {
      final double maxCap = logicalScreenWidth >= 600.0 ? 1600.0 : 1280.0;
      return (safeWidth * 1.0).clamp(720.0, maxCap).round();
    }
    final (scale, minimum, maximum) = switch (tier) {
      PhotoDecodeTier.scrubMicro => (1 / 4, 120.0, 120.0),
      PhotoDecodeTier.microGrid => (1 / 3, 240.0, 480.0),
      PhotoDecodeTier.editorialCard => (1.0, 480.0, 1080.0),
      PhotoDecodeTier.polaroidStage => (0.5, 520.0, 960.0),
      PhotoDecodeTier.fullHero => (1.0, 720.0, 1440.0),
      PhotoDecodeTier.viewerFit => (1.0, 720.0, 1600.0),
      PhotoDecodeTier.fullZoomable => (2.2, 1080.0, 2600.0),
    };
    return (safeWidth * scale).clamp(minimum, maximum).round();
  }

  static bool _tierPrefersOriginal(PhotoDecodeTier tier) =>
      tier == PhotoDecodeTier.fullHero ||
      tier == PhotoDecodeTier.viewerFit ||
      tier == PhotoDecodeTier.fullZoomable;

  static ImageProvider _provider(
    String assetPath,
    int width, {
    bool firstFrameOnly = false,
    bool preferOriginal = false,
    bool isHighResViewer = false,
  }) {
    final blobKey = extractSyncBlobKey(assetPath);
    final effectivePath = resolveEffectivePath(
      assetPath,
      preferOriginal: preferOriginal,
    );
    // Resolve pending blobs before opening a file and leave them out of the LRU.
    if (effectivePath.startsWith(syncBlobScheme)) {
      return FirstFrameImageProvider(
        effectivePath,
        targetWidth: width,
        targetHeight: width * 2,
        preferOriginal: preferOriginal,
      );
    }
    if (preferOriginal &&
        blobKey != null &&
        !hasCachedSyncBlobOriginal(blobKey)) {
      notifyMissingSyncBlob(assetPath, preferOriginal: true);
    }
    final key = (effectivePath, width, firstFrameOnly, preferOriginal);
    final existing = _cache.remove(key);
    if (existing != null) {
      _cache[key] = existing;
      if (isHighResViewer) {
        _highResTracked[existing] = (
          rawAssetPath: assetPath,
          effectivePath: effectivePath,
          isDiskThumb: false,
          cacheMapKey: key,
        );
      }
      return existing;
    }
    late final ImageProvider provider;
    if (firstFrameOnly) {
      provider = FirstFrameImageProvider(
        effectivePath,
        targetWidth: width,
        targetHeight: width * 2,
        preferOriginal: preferOriginal,
      );
    } else {
      final evictCallbacks = <void Function(ImageConfiguration)?>[null];
      final resized = ResizeImage(
        _GatedImageProvider(
          effectivePath,
          preferOriginal: preferOriginal,
          onEvictCacheKey: (config) => evictCallbacks[0]?.call(config),
        ),
        width: width,
        height: width * 2,
        policy: ResizeImagePolicy.fit,
      );
      evictCallbacks[0] = (ImageConfiguration config) {
        try {
          final keyFuture = resized.obtainKey(config);
          if (keyFuture is SynchronousFuture<ResizeImageKey>) {
            keyFuture.then((k) {
              try {
                PaintingBinding.instance.imageCache.evict(k, includeLive: true);
              } catch (_) {}
            });
          } else {
            unawaited(
              keyFuture.then<void>(
                (k) {
                  try {
                    PaintingBinding.instance.imageCache.evict(
                      k,
                      includeLive: true,
                    );
                  } catch (_) {}
                },
                onError: (Object _) {},
              ),
            );
          }
        } catch (_) {}
      };
      provider = resized;
    }
    if (_cache.length >= _maximumProviders) {
      final evictedKey = _cache.keys.first;
      final evictedProvider = _cache.remove(evictedKey);
      if (evictedProvider != null) {
        _highResTracked.remove(evictedProvider);
      }
    }
    _cache[key] = provider;
    if (isHighResViewer) {
      _highResTracked[provider] = (
        rawAssetPath: assetPath,
        effectivePath: effectivePath,
        isDiskThumb: false,
        cacheMapKey: key,
      );
    }
    return provider;
  }

  static void setFastFlingDecodeLimit(bool fastFling) {
    _PhotoDecodeGate.instance.setFastFlingMode(fastFling);
  }

  @visibleForTesting
  static int get debugActiveDecodeCount => _PhotoDecodeGate.instance._activeCount;

  @visibleForTesting
  static int get debugMaxObservedActiveDecodeCount =>
      _PhotoDecodeGate.instance._maxObservedActiveCount;

  @visibleForTesting
  static int get debugQueuedDecodeCount =>
      _PhotoDecodeGate.instance._waiters.length;

  @visibleForTesting
  static int get debugCancelledDecodeCount =>
      _PhotoDecodeGate.instance._cancelledCount;

  @visibleForTesting
  static ({int removedProviders, int evictedImageCacheEntries})
  get debugLastHighResReleaseStats => _lastHighResReleaseStats;

  @visibleForTesting
  static void resetDecodeGateForTesting() {
    debugBeforeDecodeHook = null;
    _PhotoDecodeGate.instance.resetForTesting();
  }

  static List<
    ({
      ImageProvider provider,
      ({
        String rawAssetPath,
        String effectivePath,
        bool isDiskThumb,
        Object cacheMapKey,
      })
      meta,
    })
  >
  _takeMatchingHighResEntries({Iterable<String>? assetPaths}) {
    final Set<String>? filterSet = assetPaths?.map((e) => e.trim()).toSet();
    final matched =
        <
          ({
            ImageProvider provider,
            ({
              String rawAssetPath,
              String effectivePath,
              bool isDiskThumb,
              Object cacheMapKey,
            })
            meta,
          })
        >[];
    final providers = _highResTracked.keys.toList(growable: false);
    for (final provider in providers) {
      final meta = _highResTracked[provider];
      if (meta == null) continue;
      if (filterSet != null &&
          filterSet.isNotEmpty &&
          !filterSet.contains(meta.rawAssetPath.trim()) &&
          !filterSet.contains(meta.effectivePath.trim())) {
        continue;
      }
      _highResTracked.remove(provider);
      if (meta.isDiskThumb) {
        _diskThumbProviderCache.remove(meta.cacheMapKey);
      } else {
        _cache.remove(meta.cacheMapKey);
      }
      matched.add((provider: provider, meta: meta));
    }
    return matched;
  }

  /// V12.0 M2 (`P-07`) 退出看图页/拼图工坊/放映室时按所有权精确驱逐高清大图位图缓存：
  /// 通过 `provider.obtainKey(configuration)` 获取真实的 `ResizeImageKey` / 缓存键执行 `imageCache.evict`，
  /// 严禁误伤首页与网格共享的 `editorialCard` / `microGrid` / `scrubMicro` 缩略图。
  static int releaseHighResViewerCache({
    Iterable<String>? assetPaths,
    ImageConfiguration configuration = ImageConfiguration.empty,
  }) {
    final matched = _takeMatchingHighResEntries(assetPaths: assetPaths);
    var evictedCount = 0;
    var evictedImageCacheCount = 0;
    for (final item in matched) {
      evictedCount++;
      final provider = item.provider;
      try {
        final imageCache = PaintingBinding.instance.imageCache;
        final keyFuture = provider.obtainKey(configuration);
        if (keyFuture is SynchronousFuture<Object>) {
          keyFuture.then((actualKey) {
            if (imageCache.evict(actualKey, includeLive: true)) {
              evictedImageCacheCount++;
            }
          });
        } else {
          unawaited(
            keyFuture.then<void>(
              (actualKey) {
                try {
                  imageCache.evict(actualKey, includeLive: true);
                } catch (_) {}
              },
              onError: (Object _) {},
            ),
          );
        }
        if (imageCache.evict(provider, includeLive: true)) {
          evictedImageCacheCount++;
        }
      } catch (_) {}
    }
    _lastHighResReleaseStats = (
      removedProviders: evictedCount,
      evictedImageCacheEntries: evictedImageCacheCount,
    );
    return evictedCount;
  }

  /// 异步精确等待全部 `obtainKey` 完成并执行 `ImageCache.evict`，返回精准释放统计（供验收测试使用）。
  static Future<({int removedProviders, int evictedImageCacheEntries})>
  releaseHighResViewerCacheAsync({
    Iterable<String>? assetPaths,
    ImageConfiguration configuration = ImageConfiguration.empty,
  }) async {
    final matched = _takeMatchingHighResEntries(assetPaths: assetPaths);
    var evictedCount = 0;
    var evictedImageCacheCount = 0;
    for (final item in matched) {
      evictedCount++;
      final provider = item.provider;
      try {
        final imageCache = PaintingBinding.instance.imageCache;
        final actualKey = await provider.obtainKey(configuration);
        if (imageCache.evict(actualKey, includeLive: true)) {
          evictedImageCacheCount++;
        } else if (imageCache.evict(provider, includeLive: true)) {
          evictedImageCacheCount++;
        }
      } catch (_) {}
    }
    _lastHighResReleaseStats = (
      removedProviders: evictedCount,
      evictedImageCacheEntries: evictedImageCacheCount,
    );
    return _lastHighResReleaseStats;
  }

  static void clearProviderCache({bool clearImageCache = false}) {
    _cache.clear();
    _diskThumbProviderCache.clear();
    _highResTracked.clear();
    _diskThumbPathBySha256.clear();
    _scrubDiskThumbPathBySha256.clear();
    _syncBlobThumbPathByKey.clear();
    _syncBlobOriginalPathByKey.clear();
    if (clearImageCache) {
      try {
        final imageCache = PaintingBinding.instance.imageCache;
        imageCache.clear();
        imageCache.clearLiveImages();
      } catch (_) {
        // 无 WidgetsBinding 的纯 Dart 环境下安全忽略。
      }
    }
  }

  static ImageProvider forTier(
    String assetPath, {
    required PhotoDecodeTier tier,
    required double logicalScreenWidth,
    required double devicePixelRatio,
    int? columns,
  }) => _provider(
    assetPath,
    _resolveWidthForTier(
      tier,
      logicalScreenWidth,
      devicePixelRatio,
      columns: columns,
    ),
    preferOriginal: _tierPrefersOriginal(tier),
    isHighResViewer: _tierPrefersOriginal(tier),
  );

  /// 网格与叠牌封面专用：当 [isAnimated] 为 true 时强制走 [FirstFrameImageProvider]
  /// 锁定首帧静图并纳入 LRU 缓存；静态图在中/小图档位若命中内存注册的磁盘缩略图（零同步 stat IO）
  /// 则优先异步读取磁盘缩略图并在失效时自动驱逐回退原图，否则走限流静图 [ResizeImage]。
  static ImageProvider stillForTier(
    String assetPath, {
    required PhotoDecodeTier tier,
    required double logicalScreenWidth,
    required double devicePixelRatio,
    bool isAnimated = false,
    String? diskThumbnailPath,
    String? sha256,
    int? columns,
  }) {
    final width = _resolveWidthForTier(
      tier,
      logicalScreenWidth,
      devicePixelRatio,
      columns: columns,
    );
    final bool preferOriginal = _tierPrefersOriginal(tier);
    final bool isHighResViewer = preferOriginal;
    final effectiveAssetPath = resolveEffectivePath(
      assetPath,
      preferOriginal: preferOriginal,
    );
    if (!isAnimated) {
      final preferredThumb = _resolvePreferredDiskThumbPath(
        tier: tier,
        diskThumbnailPath: diskThumbnailPath,
        sha256: sha256 ?? extractSyncBlobKey(assetPath),
      );
      if (preferredThumb != null && preferredThumb != effectiveAssetPath) {
        return _diskThumbProvider(
          rawAssetPath: assetPath,
          thumbPath: preferredThumb,
          fallbackPath: effectiveAssetPath,
          width: width,
          sha256: sha256 ?? extractSyncBlobKey(assetPath),
          isHighResViewer: isHighResViewer,
        );
      }
      return _provider(
        assetPath,
        width,
        preferOriginal: preferOriginal,
        isHighResViewer: isHighResViewer,
      );
    }
    return _provider(
      assetPath,
      width,
      firstFrameOnly: true,
      preferOriginal: preferOriginal,
      isHighResViewer: isHighResViewer,
    );
  }

  static ImageProvider _diskThumbProvider({
    required String rawAssetPath,
    required String thumbPath,
    required String fallbackPath,
    required int width,
    String? sha256,
    bool isHighResViewer = false,
  }) {
    final key = (thumbPath, fallbackPath, width, isHighResViewer);
    final existing = _diskThumbProviderCache.remove(key);
    if (existing != null) {
      _diskThumbProviderCache[key] = existing;
      if (isHighResViewer) {
        _highResTracked[existing] = (
          rawAssetPath: rawAssetPath,
          effectivePath: fallbackPath,
          isDiskThumb: true,
          cacheMapKey: key,
        );
      }
      return existing;
    }
    final provider = _DiskThumbnailImageProvider(
      thumbPath: thumbPath,
      fallbackPath: fallbackPath,
      targetWidth: width,
      targetHeight: width * 2,
      sha256: sha256,
    );
    if (_diskThumbProviderCache.length >= _maximumProviders) {
      final evictedKey = _diskThumbProviderCache.keys.first;
      final evictedProvider = _diskThumbProviderCache.remove(evictedKey);
      if (evictedProvider != null) {
        _highResTracked.remove(evictedProvider);
      }
    }
    _diskThumbProviderCache[key] = provider;
    if (isHighResViewer) {
      _highResTracked[provider] = (
        rawAssetPath: rawAssetPath,
        effectivePath: fallbackPath,
        isDiskThumb: true,
        cacheMapKey: key,
      );
    }
    return provider;
  }

  static String? _resolvePreferredDiskThumbPath({
    required PhotoDecodeTier tier,
    String? diskThumbnailPath,
    String? sha256,
  }) {
    final bool eligibleTier =
        tier == PhotoDecodeTier.scrubMicro ||
        tier == PhotoDecodeTier.microGrid ||
        tier == PhotoDecodeTier.editorialCard ||
        tier == PhotoDecodeTier.polaroidStage;
    if (!eligibleTier) {
      return null;
    }
    final normalizedSha = sha256?.trim().toLowerCase();
    if (tier == PhotoDecodeTier.scrubMicro &&
        normalizedSha != null &&
        normalizedSha.isNotEmpty) {
      final scrubCached = cachedDiskThumbnailPath(
        normalizedSha,
        tier: PhotoDecodeTier.scrubMicro,
      );
      if (scrubCached != null &&
          scrubCached.isNotEmpty &&
          !scrubCached.startsWith('assets/')) {
        return scrubCached;
      }
    }
    final explicit = diskThumbnailPath?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      if (normalizedSha != null && normalizedSha.isNotEmpty) {
        registerDiskThumbnail(normalizedSha, explicit);
      }
      if (!explicit.startsWith('assets/')) {
        return explicit;
      }
    }
    if (normalizedSha != null && normalizedSha.isNotEmpty) {
      final cached = cachedDiskThumbnailPath(normalizedSha);
      if (cached != null &&
          cached.isNotEmpty &&
          !cached.startsWith('assets/')) {
        return cached;
      }
    }
    return null;
  }

  /// V12.0 M2 (`P-04`) 高速甩滑专用 120px 极速微缩层，停稳后切回 [sharedGridTile]。
  static ImageProvider scrubMicroTile(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
    bool isAnimated = false,
    String? diskThumbnailPath,
    String? sha256,
  }) => stillForTier(
    assetPath,
    tier: PhotoDecodeTier.scrubMicro,
    logicalScreenWidth: logicalScreenWidth,
    devicePixelRatio: devicePixelRatio,
    isAnimated: isAnimated,
    diskThumbnailPath: diskThumbnailPath,
    sha256: sha256,
  );

  /// 从已有网格缩略图 [ImageProvider] 提取离散像素桶宽（仅限 120–480px，
  /// 避免画报等高分辨率 Provider 误用于胶片微缩导航条）。
  static int? extractGridThumbWidth(ImageProvider? provider) {
    final int? width = switch (provider) {
      ResizeImage(:final int? width) => width,
      FirstFrameImageProvider(:final int? targetWidth) => targetWidth,
      _DiskThumbnailImageProvider(:final int targetWidth) => targetWidth,
      _ => null,
    };
    if (width == null || width < 120 || width > 480) return null;
    return width;
  }

  /// 按已知网格离散桶宽复用与 [sharedGridTile] 完全一致的缓存键。
  static ImageProvider stillForExactGridWidth(
    String assetPath, {
    required int width,
    bool isAnimated = false,
    String? diskThumbnailPath,
    String? sha256,
  }) {
    final safeWidth = width.clamp(120, 480);
    final effectiveAssetPath = resolveEffectivePath(
      assetPath,
      preferOriginal: false,
    );
    if (!isAnimated) {
      final preferredThumb = _resolvePreferredDiskThumbPath(
        tier: PhotoDecodeTier.microGrid,
        diskThumbnailPath: diskThumbnailPath,
        sha256: sha256 ?? extractSyncBlobKey(assetPath),
      );
      if (preferredThumb != null && preferredThumb != effectiveAssetPath) {
        return _diskThumbProvider(
          rawAssetPath: assetPath,
          thumbPath: preferredThumb,
          fallbackPath: effectiveAssetPath,
          width: safeWidth,
          sha256: sha256 ?? extractSyncBlobKey(assetPath),
          isHighResViewer: false,
        );
      }
      return _provider(
        assetPath,
        safeWidth,
        preferOriginal: false,
        isHighResViewer: false,
      );
    }
    return _provider(
      assetPath,
      safeWidth,
      firstFrameOnly: true,
      preferOriginal: false,
      isHighResViewer: false,
    );
  }

  /// V10.0 共享标准网格缩略图入口：
  /// 传入整屏 [logicalScreenWidth] 与 [devicePixelRatio]，在 2 列 / 3 列 / 4 列及月视图之间
  /// 100% 复用同一离散标准像素桶，彻底消除双指段落缩放切列时的重解码卡顿与闪烁；
  /// 传入平板高密度 [columns]（>= 5）时自动降采样以保护 `ImageCache` 预算。
  static ImageProvider sharedGridTile(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
    bool isAnimated = false,
    String? diskThumbnailPath,
    String? sha256,
    int? columns,
  }) => stillForTier(
    assetPath,
    tier: PhotoDecodeTier.microGrid,
    logicalScreenWidth: logicalScreenWidth,
    devicePixelRatio: devicePixelRatio,
    isAnimated: isAnimated,
    diskThumbnailPath: diskThumbnailPath,
    sha256: sha256,
    columns: columns,
  );

  static ImageProvider thumbnail(String assetPath, {required int cacheWidth}) =>
      _provider(assetPath, cacheWidth.clamp(240, 1200));

  static ImageProvider cover(String assetPath, {required int cacheWidth}) =>
      _provider(assetPath, cacheWidth.clamp(600, 1800));

  /// 为平板/大屏动态设置全局 `ImageCache` 预算，减少 6/8 列同时在屏时的纹理反复淘汰重载。
  static void configureImageCacheBudget({required bool isTablet}) {
    try {
      final imageCache = PaintingBinding.instance.imageCache;
      if (isTablet) {
        if (imageCache.maximumSizeBytes < 200 * 1024 * 1024) {
          imageCache.maximumSizeBytes = 200 * 1024 * 1024;
        }
        if (imageCache.maximumSize < 400) {
          imageCache.maximumSize = 400;
        }
      }
    } catch (_) {
      // 无 WidgetsBinding 的纯 Dart 测试环境下安全忽略。
    }
  }

  /// 1x 看图与邻页预热默认档位（V11.2）：走 [PhotoDecodeTier.viewerFit]（平板上限 1600 / 手机 1280），
  /// 将单张纹理显存降低 60%+；双指缩放超过 1.35x 时按需升档 [fullZoomable]。
  static ImageProvider fullScreen(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
  }) => forTier(
    assetPath,
    tier: PhotoDecodeTier.viewerFit,
    logicalScreenWidth: logicalScreenWidth,
    devicePixelRatio: devicePixelRatio,
  );

  /// 双指高清放大（`scale > 1.35`）专用高分辨率档位（`fullZoomable`，最高 2600px）。
  static ImageProvider fullZoomable(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
  }) => forTier(
    assetPath,
    tier: PhotoDecodeTier.fullZoomable,
    logicalScreenWidth: logicalScreenWidth,
    devicePixelRatio: devicePixelRatio,
  );

  /// 全屏暂停动图、Hero 转场或明信片导出专用首帧静图入口。
  static ImageProvider stillFullScreen(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
    PhotoDecodeTier tier = PhotoDecodeTier.viewerFit,
  }) => _provider(
    assetPath,
    _resolveWidthForTier(
      tier,
      logicalScreenWidth,
      devicePixelRatio,
    ),
    firstFrameOnly: true,
    preferOriginal: true,
    isHighResViewer: true,
  );
}
