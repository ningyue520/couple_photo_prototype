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
/// - 常规端最多展示 5 张同日精选照片，超窄屏（`<= 345dp`）最多展示 4 张以保障非焦点窄条
///   宽度 `>= 36dp` 舒适可点；默认展开居中项 `(count - 1) ~/ 2`（切换日期时自动重置）；
/// - 轻点非焦点窄条或左右水平滑扫横栏（按累积位移/速度向相邻项 `-1 / +1` 平滑切换，
///   左滑下一张、右滑上一张，零反向跳焦），经弹簧 `SpringSimulation(1, 360, 30)` 驱动
///   整排宽度联动缩放，整排总宽恒定零抖动；`reduceMotion` 下瞬切无过冲；
/// - 再次点击已展开的焦点项回调 [onOpenPhotoIndex] 进入看图页；
/// - 零实时高斯模糊、零外描边、零 `AnimatedOpacity` 离屏 `saveLayer`，仅按当前槽位展开进度
///   直接线性插值底部暗渐变与说明文字 alpha；
/// - 可见条目的 `ImageProvider` 与 `RepaintBoundary(Image)` 子树在动画外按稳定展开宽缓存，
///   120Hz 展开过程不重复触发解码路由查询。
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

  /// 单排最大可见张数（默认 5；超窄屏 `<= 345dp` 自动封顶 4 张以保证窄条可点）。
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

class _ElasticPhotoAccordionState extends State<ElasticPhotoAccordion>
    with SingleTickerProviderStateMixin {
  static const double _slotGap = 6.0;
  static const double _narrowScreenBreakpoint = 345.0;
  static const double _flingVelocityThreshold = 260.0;
  static const SpringDescription _accordionSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 30.0,
  );

  late final AnimationController _springController;
  late int _activeIndex;
  late List<double> _fromWeights;
  late List<double> _targetWeights;

  bool _isNarrowScreen = false;
  int _effectiveMaxVisible = 5;
  List<LibraryPhotoEntry> _visibleEntries = const <LibraryPhotoEntry>[];

  // 动画外缓存的静图子树，避免 120Hz 每帧重复调用 PhotoImageProviders.stillForTier
  String _slotCacheSignature = '';
  List<_CachedAccordionSlot> _cachedSlots = const <_CachedAccordionSlot>[];

  // 累积位移手势状态（左滑 +1、右滑 -1，彻底消除均分绝对坐标反向跳焦）
  double _dragAccumulatedDx = 0.0;
  bool _dragExceededSlop = false;
  bool _dragTriggeredStep = false;

  static double _expandedWeightForCount(
    int count, {
    required bool narrowScreen,
  }) {
    if (narrowScreen) {
      return switch (count) {
        <= 1 => 1.0,
        2 => 2.1,
        3 => 2.8,
        _ => 3.1,
      };
    }
    return switch (count) {
      <= 1 => 1.0,
      2 => 2.2,
      3 => 3.2,
      4 => 3.7,
      _ => 4.3,
    };
  }

  static List<double> _buildNormalizedWeights(
    int count,
    int activeIndex, {
    required bool narrowScreen,
  }) {
    if (count <= 0) return const <double>[];
    final int safeActive = activeIndex.clamp(0, count - 1);
    final double expandedW = _expandedWeightForCount(
      count,
      narrowScreen: narrowScreen,
    );
    final double total = expandedW + (count - 1);
    return List<double>.generate(
      count,
      (i) => (i == safeActive ? expandedW : 1.0) / total,
      growable: false,
    );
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

  void _syncVisibleEntries({required bool resetIfCountChanged}) {
    final int oldCount = _visibleEntries.length;
    final int limit = math.max(1, _effectiveMaxVisible);
    if (widget.entries.length <= limit) {
      _visibleEntries = List<LibraryPhotoEntry>.unmodifiable(widget.entries);
    } else {
      _visibleEntries = List<LibraryPhotoEntry>.unmodifiable(
        widget.entries.sublist(0, limit),
      );
    }
    if (resetIfCountChanged && oldCount != _visibleEntries.length) {
      _resetForSelection();
    }
  }

  void _resetForSelection() {
    final int count = _visibleEntries.length;
    _activeIndex = count > 0 ? (count - 1) ~/ 2 : 0;
    final List<double> weights = _buildNormalizedWeights(
      count,
      _activeIndex,
      narrowScreen: _isNarrowScreen,
    );
    _fromWeights = weights;
    _targetWeights = weights;
    _springController.stop();
    _springController.value = 1.0;
  }

  void _resetDragState() {
    _dragAccumulatedDx = 0.0;
    _dragExceededSlop = false;
    _dragTriggeredStep = false;
  }

  @override
  void initState() {
    super.initState();
    _springController = AnimationController.unbounded(
      vsync: this,
      value: 1.0,
    );
    _effectiveMaxVisible = widget.maxVisibleCount.clamp(1, 5);
    _syncVisibleEntries(resetIfCountChanged: false);
    _resetForSelection();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final bool nextNarrow = screenWidth <= _narrowScreenBreakpoint;
    final int nextMaxVisible = math.min(
      widget.maxVisibleCount.clamp(1, 5),
      nextNarrow ? 4 : 5,
    );
    if (nextNarrow != _isNarrowScreen ||
        nextMaxVisible != _effectiveMaxVisible) {
      final int prevCount = _visibleEntries.length;
      _isNarrowScreen = nextNarrow;
      _effectiveMaxVisible = nextMaxVisible;
      _syncVisibleEntries(resetIfCountChanged: false);
      if (prevCount != _visibleEntries.length) {
        _resetForSelection();
      } else {
        final List<double> weights = _buildNormalizedWeights(
          _visibleEntries.length,
          _activeIndex,
          narrowScreen: _isNarrowScreen,
        );
        _fromWeights = weights;
        _targetWeights = weights;
        _springController.stop();
        _springController.value = 1.0;
      }
      _slotCacheSignature = '';
    }
  }

  @override
  void didUpdateWidget(covariant ElasticPhotoAccordion oldWidget) {
    super.didUpdateWidget(oldWidget);
    final int nextMaxVisible = math.min(
      widget.maxVisibleCount.clamp(1, 5),
      _isNarrowScreen ? 4 : 5,
    );
    final bool maxChanged = nextMaxVisible != _effectiveMaxVisible;
    final bool entriesChanged = !identical(oldWidget.entries, widget.entries) ||
        oldWidget.entries.length != widget.entries.length;
    if (maxChanged || entriesChanged) {
      final int oldCount = _visibleEntries.length;
      _effectiveMaxVisible = nextMaxVisible;
      _syncVisibleEntries(resetIfCountChanged: false);
      _slotCacheSignature = '';
      if (oldWidget.selectedKey != widget.selectedKey ||
          oldCount != _visibleEntries.length) {
        _resetForSelection();
      }
    } else if (oldWidget.selectedKey != widget.selectedKey) {
      _resetForSelection();
    }
  }

  @override
  void dispose() {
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

    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final List<double> nextTarget = _buildNormalizedWeights(
      count,
      clamped,
      narrowScreen: _isNarrowScreen,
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

    // 向左滑（dx < 0）切换下一张（+1）；向右滑（dx > 0）切换上一张（-1）
    while (_dragAccumulatedDx <= -stepThreshold) {
      if (_activeIndex + 1 < count) {
        _selectIndex(
          _activeIndex + 1,
          haptic: true,
          initialVelocity: stepVelocity,
        );
        _dragTriggeredStep = true;
        _dragAccumulatedDx += stepThreshold;
      } else {
        _dragAccumulatedDx = 0.0;
        break;
      }
    }
    while (_dragAccumulatedDx >= stepThreshold) {
      if (_activeIndex - 1 >= 0) {
        _selectIndex(
          _activeIndex - 1,
          haptic: true,
          initialVelocity: stepVelocity,
        );
        _dragTriggeredStep = true;
        _dragAccumulatedDx -= stepThreshold;
      } else {
        _dragAccumulatedDx = 0.0;
        break;
      }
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
    final StringBuffer sig = StringBuffer()
      ..write(widget.selectedKey)
      ..write('|')
      ..write(decodeBucket)
      ..write('|')
      ..write(dprBucket)
      ..write('|')
      ..write(theme.surfaceSecondary.toARGB32())
      ..write('|')
      ..write(theme.textSecondary.toARGB32());
    for (final LibraryPhotoEntry entry in _visibleEntries) {
      sig
        ..write('|')
        ..write(entry.photo.id)
        ..write(':')
        ..write(entry.photo.assetPath)
        ..write(':')
        ..write(entry.photo.sha256 ?? '')
        ..write(':')
        ..write(entry.photo.caption)
        ..write(':')
        ..write(entry.photo.timeLabel)
        ..write(':')
        ..write(entry.photo.location);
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
        final Widget imageTree = RepaintBoundary(
          child: Image(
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
                  color: theme.textSecondary.withValues(alpha: 0.65),
                ),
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
    final List<LibraryPhotoEntry> items = _visibleEntries;
    if (items.isEmpty) return const SizedBox.shrink();

    final AdaptivePhotoTheme theme = widget.theme;
    final double radius = theme.pack.photoRadius.clamp(12.0, 14.0);
    final int count = items.length;
    final double totalGaps = (count - 1) * _slotGap;
    final double expandedW = _expandedWeightForCount(
      count,
      narrowScreen: _isNarrowScreen,
    );
    final double totalWeight = expandedW + (count - 1);
    final double minShare = count <= 1 ? 1.0 : 1.0 / totalWeight;
    final double maxShare = count <= 1 ? 1.0 : expandedW / totalWeight;
    final double shareSpan = math.max(0.001, maxShare - minShare);

    return RepaintBoundary(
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
              final double availWidth = math.max(60.0, totalWidth - totalGaps);
              final double expandedDecodeWidth = (availWidth * maxShare).clamp(
                120.0,
                560.0,
              );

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
                        final double weightRatio = count <= 1
                            ? 1.0
                            : ((weights[index] - minShare) / shareSpan).clamp(
                                0.0,
                                1.0,
                              );
                        final double captionReveal = slotWidth >= 78.0
                            ? ((weightRatio - 0.52) / 0.48).clamp(0.0, 1.0)
                            : 0.0;

                        return Padding(
                          padding: EdgeInsets.only(
                            left: index == 0 ? 0.0 : _slotGap,
                          ),
                          child: SizedBox(
                            width: slotWidth,
                            height: widget.height,
                            child: Semantics(
                              button: true,
                              selected: isActive,
                              label: isActive
                                  ? '已展开 ${slot.semanticTitle}，再次轻点查看大图'
                                  : '轻点展开 ${slot.semanticTitle} 照片',
                              child: GestureDetector(
                                key: ValueKey<String>(
                                  'moments_day_strip_photo_${entry.photo.id}',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onTap: () => _handleSlotTap(index),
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
                                              widget.height * 0.44,
                                              68.0,
                                            ),
                                            child: IgnorePointer(
                                              child: DecoratedBox(
                                                decoration: BoxDecoration(
                                                  gradient: LinearGradient(
                                                    begin: Alignment.topCenter,
                                                    end: Alignment.bottomCenter,
                                                    colors: <Color>[
                                                      const Color(0x00000000),
                                                      Colors.black.withValues(
                                                        alpha:
                                                            0.60 *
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
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style:
                                                          ThemeTypography.metaStyle(
                                                            color: Colors.white
                                                                .withValues(
                                                                  alpha:
                                                                      captionReveal,
                                                                ),
                                                            fontSize: 11.4,
                                                            fontWeight:
                                                                FontWeight.w500,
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
    );
  }
}
