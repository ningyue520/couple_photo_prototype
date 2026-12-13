import 'dart:async';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';

import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:couple_photo_prototype/services/wakelock_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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
    expect(tier, SyncBlobTier.original);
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
  const wake = MethodChannel('couple_photo_prototype/wakelock');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];
  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(wake, (call) async {
      calls.add(call.method);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(wake, null));

  for (final mode in ['success', 'failure', 'cancel']) {
    test(
      'C04 $mode leaves wakelockActive=false and releases window flag once',
      () async {
        final lease = MigrationScreenLease();
        final entered = Completer<void>();
        final finish = Completer<void>();
        final operation = lease.run(() async {
          expect(WakelockService.wakelockActive, isTrue);
          entered.complete();
          await finish.future;
          if (mode == 'failure') throw StateError('network lost');
        });
        await entered.future;
        if (mode == 'cancel') {
          await lease.release();
          expect(WakelockService.wakelockActive, isFalse);
        }
        finish.complete();
        if (mode == 'failure') {
          await expectLater(operation, throwsStateError);
        } else {
          await operation;
        }
        await lease.release();
        expect(WakelockService.wakelockActive, isFalse);
        expect(calls, ['enable', 'disable']);
      },
    );
  }

  test(
    'C04 overlapping leases keep the window on until the last release',
    () async {
      await MigrationScreenLease().run(() async {
        await MigrationScreenLease().run(() async {});
        expect(calls, ['enable']);
      });
      expect(calls, ['enable', 'disable']);
    },
  );

  test('C04 byte progress is independent of the file count', () {
    final p = BackupProgress.fromEvent({
      'phase': 'restore',
      'processed': 1,
      'total': 10,
      'transferredBytes': 5000,
      'totalBytes': 10000,
      'bytesPerSec': 2000,
    })!;
    expect(p.fraction, .5);
    expect(p.bytesPerSec, 2000);
  });

  test(
    'C04 bridge pulls originals once per hash and checks native persistence',
    () async {
      const sync = MethodChannel('stage2/fetch');
      final stored = <String>[];
      messenger.setMockMethodCallHandler(sync, (call) async {
        if (call.method == 'resolveSyncBlobPath') return {'exists': false};
        if (call.method == 'decryptAndWriteSyncBlob') {
          final args = call.arguments as Map;
          expect(args['verifyOriginalSha256'], isTrue);
          expect(args['tier'], 'original');
          stored.add(args['blobHash'] as String);
          return {'ok': true, 'path': '/private/test.bin'};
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
      final hashes = ['aa' * 32, 'bb' * 32];
      final counts = <int>[];
      await bridge.prefetchMissingPartnerOriginals(
        [...hashes, hashes.first],
        counts.add,
        () => false,
      );
      expect(lan.requested, hashes);
      expect(stored, hashes);
      expect(counts, [1, 2]);
    },
  );

  testWidgets(
    'C04 blocks missing originals, pulls once and rechecks before enabling QR',
    (tester) async {
      const channel = MethodChannel('stage2/preflight');
      final backup = BackupArchiveService(channel: channel);
      final key = 'ab' * 32;
      var available = false;
      var checked = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'preflightLanMigration');
        checked++;
        return {
          'albums': 2,
          'originals': 3,
          'motion': 1,
          'voice': 2,
          'vault': 0,
          'totalBytes': 50000,
          'missing': available ? <String>[] : [key, key],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final before = await backup.preflightLanMigration();
      final requested = <String>[];
      await tester.binding.setSurfaceSize(const Size(340, 580));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<bool>(
                  context: context,
                  builder: (_) => LanMigrationPreflightDialog(
                    theme: AdaptivePhotoTheme.fromGalleryTheme(
                      themeId: GalleryThemeId.warmPaper,
                      ambientTintEnabled: false,
                    ),
                    initial: before,
                    inspect: backup.preflightLanMigration,
                    fetch: (keys, progress, cancelled) async {
                      expect(cancelled(), isFalse);
                      requested.addAll(keys);
                      available = true;
                      progress(1);
                    },
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('生成换机码'), findsNothing);
      expect(find.textContaining('还有 1 张'), findsOneWidget);
      await tester.tap(find.text('同 Wi-Fi 一键拉齐原图'));
      await tester.pumpAndSettle();
      expect(requested, [key]);
      expect(checked, 2);
      expect(find.text('生成换机码'), findsOneWidget);
      expect(WakelockService.wakelockActive, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
