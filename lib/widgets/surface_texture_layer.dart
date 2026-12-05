import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';

/// V7.2 极净纯色顶部色温漫光层（RepaintBoundary + IgnorePointer 零帧率开销）：
/// 彻底零线条、零圆点、零颗粒杂色，仅在纯色画布之上铺陈极淡的顶部柔和色温漫射光。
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
          painter: _PureAmbientWashPainter(
            themeId: pack.id,
            isLight: theme.isLight,
            accentColor: pack.accent,
            secondaryAccentColor: pack.secondaryAccent,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _PureAmbientWashPainter extends CustomPainter {
  const _PureAmbientWashPainter({
    required this.themeId,
    required this.isLight,
    required this.accentColor,
    required this.secondaryAccentColor,
  });

  final GalleryThemeId themeId;
  final bool isLight;
  final Color accentColor;
  final Color secondaryAccentColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final Color topGlowColor = switch (themeId) {
      GalleryThemeId.warmPaper => const Color(0xFFFFFFFF),
      GalleryThemeId.seaSalt => const Color(0xFFFFFFFF),
      GalleryThemeId.teaHerb => const Color(0xFFFFFFFF),
      GalleryThemeId.porcelain => const Color(0xFFFFFFFF),
      GalleryThemeId.eveningCinema => accentColor,
      GalleryThemeId.graphiteSlate => const Color(0xFFE4E6EE),
    };

    final double primaryAlpha = switch (themeId) {
      GalleryThemeId.warmPaper => 0.18,
      GalleryThemeId.seaSalt => 0.19,
      GalleryThemeId.teaHerb => 0.17,
      GalleryThemeId.porcelain => 0.15,
      GalleryThemeId.eveningCinema => 0.10,
      GalleryThemeId.graphiteSlate => 0.08,
    };

    final double midAlpha = isLight ? 0.055 : 0.035;

    final Paint washPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.22, -0.88),
        radius: 1.05,
        colors: <Color>[
          topGlowColor.withValues(alpha: primaryAlpha),
          secondaryAccentColor.withValues(alpha: midAlpha),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.48, 1.0],
      ).createShader(Offset.zero & size);

    canvas.drawRect(Offset.zero & size, washPaint);
  }

  @override
  bool shouldRepaint(covariant _PureAmbientWashPainter oldDelegate) {
    return oldDelegate.themeId != themeId ||
        oldDelegate.isLight != isLight ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.secondaryAccentColor != secondaryAccentColor;
  }
}
