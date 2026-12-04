import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import 'spring_pressable.dart';

/// V7.1 首页快捷「画廊主题与材质」实景微缩样卡抽屉：
/// 5 张样卡分别以真实画布色阶、背景材质纹理、缩微装裱相框轮廓与核心装帧符号呈现，
/// 内嵌「封面微光呼应」开关，支持单点平滑切换主题并在 320×568 @1.5x 极端小屏零溢出。
Future<void> showThemePaletteSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  ValueChanged<GalleryThemeId>? onThemeSelected,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return _ThemePaletteSheetBody(
        libraryStore: libraryStore,
        fallbackTheme: theme,
        onThemeSelected: onThemeSelected,
      );
    },
  );
}

class _ThemePaletteSheetBody extends StatelessWidget {
  const _ThemePaletteSheetBody({
    required this.libraryStore,
    required this.fallbackTheme,
    this.onThemeSelected,
  });

  final AlbumLibraryStore libraryStore;
  final AdaptivePhotoTheme fallbackTheme;
  final ValueChanged<GalleryThemeId>? onThemeSelected;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: libraryStore,
      builder: (context, _) {
        final activeId = libraryStore.galleryTheme;
        final ambientEnabled = libraryStore.ambientTintEnabled;
        final currentTheme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: activeId,
          ambientTintEnabled: false,
        );
        final pack = currentTheme.pack;
        final bool isPorcelain = pack.usesHardEditorialOutline;
        final double sheetRadius = isPorcelain
            ? 6.0
            : (pack.dockRadius >= 24.0 ? 26.0 : 16.0);
        final double controlRadius = pack.controlPillRadius;
        final double tileRadius = isPorcelain
            ? 3.0
            : (pack.cardRadius * 0.85).clamp(8.0, 18.0);
        final media = MediaQuery.of(context);
        final maxH = (media.size.height * 0.80).clamp(240.0, 560.0);

        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxH),
              child: AnimatedContainer(
                key: const Key('theme_palette_sheet'),
                duration: pack.effectiveSwitchDuration(context),
                curve: pack.switchCurve,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(sheetRadius),
                  color: isPorcelain
                      ? pack.paperSurface
                      : currentTheme.glassFillElevated,
                  border: Border.all(
                    color: isPorcelain
                        ? pack.cardBorder
                        : currentTheme.cardBorderColor,
                    width: isPorcelain ? 1.0 : 0.9,
                  ),
                  boxShadow: isPorcelain || pack.shadowStrength <= 0.01
                      ? const <BoxShadow>[]
                      : <BoxShadow>[
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: pack.isDark ? 0.44 : 0.12,
                            ),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          ),
                        ],
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Center(
                          child: Container(
                            width: 36,
                            height: isPorcelain ? 2.0 : 3.5,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                isPorcelain ? 0 : 99,
                              ),
                              color: currentTheme.textSecondary.withValues(
                                alpha: 0.38,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Text(
                                    '画廊主题与材质',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.sectionHeadingStyle(
                                      color: currentTheme.textPrimary,
                                      fontSize: 17.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '五套实体纸面、装裱相框与几何骨骼即时切换',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: currentTheme.textSecondary,
                                      fontSize: 11.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Semantics(
                              button: true,
                              label: '关闭主题画板',
                              child: SpringPressable(
                                key: const Key('theme_palette_close_btn'),
                                onTap: () => Navigator.of(context).pop(),
                                borderRadius: controlRadius,
                                rippleColor: currentTheme.accent,
                                child: Container(
                                  width: 32,
                                  height: 32,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(
                                      controlRadius,
                                    ),
                                    color: currentTheme.paperFrameBg,
                                    border: Border.all(
                                      color: currentTheme.cardBorderColor,
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 16,
                                    color: currentTheme.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              for (int i = 0; i < GalleryThemePack.all.length; i++) ...<Widget>[
                                if (i > 0) const SizedBox(width: 10),
                                _ThemeSwatchCard(
                                  pack: GalleryThemePack.all[i],
                                  selected:
                                      GalleryThemePack.all[i].id == activeId,
                                  onTap: () {
                                    V3HapticsBridge.trigger('glass_switch');
                                    libraryStore.setGalleryTheme(
                                      GalleryThemePack.all[i].id,
                                    );
                                    onThemeSelected?.call(
                                      GalleryThemePack.all[i].id,
                                    );
                                  },
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.fromLTRB(13, 9, 8, 9),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(tileRadius),
                            color: currentTheme.paperFrameBg,
                            border: Border.all(
                              color: currentTheme.cardBorderColor,
                              width: isPorcelain ? 0.9 : 0.8,
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      '封面微光呼应',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.bodyStyle(
                                        color: currentTheme.textPrimary,
                                        fontSize: 13.2,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '开启后画布轻柔呼应相册色调，关闭则保持纯净纸面',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        color: currentTheme.textSecondary,
                                        fontSize: 11.0,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Switch(
                                key: const Key('theme_ambient_tint_switch'),
                                value: ambientEnabled,
                                activeTrackColor: currentTheme.accent,
                                activeThumbColor: currentTheme.onAccent,
                                onChanged: (val) {
                                  V3HapticsBridge.trigger('light_tap');
                                  libraryStore.setAmbientTintEnabled(val);
                                },
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ThemeSwatchCard extends StatelessWidget {
  const _ThemeSwatchCard({
    required this.pack,
    required this.selected,
    required this.onTap,
  });

  final GalleryThemePack pack;
  final bool selected;
  final VoidCallback onTap;

  double get _outerRadius => switch (pack.id) {
    GalleryThemeId.warmPaper => 16.0,
    GalleryThemeId.seaSalt => 18.0,
    GalleryThemeId.teaHerb => 9.0,
    GalleryThemeId.eveningCinema => 8.0,
    GalleryThemeId.porcelain => 3.0,
  };

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final double cardWidth = textScale > 1.25 ? 124.0 : 114.0;
    final double outerRadius = _outerRadius;
    final bool isPorcelain = pack.usesHardEditorialOutline;

    return Semantics(
      button: true,
      selected: selected,
      label: '${pack.label}，${pack.subtitle}',
      child: SpringPressable(
        key: Key('theme_option_${pack.id.storageValue}'),
        onTap: onTap,
        borderRadius: outerRadius,
        pressedScale: 0.96,
        rippleColor: pack.accent,
        child: AnimatedContainer(
          duration: pack.effectiveSwitchDuration(context),
          curve: Curves.easeOutCubic,
          width: cardWidth,
          padding: const EdgeInsets.all(8.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(outerRadius),
            color: pack.canvasBase,
            border: Border.all(
              color: selected
                  ? (isPorcelain ? pack.textPrimary : pack.accent)
                  : pack.cardBorder,
              width: selected ? 1.8 : (isPorcelain ? 1.0 : 0.85),
            ),
            boxShadow: isPorcelain
                ? const <BoxShadow>[]
                : <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: pack.isDark ? 0.30 : 0.09,
                      ),
                      blurRadius: selected ? 12 : 6,
                      offset: const Offset(0, 4),
                    ),
                  ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // 实景微缩画廊预览舞台：直接呈现画布材质 + 实体装裱相框轮廓与核心符号
              SizedBox(
                height: 84,
                width: double.infinity,
                child: Stack(
                  children: <Widget>[
                    Positioned.fill(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          (outerRadius - 3.0).clamp(1.5, 14.0),
                        ),
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: _MiniScenePreviewPainter(pack: pack),
                          ),
                        ),
                      ),
                    ),
                    if (selected)
                      Positioned(
                        right: 4,
                        top: 4,
                        child: Container(
                          width: 17,
                          height: 17,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              isPorcelain ? 2.0 : 99.0,
                            ),
                            color: isPorcelain ? pack.textPrimary : pack.accent,
                          ),
                          child: Icon(
                            Icons.check_rounded,
                            size: 11.5,
                            color: pack.isDark
                                ? const Color(0xFF181614)
                                : Colors.white,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 7),
              Row(
                children: <Widget>[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(
                        isPorcelain
                            ? 1.0
                            : (pack.id == GalleryThemeId.teaHerb ? 2.0 : 99.0),
                      ),
                      color: pack.accent,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      pack.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: pack.textPrimary,
                        fontSize: 12.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 1.5),
              Text(
                pack.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: pack.textSecondary,
                  fontSize: 9.6,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 实景微缩画廊预览画笔：
/// 在每个样卡内真实绘制画布微纹理 + 缩微相纸外框 + 莫兰迪风景画芯 + 各主题独有装帧符号。
class _MiniScenePreviewPainter extends CustomPainter {
  const _MiniScenePreviewPainter({required this.pack});

  final GalleryThemePack pack;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // 1. 微缩画布背景色与主题纹理
    canvas.drawRect(Offset.zero & size, Paint()..color = pack.canvasBase);
    _paintMiniTexture(canvas, size);

    // 2. 缩微实体装裱相框外廓与独有装帧符号
    switch (pack.frameStyle) {
      case GalleryFrameStyle.classicPaperBorder:
        _paintWarmPaperMini(canvas, size);
      case GalleryFrameStyle.postcardTape:
        _paintSeaSaltMini(canvas, size);
      case GalleryFrameStyle.specimenDoubleLine:
        _paintTeaHerbMini(canvas, size);
      case GalleryFrameStyle.cinema35mm:
        _paintCinemaMini(canvas, size);
      case GalleryFrameStyle.galleryRecessedMat:
        _paintPorcelainMini(canvas, size);
    }
  }

  void _paintMiniTexture(Canvas canvas, Size size) {
    switch (pack.surfaceTexture) {
      case GallerySurfaceTexture.cottonPaper:
        final p = Paint()
          ..color = pack.textPrimary.withValues(alpha: 0.08)
          ..strokeWidth = 0.5;
        for (double y = 6; y < size.height; y += 8) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
        }
        for (double x = 8; x < size.width; x += 10) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
        }
      case GallerySurfaceTexture.seaMistLinen:
        final p = Paint()
          ..color = pack.accent.withValues(alpha: 0.11)
          ..strokeWidth = 0.55;
        for (double x = 5; x < size.width; x += 7) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
        }
      case GallerySurfaceTexture.handmadeFiber:
        final p = Paint()
          ..color = pack.accent.withValues(alpha: 0.12)
          ..strokeWidth = 0.55;
        for (double x = 10; x < size.width; x += 14) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
        }
      case GallerySurfaceTexture.filmGrainDark:
        final glow = Paint()
          ..shader = RadialGradient(
            center: const Alignment(-0.7, -0.8),
            radius: 1.2,
            colors: <Color>[
              pack.accent.withValues(alpha: 0.18),
              Colors.transparent,
            ],
          ).createShader(Offset.zero & size);
        canvas.drawRect(Offset.zero & size, glow);
      case GallerySurfaceTexture.porcelainMatte:
        final p = Paint()
          ..color = pack.textPrimary.withValues(alpha: 0.08)
          ..strokeWidth = 0.45;
        for (double x = 8; x < size.width; x += 12) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
        }
        for (double y = 8; y < size.height; y += 12) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
        }
    }
  }

  /// 在缩微相窗内绘柔和莫兰迪风景画芯，凸显实体相纸装裱感。
  void _paintPhotoCore(Canvas canvas, Rect rect, double radius) {
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));

    final skyPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          pack.surfaceSecondary,
          pack.secondaryAccent.withValues(alpha: pack.isDark ? 0.42 : 0.46),
        ],
      ).createShader(rect);
    canvas.drawRect(rect, skyPaint);

    // 柔阳/柔月圆点
    canvas.drawCircle(
      Offset(rect.left + rect.width * 0.72, rect.top + rect.height * 0.30),
      rect.height * 0.13,
      Paint()
        ..color = (pack.isDark ? pack.accent : Colors.white).withValues(
          alpha: pack.isDark ? 0.55 : 0.65,
        ),
    );

    // 远山剪影
    final hillBack = Path()
      ..moveTo(rect.left, rect.bottom)
      ..lineTo(rect.left, rect.top + rect.height * 0.68)
      ..quadraticBezierTo(
        rect.left + rect.width * 0.32,
        rect.top + rect.height * 0.42,
        rect.left + rect.width * 0.66,
        rect.top + rect.height * 0.66,
      )
      ..lineTo(rect.right, rect.top + rect.height * 0.58)
      ..lineTo(rect.right, rect.bottom)
      ..close();
    canvas.drawPath(
      hillBack,
      Paint()..color = pack.accent.withValues(alpha: pack.isDark ? 0.38 : 0.34),
    );

    final hillFront = Path()
      ..moveTo(rect.left, rect.bottom)
      ..lineTo(rect.left, rect.top + rect.height * 0.78)
      ..quadraticBezierTo(
        rect.left + rect.width * 0.58,
        rect.top + rect.height * 0.56,
        rect.right,
        rect.top + rect.height * 0.76,
      )
      ..lineTo(rect.right, rect.bottom)
      ..close();
    canvas.drawPath(
      hillFront,
      Paint()..color = pack.accent.withValues(alpha: pack.isDark ? 0.58 : 0.52),
    );
    canvas.restore();
  }

  /// 1. 午后暖纸：拍立得宽下边 + 内凹压痕横线 + 温润暖影。
  void _paintWarmPaperMini(Canvas canvas, Size size) {
    final frameRect = Rect.fromLTWH(8, 6, size.width - 16, size.height - 12);
    final frameRRect = RRect.fromRectAndRadius(
      frameRect,
      const Radius.circular(8.0),
    );

    // 轻量双层偏移柔影替代 MaskFilter.blur，避免抽屉滑动触发 GPU 离屏模糊
    canvas.drawRRect(
      frameRRect.shift(const Offset(0, 3.0)),
      Paint()..color = const Color(0xFF423121).withValues(alpha: 0.06),
    );
    canvas.drawRRect(
      frameRRect.shift(const Offset(0, 1.5)),
      Paint()..color = const Color(0xFF423121).withValues(alpha: 0.11),
    );
    canvas.drawRRect(frameRRect, Paint()..color = pack.paperSurface);
    canvas.drawRRect(
      frameRRect,
      Paint()
        ..color = pack.cardBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75,
    );

    final photoRect = Rect.fromLTWH(
      frameRect.left + 5.5,
      frameRect.top + 5.5,
      frameRect.width - 11.0,
      frameRect.height - 23.0,
    );
    _paintPhotoCore(canvas, photoRect, 4.5);

    // 拍立得底部内凹压痕横线
    final creaseY = photoRect.bottom + 5.0;
    canvas.drawLine(
      Offset(frameRect.left + 8, creaseY),
      Offset(frameRect.right - 8, creaseY),
      Paint()
        ..color = pack.textPrimary.withValues(alpha: 0.16)
        ..strokeWidth = 0.75,
    );
    canvas.drawLine(
      Offset(frameRect.left + 8, creaseY + 0.9),
      Offset(frameRect.right - 8, creaseY + 0.9),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.9)
        ..strokeWidth = 0.7,
    );
    // 底部微题签线
    canvas.drawLine(
      Offset(frameRect.left + 10, frameRect.bottom - 5.5),
      Offset(frameRect.left + 32, frameRect.bottom - 5.5),
      Paint()
        ..color = pack.textSecondary.withValues(alpha: 0.34)
        ..strokeWidth = 1.2
        ..strokeCap = StrokeCap.round,
    );
  }

  /// 2. 海盐晴空：大圆角清透白卡 + 四角斜插相册卡口 + 淡雅波纹邮戳章。
  void _paintSeaSaltMini(Canvas canvas, Size size) {
    final frameRect = Rect.fromLTWH(7, 6, size.width - 14, size.height - 12);
    final frameRRect = RRect.fromRectAndRadius(
      frameRect,
      const Radius.circular(11.0),
    );
    // 轻量双层偏移柔影替代 MaskFilter.blur
    canvas.drawRRect(
      frameRRect.shift(const Offset(0, 2.6)),
      Paint()..color = pack.accent.withValues(alpha: 0.06),
    );
    canvas.drawRRect(
      frameRRect.shift(const Offset(0, 1.3)),
      Paint()..color = pack.accent.withValues(alpha: 0.10),
    );
    canvas.drawRRect(frameRRect, Paint()..color = pack.paperSurface);
    canvas.drawRRect(
      frameRRect,
      Paint()
        ..color = pack.accent.withValues(alpha: 0.34)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );

    final photoRect = Rect.fromLTWH(
      frameRect.left + 7.5,
      frameRect.top + 6.5,
      frameRect.width - 15.0,
      frameRect.height - 19.0,
    );
    _paintPhotoCore(canvas, photoRect, 7.0);

    // 四角复古斜插相册卡口
    const double arm = 6.2;
    const double outset = 1.4;
    final cFill = Paint()..color = pack.paperSurface.withValues(alpha: 0.78);
    final cStroke = Paint()
      ..color = pack.accent.withValues(alpha: 0.65)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75;
    void corner(Offset o, double sx, double sy) {
      final p = Path()
        ..moveTo(o.dx - sx * outset, o.dy - sy * outset)
        ..lineTo(o.dx + sx * arm, o.dy - sy * outset)
        ..lineTo(o.dx - sx * outset, o.dy + sy * arm)
        ..close();
      canvas.drawPath(p, cFill);
      canvas.drawPath(p, cStroke);
    }

    corner(photoRect.topLeft, 1, 1);
    corner(photoRect.topRight, -1, 1);
    corner(photoRect.bottomLeft, 1, -1);
    corner(photoRect.bottomRight, -1, -1);

    // 右下淡雅波纹邮戳章
    final stampPaint = Paint()
      ..color = pack.accent.withValues(alpha: 0.44)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7;
    final stampCenter = Offset(frameRect.right - 12, frameRect.bottom - 6.5);
    canvas.drawCircle(stampCenter, 4.2, stampPaint);
    canvas.drawCircle(stampCenter, 2.5, stampPaint..strokeWidth = 0.5);
    for (int i = -1; i <= 1; i++) {
      final y = stampCenter.dy + i * 2.1;
      final wave = Path()..moveTo(stampCenter.dx - 17, y);
      for (double x = 0; x <= 11; x += 2.2) {
        wave.lineTo(
          stampCenter.dx - 17 + x,
          y + math.sin(x * 0.9) * 0.8,
        );
      }
      canvas.drawPath(wave, stampPaint);
    }
  }

  /// 3. 山野茶笺：小圆角宣纸卡 + 宋刻双栏细线 + 四角内凹回纹折角花窗。
  void _paintTeaHerbMini(Canvas canvas, Size size) {
    final frameRect = Rect.fromLTWH(8, 6, size.width - 16, size.height - 12);
    final frameRRect = RRect.fromRectAndRadius(
      frameRect,
      const Radius.circular(5.0),
    );
    canvas.drawRRect(frameRRect, Paint()..color = pack.paperSurface);
    canvas.drawRRect(
      frameRRect,
      Paint()
        ..color = pack.accent.withValues(alpha: 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15,
    );

    // 内栏 0.55px 宋刻折角回纹花窗
    final double l = frameRect.left + 3.2;
    final double t = frameRect.top + 3.2;
    final double r = frameRect.right - 3.2;
    final double b = frameRect.bottom - 3.2;
    const double n = 4.2;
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
    canvas.drawPath(
      innerPath,
      Paint()
        ..color = pack.accent.withValues(alpha: 0.52)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.65,
    );

    final photoRect = Rect.fromLTWH(
      frameRect.left + 9.0,
      frameRect.top + 8.5,
      frameRect.width - 18.0,
      frameRect.height - 17.0,
    );
    _paintPhotoCore(canvas, photoRect, 2.5);
  }

  /// 4. 晚风映室：深胡桃炭 35mm 胶片框 + 上下缘齿孔带 + 暗金 35MM 编号。
  void _paintCinemaMini(Canvas canvas, Size size) {
    final frameRect = Rect.fromLTWH(7, 6, size.width - 14, size.height - 12);
    final frameRRect = RRect.fromRectAndRadius(
      frameRect,
      const Radius.circular(4.5),
    );
    canvas.drawRRect(frameRRect, Paint()..color = pack.paperSurface);
    canvas.drawRRect(
      frameRRect,
      Paint()
        ..color = pack.accent.withValues(alpha: 0.48)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.85,
    );

    // 上下 35mm 胶片齿孔带
    final holeFill = Paint()..color = const Color(0xFF100E0C);
    final holeRim = Paint()
      ..color = pack.accent.withValues(alpha: 0.48)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.5;
    for (double x = frameRect.left + 5; x + 5.5 < frameRect.right - 4; x += 9.5) {
      final topHole = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, frameRect.top + 3.2, 5.2, 3.6),
        const Radius.circular(0.9),
      );
      canvas.drawRRect(topHole, holeFill);
      canvas.drawRRect(topHole, holeRim);

      if (x + 5.5 < frameRect.right - 26) {
        final botHole = RRect.fromRectAndRadius(
          Rect.fromLTWH(x, frameRect.bottom - 7.0, 5.2, 3.6),
          const Radius.circular(0.9),
        );
        canvas.drawRRect(botHole, holeFill);
        canvas.drawRRect(botHole, holeRim);
      }
    }

    final photoRect = Rect.fromLTWH(
      frameRect.left + 5.5,
      frameRect.top + 10.2,
      frameRect.width - 11.0,
      frameRect.height - 20.6,
    );
    _paintPhotoCore(canvas, photoRect, 2.0);

    // 右下暗金 35MM 微字
    _paintMiniText(
      canvas,
      '35MM',
      Offset(frameRect.right - 25.5, frameRect.bottom - 9.0),
      color: pack.accent.withValues(alpha: 0.92),
      fontSize: 6.4,
    );
  }

  /// 5. 釉白画集：3px 建筑微直角 + 1px 石墨实线零糊影 + 宽幅斜切内衬 + 右下 FIG 展签。
  void _paintPorcelainMini(Canvas canvas, Size size) {
    final frameRect = Rect.fromLTWH(8, 6, size.width - 16, size.height - 12);
    final frameRRect = RRect.fromRectAndRadius(
      frameRect,
      const Radius.circular(2.0),
    );
    // 零弥散模糊影，纯靠 1px 石墨实线立骨
    canvas.drawRRect(frameRRect, Paint()..color = pack.paperSurface);
    canvas.drawRRect(
      frameRRect,
      Paint()
        ..color = pack.cardBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    // 宽幅卡纸 Passe-partout 斜切凹槽内衬
    final matRect = Rect.fromLTWH(
      frameRect.left + 9.5,
      frameRect.top + 8.5,
      frameRect.width - 19.0,
      frameRect.height - 23.5,
    );
    canvas.drawRect(
      matRect.inflate(1.5),
      Paint()
        ..color = pack.textPrimary.withValues(alpha: 0.28)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.65,
    );
    _paintPhotoCore(canvas, matRect, 1.0);

    // 右下博物馆展签 FIG + 极简小方框
    canvas.drawRect(
      Rect.fromLTWH(frameRect.right - 24.5, frameRect.bottom - 8.8, 3.6, 3.6),
      Paint()
        ..color = pack.textPrimary.withValues(alpha: 0.8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7,
    );
    _paintMiniText(
      canvas,
      'FIG',
      Offset(frameRect.right - 19.2, frameRect.bottom - 10.6),
      color: pack.textPrimary.withValues(alpha: 0.84),
      fontSize: 6.4,
    );
  }

  void _paintMiniText(
    Canvas canvas,
    String text,
    Offset offset, {
    required Color color,
    required double fontSize,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: ThemeTypography.metaStyle(
          color: color,
          fontSize: fontSize,
          letterSpacing: 0.6,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    tp.paint(canvas, offset);
    tp.dispose();
  }

  @override
  bool shouldRepaint(covariant _MiniScenePreviewPainter oldDelegate) =>
      oldDelegate.pack.id != pack.id;
}
