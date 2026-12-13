import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../utils/ambient_repeat_guard.dart';
import '../utils/render_perf_governor.dart';
import 'spring_pressable.dart';

/// iOS Liquid Glass 液态光学玻璃容器：
/// 根据当前照片主色与明暗自动切换清透白雾或深邃光学基底，边缘带动态色散光晕。
class LiquidGlassContainer extends StatelessWidget {
  const LiquidGlassContainer({
    super.key,
    required this.child,
    this.borderRadius = 22.0,
    this.blurSigma = 18.0,
    this.isDark = true,
    this.theme,
    this.accentOverride,
    this.fillColor,
    this.padding,
    this.tilt = Offset.zero,
    this.enableBlur = false,
  });

  final Widget child;
  final double borderRadius;
  final double blurSigma;
  final bool isDark;
  final AdaptivePhotoTheme? theme;
  final Color? accentOverride;
  final Color? fillColor;
  final EdgeInsetsGeometry? padding;
  final Offset tilt;
  final bool enableBlur;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    final bool effectiveDark = theme != null ? !theme!.isLight : isDark;
    final Color effectiveAccent =
        accentOverride ?? theme?.accent ?? AppTheme.accentGold;
    final Color baseFill = fillColor ??
        (theme != null
            ? theme!.glassFill
            : (effectiveDark ? AppTheme.glassDarkFill : AppTheme.glassLightFill));

    Widget body = Container(
      padding: padding,
      color: baseFill,
      child: Material(
        type: MaterialType.transparency,
        child: child,
      ),
    );

    // 仅在真正半透明且未开启减弱动效、且当前非高速滚动/转场期时启用离屏模糊；高不透明面板（alpha >= 0.94）跳过无效 GPU 模糊开销。
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    if (enableBlur && blurSigma > 0 && !reduceMotion && baseFill.a < 0.94) {
      final double sigma = blurSigma.clamp(0.0, 14.0);
      final Widget unblurredBody = body;
      body = ValueListenableBuilder<bool>(
        valueListenable: RenderPerfGovernor.instance.suppressHeavyBlurListenable,
        builder: (context, suppressBlur, child) {
          if (suppressBlur) {
            return child!;
          }
          return BackdropFilter(
            filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
            child: child,
          );
        },
        child: unblurredBody,
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: effectiveDark
                ? const Color(0xFF0E0D0C).withValues(alpha: 0.24)
                : const Color(0xFF2F2A26).withValues(alpha: 0.055),
            blurRadius: effectiveDark ? 12 : 8,
            offset: Offset(0, effectiveDark ? 4 : 2.5),
          ),
          BoxShadow(
            color: effectiveDark
                ? const Color(0xFF0E0D0C).withValues(alpha: 0.20)
                : const Color(0xFF2F2A26).withValues(alpha: 0.05),
            blurRadius: effectiveDark ? 24 : 20,
            offset: Offset(0, effectiveDark ? 10 : 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          fit: StackFit.passthrough,
          children: <Widget>[
            body,
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _PrismaticRimPainter(
                    borderRadius: borderRadius,
                    tilt: tilt,
                    isDark: effectiveDark,
                    accent: effectiveAccent,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PrismaticRimPainter extends CustomPainter {
  _PrismaticRimPainter({
    required this.borderRadius,
    required this.tilt,
    required this.isDark,
    required this.accent,
  });

  final double borderRadius;
  final Offset tilt;
  final bool isDark;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(borderRadius));
    final angle = math.pi * 0.24 + tilt.dx * 0.52 + tilt.dy * 0.30;
    final dx = math.cos(angle);
    final dy = math.sin(angle);

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = isDark ? 0.65 : 1.0
      ..shader = LinearGradient(
        begin: Alignment(-dx, -dy),
        end: Alignment(dx, dy),
        colors: isDark
            ? <Color>[
                Colors.white.withValues(alpha: 0.18),
                accent.withValues(alpha: 0.24),
                Colors.white.withValues(alpha: 0.05),
                accent.withValues(alpha: 0.18),
              ]
            : <Color>[
                Colors.white.withValues(alpha: 0.78),
                accent.withValues(alpha: 0.14),
                Colors.white.withValues(alpha: 0.36),
                accent.withValues(alpha: 0.10),
              ],
        stops: const <double>[0.0, 0.34, 0.68, 1.0],
      ).createShader(rect);

    canvas.drawRRect(rrect.deflate(isDark ? 0.325 : 0.5), rimPaint);
  }

  @override
  bool shouldRepaint(covariant _PrismaticRimPainter oldDelegate) {
    return oldDelegate.tilt != tilt ||
        oldDelegate.borderRadius != borderRadius ||
        oldDelegate.isDark != isDark ||
        oldDelegate.accent != accent;
  }
}

/// 56dp 珠宝级水滴光学液态玻璃圆形播放按钮（随当前照片主色动态联动）。
class JewelPlayButton extends StatelessWidget {
  const JewelPlayButton({
    super.key,
    required this.onPressed,
    this.tilt = Offset.zero,
    this.size = 56.0,
    this.icon = Icons.play_arrow_rounded,
    this.semanticLabel = '播放回忆',
    this.accentColor,
    this.theme,
  });

  final VoidCallback onPressed;
  final Offset tilt;
  final double size;
  final IconData icon;
  final String semanticLabel;
  final Color? accentColor;
  final AdaptivePhotoTheme? theme;

  @override
  Widget build(BuildContext context) {
    final Color accent =
        accentColor ?? theme?.accent ?? AppTheme.accentRose;
    // 通透深暖炭光学玻璃底 + 提纯强调色微光描边 + 纯白播放三角，在亮暗封面上皆高定通透
    const Color fill = Color(0xCC1B1816);
    const Color iconColor = Colors.white;

    return Semantics(
      button: true,
      label: semanticLabel,
      child: SpringPressable(
        onTap: onPressed,
        borderRadius: size / 2,
        rippleColor: accent,
        hapticCue: 'glass_switch',
        playGlassSound: true,
        feedbackStyle: SpringFeedbackStyle.ritual,
        child: SizedBox(
          width: size,
          height: size,
          child: LiquidGlassContainer(
            borderRadius: size / 2,
            blurSigma: 0,
            enableBlur: false,
            isDark: true,
            accentOverride: accent,
            tilt: tilt,
            fillColor: fill,
            child: ShimmerSweep(
              borderRadius: size / 2,
              enabled: false,
              tintColor: accent,
              child: Center(
                child: Icon(
                  icon,
                  size: size * 0.48,
                  color: iconColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 周期性斜向流光扫光遮罩（支持通过 [repeatCount] 限制有限扫光次数后自动静止）。
class ShimmerSweep extends StatefulWidget {
  const ShimmerSweep({
    super.key,
    required this.child,
    this.borderRadius = 999.0,
    this.enabled = true,
    this.tintColor = AppTheme.accentGold,
    this.repeatCount,
  });

  final Widget child;
  final double borderRadius;
  final bool enabled;
  final Color tintColor;
  final int? repeatCount;

  @override
  State<ShimmerSweep> createState() => _ShimmerSweepState();
}

class _ShimmerSweepState extends State<ShimmerSweep>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final AmbientRepeatGuard _repeatGuard;
  int _completedLoops = 0;
  bool _finishedFiniteLoops = false;
  bool _didInitPlayback = false;
  bool _ambientAllowed = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3400),
    )..addStatusListener(_onAnimationStatus);
    _repeatGuard = AmbientRepeatGuard(
      idleTimeout: widget.repeatCount == null
          ? const Duration(seconds: 5)
          : null,
      onPlaybackAllowedChanged: (allowed) {
        if (!mounted || _ambientAllowed == allowed) return;
        _ambientAllowed = allowed;
        _syncPlayback(resetLoops: false);
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool firstInit = !_didInitPlayback;
    _didInitPlayback = true;
    _repeatGuard.updateFromContext(context, externalEnabled: widget.enabled);
    _syncPlayback(resetLoops: firstInit);
  }

  void _onAnimationStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final maxLoops = widget.repeatCount;
    if (maxLoops == null) return;
    _completedLoops += 1;
    if (_completedLoops >= maxLoops) {
      _controller.stop();
      if (mounted && !_finishedFiniteLoops) {
        setState(() => _finishedFiniteLoops = true);
      }
      return;
    }
    if (widget.enabled &&
        _ambientAllowed &&
        mounted &&
        !MediaQuery.disableAnimationsOf(context)) {
      _controller.forward(from: 0.0);
    }
  }

  void _syncPlayback({required bool resetLoops}) {
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    final maxLoops = widget.repeatCount;
    if (resetLoops) {
      _completedLoops = 0;
      _finishedFiniteLoops = maxLoops != null && maxLoops <= 0;
    }
    if (reduceMotion ||
        !widget.enabled ||
        !_ambientAllowed ||
        _finishedFiniteLoops ||
        (maxLoops != null && maxLoops <= 0)) {
      if (_controller.isAnimating) {
        _controller.stop();
      }
      return;
    }
    if (maxLoops == null) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else if (!_controller.isAnimating) {
      _controller.forward(from: 0.0);
    }
  }

  @override
  void didUpdateWidget(covariant ShimmerSweep oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled != oldWidget.enabled ||
        widget.repeatCount != oldWidget.repeatCount) {
      _repeatGuard.setExternalEnabled(widget.enabled);
      if (widget.enabled) {
        _repeatGuard.poke();
      }
      _syncPlayback(resetLoops: true);
    }
  }

  @override
  void dispose() {
    _repeatGuard.dispose();
    _controller.removeStatusListener(_onAnimationStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (!widget.enabled || _finishedFiniteLoops || reduceMotion) {
      return widget.child;
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  final t = _controller.value;
                  if (t > 0.44) {
                    return const SizedBox.shrink();
                  }
                  final p = (t / 0.44) * 2.4 - 1.2;
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment(p - 0.55, -1.0),
                        end: Alignment(p + 0.55, 1.0),
                        colors: <Color>[
                          Colors.transparent,
                          Colors.white.withValues(alpha: 0.28),
                          widget.tintColor.withValues(alpha: 0.22),
                          Colors.transparent,
                        ],
                        stops: const <double>[0.0, 0.45, 0.55, 1.0],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
