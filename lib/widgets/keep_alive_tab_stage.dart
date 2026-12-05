import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';

/// 懒挂载保活 + 离屏休眠 + 丝滑淡入切页舞台（V9.0-M1 120Hz 流畅度核心容器）：
/// 1) 首次访问某 Tab 才构建其子树，零冷启动冗余构建；
/// 2) 切走后保留 `State` 与滚动位置，绝不反复销毁重建整棵 Tab 树；
/// 3) 完整保留原有的 `260ms` 淡入/淡出切换动效（尊重 `reduceMotion`）；
/// 4) 切走动画结束后立即套用 `Offstage(offstage: true)` 与 `TickerMode(enabled: false)`，
///    离屏零布局、零绘制、零 Ticker 空转耗电。
class KeepAliveTabStage<T extends Enum> extends StatefulWidget {
  const KeepAliveTabStage({
    super.key,
    required this.values,
    required this.activeTab,
    required this.tabBuilder,
    this.duration = AppMotion.quickSwitch,
    this.switchInCurve = Curves.easeOutCubic,
    this.switchOutCurve = Curves.easeInCubic,
  });

  final List<T> values;
  final T activeTab;
  final Widget Function(BuildContext context, T tab, bool isActive) tabBuilder;
  final Duration duration;
  final Curve switchInCurve;
  final Curve switchOutCurve;

  @override
  State<KeepAliveTabStage<T>> createState() => _KeepAliveTabStageState<T>();
}

class _KeepAliveTabStageState<T extends Enum>
    extends State<KeepAliveTabStage<T>>
    with TickerProviderStateMixin {
  final Set<T> _mountedTabs = <T>{};
  final Map<T, AnimationController> _controllers = <T, AnimationController>{};
  final Map<T, Animation<double>> _curvedAnimations = <T, Animation<double>>{};

  @override
  void initState() {
    super.initState();
    _ensureMounted(widget.activeTab, initialValue: 1.0);
  }

  AnimationController _ensureMounted(T tab, {required double initialValue}) {
    _mountedTabs.add(tab);
    final existing = _controllers[tab];
    if (existing != null) return existing;
    final ctrl = AnimationController(
      vsync: this,
      duration: widget.duration,
      reverseDuration: widget.duration,
      value: initialValue,
    );
    _controllers[tab] = ctrl;
    _curvedAnimations[tab] = CurvedAnimation(
      parent: ctrl,
      curve: widget.switchInCurve,
      reverseCurve: widget.switchOutCurve,
    );
    return ctrl;
  }

  @override
  void didUpdateWidget(covariant KeepAliveTabStage<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final effectiveDuration = AppMotion.reduceMotionOf(context)
        ? AppMotion.reducedMotionFade
        : widget.duration;
    for (final ctrl in _controllers.values) {
      ctrl.duration = effectiveDuration;
      ctrl.reverseDuration = effectiveDuration;
    }

    if (oldWidget.activeTab != widget.activeTab) {
      final incoming = _ensureMounted(widget.activeTab, initialValue: 0.0);
      incoming.duration = effectiveDuration;
      incoming.reverseDuration = effectiveDuration;
      incoming.forward();

      for (final entry in _controllers.entries) {
        if (entry.key != widget.activeTab && entry.value.value > 0.0) {
          entry.value.reverse();
        }
      }
    }
  }

  @override
  void dispose() {
    for (final ctrl in _controllers.values) {
      ctrl.dispose();
    }
    _controllers.clear();
    _curvedAnimations.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 将当前激活 Tab 排在 Stack 最顶层，确保淡入视觉层级与原 AnimatedSwitcher 100% 一致。
    final ordered = <T>[
      for (final tab in widget.values)
        if (tab != widget.activeTab && _mountedTabs.contains(tab)) tab,
      if (_mountedTabs.contains(widget.activeTab)) widget.activeTab,
    ];

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        for (final tab in ordered) _buildTabLayer(context, tab),
      ],
    );
  }

  Widget _buildTabLayer(BuildContext context, T tab) {
    final bool isActive = tab == widget.activeTab;
    final ctrl = _controllers[tab]!;
    final anim = _curvedAnimations[tab]!;
    final child = RepaintBoundary(
      key: ValueKey<String>('keep_alive_tab_${tab.name}'),
      child: widget.tabBuilder(context, tab, isActive),
    );

    return AnimatedBuilder(
      key: ValueKey<String>('keep_alive_slot_${tab.name}'),
      animation: ctrl,
      child: child,
      builder: (context, builtChild) {
        final bool fullyOffstage = !isActive && ctrl.value <= 0.001;
        // 保持固定 Widget 树深度确保子树 State 100% 保活绝不重新 mount；
        // Flutter RenderAnimatedOpacity 在 opacity == 1.0 时自动跳过 OpacityLayer，稳态零合成开销。
        return Offstage(
          offstage: fullyOffstage,
          child: TickerMode(
            enabled: isActive,
            child: IgnorePointer(
              ignoring: !isActive,
              child: FadeTransition(
                opacity: anim,
                child: builtChild,
              ),
            ),
          ),
        );
      },
    );
  }
}
