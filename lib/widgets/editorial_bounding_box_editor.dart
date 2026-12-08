import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';

/// 极简磁吸选框的 4 个圆润角柄方位（放弃 8 个微小方点，仅保留 4 个 >= 40dp 热区角柄）。
enum BoundingBoxCorner {
  topLeft('top_left'),
  topRight('top_right'),
  bottomLeft('bottom_left'),
  bottomRight('bottom_right');

  const BoundingBoxCorner(this.keySuffix);

  final String keySuffix;

  /// 远离选框中心的外向单位向量（往外拖为放大、往内推为缩小）。
  Offset get outwardUnitVector => switch (this) {
    BoundingBoxCorner.topLeft => const Offset(-0.70710678, -0.70710678),
    BoundingBoxCorner.topRight => const Offset(0.70710678, -0.70710678),
    BoundingBoxCorner.bottomLeft => const Offset(-0.70710678, 0.70710678),
    BoundingBoxCorner.bottomRight => const Offset(0.70710678, 0.70710678),
  };

  /// 拖动激活态斜向双向缩放箭头的旋转弧度。
  double get diagonalAngleRadians => switch (this) {
    BoundingBoxCorner.topLeft || BoundingBoxCorner.bottomRight => math.pi / 4,
    BoundingBoxCorner.topRight || BoundingBoxCorner.bottomLeft => -math.pi / 4,
  };

  /// 对应选框矩形的顶点坐标。
  Offset vertexOf(Rect rect) => switch (this) {
    BoundingBoxCorner.topLeft => rect.topLeft,
    BoundingBoxCorner.topRight => rect.topRight,
    BoundingBoxCorner.bottomLeft => rect.bottomLeft,
    BoundingBoxCorner.bottomRight => rect.bottomRight,
  };

  String get semanticLabel => switch (this) {
    BoundingBoxCorner.topLeft => '左上角等比缩放手柄',
    BoundingBoxCorner.topRight => '右上角等比缩放手柄',
    BoundingBoxCorner.bottomLeft => '左下角等比缩放手柄',
    BoundingBoxCorner.bottomRight => '右下角等比缩放手柄',
  };
}

/// 平板拼图检查器联动的大白话画幅比例预设。
enum BoundingBoxAspectPreset {
  auto('原比例', null, null),
  ratio1x1('1:1', 1.0, '1:1'),
  ratio3x4('3:4', 3.0 / 4.0, '3:4'),
  ratio4x5('4:5', 4.0 / 5.0, '4:5');

  const BoundingBoxAspectPreset(this.label, this.aspectRatio, this.badgePrefix);

  final String label;
  final double? aspectRatio;
  final String? badgePrefix;

  /// 右侧检查器直白快捷比例选项。
  static const List<BoundingBoxAspectPreset> quickOptions =
      <BoundingBoxAspectPreset>[
        BoundingBoxAspectPreset.ratio1x1,
        BoundingBoxAspectPreset.ratio3x4,
        BoundingBoxAspectPreset.ratio4x5,
      ];

  String get keySuffix => switch (this) {
    BoundingBoxAspectPreset.auto => 'auto',
    BoundingBoxAspectPreset.ratio1x1 => '1_1',
    BoundingBoxAspectPreset.ratio3x4 => '3_4',
    BoundingBoxAspectPreset.ratio4x5 => '4_5',
  };
}

/// 外置 `WithYouMono` 比例与高清输出像素读数模型（纯函数可单测）。
@immutable
class BoundingBoxDimensionReadout {
  const BoundingBoxDimensionReadout({
    required this.ratioLabel,
    required this.pixelWidth,
    required this.pixelHeight,
    required this.scale,
  });

  final String ratioLabel;
  final int pixelWidth;
  final int pixelHeight;
  final double scale;

  /// 根据预设比例、槽位渲染宽高比与当前缩放倍率推导高清出版物尺寸读数。
  factory BoundingBoxDimensionReadout.resolve({
    required BoundingBoxAspectPreset preset,
    required double aspectRatio,
    double scale = 1.0,
    int baseShortSidePx = 1080,
  }) {
    final double rawAspect = preset.aspectRatio ?? aspectRatio;
    final double safeAspect = rawAspect.isFinite && rawAspect > 0.1
        ? rawAspect
        : 0.75;
    final String ratioText = preset.badgePrefix ?? _inferRatioLabel(safeAspect);

    int widthPx;
    int heightPx;
    if (preset == BoundingBoxAspectPreset.ratio1x1) {
      widthPx = 1080;
      heightPx = 1080;
    } else if (preset == BoundingBoxAspectPreset.ratio3x4) {
      widthPx = 1080;
      heightPx = 1440;
    } else if (preset == BoundingBoxAspectPreset.ratio4x5) {
      widthPx = 1080;
      heightPx = 1350;
    } else if (safeAspect >= 1.0) {
      heightPx = baseShortSidePx;
      widthPx = ((baseShortSidePx * safeAspect) / 2.0).round() * 2;
    } else {
      widthPx = baseShortSidePx;
      heightPx = ((baseShortSidePx / safeAspect) / 2.0).round() * 2;
    }

    return BoundingBoxDimensionReadout(
      ratioLabel: ratioText,
      pixelWidth: widthPx,
      pixelHeight: heightPx,
      scale: scale.isFinite ? scale : 1.0,
    );
  }

  static String _inferRatioLabel(double aspect) {
    const candidates = <({double ratio, String label})>[
      (ratio: 1.0, label: '1:1'),
      (ratio: 3.0 / 4.0, label: '3:4'),
      (ratio: 4.0 / 5.0, label: '4:5'),
      (ratio: 2.0 / 3.0, label: '2:3'),
      (ratio: 4.0 / 3.0, label: '4:3'),
      (ratio: 3.0 / 2.0, label: '3:2'),
      (ratio: 16.0 / 9.0, label: '16:9'),
    ];
    String best = '3:4';
    double bestDiff = double.infinity;
    for (final c in candidates) {
      final diff = (aspect - c.ratio).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        best = c.label;
      }
    }
    return best;
  }

  /// 胶囊展示文案（如 `3:4 · 1080 × 1440`，缩放态附加等宽倍率 `· 1.35×`）。
  String get formattedLabel {
    final String base = '$ratioLabel · $pixelWidth × $pixelHeight';
    if ((scale - 1.0).abs() >= 0.02) {
      return '$base · ${scale.toStringAsFixed(2)}×';
    }
    return base;
  }
}

/// 外置尺寸胶囊定位计算结果（包含是否成功外置底边与是否触发底缘安全避让）。
@immutable
class BoundingBoxCapsulePlacement {
  const BoundingBoxCapsulePlacement({
    required this.offset,
    required this.placedBelow,
    required this.avoidedBottomEdge,
  });

  final Offset offset;
  final bool placedBelow;
  final bool avoidedBottomEdge;
}

/// V11.6 独立封装的「4 角柄极简磁吸选框」编辑器（平板拼图工坊先行，未来可一键复用于手机）：
/// - 仅在选中画布内照片槽位时浮现细腻虚线选框与 4 个圆润角柄（热区 `>= 40dp`，默认 `44dp`）；
/// - 拖动任意角柄时该角柄平滑变为斜向双向缩放箭头并实时驱动槽位等比缩放（120Hz 零卡顿）；
/// - 实时 `WithYouMono` 比例/像素胶囊（如 `3:4 · 1080 × 1440`）固定外置在选框底边留白处不挡脸，
///   贴近舞台底缘时自动安全避让（优先翻至选框外侧顶边留白处）且永不溢出；
/// - 拖动/平移靠近中轴线时展示 `0.8px` 极细磁吸居中辅助线 + `V3HapticsBridge.trigger('light_tap')` 轻震；
/// - 完整适配 6 套 [GalleryThemePack] 深浅主题与 [AppMotion.reduceMotionOf]。
class EditorialBoundingBoxEditor extends StatefulWidget {
  const EditorialBoundingBoxEditor({
    super.key,
    required this.theme,
    required this.child,
    this.stageKey,
    this.canvasPadding = const EdgeInsets.fromLTRB(22, 18, 22, 38),
    this.selectionRect,
    this.selected = false,
    this.scale = 1.0,
    this.minScale = 1.0,
    this.maxScale = 3.0,
    this.offset = Offset.zero,
    this.aspectPreset = BoundingBoxAspectPreset.auto,
    this.magneticGuidesEnabled = true,
    this.externalSnappedX = false,
    this.externalSnappedY = false,
    this.externalInteracting = false,
    this.cornerRadius = 8.0,
    this.handleHitSize = 44.0,
    this.magneticSnapThreshold = 5.0,
    this.onScaleChanged,
    this.onOffsetChanged,
    this.onResizeStart,
    this.onResizeEnd,
    this.onDragActiveChanged,
    this.onDismissSelection,
  });

  /// 外置尺寸胶囊静态定位算法（纯函数可单测）。
  static BoundingBoxCapsulePlacement computeCapsulePlacement({
    required Size stageSize,
    required Rect selectionRect,
    required Size capsuleSize,
    double gap = 10.0,
    double edgeMargin = 6.0,
  }) {
    final double maxX = math.max(
      edgeMargin,
      stageSize.width - capsuleSize.width - edgeMargin,
    );
    final double x = (selectionRect.center.dx - capsuleSize.width * 0.5).clamp(
      edgeMargin,
      maxX,
    );

    final double belowY = selectionRect.bottom + gap;
    final bool fitsBelow =
        belowY + capsuleSize.height <= stageSize.height - edgeMargin;
    if (fitsBelow) {
      return BoundingBoxCapsulePlacement(
        offset: Offset(x, belowY),
        placedBelow: true,
        avoidedBottomEdge: false,
      );
    }

    final double aboveY = selectionRect.top - gap - capsuleSize.height;
    if (aboveY >= edgeMargin) {
      return BoundingBoxCapsulePlacement(
        offset: Offset(x, aboveY),
        placedBelow: false,
        avoidedBottomEdge: true,
      );
    }

    final double maxY = math.max(
      edgeMargin,
      stageSize.height - capsuleSize.height - edgeMargin,
    );
    final double clampedY = belowY.clamp(edgeMargin, maxY);
    return BoundingBoxCapsulePlacement(
      offset: Offset(x, clampedY),
      placedBelow: clampedY >= selectionRect.center.dy,
      avoidedBottomEdge: true,
    );
  }

  /// 独立模式平移磁吸纯计算辅助函数。
  static ({Offset offset, bool snappedX, bool snappedY}) computePanMagneticSnap(
    Offset raw, {
    double maxOffset = 90.0,
    double? maxOffsetX,
    double? maxOffsetY,
    double threshold = 5.0,
    bool enabled = true,
  }) {
    final double limitX = math.max(0.0, maxOffsetX ?? maxOffset);
    final double limitY = math.max(0.0, maxOffsetY ?? maxOffset);
    final double clampedX = raw.dx.clamp(-limitX, limitX);
    final double clampedY = raw.dy.clamp(-limitY, limitY);
    if (!enabled) {
      return (
        offset: Offset(clampedX, clampedY),
        snappedX: false,
        snappedY: false,
      );
    }
    final bool snapX = clampedX.abs() <= threshold;
    final bool snapY = clampedY.abs() <= threshold;
    return (
      offset: Offset(snapX ? 0.0 : clampedX, snapY ? 0.0 : clampedY),
      snappedX: snapX,
      snappedY: snapY,
    );
  }

  /// 角柄启拖防误触死区（dp）。
  static const double cornerDragDeadZone = 8.0;

  /// 角柄缩放基准半径下限（dp），防止小槽位手抖暴涨倍率。
  static const double minCornerBaseRadius = 96.0;

  /// 角柄缩放阻尼系数，保持稳重跟手、杜绝误触猛拉变形。
  static const double cornerResizeDamping = 0.65;

  final AdaptivePhotoTheme theme;
  final Widget child;
  final Key? stageKey;
  final EdgeInsets canvasPadding;
  final Rect? selectionRect;
  final bool selected;
  final double scale;
  final double minScale;
  final double maxScale;
  final Offset offset;
  final BoundingBoxAspectPreset aspectPreset;
  final bool magneticGuidesEnabled;
  final bool externalSnappedX;
  final bool externalSnappedY;
  final bool externalInteracting;
  final double cornerRadius;
  final double handleHitSize;
  final double magneticSnapThreshold;
  final ValueChanged<double>? onScaleChanged;
  final ValueChanged<Offset>? onOffsetChanged;
  final ValueChanged<BoundingBoxCorner>? onResizeStart;
  final VoidCallback? onResizeEnd;

  /// 角柄缩放或主体平移拖拽开始/结束（含取消）时成对回调，供外层画布临时锁定滚动。
  final ValueChanged<bool>? onDragActiveChanged;
  final VoidCallback? onDismissSelection;

  @override
  State<EditorialBoundingBoxEditor> createState() =>
      _EditorialBoundingBoxEditorState();
}

class _EditorialBoundingBoxEditorState extends State<EditorialBoundingBoxEditor>
    with SingleTickerProviderStateMixin {
  late final AnimationController _revealController;
  late final CurvedAnimation _revealOpacityAnimation;
  BoundingBoxCorner? _activeCorner;
  double _dragStartScale = 1.0;
  Offset _cumulativeDragDelta = Offset.zero;
  bool _cornerDragUnlocked = false;
  bool _scaleSnapLatched = false;

  bool _bodyPanning = false;
  Offset _panStartOffset = Offset.zero;
  Offset _cumulativePanDelta = Offset.zero;
  bool _panSnappedX = false;
  bool _panSnappedY = false;
  bool _dragActiveNotified = false;

  bool get _isAnyDragActive => _activeCorner != null || _bodyPanning;

  void _syncDragActiveNotification({bool deferRelease = false}) {
    final bool active = _isAnyDragActive;
    if (active == _dragActiveNotified) return;
    _dragActiveNotified = active;
    final ValueChanged<bool>? callback = widget.onDragActiveChanged;
    if (callback == null) return;
    if (deferRelease && !active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        callback(false);
      });
      return;
    }
    callback(active);
  }

  @override
  void initState() {
    super.initState();
    _revealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 190),
      value: widget.selected ? 1.0 : 0.0,
    );
    _revealOpacityAnimation = CurvedAnimation(
      parent: _revealController,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void didUpdateWidget(covariant EditorialBoundingBoxEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected) {
      if (!widget.selected) {
        _activeCorner = null;
        _bodyPanning = false;
        _panSnappedX = false;
        _panSnappedY = false;
        _syncDragActiveNotification(deferRelease: true);
        _revealController.stop();
        _revealController.value = 0.0;
        return;
      }
      final bool reduceMotion = AppMotion.reduceMotionOf(context);
      if (reduceMotion) {
        _revealController.value = 1.0;
      } else {
        _revealController.forward(from: 0.0);
      }
    }
  }

  @override
  void dispose() {
    if (_dragActiveNotified) {
      _dragActiveNotified = false;
      final ValueChanged<bool>? callback = widget.onDragActiveChanged;
      if (callback != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          callback(false);
        });
      }
    }
    _revealOpacityAnimation.dispose();
    _revealController.dispose();
    super.dispose();
  }

  void _handleCornerPanStart(BoundingBoxCorner corner) {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _activeCorner = corner;
      _dragStartScale = widget.scale.clamp(widget.minScale, widget.maxScale);
      _cumulativeDragDelta = Offset.zero;
      _cornerDragUnlocked = false;
      _scaleSnapLatched = (_dragStartScale - widget.minScale).abs() < 0.02;
    });
    _syncDragActiveNotification();
    widget.onResizeStart?.call(corner);
  }

  void _handleCornerPanUpdate(
    BoundingBoxCorner corner,
    DragUpdateDetails details,
    Rect activeRect,
  ) {
    _cumulativeDragDelta += details.delta;
    final Offset outward = corner.outwardUnitVector;
    final double projection =
        _cumulativeDragDelta.dx * outward.dx +
        _cumulativeDragDelta.dy * outward.dy;
    if (!_cornerDragUnlocked) {
      if (projection.abs() < EditorialBoundingBoxEditor.cornerDragDeadZone) {
        return;
      }
      _cornerDragUnlocked = true;
    }
    final double effectiveProjection = projection > 0
        ? math.max(0.0, projection - EditorialBoundingBoxEditor.cornerDragDeadZone)
        : math.min(0.0, projection + EditorialBoundingBoxEditor.cornerDragDeadZone);
    final double baseRadius = math.max(
      EditorialBoundingBoxEditor.minCornerBaseRadius,
      (activeRect.topLeft - activeRect.center).distance,
    );
    double nextScale =
        _dragStartScale *
        (1.0 +
            (effectiveProjection / baseRadius) *
                EditorialBoundingBoxEditor.cornerResizeDamping);

    // 开启磁吸参考线时，回落靠近 1.0× 基准档触发轻震吸附
    if (widget.magneticGuidesEnabled) {
      final bool nearBase = (nextScale - widget.minScale).abs() <= 0.03;
      if (nearBase) {
        nextScale = widget.minScale;
        if (!_scaleSnapLatched) {
          _scaleSnapLatched = true;
          V3HapticsBridge.trigger('light_tap');
        }
      } else {
        _scaleSnapLatched = false;
      }
    }

    final double clampedScale = nextScale.clamp(
      widget.minScale,
      widget.maxScale,
    );
    widget.onScaleChanged?.call(clampedScale);
  }

  void _handleCornerPanEnd() {
    if (_activeCorner == null) return;
    setState(() {
      _activeCorner = null;
      _cumulativeDragDelta = Offset.zero;
      _cornerDragUnlocked = false;
      _scaleSnapLatched = false;
    });
    _syncDragActiveNotification();
    widget.onResizeEnd?.call();
  }

  void _handleBodyPanStart(DragStartDetails details) {
    setState(() {
      _bodyPanning = true;
      _panStartOffset = widget.offset;
      _cumulativePanDelta = Offset.zero;
      _panSnappedX =
          widget.magneticGuidesEnabled &&
          widget.offset.dx.abs() <= widget.magneticSnapThreshold;
      _panSnappedY =
          widget.magneticGuidesEnabled &&
          widget.offset.dy.abs() <= widget.magneticSnapThreshold;
    });
    _syncDragActiveNotification();
  }

  void _handleBodyPanUpdate(DragUpdateDetails details, Rect activeRect) {
    _cumulativePanDelta += details.delta;
    final double refSide = math
        .min(activeRect.width, activeRect.height)
        .clamp(80.0, 600.0);
    final double scaleFactor = (refSide / 240.0).clamp(0.4, 2.5);
    final double safeScale = widget.scale.isFinite ? widget.scale : 1.0;
    final double maxNormX = safeScale <= 1.001
        ? 0.0
        : math.max(0.0, (safeScale - 1.0) * activeRect.width * 0.5) /
              scaleFactor;
    final double maxNormY = safeScale <= 1.001
        ? 0.0
        : math.max(0.0, (safeScale - 1.0) * activeRect.height * 0.5) /
              scaleFactor;
    final Offset raw = _panStartOffset + (_cumulativePanDelta / scaleFactor);
    final snapped = EditorialBoundingBoxEditor.computePanMagneticSnap(
      raw,
      maxOffsetX: maxNormX,
      maxOffsetY: maxNormY,
      threshold: widget.magneticSnapThreshold,
      enabled: widget.magneticGuidesEnabled,
    );
    if ((snapped.snappedX && !_panSnappedX) ||
        (snapped.snappedY && !_panSnappedY)) {
      V3HapticsBridge.trigger('light_tap');
    }
    if (_panSnappedX != snapped.snappedX ||
        _panSnappedY != snapped.snappedY ||
        !_bodyPanning) {
      setState(() {
        _bodyPanning = true;
        _panSnappedX = snapped.snappedX;
        _panSnappedY = snapped.snappedY;
      });
    }
    widget.onOffsetChanged?.call(snapped.offset);
  }

  void _handleBodyPanEnd() {
    if (!_bodyPanning) return;
    setState(() {
      _bodyPanning = false;
      _cumulativePanDelta = Offset.zero;
      _panSnappedX = false;
      _panSnappedY = false;
    });
    _syncDragActiveNotification();
  }

  @override
  Widget build(BuildContext context) {
    final AdaptivePhotoTheme theme = widget.theme;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final double hitSize = math.max(40.0, widget.handleHitSize);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: widget.selected ? widget.onDismissSelection : null,
      child: Stack(
        key: widget.stageKey,
        clipBehavior: Clip.none,
        children: <Widget>[
          Padding(padding: widget.canvasPadding, child: widget.child),
          if (widget.selected)
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, overlayConstraints) {
                  final Size stageSize = overlayConstraints.biggest;
                  if (stageSize.isEmpty ||
                      !stageSize.width.isFinite ||
                      !stageSize.height.isFinite) {
                    return const SizedBox.shrink();
                  }
                  final Rect fallbackRect = Rect.fromLTRB(
                    widget.canvasPadding.left,
                    widget.canvasPadding.top,
                    math.max(
                      widget.canvasPadding.left + 1.0,
                      stageSize.width - widget.canvasPadding.right,
                    ),
                    math.max(
                      widget.canvasPadding.top + 1.0,
                      stageSize.height - widget.canvasPadding.bottom,
                    ),
                  );
                  final Rect activeRect =
                      widget.selectionRect ?? fallbackRect;
                  if (activeRect.width <= 2.0 || activeRect.height <= 2.0) {
                    return const SizedBox.shrink();
                  }

                  final bool showCenterSnapOnResize =
                      widget.magneticGuidesEnabled && _activeCorner != null;
                  final bool centeredX =
                      widget.offset.dx.abs() <=
                      widget.magneticSnapThreshold;
                  final bool centeredY =
                      widget.offset.dy.abs() <=
                      widget.magneticSnapThreshold;

                  final bool showGuideV =
                      widget.magneticGuidesEnabled &&
                      ((widget.externalInteracting &&
                              widget.externalSnappedX) ||
                          (_bodyPanning && _panSnappedX) ||
                          (showCenterSnapOnResize && centeredX));
                  final bool showGuideH =
                      widget.magneticGuidesEnabled &&
                      ((widget.externalInteracting &&
                              widget.externalSnappedY) ||
                          (_bodyPanning && _panSnappedY) ||
                          (showCenterSnapOnResize && centeredY));

                  final double aspectRatio =
                      activeRect.width / activeRect.height;
                  final readout = BoundingBoxDimensionReadout.resolve(
                    preset: widget.aspectPreset,
                    aspectRatio: aspectRatio,
                    scale: widget.scale,
                  );

                  final Color lineColor = theme.accent.withValues(
                    alpha: theme.isLight ? 0.90 : 0.94,
                  );
                  final Color contrastHalo = theme.isLight
                      ? Colors.white.withValues(alpha: 0.56)
                      : Colors.black.withValues(alpha: 0.48);
                  final Color guideColor = theme.accent.withValues(
                    alpha: theme.isLight ? 0.84 : 0.90,
                  );

                  final double guideOverhang = 8.0;
                  final double vTop = math.max(
                    0.0,
                    activeRect.top - guideOverhang,
                  );
                  final double vBottom = math.min(
                    stageSize.height,
                    activeRect.bottom + guideOverhang,
                  );
                  final double hLeft = math.max(
                    0.0,
                    activeRect.left - guideOverhang,
                  );
                  final double hRight = math.min(
                    stageSize.width,
                    activeRect.right + guideOverhang,
                  );

                  final Widget overlayBody = Stack(
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      // 1. 细腻虚线选框（IgnorePointer 透传给下层照片，支持点击切换 / 双指缩放 / 长按换位）
                      Positioned.fromRect(
                        key: const Key('bbox_selection_frame_pos'),
                        rect: activeRect,
                        child: IgnorePointer(
                          child: CustomPaint(
                            key: const Key('bbox_selection_frame'),
                            painter: _DashedSelectionBorderPainter(
                              strokeColor: lineColor,
                              haloColor: contrastHalo,
                              borderRadius: widget.cornerRadius,
                            ),
                          ),
                        ),
                      ),

                      // 2. 可选独立模式内部平移检测区（避开 4 个角柄热区）
                      if (widget.onOffsetChanged != null)
                        Positioned.fromRect(
                          key: const Key('bbox_pan_surface_pos'),
                          rect: activeRect,
                          child: GestureDetector(
                            key: const Key('bbox_pan_surface'),
                            behavior: HitTestBehavior.translucent,
                            dragStartBehavior: DragStartBehavior.down,
                            onPanStart: _handleBodyPanStart,
                            onPanUpdate: (details) =>
                                _handleBodyPanUpdate(details, activeRect),
                            onPanEnd: (_) => _handleBodyPanEnd(),
                            onPanCancel: _handleBodyPanEnd,
                          ),
                        ),

                      // 3. 0.8px 极细垂直磁吸居中辅助线
                      if (showGuideV)
                        Positioned(
                          key: const Key('bbox_snap_guide_v_pos'),
                          left: activeRect.center.dx - 0.4,
                          top: vTop,
                          width: 0.8,
                          height: math.max(0.0, vBottom - vTop),
                          child: IgnorePointer(
                            child: ColoredBox(
                              key: const Key('bbox_snap_guide_v'),
                              color: guideColor,
                            ),
                          ),
                        ),

                      // 4. 0.8px 极细水平磁吸居中辅助线
                      if (showGuideH)
                        Positioned(
                          key: const Key('bbox_snap_guide_h_pos'),
                          left: hLeft,
                          top: activeRect.center.dy - 0.4,
                          width: math.max(0.0, hRight - hLeft),
                          height: 0.8,
                          child: IgnorePointer(
                            child: ColoredBox(
                              key: const Key('bbox_snap_guide_h'),
                              color: guideColor,
                            ),
                          ),
                        ),

                      // 5. 外置 WithYouMono 尺寸胶囊（默认位于选框外侧底边留白处，贴近底缘自动避让）
                      Positioned.fill(
                        key: const Key('bbox_dimension_capsule_pos'),
                        child: IgnorePointer(
                          child: CustomSingleChildLayout(
                            delegate: _ExternalCapsuleLayoutDelegate(
                              selectionRect: activeRect,
                              gap: 10.0,
                              edgeMargin: 6.0,
                            ),
                            child: _BoundingBoxDimensionCapsule(
                              key: const Key('bbox_dimension_capsule'),
                              theme: theme,
                              label: readout.formattedLabel,
                              active: _activeCorner != null,
                            ),
                          ),
                        ),
                      ),

                      // 6. 4 个圆润角柄（热区 >= 40dp，拖动平滑切换为斜向双向缩放箭头）
                      for (final corner in BoundingBoxCorner.values)
                        _buildCornerHandle(
                          corner: corner,
                          activeRect: activeRect,
                          stageSize: stageSize,
                          hitSize: hitSize,
                          theme: theme,
                          reduceMotion: reduceMotion,
                        ),
                    ],
                  );

                  if (reduceMotion) {
                    return overlayBody;
                  }

                  return FadeTransition(
                    opacity: _revealOpacityAnimation,
                    child: overlayBody,
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCornerHandle({
    required BoundingBoxCorner corner,
    required Rect activeRect,
    required Size stageSize,
    required double hitSize,
    required AdaptivePhotoTheme theme,
    required bool reduceMotion,
  }) {
    final Offset vertex = corner.vertexOf(activeRect);
    // 贴近画布最左/最右边缘的角柄热区向内侧偏移 10dp，避开 Android 系统边缘返回手势热区
    const double horizontalEdgeGuard = 10.0;
    final double safeEdgeInset = math.min(
      horizontalEdgeGuard,
      math.max(0.0, (stageSize.width - hitSize) * 0.5),
    );
    final double minLeft = safeEdgeInset;
    final double maxLeft = math.max(
      minLeft,
      stageSize.width - hitSize - safeEdgeInset,
    );
    final double maxTop = math.max(0.0, stageSize.height - hitSize);
    final double left = (vertex.dx - hitSize * 0.5).clamp(minLeft, maxLeft);
    final double top = (vertex.dy - hitSize * 0.5).clamp(0.0, maxTop);
    const double visualHalfMax = 13.0;
    final double maxVisualShift = math.max(0.0, hitSize * 0.5 - visualHalfMax);
    final double visualDx = (vertex.dx - (left + hitSize * 0.5)).clamp(
      -maxVisualShift,
      maxVisualShift,
    );
    final double visualDy = (vertex.dy - (top + hitSize * 0.5)).clamp(
      -maxVisualShift,
      maxVisualShift,
    );
    final bool isDraggingThis = _activeCorner == corner;
    final bool anotherDragging = _activeCorner != null && !isDraggingThis;

    return Positioned(
      key: ValueKey<String>('bbox_handle_pos_${corner.keySuffix}'),
      left: left,
      top: top,
      width: hitSize,
      height: hitSize,
      child: Semantics(
        button: true,
        label: corner.semanticLabel,
        child: GestureDetector(
          key: ValueKey<String>('bbox_handle_${corner.keySuffix}'),
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.start,
          onTap: () {
            // 吸收轻点事件，避免误冒泡给外层空白取消选中
          },
          onPanStart: (_) => _handleCornerPanStart(corner),
          onPanUpdate: (details) =>
              _handleCornerPanUpdate(corner, details, activeRect),
          onPanEnd: (_) => _handleCornerPanEnd(),
          onPanCancel: _handleCornerPanEnd,
          child: Center(
            child: Transform.translate(
              offset: Offset(visualDx, visualDy),
              child: AnimatedOpacity(
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 140),
                opacity: anotherDragging ? 0.42 : 1.0,
                child: AnimatedContainer(
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 150),
                  curve: Curves.easeOutCubic,
                  width: isDraggingThis ? 26.0 : 14.0,
                  height: isDraggingThis ? 26.0 : 14.0,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isDraggingThis
                        ? theme.controlActiveBg
                        : theme.paperFrameBg,
                    border: Border.all(
                      color: isDraggingThis
                          ? theme.controlActiveFg.withValues(alpha: 0.25)
                          : theme.accent,
                      width: isDraggingThis ? 1.2 : 1.8,
                    ),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: theme.pack.opticalShadowInk.withValues(
                          alpha: theme.isLight ? 0.16 : 0.42,
                        ),
                        blurRadius: isDraggingThis ? 10.0 : 5.0,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: isDraggingThis
                      ? Center(
                          child: CustomPaint(
                            key: ValueKey<String>(
                              'bbox_handle_arrow_${corner.keySuffix}',
                            ),
                            size: const Size(14, 14),
                            painter: _DiagonalResizeArrowPainter(
                              color: theme.controlActiveFg,
                              angleRadians: corner.diagonalAngleRadians,
                            ),
                          ),
                        )
                      : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ExternalCapsuleLayoutDelegate extends SingleChildLayoutDelegate {
  const _ExternalCapsuleLayoutDelegate({
    required this.selectionRect,
    required this.gap,
    required this.edgeMargin,
  });

  final Rect selectionRect;
  final double gap;
  final double edgeMargin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final double maxW = math.max(
      40.0,
      constraints.maxWidth - edgeMargin * 2.0,
    );
    return BoxConstraints(
      minWidth: 0.0,
      maxWidth: maxW,
      minHeight: 0.0,
      maxHeight: math.max(24.0, constraints.maxHeight - edgeMargin * 2.0),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    return EditorialBoundingBoxEditor.computeCapsulePlacement(
      stageSize: size,
      selectionRect: selectionRect,
      capsuleSize: childSize,
      gap: gap,
      edgeMargin: edgeMargin,
    ).offset;
  }

  @override
  bool shouldRelayout(covariant _ExternalCapsuleLayoutDelegate oldDelegate) {
    return oldDelegate.selectionRect != selectionRect ||
        oldDelegate.gap != gap ||
        oldDelegate.edgeMargin != edgeMargin;
  }
}

class _BoundingBoxDimensionCapsule extends StatelessWidget {
  const _BoundingBoxDimensionCapsule({
    super.key,
    required this.theme,
    required this.label,
    required this.active,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.25,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: theme.controlActiveBg.withValues(alpha: active ? 0.96 : 0.92),
          border: Border.all(
            color: theme.controlActiveFg.withValues(
              alpha: theme.isLight ? 0.14 : 0.18,
            ),
            width: 0.7,
          ),
          boxShadow: theme.opticalCardShadows(
            compact: true,
            elevation: active ? 1.15 : 0.85,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.monoMetaStyle(
            color: theme.controlActiveFg,
            fontSize: 11.2,
            letterSpacing: 0.25,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _DashedSelectionBorderPainter extends CustomPainter {
  const _DashedSelectionBorderPainter({
    required this.strokeColor,
    required this.haloColor,
    required this.borderRadius,
  });

  final Color strokeColor;
  final Color haloColor;
  final double borderRadius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Rect rect = Offset.zero & size;
    final RRect rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(borderRadius),
    );
    final Path path = Path()..addRRect(rrect);

    final Paint haloPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..color = haloColor;

    final Paint dashPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.35
      ..strokeCap = StrokeCap.round
      ..color = strokeColor;

    const double dashLength = 5.5;
    const double gapLength = 4.5;
    for (final metric in path.computeMetrics()) {
      double distance = 0.0;
      while (distance < metric.length) {
        final double nextEnd = math.min(distance + dashLength, metric.length);
        final Path segment = metric.extractPath(distance, nextEnd);
        canvas.drawPath(segment, haloPaint);
        canvas.drawPath(segment, dashPaint);
        distance += dashLength + gapLength;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedSelectionBorderPainter oldDelegate) {
    return oldDelegate.strokeColor != strokeColor ||
        oldDelegate.haloColor != haloColor ||
        oldDelegate.borderRadius != borderRadius;
  }
}

class _DiagonalResizeArrowPainter extends CustomPainter {
  const _DiagonalResizeArrowPainter({
    required this.color,
    required this.angleRadians,
  });

  final Color color;
  final double angleRadians;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.65
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;

    canvas.save();
    canvas.translate(size.width * 0.5, size.height * 0.5);
    canvas.rotate(angleRadians);

    final double half = math.min(size.width, size.height) * 0.38;
    final double head = half * 0.52;

    // 双向轴杆
    canvas.drawLine(Offset(-half, 0), Offset(half, 0), paint);
    // 左端箭头
    final Path leftArrow = Path()
      ..moveTo(-half + head, -head * 0.82)
      ..lineTo(-half, 0)
      ..lineTo(-half + head, head * 0.82);
    canvas.drawPath(leftArrow, paint);
    // 右端箭头
    final Path rightArrow = Path()
      ..moveTo(half - head, -head * 0.82)
      ..lineTo(half, 0)
      ..lineTo(half - head, head * 0.82);
    canvas.drawPath(rightArrow, paint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DiagonalResizeArrowPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.angleRadians != angleRadians;
  }
}
