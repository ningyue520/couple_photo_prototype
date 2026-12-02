import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// 手机陀螺仪 / 重力倾斜角监听服务，为 3D 画报卡片与液态玻璃高光提供平滑视差输入。
class TiltSensorService {
  TiltSensorService._();

  static final TiltSensorService instance = TiltSensorService._();

  static const EventChannel _channel = EventChannel(
    'couple_photo_prototype/tilt',
  );

  final ValueNotifier<Offset> tilt = ValueNotifier<Offset>(Offset.zero);
  StreamSubscription<dynamic>? _subscription;
  int _listenerRefCount = 0;

  void attach() {
    _listenerRefCount += 1;
    if (_subscription != null) {
      return;
    }
    try {
      _subscription = _channel.receiveBroadcastStream().listen(
        (dynamic event) {
          if (event is List && event.length >= 2) {
            final dx = (event[0] as num).toDouble().clamp(-1.0, 1.0);
            final dy = (event[1] as num).toDouble().clamp(-1.0, 1.0);
            tilt.value = Offset(dx, dy);
          }
        },
        onError: (_) {
          tilt.value = Offset.zero;
        },
      );
    } on MissingPluginException {
      tilt.value = Offset.zero;
    } on PlatformException {
      tilt.value = Offset.zero;
    }
  }

  void detach() {
    _listenerRefCount = (_listenerRefCount - 1).clamp(0, 999);
    if (_listenerRefCount == 0) {
      _subscription?.cancel();
      _subscription = null;
      tilt.value = Offset.zero;
    }
  }
}
