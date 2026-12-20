import 'dart:async';

import 'package:couple_photo_prototype/main.dart'
    show scanPendingImportsForStartup;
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

    testWidgets(
      'R3-1: getPendingImportFiles read failure must NOT be treated as empty to dismiss the recovery banner',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          return true;
        });

        var clearCalls = 0;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return const <String, Object?>{
              'batches': <Object?>[],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'getPendingImportFiles') {
            throw PlatformException(
              code: 'io_error',
              message: 'Synthetic staging enumeration failure',
            );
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
        // Staging enumeration failed -> banner must remain visible for retry.
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);
        expect(
          find.byKey(const Key('home_pending_imports_banner')),
          findsOneWidget,
        );

        await unmountHome(tester);
      },
    );

    testWidgets(
      'R3-2: already-attached photo in a dirty/unpersisted library must NOT acknowledge the native journal',
      (tester) async {
        var allowLibraryWrite = true;
        String? libraryJson;
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final args = call.arguments as Map<Object?, Object?>?;
          final name = args?['fileName'] as String? ?? '';
          if (call.method == 'read') {
            return name == 'library_state.json' ? libraryJson : null;
          }
          if (call.method == 'write') {
            if (name == 'library_state.json') {
              if (!allowLibraryWrite) return false;
              libraryJson = args?['content'] as String?;
            }
            return true;
          }
          return true;
        });

        final acked = <String>[];
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return <String, Object?>{
              'batches': <Object?>[
                <String, Object?>{
                  'operationId': 'op_r3_dirty',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _photoPayload(0, opId: 'op_r3_dirty'),
                    },
                  ],
                },
              ],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'acknowledgeImport') {
            acked.add(
              (call.arguments as Map<Object?, Object?>)['operationId']
                  as String,
            );
            return true;
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>[];
          }
          return null;
        });

        final stores = await mountHomeWithPendingBanner(tester);
        // Attach the photo in memory, but fail disk persistence so library stays dirty.
        allowLibraryWrite = false;
        await stores.library.addPhotosToAlbum(
          stores.library.albums.first.albumId,
          <ImportedPhotoRecord>[
            ImportedPhotoRecord.fromMap(
              _photoPayload(0, opId: 'op_r3_dirty'),
              operationId: 'op_r3_dirty',
              itemIndex: 0,
            ),
          ],
        );
        await expectLater(stores.library.flushChanges(), throwsStateError);
        expect(stores.library.hasUnpersistedChanges, isTrue);

        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // Dirty/unpersisted library must never acknowledge the journal.
        expect(acked, isEmpty);
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);

        // Once disk writes succeed, retry flushes cleanly and acknowledges.
        allowLibraryWrite = true;
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(acked, const <String>['op_r3_dirty']);
        expect(stores.library.pendingImportFilesNotifier.value, isEmpty);

        await unmountHome(tester);
      },
    );

    testWidgets(
      'R3-3: active background import blocks automatic resume from acknowledging journals or dismissing banner',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          return true;
        });

        final hold = Completer<void>();
        final acked = <String>[];
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'importUrisDetailed') {
            await hold.future;
            return const <String, Object?>{
              'operationId': 'op_bg_active',
              'status': 'cancelled',
              'items': <Object?>[],
            };
          }
          if (call.method == 'listPendingImports') {
            return <String, Object?>{
              'batches': <Object?>[
                <String, Object?>{
                  'operationId': 'op_r3_waiting',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _photoPayload(0, opId: 'op_r3_waiting'),
                    },
                  ],
                },
              ],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'acknowledgeImport') {
            acked.add(
              (call.arguments as Map<Object?, Object?>)['operationId']
                  as String,
            );
            return true;
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>[];
          }
          return null;
        });

        final stores = await mountHomeWithPendingBanner(tester);
        BackgroundImportCoordinator.instance.enqueueUriImport(
          uris: const <String>['content://synthetic.test/r3/active'],
          targetAlbumId: stores.library.albums.first.albumId,
          onBatchImported: (_, _) {},
        );
        await tester.pump();
        expect(BackgroundImportCoordinator.instance.hasActiveOrQueuedWork, isTrue);

        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(acked, isEmpty);
        expect(stores.library.pendingImportFilesNotifier.value, isNotEmpty);

        BackgroundImportCoordinator.instance.resetForTesting();
        hold.complete();
        await unmountHome(tester);
      },
    );

    testWidgets(
      'R3-4: startup scan surfaces retry banner for corrupted journal with zero .part files without fabricating paths, and survives mid-scan new import',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          return true;
        });

        var unreadable = true;
        var scanCalls = 0;
        final acked = <String>[];
        final midScanTrigger = Completer<void>();
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            scanCalls++;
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
                  'operationId': 'op_startup_ok',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _photoPayload(0, opId: 'op_startup_ok'),
                    },
                  ],
                },
              ],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>[];
          }
          if (call.method == 'acknowledgeImport') {
            acked.add(
              (call.arguments as Map<Object?, Object?>)['operationId']
                  as String,
            );
            return true;
          }
          if (call.method == 'importUrisDetailed') {
            await midScanTrigger.future;
            return const <String, Object?>{
              'operationId': 'op_mid_scan',
              'status': 'cancelled',
              'items': <Object?>[],
            };
          }
          return null;
        });

        final stores = await mountHomeWithPendingBanner(
          tester,
          pendingFiles: const <String>[],
        );
        expect(find.byKey(const Key('home_pending_imports_banner')), findsNothing);

        // Run real startup scan: only corrupted journal on disk, zero .part files.
        await scanPendingImportsForStartup(libraryStore: stores.library);
        await tester.pump(const Duration(milliseconds: 200));

        expect(scanCalls, 1);
        // Must NOT fabricate any file path or photo count.
        expect(stores.library.pendingImportFilesNotifier.value, isEmpty);
        final bannerState = stores.library.pendingImportBannerNotifier.value;
        expect(bannerState.hasPendingWork, isTrue);
        expect(bannerState.stagingFiles, isEmpty);
        expect(bannerState.recoverablePhotoCount, 0);
        expect(bannerState.unverifiedIssueCount, 1);
        expect(
          find.byKey(const Key('home_pending_imports_banner')),
          findsOneWidget,
        );
        expect(
          find.textContaining('未核实或暂不可读'),
          findsOneWidget,
        );

        // Once journal becomes readable, tapping resume recovers and clears banner.
        unreadable = false;
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(acked, const <String>['op_startup_ok']);
        expect(
          stores.library.pendingImportBannerNotifier.value.hasPendingWork,
          isFalse,
        );

        // A ready journal can outlive library persistence if acknowledgement was interrupted.
        await scanPendingImportsForStartup(libraryStore: stores.library);
        await tester.pump(const Duration(milliseconds: 200));
        final pending = stores.library.pendingImportBannerNotifier.value;
        expect(pending.recoverablePhotoCount, 0);
        expect(pending.stagingFiles, isEmpty);
        expect(pending.hasPendingWork, isTrue);
        expect(find.byKey(const Key('home_pending_imports_banner')), findsOneWidget);
        stores.library.clearPendingImportFiles();

        // Mid-scan concurrent import must NOT surface transient .part as orphan banner.
        var enqueuedMidScan = false;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            if (!enqueuedMidScan) {
              enqueuedMidScan = true;
              BackgroundImportCoordinator.instance.enqueueUriImport(
                uris: const <String>['content://synthetic.test/mid_scan/0'],
                targetAlbumId: stores.library.albums.first.albumId,
                onBatchImported: (_, _) {},
              );
            }
            return const <String, Object?>{
              'batches': <Object?>[],
              'unreadableCount': 0,
              'inProgressCount': 1,
            };
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>['/private/cache/op_mid_scan.0.part'];
          }
          if (call.method == 'importUrisDetailed') {
            await midScanTrigger.future;
            return const <String, Object?>{
              'operationId': 'op_mid_scan',
              'status': 'cancelled',
              'items': <Object?>[],
            };
          }
          return null;
        });

        await scanPendingImportsForStartup(libraryStore: stores.library);
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          stores.library.pendingImportBannerNotifier.value.hasPendingWork,
          isFalse,
        );

        BackgroundImportCoordinator.instance.resetForTesting();
        midScanTrigger.complete();
        await unmountHome(tester);
      },
    );

    testWidgets(
      'R3-5: ownership mismatch blocks acknowledging conflicting batch while still acknowledging verified independent batch',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          return true;
        });

        final acked = <String>[];
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return <String, Object?>{
              'batches': <Object?>[
                // Batch 1: path already attached under a DIFFERENT stable opId -> ownership conflict.
                <String, Object?>{
                  'operationId': 'op_conflict',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _photoPayload(0, opId: 'op_other_owner'),
                    },
                  ],
                },
                // Batch 2: clean, independent batch with matching ownership.
                <String, Object?>{
                  'operationId': 'op_verified_ok',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _photoPayload(0, opId: 'op_verified_ok'),
                    },
                  ],
                },
              ],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'acknowledgeImport') {
            acked.add(
              (call.arguments as Map<Object?, Object?>)['operationId']
                  as String,
            );
            return true;
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>[];
          }
          return null;
        });

        final stores = await mountHomeWithPendingBanner(tester);
        // Pre-commit the conflicting path under 'op_other_owner' stable ID.
        await stores.library.addPhotosToAlbum(
          stores.library.albums.first.albumId,
          <ImportedPhotoRecord>[
            ImportedPhotoRecord.fromMap(
              _photoPayload(0, opId: 'op_other_owner'),
              operationId: 'op_other_owner',
              itemIndex: 0,
            ),
            ImportedPhotoRecord.fromMap(
              _photoPayload(0, opId: 'op_verified_ok'),
              operationId: 'op_verified_ok',
              itemIndex: 0,
            ),
          ],
        );
        await stores.library.flushChanges();

        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // Only the verified independent batch is acknowledged; conflicting batch is retained.
        expect(acked, const <String>['op_verified_ok']);
        expect(acked, isNot(contains('op_conflict')));
        expect(acked, isNot(contains('op_other_owner')));
        expect(
          stores.library.pendingImportBannerNotifier.value.hasPendingWork,
          isTrue,
        );

        await unmountHome(tester);
      },
    );
  });
}
