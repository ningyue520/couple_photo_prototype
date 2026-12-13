import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/pages/editorial_collage_studio_page.dart';
import 'package:couple_photo_prototype/pages/local_media_picker_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/diagnostic_log_service.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/async_epoch_guard.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_vaultChannel, null);
  });

  group('V12.0 M1 — B-06 readDetailed error contract & transient I/O guard', () {
    test(
      'distinguishes transient io_error from corrupt_state via StorageReadException and blocks overwrite',
      () async {
        var writeAttempts = 0;
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          switch (call.method) {
            case 'readDetailed':
              return <String, Object?>{
                'ok': false,
                'exists': true,
                'errorCode': 'io_error',
                'recoveredFromBackup': false,
              };
            case 'write':
            case 'writeDetailed':
              writeAttempts++;
              return <String, Object?>{'ok': true};
            default:
              return null;
          }
        });

        final store = AlbumLibraryStore(useDetailedStorage: true);
        late Object caughtError;
        try {
          await store.load();
          fail('Expected StorageReadException on transient io_error');
        } catch (e) {
          caughtError = e;
        }

        expect(caughtError, isA<StorageReadException>());
        expect(caughtError, isA<FormatException>());
        final readErr = caughtError as StorageReadException;
        expect(readErr.errorCode, 'io_error');
        expect(readErr.isTransientIoOrBusy, isTrue);
        expect(readErr.isCorruptState, isFalse);
        expect(store.lastPersistenceErrorNotifier.value, 'io_error');

        // Must block accidental flush from overwriting un-loaded on-disk state
        await store.flush();
        expect(writeAttempts, 0);
        store.dispose();
      },
    );

    test(
      'marks genuine corrupt_state accurately without misclassifying as transient I/O',
      () async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          if (call.method == 'readDetailed') {
            return <String, Object?>{
              'ok': false,
              'exists': true,
              'errorCode': 'corrupt_state',
              'recoveredFromBackup': false,
            };
          }
          return null;
        });

        final store = AlbumLibraryStore(useDetailedStorage: true);
        await expectLater(
          store.load(),
          throwsA(
            isA<StorageReadException>()
                .having((e) => e.errorCode, 'errorCode', 'corrupt_state')
                .having((e) => e.isCorruptState, 'isCorruptState', isTrue)
                .having(
                  (e) => e.isTransientIoOrBusy,
                  'isTransientIoOrBusy',
                  isFalse,
                ),
          ),
        );
        expect(store.lastPersistenceErrorNotifier.value, 'corrupt_state');
        store.dispose();
      },
    );
  });

  group('V12.0 M1 — B-02 VaultStore transfer journal atomic confirmation', () {
    test(
      'blocks premature plaintext deletion and memory journal divergence when updateTransferJournal or completeTransferJournal fails',
      () async {
        final seed = buildTestSeasideAlbum();
        final soloPhoto = seed.photos.first.copyWith(
          id: 'p_vault_tx',
          assetPath: '/private/user_photos/p_vault_tx.photo',
          isLightTone: true,
        );
        final soloPhoto2 = seed.photos.first.copyWith(
          id: 'p_vault_tx_2',
          assetPath: '/private/user_photos/p_vault_tx_2.photo',
          isLightTone: true,
        );
        final album = seed.copyWith(
          albumId: 'alb_vault',
          photos: [soloPhoto, soloPhoto2],
          coverPhotoId: soloPhoto.id,
        );

        final storageFiles = <String, String>{
          'library_state.json': jsonEncode({
            'albums': [album.toJson()],
          }),
          'memories_state.json': jsonEncode({'hearts': {}, 'whispers': {}}),
        };
        final deletedMediaPaths = <String>[];
        var vaultStateJson = '';
        final diskJournals = <String, Map<String, dynamic>>{};
        var failCompletedPhaseUpdate = true;
        var failCompleteJournal = false;

        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          final fileName = (args['fileName'] as String?) ?? 'library_state.json';
          switch (call.method) {
            case 'read':
              return storageFiles[fileName];
            case 'readDetailed':
              final content = storageFiles[fileName];
              return <String, Object?>{
                'ok': true,
                'exists': content != null,
                'content': ?content,
                'recoveredFromBackup': false,
              };
            case 'write':
              storageFiles[fileName] = args['content'] as String;
              return true;
            case 'writeDetailed':
              storageFiles[fileName] = args['content'] as String;
              return <String, Object?>{'ok': true};
            default:
              return true;
          }
        });

        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'deletePhotoFile') {
            final path = (call.arguments as Map)['path'] as String;
            deletedMediaPaths.add(path);
            return true;
          }
          return true;
        });

        messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          switch (call.method) {
            case 'getVaultStatus':
              return <String, Object?>{
                'initialized': true,
                'unlocked': true,
                'mode': 'primary',
                'biometricAvailable': false,
                'biometricEnabled': false,
                'lockoutRemainingMs': 0,
              };
            case 'readVaultState':
              return vaultStateJson;
            case 'writeVaultState':
              vaultStateJson = (args['json'] as String?) ?? '';
              return true;
            case 'beginTransferJournal':
              final opId = args['opId'] as String;
              diskJournals[opId] = <String, dynamic>{
                'opId': opId,
                'direction': args['direction'],
                'mode': args['mode'],
                'phase': args['phase'] ?? 'staging',
                'itemIds': args['itemIds'] ?? const <String>[],
                'stagingPaths': const <String>[],
                'cleanupPaths': const <String>[],
                'createdAtMs': 1000,
                'updatedAtMs': 1000,
              };
              return true;
            case 'updateTransferJournal':
              final opId = args['opId'] as String;
              final phase = args['phase'] as String;
              if (phase == 'completed' && failCompletedPhaseUpdate) {
                throw PlatformException(
                  code: 'disk_full',
                  message: 'Simulated disk full during journal phase update',
                );
              }
              final existing = diskJournals[opId];
              if (existing != null) {
                existing['phase'] = phase;
                if (args['cleanupPaths'] != null) {
                  existing['cleanupPaths'] = args['cleanupPaths'];
                }
              }
              return true;
            case 'readTransferJournals':
              return diskJournals.values.toList();
            case 'completeTransferJournal':
              if (failCompleteJournal) {
                throw PlatformException(
                  code: 'io_error',
                  message: 'Simulated I/O error completing journal',
                );
              }
              diskJournals.remove(args['opId'] as String);
              return true;
            case 'stageEncryptFileIntoVault':
              return <String, Object?>{
                'vaultFileName': 'vt_${args['photoId']}.wyvm',
                'fileSizeBytes': 1024,
                'stagedPath': '/staging/vt_${args['photoId']}.wyvm',
              };
            case 'publishStagedVaultFiles':
              return true;
            case 'cleanupStagedTransferFiles':
              return true;
            case 'setScreenSecure':
              return true;
            default:
              return null;
          }
        });

        final lib = AlbumLibraryStore(useDetailedStorage: true);
        final inter = MemoryInteractionStore();
        final vault = VaultStore(
          service: VaultService(channel: _vaultChannel),
          mediaService: MediaImportService.instance,
        );
        await lib.load();
        await inter.load();
        await vault.refreshStatus();

        // Subcase 1: updateTransferJournal(phase: 'completed') fails with disk_full
        final res1 = await vault.movePhotosToVaultDetailed(
          libraryStore: lib,
          interactionStore: inter,
          sourceAlbumId: 'alb_vault',
          photoIds: const <String>['p_vault_tx'],
        );

        // Must NOT claim completed, must NOT forge memory phase='completed', and must NOT delete source plaintext before journal phase='completed' is durable!
        expect(res1.status, VaultTransferOutcomeStatus.inProgress);
        expect(res1.pendingPlaintextCleanup, isTrue);
        expect(deletedMediaPaths, isEmpty);
        expect(
          vault.pendingJournalEntries.where((e) => e.opId == res1.opId),
          hasLength(1),
        );
        expect(
          vault.pendingJournalEntries
              .firstWhere((e) => e.opId == res1.opId)
              .phase,
          isNot('completed'),
        );

        // Subcase 2: updateTransferJournal succeeds, source plaintext deletes, but completeTransferJournal fails -> memory journal must NOT be removed!
        failCompletedPhaseUpdate = false;
        failCompleteJournal = true;
        final res2 = await vault.movePhotosToVaultDetailed(
          libraryStore: lib,
          interactionStore: inter,
          sourceAlbumId: 'alb_vault',
          photoIds: const <String>['p_vault_tx_2'],
        );
        expect(deletedMediaPaths, contains('/private/user_photos/p_vault_tx_2.photo'));
        expect(res2.status, VaultTransferOutcomeStatus.inProgress);
        expect(
          vault.pendingJournalEntries.any((e) => e.opId == res2.opId),
          isTrue,
        );

        // Subcase 3: once disk recovers, startup reconciliation converges both operations cleanly to 0 pending!
        failCompleteJournal = false;
        await vault.reconcilePendingTransfersOnStartup(
          libraryStore: lib,
          interactionStore: inter,
        );
        expect(deletedMediaPaths, contains('/private/user_photos/p_vault_tx.photo'));
        expect(diskJournals, isEmpty);
        expect(vault.pendingJournalEntries, isEmpty);

        lib.dispose();
        inter.dispose();
        vault.dispose();
      },
    );

    test(
      'R-05 restorePhotosFromVault does not delete .wyvm ciphertext before journal phase=completed is durable and replays idempotently across all restart points',
      () async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final seed = buildTestSeasideAlbum();
        final photo = seed.photos.first.copyWith(
          id: 'p_restore_1',
          assetPath: '/private/user_photos/p_restore_1.photo',
          isLightTone: true,
        );
        final album = seed.copyWith(
          albumId: 'alb_restore',
          photos: [photo],
          coverPhotoId: photo.id,
        );
        final storageFiles = <String, String>{
          'library_state.json': jsonEncode(<String, Object?>{
            'albums': <Object?>[album.toJson()],
          }),
          'memories_state.json': jsonEncode(<String, Object?>{
            'schemaVersion': 3,
            'hearts': <String, int>{'p_restore_1': 3},
            'whispers': <String, Object?>{
              'p_restore_1': <Object?>[
                <String, Object?>{
                  'noteId': 'w_restore_1',
                  'author': 'Alice',
                  'text': 'Keep safe',
                  'timeLabel': '2026.12.10',
                },
              ],
            },
            'hasDiscoveredFlip': false,
          }),
        };

        var vaultStateJson = '';
        final diskJournals = <String, Map<String, dynamic>>{};
        final deletedVaultMediaFiles = <String>[];
        var failCompletedPhaseUpdate = false;
        var failDeleteVaultMedia = false;
        var failCompleteJournal = false;

        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          final fileName = (args['fileName'] as String?) ?? '';
          switch (call.method) {
            case 'read':
              return storageFiles[fileName];
            case 'readDetailed':
              final content = storageFiles[fileName];
              if (content == null) {
                return <String, Object?>{'ok': true, 'exists': false};
              }
              return <String, Object?>{
                'ok': true,
                'exists': true,
                'content': content,
                'recoveredFromBackup': false,
              };
            case 'write':
              storageFiles[fileName] = args['content'] as String;
              return true;
            case 'writeDetailed':
              storageFiles[fileName] = args['content'] as String;
              return <String, Object?>{'ok': true};
            default:
              return true;
          }
        });

        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          return true;
        });

        messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          switch (call.method) {
            case 'getVaultStatus':
              return <String, Object?>{
                'initialized': true,
                'unlocked': true,
                'mode': 'primary',
                'biometricAvailable': false,
                'biometricEnabled': false,
                'lockoutRemainingMs': 0,
              };
            case 'readVaultState':
              return vaultStateJson;
            case 'writeVaultState':
              vaultStateJson = (args['json'] as String?) ?? '';
              return true;
            case 'beginTransferJournal':
              final opId = args['opId'] as String;
              diskJournals[opId] = <String, dynamic>{
                'opId': opId,
                'direction': args['direction'],
                'mode': args['mode'],
                'phase': args['phase'] ?? 'staging',
                'itemIds': args['itemIds'] ?? const <String>[],
                'stagingPaths': const <String>[],
                'cleanupPaths': const <String>[],
                'createdAtMs': 1000,
                'updatedAtMs': 1000,
              };
              return true;
            case 'updateTransferJournal':
              final opId = args['opId'] as String;
              final phase = args['phase'] as String;
              if (phase == 'completed' && failCompletedPhaseUpdate) {
                throw PlatformException(
                  code: 'disk_full',
                  message: 'Simulated disk full during fromVault journal update',
                );
              }
              final existing = diskJournals[opId];
              if (existing != null) {
                existing['phase'] = phase;
                if (args['cleanupPaths'] != null) {
                  existing['cleanupPaths'] = args['cleanupPaths'];
                }
              }
              return true;
            case 'readTransferJournals':
              return diskJournals.values.toList();
            case 'completeTransferJournal':
              if (failCompleteJournal) {
                throw PlatformException(
                  code: 'io_error',
                  message: 'Simulated I/O error completing fromVault journal',
                );
              }
              diskJournals.remove(args['opId'] as String);
              return true;
            case 'stageEncryptFileIntoVault':
              return <String, Object?>{
                'vaultFileName': 'vt_${args['photoId']}.wyvm',
                'fileSizeBytes': 1024,
                'stagedPath': '/staging/vt_${args['photoId']}.wyvm',
              };
            case 'publishStagedVaultFiles':
              return true;
            case 'stageDecryptFileFromVault':
              return <String, Object?>{
                'stagedPath': '/staging/restore_${args['photoId']}.photo',
                'targetPath': '/private/user_photos/restored_${args['photoId']}.photo',
                'fileSizeBytes': 1024,
                'isLegacyDirect': false,
              };
            case 'publishStagedRestoreFiles':
              return true;
            case 'deleteVaultMedia':
              if (failDeleteVaultMedia) {
                throw PlatformException(
                  code: 'io_error',
                  message: 'Simulated transient error deleting .wyvm ciphertext',
                );
              }
              deletedVaultMediaFiles.add(args['vaultFileName'] as String);
              return true;
            case 'cleanupStagedTransferFiles':
              return true;
            case 'setScreenSecure':
              return true;
            default:
              return null;
          }
        });

        final lib = AlbumLibraryStore(useDetailedStorage: true);
        final inter = MemoryInteractionStore();
        final vault = VaultStore(
          service: VaultService(channel: _vaultChannel),
          mediaService: MediaImportService.instance,
        );
        await lib.load();
        await inter.load();
        await vault.refreshStatus();

        // Setup: cleanly move photo into vault first
        final moveIn = await vault.movePhotosToVaultDetailed(
          libraryStore: lib,
          interactionStore: inter,
          sourceAlbumId: 'alb_restore',
          photoIds: const <String>['p_restore_1'],
        );
        expect(moveIn.status, VaultTransferOutcomeStatus.completed);
        expect(vault.items, hasLength(1));
        expect(
          lib.albums.expand((a) => a.photos).where((p) => p.id == 'p_restore_1'),
          isEmpty,
        );

        // Restart point 1: restore from vault fails when marking journal phase='completed'
        // -> MUST NOT delete .wyvm ciphertext yet!
        failCompletedPhaseUpdate = true;
        final restoreRes = await vault.restorePhotosFromVaultDetailed(
          libraryStore: lib,
          interactionStore: inter,
          vaultItemIds: const <String>['p_restore_1'],
        );
        expect(restoreRes.status, VaultTransferOutcomeStatus.inProgress);
        expect(deletedVaultMediaFiles, isEmpty);
        expect(vault.items, isEmpty);
        expect(
          lib.albums.expand((a) => a.photos).where((p) => p.id == 'p_restore_1'),
          hasLength(1),
        );
        expect(
          vault.pendingJournalEntries.any((e) => e.opId == restoreRes.opId),
          isTrue,
        );

        // Replay while journal update is STILL failing -> STILL must NOT delete .wyvm!
        await vault.reconcilePendingTransfersOnStartup(
          libraryStore: lib,
          interactionStore: inter,
        );
        expect(deletedVaultMediaFiles, isEmpty);
        expect(
          lib.albums.expand((a) => a.photos).where((p) => p.id == 'p_restore_1'),
          hasLength(1),
        );

        // Restart point 2: journal update recovers, but .wyvm deletion fails -> stays inProgress, journal at 'completed'
        failCompletedPhaseUpdate = false;
        failDeleteVaultMedia = true;
        await vault.reconcilePendingTransfersOnStartup(
          libraryStore: lib,
          interactionStore: inter,
        );
        expect(deletedVaultMediaFiles, isEmpty);
        expect(diskJournals[restoreRes.opId]?['phase'], 'completed');
        expect(
          lib.albums.expand((a) => a.photos).where((p) => p.id == 'p_restore_1'),
          hasLength(1),
        );

        // Restart point 3: .wyvm deletion succeeds, but completeTransferJournal fails -> stays pending
        failDeleteVaultMedia = false;
        failCompleteJournal = true;
        await vault.reconcilePendingTransfersOnStartup(
          libraryStore: lib,
          interactionStore: inter,
        );
        expect(deletedVaultMediaFiles, equals(<String>['vt_p_restore_1.wyvm']));
        expect(diskJournals.containsKey(restoreRes.opId), isTrue);
        expect(
          vault.pendingJournalEntries.any((e) => e.opId == restoreRes.opId),
          isTrue,
        );

        // Final replay: completeTransferJournal succeeds -> idempotent convergence, 1 photo copy, 0 vault items, 0 pending journals!
        failCompleteJournal = false;
        await vault.reconcilePendingTransfersOnStartup(
          libraryStore: lib,
          interactionStore: inter,
        );
        expect(deletedVaultMediaFiles, equals(<String>['vt_p_restore_1.wyvm']));
        expect(diskJournals, isEmpty);
        expect(vault.pendingJournalEntries, isEmpty);
        expect(vault.items, isEmpty);
        expect(
          lib.albums.expand((a) => a.photos).where((p) => p.id == 'p_restore_1'),
          hasLength(1),
        );
        final restoredPhoto = lib.albums
            .expand((a) => a.photos)
            .firstWhere((p) => p.id == 'p_restore_1');
        expect(inter.extraHeartsFor('p_restore_1'), 3);
        expect(
          inter.whispersFor(restoredPhoto).where((w) => w.text == 'Keep safe'),
          hasLength(1),
        );

        lib.dispose();
        inter.dispose();
        vault.dispose();
      },
    );
  });

  group('V12.0 M1 — B-04 Collage studio writable dir for sync:// partner photos', () {
    test(
      'resolves writable user_photos directory when both selected photos are synced partner sync:// items',
      () async {
        final tempRoot = await Directory.systemTemp.createTemp(
          'withyou_m1_b04_',
        );
        addTearDown(() async {
          if (await tempRoot.exists()) {
            await tempRoot.delete(recursive: true);
          }
        });

        final existingUserPhotosDir = Directory(
          '${tempRoot.path}${Platform.pathSeparator}user_photos',
        );
        await existingUserPhotosDir.create(recursive: true);
        final nativeUserPhotosDir = Directory(
          '${tempRoot.path}${Platform.pathSeparator}native_user_photos',
        );

        final seed = buildTestSeasideAlbum();
        final syncLeft = seed.photos.first.copyWith(
          id: 'p_sync_left',
          assetPath:
              'sync://1111111111111111111111111111111111111111111111111111111111111111',
        );
        final syncRight = seed.photos.last.copyWith(
          id: 'p_sync_right',
          assetPath:
              'sync://2222222222222222222222222222222222222222222222222222222222222222',
        );
        final localOther = seed.photos.first.copyWith(
          id: 'p_local_other',
          assetPath:
              '${existingUserPhotosDir.path}${Platform.pathSeparator}p_local.photo',
        );

        // Case 1: Both selected are sync://, fallback finds existing user_photos dir from another album
        messenger.setMockMethodCallHandler(_storageChannel, (call) async => null);
        final libWithLocal = AlbumLibraryStore();
        await libWithLocal.load(
          initialSeedAlbum: seed.copyWith(
            albumId: 'a_sync',
            photos: [syncLeft, syncRight],
          ),
        );
        libWithLocal.createAlbum(
          title: 'Local',
          category: '日常',
          initialPhotos: [localOther],
        );
        final resolvedFromSibling =
            await EditorialCollageStudioPage.resolveWritablePhotoLibraryDir(
              left: syncLeft,
              right: syncRight,
              libraryStore: libWithLocal,
              mediaService: MediaImportService.instance,
            );
        expect(resolvedFromSibling?.path, existingUserPhotosDir.path);
        libWithLocal.dispose();

        // Case 2: Library has ONLY sync:// photos -> queries native getUserPhotosDir and rejects vault paths
        var returnVaultPath = true;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'getUserPhotosDir') {
            if (returnVaultPath) {
              return '${tempRoot.path}${Platform.pathSeparator}private_vault';
            }
            return nativeUserPhotosDir.path;
          }
          return null;
        });

        final libSyncOnly = AlbumLibraryStore();
        await libSyncOnly.load(
          initialSeedAlbum: seed.copyWith(
            albumId: 'a_sync_only',
            photos: [syncLeft, syncRight],
          ),
        );

        final rejectedVault =
            await EditorialCollageStudioPage.resolveWritablePhotoLibraryDir(
              left: syncLeft,
              right: syncRight,
              libraryStore: libSyncOnly,
              mediaService: MediaImportService.instance,
            );
        expect(rejectedVault, isNull);

        returnVaultPath = false;
        final resolvedFromNative =
            await EditorialCollageStudioPage.resolveWritablePhotoLibraryDir(
              left: syncLeft,
              right: syncRight,
              libraryStore: libSyncOnly,
              mediaService: MediaImportService.instance,
            );
        expect(resolvedFromNative?.path, nativeUserPhotosDir.path);
        expect(await nativeUserPhotosDir.exists(), isTrue);
        libSyncOnly.dispose();
      },
    );
  });

  group('V12.0 M1 — B-05 Background import flush failure safety & alert', () {
    test(
      'retains native import journal, records diagnostics, surfaces warning label, and suppresses heart_bloom when flushChanges fails',
      () async {
        DiagnosticLogService.instance.clear();
        final seed = buildTestSeasideAlbum();
        final initialJson = jsonEncode({
          'albums': [seed.copyWith(albumId: 'alb_bg').toJson()],
        });
        var failDiskWrite = true;

        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          switch (call.method) {
            case 'readDetailed':
              return <String, Object?>{
                'ok': true,
                'exists': true,
                'content': initialJson,
                'recoveredFromBackup': false,
              };
            case 'writeDetailed':
              if (failDiskWrite) {
                return <String, Object?>{
                  'ok': false,
                  'errorCode': 'disk_full',
                };
              }
              return <String, Object?>{'ok': true};
            default:
              return true;
          }
        });

        final lib = AlbumLibraryStore(useDetailedStorage: true);
        await lib.load();

        final ackedOpIds = <String>[];
        final completedCompleter = Completer<BackgroundImportSummary>();

        final coordinator = BackgroundImportCoordinator.forTesting(
          completedDisplayDuration: Duration.zero,
          batchImporter: (uris, {required spaceSaver, required maxCount}) async {
            return MediaImportResult(
              operationId: 'op_bg_disk_full_1',
              status: MediaImportStatus.success,
              failureCount: 0,
              photos: <ImportedPhotoRecord>[
                const ImportedPhotoRecord(
                  path: '/private/user_photos/imported_1.photo',
                  width: 1080,
                  height: 1440,
                  aspectHint: 'portrait',
                  dateLabel: '2026.12.10',
                  timeLabel: '12:00',
                  createdAtMs: 1700000000000,
                ),
              ],
            );
          },
          acknowledgeImporter: (opId) async {
            ackedOpIds.add(opId);
            return true;
          },
        );

        coordinator.enqueueUriImport(
          uris: const <String>['content://media/external/images/media/101'],
          targetAlbumId: 'alb_bg',
          targetAlbumTitle: '测试相册',
          spaceSaver: false,
          libraryStore: lib,
          onCompleted: (summary) {
            if (!completedCompleter.isCompleted) {
              completedCompleter.complete(summary);
            }
          },
        );

        final summary = await completedCompleter.future;
        await Future<void>.delayed(Duration.zero);

        expect(summary.succeededCount, 1);
        expect(summary.persistenceFailed, isTrue);
        expect(summary.persistenceErrorCode, 'disk_full');
        // Must NOT wipe native crash-recovery import journal when library snapshot failed to flush!
        expect(ackedOpIds, isEmpty);
        expect(
          LocalMediaPickerPage.shouldTriggerImportSuccessHaptic(summary),
          isFalse,
        );
        expect(coordinator.state.displayLabel, contains('待保存'));
        expect(
          DiagnosticLogService.instance.events.any(
            (e) => e.module == 'bg_import' && e.action == 'flush_library',
          ),
          isTrue,
        );

        failDiskWrite = false;
        coordinator.dispose();
        lib.dispose();
      },
    );
  });

  group('V12.0 M1 — B-08 HLC Max Drift Guard & LWW future-lock protection', () {
    test(
      'rebases locally rolled-back future clock and prevents remote +365d future op from locking LWW registers',
      () async {
        const baseNow = 1760000000000;
        var wallMs = baseNow;
        final clock = HlcClock(
          deviceId: 'dev_local',
          nowMsProvider: () => wallMs,
        );

        // 1. Local system time temporarily moved +30 days ahead, then corrected back to real baseNow
        wallMs = baseNow + 30 * 24 * 60 * 60 * 1000;
        final poisoned = clock.nextLocal();
        expect(poisoned.physicalMs, wallMs);

        wallMs = baseNow + 2000;
        final rebased = clock.nextLocal();
        expect(clock.hasClockSkewDetected, isTrue);
        expect(
          rebased.physicalMs,
          lessThanOrEqualTo(wallMs + HlcClock.defaultMaxFutureDriftMs),
        );

        // 2. End-to-end dual-device CoupleSpaceStore LWW register protection
        var aliceNow = baseNow;
        var bobNow = baseNow;
        final hub = MockSyncRelayHub(nowMsProvider: () => aliceNow);

        final alice = CoupleSpaceStore(
          initialMemberId: 'm_alice',
          initialDeviceId: 'd_alice',
          initialDisplayName: 'Alice',
          initialDeviceName: 'Alice Phone',
          initialFormFactor: DeviceFormFactor.phone,
          nowMsProvider: () => aliceNow,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'm_bob',
          initialDeviceId: 'd_bob',
          initialDisplayName: 'Bob',
          initialDeviceName: 'Bob Phone',
          initialFormFactor: DeviceFormFactor.phone,
          nowMsProvider: () => bobNow,
        );

        final invite = await alice.createWaxPairingInvite(
          spaceName: 'Drift Test Space',
          customSpaceId: 'space_drift_guard',
        );
        await bob.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
        alice.completePairingWithPartner(
          partnerMemberId: bob.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: bob.myDeviceId,
          partnerPublicKeyB64: bob.myPublicKeyB64,
          partnerDeviceName: 'Bob Phone',
          partnerFormFactor: DeviceFormFactor.phone,
        );

        final aliceTx = hub.attachDevice(deviceId: alice.myDeviceId);
        final bobTx = hub.attachDevice(deviceId: bob.myDeviceId);
        await alice.connectTransport(aliceTx);
        await bob.connectTransport(bobTx);

        // Bob accidentally sets phone clock +365 days ahead and renames shared album
        bobNow = baseNow + 365 * 24 * 60 * 60 * 1000;
        await bob.configureAlbumCollab(
          albumId: 'alb_holiday',
          title: 'Bob Future 2027 Title',
          mode: AlbumCollabMode.equal,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(
          alice.mergeEngine.albums['alb_holiday']?.title,
          'Bob Future 2027 Title',
        );
        expect(alice.hasClockSkewWarning, isTrue);

        // Alice at normal real-time (+5 seconds) edits the same album title -> must NOT be suppressed by Bob's +365d clock!
        aliceNow = baseNow + 5000;
        final aliceEdit = await alice.configureAlbumCollab(
          albumId: 'alb_holiday',
          title: 'Alice Real-Time Corrected Title',
          mode: AlbumCollabMode.equal,
        );
        expect(aliceEdit.didMutateState, isTrue);
        expect(
          alice.mergeEngine.albums['alb_holiday']?.title,
          'Alice Real-Time Corrected Title',
        );

        alice.dispose();
        bob.dispose();
      },
    );

    test(
      'R-02 clamps future HLCs inside filteredCheckpointV1 snapshots and converges both peers after fast-clock peer restores real time and reconnects',
      () async {
        const baseNow = 1760000000000;
        var aliceNow = baseNow;
        var bobNow = baseNow;
        final hub = MockSyncRelayHub(nowMsProvider: () => aliceNow);

        final alice = CoupleSpaceStore(
          initialMemberId: 'm_alice',
          initialDeviceId: 'd_alice',
          initialDisplayName: 'Alice',
          initialDeviceName: 'Alice Phone',
          initialFormFactor: DeviceFormFactor.phone,
          nowMsProvider: () => aliceNow,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'm_bob',
          initialDeviceId: 'd_bob',
          initialDisplayName: 'Bob',
          initialDeviceName: 'Bob Phone',
          initialFormFactor: DeviceFormFactor.phone,
          nowMsProvider: () => bobNow,
        );

        final invite = await alice.createWaxPairingInvite(
          spaceName: 'Snapshot Drift Space',
          customSpaceId: 'space_snapshot_drift',
        );
        await bob.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
        alice.completePairingWithPartner(
          partnerMemberId: bob.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: bob.myDeviceId,
          partnerPublicKeyB64: bob.myPublicKeyB64,
          partnerDeviceName: 'Bob Phone',
          partnerFormFactor: DeviceFormFactor.phone,
        );

        final aliceTx = hub.attachDevice(deviceId: alice.myDeviceId);
        final bobTx = hub.attachDevice(deviceId: bob.myDeviceId);
        await alice.connectTransport(aliceTx);
        await bob.connectTransport(bobTx);

        // Disconnect Alice so Bob mutates offline while +30 days fast, then delivers via filteredCheckpointV1 snapshot!
        await alice.disconnectTransport(disposeTransport: false);
        bobNow = baseNow + 30 * 24 * 60 * 60 * 1000;
        await bob.configureAlbumCollab(
          albumId: 'alb_snap_drift',
          title: 'Bob Snapshot +30d Title',
          mode: AlbumCollabMode.equal,
        );
        await bob.syncNow();

        // Build and deliver a real filteredCheckpointV1 op carrying Bob's +30d nested albumClocks
        final filteredCp = bob.mergeEngine.exportFilteredSnapshotForPeer(
          isSameMemberDevice: false,
          myMemberId: bob.myMemberId,
        );
        final cpOp = SyncOp(
          opId: 'op_cp_future_30d',
          spaceId: bob.space.spaceId,
          authorMemberId: bob.myMemberId,
          deviceId: bob.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: bobNow,
            logicalCounter: 1,
            deviceId: bob.myDeviceId,
          ),
          type: SyncOpType.checkpointCompacted,
          entityId: 'checkpoint_future',
          payload: <String, Object?>{'filteredCheckpointV1': filteredCp},
        );
        final cpEnvelope = await bob.debugSealOpsForTest(<SyncOp>[cpOp]);

        // Clear any incremental op Bob queued on hub while Alice was offline so Alice receives ONLY the snapshot!
        await alice.connectTransport(aliceTx);
        await bobTx.pushEnvelopes(<SyncEnvelopeV1>[cpEnvelope]);
        await bobTx.pushEnvelopes(<SyncEnvelopeV1>[cpEnvelope]); // redelivery idempotency check
        await Future<void>.delayed(const Duration(milliseconds: 25));

        expect(
          alice.mergeEngine.albums['alb_snap_drift']?.title,
          'Bob Snapshot +30d Title',
        );
        expect(alice.hasClockSkewWarning, isTrue);

        // Alice (real time, BEFORE Bob fixes clock!) edits the same album title -> MUST win on Alice!
        aliceNow = baseNow + 5000;
        final aliceEdit = await alice.configureAlbumCollab(
          albumId: 'alb_snap_drift',
          title: 'Alice Real-Time Winner',
          mode: AlbumCollabMode.equal,
        );
        expect(aliceEdit.didMutateState, isTrue);
        expect(
          alice.mergeEngine.albums['alb_snap_drift']?.title,
          'Alice Real-Time Winner',
        );

        // Now Bob restores his phone clock back to real time (5 minutes later) and reconnects -> BOTH MUST CONVERGE!
        bobNow = baseNow + 5 * 60 * 1000;
        await bob.disconnectTransport(disposeTransport: false);
        await bob.connectTransport(bobTx);
        await alice.syncNow();
        await bob.syncNow();
        await Future<void>.delayed(const Duration(milliseconds: 25));

        expect(
          alice.mergeEngine.albums['alb_snap_drift']?.title,
          'Alice Real-Time Winner',
        );
        expect(
          bob.mergeEngine.albums['alb_snap_drift']?.title,
          'Alice Real-Time Winner',
        );

        // Cold-restart resilience: export Bob's checkpoint while +30d poisoned, restore at real time -> must rebase and accept Alice's real-time edit!
        final bobCold = CoupleSpaceStore(
          initialMemberId: 'm_bob',
          initialDeviceId: 'd_bob_cold',
          initialDisplayName: 'Bob',
          initialDeviceName: 'Bob Cold Phone',
          initialFormFactor: DeviceFormFactor.phone,
          nowMsProvider: () => baseNow + 5 * 60 * 1000,
        );
        final poisonedCp = SyncCheckpoint(
          checkpointId: 'cp_cold_poisoned',
          spaceId: 'space_snapshot_drift',
          createdAtMs: baseNow + 30 * 24 * 60 * 60 * 1000,
          watermarkHlc: HlcTimestamp(
            physicalMs: baseNow + 30 * 24 * 60 * 60 * 1000,
            logicalCounter: 1,
            deviceId: 'd_bob_cold',
          ),
          compactedOpCount: 1,
          recentAppliedOpIds: const <String>[],
          stateSnapshot: <String, Object?>{
            'albums': <String, Object?>{
              'alb_cold': <String, Object?>{
                'albumId': 'alb_cold',
                'title': 'Cold +30d Poisoned',
                'layer': 'shared',
                'collabMode': 'equal',
                'curatorMemberId': 'm_bob',
                'isSurpriseRevealed': true,
              },
            },
            'albumClocks': <String, Object?>{
              'alb_cold': HlcTimestamp(
                physicalMs: baseNow + 30 * 24 * 60 * 60 * 1000,
                logicalCounter: 1,
                deviceId: 'd_bob_cold',
              ).toJson(),
            },
          },
        );
        bobCold.restoreFromCheckpoint(poisonedCp);
        final coldApply = bobCold.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_cold_alice_win',
            spaceId: 'space_snapshot_drift',
            authorMemberId: 'm_alice',
            deviceId: 'd_alice',
            hlc: HlcTimestamp(
              physicalMs: baseNow + 6000,
              logicalCounter: 0,
              deviceId: 'd_alice',
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: 'alb_cold',
            payload: <String, Object?>{'title': 'Alice Cold-Start Winner'},
          ),
        );
        expect(coldApply.didMutateState, isTrue);
        expect(
          bobCold.mergeEngine.albums['alb_cold']?.title,
          'Alice Cold-Start Winner',
        );
        bobCold.dispose();

        // Within-drift normal conflict ordering (+10s within 60s drift) still obeys normal LWW order
        aliceNow = baseNow + 6 * 60 * 1000;
        bobNow = aliceNow + 10 * 1000; // +10s (within 60s drift limit)
        await alice.configureAlbumCollab(
          albumId: 'alb_normal_drift',
          title: 'Alice Earlier Within Drift',
          mode: AlbumCollabMode.equal,
        );
        await bob.configureAlbumCollab(
          albumId: 'alb_normal_drift',
          title: 'Bob Later Within Drift',
          mode: AlbumCollabMode.equal,
        );
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(
          alice.mergeEngine.albums['alb_normal_drift']?.title,
          'Bob Later Within Drift',
        );
        expect(
          bob.mergeEngine.albums['alb_normal_drift']?.title,
          'Bob Later Within Drift',
        );

        alice.dispose();
        bob.dispose();
      },
    );
  });

  group('V12.0 M1 — B-07 LAN VPN/Fake-IP filter & Happy-Eyeballs multi-IP race', () {
    test(
      'filters Fake-IP/CGNAT, prioritizes same-/24 LAN candidate, and races staggered candidates without waiting for slow dead NIC',
      () async {
        // 1. Subnet affinity ranking + Fake-IP (198.18.0.0/15) & CGNAT (100.64.0.0/10) rejection
        final ranked = LanAddressGuard.rankCandidateHosts(
          <String>[
            '198.18.0.1', // Clash Fake-IP -> rejected
            '100.88.1.5', // Tailscale/CGNAT -> rejected
            '169.254.10.20', // Link-local -> last
            '172.19.0.1', // Proxy TUN default -> demoted
            '10.20.30.40', // Unrelated private NIC
            '192.168.31.42', // Same /24 as local Wi-Fi -> MUST be #1!
          ],
          localLanIps: const <String>['192.168.31.88'],
        );
        expect(
          ranked,
          equals(<String>[
            '192.168.31.42',
            '10.20.30.40',
            '172.19.0.1',
            '169.254.10.20',
          ]),
        );

        // 2. Happy-Eyeballs staggered race: candidate #1 hangs 2,000ms and fails, candidate #2 succeeds in 30ms
        const syncChannel = MethodChannel(kCoupleSyncMethodChannelName);
        final attemptedHosts = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(syncChannel, (MethodCall call) async {
              switch (call.method) {
                case 'startLanDiscoveryAndServer':
                case 'lanStartServer':
                  return <String, Object?>{
                    'running': true,
                    'boundHost': '192.168.1.10',
                    'boundPort': 48720,
                    'candidateHosts': <String>['192.168.1.10'],
                  };
                case 'connectLanPeer':
                case 'lanConnectPeer':
                  final args = Map<Object?, Object?>.from(call.arguments as Map);
                  final targetHost = args['host'] as String;
                  attemptedHosts.add(targetHost);
                  if (targetHost == '192.168.1.99') {
                    await Future<void>.delayed(
                      const Duration(milliseconds: 2000),
                    );
                    return <String, Object?>{
                      'ok': false,
                      'errorCode': 'CONNECT_TIMEOUT',
                    };
                  }
                  if (targetHost == '192.168.1.88') {
                    await Future<void>.delayed(
                      const Duration(milliseconds: 25),
                    );
                    return <String, Object?>{
                      'ok': true,
                      'peerId': 'dev_partner_01',
                      'host': targetHost,
                      'port': 48720,
                    };
                  }
                  return <String, Object?>{'ok': false};
                case 'stopLanService':
                case 'lanStopServer':
                  return true;
                default:
                  return <String, Object?>{'ok': true};
              }
            });

        final transport = LanRealtimeTransport(
          candidateRaceStaggerDelay: const Duration(milliseconds: 120),
        );
        await transport.connect(
          const SyncTransportConfig(
            spaceId: 'space_lan_race',
            memberId: 'm_alice',
            deviceId: 'dev_alice_01',
          ),
        );

        final sw = Stopwatch()..start();
        final connected = await transport.connectToPeer(
          host: '192.168.1.99', // Stale unreachable candidate #1 (2000ms timeout)
          port: 48720,
          candidateHosts: const <String>[
            '198.18.0.2', // Fake-IP filtered
            '192.168.1.88', // Active reachable candidate #2
          ],
          peerIdHint: 'dev_partner_01',
        );
        sw.stop();

        expect(connected, isTrue);
        expect(
          attemptedHosts,
          containsAll(<String>['192.168.1.99', '192.168.1.88']),
        );
        expect(attemptedHosts, isNot(contains('198.18.0.2')));
        // Must win via staggered race well under 800ms instead of waiting 2000ms+ for 192.168.1.99!
        expect(sw.elapsedMilliseconds, lessThan(800));

        await transport.dispose();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(syncChannel, null);
      },
    );
  });

  group('V12.0 M1 — B-03 Zero-roundtrip native media sync crypto pipeline', () {
    test(
      'encrypts and persists synced media blobs in 1 native channel hop without plaintext round-trips or duplicate byte map entries',
      () async {
        const syncChannel = MethodChannel(kCoupleSyncMethodChannelName);
        final invokedMethods = <String>[];
        Map<Object?, Object?>? lastEncryptChunkArgs;

        final sampleCipher = Uint8List.fromList(
          List<int>.generate(64, (i) => (i * 13 + 7) & 0xFF),
        );
        const sampleHash =
            'a3f5c8e1d9b702468ace13579bdf02468ace13579bdf02468ace13579bdf0246';

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(syncChannel, (MethodCall call) async {
              invokedMethods.add(call.method);
              switch (call.method) {
                case 'generateKeyPair':
                  return <String, Object?>{
                    'publicKeyB64': base64Encode(
                      List<int>.filled(32, 0x21),
                    ),
                  };
                case 'deriveSharedKey':
                  return <String, Object?>{'ok': true, 'keyVersion': 1};
                case 'readAndEncryptSyncBlob':
                  return <String, Object?>{
                    'ok': true,
                    'encryptedBytes': sampleCipher,
                    'sha256': sampleHash,
                    'byteLength': 4096,
                  };
                case 'decryptAndWriteSyncBlob':
                  return <String, Object?>{
                    'ok': true,
                    'path': '/data/user/0/app/files/sync_blobs/original/$sampleHash.bin',
                    'contentSha256': sampleHash,
                    'bytes': 4096,
                  };
                case 'encryptChunk':
                  lastEncryptChunkArgs = Map<Object?, Object?>.from(
                    call.arguments as Map,
                  );
                  return <String, Object?>{
                    'ok': true,
                    'encryptedBytes': sampleCipher,
                  };
                default:
                  return <String, Object?>{'ok': true};
              }
            });

        final alice = CoupleSpaceStore(
          initialMemberId: 'm_alice',
          initialDeviceId: 'd_alice',
          initialDisplayName: 'Alice',
          initialDeviceName: 'Alice Phone',
          initialFormFactor: DeviceFormFactor.phone,
        );
        await alice.createWaxPairingInvite(
          spaceName: 'Zero Copy Space',
          customSpaceId: 'space_zero_copy',
        );
        alice.completePairingWithPartner(
          partnerMemberId: 'm_bob',
          partnerDisplayName: 'Bob',
          partnerDeviceId: 'd_bob',
          partnerPublicKeyB64: base64Encode(List<int>.filled(32, 0x42)),
          partnerDeviceName: 'Bob Phone',
          partnerFormFactor: DeviceFormFactor.phone,
        );
        invokedMethods.clear();

        // 1. Outbound native read+encrypt: single hop, never calls readSyncBlob/buildSyncMediaBytes + encryptChunk
        final outboundEncrypted = await alice.readAndEncryptMediaBlob(
          blobHash: sampleHash,
          tier: 'original',
          assetPath: '/data/user/0/app/files/user_photos/p1.jpg',
        );
        expect(outboundEncrypted, equals(sampleCipher));
        expect(invokedMethods, equals(<String>['readAndEncryptSyncBlob']));

        // 2. Inbound native decrypt+verify+write: single hop, never bounces 20MB plaintext to Dart and back to writeSyncBlob
        invokedMethods.clear();
        final persistedPath = await alice.decryptAndPersistMediaBlob(
          blobHash: sampleHash,
          tier: 'original',
          encryptedBytes: sampleCipher,
          verifyOriginalSha256: true,
        );
        expect(
          persistedPath,
          '/data/user/0/app/files/sync_blobs/original/$sampleHash.bin',
        );
        expect(invokedMethods, equals(<String>['decryptAndWriteSyncBlob']));

        // 3. Direct in-memory encryptMediaBlob must NOT duplicate payload under both 'plaintext' and 'plainBytes'
        await alice.encryptMediaBlob(
          blobHash: sampleHash,
          plainBytes: Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
        );
        expect(lastEncryptChunkArgs, isNotNull);
        expect(lastEncryptChunkArgs!.containsKey('plainBytes'), isTrue);
        expect(lastEncryptChunkArgs!.containsKey('plaintext'), isFalse);

        alice.dispose();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(syncChannel, null);
      },
    );
  });

  group('V12.0 M1 — B-09 Fail-closed CoupleSpaceStore load & diagnostic telemetry', () {
    test(
      'fails closed on unexpected load error (blocking overwrite flush) and records diagnostics on load/save failure',
      () async {
        DiagnosticLogService.instance.clear();
        const syncChannel = MethodChannel(kCoupleSyncMethodChannelName);
        var saveCalls = 0;
        var mode = 'throw_state_error_on_load';

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(syncChannel, (MethodCall call) async {
              switch (call.method) {
                case 'loadCoupleSpaceSnapshot':
                  if (mode == 'throw_state_error_on_load') {
                    // Simulate unexpected non-PlatformException failure (malformed channel payload type)
                    return <String, Object?>{
                      'exists': true,
                      'json': <int>[1, 2, 3], // causes TypeError on `as String?`
                    };
                  }
                  return <String, Object?>{'exists': false};
                case 'saveCoupleSpaceSnapshot':
                  saveCalls += 1;
                  if (mode == 'fail_save') {
                    throw PlatformException(
                      code: 'IO_ERROR',
                      message: 'disk full',
                    );
                  }
                  return <String, Object?>{'ok': true};
                case 'getExclusiveBindingLockStatus':
                  return <String, Object?>{'locked': false};
                case 'loadDeviceRevocationMarker':
                  return <String, Object?>{'revoked': false};
                default:
                  return <String, Object?>{'ok': true};
              }
            });

        // 1. Unexpected error in load() must fail-closed and block flushChanges() overwrite!
        final brokenLoadStore = CoupleSpaceStore(
          enableDiskPersistence: true,
        );
        final loaded = await brokenLoadStore.load();
        expect(loaded, isFalse);
        expect(
          DiagnosticLogService.instance.events.any(
            (e) =>
                e.module == 'couple_space' && e.action == 'load_snapshot',
          ),
          isTrue,
        );

        final overwroteDisk = await brokenLoadStore.flushChanges();
        expect(overwroteDisk, isFalse);
        expect(saveCalls, 0);
        brokenLoadStore.dispose();

        // 2. Save failure must record diagnostic telemetry instead of silent catch
        DiagnosticLogService.instance.clear();
        mode = 'fail_save';
        final saveFailStore = CoupleSpaceStore(enableDiskPersistence: true);
        await saveFailStore.load();
        final saved = await saveFailStore.flushChanges();
        expect(saved, isFalse);
        expect(saveCalls, 1);
        expect(
          DiagnosticLogService.instance.events.any(
            (e) =>
                e.module == 'couple_space' &&
                e.action == 'save_snapshot' &&
                e.code == 'io_error',
          ),
          isTrue,
        );
        saveFailStore.dispose();

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(syncChannel, null);
      },
    );
  });

  group('V12.0 M1 — B-10 GlassToast lifecycle & AsyncEpochGuard race safety', () {
    test('AsyncEpochGuard invalidates stale epochs on supersede and dispose', () {
      final guard = AsyncEpochGuard();
      final t1 = guard.begin();
      expect(guard.isActive(t1), isTrue);

      final t2 = guard.begin();
      expect(guard.isActive(t1), isFalse);
      expect(guard.isActive(t2), isTrue);

      var ranStale = false;
      var ranFresh = false;
      guard.runIfActive(t1, () => ranStale = true);
      guard.runIfActive(t2, () => ranFresh = true);
      expect(ranStale, isFalse);
      expect(ranFresh, isTrue);

      guard.dispose();
      expect(guard.isDisposed, isTrue);
      expect(guard.isActive(t2), isFalse);
      expect(() => guard.begin(), returnsNormally);
      expect(guard.isActive(guard.begin()), isFalse);
    });

    testWidgets(
      'GlassToast ignores unmounted context, defers safely during build, and prevents stale toast from hiding newer toast',
      (WidgetTester tester) async {
        GlassToast.dismiss();
        const theme = AdaptivePhotoTheme.fallbackLight;
        BuildContext? capturedSubContext;
        var showChild = true;
        late StateSetter outerSetState;

        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (ctx, setState) {
                outerSetState = setState;
                return Scaffold(
                  body: showChild
                      ? Builder(
                          builder: (childCtx) {
                            capturedSubContext = childCtx;
                            return const Text('Active Child');
                          },
                        )
                      : const Text('Child Disposed'),
                );
              },
            ),
          ),
        );

        // 1. Rapidly show toast #1 then toast #2 -> toast #2 must stay visible and isVisibleNotifier true
        final activeCtx = capturedSubContext!;
        GlassToast.show(
          activeCtx,
          '第一条提示',
          theme: theme,
          duration: const Duration(milliseconds: 120),
        );
        await tester.pump(const Duration(milliseconds: 40));
        expect(find.text('第一条提示'), findsOneWidget);
        expect(GlassToast.isVisibleNotifier.value, isTrue);

        GlassToast.show(
          activeCtx,
          '第二条最新提示',
          theme: theme,
          duration: const Duration(milliseconds: 500),
        );
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.text('第一条提示'), findsNothing);
        expect(find.text('第二条最新提示'), findsOneWidget);
        expect(GlassToast.isVisibleNotifier.value, isTrue);

        // 2. Unmount child context, then call GlassToast.show on stale unmounted context -> MUST NOT throw FlutterError
        outerSetState(() => showChild = false);
        await tester.pump();
        expect(capturedSubContext!.mounted, isFalse);
        expect(
          () => GlassToast.show(
            capturedSubContext!,
            '过期页面的异步提示',
            theme: theme,
          ),
          returnsNormally,
        );

        // Clean up active toast before test ends
        GlassToast.dismiss();
        await tester.pumpAndSettle();
        expect(GlassToast.isVisibleNotifier.value, isFalse);
      },
    );
  });

  group('V12.0 M1 — B-12 MemoryInteractionStore incremental Delta WAL & Checkpoint', () {
    test(
      'appends compact deltas on hearts/favorites without rewriting full JSON, recovers across cold start, and compacts at threshold',
      () async {
        const storageChannel = MethodChannel('couple_photo_prototype/storage');
        String? diskJson = jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'hearts': <String, int>{'existing_photo': 2},
          'whispers': <String, Object?>{},
          'hasDiscoveredFlip': false,
        });
        final deltaLines = <String>[];
        var fullWriteCount = 0;
        var deltaAppendCount = 0;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(storageChannel, (MethodCall call) async {
              switch (call.method) {
                case 'readDetailed':
                  return <String, Object?>{
                    'ok': true,
                    'exists': diskJson != null,
                    'content': diskJson,
                  };
                case 'readMemoryDeltas':
                  return <String, Object?>{
                    'ok': true,
                    'lines': List<String>.of(deltaLines),
                  };
                case 'appendMemoryDelta':
                  final args = Map<Object?, Object?>.from(call.arguments as Map);
                  deltaAppendCount += 1;
                  deltaLines.add(args['entryJson'] as String);
                  return <String, Object?>{'ok': true};
                case 'writeDetailed':
                  final args = Map<Object?, Object?>.from(call.arguments as Map);
                  fullWriteCount += 1;
                  diskJson = args['content'] as String;
                  deltaLines.clear(); // Checkpoint atomically clears compacted deltas
                  return <String, Object?>{'ok': true};
                default:
                  return null;
              }
            });

        final store1 = MemoryInteractionStore(
          useDetailedStorage: true,
          deltaCheckpointThreshold: 5,
        );
        await store1.load();
        expect(store1.extraHeartsFor('existing_photo'), 2);

        // 3 incremental mutations (below threshold=5): MUST use appendMemoryDelta, 0 full JSON rewrites!
        store1.addHeart('p_tokyo');
        await store1.flush();
        store1.addHeart('p_tokyo');
        await store1.flush();
        store1.setFavorite('p_tokyo', true);
        await store1.flush();

        expect(fullWriteCount, 0);
        expect(deltaAppendCount, 3);
        expect(deltaLines.length, 3);
        store1.dispose();

        // Simulate app kill + cold restart before checkpoint -> MUST recover hearts & favorite from Delta WAL!
        final store2 = MemoryInteractionStore(
          useDetailedStorage: true,
          deltaCheckpointThreshold: 5,
        );
        await store2.load();
        expect(store2.extraHeartsFor('existing_photo'), 2);
        expect(store2.extraHeartsFor('p_tokyo'), 2);
        expect(store2.isFavorite('p_tokyo'), isTrue);
        expect(store2.uncompactedDeltaCount, 3);

        // 2 more incremental mutations reach threshold=5 -> MUST auto-compact into 1 full memories_state.json checkpoint!
        store2.addHeart('p_tokyo');
        await store2.flush();
        store2.addHeart('p_osaka');
        await store2.flush();

        expect(fullWriteCount, 1);
        expect(deltaLines, isEmpty);
        expect(store2.uncompactedDeltaCount, 0);
        final compactedJson = jsonDecode(diskJson!) as Map<String, dynamic>;
        expect((compactedJson['hearts'] as Map)['p_tokyo'], 3);
        expect((compactedJson['hearts'] as Map)['p_osaka'], 1);
        expect(compactedJson['favoritePhotoIds'], contains('p_tokyo'));

        store2.dispose();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(storageChannel, null);
      },
    );

    test(
      'R-01 backup checkpoint compacts both in-memory and already-WAL-persisted deltas even when _version == _persistedVersion, fails closed on write error, and recovers identically',
      () async {
        const storageChannel = MethodChannel('couple_photo_prototype/storage');
        String? diskJson = jsonEncode(<String, Object?>{
          'schemaVersion': 3,
          'hearts': <String, int>{'p_base': 1},
          'whispers': <String, Object?>{},
          'hasDiscoveredFlip': false,
        });
        final deltaLines = <String>[];
        var fullWriteCount = 0;
        var failFullWrite = false;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(storageChannel, (MethodCall call) async {
              switch (call.method) {
                case 'readDetailed':
                  return <String, Object?>{
                    'ok': true,
                    'exists': diskJson != null,
                    'content': diskJson,
                  };
                case 'readMemoryDeltas':
                  return <String, Object?>{
                    'ok': true,
                    'lines': List<String>.of(deltaLines),
                  };
                case 'appendMemoryDelta':
                  final args = Map<Object?, Object?>.from(call.arguments as Map);
                  deltaLines.add(args['entryJson'] as String);
                  return <String, Object?>{'ok': true};
                case 'writeDetailed':
                  final args = Map<Object?, Object?>.from(call.arguments as Map);
                  fullWriteCount += 1;
                  if (failFullWrite) {
                    return <String, Object?>{
                      'ok': false,
                      'errorCode': 'io_error',
                    };
                  }
                  diskJson = args['content'] as String;
                  deltaLines.clear();
                  return <String, Object?>{'ok': true};
                default:
                  return null;
              }
            });

        // Case 1: GPT exact repro — 2 hearts + 1 favorite ALREADY flushed to WAL (_version == _persistedVersion)
        final storeA = MemoryInteractionStore(
          useDetailedStorage: true,
          deltaCheckpointThreshold: 16,
        );
        await storeA.load();
        storeA.addHeart('p_wal_only');
        storeA.addHeart('p_wal_only');
        storeA.setFavorite('p_wal_only', true);
        await storeA.flush(); // Writes to WAL only, sets _persistedVersion == _version!
        expect(fullWriteCount, 0);
        expect(storeA.hasUncompactedDeltas, isTrue);
        expect(deltaLines.length, 1);

        // Simulate checkpoint write failure -> MUST throw and keep WAL intact!
        failFullWrite = true;
        await expectLater(
          storeA.flushForBackupOrThrow(),
          throwsA(isA<StateError>()),
        );
        expect(deltaLines.length, 1);
        expect(storeA.hasUncompactedDeltas, isTrue);

        // Retry after disk recovers -> MUST write main memories_state.json checkpoint even though _version == _persistedVersion!
        failFullWrite = false;
        final writesBeforeRetry = fullWriteCount;
        await storeA.flushForBackupOrThrow();
        expect(fullWriteCount, writesBeforeRetry + 1);
        expect(deltaLines, isEmpty);
        expect(storeA.hasUncompactedDeltas, isFalse);

        // Restore into an isolated store reading ONLY archived memories_state.json (no delta WAL)
        final archivedSnapshotA = diskJson!;
        final restoredA = MemoryInteractionStore(useDetailedStorage: true);
        await restoredA.load();
        expect(restoredA.extraHeartsFor('p_base'), 1);
        expect(restoredA.extraHeartsFor('p_wal_only'), 2);
        expect(restoredA.isFavorite('p_wal_only'), isTrue);
        expect(archivedSnapshotA, contains('p_wal_only'));
        restoredA.dispose();

        // Case 2: In-memory mutations (debounce active, NOT flushed to WAL yet) + immediate flushForBackupOrThrow()
        final writesBeforeMem = fullWriteCount;
        storeA.addHeart('p_mem_only');
        storeA.setFavorite('p_mem_only', true);
        await storeA.flushForBackupOrThrow();
        expect(fullWriteCount, writesBeforeMem + 1);
        expect(deltaLines, isEmpty);

        // Case 3: Repeated backup export after compaction is idempotent with zero duplicate counts
        await storeA.flushForBackupOrThrow();
        final restoredB = MemoryInteractionStore(useDetailedStorage: true);
        await restoredB.load();
        expect(restoredB.extraHeartsFor('p_wal_only'), 2);
        expect(restoredB.extraHeartsFor('p_mem_only'), 1);
        expect(restoredB.isFavorite('p_mem_only'), isTrue);

        restoredB.dispose();
        storeA.dispose();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(storageChannel, null);
      },
    );
  });
}
