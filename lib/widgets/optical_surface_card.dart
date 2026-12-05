import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// 微距光学顶缘受光细边叠加层：
/// 通过 `CustomPaint(foregroundPainter: ...)` 仅在圆角卡片内侧顶弧绘极细横向渐变受光高光，
/// 零布局开销、零 `ClipPath`，为纯色浮卡建立克制的光学物理边缘层次。
class OpticalRimOverlay extends StatelessWidget {
  const OpticalRimOverlay({
    super.key,
    required this.theme,
    required this.borderRadius,
    required this.child,
    this.strokeWidth = 0.65,
    this.inset = 0.0,
    this.enabled = true,
  });

  final AdaptivePhotoTheme theme;
  final double borderRadius;
  final Widget child;
  final double strokeWidth;
  final double inset;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled || strokeWidth <= 0) {
      return child;
    }
    return CustomPaint(
      foregroundPainter: _OpticalTopRimPainter(
        specularColor: theme.topSpecularColor,
        borderRadius: borderRadius,
        strokeWidth: strokeWidth,
        extraInset: inset,
      ),
      child: child,
    );
  }
}

class _OpticalTopRimPainter extends CustomPainter {
  const _OpticalTopRimPainter({
    required this.specularColor,
    required this.borderRadius,
    required this.strokeWidth,
    this.extraInset = 0.0,
  });

  final Color specularColor;
  final double borderRadius;
  final double strokeWidth;
  final double extraInset;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || strokeWidth <= 0 || specularColor.a <= 0.001) {
      return;
    }

    final double safeExtra = extraInset.isFinite && extraInset > 0 ? extraInset : 0.0;
    final inset = safeExtra + strokeWidth * 0.5;
    final innerWidth = size.width - inset * 2;
    final innerHeight = size.height - inset * 2;
    if (innerWidth <= 1.0 || innerHeight <= 1.0) {
      return;
    }

    final double adjustedRadius = borderRadius.isFinite
        ? math.max(0.0, borderRadius - safeExtra)
        : 0.0;
    final double safeRadius = adjustedRadius > 0
        ? math.min(adjustedRadius, math.min(innerWidth * 0.5, innerHeight * 0.5))
        : 0.0;

    final path = Path();
    if (safeRadius > 0.5) {
      // 从左上圆角左侧切点沿顶弧滑过顶边至右上圆角右侧切点，由横向渐变在两侧自然渐隐。
      path.moveTo(inset, inset + safeRadius);
      path.arcTo(
        Rect.fromLTWH(inset, inset, safeRadius * 2, safeRadius * 2),
        math.pi,
        math.pi * 0.5,
        false,
      );
      path.lineTo(size.width - inset - safeRadius, inset);
      path.arcTo(
        Rect.fromLTWH(
          size.width - inset - safeRadius * 2,
          inset,
          safeRadius * 2,
          safeRadius * 2,
        ),
        -math.pi * 0.5,
        math.pi * 0.5,
        false,
      );
    } else {
      path.moveTo(inset, inset);
      path.lineTo(size.width - inset, inset);
    }

    final shaderBounds = Rect.fromLTWH(
      0,
      0,
      size.width,
      math.max(safeRadius + strokeWidth * 2, 2.0),
    );

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: <Color>[
          specularColor.withValues(alpha: 0.0),
          specularColor,
          specularColor,
          specularColor.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.16, 0.84, 1.0],
      ).createShader(shaderBounds);

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _OpticalTopRimPainter oldDelegate) {
    return oldDelegate.specularColor != specularColor ||
        oldDelegate.borderRadius != borderRadius ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.extraInset != extraInset;
  }
}

/// 微距光学纯色浮卡便捷封装：
/// 整合低饱和纯色底面、0.6px 细描边、双层柔光环境影与顶缘微距受光细边。
class OpticalSurfaceCard extends StatelessWidget {
  const OpticalSurfaceCard({
    super.key,
    required this.theme,
    required this.child,
    this.borderRadius,
    this.color,
    this.padding,
    this.margin,
    this.compact = false,
    this.elevation = 1.0,
    this.showRim = true,
    this.suppressShadow = false,
    this.rimStrokeWidth = 0.65,
    this.borderWidth,
    this.borderColor,
    this.clipBehavior = Clip.none,
  });

  final AdaptivePhotoTheme theme;
  final Widget child;
  final double? borderRadius;
  final Color? color;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final bool compact;
  final double elevation;
  final bool showRim;
  final bool suppressShadow;
  final double rimStrokeWidth;
  final double? borderWidth;
  final Color? borderColor;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ?? theme.cardRadius;
    final resolvedBorderWidth = borderWidth ?? theme.cardBorderWidth;
    final resolvedBorderColor = borderColor ?? theme.cardBorderColor;
    final content = padding == null
        ? child
        : Padding(padding: padding!, child: child);

    return Container(
      margin: margin,
      clipBehavior: clipBehavior,
      decoration: BoxDecoration(
        color: color ?? theme.cardSurfaceBg,
        borderRadius: BorderRadius.circular(radius),
        border: resolvedBorderWidth > 0
            ? Border.all(
                color: resolvedBorderColor,
                width: resolvedBorderWidth,
              )
            : null,
        boxShadow: suppressShadow
            ? const <BoxShadow>[]
            : theme.opticalCardShadows(
                compact: compact,
                elevation: elevation,
              ),
      ),
      child: OpticalRimOverlay(
        theme: theme,
        borderRadius: math.max(0.0, radius - resolvedBorderWidth),
        strokeWidth: rimStrokeWidth,
        enabled: showRim,
        child: content,
      ),
    );
  }
}
