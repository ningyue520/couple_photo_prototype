import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/sound_service.dart';
import '../theme/app_theme.dart';

/// V3 双级光学触控包装器：
/// 1) 物理弹簧下沉回弹 (0.95x -> 1.0x)；
/// 2) 在真实指尖落点爆开高折射亮边光环 + 8 颗飞溅微碎星 (BlendMode.plus 辉光叠加)；
/// 3) 精准多级触感震动与玻璃轻音。
class SpringPressable extends StatefulWidget {
  const SpringPressable({
    super.key,
    required this.child,
    required this.onTap,
    this.borderRadius = 12.0,
    this.pressedScale = 0.95,
    this.enableHaptics = true,
    this.hapticCue = 'light_tap',
    this.playGlassSound = false,
    this.rippleColor,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double borderRadius;
  final double pressedScale;
  final bool enableHaptics;
  final String hapticCue;
  final bool playGlassSound;
  final Color? rippleColor;

  @override
  State<SpringPressable> createState() => _SpringPressableState();
}

class _SpringPressableState extends State<SpringPressable>
    with SingleTickerProviderStateMixin {
  late final AnimationController _opticalController;
  Offset? _tapPosition;
  bool _isPressed = false;

  @override
  void initState() {
    super.initState();
    _opticalController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 560),
    )..addStatusListener(_onOpticalStatus);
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
  void dispose() {
    _opticalController
      ..removeStatusListener(_onOpticalStatus)
      ..dispose();
    super.dispose();
  }

  void _onTapDown(TapDownDetails details) {
    if (widget.onTap == null) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _tapPosition = details.localPosition;
      if (widget.enableHaptics) {
        V3HapticsBridge.trigger(widget.hapticCue);
      }
      return;
    }
    setState(() {
      _isPressed = true;
      _tapPosition = details.localPosition;
    });
    _opticalController.forward(from: 0.0);
    if (widget.enableHaptics) {
      V3HapticsBridge.trigger(widget.hapticCue);
    }
  }

  void _onTapUp(TapUpDetails details) {
    if (_isPressed) {
      setState(() => _isPressed = false);
    }
  }

  void _onTapCancel() {
    if (_isPressed) {
      setState(() => _isPressed = false);
    }
  }

  void _handleTap() {
    if (widget.playGlassSound) {
      SoundService.instance.playSfx(AppSoundEffect.glassTap);
    }
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final double scale =
        (_isPressed && !reduceMotion) ? widget.pressedScale : 1.0;
    final bool showOpticalLayer =
        !reduceMotion && (_isPressed || _opticalController.isAnimating);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _onTapDown,
      onTapUp: _onTapUp,
      onTapCancel: _onTapCancel,
      onTap: widget.onTap == null ? null : _handleTap,
      child: AnimatedScale(
        scale: scale,
        duration: Duration(milliseconds: _isPressed ? 95 : 300),
        curve: _isPressed ? Curves.easeOut : Curves.easeOutBack,
        child: showOpticalLayer
            ? ClipRRect(
                borderRadius: BorderRadius.circular(widget.borderRadius),
                child: Stack(
                  fit: StackFit.passthrough,
                  children: <Widget>[
                    widget.child,
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _OpticalRingAndSparksPainter(
                            animation: _opticalController,
                            origin: _tapPosition,
                            color: widget.rippleColor ?? AppTheme.accentGold,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              )
            : widget.child,
      ),
    );
  }
}

class _OpticalRingAndSparksPainter extends CustomPainter {
  _OpticalRingAndSparksPainter({
    required this.animation,
    required this.origin,
    required this.color,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final Offset? origin;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (origin == null || animation.value <= 0.0 || animation.value >= 1.0) {
      return;
    }
    final t = Curves.easeOutCubic.transform(animation.value);
    final maxRadius = (size.longestSide * 0.72).clamp(48.0, 260.0);
    final radius = maxRadius * t;
    final fade = (1.0 - t).clamp(0.0, 1.0);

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
  }

  @override
  bool shouldRepaint(covariant _OpticalRingAndSparksPainter oldDelegate) {
    return oldDelegate.origin != origin || oldDelegate.color != color;
  }
}
