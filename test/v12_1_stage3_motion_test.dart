import 'dart:io';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalPeer extends LanRealtimeTransport {
  final requested = <String>[];
  @override
  bool get hasConnectedPeer => true;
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
      bytesTransferred: 32,
      encryptedBytes: Uint8List(32),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  test('motion tier backwards compatible and hash constrained', () {
    expect(SyncBlobTier.fromStorage('motion_video'), SyncBlobTier.motion);
    expect(SyncPhotoRecord.fromJson({}).motionPayload, isEmpty);
    expect(
      SyncPhotoRecord.fromJson({'motionBlobHash': '../private_vault'})
          .motionBlobHash,
      isEmpty,
    );
  });
  for (final kind in ['embedded', 'separate', 'failed', 'private']) {
    test('C07 $kind motion after original commit', () async {
      const sync = MethodChannel('s3/motion');
      final hash = 'ab' * 32;
      final track = 'cd' * 32;
      final scratch = await Directory.systemTemp.createTemp('motion_s3_');
      addTearDown(() => scratch.delete(recursive: true));
      final path = '${scratch.path}/motion/$hash.motion.mp4'.replaceAll('\\', '/');
      await File(path).create(recursive: true);
      await File(path).writeAsBytes([1, 2, 3]);
      final meta = {
        'motionVideoPath': path,
        'hasMotionAudio': true,
        'motionRotation': 90,
        'motionDurationMs': 1850,
      };
      var saved = false;
      messenger.setMockMethodCallHandler(sync, (call) async {
        if (call.method == 'resolveSyncBlobPath') return {'exists': false};
        if (call.method == 'decryptAndWriteSyncBlob') {
          saved = true;
          return {'ok': true, 'path': '/tmp/$hash.bin'};
        }
        if (call.method == 'resolveSyncedMotion') {
          return kind == 'embedded' && saved ? meta : {};
        }
        if (call.method == 'commitSyncedMotion' && kind == 'separate') {
          return meta;
        }
        throw MissingPluginException();
      });
      addTearDown(() => messenger.setMockMethodCallHandler(sync, null));
      final local = CoupleSpaceStore(
        syncChannel: sync,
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
      final lan = _LocalPeer();
      await local.connectTransport(lan);
      final bridge = CoupleLibraryBridge(
        libraryStore: library,
        coupleSpaceStore: local,
      );
      addTearDown(bridge.dispose);

      final album = library.createAlbum(
        title: 'tests',
        emitSyncEvent: false,
        initialPhotos: [
          PhotoItem(
            id: 'live',
            assetPath: 'sync://blob/$hash',
            sha256: hash,
            timeLabel: '12:00',
            dateLabel: '2026',
            caption: 'Live',
            aspectHint: 'portrait',
            location: '',
          ),
        ],
      );
      final id = album.photos.single.id;
      await local.addPhoto(
        photoId: id,
        albumId: album.albumId,
        sha256: hash,
        motion: kind == 'embedded'
            ? {}
            : {
                'isMotionPhoto': true,
                'motionBlobHash': track,
                'motionDurationMs': 1850,
              },
      );
      if (kind == 'private') {
        await bridge.setAlbumIsolation(
          albumId: album.albumId,
          layer: SpaceIsolationLayer.personal,
        );
      }
      await bridge.ensureSyncedPhotoBlobLocal(
        blobKey: hash,
        tier: SyncBlobTier.original,
        checkDisk: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(saved, isTrue);
      final item = library.albumById(album.albumId)!.photos.single;
      expect(item.isLivePhoto, kind == 'embedded' || kind == 'separate');
      if (item.isLivePhoto) {
        expect(item.hasMotionAudio, isTrue);
        expect(item.motionRotation, 90);
      }
      expect(
        lan.requested.contains(track),
        kind == 'separate' || kind == 'failed',
      );
    });
  }
}
