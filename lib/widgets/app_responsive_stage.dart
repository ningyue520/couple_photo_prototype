import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/app_window_spec.dart';

/// V11.5 全站统一响应式版心容器。
///
/// 强制遵守「外层 `Center + ConstrainedBox(maxWidth)`、内层 `Padding(horizontal)`」
/// 的同构层级，使同页顶栏、Tab 条与正文 Sliver 共享完全一致的左右版心基准线，
/// 从根源杜绝 20~40dp 阶梯错位及超宽屏无限拉伸。
class AppResponsiveStage extends StatelessWidget {
  const AppResponsiveStage({
    super.key,
    required this.spec,
    required this.child,
    this.maxWidth,
    this.horizontalPadding,
    this.topPadding = 0.0,
    this.bottomPadding = 0.0,
  });

  final AppWindowSpec spec;
  final Widget child;
  final double? maxWidth;
  final double? horizontalPadding;
  final double topPadding;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final double effectiveMaxWidth = maxWidth ?? spec.contentMaxWidth;
    final double hPad = math.max(
      0.0,
      horizontalPadding ?? spec.horizontalPadding,
    );
    final double effectiveTop = math.max(0.0, topPadding);
    final double effectiveBottom = math.max(0.0, bottomPadding);

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: effectiveMaxWidth),
        child: SizedBox(
          width: double.infinity,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              hPad,
              effectiveTop,
              hPad,
              effectiveBottom,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 将普通盒模型子节点包装为遵循 [AppResponsiveStage] 统一版心基准的 Sliver。
Widget buildResponsiveStageSliver({
  required AppWindowSpec spec,
  required Widget child,
  double? maxWidth,
  double? horizontalPadding,
  double topPadding = 0.0,
  double bottomPadding = 0.0,
}) {
  return SliverToBoxAdapter(
    child: AppResponsiveStage(
      spec: spec,
      maxWidth: maxWidth,
      horizontalPadding: horizontalPadding,
      topPadding: topPadding,
      bottomPadding: bottomPadding,
      child: child,
    ),
  );
}

/// 将任意 Sliver（如 `SliverList`、`SliverGrid`）约束到与 [AppResponsiveStage]
/// 像素级一致的居中版心与水平留白中，避免 `SliverPadding` 套在外层导致错位。
Widget buildResponsiveStageSliverWrapper({
  required AppWindowSpec spec,
  required Widget sliver,
  double? maxWidth,
  double? horizontalPadding,
  double topPadding = 0.0,
  double bottomPadding = 0.0,
}) {
  final double effectiveMaxWidth = maxWidth ?? spec.contentMaxWidth;
  final double hPad = math.max(
    0.0,
    horizontalPadding ?? spec.horizontalPadding,
  );
  final double effectiveTop = math.max(0.0, topPadding);
  final double effectiveBottom = math.max(0.0, bottomPadding);

  return SliverLayoutBuilder(
    builder: (context, constraints) {
      final double crossExtent = constraints.crossAxisExtent;
      final double stageWidth = effectiveMaxWidth.isFinite
          ? math.min(crossExtent, effectiveMaxWidth)
          : crossExtent;
      final double outerSide = math.max(0.0, (crossExtent - stageWidth) / 2.0);
      final double totalHorizontal = outerSide + hPad;
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(
          totalHorizontal,
          effectiveTop,
          totalHorizontal,
          effectiveBottom,
        ),
        sliver: sliver,
      );
    },
  );
}

/// 动态列数防黑洞守卫。
///
/// 防止卡片数量极少（如 1~2 项）时宽屏仍硬开 3~4 列造成右侧大片空白黑洞。
int resolveAdaptiveGridColumns({
  required int maxColumns,
  required int itemCount,
  int minColumns = 1,
}) {
  final int safeMax = math.max(1, maxColumns);
  final int safeMin = minColumns.clamp(1, safeMax);
  final int safeCount = math.max(0, itemCount);
  return math.min(safeMax, math.max(safeMin, safeCount));
}

/// 局部安全字号限缩工具。
///
/// 用于紧凑按钮、徽标、顶栏与卡片元信息行，防止系统 1.5x~2.0x 大字号导致垂直裁切或溢出。
Widget clampResponsiveTextScale({
  required BuildContext context,
  required Widget child,
  double maxScale = 1.25,
}) {
  final double safeMax = maxScale.isFinite && maxScale >= 1.0 ? maxScale : 1.0;
  return MediaQuery.withClampedTextScaling(
    maxScaleFactor: safeMax,
    child: child,
  );
}

/// Layout constraints are authoritative while embedding metrics settle.
class AppViewportGuard extends StatefulWidget {
  const AppViewportGuard({super.key, required this.child});
  final Widget child;
  @override
  State<AppViewportGuard> createState() => _AppViewportGuardState();
}

class _AppViewportGuardState extends State<AppViewportGuard>
    with WidgetsBindingObserver {
  bool _started = false;
  bool _pending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshAfterLayout();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() => _refreshAfterLayout();
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshAfterLayout();
  }

  void _refreshAfterLayout() {
    if (_pending) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        final size = bounds.isTight && bounds.biggest.isFinite
            ? bounds.biggest
            : media.size;
        if (!_started && size.isEmpty) return const SizedBox.shrink();
        _started = true;
        return MediaQuery(
          data: media.copyWith(size: size),
          child: widget.child,
        );
      },
    );
  }
}
