import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_live_sync_section.dart';
import 'package:couple_photo_prototype/widgets/viewer_exif_darkroom_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const lanChannel = MethodChannel('test/v125_s123_lan');
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const motionPlayerChannel = MethodChannel('couple_photo_prototype/motion_video');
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
  });

  tearDown(() async {
    await setGuestLocked(false);
    messenger.setMockMethodCallHandler(VaultService.defaultChannel, null);
    messenger.setMockMethodCallHandler(syncChannel, null);
    messenger.setMockMethodCallHandler(lanChannel, null);
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(motionPlayerChannel, null);
  });

  group('V12.5 B-Verification — S1 / S2 / S3 Deep Edge Cases', () {
    test(
      'S3-1 & S3-2: legacy/invalid replies preserve historical evidence without fabricating errors; same-ID session rotation, revocation, and rebind block stale writes',
      () async {
        final sessionByPeer = <String, String>{
          'dev_bob_b': 'sess_b_v1',
          'dev_bob_c': 'sess_c_v1',
        };
        var replyMode = 'saved1_ok'; // 'saved1_ok' | 'legacy_no_saved1' | 'hold'
        Completer<void>? heldReplyTrigger;
        late LanRealtimeTransport lan;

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
          if (call.method == 'hasMasterKey') return true;
          return null;
        });
        messenger.setMockMethodCallHandler(lanChannel, (call) async {
          if (call.method == 'startLanDiscoveryAndServer') {
            return <String, Object?>{
              'ok': true,
              'host': '192.168.1.50',
              'port': 48750,
            };
          }
          if (call.method == 'partnerProofSession') {
            final peerId = call.arguments['peerId'] as String;
            return sessionByPeer[peerId];
          }
          if (call.method == 'encryptEnvelope') {
            final opsJson = call.arguments['opsJson'] as String;
            return <String, Object?>{
              'keyVersion': 1,
              'nonceB64': base64Encode(List<int>.filled(12, 1)),
              'ciphertextB64': base64Encode(utf8.encode(opsJson)),
              'authTagB64': base64Encode(List<int>.filled(16, 2)),
              'aadB64': '',
            };
          }
          if (call.method == 'decryptEnvelope') {
            final env = call.arguments['envelope'] as Map;
            return utf8.decode(base64Decode(env['ciphertextB64'] as String));
          }
          if (call.method == 'sendLanFrame') {
            final kind = call.arguments['frameKind'] as String;
            final peerId = call.arguments['peerId'] as String;
            final bytes = call.arguments['payloadBytes'] as Uint8List;
            if (kind == 'blob_has_query') {
              final outer = Map<String, dynamic>.from(
                jsonDecode(utf8.decode(bytes)) as Map,
              );
              final sealed = Map<String, dynamic>.from(outer['sealed'] as Map);
              final decoded = Map<String, dynamic>.from(
                jsonDecode(
                  utf8.decode(base64Decode(sealed['ciphertextB64'] as String)),
                ) as Map,
              );
              final queryId = decoded['queryId'] as String;
              final items = (decoded['items'] as List)
                  .cast<Map<Object?, Object?>>();
              final sentSession = decoded['session'] as String;
              final modeSnapshot = replyMode;

              Future<void> emitReply() async {
                final trigger = heldReplyTrigger;
                if (modeSnapshot == 'hold' && trigger != null) {
                  await trigger.future;
                }
                final present = <String, Object?>{};
                for (final item in items) {
                  final key = item['key'] as String;
                  present[key] = true;
                  if (modeSnapshot != 'legacy_no_saved1') {
                    present['saved1:$key'] = true;
                  }
                }
                final replyPlain = jsonEncode(<String, Object?>{
                  'kind': 'blob_has_reply',
                  'spaceId': decoded['spaceId'],
                  'recipient': 'dev_alice_s3',
                  'session': sentSession,
                  'queryId': queryId,
                  'digest': SyncCryptoHelper.sha256Hex(jsonEncode(items)),
                  'present': present,
                });
                final replySealed = <String, Object?>{
                  'algorithm': 'AES-256-GCM',
                  'keyVersion': 1,
                  'senderMemberId': 'bob',
                  'senderDeviceId': peerId,
                  'envelopeId': 'proof_s3_${DateTime.now().microsecondsSinceEpoch}',
                  'sentAtMs': DateTime.now().millisecondsSinceEpoch,
                  'nonceB64': base64Encode(List<int>.filled(12, 3)),
                  'ciphertextB64': base64Encode(utf8.encode(replyPlain)),
                  'authTagB64': base64Encode(List<int>.filled(16, 4)),
                };
                lan.handleNativeEvent(<String, Object?>{
                  'type': 'lan_frame',
                  'peerId': peerId,
                  'payloadBytes': Uint8List.fromList(
                    utf8.encode(
                      jsonEncode(<String, Object?>{
                        'frameKind': 'blob_has_reply',
                        'sealed': replySealed,
                      }),
                    ),
                  ),
                });
              }

              unawaited(Future<void>.microtask(emitReply));
            }
            return <String, Object?>{'ok': true, 'bytesSent': bytes.length};
          }
          return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
        });

        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        await library.load();
        await interactions.load();
        final photo = PhotoItem(
          id: 'p_s3_1',
          assetPath: '/user_photos/s3_1.jpg',
          aspectHint: 'portrait',
          dateLabel: '2026.12.21',
          timeLabel: '09:00',
          caption: 'S3 验证照',
          sha256: '1' * 64,
        );
        final album = library.createAlbum(
          title: 'S3 相册',
          initialPhotos: <PhotoItem>[photo],
        );

        final store = CoupleSpaceStore(
          initialMemberId: 'alice',
          initialDeviceId: 'dev_alice_s3',
          enableDiskPersistence: false,
        );
        await store.load();
        final invite = await store.createWaxPairingInvite(customSpaceId: 'space_s3');
        final partner = CoupleSpaceStore(
          initialMemberId: 'bob',
          initialDeviceId: 'dev_bob_b',
          enableDiskPersistence: false,
        );
        await partner.load();
        await partner.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
        store.completePairingWithPartner(
          partnerMemberId: partner.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: 'dev_bob_b',
          partnerDeviceName: '手机 B',
          partnerPublicKeyB64: partner.myPublicKeyB64,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        final updatedPartner = store.space.partner!.copyWith(
          devices: <SyncDevice>[
            store.space.partner!.devices.first.copyWith(addedAtMs: now),
            SyncDevice(
              deviceId: 'dev_bob_c',
              memberId: partner.myMemberId,
              deviceName: '平板 C',
              formFactor: DeviceFormFactor.tablet,
              addedAtMs: now + 1,
              lastSeenAtMs: now + 1,
              isOnline: true,
            ),
          ],
        );
        final snap = Map<String, dynamic>.from(store.exportPersistenceSnapshot());
        final spaceJson = Map<String, dynamic>.from(snap['space'] as Map);
        spaceJson['members'] = <Object?>[
          store.space.me!.toJson(),
          updatedPartner.toJson(),
        ];
        snap['space'] = spaceJson;
        store.importPersistenceSnapshot(snap);

        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_s3_album',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now + 2, logicalCounter: 1, deviceId: store.myDeviceId),
            type: SyncOpType.albumMetaUpdate,
            entityId: album.albumId,
            payload: <String, Object?>{'title': album.title, 'layer': 'shared'},
          ),
        );
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_s3_photo',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now + 3, logicalCounter: 1, deviceId: store.myDeviceId),
            type: SyncOpType.photoUpsert,
            entityId: photo.id,
            payload: <String, Object?>{
              'photoId': photo.id,
              'albumId': album.albumId,
              'sha256': photo.sha256,
            },
          ),
        );

        lan = LanRealtimeTransport(
          channel: lanChannel,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        await store.connectTransport(
          lan,
          configOverride: SyncTransportConfig(
            spaceId: store.space.spaceId,
            memberId: store.myMemberId,
            deviceId: store.myDeviceId,
          ),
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
          partner.dispose();
        });

        lan.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': 'dev_bob_b'});
        lan.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': 'dev_bob_c'});
        await pumpEventQueue();

        // 1) Initial positive proof on B establishes historical timestamp.
        final firstRes = await bridge.refreshPhotoDelivery(
          <String>[photo.id],
          targetPeerId: 'dev_bob_b',
        );
        expect(firstRes?[photo.id]?.fullySaved, isTrue);
        final historicalTs = bridge.photoDelivery(photo.id, peerId: 'dev_bob_b')?.originalAtMs;
        expect(historicalTs, isNotNull);

        // 2) Legacy peer reply (missing saved1:) returns null, records inconclusive check,
        //    and MUST retain the valid historical evidence without fabricating failure.
        replyMode = 'legacy_no_saved1';
        final legacyRes = await bridge.refreshPhotoDelivery(
          <String>[photo.id],
          targetPeerId: 'dev_bob_b',
        );
        expect(legacyRes, isNull);
        expect(
          bridge.photoDelivery(photo.id, peerId: 'dev_bob_b')?.originalAtMs,
          historicalTs,
        );
        expect(
          bridge.lastDeliveryCheckForPeer('dev_bob_b')?.inconclusive,
          isTrue,
        );

        // 3) Same-ID reconnect rotating partnerProofSession mid-query MUST reject stale reply!
        replyMode = 'hold';
        final triggerC = Completer<void>();
        heldReplyTrigger = triggerC;
        final pendingC = bridge.refreshPhotoDelivery(
          <String>[photo.id],
          targetPeerId: 'dev_bob_c',
        );
        await pumpEventQueue();
        // Disconnect and reconnect C with a new session ID.
        lan.handleNativeEvent(<String, Object?>{'type': 'lan_peer_disconnected', 'peerId': 'dev_bob_c'});
        sessionByPeer['dev_bob_c'] = 'sess_c_v2';
        lan.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': 'dev_bob_c'});
        await pumpEventQueue();
        triggerC.complete();
        final staleC = await pendingC;
        expect(staleC, isNull);
        expect(
          bridge.photoDelivery(photo.id, peerId: 'dev_bob_c')?.originalAtMs,
          isNull,
        );

        // 4) Confirm C legitimately under new session, then REVOKE C in mergeEngine:
        //    photoDelivery(photo, peerId: 'dev_bob_c') MUST immediately return null (B-DEF-01).
        replyMode = 'saved1_ok';
        final validC = await bridge.refreshPhotoDelivery(
          <String>[photo.id],
          targetPeerId: 'dev_bob_c',
        );
        expect(validC?[photo.id]?.fullySaved, isTrue);

        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_revoke_c_s3',
            spaceId: store.space.spaceId,
            authorMemberId: partner.myMemberId,
            deviceId: 'dev_bob_b',
            hlc: HlcTimestamp(physicalMs: now + 50, logicalCounter: 1, deviceId: 'dev_bob_b'),
            type: SyncOpType.deviceRevoke,
            entityId: 'dev_bob_c',
            payload: const <String, Object?>{
              'targetDeviceId': 'dev_bob_c',
              'reason': 'lost_tablet',
            },
          ),
        );
        // Even before space.partner.devices list is refreshed, revoked device evidence MUST NOT leak!
        expect(
          bridge.photoDelivery(photo.id, peerId: 'dev_bob_c'),
          isNull,
        );
        expect(
          bridge.lastDeliveryCheckForPeer('dev_bob_c'),
          isNull,
        );
        expect(
          await bridge.refreshPhotoDelivery(
            <String>[photo.id],
            targetPeerId: 'dev_bob_c',
          ),
          isNull,
        );

        // 5) Unbind & rebind to a new space mid-query MUST discard stale reply from old space!
        replyMode = 'hold';
        final triggerRebind = Completer<void>();
        heldReplyTrigger = triggerRebind;
        final pendingRebind = bridge.refreshPhotoDelivery(
          <String>[photo.id],
          targetPeerId: 'dev_bob_b',
        );
        await pumpEventQueue();
        await store.gracefulUnbind();
        final invite2 = await store.createWaxPairingInvite(customSpaceId: 'space_s3_rebind');
        final partner2 = CoupleSpaceStore(
          initialMemberId: 'carol',
          initialDeviceId: 'dev_bob_b',
          enableDiskPersistence: false,
        );
        addTearDown(partner2.dispose);
        await partner2.load();
        await partner2.acceptWaxPairingInvite(invite2, myDisplayName: 'Carol');
        store.completePairingWithPartner(
          partnerMemberId: partner2.myMemberId,
          partnerDisplayName: 'Carol',
          partnerDeviceId: 'dev_bob_b',
          partnerDeviceName: '新伴侣手机',
          partnerPublicKeyB64: partner2.myPublicKeyB64,
        );
        triggerRebind.complete();
        expect(await pendingRebind, isNull);
        expect(bridge.photoDelivery(photo.id, peerId: 'dev_bob_b'), isNull);
      },
    );

    test(
      'S2-100: 92 stills + 7 full live + 1 split across B(orig)/C(motion) => 99/100; B offline never falls back to C; completing B yields 100/100 union',
      () async {
        final peerRepliesByHash = <String, Map<String, Map<String, bool>>>{
          'dev_bob_b': <String, Map<String, bool>>{},
          'dev_bob_c': <String, Map<String, bool>>{},
        };
        final queriedPeers = <String>[];
        late LanRealtimeTransport lan;

        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          if (call.method == 'read') return null;
          if (call.method == 'write') return true;
          return null;
        });
        messenger.setMockMethodCallHandler(syncChannel, (call) async {
          if (call.method == 'saveCoupleSpaceSnapshot') return <String, Object?>{'ok': true};
          if (call.method == 'loadSpaceMasterKey') return <String, Object?>{'hasKey': true};
          if (call.method == 'hasMasterKey') return true;
          return null;
        });
        messenger.setMockMethodCallHandler(lanChannel, (call) async {
          if (call.method == 'startLanDiscoveryAndServer') {
            return <String, Object?>{'ok': true, 'host': '192.168.1.51', 'port': 48751};
          }
          if (call.method == 'partnerProofSession') {
            return 'sess_${call.arguments['peerId']}';
          }
          if (call.method == 'encryptEnvelope') {
            final opsJson = call.arguments['opsJson'] as String;
            return <String, Object?>{
              'keyVersion': 1,
              'nonceB64': base64Encode(List<int>.filled(12, 1)),
              'ciphertextB64': base64Encode(utf8.encode(opsJson)),
              'authTagB64': base64Encode(List<int>.filled(16, 2)),
              'aadB64': '',
            };
          }
          if (call.method == 'decryptEnvelope') {
            final env = call.arguments['envelope'] as Map;
            return utf8.decode(base64Decode(env['ciphertextB64'] as String));
          }
          if (call.method == 'sendLanFrame') {
            final kind = call.arguments['frameKind'] as String;
            final peerId = call.arguments['peerId'] as String;
            final bytes = call.arguments['payloadBytes'] as Uint8List;
            if (kind == 'blob_has_query') {
              queriedPeers.add(peerId);
              final outer = Map<String, dynamic>.from(jsonDecode(utf8.decode(bytes)) as Map);
              final sealed = Map<String, dynamic>.from(outer['sealed'] as Map);
              final decoded = Map<String, dynamic>.from(
                jsonDecode(utf8.decode(base64Decode(sealed['ciphertextB64'] as String))) as Map,
              );
              final items = (decoded['items'] as List).cast<Map<Object?, Object?>>();
              final present = <String, Object?>{};
              for (final item in items) {
                final key = item['key'] as String;
                final photoId = item['photoId'] as String;
                final tier = item['tier'] as String;
                final ok = peerRepliesByHash[peerId]?[photoId]?[tier] == true;
                present[key] = ok;
                present['saved1:$key'] = ok;
              }
              final replyPlain = jsonEncode(<String, Object?>{
                'kind': 'blob_has_reply',
                'spaceId': decoded['spaceId'],
                'recipient': 'dev_alice_100',
                'session': decoded['session'],
                'queryId': decoded['queryId'],
                'digest': SyncCryptoHelper.sha256Hex(jsonEncode(items)),
                'present': present,
              });
              final replySealed = <String, Object?>{
                'algorithm': 'AES-256-GCM',
                'keyVersion': 1,
                'senderMemberId': 'bob',
                'senderDeviceId': peerId,
                'envelopeId': 'proof_100_${queriedPeers.length}',
                'sentAtMs': DateTime.now().millisecondsSinceEpoch,
                'nonceB64': base64Encode(List<int>.filled(12, 3)),
                'ciphertextB64': base64Encode(utf8.encode(replyPlain)),
                'authTagB64': base64Encode(List<int>.filled(16, 4)),
              };
              scheduleMicrotask(() {
                lan.handleNativeEvent(<String, Object?>{
                  'type': 'lan_frame',
                  'peerId': peerId,
                  'payloadBytes': Uint8List.fromList(
                    utf8.encode(
                      jsonEncode(<String, Object?>{
                        'frameKind': 'blob_has_reply',
                        'sealed': replySealed,
                      }),
                    ),
                  ),
                });
              });
            }
            return <String, Object?>{'ok': true, 'bytesSent': bytes.length};
          }
          return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
        });

        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        await library.load();
        await interactions.load();
        final photos = <PhotoItem>[];
        for (var i = 0; i < 100; i++) {
          final isLive = i >= 92;
          final sha = i.toRadixString(16).padLeft(64, '0');
          photos.add(
            PhotoItem(
              id: 'p_100_$i',
              assetPath: '/user_photos/p100_$i.jpg',
              aspectHint: 'portrait',
              dateLabel: '2026.12.21',
              timeLabel: '10:00',
              caption: '照片 #$i',
              sha256: sha,
              mediaType: isLive ? 'motion_photo' : 'still',
              motionVideoPath: isLive ? '/user_photos/p100_$i.motion.mp4' : null,
              motionDurationMs: isLive ? 2000 : null,
            ),
          );
        }
        final album = library.createAlbum(title: '百张实测', initialPhotos: photos);

        final store = CoupleSpaceStore(
          initialMemberId: 'alice',
          initialDeviceId: 'dev_alice_100',
          enableDiskPersistence: false,
        );
        await store.load();
        final invite = await store.createWaxPairingInvite(customSpaceId: 'space_100');
        final partner = CoupleSpaceStore(
          initialMemberId: 'bob',
          initialDeviceId: 'dev_bob_b',
          enableDiskPersistence: false,
        );
        await partner.load();
        await partner.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
        store.completePairingWithPartner(
          partnerMemberId: partner.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: 'dev_bob_b',
          partnerDeviceName: '手机 B',
          partnerPublicKeyB64: partner.myPublicKeyB64,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        final updatedPartner = store.space.partner!.copyWith(
          devices: <SyncDevice>[
            store.space.partner!.devices.first.copyWith(addedAtMs: now),
            SyncDevice(
              deviceId: 'dev_bob_c',
              memberId: partner.myMemberId,
              deviceName: '平板 C',
              formFactor: DeviceFormFactor.tablet,
              addedAtMs: now + 1,
              isOnline: true,
            ),
          ],
        );
        final snap = Map<String, dynamic>.from(store.exportPersistenceSnapshot());
        final spaceJson = Map<String, dynamic>.from(snap['space'] as Map);
        spaceJson['members'] = <Object?>[store.space.me!.toJson(), updatedPartner.toJson()];
        snap['space'] = spaceJson;
        store.importPersistenceSnapshot(snap);

        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_100_album',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now + 2, logicalCounter: 1, deviceId: store.myDeviceId),
            type: SyncOpType.albumMetaUpdate,
            entityId: album.albumId,
            payload: <String, Object?>{'title': album.title, 'layer': 'shared'},
          ),
        );
        for (var i = 0; i < 100; i++) {
          final p = photos[i];
          final isLive = i >= 92;
          store.mergeEngine.applyOp(
            SyncOp(
              opId: 'op_100_p_$i',
              spaceId: store.space.spaceId,
              authorMemberId: store.myMemberId,
              deviceId: store.myDeviceId,
              hlc: HlcTimestamp(physicalMs: now + 10 + i, logicalCounter: i, deviceId: store.myDeviceId),
              type: SyncOpType.photoUpsert,
              entityId: p.id,
              payload: <String, Object?>{
                'photoId': p.id,
                'albumId': album.albumId,
                'sha256': p.sha256,
                'isMotionPhoto': isLive,
                if (isLive) 'motionBlobHash': (i + 1000).toRadixString(16).padLeft(64, 'a'),
              },
            ),
          );
          if (i < 99) {
            peerRepliesByHash['dev_bob_b']![p.id] = <String, bool>{
              'original': true,
              if (isLive) 'motion': true,
            };
          } else {
            // Photo #99: B has only original, C has only motion!
            peerRepliesByHash['dev_bob_b']![p.id] = <String, bool>{
              'original': true,
              'motion': false,
            };
            peerRepliesByHash['dev_bob_c']![p.id] = <String, bool>{
              'original': false,
              'motion': true,
            };
          }
        }

        lan = LanRealtimeTransport(
          channel: lanChannel,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        await store.connectTransport(
          lan,
          configOverride: SyncTransportConfig(
            spaceId: store.space.spaceId,
            memberId: store.myMemberId,
            deviceId: store.myDeviceId,
          ),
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
          partner.dispose();
        });

        // Connect C FIRST, then B (swapped connection order!).
        lan.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': 'dev_bob_c'});
        lan.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': 'dev_bob_b'});
        await pumpEventQueue();

        final allIds = photos.map((p) => p.id).toList();
        await bridge.refreshPhotoDelivery(allIds, targetPeerId: 'dev_bob_b');
        await bridge.refreshPhotoDelivery(<String>['p_100_99'], targetPeerId: 'dev_bob_c');

        // Count union fullySaved across 100 photos: MUST be 99/100 (never 100 by stitching B+C)!
        final unionConfirmed99 = allIds
            .where((id) => bridge.resolvePhotoDeliverySummary(id).unionFullySaved)
            .length;
        expect(unionConfirmed99, 99);
        expect(
          bridge.resolvePhotoDeliverySummary('p_100_99').unionHasOriginalPendingMotion,
          isTrue,
        );

        // Now only query the last 1 photo on B after B obtains motion -> 100/100 without re-querying all 100!
        peerRepliesByHash['dev_bob_b']!['p_100_99'] = <String, bool>{
          'original': true,
          'motion': true,
        };
        queriedPeers.clear();
        await bridge.refreshPhotoDelivery(<String>['p_100_99'], targetPeerId: 'dev_bob_b');
        expect(queriedPeers, <String>['dev_bob_b']);
        final unionConfirmed100 = allIds
            .where((id) => bridge.resolvePhotoDeliverySummary(id).unionFullySaved)
            .length;
        expect(unionConfirmed100, 100);
      },
    );

    test(
      'S1-concurrency: concurrent retrySyncedMotionForPhoto deduplicates in-flight downloads and validates mounted motion playback metadata',
      () async {
        var downloadCount = 0;
        final releaseDownload = Completer<void>();
        var originalChecks = 0;
        final photoHash = 'd' * 64;
        final motionHash = 'e' * 64;
        final scratch = await Directory.systemTemp.createTemp('motion_ref_test_');
        addTearDown(() => scratch.delete(recursive: true));
        final motionDir = await Directory('${scratch.path}/motion').create();
        final expectedPath =
            '${motionDir.path}/$photoHash.motion.mp4'.replaceAll('\\', '/');
        final motionFile = File(expectedPath);
        await motionFile.writeAsBytes([1, 2, 3]);
        var committed = false;
        var restoreFile = false;

        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          if (call.method == 'read') return null;
          if (call.method == 'write') return true;
          return null;
        });
        messenger.setMockMethodCallHandler(syncChannel, (call) async {
          if (call.method == 'saveCoupleSpaceSnapshot') return <String, Object?>{'ok': true};
          if (call.method == 'loadSpaceMasterKey') return <String, Object?>{'hasKey': true};
          if (call.method == 'resolveSyncBlobPath' &&
              call.arguments['tier'] == 'original' &&
              call.arguments['blobHash'] == photoHash) {
            originalChecks++;
            return {'exists': true, 'path': '/sync_blobs/original/$photoHash.bin'};
          }
          if (call.method == 'resolveSyncedMotion') {
            return committed
                ? <String, Object?>{'motionVideoPath': expectedPath, 'motionDurationMs': 2100}
                : <String, Object?>{};
          }
          if (call.method == 'commitSyncedMotion') {
            committed = true;
            if (restoreFile) await motionFile.writeAsBytes([4, 5, 6]);
            return <String, Object?>{
              'motionVideoPath': expectedPath,
              'motionDurationMs': 2100,
              'motionWidth': 1080,
              'motionHeight': 1440,
            };
          }
          return null;
        });
        messenger.setMockMethodCallHandler(lanChannel, (call) async {
          if (call.method == 'startLanDiscoveryAndServer') {
            return <String, Object?>{'ok': true, 'host': '192.168.1.52', 'port': 48752};
          }
          if (call.method == 'partnerProofSession') return 'sess_s1_conc';
          if (call.method == 'encryptEnvelope') {
            return <String, Object?>{
              'keyVersion': 1,
              'nonceB64': base64Encode(List<int>.filled(12, 5)),
              'ciphertextB64': base64Encode(utf8.encode(call.arguments['opsJson'] as String)),
              'authTagB64': base64Encode(List<int>.filled(16, 6)),
              'aadB64': '',
            };
          }
          if (call.method == 'sendLanFrame' && call.arguments['frameKind'] == 'blob_get') {
            downloadCount++;
            await releaseDownload.future;
            return <String, Object?>{
              'ok': true,
              'encryptedBytes': Uint8List.fromList(List<int>.filled(48, 9)),
              'bytesSent': 48,
            };
          }
          return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
        });

        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        await library.load();
        await interactions.load();
        final syncedLive = PhotoItem(
          id: 'p_s1_conc',
          assetPath: 'sync://blob/$photoHash',
          aspectHint: 'portrait',
          dateLabel: '2026.12.21',
          timeLabel: '11:00',
          caption: '并发实况',
          sha256: photoHash,
          mediaType: 'motion_photo',
        );
        final album = library.createAlbum(title: '实况并发', initialPhotos: <PhotoItem>[syncedLive]);
        final store = CoupleSpaceStore(
          initialMemberId: 'bob',
          initialDeviceId: 'dev_bob_conc',
          enableDiskPersistence: false,
        );
        await store.load();
        final invite = await store.createWaxPairingInvite(customSpaceId: 'space_s1_conc');
        final sender = CoupleSpaceStore(
          initialMemberId: 'alice',
          initialDeviceId: 'dev_alice_conc',
          enableDiskPersistence: false,
        );
        await sender.load();
        await sender.acceptWaxPairingInvite(invite, myDisplayName: 'Alice');
        store.completePairingWithPartner(
          partnerMemberId: sender.myMemberId,
          partnerDisplayName: 'Alice',
          partnerDeviceId: sender.myDeviceId,
          partnerPublicKeyB64: sender.myPublicKeyB64,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_s1c_album',
            spaceId: store.space.spaceId,
            authorMemberId: sender.myMemberId,
            deviceId: sender.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now, logicalCounter: 1, deviceId: sender.myDeviceId),
            type: SyncOpType.albumMetaUpdate,
            entityId: album.albumId,
            payload: <String, Object?>{'title': album.title, 'layer': 'shared'},
          ),
        );
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_s1c_photo',
            spaceId: store.space.spaceId,
            authorMemberId: sender.myMemberId,
            deviceId: sender.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now + 1, logicalCounter: 1, deviceId: sender.myDeviceId),
            type: SyncOpType.photoUpsert,
            entityId: syncedLive.id,
            payload: <String, Object?>{
              'photoId': syncedLive.id,
              'albumId': album.albumId,
              'sha256': photoHash,
              'isMotionPhoto': true,
              'motionBlobHash': motionHash,
            },
          ),
        );
        final lan = LanRealtimeTransport(
          channel: lanChannel,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
          verifyBlobHashAsCipherSha256: false,
        );
        await store.connectTransport(
          lan,
          configOverride: SyncTransportConfig(
            spaceId: store.space.spaceId,
            memberId: store.myMemberId,
            deviceId: store.myDeviceId,
          ),
        );
        lan.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': sender.myDeviceId});
        await pumpEventQueue();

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
          sender.dispose();
        });

        // 1) metadataOnly policy MUST block receiver-side motion retry with zero network download!
        store.setBandwidthPolicy(SyncBandwidthPolicy.metadataOnly);
        final blockedRes = await bridge.retrySyncedMotionForPhoto(syncedLive.id);
        expect(blockedRes.status, SyncedMotionRetryStatus.blockedByPolicy);
        expect(downloadCount, 0);

        // 2) Switch to wifiFullMirror and fire two concurrent retries -> MUST deduplicate to 1 download (B-DEF-04)!
        store.setBandwidthPolicy(SyncBandwidthPolicy.wifiFullMirror);
        final f1 = bridge.retrySyncedMotionForPhoto(syncedLive.id);
        final f2 = bridge.retrySyncedMotionForPhoto(syncedLive.id);
        await pumpEventQueue();
        releaseDownload.complete();
        final results = await Future.wait<SyncedMotionRetryResult>(<Future<SyncedMotionRetryResult>>[f1, f2]);
        expect(downloadCount, 1);
        expect(originalChecks, 1);
        expect(results.every((r) => r.isReady), isTrue);
        final updated = library.albumById(album.albumId)!.photos.single;
        expect(updated.isLivePhoto, isTrue);
        expect(updated.hasLocalMotionVideo, isTrue);
        expect(updated.motionVideoPath, expectedPath);
        expect(updated.motionDurationMs, 2100);

        // 3) Once mounted locally, subsequent retry short-circuits as alreadyLocal with no extra download.
        final alreadyRes = await bridge.retrySyncedMotionForPhoto(syncedLive.id);
        expect(alreadyRes.status, SyncedMotionRetryStatus.alreadyLocal);
        expect(downloadCount, 1);

        // Stale native metadata must not turn a missing file into success.
        await motionFile.delete();
        Future<SyncedMotionRetryStatus> retry() async =>
            (await bridge.retrySyncedMotionForPhoto(syncedLive.id)).status;
        expect(await retry(), SyncedMotionRetryStatus.downloadFailed);
        await Directory(expectedPath).create();
        expect(await retry(), SyncedMotionRetryStatus.downloadFailed);
        await Directory(expectedPath).delete();
        await motionFile.create();
        expect(await retry(), SyncedMotionRetryStatus.downloadFailed);
        restoreFile = true;
        expect(await retry(), SyncedMotionRetryStatus.attached);
        expect(await motionFile.readAsBytes(), [4, 5, 6]);
        expect(await retry(), SyncedMotionRetryStatus.alreadyLocal);
        expect(downloadCount, 5);

        await bridge.deleteUnauthorizedMotionFile(
          expectedPath,
          albumId: 'another_album',
          photoId: 'another_photo',
        );
        expect(await motionFile.exists(), isTrue);
        await bridge.deleteUnauthorizedMotionFile(
          expectedPath,
          albumId: album.albumId,
          photoId: syncedLive.id,
        );
        expect(await motionFile.exists(), isFalse);
        // A late attachment after cleanup must not publish a dangling path.
        final second = library.createAlbum(
          title: 'Second',
          initialPhotos: [syncedLive.copyWith(id: 'second_live')],
        );
        Future<bool> attachSecond() => library.attachSyncedMotion(
          second.albumId, 'second_live', photoHash,
          {'motionVideoPath': expectedPath},
          authorized: () => true,
        );
        expect(await attachSecond(), isFalse);
        await motionFile.writeAsBytes([7]);
        final attaching = attachSecond();
        final cleanup = bridge.deleteUnauthorizedMotionFile(
          expectedPath, albumId: album.albumId, photoId: syncedLive.id,
        );
        expect(await attaching, isTrue);
        await cleanup;
        expect(await motionFile.readAsBytes(), [7]);
      },
    );

    testWidgets(
      'S3-3: guest lock blocks stale in-flight delivery callback and hides removed/hidden photo EXIF upon unlock; switching devices discards stale peer result',
      (tester) async {
        final holdQuery = Completer<void>();
        late LanRealtimeTransport lan;

        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          if (call.method == 'read') return null;
          if (call.method == 'write') return true;
          return null;
        });
        messenger.setMockMethodCallHandler(syncChannel, (call) async {
          if (call.method == 'saveCoupleSpaceSnapshot') return <String, Object?>{'ok': true};
          if (call.method == 'loadSpaceMasterKey') return <String, Object?>{'hasKey': true};
          return null;
        });
        messenger.setMockMethodCallHandler(lanChannel, (call) async {
          if (call.method == 'startLanDiscoveryAndServer') {
            return <String, Object?>{'ok': true, 'host': '192.168.1.53', 'port': 48753};
          }
          if (call.method == 'partnerProofSession') {
            return 'sess_${call.arguments['peerId']}';
          }
          if (call.method == 'encryptEnvelope') {
            return <String, Object?>{
              'keyVersion': 1,
              'nonceB64': base64Encode(List<int>.filled(12, 1)),
              'ciphertextB64': base64Encode(utf8.encode(call.arguments['opsJson'] as String)),
              'authTagB64': base64Encode(List<int>.filled(16, 2)),
              'aadB64': '',
            };
          }
          if (call.method == 'decryptEnvelope') {
            final env = call.arguments['envelope'] as Map;
            return utf8.decode(base64Decode(env['ciphertextB64'] as String));
          }
          if (call.method == 'sendLanFrame' && call.arguments['frameKind'] == 'blob_has_query') {
            await holdQuery.future;
            // Return inconclusive/empty so late callback would try to show GlassToast if unguarded.
            return <String, Object?>{'ok': false, 'bytesSent': 0};
          }
          return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
        });

        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        await library.load();
        await interactions.load();
        final photo = PhotoItem(
          id: 'p_s3_exif',
          assetPath: '/user_photos/s3_exif.jpg',
          aspectHint: 'portrait',
          dateLabel: '2026.12.21',
          timeLabel: '12:00',
          caption: '绝密拍摄地点说明',
          location: '绝密私藏地标',
          sha256: '9' * 64,
        );
        final album = library.createAlbum(title: '私密同步相册', initialPhotos: <PhotoItem>[photo]);

        final store = CoupleSpaceStore(
          initialMemberId: 'alice',
          initialDeviceId: 'dev_alice_ui',
          enableDiskPersistence: false,
        );
        await store.load();
        final invite = await store.createWaxPairingInvite(customSpaceId: 'space_s3_ui');
        final partner = CoupleSpaceStore(
          initialMemberId: 'bob',
          initialDeviceId: 'dev_bob_ui',
          enableDiskPersistence: false,
        );
        await partner.load();
        await partner.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
        store.completePairingWithPartner(
          partnerMemberId: partner.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: partner.myDeviceId,
          partnerDeviceName: '伴侣主力机',
          partnerPublicKeyB64: partner.myPublicKeyB64,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_s3ui_album',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now, logicalCounter: 1, deviceId: store.myDeviceId),
            type: SyncOpType.albumMetaUpdate,
            entityId: album.albumId,
            payload: <String, Object?>{'title': album.title, 'layer': 'shared'},
          ),
        );
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_s3ui_photo',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now + 1, logicalCounter: 1, deviceId: store.myDeviceId),
            type: SyncOpType.photoUpsert,
            entityId: photo.id,
            payload: <String, Object?>{
              'photoId': photo.id,
              'albumId': album.albumId,
              'sha256': photo.sha256,
            },
          ),
        );
        lan = LanRealtimeTransport(
          channel: lanChannel,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        await store.connectTransport(
          lan,
          configOverride: SyncTransportConfig(
            spaceId: store.space.spaceId,
            memberId: store.myMemberId,
            deviceId: store.myDeviceId,
          ),
        );
        lan.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': partner.myDeviceId});
        await tester.pump();

        final bridge = CoupleLibraryBridge(
          libraryStore: library,
          interactionStore: interactions,
          coupleSpaceStore: store,
        );
        addTearDown(() {
          if (!holdQuery.isCompleted) holdQuery.complete();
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
              body: SingleChildScrollView(
                child: Column(
                  children: <Widget>[
                    V124LiveSyncSection(store: store, bridge: bridge, theme: theme),
                    ViewerExifDarkroomSheet(
                      entry: LibraryPhotoEntry(album: album, photo: photo),
                      theme: theme,
                      coupleSpaceStore: store,
                      coupleLibraryBridge: bridge,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));

        // Start in-flight delivery query.
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await tester.pump();

        // Engage guest lock while query is in flight -> immediately masks all sync & EXIF data!
        await setGuestLocked(true);
        await tester.pump();
        expect(find.byKey(const Key('v124_live_sync_receipt_panel')), findsNothing);
        expect(find.byKey(const Key('viewer_exif_sync_delivery_card')), findsNothing);
        expect(find.textContaining('绝密私藏地标'), findsNothing);

        // Release stale query while still locked -> MUST NOT surface toast or restore UI!
        holdQuery.complete();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.textContaining('本次未能确认'), findsNothing);
        expect(find.byKey(const Key('v124_live_sync_receipt_panel')), findsNothing);

        // Remove the photo from the album while guest lock is active (simulates moving to vault / deleting).
        unawaited(
          library.deletePhotos(
            albumId: album.albumId,
            photoIds: <String>[photo.id],
            deleteLocalFiles: false,
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        await setGuestLocked(false);
        await tester.pump(const Duration(milliseconds: 100));

        // Upon unlock, removed photo MUST NOT leak its stale EXIF or location (B-DEF-03)!
        expect(find.textContaining('绝密私藏地标'), findsNothing);
        expect(find.byKey(const Key('viewer_exif_sync_delivery_card')), findsNothing);
      },
    );

    testWidgets(
      'S3-4: switching selected partner device C -> B mid-query discards stale C callback without polluting B',
      (tester) async {
        final holdC = Completer<void>();
        final queriedPeers = <String>[];

        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          if (call.method == 'read') return null;
          if (call.method == 'write') return true;
          return null;
        });
        messenger.setMockMethodCallHandler(syncChannel, (call) async {
          if (call.method == 'saveCoupleSpaceSnapshot') return <String, Object?>{'ok': true};
          if (call.method == 'loadSpaceMasterKey') return <String, Object?>{'hasKey': true};
          return null;
        });
        messenger.setMockMethodCallHandler(lanChannel, (call) async {
          if (call.method == 'startLanDiscoveryAndServer') {
            return <String, Object?>{'ok': true, 'host': '192.168.1.54', 'port': 48754};
          }
          if (call.method == 'partnerProofSession') {
            return 'sess_${call.arguments['peerId']}';
          }
          if (call.method == 'encryptEnvelope') {
            return <String, Object?>{
              'keyVersion': 1,
              'nonceB64': base64Encode(List<int>.filled(12, 1)),
              'ciphertextB64': base64Encode(utf8.encode(call.arguments['opsJson'] as String)),
              'authTagB64': base64Encode(List<int>.filled(16, 2)),
              'aadB64': '',
            };
          }
          if (call.method == 'sendLanFrame' && call.arguments['frameKind'] == 'blob_has_query') {
            final peerId = call.arguments['peerId'] as String;
            queriedPeers.add(peerId);
            if (peerId == 'dev_bob_c') {
              await holdC.future;
              return <String, Object?>{'ok': false, 'bytesSent': 0};
            }
            return <String, Object?>{'ok': true, 'bytesSent': 12};
          }
          return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
        });

        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        await library.load();
        await interactions.load();
        final photo = PhotoItem(
          id: 'p_s3_switch',
          assetPath: '/user_photos/s3_switch.jpg',
          aspectHint: 'portrait',
          dateLabel: '2026.12.21',
          timeLabel: '13:00',
          caption: '设备切换验证',
          sha256: '8' * 64,
        );
        final album = library.createAlbum(title: '设备切换相册', initialPhotos: <PhotoItem>[photo]);
        final store = CoupleSpaceStore(
          initialMemberId: 'alice',
          initialDeviceId: 'dev_alice_sw',
          enableDiskPersistence: false,
        );
        await store.load();
        final invite = await store.createWaxPairingInvite(customSpaceId: 'space_s3_sw');
        final partner = CoupleSpaceStore(
          initialMemberId: 'bob',
          initialDeviceId: 'dev_bob_b',
          enableDiskPersistence: false,
        );
        await partner.load();
        await partner.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
        store.completePairingWithPartner(
          partnerMemberId: partner.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: 'dev_bob_b',
          partnerDeviceName: '伴侣手机',
          partnerPublicKeyB64: partner.myPublicKeyB64,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        final updatedPartner = store.space.partner!.copyWith(
          devices: <SyncDevice>[
            store.space.partner!.devices.first.copyWith(addedAtMs: now),
            SyncDevice(
              deviceId: 'dev_bob_c',
              memberId: partner.myMemberId,
              deviceName: '伴侣手机',
              formFactor: DeviceFormFactor.phone,
              addedAtMs: now + 1,
              lastSeenAtMs: now + 1,
              isOnline: true,
            ),
          ],
        );
        final snap = Map<String, dynamic>.from(store.exportPersistenceSnapshot());
        final spaceJson = Map<String, dynamic>.from(snap['space'] as Map);
        spaceJson['members'] = <Object?>[store.space.me!.toJson(), updatedPartner.toJson()];
        snap['space'] = spaceJson;
        store.importPersistenceSnapshot(snap);
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_sw_album',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now + 2, logicalCounter: 1, deviceId: store.myDeviceId),
            type: SyncOpType.albumMetaUpdate,
            entityId: album.albumId,
            payload: <String, Object?>{'title': album.title, 'layer': 'shared'},
          ),
        );
        store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_sw_photo',
            spaceId: store.space.spaceId,
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now + 3, logicalCounter: 1, deviceId: store.myDeviceId),
            type: SyncOpType.photoUpsert,
            entityId: photo.id,
            payload: <String, Object?>{
              'photoId': photo.id,
              'albumId': album.albumId,
              'sha256': photo.sha256,
            },
          ),
        );

        final lan = LanRealtimeTransport(
          channel: lanChannel,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        await store.connectTransport(
          lan,
          configOverride: SyncTransportConfig(
            spaceId: store.space.spaceId,
            memberId: store.myMemberId,
            deviceId: store.myDeviceId,
          ),
        );
        lan.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': 'dev_bob_b'});
        lan.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': 'dev_bob_c'});
        await tester.pump();

        final bridge = CoupleLibraryBridge(
          libraryStore: library,
          interactionStore: interactions,
          coupleSpaceStore: store,
        );
        addTearDown(() {
          if (!holdC.isCompleted) holdC.complete();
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
              body: SingleChildScrollView(
                child: V124LiveSyncSection(store: store, bridge: bridge, theme: theme),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        // Same-name partner devices MUST get deterministic suffixes (1) / (2).
        expect(find.textContaining('伴侣手机 (1)'), findsOneWidget);
        expect(find.textContaining('伴侣手机 (2)'), findsOneWidget);

        // Select device C and start an in-flight query.
        await tester.tap(find.byKey(const ValueKey<String>('v124_sync_device_tab_dev_bob_c')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await tester.pump();
        expect(queriedPeers, <String>['dev_bob_c']);

        // Switch immediately to device B before C finishes.
        await tester.tap(find.byKey(const ValueKey<String>('v124_sync_device_tab_dev_bob_b')));
        await tester.pump();

        // Release stale C failure -> MUST NOT show error toast or mark B as inconclusive!
        holdC.complete();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.textContaining('本次未能确认'), findsNothing);
        expect(find.byKey(const Key('v124_sync_last_check_status')), findsNothing);
      },
    );
  });
}
