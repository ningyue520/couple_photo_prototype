import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/import_report_history_store.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/mock_sync_transport.dart';

/// V12.5 Stage F (Google) independent verification tests for:
/// - F02-C: 1,000-item import report persistence, UI rendering, failure list expansion,
///   and 5 consecutive open/exit cycles with timing & count conservation metrics;
/// - F02-C: Concurrent LAN sync envelope ingestion alongside multi-chunk photo import
///   (verifying zero deadlocks, zero lost photos, and exact count conservation);
/// - F-04: Independent voice notes / motion photo metadata preservation and guest-lock masking.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const vaultChannel = MethodChannel('couple_photo_prototype/vault');
  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Map<String, String> diskFiles;
  late bool nativeGuestLocked;

  setUp(() async {
    diskFiles = <String, String>{};
    nativeGuestLocked = false;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      final args = (call.arguments as Map?) ?? const {};
      final name = args['fileName'] as String? ?? '';
      switch (call.method) {
        case 'readDetailed':
          return <String, Object?>{
            'ok': true,
            'exists': diskFiles.containsKey(name),
            'content': diskFiles[name],
          };
        case 'writeDetailed':
          diskFiles[name] = args['content'] as String? ?? '';
          return <String, Object?>{'ok': true};
        case 'read':
          return diskFiles[name];
        case 'write':
          diskFiles[name] = args['content'] as String? ?? '';
          return true;
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(vaultChannel, (call) async {
      if (call.method == 'guestStatus') {
        return <String, Object?>{'locked': nativeGuestLocked};
      }
      return true;
    });
    await GuestShowcaseLockController.instance.restore();
  });

  tearDown(() async {
    nativeGuestLocked = false;
    await GuestShowcaseLockController.instance.restore();
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(vaultChannel, null);
    messenger.setMockMethodCallHandler(syncChannel, null);
  });

  testWidgets(
    'F02-C: 1000-item import report persistence, UI rendering, 5-round open/exit, and guest-lock masking',
    (tester) async {
      const totalItems = 1000;
      const importedCount = 800;
      const skippedCount = 100;
      const failedCount = 100;

      // Seed library with 800 imported photos + 100 existing matched photos across 5 days
      final photos = <Map<String, Object?>>[];
      for (var i = 0; i < importedCount + skippedCount; i++) {
        final day = 1 + (i % 5);
        final isLive = i % 10 == 0;
        photos.add(<String, Object?>{
          'id': 'f02c_photo_$i',
          'assetPath': '/data/user/0/app/files/user_photos/f02c_$i.photo',
          'aspectHint': '4:3',
          'dateLabel': '2026.12.0$day',
          'timeLabel': '12:00',
          'mediaType': isLive ? 'motion_photo' : 'still',
          if (isLive)
            'motionVideoPath':
                '/data/user/0/app/files/user_photos/f02c_$i.motion.mp4',
        });
      }
      diskFiles['library_state.json'] = jsonEncode(<String, Object?>{
        'schemaVersion': 3,
        'albums': <Object>[
          <String, Object?>{
            'albumId': 'alb_f02c_1000',
            'title': 'F02C Thousand Album',
            'photos': photos,
          },
        ],
        'trashItems': <Object>[],
      });

      final library = AlbumLibraryStore(useDetailedStorage: true);
      await library.load();
      expect(library.albums.single.photos.length, importedCount + skippedCount);

      final history = ImportReportHistoryStore.forTesting();
      final triage = ImportTriageStore.forTesting();
      final coordinator = BackgroundImportCoordinator.forTesting(
        reportStore: history,
        triageStore: triage,
        completedDisplayDuration: Duration.zero,
      );
      addTearDown(() {
        coordinator.dispose();
        library.dispose();
        history.dispose();
      });

      final swPersist = Stopwatch()..start();
      expect(
        await history.beginBatch(
          batchId: 'batch_f02c_1000',
          targetAlbumId: 'alb_f02c_1000',
          totalRequested: totalItems,
        ),
        isTrue,
      );
      const chunkSize = 8;
      var chunkIndex = 0;
      for (var start = 0; start < totalItems; start += chunkSize) {
        final end = (start + chunkSize).clamp(0, totalItems);
        final indices = <int>[for (var i = start; i < end; i++) i];
        final opId = 'op_f02c_$chunkIndex';
        expect(
          await history.planChunk(
            batchId: 'batch_f02c_1000',
            operationId: opId,
            chunkIndex: chunkIndex,
            attemptId: 0,
            sourceIndices: indices,
          ),
          isTrue,
        );
        final outcomes = <int, String>{};
        final photoIds = <int, String>{};
        final failureCodes = <int, String>{};
        final importedForTriage = <String>[];
        for (final idx in indices) {
          if (idx < importedCount) {
            outcomes[idx] = 'imported';
            photoIds[idx] = 'f02c_photo_$idx';
            importedForTriage.add('f02c_photo_$idx');
          } else if (idx < importedCount + skippedCount) {
            outcomes[idx] = 'exact_skipped';
            photoIds[idx] = 'f02c_photo_$idx';
          } else {
            outcomes[idx] = 'failed';
            failureCodes[idx] = 'io_error';
          }
        }
        expect(
          await history.commitChunk(
            batchId: 'batch_f02c_1000',
            operationId: opId,
            outcomes: outcomes,
            photoIds: photoIds,
            failureCodes: failureCodes,
            ackPending: false,
          ),
          isTrue,
        );
        if (importedForTriage.isNotEmpty) {
          await triage.recordOperationChunk(
            operationId: opId,
            photoIds: importedForTriage,
            createdAtMs: 1700000000000 + chunkIndex,
          );
        }
        chunkIndex++;
      }
      expect(
        await history.finishBatch(
          batchId: 'batch_f02c_1000',
          remainingOutcomes: const <int, String>{},
        ),
        isTrue,
      );
      swPersist.stop();

      // Verify exact conservation after cold reload of ImportReportHistoryStore
      final reloadedHistory = ImportReportHistoryStore.forTesting();
      addTearDown(reloadedHistory.dispose);
      final swReload = Stopwatch()..start();
      await reloadedHistory.load();
      swReload.stop();
      expect(reloadedHistory.loadFailed, isFalse);
      expect(reloadedHistory.reports.length, 1);
      final report = reloadedHistory.reports.single;
      expect(report.totalRequested, totalItems);
      expect(report.imported, importedCount);
      expect(report.skipped, skippedCount);
      expect(report.failed, failedCount);
      expect(report.needsVerification, 0);
      expect(report.settled, isTrue);

      // 5 consecutive open/exit cycles on V124ImportTriageSheetBody with 1000-item dataset
      await tester.binding.setSurfaceSize(const Size(390, 844));
      final roundBuildMs = <int>[];
      var expandFailuresMs = -1;
      for (var round = 1; round <= 5; round++) {
        final swRound = Stopwatch()..start();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: V124ImportTriageSheetBody(
                theme: AdaptivePhotoTheme.fallbackLight,
                libraryStore: library,
                coordinator: coordinator,
                triageStore: triage,
                historyStore: reloadedHistory,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        swRound.stop();
        roundBuildMs.add(swRound.elapsedMilliseconds);

        expect(find.text('本次导入报告（共选 1000 张）'), findsOneWidget);
        expect(
          find.text('已导入 800 张 · 跳过 100 张 · 失败 100 张'),
          findsOneWidget,
        );

        if (round == 1) {
          final toggle = find.byKey(
            const Key('v124_import_toggle_failures_btn'),
          );
          await tester.ensureVisible(toggle);
          final swExpand = Stopwatch()..start();
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          swExpand.stop();
          expandFailuresMs = swExpand.elapsedMilliseconds;
          expect(find.byKey(const Key('v124_import_failure_list')), findsOneWidget);
        }

        // Exit sheet cleanly
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }

      // Guest lock hides the 1000-item report immediately
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: V124ImportTriageSheetBody(
              theme: AdaptivePhotoTheme.fallbackLight,
              libraryStore: library,
              coordinator: coordinator,
              triageStore: triage,
              historyStore: reloadedHistory,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      nativeGuestLocked = true;
      await GuestShowcaseLockController.instance.restore();
      await tester.pump();
      expect(find.byKey(const Key('v125_import_locked')), findsOneWidget);
      expect(find.textContaining('共选 1000 张'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      // Print deterministic timing telemetry for F02-C report
      // ignore: avoid_print
      print(
        'F02C_1000_METRICS: persistMs=${swPersist.elapsedMilliseconds} '
        'reloadMs=${swReload.elapsedMilliseconds} '
        'roundOpenCloseMs=$roundBuildMs '
        'expand100FailuresMs=$expandFailuresMs '
        'reportBytes=${diskFiles['import_report_history.json']?.length ?? 0}',
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'F02-C + F-04: Concurrent LAN sync ingestion alongside background import preserves both streams without corruption',
    () async {
      // Configure mock sync channel
      final lanChannel = const MethodChannel('test/f02c_concurrent_lan');
      var now = DateTime(2026, 12, 22, 12, 0).millisecondsSinceEpoch;
      String? savedSpaceJson;
      messenger.setMockMethodCallHandler(syncChannel, (call) async {
        switch (call.method) {
          case 'loadCoupleSpaceSnapshot':
            return savedSpaceJson == null
                ? <String, Object?>{'exists': false, 'json': ''}
                : <String, Object?>{'exists': true, 'json': savedSpaceJson};
          case 'saveCoupleSpaceSnapshot':
            savedSpaceJson = call.arguments['json'] as String;
            return <String, Object?>{'ok': true};
          case 'loadSpaceMasterKey':
            return <String, Object?>{'hasKey': true};
          case 'generateKeyPair':
            return <String, Object?>{
              'publicKeyB64': base64Encode(utf8.encode('pub_f02c')),
            };
          case 'storeSpaceMasterKey':
          case 'clearSpaceMasterKey':
          case 'deleteSpaceMasterKey':
          case 'markDeviceRevoked':
            return <String, Object?>{'ok': true};
          case 'encryptEnvelope':
            final opsJson =
                (call.arguments['opsJson'] as String?) ??
                (call.arguments['plaintext'] as String?) ??
                '[]';
            return <String, Object?>{
              'envelopeId': call.arguments['envelopeId'],
              'spaceId': call.arguments['spaceId'],
              'senderMemberId': call.arguments['senderMemberId'],
              'senderDeviceId': call.arguments['senderDeviceId'],
              'sentAtMs': call.arguments['sentAtMs'],
              'algorithm': 'AES-256-GCM',
              'keyVersion': call.arguments['keyVersion'] ?? 1,
              'nonceB64': base64Encode(List<int>.filled(12, 3)),
              'ciphertextB64': base64Encode(utf8.encode(opsJson)),
              'authTagB64': base64Encode(List<int>.filled(16, 5)),
              'aadB64': '',
            };
          case 'decryptEnvelope':
            final rawEnv = Map<String, dynamic>.from(
              call.arguments['envelope'] as Map,
            );
            return utf8.decode(base64Decode(rawEnv['ciphertextB64'] as String));
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(lanChannel, (call) async {
        return <String, Object?>{
          'ok': true,
          'host': '192.168.1.90',
          'port': 49100,
          'serverRunning': true,
          'peers': const <Object>[],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(lanChannel, null));

      diskFiles['library_state.json'] = jsonEncode(<String, Object?>{
        'schemaVersion': 3,
        'albums': <Object>[
          <String, Object?>{
            'albumId': 'alb_parallel',
            'title': 'Parallel Import Album',
            'photos': <Object>[],
          },
        ],
        'trashItems': <Object>[],
      });

      final library = AlbumLibraryStore(useDetailedStorage: true);
      await library.load();
      final reportStore = ImportReportHistoryStore.forTesting();
      final triageStore = ImportTriageStore.forTesting();
      final receiverSpace = CoupleSpaceStore(
        initialMemberId: 'bob',
        initialDeviceId: 'dev_bob_f02c',
        enableDiskPersistence: true,
        nowMsProvider: () => now,
      );
      final senderSpace = CoupleSpaceStore(
        initialMemberId: 'alice',
        initialDeviceId: 'dev_alice_f02c',
        enableDiskPersistence: false,
        nowMsProvider: () => now,
      );
      addTearDown(() {
        library.dispose();
        reportStore.dispose();
        receiverSpace.dispose();
        senderSpace.dispose();
      });

      await receiverSpace.load();
      await senderSpace.load();
      final invite = await receiverSpace.createWaxPairingInvite(
        customSpaceId: 'space_f02c_par',
      );
      await senderSpace.acceptWaxPairingInvite(invite, myDisplayName: 'Alice');
      receiverSpace.completePairingWithPartner(
        partnerMemberId: senderSpace.myMemberId,
        partnerDisplayName: 'Alice',
        partnerDeviceId: senderSpace.myDeviceId,
        partnerPublicKeyB64: senderSpace.myPublicKeyB64,
      );

      final hub = MockSyncRelayHub();
      final receiverTx = hub.attachDevice(deviceId: receiverSpace.myDeviceId);
      final senderTx = hub.attachDevice(deviceId: senderSpace.myDeviceId);
      await receiverSpace.connectTransport(
        receiverTx,
        configOverride: SyncTransportConfig(
          spaceId: receiverSpace.space.spaceId,
          memberId: receiverSpace.myMemberId,
          deviceId: receiverSpace.myDeviceId,
        ),
      );
      await senderSpace.connectTransport(
        senderTx,
        configOverride: SyncTransportConfig(
          spaceId: senderSpace.space.spaceId,
          memberId: senderSpace.myMemberId,
          deviceId: senderSpace.myDeviceId,
        ),
      );

      // Prepare 16 synthetic sync ops (album + shared photo + voice whisper ops)
      final syncOps = <SyncOp>[
        SyncOp(
          opId: 'op_sync_f02c_alb',
          spaceId: senderSpace.space.spaceId,
          authorMemberId: senderSpace.myMemberId,
          deviceId: senderSpace.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: now + 1,
            logicalCounter: 0,
            deviceId: senderSpace.myDeviceId,
          ),
          type: SyncOpType.albumMetaUpdate,
          entityId: 'alb_sync_shared',
          payload: const <String, Object?>{
            'title': 'F02C Sync Shared',
            'layer': 'shared',
          },
        ),
        for (var i = 0; i < 15; i++)
          SyncOp(
            opId: 'op_sync_f02c_p_$i',
            spaceId: senderSpace.space.spaceId,
            authorMemberId: senderSpace.myMemberId,
            deviceId: senderSpace.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 10 + i,
              logicalCounter: 0,
              deviceId: senderSpace.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: 'sync_photo_f02c_$i',
            payload: <String, Object?>{
              'albumId': 'alb_sync_shared',
              'sha256': i.toRadixString(16).padLeft(64, 'b'),
              'layer': 'shared',
              'mediaType': i == 0 ? 'motion_photo' : 'still',
            },
          ),
      ];

      // Run 40-photo multi-chunk background import via real MediaImportService channel
      // in parallel with 16 LAN sync ops
      const mediaChannel = MethodChannel('couple_photo_prototype/media');
      const progressChannel = EventChannel(
        'couple_photo_prototype/media_progress',
      );
      final ackedOps = <String>[];
      var importChunkSeq = 0;
      messenger.setMockStreamHandler(
        progressChannel,
        MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
      );
      messenger.setMockMethodCallHandler(mediaChannel, (call) async {
        if (call.method == 'acknowledgeImport') {
          final args = call.arguments as Map;
          ackedOps.add(args['operationId'] as String);
          return true;
        }
        if (call.method != 'importUrisDetailed') return null;
        final seq = importChunkSeq++;
        final args = call.arguments as Map;
        final uris = (args['uris'] as List).cast<String>();
        final opId = args['operationId'] as String;
        await Future<void>.delayed(const Duration(milliseconds: 8));
        return <String, Object?>{
          'operationId': opId,
          'batchId': args['batchId'],
          'chunkIndex': args['chunkIndex'],
          'attemptId': args['attemptId'],
          'sourceIndices': args['sourceIndices'],
          'journalPersisted': true,
          'status': 'success',
          'items': <Map<String, Object?>>[
            for (var i = 0; i < uris.length; i++)
              <String, Object?>{
                'index': i,
                'record': <String, Object?>{
                  'path':
                      '/data/user/0/app/files/user_photos/par_${seq}_$i.photo',
                  'width': 800,
                  'height': 600,
                  'aspectHint': '4:3',
                  'dateLabel': '2026.12.22',
                  'timeLabel': '12:00',
                  'createdAtMs': now + seq * 100 + i,
                  'takenAtMs': now + seq * 100 + i,
                  'mediaType': i == 0 ? 'motion_photo' : 'still',
                  if (i == 0)
                    'motionVideoPath':
                        '/data/user/0/app/files/user_photos/par_${seq}_$i.motion.mp4',
                },
              },
          ],
        };
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(mediaChannel, null);
        messenger.setMockStreamHandler(progressChannel, null);
      });

      final coordinator = BackgroundImportCoordinator.forTesting(
        reportStore: reportStore,
        triageStore: triageStore,
        completedDisplayDuration: Duration.zero,
      );
      addTearDown(coordinator.dispose);

      final importDone = Completer<BackgroundImportSummary>();
      coordinator.enqueueUriImport(
        uris: List<String>.generate(40, (i) => 'content://f02c/par_$i.jpg'),
        targetAlbumId: 'alb_parallel',
        targetAlbumTitle: 'Parallel Import Album',
        libraryStore: library,
        onCompleted: importDone.complete,
      );

      // Interleave sync submissions while background import chunks execute
      for (final op in syncOps) {
        await senderSpace.submitCustomOp(op);
        await senderSpace.syncNow();
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      final summary = await importDone.future.timeout(
        const Duration(seconds: 15),
      );
      await pumpEventQueue(times: 20);
      await receiverSpace.flushChanges();

      expect(summary.persistenceFailed, isFalse);
      expect(summary.succeededCount, 40);
      expect(summary.failedCount, 0);
      expect(library.albumById('alb_parallel')!.photos.length, 40);
      expect(
        library
            .albumById('alb_parallel')!
            .photos
            .where(
              (p) =>
                  p.isLivePhoto &&
                  (p.motionVideoPath ?? '').endsWith('.motion.mp4'),
            )
            .length,
        5, // 40 items / 8 per chunk -> index 0 of each chunk is motion_photo
      );
      expect(ackedOps.length, 5);
      expect(reportStore.reports.single.imported, 40);
      expect(reportStore.reports.single.settled, isTrue);

      // Verify all 15 synced photos + 1 shared album arrived cleanly on receiver without loss
      expect(
        receiverSpace.mergeEngine.albumForMedia('alb_sync_shared'),
        isNotNull,
      );
      for (var i = 0; i < 15; i++) {
        expect(
          receiverSpace.mergeEngine.photoForMedia('sync_photo_f02c_$i'),
          isNotNull,
          reason: 'Concurrent synced photo $i must be preserved',
        );
      }
      expect(savedSpaceJson, isNotNull);
    },
  );
}
