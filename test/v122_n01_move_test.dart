import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/photo_pin_notes_overlay.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('couple_photo_prototype/storage');
  const haptics = MethodChannel('couple_photo_prototype/haptics');
  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(storage, (_) async => null);
    messenger.setMockMethodCallHandler(haptics, (_) async => null);
  });
  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(haptics, null);
  });
  testWidgets(
    'explicit mode moves owned note once in image coordinates, cancellation and hide do not save',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = CoupleSpaceStore();
      addTearDown(store.dispose);
      await store.addPhoto(photoId: 'p', albumId: 'a');
      await store.upsertPinNote(
        noteId: 'n',
        photoId: 'p',
        normalizedX: .25,
        normalizedY: .5,
        text: 'hello',
      );
      int activityCount() => store.aggregatedActivities
          .where((activity) => activity.kind == CoupleActivityKind.pinNoteAdded)
          .fold(0, (total, activity) => total + activity.mergedCount);
      expect(activityCount(), 1);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      Widget page({bool mode = true, String photoId = 'p'}) => MaterialApp(
        home: Scaffold(
          body: PhotoPinNotesOverlay(
            store: store,
            theme: theme,
            photoId: photoId,
            isChromeVisible: true,
            requireExplicitPinMode: true,
            showFloatingTogglePill: false,
            pinModeActive: mode,
            expandBubblesByDefault: false,
            contentRect: const Rect.fromLTWH(0, 200, 400, 400),
          ),
        ),
      );
      store.mergeEngine.applyOp(
        SyncOp(
          opId: 'partner_note',
          spaceId: store.space.spaceId,
          entityId: 'partner',
          authorMemberId: 'someone_else',
          deviceId: 'other_device',
          type: SyncOpType.pinNoteUpsert,
          layer: SpaceIsolationLayer.shared,
          hlc: HlcTimestamp(
            physicalMs: DateTime.now().millisecondsSinceEpoch,
            logicalCounter: 0,
            deviceId: 'other_device',
          ),
          payload: {
            'photoId': 'p',
            'albumId': 'a',
            'normalizedX': .75,
            'normalizedY': .5,
            'text': 'partner',
            'colorTag': 'warm_gold',
          },
        ),
      );
      await tester.pumpWidget(page());
      final partnerDot = find.byKey(const Key('pin_note_dot_partner'));
      expect(partnerDot, findsOneWidget);
      final partnerBefore = store.mergeEngine.stateRevision;
      await tester.drag(partnerDot, const Offset(-50, 40));
      await tester.pumpAndSettle();
      expect(store.mergeEngine.stateRevision, partnerBefore);
      await tester.pumpWidget(page(mode: false));
      final noModeBefore = store.mergeEngine.stateRevision;
      await tester.drag(
        find.byKey(const Key('pin_note_dot_n')),
        const Offset(50, 40),
      );
      await tester.pumpAndSettle();
      expect(store.mergeEngine.stateRevision, noModeBefore);
      await tester.pumpWidget(page());
      final beforeRevision = store.mergeEngine.stateRevision;
      final dot = find.byKey(const Key('pin_note_dot_n'));
      final gesture = await tester.startGesture(tester.getCenter(dot));
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(60, 40));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(store.mergeEngine.stateRevision, beforeRevision + 1);
      final after = store.mergeEngine
          .pinNotesForPhoto('p')
          .firstWhere((n) => n.noteId == 'n');
      expect(activityCount(), 1);
      expect(after.normalizedX, closeTo(.50, .01));
      expect(after.normalizedY, closeTo(.60, .01));
      final original = (after.normalizedX, after.normalizedY);
      final cancelled = await tester.startGesture(tester.getCenter(dot));
      await cancelled.moveBy(const Offset(40, 0));
      await tester.pump();
      await cancelled.cancel();
      await tester.pumpAndSettle();
      expect(store.mergeEngine.stateRevision, beforeRevision + 1);
      expect((
        store.mergeEngine
            .pinNotesForPhoto('p')
            .firstWhere((n) => n.noteId == 'n')
            .normalizedX,
        store.mergeEngine
            .pinNotesForPhoto('p')
            .firstWhere((n) => n.noteId == 'n')
            .normalizedY,
      ), original);
      // A page switch while holding a pin cannot write to either photo.
      await store.addPhoto(photoId: 'p2', albumId: 'a');
      final switchRevision = store.mergeEngine.stateRevision;
      final switched = await tester.startGesture(tester.getCenter(dot));
      await switched.moveBy(const Offset(40, 0));
      await tester.pump();
      await tester.pumpWidget(page(photoId: 'p2'));
      await switched.up();
      await tester.pumpAndSettle();
      expect(store.mergeEngine.stateRevision, switchRevision);
      await tester.pumpWidget(page());
      final hidden = await tester.startGesture(tester.getCenter(dot));
      await hidden.moveBy(const Offset(40, 0));
      await tester.pump();
      await store.hidePhotoForMeOnly(photoId: 'p', hidden: true);
      await tester.pump();
      final hiddenRevision = store.mergeEngine.stateRevision;
      await hidden.up();
      await tester.pumpAndSettle();
      expect(store.mergeEngine.stateRevision, hiddenRevision);
    },
  );
}
