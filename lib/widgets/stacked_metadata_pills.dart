import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';

/// 单枚叠放元信息胶囊数据描述。
@immutable
class MetadataPillSpec {
  const MetadataPillSpec({
    required this.label,
    this.icon,
    this.highlighted = false,
  });

  final String label;
  final IconData? icon;
  final bool highlighted;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is MetadataPillSpec &&
            other.label == label &&
            other.icon == icon &&
            other.highlighted == highlighted;
  }

  @override
  int get hashCode => Object.hash(label, icon, highlighted);
}

/// 恋爱百事志清单行右侧「叠放元信息胶囊」：
/// - 收起态：最多 3 枚低饱和圆角小胶囊向右错位折扇式轻微叠放（后枚覆压前枚尾部约 14–16dp，
///   每枚外圈带 `1.4px` 卡片背景色描边切割，形成极净层叠层次）；
/// - 轻点胶囊组（或平板外设鼠标/触控笔悬停 `MouseRegion`），由弹簧
///   `SpringSimulation(1, 360, 29)` 驱动 3 枚胶囊在右对齐固定槽位内纯 `paint` 阶段平滑
///   向左弹性舒展为完整独立间距 `5dp`，120Hz 动画全程零 `markNeedsLayout()` 冒泡重排整行；
/// - 开启 `reduceMotion` 下无过冲直达；触感 `light_tap`；
/// - 极端窄屏（如 `320×568 @1.5x`）下按安全最小骨架宽优先收紧单枚文本省略，避免溢出与缩成蚂蚁字；
/// - 外包 `44×44dp` 透明舒适热区与 `RepaintBoundary`，零实时高斯模糊。
class StackedMetadataPills extends StatefulWidget {
  const StackedMetadataPills({
    super.key,
    required this.pills,
    required this.expanded,
    required this.onToggle,
    required this.theme,
    this.cardBackgroundColor,
    this.maxWidth,
    this.compact = false,
  });

  final List<MetadataPillSpec> pills;
  final bool expanded;
  final VoidCallback onToggle;
  final AdaptivePhotoTheme theme;
  final Color? cardBackgroundColor;
  final double? maxWidth;
  final bool compact;

  @override
  State<StackedMetadataPills> createState() => _StackedMetadataPillsState();
}

class _StackedMetadataPillsState extends State<StackedMetadataPills>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _expandSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 29.0,
  );
  static const double _minReadableScale = 0.85;

  late final AnimationController _controller;
  bool _hovered = false;
  bool _suppressHoverUntilExit = false;
  bool _slotExpanded = false;
  bool _lastEffectiveExpanded = false;

  bool get _effectiveExpanded =>
      widget.expanded || (_hovered && !_suppressHoverUntilExit);

  @override
  void initState() {
    super.initState();
    _slotExpanded = widget.expanded;
    _lastEffectiveExpanded = _effectiveExpanded;
    _controller = AnimationController.unbounded(
      vsync: this,
      value: widget.expanded ? 1.0 : 0.0,
    )..addStatusListener(_handleAnimationStatus);
  }

  @override
  void didUpdateWidget(covariant StackedMetadataPills oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pills.isEmpty) {
      _controller.stop();
      _hovered = false;
      _suppressHoverUntilExit = false;
      _slotExpanded = false;
      _lastEffectiveExpanded = false;
      return;
    }
    if (oldWidget.expanded && !widget.expanded && _hovered) {
      _suppressHoverUntilExit = true;
    } else if (widget.expanded) {
      _suppressHoverUntilExit = false;
    }
    _syncEffectiveExpanded();
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleAnimationStatus);
    _controller.dispose();
    super.dispose();
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if ((status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) &&
        !_effectiveExpanded &&
        _slotExpanded &&
        mounted) {
      setState(() {
        _slotExpanded = false;
      });
    }
  }

  void _syncEffectiveExpanded() {
    final bool nextEffective = _effectiveExpanded;
    if (_lastEffectiveExpanded != nextEffective) {
      _lastEffectiveExpanded = nextEffective;
      _animateTo(nextEffective);
    }
  }

  void _setHovered(bool nextHovered) {
    if (_hovered == nextHovered) return;
    _hovered = nextHovered;
    _suppressHoverUntilExit = false;
    _syncEffectiveExpanded();
  }

  void _animateTo(bool expand) {
    final double target = expand ? 1.0 : 0.0;
    if (AppMotion.reduceMotionOf(context)) {
      _controller.stop();
      _controller.value = target;
      if (_slotExpanded != expand && mounted) {
        setState(() {
          _slotExpanded = expand;
        });
      }
      return;
    }
    if (expand && !_slotExpanded && mounted) {
      setState(() {
        _slotExpanded = true;
      });
    }
    final double velocity = _controller.velocity.clamp(-4.0, 4.0);
    _controller.stop();
    _controller.animateWith(
      SpringSimulation(_expandSpring, _controller.value, target, velocity),
    );
  }

  void _handleTap() {
    V3HapticsBridge.trigger('light_tap');
    if (widget.expanded && _hovered) {
      _suppressHoverUntilExit = true;
    } else if (!widget.expanded) {
      _suppressHoverUntilExit = false;
    }
    widget.onToggle();
  }

  @override
  Widget build(BuildContext context) {
    final List<MetadataPillSpec> visiblePills = widget.pills.length <= 3
        ? widget.pills
        : widget.pills.sublist(0, 3);
    if (visiblePills.isEmpty) {
      return const SizedBox.shrink();
    }

    final AdaptivePhotoTheme theme = widget.theme;
    final Color cutBorderColor =
        widget.cardBackgroundColor ?? theme.paperFrameBg;
    final bool compact = widget.compact;
    final double targetOverlap = compact ? 14.0 : 16.0;
    final double singlePillMaxW = compact ? 74.0 : 104.0;

    final Color normalBg = theme.isLight
        ? Color.alphaBlend(
            theme.textPrimary.withValues(alpha: 0.065),
            cutBorderColor,
          )
        : Color.alphaBlend(
            Colors.white.withValues(alpha: 0.095),
            cutBorderColor,
          );
    final Color normalFg = theme.textPrimary.withValues(
      alpha: theme.isLight ? 0.72 : 0.84,
    );
    final Color highlightBg = Color.alphaBlend(
      theme.roseInk.withValues(alpha: theme.isLight ? 0.13 : 0.15),
      cutBorderColor,
    );
    final Color highlightFg = theme.roseInk;
    final double pillHorizontalPad = compact ? 6.5 : 8.5;
    final double pillIconSize = compact ? 10.5 : 11.5;
    const double pillBorderWidth = 1.4;
    const double pillIconGap = 2.5;

    final List<double> minPillWidths = List<double>.generate(
      visiblePills.length,
      (index) {
        final bool hasIcon = visiblePills[index].icon != null;
        final double skeletonW =
            pillBorderWidth * 2.0 +
            pillHorizontalPad * 2.0 +
            (hasIcon ? (pillIconSize + pillIconGap) : 0.0);
        // 至少保留骨架宽 + 2dp 供 Flexible(Text) 优雅省略，彻底杜绝 RenderFlex overflow
        return math.max(28.0, skeletonW + 2.0);
      },
      growable: false,
    );

    final List<Widget> pillWidgets = List<Widget>.generate(
      visiblePills.length,
      (index) {
        final MetadataPillSpec spec = visiblePills[index];
        final Color fill = spec.highlighted ? highlightBg : normalBg;
        final Color fg = spec.highlighted ? highlightFg : normalFg;
        return Container(
          constraints: BoxConstraints(
            maxWidth: singlePillMaxW,
            minHeight: compact ? 24.0 : 26.0,
          ),
          padding: EdgeInsets.symmetric(
            horizontal: pillHorizontalPad,
            vertical: compact ? 3.5 : 4.2,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: fill,
            border: Border.all(
              color: cutBorderColor,
              width: pillBorderWidth,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              if (spec.icon != null) ...<Widget>[
                Icon(
                  spec.icon,
                  size: pillIconSize,
                  color: fg.withValues(alpha: fg.a * 0.9),
                ),
                const SizedBox(width: pillIconGap),
              ],
              Flexible(
                child: Text(
                  spec.label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: fg,
                    fontSize: compact ? 10.2 : 11.0,
                    fontWeight: spec.highlighted
                        ? FontWeight.w600
                        : FontWeight.w500,
                    height: 1.15,
                  ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                ),
              ),
            ],
          ),
        );
      },
      growable: false,
    );

    final String semanticsSummary = visiblePills.map((p) => p.label).join('、');

    Widget content = _StackedPillsLayout(
      progressListenable: _controller,
      slotExpanded: _slotExpanded,
      expandedGap: 5.0,
      targetOverlap: targetOverlap,
      minScale: _minReadableScale,
      minPillWidths: minPillWidths,
      children: pillWidgets,
    );

    if (widget.maxWidth != null && widget.maxWidth!.isFinite) {
      content = ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.max(40.0, widget.maxWidth!),
        ),
        child: content,
      );
    }

    return RepaintBoundary(
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.18,
        child: Semantics(
          button: true,
          toggled: widget.expanded,
          expanded: widget.expanded,
          excludeSemantics: true,
          label: widget.expanded
              ? '已展开元信息标签：$semanticsSummary，轻点收拢'
              : '叠放元信息标签：$semanticsSummary，轻点展开',
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => _setHovered(true),
            onExit: (_) => _setHovered(false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _handleTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: 44.0,
                  minHeight: 44.0,
                ),
                child: Align(
                  alignment: Alignment.centerRight,
                  widthFactor: 1.0,
                  heightFactor: 1.0,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5.0),
                    child: content,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StackedPillsLayout extends MultiChildRenderObjectWidget {
  const _StackedPillsLayout({
    required this.progressListenable,
    required this.slotExpanded,
    required this.expandedGap,
    required this.targetOverlap,
    required this.minScale,
    required this.minPillWidths,
    required super.children,
  });

  final Animation<double> progressListenable;
  final bool slotExpanded;
  final double expandedGap;
  final double targetOverlap;
  final double minScale;
  final List<double> minPillWidths;

  @override
  _RenderStackedPillsLayout createRenderObject(BuildContext context) {
    return _RenderStackedPillsLayout(
      progressListenable,
      slotExpanded,
      expandedGap,
      targetOverlap,
      minScale,
      minPillWidths,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderStackedPillsLayout renderObject,
  ) {
    renderObject
      ..progressListenable = progressListenable
      ..slotExpanded = slotExpanded
      ..expandedGap = expandedGap
      ..targetOverlap = targetOverlap
      ..minScale = minScale
      ..minPillWidths = minPillWidths;
  }
}

class _StackedPillsParentData extends ContainerBoxParentData<RenderBox> {}

/// 高性能叠放胶囊渲染对象：
/// - `performLayout` 阶段一次性测量并缓存各胶囊子项尺寸、收起态坐标与展开态坐标，
///   在窄屏受限时按 `minScale` 优先约束单枚子项上限走省略号，避免整组缩成蚂蚁字；
/// - 120Hz 弹簧动画期间直接监听 `progressListenable` 仅触发 `markNeedsPaint()`，
///   在 `paint` 阶段基于固定右对齐槽位计算偏移，**0 次 `markNeedsLayout()`**，不冒泡重排整行。
class _RenderStackedPillsLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _StackedPillsParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _StackedPillsParentData> {
  _RenderStackedPillsLayout(
    this._progressListenable,
    this._slotExpanded,
    this._expandedGap,
    this._targetOverlap,
    this._minScale,
    this._minPillWidths,
  );

  Animation<double> _progressListenable;
  Animation<double> get progressListenable => _progressListenable;
  set progressListenable(Animation<double> value) {
    if (identical(_progressListenable, value)) return;
    if (attached) {
      _progressListenable.removeListener(markNeedsPaint);
    }
    _progressListenable = value;
    if (attached) {
      _progressListenable.addListener(markNeedsPaint);
    }
    markNeedsPaint();
  }

  bool _slotExpanded;
  bool get slotExpanded => _slotExpanded;
  set slotExpanded(bool value) {
    if (_slotExpanded == value) return;
    _slotExpanded = value;
    markNeedsLayout();
  }

  double _expandedGap;
  double get expandedGap => _expandedGap;
  set expandedGap(double value) {
    if (_expandedGap == value) return;
    _expandedGap = value;
    markNeedsLayout();
  }

  double _targetOverlap;
  double get targetOverlap => _targetOverlap;
  set targetOverlap(double value) {
    if (_targetOverlap == value) return;
    _targetOverlap = value;
    markNeedsLayout();
  }

  double _minScale;
  double get minScale => _minScale;
  set minScale(double value) {
    if (_minScale == value) return;
    _minScale = value;
    markNeedsLayout();
  }

  List<double> _minPillWidths;
  List<double> get minPillWidths => _minPillWidths;
  set minPillWidths(List<double> value) {
    if (_listDoubleEquals(_minPillWidths, value)) return;
    _minPillWidths = value;
    markNeedsLayout();
  }

  static bool _listDoubleEquals(List<double> a, List<double> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if ((a[i] - b[i]).abs() > 0.001) return false;
    }
    return true;
  }

  final LayerHandle<TransformLayer> _transformLayer =
      LayerHandle<TransformLayer>();
  final LayerHandle<ClipRectLayer> _clipRectLayer =
      LayerHandle<ClipRectLayer>();

  List<RenderBox> _cachedChildren = const <RenderBox>[];
  List<Size> _cachedSizes = const <Size>[];
  List<double> _collapsedX = const <double>[];
  List<double> _expandedX = const <double>[];
  double _collapsedTotalWidth = 0.0;
  double _expandedTotalWidth = 0.0;
  double _maxChildHeight = 0.0;
  double _paintScale = 1.0;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _progressListenable.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _progressListenable.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _clipRectLayer.layer = null;
    _transformLayer.layer = null;
    super.dispose();
  }

  double _safeMinWidthForIndex(int index) {
    if (index >= 0 && index < _minPillWidths.length) {
      return _minPillWidths[index];
    }
    return 28.0;
  }

  double _computeTrackTotalWidth(List<double> widths, {required bool expanded}) {
    final int n = widths.length;
    if (n == 0) return 0.0;
    double cur = 0.0;
    double total = 0.0;
    for (int i = 0; i < n; i++) {
      final double w = widths[i];
      if (i > 0) {
        final double prevW = widths[i - 1];
        if (expanded) {
          cur = cur + prevW + _expandedGap;
        } else {
          final double minVisible = math.min(prevW * 0.56, 28.0);
          final double effectiveOverlap = math.min(
            _targetOverlap,
            math.max(6.0, prevW - minVisible),
          );
          cur = math.max(
            cur + 8.0,
            cur + prevW - effectiveOverlap,
          );
        }
      }
      if (cur + w > total) total = cur + w;
    }
    return total;
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    if (childCount == 0) return 0.0;
    final List<double> widths = <double>[];
    RenderBox? child = firstChild;
    int idx = 0;
    while (child != null) {
      final double naturalW = child.getMaxIntrinsicWidth(height);
      final double floorW = _safeMinWidthForIndex(idx);
      widths.add(math.min(naturalW, floorW));
      final _StackedPillsParentData pd =
          child.parentData! as _StackedPillsParentData;
      child = pd.nextSibling;
      idx += 1;
    }
    return _computeTrackTotalWidth(widths, expanded: _slotExpanded);
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    if (childCount == 0) return 0.0;
    final List<double> widths = <double>[];
    RenderBox? child = firstChild;
    while (child != null) {
      widths.add(child.getMaxIntrinsicWidth(height));
      final _StackedPillsParentData pd =
          child.parentData! as _StackedPillsParentData;
      child = pd.nextSibling;
    }
    return _computeTrackTotalWidth(widths, expanded: _slotExpanded);
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    double maxH = 0.0;
    RenderBox? child = firstChild;
    while (child != null) {
      final double h = child.getMinIntrinsicHeight(double.infinity);
      if (h > maxH) maxH = h;
      final _StackedPillsParentData pd =
          child.parentData! as _StackedPillsParentData;
      child = pd.nextSibling;
    }
    return maxH;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    double maxH = 0.0;
    RenderBox? child = firstChild;
    while (child != null) {
      final double h = child.getMaxIntrinsicHeight(double.infinity);
      if (h > maxH) maxH = h;
      final _StackedPillsParentData pd =
          child.parentData! as _StackedPillsParentData;
      child = pd.nextSibling;
    }
    return maxH;
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _StackedPillsParentData) {
      child.parentData = _StackedPillsParentData();
    }
  }

  void _computeLayoutTracks() {
    final int n = _cachedSizes.length;
    if (n == 0) {
      _collapsedX = const <double>[];
      _expandedX = const <double>[];
      _collapsedTotalWidth = 0.0;
      _expandedTotalWidth = 0.0;
      return;
    }

    final List<double> cX = List<double>.filled(n, 0.0);
    final List<double> eX = List<double>.filled(n, 0.0);
    double curCollapsed = 0.0;
    double curExpanded = 0.0;
    double cTotal = 0.0;
    double eTotal = 0.0;

    for (int i = 0; i < n; i++) {
      final double w = _cachedSizes[i].width;
      if (i > 0) {
        final double prevW = _cachedSizes[i - 1].width;
        final double minVisible = math.min(prevW * 0.56, 28.0);
        final double effectiveOverlap = math.min(
          _targetOverlap,
          math.max(6.0, prevW - minVisible),
        );
        curCollapsed = math.max(
          curCollapsed + 8.0,
          curCollapsed + prevW - effectiveOverlap,
        );
        curExpanded = curExpanded + prevW + _expandedGap;
      }
      cX[i] = curCollapsed;
      eX[i] = curExpanded;
      if (curCollapsed + w > cTotal) cTotal = curCollapsed + w;
      if (curExpanded + w > eTotal) eTotal = curExpanded + w;
    }

    _collapsedX = cX;
    _expandedX = eX;
    _collapsedTotalWidth = cTotal;
    _expandedTotalWidth = eTotal;
  }

  @override
  void performLayout() {
    if (childCount == 0) {
      _cachedChildren = const <RenderBox>[];
      _cachedSizes = const <Size>[];
      _collapsedX = const <double>[];
      _expandedX = const <double>[];
      _collapsedTotalWidth = 0.0;
      _expandedTotalWidth = 0.0;
      _maxChildHeight = 0.0;
      _paintScale = 1.0;
      size = constraints.smallest;
      return;
    }

    final double maxConstraintW = constraints.maxWidth;
    final double maxConstraintH = constraints.maxHeight;
    // 首轮测量使用无界宽（单枚胶囊自身已设 singlePillMaxW），避免极窄父约束直接把带图标胶囊压爆 Row。
    final BoxConstraints childConstraints = BoxConstraints(
      minWidth: 0.0,
      maxWidth: double.infinity,
      minHeight: 0.0,
      maxHeight: maxConstraintH.isFinite ? maxConstraintH : double.infinity,
    );

    final List<RenderBox> children = <RenderBox>[];
    final List<Size> sizes = <Size>[];
    double maxHeight = 0.0;

    RenderBox? child = firstChild;
    while (child != null) {
      child.layout(childConstraints, parentUsesSize: true);
      children.add(child);
      sizes.add(child.size);
      if (child.size.height > maxHeight) {
        maxHeight = child.size.height;
      }
      final _StackedPillsParentData pd =
          child.parentData! as _StackedPillsParentData;
      child = pd.nextSibling;
    }

    _cachedChildren = children;
    _cachedSizes = sizes;
    _maxChildHeight = maxHeight;
    _computeLayoutTracks();

    // 窄屏防蚂蚁字与零溢出：当自然宽度需要缩放低于 minScale 时，按虚拟可读预算优先收紧单枚胶囊上限
    // （每枚胶囊严格保底 >= 其骨架安全最小宽，确保带图标胶囊 0 RenderFlex overflow）。
    double naturalW = _slotExpanded
        ? _expandedTotalWidth
        : _collapsedTotalWidth;
    if (maxConstraintW.isFinite &&
        maxConstraintW > 0.0 &&
        naturalW > maxConstraintW &&
        (maxConstraintW / naturalW) < _minScale &&
        children.isNotEmpty) {
      final double virtualMaxW = maxConstraintW / _minScale;
      final double gaps = _slotExpanded
          ? (children.length - 1) * _expandedGap
          : 0.0;
      final List<double> floorWidths = List<double>.generate(
        children.length,
        (i) => math.min(sizes[i].width, _safeMinWidthForIndex(i)),
        growable: false,
      );
      double minSum = 0.0;
      double rawFlexSum = 0.0;
      for (int i = 0; i < children.length; i++) {
        minSum += floorWidths[i];
        rawFlexSum += math.max(0.0, sizes[i].width - floorWidths[i]);
      }
      final double availablePillSum = math.max(minSum, virtualMaxW - gaps);
      final double flexBudget = math.max(0.0, availablePillSum - minSum);
      if (rawFlexSum > flexBudget && rawFlexSum > 0.001) {
        final double flexRatio = flexBudget / rawFlexSum;
        double updatedMaxH = 0.0;
        for (int i = 0; i < children.length; i++) {
          final double extraW = math.max(0.0, sizes[i].width - floorWidths[i]);
          final double capW = floorWidths[i] + extraW * flexRatio;
          children[i].layout(
            BoxConstraints(
              minWidth: 0.0,
              maxWidth: capW,
              minHeight: 0.0,
              maxHeight: maxConstraintH.isFinite
                  ? maxConstraintH
                  : double.infinity,
            ),
            parentUsesSize: true,
          );
          sizes[i] = children[i].size;
          if (sizes[i].height > updatedMaxH) {
            updatedMaxH = sizes[i].height;
          }
        }
        _maxChildHeight = updatedMaxH;
        _computeLayoutTracks();
        naturalW = _slotExpanded ? _expandedTotalWidth : _collapsedTotalWidth;
      }
    }

    if (maxConstraintW.isFinite &&
        maxConstraintW > 0.0 &&
        naturalW > maxConstraintW) {
      _paintScale = (maxConstraintW / naturalW).clamp(0.01, 1.0);
    } else {
      _paintScale = 1.0;
    }

    final double outW = maxConstraintW.isFinite
        ? math.min(naturalW * _paintScale, maxConstraintW)
        : naturalW * _paintScale;
    final double outH = _maxChildHeight * _paintScale;
    size = constraints.constrain(Size(outW, outH));

    // 将静止参考偏移写入 parentData 供辅助检查，实际动画帧由 paint() 基于 progress 实时计算
    final double initP = _progressListenable.value.clamp(-0.08, 1.08);
    for (int i = 0; i < children.length; i++) {
      final _StackedPillsParentData pd =
          children[i].parentData! as _StackedPillsParentData;
      pd.offset = _childVirtualOffset(i, initP) * _paintScale;
    }
  }

  Offset _childVirtualOffset(int index, double progress) {
    final double virtualW = _paintScale > 0.001
        ? (size.width / _paintScale)
        : size.width;
    final double collapsedOriginX =
        virtualW - _collapsedTotalWidth + _collapsedX[index];
    final double expandedOriginX =
        virtualW - _expandedTotalWidth + _expandedX[index];
    final double x =
        collapsedOriginX + (expandedOriginX - collapsedOriginX) * progress;
    final double y = (_maxChildHeight - _cachedSizes[index].height) * 0.5;
    return Offset(x, y);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (_cachedChildren.isEmpty) return false;
    final double scale = _paintScale > 0.001 ? _paintScale : 1.0;
    final double progress = _progressListenable.value.clamp(-0.08, 1.08);
    for (int i = _cachedChildren.length - 1; i >= 0; i--) {
      final RenderBox child = _cachedChildren[i];
      final Offset childPos = _childVirtualOffset(i, progress);
      final Matrix4 transform = Matrix4.diagonal3Values(scale, scale, 1.0)
        ..setTranslationRaw(childPos.dx * scale, childPos.dy * scale, 0.0);
      final bool isHit = result.addWithPaintTransform(
        transform: transform,
        position: position,
        hitTest: (BoxHitTestResult result, Offset transformed) {
          return child.hitTest(result, position: transformed);
        },
      );
      if (isHit) return true;
    }
    return false;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_cachedChildren.isEmpty) {
      _clipRectLayer.layer = null;
      _transformLayer.layer = null;
      return;
    }
    final double progress = _progressListenable.value.clamp(-0.08, 1.08);
    final double scale = _paintScale > 0.001 ? _paintScale : 1.0;
    final double virtualW = size.width / scale;

    double minLeft = double.infinity;
    double maxRight = double.negativeInfinity;
    for (int i = 0; i < _cachedChildren.length; i++) {
      final Offset childPos = _childVirtualOffset(i, progress);
      final double right = childPos.dx + _cachedSizes[i].width;
      if (childPos.dx < minLeft) minLeft = childPos.dx;
      if (right > maxRight) maxRight = right;
    }
    final bool needsClip = minLeft < -0.01 || maxRight > virtualW + 0.01;

    void paintChildrenInVirtualSpace(
      PaintingContext innerContext,
      Offset innerOffset,
    ) {
      for (int i = 0; i < _cachedChildren.length; i++) {
        final Offset childPos = _childVirtualOffset(i, progress);
        innerContext.paintChild(_cachedChildren[i], innerOffset + childPos);
      }
    }

    void paintScaled(PaintingContext innerContext, Offset innerOffset) {
      if (_paintScale >= 0.999) {
        _transformLayer.layer = null;
        paintChildrenInVirtualSpace(innerContext, innerOffset);
        return;
      }

      final Matrix4 scaleMatrix = Matrix4.diagonal3Values(
        _paintScale,
        _paintScale,
        1.0,
      );
      _transformLayer.layer = innerContext.pushTransform(
        needsCompositing,
        innerOffset,
        scaleMatrix,
        paintChildrenInVirtualSpace,
        oldLayer: _transformLayer.layer,
      );
    }

    if (needsClip) {
      _clipRectLayer.layer = context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        paintScaled,
        oldLayer: _clipRectLayer.layer,
      );
    } else {
      _clipRectLayer.layer = null;
      paintScaled(context, offset);
    }
  }
}
