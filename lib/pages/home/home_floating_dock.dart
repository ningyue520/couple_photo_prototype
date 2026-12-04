import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';
import 'home_types.dart';

/// 首页底部悬浮液态玻璃主导航 Dock（相册 / 照片 / 新建或导入）。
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
    return Center(
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 220),
        opacity: dimmed ? 0.34 : 1.0,
        child: AnimatedScale(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          scale: dimmed ? 0.93 : 1.0,
          child: LiquidGlassContainer(
            theme: theme,
            tilt: tilt,
            borderRadius: 999,
            blurSigma: 12,
            fillColor: theme.glassFillElevated,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _DockTabButton(
                  active: activeTab == HomeTab.albums,
                  icon: Icons.photo_album_outlined,
                  activeIcon: Icons.photo_album_rounded,
                  label: '相册',
                  theme: theme,
                  onTap: () => onSelectTab(HomeTab.albums),
                ),
                const SizedBox(width: 4),
                _DockTabButton(
                  active: activeTab == HomeTab.timeline,
                  icon: Icons.grid_view_outlined,
                  activeIcon: Icons.grid_view_rounded,
                  label: '照片',
                  theme: theme,
                  onTap: () => onSelectTab(HomeTab.timeline),
                ),
                Container(
                  width: 1,
                  height: 20,
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  color: theme.dividerColor,
                ),
                Semantics(
                  button: true,
                  label: '新建或导入',
                  child: SpringPressable(
                    onTap: onPlusPressed,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.accent,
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
    required this.onTap,
  });

  final bool active;
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SpringPressable(
      onTap: () {
        if (!active) {
          V3HapticsBridge.trigger('light_tap');
          onTap();
        }
      },
      borderRadius: 999,
      rippleColor: theme.accent,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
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
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final buttonHPad = compact ? 8.5 : 11.0;
    final buttonFontSize = compact ? 11.5 : 12.5;
    final buttonGap = compact ? 4.5 : 6.0;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: LiquidGlassContainer(
        theme: theme,
        borderRadius: 999,
        blurSigma: 12,
        fillColor: theme.glassFillElevated,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 14,
          vertical: 8,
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
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: buttonHPad,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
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
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 9.5 : 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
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
                        borderRadius: 999,
                        rippleColor: const Color(0xFFFF6B7A),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: buttonHPad,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: const Color(0xFFFF6B7A).withValues(
                              alpha: selectedCount == 0 ? 0.12 : 0.2,
                            ),
                          ),
                          child: Text(
                            '删除',
                            style: TextStyle(
                              fontSize: buttonFontSize,
                              color: selectedCount == 0
                                  ? theme.textSecondary
                                  : const Color(0xFFFF6B7A),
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
