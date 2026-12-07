import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'glass_toast.dart';
import 'spring_pressable.dart';

/// V11.0 双人同屏一起翻相册浮层：
/// - 顶部极细呼吸条显示同屏状态与主控权一键接力「换我来翻」；
/// - 全屏透明点击捕捉层以跨手机/平板归一化坐标 `(0..1, 0..1)` 发射并渲染温柔「指尖涟漪」扩散动画；
/// - 内置 3 枚极简微意象气泡：`看这里` / `❤️` / `笑死`。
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
    this.child,
  });

  static const List<String> microReactionBubbles = <String>[
    '看这里',
    '❤️',
    '笑死',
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

  // 单指短轻点检测：不参与 GestureArena 竞技场，绝不劫持看图器单击纯净态与双击心动
  int _activePointerCount = 0;
  int? _activeRipplePointer;
  Offset? _rippleDownPos;
  int _rippleDownAtMs = 0;

  // 最早过期涟漪定时清理句柄
  Timer? _rippleCleanupTimer;
  int? _scheduledCleanupAtMs;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _breathCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
      value: 0.4,
    );
    widget.store.addListener(_onStoreChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _checkPartnerUnboundTransition();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _checkPartnerUnboundTransition();
          _syncBreathAnimation();
        }
      });
    }
    if (oldWidget.enableBreathPulse != widget.enableBreathPulse) {
      _syncBreathAnimation();
    }
  }

  void _onStoreChanged() {
    if (!mounted) return;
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
        widget.enableBreathPulse &&
        !reduceMotion &&
        !_handledPartnerUnbound &&
        widget.store.isPaired &&
        _isForeground;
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
      }
    });
  }

  @override
  void dispose() {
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
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      await widget.store.emitCoViewRippleFromScreenPoint(
        localX: localPosition.dx,
        localY: localPosition.dy,
        contentLeft: contentRect.left,
        contentTop: contentRect.top,
        contentWidth: contentRect.width,
        contentHeight: contentRect.height,
        label: _selectedMicroBubble,
      );
    } catch (_) {
      // 忽略异常涟漪帧，不影响看图体验
    }
  }

  void _onRipplePointerDown(PointerDownEvent event) {
    _activePointerCount += 1;
    if (_activePointerCount == 1) {
      _activeRipplePointer = event.pointer;
      _rippleDownPos = event.localPosition;
      _rippleDownAtMs = DateTime.now().millisecondsSinceEpoch;
    } else {
      // 多指触控（如缩放）立即放弃涟漪判定
      _activeRipplePointer = null;
      _rippleDownPos = null;
    }
  }

  void _onRipplePointerMove(PointerMoveEvent event) {
    if (event.pointer != _activeRipplePointer || _rippleDownPos == null) return;
    if ((event.localPosition - _rippleDownPos!).distance >= 12.0) {
      _activeRipplePointer = null;
      _rippleDownPos = null;
    }
  }

  void _onRipplePointerUp(PointerUpEvent event, Rect contentRect) {
    _activePointerCount = math.max(0, _activePointerCount - 1);
    final bool isCandidate =
        event.pointer == _activeRipplePointer &&
        _activePointerCount == 0 &&
        _rippleDownPos != null;
    final Offset? downPos = _rippleDownPos;
    final int downAtMs = _rippleDownAtMs;
    _activeRipplePointer = null;
    _rippleDownPos = null;
    if (!isCandidate || downPos == null) return;
    final double distance = (event.localPosition - downPos).distance;
    final int elapsedMs = DateTime.now().millisecondsSinceEpoch - downAtMs;
    if (distance < 12.0 && elapsedMs < 260) {
      unawaited(_handleTapRipple(event.localPosition, contentRect));
    }
  }

  void _onRipplePointerCancel(PointerCancelEvent event) {
    _activePointerCount = math.max(0, _activePointerCount - 1);
    if (event.pointer == _activeRipplePointer) {
      _activeRipplePointer = null;
      _rippleDownPos = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        if (!widget.store.isPaired &&
            widget.store.hasUnreadPartnerUnboundNotice) {
          _scheduleRippleCleanup(const <CoViewRipple>[], 0);
          return widget.child ?? const SizedBox.shrink();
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
        _scheduleRippleCleanup(ripples, nowMs);

        return LayoutBuilder(
          builder: (context, constraints) {
            final fullSize = constraints.biggest;
            final contentRect =
                widget.contentRect ??
                Rect.fromLTWH(0, 0, fullSize.width, fullSize.height);

            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                if (widget.child != null) widget.child!,
                // 全屏透明短轻点观察层（Listener 不介入 Tap 竞技场，绝不劫持看图单击/双击）
                Positioned.fill(
                  child: Listener(
                    key: const Key('co_view_ripple_capture_layer'),
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: _onRipplePointerDown,
                    onPointerMove: _onRipplePointerMove,
                    onPointerUp: (event) =>
                        _onRipplePointerUp(event, contentRect),
                    onPointerCancel: _onRipplePointerCancel,
                    child: const SizedBox.expand(),
                  ),
                ),
                // 温柔指尖涟漪与微意象气泡渲染层
                for (final ripple in ripples)
                  _buildProjectedRipple(ripple, contentRect, fullSize),
                // 顶部极细呼吸条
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
                        widget.topInset > 0 ? 4 : 8,
                        14,
                        0,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 540),
                          child: _buildTopBreathBar(
                            state: state,
                            isLeader: isLeader,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // 底部 3 枚极简微意象气泡选择器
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
                        child: _buildMicroReactionDock(),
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
    final bg = widget.theme.cardSurfaceBg.withValues(
      alpha: widget.theme.isLight ? 0.92 : 0.88,
    );
    final participants = math.max(
      2,
      state?.participantDeviceIds.length ?? 2,
    );
    final Color statusColor = widget.theme.successColor;

    return Container(
      key: const Key('co_view_top_breath_bar'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: widget.theme.cardBorderColor,
          width: 0.6,
        ),
        boxShadow: widget.theme.opticalCardShadows(compact: true),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          RepaintBoundary(
            child: AnimatedBuilder(
              animation: _breathCtrl,
              builder: (context, _) {
                final pulse = 0.45 + 0.55 * _breathCtrl.value;
                return Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: statusColor.withValues(alpha: pulse),
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                isLeader
                    ? '同屏一起翻 · 由我主控 ($participants 端)'
                    : '同屏一起翻 · $_partnerName 正在翻页',
                key: const Key('co_view_status_text'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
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
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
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
                          fontSize: 11.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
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
                    child: Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: widget.theme.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMicroReactionDock() {
    final bg = widget.theme.cardSurfaceBg.withValues(
      alpha: widget.theme.isLight ? 0.92 : 0.86,
    );
    return Container(
      key: const Key('co_view_micro_reaction_bar'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: widget.theme.cardBorderColor,
          width: 0.6,
        ),
        boxShadow: widget.theme.opticalCardShadows(compact: true),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '轻点发涟漪',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 11,
                ),
              ),
            ),
            for (var i = 0;
                i < CoupleCoViewOverlay.microReactionBubbles.length;
                i++) ...<Widget>[
              _buildMicroBubbleChip(
                index: i,
                label: CoupleCoViewOverlay.microReactionBubbles[i],
              ),
              if (i < CoupleCoViewOverlay.microReactionBubbles.length - 1)
                const SizedBox(width: 4),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMicroBubbleChip({required int index, required String label}) {
    final selected = _selectedMicroBubble == label;
    return Semantics(
      button: true,
      selected: selected,
      label: '指尖涟漪微意象：$label',
      child: SpringPressable(
        key: Key('co_view_micro_bubble_$index'),
        onTap: () {
          unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
          setState(() {
            _selectedMicroBubble = selected ? '' : label;
          });
        },
        borderRadius: 999,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: selected
                    ? widget.theme.controlActiveBg
                    : widget.theme.surfaceSecondary.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: selected
                      ? widget.theme.controlActiveFg
                      : widget.theme.textPrimary,
                  fontSize: 11.8,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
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
                        color: widget.theme.controlActiveBg.withValues(
                          alpha: alpha,
                        ),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: widget.color.withValues(alpha: 0.6 * alpha),
                          width: 0.6,
                        ),
                      ),
                      child: Text(
                        widget.label,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: widget.theme.controlActiveFg.withValues(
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
