import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../services/vault_service.dart';

/// 暗室纯内存解密图片提供器：
/// 直接从原生 `VaultService.readVaultImageBytes` 获取解密后的内存字节流并通过
/// [ui.ImmutableBuffer.fromUint8List] 解码，全程零明文落盘。
///
/// 安全保障：
/// 1. 自定义受保护 [ImageStreamCompleter]，监听 `onDisposed()`，彻底杜绝切后台清缓存卸载瞬间
///    抛出未捕获 `StateError: Stream has been disposed`；
/// 2. 绑定 [sessionEpoch]、可选 [isSessionValid] 与 [VaultService.activeSessionVersion] 双重守卫，
///    一旦切后台锁定或切换模式，在途挂起解码返回的明文帧立即 `dispose()` 丢弃、绝不进入渲染树或缓存；
/// 3. 解码或失败退出前在 `finally` 中对解密所得明文 `Uint8List` 执行 `fillRange(0, length, 0)` 内存归零。
@immutable
class VaultDecryptedImageProvider
    extends ImageProvider<VaultDecryptedImageProvider> {
  const VaultDecryptedImageProvider({
    required this.vaultFileName,
    this.maxDimension,
    this.allowAnimated = false,
    this.sessionEpoch = 0,
    this.scale = 1.0,
    this.service,
    this.isSessionValid,
  });

  final String vaultFileName;
  final int? maxDimension;
  final bool allowAnimated;
  final int sessionEpoch;
  final double scale;
  final VaultService? service;

  /// 可选实时会话有效校验回调（由 `VaultStore.imageProviderFor` 自动注入）。
  final bool Function()? isSessionValid;

  VaultService get _resolvedService => service ?? VaultService.instance;

  @override
  Future<VaultDecryptedImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) {
    return SynchronousFuture<VaultDecryptedImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    VaultDecryptedImageProvider key,
    ImageDecoderCallback decode,
  ) {
    InformationCollector? collector;
    assert(() {
      collector = () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<VaultDecryptedImageProvider>('Image key', key),
      ];
      return true;
    }());

    final resolvedService = key._resolvedService;
    final capturedServiceVersion = resolvedService.activeSessionVersion;

    bool checkSessionStillValid() {
      if (resolvedService.activeSessionVersion != capturedServiceVersion) {
        return false;
      }
      final validator = key.isSessionValid;
      if (validator != null && !validator()) {
        return false;
      }
      return true;
    }

    if (key.allowAnimated) {
      return _GuardedVaultAnimatedStreamCompleter(
        key: key,
        service: resolvedService,
        decode: decode,
        isSessionStillValid: checkSessionStillValid,
        informationCollector: collector,
      );
    }

    return _GuardedVaultStillStreamCompleter(
      key: key,
      service: resolvedService,
      isSessionStillValid: checkSessionStillValid,
      informationCollector: collector,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VaultDecryptedImageProvider &&
        other.vaultFileName == vaultFileName &&
        other.maxDimension == maxDimension &&
        other.allowAnimated == allowAnimated &&
        other.sessionEpoch == sessionEpoch &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(
    vaultFileName,
    maxDimension,
    allowAnimated,
    sessionEpoch,
    scale,
  );

  @override
  String toString() =>
      '${objectRuntimeType(this, 'VaultDecryptedImageProvider')}('
      'maxDimension: $maxDimension, allowAnimated: $allowAnimated, '
      'sessionEpoch: $sessionEpoch, scale: $scale)';
}

/// 静态单帧暗室图像流完成器：具备 `onDisposed` 守卫、会话 epoch 校验与明文字节归零。
class _GuardedVaultStillStreamCompleter extends ImageStreamCompleter {
  _GuardedVaultStillStreamCompleter({
    required this.key,
    required this.service,
    required this.isSessionStillValid,
    this.informationCollector,
  }) {
    unawaited(_load());
  }

  final VaultDecryptedImageProvider key;
  final VaultService service;
  final bool Function() isSessionStillValid;
  final InformationCollector? informationCollector;

  bool _disposed = false;

  @override
  void onDisposed() {
    _disposed = true;
    super.onDisposed();
  }

  bool get _canDeliver => !_disposed && isSessionStillValid();

  Future<void> _load() async {
    Uint8List? bytes;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.FrameInfo? frame;
    var delivered = false;
    try {
      if (!_canDeliver) {
        _evictFromCache();
        return;
      }
      bytes = await service.readVaultImageBytes(
        vaultFileName: key.vaultFileName,
        maxDimension: key.maxDimension,
        allowAnimated: false,
      );
      if (!_canDeliver) {
        _evictFromCache();
        return;
      }
      if (bytes == null || bytes.isEmpty) {
        throw StateError('Vault image bytes unavailable.');
      }
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      _zeroOutBytes(bytes);
      bytes = null;
      if (!_canDeliver) {
        _evictFromCache();
        return;
      }
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      codec = await descriptor.instantiateCodec();
      frame = await codec.getNextFrame();
      if (!_canDeliver) {
        frame.image.dispose();
        frame = null;
        _evictFromCache();
        return;
      }
      final imageInfo = ImageInfo(
        image: frame.image,
        scale: key.scale,
        debugLabel: 'VaultImageStill(epoch:${key.sessionEpoch})',
      );
      frame = null;
      if (_canDeliver) {
        setImage(imageInfo);
        delivered = true;
      } else {
        imageInfo.dispose();
        _evictFromCache();
      }
    } catch (exception, stack) {
      _evictFromCache();
      if (!_disposed && isSessionStillValid()) {
        reportError(
          context: ErrorDescription('resolving a vault image frame'),
          exception: exception,
          stack: stack,
          informationCollector: informationCollector,
        );
      }
    } finally {
      if (!delivered && frame != null) {
        frame.image.dispose();
      }
      _zeroOutBytes(bytes);
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  void _evictFromCache() {
    scheduleMicrotask(() {
      try {
        PaintingBinding.instance.imageCache.evict(key);
      } catch (_) {}
    });
  }
}

/// 动图多帧暗室图像流完成器：同样具备 `onDisposed` 守卫、会话 epoch 校验与明文字节归零。
class _GuardedVaultAnimatedStreamCompleter extends ImageStreamCompleter {
  _GuardedVaultAnimatedStreamCompleter({
    required this.key,
    required this.service,
    required this.decode,
    required this.isSessionStillValid,
    this.informationCollector,
  }) {
    unawaited(_load());
  }

  final VaultDecryptedImageProvider key;
  final VaultService service;
  final ImageDecoderCallback decode;
  final bool Function() isSessionStillValid;
  final InformationCollector? informationCollector;

  bool _disposed = false;
  ui.Codec? _codec;
  Timer? _frameTimer;
  ui.FrameInfo? _pendingFrame;

  @override
  void onDisposed() {
    _disposed = true;
    _frameTimer?.cancel();
    _frameTimer = null;
    _pendingFrame?.image.dispose();
    _pendingFrame = null;
    _codec?.dispose();
    _codec = null;
    super.onDisposed();
  }

  bool get _canDeliver => !_disposed && isSessionStillValid();

  Future<void> _load() async {
    Uint8List? bytes;
    ui.ImmutableBuffer? buffer;
    ui.Codec? localCodec;
    try {
      if (!_canDeliver) {
        _evictFromCache();
        return;
      }
      bytes = await service.readVaultImageBytes(
        vaultFileName: key.vaultFileName,
        maxDimension: key.maxDimension,
        allowAnimated: true,
      );
      if (!_canDeliver) {
        _evictFromCache();
        return;
      }
      if (bytes == null || bytes.isEmpty) {
        throw StateError('Vault image bytes unavailable.');
      }
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      _zeroOutBytes(bytes);
      bytes = null;
      if (!_canDeliver) {
        _evictFromCache();
        return;
      }
      localCodec = await decode(buffer);
      buffer = null; // decode 成功接管 buffer
      if (!_canDeliver) {
        localCodec.dispose();
        localCodec = null;
        _evictFromCache();
        return;
      }
      _codec = localCodec;
      localCodec = null;
      await _decodeAndEmitNextFrame();
    } catch (exception, stack) {
      _evictFromCache();
      if (!_disposed && isSessionStillValid()) {
        reportError(
          context: ErrorDescription('resolving a vault animated image'),
          exception: exception,
          stack: stack,
          informationCollector: informationCollector,
        );
      }
    } finally {
      _zeroOutBytes(bytes);
      localCodec?.dispose();
      buffer?.dispose();
    }
  }

  Future<void> _decodeAndEmitNextFrame() async {
    final codec = _codec;
    if (codec == null || !_canDeliver) {
      _evictFromCache();
      return;
    }
    ui.FrameInfo? frame;
    try {
      frame = await codec.getNextFrame();
    } catch (exception, stack) {
      _evictFromCache();
      if (!_disposed && isSessionStillValid()) {
        reportError(
          context: ErrorDescription('decoding next vault image frame'),
          exception: exception,
          stack: stack,
          informationCollector: informationCollector,
        );
      }
      return;
    }
    if (!_canDeliver) {
      frame.image.dispose();
      _evictFromCache();
      return;
    }
    final duration = frame.duration;
    final imageInfo = ImageInfo(
      image: frame.image,
      scale: key.scale,
      debugLabel: 'VaultImageAnimated(epoch:${key.sessionEpoch})',
    );
    setImage(imageInfo);

    if (codec.frameCount <= 1) {
      codec.dispose();
      if (identical(_codec, codec)) {
        _codec = null;
      }
      return;
    }

    final delay = duration <= Duration.zero
        ? const Duration(milliseconds: 100)
        : duration;
    _frameTimer?.cancel();
    _frameTimer = Timer(delay, () {
      _frameTimer = null;
      if (_canDeliver && hasListeners) {
        unawaited(_decodeAndEmitNextFrame());
      }
    });
  }

  void _evictFromCache() {
    scheduleMicrotask(() {
      try {
        PaintingBinding.instance.imageCache.evict(key);
      } catch (_) {}
    });
  }
}

void _zeroOutBytes(Uint8List? bytes) {
  if (bytes == null || bytes.isEmpty) return;
  try {
    bytes.fillRange(0, bytes.length, 0);
  } catch (_) {
    // 若测试中传入只读 Uint8List 视图则安全跳过。
  }
}
