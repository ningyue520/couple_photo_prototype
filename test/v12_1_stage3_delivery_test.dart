import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/widget_delivery_history_section.dart';
import 'package:couple_photo_prototype/pages/viewer/viewer_delivery_postmark_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('C06 history, postmark, live hide and vault removal', (
    tester,
  ) async {
    const storage = MethodChannel('couple_photo_prototype/storage');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      storage,
      (call) async => call.method == 'read' ? null : true,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    final local = CoupleSpaceStore(
      initialDeviceId: 'phone_a',
      initialMemberId: 'member_a',
    );
    final peer = CoupleSpaceStore(
      initialDeviceId: 'phone_b',
      initialMemberId: 'member_b',
    );
    final library = AlbumLibraryStore(useDetailedStorage: false);
    addTearDown(local.dispose);
    addTearDown(peer.dispose);
    addTearDown(library.dispose);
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
    final rituals = RitualsStore();
    final interactions = MemoryInteractionStore();
    addTearDown(rituals.dispose);
    addTearDown(interactions.dispose);
    final album = library.createAlbum(
      title: 'Letters',
      initialPhotos: [
        for (var i = 0; i < 4; i++)
          PhotoItem(
            id: 'photo$i',
            assetPath: i == 3
                ? '/private_vault/secret.wyv'
                : '/user_photos/$i.photo',
            timeLabel: '12:00',
            dateLabel: '2026',
            caption: 'Live',
            aspectHint: 'portrait',
            location: '',
          ),
      ],
    );
    var seq = 0;
    void apply(SyncOpType type, String id, Map<String, Object?> payload) {
      local.mergeEngine.applyOp(
        SyncOp(
          opId: 'op_${++seq}',
          spaceId: local.space.spaceId,
          authorMemberId: peer.myMemberId,
          deviceId: peer.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: 1760000000000 + seq,
            logicalCounter: 0,
            deviceId: peer.myDeviceId,
          ),
          type: type,
          entityId: id,
          payload: {'albumId': album.albumId, ...payload},
        ),
      );
    }

    apply(SyncOpType.albumMetaUpdate, album.albumId, {'title': 'Letters'});
    for (final p in album.photos) {
      apply(SyncOpType.photoUpsert, p.id, {'photoId': p.id});
      apply(SyncOpType.diaryAppend, 'letter_${p.id}', {
        'photoId': p.id,
        'widgetDelivery': true,
        'text': '想你${p.id}',
      });
    }
    final theme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.warmPaper,
      ambientTintEnabled: false,
    );
    expect(visibleLetters(library, local, rituals).map((e) => e.note.text), [
      '想你photo2',
      '想你photo1',
      '想你photo0',
    ]);
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              WidgetDeliveryHistorySection(
                library: library,
                store: local,
                rituals: rituals,
                interactions: interactions,
                theme: theme,
              ),
              ViewerDeliveryPostmarkCard(
                library: library,
                store: local,
                rituals: rituals,
                photoId: 'photo2',
                theme: theme,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('传情纸条匣 · 3'));
    await tester.pumpAndSettle();
    expect(find.text('想你photo2'), findsNWidgets(2));
    expect(find.text('想你photo3'), findsNothing);
    expect(
      tester.getSize(find.byType(TextButton)).height,
      greaterThanOrEqualTo(44),
    );
    await tester.tap(find.text('回投一张给 TA'));
    await tester.pumpAndSettle();
    expect(find.text('选一张共享照片回投'), findsOneWidget);
    await tester.tap(
      find
          .descendant(of: find.byType(GridView), matching: find.byType(InkWell))
          .first,
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '收到啦');
    await tester.tap(find.text('投递'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(
      local.mergeEngine
          .latestWidgetDelivery(
            fromMemberId: local.myMemberId,
            viewerMemberId: peer.myMemberId,
          )
          ?.text,
      '收到啦',
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() => local.hidePhotoForMeOnly(photoId: 'photo2'));
    await tester.pump();
    expect(find.text('想你photo2'), findsNothing);
    expect(find.text('回投一张给 TA'), findsNothing);
    await tester.runAsync(
      () => library.removePhotosForVaultTransfer(album.albumId, ['photo1']),
    );
    await tester.pump();
    expect(find.text('想你photo1'), findsNothing);
    expect(find.text('传情纸条匣 · 1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
