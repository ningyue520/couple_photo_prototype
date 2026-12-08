import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';

/// 全屏主题平滑过渡容器（V11.2 Snapshot Cross-Fade 单帧 GPU 截图交叉淡化）：
/// - 切主题瞬间通过外层 `RepaintBoundary.toImageSync()` 捕获旧主题单帧画面覆盖顶层；
/// - 底层一次性直达目标新主题（整棵子树仅重建 1 次，0 逐帧全树重建 / 0 逐帧 GLSL 重算）；
/// - 顶层旧画面在 `220ms` 内通过纯 GPU 合成 `FadeTransition` 平滑淡出，结束后立即 `dispose()` 释放显存；
/// - 在不支持同步截图或未完成首次绘制的环境下自动安全兜底为快速直接切换，绝不抛异常；
/// - 严格尊重系统 `reduceMotion`。
class AdaptiveThemeTransition extends StatefulWidget {
  const AdaptiveThemeTransition({
    super.key,
    required this.theme,
    required this.builder,
    this.duration = const Duration(milliseconds: 220),
    this.curve = Curves.easeOutCubic,
  });

  final AdaptivePhotoTheme theme;
  final Widget Function(BuildContext context, AdaptivePhotoTheme resolvedTheme)
      builder;
  final Duration duration;
  final Curve curve;

  /// 查询外层是否正在进行 `AdaptiveThemeTransition` 主题过渡，
  /// 供底层画布在切主题瞬间跳过无谓的额外内部插值。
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
  static const Duration _maxCrossFadeDuration = Duration(milliseconds: 220);

  final GlobalKey _captureKey = GlobalKey();
  late final AnimationController _controller;
  late CurvedAnimation _curved;
  late Animation<double> _overlayOpacity;
  final ValueNotifier<ui.Image?> _snapshotNotifier = ValueNotifier<ui.Image?>(
    null,
  );
  Size? _snapshotLogicalSize;
  final List<ui.Image> _pendingDisposeImages = <ui.Image>[];
  bool _isTransitioning = false;

  Duration get _effectiveDuration {
    if (widget.duration <= Duration.zero) return Duration.zero;
    return widget.duration <= _maxCrossFadeDuration
        ? widget.duration
        : _maxCrossFadeDuration;
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: _effectiveDuration,
      value: 1.0,
    )..addStatusListener(_handleAnimationStatus);
    _curved = CurvedAnimation(parent: _controller, curve: widget.curve);
    _overlayOpacity = Tween<double>(begin: 1.0, end: 0.0).animate(_curved);
  }

  void _retireCurrentSnapshot({bool stopController = false}) {
    if (stopController) {
      _controller.stop();
      _controller.value = 1.0;
    }
    final ui.Image? retiring = _snapshotNotifier.value;
    _isTransitioning = false;
    _snapshotLogicalSize = null;
    if (retiring != null) {
      // 仅更新局部 ValueNotifier 卸载顶层快照，绝不触发外层 setState 二次整树重建。
      _snapshotNotifier.value = null;
      _disposeImageSafelyAfterFrame(retiring);
    }
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      if (_snapshotNotifier.value != null || _isTransitioning) {
        _retireCurrentSnapshot();
      }
    }
  }

  void _disposeImageSafelyAfterFrame(ui.Image image) {
    _pendingDisposeImages.add(image);
    try {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (_pendingDisposeImages.remove(image)) {
          try {
            image.dispose();
          } catch (_) {}
        }
      });
    } catch (_) {
      if (_pendingDisposeImages.remove(image)) {
        try {
          image.dispose();
        } catch (_) {}
      }
    }
  }

  ({ui.Image image, Size logicalSize})? _tryCaptureCurrentSnapshot() {
    final RenderObject? renderObject =
        _captureKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) {
      return null;
    }
    if (!renderObject.hasSize ||
        renderObject.size.isEmpty ||
        renderObject.debugNeedsPaint) {
      return null;
    }
    try {
      final double dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
      final double pixelRatio = dpr.clamp(1.0, 1.5);
      final ui.Image image = renderObject.toImageSync(pixelRatio: pixelRatio);
      return (image: image, logicalSize: renderObject.size);
    } catch (_) {
      return null;
    }
  }

  @override
  void didUpdateWidget(covariant AdaptiveThemeTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.curve != widget.curve) {
      _curved.dispose();
      _curved = CurvedAnimation(parent: _controller, curve: widget.curve);
      _overlayOpacity = Tween<double>(begin: 1.0, end: 0.0).animate(_curved);
    }
    if (oldWidget.duration != widget.duration) {
      _controller.duration = _effectiveDuration;
    }

    // 严格仅当主题包 ID 真正切换时才触发单帧 GPU 快照交叉淡化，
    // 防止过渡期间封面异步取色引起的 accent 微变二次重截闪跳。
    final bool isPackChanged = oldWidget.theme.pack.id != widget.theme.pack.id;
    if (!isPackChanged) {
      return;
    }

    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Duration duration = _effectiveDuration;
    if (reduceMotion || duration <= Duration.zero) {
      _retireCurrentSnapshot(stopController: true);
      return;
    }

    final captured = _tryCaptureCurrentSnapshot();
    final ui.Image? previousSnapshot = _snapshotNotifier.value;
    if (captured == null) {
      // 测试环境或未完成首次绘制时安全降级为一步直接切换，零异常不卡顿。
      _retireCurrentSnapshot(stopController: true);
      return;
    }

    _snapshotLogicalSize = captured.logicalSize;
    _isTransitioning = true;
    _snapshotNotifier.value = captured.image;
    if (previousSnapshot != null) {
      _disposeImageSafelyAfterFrame(previousSnapshot);
    }
    _controller
      ..duration = duration
      ..forward(from: 0.0);
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleAnimationStatus);
    _curved.dispose();
    _controller.dispose();
    final ui.Image? snapshot = _snapshotNotifier.value;
    _snapshotNotifier.dispose();
    try {
      snapshot?.dispose();
    } catch (_) {}
    final List<ui.Image> pending = List<ui.Image>.of(_pendingDisposeImages);
    _pendingDisposeImages.clear();
    for (final image in pending) {
      try {
        image.dispose();
      } catch (_) {}
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    return _ThemeTransitionStatusScope(
      isTransitioning: _isTransitioning && !reduceMotion,
      child: Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          RepaintBoundary(
            key: _captureKey,
            child: widget.builder(context, widget.theme),
          ),
          if (!reduceMotion)
            ValueListenableBuilder<ui.Image?>(
              valueListenable: _snapshotNotifier,
              builder: (context, snapshot, _) {
                if (snapshot == null) {
                  return const SizedBox.shrink();
                }
                return Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final Size? snapSize = _snapshotLogicalSize;
                      if (snapSize != null &&
                          ((constraints.maxWidth - snapSize.width).abs() >
                                  2.0 ||
                              (constraints.maxHeight - snapSize.height).abs() >
                                  2.0)) {
                        // 过渡期发生横竖屏旋转或分屏拖拽：立即弃用旧比例快照，杜绝拉扁残影。
                        SchedulerBinding.instance.addPostFrameCallback((_) {
                          if (mounted &&
                              identical(_snapshotNotifier.value, snapshot)) {
                            _retireCurrentSnapshot(stopController: true);
                          }
                        });
                        return const SizedBox.shrink();
                      }
                      return ExcludeSemantics(
                        child: IgnorePointer(
                          child: RepaintBoundary(
                            child: FadeTransition(
                              opacity: _overlayOpacity,
                              child: RawImage(
                                image: snapshot,
                                fit: BoxFit.fill,
                                filterQuality: FilterQuality.low,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
