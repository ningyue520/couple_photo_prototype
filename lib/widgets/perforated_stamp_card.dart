import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:material_ui/material_ui.dart';

import '../models/milestone_model.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';

/// 里程碑「齿孔邮票纪念卡片墙」横向精选条：
/// - 最多呈现 8 张含真实照片的里程碑节点，0 张时不渲染占 `0px`；
/// - 奇偶卡严格上下交错（奇数卡上纸下齿孔照、偶数卡上齿孔照下纸面），配合等宽编号 `01/02…`
///   与定制双相框线稿小图标，呈现美术馆纪念邮票陈列质感；
/// - 单卡外包 `RepaintBoundary`，支持按压/轻拖 `<= 4°` 纯 GPU 3D 微倾与柔和斜向高光，
///   开启 `reduceMotion` 自动关闭 3D 倾斜；零实时高斯模糊。
class PerforatedStampStrip extends StatelessWidget {
  const PerforatedStampStrip({
    super.key,
    required this.nodes,
    required this.theme,
    required this.cardWidth,
    required this.cardHeight,
    required this.dpr,
    required this.onTapNode,
    this.horizontalPadding = 0.0,
    this.cardSpacing = 14.0,
  });

  final List<LoveMilestoneNode> nodes;
  final AdaptivePhotoTheme theme;
  final double cardWidth;
  final double cardHeight;
  final double dpr;
  final ValueChanged<LoveMilestoneNode> onTapNode;
  final double horizontalPadding;
  final double cardSpacing;

  @override
  Widget build(BuildContext context) {
    final List<LoveMilestoneNode> photoNodes = nodes
        .where((n) => n.hasPhoto && n.photoEntry != null)
        .take(8)
        .toList(growable: false);
    if (photoNodes.isEmpty) {
      return const SizedBox.shrink();
    }

    // 底部预留 10dp 供柔和卡片投影自然延展，顶部保持 0dp 以确保平板横屏右栏顶线与左栏严格齐平。
    const double bottomShadowAllowance = 10.0;
    final double itemStep = cardWidth + cardSpacing;

    return KeyedSubtree(
      key: const Key('milestones_perforated_stamp_strip'),
      child: SizedBox(
        height: cardHeight + bottomShadowAllowance,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.hardEdge,
          scrollCacheExtent: ScrollCacheExtent.pixels(cardWidth * 1.5),
          itemExtent: itemStep,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            0.0,
            math.max(0.0, horizontalPadding - cardSpacing),
            bottomShadowAllowance,
          ),
          itemCount: photoNodes.length,
          itemBuilder: (context, index) {
            final LoveMilestoneNode node = photoNodes[index];
            return Padding(
              padding: EdgeInsets.only(right: cardSpacing),
              child: PerforatedStampCard(
                key: ValueKey<String>('milestone_stamp_card_${node.id}'),
                node: node,
                displayIndex: index + 1,
                theme: theme,
                width: cardWidth,
                height: cardHeight,
                dpr: dpr,
                onTap: () => onTapNode(node),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 单枚齿孔邮票纪念卡（奇偶交错纸面与摄影半幅 + 纯 Flutter 代码齿孔裁剪 + 3D 微倾高光）。
class PerforatedStampCard extends StatefulWidget {
  const PerforatedStampCard({
    super.key,
    required this.node,
    required this.displayIndex,
    required this.theme,
    required this.width,
    required this.height,
    required this.dpr,
    required this.onTap,
  });

  final LoveMilestoneNode node;
  final int displayIndex;
  final AdaptivePhotoTheme theme;
  final double width;
  final double height;
  final double dpr;
  final VoidCallback onTap;

  @override
  State<PerforatedStampCard> createState() => _PerforatedStampCardState();
}

class _PerforatedStampCardState extends State<PerforatedStampCard>
    with SingleTickerProviderStateMixin {
  static const double _maxTiltRadians = 3.6 * math.pi / 180.0;
  static const double _notchRadius = 3.6;
  static const double _horizontalDragCancelSlop = 8.0;

  late final AnimationController _pressController;
  final ValueNotifier<Offset> _pointerNotifier = ValueNotifier<Offset>(
    Offset.zero,
  );
  late final Listenable _tiltListenable;

  int? _activePointerId;
  Offset? _pointerDownPos;
  bool _isTouching = false;
  bool _cancelledByScroll = false;

  @override
  void initState() {
    super.initState();
    _pressController = AnimationController(
      vsync: this,
      value: 0.0,
      duration: const Duration(milliseconds: 85),
      reverseDuration: const Duration(milliseconds: 200),
    );
    _tiltListenable = Listenable.merge(<Listenable>[
      _pressController,
      _pointerNotifier,
    ]);
  }

  @override
  void dispose() {
    _pressController.dispose();
    _pointerNotifier.dispose();
    super.dispose();
  }

  void _updateNormalizedPointer(Offset localPos) {
    final double nx = ((localPos.dx / math.max(1.0, widget.width)) * 2.0 - 1.0)
        .clamp(-1.0, 1.0);
    final double ny = ((localPos.dy / math.max(1.0, widget.height)) * 2.0 - 1.0)
        .clamp(-1.0, 1.0);
    final Offset current = _pointerNotifier.value;
    if ((nx - current.dx).abs() > 0.02 || (ny - current.dy).abs() > 0.02) {
      _pointerNotifier.value = Offset(nx, ny);
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (AppMotion.reduceMotionOf(context)) return;
    if (_activePointerId != null && _activePointerId != event.pointer) return;
    _activePointerId = event.pointer;
    _pointerDownPos = event.localPosition;
    _cancelledByScroll = false;
    _isTouching = true;
    _updateNormalizedPointer(event.localPosition);
    _pressController.animateTo(
      1.0,
      duration: const Duration(milliseconds: 85),
      curve: Curves.easeOut,
    );
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (_activePointerId != event.pointer) return;
    if (!_isTouching || _cancelledByScroll) return;
    if (AppMotion.reduceMotionOf(context)) {
      _resetPointer();
      return;
    }
    final Offset? downPos = _pointerDownPos;
    if (downPos != null) {
      final Offset delta = event.localPosition - downPos;
      if (delta.dx.abs() > _horizontalDragCancelSlop ||
          delta.distance > kTouchSlop) {
        _cancelledByScroll = true;
        _resetPointer();
        return;
      }
    }
    _updateNormalizedPointer(event.localPosition);
  }

  void _handlePointerEnd(int pointerId) {
    if (_activePointerId != pointerId) return;
    _resetPointer();
  }

  void _resetPointer() {
    _activePointerId = null;
    _pointerDownPos = null;
    if (!_isTouching && _pressController.value == 0.0) return;
    _isTouching = false;
    _pressController.animateTo(
      0.0,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  String _resolveMetaSubtitle() {
    final LoveMilestoneNode node = widget.node;
    final photo = node.photoEntry?.photo;
    final String city = (photo?.resolvedCity ?? '').trim();
    final String loc = (photo?.location ?? '').trim();
    final String rawSub = node.subtitle.trim();
    final String place = city.isNotEmpty
        ? city
        : (loc.isNotEmpty ? loc : rawSub);
    if (place.isEmpty) {
      return node.dateLabel;
    }
    return '${node.dateLabel} · $place';
  }

  @override
  Widget build(BuildContext context) {
    final AdaptivePhotoTheme theme = widget.theme;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    // 奇数卡（01, 03…）：上纸下齿孔照；偶数卡（02, 04…）：上齿孔照下纸面。
    final bool isTopPhoto = widget.displayIndex.isEven;
    final bool compactCard = widget.height <= 228.0 || widget.width <= 178.0;
    final bool tightVertical = widget.height <= 224.0;
    final String indexText = widget.displayIndex.toString().padLeft(2, '0');
    final String metaSubtitle = _resolveMetaSubtitle();
    final double safeHeight = math.max(0.0, widget.height);
    final double paperRatio = compactCard ? 0.49 : 0.47;
    final double desiredPaperHeight = (safeHeight * paperRatio).roundToDouble();
    final double minPhotoFloor = math.min(48.0, safeHeight * 0.52);
    final double paperHeight = desiredPaperHeight.clamp(
      0.0,
      math.max(0.0, safeHeight - minPhotoFloor),
    );
    final double photoHeight = math.max(0.0, safeHeight - paperHeight);
    final double paperCornerRadius = theme.pack.cardRadius.clamp(10.0, 14.0);
    final entry = widget.node.photoEntry;

    final Widget paperSection = Container(
      height: paperHeight,
      padding: EdgeInsets.fromLTRB(
        compactCard ? 11.0 : 14.0,
        tightVertical ? 8.0 : (compactCard ? 9.5 : 13.0),
        compactCard ? 11.0 : 14.0,
        tightVertical ? 8.0 : (compactCard ? 9.5 : 12.0),
      ),
      decoration: BoxDecoration(
        color: theme.paperFrameBg,
        borderRadius: isTopPhoto
            ? BorderRadius.vertical(bottom: Radius.circular(paperCornerRadius))
            : BorderRadius.vertical(top: Radius.circular(paperCornerRadius)),
        border: Border(
          left: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
          right: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
          top: isTopPhoto
              ? BorderSide.none
              : BorderSide(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
          bottom: isTopPhoto
              ? BorderSide(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                )
              : BorderSide.none,
        ),
      ),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.15,
        child: _buildPaperContent(
          theme: theme,
          isTopPhoto: isTopPhoto,
          compactCard: compactCard,
          tightVertical: tightVertical,
          indexText: indexText,
          metaSubtitle: metaSubtitle,
        ),
      ),
    );

    final Widget photoSection = SizedBox(
      height: photoHeight,
      width: widget.width,
      child: ClipPath(
        clipper: _StampPerforationClipper(
          isTopPhoto: isTopPhoto,
          notchRadius: _notchRadius,
        ),
        child: ColoredBox(
          color: theme.surfaceSecondary,
          child: entry == null
              ? Center(
                  child: Icon(
                    Icons.photo_outlined,
                    size: 24,
                    color: theme.textSecondary,
                  ),
                )
              : Image(
                  image: PhotoImageProviders.stillForTier(
                    entry.photo.assetPath,
                    tier: PhotoDecodeTier.editorialCard,
                    logicalScreenWidth: widget.width,
                    devicePixelRatio: widget.dpr,
                    isAnimated: entry.photo.isAnimatedImage,
                    sha256: entry.photo.sha256,
                  ),
                  width: widget.width,
                  height: photoHeight,
                  fit: BoxFit.cover,
                  alignment: entry.photo.smartAlignment,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => ColoredBox(
                    color: theme.surfaceSecondary,
                    child: Center(
                      child: Icon(
                        Icons.photo_outlined,
                        size: 22,
                        color: theme.textSecondary,
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );

    // 静态邮票本体（柔和单层投影 + 纸面 + 齿孔照）单独缓存在内层 RepaintBoundary 纹理中，
    // 3D 微倾与斜向高光全程复用该纹理，0 重建、0 重复光栅化。
    final Widget staticStampCard = RepaintBoundary(
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: CustomPaint(
          painter: _StampSilhouetteShadowPainter(
            isTopPhoto: isTopPhoto,
            photoHeight: photoHeight,
            paperCornerRadius: paperCornerRadius,
            notchRadius: _notchRadius,
            shadowColor: theme.pack.opticalShadowInk,
            shadowStrength: theme.shadowStrength,
            isLight: theme.isLight,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: isTopPhoto
                ? <Widget>[photoSection, paperSection]
                : <Widget>[paperSection, photoSection],
          ),
        ),
      ),
    );

    final Widget interactiveCard = reduceMotion
        ? staticStampCard
        : AnimatedBuilder(
            animation: _tiltListenable,
            child: staticStampCard,
            builder: (context, cachedCard) {
              final double t = _pressController.value;
              final bool isTilting = t > 0.001;
              final Offset ptr = _pointerNotifier.value;
              Matrix4 transform = Matrix4.identity();
              double peakAlpha = 0.0;
              if (isTilting) {
                final double tiltX = -ptr.dy * _maxTiltRadians * t;
                final double tiltY = ptr.dx * _maxTiltRadians * t;
                final double scale = 1.0 - 0.015 * t;
                transform = Matrix4.identity()
                  ..setEntry(3, 2, 0.0014)
                  ..rotateX(tiltX)
                  ..rotateY(tiltY)
                  ..multiply(Matrix4.diagonal3Values(scale, scale, 1.0));
                peakAlpha = (theme.isLight ? 0.16 : 0.09) * t;
              }

              // 保持 Transform -> SizedBox -> Stack 恒定树骨架，杜绝按压起落时
              // RepaintBoundary 与 Image 状态销毁重建 GPU 纹理。
              return Transform(
                alignment: Alignment.center,
                transform: transform,
                child: SizedBox(
                  width: widget.width,
                  height: widget.height,
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      cachedCard!,
                      if (isTilting)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: ClipPath(
                              clipper: _StampCardOutlineClipper(
                                isTopPhoto: isTopPhoto,
                                photoHeight: photoHeight,
                                paperCornerRadius: paperCornerRadius,
                                notchRadius: _notchRadius,
                              ),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment(
                                      -1.0 + ptr.dx * 0.45,
                                      -1.0 + ptr.dy * 0.35,
                                    ),
                                    end: Alignment(
                                      1.0 + ptr.dx * 0.45,
                                      1.0 + ptr.dy * 0.35,
                                    ),
                                    colors: <Color>[
                                      const Color(0x00FFFFFF),
                                      Colors.white.withValues(alpha: peakAlpha),
                                      const Color(0x00FFFFFF),
                                    ],
                                    stops: const <double>[0.18, 0.50, 0.82],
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
            },
          );

    return Semantics(
      button: true,
      excludeSemantics: true,
      label: '里程碑邮票 $indexText，${widget.node.title}，$metaSubtitle',
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _handlePointerDown,
        onPointerMove: _handlePointerMove,
        onPointerUp: (event) => _handlePointerEnd(event.pointer),
        onPointerCancel: (event) => _handlePointerEnd(event.pointer),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: interactiveCard,
        ),
      ),
    );
  }

  Widget _buildPaperContent({
    required AdaptivePhotoTheme theme,
    required bool isTopPhoto,
    required bool compactCard,
    required bool tightVertical,
    required String indexText,
    required String metaSubtitle,
  }) {
    final Widget headerMetaRow = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        CustomPaint(
          size: Size(compactCard ? 21.0 : 25.0, compactCard ? 16.0 : 19.0),
          painter: _DoubleFrameGlyphPainter(
            strokeColor: theme.textPrimary.withValues(
              alpha: theme.isLight ? 0.72 : 0.78,
            ),
            fillColor: theme.paperFrameBg,
          ),
        ),
        const Spacer(),
        Text(
          indexText,
          maxLines: 1,
          softWrap: false,
          style: ThemeTypography.numeralStyle(
            color: theme.textSecondary,
            fontSize: compactCard ? 15.5 : 18.5,
            fontWeight: FontWeight.w400,
            letterSpacing: 0.4,
          ),
        ),
      ],
    );

    final Widget titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          widget.node.title,
          maxLines: tightVertical ? 1 : 2,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.sectionHeadingStyle(
            color: theme.textPrimary,
            fontSize: compactCard ? 13.8 : 15.8,
            height: 1.24,
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(height: tightVertical ? 2.5 : (compactCard ? 3.0 : 4.5)),
        Text(
          metaSubtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.editorialCaptionStyle(
            color: theme.textSecondary,
            fontSize: compactCard ? 10.4 : 11.2,
            height: 1.25,
          ),
        ),
      ],
    );

    if (isTopPhoto) {
      // 偶数卡：上半摄影图，下半纸面顶部主标题/副标 + 底部双框图标与等宽编号
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Flexible(
            child: Padding(
              padding: EdgeInsets.only(bottom: tightVertical ? 2 : 4),
              child: titleBlock,
            ),
          ),
          headerMetaRow,
        ],
      );
    }

    // 奇数卡：上半纸面顶部双框图标与等宽编号 + 下方主标题/副标
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: <Widget>[
        headerMetaRow,
        Flexible(
          child: Padding(
            padding: EdgeInsets.only(top: tightVertical ? 2 : 4),
            child: titleBlock,
          ),
        ),
      ],
    );
  }
}

typedef _PhotoPathCacheKey = ({
  double w,
  double h,
  bool isTopPhoto,
  double notchRadius,
});

typedef _FullStampPathCacheKey = ({
  double w,
  double h,
  bool isTopPhoto,
  double photoHeight,
  double paperCornerRadius,
  double notchRadius,
});

final Map<_PhotoPathCacheKey, Path> _perforatedPhotoPathCache =
    <_PhotoPathCacheKey, Path>{};
final Map<_FullStampPathCacheKey, Path> _fullStampCardPathCache =
    <_FullStampPathCacheKey, Path>{};
const int _kMaxStampPathCacheEntries = 32;

List<double> _computeStampNotchCenters(
  double start,
  double length,
  double notchRadius,
) {
  final double cornerMargin = notchRadius * 1.45;
  final double idealPitch = notchRadius * 3.1;
  final double usable = length - 2.0 * cornerMargin;
  if (usable < notchRadius * 2.4) return const <double>[];
  final int count = math.max(1, (usable / idealPitch).floor());
  final double pitch = usable / count;
  if (pitch < notchRadius * 2.15) return const <double>[];
  return List<double>.generate(
    count,
    (i) => start + cornerMargin + (i + 0.5) * pitch,
    growable: false,
  );
}

/// 纯 Flutter 几何邮票齿孔路径生成器（按尺寸与朝向缓存，零重复分配）：
/// 给摄影半幅的「左、右及外侧边（奇数卡底边 / 偶数卡顶边）」绘制均匀半圆凹槽，
/// 步距按真实宽/高动态整除取整，确保四个角始终完整不残缺。
Path _getCachedPerforatedPhotoPath(
  Size size, {
  required bool isTopPhoto,
  required double notchRadius,
}) {
  final double qW = (size.width * 2.0).round() / 2.0;
  final double qH = (size.height * 2.0).round() / 2.0;
  final _PhotoPathCacheKey key = (
    w: qW,
    h: qH,
    isTopPhoto: isTopPhoto,
    notchRadius: notchRadius,
  );
  final Path? cached = _perforatedPhotoPathCache[key];
  if (cached != null) return cached;

  final Path path = _buildPerforatedPhotoPath(
    Rect.fromLTWH(0.0, 0.0, qW, qH),
    isTopPhoto: isTopPhoto,
    notchRadius: notchRadius,
  );
  if (_perforatedPhotoPathCache.length >= _kMaxStampPathCacheEntries) {
    _perforatedPhotoPathCache.clear();
  }
  _perforatedPhotoPathCache[key] = path;
  return path;
}

Path _buildPerforatedPhotoPath(
  Rect rect, {
  required bool isTopPhoto,
  required double notchRadius,
}) {
  final Path path = Path();
  final double left = rect.left;
  final double top = rect.top;
  final double right = rect.right;
  final double bottom = rect.bottom;
  final double width = rect.width;
  final double height = rect.height;

  if (width <= notchRadius * 4 || height <= notchRadius * 4) {
    path.addRect(rect);
    return path;
  }

  final double r = notchRadius;
  final List<double> horizontalCenters = _computeStampNotchCenters(
    left,
    width,
    r,
  );
  final List<double> verticalCenters = _computeStampNotchCenters(
    top,
    height,
    r,
  );

  path.moveTo(left, top);

  // 1) 顶边（左 -> 右）：偶数卡带向内半圆凹槽，奇数卡直连衔接纸面
  if (isTopPhoto && horizontalCenters.isNotEmpty) {
    for (final double cx in horizontalCenters) {
      path.lineTo(cx - r, top);
      path.arcToPoint(
        Offset(cx + r, top),
        radius: Radius.circular(r),
        clockwise: false,
      );
    }
  }
  path.lineTo(right, top);

  // 2) 右边（上 -> 下）：始终带向内半圆凹槽
  for (final double cy in verticalCenters) {
    path.lineTo(right, cy - r);
    path.arcToPoint(
      Offset(right, cy + r),
      radius: Radius.circular(r),
      clockwise: false,
    );
  }
  path.lineTo(right, bottom);

  // 3) 底边（右 -> 左）：奇数卡带向内半圆凹槽，偶数卡直连衔接纸面
  if (!isTopPhoto && horizontalCenters.isNotEmpty) {
    for (int i = horizontalCenters.length - 1; i >= 0; i--) {
      final double cx = horizontalCenters[i];
      path.lineTo(cx + r, bottom);
      path.arcToPoint(
        Offset(cx - r, bottom),
        radius: Radius.circular(r),
        clockwise: false,
      );
    }
  }
  path.lineTo(left, bottom);

  // 4) 左边（下 -> 上）：始终带向内半圆凹槽
  for (int i = verticalCenters.length - 1; i >= 0; i--) {
    final double cy = verticalCenters[i];
    path.lineTo(left, cy + r);
    path.arcToPoint(
      Offset(left, cy - r),
      radius: Radius.circular(r),
      clockwise: false,
    );
  }

  path.close();
  return path;
}

/// 单路径一笔画构造整张邮票卡片（纸面圆角半幅 + 齿孔照片半幅）轮廓，按尺寸与方向缓存；
/// 彻底消除 `Path.combine(PathOperation.union)` 布尔求并开销。
Path _getCachedFullStampCardPath(
  Size size, {
  required bool isTopPhoto,
  required double photoHeight,
  required double paperCornerRadius,
  required double notchRadius,
}) {
  final double qW = (size.width * 2.0).round() / 2.0;
  final double qH = (size.height * 2.0).round() / 2.0;
  final double qPhotoH = (photoHeight.clamp(0.0, qH) * 2.0).round() / 2.0;
  final double qCorner = (paperCornerRadius * 2.0).round() / 2.0;
  final _FullStampPathCacheKey key = (
    w: qW,
    h: qH,
    isTopPhoto: isTopPhoto,
    photoHeight: qPhotoH,
    paperCornerRadius: qCorner,
    notchRadius: notchRadius,
  );
  final Path? cached = _fullStampCardPathCache[key];
  if (cached != null) return cached;

  final Path path = _buildSingleStrokeStampCardPath(
    Size(qW, qH),
    isTopPhoto: isTopPhoto,
    photoHeight: qPhotoH,
    paperCornerRadius: qCorner,
    notchRadius: notchRadius,
  );
  if (_fullStampCardPathCache.length >= _kMaxStampPathCacheEntries) {
    _fullStampCardPathCache.clear();
  }
  _fullStampCardPathCache[key] = path;
  return path;
}

Path _buildSingleStrokeStampCardPath(
  Size size, {
  required bool isTopPhoto,
  required double photoHeight,
  required double paperCornerRadius,
  required double notchRadius,
}) {
  final double w = size.width;
  final double h = size.height;
  final double pH = photoHeight.clamp(0.0, h);
  final double paperH = math.max(0.0, h - pH);
  final double r = notchRadius;
  final double cr = paperCornerRadius.clamp(
    0.0,
    math.min(w * 0.5, math.max(0.0, paperH)),
  );

  if (w <= r * 4 || pH <= r * 4 || h <= 0.0) {
    final Radius rad = Radius.circular(cr);
    return Path()
      ..addRRect(
        isTopPhoto
            ? RRect.fromRectAndCorners(
                Rect.fromLTWH(0.0, 0.0, w, h),
                bottomLeft: rad,
                bottomRight: rad,
              )
            : RRect.fromRectAndCorners(
                Rect.fromLTWH(0.0, 0.0, w, h),
                topLeft: rad,
                topRight: rad,
              ),
      );
  }

  final List<double> horizontalCenters = _computeStampNotchCenters(0.0, w, r);
  final double photoTop = isTopPhoto ? 0.0 : paperH;
  final List<double> verticalCenters = _computeStampNotchCenters(
    photoTop,
    pH,
    r,
  );

  final Path path = Path();
  if (isTopPhoto) {
    // 偶数卡：上半 [0, pH] 齿孔照片，下半 [pH, h] 圆角纸面
    path.moveTo(0.0, 0.0);
    for (final double cx in horizontalCenters) {
      path.lineTo(cx - r, 0.0);
      path.arcToPoint(
        Offset(cx + r, 0.0),
        radius: Radius.circular(r),
        clockwise: false,
      );
    }
    path.lineTo(w, 0.0);

    for (final double cy in verticalCenters) {
      path.lineTo(w, cy - r);
      path.arcToPoint(
        Offset(w, cy + r),
        radius: Radius.circular(r),
        clockwise: false,
      );
    }
    path.lineTo(w, h - cr);
    if (cr > 0.0) {
      path.arcToPoint(
        Offset(w - cr, h),
        radius: Radius.circular(cr),
        clockwise: true,
      );
    }
    path.lineTo(cr, h);
    if (cr > 0.0) {
      path.arcToPoint(
        Offset(0.0, h - cr),
        radius: Radius.circular(cr),
        clockwise: true,
      );
    }
    path.lineTo(0.0, pH);
    for (int i = verticalCenters.length - 1; i >= 0; i--) {
      final double cy = verticalCenters[i];
      path.lineTo(0.0, cy + r);
      path.arcToPoint(
        Offset(0.0, cy - r),
        radius: Radius.circular(r),
        clockwise: false,
      );
    }
    path.close();
    return path;
  }

  // 奇数卡：上半 [0, paperH] 圆角纸面，下半 [paperH, h] 齿孔照片
  path.moveTo(0.0, cr);
  if (cr > 0.0) {
    path.arcToPoint(
      Offset(cr, 0.0),
      radius: Radius.circular(cr),
      clockwise: true,
    );
  }
  path.lineTo(w - cr, 0.0);
  if (cr > 0.0) {
    path.arcToPoint(
      Offset(w, cr),
      radius: Radius.circular(cr),
      clockwise: true,
    );
  }
  path.lineTo(w, paperH);

  for (final double cy in verticalCenters) {
    path.lineTo(w, cy - r);
    path.arcToPoint(
      Offset(w, cy + r),
      radius: Radius.circular(r),
      clockwise: false,
    );
  }
  path.lineTo(w, h);

  for (int i = horizontalCenters.length - 1; i >= 0; i--) {
    final double cx = horizontalCenters[i];
    path.lineTo(cx + r, h);
    path.arcToPoint(
      Offset(cx - r, h),
      radius: Radius.circular(r),
      clockwise: false,
    );
  }
  path.lineTo(0.0, h);

  for (int i = verticalCenters.length - 1; i >= 0; i--) {
    final double cy = verticalCenters[i];
    path.lineTo(0.0, cy + r);
    path.arcToPoint(
      Offset(0.0, cy - r),
      radius: Radius.circular(r),
      clockwise: false,
    );
  }
  path.close();
  return path;
}

class _StampPerforationClipper extends CustomClipper<Path> {
  const _StampPerforationClipper({
    required this.isTopPhoto,
    this.notchRadius = 3.6,
  });

  final bool isTopPhoto;
  final double notchRadius;

  @override
  Path getClip(Size size) {
    return _getCachedPerforatedPhotoPath(
      size,
      isTopPhoto: isTopPhoto,
      notchRadius: notchRadius,
    );
  }

  @override
  bool shouldReclip(covariant _StampPerforationClipper oldClipper) {
    return oldClipper.isTopPhoto != isTopPhoto ||
        oldClipper.notchRadius != notchRadius;
  }
}

class _StampCardOutlineClipper extends CustomClipper<Path> {
  const _StampCardOutlineClipper({
    required this.isTopPhoto,
    required this.photoHeight,
    required this.paperCornerRadius,
    required this.notchRadius,
  });

  final bool isTopPhoto;
  final double photoHeight;
  final double paperCornerRadius;
  final double notchRadius;

  @override
  Path getClip(Size size) {
    return _getCachedFullStampCardPath(
      size,
      isTopPhoto: isTopPhoto,
      photoHeight: photoHeight,
      paperCornerRadius: paperCornerRadius,
      notchRadius: notchRadius,
    );
  }

  @override
  bool shouldReclip(covariant _StampCardOutlineClipper oldClipper) {
    return oldClipper.isTopPhoto != isTopPhoto ||
        oldClipper.photoHeight != photoHeight ||
        oldClipper.paperCornerRadius != paperCornerRadius ||
        oldClipper.notchRadius != notchRadius;
  }
}

class _StampSilhouetteShadowPainter extends CustomPainter {
  const _StampSilhouetteShadowPainter({
    required this.isTopPhoto,
    required this.photoHeight,
    required this.paperCornerRadius,
    required this.notchRadius,
    required this.shadowColor,
    required this.shadowStrength,
    required this.isLight,
  });

  final bool isTopPhoto;
  final double photoHeight;
  final double paperCornerRadius;
  final double notchRadius;
  final Color shadowColor;
  final double shadowStrength;
  final bool isLight;

  @override
  void paint(Canvas canvas, Size size) {
    if (shadowStrength <= 0.01) return;
    final Path silhouette = _getCachedFullStampCardPath(
      size,
      isTopPhoto: isTopPhoto,
      photoHeight: photoHeight,
      paperCornerRadius: paperCornerRadius,
      notchRadius: notchRadius,
    );
    final double strength = shadowStrength.clamp(0.0, 1.5);
    final double shadowAlpha = ((isLight ? 0.16 : 0.40) * strength).clamp(
      0.0,
      0.62,
    );
    final double elevation = (isLight ? 4.8 : 7.0) * strength.clamp(0.55, 1.2);

    canvas.save();
    canvas.translate(0.0, 2.0);
    canvas.drawShadow(
      silhouette,
      shadowColor.withValues(alpha: shadowAlpha),
      elevation,
      false,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StampSilhouetteShadowPainter oldDelegate) {
    return oldDelegate.isTopPhoto != isTopPhoto ||
        oldDelegate.photoHeight != photoHeight ||
        oldDelegate.paperCornerRadius != paperCornerRadius ||
        oldDelegate.notchRadius != notchRadius ||
        oldDelegate.shadowColor != shadowColor ||
        oldDelegate.shadowStrength != shadowStrength ||
        oldDelegate.isLight != isLight;
  }
}

/// 极简双相框线稿矢量图标（还原纪念邮票左角档案徽标）。
class _DoubleFrameGlyphPainter extends CustomPainter {
  const _DoubleFrameGlyphPainter({
    required this.strokeColor,
    required this.fillColor,
  });

  final Color strokeColor;
  final Color fillColor;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint stroke = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeJoin = StrokeJoin.round;
    final Paint innerStroke = Paint()
      ..color = strokeColor.withValues(alpha: strokeColor.a * 0.65)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85;
    final Paint fill = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill;

    final double frameW = size.width * 0.48;
    final double frameH = size.height * 0.72;

    void drawMiniFrame(Offset center, double angleRad) {
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(angleRad);
      final Rect outer = Rect.fromCenter(
        center: Offset.zero,
        width: frameW,
        height: frameH,
      );
      final Rect inner = Rect.fromLTRB(
        outer.left + 2.0,
        outer.top + 2.0,
        outer.right - 2.0,
        outer.bottom - 3.2,
      );
      canvas.drawRect(outer, fill);
      canvas.drawRect(outer, stroke);
      if (inner.width > 2.0 && inner.height > 2.0) {
        canvas.drawRect(inner, innerStroke);
      }
      canvas.restore();
    }

    drawMiniFrame(Offset(size.width * 0.30, size.height * 0.44), -0.14);
    drawMiniFrame(Offset(size.width * 0.68, size.height * 0.56), 0.14);
  }

  @override
  bool shouldRepaint(covariant _DoubleFrameGlyphPainter oldDelegate) {
    return oldDelegate.strokeColor != strokeColor ||
        oldDelegate.fillColor != fillColor;
  }
}
