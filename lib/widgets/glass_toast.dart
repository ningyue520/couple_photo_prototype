import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../services/haptics_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';

/// 全站顶部悬浮灵动轻提示（V10.0 二代）：
/// - 替代默认底部 SnackBar，绝不遮挡底部悬浮 Dock，并在页面销毁或替换时安全释放定时器；
/// - 100% 向下兼容既有 `GlassToast.show(...)` 签名；
/// - 支持可选内嵌操作轻钮（如「撤销」`actionLabel` + `onAction`）、底部 `1.5px` 细倒计时进度条与向上轻扫消隐。
class GlassToast {
  GlassToast._();

  static OverlayEntry? _activeEntry;
  static int _activeToken = 0;

  /// 对外暴露当前是否有顶部轻提示正在显示，供 `FloatingImportProgressPill` 错位避让。
  static final ValueNotifier<bool> isVisibleNotifier = ValueNotifier<bool>(
    false,
  );

  static bool get _isBuildOrLayoutPhase {
    final phase = SchedulerBinding.instance.schedulerPhase;
    return phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks;
  }

  static void _setVisibleSafe(bool visible, int expectedToken) {
    if (isVisibleNotifier.value == visible) return;
    if (!_isBuildOrLayoutPhase) {
      if (_activeToken == expectedToken) {
        isVisibleNotifier.value = visible;
      }
      return;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (_activeToken == expectedToken && isVisibleNotifier.value != visible) {
        isVisibleNotifier.value = visible;
      }
    });
  }

  static void _safeDisposeEntry(OverlayEntry entry) {
    try {
      if (entry.mounted) {
        entry.remove();
      }
    } catch (_) {}
    try {
      entry.dispose();
    } catch (_) {}
  }

  static void dismiss() {
    _activeToken += 1;
    final token = _activeToken;
    final entry = _activeEntry;
    _activeEntry = null;
    _setVisibleSafe(false, token);
    if (entry != null) {
      _safeDisposeEntry(entry);
    }
  }

  static void show(
    BuildContext context,
    String message, {
    required AdaptivePhotoTheme theme,
    IconData? icon,
    Duration? duration,
    String? actionLabel,
    VoidCallback? onAction,
    bool? showProgressBar,
    bool? allowSwipeDismiss,
    Key? toastKey,
    Key? actionKey,
  }) {
    if (!context.mounted) return;
    OverlayState? overlay;
    try {
      overlay =
          Overlay.maybeOf(context, rootOverlay: true) ??
          (context is StatefulElement && context.state is OverlayState
              ? context.state as OverlayState
              : null);
    } catch (_) {
      return;
    }
    if (overlay == null || !overlay.mounted) return;

    dismiss();
    final int myToken = _activeToken;

    final bool hasAction =
        actionLabel != null && actionLabel.trim().isNotEmpty && onAction != null;
    final Duration effectiveDuration =
        duration ??
        (hasAction
            ? const Duration(milliseconds: 3600)
            : const Duration(milliseconds: 1600));
    final bool effectiveProgressBar = showProgressBar ?? hasAction;
    // 普通短轻提示默认透传指针（不遮挡 320dp/360dp 窄屏顶栏按钮），带操作钮或显式开启时启用交互与轻扫消隐。
    final bool effectiveInteractive = hasAction || (allowSwipeDismiss ?? false);

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayCtx) => _GlassToastOverlayItem(
        toastKey: toastKey,
        actionKey: actionKey,
        message: message,
        theme: theme,
        icon: icon,
        duration: effectiveDuration,
        actionLabel: hasAction ? actionLabel.trim() : null,
        onAction: hasAction ? onAction : null,
        showProgressBar: effectiveProgressBar,
        interactive: effectiveInteractive,
        onDisposed: () {
          if (_activeToken == myToken && identical(_activeEntry, entry)) {
            _activeEntry = null;
            _setVisibleSafe(false, myToken);
          }
        },
        onFinished: () {
          if (_activeToken == myToken && identical(_activeEntry, entry)) {
            _activeEntry = null;
            _setVisibleSafe(false, myToken);
          }
          _safeDisposeEntry(entry);
        },
      ),
    );
    _activeEntry = entry;

    void insertNow() {
      if (_activeToken != myToken || !identical(_activeEntry, entry)) {
        _safeDisposeEntry(entry);
        return;
      }
      if (!overlay!.mounted) {
        _activeEntry = null;
        _setVisibleSafe(false, myToken);
        _safeDisposeEntry(entry);
        return;
      }
      _setVisibleSafe(true, myToken);
      try {
        overlay.insert(entry);
      } catch (_) {
        if (_activeToken == myToken && identical(_activeEntry, entry)) {
          _activeEntry = null;
          _setVisibleSafe(false, myToken);
        }
        _safeDisposeEntry(entry);
      }
    }

    if (_isBuildOrLayoutPhase) {
      SchedulerBinding.instance.addPostFrameCallback((_) => insertNow());
    } else {
      insertNow();
    }
  }
}

class _GlassToastOverlayItem extends StatefulWidget {
  const _GlassToastOverlayItem({
    required this.message,
    required this.theme,
    required this.duration,
    required this.onFinished,
    required this.onDisposed,
    required this.showProgressBar,
    required this.interactive,
    this.icon,
    this.actionLabel,
    this.onAction,
    this.toastKey,
    this.actionKey,
  });

  final String message;
  final AdaptivePhotoTheme theme;
  final IconData? icon;
  final Duration duration;
  final VoidCallback onFinished;
  final VoidCallback onDisposed;
  final bool showProgressBar;
  final bool interactive;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Key? toastKey;
  final Key? actionKey;

  @override
  State<_GlassToastOverlayItem> createState() => _GlassToastOverlayItemState();
}

class _GlassToastOverlayItemState extends State<_GlassToastOverlayItem>
    with TickerProviderStateMixin {
  late final AnimationController _enterCtrl;
  late final Animation<double> _fadeAnim;
  late final AnimationController _snapBackCtrl;
  final ValueNotifier<double> _dragOffsetNotifier = ValueNotifier<double>(0.0);
  late final Listenable _transformListenable;
  AnimationController? _progressCtrl;
  Timer? _hideTimer;
  double _snapStartY = 0.0;
  bool _started = false;
  bool _reduceMotion = false;
  bool _dismissing = false;
  bool _actionTriggered = false;

  @override
  void initState() {
    super.initState();
    _enterCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _fadeAnim = Tween<double>(begin: 0.0, end: 1.0)
        .chain(CurveTween(curve: Curves.easeOutCubic))
        .animate(_enterCtrl);
    _snapBackCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(() {
        final double t = Curves.easeOutCubic.transform(_snapBackCtrl.value);
        _dragOffsetNotifier.value = _snapStartY * (1.0 - t);
      });
    _transformListenable = Listenable.merge(<Listenable>[
      _fadeAnim,
      _dragOffsetNotifier,
    ]);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduce = AppMotion.reduceMotionOf(context);
    _reduceMotion = reduce;
    _enterCtrl.duration =
        reduce ? AppMotion.reducedMotionFade : const Duration(milliseconds: 220);

    if (!_started) {
      _started = true;
      if (reduce) {
        _enterCtrl.value = 1.0;
      } else {
        _enterCtrl.forward();
      }
      if (!reduce && widget.showProgressBar && widget.duration > Duration.zero) {
        _progressCtrl = AnimationController(
          vsync: this,
          duration: widget.duration,
          value: 1.0,
        )..reverse();
      }
      _hideTimer = Timer(widget.duration, _beginDismiss);
    } else if (reduce) {
      if (_enterCtrl.status == AnimationStatus.forward) {
        _enterCtrl.value = 1.0;
      }
      _progressCtrl?.stop();
    }
  }

  @override
  void dispose() {
    widget.onDisposed();
    _hideTimer?.cancel();
    _hideTimer = null;
    _progressCtrl?.dispose();
    _snapBackCtrl.dispose();
    _dragOffsetNotifier.dispose();
    _enterCtrl.dispose();
    super.dispose();
  }

  void _beginDismiss() {
    if (_dismissing || !mounted) return;
    _dismissing = true;
    _hideTimer?.cancel();
    _hideTimer = null;
    _snapBackCtrl.stop();
    _progressCtrl?.stop();
    if (_reduceMotion) {
      widget.onFinished();
      return;
    }
    _enterCtrl.reverse().whenComplete(() {
      if (mounted) widget.onFinished();
    });
  }

  void _handleActionTap() {
    if (_actionTriggered || _dismissing) return;
    _actionTriggered = true;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    widget.onAction?.call();
    _beginDismiss();
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    if (_dismissing) return;
    if (_snapBackCtrl.isAnimating) {
      _snapBackCtrl.stop();
    }
    _dragOffsetNotifier.value =
        (_dragOffsetNotifier.value + details.delta.dy).clamp(-56.0, 12.0);
  }

  void _handleVerticalDragEnd(DragEndDetails details) {
    if (_dismissing) return;
    final velocity = details.primaryVelocity ?? 0.0;
    final double curY = _dragOffsetNotifier.value;
    if (curY <= -18.0 || velocity <= -240.0) {
      _beginDismiss();
    } else if (_reduceMotion || curY.abs() < 0.5) {
      _dragOffsetNotifier.value = 0.0;
    } else {
      _snapStartY = curY;
      _snapBackCtrl.forward(from: 0.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final double topInset = MediaQuery.paddingOf(context).top;
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final bool reduceMotion = _reduceMotion;
    final double topOffset = topInset + 8.0;
    final double maxWidth = mathMaxWidth(screenWidth);
    final bool isLight = widget.theme.isLight;
    final Color pillBg = isLight
        ? widget.theme.controlActiveBg
        : widget.theme.glassFillElevated;
    final Color pillFg = isLight
        ? widget.theme.controlActiveFg
        : widget.theme.textPrimary;
    final Color pillIcon = isLight
        ? Color.lerp(widget.theme.accent, pillFg, 0.36)!
        : widget.theme.accent;
    final Color pillBorder = isLight
        ? pillFg.withValues(alpha: 0.14)
        : widget.theme.cardBorderColor;
    final Color actionBg = isLight
        ? pillFg.withValues(alpha: 0.14)
        : widget.theme.accent.withValues(alpha: 0.18);
    final Color actionFg = isLight ? pillFg : widget.theme.accent;
    final bool stackActionBelow =
        widget.actionLabel != null && (textScale >= 1.45 || screenWidth <= 325);

    Widget? actionButton;
    if (widget.actionLabel != null) {
      actionButton = Semantics(
        button: true,
        excludeSemantics: true,
        label: widget.actionLabel,
        child: GestureDetector(
          key: widget.actionKey ?? const Key('glass_toast_action_btn'),
          behavior: HitTestBehavior.opaque,
          onTap: _handleActionTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: 44,
              minHeight: 44,
              maxWidth: maxWidth * (stackActionBelow ? 0.85 : 0.42),
            ),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: actionBg,
                ),
                child: Text(
                  widget.actionLabel!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w600,
                    color: actionFg,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final Widget messageRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (widget.icon != null) ...<Widget>[
          Icon(
            widget.icon,
            size: 15,
            color: pillIcon,
          ),
          const SizedBox(width: 7),
        ],
        Flexible(
          child: Text(
            widget.message,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.metaStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: pillFg,
            ),
          ),
        ),
        if (!stackActionBelow && actionButton != null) ...<Widget>[
          const SizedBox(width: 8),
          actionButton,
        ],
      ],
    );

    final Widget bodyLayout = stackActionBelow && actionButton != null
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              messageRow,
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: actionButton,
              ),
            ],
          )
        : messageRow;

    final Widget pillContent = Container(
      key: widget.toastKey,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: pillBg,
        borderRadius: BorderRadius.circular(widget.showProgressBar ? 20 : 999),
        border: Border.all(
          color: pillBorder,
          width: widget.theme.cardBorderWidth,
        ),
        boxShadow: widget.theme.opticalCardShadows(
          compact: true,
          elevation: 1.0,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                widget.actionLabel != null && !stackActionBelow ? 4 : 10,
                widget.actionLabel != null ? 8 : 16,
                widget.showProgressBar
                    ? (widget.actionLabel != null && !stackActionBelow
                        ? 5.5
                        : 10.5)
                    : (widget.actionLabel != null && !stackActionBelow
                        ? 4
                        : 10),
              ),
              child: bodyLayout,
            ),
            if (widget.showProgressBar && !reduceMotion && _progressCtrl != null)
              Positioned(
                left: 16,
                right: 16,
                bottom: 0,
                height: 1.5,
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _progressCtrl!,
                      builder: (context, child) {
                        return Transform.scale(
                          alignment: Alignment.centerLeft,
                          scaleX: _progressCtrl!.value.clamp(0.0, 1.0),
                          scaleY: 1.0,
                          child: child,
                        );
                      },
                      child: ColoredBox(
                        color: pillIcon,
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    final Widget pillCard = RepaintBoundary(
      child: widget.interactive
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: _handleVerticalDragUpdate,
              onVerticalDragEnd: _handleVerticalDragEnd,
              child: pillContent,
            )
          : IgnorePointer(child: pillContent),
    );

    return Positioned(
      top: topOffset,
      left: 20,
      right: 20,
      child: IgnorePointer(
        ignoring: !widget.interactive,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Semantics(
              liveRegion: true,
              label: widget.message,
              child: FadeTransition(
                opacity: _fadeAnim,
                child: AnimatedBuilder(
                  animation: _transformListenable,
                  builder: (context, child) {
                    final double enterDy = reduceMotion
                        ? 0.0
                        : (1.0 - _fadeAnim.value) * -10.0;
                    return Transform.translate(
                      offset: Offset(0, enterDy + _dragOffsetNotifier.value),
                      child: child,
                    );
                  },
                  child: pillCard,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  double mathMaxWidth(double screenWidth) {
    final w = screenWidth - 48.0;
    return w > 180.0 ? w : screenWidth;
  }
}
