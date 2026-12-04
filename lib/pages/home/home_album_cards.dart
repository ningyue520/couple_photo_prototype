import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/gallery_theme_pack.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/card_swap_stack.dart';
import '../../widgets/framed_photo_shell.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';

/// 分类空画廊引导状态：默认包裹随五套主题换装的实体空白装裱卡 [HomeEmptyGalleryCard]，
/// 亦支持各视觉分支注入专属桌面/陈列空态场景 [customBody]。
class HomeEmptyCategoryState extends StatelessWidget {
  const HomeEmptyCategoryState({
    super.key,
    required this.category,
    required this.theme,
    required this.safeBottom,
    required this.onCreateAlbum,
    this.customBody,
  });

  final String category;
  final AdaptivePhotoTheme theme;
  final double safeBottom;
  final VoidCallback onCreateAlbum;
  final Widget? customBody;

  @override
  Widget build(BuildContext context) {
    final Widget content = customBody ??
        Padding(
          padding: EdgeInsets.fromLTRB(24, 8, 24, safeBottom + 104),
          child: Center(
            child: HomeEmptyGalleryCard(
              category: category,
              theme: theme,
              onCreateAlbum: onCreateAlbum,
            ),
          ),
        );
    // 已处于外层纵向 CustomScrollView(SliverFillRemaining) 内时复用外层滚动，避免双 Scrollable 冲突；
    // 独立嵌入固定高度容器时自动套 SingleChildScrollView 防止极小屏遇手势条溢出。
    if (Scrollable.maybeOf(context, axis: Axis.vertical) != null) {
      return content;
    }
    return SingleChildScrollView(
      primary: false,
      physics: const BouncingScrollPhysics(),
      child: content,
    );
  }
}

/// V7.1 五套主题实体空白装裱引导卡片：
/// 分别呈现拍立得相纸 / 邮戳插角明信片 / 宋式折角双线笺 / 35mm 空底片框 / 美术馆 FIG.00 直角展签。
class HomeEmptyGalleryCard extends StatelessWidget {
  const HomeEmptyGalleryCard({
    super.key,
    required this.category,
    required this.theme,
    required this.onCreateAlbum,
  });

  final String category;
  final AdaptivePhotoTheme theme;
  final VoidCallback onCreateAlbum;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final style = pack.frameStyle;
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final double ctaRadius = pack.controlPillRadius;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);

    final Color borderColor = switch (style) {
      GalleryFrameStyle.specimenDoubleLine => pack.accent.withValues(alpha: 0.56),
      GalleryFrameStyle.cinema35mm => pack.accent.withValues(alpha: 0.36),
      GalleryFrameStyle.galleryRecessedMat => pack.cardBorder,
      GalleryFrameStyle.postcardTape => pack.accent.withValues(alpha: 0.28),
      GalleryFrameStyle.classicPaperBorder => theme.cardBorderColor,
    };

    final List<BoxShadow> shadows = isPorcelain || pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : <BoxShadow>[
            BoxShadow(
              color: theme.subtleShadowColor,
              blurRadius: 20,
              offset: const Offset(0, 8),
            ),
          ];

    final Widget titleAndCta = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          category == '全部' ? '私人画廊还是空的' : '「$category」里还没有相册',
          textAlign: TextAlign.center,
          style: AppTheme.chapterQuoteStyle.copyWith(
            color: theme.textPrimary,
            fontSize: 15.5,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          category == '全部'
              ? '新建第一本专属影集，把合照与日常装裱进相纸'
              : '新建一本专属影集，把合照与风景按主题收进画廊',
          textAlign: TextAlign.center,
          style: AppTheme.secondaryMetaStyle.copyWith(
            color: theme.textSecondary,
            fontSize: 12.2,
          ),
        ),
        const SizedBox(height: 15),
        SpringPressable(
          onTap: onCreateAlbum,
          borderRadius: ctaRadius,
          rippleColor: theme.accent,
          child: AnimatedContainer(
            duration: switchDuration,
            curve: pack.switchCurve,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(ctaRadius),
              color: theme.controlActiveBg,
            ),
            child: Text(
              category == '全部' ? '创建第一本相册' : '创建「$category」相册',
              textAlign: TextAlign.center,
              style: ThemeTypography.bodyStyle(
                color: theme.controlActiveFg,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ],
    );

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: AnimatedContainer(
        duration: switchDuration,
        curve: pack.switchCurve,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(pack.cardRadius),
          color: theme.paperFrameBg,
          border: Border.all(
            color: borderColor,
            width: pack.cardBorderWidth,
          ),
          boxShadow: shadows,
        ),
        child: Stack(
          children: <Widget>[
            if (style == GalleryFrameStyle.specimenDoubleLine)
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _EmptySpecimenFramePainter(
                        accentColor: pack.accent,
                      ),
                    ),
                  ),
                ),
              ),
            if (style == GalleryFrameStyle.postcardTape)
              Positioned(
                right: 14,
                bottom: 10,
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      size: const Size(52, 22),
                      painter: _EmptyPostcardStampPainter(
                        color: pack.accent.withValues(alpha: 0.24),
                      ),
                    ),
                  ),
                ),
              ),
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (style == GalleryFrameStyle.cinema35mm)
                  SizedBox(
                    height: 14,
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _EmptyCinemaSprocketPainter(
                          rimColor: pack.accent.withValues(alpha: 0.38),
                        ),
                      ),
                    ),
                  ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    style == GalleryFrameStyle.specimenDoubleLine ? 20 : 16,
                    style == GalleryFrameStyle.cinema35mm ? 10 : 16,
                    style == GalleryFrameStyle.specimenDoubleLine ? 20 : 16,
                    style == GalleryFrameStyle.cinema35mm ? 12 : 18,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _buildThemeBlankAperture(pack),
                      if (style == GalleryFrameStyle.classicPaperBorder) ...<Widget>[
                        const SizedBox(height: 10),
                        RepaintBoundary(
                          child: CustomPaint(
                            size: const Size(double.infinity, 2),
                            painter: _EmptyDebossedRulePainter(
                              shadowColor: pack.textPrimary.withValues(
                                alpha: 0.11,
                              ),
                              highlightColor: Colors.white.withValues(
                                alpha: 0.86,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (style == GalleryFrameStyle.galleryRecessedMat) ...<Widget>[
                        const SizedBox(height: 7),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: <Widget>[
                            Container(
                              width: 5.5,
                              height: 5.5,
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: pack.textPrimary.withValues(
                                    alpha: 0.72,
                                  ),
                                  width: 0.85,
                                ),
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'FIG.00',
                              textScaler: TextScaler.noScaling,
                              style: ThemeTypography.metaStyle(
                                color: pack.textPrimary.withValues(alpha: 0.78),
                                fontSize: 9.2,
                                letterSpacing: 1.2,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Container(
                          height: 0.8,
                          color: pack.cardBorder.withValues(alpha: 0.55),
                        ),
                      ],
                      const SizedBox(height: 13),
                      titleAndCta,
                    ],
                  ),
                ),
                if (style == GalleryFrameStyle.cinema35mm)
                  SizedBox(
                    height: 15,
                    child: Stack(
                      alignment: Alignment.center,
                      children: <Widget>[
                        Positioned.fill(
                          child: RepaintBoundary(
                            child: CustomPaint(
                              painter: _EmptyCinemaSprocketPainter(
                                rimColor: pack.accent.withValues(alpha: 0.38),
                                reserveRightWidth: 68,
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          right: 10,
                          child: Text(
                            'FILM · 00A',
                            textScaler: TextScaler.noScaling,
                            style: ThemeTypography.metaStyle(
                              color: pack.accent.withValues(alpha: 0.86),
                              fontSize: 8.4,
                              letterSpacing: 0.9,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildThemeBlankAperture(GalleryThemePack pack) {
    final style = pack.frameStyle;
    final Widget iconCore = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(
          pack.usesHardEditorialOutline ? 2.5 : (pack.dockRadius >= 24 ? 99 : 8),
        ),
        color: theme.accent.withValues(alpha: theme.isLight ? 0.11 : 0.18),
      ),
      child: Icon(
        style == GalleryFrameStyle.cinema35mm
            ? Icons.local_movies_outlined
            : Icons.photo_album_outlined,
        size: 22,
        color: theme.accent,
      ),
    );

    switch (style) {
      case GalleryFrameStyle.classicPaperBorder:
        return RepaintBoundary(
          child: CustomPaint(
            painter: _DashedMatFramePainter(
              color: theme.accent.withValues(alpha: 0.42),
              radius: pack.photoRadius,
            ),
            child: Container(
              width: double.infinity,
              height: 86,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(pack.photoRadius),
                color: pack.canvasBase.withValues(alpha: 0.36),
              ),
              child: iconCore,
            ),
          ),
        );
      case GalleryFrameStyle.postcardTape:
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Container(
              width: double.infinity,
              height: 86,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(pack.photoRadius),
                color: pack.canvasBase.withValues(alpha: 0.48),
                border: Border.all(
                  color: pack.accent.withValues(alpha: 0.25),
                  width: 0.8,
                ),
              ),
              child: iconCore,
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _EmptyPostcardCornersPainter(
                      accentColor: pack.accent,
                      paperColor: pack.paperSurface,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      case GalleryFrameStyle.specimenDoubleLine:
        return Container(
          width: double.infinity,
          height: 84,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(pack.photoRadius),
            color: pack.canvasBase.withValues(alpha: 0.52),
            border: Border.all(
              color: pack.accent.withValues(alpha: 0.32),
              width: 0.75,
            ),
          ),
          child: iconCore,
        );
      case GalleryFrameStyle.cinema35mm:
        return Container(
          width: double.infinity,
          height: 84,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(pack.photoRadius),
            color: const Color(0xFF151210),
            border: Border.all(
              color: pack.accent.withValues(alpha: 0.30),
              width: 0.8,
            ),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _EmptyCinemaReticlePainter(
                        color: pack.accent.withValues(alpha: 0.26),
                      ),
                    ),
                  ),
                ),
              ),
              iconCore,
            ],
          ),
        );
      case GalleryFrameStyle.galleryRecessedMat:
        return RepaintBoundary(
          child: CustomPaint(
            painter: _EmptyPorcelainMatPainter(inkColor: pack.textPrimary),
            child: Container(
              width: double.infinity,
              height: 86,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(pack.photoRadius),
                color: pack.canvasBase.withValues(alpha: 0.45),
              ),
              child: iconCore,
            ),
          ),
        );
    }
  }
}

class _EmptyDebossedRulePainter extends CustomPainter {
  const _EmptyDebossedRulePainter({
    required this.shadowColor,
    required this.highlightColor,
  });

  final Color shadowColor;
  final Color highlightColor;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawLine(
      const Offset(0, 0.5),
      Offset(size.width, 0.5),
      Paint()
        ..color = shadowColor
        ..strokeWidth = 0.85,
    );
    canvas.drawLine(
      const Offset(0, 1.4),
      Offset(size.width, 1.4),
      Paint()
        ..color = highlightColor
        ..strokeWidth = 0.85,
    );
  }

  @override
  bool shouldRepaint(covariant _EmptyDebossedRulePainter oldDelegate) =>
      oldDelegate.shadowColor != shadowColor ||
      oldDelegate.highlightColor != highlightColor;
}

class _EmptyPostcardCornersPainter extends CustomPainter {
  const _EmptyPostcardCornersPainter({
    required this.accentColor,
    required this.paperColor,
  });

  final Color accentColor;
  final Color paperColor;

  @override
  void paint(Canvas canvas, Size size) {
    const double arm = 12.0;
    const double outset = 2.5;
    final fill = Paint()..color = paperColor.withValues(alpha: 0.72);
    final stroke = Paint()
      ..color = accentColor.withValues(alpha: 0.52)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85;

    void corner(Offset o, double sx, double sy) {
      final path = Path()
        ..moveTo(o.dx - sx * outset, o.dy - sy * outset)
        ..lineTo(o.dx + sx * arm, o.dy - sy * outset)
        ..lineTo(o.dx - sx * outset, o.dy + sy * arm)
        ..close();
      canvas.drawPath(path, fill);
      canvas.drawPath(path, stroke);
    }

    corner(Offset.zero, 1, 1);
    corner(Offset(size.width, 0), -1, 1);
    corner(Offset(0, size.height), 1, -1);
    corner(Offset(size.width, size.height), -1, -1);
  }

  @override
  bool shouldRepaint(covariant _EmptyPostcardCornersPainter oldDelegate) =>
      oldDelegate.accentColor != accentColor ||
      oldDelegate.paperColor != paperColor;
}

class _EmptyPostcardStampPainter extends CustomPainter {
  const _EmptyPostcardStampPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    final double waveEnd = size.width * 0.54;
    for (int i = 0; i < 3; i++) {
      final y = size.height * (0.28 + i * 0.22);
      final p = Path()..moveTo(0, y);
      for (double x = 0; x <= waveEnd; x += 3) {
        p.lineTo(x, y + math.sin((x / waveEnd) * math.pi * 2.5) * 1.2);
      }
      canvas.drawPath(p, stroke);
    }
    final r = size.height * 0.38;
    final c = Offset(size.width - r - 2, size.height * 0.5);
    canvas.drawCircle(c, r, stroke);
    canvas.drawCircle(c, r * 0.65, stroke..strokeWidth = 0.55);
  }

  @override
  bool shouldRepaint(covariant _EmptyPostcardStampPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _EmptySpecimenFramePainter extends CustomPainter {
  const _EmptySpecimenFramePainter({required this.accentColor});

  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    const double inset = 4.5;
    const double n = 6.0;
    final double l = inset;
    final double t = inset;
    final double r = size.width - inset;
    final double b = size.height - inset;
    if (r <= l + n * 2 || b <= t + n * 2) return;

    final path = Path()
      ..moveTo(l + n, t)
      ..lineTo(r - n, t)
      ..lineTo(r - n, t + n)
      ..lineTo(r, t + n)
      ..lineTo(r, b - n)
      ..lineTo(r - n, b - n)
      ..lineTo(r - n, b)
      ..lineTo(l + n, b)
      ..lineTo(l + n, b - n)
      ..lineTo(l, b - n)
      ..lineTo(l, t + n)
      ..lineTo(l + n, t + n)
      ..close();

    canvas.drawPath(
      path,
      Paint()
        ..color = accentColor.withValues(alpha: 0.42)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.65,
    );
  }

  @override
  bool shouldRepaint(covariant _EmptySpecimenFramePainter oldDelegate) =>
      oldDelegate.accentColor != accentColor;
}

class _EmptyCinemaSprocketPainter extends CustomPainter {
  const _EmptyCinemaSprocketPainter({
    required this.rimColor,
    this.reserveRightWidth = 0.0,
  });

  final Color rimColor;
  final double reserveRightWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = const Color(0xFF12100E);
    final stroke = Paint()
      ..color = rimColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;
    const double w = 7.5;
    const double h = 5.2;
    const double pitch = 16.0;
    final double y = (size.height - h) * 0.5;
    final double maxX = math.max(12.0, size.width - 10.0 - reserveRightWidth);
    for (double x = 10.0; x + w <= maxX; x += pitch) {
      final rr = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, y, w, h),
        const Radius.circular(1.2),
      );
      canvas.drawRRect(rr, fill);
      canvas.drawRRect(rr, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant _EmptyCinemaSprocketPainter oldDelegate) =>
      oldDelegate.rimColor != rimColor ||
      oldDelegate.reserveRightWidth != reserveRightWidth;
}

class _EmptyCinemaReticlePainter extends CustomPainter {
  const _EmptyCinemaReticlePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 0.7;
    const double pad = 10;
    const double len = 8;
    // 四角胶片取景框标
    canvas.drawLine(const Offset(pad, pad), const Offset(pad + len, pad), paint);
    canvas.drawLine(const Offset(pad, pad), const Offset(pad, pad + len), paint);
    canvas.drawLine(
      Offset(size.width - pad, pad),
      Offset(size.width - pad - len, pad),
      paint,
    );
    canvas.drawLine(
      Offset(size.width - pad, pad),
      Offset(size.width - pad, pad + len),
      paint,
    );
    canvas.drawLine(
      Offset(pad, size.height - pad),
      Offset(pad + len, size.height - pad),
      paint,
    );
    canvas.drawLine(
      Offset(pad, size.height - pad),
      Offset(pad, size.height - pad - len),
      paint,
    );
    canvas.drawLine(
      Offset(size.width - pad, size.height - pad),
      Offset(size.width - pad - len, size.height - pad),
      paint,
    );
    canvas.drawLine(
      Offset(size.width - pad, size.height - pad),
      Offset(size.width - pad, size.height - pad - len),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _EmptyCinemaReticlePainter oldDelegate) =>
      oldDelegate.color != color;
}

class _EmptyPorcelainMatPainter extends CustomPainter {
  const _EmptyPorcelainMatPainter({required this.inkColor});

  final Color inkColor;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect.deflate(0.5),
      Paint()
        ..color = inkColor.withValues(alpha: 0.34)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.85,
    );
    final inner = Paint()
      ..color = inkColor.withValues(alpha: 0.14)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawLine(const Offset(1.2, 1.2), Offset(size.width - 1.2, 1.2), inner);
    canvas.drawLine(
      const Offset(1.2, 1.2),
      Offset(1.2, size.height - 1.2),
      inner,
    );
  }

  @override
  bool shouldRepaint(covariant _EmptyPorcelainMatPainter oldDelegate) =>
      oldDelegate.inkColor != inkColor;
}

class _DashedMatFramePainter extends CustomPainter {
  const _DashedMatFramePainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(0.5, 0.5, size.width - 1, size.height - 1);
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    final path = Path()..addRRect(rrect);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    const double dash = 5.0;
    const double gap = 4.0;
    for (final metric in path.computeMetrics()) {
      double distance = 0.0;
      while (distance < metric.length) {
        final double next = math.min(distance + dash, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedMatFramePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}

/// 置顶全宽精装实体相纸装裱画报卡。
class HomeFeaturedAlbumCard extends StatelessWidget {
  const HomeFeaturedAlbumCard({
    super.key,
    required this.album,
    required this.albumTheme,
    required this.screenWidth,
    required this.dpr,
    required this.tilt,
    required this.highlightNew,
    required this.onOpenAlbum,
    required this.onLongPress,
    required this.onPlayAlbum,
    this.coverAspectRatio,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme albumTheme;
  final double screenWidth;
  final double dpr;
  final Offset tilt;
  final bool highlightNew;
  final VoidCallback onOpenAlbum;
  final VoidCallback onLongPress;
  final VoidCallback onPlayAlbum;
  final double? coverAspectRatio;

  @override
  Widget build(BuildContext context) {
    final cover = album.coverPhotoOrNull;

    Widget card = GestureDetector(
      onLongPress: onLongPress,
      child: SpringPressable(
        onTap: onOpenAlbum,
        borderRadius: albumTheme.cardRadius,
        pressedScale: 0.975,
        rippleColor: albumTheme.accent,
        child: FramedPhotoShell(
          theme: albumTheme,
          frameIndexLabel: '01',
          footer: Padding(
            padding: const EdgeInsets.fromLTRB(14, 11, 12, 13),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        album.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.albumTitleStyle.copyWith(
                          fontSize: 20.5,
                          height: 1.22,
                          letterSpacing: albumTheme.pack.titleLetterSpacing,
                          color: albumTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${album.date} · ${album.photos.length} 帧记忆',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.secondaryMetaStyle.copyWith(
                          fontSize: 11.5,
                          color: albumTheme.textSecondary,
                          fontFeatures: ThemeTypography.tabularFigures,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                JewelPlayButton(
                  size: 44,
                  tilt: tilt,
                  theme: albumTheme,
                  accentColor: albumTheme.accent,
                  semanticLabel: '放映回忆',
                  onPressed: onPlayAlbum,
                ),
              ],
            ),
          ),
          child: AspectRatio(
            aspectRatio: coverAspectRatio ?? 1.62,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                if (cover != null)
                  Image(
                    image: PhotoImageProviders.stillForTier(
                      cover.assetPath,
                      tier: PhotoDecodeTier.fullHero,
                      logicalScreenWidth: screenWidth,
                      devicePixelRatio: dpr,
                      isAnimated: cover.isAnimatedImage,
                    ),
                    fit: BoxFit.cover,
                    alignment: const Alignment(0, -0.22),
                    gaplessPlayback: true,
                  )
                else
                  HomeEmptyCoverPlaceholder(
                    album: album,
                    albumTheme: albumTheme,
                    showSubtitle: true,
                  ),
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            Colors.transparent,
                            AppTheme.warmScrimDark.withValues(alpha: 0.08),
                          ],
                          stops: const <double>[0.72, 1.0],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 10,
                  left: 10,
                  child: LiquidGlassContainer(
                    borderRadius: albumTheme.controlPillRadius,
                    blurSigma: 0,
                    enableBlur: false,
                    isDark: true,
                    fillColor: const Color(0x96181513),
                    accentOverride: albumTheme.accent,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        if (album.isPinned) ...<Widget>[
                          Icon(
                            Icons.push_pin_rounded,
                            size: 11,
                            color: albumTheme.accent,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Text(
                          album.category,
                          style: ThemeTypography.metaStyle(
                            fontSize: 11.5,
                            color: Colors.white,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (highlightNew && !AppMotion.reduceMotionOf(context)) {
      card = TweenAnimationBuilder<double>(
        key: ValueKey<String>('new_album_${album.albumId}'),
        tween: Tween<double>(begin: 0.92, end: 1.0),
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeOutBack,
        builder: (context, scale, child) => Transform.scale(
          scale: scale,
          child: ShimmerSweep(
            borderRadius: 24,
            tintColor: albumTheme.accent,
            repeatCount: 2,
            child: child!,
          ),
        ),
        child: card,
      );
    }
    return card;
  }
}

/// 空相册封面渐变占位。
class HomeEmptyCoverPlaceholder extends StatelessWidget {
  const HomeEmptyCoverPlaceholder({
    super.key,
    required this.album,
    required this.albumTheme,
    this.showSubtitle = false,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme albumTheme;
  final bool showSubtitle;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            albumTheme.surfaceSecondary,
            albumTheme.surfacePrimary,
          ],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.photo_library_outlined,
              size: showSubtitle ? 40 : 32,
              color: albumTheme.textSecondary.withValues(alpha: 0.72),
            ),
            if (showSubtitle && album.subtitle.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  album.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    color: albumTheme.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 全宽精装横向 CardSwap 3D 叠牌画册宽卡（所有次级相册统一保留）。
class HomeHorizontalAlbumCard extends StatefulWidget {
  const HomeHorizontalAlbumCard({
    super.key,
    required this.album,
    required this.pageTheme,
    required this.albumTheme,
    required this.screenWidth,
    required this.dpr,
    required this.highlightNew,
    required this.onOpenAlbum,
    required this.onLongPress,
    required this.onPlayAlbum,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme pageTheme;
  final AdaptivePhotoTheme albumTheme;
  final double screenWidth;
  final double dpr;
  final bool highlightNew;
  final VoidCallback onOpenAlbum;
  final VoidCallback onLongPress;
  final VoidCallback onPlayAlbum;

  @override
  State<HomeHorizontalAlbumCard> createState() =>
      _HomeHorizontalAlbumCardState();
}

class _HomeHorizontalAlbumCardState extends State<HomeHorizontalAlbumCard> {
  int _frontIndex = 0;

  @override
  void didUpdateWidget(covariant HomeHorizontalAlbumCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.album.photos.isEmpty ||
        _frontIndex >= widget.album.photos.length) {
      _frontIndex = 0;
    }
  }

  String _resolveSnippet() {
    final photos = widget.album.photos;
    if (photos.isNotEmpty) {
      final safeIdx = _frontIndex.clamp(0, photos.length - 1);
      final caption = photos[safeIdx].caption.trim();
      if (caption.isNotEmpty) return caption;
    }
    final sub = widget.album.subtitle.trim();
    if (sub.isNotEmpty) return sub;
    return '轻触翻阅此刻的光影故事';
  }

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final pageTheme = widget.pageTheme;
    final albumTheme = widget.albumTheme;
    final photos = album.photos;
    final snippet = _resolveSnippet();
    final bool hasMultiple = photos.length >= 2;
    final String countText = hasMultiple
        ? '${_frontIndex + 1} / ${photos.length} 帧'
        : '${photos.length} 帧记忆';

    final double cardRadius = pageTheme.cardRadius;
    final bool isPorcelain = pageTheme.usesHardEditorialOutline;
    final double badgeRadius = pageTheme.controlPillRadius;
    final double playRadius = isPorcelain ? 3.0 : (pageTheme.dockRadius >= 24 ? 16.0 : 8.0);

    Widget card = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: widget.onLongPress,
      child: AnimatedContainer(
        duration: pageTheme.effectiveSwitchDuration(context),
        curve: pageTheme.pack.switchCurve,
        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(cardRadius),
          color: pageTheme.cardSurfaceBg,
          border: Border.all(
            color: pageTheme.cardBorderColor,
            width: pageTheme.cardBorderWidth,
          ),
          boxShadow: isPorcelain || pageTheme.shadowStrength <= 0.01
              ? const <BoxShadow>[]
              : <BoxShadow>[
                  BoxShadow(
                    color: pageTheme.subtleShadowColor,
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            CardSwapStack(
              photos: photos,
              theme: pageTheme,
              screenWidth: widget.screenWidth,
              devicePixelRatio: widget.dpr,
              onSingleCardTap: widget.onOpenAlbum,
              onFrontPhotoChanged: (idx) {
                if (!mounted || idx == _frontIndex) return;
                setState(() => _frontIndex = idx);
              },
            ),
            const SizedBox(width: 14),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onOpenAlbum,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 130),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(badgeRadius),
                                  color: albumTheme.accent.withValues(
                                    alpha: pageTheme.isLight ? 0.14 : 0.22,
                                  ),
                                ),
                                child: Text(
                                  album.category,
                                  style: ThemeTypography.metaStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w500,
                                    color: albumTheme.accent,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  album.date,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 11.5,
                                    color: pageTheme.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            album.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.chapterQuoteStyle.copyWith(
                              fontSize: 17,
                              height: 1.22,
                              fontWeight: FontWeight.w500,
                              color: pageTheme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 5),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 240),
                            layoutBuilder: (currentChild, previousChildren) =>
                                Stack(
                              alignment: Alignment.centerLeft,
                              children: <Widget>[
                                ...previousChildren,
                                ?currentChild,
                              ],
                            ),
                            child: Text(
                              snippet,
                              key: ValueKey<String>(
                                '${album.albumId}_${_frontIndex}_$snippet',
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 12.5,
                                height: 1.38,
                                color: pageTheme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Flexible(
                                  child: Text(
                                    countText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTheme.secondaryMetaStyle.copyWith(
                                      fontSize: 11.5,
                                      color: pageTheme.textSecondary,
                                    ),
                                  ),
                                ),
                                if (hasMultiple) ...<Widget>[
                                  const SizedBox(width: 5),
                                  Icon(
                                    Icons.layers_outlined,
                                    size: 12,
                                    color: pageTheme.textSecondary.withValues(
                                      alpha: 0.78,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Semantics(
                            button: true,
                            label: '放映「${album.title}」',
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: widget.onPlayAlbum,
                              child: SizedBox(
                                width: 40,
                                height: 40,
                                child: Center(
                                  child: Container(
                                    width: 32,
                                    height: 32,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(playRadius),
                                      color: pageTheme.controlActiveBg,
                                    ),
                                    child: Icon(
                                      Icons.play_arrow_rounded,
                                      size: 18,
                                      color: pageTheme.controlActiveFg,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (widget.highlightNew && !AppMotion.reduceMotionOf(context)) {
      card = TweenAnimationBuilder<double>(
        key: ValueKey<String>('new_h_card_${album.albumId}'),
        tween: Tween<double>(begin: 0.94, end: 1.0),
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutBack,
        builder: (context, scale, child) => Transform.scale(
          scale: scale,
          child: ShimmerSweep(
            borderRadius: 22,
            tintColor: albumTheme.accent,
            repeatCount: 2,
            child: child!,
          ),
        ),
        child: card,
      );
    }
    return card;
  }
}

/// 1~2 本相册时的克制补白新建入口卡片。
class HomeCreateAlbumInlineTile extends StatelessWidget {
  const HomeCreateAlbumInlineTile({
    super.key,
    required this.theme,
    required this.coupleSignature,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final String coupleSignature;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final double tileRadius = theme.cardRadius;
    final double iconRadius = theme.usesHardEditorialOutline
        ? 3.0
        : (theme.dockRadius >= 24 ? 17.0 : 8.0);
    return SpringPressable(
      onTap: onTap,
      borderRadius: tileRadius,
      rippleColor: theme.accent,
      child: AnimatedContainer(
        duration: theme.effectiveSwitchDuration(context),
        curve: theme.pack.switchCurve,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(tileRadius),
          color: theme.usesHardEditorialOutline
              ? theme.paperFrameBg
              : theme.cardSurfaceBg.withValues(alpha: 0.72),
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(iconRadius),
                color: theme.controlActiveBg.withValues(
                  alpha: theme.isLight ? 0.08 : 0.14,
                ),
              ),
              child: Icon(
                Icons.add_rounded,
                size: 18,
                color: theme.textPrimary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '收录下一本专属影集',
                    style: AppTheme.bodyStyle.copyWith(
                      fontSize: 14,
                      color: theme.textPrimary,
                    ),
                  ),
                  Text(
                    coupleSignature,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 11.5,
                      color: theme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 19,
              color: theme.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}
