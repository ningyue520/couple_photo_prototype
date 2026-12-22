import 'dart:async';

import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const media = MethodChannel('couple_photo_prototype/media');
  const storage = MethodChannel('couple_photo_prototype/storage');
  const vault = MethodChannel('couple_photo_prototype/vault');
  var locked = false;

  setUp(() {
    locked = false;
    messenger.setMockMethodCallHandler(vault, (_) async => {'locked': locked});
    messenger.setMockMethodCallHandler(
      storage,
      (call) async => call.method == 'read' ? null : true,
    );
  });
  tearDown(() async {
    BackgroundImportCoordinator.instance.resetForTesting();
    locked = false;
    await GuestShowcaseLockController.instance.restore();
    for (final channel in [media, storage, vault]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  for (final unlockBeforeResult in [false, true]) {
    testWidgets(
      'home recovery ignores pre-lock scan, unlockBeforeResult=$unlockBeforeResult',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        final pending = Completer<Object?>();
        var ackCount = 0;
        messenger.setMockMethodCallHandler(media, (call) async {
          if (call.method == 'listPendingImports') return pending.future;
          if (call.method == 'acknowledgeImport') {
            ackCount++;
            return true;
          }
          if (call.method == 'getPendingImportFiles') return <String>[];
          return null;
        });
        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore();
        await library.load();
        await interactions.load();
        library.createAlbum(title: 'Test');
        await library.flushChanges();
        library.setPendingImportFiles(['/private/cache/op.0.part']);
        addTearDown(() {
          library.dispose();
          interactions.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            home: HomeShellPage(
              libraryStore: library,
              interactionStore: interactions,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump();
        locked = true;
        await GuestShowcaseLockController.instance.restore();
        await tester.pump();
        if (unlockBeforeResult) {
          locked = false;
          await GuestShowcaseLockController.instance.restore();
          await tester.pump();
        }
        pending.complete(
          unlockBeforeResult
              ? {
                  'batches': [
                    {
                      'operationId': 'op',
                      'status': 'success',
                      'items': [
                        {
                          'index': 0,
                          'record': {
                            'path': '/private/user_photos/op.0.photo',
                            'width': 20,
                            'height': 20,
                          },
                        },
                      ],
                    },
                  ],
                  'unreadableCount': 0,
                  'inProgressCount': 0,
                }
              : {'batches': [], 'unreadableCount': 1, 'inProgressCount': 0},
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          library.containsPhotoPath('/private/user_photos/op.0.photo'),
          isFalse,
        );
        expect(ackCount, 0);
        expect(find.textContaining('部分未完成导入记录暂不可读'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'home cleanup ignores pre-lock scan, unlockBeforeResult=$unlockBeforeResult',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        final pending = Completer<Object?>();
        var clearCount = 0;
        messenger.setMockMethodCallHandler(media, (call) async {
          if (call.method == 'listPendingImports') return pending.future;
          if (call.method == 'clearPendingImportFiles') {
            clearCount++;
            return true;
          }
          if (call.method == 'getPendingImportFiles') return <String>[];
          return null;
        });
        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore();
        await library.load();
        await interactions.load();
        library.setPendingImportFiles(['/private/cache/op.0.part']);
        addTearDown(() {
          library.dispose();
          interactions.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            home: HomeShellPage(
              libraryStore: library,
              interactionStore: interactions,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(
          find.byKey(const Key('home_pending_imports_dismiss_btn')),
        );
        await tester.pump();
        locked = true;
        await GuestShowcaseLockController.instance.restore();
        await tester.pump();
        if (unlockBeforeResult) {
          locked = false;
          await GuestShowcaseLockController.instance.restore();
          await tester.pump();
        }
        pending.complete({
          'batches': [],
          'unreadableCount': 0,
          'inProgressCount': 0,
        });
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(clearCount, 0);
        expect(library.pendingImportFilesNotifier.value, isNotEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
    );
  }
}
