import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'spring_pressable.dart';

/// 曲线小船章节轨的单条目录项数据（不耦合页面私有模型，便于复用）。
@immutable
class SailingChapterItem {
  const SailingChapterItem({
    required this.id,
    required this.tag,
    required this.title,
    this.trailingText,
    this.semanticLabel,
    this.itemKey,
  });

  /// 章节唯一标识。
  final String id;

  /// 等宽章节编号标签（如 `DAY 01`）。
  final String tag;

  /// 章节主标题或副标签（如地名或短日期）。
  final String title;

  /// 右侧等宽尾部数值（如当日照片数）。
  final String? trailingText;

  /// 自定义无障碍播报文案；为空时自动由 [tag]、[title]、[trailingText] 拼装。
  final String? semanticLabel;

  /// 可选行级稳定 [Key]（例如 `Key('album_rail_chapter_2025-05-01')`）。
  final Key? itemKey;
}

/// 曲线小船轨道的确定性几何标尺（确保绘制轨道、凹湾、小帆船与每一行目录严格逐像素对齐）。
@immutable
class SailingTrackGeometry {
  const SailingTrackGeometry({
    required this.itemCount,
    required this.cardHeight,
    required this.rowGap,
    this.trackWidth = defaultTrackWidth,
    this.trackGap = defaultTrackGap,
    this.topCapSpace = defaultTopCapSpace,
    this.bottomCapSpace = defaultBottomCapSpace,
  });

  static const double defaultTrackWidth = 36.0;
  static const double defaultTrackGap = 4.0;
  static const double defaultTopCapSpace = 14.0;
  static const double defaultBottomCapSpace = 14.0;
  static const double defaultRowGap = 6.0;
  static const double railBaseX = 18.0;
  static const double capRadius = 2.6;
  static const double capInset = 4.0;
  static const double bayHalfHeight = 25.0;
  static const double bayDepth = 11.5;

  final int itemCount;
  final double cardHeight;
  final double rowGap;
  final double trackWidth;
  final double trackGap;
  final double topCapSpace;
  final double bottomCapSpace;

  double get rowExtent => cardHeight + rowGap;

  double get contentStartX => trackWidth + trackGap;

  double get totalHeight {
    if (itemCount <= 0) return 0.0;
    return topCapSpace +
        itemCount * cardHeight +
        math.max(0, itemCount - 1) * rowGap +
        bottomCapSpace;
  }

  double get topCapY => capInset;

  double get bottomCapY => math.max(capInset, totalHeight - capInset);

  double get lineStartY => topCapY + capRadius + 1.0;

  double get lineEndY => math.max(lineStartY, bottomCapY - capRadius - 1.0);

  /// 计算指定连续索引 [indexPosition] 对应章节卡片的垂直中心 Y 坐标（相对轨道内容顶部）。
  double centerYForIndex(double indexPosition) {
    if (itemCount <= 0) return 0.0;
    final double clamped = indexPosition.clamp(0.0, (itemCount - 1).toDouble());
    return topCapSpace + clamped * rowExtent + cardHeight * 0.5;
  }

  /// 计算轨道在纵坐标 [y] 处的水平中心 X（在 [boatCenterY] 附近柔和向左微弯绕开）。
  double railXAt(double y, double boatCenterY) {
    final double dy = (y - boatCenterY).abs();
    if (dy >= bayHalfHeight) {
      return railBaseX;
    }
    final double localBell = 0.5 * (1.0 + math.cos(math.pi * dy / bayHalfHeight));
    final double topEnv = _smoothStep((y - lineStartY) / 10.0);
    final double bottomEnv = _smoothStep((lineEndY - y) / 10.0);
    return railBaseX - bayDepth * localBell * topEnv * bottomEnv;
  }

  /// 依据当前文本缩放比例计算安全行高，保证单行排印在 `1.0x ~ 2.0x` 大字号下均零溢出。
  static SailingTrackGeometry resolveForContext(
    BuildContext context, {
    required int itemCount,
    double trackWidth = defaultTrackWidth,
    double trackGap = defaultTrackGap,
  }) {
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final double scaledLineHeight = scaler.scale(12.0) * 1.42;
    final double cardHeight = math.max(36.0, scaledLineHeight + 18.0).ceilToDouble();
    return SailingTrackGeometry(
      itemCount: itemCount,
      cardHeight: cardHeight,
      rowGap: defaultRowGap,
      trackWidth: trackWidth,
      trackGap: trackGap,
    );
  }

  static double _smoothStep(double x) {
    final double t = x.clamp(0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SailingTrackGeometry &&
            other.itemCount == itemCount &&
            other.cardHeight == cardHeight &&
            other.rowGap == rowGap &&
            other.trackWidth == trackWidth &&
            other.trackGap == trackGap &&
            other.topCapSpace == topCapSpace &&
            other.bottomCapSpace == bottomCapSpace;
  }

  @override
  int get hashCode => Object.hash(
    itemCount,
    cardHeight,
    rowGap,
    trackWidth,
    trackGap,
    topCapSpace,
    bottomCapSpace,
  );
}

/// 曲线小船游标的动画状态快照（公开给测试校验滑行进度、无过冲及 reduceMotion 行为）。
@immutable
class SailingBoatSnapshot {
  const SailingBoatSnapshot({
    required this.indexPosition,
    required this.boatCenterY,
    required this.tiltRadians,
    required this.opacity,
  });

  final double indexPosition;
  final double boatCenterY;
  final double tiltRadians;
  final double opacity;
}

/// V11.6 曲线小船滚动章节轨（独立 Box 组件形态）：
/// - 左侧为 `1px` 极细暖灰虚线轨道（首尾带微型小圆环）；
/// - 活跃章节处虚线柔和向左微弯绕开，一枚极简细线矢量小帆船随 [activeIndexNotifier]
///   经临界阻尼弹簧顺流滑行至对应行（`reduceMotion` 下平稳淡移直达无过冲）；
/// - 在有界高度容器内自动启用原生 [CustomScrollView] + [SliverSailingChapterTrack] 懒加载滚动，
///   在无界高度容器内无缝切换为同几何非滚动布局，全程采用原生布局不收缩包裹。
class SailingChapterTrack extends StatefulWidget {
  const SailingChapterTrack({
    super.key,
    required this.items,
    required this.activeIndexNotifier,
    required this.theme,
    required this.onSelectIndex,
    this.padding = EdgeInsets.zero,
    this.scrollController,
    this.physics,
  });

  final List<SailingChapterItem> items;
  final ValueListenable<int> activeIndexNotifier;
  final AdaptivePhotoTheme theme;
  final ValueChanged<int> onSelectIndex;
  final EdgeInsetsGeometry padding;
  final ScrollController? scrollController;
  final ScrollPhysics? physics;

  @override
  State<SailingChapterTrack> createState() => SailingChapterTrackState();
}

class SailingChapterTrackState extends State<SailingChapterTrack>
    with TickerProviderStateMixin {
  late final _SailingTrackMotionDriver _driver;

  /// 供单元测试核验当前小船索引位置与无过冲/降级状态（仅在非滚动静态态下有直接句柄）。
  SailingBoatSnapshot debugSnapshot(BuildContext context) {
    final SailingTrackGeometry geometry =
        SailingTrackGeometry.resolveForContext(
          context,
          itemCount: widget.items.length,
        );
    return _driver.snapshot(geometry);
  }

  @override
  void initState() {
    super.initState();
    _driver = _SailingTrackMotionDriver(
      vsync: this,
      initialIndex: widget.activeIndexNotifier.value,
      itemCount: widget.items.length,
    );
    widget.activeIndexNotifier.addListener(_onActiveIndexChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduceMotionOf(context)) {
      _driver.snapToIndex(widget.activeIndexNotifier.value);
    }
  }

  @override
  void didUpdateWidget(covariant SailingChapterTrack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeIndexNotifier != widget.activeIndexNotifier) {
      oldWidget.activeIndexNotifier.removeListener(_onActiveIndexChanged);
      widget.activeIndexNotifier.addListener(_onActiveIndexChanged);
    }
    _driver.syncItemCount(
      widget.items.length,
      activeIndex: widget.activeIndexNotifier.value,
      reduceMotion: AppMotion.reduceMotionOf(context),
    );
  }

  void _onActiveIndexChanged() {
    if (!mounted) return;
    _driver.animateToIndex(
      widget.activeIndexNotifier.value,
      reduceMotion: AppMotion.reduceMotionOf(context),
    );
  }

  @override
  void dispose() {
    widget.activeIndexNotifier.removeListener(_onActiveIndexChanged);
    _driver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) {
      return const SizedBox.shrink();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.hasBoundedHeight) {
          return CustomScrollView(
            controller: widget.scrollController,
            physics: widget.physics ?? const BouncingScrollPhysics(),
            slivers: <Widget>[
              SliverSailingChapterTrack._withExternalDriver(
                _driver,
                items: widget.items,
                activeIndexNotifier: widget.activeIndexNotifier,
                theme: widget.theme,
                onSelectIndex: widget.onSelectIndex,
                padding: widget.padding,
              ),
            ],
          );
        }

        final SailingTrackGeometry geometry =
            SailingTrackGeometry.resolveForContext(
              context,
              itemCount: widget.items.length,
            );
        final _SailingTrackPalette palette = _SailingTrackPalette.fromTheme(
          widget.theme,
        );
        final bool reduceMotion = AppMotion.reduceMotionOf(context);

        return Padding(
          padding: widget.padding,
          child: SizedBox(
            height: geometry.totalHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: geometry.trackWidth,
                  child: IgnorePointer(
                    child: CustomPaint(
                      key: const Key('sailing_chapter_track_canvas'),
                      painter: _SailingTrackBoxPainter(
                        geometry: geometry,
                        driver: _driver,
                        palette: palette,
                        reduceMotion: reduceMotion,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(
                    left: geometry.contentStartX,
                    top: geometry.topCapSpace,
                    bottom: geometry.bottomCapSpace,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: List<Widget>.generate(widget.items.length, (
                      index,
                    ) {
                      final bool isLast = index == widget.items.length - 1;
                      return Padding(
                        padding: EdgeInsets.only(
                          bottom: isLast ? 0.0 : geometry.rowGap,
                        ),
                        child: SizedBox(
                          height: geometry.cardHeight,
                          child: ValueListenableBuilder<int>(
                            valueListenable: widget.activeIndexNotifier,
                            builder: (context, activeIdx, _) {
                              final int clampedActive = activeIdx.clamp(
                                0,
                                widget.items.length - 1,
                              );
                              return _SailingChapterRow(
                                item: widget.items[index],
                                active: clampedActive == index,
                                theme: widget.theme,
                                onTap: () => widget.onSelectIndex(index),
                              );
                            },
                          ),
                        ),
                      );
                    }),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// V11.6 曲线小船滚动章节轨（原生 Sliver 形态，专供 `CustomScrollView` 懒加载嵌入）：
/// - 轨道与小船在 `RenderProxySliver.paint` 中按 `constraints.scrollOffset` 同帧绘制，
///   与 `SliverFixedExtentList` 逐像素锁定，滚动零漂移、原生懒加载、离屏自动零绘制。
class SliverSailingChapterTrack extends StatefulWidget {
  const SliverSailingChapterTrack({
    super.key,
    required this.items,
    required this.activeIndexNotifier,
    required this.theme,
    required this.onSelectIndex,
    this.padding = EdgeInsets.zero,
  }) : _externalDriver = null;

  const SliverSailingChapterTrack._withExternalDriver(
    this._externalDriver, {
    required this.items,
    required this.activeIndexNotifier,
    required this.theme,
    required this.onSelectIndex,
    required this.padding,
  });

  final List<SailingChapterItem> items;
  final ValueListenable<int> activeIndexNotifier;
  final AdaptivePhotoTheme theme;
  final ValueChanged<int> onSelectIndex;
  final EdgeInsetsGeometry padding;
  final _SailingTrackMotionDriver? _externalDriver;

  @override
  State<SliverSailingChapterTrack> createState() =>
      SliverSailingChapterTrackState();
}

class SliverSailingChapterTrackState extends State<SliverSailingChapterTrack>
    with TickerProviderStateMixin {
  _SailingTrackMotionDriver? _ownedDriver;

  _SailingTrackMotionDriver get _driver =>
      widget._externalDriver ?? _ownedDriver!;

  bool get _ownsDriver => widget._externalDriver == null;

  /// 供测试读取实时弹簧动画快照（索引位置、小船中心 Y、倾角与淡入透明度）。
  SailingBoatSnapshot debugSnapshot(BuildContext context) {
    final SailingTrackGeometry geometry =
        SailingTrackGeometry.resolveForContext(
          context,
          itemCount: widget.items.length,
        );
    return _driver.snapshot(geometry);
  }

  @override
  void initState() {
    super.initState();
    if (_ownsDriver) {
      _ownedDriver = _SailingTrackMotionDriver(
        vsync: this,
        initialIndex: widget.activeIndexNotifier.value,
        itemCount: widget.items.length,
      );
      widget.activeIndexNotifier.addListener(_onActiveIndexChanged);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ownsDriver && AppMotion.reduceMotionOf(context)) {
      _driver.snapToIndex(widget.activeIndexNotifier.value);
    }
  }

  @override
  void didUpdateWidget(covariant SliverSailingChapterTrack oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool hadOwned = oldWidget._externalDriver == null;
    if (hadOwned && !_ownsDriver) {
      oldWidget.activeIndexNotifier.removeListener(_onActiveIndexChanged);
      _ownedDriver?.dispose();
      _ownedDriver = null;
      return;
    }
    if (!hadOwned && _ownsDriver) {
      _ownedDriver = _SailingTrackMotionDriver(
        vsync: this,
        initialIndex: widget.activeIndexNotifier.value,
        itemCount: widget.items.length,
      );
      widget.activeIndexNotifier.addListener(_onActiveIndexChanged);
      return;
    }
    if (_ownsDriver) {
      if (oldWidget.activeIndexNotifier != widget.activeIndexNotifier) {
        oldWidget.activeIndexNotifier.removeListener(_onActiveIndexChanged);
        widget.activeIndexNotifier.addListener(_onActiveIndexChanged);
      }
      _driver.syncItemCount(
        widget.items.length,
        activeIndex: widget.activeIndexNotifier.value,
        reduceMotion: AppMotion.reduceMotionOf(context),
      );
    }
  }

  void _onActiveIndexChanged() {
    if (!mounted || !_ownsDriver) return;
    _driver.animateToIndex(
      widget.activeIndexNotifier.value,
      reduceMotion: AppMotion.reduceMotionOf(context),
    );
  }

  @override
  void dispose() {
    if (_ownsDriver) {
      widget.activeIndexNotifier.removeListener(_onActiveIndexChanged);
      _ownedDriver?.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    final SailingTrackGeometry geometry =
        SailingTrackGeometry.resolveForContext(
          context,
          itemCount: widget.items.length,
        );
    final _SailingTrackPalette palette = _SailingTrackPalette.fromTheme(
      widget.theme,
    );
    final bool reduceMotion = AppMotion.reduceMotionOf(context);

    final Widget trackSliver = _SailingTrackOverlaySliver(
      key: const Key('sailing_chapter_track_sliver_canvas'),
      geometry: geometry,
      driver: _driver,
      palette: palette,
      reduceMotion: reduceMotion,
      child: SliverPadding(
        padding: EdgeInsets.only(
          left: geometry.contentStartX,
          top: geometry.topCapSpace,
          bottom: math.max(0.0, geometry.bottomCapSpace - geometry.rowGap),
        ),
        sliver: SliverFixedExtentList(
          itemExtent: geometry.rowExtent,
          delegate: SliverChildBuilderDelegate((context, index) {
            final SailingChapterItem item = widget.items[index];
            return Padding(
              padding: EdgeInsets.only(bottom: geometry.rowGap),
              child: ValueListenableBuilder<int>(
                valueListenable: widget.activeIndexNotifier,
                builder: (context, activeIdx, _) {
                  final int clampedActive = activeIdx.clamp(
                    0,
                    widget.items.length - 1,
                  );
                  return _SailingChapterRow(
                    item: item,
                    active: clampedActive == index,
                    theme: widget.theme,
                    onTap: () => widget.onSelectIndex(index),
                  );
                },
              ),
            );
          }, childCount: widget.items.length),
        ),
      ),
    );

    if (widget.padding == EdgeInsets.zero) {
      return trackSliver;
    }
    return SliverPadding(padding: widget.padding, sliver: trackSliver);
  }
}

/// 临界阻尼弹簧与无障碍淡移驱动器。
///
/// 弹簧参数采用严格临界阻尼（$\zeta = d / (2\sqrt{m k}) \approx 1.000$），
/// 保证小帆船顺流滑行时自然加速收束且零过冲回摆；`reduceMotion` 下瞬达目标行并轻柔淡入。
class _SailingTrackMotionDriver {
  _SailingTrackMotionDriver({
    required TickerProvider vsync,
    required int initialIndex,
    required int itemCount,
  }) : _itemCount = itemCount,
       _indexController = AnimationController.unbounded(
         vsync: vsync,
         value: _clampIndex(initialIndex, itemCount).toDouble(),
       ),
       _fadeController = AnimationController(
         vsync: vsync,
         duration: AppMotion.reducedMotionFade,
         value: 1.0,
       ) {
    _repaintListenable = Listenable.merge(<Listenable>[
      _indexController,
      _fadeController,
    ]);
  }

  /// 临界阻尼弹簧：$m=1.0, k=260.0, d=32.25 \Rightarrow \zeta \approx 1.000$（零过冲）。
  static const SpringDescription _sailingSpring = SpringDescription(
    mass: 1.0,
    stiffness: 260.0,
    damping: 32.25,
  );

  int _itemCount;
  final AnimationController _indexController;
  final AnimationController _fadeController;
  late final Listenable _repaintListenable;

  Listenable get repaintListenable => _repaintListenable;

  double get indexValue {
    if (_itemCount <= 0) return 0.0;
    return _indexController.value.clamp(0.0, (_itemCount - 1).toDouble());
  }

  double get velocity => _indexController.velocity;

  double get boatOpacity {
    final double t = Curves.easeOut.transform(
      _fadeController.value.clamp(0.0, 1.0),
    );
    return 0.35 + 0.65 * t;
  }

  SailingBoatSnapshot snapshot(SailingTrackGeometry geometry) {
    final double pos = indexValue;
    final double tilt = _indexController.isAnimating
        ? (velocity * 0.030).clamp(-0.14, 0.14)
        : 0.0;
    return SailingBoatSnapshot(
      indexPosition: pos,
      boatCenterY: geometry.centerYForIndex(pos),
      tiltRadians: tilt,
      opacity: boatOpacity,
    );
  }

  void syncItemCount(
    int nextCount, {
    required int activeIndex,
    required bool reduceMotion,
  }) {
    final int prevCount = _itemCount;
    _itemCount = nextCount;
    if (nextCount <= 0) {
      _indexController.stop();
      _indexController.value = 0.0;
      _fadeController.value = 1.0;
      return;
    }
    final double clampedTarget = _clampIndex(activeIndex, nextCount).toDouble();
    final double maxIdx = (nextCount - 1).toDouble();
    if (prevCount <= 0 || _indexController.value > maxIdx) {
      _indexController.stop();
      _indexController.value = clampedTarget;
      _fadeController.value = 1.0;
      return;
    }
    if ((_indexController.value - clampedTarget).abs() > 0.001 &&
        !_indexController.isAnimating) {
      animateToIndex(activeIndex, reduceMotion: reduceMotion);
    }
  }

  void snapToIndex(int rawIndex) {
    if (_itemCount <= 0) return;
    final double target = _clampIndex(rawIndex, _itemCount).toDouble();
    if (_indexController.isAnimating ||
        (_indexController.value - target).abs() > 0.0005) {
      _indexController.stop();
      _indexController.value = target;
    }
  }

  void animateToIndex(int rawIndex, {required bool reduceMotion}) {
    if (_itemCount <= 0) return;
    final double target = _clampIndex(rawIndex, _itemCount).toDouble();
    if ((_indexController.value - target).abs() < 0.0005 &&
        !_indexController.isAnimating) {
      return;
    }

    if (reduceMotion) {
      _indexController.stop();
      _indexController.value = target;
      _fadeController.forward(from: 0.0);
      return;
    }

    _fadeController.value = 1.0;
    final double currentVelocity = _indexController.velocity.clamp(-24.0, 24.0);
    final SpringSimulation simulation = SpringSimulation(
      _sailingSpring,
      _indexController.value,
      target,
      currentVelocity,
    );
    _indexController.animateWith(simulation);
  }

  static int _clampIndex(int index, int count) {
    if (count <= 0) return 0;
    return index.clamp(0, count - 1);
  }

  void dispose() {
    _indexController.dispose();
    _fadeController.dispose();
  }
}

/// 适配 6 套 `GalleryThemePack` 深浅主题的小船与虚线轨调色板。
@immutable
class _SailingTrackPalette {
  const _SailingTrackPalette({
    required this.railLineColor,
    required this.railBayColor,
    required this.capStrokeColor,
    required this.capFillColor,
    required this.boatStrokeColor,
    required this.boatFillColor,
    required this.wakeLineColor,
  });

  factory _SailingTrackPalette.fromTheme(AdaptivePhotoTheme theme) {
    final bool isLight = theme.isLight;
    final Color railBase = theme.textSecondary.withValues(
      alpha: isLight ? 0.36 : 0.44,
    );
    final Color railBay = Color.lerp(
      railBase,
      theme.accent.withValues(alpha: isLight ? 0.66 : 0.78),
      0.55,
    )!;
    final Color capStroke = theme.textSecondary.withValues(
      alpha: isLight ? 0.54 : 0.60,
    );
    final Color boatStroke = isLight
        ? Color.lerp(theme.textPrimary, theme.accent, 0.42)!
        : Color.lerp(theme.accent, theme.textPrimary, 0.36)!;
    final Color boatFill = Color.lerp(
      theme.paperFrameBg,
      theme.accent,
      isLight ? 0.09 : 0.16,
    )!.withValues(alpha: isLight ? 0.90 : 0.86);
    final Color wakeLine = boatStroke.withValues(alpha: isLight ? 0.34 : 0.42);

    return _SailingTrackPalette(
      railLineColor: railBase,
      railBayColor: railBay,
      capStrokeColor: capStroke,
      capFillColor: theme.paperFrameBg,
      boatStrokeColor: boatStroke,
      boatFillColor: boatFill,
      wakeLineColor: wakeLine,
    );
  }

  final Color railLineColor;
  final Color railBayColor;
  final Color capStrokeColor;
  final Color capFillColor;
  final Color boatStrokeColor;
  final Color boatFillColor;
  final Color wakeLineColor;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is _SailingTrackPalette &&
            other.railLineColor == railLineColor &&
            other.railBayColor == railBayColor &&
            other.capStrokeColor == capStrokeColor &&
            other.capFillColor == capFillColor &&
            other.boatStrokeColor == boatStrokeColor &&
            other.boatFillColor == boatFillColor &&
            other.wakeLineColor == wakeLineColor;
  }

  @override
  int get hashCode => Object.hash(
    railLineColor,
    railBayColor,
    capStrokeColor,
    capFillColor,
    boatStrokeColor,
    boatFillColor,
    wakeLineColor,
  );
}

/// 曲线虚线轨道、首尾小圆环与矢量细线小帆船的统一纯 `Canvas` 绘制引擎。
class _SailingTrackCanvasRenderer {
  const _SailingTrackCanvasRenderer._();

  static const double _dashLength = 2.7;
  static const double _gapLength = 2.8;
  static const double _dashPeriod = _dashLength + _gapLength;

  static void paint({
    required Canvas canvas,
    required SailingTrackGeometry geometry,
    required _SailingTrackMotionDriver driver,
    required _SailingTrackPalette palette,
    required bool reduceMotion,
    required double visibleTop,
    required double visibleBottom,
  }) {
    if (geometry.itemCount <= 0 || geometry.totalHeight <= 0.0) return;

    final double indexPos = driver.indexValue;
    final double boatY = geometry.centerYForIndex(indexPos);
    final double boatTilt = reduceMotion
        ? 0.0
        : (driver.velocity * 0.030).clamp(-0.14, 0.14);
    final double boatAlpha = reduceMotion ? driver.boatOpacity : 1.0;

    final double yStart = geometry.lineStartY;
    final double yEnd = geometry.lineEndY;
    final double bayTop = (boatY - SailingTrackGeometry.bayHalfHeight).clamp(
      yStart,
      yEnd,
    );
    final double bayBottom = (boatY + SailingTrackGeometry.bayHalfHeight).clamp(
      yStart,
      yEnd,
    );

    final Paint straightPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round
      ..color = palette.railLineColor;

    // 1) 上方直线虚线段（仅绘制可见区，按全局 yStart 锁相杜绝滚动相位抖动）
    if (bayTop > yStart) {
      _paintVerticalDashedSegment(
        canvas: canvas,
        x: SailingTrackGeometry.railBaseX,
        segStart: yStart,
        segEnd: bayTop,
        phaseOrigin: yStart,
        visibleTop: visibleTop,
        visibleBottom: visibleBottom,
        paint: straightPaint,
      );
    }

    // 2) 当前活跃行处的柔和向左微弯凹湾虚线段
    double bayArcLength = 0.0;
    if (bayBottom > bayTop) {
      final Path bayPath = Path();
      const double step = 1.5;
      bayPath.moveTo(geometry.railXAt(bayTop, boatY), bayTop);
      for (double y = bayTop + step; y < bayBottom; y += step) {
        bayPath.lineTo(geometry.railXAt(y, boatY), y);
      }
      bayPath.lineTo(geometry.railXAt(bayBottom, boatY), bayBottom);

      final double initialPhase = (bayTop - yStart) % _dashPeriod;
      final Paint bayPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..strokeCap = StrokeCap.round
        ..color = palette.railBayColor;

      if (bayBottom >= visibleTop - 16.0 && bayTop <= visibleBottom + 16.0) {
        bayArcLength = _paintDashedPath(
          canvas: canvas,
          path: bayPath,
          initialPhase: initialPhase,
          paint: bayPaint,
        );
      } else {
        for (final PathMetric metric in bayPath.computeMetrics()) {
          bayArcLength += metric.length;
        }
      }
    }

    // 3) 下方直线虚线段（承接凹湾末相位，视觉连贯）
    if (yEnd > bayBottom) {
      final double carriedPhase = ((bayTop - yStart) + bayArcLength) % _dashPeriod;
      _paintVerticalDashedSegment(
        canvas: canvas,
        x: SailingTrackGeometry.railBaseX,
        segStart: bayBottom,
        segEnd: yEnd,
        phaseOrigin: bayBottom - carriedPhase,
        visibleTop: visibleTop,
        visibleBottom: visibleBottom,
        paint: straightPaint,
      );
    }

    // 4) 首尾微型空心小圆环
    _paintEndCapRing(
      canvas: canvas,
      center: Offset(SailingTrackGeometry.railBaseX, geometry.topCapY),
      palette: palette,
      visibleTop: visibleTop,
      visibleBottom: visibleBottom,
    );
    _paintEndCapRing(
      canvas: canvas,
      center: Offset(SailingTrackGeometry.railBaseX, geometry.bottomCapY),
      palette: palette,
      visibleTop: visibleTop,
      visibleBottom: visibleBottom,
    );

    // 5) 极简细线矢量小帆船游标（停泊于凹湾内侧，与活跃章节行中心严格对齐）
    if (boatY >= visibleTop - 24.0 && boatY <= visibleBottom + 24.0) {
      _paintSailboat(
        canvas: canvas,
        center: Offset(SailingTrackGeometry.railBaseX + 2.5, boatY),
        tiltRadians: boatTilt,
        opacity: boatAlpha,
        palette: palette,
      );
    }
  }

  static void _paintVerticalDashedSegment({
    required Canvas canvas,
    required double x,
    required double segStart,
    required double segEnd,
    required double phaseOrigin,
    required double visibleTop,
    required double visibleBottom,
    required Paint paint,
  }) {
    final double drawStart = math.max(segStart, visibleTop - _dashPeriod * 2);
    final double drawEnd = math.min(segEnd, visibleBottom + _dashPeriod * 2);
    if (drawEnd <= drawStart) return;

    final int firstPeriod = ((drawStart - phaseOrigin) / _dashPeriod).floor();
    double y = phaseOrigin + firstPeriod * _dashPeriod;
    while (y < drawEnd) {
      final double a = math.max(y, segStart);
      final double b = math.min(y + _dashLength, segEnd);
      if (b > a) {
        canvas.drawLine(Offset(x, a), Offset(x, b), paint);
      }
      y += _dashPeriod;
    }
  }

  static double _paintDashedPath({
    required Canvas canvas,
    required Path path,
    required double initialPhase,
    required Paint paint,
  }) {
    double totalLength = 0.0;
    double phase = initialPhase % _dashPeriod;
    for (final PathMetric metric in path.computeMetrics()) {
      final double len = metric.length;
      totalLength += len;
      double dist = -phase;
      while (dist < len) {
        final double start = math.max(0.0, dist);
        final double end = math.min(len, dist + _dashLength);
        if (end > start) {
          canvas.drawPath(metric.extractPath(start, end), paint);
        }
        dist += _dashPeriod;
      }
      phase = (phase + len) % _dashPeriod;
    }
    return totalLength;
  }

  static void _paintEndCapRing({
    required Canvas canvas,
    required Offset center,
    required _SailingTrackPalette palette,
    required double visibleTop,
    required double visibleBottom,
  }) {
    if (center.dy < visibleTop - 10.0 || center.dy > visibleBottom + 10.0) {
      return;
    }
    final Paint fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = palette.capFillColor;
    final Paint strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = palette.capStrokeColor;
    canvas.drawCircle(center, SailingTrackGeometry.capRadius, fillPaint);
    canvas.drawCircle(center, SailingTrackGeometry.capRadius, strokePaint);
  }

  /// 纯 `CustomPainter` 矢量细线小帆船：新月木舟 + 主副鼓风帆面 + 轻柔水波纹。
  static void _paintSailboat({
    required Canvas canvas,
    required Offset center,
    required double tiltRadians,
    required double opacity,
    required _SailingTrackPalette palette,
  }) {
    final double alpha = opacity.clamp(0.0, 1.0);
    if (alpha <= 0.001) return;

    canvas.save();
    canvas.translate(center.dx, center.dy);
    if (tiltRadians.abs() > 0.0005) {
      canvas.rotate(tiltRadians);
    }

    final Paint fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = palette.boatFillColor.withValues(
        alpha: palette.boatFillColor.a * alpha,
      );

    final Paint strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.05
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = palette.boatStrokeColor.withValues(
        alpha: palette.boatStrokeColor.a * alpha,
      );

    final Paint detailPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.72
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = palette.boatStrokeColor.withValues(
        alpha: palette.boatStrokeColor.a * 0.62 * alpha,
      );

    final Paint wakePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.78
      ..strokeCap = StrokeCap.round
      ..color = palette.wakeLineColor.withValues(
        alpha: palette.wakeLineColor.a * alpha,
      );

    // 右侧主风帆（优雅向右鼓风弧面）
    final Path mainSail = Path()
      ..moveTo(-0.6, -7.8)
      ..quadraticBezierTo(5.2, -4.2, 7.2, 1.2)
      ..quadraticBezierTo(3.1, 0.8, -0.6, 1.6)
      ..close();

    // 左侧后副帆（双帆错落平衡）
    final Path aftSail = Path()
      ..moveTo(-4.6, -5.6)
      ..quadraticBezierTo(-1.8, -3.2, -1.6, 1.5)
      ..quadraticBezierTo(-4.8, 1.0, -7.4, 1.4)
      ..quadraticBezierTo(-6.2, -2.4, -4.6, -5.6)
      ..close();

    // 新月弧形木舟船身（船艏朝向右侧章节）
    final Path hull = Path()
      ..moveTo(-8.8, 2.2)
      ..quadraticBezierTo(0.2, 3.5, 9.2, 1.4)
      ..quadraticBezierTo(7.2, 5.4, 3.8, 5.9)
      ..lineTo(-4.4, 5.9)
      ..quadraticBezierTo(-7.2, 5.4, -8.8, 2.2)
      ..close();

    // 柔和帆影/船身底色，保证深浅主题下线条均清透立体
    canvas.drawPath(aftSail, fillPaint);
    canvas.drawPath(mainSail, fillPaint);
    canvas.drawPath(hull, fillPaint);

    // 桅杆与桅顶微风小旗尖
    canvas.drawLine(const Offset(-0.6, -8.4), const Offset(-0.6, 2.6), strokePaint);
    canvas.drawLine(const Offset(-4.6, -5.8), const Offset(-4.6, 2.3), detailPaint);
    final Path pennant = Path()
      ..moveTo(-0.6, -8.4)
      ..lineTo(2.0, -7.7)
      ..lineTo(-0.6, -6.9);
    canvas.drawPath(pennant, detailPaint);

    // 帆面轮廓与轻描帆筋
    canvas.drawPath(aftSail, strokePaint);
    canvas.drawPath(mainSail, strokePaint);
    final Path sailRib = Path()
      ..moveTo(0.4, -4.0)
      ..quadraticBezierTo(2.8, -2.2, 4.4, 0.2);
    canvas.drawPath(sailRib, detailPaint);

    // 船身轮廓与细舷线
    canvas.drawPath(hull, strokePaint);
    final Path hullPlank = Path()
      ..moveTo(-6.6, 4.0)
      ..quadraticBezierTo(0.2, 4.7, 6.4, 3.6);
    canvas.drawPath(hullPlank, detailPaint);

    // 船底两道微漾水波细纹
    final Path waterWave = Path()
      ..moveTo(-6.8, 7.6)
      ..quadraticBezierTo(-3.4, 6.8, 0.0, 7.6)
      ..quadraticBezierTo(3.4, 8.4, 7.0, 7.4);
    canvas.drawPath(waterWave, wakePaint);

    canvas.drawLine(const Offset(-3.2, 9.0), const Offset(2.6, 9.0), wakePaint);

    canvas.restore();
  }
}

/// Box 形态使用的 `CustomPainter` 包装。
class _SailingTrackBoxPainter extends CustomPainter {
  _SailingTrackBoxPainter({
    required this.geometry,
    required this.driver,
    required this.palette,
    required this.reduceMotion,
  }) : super(repaint: driver.repaintListenable);

  final SailingTrackGeometry geometry;
  final _SailingTrackMotionDriver driver;
  final _SailingTrackPalette palette;
  final bool reduceMotion;

  @override
  void paint(Canvas canvas, Size size) {
    _SailingTrackCanvasRenderer.paint(
      canvas: canvas,
      geometry: geometry,
      driver: driver,
      palette: palette,
      reduceMotion: reduceMotion,
      visibleTop: 0.0,
      visibleBottom: size.height,
    );
  }

  @override
  bool shouldRepaint(covariant _SailingTrackBoxPainter oldDelegate) {
    return oldDelegate.geometry != geometry ||
        oldDelegate.driver != driver ||
        oldDelegate.palette != palette ||
        oldDelegate.reduceMotion != reduceMotion;
  }
}

/// 原生 Sliver 轨道叠加层：同帧读取 `constraints.scrollOffset`，与子 `SliverFixedExtentList` 零漂移对齐。
class _SailingTrackOverlaySliver extends SingleChildRenderObjectWidget {
  const _SailingTrackOverlaySliver({
    super.key,
    required this.geometry,
    required this.driver,
    required this.palette,
    required this.reduceMotion,
    required super.child,
  });

  final SailingTrackGeometry geometry;
  final _SailingTrackMotionDriver driver;
  final _SailingTrackPalette palette;
  final bool reduceMotion;

  @override
  _RenderSailingTrackOverlaySliver createRenderObject(BuildContext context) {
    return _RenderSailingTrackOverlaySliver(
      geometry,
      driver,
      palette,
      reduceMotion,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSailingTrackOverlaySliver renderObject,
  ) {
    renderObject
      ..trackGeometry = geometry
      ..driver = driver
      ..palette = palette
      ..reduceMotion = reduceMotion;
  }
}

class _RenderSailingTrackOverlaySliver extends RenderProxySliver {
  _RenderSailingTrackOverlaySliver(
    this._trackGeometry,
    this._driver,
    this._palette,
    this._reduceMotion,
  );

  SailingTrackGeometry _trackGeometry;
  _SailingTrackMotionDriver _driver;
  _SailingTrackPalette _palette;
  bool _reduceMotion;
  Listenable? _attachedRepaint;

  set trackGeometry(SailingTrackGeometry value) {
    if (_trackGeometry == value) return;
    _trackGeometry = value;
    markNeedsPaint();
  }

  set driver(_SailingTrackMotionDriver value) {
    if (identical(_driver, value)) return;
    _detachRepaint();
    _driver = value;
    if (attached) {
      _attachRepaint();
    }
    markNeedsPaint();
  }

  set palette(_SailingTrackPalette value) {
    if (_palette == value) return;
    _palette = value;
    markNeedsPaint();
  }

  set reduceMotion(bool value) {
    if (_reduceMotion == value) return;
    _reduceMotion = value;
    markNeedsPaint();
  }

  void _attachRepaint() {
    _attachedRepaint = _driver.repaintListenable;
    _attachedRepaint?.addListener(markNeedsPaint);
  }

  void _detachRepaint() {
    _attachedRepaint?.removeListener(markNeedsPaint);
    _attachedRepaint = null;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _attachRepaint();
  }

  @override
  void detach() {
    _detachRepaint();
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final SliverGeometry? currentGeometry = geometry;
    if (currentGeometry == null ||
        !currentGeometry.visible ||
        currentGeometry.paintExtent <= 0.0) {
      return;
    }

    final double scrollOffset = constraints.scrollOffset;
    final double paintExtent = currentGeometry.paintExtent;
    final Canvas canvas = context.canvas;

    canvas.save();
    canvas.clipRect(
      Rect.fromLTWH(
        offset.dx,
        offset.dy,
        constraints.crossAxisExtent,
        paintExtent,
      ),
    );
    canvas.translate(offset.dx, offset.dy - scrollOffset);
    _SailingTrackCanvasRenderer.paint(
      canvas: canvas,
      geometry: _trackGeometry,
      driver: _driver,
      palette: _palette,
      reduceMotion: _reduceMotion,
      visibleTop: scrollOffset,
      visibleBottom: scrollOffset + paintExtent,
    );
    canvas.restore();
  }
}

/// 单个章节目录行（已移除原 5dp 静态灰点，右侧保留等宽标签、标题与张数排印）。
class _SailingChapterRow extends StatelessWidget {
  const _SailingChapterRow({
    required this.item,
    required this.active,
    required this.theme,
    required this.onTap,
  });

  final SailingChapterItem item;
  final bool active;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final String titleText = item.title.trim();
    final String trailingText = item.trailingText?.trim() ?? '';
    final String resolvedSemantics =
        item.semanticLabel ??
        <String>[
          item.tag,
          if (titleText.isNotEmpty) titleText,
          if (trailingText.isNotEmpty) trailingText,
        ].join(' ');

    return Semantics(
      button: true,
      selected: active,
      label: resolvedSemantics,
      child: SpringPressable(
        key: item.itemKey,
        onTap: onTap,
        borderRadius: 11,
        rippleColor: theme.accent,
        child: AnimatedContainer(
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: EdgeInsets.fromLTRB(
            active && !reduceMotion ? 11.0 : 9.0,
            6.0,
            9.0,
            6.0,
          ),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            color: active
                ? theme.accent.withValues(alpha: theme.isLight ? 0.11 : 0.19)
                : Colors.transparent,
            border: Border.all(
              color: active
                  ? theme.accent.withValues(alpha: 0.34)
                  : Colors.transparent,
              width: 0.6,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Text(
                item.tag,
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.monoMetaStyle(
                  fontSize: 11.2,
                  fontWeight: FontWeight.w600,
                  color: active ? theme.accent : theme.textPrimary,
                ),
              ),
              if (titleText.isNotEmpty) ...<Widget>[
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    titleText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    softWrap: false,
                    style: ThemeTypography.metaStyle(
                      fontSize: 11.4,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      color: active ? theme.textPrimary : theme.textSecondary,
                    ),
                  ),
                ),
              ] else
                const Spacer(),
              if (trailingText.isNotEmpty) ...<Widget>[
                const SizedBox(width: 6),
                Text(
                  trailingText,
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.monoMetaStyle(
                    fontSize: 10.8,
                    color: active
                        ? theme.accent.withValues(alpha: 0.88)
                        : theme.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
