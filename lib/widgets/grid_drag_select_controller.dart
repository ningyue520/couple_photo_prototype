import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../services/haptics_service.dart';

class _RegisteredGridTile {
  const _RegisteredGridTile({
    required this.itemKey,
    required this.index,
    required this.context,
  });

  final String itemKey;
  final int index;
  final BuildContext context;
}

/// V10.0 全站「苹果照片级」多选滑动连选控制器：
/// - 在多选态下支持横向轻扫触发连选，随后上下左右自由拖动成片勾选或反选；
/// - 往回拖动自动精确还原超出当前区间的临时改动；
/// - 拖动至视口顶部/底部 `72dp` 边缘自动变速滚屏，并随滚屏实时勾选新入屏照片；
/// - 跨格触发轻量棘轮微震（带防粘连节流），通过 [isDraggingListenable] 零 rebuild 锁定外层滚动。
class GridDragSelectController extends ChangeNotifier {
  GridDragSelectController({
    this.horizontalTriggerSlop = 10.0,
    this.edgeScrollZone = 72.0,
    this.minEdgeScrollSpeed = 160.0,
    this.maxEdgeScrollSpeed = 820.0,
    this.hapticCooldownMs = 28,
    this.onStepHaptic,
  });

  final double horizontalTriggerSlop;
  final double edgeScrollZone;
  final double minEdgeScrollSpeed;
  final double maxEdgeScrollSpeed;
  final int hapticCooldownMs;
  final VoidCallback? onStepHaptic;

  final ValueNotifier<bool> _isDraggingNotifier = ValueNotifier<bool>(false);
  final Map<String, _RegisteredGridTile> _tiles =
      <String, _RegisteredGridTile>{};

  bool _isDragging = false;
  int? _anchorIndex;
  int? _currentIndex;
  bool _targetSelected = true;
  int _lastHapticMs = 0;
  int _suppressTapUntilMs = 0;

  /// 记录本次拖拽过程中曾被改写过的项及其拖拽前的初始选中态，支持往回拖时精确还原。
  final Map<String, bool> _baselineBeforeDrag = <String, bool>{};

  /// 只读拖拽态通知器，供 `LockableBouncingScrollPhysics` 零 `setState` 锁定列表滚屏。
  ValueListenable<bool> get isDraggingListenable => _isDraggingNotifier;

  bool get isDragging => _isDragging;

  /// 拖拽刚刚结束后的极短防误触窗口（60ms），避免抬手瞬间误触发卡片 onTap。
  bool get shouldSuppressTap =>
      _isDragging ||
      DateTime.now().millisecondsSinceEpoch < _suppressTapUntilMs;

  void registerTile({
    required String itemKey,
    required int index,
    required BuildContext context,
  }) {
    _tiles[itemKey] = _RegisteredGridTile(
      itemKey: itemKey,
      index: index,
      context: context,
    );
  }

  void unregisterTile(String itemKey, BuildContext context) {
    final existing = _tiles[itemKey];
    if (existing != null && identical(existing.context, context)) {
      _tiles.remove(itemKey);
    }
  }

  /// 通过全局屏幕坐标反查当前命中的可见格子索引（间隙允许按中心距离温和吸附）。
  int? hitTestIndexAtGlobalPosition(Offset globalPosition) {
    int? directMatch;
    int? nearestMatch;
    double nearestDistSq = double.infinity;
    const double maxSnapDistSq = 24.0 * 24.0;

    for (final tile in _tiles.values) {
      if (!tile.context.mounted) continue;
      final renderObj = tile.context.findRenderObject();
      if (renderObj is! RenderBox || !renderObj.hasSize || !renderObj.attached) {
        continue;
      }
      final topLeft = renderObj.localToGlobal(Offset.zero);
      final rect = topLeft & renderObj.size;
      if (rect.contains(globalPosition)) {
        directMatch = tile.index;
        break;
      }
      final clampedX = globalPosition.dx.clamp(rect.left, rect.right);
      final clampedY = globalPosition.dy.clamp(rect.top, rect.bottom);
      final dx = globalPosition.dx - clampedX;
      final dy = globalPosition.dy - clampedY;
      final distSq = dx * dx + dy * dy;
      if (distSq <= maxSnapDistSq && distSq < nearestDistSq) {
        nearestDistSq = distSq;
        nearestMatch = tile.index;
      }
    }
    return directMatch ?? nearestMatch;
  }

  void _beginDrag({
    required int anchorIndex,
    required List<String> orderedKeys,
    required bool Function(String key) isSelected,
    required void Function(String key, bool selected) onApplySelection,
  }) {
    if (anchorIndex < 0 || anchorIndex >= orderedKeys.length) return;
    _baselineBeforeDrag.clear();
    _anchorIndex = anchorIndex;
    _currentIndex = anchorIndex;
    final anchorKey = orderedKeys[anchorIndex];
    _targetSelected = !isSelected(anchorKey);
    _isDragging = true;
    _isDraggingNotifier.value = true;
    _applyRange(
      orderedKeys: orderedKeys,
      isSelected: isSelected,
      onApplySelection: onApplySelection,
    );
    _triggerStepHaptic();
    notifyListeners();
  }

  void _updateDragIndex({
    required int nextIndex,
    required List<String> orderedKeys,
    required bool Function(String key) isSelected,
    required void Function(String key, bool selected) onApplySelection,
  }) {
    if (!_isDragging || _anchorIndex == null) return;
    final int clamped = nextIndex
        .clamp(0, math.max(0, orderedKeys.length - 1))
        .toInt();
    if (clamped == _currentIndex) return;
    _currentIndex = clamped;
    _applyRange(
      orderedKeys: orderedKeys,
      isSelected: isSelected,
      onApplySelection: onApplySelection,
    );
    _triggerStepHaptic();
  }

  void _applyRange({
    required List<String> orderedKeys,
    required bool Function(String key) isSelected,
    required void Function(String key, bool selected) onApplySelection,
  }) {
    final anchor = _anchorIndex;
    final current = _currentIndex;
    if (anchor == null || current == null || orderedKeys.isEmpty) return;
    final int lo = math.min(anchor, current).clamp(0, orderedKeys.length - 1);
    final int hi = math.max(anchor, current).clamp(0, orderedKeys.length - 1);

    final activeKeys = <String>{};
    for (var i = lo; i <= hi; i++) {
      final key = orderedKeys[i];
      activeKeys.add(key);
      _baselineBeforeDrag.putIfAbsent(key, () => isSelected(key));
      if (isSelected(key) != _targetSelected) {
        onApplySelection(key, _targetSelected);
      }
    }

    // 往回拖出区间的项精确还原为本次拖拽前的选中状态。
    final toRestore = <String>[];
    for (final entry in _baselineBeforeDrag.entries) {
      if (!activeKeys.contains(entry.key)) {
        if (isSelected(entry.key) != entry.value) {
          onApplySelection(entry.key, entry.value);
        }
        toRestore.add(entry.key);
      }
    }
    for (final key in toRestore) {
      _baselineBeforeDrag.remove(key);
    }
  }

  void _endDrag() {
    if (!_isDragging) return;
    _isDragging = false;
    _anchorIndex = null;
    _currentIndex = null;
    _baselineBeforeDrag.clear();
    _suppressTapUntilMs = DateTime.now().millisecondsSinceEpoch + 60;
    _isDraggingNotifier.value = false;
    notifyListeners();
  }

  void _triggerStepHaptic() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastHapticMs < hapticCooldownMs) return;
    _lastHapticMs = now;
    if (onStepHaptic != null) {
      onStepHaptic!();
    } else {
      unawaited(HapticsService.instance.trigger(HapticCue.crownTick));
    }
  }

  /// 供纯逻辑测试直接驱动一次完整拖拽区间演算。
  @visibleForTesting
  void simulateDragForTesting({
    required int fromIndex,
    required List<int> pathIndices,
    required List<String> orderedKeys,
    required bool Function(String key) isSelected,
    required void Function(String key, bool selected) onApplySelection,
  }) {
    _beginDrag(
      anchorIndex: fromIndex,
      orderedKeys: orderedKeys,
      isSelected: isSelected,
      onApplySelection: onApplySelection,
    );
    for (final idx in pathIndices) {
      _updateDragIndex(
        nextIndex: idx,
        orderedKeys: orderedKeys,
        isSelected: isSelected,
        onApplySelection: onApplySelection,
      );
    }
    _endDrag();
  }

  @override
  void dispose() {
    _tiles.clear();
    _baselineBeforeDrag.clear();
    _isDraggingNotifier.dispose();
    super.dispose();
  }
}

/// 轻量化网格项位置注册节点：包在单张网格照片卡外层即可无缝接入滑动连选。
class GridDragSelectItem extends StatefulWidget {
  const GridDragSelectItem({
    super.key,
    required this.controller,
    required this.itemKey,
    required this.index,
    required this.child,
  });

  final GridDragSelectController? controller;
  final String itemKey;
  final int index;
  final Widget child;

  @override
  State<GridDragSelectItem> createState() => _GridDragSelectItemState();
}

class _GridDragSelectItemState extends State<GridDragSelectItem> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _register();
  }

  @override
  void didUpdateWidget(covariant GridDragSelectItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.itemKey != widget.itemKey) {
      oldWidget.controller?.unregisterTile(oldWidget.itemKey, context);
    }
    _register();
  }

  @override
  void dispose() {
    widget.controller?.unregisterTile(widget.itemKey, context);
    super.dispose();
  }

  void _register() {
    widget.controller?.registerTile(
      itemKey: widget.itemKey,
      index: widget.index,
      context: context,
    );
  }

  @override
  Widget build(BuildContext context) {
    _register();
    return widget.child;
  }
}

/// 滑动连选手势感应与边缘自动滚屏舞台包装器：
/// - 仅在 [enabled]（多选模式）下拦截横向触发的单指拖拽；
/// - 竖向起滑透明放行给列表正常滚动，零手势打架；
/// - 进入视口上下 `72dp` 热区时以 120Hz `Ticker` 平滑变速自动滚屏并持续连选。
class GridDragSelectRegion extends StatefulWidget {
  const GridDragSelectRegion({
    super.key,
    required this.controller,
    required this.enabled,
    required this.orderedItemKeys,
    required this.isSelected,
    required this.onApplySelection,
    required this.child,
    this.scrollController,
  });

  final GridDragSelectController controller;
  final bool enabled;
  final List<String> orderedItemKeys;
  final bool Function(String itemKey) isSelected;
  final void Function(String itemKey, bool targetSelected) onApplySelection;
  final ScrollController? scrollController;
  final Widget child;

  @override
  State<GridDragSelectRegion> createState() => _GridDragSelectRegionState();
}

class _GridDragSelectRegionState extends State<GridDragSelectRegion>
    with SingleTickerProviderStateMixin {
  Ticker? _autoScrollTicker;
  Duration? _lastTickElapsed;
  int? _activePointerId;
  Offset? _pointerDownGlobal;
  Offset? _lastPointerGlobal;
  int? _pendingAnchorIndex;
  bool _rejectedAsVerticalScroll = false;
  double _autoScrollVelocity = 0.0;

  @override
  void didUpdateWidget(covariant GridDragSelectRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && widget.controller.isDragging) {
      _cancelSession();
    }
  }

  @override
  void dispose() {
    _stopAutoScroll();
    super.dispose();
  }

  void _stopAutoScroll() {
    _autoScrollVelocity = 0.0;
    _lastTickElapsed = null;
    _autoScrollTicker?.stop();
    _autoScrollTicker?.dispose();
    _autoScrollTicker = null;
  }

  void _ensureAutoScrollTicker() {
    if (_autoScrollTicker != null) return;
    _lastTickElapsed = null;
    _autoScrollTicker = createTicker(_onAutoScrollTick)..start();
  }

  void _onAutoScrollTick(Duration elapsed) {
    if (!mounted ||
        !widget.enabled ||
        !widget.controller.isDragging ||
        _autoScrollVelocity.abs() < 1.0) {
      _stopAutoScroll();
      return;
    }
    final scrollCtrl = widget.scrollController;
    if (scrollCtrl == null ||
        !scrollCtrl.hasClients ||
        scrollCtrl.positions.length != 1) {
      _stopAutoScroll();
      return;
    }

    final prev = _lastTickElapsed;
    _lastTickElapsed = elapsed;
    if (prev == null) return;
    final dt = ((elapsed - prev).inMicroseconds / 1000000.0).clamp(0.0, 0.05);
    if (dt <= 0.0) return;

    final pos = scrollCtrl.position;
    final target = (pos.pixels + _autoScrollVelocity * dt).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((target - pos.pixels).abs() > 0.1) {
      scrollCtrl.jumpTo(target);
      final pointer = _lastPointerGlobal;
      if (pointer != null) {
        final hit = widget.controller.hitTestIndexAtGlobalPosition(pointer);
        if (hit != null) {
          widget.controller._updateDragIndex(
            nextIndex: hit,
            orderedKeys: widget.orderedItemKeys,
            isSelected: widget.isSelected,
            onApplySelection: widget.onApplySelection,
          );
        }
      }
    }
  }

  void _updateEdgeAutoScroll(Offset globalPosition) {
    final scrollCtrl = widget.scrollController;
    if (scrollCtrl == null || !scrollCtrl.hasClients) {
      _stopAutoScroll();
      return;
    }
    final renderObj = context.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) {
      _stopAutoScroll();
      return;
    }
    final local = renderObj.globalToLocal(globalPosition);
    final height = renderObj.size.height;
    final zone = widget.controller.edgeScrollZone;

    if (local.dy < zone && height > zone * 1.5) {
      final depth = ((zone - local.dy) / zone).clamp(0.0, 1.0);
      final speed =
          widget.controller.minEdgeScrollSpeed +
          (widget.controller.maxEdgeScrollSpeed -
                  widget.controller.minEdgeScrollSpeed) *
              math.pow(depth, 1.45);
      _autoScrollVelocity = -speed;
      _ensureAutoScrollTicker();
    } else if (local.dy > height - zone && height > zone * 1.5) {
      final depth = ((local.dy - (height - zone)) / zone).clamp(0.0, 1.0);
      final speed =
          widget.controller.minEdgeScrollSpeed +
          (widget.controller.maxEdgeScrollSpeed -
                  widget.controller.minEdgeScrollSpeed) *
              math.pow(depth, 1.45);
      _autoScrollVelocity = speed;
      _ensureAutoScrollTicker();
    } else {
      _stopAutoScroll();
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.enabled) return;
    if (_activePointerId != null && _activePointerId != event.pointer) {
      // 多指介入立即终止单指连选。
      _cancelSession();
      return;
    }
    _activePointerId = event.pointer;
    _pointerDownGlobal = event.position;
    _lastPointerGlobal = event.position;
    _rejectedAsVerticalScroll = false;
    _pendingAnchorIndex = widget.controller.hitTestIndexAtGlobalPosition(
      event.position,
    );
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!widget.enabled || event.pointer != _activePointerId) return;
    _lastPointerGlobal = event.position;

    if (!widget.controller.isDragging) {
      if (_rejectedAsVerticalScroll || _pointerDownGlobal == null) return;
      final delta = event.position - _pointerDownGlobal!;
      final dx = delta.dx.abs();
      final dy = delta.dy.abs();
      final slop = widget.controller.horizontalTriggerSlop;
      if (dy > slop * 1.35 && dy > dx * 1.25) {
        // 明确纵向起滑：放行给列表滚动。
        _rejectedAsVerticalScroll = true;
        return;
      }
      if (dx >= slop && dx >= dy * 1.05) {
        final anchor =
            _pendingAnchorIndex ??
            widget.controller.hitTestIndexAtGlobalPosition(
              _pointerDownGlobal!,
            );
        if (anchor != null) {
          widget.controller._beginDrag(
            anchorIndex: anchor,
            orderedKeys: widget.orderedItemKeys,
            isSelected: widget.isSelected,
            onApplySelection: widget.onApplySelection,
          );
          final nowHit = widget.controller.hitTestIndexAtGlobalPosition(
            event.position,
          );
          if (nowHit != null) {
            widget.controller._updateDragIndex(
              nextIndex: nowHit,
              orderedKeys: widget.orderedItemKeys,
              isSelected: widget.isSelected,
              onApplySelection: widget.onApplySelection,
            );
          }
          _updateEdgeAutoScroll(event.position);
        }
      }
      return;
    }

    final hit = widget.controller.hitTestIndexAtGlobalPosition(event.position);
    if (hit != null) {
      widget.controller._updateDragIndex(
        nextIndex: hit,
        orderedKeys: widget.orderedItemKeys,
        isSelected: widget.isSelected,
        onApplySelection: widget.onApplySelection,
      );
    }
    _updateEdgeAutoScroll(event.position);
  }

  void _handlePointerUpOrCancel(int pointerId) {
    if (pointerId != _activePointerId) return;
    _cancelSession();
  }

  void _cancelSession() {
    _stopAutoScroll();
    _activePointerId = null;
    _pointerDownGlobal = null;
    _lastPointerGlobal = null;
    _pendingAnchorIndex = null;
    _rejectedAsVerticalScroll = false;
    widget.controller._endDrag();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: (e) => _handlePointerUpOrCancel(e.pointer),
      onPointerCancel: (e) => _handlePointerUpOrCancel(e.pointer),
      child: widget.child,
    );
  }
}
