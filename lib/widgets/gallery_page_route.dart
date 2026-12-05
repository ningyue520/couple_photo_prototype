import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';

/// 首页进相册与二级画廊页专用的柔光景深页面路由：
/// - 正常动效：前景进场 `scale 0.965 → 1.0` + `translateY 18dp → 0` + `opacity 0 → 1`；
///   同时通过 `secondaryAnimation` 让后方页面微缩 `1.0 → 0.97` 并柔和暗化（`alpha 0 → 0.14`）；
///   进场期间底层亦以极柔和的遮罩承接首页背景过渡，避免 Hero 错位与双图闪烁。
/// - 减弱动态效果（`AppMotion.reduceMotionOf`）：降级为 `120ms` 纯淡入淡出。
class GalleryPageRoute<T> extends PageRoute<T> {
  GalleryPageRoute({
    required this.builder,
    super.settings,
    this.maintainState = true,
  });

  final WidgetBuilder builder;

  @override
  final bool maintainState;

  @override
  bool get opaque => true;

  @override
  bool get barrierDismissible => false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 320);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 280);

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
        CurveTween(curve: const Interval(0.0, 0.42, curve: Curves.easeOut)),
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

    if (reduceMotion) {
      return FadeTransition(
        opacity: _reduceFadeTween.animate(animation),
        child: isolatedChild,
      );
    }

    final Widget backAdjusted = ScaleTransition(
      scale: _exitScaleTween.animate(secondaryAnimation),
      child: isolatedChild,
    );

    final Widget foreground = FadeTransition(
      opacity: _enterFadeTween.animate(animation),
      child: SlideTransition(
        position: _enterSlideTween.animate(animation),
        child: ScaleTransition(
          scale: _enterScaleTween.animate(animation),
          child: backAdjusted,
        ),
      ),
    );

    return foreground;
  }
}
