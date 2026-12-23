import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../services/sound_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';

/// V6.0 全局触控反馈分级：
/// - [subtle]：高频照片卡与列表项（轻快微压 + 柔和扫光，不爆碎星）；
/// - [ritual]：心动星芒、宝石播片键等核心情绪 CTA（完整折射光环 + 8 颗微碎星）。
enum SpringFeedbackStyle { subtle, ritual }

/// V6 物理弹簧双级光学触控包装器：
/// 1) 90ms 快速下沉 + 临界阻尼物理弹簧回弹；
/// 2) 按 [feedbackStyle] 分级呈现轻扫光或指尖折射光环与碎星；
/// 3) 精准多级触感震动与玻璃轻音。
class SpringPressable extends StatefulWidget {
  const SpringPressable({
    super.key,
    required this.child,
    required this.onTap,
    this.borderRadius = 12.0,
    this.pressedScale,
    this.enableHaptics = true,
    this.hapticCue = 'light_tap',
    this.playGlassSound = false,
    this.rippleColor,
    this.feedbackStyle = SpringFeedbackStyle.subtle,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double borderRadius;
  final double? pressedScale;
  final bool enableHaptics;
  final String hapticCue;
  final bool playGlassSound;
  final Color? rippleColor;
  final SpringFeedbackStyle feedbackStyle;

  @override
  State<SpringPressable> createState() => _SpringPressableState();
}

class _SpringPressableState extends State<SpringPressable>
    with TickerProviderStateMixin {
  AnimationController? _scaleController;
  AnimationController? _opticalController;
  Offset? _tapPosition;
  bool _isPressed = false;
  bool _deactivated = false;

  double get _targetPressedScale =>
      widget.pressedScale ??
      (widget.feedbackStyle == SpringFeedbackStyle.ritual ? 0.95 : 0.97);

  Duration get _opticalDuration =>
      widget.feedbackStyle == SpringFeedbackStyle.ritual
          ? const Duration(milliseconds: 560)
          : const Duration(milliseconds: 280);

  AnimationController _ensureScaleController() {
    return _scaleController ??= AnimationController.unbounded(
      vsync: this,
      value: 1.0,
    );
  }

  AnimationController _ensureOpticalController() {
    return _opticalController ??= (AnimationController(
      vsync: this,
      duration: _opticalDuration,
    )..addStatusListener(_onOpticalStatus));
  }

  @override
  void didUpdateWidget(covariant SpringPressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feedbackStyle != widget.feedbackStyle) {
      _opticalController?.duration = _opticalDuration;
    }
  }

  void _onOpticalStatus(AnimationStatus status) {
    if ((status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) &&
        mounted &&
        !_isPressed) {
      setState(() {});
    }
  }

  @override
  void activate() {
    super.activate();
    _deactivated = false;
  }

  @override
  void deactivate() {
    _deactivated = true;
    super.deactivate();
  }

  @override
  void dispose() {
    _scaleController?.dispose();
    _opticalController
      ?..removeStatusListener(_onOpticalStatus)
      ..dispose();
    super.dispose();
  }

  void _releaseSpring() {
    if (!mounted || _deactivated) return;
    final scaleCtrl = _scaleController;
    if (scaleCtrl == null) return;
    if (AppMotion.reduceMotionOf(context)) {
      scaleCtrl.value = 1.0;
      return;
    }
    final simulation = SpringSimulation(
      AppMotion.pressSpring,
      scaleCtrl.value,
      1.0,
      0.0,
    );
    scaleCtrl.animateWith(simulation);
  }

  void _onTapDown(TapDownDetails details) {
    if (widget.onTap == null) {
      return;
    }
    if (AppMotion.reduceMotionOf(context)) {
      _tapPosition = details.localPosition;
      if (widget.enableHaptics) {
        V3HapticsBridge.trigger(widget.hapticCue);
      }
      return;
    }
    final scaleCtrl = _ensureScaleController();
    final opticalCtrl = _ensureOpticalController();
    setState(() {
      _isPressed = true;
      _tapPosition = details.localPosition;
    });
    scaleCtrl.stop();
    scaleCtrl.animateTo(
      _targetPressedScale,
      duration: AppMotion.pressDown,
      curve: Curves.easeOut,
    );
    opticalCtrl.forward(from: 0.0);
    if (widget.enableHaptics) {
      V3HapticsBridge.trigger(widget.hapticCue);
    }
  }

  void _onTapUp(TapUpDetails details) {
    if (_isPressed) {
      setState(() => _isPressed = false);
    }
    _releaseSpring();
  }

  void _onTapCancel() {
    if (!mounted || _deactivated) {
      _isPressed = false;
      return;
    }
    if (_isPressed) {
      setState(() => _isPressed = false);
    }
    _releaseSpring();
  }

  void _handleTap() {
    if (widget.playGlassSound) {
      SoundService.instance.playSfx(AppSoundEffect.glassTap);
    }
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final opticalCtrl = _opticalController;
    final bool showOpticalLayer = !reduceMotion &&
        opticalCtrl != null &&
        (_isPressed || opticalCtrl.isAnimating);

    // 保持固定子树拓扑（恒定 CustomPaint 节点），避免按下/松手动态切换 ClipRRect+Stack 触发子 Element 重挂载。
    final Widget content = CustomPaint(
      foregroundPainter: showOpticalLayer
          ? _OpticalRingAndSparksPainter(
              animation: opticalCtrl,
              origin: _tapPosition,
              color: widget.rippleColor ?? AppTheme.accentGold,
              style: widget.feedbackStyle,
              borderRadius: widget.borderRadius,
            )
          : null,
      child: widget.child,
    );

    final Animation<double> scaleAnimation =
        _scaleController ?? kAlwaysCompleteAnimation;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _onTapDown,
      onTapUp: _onTapUp,
      onTapCancel: _onTapCancel,
      onTap: widget.onTap == null ? null : _handleTap,
      child: AnimatedBuilder(
        animation: scaleAnimation,
        builder: (context, child) {
          final double scale = reduceMotion
              ? 1.0
              : (_scaleController?.value.clamp(0.85, 1.05) ?? 1.0);
          return Transform.scale(scale: scale, child: child);
        },
        child: content,
      ),
    );
  }
}

class _OpticalRingAndSparksPainter extends CustomPainter {
  _OpticalRingAndSparksPainter({
    required this.animation,
    required this.origin,
    required this.color,
    required this.style,
    required this.borderRadius,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final Offset? origin;
  final Color color;
  final SpringFeedbackStyle style;
  final double borderRadius;

  @override
  void paint(Canvas canvas, Size size) {
    if (origin == null || animation.value <= 0.0 || animation.value >= 1.0) {
      return;
    }
    final t = Curves.easeOutCubic.transform(animation.value);
    final maxRadius = (size.longestSide * 0.72).clamp(48.0, 260.0);
    final radius = maxRadius * t;
    final fade = (1.0 - t).clamp(0.0, 1.0);

    canvas.save();
    if (borderRadius > 0.0) {
      canvas.clipRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(borderRadius),
        ),
      );
    } else {
      canvas.clipRect(Offset.zero & size);
    }

    if (style == SpringFeedbackStyle.subtle) {
      final subtleRadius = (size.longestSide * 0.56).clamp(36.0, 180.0) * t;
      final sweepPaint = Paint()
        ..blendMode = BlendMode.plus
        ..shader = RadialGradient(
          colors: <Color>[
            Colors.white.withValues(alpha: fade * 0.20),
            color.withValues(alpha: fade * 0.12),
            Colors.transparent,
          ],
          stops: const <double>[0.0, 0.55, 1.0],
        ).createShader(
          Rect.fromCircle(
            center: origin!,
            radius: subtleRadius.clamp(2.0, 180.0),
          ),
        );
      canvas.drawCircle(origin!, subtleRadius, sweepPaint);
      canvas.restore();
      return;
    }

    // 1. 中心高折射柔光晕
    final corePaint = Paint()
      ..blendMode = BlendMode.plus
      ..shader = RadialGradient(
        colors: <Color>[
          Colors.white.withValues(alpha: fade * 0.42),
          color.withValues(alpha: fade * 0.24),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.55, 1.0],
      ).createShader(
        Rect.fromCircle(center: origin!, radius: radius.clamp(2.0, maxRadius)),
      );
    canvas.drawCircle(origin!, radius, corePaint);

    // 2. 明亮折射外光环
    final ringPaint = Paint()
      ..blendMode = BlendMode.plus
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0 * fade + 0.5
      ..color = Colors.white.withValues(alpha: fade * 0.72);
    canvas.drawCircle(origin!, radius * 0.85, ringPaint);

    // 3. 8 颗微碎星沿放射轨道飞溅
    final sparkPaint = Paint()..blendMode = BlendMode.plus;
    for (int i = 0; i < 8; i++) {
      final angle = (math.pi * 2 / 8) * i + 0.35;
      final dist = radius * (0.42 + 0.45 * ((i % 2 == 0) ? 1.0 : 0.72));
      final pos = Offset(
        origin!.dx + math.cos(angle) * dist,
        origin!.dy + math.sin(angle) * dist,
      );
      final r = (2.6 - 1.2 * t).clamp(0.8, 3.0);
      sparkPaint.color =
          (i.isEven ? Colors.white : color).withValues(alpha: fade * 0.88);
      canvas.drawCircle(pos, r, sparkPaint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _OpticalRingAndSparksPainter oldDelegate) {
    return oldDelegate.origin != origin ||
        oldDelegate.color != color ||
        oldDelegate.style != style ||
        oldDelegate.borderRadius != borderRadius;
  }
}
