part of '../couple_space_store.dart';

/// V12.0 M4 (`F-05`) 局域网传输队列代理、免扫码切网自动重扫与进度通知扩展。
extension CoupleSpaceStorePart12 on CoupleSpaceStore {
  /// 供顶栏胶囊与队列面板订阅的实时传输队列状态流（单人/测试未绑定 Bridge 时安全返回静态空快照）。
  ValueListenable<SyncTransferQueueSnapshot> get transferQueueListenable {
    final bound = _boundTransferQueueTracker;
    if (bound != null) return bound.notifier;
    return _fallbackTransferQueueNotifier ??=
        ValueNotifier<SyncTransferQueueSnapshot>(
          SyncTransferQueueSnapshot.empty,
        );
  }

  /// 绑定桥接层传输队列追踪器及单张/全量重传回调。
  void bindTransferQueueTracker(
    SyncTransferQueueTracker tracker, {
    required Future<bool> Function(String itemKey) onRetryItem,
    required Future<int> Function() onRetryAllFailed,
    required VoidCallback onClearCompleted,
  }) {
    _boundTransferQueueTracker = tracker;
    _onRetryTransferQueueItem = onRetryItem;
    _onRetryAllFailedTransferItems = onRetryAllFailed;
    _onClearCompletedTransferItems = onClearCompleted;
    _syncTransferQueueConnectionState();
    _fallbackTransferQueueNotifier?.value = tracker.notifier.value;
  }

  /// 解绑桥接层传输队列追踪器（仅匹配当前绑定实例才清除，防旧对象覆写）。
  void unbindTransferQueueTracker(SyncTransferQueueTracker tracker) {
    if (!identical(_boundTransferQueueTracker, tracker)) return;
    _boundTransferQueueTracker = null;
    _onRetryTransferQueueItem = null;
    _onRetryAllFailedTransferItems = null;
    _onClearCompletedTransferItems = null;
  }

  void _syncTransferQueueConnectionState() {
    final bound = _boundTransferQueueTracker;
    if (bound == null) return;
    final t = _transport;
    final isLanServerRunning = t is LanRealtimeTransport && t.isServerRunning;
    final lanConnected = t is LanRealtimeTransport && hasLiveConnectedPeer;
    bound.setAutoConnectionState(
      autoDiscoveryActive: isPaired && !isOutboundSyncBlocked && isLanServerRunning,
      autoConnectedViaLan: isPaired && lanConnected,
    );
    _fallbackTransferQueueNotifier?.value = bound.notifier.value;
  }

  /// 一键重传队列中的指定失败条目（支持保留已有进度继续断点续传）。
  Future<bool> retryTransferQueueItem(String itemKey) async {
    final handler = _onRetryTransferQueueItem;
    if (handler == null) return false;
    return handler(itemKey);
  }

  /// 一键重传队列中全部失败条目，返回本次成功数量。
  Future<int> retryAllFailedTransferItems() async {
    final handler = _onRetryAllFailedTransferItems;
    if (handler == null) return 0;
    return handler();
  }

  /// 清理已完成条目，保持传输明细清爽。
  void clearCompletedTransferItems() {
    _onClearCompletedTransferItems?.call();
  }

  /// 仅用于未装配 `CoupleLibraryBridge` 的 Widget / 单元测试注入传输队列快照。
  @visibleForTesting
  void debugSetTransferQueueSnapshot(SyncTransferQueueSnapshot snapshot) {
    final tracker = _boundTransferQueueTracker;
    if (tracker != null) {
      tracker.setSnapshotDirectlyForTesting(snapshot);
    }
    final fallback = _fallbackTransferQueueNotifier ??=
        ValueNotifier<SyncTransferQueueSnapshot>(snapshot);
    fallback.value = snapshot;
  }
}
