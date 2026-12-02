import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// V3 心动微光与「仙女棒流光星轨」控制器。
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
  const SparkleClusterRequest({required this.origin, required this.count});
  final Offset origin;
  final int count;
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
  late final Ticker _ticker;
  final List<_SparkleParticle> _particles = <_SparkleParticle>[];
  final List<Offset> _wandTrail = <Offset>[];
  final math.Random _rng = math.Random();

  Duration? _lastElapsed;
  Offset? _wandLocalPos;
  double _wandHoldTime = 0.0;

  static const List<Color> _palette = <Color>[
    AppTheme.accentGold,
    Color(0xFFFFF8EE),
    AppTheme.accentRoseGlow,
    Color(0xFFFFD8AC),
  ];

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

    // 1. 处理离散绽放请求
    final requests = widget.controller.drainRequests();
    for (final req in requests) {
      final local = toLocal(req.origin);
      for (int i = 0; i < req.count; i++) {
        final angle = _rng.nextDouble() * math.pi * 2;
        final speed = 60.0 + _rng.nextDouble() * 175.0;
        _particles.add(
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
        _wandTrail.clear();
      }
      _wandLocalPos = localWand;
      _wandTrail.add(localWand);
      if (_wandTrail.length > 26) {
        _wandTrail.removeAt(0);
      }
      // 拖动沿途持续撒落微粒
      for (int i = 0; i < 3; i++) {
        final a = _rng.nextDouble() * math.pi * 2;
        final s = 18.0 + _rng.nextDouble() * 68.0;
        _particles.add(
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
      if (_wandTrail.isNotEmpty) {
        _wandTrail.clear();
      }
    }

    if (!_ticker.isActive &&
        (_particles.isNotEmpty || _wandLocalPos != null)) {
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

    setState(() {
      if (_wandLocalPos != null) {
        _wandHoldTime += dt;
        // 静止按住期间缓慢冒出向上飘的微光碎星
        if (_rng.nextDouble() < 0.45) {
          final a = _rng.nextDouble() * math.pi * 2;
          _particles.add(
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
      }

      for (int i = _particles.length - 1; i >= 0; i--) {
        final p = _particles[i];
        p.life += dt;
        if (p.life >= p.maxLife) {
          _particles.removeAt(i);
          continue;
        }
        p.vx *= 0.94;
        p.vy = p.vy * 0.94 + 28.0 * dt;
        p.x += p.vx * dt;
        p.y += p.vy * dt;
      }

      if (_particles.isEmpty && _wandLocalPos == null) {
        _ticker.stop();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        painter: _SparkleAdditivePainter(
          particles: _particles,
          wandPos: _wandLocalPos,
          wandHoldTime: _wandHoldTime,
          wandTrail: _wandTrail,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _SparkleAdditivePainter extends CustomPainter {
  _SparkleAdditivePainter({
    required this.particles,
    required this.wandPos,
    required this.wandHoldTime,
    required this.wandTrail,
  });

  final List<_SparkleParticle> particles;
  final Offset? wandPos;
  final double wandHoldTime;
  final List<Offset> wandTrail;

  @override
  void paint(Canvas canvas, Size size) {
    if (particles.isEmpty && wandPos == null && wandTrail.isEmpty) {
      return;
    }

    // 1. 仙女棒流光丝带拖尾（Additive Glow）
    if (wandTrail.length >= 2) {
      for (int i = 1; i < wandTrail.length; i++) {
        final ratio = i / wandTrail.length;
        final trailPaint = Paint()
          ..blendMode = BlendMode.plus
          ..strokeCap = StrokeCap.round
          ..strokeWidth = ratio * 6.5
          ..color = AppTheme.accentGold.withValues(alpha: ratio * 0.55);
        canvas.drawLine(wandTrail[i - 1], wandTrail[i], trailPaint);
      }
    }

    // 2. 长按前 250ms 向心聚拢呼吸暖金光核
    if (wandPos != null) {
      final chargeT = (wandHoldTime / 0.25).clamp(0.0, 1.0);
      final pulse = 1.0 + 0.14 * math.sin(wandHoldTime * 12.0);
      final coreRadius = (46.0 - 20.0 * chargeT) * pulse;

      final glowPaint = Paint()
        ..blendMode = BlendMode.plus
        ..shader = RadialGradient(
          colors: <Color>[
            Colors.white.withValues(alpha: 0.78),
            AppTheme.accentGold.withValues(alpha: 0.45),
            AppTheme.accentRoseGlow.withValues(alpha: 0.18),
            Colors.transparent,
          ],
          stops: const <double>[0.0, 0.35, 0.72, 1.0],
        ).createShader(Rect.fromCircle(center: wandPos!, radius: coreRadius));
      canvas.drawCircle(wandPos!, coreRadius, glowPaint);
    }

    // 3. 辉光四芒星与微光粒子
    final paint = Paint()..blendMode = BlendMode.plus;
    for (final p in particles) {
      final progress = (p.life / p.maxLife).clamp(0.0, 1.0);
      final alpha = (1.0 - Curves.easeIn.transform(progress)).clamp(0.0, 1.0);
      final r = p.size * (1.0 - progress * 0.30);
      paint.color = p.color.withValues(alpha: alpha * 0.92);

      if (p.isStar) {
        final path = Path()
          ..moveTo(p.x, p.y - r * 1.55)
          ..quadraticBezierTo(p.x, p.y, p.x + r * 1.55, p.y)
          ..quadraticBezierTo(p.x, p.y, p.x, p.y + r * 1.55)
          ..quadraticBezierTo(p.x, p.y, p.x - r * 1.55, p.y)
          ..quadraticBezierTo(p.x, p.y, p.x, p.y - r * 1.55)
          ..close();
        canvas.drawPath(path, paint);
      } else {
        canvas.drawCircle(Offset(p.x, p.y), r * 0.65, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SparkleAdditivePainter oldDelegate) => true;
}
