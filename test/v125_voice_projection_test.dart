import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/couple_postcard_exchange_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'matching projected partner voice has one entry; independent solo voice remains',
    (tester) async {
      final store = CoupleSpaceStore(
        initialMemberId: 'member_a',
        initialDeviceId: 'device_a',
        enableDiskPersistence: false,
      );

      addTearDown(store.dispose);
      const voice = VoiceNoteAttachment(
        voiceFileName: 'vn_12345678.m4a',
        durationMs: 4000,
        waveformBars: [0.5],
        recordedAtMs: 1000,
      );
      const entry = ExchangeDiaryEntry(
        entryId: 'entry_a',
        photoId: 'photo_a',
        authorMemberId: 'member_b',
        createdAtMs: 1000,
        voiceBlobHash: 'vn_12345678.m4a',
        voiceDurationMs: 4000,
      );
      var soloPlayback = 0;
      Future<void> show(
        VoiceNoteAttachment attachment,
        List<ExchangeDiaryEntry> entries, {
        List<WhisperNote> whispers = const [],
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: CouplePostcardExchangePanel(
                  store: store,
                  theme: AdaptivePhotoTheme.fallbackLight,
                  photoId: 'photo_a',
                  historyOnly: true,
                  archivedEntries: entries,
                  legacyVoiceNote: attachment,
                  legacyWhispers: whispers,
                  onToggleLegacyVoice: () => soloPlayback++,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await show(
        voice,
        const [entry],
        whispers: const [
          WhisperNote(
            noteId: 'solo',
            author: 'Me',
            text: 'private memory',
            timeLabel: '10:00',
          ),
        ],
      );
      expect(find.byKey(const Key('diary_voice_play_entry_a')), findsOneWidget);
      expect(
        find.byKey(const Key('postcard_legacy_voice_play_btn')),
        findsNothing,
      );
      expect(find.text('private memory'), findsOneWidget);
      await show(
        const VoiceNoteAttachment(
          voiceFileName: 'vn_87654321.m4a',
          durationMs: 4000,
          waveformBars: [0.5],
          recordedAtMs: 1000,
        ),
        const [entry],
      );
      expect(find.byKey(const Key('diary_voice_play_entry_a')), findsOneWidget);
      expect(
        find.byKey(const Key('postcard_legacy_voice_play_btn')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('postcard_legacy_voice_play_btn')));
      expect(soloPlayback, 1);
      await show(voice, const [
        ExchangeDiaryEntry(
          entryId: 'other_photo',
          photoId: 'photo_b',
          authorMemberId: 'member_b',
          createdAtMs: 1000,
          voiceBlobHash: 'vn_12345678.m4a',
          voiceDurationMs: 4000,
        ),
      ]);
      expect(
        find.byKey(const Key('postcard_legacy_voice_play_btn')),
        findsOneWidget,
      );
      await show(voice, const [
        ExchangeDiaryEntry(
          entryId: 'empty',
          photoId: 'photo_a',
          authorMemberId: 'member_b',
          createdAtMs: 1000,
          voiceBlobHash: 'vn_12345678.m4a',
        ),
      ]);
      expect(
        find.byKey(const Key('postcard_legacy_voice_play_btn')),
        findsOneWidget,
      );
    },
  );
}
