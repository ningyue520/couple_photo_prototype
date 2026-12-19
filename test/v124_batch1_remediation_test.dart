import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/favorite_photo_query.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/voice_note_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_panel.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'helpers/mock_sync_transport.dart';

class _ReplayStagnantTransport extends MockDualDeviceTransport {
  _ReplayStagnantTransport({
    required super.hub,
    required super.deviceId,
    required this.onPull,
  });

  final Future<SyncPullResult> Function(String? sinceCursor, int callIndex)
  onPull;
  int pullCount = 0;

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) {
    pullCount += 1;
    return onPull(sinceCursor, pullCount);
  }
}

class _DelayedBlobTransport extends MockDualDeviceTransport {
  _DelayedBlobTransport({
    required super.hub,
    required super.deviceId,
    required this.onDownload,
  });

  final Future<SyncBlobTransferResult> Function(
    String blobHash,
    SyncBlobTier tier,
  )
  onDownload;

  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) => onDownload(blobHash, tier);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const voiceChannel = MethodChannel('couple_photo_prototype/voice_note');

  final storageFiles = <String, String>{};
  final savedCoupleSnapshots = <String>[];
  final voiceCalls = <MethodCall>[];

  Future<({CoupleSpaceStore alice, CoupleSpaceStore bob})> createPairedStores({
    bool enableDiskPersistence = false,
    String spaceId = 'space_batch1',
  }) async {
    final alice = CoupleSpaceStore(
      initialMemberId: 'alice',
      initialDeviceId: 'dev_a',
      enableDiskPersistence: enableDiskPersistence,
    );
    final bob = CoupleSpaceStore(
      initialMemberId: 'bob',
      initialDeviceId: 'dev_b',
      enableDiskPersistence: enableDiskPersistence,
    );
    await alice.load();
    await bob.load();
    final invite = await alice.createWaxPairingInvite(customSpaceId: spaceId);
    await bob.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
    alice.completePairingWithPartner(
      partnerMemberId: bob.myMemberId,
      partnerDisplayName: 'Bob',
      partnerDeviceId: bob.myDeviceId,
      partnerPublicKeyB64: bob.myPublicKeyB64,
    );
    return (alice: alice, bob: bob);
  }

  setUp(() {
    storageFiles.clear();
    savedCoupleSnapshots.clear();
    voiceCalls.clear();
    PhotoImageProviders.clearProviderCache();
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final name = args?['fileName'] as String? ?? '';
      switch (call.method) {
        case 'read':
          return storageFiles[name];
        case 'readDetailed':
          return <String, Object?>{
            'ok': true,
            'exists': storageFiles.containsKey(name),
            'content': storageFiles[name],
          };
        case 'write':
          storageFiles[name] = args?['content'] as String? ?? '';
          return true;
        case 'writeDetailed':
          storageFiles[name] = args?['content'] as String? ?? '';
          return const <String, Object?>{'ok': true};
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(syncChannel, (call) async {
      switch (call.method) {
        case 'loadSpaceMasterKey':
          return const <String, Object?>{'hasKey': true};
        case 'saveCoupleSpaceSnapshot':
          final rawJson = (call.arguments as Map?)?['json'] as String? ?? '';
          savedCoupleSnapshots.add(rawJson);
          return const <String, Object?>{'ok': true};
        case 'resolveSyncBlobPath':
          return const <String, Object?>{'exists': false};
        case 'writeSyncBlob':
          final args = call.arguments as Map?;
          final hash = args?['blobHash'] as String? ?? '';
          return <String, Object?>{'path': '/tmp/sync_blobs/$hash.jpg'};
        default:
          throw MissingPluginException('Unhandled in test mock: ${call.method}');
      }
    });
    messenger.setMockMethodCallHandler(voiceChannel, (call) async {
      voiceCalls.add(call);
      if (call.method == 'writeVoiceFileBytes') {
        final args = call.arguments as Map?;
        final name = args?['voiceFileName'] as String?;
        final bytes = args?['bytes'] as Uint8List?;
        return name != null && bytes != null && bytes.length >= 12;
      }
      if (call.method == 'readVoiceFileBytes') {
        return Uint8List.fromList(<int>[
          0, 0, 0, 16, 102, 116, 121, 112, 77, 52, 65, 32, 0, 0, 0, 0,
        ]);
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(syncChannel, null);
    messenger.setMockMethodCallHandler(voiceChannel, null);
    PhotoImageProviders.clearProviderCache();
  });

  group('FIX-01 VoiceNoteService channel contract', () {
    test(
      'invokes readVoiceFileBytes and writeVoiceFileBytes with exact args',
      () async {
        const validName = 'vn_abcdef0123456789.m4a';
        final payload = Uint8List.fromList(<int>[
          0, 0, 0, 16, 102, 116, 121, 112, 77, 52, 65, 32, 0, 0, 0, 0,
        ]);

        final ok = await VoiceNoteService.instance.writeVoiceFileBytes(
          validName,
          payload,
        );
        final read = await VoiceNoteService.instance.readVoiceFileBytes(
          validName,
        );

        expect(ok, isTrue);
        expect(read, isNotNull);
        expect(read!.length, 16);
        expect(
          voiceCalls.map((c) => c.method).toList(),
          <String>['writeVoiceFileBytes', 'readVoiceFileBytes'],
        );
        expect((voiceCalls[0].arguments as Map)['voiceFileName'], validName);
        expect((voiceCalls[0].arguments as Map)['bytes'], payload);

        // 非法文件名与路径穿越在 Dart 侧即被拦截，不发出原生调用
        expect(
          await VoiceNoteService.instance.readVoiceFileBytes('../vault/a.m4a'),
          isNull,
        );
        expect(
          await VoiceNoteService.instance.writeVoiceFileBytes(
            '../vault/a.m4a',
            payload,
          ),
          isFalse,
        );
        expect(voiceCalls.length, 2);
      },
    );
  });

  group('FIX-02 A5 Import Triage failures and retry state machine', () {
    testWidgets(
      'surfaces failureItems in triage sheet and unlocks retry button when rejected',
      (tester) async {
        final library = AlbumLibraryStore(useDetailedStorage: false);
        final triage = ImportTriageStore.forTesting();
        await library.load();
        final album = library.createAlbum(title: '收件箱');

        final coordinator = BackgroundImportCoordinator.forTesting(
          completedDisplayDuration: Duration.zero,
          batchImporter: (uris, {required spaceSaver, required maxCount}) async {
            return const MediaImportResult(
              operationId: 'op_fail_1',
              status: MediaImportStatus.failure,
              photos: <ImportedPhotoRecord>[],
              failureCount: 2,
              failureReasons: <String>['permission_denied', 'disk_full'],
              failedItems: <int, String>{
                0: 'permission_denied',
                1: 'disk_full',
              },
            );
          },
        );

        coordinator.enqueueUriImport(
          uris: const <String>[
            'content://media/a.jpg',
            'content://media/b.jpg',
          ],
          targetAlbumId: album.albumId,
          targetAlbumTitle: album.title,
          libraryStore: library,
        );
        await tester.pumpAndSettle();

        expect(coordinator.state.lastSummary, isNotNull);
        expect(coordinator.state.lastSummary!.failureRecords.length, 2);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: V124ImportTriageSheetBody(
                theme: AdaptivePhotoTheme.fallbackLight,
                libraryStore: library,
                coordinator: coordinator,
                triageStore: triage,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 「查看失败原因」按钮必须可见且可展开真实失败列表
        final toggleBtn = find.byKey(
          const Key('v124_import_toggle_failures_btn'),
        );
        expect(toggleBtn, findsOneWidget);
        await tester.tap(toggleBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('v124_import_failure_list')),
          findsOneWidget,
        );
        expect(find.textContaining('相册读取权限变化'), findsOneWidget);
        expect(find.textContaining('存储空间不足'), findsOneWidget);

        // 重试按钮异步三态：提交中防连点，拒绝时恢复可重试，成功时锁定
        var callCount = 0;
        final completer = Completer<bool>();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: V124ImportTriagePanel(
                theme: AdaptivePhotoTheme.fallbackLight,
                importReport: const V124ImportReportViewData(
                  taskId: 't_retry_1',
                  selectedCount: 2,
                  importedCount: 0,
                  skippedCount: 0,
                  failedCount: 2,
                  retryableCount: 2,
                  failureItems: <V124ImportFailureItem>[
                    V124ImportFailureItem(
                      itemId: 'f1',
                      displayName: 'a.jpg',
                      reason: V124ImportFailureReason.unknown,
                    ),
                  ],
                ),
                onRetryFailedTaskAsync: (_) {
                  callCount += 1;
                  if (callCount == 1) return completer.future;
                  return Future<bool>.value(true);
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final retryBtn = find.byKey(const Key('v124_import_retry_failed_btn'));
        await tester.tap(retryBtn);
        await tester.pump();
        await tester.tap(retryBtn);
        await tester.pump();
        expect(callCount, 1);
        expect(find.text('正在提交…'), findsOneWidget);

        // 模拟队列忙返回 false -> 自动恢复可重试
        completer.complete(false);
        await tester.pumpAndSettle();
        expect(find.text('重试可定位的 2 张'), findsOneWidget);

        // 再次点击返回 true -> 锁定为已提交
        await tester.tap(retryBtn);
        await tester.pumpAndSettle();
        expect(callCount, 2);
        expect(find.text('已提交重试'), findsOneWidget);

        coordinator.dispose();
        library.dispose();
      },
    );
  });

  group('FIX-03 FavoritePhotoQuery preloaded state and snapshot accounting', () {
    test(
      'recognizes already loaded interactions without initial loading flash',
      () async {
        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        final space = CoupleSpaceStore(initialMemberId: 'solo_user');
        await library.load();
        await interactions.load();
        await space.load();

        expect(interactions.isLoaded, isTrue);

        final query = FavoritePhotoQuery(
          library: library,
          interactions: interactions,
          space: space,
        );
        final snap = query.snapshot;
        expect(snap.status, FavoriteQueryStatus.solo);
        expect(query.debugSnapshotComputations, 1);

        query.dispose();
        space.dispose();
        interactions.dispose();
        library.dispose();
      },
    );
  });

  group(
    'FIX-04 CoupleSpaceStore transient separation, dispose flush, inbound serial & syncNow',
    () {
      test(
        'transient CoView/danmaku/ripple/traffic/peers events do not trigger persistence',
        () async {
          final pair = await createPairedStores(enableDiskPersistence: true);
          final hub = MockSyncRelayHub();
          final transportA = MockDualDeviceTransport(
            hub: hub,
            deviceId: 'dev_a',
          );
          await pair.alice.connectTransport(
            transportA,
            configOverride: SyncTransportConfig(
              spaceId: pair.alice.space.spaceId,
              memberId: pair.alice.myMemberId,
              deviceId: 'dev_a',
            ),
          );
          await pair.alice.flushChanges();
          final writesBefore = savedCoupleSnapshots.length;

          await pair.alice.broadcastCoViewState(
            sessionId: 'cv_session_1',
            activeAlbumId: 'alb1',
            activePhotoId: 'p1',
            normalizedFocusX: 0.3,
            normalizedFocusY: 0.4,
            zoomScale: 2.0,
          );
          await pair.alice.emitCoViewRipple(
            normalizedX: 0.5,
            normalizedY: 0.5,
          );
          await pair.alice.emitCoViewDanmaku(text: '真好看', photoId: 'p1');
          await Future<void>.delayed(const Duration(milliseconds: 450));

          expect(savedCoupleSnapshots.length, writesBefore);

          pair.alice.dispose();
          pair.bob.dispose();
        },
      );

      test(
        'dispose flushes pending dirty mutation without losing final edits',
        () async {
          final pair = await createPairedStores(enableDiskPersistence: true);
          await pair.alice.flushChanges();
          final before = savedCoupleSnapshots.length;

          pair.alice.updateMyDisplayName('新昵称_dispose校验');
          pair.alice.dispose();
          await Future<void>.delayed(const Duration(milliseconds: 80));

          expect(savedCoupleSnapshots.length, greaterThan(before));
          expect(savedCoupleSnapshots.last, contains('新昵称_dispose校验'));

          pair.bob.dispose();
        },
      );

      test('storageFrozen blocks dispose final persist', () async {
        final pair = await createPairedStores(enableDiskPersistence: true);
        await pair.alice.flushChanges();
        final before = savedCoupleSnapshots.length;

        await pair.alice.beginExclusiveStorageFreeze();
        pair.alice.updateMyDisplayName('冻结态禁写');
        pair.alice.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(savedCoupleSnapshots.length, before);
        pair.bob.dispose();
      });

      test(
        'syncNow coalesces concurrent calls and trips two-round stagnant replay circuit breaker',
        () async {
          final pair = await createPairedStores();
          final hub = MockSyncRelayHub();

          final bobTransport = MockDualDeviceTransport(
            hub: hub,
            deviceId: 'dev_b',
          );
          await pair.bob.connectTransport(
            bobTransport,
            configOverride: SyncTransportConfig(
              spaceId: pair.bob.space.spaceId,
              memberId: pair.bob.myMemberId,
              deviceId: 'dev_b',
            ),
          );
          pair.bob.updateMyDisplayName('Bob_Synced');
          await pair.bob.syncNow();
          final pulledFromHub = hub.observedEnvelopes;
          expect(pulledFromHub, isNotEmpty);
          final replayEnvelope = pulledFromHub.first;

          final stagnantTransport = _ReplayStagnantTransport(
            hub: hub,
            deviceId: 'dev_a',
            onPull: (sinceCursor, callIndex) async {
              await Future<void>.delayed(const Duration(milliseconds: 15));
              return SyncPullResult(
                envelopes: <SyncEnvelopeV1>[replayEnvelope],
                nextCursor: 'stuck_cursor_1',
                hasMore: true,
              );
            },
          );

          await pair.alice.connectTransport(
            stagnantTransport,
            configOverride: SyncTransportConfig(
              spaceId: pair.alice.space.spaceId,
              memberId: pair.alice.myMemberId,
              deviceId: 'dev_a',
            ),
          );
          stagnantTransport.pullCount = 0;

          final results = await Future.wait<CoupleSyncRunSummary>(<
            Future<CoupleSyncRunSummary>
          >[pair.alice.syncNow(), pair.alice.syncNow(), pair.alice.syncNow()]);

          expect(results.first.executed, isTrue);
          // 并发 3 次 syncNow 合并复用，且游标停滞纯重放在 2 轮熔断（总拉取远小于 32 轮上限）
          expect(stagnantTransport.pullCount, lessThanOrEqualTo(4));

          pair.alice.dispose();
          pair.bob.dispose();
        },
      );

      test(
        'inbound envelope serial queue applies consecutive envelopes in order',
        () async {
          final pair = await createPairedStores();
          final hub = MockSyncRelayHub();
          final transportA = MockDualDeviceTransport(
            hub: hub,
            deviceId: 'dev_a',
          );
          final transportB = MockDualDeviceTransport(
            hub: hub,
            deviceId: 'dev_b',
          );
          await pair.alice.connectTransport(
            transportA,
            configOverride: SyncTransportConfig(
              spaceId: pair.alice.space.spaceId,
              memberId: pair.alice.myMemberId,
              deviceId: 'dev_a',
            ),
          );
          await pair.bob.connectTransport(
            transportB,
            configOverride: SyncTransportConfig(
              spaceId: pair.bob.space.spaceId,
              memberId: pair.bob.myMemberId,
              deviceId: 'dev_b',
            ),
          );

          final hlc1 = HlcTimestamp(
            physicalMs: DateTime.now().millisecondsSinceEpoch,
            logicalCounter: 1,
            deviceId: 'dev_b',
          );
          final hlc2 = HlcTimestamp(
            physicalMs: DateTime.now().millisecondsSinceEpoch + 1,
            logicalCounter: 2,
            deviceId: 'dev_b',
          );
          await pair.bob.submitCustomOp(
            SyncOp(
              opId: 'op_serial_1',
              spaceId: pair.bob.space.spaceId,
              entityId: 'p_serial_1',
              type: SyncOpType.photoUpsert,
              hlc: hlc1,
              authorMemberId: 'bob',
              deviceId: 'dev_b',
              payload: <String, Object?>{
                'albumId': 'alb_shared',
                'sha256': 'a' * 64,
                'caption': '第一张',
                'layer': 'shared',
              },
            ),
          );
          await pair.bob.submitCustomOp(
            SyncOp(
              opId: 'op_serial_2',
              spaceId: pair.bob.space.spaceId,
              entityId: 'p_serial_2',
              type: SyncOpType.photoUpsert,
              hlc: hlc2,
              authorMemberId: 'bob',
              deviceId: 'dev_b',
              payload: <String, Object?>{
                'albumId': 'alb_shared',
                'sha256': 'b' * 64,
                'caption': '第二张',
                'layer': 'shared',
              },
            ),
          );
          await pair.bob.syncNow();
          await pair.alice.syncNow();

          expect(pair.alice.mergeEngine.photoForMedia('p_serial_1'), isNotNull);
          expect(pair.alice.mergeEngine.photoForMedia('p_serial_2'), isNotNull);

          pair.alice.dispose();
          pair.bob.dispose();
        },
      );
    },
  );

  group(
    'FIX-05 AlbumLibraryStore batch mutations and CoupleLibraryBridge blob concurrency',
    () {
      test(
        'runBatchSyncedMutations coalesces N mutations into 1 notification and recovers on throw',
        () async {
          final library = AlbumLibraryStore(useDetailedStorage: false);
          await library.load();
          final album = library.createAlbum(title: '共享相册');
          var notifications = 0;
          library.addListener(() => notifications += 1);

          library.runBatchSyncedMutations(() {
            for (var i = 0; i < 15; i++) {
              library.applySyncedAlbumMutation(
                SyncedAlbumMutation(
                  kind: SyncedAlbumMutationKind.upsertPhoto,
                  albumId: album.albumId,
                  photo: PhotoItem(
                    id: 'batch_p_$i',
                    assetPath: '/user_photos/batch_p_$i.jpg',
                    aspectHint: 'square',
                    sha256: i.toRadixString(16).padLeft(2, '0') * 32,
                    caption: '第 $i 张',
                    location: '',
                    dateLabel: '2026.12.19',
                    timeLabel: '12:00',
                    createdAtMs: 1797652800000 + i,
                  ),
                ),
              );
            }
          });

          expect(notifications, 1);
          expect(library.albumById(album.albumId)!.photos.length, 15);

          expect(
            () => library.runBatchSyncedMutations(() {
              library.applySyncedAlbumMutation(
                SyncedAlbumMutation(
                  kind: SyncedAlbumMutationKind.upsertPhoto,
                  albumId: album.albumId,
                  photo: PhotoItem(
                    id: 'batch_p_err',
                    assetPath: '/user_photos/batch_p_err.jpg',
                    aspectHint: 'square',
                    sha256: 'f' * 64,
                    caption: '异常前',
                    location: '',
                    dateLabel: '2026.12.19',
                    timeLabel: '12:01',
                    createdAtMs: 1797652900000,
                  ),
                ),
              );
              throw StateError('boom');
            }),
            throwsStateError,
          );
          expect(notifications, 2);

          library.applySyncedAlbumMutation(
            SyncedAlbumMutation(
              kind: SyncedAlbumMutationKind.upsertPhoto,
              albumId: album.albumId,
              photo: PhotoItem(
                id: 'batch_p_after',
                assetPath: '/user_photos/batch_p_after.jpg',
                aspectHint: 'square',
                sha256: 'e' * 64,
                caption: '异常后',
                location: '',
                dateLabel: '2026.12.19',
                timeLabel: '12:02',
                createdAtMs: 1797652950000,
              ),
            ),
          );
          expect(notifications, 3);
          library.dispose();
        },
      );

      test(
        'ensureSyncedPhotoBlobLocal deduplicates same hash, retries after failure, and caps 20 downloads to <= 4 concurrent',
        () async {
          final library = AlbumLibraryStore(useDetailedStorage: false);
          await library.load();
          final pair = await createPairedStores();
          final hub = MockSyncRelayHub();

          var activeDownloads = 0;
          var peakDownloads = 0;
          var totalNetworkCalls = 0;
          var failFirstForHash = true;
          final failHash = '9' * 64;
          final delayedTransport = _DelayedBlobTransport(
            hub: hub,
            deviceId: 'dev_a',
            onDownload: (blobHash, tier) async {
              totalNetworkCalls += 1;
              activeDownloads += 1;
              if (activeDownloads > peakDownloads) {
                peakDownloads = activeDownloads;
              }
              await Future<void>.delayed(const Duration(milliseconds: 20));
              activeDownloads -= 1;
              if (blobHash == failHash && failFirstForHash) {
                failFirstForHash = false;
                return SyncBlobTransferResult.failure(
                  blobHash: blobHash,
                  tier: tier,
                  errorCode: 'transient_network',
                  errorMessage: 'temporary error',
                );
              }
              final plain = Uint8List.fromList(utf8.encode('img_$blobHash'));
              final encrypted = await pair.alice.encryptMediaBlob(
                blobHash: blobHash,
                plainBytes: plain,
              );
              return SyncBlobTransferResult(
                ok: true,
                blobHash: blobHash,
                tier: tier,
                encryptedBytes: encrypted,
                bytesTransferred: encrypted?.length ?? 0,
              );
            },
          );

          await pair.alice.connectTransport(
            delayedTransport,
            configOverride: SyncTransportConfig(
              spaceId: pair.alice.space.spaceId,
              memberId: pair.alice.myMemberId,
              deviceId: 'dev_a',
            ),
          );

          final bridge = CoupleLibraryBridge(
            libraryStore: library,
            coupleSpaceStore: pair.alice,
          );

          void registerSharedHash(String photoId, String hash) {
            pair.alice.mergeEngine.applyOp(
              SyncOp(
                opId: 'seed_$photoId',
                spaceId: pair.alice.space.spaceId,
                entityId: photoId,
                type: SyncOpType.photoUpsert,
                hlc: HlcTimestamp(
                  physicalMs: DateTime.now().millisecondsSinceEpoch,
                  logicalCounter: 1,
                  deviceId: pair.alice.myDeviceId,
                ),
                authorMemberId: pair.alice.myMemberId,
                deviceId: pair.alice.myDeviceId,
                payload: <String, dynamic>{
                  'albumId': 'shared_album',
                  'sha256': hash,
                  'thumbBlobHash': hash,
                  'layer': 'shared',
                },
              ),
            );
          }

          // 1. 同一资源并发请求 5 次 -> 仅执行 1 次网络下载
          final sameHash = '1' * 64;
          registerSharedHash('photo_same', sameHash);
          final sameResults = await Future.wait<String?>(
            List<Future<String?>>.generate(
              5,
              (_) => bridge.ensureSyncedPhotoBlobLocal(
                blobKey: sameHash,
                tier: SyncBlobTier.thumbnail,
              ),
            ),
          );
          expect(sameResults.every((p) => p != null && p.isNotEmpty), isTrue);
          expect(totalNetworkCalls, 1);

          // 2. 下载失败后释放去重键与并发名额，允许再次重试成功
          registerSharedHash('photo_fail', failHash);
          final firstFail = await bridge.ensureSyncedPhotoBlobLocal(
            blobKey: failHash,
            tier: SyncBlobTier.thumbnail,
          );
          expect(firstFail, isNull);
          final retryOk = await bridge.ensureSyncedPhotoBlobLocal(
            blobKey: failHash,
            tier: SyncBlobTier.thumbnail,
          );
          expect(retryOk, isNotNull);

          // 3. 20 个不同资源同时发起 -> 实际并发峰值不超过 4
          peakDownloads = 0;
          final manyHashes = List<String>.generate(
            20,
            (i) => (i + 16).toRadixString(16).padLeft(2, '0') * 32,
          );
          for (var i = 0; i < manyHashes.length; i++) {
            registerSharedHash('photo_many_$i', manyHashes[i]);
          }
          final manyResults = await Future.wait<String?>(
            manyHashes.map(
              (h) => bridge.ensureSyncedPhotoBlobLocal(
                blobKey: h,
                tier: SyncBlobTier.thumbnail,
              ),
            ),
          );
          expect(manyResults.every((p) => p != null && p.isNotEmpty), isTrue);
          expect(peakDownloads, lessThanOrEqualTo(4));
          expect(bridge.debugPeakConcurrentBlobDownloads, lessThanOrEqualTo(4));

          bridge.dispose();
          pair.alice.dispose();
          pair.bob.dispose();
          library.dispose();
        },
      );
    },
  );
}
