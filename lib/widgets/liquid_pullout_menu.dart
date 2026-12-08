import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../services/haptics_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'optical_surface_card.dart';

/// 液态吸附轻菜单中的单个动作项。
@immutable
class LiquidPulloutMenuAction {
  const LiquidPulloutMenuAction({
    this.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.isDestructive = false,
    this.isPrimary = false,
    this.accentTint = false,
    this.trailingBadge,
    this.semanticLabel,
  });

  final Key? key;
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isDestructive;

  /// 是否归入顶部高频主区（顶部优先展示最高频 4 项，其余由 0.6px 细分隔线收纳于下方）。
  final bool isPrimary;

  /// 是否使用主题强调色点亮图标（例如协同/高亮状态）。
  final bool accentTint;

  /// 可选极简等宽尾标（使用 `WithYouMono` 展示）。
  final String? trailingBadge;

  /// 可选无障碍朗读标签（默认回落 [label]）。
  final String? semanticLabel;
}

/// 液态吸附轻菜单几何排布快照（纯数据结构，便于跨端与窄屏回归单测确定性校验）。
@immutable
class LiquidPulloutMenuGeometry {
  const LiquidPulloutMenuGeometry({
    required this.anchorRect,
    required this.cardLeft,
    required this.cardTop,
    required this.cardWidth,
    required this.maxCardHeight,
    required this.bridgeGap,
    required this.opensAbove,
    required this.screenSize,
  });

  final Rect anchorRect;
  final double cardLeft;
  final double cardTop;
  final double cardWidth;
  final double maxCardHeight;
  final double bridgeGap;
  final bool opensAbove;
  final Size screenSize;

  double get cardRight => cardLeft + cardWidth;

  /// 锚点圆钮中心。
  Offset get knobCenter => anchorRect.center;

  /// 锚点圆钮半径（默认 18dp，对应 36×36 顶栏圆钮）。
  double get knobRadius =>
      (math.min(anchorRect.width, anchorRect.height) * 0.5).clamp(16.0, 22.0);
}

/// 纯函数计算液态吸附轻菜单在手机竖/横屏、极窄屏、平板竖/横屏（含对开明信片态）下的精确锚定几何。
LiquidPulloutMenuGeometry computeLiquidPulloutMenuGeometry({
  required Size screenSize,
  required EdgeInsets safePadding,
  Rect? anchorRect,
  double bridgeGap = 10.0,
}) {
  final double screenW =
      screenSize.width.isFinite && screenSize.width > 0 ? screenSize.width : 390.0;
  final double screenH =
      screenSize.height.isFinite && screenSize.height > 0 ? screenSize.height : 844.0;
  final Size safeScreen = Size(screenW, screenH);

  final double padLeft = safePadding.left.isFinite && safePadding.left > 0
      ? safePadding.left
      : 0.0;
  final double padRight = safePadding.right.isFinite && safePadding.right > 0
      ? safePadding.right
      : 0.0;
  final double padTop = safePadding.top.isFinite && safePadding.top > 0
      ? safePadding.top
      : 0.0;
  final double padBottom = safePadding.bottom.isFinite && safePadding.bottom > 0
      ? safePadding.bottom
      : 0.0;

  const double defaultKnobSize = 36.0;
  const double edgeMargin = 12.0;

  final Rect rawAnchor =
      (anchorRect != null &&
          anchorRect.width.isFinite &&
          anchorRect.height.isFinite &&
          anchorRect.left.isFinite &&
          anchorRect.top.isFinite &&
          anchorRect.width > 4.0 &&
          anchorRect.height > 4.0)
      ? anchorRect
      : Rect.fromLTWH(
          math.max(
            padLeft + edgeMargin,
            screenW - padRight - 14.0 - defaultKnobSize,
          ),
          padTop + 9.0,
          defaultKnobSize,
          defaultKnobSize,
        );

  final double clampedKnobW = rawAnchor.width.clamp(32.0, 44.0);
  final double clampedKnobH = rawAnchor.height.clamp(32.0, 44.0);
  final double maxAnchorLeft = math.max(
    padLeft + 6.0,
    screenW - padRight - 6.0 - clampedKnobW,
  );
  final double maxAnchorTop = math.max(
    padTop + 4.0,
    screenH - padBottom - 6.0 - clampedKnobH,
  );
  final Rect safeAnchor = Rect.fromLTWH(
    rawAnchor.left.clamp(padLeft + 6.0, maxAnchorLeft),
    rawAnchor.top.clamp(padTop + 4.0, maxAnchorTop),
    clampedKnobW,
    clampedKnobH,
  );

  // 浮卡宽度 210~248dp，窄屏严格自适应 min(232, screenWidth - 32)，避免遮挡中央主体。
  final double safeHorizontalSpan = math.max(
    180.0,
    screenW - padLeft - padRight - edgeMargin * 2,
  );
  final double targetWidth;
  if (screenW < 360.0) {
    targetWidth = math.min(232.0, screenW - 32.0);
  } else if (screenW >= 600.0) {
    targetWidth = 244.0;
  } else {
    targetWidth = 232.0;
  }
  final double minWidthBound = math.min(210.0, safeHorizontalSpan);
  final double maxWidthBound = math.min(248.0, safeHorizontalSpan);
  final double cardWidth = targetWidth.clamp(minWidthBound, maxWidthBound);

  // 水平优先与触发圆钮右缘对齐：在平板横屏对开态下天然停留在左侧照片区右上角，绝不越界侵入右侧明信片侧板。
  final double minCardLeft = padLeft + edgeMargin;
  final double maxCardLeft = math.max(
    minCardLeft,
    screenW - padRight - edgeMargin - cardWidth,
  );
  final double cardLeft = (safeAnchor.right - cardWidth).clamp(
    minCardLeft,
    maxCardLeft,
  );

  // 最大高度严格限制在 min(screenHeight * 0.62, 420)，并受限于锚点上下剩余安全区。
  final double specHeightCap = math.min(screenH * 0.62, 420.0);
  final double belowTop = safeAnchor.bottom + bridgeGap;
  final double belowAvailable = screenH - padBottom - edgeMargin - belowTop;
  final double aboveAvailable =
      safeAnchor.top - bridgeGap - (padTop + edgeMargin);

  final bool opensAbove =
      belowAvailable < 120.0 && aboveAvailable > belowAvailable;
  final double availableVertical = math.max(
    72.0,
    opensAbove ? aboveAvailable : belowAvailable,
  );
  final double maxCardHeight = math.min(specHeightCap, availableVertical);
  final double cardTop = opensAbove
      ? math.max(padTop + edgeMargin, safeAnchor.top - bridgeGap - maxCardHeight)
      : belowTop;

  return LiquidPulloutMenuGeometry(
    anchorRect: safeAnchor,
    cardLeft: cardLeft,
    cardTop: cardTop,
    cardWidth: cardWidth,
    maxCardHeight: maxCardHeight,
    bridgeGap: bridgeGap,
    opensAbove: opensAbove,
    screenSize: safeScreen,
  );
}

/// 构造圆钮、粘连液滴桥接弧线与 22dp 圆角浮卡的一体化无缝液态轮廓路径。
///
/// 全程采用单一闭合平滑外轮廓 `arcTo` + `cubicTo` 一笔绘成，零 `Path.combine` 布尔运算开销，
/// 保障 120Hz 弹开/吸回全帧顺滑。
Path buildLiquidPulloutUnifiedPath({
  required Offset knobCenter,
  required double knobRadius,
  required Rect cardRect,
  required double cardRadius,
  required double progress,
  required bool opensAbove,
}) {
  final Path knobPath = Path()
    ..addOval(Rect.fromCircle(center: knobCenter, radius: knobRadius));
  final double unitP = progress.clamp(0.0, 1.0);
  if (unitP <= 0.03 || cardRect.width <= 4.0 || cardRect.height <= 4.0) {
    return knobPath;
  }

  final double safeRadius = cardRadius.clamp(
    0.0,
    math.min(cardRect.width * 0.5, cardRect.height * 0.5),
  );

  // 当浮卡与圆钮处于垂直衔接态且水平范围相近时，构造单一闭合平滑液滴外轮廓。
  final bool horizontalAligned =
      knobCenter.dx >= cardRect.left - knobRadius * 0.5 &&
      knobCenter.dx <= cardRect.right + knobRadius * 0.5;
  final double verticalGap = opensAbove
      ? (knobCenter.dy - knobRadius) - cardRect.bottom
      : cardRect.top - (knobCenter.dy + knobRadius);

  if (!horizontalAligned || verticalGap > 48.0 || unitP < 0.10) {
    return Path()
      ..addOval(Rect.fromCircle(center: knobCenter, radius: knobRadius))
      ..addRRect(
        RRect.fromRectAndRadius(cardRect, Radius.circular(safeRadius)),
      );
  }

  final double cx = knobCenter.dx;
  final double cy = knobCenter.dy;
  final double r = knobRadius;
  final double left = cardRect.left;
  final double right = cardRect.right;
  final double top = cardRect.top;
  final double bottom = cardRect.bottom;

  final bool flushRight = (cx + r) >= (right - safeRadius - 2.0);
  final bool flushLeft = (cx - r) <= (left + safeRadius + 2.0);
  final double alphaL = flushLeft ? 0.90 : 0.62;
  final double alphaR = flushRight ? 0.90 : 0.62;
  final double maxCosAlpha = math.max(math.cos(alphaL), math.cos(alphaR));

  // 动画早期卡片边缘尚未离开圆钮接点外侧（cy ± r*0.90 且距接点 >= 1.5dp）或宽度过窄时，
  // 用单一连续平滑圆角外包络过渡，彻底避免颈部贝塞尔曲线倒折自交（零 PathOps）。
  final bool deeplyOverlapped = !opensAbove
      ? top < math.max(cy + r * 0.90, cy + r * maxCosAlpha + 1.5)
      : bottom > math.min(cy - r * 0.90, cy - r * maxCosAlpha - 1.5);
  if (deeplyOverlapped || cardRect.width < r * 2.1 || cardRect.height < safeRadius * 2.0 + 2.0) {
    final Rect envelope = Rect.fromLTRB(
      math.min(left, cx - r),
      math.min(top, cy - r),
      math.max(right, cx + r),
      math.max(bottom, cy + r),
    );
    final double envR = math.min(
      math.max(r, safeRadius),
      math.min(envelope.width * 0.5, envelope.height * 0.5),
    );
    return Path()
      ..addRRect(RRect.fromRectAndRadius(envelope, Radius.circular(envR)));
  }

  final double neckJoinStrength = ((unitP - 0.10) / 0.90).clamp(0.0, 1.0);
  final double leftAvailable = math.max(6.0, cx - left);
  final double rightAvailable = math.max(6.0, right - cx);
  final double leftShoulder = math.min(24.0, leftAvailable * 0.45);
  final double rightShoulder = math.min(24.0, rightAvailable * 0.45);
  final double waistHalf = r * (0.34 + 0.14 * (1.0 - neckJoinStrength));

  final double baseLeftX = (cx - leftShoulder).clamp(
    left + safeRadius,
    math.max(left + safeRadius, cx - r * 0.45),
  );
  final double baseRightX = (cx + rightShoulder).clamp(
    math.min(cx + r * 0.45, right - safeRadius),
    right - safeRadius,
  );
  final double waistLeftX = (cx - waistHalf).clamp(
    math.min(baseLeftX, cx - 2.0),
    math.max(baseLeftX, cx - 2.0),
  );
  final double waistRightX = (cx + waistHalf).clamp(
    math.min(cx + 2.0, baseRightX),
    math.max(cx + 2.0, baseRightX),
  );

  final Path path = Path();
  final Rect knobBounds = Rect.fromCircle(center: knobCenter, radius: r);

  if (!opensAbove) {
    // 向下展开：顺时针一笔画完 圆钮优弧 → 右凹腰 → 浮卡右/下/左/左上 → 左凹腰 → 闭环
    final double aL = math.pi * 0.5 + alphaL;
    final double aR = math.pi * 0.5 - alphaR;
    final double knobLX = cx + r * math.cos(aL);
    final double knobLY = cy + r * math.sin(aL);
    final double knobRX = cx + r * math.cos(aR);
    final double knobRY = cy + r * math.sin(aR);

    path
      ..moveTo(knobLX, knobLY)
      ..arcTo(knobBounds, aL, 2.0 * math.pi - alphaL - alphaR, false);

    if (flushRight) {
      final double targetY = top + safeRadius;
      final double spanY = math.max(2.0, targetY - knobRY);
      final double pinchX = math.min(right, knobRX + (right - knobRX) * 0.16);
      path.cubicTo(
        pinchX,
        knobRY + spanY * 0.42,
        right,
        knobRY + spanY * 0.68,
        right,
        targetY,
      );
    } else {
      final double spanY = math.max(2.0, top - knobRY);
      path
        ..cubicTo(
          waistRightX,
          knobRY + spanY * 0.44,
          waistRightX,
          top - spanY * 0.16,
          baseRightX,
          top,
        )
        ..lineTo(right - safeRadius, top)
        ..arcToPoint(
          Offset(right, top + safeRadius),
          radius: Radius.circular(safeRadius),
        );
    }

    path
      ..lineTo(right, bottom - safeRadius)
      ..arcToPoint(
        Offset(right - safeRadius, bottom),
        radius: Radius.circular(safeRadius),
      )
      ..lineTo(left + safeRadius, bottom)
      ..arcToPoint(
        Offset(left, bottom - safeRadius),
        radius: Radius.circular(safeRadius),
      )
      ..lineTo(left, top + safeRadius);

    if (flushLeft) {
      final double startY = top + safeRadius;
      final double spanY = math.max(2.0, startY - knobLY);
      final double pinchX = math.max(left, knobLX - (knobLX - left) * 0.16);
      path.cubicTo(
        left,
        knobLY + spanY * 0.68,
        pinchX,
        knobLY + spanY * 0.42,
        knobLX,
        knobLY,
      );
    } else {
      final double spanY = math.max(2.0, top - knobLY);
      path.arcToPoint(
        Offset(left + safeRadius, top),
        radius: Radius.circular(safeRadius),
      );
      if (baseLeftX > left + safeRadius + 0.5) {
        path.lineTo(baseLeftX, top);
      }
      path.cubicTo(
        waistLeftX,
        top - spanY * 0.16,
        waistLeftX,
        knobLY + spanY * 0.44,
        knobLX,
        knobLY,
      );
    }

    path.close();
    return path;
  } else {
    // 向上展开（圆钮在浮卡下方）：顺时针一笔画完 圆钮下优弧 → 左凹腰 → 浮卡左/上/右/右下 → 右凹腰 → 闭环
    final double aR = -math.pi * 0.5 + alphaR;
    final double aL = -math.pi * 0.5 - alphaL;
    final double knobRX = cx + r * math.cos(aR);
    final double knobRY = cy + r * math.sin(aR);
    final double knobLX = cx + r * math.cos(aL);
    final double knobLY = cy + r * math.sin(aL);

    path
      ..moveTo(knobRX, knobRY)
      ..arcTo(knobBounds, aR, 2.0 * math.pi - alphaL - alphaR, false);

    if (flushLeft) {
      final double targetY = bottom - safeRadius;
      final double spanY = math.max(2.0, knobLY - targetY);
      final double pinchX = math.max(left, knobLX - (knobLX - left) * 0.16);
      path.cubicTo(
        pinchX,
        knobLY - spanY * 0.42,
        left,
        knobLY - spanY * 0.68,
        left,
        targetY,
      );
    } else {
      final double spanY = math.max(2.0, knobLY - bottom);
      path
        ..cubicTo(
          waistLeftX,
          knobLY - spanY * 0.44,
          waistLeftX,
          bottom + spanY * 0.16,
          baseLeftX,
          bottom,
        )
        ..lineTo(left + safeRadius, bottom)
        ..arcToPoint(
          Offset(left, bottom - safeRadius),
          radius: Radius.circular(safeRadius),
        );
    }

    path
      ..lineTo(left, top + safeRadius)
      ..arcToPoint(
        Offset(left + safeRadius, top),
        radius: Radius.circular(safeRadius),
      )
      ..lineTo(right - safeRadius, top)
      ..arcToPoint(
        Offset(right, top + safeRadius),
        radius: Radius.circular(safeRadius),
      )
      ..lineTo(right, bottom - safeRadius);

    if (flushRight) {
      final double startY = bottom - safeRadius;
      final double spanY = math.max(2.0, knobRY - startY);
      final double pinchX = math.min(right, knobRX + (right - knobRX) * 0.16);
      path.cubicTo(
        right,
        knobRY - spanY * 0.68,
        pinchX,
        knobRY - spanY * 0.42,
        knobRX,
        knobRY,
      );
    } else {
      final double spanY = math.max(2.0, knobRY - bottom);
      path.arcToPoint(
        Offset(right - safeRadius, bottom),
        radius: Radius.circular(safeRadius),
      );
      if (baseRightX < right - safeRadius - 0.5) {
        path.lineTo(baseRightX, bottom);
      }
      path.cubicTo(
        waistRightX,
        bottom + spanY * 0.16,
        waistRightX,
        knobRY - spanY * 0.44,
        knobRX,
        knobRY,
      );
    }

    path.close();
    return path;
  }
}

/// 在全屏看图页右上角「更多操作」圆钮处原地拉出磨砂液态吸附轻菜单。
///
/// - 紧贴 [anchorKey]（或 [anchorRect]）原点弹簧拉展，圆钮图标同步平滑变为 `×`；
/// - 顶部优先展示最多 4 项高频动作（`isPrimary: true`），下方以 `0.6px` 细分隔线收纳其余全部既有动作；
/// - 关闭时沿右上角锚点弹性吸回圆钮（`reduceMotion` 下切换为简洁淡出微缩）；
/// - 屏幕旋转、折叠屏形态变化或退出页面时零崩溃安全收起，绝无残留 Overlay。
Future<T?> showLiquidPulloutMenu<T>({
  required BuildContext context,
  required AdaptivePhotoTheme theme,
  required List<LiquidPulloutMenuAction> actions,
  GlobalKey? anchorKey,
  Rect? anchorRect,
  bool dismissOnViewportResize = true,
  bool enableBlur = false,
  bool useRootNavigator = false,
  String semanticRouteLabel = '更多操作菜单',
  int maxPrimaryActions = 4,
}) {
  if (actions.isEmpty) {
    return Future<T?>.value(null);
  }
  final Rect? resolvedAnchorRect = _resolveGlobalRect(anchorKey) ?? anchorRect;
  final bool reduceMotion = AppMotion.reduceMotionOf(context);
  return Navigator.of(context, rootNavigator: useRootNavigator).push<T>(
    _LiquidPulloutMenuRoute<T>(
      theme: theme,
      actions: actions,
      anchorKey: anchorKey,
      initialAnchorRect: resolvedAnchorRect,
      reduceMotion: reduceMotion,
      dismissOnViewportResize: dismissOnViewportResize,
      enableBlur: enableBlur,
      semanticRouteLabel: semanticRouteLabel,
      maxPrimaryActions: maxPrimaryActions,
    ),
  );
}

Rect? _resolveGlobalRect(GlobalKey? key) {
  final BuildContext? ctx = key?.currentContext;
  if (ctx == null || !ctx.mounted) return null;
  final RenderObject? ro = ctx.findRenderObject();
  if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
  final Offset origin = ro.localToGlobal(Offset.zero);
  final Size size = ro.size;
  if (!origin.dx.isFinite ||
      !origin.dy.isFinite ||
      !size.width.isFinite ||
      !size.height.isFinite ||
      size.isEmpty) {
    return null;
  }
  return origin & size;
}

class _LiquidPulloutMenuRoute<T> extends PopupRoute<T> {
  _LiquidPulloutMenuRoute({
    required this.theme,
    required this.actions,
    required this.anchorKey,
    required this.initialAnchorRect,
    required this.reduceMotion,
    required this.dismissOnViewportResize,
    required this.enableBlur,
    required this.semanticRouteLabel,
    required this.maxPrimaryActions,
  });

  final AdaptivePhotoTheme theme;
  final List<LiquidPulloutMenuAction> actions;
  final GlobalKey? anchorKey;
  final Rect? initialAnchorRect;
  final bool reduceMotion;
  final bool dismissOnViewportResize;
  final bool enableBlur;
  final String semanticRouteLabel;
  final int maxPrimaryActions;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => '关闭更多操作';

  @override
  Duration get transitionDuration => reduceMotion
      ? AppMotion.reducedMotionFade
      : const Duration(milliseconds: 270);

  @override
  Duration get reverseTransitionDuration => reduceMotion
      ? AppMotion.reducedMotionFade
      : const Duration(milliseconds: 200);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return LiquidPulloutMenu(
      theme: theme,
      actions: actions,
      animation: animation,
      anchorKey: anchorKey,
      initialAnchorRect: initialAnchorRect,
      dismissOnViewportResize: dismissOnViewportResize,
      enableBlur: enableBlur,
      semanticRouteLabel: semanticRouteLabel,
      maxPrimaryActions: maxPrimaryActions,
      onRequestDismiss: () {
        if (isCurrent) {
          Navigator.of(context).pop();
        }
      },
    );
  }
}

/// 液态吸附轻菜单核心展示舞台（可由 [showLiquidPulloutMenu] 承载，也可在单测中独立挂载检验）。
class LiquidPulloutMenu extends StatefulWidget {
  const LiquidPulloutMenu({
    super.key,
    required this.theme,
    required this.actions,
    required this.animation,
    required this.onRequestDismiss,
    this.anchorKey,
    this.initialAnchorRect,
    this.dismissOnViewportResize = true,
    this.enableBlur = false,
    this.semanticRouteLabel = '更多操作菜单',
    this.maxPrimaryActions = 4,
  });

  final AdaptivePhotoTheme theme;
  final List<LiquidPulloutMenuAction> actions;
  final Animation<double> animation;
  final VoidCallback onRequestDismiss;
  final GlobalKey? anchorKey;
  final Rect? initialAnchorRect;
  final bool dismissOnViewportResize;
  final bool enableBlur;
  final String semanticRouteLabel;
  final int maxPrimaryActions;

  /// 浮卡圆角半径（规格固定 22dp）。
  static const double cardCornerRadius = 22.0;

  @override
  State<LiquidPulloutMenu> createState() => _LiquidPulloutMenuState();
}

class _LiquidPulloutMenuState extends State<LiquidPulloutMenu> {
  static const SpringDescription _pulloutSpring = SpringDescription(
    mass: 1.0,
    stiffness: 320.0,
    damping: 22.0,
  );

  late final _SpringCurve _openCurve = _SpringCurve(_pulloutSpring);
  static const _SuctionReverseCurve _reverseCurve = _SuctionReverseCurve();
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _measuredContentKey = GlobalKey();
  final ValueNotifier<double> _contentOpacityNotifier = ValueNotifier<double>(
    1.0,
  );
  late final Animation<double> _contentOpacityAnimation =
      Animation<double>.fromValueListenable(_contentOpacityNotifier);
  double? _measuredCardHeight;
  bool _showBottomScrollFade = false;
  Size? _initialViewportSize;
  bool _resizeDismissScheduled = false;
  bool _actionDispatched = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_updateBottomScrollFade);
    _scheduleMeasureContentHeight();
  }

  @override
  void dispose() {
    _scrollController.removeListener(_updateBottomScrollFade);
    _scrollController.dispose();
    _contentOpacityNotifier.dispose();
    super.dispose();
  }

  void _updateBottomScrollFade() {
    if (!mounted || !_scrollController.hasClients) return;
    final ScrollPosition pos = _scrollController.position;
    final bool hasMoreBelow =
        pos.maxScrollExtent > 2.0 && pos.pixels < pos.maxScrollExtent - 2.0;
    if (hasMoreBelow != _showBottomScrollFade) {
      setState(() => _showBottomScrollFade = hasMoreBelow);
    }
  }

  @override
  void didUpdateWidget(covariant LiquidPulloutMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.actions.length != widget.actions.length) {
      _scheduleMeasureContentHeight();
    }
  }

  void _scheduleMeasureContentHeight() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final RenderObject? ro =
          _measuredContentKey.currentContext?.findRenderObject();
      if (ro is RenderBox && ro.hasSize && ro.attached) {
        final double h = ro.size.height;
        if (h.isFinite &&
            h > 20.0 &&
            (_measuredCardHeight == null ||
                (_measuredCardHeight! - h).abs() > 0.5)) {
          setState(() => _measuredCardHeight = h);
        }
      }
      _updateBottomScrollFade();
    });
  }

  void _checkViewportResize(Size currentSize) {
    if (!widget.dismissOnViewportResize) return;
    final Size? initial = _initialViewportSize;
    if (initial == null) {
      _initialViewportSize = currentSize;
      return;
    }
    final bool changed =
        (initial.width - currentSize.width).abs() > 1.0 ||
        (initial.height - currentSize.height).abs() > 1.0;
    if (changed && !_resizeDismissScheduled) {
      _resizeDismissScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.onRequestDismiss();
      });
    }
  }

  void _handleCloseTap() {
    if (_actionDispatched) return;
    HapticsService.instance.trigger(HapticCue.lightTap);
    widget.onRequestDismiss();
  }

  void _handleActionTap(LiquidPulloutMenuAction action) {
    if (_actionDispatched) return;
    _actionDispatched = true;
    HapticsService.instance.trigger(HapticCue.lightTap);
    widget.onRequestDismiss();
    // 退场后通过微任务调度动作回调，避免与当前弹出路由 pop 产生同步焦点/路由栈竞态。
    unawaited(Future<void>.microtask(action.onTap));
  }

  double _evaluatePulloutProgress(double raw, bool isReversing, bool reduce) {
    final double clamped = raw.clamp(0.0, 1.0);
    if (reduce) {
      return Curves.easeOut.transform(clamped);
    }
    if (isReversing) {
      // 关闭时沿右上角锚点干脆弹性吸回圆钮（无底部停滞）。
      return _reverseCurve.transform(clamped);
    }
    return _openCurve.transform(clamped);
  }

  Color _resolveSurfaceFill(AdaptivePhotoTheme theme) {
    // 完整适配 6 套 GalleryThemePack 主题与暗房看图氛围：
    // 默认采用高定半透玻璃填色（零实时 BackdropFilter，保证看图/弹幕 120Hz 满帧）。
    final Color base = theme.isLight ? theme.paperFrameBg : theme.glassFillElevated;
    final double alpha = widget.enableBlur
        ? (theme.isLight ? 0.91 : 0.90)
        : (theme.isLight ? 0.95 : 0.94);
    return base.withValues(alpha: alpha);
  }

  Color _resolveBarrierColor(AdaptivePhotoTheme theme) {
    return theme.pack.opticalShadowInk.withValues(
      alpha: theme.isLight ? 0.14 : 0.28,
    );
  }

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final EdgeInsets rawSafePadding = MediaQuery.paddingOf(context);
    final double keyboardBottom = MediaQuery.viewInsetsOf(context).bottom;
    final EdgeInsets safePadding = rawSafePadding.copyWith(
      bottom: math.max(rawSafePadding.bottom, keyboardBottom),
    );
    final double textScale = MediaQuery.textScalerOf(context)
        .scale(1.0)
        .clamp(1.0, 2.0);
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    _checkViewportResize(screenSize);

    final Rect? liveAnchorRect =
        _resolveGlobalRect(widget.anchorKey) ?? widget.initialAnchorRect;
    final LiquidPulloutMenuGeometry geo = computeLiquidPulloutMenuGeometry(
      screenSize: screenSize,
      safePadding: safePadding,
      anchorRect: liveAnchorRect,
    );

    final List<LiquidPulloutMenuAction> primaryActions =
        <LiquidPulloutMenuAction>[];
    final List<LiquidPulloutMenuAction> secondaryActions =
        <LiquidPulloutMenuAction>[];
    final int primaryCap = widget.maxPrimaryActions.clamp(0, widget.actions.length);
    for (final LiquidPulloutMenuAction item in widget.actions) {
      if (item.isPrimary && primaryActions.length < primaryCap) {
        primaryActions.add(item);
      } else {
        secondaryActions.add(item);
      }
    }
    // 若调用方未显式标记 isPrimary，则自动取前 maxPrimaryActions 项作为顶部高频区。
    if (primaryActions.isEmpty && widget.actions.isNotEmpty) {
      final int split = math.min(primaryCap, widget.actions.length);
      primaryActions.addAll(widget.actions.take(split));
      secondaryActions
        ..clear()
        ..addAll(widget.actions.skip(split));
    }

    final AdaptivePhotoTheme theme = widget.theme;
    final Color surfaceFill = _resolveSurfaceFill(theme);
    final Color barrierColor = _resolveBarrierColor(theme);

    // 预估首帧卡片高度按有效 textScale 缩放，消除 1.5x 大字号首帧背景框偏矮突跳。
    final double estPrimaryRowH = math.max(44.0, 38.0 * textScale);
    final double estSecondaryRowH = math.max(42.0, 35.0 * textScale);
    final double estimatedHeight =
        12.0 +
        primaryActions.length * estPrimaryRowH +
        (primaryActions.isNotEmpty && secondaryActions.isNotEmpty ? 9.0 : 0.0) +
        secondaryActions.length * estSecondaryRowH;
    final double targetCardHeight =
        (_measuredCardHeight ?? estimatedHeight).clamp(56.0, geo.maxCardHeight);
    final double actualCardTop = geo.opensAbove
        ? math.max(
            safePadding.top + 12.0,
            geo.anchorRect.top - geo.bridgeGap - targetCardHeight,
          )
        : geo.cardTop;
    final Rect fullCardRect = Rect.fromLTWH(
      geo.cardLeft,
      actualCardTop,
      geo.cardWidth,
      targetCardHeight,
    );

    final bool hasOverflowEstimate =
        (_measuredCardHeight ?? estimatedHeight) > geo.maxCardHeight + 2.0;
    final bool effectiveShowScrollFade = _scrollController.hasClients
        ? _showBottomScrollFade
        : hasOverflowEstimate;

    final Widget menuScrollContent = Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: geo.cardWidth,
          maxWidth: geo.cardWidth,
          maxHeight: geo.maxCardHeight,
        ),
        child: Stack(
          children: <Widget>[
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (_) {
                _updateBottomScrollFade();
                return false;
              },
              child: SingleChildScrollView(
                key: const Key('liquid_pullout_menu_scroll_view'),
                controller: _scrollController,
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                child: Padding(
                  key: _measuredContentKey,
                  padding: const EdgeInsets.symmetric(vertical: 6.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (final LiquidPulloutMenuAction action
                          in primaryActions)
                        _LiquidMenuActionRow(
                          action: action,
                          theme: theme,
                          compact: false,
                          onPressed: () => _handleActionTap(action),
                        ),
                      if (primaryActions.isNotEmpty &&
                          secondaryActions.isNotEmpty) ...<Widget>[
                        Padding(
                          key: const Key('liquid_pullout_menu_divider'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14.0,
                            vertical: 4.0,
                          ),
                          child: Container(
                            height: 0.6,
                            color: theme.dividerColor,
                          ),
                        ),
                      ],
                      for (final LiquidPulloutMenuAction action
                          in secondaryActions)
                        _LiquidMenuActionRow(
                          action: action,
                          theme: theme,
                          compact: true,
                          onPressed: () => _handleActionTap(action),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            // 列表溢出时的 14dp 底部柔雾渐隐滚动暗示（滚到底部自动消隐，绝不遮挡点击）
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 14.0,
              child: IgnorePointer(
                child: AnimatedOpacity(
                  key: const Key('liquid_pullout_menu_scroll_fade'),
                  opacity: effectiveShowScrollFade ? 1.0 : 0.0,
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          surfaceFill.withValues(alpha: 0.0),
                          surfaceFill.withValues(alpha: 0.96),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: widget.semanticRouteLabel,
      child: AnimatedBuilder(
        animation: widget.animation,
        child: menuScrollContent,
        builder: (context, menuChild) {
          final double raw = widget.animation.value.clamp(0.0, 1.0);
          final bool isReversing =
              widget.animation.status == AnimationStatus.reverse;
          final double springP = _evaluatePulloutProgress(
            raw,
            isReversing,
            reduceMotion,
          );
          final double unitP = springP.clamp(0.0, 1.0);

          // 计算实时动画态卡片矩形：非 reduceMotion 从锚点圆钮原地弹性拉展；reduceMotion 简洁微缩淡入。
          final Rect animatedCardRect = _interpolateCardRect(
            fullCardRect: fullCardRect,
            knobCenter: geo.knobCenter,
            knobRadius: geo.knobRadius,
            opensAbove: geo.opensAbove,
            progress: springP,
            reduceMotion: reduceMotion,
          );

          final double animatedRadius = reduceMotion
              ? LiquidPulloutMenu.cardCornerRadius
              : ui.lerpDouble(
                  geo.knobRadius,
                  LiquidPulloutMenu.cardCornerRadius,
                  unitP,
                )!;

          final Path unifiedPath = buildLiquidPulloutUnifiedPath(
            knobCenter: geo.knobCenter,
            knobRadius: geo.knobRadius,
            cardRect: animatedCardRect,
            cardRadius: animatedRadius,
            progress: reduceMotion ? 1.0 : springP,
            opensAbove: geo.opensAbove,
          );

          final double surfaceOpacity = reduceMotion
              ? unitP
              : (raw / 0.25).clamp(0.0, 1.0);
          final double contentOpacity = reduceMotion
              ? unitP
              : ((unitP - 0.18) / 0.64).clamp(0.0, 1.0);
          _contentOpacityNotifier.value = contentOpacity;

          // 微弱透视缩放弹簧矩阵（仅非 reduceMotion 时附加，增强液态拉展空间感）。
          final double contentScaleX = reduceMotion
              ? ui.lerpDouble(0.96, 1.0, unitP)!
              : (animatedCardRect.width / math.max(1.0, fullCardRect.width))
                    .clamp(0.20, 1.06);
          final double contentScaleY = reduceMotion
              ? ui.lerpDouble(0.96, 1.0, unitP)!
              : (animatedCardRect.height / math.max(1.0, fullCardRect.height))
                    .clamp(0.16, 1.06);
          final double tiltX = reduceMotion
              ? 0.0
              : (1.0 - unitP) * (geo.opensAbove ? 0.11 : -0.11);

          final Matrix4 contentTransform = Matrix4.identity()
            ..setEntry(3, 2, 0.0011)
            ..rotateX(tiltX)
            ..scaleByDouble(contentScaleX, contentScaleY, 1.0, 1.0);

          final double relPivotX =
              ((geo.knobCenter.dx - fullCardRect.left) /
                      math.max(1.0, fullCardRect.width))
                  .clamp(0.08, 0.92);
          final Alignment contentTransformAlign = Alignment(
            relPivotX * 2.0 - 1.0,
            geo.opensAbove ? 1.0 : -1.0,
          );

          // 仅在显式开启 enableBlur 且展开静止后启用适度轻量模糊，动画期与默认态 0 模糊保 120Hz。
          final bool shouldBlur =
              widget.enableBlur &&
              !reduceMotion &&
              widget.animation.status == AnimationStatus.completed &&
              surfaceFill.a < 0.95;

          // 收紧渲染层至锚点+浮卡最小包围盒（外扩 18dp 容阴影），避免全屏绘制与全屏离屏层。
          final Rect rawPathBounds = unifiedPath.getBounds();
          final Rect screenBounds = Offset.zero & screenSize;
          final Rect surfaceBounds = rawPathBounds
              .inflate(18.0)
              .intersect(screenBounds);
          final Rect safeSurfaceBounds =
              (surfaceBounds.width > 1.0 && surfaceBounds.height > 1.0)
              ? surfaceBounds
              : screenBounds;
          final Path localUnifiedPath = unifiedPath.shift(
            -safeSurfaceBounds.topLeft,
          );
          final double effectiveSurfaceIntensity = unitP * surfaceOpacity;
          final Color effectiveSurfaceFill = surfaceFill.withValues(
            alpha: (surfaceFill.a * surfaceOpacity).clamp(0.0, 1.0),
          );

          return Stack(
            key: const Key('liquid_pullout_menu_overlay'),
            fit: StackFit.expand,
            children: <Widget>[
              // 极克制暗房焦点柔暗遮罩，点击任意空白处沿右上角锚点弹性吸回。
              Positioned.fill(
                child: GestureDetector(
                  key: const Key('liquid_pullout_menu_barrier'),
                  behavior: HitTestBehavior.opaque,
                  onTap: _handleCloseTap,
                  child: ColoredBox(
                    color: barrierColor.withValues(
                      alpha: barrierColor.a * raw,
                    ),
                  ),
                ),
              ),

              // 一体化液态轮廓层：收紧至最小包围盒，无全屏 Opacity saveLayer、无大半径实时模糊。
              Positioned.fromRect(
                rect: safeSurfaceBounds,
                child: IgnorePointer(
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      CustomPaint(
                        painter: _LiquidPulloutShadowPainter(
                          path: localUnifiedPath,
                          theme: theme,
                          intensity: effectiveSurfaceIntensity,
                        ),
                      ),
                      ClipPath(
                        clipper: _UnifiedLiquidPathClipper(localUnifiedPath),
                        child: shouldBlur
                            ? BackdropFilter(
                                filter: ui.ImageFilter.blur(
                                  sigmaX: 10.0,
                                  sigmaY: 10.0,
                                ),
                                child: _LiquidSurfaceFillLayer(
                                  surfaceFill: effectiveSurfaceFill,
                                  opacity: surfaceOpacity,
                                  theme: theme,
                                ),
                              )
                            : _LiquidSurfaceFillLayer(
                                surfaceFill: effectiveSurfaceFill,
                                opacity: surfaceOpacity,
                                theme: theme,
                              ),
                      ),
                      CustomPaint(
                        painter: _LiquidPulloutBorderPainter(
                          path: localUnifiedPath,
                          theme: theme,
                          intensity: effectiveSurfaceIntensity,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // 浮卡本体区：含 OpticalRimOverlay 顶缘微距高光与纯合成层 FadeTransition 淡入。
              Positioned(
                left: fullCardRect.left,
                top: fullCardRect.top,
                width: fullCardRect.width,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: geo.maxCardHeight),
                  child: Transform(
                    alignment: contentTransformAlign,
                    transform: contentTransform,
                    child: FadeTransition(
                      opacity: _contentOpacityAnimation,
                      child: ClipRRect(
                        key: const Key('liquid_pullout_menu_card'),
                        borderRadius: BorderRadius.circular(
                          LiquidPulloutMenu.cardCornerRadius,
                        ),
                        child: OpticalRimOverlay(
                          theme: theme,
                          borderRadius: LiquidPulloutMenu.cardCornerRadius,
                          strokeWidth: 0.65,
                          child: menuChild!,
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // 锚点圆钮交互层：精准贴合右上角触发圆钮，图标在 more_horiz 与 × 间平滑旋转形变。
              Positioned.fromRect(
                rect: geo.anchorRect,
                child: Semantics(
                  button: true,
                  excludeSemantics: true,
                  label: '关闭更多操作',
                  child: Tooltip(
                    message: '关闭更多操作',
                    child: GestureDetector(
                      key: const Key('liquid_pullout_menu_close_btn'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _handleCloseTap,
                      child: Center(
                        child: _LiquidMorphCloseIcon(
                          progress: unitP,
                          reduceMotion: reduceMotion,
                          color: theme.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Rect _interpolateCardRect({
    required Rect fullCardRect,
    required Offset knobCenter,
    required double knobRadius,
    required bool opensAbove,
    required double progress,
    required bool reduceMotion,
  }) {
    if (reduceMotion) {
      return fullCardRect;
    }
    final double p = progress.clamp(0.0, 1.05);
    final double sx = ui.lerpDouble(0.20, 1.0, p)!.clamp(0.14, 1.04);
    final double sy = ui.lerpDouble(0.14, 1.0, p)!.clamp(0.10, 1.05);
    final double curW = fullCardRect.width * sx;
    final double curH = fullCardRect.height * sy;

    final double rawAnchorRatio =
        ((knobCenter.dx - fullCardRect.left) /
                math.max(1.0, fullCardRect.width))
            .clamp(0.0, 1.0);
    final double curLeft = knobCenter.dx - curW * rawAnchorRatio;

    final double curTop;
    if (opensAbove) {
      final double curBottom = ui.lerpDouble(
        knobCenter.dy + knobRadius * 0.2,
        fullCardRect.bottom,
        p,
      )!;
      curTop = curBottom - curH;
    } else {
      curTop = ui.lerpDouble(
        knobCenter.dy - knobRadius * 0.2,
        fullCardRect.top,
        p,
      )!;
    }
    return Rect.fromLTWH(curLeft, curTop, curW, curH);
  }
}

class _LiquidSurfaceFillLayer extends StatelessWidget {
  const _LiquidSurfaceFillLayer({
    required this.surfaceFill,
    required this.opacity,
    required this.theme,
  });

  final Color surfaceFill;
  final double opacity;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    final double op = opacity.clamp(0.0, 1.0);
    final Color topTint = theme.isLight
        ? Colors.white.withValues(alpha: 0.24 * op)
        : Colors.white.withValues(alpha: 0.05 * op);
    final Color bottomTint = theme.isLight
        ? theme.surfaceSecondary.withValues(alpha: 0.16 * op)
        : Colors.black.withValues(alpha: 0.08 * op);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surfaceFill,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[topTint, bottomTint],
        ),
      ),
    );
  }
}

class _LiquidMorphCloseIcon extends StatelessWidget {
  const _LiquidMorphCloseIcon({
    required this.progress,
    required this.reduceMotion,
    required this.color,
  });

  final double progress;
  final bool reduceMotion;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (reduceMotion) {
      return Icon(
        Icons.close_rounded,
        size: 18.0,
        color: color,
      );
    }
    final double p = progress.clamp(0.0, 1.0);
    final double moreAlpha = (1.0 - p * 1.65).clamp(0.0, 1.0);
    final double closeAlpha = ((p - 0.18) / 0.82).clamp(0.0, 1.0);
    return Stack(
      alignment: Alignment.center,
      children: <Widget>[
        if (moreAlpha > 0.01)
          Transform.rotate(
            angle: p * math.pi * 0.5,
            child: Transform.scale(
              scale: 1.0 - 0.25 * p,
              child: Icon(
                Icons.more_horiz_rounded,
                size: 18.5,
                color: color.withValues(alpha: (color.a * moreAlpha).clamp(0.0, 1.0)),
              ),
            ),
          ),
        if (closeAlpha > 0.01)
          Transform.rotate(
            angle: (p - 1.0) * math.pi * 0.5,
            child: Transform.scale(
              scale: 0.72 + 0.28 * p,
              child: Icon(
                Icons.close_rounded,
                size: 18.0,
                color: color.withValues(alpha: (color.a * closeAlpha).clamp(0.0, 1.0)),
              ),
            ),
          ),
      ],
    );
  }
}

class _LiquidMenuActionRow extends StatelessWidget {
  const _LiquidMenuActionRow({
    required this.action,
    required this.theme,
    required this.compact,
    required this.onPressed,
  });

  final LiquidPulloutMenuAction action;
  final AdaptivePhotoTheme theme;
  final bool compact;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final Color textColor = action.isDestructive
        ? theme.dangerColor
        : theme.textPrimary;
    final Color iconColor = action.isDestructive
        ? theme.dangerColor
        : (action.accentTint
              ? theme.accent
              : theme.textPrimary.withValues(alpha: 0.86));
    final Color splashColor = (action.isDestructive
            ? theme.dangerColor
            : theme.accent)
        .withValues(alpha: theme.isLight ? 0.10 : 0.16);

    return Semantics(
      button: true,
      excludeSemantics: true,
      label: action.semanticLabel ?? action.label,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5.0),
        child: InkWell(
          key: action.key,
          onTap: onPressed,
          borderRadius: BorderRadius.circular(13.0),
          splashColor: splashColor,
          highlightColor: splashColor,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: compact ? 42.0 : 44.0),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 10.0,
                vertical: compact ? 7.5 : 9.0,
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    action.icon,
                    size: compact ? 17.0 : 18.5,
                    color: iconColor,
                  ),
                  const SizedBox(width: 11.0),
                  Expanded(
                    child: Text(
                      action.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: textColor,
                        fontSize: compact ? 13.5 : 14.0,
                        height: 1.25,
                        fontWeight: compact ? FontWeight.w400 : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (action.trailingBadge != null &&
                      action.trailingBadge!.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(width: 6.0),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 88.0),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6.0,
                          vertical: 2.0,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999.0),
                          color: theme.surfaceSecondary.withValues(
                            alpha: theme.isLight ? 0.85 : 0.72,
                          ),
                        ),
                        child: Text(
                          action.trailingBadge!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.monoMetaStyle(
                            color: theme.textSecondary,
                            fontSize: 10.0,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _UnifiedLiquidPathClipper extends CustomClipper<Path> {
  const _UnifiedLiquidPathClipper(this.path);

  final Path path;

  @override
  Path getClip(Size size) => path;

  @override
  bool shouldReclip(covariant _UnifiedLiquidPathClipper oldClipper) {
    return oldClipper.path != path;
  }
}

class _LiquidPulloutShadowPainter extends CustomPainter {
  const _LiquidPulloutShadowPainter({
    required this.path,
    required this.theme,
    required this.intensity,
  });

  final Path path;
  final AdaptivePhotoTheme theme;
  final double intensity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || intensity <= 0.01 || theme.shadowStrength <= 0.01) {
      return;
    }
    final Color ink = theme.pack.opticalShadowInk;
    final double strength = (theme.shadowStrength * intensity).clamp(0.0, 1.4);

    // 零 MaskFilter.blur 的多层轻量柔光扩散影（120Hz GPU 零高斯模糊开销，兼顾层次纵深）
    final double outerAlpha = ((theme.isLight ? 0.032 : 0.085) * strength)
        .clamp(0.0, 0.16);
    final double midAlpha = ((theme.isLight ? 0.052 : 0.135) * strength)
        .clamp(0.0, 0.24);
    final double contactAlpha = ((theme.isLight ? 0.075 : 0.19) * strength)
        .clamp(0.0, 0.34);

    final Paint shadowStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    canvas.save();
    canvas.translate(0.0, 8.0);
    shadowStroke
      ..strokeWidth = 14.0
      ..color = ink.withValues(alpha: outerAlpha);
    canvas.drawPath(path, shadowStroke);
    canvas.restore();

    canvas.save();
    canvas.translate(0.0, 4.5);
    shadowStroke
      ..strokeWidth = 7.0
      ..color = ink.withValues(alpha: midAlpha);
    canvas.drawPath(path, shadowStroke);
    canvas.restore();

    canvas.save();
    canvas.translate(0.0, 2.0);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.fill
        ..isAntiAlias = true
        ..color = ink.withValues(alpha: contactAlpha),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LiquidPulloutShadowPainter oldDelegate) {
    return oldDelegate.path != path ||
        oldDelegate.theme != theme ||
        oldDelegate.intensity != intensity;
  }
}

class _LiquidPulloutBorderPainter extends CustomPainter {
  const _LiquidPulloutBorderPainter({
    required this.path,
    required this.theme,
    required this.intensity,
  });

  final Path path;
  final AdaptivePhotoTheme theme;
  final double intensity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || intensity <= 0.01) return;
    final Color rimColor = theme.isLight
        ? theme.cardBorderColor
        : Colors.white.withValues(alpha: 0.14);
    final Paint strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.65
      ..isAntiAlias = true
      ..color = rimColor.withValues(
        alpha: (rimColor.a * intensity).clamp(0.0, 1.0),
      );
    canvas.drawPath(path, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _LiquidPulloutBorderPainter oldDelegate) {
    return oldDelegate.path != path ||
        oldDelegate.theme != theme ||
        oldDelegate.intensity != intensity;
  }
}

/// 基于 [SpringSimulation] 的柔和液态拉展弹簧曲线（轻微优雅过冲后稳态收束于 1.0）。
class _SpringCurve extends Curve {
  _SpringCurve(SpringDescription description)
      : _simulation = SpringSimulation(description, 0.0, 1.0, 0.0);

  final SpringSimulation _simulation;

  @override
  double transformInternal(double t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    // 映射到 0.58s 物理时间窗，使终点自然贴合 1.0。
    return _simulation.x(t * 0.58).clamp(0.0, 1.05);
  }
}

/// 关闭吸回物理曲线：t 从 1.0 递减至 0.0 时先做极轻蓄力再沿锚点快速收束归零。
class _SuctionReverseCurve extends Curve {
  const _SuctionReverseCurve();

  @override
  double transformInternal(double t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    final double u = 1.0 - t;
    // 前段极轻蓄力感，后段顺滑三次方加速吸入圆钮。
    final double eased = 1.0 - u * u * (2.65 - 1.65 * u);
    return eased.clamp(0.0, 1.02);
  }
}
