part of '../album_page.dart';

class _AlbumScrollController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _AlbumPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _AlbumPosition extends ScrollPositionWithSingleContext {
  _AlbumPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  double? pinchTarget;
  _GridFocus? editedFocus;

  @override
  bool applyViewportDimension(double viewportDimension) {
    // Lay out the destination rows first so the old offset does not evict
    // the focal image before we can correct against the new bounds.
    final target = pinchTarget;
    if (target != null) correctPixels(math.max(0, target));
    return super.applyViewportDimension(viewportDimension);
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final target = pinchTarget;
    pinchTarget = null;
    if (target != null) {
      // Wait for the new extent, but correct before the viewport paints.
      final next = target.clamp(minScrollExtent, maxScrollExtent);
      // An edit can shrink the extent. Anchor subsequent detents to the
      // clamped destination computed with the new layout, not the old limits.
      final focus = editedFocus;
      if (focus != null) {
        focus.scroll = next;
        // Clamping can leave the fingers outside the card. Preserve that
        // actual pivot, including the gap, when the next column width changes.
        final height = focus.tileWidth(focus.columns) / _GridFocus.aspect;
        focus.fraction += Offset(0, (next - target) / height);
      }
      editedFocus = null;
      if ((pixels - next).abs() > 0.001) {
        correctPixels(next);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

class _GridFocus {
  _GridFocus(
    this.id,
    this.index,
    this.localIndex,
    this.groupLength,
    this.precedingCounts,
    this.fraction,
    this.width,
    this.columns,
    this.scroll, {
    required int initialDetentIndex,
    double initialShift = 0.0,
    _RenderTileTravel? frozenTravel,
    Offset frozenTravelOffset = Offset.zero,
  }) : activeColumns = columns,
       activeDetentIndex = initialDetentIndex,
       activeShift = initialShift,
       entryContinuousIndex = initialDetentIndex.toDouble(),
       entryDirection = 0,
       frozenTravel = frozenTravel,
       frozenTravelX = frozenTravel != null ? frozenTravelOffset.dx : 0.0,
       initialTravelY = frozenTravel != null ? frozenTravelOffset.dy : 0.0;

  String id;
  int index;
  int localIndex;
  int groupLength;
  List<int> precedingCounts;
  Offset fraction;
  double width;
  int columns;
  double scroll;

  int activeColumns;
  int activeDetentIndex;
  double activeShift;
  double entryContinuousIndex;
  int entryDirection;
  double releaseStartShift = 0.0;
  bool isSettlingRelease = false;
  _RenderTileTravel? frozenTravel;
  double frozenTravelX;
  double initialTravelY;

  // Transfer the remaining offset to the tile. A later focus change must
  // not cancel its return or restart the old row's animation.
  void releaseFrozenTravel(TickerProvider vsync, Duration duration) {
    frozenTravel?.releaseWith(vsync, duration);
    frozenTravel = null;
    frozenTravelX = 0.0;
  }

  void clearFrozenTravel() {
    frozenTravel?.clearFreeze();
    frozenTravel = null;
    frozenTravelX = 0.0;
  }

  static const gap = _AlbumPageState._gridSpacing;
  static const aspect = 0.92;

  double tileWidth(int count) => (width + gap) * columns / count - gap;

  // Headers and chapter padding are constant. Only complete rows and the
  // fractional point inside the focused row contribute to the difference.
  double y(int count) {
    var rows = localIndex ~/ count;
    for (final n in precedingCounts) {
      rows += (n + count - 1) ~/ count;
    }
    final height = tileWidth(count) / aspect;
    return rows * (height + gap) + fraction.dy * height;
  }

  double x(int count) {
    final w = tileWidth(count);
    return (localIndex % count) * (w + gap) + fraction.dx * w;
  }

  /// 计算目标列数 [count] 保持态下的「焦点可追踪安全包络」水平偏移：
  /// 在严格保持原始阅读顺序、不重复照片、不拉伸变形的前提下，
  /// 尽量向 0 收拢以消减留白，但始终确保原始双指焦点水平坐标稳稳落在焦点照片主体内部
  /// （距左右边缘各留至少 18% 格宽），杜绝极端边缘列（如 3 列最右 → 2 列最左）焦点逃跑换图。
  double _safeHeldShiftFor(int count) {
    if (activeShift.abs() < 0.01) return 0.0;
    final double w = tileWidth(count);
    final double nativeLeft = (localIndex % count) * (w + gap);
    final double nativeRight = nativeLeft + w;
    final double anchorX = x(count) + activeShift;
    final double margin = w * 0.18;
    final double minSafe = anchorX - (nativeRight - margin);
    final double maxSafe = anchorX - (nativeLeft + margin);
    if (minSafe > maxSafe) return activeShift;
    final double target = 0.0.clamp(minSafe, maxSafe);
    if (activeShift > 0.0) {
      return target.clamp(0.0, activeShift);
    }
    return target.clamp(activeShift, 0.0);
  }

  double pinchWeightFor(PinchZoomProgress<int>? progress) {
    if (activeShift.abs() < 0.01) return 0.0;
    if (progress == null || entryDirection == 0) return 1.0;
    final double z = progress.continuousIndex;
    final double target = activeDetentIndex.toDouble();
    final double edge = entryContinuousIndex;
    if (entryDirection < 0) {
      // 放大跨档（如 3->2）：在临界点与反向迟滞带保持 100% 焦点补偿，
      // 继续张开趋近目标原生列宽时通过 smoothstep 平滑收拢至安全包络偏移。
      if (z >= edge) return 1.0;
      final double span = math.max(0.05, edge - target);
      final double u = ((edge - z) / span).clamp(0.0, 1.0);
      return 1.0 - (u * u * (3.0 - 2.0 * u));
    } else {
      // 缩小跨档（如 3->4）：同理在临界带保持 100% 精准锚定，趋近目标档时平滑收拢。
      if (z <= edge) return 1.0;
      final double span = math.max(0.05, target - edge);
      final double u = ((z - edge) / span).clamp(0.0, 1.0);
      return 1.0 - (u * u * (3.0 - 2.0 * u));
    }
  }

  double currentShift(PinchZoomProgress<int>? progress, double settleValue) {
    if (isSettlingRelease) {
      return releaseStartShift * Curves.easeOutCubic.transform(settleValue);
    }
    if (activeShift.abs() < 0.01) return 0.0;
    final double weight = pinchWeightFor(progress);
    final double heldTarget = _safeHeldShiftFor(activeColumns);
    return heldTarget + (activeShift - heldTarget) * weight;
  }

  void onColumnsChanged({
    required int nextColumns,
    required int nextDetentIndex,
    required PinchZoomProgress<int>? progress,
    required double settleValue,
  }) {
    final double currentActualX =
        x(activeColumns) + currentShift(progress, settleValue) + frozenTravelX;
    clearFrozenTravel();
    final int prevIndex = activeDetentIndex;
    final int dir = (nextDetentIndex - prevIndex).sign;
    activeColumns = nextColumns;
    activeDetentIndex = nextDetentIndex;
    activeShift = currentActualX - x(nextColumns);
    if (activeShift.abs() < 0.05 || dir == 0) {
      activeShift = 0.0;
      entryDirection = 0;
      entryContinuousIndex = nextDetentIndex.toDouble();
    } else {
      entryDirection = dir;
      final double threshold = 0.5 + DetentPinchMath.hysteresisHalfBand;
      entryContinuousIndex = (nextDetentIndex - dir) + dir * threshold;
    }
    isSettlingRelease = false;
    releaseStartShift = 0.0;
  }

  bool beginRelease(PinchZoomProgress<int>? progress, double settleValue) {
    final double remaining = currentShift(progress, settleValue);
    releaseStartShift = remaining;
    isSettlingRelease = true;
    return remaining.abs() >= 0.25;
  }

  bool sameRowAs({
    required int candidateLocalIndex,
    required List<int> candidatePrecedingCounts,
    required int candidateColumns,
  }) {
    if (activeColumns != candidateColumns) return false;
    if (precedingCounts.length != candidatePrecedingCounts.length) return false;
    for (var i = 0; i < precedingCounts.length; i++) {
      if (precedingCounts[i] != candidatePrecedingCounts[i]) return false;
    }
    return (localIndex ~/ activeColumns) ==
        (candidateLocalIndex ~/ candidateColumns);
  }

  /// 在原地重锚已有焦点实例（支持同一照片任意新落点及同一物理行的相邻照片）：
  /// 根据第二次落点及当前绘制坐标同步更新照片标识与图内比例，
  /// 无需 setState 重建或重置 _rowSettle.value，保证落指及反向换列均 < 1px 跳变。
  void reanchorInPlace({
    required String nextId,
    required int nextIndex,
    required int nextLocalIndex,
    required int nextGroupLength,
    required List<int> nextPrecedingCounts,
    required int nextColumns,
    required int nextDetentIndex,
    required double nextScroll,
    required double remainingDx,
    required Offset nextFraction,
    double? nextWidth,
    _RenderTileTravel? nextFrozenTravel,
    Offset nextFrozenTravelOffset = Offset.zero,
  }) {
    if (frozenTravel != null && !identical(frozenTravel, nextFrozenTravel)) {
      frozenTravel!.clearFreeze();
    }
    id = nextId;
    index = nextIndex;
    localIndex = nextLocalIndex;
    groupLength = nextGroupLength;
    precedingCounts = nextPrecedingCounts;
    fraction = nextFraction;
    width = nextWidth ?? tileWidth(nextColumns);
    columns = nextColumns;
    scroll = nextScroll;
    activeColumns = nextColumns;
    activeDetentIndex = nextDetentIndex;
    activeShift = remainingDx;
    entryContinuousIndex = nextDetentIndex.toDouble();
    entryDirection = 0;
    isSettlingRelease = false;
    releaseStartShift = 0.0;
    frozenTravel = nextFrozenTravel;
    frozenTravelX = nextFrozenTravel != null ? nextFrozenTravelOffset.dx : 0.0;
    initialTravelY = nextFrozenTravel != null ? nextFrozenTravelOffset.dy : 0.0;
  }

  Widget positionTile(
    int tileIndex,
    int count,
    Animation<double> settle,
    ValueListenable<PinchZoomProgress<int>> progressListenable,
    Listenable mergedListenable,
    Widget child,
  ) {
    final delta = tileIndex - index;
    final col = localIndex % count;
    if (localIndex + delta >= groupLength ||
        col + delta < 0 ||
        col + delta >= count) {
      return child;
    }
    // 严格保留原始从左到右的照片顺序，不做破坏顺序的同行环绕。
    return AnimatedBuilder(
      animation: mergedListenable,
      child: child,
      builder: (context, tile) {
        final double dx = currentShift(progressListenable.value, settle.value);
        if (dx.abs() < 0.01) return tile!;
        return Transform.translate(offset: Offset(dx, 0), child: tile);
      },
    );
  }
}

// The new sliver geometry is available only after layout. Resolve the previous
// screen centre once before painting, including the corrected scroll offset.
class _TileTravel extends SingleChildRenderObjectWidget {
  const _TileTravel({
    required this.origin,
    required this.animation,
    required super.child,
  });
  final Offset origin;
  final Animation<double> animation;

  @override
  _RenderTileTravel createRenderObject(BuildContext context) =>
      _RenderTileTravel(origin, animation);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTileTravel renderObject,
  ) {
    renderObject.update(origin, animation);
  }
}

class _RenderTileTravel extends RenderFractionalTranslation {
  _RenderTileTravel(this._origin, this._animation)
    : super(translation: Offset.zero);
  Offset _origin;
  Animation<double> _animation;
  Offset? _start;
  bool _frozen = false;
  Offset _frozenFraction = Offset.zero;
  AnimationController? _releaseAnimation;

  VoidCallback? onThaw;

  bool get isFrozen => _frozen;

  void update(Offset origin, Animation<double> animation) {
    if (_animation != animation) {
      if (attached) _animation.removeListener(markNeedsPaint);
      _animation = animation;
      if (attached) _animation.addListener(markNeedsPaint);
    }
    if (_origin != origin || (_animation.value == 0 && !_frozen)) {
      clearFreeze();
      _start = null;
    }
    _origin = origin;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation.addListener(markNeedsPaint);
    _releaseAnimation?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _animation.removeListener(markNeedsPaint);
    _releaseAnimation?.removeListener(markNeedsPaint);
    super.detach();
  }

  double get _remaining =>
      1 - Curves.easeOutCubic.transform(_animation.value);

  Offset currentFraction() {
    if (_frozen) {
      if (_releaseAnimation != null) {
        return _frozenFraction *
            Curves.easeOutCubic.transform(_releaseAnimation!.value);
      }
      return _frozenFraction;
    }
    if (_start == null && _remaining > 0 && !size.isEmpty) {
      final delta = globalToLocal(_origin) - size.center(Offset.zero);
      _start = Offset(delta.dx / size.width, delta.dy / size.height);
    }
    return (_start ?? Offset.zero) * _remaining;
  }

  Offset freezeAtCurrentPixelOffset() {
    if (!attached || size.isEmpty) return Offset.zero;
    final Offset frac = currentFraction();
    _releaseAnimation?.dispose();
    _releaseAnimation = null;
    _frozen = true;
    _frozenFraction = frac;
    _painted = frac;
    markNeedsPaint();
    return Offset(frac.dx * size.width, frac.dy * size.height);
  }

  // Only a tile caught mid-reflow needs its own short-lived clock.
  void releaseWith(TickerProvider vsync, Duration duration) {
    if (!_frozen || !attached || _releaseAnimation != null) return;
    final controller = AnimationController(vsync: vsync, duration: duration);
    _releaseAnimation = controller;
    controller.addListener(markNeedsPaint);
    unawaited(
      controller.reverse(from: 1).then<void>((_) {
        if (!identical(_releaseAnimation, controller)) return;
        _start = Offset.zero;
        clearFreeze();
      }, onError: (_) {}),
    );
  }

  @override
  void dispose() {
    clearFreeze();
    super.dispose();
  }

  void clearFreeze() {
    onThaw?.call();
    onThaw = null;
    _releaseAnimation?.dispose();
    _releaseAnimation = null;
    _frozen = false;
    _frozenFraction = Offset.zero;
    if (attached) markNeedsPaint();
  }

  @override
  Offset get translation => _painted;

  Offset _painted = Offset.zero;

  @override
  void paint(PaintingContext context, Offset offset) {
    _painted = currentFraction();
    super.paint(context, offset);
  }
}

// An edge tile can cross the focal tile as its row returns to reading order.
// Keep the same sliver type throughout the gesture to retain image state.
class _AlbumGrid extends SliverGrid {
  const _AlbumGrid({
    super.key,
    required super.delegate,
    required super.gridDelegate,
    required this.focalIndex,
    required this.focalKey,
  });

  final int focalIndex;
  final GlobalKey? focalKey;

  @override
  _RenderAlbumGrid createRenderObject(BuildContext context) => _RenderAlbumGrid(
    childManager: context as SliverMultiBoxAdaptorElement,
    gridDelegate: gridDelegate,
    focalIndex: focalIndex,
    focalKey: focalKey,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderAlbumGrid renderObject) {
    super.updateRenderObject(context, renderObject);
    renderObject.focalKey = focalKey;
    if (renderObject.focalIndex != focalIndex) {
      renderObject.focalIndex = focalIndex;
      renderObject.markNeedsPaint();
    }
  }
}

class _RenderAlbumGrid extends RenderSliverGrid {
  _RenderAlbumGrid({
    required super.childManager,
    required super.gridDelegate,
    required this.focalIndex,
    required this.focalKey,
  });

  int focalIndex;
  GlobalKey? focalKey;
  bool _paintedFocal = false;

  // The focal card paints last and can extend beyond its native grid cell.
  // Test inside the row and travel transforms before testing native slots.
  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    final card = _paintedFocal ? focalKey?.currentContext?.findRenderObject() : null;
    if (card is RenderBox &&
        card.attached &&
        card.hasSize &&
        constraints.axisDirection == AxisDirection.down &&
        BoxHitTestResult.wrap(result).addWithPaintTransform(
          transform: card.getTransformTo(this),
          position: Offset(crossAxisPosition, mainAxisPosition),
          hitTest: (hits, point) => card.hitTest(hits, position: point),
        )) {
      return true;
    }
    return super.hitTestChildren(
      result,
      mainAxisPosition: mainAxisPosition,
      crossAxisPosition: crossAxisPosition,
    );
  }


  @override
  void paint(PaintingContext context, Offset offset) {
    _paintedFocal = false;
    if (focalIndex < 0 ||
        firstChild == null ||
        focalIndex < indexOf(firstChild!) ||
        focalIndex > indexOf(lastChild!) ||
        constraints.axisDirection != AxisDirection.down) {
      return super.paint(context, offset);
    }
    RenderBox? focal;
    Offset? focalOffset;
    for (var tile = firstChild; tile != null; tile = childAfter(tile)) {
      final y = childMainAxisPosition(tile);
      if (y >= constraints.remainingPaintExtent || y + paintExtentOf(tile) <= 0) {
        continue;
      }
      final position = offset + Offset(childCrossAxisPosition(tile), y);
      if (indexOf(tile) == focalIndex) {
        focal = tile;
        focalOffset = position;
      } else {
        context.paintChild(tile, position);
      }
    }
    if (focal != null) {
      context.paintChild(focal, focalOffset!);
      _paintedFocal = true;
    }
  }
}

class _PinchGridLayer extends SingleChildRenderObjectWidget {
  const _PinchGridLayer({required this.progress, required super.child});
  final PinchZoomProgress<int> progress;

  @override
  _RenderPinchGrid createRenderObject(BuildContext context) =>
      _RenderPinchGrid(progress);

  @override
  void updateRenderObject(BuildContext context, _RenderPinchGrid renderObject) {
    renderObject.progress = progress;
  }
}

class _RenderPinchGrid extends RenderProxySliver {
  _RenderPinchGrid(this._progress);

  // Keep pinch repaints below the toolbar and cover.
  @override
  bool get isRepaintBoundary => true;

  PinchZoomProgress<int> _progress;
  set progress(PinchZoomProgress<int> value) {
    _progress = value;
    markNeedsPaint();
  }

  // Slivers below the cover start partway down the viewport. Convert the
  // stage focal point to this sliver's paint coordinates, not its scroll offset.
  Matrix4 get _matrix {
    final size = Size(
      constraints.crossAxisExtent,
      constraints.viewportMainAxisExtent,
    );
    final origin =
        constraints.viewportMainAxisExtent - constraints.remainingPaintExtent;
    final focus = _progress.focalAlignment.alongSize(size) - Offset(0, origin);
    final scale = _progress.visualScale;
    final shift = focus * (1 - scale) + _progress.focalTranslation;
    return Matrix4.identity()
      ..translateByDouble(shift.dx, shift.dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_progress.isInteracting) return super.paint(context, offset);
    context.pushTransform(needsCompositing, offset, _matrix, super.paint);
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    if (_progress.isInteracting) transform.multiply(_matrix);
    super.applyPaintTransform(child, transform);
  }

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    if (!_progress.isInteracting) {
      return super.hitTestChildren(
        result,
        mainAxisPosition: mainAxisPosition,
        crossAxisPosition: crossAxisPosition,
      );
    }
    return BoxHitTestResult.wrap(result).addWithPaintTransform(
      transform: _matrix,
      position: Offset(crossAxisPosition, mainAxisPosition),
      hitTest: (_, point) => super.hitTestChildren(
        result,
        mainAxisPosition: point.dy,
        crossAxisPosition: point.dx,
      ),
    );
  }
}
