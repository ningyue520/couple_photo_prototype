import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import '../../theme/gallery_theme_pack.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/spring_pressable.dart';

/// 首页极简杂志刊头（含情侣纪念日入口、搜索、主题氛围切换与画册计数）：
/// V7.1 随 5 套主题同步换装刊头方印、Editorial Rule 通栏细线及工具条几何骨骼。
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
    final pack = theme.pack;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);
    final double toolRadius = pack.dockRadius;
    final double actionRadius = pack.controlPillRadius;
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final bool isTeaHerb = pack.id == GalleryThemeId.teaHerb;
    final bool isCinema = pack.id == GalleryThemeId.eveningCinema;

    final Color toolBorderColor = isPorcelain
        ? pack.cardBorder
        : isTeaHerb
            ? pack.accent.withValues(alpha: 0.48)
            : isCinema
                ? pack.accent.withValues(alpha: 0.40)
                : theme.cardBorderColor;

    final List<BoxShadow> toolShadows =
        isPorcelain || pack.shadowStrength <= 0.01
            ? const <BoxShadow>[]
            : <BoxShadow>[
                BoxShadow(
                  color: theme.subtleShadowColor,
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ];

    return SafeArea(
      bottom: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: <Widget>[
                              Text(
                                '与你同框',
                                maxLines: 1,
                                softWrap: false,
                                style: AppTheme.albumTitleStyle.copyWith(
                                  fontSize: 27,
                                  letterSpacing: pack.titleLetterSpacing,
                                  color: theme.textPrimary,
                                ),
                              ),
                              if (pack.showHeaderSeal) ...<Widget>[
                                const SizedBox(width: 7),
                                const _HeaderSquareSeal(),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    AnimatedContainer(
                      duration: switchDuration,
                      curve: pack.switchCurve,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(toolRadius),
                        color: isPorcelain
                            ? pack.paperSurface
                            : theme.glassFillElevated,
                        border: Border.all(
                          color: toolBorderColor,
                          width: isPorcelain ? 1.0 : (isTeaHerb ? 1.05 : 0.85),
                        ),
                        boxShadow: toolShadows,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          _HeaderCapsuleAction(
                            icon: Icons.search_rounded,
                            semanticLabel: '搜索回忆',
                            theme: theme,
                            actionRadius: actionRadius,
                            onTap: onSearchTap,
                          ),
                          Container(
                            width: isPorcelain ? 0.9 : 0.65,
                            height: 14,
                            color: theme.dividerColor,
                          ),
                          _HeaderCapsuleAction(
                            icon: Icons.palette_outlined,
                            semanticLabel: '切换主题氛围',
                            theme: theme,
                            actionRadius: actionRadius,
                            accentTint: true,
                            onTap: onAtmosphereTap,
                          ),
                          if (onSettingsTap != null) ...<Widget>[
                            Container(
                              width: isPorcelain ? 0.9 : 0.65,
                              height: 14,
                              color: theme.dividerColor,
                            ),
                            _HeaderCapsuleAction(
                              buttonKey: const Key('home_settings_btn'),
                              icon: Icons.tune_rounded,
                              semanticLabel: '画廊设置与备份',
                              theme: theme,
                              actionRadius: actionRadius,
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
                        borderRadius: actionRadius,
                        rippleColor: theme.accent,
                        child: AnimatedContainer(
                          duration: switchDuration,
                          curve: pack.switchCurve,
                          padding: const EdgeInsets.symmetric(
                            vertical: 2.5,
                            horizontal: 8,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(actionRadius),
                            color: isPorcelain
                                ? pack.paperSurface
                                : theme.accent.withValues(
                                    alpha: theme.isLight ? 0.11 : 0.18,
                                  ),
                            border: isPorcelain || isTeaHerb
                                ? Border.all(
                                    color: isPorcelain
                                        ? pack.cardBorder.withValues(alpha: 0.72)
                                        : pack.accent.withValues(alpha: 0.36),
                                    width: isPorcelain ? 0.85 : 0.7,
                                  )
                                : null,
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
                                    fontSize: 12.2,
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
                    const SizedBox(width: 8),
                    Text(
                      '$albumCount 本 · $totalPhotoCount 帧',
                      maxLines: 1,
                      softWrap: false,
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
          // 釉白画集：顶栏与下方内容区之间的 1px 石墨 Editorial Rule 通栏细线
          AnimatedContainer(
            duration: switchDuration,
            curve: pack.switchCurve,
            height: pack.showHeaderEditorialRule ? 1.0 : 0.0,
            margin: const EdgeInsets.symmetric(horizontal: 20),
            color: pack.showHeaderEditorialRule
                ? pack.cardBorder
                : Colors.transparent,
          ),
        ],
      ),
    );
  }
}

/// 山野茶笺专属刊头端正小方印「同框」（低饱和深茶墨 #425A44，WCAG AA >= 4.5:1）。
class _HeaderSquareSeal extends StatelessWidget {
  const _HeaderSquareSeal();

  @override
  Widget build(BuildContext context) {
    const Color sealInk = GalleryThemePack.teaHerbSealInk;
    return ExcludeSemantics(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(2.5),
          color: sealInk.withValues(alpha: 0.10),
          border: Border.all(
            color: sealInk.withValues(alpha: 0.78),
            width: 0.95,
          ),
        ),
        child: Text(
          '同框',
          maxLines: 1,
          textScaler: TextScaler.noScaling,
          style: ThemeTypography.sectionHeadingStyle(
            color: sealInk,
            fontSize: 9.5,
            letterSpacing: 0.8,
            height: 1.15,
            fontWeight: FontWeight.w600,
          ),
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
    required this.actionRadius,
    required this.onTap,
    this.accentTint = false,
  });

  final Key? buttonKey;
  final IconData icon;
  final String semanticLabel;
  final AdaptivePhotoTheme theme;
  final double actionRadius;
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
        borderRadius: actionRadius,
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

/// 轻盈杂志风分类联动导航条（含 5 套主题专属选中装帧态与新建分类入口）：
/// - 120Hz 横滑零重排（teaHerb 括弧采用 Stack 浮层不改变 Tab 宽，seaSalt 虚线框采用固定色静态层 + Opacity）；
/// - 透明热区铺满整条 barHeight，不撑大视觉外框。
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
    final double textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.5);
    final double barHeight = 44.0 + (textScale - 1.0) * 16.0;
    final double addRadius = widget.theme.controlPillRadius;

    return SizedBox(
      height: barHeight,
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
                  barHeight: barHeight,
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
              SizedBox(
                height: barHeight,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 2),
                    child: SpringPressable(
                      onTap: widget.onAddCategoryTap,
                      borderRadius: addRadius,
                      rippleColor: widget.theme.accent,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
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
    required this.barHeight,
    required this.theme,
    required this.editable,
    required this.onSelect,
    required this.onLongPress,
  });

  final String category;
  final GlobalKey tabKey;
  final int index;
  final double currentPageValue;
  final double barHeight;
  final AdaptivePhotoTheme theme;
  final bool editable;
  final VoidCallback onSelect;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final double delta = index - currentPageValue;
    final double proximity = (1.0 - delta.abs()).clamp(0.0, 1.0);
    final style = theme.categoryIndicatorStyle;
    final double rightGap = switch (style) {
      GalleryCategoryIndicatorStyle.porcelainSolidBox => 10.0,
      GalleryCategoryIndicatorStyle.herbBracketLabel => 20.0,
      _ => 14.0,
    };

    final Widget visualTab = switch (style) {
      GalleryCategoryIndicatorStyle.terracottaUnderline => _buildUnderlineTab(
        proximity: proximity,
        delta: delta,
        isCinemaGold: false,
      ),
      GalleryCategoryIndicatorStyle.cinemaGoldLine => _buildUnderlineTab(
        proximity: proximity,
        delta: delta,
        isCinemaGold: true,
      ),
      GalleryCategoryIndicatorStyle.seaPostcardCapsule => _buildSeaPostcardTab(
        proximity: proximity,
      ),
      GalleryCategoryIndicatorStyle.herbBracketLabel =>
        _buildTeaHerbBracketTab(proximity: proximity),
      GalleryCategoryIndicatorStyle.porcelainSolidBox =>
        _buildPorcelainSolidTab(proximity: proximity),
    };

    return Padding(
      key: tabKey,
      padding: EdgeInsets.only(right: rightGap),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: editable ? onLongPress : null,
        onTap: () {
          V3HapticsBridge.trigger('glass_switch');
          onSelect();
        },
        child: SizedBox(
          height: barHeight,
          child: Center(child: visualTab),
        ),
      ),
    );
  }

  /// 午后暖纸（暖陶柔和下划线）& 晚风映室（暖金胶片细下划线）。
  Widget _buildUnderlineTab({
    required double proximity,
    required double delta,
    required bool isCinemaGold,
  }) {
    final Color labelColor = Color.lerp(
      theme.textSecondary,
      theme.textPrimary,
      proximity,
    )!;
    final double scale = 0.96 + 0.05 * proximity;
    final double curveVal = Curves.easeOutCubic.transform(proximity);
    final double indicatorWidth = (isCinemaGold ? 24.0 : 21.0) * curveVal;
    final double indicatorOffsetX = -delta.clamp(-1.0, 1.0) * 9.0;

    return Padding(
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
                fontSize: 13.8,
                fontWeight:
                    proximity >= 0.55 ? FontWeight.w600 : FontWeight.w400,
                color: labelColor,
              ),
            ),
          ),
          const SizedBox(height: 3.5),
          Transform.translate(
            offset: Offset(indicatorOffsetX, 0),
            child: isCinemaGold
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (indicatorWidth > 6)
                        Container(
                          width: 2.2,
                          height: 2.2,
                          margin: const EdgeInsets.only(right: 2.5),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: theme.accent.withValues(alpha: proximity),
                          ),
                        ),
                      Container(
                        width: indicatorWidth,
                        height: 1.5,
                        color: theme.accent.withValues(alpha: proximity),
                      ),
                      if (indicatorWidth > 6)
                        Container(
                          width: 2.2,
                          height: 2.2,
                          margin: const EdgeInsets.only(left: 2.5),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: theme.accent.withValues(alpha: proximity),
                          ),
                        ),
                    ],
                  )
                : Container(
                    width: indicatorWidth,
                    height: 2.8,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(99),
                      color: theme.accent.withValues(alpha: proximity),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 海盐晴空：浅雾邮简虚线胶囊（底框独立 Opacity + 静态固定色 CustomPaint，120Hz 零 computeMetrics 重算）。
  Widget _buildSeaPostcardTab({required double proximity}) {
    final Color labelColor = Color.lerp(
      theme.textSecondary,
      theme.textPrimary,
      proximity,
    )!;
    return Stack(
      alignment: Alignment.center,
      children: <Widget>[
        Positioned.fill(
          child: IgnorePointer(
            child: Opacity(
              opacity: proximity,
              child: RepaintBoundary(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.accent.withValues(alpha: 0.12),
                  ),
                  child: CustomPaint(
                    painter: _DashedCapsuleTabPainter(
                      color: theme.accent.withValues(alpha: 0.65),
                      radius: 999,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
          child: Text(
            category,
            style: AppTheme.secondaryMetaStyle.copyWith(
              fontSize: 13.5,
              fontWeight: proximity >= 0.55 ? FontWeight.w600 : FontWeight.w400,
              color: labelColor,
            ),
          ),
        ),
      ],
    );
  }

  /// 山野茶笺：端正古籍括弧签「 分类 」（0-relayout 浮层括弧，恒定占位宽与首项自然左对齐）。
  Widget _buildTeaHerbBracketTab({required double proximity}) {
    final Color labelColor = Color.lerp(
      theme.textSecondary,
      theme.textPrimary,
      proximity,
    )!;
    final TextStyle bracketStyle = ThemeTypography.sectionHeadingStyle(
      color: theme.accent,
      fontSize: 13.5,
      letterSpacing: 0,
      height: 1.2,
      fontWeight: FontWeight.w500,
    );

    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 3),
          child: Text(
            category,
            style: AppTheme.secondaryMetaStyle.copyWith(
              fontSize: 13.8,
              fontWeight: proximity >= 0.55 ? FontWeight.w600 : FontWeight.w400,
              color: labelColor,
            ),
          ),
        ),
        Positioned(
          left: -12,
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: Opacity(
                opacity: proximity,
                child: Text('「', style: bracketStyle),
              ),
            ),
          ),
        ),
        Positioned(
          right: -12,
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: Opacity(
                opacity: proximity,
                child: Text('」', style: bracketStyle),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 釉白画集：3px 直角黑底反白方签。
  Widget _buildPorcelainSolidTab({required double proximity}) {
    final Color bgColor = Color.lerp(
      Colors.transparent,
      theme.controlActiveBg,
      proximity,
    )!;
    final Color fgColor = Color.lerp(
      theme.textSecondary,
      theme.controlActiveFg,
      proximity,
    )!;
    final Color borderColor = Color.lerp(
      theme.pack.cardBorder.withValues(alpha: 0.24),
      theme.controlActiveBg,
      proximity,
    )!;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9.5, vertical: 4.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(3.0),
        color: bgColor,
        border: Border.all(color: borderColor, width: 0.9),
      ),
      child: Text(
        category,
        style: AppTheme.secondaryMetaStyle.copyWith(
          fontSize: 13.2,
          letterSpacing: 0.4,
          fontWeight: proximity >= 0.55 ? FontWeight.w600 : FontWeight.w400,
          color: fgColor,
        ),
      ),
    );
  }
}

class _DashedCapsuleTabPainter extends CustomPainter {
  const _DashedCapsuleTabPainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (color.a <= 0.01 || size.isEmpty) return;
    final rect = Rect.fromLTWH(0.6, 0.6, size.width - 1.2, size.height - 1.2);
    final double r = math.min(radius, size.height * 0.5);
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(r)));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.95;

    const double dash = 3.8;
    const double gap = 2.8;
    for (final metric in path.computeMetrics()) {
      double dist = 0.0;
      while (dist < metric.length) {
        final next = math.min(dist + dash, metric.length);
        canvas.drawPath(metric.extractPath(dist, next), paint);
        dist += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedCapsuleTabPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}
