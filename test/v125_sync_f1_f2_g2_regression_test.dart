import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/favorite_photo_query.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/sync/sync_transfer_queue_models.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/sync_transfer_queue_sheet.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_live_sync_section.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_mutual_favorites_and_share_panel.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_sync_receipt_panel.dart';
import 'package:couple_photo_prototype/widgets/viewer_exif_darkroom_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const lanChannel = MethodChannel('test/v125_f1f2g2_lan');
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  var guestLockedMock = false;

  Future<void> setGuestLocked(bool locked) async {
    guestLockedMock = locked;
    await GuestShowcaseLockController.instance.restore();
  }

  setUp(() {
    guestLockedMock = false;
    messenger.setMockMethodCallHandler(VaultService.defaultChannel, (call) async {
      if (call.method == 'guestStatus') {
        return <String, Object?>{
          'locked': guestLockedMock,
          'biometric': true,
          'primary': true,
        };
      }
      return true;
    });
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'read') return null;
      if (call.method == 'write') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(syncChannel, (call) async {
      if (call.method == 'saveCoupleSpaceSnapshot') {
        return <String, Object?>{'ok': true};
      }
      if (call.method == 'loadSpaceMasterKey') {
        return <String, Object?>{'hasKey': true};
      }
      return null;
    });
  });

  tearDown(() async {
    await setGuestLocked(false);
    messenger.setMockMethodCallHandler(VaultService.defaultChannel, null);
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(syncChannel, null);
    messenger.setMockMethodCallHandler(lanChannel, null);
  });

  group('V12.5 B-Verification — F1 / F2 / G2 Regression & Layout', () {
    testWidgets('F2: open EXIF modal hides when its photo leaves the library', (
      tester,
    ) async {
      final library = AlbumLibraryStore(useDetailedStorage: false);
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      final store = CoupleSpaceStore(
        initialMemberId: 'alice',
        initialDeviceId: 'dev_modal_f2',
        enableDiskPersistence: false,
      );
      await library.load();
      await interactions.load();
      await store.load();
      final photo = PhotoItem(
        id: 'modal_f2_photo',
        assetPath: 'assets/test.jpg',
        aspectHint: 'portrait',
        dateLabel: '2026.12.22',
        timeLabel: '12:00',
        caption: '',
      );
      final album = library.createAlbum(
        title: 'Private modal album',
        initialPhotos: [photo],
      );
      final bridge = CoupleLibraryBridge(
        libraryStore: library,
        interactionStore: interactions,
        coupleSpaceStore: store,
      );
      addTearDown(() {
        bridge.dispose();
        library.dispose();
        interactions.dispose();
        store.dispose();
      });
      final theme = AdaptivePhotoTheme.fallbackLight;
      var calibrationCalls = 0;
      var editCalls = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showViewerExifDarkroomSheet(
                context,
                entry: LibraryPhotoEntry(album: album, photo: photo),
                theme: theme,
                whispers: const [],
                coupleSpaceStore: store,
                coupleLibraryBridge: bridge,
                onApplyDateCity: (photos, edit) {
                  editCalls++;
                  return library.batchUpdatePhotoDateAndCity(photos, edit);
                },
                onCalibrateTakenAt: (time) async {
                  calibrationCalls++;
                  library.updatePhotoTakenAt(
                    album.albumId,
                    photo.id,
                    time.millisecondsSinceEpoch,
                  );
                },
              ),
              child: const Text('Open EXIF'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('Open EXIF'));
      await tester.pumpAndSettle();
      expect(find.text('Private modal album'), findsOneWidget);
      await tester.tap(find.byKey(const Key('darkroom_calibrate_time_btn')));
      await tester.pumpAndSettle();
      expect(find.text('下一步'), findsOneWidget);
      await bridge.hidePhotoForMeOnly(
        albumId: album.albumId,
        photoId: photo.id,
      );
      await tester.pumpAndSettle();
      expect(find.text('下一步'), findsNothing);
      expect(find.text('校准保存'), findsNothing);
      expect(calibrationCalls, 0);
      expect(find.text('Private modal album'), findsNothing);
      await bridge.hidePhotoForMeOnly(
        albumId: album.albumId,
        photoId: photo.id,
        hidden: false,
      );
      await tester.pumpAndSettle();
      expect(find.text('下一步'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Private modal album'), findsOneWidget);
      await tester.tap(find.byKey(const Key('darkroom_taken_at_text')));
      await tester.pumpAndSettle();
      expect(find.text('选择拍摄日期'), findsOneWidget);
      await tester.tap(find.text('选择拍摄日期'));
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsOneWidget);
      await bridge.hidePhotoForMeOnly(
        albumId: album.albumId,
        photoId: photo.id,
      );
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsNothing);
      expect(editCalls, 0);
      await bridge.hidePhotoForMeOnly(
        albumId: album.albumId,
        photoId: photo.id,
        hidden: false,
      );
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('选择拍摄日期'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Private modal album'), findsOneWidget);
      await library.deletePhotos(
        albumId: album.albumId,
        photoIds: [photo.id],
        deleteLocalFiles: false,
      );
      await tester.pump();
      expect(find.text('Private modal album'), findsNothing);
    });

    testWidgets(
      'F1: year, location, personal favorite, mutual favorite, and single-card postcard baseline without saved filters or batch export',
      (tester) async {
        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        final space = CoupleSpaceStore(
          initialMemberId: 'alice',
          initialDeviceId: 'dev_alice_f1',
          enableDiskPersistence: false,
        );
        final partner = CoupleSpaceStore(
          initialMemberId: 'bob',
          initialDeviceId: 'dev_bob_f1',
          enableDiskPersistence: false,
        );
        await library.load();
        await interactions.load();
        await space.load();
        await partner.load();

        final invite = await space.createWaxPairingInvite(
          customSpaceId: 'space_f1',
        );
        await partner.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
        space.completePairingWithPartner(
          partnerMemberId: partner.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: partner.myDeviceId,
          partnerPublicKeyB64: partner.myPublicKeyB64,
        );

        final p2025Kyoto = PhotoItem(
          id: 'p_f1_kyoto',
          assetPath: '/user_photos/f1_kyoto.jpg',
          aspectHint: 'portrait',
          dateLabel: '2025.04.06',
          timeLabel: '16:20',
          caption: '鸭川晚樱',
          location: '京都·鸭川',
          sha256: '1' * 64,
        );
        final p2026Dali = PhotoItem(
          id: 'p_f1_dali',
          assetPath: '/user_photos/f1_dali.jpg',
          aspectHint: 'landscape',
          dateLabel: '2026.08.15',
          timeLabel: '18:05',
          caption: '洱海日落',
          location: '大理·洱海',
          sha256: '2' * 64,
        );
        final album = library.createAlbum(
          title: '四季旅行',
          initialPhotos: <PhotoItem>[p2025Kyoto, p2026Dali],
        );

        final now = DateTime.now().millisecondsSinceEpoch;
        space.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_f1_album',
            spaceId: space.space.spaceId,
            authorMemberId: space.myMemberId,
            deviceId: space.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now,
              logicalCounter: 1,
              deviceId: space.myDeviceId,
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: album.albumId,
            payload: const <String, Object?>{
              'title': '四季旅行',
              'layer': 'shared',
            },
          ),
        );
        for (final p in <PhotoItem>[p2025Kyoto, p2026Dali]) {
          space.mergeEngine.applyOp(
            SyncOp(
              opId: 'op_f1_${p.id}',
              spaceId: space.space.spaceId,
              authorMemberId: space.myMemberId,
              deviceId: space.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now + 1,
                logicalCounter: 1,
                deviceId: space.myDeviceId,
              ),
              type: SyncOpType.photoUpsert,
              entityId: p.id,
              payload: <String, Object?>{
                'photoId': p.id,
                'albumId': album.albumId,
                'sha256': p.sha256,
              },
            ),
          );
        }

        // Personal heart on both, partner heart only on Kyoto -> mutual = {Kyoto}.
        interactions.setFavorite(p2025Kyoto.id, true);
        interactions.setFavorite(p2026Dali.id, true);
        space.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_f1_my_heart',
            spaceId: space.space.spaceId,
            authorMemberId: space.myMemberId,
            deviceId: space.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 2,
              logicalCounter: 1,
              deviceId: space.myDeviceId,
            ),
            type: SyncOpType.dualHeartToggle,
            entityId: p2025Kyoto.id,
            payload: <String, Object?>{
              'albumId': album.albumId,
              'memberId': space.myMemberId,
              'liked': true,
            },
          ),
        );
        space.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_f1_partner_heart',
            spaceId: space.space.spaceId,
            authorMemberId: partner.myMemberId,
            deviceId: partner.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 3,
              logicalCounter: 1,
              deviceId: partner.myDeviceId,
            ),
            type: SyncOpType.dualHeartToggle,
            entityId: p2025Kyoto.id,
            payload: <String, Object?>{
              'albumId': album.albumId,
              'memberId': partner.myMemberId,
              'liked': true,
            },
          ),
        );

        final favQuery = FavoritePhotoQuery(
          library: library,
          interactions: interactions,
          space: space,
        );
        addTearDown(() {
          favQuery.dispose();
          library.dispose();
          interactions.dispose();
          space.dispose();
          partner.dispose();
        });
        await favQuery.initialize();

        // 1) Personal & mutual favorites baseline.
        expect(
          favQuery.snapshot.personal.map((e) => e.photo.id).toSet(),
          <String>{p2025Kyoto.id, p2026Dali.id},
        );
        expect(
          favQuery.snapshot.mutual.map((e) => e.photo.id).toSet(),
          <String>{p2025Kyoto.id},
        );

        // 2) Year & location filter baseline via LibraryQuerySelector.
        final allEntries = library.allPhotoEntries();
        final by2025 = allEntries
            .where((e) => e.photo.dateLabel.startsWith('2025'))
            .map((e) => e.photo.id)
            .toList();
        final byLocation = allEntries
            .where((e) => e.photo.location.contains('大理'))
            .map((e) => e.photo.id)
            .toList();
        expect(by2025, <String>[p2025Kyoto.id]);
        expect(byLocation, <String>[p2026Dali.id]);
        expect(
          LibraryQuerySelector.isPublicSafeAssetPath(p2025Kyoto.assetPath),
          isTrue,
        );

        // 3) Mutual favorites banner exposes single-card postcard only, with zero saved-filter or batch-export controls.
        var postcardTapped = 0;
        final theme = AdaptivePhotoTheme.fallbackLight;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
            home: Scaffold(
              body: V124MutualFavoritesBanner(
                theme: theme,
                data: const V124MutualFavoritesViewData(
                  activeScope: V124HeartFilterScope.mutualFavorites,
                  status: V124MutualFavoritesStatus.available,
                  myFavoriteCount: 2,
                  mutualFavoriteCount: 1,
                  canOpenPostcard: true,
                ),
                onOpenPostcard: () => postcardTapped++,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.textContaining('保存筛选'), findsNothing);
        expect(find.textContaining('批量导出'), findsNothing);
        expect(find.textContaining('批量制卡'), findsNothing);
        final postcardBtn = find.byKey(const Key('v124_mutual_open_postcard_btn'));
        expect(postcardBtn, findsOneWidget);
        await tester.tap(postcardBtn);
        await tester.pump();
        expect(postcardTapped, 1);
      },
    );

    testWidgets(
      'F2: guest lock masks live sync section, EXIF darkroom card, and transfer queue sheet immediately with zero leakage; transfer queue header matches per-device confirmed count',
      (tester) async {
        messenger.setMockMethodCallHandler(lanChannel, (call) async {
          if (call.method == 'startLanDiscoveryAndServer') {
            return <String, Object?>{
              'ok': true,
              'host': '192.168.1.70',
              'port': 48770,
            };
          }
          if (call.method == 'partnerProofSession') {
            return 'sess_f2_queue';
          }
          if (call.method == 'encryptEnvelope') {
            return <String, Object?>{
              'keyVersion': 1,
              'nonceB64': base64Encode(List<int>.filled(12, 1)),
              'ciphertextB64': base64Encode(
                utf8.encode(call.arguments['opsJson'] as String),
              ),
              'authTagB64': base64Encode(List<int>.filled(16, 2)),
              'aadB64': '',
            };
          }
          if (call.method == 'decryptEnvelope') {
            final env = call.arguments['envelope'] as Map;
            return utf8.decode(base64Decode(env['ciphertextB64'] as String));
          }
          return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
        });

        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        await library.load();
        await interactions.load();
        final photo = PhotoItem(
          id: 'p_f2_queue',
          assetPath: '/user_photos/f2_queue.jpg',
          aspectHint: 'portrait',
          dateLabel: '2026.12.21',
          timeLabel: '14:00',
          caption: '私密队列测试照',
          location: '绝密打卡点',
          sha256: '3' * 64,
        );
        final album = library.createAlbum(
          title: '私密伴侣旅程',
          initialPhotos: <PhotoItem>[photo],
        );

        final store = CoupleSpaceStore(
          initialMemberId: 'alice',
          initialDeviceId: 'dev_alice_f2q',
          enableDiskPersistence: false,
        );
        final partner = CoupleSpaceStore(
          initialMemberId: 'bob',
          initialDeviceId: 'dev_bob_f2q',
          enableDiskPersistence: false,
        );
        await store.load();
        await partner.load();
        final invite = await store.createWaxPairingInvite(
          customSpaceId: 'space_f2q',
        );
        await partner.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
        store.completePairingWithPartner(
          partnerMemberId: partner.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: partner.myDeviceId,
          partnerDeviceName: '绝密伴侣手机',
          partnerPublicKeyB64: partner.myPublicKeyB64,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_f2q_album',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now,
              logicalCounter: 1,
              deviceId: store.myDeviceId,
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: album.albumId,
            payload: <String, Object?>{'title': album.title, 'layer': 'shared'},
          ),
        );
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_f2q_photo',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 1,
              logicalCounter: 1,
              deviceId: store.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: photo.id,
            payload: <String, Object?>{
              'photoId': photo.id,
              'albumId': album.albumId,
              'sha256': photo.sha256,
            },
          ),
        );

        final bridge = CoupleLibraryBridge(
          libraryStore: library,
          interactionStore: interactions,
          coupleSpaceStore: store,
        );
        final tracker = SyncTransferQueueTracker();
        store.bindTransferQueueTracker(
          tracker,
          onRetryItem: (_) async => true,
          onRetryAllFailed: () async => 0,
          onClearCompleted: () {},
        );
        final itemKey = 'up:${photo.sha256}:original';
        tracker.enqueueOrUpdate(
          itemKey: itemKey,
          photoId: photo.id,
          albumId: album.albumId,
          displayTitle: '绝密队列照片',
          tier: SyncBlobTier.original,
          direction: SyncTransferDirection.upload,
          totalBytes: 2048000,
        );
        tracker.markCompleted(
          itemKey: itemKey,
          bytesTransferred: 2048000,
        );
        addTearDown(() {
          store.unbindTransferQueueTracker(tracker);
          tracker.dispose();
          bridge.dispose();
          library.dispose();
          interactions.dispose();
          store.dispose();
          partner.dispose();
        });

        final theme = AdaptivePhotoTheme.fallbackLight;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Column(
                  children: <Widget>[
                    TextButton(
                      key: const Key('open_queue_btn'),
                      onPressed: () {
                        unawaited(
                          showSyncTransferQueueSheet(
                            ctx,
                            store: store,
                            theme: theme,
                            coupleLibraryBridge: bridge,
                          ),
                        );
                      },
                      child: const Text('打开队列'),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          children: <Widget>[
                            V124LiveSyncSection(
                              store: store,
                              bridge: bridge,
                              theme: theme,
                            ),
                            ViewerExifDarkroomSheet(
                              entry: LibraryPhotoEntry(
                                album: album,
                                photo: photo,
                              ),
                              theme: theme,
                              coupleSpaceStore: store,
                              coupleLibraryBridge: bridge,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));

        // Open transfer queue sheet with real delivery evidence from bridge (no static peerConfirmedItemKeys passed).
        final lan = LanRealtimeTransport(
          channel: lanChannel,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        messenger.setMockMethodCallHandler(lanChannel, (call) async {
          if (call.method == 'startLanDiscoveryAndServer') {
            return <String, Object?>{
              'ok': true,
              'host': '192.168.1.70',
              'port': 48770,
            };
          }
          if (call.method == 'partnerProofSession') return 'sess_f2_queue';
          if (call.method == 'encryptEnvelope') {
            return <String, Object?>{
              'keyVersion': 1,
              'nonceB64': base64Encode(List<int>.filled(12, 1)),
              'ciphertextB64': base64Encode(
                utf8.encode(call.arguments['opsJson'] as String),
              ),
              'authTagB64': base64Encode(List<int>.filled(16, 2)),
              'aadB64': '',
            };
          }
          if (call.method == 'decryptEnvelope') {
            final env = call.arguments['envelope'] as Map;
            return utf8.decode(base64Decode(env['ciphertextB64'] as String));
          }
          if (call.method == 'sendLanFrame' &&
              call.arguments['frameKind'] == 'blob_has_query') {
            final bytes = call.arguments['payloadBytes'] as Uint8List;
            final outer = Map<String, dynamic>.from(
              jsonDecode(utf8.decode(bytes)) as Map,
            );
            final sealed = Map<String, dynamic>.from(outer['sealed'] as Map);
            final decoded = Map<String, dynamic>.from(
              jsonDecode(
                utf8.decode(base64Decode(sealed['ciphertextB64'] as String)),
              ) as Map,
            );
            final items = (decoded['items'] as List).cast<Map<Object?, Object?>>();
            final present = <String, Object?>{
              for (final i in items) ...<String, Object?>{
                i['key'] as String: true,
                'saved1:${i['key']}': true,
              },
            };
            final replyPlain = jsonEncode(<String, Object?>{
              'kind': 'blob_has_reply',
              'spaceId': decoded['spaceId'],
              'recipient': store.myDeviceId,
              'session': decoded['session'],
              'queryId': decoded['queryId'],
              'digest': SyncCryptoHelper.sha256Hex(jsonEncode(items)),
              'present': present,
            });
            lan.handleNativeEvent(<String, Object?>{
              'type': 'lan_frame',
              'peerId': partner.myDeviceId,
              'payloadBytes': Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'frameKind': 'blob_has_reply',
                    'sealed': <String, Object?>{
                      'algorithm': 'AES-256-GCM',
                      'keyVersion': 1,
                      'senderMemberId': partner.myMemberId,
                      'senderDeviceId': partner.myDeviceId,
                      'envelopeId': 'proof_f2_q',
                      'sentAtMs': DateTime.now().millisecondsSinceEpoch,
                      'nonceB64': base64Encode(List<int>.filled(12, 3)),
                      'ciphertextB64': base64Encode(utf8.encode(replyPlain)),
                      'authTagB64': base64Encode(List<int>.filled(16, 4)),
                    },
                  }),
                ),
              ),
            });
            return <String, Object?>{'ok': true, 'bytesSent': bytes.length};
          }
          return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
        });
        await store.connectTransport(
          lan,
          configOverride: SyncTransportConfig(
            spaceId: store.space.spaceId,
            memberId: store.myMemberId,
            deviceId: store.myDeviceId,
          ),
        );
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': partner.myDeviceId,
        });
        await tester.pump();
        final confirmed = await bridge.refreshPhotoDelivery(
          <String>[photo.id],
          targetPeerId: partner.myDeviceId,
        );
        expect(confirmed?[photo.id]?.fullySaved, isTrue);

        // Open transfer queue sheet.
        await tester.tap(find.byKey(const Key('open_queue_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('sync_transfer_queue_sheet')), findsOneWidget);
        expect(find.textContaining('绝密队列照片'), findsOneWidget);
        // Header summary MUST use live effectiveConfirmed from bridge (B-DEF-09), not stale empty widget set!
        final headerText = tester
            .widget<Text>(find.byKey(const Key('transfer_queue_progress_text')))
            .data;
        expect(
          headerText,
          contains('已送达'),
          reason: 'Transfer queue header must match live per-device evidence from bridge',
        );
        expect(headerText, isNot(contains('本机发送完成')));

        // Engage guest lock -> queue sheet body, sync section, and EXIF card MUST all mask immediately!
        await setGuestLocked(true);
        await tester.pump();
        expect(find.textContaining('绝密队列照片'), findsNothing);
        expect(find.byKey(const Key('transfer_queue_list')), findsNothing);
        expect(find.byKey(const Key('v124_live_sync_receipt_panel')), findsNothing);
        expect(find.byKey(const Key('viewer_exif_sync_delivery_card')), findsNothing);
        expect(find.textContaining('绝密打卡点'), findsNothing);
        expect(find.textContaining('绝密伴侣手机'), findsNothing);

        // Unlock -> restores cleanly.
        await setGuestLocked(false);
        await tester.pump();
        expect(find.textContaining('绝密队列照片'), findsOneWidget);
      },
    );

    testWidgets(
      'G2-1: 1,000-photo receipt list builds 0 rows when collapsed, builds lazily when expanded, and mounts tail row on scroll',
      (tester) async {
        final theme = AdaptivePhotoTheme.fallbackLight;
        final thousandPhotos = List<V124SyncPhotoView>.generate(
          1000,
          (i) => V124SyncPhotoView(
            photoId: 'photo_1k_$i',
            displayName: '千条懒加载项 #$i',
            statusSummary: '等待对方下载或待查询回执',
            components: const <V124SyncComponentView>[],
          ),
        );
        final receipt = V124SyncReceiptViewData(
          state: V124SyncBatchState.sentWaitingAck,
          connectionLine: '已连接同一局域网',
          nextStepHint: '千条列表验证',
          batchSummaryLine: '对方已保存 0/1000 张',
          totalPhotoCount: 1000,
          albums: <V124SyncAlbumGroupView>[
            V124SyncAlbumGroupView(
              albumId: 'album_1k',
              albumTitle: '1000 张测试相册',
              confirmedPhotoCount: 0,
              totalPhotoCount: 1000,
              photos: thousandPhotos,
            ),
          ],
        );

        // 1) Collapsed by default -> 0 rows mounted!
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
            home: Scaffold(
              body: SingleChildScrollView(
                child: V124SyncReceiptPanel(
                  theme: theme,
                  receipt: receipt,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('千条懒加载项 #0'), findsNothing);
        expect(find.text('千条懒加载项 #999'), findsNothing);

        // 2) Tap album header to expand -> head row builds lazily, tail row #999 MUST NOT be mounted!
        await tester.tap(find.text('1000 张测试相册'));
        await tester.pump();
        expect(find.text('千条懒加载项 #0'), findsOneWidget);
        expect(find.text('千条懒加载项 #999'), findsNothing);

        // 3) Jump inner ListView.builder to the bottom -> #999 mounts on demand!
        final innerScrollable = find.byType(ListView).first;
        final listViewWidget = tester.widget<ListView>(innerScrollable);
        expect(listViewWidget.childrenDelegate, isA<SliverChildBuilderDelegate>());
        final scrollableState = tester.state<ScrollableState>(
          find.descendant(
            of: innerScrollable,
            matching: find.byType(Scrollable),
          ),
        );
        scrollableState.position.jumpTo(
          scrollableState.position.maxScrollExtent,
        );
        await tester.pump();
        expect(find.text('千条懒加载项 #999'), findsOneWidget);
      },
    );

    testWidgets(
      'G2-2: 320x640 compact viewport + 2.0x text scale produces ZERO RenderFlex overflow across sync receipt panel, EXIF darkroom sheet, and transfer queue sheet',
      (tester) async {
        final layoutErrors = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          layoutErrors.add(details);
        };
        addTearDown(() {
          FlutterError.onError = prevOnError;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;

        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        await library.load();
        await interactions.load();
        final livePhoto = PhotoItem(
          id: 'p_g2_live',
          assetPath: 'sync://blob/${'4' * 64}',
          aspectHint: 'portrait',
          dateLabel: '2026.12.21',
          timeLabel: '15:30',
          caption: '小屏大字号测试实况照片标题非常非常长用来检验是否溢出',
          location: '小屏大字号测试地点名称很长很长',
          sha256: '4' * 64,
          mediaType: 'motion_photo',
        );
        final album = library.createAlbum(
          title: '小屏大字号超长共享相册名称测试',
          initialPhotos: <PhotoItem>[livePhoto],
        );

        final store = CoupleSpaceStore(
          initialMemberId: 'alice',
          initialDeviceId: 'dev_alice_g2',
          enableDiskPersistence: false,
        );
        final partner = CoupleSpaceStore(
          initialMemberId: 'bob',
          initialDeviceId: 'dev_bob_g2_1',
          enableDiskPersistence: false,
        );
        await store.load();
        await partner.load();
        final invite = await store.createWaxPairingInvite(
          customSpaceId: 'space_g2',
        );
        await partner.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
        store.completePairingWithPartner(
          partnerMemberId: partner.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: partner.myDeviceId,
          partnerDeviceName: '伴侣主力折叠屏手机',
          partnerPublicKeyB64: partner.myPublicKeyB64,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_g2_album',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now,
              logicalCounter: 1,
              deviceId: store.myDeviceId,
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: album.albumId,
            payload: <String, Object?>{'title': album.title, 'layer': 'shared'},
          ),
        );
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_g2_photo',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 1,
              logicalCounter: 1,
              deviceId: store.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: livePhoto.id,
            payload: <String, Object?>{
              'photoId': livePhoto.id,
              'albumId': album.albumId,
              'sha256': livePhoto.sha256,
              'isMotionPhoto': true,
              'motionBlobHash': '5' * 64,
            },
          ),
        );

        final bridge = CoupleLibraryBridge(
          libraryStore: library,
          interactionStore: interactions,
          coupleSpaceStore: store,
        );
        final tracker = SyncTransferQueueTracker();
        store.bindTransferQueueTracker(
          tracker,
          onRetryItem: (_) async => true,
          onRetryAllFailed: () async => 0,
          onClearCompleted: () {},
        );
        final g2Key = 'up:${livePhoto.sha256}:original';
        tracker.enqueueOrUpdate(
          itemKey: g2Key,
          photoId: livePhoto.id,
          albumId: album.albumId,
          displayTitle: '小屏大字号超长原图传输项目名称测试',
          tier: SyncBlobTier.original,
          direction: SyncTransferDirection.upload,
          totalBytes: 4096000,
        );
        tracker.markFailed(
          itemKey: g2Key,
          reason: '局域网连接暂时中断，等待重连后继续传输',
        );
        addTearDown(() {
          store.unbindTransferQueueTracker(tracker);
          tracker.dispose();
          bridge.dispose();
          library.dispose();
          interactions.dispose();
          store.dispose();
          partner.dispose();
        });

        final theme = AdaptivePhotoTheme.fallbackLight;
        Widget wrapSmallLargeText(Widget child) {
          return MaterialApp(
            theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
            builder: (context, appChild) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2.0),
              ),
              child: appChild!,
            ),
            home: Scaffold(body: child),
          );
        }

        // 1) V124LiveSyncSection + V124SyncReceiptPanel (with recovery banner & expanded list) at 320x640 @ 2.0x.
        await tester.pumpWidget(
          wrapSmallLargeText(
            SingleChildScrollView(
              child: Column(
                children: <Widget>[
                  V124LiveSyncSection(
                    store: store,
                    bridge: bridge,
                    theme: theme,
                  ),
                  V124SyncReceiptPanel(
                    theme: theme,
                    initiallyExpandedAlbumIds: const <String>{'g2_album'},
                    recovery: const V124SyncRecoveryViewData(
                      taskKey: 'k_g2',
                      state: V124RecoveryState.resumable,
                      remainingPhotoCount: 3,
                      headline: '检测到 3 项未完成的伴侣传图，已保留进度',
                      detail: '连上同一 Wi-Fi 后可继续传输，或取消未发送项',
                      canContinue: true,
                      canCancel: true,
                    ),
                    onContinueRecovery: () {},
                    onCancelRecovery: () {},
                    receipt: V124SyncReceiptViewData(
                      state: V124SyncBatchState.sentWaitingAck,
                      connectionLine: '已连接同一局域网 · 伴侣主力折叠屏手机',
                      nextStepHint: '仅核对原图和所需实况视频，不含独立留声',
                      batchSummaryLine: '对方已保存 0/1 张（历史记录）',
                      lastConfirmedTimeLabel: '12-21 15:30',
                      lastCheckStatusLine: '本次未能确认，已保留历史记录',
                      totalPhotoCount: 1,
                      deviceTabs: const <V124SyncDeviceTabView>[
                        V124SyncDeviceTabView(
                          deviceId: 'dev_bob_g2_1',
                          label: '伴侣主力折叠屏手机 (1)',
                          confirmedCount: 0,
                          totalCount: 1,
                          isOnline: true,
                        ),
                      ],
                      albums: const <V124SyncAlbumGroupView>[
                        V124SyncAlbumGroupView(
                          albumId: 'g2_album',
                          albumTitle: '小屏大字号超长共享相册名称测试',
                          confirmedPhotoCount: 0,
                          totalPhotoCount: 1,
                          photos: <V124SyncPhotoView>[
                            V124SyncPhotoView(
                              photoId: 'p_g2_live',
                              displayName: '小屏大字号超长照片名称测试实况照片',
                              statusSummary: '原图已保存，实况视频待补传',
                              components: <V124SyncComponentView>[
                                V124SyncComponentView(
                                  id: 'comp_orig',
                                  kind: V124SyncComponentKind.original,
                                  status: V124SyncComponentStatus.peerConfirmed,
                                  totalBytes: 4096000,
                                ),
                                V124SyncComponentView(
                                  id: 'comp_motion',
                                  kind: V124SyncComponentKind.motion,
                                  status: V124SyncComponentStatus.missingOnPeer,
                                  totalBytes: 2048000,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));

        // 2) ViewerExifDarkroomSheet at 320x640 @ 2.0x.
        await tester.pumpWidget(
          wrapSmallLargeText(
            SingleChildScrollView(
              child: ViewerExifDarkroomSheet(
                entry: LibraryPhotoEntry(album: album, photo: livePhoto),
                theme: theme,
                coupleSpaceStore: store,
                coupleLibraryBridge: bridge,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));

        // 3) SyncTransferQueueSheet at 320x640 @ 2.0x.
        await tester.pumpWidget(
          wrapSmallLargeText(
            Builder(
              builder: (ctx) => Center(
                child: TextButton(
                  key: const Key('g2_open_queue'),
                  onPressed: () {
                    unawaited(
                      showSyncTransferQueueSheet(
                        ctx,
                        store: store,
                        theme: theme,
                        coupleLibraryBridge: bridge,
                      ),
                    );
                  },
                  child: const Text('打开队列'),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('g2_open_queue')));
        await tester.pumpAndSettle();

        final overflowMessages = layoutErrors
            .map((e) => e.exceptionAsString())
            .toList(growable: false);
        expect(
          overflowMessages,
          isEmpty,
          reason: '320x640 @ 2.0x textScale produced layout errors:\n${overflowMessages.join('\n')}',
        );
      },
    );
  });
}
