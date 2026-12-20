import 'dart:async';

import 'package:couple_photo_prototype/services/voice_note_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/voice_note_bar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final changeTarget in [false, true]) {
    testWidgets(
      '${changeTarget ? 'switching target' : 'closing a page'} releases its pending recording without stopping a newer session',
      (tester) async {
        const channel = MethodChannel('voice_pending_owner/method');
        const events = EventChannel('voice_pending_owner/events');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        late Completer<Object?> first;
        final calls = <MethodCall>[];
        var starts = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'requestPermission') return true;
          if (call.method == 'startRecording') {
            starts++;
            if (starts == 1) {
              first = Completer<Object?>();
              return first.future;
            }
            return <String, Object?>{'ok': true};
          }
          return true;
        });
        messenger.setMockMethodCallHandler(
          const MethodChannel('voice_pending_owner/events'),
          (_) async => null,
        );
        final service = VoiceNoteService(
          methodChannel: channel,
          eventChannel: events,
        );
        addTearDown(() async {
          await service.dispose();
          messenger.setMockMethodCallHandler(channel, null);
          messenger.setMockMethodCallHandler(
            const MethodChannel('voice_pending_owner/events'),
            null,
          );
        });
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.graphiteSlate,
          ambientTintEnabled: false,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: VoiceNoteRecorderPlayerBar(
                theme: theme,
                targetKey: 'first',
                service: service,
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('voice_note_record_btn')));
        await tester.pump();
        expect(starts, 1);
        if (changeTarget) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: VoiceNoteRecorderPlayerBar(
                  theme: theme,
                  targetKey: 'new target',
                  service: service,
                ),
              ),
            ),
          );
        } else {
          await tester.pumpWidget(const SizedBox.shrink());
          expect(find.byType(VoiceNoteRecorderPlayerBar), findsNothing);
        }
        final second = service.startRecording(targetKey: 'second');
        await tester.pump();
        expect((await second).ok, isTrue);
        first.complete(<String, Object?>{'ok': true});
        await tester.pump();
        await tester.pump();
        await tester.pump();
        final startCalls = calls
            .where((c) => c.method == 'startRecording')
            .toList();
        final cancelCalls = calls
            .where((c) => c.method == 'cancelRecording')
            .toList();
        expect(cancelCalls, hasLength(1));
        expect(
          (cancelCalls.single.arguments as Map)['sessionId'],
          (startCalls.first.arguments as Map)['sessionId'],
        );
        expect(
          (cancelCalls.single.arguments as Map)['sessionId'],
          isNot((startCalls.last.arguments as Map)['sessionId']),
        );
        expect(service.recordStateNotifier.value.activeTargetKey, 'second');
      },
    );
  }
}
