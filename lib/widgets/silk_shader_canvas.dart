import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../utils/shader_warmup_service.dart';
import 'theme_transition_scope.dart';

/// Apple Music 级 GPU 片元着色器（GLSL）自适应流光丝绸画布：
/// - 采用零整页重建管线：色板插值、时间推进与倾角监听均由底层 `CustomPainter(repaint: ...)` 直接驱动；
/// - 通过 `RepaintBoundary` 将背景重绘与前景子树完全隔离；
/// - [animate] 为 false（首页/相册页/看图页默认）时待机 0fps 占用，色板切换与滑动仍丝滑插值；
///   仅放映剧场等动态场景开启持续低频动画（~20fps，约 48ms 步进一次）。
class SilkShaderCanvas extends StatefulWidget {
  const SilkShaderCanvas({
    super.key,
    this.theme,
    this.palette,
    this.tilt = Offset.zero,
    this.tiltListenable,
    this.tyndallIntensity = 0.65,
    this.animate = false,
    this.child,
  }) : assert(theme != null || palette != null);

  final AdaptivePhotoTheme? theme;
  final VelvetSilkPalette? palette;
  final Offset tilt;
  final ValueListenable<Offset>? tiltListenable;
  final double tyndallIntensity;
  final bool animate;
  final Widget? child;

  @override
  State<SilkShaderCanvas> createState() => _SilkShaderCanvasState();
}

class _SilkShaderCanvasState extends State<SilkShaderCanvas>
    with TickerProviderStateMixin {
  static ui.FragmentProgram? _cachedProgram;
  static bool _loadFailed = false;

  late final Ticker _ticker;
  late final AnimationController _paletteCtrl;
  final ValueNotifier<double> _timeNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<int> _paletteSyncNotifier = ValueNotifier<int>(0);
  DateTime? _lastPaletteUpdateAt;

  Duration? _lastElapsed;
  double _accumulatedDt = 0.0;
  ui.FragmentShader? _shader;

  late VelvetSilkPalette _fromPalette;
  late VelvetSilkPalette _toPalette;
  late double _fromLightFactor;
  late double _toLightFactor;
  late Listenable _paintRepaint;

  VelvetSilkPalette _resolveTargetPalette() =>
      widget.palette ?? widget.theme!.toSilkPalette();

  double _resolveTargetLightFactor() => widget.theme?.lightFactor ?? 0.0;

  @override
  void initState() {
    super.initState();
    _toPalette = _resolveTargetPalette();
    _fromPalette = _toPalette;
    _toLightFactor = _resolveTargetLightFactor();
    _fromLightFactor = _toLightFactor;

    _paletteCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
      value: 1.0,
    );
    _ticker = createTicker(_onTick);
    _rebuildPaintRepaint();
    _initShader();
  }

  void _rebuildPaintRepaint() {
    final listenables = <Listenable>[
      _timeNotifier,
      _paletteCtrl,
      _paletteSyncNotifier,
    ];
    if (widget.tiltListenable != null) {
      listenables.add(widget.tiltListenable!);
    }
    _paintRepaint = Listenable.merge(listenables);
  }

  VelvetSilkPalette _currentPalette() {
    final t = Curves.easeOutCubic.transform(_paletteCtrl.value);
    return VelvetSilkPalette.lerp(_fromPalette, _toPalette, t);
  }

  double _currentLightFactor() {
    final t = Curves.easeOutCubic.transform(_paletteCtrl.value);
    return ui.lerpDouble(_fromLightFactor, _toLightFactor, t) ?? _toLightFactor;
  }

  Future<void> _initShader() async {
    if (_loadFailed) {
      return;
    }
    try {
      _cachedProgram ??=
          ShaderWarmupService.cachedProgram('shaders/silk_aura.frag') ??
          await ShaderWarmupService.loadOrGet('shaders/silk_aura.frag');
      if (_cachedProgram == null) {
        _loadFailed = true;
        return;
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _shader = _cachedProgram!.fragmentShader();
      });
      _syncTicker();
    } catch (_) {
      _loadFailed = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant SilkShaderCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.tiltListenable != widget.tiltListenable) {
      _rebuildPaintRepaint();
    }

    final nextPalette = _resolveTargetPalette();
    final nextLightFactor = _resolveTargetLightFactor();
    final bool paletteChanged = nextPalette.primary != _toPalette.primary ||
        nextPalette.secondary != _toPalette.secondary ||
        nextPalette.highlight != _toPalette.highlight ||
        (nextLightFactor - _toLightFactor).abs() > 0.001;

    if (paletteChanged) {
      final now = DateTime.now();
      final bool isContinuousExternalStream =
          AdaptiveThemeTransition.isAnimatingOf(context) ||
          (_lastPaletteUpdateAt != null &&
              now.difference(_lastPaletteUpdateAt!).inMilliseconds < 64);
      _lastPaletteUpdateAt = now;

      final reduceMotion = MediaQuery.disableAnimationsOf(context);
      if (reduceMotion || isContinuousExternalStream) {
        // 外层 `AdaptiveThemeTransition` 或手势正在逐帧插值时直接贴合，避免叠加 360ms 双重插值。
        _paletteCtrl.stop();
        _fromPalette = nextPalette;
        _toPalette = nextPalette;
        _fromLightFactor = nextLightFactor;
        _toLightFactor = nextLightFactor;
        _paletteCtrl.value = 1.0;
        _paletteSyncNotifier.value++;
      } else {
        _fromPalette = _currentPalette();
        _fromLightFactor = _currentLightFactor();
        _toPalette = nextPalette;
        _toLightFactor = nextLightFactor;
        _paletteCtrl.forward(from: 0.0);
      }
    }

    if (oldWidget.animate != widget.animate) {
      _syncTicker();
    }
  }

  void _syncTicker() {
    if (!mounted) return;
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    final shouldTick = widget.animate && !disableAnim && _shader != null;
    if (!shouldTick && _ticker.isActive) {
      _ticker.stop();
      _lastElapsed = null;
      _accumulatedDt = 0.0;
    } else if (shouldTick && !_ticker.isActive) {
      _lastElapsed = null;
      _accumulatedDt = 0.0;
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
    _accumulatedDt += dt;
    // 每 >= 48ms (~20fps) 更新一次时间采样点，完全不触发 Widget rebuild
    if (_accumulatedDt >= 0.048) {
      final step = _accumulatedDt;
      _accumulatedDt = 0.0;
      _timeNotifier.value += step;
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _paletteCtrl.dispose();
    _timeNotifier.dispose();
    _paletteSyncNotifier.dispose();
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final anchorBase = _toPalette.primary;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fill(
          child: RepaintBoundary(
            child: IgnorePointer(
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  ColoredBox(color: anchorBase),
                  CustomPaint(
                    isComplex: true,
                    willChange: widget.animate && !reduceMotion,
                    painter: _shader != null
                        ? _SilkShaderPainter(
                            repaint: _paintRepaint,
                            shader: _shader!,
                            readTime: () => _timeNotifier.value,
                            readTilt: () => reduceMotion
                                ? Offset.zero
                                : (widget.tiltListenable?.value ?? widget.tilt),
                            readPalette: _currentPalette,
                            readLightMode: _currentLightFactor,
                            tyndall: widget.tyndallIntensity,
                            targetPalette: _toPalette,
                            targetLightMode: _toLightFactor,
                            staticTilt: reduceMotion ? Offset.zero : widget.tilt,
                          )
                        : _SilkFallbackPainter(
                            repaint: _paintRepaint,
                            readTilt: () => reduceMotion
                                ? Offset.zero
                                : (widget.tiltListenable?.value ?? widget.tilt),
                            readPalette: _currentPalette,
                            readLightMode: _currentLightFactor,
                            tyndall: widget.tyndallIntensity,
                            targetPalette: _toPalette,
                            targetLightMode: _toLightFactor,
                            staticTilt: reduceMotion ? Offset.zero : widget.tilt,
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (widget.child != null) widget.child!,
      ],
    );
  }
}

class _SilkShaderPainter extends CustomPainter {
  _SilkShaderPainter({
    required Listenable repaint,
    required this.shader,
    required this.readTime,
    required this.readTilt,
    required this.readPalette,
    required this.readLightMode,
    required this.tyndall,
    required this.targetPalette,
    required this.targetLightMode,
    required this.staticTilt,
  }) : super(repaint: repaint);

  final ui.FragmentShader shader;
  final double Function() readTime;
  final Offset Function() readTilt;
  final VelvetSilkPalette Function() readPalette;
  final double Function() readLightMode;
  final double tyndall;
  final VelvetSilkPalette targetPalette;
  final double targetLightMode;
  final Offset staticTilt;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final palette = readPalette();
    final tilt = readTilt();
    final time = readTime();
    final lightMode = readLightMode();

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
    return oldDelegate.shader != shader ||
        oldDelegate.tyndall != tyndall ||
        oldDelegate.staticTilt != staticTilt ||
        oldDelegate.targetLightMode != targetLightMode ||
        oldDelegate.targetPalette.primary != targetPalette.primary ||
        oldDelegate.targetPalette.secondary != targetPalette.secondary ||
        oldDelegate.targetPalette.highlight != targetPalette.highlight;
  }
}

class _SilkFallbackPainter extends CustomPainter {
  _SilkFallbackPainter({
    required Listenable repaint,
    required this.readTilt,
    required this.readPalette,
    required this.readLightMode,
    required this.tyndall,
    required this.targetPalette,
    required this.targetLightMode,
    required this.staticTilt,
  }) : super(repaint: repaint);

  final Offset Function() readTilt;
  final VelvetSilkPalette Function() readPalette;
  final double Function() readLightMode;
  final double tyndall;
  final VelvetSilkPalette targetPalette;
  final double targetLightMode;
  final Offset staticTilt;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final palette = readPalette();
    final tilt = readTilt();
    final lightMode = readLightMode();

    // 忠实铺满当前主题自然画布底色，避免 4 套浅色画布被硬编码白底洗白撞色
    canvas.drawRect(Offset.zero & size, Paint()..color = palette.primary);

    final shiftX = tilt.dx * size.width * 0.08;
    final shiftY = tilt.dy * size.height * 0.05;

    final c1 = Offset(size.width * 0.28 + shiftX, size.height * 0.18 + shiftY);
    final r1 = size.width * 0.95;
    final primaryAlpha = lightMode >= 0.5 ? 0.34 : 0.44;
    canvas.drawCircle(
      c1,
      r1,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            palette.secondary.withValues(alpha: primaryAlpha),
            palette.secondary.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: c1, radius: r1)),
    );

    final c2 = Offset(size.width * 0.78 - shiftX, size.height * 0.65 - shiftY);
    final r2 = size.width * 0.90;
    final secondaryAlpha = lightMode >= 0.5 ? 0.26 : 0.36;
    canvas.drawCircle(
      c2,
      r2,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            palette.secondary.withValues(alpha: secondaryAlpha),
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
            rayColor.withValues(alpha: (lightMode >= 0.5 ? 0.10 : 0.12) * tyndall),
            Colors.transparent,
          ],
        ).createShader(Offset.zero & size);
      canvas.drawRect(Offset.zero & size, rayPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _SilkFallbackPainter oldDelegate) {
    return oldDelegate.tyndall != tyndall ||
        oldDelegate.staticTilt != staticTilt ||
        oldDelegate.targetLightMode != targetLightMode ||
        oldDelegate.targetPalette.primary != targetPalette.primary ||
        oldDelegate.targetPalette.secondary != targetPalette.secondary ||
        oldDelegate.targetPalette.highlight != targetPalette.highlight;
  }
}
