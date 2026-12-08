import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_window_spec.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/optical_surface_card.dart';
import '../../widgets/spring_pressable.dart';
import 'home_types.dart';

/// V11.0 平板横屏左侧 `80dp` 极净纯色悬浮胶囊导航轨：
/// - 完全延续 [HomeFloatingDock] 纯色材质、`0.6px` 透光发丝描边、光学微距受光边与柔和弥散影；
/// - 选中底胶囊由临界阻尼 `SpringSimulation(stiffness: 380, damping: 31)` 驱动竖向 GPU 平移滑翔；
/// - 顶部：双框品牌印章（保留长按暗室密道 `home_vault_secret_title` 与轻点回顶）+ 预留伴侣在线呼吸微点；
/// - 中部：3 主 Tab（相册 / 照片 / 拾光，支持双击当前 Tab 丝滑回顶）；
/// - 底部：独立圆形 `+` 按钮 + 搜索 / 主题 / 设置轻钮。
class DeskFloatingNavRail extends StatefulWidget {
  const DeskFloatingNavRail({
    super.key,
    required this.theme,
    required this.activeTab,
    required this.onSelectTab,
    required this.onPlusPressed,
    required this.onSearchTap,
    required this.onAtmosphereTap,
    this.onSettingsTap,
    this.onClockAlbumTap,
    this.onVaultSecretTrigger,
    this.onBrandTap,
    this.onActiveTabDoubleTap,
    this.partnerOnline = false,
    this.syncPendingCount = 0,
    this.hasPartnerUnboundNotice = false,
    this.suppressRedundantCouplePill = false,
    this.onCoupleSpaceTap,
  });

  final AdaptivePhotoTheme theme;
  final HomeTab activeTab;
  final ValueChanged<HomeTab> onSelectTab;
  final VoidCallback onPlusPressed;
  final VoidCallback onSearchTap;
  final VoidCallback onAtmosphereTap;
  final VoidCallback? onSettingsTap;
  final VoidCallback? onClockAlbumTap;
  final VoidCallback? onVaultSecretTrigger;
  final VoidCallback? onBrandTap;
  final ValueChanged<HomeTab>? onActiveTabDoubleTap;

  /// 双人在线状态指示微点（伴侣在线时呈现柔和松青微点）。
  final bool partnerOnline;

  /// 离线待同步操作数（> 0 时以克制暖金等宽微标轻示，绝不堆社交红点）。
  final int syncPendingCount;

  /// 是否存在伴侣单方面解除绑定的未读温柔通知（以低饱和暖金呼吸微点轻示，轻点直达查看）。
  final bool hasPartnerUnboundNotice;

  /// 当顶栏最右侧已展示双人灵动在线胶囊（平板横屏已配对相册态）时隐藏左轨顶部重复心形胶囊，
  /// 保持双人入口唯一性；存在未读解绑通知或待同步数时仍保留轻量提示角标。
  final bool suppressRedundantCouplePill;

  /// 轻点品牌徽章下方呼吸微点直达双人空间中枢 / 动态信箱。
  final VoidCallback? onCoupleSpaceTap;

  @override
  State<DeskFloatingNavRail> createState() => _DeskFloatingNavRailState();
}

class _DeskFloatingNavRailState extends State<DeskFloatingNavRail>
    with SingleTickerProviderStateMixin {
  static const List<_RailTabSpec> _tabs = <_RailTabSpec>[
    _RailTabSpec(
      tab: HomeTab.albums,
      widgetKey: Key('dock_tab_albums'),
      icon: Icons.photo_album_outlined,
      activeIcon: Icons.photo_album_rounded,
      label: '相册',
    ),
    _RailTabSpec(
      tab: HomeTab.timeline,
      widgetKey: Key('dock_tab_timeline'),
      icon: Icons.grid_view_outlined,
      activeIcon: Icons.grid_view_rounded,
      label: '照片',
    ),
    _RailTabSpec(
      tab: HomeTab.moments,
      widgetKey: Key('dock_tab_moments'),
      icon: Icons.auto_awesome_outlined,
      activeIcon: Icons.auto_awesome_rounded,
      label: '拾光',
    ),
  ];

  // 与 HomeFloatingDock 一致的高阻尼物理弹簧参数（380 / 31）。
  static const SpringDescription _pillSpring = SpringDescription(
    mass: 1.0,
    stiffness: 380.0,
    damping: 31.0,
  );

  late final AnimationController _pillCtrl;
  HomeTab? _lastActiveTabTapped;
  DateTime? _lastActiveTabTapAt;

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
  void didUpdateWidget(covariant DeskFloatingNavRail oldWidget) {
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
        _pillCtrl.animateWith(
          SpringSimulation(_pillSpring, current, target, velocity),
        );
      }
    }
  }

  @override
  void dispose() {
    _pillCtrl.dispose();
    super.dispose();
  }

  void _handleTabTap(HomeTab tab) {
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

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final pack = theme.pack;
    final double outerRadius = pack.dockRadius.clamp(22.0, 28.0);
    final double innerRadius = (outerRadius - 8.0).clamp(14.0, 20.0);
    final List<BoxShadow> railShadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : theme.opticalCardShadows(compact: true);

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.12,
      child: SizedBox(
        key: const Key('desk_floating_nav_rail'),
        width: AppWindowSpec.leftNavRailSlotWidth,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 12, 6, 12),
          child: OpticalRimOverlay(
            theme: theme,
            borderRadius: outerRadius,
            inset: 0.6,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(outerRadius),
                color: theme.glassFillElevated,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: 0.6,
                ),
                boxShadow: railShadows,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final double availH = constraints.maxHeight;
                  final bool compact = availH < 560.0;
                  final double slotW = 50.0;
                  final double slotH = compact ? 44.0 : 52.0;
                  final double tabGap = compact ? 4.0 : 6.0;
                  final double plusSize = compact ? 36.0 : 40.0;
                  final double utilitySize = compact ? 32.0 : 36.0;

                  final Widget brandTop = _buildBrandSeal(theme);
                  final Widget middleTrack = _buildVerticalTabTrack(
                    theme: theme,
                    slotWidth: slotW,
                    slotHeight: slotH,
                    tabGap: tabGap,
                    innerRadius: innerRadius,
                  );
                  final Widget bottomCluster = _buildBottomTools(
                    theme: theme,
                    plusSize: plusSize,
                    utilitySize: utilitySize,
                    compact: compact,
                  );

                  final int utilityCount =
                      2 +
                      (widget.onSettingsTap != null ? 1 : 0) +
                      (widget.onClockAlbumTap != null ? 1 : 0);
                  final double toolGap = compact ? 2.0 : 4.0;
                  final bool showCouplePillInRail = _shouldShowCouplePill();
                  final double brandNeeded =
                      showCouplePillInRail ? 88.0 : 44.0;
                  final double minNeeded =
                      brandNeeded +
                      (slotH * _tabs.length + tabGap * (_tabs.length - 1)) +
                      (44.0 +
                          (compact ? 15.0 : 21.0) +
                          44.0 * utilityCount +
                          toolGap * (utilityCount - 1)) +
                      (compact ? 36.0 : 44.0);

                  if (availH < minNeeded) {
                    return SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          brandTop,
                          const SizedBox(height: 12),
                          middleTrack,
                          const SizedBox(height: 12),
                          bottomCluster,
                        ],
                      ),
                    );
                  }

                  return Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: compact ? 10.0 : 14.0,
                    ),
                    child: Column(
                      children: <Widget>[
                        brandTop,
                        const Spacer(),
                        middleTrack,
                        const Spacer(),
                        bottomCluster,
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool _shouldShowCouplePill() {
    final int pending = widget.syncPendingCount < 0 ? 0 : widget.syncPendingCount;
    final bool hasUrgentBadge = widget.hasPartnerUnboundNotice || pending > 0;
    if (hasUrgentBadge) return true;
    if (widget.suppressRedundantCouplePill) return false;
    return widget.onCoupleSpaceTap != null || widget.partnerOnline;
  }

  Widget _buildBrandSeal(AdaptivePhotoTheme theme) {
    final bool online = widget.partnerOnline;
    final int pending = widget.syncPendingCount < 0 ? 0 : widget.syncPendingCount;
    final bool hasUnboundNotice = widget.hasPartnerUnboundNotice;
    final bool showCouplePill = _shouldShowCouplePill();
    final Color statusDotColor = hasUnboundNotice
        ? theme.warmGoldInk
        : (online
              ? theme.successColor
              : (pending > 0
                    ? theme.amberInk
                    : theme.textSecondary.withValues(alpha: 0.34)));

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Semantics(
          header: true,
          button: widget.onBrandTap != null || widget.onVaultSecretTrigger != null,
          excludeSemantics: true,
          label: '与你同框，轻点返回顶部',
          child: GestureDetector(
            key: const Key('home_vault_secret_title'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onBrandTap == null
                ? null
                : () {
                    V3HapticsBridge.trigger('light_tap');
                    widget.onBrandTap!();
                  },
            onLongPress: widget.onVaultSecretTrigger == null
                ? null
                : () {
                    V3HapticsBridge.trigger('glass_switch');
                    widget.onVaultSecretTrigger!();
                  },
            child: SizedBox(
              width: 44,
              height: 44,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: <Widget>[
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(13),
                      color: theme.surfaceSecondary.withValues(
                        alpha: theme.isLight ? 0.78 : 0.85,
                      ),
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: 0.6,
                      ),
                    ),
                    child: CustomPaint(
                      painter: _DoubleFrameSealPainter(
                        frameColor: theme.textPrimary,
                        accentColor: theme.accent,
                      ),
                    ),
                  ),
                  if (!showCouplePill)
                    Positioned(
                      top: 2,
                      right: 2,
                      child: AnimatedContainer(
                        key: const Key('desk_rail_partner_presence_dot'),
                        duration: AppMotion.reduceMotionOf(context)
                            ? Duration.zero
                            : AppMotion.quickSwitch,
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: hasUnboundNotice
                              ? theme.warmGoldInk
                              : (online
                                    ? theme.successColor
                                    : theme.textSecondary.withValues(alpha: 0.24)),
                          border: Border.all(
                            color: theme.glassFillElevated,
                            width: 1.4,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (showCouplePill)
          Semantics(
            button: widget.onCoupleSpaceTap != null,
            enabled: widget.onCoupleSpaceTap != null,
            excludeSemantics: true,
            label: hasUnboundNotice
                ? '双人空间，对方已解除双人绑定，轻点查看详情'
                : (online
                      ? '双人空间，伴侣在线'
                      : (pending > 0 ? '双人空间，待同步 $pending 项' : '双人同框空间')),
            child: SpringPressable(
              key: const Key('desk_rail_couple_space_btn'),
              onTap: widget.onCoupleSpaceTap,
              borderRadius: 999,
              rippleColor: theme.accent,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: 44,
                  minHeight: 44,
                ),
                child: Center(
                  child: Container(
                    height: 22,
                    padding: const EdgeInsets.symmetric(horizontal: 7),
                    decoration: BoxDecoration(
                      color: hasUnboundNotice
                          ? theme.warmGoldInk.withValues(
                              alpha: theme.isLight ? 0.14 : 0.20,
                            )
                          : theme.surfaceSecondary.withValues(
                              alpha: theme.isLight ? 0.72 : 0.84,
                            ),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: hasUnboundNotice
                            ? theme.warmGoldInk.withValues(alpha: 0.48)
                            : (online
                                  ? theme.successColor.withValues(alpha: 0.35)
                                  : theme.cardBorderColor),
                        width: 0.6,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        KeyedSubtree(
                          key: hasUnboundNotice
                              ? const Key('desk_rail_partner_unbound_indicator')
                              : null,
                          child: Container(
                            key: const Key('desk_rail_partner_presence_dot'),
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: statusDotColor,
                            ),
                          ),
                        ),
                        if (hasUnboundNotice) ...<Widget>[
                          const SizedBox(width: 3),
                          Icon(
                            Icons.link_off_rounded,
                            size: 11,
                            color: theme.warmGoldInk,
                          ),
                        ] else if (pending > 0) ...<Widget>[
                          const SizedBox(width: 4),
                          Text(
                            pending > 99 ? '99+' : '$pending',
                            key: const Key('desk_rail_sync_pending_text'),
                            style: ThemeTypography.monoMetaStyle(
                              color: theme.textPrimary,
                              fontSize: 9.8,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ] else ...<Widget>[
                          const SizedBox(width: 3),
                          Icon(
                            Icons.favorite_border_rounded,
                            size: 11,
                            color: online
                                ? theme.successColor
                                : theme.textSecondary,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildVerticalTabTrack({
    required AdaptivePhotoTheme theme,
    required double slotWidth,
    required double slotHeight,
    required double tabGap,
    required double innerRadius,
  }) {
    final double stride = slotHeight + tabGap;
    final double trackHeight =
        slotHeight * _tabs.length + tabGap * (_tabs.length - 1);

    return RepaintBoundary(
      child: SizedBox(
        width: slotWidth,
        height: trackHeight,
        child: AnimatedBuilder(
        animation: _pillCtrl,
        builder: (context, _) {
          final double pos = _pillCtrl.value.clamp(
            -0.08,
            (_tabs.length - 1) + 0.08,
          );
          final double speed = _pillCtrl.velocity.abs();
          final double stretch = 1.0 + math.min(0.042, speed * 0.0055);
          final double dy = pos * stride;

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
                    offset: Offset(0, dy),
                    child: Transform.scale(
                      scaleX: 1.0 - (stretch - 1.0) * 0.35,
                      scaleY: stretch,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(innerRadius),
                          color: theme.isLight
                              ? theme.controlActiveBg
                              : theme.accent.withValues(alpha: 0.18),
                          border: theme.isLight
                              ? null
                              : Border.all(
                                  color: theme.accent.withValues(alpha: 0.32),
                                  width: 0.65,
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  for (int i = 0; i < _tabs.length; i++) ...<Widget>[
                    if (i > 0) SizedBox(height: tabGap),
                    _RailTabSlot(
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
      ),
    );
  }

  Widget _buildBottomTools({
    required AdaptivePhotoTheme theme,
    required double plusSize,
    required double utilitySize,
    required bool compact,
  }) {
    final double toolGap = compact ? 2.0 : 4.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Semantics(
          button: true,
          excludeSemantics: true,
          label: '新建或导入',
          child: SpringPressable(
            key: const Key('dock_plus_btn'),
            onTap: widget.onPlusPressed,
            borderRadius: 999,
            rippleColor: theme.accent,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: Container(
                  width: plusSize,
                  height: plusSize,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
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
          ),
        ),
        Container(
          width: 24,
          height: 0.65,
          margin: EdgeInsets.symmetric(vertical: compact ? 7.0 : 10.0),
          color: theme.dividerColor,
        ),
        _RailUtilityButton(
          buttonKey: const Key('rail_search_btn'),
          icon: Icons.search_rounded,
          semanticLabel: '搜索回忆',
          size: utilitySize,
          theme: theme,
          onTap: widget.onSearchTap,
        ),
        SizedBox(height: toolGap),
        _RailUtilityButton(
          buttonKey: const Key('rail_theme_btn'),
          icon: Icons.palette_outlined,
          semanticLabel: '切换主题氛围',
          size: utilitySize,
          theme: theme,
          accentTint: true,
          onTap: widget.onAtmosphereTap,
        ),
        if (widget.onClockAlbumTap != null) ...<Widget>[
          SizedBox(height: toolGap),
          _RailUtilityButton(
            buttonKey: const Key('rail_clock_album_btn'),
            icon: Icons.schedule_rounded,
            semanticLabel: '全屏桌面时钟',
            size: utilitySize,
            theme: theme,
            onTap: widget.onClockAlbumTap!,
          ),
        ],
        if (widget.onSettingsTap != null) ...<Widget>[
          SizedBox(height: toolGap),
          _RailUtilityButton(
            buttonKey: const Key('home_settings_btn'),
            icon: Icons.tune_rounded,
            semanticLabel: '画廊设置与备份',
            size: utilitySize,
            theme: theme,
            onTap: widget.onSettingsTap!,
          ),
        ],
      ],
    );
  }
}

class _RailTabSpec {
  const _RailTabSpec({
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

class _RailTabSlot extends StatelessWidget {
  const _RailTabSlot({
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

  final _RailTabSpec spec;
  final double width;
  final double height;
  final double pillRadius;
  final bool selected;
  final double highlightProgress;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color activeFg = theme.isLight ? theme.controlActiveFg : theme.accent;
    final Color iconColor = Color.lerp(
      theme.textSecondary,
      activeFg,
      highlightProgress,
    )!;
    final Color textColor = Color.lerp(
      theme.textSecondary,
      activeFg,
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
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(
                highlightProgress >= 0.5 ? spec.activeIcon : spec.icon,
                size: 18.5,
                color: iconColor,
              ),
              const SizedBox(height: 2.5),
              Text(
                spec.label,
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  fontSize: 10.5,
                  height: 1.1,
                  fontWeight: FontWeight.w500,
                  color: textColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RailUtilityButton extends StatelessWidget {
  const _RailUtilityButton({
    this.buttonKey,
    required this.icon,
    required this.semanticLabel,
    required this.size,
    required this.theme,
    required this.onTap,
    this.accentTint = false,
  });

  final Key? buttonKey;
  final IconData icon;
  final String semanticLabel;
  final double size;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;
  final bool accentTint;

  @override
  Widget build(BuildContext context) {
    final double hitSize = math.max(44.0, size);
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: semanticLabel,
      child: SpringPressable(
        key: buttonKey,
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: SizedBox(
          width: hitSize,
          height: hitSize,
          child: Center(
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

/// 极净双框几何印章画师（呼应「与你同框」双相框重叠意象）。
class _DoubleFrameSealPainter extends CustomPainter {
  const _DoubleFrameSealPainter({
    required this.frameColor,
    required this.accentColor,
  });

  final Color frameColor;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint backPaint = Paint()
      ..color = frameColor.withValues(alpha: 0.42)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.05
      ..isAntiAlias = true;
    final Paint frontPaint = Paint()
      ..color = frameColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..isAntiAlias = true;
    final Paint dotPaint = Paint()
      ..color = accentColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final double cx = size.width * 0.5;
    final double cy = size.height * 0.5;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(cx + 2.4, cy - 2.0), width: 13.5, height: 15.0),
        const Radius.circular(3.0),
      ),
      backPaint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(cx - 2.2, cy + 2.0), width: 13.5, height: 15.0),
        const Radius.circular(3.0),
      ),
      frontPaint,
    );
    canvas.drawCircle(Offset(cx - 2.2, cy + 2.0), 1.9, dotPaint);
  }

  @override
  bool shouldRepaint(covariant _DoubleFrameSealPainter oldDelegate) {
    return oldDelegate.frameColor != frameColor ||
        oldDelegate.accentColor != accentColor;
  }
}
