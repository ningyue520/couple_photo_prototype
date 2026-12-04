import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/spring_pressable.dart';
import 'home_types.dart';

/// V7.2 极净 Apple / Muji 底部悬浮主导航 Dock：
/// 统一使用极净纯白/暖炭浮胶囊 + `0.6px` 透光发丝描边 + 细腻双层弥散投影，
/// 选中态使用温润深暖炭 `controlActiveBg` 与高对比 `controlActiveFg`。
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

    final double outerRadius = pack.dockRadius;
    final double innerRadius = (outerRadius - 6.0).clamp(16.0, 24.0);
    final double plusRadius = (outerRadius - 9.0).clamp(14.0, 20.0);
    final Color shadowInk =
        theme.isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);

    final List<BoxShadow> dockShadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : <BoxShadow>[
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (theme.isLight ? 0.06 : 0.28) * pack.shadowStrength,
              ),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (theme.isLight ? 0.06 : 0.24) * pack.shadowStrength,
              ),
              blurRadius: 24,
              offset: const Offset(0, 10),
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
                color: theme.glassFillElevated,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: pack.cardBorderWidth,
                ),
                boxShadow: dockShadows,
              ),
              child: Padding(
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
                      width: 0.7,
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
                            color: theme.controlActiveBg,
                          ),
                          child: Icon(
                            Icons.add_rounded,
                            size: 20,
                            color: theme.controlActiveFg,
                          ),
                        ),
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
  }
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
                style: ThemeTypography.metaStyle(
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
    final double barRadius = pack.dockRadius;
    final double btnRadius = pack.controlPillRadius;
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final buttonHPad = compact ? 8.5 : 11.0;
    final buttonFontSize = compact ? 11.5 : 12.5;
    final buttonGap = compact ? 4.5 : 6.0;
    final Color shadowInk =
        theme.isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);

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
          color: theme.glassFillElevated,
          border: Border.all(
            color: theme.cardBorderColor,
            width: pack.cardBorderWidth,
          ),
          boxShadow: pack.shadowStrength <= 0.01
              ? const <BoxShadow>[]
              : <BoxShadow>[
                  BoxShadow(
                    color: shadowInk.withValues(
                      alpha: (theme.isLight ? 0.06 : 0.26) * pack.shadowStrength,
                    ),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
        ),
        child: Row(
          children: <Widget>[
            Text(
              '已选 $selectedCount 帧',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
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
                              alpha: selectedCount == 0
                                  ? 0.06
                                  : (theme.isLight ? 0.10 : 0.12),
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
