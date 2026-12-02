import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// Apple Music 级 GPU 片元着色器（GLSL）自适应流光丝绸画布。
/// 支持浓郁深邃暗房与清透浅雾光感双态丝滑过渡，并在不支持着色器时优雅回退。
class SilkShaderCanvas extends StatefulWidget {
  const SilkShaderCanvas({
    super.key,
    this.theme,
    this.palette,
    this.tilt = Offset.zero,
    this.tyndallIntensity = 0.65,
    this.child,
  }) : assert(theme != null || palette != null);

  final AdaptivePhotoTheme? theme;
  final VelvetSilkPalette? palette;
  final Offset tilt;
  final double tyndallIntensity;
  final Widget? child;

  @override
  State<SilkShaderCanvas> createState() => _SilkShaderCanvasState();
}

class _SilkShaderCanvasState extends State<SilkShaderCanvas>
    with SingleTickerProviderStateMixin {
  static ui.FragmentProgram? _cachedProgram;
  static bool _loadFailed = false;

  late final Ticker _ticker;
  double _time = 0.0;
  Duration? _lastElapsed;
  ui.FragmentShader? _shader;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _initShader();
  }

  Future<void> _initShader() async {
    if (_loadFailed) {
      return;
    }
    try {
      _cachedProgram ??= await ui.FragmentProgram.fromAsset(
        'shaders/silk_aura.frag',
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _shader = _cachedProgram!.fragmentShader();
      });
      if (!MediaQuery.disableAnimationsOf(context) && !_ticker.isActive) {
        _ticker.start();
      }
    } catch (_) {
      _loadFailed = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    if (disableAnim && _ticker.isActive) {
      _ticker.stop();
    } else if (!disableAnim && _shader != null && !_ticker.isActive) {
      _lastElapsed = null;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    final prev = _lastElapsed;
    _lastElapsed = elapsed;
    if (prev == null) {
      return;
    }
    final dt = ((elapsed - prev).inMicroseconds / 1000000.0).clamp(0.0, 0.05);
    setState(() {
      _time += dt;
    });
  }

  @override
  void dispose() {
    _ticker.dispose();
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final effectiveTilt = reduceMotion ? Offset.zero : widget.tilt;
    final VelvetSilkPalette targetPalette =
        widget.palette ?? widget.theme!.toSilkPalette();
    final double targetLightFactor = widget.theme?.lightFactor ?? 0.0;
    final duration = Duration(milliseconds: reduceMotion ? 80 : 420);

    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(
        begin: targetPalette.primary,
        end: targetPalette.primary,
      ),
      duration: duration,
      builder: (context, animPrimary, _) {
        return TweenAnimationBuilder<Color?>(
          tween: ColorTween(
            begin: targetPalette.secondary,
            end: targetPalette.secondary,
          ),
          duration: duration,
          builder: (context, animSecondary, _) {
            return TweenAnimationBuilder<Color?>(
              tween: ColorTween(
                begin: targetPalette.highlight,
                end: targetPalette.highlight,
              ),
              duration: duration,
              builder: (context, animHighlight, _) {
                return TweenAnimationBuilder<double>(
                  tween: Tween<double>(
                    begin: targetLightFactor,
                    end: targetLightFactor,
                  ),
                  duration: duration,
                  builder: (context, animLightFactor, _) {
                    final smoothedPalette = VelvetSilkPalette(
                      primary: animPrimary ?? targetPalette.primary,
                      secondary: animSecondary ?? targetPalette.secondary,
                      highlight: animHighlight ?? targetPalette.highlight,
                    );
                    final anchorBase = Color.lerp(
                      AppTheme.obsidianDeep,
                      const Color(0xFFF6F2EE),
                      animLightFactor,
                    )!;

                    return Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        ColoredBox(color: anchorBase),
                        Positioned.fill(
                          child: IgnorePointer(
                            child: CustomPaint(
                              painter: _shader != null
                                  ? _SilkShaderPainter(
                                      shader: _shader!,
                                      time: _time,
                                      tilt: effectiveTilt,
                                      palette: smoothedPalette,
                                      tyndall: widget.tyndallIntensity,
                                      lightMode: animLightFactor,
                                    )
                                  : _SilkFallbackPainter(
                                      palette: smoothedPalette,
                                      tilt: effectiveTilt,
                                      tyndall: widget.tyndallIntensity,
                                      lightMode: animLightFactor,
                                    ),
                            ),
                          ),
                        ),
                        if (widget.child != null) widget.child!,
                      ],
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}

class _SilkShaderPainter extends CustomPainter {
  _SilkShaderPainter({
    required this.shader,
    required this.time,
    required this.tilt,
    required this.palette,
    required this.tyndall,
    required this.lightMode,
  });

  final ui.FragmentShader shader;
  final double time;
  final Offset tilt;
  final VelvetSilkPalette palette;
  final double tyndall;
  final double lightMode;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, time)
      ..setFloat(3, tilt.dx)
      ..setFloat(4, tilt.dy)
      ..setFloat(5, palette.primary.r)
      ..setFloat(6, palette.primary.g)
      ..setFloat(7, palette.primary.b)
      ..setFloat(8, palette.secondary.r)
      ..setFloat(9, palette.secondary.g)
      ..setFloat(10, palette.secondary.b)
      ..setFloat(11, palette.highlight.r)
      ..setFloat(12, palette.highlight.g)
      ..setFloat(13, palette.highlight.b)
      ..setFloat(14, tyndall)
      ..setFloat(15, lightMode);

    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(covariant _SilkShaderPainter oldDelegate) {
    return oldDelegate.time != time ||
        oldDelegate.tilt != tilt ||
        oldDelegate.palette.primary != palette.primary ||
        oldDelegate.palette.secondary != palette.secondary ||
        oldDelegate.palette.highlight != palette.highlight ||
        oldDelegate.tyndall != tyndall ||
        oldDelegate.lightMode != lightMode;
  }
}

class _SilkFallbackPainter extends CustomPainter {
  _SilkFallbackPainter({
    required this.palette,
    required this.tilt,
    required this.tyndall,
    required this.lightMode,
  });

  final VelvetSilkPalette palette;
  final Offset tilt;
  final double tyndall;
  final double lightMode;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final shiftX = tilt.dx * size.width * 0.08;
    final shiftY = tilt.dy * size.height * 0.05;

    final c1 = Offset(size.width * 0.28 + shiftX, size.height * 0.18 + shiftY);
    final r1 = size.width * 0.95;
    canvas.drawCircle(
      c1,
      r1,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            palette.primary.withValues(alpha: 0.92),
            palette.primary.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: c1, radius: r1)),
    );

    final c2 = Offset(size.width * 0.78 - shiftX, size.height * 0.65 - shiftY);
    final r2 = size.width * 0.90;
    canvas.drawCircle(
      c2,
      r2,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            palette.secondary.withValues(alpha: 0.88),
            palette.secondary.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: c2, radius: r2)),
    );

    if (tyndall > 0.01) {
      final rayColor = lightMode >= 0.5 ? Colors.white : palette.highlight;
      final rayPaint = Paint()
        ..blendMode = BlendMode.plus
        ..shader = LinearGradient(
          begin: const Alignment(-0.8, -1.0),
          end: const Alignment(0.5, 0.5),
          colors: <Color>[
            rayColor.withValues(alpha: (lightMode >= 0.5 ? 0.16 : 0.12) * tyndall),
            Colors.transparent,
          ],
        ).createShader(Offset.zero & size);
      canvas.drawRect(Offset.zero & size, rayPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _SilkFallbackPainter oldDelegate) {
    return oldDelegate.palette.primary != palette.primary ||
        oldDelegate.palette.secondary != palette.secondary ||
        oldDelegate.palette.highlight != palette.highlight ||
        oldDelegate.tilt != tilt ||
        oldDelegate.lightMode != lightMode;
  }
}
