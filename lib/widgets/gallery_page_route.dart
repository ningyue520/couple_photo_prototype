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
    final double rawIn = animation.value.clamp(0.0, 1.0);
    final double rawOut = secondaryAnimation.value.clamp(0.0, 1.0);

    // 稳态直出，避免额外合成层与变换节点开销
    if (rawIn >= 0.999 && rawOut <= 0.001) {
      return child;
    }

    if (reduceMotion) {
      if (rawIn >= 0.999) {
        return child;
      }
      final bool isReversing = animation.status == AnimationStatus.reverse ||
          animation.status == AnimationStatus.dismissed;
      final double fadeMs =
          AppMotion.reducedMotionFade.inMilliseconds.toDouble();
      final double opacity;
      if (!isReversing) {
        final double inRatio =
            (fadeMs / transitionDuration.inMilliseconds).clamp(0.1, 1.0);
        opacity = (rawIn / inRatio).clamp(0.0, 1.0);
      } else {
        final double outRatio =
            (fadeMs / reverseTransitionDuration.inMilliseconds).clamp(0.1, 1.0);
        opacity = ((rawIn - (1.0 - outRatio)) / outRatio).clamp(0.0, 1.0);
      }
      return Opacity(opacity: opacity, child: child);
    }

    Widget page = child;

    // 当上方推入新页面时，本页同步微缩并柔和暗化退居后景
    if (rawOut > 0.001) {
      final double exitT = AppMotion.switchCurve.transform(rawOut);
      final double backScale = 1.0 - 0.03 * exitT;
      final double dimAlpha = (0.14 * exitT).clamp(0.0, 0.14);
      page = Transform.scale(
        scale: backScale,
        alignment: Alignment.center,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            page,
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: dimAlpha),
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (rawIn >= 0.999) {
      return page;
    }

    final double enterT = AppMotion.switchCurve.transform(rawIn);
    final double enterScale = 0.965 + 0.035 * enterT;
    final double translateY = 18.0 * (1.0 - enterT);
    final double backdropDimAlpha = (0.14 * enterT).clamp(0.0, 0.14);

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // 为未自带 GalleryPageRoute 的首页背景提供柔和景深暗化承接层
        Positioned.fill(
          child: IgnorePointer(
            child: ColoredBox(
              color: Colors.black.withValues(alpha: backdropDimAlpha),
            ),
          ),
        ),
        Opacity(
          opacity: enterT.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0.0, translateY),
            child: Transform.scale(
              scale: enterScale,
              alignment: Alignment.center,
              child: page,
            ),
          ),
        ),
      ],
    );
  }
}
