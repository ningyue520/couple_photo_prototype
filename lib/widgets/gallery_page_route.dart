import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../services/haptics_service.dart';
import '../theme/app_motion.dart';

/// 首页进相册与二级画廊页专用的二代可中断边缘跟手滑返路由（V10.0）：
/// - 正常进场：柔光景深 `scale 0.972 → 1.0` + `translateY 2.5% → 0` + `opacity 0 → 1`，
///   同时后方页面微缩并柔和暗化；
/// - 二代可中断左边缘跟手滑返：从屏幕左缘 `<= 28dp` 向右拖出即可 1:1 跟手滑返，
///   底层页面以视差滑出并平滑还原亮度；松手由临界阻尼 `SpringSimulation` 承接速度矢量
///   决策返回或回正；弹簧滑行半途再次触控可瞬间打断并重新接管拖拽；
/// - 全程恒定单子树结构（不随拖拽切换父节点），确保页面 `State` 与滚动位置 100% 零丢失；
/// - 减弱动态效果（`AppMotion.reduceMotionOf`）：自动降级为纯淡入淡出。
class GalleryPageRoute<T> extends PageRoute<T> {
  GalleryPageRoute({
    required this.builder,
    super.settings,
    this.maintainState = true,
    this.enableSwipeBack = true,
  });

  final WidgetBuilder builder;

  @override
  final bool maintainState;

  /// 是否允许左边缘跟手滑返（默认开启，首页首个路由自动跳过）。
  final bool enableSwipeBack;

  @override
  bool get opaque => true;

  @override
  bool get barrierDismissible => false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  /// 边缘滑返临界/轻微过阻尼弹簧（ζ = 40 / (2 * sqrt(360)) ≈ 1.054 > 1.0，单调零过冲）。
  static const SpringDescription _swipeSettleSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 40.0,
  );

  static const Tolerance _swipeSpringTolerance = Tolerance(
    distance: 0.002,
    velocity: 0.02,
  );

  bool get _isReduceMotion {
    final nav = navigator;
    if (nav == null || !nav.mounted) {
      return false;
    }
    return AppMotion.reduceMotionOf(nav.context) ||
        ui
            .PlatformDispatcher
            .instance
            .accessibilityFeatures
            .disableAnimations;
  }

  @override
  Duration get transitionDuration => _isReduceMotion
      ? AppMotion.reducedMotionFade
      : const Duration(milliseconds: 320);

  @override
  Duration get reverseTransitionDuration => _isReduceMotion
      ? AppMotion.reducedMotionFade
      : const Duration(milliseconds: 280);

  /// 标记当前路由是否正处于跟手左边缘滑返（包含松手后的弹簧决策阶段）。
  final ValueNotifier<bool> _interactiveSwipeActive = ValueNotifier<bool>(false);
  bool _userGestureStarted = false;
  bool _isDisposed = false;
  int _settleToken = 0;
  VoidCallback? _activeEarlyPopListener;
  Animation<double>? _cachedPrimaryAnimation;
  Animation<double>? _cachedSecondaryAnimation;
  Listenable? _mergedTransitionListenable;

  bool get isInteractiveSwipeActive => _interactiveSwipeActive.value;

  Listenable _transitionListenableFor(
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    if (_mergedTransitionListenable == null ||
        !identical(_cachedPrimaryAnimation, animation) ||
        !identical(_cachedSecondaryAnimation, secondaryAnimation)) {
      _cachedPrimaryAnimation = animation;
      _cachedSecondaryAnimation = secondaryAnimation;
      _mergedTransitionListenable = Listenable.merge(<Listenable>[
        animation,
        secondaryAnimation,
        _interactiveSwipeActive,
      ]);
    }
    return _mergedTransitionListenable!;
  }

  void _clearEarlyPopListener() {
    final listener = _activeEarlyPopListener;
    if (listener != null) {
      controller?.removeListener(listener);
      _activeEarlyPopListener = null;
    }
  }

  @override
  bool didPop(T? result) {
    // 立即失效未完成的回正/退场弹簧回调，防止外部返回键触发 reverse() 被旧 whenComplete 写 1.0 杀死。
    _settleToken++;
    _clearEarlyPopListener();
    _finishUserGestureIfNeeded();
    return super.didPop(result);
  }

  @override
  void dispose() {
    _isDisposed = true;
    _settleToken++;
    _clearEarlyPopListener();
    _mergedTransitionListenable = null;
    _cachedPrimaryAnimation = null;
    _cachedSecondaryAnimation = null;
    if (_userGestureStarted) {
      _userGestureStarted = false;
      navigator?.didStopUserGesture();
    }
    _interactiveSwipeActive.dispose();
    super.dispose();
  }

  void _startOrInterruptSwipe() {
    if (_isDisposed) return;
    final nav = navigator;
    final ctrl = controller;
    if (nav == null || ctrl == null || isFirst || !isCurrent) return;
    _settleToken++;
    _clearEarlyPopListener();
    if (ctrl.isAnimating) {
      ctrl.stop();
    }
    if (!_userGestureStarted) {
      _userGestureStarted = true;
      nav.didStartUserGesture();
    }
    if (!_interactiveSwipeActive.value) {
      _interactiveSwipeActive.value = true;
    }
  }

  void _updateSwipeDelta(double deltaDx, double routeWidth) {
    if (_isDisposed) return;
    final ctrl = controller;
    if (ctrl == null || routeWidth <= 1.0) return;
    final nextValue = (ctrl.value - deltaDx / routeWidth).clamp(0.0, 1.0);
    ctrl.value = nextValue;
  }

  void _endSwipe(
    double velocityPxPerSec,
    double routeWidth, {
    bool forceCancel = false,
  }) {
    if (_isDisposed) return;
    final nav = navigator;
    final ctrl = controller;
    if (nav == null || ctrl == null || routeWidth <= 1.0) {
      _finishUserGestureIfNeeded();
      return;
    }

    final double dragProgress = 1.0 - ctrl.value;
    final bool shouldPop =
        !forceCancel &&
        (dragProgress >= 0.35 || velocityPxPerSec >= 620.0) &&
        velocityPxPerSec > -380.0;
    final double target = shouldPop ? 0.0 : 1.0;
    final double normalizedVelocity = forceCancel
        ? 0.0
        : (-velocityPxPerSec / routeWidth).clamp(-8.0, 8.0);

    if (shouldPop) {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    }

    _clearEarlyPopListener();
    final int token = ++_settleToken;

    void finalizePop() {
      _clearEarlyPopListener();
      if (_isDisposed || token != _settleToken) {
        return;
      }
      _settleToken++;
      if (ctrl.isAnimating) {
        ctrl.stop();
      }
      final activeNav = navigator;
      if (isCurrent && activeNav != null) {
        if (ctrl.value > 0.0) {
          ctrl.value = 0.0;
        }
        activeNav.pop();
      } else if (isActive) {
        // 路由已不再处于栈顶，跳过 pop 并复位可见性防隐身锁死。
        ctrl.value = 1.0;
      }
      _finishUserGestureIfNeeded();
    }

    if (shouldPop && ctrl.value <= 0.001) {
      finalizePop();
      return;
    }

    if (shouldPop) {
      void earlyPopListener() {
        if (_isDisposed || token != _settleToken) {
          _clearEarlyPopListener();
          return;
        }
        // 高速甩手抵达 0 边界即刻收尾，消除负域拖尾悬空假死。
        if (ctrl.value <= 0.001) {
          finalizePop();
        }
      }

      _activeEarlyPopListener = earlyPopListener;
      ctrl.addListener(earlyPopListener);
    }

    final TickerFuture settleFuture;
    if (_isReduceMotion) {
      settleFuture = ctrl.animateTo(
        target,
        duration: AppMotion.reducedMotionFade,
        curve: Curves.easeOut,
      );
    } else {
      final simulation = SpringSimulation(
        _swipeSettleSpring,
        ctrl.value,
        target,
        normalizedVelocity,
        tolerance: _swipeSpringTolerance,
      );
      settleFuture = ctrl.animateWith(simulation);
    }

    settleFuture.whenComplete(() {
      if (_isDisposed || token != _settleToken) {
        // 半途已被用户再次触摸打断、didPop 或路由已卸载，不执行收尾。
        return;
      }
      if (shouldPop) {
        finalizePop();
      } else {
        ctrl.value = 1.0;
        _finishUserGestureIfNeeded();
      }
    });
  }

  void _cancelSwipe(double routeWidth) {
    _endSwipe(0.0, routeWidth, forceCancel: true);
  }

  void _finishUserGestureIfNeeded() {
    if (_userGestureStarted) {
      _userGestureStarted = false;
      navigator?.didStopUserGesture();
    }
    if (!_isDisposed && _interactiveSwipeActive.value) {
      _interactiveSwipeActive.value = false;
    }
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return builder(context);
  }

  static final Animatable<double> _reduceFadeTween =
      Tween<double>(begin: 0.0, end: 1.0).chain(
        CurveTween(curve: Curves.easeOut),
      );

  static final Animatable<double> _enterFadeTween =
      Tween<double>(begin: 0.0, end: 1.0).chain(
        CurveTween(curve: AppMotion.switchCurve),
      );

  static final Animatable<Offset> _enterSlideTween =
      Tween<Offset>(begin: const Offset(0.0, 0.025), end: Offset.zero).chain(
        CurveTween(curve: AppMotion.switchCurve),
      );

  static final Animatable<double> _enterScaleTween =
      Tween<double>(begin: 0.972, end: 1.0).chain(
        CurveTween(curve: AppMotion.switchCurve),
      );

  static final Animatable<double> _exitScaleTween =
      Tween<double>(begin: 1.0, end: 0.97).chain(
        CurveTween(curve: AppMotion.switchCurve),
      );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Widget isolatedChild = RepaintBoundary(child: child);

    // 恒定单子树：外层常驻监听，内层统一由 AnimatedBuilder 驱动减弱动效纯淡入淡出、
    // 常规景深转场、左边缘跟手滑返与底层视差暗化，全程不切换父级节点、不丢失页面 State。
    final Widget transitioned = AnimatedBuilder(
      animation: _transitionListenableFor(animation, secondaryAnimation),
      builder: (context, inner) {
        final bool swipeActive = _interactiveSwipeActive.value;
        if (reduceMotion) {
          final double reducedOpacity = swipeActive
              ? animation.value.clamp(0.0, 1.0)
              : _reduceFadeTween.evaluate(animation).clamp(0.0, 1.0);
          return FadeTransition(
            opacity: reducedOpacity >= 0.999
                ? const AlwaysStoppedAnimation<double>(1.0)
                : AlwaysStoppedAnimation<double>(reducedOpacity),
            child: inner,
          );
        }

        final double sec = secondaryAnimation.value.clamp(0.0, 1.0);
        final bool userGesture = navigator?.userGestureInProgress ?? false;
        final double backScale = sec <= 0.0005
            ? 1.0
            : (userGesture
                ? (1.0 - 0.032 * sec)
                : _exitScaleTween.evaluate(secondaryAnimation));
        final double backParallaxDx =
            (sec > 0.0005 && userGesture) ? (-0.24 * sec) : 0.0;
        final double dimAlpha =
            sec > 0.0005 ? (userGesture ? 0.16 : 0.10) * sec : 0.0;

        final double fgOpacity = swipeActive
            ? 1.0
            : _enterFadeTween.evaluate(animation).clamp(0.0, 1.0);
        final Offset fgTranslation = swipeActive
            ? Offset((1.0 - animation.value).clamp(0.0, 1.0), 0.0)
            : _enterSlideTween.evaluate(animation);
        final double fgScale = swipeActive
            ? 1.0
            : _enterScaleTween.evaluate(animation);
        final double combinedScale = fgScale * backScale;
        final Offset combinedTranslation = Offset(
          fgTranslation.dx + backParallaxDx,
          fgTranslation.dy,
        );
        final double shadowAlpha = swipeActive
            ? (0.18 * animation.value.clamp(0.0, 1.0))
            : 0.0;

        return FractionalTranslation(
          translation: combinedTranslation,
          child: Transform.scale(
            scale: combinedScale,
            child: FadeTransition(
              opacity: fgOpacity >= 0.999
                  ? const AlwaysStoppedAnimation<double>(1.0)
                  : AlwaysStoppedAnimation<double>(fgOpacity),
              child: Stack(
                fit: StackFit.passthrough,
                clipBehavior: Clip.none,
                children: <Widget>[
                  inner!,
                  if (shadowAlpha > 0.004)
                    Positioned(
                      left: -24,
                      top: 0,
                      bottom: 0,
                      width: 24,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: <Color>[
                                Colors.black.withValues(alpha: 0.0),
                                Colors.black.withValues(
                                  alpha: shadowAlpha * 0.35,
                                ),
                                Colors.black.withValues(alpha: shadowAlpha),
                              ],
                              stops: const <double>[0.0, 0.55, 1.0],
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (dimAlpha > 0.002)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ColoredBox(
                          color: Colors.black.withValues(alpha: dimAlpha),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
      child: isolatedChild,
    );

    if (!enableSwipeBack || isFirst) {
      return transitioned;
    }

    return _InterruptibleEdgeBackScope(
      route: this,
      child: transitioned,
    );
  }

  bool get popDispositionBlocked =>
      popDisposition == RoutePopDisposition.doNotPop;
}

class _InterruptibleEdgeBackScope extends StatefulWidget {
  const _InterruptibleEdgeBackScope({
    required this.route,
    required this.child,
  });

  final GalleryPageRoute<dynamic> route;
  final Widget child;

  @override
  State<_InterruptibleEdgeBackScope> createState() =>
      _InterruptibleEdgeBackScopeState();
}

class _InterruptibleEdgeBackScopeState
    extends State<_InterruptibleEdgeBackScope> {
  static const double _edgeActivationWidth = 28.0;
  static const double _dragStartSlop = 6.0;

  int? _pointerId;
  Offset? _downPosition;
  double _lastGlobalX = 0.0;
  int _lastMoveTimeUs = 0;
  double _velocityPxPerSec = 0.0;
  bool _dragging = false;
  bool _rejected = false;

  void _onPointerDown(PointerDownEvent event) {
    if (!mounted) return;
    final route = widget.route;
    if (!route.isCurrent || route.isFirst || route.popDispositionBlocked) {
      return;
    }
    if (_pointerId != null) {
      // 多指介入且尚未激活滑返时主动让权，避免干扰页内双指缩放。
      if (!_dragging) {
        _rejected = true;
      }
      return;
    }

    final bool midFlightInterrupt = route.isInteractiveSwipeActive;
    final bool inLeftEdge = event.position.dx <= _edgeActivationWidth;
    if (!inLeftEdge && !midFlightInterrupt) return;

    _pointerId = event.pointer;
    _downPosition = event.position;
    _lastGlobalX = event.position.dx;
    _lastMoveTimeUs = event.timeStamp.inMicroseconds;
    _velocityPxPerSec = 0.0;
    _rejected = false;

    if (midFlightInterrupt) {
      // 弹簧回正/返回半途被用户再次触碰：立即打断动画重新接管（内层 AbsorbPointer 阻断误穿透）。
      _dragging = true;
      route._startOrInterruptSwipe();
    } else {
      _dragging = false;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!mounted || event.pointer != _pointerId || _rejected) return;
    final route = widget.route;
    final double width = math.max(1.0, MediaQuery.sizeOf(context).width);

    if (!_dragging) {
      final down = _downPosition;
      if (down == null) return;
      final dx = event.position.dx - down.dx;
      final dy = (event.position.dy - down.dy).abs();
      if (dx <= -_dragStartSlop || (dy > _dragStartSlop && dy >= dx.abs())) {
        _rejected = true;
        return;
      }
      // 要求水平右移显式领先垂直位移，减少与页内纵向滚动和斜向操作冲突。
      if (dx >= _dragStartSlop && dx > dy * 1.35) {
        _dragging = true;
        route._startOrInterruptSwipe();
        route._updateSwipeDelta(dx, width);
        _lastGlobalX = event.position.dx;
        _lastMoveTimeUs = event.timeStamp.inMicroseconds;
      }
      return;
    }

    final double deltaX = event.position.dx - _lastGlobalX;
    final int nowUs = event.timeStamp.inMicroseconds;
    final int dtUs = nowUs - _lastMoveTimeUs;
    if (dtUs > 0) {
      final double instantVel = (deltaX / dtUs) * 1000000.0;
      _velocityPxPerSec = _velocityPxPerSec * 0.45 + instantVel * 0.55;
    }
    _lastGlobalX = event.position.dx;
    _lastMoveTimeUs = nowUs;
    route._updateSwipeDelta(deltaX, width);
  }

  void _onPointerUp(PointerUpEvent event) {
    if (!mounted || event.pointer != _pointerId) return;
    final bool wasDragging = _dragging;
    final double vel = _velocityPxPerSec;
    _resetPointer();
    if (wasDragging) {
      final double width = math.max(1.0, MediaQuery.sizeOf(context).width);
      widget.route._endSwipe(vel, width);
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (!mounted || event.pointer != _pointerId) return;
    final bool wasDragging = _dragging;
    _resetPointer();
    if (wasDragging) {
      final double width = math.max(1.0, MediaQuery.sizeOf(context).width);
      widget.route._cancelSwipe(width);
    }
  }

  @override
  void dispose() {
    _resetPointer();
    super.dispose();
  }

  void _resetPointer() {
    _pointerId = null;
    _downPosition = null;
    _dragging = false;
    _rejected = false;
    _velocityPxPerSec = 0.0;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: ValueListenableBuilder<bool>(
        valueListenable: widget.route._interactiveSwipeActive,
        builder: (context, swipeActive, child) {
          return AbsorbPointer(
            absorbing: swipeActive,
            child: child,
          );
        },
        child: widget.child,
      ),
    );
  }
}
