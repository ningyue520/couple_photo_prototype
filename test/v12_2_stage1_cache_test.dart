import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/utils/scroll_aware_io_scheduler.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/sync/media_reference_guard.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/settings/settings_sync_cache_budget_tile.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _AlbumPeer extends LanRealtimeTransport {
  final requested = <String>[];
  bool online = true;
  @override
  bool get hasConnectedPeer => online;
  @override
  Future<bool> connect(SyncTransportConfig config) async => true;
  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    bool? verifyBlobHashAsCipherSha256,
  }) async {
    requested.add(blobHash);
    return SyncBlobTransferResult(
      ok: true,
      blobHash: blobHash,
      tier: tier,
      localPath: '/original/$blobHash.bin',
      bytesTransferred: 32,
    );
  }
}

void main() {
  test('N11 shared references, live readers and preview fallback', () {
    final hash = 'a' * 64;
    final other = 'b' * 64;
    Set<String> eligible() => MediaReferenceGuard.eligibleHashes(
      recoverable: [hash, hash, other],
      protected: [hash],
    );
    expect(eligible(), {other});
    final view = MediaReferenceGuard.acquire();
    final print = MediaReferenceGuard.acquire();
    expect(eligible(), isEmpty);
    view();
    view();
    expect(eligible(), isEmpty);
    print();
    expect(eligible(), {other});
    PhotoImageProviders.registerSyncBlobFile(hash, '/thumb');
    PhotoImageProviders.registerSyncBlobFile(
      hash,
      '/original',
      isOriginal: true,
    );
    PhotoImageProviders.forgetEvictedOriginals({'/original'});
    expect(
      PhotoImageProviders.cachedSyncBlobPath(hash, preferOriginal: true),
      '/thumb',
    );
    PhotoImageProviders.registerSyncBlobFile(
      hash,
      '/original',
      isOriginal: true,
    );
    PhotoImageProviders.forgetEvictedOriginals({'/motion/$hash.motion.mp4'});
    expect(PhotoImageProviders.hasCachedSyncBlobOriginal(hash), isFalse);
    expect(PhotoImageProviders.cachedSyncBlobPath(hash), '/thumb');
    PhotoImageProviders.evictDiskThumbnail(sha256: hash);
  });
  testWidgets(
    'N11 star and budget persist locally, private albums cannot opt in',
    (tester) async {
      const storage = MethodChannel('couple_photo_prototype/storage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        storage,
        (call) async => call.method == 'read' ? null : true,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      final local = CoupleSpaceStore(
        initialDeviceId: 'phone_a',
        initialMemberId: 'member_a',
      );
      final peer = CoupleSpaceStore(
        initialDeviceId: 'phone_b',
        initialMemberId: 'member_b',
      );
      final library = AlbumLibraryStore(useDetailedStorage: false);
      addTearDown(local.dispose);
      addTearDown(peer.dispose);
      addTearDown(library.dispose);
      await tester.runAsync(() async {
        final invite = await local.createWaxPairingInvite(
          customSpaceId: 'test_space',
        );
        await peer.acceptWaxPairingInvite(invite, myDisplayName: 'B');
        local.completePairingWithPartner(
          partnerMemberId: peer.myMemberId,
          partnerDisplayName: 'B',
          partnerDeviceId: peer.myDeviceId,
          partnerPublicKeyB64: peer.myPublicKeyB64,
        );
      });
      final album = library.createAlbum(title: 'Letters', emitSyncEvent: false);
      var seq = 0;
      void apply(SyncOpType type, String id, Map<String, Object?> payload) {
        local.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_${++seq}',
            spaceId: local.space.spaceId,
            authorMemberId: peer.myMemberId,
            deviceId: peer.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: 1760000000000 + seq,
              logicalCounter: 0,
              deviceId: peer.myDeviceId,
            ),
            type: type,
            entityId: id,
            payload: {'albumId': album.albumId, ...payload},
          ),
        );
      }

      apply(SyncOpType.albumMetaUpdate, album.albumId, {'title': 'Letters'});
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      final bridge = CoupleLibraryBridge(
        libraryStore: library,
        coupleSpaceStore: local,
      );
      addTearDown(bridge.dispose);
      final id = album.albumId;
      expect(bridge.canPin(id), isTrue);
      expect(bridge.budgetGiB, 0);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: AlbumCacheStar(bridge: bridge, albumId: id, theme: theme),
            ),
          ),
        ),
      );
      final star = find.byKey(const Key('shared_album_cache_star'));
      await tester.tap(star);
      await tester.pump();
      expect(bridge.isResident(id), isTrue);
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
      await tester.longPress(star);
      await tester.pump();
      expect(bridge.budgetGiB, 1);
      final snapshot = local.exportPersistenceSnapshot();
      expect(
        peer.exportPersistenceSnapshot().toString(),
        isNot(contains('localCache')),
      );
      bridge.setCachePolicy(id, resident: false, budget: 0);
      expect(bridge.isResident(id), isFalse);
      local.importPersistenceSnapshot(snapshot);
      expect(bridge.isResident(id), isTrue);
      expect(bridge.budgetGiB, 1);
      await bridge.setAlbumIsolation(
        albumId: id,
        layer: SpaceIsolationLayer.personal,
      );
      expect(bridge.canPin(id), isFalse);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'N11 100 pinned originals pause while scrolling and resume serially',
    (tester) async {
      const storage = MethodChannel('couple_photo_prototype/storage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        storage,
        (call) async => call.method == 'read' ? null : true,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      final local = CoupleSpaceStore(
        initialDeviceId: 'phone_a',
        initialMemberId: 'member_a',
      );
      final peer = CoupleSpaceStore(
        initialDeviceId: 'phone_b',
        initialMemberId: 'member_b',
      );
      final library = AlbumLibraryStore(useDetailedStorage: false);
      addTearDown(local.dispose);
      addTearDown(peer.dispose);
      addTearDown(library.dispose);
      await tester.runAsync(() async {
        final invite = await local.createWaxPairingInvite(
          customSpaceId: 'test_space',
        );
        await peer.acceptWaxPairingInvite(invite, myDisplayName: 'B');
        local.completePairingWithPartner(
          partnerMemberId: peer.myMemberId,
          partnerDisplayName: 'B',
          partnerDeviceId: peer.myDeviceId,
          partnerPublicKeyB64: peer.myPublicKeyB64,
        );
      });
      await library.load();
      messenger.setMockMethodCallHandler(CoupleSpaceStore.defaultSyncChannel, (
        call,
      ) async {
        if (call.method == 'resolveSyncBlobPath') return {'exists': false};
        if (call.method == 'resolveSyncedMotion') return {};
        throw MissingPluginException();
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          CoupleSpaceStore.defaultSyncChannel,
          null,
        ),
      );
      final lan = _AlbumPeer();
      await local.connectTransport(lan);
      final album = library.createAlbum(
        title: 'Letters',
        emitSyncEvent: false,
        initialPhotos: [
          for (var i = 1; i <= 100; i++)
            PhotoItem(
              id: 'photo_$i',
              assetPath: 'sync://blob/${i.toRadixString(16).padLeft(64, '0')}',
              sha256: i.toRadixString(16).padLeft(64, '0'),
              timeLabel: '12:00',
              dateLabel: '2026',
              caption: 'Pinned',
              aspectHint: 'portrait',
              location: '',
            ),
        ],
      );
      var seq = 0;
      void apply(SyncOpType type, String id, Map<String, Object?> payload) {
        local.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_${++seq}',
            spaceId: local.space.spaceId,
            authorMemberId: peer.myMemberId,
            deviceId: peer.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: 1760000000000 + seq,
              logicalCounter: 0,
              deviceId: peer.myDeviceId,
            ),
            type: type,
            entityId: id,
            payload: {'albumId': album.albumId, ...payload},
          ),
        );
      }

      apply(SyncOpType.albumMetaUpdate, album.albumId, {'title': 'Letters'});
      for (final photo in album.photos) {
        apply(SyncOpType.photoUpsert, photo.id, {
          'photoId': photo.id,
          'sha256': photo.sha256,
        });
      }
      final bridge = CoupleLibraryBridge(
        libraryStore: library,
        coupleSpaceStore: local,
      );
      addTearDown(bridge.dispose);
      final release = ScrollAwareIoScheduler.instance.beginBusyInteraction();
      bridge.setCachePolicy(album.albumId, resident: true);
      await tester.pump(const Duration(seconds: 4));
      expect(lan.requested, isEmpty);
      release();
      expect(bridge.isResident(album.albumId), isTrue);
      expect(local.hasLiveConnectedPeer, isTrue);
      expect(library.isLoaded, isTrue);
      expect(local.mergeEngine.photos.length, 100);
      expect(
        local.mergeEngine.photos.values.first.addedByMemberId,
        peer.myMemberId,
      );
      expect(local.isOutboundSyncBlocked, isFalse);
      expect(ScrollAwareIoScheduler.instance.isBusy, isFalse);
      await tester.pump(const Duration(seconds: 3));
      for (var i = 0; i < 105; i++) {
        await tester.pump(const Duration(milliseconds: 17));
      }
      expect(lan.requested.toSet(), album.photos.map((p) => p.sha256).toSet());
      expect(lan.requested.length, 100);
      lan.online = false;
      expect(local.hasLiveConnectedPeer, isFalse);
      for (final photo in album.photos) {
        expect(
          PhotoImageProviders.hasCachedSyncBlobOriginal(photo.sha256!),
          isTrue,
        );
        PhotoImageProviders.evictDiskThumbnail(sha256: photo.sha256);
      }
      bridge.dispose();
      await tester.pump(const Duration(seconds: 5));
    },
  );
}
