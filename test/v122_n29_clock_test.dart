import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/clock_album/clock_album_models.dart';
import 'package:couple_photo_prototype/pages/clock_album/clock_backdrop_stage.dart';
import 'package:couple_photo_prototype/pages/tablet_clock_album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storage = MethodChannel('couple_photo_prototype/storage');
  setUp(() {
    messenger.setMockMethodCallHandler(
      storage,
      (c) async => c.method == 'read' ? null : true,
    );
  });
  tearDown(() => messenger.setMockMethodCallHandler(storage, null));

  test('optional subtitle leaves date unchanged until enabled', () {
    const base = ClockPhotoDisplayContext(
      togetherDays: 520,
      isCouplePaired: true,
    );
    expect(base.withAnniversary('2026.12.16'), '2026.12.16');
    expect(
      base
          .copyWith(showAnniversarySubtitle: true)
          .withAnniversary('2026.12.16'),
      '2026.12.16  ·  相伴 520 天',
    );
    expect(
      const ClockPhotoDisplayContext(showAnniversarySubtitle: true)
          .withAnniversary('date'),
      'date',
    );
  });

  testWidgets(
    'new partner delivery interrupts then resumes and hidden photo clears immediately',
    (tester) async {
      final local = CoupleSpaceStore(
        initialDeviceId: 'a',
        initialMemberId: 'a',
      );
      final peer = CoupleSpaceStore(initialDeviceId: 'b', initialMemberId: 'b');
      final library = AlbumLibraryStore(useDetailedStorage: false);
      final interactions = MemoryInteractionStore();
      addTearDown(local.dispose);
      addTearDown(peer.dispose);
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await tester.runAsync(() async {
        final invite = await local.createWaxPairingInvite(
          customSpaceId: 'clock_test',
        );
        await peer.acceptWaxPairingInvite(invite, myDisplayName: 'B');
        local.completePairingWithPartner(
          partnerMemberId: peer.myMemberId,
          partnerDisplayName: 'B',
          partnerDeviceId: peer.myDeviceId,
          partnerPublicKeyB64: peer.myPublicKeyB64,
        );
      });
      await library.load();
      await interactions.load();
      library.addAnniversary(title: "纪念日", date: "2025.01.01", isPrimary: true);
      final album = library.createAlbum(
        title: 'album',
        initialPhotos: [
          for (var i = 0; i < 2; i++)
            PhotoItem(
              id: 'p$i',
              assetPath: '/user_photos/$i.photo',
              timeLabel: '',
              caption: '',
              aspectHint: 'portrait',
              location: '',
            ),
        ],
      );
      var seq = 0;
      void apply(SyncOpType type, String id, Map<String, Object?> payload) {
        final n = ++seq;
        local.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_$n',
            spaceId: local.space.spaceId,
            authorMemberId: peer.myMemberId,
            deviceId: peer.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: 1760000000000 + n,
              logicalCounter: 0,
              deviceId: peer.myDeviceId,
            ),
            type: type,
            entityId: id,
            payload: {'albumId': album.albumId, ...payload},
          ),
        );
      }

      apply(SyncOpType.albumMetaUpdate, album.albumId, {'title': 'album'});
      apply(SyncOpType.photoUpsert, 'p0', {'photoId': 'p0'});
      apply(SyncOpType.photoUpsert, 'p1', {'photoId': 'p1'});
      await tester.pumpWidget(
        MaterialApp(
          home: TabletClockAlbumPage(
            libraryStore: library,
            interactionStore: interactions,
            coupleSpaceStore: local,
            theme: AdaptivePhotoTheme.fromGalleryTheme(
              themeId: GalleryThemeId.warmPaper,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      library.setClockAnniversaryEnabled(true);
      for (final face in ClockFaceStyle.values) {
        library.setClockFaceStyleId(face.storageValue);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final dates = find.byWidgetPredicate(
          (widget) =>
              widget is Text && (widget.data?.contains('·  相伴 ') ?? false),
        );
        expect(dates, findsOneWidget, reason: face.storageValue);
        expect(
          find.textContaining('相伴 '),
          findsOneWidget,
          reason: face.storageValue,
        );
      }
      library.setClockAnniversaryEnabled(false);
      await tester.pump();
      await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
      await tester.pump(const Duration(milliseconds: 400));
      final anniversarySwitch = find.byKey(const Key('clock_anniversary_chip'));
      await tester.ensureVisible(anniversarySwitch);
      await tester.pump();
      await tester.tap(anniversarySwitch);
      await tester.pump();
      expect(library.clockAnniversaryEnabled, true);
      final chargingSwitch = find.byKey(const Key('clock_charging_auto_chip'));
      await tester.ensureVisible(chargingSwitch);
      await tester.pump();
      await tester.tap(chargingSwitch);
      await tester.pump();
      expect(library.clockChargingAutoEnabled, true);
      library.setClockChargingAutoEnabled(false);
      await tester.pump();
      apply(SyncOpType.diaryAppend, 'note_1', {
        'photoId': 'p1',
        'widgetDelivery': true,
        'text': '给你的照片',
      });
      library.setClockAnniversaryEnabled(false);
      await tester.pump();
      expect(find.byKey(const Key('clock_delivery_stamp')), findsOneWidget);
      expect(
        tester
            .widget<ClockBackdropStage>(find.byType(ClockBackdropStage))
            .photo
            ?.id,
        'p1',
      );
      await tester.pump(const Duration(seconds: 11));
      expect(find.byKey(const Key('clock_delivery_stamp')), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const Key('clock_delivery_stamp')), findsNothing);
      apply(SyncOpType.diaryAppend, 'note_2', {
        'photoId': 'p1',
        'widgetDelivery': true,
        'text': '另一张',
      });
      library.setClockChargingAutoEnabled(true);
      await tester.pump();
      expect(find.byKey(const Key('clock_delivery_stamp')), findsOneWidget);
      final previousBackdropKey = tester
          .widget<ClockBackdropStage>(find.byType(ClockBackdropStage))
          .key;
      await tester.runAsync(() => local.hidePhotoForMeOnly(photoId: 'p1'));
      await tester.pump();
      expect(find.byKey(const Key('clock_delivery_stamp')), findsNothing);
      final revokedBackdrop = tester.widget<ClockBackdropStage>(
        find.byType(ClockBackdropStage),
      );
      expect(revokedBackdrop.photo?.id, isNot('p1'));
      expect(revokedBackdrop.key, isNot(previousBackdropKey));
      expect(revokedBackdrop.photo?.id, 'p0');
      await tester.runAsync(() => local.hidePhotoForMeOnly(photoId: 'p0'));
      await tester.pump();
      final empty = tester.widget<ClockBackdropStage>(
        find.byType(ClockBackdropStage),
      );
      expect(empty.photo, isNull);
      expect(empty.key, isNot(revokedBackdrop.key));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
  );
}
