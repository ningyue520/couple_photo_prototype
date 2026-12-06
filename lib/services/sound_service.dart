import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'diagnostic_log_service.dart';

enum AppSoundEffect {
  shutter('shutter'),
  sparkle('sparkle'),
  glassTap('glass_tap'),
  detentClick('detent_click'),
  paperFlip('paper_flip'),
  waxCrack('wax_crack'),
  brassStamp('brass_stamp');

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
  static const EventChannel _eventsChannel = EventChannel(
    'couple_photo_prototype/sound_events',
  );

  final ValueNotifier<bool> isMuted = ValueNotifier<bool>(false);
  final ValueNotifier<bool> audioFocusLostNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<int> customBgmFallbackTickNotifier = ValueNotifier<int>(
    0,
  );

  StreamSubscription<Object?>? _eventSubscription;
  int _ambientSessionSeq = 0;
  int? _activeAmbientSessionToken;

  int acquireAmbientSession() {
    final token = ++_ambientSessionSeq;
    _activeAmbientSessionToken = token;
    return token;
  }

  bool isAmbientSessionActive(int token) => _activeAmbientSessionToken == token;

  void acknowledgeAudioFocusLost() {
    audioFocusLostNotifier.value = false;
  }

  void _ensureEventSubscription() {
    if (_eventSubscription != null) return;
    try {
      _eventSubscription = _eventsChannel.receiveBroadcastStream().listen(
        _handleAudioEvent,
        onError: (Object _) {
          _eventSubscription = null;
        },
        onDone: () {
          _eventSubscription = null;
        },
      );
    } on MissingPluginException {
      _eventSubscription = null;
    } on PlatformException {
      _eventSubscription = null;
    }
  }

  Future<void> _cancelEventSubscription() async {
    final subscription = _eventSubscription;
    _eventSubscription = null;
    if (subscription == null) return;
    try {
      await subscription.cancel();
    } on MissingPluginException {
      // Desktop and test hosts may not provide native event channels.
    } on PlatformException {
      // Ignore native channel teardown errors.
    }
  }

  void _handleAudioEvent(Object? raw) {
    if (raw is! Map) return;
    final type = raw['type'];
    if (type == 'audio_focus_lost') {
      audioFocusLostNotifier.value = true;
    } else if (type == 'audio_focus_gained') {
      audioFocusLostNotifier.value = false;
    } else if (type == 'custom_bgm_fallback') {
      customBgmFallbackTickNotifier.value =
          customBgmFallbackTickNotifier.value + 1;
      DiagnosticLogService.instance.record(
        module: 'sound',
        action: 'custom_bgm_fallback',
        code: 'decode_failed',
      );
    }
  }

  Future<void> toggleMute() => setMuted(!isMuted.value);

  Future<void> setMuted(bool muted) async {
    isMuted.value = muted;
    await _invoke('setMuted', {'muted': muted});
  }

  Future<void> startAmbient({
    int fadeInMs = 600,
    String? customAudioPath,
    int? sessionToken,
  }) async {
    _activeAmbientSessionToken = sessionToken ?? ++_ambientSessionSeq;
    audioFocusLostNotifier.value = false;
    _ensureEventSubscription();
    final trimmedPath = customAudioPath?.trim();
    final args = <String, Object>{'fadeInMs': fadeInMs};
    if (trimmedPath != null && trimmedPath.isNotEmpty) {
      args['customAudioPath'] = trimmedPath;
    }
    await _invoke('startAmbient', args);
  }

  /// 剧场内平滑切换配乐（传入 `null` 恢复内置海浪氛围音）。
  Future<void> switchAmbient({
    String? customAudioPath,
    int fadeOutMs = 280,
    int fadeInMs = 900,
  }) async {
    audioFocusLostNotifier.value = false;
    _ensureEventSubscription();
    final trimmedPath = customAudioPath?.trim();
    final args = <String, Object>{
      'fadeOutMs': fadeOutMs,
      'fadeInMs': fadeInMs,
    };
    if (trimmedPath != null && trimmedPath.isNotEmpty) {
      args['customAudioPath'] = trimmedPath;
    }
    await _invoke('switchAmbient', args);
  }

  Future<void> pauseAmbient({int fadeOutMs = 320}) =>
      _invoke('pauseAmbient', {'fadeOutMs': fadeOutMs});

  Future<void> resumeAmbient({int fadeInMs = 600}) async {
    audioFocusLostNotifier.value = false;
    _ensureEventSubscription();
    await _invoke('resumeAmbient', {'fadeInMs': fadeInMs});
  }

  Future<void> stopAmbient({int fadeOutMs = 320, int? sessionToken}) async {
    if (sessionToken != null && sessionToken != _activeAmbientSessionToken) {
      return;
    }
    _activeAmbientSessionToken = null;
    await _cancelEventSubscription();
    await _invoke('stopAmbient', {'fadeOutMs': fadeOutMs});
  }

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
