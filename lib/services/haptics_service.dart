import 'dart:async';

import 'package:flutter/services.dart';

enum HapticCue {
  lightTap('light_tap'),
  glassSwitch('glass_switch'),
  magneticSnap('magnetic_snap'),
  sparkleCharge('sparkle_charge'),
  polaroidDrop('polaroid_drop');

  const HapticCue(this.wireName);
  final String wireName;
}

class HapticsService {
  HapticsService._();

  static final HapticsService instance = HapticsService._();
  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/haptics',
  );

  bool _sparkleCoolingDown = false;

  Future<void> trigger(HapticCue cue) async {
    if (cue == HapticCue.sparkleCharge) {
      if (_sparkleCoolingDown) return;
      _sparkleCoolingDown = true;
      Timer(
        const Duration(milliseconds: 85),
        () => _sparkleCoolingDown = false,
      );
    }

    try {
      await _channel.invokeMethod<void>('play', {'cue': cue.wireName});
    } on MissingPluginException {
      await _fallback(cue);
    } on PlatformException {
      // Touch feedback must never block the gesture.
    }
  }

  Future<void> _fallback(HapticCue cue) async {
    try {
      await switch (cue) {
        HapticCue.lightTap ||
        HapticCue.sparkleCharge => HapticFeedback.lightImpact(),
        HapticCue.glassSwitch => HapticFeedback.selectionClick(),
        HapticCue.magneticSnap => HapticFeedback.heavyImpact(),
        HapticCue.polaroidDrop => HapticFeedback.mediumImpact(),
      };
    } on MissingPluginException {
      // The host does not provide haptics.
    } on PlatformException {
      // A fallback failure should also be silent.
    }
  }
}
