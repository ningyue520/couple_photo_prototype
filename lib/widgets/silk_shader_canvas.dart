import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// Apple Music 级 GPU 片元着色器（GLSL）丝绸流光画布。
/// 自动加载 `shaders/silk_aura.frag`，在不支持着色器的环境优雅回退为多层丝绸径向渐变。
class SilkShaderCanvas extends StatefulWidget {
  const SilkShaderCanvas({
    super.key,
    required this.palette,
    this.tilt = Offset.zero,
    this.tyndallIntensity = 0.65,
    this.child,
  });

  final VelvetSilkPalette palette;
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

    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(begin: widget.palette.primary, end: widget.palette.primary),
      duration: Duration(milliseconds: reduceMotion ? 100 : 520),
      builder: (context, animPrimary, _) {
        return TweenAnimationBuilder<Color?>(
          tween: ColorTween(
            begin: widget.palette.secondary,
            end: widget.palette.secondary,
          ),
          duration: Duration(milliseconds: reduceMotion ? 100 : 520),
          builder: (context, animSecondary, _) {
            final smoothedPalette = VelvetSilkPalette(
              primary: animPrimary ?? widget.palette.primary,
              secondary: animSecondary ?? widget.palette.secondary,
              highlight: widget.palette.highlight,
            );

            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                const ColoredBox(color: AppTheme.obsidianDeep),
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
                            )
                          : _SilkFallbackPainter(
                              palette: smoothedPalette,
                              tilt: effectiveTilt,
                              tyndall: widget.tyndallIntensity,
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
  }
}

class _SilkShaderPainter extends CustomPainter {
  _SilkShaderPainter({
    required this.shader,
    required this.time,
    required this.tilt,
    required this.palette,
    required this.tyndall,
  });

  final ui.FragmentShader shader;
  final double time;
  final Offset tilt;
  final VelvetSilkPalette palette;
  final double tyndall;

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
      ..setFloat(14, tyndall);

    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(covariant _SilkShaderPainter oldDelegate) {
    return oldDelegate.time != time ||
        oldDelegate.tilt != tilt ||
        oldDelegate.palette.primary != palette.primary ||
        oldDelegate.palette.secondary != palette.secondary ||
        oldDelegate.tyndall != tyndall;
  }
}

class _SilkFallbackPainter extends CustomPainter {
  _SilkFallbackPainter({
    required this.palette,
    required this.tilt,
    required this.tyndall,
  });

  final VelvetSilkPalette palette;
  final Offset tilt;
  final double tyndall;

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
      final rayPaint = Paint()
        ..blendMode = BlendMode.plus
        ..shader = LinearGradient(
          begin: const Alignment(-0.8, -1.0),
          end: const Alignment(0.5, 0.5),
          colors: <Color>[
            palette.highlight.withValues(alpha: 0.10 * tyndall),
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
        oldDelegate.tilt != tilt;
  }
}
