import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/text_highlight_span.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const plans = [
  DuplicateInteractionMergePlan(
    targetPhotoId: 'A',
    absorbedPhotoIds: ['B'],
    peerPhotoIds: ['P'],
  ),
];
const voice = VoiceNoteAttachment(
  voiceFileName: 'vn_abcdefgh.m4a',
  durationMs: 1200,
  waveformBars: [0.5],
  recordedAtMs: 123456,
);
const highlight = TextHighlightSpan(start: 0, end: 2, colorId: 'amber_wheat');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('couple_photo_prototype/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late MemoryInteractionStore store;
  late List<String> wal;
  String? snapshot;
  Future<void> Function()? failWrite;

  Future<void> open() async {
    store = MemoryInteractionStore(useDetailedStorage: true);
    await store.load();
  }

  Future<bool> merge({bool retry = false}) =>
      store.applyDuplicatePhotoInteractionMerge(
        mergeOpId: 'merge',
        plans: plans,
        groupKey: 'group',
        survivorByAlbum: const {'album': 'A'},
        sourceToTarget: const {'B': 'A'},
        allowReconcileIfAlreadyApplied: retry,
      );

  setUp(() async {
    snapshot = null;
    wal = [];
    failWrite = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'readDetailed':
          return {'ok': true, 'exists': snapshot != null, 'content': snapshot};
        case 'readMemoryDeltas':
          return {'ok': true, 'lines': wal};
        case 'appendMemoryDelta':
          wal.add(call.arguments['entryJson'] as String);
          return {'ok': true};
        case 'writeDetailed':
          if (failWrite != null) {
            await failWrite!();
            return {'ok': false, 'errorCode': 'io_error'};
          }
          snapshot = call.arguments['content'] as String;
          wal.clear();
          return {'ok': true};
        default:
          throw MissingPluginException();
      }
    });
    await open();
  });

  tearDown(() async {
    failWrite = null;
    await store.flush();
    store.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  for (final legacy in [false, true]) {
    test('WAL restart and exact retry, legacy = $legacy', () async {
      store.addHearts('A', count: 2);
      store.addHearts('B', count: 3);
      expect(await merge(), isTrue);
      final epoch = store.interactionMutationEpoch;
      final checkpoint = snapshot;
      store.addHearts('B');
      await store.flush();
      expect(snapshot, checkpoint);
      final batch = jsonDecode(wal.single) as Map<String, dynamic>;
      expect(batch['v'], 1);
      expect(batch['epoch'], epoch + 1);
      if (legacy) {
        batch.remove('epoch');
        wal[0] = jsonEncode(batch);
      }
      // A fresh instance reads only the checkpoint and WAL, without shutdown flush.
      final old = store;
      await open();
      old.dispose();
      expect(store.interactionMutationEpoch, epoch + 1);
      expect(store.extraHeartsFor('B'), 1);
      expect(store.hasUnreconciledDuplicateInteractions(plans), isTrue);
      expect(await merge(), isFalse);
      expect(await merge(retry: true), isTrue);
      expect(wal, isEmpty);
      expect(
        store.duplicateMergeRecordForOp('merge')!.appliedInteractionRevision,
        store.interactionMutationEpoch,
      );
      expect(await merge(retry: true), isFalse);
      await store.removePhotoInteractionsDurably({'B'});
      expect(store.extraHeartsFor('A'), 6);
      expect(store.extraHeartsFor('B'), 0);
      expect(store.totalExtraHeartsNotifier.value, 6);
    });
  }

  test(
    'replay honors epoch jumps and counts only valid legacy operations',
    () async {
      wal.addAll([
        '{"v":1,"epoch":42,"ops":[{"op":"heart","p":"B","v":1}]}',
        '{"v":1,"ops":[{"op":"heart","p":"B","v":2},{"op":"fav","p":"B","v":true},{"op":"unknown"}]}',
        '{"v":1,"ops":',
      ]);
      await store.reloadFromDisk();
      expect(store.interactionMutationEpoch, 44);
      expect(store.extraHeartsFor('B'), 2);
      expect(store.isFavorite('B'), isTrue);
    },
  );

  test('unrelated edits and peer hearts leave the group reconciled', () async {
    store.setFavorite('B', true);
    store.addWhisper(photoId: 'B', author: 'me', text: 'hello', noteId: 'w');
    await merge();
    store.addHearts('C');
    store.addHearts('P');
    expect(store.hasUnreconciledDuplicateInteractions(plans), isFalse);
    expect(await merge(retry: true), isFalse);
    store.updateWhisperHighlightsByNoteId(
      photoId: 'B',
      noteId: 'w',
      highlights: [highlight],
    );
    expect(await merge(retry: true), isTrue);
    expect(store.whisperHighlightsFor('A', store.userWhispersFor('A').single), [
      highlight,
    ]);
    store.setVoiceNote('A', voice);
    store.setVoiceNote(
      'P',
      const VoiceNoteAttachment(
        voiceFileName: 'vn_12345678.m4a',
        durationMs: 1200,
        waveformBars: [0.5],
        recordedAtMs: 123456,
      ),
    );
    expect(await merge(retry: true), isTrue);
    expect(
      store.archivedExchangeDiaryFor('A').single.voiceBlobHash,
      'vn_12345678.m4a',
    );
    expect(await merge(retry: true), isFalse);
    expect(store.extraHeartsFor('A'), 0);
    expect(store.extraHeartsFor('P'), 1);
  });

  for (final retry in [false, true]) {
    test(
      'failed checkpoint retains concurrent edits, retry = $retry',
      () async {
        if (retry) await merge();
        final record = store.duplicateMergeRecordForOp('merge');
        store.addHearts('A', count: 2);
        store.addHearts('B', count: 3);
        store.addWhisper(
          photoId: 'B',
          author: 'me',
          text: 'source',
          highlights: [highlight],
        );
        store.setFavorite('B', true);
        store.setVoiceNote('B', voice);
        final started = Completer<void>();
        final resume = Completer<void>();
        failWrite = () {
          started.complete();
          return resume.future;
        };
        final pending = expectLater(merge(retry: retry), throwsStateError);
        await started.future;
        expect(store.extraHeartsFor('A'), 5);
        for (final id in ['A', 'B']) {
          store.addHearts(id);
          store.addWhisper(
            photoId: id,
            author: 'me',
            text: 'during $id',
            highlights: [highlight],
          );
        }
        store.toggleFavorite('A');
        store.toggleFavorite('A');
        final epoch = store.interactionMutationEpoch;
        resume.complete();
        await pending;
        failWrite = null;
        expect(store.interactionMutationEpoch, greaterThanOrEqualTo(epoch));
        expect(store.hasAppliedDuplicateMergeOp('merge'), retry);
        expect(store.duplicateMergeRecordForOp('merge'), record);
        expect(store.extraHeartsFor('A'), 3);
        expect(store.extraHeartsFor('B'), 4);
        expect(store.isFavorite('A'), isTrue);
        expect(store.voiceNoteFor('A'), isNull);
        expect(store.userWhispersFor('A').single.text, 'during A');
        expect(store.userWhispersFor('B').length, 2);
        await store.flush();
        await store.reloadFromDisk();
        expect(store.extraHeartsFor('A'), 3);
        expect(store.extraHeartsFor('B'), 4);
        expect(await merge(retry: retry), isTrue);
        expect(store.extraHeartsFor('A'), 7);
        expect(store.extraHeartsFor('B'), 0);
      },
    );
  }

  test('copied diary entries survive restart on both photos', () async {
    snapshot = jsonEncode({
      'hearts': <String, int>{},
      'archivedExchangeDiary': [
        for (final id in ['A', 'P'])
          {
            'photoId': id,
            'entryId': 'entry_$id',
            'text': 'history',
            'authorMemberId': 'me',
            'createdAtMs': 123456,
          },
      ],
    });
    await store.reloadFromDisk();
    expect(store.hasUnreconciledDuplicateInteractions(plans), isTrue);
    await merge();
    expect(store.archivedExchangeDiaryFor('A'), hasLength(2));
    await store.reloadFromDisk();
    expect(store.archivedExchangeDiaryFor('A'), hasLength(2));
    expect(store.archivedExchangeDiaryFor('P'), hasLength(1));
    expect(store.hasUnreconciledDuplicateInteractions(plans), isFalse);
  });

  test('commit redirect routes writes and releases cleanly', () async {
    await merge();
    final release = store.beginDuplicateMergeCommitRedirect({'B': 'A'});
    store.addHearts('B');
    store.toggleFavorite('B');
    store.addWhisper(photoId: 'B', author: 'me', text: 'during');
    store.setVoiceNote('B', voice);
    release();
    expect(store.extraHeartsFor('A'), 1);
    expect(store.isFavorite('A'), isTrue);
    expect(store.userWhispersFor('A').single.text, 'during');
    expect(store.voiceNoteFor('A'), voice);
    expect(store.hasUnreconciledDuplicateInteractions(plans), isFalse);
    store.addHearts('B');
    expect(store.extraHeartsFor('B'), 1);
    expect(store.hasUnreconciledDuplicateInteractions(plans), isTrue);
  });
}
