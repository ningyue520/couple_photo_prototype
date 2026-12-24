import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_window_spec.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/spring_pressable.dart';

/// V7.2 Apple / Muji 极净首页刊头（含情侣纪念日入口、搜索、主题调色板与画册计数）。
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
    this.onVaultSecretTrigger,
    this.onTitleLongPress,
    this.onHeaderTap,
    this.compactLandscape,
    this.isCouplePaired = false,
    this.couplePresenceSlot,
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
  final VoidCallback? onVaultSecretTrigger;
  final VoidCallback? onTitleLongPress;

  /// 轻点顶栏标题时触发（平滑回顶）。
  final VoidCallback? onHeaderTap;

  /// 平板横屏 `48dp` 轻顶栏模式（默认自动跟随 `AppWindowSpec.useLeftNavRail`）。
  final bool? compactLandscape;

  /// 是否已配对双人空间（单人态展示极简画册图标，双人态点亮爱心徽标）。
  final bool isCouplePaired;

  /// 平板横屏轻顶栏右侧可选的双人灵动在线胶囊槽位（视觉胶囊 <= 32dp，透明热区 36~40dp，绝不撑高 40dp 顶栏）。
  final Widget? couplePresenceSlot;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final bool isCompactLandscape =
        compactLandscape ?? windowSpec.useLeftNavRail;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);
    final double toolRadius = pack.dockRadius;
    final double actionRadius = pack.controlPillRadius;
    final Color shadowInk = pack.opticalShadowInk;

    if (isCompactLandscape) {
      return _buildCompactLandscapeBar(
        context: context,
        windowSpec: windowSpec,
        switchDuration: switchDuration,
        actionRadius: actionRadius,
      );
    }

    final List<BoxShadow> toolShadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : <BoxShadow>[
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (theme.isLight ? 0.055 : 0.22) * pack.shadowStrength,
              ),
              blurRadius: 12,
              offset: const Offset(0, 3),
            ),
          ];

    final double hPad = windowSpec.isTabletDevice
        ? windowSpec.horizontalPadding
        : 20.0;

    final Widget headerContent = Padding(
      padding: EdgeInsets.fromLTRB(
        hPad,
        windowSpec.isCompactHeight ? 4 : 10,
        hPad,
        windowSpec.isCompactHeight ? 2 : 6,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                child: Semantics(
                  header: true,
                  button: onHeaderTap != null,
                  label: '与你同框，轻点返回顶部',
                  child: GestureDetector(
                    key: const Key('home_vault_secret_title'),
                    behavior: HitTestBehavior.opaque,
                    onTap: onHeaderTap == null
                        ? null
                        : () {
                            V3HapticsBridge.trigger('light_tap');
                            onHeaderTap!();
                          },
                    onLongPress:
                        (onVaultSecretTrigger ?? onTitleLongPress) == null
                        ? null
                        : () {
                            V3HapticsBridge.trigger('glass_switch');
                            (onVaultSecretTrigger ?? onTitleLongPress)!();
                          },
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '与你同框',
                          maxLines: 1,
                          style: ThemeTypography.titleStyle(
                            fontSize: 27,
                            letterSpacing: pack.titleLetterSpacing,
                            fontWeight: FontWeight.w600,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              AnimatedContainer(
                duration: switchDuration,
                curve: pack.switchCurve,
                padding: const EdgeInsets.symmetric(
                  horizontal: 2,
                  vertical: 1,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(toolRadius),
                  color: theme.glassFillElevated,
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: pack.cardBorderWidth,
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
                      width: 0.65,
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
                        width: 0.65,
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
          const SizedBox(height: 1),
          SpringPressable(
            key: const Key('home_header_couple_subtitle_btn'),
            onTap: onCoupleProfileTap,
            borderRadius: actionRadius,
            rippleColor: theme.accent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Align(
                alignment: Alignment.centerLeft,
                widthFactor: 1.0,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 4.0,
                    horizontal: 2.0,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        isCouplePaired
                            ? Icons.favorite_rounded
                            : Icons.auto_stories_outlined,
                        size: 13.0,
                        color: theme.accent,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          togetherDays != null
                              ? '$coupleLabel · 相伴 $togetherDays 天'
                              : coupleLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            fontSize: 13.0,
                            color: theme.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return SafeArea(
      bottom: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (windowSpec.isTabletDevice &&
              windowSpec.contentMaxWidth.isFinite)
            Center(
              child: ConstrainedBox(
                key: const Key('home_header_tablet_bounds'),
                constraints: BoxConstraints(
                  maxWidth: windowSpec.contentMaxWidth,
                ),
                child: headerContent,
              ),
            )
          else
            headerContent,
        ],
      ),
    );
  }

  static bool _isGenericCoupleLabel(String raw) {
    final String normalized = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isEmpty) return true;
    const Set<String> genericLabels = <String>{
      '我 & 我',
      '我 & Ta',
      '我 & TA',
      '我 & ta',
      '我 & 你',
      '我＆我',
      '我＆Ta',
      '我＆TA',
      '我＆你',
      '我 · 我',
      '我 · Ta',
      '我 · TA',
      '我 · 你',
      '我的画册',
      '我的时光集',
      '纪念档案',
      '我',
    };
    return genericLabels.contains(normalized);
  }

  /// 平板横屏 `48dp` 极净单行轻顶栏（品牌印章与快捷工具已归位左侧悬浮导航轨）。
  Widget _buildCompactLandscapeBar({
    required BuildContext context,
    required AppWindowSpec windowSpec,
    required Duration switchDuration,
    required double actionRadius,
  }) {
    final pack = theme.pack;
    final double hPad = windowSpec.horizontalPadding;
    final bool hasPresenceSlot = couplePresenceSlot != null;
    // 已配对且顶栏右侧已呈现双人在线胶囊时：
    // - 若情侣名为默认泛称（如「我 & 我 / 我 & Ta / 我 & 你 / 我的画册」），精简为「相伴 N 天 / 纪念档案」消除重复；
    // - 若用户已自定义双人昵称（如「林晚 & 陈屿」），完整保留展示，不抹掉个性化落款。
    final bool compactGenericChip =
        isCouplePaired && hasPresenceSlot && _isGenericCoupleLabel(coupleLabel);
    final String profileChipText = compactGenericChip
        ? (togetherDays != null ? '相伴 $togetherDays 天' : '纪念档案')
        : (togetherDays != null
              ? '$coupleLabel · 相伴 $togetherDays 天'
              : coupleLabel);

    return SafeArea(
      bottom: false,
      left: false,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.2,
        child: Padding(
          key: const Key('home_compact_landscape_header'),
          padding: EdgeInsets.fromLTRB(hPad, 8.0, hPad, 0.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Flexible(
                  flex: 5,
                  fit: FlexFit.loose,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      Semantics(
                        header: true,
                        button: onHeaderTap != null,
                        excludeSemantics: true,
                        label: '与你同框，轻点返回顶部',
                        onTap: onHeaderTap,
                        onLongPress: onVaultSecretTrigger ?? onTitleLongPress,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: onHeaderTap == null
                              ? null
                              : () {
                                  V3HapticsBridge.trigger('light_tap');
                                  onHeaderTap!();
                                },
                          onLongPress:
                              (onVaultSecretTrigger ?? onTitleLongPress) == null
                              ? null
                              : () {
                                  V3HapticsBridge.trigger('glass_switch');
                                  (onVaultSecretTrigger ?? onTitleLongPress)!();
                                },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6.0),
                            child: Text(
                              '与你同框',
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.titleStyle(
                                fontSize: 19.5,
                                letterSpacing: pack.titleLetterSpacing,
                                fontWeight: FontWeight.w600,
                                color: theme.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Flexible(
                        flex: 4,
                        fit: FlexFit.loose,
                        child: Semantics(
                          button: true,
                          excludeSemantics: true,
                          label: togetherDays != null
                              ? '$coupleLabel，相伴 $togetherDays 天，点按编辑纪念档案'
                              : '$coupleLabel，点按编辑纪念档案',
                          onTap: onCoupleProfileTap,
                          child: SpringPressable(
                            key: const Key('home_header_couple_subtitle_btn'),
                            onTap: onCoupleProfileTap,
                            borderRadius: actionRadius,
                            rippleColor: theme.accent,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44.0),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                widthFactor: 1.0,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 4.0,
                                    horizontal: 4.0,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Icon(
                                        isCouplePaired
                                            ? Icons.favorite_rounded
                                            : Icons.auto_stories_outlined,
                                        size: 12.0,
                                        color: theme.accent,
                                      ),
                                      const SizedBox(width: 5),
                                      Flexible(
                                        child: Text(
                                          profileChipText,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.metaStyle(
                                            fontSize: 12.2,
                                            color: theme.textSecondary,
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
                      ),
                    ],
                  ),
                ),
                if (couplePresenceSlot != null) ...<Widget>[
                  const SizedBox(width: 12),
                  Flexible(
                    flex: 3,
                    fit: FlexFit.loose,
                    child: ConstrainedBox(
                      key: const Key('home_header_couple_presence_right_slot'),
                      constraints: const BoxConstraints(
                        minHeight: 36.0,
                        maxHeight: 40.0,
                      ),
                      child: Align(
                        alignment: Alignment.centerRight,
                        widthFactor: 1.0,
                        child: couplePresenceSlot!,
                      ),
                    ),
                  ),
                ],
              ],
            ),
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
      excludeSemantics: true,
      label: semanticLabel,
      onTap: onTap,
      child: SpringPressable(
        key: buttonKey,
        onTap: onTap,
        borderRadius: actionRadius,
        rippleColor: theme.accent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Icon(
              icon,
              size: 17.5,
              color: accentTint ? theme.accent : theme.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

/// V7.2 Apple / Muji 极净分类联动导航条：
/// - 统一为温润深暖炭加粗 + 极简柔和流淌短底线（0-relayout 恒宽，全栏高热区，零虚线/括弧/硬框）；
/// - 分类栏末尾升级为精致轻胶囊「管理」（带 `Key('category_manage_btn')` 与语义标签）。
class HomeCategoryTabBar extends StatefulWidget {
  const HomeCategoryTabBar({
    super.key,
    required this.tabs,
    required this.categoryPageValue,
    this.selectedCategory,
    this.selectedCategoryListenable,
    this.categoryTabKeys,
    required this.theme,
    required this.onSelectCategory,
    required this.onLongPressCategory,
    required this.onAddCategoryTap,
  });

  final List<String> tabs;
  final ValueListenable<double> categoryPageValue;
  final String? selectedCategory;
  final ValueListenable<String>? selectedCategoryListenable;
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
  String? _lastScrolledCategory;

  Map<String, GlobalKey> get _effectiveKeys =>
      widget.categoryTabKeys ?? _ownedTabKeys;

  @override
  void initState() {
    super.initState();
    _lastScrolledCategory =
        widget.selectedCategoryListenable?.value ?? widget.selectedCategory;
    widget.selectedCategoryListenable?.addListener(_onSelectedCategoryChanged);
  }

  @override
  void didUpdateWidget(covariant HomeCategoryTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedCategoryListenable !=
        widget.selectedCategoryListenable) {
      oldWidget.selectedCategoryListenable?.removeListener(
        _onSelectedCategoryChanged,
      );
      widget.selectedCategoryListenable?.addListener(
        _onSelectedCategoryChanged,
      );
    }
    final nextCat =
        widget.selectedCategoryListenable?.value ?? widget.selectedCategory;
    if (nextCat != null && nextCat != oldWidget.selectedCategory &&
        nextCat != _lastScrolledCategory) {
      _lastScrolledCategory = nextCat;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _scrollCategoryIntoView(nextCat);
        }
      });
    }
  }

  @override
  void dispose() {
    widget.selectedCategoryListenable?.removeListener(
      _onSelectedCategoryChanged,
    );
    super.dispose();
  }

  void _onSelectedCategoryChanged() {
    final nextCat = widget.selectedCategoryListenable?.value;
    if (!mounted || nextCat == null || nextCat == _lastScrolledCategory) return;
    _lastScrolledCategory = nextCat;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _scrollCategoryIntoView(nextCat);
      }
    });
  }

  void _scrollCategoryIntoView(String category) {
    final ctx = _effectiveKeys[category]?.currentContext;
    if (ctx == null) return;
    final duration = AppMotion.reduceMotionOf(ctx)
        ? Duration.zero
        : const Duration(milliseconds: 280);
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.45,
      duration: duration,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final keys = _effectiveKeys;
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final double textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.5);
    final double barHeight = 44.0 + (textScale - 1.0) * 16.0;
    final double manageRadius = widget.theme.controlPillRadius;
    final double hPad = windowSpec.isTabletDevice
        ? windowSpec.horizontalPadding
        : 20.0;
    final EdgeInsets mediaPad = MediaQuery.paddingOf(context);
    final double safeLeft = windowSpec.useLeftNavRail ? 0.0 : mediaPad.left;
    final double safeRight = mediaPad.right;

    final Widget tabList = SizedBox(
      height: barHeight,
      child: ListView(
        key: const PageStorageKey<String>('home_category_tab_bar_scroll'),
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.only(
          left: hPad + safeLeft,
          right: hPad + safeRight,
        ),
        children: <Widget>[
          for (int i = 0; i < widget.tabs.length; i++)
            _CategoryTabItem(
              category: widget.tabs[i],
              tabKey: keys.putIfAbsent(widget.tabs[i], GlobalKey.new),
              index: i,
              categoryPageValue: widget.categoryPageValue,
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
          Semantics(
            button: true,
            excludeSemantics: true,
            label: '管理分类',
            onTap: widget.onAddCategoryTap,
            child: SpringPressable(
              key: const Key('category_manage_btn'),
              onTap: widget.onAddCategoryTap,
              borderRadius: manageRadius,
              rippleColor: widget.theme.accent,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                child: SizedBox(
                  height: barHeight,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.tune_rounded,
                          size: 13.5,
                          color: widget.theme.textSecondary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '管理',
                          style: ThemeTypography.metaStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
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
      ),
    );

    if (windowSpec.isTabletDevice &&
        !windowSpec.useLeftNavRail &&
        windowSpec.contentMaxWidth.isFinite) {
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: windowSpec.contentMaxWidth),
          child: tabList,
        ),
      );
    }
    return tabList;
  }
}

class _CategoryTabItem extends StatefulWidget {
  const _CategoryTabItem({
    required this.category,
    required this.tabKey,
    required this.index,
    required this.categoryPageValue,
    required this.barHeight,
    required this.theme,
    required this.editable,
    required this.onSelect,
    required this.onLongPress,
  });

  final String category;
  final GlobalKey tabKey;
  final int index;
  final ValueListenable<double> categoryPageValue;
  final double barHeight;
  final AdaptivePhotoTheme theme;
  final bool editable;
  final VoidCallback onSelect;
  final VoidCallback? onLongPress;

  @override
  State<_CategoryTabItem> createState() => _CategoryTabItemState();
}

class _CategoryTabItemState extends State<_CategoryTabItem> {
  double _proximity = 0.0;
  double _indicatorOffsetX = 0.0;

  ({double proximity, double offsetX}) _compute() {
    final double delta = widget.index - widget.categoryPageValue.value;
    return (
      proximity: (1.0 - delta.abs()).clamp(0.0, 1.0),
      offsetX: -delta.clamp(-1.0, 1.0) * 6.0,
    );
  }

  @override
  void initState() {
    super.initState();
    final initial = _compute();
    _proximity = initial.proximity;
    _indicatorOffsetX = initial.offsetX;
    widget.categoryPageValue.addListener(_onPageValueChanged);
  }

  @override
  void didUpdateWidget(covariant _CategoryTabItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.categoryPageValue != widget.categoryPageValue) {
      oldWidget.categoryPageValue.removeListener(_onPageValueChanged);
      widget.categoryPageValue.addListener(_onPageValueChanged);
    }
    final next = _compute();
    _proximity = next.proximity;
    _indicatorOffsetX = next.offsetX;
  }

  @override
  void dispose() {
    widget.categoryPageValue.removeListener(_onPageValueChanged);
    super.dispose();
  }

  void _onPageValueChanged() {
    if (!mounted) return;
    final next = _compute();
    // 远端未进入插值区间的分类 Tab 在拖动期间严格零 rebuild。
    if (next.proximity == _proximity && next.offsetX == _indicatorOffsetX) {
      return;
    }
    if (next.proximity > 0 && next.proximity < 1 &&
        (next.proximity - _proximity).abs() < 0.004 &&
        (next.offsetX - _indicatorOffsetX).abs() < 0.004) {
      return;
    }
    setState(() {
      _proximity = next.proximity;
      _indicatorOffsetX = next.offsetX;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final double proximity = _proximity;
    final Color labelColor = Color.lerp(
      theme.textSecondary,
      theme.textPrimary,
      proximity,
    )!;
    final double curveVal = Curves.easeOutCubic.transform(proximity);

    return Padding(
      key: widget.tabKey,
      padding: const EdgeInsets.only(right: 16.0),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: widget.editable ? widget.onLongPress : null,
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          widget.onSelect();
        },
        child: SizedBox(
          height: widget.barHeight,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 140),
                    child: Text(
                      widget.category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        fontSize: 14.0,
                        height: 1.25,
                        fontWeight: FontWeight.w500,
                        color: labelColor,
                      ),
                    ),
                  ),
                  const SizedBox(height: 3.5),
                  Transform.translate(
                    offset: Offset(_indicatorOffsetX, 0),
                    child: SizedBox(
                      width: 20.0,
                      height: 2.4,
                      child: Transform.scale(
                        scaleX: curveVal,
                        alignment: Alignment.center,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99),
                            color: theme.controlActiveBg.withValues(
                              alpha: proximity,
                            ),
                          ),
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
    );
  }
}
