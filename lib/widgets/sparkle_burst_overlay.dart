import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// V3/V5 心动微光、双击红心绽放与「仙女棒流光星轨」控制器。
class SparkleBurstController extends ChangeNotifier {
  final List<SparkleClusterRequest> _pendingBursts = <SparkleClusterRequest>[];
  Offset? _wandGlobalPos;
  bool _wandActive = false;

  void burstAt(Offset globalPosition, {int count = 24}) {
    _pendingBursts.add(
      SparkleClusterRequest(origin: globalPosition, count: count),
    );
    notifyListeners();
  }

  /// 双击照片点赞时在指尖触发高定红心弹跳浮升 + 柔光波纹 + 星尘绽放。
  void burstHeartAt(
    Offset globalPosition, {
    Color? heartColor,
    int sparkleCount = 22,
  }) {
    _pendingBursts.add(
      SparkleClusterRequest(
        origin: globalPosition,
        count: sparkleCount,
        showHeart: true,
        heartColor: heartColor,
      ),
    );
    notifyListeners();
  }

  void startWandAt(Offset globalPosition) {
    _wandActive = true;
    _wandGlobalPos = globalPosition;
    notifyListeners();
  }

  void moveWandTo(Offset globalPosition) {
    if (!_wandActive) {
      return;
    }
    _wandGlobalPos = globalPosition;
    notifyListeners();
  }

  void endWand() {
    if (!_wandActive) {
      return;
    }
    final last = _wandGlobalPos;
    _wandActive = false;
    _wandGlobalPos = null;
    if (last != null) {
      _pendingBursts.add(SparkleClusterRequest(origin: last, count: 26));
    }
    notifyListeners();
  }

  List<SparkleClusterRequest> drainRequests() {
    if (_pendingBursts.isEmpty) {
      return const <SparkleClusterRequest>[];
    }
    final copy = List<SparkleClusterRequest>.from(_pendingBursts);
    _pendingBursts.clear();
    return copy;
  }

  bool get isWandActive => _wandActive;
  Offset? get wandGlobalPos => _wandGlobalPos;
}

class SparkleClusterRequest {
  const SparkleClusterRequest({
    required this.origin,
    required this.count,
    this.showHeart = false,
    this.heartColor,
  });
  final Offset origin;
  final int count;
  final bool showHeart;
  final Color? heartColor;
}

class _HeartBloom {
  _HeartBloom({
    required this.x,
    required this.y,
    required this.tilt,
    required this.primaryColor,
    required this.secondaryColor,
  });

  final double x;
  final double y;
  final double tilt;
  final Color primaryColor;
  final Color secondaryColor;
  double life = 0.0;
  static const double maxLife = 0.78;
}

class _SparkleParticle {
  _SparkleParticle({
    required this.x,
    required this.y,
    required this.vx,
    required this.vy,
    required this.size,
    required this.color,
    required this.maxLife,
    required this.isStar,
  });

  double x;
  double y;
  double vx;
  double vy;
  final double size;
  final Color color;
  final double maxLife;
  final bool isStar;
  double life = 0.0;
}

/// 挂载在页面顶层的 BlendMode.plus 辉光星尘与仙女棒流光星轨画布。
class SparkleBurstOverlay extends StatefulWidget {
  const SparkleBurstOverlay({
    super.key,
    required this.controller,
  });

  final SparkleBurstController controller;

  @override
  State<SparkleBurstOverlay> createState() => _SparkleBurstOverlayState();
}

class _SparkleBurstOverlayState extends State<SparkleBurstOverlay>
    with SingleTickerProviderStateMixin {
  static const int _maxParticles = 160;
  static const int _maxHearts = 8;
  static const double _wandEmitInterval = 0.036; // ~27.8 粒/秒，与刷新率无关

  late final Ticker _ticker;
  final ValueNotifier<int> _paintTick = ValueNotifier<int>(0);
  final List<_SparkleParticle> _particles = <_SparkleParticle>[];
  final List<_HeartBloom> _hearts = <_HeartBloom>[];
  final List<Offset> _wandTrail = <Offset>[];
  final math.Random _rng = math.Random();

  Duration? _lastElapsed;
  Offset? _wandLocalPos;
  double _wandHoldTime = 0.0;
  double _wandEmitAccum = 0.0;

  static const List<Color> _palette = <Color>[
    AppTheme.accentMoonlight,
    Color(0xFFF4F8FF),
    AppTheme.accentRoseGlow,
    AppTheme.accentMistBlue,
  ];

  void _addParticle(_SparkleParticle particle) {
    if (_particles.length >= _maxParticles) {
      _particles.removeAt(0);
    }
    _particles.add(particle);
  }

  void _addHeart(_HeartBloom heart) {
    if (_hearts.length >= _maxHearts) {
      _hearts.removeAt(0);
    }
    _hearts.add(heart);
  }

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    widget.controller.addListener(_onControllerUpdated);
  }

  @override
  void didUpdateWidget(covariant SparkleBurstOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerUpdated);
      widget.controller.addListener(_onControllerUpdated);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerUpdated);
    _ticker.dispose();
    _paintTick.dispose();
    super.dispose();
  }

  void _onControllerUpdated() {
    if (!mounted) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      widget.controller.drainRequests();
      return;
    }

    final renderBox = context.findRenderObject() as RenderBox?;
    Offset toLocal(Offset global) =>
        renderBox != null ? renderBox.globalToLocal(global) : global;

    // 1. 处理离散绽放请求与双击红心
    final requests = widget.controller.drainRequests();
    for (final req in requests) {
      final local = toLocal(req.origin);
      if (req.showHeart) {
        final baseColor = req.heartColor ?? AppTheme.accentRoseGlow;
        _addHeart(
          _HeartBloom(
            x: local.dx,
            y: local.dy,
            tilt: (_rng.nextDouble() - 0.5) * 0.44,
            primaryColor: Color.lerp(
              baseColor,
              AppTheme.accentRoseGlow,
              0.45,
            )!,
            secondaryColor: AppTheme.accentMoonlight,
          ),
        );
      }
      final int spawnCount = req.count.clamp(0, _maxParticles);
      for (int i = 0; i < spawnCount; i++) {
        final angle = _rng.nextDouble() * math.pi * 2;
        final speed = 60.0 + _rng.nextDouble() * 175.0;
        _addParticle(
          _SparkleParticle(
            x: local.dx,
            y: local.dy,
            vx: math.cos(angle) * speed,
            vy: math.sin(angle) * speed - 52.0,
            size: 3.2 + _rng.nextDouble() * 5.6,
            color: _palette[i % _palette.length],
            maxLife: 0.72 + _rng.nextDouble() * 0.48,
            isStar: i % 3 == 0,
          ),
        );
      }
    }

    // 2. 处理仙女棒星轨状态
    if (widget.controller.isWandActive && widget.controller.wandGlobalPos != null) {
      final localWand = toLocal(widget.controller.wandGlobalPos!);
      if (_wandLocalPos == null) {
        _wandHoldTime = 0.0;
        _wandEmitAccum = 0.0;
        _wandTrail.clear();
      }
      _wandLocalPos = localWand;
      _wandTrail.add(localWand);
      if (_wandTrail.length > 26) {
        _wandTrail.removeAt(0);
      }
      // 拖动沿途持续撒落微粒（受上限保护）
      for (int i = 0; i < 3; i++) {
        final a = _rng.nextDouble() * math.pi * 2;
        final s = 18.0 + _rng.nextDouble() * 68.0;
        _addParticle(
          _SparkleParticle(
            x: localWand.dx + (_rng.nextDouble() - 0.5) * 10,
            y: localWand.dy + (_rng.nextDouble() - 0.5) * 10,
            vx: math.cos(a) * s,
            vy: math.sin(a) * s - 22.0,
            size: 2.4 + _rng.nextDouble() * 3.8,
            color: _palette[_rng.nextInt(_palette.length)],
            maxLife: 0.55 + _rng.nextDouble() * 0.35,
            isStar: i == 0,
          ),
        );
      }
    } else {
      _wandLocalPos = null;
      _wandEmitAccum = 0.0;
      if (_wandTrail.isNotEmpty) {
        _wandTrail.clear();
      }
    }

    _paintTick.value++;

    if (!_ticker.isActive &&
        (_particles.isNotEmpty ||
            _hearts.isNotEmpty ||
            _wandLocalPos != null)) {
      _lastElapsed = null;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted) {
      return;
    }
    final prev = _lastElapsed;
    _lastElapsed = elapsed;
    if (prev == null) {
      return;
    }
    final dt = ((elapsed - prev).inMicroseconds / 1000000.0).clamp(0.0, 0.05);

    if (_wandLocalPos != null) {
      _wandHoldTime += dt;
      _wandEmitAccum += dt;
      while (_wandEmitAccum >= _wandEmitInterval) {
        _wandEmitAccum -= _wandEmitInterval;
        final a = _rng.nextDouble() * math.pi * 2;
        _addParticle(
          _SparkleParticle(
            x: _wandLocalPos!.dx,
            y: _wandLocalPos!.dy,
            vx: math.cos(a) * 28.0,
            vy: -36.0 - _rng.nextDouble() * 44.0,
            size: 2.8 + _rng.nextDouble() * 3.2,
            color: _palette[_rng.nextInt(_palette.length)],
            maxLife: 0.65,
            isStar: true,
          ),
        );
      }
    } else {
      _wandEmitAccum = 0.0;
    }

    final double damp = math.pow(0.94, dt * 60.0).toDouble();
    for (int i = _particles.length - 1; i >= 0; i--) {
      final p = _particles[i];
      p.life += dt;
      if (p.life >= p.maxLife) {
        _particles.removeAt(i);
        continue;
      }
      p.vx *= damp;
      p.vy = p.vy * damp + 28.0 * dt;
      p.x += p.vx * dt;
      p.y += p.vy * dt;
    }

    for (int i = _hearts.length - 1; i >= 0; i--) {
      final h = _hearts[i];
      h.life += dt;
      if (h.life >= _HeartBloom.maxLife) {
        _hearts.removeAt(i);
      }
    }

    _paintTick.value++;

    if (_particles.isEmpty && _hearts.isEmpty && _wandLocalPos == null) {
      _ticker.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isLightSurface =
        Theme.of(context).brightness == Brightness.light;
    return RepaintBoundary(
      child: IgnorePointer(
        child: CustomPaint(
          painter: _SparkleAdditivePainter(
            repaint: _paintTick,
            particles: _particles,
            hearts: _hearts,
            readWandPos: () => _wandLocalPos,
            readWandHoldTime: () => _wandHoldTime,
            wandTrail: _wandTrail,
            isLightSurface: isLightSurface,
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _SparkleAdditivePainter extends CustomPainter {
  _SparkleAdditivePainter({
    required Listenable repaint,
    required this.particles,
    required this.hearts,
    required this.readWandPos,
    required this.readWandHoldTime,
    required this.wandTrail,
    required this.isLightSurface,
  }) : super(repaint: repaint);

  static const double _heartBaseSize = 46.0;
  static final Path _cachedHeartPath = _buildHeartPath(_heartBaseSize);

  final List<_SparkleParticle> particles;
  final List<_HeartBloom> hearts;
  final Offset? Function() readWandPos;
  final double Function() readWandHoldTime;
  final List<Offset> wandTrail;
  final bool isLightSurface;

  Color _adaptColor(Color raw) {
    if (!isLightSurface) return raw;
    return Color.lerp(raw, const Color(0xFFB56576), 0.56)!;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final Offset? wandPos = readWandPos();
    final double wandHoldTime = readWandHoldTime();
    if (particles.isEmpty &&
        hearts.isEmpty &&
        wandPos == null &&
        wandTrail.isEmpty) {
      return;
    }

    final BlendMode glowMode =
        isLightSurface ? BlendMode.srcOver : BlendMode.plus;

    // 1. 仙女棒流光丝带拖尾
    if (wandTrail.length >= 2) {
      final trailColor =
          isLightSurface ? const Color(0xFFC48A47) : AppTheme.accentGold;
      final trailPaint = Paint()
        ..blendMode = glowMode
        ..strokeCap = StrokeCap.round;
      for (int i = 1; i < wandTrail.length; i++) {
        final ratio = i / wandTrail.length;
        trailPaint
          ..strokeWidth = ratio * 6.5
          ..color = trailColor.withValues(
            alpha: ratio * (isLightSurface ? 0.62 : 0.55),
          );
        canvas.drawLine(wandTrail[i - 1], wandTrail[i], trailPaint);
      }
    }

    // 2. 长按前 250ms 向心聚拢呼吸暖金光核
    if (wandPos != null) {
      final chargeT = (wandHoldTime / 0.25).clamp(0.0, 1.0);
      final pulse = 1.0 + 0.14 * math.sin(wandHoldTime * 12.0);
      final coreRadius = (46.0 - 20.0 * chargeT) * pulse;

      final glowPaint = Paint()
        ..blendMode = glowMode
        ..shader = RadialGradient(
          colors: isLightSurface
              ? <Color>[
                  const Color(0xFFFFF4DC).withValues(alpha: 0.85),
                  const Color(0xFFC98B4B).withValues(alpha: 0.48),
                  AppTheme.accentRose.withValues(alpha: 0.20),
                  Colors.transparent,
                ]
              : <Color>[
                  Colors.white.withValues(alpha: 0.78),
                  AppTheme.accentGold.withValues(alpha: 0.45),
                  AppTheme.accentRoseGlow.withValues(alpha: 0.18),
                  Colors.transparent,
                ],
          stops: const <double>[0.0, 0.35, 0.72, 1.0],
        ).createShader(Rect.fromCircle(center: wandPos, radius: coreRadius));
      canvas.drawCircle(wandPos, coreRadius, glowPaint);
    }

    // 3. 辉光四芒星与微光粒子（复用单个 Path 降低 GC 压力）
    final paint = Paint()..blendMode = glowMode;
    final Path starPath = Path();
    for (final p in particles) {
      final progress = (p.life / p.maxLife).clamp(0.0, 1.0);
      final alpha = (1.0 - Curves.easeIn.transform(progress)).clamp(0.0, 1.0);
      final r = p.size * (1.0 - progress * 0.30);
      paint.color = _adaptColor(p.color).withValues(alpha: alpha * 0.92);

      if (p.isStar) {
        starPath
          ..reset()
          ..moveTo(p.x, p.y - r * 1.55)
          ..quadraticBezierTo(p.x, p.y, p.x + r * 1.55, p.y)
          ..quadraticBezierTo(p.x, p.y, p.x, p.y + r * 1.55)
          ..quadraticBezierTo(p.x, p.y, p.x - r * 1.55, p.y)
          ..quadraticBezierTo(p.x, p.y, p.x, p.y - r * 1.55)
          ..close();
        canvas.drawPath(starPath, paint);
      } else {
        canvas.drawCircle(Offset(p.x, p.y), r * 0.65, paint);
      }
    }

    // 4. 双击指尖柔光波纹环 + 立体微倾渐变爱心弹跳浮升
    const Rect heartRect = Rect.fromLTWH(
      -_heartBaseSize,
      -_heartBaseSize,
      _heartBaseSize * 2,
      _heartBaseSize * 2,
    );
    for (final h in hearts) {
      final p = (h.life / _HeartBloom.maxLife).clamp(0.0, 1.0);
      final Color heartPrimary = isLightSurface
          ? Color.lerp(h.primaryColor, AppTheme.accentRose, 0.5)!
          : h.primaryColor;
      final Color heartSecondary = isLightSurface
          ? Color.lerp(h.secondaryColor, AppTheme.accentRoseGlow, 0.55)!
          : h.secondaryColor;

      if (p < 0.72) {
        final ringT = Curves.easeOutCubic.transform((p / 0.72).clamp(0.0, 1.0));
        final ringRadius = 14.0 + 62.0 * ringT;
        final ringAlpha = (1.0 - ringT) * (isLightSurface ? 0.58 : 0.65);
        final ringPaint = Paint()
          ..blendMode = glowMode
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4 * (1.0 - ringT * 0.65)
          ..color = heartPrimary.withValues(alpha: ringAlpha);
        canvas.drawCircle(Offset(h.x, h.y), ringRadius, ringPaint);
      }

      final double scale;
      if (p < 0.24) {
        final u = Curves.easeOutBack.transform((p / 0.24).clamp(0.0, 1.0));
        scale = 0.25 + 0.97 * u;
      } else if (p < 0.42) {
        final u = Curves.easeInOut.transform(((p - 0.24) / 0.18).clamp(0.0, 1.0));
        scale = 1.22 - 0.22 * u;
      } else {
        final u = Curves.easeOut.transform(((p - 0.42) / 0.58).clamp(0.0, 1.0));
        scale = 1.0 + 0.18 * u;
      }

      final double liftT = p <= 0.26
          ? 0.0
          : Curves.easeOut.transform(((p - 0.26) / 0.74).clamp(0.0, 1.0));
      final double offsetY = -46.0 * liftT;
      final double alpha = p < 0.12
          ? (p / 0.12)
          : p < 0.44
              ? 1.0
              : (1.0 - Curves.easeIn.transform(((p - 0.44) / 0.56).clamp(0.0, 1.0)))
                  .clamp(0.0, 1.0);

      canvas.save();
      canvas.translate(h.x, h.y + offsetY);
      canvas.rotate(h.tilt * (1.0 - 0.25 * liftT));
      canvas.scale(scale, scale);

      // 外层径向柔光晕（替代 MaskFilter.blur，避免逐帧高斯离屏滤波开销）
      const double haloRadius = _heartBaseSize * 1.05;
      final glowPaint = Paint()
        ..blendMode = glowMode
        ..shader = RadialGradient(
          colors: <Color>[
            heartPrimary.withValues(alpha: alpha * (isLightSurface ? 0.34 : 0.48)),
            heartPrimary.withValues(alpha: alpha * (isLightSurface ? 0.12 : 0.18)),
            Colors.transparent,
          ],
          stops: const <double>[0.0, 0.52, 1.0],
        ).createShader(
          const Rect.fromLTWH(
            -haloRadius,
            -haloRadius - 4.0,
            haloRadius * 2,
            haloRadius * 2,
          ),
        );
      canvas.drawCircle(const Offset(0, -4.0), haloRadius, glowPaint);

      final fillPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            heartSecondary.withValues(alpha: alpha),
            heartPrimary.withValues(alpha: alpha),
          ],
        ).createShader(heartRect);
      canvas.drawPath(_cachedHeartPath, fillPaint);

      final rimPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Colors.white.withValues(alpha: alpha * 0.46);
      canvas.drawPath(_cachedHeartPath, rimPaint);

      canvas.restore();
    }
  }

  static Path _buildHeartPath(double s) {
    final path = Path()
      ..moveTo(0, s * 0.34)
      ..cubicTo(
        -s * 0.92,
        -s * 0.16,
        -s * 0.72,
        -s * 0.88,
        0,
        -s * 0.36,
      )
      ..cubicTo(
        s * 0.72,
        -s * 0.88,
        s * 0.92,
        -s * 0.16,
        0,
        s * 0.34,
      )
      ..close();
    return path;
  }

  @override
  bool shouldRepaint(covariant _SparkleAdditivePainter oldDelegate) {
    return oldDelegate.isLightSurface != isLightSurface ||
        oldDelegate.particles != particles ||
        oldDelegate.hearts != hearts ||
        oldDelegate.wandTrail != wandTrail;
  }
}
