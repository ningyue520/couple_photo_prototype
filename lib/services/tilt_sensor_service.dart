import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Shares the native low-pass-filtered tilt input (and optional normalized Z-axis
/// gravity for face-down detection) across visible routes.
class TiltSensorService {
  TiltSensorService._();

  static final TiltSensorService instance = TiltSensorService._();
  static const String _channelName = 'couple_photo_prototype/tilt';
  static const MethodChannel _methodChannel = MethodChannel(_channelName);
  static const StandardMethodCodec _codec = StandardMethodCodec();

  final ValueNotifier<Offset> tilt = ValueNotifier<Offset>(Offset.zero);

  /// 归一化重力 Z 轴（范围 `[-1.0, 1.0]`，屏幕朝上 ≈ `+1.0`，屏幕朝下扣桌 ≈ `-1.0`）。
  final ValueNotifier<double> gravityZ = ValueNotifier<double>(1.0);
  bool _streamActive = false;
  int _listenerRefCount = 0;
  Offset? _rawTilt;
  Offset _neutral = Offset.zero;

  void attach() {
    _listenerRefCount++;
    if (_streamActive) return;
    _streamActive = true;

    ServicesBinding.instance.defaultBinaryMessenger.setMessageHandler(
      _channelName,
      (ByteData? message) async {
        if (!_streamActive || message == null) return null;
        try {
          final Object? event = _codec.decodeEnvelope(message);
          _handleRawEvent(event);
        } on PlatformException {
          _resetOnStreamError();
        } catch (_) {
          _resetOnStreamError();
        }
        return null;
      },
    );

    unawaited(_startPlatformStream());
  }

  Future<void> _startPlatformStream() async {
    try {
      await _methodChannel.invokeMethod<void>('listen');
    } on MissingPluginException {
      // 无原生传感器通道（如桌面或未注册桩的单元测试环境）静默降级，绝不向 FlutterError 抛出噪音。
      _cleanupPlatformHandler();
    } on PlatformException {
      _resetOnStreamError();
    } catch (_) {
      _resetOnStreamError();
    }
  }

  void _handleRawEvent(Object? event) {
    if (event is! List<Object?> || event.length < 2) return;
    final x = event[0];
    final y = event[1];
    if (x is! num || y is! num || !x.isFinite || !y.isFinite) return;
    _rawTilt = _clampTilt(Offset(x.toDouble(), y.toDouble()));
    _publishTilt();
    if (event.length >= 3) {
      final z = event[2];
      if (z is num && z.isFinite) {
        gravityZ.value = z.toDouble().clamp(-1.0, 1.0);
      }
    }
  }

  void _resetOnStreamError() {
    _rawTilt = null;
    gravityZ.value = 1.0;
    _publishTilt();
  }

  void _cleanupPlatformHandler() {
    _streamActive = false;
    ServicesBinding.instance.defaultBinaryMessenger.setMessageHandler(
      _channelName,
      null,
    );
  }

  void detach() {
    if (_listenerRefCount == 0) return;
    _listenerRefCount--;
    if (_listenerRefCount != 0) return;
    final wasActive = _streamActive;
    _cleanupPlatformHandler();
    if (wasActive) {
      unawaited(
        _methodChannel
            .invokeMethod<void>('cancel')
            .catchError((Object _) {}),
      );
    }
    _rawTilt = null;
    gravityZ.value = 1.0;
    _publishTilt();
  }

  /// 测试环境注入模拟归一化重力 Z 轴（`<= -0.75` 表示屏幕朝下扣桌）。
  @visibleForTesting
  void debugInjectGravityZ(double z) {
    gravityZ.value = z.clamp(-1.0, 1.0);
  }

  void calibrateNeutral() {
    final current = _rawTilt;
    if (current == null) return;
    _neutral = current;
    _publishTilt();
  }

  void resetCalibration() {
    _neutral = Offset.zero;
    _publishTilt();
  }

  void _publishTilt() {
    final current = _rawTilt;
    tilt.value = current == null ? Offset.zero : _clampTilt(current - _neutral);
  }

  Offset _clampTilt(Offset value) =>
      Offset(value.dx.clamp(-1.0, 1.0), value.dy.clamp(-1.0, 1.0));
}

/// 暗室物理级「扣桌翻转秒锁」监测器：
/// - 监听归一化重力 Z 轴（默认绑定 [TiltSensorService.instance.gravityZ]，支持测试注入）；
/// - 仅当屏幕朝下扣桌（`z <= faceDownThreshold`，默认 `-0.75`）连续保持超过 [holdDuration]（默认 `400ms`），
///   且 [isEnabled] 返回 `true` 时触发一次 [onFaceDownLock]；
/// - 中途翻正（`z > releaseThreshold`，默认 `-0.55`）即刻取消计时器并重置状态，杜绝误锁。
class FaceDownLockMonitor {
  FaceDownLockMonitor({
    required this.isEnabled,
    required this.onFaceDownLock,
    this.gravityZListenable,
    this.holdDuration = const Duration(milliseconds: 400),
    this.faceDownThreshold = -0.75,
    this.releaseThreshold = -0.55,
    this.attachTiltService = true,
  });

  final bool Function() isEnabled;
  final VoidCallback onFaceDownLock;
  final ValueListenable<double>? gravityZListenable;
  final Duration holdDuration;
  final double faceDownThreshold;
  final double releaseThreshold;
  final bool attachTiltService;

  Timer? _holdTimer;
  bool _started = false;
  bool _triggeredInCurrentFlip = false;
  late final ValueListenable<double> _source =
      gravityZListenable ?? TiltSensorService.instance.gravityZ;

  void start() {
    if (_started) return;
    _started = true;
    _triggeredInCurrentFlip = false;
    if (attachTiltService && gravityZListenable == null) {
      TiltSensorService.instance.attach();
    }
    _source.addListener(_onGravityZChanged);
    _onGravityZChanged();
  }

  void stop() {
    if (!_started) return;
    _started = false;
    _holdTimer?.cancel();
    _holdTimer = null;
    _source.removeListener(_onGravityZChanged);
    if (attachTiltService && gravityZListenable == null) {
      TiltSensorService.instance.detach();
    }
  }

  void _onGravityZChanged() {
    if (!_started) return;
    final z = _source.value;
    if (!isEnabled()) {
      _holdTimer?.cancel();
      _holdTimer = null;
      return;
    }
    if (z <= faceDownThreshold) {
      if (_triggeredInCurrentFlip || _holdTimer != null) return;
      _holdTimer = Timer(holdDuration, () {
        _holdTimer = null;
        if (!_started || !isEnabled()) return;
        if (_source.value <= faceDownThreshold && !_triggeredInCurrentFlip) {
          _triggeredInCurrentFlip = true;
          onFaceDownLock();
        }
      });
    } else if (z > releaseThreshold) {
      _holdTimer?.cancel();
      _holdTimer = null;
      _triggeredInCurrentFlip = false;
    }
  }
}
