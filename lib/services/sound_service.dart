import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum AppSoundEffect {
  shutter('shutter'),
  sparkle('sparkle'),
  glassTap('glass_tap');

  const AppSoundEffect(this.wireName);
  final String wireName;
}

/// Controls offline ambient audio, sound effects, and app-wide muting.
class SoundService {
  SoundService._();

  static final SoundService instance = SoundService._();

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/sound',
  );

  final ValueNotifier<bool> isMuted = ValueNotifier<bool>(false);

  Future<void> toggleMute() => setMuted(!isMuted.value);

  Future<void> setMuted(bool muted) async {
    isMuted.value = muted;
    await _invoke('setMuted', {'muted': muted});
  }

  Future<void> startAmbient({int fadeInMs = 600}) =>
      _invoke('startAmbient', {'fadeInMs': fadeInMs});

  Future<void> pauseAmbient({int fadeOutMs = 320}) =>
      _invoke('pauseAmbient', {'fadeOutMs': fadeOutMs});

  Future<void> resumeAmbient({int fadeInMs = 600}) =>
      _invoke('resumeAmbient', {'fadeInMs': fadeInMs});

  Future<void> stopAmbient({int fadeOutMs = 320}) =>
      _invoke('stopAmbient', {'fadeOutMs': fadeOutMs});

  Future<void> playSfx(AppSoundEffect effect) async {
    if (!isMuted.value) {
      await _invoke('playSfx', {'name': effect.wireName});
    }
  }

  Future<void> _invoke(String method, Map<String, Object> arguments) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // Desktop and test hosts may not provide native audio.
    } on PlatformException {
      // Native playback errors must not interrupt the album UI.
    }
  }
}
