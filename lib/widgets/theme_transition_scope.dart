import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';

/// 全屏主题平滑过渡容器（V9.0-M1 `S3` & V9.0-M2 昼夜随光底座）：
/// 当 `theme` 的主题包或核心底色发生切换时，通过 `GalleryThemePack.lerp` 在 `280ms` 内
/// 平滑插值底布、卡片、文字与发丝描边，避免切主题/昼夜切换硬跳闪屏；
/// 稳态下零动画、零多余重建；严格尊重系统 `reduceMotion`。
class AdaptiveThemeTransition extends StatefulWidget {
  const AdaptiveThemeTransition({
    super.key,
    required this.theme,
    required this.builder,
    this.duration = AppMotion.themeTransition,
    this.curve = AppMotion.themeTransitionCurve,
  });

  final AdaptivePhotoTheme theme;
  final Widget Function(BuildContext context, AdaptivePhotoTheme resolvedTheme)
      builder;
  final Duration duration;
  final Curve curve;

  /// 查询外层是否正在进行 `AdaptiveThemeTransition` 逐帧主题过渡，
  /// 供 `SilkShaderCanvas` 等底层画布直接贴合外层插值而避免双重动画叠加。
  static bool isAnimatingOf(BuildContext context) {
    final scope = context
        .getInheritedWidgetOfExactType<_ThemeTransitionStatusScope>();
    return scope?.isTransitioning ?? false;
  }

  @override
  State<AdaptiveThemeTransition> createState() =>
      _AdaptiveThemeTransitionState();
}

class _ThemeTransitionStatusScope extends InheritedWidget {
  const _ThemeTransitionStatusScope({
    required this.isTransitioning,
    required super.child,
  });

  final bool isTransitioning;

  @override
  bool updateShouldNotify(covariant _ThemeTransitionStatusScope oldWidget) =>
      oldWidget.isTransitioning != isTransitioning;
}

class _AdaptiveThemeTransitionState extends State<AdaptiveThemeTransition>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late CurvedAnimation _curved;
  late AdaptivePhotoTheme _fromTheme;
  late AdaptivePhotoTheme _toTheme;

  @override
  void initState() {
    super.initState();
    _fromTheme = widget.theme;
    _toTheme = widget.theme;
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: 1.0,
    );
    _curved = CurvedAnimation(parent: _controller, curve: widget.curve);
  }

  bool _shouldAnimateBetween(AdaptivePhotoTheme a, AdaptivePhotoTheme b) {
    return a.pack.id != b.pack.id ||
        a.pack.canvasBase != b.pack.canvasBase ||
        a.pack.cardSurface != b.pack.cardSurface ||
        a.accent != b.accent;
  }

  @override
  void didUpdateWidget(covariant AdaptiveThemeTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.curve != widget.curve) {
      _curved.dispose();
      _curved = CurvedAnimation(parent: _controller, curve: widget.curve);
    }
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
    }

    if (!_shouldAnimateBetween(_toTheme, widget.theme)) {
      _toTheme = widget.theme;
      if (!_controller.isAnimating) {
        _fromTheme = widget.theme;
      }
      return;
    }

    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    if (reduceMotion || widget.duration <= Duration.zero) {
      _controller.stop();
      _fromTheme = widget.theme;
      _toTheme = widget.theme;
      _controller.value = 1.0;
      return;
    }

    // 仅当切换主题包（或核心底色显著变化）时触发柔和过渡，避免连续手势滑动期间反复重启动画。
    final bool isPackChanged = _toTheme.pack.id != widget.theme.pack.id;
    if (!isPackChanged && !_controller.isAnimating) {
      _fromTheme = widget.theme;
      _toTheme = widget.theme;
      _controller.value = 1.0;
      return;
    }

    _fromTheme = AdaptivePhotoTheme.lerp(_fromTheme, _toTheme, _curved.value);
    _toTheme = widget.theme;
    _controller
      ..duration = widget.duration
      ..forward(from: 0.0);
  }

  @override
  void dispose() {
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final bool isTransitioning = _controller.value < 0.999;
        final resolved = !isTransitioning
            ? _toTheme
            : AdaptivePhotoTheme.lerp(_fromTheme, _toTheme, _curved.value);
        return _ThemeTransitionStatusScope(
          isTransitioning: isTransitioning,
          child: widget.builder(context, resolved),
        );
      },
    );
  }
}
