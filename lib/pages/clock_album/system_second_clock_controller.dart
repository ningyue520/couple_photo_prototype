import 'dart:async';

import 'package:flutter/foundation.dart';

import 'clock_album_models.dart';

/// 精确到秒、毫秒级整秒边界对齐的系统实时校时控制器。
///
/// 设计要点：
/// - 严禁使用 `Timer.periodic`，每次触发后动态计算 `(1000 - now.millisecond).clamp(16, 1000)`，
///   消除长时漂移并在系统校时/休眠唤醒后第 1 帧重新锁定整秒边界；
/// - 将时间分拆为 `hourNotifier` / `minuteNotifier` / `secondNotifier` / `dateSnapshotNotifier`
///   4 路独立监听，确保每秒仅局部重绘秒数区域，其余大号数字与背景照片零重建；
/// - 所有生命周期操作（[start]、[pause]、[syncNow]、[dispose]）均幂等且防释放后写入。
class SystemSecondClockController {
  SystemSecondClockController({
    DateTime Function()? clock,
    bool autoStart = false,
    bool perSecond = true,
  }) : _clock = clock ?? DateTime.now {
    _perSecond = perSecond;
    final DateTime initial = _clock();
    _currentDateTime = initial;
    hourNotifier = ValueNotifier<int>(initial.hour);
    minuteNotifier = ValueNotifier<int>(initial.minute);
    hourMinuteNotifier = ValueNotifier<int>(initial.hour * 60 + initial.minute);
    secondNotifier = ValueNotifier<int>(initial.second);
    dateSnapshotNotifier = ValueNotifier<ClockDateSnapshot>(
      ClockDateSnapshot.fromDateTime(initial),
    );
    if (autoStart) {
      start();
    }
  }

  final DateTime Function() _clock;

  /// 小时监听（`0..23`，每小时仅通知 1 次）。
  late final ValueNotifier<int> hourNotifier;

  /// 分钟监听（`0..59`，每分钟仅通知 1 次，同时驱动整分防烧屏微移）。
  late final ValueNotifier<int> minuteNotifier;

  /// 原子「时+分」合路监听（`hour * 60 + minute`，范围 `0..1439`）。
  ///
  /// 整点、跨午夜或时间回拨时仅原子通知 1 次，避免同时监听 [hourNotifier] 与
  /// [minuteNotifier] 的表盘在单次跳变中重入两次而丢失小时列波浪动画。
  late final ValueNotifier<int> hourMinuteNotifier;

  /// 秒数监听（`0..59`，整秒边界精准跳变）。
  late final ValueNotifier<int> secondNotifier;

  /// 公历、星期、离线农历与夜间护眼时段快照（仅日期或护眼窗口跨界时刷新）。
  late final ValueNotifier<ClockDateSnapshot> dateSnapshotNotifier;

  Timer? _timer;
  late DateTime _currentDateTime;
  int? _lastScheduledDelayMs;
  int _scheduleEpoch = 0;
  late bool _perSecond;
  bool _paused = true;
  bool _disposed = false;

  /// 是否处于逐秒校时模式；关闭后切换为整分边界调度（唤醒频率降低 60×）。
  bool get perSecond => _perSecond;

  /// 最近一次单次边界调度的毫秒延时（供单测精确断言零漂移对齐与分钟级省电调度）。
  int? get lastScheduledDelayMs => _lastScheduledDelayMs;

  /// 当前是否存在活跃的下一边界定时器。
  bool get isTimerActive => !_disposed && (_timer?.isActive ?? false);

  /// 当前是否处于暂停态（暂停态下零后台唤醒）。
  bool get isPaused => _paused;

  /// 控制器是否已释放。
  bool get isDisposed => _disposed;

  /// 最近一次发布的时间快照。
  DateTime get currentDateTime => _currentDateTime;

  /// 动态切换逐秒 / 分钟级调度粒度：
  /// - `enabled == false`：对齐下一整分边界 `(60 - now.second) * 1000 - now.millisecond`；
  /// - `enabled == true`：运行态下立即执行 [syncNow] 校准当前秒并恢复整秒边界调度；
  /// - 暂停态仅记录策略，不唤醒定时器。
  void setPerSecond(bool enabled) {
    if (_disposed || _perSecond == enabled) return;
    _perSecond = enabled;
    if (_paused) return;
    if (enabled) {
      syncNow();
    } else {
      _scheduleNextTick();
    }
  }

  /// 启动边界同步（幂等；已启动且定时器活跃时直接返回）。
  void start() {
    if (_disposed) return;
    if (!_paused && (_timer?.isActive ?? false)) return;
    _paused = false;
    _scheduleNextTick();
  }

  /// 暂停同步并立即取消定时器（后台 0 唤醒、0 耗电；幂等）。
  void pause() {
    if (_disposed) return;
    _scheduleEpoch++;
    _paused = true;
    _timer?.cancel();
    _timer = null;
  }

  /// 立即以当前系统时间刷新全部监听并重新对齐下一边界。
  ///
  /// 适用于前后台切回、熄屏唤醒、切回显示秒数或系统修改时间/时区后的瞬时校准。
  void syncNow() {
    if (_disposed) return;
    _paused = false;
    _scheduleNextTick();
  }

  /// 永久停止定时器并释放全部 [ValueNotifier]（幂等安全）。
  void dispose() {
    if (_disposed) return;
    _scheduleEpoch++;
    _disposed = true;
    _paused = true;
    _timer?.cancel();
    _timer = null;
    hourNotifier.dispose();
    minuteNotifier.dispose();
    hourMinuteNotifier.dispose();
    secondNotifier.dispose();
    dateSnapshotNotifier.dispose();
  }

  void _scheduleNextTick() {
    final int epoch = ++_scheduleEpoch;
    _timer?.cancel();
    _timer = null;
    if (_disposed || _paused) return;

    final DateTime now = _clock();
    _publish(now);
    // 若任意 listener 回调内同步重入了 syncNow / pause / dispose / setPerSecond，旧 epoch 立即让位。
    if (_disposed || _paused || epoch != _scheduleEpoch) return;

    final int delayMs = _perSecond
        ? (1000 - now.millisecond).clamp(16, 1000)
        : ((60 - now.second) * 1000 - now.millisecond).clamp(16, 60000);
    _lastScheduledDelayMs = delayMs;
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: delayMs), _scheduleNextTick);
  }

  void _publish(DateTime now) {
    if (_disposed) return;
    _currentDateTime = now;

    if (hourNotifier.value != now.hour) {
      hourNotifier.value = now.hour;
    }
    if (_disposed) return;

    if (minuteNotifier.value != now.minute) {
      minuteNotifier.value = now.minute;
    }
    if (_disposed) return;

    final int nextHourMinute = now.hour * 60 + now.minute;
    if (hourMinuteNotifier.value != nextHourMinute) {
      hourMinuteNotifier.value = nextHourMinute;
    }
    if (_disposed) return;

    if (secondNotifier.value != now.second) {
      secondNotifier.value = now.second;
    }
    if (_disposed) return;

    final String nextDateKey = ClockDateSnapshot.formatDateKey(now);
    final bool nextNightCare = ClockDateSnapshot.isNightCareAt(now);
    final ClockDateSnapshot current = dateSnapshotNotifier.value;
    if (current.dateKey != nextDateKey ||
        current.isNightCareWindow != nextNightCare) {
      dateSnapshotNotifier.value = ClockDateSnapshot.fromDateTime(now);
    }
  }
}
