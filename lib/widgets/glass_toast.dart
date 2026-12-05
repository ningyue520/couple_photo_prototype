import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// 全站顶部悬浮液态玻璃轻提示：
/// 替代默认底部 SnackBar，绝不遮挡底部悬浮 Dock，并在页面销毁或替换时安全释放定时器。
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
    Duration duration = const Duration(milliseconds: 1600),
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null || !overlay.mounted) return;

    dismiss();

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayCtx) => _GlassToastOverlayItem(
        message: message,
        theme: theme,
        icon: icon,
        duration: duration,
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
    this.icon,
  });

  final String message;
  final AdaptivePhotoTheme theme;
  final IconData? icon;
  final Duration duration;
  final VoidCallback onFinished;

  @override
  State<_GlassToastOverlayItem> createState() => _GlassToastOverlayItemState();
}

class _GlassToastOverlayItemState extends State<_GlassToastOverlayItem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _fadeAnim;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..forward();
    _fadeAnim = Tween<double>(begin: 0.0, end: 1.0)
        .chain(CurveTween(curve: Curves.easeOutCubic))
        .animate(_ctrl);

    _hideTimer = Timer(widget.duration, () {
      if (!mounted) return;
      _ctrl.reverse().whenComplete(() {
        if (mounted) widget.onFinished();
      });
    });
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _hideTimer = null;
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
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

    return Positioned(
      top: topOffset,
      left: 20,
      right: 20,
      child: IgnorePointer(
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: FadeTransition(
              opacity: _fadeAnim,
              child: AnimatedBuilder(
                animation: _fadeAnim,
                builder: (context, child) => Transform.translate(
                  offset: Offset(0, (1.0 - _fadeAnim.value) * -10.0),
                  child: child,
                ),
                child: RepaintBoundary(
                  child: Container(
                    decoration: BoxDecoration(
                      color: pillBg,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: pillBorder,
                        width: widget.theme.cardBorderWidth,
                      ),
                      boxShadow: widget.theme.opticalCardShadows(
                        compact: true,
                        elevation: 1.0,
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    child: Material(
                      type: MaterialType.transparency,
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
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: pillFg,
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
        ),
      ),
    );
  }

  double mathMaxWidth(double screenWidth) {
    final w = screenWidth - 48.0;
    return w > 180.0 ? w : screenWidth;
  }
}
