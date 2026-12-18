import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/sync_transfer_queue_models.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/sync_transfer_queue_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

SyncTransferQueueItem _item({
  required String key,
  required String photoId,
  String title = '海边日落',
  SyncBlobTier tier = SyncBlobTier.original,
  SyncTransferDirection direction = SyncTransferDirection.upload,
  SyncTransferItemStatus status = SyncTransferItemStatus.transferring,
  int transferredBytes = 0,
  int totalBytes = 1024 * 1024,
  String error = '',
}) {
  return SyncTransferQueueItem(
    itemKey: key,
    photoId: photoId,
    albumId: 'album_1',
    displayTitle: title,
    tier: tier,
    direction: direction,
    status: status,
    transferredBytes: transferredBytes,
    totalBytes: totalBytes,
    lastErrorMessage: error,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const hapticsChannel = MethodChannel('couple_photo_prototype/haptics');
  const soundChannel = MethodChannel('couple_photo_prototype/sound');

  setUp(() {
    GlassToast.dismiss();
    messenger.setMockMethodCallHandler(hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(soundChannel, (_) async => null);
  });

  tearDown(() {
    GlassToast.dismiss();
    messenger.setMockMethodCallHandler(hapticsChannel, null);
    messenger.setMockMethodCallHandler(soundChannel, null);
  });

  group('O-42 / O-43 / 回执纯逻辑与状态机', () {
    test('速度稳定才输出估算时间；波动过大、未知总量或断网时隐藏时间', () {
      final activeItem = _item(
        key: 'k1',
        photoId: 'p1',
        transferredBytes: 500 * 1024,
        totalBytes: 2500 * 1024,
      );
      final snap = SyncTransferQueueSnapshot(
        items: <SyncTransferQueueItem>[activeItem],
        completedCount: 0,
        totalCount: 1,
        failedCount: 0,
        activeCount: 1,
        speedBytesPerSec: 200 * 1024,
        autoConnectedViaLan: true,
      );

      // 稳定速度（3 个接近样本）-> 返回估算时间
      final eta = SyncTransferQueuePresentation.estimateRemainingSeconds(
        snapshot: snap,
        speedSamples: const <double>[195000, 205000, 200000],
        isOffline: false,
      );
      expect(eta, isNotNull);
      expect(eta!, greaterThanOrEqualTo(9));

      // 速度剧烈波动 -> 隐藏时间
      expect(
        SyncTransferQueuePresentation.estimateRemainingSeconds(
          snapshot: snap,
          speedSamples: const <double>[50000, 420000, 80000],
          isOffline: false,
        ),
        isNull,
      );

      // 离线 -> 隐藏时间
      expect(
        SyncTransferQueuePresentation.estimateRemainingSeconds(
          snapshot: snap,
          speedSamples: const <double>[200000, 200000, 200000],
          isOffline: true,
        ),
        isNull,
      );

      // 存在未知大小文件（totalBytes == 0）-> 隐藏时间
      final unknownSnap = SyncTransferQueueSnapshot(
        items: <SyncTransferQueueItem>[
          _item(key: 'k_unk', photoId: 'p_unk', totalBytes: 0),
        ],
        completedCount: 0,
        totalCount: 1,
        activeCount: 1,
        speedBytesPerSec: 200000,
        autoConnectedViaLan: true,
      );
      expect(
        SyncTransferQueuePresentation.estimateRemainingSeconds(
          snapshot: unknownSnap,
          speedSamples: const <double>[200000, 200000, 200000],
          isOffline: false,
        ),
        isNull,
      );
    });

    test('SyncReconnectToastGate 仅在断网->恢复传输边沿触发一次，屏蔽连续进度与重复回调', () {
      final gate = SyncReconnectToastGate();

      // 初始连线传输 -> 不弹
      expect(
        gate.recordState(
          isConnected: true,
          hasActiveWork: true,
          hasPendingOrFailed: true,
        ),
        isFalse,
      );
      // 断网（有待传）-> 记录断网，不弹恢复提示
      expect(
        gate.recordState(
          isConnected: false,
          hasActiveWork: false,
          hasPendingOrFailed: true,
        ),
        isFalse,
      );
      // 重复断网回调 -> 不弹
      expect(
        gate.recordState(
          isConnected: false,
          hasActiveWork: false,
          hasPendingOrFailed: true,
        ),
        isFalse,
      );
      // 恢复连接并继续传输 -> 精确触发 1 次！
      expect(
        gate.recordState(
          isConnected: true,
          hasActiveWork: true,
          hasPendingOrFailed: true,
        ),
        isTrue,
      );
      // 后续连续 10 次进度回调 -> 绝不重复弹
      for (var i = 0; i < 10; i++) {
        expect(
          gate.recordState(
            isConnected: true,
            hasActiveWork: true,
            hasPendingOrFailed: true,
          ),
          isFalse,
        );
      }
      // 再次断网 -> 再次恢复 -> 允许再轻提示 1 次
      expect(
        gate.recordState(
          isConnected: false,
          hasActiveWork: false,
          hasPendingOrFailed: true,
        ),
        isFalse,
      );
      expect(
        gate.recordState(
          isConnected: true,
          hasActiveWork: true,
          hasPendingOrFailed: true,
        ),
        isTrue,
      );
    });

    test('实况主图与动态组件均获对端确认才计 1 张已送达；旧端无确认或动态组件失败绝不伪造已送达', () {
      final liveStill = _item(
        key: 'live_still',
        photoId: 'p_live',
        tier: SyncBlobTier.original,
        status: SyncTransferItemStatus.completed,
      );
      final liveMotionOk = _item(
        key: 'live_motion',
        photoId: 'p_live',
        tier: SyncBlobTier.motion,
        status: SyncTransferItemStatus.completed,
      );
      final liveMotionFailed = _item(
        key: 'live_motion',
        photoId: 'p_live',
        tier: SyncBlobTier.motion,
        status: SyncTransferItemStatus.failed,
        error: '网络波动中断',
      );

      // 1) 旧端无对端确认信号 -> 0 张已送达，只报告本地完成文件数
      final noAck = SyncTransferQueuePresentation.summarizeReceipts(
        <SyncTransferQueueItem>[liveStill, liveMotionOk],
      );
      expect(noAck.hasPeerConfirmationSignal, isFalse);
      expect(noAck.confirmedPhotoCount, equals(0));
      expect(noAck.localUploadCompletedFiles, equals(2));

      // 2) 实况仅主图确认、动态组件未确认或失败 -> 0 张已送达，标记实况部分失败
      final partialFail = SyncTransferQueuePresentation.summarizeReceipts(
        <SyncTransferQueueItem>[liveStill, liveMotionFailed],
        peerConfirmedItemKeys: const <String>{'live_still'},
      );
      expect(partialFail.confirmedPhotoCount, equals(0));
      expect(partialFail.partialLiveFailureCount, equals(1));

      // 3) 实况主图 + 动态组件均获对端确认 -> 精确计为 1 张已送达（不是 2 张！）
      final fullAck = SyncTransferQueuePresentation.summarizeReceipts(
        <SyncTransferQueueItem>[liveStill, liveMotionOk],
        peerConfirmedItemKeys: const <String>{'live_still', 'live_motion'},
      );
      expect(fullAck.hasPeerConfirmationSignal, isTrue);
      expect(fullAck.confirmedPhotoCount, equals(1));
      expect(fullAck.partialLiveFailureCount, equals(0));
    });
  });

  group('O-42 / O-43 队列面板 UI 验收（零项/断网恢复/部分失败/重试/大字号窄屏）', () {
    testWidgets('覆盖零项、未知总量、断网恢复单次轻提示、部分失败筛选与重试及仅本地完成不伪造已送达', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      final store = CoupleSpaceStore(enableDiskPersistence: false);
      addTearDown(store.dispose);

      final tracker = SyncTransferQueueTracker();
      addTearDown(tracker.dispose);
      final retriedKeys = <String>[];
      var retryAllCalls = 0;

      store.bindTransferQueueTracker(
        tracker,
        onRetryItem: (key) async {
          retriedKeys.add(key);
          return true;
        },
        onRetryAllFailed: () async {
          retryAllCalls++;
          return 1;
        },
        onClearCompleted: tracker.clearCompleted,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 680),
              textScaler: TextScaler.linear(1.4),
            ),
            child: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  key: const Key('open_queue_btn'),
                  onPressed: () {
                    showSyncTransferQueueSheet(
                      ctx,
                      store: store,
                      theme: theme,
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      // 1) 零项空队列
      await tester.tap(find.byKey(const Key('open_queue_btn')));
      await tester.pumpAndSettle();
      expect(find.text('当前队列已全部传完'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2) 未知总量（totalCount == 0）安全降级，不出现 /0
      store.debugSetTransferQueueSnapshot(
        SyncTransferQueueSnapshot(
          items: <SyncTransferQueueItem>[
            _item(
              key: 'u1',
              photoId: 'p_u',
              status: SyncTransferItemStatus.transferring,
              totalBytes: 0,
            ),
          ],
          completedCount: 0,
          totalCount: 0,
          activeCount: 1,
          autoConnectedViaLan: true,
        ),
      );
      await tester.pump();
      expect(find.text('已处理 0 个文件'), findsOneWidget);
      expect(find.textContaining('/0'), findsNothing);
      expect(find.textContaining('预计'), findsNothing);

      // 3) 网络中断：明确提示等待同一局域网恢复，不承诺锁屏常驻
      final okItem = _item(
        key: 'done_1',
        photoId: 'p_ok',
        title: '清晨咖啡',
        status: SyncTransferItemStatus.completed,
        transferredBytes: 1024 * 1024,
        totalBytes: 1024 * 1024,
      );
      final failItem = _item(
        key: 'fail_1',
        photoId: 'p_live',
        title: '海边实况',
        tier: SyncBlobTier.motion,
        status: SyncTransferItemStatus.failed,
        error: '网络波动中断，可点击右侧按钮续传',
      );
      final activeItem = _item(
        key: 'act_1',
        photoId: 'p_act',
        title: '晚霞合影',
        status: SyncTransferItemStatus.transferring,
        transferredBytes: 200 * 1024,
        totalBytes: 2000 * 1024,
      );

      store.debugSetTransferQueueSnapshot(
        SyncTransferQueueSnapshot(
          items: <SyncTransferQueueItem>[failItem, activeItem, okItem],
          completedCount: 1,
          totalCount: 3,
          failedCount: 1,
          activeCount: 1,
          speedBytesPerSec: 0,
          autoConnectedViaLan: false,
        ),
      );
      await tester.pump();
      expect(find.textContaining('等待同一局域网恢复'), findsOneWidget);
      expect(find.textContaining('锁屏'), findsNothing);
      // 滚出第 3 条已完成项：仅有本地完成信号 -> 显示“本机发送完成 · 等待确认”，绝不伪造“已送达”
      await tester.drag(
        find.byKey(const Key('transfer_queue_list')),
        const Offset(0, -180),
      );
      await tester.pump();
      expect(find.textContaining('本机发送完成 · 等待确认'), findsOneWidget);
      expect(find.textContaining('已送达'), findsNothing);
      expect(find.text('清晨咖啡'), findsOneWidget);

      // 滚回顶部检查失败项并切换「仅看失败」
      await tester.drag(
        find.byKey(const Key('transfer_queue_list')),
        const Offset(0, 180),
      );
      await tester.pump();
      expect(find.text('海边实况'), findsOneWidget);
      await tester.tap(find.byKey(const Key('transfer_queue_failed_filter_btn')));
      await tester.pump();
      expect(find.text('海边实况'), findsOneWidget);
      expect(find.text('清晨咖啡'), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey<String>('transfer_queue_retry_item_fail_1')),
      );
      await tester.pump();
      expect(retriedKeys, equals(<String>['fail_1']));

      await tester.tap(find.byKey(const Key('transfer_queue_retry_all_btn')));
      await tester.pump();
      expect(retryAllCalls, equals(1));

      // 5) 断网 -> 恢复传输 -> 轻提示一次；连续速度稳定后显示估算时间，且不再重复弹提示
      for (final bytes in <int>[400 * 1024, 600 * 1024, 800 * 1024]) {
        store.debugSetTransferQueueSnapshot(
          SyncTransferQueueSnapshot(
            items: <SyncTransferQueueItem>[
              activeItem.copyWith(transferredBytes: bytes),
              okItem,
            ],
            completedCount: 1,
            totalCount: 2,
            failedCount: 0,
            activeCount: 1,
            speedBytesPerSec: 200 * 1024,
            autoConnectedViaLan: true,
          ),
        );
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(find.text('同一局域网已恢复，正在继续传输'), findsOneWidget);
      expect(find.textContaining('剩余 1 个文件'), findsOneWidget);
      expect(find.textContaining('预计 约'), findsOneWidget);
      expect(tester.takeException(), isNull);

      GlassToast.dismiss();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
