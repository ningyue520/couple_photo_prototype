import 'package:couple_photo_prototype/pages/guest_showcase_photos.dart';
import 'package:couple_photo_prototype/pages/guest_showcase_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final lock = GuestShowcaseLockController.instance;
  const voice = MethodChannel('couple_photo_prototype/voice_note');
  const storage = MethodChannel('couple_photo_prototype/storage');
  final album = buildTestSeasideAlbum();
  late AlbumLibraryStore library;
  bool available = true;
  bool committed = false;
  bool allowExit = false;
  bool failRead = false;
  var attempts = 0;

  setUp(() async {
    messenger.setMockMethodCallHandler(voice, (_) async => true);
    available = true;
    committed = allowExit = failRead = false;
    attempts = 0;
    messenger.setMockMethodCallHandler(
      storage,
      (c) async => c.method == 'read' ? null : true,
    );
    messenger.setMockMethodCallHandler(VaultService.defaultChannel, (c) async {
      switch (c.method) {
        case 'guestStatus':
          if (failRead) throw PlatformException(code: 'unavailable');
          return {
            'locked': committed,
            'biometric': available,
            'primary': available,
          };
        case 'guestBegin':
          committed = available;
          return committed;
        case 'guestExit':
          attempts++;
          if (allowExit) committed = false;
          return allowExit;
      }
      return null;
    });
    library = AlbumLibraryStore();
    await library.load(initialSeedAlbum: album);
  });
  tearDown(() async {
    allowExit = true;
    if (lock.locked) await lock.verify();
    library.dispose();
    messenger.setMockMethodCallHandler(voice, null);
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(VaultService.defaultChannel, null);
  });

  Widget app() => const GuestShowcaseBoundary(
    child: MaterialApp(home: Scaffold(body: Text('private library'))),
  );

  testWidgets(
    'back, new routes, semantics and failed verification stay isolated',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(app());
      final context = tester.element(find.text('private library'));
      final ids = album.photos.take(2).map((p) => p.id).toSet();
      expect(
        await lock.begin(
          context,
          library: library,
          couple: null,
          albumId: album.albumId,
          selectedIds: ids,
        ),
        isTrue,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(GuestShowcasePhotos), findsOneWidget);
      expect(find.text('private library'), findsNothing);
      expect(find.bySemanticsLabel('private library'), findsNothing);
      expect(lock.photos.map((p) => p.id).toSet(), ids);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(find.byType(GuestShowcasePhotos), findsNothing);
      expect(find.text('private library'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byType(GuestShowcasePhotos), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(lock.locked, isTrue);
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('private notification')),
        ),
      );
      await tester.pump();
      expect(find.text('private notification'), findsNothing);
      expect(find.bySemanticsLabel('private notification'), findsNothing);
      final other = library.createAlbum(title: 'other');
      library.movePhotos(
        fromAlbumId: album.albumId,
        toAlbumId: other.albumId,
        photoIds: [ids.first],
      );
      library.movePhotos(
        fromAlbumId: other.albumId,
        toAlbumId: album.albumId,
        photoIds: [ids.first],
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(lock.photos.map((p) => p.id), [ids.last]);
      await tester.tap(find.byKey(const Key('guest_exit_lock')));
      await tester.pump();
      expect(attempts, 1);
      expect(lock.locked, isTrue);
      expect(find.text('验证未通过，请稍后重试'), findsOneWidget);
      expect(find.text('private library'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'cold lock mounts no gallery until successful owner verification',
    (tester) async {
      committed = true;
      await lock.restore();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(app());
      expect(find.text('private library', skipOffstage: false), findsNothing);
      expect(find.byType(GuestShowcasePhotos), findsNothing);
      expect(find.text('验证机主身份'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(lock.locked, isTrue);
      allowExit = true;
      await tester.tap(find.byKey(const Key('guest_biometric')));
      await tester.pumpAndSettle();
      expect(lock.locked, isFalse);
      expect(find.text('private library'), findsOneWidget);
    },
  );

  testWidgets(
    'no authentication, invalid selection and failed startup read fail closed',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(app());
      final context = tester.element(find.text('private library'));
      available = false;
      expect(
        await lock.begin(
          context,
          library: library,
          couple: null,
          albumId: album.albumId,
        ),
        isFalse,
      );
      available = true;
      expect(
        await lock.begin(
          context,
          library: library,
          couple: null,
          albumId: album.albumId,
          selectedIds: {'missing'},
        ),
        isFalse,
      );
      expect(committed, isFalse);
      failRead = true;
      await lock.restore();
      await tester.pump();
      expect(find.text('private library'), findsNothing);
      expect(lock.locked, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
