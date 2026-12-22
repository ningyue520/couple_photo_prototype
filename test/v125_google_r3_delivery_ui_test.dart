import 'dart:async';
import 'dart:convert';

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
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

typedef _UiProofOverride = FutureOr<void> Function({
  required String peerId,
  required List<Map<Object?, Object?>> items,
  required void Function(Map<String, Object?> present) sendReply,
});

class _R3UiHarness {
  _R3UiHarness({
    required this.messenger,
    required this.syncChannel,
    required this.lanChannel,
    required this.storageChannel,
    required this.photos,
  });

  final TestDefaultBinaryMessenger messenger;
  final MethodChannel syncChannel;
  final MethodChannel lanChannel;
  final MethodChannel storageChannel;
  final List<PhotoItem> photos;

  int nowMs = 1790000000000;
  final Map<String, Map<String, Map<String, bool>>> peerReplies =
      <String, Map<String, Map<String, bool>>>{
        'dev_bob_b': <String, Map<String, bool>>{},
        'dev_bob_c': <String, Map<String, bool>>{},
      };
  final List<String> queriedPeers = <String>[];
  _UiProofOverride? customProofHandler;

  late AlbumLibraryStore library;
  late MemoryInteractionStore interactions;
  late AlbumModel album;
  late CoupleSpaceStore store;
  late CoupleSpaceStore partner;
  late LanRealtimeTransport lan;
  late CoupleLibraryBridge bridge;
  int _seq = 0;

  Future<void> init() async {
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
          'host': '192.168.1.61',
          'port': 48761,
        };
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
      if (call.method == 'sendLanFrame' &&
          call.arguments['frameKind'] == 'blob_has_query') {
        final peerId = call.arguments['peerId'] as String;
        final bytes = call.arguments['payloadBytes'] as Uint8List;
        queriedPeers.add(peerId);
        final outer = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(bytes)) as Map,
        );
        final sealed = Map<String, dynamic>.from(outer['sealed'] as Map);
        final decoded = Map<String, dynamic>.from(
          jsonDecode(
                utf8.decode(base64Decode(sealed['ciphertextB64'] as String)),
              )
              as Map,
        );
        final items = (decoded['items'] as List).cast<Map<Object?, Object?>>();

        void emitReply(Map<String, Object?> present) {
          final replyPlain = jsonEncode(<String, Object?>{
            'kind': 'blob_has_reply',
            'spaceId': decoded['spaceId'],
            'recipient': store.myDeviceId,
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
            'envelopeId': 'proof_ui_r3_${++_seq}',
            'sentAtMs': nowMs,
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

        final custom = customProofHandler;
        if (custom != null) {
          unawaited(
            Future<void>.microtask(
              () => custom(peerId: peerId, items: items, sendReply: emitReply),
            ),
          );
        } else {
          final present = <String, Object?>{};
          for (final item in items) {
            final key = item['key'] as String;
            final photoId = item['photoId'] as String;
            final tier = item['tier'] as String;
            final ok = peerReplies[peerId]?[photoId]?[tier] == true;
            present[key] = ok;
            present['saved1:$key'] = ok;
          }
          scheduleMicrotask(() => emitReply(present));
        }
        return <String, Object?>{'ok': true, 'bytesSent': bytes.length};
      }
      return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
    });

    library = AlbumLibraryStore(useDetailedStorage: false);
    interactions = MemoryInteractionStore(useDetailedStorage: false);
    await library.load();
    await interactions.load();
    album = library.createAlbum(title: 'R3 界面合成相册', initialPhotos: photos);

    store = CoupleSpaceStore(
      initialMemberId: 'alice',
      initialDeviceId: 'dev_alice_ui',
      nowMsProvider: () => nowMs,
      enableDiskPersistence: false,
    );
    await store.load();
    final invite = await store.createWaxPairingInvite(
      customSpaceId: 'space_r3_ui',
    );
    partner = CoupleSpaceStore(
      initialMemberId: 'bob',
      initialDeviceId: 'dev_bob_b',
      nowMsProvider: () => nowMs,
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

    final updatedPartner = store.space.partner!.copyWith(
      devices: <SyncDevice>[
        store.space.partner!.devices.first.copyWith(addedAtMs: nowMs),
        SyncDevice(
          deviceId: 'dev_bob_c',
          memberId: partner.myMemberId,
          deviceName: '伴侣手机',
          formFactor: DeviceFormFactor.phone,
          addedAtMs: nowMs + 1,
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
        opId: 'op_ui_album',
        spaceId: store.space.spaceId,
        authorMemberId: store.myMemberId,
        deviceId: store.myDeviceId,
        hlc: HlcTimestamp(
          physicalMs: nowMs + 2,
          logicalCounter: 1,
          deviceId: store.myDeviceId,
        ),
        type: SyncOpType.albumMetaUpdate,
        entityId: album.albumId,
        payload: <String, Object?>{'title': album.title, 'layer': 'shared'},
      ),
    );
    for (var i = 0; i < photos.length; i++) {
      final p = photos[i];
      store.mergeEngine.applyOp(
        SyncOp(
          opId: 'op_ui_photo_$i',
          spaceId: store.space.spaceId,
          authorMemberId: store.myMemberId,
          deviceId: store.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: nowMs + 10 + i,
            logicalCounter: i + 1,
            deviceId: store.myDeviceId,
          ),
          type: SyncOpType.photoUpsert,
          entityId: p.id,
          payload: <String, Object?>{
            'photoId': p.id,
            'albumId': album.albumId,
            'sha256': p.sha256,
            'isMotionPhoto': p.isLivePhoto,
            if (p.isLivePhoto)
              'motionBlobHash': (i + 7000).toRadixString(16).padLeft(64, 'd'),
          },
        ),
      );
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
    bridge = CoupleLibraryBridge(
      libraryStore: library,
      interactionStore: interactions,
      coupleSpaceStore: store,
    );
    lan.handleNativeEvent(<String, Object?>{
      'type': 'lan_peer_connected',
      'peerId': 'dev_bob_c',
    });
    lan.handleNativeEvent(<String, Object?>{
      'type': 'lan_peer_connected',
      'peerId': 'dev_bob_b',
    });
  }

  void dispose() {
    bridge.dispose();
    library.dispose();
    interactions.dispose();
    store.dispose();
    partner.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const lanChannel = MethodChannel('test/v125_google_r3_ui_lan');
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    messenger.setMockMethodCallHandler(VaultService.defaultChannel, (
      call,
    ) async {
      if (call.method == 'guestStatus') {
        return <String, Object?>{
          'locked': false,
          'biometric': true,
          'primary': true,
        };
      }
      return true;
    });
    await GuestShowcaseLockController.instance.restore();
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(VaultService.defaultChannel, null);
    messenger.setMockMethodCallHandler(syncChannel, null);
    messenger.setMockMethodCallHandler(lanChannel, null);
    messenger.setMockMethodCallHandler(storageChannel, null);
  });

  Future<void> pumpRounds(WidgetTester tester) async {
    for (var k = 0; k < 6; k++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  group('V12.5 Google R3 — Sync Section Device / Detail / Overview UI Matrix', () {
    testWidgets(
      'R3-06: tapping check button for 3 consecutive rounds (2/2 -> 1/2 -> 0/2) stays consistent across device tab, expanded details, overview, and isolated peer C',
      (tester) async {
        final p1 = PhotoItem(
          id: 'r3_ui_p1',
          assetPath: '/user_photos/r3_ui_p1.jpg',
          aspectHint: 'portrait',
          dateLabel: '2026.12.23',
          timeLabel: '10:00',
          caption: '界面核对照片一',
          sha256: '1'.padLeft(64, 'a'),
        );
        final p2 = PhotoItem(
          id: 'r3_ui_p2',
          assetPath: '/user_photos/r3_ui_p2.jpg',
          aspectHint: 'portrait',
          dateLabel: '2026.12.23',
          timeLabel: '10:05',
          caption: '界面核对照片二',
          sha256: '2'.padLeft(64, 'a'),
        );

        final h = _R3UiHarness(
          messenger: messenger,
          syncChannel: syncChannel,
          lanChannel: lanChannel,
          storageChannel: storageChannel,
          photos: <PhotoItem>[p1, p2],
        );
        await h.init();
        addTearDown(h.dispose);

        const peerB = 'dev_bob_b';
        h.peerReplies[peerB]![p1.id] = <String, bool>{'original': true};
        h.peerReplies[peerB]![p2.id] = <String, bool>{'original': true};

        final theme = AdaptivePhotoTheme.fallbackLight;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
            home: Scaffold(
              body: SingleChildScrollView(
                child: V124LiveSyncSection(
                  store: h.store,
                  bridge: h.bridge,
                  theme: theme,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        // Same-name partner devices render deterministic labels (1) / (2).
        expect(find.textContaining('伴侣手机 (1)'), findsOneWidget);
        expect(find.textContaining('伴侣手机 (2)'), findsOneWidget);

        // Select peer B tab.
        await tester.tap(
          find.byKey(const ValueKey<String>('v124_sync_device_tab_dev_bob_b')),
        );
        await tester.pump();

        String readTextByKey(Key key) =>
            tester.widget<Text>(find.byKey(key)).data ?? '';

        // Round 1: 2/2 true
        h.nowMs += 60000;
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await pumpRounds(tester);
        expect(h.queriedPeers, <String>[peerB]);
        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          allOf(contains('已核对 2 张'), contains('完整确认 2 张')),
        );
        expect(find.textContaining('伴侣手机 (1) 2/2'), findsOneWidget);
        expect(
          find.byKey(const Key('v124_sync_history_confirmed_time')),
          findsOneWidget,
        );

        // Round 2: 1/2 (p1=true, p2=false)
        h.nowMs += 60000;
        h.peerReplies[peerB]![p2.id]!['original'] = false;
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await pumpRounds(tester);
        expect(h.queriedPeers, <String>[peerB, peerB]);
        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          allOf(contains('已核对 2 张'), contains('完整确认 1 张')),
        );
        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          contains('本次完整确认 1 张'),
        );
        expect(
          readTextByKey(const Key('v124_sync_batch_summary_text')),
          allOf(contains('本次完整确认 1/2 张'), contains('历史曾完整确认 2/2 张')),
        );
        expect(find.textContaining('伴侣手机 (1) 1/2'), findsOneWidget);

        // Round 3: 0/2 (p1=false, p2=false)
        h.nowMs += 60000;
        h.peerReplies[peerB]![p1.id]!['original'] = false;
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await pumpRounds(tester);
        expect(h.queriedPeers, <String>[peerB, peerB, peerB]);
        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          allOf(contains('已核对 2 张'), contains('本次完整确认 0 张')),
        );
        expect(
          readTextByKey(const Key('v124_sync_batch_summary_text')),
          allOf(contains('本次完整确认 0/2 张'), contains('历史曾完整确认 2/2 张')),
        );
        expect(find.textContaining('伴侣手机 (1) 0/2'), findsOneWidget);
        // Never infer deletion from a legal false reply.
        expect(find.textContaining('未确认不代表对方已删除'), findsWidgets);

        // Expand album & photo detail on device B tab.
        await tester.ensureVisible(
          find.byKey(ValueKey<String>('v124_sync_album_toggle_${h.album.albumId}')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey<String>('v124_sync_album_toggle_${h.album.albumId}')),
        );
        await tester.pumpAndSettle();
        expect(find.text('已确认 0/2 张'), findsOneWidget);
        expect(find.text('对方已保存'), findsNothing);
        expect(find.textContaining('本次未确认'), findsWidgets);
        expect(find.textContaining('历史曾完整确认'), findsWidgets);

        // Expand photo 1 component row: component must NOT be marked peerConfirmed ("对方已保存")!
        await tester.ensureVisible(
          find.byKey(ValueKey<String>('v124_sync_photo_toggle_${p1.id}')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey<String>('v124_sync_photo_toggle_${p1.id}')),
        );
        await tester.pumpAndSettle();
        expect(find.text('高清原图'), findsOneWidget);
        expect(find.text('发送状态暂时未知'), findsOneWidget);
        expect(find.textContaining('对方已保存 ·'), findsNothing);

        // Switch to "全部设备" overview tab: overview MUST agree with round 3 (0/2 current, 2/2 history).
        await tester.ensureVisible(
          find.byKey(const Key('v124_sync_device_tab_all')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('v124_sync_device_tab_all')));
        await tester.pumpAndSettle();

        expect(
          readTextByKey(const Key('v124_sync_batch_summary_text')),
          allOf(contains('当前确认 0/2 张'), contains('历史曾完整确认 2/2 张')),
        );
        expect(find.text('对方已保存 2/2 张'), findsNothing);
        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          allOf(
            contains('伴侣手机 (1)'),
            contains('已核对 2 张'),
            contains('本次完整确认 0 张'),
          ),
        );
        expect(
          find.byKey(const Key('v124_sync_history_confirmed_time')),
          findsOneWidget,
        );
        expect(find.text('已确认 0/2 张'), findsOneWidget);

        // Switch to same-name peer C tab: C MUST remain isolated with 0/2 history and no check line from B.
        await tester.tap(
          find.byKey(const ValueKey<String>('v124_sync_device_tab_dev_bob_c')),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const Key('v124_sync_last_check_status')),
          findsNothing,
        );
        expect(
          readTextByKey(const Key('v124_sync_batch_summary_text')),
          allOf(contains('伴侣手机 (2)'), contains('历史曾完整确认 0/2 张')),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'R3-06 (inconclusive & live photo & late stale peer C): distinguishes missing-key inconclusive from valid false, handles live photo downgrade, and isolates late C callback',
      (tester) async {
        final still = PhotoItem(
          id: 'r3_ui_still',
          assetPath: '/user_photos/r3_ui_still.jpg',
          aspectHint: 'portrait',
          dateLabel: '2026.12.23',
          timeLabel: '11:00',
          caption: '静图对照',
          sha256: '3'.padLeft(64, 'e'),
        );
        final live = PhotoItem(
          id: 'r3_ui_live',
          assetPath: '/user_photos/r3_ui_live.jpg',
          aspectHint: 'portrait',
          dateLabel: '2026.12.23',
          timeLabel: '11:05',
          caption: '实况对照',
          sha256: '4'.padLeft(64, 'e'),
          mediaType: 'motion_photo',
          motionVideoPath: '/user_photos/r3_ui_live.motion.mp4',
          motionDurationMs: 1600,
        );

        final h = _R3UiHarness(
          messenger: messenger,
          syncChannel: syncChannel,
          lanChannel: lanChannel,
          storageChannel: storageChannel,
          photos: <PhotoItem>[still, live],
        );
        await h.init();
        addTearDown(h.dispose);

        const peerB = 'dev_bob_b';
        h.peerReplies[peerB]![still.id] = <String, bool>{'original': true};
        h.peerReplies[peerB]![live.id] = <String, bool>{
          'original': true,
          'motion': true,
        };

        final theme = AdaptivePhotoTheme.fallbackLight;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
            home: Scaffold(
              body: SingleChildScrollView(
                child: V124LiveSyncSection(
                  store: h.store,
                  bridge: h.bridge,
                  theme: theme,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        await tester.tap(
          find.byKey(const ValueKey<String>('v124_sync_device_tab_dev_bob_b')),
        );
        await tester.pump();

        String readTextByKey(Key key) =>
            tester.widget<Text>(find.byKey(key)).data ?? '';

        // Round 1: still + live both fully confirmed (2/2).
        h.nowMs += 60000;
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await pumpRounds(tester);
        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          contains('完整确认 2 张'),
        );

        // Round 2: live loses motion -> still=true, live=(orig=true, motion=false) => 1/2!
        h.nowMs += 60000;
        h.peerReplies[peerB]![live.id]!['motion'] = false;
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await pumpRounds(tester);
        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          allOf(contains('已核对 2 张'), contains('完整确认 1 张')),
        );
        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          contains('本次完整确认 1 张'),
        );
        expect(
          readTextByKey(const Key('v124_sync_batch_summary_text')),
          allOf(contains('本次完整确认 1/2 张'), contains('历史曾完整确认 2/2 张')),
        );

        // Round 3: missing saved1 key -> inconclusive (MUST NOT show normal completion!).
        h.nowMs += 60000;
        h.customProofHandler = ({
          required String peerId,
          required List<Map<Object?, Object?>> items,
          required void Function(Map<String, Object?> present) sendReply,
        }) {
          sendReply(<String, Object?>{
            for (final item in items) item['key'] as String: true,
          });
        };
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await pumpRounds(tester);
        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          contains('本次未能确认，已保留有效历史'),
        );
        expect(
          readTextByKey(const Key('v124_sync_batch_summary_text')),
          allOf(contains('本次未能确认'), contains('历史曾完整确认 2/2 张')),
        );

        // Switch to peer C, start delayed C query, switch back to B and run valid B check while C arrives late.
        final holdC = Completer<void>();
        h.customProofHandler = ({
          required String peerId,
          required List<Map<Object?, Object?>> items,
          required void Function(Map<String, Object?> present) sendReply,
        }) async {
          if (peerId == 'dev_bob_c') {
            await holdC.future;
            // Late C fails missing saved1.
            sendReply(<String, Object?>{});
            return;
          }
          // B answers still=true, live=(orig=true, motion=false) => 1/2.
          final present = <String, Object?>{};
          for (final item in items) {
            final key = item['key'] as String;
            final pid = item['photoId'] as String;
            final tier = item['tier'] as String;
            final ok = pid == still.id || tier == 'original';
            present[key] = ok;
            present['saved1:$key'] = ok;
          }
          sendReply(present);
        };

        await tester.tap(
          find.byKey(const ValueKey<String>('v124_sync_device_tab_dev_bob_c')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await tester.pump();

        // Immediately switch to B and tap check on B while C is still in flight!
        await tester.tap(
          find.byKey(const ValueKey<String>('v124_sync_device_tab_dev_bob_b')),
        );
        await tester.pump();
        h.nowMs += 60000;
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await pumpRounds(tester);

        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          allOf(contains('已核对 2 张'), contains('本次完整确认 1 张')),
        );

        // Release late failing C: MUST NOT overwrite B's UI status!
        holdC.complete();
        await pumpRounds(tester);
        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          allOf(contains('已核对 2 张'), contains('本次完整确认 1 张')),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'R3-06 & R3-07 (UI after persisted reload): pre-check overview & device tab label history clearly, then all-false round drops current to 0/2 while keeping history 2/2',
      (tester) async {
        final p1 = PhotoItem(
          id: 'r3_ui_reload_p1',
          assetPath: '/user_photos/r3_ui_reload_p1.jpg',
          aspectHint: 'portrait',
          dateLabel: '2026.12.23',
          timeLabel: '12:00',
          caption: '重启历史照一',
          sha256: '5'.padLeft(64, 'f'),
        );
        final p2 = PhotoItem(
          id: 'r3_ui_reload_p2',
          assetPath: '/user_photos/r3_ui_reload_p2.jpg',
          aspectHint: 'portrait',
          dateLabel: '2026.12.23',
          timeLabel: '12:05',
          caption: '重启历史照二',
          sha256: '6'.padLeft(64, 'f'),
        );
        final h = _R3UiHarness(
          messenger: messenger,
          syncChannel: syncChannel,
          lanChannel: lanChannel,
          storageChannel: storageChannel,
          photos: <PhotoItem>[p1, p2],
        );
        await h.init();
        addTearDown(h.dispose);

        const peerB = 'dev_bob_b';
        h.peerReplies[peerB]![p1.id] = <String, bool>{'original': true};
        h.peerReplies[peerB]![p2.id] = <String, bool>{'original': true};

        // Establish persisted historical evidence, then simulate cold-start reload via snapshot import.
        h.nowMs += 60000;
        final resInit = await h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: peerB,
        );
        expect(resInit?[p1.id]?.fullySaved, isTrue);
        expect(resInit?[p2.id]?.fullySaved, isTrue);
        final snap = Map<String, dynamic>.from(
          h.store.exportPersistenceSnapshot(),
        );
        h.store.importPersistenceSnapshot(snap);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB), isNull);
        expect(h.bridge.photoDelivery(p1.id, peerId: peerB)?.fullySaved, isTrue);

        final theme = AdaptivePhotoTheme.fallbackLight;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
            home: Scaffold(
              body: SingleChildScrollView(
                child: V124LiveSyncSection(
                  store: h.store,
                  bridge: h.bridge,
                  theme: theme,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        String readTextByKey(Key key) =>
            tester.widget<Text>(find.byKey(key)).data ?? '';

        // Before any check after restart: overview clearly labels history (never "对方已保存 2/2 张").
        expect(
          readTextByKey(const Key('v124_sync_batch_summary_text')),
          contains('历史曾完整确认 2/2 张'),
        );
        expect(find.text('对方已保存 2/2 张'), findsNothing);
        expect(
          find.byKey(const Key('v124_sync_history_confirmed_time')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('v124_sync_last_check_status')),
          findsNothing,
        );

        // Select peer B, set all-false replies, and run check via button.
        await tester.tap(
          find.byKey(const ValueKey<String>('v124_sync_device_tab_dev_bob_b')),
        );
        await tester.pump();
        expect(
          readTextByKey(const Key('v124_sync_batch_summary_text')),
          allOf(contains('伴侣手机 (1)'), contains('历史曾完整确认 2/2 张')),
        );

        h.nowMs += 60000;
        h.peerReplies[peerB]![p1.id]!['original'] = false;
        h.peerReplies[peerB]![p2.id]!['original'] = false;
        await tester.tap(find.byKey(const Key('v124_sync_query_peer_btn')));
        await pumpRounds(tester);

        expect(
          readTextByKey(const Key('v124_sync_last_check_status')),
          allOf(contains('已核对 2 张'), contains('本次完整确认 0 张')),
        );
        expect(
          readTextByKey(const Key('v124_sync_batch_summary_text')),
          allOf(contains('本次完整确认 0/2 张'), contains('历史曾完整确认 2/2 张')),
        );
        expect(
          find.byKey(const Key('v124_sync_history_confirmed_time')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
    );
  });
}
