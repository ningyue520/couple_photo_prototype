import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/glass_toast.dart';
import '../../widgets/optical_surface_card.dart';
import '../../widgets/spring_pressable.dart';
import 'home_types.dart';

/// V9.0-M1 极净 Apple / Muji 底部悬浮主导航 Dock（物理弹簧滑行指示胶囊）：
/// - 100% 保持原极净纯白/暖炭浮胶囊 + `0.6px` 透光发丝描边 + 双层弥散投影外观；
/// - 选中深色胶囊由临界阻尼 `SpringSimulation` 驱动纯 GPU 平移滑翔（零 Layout 抖动、零字重跳宽）；
/// - 3 个 Tab 图标与文字色随滑块实时位置连续 `Color.lerp`，丝滑消除生硬跳色。
class HomeFloatingDock extends StatefulWidget {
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
  State<HomeFloatingDock> createState() => _HomeFloatingDockState();
}

class _HomeFloatingDockState extends State<HomeFloatingDock>
    with SingleTickerProviderStateMixin {
  static const List<_DockTabSpec> _tabs = <_DockTabSpec>[
    _DockTabSpec(
      tab: HomeTab.albums,
      widgetKey: Key('dock_tab_albums'),
      icon: Icons.photo_album_outlined,
      activeIcon: Icons.photo_album_rounded,
      label: '相册',
    ),
    _DockTabSpec(
      tab: HomeTab.timeline,
      widgetKey: Key('dock_tab_timeline'),
      icon: Icons.grid_view_outlined,
      activeIcon: Icons.grid_view_rounded,
      label: '照片',
    ),
    _DockTabSpec(
      tab: HomeTab.moments,
      widgetKey: Key('dock_tab_moments'),
      icon: Icons.auto_awesome_outlined,
      activeIcon: Icons.auto_awesome_rounded,
      label: '拾光',
    ),
  ];

  // 高阻尼跟手物理弹簧：干脆、连贯、极轻微自然回弹（<0.8% 过冲，不晃眼）。
  static const SpringDescription _pillSpring = SpringDescription(
    mass: 1.0,
    stiffness: 380.0,
    damping: 31.0,
  );

  late final AnimationController _pillCtrl;

  static int _indexForTab(HomeTab tab) => switch (tab) {
    HomeTab.albums => 0,
    HomeTab.timeline => 1,
    HomeTab.moments => 2,
  };

  @override
  void initState() {
    super.initState();
    _pillCtrl = AnimationController.unbounded(
      vsync: this,
      value: _indexForTab(widget.activeTab).toDouble(),
    );
  }

  @override
  void didUpdateWidget(covariant HomeFloatingDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeTab != widget.activeTab) {
      final double target = _indexForTab(widget.activeTab).toDouble();
      final bool reduceMotion = AppMotion.reduceMotionOf(context);
      if (reduceMotion) {
        _pillCtrl.stop();
        _pillCtrl.value = target;
      } else {
        final double current = _pillCtrl.value;
        final double velocity = _pillCtrl.velocity.clamp(-6.0, 6.0);
        final sim = SpringSimulation(_pillSpring, current, target, velocity);
        _pillCtrl.animateWith(sim);
      }
    }
  }

  @override
  void dispose() {
    _pillCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final pack = theme.pack;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Duration switchDuration = pack.effectiveSwitchDuration(context);
    final Duration scrollFadeDuration = reduceMotion
        ? AppMotion.reducedMotionFade
        : const Duration(milliseconds: 220);
    final Duration scrollScaleDuration = reduceMotion
        ? AppMotion.reducedMotionFade
        : const Duration(milliseconds: 240);

    final double screenWidth = MediaQuery.sizeOf(context).width;
    final bool isNarrow = screenWidth <= 345.0;
    final double outerRadius = pack.dockRadius;
    final double innerRadius = (outerRadius - 6.0).clamp(16.0, 24.0);
    final double plusRadius = (outerRadius - 9.0).clamp(14.0, 20.0);
    final List<BoxShadow> dockShadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : theme.opticalCardShadows(compact: true);

    final double tabGap = isNarrow ? 2.0 : 3.0;
    final double plusSize = isNarrow ? 36.0 : 38.0;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Center(
        child: AnimatedOpacity(
          duration: scrollFadeDuration,
          opacity: widget.dimmed ? 0.34 : 1.0,
          child: AnimatedScale(
            duration: scrollScaleDuration,
            curve: Curves.easeOutCubic,
            scale: widget.dimmed ? 0.93 : 1.0,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: OpticalRimOverlay(
                theme: theme,
                borderRadius: outerRadius,
                inset: pack.cardBorderWidth,
                child: DecoratedBox(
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
                  padding: EdgeInsets.symmetric(
                    horizontal: isNarrow ? 4.5 : 6.0,
                    vertical: isNarrow ? 4.5 : 5.0,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (isNarrow)
                        ..._buildNarrowTabs(
                          theme: theme,
                          innerRadius: innerRadius,
                          tabGap: tabGap,
                          switchDuration: switchDuration,
                        )
                      else
                        _buildSlidingTabTrack(
                          theme: theme,
                          innerRadius: innerRadius,
                          tabGap: tabGap,
                        ),
                      Container(
                        width: 0.7,
                        height: 20,
                        margin: EdgeInsets.symmetric(
                          horizontal: isNarrow ? 4.5 : 6.0,
                        ),
                        color: theme.dividerColor,
                      ),
                      Semantics(
                        button: true,
                        label: '新建或导入',
                        child: SpringPressable(
                          key: const Key('dock_plus_btn'),
                          onTap: widget.onPlusPressed,
                          borderRadius: plusRadius,
                          rippleColor: theme.accent,
                          child: Container(
                            width: plusSize,
                            height: plusSize,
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
      ),
      ),
    );
  }

  /// 标准屏（> 345dp）等宽滑轨 + 临界阻尼弹簧滑行深色胶囊（纯 GPU 平移，零 Layout 重算与字宽抖动）。
  Widget _buildSlidingTabTrack({
    required AdaptivePhotoTheme theme,
    required double innerRadius,
    required double tabGap,
  }) {
    const double slotWidth = 76.0;
    const double slotHeight = 36.0;
    final double stride = slotWidth + tabGap;
    final double trackWidth = slotWidth * _tabs.length + tabGap * (_tabs.length - 1);

    return SizedBox(
      width: trackWidth,
      height: slotHeight,
      child: AnimatedBuilder(
        animation: _pillCtrl,
        builder: (context, _) {
          final double pos = _pillCtrl.value.clamp(-0.08, (_tabs.length - 1) + 0.08);
          final double speed = _pillCtrl.velocity.abs();
          // 滑行中段极微弱弹性伸展（最高 +4%），保持纯色克制同时手感丝滑连贯。
          final double stretch = (1.0 + math.min(0.042, speed * 0.0055));
          final double dx = pos * stride;

          return Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              Positioned(
                left: 0,
                top: 0,
                width: slotWidth,
                height: slotHeight,
                child: IgnorePointer(
                  child: Transform.translate(
                    offset: Offset(dx, 0),
                    child: Transform.scale(
                      scaleX: stretch,
                      scaleY: 1.0 - (stretch - 1.0) * 0.35,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(innerRadius),
                          color: theme.controlActiveBg,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  for (int i = 0; i < _tabs.length; i++) ...<Widget>[
                    if (i > 0) SizedBox(width: tabGap),
                    _SlidingDockTabSlot(
                      key: _tabs[i].widgetKey,
                      spec: _tabs[i],
                      width: slotWidth,
                      height: slotHeight,
                      pillRadius: innerRadius,
                      selected: widget.activeTab == _tabs[i].tab,
                      highlightProgress:
                          (1.0 - (pos - i).abs()).clamp(0.0, 1.0),
                      theme: theme,
                      onTap: () => widget.onSelectTab(_tabs[i].tab),
                    ),
                  ],
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  /// 极窄屏（<= 345dp）收紧防溢出排布，同时保证图标与文字色丝滑插值无硬跳。
  List<Widget> _buildNarrowTabs({
    required AdaptivePhotoTheme theme,
    required double innerRadius,
    required double tabGap,
    required Duration switchDuration,
  }) {
    final items = <Widget>[];
    for (int i = 0; i < _tabs.length; i++) {
      if (i > 0) items.add(SizedBox(width: tabGap));
      final spec = _tabs[i];
      items.add(
        _NarrowDockTabButton(
          key: spec.widgetKey,
          spec: spec,
          active: widget.activeTab == spec.tab,
          theme: theme,
          pillRadius: innerRadius,
          switchDuration: switchDuration,
          onTap: () => widget.onSelectTab(spec.tab),
        ),
      );
    }
    return items;
  }
}

class _DockTabSpec {
  const _DockTabSpec({
    required this.tab,
    required this.widgetKey,
    required this.icon,
    required this.activeIcon,
    required this.label,
  });

  final HomeTab tab;
  final Key widgetKey;
  final IconData icon;
  final IconData activeIcon;
  final String label;
}

class _SlidingDockTabSlot extends StatelessWidget {
  const _SlidingDockTabSlot({
    super.key,
    required this.spec,
    required this.width,
    required this.height,
    required this.pillRadius,
    required this.selected,
    required this.highlightProgress,
    required this.theme,
    required this.onTap,
  });

  final _DockTabSpec spec;
  final double width;
  final double height;
  final double pillRadius;
  final bool selected;
  final double highlightProgress;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color iconColor = Color.lerp(
      theme.textSecondary,
      theme.controlActiveFg,
      highlightProgress,
    )!;
    final Color textColor = Color.lerp(
      theme.textPrimary,
      theme.controlActiveFg,
      highlightProgress,
    )!;

    return Semantics(
      button: true,
      selected: selected,
      label: spec.label,
      excludeSemantics: true,
      child: SpringPressable(
        onTap: () {
          if (!selected) {
            V3HapticsBridge.trigger('light_tap');
            onTap();
          }
        },
        borderRadius: pillRadius,
        rippleColor: theme.accent,
        child: SizedBox(
          width: width,
          height: height,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(
                  highlightProgress >= 0.5 ? spec.activeIcon : spec.icon,
                  size: 17,
                  color: iconColor,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      spec.label,
                      maxLines: 1,
                      softWrap: false,
                      style: ThemeTypography.metaStyle(
                        fontSize: 13.0,
                        // 固定稳定字重彻底消除切换时的 1~2px 字符宽跳动
                        fontWeight: FontWeight.w500,
                        color: textColor,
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

class _NarrowDockTabButton extends StatelessWidget {
  const _NarrowDockTabButton({
    super.key,
    required this.spec,
    required this.active,
    required this.theme,
    required this.pillRadius,
    required this.switchDuration,
    required this.onTap,
  });

  final _DockTabSpec spec;
  final bool active;
  final AdaptivePhotoTheme theme;
  final double pillRadius;
  final Duration switchDuration;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final double hPad = active ? 11.0 : 10.0;
    return Semantics(
      button: true,
      selected: active,
      label: spec.label,
      excludeSemantics: true,
      child: SpringPressable(
        onTap: () {
          if (!active) {
            V3HapticsBridge.trigger('light_tap');
            onTap();
          }
        },
        borderRadius: pillRadius,
        rippleColor: theme.accent,
        child: TweenAnimationBuilder<double>(
          duration: switchDuration,
          curve: AppMotion.swapCurve,
          tween: Tween<double>(end: active ? 1.0 : 0.0),
          builder: (context, t, _) {
            final Color bg = Color.lerp(
              Colors.transparent,
              theme.controlActiveBg,
              t,
            )!;
            final Color iconColor = Color.lerp(
              theme.textSecondary,
              theme.controlActiveFg,
              t,
            )!;
            final Color textColor = Color.lerp(
              theme.textPrimary,
              theme.controlActiveFg,
              t,
            )!;
            return Container(
              padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(pillRadius),
                color: bg,
              ),
              child: AnimatedSize(
                duration: switchDuration,
                curve: AppMotion.swapCurve,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      t >= 0.5 ? spec.activeIcon : spec.icon,
                      size: 17,
                      color: iconColor,
                    ),
                    if (active) ...<Widget>[
                      const SizedBox(width: 4),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            spec.label,
                            maxLines: 1,
                            softWrap: false,
                            style: ThemeTypography.metaStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: textColor,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 时间流多选状态下的底部批量操作栏（方案二清爽 3 键：移入相册 / 删除 / 更多 ⋯）。
class HomeTimelineSelectionBar extends StatelessWidget {
  const HomeTimelineSelectionBar({
    super.key,
    required this.theme,
    required this.selectedCount,
    this.onCollagePressed,
    this.onBatchEditPressed,
    this.onComparePressed,
    this.onMoveToVaultPressed,
    required this.onMovePressed,
    required this.onDeletePressed,
  });

  final AdaptivePhotoTheme theme;
  final int selectedCount;
  final VoidCallback? onCollagePressed;
  final VoidCallback? onBatchEditPressed;
  final VoidCallback? onComparePressed;
  final VoidCallback? onMoveToVaultPressed;
  final VoidCallback onMovePressed;
  final VoidCallback onDeletePressed;

  bool get _canCollage =>
      onCollagePressed != null && selectedCount >= 2 && selectedCount <= 6;

  bool get _hasMoreMenu =>
      onComparePressed != null ||
      onBatchEditPressed != null ||
      onMoveToVaultPressed != null;

  Future<void> _openMoreMenu(BuildContext context) async {
    V3HapticsBridge.trigger('light_tap');
    final bool canCompare = selectedCount == 2 && onComparePressed != null;
    final bool hasSelection = selectedCount > 0;

    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final maxSheetHeight =
            (MediaQuery.sizeOf(sheetCtx).height * 0.85).clamp(220.0, 440.0);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxSheetHeight),
              child: Container(
                key: const Key('timeline_selection_more_sheet'),
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: theme.paperFrameBg,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: theme.subtleShadowColor,
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        if (onComparePressed != null) ...<Widget>[
                          ListTile(
                            key: const Key('timeline_compare_btn'),
                            leading: Icon(
                              Icons.compare_rounded,
                              color: canCompare
                                  ? theme.accent
                                  : theme.textSecondary.withValues(alpha: 0.48),
                            ),
                            title: Text(
                              '双图对比',
                              style: TextStyle(
                                color: canCompare
                                    ? theme.textPrimary
                                    : theme.textSecondary
                                        .withValues(alpha: 0.55),
                                fontWeight: canCompare
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                            subtitle: Text(
                              canCompare
                                  ? '同步 5× 放大对比所选 2 张照片'
                                  : '请正好选中 2 张照片以开启对比',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.textSecondary,
                              ),
                            ),
                            onTap: () => Navigator.of(sheetCtx).pop(
                              canCompare ? 'compare' : 'compare_disabled',
                            ),
                          ),
                          if (onBatchEditPressed != null ||
                              onMoveToVaultPressed != null)
                            Divider(height: 1, color: theme.dividerColor),
                        ],
                        if (onBatchEditPressed != null) ...<Widget>[
                          ListTile(
                            key: const Key('timeline_batch_edit_tile'),
                            leading: Icon(
                              Icons.edit_note_rounded,
                              color: hasSelection
                                  ? theme.accent
                                  : theme.textSecondary.withValues(alpha: 0.48),
                            ),
                            title: Text(
                              '批量整理',
                              style: TextStyle(
                                color: hasSelection
                                    ? theme.textPrimary
                                    : theme.textSecondary
                                        .withValues(alpha: 0.55),
                              ),
                            ),
                            subtitle: Text(
                              hasSelection
                                  ? '统一修改所选 $selectedCount 张照片的地点与日期'
                                  : '请先选中至少 1 张照片',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.textSecondary,
                              ),
                            ),
                            onTap: () => Navigator.of(sheetCtx).pop(
                              hasSelection ? 'batch_edit' : 'none_selected',
                            ),
                          ),
                          if (onMoveToVaultPressed != null)
                            Divider(height: 1, color: theme.dividerColor),
                        ],
                        if (onMoveToVaultPressed != null)
                          ListTile(
                            key: const Key('timeline_vault_btn'),
                            leading: Icon(
                              Icons.lock_outline_rounded,
                              color: hasSelection
                                  ? theme.accent
                                  : theme.textSecondary.withValues(alpha: 0.48),
                            ),
                            title: Text(
                              '移入隐私暗室',
                              style: TextStyle(
                                color: hasSelection
                                    ? theme.textPrimary
                                    : theme.textSecondary
                                        .withValues(alpha: 0.55),
                              ),
                            ),
                            subtitle: Text(
                              hasSelection
                                  ? '硬件级加密迁移所选 $selectedCount 张照片'
                                  : '请先选中至少 1 张照片',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.textSecondary,
                              ),
                            ),
                            onTap: () => Navigator.of(sheetCtx).pop(
                              hasSelection ? 'vault' : 'none_selected',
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

    if (!context.mounted || action == null) return;
    if (action == 'compare') {
      onComparePressed?.call();
    } else if (action == 'compare_disabled') {
      GlassToast.show(
        context,
        '请正好选择 2 张照片以开启双图对比',
        theme: theme,
        icon: Icons.compare_rounded,
      );
    } else if (action == 'none_selected') {
      GlassToast.show(
        context,
        '请先勾选至少 1 张照片',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
    } else if (action == 'batch_edit') {
      onBatchEditPressed?.call();
    } else if (action == 'vault') {
      onMoveToVaultPressed?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);
    final double barRadius = pack.dockRadius;
    final double btnRadius = pack.controlPillRadius;
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final buttonHPad = compact ? 9.5 : 12.0;
    final buttonFontSize = compact ? 11.8 : 12.5;
    final buttonGap = compact ? 5.0 : 7.0;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: AnimatedContainer(
        key: const Key('timeline_selection_bottom_bar'),
        duration: switchDuration,
        curve: pack.switchCurve,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 14,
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
                    color: theme.subtleShadowColor,
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Row(
            children: <Widget>[
              Text(
                '已选 $selectedCount 帧',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  fontSize: compact ? 11.8 : 12.5,
                  fontWeight: FontWeight.w500,
                  color: theme.textPrimary,
                ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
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
                        if (_canCollage) ...<Widget>[
                          Semantics(
                            button: true,
                            label: '拼图',
                            child: Tooltip(
                              message: '高定出片拼图',
                              child: SpringPressable(
                                key: const Key('timeline_selection_collage_btn'),
                                onTap: onCollagePressed!,
                                borderRadius: btnRadius,
                                rippleColor: theme.accent,
                                child: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: compact ? 8.5 : 10.5,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius:
                                        BorderRadius.circular(btnRadius),
                                    color: theme.accent.withValues(
                                      alpha: theme.isLight ? 0.14 : 0.24,
                                    ),
                                    border: Border.all(
                                      color: theme.accent.withValues(alpha: 0.4),
                                      width: pack.cardBorderWidth,
                                    ),
                                  ),
                                  child: Text(
                                    '拼图',
                                    style: TextStyle(
                                      fontSize: buttonFontSize,
                                      fontWeight: FontWeight.w600,
                                      color: theme.accent,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          SizedBox(width: buttonGap),
                        ],
                        Semantics(
                          button: true,
                          label: '移入相册',
                          child: Tooltip(
                            message: '移入相册',
                            child: SpringPressable(
                              key: const Key('timeline_selection_move_btn'),
                              onTap: selectedCount == 0 ? () {} : onMovePressed,
                              borderRadius: btnRadius,
                              rippleColor: theme.accent,
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: buttonHPad,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius:
                                      BorderRadius.circular(btnRadius),
                                  color: selectedCount == 0
                                      ? theme.controlActiveBg
                                          .withValues(alpha: 0.35)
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
                          ),
                        ),
                        SizedBox(width: buttonGap),
                        Semantics(
                          button: true,
                          label: '删除',
                          child: Tooltip(
                            message: '删除所选照片',
                            child: SpringPressable(
                              key: const Key('timeline_selection_delete_btn'),
                              onTap:
                                  selectedCount == 0 ? () {} : onDeletePressed,
                              borderRadius: btnRadius,
                              rippleColor: theme.dangerColor,
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: buttonHPad,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius:
                                      BorderRadius.circular(btnRadius),
                                  color: theme.dangerColor.withValues(
                                    alpha: selectedCount == 0 ? 0.10 : 0.16,
                                  ),
                                ),
                                child: Text(
                                  '删除',
                                  style: TextStyle(
                                    fontSize: buttonFontSize,
                                    fontWeight: FontWeight.w500,
                                    color: selectedCount == 0
                                        ? theme.textSecondary
                                        : theme.dangerColor,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (_hasMoreMenu) ...<Widget>[
                          SizedBox(width: buttonGap),
                          Semantics(
                            button: true,
                            label: '更多操作',
                            child: Tooltip(
                              message: '更多操作',
                              child: SpringPressable(
                                key: const Key('timeline_selection_more_btn'),
                                onTap: () => _openMoreMenu(context),
                                borderRadius: btnRadius,
                                rippleColor: theme.accent,
                                child: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: compact ? 9 : 11,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius:
                                        BorderRadius.circular(btnRadius),
                                    color: theme.cardSurfaceBg,
                                    border: Border.all(
                                      color: theme.cardBorderColor,
                                      width: pack.cardBorderWidth,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Text(
                                        '更多',
                                        style: TextStyle(
                                          fontSize: buttonFontSize,
                                          fontWeight: FontWeight.w500,
                                          color: theme.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(width: 2),
                                      Icon(
                                        Icons.more_horiz_rounded,
                                        size: compact ? 14 : 15,
                                        color: theme.textPrimary,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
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
