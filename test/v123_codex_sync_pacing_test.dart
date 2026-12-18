import 'dart:typed_data';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/utils/scroll_aware_io_scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'v12_2_stage1_r4_control_frame_e2ee_test.dart' show controlChannel;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'upload yields between chunks while scrolling and resumes at idle',
    (tester) async {
      const channel = MethodChannel('test/v123_sync_pacing');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final parts = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (const {
          'partnerProofSession',
          'encryptEnvelope',
          'decryptEnvelope',
        }.contains(call.method)) {
          return controlChannel(call);
        }
        final args = call.arguments as Map?;
        switch (call.method) {
          case 'getLocalLanAddress':
          case 'startLanDiscoveryAndServer':
            return {
              'ok': true,
              'host': '192.168.1.10',
              'port': 48813,
              'serverRunning': true,
            };
          case 'listDiscoveredPeers':
            return {
              'running': true,
              'connectedPeers': ['peer'],
            };
          case 'sendLanFrame':
            if (args?['frameKind'] == 'blob_chunk_part') {
              parts.add(args!['partIndex'] as int);
            }
            return {'ok': true};
          case 'stopLanService':
            return {'ok': true};
          default:
            return null;
        }
      });
      final lan = LanRealtimeTransport(
        channel: channel,
        listenNativeEventChannel: true,
        eventStreamOverride: const Stream.empty(),
        autoConnectDiscoveredPeers: false,
        blobDownloadTimeout: const Duration(milliseconds: 20),
        maxSingleFrameBlobBytes: 1024,
        blobChunkRawBytes: 300,
        maxChunkedBlobBytes: 4096,
        blobChunkPacingDelay: const Duration(milliseconds: 100),
        blobChunkPacingIntervalParts: 4,
      );
      addTearDown(() async {
        ScrollAwareIoScheduler.instance.resetForTesting();
        await lan.dispose();
        messenger.setMockMethodCallHandler(channel, null);
      });
      await lan.connect(
        const SyncTransportConfig(
          spaceId: 'space',
          memberId: 'member',
          deviceId: 'device',
          bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
          onWifi: true,
        ),
      );
      final bytes = Uint8List(1234);
      final release = ScrollAwareIoScheduler.instance.beginBusyInteraction();
      final future = lan.uploadBlob(
        blobHash: SyncCryptoHelper.sha256BytesHex(bytes),
        tier: SyncBlobTier.original,
        encryptedBytes: bytes,
      );
      await tester.pump();
      expect(parts, [0]);
      await tester.pump(const Duration(milliseconds: 100));
      expect(parts, [0, 1]);
      release();
      await tester.pump(const Duration(milliseconds: 100));
      expect(parts, [0, 1, 2, 3]);
      await tester.pump(const Duration(milliseconds: 100));
      expect((await future).ok, isTrue);
      expect(parts, [0, 1, 2, 3, 4]);

      final small = Uint8List(128);
      final endScroll = ScrollAwareIoScheduler.instance.beginBusyInteraction();
      var complete = false;
      final single = lan
          .uploadBlob(
            blobHash: SyncCryptoHelper.sha256BytesHex(small),
            tier: SyncBlobTier.thumbnail,
            encryptedBytes: small,
          )
          .then((result) {
            complete = true;
            return result;
          });
      await tester.pump();
      expect(complete, isFalse);
      await tester.pump(const Duration(milliseconds: 100));
      expect((await single).ok, isTrue);
      endScroll();
    },
  );
}
