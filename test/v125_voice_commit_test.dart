import 'dart:async';

import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('couple_photo_prototype/storage');
  const voice = MethodChannel('couple_photo_prototype/voice_note');
  const oldName = 'vn_local_only_0001.m4a';
  const newName = 'vn_local_only_0002.m4a';
  VoiceNoteAttachment note(String name) => VoiceNoteAttachment(
    voiceFileName: name,
    durationMs: 1000,
    recordedAtMs: 1770000000000,
    waveformBars: const [0.2, 0.6, 0.4],
  );

  for (final mode in [
    'replace',
    'remove',
    'bulk',
    'shared',
    'commit',
    'read error',
  ]) {
    test('Voice cleanup waits for a durable snapshot: $mode', () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final writing = Completer<void>();
      final release = Completer<void>();
      final deleted = <String>[];
      String? snapshot;
      final shared = <String>{};
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'readMemoryDeltas') {
          return {'ok': true, 'lines': <String>[]};
        }
        if (call.method == 'readDetailed') {
          return {'ok': true, 'exists': snapshot != null, 'content': snapshot};
        }
        if (call.method != 'writeDetailed') return null;
        if (snapshot != null) {
          if (!writing.isCompleted) writing.complete();
          await release.future;
          if (['replace', 'remove', 'bulk'].contains(mode)) {
            return {'ok': false, 'errorCode': 'io_error'};
          }
        }
        snapshot = (call.arguments as Map)['content'] as String;
        return {'ok': true};
      });
      messenger.setMockMethodCallHandler(voice, (call) async {
        if (call.method != 'deleteVoiceFile') return null;
        deleted.add((call.arguments as Map)['voiceFileName'] as String);
        return true;
      });
      final store = MemoryInteractionStore(useDetailedStorage: true);
      addTearDown(() {
        if (!release.isCompleted) release.complete();
        store.dispose();
        messenger.setMockMethodCallHandler(storage, null);
        messenger.setMockMethodCallHandler(voice, null);
      });
      await store.load();
      store.setVoiceNote('p', note(oldName));
      await store.flush();
      store.externalReferencedVoiceFileNamesProvider = () {
        if (mode == 'read error' && release.isCompleted) {
          throw StateError('unavailable');
        }
        return shared;
      };
      if (mode == 'bulk') {
        store.removePhotoInteractions(['p']);
      } else if (mode == 'remove') {
        store.removeVoiceNote('p');
      } else {
        store.setVoiceNote('p', note(newName));
      }
      final writingDone = store.flush();
      await writing.future.timeout(const Duration(seconds: 3));
      final early = deleted.toList();
      if (mode == 'shared') shared.add(oldName);
      release.complete();
      await writingDone;
      await pumpEventQueue();
      expect(early, isEmpty);
      expect(deleted, mode == 'commit' ? [oldName] : isEmpty);
      if (['replace', 'remove', 'bulk'].contains(mode)) {
        expect(snapshot, contains(oldName));
      }
    });
  }
}
