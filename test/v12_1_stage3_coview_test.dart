import 'dart:convert';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/sync/lan_coview_back_cue_codec.dart';
import 'package:couple_photo_prototype/services/voice_note_service.dart';
import 'package:couple_photo_prototype/widgets/co_view_pin_and_heart_burst.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  test('C09 codec rejects stale, mismatched and invalid commands', () {
    CoViewBackCue? decode(CoViewBackCue cue, {int age = 0}) =>
        CoViewBackCue.decode(
          cue.encode(),
          activePhotoId: 'photo',
          signalId: 'signal',
          ageMs: age,
        );
    expect(decode(const CoViewBackCue.flip('photo', true))?.isBack, isTrue);
    expect(decode(const CoViewBackCue.flip('photo', true), age: 2401), isNull);
    expect(decode(const CoViewBackCue.flip('photo', true), age: 2350)?.remainingMs, 50);
    expect(decode(const CoViewBackCue.flip('other', true)), isNull);
    expect(
      decode(const CoViewBackCue.voice('photo', '../file', 'play', 0)),
      isNull,
    );
    expect(decode(CoViewBackCue.voice('photo', 'ab' * 32, 'jump', 0)), isNull);
    expect(
      decode(CoViewBackCue.voice('photo', 'ab' * 32, 'play', 60001)),
      isNull,
    );
  });
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const MethodChannel storageChannel = MethodChannel(
    'couple_photo_prototype/storage',
  );
  const MethodChannel tiltChannel = MethodChannel(
    'couple_photo_prototype/tilt',
  );
  const MethodChannel mediaChannel = MethodChannel(
    'couple_photo_prototype/media',
  );
  const MethodChannel hapticsChannel = MethodChannel(
    'couple_photo_prototype/haptics',
  );
  const MethodChannel soundChannel = MethodChannel(
    'couple_photo_prototype/sound',
  );
  const MethodChannel vaultChannel = MethodChannel(
    'couple_photo_prototype/vault',
  );
  const MethodChannel wakelockChannel = MethodChannel(
    'couple_photo_prototype/wakelock',
  );
  Future<ExtractedPhotoPalette> stubPalette(String _) async =>
      const ExtractedPhotoPalette(
        primaryHex: '#35516B',
        secondaryHex: '#4E6B84',
        highlightHex: '#B9CEE0',
        isLight: true,
      );
  testWidgets(
    'C09 LAN flip tilt 0 -> 1 -> 0, replay, mute, voice play pause stop and exit',
    (tester) async {
      final local = CoupleSpaceStore(
        initialDeviceId: 'phone_a',
        initialMemberId: 'member_a',
      );
      final peer = CoupleSpaceStore(
        initialDeviceId: 'phone_b',
        initialMemberId: 'member_b',
      );

      addTearDown(local.dispose);
      addTearDown(peer.dispose);

      await tester.runAsync(() async {
        final invite = await local.createWaxPairingInvite(
          customSpaceId: 'test_space',
        );
        await peer.acceptWaxPairingInvite(invite, myDisplayName: 'B');
        local.completePairingWithPartner(
          partnerMemberId: peer.myMemberId,
          partnerDisplayName: 'B',
          partnerDeviceId: peer.myDeviceId,
          partnerPublicKeyB64: peer.myPublicKeyB64,
        );
      });
      var listenCalls = 0;
      var cancelCalls = 0;
      messenger.setMockMethodCallHandler(storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockMethodCallHandler(mediaChannel, (_) async => null);
      messenger.setMockMethodCallHandler(
        const MethodChannel('couple_photo_prototype/motion_player_events'),
        (_) async => null,
      );
      messenger.setMockMethodCallHandler(hapticsChannel, (_) async => true);
      messenger.setMockMethodCallHandler(soundChannel, (_) async => true);
      messenger.setMockMethodCallHandler(wakelockChannel, (_) async => true);
      messenger.setMockMethodCallHandler(
        vaultChannel,
        (_) async => <String, Object?>{'initialized': true, 'unlocked': false},
      );
      messenger.setMockMethodCallHandler(tiltChannel, (call) async {
        if (call.method == 'listen') listenCalls++;
        if (call.method == 'cancel') cancelCalls++;
        return null;
      });

      final album = buildTestSeasideAlbum();
      final libraryStore = AlbumLibraryStore(extractPalette: stubPalette);
      await libraryStore.load(initialSeedAlbum: album);
      final interactionStore = MemoryInteractionStore();
      await interactionStore.load();

      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);

      final entries = libraryStore.allPhotoEntries();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);
      const ch = MethodChannel('stage3/lan');
      messenger.setMockMethodCallHandler(
        ch,
        (_) async => {'ok': true, 'host': '192.168.0.1', 'port': 48720},
      );
      final outgoing = <Map<String, dynamic>>[];
      // Both peers use widget time so host load cannot age a fresh LAN cue.
      int nowMs() => tester.binding.clock.now().millisecondsSinceEpoch;
      final lan = LanRealtimeTransport(
        nowMsProvider: nowMs,
        coViewEncryptor:
            ({
              required spaceId,
              required memberId,
              required deviceId,
              required signalId,
              required sentAtMs,
              required plaintextJson,
            }) async {
              outgoing.add(jsonDecode(plaintextJson) as Map<String, dynamic>);
              return EncryptedCoViewEnvelope(
                envelopeId: signalId,
                sentAtMs: sentAtMs,
                senderMemberId: memberId,
                senderDeviceId: deviceId,
                keyVersion: 1,
                nonceB64: base64Encode(List.filled(12, 4)),
                ciphertextB64: base64Encode(utf8.encode(plaintextJson)),
                authTagB64: base64Encode(List.filled(16, 5)),
              );
            },
        channel: ch,
        coViewDecryptor: ({required spaceId, required envelope}) async =>
            utf8.decode(base64Decode(envelope.ciphertextB64)),
      );
      await tester.runAsync(() async {
        await local.connectTransport(lan);
      });
      final id = entries.first.photo.id;
      final aid = entries.first.album.albumId;
      const voiceFile = 'vn_abcdefgh.m4a';
      final voiceId = SyncCryptoHelper.sha256Hex('shared_voice');
      local.mergeEngine.applyOp(
        SyncOp(
          opId: 'diary_s3',
          spaceId: local.space.spaceId,
          authorMemberId: peer.myMemberId,
          deviceId: peer.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: 1234,
            logicalCounter: 0,
            deviceId: peer.myDeviceId,
          ),
          type: SyncOpType.diaryAppend,
          entityId: 'shared_voice',
          payload: {
            'photoId': id,
            'albumId': aid,
            'voiceBlobHash': voiceFile,
            'voiceDurationMs': 3000,
          },
        ),
      );
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(
        const MethodChannel(VoiceNoteService.methodChannelName),
        (call) async {
          calls.add(call);
          return true;
        },
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel(VoiceNoteService.eventChannelName),
        (_) async => null,
      );
      final sentTimes = <int, int>{};
      Future<void> frame(int seq, [CoViewBackCue? cue, bool fromFollower = false]) async {
        // A replay must retain its original timestamp and ciphertext.
        final sentAtMs = sentTimes.putIfAbsent(seq, nowMs);
        final state = CoViewState(
          sessionId: 'session',
          activeAlbumId: aid,
          activePhotoId: id,
          leaderMemberId: fromFollower ? local.myMemberId : peer.myMemberId,
          leaderDeviceId: fromFollower ? local.myDeviceId : peer.myDeviceId,
          updatedAtMs: sentAtMs,
        );
        final json = jsonEncode({...state.toJson(), ...?cue?.encode()});
        lan.handleNativeEvent({
          'type': 'lan_co_view',
          'encryptedSignal': {
            'keyVersion': 1,
            'nonceB64': base64Encode(List.filled(12, seq)),
            'ciphertextB64': base64Encode(utf8.encode(json)),
            'authTagB64': base64Encode(List.filled(16, seq)),
            'senderMemberId': peer.myMemberId,
            'senderDeviceId': peer.myDeviceId,
            'envelopeId': 'sig_$seq',
            'sentAtMs': sentAtMs,
          },
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      await frame(1);
      expect(local.coViewState?.sessionId, 'session');
      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: entries,
            initialIndex: 0,
            interactionStore: interactionStore,
            libraryStore: libraryStore,
            thumbnailProviders: const {},
            coupleSpaceStore: local,
            initialCoViewing: true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect([listenCalls, cancelCalls], [0, 0]);
      final countBefore = interactionStore.extraHeartsFor(id);
      await frame(91, CoViewBackCue.pin(id, noteId: 'pin_x', x: .25, y: .7,
          text: '这里', colorTag: 'warm_gold'));
      final overlay = tester.widget<CoViewPinAndHeartBurst>(
        find.byType(CoViewPinAndHeartBurst),
      );
      expect(overlay.cue.value?.noteId, 'pin_x');
      final firstPin = overlay.cue.value;
      await frame(91, CoViewBackCue.pin(id, noteId: 'pin_x', x: .25, y: .7,
          text: '这里', colorTag: 'warm_gold'));
      expect(overlay.cue.value, same(firstPin));
      await frame(92, CoViewBackCue.hearts(id, deltaCount: 15, x: .6, y: .4));
      expect(overlay.cue.value?.deltaCount, 15);
      expect(interactionStore.extraHeartsFor(id), countBefore);
      for (final x in [.25, .75]) {
        final result = await local.upsertPinNote(
          noteId: 'local_pin',
          photoId: id,
          albumId: aid,
          normalizedX: x,
          normalizedY: .55,
          text: '看这里',
        );
        expect(result.didMutateState, isTrue);
        await tester.pump();
      }
      final pins = outgoing.where((m) => m.containsKey('pin_cue'));
      expect(pins.map((m) => m['pin_cue']['normX']), [.25, .75]);
      await frame(95, CoViewBackCue.pin(id, noteId: 'local_pin',
          x: .1, y: .4, text: '改动', colorTag: 'warm_gold'));
      expect(overlay.cue.value?.signalId, 'sig_92');
      // A remote command cannot steal the card from a local pointer.
      final holding = await tester.startGesture(const Offset(195, 460));
      await holding.moveBy(const Offset(0, -65));
      await tester.pump();
      await frame(2, CoViewBackCue.flip(id, true));
      expect([listenCalls, cancelCalls], [0, 0]);
      expect(find.text('翻回照片'), findsNothing);
      await holding.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(local.coViewState?.backCue?.isBack, true);
      expect([listenCalls, cancelCalls], [1, 0]);
      await tester.tap(find.text(' 本机伴音静音'));
      await tester.pump();
      await frame(3, CoViewBackCue.voice(id, 'ab' * 32, 'play', 150));
      expect(calls.where((c) => c.method == 'play'), isEmpty);
      await frame(4, CoViewBackCue.voice(id, voiceId, 'play', 150));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(
        VoiceNoteService.instance.playbackStateNotifier.value.isPlaying,
        isTrue,
      );
      expect(find.byIcon(Icons.graphic_eq_rounded), findsWidgets);
      final play = calls.singleWhere((c) => c.method == 'play');
      expect(play.arguments['coViewMuted'], true);
      expect(play.arguments['positionMs'], 150);
      await frame(5, CoViewBackCue.voice(id, voiceId, 'pause', 300));
      expect(local.coViewState?.backCue?.signalId, 'sig_5');
      expect(calls.where((c) => c.method == 'pause'), hasLength(1));
      final paused = VoiceNoteService.instance.playbackStateNotifier.value;
      expect(paused.playingFileName, voiceFile);
      expect(paused.isPlaying, isFalse);
      await frame(6, CoViewBackCue.voice(id, voiceId, 'stop', 300));
      expect(
        VoiceNoteService.instance.playbackStateNotifier.value.playingFileName,
        isNull,
      );
      await frame(7, CoViewBackCue.flip(id, false));
      expect([listenCalls, cancelCalls], [1, 1]);
      await frame(2, CoViewBackCue.flip(id, true));
      expect(local.coViewState?.backCue?.signalId, 'sig_7');
      expect([listenCalls, cancelCalls], [1, 1]);
      await frame(8, CoViewBackCue.flip(id, true));
      expect(local.coViewState?.backCue?.signalId, 'sig_8');
      expect([listenCalls, cancelCalls], [2, 1]);
      expect(
        outgoing.where(
          (frame) =>
              frame.containsKey('flip_state') || frame.containsKey('voice_cue'),
        ),
        isEmpty,
      );
      await local.broadcastCoViewState(
        sessionId: 'session',
        activeAlbumId: aid,
        activePhotoId: id,
      );
      await tester.pump();
      await tester.tap(find.text('翻回照片'));
      await tester.pump(const Duration(milliseconds: 500));
      expect([listenCalls, cancelCalls], [2, 2]);
      expect(outgoing.last['flip_state'], {'photoId': id, 'isBack': false});
      await local.sendBackCue(CoViewBackCue.voice(id, voiceId, 'play', 345));
      expect(outgoing.last['voice_cue'], {
        'photoId': id,
        'voiceId': voiceId,
        'action': 'play',
        'positionMs': 345,
      });
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await frame(93, CoViewBackCue.hearts(id, deltaCount: 2, x: .2, y: .8), true);
      final leaderOverlay = tester.widget<CoViewPinAndHeartBurst>(
        find.byType(CoViewPinAndHeartBurst),
      );
      expect(leaderOverlay.cue.value?.deltaCount, 2);
      expect(local.coViewState?.leaderDeviceId, local.myDeviceId);
      await frame(94, CoViewBackCue.flip(id, true), true);
      expect(local.coViewState?.backCue?.signalId, 'sig_93');
      expect([listenCalls, cancelCalls], [2, 2]);
      final initialHearts = interactionStore.extraHeartsFor(id);
      final heart = find.byKey(const Key('co_view_micro_bubble_2'));
      for (var i = 0; i < 15; i++) {
        await tester.tap(heart);
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(interactionStore.extraHeartsFor(id), initialHearts + 15);
      expect(outgoing.where((m) => m.containsKey('heart_burst')), isEmpty);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();
      final burst = outgoing.singleWhere((m) => m.containsKey('heart_burst'));
      expect(burst['heart_burst']['deltaCount'], 15);
      expect(burst['heart_burst']['photoId'], id);
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(heart);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(milliseconds: 250));
      expect(outgoing.where((m) => m.containsKey('heart_burst')), hasLength(1));
      expect(leaderOverlay.cue.value, isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      List<double> angleMatrix() => tester
          .widget<Transform>(find.byKey(const ValueKey('viewer_flip_transform')))
          .transform.storage.toList();
      final beforeCancel = outgoing.where((x) => x.containsKey('flip_state')).length;
      final cancelled = await tester.startGesture(const Offset(195, 460));
      await cancelled.moveBy(const Offset(0, -240));
      await tester.pump();
      expect(find.text('翻回照片'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('翻回照片'), findsOneWidget);
      final card = find.byKey(const ValueKey('viewer_flip_transform'));
      for (final corner in [
        tester.getTopLeft(card), tester.getTopRight(card),
        tester.getBottomLeft(card), tester.getBottomRight(card),
      ]) {
        final center = tester.getCenter(card);
        final projected = center + MatrixUtils.transformPoint(
          tester.widget<Transform>(card).transform, corner - center,
        );
        expect(projected.dx, inInclusiveRange(0, 390));
      }
      final heldMatrix = angleMatrix();
      await tester.pump(const Duration(milliseconds: 300));
      expect(angleMatrix(), heldMatrix);
      await cancelled.cancel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 36));
      final movingMatrix = angleMatrix();
      expect(movingMatrix, isNot(heldMatrix));
      final regrab = await tester.startGesture(const Offset(195, 460));
      await tester.pump(const Duration(milliseconds: 300));
      expect(angleMatrix(), movingMatrix);
      await regrab.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('翻回照片'), findsNothing);
      expect([listenCalls, cancelCalls], [2, 2]);
      expect(outgoing.where((x) => x.containsKey('flip_state')).length, beforeCancel);
      await tester.flingFrom(
        const Offset(195, 460),
        const Offset(0, -240),
        900,
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect([listenCalls, cancelCalls], [3, 2]);
      expect(outgoing.last['flip_state'], {'photoId': id, 'isBack': true});
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
      expect([listenCalls, cancelCalls], [3, 3]);
      expect(VoiceNoteService.instance.muteSharedVoice, isNull);
      await tester.runAsync(() async {
        await lan.dispose();
      });
    },
  );
}
