import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';

/// 拾光 Tab「弹性照片手风琴横栏」：
/// - 依据自身 `LayoutBuilder` 实际容器宽度动态决策可见张数（最多 5 张）与焦点展开权重，
///   并将槽间 `6dp` 空白对称并入相邻槽透明触控区，确保主流手机与平板双栏窄容器下每条
///   非焦点槽触控热区 `>= 44dp`；默认展开居中项 `(count - 1) ~/ 2`（切换日期时自动重置）；
/// - 轻点非焦点窄条或左右水平滑扫横栏（单帧合并多步位移向相邻项 `-1 / +1` 平滑切换，
///   左滑下一张、右滑上一张，零反向跳焦），经弹簧 `SpringSimulation(1, 360, 30)` 驱动
///   整排宽度联动缩放，整排总宽恒定零抖动；`reduceMotion` 下瞬切无过冲；
/// - 再次点击已展开的焦点项回调 [onOpenPhotoIndex] 进入看图页（内置 320ms 防重入冷却锁）；
/// - 零实时高斯模糊、零外描边、零 `AnimatedOpacity` 离屏 `saveLayer`，仅按当前槽位展开进度
///   直接线性插值底部三段深渐变与说明文字 alpha；
/// - 仅保留外层整栏 `RepaintBoundary`，动画外按稳定展开宽缓存静图 `Image` 子树并监听
///   `PhotoImageProviders.syncBlobRevision`，120Hz 展开过程不重复触发解码路由查询。
class ElasticPhotoAccordion extends StatefulWidget {
  const ElasticPhotoAccordion({
    super.key,
    required this.entries,
    required this.theme,
    required this.selectedKey,
    required this.height,
    required this.dpr,
    required this.onOpenPhotoIndex,
    this.maxVisibleCount = 5,
  });

  final List<LibraryPhotoEntry> entries;
  final AdaptivePhotoTheme theme;
  final String selectedKey;
  final double height;
  final double dpr;
  final ValueChanged<int> onOpenPhotoIndex;

  /// 单排最大可见张数（默认 5；容器受限时按实际宽度自动收敛以保证非焦点热区 >= 44dp）。
  final int maxVisibleCount;

  @override
  State<ElasticPhotoAccordion> createState() => _ElasticPhotoAccordionState();
}

class _CachedAccordionSlot {
  const _CachedAccordionSlot({
    required this.entry,
    required this.imageProvider,
    required this.imageTree,
    required this.focusCaption,
    required this.semanticTitle,
  });

  final LibraryPhotoEntry entry;
  final ImageProvider imageProvider;
  final Widget imageTree;
  final String focusCaption;
  final String semanticTitle;
}

class _AccordionLayoutSpec {
  const _AccordionLayoutSpec({
    required this.visibleCount,
    required this.expandedWeight,
  });

  final int visibleCount;
  final double expandedWeight;
}

class _ElasticPhotoAccordionState extends State<ElasticPhotoAccordion>
    with SingleTickerProviderStateMixin {
  static const double _slotGap = 6.0;
  static const double _minCollapsedHitWidth = 44.0;
  // 槽间 6dp 空白各分 3dp 并入相邻槽热区，视觉槽宽 >= 41dp 时边缘槽热区 >= 44dp、中间槽 >= 47dp。
  static const double _minCollapsedVisualWidth =
      _minCollapsedHitWidth - _slotGap * 0.5;
  static const double _flingVelocityThreshold = 260.0;
  static const Duration _openPhotoCooldown = Duration(milliseconds: 320);
  static const SpringDescription _accordionSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 30.0,
  );

  late final AnimationController _springController;
  late int _activeIndex;
  late List<double> _fromWeights;
  late List<double> _targetWeights;

  bool _hasResolvedLayout = false;
  double _resolvedExpandedWeight = 4.3;
  List<LibraryPhotoEntry> _visibleEntries = const <LibraryPhotoEntry>[];
  List<String> _lastTrackedPhotoIds = const <String>[];
  bool _openViewerCooldown = false;
  Timer? _openViewerCooldownTimer;

  // 动画外缓存的静图子树，避免 120Hz 每帧重复调用 PhotoImageProviders.stillForTier
  String _slotCacheSignature = '';
  List<_CachedAccordionSlot> _cachedSlots = const <_CachedAccordionSlot>[];

  // 累积位移手势状态（左滑 +1、右滑 -1，彻底消除均分绝对坐标反向跳焦）
  double _dragAccumulatedDx = 0.0;
  bool _dragExceededSlop = false;
  bool _dragTriggeredStep = false;

  static double _idealExpandedWeight(int count) {
    return switch (count) {
      <= 1 => 1.0,
      2 => 2.2,
      3 => 3.2,
      4 => 3.7,
      _ => 4.3,
    };
  }

  static double _minExpandedWeight(int count) {
    return switch (count) {
      <= 1 => 1.0,
      2 => 1.35,
      3 => 1.85,
      4 => 2.25,
      _ => 2.55,
    };
  }

  static _AccordionLayoutSpec _resolveLayoutSpec({
    required double totalWidth,
    required int totalEntries,
    required int maxVisibleLimit,
  }) {
    final int upper = math.min(totalEntries, maxVisibleLimit.clamp(1, 5));
    if (upper <= 1) {
      return _AccordionLayoutSpec(
        visibleCount: upper,
        expandedWeight: 1.0,
      );
    }
    for (int c = upper; c >= 2; c--) {
      final double idealE = _idealExpandedWeight(c);
      final double minE = _minExpandedWeight(c);
      final double availW = math.max(0.0, totalWidth - (c - 1) * _slotGap);
      final double maxFeasibleE =
          (availW / _minCollapsedVisualWidth) - (c - 1);
      if (maxFeasibleE >= minE || c == 2) {
        final double chosenE = maxFeasibleE.clamp(1.15, idealE);
        return _AccordionLayoutSpec(
          visibleCount: c,
          expandedWeight: chosenE,
        );
      }
    }
    return const _AccordionLayoutSpec(visibleCount: 1, expandedWeight: 1.0);
  }

  static List<double> _buildNormalizedWeights(
    int count,
    int activeIndex, {
    required double expandedWeight,
  }) {
    if (count <= 0) return const <double>[];
    final int safeActive = activeIndex.clamp(0, count - 1);
    final double expandedW = count <= 1 ? 1.0 : expandedWeight;
    final double total = expandedW + (count - 1);
    return List<double>.generate(
      count,
      (i) => (i == safeActive ? expandedW : 1.0) / total,
      growable: false,
    );
  }

  static List<String> _extractTrackedPhotoIds(
    List<LibraryPhotoEntry> entries,
    int maxVisibleCount,
  ) {
    final int takeCount = math.min(entries.length, maxVisibleCount.clamp(1, 5));
    if (takeCount <= 0) return const <String>[];
    return List<String>.generate(
      takeCount,
      (i) => entries[i].photo.id,
      growable: false,
    );
  }

  static bool _stringListEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  List<double> _currentWeightsSnapshot() {
    final int count = _targetWeights.length;
    if (count == 0) return const <double>[];
    final double t = _springController.value;
    final List<double> raw = List<double>.filled(count, 0.0);
    double sum = 0.0;
    for (int i = 0; i < count; i++) {
      final double from = i < _fromWeights.length
          ? _fromWeights[i]
          : _targetWeights[i];
      final double v = (lerpDouble(from, _targetWeights[i], t) ??
              _targetWeights[i])
          .clamp(0.04, 0.88);
      raw[i] = v;
      sum += v;
    }
    if (sum <= 0.0) return _targetWeights;
    for (int i = 0; i < count; i++) {
      raw[i] /= sum;
    }
    return raw;
  }

  void _sliceVisibleEntries(int count) {
    if (count <= 0 || widget.entries.isEmpty) {
      _visibleEntries = const <LibraryPhotoEntry>[];
      return;
    }
    if (widget.entries.length <= count) {
      _visibleEntries = List<LibraryPhotoEntry>.unmodifiable(widget.entries);
    } else {
      _visibleEntries = List<LibraryPhotoEntry>.unmodifiable(
        widget.entries.sublist(0, count),
      );
    }
  }

  void _resetForSelection() {
    final int count = _visibleEntries.length;
    _activeIndex = count > 0 ? (count - 1) ~/ 2 : 0;
    _resolvedExpandedWeight = _idealExpandedWeight(count);
    final List<double> weights = _buildNormalizedWeights(
      count,
      _activeIndex,
      expandedWeight: _resolvedExpandedWeight,
    );
    _fromWeights = weights;
    _targetWeights = weights;
    _resetOpenViewerCooldown();
    _springController.stop();
    _springController.value = 1.0;
  }

  void _resetOpenViewerCooldown() {
    _openViewerCooldownTimer?.cancel();
    _openViewerCooldownTimer = null;
    _openViewerCooldown = false;
  }

  void _syncLayoutSpecInBuild(_AccordionLayoutSpec spec) {
    final int nextCount = spec.visibleCount;
    final bool firstResolve = !_hasResolvedLayout;
    final bool countChanged = _visibleEntries.length != nextCount;
    final bool weightChanged =
        (_resolvedExpandedWeight - spec.expandedWeight).abs() > 0.001;

    // 始终确保 _visibleEntries 与最新 widget.entries 切片同步（含原地列表变更）
    bool entriesOutOfSync = countChanged;
    if (!entriesOutOfSync) {
      for (int i = 0; i < nextCount; i++) {
        if (!identical(_visibleEntries[i], widget.entries[i])) {
          entriesOutOfSync = true;
          break;
        }
      }
    }
    if (entriesOutOfSync) {
      _sliceVisibleEntries(nextCount);
    }

    _resolvedExpandedWeight = spec.expandedWeight;
    _hasResolvedLayout = true;

    if (nextCount <= 0) {
      _activeIndex = 0;
      _fromWeights = const <double>[];
      _targetWeights = const <double>[];
      return;
    }

    if (firstResolve) {
      _activeIndex = (nextCount - 1) ~/ 2;
    } else if (_activeIndex >= nextCount || _activeIndex < 0) {
      _activeIndex = _activeIndex.clamp(0, nextCount - 1);
    }

    if (firstResolve ||
        countChanged ||
        weightChanged ||
        _targetWeights.length != nextCount) {
      final List<double> nextWeights = _buildNormalizedWeights(
        nextCount,
        _activeIndex,
        expandedWeight: _resolvedExpandedWeight,
      );
      _targetWeights = nextWeights;
      if (firstResolve ||
          countChanged ||
          _fromWeights.length != nextCount ||
          !_springController.isAnimating) {
        _fromWeights = nextWeights;
      }
    }
  }

  void _resetDragState() {
    _dragAccumulatedDx = 0.0;
    _dragExceededSlop = false;
    _dragTriggeredStep = false;
  }

  void _handleSyncBlobRevisionChanged() {
    if (!mounted) return;
    setState(() {
      _slotCacheSignature = '';
    });
  }

  @override
  void initState() {
    super.initState();
    _springController = AnimationController.unbounded(
      vsync: this,
      value: 1.0,
    );
    PhotoImageProviders.syncBlobRevision.addListener(
      _handleSyncBlobRevisionChanged,
    );
    _lastTrackedPhotoIds = _extractTrackedPhotoIds(
      widget.entries,
      widget.maxVisibleCount,
    );
    _sliceVisibleEntries(widget.maxVisibleCount.clamp(1, 5));
    _resetForSelection();
  }

  @override
  void didUpdateWidget(covariant ElasticPhotoAccordion oldWidget) {
    super.didUpdateWidget(oldWidget);
    final List<String> nextTrackedIds = _extractTrackedPhotoIds(
      widget.entries,
      widget.maxVisibleCount,
    );
    final bool idsChanged = !_stringListEquals(
      _lastTrackedPhotoIds,
      nextTrackedIds,
    );
    final bool maxChanged = oldWidget.maxVisibleCount != widget.maxVisibleCount;
    final bool keyChanged = oldWidget.selectedKey != widget.selectedKey;
    _lastTrackedPhotoIds = nextTrackedIds;

    if (keyChanged || idsChanged || maxChanged) {
      _slotCacheSignature = '';
      if (keyChanged) {
        _hasResolvedLayout = false;
        _sliceVisibleEntries(widget.maxVisibleCount.clamp(1, 5));
        _resetForSelection();
      } else {
        final int targetSlice = math.min(
          widget.entries.length,
          math.min(
            widget.maxVisibleCount.clamp(1, 5),
            _hasResolvedLayout ? math.max(1, _visibleEntries.length) : 5,
          ),
        );
        final int prevCount = _visibleEntries.length;
        _sliceVisibleEntries(targetSlice);
        if (prevCount != _visibleEntries.length ||
            _activeIndex >= _visibleEntries.length) {
          _hasResolvedLayout = false;
          _resetForSelection();
        }
      }
    }
  }

  @override
  void dispose() {
    _resetOpenViewerCooldown();
    PhotoImageProviders.syncBlobRevision.removeListener(
      _handleSyncBlobRevisionChanged,
    );
    _springController.dispose();
    super.dispose();
  }

  void _selectIndex(
    int nextIndex, {
    required bool haptic,
    double? initialVelocity,
  }) {
    final int count = _visibleEntries.length;
    if (count == 0) return;
    final int clamped = nextIndex.clamp(0, count - 1);
    if (clamped == _activeIndex) return;

    if (haptic) {
      V3HapticsBridge.trigger('light_tap');
    }

    _resetOpenViewerCooldown();
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final List<double> nextTarget = _buildNormalizedWeights(
      count,
      clamped,
      expandedWeight: _resolvedExpandedWeight,
    );
    if (reduceMotion) {
      _springController.stop();
      setState(() {
        _activeIndex = clamped;
        _fromWeights = nextTarget;
        _targetWeights = nextTarget;
        _springController.value = 1.0;
      });
      return;
    }

    final double carryVelocity = initialVelocity != null
        ? initialVelocity.clamp(0.0, 5.0)
        : (_springController.isAnimating
              ? (_springController.velocity.abs() * 0.35).clamp(0.0, 4.0)
              : 0.0);
    final List<double> currentSnapshot = _currentWeightsSnapshot();
    setState(() {
      _activeIndex = clamped;
      _fromWeights = currentSnapshot;
      _targetWeights = nextTarget;
    });
    _springController.stop();
    _springController.value = 0.0;
    _springController.animateWith(
      SpringSimulation(_accordionSpring, 0.0, 1.0, carryVelocity),
    );
  }

  void _handleSlotTap(int index) {
    if (index == _activeIndex) {
      if (_openViewerCooldown) return;
      _openViewerCooldown = true;
      _openViewerCooldownTimer?.cancel();
      _openViewerCooldownTimer = Timer(_openPhotoCooldown, () {
        _openViewerCooldown = false;
        _openViewerCooldownTimer = null;
      });
      V3HapticsBridge.trigger('light_tap');
      widget.onOpenPhotoIndex(index);
      return;
    }
    _selectIndex(index, haptic: true);
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    _resetDragState();
  }

  void _handleHorizontalDragUpdate(
    DragUpdateDetails details,
    double totalWidth,
  ) {
    final int count = _visibleEntries.length;
    if (count < 2 || totalWidth <= 0.0) return;
    _dragAccumulatedDx += details.delta.dx;
    if (!_dragExceededSlop) {
      if (_dragAccumulatedDx.abs() < kTouchSlop) return;
      _dragExceededSlop = true;
    }
    final double stepThreshold = (totalWidth * 0.14).clamp(36.0, 56.0);
    final double stepVelocity = (details.delta.dx.abs() / 12.0).clamp(1.2, 4.2);

    // 向左滑（dx < 0）切换下一张（+1）；向右滑（dx > 0）切换上一张（-1），单帧合并计算目标索引
    int targetIndex = _activeIndex;
    while (_dragAccumulatedDx <= -stepThreshold) {
      if (targetIndex + 1 < count) {
        targetIndex += 1;
        _dragAccumulatedDx += stepThreshold;
      } else {
        _dragAccumulatedDx = 0.0;
        break;
      }
    }
    while (_dragAccumulatedDx >= stepThreshold) {
      if (targetIndex - 1 >= 0) {
        targetIndex -= 1;
        _dragAccumulatedDx -= stepThreshold;
      } else {
        _dragAccumulatedDx = 0.0;
        break;
      }
    }
    if (targetIndex != _activeIndex) {
      _dragTriggeredStep = true;
      _selectIndex(
        targetIndex,
        haptic: true,
        initialVelocity: stepVelocity,
      );
    }
  }

  void _handleHorizontalDragEnd(DragEndDetails details) {
    final int count = _visibleEntries.length;
    if (!_dragTriggeredStep && count >= 2) {
      final double vx = details.primaryVelocity ?? 0.0;
      if (vx <= -_flingVelocityThreshold && _activeIndex + 1 < count) {
        _selectIndex(
          _activeIndex + 1,
          haptic: true,
          initialVelocity: (vx.abs() / 420.0).clamp(1.2, 4.5),
        );
      } else if (vx >= _flingVelocityThreshold && _activeIndex - 1 >= 0) {
        _selectIndex(
          _activeIndex - 1,
          haptic: true,
          initialVelocity: (vx.abs() / 420.0).clamp(1.2, 4.5),
        );
      }
    }
    _resetDragState();
  }

  static String _buildFocusCaption(LibraryPhotoEntry entry) {
    final String time = entry.photo.timeLabel.trim();
    final String caption = entry.photo.caption.trim();
    final String location = entry.photo.location.trim();
    final String desc = caption.isNotEmpty
        ? caption
        : (location.isNotEmpty ? location : entry.album.title.trim());
    if (time.isNotEmpty && desc.isNotEmpty) {
      return '$time · $desc';
    }
    return time.isNotEmpty ? time : desc;
  }

  void _ensureSlotCache({
    required AdaptivePhotoTheme theme,
    required double expandedDecodeWidth,
    required double dpr,
  }) {
    final int decodeBucket = (expandedDecodeWidth / 8.0).round() * 8;
    final int dprBucket = (dpr * 100.0).round();
    final int syncBlobRev = PhotoImageProviders.syncBlobRevision.value;
    final StringBuffer sig = StringBuffer()
      ..write(widget.selectedKey)
      ..write('|')
      ..write(decodeBucket)
      ..write('|')
      ..write(dprBucket)
      ..write('|')
      ..write(syncBlobRev)
      ..write('|')
      ..write(theme.surfaceSecondary.toARGB32())
      ..write('|')
      ..write(theme.textSecondary.toARGB32());
    for (final LibraryPhotoEntry entry in _visibleEntries) {
      final Alignment align = entry.photo.smartAlignment;
      sig
        ..write('|')
        ..write(entry.photo.id)
        ..write(':')
        ..write(entry.photo.assetPath)
        ..write(':')
        ..write(entry.photo.sha256 ?? '')
        ..write(':')
        ..write(entry.photo.isAnimatedImage ? '1' : '0')
        ..write(':')
        ..write(align.x.toStringAsFixed(2))
        ..write(',')
        ..write(align.y.toStringAsFixed(2))
        ..write(':')
        ..write(entry.photo.caption)
        ..write(':')
        ..write(entry.photo.timeLabel)
        ..write(':')
        ..write(entry.photo.location)
        ..write(':')
        ..write(entry.album.title);
    }
    final String nextSig = sig.toString();
    if (nextSig == _slotCacheSignature &&
        _cachedSlots.length == _visibleEntries.length) {
      return;
    }

    _slotCacheSignature = nextSig;
    final double stableDecodeW = decodeBucket.toDouble().clamp(120.0, 560.0);
    _cachedSlots = List<_CachedAccordionSlot>.generate(
      _visibleEntries.length,
      (index) {
        final LibraryPhotoEntry entry = _visibleEntries[index];
        final ImageProvider provider = PhotoImageProviders.stillForTier(
          entry.photo.assetPath,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: stableDecodeW,
          devicePixelRatio: dpr,
          isAnimated: entry.photo.isAnimatedImage,
          sha256: entry.photo.sha256,
        );
        // 外层整栏已包 RepaintBoundary，内层不重复包裹以免 120Hz 每帧宽度变化令离屏纹理反复失效。
        final Widget imageTree = Image(
          image: provider,
          fit: BoxFit.cover,
          alignment: entry.photo.smartAlignment,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => ColoredBox(
            color: theme.surfaceSecondary,
            child: Center(
              child: Icon(
                Icons.photo_outlined,
                size: 18,
                color: theme.textSecondary,
              ),
            ),
          ),
        );
        final String focusCaption = _buildFocusCaption(entry);
        final String semanticTitle = entry.photo.caption.trim().isNotEmpty
            ? entry.photo.caption.trim()
            : widget.selectedKey;
        return _CachedAccordionSlot(
          entry: entry,
          imageProvider: provider,
          imageTree: imageTree,
          focusCaption: focusCaption,
          semanticTitle: semanticTitle,
        );
      },
      growable: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.entries.isEmpty) return const SizedBox.shrink();

    final AdaptivePhotoTheme theme = widget.theme;
    final double radius = theme.pack.photoRadius.clamp(12.0, 14.0);

    return RepaintBoundary(
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.2,
        child: KeyedSubtree(
          key: const Key('moments_elastic_photo_accordion'),
          child: SizedBox(
            height: widget.height,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final double totalWidth =
                    constraints.hasBoundedWidth && constraints.maxWidth.isFinite
                    ? math.max(120.0, constraints.maxWidth)
                    : 320.0;
                final _AccordionLayoutSpec spec = _resolveLayoutSpec(
                  totalWidth: totalWidth,
                  totalEntries: widget.entries.length,
                  maxVisibleLimit: widget.maxVisibleCount,
                );
                _syncLayoutSpecInBuild(spec);

                final int count = _visibleEntries.length;
                if (count == 0) return const SizedBox.shrink();

                final double totalGaps = (count - 1) * _slotGap;
                final double expandedW = _resolvedExpandedWeight;
                final double totalWeight = expandedW + (count - 1);
                final double minShare = count <= 1 ? 1.0 : 1.0 / totalWeight;
                final double maxShare = count <= 1
                    ? 1.0
                    : expandedW / totalWeight;
                final double shareSpan = math.max(0.001, maxShare - minShare);
                final double availWidth = math.max(60.0, totalWidth - totalGaps);
                final double expandedDecodeWidth = (availWidth * maxShare)
                    .clamp(120.0, 560.0);

                _ensureSlotCache(
                  theme: theme,
                  expandedDecodeWidth: expandedDecodeWidth,
                  dpr: widget.dpr,
                );
                final List<_CachedAccordionSlot> slots = _cachedSlots;

                return GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: _handleHorizontalDragStart,
                  onHorizontalDragUpdate: (details) =>
                      _handleHorizontalDragUpdate(details, totalWidth),
                  onHorizontalDragEnd: _handleHorizontalDragEnd,
                  onHorizontalDragCancel: _resetDragState,
                  child: AnimatedBuilder(
                    animation: _springController,
                    builder: (context, _) {
                      final List<double> weights = _currentWeightsSnapshot();
                      double remainingWidth = availWidth;
                      final List<double> slotWidths = List<double>.generate(
                        count,
                        (i) {
                          if (i == count - 1) {
                            return math.max(0.0, remainingWidth);
                          }
                          final double w = (availWidth * weights[i]).clamp(
                            0.0,
                            remainingWidth,
                          );
                          remainingWidth -= w;
                          return w;
                        },
                        growable: false,
                      );
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: List<Widget>.generate(count, (index) {
                          final _CachedAccordionSlot slot = slots[index];
                          final LibraryPhotoEntry entry = slot.entry;
                          final bool isActive = index == _activeIndex;
                          final double slotWidth = slotWidths[index];
                          final double leftGap = index == 0
                              ? 0.0
                              : _slotGap * 0.5;
                          final double rightGap = index == count - 1
                              ? 0.0
                              : _slotGap * 0.5;
                          final double hitWidth =
                              slotWidth + leftGap + rightGap;
                          final double weightRatio = count <= 1
                              ? 1.0
                              : ((weights[index] - minShare) / shareSpan).clamp(
                                  0.0,
                                  1.0,
                                );
                          final double captionReveal = slotWidth >= 78.0
                              ? ((weightRatio - 0.52) / 0.48).clamp(0.0, 1.0)
                              : 0.0;

                          return SizedBox(
                            width: hitWidth,
                            height: widget.height,
                            child: Semantics(
                              button: true,
                              selected: isActive,
                              expanded: isActive,
                              excludeSemantics: true,
                              label: count == 1
                                  ? '${slot.semanticTitle}，轻点查看大图'
                                  : (isActive
                                        ? '已展开 ${slot.semanticTitle}，再次轻点查看大图'
                                        : '轻点展开 ${slot.semanticTitle} 照片'),
                              child: GestureDetector(
                                key: ValueKey<String>(
                                  'moments_day_strip_photo_${entry.photo.id}',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onTap: () => _handleSlotTap(index),
                                child: Padding(
                                  padding: EdgeInsets.only(
                                    left: leftGap,
                                    right: rightGap,
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(radius),
                                    child: ColoredBox(
                                      color: theme.surfaceSecondary,
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: <Widget>[
                                          slot.imageTree,
                                          if (entry.photo.isMotion &&
                                              isActive &&
                                              slotWidth >= 76.0)
                                            Positioned(
                                              right: 8,
                                              top: 8,
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 5.5,
                                                      vertical: 2,
                                                    ),
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                  color: const Color(0x99161412),
                                                ),
                                                child: const Text(
                                                  'LIVE',
                                                  style: TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 8.8,
                                                    fontWeight: FontWeight.w600,
                                                    letterSpacing: 0.4,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          if (slot.focusCaption.isNotEmpty &&
                                              captionReveal > 0.01)
                                            Positioned(
                                              left: 0,
                                              right: 0,
                                              bottom: 0,
                                              height: math.min(
                                                widget.height * 0.52,
                                                74.0,
                                              ),
                                              child: IgnorePointer(
                                                child: DecoratedBox(
                                                  decoration: BoxDecoration(
                                                    gradient: LinearGradient(
                                                      begin:
                                                          Alignment.topCenter,
                                                      end:
                                                          Alignment.bottomCenter,
                                                      stops: const <double>[
                                                        0.0,
                                                        0.42,
                                                        1.0,
                                                      ],
                                                      colors: <Color>[
                                                        const Color(0x00000000),
                                                        Colors.black.withValues(
                                                          alpha:
                                                              0.56 *
                                                              captionReveal,
                                                        ),
                                                        Colors.black.withValues(
                                                          alpha:
                                                              0.74 *
                                                              captionReveal,
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  child: Align(
                                                    alignment:
                                                        Alignment.bottomLeft,
                                                    child: Padding(
                                                      padding:
                                                          const EdgeInsets.fromLTRB(
                                                            10,
                                                            0,
                                                            10,
                                                            9,
                                                          ),
                                                      child: Text(
                                                        slot.focusCaption,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style:
                                                            ThemeTypography.metaStyle(
                                                              color: Colors
                                                                  .white
                                                                  .withValues(
                                                                    alpha:
                                                                        captionReveal,
                                                                  ),
                                                              fontSize: 11.4,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w500,
                                                            ).copyWith(
                                                              fontFeatures:
                                                                  ThemeTypography
                                                                      .tabularFigures,
                                                            ),
                                                      ),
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
                              ),
                            ),
                          );
                        }, growable: false),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
