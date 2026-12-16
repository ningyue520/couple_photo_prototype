import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/ambient_repeat_guard.dart';
import 'co_view_danmaku_stage.dart';
import 'glass_toast.dart';
import 'spring_pressable.dart';

/// V11.7 极净液态玻璃版指尖涟漪与快捷轻词条（高 <= 34dp、显式消费点击防透传）：
/// - 彻底采用温柔轻词 `['看这里', '超喜欢', '♥']`（第三枚矢量玫瑰红心形）；
/// - 独立态采用半透液态玻璃材质 + 柔光选中态，告别厚黑膏药；
/// - 平板横屏对开态通过 `embeddedInTopBar: true` 并入顶部同屏细条右侧同行。
class CoViewMicroReactionDock extends StatelessWidget {
  const CoViewMicroReactionDock({
    super.key,
    required this.theme,
    required this.selectedBubble,
    required this.onSelectBubble,
    this.embeddedInTopBar = false,
    this.enableBackdropBlur = false,
  });

  final AdaptivePhotoTheme theme;
  final String selectedBubble;
  final ValueChanged<String> onSelectBubble;
  final bool embeddedInTopBar;
  final bool enableBackdropBlur;

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Widget chipsRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (
          var i = 0;
          i < CoupleCoViewOverlay.microReactionBubbles.length;
          i++
        ) ...<Widget>[
          _buildChip(
            index: i,
            label: CoupleCoViewOverlay.microReactionBubbles[i],
          ),
          if (i < CoupleCoViewOverlay.microReactionBubbles.length - 1)
            const SizedBox(width: 4),
        ],
      ],
    );

    if (embeddedInTopBar) {
      return GestureDetector(
        key: const Key('co_view_micro_reaction_bar'),
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: chipsRow,
      );
    }

    final bool isLight = theme.isLight;
    final bool applyBlur = enableBackdropBlur && !reduceMotion;
    final Color bg = applyBlur
        ? (isLight
              ? theme.paperFrameBg.withValues(alpha: 0.86)
              : theme.glassFill.withValues(alpha: 0.72))
        : theme.glassFillElevated;
    final Color borderColor = isLight
        ? theme.cardBorderColor
        : Colors.white.withValues(alpha: 0.13);

    final Widget pillContainer = Container(
      key: const Key('co_view_micro_reaction_bar'),
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: borderColor,
          width: 0.65,
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: chipsRow,
      ),
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: theme.pack.opticalShadowInk.withValues(
                alpha: isLight ? 0.06 : 0.18,
              ),
              blurRadius: 12,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: applyBlur
              ? BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: 12.0, sigmaY: 12.0),
                  child: pillContainer,
                )
              : pillContainer,
        ),
      ),
    );
  }

  Widget _buildChip({required int index, required String label}) {
    final bool selected = selectedBubble == label;
    final bool isHeart = label == CoViewDanmakuStage.heartToken;
    final bool isLight = theme.isLight;
    final Color activeTint = isHeart ? theme.roseInk : theme.accent;

    return Semantics(
      button: true,
      selected: selected,
      label: isHeart ? '心动' : '指尖涟漪微意象：$label',
      child: SpringPressable(
        key: Key('co_view_micro_bubble_$index'),
        onTap: () {
          unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
          onSelectBubble(selected ? '' : label);
        },
        borderRadius: 999,
        rippleColor: activeTint,
        child: Container(
          height: embeddedInTopBar ? 26 : 28,
          constraints: BoxConstraints(minWidth: isHeart ? 34 : 40),
          padding: EdgeInsets.symmetric(
            horizontal: isHeart ? 8 : (embeddedInTopBar ? 8 : 10),
          ),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? activeTint.withValues(alpha: isLight ? 0.16 : 0.24)
                : theme.surfaceSecondary.withValues(
                    alpha: isLight ? 0.45 : 0.34,
                  ),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? activeTint.withValues(alpha: 0.48)
                  : Colors.transparent,
              width: 0.65,
            ),
          ),
          child: isHeart
              ? Icon(
                  Icons.favorite_rounded,
                  size: 13.5,
                  color: theme.roseInk,
                )
              : Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: selected ? activeTint : theme.textPrimary,
                    fontSize: 11.4,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
        ),
      ),
    );
  }
}

/// V11.0 / V11.5 双人同屏一起翻相册浮层：
/// - 顶部极细呼吸条反映真实对端在线状态与真实人数（未连上显琥珀「等待伴侣连线…」，真连上才亮绿灯）；
/// - 全屏点击捕捉层显式消费 Tap 发射跨设备归一化「指尖涟漪」，绝不透传底层切纯净态或误退看图；
/// - 支持独立底部微意象条、看图页外部流式底栏接入或平板横屏顶条右侧同行整合。
class CoupleCoViewOverlay extends StatefulWidget {
  const CoupleCoViewOverlay({
    super.key,
    required this.store,
    required this.theme,
    required this.activeAlbumId,
    required this.activePhotoId,
    this.sessionId,
    this.contentRect,
    this.onTakeControl,
    this.onExitCoView,
    this.nowMsProvider,
    this.enableBreathPulse = true,
    this.topInset = 0,
    this.bottomInset = 0,
    this.showTopBar = true,
    this.voiceBar,
    this.showBottomMicroDock = true,
    this.inlineMicroDockInTopBar = false,
    this.avoidTopPinBanner = false,
    this.showDanmakuStage = true,
    this.onBeforeTapRipple,
    this.onHeartAt,
    this.onInlineMicroBubbleEmit,
    this.selectedMicroBubble,
    this.onSelectedMicroBubbleChanged,
    this.child,
  });

  static const List<String> microReactionBubbles = <String>[
    '看这里',
    '超喜欢',
    CoViewDanmakuStage.heartToken,
  ];

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String activeAlbumId;
  final String activePhotoId;
  final String? sessionId;
  final Rect? contentRect;
  final VoidCallback? onTakeControl;
  final VoidCallback? onExitCoView;
  final int Function()? nowMsProvider;
  final bool enableBreathPulse;
  final double topInset;
  final double bottomInset;
  final bool showTopBar;
  final Widget? voiceBar;

  /// 是否在浮层内渲染底部悬浮微意象条（默认 `true` 保单测兼容；看图页传 `false` 改由底部流式 Column 或顶条承接）。
  final bool showBottomMicroDock;

  /// 宽屏/平板横屏对开态可将 3 枚涟漪微意象胶囊直接并入顶部同屏细条右侧同行。
  final bool inlineMicroDockInTopBar;

  /// 激活贴角落批注模式时，上半屏弹幕自动下移避让顶部批注提示条。
  final bool avoidTopPinBanner;

  /// 是否挂载上半屏实时飘屏弹幕层（默认 `true`）。
  final bool showDanmakuStage;

  /// 轻点照片前钩子：返回 `true` 表示事件已消费（如收起弹幕输入键盘），本次不发射涟漪。
  final bool Function()? onBeforeTapRipple;
  final bool Function(Offset position)? onHeartAt;

  /// 平板顶条快捷词点击时可选同步发射一条温柔飘屏弹幕。
  final ValueChanged<String>? onInlineMicroBubbleEmit;

  /// 外部受控当前选中微意象（为 null 时使用内部状态）。
  final String? selectedMicroBubble;
  final ValueChanged<String>? onSelectedMicroBubbleChanged;
  final Widget? child;

  @override
  State<CoupleCoViewOverlay> createState() => _CoupleCoViewOverlayState();
}

class _CoupleCoViewOverlayState extends State<CoupleCoViewOverlay>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _breathCtrl;
  String _selectedMicroBubble = CoupleCoViewOverlay.microReactionBubbles.first;
  bool _handledPartnerUnbound = false;
  bool _takingControl = false;
  bool _isForeground = true;

  // 最早过期涟漪定时清理句柄
  Timer? _rippleCleanupTimer;
  int? _scheduledCleanupAtMs;

  String get _effectiveSelectedMicroBubble =>
      widget.selectedMicroBubble ?? _selectedMicroBubble;

  void _updateSelectedMicroBubble(String next) {
    if (widget.onSelectedMicroBubbleChanged != null) {
      widget.onSelectedMicroBubbleChanged!(next);
    }
    if (widget.selectedMicroBubble == null && mounted) {
      setState(() => _selectedMicroBubble = next);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _breathCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
      value: 0.4,
    );
    _breathGuard = AmbientRepeatGuard(
      idleTimeout: const Duration(seconds: 5),
      onPlaybackAllowedChanged: (allowed) {
        if (!mounted || _breathAllowed == allowed) return;
        _breathAllowed = allowed;
        _syncBreathAnimation();
      },
    );
    widget.store.addListener(_onStoreChanged);
    _syncRippleCleanupFromStore();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _checkPartnerUnboundTransition();
      }
    });
  }

  late final AmbientRepeatGuard _breathGuard;
  bool _breathAllowed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _breathGuard.updateFromContext(
      context,
      externalEnabled: widget.showTopBar && widget.enableBreathPulse,
    );
    _syncBreathAnimation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nextForeground = state == AppLifecycleState.resumed;
    if (_isForeground != nextForeground) {
      _isForeground = nextForeground;
      _syncBreathAnimation();
    }
  }

  @override
  void didUpdateWidget(covariant CoupleCoViewOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      oldWidget.store.removeListener(_onStoreChanged);
      _handledPartnerUnbound = false;
      widget.store.addListener(_onStoreChanged);
      _syncRippleCleanupFromStore();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _checkPartnerUnboundTransition();
          _syncBreathAnimation();
        }
      });
    } else if (oldWidget.nowMsProvider != widget.nowMsProvider) {
      _syncRippleCleanupFromStore();
    }
    if (oldWidget.enableBreathPulse != widget.enableBreathPulse ||
        oldWidget.showTopBar != widget.showTopBar) {
      final bool enabled = widget.showTopBar && widget.enableBreathPulse;
      _breathGuard.setExternalEnabled(enabled);
      if (enabled) {
        _breathGuard.poke();
      }
      _syncBreathAnimation();
    }
  }

  void _onStoreChanged() {
    if (!mounted) return;
    _syncRippleCleanupFromStore();
    if (widget.store.isPaired) {
      _handledPartnerUnbound = false;
      _syncBreathAnimation();
      return;
    }
    _syncBreathAnimation();
    if (!_handledPartnerUnbound && widget.store.hasUnreadPartnerUnboundNotice) {
      final phase = SchedulerBinding.instance.schedulerPhase;
      if (phase == SchedulerPhase.persistentCallbacks ||
          phase == SchedulerPhase.midFrameMicrotasks) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _checkPartnerUnboundTransition();
          }
        });
      } else {
        _checkPartnerUnboundTransition();
      }
    }
  }

  void _syncRippleCleanupFromStore() {
    if (!widget.store.isPaired && widget.store.hasUnreadPartnerUnboundNotice) {
      _scheduleRippleCleanup(const <CoViewRipple>[], 0);
      return;
    }
    final state = widget.store.coViewState;
    final nowMs =
        widget.nowMsProvider?.call() ?? DateTime.now().millisecondsSinceEpoch;
    final ripples = state == null
        ? const <CoViewRipple>[]
        : state.liveRipplesAt(nowMs);
    _scheduleRippleCleanup(ripples, nowMs);
  }

  void _checkPartnerUnboundTransition() {
    if (!mounted || _handledPartnerUnbound) return;
    if (widget.store.isPaired || !widget.store.hasUnreadPartnerUnboundNotice) {
      return;
    }
    _handledPartnerUnbound = true;
    if (_breathCtrl.isAnimating) {
      _breathCtrl.stop();
    }
    GlassToast.show(
      context,
      '对方已解除双人绑定，全部本地回忆已完整保留',
      theme: widget.theme,
      icon: Icons.favorite_border_rounded,
    );
    widget.onExitCoView?.call();
  }

  void _syncBreathAnimation() {
    if (!mounted) return;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final shouldAnimate =
        widget.showTopBar &&
        widget.enableBreathPulse &&
        !reduceMotion &&
        !_handledPartnerUnbound &&
        widget.store.isPaired &&
        _isForeground &&
        _breathAllowed;
    if (shouldAnimate) {
      if (!_breathCtrl.isAnimating) {
        _breathCtrl.repeat(reverse: true);
      }
    } else if (_breathCtrl.isAnimating) {
      _breathCtrl.stop();
      _breathCtrl.value = 0.5;
    }
  }

  void _scheduleRippleCleanup(List<CoViewRipple> ripples, int nowMs) {
    if (ripples.isEmpty) {
      _rippleCleanupTimer?.cancel();
      _rippleCleanupTimer = null;
      _scheduledCleanupAtMs = null;
      return;
    }
    int earliestExpireAt = ripples.first.emittedAtMs + ripples.first.ttlMs;
    for (var i = 1; i < ripples.length; i++) {
      final exp = ripples[i].emittedAtMs + ripples[i].ttlMs;
      if (exp < earliestExpireAt) {
        earliestExpireAt = exp;
      }
    }
    if (_scheduledCleanupAtMs == earliestExpireAt &&
        _rippleCleanupTimer != null &&
        _rippleCleanupTimer!.isActive) {
      return;
    }
    _rippleCleanupTimer?.cancel();
    _scheduledCleanupAtMs = earliestExpireAt;
    final delayMs = math.max(16, earliestExpireAt - nowMs + 20);
    _rippleCleanupTimer = Timer(Duration(milliseconds: delayMs), () {
      _scheduledCleanupAtMs = null;
      if (mounted) {
        setState(() {});
        _syncRippleCleanupFromStore();
      }
    });
  }

  @override
  void dispose() {
    _breathGuard.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _rippleCleanupTimer?.cancel();
    _rippleCleanupTimer = null;
    widget.store.removeListener(_onStoreChanged);
    _breathCtrl.dispose();
    super.dispose();
  }

  String get _partnerName => widget.store.space.partner?.displayName ?? 'Ta';

  Future<void> _handleTakeControl() async {
    if (_takingControl) return;
    setState(() => _takingControl = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    try {
      final current = widget.store.coViewState;
      final sid = widget.sessionId ??
          current?.sessionId ??
          'cv_${widget.store.space.spaceId}';
      await widget.store.broadcastCoViewState(
        sessionId: sid,
        activeAlbumId: widget.activeAlbumId,
        activePhotoId: widget.activePhotoId,
        normalizedFocusX: current?.clampedFocusX ?? 0.5,
        normalizedFocusY: current?.clampedFocusY ?? 0.5,
        zoomScale: current?.clampedZoom ?? 1.0,
        isFollowing: true,
      );
      if (!mounted) return;
      widget.onTakeControl?.call();
      GlassToast.show(
        context,
        '已接力主控权，现在由你带着 $_partnerName 一起翻阅',
        theme: widget.theme,
        icon: Icons.touch_app_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '主控权切换暂未送达，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _takingControl = false);
      }
    }
  }

  Future<void> _handleTapRipple(Offset localPosition, Rect contentRect) async {
    if (widget.onBeforeTapRipple?.call() == true) {
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      if (_effectiveSelectedMicroBubble == CoViewDanmakuStage.heartToken &&
          widget.onHeartAt?.call(localPosition) == true) {
        return;
      }
      await widget.store.emitCoViewRippleFromScreenPoint(
        localX: localPosition.dx,
        localY: localPosition.dy,
        contentLeft: contentRect.left,
        contentTop: contentRect.top,
        contentWidth: contentRect.width,
        contentHeight: contentRect.height,
        label: _effectiveSelectedMicroBubble,
      );
    } catch (_) {
      // 忽略异常涟漪帧，不影响看图体验
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.store,
      child: widget.child,
      builder: (context, child) {
        if (!widget.store.isPaired &&
            widget.store.hasUnreadPartnerUnboundNotice) {
          return child ?? const SizedBox.shrink();
        }
        final state = widget.store.coViewState;
        final isLeader =
            state == null ||
            (state.leaderMemberId == widget.store.myMemberId &&
                state.leaderDeviceId == widget.store.myDeviceId);
        final nowMs =
            widget.nowMsProvider?.call() ??
            DateTime.now().millisecondsSinceEpoch;
        final ripples = state == null
            ? const <CoViewRipple>[]
            : state.liveRipplesAt(nowMs);

        return LayoutBuilder(
          builder: (context, constraints) {
            final fullSize = constraints.biggest;
            final contentRect =
                widget.contentRect ??
                Rect.fromLTWH(0, 0, fullSize.width, fullSize.height);

            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                ?child,
                // 全屏显式单击捕捉层：消费轻点并发射指尖涟漪，绝不透传给底层导致切纯净态或误退看图；
                // 左右滑翻页、下拉退出与双指缩放走 Drag/Scale 通道，不受单击手势干扰。
                Positioned.fill(
                  child: GestureDetector(
                    key: const Key('co_view_ripple_capture_layer'),
                    behavior: HitTestBehavior.translucent,
                    onTapUp: (details) => unawaited(
                      _handleTapRipple(details.localPosition, contentRect),
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
                // 温柔指尖涟漪与微意象气泡渲染层
                for (final ripple in ripples)
                  _buildProjectedRipple(ripple, contentRect, fullSize),
                // 同屏上半屏（10%~38%）温柔飘屏弹幕层（整层 IgnorePointer，永不挡人脸与手势）
                if (widget.showDanmakuStage)
                  Positioned.fill(
                    child: CoViewDanmakuStage(
                      store: widget.store,
                      theme: widget.theme,
                      activePhotoId: widget.activePhotoId,
                      topSafeInset: widget.showTopBar
                          ? (widget.topInset > 0
                                ? widget.topInset + 38.0
                                : MediaQuery.paddingOf(context).top + 46.0)
                          : widget.topInset,
                      avoidTopPinBanner: widget.avoidTopPinBanner,
                      nowMsProvider: widget.nowMsProvider,
                    ),
                  ),
                // 顶部极细呼吸条（平板对开态可直接同行内嵌 3 枚涟漪轻胶囊）
                if (widget.showTopBar)
                  Positioned(
                    top: widget.topInset,
                    left: 0,
                    right: 0,
                    child: SafeArea(
                      top: widget.topInset <= 0,
                      bottom: false,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          14,
                          widget.topInset > 0 ? 0 : 3,
                          14,
                          0,
                        ),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth:
                                  widget.inlineMicroDockInTopBar ? 740 : 540,
                            ),
                            child: _buildTopBreathBar(
                              state: state,
                              isLeader: isLeader,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                // 底部 3 枚极简微意象气泡选择器（独立使用时默认展示；看图页归入流式底栏或顶条同行）
                if (widget.showBottomMicroDock &&
                    !widget.inlineMicroDockInTopBar)
                  Positioned(
                    left: 14,
                    right: 14,
                    bottom: widget.bottomInset,
                    child: SafeArea(
                      top: false,
                      bottom: widget.bottomInset <= 0,
                      child: Padding(
                        padding: EdgeInsets.only(
                          bottom: widget.bottomInset > 0 ? 4 : 12,
                        ),
                        child: Center(
                          child: CoViewMicroReactionDock(
                            theme: widget.theme,
                            selectedBubble: _effectiveSelectedMicroBubble,
                            onSelectBubble: _updateSelectedMicroBubble,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildTopBreathBar({
    required CoViewState? state,
    required bool isLeader,
  }) {
    final bg = widget.theme.isLight
        ? widget.theme.paperFrameBg.withValues(alpha: 0.88)
        : widget.theme.glassFillElevated.withValues(alpha: 0.82);
    final bool peerConnected = widget.store.hasLiveConnectedPeer;
    final int realParticipants = widget.store.activeCoViewParticipantCount;
    final bool liveTogether = peerConnected || realParticipants >= 2;
    final Color statusColor = liveTogether
        ? widget.theme.successColor
        : widget.theme.warmGoldInk;
    final String statusText;
    if (!liveTogether) {
      statusText = isLeader ? '等待伴侣连线…' : '同屏 · $_partnerName 正在翻页';
    } else if (isLeader) {
      statusText = '同屏 · 我主控 ($realParticipants 人同看)';
    } else {
      statusText = '同屏 · $_partnerName 正在翻页';
    }

    return Stack(
      alignment: Alignment.center,
      children: <Widget>[
        Positioned(
          left: 0,
          right: 0,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: Container(
              key: const Key('co_view_top_breath_bar'),
              height: 34,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: liveTogether
                      ? widget.theme.cardBorderColor
                      : widget.theme.warmGoldInk.withValues(alpha: 0.45),
                  width: 0.65,
                ),
                boxShadow: widget.theme.opticalCardShadows(compact: true),
              ),
            ),
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: EdgeInsets.only(
              left: 10,
              right: widget.onExitCoView != null ? 0 : 10,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _breathCtrl,
                    builder: (context, _) {
                      final pulse = 0.45 + 0.55 * _breathCtrl.value;
                      return Container(
                        key: const Key('co_view_status_dot'),
                        width: 7.5,
                        height: 7.5,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: statusColor.withValues(alpha: pulse),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    statusText,
                    key: const Key('co_view_status_text'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 11.6,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                ?widget.voiceBar,
                if (!isLeader) ...<Widget>[
                  const SizedBox(width: 6),
                  Semantics(
                    button: true,
                    enabled: !_takingControl,
                    label: '换我来翻，接力同屏主控权',
                    child: SpringPressable(
                      key: const Key('co_view_take_control_btn'),
                      onTap: _takingControl ? null : _handleTakeControl,
                      borderRadius: 999,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 42,
                        ),
                        child: Center(
                          child: Container(
                            height: 26,
                            padding: const EdgeInsets.symmetric(horizontal: 9),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: widget.theme.controlActiveBg.withValues(
                                alpha: _takingControl ? 0.55 : 1.0,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              _takingControl ? '切换中…' : '换我来翻',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.controlActiveFg,
                                fontSize: 11.0,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                if (widget.inlineMicroDockInTopBar) ...<Widget>[
                  const SizedBox(width: 8),
                  Container(
                    width: 0.6,
                    height: 16,
                    color: widget.theme.cardBorderColor,
                  ),
                  const SizedBox(width: 6),
                  CoViewMicroReactionDock(
                    theme: widget.theme,
                    selectedBubble: _effectiveSelectedMicroBubble,
                    onSelectBubble: (next) {
                      _updateSelectedMicroBubble(next);
                      if (next.isNotEmpty) {
                        widget.onInlineMicroBubbleEmit?.call(next);
                      }
                    },
                    embeddedInTopBar: true,
                  ),
                ],
                if (widget.onExitCoView != null) ...<Widget>[
                  const SizedBox(width: 2),
                  Semantics(
                    button: true,
                    label: '退出同屏一起翻',
                    child: SpringPressable(
                      key: const Key('co_view_exit_btn'),
                      onTap: widget.onExitCoView,
                      borderRadius: 999,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: SizedBox(
                            width: 28,
                            height: 28,
                            child: Center(
                              child: Icon(
                                Icons.close_rounded,
                                size: 15,
                                color: widget.theme.textSecondary,
                              ),
                            ),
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
      ],
    );
  }

  Widget _buildProjectedRipple(
    CoViewRipple ripple,
    Rect contentRect,
    Size viewport,
  ) {
    final pos = CoViewState.normalizedToScreen(
      nx: ripple.clampedX,
      ny: ripple.clampedY,
      contentLeft: contentRect.left,
      contentTop: contentRect.top,
      contentWidth: contentRect.width,
      contentHeight: contentRect.height,
    );
    final isMine = ripple.senderMemberId == widget.store.myMemberId;
    final rippleColor = isMine
        ? widget.theme.warmGoldInk
        : widget.theme.roseInk;
    final clampedX = pos.x.clamp(24.0, math.max(24.0, viewport.width - 24.0));
    final clampedY = pos.y.clamp(24.0, math.max(24.0, viewport.height - 24.0));

    return Positioned(
      key: Key('co_view_ripple_${ripple.rippleId}'),
      left: clampedX - 46,
      top: clampedY - 46,
      child: IgnorePointer(
        child: _AnimatedFingertipRipple(
          color: rippleColor,
          label: ripple.label,
          theme: widget.theme,
          duration: Duration(milliseconds: ripple.ttlMs.clamp(600, 2400)),
        ),
      ),
    );
  }
}

class _AnimatedFingertipRipple extends StatefulWidget {
  const _AnimatedFingertipRipple({
    required this.color,
    required this.label,
    required this.theme,
    required this.duration,
  });

  final Color color;
  final String label;
  final AdaptivePhotoTheme theme;
  final Duration duration;

  @override
  State<_AnimatedFingertipRipple> createState() =>
      _AnimatedFingertipRippleState();
}

class _AnimatedFingertipRippleState extends State<_AnimatedFingertipRipple>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  bool _startedForward = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = AppMotion.reduceMotionOf(context);
    if (reduceMotion) {
      if (_ctrl.isAnimating) {
        _ctrl.stop();
      }
      _ctrl.value = 0.55;
    } else if (!_startedForward) {
      _startedForward = true;
      _ctrl.forward();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (context, _) {
          final double rawValue = reduceMotion ? 0.55 : _ctrl.value;
          final double t = reduceMotion
              ? 0.55
              : Curves.easeOutCubic.transform(rawValue);
          // 末帧平滑淡出至 0.0，彻底消除 32% 静止鬼影；使用颜色 alpha 替代 Opacity 避免 saveLayer
          final double alpha = reduceMotion
              ? 0.85
              : (1.0 - Curves.easeIn.transform(rawValue)).clamp(0.0, 1.0);
          if (alpha <= 0.001) {
            return const SizedBox(width: 92, height: 92);
          }
          return SizedBox(
            width: 92,
            height: 92,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: <Widget>[
                CustomPaint(
                  size: const Size(92, 92),
                  painter: _FingertipRipplePainter(
                    progress: t,
                    color: widget.color,
                    opacity: alpha,
                  ),
                ),
                if (widget.label.trim().isNotEmpty)
                  Positioned(
                    top: -12 - (reduceMotion ? 0.0 : t * 10.0),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: (widget.theme.isLight
                                ? widget.theme.paperFrameBg
                                : widget.theme.glassFillElevated)
                            .withValues(alpha: 0.92 * alpha),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: widget.color.withValues(alpha: 0.55 * alpha),
                          width: 0.65,
                        ),
                      ),
                      child: widget.label.trim() ==
                              CoViewDanmakuStage.heartToken
                          ? Icon(
                              Icons.favorite_rounded,
                              size: 13.0,
                              color: widget.theme.roseInk.withValues(
                                alpha: alpha,
                              ),
                            )
                          : Text(
                              widget.label,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.textPrimary.withValues(
                                  alpha: alpha,
                                ),
                                fontSize: 11.4,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _FingertipRipplePainter extends CustomPainter {
  const _FingertipRipplePainter({
    required this.progress,
    required this.color,
    required this.opacity,
  });

  final double progress;
  final Color color;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = 12.0 + 30.0 * progress;
    final innerRadius = 6.0 + 18.0 * progress;

    canvas.drawCircle(
      center,
      outerRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = color.withValues(alpha: opacity * 0.65),
    );
    canvas.drawCircle(
      center,
      innerRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = color.withValues(alpha: opacity * 0.85),
    );
    canvas.drawCircle(
      center,
      4.2,
      Paint()..color = color.withValues(alpha: opacity),
    );
  }

  @override
  bool shouldRepaint(covariant _FingertipRipplePainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.color != color ||
        oldDelegate.opacity != opacity;
  }
}
