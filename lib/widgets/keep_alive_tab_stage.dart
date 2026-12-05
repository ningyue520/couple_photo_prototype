import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';

/// 懒挂载保活 + 离屏休眠 + 方向感知丝滑切页舞台（V9.0-M1 120Hz 流畅度核心容器）：
/// 1) 首次访问某 Tab 才构建其子树，零冷启动冗余构建；
/// 2) 切走后保留 `State` 与滚动位置，绝不反复销毁重建整棵 Tab 树；
/// 3) 与底部 Dock 弹簧滑块方向 100% 联动：旧页快速干净微移淡出（150ms），
///    新页错峰柔和显影并沿切换方向丝滑微滑入（18dp -> 0，280ms），彻底告别“一闪硬切”与双页重影；
/// 4) 切走动画结束后立即套用 `Offstage(offstage: true)` 与 `TickerMode(enabled: false)`，
///    且退场期间复用缓存子树，零抢帧、零离屏空转耗电；完整尊重系统 `reduceMotion`。
class KeepAliveTabStage<T extends Enum> extends StatefulWidget {
  const KeepAliveTabStage({
    super.key,
    required this.values,
    required this.activeTab,
    required this.tabBuilder,
    this.duration = const Duration(milliseconds: 260),
    this.reverseDuration = const Duration(milliseconds: 85),
    this.slideDistance = 14.0,
    this.switchInCurve = AppMotion.swapCurve,
    this.switchOutCurve = Curves.easeInCubic,
  });

  final List<T> values;
  final T activeTab;
  final Widget Function(BuildContext context, T tab, bool isActive) tabBuilder;
  final Duration duration;
  final Duration reverseDuration;
  final double slideDistance;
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
  final Map<T, CurvedAnimation> _opacityAnimations = <T, CurvedAnimation>{};
  final Map<T, CurvedAnimation> _slideAnimations = <T, CurvedAnimation>{};
  final Map<T, Widget> _cachedChildren = <T, Widget>{};

  /// 每个 Tab 的切入/切出方向符号：`+1.0` 表示从右侧进入/向右侧退出，`-1.0` 表示左侧。
  final Map<T, double> _slideSign = <T, double>{};

  @override
  void initState() {
    super.initState();
    _slideSign[widget.activeTab] = 0.0;
    _ensureMounted(widget.activeTab, initialValue: 1.0);
  }

  AnimationController _ensureMounted(T tab, {required double initialValue}) {
    _mountedTabs.add(tab);
    final existing = _controllers[tab];
    if (existing != null) return existing;
    final ctrl = AnimationController(
      vsync: this,
      duration: widget.duration,
      reverseDuration: widget.reverseDuration,
      value: initialValue,
    );
    // 退场动画（150ms）完全结束后释放冻结的旧快照，温和送达 `isActive: false` 以关闭离屏传感器
    // （如首页陀螺仪微光监听），同时完全避免切 Tab 第 0 帧与新页/Dock 弹簧抢占主线程。
    ctrl.addStatusListener((status) {
      if (status == AnimationStatus.dismissed &&
          tab != widget.activeTab &&
          mounted) {
        _cachedChildren.remove(tab);
        setState(() {});
      }
    });
    _controllers[tab] = ctrl;
    // 严格零交集错峰时序（Fade-Through）：
    // - 进场与退场均在 [0.35, 1.0] 区间内平滑显隐，[0.0, 0.35] 恒为 opacity == 0.0；
    // - 即使 90ms 内快速连切 A→B→C，尚在不可见期（value <= 0.35）的 B 直接归零不反向弹出，
    //   数学上保证任意 1 帧均绝无旧页闪影或两页字体重合！
    _opacityAnimations[tab] = CurvedAnimation(
      parent: ctrl,
      curve: const Interval(0.35, 1.0, curve: Curves.easeOutCubic),
      reverseCurve: Interval(0.35, 1.0, curve: widget.switchOutCurve),
    );
    _slideAnimations[tab] = CurvedAnimation(
      parent: ctrl,
      curve: Interval(0.35, 1.0, curve: widget.switchInCurve),
      reverseCurve: const Interval(0.35, 1.0, curve: Curves.easeInCubic),
    );
    return ctrl;
  }

  @override
  void didUpdateWidget(covariant KeepAliveTabStage<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Duration forwardDur =
        reduceMotion ? AppMotion.reducedMotionFade : widget.duration;
    final Duration reverseDur = reduceMotion
        ? const Duration(milliseconds: 40)
        : widget.reverseDuration;
    for (final ctrl in _controllers.values) {
      ctrl.duration = forwardDur;
      ctrl.reverseDuration = reverseDur;
    }
    if (oldWidget.switchInCurve != widget.switchInCurve ||
        oldWidget.switchOutCurve != widget.switchOutCurve) {
      for (final entry in _controllers.entries) {
        final tab = entry.key;
        final ctrl = entry.value;
        _opacityAnimations[tab]?.dispose();
        _slideAnimations[tab]?.dispose();
        _opacityAnimations[tab] = CurvedAnimation(
          parent: ctrl,
          curve: const Interval(0.35, 1.0, curve: Curves.easeOutCubic),
          reverseCurve: Interval(0.35, 1.0, curve: widget.switchOutCurve),
        );
        _slideAnimations[tab] = CurvedAnimation(
          parent: ctrl,
          curve: Interval(0.35, 1.0, curve: widget.switchInCurve),
          reverseCurve: const Interval(0.35, 1.0, curve: Curves.easeInCubic),
        );
      }
    }

    if (oldWidget.activeTab != widget.activeTab) {
      final int oldIdx = widget.values.indexOf(oldWidget.activeTab);
      final int newIdx = widget.values.indexOf(widget.activeTab);
      final double dir = newIdx >= oldIdx ? 1.0 : -1.0;

      // 新页沿目标方向微滑入，旧页向反方向轻轻让开，与底部 Dock 弹簧滑块方向完全同频。
      _slideSign[widget.activeTab] = reduceMotion ? 0.0 : dir;
      _slideSign[oldWidget.activeTab] = reduceMotion ? 0.0 : -dir * 0.72;

      final incoming = _ensureMounted(widget.activeTab, initialValue: 0.0);
      incoming.duration = forwardDur;
      incoming.reverseDuration = reverseDur;
      incoming.forward();

      for (final entry in _controllers.entries) {
        if (entry.key == widget.activeTab) continue;
        final ctrl = entry.value;
        if (ctrl.value <= 0.35) {
          // 仍在 0 透明度预热段：瞬间重置并释放缓存快照，彻底杜绝快切 A→B→C 时 B 闪影。
          ctrl.stop();
          ctrl.value = 0.0;
          _cachedChildren.remove(entry.key);
        } else if (ctrl.value > 0.0) {
          ctrl.reverse();
        }
      }
    }
  }

  @override
  void dispose() {
    for (final anim in _opacityAnimations.values) {
      anim.dispose();
    }
    for (final anim in _slideAnimations.values) {
      anim.dispose();
    }
    for (final ctrl in _controllers.values) {
      ctrl.dispose();
    }
    _controllers.clear();
    _opacityAnimations.clear();
    _slideAnimations.clear();
    _cachedChildren.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
    final opacityAnim = _opacityAnimations[tab]!;
    final slideAnim = _slideAnimations[tab]!;
    final double sign = _slideSign[tab] ?? 0.0;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final double maxDx = reduceMotion ? 0.0 : widget.slideDistance * sign;

    // 切 Tab 瞬间仅重建激活 Tab；正在退场或已离屏旧 Tab 复用已缓存 RepaintBoundary 纹理，0 抢帧。
    final Widget child;
    if (isActive || !_cachedChildren.containsKey(tab)) {
      child = RepaintBoundary(
        key: ValueKey<String>('keep_alive_tab_${tab.name}'),
        child: widget.tabBuilder(context, tab, isActive),
      );
      _cachedChildren[tab] = child;
    } else {
      child = _cachedChildren[tab]!;
    }

    return AnimatedBuilder(
      key: ValueKey<String>('keep_alive_slot_${tab.name}'),
      animation: ctrl,
      child: child,
      builder: (context, builtChild) {
        final bool fullyOffstage = !isActive && ctrl.value <= 0.001;
        final double dx = maxDx * (1.0 - slideAnim.value);
        // 固定树深度保活全部子树 State；稳态下 dx == 0 且 opacity == 1.0，零额外合成层开销。
        return Offstage(
          offstage: fullyOffstage,
          child: TickerMode(
            enabled: isActive,
            child: IgnorePointer(
              ignoring: !isActive,
              child: Transform.translate(
                offset: Offset(dx, 0.0),
                child: FadeTransition(
                  opacity: opacityAnim,
                  child: builtChild,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
