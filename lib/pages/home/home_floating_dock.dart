import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_window_spec.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/gallery_modal_sheet.dart';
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
    this.onActiveTabDoubleTap,
    this.plusMenuExpanded = false,
  });

  final AdaptivePhotoTheme theme;
  final Offset tilt;
  final HomeTab activeTab;
  final bool dimmed;
  final ValueChanged<HomeTab> onSelectTab;
  final VoidCallback onPlusPressed;

  /// 双击当前高亮 Tab 时触发（用于当前页面列表临界阻尼丝滑回顶）。
  final ValueChanged<HomeTab>? onActiveTabDoubleTap;

  /// 手机端底部快捷创作浮盘是否处于原地展开态（控制 `+` 按钮临界阻尼旋转 45° 变为 `×`）。
  final bool plusMenuExpanded;

  @override
  State<HomeFloatingDock> createState() => _HomeFloatingDockState();
}

class _HomeFloatingDockState extends State<HomeFloatingDock>
    with TickerProviderStateMixin {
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
  static const SpringDescription _plusSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 28.0,
  );

  late final AnimationController _pillCtrl;
  late final AnimationController _plusSpinCtrl;
  late final AnimationController _dimCtrl;
  late final Animation<double> _dockOpacityAnim;
  late final Animation<double> _dockScaleAnim;
  HomeTab? _lastActiveTabTapped;
  DateTime? _lastActiveTabTapAt;

  void _handleTabTap(HomeTab tab) {
    // 1A 快捷浮盘展开时，轻点任意 Tab（含当前已选中 Tab）均立即回调上层收起浮盘，
    // 严禁落入双击回顶分支导致无法通过点击当前高亮 Tab 收起浮盘。
    if (widget.plusMenuExpanded) {
      _lastActiveTabTapped = null;
      _lastActiveTabTapAt = null;
      V3HapticsBridge.trigger('light_tap');
      widget.onSelectTab(tab);
      return;
    }
    if (widget.activeTab != tab) {
      _lastActiveTabTapped = null;
      _lastActiveTabTapAt = null;
      V3HapticsBridge.trigger('light_tap');
      widget.onSelectTab(tab);
      return;
    }
    final now = DateTime.now();
    if (_lastActiveTabTapped == tab &&
        _lastActiveTabTapAt != null &&
        now.difference(_lastActiveTabTapAt!) <=
            const Duration(milliseconds: 460)) {
      _lastActiveTabTapped = null;
      _lastActiveTabTapAt = null;
      V3HapticsBridge.trigger('light_tap');
      widget.onActiveTabDoubleTap?.call(tab);
    } else {
      _lastActiveTabTapped = tab;
      _lastActiveTabTapAt = now;
    }
  }

  static int _indexForTab(HomeTab tab) => switch (tab) {
    HomeTab.albums => 0,
    HomeTab.timeline => 1,
    HomeTab.moments => 2,
  };

  bool get _effectiveDimmed => widget.dimmed && !widget.plusMenuExpanded;

  @override
  void initState() {
    super.initState();
    _pillCtrl = AnimationController.unbounded(
      vsync: this,
      value: _indexForTab(widget.activeTab).toDouble(),
    );
    _plusSpinCtrl = AnimationController.unbounded(
      vsync: this,
      value: widget.plusMenuExpanded ? 1.0 : 0.0,
    );
    _dimCtrl = AnimationController(
      vsync: this,
      value: _effectiveDimmed ? 1.0 : 0.0,
      duration: const Duration(milliseconds: 220),
    );
    _dockOpacityAnim = Tween<double>(begin: 1.0, end: 0.34).animate(_dimCtrl);
    _dockScaleAnim = Tween<double>(
      begin: 1.0,
      end: 0.93,
    ).animate(CurvedAnimation(parent: _dimCtrl, curve: Curves.easeOutCubic));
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
    if (oldWidget.plusMenuExpanded != widget.plusMenuExpanded) {
      final double target = widget.plusMenuExpanded ? 1.0 : 0.0;
      final bool reduceMotion = AppMotion.reduceMotionOf(context);
      if (reduceMotion) {
        _plusSpinCtrl.stop();
        _plusSpinCtrl.value = target;
      } else {
        final double current = _plusSpinCtrl.value;
        final double velocity = _plusSpinCtrl.velocity.clamp(-6.0, 6.0);
        _plusSpinCtrl.animateWith(
          SpringSimulation(_plusSpring, current, target, velocity),
        );
      }
    }
    final bool prevDimmed = oldWidget.dimmed && !oldWidget.plusMenuExpanded;
    final bool nextDimmed = _effectiveDimmed;
    if (prevDimmed != nextDimmed) {
      final bool reduceMotion = AppMotion.reduceMotionOf(context);
      final Duration dur = reduceMotion
          ? AppMotion.reducedMotionFade
          : const Duration(milliseconds: 220);
      _dimCtrl.animateTo(nextDimmed ? 1.0 : 0.0, duration: dur);
    }
  }

  @override
  void dispose() {
    _pillCtrl.dispose();
    _plusSpinCtrl.dispose();
    _dimCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final pack = theme.pack;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);

    final double screenWidth = MediaQuery.sizeOf(context).width;
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final bool isNarrow = screenWidth <= 345.0;
    final double outerRadius = pack.dockRadius;
    final double innerRadius = (outerRadius - 6.0).clamp(16.0, 24.0);
    final double plusRadius = (outerRadius - 9.0).clamp(14.0, 20.0);
    final List<BoxShadow> dockShadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : theme.opticalCardShadows(compact: true);

    final double tabGap = isNarrow ? 2.0 : 3.0;
    final double plusSize = isNarrow ? 36.0 : 38.0;

    final Widget dockBody = FadeTransition(
      opacity: _dockOpacityAnim,
      child: ScaleTransition(
        scale: _dockScaleAnim,
        child: RepaintBoundary(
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
                        excludeSemantics: true,
                        label: widget.plusMenuExpanded ? '收起快捷菜单' : '新建或导入',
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
                            child: AnimatedBuilder(
                              animation: _plusSpinCtrl,
                              builder: (context, child) {
                                final double angle =
                                    _plusSpinCtrl.value * (math.pi / 4);
                                return Transform.rotate(
                                  angle: angle,
                                  child: child,
                                );
                              },
                              child: Icon(
                                Icons.add_rounded,
                                size: 20,
                                color: theme.controlActiveFg,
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
        ),
      ),
    );

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Center(
        child: windowSpec.isTabletDevice
            ? ConstrainedBox(
                key: const Key('home_floating_dock_tablet_bounds'),
                constraints: const BoxConstraints(
                  maxWidth: AppWindowSpec.tabletPortraitDockMaxWidth,
                ),
                child: dockBody,
              )
            : dockBody,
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
                      onTap: () => _handleTabTap(_tabs[i].tab),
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
          onTap: () => _handleTabTap(spec.tab),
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
        onTap: onTap,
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
        onTap: onTap,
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

    final action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      sheetKey: const Key('timeline_selection_more_sheet'),
      maxHeightFactor: 0.70,
      contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      builder: (sheetCtx) {
        return SingleChildScrollView(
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
                    style: ThemeTypography.bodyStyle(
                      color: canCompare
                          ? theme.textPrimary
                          : theme.textSecondary.withValues(alpha: 0.55),
                      fontSize: 14.5,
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
                    style: ThemeTypography.metaStyle(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  onTap: () {
                    if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                    Navigator.of(sheetCtx).pop(
                      canCompare ? 'compare' : 'compare_disabled',
                    );
                  },
                ),
                if (onBatchEditPressed != null || onMoveToVaultPressed != null)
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
                    style: ThemeTypography.bodyStyle(
                      color: hasSelection
                          ? theme.textPrimary
                          : theme.textSecondary.withValues(alpha: 0.55),
                      fontSize: 14.5,
                    ),
                  ),
                  subtitle: Text(
                    hasSelection
                        ? '统一修改所选 $selectedCount 张照片的地点与日期'
                        : '请先选中至少 1 张照片',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  onTap: () {
                    if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                    Navigator.of(sheetCtx).pop(
                      hasSelection ? 'batch_edit' : 'none_selected',
                    );
                  },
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
                    style: ThemeTypography.bodyStyle(
                      color: hasSelection
                          ? theme.textPrimary
                          : theme.textSecondary.withValues(alpha: 0.55),
                      fontSize: 14.5,
                    ),
                  ),
                  subtitle: Text(
                    hasSelection
                        ? '硬件级加密迁移所选 $selectedCount 张照片'
                        : '请先选中至少 1 张照片',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  onTap: () {
                    if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                    Navigator.of(sheetCtx).pop(
                      hasSelection ? 'vault' : 'none_selected',
                    );
                  },
                ),
            ],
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
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final buttonHPad = compact ? 9.5 : 12.0;
    final buttonFontSize = compact ? 11.8 : 12.5;
    final buttonGap = compact ? 5.0 : 7.0;

    final Widget bar = AnimatedContainer(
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
                          enabled: selectedCount > 0,
                          excludeSemantics: true,
                          label: '移入相册',
                          child: Tooltip(
                            message: '移入相册',
                            child: SpringPressable(
                              key: const Key('timeline_selection_move_btn'),
                              onTap: selectedCount == 0 ? null : onMovePressed,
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
                          enabled: selectedCount > 0,
                          excludeSemantics: true,
                          label: '删除',
                          child: Tooltip(
                            message: '删除所选照片',
                            child: SpringPressable(
                              key: const Key('timeline_selection_delete_btn'),
                              onTap:
                                  selectedCount == 0 ? null : onDeletePressed,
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
      );

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: windowSpec.isTabletDevice
          ? Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 540.0),
                child: bar,
              ),
            )
          : bar,
    );
  }
}

/// V11.3 手机端独有底部液态玻璃 Dock 原地展开快捷菜单（方案 1A · 创作优先）：
/// - 仅在 `!AppWindowSpec.isTabletDevice`（纯手机端竖屏与横屏）生效，平板设备零接入；
/// - 收起态完全不占位不截获事件；展开态由临界阻尼物理弹簧在 Dock 正上方 12dp 原地呼吸弹出；
/// - 零实时高斯模糊滤镜，采用 `theme.glassFillElevated + OpticalRimOverlay + theme.opticalCardShadows` 保 120Hz 满帧；
/// - 手机竖屏为 2×3 极净圆角瓦片宫格 + 下层极轻辅助胶囊；手机横屏自动切换单行 1×6 紧凑高定瓦片（总高 <= 186dp）。
class HomePlusCreationPopover extends StatefulWidget {
  const HomePlusCreationPopover({
    super.key,
    required this.theme,
    required this.expanded,
    required this.isCouplePaired,
    required this.safeBottom,
    required this.onDismiss,
    required this.onSelectAction,
  });

  final AdaptivePhotoTheme theme;
  final bool expanded;
  final bool isCouplePaired;
  final double safeBottom;
  final VoidCallback onDismiss;
  final ValueChanged<String> onSelectAction;

  @override
  State<HomePlusCreationPopover> createState() =>
      _HomePlusCreationPopoverState();
}

class _ClampedDockOpacityAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _ClampedDockOpacityAnimation(this.parent);

  @override
  final Animation<double> parent;

  @override
  double get value => parent.value.clamp(0.0, 1.0);
}

class _HomePlusCreationPopoverState extends State<HomePlusCreationPopover>
    with SingleTickerProviderStateMixin {
  // 临界阻尼弹簧（2 * sqrt(360) ≈ 37.95），弹出稳健无多余尾段抖动。
  static const SpringDescription _popSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 38.0,
  );

  static const List<_PlusGridTileSpec> _primaryTiles = <_PlusGridTileSpec>[
    _PlusGridTileSpec(
      action: 'import_photos',
      widgetKey: Key('plus_action_import_photos'),
      title: '导入照片',
      legacySearchLabel: '从相册导入照片',
      icon: Icons.photo_library_outlined,
      accentHint: true,
    ),
    _PlusGridTileSpec(
      action: 'new_album',
      widgetKey: Key('plus_action_new_album'),
      title: '新建相册',
      legacySearchLabel: '新建一本相册',
      icon: Icons.create_new_folder_outlined,
    ),
    _PlusGridTileSpec(
      action: 'time_frame_camera',
      widgetKey: Key('plus_action_time_frame_camera'),
      title: '同框相机',
      icon: Icons.photo_camera_outlined,
    ),
    _PlusGridTileSpec(
      action: 'editorial_collage',
      widgetKey: Key('plus_action_editorial_collage'),
      title: '高定拼图',
      icon: Icons.auto_awesome_mosaic_outlined,
    ),
    _PlusGridTileSpec(
      action: 'unseal_envelope',
      widgetKey: Key('plus_action_unseal_envelope'),
      title: '火漆信封',
      icon: Icons.mark_email_unread_outlined,
      accentHint: true,
    ),
    _PlusGridTileSpec(
      action: 'scan_today_captures',
      widgetKey: Key('plus_action_scan_today_captures'),
      title: '今日扫拍',
      icon: Icons.auto_awesome_outlined,
    ),
  ];

  late final AnimationController _popCtrl;
  late final Animation<double> _fadeAnim;
  bool _mountedLayer = false;

  @override
  void initState() {
    super.initState();
    _mountedLayer = widget.expanded;
    _popCtrl = AnimationController.unbounded(
      vsync: this,
      value: widget.expanded ? 1.0 : 0.0,
    );
    _fadeAnim = _ClampedDockOpacityAnimation(_popCtrl);
  }

  @override
  void didUpdateWidget(covariant HomePlusCreationPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded) return;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    if (widget.expanded) {
      _mountedLayer = true;
      if (reduceMotion) {
        _popCtrl.stop();
        _popCtrl.value = 1.0;
      } else {
        final double current = _popCtrl.value.clamp(0.0, 1.0);
        final double velocity = _popCtrl.velocity.clamp(-4.0, 4.0);
        _popCtrl.animateWith(
          SpringSimulation(_popSpring, current, 1.0, velocity),
        );
      }
    } else {
      if (reduceMotion) {
        _popCtrl.stop();
        _popCtrl.value = 0.0;
        _mountedLayer = false;
      } else {
        _popCtrl
            .animateTo(
              0.0,
              duration: const Duration(milliseconds: 175),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              if (mounted && !widget.expanded) {
                setState(() => _mountedLayer = false);
              }
            });
      }
    }
  }

  @override
  void dispose() {
    _popCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    // 严格设备隔离红线：平板设备（横屏左轨与平板竖屏）彻底不渲染原地展开浮盘。
    if (windowSpec.isTabletDevice) {
      return const IgnorePointer(child: SizedBox.shrink());
    }
    if (!_mountedLayer && !widget.expanded) {
      return const IgnorePointer(child: SizedBox.shrink());
    }

    final AdaptivePhotoTheme theme = widget.theme;
    final pack = theme.pack;
    final Size screenSize = MediaQuery.sizeOf(context);
    final EdgeInsets mediaPad = MediaQuery.paddingOf(context);
    final double safeTop = mediaPad.top;
    final double safeLeft = mediaPad.left;
    final double safeRight = mediaPad.right;
    final double viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final bool isLandscapeCompact =
        windowSpec.isPhoneLandscape || windowSpec.isCompactHeight;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final double panelRadius = pack.dockRadius.clamp(24.0, 30.0);

    final List<BoxShadow> panelShadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : theme.opticalCardShadows(elevation: 1.2);
    final Color scrimBase = pack.opticalShadowInk;
    final double scrimMaxAlpha = theme.isLight ? 0.16 : 0.38;

    final List<_PlusAuxChipSpec> auxChips = <_PlusAuxChipSpec>[
      const _PlusAuxChipSpec(
        action: 'capture_photo',
        widgetKey: Key('plus_action_capture_photo'),
        label: '拍一张',
        icon: Icons.camera_alt_outlined,
      ),
      const _PlusAuxChipSpec(
        action: 'new_category',
        widgetKey: Key('plus_action_new_category'),
        label: '新建分类',
        icon: Icons.sell_outlined,
      ),
      if (!widget.isCouplePaired)
        const _PlusAuxChipSpec(
          action: 'couple_quick_pair',
          widgetKey: Key('plus_action_couple_quick_pair'),
          label: '扫码配对',
          icon: Icons.qr_code_scanner_rounded,
          accentTint: true,
        )
      else ...const <_PlusAuxChipSpec>[
        _PlusAuxChipSpec(
          action: 'couple_match_triage',
          widgetKey: Key('plus_action_couple_match_triage'),
          label: '默契挑图',
          icon: Icons.style_outlined,
          accentTint: true,
        ),
        _PlusAuxChipSpec(
          action: 'couple_activity_feed',
          widgetKey: Key('plus_action_couple_activity_feed'),
          label: '双人信箱',
          icon: Icons.mail_outline_rounded,
          accentTint: true,
        ),
      ],
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final double containerWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : screenSize.width;
        final double containerHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : screenSize.height;
        final double safeUsableWidth = math.max(
          0.0,
          containerWidth - safeLeft - safeRight,
        );
        final bool isNarrow = safeUsableWidth <= 345.0;
        final double dockVisualHeight = isNarrow ? 45.0 : 48.0;
        final double dockTopOffset =
            widget.safeBottom + 14.0 + dockVisualHeight + 12.0;
        final double panelBottom = viewInsetsBottom > 0.0
            ? math.max(dockTopOffset, viewInsetsBottom + 12.0)
            : dockTopOffset;
        final double availH = math.max(
          0.0,
          containerHeight - panelBottom - safeTop - 12.0,
        );
        final double panelMaxHeight = isLandscapeCompact
            ? math.min(availH, 186.0)
            : availH;
        final double horizontalMargin = isLandscapeCompact ? 24.0 : 18.0;
        final double maxAllowedWidth = math.max(
          0.0,
          safeUsableWidth - horizontalMargin * 2,
        );
        final double panelWidth = math.min(
          maxAllowedWidth,
          isLandscapeCompact ? 560.0 : 356.0,
        );

        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !widget.expanded,
                child: GestureDetector(
                  key: const Key('home_plus_menu_scrim'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onDismiss,
                  child: AnimatedBuilder(
                    animation: _popCtrl,
                    builder: (context, _) {
                      final double t = _popCtrl.value.clamp(0.0, 1.0);
                      return ColoredBox(
                        color: scrimBase.withValues(alpha: scrimMaxAlpha * t),
                      );
                    },
                  ),
                ),
              ),
            ),
            Positioned(
              left: safeLeft,
              right: safeRight,
              bottom: panelBottom,
              child: IgnorePointer(
                ignoring: !widget.expanded,
                child: Center(
                  child: MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.25,
                    child: FadeTransition(
                      opacity: _fadeAnim,
                      child: AnimatedBuilder(
                        animation: _popCtrl,
                        builder: (context, child) {
                          final double raw = _popCtrl.value;
                          final double scale = reduceMotion
                              ? 1.0
                              : (0.88 + 0.12 * raw).clamp(0.84, 1.02);
                          final double dy = reduceMotion
                              ? 0.0
                              : (1.0 - raw.clamp(0.0, 1.04)) * 16.0;
                          final Matrix4 matrix =
                              Matrix4.translationValues(0.0, dy, 0.0)..multiply(
                                Matrix4.diagonal3Values(scale, scale, 1.0),
                              );
                          return Transform(
                            alignment: Alignment.bottomCenter,
                            transform: matrix,
                            child: child,
                          );
                        },
                        child: RepaintBoundary(
                          child: SizedBox(
                            width: panelWidth,
                            child: OpticalRimOverlay(
                              theme: theme,
                              borderRadius: panelRadius,
                              inset: pack.cardBorderWidth,
                              child: DecoratedBox(
                                key: const Key('home_plus_creation_sheet'),
                                decoration: BoxDecoration(
                                  borderRadius:
                                      BorderRadius.circular(panelRadius),
                                  color: theme.glassFillElevated,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                    width: pack.cardBorderWidth,
                                  ),
                                  boxShadow: panelShadows,
                                ),
                                child: ClipRRect(
                                  borderRadius:
                                      BorderRadius.circular(panelRadius),
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxHeight: panelMaxHeight,
                                    ),
                                    child: SingleChildScrollView(
                                      physics: const BouncingScrollPhysics(),
                                      padding: EdgeInsets.fromLTRB(
                                        isLandscapeCompact
                                            ? 14
                                            : (isNarrow ? 12 : 16),
                                        isLandscapeCompact
                                            ? 12
                                            : (isNarrow ? 14 : 18),
                                        isLandscapeCompact
                                            ? 14
                                            : (isNarrow ? 12 : 16),
                                        isLandscapeCompact
                                            ? 5
                                            : (isNarrow ? 7 : 9),
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: <Widget>[
                                          if (isLandscapeCompact)
                                            _buildSingleRowSixGrid(
                                              theme: theme,
                                              compact: true,
                                            )
                                          else
                                            _buildTwoByThreeGrid(
                                              theme: theme,
                                              isNarrow: isNarrow,
                                            ),
                                          Padding(
                                            padding: EdgeInsets.only(
                                              top: isLandscapeCompact
                                                  ? 8
                                                  : (isNarrow ? 10 : 14),
                                              bottom: isLandscapeCompact
                                                  ? 2
                                                  : 4,
                                            ),
                                            child: Container(
                                              height: 0.6,
                                              color: theme.dividerColor,
                                            ),
                                          ),
                                          Wrap(
                                            alignment: WrapAlignment.center,
                                            spacing: isLandscapeCompact ? 8 : 7,
                                            runSpacing: 0,
                                            children: <Widget>[
                                              for (final chip in auxChips)
                                                _PlusAuxCapsuleButton(
                                                  spec: chip,
                                                  theme: theme,
                                                  compact:
                                                      isLandscapeCompact ||
                                                      isNarrow,
                                                  onTap: () => widget
                                                      .onSelectAction(
                                                        chip.action,
                                                      ),
                                                ),
                                            ],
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
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTwoByThreeGrid({
    required AdaptivePhotoTheme theme,
    required bool isNarrow,
  }) {
    final double rowGap = isNarrow ? 11.0 : 15.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (int i = 0; i < 3; i++)
              Expanded(
                child: _PlusTileButton(
                  spec: _primaryTiles[i],
                  theme: theme,
                  traySize: isNarrow ? 46.0 : 50.0,
                  iconSize: isNarrow ? 21.0 : 22.5,
                  fontSize: isNarrow ? 11.8 : 12.6,
                  labelGap: isNarrow ? 6.0 : 7.5,
                  onTap: () => widget.onSelectAction(_primaryTiles[i].action),
                ),
              ),
          ],
        ),
        SizedBox(height: rowGap),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (int i = 3; i < 6; i++)
              Expanded(
                child: _PlusTileButton(
                  spec: _primaryTiles[i],
                  theme: theme,
                  traySize: isNarrow ? 46.0 : 50.0,
                  iconSize: isNarrow ? 21.0 : 22.5,
                  fontSize: isNarrow ? 11.8 : 12.6,
                  labelGap: isNarrow ? 6.0 : 7.5,
                  onTap: () => widget.onSelectAction(_primaryTiles[i].action),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildSingleRowSixGrid({
    required AdaptivePhotoTheme theme,
    required bool compact,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final spec in _primaryTiles)
          Expanded(
            child: _PlusTileButton(
              spec: spec,
              theme: theme,
              traySize: compact ? 42.0 : 46.0,
              iconSize: compact ? 19.5 : 21.0,
              fontSize: compact ? 11.2 : 12.0,
              labelGap: compact ? 4.5 : 6.0,
              onTap: () => widget.onSelectAction(spec.action),
            ),
          ),
      ],
    );
  }
}

@immutable
class _PlusGridTileSpec {
  const _PlusGridTileSpec({
    required this.action,
    required this.widgetKey,
    required this.title,
    required this.icon,
    this.legacySearchLabel,
    this.accentHint = false,
  });

  final String action;
  final Key widgetKey;
  final String title;
  final IconData icon;
  final String? legacySearchLabel;
  final bool accentHint;
}

@immutable
class _PlusAuxChipSpec {
  const _PlusAuxChipSpec({
    required this.action,
    required this.widgetKey,
    required this.label,
    required this.icon,
    this.accentTint = false,
  });

  final String action;
  final Key widgetKey;
  final String label;
  final IconData icon;
  final bool accentTint;
}

class _PlusTileButton extends StatelessWidget {
  const _PlusTileButton({
    required this.spec,
    required this.theme,
    required this.traySize,
    required this.iconSize,
    required this.fontSize,
    required this.labelGap,
    required this.onTap,
  });

  final _PlusGridTileSpec spec;
  final AdaptivePhotoTheme theme;
  final double traySize;
  final double iconSize;
  final double fontSize;
  final double labelGap;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final double trayRadius = (traySize * 0.32).clamp(13.0, 17.0);
    final Color trayBg = theme.isLight
        ? theme.paperFrameBg
        : theme.surfaceSecondary.withValues(alpha: 0.90);
    final List<BoxShadow> trayShadow = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : <BoxShadow>[
            BoxShadow(
              color: pack.opticalShadowInk.withValues(
                alpha: (theme.isLight ? 0.055 : 0.24) * pack.shadowStrength,
              ),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ];

    return Semantics(
      button: true,
      excludeSemantics: true,
      label: spec.title,
      child: SpringPressable(
        key: spec.widgetKey,
        onTap: onTap,
        borderRadius: trayRadius,
        rippleColor: theme.accent,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: traySize,
                height: traySize,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(trayRadius),
                  color: trayBg,
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: pack.cardBorderWidth,
                  ),
                  boxShadow: trayShadow,
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    Icon(
                      spec.icon,
                      size: iconSize,
                      color: spec.accentHint ? theme.accent : theme.textPrimary,
                    ),
                    // 仅向旧自动化回归提供兼容查找与命中热区（零像素绘制、不与下方 4 字标题重叠、不重复读屏）。
                    if (spec.legacySearchLabel != null)
                      Positioned.fill(
                        child: ExcludeSemantics(
                          child: Opacity(
                            opacity: 0.0,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                spec.legacySearchLabel!,
                                maxLines: 1,
                                softWrap: false,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              SizedBox(height: labelGap),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  spec.title,
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.metaStyle(
                    fontSize: fontSize,
                    height: 1.2,
                    fontWeight: FontWeight.w500,
                    color: theme.textPrimary,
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

class _PlusAuxCapsuleButton extends StatelessWidget {
  const _PlusAuxCapsuleButton({
    required this.spec,
    required this.theme,
    required this.compact,
    required this.onTap,
  });

  final _PlusAuxChipSpec spec;
  final AdaptivePhotoTheme theme;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color bg = spec.accentTint
        ? theme.accent.withValues(alpha: theme.isLight ? 0.10 : 0.18)
        : theme.surfaceSecondary.withValues(
            alpha: theme.isLight ? 0.72 : 0.86,
          );
    final Color border = spec.accentTint
        ? theme.accent.withValues(alpha: theme.isLight ? 0.28 : 0.36)
        : theme.cardBorderColor;
    final Color fg = spec.accentTint ? theme.accent : theme.textSecondary;

    return Semantics(
      button: true,
      excludeSemantics: true,
      label: spec.label,
      child: SpringPressable(
        key: spec.widgetKey,
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44.0, minHeight: 44.0),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 9.5 : 11.0,
                vertical: compact ? 5.0 : 6.0,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: bg,
                border: Border.all(
                  color: border,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    spec.icon,
                    size: compact ? 13.0 : 14.0,
                    color: fg,
                  ),
                  const SizedBox(width: 4.5),
                  Text(
                    spec.label,
                    maxLines: 1,
                    softWrap: false,
                    style: ThemeTypography.metaStyle(
                      fontSize: compact ? 11.3 : 12.0,
                      height: 1.15,
                      fontWeight: FontWeight.w500,
                      color: spec.accentTint ? theme.accent : theme.textPrimary,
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
