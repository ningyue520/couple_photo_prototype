import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/render_perf_governor.dart';
import 'glass_toast.dart';
import 'spring_pressable.dart';

/// 同屏上半屏飘屏安全带几何快照（纯数据结构，便于跨端与矮横屏单测确定性校验）。
@immutable
class CoViewDanmakuBandGeometry {
  const CoViewDanmakuBandGeometry({
    required this.bandTop,
    required this.bandBottom,
    required this.trackCount,
    required this.trackHeight,
    required this.trackSpacing,
    required this.speedDpPerSec,
  });

  final double bandTop;
  final double bandBottom;
  final int trackCount;
  final double trackHeight;
  final double trackSpacing;
  final double speedDpPerSec;

  double trackTop(int trackIndex) =>
      bandTop + trackIndex * (trackHeight + trackSpacing);
}

/// 纯函数计算上半屏弹幕安全带（严格控制在视口 10%~38% 上半区，避让顶栏与激活态贴批注条）。
CoViewDanmakuBandGeometry computeCoViewDanmakuBandGeometry({
  required Size viewport,
  double topSafeInset = 0.0,
  bool avoidTopPinBanner = false,
}) {
  final double vw =
      viewport.width.isFinite && viewport.width > 0 ? viewport.width : 390.0;
  final double vh =
      viewport.height.isFinite && viewport.height > 0 ? viewport.height : 844.0;
  final double safeTop =
      topSafeInset.isFinite && topSafeInset > 0 ? topSafeInset : 0.0;

  final double speed = (vw / 5.4).clamp(62.0, 125.0);
  final double bandMinTop = vh * 0.10;
  final double bandMaxBottom = vh * 0.38;
  final double pinOffset = avoidTopPinBanner ? 40.0 : 0.0;

  final double baseMinTop = math.max(safeTop + 6.0, bandMinTop);
  final double minTopWithPinBanner = baseMinTop + pinOffset;
  double top = math.max(safeTop + 10.0, bandMinTop) + pinOffset;
  final bool compactVertical = vh < 500.0;
  double trackHeight = compactVertical ? 32.0 : 34.0;
  double trackSpacing = compactVertical ? 6.0 : 8.0;

  double availableH = bandMaxBottom - top;
  // 若高度较紧，略微收敛间距并严守 minTopWithPinBanner，宁缩为 1 轨也绝不盖住顶部贴批注提示条
  if (availableH < trackHeight * 2 + trackSpacing &&
      top > minTopWithPinBanner) {
    top = math.max(
      minTopWithPinBanner,
      bandMaxBottom - (trackHeight * 2 + trackSpacing),
    );
    availableH = bandMaxBottom - top;
  }

  int trackCount;
  if (compactVertical) {
    trackCount = availableH >= trackHeight * 2 + trackSpacing ? 2 : 1;
  } else if (availableH >= trackHeight * 3 + trackSpacing * 2) {
    trackCount = 3;
  } else if (availableH >= trackHeight * 2 + trackSpacing) {
    trackCount = 2;
  } else {
    trackHeight = 32.0;
    trackSpacing = 6.0;
    trackCount = availableH >= trackHeight * 2 + trackSpacing ? 2 : 1;
  }

  final double totalH =
      trackCount * trackHeight + math.max(0, trackCount - 1) * trackSpacing;
  return CoViewDanmakuBandGeometry(
    bandTop: top,
    bandBottom: top + totalH,
    trackCount: trackCount,
    trackHeight: trackHeight,
    trackSpacing: trackSpacing,
    speedDpPerSec: speed,
  );
}

/// 纯函数判定指定轨道是否满足尾间距 >= 24dp 的安全入轨条件。
bool isDanmakuTrackClear({
  required int nowMs,
  required int lastEmittedAtMs,
  required double lastEstimatedWidth,
  required double speedDpPerSec,
  double minTailGap = 24.0,
}) {
  if (lastEmittedAtMs <= 0 || lastEstimatedWidth <= 0) return true;
  final double elapsedSec = math.max(0.0, (nowMs - lastEmittedAtMs) / 1000.0);
  return elapsedSec * speedDpPerSec >= lastEstimatedWidth + minTailGap;
}

class _TrackScheduleState {
  int lastEmittedAtMs = 0;
  double lastWidth = 0.0;
  double lastSpeed = 72.0;
}

class _FlyingDanmakuEntry {
  _FlyingDanmakuEntry({
    required this.danmaku,
    required this.trackIndex,
    required this.estimatedWidth,
    required this.startX,
    required this.endX,
    required this.controller,
    required this.opacityAnimation,
    required this.isMine,
    required this.reducedMotionStatic,
  });

  final CoViewDanmaku danmaku;
  final int trackIndex;
  final double estimatedWidth;
  final double startX;
  final double endX;
  final AnimationController controller;
  final Animation<double> opacityAnimation;
  final bool isMine;
  final bool reducedMotionStatic;
}

/// 同屏上半屏实时飘屏弹幕渲染舞台：
/// - 整层包裹 `IgnorePointer`，绝不干扰照片轻点涟漪、缩放、翻页与下拉退出；
/// - 严格限定在视口 10%~38% 上半屏安全带（激活贴批注模式时自动避让顶部提示条）；
/// - 常规屏 3 轨 / 矮横屏 2 轨，尾间距 >= 24dp 永不追尾，有界排队上限 16 条；
/// - 单条使用 `RepaintBoundary + Transform.translate`（0 移动中 `BackdropFilter` 保 120Hz）；
/// - `reduceMotion` 下优雅降级为上半区居中 3.0s 柔淡驻留。
class CoViewDanmakuStage extends StatefulWidget {
  const CoViewDanmakuStage({
    super.key,
    required this.store,
    required this.theme,
    required this.activePhotoId,
    this.topSafeInset = 0.0,
    this.avoidTopPinBanner = false,
    this.nowMsProvider,
  });

  static const int maxPendingQueueLength = 16;
  static const double minTailGapDp = 24.0;
  static const String heartToken = '♥';

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String activePhotoId;
  final double topSafeInset;
  final bool avoidTopPinBanner;
  final int Function()? nowMsProvider;

  @override
  State<CoViewDanmakuStage> createState() => _CoViewDanmakuStageState();
}

class _CoViewDanmakuStageState extends State<CoViewDanmakuStage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const int _maxSeenIds = 128;
  static const double _maxTextScaleFactor = 1.25;

  final LinkedHashSet<String> _dispatchedIds = LinkedHashSet<String>();
  final ListQueue<CoViewDanmaku> _pendingQueue = ListQueue<CoViewDanmaku>();
  final List<_FlyingDanmakuEntry> _activeEntries = <_FlyingDanmakuEntry>[];
  final List<_TrackScheduleState> _tracks = List<_TrackScheduleState>.generate(
    3,
    (_) => _TrackScheduleState(),
  );

  Timer? _retryDispatchTimer;
  Size _lastViewportSize = Size.zero;
  bool _lastReduceMotion = false;
  TextScaler _lastTextScaler = TextScaler.noScaling;
  bool _isForeground = true;
  int _nextTrackCursor = 0;

  int _nowMs() =>
      widget.nowMsProvider?.call() ?? DateTime.now().millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.store.addListener(_onStoreChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _ingestStoreDanmaku();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool nextForeground = state == AppLifecycleState.resumed;
    if (_isForeground == nextForeground) return;
    _isForeground = nextForeground;
    if (!nextForeground) {
      _retryDispatchTimer?.cancel();
      _retryDispatchTimer = null;
      for (final entry in _activeEntries) {
        if (entry.controller.isAnimating) {
          entry.controller.stop(canceled: false);
        }
      }
    } else {
      for (final entry in _activeEntries) {
        if (!entry.controller.isAnimating &&
            entry.controller.status != AnimationStatus.completed) {
          unawaited(entry.controller.forward());
        }
      }
      if (mounted) {
        _ingestStoreDanmaku();
        _drainQueue();
      }
    }
  }

  @override
  void didUpdateWidget(covariant CoViewDanmakuStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      oldWidget.store.removeListener(_onStoreChanged);
      widget.store.addListener(_onStoreChanged);
      _clearPendingAndActive();
      _ingestStoreDanmaku();
    } else if (oldWidget.activePhotoId != widget.activePhotoId) {
      // 切图时清空尚未发出的旧图排队弹幕，保持画面清爽
      _pendingQueue.removeWhere(
        (item) => !_matchesActivePhoto(item.photoId),
      );
      _ingestStoreDanmaku();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.store.removeListener(_onStoreChanged);
    _retryDispatchTimer?.cancel();
    _retryDispatchTimer = null;
    for (final entry in _activeEntries) {
      entry.controller.dispose();
    }
    _activeEntries.clear();
    _pendingQueue.clear();
    super.dispose();
  }

  void _clearPendingAndActive() {
    _retryDispatchTimer?.cancel();
    _retryDispatchTimer = null;
    _pendingQueue.clear();
    for (final entry in _activeEntries) {
      entry.controller.dispose();
    }
    _activeEntries.clear();
  }

  void _onStoreChanged() {
    if (!mounted) return;
    _ingestStoreDanmaku();
  }

  bool _matchesActivePhoto(String itemPhotoId) {
    final cleanItem = itemPhotoId.trim();
    final cleanActive = widget.activePhotoId.trim();
    if (cleanItem.isEmpty || cleanActive.isEmpty) return true;
    if (cleanItem == cleanActive) return true;
    final cItem = widget.store.mergeEngine.resolveCanonicalPhotoId(cleanItem);
    final cActive = widget.store.mergeEngine.resolveCanonicalPhotoId(
      cleanActive,
    );
    return cItem == cActive;
  }

  void _recordDispatchedId(String id) {
    _dispatchedIds.remove(id);
    _dispatchedIds.add(id);
    while (_dispatchedIds.length > _maxSeenIds) {
      _dispatchedIds.remove(_dispatchedIds.first);
    }
  }

  void _ingestStoreDanmaku() {
    final CoViewState? coState = widget.store.coViewState;
    if (coState == null || coState.activeDanmaku.isEmpty) return;

    // 过期判断严格使用与 store.danmakuLocalAnchorMs 同源的时钟域（coState.updatedAtMs），
    // 彻底避免测试 mock 时钟或系统校时跨时钟域相减误杀新弹幕。
    final int storeClockMs = coState.updatedAtMs;
    bool enqueuedAny = false;
    for (final item in coState.activeDanmaku) {
      final cleanId = item.danmakuId.trim();
      if (cleanId.isEmpty || _dispatchedIds.contains(cleanId)) continue;
      if (!_matchesActivePhoto(item.photoId)) continue;
      final cleanText = CoViewDanmaku.sanitizeText(item.text);
      if (cleanText.isEmpty) continue;

      final int anchorMs = widget.store.danmakuLocalAnchorMs(
        cleanId,
        item.emittedAtMs,
      );
      final int ttl = item.ttlMs > 0 ? item.ttlMs : CoViewDanmaku.defaultTtlMs;
      if (storeClockMs > 0 && storeClockMs - anchorMs >= ttl) {
        _recordDispatchedId(cleanId);
        continue;
      }

      _recordDispatchedId(cleanId);
      while (_pendingQueue.length >= CoViewDanmakuStage.maxPendingQueueLength) {
        _pendingQueue.removeFirst();
      }
      _pendingQueue.addLast(item);
      enqueuedAny = true;
    }

    if (enqueuedAny || _pendingQueue.isNotEmpty) {
      _drainQueue();
    }
  }

  double _measurePillWidth(CoViewDanmaku item, double maxPillWidth) {
    final String trimmed = item.text.trim();
    final bool isHeartOnly =
        trimmed == CoViewDanmakuStage.heartToken ||
        (item.styleTag == 'heart' && trimmed.length <= 2);
    if (isHeartOnly) {
      return 66.0;
    }
    final bool hasHeartPrefix =
        item.styleTag == 'heart' &&
        trimmed != CoViewDanmakuStage.heartToken &&
        trimmed.isNotEmpty;
    final double extraWidth = hasHeartPrefix ? 54.0 : 36.0;
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: trimmed,
        style: ThemeTypography.bodyStyle(
          color: widget.theme.textPrimary,
          fontSize: 12.8,
          fontWeight: FontWeight.w500,
          height: 1.2,
        ),
      ),
      maxLines: 1,
      textDirection: TextDirection.ltr,
      textScaler: _lastTextScaler,
    );
    try {
      painter.layout(maxWidth: math.max(60.0, maxPillWidth - extraWidth));
      final double rawW = painter.width + extraWidth; // 6dp 色点 + 6dp 间距 + 24dp 左右留白(+心形前缀)
      return rawW.clamp(64.0, maxPillWidth);
    } finally {
      painter.dispose();
    }
  }

  Animation<double> _buildOpacityAnimation(
    AnimationController controller, {
    required bool reducedMotionStatic,
  }) {
    if (reducedMotionStatic) {
      // 120ms/3300ms ≈ 3.6% 淡入，末 180ms/3300ms ≈ 5.5% 淡出
      return TweenSequence<double>(<TweenSequenceItem<double>>[
        TweenSequenceItem<double>(
          tween: Tween<double>(begin: 0.0, end: 1.0),
          weight: 3.6,
        ),
        TweenSequenceItem<double>(
          tween: ConstantTween<double>(1.0),
          weight: 90.9,
        ),
        TweenSequenceItem<double>(
          tween: Tween<double>(begin: 1.0, end: 0.0),
          weight: 5.5,
        ),
      ]).animate(controller);
    }
    // 头 8% 柔淡入、尾 12% 柔淡出（纯合成层驱动，无 Opacity 离屏 saveLayer）
    return TweenSequence<double>(<TweenSequenceItem<double>>[
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 0.0,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 8.0,
      ),
      TweenSequenceItem<double>(
        tween: ConstantTween<double>(1.0),
        weight: 80.0,
      ),
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.0,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 12.0,
      ),
    ]).animate(controller);
  }

  void _drainQueue() {
    if (!mounted || !_isForeground || _pendingQueue.isEmpty) return;
    if (_lastViewportSize.isEmpty) return;

    final CoViewDanmakuBandGeometry band = computeCoViewDanmakuBandGeometry(
      viewport: _lastViewportSize,
      topSafeInset: widget.topSafeInset,
      avoidTopPinBanner: widget.avoidTopPinBanner,
    );
    final int nowMs = _nowMs();
    final double maxPillWidth = math.min(_lastViewportSize.width * 0.72, 260.0);

    if (_lastReduceMotion) {
      bool changed = false;
      while (_pendingQueue.isNotEmpty) {
        final item = _pendingQueue.removeFirst();
        // reduceMotion 最多同屏 2 条居中柔淡驻留，新到自动顶替最旧
        while (_activeEntries.length >= 2) {
          final oldest = _activeEntries.removeAt(0);
          oldest.controller.dispose();
        }
        final int slotTrack = _activeEntries.isEmpty
            ? 0
            : (_activeEntries.first.trackIndex == 0 ? 1 : 0);
        final double estW = _measurePillWidth(item, maxPillWidth);
        final AnimationController ctrl = AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 3300), // 120ms 淡入 + 3000ms 驻留 + 180ms 淡出
        );
        final entry = _FlyingDanmakuEntry(
          danmaku: item,
          trackIndex: slotTrack.clamp(0, math.max(0, band.trackCount - 1)),
          estimatedWidth: estW,
          startX: 0,
          endX: 0,
          controller: ctrl,
          opacityAnimation: _buildOpacityAnimation(
            ctrl,
            reducedMotionStatic: true,
          ),
          isMine: item.senderMemberId == widget.store.myMemberId,
          reducedMotionStatic: true,
        );
        _activeEntries.add(entry);
        ctrl.addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            _removeActiveEntry(entry);
          }
        });
        unawaited(ctrl.forward());
        changed = true;
      }
      if (changed && mounted) {
        setState(() {});
      }
      return;
    }

    int? earliestWaitMs;
    bool launchedAny = false;

    while (_pendingQueue.isNotEmpty) {
      int? chosenTrack;
      int? minTrackDelayMs;
      for (int offset = 0; offset < band.trackCount; offset++) {
        final int idx = (_nextTrackCursor + offset) % band.trackCount;
        final _TrackScheduleState track = _tracks[idx];
        final bool clear = isDanmakuTrackClear(
          nowMs: nowMs,
          lastEmittedAtMs: track.lastEmittedAtMs,
          lastEstimatedWidth: track.lastWidth,
          speedDpPerSec: track.lastSpeed,
          minTailGap: CoViewDanmakuStage.minTailGapDp,
        );
        if (clear) {
          chosenTrack = idx;
          break;
        }
        final double neededSec =
            (track.lastWidth + CoViewDanmakuStage.minTailGapDp) /
            math.max(1.0, track.lastSpeed);
        final int readyAtMs =
            track.lastEmittedAtMs + (neededSec * 1000.0).ceil();
        final int waitMs = math.max(32, readyAtMs - nowMs);
        if (minTrackDelayMs == null || waitMs < minTrackDelayMs) {
          minTrackDelayMs = waitMs;
        }
      }

      if (chosenTrack == null) {
        earliestWaitMs = minTrackDelayMs ?? 160;
        break;
      }

      final CoViewDanmaku item = _pendingQueue.removeFirst();
      final double estW = _measurePillWidth(item, maxPillWidth);
      final double startX = _lastViewportSize.width + 12.0;
      final double endX = -(estW + 16.0);
      final double totalDistance = startX - endX;
      final double speed = band.speedDpPerSec;
      final int durationMs =
          ((totalDistance / math.max(1.0, speed)) * 1000.0).round().clamp(
            5200,
            10500,
          );

      final AnimationController ctrl = AnimationController(
        vsync: this,
        duration: Duration(milliseconds: durationMs),
      );
      final entry = _FlyingDanmakuEntry(
        danmaku: item,
        trackIndex: chosenTrack,
        estimatedWidth: estW,
        startX: startX,
        endX: endX,
        controller: ctrl,
        opacityAnimation: _buildOpacityAnimation(
          ctrl,
          reducedMotionStatic: false,
        ),
        isMine: item.senderMemberId == widget.store.myMemberId,
        reducedMotionStatic: false,
      );
      _tracks[chosenTrack]
        ..lastEmittedAtMs = nowMs
        ..lastWidth = estW
        ..lastSpeed = speed;
      _nextTrackCursor = (chosenTrack + 1) % band.trackCount;

      _activeEntries.add(entry);
      ctrl.addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _removeActiveEntry(entry);
        }
      });
      unawaited(ctrl.forward());
      launchedAny = true;
    }

    if (earliestWaitMs != null && _pendingQueue.isNotEmpty) {
      _retryDispatchTimer?.cancel();
      _retryDispatchTimer = Timer(Duration(milliseconds: earliestWaitMs), () {
        if (mounted) {
          _drainQueue();
        }
      });
    }

    if (launchedAny && mounted) {
      setState(() {});
    }
  }

  void _removeActiveEntry(_FlyingDanmakuEntry entry) {
    final bool removed = _activeEntries.remove(entry);
    entry.controller.dispose();
    if (removed && mounted) {
      setState(() {});
      if (_pendingQueue.isNotEmpty) {
        _drainQueue();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final TextScaler clampedScaler = MediaQuery.textScalerOf(
      context,
    ).clamp(maxScaleFactor: _maxTextScaleFactor);
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: _maxTextScaleFactor,
      child: IgnorePointer(
        key: const Key('co_view_danmaku_stage'),
        ignoring: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final Size viewport = constraints.biggest;
            final bool needDrain =
                (_lastViewportSize != viewport ||
                    _lastReduceMotion != reduceMotion ||
                    _lastTextScaler != clampedScaler) &&
                !viewport.isEmpty;
            _lastViewportSize = viewport;
            _lastReduceMotion = reduceMotion;
            _lastTextScaler = clampedScaler;
            if (needDrain) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  _ingestStoreDanmaku();
                  _drainQueue();
                }
              });
            }

            if (viewport.isEmpty || _activeEntries.isEmpty) {
              return const SizedBox.expand();
            }

            final CoViewDanmakuBandGeometry band =
                computeCoViewDanmakuBandGeometry(
                  viewport: viewport,
                  topSafeInset: widget.topSafeInset,
                  avoidTopPinBanner: widget.avoidTopPinBanner,
                );

            return Stack(
              clipBehavior: Clip.hardEdge,
              fit: StackFit.expand,
              children: <Widget>[
                for (final entry in _activeEntries)
                  _buildDanmakuItem(entry, band, viewport),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildDanmakuItem(
    _FlyingDanmakuEntry entry,
    CoViewDanmakuBandGeometry band,
    Size viewport,
  ) {
    final int safeTrack = entry.trackIndex.clamp(
      0,
      math.max(0, band.trackCount - 1),
    );
    final double top = band.trackTop(safeTrack);
    final double maxPillW = math.min(viewport.width * 0.72, 260.0);
    final Color senderDotColor = entry.isMine
        ? widget.theme.warmGoldInk
        : widget.theme.roseInk;

    final Widget pill = _DanmakuCapsulePill(
      danmaku: entry.danmaku,
      theme: widget.theme,
      senderDotColor: senderDotColor,
      maxWidth: maxPillW,
      height: band.trackHeight,
    );

    if (entry.reducedMotionStatic) {
      return Positioned(
        key: ValueKey<String>('danmaku_item_${entry.danmaku.danmakuId}'),
        top: top,
        left: 16,
        right: 16,
        child: Center(
          child: FadeTransition(
            opacity: entry.opacityAnimation,
            child: RepaintBoundary(child: pill),
          ),
        ),
      );
    }

    return Positioned(
      key: ValueKey<String>('danmaku_item_${entry.danmaku.danmakuId}'),
      top: top,
      left: 0,
      child: FadeTransition(
        opacity: entry.opacityAnimation,
        child: AnimatedBuilder(
          animation: entry.controller,
          child: RepaintBoundary(child: pill),
          builder: (context, child) {
            final double t = entry.controller.value.clamp(0.0, 1.0);
            final double dx = ui.lerpDouble(entry.startX, entry.endX, t)!;
            return Transform.translate(
              offset: Offset(dx, 0),
              child: child,
            );
          },
        ),
      ),
    );
  }
}

class _DanmakuCapsulePill extends StatelessWidget {
  const _DanmakuCapsulePill({
    required this.danmaku,
    required this.theme,
    required this.senderDotColor,
    required this.maxWidth,
    required this.height,
  });

  final CoViewDanmaku danmaku;
  final AdaptivePhotoTheme theme;
  final Color senderDotColor;
  final double maxWidth;
  final double height;

  @override
  Widget build(BuildContext context) {
    final bool isLight = theme.isLight;
    final bool isHeart =
        danmaku.styleTag == 'heart' ||
        danmaku.text.trim() == CoViewDanmakuStage.heartToken;
    final Color fill = isLight
        ? theme.paperFrameBg.withValues(alpha: 0.88)
        : theme.glassFillElevated.withValues(alpha: 0.80);
    final Color border = isHeart
        ? theme.roseInk.withValues(alpha: isLight ? 0.36 : 0.44)
        : (isLight
              ? theme.cardBorderColor
              : Colors.white.withValues(alpha: 0.15));

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, minHeight: height - 2),
      child: Container(
        constraints: BoxConstraints(minHeight: height - 2),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: border, width: 0.65),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: theme.pack.opticalShadowInk.withValues(
                alpha: isLight ? 0.08 : 0.24,
              ),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: senderDotColor,
              ),
            ),
            const SizedBox(width: 6),
            if (isHeart) ...<Widget>[
              Icon(
                Icons.favorite_rounded,
                size: 13.5,
                color: theme.roseInk,
              ),
              if (danmaku.text.trim() != CoViewDanmakuStage.heartToken &&
                  danmaku.text.trim().isNotEmpty) ...<Widget>[
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    danmaku.text.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 12.8,
                      fontWeight: FontWeight.w500,
                      height: 1.2,
                    ),
                  ),
                ),
              ],
            ] else
              Flexible(
                child: Text(
                  danmaku.text.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 12.8,
                    fontWeight: FontWeight.w500,
                    height: 1.2,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 同屏底部极净单行弹幕输入条（高 42dp）：
/// - 常态：左侧轻透玻璃输入胶囊（无下划线）+ 右侧 3 枚温柔快捷词（`看这里` / `超喜欢` / 矢量玫瑰红 `♥`）；
/// - 聚焦输入态：快捷词收起扩宽输入框，字数 >= 32 轻示 `35/40`，右侧亮出发送圆钮；
/// - 发送后清空并默认收起键盘让出完整照片画面。
class CoViewDanmakuInputBar extends StatefulWidget {
  const CoViewDanmakuInputBar({
    super.key,
    required this.theme,
    required this.controller,
    required this.focusNode,
    required this.quickLabels,
    required this.selectedQuickLabel,
    required this.onQuickLabelTap,
    required this.onSendDanmaku,
    this.showQuickLabels = true,
    this.enableBackdropBlur = false,
  });

  final AdaptivePhotoTheme theme;
  final TextEditingController controller;
  final FocusNode focusNode;
  final List<String> quickLabels;
  final String selectedQuickLabel;
  final ValueChanged<String> onQuickLabelTap;
  final Future<bool> Function(String text) onSendDanmaku;

  /// 平板对开态顶条已有快捷词时可设为 `false`，或默认 `true` 在手机端完整呈现 3 枚温柔快捷词。
  final bool showQuickLabels;
  final bool enableBackdropBlur;

  @override
  State<CoViewDanmakuInputBar> createState() => _CoViewDanmakuInputBarState();
}

class _CoViewDanmakuInputBarState extends State<CoViewDanmakuInputBar> {
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant CoViewDanmakuInputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.focusNode, widget.focusNode)) {
      oldWidget.focusNode.removeListener(_onFocusChanged);
      widget.focusNode.addListener(_onFocusChanged);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChanged);
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _handleSubmit() async {
    if (_sending) return;
    final String sanitized = CoViewDanmaku.sanitizeText(widget.controller.text);
    if (sanitized.isEmpty) {
      widget.focusNode.unfocus();
      return;
    }
    setState(() => _sending = true);
    try {
      final bool sent = await widget.onSendDanmaku(sanitized);
      if (!mounted) return;
      if (sent) {
        unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
        widget.controller.clear();
        widget.focusNode.unfocus();
      } else {
        GlassToast.show(
          context,
          '发送太快啦，稍等片刻再飘一条',
          theme: widget.theme,
          icon: Icons.schedule_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final AdaptivePhotoTheme theme = widget.theme;
    final bool isLight = theme.isLight;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final bool isFocused = widget.focusNode.hasFocus;
    final bool applyBlur = widget.enableBackdropBlur && !reduceMotion;

    final Color barFill = applyBlur
        ? (isLight
              ? theme.paperFrameBg.withValues(alpha: 0.86)
              : theme.glassFill.withValues(alpha: 0.74))
        : theme.glassFillElevated;
    final Color barBorder = isFocused
        ? theme.accent.withValues(alpha: isLight ? 0.42 : 0.50)
        : (isLight
              ? theme.cardBorderColor
              : Colors.white.withValues(alpha: 0.13));

    final Widget innerContent = LayoutBuilder(
      builder: (context, constraints) {
        final bool ultraCompact = constraints.maxWidth < 340.0;
        return Container(
          height: 42,
          padding: EdgeInsets.fromLTRB(
            ultraCompact ? 10 : 12,
            0,
            4,
            0,
          ),
          decoration: BoxDecoration(
            color: barFill,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: barBorder, width: 0.65),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Icon(
                Icons.chat_bubble_outline_rounded,
                size: 14.5,
                color: isFocused
                    ? theme.accent
                    : theme.textSecondary.withValues(alpha: 0.78),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: TextField(
                  key: const Key('co_view_danmaku_text_field'),
                  controller: widget.controller,
                  focusNode: widget.focusNode,
                  maxLength: CoViewDanmaku.maxTextLength,
                  maxLines: 1,
                  textInputAction: TextInputAction.send,
                  cursorColor: theme.accent,
                  onSubmitted: (_) => unawaited(_handleSubmit()),
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 13.0,
                    height: 1.2,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    contentPadding: EdgeInsets.zero,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    hintText: '发一条飘屏弹幕…',
                    hintStyle: ThemeTypography.bodyStyle(
                      color: theme.textSecondary.withValues(alpha: 0.72),
                      fontSize: 12.6,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: widget.controller,
                builder: (context, textValue, _) {
                  final int runeLen = textValue.text.trim().runes.length;
                  final bool hasText = runeLen > 0;
                  final bool expandedInputMode = isFocused || hasText;

                  if (expandedInputMode) {
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: <Widget>[
                        if (runeLen >= 32) ...<Widget>[
                          const SizedBox(width: 6),
                          Text(
                            '$runeLen/${CoViewDanmaku.maxTextLength}',
                            key: const Key('co_view_danmaku_counter'),
                            style: ThemeTypography.numeralStyle(
                              fontSize: 10.6,
                              color: runeLen >= 38
                                  ? theme.accent
                                  : theme.textSecondary,
                            ),
                          ),
                        ],
                        const SizedBox(width: 4),
                        Semantics(
                          button: true,
                          enabled: hasText && !_sending,
                          label: '发送弹幕',
                          child: SpringPressable(
                            key: const Key('co_view_danmaku_send_btn'),
                            onTap: (hasText && !_sending)
                                ? () => unawaited(_handleSubmit())
                                : null,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: SizedBox(
                              width: 40,
                              height: 40,
                              child: Center(
                                child: AnimatedContainer(
                                  duration: reduceMotion
                                      ? Duration.zero
                                      : AppMotion.quickSwitch,
                                  width: 30,
                                  height: 30,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: hasText
                                        ? theme.accent
                                        : theme.surfaceSecondary.withValues(
                                            alpha: isLight ? 0.80 : 0.60,
                                          ),
                                  ),
                                  child: Icon(
                                    Icons.arrow_upward_rounded,
                                    size: 16.5,
                                    color: hasText
                                        ? theme.onAccent
                                        : theme.textSecondary.withValues(
                                            alpha: 0.65,
                                          ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  }

                  if (widget.showQuickLabels && widget.quickLabels.isNotEmpty) {
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: <Widget>[
                        const SizedBox(width: 6),
                        Container(
                          width: 0.6,
                          height: 16,
                          color: theme.dividerColor,
                        ),
                        const SizedBox(width: 6),
                        Stack(
                          alignment: Alignment.center,
                          children: <Widget>[
                            const Positioned(
                              left: 0,
                              right: 0,
                              height: 30,
                              child: IgnorePointer(
                                child: SizedBox(
                                  key: Key('co_view_micro_reaction_bar'),
                                ),
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                for (
                                  var i = 0;
                                  i < widget.quickLabels.length;
                                  i++
                                ) ...<Widget>[
                                  _buildQuickChip(
                                    index: i,
                                    label: widget.quickLabels[i],
                                    ultraCompact: ultraCompact,
                                  ),
                                  if (i < widget.quickLabels.length - 1)
                                    SizedBox(width: ultraCompact ? 2 : 3),
                                ],
                              ],
                            ),
                          ],
                        ),
                        SizedBox(width: ultraCompact ? 1 : 2),
                      ],
                    );
                  }

                  return const SizedBox.shrink();
                },
              ),
            ],
          ),
        );
      },
    );

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: DecoratedBox(
          key: const Key('co_view_danmaku_input_bar'),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: theme.pack.opticalShadowInk.withValues(
                  alpha: isLight ? 0.06 : 0.18,
                ),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: applyBlur
                ? ValueListenableBuilder<bool>(
                    valueListenable:
                        RenderPerfGovernor.instance.suppressHeavyBlurListenable,
                    builder: (context, suppressBlur, child) {
                      if (suppressBlur) {
                        return child!;
                      }
                      return BackdropFilter(
                        filter: ui.ImageFilter.blur(sigmaX: 12.0, sigmaY: 12.0),
                        child: child,
                      );
                    },
                    child: innerContent,
                  )
                : innerContent,
          ),
        ),
      ),
    );
  }

  Widget _buildQuickChip({
    required int index,
    required String label,
    required bool ultraCompact,
  }) {
    final AdaptivePhotoTheme theme = widget.theme;
    final bool isLight = theme.isLight;
    final bool selected = widget.selectedQuickLabel == label;
    final bool isHeart = label == CoViewDanmakuStage.heartToken;
    final Color activeTint = isHeart ? theme.roseInk : theme.accent;

    return Semantics(
      button: true,
      selected: selected,
      label: isHeart ? '心动' : '快捷弹幕：$label',
      child: SpringPressable(
        key: Key('co_view_micro_bubble_$index'),
        onTap: () {
          unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
          widget.onQuickLabelTap(label);
        },
        borderRadius: 999,
        rippleColor: activeTint,
        child: MetaData(
          behavior: HitTestBehavior.opaque,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
            child: Center(
              child: Container(
                height: 28,
                constraints: BoxConstraints(minWidth: isHeart ? 32 : 40),
                padding: EdgeInsets.symmetric(
                  horizontal: isHeart ? 8 : (ultraCompact ? 7 : 9),
                ),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected
                      ? activeTint.withValues(alpha: isLight ? 0.15 : 0.22)
                      : theme.surfaceSecondary.withValues(
                          alpha: isLight ? 0.45 : 0.34,
                        ),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: selected
                        ? activeTint.withValues(alpha: 0.48)
                        : Colors.transparent,
                    width: 0.65,
                  ),
                ),
                child: isHeart
                    ? Icon(
                        Icons.favorite_rounded,
                        size: 13.5,
                        color: theme.roseInk,
                      )
                    : Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: selected ? activeTint : theme.textPrimary,
                          fontSize: 11.4,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
