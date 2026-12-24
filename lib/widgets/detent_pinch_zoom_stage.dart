import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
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
    this.keepDragRecognizer = false,
    super.parent,
  });

  final ValueListenable<bool> lockedListenable;
  final ValueListenable<bool>? secondaryLockedListenable;
  final bool keepDragRecognizer;

  bool get isLocked =>
      lockedListenable.value || (secondaryLockedListenable?.value ?? false);

  @override
  LockableBouncingScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return LockableBouncingScrollPhysics(
      lockedListenable: lockedListenable,
      secondaryLockedListenable: secondaryLockedListenable,
      keepDragRecognizer: keepDragRecognizer,
      parent: buildParent(ancestor),
    );
  }

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) {
    // Resizing while locked otherwise removes the recognizer until another resize.
    if (isLocked && !keepDragRecognizer) return false;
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

  // Scrollable otherwise retains the previous selection state across rebuilds.
  @override
  bool shouldUpdate(covariant LockablePageScrollPhysics old) =>
      staticLocked != old.staticLocked ||
      lockedListenable != old.lockedListenable ||
      secondaryLockedListenable != old.secondaryLockedListenable ||
      super.shouldUpdate(old);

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

  T get committedValue =>
      detents[committedIndex.clamp(0, detents.length - 1)].value;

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

  /// `rubberBand` 的解析逆映射，供边界回弹接管与越界 3→2 重锚还原线性基底，
  /// 避免首次微移时再次经过橡胶阻尼造成反向跳动。
  static double invRubberBand(double damped, {double limit = rubberBandLimit}) {
    if (damped <= 0.0 || limit <= 0.0) return 0.0;
    final double ratio = (damped / limit).clamp(0.0, 0.9999);
    return -limit * math.log(1.0 - ratio);
  }

  /// 将双指实时距离映射为连续刻度坐标 `z`（含按屏幕尺度归一化的像素位移加权与两端橡胶阻尼）。
  ///
  /// - 默认（`directTracking: false`）保持原有时间线映射，确保首页与其他调用方行为 100% 不变；
  /// - `directTracking: true` 供画册网格使用，消除初段 `0.32..1.0` 起步迟滞与回程粘滞坑，
  ///   保持全行程路径无关与正反向对称跟手。
  static double computeContinuousIndex({
    required double anchorIndex,
    required double startDistance,
    required double currentDistance,
    required int maxIndex,
    double stepLog2 = defaultStepLog2,
    double referenceSpanPx = 180.0,
    bool directTracking = false,
  }) {
    final double safeStart = math.max(minAnchorDistance, startDistance);
    final double safeCurrent = math.max(12.0, currentDistance);
    final double ratio = safeCurrent / safeStart;
    final double log2Ratio = math.log(ratio) / math.ln2;

    final double safeSpan = math.max(120.0, referenceSpanPx);
    final double pixelNorm = safeSpan / 180.0;

    final double pixelDelta = (safeCurrent - safeStart).abs();
    final double pixelWeight = directTracking
        ? 1.0
        : 0.32 + 0.68 * (pixelDelta / (42.0 * pixelNorm)).clamp(0.0, 1.0);
    final double linearAssist = ((safeStart - safeCurrent) / safeSpan) * 0.24;

    final double deltaDetents =
        (-log2Ratio / stepLog2) * pixelWeight + linearAssist;
    // Slow fine adjustments by 8%, capping the extra travel at 1/20 stop
    // so long multi-stop gestures keep their pace in both directions.
    final fineAdjustment = directTracking
        ? (deltaDetents * 0.08).clamp(-0.05, 0.05)
        : 0.0;
    final double raw = anchorIndex + deltaDetents - fineAdjustment;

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

  /// 松手瞬间基于当前连续刻度、移动速度、方向、已提交档位与邻档距离决策最终落槽整数档位。
  static int resolveReleaseTargetIndex({
    required int committedIndex,
    required double continuousIndex,
    required double velocityDetentsPerSec,
    required int maxIndex,
    bool preferCommittedBias = false,
  }) {
    if (maxIndex <= 0) return 0;
    if (continuousIndex <= 0.0) return 0;
    if (continuousIndex >= maxIndex) return maxIndex;

    final int safeCommitted = committedIndex.clamp(0, maxIndex);
    if (preferCommittedBias) {
      // 低速 (<0.35 档/秒) 视为慢速精确操控，不做惯性前冲；中高速顺势完成切档。
      final double effectiveVelocity = velocityDetentsPerSec.abs() < 0.35
          ? 0.0
          : velocityDetentsPerSec;
      final double inertiaShift =
          (effectiveVelocity * 0.095).clamp(-0.42, 0.42);
      final double projected = continuousIndex + inertiaShift;
      const double slowSwitchThreshold = 0.54;
      final double delta = projected - safeCommitted;
      if (delta >= slowSwitchThreshold && safeCommitted < maxIndex) {
        return safeCommitted + 1;
      }
      if (delta <= -slowSwitchThreshold && safeCommitted > 0) {
        return safeCommitted - 1;
      }
      if ((continuousIndex - safeCommitted).abs() >= slowSwitchThreshold) {
        return projected.round().clamp(
          math.max(0, safeCommitted - 1),
          math.min(maxIndex, safeCommitted + 1),
        );
      }
      return safeCommitted;
    }

    final double inertiaShift = (velocityDetentsPerSec * 0.08).clamp(
      -0.48,
      0.48,
    );
    final double projected = continuousIndex + inertiaShift;
    final int candidate = projected.round().clamp(0, maxIndex);
    // 松手惯性最多再顺滑送入邻近 1 档，避免松手突跳多档。
    return candidate.clamp(
      math.max(0, safeCommitted - 1),
      math.min(maxIndex, safeCommitted + 1),
    );
  }

  /// 计算当前连续刻度相对于已提交档位的真实列宽比光学缩放倍率。
  /// 档位切换瞬间倍率会随新列密度自然翻转衔接，消除旧版骤归 1.0 闪跳。
  static double computeVisualScale<T>({
    required List<PinchZoomDetent<T>> detents,
    required int committedIndex,
    required double continuousIndex,
    double? gridWidth,
    double spacing = 0,
  }) {
    if (detents.isEmpty) return 1.0;
    final int maxIndex = detents.length - 1;
    final int safeCommitted = committedIndex.clamp(0, maxIndex);
    final double committedCols = detents[safeCommitted].visualColumns;

    // Preserve the painted tile width when the underlying grid changes rows.
    // The spacing belongs to the grid and is scaled by the same transform.
    if (gridWidth != null &&
        gridWidth > (detents.last.visualColumns - 1) * spacing) {
      if (continuousIndex <= 0.0) {
        // 最小列数继续放大：克制阻尼（极限约 +5.5%，越接近极限变化越小，无夸张拉伸）。
        final double normalized =
            (-continuousIndex / rubberBandLimit).clamp(0.0, 1.0);
        return 1.0 + 0.055 * normalized;
      }
      if (continuousIndex >= maxIndex) {
        // 最大列数继续缩小：更克制阻尼（极限约 -4.5%，手机与平板均不暴露大面积背景）。
        final double normalized =
            ((continuousIndex - maxIndex) / rubberBandLimit).clamp(0.0, 1.0);
        return 1.0 - 0.045 * normalized;
      }
      final int lo = continuousIndex.floor().clamp(0, maxIndex);
      final int hi = continuousIndex.ceil().clamp(0, maxIndex);
      final double t = continuousIndex - lo;
      final double loLog = math.log(detents[lo].visualColumns);
      final double hiLog = math.log(detents[hi].visualColumns);
      final double interpCols = math.exp(loLog + (hiLog - loLog) * t);
      final double base = (gridWidth + spacing) / committedCols - spacing;
      final double target = (gridWidth + spacing) / interpCols - spacing;
      if (target > 0) return target / base;
    }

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
  bool _disposed = false;

  /// 双指触屏立即置 `true` 的零 rebuild 滚动锁。
  ValueListenable<bool> get scrollLockListenable => _scrollLockNotifier;

  /// 实时连续缩放进度通知器（供顶栏胶囊实时随指滑动、刻度盘刷新）。
  ValueListenable<PinchZoomProgress<T>> get progressListenable =>
      _progressNotifier;

  PinchZoomProgress<T> get progress => _progressNotifier.value;

  bool get isScrollLocked => _scrollLockNotifier.value;

  void _setScrollLocked(bool locked) {
    if (_disposed) return;
    if (_scrollLockNotifier.value != locked) {
      _scrollLockNotifier.value = locked;
    }
  }

  void _setProgress(PinchZoomProgress<T> next) {
    if (_disposed) return;
    _progressNotifier.value = next;
  }

  void dispose() {
    _disposed = true;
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
    this.gridLayout,
    this.stepLog2 = DetentPinchMath.defaultStepLog2,
    this.snapHapticCooldownMs = 42,
    this.dialFadeDelay = const Duration(milliseconds: 550),
    this.onFirstContact,
    this.onPinchStart,
    this.onPinchEnd,
    this.onDetentTransition,
    this.onHapticCue,
    this.onSoundEffect,
    this.clockMs,
  }) : assert(detents.length >= 2);

  final AdaptivePhotoTheme theme;
  final List<PinchZoomDetent<T>> detents;
  final T activeValue;
  final ValueChanged<T> onDetentChanged;
  final VoidCallback? onFirstContact;
  final ValueChanged<Offset>? onPinchStart;
  final VoidCallback? onPinchEnd;
  final DetentPinchStageBuilder<T> builder;
  final DetentPinchZoomController<T>? controller;
  final bool enabled;
  final bool soundEnabled;
  final bool showOpticalDial;
  final double dialTopInset;
  /// Grid-only geometry. Other layouts keep the damped optical scale.
  final ({double spacing, double horizontalInsets, double maxWidth})?
      gridLayout;
  final double stepLog2;
  final int snapHapticCooldownMs;
  final Duration dialFadeDelay;

  /// V11.1 跨档焦点过渡回调（提供旧档位、新档位与双指焦点对齐，供外部做平滑滚动锚点补偿）。
  final void Function(T previous, T next, Alignment focalAlignment)?
      onDetentTransition;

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
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const SpringDescription _settleSpring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 36.0,
  );
  // 画册网格专用临界阻尼弹簧（零二次回弹、无急停感）。
  static final SpringDescription _albumSettleSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 360.0,
        ratio: 1.02,
      );
  static final SpringDescription _albumBoundarySpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 300.0,
        ratio: 1.04,
      );

  DetentPinchZoomController<T>? _ownedController;
  DetentPinchZoomController<T> get _controller =>
      widget.controller ?? _ownedController!;

  late final AnimationController _settleCtrl;
  late final AnimationController _dialVisibilityCtrl;
  late final AnimationController _morphPulseCtrl;
  final ValueNotifier<double> _morphOpacityNotifier = ValueNotifier<double>(
    0.0,
  );
  final ValueNotifier<bool> _dialAvoidTopNotifier = ValueNotifier<bool>(false);

  final Map<int, Offset> _activePointers = <int, Offset>{};
  double _anchorContinuousIndex = 0.0;
  double _pinchStartDistance = 0.0;
  Offset _pinchStartCenter = Offset.zero;
  Offset _pinchAnchorOffset = Offset.zero;
  Offset _pinchBaseTranslation = Offset.zero;
  Alignment _pinchAnchorFocal = Alignment.center;
  double _lastContinuousIndex = 0.0;
  int _lastMoveTimeUs = 0;
  int _lastSignificantMoveTimeUs = 0;
  double _velocityDetentsPerSec = 0.0;
  final List<({int timeUs, double z})> _velocitySamples =
      <({int timeUs, double z})>[];

  // 触感武装与防高频连振状态机
  bool _preTensionPositiveArmed = true;
  bool _preTensionNegativeArmed = true;
  bool _boundaryMinArmed = true;
  bool _boundaryMaxArmed = true;
  int _lastSnapHapticMs = -10000;
  int _lastSnapDirection = 0;
  int _lastBoundaryHapticMs = -10000;

  // 结算弹簧快照与版本令牌
  int _settleToken = 0;
  int _settleTargetIndex = 0;
  bool _settleNormalizedOnly = false;
  Alignment _settleStartFocal = Alignment.center;
  Offset _settleStartTranslation = Offset.zero;
  double _settleStartContinuous = 0.0;
  Timer? _dialHideTimer;
  bool _dialHideDeferred = false;
  Timer? _signalSettleTimer;

  bool get _isAlbumGridMode => widget.gridLayout != null;
  int get _maxIndex => widget.detents.length - 1;

  bool _detentsDiffer(
    List<PinchZoomDetent<T>> a,
    List<PinchZoomDetent<T>> b,
  ) {
    if (a.length != b.length) return true;
    for (var i = 0; i < a.length; i++) {
      if (a[i].value != b[i].value ||
          a[i].label != b[i].label ||
          (a[i].visualColumns - b[i].visualColumns).abs() > 0.001) {
        return true;
      }
    }
    return false;
  }

  double _visualScale({
    required List<PinchZoomDetent<T>> detents,
    required int committedIndex,
    required double continuousIndex,
  }) {
    final grid = widget.gridLayout;
    final width = grid == null ? null : context.size?.width;
    return DetentPinchMath.computeVisualScale(
      detents: detents,
      committedIndex: committedIndex,
      continuousIndex: continuousIndex,
      gridWidth: grid == null || width == null
          ? null
          : math.min(width, grid.maxWidth) - grid.horizontalInsets,
      spacing: grid?.spacing ?? 0,
    );
  }

  double _referenceSpanPxForViewport() {
    final media = MediaQuery.maybeSizeOf(context);
    if (media == null || media.shortestSide < 600.0) {
      return 180.0;
    }
    return (media.shortestSide * 0.46).clamp(220.0, 360.0);
  }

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
    WidgetsBinding.instance.addObserver(this);
    final initialIdx = _resolveIndexForValue(widget.activeValue);
    if (widget.controller == null) {
      _ownedController = DetentPinchZoomController<T>(
        detents: widget.detents,
        initialIndex: initialIdx,
      );
    } else if (_controller.progress.committedIndex != initialIdx ||
        _detentsDiffer(_controller.progress.detents, widget.detents)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _controller.progress.isInteracting) return;
        _syncControllerToIndex(
          _resolveIndexForValue(widget.activeValue),
          force: true,
        );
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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _cancelActivePinchImmediate();
    }
  }

  @override
  void didUpdateWidget(covariant DetentPinchZoomStage<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      final oldExternal = oldWidget.controller;
      if (oldExternal != null && oldExternal.isScrollLocked) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          oldExternal._setScrollLocked(false);
        });
      }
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
            _dialVisibilityCtrl.value > 0.0 ||
            _morphOpacityNotifier.value > 0.0 ||
            _signalSettleTimer != null)) {
      _abortPinchFromDidUpdate();
      return;
    }

    final targetIdx = _resolveIndexForValue(widget.activeValue);
    final current = _controller.progress;
    final bool detentsChanged = _detentsDiffer(current.detents, widget.detents);
    if (oldWidget.activeValue != widget.activeValue &&
        current.isSettling &&
        targetIdx != _settleTargetIndex) {
      // 结算期收到外部主动切档（例如点击顶栏胶囊）：立即中止旧弹簧并同步新档位，不吞顶栏点击。
      _settleToken++;
      _signalSettleTimer?.cancel();
      _signalSettleTimer = null;
      if (_settleCtrl.isAnimating) {
        _settleCtrl.stop();
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _controller.progress.isPinching) return;
        if (_activePointers.isEmpty) {
          _controller._setScrollLocked(false);
        }
        _syncControllerToIndex(
          _resolveIndexForValue(widget.activeValue),
          force: true,
        );
      });
    } else if (!current.isPinching && !current.isSettling) {
      if (current.committedIndex != targetIdx || detentsChanged) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _controller.progress.isInteracting) return;
          _syncControllerToIndex(
            _resolveIndexForValue(widget.activeValue),
            force: detentsChanged,
          );
        });
      }
    } else if (detentsChanged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final live = _controller.progress;
        final safeCommitted = live.committedIndex.clamp(0, _maxIndex);
        _controller._setProgress(
          live.copyWith(
            detents: List<PinchZoomDetent<T>>.unmodifiable(widget.detents),
            committedIndex: safeCommitted,
          ),
        );
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settleToken++;
    _activePointers.clear();
    _dialHideTimer?.cancel();
    _dialHideTimer = null;
    _signalSettleTimer?.cancel();
    _signalSettleTimer = null;
    _controller._setScrollLocked(false);
    _morphOpacityNotifier.dispose();
    _dialAvoidTopNotifier.dispose();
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
    final bool detentsChanged = _detentsDiffer(prev.detents, widget.detents);
    if (!force &&
        !detentsChanged &&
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
      unawaited(HapticsService.instance.trigger(cue, pinch: true));
    }
  }

  void _emitSnapHapticAndSound({int direction = 0}) {
    final now = _nowMs();
    final int elapsed = now - _lastSnapHapticMs;
    if (elapsed < widget.snapHapticCooldownMs) {
      return;
    }
    // 画册网格临界点来回微抖保护：短时间内方向反转往返抑制高频连振与连响。
    if (_isAlbumGridMode &&
        direction != 0 &&
        _lastSnapDirection != 0 &&
        direction != _lastSnapDirection &&
        elapsed < 120) {
      return;
    }
    _lastSnapHapticMs = now;
    if (direction != 0) _lastSnapDirection = direction;
    _emitHaptic(HapticCue.detentSnap);
    if (widget.soundEnabled) {
      if (widget.onSoundEffect != null) {
        widget.onSoundEffect!(AppSoundEffect.detentClick);
      } else {
        unawaited(SoundService.instance.playSfx(AppSoundEffect.detentClick));
      }
    }
  }

  void _emitBoundaryHaptic() {
    final now = _nowMs();
    // A second effect would cut off the click when one move crosses both gates.
    if (_isAlbumGridMode &&
        (now - _lastBoundaryHapticMs < 160 || now - _lastSnapHapticMs < 42)) {
      return;
    }
    _lastBoundaryHapticMs = now;
    _emitHaptic(HapticCue.boundaryThud);
  }

  static const double _albumMaxPanX = 44.0;
  static const double _albumMaxPanY = 56.0;

  static double _softClamp(double value, double maxAbs) {
    if (maxAbs <= 0.0) return 0.0;
    final double x = value / maxAbs;
    // tanh(x) = (e^(2x) - 1) / (e^(2x) + 1)，在 0 处斜率为 1.0，平滑收敛无撞墙感。
    final double e2x = math.exp((2.0 * x).clamp(-16.0, 16.0));
    return maxAbs * ((e2x - 1.0) / (e2x + 1.0));
  }

  /// `_softClamp` 的精确逆映射：`atanh(y / M) * M`，确保重锚与半途接管后
  /// 零增量不发生二次压缩反跳。
  static double _invSoftClamp(double clampedValue, double maxAbs) {
    if (maxAbs <= 0.0) return 0.0;
    final double u = (clampedValue / maxAbs).clamp(-0.9999, 0.9999);
    return 0.5 * maxAbs * math.log((1.0 + u) / (1.0 - u));
  }

  double _unclampedAnchorIndex(double continuousIndex) {
    if (continuousIndex < 0.0) {
      return -DetentPinchMath.invRubberBand(-continuousIndex);
    }
    if (continuousIndex > _maxIndex) {
      return _maxIndex +
          DetentPinchMath.invRubberBand(continuousIndex - _maxIndex);
    }
    return continuousIndex;
  }

  void _resetVelocitySamples(int timeUs, double z) {
    _velocitySamples
      ..clear()
      ..add((timeUs: timeUs, z: z));
    _lastContinuousIndex = z;
    _lastMoveTimeUs = timeUs;
    _lastSignificantMoveTimeUs = 0;
    _velocityDetentsPerSec = 0.0;
  }

  void _recordVelocitySample(int timeUs, double z) {
    final double deltaZ = z - _lastContinuousIndex;
    if (deltaZ.abs() > 0.002) {
      _lastSignificantMoveTimeUs = timeUs;
    }
    if (_velocitySamples.isNotEmpty && timeUs <= _velocitySamples.last.timeUs) {
      _velocitySamples[_velocitySamples.length - 1] = (
        timeUs: _velocitySamples.last.timeUs,
        z: z,
      );
    } else {
      _velocitySamples.add((timeUs: timeUs, z: z));
      if (_velocitySamples.length > 12) {
        _velocitySamples.removeAt(0);
      }
    }
    // 剔除超过 95ms 的陈旧样本。
    final int cutoffUs = timeUs - 95000;
    while (_velocitySamples.length > 2 &&
        _velocitySamples.first.timeUs < cutoffUs) {
      _velocitySamples.removeAt(0);
    }

    final int dtUs = timeUs - _lastMoveTimeUs;
    if (_isAlbumGridMode) {
      _velocityDetentsPerSec = _estimateWindowVelocity(timeUs);
    } else if (dtUs > 0) {
      final double instVel = (deltaZ / dtUs) * 1000000.0;
      _velocityDetentsPerSec = _velocityDetentsPerSec * 0.52 + instVel * 0.48;
    }
    _lastContinuousIndex = z;
    _lastMoveTimeUs = timeUs;
  }

  double _estimateWindowVelocity(int referenceTimeUs) {
    if (_velocitySamples.length < 2) return 0.0;
    // 若最后一次显著移动距当前/松手已超过停顿窗口，速度自然归零，杜绝停手后陈旧速度误切档。
    if (_lastSignificantMoveTimeUs > 0 &&
        referenceTimeUs >= _lastSignificantMoveTimeUs) {
      final int idleUs = referenceTimeUs - _lastSignificantMoveTimeUs;
      if (idleUs >= 85000) return 0.0;
      final double idleFactor = idleUs <= 40000
          ? 1.0
          : (1.0 - (idleUs - 40000) / 45000.0).clamp(0.0, 1.0);
      return _computeRawWindowVelocity() * idleFactor;
    }
    return _computeRawWindowVelocity();
  }

  double _computeRawWindowVelocity() {
    if (_velocitySamples.length < 2) return 0.0;
    final first = _velocitySamples.first;
    final last = _velocitySamples.last;
    final int spanUs = last.timeUs - first.timeUs;
    if (spanUs < 4000) return 0.0;
    final double overallDz = last.z - first.z;
    final double overallVel = (overallDz / spanUs) * 1000000.0;
    // 检测末端方向反转（犹豫回撤）：降低惯性权重避免按旧方向误切档。
    if (_velocitySamples.length >= 3) {
      final prev = _velocitySamples[_velocitySamples.length - 2];
      final int tailUs = last.timeUs - prev.timeUs;
      final double tailDz = last.z - prev.z;
      if (tailUs >= 4000 &&
          overallDz.abs() > 0.01 &&
          tailDz.abs() > 0.012 &&
          tailDz.sign != overallDz.sign) {
        final double tailVel = (tailDz / tailUs) * 1000000.0;
        return (tailVel * 0.45).clamp(-4.0, 4.0);
      }
    }
    return overallVel.clamp(-6.0, 6.0);
  }

  void _updateDialAvoidTop(Offset globalCenter) {
    if (!_isAlbumGridMode) {
      if (_dialAvoidTopNotifier.value) _dialAvoidTopNotifier.value = false;
      return;
    }
    final renderObj = context.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return;
    final local = renderObj.globalToLocal(globalCenter);
    final bool shouldAvoid =
        renderObj.size.height >= 300.0 &&
        local.dy < widget.dialTopInset + 104.0;
    if (_dialAvoidTopNotifier.value != shouldAvoid) {
      _dialAvoidTopNotifier.value = shouldAvoid;
    }
  }

  void _showOpticalDial() {
    if (!widget.showOpticalDial) return;
    _dialHideTimer?.cancel();
    _dialHideTimer = null;
    _dialHideDeferred = false;
    if (AppMotion.reduceMotionOf(context)) {
      _dialVisibilityCtrl.value = 1.0;
    } else if (_dialVisibilityCtrl.status != AnimationStatus.forward &&
        _dialVisibilityCtrl.value < 1.0) {
      unawaited(_dialVisibilityCtrl.forward());
    }
  }

  void _scheduleHideOpticalDial({Duration? delayOverride}) {
    if (!widget.showOpticalDial) return;
    _dialHideTimer?.cancel();
    _dialHideDeferred = false;
    _dialHideTimer = Timer(delayOverride ?? widget.dialFadeDelay, () {
      _dialHideTimer = null;
      if (!mounted || _controller.progress.isPinching) return;
      // 画册网格归位尚未完成时不提前淡出，待归位完成后再平滑收起；时间线保持原定 550ms 淡出节奏。
      if (_isAlbumGridMode && _controller.progress.isSettling) {
        _dialHideDeferred = true;
        return;
      }
      if (AppMotion.reduceMotionOf(context)) {
        _dialVisibilityCtrl.value = 0.0;
      } else {
        unawaited(_dialVisibilityCtrl.reverse());
      }
    });
  }

  void _triggerMorphPulse() {
    // Repeated canvas pulses make a continuous album pinch look like flashes.
    if (widget.gridLayout != null || AppMotion.reduceMotionOf(context)) return;
    _morphPulseCtrl.stop();
    unawaited(_morphPulseCtrl.forward(from: 0.0));
  }

  void _onMorphTick() {
    if (!mounted) return;
    final double pulse = (1.0 - _morphPulseCtrl.value).clamp(0.0, 1.0);
    final double opacity = pulse * 0.26;
    if (opacity <= 0.001) {
      if (_morphOpacityNotifier.value != 0.0) {
        _morphOpacityNotifier.value = 0.0;
      }
    } else if ((_morphOpacityNotifier.value - opacity).abs() > 0.002) {
      _morphOpacityNotifier.value = opacity;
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
    // 画册网格允许边角列与首尾行完整对齐 [-1, 1]，消除边缘焦点偏心。
    final double limit = _isAlbumGridMode ? 1.0 : 0.85;
    final ax = ((local.dx / w) * 2.0 - 1.0).clamp(-limit, limit);
    final ay = ((local.dy / h) * 2.0 - 1.0).clamp(-limit, limit);
    return Alignment(ax, ay);
  }

  void _cancelActivePinchImmediate() {
    if (_controller.progress.isPinching) widget.onPinchEnd?.call();
    _activePointers.clear();
    _pinchAnchorOffset = Offset.zero;
    _pinchBaseTranslation = Offset.zero;
    _settleNormalizedOnly = false;
    _settleToken++;
    _signalSettleTimer?.cancel();
    _signalSettleTimer = null;
    if (_settleCtrl.isAnimating) {
      _settleCtrl.stop();
    }
    if (_morphPulseCtrl.isAnimating) {
      _morphPulseCtrl.stop();
    }
    if (_morphOpacityNotifier.value != 0.0) {
      _morphOpacityNotifier.value = 0.0;
    }
    _dialHideTimer?.cancel();
    _dialHideTimer = null;
    if (_dialVisibilityCtrl.value > 0.0 || _dialVisibilityCtrl.isAnimating) {
      _dialVisibilityCtrl.value = 0.0;
    }
    _controller._setScrollLocked(false);
    if (_controller.progress.isInteracting) {
      _syncControllerToIndex(
        _controller.progress.committedIndex.clamp(0, _maxIndex),
        force: true,
      );
    }
  }

  void _abortPinchFromDidUpdate() {
    final wasPinching = _controller.progress.isPinching;
    _activePointers.clear();
    _pinchAnchorOffset = Offset.zero;
    _pinchBaseTranslation = Offset.zero;
    _settleNormalizedOnly = false;
    _settleToken++;
    _signalSettleTimer?.cancel();
    _signalSettleTimer = null;
    _settleCtrl.stop();
    _morphPulseCtrl.stop();
    _dialHideTimer?.cancel();
    _dialHideTimer = null;

    final bool needsNotifierReset =
        _controller.isScrollLocked ||
        _controller.progress.isInteracting ||
        _dialVisibilityCtrl.value > 0.0 ||
        _morphOpacityNotifier.value > 0.0;
    if (!needsNotifierReset) return;

    // 避免在 didUpdateWidget（build 期间）同步写 ValueNotifier / AnimationController 触发 markNeedsBuild 报错。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (wasPinching) widget.onPinchEnd?.call();
      _controller._setScrollLocked(false);
      _syncControllerToIndex(_resolveIndexForValue(widget.activeValue));
      if (_morphOpacityNotifier.value != 0.0) {
        _morphOpacityNotifier.value = 0.0;
      }
      if (_dialVisibilityCtrl.value > 0.0) {
        _dialVisibilityCtrl.value = 0.0;
      }
    });
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.enabled) return;
    if (_activePointers.isEmpty) widget.onFirstContact?.call();
    _activePointers[event.pointer] = event.position;

    if (_activePointers.length >= 2) {
      // 零 setState 瞬间锁定子滚屏！
      _controller._setScrollLocked(true);
    }

    if (_activePointers.length == 2) {
      _signalSettleTimer?.cancel();
      _signalSettleTimer = null;
      // 若正在弹簧回位半途，立即递增令牌打断并无缝续接当前位移与进度！
      _settleToken++;
      _settleNormalizedOnly = false;
      if (_settleCtrl.isAnimating) {
        _settleCtrl.stop();
      }
      final pts = _activePointers.values.toList(growable: false);
      final dist = (pts[0] - pts[1]).distance;
      final center = (pts[0] + pts[1]) * 0.5;
      final prev = _controller.progress;
      final bool resumingFromSettle = prev.isSettling;
      final bool reduceMotion = AppMotion.reduceMotionOf(context);
      final int safeCommitted = prev.committedIndex.clamp(0, _maxIndex);

      widget.onPinchStart?.call(center);
      _pinchStartDistance = math.max(DetentPinchMath.minAnchorDistance, dist);
      _pinchStartCenter = center;
      final double initialContinuousIndex = resumingFromSettle
          ? prev.continuousIndex
          : safeCommitted.toDouble();
      _anchorContinuousIndex = resumingFromSettle && _isAlbumGridMode
          ? _unclampedAnchorIndex(initialContinuousIndex)
          : initialContinuousIndex;
      Alignment focalAlign = _focalAlignmentFor(center);
      final List<PinchZoomDetent<T>> activeDetents =
          List<PinchZoomDetent<T>>.unmodifiable(widget.detents);
      final double initialScale = reduceMotion
          ? 1.0
          : _visualScale(
              detents: activeDetents,
              committedIndex: safeCommitted,
              continuousIndex: initialContinuousIndex,
            );
      Offset initialDisplayTranslation = Offset.zero;
      if (resumingFromSettle && !reduceMotion) {
        if (_isAlbumGridMode) {
          // 归位半途接管：反解第二次落点在未缩放布局坐标系中的精确内容坐标 contentPx，
          // 令新锚点对齐 contentPx、新平移补偿为 localCenter - contentPx：
          // 1) 接管瞬间矩阵与旧矩阵严格恒等（全屏 0 跳变，绝不截断）；
          // 2) 后续继续缩放或反向换列（scale 突变）时，新落点始终锁定在 localCenter（0 跳变）；
          // 3) 将接管补偿存入 _pinchAnchorOffset，后续本轮新增拖动从 Offset.zero 单独限幅。
          final renderObj = context.findRenderObject();
          if (renderObj is RenderBox &&
              renderObj.hasSize &&
              initialScale.abs() > 1e-4) {
            final Size size = renderObj.size;
            final Offset localCenter = renderObj.globalToLocal(center);
            final Offset oldFocalPx = prev.focalAlignment.alongSize(size);
            final Offset contentPx =
                (localCenter -
                    oldFocalPx * (1.0 - initialScale) -
                    prev.focalTranslation) /
                initialScale;
            final double w = math.max(1.0, size.width);
            final double h = math.max(1.0, size.height);
            focalAlign = Alignment(
              (contentPx.dx / w) * 2.0 - 1.0,
              (contentPx.dy / h) * 2.0 - 1.0,
            );
            initialDisplayTranslation = localCenter - contentPx;
          } else {
            initialDisplayTranslation = prev.focalTranslation;
          }
          _pinchAnchorOffset = initialDisplayTranslation;
          _pinchBaseTranslation = Offset.zero;
        } else {
          _pinchAnchorOffset = Offset.zero;
          initialDisplayTranslation = prev.focalTranslation;
          _pinchBaseTranslation = prev.focalTranslation;
        }
      } else {
        _pinchAnchorOffset = Offset.zero;
        _pinchBaseTranslation = Offset.zero;
      }
      _pinchAnchorFocal = focalAlign;
      _resetVelocitySamples(
        event.timeStamp.inMicroseconds,
        initialContinuousIndex,
      );
      _lastSnapDirection = 0;
      _preTensionPositiveArmed = true;
      _preTensionNegativeArmed = true;
      final double boundaryThreshold = _isAlbumGridMode
          ? 0.14
          : DetentPinchMath.boundaryThudThreshold;
      _boundaryMinArmed = prev.continuousIndex > -boundaryThreshold;
      _boundaryMaxArmed = prev.continuousIndex < _maxIndex + boundaryThreshold;
      _updateDialAvoidTop(center);

      _controller._setProgress(
        prev.copyWith(
          detents: activeDetents,
          committedIndex: safeCommitted,
          isPinching: true,
          isSettling: false,
          continuousIndex: initialContinuousIndex,
          focalAlignment: focalAlign,
          focalTranslation: initialDisplayTranslation,
          visualScale: initialScale,
          boundaryTension: DetentPinchMath.computeBoundaryTension(
            continuousIndex: initialContinuousIndex,
            maxIndex: _maxIndex,
          ),
        ),
      );
      _showOpticalDial();
    }
  }

  /// V11.1 平板触控板/键鼠缩放信号支持（`PointerScaleEvent` 与按住 Ctrl/Meta 的 `PointerScrollEvent`）。
  void _handlePointerSignal(PointerSignalEvent event) {
    if (!widget.enabled || _activePointers.length >= 2) return;
    double deltaDetents = 0.0;
    if (event is PointerScaleEvent) {
      if (event.scale <= 0.0 || (event.scale - 1.0).abs() < 0.002) return;
      deltaDetents = -(math.log(event.scale) / math.ln2) / widget.stepLog2;
    } else if (event is PointerScrollEvent) {
      final keys = HardwareKeyboard.instance.logicalKeysPressed;
      final bool zoomModifierPressed =
          keys.contains(LogicalKeyboardKey.controlLeft) ||
          keys.contains(LogicalKeyboardKey.controlRight) ||
          keys.contains(LogicalKeyboardKey.metaLeft) ||
          keys.contains(LogicalKeyboardKey.metaRight);
      if (!zoomModifierPressed || event.scrollDelta.dy.abs() < 0.5) return;
      deltaDetents = (event.scrollDelta.dy / 160.0).clamp(-0.85, 0.85);
    } else {
      return;
    }

    // 通过 PointerSignalResolver 注册消费该信号，阻止 Ctrl/Meta+滚轮穿透滚动底层列表。
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!mounted || !widget.enabled || _activePointers.length >= 2) return;
      _applyPointerSignalZoom(
        position: event.position,
        deltaDetents: deltaDetents,
      );
    });
  }

  void _applyPointerSignalZoom({
    required Offset position,
    required double deltaDetents,
  }) {
    _signalSettleTimer?.cancel();
    _settleToken++;
    _settleNormalizedOnly = false;
    _pinchAnchorOffset = Offset.zero;
    _pinchBaseTranslation = Offset.zero;
    if (_settleCtrl.isAnimating) {
      _settleCtrl.stop();
    }

    final current = _controller.progress;
    final List<PinchZoomDetent<T>> activeDetents =
        List<PinchZoomDetent<T>>.unmodifiable(widget.detents);
    int committed = current.committedIndex.clamp(0, _maxIndex);
    final double baseContinuous = current.isInteracting
        ? current.continuousIndex
        : committed.toDouble();
    final double raw = baseContinuous + deltaDetents;
    final double nextContinuous = raw < 0.0
        ? -DetentPinchMath.rubberBand(-raw)
        : (raw > _maxIndex
              ? _maxIndex + DetentPinchMath.rubberBand(raw - _maxIndex)
              : raw);
    final Alignment focalAlign = _focalAlignmentFor(position);
    final int resolvedCommitted = DetentPinchMath.resolveCommittedIndex(
      currentCommitted: committed,
      continuousIndex: nextContinuous,
      maxIndex: _maxIndex,
    ).clamp(0, _maxIndex);
    if (resolvedCommitted != committed) {
      final T prevValue = activeDetents[committed].value;
      committed = resolvedCommitted;
      _emitSnapHapticAndSound();
      _triggerMorphPulse();
      final T nextValue = activeDetents[committed].value;
      widget.onDetentTransition?.call(prevValue, nextValue, focalAlign);
      widget.onDetentChanged(nextValue);
    }

    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final double scale = reduceMotion
        ? 1.0
        : _visualScale(
            detents: activeDetents,
            committedIndex: committed,
            continuousIndex: nextContinuous,
          );
    _controller._setProgress(
      current.copyWith(
        detents: activeDetents,
        committedIndex: committed,
        continuousIndex: nextContinuous,
        isPinching: true,
        isSettling: false,
        visualScale: scale,
        focalAlignment: focalAlign,
        focalTranslation: Offset.zero,
        boundaryTension: DetentPinchMath.computeBoundaryTension(
          continuousIndex: nextContinuous,
          maxIndex: _maxIndex,
        ),
      ),
    );
    _showOpticalDial();

    _signalSettleTimer = Timer(const Duration(milliseconds: 140), () {
      _signalSettleTimer = null;
      if (!mounted || !widget.enabled || _activePointers.length >= 2) return;
      final latest = _controller.progress;
      final int safeCommitted = latest.committedIndex.clamp(0, _maxIndex);
      final int targetIdx = latest.continuousIndex.round().clamp(0, _maxIndex);
      if (targetIdx != safeCommitted) {
        final T prevValue = widget.detents[safeCommitted].value;
        final T nextValue = widget.detents[targetIdx].value;
        _emitSnapHapticAndSound();
        _triggerMorphPulse();
        widget.onDetentTransition?.call(
          prevValue,
          nextValue,
          latest.focalAlignment,
        );
        widget.onDetentChanged(nextValue);
      }
      if (AppMotion.reduceMotionOf(context)) {
        _settleToken++;
        _syncControllerToIndex(targetIdx, force: true);
        _scheduleHideOpticalDial();
        return;
      }
      _settleTargetIndex = targetIdx;
      _settleStartContinuous = latest.continuousIndex;
      _settleStartFocal = latest.focalAlignment;
      _settleStartTranslation = Offset.zero;
      _controller._setProgress(
        latest.copyWith(
          committedIndex: targetIdx,
          isPinching: false,
          isSettling: true,
        ),
      );
      _settleCtrl.value = latest.continuousIndex;
      _scheduleHideOpticalDial();
      final simulation = SpringSimulation(
        _settleSpring,
        latest.continuousIndex,
        targetIdx.toDouble(),
        0.0,
      );
      final int token = ++_settleToken;
      unawaited(
        _settleCtrl.animateWith(simulation).whenComplete(() {
          if (!mounted ||
              token != _settleToken ||
              _controller.progress.isPinching) {
            return;
          }
          _syncControllerToIndex(_settleTargetIndex, force: true);
        }),
      );
    });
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
      referenceSpanPx: _referenceSpanPxForViewport(),
      directTracking: _isAlbumGridMode,
    );

    // 计算平滑残余速度矢量（档 / 秒）
    final int nowUs = event.timeStamp.inMicroseconds;
    _recordVelocitySample(nowUs, nextContinuous);

    int committed = current.committedIndex.clamp(0, _maxIndex);

    // 1) 四阶触感 · 第一阶：画册网格关闭未跨档预振动以消除机械感；时间线保持原四阶触感。
    if (!_isAlbumGridMode) {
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
    }

    // 2) 双向迟滞精准越槛落槽 + 防黏连棘轮 + 可选微声效
    final int resolvedCommitted = DetentPinchMath.resolveCommittedIndex(
      currentCommitted: committed,
      continuousIndex: nextContinuous,
      maxIndex: _maxIndex,
    ).clamp(0, _maxIndex);
    // 画册网格保持固定缩放锚点以彻底消除平移反向漂移与跨档跳变；时间线沿用实时焦点对齐。
    final Alignment focalAlign = _isAlbumGridMode
        ? _pinchAnchorFocal
        : _focalAlignmentFor(center);
    final bool didSwitchDetent = resolvedCommitted != committed;
    if (didSwitchDetent) {
      final int switchDir = (resolvedCommitted - committed).sign;
      final T prevValue = widget.detents[committed].value;
      committed = resolvedCommitted;
      _preTensionPositiveArmed = true;
      _preTensionNegativeArmed = true;
      _emitSnapHapticAndSound(direction: switchDir);
      _triggerMorphPulse();
      final T nextValue = widget.detents[committed].value;
      widget.onDetentTransition?.call(prevValue, nextValue, focalAlign);
      widget.onDetentChanged(nextValue);
    }

    // 3) 两端非线性橡胶阻力峰柔撞（与普通换档触感区分，且带回退重武装与冷却防连振）
    final double boundaryThreshold = _isAlbumGridMode
        ? 0.14
        : DetentPinchMath.boundaryThudThreshold;
    final double boundaryRearm = _isAlbumGridMode ? 0.03 : 0.04;
    if (nextContinuous <= -boundaryThreshold) {
      if (_boundaryMinArmed) {
        _boundaryMinArmed = false;
        _emitBoundaryHaptic();
      }
    } else if (nextContinuous > -boundaryRearm) {
      _boundaryMinArmed = true;
    }
    if (nextContinuous >= _maxIndex + boundaryThreshold) {
      if (_boundaryMaxArmed) {
        _boundaryMaxArmed = false;
        _emitBoundaryHaptic();
      }
    } else if (nextContinuous < _maxIndex + boundaryRearm) {
      _boundaryMaxArmed = true;
    }

    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final double scale = reduceMotion
        ? 1.0
        : _visualScale(
            detents: widget.detents,
            committedIndex: committed,
            continuousIndex: nextContinuous,
          );
    // 伴随双指中心偏移的跟手平移：画册使用软限幅正向跟手（跨档 0 跳变），时间线保持原 24% 限幅。
    final Offset rawDrift = center - _pinchStartCenter;
    final Offset focalTrans = reduceMotion
        ? Offset.zero
        : (_isAlbumGridMode
              ? _pinchAnchorOffset +
                    Offset(
                      _softClamp(
                        _pinchBaseTranslation.dx + rawDrift.dx * 0.62,
                        _albumMaxPanX,
                      ),
                      _softClamp(
                        _pinchBaseTranslation.dy + rawDrift.dy * 0.68,
                        _albumMaxPanY,
                      ),
                    )
              : Offset(
                  (_pinchBaseTranslation.dx + rawDrift.dx * 0.24).clamp(
                    -26.0,
                    26.0,
                  ),
                  (_pinchBaseTranslation.dy + rawDrift.dy * 0.24).clamp(
                    -26.0,
                    26.0,
                  ),
                ));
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

  void _handlePointerUpOrCancel(
    int pointerId, {
    int? timeStampUs,
    bool isCancel = false,
  }) {
    _activePointers.remove(pointerId);
    if (_activePointers.length > 2) return;
    if (_activePointers.length == 2) {
      // 3+ 指介入后抬起至剩余 2 指：保持当前缩放锚点与平移基准，仅重锚距离与中心，零跳变续接。
      final pts = _activePointers.values.toList(growable: false);
      final dist = (pts[0] - pts[1]).distance;
      final center = (pts[0] + pts[1]) * 0.5;
      final current = _controller.progress;
      _pinchStartDistance = math.max(DetentPinchMath.minAnchorDistance, dist);
      _pinchStartCenter = center;
      // 仅对本轮新增拖动分量反解线性基底，完整保留换区接管的 _pinchAnchorOffset，
      // 避免重锚后再次经过 _softClamp 造成反跳或截断。
      if (_isAlbumGridMode) {
        final Offset currentDrag =
            current.focalTranslation - _pinchAnchorOffset;
        _pinchBaseTranslation = Offset(
          _invSoftClamp(currentDrag.dx, _albumMaxPanX),
          _invSoftClamp(currentDrag.dy, _albumMaxPanY),
        );
      } else {
        _pinchBaseTranslation = current.focalTranslation;
      }
      _pinchAnchorFocal = current.focalAlignment;
      _anchorContinuousIndex = _isAlbumGridMode
          ? _unclampedAnchorIndex(current.continuousIndex)
          : current.continuousIndex;
      _resetVelocitySamples(
        timeStampUs ?? _lastMoveTimeUs,
        current.continuousIndex,
      );
      if (!current.isPinching) {
        _controller._setProgress(
          current.copyWith(
            isPinching: true,
            isSettling: false,
            focalAlignment: _isAlbumGridMode
                ? _pinchAnchorFocal
                : _focalAlignmentFor(center),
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

    final int safeCommitted = current.committedIndex.clamp(0, _maxIndex);
    final double effectiveReleaseVel = isCancel
        ? 0.0
        : (_isAlbumGridMode
              ? _estimateWindowVelocity(timeStampUs ?? _lastMoveTimeUs)
              : _velocityDetentsPerSec);

    // PointerCancel 强制回正到当前已提交档位，绝不借残余速度误切档；正常松手由物理速度矢量决策落槽。
    final int targetIdx = isCancel
        ? safeCommitted
        : DetentPinchMath.resolveReleaseTargetIndex(
            committedIndex: safeCommitted,
            continuousIndex: current.continuousIndex,
            velocityDetentsPerSec: effectiveReleaseVel,
            maxIndex: _maxIndex,
            preferCommittedBias: _isAlbumGridMode,
          ).clamp(0, _maxIndex);

    if (!isCancel && targetIdx != safeCommitted) {
      final int switchDir = (targetIdx - safeCommitted).sign;
      final T prevValue = widget.detents[safeCommitted].value;
      final T nextValue = widget.detents[targetIdx].value;
      _emitSnapHapticAndSound(direction: switchDir);
      _triggerMorphPulse();
      widget.onDetentTransition?.call(
        prevValue,
        nextValue,
        current.focalAlignment,
      );
      widget.onDetentChanged(nextValue);
    }

    widget.onPinchEnd?.call();
    // 仅当全部手指离开时立即解锁滚屏，否则保持锁定直至最后一指抬起。
    if (_activePointers.isEmpty) {
      _controller._setScrollLocked(false);
    }

    if (AppMotion.reduceMotionOf(context) ||
        (current.continuousIndex - targetIdx).abs() < 0.002 &&
            current.focalTranslation.distance < 0.5) {
      _settleToken++;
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
    // 松手即启动浮标倒计时，若到期时尚在归位则由归位完成回调接力优雅收起。
    _scheduleHideOpticalDial();
    final bool isBoundaryRebound =
        current.continuousIndex < 0.0 || current.continuousIndex > _maxIndex;
    double releaseVelocity;
    if (isCancel) {
      releaseVelocity = 0.0;
    } else if (_isAlbumGridMode) {
      final double remainingDist =
          (targetIdx.toDouble() - current.continuousIndex).abs();
      final double settleDir = (targetIdx.toDouble() - current.continuousIndex)
          .sign;
      // 基于临界/过阻尼弹簧较小衰减特征根约束相对剩余距离的最大初速度：
      // 数学保证 |v0| <= 0.9 * r1 * d 时任意快速松手均严格单调收敛、零过冲回弹。
      final double maxNoOvershootVel =
          (isBoundaryRebound ? 11.5 : 13.5) * remainingDist;
      final double velCap = math.min(
        isBoundaryRebound ? 2.5 : 4.5,
        maxNoOvershootVel,
      );
      if (effectiveReleaseVel * settleDir > 0.0) {
        releaseVelocity = effectiveReleaseVel.clamp(-velCap, velCap);
      } else {
        // 反向或越界外向初速度归零：让弹簧立即单调平稳收口。
        releaseVelocity = 0.0;
      }
    } else {
      releaseVelocity = effectiveReleaseVel.clamp(-6.0, 6.0);
    }

    final SpringDescription spring = _isAlbumGridMode
        ? (isBoundaryRebound ? _albumBoundarySpring : _albumSettleSpring)
        : _settleSpring;
    final double settleSpan = (targetIdx.toDouble() - current.continuousIndex)
        .abs();
    final bool useNormalizedSettle =
        _isAlbumGridMode &&
        settleSpan < 0.04 &&
        current.focalTranslation.distance >= 0.5;
    _settleNormalizedOnly = useNormalizedSettle;
    final SpringSimulation simulation;
    if (useNormalizedSettle) {
      _settleCtrl.value = 0.0;
      simulation = SpringSimulation(spring, 0.0, 1.0, 0.0);
    } else {
      simulation = SpringSimulation(
        spring,
        current.continuousIndex,
        targetIdx.toDouble(),
        releaseVelocity,
      );
    }
    final int token = ++_settleToken;
    unawaited(
      _settleCtrl.animateWith(simulation).whenComplete(() {
        if (!mounted ||
            token != _settleToken ||
            _controller.progress.isPinching) {
          return;
        }
        if (_activePointers.isEmpty) {
          _controller._setScrollLocked(false);
        }
        _syncControllerToIndex(_settleTargetIndex, force: true);
        if (_dialHideDeferred && _dialVisibilityCtrl.value > 0.0) {
          _dialHideDeferred = false;
          _scheduleHideOpticalDial(
            delayOverride: const Duration(milliseconds: 220),
          );
        }
      }),
    );
  }

  void _onSettleTick() {
    if (!mounted) return;
    final current = _controller.progress;
    if (!current.isSettling) return;

    final int safeTarget = _settleTargetIndex.clamp(0, _maxIndex);
    final double z;
    final double t;
    if (_settleNormalizedOnly) {
      t = _settleCtrl.value.clamp(0.0, 1.0);
      z = _settleStartContinuous + (safeTarget - _settleStartContinuous) * t;
    } else {
      z = _settleCtrl.value;
      final double totalDist = (_settleStartContinuous - safeTarget).abs();
      final double remaining = (z - safeTarget).abs();
      t = totalDist < 0.001
          ? 1.0
          : (1.0 - (remaining / totalDist)).clamp(0.0, 1.0);
    }

    final double scale = _visualScale(
      detents: widget.detents,
      committedIndex: safeTarget,
      continuousIndex: z,
    );
    // 画册模式归位时保持缩放焦点不变（随着 scale -> 1.0 自然归零），彻底消除非中心焦点甩尾。
    final Alignment focal = _isAlbumGridMode
        ? _settleStartFocal
        : Alignment.lerp(_settleStartFocal, Alignment.center, t)!;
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
        committedIndex: safeTarget,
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
        isCancel: false,
      ),
      onPointerCancel: (e) => _handlePointerUpOrCancel(
        e.pointer,
        timeStampUs: e.timeStamp.inMicroseconds,
        isCancel: true,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // RepaintBoundary 下沉至 Transform 内部：120Hz 缩放仅变更 TransformLayer 矩阵，内部网格零重录 DisplayList。
          ValueListenableBuilder<PinchZoomProgress<T>>(
            valueListenable: _controller.progressListenable,
            builder: (context, progress, staticChild) {
              // Album grids transform their own sliver below the pinned controls.
              if (widget.gridLayout != null) return staticChild!;
              return Transform(
                alignment: progress.focalAlignment,
                transform: _buildTransformMatrix(progress),
                child: staticChild,
              );
            },
            child: RepaintBoundary(child: stageContent),
          ),
          // 跨档瞬间极轻光学交叉融合薄纱（独立 ValueNotifier 驱动，绝不惊动主 Transform 与顶栏）
          Positioned.fill(
            child: IgnorePointer(
              child: ValueListenableBuilder<double>(
                valueListenable: _morphOpacityNotifier,
                builder: (context, alpha, _) {
                  if (alpha <= 0.001) return const SizedBox.shrink();
                  return ColoredBox(
                    color: widget.theme.canvasBase.withValues(alpha: alpha),
                  );
                },
              ),
            ),
          ),
          // 顶部极净纯色光学刻度浮标（双指显影，顶部焦点自动底部避让防遮挡，柔和缓动淡入淡出）
          if (widget.showOpticalDial)
            Positioned.fill(
              child: IgnorePointer(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _dialAvoidTopNotifier,
                  builder: (context, avoidTop, dialAnimated) {
                    final double bottomInset =
                        MediaQuery.paddingOf(context).bottom + 24.0;
                    return Padding(
                      padding: EdgeInsets.only(
                        top: avoidTop ? 0.0 : widget.dialTopInset,
                        bottom: avoidTop ? bottomInset : 0.0,
                        left: 16.0,
                        right: 16.0,
                      ),
                      child: Align(
                        alignment: avoidTop
                            ? Alignment.bottomCenter
                            : Alignment.topCenter,
                        child: dialAnimated,
                      ),
                    );
                  },
                  child: AnimatedBuilder(
                    animation: _dialVisibilityCtrl,
                    child: _OpticalDetentDialPill<T>(
                      highlightCommitted: widget.gridLayout != null,
                      key: const Key('detent_pinch_dial_overlay'),
                      theme: widget.theme,
                      progressListenable: _controller.progressListenable,
                    ),
                    builder: (context, dialChild) {
                      final double rawVis = _dialVisibilityCtrl.value;
                      final bool activeForward =
                          _dialVisibilityCtrl.status == AnimationStatus.forward;
                      if (rawVis <= 0.004 && !activeForward) {
                        return const SizedBox.shrink();
                      }
                      final double easedVis =
                          _dialVisibilityCtrl.status == AnimationStatus.reverse
                          ? Curves.easeInCubic.transform(rawVis)
                          : Curves.easeOutCubic.transform(rawVis);
                      final double slideDir = _dialAvoidTopNotifier.value
                          ? 1.0
                          : -1.0;
                      return Opacity(
                        opacity: easedVis.clamp(0.0, 1.0),
                        child: Transform.translate(
                          offset: Offset(0, (1.0 - easedVis) * 5.0 * slideDir),
                          child: dialChild,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          // 顶层透明 PointerSignal 监听：hitTest 返回 false 零遮挡透传点击，但抢在子 Scrollable
          // 之前收到 Ctrl/Meta+滚轮与触控板缩放信号，经 PointerSignalResolver 消费阻止列表穿透滚动。
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerSignal: _handlePointerSignal,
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
  final bool highlightCommitted;

  const _OpticalDetentDialPill({
    required this.highlightCommitted,
    super.key,
    required this.theme,
    required this.progressListenable,
  });

  final AdaptivePhotoTheme theme;
  final ValueListenable<PinchZoomProgress<T>> progressListenable;

  @override
  Widget build(BuildContext context) {
    final TextScaler labelTextScaler = MediaQuery.textScalerOf(
      context,
    ).clamp(maxScaleFactor: 1.35);
    // 将外层 OpticalSurfaceCard 固定于 ValueListenableBuilder 之外，避免 120Hz 重绘阴影与受光 Shader。
    return RepaintBoundary(
      child: OpticalSurfaceCard(
        theme: theme,
        borderRadius: 18,
        compact: true,
        elevation: 1.0,
        color: theme.cardSurfaceBg.withValues(
          alpha: theme.isLight ? 0.96 : 0.94,
        ),
        padding: const EdgeInsets.fromLTRB(12, 7, 12, 6),
        child: RepaintBoundary(
          child: ValueListenableBuilder<PinchZoomProgress<T>>(
            valueListenable: progressListenable,
            builder: (context, progress, _) {
              final detents = progress.detents;
              final double continuous = progress.continuousIndex;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        for (var i = 0; i < detents.length; i++) ...<Widget>[
                          if (i > 0)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              child: Text(
                                '·',
                                maxLines: 1,
                                softWrap: false,
                                textScaler: labelTextScaler,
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
                            highlight: highlightCommitted
                                ? (i == progress.committedIndex ? 1.0 : 0.0)
                                : (1.0 - (continuous - i).abs()).clamp(0.0, 1.0),
                            textScaler: labelTextScaler,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 5),
                  SizedBox(
                    width: math.min(220.0, 38.0 * detents.length),
                    height: 11,
                    child: CustomPaint(
                      painter: _OpticalVernierScalePainter(
                        continuousIndex: continuous,
                        maxIndex: math.max(1, detents.length - 1),
                        boundaryTension: progress.boundaryTension,
                        tickColor: theme.textSecondary.withValues(alpha: 0.42),
                        majorTickColor: theme.textPrimary.withValues(
                          alpha: 0.72,
                        ),
                        needleColor: theme.accent,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildDetentLabel(
    String label, {
    required double highlight,
    required TextScaler textScaler,
  }) {
    final double bgAlpha = Curves.easeInOutCubic.transform(highlight);
    final Color bg = Color.lerp(
      Colors.transparent,
      theme.controlActiveBg,
      bgAlpha,
    )!;
    // 非线性阈值切换前景色：避免在 highlight=0.5 处与半透明底色混出 1.33:1 中灰对比度盲区。
    final bool isDominant = highlight >= 0.5;
    final Color fg = isDominant
        ? theme.controlActiveFg
        : Color.lerp(
            theme.textSecondary,
            theme.textPrimary,
            (highlight / 0.5).clamp(0.0, 1.0),
          )!;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: bg,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2.0),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            textScaler: textScaler,
            style: ThemeTypography.monoMetaStyle(
              color: fg,
              fontSize: 10.8,
              fontWeight: isDominant ? FontWeight.w600 : FontWeight.w400,
            ),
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
    required this.boundaryTension,
    required this.tickColor,
    required this.majorTickColor,
    required this.needleColor,
  });

  final double continuousIndex;
  final int maxIndex;
  final double boundaryTension;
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

    // 循环外仅分配 2 个 Paint 实例并全程复用，消除 120Hz 帧内 25+ 次堆分配。
    final minorPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85
      ..strokeCap = StrokeCap.round;
    final majorPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15
      ..strokeCap = StrokeCap.round;

    final double minorBaseAlpha = tickColor.a;
    final double majorBaseAlpha = majorTickColor.a;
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
      final Paint paint = isMajor ? majorPaint : minorPaint;
      paint.color = isMajor
          ? majorTickColor.withValues(alpha: majorBaseAlpha * edgeFade)
          : tickColor.withValues(alpha: minorBaseAlpha * edgeFade);
      canvas.drawLine(Offset(x, bottom - h), Offset(x, bottom - 0.5), paint);
    }

    // 两侧超范围微量微移点，随越界张力平滑渐显，避免 0/1 突兀闪现（复用 minorPaint）
    final double absTension = boundaryTension.abs().clamp(0.0, 1.0);
    if (absTension > 0.02) {
      final double edgeX = boundaryTension < 0.0 ? 8.0 : size.width - 8.0;
      minorPaint
        ..style = PaintingStyle.fill
        ..color = needleColor.withValues(alpha: 0.18 + 0.58 * absTension);
      canvas.drawCircle(
        Offset(edgeX, bottom - 4.0),
        1.1 + 0.6 * absTension,
        minorPaint,
      );
    }

    // 中央固定光学指针（高精密主题色竖针，复用 majorPaint）
    majorPaint
      ..style = PaintingStyle.stroke
      ..color = needleColor
      ..strokeWidth = 1.8;
    canvas.drawLine(
      Offset(cx, 0.5),
      Offset(cx, bottom - 0.5),
      majorPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _OpticalVernierScalePainter oldDelegate) {
    return (oldDelegate.continuousIndex - continuousIndex).abs() > 0.001 ||
        oldDelegate.maxIndex != maxIndex ||
        (oldDelegate.boundaryTension - boundaryTension).abs() > 0.01 ||
        oldDelegate.tickColor != tickColor ||
        oldDelegate.majorTickColor != majorTickColor ||
        oldDelegate.needleColor != needleColor;
  }
}
