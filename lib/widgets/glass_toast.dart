import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import 'liquid_glass.dart';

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
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..forward();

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
    final Color pillBg =
        isLight ? const Color(0xFF221E1B) : const Color(0xFFFAF7F2);
    final Color pillFg =
        isLight ? const Color(0xFFFAF7F2) : const Color(0xFF1A1715);
    final Color pillIcon = isLight
        ? Color.lerp(widget.theme.accent, Colors.white, 0.32)!
        : widget.theme.accent;

    return Positioned(
      top: topOffset,
      left: 20,
      right: 20,
      child: IgnorePointer(
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: AnimatedBuilder(
              animation: _ctrl,
              builder: (context, child) {
                final t = Curves.easeOutCubic.transform(_ctrl.value);
                return Opacity(
                  opacity: t.clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(0, (1.0 - t) * -10.0),
                    child: child,
                  ),
                );
              },
              child: RepaintBoundary(
                child: LiquidGlassContainer(
                  theme: widget.theme,
                  borderRadius: 999,
                  blurSigma: 0,
                  enableBlur: false,
                  isDark: isLight,
                  fillColor: pillBg,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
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
    );
  }

  double mathMaxWidth(double screenWidth) {
    final w = screenWidth - 48.0;
    return w > 180.0 ? w : screenWidth;
  }
}
