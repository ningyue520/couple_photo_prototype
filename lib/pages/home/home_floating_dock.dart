import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/gallery_theme_pack.dart';
import '../../widgets/spring_pressable.dart';
import 'home_types.dart';

/// 首页底部悬浮主导航 Dock（相册 / 照片 / 新建或导入）：
/// V7.1 采用 [AnimatedContainer] 随 [GalleryThemePack.dockRadius] 丝滑变形：
/// - warmPaper / seaSalt：28px 温润大圆胶囊
/// - teaHerb：12px 双细线书签木牌
/// - eveningCinema：12px 暗金细描边暗房控制台
/// - porcelain：4px 建筑微直角白底 + 1px 石墨实线零糊影
class HomeFloatingDock extends StatelessWidget {
  const HomeFloatingDock({
    super.key,
    required this.theme,
    required this.tilt,
    required this.activeTab,
    required this.dimmed,
    required this.onSelectTab,
    required this.onPlusPressed,
  });

  final AdaptivePhotoTheme theme;
  final Offset tilt;
  final HomeTab activeTab;
  final bool dimmed;
  final ValueChanged<HomeTab> onSelectTab;
  final VoidCallback onPlusPressed;

  double _resolveInnerRadius(GalleryThemePack pack) {
    if (pack.usesHardEditorialOutline) return 2.5;
    if (pack.dockRadius >= 24.0) return 22.0;
    return 8.0;
  }

  double _resolvePlusRadius(GalleryThemePack pack) {
    if (pack.usesHardEditorialOutline) return 3.0;
    if (pack.dockRadius >= 24.0) return 19.0;
    return 9.0;
  }

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Duration switchDuration = pack.effectiveSwitchDuration(context);
    final Duration scrollFadeDuration = reduceMotion
        ? AppMotion.reducedMotionFade
        : const Duration(milliseconds: 220);
    final Duration scrollScaleDuration = reduceMotion
        ? AppMotion.reducedMotionFade
        : const Duration(milliseconds: 240);

    final bool isPorcelain = pack.usesHardEditorialOutline;
    final bool isTeaHerb = pack.id == GalleryThemeId.teaHerb;
    final bool isCinema = pack.id == GalleryThemeId.eveningCinema;
    final double outerRadius = pack.dockRadius;
    final double innerRadius = _resolveInnerRadius(pack);
    final double plusRadius = _resolvePlusRadius(pack);

    final Color dockFill = isPorcelain
        ? pack.paperSurface
        : theme.glassFillElevated;
    final Color dockBorder = isPorcelain
        ? pack.cardBorder
        : isTeaHerb
            ? pack.accent.withValues(alpha: 0.56)
            : isCinema
                ? pack.accent.withValues(alpha: 0.44)
                : theme.cardBorderColor;
    final double dockBorderWidth = isPorcelain
        ? 1.0
        : isTeaHerb
            ? 1.1
            : isCinema
                ? 0.95
                : 0.85;
    final List<BoxShadow> dockShadows =
        isPorcelain || pack.shadowStrength <= 0.01
            ? const <BoxShadow>[]
            : <BoxShadow>[
                BoxShadow(
                  color: pack.isDark
                      ? Colors.black.withValues(alpha: 0.42)
                      : theme.subtleShadowColor,
                  blurRadius: pack.isDark ? 20 : 16,
                  offset: Offset(0, pack.isDark ? 7 : 5),
                ),
              ];

    return Center(
      child: AnimatedOpacity(
        duration: scrollFadeDuration,
        opacity: dimmed ? 0.34 : 1.0,
        child: AnimatedScale(
          duration: scrollScaleDuration,
          curve: Curves.easeOutCubic,
          scale: dimmed ? 0.93 : 1.0,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: AnimatedContainer(
              duration: switchDuration,
              curve: pack.switchCurve,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(outerRadius),
                color: dockFill,
                border: Border.all(
                  color: dockBorder,
                  width: dockBorderWidth,
                ),
                boxShadow: dockShadows,
              ),
              child: Stack(
                children: <Widget>[
                  if (isTeaHerb)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _DockDoubleLinePainter(
                            color: pack.accent.withValues(alpha: 0.34),
                            outerRadius: outerRadius,
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 5,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _DockTabButton(
                          active: activeTab == HomeTab.albums,
                          icon: Icons.photo_album_outlined,
                          activeIcon: Icons.photo_album_rounded,
                          label: '相册',
                          theme: theme,
                          pillRadius: innerRadius,
                          switchDuration: switchDuration,
                          onTap: () => onSelectTab(HomeTab.albums),
                        ),
                        const SizedBox(width: 4),
                        _DockTabButton(
                          active: activeTab == HomeTab.timeline,
                          icon: Icons.grid_view_outlined,
                          activeIcon: Icons.grid_view_rounded,
                          label: '照片',
                          theme: theme,
                          pillRadius: innerRadius,
                          switchDuration: switchDuration,
                          onTap: () => onSelectTab(HomeTab.timeline),
                        ),
                        Container(
                          width: isPorcelain ? 1.0 : 0.85,
                          height: 20,
                          margin: const EdgeInsets.symmetric(horizontal: 6),
                          color: theme.dividerColor,
                        ),
                        Semantics(
                          button: true,
                          label: '新建或导入',
                          child: SpringPressable(
                            onTap: onPlusPressed,
                            borderRadius: plusRadius,
                            rippleColor: theme.accent,
                            child: AnimatedContainer(
                              duration: switchDuration,
                              curve: pack.switchCurve,
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(plusRadius),
                                color: theme.accent,
                                border: isPorcelain
                                    ? Border.all(
                                        color: pack.textPrimary.withValues(
                                          alpha: 0.55,
                                        ),
                                        width: 0.85,
                                      )
                                    : null,
                              ),
                              child: Icon(
                                Icons.add_rounded,
                                size: 20,
                                color: theme.onAccent,
                              ),
                            ),
                          ),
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
    );
  }
}

class _DockDoubleLinePainter extends CustomPainter {
  const _DockDoubleLinePainter({
    required this.color,
    required this.outerRadius,
  });

  final Color color;
  final double outerRadius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 12 || size.height < 12) return;
    final rect = Offset.zero & size;
    final inner = rect.deflate(2.8);
    final double r = (outerRadius - 2.6).clamp(2.0, 24.0);
    canvas.drawRRect(
      RRect.fromRectAndRadius(inner, Radius.circular(r)),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6,
    );
  }

  @override
  bool shouldRepaint(covariant _DockDoubleLinePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.outerRadius != outerRadius;
}

class _DockTabButton extends StatelessWidget {
  const _DockTabButton({
    required this.active,
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.theme,
    required this.pillRadius,
    required this.switchDuration,
    required this.onTap,
  });

  final bool active;
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final AdaptivePhotoTheme theme;
  final double pillRadius;
  final Duration switchDuration;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: SpringPressable(
        onTap: () {
          if (!active) {
            V3HapticsBridge.trigger('light_tap');
            onTap();
          }
        },
        borderRadius: pillRadius,
        rippleColor: theme.accent,
        child: AnimatedContainer(
          duration: switchDuration,
          curve: pack.switchCurve,
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(pillRadius),
            color: active ? theme.controlActiveBg : Colors.transparent,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                active ? activeIcon : icon,
                size: 17,
                color: active ? theme.controlActiveFg : theme.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: AppTheme.secondaryMetaStyle.copyWith(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active ? theme.controlActiveFg : theme.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 时间流多选状态下的底部批量操作栏（整理 / 移入相册 / 删除）。
class HomeTimelineSelectionBar extends StatelessWidget {
  const HomeTimelineSelectionBar({
    super.key,
    required this.theme,
    required this.selectedCount,
    this.onBatchEditPressed,
    required this.onMovePressed,
    required this.onDeletePressed,
  });

  final AdaptivePhotoTheme theme;
  final int selectedCount;
  final VoidCallback? onBatchEditPressed;
  final VoidCallback onMovePressed;
  final VoidCallback onDeletePressed;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final double barRadius = pack.dockRadius;
    final double btnRadius = pack.controlPillRadius;
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final buttonHPad = compact ? 8.5 : 11.0;
    final buttonFontSize = compact ? 11.5 : 12.5;
    final buttonGap = compact ? 4.5 : 6.0;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: AnimatedContainer(
        duration: switchDuration,
        curve: pack.switchCurve,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 14,
          vertical: 8,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(barRadius),
          color: isPorcelain ? pack.paperSurface : theme.glassFillElevated,
          border: Border.all(
            color: isPorcelain ? pack.cardBorder : theme.cardBorderColor,
            width: isPorcelain ? 1.0 : 0.85,
          ),
          boxShadow: isPorcelain || pack.shadowStrength <= 0.01
              ? const <BoxShadow>[]
              : <BoxShadow>[
                  BoxShadow(
                    color: theme.subtleShadowColor,
                    blurRadius: 16,
                    offset: const Offset(0, 5),
                  ),
                ],
        ),
        child: Row(
          children: <Widget>[
            Text(
              '已选 $selectedCount 帧',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: compact ? 12 : 13,
                fontWeight: FontWeight.w500,
                color: theme.textPrimary,
              ),
            ),
            SizedBox(width: compact ? 6 : 8),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (onBatchEditPressed != null) ...<Widget>[
                        SpringPressable(
                          onTap:
                              selectedCount == 0 ? () {} : onBatchEditPressed,
                          borderRadius: btnRadius,
                          rippleColor: theme.accent,
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: buttonHPad,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(btnRadius),
                              color: theme.cardSurfaceBg,
                              border: Border.all(color: theme.cardBorderColor),
                            ),
                            child: Text(
                              '整理',
                              style: TextStyle(
                                fontSize: buttonFontSize,
                                color: selectedCount == 0
                                    ? theme.textSecondary
                                    : theme.textPrimary,
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: buttonGap),
                      ],
                      SpringPressable(
                        onTap: selectedCount == 0 ? () {} : onMovePressed,
                        borderRadius: btnRadius,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 9.5 : 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(btnRadius),
                            color: selectedCount == 0
                                ? theme.controlActiveBg.withValues(alpha: 0.35)
                                : theme.controlActiveBg,
                          ),
                          child: Text(
                            '移入相册',
                            style: TextStyle(
                              fontSize: buttonFontSize,
                              fontWeight: FontWeight.w600,
                              color: theme.controlActiveFg,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: buttonGap),
                      SpringPressable(
                        onTap: selectedCount == 0 ? () {} : onDeletePressed,
                        borderRadius: btnRadius,
                        rippleColor: theme.dangerColor,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: buttonHPad,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(btnRadius),
                            color: theme.dangerColor.withValues(
                              alpha: selectedCount == 0 ? 0.12 : 0.2,
                            ),
                          ),
                          child: Text(
                            '删除',
                            style: TextStyle(
                              fontSize: buttonFontSize,
                              color: selectedCount == 0
                                  ? theme.textSecondary
                                  : theme.dangerColor,
                            ),
                          ),
                        ),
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
  }
}
