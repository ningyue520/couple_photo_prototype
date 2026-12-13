import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/background_import_coordinator.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/sync_transfer_queue_models.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import 'glass_toast.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';
import 'sync_transfer_queue_sheet.dart';
import 'top_dynamic_status_slot.dart';

/// 成员莫兰迪柔色调色板（与双人空间火漆配对微色点一致，零外部图）。
/// 全 5 色均经 Python WCAG 2.1 精确验算，配 `#FFFCF8` 白字对比度均 >= 4.84:1（AA 达标）。
enum MemberMorandiColor {
  clay('clay', '陶土棕', Color(0xFF8E5F50)),
  rose('rose', '干枯玫瑰', Color(0xFF965A66)),
  sage('sage', '雾松青', Color(0xFF557060)),
  sea('sea', '海盐蓝', Color(0xFF536D82)),
  amber('amber', '琥珀麦', Color(0xFF8A6B37));

  const MemberMorandiColor(this.id, this.label, this.color);

  final String id;
  final String label;
  final Color color;

  static MemberMorandiColor? tryById(String? raw) {
    final cleaned = raw?.trim().toLowerCase() ?? '';
    if (cleaned.isEmpty) return null;
    for (final value in MemberMorandiColor.values) {
      if (value.id == cleaned) return value;
    }
    return null;
  }

  /// 基于成员标签、偏好色或成员 ID 确定性派生柔和莫兰迪色；若与 [avoid] 撞色则自动顺延。
  static MemberMorandiColor resolveForMember(
    CoupleMember? member, {
    String? preferredSwatchId,
    MemberMorandiColor? avoid,
  }) {
    MemberMorandiColor picked =
        tryById(member?.avatarTag) ??
        tryById(preferredSwatchId) ??
        _hashMember(member);
    if (avoid != null && picked == avoid) {
      final int nextIndex = (picked.index + 1) % MemberMorandiColor.values.length;
      picked = MemberMorandiColor.values[nextIndex];
    }
    return picked;
  }

  static MemberMorandiColor _hashMember(CoupleMember? member) {
    if (member == null) return MemberMorandiColor.clay;
    final String seed = member.memberId.isNotEmpty
        ? member.memberId
        : member.displayName;
    if (seed.isEmpty) {
      return member.role == CoupleMemberRole.me
          ? MemberMorandiColor.clay
          : MemberMorandiColor.sea;
    }
    var hash = 0;
    for (final unit in seed.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return MemberMorandiColor.values[hash % MemberMorandiColor.values.length];
  }
}

/// 双人灵动弹性胶囊在不同端态下的落位与展开形态。
enum CouplePresencePresentationMode {
  /// 手机竖屏与平板竖屏：位于首页刊头下方居中顺排，点击原地临界阻尼弹簧向下展开。
  inlineExpand,

  /// 手机横屏 / 矮视口：收起态紧凑单行胶囊（限宽 420dp 居中），点击通过 OverlayPortal
  /// 向下浮出限宽 420dp、按实测底边限高（内部可滚）的状态卡，绝不挤压下方相册墙。
  compactOverlayBelow,

  /// 平板横屏：嵌入 40dp 轻顶栏右侧槽位（收起态严格 <= 32dp），点击通过 OverlayPortal
  /// 在右上角优雅向下浮出 maxWidth 360dp 的双人状态卡，点击外部屏障自动收拢。
  headerSlotPopover,
}

/// 双人灵动胶囊可控折叠控制器：
/// - 供外层 `PopScope` 监听展开态并在系统返回键按下时优先收起双人状态浮卡；
/// - 按 owner 身份精确解绑，杜绝 tear-off 实例不相等导致解绑失效；
/// - 处于 build / 布局阶段的状态同步会自动延后至帧末通知，杜绝 build 期 `setState`。
class CouplePresencePillController extends ChangeNotifier {
  bool _isExpanded = false;
  bool _disposed = false;
  Object? _owner;
  VoidCallback? _collapseCallback;

  bool get isExpanded => _isExpanded;

  /// 请求收起当前展开的双人状态卡片。
  void collapse() {
    if (_disposed) return;
    _collapseCallback?.call();
  }

  void _attach(
    Object owner,
    VoidCallback onCollapse, {
    required bool expanded,
  }) {
    if (_disposed) return;
    _owner = owner;
    _collapseCallback = onCollapse;
    _setExpanded(expanded);
  }

  void _detach(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _collapseCallback = null;
    _setExpanded(false);
  }

  void _setExpanded(bool value) {
    if (_disposed || _isExpanded == value) return;
    _isExpanded = value;
    final SchedulerPhase phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.transientCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && _isExpanded == value) {
          notifyListeners();
        }
      });
    } else {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _owner = null;
    _collapseCallback = null;
    super.dispose();
  }
}

/// 将无界弹簧动画安全钳制为 `[0.0, 1.0]` 透明度供 `FadeTransition` 直接消费。
class _ClampedOpacityAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _ClampedOpacityAnimation(this.parent, {this.start = 0.0});

  @override
  final Animation<double> parent;
  final double start;

  @override
  double get value {
    final double raw = parent.value;
    if (start <= 0.0) {
      return raw.clamp(0.0, 1.0);
    }
    return ((raw - start) / (1.0 - start)).clamp(0.0, 1.0);
  }
}

/// 将单次脉冲动画映射为 `[0.0, 0.45]` 透明度：静止态（0.0 / 1.0）严格为 0.0，避免残留常驻光晕。
class _PulseHaloOpacityAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _PulseHaloOpacityAnimation(this.parent);

  @override
  final Animation<double> parent;

  @override
  double get value {
    final double p = parent.value;
    if (p <= 0.001 || p >= 0.999) return 0.0;
    return (1.0 - p) * 0.45;
  }
}

/// V11.3~V11.7 双人灵动弹性在线与动态胶囊：
/// - 单人未配对态由外层轻量守卫直接返回 `SizedBox.shrink()`（0px 零侵入、0 Ticker / 0 AnimationController）；
/// - 100% 绑定 `CoupleSpaceStore` 真实成员、设备、实时在线态、同屏共看、最新动态与同步通道；
/// - 亮暗全主题统一消费 `glassFillElevated` 柔光浮卡体系，零实时高斯模糊滤镜；
/// - 完整覆盖手机竖屏、手机横屏、平板竖屏、平板横屏 4 种响应式落位。
class CouplePresenceBouncyPill extends StatelessWidget {
  const CouplePresenceBouncyPill({
    super.key,
    required this.theme,
    required this.coupleSpaceStore,
    this.mode = CouplePresencePresentationMode.inlineExpand,
    this.controller,
    this.albumTitleResolver,
    this.onCoViewTap,
    this.onOpenActivityFeed,
    this.onOpenCoupleSpace,
  });

  final AdaptivePhotoTheme theme;
  final CoupleSpaceStore? coupleSpaceStore;
  final CouplePresencePresentationMode mode;

  /// 可选外部折叠控制器（供首页 `PopScope` 监听与收起浮卡）。
  final CouplePresencePillController? controller;

  /// 将 `CoViewState.activeAlbumId` 真实解析为本地相册标题。
  final String? Function(String albumId)? albumTitleResolver;

  /// 点击「同屏共看」或同屏邀请「加入同屏」回调。
  final VoidCallback? onCoViewTap;

  /// 点击「查看同框动态」回调。
  final VoidCallback? onOpenActivityFeed;

  /// 点击「进入双人空间」回调。
  final VoidCallback? onOpenCoupleSpace;

  @override
  Widget build(BuildContext context) {
    final CoupleSpaceStore? store = coupleSpaceStore;
    if (store == null) {
      return const SizedBox.shrink();
    }
    return _PairedPresenceGuard(
      store: store,
      theme: theme,
      mode: mode,
      controller: controller,
      albumTitleResolver: albumTitleResolver,
      onCoViewTap: onCoViewTap,
      onOpenActivityFeed: onOpenActivityFeed,
      onOpenCoupleSpace: onOpenCoupleSpace,
    );
  }
}

/// 外层轻量配对守卫：仅监听 `store.isPaired` 布尔切换，单人态绝不分配任何 Ticker / AnimationController，
/// 且配对态心跳刷新不会引起外层冗余重建。
class _PairedPresenceGuard extends StatefulWidget {
  const _PairedPresenceGuard({
    required this.store,
    required this.theme,
    required this.mode,
    required this.controller,
    required this.albumTitleResolver,
    required this.onCoViewTap,
    required this.onOpenActivityFeed,
    required this.onOpenCoupleSpace,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final CouplePresencePresentationMode mode;
  final CouplePresencePillController? controller;
  final String? Function(String albumId)? albumTitleResolver;
  final VoidCallback? onCoViewTap;
  final VoidCallback? onOpenActivityFeed;
  final VoidCallback? onOpenCoupleSpace;

  @override
  State<_PairedPresenceGuard> createState() => _PairedPresenceGuardState();
}

class _PairedPresenceGuardState extends State<_PairedPresenceGuard> {
  late bool _isPaired;

  @override
  void initState() {
    super.initState();
    _isPaired = widget.store.isPaired;
    widget.store.addListener(_onStoreChanged);
  }

  @override
  void didUpdateWidget(covariant _PairedPresenceGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      oldWidget.store.removeListener(_onStoreChanged);
      widget.store.addListener(_onStoreChanged);
      _isPaired = widget.store.isPaired;
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    if (!mounted) return;
    final bool nextPaired = widget.store.isPaired;
    if (nextPaired != _isPaired) {
      setState(() => _isPaired = nextPaired);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isPaired) {
      return const SizedBox.shrink();
    }
    return _PairedPresenceBouncyPill(
      theme: widget.theme,
      coupleSpaceStore: widget.store,
      mode: widget.mode,
      controller: widget.controller,
      albumTitleResolver: widget.albumTitleResolver,
      onCoViewTap: widget.onCoViewTap,
      onOpenActivityFeed: widget.onOpenActivityFeed,
      onOpenCoupleSpace: widget.onOpenCoupleSpace,
    );
  }
}

class _PairedPresenceBouncyPill extends StatefulWidget {
  const _PairedPresenceBouncyPill({
    required this.theme,
    required this.coupleSpaceStore,
    required this.mode,
    required this.controller,
    required this.albumTitleResolver,
    required this.onCoViewTap,
    required this.onOpenActivityFeed,
    required this.onOpenCoupleSpace,
  });

  final AdaptivePhotoTheme theme;
  final CoupleSpaceStore coupleSpaceStore;
  final CouplePresencePresentationMode mode;
  final CouplePresencePillController? controller;
  final String? Function(String albumId)? albumTitleResolver;
  final VoidCallback? onCoViewTap;
  final VoidCallback? onOpenActivityFeed;
  final VoidCallback? onOpenCoupleSpace;

  @override
  State<_PairedPresenceBouncyPill> createState() =>
      _PairedPresenceBouncyPillState();
}

class _PairedPresenceBouncyPillState extends State<_PairedPresenceBouncyPill>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // 临界阻尼弹簧（2 * sqrt(360) ≈ 37.95），顺滑干脆且消除 .clamp(0, 1) 尾段过冲空转。
  static const SpringDescription _expandSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 38.0,
  );
  static const Duration _actionDebounceWindow = Duration(milliseconds: 350);

  final GlobalKey _triggerKey = GlobalKey(
    debugLabel: 'couple_presence_pill_trigger',
  );
  final LayerLink _layerLink = LayerLink();
  final OverlayPortalController _overlayCtrl = OverlayPortalController();
  late final AnimationController _expandCtrl;
  late final AnimationController _pulseCtrl;
  late final Animation<double> _inlineFadeAnim;
  late final Animation<double> _popoverFadeAnim;
  late final Animation<double> _pulseScaleAnim;
  late final Animation<double> _pulseOpacityAnim;

  late _PresenceSnapshot _snapshot;
  bool _expanded = false;
  bool _lastPartnerOnline = false;
  bool _reduceMotion = false;
  double? _cachedTriggerBottomY;
  bool _actionCooldown = false;
  Timer? _actionCooldownTimer;
  String _lastCoViewKey = '';

  bool get _usesOverlay =>
      widget.mode != CouplePresencePresentationMode.inlineExpand;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _expandCtrl = AnimationController.unbounded(vsync: this, value: 0.0);
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
      value: 0.0,
    );
    _inlineFadeAnim = _ClampedOpacityAnimation(_expandCtrl, start: 0.12);
    _popoverFadeAnim = _ClampedOpacityAnimation(_expandCtrl, start: 0.0);
    _pulseScaleAnim = Tween<double>(begin: 1.0, end: 1.9).animate(_pulseCtrl);
    _pulseOpacityAnim = _PulseHaloOpacityAnimation(_pulseCtrl);
    _snapshot = _buildSnapshot(widget.coupleSpaceStore);
    _lastPartnerOnline = _snapshot.partnerOnline;
    _lastCoViewKey = _coViewSignature(widget.coupleSpaceStore.coViewState);
    widget.controller?._attach(this, _collapse, expanded: _expanded);
    widget.coupleSpaceStore.addListener(_onStoreChanged);
    widget.coupleSpaceStore.transferQueueListenable.addListener(_onStoreChanged);
    TopDynamicStatusCoordinator.instance.activeKindListenable.addListener(
      _onTopDynamicStatusChanged,
    );
  }

  void _onTopDynamicStatusChanged() {
    if (!mounted || !widget.coupleSpaceStore.isPaired) return;
    final _PresenceSnapshot nextSnap = _buildSnapshot(widget.coupleSpaceStore);
    if (nextSnap != _snapshot) {
      setState(() => _snapshot = nextSnap);
    }
  }

  static String _coViewSignature(CoViewState? state) {
    if (state == null) return '';
    return '${state.sessionId}|${state.activeAlbumId}|${state.activePhotoId}|${state.leaderDeviceId}';
  }

  void _resetActionCooldown() {
    _actionCooldownTimer?.cancel();
    _actionCooldownTimer = null;
    _actionCooldown = false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool nextReduce = AppMotion.reduceMotionOf(context);
    if (nextReduce != _reduceMotion) {
      _reduceMotion = nextReduce;
      if (_reduceMotion) {
        if (_pulseCtrl.isAnimating || _pulseCtrl.value != 0.0) {
          _pulseCtrl.stop();
          _pulseCtrl.value = 0.0;
        }
        if (_expandCtrl.isAnimating) {
          _expandCtrl.stop();
          _expandCtrl.value = _expanded ? 1.0 : 0.0;
          if (!_expanded && _overlayCtrl.isShowing) {
            _hideOverlaySafely();
          }
        }
      }
    }
    final bool tickerEnabled = TickerMode.valuesOf(context).enabled;
    final bool routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if ((!tickerEnabled || !routeCurrent) &&
        (_expanded || _overlayCtrl.isShowing)) {
      _collapseImmediate(deferOverlayHide: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state != AppLifecycleState.resumed &&
        (_expanded || _overlayCtrl.isShowing || _pulseCtrl.isAnimating)) {
      _collapseImmediate(deferOverlayHide: false);
    }
  }

  @override
  void didUpdateWidget(covariant _PairedPresenceBouncyPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this, _collapse, expanded: _expanded);
    }
    if (!identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      oldWidget.coupleSpaceStore.removeListener(_onStoreChanged);
      oldWidget.coupleSpaceStore.transferQueueListenable.removeListener(
        _onStoreChanged,
      );
      widget.coupleSpaceStore.addListener(_onStoreChanged);
      widget.coupleSpaceStore.transferQueueListenable.addListener(
        _onStoreChanged,
      );
    }
    final bool isPaired = widget.coupleSpaceStore.isPaired;
    if (!isPaired || oldWidget.mode != widget.mode) {
      _collapseImmediate(deferOverlayHide: true);
    }
    _snapshot = _buildSnapshot(widget.coupleSpaceStore);
    _lastPartnerOnline = _snapshot.partnerOnline;
    final String nextCoViewKey = _coViewSignature(
      widget.coupleSpaceStore.coViewState,
    );
    if (nextCoViewKey != _lastCoViewKey) {
      _lastCoViewKey = nextCoViewKey;
      _resetActionCooldown();
    }
  }

  @override
  void dispose() {
    _resetActionCooldown();
    WidgetsBinding.instance.removeObserver(this);
    TopDynamicStatusCoordinator.instance.activeKindListenable.removeListener(
      _onTopDynamicStatusChanged,
    );
    widget.controller?._detach(this);
    widget.coupleSpaceStore.transferQueueListenable.removeListener(
      _onStoreChanged,
    );
    widget.coupleSpaceStore.removeListener(_onStoreChanged);
    _expandCtrl.dispose();
    _pulseCtrl.dispose();
    super.dispose();
  }

  bool _computePartnerOnline(CoupleSpaceStore store) {
    if (!store.isPaired) return false;
    // P2-1: 仅实时通道已连上对端才显示伴侣在线，严防冷启离线陈旧设备态误报在线。
    return store.hasLiveConnectedPeer;
  }

  void _onStoreChanged() {
    if (!mounted) return;
    final CoupleSpaceStore store = widget.coupleSpaceStore;
    final String nextCoViewKey = _coViewSignature(store.coViewState);
    if (nextCoViewKey != _lastCoViewKey) {
      _lastCoViewKey = nextCoViewKey;
      _resetActionCooldown();
    }
    if (!store.isPaired) {
      _collapseImmediate(deferOverlayHide: true);
      _lastPartnerOnline = false;
      return;
    }
    final _PresenceSnapshot nextSnap = _buildSnapshot(store);
    final bool onlineNow = nextSnap.partnerOnline;
    if (onlineNow && !_lastPartnerOnline && !_reduceMotion) {
      _pulseCtrl.forward(from: 0.0);
    } else if (!onlineNow && (_pulseCtrl.isAnimating || _pulseCtrl.value != 0.0)) {
      _pulseCtrl.stop();
      _pulseCtrl.value = 0.0;
    }
    _lastPartnerOnline = onlineNow;
    if (nextSnap != _snapshot) {
      setState(() => _snapshot = nextSnap);
    }
  }

  double? _measureTriggerBottomY() {
    final RenderObject? ro = _triggerKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize || !ro.attached) return null;
    final Offset bottom = ro.localToGlobal(Offset(0.0, ro.size.height));
    if (!bottom.dy.isFinite) return null;
    return bottom.dy;
  }

  void _toggleExpanded() {
    V3HapticsBridge.trigger('light_tap');
    if (_expanded) {
      _collapse();
    } else {
      _expand();
    }
  }

  void _expand() {
    if (!mounted || _expanded) return;
    _cachedTriggerBottomY = _measureTriggerBottomY();
    final bool reduceMotion = _reduceMotion;
    setState(() => _expanded = true);
    widget.controller?._setExpanded(true);
    if (_usesOverlay && !_overlayCtrl.isShowing) {
      _overlayCtrl.show();
    }
    if (reduceMotion) {
      _expandCtrl.stop();
      _expandCtrl.value = 1.0;
    } else {
      final double current = _expandCtrl.value.clamp(0.0, 1.0);
      final double velocity = _expandCtrl.velocity.clamp(-4.0, 4.0);
      _expandCtrl.animateWith(
        SpringSimulation(_expandSpring, current, 1.0, velocity),
      );
    }
  }

  void _collapse() {
    if (!mounted) return;
    if (!_expanded && !_overlayCtrl.isShowing) return;
    final bool reduceMotion = _reduceMotion;
    setState(() => _expanded = false);
    widget.controller?._setExpanded(false);
    if (reduceMotion || !TickerMode.valuesOf(context).enabled) {
      _expandCtrl.stop();
      _expandCtrl.value = 0.0;
      _hideOverlaySafely();
      return;
    }
    _expandCtrl
        .animateTo(
          0.0,
          duration: const Duration(milliseconds: 190),
          curve: Curves.easeOutCubic,
        )
        .whenComplete(() {
          if (!mounted) return;
          if (!_expanded && _overlayCtrl.isShowing) {
            _hideOverlaySafely();
          }
        });
  }

  void _collapseImmediate({bool deferOverlayHide = false}) {
    _expanded = false;
    _expandCtrl.stop();
    _expandCtrl.value = 0.0;
    _pulseCtrl.stop();
    _pulseCtrl.value = 0.0;
    widget.controller?._setExpanded(false);
    if (_overlayCtrl.isShowing) {
      if (deferOverlayHide) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_expanded && _overlayCtrl.isShowing) {
            _overlayCtrl.hide();
          }
        });
      } else {
        _hideOverlaySafely();
      }
    }
  }

  void _hideOverlaySafely() {
    if (!_overlayCtrl.isShowing) return;
    final SchedulerPhase phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.transientCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_expanded && _overlayCtrl.isShowing) {
          _overlayCtrl.hide();
        }
      });
    } else {
      _overlayCtrl.hide();
    }
  }

  void _runActionAndCollapse(
    VoidCallback? action, {
    required bool requireExpanded,
  }) {
    if (!mounted || action == null) return;
    if (requireExpanded && !_expanded) return;
    if (_actionCooldown) return;
    _actionCooldown = true;
    _actionCooldownTimer?.cancel();
    _actionCooldownTimer = Timer(_actionDebounceWindow, () {
      _actionCooldown = false;
      _actionCooldownTimer = null;
    });
    if (_usesOverlay) {
      _collapseImmediate(deferOverlayHide: false);
    } else if (_expanded) {
      _collapse();
    }
    action.call();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.coupleSpaceStore.isPaired) {
      return const SizedBox.shrink();
    }
    final _PresenceSnapshot snap = _snapshot;
    final _IslandPalette palette = _IslandPalette.fromTheme(widget.theme);
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);

    final Widget body = switch (widget.mode) {
      CouplePresencePresentationMode.inlineExpand => _buildInlinePill(
        context: context,
        snap: snap,
        palette: palette,
        windowSpec: windowSpec,
      ),
      CouplePresencePresentationMode.compactOverlayBelow =>
        _buildCompactOverlayTrigger(
          context: context,
          snap: snap,
          palette: palette,
        ),
      CouplePresencePresentationMode.headerSlotPopover =>
        _buildHeaderSlotTrigger(
          context: context,
          snap: snap,
          palette: palette,
        ),
    };

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.35,
      child: body,
    );
  }

  _PresenceSnapshot _buildSnapshot(CoupleSpaceStore store) {
    final CoupleSpace space = store.space;
    final CoupleMember? me = space.me;
    final CoupleMember? partner = space.partner;

    final String myName = _cleanName(me?.displayName, fallback: '我');
    final String partnerName = _resolvePartnerName(partner, myName: myName);

    final String? savedMySwatch =
        store.savedTransportMeta['myMorandiSwatchId'] as String?;
    final MemberMorandiColor myColor = MemberMorandiColor.resolveForMember(
      me,
      preferredSwatchId: savedMySwatch,
    );
    final MemberMorandiColor partnerColor = MemberMorandiColor.resolveForMember(
      partner,
      avoid: myColor,
    );

    final bool partnerOnline = _computePartnerOnline(store);

    final CoViewState? coView = store.coViewState;
    final bool hasActiveCoView =
        coView != null &&
        coView.isFollowing &&
        coView.activePhotoId.isNotEmpty;
    final bool rawPartnerCoViewInvite =
        hasActiveCoView && coView.leaderDeviceId != store.myDeviceId;
    final bool hasPartnerCoViewInvite =
        TopDynamicStatusCoordinator.canShowCoViewInvite(
          toastVisible: GlassToast.isVisibleNotifier.value,
          importVisible: BackgroundImportCoordinator.instance.state.isVisible,
          hasInvite: rawPartnerCoViewInvite,
        );

    String? coViewAlbumTitle;
    if (hasActiveCoView && coView.activeAlbumId.isNotEmpty) {
      final resolved = widget.albumTitleResolver?.call(coView.activeAlbumId);
      if (resolved != null && resolved.trim().isNotEmpty) {
        coViewAlbumTitle = resolved.trim();
      } else {
        final metaTitle = space.albumMetas[coView.activeAlbumId]?.title.trim();
        if (metaTitle != null && metaTitle.isNotEmpty) {
          coViewAlbumTitle = metaTitle;
        }
      }
    }

    final List<CoupleActivityEvent> activities = store.aggregatedActivities;
    CoupleActivityEvent? latestActivity;
    for (final event in activities) {
      if (partner != null && event.actorMemberId == partner.memberId) {
        latestActivity = event;
        break;
      }
    }
    latestActivity ??= activities.isNotEmpty ? activities.first : null;

    final int pendingOps = store.pendingOfflineOpCount;
    final int unreadActivities = store.unreadActivityCount;

    final String headline;
    if (hasPartnerCoViewInvite) {
      headline = coViewAlbumTitle != null
          ? '$partnerName 邀请你同屏翻看《$coViewAlbumTitle》'
          : '$partnerName 邀请你一起翻相册';
    } else if (latestActivity != null) {
      final String actorName =
          partner != null && latestActivity.actorMemberId == partner.memberId
          ? partnerName
          : myName;
      final String body = latestActivity.summaryText.trim().isNotEmpty
          ? latestActivity.summaryText.trim()
          : latestActivity.kind.label;
      headline = '$actorName $body';
    } else if (partnerOnline) {
      headline = '$partnerName 正在线 · 双人空间已连线';
    } else {
      headline = '$partnerName · 双人共管空间';
    }

    final SyncTransferQueueSnapshot transferQueue =
        store.transferQueueListenable.value;

    final String subline;
    if (transferQueue.isActive) {
      final speed = transferQueue.formattedSpeedLabel;
      subline = speed.isNotEmpty
          ? '传图中 ${transferQueue.formattedProgressLabel} · $speed'
          : '正在传图 ${transferQueue.formattedProgressLabel}';
    } else if (transferQueue.hasFailures) {
      subline = '${transferQueue.failedCount} 张传输失败 · 点右侧重试';
    } else if (pendingOps > 0) {
      subline = partnerOnline
          ? '已连线 · 正在同步 $pendingOps 项'
          : '待同步 $pendingOps 项 · 连同 Wi-Fi 自动传';
    } else if (partnerOnline) {
      subline = '已连线 · 自动加密同步';
    } else {
      subline = '等待同 Wi-Fi 自动连线';
    }

    final SyncDevice? partnerDevice = _pickPrimaryDevice(
      partner?.devices ?? const <SyncDevice>[],
      preferCurrent: false,
    );
    final SyncDevice? myDevice =
        me?.findDevice(store.myDeviceId) ??
        _pickPrimaryDevice(
          me?.devices ?? const <SyncDevice>[],
          preferCurrent: true,
        );

    final String partnerDeviceTitle =
        (partnerDevice?.deviceName.trim().isNotEmpty == true)
        ? partnerDevice!.deviceName.trim()
        : '$partnerName的${(partnerDevice?.formFactor ?? DeviceFormFactor.phone).label}';
    final DeviceFormFactor partnerFormFactor =
        partnerDevice?.formFactor ?? DeviceFormFactor.phone;

    final String partnerDeviceStatus;
    if (hasPartnerCoViewInvite && coViewAlbumTitle != null) {
      partnerDeviceStatus = partnerOnline
          ? '在线 · 正在翻看《$coViewAlbumTitle》'
          : '正在翻看《$coViewAlbumTitle》';
    } else if (hasPartnerCoViewInvite) {
      partnerDeviceStatus = partnerOnline
          ? '在线 · 邀请你加入同屏共看'
          : '邀请你加入同屏共看';
    } else if (partnerOnline) {
      partnerDeviceStatus = '已连线 · 实时加密同步';
    } else {
      partnerDeviceStatus = '待机中 · 同 Wi-Fi 自动连线';
    }

    final String myDeviceTitle =
        (myDevice?.deviceName.trim().isNotEmpty == true)
        ? myDevice!.deviceName.trim()
        : '我的${(myDevice?.formFactor ?? DeviceFormFactor.phone).label}';
    final DeviceFormFactor myFormFactor =
        myDevice?.formFactor ?? DeviceFormFactor.phone;

    final String myDeviceStatus;
    if (pendingOps > 0) {
      myDeviceStatus = '待同步 $pendingOps 项 · 连线后自动补发';
    } else if (partnerOnline) {
      myDeviceStatus = '已同步 · 已加密连接';
    } else {
      myDeviceStatus = '本机待机 · ${space.bandwidthPolicy.label}';
    }

    final String headerChipText;
    if (hasPartnerCoViewInvite) {
      headerChipText = '$partnerName · 邀你同屏';
    } else if (transferQueue.isActive) {
      headerChipText = '传图 ${transferQueue.formattedProgressLabel}';
    } else if (transferQueue.hasFailures) {
      headerChipText = '${transferQueue.failedCount} 失败';
    } else if (partnerOnline) {
      headerChipText = '$partnerName 在线';
    } else if (pendingOps > 0) {
      headerChipText = '待同步 $pendingOps';
    } else {
      headerChipText = '$partnerName · 待连线';
    }

    return _PresenceSnapshot(
      myInitial: _firstGlyph(myName, fallback: '我'),
      partnerInitial: partnerName == 'Ta'
          ? 'Ta'
          : _firstGlyph(partnerName, fallback: 'Ta'),
      myColor: myColor.color,
      partnerColor: partnerColor.color,
      partnerName: partnerName,
      partnerOnline: partnerOnline,
      hasActiveCoView: hasActiveCoView,
      hasPartnerCoViewInvite: hasPartnerCoViewInvite,
      headline: headline,
      subline: subline,
      headerChipText: headerChipText,
      partnerDeviceTitle: partnerDeviceTitle,
      partnerDeviceFormFactor: partnerFormFactor,
      partnerDeviceStatus: partnerDeviceStatus,
      myDeviceTitle: myDeviceTitle,
      myDeviceFormFactor: myFormFactor,
      myDeviceStatus: myDeviceStatus,
      unreadActivities: unreadActivities,
      pendingOps: pendingOps,
      transferQueue: transferQueue,
    );
  }

  static String _cleanName(String? raw, {required String fallback}) {
    final trimmed = raw?.trim() ?? '';
    return trimmed.isEmpty ? fallback : trimmed;
  }

  static String _resolvePartnerName(
    CoupleMember? partner, {
    required String myName,
  }) {
    final String raw = partner?.displayName.trim() ?? '';
    if (raw.isEmpty || (raw == '我' && myName == '我')) {
      if (partner != null) {
        for (final dev in partner.devices) {
          final devName = dev.deviceName.trim();
          if (devName.isNotEmpty &&
              devName != '我的手机' &&
              devName != '我的平板' &&
              devName != '我的设备' &&
              devName != '我的横屏平板') {
            return devName;
          }
        }
      }
      return 'Ta';
    }
    return raw;
  }

  static String _firstGlyph(String name, {required String fallback}) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return fallback;
    return trimmed.characters.first;
  }

  static SyncDevice? _pickPrimaryDevice(
    List<SyncDevice> devices, {
    required bool preferCurrent,
  }) {
    if (devices.isEmpty) return null;
    if (preferCurrent) {
      for (final d in devices) {
        if (d.isCurrentDevice) return d;
      }
    }
    for (final d in devices) {
      if (d.isOnline) return d;
    }
    SyncDevice latest = devices.first;
    for (final d in devices.skip(1)) {
      if (d.lastSeenAtMs > latest.lastSeenAtMs) {
        latest = d;
      }
    }
    return latest;
  }

  /// 手机竖屏 / 平板竖屏：原地弹簧展开悬浮岛。
  Widget _buildInlinePill({
    required BuildContext context,
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required AppWindowSpec windowSpec,
  }) {
    final double hPad = windowSpec.horizontalPadding;
    final double radius = widget.theme.pack.dockRadius.clamp(22.0, 26.0);

    Widget island = _wrapIslandSurface(
      radius: radius,
      palette: palette,
      // inlineExpand 展开动画期高度每帧变化，采用轻量化顶部高光边，避免 OpticalRimOverlay 每帧新建 Path/Shader。
      useOpticalRim: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildFullHeaderRow(
            snap: snap,
            palette: palette,
            compactHeader: false,
          ),
          AnimatedBuilder(
            animation: _expandCtrl,
            builder: (context, child) {
              final double factor = _expandCtrl.value.clamp(0.0, 1.0);
              if (factor <= 0.001 && !_expanded) {
                return const SizedBox.shrink();
              }
              return ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: factor,
                  child: IgnorePointer(
                    ignoring: !_expanded,
                    child: child,
                  ),
                ),
              );
            },
            child: FadeTransition(
              opacity: _inlineFadeAnim,
              child: RepaintBoundary(
                child: KeyedSubtree(
                  key: const Key('couple_presence_expanded_card'),
                  child: _buildExpandedBody(
                    snap: snap,
                    palette: palette,
                    compact: false,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    if (snap.hasPartnerCoViewInvite) {
      island = KeyedSubtree(
        key: const Key('home_co_view_invite_banner'),
        child: island,
      );
    }

    final Widget bounded = windowSpec.isTabletDevice
        ? Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380.0),
              child: island,
            ),
          )
        : island;

    return Padding(
      key: const Key('couple_presence_bouncy_pill'),
      padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 6),
      child: RepaintBoundary(child: bounded),
    );
  }

  /// 手机横屏 / 矮视口：收起态超紧凑单行居中胶囊，点击通过 OverlayPortal 向下浮出限宽 420dp 状态卡，
  /// 高度按触发器真实底边位置与底部安全区实时计算，绝不裁出屏外。
  Widget _buildCompactOverlayTrigger({
    required BuildContext context,
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
  }) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double bottomSafe = MediaQuery.paddingOf(context).bottom;
    final double maxTriggerWidth = math.min(420.0, screenSize.width - 32.0);
    const double radius = 20.0;

    Widget triggerBody = _wrapIslandSurface(
      radius: radius,
      palette: palette,
      compactShadow: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: _buildCompactSingleLineHeader(
          snap: snap,
          palette: palette,
          minHeight: 44.0,
        ),
      ),
    );

    if (snap.hasPartnerCoViewInvite) {
      triggerBody = KeyedSubtree(
        key: const Key('home_co_view_invite_banner'),
        child: triggerBody,
      );
    }

    return Padding(
      key: const Key('couple_presence_bouncy_pill'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 2),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxTriggerWidth),
          child: OverlayPortal(
            controller: _overlayCtrl,
            overlayChildBuilder: (overlayCtx) => _buildOverlayPopover(
              context: overlayCtx,
              snap: snap,
              palette: palette,
              targetAnchor: Alignment.bottomCenter,
              followerAnchor: Alignment.topCenter,
              maxWidth: math.min(420.0, screenSize.width - 32.0),
              nominalMaxHeight: 220.0,
              screenSize: screenSize,
              bottomSafe: bottomSafe,
              compactBody: true,
            ),
            child: CompositedTransformTarget(
              key: _triggerKey,
              link: _layerLink,
              child: RepaintBoundary(child: triggerBody),
            ),
          ),
        ),
      ),
    );
  }

  /// 平板横屏：嵌入 40dp 轻顶栏右侧槽位（视觉胶囊严格 <= 30dp，外包 40dp 透明触摸热区且不拉高顶栏），
  /// 点击在右上角向下浮出 maxWidth 360dp 状态卡。
  Widget _buildHeaderSlotTrigger({
    required BuildContext context,
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
  }) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double bottomSafe = MediaQuery.paddingOf(context).bottom;
    Widget triggerBody = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: 40.0,
          maxHeight: 40.0,
          maxWidth: 220.0,
        ),
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Positioned(
              left: 0,
              right: 0,
              top: 5.0,
              bottom: 5.0,
              child: IgnorePointer(
                child: KeyedSubtree(
                  key: const Key('couple_presence_bouncy_pill'),
                  child: _wrapIslandSurface(
                    radius: 999.0,
                    palette: palette,
                    compactShadow: true,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8.0),
              child: _buildHeaderChipContent(snap: snap, palette: palette),
            ),
          ],
        ),
      ),
    );

    if (snap.hasPartnerCoViewInvite) {
      triggerBody = KeyedSubtree(
        key: const Key('home_co_view_invite_banner'),
        child: triggerBody,
      );
    }

    return OverlayPortal(
      controller: _overlayCtrl,
      overlayChildBuilder: (overlayCtx) => _buildOverlayPopover(
        context: overlayCtx,
        snap: snap,
        palette: palette,
        targetAnchor: Alignment.bottomRight,
        followerAnchor: Alignment.topRight,
        maxWidth: math.min(360.0, screenSize.width - 32.0),
        nominalMaxHeight: 340.0,
        screenSize: screenSize,
        bottomSafe: bottomSafe,
        compactBody: false,
        verticalOffset: 3.0,
      ),
      child: CompositedTransformTarget(
        key: _triggerKey,
        link: _layerLink,
        child: RepaintBoundary(child: triggerBody),
      ),
    );
  }

  Widget _buildOverlayPopover({
    required BuildContext context,
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required Alignment targetAnchor,
    required Alignment followerAnchor,
    required double maxWidth,
    required double nominalMaxHeight,
    required Size screenSize,
    required double bottomSafe,
    required bool compactBody,
    double verticalOffset = 8.0,
  }) {
    if (!_expanded && _expandCtrl.value <= 0.001) {
      return const SizedBox.shrink();
    }
    final double radius = widget.theme.pack.dockRadius.clamp(22.0, 26.0);
    final Alignment scaleAlignment = targetAnchor == Alignment.bottomRight
        ? Alignment.topRight
        : Alignment.topCenter;
    final AppWindowSpec spec = AppWindowSpec.of(context);
    final double minSafeLeft =
        (spec.useLeftNavRail &&
            widget.mode == CouplePresencePresentationMode.headerSlotPopover)
        ? 92.0
        : 16.0;
    final double maxSafeRight = screenSize.width - 16.0;
    final double clampedMaxWidth = math.max(
      220.0,
      math.min(maxWidth, maxSafeRight - minSafeLeft),
    );
    double horizontalShift = 0.0;
    double? anchorBottom = _cachedTriggerBottomY;
    final RenderObject? triggerObj = _triggerKey.currentContext
        ?.findRenderObject();
    if (triggerObj is RenderBox && triggerObj.hasSize && triggerObj.attached) {
      final Offset triggerOrigin = triggerObj.localToGlobal(Offset.zero);
      final double measuredBottom = triggerOrigin.dy + triggerObj.size.height;
      if (measuredBottom.isFinite) {
        anchorBottom = measuredBottom;
      }
      final double triggerLeft = triggerOrigin.dx;
      final double triggerRight = triggerOrigin.dx + triggerObj.size.width;
      final double triggerCenter = triggerOrigin.dx + triggerObj.size.width / 2;
      final double expectedLeft = targetAnchor == Alignment.bottomRight
          ? triggerRight - clampedMaxWidth
          : triggerCenter - clampedMaxWidth / 2;
      final double expectedRight = expectedLeft + clampedMaxWidth;
      if (expectedLeft < minSafeLeft) {
        horizontalShift = minSafeLeft - expectedLeft;
      } else if (expectedRight > maxSafeRight) {
        horizontalShift = maxSafeRight - expectedRight;
      }
      // 二次钳制，确保右偏校正不会反向压出右边界或左边界
      final double shiftedRight = expectedRight + horizontalShift;
      if (shiftedRight > maxSafeRight) {
        horizontalShift -= (shiftedRight - maxSafeRight);
      }
      final double shiftedLeft = expectedLeft + horizontalShift;
      if (shiftedLeft < minSafeLeft && triggerLeft >= minSafeLeft) {
        horizontalShift += (minSafeLeft - shiftedLeft);
      }
    }

    final double maxHeight = anchorBottom != null
        ? math.min(
            nominalMaxHeight,
            math.max(
              96.0,
              screenSize.height - bottomSafe - anchorBottom - verticalOffset - 10.0,
            ),
          )
        : math.min(
            nominalMaxHeight,
            math.max(120.0, screenSize.height - bottomSafe - 96.0),
          );

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.35,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: Semantics(
              button: true,
              excludeSemantics: true,
              label: '关闭双人状态浮卡',
              child: GestureDetector(
                key: const Key('presence_pill_overlay_barrier'),
                behavior: HitTestBehavior.opaque,
                onTap: _collapse,
                child: const SizedBox.expand(),
              ),
            ),
          ),
          CompositedTransformFollower(
            link: _layerLink,
            showWhenUnlinked: false,
            targetAnchor: targetAnchor,
            followerAnchor: followerAnchor,
            offset: Offset(horizontalShift, verticalOffset),
            child: IgnorePointer(
              ignoring: !_expanded,
              child: Material(
                type: MaterialType.transparency,
                child: FadeTransition(
                  opacity: _popoverFadeAnim,
                  child: AnimatedBuilder(
                    animation: _expandCtrl,
                    builder: (context, child) {
                      final double t = _expandCtrl.value.clamp(0.0, 1.0);
                      final double scale = 0.92 + 0.08 * t;
                      final double dy = (1.0 - t) * -8.0;
                      final Matrix4 matrix =
                          Matrix4.diagonal3Values(scale, scale, 1.0)
                            ..setTranslationRaw(0.0, dy, 0.0);
                      return Transform(
                        alignment: scaleAlignment,
                        transform: matrix,
                        child: child,
                      );
                    },
                    child: RepaintBoundary(
                      child: ConstrainedBox(
                        key: const Key('couple_presence_expanded_card'),
                        constraints: BoxConstraints(
                          maxWidth: clampedMaxWidth,
                          maxHeight: maxHeight,
                        ),
                        child: _wrapIslandSurface(
                          radius: radius,
                          palette: palette,
                          child: SingleChildScrollView(
                            physics: const BouncingScrollPhysics(),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                _buildFullHeaderRow(
                                  snap: snap,
                                  palette: palette,
                                  compactHeader: compactBody,
                                  isInsidePopover: true,
                                ),
                                _buildExpandedBody(
                                  snap: snap,
                                  palette: palette,
                                  compact: compactBody,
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
        ],
      ),
    );
  }

  Widget _wrapIslandSurface({
    required double radius,
    required _IslandPalette palette,
    required Widget child,
    bool compactShadow = false,
    bool useOpticalRim = true,
  }) {
    final pack = widget.theme.pack;
    final List<BoxShadow> shadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : widget.theme.opticalCardShadows(
            compact: compactShadow,
            elevation: compactShadow ? 0.85 : 1.15,
          );
    final Widget surface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        color: palette.background,
        border: Border.all(
          color: palette.borderColor,
          width: 0.7,
        ),
        boxShadow: shadows,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: useOpticalRim
            ? child
            : Stack(
                children: <Widget>[
                  child,
                  Positioned(
                    left: radius * 0.45,
                    right: radius * 0.45,
                    top: 0.7,
                    height: 0.65,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: <Color>[
                              const Color(0x00FFFFFF),
                              Colors.white.withValues(
                                alpha: widget.theme.isLight ? 0.14 : 0.12,
                              ),
                              const Color(0x00FFFFFF),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
    if (!useOpticalRim) {
      return surface;
    }
    return OpticalRimOverlay(
      theme: widget.theme,
      borderRadius: radius,
      inset: 0.7,
      strokeWidth: 0.65,
      child: surface,
    );
  }

  Widget _buildHeaderChipContent({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Flexible(
          child: Semantics(
            button: true,
            expanded: _expanded,
            excludeSemantics: true,
            label: _expanded
                ? '双人在线状态，${snap.headerChipText}，轻点收起详情'
                : '双人在线状态，${snap.headerChipText}，轻点展开详情',
            child: GestureDetector(
              key: const Key('presence_pill_toggle_btn'),
              behavior: HitTestBehavior.opaque,
              onTap: _toggleExpanded,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 40.0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    _buildDualAvatarBadge(
                      snap: snap,
                      palette: palette,
                      avatarSize: 20.0,
                      overlap: 6.0,
                      dotSize: 6.5,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        snap.headerChipText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: palette.primaryText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 3),
                    _buildChevronIcon(palette: palette, size: 15.0),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (snap.hasPartnerCoViewInvite && widget.onCoViewTap != null) ...<Widget>[
          const SizedBox(width: 6),
          _buildInlineJoinCoViewPill(
            palette: palette,
            compact: true,
            minHitHeight: 40.0,
            minHitWidth: 44.0,
          ),
        ] else if (snap.transferQueue.isActive ||
            snap.transferQueue.hasFailures) ...<Widget>[
          const SizedBox(width: 4),
          _buildInlineTransferQueuePill(
            snap: snap,
            palette: palette,
            compact: true,
            minHitHeight: 40.0,
            minHitWidth: 44.0,
          ),
        ],
      ],
    );
  }

  Widget _buildCompactSingleLineHeader({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required double minHeight,
  }) {
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            child: Semantics(
              button: true,
              expanded: _expanded,
              excludeSemantics: true,
              label: _expanded
                  ? '${snap.headline}，轻点收起双人动态'
                  : '${snap.headline}，轻点展开双人动态',
              child: GestureDetector(
                key: const Key('presence_pill_toggle_btn'),
                behavior: HitTestBehavior.opaque,
                onTap: _toggleExpanded,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: minHeight),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      _buildDualAvatarBadge(
                        snap: snap,
                        palette: palette,
                        avatarSize: 22.0,
                        overlap: 7.0,
                        dotSize: 7.0,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${snap.headline} · ${snap.subline}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            fontSize: 12.0,
                            fontWeight: FontWeight.w500,
                            color: palette.primaryText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      _buildChevronIcon(palette: palette, size: 16.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (snap.hasPartnerCoViewInvite && widget.onCoViewTap != null) ...<Widget>[
            const SizedBox(width: 8),
            _buildInlineJoinCoViewPill(
              palette: palette,
              compact: true,
              minHitHeight: minHeight,
              minHitWidth: 44.0,
            ),
          ] else if (snap.transferQueue.isActive ||
              snap.transferQueue.hasFailures) ...<Widget>[
            const SizedBox(width: 6),
            _buildInlineTransferQueuePill(
              snap: snap,
              palette: palette,
              compact: true,
              minHitHeight: minHeight,
              minHitWidth: 44.0,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFullHeaderRow({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required bool compactHeader,
    bool isInsidePopover = false,
  }) {
    final bool expandedVisual = isInsidePopover || _expanded;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        compactHeader ? 12 : 14,
        compactHeader ? 4 : 6,
        compactHeader ? 6 : 8,
        compactHeader ? 4 : 6,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            child: Semantics(
              button: true,
              expanded: expandedVisual,
              excludeSemantics: true,
              label: '${snap.headline}，${snap.subline}',
              child: GestureDetector(
                key: isInsidePopover ? null : const Key('presence_pill_toggle_btn'),
                behavior: HitTestBehavior.opaque,
                onTap: isInsidePopover ? _collapse : _toggleExpanded,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44.0),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2.0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: <Widget>[
                        _buildDualAvatarBadge(
                          snap: snap,
                          palette: palette,
                          avatarSize: compactHeader ? 26.0 : 30.0,
                          overlap: compactHeader ? 8.0 : 9.0,
                          dotSize: compactHeader ? 7.5 : 8.5,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                snap.headline,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  fontSize: compactHeader ? 13.0 : 13.8,
                                  height: 1.25,
                                  fontWeight: FontWeight.w600,
                                  color: palette.primaryText,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                snap.subline,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  fontSize: compactHeader ? 11.0 : 11.5,
                                  height: 1.25,
                                  color: palette.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!expandedVisual &&
              snap.hasPartnerCoViewInvite &&
              widget.onCoViewTap != null) ...<Widget>[
            const SizedBox(width: 6),
            _buildInlineJoinCoViewPill(
              palette: palette,
              compact: false,
              minHitHeight: 44.0,
              minHitWidth: 44.0,
            ),
          ] else if (!expandedVisual &&
              (snap.transferQueue.isActive ||
                  snap.transferQueue.hasFailures)) ...<Widget>[
            const SizedBox(width: 6),
            _buildInlineTransferQueuePill(
              snap: snap,
              palette: palette,
              compact: false,
              minHitHeight: 44.0,
              minHitWidth: 44.0,
            ),
          ],
          const SizedBox(width: 2),
          Semantics(
            button: true,
            expanded: expandedVisual,
            excludeSemantics: true,
            label: expandedVisual ? '收起双人动态卡片' : '展开双人动态卡片',
            child: GestureDetector(
              key: const Key('presence_pill_collapse_btn'),
              behavior: HitTestBehavior.opaque,
              onTap: isInsidePopover ? _collapse : _toggleExpanded,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: 44.0,
                  minHeight: 44.0,
                ),
                child: Center(
                  widthFactor: 1.0,
                  heightFactor: 1.0,
                  child: _buildChevronIcon(
                    palette: palette,
                    size: 18.0,
                    forceExpanded: isInsidePopover,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInlineJoinCoViewPill({
    required _IslandPalette palette,
    required bool compact,
    double minHitHeight = 44.0,
    double minHitWidth = 44.0,
  }) {
    return Semantics(
      button: true,
      enabled: widget.onCoViewTap != null,
      excludeSemantics: true,
      label: '加入同屏',
      child: SpringPressable(
        key: const Key('home_co_view_invite_join_btn'),
        onTap: widget.onCoViewTap == null
            ? null
            : () => _runActionAndCollapse(
                widget.onCoViewTap,
                requireExpanded: false,
              ),
        borderRadius: 999,
        rippleColor: widget.theme.accent,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: minHitWidth,
            minHeight: minHitHeight,
            maxWidth: compact ? 84.0 : 96.0,
          ),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8.0 : 10.0,
                vertical: compact ? 3.0 : 5.0,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: palette.ctaBg,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '加入同屏',
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.metaStyle(
                    fontSize: compact ? 10.5 : 11.2,
                    fontWeight: FontWeight.w600,
                    color: palette.ctaFg,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _openTransferQueueSheet() {
    unawaited(
      showSyncTransferQueueSheet(
        context,
        store: widget.coupleSpaceStore,
        theme: widget.theme,
      ),
    );
  }

  Widget _buildInlineTransferQueuePill({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required bool compact,
    double minHitHeight = 44.0,
    double minHitWidth = 44.0,
  }) {
    final queue = snap.transferQueue;
    final isFailureOnly = !queue.isActive && queue.hasFailures;
    final labelText = isFailureOnly ? '重试' : '明细';
    final semanticLabel = isFailureOnly
        ? '有 ${queue.failedCount} 张传输失败，点此打开传输队列重试'
        : '正在传图 ${queue.formattedProgressLabel}，点此打开传输队列明细';
    final Color chipBg = isFailureOnly
        ? widget.theme.accent.withValues(alpha: 0.16)
        : palette.secondaryButtonBg;
    final Color chipFg = isFailureOnly
        ? widget.theme.accent
        : palette.primaryText;
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: semanticLabel,
      child: SpringPressable(
        key: const Key('presence_pill_transfer_queue_btn'),
        onTap: _openTransferQueueSheet,
        borderRadius: 999,
        rippleColor: widget.theme.accent,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: minHitWidth,
            minHeight: minHitHeight,
            maxWidth: compact ? 76.0 : 88.0,
          ),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8.0 : 10.0,
                vertical: compact ? 3.0 : 5.0,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: chipBg,
                border: Border.all(
                  color: isFailureOnly
                      ? widget.theme.accent.withValues(alpha: 0.35)
                      : palette.secondaryButtonBorder,
                  width: 0.7,
                ),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  labelText,
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.metaStyle(
                    fontSize: compact ? 10.5 : 11.2,
                    fontWeight: FontWeight.w600,
                    color: chipFg,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildExpandedBody({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required bool compact,
  }) {
    final bool showCoViewBtn =
        (snap.partnerOnline || snap.hasActiveCoView) &&
        widget.onCoViewTap != null;
    final double hPad = compact ? 12.0 : 14.0;
    final double rowGap = compact ? 8.0 : 12.0;

    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, compact ? 8 : 11),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(height: 0.65, color: palette.dividerColor),
          SizedBox(height: compact ? 8 : 11),
          _buildDeviceStatusRow(
            icon: _iconForFormFactor(snap.partnerDeviceFormFactor),
            title: snap.partnerDeviceTitle,
            status: snap.partnerDeviceStatus,
            onlineDotColor: snap.partnerOnline
                ? palette.onlineDotColor
                : palette.offlineDotColor,
            showStatusDot: true,
            palette: palette,
            compact: compact,
            trailing: showCoViewBtn
                ? Semantics(
                    button: true,
                    enabled: widget.onCoViewTap != null,
                    excludeSemantics: true,
                    label: '同屏共看',
                    child: SpringPressable(
                      key: const Key('presence_pill_coview_btn'),
                      onTap: () => _runActionAndCollapse(
                        widget.onCoViewTap,
                        requireExpanded: true,
                      ),
                      borderRadius: 999,
                      rippleColor: widget.theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44.0,
                          minHeight: 44.0,
                          maxWidth: 108.0,
                        ),
                        child: Center(
                          widthFactor: 1.0,
                          heightFactor: 1.0,
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: compact ? 11.0 : 13.0,
                              vertical: compact ? 6.0 : 7.5,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: palette.ctaBg,
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '同屏共看',
                                maxLines: 1,
                                softWrap: false,
                                style: ThemeTypography.metaStyle(
                                  fontSize: compact ? 11.5 : 12.2,
                                  fontWeight: FontWeight.w600,
                                  color: palette.ctaFg,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                : null,
          ),
          SizedBox(height: rowGap),
          _buildDeviceStatusRow(
            icon: _iconForFormFactor(snap.myDeviceFormFactor),
            title: snap.myDeviceTitle,
            status: snap.myDeviceStatus,
            onlineDotColor: null,
            showStatusDot: false,
            palette: palette,
            compact: compact,
          ),
          SizedBox(height: compact ? 6 : 10),
          Row(
            children: <Widget>[
              Expanded(
                child: _buildFooterActionButton(
                  buttonKey: const Key('presence_pill_feed_btn'),
                  label: snap.unreadActivities > 0
                      ? '同框动态 (${snap.unreadActivities > 99 ? '99+' : snap.unreadActivities})'
                      : '查看同框动态',
                  palette: palette,
                  compact: compact,
                  onTap: widget.onOpenActivityFeed == null
                      ? null
                      : () => _runActionAndCollapse(
                          widget.onOpenActivityFeed,
                          requireExpanded: true,
                        ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: _buildFooterActionButton(
                  buttonKey: const Key('presence_pill_space_btn'),
                  label: '进入双人空间',
                  palette: palette,
                  compact: compact,
                  onTap: widget.onOpenCoupleSpace == null
                      ? null
                      : () => _runActionAndCollapse(
                          widget.onOpenCoupleSpace,
                          requireExpanded: true,
                        ),
                ),
              ),
            ],
          ),
          if (snap.transferQueue.hasItems) ...<Widget>[
            SizedBox(height: compact ? 6 : 8),
            _buildFooterActionButton(
              buttonKey: const Key('presence_pill_expanded_queue_btn'),
              label: snap.transferQueue.isActive
                  ? '查看传图队列 (${snap.transferQueue.formattedProgressLabel})'
                  : (snap.transferQueue.hasFailures
                        ? '重传失败照片 (${snap.transferQueue.failedCount})'
                        : '查看传输记录 (${snap.transferQueue.formattedProgressLabel})'),
              palette: palette,
              compact: compact,
              onTap: () => _runActionAndCollapse(
                _openTransferQueueSheet,
                requireExpanded: true,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDeviceStatusRow({
    required IconData icon,
    required String title,
    required String status,
    required Color? onlineDotColor,
    required bool showStatusDot,
    required _IslandPalette palette,
    required bool compact,
    Widget? trailing,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        SizedBox(
          width: compact ? 26 : 30,
          child: Center(
            child: Icon(
              icon,
              size: compact ? 18 : 20,
              color: palette.secondaryText,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  fontSize: compact ? 12.8 : 13.6,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: palette.primaryText,
                ),
              ),
              const SizedBox(height: 2),
              Row(
                children: <Widget>[
                  if (showStatusDot && onlineDotColor != null) ...<Widget>[
                    Container(
                      width: 6.5,
                      height: 6.5,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: onlineDotColor,
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  Expanded(
                    child: Text(
                      status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        fontSize: compact ? 11.0 : 11.6,
                        height: 1.25,
                        color: palette.secondaryText,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (trailing != null) ...<Widget>[
          const SizedBox(width: 10),
          trailing,
        ],
      ],
    );
  }

  Widget _buildFooterActionButton({
    required Key buttonKey,
    required String label,
    required _IslandPalette palette,
    required bool compact,
    required VoidCallback? onTap,
  }) {
    final bool enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      label: label,
      child: SpringPressable(
        key: buttonKey,
        onTap: onTap,
        borderRadius: 999,
        rippleColor: widget.theme.accent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44.0),
          child: Center(
            heightFactor: 1.0,
            child: Container(
              constraints: BoxConstraints(minHeight: compact ? 34.0 : 38.0),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: palette.secondaryButtonBg,
                border: Border.all(
                  color: palette.secondaryButtonBorder,
                  width: 0.7,
                ),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.metaStyle(
                    fontSize: compact ? 11.8 : 12.6,
                    fontWeight: FontWeight.w500,
                    color: enabled ? palette.primaryText : palette.secondaryText,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDualAvatarBadge({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required double avatarSize,
    required double overlap,
    required double dotSize,
  }) {
    final double totalWidth = avatarSize * 2 - overlap;
    final double fontSize = (avatarSize * 0.44).clamp(9.0, 13.5);
    return SizedBox(
      width: totalWidth,
      height: avatarSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          Positioned(
            left: 0,
            top: 0,
            child: _MonogramCircle(
              glyph: snap.myInitial,
              fillColor: snap.myColor,
              ringColor: palette.background,
              size: avatarSize,
              fontSize: fontSize,
            ),
          ),
          Positioned(
            left: avatarSize - overlap,
            top: 0,
            child: _MonogramCircle(
              glyph: snap.partnerInitial,
              fillColor: snap.partnerColor,
              ringColor: palette.background,
              size: avatarSize,
              fontSize: fontSize,
            ),
          ),
          Positioned(
            right: -1.0,
            bottom: -1.0,
            child: RepaintBoundary(
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: <Widget>[
                  if (snap.partnerOnline)
                    FadeTransition(
                      opacity: _pulseOpacityAnim,
                      child: ScaleTransition(
                        scale: _pulseScaleAnim,
                        child: Container(
                          width: dotSize,
                          height: dotSize,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: palette.onlineDotColor,
                          ),
                        ),
                      ),
                    ),
                  Container(
                    width: dotSize,
                    height: dotSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: snap.partnerOnline
                          ? palette.onlineDotColor
                          : palette.offlineDotColor,
                      border: Border.all(
                        color: palette.background,
                        width: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChevronIcon({
    required _IslandPalette palette,
    required double size,
    bool forceExpanded = false,
  }) {
    if (forceExpanded) {
      return Icon(
        Icons.keyboard_arrow_up_rounded,
        size: size,
        color: palette.secondaryText,
      );
    }
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _expandCtrl,
        builder: (context, child) {
          final double turns = _expandCtrl.value.clamp(0.0, 1.0) * math.pi;
          return Transform.rotate(angle: turns, child: child);
        },
        child: Icon(
          Icons.keyboard_arrow_down_rounded,
          size: size,
          color: palette.secondaryText,
        ),
      ),
    );
  }

  static IconData _iconForFormFactor(DeviceFormFactor formFactor) =>
      switch (formFactor) {
        DeviceFormFactor.tablet => Icons.tablet_mac_rounded,
        DeviceFormFactor.phone => Icons.smartphone_rounded,
        DeviceFormFactor.foldable => Icons.devices_fold_rounded,
        DeviceFormFactor.desktop => Icons.laptop_mac_rounded,
        DeviceFormFactor.unknown => Icons.devices_other_rounded,
      };
}

class _MonogramCircle extends StatelessWidget {
  const _MonogramCircle({
    required this.glyph,
    required this.fillColor,
    required this.ringColor,
    required this.size,
    required this.fontSize,
  });

  final String glyph;
  final Color fillColor;
  final Color ringColor;
  final double size;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: fillColor,
        border: Border.all(color: ringColor, width: 1.4),
      ),
      child: Padding(
        padding: const EdgeInsets.all(1.5),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            glyph,
            maxLines: 1,
            softWrap: false,
            textScaler: TextScaler.noScaling,
            style: ThemeTypography.metaStyle(
              fontSize: fontSize,
              height: 1.0,
              fontWeight: FontWeight.w600,
              color: const Color(0xFFFFFCF8),
            ),
          ),
        ),
      ),
    );
  }
}

@immutable
class _IslandPalette {
  const _IslandPalette({
    required this.background,
    required this.primaryText,
    required this.secondaryText,
    required this.borderColor,
    required this.dividerColor,
    required this.ctaBg,
    required this.ctaFg,
    required this.secondaryButtonBg,
    required this.secondaryButtonBorder,
    required this.onlineDotColor,
    required this.offlineDotColor,
  });

  final Color background;
  final Color primaryText;
  final Color secondaryText;
  final Color borderColor;
  final Color dividerColor;
  final Color ctaBg;
  final Color ctaFg;
  final Color secondaryButtonBg;
  final Color secondaryButtonBorder;
  final Color onlineDotColor;
  final Color offlineDotColor;

  /// 6 套 `GalleryThemePack` 亮暗全适配：
  /// - 亮色与暗色主题统一消费 `glassFillElevated` 柔光浮卡体系，告别奶白画布上生硬重黑块；
  /// - 离线圆点采用 `textSecondary(0.78)`，确保全主题 WCAG 非文本对比度清晰可辨。
  factory _IslandPalette.fromTheme(AdaptivePhotoTheme theme) {
    return _IslandPalette(
      background: theme.glassFillElevated,
      primaryText: theme.textPrimary,
      secondaryText: theme.textSecondary,
      borderColor: theme.cardBorderColor,
      dividerColor: theme.dividerColor,
      ctaBg: theme.controlActiveBg,
      ctaFg: theme.controlActiveFg,
      secondaryButtonBg: theme.surfaceSecondary.withValues(alpha: 0.88),
      secondaryButtonBorder: theme.cardBorderColor,
      onlineDotColor: theme.successColor,
      offlineDotColor: theme.textSecondary.withValues(alpha: 0.78),
    );
  }
}

@immutable
class _PresenceSnapshot {
  const _PresenceSnapshot({
    required this.myInitial,
    required this.partnerInitial,
    required this.myColor,
    required this.partnerColor,
    required this.partnerName,
    required this.partnerOnline,
    required this.hasActiveCoView,
    required this.hasPartnerCoViewInvite,
    required this.headline,
    required this.subline,
    required this.headerChipText,
    required this.partnerDeviceTitle,
    required this.partnerDeviceFormFactor,
    required this.partnerDeviceStatus,
    required this.myDeviceTitle,
    required this.myDeviceFormFactor,
    required this.myDeviceStatus,
    required this.unreadActivities,
    required this.pendingOps,
    required this.transferQueue,
  });

  final String myInitial;
  final String partnerInitial;
  final Color myColor;
  final Color partnerColor;
  final String partnerName;
  final bool partnerOnline;
  final bool hasActiveCoView;
  final bool hasPartnerCoViewInvite;
  final String headline;
  final String subline;
  final String headerChipText;
  final String partnerDeviceTitle;
  final DeviceFormFactor partnerDeviceFormFactor;
  final String partnerDeviceStatus;
  final String myDeviceTitle;
  final DeviceFormFactor myDeviceFormFactor;
  final String myDeviceStatus;
  final int unreadActivities;
  final int pendingOps;
  final SyncTransferQueueSnapshot transferQueue;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is _PresenceSnapshot &&
          other.myInitial == myInitial &&
          other.partnerInitial == partnerInitial &&
          other.myColor == myColor &&
          other.partnerColor == partnerColor &&
          other.partnerName == partnerName &&
          other.partnerOnline == partnerOnline &&
          other.hasActiveCoView == hasActiveCoView &&
          other.hasPartnerCoViewInvite == hasPartnerCoViewInvite &&
          other.headline == headline &&
          other.subline == subline &&
          other.headerChipText == headerChipText &&
          other.partnerDeviceTitle == partnerDeviceTitle &&
          other.partnerDeviceFormFactor == partnerDeviceFormFactor &&
          other.partnerDeviceStatus == partnerDeviceStatus &&
          other.myDeviceTitle == myDeviceTitle &&
          other.myDeviceFormFactor == myDeviceFormFactor &&
          other.myDeviceStatus == myDeviceStatus &&
          other.unreadActivities == unreadActivities &&
          other.pendingOps == pendingOps &&
          other.transferQueue == transferQueue);

  @override
  int get hashCode => Object.hash(
    myInitial,
    partnerInitial,
    myColor,
    partnerColor,
    partnerName,
    partnerOnline,
    hasActiveCoView,
    hasPartnerCoViewInvite,
    headline,
    subline,
    headerChipText,
    partnerDeviceTitle,
    partnerDeviceFormFactor,
    partnerDeviceStatus,
    myDeviceTitle,
    myDeviceFormFactor,
    myDeviceStatus,
    unreadActivities,
    pendingOps,
    transferQueue,
  );
}
