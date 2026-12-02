import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// 随页面下滑进度与手机倾角实时流转的昼夜环境氛围光背景。
class AmbientAuraBackground extends StatelessWidget {
  const AmbientAuraBackground({
    super.key,
    required this.activeColor,
    required this.secondaryColor,
    this.tilt = Offset.zero,
    required this.child,
  });

  final Color activeColor;
  final Color secondaryColor;
  final Offset tilt;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final effectiveTilt = reduceMotion ? Offset.zero : tilt;

    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(begin: AppTheme.pageBg, end: activeColor),
      duration: Duration(milliseconds: reduceMotion ? 120 : 650),
      curve: Curves.easeOutCubic,
      builder: (context, animatedPrimary, _) {
        final primary = animatedPrimary ?? activeColor;
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            const ColoredBox(color: AppTheme.pageBg),
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _AuraPainter(
                    primary: primary,
                    secondary: secondaryColor,
                    tilt: effectiveTilt,
                  ),
                ),
              ),
            ),
            child,
          ],
        );
      },
    );
  }
}

class _AuraPainter extends CustomPainter {
  _AuraPainter({
    required this.primary,
    required this.secondary,
    required this.tilt,
  });

  final Color primary;
  final Color secondary;
  final Offset tilt;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }

    final shiftX = tilt.dx * size.width * 0.06;
    final shiftY = tilt.dy * size.height * 0.04;

    // 顶部主氛围光团
    final topCenter = Offset(size.width * 0.22 + shiftX, size.height * 0.12 + shiftY);
    final topRadius = size.width * 0.85;
    canvas.drawCircle(
      topCenter,
      topRadius,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            primary.withValues(alpha: 0.72),
            primary.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: topCenter, radius: topRadius)),
    );

    // 右侧干枯玫瑰暖光团
    final midCenter = Offset(size.width * 0.86 - shiftX, size.height * 0.44 + shiftY * 0.8);
    final midRadius = size.width * 0.72;
    canvas.drawCircle(
      midCenter,
      midRadius,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            AppTheme.accentRoseSoft.withValues(alpha: 0.68),
            AppTheme.accentRoseSoft.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: midCenter, radius: midRadius)),
    );

    // 底部余韵微光团
    final bottomCenter = Offset(size.width * 0.32 + shiftX * 0.6, size.height * 0.86 - shiftY);
    final bottomRadius = size.width * 0.78;
    canvas.drawCircle(
      bottomCenter,
      bottomRadius,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            secondary.withValues(alpha: 0.56),
            secondary.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: bottomCenter, radius: bottomRadius)),
    );
  }

  @override
  bool shouldRepaint(covariant _AuraPainter oldDelegate) {
    return oldDelegate.primary != primary ||
        oldDelegate.secondary != secondary ||
        oldDelegate.tilt != tilt;
  }
}
