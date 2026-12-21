import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/main.dart'
    show scanPendingImportsForStartup;
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/album_action_sheets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);

Map<String, Object?> _photoMap(int index, {required String opId}) {
  return <String, Object?>{
    'path': '/private/user_photos/$opId.$index.photo',
    'width': 1080,
    'height': 1440,
    'aspectHint': 'portrait',
    'dateLabel': '2026.12.20',
    'timeLabel': '18:00',
    'createdAtMs': 1797760000000 + index,
    'mediaType': 'still',
  };
}

ImportedPhotoRecord _photoRecord(int index, {required String opId}) {
  return ImportedPhotoRecord.fromMap(
    _photoMap(index, opId: opId),
    operationId: opId,
    itemIndex: index,
  );
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    BackgroundImportCoordinator.instance.resetForTesting();
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_storageChannel, null);
  });

  group('V12.5 Stage A - Unified Commit, C-02b, and Idle Rescan', () {
    testWidgets(
      'A1-1: home_layout resume rebuilds missing ImportTriageStore before ack and blocks ack on triage write failure',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final seedAlbum = buildTestSeasideAlbum().copyWith(
          albumId: 'album_a1_1',
        );
        final files = <String, String>{
          'library_state.json': jsonEncode(<String, Object?>{
            'albums': <Object?>[seedAlbum.toJson()],
          }),
        };
        var failTriageWrite = true;
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final args = call.arguments as Map<Object?, Object?>?;
          final name = args?['fileName'] as String? ?? '';
          switch (call.method) {
            case 'read':
              return files[name];
            case 'readDetailed':
              return <String, Object?>{
                'ok': true,
                'exists': files.containsKey(name),
                'content': files[name],
              };
            case 'write':
              files[name] = args?['content'] as String? ?? '';
              return true;
            case 'writeDetailed':
              if (name == 'import_triage_state.json' && failTriageWrite) {
                return const <String, Object?>{
                  'ok': false,
                  'errorCode': 'disk_full',
                };
              }
              files[name] = args?['content'] as String? ?? '';
              return const <String, Object?>{'ok': true};
            default:
              return true;
          }
        });

        final acked = <String>[];
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return <String, Object?>{
              'batches': <Object?>[
                <String, Object?>{
                  'operationId': 'op_a1_1',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _photoMap(0, opId: 'op_a1_1'),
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

        final library = AlbumLibraryStore(useDetailedStorage: true);
        final interactions = MemoryInteractionStore();
        await library.load();
        await interactions.load();
        // Photo already committed in library, but triage state is missing.
        await library.addPhotosToAlbum('album_a1_1', <ImportedPhotoRecord>[
          _photoRecord(0, opId: 'op_a1_1'),
        ]);
        await library.flushChanges();
        library.setPendingImportBannerState(
          const PendingImportBannerState(pendingConfirmation: true),
        );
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

        // 1) Triage write fails -> MUST NOT acknowledge journal and MUST keep banner.
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(acked, isEmpty);
        expect(files.containsKey('import_triage_state.json'), isFalse);
        expect(
          library.pendingImportBannerNotifier.value.hasPendingWork,
          isTrue,
        );

        // 2) Triage write succeeds -> triage is reconstructed BEFORE ack, then ack succeeds.
        failTriageWrite = false;
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(acked, const <String>['op_a1_1']);
        expect(files.containsKey('import_triage_state.json'), isTrue);
        final visible = await ImportTriageStore.forTesting().visibleBatches(
          (_) => true,
        );
        expect(visible.single.pendingPhotoIds, const <String>[
          'import:op_a1_1:0',
        ]);
        expect(
          library.pendingImportBannerNotifier.value.hasPendingWork,
          isFalse,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'A1-2: saveImportedPhotos writes triage before ack and returns false when ack returns false',
      (tester) async {
        final seedAlbum = buildTestSeasideAlbum().copyWith(
          albumId: 'album_a1_2',
        );
        final files = <String, String>{
          'library_state.json': jsonEncode(<String, Object?>{
            'albums': <Object?>[seedAlbum.toJson()],
          }),
        };
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final args = call.arguments as Map<Object?, Object?>?;
          final name = args?['fileName'] as String? ?? '';
          if (call.method == 'readDetailed') {
            return <String, Object?>{
              'ok': true,
              'exists': files.containsKey(name),
              'content': files[name],
            };
          }
          if (call.method == 'writeDetailed') {
            files[name] = args?['content'] as String? ?? '';
            return const <String, Object?>{'ok': true};
          }
          return true;
        });

        var allowAck = false;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'acknowledgeImport') {
            expect(files.containsKey('import_triage_state.json'), isTrue);
            return allowAck;
          }
          return null;
        });

        final library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        addTearDown(library.dispose);

        final rec = _photoRecord(0, opId: 'op_a1_2');
        await library.addPhotosToAlbum('album_a1_2', <ImportedPhotoRecord>[
          rec,
        ]);

        late BuildContext context;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) {
                  context = ctx;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        // Ack fails -> saveImportedPhotos must return false (never swallow ack failure).
        expect(
          await saveImportedPhotos(
            context,
            library,
            <ImportedPhotoRecord>[rec],
            theme: AdaptivePhotoTheme.fallbackLight,
          ),
          isFalse,
        );
        final batches = await ImportTriageStore.forTesting().visibleBatches(
          (_) => true,
        );
        expect(batches.single.pendingPhotoIds, const <String>[
          'import:op_a1_2:0',
        ]);

        // Mark completed before second retry -> retry must NOT duplicate triage or reset completion.
        await ImportTriageStore.forTesting().setCompleted(
          batchId: batches.single.id,
          photoIds: const <String>['import:op_a1_2:0'],
          completed: true,
          canView: (_) => true,
        );
        allowAck = true;
        expect(
          await saveImportedPhotos(
            context,
            library,
            <ImportedPhotoRecord>[rec],
            theme: AdaptivePhotoTheme.fallbackLight,
          ),
          isTrue,
        );
        final afterRetry = await ImportTriageStore.forTesting().visibleBatches(
          (_) => true,
        );
        expect(afterRetry.length, 1);
        expect(afterRetry.single.completedPhotoIds, const <String>[
          'import:op_a1_2:0',
        ]);
        expect(afterRetry.single.pendingPhotoIds, isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test(
      'A2-1 (C-02b): journal_write_failed with committed records preserves photos and operationId without acknowledging',
      () async {
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'importUrisDetailed') {
            return <String, Object?>{
              'operationId': 'op_c02b_fix',
              'status': 'partial',
              'journalPersisted': false,
              'errorCode': 'journal_write_failed',
              'items': <Object?>[
                <String, Object?>{
                  'index': 0,
                  'record': _photoMap(0, opId: 'op_c02b_fix'),
                },
                <String, Object?>{
                  'index': 1,
                  'errorCode': 'io_error',
                },
              ],
            };
          }
          return null;
        });

        final decoded = await MediaImportService.instance.importUrisDetailed(
          const <String>[
            'content://synthetic.test/c02b/0',
            'content://synthetic.test/c02b/1',
          ],
        );
        expect(decoded.operationId, 'op_c02b_fix');
        expect(decoded.status, MediaImportStatus.partial);
        expect(decoded.photos.length, 1);
        expect(decoded.photos.single.stablePhotoId, 'import:op_c02b_fix:0');
        expect(decoded.failedItems, const <int, String>{1: 'io_error'});

        // Legacy 5232 native shape (status: "failure" + errorCode: "journal_write_failed" + committed records)
        // must also preserve committed records instead of dropping them.
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'importUrisDetailed') {
            return <String, Object?>{
              'operationId': 'op_c02b_legacy',
              'status': 'failure',
              'errorCode': 'journal_write_failed',
              'items': <Object?>[
                <String, Object?>{
                  'index': 0,
                  'record': _photoMap(0, opId: 'op_c02b_legacy'),
                },
              ],
            };
          }
          return null;
        });
        final legacyDecoded = await MediaImportService.instance
            .importUrisDetailed(
              const <String>['content://synthetic.test/c02b/legacy0'],
            );
        expect(legacyDecoded.operationId, 'op_c02b_legacy');
        expect(legacyDecoded.photos.length, 1);
        expect(
          legacyDecoded.photos.single.stablePhotoId,
          'import:op_c02b_legacy:0',
        );
      },
    );

    test('E: late staging scan cannot repopulate a restored library', () async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'readDetailed') return {'ok': true, 'exists': false};
        return true;
      });
      final library = AlbumLibraryStore(useDetailedStorage: true);
      final coordinator = BackgroundImportCoordinator.forTesting();
      addTearDown(library.dispose);
      addTearDown(coordinator.dispose);
      await library.load();
      var crossedRestore = false;
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'listPendingImports') return {'batches': []};
        if (call.method == 'getPendingImportFiles') {
          expect(coordinator.tryBeginLibraryRestore(), isTrue);
          coordinator.resetForLibraryRestore();
          library.clearPendingImportFiles();
          coordinator.endLibraryRestore();
          crossedRestore = true;
          return ['/cache/old_library.part'];
        }
        return null;
      });
      await scanPendingImportsForStartup(
        libraryStore: library,
        coordinator: coordinator,
      );
      expect(crossedRestore, isTrue);
      expect(library.pendingImportBannerNotifier.value.hasPendingWork, isFalse);
    });

    test(
      'A3-1: startup scan suppressed by concurrent import automatically rescans once import finishes',
      () async {
        final seedAlbum = buildTestSeasideAlbum().copyWith(
          albumId: 'album_a3_1',
        );
        final files = <String, String>{
          'library_state.json': jsonEncode(<String, Object?>{
            'albums': <Object?>[seedAlbum.toJson()],
          }),
        };
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final args = call.arguments as Map<Object?, Object?>?;
          final name = args?['fileName'] as String? ?? '';
          if (call.method == 'readDetailed') {
            return <String, Object?>{
              'ok': true,
              'exists': files.containsKey(name),
              'content': files[name],
            };
          }
          if (call.method == 'writeDetailed') {
            files[name] = args?['content'] as String? ?? '';
            return const <String, Object?>{'ok': true};
          }
          return true;
        });

        final library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        final importGate = Completer<void>();
        final coordinator = BackgroundImportCoordinator.forTesting(
          completedDisplayDuration: Duration.zero,
          batchImporter:
              (uris, {required spaceSaver, required maxCount}) async {
                await importGate.future;
                return MediaImportResult(
                  operationId: 'op_live_bg',
                  status: MediaImportStatus.success,
                  photos: <ImportedPhotoRecord>[
                    _photoRecord(0, opId: 'op_live_bg'),
                  ],
                  failureCount: 0,
                );
              },
          acknowledgeImporter: (_) async => true,
        );
        addTearDown(() {
          coordinator.dispose();
          library.dispose();
        });

        var pendingScanCount = 0;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            pendingScanCount++;
            return const <String, Object?>{
              'batches': <Object?>[],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>['/private/cache/old_orphan.0.part'];
          }
          return null;
        });

        // Start a live import before startup scan runs.
        final importDone = Completer<BackgroundImportSummary>();
        coordinator.enqueueUriImport(
          uris: const <String>['content://synthetic.test/a3/live'],
          targetAlbumId: 'album_a3_1',
          onBatchImported: (_, _) {},
          onCompleted: importDone.complete,
        );
        expect(coordinator.hasActiveOrQueuedWork, isTrue);

        // Startup scan suppresses transient staging files while import is active.
        await scanPendingImportsForStartup(
          libraryStore: library,
          coordinator: coordinator,
        );
        expect(pendingScanCount, 1);
        expect(
          library.pendingImportBannerNotifier.value.hasPendingWork,
          isFalse,
        );

        // Once the concurrent import finishes and goes idle, startup scan must rescan
        // and surface the previously suppressed old staging file.
        importGate.complete();
        await importDone.future;
        for (var i = 0; i < 20 && pendingScanCount < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }

        expect(pendingScanCount, greaterThanOrEqualTo(2));
        expect(
          library.pendingImportBannerNotifier.value.stagingFiles,
          const <String>['/private/cache/old_orphan.0.part'],
        );
      },
    );

    test(
      'A2-2 (C-02b): BackgroundImportCoordinator commits photos when journalPersisted is false and withholds ack',
      () async {
        final seedAlbum = buildTestSeasideAlbum().copyWith(
          albumId: 'album_a2_2',
        );
        final files = <String, String>{
          'library_state.json': jsonEncode(<String, Object?>{
            'albums': <Object?>[seedAlbum.toJson()],
          }),
        };
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final args = call.arguments as Map<Object?, Object?>?;
          final name = args?['fileName'] as String? ?? '';
          if (call.method == 'readDetailed') {
            return <String, Object?>{
              'ok': true,
              'exists': files.containsKey(name),
              'content': files[name],
            };
          }
          if (call.method == 'writeDetailed') {
            files[name] = args?['content'] as String? ?? '';
            return const <String, Object?>{'ok': true};
          }
          return true;
        });

        final library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        final triage = ImportTriageStore.forTesting();
        final acked = <String>[];
        final done = Completer<BackgroundImportSummary>();
        final coordinator = BackgroundImportCoordinator.forTesting(
          completedDisplayDuration: Duration.zero,
          triageStore: triage,
          batchImporter:
              (uris, {required spaceSaver, required maxCount}) async {
                return MediaImportResult(
                  operationId: 'op_jwf_coord',
                  status: MediaImportStatus.partial,
                  photos: <ImportedPhotoRecord>[
                    _photoRecord(0, opId: 'op_jwf_coord'),
                  ],
                  failureCount: 1,
                  failedItems: const <int, String>{1: 'disk_full'},
                  journalPersisted: false,
                  errorCode: 'journal_write_failed',
                );
              },
          acknowledgeImporter: (opId) async {
            acked.add(opId);
            return true;
          },
        );
        addTearDown(() {
          coordinator.dispose();
          library.dispose();
        });

        coordinator.enqueueUriImport(
          uris: const <String>[
            'content://synthetic.test/a2_2/0',
            'content://synthetic.test/a2_2/1',
          ],
          targetAlbumId: 'album_a2_2',
          libraryStore: library,
          onCompleted: done.complete,
        );
        final summary = await done.future;
        await Future<void>.delayed(Duration.zero);

        expect(
          library.containsPhotoPath('/private/user_photos/op_jwf_coord.0.photo'),
          isTrue,
        );
        expect(summary.succeededCount, 1);
        expect(summary.failedCount, 1);
        expect(summary.persistenceFailed, isTrue);
        expect(summary.persistenceErrorCode, 'journal_write_failed');
        expect(acked, isEmpty);
      },
    );

    test(
      'A1-3: ImportTriageStore.recordOperationChunk allocates immutable attempt IDs and skips already-completed photos',
      () async {
        String? stored;
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'readDetailed') {
            return <String, Object?>{
              'ok': true,
              'exists': stored != null,
              'content': stored,
            };
          }
          if (call.method == 'writeDetailed') {
            stored = (call.arguments as Map<Object?, Object?>)['content']
                as String;
            return const <String, Object?>{'ok': true};
          }
          return null;
        });

        final store = ImportTriageStore.forTesting();
        await store.recordOperationChunk(
          operationId: 'op_chunked',
          createdAtMs: 100,
          photoIds: const <String>['import:op_chunked:0'],
        );
        await store.setCompleted(
          batchId: 'op_triage:op_chunked',
          photoIds: const <String>['import:op_chunked:0'],
          completed: true,
          canView: (_) => true,
        );

        // Second recovery for same op with already-completed photo + newly attached photo:
        // must NOT throw StateError, must NOT duplicate photo 0, and must allocate immutable ID for photo 1.
        await store.recordOperationChunk(
          operationId: 'op_chunked',
          createdAtMs: 200,
          photoIds: const <String>[
            'import:op_chunked:0',
            'import:op_chunked:1',
          ],
        );

        final batches = await store.visibleBatches((_) => true);
        expect(batches.length, 2);
        expect(batches[0].id, 'op_triage:op_chunked');
        expect(batches[0].completedPhotoIds, const <String>[
          'import:op_chunked:0',
        ]);
        expect(batches[0].pendingPhotoIds, isEmpty);
        expect(batches[1].id, 'op_triage:op_chunked:a1');
        expect(batches[1].pendingPhotoIds, const <String>[
          'import:op_chunked:1',
        ]);
      },
    );
  });
}
