import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../services/album_order_helper.dart';
import '../../services/haptics_service.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';

typedef ReorderAlbumCardBuilder =
    Widget Function(
      BuildContext context,
      AlbumModel album,
      int index, {
      required bool isDraggingPlaceholder,
      required bool isOverlayFeedback,
    });

/// N-19 120Hz 高刷首页相册长按拖排网格 Sliver。
///
/// 关键约束：
/// - 严格使用 `SliverGrid.builder` 按需构建，零整表收缩（禁用 shrinkWrap）；
/// - 普通轻点 `< 100 ms` 立即透传打开相册，绝不等 280 ms 长按；
/// - 长按约 `280 ms` 轻浮进入拖排，浮起态通过 `Overlay` + `ValueNotifier<Offset>` 直驱 `Transform`，
///   手指移动全程 0 整网格 `setState` 重建、0 写盘；
/// - 跨目标格中心阈值才换位 + `SpringSimulation` 物理让位 + 轻触感；
/// - 拖至视口上下边缘平滑阻尼自动滚屏；
/// - 取消拖动精确回滚原序且 0 写盘；松手仅触发 1 次 `onCommitAlbumOrder`。
class HomeAlbumReorderGridSliver extends StatefulWidget {
  const HomeAlbumReorderGridSliver({
    super.key,
    required this.albums,
    required this.crossAxisCount,
    required this.mainAxisSpacing,
    required this.crossAxisSpacing,
    required this.mainAxisExtent,
    required this.padding,
    required this.theme,
    required this.itemBuilder,
    this.scrollController,
    this.allAlbumIds,
    this.customAlbumOrderIds = const <String>[],
    this.trailingSlot,
    this.enableReorder = true,
    this.longPressDuration = const Duration(milliseconds: 280),
    this.onCommitAlbumOrder,
    this.onLongPressWithoutDrag,
    this.onDragStateChanged,
  });

  final List<AlbumModel> albums;
  final int crossAxisCount;
  final double mainAxisSpacing;
  final double crossAxisSpacing;
  final double mainAxisExtent;
  final EdgeInsets padding;
  final AdaptivePhotoTheme theme;
  final ReorderAlbumCardBuilder itemBuilder;
  final ScrollController? scrollController;
  final List<String>? allAlbumIds;
  final List<String> customAlbumOrderIds;
  final Widget? trailingSlot;
  final bool enableReorder;
  final Duration longPressDuration;
  final ValueChanged<List<String>>? onCommitAlbumOrder;
  final ValueChanged<AlbumModel>? onLongPressWithoutDrag;
  final ValueChanged<bool>? onDragStateChanged;

  @override
  State<HomeAlbumReorderGridSliver> createState() =>
      _HomeAlbumReorderGridSliverState();
}

class _HomeAlbumReorderGridSliverState extends State<HomeAlbumReorderGridSliver>
    with SingleTickerProviderStateMixin {
  static const double _edgeScrollZone = 72.0;
  static const double _maxEdgeScrollPxPerSec = 560.0;
  static const double _longPressTapFallbackDistance = 14.0;

  final ValueNotifier<String?> _draggingAlbumId = ValueNotifier<String?>(null);
  final ValueNotifier<int?> _activeOriginSlotIndex = ValueNotifier<int?>(null);
  final ValueNotifier<Offset> _overlayTopLeft = ValueNotifier<Offset>(
    Offset.zero,
  );
  final ValueNotifier<int> _orderRevision = ValueNotifier<int>(0);

  List<AlbumModel> _workingAlbums = const <AlbumModel>[];
  List<AlbumModel>? _snapshotBeforeDrag;
  Map<String, int> _previousSlotById = <String, int>{};

  OverlayEntry? _overlayEntry;
  Ticker? _autoScrollTicker;
  Duration? _lastAutoScrollElapsed;

  AlbumModel? _draggedAlbum;
  int _initialDragIndex = -1;
  int _currentDragIndex = -1;
  Size _dragCardSize = Size.zero;
  Offset _gridOriginAtDragStart = Offset.zero;
  double _scrollOffsetAtDragStart = 0.0;
  double _totalMovedDistance = 0.0;
  double _latestCellWidth = 140.0;
  Rect _viewportRect = Rect.zero;
  Offset _lastPointerGlobal = Offset.zero;

  @override
  void initState() {
    super.initState();
    _syncFromWidgetAlbums(bumpRevision: false);
  }

  @override
  void didUpdateWidget(covariant HomeAlbumReorderGridSliver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_draggingAlbumId.value == null) {
      if (!_sameAlbumList(oldWidget.albums, widget.albums)) {
        _syncFromWidgetAlbums(bumpRevision: true);
      }
    } else if (oldWidget.crossAxisCount != widget.crossAxisCount ||
        !_sameAlbumOrder(oldWidget.albums, widget.albums)) {
      // 列数突变（如分屏/旋转）时取消当前拖排并精确回滚，防止几何错位。
      _cancelActiveDrag();
      _syncFromWidgetAlbums(bumpRevision: true);
    } else if (!_sameAlbumList(oldWidget.albums, widget.albums)) {
      // Keep the tentative order while refreshing live album contents.
      final latest = {for (final album in widget.albums) album.albumId: album};
      _workingAlbums = [for (final album in _workingAlbums) latest[album.albumId]!];
      _snapshotBeforeDrag = [
        for (final album in _snapshotBeforeDrag!) latest[album.albumId]!,
      ];
      _draggedAlbum = latest[_draggedAlbum!.albumId];
      final overlay = _overlayEntry;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(overlay, _overlayEntry)) {
          overlay?.markNeedsBuild();
        }
      });
    }
  }

  @override
  void dispose() {
    _stopAutoScroll();
    _removeOverlay();
    _draggingAlbumId.dispose();
    _activeOriginSlotIndex.dispose();
    _overlayTopLeft.dispose();
    _orderRevision.dispose();
    super.dispose();
  }

  bool _sameAlbumList(List<AlbumModel> a, List<AlbumModel> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }

  bool _sameAlbumOrder(List<AlbumModel> a, List<AlbumModel> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].albumId != b[i].albumId || a[i].isPinned != b[i].isPinned) {
        return false;
      }
    }
    return true;
  }

  void _syncFromWidgetAlbums({required bool bumpRevision}) {
    _workingAlbums = List<AlbumModel>.of(widget.albums);
    _previousSlotById = <String, int>{
      for (var i = 0; i < _workingAlbums.length; i++)
        _workingAlbums[i].albumId: i,
    };
    if (bumpRevision) {
      _orderRevision.value++;
    }
  }

  double get _currentScrollOffset {
    final controller = widget.scrollController;
    if (controller == null || !controller.hasClients) return 0.0;
    return controller.offset;
  }

  Offset _cellTopLeftForIndex(int index) {
    final cols = math.max(1, widget.crossAxisCount);
    final row = index ~/ cols;
    final col = index % cols;
    final x = col * (_latestCellWidth + widget.crossAxisSpacing);
    final y = row * (widget.mainAxisExtent + widget.mainAxisSpacing);
    return Offset(x, y);
  }

  Drag? _startDragForSlot({
    required BuildContext cardContext,
    required AlbumModel album,
    required Offset globalDownPosition,
  }) {
    if (!mounted || !widget.enableReorder || _draggingAlbumId.value != null) {
      return null;
    }
    final renderBox = cardContext.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) return null;

    final startIndex = _workingAlbums.indexWhere(
      (item) => item.albumId == album.albumId,
    );
    if (startIndex < 0) return null;

    final cardTopLeft = renderBox.localToGlobal(Offset.zero);
    final cardSize = renderBox.size;
    final slotLocalTopLeft = _cellTopLeftForIndex(startIndex);

    _snapshotBeforeDrag = List<AlbumModel>.of(_workingAlbums);
    _draggedAlbum = album;
    _initialDragIndex = startIndex;
    _currentDragIndex = startIndex;
    _dragCardSize = cardSize;
    _scrollOffsetAtDragStart = _currentScrollOffset;
    _gridOriginAtDragStart = cardTopLeft - slotLocalTopLeft;
    _totalMovedDistance = 0.0;
    _lastPointerGlobal = globalDownPosition;
    _viewportRect = _resolveViewportRect(cardContext);

    _overlayTopLeft.value = cardTopLeft;
    _activeOriginSlotIndex.value = startIndex;
    _draggingAlbumId.value = album.albumId;
    widget.onDragStateChanged?.call(true);
    HapticsService.instance.trigger(HapticCue.lightTap);

    _insertOverlay(cardContext, album, startIndex);

    return _AlbumReorderDragHandle(
      onUpdate: _handleDragUpdate,
      onEnd: _handleDragEnd,
      onCancel: _cancelActiveDrag,
    );
  }

  Rect _resolveViewportRect(BuildContext cardContext) {
    final scrollable = Scrollable.maybeOf(cardContext);
    final scrollableBox =
        scrollable?.context.findRenderObject() as RenderBox?;
    if (scrollableBox != null && scrollableBox.hasSize) {
      final origin = scrollableBox.localToGlobal(Offset.zero);
      return origin & scrollableBox.size;
    }
    final screenSize = MediaQuery.sizeOf(cardContext);
    return Offset.zero & screenSize;
  }

  void _insertOverlay(
    BuildContext cardContext,
    AlbumModel album,
    int initialIndex,
  ) {
    _removeOverlay();
    final overlay = Overlay.maybeOf(cardContext, rootOverlay: true);
    if (overlay == null) return;
    final theme = widget.theme;
    final cardSize = _dragCardSize;

    _overlayEntry = OverlayEntry(
      builder: (overlayContext) {
        return IgnorePointer(
          child: ValueListenableBuilder<Offset>(
            valueListenable: _overlayTopLeft,
            builder: (context, topLeft, child) {
              return Stack(
                children: <Widget>[
                  Positioned(
                    left: topLeft.dx,
                    top: topLeft.dy,
                    width: cardSize.width,
                    height: cardSize.height,
                    child: child!,
                  ),
                ],
              );
            },
            child: Transform.scale(
              scale: 1.04,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(theme.cardRadius),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: theme.isLight ? 0.18 : 0.42,
                      ),
                      blurRadius: 24,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    Positioned.fill(
                      child: widget.itemBuilder(
                        overlayContext,
                        _draggedAlbum ?? album,
                        initialIndex,
                        isDraggingPlaceholder: false,
                        isOverlayFeedback: true,
                      ),
                    ),
                    Positioned(
                      left: 8,
                      right: 8,
                      bottom: -24,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.glassFillElevated.withValues(
                              alpha: theme.isLight ? 0.94 : 0.90,
                            ),
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Text(
                            '拖动调序 · 松手保存',
                            maxLines: 1,
                            style: ThemeTypography.metaStyle(
                              fontSize: 10.5,
                              color: theme.textSecondary,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    overlay.insert(_overlayEntry!);
  }

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (_draggingAlbumId.value == null) return;
    _totalMovedDistance += details.delta.distance;
    _lastPointerGlobal = details.globalPosition;
    // 直驱 ValueNotifier，零整网格 setState。
    _overlayTopLeft.value = _overlayTopLeft.value + details.delta;
    _maybeSwapTargetForCurrentOverlay();
    _updateAutoScrollState();
  }

  void _maybeSwapTargetForCurrentOverlay() {
    if (_workingAlbums.length < 2 || _currentDragIndex < 0) return;
    final cols = math.max(1, widget.crossAxisCount);
    final stepX = _latestCellWidth + widget.crossAxisSpacing;
    final stepY = widget.mainAxisExtent + widget.mainAxisSpacing;
    if (stepX <= 0 || stepY <= 0) return;

    final scrollDelta = _currentScrollOffset - _scrollOffsetAtDragStart;
    final cardCenterGlobal =
        _overlayTopLeft.value +
        Offset(_dragCardSize.width * 0.5, _dragCardSize.height * 0.5);
    final relX = cardCenterGlobal.dx - _gridOriginAtDragStart.dx;
    final relY = cardCenterGlobal.dy - _gridOriginAtDragStart.dy + scrollDelta;

    final int candidateCol = (relX / stepX).floor().clamp(0, cols - 1);
    final int maxRow = (_workingAlbums.length - 1) ~/ cols;
    final int candidateRow = (relY / stepY).floor().clamp(0, maxRow);
    final int rawCandidate = (candidateRow * cols + candidateCol).clamp(
      0,
      _workingAlbums.length - 1,
    );
    if (rawCandidate == _currentDragIndex) return;

    // 跨目标格中心阈值校验：避免刚触碰边缘就抖动换位。
    final targetTopLeft = _cellTopLeftForIndex(rawCandidate);
    final targetCenter = Offset(
      targetTopLeft.dx + _latestCellWidth * 0.5,
      targetTopLeft.dy + widget.mainAxisExtent * 0.5,
    );
    final currentTopLeft = _cellTopLeftForIndex(_currentDragIndex);
    final currentCenter = Offset(
      currentTopLeft.dx + _latestCellWidth * 0.5,
      currentTopLeft.dy + widget.mainAxisExtent * 0.5,
    );

    final dxDir = targetCenter.dx - currentCenter.dx;
    final dyDir = targetCenter.dy - currentCenter.dy;
    final crossedX =
        dxDir.abs() < 1.0 ||
        (dxDir > 0 ? relX >= targetCenter.dx : relX <= targetCenter.dx);
    final crossedY =
        dyDir.abs() < 1.0 ||
        (dyDir > 0 ? relY >= targetCenter.dy : relY <= targetCenter.dy);

    final distToTargetCenter = (Offset(relX, relY) - targetCenter).distance;
    final centerHitRadius =
        math.min(_latestCellWidth, widget.mainAxisExtent) * 0.44;
    if (!((crossedX && crossedY) || distToTargetCenter <= centerHitRadius)) {
      return;
    }

    final clampedTarget = AlbumOrderHelper.clampTargetIndexForPinBoundary(
      _workingAlbums,
      _currentDragIndex,
      rawCandidate,
    );
    if (clampedTarget == _currentDragIndex) return;

    _previousSlotById = <String, int>{
      for (var i = 0; i < _workingAlbums.length; i++)
        _workingAlbums[i].albumId: i,
    };
    final moved = _workingAlbums.removeAt(_currentDragIndex);
    _workingAlbums.insert(clampedTarget, moved);
    _currentDragIndex = clampedTarget;
    _orderRevision.value++;
    HapticsService.instance.trigger(HapticCue.lightTap);
  }

  void _updateAutoScrollState() {
    final controller = widget.scrollController;
    if (controller == null || !controller.hasClients || _viewportRect.isEmpty) {
      _stopAutoScroll();
      return;
    }
    final velocity = _computeEdgeScrollVelocity();
    if (velocity.abs() < 1.0) {
      _stopAutoScroll();
      return;
    }
    if (_autoScrollTicker == null) {
      _lastAutoScrollElapsed = null;
      _autoScrollTicker = createTicker(_onAutoScrollTick)..start();
    } else if (!_autoScrollTicker!.isActive) {
      _lastAutoScrollElapsed = null;
      _autoScrollTicker!.start();
    }
  }

  double _computeEdgeScrollVelocity() {
    final y = _lastPointerGlobal.dy;
    final topEdge = _viewportRect.top + _edgeScrollZone;
    final bottomEdge = _viewportRect.bottom - _edgeScrollZone;
    if (y < topEdge) {
      final t = ((topEdge - y) / _edgeScrollZone).clamp(0.0, 1.0);
      return -_maxEdgeScrollPxPerSec * t * t;
    }
    if (y > bottomEdge) {
      final t = ((y - bottomEdge) / _edgeScrollZone).clamp(0.0, 1.0);
      return _maxEdgeScrollPxPerSec * t * t;
    }
    return 0.0;
  }

  void _onAutoScrollTick(Duration elapsed) {
    final controller = widget.scrollController;
    if (_draggingAlbumId.value == null ||
        controller == null ||
        !controller.hasClients) {
      _stopAutoScroll();
      return;
    }
    final prev = _lastAutoScrollElapsed;
    _lastAutoScrollElapsed = elapsed;
    if (prev == null) return;
    final dtSec = (elapsed - prev).inMicroseconds / 1000000.0;
    if (dtSec <= 0) return;

    final velocity = _computeEdgeScrollVelocity();
    if (velocity.abs() < 1.0) {
      _stopAutoScroll();
      return;
    }
    final pos = controller.position;
    final nextOffset = (pos.pixels + velocity * dtSec).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((nextOffset - pos.pixels).abs() < 0.25) {
      return;
    }
    controller.jumpTo(nextOffset);
    _maybeSwapTargetForCurrentOverlay();
  }

  void _stopAutoScroll() {
    _autoScrollTicker?.stop();
    _autoScrollTicker?.dispose();
    _autoScrollTicker = null;
    _lastAutoScrollElapsed = null;
  }

  void _handleDragEnd(DragEndDetails details) {
    final dragged = _draggedAlbum;
    final snapshot = _snapshotBeforeDrag;
    final fromIdx = _initialDragIndex;
    final toIdx = _currentDragIndex;
    final movedDist = _totalMovedDistance;

    _stopAutoScroll();
    _removeOverlay();
    _draggingAlbumId.value = null;
    _activeOriginSlotIndex.value = null;
    _draggedAlbum = null;
    _snapshotBeforeDrag = null;
    _initialDragIndex = -1;
    _currentDragIndex = -1;
    widget.onDragStateChanged?.call(false);

    if (dragged == null || snapshot == null) return;

    if (fromIdx != toIdx && fromIdx >= 0 && toIdx >= 0) {
      final visibleBefore = snapshot
          .map((a) => a.albumId)
          .toList(growable: false);
      final baseGlobalOrder = <String>[
        ...widget.customAlbumOrderIds,
        ...?widget.allAlbumIds,
        ...visibleBefore,
      ];
      final pinnedIds = snapshot
          .where((a) => a.isPinned)
          .map((a) => a.albumId)
          .toSet();
      final committed = AlbumOrderHelper.computeReorderedIds(
        currentVisibleIds: visibleBefore,
        customOrderIds: baseGlobalOrder,
        fromIndex: fromIdx,
        toIndex: toIdx,
        pinnedAlbumIds: pinnedIds,
      );
      widget.onCommitAlbumOrder?.call(committed);
    } else if (movedDist < _longPressTapFallbackDistance) {
      widget.onLongPressWithoutDrag?.call(dragged);
    }
  }

  void _moveAlbumForAccessibility(String albumId, int direction) {
    if (!widget.enableReorder || _draggingAlbumId.value != null) return;
    final from = _workingAlbums.indexWhere((a) => a.albumId == albumId);
    if (from < 0) return;
    final to = AlbumOrderHelper.clampTargetIndexForPinBoundary(
      _workingAlbums, from, from + direction,
    );
    if (from == to) return;
    final visible = _workingAlbums.map((a) => a.albumId).toList();
    final committed = AlbumOrderHelper.computeReorderedIds(
      currentVisibleIds: visible,
      customOrderIds: [...widget.customAlbumOrderIds, ...?widget.allAlbumIds, ...visible],
      fromIndex: from,
      toIndex: to,
      pinnedAlbumIds: _workingAlbums.where((a) => a.isPinned).map((a) => a.albumId).toSet(),
    );
    final moved = _workingAlbums.removeAt(from);
    _workingAlbums.insert(to, moved);
    _previousSlotById = {};
    _orderRevision.value++;
    widget.onCommitAlbumOrder?.call(committed);
  }

  void _cancelActiveDrag() {
    if (_draggingAlbumId.value == null && _snapshotBeforeDrag == null) {
      return;
    }
    _stopAutoScroll();
    _removeOverlay();
    final snapshot = _snapshotBeforeDrag;
    if (snapshot != null) {
      _previousSlotById = <String, int>{
        for (var i = 0; i < _workingAlbums.length; i++)
          _workingAlbums[i].albumId: i,
      };
      _workingAlbums = List<AlbumModel>.of(snapshot);
      _orderRevision.value++;
    }
    _draggingAlbumId.value = null;
    _activeOriginSlotIndex.value = null;
    _draggedAlbum = null;
    _snapshotBeforeDrag = null;
    _initialDragIndex = -1;
    _currentDragIndex = -1;
    widget.onDragStateChanged?.call(false);
  }

  @override
  Widget build(BuildContext context) {
    final totalSlots =
        _workingAlbums.length + (widget.trailingSlot != null ? 1 : 0);

    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final cols = math.max(1, widget.crossAxisCount);
        final horizontalPad = widget.padding.horizontal;
        final contentWidth = math.max(
          80.0,
          constraints.crossAxisExtent - horizontalPad,
        );
        _latestCellWidth = math.max(
          60.0,
          (contentWidth - widget.crossAxisSpacing * (cols - 1)) / cols,
        );

        return SliverPadding(
          padding: widget.padding,
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: widget.mainAxisSpacing,
              crossAxisSpacing: widget.crossAxisSpacing,
              mainAxisExtent: widget.mainAxisExtent,
            ),
            itemCount: totalSlots,
            itemBuilder: (context, slotIdx) {
              if (slotIdx >= _workingAlbums.length) {
                return widget.trailingSlot ?? const SizedBox.shrink();
              }
              return _ReorderSlotHost(
                slotIndex: slotIdx,
                enableReorder: widget.enableReorder,
                longPressDuration: widget.longPressDuration,
                activeOriginSlotIndex: _activeOriginSlotIndex,
                onStartDrag: (hostCtx, globalPos) {
                  if (slotIdx < 0 || slotIdx >= _workingAlbums.length) {
                    return null;
                  }
                  return _startDragForSlot(
                    cardContext: hostCtx,
                    album: _workingAlbums[slotIdx],
                    globalDownPosition: globalPos,
                  );
                },
                child: ValueListenableBuilder<int>(
                  valueListenable: _orderRevision,
                  builder: (context, _, _) {
                    if (slotIdx >= _workingAlbums.length) {
                      return const SizedBox.shrink();
                    }
                    final album = _workingAlbums[slotIdx];
                    final prevSlot =
                        _previousSlotById[album.albumId] ?? slotIdx;
                    final deltaOffset = prevSlot == slotIdx
                        ? Offset.zero
                        : _cellTopLeftForIndex(prevSlot) -
                              _cellTopLeftForIndex(slotIdx);

                    return _SpringReorderSlot(
                      key: ValueKey<String>('reorder_slot_${album.albumId}'),
                      slotIndex: slotIdx,
                      initialDelta: deltaOffset,
                      animateShift: _draggingAlbumId.value != null,
                      child: ValueListenableBuilder<String?>(
                        valueListenable: _draggingAlbumId,
                        builder: (cardCtx, activeDraggingId, _) {
                          final isPlaceholder =
                              activeDraggingId == album.albumId;
                          final card = widget.itemBuilder(
                            cardCtx,
                            album,
                            slotIdx,
                            isDraggingPlaceholder: isPlaceholder,
                            isOverlayFeedback: false,
                          );
                          if (!isPlaceholder) {
                            final canMove = widget.enableReorder && widget.onCommitAlbumOrder != null;
                            return Semantics(
                              container: true,
                              label: '相册 ${album.title}，第 ${slotIdx + 1} 项',
                              customSemanticsActions: canMove ? {
                                if (slotIdx > 0 && _workingAlbums[slotIdx - 1].isPinned == album.isPinned)
                                  const CustomSemanticsAction(label: '向前移动相册'): () => _moveAlbumForAccessibility(album.albumId, -1),
                                if (slotIdx + 1 < _workingAlbums.length && _workingAlbums[slotIdx + 1].isPinned == album.isPinned)
                                  const CustomSemanticsAction(label: '向后移动相册'): () => _moveAlbumForAccessibility(album.albumId, 1),
                              } : null,
                              child: card,
                            );
                          }
                          return Opacity(opacity: 0.22, child: card);
                        },
                      ),
                    );
                  },
                ),
              );
            },
          ),
        );
      },
    );
  }
}

/// 稳定的槽位手势宿主：挂在 `slotIdx` 外层并保活活跃拖动源，
/// 确保换位或边缘自动滚屏时 `DelayedMultiDragGestureRecognizer` 永不断联。
class _ReorderSlotHost extends StatefulWidget {
  const _ReorderSlotHost({
    required this.slotIndex,
    required this.enableReorder,
    required this.longPressDuration,
    required this.activeOriginSlotIndex,
    required this.onStartDrag,
    required this.child,
  });

  final int slotIndex;
  final bool enableReorder;
  final Duration longPressDuration;
  final ValueListenable<int?> activeOriginSlotIndex;
  final Drag? Function(BuildContext context, Offset globalPosition) onStartDrag;
  final Widget child;

  @override
  State<_ReorderSlotHost> createState() => _ReorderSlotHostState();
}

class _ReorderSlotHostState extends State<_ReorderSlotHost>
    with AutomaticKeepAliveClientMixin {
  bool _keepAlive = false;

  @override
  bool get wantKeepAlive => _keepAlive;

  @override
  void initState() {
    super.initState();
    widget.activeOriginSlotIndex.addListener(_syncKeepAlive);
    _syncKeepAlive();
  }

  @override
  void didUpdateWidget(covariant _ReorderSlotHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeOriginSlotIndex != widget.activeOriginSlotIndex) {
      oldWidget.activeOriginSlotIndex.removeListener(_syncKeepAlive);
      widget.activeOriginSlotIndex.addListener(_syncKeepAlive);
    }
    _syncKeepAlive();
  }

  @override
  void dispose() {
    widget.activeOriginSlotIndex.removeListener(_syncKeepAlive);
    super.dispose();
  }

  void _syncKeepAlive() {
    final next = widget.activeOriginSlotIndex.value == widget.slotIndex;
    if (next != _keepAlive) {
      _keepAlive = next;
      updateKeepAlive();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!widget.enableReorder) return widget.child;
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: <Type, GestureRecognizerFactory>{
        DelayedMultiDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<
              DelayedMultiDragGestureRecognizer
            >(
              () => DelayedMultiDragGestureRecognizer(
                delay: widget.longPressDuration,
              ),
              (instance) {
                instance.onStart = (Offset position) =>
                    widget.onStartDrag(context, position);
              },
            ),
      },
      child: widget.child,
    );
  }
}

class _AlbumReorderDragHandle extends Drag {
  _AlbumReorderDragHandle({
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
  });

  final ValueChanged<DragUpdateDetails> onUpdate;
  final ValueChanged<DragEndDetails> onEnd;
  final VoidCallback onCancel;

  @override
  void update(DragUpdateDetails details) => onUpdate(details);

  @override
  void end(DragEndDetails details) => onEnd(details);

  @override
  void cancel() => onCancel();
}

/// 单个网格槽位的 `SpringSimulation` 物理让位容器。
class _SpringReorderSlot extends StatefulWidget {
  const _SpringReorderSlot({
    super.key,
    required this.slotIndex,
    required this.initialDelta,
    required this.animateShift,
    required this.child,
  });

  final int slotIndex;
  final Offset initialDelta;
  final bool animateShift;
  final Widget child;

  @override
  State<_SpringReorderSlot> createState() => _SpringReorderSlotState();
}

class _SpringReorderSlotState extends State<_SpringReorderSlot>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _spring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 32.0,
  );

  late final AnimationController _controller;
  Offset _fromOffset = Offset.zero;
  bool _pendingInitialAnimation = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(vsync: this, value: 0.0);
    if (widget.animateShift && widget.initialDelta != Offset.zero) {
      _fromOffset = widget.initialDelta;
      _pendingInitialAnimation = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_pendingInitialAnimation) {
      _pendingInitialAnimation = false;
      if (AppMotion.reduceMotionOf(context)) {
        _fromOffset = Offset.zero;
        _controller.value = 0.0;
      } else {
        _controller.animateWith(SpringSimulation(_spring, 1.0, 0.0, 0.0));
      }
    }
  }

  @override
  void didUpdateWidget(covariant _SpringReorderSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animateShift &&
        oldWidget.slotIndex != widget.slotIndex &&
        widget.initialDelta != Offset.zero) {
      if (AppMotion.reduceMotionOf(context)) {
        _fromOffset = Offset.zero;
        _controller.value = 0.0;
        return;
      }
      _fromOffset = widget.initialDelta;
      _controller.animateWith(SpringSimulation(_spring, 1.0, 0.0, 0.0));
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final t = _controller.value;
        if (_fromOffset == Offset.zero || t.abs() < 0.001) {
          return child!;
        }
        return Transform.translate(offset: _fromOffset * t, child: child);
      },
    );
  }
}
