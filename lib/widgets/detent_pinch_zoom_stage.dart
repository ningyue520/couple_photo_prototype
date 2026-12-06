import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../services/haptics_service.dart';
import '../services/sound_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'optical_surface_card.dart';

/// V10.0 零 `setState` 物理滚动门控（列表纵滑专用）：
/// 双指触屏或滑动连选激活瞬间，直接经由 [ValueListenable] 在物理层拦截用户位移，
/// 全程 0 次 Widget rebuild，彻底消除二指触屏瞬间的帧抖动与手势竞争。
class LockableBouncingScrollPhysics extends BouncingScrollPhysics {
  const LockableBouncingScrollPhysics({
    required this.lockedListenable,
    this.secondaryLockedListenable,
    super.parent,
  });

  final ValueListenable<bool> lockedListenable;
  final ValueListenable<bool>? secondaryLockedListenable;

  bool get isLocked =>
      lockedListenable.value || (secondaryLockedListenable?.value ?? false);

  @override
  LockableBouncingScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return LockableBouncingScrollPhysics(
      lockedListenable: lockedListenable,
      secondaryLockedListenable: secondaryLockedListenable,
      parent: buildParent(ancestor),
    );
  }

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) {
    if (isLocked) return false;
    return super.shouldAcceptUserOffset(position);
  }

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (isLocked) return 0.0;
    return super.applyPhysicsToUserOffset(position, offset);
  }
}

/// V10.0 零 `setState` 横向翻页物理门控（`PageView` 筛选横滑专用）。
class LockablePageScrollPhysics extends PageScrollPhysics {
  const LockablePageScrollPhysics({
    required this.lockedListenable,
    this.secondaryLockedListenable,
    this.staticLocked = false,
    super.parent,
  });

  final ValueListenable<bool> lockedListenable;
  final ValueListenable<bool>? secondaryLockedListenable;
  final bool staticLocked;

  bool get isLocked =>
      staticLocked ||
      lockedListenable.value ||
      (secondaryLockedListenable?.value ?? false);

  @override
  LockablePageScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return LockablePageScrollPhysics(
      lockedListenable: lockedListenable,
      secondaryLockedListenable: secondaryLockedListenable,
      staticLocked: staticLocked,
      parent: buildParent(ancestor),
    );
  }

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) {
    if (isLocked) return false;
    return super.shouldAcceptUserOffset(position);
  }

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (isLocked) return 0.0;
    return super.applyPhysicsToUserOffset(position, offset);
  }
}

/// 光学变焦环有序档位描述。
@immutable
class PinchZoomDetent<T> {
  const PinchZoomDetent({
    required this.value,
    required this.label,
    required this.visualColumns,
  }) : assert(visualColumns > 0);

  final T value;
  final String label;

  /// 该档位对应的真实视觉等效列密度（如 2列=2.0, 3列=3.0, 4列=4.0, 月=5.4, 年=7.4），
  /// 用于在跨档交界处按真实列宽比例连续计算光学倍率与交叉融合。
  final double visualColumns;
}

/// 连续多段式双指缩放的不可变实时状态快照（120Hz 驱动 GPU Transform 与顶栏联动）。
@immutable
class PinchZoomProgress<T> {
  const PinchZoomProgress({
    required this.detents,
    required this.committedIndex,
    required this.continuousIndex,
    required this.isPinching,
    required this.isSettling,
    required this.visualScale,
    required this.focalAlignment,
    required this.focalTranslation,
    required this.morphOpacity,
    required this.boundaryTension,
  });

  factory PinchZoomProgress.initial({
    required List<PinchZoomDetent<T>> detents,
    required int initialIndex,
  }) {
    final safeIdx = detents.isEmpty
        ? 0
        : initialIndex.clamp(0, detents.length - 1);
    return PinchZoomProgress<T>(
      detents: detents,
      committedIndex: safeIdx,
      continuousIndex: safeIdx.toDouble(),
      isPinching: false,
      isSettling: false,
      visualScale: 1.0,
      focalAlignment: Alignment.center,
      focalTranslation: Offset.zero,
      morphOpacity: 0.0,
      boundaryTension: 0.0,
    );
  }

  final List<PinchZoomDetent<T>> detents;
  final int committedIndex;
  final double continuousIndex;
  final bool isPinching;
  final bool isSettling;
  final double visualScale;
  final Alignment focalAlignment;
  final Offset focalTranslation;
  final double morphOpacity;
  final double boundaryTension;

  T get committedValue => detents[committedIndex].value;

  double get fractionalOffset => continuousIndex - committedIndex;

  bool get isInteracting => isPinching || isSettling;

  double get normalizedProgress {
    if (detents.length <= 1) return 0.0;
    return (continuousIndex / (detents.length - 1)).clamp(0.0, 1.0);
  }

  PinchZoomProgress<T> copyWith({
    List<PinchZoomDetent<T>>? detents,
    int? committedIndex,
    double? continuousIndex,
    bool? isPinching,
    bool? isSettling,
    double? visualScale,
    Alignment? focalAlignment,
    Offset? focalTranslation,
    double? morphOpacity,
    double? boundaryTension,
  }) {
    return PinchZoomProgress<T>(
      detents: detents ?? this.detents,
      committedIndex: committedIndex ?? this.committedIndex,
      continuousIndex: continuousIndex ?? this.continuousIndex,
      isPinching: isPinching ?? this.isPinching,
      isSettling: isSettling ?? this.isSettling,
      visualScale: visualScale ?? this.visualScale,
      focalAlignment: focalAlignment ?? this.focalAlignment,
      focalTranslation: focalTranslation ?? this.focalTranslation,
      morphOpacity: morphOpacity ?? this.morphOpacity,
      boundaryTension: boundaryTension ?? this.boundaryTension,
    );
  }
}

/// 连续多段式双指缩放引擎的纯数学物理核（无 UI 依赖，100% 可单测验证）：
/// - 对数指距映射 `Δlog2(d)` + 物理有效像素位移加权；
/// - 双向迟滞防抖（`±0.12` 档，门槛 `±0.62` 档），支持不松手连续跨任意多档；
/// - 两端非线性指数橡胶阻尼；
/// - 基于相邻档位真实列宽比的光学连续缩放倍率映射。
class DetentPinchMath {
  DetentPinchMath._();

  /// 每跨 1 档对应的对数指距基准（`2^0.46 ≈ 1.375x` 外张或 `0.727x` 内捏）。
  static const double defaultStepLog2 = 0.46;

  /// 双向迟滞半带宽（`±0.12` 档），总迟滞安全带 `0.24` 档，根治边界抖动连跳。
  static const double hysteresisHalfBand = 0.12;

  /// 跨档 50%~55% 蓄力张力峰阈值（触发 `preDetentTension`，在 60Hz/120Hz 皆稳定命中）。
  static const double preDetentTensionThreshold = 0.48;

  /// 张力峰回退重武装阈值。
  static const double preDetentRearmThreshold = 0.28;

  /// 两端橡胶过拉最大视觉偏移量（档）。
  static const double rubberBandLimit = 0.36;

  /// 两端阻力峰触发 `boundaryThud` 阈值（档）。
  static const double boundaryThudThreshold = 0.12;

  /// 最小有效初始指距（避免两指并拢过近时对数斜率爆炸）。
  static const double minAnchorDistance = 24.0;

  /// 指数非线性橡胶阻尼：`f(0)=0, f'(0)=1, lim_{x->∞} f(x)=limit`。
  static double rubberBand(double overshoot, {double limit = rubberBandLimit}) {
    if (overshoot <= 0.0 || limit <= 0.0) return 0.0;
    return limit * (1.0 - math.exp(-overshoot / limit));
  }

  /// 将双指实时距离映射为连续刻度坐标 `z`（含像素位移加权与两端橡胶阻尼）。
  static double computeContinuousIndex({
    required double anchorIndex,
    required double startDistance,
    required double currentDistance,
    required int maxIndex,
    double stepLog2 = defaultStepLog2,
  }) {
    final double safeStart = math.max(minAnchorDistance, startDistance);
    final double safeCurrent = math.max(12.0, currentDistance);
    final double ratio = safeCurrent / safeStart;
    final double log2Ratio = math.log(ratio) / math.ln2;

    // 物理有效像素位移加权：指距变化太小时柔和抑制微颤，拉开行程后平滑过渡到满权跟手。
    final double pixelDelta = (safeCurrent - safeStart).abs();
    final double pixelWeight =
        0.32 + 0.68 * (pixelDelta / 42.0).clamp(0.0, 1.0);
    // 适度线性像素辅助项：确保起始指距较大时，同样能舒适连续跨越全部 5 档。
    final double linearAssist = ((safeStart - safeCurrent) / 180.0) * 0.24;

    final double deltaDetents =
        (-log2Ratio / stepLog2) * pixelWeight + linearAssist;
    final double raw = anchorIndex + deltaDetents;

    if (raw < 0.0) {
      return -rubberBand(-raw);
    }
    if (raw > maxIndex) {
      return maxIndex + rubberBand(raw - maxIndex);
    }
    return raw;
  }

  /// 双向迟滞防抖离散档位解析：支持一次不松手连续来回跨过多档，零单次死锁。
  static int resolveCommittedIndex({
    required int currentCommitted,
    required double continuousIndex,
    required int maxIndex,
    double hysteresis = hysteresisHalfBand,
  }) {
    if (maxIndex <= 0) return 0;
    int idx = currentCommitted.clamp(0, maxIndex);
    final double threshold = 0.5 + hysteresis.clamp(0.0, 0.45);
    while (idx < maxIndex && continuousIndex >= idx + threshold) {
      idx++;
    }
    while (idx > 0 && continuousIndex <= idx - threshold) {
      idx--;
    }
    return idx;
  }

  /// 松手瞬间基于残余速度矢量决策最终落槽整数档位。
  static int resolveReleaseTargetIndex({
    required int committedIndex,
    required double continuousIndex,
    required double velocityDetentsPerSec,
    required int maxIndex,
  }) {
    if (maxIndex <= 0) return 0;
    if (continuousIndex <= 0.0) return 0;
    if (continuousIndex >= maxIndex) return maxIndex;

    final double inertiaShift = (velocityDetentsPerSec * 0.08).clamp(
      -0.48,
      0.48,
    );
    final double projected = continuousIndex + inertiaShift;
    final int candidate = projected.round().clamp(0, maxIndex);
    // 松手惯性最多再顺滑送入邻近 1 档，避免松手突跳多档。
    return candidate.clamp(
      math.max(0, committedIndex - 1),
      math.min(maxIndex, committedIndex + 1),
    );
  }

  /// 计算当前连续刻度相对于已提交档位的真实列宽比光学缩放倍率。
  /// 档位切换瞬间倍率会随新列密度自然翻转衔接，消除旧版骤归 1.0 闪跳。
  static double computeVisualScale<T>({
    required List<PinchZoomDetent<T>> detents,
    required int committedIndex,
    required double continuousIndex,
  }) {
    if (detents.isEmpty) return 1.0;
    final int maxIndex = detents.length - 1;
    final int safeCommitted = committedIndex.clamp(0, maxIndex);
    final double committedCols = detents[safeCommitted].visualColumns;

    double interpCols;
    if (continuousIndex <= 0.0) {
      // 小于最小档：轻微弹性放大橡胶反馈
      interpCols = committedCols * math.pow(2.0, continuousIndex * 0.24);
    } else if (continuousIndex >= maxIndex) {
      // 超过最大档：轻微弹性缩小橡胶反馈
      final double over = continuousIndex - maxIndex;
      interpCols =
          detents.last.visualColumns * math.pow(2.0, over * 0.24);
    } else {
      final int lo = continuousIndex.floor().clamp(0, maxIndex);
      final int hi = continuousIndex.ceil().clamp(0, maxIndex);
      final double t = continuousIndex - lo;
      // 对数域插值等效列数，保证光学倍率视觉均匀。
      final double loLog = math.log(detents[lo].visualColumns);
      final double hiLog = math.log(detents[hi].visualColumns);
      interpCols = math.exp(loLog + (hiLog - loLog) * t);
    }

    final double rawRatio = committedCols / math.max(0.4, interpCols);
    // 温和光学阻尼融合（72% 真实列宽比），既真实跟手又防大跨度畸变。
    final double blended = 1.0 + (rawRatio - 1.0) * 0.72;
    return blended.clamp(0.66, 1.44);
  }

  /// 计算两端越界橡胶张力（`-1.0..1.0`，区间内为 `0.0`）。
  static double computeBoundaryTension({
    required double continuousIndex,
    required int maxIndex,
  }) {
    if (continuousIndex < 0.0) {
      return (continuousIndex / rubberBandLimit).clamp(-1.0, 0.0);
    }
    if (continuousIndex > maxIndex) {
      return ((continuousIndex - maxIndex) / rubberBandLimit).clamp(0.0, 1.0);
    }
    return 0.0;
  }
}

/// 光学变焦环外部共享控制器：
/// 允许顶栏胶囊、列表滚动物理锁与 [DetentPinchZoomStage] 通过 [ValueListenable] 120Hz 零 rebuild 联动。
class DetentPinchZoomController<T> {
  DetentPinchZoomController({
    required List<PinchZoomDetent<T>> detents,
    required int initialIndex,
  }) : assert(detents.isNotEmpty),
       _progressNotifier = ValueNotifier<PinchZoomProgress<T>>(
         PinchZoomProgress<T>.initial(
           detents: List<PinchZoomDetent<T>>.unmodifiable(detents),
           initialIndex: initialIndex,
         ),
       );

  final ValueNotifier<bool> _scrollLockNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<PinchZoomProgress<T>> _progressNotifier;

  /// 双指触屏立即置 `true` 的零 rebuild 滚动锁。
  ValueListenable<bool> get scrollLockListenable => _scrollLockNotifier;

  /// 实时连续缩放进度通知器（供顶栏胶囊实时随指滑动、刻度盘刷新）。
  ValueListenable<PinchZoomProgress<T>> get progressListenable =>
      _progressNotifier;

  PinchZoomProgress<T> get progress => _progressNotifier.value;

  bool get isScrollLocked => _scrollLockNotifier.value;

  void _setScrollLocked(bool locked) {
    if (_scrollLockNotifier.value != locked) {
      _scrollLockNotifier.value = locked;
    }
  }

  void _setProgress(PinchZoomProgress<T> next) {
    _progressNotifier.value = next;
  }

  void dispose() {
    _scrollLockNotifier.dispose();
    _progressNotifier.dispose();
  }
}

typedef DetentPinchStageBuilder<T> = Widget Function(
  BuildContext context,
  ValueListenable<bool> scrollLockListenable,
  ValueListenable<PinchZoomProgress<T>> progressListenable,
);

/// V10.0 ★王牌核心★ 光学变焦环级连续多段式双指缩放引擎：
/// - 泛型支持任意有序档位序列（时间线 5 档 `2列↔3列↔4列↔月↔年`，相册页 3 档 `2列↔3列↔4列`）；
/// - 对数指距映射 + 物理像素加权 + 双向迟滞（±0.12 档）+ 无单次死锁连续跨档 + 两端非线性橡胶阻尼；
/// - 零 `setState` 滚动门控（二指触屏 0 次 rebuild）+ 常驻 GPU `Transform` & `RepaintBoundary`；
/// - 真实双指中点（Focal Point）锚定缩放 + 真实列宽比交叉融合 + 松手临界阻尼 `SpringSimulation`；
/// - 四阶 X 轴线性马达段落触感（蓄力 55% → 越槛落槽 → 42ms 防黏连棘轮 → 极限柔撞）+ 可选机械微声效；
/// - 顶部极净纯色光学刻度浮标，停止缩放 `550ms` 后自动淡出。
class DetentPinchZoomStage<T> extends StatefulWidget {
  const DetentPinchZoomStage({
    super.key,
    required this.theme,
    required this.detents,
    required this.activeValue,
    required this.onDetentChanged,
    required this.builder,
    this.controller,
    this.enabled = true,
    this.soundEnabled = true,
    this.showOpticalDial = true,
    this.dialTopInset = 10.0,
    this.stepLog2 = DetentPinchMath.defaultStepLog2,
    this.snapHapticCooldownMs = 42,
    this.dialFadeDelay = const Duration(milliseconds: 550),
    this.onHapticCue,
    this.onSoundEffect,
    this.clockMs,
  }) : assert(detents.length >= 2);

  final AdaptivePhotoTheme theme;
  final List<PinchZoomDetent<T>> detents;
  final T activeValue;
  final ValueChanged<T> onDetentChanged;
  final DetentPinchStageBuilder<T> builder;
  final DetentPinchZoomController<T>? controller;
  final bool enabled;
  final bool soundEnabled;
  final bool showOpticalDial;
  final double dialTopInset;
  final double stepLog2;
  final int snapHapticCooldownMs;
  final Duration dialFadeDelay;

  /// 可选触感钩子（默认走 `HapticsService.instance.trigger`，便于单测精确断言触发顺序）。
  final ValueChanged<HapticCue>? onHapticCue;

  /// 可选微声效钩子（默认走 `SoundService.instance.playSfx`，受 [soundEnabled] 控制）。
  final ValueChanged<AppSoundEffect>? onSoundEffect;

  /// 可选单调毫秒时钟（用于确定性测试 42ms 防黏连节流）。
  final int Function()? clockMs;

  @override
  State<DetentPinchZoomStage<T>> createState() =>
      _DetentPinchZoomStageState<T>();
}

class _DetentPinchZoomStageState<T> extends State<DetentPinchZoomStage<T>>
    with TickerProviderStateMixin {
  static const SpringDescription _settleSpring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 36.0,
  );

  DetentPinchZoomController<T>? _ownedController;
  DetentPinchZoomController<T> get _controller =>
      widget.controller ?? _ownedController!;

  late final AnimationController _settleCtrl;
  late final AnimationController _dialVisibilityCtrl;
  late final AnimationController _morphPulseCtrl;

  final Map<int, Offset> _activePointers = <int, Offset>{};
  double _anchorContinuousIndex = 0.0;
  double _pinchStartDistance = 0.0;
  Offset _pinchStartCenter = Offset.zero;
  Offset _pinchBaseTranslation = Offset.zero;
  double _lastContinuousIndex = 0.0;
  int _lastMoveTimeUs = 0;
  double _velocityDetentsPerSec = 0.0;

  // 四阶触感武装状态机
  bool _preTensionPositiveArmed = true;
  bool _preTensionNegativeArmed = true;
  bool _boundaryMinArmed = true;
  bool _boundaryMaxArmed = true;
  int _lastSnapHapticMs = -10000;

  // 结算弹簧快照
  int _settleTargetIndex = 0;
  Alignment _settleStartFocal = Alignment.center;
  Offset _settleStartTranslation = Offset.zero;
  double _settleStartContinuous = 0.0;
  Timer? _dialHideTimer;

  int get _maxIndex => widget.detents.length - 1;

  int _resolveIndexForValue(T value) {
    for (var i = 0; i < widget.detents.length; i++) {
      if (widget.detents[i].value == value) return i;
    }
    return 0;
  }

  int _nowMs() =>
      widget.clockMs?.call() ?? DateTime.now().millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    final initialIdx = _resolveIndexForValue(widget.activeValue);
    if (widget.controller == null) {
      _ownedController = DetentPinchZoomController<T>(
        detents: widget.detents,
        initialIndex: initialIdx,
      );
    } else if (_controller.progress.committedIndex != initialIdx ||
        _controller.progress.detents.length != widget.detents.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _controller.progress.isInteracting) return;
        _syncControllerToIndex(_resolveIndexForValue(widget.activeValue));
      });
    }

    _settleCtrl = AnimationController.unbounded(
      vsync: this,
      value: initialIdx.toDouble(),
    )..addListener(_onSettleTick);

    _dialVisibilityCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 160),
      reverseDuration: const Duration(milliseconds: 220),
    );

    _morphPulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 170),
    )..addListener(_onMorphTick);
  }

  @override
  void didUpdateWidget(covariant DetentPinchZoomStage<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (widget.controller != null) {
        _ownedController?.dispose();
        _ownedController = null;
      } else {
        _ownedController ??= DetentPinchZoomController<T>(
          detents: widget.detents,
          initialIndex: _resolveIndexForValue(widget.activeValue),
        );
      }
    }

    if (!widget.enabled &&
        (_activePointers.isNotEmpty ||
            _controller.isScrollLocked ||
            _controller.progress.isInteracting ||
            _dialVisibilityCtrl.value > 0.0)) {
      _abortPinchFromDidUpdate();
    }

    final targetIdx = _resolveIndexForValue(widget.activeValue);
    final current = _controller.progress;
    if (!current.isPinching && !current.isSettling) {
      if (current.committedIndex != targetIdx ||
          current.detents.length != widget.detents.length) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _controller.progress.isInteracting) return;
          _syncControllerToIndex(_resolveIndexForValue(widget.activeValue));
        });
      }
    }
  }

  @override
  void dispose() {
    _dialHideTimer?.cancel();
    _dialHideTimer = null;
    _settleCtrl
      ..removeListener(_onSettleTick)
      ..dispose();
    _dialVisibilityCtrl.dispose();
    _morphPulseCtrl
      ..removeListener(_onMorphTick)
      ..dispose();
    _ownedController?.dispose();
    super.dispose();
  }

  void _syncControllerToIndex(int index, {bool force = false}) {
    final safeIdx = index.clamp(0, _maxIndex);
    final prev = _controller.progress;
    if (!force &&
        prev.committedIndex == safeIdx &&
        (prev.continuousIndex - safeIdx).abs() < 0.0001 &&
        !prev.isInteracting) {
      return;
    }
    _controller._setProgress(
      PinchZoomProgress<T>.initial(
        detents: List<PinchZoomDetent<T>>.unmodifiable(widget.detents),
        initialIndex: safeIdx,
      ),
    );
  }

  void _emitHaptic(HapticCue cue) {
    if (widget.onHapticCue != null) {
      widget.onHapticCue!(cue);
    } else {
      unawaited(HapticsService.instance.trigger(cue));
    }
  }

  void _emitSnapHapticAndSound() {
    final now = _nowMs();
    if (now - _lastSnapHapticMs < widget.snapHapticCooldownMs) {
      return;
    }
    _lastSnapHapticMs = now;
    _emitHaptic(HapticCue.detentSnap);
    if (widget.soundEnabled) {
      if (widget.onSoundEffect != null) {
        widget.onSoundEffect!(AppSoundEffect.detentClick);
      } else {
        unawaited(SoundService.instance.playSfx(AppSoundEffect.detentClick));
      }
    }
  }

  void _showOpticalDial() {
    if (!widget.showOpticalDial) return;
    _dialHideTimer?.cancel();
    _dialHideTimer = null;
    if (AppMotion.reduceMotionOf(context)) {
      _dialVisibilityCtrl.value = 1.0;
    } else if (_dialVisibilityCtrl.status != AnimationStatus.forward &&
        _dialVisibilityCtrl.value < 1.0) {
      unawaited(_dialVisibilityCtrl.forward());
    }
  }

  void _scheduleHideOpticalDial() {
    if (!widget.showOpticalDial) return;
    _dialHideTimer?.cancel();
    _dialHideTimer = Timer(widget.dialFadeDelay, () {
      if (!mounted || _controller.progress.isPinching) return;
      if (AppMotion.reduceMotionOf(context)) {
        _dialVisibilityCtrl.value = 0.0;
      } else {
        unawaited(_dialVisibilityCtrl.reverse());
      }
    });
  }

  void _triggerMorphPulse() {
    if (AppMotion.reduceMotionOf(context)) return;
    _morphPulseCtrl.stop();
    unawaited(_morphPulseCtrl.forward(from: 0.0));
  }

  void _onMorphTick() {
    if (!mounted) return;
    final p = _controller.progress;
    final double pulse = (1.0 - _morphPulseCtrl.value).clamp(0.0, 1.0);
    final double opacity = pulse * 0.26;
    if ((p.morphOpacity - opacity).abs() > 0.002) {
      _controller._setProgress(p.copyWith(morphOpacity: opacity));
    }
  }

  Alignment _focalAlignmentFor(Offset globalCenter) {
    final renderObj = context.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) {
      return Alignment.center;
    }
    final local = renderObj.globalToLocal(globalCenter);
    final w = math.max(1.0, renderObj.size.width);
    final h = math.max(1.0, renderObj.size.height);
    final ax = ((local.dx / w) * 2.0 - 1.0).clamp(-0.85, 0.85);
    final ay = ((local.dy / h) * 2.0 - 1.0).clamp(-0.85, 0.85);
    return Alignment(ax, ay);
  }

  void _abortPinchFromDidUpdate() {
    _activePointers.clear();
    _settleCtrl.stop();
    _dialHideTimer?.cancel();
    _dialHideTimer = null;

    final bool needsNotifierReset =
        _controller.isScrollLocked ||
        _controller.progress.isInteracting ||
        _dialVisibilityCtrl.value > 0.0;
    if (!needsNotifierReset) return;

    // 避免在 didUpdateWidget（build 期间）同步写 ValueNotifier / AnimationController 触发 markNeedsBuild 报错。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _controller._setScrollLocked(false);
      _syncControllerToIndex(_resolveIndexForValue(widget.activeValue));
      if (_dialVisibilityCtrl.value > 0.0) {
        _dialVisibilityCtrl.value = 0.0;
      }
    });
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.enabled) return;
    _activePointers[event.pointer] = event.position;

    if (_activePointers.length >= 2) {
      // 零 setState 瞬间锁定子滚屏！
      _controller._setScrollLocked(true);
    }

    if (_activePointers.length == 2) {
      // 若正在弹簧回位半途，立即打断平滑续接！
      if (_settleCtrl.isAnimating) {
        _settleCtrl.stop();
      }
      final pts = _activePointers.values.toList(growable: false);
      final dist = (pts[0] - pts[1]).distance;
      final center = (pts[0] + pts[1]) * 0.5;
      final prev = _controller.progress;

      _pinchStartDistance = math.max(DetentPinchMath.minAnchorDistance, dist);
      _pinchStartCenter = center;
      _pinchBaseTranslation = Offset.zero;
      _anchorContinuousIndex = prev.isSettling
          ? prev.continuousIndex
          : prev.committedIndex.toDouble();
      _lastContinuousIndex = _anchorContinuousIndex;
      _lastMoveTimeUs = event.timeStamp.inMicroseconds;
      _velocityDetentsPerSec = 0.0;
      _preTensionPositiveArmed = true;
      _preTensionNegativeArmed = true;
      _boundaryMinArmed = prev.continuousIndex > -DetentPinchMath.boundaryThudThreshold;
      _boundaryMaxArmed =
          prev.continuousIndex < _maxIndex + DetentPinchMath.boundaryThudThreshold;

      final focalAlign = _focalAlignmentFor(center);
      _controller._setProgress(
        prev.copyWith(
          isPinching: true,
          isSettling: false,
          continuousIndex: _anchorContinuousIndex,
          focalAlignment: focalAlign,
          focalTranslation: Offset.zero,
          visualScale: DetentPinchMath.computeVisualScale(
            detents: widget.detents,
            committedIndex: prev.committedIndex,
            continuousIndex: _anchorContinuousIndex,
          ),
        ),
      );
      _showOpticalDial();
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!widget.enabled || !_activePointers.containsKey(event.pointer)) return;
    _activePointers[event.pointer] = event.position;

    final current = _controller.progress;
    if (!current.isPinching || _activePointers.length != 2) return;

    final pts = _activePointers.values.toList(growable: false);
    final dist = (pts[0] - pts[1]).distance;
    final center = (pts[0] + pts[1]) * 0.5;

    final double nextContinuous = DetentPinchMath.computeContinuousIndex(
      anchorIndex: _anchorContinuousIndex,
      startDistance: _pinchStartDistance,
      currentDistance: dist,
      maxIndex: _maxIndex,
      stepLog2: widget.stepLog2,
    );

    // 计算平滑残余速度矢量（档 / 秒）
    final int nowUs = event.timeStamp.inMicroseconds;
    final int dtUs = nowUs - _lastMoveTimeUs;
    if (dtUs > 0) {
      final double instVel =
          ((nextContinuous - _lastContinuousIndex) / dtUs) * 1000000.0;
      _velocityDetentsPerSec = _velocityDetentsPerSec * 0.52 + instVel * 0.48;
    }
    _lastContinuousIndex = nextContinuous;
    _lastMoveTimeUs = nowUs;

    int committed = current.committedIndex;

    // 1) 四阶触感 · 第一阶：55% 跨档张力峰蓄力微阻
    final double localDelta = nextContinuous - committed;
    if (committed < _maxIndex) {
      if (_preTensionPositiveArmed &&
          localDelta >= DetentPinchMath.preDetentTensionThreshold &&
          localDelta < 0.5 + DetentPinchMath.hysteresisHalfBand) {
        _preTensionPositiveArmed = false;
        _emitHaptic(HapticCue.preDetentTension);
      } else if (!_preTensionPositiveArmed &&
          localDelta < DetentPinchMath.preDetentRearmThreshold) {
        _preTensionPositiveArmed = true;
      }
    }
    if (committed > 0) {
      if (_preTensionNegativeArmed &&
          localDelta <= -DetentPinchMath.preDetentTensionThreshold &&
          localDelta > -(0.5 + DetentPinchMath.hysteresisHalfBand)) {
        _preTensionNegativeArmed = false;
        _emitHaptic(HapticCue.preDetentTension);
      } else if (!_preTensionNegativeArmed &&
          localDelta > -DetentPinchMath.preDetentRearmThreshold) {
        _preTensionNegativeArmed = true;
      }
    }

    // 2) 四阶触感 · 第二/三阶：双向迟滞精准越槛落槽 + 42ms 防黏连棘轮 + 可选微声效
    final int resolvedCommitted = DetentPinchMath.resolveCommittedIndex(
      currentCommitted: committed,
      continuousIndex: nextContinuous,
      maxIndex: _maxIndex,
    );
    final bool didSwitchDetent = resolvedCommitted != committed;
    if (didSwitchDetent) {
      committed = resolvedCommitted;
      _preTensionPositiveArmed = true;
      _preTensionNegativeArmed = true;
      _emitSnapHapticAndSound();
      _triggerMorphPulse();
      widget.onDetentChanged(widget.detents[committed].value);
    }

    // 3) 四阶触感 · 第四阶：两端非线性橡胶阻力峰柔撞
    if (nextContinuous <= -DetentPinchMath.boundaryThudThreshold) {
      if (_boundaryMinArmed) {
        _boundaryMinArmed = false;
        _emitHaptic(HapticCue.boundaryThud);
      }
    } else if (nextContinuous > -0.04) {
      _boundaryMinArmed = true;
    }
    if (nextContinuous >= _maxIndex + DetentPinchMath.boundaryThudThreshold) {
      if (_boundaryMaxArmed) {
        _boundaryMaxArmed = false;
        _emitHaptic(HapticCue.boundaryThud);
      }
    } else if (nextContinuous < _maxIndex + 0.04) {
      _boundaryMaxArmed = true;
    }

    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final double scale = reduceMotion
        ? 1.0
        : DetentPinchMath.computeVisualScale(
            detents: widget.detents,
            committedIndex: committed,
            continuousIndex: nextContinuous,
          );
    final Alignment focalAlign = _focalAlignmentFor(center);
    // 伴随双指中心偏移的克制跟手平移（锚定手下照片不漂移）
    final Offset rawDrift = center - _pinchStartCenter;
    final Offset focalTrans = reduceMotion
        ? Offset.zero
        : Offset(
            (_pinchBaseTranslation.dx + rawDrift.dx * 0.24).clamp(-26.0, 26.0),
            (_pinchBaseTranslation.dy + rawDrift.dy * 0.24).clamp(-26.0, 26.0),
          );
    final double tension = DetentPinchMath.computeBoundaryTension(
      continuousIndex: nextContinuous,
      maxIndex: _maxIndex,
    );

    _controller._setProgress(
      current.copyWith(
        committedIndex: committed,
        continuousIndex: nextContinuous,
        isPinching: true,
        isSettling: false,
        visualScale: scale,
        focalAlignment: focalAlign,
        focalTranslation: focalTrans,
        boundaryTension: tension,
      ),
    );
  }

  void _handlePointerUpOrCancel(int pointerId, {int? timeStampUs}) {
    _activePointers.remove(pointerId);
    if (_activePointers.length > 2) return;
    if (_activePointers.length == 2) {
      // 3+ 指介入后抬起至剩余 2 指：以剩余两指实时距离与中点无缝重锚，彻底消除下一帧跳档。
      final pts = _activePointers.values.toList(growable: false);
      final dist = (pts[0] - pts[1]).distance;
      final center = (pts[0] + pts[1]) * 0.5;
      final current = _controller.progress;
      _pinchStartDistance = math.max(DetentPinchMath.minAnchorDistance, dist);
      _pinchStartCenter = center;
      _pinchBaseTranslation = current.focalTranslation;
      _anchorContinuousIndex = current.continuousIndex;
      _lastContinuousIndex = current.continuousIndex;
      if (timeStampUs != null) {
        _lastMoveTimeUs = timeStampUs;
      }
      _velocityDetentsPerSec = 0.0;
      if (!current.isPinching) {
        _controller._setProgress(
          current.copyWith(
            isPinching: true,
            isSettling: false,
            focalAlignment: _focalAlignmentFor(center),
          ),
        );
        _showOpticalDial();
      }
      return;
    }

    final current = _controller.progress;
    if (!current.isPinching) {
      if (_activePointers.isEmpty) {
        _controller._setScrollLocked(false);
      }
      return;
    }

    // 决策松手落槽档位并由临界阻尼弹簧承接残余速度矢量
    final int targetIdx = DetentPinchMath.resolveReleaseTargetIndex(
      committedIndex: current.committedIndex,
      continuousIndex: current.continuousIndex,
      velocityDetentsPerSec: _velocityDetentsPerSec,
      maxIndex: _maxIndex,
    );

    if (targetIdx != current.committedIndex) {
      _emitSnapHapticAndSound();
      _triggerMorphPulse();
      widget.onDetentChanged(widget.detents[targetIdx].value);
    }

    _controller._setScrollLocked(false);

    if (AppMotion.reduceMotionOf(context) ||
        (current.continuousIndex - targetIdx).abs() < 0.002 &&
            current.focalTranslation.distance < 0.5) {
      _syncControllerToIndex(targetIdx, force: true);
      _scheduleHideOpticalDial();
      return;
    }

    _settleTargetIndex = targetIdx;
    _settleStartContinuous = current.continuousIndex;
    _settleStartFocal = current.focalAlignment;
    _settleStartTranslation = current.focalTranslation;

    _controller._setProgress(
      current.copyWith(
        committedIndex: targetIdx,
        isPinching: false,
        isSettling: true,
      ),
    );

    _settleCtrl.value = current.continuousIndex;
    // 松手即按 550ms 倒计时淡出光学刻度浮标（若期间再次双指触屏则自动取消）
    _scheduleHideOpticalDial();
    final simulation = SpringSimulation(
      _settleSpring,
      current.continuousIndex,
      targetIdx.toDouble(),
      _velocityDetentsPerSec.clamp(-6.0, 6.0),
    );
    unawaited(
      _settleCtrl.animateWith(simulation).whenComplete(() {
        if (!mounted || _controller.progress.isPinching) return;
        _syncControllerToIndex(_settleTargetIndex, force: true);
      }),
    );
  }

  void _onSettleTick() {
    if (!mounted) return;
    final current = _controller.progress;
    if (!current.isSettling) return;

    final double z = _settleCtrl.value;
    final double totalDist = (_settleStartContinuous - _settleTargetIndex).abs();
    final double remaining = (z - _settleTargetIndex).abs();
    final double t = totalDist < 0.001
        ? 1.0
        : (1.0 - (remaining / totalDist)).clamp(0.0, 1.0);

    final double scale = DetentPinchMath.computeVisualScale(
      detents: widget.detents,
      committedIndex: _settleTargetIndex,
      continuousIndex: z,
    );
    final Alignment focal = Alignment.lerp(
      _settleStartFocal,
      Alignment.center,
      t,
    )!;
    final Offset trans = Offset.lerp(
      _settleStartTranslation,
      Offset.zero,
      t,
    )!;
    final double tension = DetentPinchMath.computeBoundaryTension(
      continuousIndex: z,
      maxIndex: _maxIndex,
    );

    _controller._setProgress(
      current.copyWith(
        committedIndex: _settleTargetIndex,
        continuousIndex: z,
        visualScale: scale,
        focalAlignment: focal,
        focalTranslation: trans,
        boundaryTension: tension,
      ),
    );
  }

  Matrix4 _buildTransformMatrix(PinchZoomProgress<T> progress) {
    final double s = progress.visualScale;
    final double tx = progress.focalTranslation.dx;
    final double ty = progress.focalTranslation.dy;
    final matrix = Matrix4.identity();
    if (tx.abs() > 0.01 || ty.abs() > 0.01) {
      matrix.translateByDouble(tx, ty, 0.0, 1.0);
    }
    if ((s - 1.0).abs() > 0.0005) {
      matrix.scaleByDouble(s, s, 1.0, 1.0);
    }
    return matrix;
  }

  @override
  Widget build(BuildContext context) {
    final Widget stageContent = widget.builder(
      context,
      _controller.scrollLockListenable,
      _controller.progressListenable,
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: (e) => _handlePointerUpOrCancel(
        e.pointer,
        timeStampUs: e.timeStamp.inMicroseconds,
      ),
      onPointerCancel: (e) => _handlePointerUpOrCancel(
        e.pointer,
        timeStampUs: e.timeStamp.inMicroseconds,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 常驻 GPU RepaintBoundary + Transform，严禁按阈值动态插拔 Transform 节点！
          RepaintBoundary(
            child: ValueListenableBuilder<PinchZoomProgress<T>>(
              valueListenable: _controller.progressListenable,
              builder: (context, progress, staticChild) {
                return Transform(
                  alignment: progress.focalAlignment,
                  transform: _buildTransformMatrix(progress),
                  child: staticChild,
                );
              },
              child: stageContent,
            ),
          ),
          // 跨档瞬间极轻光学交叉融合薄纱（常驻，零节点插拔）
          Positioned.fill(
            child: IgnorePointer(
              child: ValueListenableBuilder<PinchZoomProgress<T>>(
                valueListenable: _controller.progressListenable,
                builder: (context, progress, _) {
                  final alpha = progress.morphOpacity;
                  if (alpha <= 0.001) return const SizedBox.shrink();
                  return ColoredBox(
                    color: widget.theme.canvasBase.withValues(alpha: alpha),
                  );
                },
              ),
            ),
          ),
          // 顶部极净纯色光学刻度浮标（双指显影，停止缩放 550ms 淡出）
          if (widget.showOpticalDial)
            Positioned(
              top: widget.dialTopInset,
              left: 16,
              right: 16,
              child: IgnorePointer(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: AnimatedBuilder(
                    animation: _dialVisibilityCtrl,
                    builder: (context, _) {
                      final double vis = _dialVisibilityCtrl.value;
                      final bool activeForward =
                          _dialVisibilityCtrl.status == AnimationStatus.forward;
                      if (vis <= 0.004 && !activeForward) {
                        return const SizedBox.shrink();
                      }
                      return Opacity(
                        opacity: vis.clamp(0.0, 1.0),
                        child: Transform.translate(
                          offset: Offset(0, (1.0 - vis) * -6.0),
                          child: _OpticalDetentDialPill<T>(
                            key: const Key('detent_pinch_dial_overlay'),
                            theme: widget.theme,
                            progressListenable: _controller.progressListenable,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 顶部极净纯色光学变焦刻度浮标：
/// 第一排呈现有序档位序列（当前高亮档随连续进度平滑过渡），下方为精密微移刻度尺。
class _OpticalDetentDialPill<T> extends StatelessWidget {
  const _OpticalDetentDialPill({
    super.key,
    required this.theme,
    required this.progressListenable,
  });

  final AdaptivePhotoTheme theme;
  final ValueListenable<PinchZoomProgress<T>> progressListenable;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<PinchZoomProgress<T>>(
        valueListenable: progressListenable,
        builder: (context, progress, _) {
          final detents = progress.detents;
          final double continuous = progress.continuousIndex;
          return OpticalSurfaceCard(
            theme: theme,
            borderRadius: 18,
            compact: true,
            elevation: 1.0,
            color: theme.cardSurfaceBg.withValues(
              alpha: theme.isLight ? 0.96 : 0.94,
            ),
            padding: const EdgeInsets.fromLTRB(12, 7, 12, 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    for (var i = 0; i < detents.length; i++) ...<Widget>[
                      if (i > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Text(
                            '·',
                            style: ThemeTypography.monoMetaStyle(
                              color: theme.textSecondary.withValues(
                                alpha: 0.45,
                              ),
                              fontSize: 10.5,
                            ),
                          ),
                        ),
                      _buildDetentLabel(
                        detents[i].label,
                        highlight: (1.0 - (continuous - i).abs()).clamp(
                          0.0,
                          1.0,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                SizedBox(
                  width: math.min(220.0, 38.0 * detents.length),
                  height: 11,
                  child: CustomPaint(
                    painter: _OpticalVernierScalePainter(
                      continuousIndex: continuous,
                      maxIndex: math.max(1, detents.length - 1),
                      tickColor: theme.textSecondary.withValues(alpha: 0.42),
                      majorTickColor: theme.textPrimary.withValues(alpha: 0.72),
                      needleColor: theme.accent,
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

  Widget _buildDetentLabel(String label, {required double highlight}) {
    final Color bg = Color.lerp(
      Colors.transparent,
      theme.controlActiveBg,
      highlight,
    )!;
    final Color fg = Color.lerp(
      theme.textSecondary,
      theme.controlActiveFg,
      highlight,
    )!;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: bg,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2.0),
        child: Text(
          label,
          maxLines: 1,
          softWrap: false,
          textScaler: TextScaler.noScaling,
          style: ThemeTypography.monoMetaStyle(
            color: fg,
            fontSize: 10.8,
            fontWeight: highlight >= 0.5 ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

class _OpticalVernierScalePainter extends CustomPainter {
  const _OpticalVernierScalePainter({
    required this.continuousIndex,
    required this.maxIndex,
    required this.tickColor,
    required this.majorTickColor,
    required this.needleColor,
  });

  final double continuousIndex;
  final int maxIndex;
  final Color tickColor;
  final Color majorTickColor;
  final Color needleColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final double cx = size.width * 0.5;
    final double bottom = size.height;
    const double stepPx = 30.0;
    const int subDivs = 5;
    final double subStep = stepPx / subDivs;

    final minorPaint = Paint()
      ..color = tickColor
      ..strokeWidth = 0.85
      ..strokeCap = StrokeCap.round;
    final majorPaint = Paint()
      ..color = majorTickColor
      ..strokeWidth = 1.15
      ..strokeCap = StrokeCap.round;

    final int totalTicks = maxIndex * subDivs;
    for (var tick = 0; tick <= totalTicks; tick++) {
      final double detentPos = tick / subDivs;
      final double x = cx + (detentPos - continuousIndex) * stepPx;
      if (x < 4.0 || x > size.width - 4.0) continue;
      final bool isMajor = tick % subDivs == 0;
      final double edgeFade = (1.0 - ((x - cx).abs() / (cx + 1.0))).clamp(
        0.18,
        1.0,
      );
      final double h = isMajor ? 7.0 : 4.0;
      final paint = isMajor
          ? (Paint()
              ..color = majorPaint.color.withValues(
                alpha: majorPaint.color.a * edgeFade,
              )
              ..strokeWidth = majorPaint.strokeWidth
              ..strokeCap = StrokeCap.round)
          : (Paint()
              ..color = minorPaint.color.withValues(
                alpha: minorPaint.color.a * edgeFade,
              )
              ..strokeWidth = minorPaint.strokeWidth
              ..strokeCap = StrokeCap.round);
      canvas.drawLine(Offset(x, bottom - h), Offset(x, bottom - 0.5), paint);
    }

    // 两侧超范围微量微移点，提示橡胶阻尼弹性余量
    if (continuousIndex < 0.0 || continuousIndex > maxIndex) {
      final double edgeX = continuousIndex < 0.0 ? 8.0 : size.width - 8.0;
      canvas.drawCircle(
        Offset(edgeX, bottom - 4.0),
        1.5,
        Paint()..color = needleColor.withValues(alpha: 0.72),
      );
    }

    // 中央固定光学指针（高精密主题色竖针）
    final needlePaint = Paint()
      ..color = needleColor
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(cx, 0.5),
      Offset(cx, bottom - 0.5),
      needlePaint,
    );
    // 确保 subStep 保持引用清晰
    assert(subStep > 0);
  }

  @override
  bool shouldRepaint(covariant _OpticalVernierScalePainter oldDelegate) {
    return (oldDelegate.continuousIndex - continuousIndex).abs() > 0.001 ||
        oldDelegate.maxIndex != maxIndex ||
        oldDelegate.tickColor != tickColor ||
        oldDelegate.majorTickColor != majorTickColor ||
        oldDelegate.needleColor != needleColor;
  }
}
