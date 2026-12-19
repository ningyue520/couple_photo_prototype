import 'dart:async';

import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/voice_note_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methodChannel = MethodChannel('test_voice_dispose/method');
  const eventChannel = EventChannel('test_voice_dispose/events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(methodChannel, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('test_voice_dispose/events'),
      null,
    );
  });

  test(
    'late recording response after disposal cannot notify disposed listeners',
    () async {
      final pending = Completer<Object?>();
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        if (call.method == 'startRecording') return pending.future;
        return true;
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('test_voice_dispose/events'),
        (_) async => null,
      );
      final service = VoiceNoteService(
        methodChannel: methodChannel,
        eventChannel: eventChannel,
      );
      final result = service.startRecording(targetKey: 'photo');
      await Future<void>.delayed(Duration.zero);
      await service.dispose();
      pending.complete({'ok': true});
      expect(await result, (ok: false, errorCode: 'cancelled'));
    },
  );

  test('late platform error after disposal returns cancellation', () async {
    final pending = Completer<Object?>();
    messenger.setMockMethodCallHandler(methodChannel, (_) => pending.future);
    messenger.setMockMethodCallHandler(
      const MethodChannel('test_voice_dispose/events'),
      (_) async => null,
    );
    final service = VoiceNoteService(
      methodChannel: methodChannel,
      eventChannel: eventChannel,
    );
    final result = service.startRecording(targetKey: 'photo');
    await Future<void>.delayed(Duration.zero);
    await service.dispose();
    pending.completeError(PlatformException(code: 'busy'));
    expect(await result, (ok: false, errorCode: 'cancelled'));
  });

  test(
    'late playback completion does not stop another shared native session',
    () async {
      final pending = Completer<Object?>();
      final calls = <String>[];
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        calls.add(call.method);
        if (call.method == 'play') return pending.future;
        return true;
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('test_voice_dispose/events'),
        (_) async => null,
      );
      final service = VoiceNoteService(
        methodChannel: methodChannel,
        eventChannel: eventChannel,
      );
      const note = VoiceNoteAttachment(
        voiceFileName: 'vn_12345678.m4a',
        durationMs: 1000,
        waveformBars: [],
        recordedAtMs: 0,
      );
      final result = service.play(note, targetKey: 'photo');
      await Future<void>.delayed(Duration.zero);
      await service.dispose();
      pending.complete(true);
      expect(await result, isFalse);
      expect(calls, isNot(contains('stop')));
    },
  );

  test('late short recording still triggers file cleanup', () async {
    final pending = Completer<Object?>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(methodChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'stopRecording') return pending.future;
      return true;
    });
    final service = VoiceNoteService(
      methodChannel: methodChannel,
      eventChannel: eventChannel,
    );
    final result = service.stopRecording();
    await Future<void>.delayed(Duration.zero);
    await service.dispose();
    pending.complete({
      'ok': true,
      'durationMs': 300,
      'voiceFileName': 'vn_12345678.m4a',
    });
    expect(await result, (ok: false, note: null, errorCode: 'too_short'));
    await Future<void>.delayed(Duration.zero);
    expect(calls, contains('deleteVoiceFile'));
  });
}
