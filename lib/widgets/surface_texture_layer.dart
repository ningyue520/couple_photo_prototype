import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';

/// V7.1 程序化实体纸面/暗房/石膏材质背景层（静态 RepaintBoundary 隔离，零帧率开销）：
/// 根据当前 [GallerySurfaceTexture] 在「远看纯净、近看触手可及」的 6%–14% 柔和透明度区间内，
/// 精准还原棉麻十字织纹、海风竖向亚麻、宣纸草木竹笺、35mm 暗房颗粒与美术馆建筑微网格。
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
            accentColor: pack.accent,
            secondaryAccentColor: pack.secondaryAccent,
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
    required this.secondaryAccentColor,
  });

  final GallerySurfaceTexture texture;
  final bool isLight;
  final Color inkColor;
  final Color accentColor;
  final Color secondaryAccentColor;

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

  /// 午后暖纸：棉麻十字织纹 + 左上浅暖阳柔漫射 + 纸浆纤维微粒。
  void _paintCottonPaper(Canvas canvas, Size size) {
    // 左上浅暖阳柔漫射
    final sunGlow = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.78, -0.86),
        radius: 1.15,
        colors: <Color>[
          const Color(0xFFFFFCF5).withValues(alpha: 0.34),
          const Color(0xFFFFF8EC).withValues(alpha: 0.10),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.45, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, sunGlow);

    // 清晰柔和的棉麻十字织纹
    final horizontalWeave = Paint()
      ..color = inkColor.withValues(alpha: 0.064)
      ..strokeWidth = 0.65;
    const double hStep = 16.0;
    for (double y = 8; y < size.height; y += hStep) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), horizontalWeave);
    }

    final verticalWeave = Paint()
      ..color = secondaryAccentColor.withValues(alpha: 0.072)
      ..strokeWidth = 0.6;
    const double vStep = 20.0;
    for (double x = 10; x < size.width; x += vStep) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), verticalWeave);
    }

    // 纸浆纤维微粒
    final pulpDotPaint = Paint()..color = accentColor.withValues(alpha: 0.105);
    final pulpFiberPaint = Paint()
      ..color = inkColor.withValues(alpha: 0.075)
      ..strokeWidth = 0.75
      ..strokeCap = StrokeCap.round;
    final rng = math.Random(17);
    for (int i = 0; i < 88; i++) {
      final dx = rng.nextDouble() * size.width;
      final dy = rng.nextDouble() * size.height;
      canvas.drawCircle(
        Offset(dx, dy),
        0.65 + rng.nextDouble() * 0.75,
        pulpDotPaint,
      );
    }
    for (int i = 0; i < 36; i++) {
      final dx = rng.nextDouble() * size.width;
      final dy = rng.nextDouble() * size.height;
      final angle = rng.nextDouble() * math.pi;
      final len = 3.0 + rng.nextDouble() * 5.0;
      canvas.drawLine(
        Offset(dx, dy),
        Offset(dx + math.cos(angle) * len, dy + math.sin(angle) * len),
        pulpFiberPaint,
      );
    }
  }

  /// 海盐晴空：海风竖向亚麻细纹 + 顶部晴朗柔白晨光梯度。
  void _paintSeaMistLinen(Canvas canvas, Size size) {
    // 顶部晴朗柔白晨光梯度（克制 16%，保住 #E4EEF3 画布与白卡色阶反差）
    final morningWash = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[
          Colors.white.withValues(alpha: 0.16),
          Colors.white.withValues(alpha: 0.05),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.34, 0.68],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, morningWash);

    // 海风竖向亚麻主细纹与错落高光丝线
    final mainVertical = Paint()
      ..color = accentColor.withValues(alpha: 0.085)
      ..strokeWidth = 0.7;
    final highlightVertical = Paint()
      ..color = Colors.white.withValues(alpha: 0.13)
      ..strokeWidth = 0.5;
    const double step = 14.0;
    for (double x = 6; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), mainVertical);
      canvas.drawLine(
        Offset(x + 7, 0),
        Offset(x + 7, size.height),
        highlightVertical,
      );
    }

    // 极轻横向亚麻纬线，增强海雾织布感
    final crossWeft = Paint()
      ..color = accentColor.withValues(alpha: 0.042)
      ..strokeWidth = 0.5;
    for (double y = 24; y < size.height; y += 44.0) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), crossWeft);
    }
  }

  /// 山野茶笺：宣纸草木短纤维 + 淡雅竖向竹笺暗格纹。
  void _paintHandmadeFiber(Canvas canvas, Size size) {
    // 淡雅竖向竹笺暗格纹（古籍乌丝栏气韵）
    final bambooColPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.095)
      ..strokeWidth = 0.75;
    const double colStep = 34.0;
    for (double x = 18; x < size.width; x += colStep) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), bambooColPaint);
    }

    final bambooRowPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.055)
      ..strokeWidth = 0.55;
    const double rowStep = 68.0;
    for (double y = 32; y < size.height; y += rowStep) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), bambooRowPaint);
    }

    // 宣纸草木短纤维
    final herbFiberPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.125)
      ..strokeWidth = 0.9
      ..strokeCap = StrokeCap.round;
    final stemFiberPaint = Paint()
      ..color = secondaryAccentColor.withValues(alpha: 0.115)
      ..strokeWidth = 0.75
      ..strokeCap = StrokeCap.round;
    final rng = math.Random(42);
    for (int i = 0; i < 96; i++) {
      final dx = rng.nextDouble() * size.width;
      final dy = rng.nextDouble() * size.height;
      final angle = rng.nextDouble() * math.pi;
      final len = 4.5 + rng.nextDouble() * 7.5;
      final paint = i.isEven ? herbFiberPaint : stemFiberPaint;
      canvas.drawLine(
        Offset(dx, dy),
        Offset(dx + math.cos(angle) * len, dy + math.sin(angle) * len),
        paint,
      );
    }
  }

  /// 晚风映室：35mm 细颗粒 + 左上暖钨丝暗房柔晕。
  void _paintFilmGrainDark(Canvas canvas, Size size) {
    // 左上暖钨丝暗房柔晕
    final tungstenGlow = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.52, -0.78),
        radius: 1.15,
        colors: <Color>[
          accentColor.withValues(alpha: 0.135),
          secondaryAccentColor.withValues(alpha: 0.055),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.45, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, tungstenGlow);

    // 35mm 细银盐颗粒
    final silverGrainPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.072);
    final warmGrainPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.095);
    final rng = math.Random(35);
    for (int i = 0; i < 168; i++) {
      final dx = rng.nextDouble() * size.width;
      final dy = rng.nextDouble() * size.height;
      final radius = 0.5 + rng.nextDouble() * 0.55;
      canvas.drawCircle(
        Offset(dx, dy),
        radius,
        i % 3 == 0 ? warmGrainPaint : silverGrainPaint,
      );
    }
  }

  /// 釉白画集：冷灰石膏极净建筑微网格 + 素面展墙顶射高光。
  void _paintPorcelainMatte(Canvas canvas, Size size) {
    // 素面展墙顶射洗墙高光（克制 17%，保住 #EAEAE6 冷灰石膏与纯白展卡反差）
    final wallLight = Paint()
      ..shader = RadialGradient(
        center: const Alignment(0.0, -0.82),
        radius: 1.08,
        colors: <Color>[
          Colors.white.withValues(alpha: 0.17),
          Colors.white.withValues(alpha: 0.05),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.40, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, wallLight);

    // 冷灰石膏极净建筑微网格
    final gridPaint = Paint()
      ..color = inkColor.withValues(alpha: 0.068)
      ..strokeWidth = 0.55;
    const double cell = 28.0;
    for (double x = 20; x < size.width; x += cell) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (double y = 20; y < size.height; y += cell) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    // 每 4 格交点极克制建筑校准微十字
    final crossPaint = Paint()
      ..color = inkColor.withValues(alpha: 0.115)
      ..strokeWidth = 0.7;
    const double majorStep = cell * 4;
    for (double x = 20; x < size.width; x += majorStep) {
      for (double y = 20; y < size.height; y += majorStep) {
        canvas.drawLine(Offset(x - 2.5, y), Offset(x + 2.5, y), crossPaint);
        canvas.drawLine(Offset(x, y - 2.5), Offset(x, y + 2.5), crossPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SurfaceTexturePainter oldDelegate) {
    return oldDelegate.texture != texture ||
        oldDelegate.isLight != isLight ||
        oldDelegate.inkColor != inkColor ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.secondaryAccentColor != secondaryAccentColor;
  }
}
