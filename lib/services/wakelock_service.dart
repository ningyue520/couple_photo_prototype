import 'package:flutter/services.dart';

/// 轻量级放映防息屏控制（Android 原生 Window Flag 封装）。
class WakelockService {
  WakelockService._();

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/wakelock',
  );

  static Future<void> enable() async {
    try {
      await _channel.invokeMethod<void>('enable');
    } on MissingPluginException {
      // 桌面端或测试环境未注册通道时静默忽略
    } on PlatformException {
      // 忽略异常以保证放映流程不中断
    }
  }

  static Future<void> disable() async {
    try {
      await _channel.invokeMethod<void>('disable');
    } on MissingPluginException {
      // 桌面端或测试环境未注册通道时静默忽略
    } on PlatformException {
      // 忽略异常以保证退出流程不中断
    }
  }
}
