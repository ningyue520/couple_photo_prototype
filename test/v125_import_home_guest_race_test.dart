import 'dart:async';

import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/today_capture_scan_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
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

  test('today scan retains source tags when a prior record is skipped', () {
    final result = TodayCaptureImportResult(
      targetAlbumId: 'album',
      records: [
        for (final path in ['a', 'b', 'b'])
          ImportedPhotoRecord.fromMap({'path': path}, operationId: 'batch'),
      ],
      visionByRecordIndex: const {
        0: (autoTags: ['a'], faceCount: 1),
        1: (autoTags: ['b'], faceCount: 2),
        2: (autoTags: ['duplicate'], faceCount: 3),
      },
    );
    final added = AlbumCrudHelper.buildPhotoItemsFromImportedRecords(
      records: result.records,
      baseTs: 1,
      containsPhotoPath: (path) => path == 'a',
    );
    final indices = result.firstRecordIndexByPath();
    final meta = result.visionByRecordIndex[indices[added.single.assetPath]];
    expect(meta?.autoTags, ['b']);
    expect(meta?.faceCount, 2);
    expect(indices['unknown'], isNull);
  });

  testWidgets('quick capture ignores a result after lock and unlock', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final pending = Completer<Object?>();
    var calls = 0;
    var acknowledgments = 0;
    messenger.setMockMethodCallHandler(media, (call) async {
      if (call.method == 'capturePhotoDetailed') {
        calls++;
        return pending.future;
      }
      if (call.method == 'acknowledgeImport') acknowledgments++;
      return null;
    });
    final library = AlbumLibraryStore(useDetailedStorage: false);
    final interactions = MemoryInteractionStore();
    addTearDown(library.dispose);
    addTearDown(interactions.dispose);
    await library.load();
    await interactions.load();
    library.createAlbum(title: 'Test');
    await library.flushChanges();
    await tester.pumpWidget(
      MaterialApp(
        home: HomeShellPage(
          libraryStore: library,
          interactionStore: interactions,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('dock_plus_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const Key('plus_action_capture_photo')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, 1);
    locked = true;
    await GuestShowcaseLockController.instance.restore();
    locked = false;
    await GuestShowcaseLockController.instance.restore();
    const path = '/private/user_photos/capture.0.photo';
    pending.complete({
      'operationId': 'capture',
      'status': 'success',
      'items': [
        {
          'index': 0,
          'record': {'path': path, 'width': 20, 'height': 20},
        },
      ],
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(library.containsPhotoPath(path), isFalse);
    expect(acknowledgments, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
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
