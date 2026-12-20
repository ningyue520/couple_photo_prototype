import 'dart:async';

import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);

Map<String, Object?> _photoPayload(int index, {required String opId}) {
  return <String, Object?>{
    'path': '/private/user_photos/$opId.$index.photo',
    'width': 1080,
    'height': 1440,
    'aspectHint': 'portrait',
    'dateLabel': '2026.12.20',
    'timeLabel': '14:20',
    'createdAtMs': 1797755000000 + index,
    'mediaType': 'still',
  };
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    BackgroundImportCoordinator.instance.resetForTesting();
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_storageChannel, null);
  });

  Future<({AlbumLibraryStore library, MemoryInteractionStore interactions})>
  mountHomeWithPendingBanner(
    WidgetTester tester, {
    List<String> pendingFiles = const <String>[
      '/private/cache/op_pending.0.part',
    ],
    bool createSingleAlbum = true,
  }) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final library = AlbumLibraryStore(useDetailedStorage: false);
    final interactions = MemoryInteractionStore();
    await library.load();
    await interactions.load();
    if (createSingleAlbum) {
      library.createAlbum(title: 'Guard Target Album');
      await library.flushChanges();
    }
    library.setPendingImportFiles(pendingFiles);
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
    return (library: library, interactions: interactions);
  }

  Future<void> unmountHome(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  }

  group('V12.5 Stage 0 Import Recovery Guard (C-03 / C-03b)', () {
    testWidgets(
      'G-01: native unreadableCount > 0 with empty batches blocks cleanup and retries cleanly when readable',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          return true;
        });

        var unreadable = true;
        var clearCalls = 0;
        final acked = <String>[];
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            if (unreadable) {
              return const <String, Object?>{
                'batches': <Object?>[],
                'unreadableCount': 1,
                'inProgressCount': 0,
              };
            }
            return <String, Object?>{
              'batches': <Object?>[
                <String, Object?>{
                  'operationId': 'op_g01',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _photoPayload(0, opId: 'op_g01'),
                    },
                  ],
                },
              ],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'acknowledgeImport') {
            acked.add((call.arguments as Map<Object?, Object?>)['operationId']
                as String);
            return true;
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>[];
          }
          if (call.method == 'clearPendingImportFiles') {
            clearCalls++;
            return true;
          }
          return null;
        });

        final stores = await mountHomeWithPendingBanner(tester);

        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(clearCalls, 0);
        expect(acked, isEmpty);
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);
        expect(
          find.byKey(const Key('home_pending_imports_banner')),
          findsOneWidget,
        );

        unreadable = false;
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(clearCalls, 0);
        expect(
          stores.library.containsPhotoPath(
            '/private/user_photos/op_g01.0.photo',
          ),
          isTrue,
        );
        expect(acked, const <String>['op_g01']);
        expect(stores.library.pendingImportFilesNotifier.value, isEmpty);

        await unmountHome(tester);
      },
    );

    testWidgets(
      'G-02: mixed healthy and corrupted/unreadable batches recover healthy items without clearing unverified entry',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          return true;
        });

        var clearCalls = 0;
        final acked = <String>[];
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return <String, Object?>{
              'batches': <Object?>[
                <String, Object?>{
                  'operationId': 'op_g02_healthy',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _photoPayload(0, opId: 'op_g02_healthy'),
                    },
                  ],
                },
                <String, Object?>{
                  'operationId': 'op_g02_malformed',
                  'status': 'bad_status',
                  'items': <Object?>[],
                },
              ],
              'unreadableCount': 1,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'acknowledgeImport') {
            acked.add((call.arguments as Map<Object?, Object?>)['operationId']
                as String);
            return true;
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>[];
          }
          if (call.method == 'clearPendingImportFiles') {
            clearCalls++;
            return true;
          }
          return null;
        });

        final stores = await mountHomeWithPendingBanner(tester);

        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          stores.library.containsPhotoPath(
            '/private/user_photos/op_g02_healthy.0.photo',
          ),
          isTrue,
        );
        expect(acked, const <String>['op_g02_healthy']);
        expect(clearCalls, 0);
        // Unverified malformed + unreadable records must keep the pending entry visible.
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);
        expect(
          find.byKey(const Key('home_pending_imports_banner')),
          findsOneWidget,
        );

        await unmountHome(tester);
      },
    );

    testWidgets(
      'G-03: acknowledgeImport returning false keeps pending entry until retry acknowledges',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          return true;
        });

        var allowAck = false;
        var clearCalls = 0;
        var ackAttempts = 0;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return <String, Object?>{
              'batches': <Object?>[
                <String, Object?>{
                  'operationId': 'op_g03',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _photoPayload(0, opId: 'op_g03'),
                    },
                  ],
                },
              ],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'acknowledgeImport') {
            ackAttempts++;
            return allowAck;
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>[];
          }
          if (call.method == 'clearPendingImportFiles') {
            clearCalls++;
            return true;
          }
          return null;
        });

        final stores = await mountHomeWithPendingBanner(tester);

        // First attempt: photo commits, but ack returns false -> banner stays.
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          stores.library.containsPhotoPath(
            '/private/user_photos/op_g03.0.photo',
          ),
          isTrue,
        );
        expect(ackAttempts, 1);
        expect(clearCalls, 0);
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);
        expect(
          find.byKey(const Key('home_pending_imports_banner')),
          findsOneWidget,
        );

        // Second attempt: photo already in library, ack returns true -> banner clears.
        allowAck = true;
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(ackAttempts, 2);
        expect(clearCalls, 0);
        expect(stores.library.pendingImportFilesNotifier.value, isEmpty);

        await unmountHome(tester);
      },
    );

    testWidgets(
      'G-04: empty batch handling distinguishes verified-clean, remaining orphan files, and in-progress work without global cleanup',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          return true;
        });

        var inProgress = 1;
        var remainingFiles = <String>['/private/cache/orphan.0.part'];
        var clearCalls = 0;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return <String, Object?>{
              'batches': const <Object?>[],
              'unreadableCount': 0,
              'inProgressCount': inProgress,
            };
          }
          if (call.method == 'getPendingImportFiles') {
            return remainingFiles;
          }
          if (call.method == 'clearPendingImportFiles') {
            clearCalls++;
            return true;
          }
          return null;
        });

        final stores = await mountHomeWithPendingBanner(tester);

        // Case 1: inProgressCount > 0 keeps banner without calling cleanup.
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(clearCalls, 0);
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);

        // Case 2: verified clean on journals, but orphan staging files still exist.
        inProgress = 0;
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(clearCalls, 0);
        expect(
          stores.library.pendingImportFilesNotifier.value,
          const <String>['/private/cache/orphan.0.part'],
        );

        // Case 3: verified clean and zero remaining staging files clears banner cleanly.
        remainingFiles = const <String>[];
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(clearCalls, 0);
        expect(stores.library.pendingImportFilesNotifier.value, isEmpty);

        await unmountHome(tester);
      },
    );

    testWidgets(
      'G-05: legacy list-only native response stays compatible and never treats empty list as verified clean',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          return true;
        });

        var clearCalls = 0;
        Object? mockPayload = const <Object?>[];
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return mockPayload;
          }
          if (call.method == 'clearPendingImportFiles') {
            clearCalls++;
            return true;
          }
          return null;
        });

        // Empty legacy list: legacyResponse == true, isVerifiedClean == false.
        final emptyScan = await MediaImportService.instance
            .listPendingImportsDetailed();
        expect(emptyScan.legacyResponse, isTrue);
        expect(emptyScan.batches, isEmpty);
        expect(emptyScan.isVerifiedClean, isFalse);

        // Mixed legacy list: isolates healthy batch while counting malformed item.
        mockPayload = <Object?>[
          <String, Object?>{
            'operationId': 'op_legacy_ok',
            'status': 'success',
            'items': <Object?>[
              <String, Object?>{
                'index': 0,
                'record': _photoPayload(0, opId: 'op_legacy_ok'),
              },
            ],
          },
          <String, Object?>{
            'operationId': 'op_legacy_bad',
            'status': 'success',
            'items': const <Object?>[],
          },
        ];
        final mixedScan = await MediaImportService.instance
            .listPendingImportsDetailed();
        expect(mixedScan.legacyResponse, isTrue);
        expect(mixedScan.batches.single.operationId, 'op_legacy_ok');
        expect(mixedScan.malformedCount, 1);
        expect(mixedScan.hasUnresolvedIssues, isTrue);
        await expectLater(
          MediaImportService.instance.listPendingImports(),
          throwsFormatException,
        );

        // In UI, empty legacy list does not trigger global clear or hide the banner.
        mockPayload = const <Object?>[];
        final stores = await mountHomeWithPendingBanner(tester);
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(clearCalls, 0);
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);

        await unmountHome(tester);
      },
    );

    testWidgets(
      'G-06: explicit user dismiss verifies freeze, active work, and verified-clean native scan before clearing',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          if (call.method == 'enterStorageFreezeLease') {
            return const <String, Object?>{'ok': true, 'leaseId': 'lease_g06'};
          }
          return true;
        });

        var scanPayload = <String, Object?>{
          'batches': const <Object?>[],
          'unreadableCount': 1,
          'inProgressCount': 0,
        };
        var clearReturn = false;
        var clearCalls = 0;
        var remainingFiles = <String>['/private/cache/orphan.0.part'];
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return scanPayload;
          }
          if (call.method == 'clearPendingImportFiles') {
            clearCalls++;
            return clearReturn;
          }
          if (call.method == 'getPendingImportFiles') {
            return remainingFiles;
          }
          return null;
        });

        final stores = await mountHomeWithPendingBanner(tester);

        // 1) Frozen library blocks explicit dismiss.
        await stores.library.beginExclusiveStorageFreeze();
        await tester.tap(
          find.byKey(const Key('home_pending_imports_dismiss_btn')),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(clearCalls, 0);
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);
        await stores.library.endExclusiveStorageFreeze();

        // 2) Active background import work blocks explicit dismiss.
        final activeImportHold = Completer<void>();
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'importUrisDetailed') {
            await activeImportHold.future;
            return const <String, Object?>{
              'operationId': 'op_active_hold',
              'status': 'cancelled',
              'items': <Object?>[],
            };
          }
          if (call.method == 'listPendingImports') {
            return scanPayload;
          }
          if (call.method == 'clearPendingImportFiles') {
            clearCalls++;
            return clearReturn;
          }
          if (call.method == 'getPendingImportFiles') {
            return remainingFiles;
          }
          return null;
        });
        BackgroundImportCoordinator.instance.enqueueUriImport(
          uris: const <String>['content://synthetic.test/active/0'],
          targetAlbumId: stores.library.albums.first.albumId,
          onBatchImported: (_, _) {},
        );
        await tester.pump();
        expect(BackgroundImportCoordinator.instance.hasActiveOrQueuedWork, isTrue);
        await tester.tap(
          find.byKey(const Key('home_pending_imports_dismiss_btn')),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(clearCalls, 0);
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);
        BackgroundImportCoordinator.instance.resetForTesting();
        activeImportHold.complete();
        await tester.pump();

        // 3) Unreadable journal blocks explicit dismiss.
        await tester.tap(
          find.byKey(const Key('home_pending_imports_dismiss_btn')),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(clearCalls, 0);
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);

        // 3) Verified clean but native clear returns false -> keeps banner.
        scanPayload = <String, Object?>{
          'batches': const <Object?>[],
          'unreadableCount': 0,
          'inProgressCount': 0,
        };
        await tester.tap(
          find.byKey(const Key('home_pending_imports_dismiss_btn')),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(clearCalls, 1);
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);

        // 4) Verified clean + native clear succeeds + zero remaining files -> clears banner.
        clearReturn = true;
        remainingFiles = const <String>[];
        await tester.tap(
          find.byKey(const Key('home_pending_imports_dismiss_btn')),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(clearCalls, 2);
        expect(stores.library.pendingImportFilesNotifier.value, isEmpty);

        await unmountHome(tester);
      },
    );
  });
}
