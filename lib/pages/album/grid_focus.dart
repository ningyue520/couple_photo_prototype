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
    this.scroll,
  );

  final origins = <String, Offset>{};
  final String id;
  final int index;
  final int localIndex;
  final int groupLength;
  final List<int> precedingCounts;
  final Offset fraction;
  final double width;
  final int columns;
  final double scroll;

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

  Widget positionTile(
    int tileIndex,
    int count,
    Animation<double> settle,
    Widget child,
  ) {
    final delta = tileIndex - index;
    final col = localIndex % count;
    final shift = x(columns) - x(count);
    final stride = tileWidth(count) + gap;
    if (localIndex + delta >= groupLength ||
        col + delta < 0 ||
        col + delta >= count ||
        shift.abs() < .01 ||
        count == columns) {
      return child;
    }
    // Keep adjacent tiles intact. Rotate only full slots within this row,
    // then slide the row by the remaining fraction of a slot.
    final length = math.min(count, groupLength - localIndex + col);
    // Resolve the slot once. Re-rounding it during release teleports a tile.
    final slots = (shift / stride).round().clamp(-col, length - col - 1);
    final column = col + delta;
    final wrapped = (column + slots) % length;
    final offset = shift + (wrapped - column - slots) * stride;
    return AnimatedBuilder(
      animation: settle,
      child: child,
      builder: (context, tile) {
        final dx = offset * Curves.easeInOutCubic.transform(settle.value);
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

  void update(Offset origin, Animation<double> animation) {
    if (_animation != animation) {
      if (attached) _animation.removeListener(markNeedsPaint);
      _animation = animation;
      if (attached) _animation.addListener(markNeedsPaint);
    }
    if (_origin != origin || _animation.value == 0) _start = null;
    _origin = origin;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _animation.removeListener(markNeedsPaint);
    super.detach();
  }

  double get _remaining =>
      1 - Curves.easeInOutCubic.transform(_animation.value);

  @override
  Offset get translation => _painted;

  Offset _painted = Offset.zero;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_start == null && _remaining > 0 && !size.isEmpty) {
      final delta = globalToLocal(_origin) - size.center(Offset.zero);
      _start = Offset(delta.dx / size.width, delta.dy / size.height);
    }
    _painted = (_start ?? Offset.zero) * _remaining;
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
  });

  final int focalIndex;

  @override
  _RenderAlbumGrid createRenderObject(BuildContext context) => _RenderAlbumGrid(
    childManager: context as SliverMultiBoxAdaptorElement,
    gridDelegate: gridDelegate,
    focalIndex: focalIndex,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderAlbumGrid renderObject) {
    super.updateRenderObject(context, renderObject);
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
  });

  int focalIndex;

  @override
  void paint(PaintingContext context, Offset offset) {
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
    if (focal != null) context.paintChild(focal, focalOffset!);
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
