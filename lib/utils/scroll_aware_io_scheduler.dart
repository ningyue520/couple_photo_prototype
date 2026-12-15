import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../services/photo_warmup_service.dart';

/// V12.0 M2 (`P-09`) 滑动优先的 I/O 避让调度器：
/// - 列表快速滚动或手势/转场进行期间，自动挂起低优后台写盘、桌面小组件快照同步与视觉索引任务；
/// - 相同 `key` 的多次变更合并保留最新任务，待滚动完全停稳 `settleDelay`（默认 400ms）后顺序执行；
/// - 支持 `flushPendingNow()`（用于应用退后台、显式刷盘、备份前或测试）立即零等待落盘。
class ScrollAwareIoScheduler {
  ScrollAwareIoScheduler._() {
    PhotoWarmupService.scrollVelocityTierListenable.addListener(
      _onScrollTierChanged,
    );
  }

  static final ScrollAwareIoScheduler instance = ScrollAwareIoScheduler._();
  static const Duration defaultSettleDelay = Duration(milliseconds: 400);

  final LinkedHashMap<
    String,
    ({Future<void> Function() task, bool retryOnFailure})
  >
  _pendingTasks =
      LinkedHashMap<
        String,
        ({Future<void> Function() task, bool retryOnFailure})
      >();
  Timer? _settleTimer;
  int _busyLeaseCount = 0;
  Duration _currentSettleDelay = defaultSettleDelay;
  bool _flushing = false;
  Future<void>? _activeFlushFuture;

  /// 当前是否处于用户交互/滑动忙碌态。
  final _busy = ValueNotifier<bool>(false);
  ValueListenable<bool> get busyListenable => _busy;

  bool get isBusy =>
      _busyLeaseCount > 0 ||
      PhotoWarmupService.currentScrollVelocityTier != ScrollVelocityTier.idle;

  int get pendingCount => _pendingTasks.length;

  bool hasPending(String key) => _pendingTasks.containsKey(key);

  /// 显式声明进入滑动/转场等高帧率敏感交互期，返回释放句柄。
  VoidCallback beginBusyInteraction() {
    _busyLeaseCount += 1;
    _busy.value = true;
    _cancelSettleTimer();
    var released = false;
    return () {
      if (released) return;
      released = true;
      endBusyInteraction();
    };
  }

  void endBusyInteraction() {
    if (_busyLeaseCount > 0) {
      _busyLeaseCount -= 1;
    }
    _onScrollTierChanged();
  }

  /// 登记可延后至滑动停稳后执行的低优 I/O 任务（同 `key` 任务合并）。
  void scheduleDeferred(
    String key,
    Future<void> Function() task, {
    Duration settleDelay = defaultSettleDelay,
    bool retryOnFailure = false,
  }) {
    final cleanKey = key.trim();
    if (cleanKey.isEmpty) return;
    _pendingTasks.remove(cleanKey);
    _pendingTasks[cleanKey] = (task: task, retryOnFailure: retryOnFailure);
    _currentSettleDelay = settleDelay;
    if (isBusy) {
      _cancelSettleTimer();
      return;
    }
    _armSettleTimer(settleDelay);
  }

  void cancel(String key) {
    _pendingTasks.remove(key.trim());
    if (_pendingTasks.isEmpty) {
      _cancelSettleTimer();
    }
  }

  /// 立即执行全部挂起任务（退后台、显式刷盘、备份导出前使用）；
  /// 并发调用共享同一次排空 Future，确保写入确认后才返回。
  Future<void> flushPendingNow() {
    _cancelSettleTimer();
    final existing = _activeFlushFuture;
    if (existing != null) {
      return existing;
    }
    if (_pendingTasks.isEmpty) {
      return Future<void>.value();
    }
    late final Future<void> managed;
    managed = _drainPendingTasks().whenComplete(() {
      if (identical(_activeFlushFuture, managed)) {
        _activeFlushFuture = null;
      }
    });
    _activeFlushFuture = managed;
    return managed;
  }

  Future<void> _drainPendingTasks() async {
    if (_flushing) return;
    _flushing = true;
    final failedToRetry =
        <String, ({Future<void> Function() task, bool retryOnFailure})>{};
    try {
      while (_pendingTasks.isNotEmpty) {
        final keys = _pendingTasks.keys.toList(growable: false);
        for (final key in keys) {
          final entry = _pendingTasks.remove(key);
          if (entry == null) continue;
          try {
            await entry.task();
            failedToRetry.remove(key);
          } catch (_) {
            // 低优后台 I/O 任务异常自包含，绝不阻塞队列中后续任务；
            // 标记 `retryOnFailure` 的任务保留待下轮重试。
            if (entry.retryOnFailure && !_pendingTasks.containsKey(key)) {
              failedToRetry[key] = entry;
            }
          }
        }
      }
      if (failedToRetry.isNotEmpty) {
        for (final entry in failedToRetry.entries) {
          _pendingTasks.putIfAbsent(entry.key, () => entry.value);
        }
        if (!isBusy && _pendingTasks.isNotEmpty) {
          _armSettleTimer(_currentSettleDelay);
        }
      }
    } finally {
      _flushing = false;
    }
  }

  void _onScrollTierChanged() {
    _busy.value = isBusy;
    if (isBusy) {
      _cancelSettleTimer();
      return;
    }
    if (_pendingTasks.isNotEmpty) {
      _armSettleTimer(_currentSettleDelay);
    }
  }

  void _armSettleTimer(Duration delay) {
    _cancelSettleTimer();
    if (delay <= Duration.zero) {
      unawaited(flushPendingNow());
      return;
    }
    _settleTimer = Timer(delay, () {
      _settleTimer = null;
      if (isBusy) return;
      unawaited(flushPendingNow());
    });
  }

  void _cancelSettleTimer() {
    _settleTimer?.cancel();
    _settleTimer = null;
  }

  @visibleForTesting
  void resetForTesting() {
    _cancelSettleTimer();
    _pendingTasks.clear();
    _busyLeaseCount = 0;
    _busy.value = isBusy;
    _flushing = false;
    _activeFlushFuture = null;
    _currentSettleDelay = defaultSettleDelay;
  }
}
