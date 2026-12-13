import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/haptics_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/timeline_virtual_index.dart';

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
    this.sectionIndex,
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
  final TimelineSectionOffsetIndex? sectionIndex;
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
  bool _hadScrollWhileTimerPending = false;
  bool _visible = false;
  bool _dragging = false;
  double _thumbProgress = 0.0;
  double? _lastJumpedPixels;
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

  void _scheduleAutoHide({bool forceReset = false}) {
    if (forceReset) {
      _hideTimer?.cancel();
      _hideTimer = null;
      _hadScrollWhileTimerPending = false;
    } else if (_hideTimer != null) {
      // 120Hz 连续滚动期间仅标记活跃，避免每帧销毁并新建 Timer 对象。
      _hadScrollWhileTimerPending = true;
      return;
    }
    _hadScrollWhileTimerPending = false;
    _hideTimer = Timer(TimelineFastScrubber.autoFadeDelay, _onAutoHideTimerFired);
  }

  void _onAutoHideTimerFired() {
    _hideTimer = null;
    if (!mounted || _dragging) return;
    if (_hadScrollWhileTimerPending) {
      _hadScrollWhileTimerPending = false;
      _hideTimer = Timer(
        TimelineFastScrubber.autoFadeDelay,
        _onAutoHideTimerFired,
      );
      return;
    }
    if (_visible) {
      setState(() => _visible = false);
    }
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
    if (pixels <= 2.0 && progress <= 0.01) {
      return stops.first;
    }
    final index = widget.sectionIndex;
    if (index != null && index.sectionCount > 0) {
      final secIdx = index.sectionIndexForOffset(pixels + 18.0);
      final monthKey = index.sections[secIdx].monthKey;
      for (final stop in stops) {
        if (stop.monthKey == monthKey) {
          return stop;
        }
      }
    }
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

  void _scrubToLocalDy(
    double localDy,
    double trackHeight, {
    bool isStart = false,
  }) {
    if (!_isActive) return;
    final usable = math.max(1.0, trackHeight - _handleHeight);
    final t = ((localDy - _handleHeight * 0.5) / usable).clamp(0.0, 1.0);

    double? targetPixels;
    double maxExtent = 0.0;
    if (widget.scrollController.hasClients &&
        widget.scrollController.positions.length == 1) {
      final pos = widget.scrollController.position;
      maxExtent = pos.maxScrollExtent;
      if (maxExtent > 0.0) {
        targetPixels = (t * maxExtent).clamp(0.0, maxExtent);
      }
    }

    // 按连续滚动位置反推当前月份气泡；保证 t=0 到顶、t=1 直达 maxScrollExtent 底部不卡阶梯。
    final TimelineScrubberStop stop;
    if (targetPixels != null &&
        maxExtent > 0.5 &&
        widget.stops.last.estimatedOffset <= maxExtent + 1.0) {
      stop = _stopForScrollPixels(targetPixels, t);
    } else {
      stop = _stopForTrackProgress(t);
    }

    final bool monthChanged = _activeMonthKey != stop.monthKey;
    final bool needsPixelJump =
        targetPixels != null &&
        (_lastJumpedPixels == null ||
            (targetPixels - _lastJumpedPixels!).abs() >= 0.5);
    final bool needsUiUpdate =
        isStart ||
        !_dragging ||
        !_visible ||
        monthChanged ||
        (t - _thumbProgress).abs() >= 0.002;

    if (monthChanged) {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    }

    if (needsUiUpdate) {
      setState(() {
        _dragging = true;
        _visible = true;
        _thumbProgress = t;
        _activeMonthKey = stop.monthKey;
        _activeLabel = stop.displayLabel;
      });
    }

    if (needsPixelJump) {
      _lastJumpedPixels = targetPixels;
      widget.scrollController.jumpTo(targetPixels);
    }
    if (isStart || monthChanged) {
      final directOffset = widget.sectionIndex?.offsetForMonthKey(
        stop.monthKey,
      );
      if (directOffset != null &&
          widget.scrollController.hasClients &&
          widget.scrollController.positions.length == 1 &&
          maxExtent > 0.0 &&
          (isStart || monthChanged) &&
          widget.onJumpToStop != null) {
        widget.onJumpToStop!(
          TimelineScrubberStop(
            monthKey: stop.monthKey,
            displayLabel: stop.displayLabel,
            estimatedOffset: directOffset.clamp(0.0, maxExtent),
            fraction: stop.fraction,
          ),
        );
      } else {
        widget.onJumpToStop?.call(stop);
      }
    }
  }

  void _endDrag() {
    if (!mounted) return;
    _lastJumpedPixels = null;
    if (_dragging) {
      setState(() => _dragging = false);
    }
    _scheduleAutoHide(forceReset: true);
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
          final double clampedScale = MediaQuery.textScalerOf(context)
              .scale(1.0)
              .clamp(1.0, 1.3);
          final double estPillHeight = 24.0 + 12.0 * clampedScale;
          final bool interactive = _visible || _dragging;

          return SizedBox(
            width: 28.0,
            height: trackHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                // 拖动时在抓手左侧柔和浮现的自适应宽度等宽年月胶囊（防大字号贴边裁切）
                if (_dragging && _activeLabel.isNotEmpty)
                  Positioned(
                    right: 28,
                    top: (thumbTop + _handleHeight * 0.5 - estPillHeight * 0.5)
                        .clamp(
                          0.0,
                          math.max(0.0, trackHeight - estPillHeight),
                        ),
                    child: IgnorePointer(
                      child: MediaQuery.withClampedTextScaling(
                        maxScaleFactor: 1.3,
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
                              width: theme.cardBorderWidth,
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
                  ),

                // 右缘极细触控与拖拽轨：隐藏态彻底释放触控，绝不劫持用户右手沿右缘正常滑动照片墙
                Positioned(
                  top: 0,
                  bottom: 0,
                  right: 0,
                  width: 28,
                  child: IgnorePointer(
                    ignoring: !interactive,
                    child: Semantics(
                      label: '按月份快速跳转',
                      slider: true,
                      value: _activeLabel,
                      child: GestureDetector(
                        key: const Key('timeline_fast_scrubber'),
                        behavior: HitTestBehavior.translucent,
                        onVerticalDragStart: interactive
                            ? (details) {
                                _hideTimer?.cancel();
                                _hideTimer = null;
                                _hadScrollWhileTimerPending = false;
                                _lastJumpedPixels = null;
                                _scrubToLocalDy(
                                  details.localPosition.dy,
                                  trackHeight,
                                  isStart: true,
                                );
                              }
                            : null,
                        onVerticalDragUpdate: interactive
                            ? (details) {
                                _scrubToLocalDy(
                                  details.localPosition.dy,
                                  trackHeight,
                                );
                              }
                            : null,
                        onVerticalDragEnd: interactive
                            ? (_) => _endDrag()
                            : null,
                        onVerticalDragCancel: interactive ? _endDrag : null,
                        child: AnimatedOpacity(
                          opacity: interactive ? 1.0 : 0.0,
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
                                      width: theme.cardBorderWidth,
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
              ],
            ),
          );
        },
      ),
    );
  }
}
