import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';

/// V7.1 五维深度主题实体装裱相框：
/// 通过 [AnimatedContainer] 平滑插值五套截然不同的外框圆角、边框与底色，
/// 配合静态 [RepaintBoundary] 隔离的轻量化装帧绘制（严禁 ClipPath 裁整卡、严禁遮挡左上角分类标签），
/// 使五套主题光看轮廓便各具实体装裱骨骼。
class FramedPhotoShell extends StatelessWidget {
  const FramedPhotoShell({
    super.key,
    required this.theme,
    required this.child,
    this.footer,
    this.borderRadius,
    this.photoRadius,
    this.framePadding,
    this.frameIndexLabel,
    this.compact = false,
  });

  final AdaptivePhotoTheme theme;
  final Widget child;
  final Widget? footer;
  final double? borderRadius;
  final double? photoRadius;
  final EdgeInsetsGeometry? framePadding;
  final String? frameIndexLabel;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final style = pack.frameStyle;

    final double defaultOuterRadius = compact
        ? (pack.cardRadius <= 6.0
            ? pack.cardRadius
            : (pack.cardRadius * 0.72).clamp(3.0, 18.0))
        : pack.cardRadius;
    final double defaultInnerRadius = compact
        ? (pack.photoRadius <= 4.0
            ? pack.photoRadius
            : (pack.photoRadius * 0.72).clamp(2.0, 14.0))
        : pack.photoRadius;
    final double outerRadius = borderRadius ?? defaultOuterRadius;
    final double innerRadius = photoRadius ?? defaultInnerRadius;
    final String safeIndex = (frameIndexLabel ?? '01').trim().isEmpty
        ? '01'
        : (frameIndexLabel ?? '01').trim();

    final EdgeInsetsGeometry effectivePadding =
        framePadding ?? _resolvePadding(style);

    Widget photoWindow = ClipRRect(
      borderRadius: BorderRadius.circular(innerRadius),
      child: Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          child,
          if (style == GalleryFrameStyle.classicPaperBorder)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(innerRadius),
                    border: Border.all(
                      color: Colors.white.withValues(
                        alpha: theme.isLight ? 0.58 : 0.14,
                      ),
                      width: 0.7,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    // 海盐晴空：在照片四角边缘外贴合绘出纤细复古斜插相册卡口（不挡左上角分类角标）
    if (style == GalleryFrameStyle.postcardTape) {
      photoWindow = Stack(
        clipBehavior: Clip.none,
        fit: StackFit.passthrough,
        children: <Widget>[
          photoWindow,
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _PostcardPhotoCornersPainter(
                    accentColor: pack.accent,
                    paperColor: pack.paperSurface,
                    cornerRadius: innerRadius,
                    compact: compact,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    // 釉白画集：贴合照片窗口绘制宽幅卡纸 Passe-partout 斜切凹槽内线
    if (style == GalleryFrameStyle.galleryRecessedMat) {
      photoWindow = Container(
        padding: EdgeInsets.all(compact ? 2.0 : 2.5),
        child: Stack(
          clipBehavior: Clip.none,
          fit: StackFit.passthrough,
          children: <Widget>[
            photoWindow,
            Positioned(
              left: -2.0,
              top: -2.0,
              right: -2.0,
              bottom: -2.0,
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _RecessedMatBevelPainter(
                      inkColor: pack.textPrimary,
                      borderRadius: innerRadius,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final Widget bodyContent = switch (style) {
      GalleryFrameStyle.classicPaperBorder => _buildWarmPaperBody(
        pack: pack,
        photoWindow: photoWindow,
        effectivePadding: effectivePadding,
        safeIndex: safeIndex,
      ),
      GalleryFrameStyle.postcardTape => _buildPostcardBody(
        pack: pack,
        photoWindow: photoWindow,
        effectivePadding: effectivePadding,
      ),
      GalleryFrameStyle.specimenDoubleLine => _buildSpecimenBody(
        pack: pack,
        outerRadius: outerRadius,
        photoWindow: photoWindow,
        effectivePadding: effectivePadding,
      ),
      GalleryFrameStyle.cinema35mm => _buildCinemaBody(
        pack: pack,
        photoWindow: photoWindow,
        effectivePadding: effectivePadding,
        safeIndex: safeIndex,
      ),
      GalleryFrameStyle.galleryRecessedMat => _buildPorcelainBody(
        pack: pack,
        photoWindow: photoWindow,
        effectivePadding: effectivePadding,
        safeIndex: safeIndex,
      ),
    };

    return AnimatedContainer(
      duration: pack.switchDuration,
      curve: pack.switchCurve,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(outerRadius),
        color: theme.paperFrameBg,
        border: Border.all(
          color: _resolveOuterBorderColor(pack),
          width: pack.cardBorderWidth,
        ),
        boxShadow: _resolveShadows(pack),
      ),
      child: bodyContent,
    );
  }

  EdgeInsetsGeometry _resolvePadding(GalleryFrameStyle style) {
    final bool hasFooter = footer != null;
    switch (style) {
      case GalleryFrameStyle.classicPaperBorder:
        final double pad = compact ? 6.0 : 10.0;
        return EdgeInsets.fromLTRB(pad, pad, pad, hasFooter ? 6.0 : (compact ? 7.0 : 9.0));
      case GalleryFrameStyle.postcardTape:
        final double pad = compact ? 7.0 : 11.0;
        return EdgeInsets.fromLTRB(pad, pad, pad, hasFooter ? 2.0 : (compact ? 11.0 : 14.0));
      case GalleryFrameStyle.specimenDoubleLine:
        final double pad = compact ? 9.0 : 13.0;
        return EdgeInsets.fromLTRB(pad, pad, pad, hasFooter ? 4.0 : pad);
      case GalleryFrameStyle.cinema35mm:
        final double side = compact ? 7.0 : 10.0;
        return EdgeInsets.fromLTRB(side, 0, side, 0);
      case GalleryFrameStyle.galleryRecessedMat:
        final double mat = compact ? 11.0 : 14.0;
        return EdgeInsets.fromLTRB(mat, mat, mat, compact ? 6.0 : 8.0);
    }
  }

  Color _resolveOuterBorderColor(GalleryThemePack pack) {
    switch (pack.frameStyle) {
      case GalleryFrameStyle.specimenDoubleLine:
        return pack.accent.withValues(alpha: 0.56);
      case GalleryFrameStyle.cinema35mm:
        return pack.accent.withValues(alpha: 0.34);
      case GalleryFrameStyle.galleryRecessedMat:
        return pack.cardBorder;
      case GalleryFrameStyle.postcardTape:
        return pack.accent.withValues(alpha: 0.28);
      case GalleryFrameStyle.classicPaperBorder:
        return theme.cardBorderColor;
    }
  }

  List<BoxShadow> _resolveShadows(GalleryThemePack pack) {
    if (pack.usesHardEditorialOutline || pack.shadowStrength <= 0.01) {
      return const <BoxShadow>[];
    }
    final double s = pack.shadowStrength;
    if (pack.frameStyle == GalleryFrameStyle.classicPaperBorder) {
      return <BoxShadow>[
        BoxShadow(
          color: const Color(0xFF423121).withValues(alpha: (compact ? 0.10 : 0.13) * s),
          blurRadius: compact ? 14 : 26,
          spreadRadius: compact ? 0 : -2,
          offset: Offset(0, compact ? 5 : 12),
        ),
        BoxShadow(
          color: pack.secondaryAccent.withValues(alpha: (compact ? 0.12 : 0.18) * s),
          blurRadius: compact ? 8 : 16,
          offset: Offset(0, compact ? 2 : 5),
        ),
      ];
    }
    return <BoxShadow>[
      BoxShadow(
        color: theme.subtleShadowColor,
        blurRadius: compact ? 13 : 22,
        spreadRadius: compact ? 0 : -2,
        offset: Offset(0, compact ? 4 : 10),
      ),
      if (!compact && theme.photoAmbientGlowColor.a > 0)
        BoxShadow(
          color: theme.photoAmbientGlowColor,
          blurRadius: 14,
          offset: const Offset(0, 4),
        ),
    ];
  }

  /// 1. 午后暖纸：上左右窄留白 + 底部略宽拍立得题签区 + 细腻内凹压痕横线。
  Widget _buildWarmPaperBody({
    required GalleryThemePack pack,
    required Widget photoWindow,
    required EdgeInsetsGeometry effectivePadding,
    required String safeIndex,
  }) {
    final Widget debossedRule = Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14),
      child: RepaintBoundary(
        child: CustomPaint(
          size: const Size(double.infinity, 2.0),
          painter: _DebossedCreasePainter(
            shadowColor: pack.textPrimary.withValues(alpha: 0.11),
            highlightColor: Colors.white.withValues(alpha: 0.88),
          ),
        ),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(padding: effectivePadding, child: photoWindow),
        debossedRule,
        if (footer != null)
          footer!
        else
          Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? 10 : 14,
              compact ? 5 : 7,
              compact ? 10 : 14,
              compact ? 7 : 10,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                Text(
                  'NO.$safeIndex',
                  style: ThemeTypography.metaStyle(
                    color: pack.textSecondary.withValues(alpha: 0.72),
                    fontSize: compact ? 8.5 : 9.5,
                    letterSpacing: 1.0,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// 2. 海盐晴空：24px 大圆角清透白卡 + 四角插角 + 卡片底边淡雅波纹邮戳章。
  Widget _buildPostcardBody({
    required GalleryThemePack pack,
    required Widget photoWindow,
    required EdgeInsetsGeometry effectivePadding,
  }) {
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned(
          right: footer != null ? 58 : 10,
          bottom: footer != null ? 6 : 3,
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                size: Size(compact ? 42 : 58, compact ? 18 : 24),
                painter: _PostcardWaveStampPainter(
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
            Padding(padding: effectivePadding, child: photoWindow),
            ?footer,
          ],
        ),
      ],
    );
  }

  /// 3. 山野茶笺：10px 雅致小圆角 + 宋刻古籍双栏细线装帧框 + 四角内凹回纹折角花窗。
  Widget _buildSpecimenBody({
    required GalleryThemePack pack,
    required double outerRadius,
    required Widget photoWindow,
    required EdgeInsetsGeometry effectivePadding,
  }) {
    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _SpecimenDoubleLinePainter(
                  accentColor: pack.accent,
                  outerRadius: outerRadius,
                  inset: compact ? 3.5 : 4.5,
                  cornerNotch: compact ? 4.5 : 6.0,
                ),
              ),
            ),
          ),
        ),
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(padding: effectivePadding, child: photoWindow),
            ?footer,
          ],
        ),
      ],
    );
  }

  /// 4. 晚风映室：8px 胶片框 + 上下缘真实 35mm 微暗金胶片齿孔带 + 清晰 FILM · 01A 编号。
  Widget _buildCinemaBody({
    required GalleryThemePack pack,
    required Widget photoWindow,
    required EdgeInsetsGeometry effectivePadding,
    required String safeIndex,
  }) {
    final double stripHeight = compact ? 12.0 : 15.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          height: stripHeight,
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _CinemaSprocketStripPainter(
                holeFill: const Color(0xFF12100E),
                rimColor: pack.accent.withValues(alpha: 0.36),
                railColor: pack.accent.withValues(alpha: 0.18),
                isTop: true,
                compact: compact,
              ),
            ),
          ),
        ),
        Padding(padding: effectivePadding, child: photoWindow),
        SizedBox(
          height: stripHeight,
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _CinemaSprocketStripPainter(
                      holeFill: const Color(0xFF12100E),
                      rimColor: pack.accent.withValues(alpha: 0.36),
                      railColor: pack.accent.withValues(alpha: 0.18),
                      isTop: false,
                      compact: compact,
                      reserveRightWidth: compact ? 54.0 : 70.0,
                    ),
                  ),
                ),
              ),
              Positioned(
                right: compact ? 8 : 11,
                child: IgnorePointer(
                  child: Text(
                    'FILM · ${safeIndex}A',
                    maxLines: 1,
                    textScaler: TextScaler.noScaling,
                    style: ThemeTypography.metaStyle(
                      color: pack.accent.withValues(alpha: 0.88),
                      fontSize: compact ? 7.8 : 8.8,
                      letterSpacing: 0.9,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (footer != null) ...<Widget>[
          Container(
            height: 0.6,
            color: pack.accent.withValues(alpha: 0.18),
          ),
          footer!,
        ],
      ],
    );
  }

  /// 5. 釉白画集：3px 建筑微直角 + 宽幅卡纸内衬 + 零糊影 1px 石墨实线 + 右下博物馆展签 FIG.01。
  Widget _buildPorcelainBody({
    required GalleryThemePack pack,
    required Widget photoWindow,
    required EdgeInsetsGeometry effectivePadding,
    required String safeIndex,
  }) {
    final double sidePad = compact ? 11.0 : 14.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(padding: effectivePadding, child: photoWindow),
        Padding(
          padding: EdgeInsets.fromLTRB(
            sidePad,
            0,
            sidePad,
            footer != null ? 8.0 : (compact ? 9.0 : 11.0),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              Container(
                width: 5.5,
                height: 5.5,
                decoration: BoxDecoration(
                  border: Border.all(
                    color: pack.textPrimary.withValues(alpha: 0.72),
                    width: 0.85,
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Text(
                'FIG.$safeIndex',
                maxLines: 1,
                textScaler: TextScaler.noScaling,
                style: ThemeTypography.metaStyle(
                  color: pack.textPrimary.withValues(alpha: 0.78),
                  fontSize: compact ? 8.2 : 9.2,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        if (footer != null) ...<Widget>[
          Container(
            height: 0.8,
            color: pack.cardBorder.withValues(alpha: 0.65),
          ),
          footer!,
        ],
      ],
    );
  }
}

/// 午后暖纸：拍立得细腻内凹压痕横线。
class _DebossedCreasePainter extends CustomPainter {
  const _DebossedCreasePainter({
    required this.shadowColor,
    required this.highlightColor,
  });

  final Color shadowColor;
  final Color highlightColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0) return;
    final topPaint = Paint()
      ..color = shadowColor
      ..strokeWidth = 0.85;
    final bottomPaint = Paint()
      ..color = highlightColor
      ..strokeWidth = 0.85;
    canvas.drawLine(Offset(0, 0.5), Offset(size.width, 0.5), topPaint);
    canvas.drawLine(Offset(0, 1.4), Offset(size.width, 1.4), bottomPaint);
  }

  @override
  bool shouldRepaint(covariant _DebossedCreasePainter oldDelegate) =>
      oldDelegate.shadowColor != shadowColor ||
      oldDelegate.highlightColor != highlightColor;
}

/// 海盐晴空：四角复古斜插透明相册卡口（纤细贴边，绝不遮挡左上角分类标签）。
class _PostcardPhotoCornersPainter extends CustomPainter {
  const _PostcardPhotoCornersPainter({
    required this.accentColor,
    required this.paperColor,
    required this.cornerRadius,
    required this.compact,
  });

  final Color accentColor;
  final Color paperColor;
  final double cornerRadius;
  final bool compact;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 32 || size.height < 32) return;
    final double arm = compact ? 10.5 : 13.5;
    final double outset = compact ? 2.5 : 3.2;

    final fillPaint = Paint()
      ..color = paperColor.withValues(alpha: 0.66)
      ..style = PaintingStyle.fill;
    final strokePaint = Paint()
      ..color = accentColor.withValues(alpha: 0.52)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9
      ..strokeJoin = StrokeJoin.round;
    final foldPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.24)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;

    void drawCorner(Offset origin, double sx, double sy) {
      final p0 = Offset(origin.dx - sx * outset, origin.dy - sy * outset);
      final p1 = Offset(origin.dx + sx * arm, origin.dy - sy * outset);
      final p2 = Offset(origin.dx - sx * outset, origin.dy + sy * arm);
      final path = Path()
        ..moveTo(p0.dx, p0.dy)
        ..lineTo(p1.dx, p1.dy)
        ..lineTo(p2.dx, p2.dy)
        ..close();
      canvas.drawPath(path, fillPaint);
      canvas.drawPath(path, strokePaint);
      // 极细斜插卡口内折痕
      canvas.drawLine(
        Offset(origin.dx + sx * (arm * 0.68), origin.dy - sy * (outset * 0.2)),
        Offset(origin.dx - sx * (outset * 0.2), origin.dy + sy * (arm * 0.68)),
        foldPaint,
      );
    }

    drawCorner(Offset.zero, 1, 1);
    drawCorner(Offset(size.width, 0), -1, 1);
    drawCorner(Offset(0, size.height), 1, -1);
    drawCorner(Offset(size.width, size.height), -1, -1);
  }

  @override
  bool shouldRepaint(covariant _PostcardPhotoCornersPainter oldDelegate) =>
      oldDelegate.accentColor != accentColor ||
      oldDelegate.paperColor != paperColor ||
      oldDelegate.cornerRadius != cornerRadius ||
      oldDelegate.compact != compact;
}

/// 海盐晴空：卡片底边淡雅波纹邮戳章。
class _PostcardWaveStampPainter extends CustomPainter {
  const _PostcardWaveStampPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85
      ..strokeCap = StrokeCap.round;

    // 左侧 3 道平行海浪波纹线
    final double waveEnd = size.width * 0.56;
    for (int i = 0; i < 3; i++) {
      final double y = size.height * (0.28 + i * 0.22);
      final path = Path()..moveTo(0, y);
      for (double x = 0; x <= waveEnd; x += 3.0) {
        final double dy = math.sin((x / waveEnd) * math.pi * 2.5) * 1.4;
        path.lineTo(x, y + dy);
      }
      canvas.drawPath(path, stroke);
    }

    // 右侧轻盈双环圆邮戳印
    final double r = math.min(size.height * 0.42, size.width * 0.18);
    final center = Offset(size.width - r - 2.0, size.height * 0.5);
    canvas.drawCircle(center, r, stroke);
    canvas.drawCircle(center, r * 0.66, stroke..strokeWidth = 0.6);
    canvas.drawLine(
      Offset(center.dx - r * 0.52, center.dy),
      Offset(center.dx + r * 0.52, center.dy),
      stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _PostcardWaveStampPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// 山野茶笺：宋刻古籍双栏细线装帧框 + 四角内凹回纹折角花窗。
class _SpecimenDoubleLinePainter extends CustomPainter {
  const _SpecimenDoubleLinePainter({
    required this.accentColor,
    required this.outerRadius,
    required this.inset,
    required this.cornerNotch,
  });

  final Color accentColor;
  final double outerRadius;
  final double inset;
  final double cornerNotch;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= inset * 3 || size.height <= inset * 3) return;
    final double l = inset;
    final double t = inset;
    final double r = size.width - inset;
    final double b = size.height - inset;
    final double n = cornerNotch;

    // 0.55px 内栏细线（四角内凹折角花窗路径）
    final innerPath = Path()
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

    final innerPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.42)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.65;
    canvas.drawPath(innerPath, innerPaint);

    // 四角外侧回纹细小方格点缀，强化宋刻花窗辨识度
    final cornerAccent = Paint()
      ..color = accentColor.withValues(alpha: 0.34)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;
    final double box = n * 0.58;
    canvas.drawRect(Rect.fromLTWH(l, t, box, box), cornerAccent);
    canvas.drawRect(Rect.fromLTWH(r - box, t, box, box), cornerAccent);
    canvas.drawRect(Rect.fromLTWH(l, b - box, box, box), cornerAccent);
    canvas.drawRect(Rect.fromLTWH(r - box, b - box, box, box), cornerAccent);
  }

  @override
  bool shouldRepaint(covariant _SpecimenDoubleLinePainter oldDelegate) =>
      oldDelegate.accentColor != accentColor ||
      oldDelegate.outerRadius != outerRadius ||
      oldDelegate.inset != inset ||
      oldDelegate.cornerNotch != cornerNotch;
}

/// 晚风映室：真实 35mm 胶片上下齿孔带。
class _CinemaSprocketStripPainter extends CustomPainter {
  const _CinemaSprocketStripPainter({
    required this.holeFill,
    required this.rimColor,
    required this.railColor,
    required this.isTop,
    required this.compact,
    this.reserveRightWidth = 0.0,
  });

  final Color holeFill;
  final Color rimColor;
  final Color railColor;
  final bool isTop;
  final bool compact;
  final double reserveRightWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final double railY = isTop ? size.height - 0.5 : 0.5;
    canvas.drawLine(
      Offset(6, railY),
      Offset(size.width - 6, railY),
      Paint()
        ..color = railColor
        ..strokeWidth = 0.6,
    );

    final double holeW = compact ? 6.5 : 8.5;
    final double holeH = compact ? 4.8 : 6.0;
    final double pitch = compact ? 13.5 : 17.5;
    final double holeY = (size.height - holeH) * 0.5;
    final double maxX = math.max(12.0, size.width - 10.0 - reserveRightWidth);

    final fill = Paint()..color = holeFill;
    final stroke = Paint()
      ..color = rimColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;

    for (double x = 10.0; x + holeW <= maxX; x += pitch) {
      final rrect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, holeY, holeW, holeH),
        const Radius.circular(1.3),
      );
      canvas.drawRRect(rrect, fill);
      canvas.drawRRect(rrect, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant _CinemaSprocketStripPainter oldDelegate) =>
      oldDelegate.holeFill != holeFill ||
      oldDelegate.rimColor != rimColor ||
      oldDelegate.railColor != railColor ||
      oldDelegate.isTop != isTop ||
      oldDelegate.compact != compact ||
      oldDelegate.reserveRightWidth != reserveRightWidth;
}

/// 釉白画集：宽幅卡纸 Passe-partout 斜切凹槽内线。
class _RecessedMatBevelPainter extends CustomPainter {
  const _RecessedMatBevelPainter({
    required this.inkColor,
    required this.borderRadius,
  });

  final Color inkColor;
  final double borderRadius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 12 || size.height < 12) return;
    final rect = Offset.zero & size;
    // 外层精准 0.75px 凹槽切线
    final outerOutline = Paint()
      ..color = inkColor.withValues(alpha: 0.24)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.deflate(0.4), Radius.circular(borderRadius)),
      outerOutline,
    );

    // 上与左内凹微阴影线（模拟 45° 卡纸切面厚度）
    final bevelShade = Paint()
      ..color = inkColor.withValues(alpha: 0.14)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawLine(
      Offset(1.0, 1.0),
      Offset(size.width - 1.0, 1.0),
      bevelShade,
    );
    canvas.drawLine(
      Offset(1.0, 1.0),
      Offset(1.0, size.height - 1.0),
      bevelShade,
    );

    // 四角 45° 斜切接缝微线
    final miterPaint = Paint()
      ..color = inkColor.withValues(alpha: 0.20)
      ..strokeWidth = 0.65;
    const double d = 3.2;
    canvas.drawLine(const Offset(0.5, 0.5), const Offset(d, d), miterPaint);
    canvas.drawLine(
      Offset(size.width - 0.5, 0.5),
      Offset(size.width - d, d),
      miterPaint,
    );
    canvas.drawLine(
      Offset(0.5, size.height - 0.5),
      Offset(d, size.height - d),
      miterPaint,
    );
    canvas.drawLine(
      Offset(size.width - 0.5, size.height - 0.5),
      Offset(size.width - d, size.height - d),
      miterPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _RecessedMatBevelPainter oldDelegate) =>
      oldDelegate.inkColor != inkColor ||
      oldDelegate.borderRadius != borderRadius;
}
