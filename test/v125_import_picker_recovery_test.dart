import 'dart:async';

import 'package:couple_photo_prototype/pages/local_media_picker_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const media = MethodChannel('couple_photo_prototype/media');
  const storage = MethodChannel('couple_photo_prototype/storage');
  const gallery = MethodChannel('couple_photo_prototype/local_gallery');
  const vault = MethodChannel('couple_photo_prototype/vault');
  var locked = false;

  setUp(() {
    locked = false;
    messenger.setMockMethodCallHandler(
      vault,
      (call) async => {'locked': locked},
    );
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'readDetailed') return {'ok': true, 'exists': false};
      if (call.method == 'read') return null;
      if (call.method == 'writeDetailed') return {'ok': true};
      return true;
    });
    messenger.setMockMethodCallHandler(
      gallery,
      (call) async => {'status': 'denied'},
    );
  });
  tearDown(() async {
    locked = false;
    await GuestShowcaseLockController.instance.restore();
    for (final channel in [media, storage, gallery, vault]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  Map<String, Object?> result({required bool versioned}) => {
    'operationId': 'op',
    if (versioned) 'batchId': 'batch',
    if (versioned) 'chunkIndex': 0,
    if (versioned) 'attemptId': 0,
    if (versioned) 'sourceIndices': [0],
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
  };

  for (final versioned in [true, false]) {
    testWidgets(
      'picker only offers unbatched legacy recovery, versioned=$versioned',
      (tester) async {
        messenger.setMockMethodCallHandler(media, (call) async {
          if (call.method == 'listPendingImports') {
            return {
              'batches': [result(versioned: versioned)],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          return null;
        });
        final library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        addTearDown(library.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: LocalMediaPickerPage(
              theme: AdaptivePhotoTheme.fallbackLight,
              libraryStore: library,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byKey(const Key('local_picker_recover_draft_btn')),
          versioned ? findsNothing : findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final unlockBeforeResult in [false, true]) {
    testWidgets(
      'late system picker result is invalidated by lock, unlockBeforeResult=$unlockBeforeResult',
      (tester) async {
        final pending = Completer<Object?>();
        messenger.setMockMethodCallHandler(media, (call) async {
          if (call.method == 'listPendingImports') {
            return {'batches': [], 'unreadableCount': 0, 'inProgressCount': 0};
          }
          if (call.method == 'pickPhotosDetailed') return pending.future;
          return null;
        });
        final library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        addTearDown(library.dispose);
        var completed = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  await showLocalMediaPickerPage(
                    context,
                    theme: AdaptivePhotoTheme.fallbackLight,
                    libraryStore: library,
                  );
                  completed = true;
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('local_picker_system_fallback_top_btn')),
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
        pending.complete(result(versioned: false));
        await tester.pump(const Duration(milliseconds: 400));
        expect(completed, isFalse);
        expect(library.albums, isEmpty);
        locked = false;
        await GuestShowcaseLockController.instance.restore();
        await tester.pump();
        expect(find.byType(LocalMediaPickerPage), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
