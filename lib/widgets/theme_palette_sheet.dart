import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import 'spring_pressable.dart';

/// V7.2 首页快捷「纯色主题与柔光」实景微缩浮卡抽屉：
/// 5 张样卡分别以极净纯色画布、顶部柔和色温柔光与纯白/暖炭微缩浮卡呈现，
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
                                    '画廊纯色主题',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.sectionHeadingStyle(
                                      color: currentTheme.textPrimary,
                                      fontSize: 17.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '纯色画布与柔光浮卡即时切换',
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

  double get _outerRadius => (pack.cardRadius * 0.72).clamp(12.0, 18.0);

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
                            borderRadius: BorderRadius.circular(99.0),
                            color: pack.accent,
                          ),
                          child: Icon(
                            Icons.check_rounded,
                            size: 11.5,
                            color: pack.onAccent,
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
                      borderRadius: BorderRadius.circular(99.0),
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
                        fontWeight: FontWeight.w600,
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

/// V7.2 极净纯色微缩浮卡预览画笔：
/// 纯色底 + 顶部柔和色温漫光 + 纯白/暖炭迷你圆角浮卡 + 克制 accent 点缀（零纹理线条/网格/邮戳/齿孔）。
class _MiniScenePreviewPainter extends CustomPainter {
  const _MiniScenePreviewPainter({required this.pack});

  final GalleryThemePack pack;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // 1. 纯色画布底 + 顶部极淡色温柔漫光（纯径向渐变）
    canvas.drawRect(Offset.zero & size, Paint()..color = pack.canvasBase);
    final Color glowTint = pack.isDark ? pack.accent : const Color(0xFFFFFFFF);
    final Paint topGlow = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.25, -0.85),
        radius: 1.15,
        colors: <Color>[
          glowTint.withValues(alpha: pack.isDark ? 0.16 : 0.20),
          pack.secondaryAccent.withValues(alpha: pack.isDark ? 0.04 : 0.06),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.5, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, topGlow);

    // 2. 迷你纯白/暖炭圆角浮卡 + 双层柔和弥散影 + 0.6px 发丝描边
    final double cardR = (pack.cardRadius * 0.45).clamp(8.0, 11.0);
    final Rect frameRect = Rect.fromLTWH(8, 7, size.width - 16, size.height - 14);
    final RRect frameRRect = RRect.fromRectAndRadius(
      frameRect,
      Radius.circular(cardR),
    );
    final Color shadowInk =
        pack.isDark ? const Color(0xFF0E0D0C) : const Color(0xFF2F2A26);

    canvas.drawRRect(
      frameRRect.shift(const Offset(0, 3.2)),
      Paint()..color = shadowInk.withValues(alpha: pack.isDark ? 0.22 : 0.055),
    );
    canvas.drawRRect(
      frameRRect.shift(const Offset(0, 1.4)),
      Paint()..color = shadowInk.withValues(alpha: pack.isDark ? 0.26 : 0.075),
    );
    canvas.drawRRect(frameRRect, Paint()..color = pack.paperSurface);
    canvas.drawRRect(
      frameRRect,
      Paint()
        ..color = pack.cardBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = pack.cardBorderWidth,
    );

    // 3. 内部纯色留白画芯 + 克制 accent 点缀胶囊
    final double innerR = (pack.photoRadius * 0.45).clamp(5.0, 7.0);
    final Rect photoRect = Rect.fromLTWH(
      frameRect.left + 5.5,
      frameRect.top + 5.5,
      frameRect.width - 11.0,
      frameRect.height - 20.0,
    );
    _paintPhotoCore(canvas, photoRect, innerR);

    // 底部左侧克制标题占位柔条 + 右侧克制 accent 胶囊点缀
    final double footerY = frameRect.bottom - 7.5;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(frameRect.left + 7.5, footerY - 1.5, 26, 3.0),
        const Radius.circular(99),
      ),
      Paint()..color = pack.textSecondary.withValues(alpha: 0.34),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(frameRect.right - 19.5, footerY - 2.2, 12, 4.4),
        const Radius.circular(99),
      ),
      Paint()..color = pack.accent.withValues(alpha: 0.85),
    );
  }

  /// 在缩微相窗内绘柔和低饱和渐变画芯，纯粹干净无多余线饰。
  void _paintPhotoCore(Canvas canvas, Rect rect, double radius) {
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));

    final skyPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          pack.surfaceSecondary,
          pack.secondaryAccent.withValues(alpha: pack.isDark ? 0.40 : 0.42),
        ],
      ).createShader(rect);
    canvas.drawRect(rect, skyPaint);

    // 柔光远山色块
    final hillBack = Path()
      ..moveTo(rect.left, rect.bottom)
      ..lineTo(rect.left, rect.top + rect.height * 0.68)
      ..quadraticBezierTo(
        rect.left + rect.width * 0.34,
        rect.top + rect.height * 0.45,
        rect.left + rect.width * 0.68,
        rect.top + rect.height * 0.66,
      )
      ..lineTo(rect.right, rect.top + rect.height * 0.58)
      ..lineTo(rect.right, rect.bottom)
      ..close();
    canvas.drawPath(
      hillBack,
      Paint()..color = pack.accent.withValues(alpha: pack.isDark ? 0.36 : 0.30),
    );

    final hillFront = Path()
      ..moveTo(rect.left, rect.bottom)
      ..lineTo(rect.left, rect.top + rect.height * 0.78)
      ..quadraticBezierTo(
        rect.left + rect.width * 0.58,
        rect.top + rect.height * 0.58,
        rect.right,
        rect.top + rect.height * 0.76,
      )
      ..lineTo(rect.right, rect.bottom)
      ..close();
    canvas.drawPath(
      hillFront,
      Paint()..color = pack.accent.withValues(alpha: pack.isDark ? 0.56 : 0.48),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MiniScenePreviewPainter oldDelegate) =>
      oldDelegate.pack.id != pack.id;
}
