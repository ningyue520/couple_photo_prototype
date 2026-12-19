import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/widgets/private_photo_share_choice.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const storage = MethodChannel('couple_photo_prototype/storage');
  const sync = MethodChannel('couple_photo_prototype/couple_sync');
  late AlbumLibraryStore library;
  late CoupleSpaceStore me;
  late CoupleSpaceStore peer;
  late CoupleLibraryBridge bridge;
  late AlbumModel source, target;
  Future<void> prepare() async {
    final storageFiles = <String, String>{};
    messenger.setMockMethodCallHandler(storage, (call) async {
      final args = call.arguments as Map?;
      final name = args?['fileName'] as String? ?? '';
      if (call.method == 'readDetailed') {
        return {
          'ok': true,
          'exists': storageFiles.containsKey(name),
          'content': storageFiles[name],
        };
      }
      if (call.method == 'writeDetailed') {
        storageFiles[name] = args!['content'] as String;
        return {'ok': true};
      }
      return call.method == 'read' ? null : true;
    });
    messenger.setMockMethodCallHandler(
      sync,
      (call) async => switch (call.method) {
        'loadSpaceMasterKey' => {'hasKey': true},
        'saveCoupleSpaceSnapshot' => {'ok': true},
        _ => null,
      },
    );
    library = AlbumLibraryStore(useDetailedStorage: false);
    me = CoupleSpaceStore(initialMemberId: 'alice', initialDeviceId: 'a');
    peer = CoupleSpaceStore(initialMemberId: 'bob', initialDeviceId: 'b');
    await library.load();
    await me.load();
    await peer.load();
    final invite = await me.createWaxPairingInvite(customSpaceId: 'review');
    await peer.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
    me.completePairingWithPartner(
      partnerMemberId: peer.myMemberId,
      partnerDisplayName: 'Bob',
      partnerDeviceId: peer.myDeviceId,
      partnerPublicKeyB64: peer.myPublicKeyB64,
    );
    source = library.createAlbum(
      title: 'private',
      initialPhotos: [
        PhotoItem(
          id: 'move',
          assetPath: '/user_photos/move.jpg',
          aspectHint: 'portrait',
          caption: '',
          location: '',
          timeLabel: '11:00',
          dateLabel: '2026.12.14',
          sha256: 'd' * 64,
        ),
      ],
    );
    target = library.createAlbum(title: 'shared');
    bridge = CoupleLibraryBridge(
      libraryStore: library,
      coupleSpaceStore: me,
      defaultNewAlbumLayer: SpaceIsolationLayer.personal,
    );
    addTearDown(() {
      bridge.dispose();
      library.dispose();
      me.dispose();
      peer.dispose();
      messenger.setMockMethodCallHandler(storage, null);
      messenger.setMockMethodCallHandler(sync, null);
    });
    await bridge.setAlbumIsolation(
      albumId: source.albumId,
      layer: SpaceIsolationLayer.personal,
    );
    await bridge.setAlbumIsolation(
      albumId: target.albumId,
      layer: SpaceIsolationLayer.shared,
    );
    await bridge.flushPendingBridgeTasks();
    expect(me.mergeEngine.photoForMedia('move'), isNull);
  }

  void move(AlbumModel from, AlbumModel to) => library.movePhotos(
    fromAlbumId: from.albumId,
    toAlbumId: to.albumId,
    photoIds: ['move'],
  );

  testWidgets(
    'move uses the destination and a revoked device loses publication authority',
    (tester) async {
      await prepare();
      move(source, target);
      await bridge.flushPendingBridgeTasks();
      expect(me.mergeEngine.photoForMedia('move')?.albumId, target.albumId);
      final snapshot = PhotoShareSnapshot(
        library.orderedPhotoEntries.single,
        library,
        me,
      );
      expect(snapshot.stillAllowed, isTrue);
      me.mergeEngine.applyOp(
        SyncOp(
          opId: 'revoke',
          spaceId: me.space.spaceId,
          authorMemberId: me.myMemberId,
          deviceId: 'second',
          hlc: const HlcTimestamp(
            physicalMs: 1799999999000,
            logicalCounter: 1,
            deviceId: 'second',
          ),
          type: SyncOpType.deviceRevoke,
          entityId: me.myDeviceId,
          layer: SpaceIsolationLayer.shared,
          payload: {'targetDeviceId': me.myDeviceId, 'memberId': me.myMemberId},
        ),
      );
      expect(me.isCurrentDeviceRevoked, isTrue);
      expect(snapshot.stillAllowed, isFalse);
    },
  );

  testWidgets(
    'the triage sheet publishes only the previewed shared destination',
    (tester) async {
      await prepare();
      final triage = ImportTriageStore.forTesting();
      final coordinator = BackgroundImportCoordinator.forTesting();
      addTearDown(coordinator.resetForTesting);
      await triage.recordBatch(id: 'batch', createdAtMs: 1, photoIds: ['move']);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: V124ImportTriageSheetBody(
              theme: AdaptivePhotoTheme.fallbackLight,
              libraryStore: library,
              coupleSpaceStore: me,
              bridge: bridge,
              coordinator: coordinator,
              triageStore: triage,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> press(String key) async {
        final button = find.byKey(Key(key));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      await press('v124_triage_select_day_2026.12.14');
      await press('v124_triage_target_album_${target.albumId}');
      expect(find.textContaining('Bob'), findsWidgets);
      await press('v124_triage_confirm_assign_btn');
      await bridge.flushPendingBridgeTasks();
      expect(me.mergeEngine.photoForMedia('move')?.albumId, target.albumId);
      expect(
        (await triage.visibleBatches((_) => true)).single.completedPhotoIds,
        contains('move'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'moving back to private before the queued publication cancels it',
    (tester) async {
      await prepare();
      move(source, target);
      move(target, source);
      await bridge.flushPendingBridgeTasks();
      expect(me.mergeEngine.photoForMedia('move'), isNull);
    },
  );
}
