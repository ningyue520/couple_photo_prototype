import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// 静态小格阵无滚动布局组件（V9.0-M1）：
/// 替代 `GridView(shrinkWrap: true, physics: NeverScrollableScrollPhysics())`，
/// 消除嵌套 `Viewport` 与二次全量测量开销，同时 100% 保持等宽列与纵横比视觉一致。
class StaticMatrixGrid extends StatelessWidget {
  const StaticMatrixGrid({
    super.key,
    required this.crossAxisCount,
    required this.children,
    this.mainAxisSpacing = 0.0,
    this.crossAxisSpacing = 0.0,
    this.childAspectRatio = 1.0,
  }) : assert(crossAxisCount > 0);

  final int crossAxisCount;
  final List<Widget> children;
  final double mainAxisSpacing;
  final double crossAxisSpacing;
  final double childAspectRatio;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final rowCount = (children.length + crossAxisCount - 1) ~/ crossAxisCount;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int row = 0; row < rowCount; row++) ...<Widget>[
          if (row > 0 && mainAxisSpacing > 0) SizedBox(height: mainAxisSpacing),
          Row(
            children: <Widget>[
              for (int col = 0; col < crossAxisCount; col++) ...<Widget>[
                if (col > 0 && crossAxisSpacing > 0)
                  SizedBox(width: crossAxisSpacing),
                Expanded(
                  child: _buildCell(row * crossAxisCount + col),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildCell(int index) {
    if (index >= children.length) {
      return AspectRatio(
        aspectRatio: childAspectRatio,
        child: const SizedBox.shrink(),
      );
    }
    return AspectRatio(
      aspectRatio: childAspectRatio,
      child: children[index],
    );
  }
}

/// 弹窗自适应有界懒加载列表容器（V9.0-M1）：
/// 替代弹窗 `Flexible(child: ListView(shrinkWrap: true))`：
/// - 条目较少时高度贴合估算内容高度，避免弹窗出现大块空白；
/// - 条目较多时封顶于可用最大高度，且内部 `ListView` 关闭 `shrinkWrap` 实现真视口懒加载。
class BoundedLazyList extends StatelessWidget {
  const BoundedLazyList({
    super.key,
    required this.itemCount,
    required this.estimatedItemExtent,
    required this.child,
    this.verticalPadding = 0.0,
    this.fallbackMaxHeight = 360.0,
  });

  final int itemCount;
  final double estimatedItemExtent;
  final double verticalPadding;
  final double fallbackMaxHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (itemCount <= 0) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final double maxAvailable = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : fallbackMaxHeight;
        final double desired =
            itemCount * estimatedItemExtent + verticalPadding;
        final double resolvedHeight = math.max(
          0.0,
          math.min(desired, maxAvailable),
        );
        return SizedBox(
          height: resolvedHeight,
          child: child,
        );
      },
    );
  }
}
