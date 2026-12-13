import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'render_perf_governor.dart';

/// V12.0 M2 (`P-03`) 循环动画休眠守卫：
/// - 统一收敛「退后台 + 路由被遮挡 (`!TickerMode` / `!ModalRoute.isCurrent`) + 减弱动效 + 静止超时 5 秒」四重停表闸门；
/// - 确保 `.repeat()` 呼吸、流光、波纹动画绝不在不可见或长驻静止态持续空转消耗 GPU/电量；
/// - 调用方在交互或需要重新展示流光时调用 [poke] 即可瞬间唤醒。
class AmbientRepeatGuard with WidgetsBindingObserver {
  AmbientRepeatGuard({
    required this.onPlaybackAllowedChanged,
    this.idleTimeout = const Duration(seconds: 5),
  }) {
    WidgetsBinding.instance.addObserver(this);
    RenderPerfGovernor.instance.isAppInForegroundListenable.addListener(
      _onGovernorForegroundChanged,
    );
    _appForeground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  final ValueChanged<bool> onPlaybackAllowedChanged;
  final Duration? idleTimeout;

  bool _disposed = false;
  bool _appForeground = true;
  bool _dependenciesActive = true;
  bool _externalEnabled = true;
  bool _idleAsleep = false;
  bool _lastAllowed = false;
  bool _hasSyncedOnce = false;
  Timer? _idleTimer;

  bool get isPlaybackAllowed => _lastAllowed;
  bool get isIdleAsleep => _idleAsleep;

  void _onGovernorForegroundChanged() {
    if (_disposed) return;
    _recompute();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    final bool nextForeground = state == AppLifecycleState.resumed;
    if (nextForeground != _appForeground) {
      _appForeground = nextForeground;
      if (nextForeground) {
        _idleAsleep = false;
      }
      _recompute();
    }
  }

  /// 更新依赖上下文（推荐在 State.didChangeDependencies 调用）。
  void updateFromContext(BuildContext context, {bool externalEnabled = true}) {
    if (_disposed) return;
    final bool prevDepsActive = _dependenciesActive;
    final bool tickerEnabled = TickerMode.valuesOf(context).enabled;
    final bool routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    _dependenciesActive = tickerEnabled && routeCurrent && !reduceMotion;
    _externalEnabled = externalEnabled;
    if (!prevDepsActive && _dependenciesActive) {
      _idleAsleep = false;
    }
    _recompute();
  }

  /// 仅更新外部业务开关（如录音态、展示态变更）。
  void setExternalEnabled(bool enabled) {
    if (_disposed || _externalEnabled == enabled) return;
    _externalEnabled = enabled;
    if (enabled) {
      _idleAsleep = false;
    }
    _recompute();
  }

  /// 用户产生交互或画面重新活跃时唤醒动画并重置静止休眠计时器。
  void poke() {
    if (_disposed) return;
    _idleAsleep = false;
    _recompute(restartIdleTimer: true);
  }

  void _recompute({bool restartIdleTimer = false}) {
    if (_disposed) return;
    final bool governorForeground =
        RenderPerfGovernor.instance.isAppInForeground;
    final bool baseActive =
        _appForeground &&
        governorForeground &&
        _dependenciesActive &&
        _externalEnabled;

    if (!baseActive) {
      _idleTimer?.cancel();
      _idleTimer = null;
      if (!_hasSyncedOnce || _lastAllowed) {
        _hasSyncedOnce = true;
        _lastAllowed = false;
        onPlaybackAllowedChanged(false);
      }
      return;
    }

    final bool nextAllowed = !_idleAsleep;
    if (nextAllowed && (restartIdleTimer || _idleTimer == null)) {
      _armIdleTimer();
    }
    if (!_hasSyncedOnce || nextAllowed != _lastAllowed) {
      _hasSyncedOnce = true;
      _lastAllowed = nextAllowed;
      onPlaybackAllowedChanged(nextAllowed);
    }
  }

  void _armIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = null;
    final timeout = idleTimeout;
    if (timeout == null || timeout <= Duration.zero || _disposed) {
      return;
    }
    _idleTimer = Timer(timeout, () {
      _idleTimer = null;
      if (_disposed) return;
      _idleAsleep = true;
      _recompute();
    });
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _idleTimer?.cancel();
    _idleTimer = null;
    WidgetsBinding.instance.removeObserver(this);
    RenderPerfGovernor.instance.isAppInForegroundListenable.removeListener(
      _onGovernorForegroundChanged,
    );
  }
}
