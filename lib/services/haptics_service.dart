import 'dart:async';

import 'package:flutter/services.dart';

enum HapticCue {
  lightTap('light_tap'),
  glassSwitch('glass_switch'),
  magneticSnap('magnetic_snap'),
  sparkleCharge('sparkle_charge'),
  polaroidDrop('polaroid_drop'),
  preDetentTension('pre_detent_tension'),
  detentSnap('detent_snap'),
  boundaryThud('boundary_thud'),
  paperFlip('paper_flip'),
  waxCrack('wax_crack'),
  brassStamp('brass_stamp'),
  crownTick('crown_tick');

  const HapticCue(this.wireName);
  final String wireName;

  static HapticCue? fromWireName(String raw) {
    for (final cue in HapticCue.values) {
      if (cue.wireName == raw) return cue;
    }
    return null;
  }
}

class HapticsService {
  HapticsService._();

  static final HapticsService instance = HapticsService._();
  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/haptics',
  );

  bool _sparkleCoolingDown = false;

  Future<void> trigger(HapticCue cue, {bool pinch = false}) async {
    if (cue == HapticCue.sparkleCharge) {
      if (_sparkleCoolingDown) return;
      _sparkleCoolingDown = true;
      Timer(
        const Duration(milliseconds: 85),
        () => _sparkleCoolingDown = false,
      );
    }

    try {
      await _channel.invokeMethod<void>('play', {
        'cue': cue.wireName,
        if (pinch && cue == HapticCue.detentSnap) 'pinch': true,
      });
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
        HapticCue.sparkleCharge ||
        HapticCue.preDetentTension ||
        HapticCue.paperFlip => HapticFeedback.lightImpact(),
        HapticCue.glassSwitch ||
        HapticCue.crownTick => HapticFeedback.selectionClick(),
        HapticCue.detentSnap ||
        HapticCue.polaroidDrop ||
        HapticCue.waxCrack => HapticFeedback.mediumImpact(),
        HapticCue.magneticSnap ||
        HapticCue.boundaryThud ||
        HapticCue.brassStamp => HapticFeedback.heavyImpact(),
      };
    } on MissingPluginException {
      // The host does not provide haptics.
    } on PlatformException {
      // A fallback failure should also be silent.
    }
  }
}
