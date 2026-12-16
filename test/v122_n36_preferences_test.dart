import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/services/motion_playback_preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('n36/preferences');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'concurrent load is shared and choices survive a fresh instance',
    () async {
      String? saved = jsonEncode({'autoPreview': false, 'looping': true});
      var reads = 0;
      final gate = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'read') {
          reads++;
          await gate.future;
          return saved;
        }
        if (call.method == 'write') {
          saved = (call.arguments as Map)['content'] as String;
          return true;
        }
        return null;
      });
      final prefs = MotionPlaybackPreferences(channel: channel);
      final first = prefs.load();
      final second = prefs.load();
      final update = prefs.setAutoPreview(true);
      gate.complete();
      await Future.wait([first, second, update]);
      expect(reads, 1);
      expect(prefs.autoPreview, isTrue);
      expect(prefs.looping, isTrue);
      await prefs.setLooping(false);
      final restored = MotionPlaybackPreferences(channel: channel);
      await restored.load();
      expect(restored.autoPreview, isTrue);
      expect(restored.looping, isFalse);
    },
  );

  test('malformed data preserves defaults', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => '{');
    final prefs = MotionPlaybackPreferences(channel: channel);
    await prefs.load();
    expect(prefs.autoPreview, isTrue);
    expect(prefs.looping, isFalse);
  });
}
