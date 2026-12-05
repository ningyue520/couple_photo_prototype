import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/haptics_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';

/// 按日时间流右侧秒跳月份滑块的单个月份锚点（O(1) 预计算偏移）。
@immutable
class TimelineScrubberStop {
  const TimelineScrubberStop({
    required this.monthKey,
    required this.displayLabel,
    required this.estimatedOffset,
    required this.fraction,
  });

  /// 如 `'2025.08'`
  final String monthKey;

  /// 如 `'2025 · 08'`
  final String displayLabel;

  /// 该月首组在纵向滚动视图中的预估像素偏移。
  final double estimatedOffset;

  /// 该月在全部列表中的归一化位置 `[0.0, 1.0]`。
  final double fraction;
}

/// 照片墙按日模式右侧极细秒跳月份滑块（V9.0-M3 `N1`）：
/// - 仅在照片总数 `>= 24` 且处于按日模式时启用；
/// - 纵向滚动时柔和淡入，静止 1.4s 后自动淡出（`dispose` 安全取消定时器）；
/// - 按住右侧极细抓手上下拖动时旁侧浮出等宽纯色年月胶囊，每次跨月轻触震动，O(1) 精准直跳。
class TimelineFastScrubber extends StatefulWidget {
  const TimelineFastScrubber({
    super.key,
    required this.theme,
    required this.scrollController,
    required this.stops,
    required this.totalPhotoCount,
    this.enabled = true,
    this.topInset = 10.0,
    this.bottomInset = 108.0,
    this.onJumpToStop,
  });

  static const int minPhotoThreshold = 24;
  static const Duration autoFadeDelay = Duration(milliseconds: 1400);

  final AdaptivePhotoTheme theme;
  final ScrollController scrollController;
  final List<TimelineScrubberStop> stops;
  final int totalPhotoCount;
  final bool enabled;
  final double topInset;
  final double bottomInset;
  final ValueChanged<TimelineScrubberStop>? onJumpToStop;

  @override
  State<TimelineFastScrubber> createState() => _TimelineFastScrubberState();
}

class _TimelineFastScrubberState extends State<TimelineFastScrubber> {
  static const double _handleHeight = 42.0;

  Timer? _hideTimer;
  bool _visible = false;
  bool _dragging = false;
  double _thumbProgress = 0.0;
  String? _activeMonthKey;
  String _activeLabel = '';

  bool get _isActive =>
      widget.enabled &&
      widget.totalPhotoCount >= TimelineFastScrubber.minPhotoThreshold &&
      widget.stops.isNotEmpty;

  @override
  void initState() {
    super.initState();
    widget.scrollController.addListener(_onHostScroll);
    if (widget.stops.isNotEmpty) {
      _activeMonthKey = widget.stops.first.monthKey;
      _activeLabel = widget.stops.first.displayLabel;
    }
  }

  @override
  void didUpdateWidget(covariant TimelineFastScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController.removeListener(_onHostScroll);
      widget.scrollController.addListener(_onHostScroll);
    }
    if (!_isActive && (_visible || _dragging)) {
      _hideTimer?.cancel();
      _hideTimer = null;
      _visible = false;
      _dragging = false;
    } else if (widget.stops.isNotEmpty &&
        (_activeMonthKey == null ||
            !widget.stops.any((s) => s.monthKey == _activeMonthKey))) {
      _activeMonthKey = widget.stops.first.monthKey;
      _activeLabel = widget.stops.first.displayLabel;
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _hideTimer = null;
    widget.scrollController.removeListener(_onHostScroll);
    super.dispose();
  }

  void _scheduleAutoHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(TimelineFastScrubber.autoFadeDelay, () {
      _hideTimer = null;
      if (!mounted || _dragging) return;
      if (_visible) {
        setState(() => _visible = false);
      }
    });
  }

  void _onHostScroll() {
    if (!mounted || !_isActive || _dragging) return;
    if (!widget.scrollController.hasClients ||
        widget.scrollController.positions.length != 1) {
      return;
    }
    final pos = widget.scrollController.position;
    final maxExtent = pos.maxScrollExtent;
    final progress = maxExtent <= 0.5
        ? 0.0
        : (pos.pixels / maxExtent).clamp(0.0, 1.0);
    final stop = _stopForScrollPixels(pos.pixels, progress);
    final bool needsUpdate =
        !_visible ||
        (progress - _thumbProgress).abs() > 0.008 ||
        stop.monthKey != _activeMonthKey;
    _thumbProgress = progress;
    _activeMonthKey = stop.monthKey;
    _activeLabel = stop.displayLabel;
    if (needsUpdate) {
      setState(() => _visible = true);
    }
    _scheduleAutoHide();
  }

  TimelineScrubberStop _stopForScrollPixels(double pixels, double progress) {
    final stops = widget.stops;
    if (stops.length == 1) return stops.first;
    // 二分查找最后一个 estimatedOffset <= pixels + 18 的月份节点，O(log M)
    int lo = 0;
    int hi = stops.length - 1;
    int best = 0;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (stops[mid].estimatedOffset <= pixels + 18.0) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (pixels <= 2.0 && progress <= 0.01) {
      return stops.first;
    }
    return stops[best];
  }

  TimelineScrubberStop _stopForTrackProgress(double t) {
    final stops = widget.stops;
    if (stops.length == 1) return stops.first;
    final clamped = t.clamp(0.0, 1.0);
    // 结合预计算 fraction 找到最贴合当前触控比例的月份，保证每段月份都可被平滑命中
    int lo = 0;
    int hi = stops.length - 1;
    int best = 0;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (stops[mid].fraction <= clamped + 0.0001) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return stops[best];
  }

  void _scrubToLocalDy(double localDy, double trackHeight) {
    if (!_isActive) return;
    final usable = math.max(1.0, trackHeight - _handleHeight);
    final t = ((localDy - _handleHeight * 0.5) / usable).clamp(0.0, 1.0);
    final stop = _stopForTrackProgress(t);
    final bool monthChanged = _activeMonthKey != stop.monthKey;

    if (monthChanged) {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    }

    setState(() {
      _dragging = true;
      _visible = true;
      _thumbProgress = t;
      _activeMonthKey = stop.monthKey;
      _activeLabel = stop.displayLabel;
    });

    if (widget.scrollController.hasClients &&
        widget.scrollController.positions.length == 1) {
      final pos = widget.scrollController.position;
      final maxExtent = pos.maxScrollExtent;
      if (maxExtent > 0.0) {
        final double lastEst = widget.stops.last.estimatedOffset;
        final double rawTarget = lastEst > 1.0
            ? stop.estimatedOffset
            : (t * maxExtent);
        final double clampedTarget = rawTarget.clamp(0.0, maxExtent);
        widget.scrollController.jumpTo(clampedTarget);
      }
    }
    widget.onJumpToStop?.call(stop);
  }

  void _endDrag() {
    if (!mounted) return;
    if (_dragging) {
      setState(() => _dragging = false);
    }
    _scheduleAutoHide();
  }

  @override
  Widget build(BuildContext context) {
    if (!_isActive) return const SizedBox.shrink();

    final theme = widget.theme;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final fadeDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 180);

    return Positioned(
      top: widget.topInset,
      bottom: widget.bottomInset,
      right: 0,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final trackHeight = constraints.maxHeight;
          if (trackHeight <= _handleHeight + 8.0) {
            return const SizedBox.shrink();
          }
          final usable = math.max(1.0, trackHeight - _handleHeight);
          final thumbTop = (_thumbProgress.clamp(0.0, 1.0) * usable);

          return SizedBox(
            width: _dragging ? 148.0 : 28.0,
            height: trackHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                // 拖动时在抓手左侧柔和浮现的纯色等宽年月胶囊
                if (_dragging && _activeLabel.isNotEmpty)
                  Positioned(
                    right: 26,
                    top: (thumbTop + _handleHeight * 0.5 - 16.0).clamp(
                      0.0,
                      math.max(0.0, trackHeight - 32.0),
                    ),
                    child: IgnorePointer(
                      child: Container(
                        key: const Key('timeline_fast_scrubber_pill'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.paperFrameBg,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: 0.6,
                          ),
                          boxShadow: theme.opticalCardShadows(compact: true),
                        ),
                        child: Text(
                          _activeLabel,
                          maxLines: 1,
                          softWrap: false,
                          style: ThemeTypography.monoMetaStyle(
                            color: theme.textPrimary,
                            fontSize: 12.0,
                            letterSpacing: 0.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),

                // 右缘极细触控与拖拽轨
                Positioned(
                  top: 0,
                  bottom: 0,
                  right: 0,
                  width: 28,
                  child: Semantics(
                    label: '按月份快速跳转',
                    slider: true,
                    value: _activeLabel,
                    child: GestureDetector(
                      key: const Key('timeline_fast_scrubber'),
                      behavior: HitTestBehavior.translucent,
                      onVerticalDragStart: (details) {
                        _hideTimer?.cancel();
                        _scrubToLocalDy(details.localPosition.dy, trackHeight);
                      },
                      onVerticalDragUpdate: (details) {
                        _scrubToLocalDy(details.localPosition.dy, trackHeight);
                      },
                      onVerticalDragEnd: (_) => _endDrag(),
                      onVerticalDragCancel: _endDrag,
                      child: AnimatedOpacity(
                        opacity: (_visible || _dragging) ? 1.0 : 0.0,
                        duration: fadeDuration,
                        curve: Curves.easeOutCubic,
                        child: Stack(
                          children: <Widget>[
                            // 极微细轨道线（拖动时浮现，静止隐藏保持画面极净）
                            if (_dragging)
                              Positioned(
                                right: 7.5,
                                top: 8,
                                bottom: 8,
                                width: 1.0,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: theme.dividerColor.withValues(
                                      alpha: 0.55,
                                    ),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                ),
                              ),
                            // 极细圆角纯色抓手
                            Positioned(
                              right: 4,
                              top: thumbTop,
                              child: AnimatedContainer(
                                key: const Key('timeline_fast_scrubber_handle'),
                                duration: reduceMotion
                                    ? Duration.zero
                                    : const Duration(milliseconds: 140),
                                width: _dragging ? 8.0 : 5.0,
                                height: _handleHeight,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: _dragging
                                      ? theme.accent
                                      : theme.textSecondary.withValues(
                                          alpha: theme.isLight ? 0.45 : 0.55,
                                        ),
                                  border: Border.all(
                                    color: theme.paperFrameBg.withValues(
                                      alpha: 0.85,
                                    ),
                                    width: 0.6,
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
              ],
            ),
          );
        },
      ),
    );
  }
}
