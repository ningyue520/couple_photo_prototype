import 'dart:async';
import 'dart:convert';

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

Map<String, Object?> _syntheticPhotoPayload(
  int index, {
  required String opId,
}) {
  return <String, Object?>{
    'path': '/private/user_photos/$opId.$index.photo',
    'width': 1080,
    'height': 1440,
    'aspectHint': 'portrait',
    'dateLabel': '2026.12.20',
    'timeLabel': '11:00',
    'createdAtMs': 1797751000000 + index,
    'mediaType': 'still',
  };
}

ImportedPhotoRecord _syntheticRecord(int index, {required String opId}) {
  return ImportedPhotoRecord.fromMap(
    _syntheticPhotoPayload(index, opId: opId),
    operationId: opId,
    itemIndex: index,
  );
}

Future<T> _pumpUntilCompleted<T>(
  WidgetTester tester,
  Completer<T> completer, {
  int maxPumps = 40,
}) async {
  for (var i = 0; i < maxPumps && !completer.isCompleted; i++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
  expect(completer.isCompleted, isTrue);
  return completer.future;
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_storageChannel, null);
  });

  group('V12.5 Stage 0 Baseline - Import Recovery Crash Points (5232)', () {
    test(
      'BASELINE OBSERVATION (5232) C-01a: library flush succeeds but triage write fails leaves photo committed without triage and withholds ack',
      () async {
        // Exercises the real BackgroundImportCoordinator -> AlbumLibraryStore ->
        // ImportTriageStore call chain when library_state.json commits cleanly
        // but import_triage_state.json fails with disk_full.
        final seedAlbum = buildTestSeasideAlbum().copyWith(
          albumId: 'album_c01a',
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
            if (name == 'import_triage_state.json') {
              return const <String, Object?>{
                'ok': false,
                'errorCode': 'disk_full',
              };
            }
            files[name] = args?['content'] as String? ?? '';
            return const <String, Object?>{'ok': true};
          }
          return true;
        });

        final library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        final triage = ImportTriageStore.forTesting();
        final acknowledged = <String>[];
        final completed = Completer<BackgroundImportSummary>();
        final coordinator = BackgroundImportCoordinator.forTesting(
          completedDisplayDuration: Duration.zero,
          triageStore: triage,
          batchImporter:
              (uris, {required spaceSaver, required maxCount}) async {
                return MediaImportResult(
                  operationId: 'op_c01a',
                  status: MediaImportStatus.success,
                  photos: <ImportedPhotoRecord>[
                    _syntheticRecord(0, opId: 'op_c01a'),
                  ],
                  failureCount: 0,
                );
              },
          acknowledgeImporter: (opId) async {
            acknowledged.add(opId);
            return true;
          },
        );
        addTearDown(() {
          coordinator.dispose();
          library.dispose();
        });

        coordinator.enqueueUriImport(
          uris: const <String>['content://synthetic.test/c01a/0'],
          targetAlbumId: 'album_c01a',
          libraryStore: library,
          onCompleted: completed.complete,
        );
        final summary = await completed.future;
        await Future<void>.delayed(Duration.zero);

        // Photo is durably written into library_state.json.
        expect(
          files['library_state.json'],
          contains('/private/user_photos/op_c01a.0.photo'),
        );
        expect(
          library.containsPhotoPath('/private/user_photos/op_c01a.0.photo'),
          isTrue,
        );
        // Triage file was not created, persistenceFailed is flagged, and journal
        // acknowledgement is withheld.
        expect(files.containsKey('import_triage_state.json'), isFalse);
        expect(summary.persistenceFailed, isTrue);
        expect(acknowledged, isEmpty);
      },
    );

    testWidgets(
      'BASELINE OBSERVATION (5232) C-01b: home_layout resume acknowledges already-committed journal without global cleanup (triage backfill deferred to V12.5)',
      (tester) async {
        // After the Stage 0 recovery guard fix, automatic resume no longer
        // invokes global clearPendingImportFiles(), and only clears the home
        // banner after verified native ack + empty getPendingImportFiles().
        // Triage backfill remains out of scope for Stage 0 and deferred to V12.5.
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final files = <String, String>{};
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
              files[name] = args?['content'] as String? ?? '';
              return const <String, Object?>{'ok': true};
            default:
              return true;
          }
        });

        final acknowledged = <String>[];
        var clearedPendingFiles = 0;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return <String, Object?>{
              'batches': <Object?>[
                <String, Object?>{
                  'operationId': 'op_c01b',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _syntheticPhotoPayload(0, opId: 'op_c01b'),
                    },
                  ],
                },
              ],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'acknowledgeImport') {
            final args = call.arguments as Map<Object?, Object?>;
            acknowledged.add(args['operationId'] as String);
            return true;
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>[];
          }
          if (call.method == 'clearPendingImportFiles') {
            clearedPendingFiles++;
            return true;
          }
          return null;
        });

        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore();
        await library.load();
        await interactions.load();
        final album = library.createAlbum(title: 'Synthetic Recovery');
        // Commit the photo into the library without recording any triage batch.
        await library.addPhotosToAlbum(album.albumId, <ImportedPhotoRecord>[
          _syntheticRecord(0, opId: 'op_c01b'),
        ]);
        await library.flushChanges();
        library.setPendingImportFiles(const <String>[
          '/private/cache/op_c01b.0.part',
        ]);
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

        final resumeBtn = find.byKey(
          const Key('home_pending_imports_resume_btn'),
        );
        expect(resumeBtn, findsOneWidget);
        await tester.tap(resumeBtn);
        await tester.pump(const Duration(milliseconds: 300));

        // Automatic resume acknowledges the opId without invoking global cleanup.
        expect(acknowledged, const <String>['op_c01b']);
        expect(clearedPendingFiles, 0);
        expect(files.containsKey('import_triage_state.json'), isFalse);
        expect(library.pendingImportFilesNotifier.value, isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'BASELINE OBSERVATION (5232) C-01c: home_layout resume commits unclaimed photos and acknowledges without global cleanup (triage deferred to V12.5)',
      (tester) async {
        // After the Stage 0 recovery guard fix, automatic resume commits
        // unclaimed photos, checks explicit ack results, and avoids invoking
        // global clearPendingImportFiles(). Triage integration remains V12.5 scope.
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final files = <String, String>{};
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
              files[name] = args?['content'] as String? ?? '';
              return const <String, Object?>{'ok': true};
            default:
              return true;
          }
        });

        final acknowledged = <String>[];
        var clearedPendingFiles = 0;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return <String, Object?>{
              'batches': <Object?>[
                <String, Object?>{
                  'operationId': 'op_c01c',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _syntheticPhotoPayload(0, opId: 'op_c01c'),
                    },
                  ],
                },
              ],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'acknowledgeImport') {
            final args = call.arguments as Map<Object?, Object?>;
            acknowledged.add(args['operationId'] as String);
            return true;
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>[];
          }
          if (call.method == 'clearPendingImportFiles') {
            clearedPendingFiles++;
            return true;
          }
          return null;
        });

        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore();
        await library.load();
        await interactions.load();
        // Single album ensures _handleResumePendingImports auto-selects it.
        library.createAlbum(title: 'Only Album');
        await library.flushChanges();
        library.setPendingImportFiles(const <String>[
          '/private/user_photos/op_c01c.0.photo',
        ]);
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
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          library.containsPhotoPath('/private/user_photos/op_c01c.0.photo'),
          isTrue,
        );
        expect(acknowledged, const <String>['op_c01c']);
        expect(clearedPendingFiles, 0);
        expect(files.containsKey('import_triage_state.json'), isFalse);
        expect(library.pendingImportFilesNotifier.value, isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'BASELINE OBSERVATION (5232) C-02a: zero-success import skips persistence/ack and disappears after 2.4s',
      (tester) async {
        // BASELINE OBSERVATION (5232): When every item in a batch fails,
        // BackgroundImportCoordinator writes neither library nor triage state,
        // emits failed status, and clears lastSummary after 2400ms.
        final files = <String, String>{
          'library_state.json': jsonEncode(<String, Object?>{
            'albums': <Object?>[
              buildTestSeasideAlbum().copyWith(albumId: 'album_c02a').toJson(),
            ],
          }),
        };
        var storageWrites = 0;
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
            storageWrites++;
            files[name] = args?['content'] as String? ?? '';
            return const <String, Object?>{'ok': true};
          }
          return true;
        });

        final library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        final triage = ImportTriageStore.forTesting();
        final acknowledged = <String>[];
        final coordinator = BackgroundImportCoordinator.forTesting(
          triageStore: triage,
          batchImporter:
              (uris, {required spaceSaver, required maxCount}) async {
                return const MediaImportResult(
                  operationId: 'op_c02a',
                  status: MediaImportStatus.failure,
                  photos: <ImportedPhotoRecord>[],
                  failureCount: 2,
                  failedItems: <int, String>{
                    0: 'interrupted',
                    1: 'interrupted',
                  },
                );
              },
          acknowledgeImporter: (opId) async {
            acknowledged.add(opId);
            return true;
          },
        );
        addTearDown(() {
          coordinator.dispose();
          library.dispose();
        });

        final completed = Completer<BackgroundImportSummary>();
        coordinator.enqueueUriImport(
          uris: const <String>[
            'content://synthetic.test/c02a/0',
            'content://synthetic.test/c02a/1',
          ],
          targetAlbumId: 'album_c02a',
          libraryStore: library,
          onCompleted: completed.complete,
        );
        final summary = await _pumpUntilCompleted(tester, completed);
        await tester.pump();

        expect(summary.succeededCount, 0);
        expect(summary.failedCount, 2);
        expect(coordinator.state.status, BackgroundImportStatus.failed);
        expect(storageWrites, 0);
        expect(acknowledged, isEmpty);
        expect(files.containsKey('import_triage_state.json'), isFalse);

        await tester.pump(const Duration(milliseconds: 2400));
        expect(coordinator.state.status, BackgroundImportStatus.idle);
        expect(coordinator.state.lastSummary, isNull);
      },
    );

    test(
      'BASELINE OBSERVATION (5232) C-02b: native journal_write_failed payload with committed records is discarded by _decodeResult',
      () async {
        // BASELINE OBSERVATION (5232): MediaImportController.finish() returns
        // {operationId, status: "failure", errorCode: "journal_write_failed",
        // items: [committed records...]} when journal persistence fails after
        // files are already committed to user_photos/. MediaImportService._decodeResult
        // rejects (status == failure && photos.isNotEmpty) with FormatException,
        // and _importDetailed converts it into an empty _failedResult.
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'importUrisDetailed') {
            return <String, Object?>{
              'operationId': 'op_jwf_1',
              'status': 'failure',
              'errorCode': 'journal_write_failed',
              'items': <Object?>[
                <String, Object?>{
                  'index': 0,
                  'record': _syntheticPhotoPayload(0, opId: 'op_jwf_1'),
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

        final result = await MediaImportService.instance.importUrisDetailed(
          const <String>[
            'content://synthetic.test/jwf/0',
            'content://synthetic.test/jwf/1',
          ],
        );

        // Baseline protocol mismatch: committed record, operationId, and
        // failure details are all silently dropped.
        expect(result.status, MediaImportStatus.failure);
        expect(result.operationId, isNull);
        expect(result.photos, isEmpty);
        expect(result.failureCount, 0);
        expect(result.failedItems, isEmpty);
      },
    );

    testWidgets(
      'RECOVERY GUARD C-03a: unreadable journal PlatformException preserves temp files and banner, then succeeds on retry',
      (tester) async {
        // Verifies the Stage 0 recovery guard fix for C-03a:
        // When listPendingImports fails with PlatformException, home_layout must
        // NOT invoke clearPendingImportFiles() or dismiss the banner, and a
        // subsequent retry once readable must recover and acknowledge cleanly.
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'read') return null;
          return true;
        });

        var journalReadable = false;
        var clearPendingCalls = 0;
        final acknowledged = <String>[];
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            if (!journalReadable) {
              throw PlatformException(
                code: 'io_error',
                message: 'Synthetic unreadable journal failure',
              );
            }
            return <String, Object?>{
              'batches': <Object?>[
                <String, Object?>{
                  'operationId': 'op_unreadable_recovered',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _syntheticPhotoPayload(
                        0,
                        opId: 'op_unreadable_recovered',
                      ),
                    },
                  ],
                },
              ],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          if (call.method == 'acknowledgeImport') {
            final args = call.arguments as Map<Object?, Object?>;
            acknowledged.add(args['operationId'] as String);
            return true;
          }
          if (call.method == 'getPendingImportFiles') {
            return const <String>[];
          }
          if (call.method == 'clearPendingImportFiles') {
            clearPendingCalls++;
            return true;
          }
          return null;
        });

        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore();
        await library.load();
        await interactions.load();
        library.createAlbum(title: 'Synthetic Recovery Target');
        await library.flushChanges();
        library.setPendingImportFiles(const <String>[
          '/private/camera_cache/op_unreadable.capture.part.jpg',
        ]);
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

        expect(
          find.byKey(const Key('home_pending_imports_banner')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // Unreadable journal must never trigger global cleanup or hide the banner.
        expect(clearPendingCalls, 0);
        expect(acknowledged, isEmpty);
        expect(
          library.pendingImportFilesNotifier.value,
          const <String>[
            '/private/camera_cache/op_unreadable.capture.part.jpg',
          ],
        );
        expect(
          find.byKey(const Key('home_pending_imports_banner')),
          findsOneWidget,
        );

        // Once the journal becomes readable again, retrying succeeds safely.
        journalReadable = true;
        await tester.tap(
          find.byKey(const Key('home_pending_imports_resume_btn')),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(clearPendingCalls, 0);
        expect(
          library.containsPhotoPath(
            '/private/user_photos/op_unreadable_recovered.0.photo',
          ),
          isTrue,
        );
        expect(acknowledged, const <String>['op_unreadable_recovered']);
        expect(library.pendingImportFilesNotifier.value, isEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
    );

    test(
      'RECOVERY GUARD C-03b: detailed scan isolates malformed entries while legacy listPendingImports still reports FormatException',
      () async {
        // Legacy listPendingImports() keeps throwing FormatException so existing
        // callers never mistake malformed entries for clean state, while
        // listPendingImportsDetailed() isolates healthy batches and counts malformed ones.
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') {
            return <String, Object?>{
              'batches': <Object?>[
                <String, Object?>{
                  'operationId': 'op_healthy',
                  'status': 'success',
                  'items': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'record': _syntheticPhotoPayload(0, opId: 'op_healthy'),
                    },
                  ],
                },
                <String, Object?>{
                  'operationId': 'op_corrupted',
                  'status': 'invalid_status_token',
                  'items': <Object?>[],
                },
              ],
              'unreadableCount': 0,
              'inProgressCount': 0,
            };
          }
          return null;
        });

        await expectLater(
          MediaImportService.instance.listPendingImports(),
          throwsFormatException,
        );

        final detailed = await MediaImportService.instance
            .listPendingImportsDetailed();
        expect(detailed.readFailed, isFalse);
        expect(detailed.legacyResponse, isFalse);
        expect(detailed.batches.length, 1);
        expect(detailed.batches.single.operationId, 'op_healthy');
        expect(detailed.malformedCount, 1);
        expect(detailed.hasUnresolvedIssues, isTrue);
        expect(detailed.isVerifiedClean, isFalse);
      },
    );

    testWidgets(
      'BASELINE OBSERVATION (5232) C-04: acknowledgeImport returning false is ignored by saveImportedPhotos and BackgroundImportCoordinator',
      (tester) async {
        // BASELINE OBSERVATION (5232): Both saveImportedPhotos and
        // BackgroundImportCoordinator ignore a false return value from
        // acknowledgeImport and report full completion without retry tracking.
        final seedAlbum = buildTestSeasideAlbum().copyWith(
          albumId: 'album_c04',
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

        var mediaAckAttempts = 0;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'acknowledgeImport') {
            mediaAckAttempts++;
            return false;
          }
          return null;
        });

        final library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        final triage = ImportTriageStore.forTesting();
        addTearDown(library.dispose);

        // Part 1: saveImportedPhotos returns true even when acknowledgeImport returns false.
        final manualRecord = _syntheticRecord(0, opId: 'op_c04_manual');
        await library.addPhotosToAlbum('album_c04', <ImportedPhotoRecord>[
          manualRecord,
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
        final saved = await saveImportedPhotos(
          context,
          library,
          <ImportedPhotoRecord>[manualRecord],
          theme: AdaptivePhotoTheme.fallbackLight,
        );
        expect(saved, isTrue);
        expect(mediaAckAttempts, 1);

        // Part 2: BackgroundImportCoordinator reports completed with
        // persistenceFailed == false even when acknowledgeImporter returns false.
        var coordinatorAckAttempts = 0;
        final completed = Completer<BackgroundImportSummary>();
        final coordinator = BackgroundImportCoordinator.forTesting(
          completedDisplayDuration: Duration.zero,
          triageStore: triage,
          batchImporter:
              (uris, {required spaceSaver, required maxCount}) async {
                return MediaImportResult(
                  operationId: 'op_c04_coord',
                  status: MediaImportStatus.success,
                  photos: <ImportedPhotoRecord>[
                    _syntheticRecord(0, opId: 'op_c04_coord'),
                  ],
                  failureCount: 0,
                );
              },
          acknowledgeImporter: (_) async {
            coordinatorAckAttempts++;
            return false;
          },
        );
        addTearDown(coordinator.dispose);

        coordinator.enqueueUriImport(
          uris: const <String>['content://synthetic.test/c04/0'],
          targetAlbumId: 'album_c04',
          libraryStore: library,
          onCompleted: completed.complete,
        );
        final summary = await _pumpUntilCompleted(tester, completed);
        await tester.pump();

        expect(coordinatorAckAttempts, 1);
        expect(summary.persistenceFailed, isFalse);
        expect(coordinator.state.status, BackgroundImportStatus.completed);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test(
      'BASELINE OBSERVATION (5232) C-05: ImportTriageStore is idempotent for same ID + same set, throws StateError for same ID + different set',
      () async {
        // Confirms the immutable-batch invariant of ImportTriageStore:
        // V12.5 must use per-chunk / per-attempt immutable triage IDs rather
        // than appending chunks under one shared batch ID.
        String? storedTriageJson;
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'readDetailed') {
            return <String, Object?>{
              'ok': true,
              'exists': storedTriageJson != null,
              'content': storedTriageJson,
            };
          }
          if (call.method == 'writeDetailed') {
            final args = call.arguments as Map<Object?, Object?>;
            storedTriageJson = args['content'] as String;
            return const <String, Object?>{'ok': true};
          }
          return null;
        });

        final store = ImportTriageStore.forTesting();
        await store.recordBatch(
          id: 'batch_c05',
          createdAtMs: 1797752000000,
          photoIds: const <String>['import:op1:0', 'import:op1:1'],
        );
        expect(
          await store.setCompleted(
            batchId: 'batch_c05',
            photoIds: const <String>['import:op1:0'],
            completed: true,
            canView: (_) => true,
          ),
          1,
        );

        // Same ID + same set (reordered): idempotent and preserves progress.
        await store.recordBatch(
          id: 'batch_c05',
          createdAtMs: 1797752000999,
          photoIds: const <String>['import:op1:1', 'import:op1:0'],
        );
        final beforeConflict = storedTriageJson;
        final visibleBefore = await store.visibleBatches((_) => true);
        expect(visibleBefore.single.completedPhotoIds, const <String>[
          'import:op1:0',
        ]);
        expect(visibleBefore.single.pendingPhotoIds, const <String>[
          'import:op1:1',
        ]);

        // Same ID + expanded photo set (simulating naive chunk append): throws StateError.
        await expectLater(
          store.recordBatch(
            id: 'batch_c05',
            createdAtMs: 1797752001000,
            photoIds: const <String>[
              'import:op1:0',
              'import:op1:1',
              'import:op2:0',
            ],
          ),
          throwsStateError,
        );

        // Same ID + different photo set of equal length: also throws StateError.
        await expectLater(
          store.recordBatch(
            id: 'batch_c05',
            createdAtMs: 1797752002000,
            photoIds: const <String>['import:op1:0', 'import:op2:0'],
          ),
          throwsStateError,
        );

        // Existing persisted triage state and completion progress remain intact.
        expect(storedTriageJson, beforeConflict);
        final visibleAfter = await store.visibleBatches((_) => true);
        expect(visibleAfter.single.completedPhotoIds, const <String>[
          'import:op1:0',
        ]);
        expect(visibleAfter.single.pendingPhotoIds, const <String>[
          'import:op1:1',
        ]);
      },
    );
  });
}
