import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';

/// 首页极简杂志刊头（含情侣纪念日入口、搜索、主题氛围切换与画册计数）。
class HomeMagazineHeader extends StatelessWidget {
  const HomeMagazineHeader({
    super.key,
    required this.theme,
    required this.atmosphere,
    required this.coupleLabel,
    required this.togetherDays,
    required this.albumCount,
    required this.totalPhotoCount,
    required this.onSearchTap,
    required this.onAtmosphereTap,
    required this.onCoupleProfileTap,
    this.onSettingsTap,
  });

  final AdaptivePhotoTheme theme;
  final ThemeAtmosphere atmosphere;
  final String coupleLabel;
  final int? togetherDays;
  final int albumCount;
  final int totalPhotoCount;
  final VoidCallback onSearchTap;
  final VoidCallback onAtmosphereTap;
  final VoidCallback onCoupleProfileTap;
  final VoidCallback? onSettingsTap;

  @override
  Widget build(BuildContext context) {
    final IconData atmosphereIcon = switch (atmosphere) {
      ThemeAtmosphere.adaptive => Icons.auto_awesome_outlined,
      ThemeAtmosphere.morningLight => Icons.wb_sunny_outlined,
      ThemeAtmosphere.velvetDark => Icons.dark_mode_outlined,
    };

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Text(
                    '与你同框',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.albumTitleStyle.copyWith(
                      fontSize: 28,
                      letterSpacing: 1.4,
                      color: theme.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Semantics(
                  button: true,
                  label: '搜索回忆',
                  child: SpringPressable(
                    onTap: onSearchTap,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: LiquidGlassContainer(
                      theme: theme,
                      borderRadius: 999,
                      blurSigma: 0,
                      enableBlur: false,
                      fillColor: theme.glassFillElevated,
                      padding: const EdgeInsets.all(8.5),
                      child: Icon(
                        Icons.search_rounded,
                        size: 18,
                        color: theme.textPrimary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Semantics(
                  button: true,
                  label: '切换主题氛围',
                  child: SpringPressable(
                    onTap: onAtmosphereTap,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: LiquidGlassContainer(
                      theme: theme,
                      borderRadius: 999,
                      blurSigma: 0,
                      enableBlur: false,
                      fillColor: theme.glassFillElevated,
                      padding: const EdgeInsets.all(8.5),
                      child: Icon(
                        atmosphereIcon,
                        size: 18,
                        color: theme.textPrimary,
                      ),
                    ),
                  ),
                ),
                if (onSettingsTap != null) ...<Widget>[
                  const SizedBox(width: 6),
                  Semantics(
                    button: true,
                    label: '画廊设置与备份',
                    child: SpringPressable(
                      key: const Key('home_settings_btn'),
                      onTap: onSettingsTap!,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: LiquidGlassContainer(
                        theme: theme,
                        borderRadius: 999,
                        blurSigma: 0,
                        enableBlur: false,
                        fillColor: theme.glassFillElevated,
                        padding: const EdgeInsets.all(8.5),
                        child: Icon(
                          Icons.tune_rounded,
                          size: 18,
                          color: theme.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Flexible(
                  child: SpringPressable(
                    onTap: onCoupleProfileTap,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 2.5,
                        horizontal: 8,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.accent.withValues(
                          alpha: theme.isLight ? 0.09 : 0.16,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.favorite_rounded,
                            size: 12,
                            color: theme.accent,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              togetherDays != null
                                  ? '$coupleLabel · 相伴 $togetherDays 天'
                                  : coupleLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 12.5,
                                color: theme.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.edit_outlined,
                            size: 11,
                            color: theme.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '$albumCount 本 · $totalPhotoCount 帧',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 11.5,
                    color: theme.textSecondary,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 轻盈杂志风分类联动导航条（含流淌指示条与新建分类入口）。
class HomeCategoryTabBar extends StatelessWidget {
  const HomeCategoryTabBar({
    super.key,
    required this.tabs,
    required this.categoryPageValue,
    required this.categoryTabKeys,
    required this.theme,
    required this.onSelectCategory,
    required this.onLongPressCategory,
    required this.onAddCategoryTap,
  });

  final List<String> tabs;
  final ValueListenable<double> categoryPageValue;
  final Map<String, GlobalKey> categoryTabKeys;
  final AdaptivePhotoTheme theme;
  final ValueChanged<String> onSelectCategory;
  final ValueChanged<String> onLongPressCategory;
  final VoidCallback onAddCategoryTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: ValueListenableBuilder<double>(
        valueListenable: categoryPageValue,
        builder: (context, currentPageValue, _) {
          return ListView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            children: <Widget>[
              for (int i = 0; i < tabs.length; i++)
                _CategoryTabItem(
                  category: tabs[i],
                  tabKey: categoryTabKeys.putIfAbsent(tabs[i], GlobalKey.new),
                  index: i,
                  currentPageValue: currentPageValue,
                  theme: theme,
                  editable: i > 0,
                  onSelect: () => onSelectCategory(tabs[i]),
                  onLongPress: i > 0
                      ? () => onLongPressCategory(tabs[i])
                      : null,
                ),
              Padding(
                padding: const EdgeInsets.only(left: 2),
                child: SpringPressable(
                  onTap: onAddCategoryTap,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.add_rounded,
                          size: 14,
                          color: theme.textSecondary,
                        ),
                        const SizedBox(width: 2),
                        Text(
                          '分类',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: theme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _CategoryTabItem extends StatelessWidget {
  const _CategoryTabItem({
    required this.category,
    required this.tabKey,
    required this.index,
    required this.currentPageValue,
    required this.theme,
    required this.editable,
    required this.onSelect,
    required this.onLongPress,
  });

  final String category;
  final GlobalKey tabKey;
  final int index;
  final double currentPageValue;
  final AdaptivePhotoTheme theme;
  final bool editable;
  final VoidCallback onSelect;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final double delta = index - currentPageValue;
    final double proximity = (1.0 - delta.abs()).clamp(0.0, 1.0);
    final Color labelColor = Color.lerp(
      theme.textSecondary,
      theme.textPrimary,
      proximity,
    )!;
    final double scale = 0.96 + 0.06 * proximity;
    final double indicatorWidth = 20.0 * Curves.easeOutCubic.transform(proximity);
    final double indicatorOffsetX = -delta.clamp(-1.0, 1.0) * 10.0;

    return Padding(
      key: tabKey,
      padding: const EdgeInsets.only(right: 16),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: editable ? onLongPress : null,
        onTap: () {
          V3HapticsBridge.trigger('glass_switch');
          onSelect();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Transform.scale(
                scale: scale,
                child: Text(
                  category,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 14,
                    fontWeight:
                        proximity >= 0.55 ? FontWeight.w600 : FontWeight.w400,
                    color: labelColor,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Transform.translate(
                offset: Offset(indicatorOffsetX, 0),
                child: Container(
                  width: indicatorWidth,
                  height: 2.5,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(99),
                    color: theme.accent.withValues(
                      alpha: proximity.clamp(0.0, 1.0),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
