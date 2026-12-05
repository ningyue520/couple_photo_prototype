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
      final CurvedAnimation fadeAnim = CurvedAnimation(
        parent: animation,
        curve: const Interval(0.0, 0.42, curve: Curves.easeOut),
        reverseCurve: const Interval(0.55, 1.0, curve: Curves.easeIn),
      );
      return FadeTransition(
        opacity: fadeAnim,
        child: isolatedChild,
      );
    }

    final CurvedAnimation enterCurve = CurvedAnimation(
      parent: animation,
      curve: AppMotion.switchCurve,
      reverseCurve: AppMotion.switchCurve.flipped,
    );
    final CurvedAnimation exitCurve = CurvedAnimation(
      parent: secondaryAnimation,
      curve: AppMotion.switchCurve,
      reverseCurve: AppMotion.switchCurve.flipped,
    );

    final Widget backAdjusted = ScaleTransition(
      scale: Tween<double>(begin: 1.0, end: 0.97).animate(exitCurve),
      child: isolatedChild,
    );

    final Widget foreground = FadeTransition(
      opacity: enterCurve,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0.0, 0.025),
          end: Offset.zero,
        ).animate(enterCurve),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.972, end: 1.0).animate(enterCurve),
          child: backAdjusted,
        ),
      ),
    );

    return foreground;
  }
}
