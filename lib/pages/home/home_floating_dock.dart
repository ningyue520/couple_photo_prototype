import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/glass_toast.dart';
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

    final double screenWidth = MediaQuery.sizeOf(context).width;
    final bool isNarrow = screenWidth <= 345.0;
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

    final double tabGap = isNarrow ? 2.0 : 3.0;
    final double plusSize = isNarrow ? 36.0 : 38.0;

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
                padding: EdgeInsets.symmetric(
                  horizontal: isNarrow ? 4.5 : 6.0,
                  vertical: isNarrow ? 4.5 : 5.0,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _DockTabButton(
                      key: const Key('dock_tab_albums'),
                      active: activeTab == HomeTab.albums,
                      isNarrow: isNarrow,
                      icon: Icons.photo_album_outlined,
                      activeIcon: Icons.photo_album_rounded,
                      label: '相册',
                      theme: theme,
                      pillRadius: innerRadius,
                      switchDuration: switchDuration,
                      onTap: () => onSelectTab(HomeTab.albums),
                    ),
                    SizedBox(width: tabGap),
                    _DockTabButton(
                      key: const Key('dock_tab_timeline'),
                      active: activeTab == HomeTab.timeline,
                      isNarrow: isNarrow,
                      icon: Icons.grid_view_outlined,
                      activeIcon: Icons.grid_view_rounded,
                      label: '照片',
                      theme: theme,
                      pillRadius: innerRadius,
                      switchDuration: switchDuration,
                      onTap: () => onSelectTab(HomeTab.timeline),
                    ),
                    SizedBox(width: tabGap),
                    _DockTabButton(
                      key: const Key('dock_tab_moments'),
                      active: activeTab == HomeTab.moments,
                      isNarrow: isNarrow,
                      icon: Icons.auto_awesome_outlined,
                      activeIcon: Icons.auto_awesome_rounded,
                      label: '拾光',
                      theme: theme,
                      pillRadius: innerRadius,
                      switchDuration: switchDuration,
                      onTap: () => onSelectTab(HomeTab.moments),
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
                        onTap: onPlusPressed,
                        borderRadius: plusRadius,
                        rippleColor: theme.accent,
                        child: AnimatedContainer(
                          duration: switchDuration,
                          curve: pack.switchCurve,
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
    );
  }
}

class _DockTabButton extends StatelessWidget {
  const _DockTabButton({
    super.key,
    required this.active,
    required this.isNarrow,
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.theme,
    required this.pillRadius,
    required this.switchDuration,
    required this.onTap,
  });

  final bool active;
  final bool isNarrow;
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
    final bool showLabel = !isNarrow || active;
    final double hPad = isNarrow ? (active ? 11.0 : 10.0) : 13.0;
    return Semantics(
      button: true,
      selected: active,
      label: label,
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
        child: AnimatedContainer(
          duration: switchDuration,
          curve: pack.switchCurve,
          padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 8),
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
              if (showLabel) ...<Widget>[
                SizedBox(width: isNarrow ? 4 : 5),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: isNarrow ? 12.5 : 13.0,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    color: active ? theme.controlActiveFg : theme.textPrimary,
                  ),
                ),
              ],
            ],
          ),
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
