import 'package:flutter/services.dart';

/// 轻量级放映防息屏控制（Android 原生 Window Flag 封装）。
class WakelockService {
  WakelockService._();

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/wakelock',
  );
  static int _sessionSeq = 0;
  static int? _activeSessionToken;

  static int acquireSession() {
    final token = ++_sessionSeq;
    _activeSessionToken = token;
    return token;
  }

  static Future<void> enable({int? sessionToken}) async {
    _activeSessionToken = sessionToken ?? ++_sessionSeq;
    try {
      await _channel.invokeMethod<void>('enable');
    } on MissingPluginException {
      // 桌面端或测试环境未注册通道时静默忽略
    } on PlatformException {
      // 忽略异常以保证放映流程不中断
    }
  }

  static Future<void> disable({int? sessionToken}) async {
    if (sessionToken != null && sessionToken != _activeSessionToken) {
      return;
    }
    _activeSessionToken = null;
    try {
      await _channel.invokeMethod<void>('disable');
    } on MissingPluginException {
      // 桌面端或测试环境未注册通道时静默忽略
    } on PlatformException {
      // 忽略异常以保证退出流程不中断
    }
  }
}
