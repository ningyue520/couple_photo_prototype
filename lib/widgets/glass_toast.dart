import 'dart:async';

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

  static void dismiss() {
    final entry = _activeEntry;
    _activeEntry = null;
    if (entry != null) {
      try {
        entry.remove();
      } catch (_) {}
      try {
        entry.dispose();
      } catch (_) {}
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
    final overlay =
        Overlay.maybeOf(context, rootOverlay: true) ??
        (context is StatefulElement && context.state is OverlayState
            ? context.state as OverlayState
            : null);
    if (overlay == null || !overlay.mounted) return;

    dismiss();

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
        onFinished: () {
          if (identical(_activeEntry, entry)) {
            _activeEntry = null;
          }
          try {
            entry.remove();
          } catch (_) {}
          try {
            entry.dispose();
          } catch (_) {}
        },
      ),
    );
    _activeEntry = entry;
    overlay.insert(entry);
  }
}

class _GlassToastOverlayItem extends StatefulWidget {
  const _GlassToastOverlayItem({
    required this.message,
    required this.theme,
    required this.duration,
    required this.onFinished,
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
  AnimationController? _progressCtrl;
  Timer? _hideTimer;
  double _dragOffsetY = 0.0;
  bool _dismissing = false;
  bool _actionTriggered = false;

  @override
  void initState() {
    super.initState();
    _enterCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..forward();
    _fadeAnim = Tween<double>(begin: 0.0, end: 1.0)
        .chain(CurveTween(curve: Curves.easeOutCubic))
        .animate(_enterCtrl);

    if (widget.showProgressBar && widget.duration > Duration.zero) {
      _progressCtrl = AnimationController(
        vsync: this,
        duration: widget.duration,
        value: 1.0,
      )..reverse();
    }

    _hideTimer = Timer(widget.duration, _beginDismiss);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _hideTimer = null;
    _progressCtrl?.dispose();
    _enterCtrl.dispose();
    super.dispose();
  }

  void _beginDismiss() {
    if (_dismissing || !mounted) return;
    _dismissing = true;
    _hideTimer?.cancel();
    _hideTimer = null;
    _progressCtrl?.stop();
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
    setState(() {
      _dragOffsetY = (_dragOffsetY + details.delta.dy).clamp(-56.0, 12.0);
    });
  }

  void _handleVerticalDragEnd(DragEndDetails details) {
    if (_dismissing) return;
    final velocity = details.primaryVelocity ?? 0.0;
    if (_dragOffsetY <= -18.0 || velocity <= -240.0) {
      _beginDismiss();
    } else {
      setState(() => _dragOffsetY = 0.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final double topOffset = media.padding.top + 8.0;
    final double maxWidth = mathMaxWidth(media.size.width);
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
                10,
                widget.actionLabel != null ? 10 : 16,
                widget.showProgressBar ? 10.5 : 10,
              ),
              child: Row(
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
                  if (widget.actionLabel != null) ...<Widget>[
                    const SizedBox(width: 10),
                    Semantics(
                      button: true,
                      label: widget.actionLabel,
                      child: GestureDetector(
                        key: widget.actionKey ??
                            const Key('glass_toast_action_btn'),
                        behavior: HitTestBehavior.opaque,
                        onTap: _handleActionTap,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: actionBg,
                          ),
                          child: Text(
                            widget.actionLabel!,
                            maxLines: 1,
                            softWrap: false,
                            style: ThemeTypography.metaStyle(
                              fontSize: 12.2,
                              fontWeight: FontWeight.w600,
                              color: actionFg,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (widget.showProgressBar && _progressCtrl != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 1.5,
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _progressCtrl!,
                    builder: (context, _) {
                      return Align(
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: _progressCtrl!.value.clamp(0.0, 1.0),
                          heightFactor: 1.0,
                          child: ColoredBox(color: pillIcon),
                        ),
                      );
                    },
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
                  animation: _fadeAnim,
                  builder: (context, child) {
                    final double enterDy = reduceMotion
                        ? 0.0
                        : (1.0 - _fadeAnim.value) * -10.0;
                    return Transform.translate(
                      offset: Offset(0, enterDy + _dragOffsetY),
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
