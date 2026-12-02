import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Shares the native low-pass-filtered tilt input across visible routes.
class TiltSensorService {
  TiltSensorService._();

  static final TiltSensorService instance = TiltSensorService._();
  static const EventChannel _channel = EventChannel(
    'couple_photo_prototype/tilt',
  );

  final ValueNotifier<Offset> tilt = ValueNotifier<Offset>(Offset.zero);
  StreamSubscription<Object?>? _subscription;
  int _listenerRefCount = 0;
  Offset? _rawTilt;
  Offset _neutral = Offset.zero;

  void attach() {
    _listenerRefCount++;
    if (_subscription != null) return;

    _subscription = _channel.receiveBroadcastStream().listen(
      (Object? event) {
        if (event is! List<Object?> || event.length < 2) return;
        final x = event[0];
        final y = event[1];
        if (x is! num || y is! num || !x.isFinite || !y.isFinite) return;
        _rawTilt = _clampTilt(Offset(x.toDouble(), y.toDouble()));
        _publishTilt();
      },
      onError: (Object error) {
        _rawTilt = null;
        _publishTilt();
      },
    );
  }

  void detach() {
    if (_listenerRefCount == 0) return;
    _listenerRefCount--;
    if (_listenerRefCount != 0) return;
    unawaited(_subscription?.cancel());
    _subscription = null;
    _rawTilt = null;
    _publishTilt();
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
