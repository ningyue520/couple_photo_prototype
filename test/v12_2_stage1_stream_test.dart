import 'dart:convert';

import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'v12_2_stage1_r4_control_frame_e2ee_test.dart' show controlChannel;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final tier in [SyncBlobTier.original, SyncBlobTier.motion]) {
    test(
      'N12 ${tier.name} finishes by descriptor without byte delivery',
      () async {
        const channel = MethodChannel('test/n12');
        const space = 'space_12';
        const peer = 'peer_12';
        final hash = 'a' * 64;
        final cipher = 'b' * 64;
        final lan = LanRealtimeTransport(
          channel: channel,
          persistentResume: true,
          listenNativeEventChannel: true,
          eventStreamOverride: const Stream.empty(),
          autoConnectDiscoveredPeers: false,
          blobDownloadTimeout: const Duration(seconds: 1),
        );
        var commits = 0;
        final received = <InboundLanBlobPacket>[];
        final sub = lan.inboundBlobs.listen(received.add);
        addTearDown(lan.dispose);
        addTearDown(sub.cancel);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          final args = call.arguments as Map?;
          if (const {'partnerProofSession', 'encryptEnvelope', 'decryptEnvelope'}.contains(call.method)) {
            return controlChannel(call);
          }
          switch (call.method) {
            case 'getLocalLanAddress':
            case 'startLanDiscoveryAndServer':
              return {
                'ok': true,
                'host': '192.168.1.12',
                'port': 48813,
                'serverRunning': true,
              };
            case 'listDiscoveredPeers':
              return {
                'running': true,
                'connectedPeers': [peer],
              };
            case 'sendLanFrame':
              if (args?['frameKind'] == 'blob_get') {
                lan.handleNativeEvent({
                  'type': 'lan_frame',
                  'peerId': peer,
                  'payloadBytes': Uint8List.fromList(
                    utf8.encode(
                      jsonEncode({
                        'frameKind': 'blob_chunk_end',
                        'spaceId': space,
                        'transferId': 'bt_test',
                        'blobHash': hash,
                        'cipherSha256': cipher,
                        'tier': tier.storageValue,
                        'totalBytes': 33554432,
                        'chunkBytes': 1048576,
                        'totalParts': 32,
                      }),
                    ),
                  ),
                });
              }
              return {'ok': true};
            case 'commitAndDecryptStagedBlob':
              expect(args!['peerId'], peer);
              expect(args['keyVersion'], 2);
              expect(
                args['stagingId'],
                endsWith('_${hash}_${tier.storageValue}'),
              );
              expect(args.values.whereType<Uint8List>(), isEmpty);
              commits++;
              return {'bytes': 33554432, 'path': '/private/cache'};
            case 'querySyncStagingContiguousBytes':
              fail('legacy full ciphertext requested');
            default:
              return null;
          }
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        lan.authorizeStagedCommit = (space, hash, tier) => (
          keyVersion: 2,
          photoHash: tier == SyncBlobTier.motion ? 'c' * 64 : null,
        );
        await lan.connect(
          const SyncTransportConfig(
            spaceId: space,
            memberId: 'member_12',
            deviceId: 'local_12',
          ),
        );
        final result = await lan.downloadBlob(blobHash: hash, tier: tier);
        expect(result.localPath, '/private/cache', reason: result.errorCode);
        expect(result.encryptedBytes, isNull);
        expect(commits, 1);
        expect(received, isEmpty);
      },
    );
  }
}
