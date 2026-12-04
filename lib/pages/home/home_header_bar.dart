import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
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
                      letterSpacing: theme.pack.titleLetterSpacing,
                      color: theme.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                LiquidGlassContainer(
                  theme: theme,
                  borderRadius: 999,
                  blurSigma: 0,
                  enableBlur: false,
                  fillColor: theme.glassFillElevated,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 3,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _HeaderCapsuleAction(
                        icon: Icons.search_rounded,
                        semanticLabel: '搜索回忆',
                        theme: theme,
                        onTap: onSearchTap,
                      ),
                      Container(
                        width: 0.6,
                        height: 14,
                        color: theme.dividerColor,
                      ),
                      _HeaderCapsuleAction(
                        icon: Icons.palette_outlined,
                        semanticLabel: '切换主题氛围',
                        theme: theme,
                        accentTint: true,
                        onTap: onAtmosphereTap,
                      ),
                      if (onSettingsTap != null) ...<Widget>[
                        Container(
                          width: 0.6,
                          height: 14,
                          color: theme.dividerColor,
                        ),
                        _HeaderCapsuleAction(
                          buttonKey: const Key('home_settings_btn'),
                          icon: Icons.tune_rounded,
                          semanticLabel: '画廊设置与备份',
                          theme: theme,
                          onTap: onSettingsTap!,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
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
                                fontFeatures: ThemeTypography.tabularFigures,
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
                    fontFeatures: ThemeTypography.tabularFigures,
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

class _HeaderCapsuleAction extends StatelessWidget {
  const _HeaderCapsuleAction({
    this.buttonKey,
    required this.icon,
    required this.semanticLabel,
    required this.theme,
    required this.onTap,
    this.accentTint = false,
  });

  final Key? buttonKey;
  final IconData icon;
  final String semanticLabel;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;
  final bool accentTint;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: SpringPressable(
        key: buttonKey,
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 5.5),
          child: Icon(
            icon,
            size: 17.5,
            color: accentTint ? theme.accent : theme.textPrimary,
          ),
        ),
      ),
    );
  }
}

/// 轻盈杂志风分类联动导航条（含流淌指示条与新建分类入口）。
class HomeCategoryTabBar extends StatefulWidget {
  const HomeCategoryTabBar({
    super.key,
    required this.tabs,
    required this.categoryPageValue,
    this.selectedCategory,
    this.categoryTabKeys,
    required this.theme,
    required this.onSelectCategory,
    required this.onLongPressCategory,
    required this.onAddCategoryTap,
  });

  final List<String> tabs;
  final ValueListenable<double> categoryPageValue;
  final String? selectedCategory;
  final Map<String, GlobalKey>? categoryTabKeys;
  final AdaptivePhotoTheme theme;
  final ValueChanged<String> onSelectCategory;
  final ValueChanged<String> onLongPressCategory;
  final VoidCallback onAddCategoryTap;

  @override
  State<HomeCategoryTabBar> createState() => _HomeCategoryTabBarState();
}

class _HomeCategoryTabBarState extends State<HomeCategoryTabBar> {
  final Map<String, GlobalKey> _ownedTabKeys = <String, GlobalKey>{};

  Map<String, GlobalKey> get _effectiveKeys =>
      widget.categoryTabKeys ?? _ownedTabKeys;

  @override
  void didUpdateWidget(covariant HomeCategoryTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextCat = widget.selectedCategory;
    if (nextCat != null && nextCat != oldWidget.selectedCategory) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _scrollCategoryIntoView(nextCat);
        }
      });
    }
  }

  void _scrollCategoryIntoView(String category) {
    final ctx = _effectiveKeys[category]?.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.45,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final keys = _effectiveKeys;
    return SizedBox(
      height: 44,
      child: ValueListenableBuilder<double>(
        valueListenable: widget.categoryPageValue,
        builder: (context, currentPageValue, _) {
          return ListView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            children: <Widget>[
              for (int i = 0; i < widget.tabs.length; i++)
                _CategoryTabItem(
                  category: widget.tabs[i],
                  tabKey: keys.putIfAbsent(widget.tabs[i], GlobalKey.new),
                  index: i,
                  currentPageValue: currentPageValue,
                  theme: widget.theme,
                  editable: i > 0,
                  onSelect: () {
                    _scrollCategoryIntoView(widget.tabs[i]);
                    widget.onSelectCategory(widget.tabs[i]);
                  },
                  onLongPress: i > 0
                      ? () => widget.onLongPressCategory(widget.tabs[i])
                      : null,
                ),
              Padding(
                padding: const EdgeInsets.only(left: 2),
                child: SpringPressable(
                  onTap: widget.onAddCategoryTap,
                  borderRadius: 999,
                  rippleColor: widget.theme.accent,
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
                          color: widget.theme.textSecondary,
                        ),
                        const SizedBox(width: 2),
                        Text(
                          '分类',
                          style: ThemeTypography.metaStyle(
                            fontSize: 12.5,
                            color: widget.theme.textSecondary,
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
