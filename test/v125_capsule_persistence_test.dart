import 'dart:async';

import 'package:couple_photo_prototype/models/rituals_model.dart';
import 'package:couple_photo_prototype/models/text_highlight_span.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_guard.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('couple_photo_prototype/storage');
  const voice = MethodChannel('couple_photo_prototype/voice_note');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final now = DateTime(2026, 12, 22);
  const voiceFile = 'vn_capsule_0001.m4a';
  final attachment = VoiceNoteAttachment(
    voiceFileName: voiceFile,
    durationMs: 1000,
    recordedAtMs: now.millisecondsSinceEpoch,
    waveformBars: const [0.2, 0.6],
  );
  String? committed;
  late bool reject;
  Completer<void>? entered;
  Completer<void>? release;
  final events = <String>[];

  setUp(() {
    committed = null;
    reject = false;
    entered = null;
    release = null;
    events.clear();
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'readDetailed') {
        return {'ok': true, 'exists': committed != null, 'content': committed};
      }
      expect(call.method, 'writeDetailed');
      events.add('write');
      final signal = entered;
      final barrier = release;
      if (signal != null && barrier != null) {
        entered = null;
        release = null;
        signal.complete();
        await barrier.future;
      }
      if (reject) return {'ok': false, 'errorCode': 'io_error'};
      committed = (call.arguments as Map)['content'] as String;
      events.add('commit');
      return {'ok': true};
    });
    messenger.setMockMethodCallHandler(voice, (call) async {
      if (call.method != 'deleteVoiceFile') return null;
      expect((call.arguments as Map)['voiceFileName'], voiceFile);
      events.add('delete');
      return true;
    });
  });

  Future<RitualsStore> loadStore() async {
    final store = RitualsStore();
    addTearDown(store.dispose);
    await store.load();
    return store;
  }

  Future<TimeCapsuleEntry> add(RitualsStore store) {
    return store.addTimeCapsule(
      title: 'Letter',
      body: 'Test letter',
      unlockAt: now,
      createdAt: now,
      voiceNote: attachment,
    );
  }

  test(
    'orphan collection protects completion-only photos after reload',
    () async {
      const path = '/data/app/user_photos/only.jpg';
      final store = await loadStore();
      await store.completeBucketItem(
        itemId: 'bucket_001',
        photoId: 'only',
        photoPathSnapshot: path,
      );
      await store.flushChanges();
      final restored = await loadStore();
      expect(restored.collectAllReferencedMediaPaths(), contains(path));
      final library = AlbumLibraryStore(useDetailedStorage: false);
      addTearDown(library.dispose);
      messenger.setMockMethodCallHandler(storage, (_) async => null);
      await library.load();
      expect(
        await collectOrphanProtectionPaths(library, restored),
        contains(path),
      );
      await expectLater(
        collectOrphanProtectionPaths(library, null),
        throwsStateError,
      );
      messenger.setMockMethodCallHandler(
        storage,
        (_) async => {'ok': true, 'exists': true, 'content': '{'},
      );
      final corrupt = await loadStore();
      expect(corrupt.isLoadCorrupted, isTrue);
      await expectLater(
        collectOrphanProtectionPaths(library, corrupt),
        throwsStateError,
      );
    },
  );

  test(
    'rejected seal stays absent and retry creates one durable entry',
    () async {
      final store = await loadStore();
      reject = true;
      await expectLater(
        add(store),
        throwsA(isA<CapsulePersistenceException>()),
      );
      expect(store.timeCapsules, isEmpty);
      expect((await loadStore()).timeCapsules, isEmpty);
      reject = false;
      await store.flushChanges();
      expect(committed, isNull);
      final capsule = await add(store);
      expect((await loadStore()).timeCapsules.single.id, capsule.id);
      expect(events, ['write', 'write', 'commit']);
    },
  );

  test('rejected opening preserves sealed data until retry', () async {
    final store = await loadStore();
    final capsule = await add(store);
    reject = true;
    expect(await store.openTimeCapsule(capsule.id, now: now), isNull);
    expect(store.timeCapsuleById(capsule.id)?.isSealed, isTrue);
    expect((await loadStore()).timeCapsules.single.isSealed, isTrue);
    reject = false;
    expect(
      (await store.openTimeCapsule(capsule.id, now: now))?.isOpened,
      isTrue,
    );
    expect((await loadStore()).timeCapsules.single.isOpened, isTrue);
  });

  test(
    'rejected deletion preserves audio; retry cleans only after commit',
    () async {
      final store = await loadStore();
      final capsule = await add(store);
      events.clear();
      reject = true;
      final started = entered = Completer<void>();
      final blocked = release = Completer<void>();
      final deletion = store.deleteTimeCapsule(capsule.id);
      await started.future;
      expect(store.timeCapsules.single.voiceNote?.voiceFileName, voiceFile);
      expect(
        (await loadStore()).timeCapsules.single.voiceNote?.voiceFileName,
        voiceFile,
      );
      expect(events, ['write']);
      blocked.complete();
      expect(await deletion, isFalse);
      expect(store.timeCapsules.single.id, capsule.id);
      expect(events, ['write']);
      reject = false;
      expect(await store.deleteTimeCapsule(capsule.id), isTrue);
      expect((await loadStore()).timeCapsules, isEmpty);
      expect(events, ['write', 'write', 'commit', 'delete']);
    },
  );

  test('cleanup consults current external audio references', () async {
    final store = await loadStore();
    final capsule = await add(store);
    final started = entered = Completer<void>();
    final blocked = release = Completer<void>();
    final references = <String>{};
    final removal = store.deleteTimeCapsule(
      capsule.id,
      currentExternalVoiceFileNames: () => references,
    );
    await started.future;
    references.add(voiceFile);
    blocked.complete();
    expect(await removal, isTrue);
    expect((await loadStore()).timeCapsules, isEmpty);
    expect(events, isNot(contains('delete')));
  });

  test(
    'failed capsule write retains concurrent capsule and widget edits',
    () async {
      final store = await loadStore();
      final existing = await add(store);
      reject = true;
      final started = entered = Completer<void>();
      final blocked = release = Completer<void>();
      final deletion = store.deleteTimeCapsule(existing.id);
      await started.future;
      final next = add(store);
      final preference = store.updateWidgetPreference(
        const WidgetPreference(privacyTextOnly: true),
      );
      blocked.complete();
      expect(await deletion, isFalse);
      reject = false;
      final added = await next;
      await preference;
      await store.flushChanges();
      final reloaded = await loadStore();
      expect(
        reloaded.timeCapsules.map((c) => c.id),
        unorderedEquals([existing.id, added.id]),
      );
      expect(reloaded.widgetPreference.privacyTextOnly, isTrue);
      expect(events, isNot(contains('delete')));
    },
  );

  test('rejected imports and highlights retain committed metadata', () async {
    final store = await loadStore();
    final capsule = await add(store);
    await store.openTimeCapsule(capsule.id, now: now);
    const spans = [TextHighlightSpan(start: 0, end: 4, colorId: 'mist_pine')];
    reject = true;
    expect(await store.updateCapsuleHighlights(capsule.id, spans), isFalse);
    final partner = capsule.copyWith(id: 'partner_capsule_test');
    await expectLater(
      store.importPartnerCapsule(partner),
      throwsA(isA<CapsulePersistenceException>()),
    );
    expect(store.timeCapsules.single.highlights, isEmpty);
    expect((await loadStore()).timeCapsules.single.highlights, isEmpty);
    reject = false;
    await store.importPartnerCapsule(partner);
    expect(await store.updateCapsuleHighlights(capsule.id, spans), isTrue);
    final reloaded = await loadStore();
    expect(reloaded.timeCapsules, hasLength(2));
    expect(reloaded.timeCapsuleById(capsule.id)?.highlights, hasLength(1));
  });

  test('frozen edits cannot be flushed after thaw', () async {
    final store = await loadStore();
    final capsule = await add(store);
    await store.enterStorageFreeze();
    expect(await store.deleteTimeCapsule(capsule.id), isFalse);
    await expectLater(add(store), throwsA(isA<CapsulePersistenceException>()));
    store.exitStorageFreeze();
    await store.flushChanges();
    expect((await loadStore()).timeCapsules.single.id, capsule.id);
    expect(events, ['write', 'commit']);
  });
}
