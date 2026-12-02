import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

enum AppSoundEffect {
  shutter('shutter'),
  sparkle('sparkle'),
  glassTap('glass_tap');

  const AppSoundEffect(this.wireName);
  final String wireName;
}

/// 离线氛围音与细腻交互音效服务，带全局静音开关。
class SoundService {
  SoundService._();

  static final SoundService instance = SoundService._();

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/sound',
  );

  final ValueNotifier<bool> isMuted = ValueNotifier<bool>(false);

  Future<void> toggleMute() async {
    await setMuted(!isMuted.value);
  }

  Future<void> setMuted(bool muted) async {
    isMuted.value = muted;
    try {
      await _channel.invokeMethod<void>('setMuted', <String, dynamic>{
        'muted': muted,
      });
    } on MissingPluginException {
      // 桌面与测试环境忽略
    } on PlatformException {
      // 忽略异常
    }
  }

  Future<void> startAmbient() async {
    try {
      await _channel.invokeMethod<void>('startAmbient');
    } on MissingPluginException {
      // 忽略
    } on PlatformException {
      // 忽略
    }
  }

  Future<void> pauseAmbient() async {
    try {
      await _channel.invokeMethod<void>('pauseAmbient');
    } on MissingPluginException {
      // 忽略
    } on PlatformException {
      // 忽略
    }
  }

  Future<void> resumeAmbient() async {
    try {
      await _channel.invokeMethod<void>('resumeAmbient');
    } on MissingPluginException {
      // 忽略
    } on PlatformException {
      // 忽略
    }
  }

  Future<void> stopAmbient() async {
    try {
      await _channel.invokeMethod<void>('stopAmbient');
    } on MissingPluginException {
      // 忽略
    } on PlatformException {
      // 忽略
    }
  }

  Future<void> playSfx(AppSoundEffect effect) async {
    if (isMuted.value) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('playSfx', <String, dynamic>{
        'name': effect.wireName,
      });
    } on MissingPluginException {
      // 忽略
    } on PlatformException {
      // 忽略
    }
  }
}
