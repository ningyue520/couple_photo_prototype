import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/voice_note_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_live_sync_section.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_sync_receipt_panel.dart';
import 'package:couple_photo_prototype/widgets/viewer_exif_darkroom_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const lanChannel = MethodChannel('test/v125_b2_lan');
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const voiceChannel = MethodChannel('couple_photo_prototype/voice_note');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  var guestLockedMock = false;

  Future<void> setGuestLocked(bool locked) async {
    guestLockedMock = locked;
    await GuestShowcaseLockController.instance.restore();
  }

  setUp(() {
    guestLockedMock = false;
    messenger.setMockMethodCallHandler(VaultService.defaultChannel, (
      call,
    ) async {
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
    messenger.setMockMethodCallHandler(voiceChannel, null);
  });

  group(
    'V12.5 Stage B2 - Targeted Delivery, Motion Retry, Voice S5 & Guest Lock',
    () {
      test(
        'S2: targetPeerId never falls back when offline, disambiguates duplicate device names, and never stitches cross-device components',
        () async {
          final queriedPeers = <String>[];
          final queryPayloads = <Map<String, dynamic>>[];
          final peerReplies = <String, Map<String, bool>>{};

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

          late LanRealtimeTransport lan;
          final sealedPlainByCipher = <String, String>{};
          messenger.setMockMethodCallHandler(lanChannel, (call) async {
            if (call.method == 'startLanDiscoveryAndServer') {
              return <String, Object?>{
                'ok': true,
                'host': '192.168.1.40',
                'port': 48730,
              };
            }
            if (call.method == 'partnerProofSession') {
              final peerId = call.arguments['peerId'] as String;
              return 'sess_$peerId';
            }
            if (call.method == 'encryptEnvelope') {
              final opsJson = call.arguments['opsJson'] as String;
              final cipherB64 = base64Encode(utf8.encode(opsJson));
              sealedPlainByCipher[cipherB64] = opsJson;
              return <String, Object?>{
                'keyVersion': 1,
                'nonceB64': base64Encode(List<int>.filled(12, 1)),
                'ciphertextB64': cipherB64,
                'authTagB64': base64Encode(List<int>.filled(16, 2)),
                'aadB64': '',
              };
            }
            if (call.method == 'decryptEnvelope') {
              final env = call.arguments['envelope'] as Map;
              final cipherB64 = env['ciphertextB64'] as String;
              return sealedPlainByCipher[cipherB64] ??
                  utf8.decode(base64Decode(cipherB64));
            }
            if (call.method == 'sendLanFrame') {
              final kind = call.arguments['frameKind'] as String;
              final peerId = call.arguments['peerId'] as String;
              final bytes = call.arguments['payloadBytes'] as Uint8List;
              final outer = Map<String, dynamic>.from(
                jsonDecode(utf8.decode(bytes)) as Map,
              );
              if (kind == 'blob_has_query') {
                queriedPeers.add(peerId);
                final sealed = Map<String, dynamic>.from(outer['sealed'] as Map);
                final plain = utf8.decode(
                  base64Decode(sealed['ciphertextB64'] as String),
                );
                final decoded = Map<String, dynamic>.from(
                  jsonDecode(plain) as Map,
                );
                queryPayloads.add(decoded);
                final queryId = decoded['queryId'] as String;
                final items = (decoded['items'] as List)
                    .cast<Map<Object?, Object?>>();
                final present = <String, Object?>{};
                final peerMap = peerReplies[peerId] ?? const <String, bool>{};
                for (final item in items) {
                  final key = item['key'] as String;
                  final tier = item['tier'] as String;
                  final ok = peerMap[tier] == true;
                  present[key] = ok;
                  present['saved1:$key'] = ok;
                }
                final replyPlain = jsonEncode(<String, Object?>{
                  'kind': 'blob_has_reply',
                  'spaceId': decoded['spaceId'],
                  'recipient': 'dev_alice',
                  'session': 'sess_$peerId',
                  'queryId': queryId,
                  'digest': SyncCryptoHelper.sha256Hex(jsonEncode(items)),
                  'present': present,
                });
                final replySealed = <String, Object?>{
                  'algorithm': 'AES-256-GCM',
                  'keyVersion': 1,
                  'senderMemberId': 'bob',
                  'senderDeviceId': peerId,
                  'envelopeId': 'proof_reply_${queriedPeers.length}',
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
            return <String, Object?>{
              'ok': true,
              'serverRunning': true,
              'peers': [],
            };
          });

          final library = AlbumLibraryStore(useDetailedStorage: false);
          final interactions = MemoryInteractionStore(
            useDetailedStorage: false,
          );
          await library.load();
          await interactions.load();
          final livePhoto = PhotoItem(
            id: 'p_live_s2',
            assetPath: '/user_photos/live_s2.jpg',
            aspectHint: 'portrait',
            dateLabel: '2026.12.20',
            timeLabel: '16:00',
            caption: '海边实况',
            sha256: 'a' * 64,
            mediaType: 'motion_photo',
            motionVideoPath: '/user_photos/live_s2.motion.mp4',
            motionDurationMs: 2400,
          );
          final album = library.createAlbum(
            title: '海边实况',
            initialPhotos: <PhotoItem>[livePhoto],
          );

          final store = CoupleSpaceStore(
            initialMemberId: 'alice',
            initialDeviceId: 'dev_alice',
            enableDiskPersistence: false,
          );
          await store.load();
          final invite = await store.createWaxPairingInvite(
            customSpaceId: 'space_s2',
          );
          final partnerStore = CoupleSpaceStore(
            initialMemberId: 'bob',
            initialDeviceId: 'dev_bob_b',
            enableDiskPersistence: false,
          );
          await partnerStore.load();
          await partnerStore.acceptWaxPairingInvite(
            invite,
            myDisplayName: 'Bob',
          );
          store.completePairingWithPartner(
            partnerMemberId: partnerStore.myMemberId,
            partnerDisplayName: 'Bob',
            partnerDeviceId: 'dev_bob_b',
            partnerDeviceName: '伴侣手机',
            partnerPublicKeyB64: partnerStore.myPublicKeyB64,
          );
          final now = DateTime.now().millisecondsSinceEpoch;
          // Add second partner device C with identical display name.
          final updatedPartner = store.space.partner!.copyWith(
            devices: <SyncDevice>[
              store.space.partner!.devices.first.copyWith(
                deviceName: '伴侣手机',
                addedAtMs: now,
              ),
              SyncDevice(
                deviceId: 'dev_bob_c',
                memberId: partnerStore.myMemberId,
                deviceName: '伴侣手机',
                formFactor: DeviceFormFactor.phone,
                addedAtMs: now + 10,
                lastSeenAtMs: now + 10,
                isOnline: true,
              ),
            ],
          );
          final snap = Map<String, dynamic>.from(
            store.exportPersistenceSnapshot(),
          );
          final spaceJson = Map<String, dynamic>.from(snap['space'] as Map);
          spaceJson['members'] = <Object?>[
            store.space.me!.toJson(),
            updatedPartner.toJson(),
          ];
          snap['space'] = spaceJson;
          store.importPersistenceSnapshot(snap);

          store.mergeEngine.applyOp(
            SyncOp(
              opId: 'op_album_s2',
              spaceId: store.space.spaceId,
              authorMemberId: store.myMemberId,
              deviceId: store.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now + 1,
                logicalCounter: 1,
                deviceId: store.myDeviceId,
              ),
              type: SyncOpType.albumMetaUpdate,
              entityId: album.albumId,
              payload: <String, Object?>{
                'title': album.title,
                'layer': 'shared',
              },
            ),
          );
          store.mergeEngine.applyOp(
            SyncOp(
              opId: 'op_photo_s2',
              spaceId: store.space.spaceId,
              authorMemberId: store.myMemberId,
              deviceId: store.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now + 2,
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
                'motionBlobHash': 'b' * 64,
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
            partnerStore.dispose();
          });

          lan.handleNativeEvent(<String, Object?>{
            'type': 'lan_peer_connected',
            'peerId': 'dev_bob_b',
          });
          lan.handleNativeEvent(<String, Object?>{
            'type': 'lan_peer_connected',
            'peerId': 'dev_bob_c',
          });
          await pumpEventQueue();

          final labels = resolvePartnerDeviceLabels(store, transport: lan);
          expect(
            labels.map((l) => l.displayLabel).toList(),
            <String>['伴侣手机 (1)', '伴侣手机 (2)'],
          );

          // B has only original; C has only motion.
          peerReplies['dev_bob_b'] = <String, bool>{
            'original': true,
            'motion': false,
          };
          peerReplies['dev_bob_c'] = <String, bool>{
            'original': false,
            'motion': true,
          };

          // Explicit targetPeerId = C queries ONLY C, never B.
          queriedPeers.clear();
          final resC = await bridge.refreshPhotoDelivery(
            <String>[livePhoto.id],
            targetPeerId: 'dev_bob_c',
          );
          expect(resC, isNotNull);
          expect(queriedPeers, <String>['dev_bob_c']);
          final tiersQueried = (queryPayloads.last['items'] as List)
              .map((e) => (e as Map)['tier'])
              .toSet();
          expect(tiersQueried, <String>{'original', 'motion'});

          // Explicit targetPeerId = B queries ONLY B.
          queriedPeers.clear();
          final resB = await bridge.refreshPhotoDelivery(
            <String>[livePhoto.id],
            targetPeerId: 'dev_bob_b',
          );
          expect(resB, isNotNull);
          expect(queriedPeers, <String>['dev_bob_b']);

          // Cross-device stitching MUST NOT mark unionFullySaved == true!
          final summaryPartial = bridge.resolvePhotoDeliverySummary(
            livePhoto.id,
          );
          expect(summaryPartial.unionFullySaved, isFalse);
          expect(summaryPartial.unionHasOriginalPendingMotion, isTrue);

          // Take B offline while C remains online: targeting B MUST return null and NEVER fall back to C!
          lan.handleNativeEvent(<String, Object?>{
            'type': 'lan_peer_disconnected',
            'peerId': 'dev_bob_b',
          });
          await pumpEventQueue();
          queriedPeers.clear();
          final offlineB = await bridge.refreshPhotoDelivery(
            <String>[livePhoto.id],
            targetPeerId: 'dev_bob_b',
          );
          expect(offlineB, isNull);
          expect(queriedPeers, isEmpty);

          // Reconnect B with both original + motion -> now unionFullySaved == true and union counts 1.
          lan.handleNativeEvent(<String, Object?>{
            'type': 'lan_peer_connected',
            'peerId': 'dev_bob_b',
          });
          await pumpEventQueue();
          peerReplies['dev_bob_b'] = <String, bool>{
            'original': true,
            'motion': true,
          };
          final fullB = await bridge.refreshPhotoDelivery(
            <String>[livePhoto.id],
            targetPeerId: 'dev_bob_b',
          );
          expect(fullB?[livePhoto.id]?.fullySaved, isTrue);
          final summaryFull = bridge.resolvePhotoDeliverySummary(livePhoto.id);
          expect(summaryFull.unionFullySaved, isTrue);
        },
      );

      test(
        'S1: receiver retrySyncedMotionForPhoto enforces metadataOnly policy and attaches motion after allowing download',
        () async {
          var motionDownloads = 0;
          var originalChecked = false;
          final scratch = await Directory.systemTemp.createTemp('motion_b2_');
          addTearDown(() => scratch.delete(recursive: true));
          final dir = await Directory('${scratch.path}/motion').create();
          var resolvedPath = '';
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
            if (call.method == 'resolveSyncBlobPath') {
              originalChecked = call.arguments['tier'] == 'original';
              return {'exists': true, 'path': '/user_photos/original.jpg'};
            }
            if (call.method == 'resolveSyncedMotion') {
              if (resolvedPath.isEmpty) return <String, Object?>{};
              return <String, Object?>{
                'motionVideoPath': resolvedPath,
                'motionDurationMs': 2100,
              };
            }
            if (call.method == 'commitSyncedMotion') {
              resolvedPath = '${dir.path}/${'d' * 64}.motion.mp4'.replaceAll('\\', '/');
              await File(resolvedPath).writeAsBytes([1, 2, 3]);
              return <String, Object?>{
                'motionVideoPath': resolvedPath,
                'motionDurationMs': 2100,
              };
            }
            return null;
          });

          late LanRealtimeTransport lan;
          messenger.setMockMethodCallHandler(lanChannel, (call) async {
            if (call.method == 'startLanDiscoveryAndServer') {
              return <String, Object?>{
                'ok': true,
                'host': '192.168.1.41',
                'port': 48731,
              };
            }
            if (call.method == 'partnerProofSession') {
              return 'sess_s1_sender';
            }
            if (call.method == 'encryptEnvelope') {
              final opsJson = call.arguments['opsJson'] as String;
              return <String, Object?>{
                'keyVersion': 1,
                'nonceB64': base64Encode(List<int>.filled(12, 5)),
                'ciphertextB64': base64Encode(utf8.encode(opsJson)),
                'authTagB64': base64Encode(List<int>.filled(16, 6)),
                'aadB64': '',
              };
            }
            if (call.method == 'decryptEnvelope') {
              final env = call.arguments['envelope'] as Map;
              return utf8.decode(base64Decode(env['ciphertextB64'] as String));
            }
            if (call.method == 'sendLanFrame') {
              final kind = call.arguments['frameKind'] as String;
              final bytes = call.arguments['payloadBytes'] as Uint8List;
              if (kind == 'blob_get') {
                final commit = lan.authorizeStagedCommit?.call(
                  'space_s1',
                  'e' * 64,
                  SyncBlobTier.motion,
                );
                if (!originalChecked || commit?.photoHash != 'd' * 64) {
                  return {'ok': false};
                }
                motionDownloads++;
                final fakeCipher = Uint8List.fromList(List<int>.filled(48, 7));
                return <String, Object?>{
                  'ok': true,
                  'encryptedBytes': fakeCipher,
                  'bytesSent': bytes.length,
                };
              }
              return <String, Object?>{'ok': true, 'bytesSent': bytes.length};
            }
            return <String, Object?>{
              'ok': true,
              'serverRunning': true,
              'peers': [],
            };
          });

          final library = AlbumLibraryStore(useDetailedStorage: false);
          final interactions = MemoryInteractionStore(
            useDetailedStorage: false,
          );
          await library.load();
          await interactions.load();
          final photoHash = 'd' * 64;
          final motionHash = 'e' * 64;
          final syncedLive = PhotoItem(
            id: 'p_recv_live_s1',
            assetPath: 'sync://blob/$photoHash',
            aspectHint: 'portrait',
            dateLabel: '2026.12.20',
            timeLabel: '16:10',
            caption: '实况接收照',
            sha256: photoHash,
            mediaType: 'motion_photo',
          );
          final album = library.createAlbum(
            title: '实况接收',
            initialPhotos: <PhotoItem>[syncedLive],
          );

          final store = CoupleSpaceStore(
            initialMemberId: 'bob',
            initialDeviceId: 'dev_bob',
            enableDiskPersistence: false,
          );
          await store.load();
          final invite = await store.createWaxPairingInvite(
            customSpaceId: 'space_s1',
          );
          final sender = CoupleSpaceStore(
            initialMemberId: 'alice',
            initialDeviceId: 'dev_sender',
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
              opId: 'op_s1_album',
              spaceId: store.space.spaceId,
              authorMemberId: sender.myMemberId,
              deviceId: sender.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now,
                logicalCounter: 1,
                deviceId: sender.myDeviceId,
              ),
              type: SyncOpType.albumMetaUpdate,
              entityId: album.albumId,
              payload: <String, Object?>{
                'title': album.title,
                'layer': 'shared',
              },
            ),
          );
          store.mergeEngine.applyOp(
            SyncOp(
              opId: 'op_s1_photo',
              spaceId: store.space.spaceId,
              authorMemberId: sender.myMemberId,
              deviceId: sender.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now + 1,
                logicalCounter: 1,
                deviceId: sender.myDeviceId,
              ),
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

          lan = LanRealtimeTransport(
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
          lan.handleNativeEvent(<String, Object?>{
            'type': 'lan_peer_connected',
            'peerId': 'dev_sender',
          });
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

          // 1) metadataOnly MUST block download and perform 0 transfers.
          store.setBandwidthPolicy(SyncBandwidthPolicy.metadataOnly);
          final blocked = await bridge.retrySyncedMotionForPhoto(syncedLive.id);
          expect(blocked.status, SyncedMotionRetryStatus.blockedByPolicy);
          expect(motionDownloads, 0);

          // 2) Switch to wifiFullMirror -> receiver actively fetches & mounts motion video!
          store.setBandwidthPolicy(SyncBandwidthPolicy.wifiFullMirror);
          final retried = await bridge.retrySyncedMotionForPhoto(syncedLive.id);
          expect(retried.status, SyncedMotionRetryStatus.attached);
          expect(motionDownloads, 1);
          expect(
            lan.authorizeStagedCommit!(
              store.space.spaceId,
              motionHash,
              SyncBlobTier.motion,
            ),
            isNull,
          );
          final updatedPhoto = library
              .albumById(album.albumId)!
              .photos
              .firstWhere((p) => p.id == syncedLive.id);
          expect(updatedPhoto.hasLocalMotionVideo, isTrue);
        },
      );

      test(
        'S5: standalone voice note persists pending upload across restart, plays after receiver restart, and stays excluded from saved1',
        () async {
          const voiceFile = 'vn_s5test01.m4a';
          final voiceDisk = <String, Uint8List>{
            voiceFile: Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6, 7, 8]),
          };
          final playedFiles = <String>[];
          final storedFiles = <String, String>{};

          messenger.setMockMethodCallHandler(storageChannel, (call) async {
            final args = call.arguments as Map<Object?, Object?>?;
            final file = args?['fileName'] as String? ?? '';
            if (call.method == 'read') return storedFiles[file];
            if (call.method == 'write') {
              storedFiles[file] = args?['content'] as String? ?? '';
              return true;
            }
            return true;
          });
          messenger.setMockMethodCallHandler(voiceChannel, (call) async {
            if (call.method == 'readVoiceFileBytes') {
              final name = call.arguments['fileName'] as String;
              return voiceDisk[name];
            }
            if (call.method == 'writeVoiceFileBytes') {
              final name = call.arguments['fileName'] as String;
              final bytes = call.arguments['bytes'] as Uint8List;
              voiceDisk[name] = Uint8List.fromList(bytes);
              return true;
            }
            if (call.method == 'startPlayback' || call.method == 'play') {
              final name =
                  (call.arguments['fileName'] ??
                          call.arguments['voiceFileName'])
                      as String;
              if (!voiceDisk.containsKey(name)) return false;
              playedFiles.add(name);
              return true;
            }
            return true;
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

          final libraryA = AlbumLibraryStore(useDetailedStorage: false);
          final interactionsA = MemoryInteractionStore(
            useDetailedStorage: false,
          );
          await libraryA.load();
          await interactionsA.load();
          final photoA = PhotoItem(
            id: 'p_voice_s5',
            assetPath: '/user_photos/voice_s5.jpg',
            aspectHint: 'portrait',
            dateLabel: '2026.12.20',
            timeLabel: '16:20',
            caption: '留声测试照',
            sha256: 'f' * 64,
          );
          final albumA = libraryA.createAlbum(
            title: '留声相册',
            initialPhotos: <PhotoItem>[photoA],
          );

          final storeA = CoupleSpaceStore(
            initialMemberId: 'alice',
            initialDeviceId: 'dev_alice_v',
            enableDiskPersistence: false,
          );
          await storeA.load();
          final invite = await storeA.createWaxPairingInvite(
            customSpaceId: 'space_s5',
          );
          final storeB = CoupleSpaceStore(
            initialMemberId: 'bob',
            initialDeviceId: 'dev_bob_v',
            enableDiskPersistence: false,
          );
          await storeB.load();
          await storeB.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
          storeA.completePairingWithPartner(
            partnerMemberId: storeB.myMemberId,
            partnerDisplayName: 'Bob',
            partnerDeviceId: storeB.myDeviceId,
            partnerPublicKeyB64: storeB.myPublicKeyB64,
          );
          final now = DateTime.now().millisecondsSinceEpoch;
          storeA.mergeEngine.applyOp(
            SyncOp(
              opId: 'op_s5_album',
              spaceId: storeA.space.spaceId,
              authorMemberId: storeA.myMemberId,
              deviceId: storeA.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now,
                logicalCounter: 1,
                deviceId: storeA.myDeviceId,
              ),
              type: SyncOpType.albumMetaUpdate,
              entityId: albumA.albumId,
              payload: <String, Object?>{
                'title': albumA.title,
                'layer': 'shared',
              },
            ),
          );
          storeA.mergeEngine.applyOp(
            SyncOp(
              opId: 'op_s5_photo',
              spaceId: storeA.space.spaceId,
              authorMemberId: storeA.myMemberId,
              deviceId: storeA.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now + 1,
                logicalCounter: 1,
                deviceId: storeA.myDeviceId,
              ),
              type: SyncOpType.photoUpsert,
              entityId: photoA.id,
              payload: <String, Object?>{
                'photoId': photoA.id,
                'albumId': albumA.albumId,
                'sha256': photoA.sha256,
              },
            ),
          );

          final bridgeA = CoupleLibraryBridge(
            libraryStore: libraryA,
            interactionStore: interactionsA,
            coupleSpaceStore: storeA,
          );
          addTearDown(() {
            bridgeA.dispose();
            libraryA.dispose();
            interactionsA.dispose();
            storeA.dispose();
            storeB.dispose();
          });

          // 1) Attach voice note offline -> pending upload persisted in snapshot.
          final note = VoiceNoteAttachment(
            voiceFileName: voiceFile,
            durationMs: 3200,
            recordedAtMs: now + 2,
            waveformBars: const <double>[0.2, 0.5, 0.8],
          );
          await bridgeA.attachVoiceNoteAndSync(
            photoId: photoA.id,
            voiceNote: note,
            albumId: albumA.albumId,
          );
          expect(bridgeA.isVoiceUploadPending(voiceFile), isTrue);
          final snapshotA = storeA.exportPersistenceSnapshot();
          final bridgeState = Map<String, dynamic>.from(
            snapshotA['bridgeState'] as Map,
          );
          expect(
            (bridgeState['pendingVoiceUploadFileNames'] as List),
            contains(voiceFile),
          );

          // 2) Cold restart sender store + bridge -> still pending.
          final restartedA = CoupleSpaceStore(
            initialMemberId: 'alice',
            initialDeviceId: 'dev_alice_v',
            enableDiskPersistence: false,
          );
          restartedA.importPersistenceSnapshot(snapshotA);
          final restartedBridgeA = CoupleLibraryBridge(
            libraryStore: libraryA,
            interactionStore: interactionsA,
            coupleSpaceStore: restartedA,
          );
          addTearDown(() {
            restartedBridgeA.dispose();
            restartedA.dispose();
          });
          expect(restartedBridgeA.isVoiceUploadPending(voiceFile), isTrue);

          // 3) Verify voiceNote is NEVER accepted into saved1 proof protocol.
          final lan = LanRealtimeTransport(
            channel: lanChannel,
            listenNativeEventChannel: false,
            autoConnectDiscoveredPeers: false,
          );
          var sentSaved1Reply = <String, dynamic>{};
          messenger.setMockMethodCallHandler(lanChannel, (call) async {
            if (call.method == 'startLanDiscoveryAndServer') {
              return <String, Object?>{
                'ok': true,
                'host': '192.168.1.42',
                'port': 48732,
              };
            }
            if (call.method == 'sealLanControlFrame') {
              return <String, Object?>{
                'ok': true,
                'payloadBytes': call.arguments['payloadBytes'],
              };
            }
            if (call.method == 'sendLanFrame') {
              final bytes = call.arguments['payloadBytes'] as Uint8List;
              final decoded = Map<String, dynamic>.from(
                jsonDecode(utf8.decode(bytes)) as Map,
              );
              if (call.arguments['frameKind'] == 'blob_has_reply') {
                sentSaved1Reply = decoded;
              }
              return <String, Object?>{'ok': true, 'bytesSent': bytes.length};
            }
            return <String, Object?>{
              'ok': true,
              'serverRunning': true,
              'peers': [],
            };
          });
          await restartedA.connectTransport(
            lan,
            configOverride: SyncTransportConfig(
              spaceId: restartedA.space.spaceId,
              memberId: restartedA.myMemberId,
              deviceId: restartedA.myDeviceId,
            ),
          );
          lan.handleNativeEvent(<String, Object?>{
            'type': 'lan_peer_connected',
            'peerId': storeB.myDeviceId,
          });
          await pumpEventQueue();

          lan.handleNativeEvent(<String, Object?>{
            'type': 'lan_frame',
            'peerId': storeB.myDeviceId,
            'payloadBytes': Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'protocolVersion': 1,
                  'frameKind': 'blob_has_query',
                  'spaceId': restartedA.space.spaceId,
                  'requestId': 'req_voice_saved1_guard',
                  'items': <Object?>[
                    <String, Object?>{
                      'key': 'k_voice',
                      'blobHash': CoupleSpaceStore.canonicalChunkBlobHash(
                        voiceFile,
                      ),
                      'tier': SyncBlobTier.voiceNote.nativeWireTier,
                      'photoId': photoA.id,
                    },
                  ],
                }),
              ),
            ),
          });
          await pumpEventQueue(times: 20);
          final resultsMap =
              (sentSaved1Reply['results'] as Map?) ?? const <Object?, Object?>{};
          expect(resultsMap['saved1:k_voice'], isNot(isTrue));

          // 4) Receiver persistence + cold restart playback verification.
          interactionsA.setVoiceNote(photoA.id, note);
          await interactionsA.flush();
          final restartedInteractionsB = MemoryInteractionStore(
            useDetailedStorage: false,
          );
          await restartedInteractionsB.load();
          addTearDown(restartedInteractionsB.dispose);
          final restoredNote = restartedInteractionsB.voiceNoteFor(photoA.id);
          expect(restoredNote?.voiceFileName, voiceFile);
          expect(restoredNote?.durationMs, 3200);
          final started = await VoiceNoteService.instance.play(
            restoredNote!,
            targetKey: 'photo_${photoA.id}',
          );
          expect(started, isTrue);
          expect(playedFiles, contains(voiceFile));
          await VoiceNoteService.instance.stopPlayback();
        },
      );

      testWidgets(
        'F2 & G2: guest lock immediately masks sync section & EXIF sheet, blocks stale callbacks, and large receipt list builds lazily',
        (tester) async {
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

          final library = AlbumLibraryStore(useDetailedStorage: false);
          final interactions = MemoryInteractionStore(
            useDetailedStorage: false,
          );
          await library.load();
          await interactions.load();
          final photo = PhotoItem(
            id: 'p_f2_1',
            assetPath: '/user_photos/f2_1.jpg',
            aspectHint: 'portrait',
            dateLabel: '2026.12.20',
            timeLabel: '17:00',
            caption: '访客测试照',
            sha256: '1' * 64,
          );
          final album = library.createAlbum(
            title: '大列表私密旅程',
            initialPhotos: <PhotoItem>[photo],
          );

          final store = CoupleSpaceStore(
            initialMemberId: 'alice',
            initialDeviceId: 'dev_alice_f2',
            enableDiskPersistence: false,
          );
          await store.load();
          final invite = await store.createWaxPairingInvite(
            customSpaceId: 'space_f2',
          );
          final partner = CoupleSpaceStore(
            initialMemberId: 'bob',
            initialDeviceId: 'dev_bob_f2',
            enableDiskPersistence: false,
          );
          await partner.load();
          await partner.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
          store.completePairingWithPartner(
            partnerMemberId: partner.myMemberId,
            partnerDisplayName: 'Bob',
            partnerDeviceId: partner.myDeviceId,
            partnerPublicKeyB64: partner.myPublicKeyB64,
          );
          final now = DateTime.now().millisecondsSinceEpoch;
          store.mergeEngine.applyOp(
            SyncOp(
              opId: 'op_f2_album',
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
              payload: <String, Object?>{
                'title': album.title,
                'layer': 'shared',
              },
            ),
          );
          store.mergeEngine.applyOp(
            SyncOp(
              opId: 'op_f2_photo',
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
          addTearDown(() {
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
                      V124LiveSyncSection(
                        store: store,
                        bridge: bridge,
                        theme: theme,
                      ),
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

          expect(
            find.byKey(const Key('v124_live_sync_receipt_panel')),
            findsOneWidget,
          );
          expect(
            find.textContaining('仅核对原图和所需实况视频，不含独立留声'),
            findsWidgets,
          );
          expect(
            find.byKey(const Key('viewer_exif_sync_delivery_card')),
            findsOneWidget,
          );

          // Engage guest showcase lock -> immediately masks both sync section and EXIF card!
          await setGuestLocked(true);
          await tester.pump();
          expect(
            find.byKey(const Key('v124_live_sync_receipt_panel')),
            findsNothing,
          );
          expect(find.text('大列表私密旅程'), findsNothing);
          expect(
            find.byKey(const Key('viewer_exif_sync_delivery_card')),
            findsNothing,
          );

          // Unlock -> restores immediately from current authorized state.
          await setGuestLocked(false);
          await tester.pump();
          expect(
            find.byKey(const Key('v124_live_sync_receipt_panel')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('viewer_exif_sync_delivery_card')),
            findsOneWidget,
          );

          // Large list laziness: expanding a 500-photo album renders via ListView.builder instead of mounting all 500 rows.
          final hugePhotos = List<V124SyncPhotoView>.generate(
            500,
            (i) => V124SyncPhotoView(
              photoId: 'lazy_photo_$i',
              displayName: '懒加载照片 #$i',
              statusSummary: '等待对方下载或待查询回执',
              components: const <V124SyncComponentView>[],
            ),
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: V124SyncReceiptPanel(
                    theme: theme,
                    initiallyExpandedAlbumIds: const <String>{'huge_album'},
                    receipt: V124SyncReceiptViewData(
                      state: V124SyncBatchState.sentWaitingAck,
                      connectionLine: '已连接同一局域网',
                      nextStepHint: '测试大列表',
                      batchSummaryLine: '对方已保存 0/500 张',
                      totalPhotoCount: 500,
                      albums: <V124SyncAlbumGroupView>[
                        V124SyncAlbumGroupView(
                          albumId: 'huge_album',
                          albumTitle: '500 张大相册',
                          confirmedPhotoCount: 0,
                          totalPhotoCount: 500,
                          photos: hugePhotos,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(find.text('懒加载照片 #0'), findsOneWidget);
          expect(find.text('懒加载照片 #499'), findsNothing);
        },
      );
    },
  );
}
