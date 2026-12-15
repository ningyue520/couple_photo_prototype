import 'dart:async';
import 'dart:io';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'v12_2_stage1_r4_control_frame_e2ee_test.dart' show controlChannel;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final tier in [SyncBlobTier.original, SyncBlobTier.motion]) {
  test(
    'C02 ${tier.name} restart resumes only parts 10 to 16 with identical SHA256',
    () async {
      final dir = await Directory.systemTemp.createTemp('s2');
      addTearDown(() => dir.delete(recursive: true));
      final partial = File('${dir.path}/cipher.part');
      final saved = Completer<void>();
      const chA = MethodChannel('test/r1_p1_03_chunk_a');
      const chB = MethodChannel('test/r1_p1_03_chunk_b');
      late LanRealtimeTransport lanA;
      late LanRealtimeTransport lanB;
      var legacy = false;
      var session = 1;
      final sentPartIndices = <int>[];
      var interruptAfterNine = true;

      Future<Object?> handleMock(
        MethodCall call, {
        required LanRealtimeTransport Function() peerGetter,
        required String localPeerId,
        required String remotePeerId,
        bool dropBlobGet = false,
      }) async {
        final args = call.arguments is Map
            ? Map<String, Object?>.from(call.arguments as Map)
            : const <String, Object?>{};
        if (const {'partnerProofSession', 'encryptEnvelope', 'decryptEnvelope'}.contains(call.method)) {
          return controlChannel(call, session: 'authenticated_$session');
        }
        switch (call.method) {
          case 'querySyncStagingContiguousBytes':
            return {
              'bytes': partial.existsSync() ? partial.lengthSync() : 0,
              if (args['finish'] == true) 'data': partial.readAsBytesSync(),
            };
          case 'appendSyncStagingChunk':
            partial.writeAsBytesSync(
              args['data'] as Uint8List,
              mode: FileMode.append,
              flush: true,
            );
            if (args['partIndex'] == 8) saved.complete();
            return {'bytes': partial.lengthSync()};
          case 'getLocalLanAddress':
            return <String, Object?>{
              'host': '192.168.43.10',
              'port': 48813,
              'serverRunning': true,
            };
          case 'startLanDiscoveryAndServer':
            return <String, Object?>{
              'ok': true,
              'host': '192.168.43.10',
              'port': 48813,
            };
          case 'listDiscoveredPeers':
            return <String, Object?>{
              'running': true,
              'connectedPeers': <String>[remotePeerId],
            };
          case 'sendLanFrame':
            final fk = (args['frameKind'] as String?) ?? '';
            if (fk == 'blob_chunk_part') {
              final index = args['partIndex']! as int;
              if (interruptAfterNine && index == 9) {
                return <String, Object?>{
                  'ok': false,
                  'errorCode': 'disconnected',
                };
              }
              sentPartIndices.add(index);
            }
            if (legacy && fk == 'blob_resume_query') return {'ok': false};
            final payload = args['payloadBytes'] as Uint8List;
            if (!(dropBlobGet && fk == 'blob_get')) {
              Future<void>.microtask(() {
                peerGetter().handleNativeEvent(<String, Object?>{
                  'type': 'lan_frame',
                  'peerId': localPeerId,
                  'payloadBytes': payload,
                });
              });
            }
            return <String, Object?>{'ok': true, 'bytesSent': payload.length};
          case 'stopLanService':
            return <String, Object?>{'ok': true};
          default:
            return null;
        }
      }

      const dropGetOnA = false;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        chA,
        (call) => handleMock(
          call,
          peerGetter: () => lanB,
          localPeerId: 'dev_phone_a',
          remotePeerId: 'dev_pad_b',
          dropBlobGet: dropGetOnA,
        ),
      );
      messenger.setMockMethodCallHandler(
        chB,
        (call) => handleMock(
          call,
          peerGetter: () => lanA,
          localPeerId: 'dev_pad_b',
          remotePeerId: 'dev_phone_a',
        ),
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(chA, null);
        messenger.setMockMethodCallHandler(chB, null);
      });

      final streamA = StreamController<Object?>.broadcast();
      final streamB = StreamController<Object?>.broadcast();
      addTearDown(streamA.close);
      addTearDown(streamB.close);

      lanA = LanRealtimeTransport(
        channel: chA,
        eventStreamOverride: streamA.stream,
        listenNativeEventChannel: true,
        autoConnectDiscoveredPeers: false,
        blobDownloadTimeout: const Duration(milliseconds: 60),
        persistentResume: true,
        maxSingleFrameBlobBytes: 2097152,
        blobChunkRawBytes: 1572864,
      );
      lanB = LanRealtimeTransport(
        channel: chB,
        eventStreamOverride: streamB.stream,
        listenNativeEventChannel: true,
        autoConnectDiscoveredPeers: false,
        blobDownloadTimeout: const Duration(milliseconds: 60),
        persistentResume: true,
        maxSingleFrameBlobBytes: 2097152,
        blobChunkRawBytes: 1572864,
      );
      addTearDown(lanA.dispose);
      addTearDown(lanB.dispose);

      await lanA.connect(
        const SyncTransportConfig(
          spaceId: 'spc_r1_chunk',
          memberId: 'mem_a',
          deviceId: 'dev_phone_a',
          bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
          onWifi: true,
        ),
      );

      await lanB.connect(
        const SyncTransportConfig(
          spaceId: 'spc_r1_chunk',
          memberId: 'mem_b',
          deviceId: 'dev_pad_b',
          bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
          onWifi: true,
        ),
      );
      final bytes = Uint8List(24 * 1024 * 1024);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = i % 251;
      }
      final hash = SyncCryptoHelper.sha256BytesHex(bytes);
      Future<SyncBlobTransferResult> send() => lanA.uploadBlob(
        blobHash: hash,
        tier: tier,
        encryptedBytes: bytes,
      );
      expect((await send()).ok, isFalse);
      await saved.future.timeout(const Duration(seconds: 8));
      expect(sentPartIndices, List.generate(9, (i) => i));
      await lanB.dispose();
      session++;
      lanB = LanRealtimeTransport(
        channel: chB,
        persistentResume: true,
        listenNativeEventChannel: true,
        eventStreamOverride: streamB.stream,
        autoConnectDiscoveredPeers: false,
      );
      addTearDown(lanB.dispose);
      await lanB.connect(
        const SyncTransportConfig(
          spaceId: 'spc_r1_chunk',
          memberId: 'mem_b',
          deviceId: 'dev_pad_b',
          bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
          onWifi: true,
        ),
      );
      sentPartIndices.clear();
      interruptAfterNine = false;
      final received = lanB.inboundBlobs.first;
      expect((await send()).ok, isTrue);
      final packet = await received.timeout(const Duration(seconds: 8));
      expect(sentPartIndices, [9, 10, 11, 12, 13, 14, 15]);
      expect(SyncCryptoHelper.sha256BytesHex(packet.encryptedBytes), hash);
      stdout.writeln(
        '${tier.name} 24 MiB restart, remaining indices $sentPartIndices SHA256=$hash',
      );
      expect(packet.tier,tier);
      if (tier == SyncBlobTier.motion) {
        partial.deleteSync();
        sentPartIndices.clear();
        final short = Uint8List(64000);
        final next = lanB.inboundBlobs.first;
        expect((await lanA.uploadBlob(
          blobHash:SyncCryptoHelper.sha256BytesHex(short),
          tier:tier,encryptedBytes:short)).ok,isTrue);
        expect((await next.timeout(const Duration(seconds:8))).encryptedBytes,short);
        expect(sentPartIndices,[0]);
        return;
      }
      legacy = true;
      sentPartIndices.clear();
      await lanB.dispose();
      session++;
      lanB = LanRealtimeTransport(
        channel: chB,
        listenNativeEventChannel: true,
        eventStreamOverride: streamB.stream,
        autoConnectDiscoveredPeers: false,
      );
      addTearDown(lanB.dispose);
      await lanB.connect(
        const SyncTransportConfig(
          spaceId: 'spc_r1_chunk',
          memberId: 'mem_b',
          deviceId: 'dev_pad_b',
          bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
          onWifi: true,
        ),
      );
      final oldReceived = lanB.inboundBlobs.first;
      final oldBytes = Uint8List(3 * 1024 * 1024);
      final oldHash = SyncCryptoHelper.sha256BytesHex(oldBytes);
      expect(
        (await lanA.uploadBlob(
          blobHash: oldHash,
          tier: SyncBlobTier.original,
          encryptedBytes: oldBytes,
        )).ok,
        isTrue,
      );
      expect(sentPartIndices, [0, 1]);
      expect(
        SyncCryptoHelper.sha256BytesHex((await oldReceived).encryptedBytes),
        oldHash,
      );
    },
  );
}
}
