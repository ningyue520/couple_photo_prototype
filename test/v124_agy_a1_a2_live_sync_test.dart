import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/sync_transfer_queue_models.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/viewer_exif_darkroom_sheet.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_sync_receipt_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const hapticsChannel = MethodChannel('couple_photo_prototype/haptics');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final storedFiles = <String, String>{};
  String? restoredSpaceSnapshotJson;

  setUp(() {
    storedFiles.clear();
    restoredSpaceSnapshotJson = null;
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final file = args?['fileName'] as String? ?? '';
      switch (call.method) {
        case 'read':
          return storedFiles[file];
        case 'write':
          storedFiles[file] = args?['content'] as String? ?? '';
          return true;
        case 'readDetailed':
          final content = storedFiles[file];
          return <String, Object?>{
            'ok': true,
            'exists': content != null,
            'content': content,
          };
        case 'writeDetailed':
          storedFiles[file] = args?['content'] as String? ?? '';
          return <String, Object?>{'ok': true};
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(syncChannel, (call) async {
      if (call.method == 'loadCoupleSpaceSnapshot') {
        return <String, Object?>{
          'exists': restoredSpaceSnapshotJson != null,
          'json': restoredSpaceSnapshotJson,
        };
      }
      if (call.method == 'loadSpaceMasterKey') {
        return const <String, Object?>{'hasKey': true};
      }
      if (call.method == 'saveCoupleSpaceSnapshot') {
        return const <String, Object?>{'ok': true};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(hapticsChannel, (call) async => null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(syncChannel, null);
    messenger.setMockMethodCallHandler(hapticsChannel, null);
  });

  Future<
    ({
      AlbumLibraryStore library,
      MemoryInteractionStore interactions,
      CoupleSpaceStore me,
      CoupleSpaceStore peer,
      CoupleLibraryBridge bridge,
      AlbumModel album,
      PhotoItem stillPhoto,
      PhotoItem livePhoto,
    })
  >
  setupPairedSyncEnv() async {
    final library = AlbumLibraryStore(useDetailedStorage: false);
    final interactions = MemoryInteractionStore(useDetailedStorage: false);
    final me = CoupleSpaceStore(
      initialMemberId: 'member_a',
      initialDeviceId: 'device_a',
    );
    final peer = CoupleSpaceStore(
      initialMemberId: 'member_b',
      initialDeviceId: 'device_b',
    );
    await library.load();
    await interactions.load();
    await me.load();
    await peer.load();

    final invite = await me.createWaxPairingInvite(customSpaceId: 'v124_sync');
    await peer.acceptWaxPairingInvite(invite, myDisplayName: '小满');
    me.completePairingWithPartner(
      partnerMemberId: peer.myMemberId,
      partnerDisplayName: '小满',
      partnerDeviceId: peer.myDeviceId,
      partnerPublicKeyB64: peer.myPublicKeyB64,
    );

    final stillPhoto = PhotoItem(
      id: 'p_still_1',
      assetPath: '/user_photos/p_still_1.jpg',
      aspectHint: 'portrait',
      dateLabel: '2026.12.14',
      timeLabel: '10:00',
      caption: '海边静图',
      location: '大理',
      sha256: 'a' * 64,
      fileSizeBytes: 2400000,
    );
    final livePhoto = PhotoItem(
      id: 'p_live_2',
      assetPath: '/user_photos/p_live_2.jpg',
      aspectHint: 'portrait',
      dateLabel: '2026.12.14',
      timeLabel: '10:05',
      caption: '洱海实况',
      location: '大理',
      sha256: 'b' * 64,
      mediaType: 'motion_photo',
      motionVideoPath: '/user_photos/p_live_2.mp4',
      motionDurationMs: 2400,
      fileSizeBytes: null,
    );
    final album = library.createAlbum(
      title: '大理共享旅行',
      initialPhotos: <PhotoItem>[stillPhoto, livePhoto],
    );

    final bridge = CoupleLibraryBridge(
      libraryStore: library,
      interactionStore: interactions,
      coupleSpaceStore: me,
    );
    await bridge.setAlbumIsolation(
      albumId: album.albumId,
      layer: SpaceIsolationLayer.shared,
    );
    // 确保两张共享照片在 mergeEngine 中存在可见共享记录
    var clock = 0;
    for (final p in <PhotoItem>[stillPhoto, livePhoto]) {
      final seq = ++clock;
      me.mergeEngine.applyOp(
        SyncOp(
          opId: 'upsert_${p.id}_$seq',
          spaceId: me.space.spaceId,
          authorMemberId: me.myMemberId,
          deviceId: me.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: 1765000000000 + seq,
            logicalCounter: 0,
            deviceId: me.myDeviceId,
          ),
          type: SyncOpType.photoUpsert,
          entityId: p.id,
          payload: <String, Object?>{
            'photoId': p.id,
            'albumId': album.albumId,
            'sha256': p.sha256,
            'isMotionPhoto': p.isLivePhoto,
            if (p.isLivePhoto) 'motionBlobHash': 'c' * 64,
          },
        ),
      );
    }

    return (
      library: library,
      interactions: interactions,
      me: me,
      peer: peer,
      bridge: bridge,
      album: album,
      stillPhoto: stillPhoto,
      livePhoto: livePhoto,
    );
  }

  testWidgets('A1 正式同步中心接入真实 CoupleLibraryBridge：展示共享去重汇总、不伪造已保存、解绑立即清空旧信息', (
    tester,
  ) async {
    final env = await setupPairedSyncEnv();
    addTearDown(() {
      env.bridge.dispose();
      env.library.dispose();
      env.interactions.dispose();
      env.me.dispose();
      env.peer.dispose();
    });

    final theme = AdaptivePhotoTheme.fallbackLight;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
        home: CoupleSyncCenterPage(
          store: env.me,
          theme: theme,
          coupleLibraryBridge: env.bridge,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));

    // 正式同步中心内已渲染真实 V124LiveSyncSection（非静态样例）
    expect(find.byKey(const Key('v124_live_sync_receipt_panel')), findsOneWidget);
    // 2 张共享照尚无对端回执 -> 诚实展示 0/2，绝不伪造已保存，绝不出现补传视频按钮
    expect(find.text('对方已保存 0/2 张'), findsOneWidget);
    expect(find.byKey(const Key('v124_sync_supplement_btn')), findsNothing);
    expect(find.text('大理共享旅行'), findsOneWidget);

    // 触发真实本地解绑：立即清除旧相册名与旧详情
    await env.me.gracefulUnbind();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byKey(const Key('v124_live_sync_receipt_panel')), findsNothing);
    expect(find.text('大理共享旅行'), findsNothing);
  });

  testWidgets('A1 reports unknown until the motion upload has evidence', (
    tester,
  ) async {
    final env = await setupPairedSyncEnv();
    addTearDown(() {
      env.bridge.dispose();
      env.library.dispose();
      env.interactions.dispose();
      env.me.dispose();
      env.peer.dispose();
    });
    final theme = AdaptivePhotoTheme.fallbackLight;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
        home: CoupleSyncCenterPage(
          store: env.me,
          theme: theme,
          coupleLibraryBridge: env.bridge,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));

    V124SyncComponentStatus motionStatus() {
      final panel = tester.widget<V124SyncReceiptPanel>(
        find.byKey(const Key('v124_live_sync_receipt_panel')),
      );
      return panel.receipt.albums
          .expand((album) => album.photos)
          .firstWhere((photo) => photo.photoId == env.livePhoto.id)
          .components
          .firstWhere((component) => component.kind == V124SyncComponentKind.motion)
          .status;
    }

    final queue = env.me.transferQueueListenable
        as ValueNotifier<SyncTransferQueueSnapshot>;
    expect(motionStatus(), V124SyncComponentStatus.unknown);

    SyncTransferQueueItem item(
      SyncTransferDirection direction,
      SyncTransferItemStatus status,
    ) => SyncTransferQueueItem(
      itemKey: 'motion-test',
      photoId: env.livePhoto.id,
      albumId: env.album.albumId,
      displayTitle: 'motion',
      tier: SyncBlobTier.motion,
      direction: direction,
      status: status,
    );

    queue.value = SyncTransferQueueSnapshot(
      items: [item(SyncTransferDirection.download, SyncTransferItemStatus.completed)],
    );
    await tester.pump();
    expect(motionStatus(), V124SyncComponentStatus.unknown);

    queue.value = SyncTransferQueueSnapshot(
      items: [item(SyncTransferDirection.upload, SyncTransferItemStatus.completed)],
    );
    await tester.pump();
    expect(motionStatus(), V124SyncComponentStatus.sentWaitingAck);

    queue.value = SyncTransferQueueSnapshot(
      items: [item(SyncTransferDirection.upload, SyncTransferItemStatus.failed)],
    );
    await tester.pump();
    expect(motionStatus(), V124SyncComponentStatus.failed);
  });

  testWidgets('A2 正式队列弹层与同步中心联动真实恢复项：验证取消前二次确认并真正取消服务记录', (
    tester,
  ) async {
    final env = await setupPairedSyncEnv();
    await env.me.flushChanges();

    // 构造合法重启持久化快照，模拟进程重启后由真实 CoupleLibraryBridge 恢复的待上传原图任务
    final snap = Map<String, dynamic>.from(env.me.exportPersistenceSnapshot());
    final key =
        '${env.me.space.spaceId}|${env.stillPhoto.id}|${SyncBlobTier.original.nativeWireTier}';
    final scope = SyncCryptoHelper.sha256Hex(
      jsonEncode([
        env.me.space.spaceId,
        env.me.space.partner!.memberId,
        env.me.space.partner!.devices.map((d) => d.deviceId).toList()..sort(),
        env.album.albumId,
        env.stillPhoto.id,
        SyncBlobTier.original.storageValue,
        env.stillPhoto.sha256!.toLowerCase(),
      ]),
    );
    final bridgeState = Map<String, dynamic>.from(
      (snap['bridgeState'] as Map?) ?? const <String, dynamic>{},
    );
    bridgeState['photoMediaUploads'] = <String, dynamic>{
      key: <String, dynamic>{
        'spaceId': env.me.space.spaceId,
        'albumId': env.album.albumId,
        'photoId': env.stillPhoto.id,
        'tier': SyncBlobTier.original.storageValue,
        'status': 'pending',
        'updatedAtMs': 1765000001000,
      },
    };
    bridgeState['uploadScopes'] = <String, dynamic>{key: scope};
    snap['bridgeState'] = bridgeState;
    restoredSpaceSnapshotJson = jsonEncode(snap);

    final restartedStore = CoupleSpaceStore(
      initialMemberId: 'member_a',
      initialDeviceId: 'device_a',
    );
    await restartedStore.load();
    final recoveredBridge = CoupleLibraryBridge(
      libraryStore: env.library,
      interactionStore: env.interactions,
      coupleSpaceStore: restartedStore,
    );
    addTearDown(() {
      recoveredBridge.dispose();
      restartedStore.dispose();
      env.bridge.dispose();
      env.library.dispose();
      env.interactions.dispose();
      env.me.dispose();
      env.peer.dispose();
    });

    expect(recoveredBridge.isRecoveredUpload(key), isTrue);

    final theme = AdaptivePhotoTheme.fallbackLight;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
        home: CoupleSyncCenterPage(
          store: restartedStore,
          theme: theme,
          coupleLibraryBridge: recoveredBridge,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));

    // 同步中心出现真实恢复条（明确不保证从断点续传）
    expect(find.byKey(const Key('v124_sync_recovery_card')), findsOneWidget);
    expect(find.textContaining('上次还有 1 项上传未完成'), findsOneWidget);
    expect(find.textContaining('不保证从断点续传'), findsOneWidget);

    // 打开正式传输队列弹层，校验恢复项带「继续」与「取消」，并走真实 cancelRecoveredUpload
    await tester.ensureVisible(
      find.byKey(const Key('sync_center_queue_summary_strip')),
    );
    await tester.tap(find.byKey(const Key('sync_center_queue_summary_strip')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sync_transfer_queue_sheet')), findsOneWidget);
    final cancelTrigger = find.byKey(
      ValueKey<String>('transfer_queue_cancel_recovered_$key'),
    );
    expect(cancelTrigger, findsOneWidget);
    await tester.tap(cancelTrigger);
    await tester.pumpAndSettle();

    final confirmBtn = find.byKey(
      ValueKey<String>('transfer_queue_cancel_confirm_btn_$key'),
    );
    expect(confirmBtn, findsOneWidget);
    await tester.tap(confirmBtn);
    await tester.pumpAndSettle();

    // 真实服务状态已持久化取消，不再处于可恢复状态
    expect(recoveredBridge.isRecoveredUpload(key), isFalse);
  });

  testWidgets('A1 (O-12) 看图单图详情：未知大小不显示为零，区分静态/实况及已配对共享状态', (
    tester,
  ) async {
    final env = await setupPairedSyncEnv();
    addTearDown(() {
      env.bridge.dispose();
      env.library.dispose();
      env.interactions.dispose();
      env.me.dispose();
      env.peer.dispose();
    });

    final theme = AdaptivePhotoTheme.fallbackLight;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ViewerExifDarkroomSheet(
              entry: LibraryPhotoEntry(album: env.album, photo: env.livePhoto),
              theme: theme,
              coupleSpaceStore: env.me,
              coupleLibraryBridge: env.bridge,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('viewer_exif_sync_delivery_card')), findsOneWidget);
    // livePhoto.fileSizeBytes == null -> 显示“大小未知”，绝不显示 0 B
    expect(find.textContaining('大小未知'), findsWidgets);
    expect(find.textContaining('0 B'), findsNothing);
    expect(find.textContaining('实况照片（本机含动态视频）'), findsOneWidget);
    expect(find.textContaining('暂未收到对方保存确认回执'), findsOneWidget);
  });
}
