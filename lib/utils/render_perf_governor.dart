import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../services/photo_warmup_service.dart';
import 'scroll_aware_io_scheduler.dart';

/// V12.0 M2 (`P-03`) 渲染性能总控（Render Performance Governor）：
/// - 联动列表滑动速度与页面转场租约，在高速滚动或路由转场期自动抑制高开销离屏 `BackdropFilter`，
///   落地后无感恢复，守住 120Hz GPU `<= 8.33ms` 帧预算；
/// - 统一广播前后台状态 `isAppInForegroundListenable`，驱动全站 `.repeat()` 循环动画后台停表休眠。
class RenderPerfGovernor {
  RenderPerfGovernor._() {
    PhotoWarmupService.scrollVelocityTierListenable.addListener(
      _recomputeSuppressHeavyBlur,
    );
  }

  static final RenderPerfGovernor instance = RenderPerfGovernor._();

  final ValueNotifier<bool> _suppressHeavyBlurNotifier = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<bool> _isAppInForegroundNotifier = ValueNotifier<bool>(
    true,
  );

  int _transitionLeaseCount = 0;

  /// 当前是否应当抑制重型离屏 `BackdropFilter`（滚动中或转场中返回 `true`）。
  ValueListenable<bool> get suppressHeavyBlurListenable =>
      _suppressHeavyBlurNotifier;

  bool get shouldSuppressHeavyBlur => _suppressHeavyBlurNotifier.value;

  /// 应用是否处于前台活跃态（退后台时置为 `false`，供所有循环动画即时停表）。
  ValueListenable<bool> get isAppInForegroundListenable =>
      _isAppInForegroundNotifier;

  bool get isAppInForeground => _isAppInForegroundNotifier.value;

  int get activeTransitionCount => _transitionLeaseCount;

  /// 开始一个转场或手势拖动租约，期间暂停高开销模糊采样。
  VoidCallback beginTransition() {
    _transitionLeaseCount += 1;
    _recomputeSuppressHeavyBlur();
    var released = false;
    return () {
      if (released) return;
      released = true;
      endTransition();
    };
  }

  void endTransition() {
    if (_transitionLeaseCount > 0) {
      _transitionLeaseCount -= 1;
    }
    _recomputeSuppressHeavyBlur();
  }

  void setAppInForeground(bool inForeground) {
    if (_isAppInForegroundNotifier.value != inForeground) {
      _isAppInForegroundNotifier.value = inForeground;
    }
  }

  void _recomputeSuppressHeavyBlur() {
    final bool scrolling =
        PhotoWarmupService.scrollVelocityTierListenable.value !=
        ScrollVelocityTier.idle;
    final bool next = scrolling || _transitionLeaseCount > 0;
    if (_suppressHeavyBlurNotifier.value != next) {
      _suppressHeavyBlurNotifier.value = next;
    }
  }

  @visibleForTesting
  void resetForTesting() {
    _transitionLeaseCount = 0;
    _isAppInForegroundNotifier.value = true;
    PhotoWarmupService.resetScrollVelocityForTesting();
    _recomputeSuppressHeavyBlur();
  }
}

/// V12.0 M2 (`P-03`) 真实路由转场性能观察器：
/// - 挂载至 `MaterialApp.navigatorObservers`，在 push/pop/replace/手势返回期间自动申请转场模糊抑制租约
///   与 I/O 避让租约，并在动画完结、路由移除或安全兜底超时后幂等归还，保障 120Hz 转场不掉帧。
class RenderPerfTransitionObserver extends NavigatorObserver {
  RenderPerfTransitionObserver({
    this.fallbackMaxDuration = const Duration(milliseconds: 1200),
  });

  final Duration fallbackMaxDuration;
  final Map<Route<dynamic>, _RouteTransitionLeaseHandle> _activeRouteLeases =
      <Route<dynamic>, _RouteTransitionLeaseHandle>{};
  final Map<
    Route<dynamic>,
    ({Animation<double> animation, AnimationStatusListener listener})
  >
  _pendingWatchers =
      <
        Route<dynamic>,
        ({Animation<double> animation, AnimationStatusListener listener})
      >{};
  VoidCallback? _gestureTransitionLease;
  VoidCallback? _gestureIoLease;

  void _clearPendingWatcher(Route<dynamic> route) {
    final existing = _pendingWatchers.remove(route);
    if (existing == null) return;
    try {
      existing.animation.removeStatusListener(existing.listener);
    } catch (_) {}
  }

  void _acquireForRoute(Route<dynamic>? route) {
    if (route is! TransitionRoute<dynamic>) return;
    final animation = route.animation;
    if (animation == null) return;
    final bool isOffstage = route is ModalRoute<dynamic> && route.offstage;
    final status = animation.status;
    if (status == AnimationStatus.completed && !isOffstage) {
      _clearPendingWatcher(route);
      return;
    }
    if (status == AnimationStatus.dismissed || isOffstage) {
      if (!route.isActive ||
          _activeRouteLeases.containsKey(route) ||
          _pendingWatchers.containsKey(route)) {
        return;
      }
      late AnimationStatusListener pendingListener;
      pendingListener = (AnimationStatus nextStatus) {
        final bool stillOffstage =
            route is ModalRoute<dynamic> && route.offstage;
        if (!stillOffstage &&
            (nextStatus == AnimationStatus.forward ||
                nextStatus == AnimationStatus.reverse)) {
          _clearPendingWatcher(route);
          _acquireForRoute(route);
        } else if ((!stillOffstage && nextStatus == AnimationStatus.completed) ||
            !route.isActive) {
          _clearPendingWatcher(route);
        }
      };
      _pendingWatchers[route] = (
        animation: animation,
        listener: pendingListener,
      );
      animation.addStatusListener(pendingListener);
      return;
    }
    _clearPendingWatcher(route);
    if (_activeRouteLeases.containsKey(route)) return;

    final transitionLease = RenderPerfGovernor.instance.beginTransition();
    final ioLease = ScrollAwareIoScheduler.instance.beginBusyInteraction();
    late final _RouteTransitionLeaseHandle handle;

    void releaseOnce() {
      final existing = _activeRouteLeases.remove(route);
      if (!identical(existing, handle)) return;
      handle.release();
    }

    void onStatus(AnimationStatus nextStatus) {
      // HeroController 首帧测量期间会把目标页短暂置为 offstage，期间 ProxyAnimation
      // 会切至 kAlwaysCompleteAnimation 广播虚假 completed；仅当在台前才释放租约。
      if (route is ModalRoute<dynamic> && route.offstage) {
        return;
      }
      if (nextStatus == AnimationStatus.completed ||
          nextStatus == AnimationStatus.dismissed) {
        releaseOnce();
      }
    }

    final timer = Timer(fallbackMaxDuration, releaseOnce);
    handle = _RouteTransitionLeaseHandle(
      animation: animation,
      onStatus: onStatus,
      timer: timer,
      releaseTransition: transitionLease,
      releaseIo: ioLease,
    );
    _activeRouteLeases[route] = handle;
    animation.addStatusListener(onStatus);
  }

  void _releaseForRoute(Route<dynamic>? route) {
    if (route == null) return;
    _clearPendingWatcher(route);
    final existing = _activeRouteLeases.remove(route);
    existing?.release();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    _acquireForRoute(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    _acquireForRoute(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    _releaseForRoute(oldRoute);
    _acquireForRoute(newRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    _releaseForRoute(route);
  }

  @override
  void didStartUserGesture(
    Route<dynamic> route,
    Route<dynamic>? previousRoute,
  ) {
    super.didStartUserGesture(route, previousRoute);
    _gestureTransitionLease ??= RenderPerfGovernor.instance.beginTransition();
    _gestureIoLease ??= ScrollAwareIoScheduler.instance.beginBusyInteraction();
  }

  @override
  void didStopUserGesture() {
    super.didStopUserGesture();
    _gestureTransitionLease?.call();
    _gestureTransitionLease = null;
    _gestureIoLease?.call();
    _gestureIoLease = null;
  }

  void dispose() {
    for (final entry in _pendingWatchers.values.toList(growable: false)) {
      try {
        entry.animation.removeStatusListener(entry.listener);
      } catch (_) {}
    }
    _pendingWatchers.clear();
    final handles = _activeRouteLeases.values.toList(growable: false);
    _activeRouteLeases.clear();
    for (final handle in handles) {
      handle.release();
    }
    _gestureTransitionLease?.call();
    _gestureTransitionLease = null;
    _gestureIoLease?.call();
    _gestureIoLease = null;
  }
}

class _RouteTransitionLeaseHandle {
  _RouteTransitionLeaseHandle({
    required this.animation,
    required this.onStatus,
    required this.timer,
    required this.releaseTransition,
    required this.releaseIo,
  });

  final Animation<double> animation;
  final AnimationStatusListener onStatus;
  final Timer timer;
  final VoidCallback releaseTransition;
  final VoidCallback releaseIo;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    timer.cancel();
    try {
      animation.removeStatusListener(onStatus);
    } catch (_) {}
    releaseTransition();
    releaseIo();
  }
}
