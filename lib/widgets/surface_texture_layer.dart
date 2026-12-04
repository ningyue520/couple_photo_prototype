import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';

/// 轻量级程序化纸面/暗房材质微纹背景层（静态 RepaintBoundary 隔离，零帧率开销）：
/// 根据当前 [GallerySurfaceTexture] 呈现极低对比度的真实物理肌理（远看极简干净，近看有纸张/胶片呼吸感）。
class SurfaceTextureLayer extends StatelessWidget {
  const SurfaceTextureLayer({
    super.key,
    required this.theme,
  });

  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    return RepaintBoundary(
      child: IgnorePointer(
        child: CustomPaint(
          painter: _SurfaceTexturePainter(
            texture: pack.surfaceTexture,
            isLight: theme.isLight,
            inkColor: theme.textPrimary,
            accentColor: pack.secondaryAccent,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _SurfaceTexturePainter extends CustomPainter {
  const _SurfaceTexturePainter({
    required this.texture,
    required this.isLight,
    required this.inkColor,
    required this.accentColor,
  });

  final GallerySurfaceTexture texture;
  final bool isLight;
  final Color inkColor;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    switch (texture) {
      case GallerySurfaceTexture.cottonPaper:
        _paintCottonPaper(canvas, size);
      case GallerySurfaceTexture.seaMistLinen:
        _paintSeaMistLinen(canvas, size);
      case GallerySurfaceTexture.handmadeFiber:
        _paintHandmadeFiber(canvas, size);
      case GallerySurfaceTexture.filmGrainDark:
        _paintFilmGrainDark(canvas, size);
      case GallerySurfaceTexture.porcelainMatte:
        _paintPorcelainMatte(canvas, size);
    }
  }

  void _paintCottonPaper(Canvas canvas, Size size) {
    final weavePaint = Paint()
      ..color = inkColor.withValues(alpha: 0.018)
      ..strokeWidth = 0.6;
    const double step = 28.0;
    for (double y = 12; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), weavePaint);
    }
    final specklePaint = Paint()..color = accentColor.withValues(alpha: 0.045);
    final rng = math.Random(17);
    for (int i = 0; i < 48; i++) {
      final dx = rng.nextDouble() * size.width;
      final dy = rng.nextDouble() * size.height;
      canvas.drawCircle(Offset(dx, dy), 0.75 + rng.nextDouble() * 0.6, specklePaint);
    }
  }

  void _paintSeaMistLinen(Canvas canvas, Size size) {
    final verticalPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.032)
      ..strokeWidth = 0.6;
    const double step = 22.0;
    for (double x = 8; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), verticalPaint);
    }
    final wash = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[
          Colors.white.withValues(alpha: 0.24),
          Colors.transparent,
        ],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, wash);
  }

  void _paintHandmadeFiber(Canvas canvas, Size size) {
    final fiberPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.05)
      ..strokeWidth = 0.8
      ..strokeCap = StrokeCap.round;
    final rng = math.Random(42);
    for (int i = 0; i < 42; i++) {
      final dx = rng.nextDouble() * size.width;
      final dy = rng.nextDouble() * size.height;
      final angle = rng.nextDouble() * math.pi;
      final len = 4.0 + rng.nextDouble() * 6.0;
      canvas.drawLine(
        Offset(dx, dy),
        Offset(dx + math.cos(angle) * len, dy + math.sin(angle) * len),
        fiberPaint,
      );
    }
  }

  void _paintFilmGrainDark(Canvas canvas, Size size) {
    final grainPaint = Paint()..color = Colors.white.withValues(alpha: 0.022);
    final rng = math.Random(35);
    for (int i = 0; i < 72; i++) {
      final dx = rng.nextDouble() * size.width;
      final dy = rng.nextDouble() * size.height;
      canvas.drawCircle(Offset(dx, dy), 0.65 + rng.nextDouble() * 0.45, grainPaint);
    }
    final warmGlow = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.45, -0.75),
        radius: 1.1,
        colors: <Color>[
          accentColor.withValues(alpha: 0.075),
          Colors.transparent,
        ],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, warmGlow);
  }

  void _paintPorcelainMatte(Canvas canvas, Size size) {
    final subtleHighlight = Paint()
      ..shader = RadialGradient(
        center: const Alignment(0.0, -0.65),
        radius: 1.05,
        colors: <Color>[
          Colors.white.withValues(alpha: 0.28),
          Colors.transparent,
        ],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, subtleHighlight);
  }

  @override
  bool shouldRepaint(covariant _SurfaceTexturePainter oldDelegate) {
    return oldDelegate.texture != texture ||
        oldDelegate.isLight != isLight ||
        oldDelegate.inkColor != inkColor ||
        oldDelegate.accentColor != accentColor;
  }
}
